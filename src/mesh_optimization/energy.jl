# Three-term physical-space energy:
#   E(X) = E_core(edges \ BL_marched) + E_BL(M_f * e^0) + (w_det / 3) * sum max(0, 1 - tau_c / tau_0c)^3
# where tau_c(X) = s_c * det(e1, e2, e3) / (||e1^A|| * ||e2^A|| * ||e3^A||) uses fixed Stage-1 scale.
# When `plan.slide_surf !== nothing`, sliding boundary vertices optimize absolute (u, θ)
# coordinates with exact analytic Jacobians and full 2×2 Weingarten curvature (X11, X12, X22).

struct _MOStageData{T <: AbstractFloat}
    XA::Matrix{T}
    core_w::Vector{T}
    bl_M::Vector{SMatrix{3, 3, T, 9}}
    bl_target::Vector{SVector{3, T}}
    cor_denA::Vector{T}
    # Compact lower-triangular 3x3 block CSR matrix for E_core + E_BL (fixed-mode fast path)
    L_blocks::Vector{SMatrix{3, 3, T, 9}}
    rhs_free::Vector{SVector{3, T}}
    has_slide::Bool
    cp_def_2d::Array{T, 3}
end

struct _MOSlideState{T <: AbstractFloat}
    J_node::Vector{SMatrix{3, 3, T, 9}}
    X11_node::Vector{SVector{3, T}}
    X12_node::Vector{SVector{3, T}}
    X22_node::Vector{SVector{3, T}}
    gX::Vector{SVector{3, T}}
    L_slide_blocks::Vector{SMatrix{3, 3, T, 9}}
    Hv_tmp::Vector{SVector{3, T}}
end

function _mo_alloc_slide_state(plan::PostSmoothingPlan{T})::_MOSlideState{T} where {T}
    nv = plan.n_vol
    z3 = zero(SVector{3, T})
    J_node = Vector{SMatrix{3, 3, T, 9}}(undef, nv)
    @inbounds for v in 1:nv
        J_node[v] = plan.v2dof[v] > 0 ? plan.v_rot[v] : zero(SMatrix{3, 3, T, 9})
    end
    return _MOSlideState{T}(
        J_node, fill(z3, nv), fill(z3, nv), fill(z3, nv),
        fill(z3, nv),
        fill(zero(SMatrix{3, 3, T, 9}), length(plan.csr_rowval)),
        fill(z3, plan.n_free)
    )
end

struct _MOActiveCorners{T <: AbstractFloat}
    c_idx::Vector{Int}
    s::Vector{T}
    g_tau::Vector{NTuple{4, SVector{3, T}}}
    e1::Vector{SVector{3, T}}
    e2::Vector{SVector{3, T}}
    e3::Vector{SVector{3, T}}
    sc_over_den::Vector{T}
end

@inline function _mo_find_csr_slot(
        plan::PostSmoothingPlan, col::Int, row::Int
)::Int
    p0 = plan.csr_colptr[col]
    p1 = plan.csr_colptr[col + 1] - 1
    row == col && return p0
    lo = p0 + 1
    hi = p1
    @inbounds while lo <= hi
        mid = (lo + hi) >>> 1
        rv = plan.csr_rowval[mid]
        if rv == row
            return mid
        elseif rv < row
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    return 0
end

@inline function _mo_scatter_block!(
        blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        i::Int, j::Int,
        B::SMatrix{3, 3, T, 9}
) where {T}
    if i >= j
        slot = _mo_find_csr_slot(plan, j, i)
        slot > 0 && (@inbounds blocks[slot] += B)
    else
        slot = _mo_find_csr_slot(plan, i, j)
        slot > 0 && (@inbounds blocks[slot] += B')
    end
    return nothing
end

@inline function _mo_ref_frame_M(
        bf::_BLRefFace{T}, XA::AbstractMatrix{T}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    QA = if bf.is_quad
        p1 = _mo_get_pt(XA, bf.ref_v[1])
        p2 = _mo_get_pt(XA, bf.ref_v[2])
        p3 = _mo_get_pt(XA, bf.ref_v[3])
        p4 = _mo_get_pt(XA, bf.ref_v[4])
        _mo_face_triad_quad(p1, p2, p3, p4, bf.n_sign)
    else
        p1 = _mo_get_pt(XA, bf.ref_v[1])
        p2 = _mo_get_pt(XA, bf.ref_v[2])
        p3 = _mo_get_pt(XA, bf.ref_v[3])
        _mo_face_triad_tri(p1, p2, p3, bf.n_sign)
    end
    return QA * bf.Q0_t
end

function _mo_build_stage_data(
        XA::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions;
        cp_def_2d::Union{Nothing, AbstractArray{T, 3}} = nothing
)::_MOStageData{T} where {T <: AbstractFloat}
    has_slide = plan.slide_surf !== nothing && cp_def_2d !== nothing &&
                any(plan.is_sliding)
    cp_arr = if cp_def_2d !== nothing
        Array{T, 3}(cp_def_2d)
    elseif plan.slide_surf isa MeridionalSlideSurface{T}
        copy(plan.slide_surf.cp0_2d)
    else
        Array{T, 3}(undef, 0, 0, 0)
    end
    nf = plan.n_free
    n_blk = length(plan.csr_rowval)
    L_blocks = fill(zero(SMatrix{3, 3, T, 9}), n_blk)
    rhs_free = fill(zero(SVector{3, T}), nf)
    id3 = SMatrix{3, 3, T, 9}(I)
    eps_l2 = T(1.0e-24)

    nc = length(plan.core_u)
    core_w = Vector{T}(undef, nc)
    @inbounds for k in 1:nc
        u = plan.core_u[k]
        v = plan.core_v[k]
        dA = _mo_get_pt(XA, v) - _mo_get_pt(XA, u)
        w = one(T) / (dot(dA, dA) + eps_l2)
        core_w[k] = w
        if !has_slide
            du = plan.v2dof[u]
            dv = plan.v2dof[v]
            if du > 0 && dv > 0
                Ru = plan.v_rot[u]
                Rv = plan.v_rot[v]
                _mo_scatter_block!(L_blocks, plan, du, du, w * id3)
                _mo_scatter_block!(L_blocks, plan, dv, dv, w * id3)
                if du != dv
                    _mo_scatter_block!(L_blocks, plan, du, dv, -w * (Ru' * Rv))
                else
                    C = w * (Ru' * Rv)
                    _mo_scatter_block!(L_blocks, plan, du, du, -(C + C'))
                end
            elseif du > 0
                _mo_scatter_block!(L_blocks, plan, du, du, w * id3)
            elseif dv > 0
                _mo_scatter_block!(L_blocks, plan, dv, dv, w * id3)
            end
        end
    end

    n_refs = length(plan.bl_refs)
    bl_M = Vector{SMatrix{3, 3, T, 9}}(undef, n_refs)
    @inbounds for ri in 1:n_refs
        bl_M[ri] = _mo_ref_frame_M(plan.bl_refs[ri], XA)
    end
    w_bl = T(opts.bl_weight)
    n_be = length(plan.bl_edges)
    bl_target = Vector{SVector{3, T}}(undef, n_be)
    @inbounds for bi in 1:n_be
        be = plan.bl_edges[bi]
        t_ij = bl_M[be.ref_idx] * be.e0
        bl_target[bi] = t_ij
        if !has_slide
            we = w_bl * be.we_scale
            gw = be.gw
            gl = be.gl
            r_ij = t_ij - (_mo_get_pt(XA, gl) - _mo_get_pt(XA, gw))
            dw = plan.v2dof[gw]
            dl = plan.v2dof[gl]
            if dl > 0 && dw == 0
                Rl = plan.v_rot[gl]
                _mo_scatter_block!(L_blocks, plan, dl, dl, we * id3)
                rhs_free[dl] += we * (Rl' * r_ij)
            elseif dw > 0 && dl == 0
                Rw = plan.v_rot[gw]
                _mo_scatter_block!(L_blocks, plan, dw, dw, we * id3)
                rhs_free[dw] -= we * (Rw' * r_ij)
            elseif dl > 0 && dw > 0
                Rl = plan.v_rot[gl]
                Rw = plan.v_rot[gw]
                _mo_scatter_block!(L_blocks, plan, dl, dl, we * id3)
                _mo_scatter_block!(L_blocks, plan, dw, dw, we * id3)
                if dl != dw
                    _mo_scatter_block!(L_blocks, plan, dl, dw, -we * (Rl' * Rw))
                else
                    C = we * (Rl' * Rw)
                    _mo_scatter_block!(L_blocks, plan, dl, dl, -(C + C'))
                end
                rhs_free[dl] += we * (Rl' * r_ij)
                rhs_free[dw] -= we * (Rw' * r_ij)
            end
        end
    end

    ncor = size(plan.cor_v, 2)
    cor_denA = Vector{T}(undef, ncor)
    @inbounds for c in 1:ncor
        ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
        plan.cor_v[4, c]
        p0 = _mo_get_pt(XA, ga)
        e1A = _mo_get_pt(XA, gb) - p0
        e2A = _mo_get_pt(XA, gc) - p0
        e3A = _mo_get_pt(XA, gd) - p0
        eps_sq = plan.cor_eps_sq[c]
        cor_denA[c] = sqrt((dot(e1A, e1A) + eps_sq) * (dot(e2A, e2A) + eps_sq) *
                           (dot(e3A, e3A) + eps_sq))
    end
    return _MOStageData{T}(
        Matrix{T}(XA), core_w, bl_M, bl_target, cor_denA, L_blocks, rhs_free,
        has_slide, cp_arr
    )
end

# Write X = XA + R * d_free (exact interior periodic aliasing for slaves).
function _mo_apply_d!(
        X::Matrix{T}, XA::AbstractMatrix{T}, d_free::AbstractVector{SVector{3, T}},
        plan::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    copyto!(X, XA)
    @inbounds for fi in 1:plan.n_free
        v = plan.free_verts[fi]
        df = d_free[fi]
        X[1, v] += df[1]
        X[2, v] += df[2]
        X[3, v] += df[3]
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        vm = plan.slave_master[k]
        df = d_free[plan.v2dof[vm]]
        ds = plan.slave_rot[k] * df
        X[1, vs] += ds[1]
        X[2, vs] += ds[2]
        X[3, vs] += ds[3]
    end
    return nothing
end

# Write X and tangent/curvature jets for mixed 3-DOF Euclidean + 2-DOF sliding DOFs.
function _mo_apply_slide_state!(
        X::Matrix{T},
        sl::_MOSlideState{T},
        d_free::AbstractVector{SVector{3, T}},
        u_cur::AbstractVector{T},
        th_cur::AbstractVector{T},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    cp2d = stage.cp_def_2d
    XA = stage.XA
    copyto!(X, XA)
    id3 = SMatrix{3, 3, T, 9}(I)
    z3 = zero(SVector{3, T})
    @inbounds for fi in 1:plan.n_free
        v = plan.free_verts[fi]
        if plan.is_sliding[v]
            pos, J, x11, x12, x22 = _mo_slide_jet(
                surf, cp2d, v, u_cur[fi], th_cur[fi], surf.r_ref[v]
            )
            X[1, v] = pos[1]
            X[2, v] = pos[2]
            X[3, v] = pos[3]
            sl.J_node[v] = J
            sl.X11_node[v] = x11
            sl.X12_node[v] = x12
            sl.X22_node[v] = x22
        else
            df = d_free[fi]
            X[1, v] = XA[1, v] + df[1]
            X[2, v] = XA[2, v] + df[2]
            X[3, v] = XA[3, v] + df[3]
            sl.J_node[v] = id3
            sl.X11_node[v] = z3
            sl.X12_node[v] = z3
            sl.X22_node[v] = z3
        end
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        vm = plan.slave_master[k]
        fi = plan.v2dof[vm]
        if plan.is_sliding[vs]
            pos, J, x11, x12, x22 = _mo_slide_jet(
                surf, cp2d, vs, u_cur[fi], th_cur[fi] + plan.slave_dth[k], surf.r_ref[vm]
            )
            X[1, vs] = pos[1]
            X[2, vs] = pos[2]
            X[3, vs] = pos[3]
            sl.J_node[vs] = J
            sl.X11_node[vs] = x11
            sl.X12_node[vs] = x12
            sl.X22_node[vs] = x22
        else
            Rs = plan.slave_rot[k]
            ds = Rs * d_free[fi]
            X[1, vs] = XA[1, vs] + ds[1]
            X[2, vs] = XA[2, vs] + ds[2]
            X[3, vs] = XA[3, vs] + ds[3]
            sl.J_node[vs] = Rs
            sl.X11_node[vs] = z3
            sl.X12_node[vs] = z3
            sl.X22_node[vs] = z3
        end
    end
    return nothing
end

@inline function _mo_norm_det_val_grad(
        pa::SVector{3, T}, pb::SVector{3, T}, pc::SVector{3, T}, pd::SVector{3, T},
        sc_den::T
) where {T <: AbstractFloat}
    e1 = pb - pa
    e2 = pc - pa
    e3 = pd - pa
    c23 = cross(e2, e3)
    c31 = cross(e3, e1)
    c12 = cross(e1, e2)
    tau = sc_den * dot(e1, c23)
    gb = sc_den * c23
    gc = sc_den * c31
    gd = sc_den * c12
    ga = -(gb + gc + gd)
    return tau, (ga, gb, gc, gd), e1, e2, e3
end

@inline function _mo_norm_det_hvp_corner(
        e1::SVector{3, T}, e2::SVector{3, T}, e3::SVector{3, T},
        ve1::SVector{3, T}, ve2::SVector{3, T}, ve3::SVector{3, T},
        g_tau::NTuple{4, SVector{3, T}}, sc_den::T,
        dphi::T, d2phi::T
)::NTuple{4, SVector{3, T}} where {T <: AbstractFloat}
    dtau = dot(g_tau[2], ve1) + dot(g_tau[3], ve2) + dot(g_tau[4], ve3)
    f1 = d2phi * dtau
    f2 = dphi * sc_den
    hb = f1 * g_tau[2] + f2 * (cross(ve2, e3) + cross(e2, ve3))
    hc = f1 * g_tau[3] + f2 * (cross(ve3, e1) + cross(e3, ve1))
    hd = f1 * g_tau[4] + f2 * (cross(ve1, e2) + cross(e1, ve2))
    ha = -(hb + hc + hd)
    return (ha, hb, hc, hd)
end

function _mo_eval_energy_grad!(
        g::Vector{SVector{3, T}},
        X_buf::Matrix{T},
        d_free::AbstractVector{SVector{3, T}},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T},
        w_det::T
)::Tuple{T, Int} where {T <: AbstractFloat}
    _mo_apply_d!(X_buf, stage.XA, d_free, plan)
    nf = plan.n_free
    E_lin = zero(T)
    fill!(g, zero(SVector{3, T}))
    @inbounds for j in 1:nf
        dj = d_free[j]
        p0 = plan.csr_colptr[j]
        p1 = plan.csr_colptr[j + 1] - 1
        diag_acc = stage.L_blocks[p0] * dj
        for p in (p0 + 1):p1
            i = plan.csr_rowval[p]
            B = stage.L_blocks[p]
            g[i] += B * dj
            diag_acc += B' * d_free[i]
        end
        g[j] += diag_acc
    end
    @inbounds for j in 1:nf
        rj = stage.rhs_free[j]
        dj = d_free[j]
        E_lin += T(0.5) * dot(dj, g[j] - T(2) * rj)
        g[j] -= rj
    end
    E_det = zero(T)
    n_act = 0
    if w_det > zero(T)
        @inbounds for c in axes(plan.cor_v, 2)
            ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
            plan.cor_v[4, c]
            sc_den = plan.cor_s[c] / stage.cor_denA[c]
            tau, gt, _, _, _ = _mo_norm_det_val_grad(
                _mo_get_pt(X_buf, ga), _mo_get_pt(X_buf, gb),
                _mo_get_pt(X_buf, gc), _mo_get_pt(X_buf, gd), sc_den
            )
            tau0 = plan.cor_tau0[c]
            s = one(T) - tau / tau0
            s > zero(T) || continue
            n_act += 1
            E_det += (w_det / T(3)) * s * s * s
            dphi = -w_det * s * s / tau0
            for (gv, gvec) in ((ga, gt[1]), (gb, gt[2]), (gc, gt[3]), (gd, gt[4]))
                df = plan.v2dof[gv]
                df > 0 && (g[df] += plan.v_rot[gv]' * (dphi * gvec))
            end
        end
    end
    return E_lin + E_det, n_act
end

function _mo_eval_energy_grad_slide!(
        g::Vector{SVector{3, T}},
        X_buf::Matrix{T},
        sl::_MOSlideState{T},
        d_free::AbstractVector{SVector{3, T}},
        u_cur::AbstractVector{T},
        th_cur::AbstractVector{T},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T},
        w_bl::T,
        w_det::T
)::Tuple{T, Int} where {T <: AbstractFloat}
    _mo_apply_slide_state!(X_buf, sl, d_free, u_cur, th_cur, stage, plan)
    XA = stage.XA
    z3 = zero(SVector{3, T})
    gX = sl.gX
    fill!(gX, z3)
    E_tot = zero(T)
    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        w = stage.core_w[k]
        du = _mo_get_pt(X_buf, u) - _mo_get_pt(XA, u)
        dv = _mo_get_pt(X_buf, v) - _mo_get_pt(XA, v)
        diff = du - dv
        E_tot += T(0.5) * w * dot(diff, diff)
        fd = w * diff
        gX[u] += fd
        gX[v] -= fd
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        we = w_bl * be.we_scale
        gw = be.gw
        gl = be.gl
        res = (_mo_get_pt(X_buf, gl) - _mo_get_pt(X_buf, gw)) - stage.bl_target[bi]
        E_tot += T(0.5) * we * dot(res, res)
        fr = we * res
        gX[gl] += fr
        gX[gw] -= fr
    end
    n_act = 0
    if w_det > zero(T)
        @inbounds for c in axes(plan.cor_v, 2)
            ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
            plan.cor_v[4, c]
            sc_den = plan.cor_s[c] / stage.cor_denA[c]
            tau, gt, _, _, _ = _mo_norm_det_val_grad(
                _mo_get_pt(X_buf, ga), _mo_get_pt(X_buf, gb),
                _mo_get_pt(X_buf, gc), _mo_get_pt(X_buf, gd), sc_den
            )
            tau0 = plan.cor_tau0[c]
            s = one(T) - tau / tau0
            s > zero(T) || continue
            n_act += 1
            E_tot += (w_det / T(3)) * s * s * s
            dphi = -w_det * s * s / tau0
            gX[ga] += dphi * gt[1]
            gX[gb] += dphi * gt[2]
            gX[gc] += dphi * gt[3]
            gX[gd] += dphi * gt[4]
        end
    end
    @inbounds for fi in 1:plan.n_free
        v = plan.free_verts[fi]
        g[fi] = sl.J_node[v]' * gX[v]
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        fi = plan.v2dof[plan.slave_master[k]]
        g[fi] += sl.J_node[vs]' * gX[vs]
    end
    return E_tot, n_act
end

function _mo_build_active_corners(
        X::AbstractMatrix{T}, stage::_MOStageData{T},
        plan::PostSmoothingPlan{T}
)::_MOActiveCorners{T} where {T <: AbstractFloat}
    c_idx = Int[]
    sv = T[]
    gtv = NTuple{4, SVector{3, T}}[]
    e1v = SVector{3, T}[]
    e2v = SVector{3, T}[]
    e3v = SVector{3, T}[]
    scdv = T[]
    @inbounds for c in axes(plan.cor_v, 2)
        ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
        plan.cor_v[4, c]
        scd = plan.cor_s[c] / stage.cor_denA[c]
        tau, gt, e1, e2, e3 = _mo_norm_det_val_grad(
            _mo_get_pt(X, ga), _mo_get_pt(X, gb),
            _mo_get_pt(X, gc), _mo_get_pt(X, gd), scd
        )
        s = one(T) - tau / plan.cor_tau0[c]
        s > zero(T) || continue
        push!(c_idx, c)
        push!(sv, s)
        push!(gtv, gt)
        push!(e1v, e1)
        push!(e2v, e2)
        push!(e3v, e3)
        push!(scdv, scd)
    end
    return _MOActiveCorners{T}(c_idx, sv, gtv, e1v, e2v, e3v, scdv)
end

function _mo_apply_hvp!(
        Hv::Vector{SVector{3, T}},
        v::AbstractVector{SVector{3, T}},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        damp_L::T = zero(T),
        gauss_newton::Bool = false
) where {T <: AbstractFloat}
    nf = plan.n_free
    fac_L = one(T) + damp_L
    fill!(Hv, zero(SVector{3, T}))
    @inbounds for j in 1:nf
        vj = v[j]
        p0 = plan.csr_colptr[j]
        p1 = plan.csr_colptr[j + 1] - 1
        dacc = stage.L_blocks[p0] * vj
        for p in (p0 + 1):p1
            i = plan.csr_rowval[p]
            B = stage.L_blocks[p]
            Hv[i] += fac_L * (B * vj)
            dacc += B' * v[i]
        end
        Hv[j] += fac_L * dacc
    end
    if w_det > zero(T)
        z3 = zero(SVector{3, T})
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
            plan.cor_v[4, c]
            da, db, dc, dd = plan.v2dof[ga], plan.v2dof[gb], plan.v2dof[gc], plan.v2dof[gd]
            va = da > 0 ? plan.v_rot[ga] * v[da] : z3
            vb = db > 0 ? plan.v_rot[gb] * v[db] : z3
            vc = dc > 0 ? plan.v_rot[gc] * v[dc] : z3
            vd = dd > 0 ? plan.v_rot[gd] * v[dd] : z3
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            dphi = gauss_newton ? zero(T) : (-w_det * s * s / tau0)
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            hc = _mo_norm_det_hvp_corner(
                ac.e1[idx], ac.e2[idx], ac.e3[idx],
                vb - va, vc - va, vd - va,
                ac.g_tau[idx], ac.sc_over_den[idx], dphi, d2phi
            )
            da > 0 && (Hv[da] += plan.v_rot[ga]' * hc[1])
            db > 0 && (Hv[db] += plan.v_rot[gb]' * hc[2])
            dc > 0 && (Hv[dc] += plan.v_rot[gc]' * hc[3])
            dd > 0 && (Hv[dd] += plan.v_rot[gd]' * hc[4])
        end
    end
    return nothing
end

# Assemble RCM-ordered 3x3 block CSR matrix L_slide = J' * (L_core + L_BL) * J once per Newton step.
function _mo_assemble_L_slide_blocks!(
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T},
        w_bl::T
) where {T <: AbstractFloat}
    blocks = sl.L_slide_blocks
    fill!(blocks, zero(SMatrix{3, 3, T, 9}))
    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        du = plan.v2dof[u]
        dv = plan.v2dof[v]
        w = stage.core_w[k]
        if du > 0 && dv > 0
            Ju = sl.J_node[u]
            Jv = sl.J_node[v]
            _mo_scatter_block!(blocks, plan, du, du, w * (Ju' * Ju))
            _mo_scatter_block!(blocks, plan, dv, dv, w * (Jv' * Jv))
            if du != dv
                _mo_scatter_block!(blocks, plan, du, dv, -w * (Ju' * Jv))
            else
                C = w * (Ju' * Jv)
                _mo_scatter_block!(blocks, plan, du, du, -(C + C'))
            end
        elseif du > 0
            Ju = sl.J_node[u]
            _mo_scatter_block!(blocks, plan, du, du, w * (Ju' * Ju))
        elseif dv > 0
            Jv = sl.J_node[v]
            _mo_scatter_block!(blocks, plan, dv, dv, w * (Jv' * Jv))
        end
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        gw = be.gw
        gl = be.gl
        dw = plan.v2dof[gw]
        dl = plan.v2dof[gl]
        we = w_bl * be.we_scale
        if dl > 0 && dw == 0
            Jl = sl.J_node[gl]
            _mo_scatter_block!(blocks, plan, dl, dl, we * (Jl' * Jl))
        elseif dw > 0 && dl == 0
            Jw = sl.J_node[gw]
            _mo_scatter_block!(blocks, plan, dw, dw, we * (Jw' * Jw))
        elseif dl > 0 && dw > 0
            Jl = sl.J_node[gl]
            Jw = sl.J_node[gw]
            _mo_scatter_block!(blocks, plan, dl, dl, we * (Jl' * Jl))
            _mo_scatter_block!(blocks, plan, dw, dw, we * (Jw' * Jw))
            if dl != dw
                _mo_scatter_block!(blocks, plan, dl, dw, -we * (Jl' * Jw))
            else
                C = we * (Jl' * Jw)
                _mo_scatter_block!(blocks, plan, dl, dl, -(C + C'))
            end
        end
    end
    return nothing
end

# Exact mixed 3-DOF / 2-DOF Hessian-vector product reusing CSR L_slide_blocks + full 2x2 Weingarten.
function _mo_apply_hvp_slide!(
        Hv::Vector{SVector{3, T}},
        v::AbstractVector{SVector{3, T}},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_bl::T,
        w_det::T;
        damp_L::T = zero(T),
        gauss_newton::Bool = false
) where {T <: AbstractFloat}
    nf = plan.n_free
    fac_L = one(T) + damp_L
    blocks = sl.L_slide_blocks
    fill!(Hv, zero(SVector{3, T}))
    @inbounds for j in 1:nf
        vj = v[j]
        p0 = plan.csr_colptr[j]
        p1 = plan.csr_colptr[j + 1] - 1
        dacc = blocks[p0] * vj
        for p in (p0 + 1):p1
            i = plan.csr_rowval[p]
            B = blocks[p]
            Hv[i] += fac_L * (B * vj)
            dacc += B' * v[i]
        end
        Hv[j] += fac_L * dacc
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        z3 = zero(SVector{3, T})
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
            plan.cor_v[4, c]
            da, db, dc, dd = plan.v2dof[ga], plan.v2dof[gb], plan.v2dof[gc], plan.v2dof[gd]
            va = da > 0 ? sl.J_node[ga] * v[da] : z3
            vb = db > 0 ? sl.J_node[gb] * v[db] : z3
            vc = dc > 0 ? sl.J_node[gc] * v[dc] : z3
            vd = dd > 0 ? sl.J_node[gd] * v[dd] : z3
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            dphi = gauss_newton ? zero(T) : (-w_det * s * s / tau0)
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            hc = _mo_norm_det_hvp_corner(
                ac.e1[idx], ac.e2[idx], ac.e3[idx],
                vb - va, vc - va, vd - va,
                ac.g_tau[idx], ac.sc_over_den[idx], dphi, d2phi
            )
            da > 0 && (Hv[da] += sl.J_node[ga]' * hc[1])
            db > 0 && (Hv[db] += sl.J_node[gb]' * hc[2])
            dc > 0 && (Hv[dc] += sl.J_node[gc]' * hc[3])
            dd > 0 && (Hv[dd] += sl.J_node[gd]' * hc[4])
        end
    end
    @inbounds for fi in 1:nf
        gv = plan.free_verts[fi]
        if plan.is_sliding[gv]
            w1 = v[fi][1]
            w2 = v[fi][2]
            if !gauss_newton
                gx = sl.gX[gv]
                w11 = dot(gx, sl.X11_node[gv])
                w12 = dot(gx, sl.X12_node[gv])
                w22 = dot(gx, sl.X22_node[gv])
                Hv[fi] += SVector{3, T}(w11 * w1 + w12 * w2, w12 * w1 + w22 * w2, zero(T))
            end
            # Dummy 3rd-component identity pivot keeps 3x3 block system strictly non-singular.
            Hv[fi] += SVector{3, T}(zero(T), zero(T), v[fi][3])
        end
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        if !gauss_newton && plan.is_sliding[vs]
            fi = plan.v2dof[plan.slave_master[k]]
            w1 = v[fi][1]
            w2 = v[fi][2]
            gx = sl.gX[vs]
            w11 = dot(gx, sl.X11_node[vs])
            w12 = dot(gx, sl.X12_node[vs])
            w22 = dot(gx, sl.X22_node[vs])
            Hv[fi] += SVector{3, T}(w11 * w1 + w12 * w2, w12 * w1 + w22 * w2, zero(T))
        end
    end
    return nothing
end

function _mo_assemble_precond_blocks!(
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        damp_L::T = zero(T)
) where {T <: AbstractFloat}
    fac_L = one(T) + damp_L
    @inbounds for k in eachindex(H_blocks)
        H_blocks[k] = fac_L * stage.L_blocks[k]
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            gvs = (
                plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c]
            )
            gt = ac.g_tau[idx]
            for a in 1:4
                ga = gvs[a]
                da = plan.v2dof[ga]
                da > 0 || continue
                ga_rot = plan.v_rot[ga]' * gt[a]
                for b in a:4
                    gb = gvs[b]
                    db = plan.v2dof[gb]
                    db > 0 || continue
                    gb_rot = plan.v_rot[gb]' * gt[b]
                    B = d2phi * (ga_rot * gb_rot')
                    if a == b
                        _mo_scatter_block!(H_blocks, plan, da, da, B)
                    elseif da == db
                        _mo_scatter_block!(H_blocks, plan, da, da, B + B')
                    else
                        _mo_scatter_block!(H_blocks, plan, da, db, B)
                    end
                end
            end
        end
    end
    return nothing
end

function _mo_assemble_precond_blocks_slide!(
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_bl::T,
        w_det::T;
        damp_L::T = zero(T)
) where {T <: AbstractFloat}
    fac_L = one(T) + damp_L
    L_sl = sl.L_slide_blocks
    @inbounds for k in eachindex(H_blocks)
        H_blocks[k] = fac_L * L_sl[k]
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            gvs = (
                plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c]
            )
            gt = ac.g_tau[idx]
            for a in 1:4
                ga = gvs[a]
                da = plan.v2dof[ga]
                da > 0 || continue
                ga_j = sl.J_node[ga]' * gt[a]
                for b in a:4
                    gb = gvs[b]
                    db = plan.v2dof[gb]
                    db > 0 || continue
                    gb_j = sl.J_node[gb]' * gt[b]
                    B = d2phi * (ga_j * gb_j')
                    if a == b
                        _mo_scatter_block!(H_blocks, plan, da, da, B)
                    elseif da == db
                        _mo_scatter_block!(H_blocks, plan, da, da, B + B')
                    else
                        _mo_scatter_block!(H_blocks, plan, da, db, B)
                    end
                end
            end
        end
    end
    # Dummy 3rd-component identity pivot for every 2-DOF sliding master.
    @inbounds for fi in 1:plan.n_free
        if plan.is_sliding[plan.free_verts[fi]]
            p0 = plan.csr_colptr[fi]
            D = H_blocks[p0]
            H_blocks[p0] = SMatrix{3, 3, T, 9}(
                D[1, 1], D[2, 1], zero(T),
                D[1, 2], D[2, 2], zero(T),
                zero(T), zero(T), one(T)
            )
        end
    end
    return nothing
end

# Enzyme-differentiable gradient of E_core + E_BL w.r.t. X_A at fixed X_star (no-slide path).
function _mo_grad_core_bl_wrt_XA!(
        g_out::Vector{SVector{3, T}},
        XA::AbstractMatrix{T},
        X_star_free::AbstractVector{SVector{3, T}},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
) where {T <: AbstractFloat}
    fill!(g_out, zero(SVector{3, T}))
    eps_l2 = T(1.0e-24)
    z3 = zero(SVector{3, T})
    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        xAu = _mo_get_pt(XA, u)
        xAv = _mo_get_pt(XA, v)
        dA = xAv - xAu
        w = one(T) / (dot(dA, dA) + eps_l2)
        du_i = plan.v2dof[u]
        dv_i = plan.v2dof[v]
        Ru = plan.v_rot[u]
        Rv = plan.v_rot[v]
        du = if du_i == 0
            z3
        elseif plan.is_slave[u]
            Ru * (X_star_free[du_i] - _mo_get_pt(XA, plan.free_verts[du_i]))
        else
            X_star_free[du_i] - xAu
        end
        dv = if dv_i == 0
            z3
        elseif plan.is_slave[v]
            Rv * (X_star_free[dv_i] - _mo_get_pt(XA, plan.free_verts[dv_i]))
        else
            X_star_free[dv_i] - xAv
        end
        diff = du - dv
        du_i > 0 && (g_out[du_i] += w * (Ru' * diff))
        dv_i > 0 && (g_out[dv_i] -= w * (Rv' * diff))
    end
    w_bl = T(opts.bl_weight)
    n_refs = length(plan.bl_refs)
    bl_M = Vector{SMatrix{3, 3, T, 9}}(undef, n_refs)
    @inbounds for ri in 1:n_refs
        bl_M[ri] = _mo_ref_frame_M(plan.bl_refs[ri], XA)
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        we = w_bl * be.we_scale
        gw = be.gw
        gl = be.gl
        xAw = _mo_get_pt(XA, gw)
        xAl = _mo_get_pt(XA, gl)
        dw_i = plan.v2dof[gw]
        dl_i = plan.v2dof[gl]
        Rw = plan.v_rot[gw]
        Rl = plan.v_rot[gl]
        xw = if dw_i == 0
            xAw
        elseif plan.is_slave[gw]
            xAw + Rw * (X_star_free[dw_i] - _mo_get_pt(XA, plan.free_verts[dw_i]))
        else
            X_star_free[dw_i]
        end
        xl = if dl_i == 0
            xAl
        elseif plan.is_slave[gl]
            xAl + Rl * (X_star_free[dl_i] - _mo_get_pt(XA, plan.free_verts[dl_i]))
        else
            X_star_free[dl_i]
        end
        res = (xl - xw) - bl_M[be.ref_idx] * be.e0
        dl_i > 0 && (g_out[dl_i] += we * (Rl' * res))
        dw_i > 0 && (g_out[dw_i] -= we * (Rw' * res))
    end
    return nothing
end
