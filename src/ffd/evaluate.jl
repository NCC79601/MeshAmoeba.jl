"""
    apply_face_clamping_flat!(ΔP_flat, n_cp, clamped_faces)

Zero out `cmin` lower layers and `cmax` upper layers of control-point displacements along
each parametric axis in a flattened `Dim x n_cp_total` matrix. Zero-allocation and AD-safe.
"""
function apply_face_clamping_flat!(
        dP::AbstractMatrix{T},
        n_cp::NTuple{2, Int},
        clamped_faces::NTuple{2, Tuple{Int, Int}}
) where {T <: AbstractFloat}
    nu, nv = n_cp
    u0, u1 = clamped_faces[1]
    v0, v1 = clamped_faces[2]
    @inbounds for j in 1:nv, i in 1:nu

        if i <= u0 || i > nu - u1 || j <= v0 || j > nv - v1
            idx = i + nu * (j - 1)
            dP[1, idx] = zero(T)
            dP[2, idx] = zero(T)
        end
    end
    return nothing
end

function apply_face_clamping_flat!(
        dP::AbstractMatrix{T},
        n_cp::NTuple{3, Int},
        clamped_faces::NTuple{3, Tuple{Int, Int}}
) where {T <: AbstractFloat}
    nu, nv, nw = n_cp
    u0, u1 = clamped_faces[1]
    v0, v1 = clamped_faces[2]
    w0, w1 = clamped_faces[3]
    @inbounds for k in 1:nw, j in 1:nv, i in 1:nu
        if i <= u0 || i > nu - u1 || j <= v0 || j > nv - v1 || k <= w0 || k > nw - w1
            idx = i + nu * ((j - 1) + nv * (k - 1))
            dP[1, idx] = zero(T)
            dP[2, idx] = zero(T)
            dP[3, idx] = zero(T)
        end
    end
    return nothing
end

"""
    apply_face_clamping!(ΔP::AbstractArray{T}, clamped_faces::NTuple{Dim, Tuple{Int, Int}})

Zero out fixed control-point face layers directly on a shaped `(Dim, n_1, ..., n_Dim)`
control-point displacement array.
"""
function apply_face_clamping!(
        dP::AbstractArray{T},
        clamped_faces::NTuple{Dim, Tuple{Int, Int}}
) where {Dim, T <: AbstractFloat}
    n_cp = ntuple(d -> size(dP, d + 1), Val(Dim))
    return apply_face_clamping_flat!(reshape(dP, Dim, prod(n_cp)), n_cp, clamped_faces)
end

"""
    eval_ffd_displacement!(dX, dP_flat, emb::FFDBlockEmbedding{Dim, T})

Accumulate sparse FFD displacements `∑_k W[k, j] * dP_flat[:, k]` into
`dX[:, emb.point_indices[j]]`. Zero heap allocations and Enzyme Forward/Reverse safe.
"""
function eval_ffd_displacement!(
        dX::AbstractMatrix{T},
        dP_flat::AbstractMatrix{T},
        emb::FFDBlockEmbedding{Dim, T}
) where {Dim, T <: AbstractFloat}
    W = emb.weights
    colptr = W.colptr
    rowval = W.rowval
    nzval = W.nzval
    pidx_vec = emb.point_indices
    n_pts = length(pidx_vec)

    @inbounds for j in 1:n_pts
        pidx = pidx_vec[j]
        c_start = colptr[j]
        c_end = colptr[j + 1] - 1
        for d in 1:Dim
            acc = zero(T)
            for nz in c_start:c_end
                acc += nzval[nz] * dP_flat[d, rowval[nz]]
            end
            dX[d, pidx] += acc
        end
    end
    return nothing
end

"""
    eval_ffd_points!(X_out, P_flat, emb::FFDBlockEmbedding{Dim, T})

Overwrite `X_out[:, emb.point_indices[j]]` with `∑_k W[k, j] * P_flat[:, k]`. Zero heap
allocations and Enzyme Forward/Reverse safe.
"""
function eval_ffd_points!(
        X_out::AbstractMatrix{T},
        P_flat::AbstractMatrix{T},
        emb::FFDBlockEmbedding{Dim, T}
) where {Dim, T <: AbstractFloat}
    W = emb.weights
    colptr = W.colptr
    rowval = W.rowval
    nzval = W.nzval
    pidx_vec = emb.point_indices
    n_pts = length(pidx_vec)

    @inbounds for j in 1:n_pts
        pidx = pidx_vec[j]
        c_start = colptr[j]
        c_end = colptr[j + 1] - 1
        for d in 1:Dim
            acc = zero(T)
            for nz in c_start:c_end
                acc += nzval[nz] * P_flat[d, rowval[nz]]
            end
            X_out[d, pidx] = acc
        end
    end
    return nothing
end

@inline function _eval_sparse_col(
        W::SparseMatrixCSC{T, Int},
        col::Int,
        data::AbstractMatrix{T},
        ::Val{Dim}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    colptr = W.colptr
    rowval = W.rowval
    nzval = W.nzval
    @inbounds begin
        c_start = colptr[col]
        c_end = colptr[col + 1] - 1
        if Dim == 2
            s1 = zero(T)
            s2 = zero(T)
            for nz in c_start:c_end
                w = nzval[nz]
                r = rowval[nz]
                s1 += w * data[1, r]
                s2 += w * data[2, r]
            end
            return SVector{2, T}(s1, s2)
        else
            s1 = zero(T)
            s2 = zero(T)
            s3 = zero(T)
            for nz in c_start:c_end
                w = nzval[nz]
                r = rowval[nz]
                s1 += w * data[1, r]
                s2 += w * data[2, r]
                s3 += w * data[3, r]
            end
            return SVector{3, T}(s1, s2, s3)
        end
    end
end

@inline function _eval_flat_ffd(
        P_flat::AbstractMatrix{T},
        n_cp::NTuple{2, Int},
        degs::NTuple{2, Int},
        knots::NTuple{2, Vector{T}},
        xi::SVector{2, T}
)::SVector{2, T} where {T <: AbstractFloat}
    nu, nv = n_cp
    pu, pv = degs
    ku, kv = knots
    u, v = xi[1], xi[2]
    su = find_span(nu, pu, u, ku)
    sv = find_span(nv, pv, v, kv)
    Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    basis_funs!(Nu, su, u, pu, ku)
    basis_funs!(Nv, sv, v, pv, kv)
    bu, bv = su - pu, sv - pv
    s1 = zero(T)
    s2 = zero(T)
    @inbounds for j in 0:pv
        wj = Nv[j + 1]
        row_off = nu * (bv + j - 1)
        for i in 0:pu
            w = Nu[i + 1] * wj
            idx = row_off + (bu + i)
            s1 += w * P_flat[1, idx]
            s2 += w * P_flat[2, idx]
        end
    end
    return SVector{2, T}(s1, s2)
end

@inline function _eval_flat_ffd(
        P_flat::AbstractMatrix{T},
        n_cp::NTuple{3, Int},
        degs::NTuple{3, Int},
        knots::NTuple{3, Vector{T}},
        xi::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    nu, nv, nw = n_cp
    pu, pv, pw = degs
    ku, kv, kw = knots
    u, v, w = xi[1], xi[2], xi[3]
    su = find_span(nu, pu, u, ku)
    sv = find_span(nv, pv, v, kv)
    sw = find_span(nw, pw, w, kw)
    Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nw = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    basis_funs!(Nu, su, u, pu, ku)
    basis_funs!(Nv, sv, v, pv, kv)
    basis_funs!(Nw, sw, w, pw, kw)
    bu, bv, bw = su - pu, sv - pv, sw - pw
    s1 = zero(T)
    s2 = zero(T)
    s3 = zero(T)
    @inbounds for k in 0:pw
        wk = Nw[k + 1]
        k_off = nv * (bw + k - 1)
        for j in 0:pv
            wjk = Nv[j + 1] * wk
            row_off = nu * (k_off + bv + j - 1)
            for i in 0:pu
                wt = Nu[i + 1] * wjk
                idx = row_off + (bu + i)
                s1 += wt * P_flat[1, idx]
                s2 += wt * P_flat[2, idx]
                s3 += wt * P_flat[3, idx]
            end
        end
    end
    return SVector{3, T}(s1, s2, s3)
end

@inline function _load_param_col(
        params::Matrix{T}, col::Int, ::Val{Dim}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    return SVector{Dim, T}(ntuple(d -> @inbounds(params[d, col]), Val(Dim)))
end

"""
    deform_nested_ffd!(X_out, X_0, tree, point_embeddings, parent_embeddings, dP_blocks, ws)
    deform_nested_ffd!(X_out, X_0, tree, point_embeddings, dP_blocks, ws)

Evaluate a [`NestedFFDTree`](@ref) from baseline coordinates `X_0` and per-block
control-point displacements `dP_blocks` into `X_out` using preallocated scratch `ws`.

In the 7-argument form, `parent_embeddings[nid]` supplies the embedding of block `nid`'s
surface points directly inside its parent block `tree.nodes[nid].parent_idx`:

  - `:root`: accumulates `eval(dP_clamped[nid], point_embeddings[nid])`.
  - `:param_space`: evaluates exact functional composition
    `S_parent(u_0 + du; P_p0 + dP_total[parent]) - S_parent(u_0; P_p0)` with
    `du = ∑_k W_child[k, j] * dP_clamped[nid][:, k]`, avoiding Schoenberg resampling tears
    across clamped child-parent boundaries under nonlinear parent deformations.
  - `:physical_additive`: accumulates both `eval(dP_clamped[nid], point_embeddings[nid])`
    and the parent's displacement `eval(dP_total[parent], parent_embeddings[nid])`.

The 6-argument form is provided for `:root`-only trees and throws `ArgumentError` if any
non-`:root` node has embedded points without `parent_embeddings`. Both forms are
zero-allocation, preserve bit-exact zero-deformation identity, and support Enzyme
Forward/Reverse automatic differentiation.
"""
function deform_nested_ffd!(
        X_out::Matrix{T},
        X_0::Matrix{T},
        tree::NestedFFDTree{Dim, T},
        point_embeddings::AbstractVector{<:Union{Nothing, FFDBlockEmbedding{Dim, T}}},
        parent_embeddings::AbstractVector{<:Union{Nothing, FFDBlockEmbedding{Dim, T}}},
        dP_blocks::AbstractVector{Matrix{T}},
        ws::FFDWorkspace{T}
) where {Dim, T <: AbstractFloat}
    @inbounds for j in axes(X_0, 2), d in 1:Dim

        X_out[d, j] = X_0[d, j]
    end

    @inbounds for nid in tree.eval_order
        node = tree.nodes[nid]
        dP_src = dP_blocks[nid]
        dP_cl = ws.clamped_deltas[nid]
        dP_tot = ws.total_deltas[nid]
        cp_def = ws.parent_cps[nid]
        cp_base = node.base_cp_flat

        for j in axes(dP_src, 2), d in 1:Dim

            dP_cl[d, j] = dP_src[d, j]
        end
        apply_face_clamping_flat!(dP_cl, node.n_cp, node.clamped_faces)

        for j in axes(dP_tot, 2), d in 1:Dim

            val = dP_cl[d, j]
            dP_tot[d, j] = val
            cp_def[d, j] = cp_base[d, j] + val
        end

        emb = point_embeddings[nid]
        emb === nothing && continue

        pid = node.parent_idx
        if pid == 0
            eval_ffd_displacement!(X_out, dP_tot, emb)
        elseif node.nesting_mode == :param_space
            parent_emb = parent_embeddings[nid]
            parent_emb === nothing && throw(
                ArgumentError(
                "`:param_space` block `$(node.block.name)` requires `parent_embeddings[$nid]` for exact composition."
            )
            )
            pnode = tree.nodes[pid]
            pcp_def = ws.parent_cps[pid]
            pcp_base = pnode.base_cp_flat
            p_ncp = pnode.n_cp
            p_degs = pnode.degrees
            p_knots = pnode.knots
            pidx_vec = emb.point_indices
            W_c = emb.weights
            p_params = parent_emb.params
            n_pts = length(pidx_vec)
            for j in 1:n_pts
                pidx = pidx_vec[j]
                du = _eval_sparse_col(W_c, j, dP_cl, Val(Dim))
                u0 = _load_param_col(p_params, j, Val(Dim))
                u_new = u0 + du
                p_new = _eval_flat_ffd(pcp_def, p_ncp, p_degs, p_knots, u_new)
                p_ref = _eval_flat_ffd(pcp_base, p_ncp, p_degs, p_knots, u0)
                for d in 1:Dim
                    X_out[d, pidx] += p_new[d] - p_ref[d]
                end
            end
        else
            # :physical_additive child: add child displacement and direct parent displacement.
            parent_emb = parent_embeddings[nid]
            if parent_emb !== nothing
                eval_ffd_displacement!(X_out, ws.total_deltas[pid], parent_emb)
            end
            eval_ffd_displacement!(X_out, dP_cl, emb)
        end
    end
    return nothing
end

@noinline function _throw_param_domain_error(
        block_name::String, pidx::Int, axis::Int, val::T
) where {T <: AbstractFloat}
    throw(
        DomainError(
        val,
        "`:param_space` composition for block `$block_name` left parent parameter domain [0, 1] at point $pidx (axis $axis)."
    )
    )
end

function deform_nested_ffd!(
        X_out::Matrix{T},
        X_0::Matrix{T},
        tree::NestedFFDTree{Dim, T},
        point_embeddings::AbstractVector{<:Union{Nothing, FFDBlockEmbedding{Dim, T}}},
        parent_embeddings::AbstractVector{<:Union{Nothing, FFDBlockEmbedding{Dim, T}}},
        ancestor_embeddings::AbstractVector{<:AbstractVector{Tuple{
            Int, FFDBlockEmbedding{Dim, T}}}},
        dP_blocks::AbstractVector{Matrix{T}},
        ws::FFDWorkspace{T}
) where {Dim, T <: AbstractFloat}
    @inbounds for j in axes(X_0, 2), d in 1:Dim

        X_out[d, j] = X_0[d, j]
    end

    tol_u = T(1.0e-6)
    @inbounds for nid in tree.eval_order
        node = tree.nodes[nid]
        dP_src = dP_blocks[nid]
        dP_cl = ws.clamped_deltas[nid]
        dP_tot = ws.total_deltas[nid]
        cp_def = ws.parent_cps[nid]
        cp_base = node.base_cp_flat

        for j in axes(dP_src, 2), d in 1:Dim

            dP_cl[d, j] = dP_src[d, j]
        end
        apply_face_clamping_flat!(dP_cl, node.n_cp, node.clamped_faces)

        for j in axes(dP_tot, 2), d in 1:Dim

            val = dP_cl[d, j]
            dP_tot[d, j] = val
            cp_def[d, j] = cp_base[d, j] + val
        end

        emb = point_embeddings[nid]
        emb === nothing && continue

        pid = node.parent_idx
        if pid == 0
            eval_ffd_displacement!(X_out, dP_tot, emb)
        elseif node.nesting_mode == :param_space
            parent_emb = parent_embeddings[nid]
            parent_emb === nothing && throw(
                ArgumentError(
                "`:param_space` block `$(node.block.name)` requires `parent_embeddings[$nid]` for exact composition."
            )
            )
            pnode = tree.nodes[pid]
            pcp_def = ws.parent_cps[pid]
            pcp_base = pnode.base_cp_flat
            p_ncp = pnode.n_cp
            p_degs = pnode.degrees
            p_knots = pnode.knots
            pidx_vec = emb.point_indices
            W_c = emb.weights
            p_params = parent_emb.params
            n_pts = length(pidx_vec)
            for j in 1:n_pts
                pidx = pidx_vec[j]
                du = _eval_sparse_col(W_c, j, dP_cl, Val(Dim))
                u0 = _load_param_col(p_params, j, Val(Dim))
                u_new = u0 + du
                for d in 1:Dim
                    if u_new[d] < -tol_u || u_new[d] > one(T) + tol_u
                        _throw_param_domain_error(node.block.name, pidx, d, u_new[d])
                    end
                end
                p_new = _eval_flat_ffd(pcp_def, p_ncp, p_degs, p_knots, u_new)
                p_ref = _eval_flat_ffd(pcp_base, p_ncp, p_degs, p_knots, u0)
                for d in 1:Dim
                    X_out[d, pidx] += p_new[d] - p_ref[d]
                end
            end
        else
            # :physical_additive: accumulate all ancestor displacements plus local child delta.
            anc_list = ancestor_embeddings[nid]
            for k in eachindex(anc_list)
                anc_id, anc_emb = anc_list[k]
                eval_ffd_displacement!(X_out, ws.total_deltas[anc_id], anc_emb)
            end
            eval_ffd_displacement!(X_out, dP_cl, emb)
        end
    end
    return nothing
end

function deform_nested_ffd!(
        X_out::Matrix{T},
        X_0::Matrix{T},
        tree::NestedFFDTree{Dim, T},
        point_embeddings::AbstractVector{<:Union{Nothing, FFDBlockEmbedding{Dim, T}}},
        dP_blocks::AbstractVector{Matrix{T}},
        ws::FFDWorkspace{T}
) where {Dim, T <: AbstractFloat}
    for nid in tree.eval_order
        node = tree.nodes[nid]
        if node.parent_idx > 0 && point_embeddings[nid] !== nothing
            throw(
                ArgumentError(
                "Block `$(node.block.name)` (mode `:$(node.nesting_mode)`) has a parent and embedded points; pass `parent_embeddings` using the 7-argument `deform_nested_ffd!` method."
            )
            )
        end
    end

    @inbounds for j in axes(X_0, 2), d in 1:Dim

        X_out[d, j] = X_0[d, j]
    end

    @inbounds for nid in tree.eval_order
        node = tree.nodes[nid]
        dP_src = dP_blocks[nid]
        dP_cl = ws.clamped_deltas[nid]
        dP_tot = ws.total_deltas[nid]

        for j in axes(dP_src, 2), d in 1:Dim

            dP_cl[d, j] = dP_src[d, j]
        end
        apply_face_clamping_flat!(dP_cl, node.n_cp, node.clamped_faces)

        for j in axes(dP_tot, 2), d in 1:Dim

            dP_tot[d, j] = dP_cl[d, j]
        end

        emb = point_embeddings[nid]
        if emb !== nothing
            eval_ffd_displacement!(X_out, dP_tot, emb)
        end
    end
    return nothing
end
