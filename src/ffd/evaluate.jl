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

@inline function _eval_flat_ffd_jacobian(
        P_flat::AbstractMatrix{T},
        n_cp::NTuple{2, Int},
        degs::NTuple{2, Int},
        knots::NTuple{2, Vector{T}},
        xi::SVector{2, T}
)::SMatrix{2, 2, T, 4} where {T <: AbstractFloat}
    nu, nv = n_cp
    pu, pv = degs
    ku, kv = knots
    u, v = xi[1], xi[2]
    su = find_span(nu, pu, u, ku)
    sv = find_span(nv, pv, v, kv)
    bu_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    bv_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(bu_d, su, u, pu, 1, ku)
    ders_basis_funs!(bv_d, sv, v, pv, 1, kv)
    bu, bv = su - pu, sv - pv
    du1 = zero(T)
    du2 = zero(T)
    dv1 = zero(T)
    dv2 = zero(T)
    @inbounds for j in 0:pv
        nv0 = bv_d[1, j + 1]
        nv1 = bv_d[2, j + 1]
        row_off = nu * (bv + j - 1)
        for i in 0:pu
            idx = row_off + (bu + i)
            c1 = P_flat[1, idx]
            c2 = P_flat[2, idx]
            nu0 = bu_d[1, i + 1]
            nu1 = bu_d[2, i + 1]
            w_u = nu1 * nv0
            w_v = nu0 * nv1
            du1 += w_u * c1
            du2 += w_u * c2
            dv1 += w_v * c1
            dv2 += w_v * c2
        end
    end
    return SMatrix{2, 2, T, 4}(du1, du2, dv1, dv2)
end

@inline function _eval_flat_ffd_jacobian(
        P_flat::AbstractMatrix{T},
        n_cp::NTuple{3, Int},
        degs::NTuple{3, Int},
        knots::NTuple{3, Vector{T}},
        xi::SVector{3, T}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    nu, nv, nw = n_cp
    pu, pv, pw = degs
    ku, kv, kw = knots
    u, v, w = xi[1], xi[2], xi[3]
    su = find_span(nu, pu, u, ku)
    sv = find_span(nv, pv, v, kv)
    sw = find_span(nw, pw, w, kw)
    bu_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    bv_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    bw_d = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(bu_d, su, u, pu, 1, ku)
    ders_basis_funs!(bv_d, sv, v, pv, 1, kv)
    ders_basis_funs!(bw_d, sw, w, pw, 1, kw)
    bu, bv, bw = su - pu, sv - pv, sw - pw
    du = zero(SVector{3, T})
    dv = zero(SVector{3, T})
    dw = zero(SVector{3, T})
    @inbounds for k in 0:pw
        nw0 = bw_d[1, k + 1]
        nw1 = bw_d[2, k + 1]
        k_off = nv * (bw + k - 1)
        v0 = zero(SVector{3, T})
        vu = zero(SVector{3, T})
        vv = zero(SVector{3, T})
        for j in 0:pv
            nv0 = bv_d[1, j + 1]
            nv1 = bv_d[2, j + 1]
            row_off = nu * (k_off + bv + j - 1)
            u0 = zero(SVector{3, T})
            u1 = zero(SVector{3, T})
            for i in 0:pu
                idx = row_off + (bu + i)
                cp = SVector{3, T}(P_flat[1, idx], P_flat[2, idx], P_flat[3, idx])
                u0 += bu_d[1, i + 1] * cp
                u1 += bu_d[2, i + 1] * cp
            end
            v0 += nv0 * u0
            vu += nv0 * u1
            vv += nv1 * u0
        end
        du += nw0 * vu
        dv += nw0 * vv
        dw += nw1 * v0
    end
    return SMatrix{3, 3, T, 9}(
        du[1], du[2], du[3],
        dv[1], dv[2], dv[3],
        dw[1], dw[2], dw[3]
    )
end

@inline function _load_param_col(
        params::Matrix{T}, col::Int, ::Val{Dim}
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    return SVector{Dim, T}(ntuple(d -> @inbounds(params[d, col]), Val(Dim)))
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

@noinline function _throw_param_inversion_error(
        block_name::String, pidx::Int, res::T
) where {T <: AbstractFloat}
    throw(
        DomainError(
        res,
        "`:param_space` baseline parent inversion failed to converge for block `$block_name` at point $pidx (residual = $res)."
    )
    )
end

@inline function _clamp_unit_sv(u::SVector{2, T})::SVector{2, T} where {T <: AbstractFloat}
    return SVector{2, T}(clamp(u[1], zero(T), one(T)), clamp(u[2], zero(T), one(T)))
end

@inline function _clamp_unit_sv(u::SVector{3, T})::SVector{3, T} where {T <: AbstractFloat}
    return SVector{3, T}(
        clamp(u[1], zero(T), one(T)),
        clamp(u[2], zero(T), one(T)),
        clamp(u[3], zero(T), one(T))
    )
end

"""
    _invert_parent_baseline(P_base, n_cp, degs, knots, X_ref, u0, tol_u, block_name, pidx)

Invert the baseline parent B-spline map `F_{p0}(u) = X_ref` via zero-allocation damped
Newton iteration seeded at `u0` (converges in 0 iterations when `X_ref == F_{p0}(u0)`).
Equipped with exact Implicit Function Theorem `EnzymeRules` for Forward and Reverse AD
with respect to `X_ref` while holding the baseline parent geometry `Const`.
"""
function _invert_parent_baseline(
        P_base::AbstractMatrix{T},
        n_cp::NTuple{Dim, Int},
        degs::NTuple{Dim, Int},
        knots::NTuple{Dim, Vector{T}},
        X_ref::SVector{Dim, T},
        u0::SVector{Dim, T},
        tol_u::T,
        block_name::String,
        pidx::Int
)::SVector{Dim, T} where {Dim, T <: AbstractFloat}
    u = u0
    x_scale = max(one(T), norm(X_ref))
    tol_r = T(1.0e-12) * x_scale
    conv_tol = T(1.0e-7) * x_scale
    res_norm = zero(T)
    for _ in 1:20
        u_cl = _clamp_unit_sv(u)
        p = _eval_flat_ffd(P_base, n_cp, degs, knots, u_cl)
        r = p - X_ref
        res_norm = norm(r)
        if res_norm <= tol_r
            u = u_cl
            break
        end
        J = _eval_flat_ffd_jacobian(P_base, n_cp, degs, knots, u_cl)
        step = J \ r
        step_n = norm(step)
        # Mild damping prevents overshooting past [0, 1] on curved parent lattices.
        scale = step_n > T(0.5) ? (T(0.5) / step_n) : one(T)
        u_next = u_cl - scale * step
        u_next_cl = _clamp_unit_sv(u_next)
        p_chk = _eval_flat_ffd(P_base, n_cp, degs, knots, u_next_cl)
        res_norm = norm(p_chk - X_ref)
        if res_norm <= tol_r
            u = u_next_cl
            break
        end
        u = u_next
    end
    @inbounds for d in 1:Dim
        if u[d] < -tol_u || u[d] > one(T) + tol_u
            _throw_param_domain_error(block_name, pidx, d, u[d])
        end
    end
    res_norm <= conv_tol || _throw_param_inversion_error(block_name, pidx, res_norm)
    return _clamp_unit_sv(u)
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_invert_parent_baseline)},
        ::Type{RT},
        P_base::Const{<:AbstractMatrix{T}},
        n_cp::Const{NTuple{Dim, Int}},
        degs::Const{NTuple{Dim, Int}},
        knots::Const{NTuple{Dim, Vector{T}}},
        X_ref::Annotation{SVector{Dim, T}},
        u0::Const{SVector{Dim, T}},
        tol_u::Const{T},
        block_name::Const{String},
        pidx::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    u_new = _invert_parent_baseline(
        P_base.val, n_cp.val, degs.val, knots.val,
        X_ref.val, u0.val, tol_u.val, block_name.val, pidx.val
    )
    if !EnzymeRules.needs_shadow(config)
        return EnzymeRules.needs_primal(config) ? u_new : nothing
    end
    du_new = if X_ref isa Const
        zero(SVector{Dim, T})
    else
        J = _eval_flat_ffd_jacobian(P_base.val, n_cp.val, degs.val, knots.val, u_new)
        J \ X_ref.dval
    end
    return EnzymeRules.needs_primal(config) ? Duplicated(u_new, du_new) : du_new
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_invert_parent_baseline)},
        ::Type{RT},
        P_base::Const{<:AbstractMatrix{T}},
        n_cp::Const{NTuple{Dim, Int}},
        degs::Const{NTuple{Dim, Int}},
        knots::Const{NTuple{Dim, Vector{T}}},
        X_ref::Annotation{SVector{Dim, T}},
        u0::Const{SVector{Dim, T}},
        tol_u::Const{T},
        block_name::Const{String},
        pidx::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    u_new = _invert_parent_baseline(
        P_base.val, n_cp.val, degs.val, knots.val,
        X_ref.val, u0.val, tol_u.val, block_name.val, pidx.val
    )
    primal = EnzymeRules.needs_primal(config) ? u_new : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, u_new)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_invert_parent_baseline)},
        dret::Active{SVector{Dim, T}},
        u_new::SVector{Dim, T},
        P_base::Const{<:AbstractMatrix{T}},
        n_cp::Const{NTuple{Dim, Int}},
        degs::Const{NTuple{Dim, Int}},
        knots::Const{NTuple{Dim, Vector{T}}},
        X_ref::Annotation{SVector{Dim, T}},
        u0::Const{SVector{Dim, T}},
        tol_u::Const{T},
        block_name::Const{String},
        pidx::Const{Int}
) where {Dim, T <: AbstractFloat}
    dX_ref = if X_ref isa Active
        J = _eval_flat_ffd_jacobian(P_base.val, n_cp.val, degs.val, knots.val, u_new)
        transpose(J) \ dret.val
    else
        nothing
    end
    return (
        nothing, nothing, nothing, nothing, dX_ref, nothing, nothing, nothing, nothing
    )
end

@inline function _eval_param_space_child!(
        X_out::Matrix{T},
        pnode::NestedFFDNode{Dim, T},
        dP_parent_tot::Matrix{T},
        emb::FFDBlockEmbedding{Dim, T},
        parent_emb::FFDBlockEmbedding{Dim, T},
        dP_child_cl::Matrix{T},
        block_name::String,
        tol_u::T
) where {Dim, T <: AbstractFloat}
    pcp_base = pnode.base_cp_flat
    p_ncp = pnode.n_cp
    p_degs = pnode.degrees
    p_knots = pnode.knots
    pidx_vec = emb.point_indices
    W_c = emb.weights
    p_params = parent_emb.params
    n_pts = length(pidx_vec)
    @inbounds for j in 1:n_pts
        pidx = pidx_vec[j]
        dX_c = _eval_sparse_col(W_c, j, dP_child_cl, Val(Dim))
        u0 = _load_param_col(p_params, j, Val(Dim))
        p_ref0 = _eval_flat_ffd(pcp_base, p_ncp, p_degs, p_knots, u0)
        X_ref = p_ref0 + dX_c
        # Always invoke _invert_parent_baseline (0 Newton iters when dX_c == 0) so
        # Enzyme preserves the cross-derivative at (dP_parent != 0, dP_child == 0).
        u_new = _invert_parent_baseline(
            pcp_base, p_ncp, p_degs, p_knots, X_ref, u0, tol_u, block_name, pidx
        )
        dX_p = _eval_flat_ffd(dP_parent_tot, p_ncp, p_degs, p_knots, u_new)
        for d in 1:Dim
            X_out[d, pidx] += dX_c[d] + dX_p[d]
        end
    end
    return nothing
end

@inline function _eval_rigid_translate_child!(
        X_out::Matrix{T},
        dP_parent_tot::Matrix{T},
        anchor_emb::FFDBlockEmbedding{Dim, T},
        emb::FFDBlockEmbedding{Dim, T},
        dP_child_cl::Matrix{T}
) where {Dim, T <: AbstractFloat}
    t_p = _eval_sparse_col(anchor_emb.weights, 1, dP_parent_tot, Val(Dim))
    pidx_vec = emb.point_indices
    @inbounds for j in eachindex(pidx_vec)
        pidx = pidx_vec[j]
        for d in 1:Dim
            X_out[d, pidx] += t_p[d]
        end
    end
    eval_ffd_displacement!(X_out, dP_child_cl, emb)
    return nothing
end

"""
    deform_nested_ffd!(X_out, X_0, tree, point_embeddings, parent_embeddings, dP_blocks, ws)
    deform_nested_ffd!(X_out, X_0, tree, point_embeddings, dP_blocks, ws)

Evaluate a [`NestedFFDTree`](@ref) from baseline coordinates `X_0` and per-block
control-point displacements `dP_blocks` into `X_out` using preallocated scratch `ws`.

In the 7-argument and 8-argument forms, `parent_embeddings[nid]` supplies the embedding
of block `nid`'s surface points directly inside its parent block `tree.nodes[nid].parent_idx`:

  - `:root`: accumulates `eval(dP_clamped[nid], point_embeddings[nid])`.
  - `:param_space`: evaluates exact physical-space diffeomorphism composition
    `X_out = X_0 + dX_c + ΔF_parent(F_{parent,0}^{-1}(F_{parent,0}(u_0) + dX_c); dP_parent_cl)`
    with `dX_c = ∑_k W_child[k, j] * dP_clamped[nid][:, k]` in physical length units,
    preserving exact identity at `dP_parent = 0` (including non-Greville/curved parents)
    and exact `C0`/`C1` continuity across clamped child-parent boundaries under nonlinear
    parent deformations.
  - `:physical_additive`: accumulates `eval(dP_clamped[nid], point_embeddings[nid])`
    plus all ancestor displacements.
  - `:rigid_translate`: adds the uniform parent translation evaluated at the child's
    parametric center (`node.child_in_parent`) plus `eval(dP_clamped[nid], point_embeddings[nid])`.

The 6-argument form is provided for `:root` and `:rigid_translate`-only trees and throws
`ArgumentError` if any `:param_space` or `:physical_additive` child node has embedded points
without `parent_embeddings`. All forms are zero-allocation, preserve bit-exact
zero-deformation identity, and support Enzyme Forward/Reverse automatic differentiation.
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
            _eval_param_space_child!(
                X_out, tree.nodes[pid], ws.total_deltas[pid],
                emb, parent_emb, dP_cl, node.block.name, tol_u
            )
        elseif node.nesting_mode == :rigid_translate
            anchor_emb = node.child_in_parent
            anchor_emb === nothing && throw(
                ArgumentError(
                "`:rigid_translate` block `$(node.block.name)` is missing its parent center embedding `child_in_parent`."
            )
            )
            _eval_rigid_translate_child!(
                X_out, ws.total_deltas[pid], anchor_emb, emb, dP_cl
            )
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
            _eval_param_space_child!(
                X_out, tree.nodes[pid], ws.total_deltas[pid],
                emb, parent_emb, dP_cl, node.block.name, tol_u
            )
        elseif node.nesting_mode == :rigid_translate
            anchor_emb = node.child_in_parent
            anchor_emb === nothing && throw(
                ArgumentError(
                "`:rigid_translate` block `$(node.block.name)` is missing its parent center embedding `child_in_parent`."
            )
            )
            _eval_rigid_translate_child!(
                X_out, ws.total_deltas[pid], anchor_emb, emb, dP_cl
            )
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
        if node.parent_idx > 0 && node.nesting_mode !== :rigid_translate &&
           point_embeddings[nid] !== nothing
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
        emb === nothing && continue
        pid = node.parent_idx
        if pid > 0 && node.nesting_mode == :rigid_translate
            anchor_emb = node.child_in_parent
            anchor_emb === nothing && throw(
                ArgumentError(
                "`:rigid_translate` block `$(node.block.name)` is missing its parent center embedding `child_in_parent`."
            )
            )
            _eval_rigid_translate_child!(
                X_out, ws.total_deltas[pid], anchor_emb, emb, dP_cl
            )
        else
            eval_ffd_displacement!(X_out, dP_tot, emb)
        end
    end
    return nothing
end
