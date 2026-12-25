"""
    group_rotate_numerator_adj(sym, g, v::SVector{Dim, T}) -> SVector{Dim, T}

Apply the transpose (adjoint) `Q_gᵀ` of the symmetry group numerator rotation for
element `g` to cotangent vector `v`.
"""
@inline function group_rotate_numerator_adj(
        ::NoSymmetry{Dim}, g::Int, v::SVector{Dim, T}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    return v
end

@inline function group_rotate_numerator_adj(
        ::TranslationalPeriodicity{Dim, T}, g::Int, v::SVector{Dim, T}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    return v
end

@inline function group_rotate_numerator_adj(
        sym::RotationalPeriodicity{T}, g::Int, v::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds return sym.inv_rotations[g] * v
end

@inline function group_rotate_numerator_adj(
        sym::PlanarReflectionSymmetry{T}, g::Int, v::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds return transpose(sym.matrices[g]) * v
end

@inline function group_rotate_numerator_adj(
        sym::CompositeSymmetryGroup{Dim}, g::Int, v::SVector{Dim, T}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    n2 = n_group_elements(sym.g2)
    i1 = div(g - 1, n2) + 1
    i2 = rem(g - 1, n2) + 1
    return group_rotate_numerator_adj(sym.g2, i2, group_rotate_numerator_adj(sym.g1, i1, v))
end

"""
    pushdown_condensed_tree!(dM_surf, db_surf, dM_tree, db_tree, topo) -> nothing

Recursion-free preorder top-down adjoint (`nid = 1:n_nodes`) of
[`pushup_condensed_tree!`](@ref) for both `:area_weighted` and count-weighted
`:unweighted` aggregation modes. Accumulates into `(dM_surf, db_surf)` and zeroes
`(dM_tree, db_tree)` as each node is consumed.
"""
function pushdown_condensed_tree!(
        dM_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        db_surf::AbstractVector{SVector{Dim, T}},
        dM_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        db_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T}
) where {Dim, T <: AbstractFloat, D2}
    tree = topo.tree
    n_nodes = n_tree_nodes(tree)
    n_nodes == 0 && return nothing
    weighted = topo.pushup_mode == :area_weighted
    area0 = topo.area0
    tree_area = topo.tree_area
    tree_count = topo.tree_count
    left = tree.left
    right = tree.right
    perm = tree.perm
    sidx = tree.start_idx
    eidx = tree.end_idx
    zM = zero(SMatrix{Dim, Dim, T, D2})
    zb = zero(SVector{Dim, T})

    @inbounds for nid in 1:n_nodes
        gm = dM_tree[nid]
        gb = db_tree[nid]
        dM_tree[nid] = zM
        db_tree[nid] = zb
        l = left[nid]
        if l == 0
            s, e = sidx[nid], eidx[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    for idx in s:e
                        pidx = perm[idx]
                        w = area0[pidx] * inv_d
                        dM_surf[pidx] += w * gm
                        db_surf[pidx] += w * gb
                    end
                end
            else
                inv_n = one(T) / T(e - s + 1)
                for idx in s:e
                    pidx = perm[idx]
                    dM_surf[pidx] += inv_n * gm
                    db_surf[pidx] += inv_n * gb
                end
            end
        else
            r = right[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    wl = tree_area[l] * inv_d
                    wr = tree_area[r] * inv_d
                    dM_tree[l] += wl * gm
                    db_tree[l] += wl * gb
                    dM_tree[r] += wr * gm
                    db_tree[r] += wr * gb
                end
            else
                inv_n = one(T) / T(tree_count[nid])
                wl = T(tree_count[l]) * inv_n
                wr = T(tree_count[r]) * inv_n
                dM_tree[l] += wl * gm
                db_tree[l] += wl * gb
                dM_tree[r] += wr * gm
                db_tree[r] += wr * gb
            end
        end
    end
    return nothing
end

function _pushup_single!(
        d_tree::AbstractVector{V},
        d_surf::AbstractVector{V},
        topo::IDWarpTopology
) where {V}
    tree = topo.tree
    n_nodes = n_tree_nodes(tree)
    n_nodes == 0 && return nothing
    T = eltype(topo.area0)
    weighted = topo.pushup_mode == :area_weighted
    area0 = topo.area0
    tree_area = topo.tree_area
    tree_count = topo.tree_count
    left, right, perm = tree.left, tree.right, tree.perm
    sidx, eidx = tree.start_idx, tree.end_idx
    zv = zero(V)

    @inbounds for nid in n_nodes:-1:1
        l = left[nid]
        if l == 0
            s, e = sidx[nid], eidx[nid]
            acc = zv
            if weighted
                for idx in s:e
                    pidx = perm[idx]
                    acc += area0[pidx] * d_surf[pidx]
                end
                denom = tree_area[nid]
                d_tree[nid] = denom > zero(T) ? (acc * (one(T) / denom)) : zv
            else
                for idx in s:e
                    acc += d_surf[perm[idx]]
                end
                d_tree[nid] = acc * (one(T) / T(e - s + 1))
            end
        else
            r = right[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    d_tree[nid] = (tree_area[l] * inv_d) * d_tree[l] +
                                  (tree_area[r] * inv_d) * d_tree[r]
                else
                    d_tree[nid] = zv
                end
            else
                inv_n = one(T) / T(tree_count[nid])
                d_tree[nid] = (T(tree_count[l]) * inv_n) * d_tree[l] +
                              (T(tree_count[r]) * inv_n) * d_tree[r]
            end
        end
    end
    return nothing
end

function _pushdown_single!(::Nothing, ::Nothing, ::IDWarpTopology)
    return nothing
end
function _pushdown_single!(::Any, ::Nothing, ::IDWarpTopology)
    return nothing
end
function _pushdown_single!(
        ::Nothing,
        d_tree::AbstractVector{V},
        ::IDWarpTopology
) where {V}
    # Primal pushup overwrites d_tree; clear stale upstream cotangents on Const surface.
    fill!(d_tree, zero(V))
    return nothing
end

function _pushdown_single!(
        d_surf::AbstractVector{V},
        d_tree::AbstractVector{V},
        topo::IDWarpTopology
) where {V}
    tree = topo.tree
    n_nodes = n_tree_nodes(tree)
    n_nodes == 0 && return nothing
    T = eltype(topo.area0)
    weighted = topo.pushup_mode == :area_weighted
    area0 = topo.area0
    tree_area = topo.tree_area
    tree_count = topo.tree_count
    left, right, perm = tree.left, tree.right, tree.perm
    sidx, eidx = tree.start_idx, tree.end_idx
    zv = zero(V)
    @inbounds for nid in 1:n_nodes
        g = d_tree[nid]
        d_tree[nid] = zv
        l = left[nid]
        if l == 0
            s, e = sidx[nid], eidx[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    for idx in s:e
                        pidx = perm[idx]
                        d_surf[pidx] += (area0[pidx] * inv_d) * g
                    end
                end
            else
                inv_n = one(T) / T(e - s + 1)
                for idx in s:e
                    d_surf[perm[idx]] += inv_n * g
                end
            end
        else
            r = right[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    d_tree[l] += (tree_area[l] * inv_d) * g
                    d_tree[r] += (tree_area[r] * inv_d) * g
                end
            else
                inv_n = one(T) / T(tree_count[nid])
                d_tree[l] += (T(tree_count[l]) * inv_n) * g
                d_tree[r] += (T(tree_count[r]) * inv_n) * g
            end
        end
    end
    return nothing
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(pushup_condensed_tree!)},
        ::Type{RT},
        M_tree::Annotation,
        b_tree::Annotation,
        M_surf::Annotation,
        b_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    if EnzymeRules.needs_primal(config)
        pushup_condensed_tree!(M_tree.val, b_tree.val, M_surf.val, b_surf.val, topo.val)
    end
    if !(M_tree isa Const) && !(b_tree isa Const) && !(M_surf isa Const) &&
       !(b_surf isa Const)
        pushup_condensed_tree!(M_tree.dval, b_tree.dval, M_surf.dval, b_surf.dval, topo.val)
    else
        if !(M_tree isa Const)
            if M_surf isa Const
                fill!(M_tree.dval, zero(eltype(M_tree.dval)))
            else
                _pushup_single!(M_tree.dval, M_surf.dval, topo.val)
            end
        end
        if !(b_tree isa Const)
            if b_surf isa Const
                fill!(b_tree.dval, zero(eltype(b_tree.dval)))
            else
                _pushup_single!(b_tree.dval, b_surf.dval, topo.val)
            end
        end
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(pushup_condensed_tree!)},
        ::Type{RT},
        M_tree::Annotation,
        b_tree::Annotation,
        M_surf::Annotation,
        b_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    # Always populate mutated output buffers so downstream primal readers and ReverseWithPrimal see exact values.
    pushup_condensed_tree!(M_tree.val, b_tree.val, M_surf.val, b_surf.val, topo.val)
    return EnzymeRules.AugmentedReturn(nothing, nothing, nothing)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(pushup_condensed_tree!)},
        ::Type{RT},
        tape,
        M_tree::Annotation,
        b_tree::Annotation,
        M_surf::Annotation,
        b_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    if !(M_tree isa Const) && !(b_tree isa Const) && !(M_surf isa Const) &&
       !(b_surf isa Const)
        pushdown_condensed_tree!(
            M_surf.dval, b_surf.dval, M_tree.dval, b_tree.dval, topo.val
        )
    else
        _pushdown_single!(
            M_surf isa Const ? nothing : M_surf.dval,
            M_tree isa Const ? nothing : M_tree.dval, topo.val
        )
        _pushdown_single!(
            b_surf isa Const ? nothing : b_surf.dval,
            b_tree isa Const ? nothing : b_tree.dval, topo.val
        )
    end
    return (nothing, nothing, nothing, nothing, nothing)
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_pushup_single!)},
        ::Type{RT},
        d_tree::Annotation,
        d_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    # Always write primal `d_tree.val` so downstream stages reading the mutated buffer
    # see valid primal values even under `Forward` without `WithPrimal`.
    _pushup_single!(d_tree.val, d_surf.val, topo.val)
    if !(d_tree isa Const)
        if d_surf isa Const
            fill!(d_tree.dval, zero(eltype(d_tree.dval)))
        else
            _pushup_single!(d_tree.dval, d_surf.dval, topo.val)
        end
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_pushup_single!)},
        ::Type{RT},
        d_tree::Annotation,
        d_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    _pushup_single!(d_tree.val, d_surf.val, topo.val)
    return EnzymeRules.AugmentedReturn(nothing, nothing, nothing)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_pushup_single!)},
        ::Type{RT},
        tape,
        d_tree::Annotation,
        d_surf::Annotation,
        topo::Const{<:IDWarpTopology}
) where {RT}
    _pushdown_single!(
        d_surf isa Const ? nothing : d_surf.dval,
        d_tree isa Const ? nothing : d_tree.dval,
        topo.val
    )
    return (nothing, nothing, nothing)
end
