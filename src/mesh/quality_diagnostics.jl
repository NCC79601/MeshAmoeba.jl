# General physical-space mesh diagnostics: wall boundary-layer spacing/orthogonality,
# exact 3x3x3 Bernstein-coefficient hexahedral validity, and periodic point-to-surface
# clearance statistics.

const _QD_HEX_FACES = (
    (1, 2, 3, 4), (5, 8, 7, 6), (1, 5, 6, 2), (2, 6, 7, 3), (3, 7, 8, 4), (4, 8, 5, 1)
)
const _QD_HEX_OPP = (
    (5, 6, 7, 8), (1, 4, 3, 2), (4, 8, 7, 3), (1, 5, 8, 4), (2, 6, 5, 1), (3, 7, 6, 2)
)
const _QD_PEN_QUAD_FACES = ((1, 4, 5, 2), (2, 5, 6, 3), (3, 6, 4, 1))
const _QD_PEN_QUAD_OPP = ((3, 6), (1, 4), (2, 5))
const _QD_PEN_TRI_FACES = ((1, 2, 3), (4, 6, 5))
const _QD_PEN_TRI_OPP = ((4, 5, 6), (1, 2, 3))

@inline function _qd_sorted_quantile(vals::Vector{T}, q::Float64)::T where {T <:
                                                                            AbstractFloat}
    n = length(vals)
    n == 0 && return zero(T)
    n == 1 && return vals[1]
    pos = clamp(q, 0.0, 1.0) * (n - 1) + 1.0
    lo = floor(Int, pos)
    hi = min(lo + 1, n)
    w = T(pos - lo)
    return (one(T) - w) * vals[lo] + w * vals[hi]
end

@inline function _qd_face_normal_and_centroid(
        X::AbstractMatrix{T}, cv, ft
) where {T <: AbstractFloat}
    nf = length(ft)
    c = zero(SVector{3, T})
    @inbounds for k in 1:nf
        v = cv[ft[k]]
        c += SVector{3, T}(X[1, v], X[2, v], X[3, v])
    end
    c = c / T(nf)
    n = zero(SVector{3, T})
    @inbounds for k in 1:nf
        v1 = cv[ft[k]]
        v2 = cv[ft[k == nf ? 1 : k + 1]]
        p1 = SVector{3, T}(X[1, v1], X[2, v1], X[3, v1]) - c
        p2 = SVector{3, T}(X[1, v2], X[2, v2], X[3, v2]) - c
        n += cross(p1, p2)
    end
    ln = norm(n)
    return c, (ln > T(1.0e-30) ? n / ln : zero(SVector{3, T}))
end

@inline function _qd_opp_centroid(
        X::AbstractMatrix{T}, cv, ot
) where {T <: AbstractFloat}
    no = length(ot)
    c = zero(SVector{3, T})
    @inbounds for k in 1:no
        v = cv[ot[k]]
        c += SVector{3, T}(X[1, v], X[2, v], X[3, v])
    end
    return c / T(no)
end

@inline function _qd_face_height_and_angle(
        X::AbstractMatrix{T}, cv, ft, ot
) where {T <: AbstractFloat}
    cw, nw = _qd_face_normal_and_centroid(X, cv, ft)
    norm(nw) <= zero(T) && return (zero(T), zero(T), false)
    co = _qd_opp_centroid(X, cv, ot)
    dv = co - cw
    dlen = norm(dv)
    dlen <= T(1.0e-30) && return (zero(T), zero(T), false)
    h_perp = abs(dot(dv, nw))
    # Angle between mean wall-to-layer vector and wall tangent plane (90 deg = orthogonal).
    ang = asind(clamp(h_perp / dlen, zero(T), one(T)))
    return (h_perp, ang, true)
end

"""
    wall_boundary_layer_stats(zone, wall_verts; X_base = nothing) -> NamedTuple

Measure physical first-layer perpendicular wall spacing `h_perp` and orthogonality angle
`alpha_perp` (degrees, `90` = orthogonal) across all `CGNS_HEXA_8` and `CGNS_PENTA_6` cell
faces whose vertices all lie in `wall_verts`. Also reports the 5th-percentile angle
`angle_p05`. When baseline coordinates `X_base` are provided, also reports the per-face
thickness ratio `h_perp / h_perp0` (`ratio_min`, `ratio_p01`, `ratio_med`, `ratio_p95`,
`ratio_p99`) and `n_height_outside_15pct`.
"""
function wall_boundary_layer_stats(
        zone::UnstructuredZone{T},
        wall_verts::AbstractVector{Int};
        X_base::Union{Nothing, AbstractMatrix{T}} = nothing
) where {T <: AbstractFloat}
    wset = Set{Int}(wall_verts)
    X = zone.coords
    hs = T[]
    angs = T[]
    rats = T[]
    @inbounds for e in 1:n_cells(zone)
        ct = zone.cell_types[e]
        cv = cell_vertices(zone, e)
        if ct == CGNS_HEXA_8
            for fi in 1:6
                ft = _QD_HEX_FACES[fi]
                all(k -> cv[ft[k]] in wset, 1:4) || continue
                h1, a1, ok1 = _qd_face_height_and_angle(X, cv, ft, _QD_HEX_OPP[fi])
                ok1 || continue
                push!(hs, h1)
                push!(angs, a1)
                if X_base !== nothing
                    h0, _, ok0 = _qd_face_height_and_angle(X_base, cv, ft, _QD_HEX_OPP[fi])
                    (ok0 && h0 > T(1.0e-30)) && push!(rats, h1 / h0)
                end
            end
        elseif ct == CGNS_PENTA_6
            for fi in 1:3
                ft = _QD_PEN_QUAD_FACES[fi]
                all(k -> cv[ft[k]] in wset, 1:4) || continue
                h1, a1, ok1 = _qd_face_height_and_angle(X, cv, ft, _QD_PEN_QUAD_OPP[fi])
                ok1 || continue
                push!(hs, h1)
                push!(angs, a1)
                if X_base !== nothing
                    h0, _, ok0 = _qd_face_height_and_angle(
                        X_base, cv, ft, _QD_PEN_QUAD_OPP[fi]
                    )
                    (ok0 && h0 > T(1.0e-30)) && push!(rats, h1 / h0)
                end
            end
            for fi in 1:2
                ft = _QD_PEN_TRI_FACES[fi]
                all(k -> cv[ft[k]] in wset, 1:3) || continue
                h1, a1, ok1 = _qd_face_height_and_angle(X, cv, ft, _QD_PEN_TRI_OPP[fi])
                ok1 || continue
                push!(hs, h1)
                push!(angs, a1)
                if X_base !== nothing
                    h0, _, ok0 = _qd_face_height_and_angle(
                        X_base, cv, ft, _QD_PEN_TRI_OPP[fi]
                    )
                    (ok0 && h0 > T(1.0e-30)) && push!(rats, h1 / h0)
                end
            end
        end
    end
    sort!(hs)
    sort!(angs)
    sort!(rats)
    return (
        min_h = isempty(hs) ? zero(T) : hs[1],
        med_h = _qd_sorted_quantile(hs, 0.5),
        max_h = isempty(hs) ? zero(T) : hs[end],
        min_angle_deg = isempty(angs) ? zero(T) : angs[1],
        angle_p05 = isempty(angs) ? zero(T) : _qd_sorted_quantile(angs, 0.05),
        med_angle_deg = _qd_sorted_quantile(angs, 0.5),
        n_samples = length(hs),
        ratio_min = isempty(rats) ? one(T) : rats[1],
        ratio_p01 = isempty(rats) ? one(T) : _qd_sorted_quantile(rats, 0.01),
        ratio_med = isempty(rats) ? one(T) : _qd_sorted_quantile(rats, 0.5),
        ratio_p95 = isempty(rats) ? one(T) : _qd_sorted_quantile(rats, 0.95),
        ratio_p99 = isempty(rats) ? one(T) : _qd_sorted_quantile(rats, 0.99),
        n_height_outside_15pct = count(r -> abs(r - one(T)) > T(0.15), rats)
    )
end

@inline function _qd_faces_share_edge(f1::NTuple{4, Int}, f2::NTuple{4, Int})::Bool
    shared = 0
    @inbounds for a in 1:4, b in 1:4

        f1[a] == f2[b] && (shared += 1)
    end
    return shared >= 2
end

@inline function _qd_inward_face_frame(
        X::AbstractMatrix{T}, cv, ft, ot
) where {T <: AbstractFloat}
    cw, nw = _qd_face_normal_and_centroid(X, cv, ft)
    norm(nw) <= zero(T) && return (cw, nw, false)
    co = _qd_opp_centroid(X, cv, ot)
    if dot(co - cw, nw) < zero(T)
        nw = -nw
    end
    return (cw, nw, true)
end

"""
    wall_junction_compatibility(zone, wall_a_verts, wall_b_verts; X_base = nothing, tol = 0.2182) -> NamedTuple

Measure the dimensionless wall-junction compatibility indicator

```math
\\eta = \\frac{\\|2(C_A - C_B) + h_A^0 n_A - h_B^0 n_B\\|}{h_A^0 + h_B^0}
```

over every `CGNS_HEXA_8` element containing an edge-adjacent pair of faces lying
respectively in `wall_a_verts` and `wall_b_verts`, where `C_A, C_B` are face centroids,
`n_A, n_B` are inward unit face normals, and `h_A^0, h_B^0` are first-layer perpendicular
heights evaluated on `X_base` (or on `zone.coords` when `X_base === nothing`).

The default threshold `tol = 0.2182` corresponds to the relaxed tolerance of `>= 80°`
orthogonality and `±10%` first-layer height variation
(`sqrt(0.1^2 + (1.1 * tan(10°))^2)`). Returns `(n_junctions, min_eta, med_eta, max_eta,
n_incompatible, tol)`.
"""
function wall_junction_compatibility(
        zone::UnstructuredZone{T},
        wall_a_verts::AbstractVector{Int},
        wall_b_verts::AbstractVector{Int};
        X_base::Union{Nothing, AbstractMatrix{T}} = nothing,
        tol::Real = 0.2182
) where {T <: AbstractFloat}
    set_a = Set{Int}(wall_a_verts)
    set_b = Set{Int}(wall_b_verts)
    X = zone.coords
    X0 = X_base === nothing ? X : X_base
    tol_t = T(tol)
    etas = T[]
    @inbounds for e in 1:n_cells(zone)
        zone.cell_types[e] == CGNS_HEXA_8 || continue
        cv = cell_vertices(zone, e)
        for fa in 1:6
            fta = _QD_HEX_FACES[fa]
            all(k -> cv[fta[k]] in set_a, 1:4) || continue
            for fb in 1:6
                fb == fa && continue
                _qd_faces_share_edge(fta, _QD_HEX_FACES[fb]) || continue
                ftb = _QD_HEX_FACES[fb]
                all(k -> cv[ftb[k]] in set_b, 1:4) || continue
                # Skip identical face shared by both sets (only edge-adjacent junctions).
                ca, na, oka = _qd_inward_face_frame(X, cv, fta, _QD_HEX_OPP[fa])
                cb, nb, okb = _qd_inward_face_frame(X, cv, ftb, _QD_HEX_OPP[fb])
                (oka && okb) || continue
                ha0, _, okha = _qd_face_height_and_angle(X0, cv, fta, _QD_HEX_OPP[fa])
                hb0, _, okhb = _qd_face_height_and_angle(X0, cv, ftb, _QD_HEX_OPP[fb])
                (okha && okhb) || continue
                denom = ha0 + hb0
                denom > T(1.0e-30) || continue
                eta = norm(T(2) * (ca - cb) + ha0 * na - hb0 * nb) / denom
                push!(etas, eta)
            end
        end
    end
    sort!(etas)
    return (
        n_junctions = length(etas),
        min_eta = isempty(etas) ? zero(T) : etas[1],
        med_eta = _qd_sorted_quantile(etas, 0.5),
        max_eta = isempty(etas) ? zero(T) : etas[end],
        n_incompatible = count(>(tol_t), etas),
        tol = tol_t
    )
end

@inline function _qd_hex_jac_det(
        p1::SVector{3, T}, p2::SVector{3, T}, p3::SVector{3, T}, p4::SVector{3, T},
        p5::SVector{3, T}, p6::SVector{3, T}, p7::SVector{3, T}, p8::SVector{3, T},
        u::T, v::T, w::T
)::T where {T <: AbstractFloat}
    u0, v0, w0 = one(T) - u, one(T) - v, one(T) - w
    du = (v0 * w0) * (p2 - p1) + (v * w0) * (p3 - p4) +
         (v0 * w) * (p6 - p5) + (v * w) * (p7 - p8)
    dv = (u0 * w0) * (p4 - p1) + (u * w0) * (p3 - p2) +
         (u0 * w) * (p8 - p5) + (u * w) * (p7 - p6)
    dw = (u0 * v0) * (p5 - p1) + (u * v0) * (p6 - p2) +
         (u * v) * (p7 - p3) + (u0 * v) * (p8 - p4)
    return dot(du, cross(dv, dw))
end

@inline function _qd_lagrange_to_bernstein3(
        f0::T, fm::T, f1::T
)::NTuple{3, T} where {T <: AbstractFloat}
    return (f0, T(2) * fm - T(0.5) * (f0 + f1), f1)
end

"""
    hex_bernstein_validity(zone::UnstructuredZone{T}) -> Tuple{Int, Int}

Check strict positivity of the Jacobian determinant across every `CGNS_HEXA_8` element in
`zone` by evaluating the degree-`(2, 2, 2)` trilinear Jacobian determinant on the `3×3×3`
grid `{0, 0.5, 1}³` and converting separably to exact Bernstein-Bézier coefficients.

By the convex-hull property of Bernstein polynomials, all 27 coefficients being strictly
positive is a sufficient condition for `det J(ξ, η, ζ) > 0` everywhere inside the hex.
Returns `(n_valid, n_failed)`. Non-hexahedral cells are skipped.
"""
function hex_bernstein_validity(
        zone::UnstructuredZone{T}
)::Tuple{Int, Int} where {T <: AbstractFloat}
    X = zone.coords
    nodes = (zero(T), T(0.5), one(T))
    vals = MVector{27, T}(undef)
    n_valid = 0
    n_failed = 0
    @inbounds for e in 1:n_cells(zone)
        zone.cell_types[e] == CGNS_HEXA_8 || continue
        cv = cell_vertices(zone, e)
        p1 = SVector{3, T}(X[1, cv[1]], X[2, cv[1]], X[3, cv[1]])
        p2 = SVector{3, T}(X[1, cv[2]], X[2, cv[2]], X[3, cv[2]])
        p3 = SVector{3, T}(X[1, cv[3]], X[2, cv[3]], X[3, cv[3]])
        p4 = SVector{3, T}(X[1, cv[4]], X[2, cv[4]], X[3, cv[4]])
        p5 = SVector{3, T}(X[1, cv[5]], X[2, cv[5]], X[3, cv[5]])
        p6 = SVector{3, T}(X[1, cv[6]], X[2, cv[6]], X[3, cv[6]])
        p7 = SVector{3, T}(X[1, cv[7]], X[2, cv[7]], X[3, cv[7]])
        p8 = SVector{3, T}(X[1, cv[8]], X[2, cv[8]], X[3, cv[8]])

        for k in 1:3, j in 1:3, i in 1:3
            idx = i + 3 * (j - 1) + 9 * (k - 1)
            vals[idx] = _qd_hex_jac_det(
                p1, p2, p3, p4, p5, p6, p7, p8, nodes[i], nodes[j], nodes[k]
            )
        end
        # Separable Lagrange-to-Bernstein conversion along u, v, w
        for k in 1:3, j in 1:3

            base = 3 * (j - 1) + 9 * (k - 1)
            b0, b1, b2 = _qd_lagrange_to_bernstein3(
                vals[base + 1], vals[base + 2], vals[base + 3]
            )
            vals[base + 1] = b0
            vals[base + 2] = b1
            vals[base + 3] = b2
        end
        for k in 1:3, i in 1:3

            base = i + 9 * (k - 1)
            b0, b1, b2 = _qd_lagrange_to_bernstein3(
                vals[base], vals[base + 3], vals[base + 6]
            )
            vals[base] = b0
            vals[base + 3] = b1
            vals[base + 6] = b2
        end
        for j in 1:3, i in 1:3

            base = i + 3 * (j - 1)
            b0, b1, b2 = _qd_lagrange_to_bernstein3(
                vals[base], vals[base + 9], vals[base + 18]
            )
            vals[base] = b0
            vals[base + 9] = b1
            vals[base + 18] = b2
        end
        ok = true
        for idx in 1:27
            if vals[idx] <= zero(T) || !isfinite(vals[idx])
                ok = false
                break
            end
        end
        if ok
            n_valid += 1
        else
            n_failed += 1
        end
    end
    return (n_valid, n_failed)
end

function _qd_point_to_tri_bvh_dist(
        p::SVector{3, T},
        bvh::FlatAABBTree{3, T},
        X_tri::AbstractMatrix{T},
        tris::AbstractMatrix{Int}
)::T where {T <: AbstractFloat}
    n_tree_nodes(bvh) == 0 && return typemax(T)
    best = typemax(T)
    stack = Int[1]
    @inbounds while !isempty(stack)
        na = pop!(stack)
        d2b = aabb_dist_sq(p, p, bvh.bmin[na], bvh.bmax[na])
        d2b >= best && continue
        la = bvh.left[na]
        if la == 0
            for ia in bvh.start_idx[na]:bvh.end_idx[na]
                f = bvh.perm[ia]
                a = SVector{3, T}(
                    X_tri[1, tris[1, f]], X_tri[2, tris[1, f]], X_tri[3, tris[1, f]]
                )
                b = SVector{3, T}(
                    X_tri[1, tris[2, f]], X_tri[2, tris[2, f]], X_tri[3, tris[2, f]]
                )
                c = SVector{3, T}(
                    X_tri[1, tris[3, f]], X_tri[2, tris[3, f]], X_tri[3, tris[3, f]]
                )
                d2, _, _, _ = point_triangle_closest(p, a, b, c)
                d2 < best && (best = d2)
            end
        else
            ra = bvh.right[na]
            dl = aabb_dist_sq(p, p, bvh.bmin[la], bvh.bmax[la])
            dr = aabb_dist_sq(p, p, bvh.bmin[ra], bvh.bmax[ra])
            if dl <= dr
                dr < best && push!(stack, ra)
                dl < best && push!(stack, la)
            else
                dl < best && push!(stack, la)
                dr < best && push!(stack, ra)
            end
        end
    end
    return sqrt(max(zero(T), best))
end

"""
    surface_clearance_stats(X_src, src_verts, zone, target_patch_names; cs = nothing, n_blades = 0) -> NamedTuple

Compute exact 3D point-to-triangle distance statistics `(min_gap, med_gap, max_gap)` from
vertex subset `src_verts` of `X_src` to the triangulated surface patches listed in
`target_patch_names` of `zone`. When `cs isa CylindricalCoordSystem` and `n_blades > 1`,
`±1` rotational periodic copies (`±2π / n_blades`) are included in the target surface BVH.
"""
function surface_clearance_stats(
        X_src::AbstractMatrix{T},
        src_verts::AbstractVector{Int},
        zone::UnstructuredZone{T},
        target_patch_names::AbstractVector{String};
        cs::Union{Nothing, CylindricalCoordSystem} = nothing,
        n_blades::Int = 0
) where {T <: AbstractFloat}
    isempty(src_verts) && return (min_gap = zero(T), med_gap = zero(T), max_gap = zero(T))
    # Collect target patch vertices and triangles
    v_map = Dict{Int, Int}()
    base_pts = SVector{3, T}[]
    base_tris = NTuple{3, Int}[]
    X_tgt = zone.coords
    lids = Int[]
    for pname in target_patch_names
        haskey(zone.patches, pname) || continue
        pv = zone.patches[pname]
        for f in 1:(length(pv.face_offsets) - 1)
            o0 = pv.face_offsets[f]
            o1 = pv.face_offsets[f + 1] - 1
            nf = o1 - o0 + 1
            nf >= 3 || continue
            resize!(lids, nf)
            for k in 1:nf
                gv = pv.face_nodes[o0 + k - 1]
                lid = get!(v_map, gv) do
                    push!(base_pts, SVector{3, T}(X_tgt[1, gv], X_tgt[2, gv], X_tgt[3, gv]))
                    length(base_pts)
                end
                lids[k] = lid
            end
            for k in 2:(nf - 1)
                push!(base_tris, (lids[1], lids[k], lids[k + 1]))
            end
        end
    end
    isempty(base_tris) && return (min_gap = zero(T), med_gap = zero(T), max_gap = zero(T))

    shifts = if cs isa CylindricalCoordSystem && n_blades > 1
        dth = T(2) * T(pi) / T(n_blades)
        (zero(T), dth, -dth, T(2) * dth, -T(2) * dth)
    else
        (zero(T),)
    end
    np_base = length(base_pts)
    nt_base = length(base_tris)
    ns = length(shifts)
    X_tri = Matrix{T}(undef, 3, np_base * ns)
    tris = Matrix{Int}(undef, 3, nt_base * ns)

    if cs isa CylindricalCoordSystem && n_blades > 1
        orig = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
        e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
        e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
        e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
        e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
        for (si, ang) in enumerate(shifts)
            po = (si - 1) * np_base
            to = (si - 1) * nt_base
            s, c = sincos(ang)
            @inbounds for k in 1:np_base
                d = base_pts[k] - orig
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                p = orig + z * e3 + (c * c1 - s * c2) * e1 + (s * c1 + c * c2) * e2
                X_tri[1, po + k] = p[1]
                X_tri[2, po + k] = p[2]
                X_tri[3, po + k] = p[3]
            end
            @inbounds for f in 1:nt_base
                t = base_tris[f]
                tris[1, to + f] = po + t[1]
                tris[2, to + f] = po + t[2]
                tris[3, to + f] = po + t[3]
            end
        end
    else
        @inbounds for k in 1:np_base
            p = base_pts[k]
            X_tri[1, k] = p[1]
            X_tri[2, k] = p[2]
            X_tri[3, k] = p[3]
        end
        @inbounds for f in 1:nt_base
            t = base_tris[f]
            tris[1, f] = t[1]
            tris[2, f] = t[2]
            tris[3, f] = t[3]
        end
    end

    bvh = _build_tri_bvh(X_tri, tris)
    gaps = Vector{T}(undef, length(src_verts))
    @inbounds for (i, gv) in enumerate(src_verts)
        p = SVector{3, T}(X_src[1, gv], X_src[2, gv], X_src[3, gv])
        gaps[i] = _qd_point_to_tri_bvh_dist(p, bvh, X_tri, tris)
    end
    sort!(gaps)
    return (
        min_gap = gaps[1],
        med_gap = _qd_sorted_quantile(gaps, 0.5),
        max_gap = gaps[end]
    )
end
