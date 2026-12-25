@inline function _load_col_sv(
        mat::AbstractMatrix{T}, col::Int, ::Val{Dim}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    return SVector{Dim, T}(ntuple(d -> @inbounds(mat[d, col]), Val(Dim)))
end

@inline function _store_col_sv!(
        mat::AbstractMatrix{T}, col::Int, v::SVector{Dim, T}
) where {Dim, T <: AbstractFloat}
    @inbounds for d in 1:Dim
        mat[d, col] = v[d]
    end
    return nothing
end

@inline function _eval_node_direct(
        x0::SVector{Dim, T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat, D2}
    x_surf0 = topo.x_surf0
    area0 = topo.area0
    n_surf = size(x_surf0, 2)
    L_def = topo.L_def
    a_exp = topo.a_exp
    b_exp = topo.b_exp
    alpha = topo.alpha
    weighted = topo.pushup_mode == :area_weighted
    sym = topo.symmetry
    n_grp = n_group_elements(sym)

    num_acc = zero(SVector{Dim, T})
    den_acc = zero(T)

    @inbounds for g in 1:n_grp
        xq = group_transform_query(sym, g, x0)
        num_g = zero(SVector{Dim, T})
        for s in 1:n_surf
            xs0 = _load_col_sv(x_surf0, s, Val(Dim))
            dx = xq - xs0
            d_sq = dot(dx, dx)
            if d_sq <= floatmin(T)
                disp = M_surf[s] * xs0 + b_surf[s] - xs0
                return x0 + group_rotate_numerator(sym, g, disp)
            end
            win = group_window_weight(sym, g, x0, xs0)
            win <= zero(T) && continue
            wt_area = weighted ? area0[s] : one(T)
            w = wt_area * win * idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp)
            disp = M_surf[s] * xq + b_surf[s] - xq
            num_g += w * disp
            den_acc += w
        end
        num_acc += group_rotate_numerator(sym, g, num_g)
    end

    return den_acc > zero(T) ? (x0 + num_acc / den_acc) : x0
end

@inline function _eval_node_tree(
        x0::SVector{Dim, T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat, D2}
    tree = topo.tree
    left = tree.left
    right = tree.right
    sidx = tree.start_idx
    eidx = tree.end_idx
    perm = tree.perm
    x_surf0 = topo.x_surf0
    area0 = topo.area0
    tree_area = topo.tree_area
    tree_count = topo.tree_count
    tree_centroid = topo.tree_centroid
    tree_rcut_sq = topo.tree_rcut_sq
    L_def = topo.L_def
    a_exp = topo.a_exp
    b_exp = topo.b_exp
    alpha = topo.alpha
    weighted = topo.pushup_mode == :area_weighted
    sym = topo.symmetry
    n_grp = n_group_elements(sym)

    stack = MVector{64, Int}(undef)
    num_acc = zero(SVector{Dim, T})
    den_acc = zero(T)

    @inbounds for g in 1:n_grp
        xq = group_transform_query(sym, g, x0)
        num_g = zero(SVector{Dim, T})
        sp = 1
        stack[1] = 1
        while sp > 0
            nid = stack[sp]
            sp -= 1
            c = tree_centroid[nid]
            dc = xq - c
            d_sq = dot(dc, dc)
            l = left[nid]
            if l == 0
                s_lo = sidx[nid]
                s_hi = eidx[nid]
                if d_sq <= floatmin(T) || d_sq < tree_rcut_sq[nid]
                    for idx in s_lo:s_hi
                        s = perm[idx]
                        xs0 = _load_col_sv(x_surf0, s, Val(Dim))
                        dx = xq - xs0
                        dp_sq = dot(dx, dx)
                        if dp_sq <= floatmin(T)
                            disp = M_surf[s] * xs0 + b_surf[s] - xs0
                            return x0 + group_rotate_numerator(sym, g, disp)
                        end
                        win = group_window_weight(sym, g, x0, xs0)
                        win <= zero(T) && continue
                        wt_area = weighted ? area0[s] : one(T)
                        w = wt_area * win *
                            idw_distance_weight(dp_sq, L_def, alpha, a_exp, b_exp)
                        disp = M_surf[s] * xq + b_surf[s] - xq
                        num_g += w * disp
                        den_acc += w
                    end
                else
                    win = group_window_weight(sym, g, x0, c)
                    win <= zero(T) && continue
                    wt_area = weighted ? tree_area[nid] : T(tree_count[nid])
                    w = wt_area * win *
                        idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp)
                    disp = M_tree[nid] * xq + b_tree[nid] - xq
                    num_g += w * disp
                    den_acc += w
                end
            else
                if d_sq <= floatmin(T) || d_sq < tree_rcut_sq[nid]
                    r = right[nid]
                    sp += 1
                    stack[sp] = r
                    sp += 1
                    stack[sp] = l
                else
                    win = group_window_weight(sym, g, x0, c)
                    win <= zero(T) && continue
                    wt_area = weighted ? tree_area[nid] : T(tree_count[nid])
                    w = wt_area * win *
                        idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp)
                    disp = M_tree[nid] * xq + b_tree[nid] - xq
                    num_g += w * disp
                    den_acc += w
                end
            end
        end
        num_acc += group_rotate_numerator(sym, g, num_g)
    end

    return den_acc > zero(T) ? (x0 + num_acc / den_acc) : x0
end

"""
    eval_idwarp_direct!(X_vol_out, X_vol0, X_surf, M_surf, b_surf, topo)

Exact `O(N_v * N_s)` inverse-distance weighted volume mesh deformation evaluator serving as
a reference oracle for [`eval_idwarp_tree!`](@ref).

Surface nodes mapped in `topo.vol_to_surf_idx` bypass interpolation and copy `X_surf`
directly. Zero heap allocations and natively Enzyme Forward/Reverse differentiable.
"""
function eval_idwarp_direct!(
        X_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T}
) where {Dim, T <: AbstractFloat, D2}
    n_vol = size(X_vol0, 2)
    v2s = topo.vol_to_surf_idx
    @inbounds for v in 1:n_vol
        s_idx = v2s[v]
        if s_idx > 0
            xs = _load_col_sv(X_surf, s_idx, Val(Dim))
            _store_col_sv!(X_vol_out, v, xs)
        else
            x0 = _load_col_sv(X_vol0, v, Val(Dim))
            x_new = _eval_node_direct(x0, M_surf, b_surf, topo)
            _store_col_sv!(X_vol_out, v, x_new)
        end
    end
    return nothing
end

function _eval_tree_range!(
        X_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T},
        v_start::Int,
        v_end::Int
) where {Dim, T <: AbstractFloat, D2}
    v2s = topo.vol_to_surf_idx
    @inbounds for v in v_start:v_end
        s_idx = v2s[v]
        if s_idx > 0
            xs = _load_col_sv(X_surf, s_idx, Val(Dim))
            _store_col_sv!(X_vol_out, v, xs)
        else
            x0 = _load_col_sv(X_vol0, v, Val(Dim))
            x_new = _eval_node_tree(x0, M_surf, b_surf, M_tree, b_tree, topo)
            _store_col_sv!(X_vol_out, v, x_new)
        end
    end
    return nothing
end

function _eval_idwarp_tree_kernel!(
        X_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T},
        threaded::Bool,
        n_chunks::Int
) where {Dim, T <: AbstractFloat, D2}
    n_vol = size(X_vol0, 2)
    n_vol == 0 && return nothing
    if threaded && Threads.nthreads() > 1 && n_vol >= 64
        nc = n_chunks > 0 ? min(n_chunks, n_vol) : min(Threads.nthreads(), n_vol)
        Threads.@threads :static for c in 1:nc
            v_lo = div((c - 1) * n_vol, nc) + 1
            v_hi = div(c * n_vol, nc)
            _eval_tree_range!(
                X_vol_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree,
                topo, v_lo, v_hi
            )
        end
    else
        _eval_tree_range!(
            X_vol_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree,
            topo, 1, n_vol
        )
    end
    return nothing
end

function _eval_tree_subset_range!(
        X_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T},
        node_indices::AbstractVector{Int},
        k_start::Int,
        k_end::Int
) where {Dim, T <: AbstractFloat, D2}
    v2s = topo.vol_to_surf_idx
    @inbounds for k in k_start:k_end
        v = node_indices[k]
        s_idx = v2s[v]
        if s_idx > 0
            xs = _load_col_sv(X_surf, s_idx, Val(Dim))
            _store_col_sv!(X_out, k, xs)
        else
            x0 = _load_col_sv(X_vol0, v, Val(Dim))
            x_new = _eval_node_tree(x0, M_surf, b_surf, M_tree, b_tree, topo)
            _store_col_sv!(X_out, k, x_new)
        end
    end
    return nothing
end

function _eval_idwarp_tree_subset_kernel!(
        X_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T},
        node_indices::AbstractVector{Int},
        threaded::Bool,
        n_chunks::Int
) where {Dim, T <: AbstractFloat, D2}
    n_sub = length(node_indices)
    n_sub == 0 && return nothing
    if threaded && Threads.nthreads() > 1 && n_sub >= 64
        nc = n_chunks > 0 ? min(n_chunks, n_sub) : min(Threads.nthreads(), n_sub)
        Threads.@threads :static for c in 1:nc
            k_lo = div((c - 1) * n_sub, nc) + 1
            k_hi = div(c * n_sub, nc)
            _eval_tree_subset_range!(
                X_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree,
                topo, node_indices, k_lo, k_hi
            )
        end
    else
        _eval_tree_subset_range!(
            X_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree,
            topo, node_indices, 1, n_sub
        )
    end
    return nothing
end

"""
    eval_idwarp_tree!(X_vol_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree, topo; threaded = true, n_chunks = topo.n_chunks)

Hierarchical condensed-tree inverse-distance weighted volume mesh deformation evaluator
using a fixed-size `MVector{64, Int}` traversal stack (Secco et al., 2021).

Produces bit-exact identical output between serial and static-chunked multithreaded
execution because every volume node is evaluated independently with zero shared mutable
buffers.
"""
function eval_idwarp_tree!(
        X_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T};
        threaded::Bool = true,
        n_chunks::Int = topo.n_chunks
) where {Dim, T <: AbstractFloat, D2}
    n_chunks >= 0 || throw(ArgumentError("`n_chunks` must be >= 0, got $n_chunks."))
    return _eval_idwarp_tree_kernel!(
        X_vol_out, X_vol0, X_surf, M_surf, b_surf, M_tree, b_tree,
        topo, threaded, n_chunks
    )
end

"""
    deform_volume_idwarp!(X_vol_out, X_vol0, X_surf, topo, conn, extractor, state; method = :tree, threaded = true)

Convenience pipeline running local surface transform extraction followed by condensed-tree
(`:tree`) or exact direct-sum (`:direct`) inverse-distance volume deformation.
"""
function deform_volume_idwarp!(
        X_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        X_surf::AbstractMatrix{T},
        topo::IDWarpTopology{Dim, T},
        conn::RotationConnectivity{T},
        extractor::AbstractRotationExtractor,
        state::IDWarpActiveState{Dim, T, D2};
        method::Symbol = :tree,
        threaded::Bool = true
) where {Dim, T <: AbstractFloat, D2}
    extract_surface_transforms!(
        state.M_surf, state.b_surf, X_surf, topo.x_surf0, conn, extractor
    )
    if method == :tree
        pushup_condensed_tree!(state.M_tree, state.b_tree, state.M_surf, state.b_surf, topo)
        eval_idwarp_tree!(
            X_vol_out, X_vol0, X_surf, state.M_surf, state.b_surf,
            state.M_tree, state.b_tree, topo; threaded = threaded
        )
    elseif method == :direct
        eval_idwarp_direct!(
            X_vol_out, X_vol0, X_surf, state.M_surf, state.b_surf, topo
        )
    else
        throw(ArgumentError("`method` must be `:tree` or `:direct`, got `:$method`."))
    end
    return nothing
end
