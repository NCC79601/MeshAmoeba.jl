"""
    SurfaceTriMesh{T <: AbstractFloat}

Triangulated surface mesh paired with a preorder [`FlatAABBTree{3, T}`](@ref) for
zero-recursion two-sided ray-casting and barycentric embedding of geometric constraints.
"""
struct SurfaceTriMesh{T <: AbstractFloat}
    coords0::Matrix{T}
    tris::Matrix{Int}
    bvh::FlatAABBTree{3, T}
end

function SurfaceTriMesh(
        coords0::AbstractMatrix{T},
        tris::AbstractMatrix{Int};
        quads::AbstractMatrix{Int} = Matrix{Int}(undef, 4, 0),
        leaf_size::Int = 8
) where {T <: AbstractFloat}
    size(coords0, 1) == 3 ||
        throw(ArgumentError("`coords0` must have 3 rows, got $(size(coords0, 1))."))
    (isempty(tris) || size(tris, 1) == 3) ||
        throw(ArgumentError("`tris` must have 3 rows, got $(size(tris, 1))."))
    (isempty(quads) || size(quads, 1) == 4) ||
        throw(ArgumentError("`quads` must have 4 rows, got $(size(quads, 1))."))
    n_t = size(tris, 2)
    n_q = size(quads, 2)
    n_all = n_t + 2 * n_q
    n_all >= 1 || throw(ArgumentError("`SurfaceTriMesh` requires at least one face."))
    all_tris = Matrix{Int}(undef, 3, n_all)
    @inbounds for f in 1:n_t
        all_tris[1, f] = tris[1, f]
        all_tris[2, f] = tris[2, f]
        all_tris[3, f] = tris[3, f]
    end
    @inbounds for f in 1:n_q
        v1, v2, v3, v4 = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        k = n_t + 2 * (f - 1) + 1
        all_tris[1, k] = v1
        all_tris[2, k] = v2
        all_tris[3, k] = v3
        all_tris[1, k + 1] = v1
        all_tris[2, k + 1] = v3
        all_tris[3, k + 1] = v4
    end
    n_pts = size(coords0, 2)
    mins = Vector{SVector{3, T}}(undef, n_all)
    maxs = Vector{SVector{3, T}}(undef, n_all)
    cents = Vector{SVector{3, T}}(undef, n_all)
    inv3 = one(T) / T(3)
    @inbounds for f in 1:n_all
        i1, i2, i3 = all_tris[1, f], all_tris[2, f], all_tris[3, f]
        (1 <= i1 <= n_pts && 1 <= i2 <= n_pts && 1 <= i3 <= n_pts) ||
            throw(ArgumentError("Triangle $f contains out-of-range vertex index."))
        p1 = SVector{3, T}(coords0[1, i1], coords0[2, i1], coords0[3, i1])
        p2 = SVector{3, T}(coords0[1, i2], coords0[2, i2], coords0[3, i2])
        p3 = SVector{3, T}(coords0[1, i3], coords0[2, i3], coords0[3, i3])
        mins[f] = min.(p1, min.(p2, p3))
        maxs[f] = max.(p1, max.(p2, p3))
        cents[f] = (p1 + p2 + p3) * inv3
    end
    bvh = build_aabb_tree(mins, maxs, cents; leaf_size = leaf_size)
    return SurfaceTriMesh{T}(Matrix{T}(coords0), all_tris, bvh)
end

"""
    extract_surface_trimesh(zone::UnstructuredZone{T}, patch_names::Vector{String}; leaf_size = 8) -> (SurfaceTriMesh{T}, Vector{Int})

Extract a compact local triangulated [`SurfaceTriMesh`](@ref) from the named boundary
patches of `zone` alongside the surface-to-volume vertex map `s2v`.
"""
function extract_surface_trimesh(
        zone::UnstructuredZone{T}, patch_names::Vector{String};
        leaf_size::Int = 8
)::Tuple{SurfaceTriMesh{T}, Vector{Int}} where {T <: AbstractFloat}
    !isempty(patch_names) || throw(ArgumentError("`patch_names` must not be empty."))
    v_map = Dict{Int, Int}()
    s2v = Int[]
    tri_list = Int[]
    for pname in patch_names
        haskey(zone.patches, pname) ||
            throw(KeyError("Patch \"$pname\" not found in zone \"$(zone.name)\"."))
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            verts = patch_face_vertices(patch, f)
            ft = patch.face_types[f]
            local_ids = ntuple(length(verts)) do k
                gv = verts[k]
                get!(v_map, gv) do
                    push!(s2v, gv)
                    length(s2v)
                end
            end
            if ft == CGNS_TRI_3
                push!(tri_list, local_ids[1], local_ids[2], local_ids[3])
            elseif ft == CGNS_QUAD_4
                push!(tri_list, local_ids[1], local_ids[2], local_ids[3])
                push!(tri_list, local_ids[1], local_ids[3], local_ids[4])
            else
                throw(ArgumentError("Unsupported patch face type code: $(Int(ft))."))
            end
        end
    end
    n_s = length(s2v)
    xs = Matrix{T}(undef, 3, n_s)
    @inbounds for i in 1:n_s
        gv = s2v[i]
        xs[1, i] = zone.coords[1, gv]
        xs[2, i] = zone.coords[2, gv]
        xs[3, i] = zone.coords[3, gv]
    end
    tris = reshape(tri_list, 3, div(length(tri_list), 3))
    return (SurfaceTriMesh(xs, tris; leaf_size = leaf_size), s2v)
end

function SurfaceTriMesh(
        zone::UnstructuredZone{T}, patch_names::Vector{String};
        leaf_size::Int = 8
)::SurfaceTriMesh{T} where {T <: AbstractFloat}
    return extract_surface_trimesh(zone, patch_names; leaf_size = leaf_size)[1]
end

"""
    ray_triangle_intersect(orig, dir, p1, p2, p3; tol = 1e-12) -> (hit, t, u, v)

Two-sided Möller-Trumbore ray-triangle intersection returning `(hit, t, u, v)` for any
signed distance `t ∈ (-∞, +∞)` and barycentric weights `(1 - u - v, u, v)` inside
`[-tol, 1 + tol]`.
"""
@inline function ray_triangle_intersect(
        orig::SVector{3, T},
        dir::SVector{3, T},
        p1::SVector{3, T},
        p2::SVector{3, T},
        p3::SVector{3, T};
        tol::T = T(1e-12)
)::Tuple{Bool, T, T, T} where {T <: AbstractFloat}
    e1 = p2 - p1
    e2 = p3 - p1
    pvec = cross(dir, e2)
    det_val = dot(e1, pvec)
    scale = norm(e1) * norm(e2) * norm(dir)
    if abs(det_val) <= tol * max(scale, floatmin(T))
        return (false, zero(T), zero(T), zero(T))
    end
    inv_det = one(T) / det_val
    tvec = orig - p1
    u = dot(tvec, pvec) * inv_det
    if u < -tol || u > one(T) + tol
        return (false, zero(T), zero(T), zero(T))
    end
    qvec = cross(tvec, e1)
    v = dot(dir, qvec) * inv_det
    if v < -tol || u + v > one(T) + tol
        return (false, zero(T), zero(T), zero(T))
    end
    t = dot(e2, qvec) * inv_det
    return (true, t, u, v)
end

@inline function _ray_aabb_hit(
        orig::SVector{3, T},
        dir::SVector{3, T},
        bmin::SVector{3, T},
        bmax::SVector{3, T},
        pad::T
)::Bool where {T <: AbstractFloat}
    tmin = -typemax(T)
    tmax = typemax(T)
    @inbounds for d in 1:3
        lo = bmin[d] - pad
        hi = bmax[d] + pad
        vd = dir[d]
        od = orig[d]
        if abs(vd) <= floatmin(T)
            (od < lo || od > hi) && return false
        else
            inv_d = one(T) / vd
            t1 = (lo - od) * inv_d
            t2 = (hi - od) * inv_d
            if t1 > t2
                t1, t2 = t2, t1
            end
            t1 > tmin && (tmin = t1)
            t2 < tmax && (tmax = t2)
            tmin > tmax && return false
        end
    end
    return true
end

"""
    cast_ray_all_hits(trimesh, orig, dir; tol = 1e-10) -> Vector{Tuple{T, Int, T, T, T}}

Cast a two-sided ray `orig + t * dir` against `trimesh.bvh` using iterative slab
pruning (`MVector{64, Int}` stack), returning sorted, deduplicated
`(t, tri_idx, w1, w2, w3)` hits where hits within physical distance `tol` are merged.
"""
function cast_ray_all_hits(
        trimesh::SurfaceTriMesh{T},
        orig::SVector{3, T},
        dir::SVector{3, T};
        tol::T = T(1e-10)
)::Vector{Tuple{T, Int, T, T, T}} where {T <: AbstractFloat}
    d_norm = norm(dir)
    d_norm > floatmin(T) || throw(ArgumentError("Ray direction must be non-zero."))
    bvh = trimesh.bvh
    coords = trimesh.coords0
    tris = trimesh.tris
    hits = Tuple{T, Int, T, T, T}[]
    n_tree_nodes(bvh) == 0 && return hits

    dir_u = dir / d_norm
    pad = max(tol * T(10), T(1e-10))
    stack = MVector{64, Int}(undef)
    sp = 1
    @inbounds stack[1] = 1
    @inbounds while sp > 0
        nid = stack[sp]
        sp -= 1
        _ray_aabb_hit(orig, dir_u, bvh.bmin[nid], bvh.bmax[nid], pad) || continue
        l = bvh.left[nid]
        if l == 0
            for idx in bvh.start_idx[nid]:bvh.end_idx[nid]
                f = bvh.perm[idx]
                i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
                p1 = SVector{3, T}(coords[1, i1], coords[2, i1], coords[3, i1])
                p2 = SVector{3, T}(coords[1, i2], coords[2, i2], coords[3, i2])
                p3 = SVector{3, T}(coords[1, i3], coords[2, i3], coords[3, i3])
                ok, t, u, v = ray_triangle_intersect(
                    orig, dir, p1, p2, p3; tol = min(tol, T(1e-10))
                )
                if ok
                    push!(hits, (t, f, one(T) - u - v, u, v))
                end
            end
        else
            sp += 1
            stack[sp] = bvh.right[nid]
            sp += 1
            stack[sp] = l
        end
    end

    sort!(hits; by = first)
    isempty(hits) && return hits
    dedup = Tuple{T, Int, T, T, T}[hits[1]]
    @inbounds for k in 2:length(hits)
        if abs(hits[k][1] - dedup[end][1]) * d_norm > tol
            push!(dedup, hits[k])
        end
    end
    return dedup
end

"""
    embed_opposing_pair(trimesh, orig, dir; tol = 1e-10) -> Tuple{BarycentricPoint{T}, BarycentricPoint{T}}

Cast a two-sided ray along `dir` through `orig` and return the outermost pair of
distinct surface hits as [`BarycentricPoint`](@ref) embeddings `(bp_low, bp_high)`.
Throws `ArgumentError` if fewer than two distinct intersections exist.
"""
function embed_opposing_pair(
        trimesh::SurfaceTriMesh{T},
        orig::SVector{3, T},
        dir::SVector{3, T};
        tol::T = T(1e-10)
)::Tuple{BarycentricPoint{T}, BarycentricPoint{T}} where {T <: AbstractFloat}
    hits = cast_ray_all_hits(trimesh, orig, dir; tol = tol)
    length(hits) >= 2 || throw(
        ArgumentError("Ray found $(length(hits)) distinct surface hit(s); need >= 2.")
    )
    h1, h2 = first(hits), last(hits)
    tris = trimesh.tris
    @inbounds begin
        bp1 = BarycentricPoint{T}(
            tris[1, h1[2]], tris[2, h1[2]], tris[3, h1[2]], h1[3], h1[4], h1[5]
        )
        bp2 = BarycentricPoint{T}(
            tris[1, h2[2]], tris[2, h2[2]], tris[3, h2[2]], h2[3], h2[4], h2[5]
        )
    end
    return (bp1, bp2)
end
