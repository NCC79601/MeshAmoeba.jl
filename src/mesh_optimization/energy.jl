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
    # Unit-invariant IEEE-754 coordinate-cancellation gradient floor (matches energy units).
    g_floor::T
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

@inline function _mo_add_slot!(
        blocks::Vector{SMatrix{3, 3, T, 9}},
        slot::Int,
        B::SMatrix{3, 3, T, 9}
) where {T}
    if slot > 0
        @inbounds blocks[slot] += B
    elseif slot < 0
        @inbounds blocks[-slot] += B'
    end
    return nothing
end

@inline function _mo_skew(v::SVector{3, T})::SMatrix{3, 3, T, 9} where {T}
    return SMatrix{3, 3, T, 9}(
        zero(T), v[3], -v[2],
        -v[3], zero(T), v[1],
        v[2], -v[1], zero(T)
    )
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
    g_floor_sq = 0.0
    @inbounds for k in 1:nc
        u = plan.core_u[k]
        v = plan.core_v[k]
        xAu = _mo_get_pt(XA, u)
        xAv = _mo_get_pt(XA, v)
        dA = xAv - xAu
        w = one(T) / (dot(dA, dA) + eps_l2)
        core_w[k] = w
        sk = Float64(w) * (Float64(norm(xAu)) + Float64(norm(xAv)))
        g_floor_sq += sk * sk
        if !has_slide
            du = plan.v2dof[u]
            dv = plan.v2dof[v]
            suu = plan.core_slots[1, k]
            svv = plan.core_slots[2, k]
            suv = plan.core_slots[3, k]
            if du > 0 && dv > 0
                Ru = plan.v_rot[u]
                Rv = plan.v_rot[v]
                L_blocks[suu] += w * id3
                L_blocks[svv] += w * id3
                if du != dv
                    _mo_add_slot!(L_blocks, suv, -w * (Ru' * Rv))
                else
                    C = w * (Ru' * Rv)
                    L_blocks[suu] -= C + C'
                end
            elseif du > 0
                L_blocks[suu] += w * id3
            elseif dv > 0
                L_blocks[svv] += w * id3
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
        we = w_bl * be.we_scale
        gw = be.gw
        gl = be.gl
        xAw = _mo_get_pt(XA, gw)
        xAl = _mo_get_pt(XA, gl)
        sb = Float64(we) * (Float64(norm(xAw)) + Float64(norm(xAl)))
        g_floor_sq += sb * sb
        if !has_slide
            r_ij = t_ij - (xAl - xAw)
            dw = plan.v2dof[gw]
            dl = plan.v2dof[gl]
            sll = plan.bl_slots[1, bi]
            sww = plan.bl_slots[2, bi]
            slw = plan.bl_slots[3, bi]
            if dl > 0 && dw == 0
                Rl = plan.v_rot[gl]
                L_blocks[sll] += we * id3
                rhs_free[dl] += we * (Rl' * r_ij)
            elseif dw > 0 && dl == 0
                Rw = plan.v_rot[gw]
                L_blocks[sww] += we * id3
                rhs_free[dw] -= we * (Rw' * r_ij)
            elseif dl > 0 && dw > 0
                Rl = plan.v_rot[gl]
                Rw = plan.v_rot[gw]
                L_blocks[sll] += we * id3
                L_blocks[sww] += we * id3
                if dl != dw
                    _mo_add_slot!(L_blocks, slw, -we * (Rl' * Rw))
                else
                    C = we * (Rl' * Rw)
                    L_blocks[sll] -= C + C'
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
    g_floor = T(8) * eps(T) * T(sqrt(g_floor_sq))
    return _MOStageData{T}(
        Matrix{T}(XA), core_w, bl_M, bl_target, cor_denA, L_blocks, rhs_free,
        has_slide, cp_arr, g_floor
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
    nf = plan.n_free
    if nf >= 16_384 && Threads.nthreads() > 1
        Threads.@threads :static for fi in 1:nf
            @inbounds begin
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
        end
    else
        @inbounds for fi in 1:nf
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
        ncor = size(plan.cor_v, 2)
        if ncor >= 16_384 && Threads.nthreads() > 1
            nth = Threads.nthreads()
            t_E = zeros(T, nth)
            t_n = zeros(Int, nth)
            t_ga = [Tuple{Int, SVector{3, T}}[] for _ in 1:nth]
            Threads.@threads :static for tid in 1:nth
                c0 = div((tid - 1) * ncor, nth) + 1
                c1 = div(tid * ncor, nth)
                loc_E = zero(T)
                loc_n = 0
                lg = t_ga[tid]
                @inbounds for c in c0:c1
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
                    loc_n += 1
                    loc_E += (w_det / T(3)) * s * s * s
                    dphi = -w_det * s * s / tau0
                    push!(lg, (ga, dphi * gt[1]))
                    push!(lg, (gb, dphi * gt[2]))
                    push!(lg, (gc, dphi * gt[3]))
                    push!(lg, (gd, dphi * gt[4]))
                end
                t_E[tid] = loc_E
                t_n[tid] = loc_n
            end
            @inbounds for tid in 1:nth
                E_tot += t_E[tid]
                n_act += t_n[tid]
                for (gv, fvec) in t_ga[tid]
                    gX[gv] += fvec
                end
            end
        else
            @inbounds for c in 1:ncor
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
    ncor = size(plan.cor_v, 2)
    if ncor >= 16_384 && Threads.nthreads() > 1
        nth = Threads.nthreads()
        tc = [Int[] for _ in 1:nth]
        ts = [T[] for _ in 1:nth]
        tgt = [NTuple{4, SVector{3, T}}[] for _ in 1:nth]
        te1 = [SVector{3, T}[] for _ in 1:nth]
        te2 = [SVector{3, T}[] for _ in 1:nth]
        te3 = [SVector{3, T}[] for _ in 1:nth]
        tscd = [T[] for _ in 1:nth]
        Threads.@threads :static for tid in 1:nth
            c0 = div((tid - 1) * ncor, nth) + 1
            c1 = div(tid * ncor, nth)
            lc = tc[tid]
            ls = ts[tid]
            lgt = tgt[tid]
            le1 = te1[tid]
            le2 = te2[tid]
            le3 = te3[tid]
            lscd = tscd[tid]
            @inbounds for c in c0:c1
                ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
                plan.cor_v[4, c]
                scd = plan.cor_s[c] / stage.cor_denA[c]
                tau, gt, e1, e2, e3 = _mo_norm_det_val_grad(
                    _mo_get_pt(X, ga), _mo_get_pt(X, gb),
                    _mo_get_pt(X, gc), _mo_get_pt(X, gd), scd
                )
                s = one(T) - tau / plan.cor_tau0[c]
                s > zero(T) || continue
                push!(lc, c)
                push!(ls, s)
                push!(lgt, gt)
                push!(le1, e1)
                push!(le2, e2)
                push!(le3, e3)
                push!(lscd, scd)
            end
        end
        return _MOActiveCorners{T}(
            reduce(vcat, tc), reduce(vcat, ts), reduce(vcat, tgt),
            reduce(vcat, te1), reduce(vcat, te2), reduce(vcat, te3), reduce(vcat, tscd)
        )
    end
    c_idx = Int[]
    sv = T[]
    gtv = NTuple{4, SVector{3, T}}[]
    e1v = SVector{3, T}[]
    e2v = SVector{3, T}[]
    e3v = SVector{3, T}[]
    scdv = T[]
    @inbounds for c in 1:ncor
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
        suu = plan.core_slots[1, k]
        svv = plan.core_slots[2, k]
        suv = plan.core_slots[3, k]
        if du > 0 && dv > 0
            Ju = sl.J_node[u]
            Jv = sl.J_node[v]
            blocks[suu] += w * (Ju' * Ju)
            blocks[svv] += w * (Jv' * Jv)
            if du != dv
                _mo_add_slot!(blocks, suv, -w * (Ju' * Jv))
            else
                C = w * (Ju' * Jv)
                blocks[suu] -= C + C'
            end
        elseif du > 0
            Ju = sl.J_node[u]
            blocks[suu] += w * (Ju' * Ju)
        elseif dv > 0
            Jv = sl.J_node[v]
            blocks[svv] += w * (Jv' * Jv)
        end
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        gw = be.gw
        gl = be.gl
        dw = plan.v2dof[gw]
        dl = plan.v2dof[gl]
        we = w_bl * be.we_scale
        sll = plan.bl_slots[1, bi]
        sww = plan.bl_slots[2, bi]
        slw = plan.bl_slots[3, bi]
        if dl > 0 && dw == 0
            Jl = sl.J_node[gl]
            blocks[sll] += we * (Jl' * Jl)
        elseif dw > 0 && dl == 0
            Jw = sl.J_node[gw]
            blocks[sww] += we * (Jw' * Jw)
        elseif dl > 0 && dw > 0
            Jl = sl.J_node[gl]
            Jw = sl.J_node[gw]
            blocks[sll] += we * (Jl' * Jl)
            blocks[sww] += we * (Jw' * Jw)
            if dl != dw
                _mo_add_slot!(blocks, slw, -we * (Jl' * Jw))
            else
                C = we * (Jl' * Jw)
                blocks[sll] -= C + C'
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
        damp_L::T = zero(T),
        exact::Bool = false
) where {T <: AbstractFloat}
    fac_L = one(T) + damp_L
    @inbounds for k in eachindex(H_blocks)
        H_blocks[k] = fac_L * stage.L_blocks[k]
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        z33 = zero(SMatrix{3, 3, T, 9})
        pairs = (
            (1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4))
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            gvs = (
                plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c]
            )
            gt = ac.g_tau[idx]
            gr = (
                plan.v_rot[gvs[1]]' * gt[1],
                plan.v_rot[gvs[2]]' * gt[2],
                plan.v_rot[gvs[3]]' * gt[3],
                plan.v_rot[gvs[4]]' * gt[4]
            )
            if exact
                f2 = (-w_det * s * s / tau0) * ac.sc_over_den[idx]
                k23 = f2 * _mo_skew(-ac.e3[idx])
                k24 = f2 * _mo_skew(ac.e2[idx])
                k34 = f2 * _mo_skew(-ac.e1[idx])
                k12 = k23 + k24
                k13 = k34 - k23
                k14 = -(k24 + k34)
                K = (z33, k12, k13, k14, z33, k23, k24, z33, k34, z33)
            end
            for k in 1:10
                sl_idx = plan.cor_slots[k, c]
                sl_idx == 0 && continue
                a, b = pairs[k]
                B = d2phi * (gr[a] * gr[b]')
                if exact && a != b
                    B += plan.v_rot[gvs[a]]' * K[k] * plan.v_rot[gvs[b]]
                end
                if a == b
                    H_blocks[sl_idx] += B
                elseif plan.v2dof[gvs[a]] == plan.v2dof[gvs[b]]
                    H_blocks[sl_idx] += B + B'
                else
                    _mo_add_slot!(H_blocks, sl_idx, B)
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
        damp_L::T = zero(T),
        exact::Bool = false
) where {T <: AbstractFloat}
    fac_L = one(T) + damp_L
    L_sl = sl.L_slide_blocks
    @inbounds for k in eachindex(H_blocks)
        H_blocks[k] = fac_L * L_sl[k]
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        z33 = zero(SMatrix{3, 3, T, 9})
        pairs = (
            (1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4))
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            d2phi = T(2) * w_det * s / (tau0 * tau0)
            gvs = (
                plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c]
            )
            gt = ac.g_tau[idx]
            gj = (
                sl.J_node[gvs[1]]' * gt[1],
                sl.J_node[gvs[2]]' * gt[2],
                sl.J_node[gvs[3]]' * gt[3],
                sl.J_node[gvs[4]]' * gt[4]
            )
            if exact
                f2 = (-w_det * s * s / tau0) * ac.sc_over_den[idx]
                k23 = f2 * _mo_skew(-ac.e3[idx])
                k24 = f2 * _mo_skew(ac.e2[idx])
                k34 = f2 * _mo_skew(-ac.e1[idx])
                k12 = k23 + k24
                k13 = k34 - k23
                k14 = -(k24 + k34)
                K = (z33, k12, k13, k14, z33, k23, k24, z33, k34, z33)
            end
            for k in 1:10
                sl_idx = plan.cor_slots[k, c]
                sl_idx == 0 && continue
                a, b = pairs[k]
                B = d2phi * (gj[a] * gj[b]')
                if exact && a != b
                    B += sl.J_node[gvs[a]]' * K[k] * sl.J_node[gvs[b]]
                end
                if a == b
                    H_blocks[sl_idx] += B
                elseif plan.v2dof[gvs[a]] == plan.v2dof[gvs[b]]
                    H_blocks[sl_idx] += B + B'
                else
                    _mo_add_slot!(H_blocks, sl_idx, B)
                end
            end
        end
    end
    if exact
        @inbounds for fi in 1:plan.n_free
            gv = plan.free_verts[fi]
            if plan.is_sliding[gv]
                gx = sl.gX[gv]
                w11 = dot(gx, sl.X11_node[gv])
                w12 = dot(gx, sl.X12_node[gv])
                w22 = dot(gx, sl.X22_node[gv])
                p0 = plan.csr_colptr[fi]
                D = H_blocks[p0]
                H_blocks[p0] = SMatrix{3, 3, T, 9}(
                    D[1, 1] + w11, D[2, 1] + w12, zero(T),
                    D[1, 2] + w12, D[2, 2] + w22, zero(T),
                    zero(T), zero(T), one(T)
                )
            end
        end
        @inbounds for k in eachindex(plan.slave_verts)
            vs = plan.slave_verts[k]
            if plan.is_sliding[vs]
                fi = plan.v2dof[plan.slave_master[k]]
                gx = sl.gX[vs]
                w11 = dot(gx, sl.X11_node[vs])
                w12 = dot(gx, sl.X12_node[vs])
                w22 = dot(gx, sl.X22_node[vs])
                p0 = plan.csr_colptr[fi]
                D = H_blocks[p0]
                H_blocks[p0] = SMatrix{3, 3, T, 9}(
                    D[1, 1] + w11, D[2, 1] + w12, zero(T),
                    D[1, 2] + w12, D[2, 2] + w22, zero(T),
                    zero(T), zero(T), one(T)
                )
            end
        end
    else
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
    end
    return nothing
end

# Sparse lower-triangular off-diagonal active corner face-diagonal blocks missing from
# the compact edge-only CSR (zero full-CSR copies during SpMV).
struct _MOExtraFaceDiags{T <: AbstractFloat}
    da::Vector{Int}
    db::Vector{Int}
    B::Vector{SMatrix{3, 3, T, 9}}
end

@inline function _mo_empty_extra_diags(::Type{T})::_MOExtraFaceDiags{T} where {T}
    return _MOExtraFaceDiags{T}(Int[], Int[], SMatrix{3, 3, T, 9}[])
end

@inline function _mo_empty_active_corners(::Type{T})::_MOActiveCorners{T} where {T}
    return _MOActiveCorners{T}(
        Int[], T[], NTuple{4, SVector{3, T}}[],
        SVector{3, T}[], SVector{3, T}[], SVector{3, T}[], T[]
    )
end

function _mo_collect_extra_face_diags(
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        exact::Bool = false
)::_MOExtraFaceDiags{T} where {T <: AbstractFloat}
    if w_det <= zero(T) || isempty(ac.c_idx)
        return _mo_empty_extra_diags(T)
    end
    pairs = ((1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4))
    z33 = zero(SMatrix{3, 3, T, 9})
    da_v = Int[]
    db_v = Int[]
    B_v = SMatrix{3, 3, T, 9}[]
    @inbounds for idx in eachindex(ac.c_idx)
        c = ac.c_idx[idx]
        s = ac.s[idx]
        tau0 = plan.cor_tau0[c]
        d2phi = T(2) * w_det * s / (tau0 * tau0)
        gvs = (plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c])
        gt = ac.g_tau[idx]
        if slide !== nothing
            gr = (
                slide.J_node[gvs[1]]' * gt[1],
                slide.J_node[gvs[2]]' * gt[2],
                slide.J_node[gvs[3]]' * gt[3],
                slide.J_node[gvs[4]]' * gt[4]
            )
        else
            gr = (
                plan.v_rot[gvs[1]]' * gt[1],
                plan.v_rot[gvs[2]]' * gt[2],
                plan.v_rot[gvs[3]]' * gt[3],
                plan.v_rot[gvs[4]]' * gt[4]
            )
        end
        if exact
            f2 = (-w_det * s * s / tau0) * ac.sc_over_den[idx]
            k23 = f2 * _mo_skew(-ac.e3[idx])
            k24 = f2 * _mo_skew(ac.e2[idx])
            k34 = f2 * _mo_skew(-ac.e1[idx])
            K = (z33, k23 + k24, k34 - k23, -(k24 + k34), z33, k23, k24, z33, k34, z33)
        end
        for k in 1:10
            plan.cor_slots[k, c] != 0 && continue
            a, b = pairs[k]
            da = plan.v2dof[gvs[a]]
            db = plan.v2dof[gvs[b]]
            (da > 0 && db > 0 && da != db) || continue
            B = d2phi * (gr[a] * gr[b]')
            if exact
                if slide !== nothing
                    B += slide.J_node[gvs[a]]' * K[k] * slide.J_node[gvs[b]]
                else
                    B += plan.v_rot[gvs[a]]' * K[k] * plan.v_rot[gvs[b]]
                end
            end
            if da > db
                push!(da_v, da)
                push!(db_v, db)
                push!(B_v, B)
            else
                push!(da_v, db)
                push!(db_v, da)
                push!(B_v, B')
            end
        end
    end
    return _MOExtraFaceDiags{T}(da_v, db_v, B_v)
end

@inline function _mo_apply_extra_spmv!(
        y::Vector{SVector{3, T}},
        extra::_MOExtraFaceDiags{T},
        x::Vector{SVector{3, T}}
) where {T <: AbstractFloat}
    isempty(extra.da) && return nothing
    @inbounds for k in eachindex(extra.da)
        i = extra.da[k]
        j = extra.db[k]
        B = extra.B[k]
        y[i] += B * x[j]
        y[j] += B' * x[i]
    end
    return nothing
end

# Merge only nonzero active corner face-diagonal pairs missing from the compact edge-only CSR.
# Keeps working set in L2/SLC cache (~35 MB vs ~82 MB all-corner CSR) with ZERO dropped blocks.
function _mo_merge_active_face_diags(
        H_edge::Vector{SMatrix{3, 3, T, 9}},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        exact::Bool = false
)::Tuple{
        Vector{Int}, Vector{Int}, Vector{SMatrix{3, 3, T, 9}}} where {T <: AbstractFloat}
    if w_det <= zero(T) || isempty(ac.c_idx)
        return (plan.csr_colptr, plan.csr_rowval, H_edge)
    end
    n = plan.n_free
    pairs = ((1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4))
    z33 = zero(SMatrix{3, 3, T, 9})
    extra_cols = Dict{Int, Vector{Tuple{Int, SMatrix{3, 3, T, 9}}}}()
    @inbounds for idx in eachindex(ac.c_idx)
        c = ac.c_idx[idx]
        s = ac.s[idx]
        tau0 = plan.cor_tau0[c]
        d2phi = T(2) * w_det * s / (tau0 * tau0)
        gvs = (plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c])
        gt = ac.g_tau[idx]
        if slide !== nothing
            gr = (
                slide.J_node[gvs[1]]' * gt[1],
                slide.J_node[gvs[2]]' * gt[2],
                slide.J_node[gvs[3]]' * gt[3],
                slide.J_node[gvs[4]]' * gt[4]
            )
        else
            gr = (
                plan.v_rot[gvs[1]]' * gt[1],
                plan.v_rot[gvs[2]]' * gt[2],
                plan.v_rot[gvs[3]]' * gt[3],
                plan.v_rot[gvs[4]]' * gt[4]
            )
        end
        if exact
            f2 = (-w_det * s * s / tau0) * ac.sc_over_den[idx]
            k23 = f2 * _mo_skew(-ac.e3[idx])
            k24 = f2 * _mo_skew(ac.e2[idx])
            k34 = f2 * _mo_skew(-ac.e1[idx])
            K = (z33, k23 + k24, k34 - k23, -(k24 + k34), z33, k23, k24, z33, k34, z33)
        end
        for k in 1:10
            plan.cor_slots[k, c] != 0 && continue
            a, b = pairs[k]
            da = plan.v2dof[gvs[a]]
            db = plan.v2dof[gvs[b]]
            (da > 0 && db > 0 && da != db) || continue
            B = d2phi * (gr[a] * gr[b]')
            if exact
                if slide !== nothing
                    B += slide.J_node[gvs[a]]' * K[k] * slide.J_node[gvs[b]]
                else
                    B += plan.v_rot[gvs[a]]' * K[k] * plan.v_rot[gvs[b]]
                end
            end
            if da > db
                push!(get!(extra_cols, db, Tuple{Int, SMatrix{3, 3, T, 9}}[]), (da, B))
            else
                push!(get!(extra_cols, da, Tuple{Int, SMatrix{3, 3, T, 9}}[]), (db, B'))
            end
        end
    end
    isempty(extra_cols) && return (plan.csr_colptr, plan.csr_rowval, H_edge)
    cp = plan.csr_colptr
    rv = plan.csr_rowval
    ncp = Vector{Int}(undef, n + 1)
    nrv = Int[]
    nb = SMatrix{3, 3, T, 9}[]
    est = length(rv) + sum(length, values(extra_cols))
    sizehint!(nrv, est)
    sizehint!(nb, est)
    ncp[1] = 1
    @inbounds for j in 1:n
        p0, p1 = cp[j], cp[j + 1] - 1
        ex = get(extra_cols, j, nothing)
        if ex === nothing
            for p in p0:p1
                push!(nrv, rv[p])
                push!(nb, H_edge[p])
            end
        else
            sort!(ex; by = first)
            push!(nrv, j)
            push!(nb, H_edge[p0])
            pi_e = p0 + 1
            ei = 1
            ne = length(ex)
            while pi_e <= p1 && ei <= ne
                r_e = rv[pi_e]
                r_x = ex[ei][1]
                if r_e < r_x
                    push!(nrv, r_e)
                    push!(nb, H_edge[pi_e])
                    pi_e += 1
                elseif r_x < r_e
                    acc = ex[ei][2]
                    ei += 1
                    while ei <= ne && ex[ei][1] == r_x
                        acc += ex[ei][2]
                        ei += 1
                    end
                    push!(nrv, r_x)
                    push!(nb, acc)
                else
                    acc = H_edge[pi_e] + ex[ei][2]
                    ei += 1
                    while ei <= ne && ex[ei][1] == r_x
                        acc += ex[ei][2]
                        ei += 1
                    end
                    push!(nrv, r_e)
                    push!(nb, acc)
                    pi_e += 1
                end
            end
            while pi_e <= p1
                push!(nrv, rv[pi_e])
                push!(nb, H_edge[pi_e])
                pi_e += 1
            end
            while ei <= ne
                r_x = ex[ei][1]
                acc = ex[ei][2]
                ei += 1
                while ei <= ne && ex[ei][1] == r_x
                    acc += ex[ei][2]
                    ei += 1
                end
                push!(nrv, r_x)
                push!(nb, acc)
            end
        end
        ncp[j + 1] = length(nrv) + 1
    end
    return (ncp, nrv, nb)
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
