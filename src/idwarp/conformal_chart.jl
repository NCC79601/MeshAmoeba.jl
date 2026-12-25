# Normalized cylindrical conformal flowpath chart q = (sigma, theta, eta)
# parameterized by a 2D meridional B-spline FFD block and normalized spanwise
# endwall curves v_tilde in [0, 1].

const _CF_GL8_X = (
    0.019855071751231884, 0.10166676129318663, 0.2372337950418355, 0.4082826787521751,
    0.5917173212478249, 0.7627662049581645, 0.8983332387068134, 0.9801449282487681
)
const _CF_GL8_W = (
    0.05061426814518813, 0.11119051722668723, 0.15685332293894364, 0.181341891689181,
    0.181341891689181, 0.15685332293894364, 0.11119051722668723, 0.05061426814518813
)

struct _BoundaryCurveV{T <: AbstractFloat}
    us::Vector{T}
    vs::Vector{T}
end

function _build_boundary_curve_v(
        ur::AbstractVector{T}, vr::AbstractVector{T}
)::_BoundaryCurveV{T} where {T <: AbstractFloat}
    isempty(ur) && return _BoundaryCurveV{T}(T[zero(T), one(T)], T[zero(T), zero(T)])
    ord = sortperm(ur)
    us = T[]
    vs_sum = T[]
    vs_cnt = Int[]
    tol = T(1.0e-6)
    for i in ord
        u = ur[i]
        v = vr[i]
        if isempty(us) || u - us[end] > tol
            push!(us, u)
            push!(vs_sum, v)
            push!(vs_cnt, 1)
        else
            vs_sum[end] += v
            vs_cnt[end] += 1
        end
    end
    vs = T[vs_sum[k] / T(vs_cnt[k]) for k in eachindex(us)]
    return _BoundaryCurveV{T}(us, vs)
end

@inline function _eval_boundary_v(bc::_BoundaryCurveV{T}, u::T)::T where {T <:
                                                                          AbstractFloat}
    us, vs = bc.us, bc.vs
    u <= us[1] && return vs[1]
    u >= us[end] && return vs[end]
    lo = 1
    hi = length(us)
    @inbounds while hi - lo > 1
        mid = (lo + hi) >>> 1
        us[mid] <= u ? (lo = mid) : (hi = mid)
    end
    @inbounds begin
        t = (u - us[lo]) / max(us[hi] - us[lo], T(1.0e-15))
        return (one(T) - t) * vs[lo] + t * vs[hi]
    end
end

@inline function _v_from_vtilde(
        vt::T, u::T, hub::_BoundaryCurveV{T},
        shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    vh = _eval_boundary_v(hub, u)
    return vh + vt * (_eval_boundary_v(shroud, u) - vh)
end

@inline function _vtilde_from_v(
        v::T, u::T, hub::_BoundaryCurveV{T},
        shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    vh = _eval_boundary_v(hub, u)
    return (v - vh) / max(_eval_boundary_v(shroud, u) - vh, T(1.0e-12))
end

@inline function _cf_to_cyl(
        x::SVector{3, T},
        orig::SVector{3, T},
        e1::SVector{3, T},
        e2::SVector{3, T},
        e3::SVector{3, T}
) where {T <: AbstractFloat}
    d = x - orig
    c1 = dot(d, e1)
    c2 = dot(d, e2)
    return dot(d, e3), hypot(c1, c2), atan(c2, c1)
end

@inline function _cf_from_cyl(
        z::T, r::T, th::T,
        orig::SVector{3, T}, e1::SVector{3, T}, e2::SVector{3, T},
        e3::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    s, c = sincos(th)
    return orig + z * e3 + r * (c * e1 + s * e2)
end

@inline function _cf_wrap_diff(a::T, b::T)::T where {T <: AbstractFloat}
    return mod(a - b + T(pi), T(2) * T(pi)) - T(pi)
end

function _cf_unique_knots(knots::AbstractVector{T}, a::T, b::T)::Vector{T} where {T <:
                                                                                  AbstractFloat}
    lo, hi = min(a, b), max(a, b)
    tol = T(1.0e-12)
    pts = T[lo]
    for k in knots
        if k > lo + tol && k < hi - tol && k - pts[end] > tol
            push!(pts, k)
        end
    end
    push!(pts, hi)
    return pts
end

"""
    dsigma_du(blk, u, vt, hub, shroud) -> T

Evaluate the conformal meridional metric `dσ/du = ‖∂S/∂u‖ / |r|` along normalized spanwise
coordinate `vt ∈ [0, 1]` with constant-slope exterior extension outside `u ∈ [0, 1]`.
"""
function dsigma_du(
        blk::BSplineFFD{2, T}, u::T, vt::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    uc = clamp(u, zero(T), one(T))
    vc = clamp(_v_from_vtilde(vt, uc, hub, shroud), zero(T), one(T))
    p, J = _eval_ffd_val_and_jac(blk, SVector{2, T}(uc, vc))
    return hypot(J[1, 1], J[2, 1]) / max(abs(p[2]), T(1.0e-12))
end

function _eval_sigma_clamped(
        blk::BSplineFFD{2, T}, u_c::T, u::T, vt::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    ua, ub = clamp(u_c, zero(T), one(T)), clamp(u, zero(T), one(T))
    abs(ub - ua) <= T(1.0e-15) && return zero(T)
    sgn = ub >= ua ? one(T) : -one(T)
    ks = _cf_unique_knots(blk.knots[1], ua, ub)
    total = zero(T)
    @inbounds for s in 1:(length(ks) - 1)
        k0, k1 = ks[s], ks[s + 1]
        dk = k1 - k0
        acc = zero(T)
        for q in 1:8
            tau = k0 + dk * T(_CF_GL8_X[q])
            vc = clamp(_v_from_vtilde(vt, tau, hub, shroud), zero(T), one(T))
            p, J = _eval_ffd_val_and_jac(blk, SVector{2, T}(tau, vc))
            acc += T(_CF_GL8_W[q]) * hypot(J[1, 1], J[2, 1]) / max(abs(p[2]), T(1.0e-12))
        end
        total += sgn * dk * acc
    end
    return total
end

"""
    eval_sigma(blk, u_c, u, vt, hub, shroud) -> T

Evaluate the conformal meridional arc coordinate `σ(u, vt) = ∫_{u_c}^{u} (‖∂S/∂u‖ / r) du`
using 8-point Gauss-Legendre quadrature per knot span, with `C¹` linear extension outside
`u ∈ [0, 1]`.
"""
function eval_sigma(
        blk::BSplineFFD{2, T}, u_c::T, u::T, vt::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    if u < zero(T)
        return _eval_sigma_clamped(blk, u_c, zero(T), vt, hub, shroud) +
               u * dsigma_du(blk, zero(T), vt, hub, shroud)
    elseif u > one(T)
        return _eval_sigma_clamped(blk, u_c, one(T), vt, hub, shroud) +
               (u - one(T)) * dsigma_du(blk, one(T), vt, hub, shroud)
    end
    return _eval_sigma_clamped(blk, u_c, u, vt, hub, shroud)
end

"""
    eval_span_height(blk, u_c, hub, shroud) -> T

Evaluate the reference conformal spanwise height `H₀ = ∫_{v_h(u_c)}^{v_s(u_c)} (‖∂S/∂v‖ / r) dv`.
"""
function eval_span_height(
        blk::BSplineFFD{2, T}, u_c::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T}
)::T where {T <: AbstractFloat}
    uc = clamp(u_c, zero(T), one(T))
    vh = _eval_boundary_v(hub, uc)
    dv = _eval_boundary_v(shroud, uc) - vh
    total = zero(T)
    @inbounds for q in 1:8
        vc = clamp(vh + dv * T(_CF_GL8_X[q]), zero(T), one(T))
        p, J = _eval_ffd_val_and_jac(blk, SVector{2, T}(uc, vc))
        total += T(_CF_GL8_W[q]) * (hypot(J[1, 2], J[2, 2]) * dv) /
                 max(abs(p[2]), T(1.0e-12))
    end
    return max(abs(total), T(1.0e-12))
end

"""
    invert_sigma_1d(blk, u_c, sig_target, vt, u_init, hub, shroud; tol=1e-12, max_iter=20) -> T

Invert the strictly monotone conformal meridional map `σ(u, vt) = sig_target` via damped
1D Newton iteration, returning `u ∈ [0, 1]`.
"""
function invert_sigma_1d(
        blk::BSplineFFD{2, T}, u_c::T, sig_target::T, vt::T, u_init::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T};
        tol::T = T(1.0e-12), max_iter::Int = 20
)::T where {T <: AbstractFloat}
    u = clamp(u_init, zero(T), one(T))
    step_cap = T(0.25)
    for _ in 1:max_iter
        f = _eval_sigma_clamped(blk, u_c, u, vt, hub, shroud) - sig_target
        abs(f) <= tol && break
        df = max(dsigma_du(blk, u, vt, hub, shroud), T(1.0e-12))
        u_next = clamp(u + clamp(-f / df, -step_cap, step_cap), zero(T), one(T))
        u_next == u && break
        u = u_next
    end
    return u
end

"""
    dsigma_deta(blk, u_c, u, vt, H0, hub, shroud; eps=1e-4) -> T

Evaluate the chart-gauge spanwise shear slope `(∂σ/∂η)|_u = (1/H₀)(∂σ/∂ṽ)|_u` using
`[0, 1]`-clamped central (interior) or one-sided (endwall) finite differences.
"""
function dsigma_deta(
        blk::BSplineFFD{2, T}, u_c::T, u::T, vt::T, H0::T,
        hub::_BoundaryCurveV{T}, shroud::_BoundaryCurveV{T};
        eps::T = T(1.0e-4)
)::T where {T <: AbstractFloat}
    v_lo = max(zero(T), vt - eps)
    v_hi = min(one(T), vt + eps)
    dv = v_hi - v_lo
    dv <= zero(T) && return zero(T)
    s_lo = _eval_sigma_clamped(blk, u_c, u, v_lo, hub, shroud)
    s_hi = _eval_sigma_clamped(blk, u_c, u, v_hi, hub, shroud)
    return (s_hi - s_lo) / (dv * max(H0, T(1.0e-12)))
end

@inline function _cf_for_each(f, n::Int, threaded::Bool, min_par::Int = 256)
    if threaded && n >= min_par
        Threads.@threads :static for j in 1:n
            f(j)
        end
    else
        for j in 1:n
            f(j)
        end
    end
    return nothing
end

function _ffd2d_span_scale(blk::BSplineFFD{2, T})::T where {T <: AbstractFloat}
    cp = blk.control_points
    mn1, mx1 = T(Inf), T(-Inf)
    mn2, mx2 = T(Inf), T(-Inf)
    @inbounds for k in axes(cp, 3), j in axes(cp, 2)

        p1, p2 = cp[1, j, k], cp[2, j, k]
        p1 < mn1 && (mn1 = p1)
        p1 > mx1 && (mx1 = p1)
        p2 < mn2 && (mn2 = p2)
        p2 > mx2 && (mx2 = p2)
    end
    return max(hypot(mx1 - mn1, mx2 - mn2), one(T))
end

"""
    ConformalFlowpathChart{T <: AbstractFloat}

Cached normalized cylindrical conformal chart `q = (σ, θ, η)` for one turbomachinery
zone, mapping physical coordinates `(x, y, z)` to `(σ, θ, η)` through an enclosing 2D
meridional `BSplineFFD{2, T}` and spanwise endwall curves `ṽ ∈ [0, 1]`.
"""
struct ConformalFlowpathChart{T <: AbstractFloat}
    orig::SVector{3, T}
    e1::SVector{3, T}
    e2::SVector{3, T}
    e3::SVector{3, T}
    th_ref::T
    u_c::T
    H0::T
    hub_curve::_BoundaryCurveV{T}
    shroud_curve::_BoundaryCurveV{T}
    blk0::BSplineFFD{2, T}
    st0::FlatAABBTree{2, T}
    sp0::Vector{SVector{2, T}}
    sx0::Vector{SVector{2, T}}
    u0::Vector{T}
    v0_raw::Vector{T}
    vt0::Vector{T}
    sig0::Vector{T}
    th0::Vector{T}
    eta0::Vector{T}
    s0_vert::Vector{T}
    hub_verts::Vector{Int}
    shroud_verts::Vector{Int}
end

"""
    build_conformal_flowpath_chart(X_vol0, blk0, cs, blade_verts, hub_verts, shroud_verts;
                                   threaded=true) -> Union{Nothing, ConformalFlowpathChart{T}}

Build and cache the baseline normalized conformal chart `q₀ = Φ₀(X_vol0)` for a cylindrical
turbomachinery zone. Returns `nothing` when any zone vertex lies outside the parameter
domain `[0, 1]²` of `blk0` (partial-passage 2D FFD), allowing safe fallback to explicit
meridional mapping without clamping exterior ducts.
"""
function build_conformal_flowpath_chart(
        X_vol0::AbstractMatrix{T},
        blk0::BSplineFFD{2, T},
        cs::CylindricalCoordSystem,
        blade_verts::AbstractVector{Int},
        hub_verts::AbstractVector{Int},
        shroud_verts::AbstractVector{Int};
        threaded::Bool = true
)::Union{Nothing, ConformalFlowpathChart{T}} where {T <: AbstractFloat}
    nv = size(X_vol0, 2)
    orig = SVector{3, T}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, T}(cs.axis))

    sum_s, sum_c = zero(T), zero(T)
    ref_verts = isempty(blade_verts) ? (1:nv) : blade_verts
    @inbounds for v in ref_verts
        x = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v])
        _, _, th = _cf_to_cyl(x, orig, e1, e2, e3)
        s, c = sincos(th)
        sum_s += s
        sum_c += c
    end
    th_ref = atan(sum_s, sum_c)

    st0, sp0, sx0 = _build_coarse_seed_tree(blk0)
    u0 = Vector{T}(undef, nv)
    v0_raw = Vector{T}(undef, nv)
    th0 = Vector{T}(undef, nv)
    max_res_loc = zeros(T, max(1, Threads.maxthreadid()))

    _cf_for_each(nv, threaded) do j
        tid = Threads.threadid()
        @inbounds begin
            x = SVector{3, T}(X_vol0[1, j], X_vol0[2, j], X_vol0[3, j])
            zz, rr, th = _cf_to_cyl(x, orig, e1, e2, e3)
            xi, res = invert_ffd_point(
                blk0, SVector{2, T}(zz, rr);
                seed_tree = st0, seed_pts = sp0, seed_xis = sx0,
                tol = T(1.0e-12), max_iter = 50
            )
            res > max_res_loc[tid] && (max_res_loc[tid] = res)
            u0[j] = clamp(xi[1], zero(T), one(T))
            v0_raw[j] = clamp(xi[2], zero(T), one(T))
            th0[j] = _cf_wrap_diff(th, th_ref)
        end
    end

    # Reject partial-passage 2D FFDs so exterior ducts are never crushed onto u = 0 / 1
    ext_tol = max(T(1.0e-3) * _ffd2d_span_scale(blk0), T(1.0e-6))
    maximum(max_res_loc) > ext_tol && return nothing

    hub_curve = isempty(hub_verts) ?
                _BoundaryCurveV{T}(T[zero(T), one(T)], T[zero(T), zero(T)]) :
                _build_boundary_curve_v(
        T[u0[v] for v in hub_verts], T[v0_raw[v] for v in hub_verts]
    )
    shroud_curve = isempty(shroud_verts) ?
                   _BoundaryCurveV{T}(T[zero(T), one(T)], T[one(T), one(T)]) :
                   _build_boundary_curve_v(
        T[u0[v] for v in shroud_verts], T[v0_raw[v] for v in shroud_verts]
    )

    vt0 = Vector{T}(undef, nv)
    @inbounds for j in 1:nv
        vt0[j] = clamp(_vtilde_from_v(v0_raw[j], u0[j], hub_curve, shroud_curve), zero(T), one(T))
    end
    @inbounds for v in hub_verts
        vt0[v] = zero(T)
    end
    @inbounds for v in shroud_verts
        vt0[v] = one(T)
    end

    u_c = isempty(blade_verts) ? T(0.5) :
          (sum(u0[v] for v in blade_verts) / T(length(blade_verts)))
    H0 = eval_span_height(blk0, u_c, hub_curve, shroud_curve)

    sig0 = Vector{T}(undef, nv)
    eta0 = Vector{T}(undef, nv)
    s0_vert = Vector{T}(undef, nv)
    _cf_for_each(nv, threaded) do j
        @inbounds begin
            sig0[j] = _eval_sigma_clamped(blk0, u_c, u0[j], vt0[j], hub_curve, shroud_curve)
            eta0[j] = H0 * vt0[j]
            s0_vert[j] = dsigma_deta(blk0, u_c, u0[j], vt0[j], H0, hub_curve, shroud_curve)
        end
    end

    return ConformalFlowpathChart{T}(
        orig, e1, e2, e3, th_ref, u_c, H0,
        hub_curve, shroud_curve, blk0, st0, sp0, sx0,
        u0, v0_raw, vt0, sig0, th0, eta0, s0_vert,
        collect(Int, hub_verts), collect(Int, shroud_verts)
    )
end

"""
    compute_chart_shear_and_stretch!(s_vert, k1_vert, chart, blk1, u_arr, eta_arr; threaded=true) -> nothing

Evaluate per-vertex gauge shear slope `s₁ = (∂σ₁/∂η)|_u` and local meridional stretch
ratio `κ₁ = dσ₁/du / dσ₀/du` at the same deformed coordinates `(u_arr, eta_arr / H₀)`.
"""
function compute_chart_shear_and_stretch!(
        s_vert::Vector{T},
        k1_vert::Vector{T},
        chart::ConformalFlowpathChart{T},
        blk1::BSplineFFD{2, T},
        u_arr::AbstractVector{T},
        eta_arr::AbstractVector{T};
        threaded::Bool = true
)::Nothing where {T <: AbstractFloat}
    nv = length(s_vert)
    u_c, H0 = chart.u_c, chart.H0
    hub, shroud = chart.hub_curve, chart.shroud_curve
    blk0 = chart.blk0
    _cf_for_each(nv, threaded) do j
        @inbounds begin
            uj = u_arr[j]
            vtj = clamp(eta_arr[j] / H0, zero(T), one(T))
            s_vert[j] = dsigma_deta(blk1, u_c, uj, vtj, H0, hub, shroud)
            d0 = dsigma_du(blk0, uj, vtj, hub, shroud)
            d1 = dsigma_du(blk1, uj, vtj, hub, shroud)
            k1_vert[j] = (d0 > T(1.0e-30) && d1 > T(1.0e-30)) ? d1 / d0 : one(T)
        end
    end
    return nothing
end

"""
    map_to_conformal_chart!(sig, th, eta, u_out, chart, blk1, X; threaded=true) -> nothing

Map deformed physical coordinates `X` into normalized conformal coordinates `(σ, θ, η)`
under the deformed 2D meridional block `blk1`.
"""
function map_to_conformal_chart!(
        sig::Vector{T}, th::Vector{T}, eta::Vector{T}, u_out::Vector{T},
        chart::ConformalFlowpathChart{T}, blk1::BSplineFFD{2, T}, X::AbstractMatrix{T};
        threaded::Bool = true
)::Nothing where {T <: AbstractFloat}
    nv = size(X, 2)
    st1, sp1, sx1 = _build_coarse_seed_tree(blk1)
    orig, e1, e2, e3 = chart.orig, chart.e1, chart.e2, chart.e3
    th_ref, u_c, H0 = chart.th_ref, chart.u_c, chart.H0
    hub, shroud = chart.hub_curve, chart.shroud_curve
    u0, v0_raw, th0 = chart.u0, chart.v0_raw, chart.th0

    _cf_for_each(nv, threaded) do j
        @inbounds begin
            x = SVector{3, T}(X[1, j], X[2, j], X[3, j])
            zz, rr, th_raw = _cf_to_cyl(x, orig, e1, e2, e3)
            xi, _ = invert_ffd_point(
                blk1, SVector{2, T}(zz, rr);
                seed_tree = st1, seed_pts = sp1, seed_xis = sx1,
                seed_xi = SVector{2, T}(u0[j], v0_raw[j]),
                tol = T(1.0e-12), max_iter = 50
            )
            uj = clamp(xi[1], zero(T), one(T))
            vrj = clamp(xi[2], zero(T), one(T))
            vtj = clamp(_vtilde_from_v(vrj, uj, hub, shroud), zero(T), one(T))
            u_out[j] = uj
            sig[j] = _eval_sigma_clamped(blk1, u_c, uj, vtj, hub, shroud)
            th[j] = th0[j] + _cf_wrap_diff(_cf_wrap_diff(th_raw, th_ref), th0[j])
            eta[j] = H0 * vtj
        end
    end
    @inbounds for v in chart.hub_verts
        eta[v] = zero(T)
    end
    @inbounds for v in chart.shroud_verts
        eta[v] = H0
    end
    return nothing
end

"""
    map_from_conformal_chart!(X_out, chart, blk1, sig, th, eta, u_seed; threaded=true) -> nothing

Invert normalized conformal coordinates `(σ, θ, η)` back to physical coordinates `X_out`
under the deformed 2D meridional block `blk1`.
"""
function map_from_conformal_chart!(
        X_out::AbstractMatrix{T},
        chart::ConformalFlowpathChart{T},
        blk1::BSplineFFD{2, T},
        sig::AbstractVector{T},
        th::AbstractVector{T},
        eta::AbstractVector{T},
        u_seed::AbstractVector{T};
        threaded::Bool = true
)::Nothing where {T <: AbstractFloat}
    nv = length(sig)
    orig, e1, e2, e3 = chart.orig, chart.e1, chart.e2, chart.e3
    th_ref, u_c, H0 = chart.th_ref, chart.u_c, chart.H0
    hub, shroud = chart.hub_curve, chart.shroud_curve

    _cf_for_each(nv, threaded) do j
        @inbounds begin
            vt1 = clamp(eta[j] / H0, zero(T), one(T))
            u1 = invert_sigma_1d(blk1, u_c, sig[j], vt1, u_seed[j], hub, shroud)
            v1 = clamp(_v_from_vtilde(vt1, u1, hub, shroud), zero(T), one(T))
            zr = _eval_ffd_val(blk1, SVector{2, T}(u1, v1))
            xw = _cf_from_cyl(zr[1], max(zero(T), zr[2]), th[j] + th_ref, orig, e1, e2, e3)
            X_out[1, j] = xw[1]
            X_out[2, j] = xw[2]
            X_out[3, j] = xw[3]
        end
    end
    return nothing
end
