# Maximum supported degree for zero-allocation stack scratch buffers.
const _MAX_BSPLINE_DEGREE = 7

@inline function _check_bspline_degree(degree::Int)
    0 <= degree <= _MAX_BSPLINE_DEGREE || throw(
        ArgumentError("B-spline degree must satisfy 0 <= degree <= $_MAX_BSPLINE_DEGREE, got $degree.")
    )
    return nothing
end

"""
    clamped_uniform_knots(n_cp::Int, degree::Int) -> Vector{Float64}

Construct a clamped open uniform knot vector on `[0, 1]` of length `n_cp + degree + 1`
(Piegl & Tiller, 1997, §2.4).
"""
function clamped_uniform_knots(n_cp::Int, degree::Int)::Vector{Float64}
    _check_bspline_degree(degree)
    n_cp > degree || throw(ArgumentError("n_cp ($n_cp) must exceed degree ($degree)."))
    knots = zeros(Float64, n_cp + degree + 1)
    n_spans = n_cp - degree
    @inbounds for j in 1:(n_spans - 1)
        knots[degree + 1 + j] = Float64(j) / Float64(n_spans)
    end
    @inbounds knots[(n_cp + 1):end] .= 1.0
    return knots
end

"""
    piecewise_cubic_bezier_knots(n_cp::Int) -> Vector{Float64}

Construct a clamped degree-3 knot vector on `[0, 1]` with multiplicity-3 interior knots
encoding a piecewise cubic Bézier / Hermite spline (`n_cp >= 4`, `(n_cp - 1) % 3 == 0`).
"""
function piecewise_cubic_bezier_knots(n_cp::Int)::Vector{Float64}
    (n_cp >= 4 && (n_cp - 1) % 3 == 0) || throw(
        ArgumentError(
        "`piecewise_cubic_bezier_knots` requires `n_cp >= 4` and `(n_cp - 1) % 3 == 0`, got $n_cp."
    )
    )
    n_seg = div(n_cp - 1, 3)
    knots = zeros(Float64, n_cp + 4)
    @inbounds for s in 1:(n_seg - 1)
        u = Float64(s) / Float64(n_seg)
        base = 4 + 3 * (s - 1)
        knots[base + 1] = u
        knots[base + 2] = u
        knots[base + 3] = u
    end
    @inbounds knots[(n_cp + 1):end] .= 1.0
    return knots
end

@inline function ffd_axis_knots(
        n_cp::Int, degree::Int, curve_type::Symbol
)::Vector{Float64}
    if curve_type === :bezier_hermite && degree == 3 && n_cp >= 4 && (n_cp - 1) % 3 == 0
        return piecewise_cubic_bezier_knots(n_cp)
    end
    return clamped_uniform_knots(n_cp, degree)
end

"""
    find_span(n_cp::Int, degree::Int, u::T, knots::AbstractVector{T}) -> Int

Return the 1-based knot span `span` with `knots[span] <= u < knots[span + 1]`, clamping
to `degree + 1` below start and `n_cp` at or above end (Piegl & Tiller, 1997, A2.1).
"""
@inline function find_span(n_cp::Int, degree::Int, u::T,
        knots::AbstractVector{T})::Int where {T <: AbstractFloat}
    @inbounds begin
        u >= knots[n_cp + 1] && return n_cp
        u <= knots[degree + 1] && return degree + 1
        low, high = degree + 1, n_cp + 1
        mid = (low + high) >>> 1
        while u < knots[mid] || u >= knots[mid + 1]
            u < knots[mid] ? (high = mid) : (low = mid)
            mid = (low + high) >>> 1
        end
        return mid
    end
end

"""
    basis_funs!(N, span, u, degree, knots) -> N

Compute the `degree + 1` non-vanishing B-spline basis functions at `u` in 1-based span
`span` with zero heap allocations (Piegl & Tiller, 1997, A2.2).
"""
@inline function basis_funs!(N::AbstractVector{T}, span::Int, u::T, degree::Int,
        knots::AbstractVector{T}) where {T <: AbstractFloat}
    _check_bspline_degree(degree)
    left = MVector{_MAX_BSPLINE_DEGREE, T}(undef)
    right = MVector{_MAX_BSPLINE_DEGREE, T}(undef)
    @inbounds begin
        N[1] = one(T)
        for j in 1:degree
            left[j] = u - knots[span + 1 - j]
            right[j] = knots[span + j] - u
            saved = zero(T)
            for r in 0:(j - 1)
                temp = N[r + 1] / (right[r + 1] + left[j - r])
                N[r + 1] = saved + right[r + 1] * temp
                saved = left[j - r] * temp
            end
            N[j + 1] = saved
        end
    end
    return N
end

"""
    ders_basis_funs!(ders, span, u, degree, n_ders, knots) -> ders

Compute basis functions and derivatives `0..n_ders` at `u` in 1-based span `span`,
storing order `k` in row `k + 1` with zero heap allocations (Piegl & Tiller, 1997, A2.3).
"""
@inline function ders_basis_funs!(ders::AbstractMatrix{T}, span::Int, u::T, degree::Int,
        n_ders::Int, knots::AbstractVector{T}) where {T <: AbstractFloat}
    _check_bspline_degree(degree)
    p, m_der = degree, min(n_ders, degree)
    ndu = MMatrix{_MAX_BSPLINE_DEGREE + 1, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    a = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    left = MVector{_MAX_BSPLINE_DEGREE, T}(undef)
    right = MVector{_MAX_BSPLINE_DEGREE, T}(undef)
    @inbounds begin
        ndu[1, 1] = one(T)
        for j in 1:p
            left[j] = u - knots[span + 1 - j]
            right[j] = knots[span + j] - u
            saved = zero(T)
            for r in 0:(j - 1)
                ndu[j + 1, r + 1] = right[r + 1] + left[j - r]
                temp = ndu[r + 1, j] / ndu[j + 1, r + 1]
                ndu[r + 1, j + 1] = saved + right[r + 1] * temp
                saved = left[j - r] * temp
            end
            ndu[j + 1, j + 1] = saved
        end
        for j in 0:p
            ders[1, j + 1] = ndu[j + 1, p + 1]
        end
        for r in 0:p
            s1, s2 = 1, 2
            a[1, 1] = one(T)
            for k in 1:m_der
                d, rk, pk = zero(T), r - k, p - k
                if r >= k
                    a[s2, 1] = a[s1, 1] / ndu[pk + 2, rk + 1]
                    d = a[s2, 1] * ndu[rk + 1, pk + 1]
                end
                j1, j2 = (rk >= -1 ? 1 : -rk), (r - 1 <= pk ? k - 1 : p - r)
                for j in j1:j2
                    a[s2, j + 1] = (a[s1, j + 1] - a[s1, j]) / ndu[pk + 2, rk + j + 1]
                    d += a[s2, j + 1] * ndu[rk + j + 1, pk + 1]
                end
                if r <= pk
                    a[s2, k + 1] = -a[s1, k] / ndu[pk + 2, r + 1]
                    d += a[s2, k + 1] * ndu[r + 1, pk + 1]
                end
                ders[k + 1, r + 1] = d
                s1, s2 = s2, s1
            end
        end
        fac = T(p)
        for k in 1:m_der
            for j in 0:p
                ders[k + 1, j + 1] *= fac
            end
            fac *= T(p - k)
        end
        for k in (m_der + 1):n_ders, j in 0:p

            ders[k + 1, j + 1] = zero(T)
        end
    end
    return ders
end

@inline _cp(::Val{D}, cps::AbstractMatrix{T}, c::Int) where {D, T} = SVector{D, T}(ntuple(
    i -> @inbounds(cps[i, c]), Val(D)))
@inline _cp(::Val{D}, cps::AbstractArray{T, 3}, i::Int, j::Int) where {D, T} = SVector{
    D, T}(ntuple(d -> @inbounds(cps[d, i, j]), Val(D)))
@inline _cp3(cps::AbstractArray{T, 4}, i::Int, j::Int, k::Int) where {T} = @inbounds SVector{
    3, T}(cps[1, i, j, k], cps[2, i, j, k], cps[3, i, j, k])

@inline function _eval_curve_in(::Val{D}, cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T})::SVector{D, T} where {D, T <: AbstractFloat}
    span = find_span(size(cps, 2), degree, u, knots)
    N = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    basis_funs!(N, span, u, degree, knots)
    acc, base = zero(SVector{D, T}), span - degree
    @inbounds for j in 0:degree
        acc += N[j + 1] * _cp(Val(D), cps, base + j)
    end
    return acc
end

@inline function _eval_curve_ders_in(::Val{D}, cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T})::NTuple{3, SVector{D, T}} where {D, T <: AbstractFloat}
    span = find_span(size(cps, 2), degree, u, knots)
    ders = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(ders, span, u, degree, 2, knots)
    c0 = c1 = c2 = zero(SVector{D, T})
    base = span - degree
    @inbounds for j in 0:degree
        p = _cp(Val(D), cps, base + j)
        c0 += ders[1, j + 1] * p
        c1 += ders[2, j + 1] * p
        c2 += ders[3, j + 1] * p
    end
    return (c0, c1, c2)
end

@inline function _eval_bspline_curve(vd::Val{D}, cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T})::SVector{D, T} where {D, T <: AbstractFloat}
    u0, u1 = @inbounds(knots[degree + 1]), @inbounds(knots[size(cps, 2) + 1])
    if u < u0
        c0, dc0, _ = _eval_curve_ders_in(vd, cps, u0, degree, knots)
        return c0 + (u - u0) * dc0
    elseif u > u1
        c1, dc1, _ = _eval_curve_ders_in(vd, cps, u1, degree, knots)
        return c1 + (u - u1) * dc1
    end
    return _eval_curve_in(vd, cps, u, degree, knots)
end

@inline function _eval_bspline_curve_ders(
        vd::Val{D}, cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T})::NTuple{3, SVector{D, T}} where {D, T <: AbstractFloat}
    u0, u1 = @inbounds(knots[degree + 1]), @inbounds(knots[size(cps, 2) + 1])
    if u < u0
        c0, dc0, _ = _eval_curve_ders_in(vd, cps, u0, degree, knots)
        return (c0 + (u - u0) * dc0, dc0, zero(SVector{D, T}))
    elseif u > u1
        c1, dc1, _ = _eval_curve_ders_in(vd, cps, u1, degree, knots)
        return (c1 + (u - u1) * dc1, dc1, zero(SVector{D, T}))
    end
    return _eval_curve_ders_in(vd, cps, u, degree, knots)
end

"""
    eval_bspline_curve(cps, u, degree, knots[, Val(D)]) -> SVector{D, T}

Evaluate a `D × n_cp` B-spline curve at `u`, with `C¹` linear tangent extrapolation
outside `[knots[degree + 1], knots[n_cp + 1]]` (Piegl & Tiller, 1997, A3.1).
"""
function eval_bspline_curve(cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T}, vd::Val{D}) where {D, T <: AbstractFloat}
    _eval_bspline_curve(vd, cps, u, degree, knots)
end
function eval_bspline_curve(cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T}) where {T <: AbstractFloat}
    d = size(cps, 1)
    d == 2 && return _eval_bspline_curve(Val(2), cps, u, degree, knots)
    d == 3 && return _eval_bspline_curve(Val(3), cps, u, degree, knots)
    throw(ArgumentError("Only 2D and 3D control-point matrices supported, got dim=$d."))
end

"""
    eval_bspline_curve_ders(cps, u, degree, knots[, Val(D)]) -> (C, dC, d2C)

Evaluate a `D × n_cp` B-spline curve and its first two derivatives at `u`, with `C¹`
linear tangent extrapolation outside the domain (Piegl & Tiller, 1997, A3.2).
"""
function eval_bspline_curve_ders(cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T}, vd::Val{D}) where {D, T <: AbstractFloat}
    _eval_bspline_curve_ders(vd, cps, u, degree, knots)
end
function eval_bspline_curve_ders(cps::AbstractMatrix{T}, u::T, degree::Int,
        knots::AbstractVector{T}) where {T <: AbstractFloat}
    d = size(cps, 1)
    d == 2 && return _eval_bspline_curve_ders(Val(2), cps, u, degree, knots)
    d == 3 && return _eval_bspline_curve_ders(Val(3), cps, u, degree, knots)
    throw(ArgumentError("Only 2D and 3D control-point matrices supported, got dim=$d."))
end

function _eval_bspline_surface(vd::Val{D}, cps::AbstractArray{T, 3}, u::T, v::T,
        deg_u::Int, deg_v::Int, ku::AbstractVector{T},
        kv::AbstractVector{T})::SVector{D, T} where {D, T <: AbstractFloat}
    su, sv = find_span(size(cps, 2), deg_u, u, ku), find_span(size(cps, 3), deg_v, v, kv)
    Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    basis_funs!(Nu, su, u, deg_u, ku)
    basis_funs!(Nv, sv, v, deg_v, kv)
    bu, bv, pos = su - deg_u, sv - deg_v, zero(SVector{D, T})
    @inbounds for j in 0:deg_v
        tmp = zero(SVector{D, T})
        for i in 0:deg_u
            tmp += Nu[i + 1] * _cp(vd, cps, bu + i, bv + j)
        end
        pos += Nv[j + 1] * tmp
    end
    return pos
end

"""
    eval_bspline_surface(cps, u, v, deg_u, deg_v, ku, kv[, Val(D)]) -> SVector{D, T}

Evaluate a `D × Nu × Nv` B-spline surface at `(u, v)` (Piegl & Tiller, 1997, A3.5).
"""
function eval_bspline_surface(
        cps::AbstractArray{T, 3}, u::T, v::T, deg_u::Int, deg_v::Int, ku::AbstractVector{T},
        kv::AbstractVector{T}, vd::Val{D}) where {D, T <: AbstractFloat}
    _eval_bspline_surface(vd, cps, u, v, deg_u, deg_v, ku, kv)
end
function eval_bspline_surface(cps::AbstractArray{T, 3}, u::T, v::T, deg_u::Int, deg_v::Int,
        ku::AbstractVector{T}, kv::AbstractVector{T}) where {T <: AbstractFloat}
    d = size(cps, 1)
    d == 2 && return _eval_bspline_surface(Val(2), cps, u, v, deg_u, deg_v, ku, kv)
    d == 3 && return _eval_bspline_surface(Val(3), cps, u, v, deg_u, deg_v, ku, kv)
    throw(ArgumentError("Only 2D and 3D control-point arrays supported, got dim=$d."))
end

function _eval_bspline_surface_jacobian(vd::Val{D}, cps::AbstractArray{T, 3}, u::T, v::T,
        deg_u::Int, deg_v::Int, ku::AbstractVector{T},
        kv::AbstractVector{T})::NTuple{3, SVector{D, T}} where {D, T <: AbstractFloat}
    su, sv = find_span(size(cps, 2), deg_u, u, ku), find_span(size(cps, 3), deg_v, v, kv)
    du = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    dv = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(du, su, u, deg_u, 1, ku)
    ders_basis_funs!(dv, sv, v, deg_v, 1, kv)
    bu, bv, p, dp_du, dp_dv = su - deg_u,
    sv - deg_v, zero(SVector{D, T}), zero(SVector{D, T}), zero(SVector{D, T})
    @inbounds for j in 0:deg_v
        t0 = t1 = zero(SVector{D, T})
        for i in 0:deg_u
            cp = _cp(vd, cps, bu + i, bv + j)
            t0 += du[1, i + 1] * cp
            t1 += du[2, i + 1] * cp
        end
        p += dv[1, j + 1] * t0
        dp_du += dv[1, j + 1] * t1
        dp_dv += dv[2, j + 1] * t0
    end
    return (p, dp_du, dp_dv)
end

"""
    eval_bspline_surface_jacobian(cps, u, v, deg_u, deg_v, ku, kv[, Val(D)]) -> (P, dP_du, dP_dv)

Evaluate a `D × Nu × Nv` B-spline surface and first partials at `(u, v)` (Piegl & Tiller, 1997, A3.6).
"""
function eval_bspline_surface_jacobian(
        cps::AbstractArray{T, 3}, u::T, v::T, deg_u::Int, deg_v::Int, ku::AbstractVector{T},
        kv::AbstractVector{T}, vd::Val{D}) where {D, T <: AbstractFloat}
    _eval_bspline_surface_jacobian(vd, cps, u, v, deg_u, deg_v, ku, kv)
end
function eval_bspline_surface_jacobian(
        cps::AbstractArray{T, 3}, u::T, v::T, deg_u::Int, deg_v::Int,
        ku::AbstractVector{T}, kv::AbstractVector{T}) where {T <: AbstractFloat}
    d = size(cps, 1)
    d == 2 && return _eval_bspline_surface_jacobian(Val(2), cps, u, v, deg_u, deg_v, ku, kv)
    d == 3 && return _eval_bspline_surface_jacobian(Val(3), cps, u, v, deg_u, deg_v, ku, kv)
    throw(ArgumentError("Only 2D and 3D control-point arrays supported, got dim=$d."))
end

"""
    eval_bspline_volume(cps, u, v, w, degs, knots) -> SVector{3, T}

Evaluate a `3 × Nu × Nv × Nw` B-spline volume at `(u, v, w)` (Piegl & Tiller, 1997, §3.4).
"""
function eval_bspline_volume(
        cps::AbstractArray{T, 4}, u::T, v::T, w::T, degs::NTuple{3, Int},
        knots::NTuple{3, <:AbstractVector{T}})::SVector{3, T} where {T <: AbstractFloat}
    du, dv, dw = degs
    ku, kv, kw = knots
    su, sv, sw = find_span(size(cps, 2), du, u, ku), find_span(size(cps, 3), dv, v, kv),
    find_span(size(cps, 4), dw, w, kw)
    Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nw = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    basis_funs!(Nu, su, u, du, ku)
    basis_funs!(Nv, sv, v, dv, kv)
    basis_funs!(Nw, sw, w, dw, kw)
    bu, bv, bw, pos = su - du, sv - dv, sw - dw, zero(SVector{3, T})
    @inbounds for k in 0:dw
        av = zero(SVector{3, T})
        for j in 0:dv
            au = zero(SVector{3, T})
            for i in 0:du
                au += Nu[i + 1] * _cp3(cps, bu + i, bv + j, bw + k)
            end
            av += Nv[j + 1] * au
        end
        pos += Nw[k + 1] * av
    end
    return pos
end

"""
    eval_bspline_volume_jacobian(cps, u, v, w, degs, knots) -> (P, J)

Evaluate a `3 × Nu × Nv × Nw` B-spline volume and `3 × 3` Jacobian `J = [∂P/∂u ∂P/∂v ∂P/∂w]`
at `(u, v, w)` (Piegl & Tiller, 1997, §3.4).
"""
function eval_bspline_volume_jacobian(cps::AbstractArray{T, 4},
        u::T,
        v::T,
        w::T,
        degs::NTuple{3, Int},
        knots::NTuple{3, <:AbstractVector{T}})::Tuple{
        SVector{3, T}, SMatrix{3, 3, T, 9}} where {T <: AbstractFloat}
    du, dv, dw = degs
    ku, kv, kw = knots
    su, sv, sw = find_span(size(cps, 2), du, u, ku), find_span(size(cps, 3), dv, v, kv),
    find_span(size(cps, 4), dw, w, kw)
    bu_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    bv_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    bw_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(bu_d, su, u, du, 1, ku)
    ders_basis_funs!(bv_d, sv, v, dv, 1, kv)
    ders_basis_funs!(bw_d, sw, w, dw, 1, kw)
    bu, bv, bw = su - du, sv - dv, sw - dw
    p = dp_du = dp_dv = dp_dw = zero(SVector{3, T})
    @inbounds for k in 0:dw
        v0 = vu = vv = zero(SVector{3, T})
        for j in 0:dv
            u0 = u1 = zero(SVector{3, T})
            for i in 0:du
                cp = _cp3(cps, bu + i, bv + j, bw + k)
                u0 += bu_d[1, i + 1] * cp
                u1 += bu_d[2, i + 1] * cp
            end
            v0 += bv_d[1, j + 1] * u0
            vu += bv_d[1, j + 1] * u1
            vv += bv_d[2, j + 1] * u0
        end
        p += bw_d[1, k + 1] * v0
        dp_du += bw_d[1, k + 1] * vu
        dp_dv += bw_d[1, k + 1] * vv
        dp_dw += bw_d[2, k + 1] * v0
    end
    return (p,
        @inbounds SMatrix{3, 3, T, 9}(dp_du[1], dp_du[2], dp_du[3], dp_dv[1], dp_dv[2],
            dp_dv[3], dp_dw[1], dp_dw[2], dp_dw[3]))
end

"""
    fit_cubic_bspline_curve(pts::AbstractMatrix{T}; degree::Int = 3) -> (cps, degree, knots)

Globally interpolate `Dim × n_pts` points with a clamped B-spline curve using chord-length
parameterization on `[0, 1]` and knot averaging, falling back to `degree = min(degree, n_pts - 1)`
when `n_pts <= degree` (Piegl & Tiller, 1997, A9.1).
"""
function fit_cubic_bspline_curve(pts::AbstractMatrix{T}; degree::Int = 3) where {T <:
                                                                                 AbstractFloat}
    dim, n_pts = size(pts)
    n_pts >= 2 || throw(ArgumentError("At least 2 points required, got $n_pts."))
    degree >= 1 || throw(ArgumentError("Degree must be >= 1, got $degree."))
    p = min(degree, n_pts - 1)
    _check_bspline_degree(p)
    params = zeros(T, n_pts)
    total_len = zero(T)
    @inbounds for k in 2:n_pts
        seg_sq = zero(T)
        for i in 1:dim
            diff = pts[i, k] - pts[i, k - 1]
            seg_sq += diff * diff
        end
        seg_sq > zero(T) ||
            throw(ArgumentError("Cannot interpolate duplicate adjacent points at index $k."))
        total_len += sqrt(seg_sq)
        params[k] = total_len
    end
    total_len > zero(T) || throw(ArgumentError("Cannot interpolate coincident points."))
    @inbounds params[2:(n_pts - 1)] ./= total_len
    @inbounds params[n_pts] = one(T)
    knots = zeros(T, n_pts + p + 1)
    @inbounds for j in 1:(n_pts - p - 1)
        knots[p + 1 + j] = sum(@view(params[(j + 1):(j + p)])) / T(p)
    end
    @inbounds knots[(n_pts + 1):end] .= one(T)
    mat = zeros(T, n_pts, n_pts)
    N = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    @inbounds for k in 1:n_pts
        uk = params[k]
        span = find_span(n_pts, p, uk, knots)
        basis_funs!(N, span, uk, p, knots)
        for j in 0:p
            mat[k, span - p + j] = N[j + 1]
        end
    end
    return (Matrix{T}(transpose(mat \ transpose(pts))), p, knots)
end
