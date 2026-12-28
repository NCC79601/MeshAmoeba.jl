"""
    FlowpathState{T <: AbstractFloat}

Mutable active deformation state paired with an immutable [`FlowpathPlan`](@ref).
Populated once per design point via [`update_flowpath_state!`](@ref) and consumed by
[`evaluate_mesh!`](@ref) for any vertex subset (GUI preview, full volume, or constraint
surfaces), guaranteeing bit-exact `Preview == Volume == AD` parity.
"""
mutable struct FlowpathState{T <: AbstractFloat}
    cp_def_2d::Array{T, 3}
    c_psi::Vector{T}
    Q_surf_res::Matrix{T}
    b_surf_res::Vector{SVector{3, T}}
    b_tree_res::Vector{SVector{3, T}}
    has_3d_res::Bool
    has_2d_def::Bool
end

function FlowpathState(plan::FlowpathPlan{T}) where {T <: AbstractFloat}
    np = plan.psi_nu * plan.psi_nh
    nb = length(plan.blade_verts)
    nt = plan.idw_topo === nothing ? 0 : n_tree_nodes(plan.idw_topo.tree)
    return FlowpathState{T}(
        copy(plan.cp0_2d),
        zeros(T, np),
        copy(plan.q_surf0),
        zeros(SVector{3, T}, nb),
        zeros(SVector{3, T}, nt),
        false,
        false
    )
end

@inline function _flowpath_u_hat(plan::FlowpathPlan{T}, u::T)::T where {T <: AbstractFloat}
    return (u - plan.u_min) / max(plan.u_max - plan.u_min, T(1.0e-12))
end

@inline function _flowpath_v_seed(plan::FlowpathPlan{T}, gv::Int)::T where {T <:
                                                                            AbstractFloat}
    h = plan.h0[gv]
    plan.is_body_fitted && return clamp(h, zero(T), one(T))
    vh, _ = _eval_1d_bspline_val_deriv(
        plan.hub_cps, plan.ew_deg, plan.ew_knots, plan.u0_hat[gv]
    )
    vs, _ = _eval_1d_bspline_val_deriv(
        plan.shr_cps, plan.ew_deg, plan.ew_knots, plan.u0_hat[gv]
    )
    return clamp((one(T) - h) * vh + h * vs, zero(T), one(T))
end

# C1 strictly monotone piecewise Hermite cubic on [0, a] + quadratic/linear on [a, 1].
# Preserves exact endpoint height h_eff(0) = 0, exact tip position h_eff(a) = b,
# exact shroud height h_eff(1) = 1, and matched C1 slope h_eff'(a-) = h_eff'(a+)
# even when the monotone limiter (tau > 1) reduces m0 and m1. Reduces exactly to
# linear b + r2 * (h - a) whenever tau <= 1. No `a == b` short-circuit so Enzyme AD
# preserves exact nonzero dh_eff/db at alpha = 0.
@inline function _hermite_tip_remap(h::T, a::T, b::T)::T where {T <: AbstractFloat}
    a_safe = max(a, T(1.0e-12))
    L = max(one(T) - a, T(1.0e-12))
    D = one(T) - b
    r2 = D / L
    m0_raw = a
    m1_raw = a * r2
    tau = hypot(m0_raw, m1_raw) / (T(2.9) * max(b, T(1.0e-12)))
    if tau > one(T)
        m0 = m0_raw / tau
        m1 = m1_raw / tau
    else
        m0 = m0_raw
        m1 = m1_raw
    end
    if h < zero(T)
        return (m0 / a_safe) * h
    elseif h < a
        t = h / a_safe
        t2 = t * t
        t3 = t2 * t
        return (T(3) * t2 - T(2) * t3) * b +
               (t - T(2) * t2 + t3) * m0 +
               (-t2 + t3) * m1
    else
        m_a = m1 / a_safe
        u = (h - a) / L
        return b + m_a * L * u + (D - m_a * L) * u * u
    end
end

function _eval_h_eff(
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        u::T,
        h::T,
        v::Int,
        has_2d_def::Bool,
        has_3d_res::Bool
)::T where {T <: AbstractFloat}
    ((!has_2d_def && !has_3d_res) || (!plan.has_tip_gap && !plan.has_hub_gap)) && return h
    if plan.has_tip_gap
        a = plan.a_tip0[v]
        b = _exact_gap_h_at_u(
            cp_def_2d, plan.degs_2d, plan.knots_2d,
            plan.hub_cps, plan.shr_cps, plan.ew_deg, plan.ew_knots,
            plan.is_body_fitted, plan.u_min, plan.u_max, u, plan.delta_tip0;
            is_tip = true
        )
        return _hermite_tip_remap(h, a, b)
    else
        # Symmetric reflection (1 - h) for cantilevered hub clearance
        a = one(T) - plan.a_hub0[v]
        b = one(T) - _exact_gap_h_at_u(
            cp_def_2d, plan.degs_2d, plan.knots_2d,
            plan.hub_cps, plan.shr_cps, plan.ew_deg, plan.ew_knots,
            plan.is_body_fitted, plan.u_min, plan.u_max, u, plan.delta_hub0;
            is_tip = false
        )
        return one(T) - _hermite_tip_remap(one(T) - h, a, b)
    end
end

@inline function _eval_psi_emb(
        plan::FlowpathPlan{T}, c_psi::Vector{T}, v::Int
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for s in 1:16
        acc += plan.psi_w[s, v] * c_psi[plan.psi_idx[s, v]]
    end
    return acc
end

@inline function _eval_psi_blade(
        plan::FlowpathPlan{T}, c_psi::Vector{T}, k::Int
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for s in 1:16
        acc += plan.psi_b_w[s, k] * c_psi[plan.psi_b_idx[s, k]]
    end
    return acc
end

"""
    _build_blade_ift_cache(plan, X_blade_ref) -> _F2DIFTCache

Precompute a blade-only `Const` implicit-function-theorem cache at primal
`X_blade_ref` (`3 × N_blade`) for loop-free Enzyme Forward/Reverse differentiation of
Step 1 meridional inversion.
"""
function _build_blade_ift_cache(
        plan::FlowpathPlan{T},
        X_blade_ref::AbstractMatrix{T}
)::_F2DIFTCache{T} where {T <: AbstractFloat}
    nb = size(X_blade_ref, 2)
    q_star = Vector{SVector{2, T}}(undef, nb)
    xi_star = Vector{SVector{2, T}}(undef, nb)
    is_ext = fill(false, nb)
    ext_ax = zeros(Int, nb)
    J0_inv = Vector{SMatrix{2, 2, T, 4}}(undef, nb)
    g_t_b = fill(SVector{2, T}(zero(T), zero(T)), nb)
    nb == 0 && return _F2DIFTCache{T}(q_star, xi_star, is_ext, ext_ax, J0_inv, g_t_b)
    st, sp, sx = _build_coarse_seed_tree(plan.blk0)
    ext_tol = T(1.0e-10)
    eps_b = T(1.0e-11)
    id2 = SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    @inbounds for k in 1:nb
        gv = plan.blade_verts[k]
        d = SVector{3, T}(X_blade_ref[1, k], X_blade_ref[2, k], X_blade_ref[3, k]) -
            plan.origin
        z = dot(d, plan.e3)
        c1 = dot(d, plan.e1)
        c2 = dot(d, plan.e2)
        r2 = c1 * c1 + c2 * c2
        r = r2 <= T(1.0e-24) ? zero(T) : sqrt(r2)
        q = SVector{2, T}(z, r)
        q_star[k] = q
        seed_xi = SVector{2, T}(
            clamp(plan.u0[gv], zero(T), one(T)),
            _flowpath_v_seed(plan, gv)
        )
        xi, res = invert_ffd_point(
            plan.blk0, q; seed_tree = st, seed_pts = sp, seed_xis = sx,
            seed_xi = seed_xi, tol = T(1.0e-12), max_iter = 50
        )
        if res <= ext_tol
            is_ext[k] = false
            xi_star[k] = xi
            _, J0 = _eval_ffd_val_and_jac(plan.blk0, xi)
            det0 = _mat_det(J0)
            J0_inv[k] = abs(det0) > T(1.0e-24) ? inv(J0) : zero(SMatrix{2, 2, T, 4})
        else
            is_ext[k] = true
            xi_b = _polish_boundary_param(plan.blk0, q, xi)
            xi_star[k] = xi_b
            J0_inv[k] = id2
            u_b = xi_b[1] <= eps_b || xi_b[1] >= one(T) - eps_b
            v_b = xi_b[2] <= eps_b || xi_b[2] >= one(T) - eps_b
            if (v_b && !u_b) || (u_b && !v_b)
                ax = v_b ? 1 : 2
                ext_ax[k] = ax
                p0, J0 = _eval_ffd_val_and_jac(plan.blk0, xi_b)
                tan = SVector{2, T}(J0[1, ax], J0[2, ax])
                t_val = xi_b[ax]
                if t_val > eps_b && t_val < one(T) - eps_b
                    d2p = _eval_ffd_d2_axis(plan.blk0, xi_b, ax)
                    tan_sq = dot(tan, tan)
                    denom = tan_sq - dot(q - p0, d2p)
                    if tan_sq > T(1.0e-24) && abs(denom) > T(1.0e-12) * tan_sq
                        g_t_b[k] = tan / denom
                    end
                end
            end
        end
    end
    return _F2DIFTCache{T}(q_star, xi_star, is_ext, ext_ax, J0_inv, g_t_b)
end

@inline function _eval_ffd_d2_axis(
        ffd::BSplineFFD{2, T}, xi::SVector{2, T}, ax::Int
)::SVector{2, T} where {T <: AbstractFloat}
    pu, pv = ffd.degrees[1], ffd.degrees[2]
    ku, kv = ffd.knots[1], ffd.knots[2]
    cp = ffd.control_points
    nu, nv = size(cp, 2), size(cp, 3)
    su = find_span(nu, pu, xi[1], ku)
    sv = find_span(nv, pv, xi[2], kv)
    if ax == 1
        pu < 2 && return zero(SVector{2, T})
        du = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        ders_basis_funs!(du, su, xi[1], pu, 2, ku)
        basis_funs!(Nv, sv, xi[2], pv, kv)
        d2x = zero(T)
        d2y = zero(T)
        @inbounds for j in 0:pv
            nj = Nv[j + 1]
            ij = sv - pv + j
            for i in 0:pu
                w = du[3, i + 1] * nj
                ii = su - pu + i
                d2x += w * cp[1, ii, ij]
                d2y += w * cp[2, ii, ij]
            end
        end
        return SVector{2, T}(d2x, d2y)
    else
        pv < 2 && return zero(SVector{2, T})
        Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        dv = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
        basis_funs!(Nu, su, xi[1], pu, ku)
        ders_basis_funs!(dv, sv, xi[2], pv, 2, kv)
        d2x = zero(T)
        d2y = zero(T)
        @inbounds for j in 0:pv
            dj = dv[3, j + 1]
            ij = sv - pv + j
            for i in 0:pu
                w = Nu[i + 1] * dj
                ii = su - pu + i
                d2x += w * cp[1, ii, ij]
                d2y += w * cp[2, ii, ij]
            end
        end
        return SVector{2, T}(d2x, d2y)
    end
end

@inline function _compute_blade_dh(
        plan::FlowpathPlan{T}, k::Int, gv::Int, u_t::T, v_t::T
)::T where {T <: AbstractFloat}
    # Preserve constant-span stream surfaces on flowpath/tip-gap blade rows so 3D
    # Cartesian FFD drags cannot inject parasitic radial secant shear into tip gaps or BLs.
    if plan.blade_on_endwall[k] || plan.has_2d_ffd || plan.has_tip_gap ||
       plan.has_hub_gap
        return zero(T)
    end
    h_t = if plan.is_body_fitted
        v_t
    else
        u_hat_t = _flowpath_u_hat(plan, u_t)
        vh, _ = _eval_1d_bspline_val_deriv(plan.hub_cps, plan.ew_deg, plan.ew_knots, u_hat_t)
        vs, _ = _eval_1d_bspline_val_deriv(plan.shr_cps, plan.ew_deg, plan.ew_knots, u_hat_t)
        den = vs - vh
        abs(den) > T(1.0e-12) ? (v_t - vh) / den : v_t
    end
    return clamp(h_t, zero(T), one(T)) - plan.h0[gv]
end

# Loop-free AD-safe blade residual + linear H1 B-spline psi + Stage B pushup.
function _flowpath_blade_to_state_ift!(
        c_psi::Vector{T},
        Q_surf_res::Matrix{T},
        b_surf_res::Vector{SVector{3, T}},
        b_tree_res::Vector{SVector{3, T}},
        X_blade_ref::AbstractMatrix{T},
        plan::FlowpathPlan{T},
        ift_cache::_F2DIFTCache{T}
)::Nothing where {T <: AbstractFloat}
    nb = length(plan.blade_verts)
    if nb == 0 || plan.idw_topo === nothing
        fill!(c_psi, zero(T))
        return nothing
    end
    u_span = max(plan.u_max - plan.u_min, T(1.0e-12))
    inv_uspan = one(T) / u_span
    dth_b = zeros(T, nb)
    du_hat_b = zeros(T, nb)
    dh_b = zeros(T, nb)
    @inbounds for k in 1:nb
        gv = plan.blade_verts[k]
        d = SVector{3, T}(X_blade_ref[1, k], X_blade_ref[2, k], X_blade_ref[3, k]) -
            plan.origin
        z = dot(d, plan.e3)
        c1 = dot(d, plan.e1)
        c2 = dot(d, plan.e2)
        r2 = c1 * c1 + c2 * c2
        r = r2 <= T(1.0e-24) ? zero(T) : sqrt(r2)
        if r > T(1.0e-12)
            ct0 = plan.cos_th0[gv]
            st0 = plan.sin_th0[gv]
            cos_d = (c1 * ct0 + c2 * st0) / r
            sin_d = (-c1 * st0 + c2 * ct0) / r
            dth_b[k] = atan(sin_d, cos_d)
        end
        q = SVector{2, T}(z, r)
        dq = q - ift_cache.q_star[k]
        xi_t = if !ift_cache.is_ext[k]
            ift_cache.xi_star[k] + ift_cache.J0_inv[k] * dq
        else
            ax = ift_cache.ext_ax[k]
            xb = ift_cache.xi_star[k]
            if ax == 1
                SVector{2, T}(clamp(xb[1] + dot(ift_cache.g_t_b[k], dq), zero(T), one(T)),
                    xb[2])
            elseif ax == 2
                SVector{2, T}(xb[1],
                    clamp(xb[2] + dot(ift_cache.g_t_b[k], dq), zero(T), one(T)))
            else
                xb
            end
        end
        u_t = xi_t[1]
        v_t = xi_t[2]
        du_hat_b[k] = (u_t - plan.u0[gv]) * inv_uspan
        dh_b[k] = _compute_blade_dh(plan, k, gv, u_t, v_t)
    end
    np = length(c_psi)
    @inbounds for p in 1:np
        acc = zero(T)
        for k in 1:nb
            acc += plan.M_psi[p, k] * dth_b[k]
        end
        c_psi[p] = acc
    end
    @inbounds for k in 1:nb
        dth_res = dth_b[k] - _eval_psi_blade(plan, c_psi, k)
        bs = SVector{3, T}(
            plan.L_m * du_hat_b[k], plan.r_mean * dth_res, plan.H_m * dh_b[k]
        )
        b_surf_res[k] = bs
        Q_surf_res[1, k] = plan.q_surf0[1, k] + bs[1]
        Q_surf_res[2, k] = plan.q_surf0[2, k] + bs[2]
        Q_surf_res[3, k] = plan.q_surf0[3, k] + bs[3]
    end
    _pushup_single!(b_tree_res, b_surf_res, plan.idw_topo)
    return nothing
end

"""
    update_flowpath_state!(state, plan, cp_def_2d, X_blade_ref; has_3d_res=false, has_2d_def=false) -> nothing

Populate `state::FlowpathState` from deformed 2D meridional control points `cp_def_2d`
and reference-space deformed blade coordinates `X_blade_ref` (`3 × N_blade`).
When `!has_3d_res`, Stage B residual pushup and `ψ` fitting are skipped structurally (`0 ms`).
"""
function update_flowpath_state!(
        state::FlowpathState{T},
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        X_blade_ref::Union{Nothing, AbstractMatrix{T}};
        has_3d_res::Bool = false,
        has_2d_def::Bool = false
)::Nothing where {T <: AbstractFloat}
    copyto!(state.cp_def_2d, cp_def_2d)
    state.has_2d_def = has_2d_def
    if !has_3d_res || !plan.has_blade || plan.idw_topo === nothing ||
       X_blade_ref === nothing
        state.has_3d_res = false
        fill!(state.c_psi, zero(T))
        return nothing
    end
    state.has_3d_res = true
    nb = length(plan.blade_verts)
    u_span = max(plan.u_max - plan.u_min, T(1.0e-12))
    inv_uspan = one(T) / u_span
    st, sp, sx = _build_coarse_seed_tree(plan.blk0)
    dth_b = zeros(T, nb)
    du_hat_b = zeros(T, nb)
    dh_b = zeros(T, nb)
    @inbounds for k in 1:nb
        gv = plan.blade_verts[k]
        d = SVector{3, T}(X_blade_ref[1, k], X_blade_ref[2, k], X_blade_ref[3, k]) -
            plan.origin
        z = dot(d, plan.e3)
        c1 = dot(d, plan.e1)
        c2 = dot(d, plan.e2)
        r2 = c1 * c1 + c2 * c2
        r = r2 <= T(1.0e-24) ? zero(T) : sqrt(r2)
        if r > T(1.0e-12)
            ct0 = plan.cos_th0[gv]
            st0 = plan.sin_th0[gv]
            dth_b[k] = atan((-c1 * st0 + c2 * ct0) / r, (c1 * ct0 + c2 * st0) / r)
        end
        seed_xi = SVector{2, T}(
            clamp(plan.u0[gv], zero(T), one(T)),
            _flowpath_v_seed(plan, gv)
        )
        xi_t, res_t = invert_ffd_point(
            plan.blk0, SVector{2, T}(z, r);
            seed_tree = st, seed_pts = sp, seed_xis = sx,
            seed_xi = seed_xi, tol = T(1.0e-12), max_iter = 50
        )
        if res_t > T(1.0e-10)
            xi_t = _polish_boundary_param(plan.blk0, SVector{2, T}(z, r), xi_t)
        end
        u_t = xi_t[1]
        v_t = xi_t[2]
        du_hat_b[k] = (u_t - plan.u0[gv]) * inv_uspan
        dh_b[k] = _compute_blade_dh(plan, k, gv, u_t, v_t)
    end
    mul!(state.c_psi, plan.M_psi, dth_b)
    @inbounds for k in 1:nb
        dth_res = dth_b[k] - _eval_psi_blade(plan, state.c_psi, k)
        bs = SVector{3, T}(
            plan.L_m * du_hat_b[k], plan.r_mean * dth_res, plan.H_m * dh_b[k]
        )
        state.b_surf_res[k] = bs
        state.Q_surf_res[1, k] = plan.q_surf0[1, k] + bs[1]
        state.Q_surf_res[2, k] = plan.q_surf0[2, k] + bs[2]
        state.Q_surf_res[3, k] = plan.q_surf0[3, k] + bs[3]
    end
    _pushup_single!(state.b_tree_res, state.b_surf_res, plan.idw_topo)
    return nothing
end

function _flowpath_meridional_at(
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        u1::T,
        h_in::T,
        v::Int,
        has_2d_def::Bool,
        has_res::Bool
)::Tuple{T, T} where {T <: AbstractFloat}
    @inbounds begin
        h1 = _eval_h_eff(plan, cp_def_2d, u1, h_in, v, has_2d_def, has_res)
        v1 = if plan.is_body_fitted
            h1
        else
            u_hat1 = _flowpath_u_hat(plan, u1)
            vh, _ = _eval_1d_bspline_val_deriv(
                plan.hub_cps, plan.ew_deg, plan.ew_knots, u_hat1
            )
            vs, _ = _eval_1d_bspline_val_deriv(
                plan.shr_cps, plan.ew_deg, plan.ew_knots, u_hat1
            )
            (one(T) - h1) * vh + h1 * vs
        end
        uc = clamp(u1, zero(T), one(T))
        vc = clamp(v1, zero(T), one(T))
        if plan.is_ext[v]
            xi_b = plan.ext_xi[v]
            p0, p1, R = _exterior_rot_2d_cp(
                plan.cp0_2d, cp_def_2d, plan.degs_2d, plan.knots_2d, xi_b
            )
            p_base = eval_bspline_surface(
                plan.cp0_2d, uc, vc,
                plan.degs_2d[1], plan.degs_2d[2],
                plan.knots_2d[1], plan.knots_2d[2], Val(2)
            )
            q_eff = p_base + plan.ext_off[v]
            q_new = p1 + R * (q_eff - p0)
            return (q_new[1], max(zero(T), q_new[2]))
        else
            p1 = eval_bspline_surface(
                cp_def_2d, uc, vc,
                plan.degs_2d[1], plan.degs_2d[2],
                plan.knots_2d[1], plan.knots_2d[2], Val(2)
            )
            return (p1[1], max(zero(T), p1[2]))
        end
    end
end

function _flowpath_meridional_2d(
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        v::Int,
        has_2d_def::Bool
)::Tuple{T, T} where {T <: AbstractFloat}
    return _flowpath_meridional_at(
        plan, cp_def_2d, plan.u0[v], plan.h0[v], v, has_2d_def, false
    )
end

function _flowpath_stage_a_range!(
        X_out::AbstractMatrix{T},
        Q_res_buf::AbstractMatrix{T},
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        c_psi::Vector{T},
        phase::Vector{T},
        has_3d_res::Bool,
        has_2d_def::Bool,
        node_indices::AbstractVector{Int},
        k_lo::Int,
        k_hi::Int
)::Nothing where {T <: AbstractFloat}
    u_span = plan.u_max - plan.u_min
    du_scale = u_span / max(plan.L_m, T(1.0e-12))
    inv_rm = one(T) / max(plan.r_mean, T(1.0e-12))
    inv_Hm = one(T) / max(plan.H_m, T(1.0e-12))
    has_res = has_3d_res && plan.has_blade && plan.idw_topo !== nothing
    has_phase = !isempty(phase)
    @inbounds for k in k_lo:k_hi
        v = node_indices[k]
        if has_res
            du = (plan.s_u[v] * du_scale) * (Q_res_buf[1, k] - plan.q_vol0[1, v])
            dt_res = inv_rm * (Q_res_buf[2, k] - plan.q_vol0[2, v])
            dh = (plan.s_h[v] * inv_Hm) * (Q_res_buf[3, k] - plan.q_vol0[3, v])
            psi_v = _eval_psi_emb(plan, c_psi, v)
        else
            du = zero(T)
            dt_res = zero(T)
            dh = zero(T)
            psi_v = zero(T)
        end
        z1, r1 = _flowpath_meridional_at(
            plan, cp_def_2d, plan.u0[v] + du, plan.h0[v] + dh, v, has_2d_def, has_res
        )
        dth_raw = psi_v + dt_res
        if has_phase
            pe = plan.phase_transport.emb[v]
            if pe.idx > 0
                dth_raw += pe.a * phase[pe.idx] + pe.b * phase[pe.idx + 1]
            end
        end
        dth = plan.s_th[v] * dth_raw
        sd, cd = sincos(dth)
        c0 = plan.cos_th0[v]
        s0 = plan.sin_th0[v]
        c_tot = c0 * cd - s0 * sd
        s_tot = s0 * cd + c0 * sd
        xn = plan.origin + z1 * plan.e3 + r1 * (c_tot * plan.e1 + s_tot * plan.e2)
        X_out[1, k] = xn[1]
        X_out[2, k] = xn[2]
        X_out[3, k] = xn[3]
    end
    return nothing
end

# Serial positional AD-safe entry point shared verbatim by primal, Forward AD, and Reverse AD.
function _evaluate_mesh_kernel!(
        X_out::AbstractMatrix{T},
        Q_res_buf::AbstractMatrix{T},
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        c_psi::Vector{T},
        Q_surf_res::Matrix{T},
        b_surf_res::Vector{SVector{3, T}},
        b_tree_res::Vector{SVector{3, T}},
        has_3d_res::Bool,
        has_2d_def::Bool,
        node_indices::AbstractVector{Int},
        threaded::Bool
)::Nothing where {T <: AbstractFloat}
    n_sub = length(node_indices)
    n_sub == 0 && return nothing
    has_res = has_3d_res && plan.has_blade && plan.idw_topo !== nothing
    if has_res
        _eval_idwarp_tree_subset_kernel!(
            Q_res_buf, plan.q_vol0, Q_surf_res,
            plan.M_surf_eye, b_surf_res, plan.M_tree_eye, b_tree_res,
            plan.idw_topo, node_indices, threaded, plan.idw_topo.n_chunks
        )
    end
    phase = _eval_duct_phase_transport(plan.phase_transport, plan, cp_def_2d, has_2d_def)
    _flowpath_stage_a_range!(
        X_out, Q_res_buf, plan, cp_def_2d, c_psi, phase,
        has_3d_res, has_2d_def,
        node_indices, 1, n_sub
    )
    return nothing
end

# Threaded primal dispatcher; delegates to the serial AD kernel when single-threaded.
function _evaluate_mesh_primal!(
        X_out::AbstractMatrix{T},
        Q_res_buf::AbstractMatrix{T},
        plan::FlowpathPlan{T},
        cp_def_2d::Array{T, 3},
        c_psi::Vector{T},
        Q_surf_res::Matrix{T},
        b_surf_res::Vector{SVector{3, T}},
        b_tree_res::Vector{SVector{3, T}},
        has_3d_res::Bool,
        has_2d_def::Bool,
        node_indices::AbstractVector{Int},
        threaded::Bool,
        stage_a_threaded::Bool
)::Nothing where {T <: AbstractFloat}
    n_sub = length(node_indices)
    n_sub == 0 && return nothing
    if !stage_a_threaded || Threads.nthreads() <= 1 || n_sub < 256
        return _evaluate_mesh_kernel!(
            X_out, Q_res_buf, plan, cp_def_2d, c_psi,
            Q_surf_res, b_surf_res, b_tree_res,
            has_3d_res, has_2d_def, node_indices, threaded
        )
    end
    has_res = has_3d_res && plan.has_blade && plan.idw_topo !== nothing
    if has_res
        _eval_idwarp_tree_subset_kernel!(
            Q_res_buf, plan.q_vol0, Q_surf_res,
            plan.M_surf_eye, b_surf_res, plan.M_tree_eye, b_tree_res,
            plan.idw_topo, node_indices, threaded, plan.idw_topo.n_chunks
        )
    end
    phase = _eval_duct_phase_transport(plan.phase_transport, plan, cp_def_2d, has_2d_def)
    nc = min(Threads.nthreads(), n_sub)
    Threads.@threads :static for c in 1:nc
        _flowpath_stage_a_range!(
            X_out, Q_res_buf, plan, cp_def_2d, c_psi, phase,
            has_3d_res, has_2d_def,
            node_indices, div((c - 1) * n_sub, nc) + 1, div(c * n_sub, nc)
        )
    end
    return nothing
end

"""
    evaluate_mesh!(X_out, plan, state, node_indices; threaded = true, stage_a_threaded = threaded) -> nothing

Single authoritative feed-forward flowpath deformation kernel evaluating Stage A (`G_α`
with exact local shroud-normal `C¹` monotone `h_eff` and blade-adapted folded cubic
B-spline `ψ`) composed with Stage B (`Blade`-only condensed k-d tree `M=0` residual IDWarp with
analytic wall damping `s_u, s_h`).

Writes deformed 3D coordinates for `v = node_indices[k]` into `X_out[:, k]`. Passing
surface indices (preview / constraints) or `1:N_vol` (volume) executes the identical
arithmetic, guaranteeing `0.000 mm` preview-to-volume parity.
"""
function evaluate_mesh!(
        X_out::AbstractMatrix{T},
        plan::FlowpathPlan{T},
        state::FlowpathState{T},
        node_indices::AbstractVector{Int};
        threaded::Bool = true,
        stage_a_threaded::Bool = threaded
)::Nothing where {T <: AbstractFloat}
    n_sub = length(node_indices)
    n_sub == 0 && return nothing
    if !state.has_3d_res && !state.has_2d_def
        @inbounds for k in 1:n_sub
            v = node_indices[k]
            X_out[1, k] = plan.X_vol0[1, v]
            X_out[2, k] = plan.X_vol0[2, v]
            X_out[3, k] = plan.X_vol0[3, v]
        end
        return nothing
    end
    Q_res_buf = (state.has_3d_res && plan.has_blade && plan.idw_topo !== nothing) ?
                Matrix{T}(undef, 3, n_sub) : Matrix{T}(undef, 3, 0)
    return _evaluate_mesh_primal!(
        X_out, Q_res_buf, plan, state.cp_def_2d, state.c_psi,
        state.Q_surf_res, state.b_surf_res, state.b_tree_res,
        state.has_3d_res, state.has_2d_def, node_indices, threaded, stage_a_threaded
    )
end
