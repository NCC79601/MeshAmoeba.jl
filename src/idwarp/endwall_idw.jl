struct _MonotoneCubicMap{T <: AbstractFloat}
    x::Vector{T}
    y::Vector{T}
    m::Vector{T}
end

# Fritsch-Carlson monotone piecewise cubic Hermite interpolant (strictly monotone, C¹).
function _build_pchip(x::Vector{T}, y::Vector{T})::_MonotoneCubicMap{T} where {T <:
                                                                               AbstractFloat}
    n = length(x)
    n >= 2 || throw(ArgumentError("Monotone map requires at least 2 points."))
    h = Vector{T}(undef, n - 1)
    d = Vector{T}(undef, n - 1)
    @inbounds for k in 1:(n - 1)
        hk = x[k + 1] - x[k]
        hk > zero(T) ||
            throw(ArgumentError("Monotone map knots must be strictly increasing."))
        h[k] = hk
        d[k] = (y[k + 1] - y[k]) / hk
    end
    m = zeros(T, n)
    if n == 2
        m[1] = d[1]
        m[2] = d[1]
        return _MonotoneCubicMap{T}(x, y, m)
    end
    @inbounds for k in 2:(n - 1)
        if d[k - 1] * d[k] > zero(T)
            w1 = T(2) * h[k] + h[k - 1]
            w2 = h[k] + T(2) * h[k - 1]
            m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k])
        end
    end
    @inbounds begin
        m1 = ((T(2) * h[1] + h[2]) * d[1] - h[1] * d[2]) / (h[1] + h[2])
        m[1] = sign(m1) != sign(d[1]) ? zero(T) :
               (abs(m1) > T(3) * abs(d[1]) ? T(3) * d[1] : m1)
        mn = ((T(2) * h[n - 1] + h[n - 2]) * d[n - 1] - h[n - 1] * d[n - 2]) /
             (h[n - 1] + h[n - 2])
        m[n] = sign(mn) != sign(d[n - 1]) ? zero(T) :
               (abs(mn) > T(3) * abs(d[n - 1]) ? T(3) * d[n - 1] : mn)
    end
    return _MonotoneCubicMap{T}(x, y, m)
end

@inline function _eval_pchip(mp::_MonotoneCubicMap{T}, xq::T)::T where {T <: AbstractFloat}
    x, y, m = mp.x, mp.y, mp.m
    n = length(x)
    @inbounds begin
        xq <= x[1] && return y[1] + (xq - x[1]) * m[1]
        xq >= x[n] && return y[n] + (xq - x[n]) * m[n]
        lo, hi = 1, n
        while hi - lo > 1
            mid = (lo + hi) >>> 1
            x[mid] <= xq ? (lo = mid) : (hi = mid)
        end
        hk = x[lo + 1] - x[lo]
        t = (xq - x[lo]) / hk
        t2 = t * t
        t3 = t2 * t
        h00 = T(2) * t3 - T(3) * t2 + one(T)
        h10 = t3 - T(2) * t2 + t
        h01 = -T(2) * t3 + T(3) * t2
        h11 = t3 - t2
        return h00 * y[lo] + h10 * hk * m[lo] + h01 * y[lo + 1] + h11 * hk * m[lo + 1]
    end
end

"""
    EndwallIDWState{T <: AbstractFloat, G <: AbstractSymmetryGroup{2}}

Immutable precomputed state for pure-algebraic 2D endwall surface deformation in either
the conformal `(σ, θ)` metric (`dσ = ds_m / r`) or arc-length metric (`dσ = ds_m / r_ref`)
with automatic fallback when `min(r) <= axis_tol`. Supports component-wise freezing
(`freeze_u_indices`, `freeze_theta_indices`), periodic `θ` windowing, and closed-form
2D `SO(2)` local blade rotations.
"""
struct EndwallIDWState{T <: AbstractFloat, G <: AbstractSymmetryGroup{2}}
    sigma_of_u::_MonotoneCubicMap{T}
    u_of_sigma::_MonotoneCubicMap{T}
    u0::Vector{T}
    theta0::Vector{T}
    sigma0::Vector{T}
    blade_src_indices::Vector{Int}
    fixed_src_indices::Vector{Int}
    freeze_u_indices::Vector{Int}
    freeze_theta_indices::Vector{Int}
    blade_weights::Vector{T}
    fixed_weights::Vector{T}
    freeze_u_weights::Vector{T}
    freeze_theta_weights::Vector{T}
    blade_t0::Vector{SVector{2, T}}
    closed_blade_loop::Bool
    L_def::T
    alpha_2d::T
    a_exp::T
    b_exp::T
    local_rotation_2d::Bool
    metric::Symbol
    symmetry::G
    node_role::Vector{Int8}
    node_src_pos::Vector{Int}
    node_freeze_u::Vector{Bool}
    node_freeze_theta::Vector{Bool}
end

"""
    EndwallIDWWorkspace{T <: AbstractFloat}

Preallocated online scratch buffers for zero-allocation, `Enzyme`-differentiable
[`eval_endwall_idw!`](@ref).
"""
struct EndwallIDWWorkspace{T <: AbstractFloat}
    src_q0::Matrix{T}
    src_q::Matrix{T}
    M_blade::Vector{SMatrix{2, 2, T, 4}}
    b_blade::Vector{SVector{2, T}}
end

function EndwallIDWWorkspace(state::EndwallIDWState{T}) where {T <: AbstractFloat}
    nb = length(state.blade_src_indices)
    id2 = SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    return EndwallIDWWorkspace{T}(
        zeros(T, 2, nb), zeros(T, 2, nb), fill(id2, nb), zeros(SVector{2, T}, nb)
    )
end

function _build_endwall_metric_maps(
        curve0::MeridionalCurve{T}, metric::Symbol, axis_tol::T
) where {T <: AbstractFloat}
    (metric === :auto || metric === :conformal || metric === :arc_length) ||
        throw(ArgumentError("metric must be :auto, :conformal, or :arc_length, got :$metric."))
    u_min = curve0.knots[curve0.degree + 1]
    u_max = curve0.knots[size(curve0.cps, 2) + 1]
    n_samp = max(65, 8 * size(curve0.cps, 2))
    us = collect(range(u_min, u_max; length = n_samp))
    rs = Vector{T}(undef, n_samp)
    ds = zeros(T, n_samp - 1)
    prev = eval_meridional_curve(curve0, us[1])
    rs[1] = prev[2]
    @inbounds for k in 2:n_samp
        cur = eval_meridional_curve(curve0, us[k])
        rs[k] = cur[2]
        ds[k - 1] = hypot(cur[1] - prev[1], cur[2] - prev[2])
        prev = cur
    end
    min_r = minimum(rs)
    eff_metric = if metric === :auto
        min_r <= axis_tol ? :arc_length : :conformal
    else
        metric
    end
    if eff_metric === :conformal && min_r <= zero(T)
        throw(ArgumentError("Conformal metric requires strictly positive radius."))
    end
    sigmas = zeros(T, n_samp)
    r_ref = max(sum(rs) / T(n_samp), axis_tol)
    @inbounds for k in 2:n_samp
        inc = if eff_metric === :conformal
            T(0.5) * (one(T) / max(rs[k - 1], axis_tol) + one(T) / max(rs[k], axis_tol)) *
            ds[k - 1]
        else
            ds[k - 1] / r_ref
        end
        sigmas[k] = sigmas[k - 1] + max(inc, floatmin(T))
    end
    return (_build_pchip(us, sigmas), _build_pchip(sigmas, us), eff_metric)
end

function _build_curve_tangent(
        q::Matrix{T}, i::Int, closed::Bool
)::SVector{2, T} where {T <: AbstractFloat}
    n = size(q, 2)
    n <= 1 && return SVector{2, T}(one(T), zero(T))
    i_prev = i == 1 ? (closed ? n : 1) : i - 1
    i_next = i == n ? (closed ? 1 : n) : i + 1
    t = @inbounds SVector{2, T}(q[1, i_next] - q[1, i_prev], q[2, i_next] - q[2, i_prev])
    tn = norm(t)
    return tn > floatmin(T) ? t / tn : SVector{2, T}(one(T), zero(T))
end

function _boundary_ring_arclength_weights(
        indices::Vector{Int},
        sigma0::Vector{T},
        theta0::Vector{T},
        fallback_w::T
)::Vector{T} where {T <: AbstractFloat}
    m = length(indices)
    m == 0 && return T[]
    w = Vector{T}(undef, m)
    if m == 1
        w[1] = fallback_w
        return w
    end
    @inbounds for a in 1:m
        ia = indices[a]
        sa = sigma0[ia]
        ta = theta0[ia]
        d1 = typemax(T)
        d2 = typemax(T)
        for b in 1:m
            b == a && continue
            ib = indices[b]
            d = hypot(sigma0[ib] - sa, theta0[ib] - ta)
            if d < d1
                d2 = d1
                d1 = d
            elseif d < d2
                d2 = d
            end
        end
        avg_d = m >= 3 ? T(0.5) * (d1 + d2) : d1
        w[a] = max(avg_d, fallback_w)
    end
    return w
end

"""
    EndwallIDWState(curve0, u0, theta0, blade_src_indices, fixed_src_indices; kwargs...)

Construct an [`EndwallIDWState`](@ref) over baseline meridional curve `curve0` and
endwall node parameters `(u0, theta0)`. `blade_src_indices` should be ordered along the
blade-endwall junction curve.
"""
function EndwallIDWState(
        curve0::MeridionalCurve{T},
        u0::Vector{T}, theta0::Vector{T},
        blade_src_indices::Vector{Int},
        fixed_src_indices::Vector{Int} = Int[];
        freeze_u_indices::Vector{Int} = Int[],
        freeze_theta_indices::Vector{Int} = Int[],
        pitch_theta::T = zero(T),
        window_periods::Int = 3,
        alpha_2d::T = T(0.20),
        a_exp::T = T(3.0),
        b_exp::T = T(5.0),
        local_rotation_2d::Bool = true,
        closed_blade_loop::Bool = false,
        metric::Symbol = :auto,
        axis_tol::T = T(1e-6)
) where {T <: AbstractFloat}
    n_nodes = length(u0)
    length(theta0) == n_nodes ||
        throw(ArgumentError("u0 and theta0 must have equal length."))
    s_of_u, u_of_s, eff_metric = _build_endwall_metric_maps(curve0, metric, axis_tol)
    sigma0 = T[_eval_pchip(s_of_u, u) for u in u0]
    nb = length(blade_src_indices)
    q_blade = Matrix{T}(undef, 2, nb)
    @inbounds for (k, idx) in enumerate(blade_src_indices)
        q_blade[1, k] = sigma0[idx]
        q_blade[2, k] = theta0[idx]
    end
    blade_w = if nb >= 2
        n_seg = closed_blade_loop ? nb : nb - 1
        segs = Matrix{Int}(undef, 2, n_seg)
        for s in 1:(nb - 1)
            segs[1, s] = s
            segs[2, s] = s + 1
        end
        if closed_blade_loop
            segs[1, nb] = nb
            segs[2, nb] = 1
        end
        compute_curve_arclength_weights(q_blade, segs)
    else
        ones(T, nb)
    end
    mean_w = nb > 0 ? max(sum(blade_w) / T(nb), floatmin(T)) : one(T)
    blade_t0 = [_build_curve_tangent(q_blade, k, closed_blade_loop) for k in 1:nb]
    fixed_w = _boundary_ring_arclength_weights(fixed_src_indices, sigma0, theta0, mean_w)
    fu_w = _boundary_ring_arclength_weights(freeze_u_indices, sigma0, theta0, mean_w)
    ft_w = _boundary_ring_arclength_weights(freeze_theta_indices, sigma0, theta0, mean_w)

    # Characteristic length from all active source points (blade + fixed + frozen rings) in (σ, θ) metric.
    ring_idxs = unique(vcat(fixed_src_indices, freeze_u_indices, freeze_theta_indices))
    src_pts = hcat(q_blade,
        isempty(ring_idxs) ? zeros(T, 2, 0) :
        vcat(transpose(sigma0[ring_idxs]), transpose(theta0[ring_idxs])))
    L_def = size(src_pts, 2) >= 2 ? compute_l_def(src_pts; factor = one(T)) : one(T)

    sym = pitch_theta > zero(T) ?
          TranslationalPeriodicity(SVector{2, T}(zero(T), pitch_theta);
        window_periods = window_periods) :
          NoSymmetry{2}()

    node_role = zeros(Int8, n_nodes)
    node_src_pos = zeros(Int, n_nodes)
    node_fu = falses(n_nodes)
    node_ft = falses(n_nodes)
    for (k, idx) in enumerate(blade_src_indices)
        node_role[idx] = Int8(1)
        node_src_pos[idx] = k
    end
    for idx in fixed_src_indices
        node_role[idx] = Int8(2)
    end
    for idx in freeze_u_indices
        node_fu[idx] = true
    end
    for idx in freeze_theta_indices
        node_ft[idx] = true
    end

    return EndwallIDWState{T, typeof(sym)}(
        s_of_u, u_of_s, copy(u0), copy(theta0), sigma0,
        copy(blade_src_indices), copy(fixed_src_indices),
        copy(freeze_u_indices), copy(freeze_theta_indices),
        blade_w, fixed_w, fu_w, ft_w, blade_t0, closed_blade_loop,
        L_def, alpha_2d, a_exp, b_exp, local_rotation_2d, eff_metric, sym,
        node_role, node_src_pos, collect(node_fu), collect(node_ft)
    )
end

@inline function _accum_zero_src(
        xq::SVector{2, T}, s_idx::Int, w_src::T, st::EndwallIDWState{T}
)::T where {T <: AbstractFloat}
    @inbounds xs0 = SVector{2, T}(st.sigma0[s_idx], st.theta0[s_idx])
    den = zero(T)
    sym = st.symmetry
    @inbounds for g in 1:n_group_elements(sym)
        xg = group_transform_query(sym, g, xq)
        win = group_window_weight(sym, g, xq, xs0)
        win <= zero(T) && continue
        d = xg - xs0
        dsq = dot(d, d)
        dsq <= floatmin(T) && continue
        den += win * w_src *
               idw_distance_weight(dsq, st.L_def, st.alpha_2d, st.a_exp, st.b_exp)
    end
    return den
end

"""
    eval_endwall_idw!(u_out, theta_out, du_blade, dtheta_blade, state, ws) -> nothing

Evaluate pure-algebraic 2D endwall deformation in `(σ, θ)` space given blade-junction
parameter displacements `(du_blade, dtheta_blade)`. Preserves bit-exact zero-deform
identity, supports component-wise freezing and periodic `θ` windowing, allocates zero
heap bytes, and is natively `Enzyme` Forward & Reverse differentiable.
"""
function eval_endwall_idw!(
        u_out::Vector{T}, theta_out::Vector{T},
        du_blade::Vector{T}, dtheta_blade::Vector{T},
        st::EndwallIDWState{T}, ws::EndwallIDWWorkspace{T}
) where {T <: AbstractFloat}
    nb = length(st.blade_src_indices)
    n_tot = length(st.u0)
    (length(u_out) == n_tot && length(theta_out) == n_tot) ||
        throw(DimensionMismatch("`u_out`/`theta_out` length must equal `length(st.u0)` ($n_tot)."))
    (length(du_blade) == nb && length(dtheta_blade) == nb) ||
        throw(DimensionMismatch("`du_blade`/`dtheta_blade` length must equal `length(st.blade_src_indices)` ($nb)."))
    id2 = SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    @inbounds for k in 1:nb
        idx = st.blade_src_indices[k]
        s0 = st.sigma0[idx]
        t0 = st.theta0[idx]
        s1 = _eval_pchip(st.sigma_of_u, st.u0[idx] + du_blade[k])
        t1 = t0 + dtheta_blade[k]
        ws.src_q0[1, k], ws.src_q0[2, k] = s0, t0
        ws.src_q[1, k], ws.src_q[2, k] = s1, t1
    end
    @inbounds for k in 1:nb
        q0 = SVector{2, T}(ws.src_q0[1, k], ws.src_q0[2, k])
        q1 = SVector{2, T}(ws.src_q[1, k], ws.src_q[2, k])
        Mk = if st.local_rotation_2d && nb >= 2
            t1 = _build_curve_tangent(ws.src_q, k, st.closed_blade_loop)
            rotation_2d_between_tangents(st.blade_t0[k], t1)
        else
            id2
        end
        ws.M_blade[k] = Mk
        ws.b_blade[k] = q1 - Mk * q0
    end

    sym = st.symmetry
    n_grp = n_group_elements(sym)
    @inbounds for i in eachindex(st.u0)
        role = st.node_role[i]
        if role == Int8(1)
            k = st.node_src_pos[i]
            u_out[i] = st.u0[i] + du_blade[k]
            theta_out[i] = st.theta0[i] + dtheta_blade[k]
            continue
        elseif role == Int8(2)
            u_out[i] = st.u0[i]
            theta_out[i] = st.theta0[i]
            continue
        end
        s0 = st.sigma0[i]
        t0 = st.theta0[i]
        xq = SVector{2, T}(s0, t0)
        num_s = zero(T)
        num_t = zero(T)
        den_base = zero(T)
        for k in 1:nb
            xs0 = SVector{2, T}(ws.src_q0[1, k], ws.src_q0[2, k])
            Mk = ws.M_blade[k]
            bk = ws.b_blade[k]
            wk = st.blade_weights[k]
            for g in 1:n_grp
                xg = group_transform_query(sym, g, xq)
                win = group_window_weight(sym, g, xq, xs0)
                win <= zero(T) && continue
                d = xg - xs0
                dsq = dot(d, d)
                w = win * wk *
                    idw_distance_weight(dsq, st.L_def, st.alpha_2d, st.a_exp, st.b_exp)
                disp_g = group_rotate_numerator(sym, g, Mk * xg + bk - xg)
                num_s += w * disp_g[1]
                num_t += w * disp_g[2]
                den_base += w
            end
        end
        for k in eachindex(st.fixed_src_indices)
            den_base += _accum_zero_src(xq, st.fixed_src_indices[k], st.fixed_weights[k], st)
        end
        den_s = den_base
        for k in eachindex(st.freeze_u_indices)
            den_s += _accum_zero_src(xq, st.freeze_u_indices[k], st.freeze_u_weights[k], st)
        end
        den_t = den_base
        for k in eachindex(st.freeze_theta_indices)
            den_t += _accum_zero_src(
                xq, st.freeze_theta_indices[k], st.freeze_theta_weights[k], st
            )
        end
        d_sigma = st.node_freeze_u[i] || den_s <= zero(T) ? zero(T) : num_s / den_s
        d_theta = st.node_freeze_theta[i] || den_t <= zero(T) ? zero(T) : num_t / den_t
        u_out[i] = st.u0[i] + (_eval_pchip(st.u_of_sigma, s0 + d_sigma) -
                    _eval_pchip(st.u_of_sigma, s0))
        theta_out[i] = t0 + d_theta
    end
    return nothing
end
