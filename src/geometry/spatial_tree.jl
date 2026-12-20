"""
    FlatAABBTree{Dim, T<:AbstractFloat}

Preorder flat binary AABB tree over `Dim`-dimensional primitives or points.

The preorder node layout guarantees `1 <= parent < left < right <= n_nodes`, enabling
recursion-free bottom-up pushup (`nid = n:-1:1`) and top-down pushdown (`nid = 1:n`)
traversals alongside zero-allocation nearest-neighbor and box-overlap queries.
"""
struct FlatAABBTree{Dim, T <: AbstractFloat}
    perm::Vector{Int}
    bmin::Vector{SVector{Dim, T}}
    bmax::Vector{SVector{Dim, T}}
    left::Vector{Int}
    right::Vector{Int}
    start_idx::Vector{Int}
    end_idx::Vector{Int}
    leaf_size::Int
end

"""
    n_tree_nodes(tree::FlatAABBTree) -> Int

Return the total number of internal and leaf nodes stored in `tree`.
"""
@inline n_tree_nodes(tree::FlatAABBTree)::Int = length(tree.bmin)

@inline function _point_aabb_dist_sq(
        p::SVector{Dim, T}, mn::SVector{Dim, T}, mx::SVector{Dim, T}
)::T where {Dim, T <: AbstractFloat}
    d2 = zero(T)
    @inbounds for d in 1:Dim
        v = p[d]
        if v < mn[d]
            delta = mn[d] - v
            d2 += delta * delta
        elseif v > mx[d]
            delta = v - mx[d]
            d2 += delta * delta
        end
    end
    return d2
end

@inline function _point_dist_sq(
        a::SVector{Dim, T}, b::SVector{Dim, T}
)::T where {Dim, T <: AbstractFloat}
    diff = a - b
    return dot(diff, diff)
end

function _build_aabb_node!(
        perm::Vector{Int},
        bmin::Vector{SVector{Dim, T}},
        bmax::Vector{SVector{Dim, T}},
        left::Vector{Int},
        right::Vector{Int},
        start_idx::Vector{Int},
        end_idx::Vector{Int},
        prim_mins::AbstractVector{SVector{Dim, T}},
        prim_maxs::AbstractVector{SVector{Dim, T}},
        centroids::AbstractVector{SVector{Dim, T}},
        next_id::Int,
        s::Int,
        e::Int,
        leaf_size::Int
)::Tuple{Int, Int} where {Dim, T <: AbstractFloat}
    nid = next_id
    next_id += 1

    mn = SVector{Dim, T}(ntuple(_ -> typemax(T), Val(Dim)))
    mx = SVector{Dim, T}(ntuple(_ -> -typemax(T), Val(Dim)))
    @inbounds for idx in s:e
        pidx = perm[idx]
        mn = min.(mn, prim_mins[pidx])
        mx = max.(mx, prim_maxs[pidx])
    end
    @inbounds begin
        bmin[nid] = mn
        bmax[nid] = mx
    end

    if (e - s + 1) <= leaf_size
        @inbounds begin
            start_idx[nid] = s
            end_idx[nid] = e
        end
        return nid, next_id
    end

    span = mx - mn
    axis = 1
    max_span = span[1]
    @inbounds for d in 2:Dim
        if span[d] > max_span
            max_span = span[d]
            axis = d
        end
    end

    mid = (s + e) >>> 1
    # Median partition via partialsort! keeps total tree construction O(N log N).
    # Bind `ax` in a `let` block to avoid boxing the loop-mutated `axis`.
    let ax = axis
        partialsort!(
            @view(perm[s:e]),
            mid - s + 1;
            by = (idx -> (@inbounds centroids[idx][ax]))
        )
    end
    l_id, next_id = _build_aabb_node!(
        perm, bmin, bmax, left, right, start_idx, end_idx,
        prim_mins, prim_maxs, centroids, next_id, s, mid, leaf_size
    )
    r_id, next_id = _build_aabb_node!(
        perm, bmin, bmax, left, right, start_idx, end_idx,
        prim_mins, prim_maxs, centroids, next_id, mid + 1, e, leaf_size
    )
    @inbounds begin
        left[nid] = l_id
        right[nid] = r_id
    end
    return nid, next_id
end

"""
    build_aabb_tree(mins, maxs, centroids; leaf_size::Int = 8) -> FlatAABBTree{Dim, T}

Construct a preorder `FlatAABBTree` from per-primitive bounding-box bounds `mins`, `maxs`,
and split `centroids`. All input vectors must have identical length.
"""
function build_aabb_tree(
        mins::AbstractVector{SVector{Dim, T}},
        maxs::AbstractVector{SVector{Dim, T}},
        centroids::AbstractVector{SVector{Dim, T}};
        leaf_size::Int = 8
)::FlatAABBTree{Dim, T} where {Dim, T <: AbstractFloat}
    n = length(mins)
    (length(maxs) == n && length(centroids) == n) || throw(
        ArgumentError("`mins`, `maxs`, and `centroids` must have identical length.")
    )
    leaf_size >= 1 || throw(ArgumentError("`leaf_size` must be >= 1."))

    perm = collect(1:n)
    max_nodes = max(1, 2 * n)
    bmin = Vector{SVector{Dim, T}}(undef, max_nodes)
    bmax = Vector{SVector{Dim, T}}(undef, max_nodes)
    left = zeros(Int, max_nodes)
    right = zeros(Int, max_nodes)
    start_idx = zeros(Int, max_nodes)
    end_idx = zeros(Int, max_nodes)

    used = if n > 0
        _, next_id = _build_aabb_node!(
            perm, bmin, bmax, left, right, start_idx, end_idx,
            mins, maxs, centroids, 1, 1, n, leaf_size
        )
        next_id - 1
    else
        0
    end
    resize!(bmin, used)
    resize!(bmax, used)
    resize!(left, used)
    resize!(right, used)
    resize!(start_idx, used)
    resize!(end_idx, used)
    return FlatAABBTree{Dim, T}(
        perm, bmin, bmax, left, right, start_idx, end_idx, leaf_size)
end

"""
    build_point_tree(pts; leaf_size::Int = 8) -> FlatAABBTree{Dim, T}

Construct a preorder `FlatAABBTree` over a cloud of `Dim`-dimensional points `pts`.
"""
function build_point_tree(
        pts::AbstractVector{SVector{Dim, T}};
        leaf_size::Int = 8
)::FlatAABBTree{Dim, T} where {Dim, T <: AbstractFloat}
    return build_aabb_tree(pts, pts, pts; leaf_size = leaf_size)
end

"""
    nearest_point(tree::FlatAABBTree{Dim, T}, pts, query::SVector{Dim, T}) -> Tuple{Int, T}

Find the closest point in `pts` to `query` using zero-allocation closer-child-first
branch-and-bound traversal. Returns `(index, distance)`.
"""
function nearest_point(
        tree::FlatAABBTree{Dim, T},
        pts::AbstractVector{SVector{Dim, T}},
        query::SVector{Dim, T}
)::Tuple{Int, T} where {Dim, T <: AbstractFloat}
    isempty(tree.bmin) && throw(ArgumentError("Cannot query an empty `FlatAABBTree`."))

    stack_nid = MVector{64, Int}(undef)
    stack_d2 = MVector{64, T}(undef)
    top = 1
    @inbounds begin
        stack_nid[1] = 1
        stack_d2[1] = _point_aabb_dist_sq(query, tree.bmin[1], tree.bmax[1])
    end

    best_idx = 0
    best_d2 = typemax(T)

    @inbounds while top > 0
        nid = stack_nid[top]
        nd2 = stack_d2[top]
        top -= 1
        nd2 >= best_d2 && continue

        s = tree.start_idx[nid]
        if s > 0
            e = tree.end_idx[nid]
            for k in s:e
                pidx = tree.perm[k]
                d2 = _point_dist_sq(query, pts[pidx])
                if d2 < best_d2
                    best_d2 = d2
                    best_idx = pidx
                end
            end
        else
            l_id = tree.left[nid]
            r_id = tree.right[nid]
            dl2 = _point_aabb_dist_sq(query, tree.bmin[l_id], tree.bmax[l_id])
            dr2 = _point_aabb_dist_sq(query, tree.bmin[r_id], tree.bmax[r_id])
            # Push farther child first so the closer child is popped immediately.
            if dl2 <= dr2
                if dr2 < best_d2
                    top += 1
                    stack_nid[top] = r_id
                    stack_d2[top] = dr2
                end
                if dl2 < best_d2
                    top += 1
                    stack_nid[top] = l_id
                    stack_d2[top] = dl2
                end
            else
                if dl2 < best_d2
                    top += 1
                    stack_nid[top] = l_id
                    stack_d2[top] = dl2
                end
                if dr2 < best_d2
                    top += 1
                    stack_nid[top] = r_id
                    stack_d2[top] = dr2
                end
            end
        end
    end

    return best_idx, sqrt(best_d2)
end

"""
    query_box!(hits::Vector{Int}, tree::FlatAABBTree{Dim, T}, qmin, qmax, stack::Vector{Int}) -> Vector{Int}

Populate `hits` with candidate primitive indices from all leaf nodes intersecting the
query box `[qmin, qmax]`. Performs no heap allocations when `hits` and `stack` are
preallocated with sufficient capacity.
"""
function query_box!(
        hits::Vector{Int},
        tree::FlatAABBTree{Dim, T},
        qmin::SVector{Dim, T},
        qmax::SVector{Dim, T},
        stack::Vector{Int}
)::Vector{Int} where {Dim, T <: AbstractFloat}
    empty!(hits)
    isempty(tree.bmin) && return hits

    empty!(stack)
    push!(stack, 1)
    @inbounds while !isempty(stack)
        nid = pop!(stack)
        bm = tree.bmin[nid]
        bx = tree.bmax[nid]
        overlap = true
        for d in 1:Dim
            if qmax[d] < bm[d] || qmin[d] > bx[d]
                overlap = false
                break
            end
        end
        overlap || continue

        s = tree.start_idx[nid]
        if s > 0
            e = tree.end_idx[nid]
            for k in s:e
                push!(hits, tree.perm[k])
            end
        else
            push!(stack, tree.left[nid])
            push!(stack, tree.right[nid])
        end
    end
    return hits
end
