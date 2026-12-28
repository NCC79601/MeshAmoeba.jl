# Three-term physical-space energy:
#   E(X) = E_core(edges \ BL_marched) + E_BL(M_f * e^0) + (w_det / 3) * sum max(0, 1 - tau_c / tau_0c)^3
# where tau_c(X) = s_c * det(e1, e2, e3) / (||t1*|| * ||t2*|| * ||t3*||) uses target-edge scaling
# (falling back to Stage-1 lengths on fixed-fixed edges).
# All core and boundary-layer stencils are aggregated onto unique undirected edges (plan.agg_u/v)
# once per stage build via completing the square:
#   E_edge = sum_e 0.5 * W_e * ||e - t_e*||^2 + agg_E0,   t_e* = (sum_k w_ek t_ek) / W_e,
# where agg_E0 = 0.5 * sum_{e,k} w_ek ||t_ek - t_e*||^2 >= 0 (zero catastrophic cancellation).
# When `plan.slide_surf !== nothing`, sliding boundary vertices optimize absolute (u, θ)
# coordinates with exact analytic Jacobians and full 2×2 Weingarten curvature (X11, X12, X22).

struct _MOStageData{T <: AbstractFloat}
    XA::Matrix{T}
    agg_W::Vector{T}
    agg_t::Vector{SVector{3, T}}
    agg_E0::T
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
end

function _mo_alloc_slide_state(plan::PostSmoothingPlan{T})::_MOSlideState{T} where {T}
    nv = plan.n_vol
    z3 = zero(SVector{3, T})
    J_node = Vector{SMatrix{3, 3, T, 9}}(undef, nv)
    @inbounds for v in 1:nv
        J_node[v] = plan.v2dof[v] > 0 ? plan.v_rot[v] : zero(SMatrix{3, 3, T, 9})
    end
    return _MOSlideState{T}(
        J_node, fill(z3, nv), fill(z3, nv), fill(z3, nv), fill(z3, nv),
        fill(zero(SMatrix{3, 3, T, 9}), length(plan.csr_rowval))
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

@inline function _mo_ref_frame_M(
        bf::_BLRefFace{T}, XA::AbstractMatrix{T}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    QA = if bf.is_quad
        _mo_face_triad_quad(
            _mo_get_pt(XA, bf.ref_v[1]), _mo_get_pt(XA, bf.ref_v[2]),
            _mo_get_pt(XA, bf.ref_v[3]), _mo_get_pt(XA, bf.ref_v[4]), bf.n_sign
        )
    else
        _mo_face_triad_tri(
            _mo_get_pt(XA, bf.ref_v[1]), _mo_get_pt(XA, bf.ref_v[2]),
            _mo_get_pt(XA, bf.ref_v[3]), bf.n_sign
        )
    end
    return QA * bf.Q0_t
end

# Shared pure helper for boundary-layer edge target and effective weight.
# Used identically in primal stage construction and Enzyme IFT residual differentiation.
@inline function _mo_bl_edge_target_weight(
        M_f::SMatrix{3, 3, T, 9},
        n0::SVector{3, T},
        e0::SVector{3, T},
        b::SVector{3, T},
        l0_sq::T,
        h_a::T,
        s::T,
        w_bl::T,
        inv_deg::T,
        eps_l2::T
)::Tuple{SVector{3, T}, T} where {T <: AbstractFloat}
    if w_bl <= zero(T)
        return b, inv_deg / (dot(b, b) + eps_l2)
    end
    if s <= zero(T)
        return M_f * e0, inv_deg * w_bl / (l0_sq + eps_l2)
    end
    a = M_f * e0
    w_bl_e = w_bl / (l0_sq + eps_l2)
    w_co_e = one(T) / (dot(b, b) + eps_l2)
    w_eff = inv_deg * exp((one(T) - s) * log(w_bl_e) + s * log(w_co_e))
    if h_a <= zero(T)
        return (one(T) - s) * a + s * b, w_eff
    end
    n_f = M_f * n0
    h_b = dot(n_f, b)
    h_min = T(0.1) * h_a
    if h_b >= h_min
        h_tb = h_b
        b_t = b
    else
        u = (h_b - h_min) / h_min
        h_tb = h_min / (one(T) - u + u * u)
        b_t = b + (h_tb - h_b) * n_f
    end
    v = (one(T) - s) * (a / sqrt(l0_sq + eps_l2)) +
        s * (b_t / sqrt(dot(b_t, b_t) + eps_l2))
    t = (h_a^(one(T) - s) * h_tb^s) * v / dot(n_f, v)
    return t, w_eff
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

    n_agg = length(plan.agg_u)
    agg_W = zeros(T, n_agg)
    agg_t = fill(zero(SVector{3, T}), n_agg)
    g_floor_sq = 0.0

    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        xAu = _mo_get_pt(XA, u)
        xAv = _mo_get_pt(XA, v)
        dA = xAv - xAu
        w = one(T) / (dot(dA, dA) + eps_l2)
        ai = plan.core_to_agg[k]
        agg_W[ai] = w
        # Store pure core target directly (avoids w * dA / w round-trip roundoff).
        agg_t[ai] = dA
        sk = Float64(w) * (Float64(norm(xAu)) + Float64(norm(xAv)))
        g_floor_sq += sk * sk
    end

    n_refs = length(plan.bl_refs)
    bl_M = Vector{SMatrix{3, 3, T, 9}}(undef, n_refs)
    @inbounds for ri in 1:n_refs
        bl_M[ri] = _mo_ref_frame_M(plan.bl_refs[ri], XA)
    end
    w_bl = T(opts.bl_weight)
    n_be = length(plan.bl_edges)
    bl_t_tmp = Vector{SVector{3, T}}(undef, n_be)
    bl_w_tmp = Vector{T}(undef, n_be)
    @inbounds for bi in 1:n_be
        be = plan.bl_edges[bi]
        bf = plan.bl_refs[be.ref_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        xAw = _mo_get_pt(XA, be.gw)
        xAl = _mo_get_pt(XA, be.gl)
        t_ij, we = _mo_bl_edge_target_weight(
            bl_M[be.ref_idx], n0, be.e0, xAl - xAw, be.l0_sq, be.h_a,
            be.s_blend, w_bl, be.inv_deg, eps_l2
        )
        t_or = plan.bl_flip[bi] ? -t_ij : t_ij
        bl_t_tmp[bi] = t_or
        bl_w_tmp[bi] = we
        ai = plan.bl_to_agg[bi]
        agg_W[ai] += we
        agg_t[ai] += we * t_or
        sb = Float64(we) * (Float64(norm(xAw)) + Float64(norm(xAl)))
        g_floor_sq += sb * sb
    end
    n_core = length(plan.core_u)
    @inbounds for k in (n_core + 1):n_agg
        agg_t[k] = agg_t[k] / agg_W[k]
    end
    # Non-negative variance constant 0.5 * sum w_ek ||t_ek - t_e*||^2 (zero cancellation).
    # Core edges are disjoint from BL edges so their single-stencil variance is identically 0.
    agg_E0 = zero(T)
    @inbounds for bi in 1:n_be
        dt = bl_t_tmp[bi] - agg_t[plan.bl_to_agg[bi]]
        agg_E0 += T(0.5) * bl_w_tmp[bi] * dot(dt, dt)
    end

    if !has_slide
        @inbounds for k in 1:n_agg
            u = plan.agg_u[k]
            v = plan.agg_v[k]
            du = plan.v2dof[u]
            dv = plan.v2dof[v]
            W = agg_W[k]
            r_e = W * (agg_t[k] - (_mo_get_pt(XA, v) - _mo_get_pt(XA, u)))
            suu = plan.agg_slots[1, k]
            svv = plan.agg_slots[2, k]
            suv = plan.agg_slots[3, k]
            if du > 0 && dv > 0
                Ru = plan.v_rot[u]
                Rv = plan.v_rot[v]
                L_blocks[suu] += W * id3
                L_blocks[svv] += W * id3
                if du != dv
                    _mo_add_slot!(L_blocks, suv, -W * (Ru' * Rv))
                else
                    C = W * (Ru' * Rv)
                    L_blocks[suu] -= C + C'
                end
                rhs_free[dv] += Rv' * r_e
                rhs_free[du] -= Ru' * r_e
            elseif dv > 0
                L_blocks[svv] += W * id3
                rhs_free[dv] += plan.v_rot[v]' * r_e
            elseif du > 0
                L_blocks[suu] += W * id3
                rhs_free[du] -= plan.v_rot[u]' * r_e
            end
        end
    end

    ncor = size(plan.cor_v, 2)
    cor_denA = Vector{T}(undef, ncor)
    @inbounds for c in 1:ncor
        p0 = _mo_get_pt(XA, plan.cor_v[1, c])
        k1 = plan.cor_edge_agg[1, c]
        k2 = plan.cor_edge_agg[2, c]
        k3 = plan.cor_edge_agg[3, c]
        t1 = k1 > 0 ? agg_t[k1] : (_mo_get_pt(XA, plan.cor_v[2, c]) - p0)
        t2 = k2 > 0 ? agg_t[k2] : (_mo_get_pt(XA, plan.cor_v[3, c]) - p0)
        t3 = k3 > 0 ? agg_t[k3] : (_mo_get_pt(XA, plan.cor_v[4, c]) - p0)
        eps_sq = plan.cor_eps_sq[c]
        cor_denA[c] = sqrt((dot(t1, t1) + eps_sq) * (dot(t2, t2) + eps_sq) *
                           (dot(t3, t3) + eps_sq))
    end
    g_floor = T(8) * eps(T) * T(sqrt(g_floor_sq))
    return _MOStageData{T}(
        Matrix{T}(XA), agg_W, agg_t, agg_E0, cor_denA, L_blocks, rhs_free,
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
        ds = plan.slave_rot[k] * d_free[plan.v2dof[plan.slave_master[k]]]
        X[1, vs] += ds[1]
        X[2, vs] += ds[2]
        X[3, vs] += ds[3]
    end
    return nothing
end

@inline function _mo_set_slide_free_node!(
        X::Matrix{T}, sl::_MOSlideState{T}, surf::MeridionalSlideSurface{T},
        cp2d::Array{T, 3}, XA::Matrix{T}, plan::PostSmoothingPlan{T},
        d_free::AbstractVector{SVector{3, T}}, u_cur::AbstractVector{T},
        th_cur::AbstractVector{T}, fi::Int, id3::SMatrix{3, 3, T, 9}, z3::SVector{3, T}
) where {T <: AbstractFloat}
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
        Threads.@threads for fi in 1:nf
            _mo_set_slide_free_node!(
                X, sl, surf, cp2d, XA, plan, d_free, u_cur, th_cur, fi, id3, z3
            )
        end
    else
        for fi in 1:nf
            _mo_set_slide_free_node!(
                X, sl, surf, cp2d, XA, plan, d_free, u_cur, th_cur, fi, id3, z3
            )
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
    return tau, (-(gb + gc + gd), gb, gc, gd), e1, e2, e3
end

# C² determinant barrier on s = 1 - tau / tau0 with quadratic tail for s > 1 (tau < 0)
# and stiffness normalization by (min(tau0, tau_ref) / tau_ref)² (tau_ref = 0.10).
# Returns (E_c, dE_dtau, d2E_dtau2). Matches the original cubic identically on Hex8 (tau0 = 0.10, tau >= 0).
@inline function _mo_barrier_eval_s(
        s::T, tau0::T, w_det::T
)::Tuple{T, T, T} where {T <: AbstractFloat}
    s <= zero(T) && return (zero(T), zero(T), zero(T))
    tau_ref = T(0.10)
    r = min(tau0 / tau_ref, one(T))
    w_eff = w_det * (r * r)
    if s <= one(T)
        f = (s * s * s) / T(3)
        df_dq = -(s * s)
        d2f_dq2 = T(2) * s
    else
        sm1 = s - one(T)
        f = one(T) / T(3) + sm1 + sm1 * sm1
        df_dq = one(T) - T(2) * s
        d2f_dq2 = T(2)
    end
    inv_t = one(T) / tau0
    return (w_eff * f, w_eff * df_dq * inv_t, w_eff * d2f_dq2 * (inv_t * inv_t))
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
            tau, gt, _, _, _ = _mo_norm_det_val_grad(
                _mo_get_pt(X_buf, ga), _mo_get_pt(X_buf, gb),
                _mo_get_pt(X_buf, gc), _mo_get_pt(X_buf, gd),
                plan.cor_s[c] / stage.cor_denA[c]
            )
            tau0 = plan.cor_tau0[c]
            s = one(T) - tau / tau0
            s > zero(T) || continue
            n_act += 1
            Ec, dphi, _ = _mo_barrier_eval_s(s, tau0, w_det)
            E_det += Ec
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
        w_det::T
)::Tuple{T, Int} where {T <: AbstractFloat}
    _mo_apply_slide_state!(X_buf, sl, d_free, u_cur, th_cur, stage, plan)
    gX = sl.gX
    fill!(gX, zero(SVector{3, T}))
    E_tot = stage.agg_E0
    @inbounds for k in eachindex(plan.agg_u)
        u = plan.agg_u[k]
        v = plan.agg_v[k]
        W = stage.agg_W[k]
        res = (_mo_get_pt(X_buf, v) - _mo_get_pt(X_buf, u)) - stage.agg_t[k]
        E_tot += T(0.5) * W * dot(res, res)
        fe = W * res
        gX[v] += fe
        gX[u] -= fe
    end
    n_act = 0
    if w_det > zero(T)
        ncor = size(plan.cor_v, 2)
        if ncor >= 16_384 && Threads.nthreads() > 1
            nth = Threads.nthreads()
            t_E = zeros(T, nth)
            t_n = zeros(Int, nth)
            t_ga = [Tuple{Int, SVector{3, T}}[] for _ in 1:nth]
            Threads.@threads for tid in 1:nth
                c0 = div((tid - 1) * ncor, nth) + 1
                c1 = div(tid * ncor, nth)
                loc_E = zero(T)
                loc_n = 0
                lg = t_ga[tid]
                @inbounds for c in c0:c1
                    ga, gb, gc, gd = plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c],
                    plan.cor_v[4, c]
                    tau, gt, _, _, _ = _mo_norm_det_val_grad(
                        _mo_get_pt(X_buf, ga), _mo_get_pt(X_buf, gb),
                        _mo_get_pt(X_buf, gc), _mo_get_pt(X_buf, gd),
                        plan.cor_s[c] / stage.cor_denA[c]
                    )
                    tau0 = plan.cor_tau0[c]
                    s = one(T) - tau / tau0
                    s > zero(T) || continue
                    loc_n += 1
                    Ec, dphi, _ = _mo_barrier_eval_s(s, tau0, w_det)
                    loc_E += Ec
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
                tau, gt, _, _, _ = _mo_norm_det_val_grad(
                    _mo_get_pt(X_buf, ga), _mo_get_pt(X_buf, gb),
                    _mo_get_pt(X_buf, gc), _mo_get_pt(X_buf, gd),
                    plan.cor_s[c] / stage.cor_denA[c]
                )
                tau0 = plan.cor_tau0[c]
                s = one(T) - tau / tau0
                s > zero(T) || continue
                n_act += 1
                Ec, dphi, _ = _mo_barrier_eval_s(s, tau0, w_det)
                E_tot += Ec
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
    function scan_range!(c0::Int, c1::Int, lc, ls, lgt, le1, le2, le3, lscd)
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
    if ncor >= 16_384 && Threads.nthreads() > 1
        nth = Threads.nthreads()
        tc = [Int[] for _ in 1:nth]
        ts = [T[] for _ in 1:nth]
        tgt = [NTuple{4, SVector{3, T}}[] for _ in 1:nth]
        te1 = [SVector{3, T}[] for _ in 1:nth]
        te2 = [SVector{3, T}[] for _ in 1:nth]
        te3 = [SVector{3, T}[] for _ in 1:nth]
        tscd = [T[] for _ in 1:nth]
        Threads.@threads for tid in 1:nth
            scan_range!(
                div((tid - 1) * ncor, nth) + 1, div(tid * ncor, nth),
                tc[tid], ts[tid], tgt[tid], te1[tid], te2[tid], te3[tid], tscd[tid]
            )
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
    scan_range!(1, ncor, c_idx, sv, gtv, e1v, e2v, e3v, scdv)
    return _MOActiveCorners{T}(c_idx, sv, gtv, e1v, e2v, e3v, scdv)
end

# Assemble RCM-ordered 3x3 block CSR matrix L_slide = J' * (L_core + L_BL) * J once per Newton step.
function _mo_assemble_L_slide_blocks!(
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    blocks = sl.L_slide_blocks
    fill!(blocks, zero(SMatrix{3, 3, T, 9}))
    @inbounds for k in eachindex(plan.agg_u)
        u = plan.agg_u[k]
        v = plan.agg_v[k]
        du = plan.v2dof[u]
        dv = plan.v2dof[v]
        W = stage.agg_W[k]
        suu = plan.agg_slots[1, k]
        svv = plan.agg_slots[2, k]
        suv = plan.agg_slots[3, k]
        if du > 0 && dv > 0
            Ju = sl.J_node[u]
            Jv = sl.J_node[v]
            blocks[suu] += W * (Ju' * Ju)
            blocks[svv] += W * (Jv' * Jv)
            if du != dv
                _mo_add_slot!(blocks, suv, -W * (Ju' * Jv))
            else
                C = W * (Ju' * Jv)
                blocks[suu] -= C + C'
            end
        elseif du > 0
            Ju = sl.J_node[u]
            blocks[suu] += W * (Ju' * Ju)
        elseif dv > 0
            Jv = sl.J_node[v]
            blocks[svv] += W * (Jv' * Jv)
        end
    end
    return nothing
end

const _MO_CORNER_PAIRS = (
    (1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4)
)

@inline function _mo_corner_exact_K(
        ac::_MOActiveCorners{T}, idx::Int, dphi::T
) where {T <: AbstractFloat}
    z33 = zero(SMatrix{3, 3, T, 9})
    f2 = dphi * ac.sc_over_den[idx]
    k23 = f2 * _mo_skew(-ac.e3[idx])
    k24 = f2 * _mo_skew(ac.e2[idx])
    k34 = f2 * _mo_skew(-ac.e1[idx])
    return (z33, k23 + k24, k34 - k23, -(k24 + k34), z33, k23, k24, z33, k34, z33)
end

@inline function _mo_node_frame(
        plan::PostSmoothingPlan{T}, slide::Union{Nothing, _MOSlideState{T}},
        gv::Int
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    return slide === nothing ? plan.v_rot[gv] : slide.J_node[gv]
end

function _mo_assemble_precond_blocks!(
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        base_blocks::Vector{SMatrix{3, 3, T, 9}},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        damp_L::T = zero(T),
        exact::Bool = false
) where {T <: AbstractFloat}
    fac_L = one(T) + damp_L
    @inbounds for k in eachindex(H_blocks)
        H_blocks[k] = fac_L * base_blocks[k]
    end
    if w_det > zero(T) && !isempty(ac.c_idx)
        @inbounds for idx in eachindex(ac.c_idx)
            c = ac.c_idx[idx]
            s = ac.s[idx]
            tau0 = plan.cor_tau0[c]
            _, dphi, d2phi = _mo_barrier_eval_s(s, tau0, w_det)
            gvs = (plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c])
            gt = ac.g_tau[idx]
            Js = ntuple(a -> _mo_node_frame(plan, slide, gvs[a]), 4)
            gr = ntuple(a -> Js[a]' * gt[a], 4)
            K = exact ? _mo_corner_exact_K(ac, idx, dphi) : nothing
            for k in 1:10
                sl_idx = plan.cor_slots[k, c]
                sl_idx == 0 && continue
                a, b = _MO_CORNER_PAIRS[k]
                B = d2phi * (gr[a] * gr[b]')
                if exact && a != b
                    B += Js[a]' * K[k] * Js[b]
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
    if slide !== nothing
        # Dummy 3rd-component identity pivot keeps 3x3 block system strictly non-singular,
        # and exact mode adds full 2x2 Weingarten curvature on sliding masters and slaves.
        @inbounds for fi in 1:plan.n_free
            gv = plan.free_verts[fi]
            if plan.is_sliding[gv]
                p0 = plan.csr_colptr[fi]
                D = H_blocks[p0]
                if exact
                    gx = slide.gX[gv]
                    w11 = dot(gx, slide.X11_node[gv])
                    w12 = dot(gx, slide.X12_node[gv])
                    w22 = dot(gx, slide.X22_node[gv])
                    H_blocks[p0] = SMatrix{3, 3, T, 9}(
                        D[1, 1] + w11, D[2, 1] + w12, zero(T),
                        D[1, 2] + w12, D[2, 2] + w22, zero(T),
                        zero(T), zero(T), one(T)
                    )
                else
                    H_blocks[p0] = SMatrix{3, 3, T, 9}(
                        D[1, 1], D[2, 1], zero(T),
                        D[1, 2], D[2, 2], zero(T),
                        zero(T), zero(T), one(T)
                    )
                end
            end
        end
        if exact
            @inbounds for k in eachindex(plan.slave_verts)
                vs = plan.slave_verts[k]
                if plan.is_sliding[vs]
                    fi = plan.v2dof[plan.slave_master[k]]
                    gx = slide.gX[vs]
                    w11 = dot(gx, slide.X11_node[vs])
                    w12 = dot(gx, slide.X12_node[vs])
                    w22 = dot(gx, slide.X22_node[vs])
                    p0 = plan.csr_colptr[fi]
                    D = H_blocks[p0]
                    H_blocks[p0] = SMatrix{3, 3, T, 9}(
                        D[1, 1] + w11, D[2, 1] + w12, zero(T),
                        D[1, 2] + w12, D[2, 2] + w22, zero(T),
                        zero(T), zero(T), one(T)
                    )
                end
            end
        end
    end
    return nothing
end

# Collect lower-triangular off-diagonal active corner face-diagonal blocks missing from
# the compact edge-only CSR.
function _mo_collect_extra_face_diags(
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        exact::Bool = false
)::_MOExtraFaceDiags{T} where {T <: AbstractFloat}
    (w_det <= zero(T) || isempty(ac.c_idx)) && return _mo_empty_extra_diags(T)
    da_v = Int[]
    db_v = Int[]
    B_v = SMatrix{3, 3, T, 9}[]
    @inbounds for idx in eachindex(ac.c_idx)
        c = ac.c_idx[idx]
        s = ac.s[idx]
        tau0 = plan.cor_tau0[c]
        _, dphi, d2phi = _mo_barrier_eval_s(s, tau0, w_det)
        gvs = (plan.cor_v[1, c], plan.cor_v[2, c], plan.cor_v[3, c], plan.cor_v[4, c])
        gt = ac.g_tau[idx]
        Js = ntuple(a -> _mo_node_frame(plan, slide, gvs[a]), 4)
        gr = ntuple(a -> Js[a]' * gt[a], 4)
        K = exact ? _mo_corner_exact_K(ac, idx, dphi) : nothing
        for k in 1:10
            plan.cor_slots[k, c] != 0 && continue
            a, b = _MO_CORNER_PAIRS[k]
            da = plan.v2dof[gvs[a]]
            db = plan.v2dof[gvs[b]]
            (da > 0 && db > 0 && da != db) || continue
            B = d2phi * (gr[a] * gr[b]')
            exact && (B += Js[a]' * K[k] * Js[b])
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

# Shared lower-triangular CSR merge for extra (col, row, block) triplets.
function _mo_merge_csr_extra(
        n::Int,
        cp::Vector{Int},
        rv::Vector{Int},
        blk::Vector{SMatrix{3, 3, T, 9}},
        by_col::Dict{Int, Vector{Tuple{Int, SMatrix{3, 3, T, 9}}}},
        est_extra::Int
)::Tuple{
        Vector{Int}, Vector{Int}, Vector{SMatrix{3, 3, T, 9}}} where {T <: AbstractFloat}
    ncp = Vector{Int}(undef, n + 1)
    nrv = Int[]
    nb = SMatrix{3, 3, T, 9}[]
    sizehint!(nrv, length(rv) + est_extra)
    sizehint!(nb, length(rv) + est_extra)
    ncp[1] = 1
    @inbounds for j in 1:n
        p0, p1 = cp[j], cp[j + 1] - 1
        ex = get(by_col, j, nothing)
        if ex === nothing
            for p in p0:p1
                push!(nrv, rv[p])
                push!(nb, blk[p])
            end
        else
            sort!(ex; by = first)
            push!(nrv, j)
            push!(nb, blk[p0])
            pi_e = p0 + 1
            ei = 1
            ne = length(ex)
            while pi_e <= p1 && ei <= ne
                r_e = rv[pi_e]
                r_x = ex[ei][1]
                if r_e < r_x
                    push!(nrv, r_e)
                    push!(nb, blk[pi_e])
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
                    acc = blk[pi_e] + ex[ei][2]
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
                push!(nb, blk[pi_e])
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

# Merge only nonzero active corner face-diagonal pairs missing from the compact edge-only CSR.
function _mo_merge_active_face_diags(
        H_edge::Vector{SMatrix{3, 3, T, 9}},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        exact::Bool = false
)::Tuple{
        Vector{Int}, Vector{Int}, Vector{SMatrix{3, 3, T, 9}}} where {T <: AbstractFloat}
    extra = _mo_collect_extra_face_diags(ac, plan, w_det; slide = slide, exact = exact)
    isempty(extra.da) && return (plan.csr_colptr, plan.csr_rowval, H_edge)
    by_col = Dict{Int, Vector{Tuple{Int, SMatrix{3, 3, T, 9}}}}()
    @inbounds for k in eachindex(extra.da)
        push!(get!(by_col, extra.db[k], Tuple{Int, SMatrix{3, 3, T, 9}}[]),
            (extra.da[k], extra.B[k]))
    end
    return _mo_merge_csr_extra(
        plan.n_free, plan.csr_colptr, plan.csr_rowval, H_edge, by_col, length(extra.da)
    )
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
        bf = plan.bl_refs[be.ref_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        gw = be.gw
        gl = be.gl
        xAw = _mo_get_pt(XA, gw)
        xAl = _mo_get_pt(XA, gl)
        t_ij, we = _mo_bl_edge_target_weight(
            bl_M[be.ref_idx], n0, be.e0, xAl - xAw, be.l0_sq, be.h_a,
            be.s_blend, w_bl, be.inv_deg, eps_l2
        )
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
        res = (xl - xw) - t_ij
        dl_i > 0 && (g_out[dl_i] += we * (Rl' * res))
        dw_i > 0 && (g_out[dw_i] -= we * (Rw' * res))
    end
    return nothing
end
