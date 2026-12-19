"""
    compute_l_def(x_surf0::AbstractMatrix{T}; factor::Real = 1.0) -> T

Compute the characteristic deformation length `L_def` as `factor` times the maximum
Euclidean distance from the surface-node centroid to any surface node. Throws
`ArgumentError` for empty or degenerate zero-radius point sets.
"""
function compute_l_def(
        x_surf0::AbstractMatrix{T};
        factor::Real = 1.0
)::T where {T <: AbstractFloat}
    dim, n_pts = size(x_surf0)
    (dim == 2 || dim == 3) ||
        throw(ArgumentError("`x_surf0` must have 2 or 3 rows, got $dim."))
    n_pts >= 1 || throw(ArgumentError("`x_surf0` must contain at least one node."))
    tf = T(factor)
    tf > zero(T) || throw(ArgumentError("`factor` must be positive, got $factor."))

    c1 = zero(T)
    c2 = zero(T)
    c3 = zero(T)
    @inbounds for i in 1:n_pts
        c1 += x_surf0[1, i]
        c2 += x_surf0[2, i]
        if dim == 3
            c3 += x_surf0[3, i]
        end
    end
    inv_n = one(T) / T(n_pts)
    c1 *= inv_n
    c2 *= inv_n
    c3 *= inv_n

    r_max_sq = zero(T)
    @inbounds for i in 1:n_pts
        dx = x_surf0[1, i] - c1
        dy = x_surf0[2, i] - c2
        dsq = dx * dx + dy * dy
        if dim == 3
            dz = x_surf0[3, i] - c3
            dsq += dz * dz
        end
        if dsq > r_max_sq
            r_max_sq = dsq
        end
    end
    r_max_sq > zero(T) ||
        throw(ArgumentError("Surface point set is degenerate (zero bounding radius)."))
    return tf * sqrt(r_max_sq)
end

@inline function _int_pow(x::T, n::Int)::T where {T <: AbstractFloat}
    res = one(T)
    base = x
    k = n
    while k > 0
        if (k & 1) == 1
            res *= base
        end
        k >>>= 1
        k > 0 && (base *= base)
    end
    return res
end

"""
    idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp) -> T

Evaluate the dual-exponent inverse-distance kernel
`w(d) = (L_def / d)^a_exp + (alpha * L_def / d)^b_exp` with `d = sqrt(d_sq)` (Luke et al.,
2012; Secco et al., 2021). Uses a multiplication fast path for the default `(3, 5)`
exponents and binary exponentiation for positive integer exponents up to `64`. Pure,
zero-allocation, and Enzyme-differentiable with respect to `(d_sq, L_def, alpha)` when
`(a_exp, b_exp)` are held `Const` (integer fast paths omit exponent derivatives).
"""
@inline function idw_distance_weight(
        d_sq::T,
        L_def::T,
        alpha::T,
        a_exp::T,
        b_exp::T
)::T where {T <: AbstractFloat}
    inv_d = one(T) / sqrt(d_sq)
    ra = L_def * inv_d
    rb = alpha * ra
    if a_exp == T(3) && b_exp == T(5)
        ra2 = ra * ra
        rb2 = rb * rb
        return ra2 * ra + rb2 * rb2 * rb
    end
    wa = (a_exp > zero(T) && a_exp <= T(64) && isinteger(a_exp)) ?
         _int_pow(ra, unsafe_trunc(Int, a_exp)) : ra^a_exp
    wb = (b_exp > zero(T) && b_exp <= T(64) && isinteger(b_exp)) ?
         _int_pow(rb, unsafe_trunc(Int, b_exp)) : rb^b_exp
    return wa + wb
end

"""
    c2_compact_window(u::T) -> T

Evaluate the compactly supported `C^2` quintic polynomial window:
`1` for `u <= 0`, `1 - 10u^3 + 15u^4 - 6u^5` for `0 < u < 1`, and `0` for `u >= 1`.
Satisfies `w(0) = 1`, `w(1) = 0`, and vanishing first and second derivatives at both
endpoints.
"""
@inline function c2_compact_window(u::T)::T where {T <: AbstractFloat}
    u <= zero(T) && return one(T)
    u >= one(T) && return zero(T)
    u2 = u * u
    u3 = u2 * u
    return one(T) - u3 * (T(10) - u * (T(15) - T(6) * u))
end

"""
    compute_surface_areas_and_normals!(areas, normals, x_surf0, tris, quads)

Compute partial-face-weighted nodal areas and unit outward normals on a 3D surface mesh
composed of triangles (`tris`, `3 x n_tris`) and quadrilaterals (`quads`, `4 x n_quads`).
Each face distributes `A_f / c_f` to each of its `c_f` vertices (`c_f = 3` for triangles,
`c_f = 4` for quads). Zero-area degenerate faces are skipped safely.
"""
function compute_surface_areas_and_normals!(
        areas::AbstractVector{T},
        normals::AbstractVector{SVector{3, T}},
        x_surf0::AbstractMatrix{T},
        tris::AbstractMatrix{Int},
        quads::AbstractMatrix{Int}
) where {T <: AbstractFloat}
    size(x_surf0, 1) == 3 ||
        throw(ArgumentError("Expected `x_surf0` with 3 rows, got $(size(x_surf0, 1))."))
    n_surf = size(x_surf0, 2)
    (length(areas) == n_surf && length(normals) == n_surf) ||
        throw(ArgumentError("`areas` and `normals` lengths must match surface nodes ($n_surf)."))
    (isempty(tris) || size(tris, 1) == 3) ||
        throw(ArgumentError("Expected `tris` with 3 rows, got $(size(tris, 1))."))
    (isempty(quads) || size(quads, 1) == 4) ||
        throw(ArgumentError("Expected `quads` with 4 rows, got $(size(quads, 1))."))

    fill!(areas, zero(T))
    zv = zero(SVector{3, T})
    fill!(normals, zv)
    inv3 = one(T) / T(3)
    inv4 = one(T) / T(4)
    half = T(0.5)

    @inbounds for f in axes(tris, 2)
        i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
        p1 = SVector{3, T}(x_surf0[1, i1], x_surf0[2, i1], x_surf0[3, i1])
        p2 = SVector{3, T}(x_surf0[1, i2], x_surf0[2, i2], x_surf0[3, i2])
        p3 = SVector{3, T}(x_surf0[1, i3], x_surf0[2, i3], x_surf0[3, i3])
        c = cross(p2 - p1, p3 - p1)
        vec_area = half * c
        af = norm(vec_area)
        af > zero(T) || continue
        da = af * inv3
        nvec = vec_area * inv3
        areas[i1] += da
        areas[i2] += da
        areas[i3] += da
        normals[i1] += nvec
        normals[i2] += nvec
        normals[i3] += nvec
    end

    @inbounds for f in axes(quads, 2)
        i1, i2, i3, i4 = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        p1 = SVector{3, T}(x_surf0[1, i1], x_surf0[2, i1], x_surf0[3, i1])
        p2 = SVector{3, T}(x_surf0[1, i2], x_surf0[2, i2], x_surf0[3, i2])
        p3 = SVector{3, T}(x_surf0[1, i3], x_surf0[2, i3], x_surf0[3, i3])
        p4 = SVector{3, T}(x_surf0[1, i4], x_surf0[2, i4], x_surf0[3, i4])
        # Diagonal cross product equals twice the signed vector area of planar/warped quads.
        vec_area = half * cross(p3 - p1, p4 - p2)
        af = norm(vec_area)
        af > zero(T) || continue
        da = af * inv4
        nvec = vec_area * inv4
        areas[i1] += da
        areas[i2] += da
        areas[i3] += da
        areas[i4] += da
        normals[i1] += nvec
        normals[i2] += nvec
        normals[i3] += nvec
        normals[i4] += nvec
    end

    @inbounds for i in 1:n_surf
        nm = norm(normals[i])
        if nm > zero(T)
            normals[i] = normals[i] / nm
        end
    end
    return nothing
end

"""
    compute_curve_arclength_weights(pts_2d::AbstractMatrix{T}, segments::AbstractMatrix{Int}) -> Vector{T}

Compute nodal half-segment arc-length weights for a 2D curve represented by vertex matrix
`pts_2d` (`2 x n_pts`) and segment connectivity `segments` (`2 x n_segs`).
"""
function compute_curve_arclength_weights(
        pts_2d::AbstractMatrix{T},
        segments::AbstractMatrix{Int}
)::Vector{T} where {T <: AbstractFloat}
    size(pts_2d, 1) == 2 ||
        throw(ArgumentError("Expected `pts_2d` with 2 rows, got $(size(pts_2d, 1))."))
    (isempty(segments) || size(segments, 1) == 2) ||
        throw(ArgumentError("Expected `segments` with 2 rows, got $(size(segments, 1))."))
    weights = zeros(T, size(pts_2d, 2))
    half = T(0.5)
    @inbounds for s in axes(segments, 2)
        i1, i2 = segments[1, s], segments[2, s]
        dx = pts_2d[1, i2] - pts_2d[1, i1]
        dy = pts_2d[2, i2] - pts_2d[2, i1]
        ds = half * sqrt(dx * dx + dy * dy)
        weights[i1] += ds
        weights[i2] += ds
    end
    return weights
end
