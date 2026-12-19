@inline function _eval_ffd_val_and_jac(
        ffd::BSplineFFD{2, T}, xi::SVector{2, T}
)::Tuple{SVector{2, T}, SMatrix{2, 2, T, 4}} where {T <: AbstractFloat}
    p, dp_du, dp_dv = eval_bspline_surface_jacobian(
        ffd.control_points, xi[1], xi[2],
        ffd.degrees[1], ffd.degrees[2], ffd.knots[1], ffd.knots[2], Val(2)
    )
    J = @inbounds SMatrix{2, 2, T, 4}(dp_du[1], dp_du[2], dp_dv[1], dp_dv[2])
    return p, J
end

@inline function _eval_ffd_val_and_jac(
        ffd::BSplineFFD{3, T}, xi::SVector{3, T}
)::Tuple{SVector{3, T}, SMatrix{3, 3, T, 9}} where {T <: AbstractFloat}
    return eval_bspline_volume_jacobian(
        ffd.control_points, xi[1], xi[2], xi[3], ffd.degrees, ffd.knots
    )
end

@inline function _eval_ffd_val(
        ffd::BSplineFFD{2, T}, xi::SVector{2, T}
)::SVector{2, T} where {T <: AbstractFloat}
    return eval_bspline_surface(
        ffd.control_points, xi[1], xi[2],
        ffd.degrees[1], ffd.degrees[2], ffd.knots[1], ffd.knots[2], Val(2)
    )
end

@inline function _eval_ffd_val(
        ffd::BSplineFFD{3, T}, xi::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    return eval_bspline_volume(
        ffd.control_points, xi[1], xi[2], xi[3], ffd.degrees, ffd.knots
    )
end

@inline _mat_det(J::SMatrix{2, 2, T, 4}) where {T} = @inbounds(J[1, 1] * J[2, 2] -
                                                               J[1, 2] * J[2, 1])
@inline _mat_det(J::SMatrix{3, 3, T, 9}) where {T} = det(J)

"""
    validate_ffd_jacobian(ffd::BSplineFFD{Dim, T}; n_samples_per_span::Int = 3)

Verify that the Jacobian determinant of `ffd` is strictly positive across a regular sample
grid spanning `[0, 1]^Dim`. Control lattices must be right-handed (`det(J) > 0` everywhere);
folded, degenerate, or left-handed (`det(J) < 0`) parameterizations throw `ArgumentError`.
"""
function validate_ffd_jacobian(
        ffd::BSplineFFD{Dim, T};
        n_samples_per_span::Int = 3
) where {Dim, T <: AbstractFloat}
    n_samples_per_span >= 1 ||
        throw(ArgumentError("`n_samples_per_span` must be >= 1."))
    n_cp = n_cp_per_axis(ffd)
    grid = ntuple(
        d -> range(
            zero(T), one(T);
            length = max(2, (n_cp[d] - ffd.degrees[d]) * n_samples_per_span + 1)
        ),
        Val(Dim)
    )
    if Dim == 2
        for v in grid[2], u in grid[1]

            _, J = _eval_ffd_val_and_jac(ffd, SVector{2, T}(u, v))
            dJ = _mat_det(J)
            dJ > zero(T) || throw(
                ArgumentError(
                "FFD block `$(ffd.name)` has non-positive Jacobian determinant ($dJ) at ($u, $v)."
            )
            )
        end
    else
        for w in grid[3], v in grid[2], u in grid[1]
            _, J = _eval_ffd_val_and_jac(ffd, SVector{3, T}(u, v, w))
            dJ = _mat_det(J)
            dJ > zero(T) || throw(
                ArgumentError(
                "FFD block `$(ffd.name)` has non-positive Jacobian determinant ($dJ) at ($u, $v, $w)."
            )
            )
        end
    end
    return nothing
end

function _build_coarse_seed_tree(
        ffd::BSplineFFD{Dim, T};
        factor::Int = 4
) where {Dim, T <: AbstractFloat}
    n_cp = n_cp_per_axis(ffd)
    cap = Dim == 2 ? 48 : 20
    ns = ntuple(d -> clamp(factor * n_cp[d], 4, cap), Val(Dim))
    n_tot = prod(ns)
    pts = Vector{SVector{Dim, T}}(undef, n_tot)
    xis = Vector{SVector{Dim, T}}(undef, n_tot)
    idx = 1
    if Dim == 2
        for j in 1:ns[2], i in 1:ns[1]

            u = T(i - 1) / T(ns[1] - 1)
            v = T(j - 1) / T(ns[2] - 1)
            xi = SVector{2, T}(u, v)
            xis[idx] = xi
            pts[idx] = _eval_ffd_val(ffd, xi)
            idx += 1
        end
    else
        for k in 1:ns[3], j in 1:ns[2], i in 1:ns[1]
            u = T(i - 1) / T(ns[1] - 1)
            v = T(j - 1) / T(ns[2] - 1)
            w = T(k - 1) / T(ns[3] - 1)
            xi = SVector{3, T}(u, v, w)
            xis[idx] = xi
            pts[idx] = _eval_ffd_val(ffd, xi)
            idx += 1
        end
    end
    return build_point_tree(pts), pts, xis
end

"""
    invert_ffd_point(ffd, pt; seed_tree=nothing, seed_pts=nothing, seed_xis=nothing, seed_xi=nothing, tol=1e-12, max_iter=50) -> (xi, residual)

Invert the B-spline FFD mapping to find parametric coordinates `xi in [0, 1]^Dim` matching
physical point `pt`. Uses coarse-lattice nearest-neighbor seeding followed by box-clamped
backtracking Newton with Levenberg-Marquardt damping near singular Jacobians.
"""
function invert_ffd_point(
        ffd::BSplineFFD{Dim, T},
        pt::SVector{Dim, T};
        seed_tree::Union{Nothing, FlatAABBTree{Dim, T}} = nothing,
        seed_pts::Union{Nothing, Vector{SVector{Dim, T}}} = nothing,
        seed_xis::Union{Nothing, Vector{SVector{Dim, T}}} = nothing,
        seed_xi::Union{Nothing, SVector{Dim, T}} = nothing,
        tol::Real = 1.0e-12,
        max_iter::Int = 50
)::Tuple{SVector{Dim, T}, T} where {Dim, T <: AbstractFloat}
    xi = if seed_xi !== nothing
        clamp.(seed_xi, zero(T), one(T))
    elseif seed_tree !== nothing && seed_pts !== nothing && seed_xis !== nothing
        j, _ = nearest_point(seed_tree, seed_pts, pt)
        seed_xis[j]
    else
        SVector{Dim, T}(ntuple(_ -> T(0.5), Val(Dim)))
    end

    t_tol = T(tol)
    lambda = T(1.0e-8)
    id_mat = SMatrix{Dim, Dim, T}(I)

    p, J = _eval_ffd_val_and_jac(ffd, xi)
    r = p - pt
    res = norm(r)
    res <= t_tol && return xi, res

    for _ in 1:max_iter
        j_norm = norm(J)
        j_scale = max(sum(abs2, J) / T(Dim), floatmin(T))
        det_j = _mat_det(J)
        dxi = if abs(det_j) < T(1.0e-12) * max(j_norm^Dim, eps(T))
            (J' * J + (lambda * j_scale) * id_mat) \ (J' * r)
        else
            J \ r
        end

        step = one(T)
        accepted = false
        xi_best = xi
        p_best = p
        r_best = r
        res_best = res

        for _ in 1:12
            xi_trial = clamp.(xi - step * dxi, zero(T), one(T))
            p_trial = _eval_ffd_val(ffd, xi_trial)
            r_trial = p_trial - pt
            res_trial = norm(r_trial)
            if res_trial < res
                xi_best = xi_trial
                p_best = p_trial
                r_best = r_trial
                res_best = res_trial
                accepted = true
                break
            end
            step *= T(0.5)
        end

        if accepted
            xi = xi_best
            res = res_best
            res <= t_tol && return xi, res
            p, J = _eval_ffd_val_and_jac(ffd, xi)
            r = p - pt
            lambda = max(lambda * T(0.2), T(1.0e-12))
        else
            # Escalate scale-invariant Levenberg-Marquardt damping if line search stalls.
            dxi_lm = (J' * J + (lambda * j_scale) * id_mat) \ (J' * r)
            xi_trial = clamp.(xi - dxi_lm, zero(T), one(T))
            p_trial, J_trial = _eval_ffd_val_and_jac(ffd, xi_trial)
            r_trial = p_trial - pt
            res_trial = norm(r_trial)
            if res_trial < res
                xi, p, J, r, res = xi_trial, p_trial, J_trial, r_trial, res_trial
                res <= t_tol && return xi, res
            elseif lambda >= T(1.0e6)
                break
            else
                lambda *= T(10)
            end
        end
    end
    return xi, res
end

function _assemble_sparse_weights(
        ffd::BSplineFFD{Dim, T}, params::Matrix{T}
)::SparseMatrixCSC{T, Int} where {Dim, T <: AbstractFloat}
    n_pts = size(params, 2)
    n_cp = n_cp_per_axis(ffd)
    degs = ffd.degrees
    nnz_per_pt = prod(ntuple(d -> degs[d] + 1, Val(Dim)))

    rows = Vector{Int}(undef, n_pts * nnz_per_pt)
    cols = Vector{Int}(undef, n_pts * nnz_per_pt)
    vals = Vector{T}(undef, n_pts * nnz_per_pt)

    ptr = 0
    if Dim == 2
        Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        nu = n_cp[1]
        @inbounds for p in 1:n_pts
            u, v = params[1, p], params[2, p]
            su = find_span(n_cp[1], degs[1], u, ffd.knots[1])
            sv = find_span(n_cp[2], degs[2], v, ffd.knots[2])
            basis_funs!(Nu, su, u, degs[1], ffd.knots[1])
            basis_funs!(Nv, sv, v, degs[2], ffd.knots[2])
            bu, bv = su - degs[1], sv - degs[2]
            for j in 0:degs[2]
                wj = Nv[j + 1]
                row_off = nu * (bv + j - 1)
                for i in 0:degs[1]
                    ptr += 1
                    rows[ptr] = row_off + (bu + i)
                    cols[ptr] = p
                    vals[ptr] = Nu[i + 1] * wj
                end
            end
        end
    else
        Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nw = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        nu, nv = n_cp[1], n_cp[2]
        @inbounds for p in 1:n_pts
            u, v, w = params[1, p], params[2, p], params[3, p]
            su = find_span(n_cp[1], degs[1], u, ffd.knots[1])
            sv = find_span(n_cp[2], degs[2], v, ffd.knots[2])
            sw = find_span(n_cp[3], degs[3], w, ffd.knots[3])
            basis_funs!(Nu, su, u, degs[1], ffd.knots[1])
            basis_funs!(Nv, sv, v, degs[2], ffd.knots[2])
            basis_funs!(Nw, sw, w, degs[3], ffd.knots[3])
            bu, bv, bw = su - degs[1], sv - degs[2], sw - degs[3]
            for k in 0:degs[3]
                wk = Nw[k + 1]
                k_off = nv * (bw + k - 1)
                for j in 0:degs[2]
                    wjk = Nv[j + 1] * wk
                    row_off = nu * (k_off + bv + j - 1)
                    for i in 0:degs[1]
                        ptr += 1
                        rows[ptr] = row_off + (bu + i)
                        cols[ptr] = p
                        vals[ptr] = Nu[i + 1] * wjk
                    end
                end
            end
        end
    end
    return sparse(rows, cols, vals, n_cp_total(ffd), n_pts)
end

"""
    embed_points(ffd, pts; point_indices, tol=1e-12, max_iter=50, check_residual=true) -> FFDBlockEmbedding{Dim, T}

Embed a `Dim x n_pts` point matrix `pts` inside `ffd` via coarse-lattice seeded Newton
inversion and assemble the sparse tensor-product basis weight matrix `weights`.
"""
function embed_points(
        ffd::BSplineFFD{Dim, T},
        pts::AbstractMatrix{T};
        point_indices::Vector{Int} = collect(1:size(pts, 2)),
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        check_residual::Bool = true
)::FFDBlockEmbedding{Dim, T} where {Dim, T <: AbstractFloat}
    size(pts, 1) == Dim ||
        throw(ArgumentError("Expected `pts` with $Dim rows, got $(size(pts, 1))."))
    n_pts = size(pts, 2)
    length(point_indices) == n_pts ||
        throw(ArgumentError("`point_indices` length must match `size(pts, 2)`."))

    seed_tree, seed_pts, seed_xis = _build_coarse_seed_tree(ffd)
    params = Matrix{T}(undef, Dim, n_pts)
    max_res = zero(T)
    worst_idx = 0

    for i in 1:n_pts
        pt = SVector{Dim, T}(ntuple(d -> @inbounds(pts[d, i]), Val(Dim)))
        xi, res = invert_ffd_point(
            ffd, pt;
            seed_tree = seed_tree, seed_pts = seed_pts, seed_xis = seed_xis,
            tol = tol, max_iter = max_iter
        )
        @inbounds for d in 1:Dim
            params[d, i] = xi[d]
        end
        if res > max_res
            max_res = res
            worst_idx = i
        end
    end

    if check_residual && max_res > T(max(10.0 * tol, 1.0e-10))
        throw(
            ArgumentError(
            "Point embedding into FFD block `$(ffd.name)` exceeded tolerance: max residual = $max_res at point $worst_idx."
        )
        )
    end

    W = _assemble_sparse_weights(ffd, params)
    return FFDBlockEmbedding{Dim, T}(ffd.name, point_indices, params, W)
end

"""
    build_nested_ffd_tree(blocks, parent_indices, nesting_modes; tol=1e-12, max_iter=50, check_jacobian=true) -> NestedFFDTree{Dim, T}

Validate a hierarchy of `BSplineFFD{Dim, T}` blocks, compute topological evaluation order,
and embed each `:param_space` child block's control points inside its parent block.
"""
function build_nested_ffd_tree(
        blocks::Vector{BSplineFFD{Dim, T}},
        parent_indices::Vector{Int},
        nesting_modes::Vector{Symbol};
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        check_jacobian::Bool = true
)::NestedFFDTree{Dim, T} where {Dim, T <: AbstractFloat}
    nb = length(blocks)
    (length(parent_indices) == nb && length(nesting_modes) == nb) || throw(
        ArgumentError("`blocks`, `parent_indices`, and `nesting_modes` must have equal length.")
    )
    nb >= 1 || throw(ArgumentError("`NestedFFDTree` requires at least one FFD block."))

    for i in 1:nb
        pid = parent_indices[i]
        mode = nesting_modes[i]
        (0 <= pid <= nb && pid != i) ||
            throw(ArgumentError("Invalid parent index $pid for block $i."))
        if pid == 0
            mode in (:root, :physical_additive) || throw(
                ArgumentError("Root block $i must have mode `:root` or `:physical_additive`, got `:$mode`.")
            )
        else
            mode in (:param_space, :physical_additive) || throw(
                ArgumentError("Child block $i must have mode `:param_space` or `:physical_additive`, got `:$mode`.")
            )
        end
        check_jacobian && validate_ffd_jacobian(blocks[i])
    end

    # Topological sort with cycle detection.
    state = zeros(Int, nb)
    eval_order = Int[]
    sizehint!(eval_order, nb)
    function visit(i::Int)
        state[i] == 2 && return nothing
        state[i] == 1 && throw(ArgumentError("Cycle detected in nested FFD hierarchy."))
        state[i] = 1
        pid = parent_indices[i]
        pid > 0 && visit(pid)
        state[i] = 2
        push!(eval_order, i)
        return nothing
    end
    for i in 1:nb
        visit(i)
    end

    nodes = Vector{NestedFFDNode{Dim, T}}(undef, nb)
    for i in eval_order
        pid = parent_indices[i]
        mode = nesting_modes[i]
        emb = if pid > 0 && mode == :param_space
            embed_points(
                blocks[pid], flat_control_points(blocks[i]); tol = tol, max_iter = max_iter
            )
        else
            nothing
        end
        nodes[i] = NestedFFDNode{Dim, T}(
            blocks[i],
            n_cp_per_axis(blocks[i]),
            blocks[i].degrees,
            blocks[i].knots,
            blocks[i].clamped_faces,
            copy(flat_control_points(blocks[i])),
            pid,
            mode,
            emb
        )
    end
    return NestedFFDTree{Dim, T}(nodes, eval_order)
end
