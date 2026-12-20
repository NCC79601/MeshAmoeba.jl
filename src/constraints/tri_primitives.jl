@inline _tcol3(X::AbstractMatrix{T}, i::Int) where {T} = @inbounds SVector{3, T}(
    X[1, i], X[2, i], X[3, i]
)

@inline function _point_seg_closest(
        p::SVector{3, T}, a::SVector{3, T}, b::SVector{3, T}
)::Tuple{T, T} where {T <: AbstractFloat}
    ab = b - a
    denom = dot(ab, ab)
    t = denom > floatmin(T) ? clamp(dot(p - a, ab) / denom, zero(T), one(T)) : zero(T)
    diff = p - (a + t * ab)
    return (max(zero(T), dot(diff, diff)), t)
end

"""
    point_triangle_closest(p, a, b, c) -> (d_sq, w1, w2, w3)

Compute the squared Euclidean distance and barycentric coordinates `(w1, w2, w3)` of
the closest point on triangle `(a, b, c)` to point `p` across all 7 Voronoi regions
(Ericson, 2004, §5.1.5), with degenerate-triangle fallback.
"""
function point_triangle_closest(
        p::SVector{3, T}, a::SVector{3, T}, b::SVector{3, T},
        c::SVector{3, T}
)::Tuple{T, T, T, T} where {T <: AbstractFloat}
    z, o = zero(T), one(T)
    ab, ac, ap = b - a, c - a, p - a
    d1, d2 = dot(ab, ap), dot(ac, ap)
    (d1 <= z && d2 <= z) && return (max(z, dot(ap, ap)), o, z, z)

    bp = p - b
    d3, d4 = dot(ab, bp), dot(ac, bp)
    (d3 >= z && d4 <= d3) && return (max(z, dot(bp, bp)), z, o, z)

    vc = d1 * d4 - d3 * d2
    if vc <= z && d1 >= z && d3 <= z
        denom = d1 - d3
        v = denom > floatmin(T) ? d1 / denom : z
        q = (o - v) * a + v * b
        return (max(z, dot(p - q, p - q)), o - v, v, z)
    end

    cp = p - c
    d5, d6 = dot(ab, cp), dot(ac, cp)
    (d6 >= z && d5 <= d6) && return (max(z, dot(cp, cp)), z, z, o)

    vb = d5 * d2 - d1 * d6
    if vb <= z && d2 >= z && d6 <= z
        denom = d2 - d6
        w = denom > floatmin(T) ? d2 / denom : z
        q = (o - w) * a + w * c
        return (max(z, dot(p - q, p - q)), o - w, z, w)
    end

    va = d3 * d6 - d5 * d4
    d43, d56 = d4 - d3, d5 - d6
    if va <= z && d43 >= z && d56 >= z
        denom = d43 + d56
        w = denom > floatmin(T) ? d43 / denom : z
        q = (o - w) * b + w * c
        return (max(z, dot(p - q, p - q)), z, o - w, w)
    end

    denom = va + vb + vc
    if denom <= floatmin(T)
        # Degenerate collinear/point triangle fallback over the three edges.
        dab, tab = _point_seg_closest(p, a, b)
        dac, tac = _point_seg_closest(p, a, c)
        dbc, tbc = _point_seg_closest(p, b, c)
        if dab <= dac && dab <= dbc
            return (dab, o - tab, tab, z)
        elseif dac <= dbc
            return (dac, o - tac, z, tac)
        end
        return (dbc, z, o - tbc, tbc)
    end
    inv_d = o / denom
    v, w = vb * inv_d, vc * inv_d
    w1 = o - v - w
    q = w1 * a + v * b + w * c
    return (max(z, dot(p - q, p - q)), w1, v, w)
end

"""
    point_triangle_dist_sq(p, a, b, c) -> T

Return the squared Euclidean distance from point `p` to triangle `(a, b, c)`.
"""
@inline point_triangle_dist_sq(
    p::SVector{3, T}, a::SVector{3, T}, b::SVector{3, T},
    c::SVector{3, T}
) where {T <: AbstractFloat} = point_triangle_closest(p, a, b, c)[1]

"""
    segment_segment_closest(p1, q1, p2, q2) -> (d_sq, s, t)

Compute the squared Euclidean distance and closest-point parameters `s, t ∈ [0, 1]`
between segments `[p1, q1]` and `[p2, q2]` (Ericson, 2004, §5.1.9), including exact
parallel-overlap and degenerate-segment handling.
"""
function segment_segment_closest(
        p1::SVector{3, T}, q1::SVector{3, T}, p2::SVector{3, T},
        q2::SVector{3, T}
)::Tuple{T, T, T} where {T <: AbstractFloat}
    z, o = zero(T), one(T)
    d1, d2, r = q1 - p1, q2 - p2, p1 - p2
    a, e, f = dot(d1, d1), dot(d2, d2), dot(d2, r)
    if a <= floatmin(T) && e <= floatmin(T)
        return (max(z, dot(r, r)), z, z)
    elseif a <= floatmin(T)
        t = clamp(f / e, z, o)
        diff = p1 - (p2 + t * d2)
        return (max(z, dot(diff, diff)), z, t)
    end
    c = dot(d1, r)
    if e <= floatmin(T)
        s = clamp(-c / a, z, o)
        diff = (p1 + s * d1) - p2
        return (max(z, dot(diff, diff)), s, z)
    end
    b = dot(d1, d2)
    denom = a * e - b * b
    if denom <= T(1e-24) * a * e
        # Parallel segments: check all four endpoint projections for exact global min.
        d_s0, t_s0 = _point_seg_closest(p1, p2, q2)
        d_s1, t_s1 = _point_seg_closest(q1, p2, q2)
        d_t0, s_t0 = _point_seg_closest(p2, p1, q1)
        d_t1, s_t1 = _point_seg_closest(q2, p1, q1)
        best_d, best_s, best_t = d_s0, z, t_s0
        d_s1 < best_d && ((best_d, best_s, best_t) = (d_s1, o, t_s1))
        d_t0 < best_d && ((best_d, best_s, best_t) = (d_t0, s_t0, z))
        d_t1 < best_d && ((best_d, best_s, best_t) = (d_t1, s_t1, o))
        return (best_d, best_s, best_t)
    end
    s = clamp((b * f - c * e) / denom, z, o)
    t = (b * s + f) / e
    if t < z
        t, s = z, clamp(-c / a, z, o)
    elseif t > o
        t, s = o, clamp((b - c) / a, z, o)
    end
    diff = (p1 + s * d1) - (p2 + t * d2)
    return (max(z, dot(diff, diff)), s, t)
end

"""
    segment_segment_dist_sq(p1, q1, p2, q2) -> T

Return the squared Euclidean distance between segments `[p1, q1]` and `[p2, q2]`.
"""
@inline segment_segment_dist_sq(
    p1::SVector{3, T}, q1::SVector{3, T}, p2::SVector{3, T},
    q2::SVector{3, T}
) where {T <: AbstractFloat} = segment_segment_closest(p1, q1, p2, q2)[1]

"""
    tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3) -> NTuple{15, T}

Return the 15 squared distances defining exact triangle-triangle separation:
6 vertex-triangle distances followed by 9 edge-edge distances (Brelje et al., 2020).
"""
@inline function tri_tri_15_dists_sq(
        a1::SVector{3, T}, a2::SVector{3, T}, a3::SVector{3, T},
        b1::SVector{3, T}, b2::SVector{3, T}, b3::SVector{3, T}
)::NTuple{15, T} where {T <: AbstractFloat}
    return (
        point_triangle_dist_sq(a1, b1, b2, b3), point_triangle_dist_sq(a2, b1, b2, b3),
        point_triangle_dist_sq(a3, b1, b2, b3), point_triangle_dist_sq(b1, a1, a2, a3),
        point_triangle_dist_sq(b2, a1, a2, a3), point_triangle_dist_sq(b3, a1, a2, a3),
        segment_segment_dist_sq(a1, a2, b1, b2), segment_segment_dist_sq(a1, a2, b2, b3),
        segment_segment_dist_sq(a1, a2, b3, b1), segment_segment_dist_sq(a2, a3, b1, b2),
        segment_segment_dist_sq(a2, a3, b2, b3), segment_segment_dist_sq(a2, a3, b3, b1),
        segment_segment_dist_sq(a3, a1, b1, b2), segment_segment_dist_sq(a3, a1, b2, b3),
        segment_segment_dist_sq(a3, a1, b3, b1)
    )
end

"""
    aabb_dist_sq(bmin1, bmax1, bmin2, bmax2) -> T

Return the exact squared Euclidean distance between two axis-aligned bounding boxes
(`0` when overlapping or touching).
"""
@inline function aabb_dist_sq(
        bmin1::SVector{3, T}, bmax1::SVector{3, T},
        bmin2::SVector{3, T}, bmax2::SVector{3, T}
)::T where {T <: AbstractFloat}
    d2 = zero(T)
    @inbounds for d in 1:3
        gap = max(zero(T), max(bmin1[d] - bmax2[d], bmin2[d] - bmax1[d]))
        d2 += gap * gap
    end
    return d2
end
