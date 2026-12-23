"""
    MeridionalCurve{T <: AbstractFloat}

Chord-length parameterized 2D B-spline curve in the meridional `(z, r)` plane with
control points `cps` (`2 × n_cp`, rows `[z, r]`), polynomial `degree`, and clamped
knot vector `knots` on `[0, 1]`. Handles multi-valued `z` profiles such as 90-degree
centrifugal bends (Piegl & Tiller, 1997, Algorithm A9.1).
"""
struct MeridionalCurve{T <: AbstractFloat}
    cps::Matrix{T}
    degree::Int
    knots::Vector{T}
    function MeridionalCurve{T}(
            cps::Matrix{T}, degree::Int, knots::Vector{T}
    ) where {T <: AbstractFloat}
        size(cps, 1) == 2 ||
            throw(ArgumentError("MeridionalCurve cps must have 2 rows (z, r), got $(size(cps, 1))."))
        _check_bspline_degree(degree)
        n_cp = size(cps, 2)
        n_cp > degree || throw(ArgumentError("n_cp ($n_cp) must exceed degree ($degree)."))
        length(knots) == n_cp + degree + 1 ||
            throw(ArgumentError("Expected $(n_cp + degree + 1) knots, got $(length(knots))."))
        return new{T}(cps, degree, knots)
    end
end

function MeridionalCurve(
        pts::AbstractMatrix{T}; degree::Int = 3
) where {T <: AbstractFloat}
    size(pts, 1) == 2 ||
        throw(ArgumentError("MeridionalCurve expects 2 × n_pts points, got $(size(pts))."))
    cps, p, knots = fit_cubic_bspline_curve(pts; degree = degree)
    return MeridionalCurve{T}(cps, p, knots)
end

"""
    eval_meridional_curve(curve::MeridionalCurve{T}, s::T) -> SVector{2, T}

Evaluate meridional curve position `(z, r)` at parameter `s`, with `C¹` linear tangent
extrapolation outside `[knots[degree + 1], knots[n_cp + 1]]`.
"""
@inline function eval_meridional_curve(
        curve::MeridionalCurve{T}, s::T
)::SVector{2, T} where {T <: AbstractFloat}
    return _eval_bspline_curve(Val(2), curve.cps, s, curve.degree, curve.knots)
end

"""
    eval_meridional_curve_ders(curve::MeridionalCurve{T}, s::T) -> (C, dC, d2C)

Evaluate meridional curve position and its first two parametric derivatives at `s`.
"""
@inline function eval_meridional_curve_ders(
        curve::MeridionalCurve{T}, s::T
)::NTuple{3, SVector{2, T}} where {T <: AbstractFloat}
    return _eval_bspline_curve_ders(Val(2), curve.cps, s, curve.degree, curve.knots)
end

@inline _dist_sq(a::SVector{2, T}, b::SVector{2, T}) where {T} = dot(a - b, a - b)

function _pick_best_sample(
        cps::Matrix{T}, degree::Int, knots::Vector{T},
        q::SVector{2, T}
)::Tuple{T, T, T} where {T <: AbstractFloat}
    n_cp = size(cps, 2)
    s_min = @inbounds knots[degree + 1]
    s_max = @inbounds knots[n_cp + 1]
    samples_per_span = 5
    best_s = s_min
    best_d2 = _dist_sq(_eval_curve_in(Val(2), cps, s_min, degree, knots), q)
    prev_s = s_min
    best_lo = s_min
    best_hi = s_max
    found_hi = false
    @inbounds for span in (degree + 1):n_cp
        a, b = knots[span], knots[span + 1]
        b <= a && continue
        inv_n = one(T) / T(samples_per_span)
        for j in 1:samples_per_span
            s = j == samples_per_span ? b : a + (b - a) * T(j) * inv_n
            d2 = _dist_sq(_eval_curve_in(Val(2), cps, s, degree, knots), q)
            if found_hi
                best_hi = s
                found_hi = false
            end
            if d2 < best_d2
                best_d2 = d2
                best_lo = prev_s
                best_s = s
                best_hi = s_max
                found_hi = true
            end
            prev_s = s
        end
    end
    return (best_s, best_lo, best_hi)
end

"""
    project_meridional_param(cps, degree, knots, qz, qr) -> T

Find the parameter `s ∈ [s_min, s_max]` minimizing `‖C(s) - (qz, qr)‖²` using
multi-span seeding followed by safeguarded Newton iteration with a curvature guard.
Equipped with exact active-set implicit-function-theorem `EnzymeRules` differentiating
with respect to both `(qz, qr)` and control points `cps`.
"""
function project_meridional_param(
        cps::Matrix{T}, degree::Int, knots::Vector{T}, qz::T, qr::T
)::T where {T <: AbstractFloat}
    q = SVector{2, T}(qz, qr)
    n_cp = size(cps, 2)
    s_min = @inbounds knots[degree + 1]
    s_max = @inbounds knots[n_cp + 1]
    s, lo, hi = _pick_best_sample(cps, degree, knots, q)
    cur_d2 = _dist_sq(_eval_curve_in(Val(2), cps, s, degree, knots), q)
    tol = T(16) * eps(T)
    curv_guard = T(1e-10)

    for _ in 1:60
        c, dc, d2c = _eval_curve_ders_in(Val(2), cps, s, degree, knots)
        r = c - q
        f = dot(r, dc)
        dc_sq = dot(dc, dc)
        dc_norm = sqrt(dc_sq)
        scale = max(dc_norm * (norm(r) + dc_norm), floatmin(T))
        # Active-set optimality checks at clamped endpoints.
        if (s <= s_min && f >= zero(T)) || (s >= s_max && f <= zero(T))
            break
        end
        if abs(f) <= tol * scale
            break
        end
        fs = dc_sq + dot(r, d2c)
        if f > zero(T)
            hi = min(hi, s)
        else
            lo = max(lo, s)
        end
        if fs > curv_guard * dc_sq
            step = f / fs
            s_try = clamp(s - step, s_min, s_max)
            d2_try = _dist_sq(_eval_curve_in(Val(2), cps, s_try, degree, knots), q)
            # Backtracking line search guards against overshoot while tolerating roundoff near flat minima.
            d2_slack = cur_d2 + T(4) * eps(T) * max(cur_d2, floatmin(T))
            if d2_try > d2_slack
                alpha = T(0.5)
                accepted = false
                for _ in 1:12
                    s_bt = clamp(s - alpha * step, s_min, s_max)
                    d2_bt = _dist_sq(_eval_curve_in(Val(2), cps, s_bt, degree, knots), q)
                    if d2_bt <= d2_slack
                        s_try, d2_try, accepted = s_bt, d2_bt, true
                        break
                    end
                    alpha *= T(0.5)
                end
                if !accepted
                    s_try = T(0.5) * (lo + hi)
                    d2_try = _dist_sq(_eval_curve_in(Val(2), cps, s_try, degree, knots), q)
                end
            end
            ds = abs(s_try - s)
            s, cur_d2 = s_try, d2_try
            ds <= tol * max(one(T), abs(s)) && break
        else
            # Negative or near-singular curvature: safeguarded bracket midpoint.
            s_next = f > zero(T) ? T(0.5) * (lo + s) : T(0.5) * (s + hi)
            if abs(s_next - s) <= tol * max(one(T), abs(s))
                break
            end
            s = clamp(s_next, s_min, s_max)
            cur_d2 = _dist_sq(_eval_curve_in(Val(2), cps, s, degree, knots), q)
        end
    end

    # Compare against clamped endpoints to guarantee global optimality among candidates.
    d2_lo = _dist_sq(_eval_curve_in(Val(2), cps, s_min, degree, knots), q)
    if d2_lo < cur_d2
        s, cur_d2 = s_min, d2_lo
    end
    d2_hi = _dist_sq(_eval_curve_in(Val(2), cps, s_max, degree, knots), q)
    if d2_hi < cur_d2
        s = s_max
    end
    return s
end

# Shared active-set implicit differentiation geometry at optimal parameter s.
@inline function _proj_ift_state(
        cps::Matrix{T}, degree::Int, knots::Vector{T}, qz::T, qr::T, s::T
) where {T <: AbstractFloat}
    n_cp = size(cps, 2)
    s_min = @inbounds knots[degree + 1]
    s_max = @inbounds knots[n_cp + 1]
    c, dc, d2c = _eval_curve_ders_in(Val(2), cps, s, degree, knots)
    r = c - SVector{2, T}(qz, qr)
    f = dot(r, dc)
    dc_sq = dot(dc, dc)
    fs = dc_sq + dot(r, d2c)
    active_bound = (s <= s_min && f > zero(T)) || (s >= s_max && f < zero(T))
    singular = abs(fs) <= T(1e-14) * max(dc_sq, floatmin(T))
    return (active_bound || singular, r, dc, fs)
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(project_meridional_param)},
        ::Type{RT},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        qz::Annotation{T},
        qr::Annotation{T}
) where {RT, T <: AbstractFloat}
    s = project_meridional_param(cps.val, degree.val, knots.val, qz.val, qr.val)
    if !EnzymeRules.needs_shadow(config)
        return EnzymeRules.needs_primal(config) ? s : nothing
    end
    inactive, r, dc, fs = _proj_ift_state(cps.val, degree.val, knots.val, qz.val, qr.val, s)
    ds = zero(T)
    if !inactive
        dqz = qz isa Const ? zero(T) : qz.dval
        dqr = qr isa Const ? zero(T) : qr.dval
        num = dc[1] * dqz + dc[2] * dqr
        if !(cps isa Const)
            span = find_span(size(cps.val, 2), degree.val, s, knots.val)
            ders = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
            ders_basis_funs!(ders, span, s, degree.val, 1, knots.val)
            base = span - degree.val
            @inbounds for j in 0:degree.val
                col = base + j
                nj = ders[1, j + 1]
                dnj = ders[2, j + 1]
                num -= (nj * dc[1] + dnj * r[1]) * cps.dval[1, col]
                num -= (nj * dc[2] + dnj * r[2]) * cps.dval[2, col]
            end
        end
        ds = num / fs
    end
    if EnzymeRules.needs_primal(config)
        return Duplicated(s, ds)
    end
    return ds
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(project_meridional_param)},
        ::Type{RT},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        qz::Annotation{T},
        qr::Annotation{T}
) where {RT, T <: AbstractFloat}
    s = project_meridional_param(cps.val, degree.val, knots.val, qz.val, qr.val)
    # Tape full isbits IFT state so reverse never re-reads mutable buffers (e.g. reused cps_buf).
    inactive, r, dc, fs = _proj_ift_state(cps.val, degree.val, knots.val, qz.val, qr.val, s)
    primal = EnzymeRules.needs_primal(config) ? s : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, (inactive, s, r, dc, fs))
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(project_meridional_param)},
        dret::Active{T},
        tape::Tuple{Bool, T, SVector{2, T}, SVector{2, T}, T},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        qz::Annotation{T},
        qr::Annotation{T}
) where {T <: AbstractFloat}
    inactive, s, r, dc, fs = tape
    dqz = zero(T)
    dqr = zero(T)
    if !inactive
        sbar = dret.val
        scale = sbar / fs
        dqz = scale * dc[1]
        dqr = scale * dc[2]
        if !(cps isa Const)
            span = find_span(size(cps.dval, 2), degree.val, s, knots.val)
            ders = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
            ders_basis_funs!(ders, span, s, degree.val, 1, knots.val)
            base = span - degree.val
            neg_scale = -scale
            @inbounds for j in 0:degree.val
                col = base + j
                nj = ders[1, j + 1]
                dnj = ders[2, j + 1]
                cps.dval[1, col] += neg_scale * (nj * dc[1] + dnj * r[1])
                cps.dval[2, col] += neg_scale * (nj * dc[2] + dnj * r[2])
            end
        end
    end
    return (
        nothing, nothing, nothing,
        qz isa Active ? dqz : nothing,
        qr isa Active ? dqr : nothing
    )
end

"""
    project_meridional_curve(curve::MeridionalCurve{T}, q::SVector{2, T}) -> (s, pt)

Project query point `q = (z, r)` orthogonally onto `curve`, returning the optimal
parameter `s ∈ [s_min, s_max]` and closest curve point `pt = C(s)`. Differentiable in
both forward and reverse mode with `Enzyme.jl` via implicit differentiation of
`project_meridional_param`.
"""
@inline function project_meridional_curve(
        curve::MeridionalCurve{T}, q::SVector{2, T}
)::Tuple{T, SVector{2, T}} where {T <: AbstractFloat}
    s = project_meridional_param(curve.cps, curve.degree, curve.knots, q[1], q[2])
    pt = eval_meridional_curve(curve, s)
    return (s, pt)
end

"""
    solve_meridional_param_at_z(cps, degree, knots, z_target, r_hint; tol = 1e-12, max_iter = 30) -> T

Solve for the parameter `s ∈ [s_min, s_max]` along the meridional B-spline curve such that
`C_z(s) = z_target`. Uses multi-span seeding (breaking ties by `|C_r(s) - r_hint|`)
followed by safeguarded damped Newton iterations when `|C_z'(s)| > 1e-8`, falling back to
orthogonal projection [`project_meridional_param`](@ref) only on near-vertical segments or
when `z_target` lies outside the curve's axial range. Equipped with implicit-function
`EnzymeRules` matching [`project_meridional_param`](@ref).
"""
function solve_meridional_param_at_z(
        cps::Matrix{T},
        degree::Int,
        knots::Vector{T},
        z_target::T,
        r_hint::T;
        tol::Real = 1.0e-12,
        max_iter::Int = 30
)::T where {T <: AbstractFloat}
    n_cp = size(cps, 2)
    s_min = @inbounds knots[degree + 1]
    s_max = @inbounds knots[n_cp + 1]
    samples_per_span = 8
    z_lo = T(Inf)
    z_hi = T(-Inf)
    best_s = s_min
    best_dz = T(Inf)
    best_dr = T(Inf)
    prev_s = s_min
    best_lo = s_min
    best_hi = s_max
    found_hi = false
    c0 = _eval_curve_in(Val(2), cps, s_min, degree, knots)
    z_lo = min(z_lo, c0[1])
    z_hi = max(z_hi, c0[1])
    best_dz = abs(c0[1] - z_target)
    best_dr = abs(c0[2] - r_hint)
    @inbounds for span in (degree + 1):n_cp
        a, b = knots[span], knots[span + 1]
        b <= a && continue
        inv_n = one(T) / T(samples_per_span)
        for j in 1:samples_per_span
            s = j == samples_per_span ? b : a + (b - a) * T(j) * inv_n
            cs = _eval_curve_in(Val(2), cps, s, degree, knots)
            z_lo = min(z_lo, cs[1])
            z_hi = max(z_hi, cs[1])
            dz = abs(cs[1] - z_target)
            dr = abs(cs[2] - r_hint)
            if found_hi
                best_hi = s
                found_hi = false
            end
            if dz < best_dz - T(1e-12) || (abs(dz - best_dz) <= T(1e-12) && dr < best_dr)
                best_dz = dz
                best_dr = dr
                best_lo = prev_s
                best_s = s
                best_hi = s_max
                found_hi = true
            end
            prev_s = s
        end
    end
    z_span = max(z_hi - z_lo, T(1e-12))
    # Outside the curve's axial span or purely vertical profile: fall back to closest point.
    if z_target < z_lo - T(1e-10) * z_span || z_target > z_hi + T(1e-10) * z_span ||
       (z_hi - z_lo) <= T(1e-8)
        return project_meridional_param(cps, degree, knots, z_target, r_hint)
    end
    s = clamp(best_s, s_min, s_max)
    t_tol = T(tol) * max(one(T), z_span)
    lo, hi = best_lo, best_hi
    c_s, dc_s, _ = _eval_curve_ders_in(Val(2), cps, s, degree, knots)
    f_cur = c_s[1] - z_target
    abs(f_cur) <= t_tol && return s
    for _ in 1:max_iter
        dz_ds = dc_s[1]
        if abs(dz_ds) <= T(1e-8) * max(one(T), norm(dc_s))
            return project_meridional_param(cps, degree, knots, z_target, r_hint)
        end
        step = f_cur / dz_ds
        s_try = clamp(s - step, s_min, s_max)
        alpha = one(T)
        accepted = false
        c_best = c_s
        dc_best = dc_s
        f_best = f_cur
        s_best = s
        for _ in 1:12
            sc = clamp(s - alpha * step, s_min, s_max)
            cc, dcc, _ = _eval_curve_ders_in(Val(2), cps, sc, degree, knots)
            fc = cc[1] - z_target
            if abs(fc) < abs(f_cur)
                s_best, c_best, dc_best, f_best, accepted = sc, cc, dcc, fc, true
                break
            end
            alpha *= T(0.5)
        end
        if !accepted
            # Bracketed bisection fallback when Newton stalls on a mild inflection.
            s_mid = T(0.5) * (lo + hi)
            cm, dcm, _ = _eval_curve_ders_in(Val(2), cps, s_mid, degree, knots)
            fm = cm[1] - z_target
            if abs(fm) < abs(f_cur)
                s_best, c_best, dc_best, f_best = s_mid, cm, dcm, fm
            else
                break
            end
        end
        if f_best * dc_best[1] > zero(T)
            hi = min(hi, s_best)
        else
            lo = max(lo, s_best)
        end
        ds = abs(s_best - s)
        s, c_s, dc_s, f_cur = s_best, c_best, dc_best, f_best
        (abs(f_cur) <= t_tol || ds <= T(16) * eps(T) * max(one(T), abs(s))) && break
    end
    if abs(f_cur) > T(1e-6) * z_span
        return project_meridional_param(cps, degree, knots, z_target, r_hint)
    end
    return s
end

@inline function _solve_z_ift_state(
        cps::Matrix{T}, degree::Int, knots::Vector{T}, z_target::T, s::T
) where {T <: AbstractFloat}
    n_cp = size(cps, 2)
    s_min = @inbounds knots[degree + 1]
    s_max = @inbounds knots[n_cp + 1]
    c, dc, _ = _eval_curve_ders_in(Val(2), cps, s, degree, knots)
    f = c[1] - z_target
    active_bound = (s <= s_min && abs(f) > T(1e-9)) || (s >= s_max && abs(f) > T(1e-9))
    singular = abs(dc[1]) <= T(1e-10) * max(one(T), norm(dc))
    return (active_bound || singular, dc[1])
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(solve_meridional_param_at_z)},
        ::Type{RT},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        z_target::Annotation{T},
        r_hint::Annotation{T}
) where {RT, T <: AbstractFloat}
    s = solve_meridional_param_at_z(
        cps.val, degree.val, knots.val, z_target.val, r_hint.val)
    if !EnzymeRules.needs_shadow(config)
        return EnzymeRules.needs_primal(config) ? s : nothing
    end
    inactive, dz_ds = _solve_z_ift_state(cps.val, degree.val, knots.val, z_target.val, s)
    ds = zero(T)
    if !inactive
        dz = z_target isa Const ? zero(T) : z_target.dval
        num = dz
        if !(cps isa Const)
            span = find_span(size(cps.val, 2), degree.val, s, knots.val)
            ders = MMatrix{1, _MAX_BSPLINE_DEGREE + 1, T}(undef)
            ders_basis_funs!(ders, span, s, degree.val, 0, knots.val)
            base = span - degree.val
            @inbounds for j in 0:degree.val
                num -= ders[1, j + 1] * cps.dval[1, base + j]
            end
        end
        ds = num / dz_ds
    end
    return EnzymeRules.needs_primal(config) ? Duplicated(s, ds) : ds
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(solve_meridional_param_at_z)},
        ::Type{RT},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        z_target::Annotation{T},
        r_hint::Annotation{T}
) where {RT, T <: AbstractFloat}
    s = solve_meridional_param_at_z(
        cps.val, degree.val, knots.val, z_target.val, r_hint.val)
    inactive, dz_ds = _solve_z_ift_state(cps.val, degree.val, knots.val, z_target.val, s)
    primal = EnzymeRules.needs_primal(config) ? s : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, (inactive, s, dz_ds))
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(solve_meridional_param_at_z)},
        dret::Active{T},
        tape::Tuple{Bool, T, T},
        cps::Annotation{Matrix{T}},
        degree::Const{Int},
        knots::Const{Vector{T}},
        z_target::Annotation{T},
        r_hint::Annotation{T}
) where {T <: AbstractFloat}
    inactive, s, dz_ds = tape
    dz = zero(T)
    if !inactive
        scale = dret.val / dz_ds
        dz = scale
        if !(cps isa Const)
            span = find_span(size(cps.dval, 2), degree.val, s, knots.val)
            ders = MMatrix{1, _MAX_BSPLINE_DEGREE + 1, T}(undef)
            ders_basis_funs!(ders, span, s, degree.val, 0, knots.val)
            base = span - degree.val
            neg_scale = -scale
            @inbounds for j in 0:degree.val
                cps.dval[1, base + j] += neg_scale * ders[1, j + 1]
            end
        end
    end
    return (
        nothing, nothing, nothing,
        z_target isa Active ? dz : nothing,
        r_hint isa Active ? zero(T) : nothing
    )
end
