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

function _detect_separable_parallelepiped(ffd::BSplineFFD{3, T}) where {T <: AbstractFloat}
    P = ffd.control_points
    nu, nv, nw = n_cp_per_axis(ffd)
    p0 = SVector{3, T}(P[1, 1, 1, 1], P[2, 1, 1, 1], P[3, 1, 1, 1])
    a1 = SVector{3, T}(P[1, nu, 1, 1], P[2, nu, 1, 1], P[3, nu, 1, 1]) - p0
    a2 = SVector{3, T}(P[1, 1, nv, 1], P[2, 1, nv, 1], P[3, 1, nv, 1]) - p0
    a3 = SVector{3, T}(P[1, 1, 1, nw], P[2, 1, 1, nw], P[3, 1, 1, nw]) - p0
    n1, n2, n3 = norm(a1), norm(a2), norm(a3)
    L_box = max(n1, n2, n3)
    if L_box <= zero(T) || n1 <= zero(T) || n2 <= zero(T) || n3 <= zero(T)
        return false, p0, SMatrix{3, 3, T, 9}(I), L_box
    end
    A = SMatrix{3, 3, T, 9}(
        a1[1], a1[2], a1[3],
        a2[1], a2[2], a2[3],
        a3[1], a3[2], a3[3]
    )
    if abs(det(A)) <= T(1.0e-10) * n1 * n2 * n3
        return false, p0, A, L_box
    end
    inv_a1 = one(T) / (n1 * n1)
    inv_a2 = one(T) / (n2 * n2)
    inv_a3 = one(T) / (n3 * n3)
    alpha1 = Vector{T}(undef, nu)
    alpha2 = Vector{T}(undef, nv)
    alpha3 = Vector{T}(undef, nw)
    @inbounds for i in 1:nu
        d = SVector{3, T}(P[1, i, 1, 1], P[2, i, 1, 1], P[3, i, 1, 1]) - p0
        alpha1[i] = dot(d, a1) * inv_a1
    end
    @inbounds for j in 1:nv
        d = SVector{3, T}(P[1, 1, j, 1], P[2, 1, j, 1], P[3, 1, j, 1]) - p0
        alpha2[j] = dot(d, a2) * inv_a2
    end
    @inbounds for k in 1:nw
        d = SVector{3, T}(P[1, 1, 1, k], P[2, 1, 1, k], P[3, 1, 1, k]) - p0
        alpha3[k] = dot(d, a3) * inv_a3
    end
    for i in 1:(nu - 1)
        alpha1[i + 1] > alpha1[i] || return false, p0, A, L_box
    end
    for j in 1:(nv - 1)
        alpha2[j + 1] > alpha2[j] || return false, p0, A, L_box
    end
    for k in 1:(nw - 1)
        alpha3[k + 1] > alpha3[k] || return false, p0, A, L_box
    end
    tol_cp = T(1.0e-9) * max(L_box, one(T))
    @inbounds for k in 1:nw, j in 1:nv, i in 1:nu
        p_exp = p0 + alpha1[i] * a1 + alpha2[j] * a2 + alpha3[k] * a3
        p_cur = SVector{3, T}(P[1, i, j, k], P[2, i, j, k], P[3, i, j, k])
        if norm(p_cur - p_exp) > tol_cp
            return false, p0, A, L_box
        end
    end
    return true, p0, A, L_box
end

function _ffd_cp_bbox_diag(ffd::BSplineFFD{3, T})::T where {T <: AbstractFloat}
    P = ffd.control_points
    bmin = MVector{3, T}(typemax(T), typemax(T), typemax(T))
    bmax = MVector{3, T}(typemin(T), typemin(T), typemin(T))
    @inbounds for k in axes(P, 4), j in axes(P, 3), i in axes(P, 2), d in 1:3
        v = P[d, i, j, k]
        v < bmin[d] && (bmin[d] = v)
        v > bmax[d] && (bmax[d] = v)
    end
    dx = bmax[1] - bmin[1]
    dy = bmax[2] - bmin[2]
    dz = bmax[3] - bmin[3]
    return sqrt(dx * dx + dy * dy + dz * dz)
end

@inline function _is_on_param_boundary(xi::SVector{3, T})::Bool where {T <: AbstractFloat}
    eps_b = T(1.0e-9)
    return xi[1] <= eps_b || xi[1] >= one(T) - eps_b ||
           xi[2] <= eps_b || xi[2] >= one(T) - eps_b ||
           xi[3] <= eps_b || xi[3] >= one(T) - eps_b
end

"""
    _is_on_clamped_exterior_halfspace(ffd, pt, xi, active_codes) -> Bool

Return `true` when `pt` lies strictly in the exterior half-space of at least one active
clamped boundary face `(d, side)` with respect to its contravariant outward unit normal
`n_out = ±normalize(J[:, a] × J[:, b])`. Prevents false zero-extension on acute
swept/tapered corners where covariant tangents tilt across the active span.
"""
@inline function _is_on_clamped_exterior_halfspace(
        ffd::BSplineFFD{3, T},
        pt::SVector{3, T},
        xi::SVector{3, T},
        active_codes::SVector{3, Int},
        res_tol::T
)::Bool where {T <: AbstractFloat}
    p, J = _eval_ffd_val_and_jac(ffd, xi)
    v_out = pt - p
    tol_n = max(T(1.0e-6) * norm(v_out), res_tol)
    @inbounds for d in 1:3
        ac = active_codes[d]
        ac == 0 && continue
        side = ac < 0 ? 1 : 2
        ffd.clamped_faces[d][side] >= 1 || continue
        a = d == 1 ? 2 : 1
        b = d == 3 ? 2 : 3
        n = cross(_col_vec3(J, a), _col_vec3(J, b))
        nn = norm(n)
        nn <= floatmin(T) && continue
        sign_d = ac > 0 ? one(T) : -one(T)
        n_unit = n / nn
        n_out = dot(n_unit, sign_d * _col_vec3(J, d)) >= zero(T) ? n_unit : -n_unit
        if dot(v_out, n_out) > tol_n
            return true
        end
    end
    return false
end

@inline function _col_vec3(J::SMatrix{3, 3, T, 9}, d::Int)::SVector{3, T} where {T}
    return SVector{3, T}(J[1, d], J[2, d], J[3, d])
end

@inline function _solve_free_gn_step(
        J::SMatrix{3, 3, T, 9},
        g::SVector{3, T},
        active_codes::SVector{3, Int},
        mu_s::T
)::SVector{3, T} where {T <: AbstractFloat}
    f1 = active_codes[1] == 0
    f2 = active_codes[2] == 0
    f3 = active_codes[3] == 0
    nf = Int(f1) + Int(f2) + Int(f3)
    if nf == 1
        a = f1 ? 1 : (f2 ? 2 : 3)
        ja = _col_vec3(J, a)
        da = -g[a] / (dot(ja, ja) + mu_s)
        return SVector{3, T}(f1 ? da : zero(T), f2 ? da : zero(T), f3 ? da : zero(T))
    elseif nf == 2
        a = f1 ? 1 : 2
        b = f3 ? 3 : 2
        ja = _col_vec3(J, a)
        jb = _col_vec3(J, b)
        h11 = dot(ja, ja) + mu_s
        h12 = dot(ja, jb)
        h22 = dot(jb, jb) + mu_s
        H = SMatrix{2, 2, T, 4}(h11, h12, h12, h22)
        sol = H \ SVector{2, T}(-g[a], -g[b])
        d1 = a == 1 ? sol[1] : zero(T)
        d2 = a == 2 ? sol[1] : (b == 2 ? sol[2] : zero(T))
        d3 = b == 3 ? sol[2] : zero(T)
        return SVector{3, T}(d1, d2, d3)
    elseif nf == 3
        H = transpose(J) * J + mu_s * SMatrix{3, 3, T, 9}(I)
        return H \ (-g)
    end
    return zero(SVector{3, T})
end

@inline function _classify_kkt_active(
        xi::SVector{3, T},
        J::SMatrix{3, 3, T, 9},
        r::SVector{3, T},
        res::T,
        eps_b::T,
        g_tol::T,
        kkt_tol::T
)::Tuple{SVector{3, Int}, Bool, Bool} where {T <: AbstractFloat}
    g = transpose(J) * r
    c1 = 0
    c2 = 0
    c3 = 0
    free_conv = true
    kkt_ok = true
    @inbounds for d in 1:3
        s_d = max(norm(_col_vec3(J, d)) * res, floatmin(T))
        xd = xi[d]
        gd = g[d]
        if xd <= eps_b && gd > g_tol * s_d
            d == 1 && (c1 = -1)
            d == 2 && (c2 = -1)
            d == 3 && (c3 = -1)
        elseif xd >= one(T) - eps_b && gd < -g_tol * s_d
            d == 1 && (c1 = 1)
            d == 2 && (c2 = 1)
            d == 3 && (c3 = 1)
        else
            if abs(gd) > g_tol * s_d
                free_conv = false
            end
            if xd <= eps_b && gd < -kkt_tol * s_d
                kkt_ok = false
            elseif xd >= one(T) - eps_b && gd > kkt_tol * s_d
                kkt_ok = false
            elseif xd > eps_b && xd < one(T) - eps_b && abs(gd) > kkt_tol * s_d
                kkt_ok = false
            end
        end
    end
    return SVector{3, Int}(c1, c2, c3), free_conv, kkt_ok
end

"""
    _polish_box_constrained_projection(ffd, pt, xi0; max_iter = 15)

Run zero-allocation projected active-set Gauss-Newton polishing to minimize
`0.5 * ||F(u) - pt||^2` over `u ∈ [0, 1]^3` starting from `xi0`. Ensures swept, tapered,
and curved B-spline cages converge to exact KKT boundary stationarity where unconstrained
3D Newton steps stall against oblique clamped faces.

Returns `(xi, res, kkt_ok, active_codes)` where `active_codes[d]` is `-1` (lower face),
`+1` (upper face), or `0` (free).
"""
function _polish_box_constrained_projection(
        ffd::BSplineFFD{3, T},
        pt::SVector{3, T},
        xi0::SVector{3, T};
        max_iter::Int = 15
)::Tuple{SVector{3, T}, T, Bool, SVector{3, Int}} where {T <: AbstractFloat}
    eps_b = T(1.0e-9)
    g_tol = T(1.0e-4)
    kkt_tol = T(1.0e-3)
    xi = SVector{3, T}(
        clamp(xi0[1], zero(T), one(T)),
        clamp(xi0[2], zero(T), one(T)),
        clamp(xi0[3], zero(T), one(T))
    )
    mu = T(1.0e-8)
    for _ in 1:max_iter
        p, J = _eval_ffd_val_and_jac(ffd, xi)
        r = p - pt
        res = norm(r)
        active_codes, free_conv, _ = _classify_kkt_active(
            xi, J, r, res, eps_b, g_tol, kkt_tol
        )
        free_conv && break
        g = transpose(J) * r
        j_scale = max(sum(abs2, J) / T(3), floatmin(T))
        du = _solve_free_gn_step(J, g, active_codes, mu * j_scale)
        step = one(T)
        accepted = false
        xi_best = xi
        for _ in 1:10
            xi_t = SVector{3, T}(
                clamp(xi[1] + step * du[1], zero(T), one(T)),
                clamp(xi[2] + step * du[2], zero(T), one(T)),
                clamp(xi[3] + step * du[3], zero(T), one(T))
            )
            p_t = _eval_ffd_val(ffd, xi_t)
            if norm(p_t - pt) < res
                xi_best = xi_t
                accepted = true
                break
            end
            step *= T(0.5)
        end
        if accepted
            xi = xi_best
            mu = max(mu * T(0.2), T(1.0e-12))
        elseif mu >= T(1.0e6)
            break
        else
            mu *= T(10)
        end
    end
    p, J = _eval_ffd_val_and_jac(ffd, xi)
    r = p - pt
    res = norm(r)
    active_codes, _, kkt_ok = _classify_kkt_active(xi, J, r, res, eps_b, g_tol, kkt_tol)
    return xi, res, kkt_ok, active_codes
end

"""
    classify_ffd_points(ffd::BSplineFFD{3, T}, pts::AbstractMatrix{T}; tol=1e-12, max_iter=50, curved_boundary_tol=0.01)

Classify each column of `pts` (`3 x n_pts`) relative to `ffd` as `:inside`,
`:outside_clamped_cut`, or `:outside_invalid`.

For separable monotone parallelepipeds (including every `create_box_ffd` lattice),
exterior points are certified analytically against the six faces `(axis, side)` where
`side == 1` is the lower face (`-`) and `side == 2` is the upper face (`+`); a point is
`:outside_clamped_cut` iff at least one violated face has a clamped control-point layer.
For curved B-spline cages, quadratic/cubic boundary faces can bow slightly inward relative
to the control-point convex hull; points whose inverse iterate converges cleanly onto a
parameter boundary face (`xi[d] ∈ {0, 1}`) with residual
`<= curved_boundary_tol * L_act` (where `L_act` is the minimum Jacobian column norm among
active/boundary axes, capped by the cage diagonal `L_diag`) are accepted as `:inside`, while
interior stalls and larger exterior excursions remain `:outside_invalid`. Pass
`curved_boundary_tol = 0.0` to enforce strict interior enclosure.

Returns `(statuses, params, residuals, overflow_faces, is_affine)`.
"""
function classify_ffd_points(
        ffd::BSplineFFD{3, T},
        pts::AbstractMatrix{T};
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        curved_boundary_tol::Real = 0.01
) where {T <: AbstractFloat}
    size(pts, 1) == 3 ||
        throw(ArgumentError("Expected `pts` with 3 rows, got $(size(pts, 1))."))
    n_pts = size(pts, 2)
    statuses = Vector{Symbol}(undef, n_pts)
    params = Matrix{T}(undef, 3, n_pts)
    residuals = Vector{T}(undef, n_pts)
    overflow_set = Set{Tuple{Int, Int}}()
    n_pts == 0 && return (statuses, params, residuals, Tuple{Int, Int}[], true)

    is_affine, p0, A, _ = _detect_separable_parallelepiped(ffd)
    raw_diag = _ffd_cp_bbox_diag(ffd)
    res_tol = T(max(1.0e-6 * Float64(raw_diag), 1.0e-9))
    curved_tol = curved_boundary_tol > 0 ?
                 T(max(Float64(curved_boundary_tol) * Float64(raw_diag), Float64(res_tol))) :
                 res_tol
    tol_s = T(1.0e-6)
    seed_tree, seed_pts, seed_xis = _build_coarse_seed_tree(ffd)

    if is_affine
        A_inv = inv(A)
        for p in 1:n_pts
            pt = SVector{3, T}(pts[1, p], pts[2, p], pts[3, p])
            s = A_inv * (pt - p0)
            violated = Tuple{Int, Int}[]
            @inbounds for d in 1:3
                if s[d] < -tol_s
                    push!(violated, (d, 1))
                elseif s[d] > one(T) + tol_s
                    push!(violated, (d, 2))
                end
            end
            if isempty(violated)
                xi, res = invert_ffd_point(
                    ffd, pt;
                    seed_tree = seed_tree, seed_pts = seed_pts, seed_xis = seed_xis,
                    tol = tol, max_iter = max_iter
                )
                @inbounds for d in 1:3
                    params[d, p] = xi[d]
                end
                residuals[p] = res
                statuses[p] = res <= res_tol ? :inside : :outside_invalid
            else
                @inbounds for d in 1:3
                    params[d, p] = clamp(s[d], zero(T), one(T))
                end
                s_cl = SVector{3, T}(
                    clamp(s[1], zero(T), one(T)),
                    clamp(s[2], zero(T), one(T)),
                    clamp(s[3], zero(T), one(T))
                )
                residuals[p] = norm(A * (s - s_cl))
                any_clamped = any(vs -> ffd.clamped_faces[vs[1]][vs[2]] >= 1, violated)
                if any_clamped
                    statuses[p] = :outside_clamped_cut
                else
                    statuses[p] = :outside_invalid
                    for vs in violated
                        ffd.clamped_faces[vs[1]][vs[2]] >= 1 || push!(overflow_set, vs)
                    end
                end
            end
        end
    else
        for p in 1:n_pts
            pt = SVector{3, T}(pts[1, p], pts[2, p], pts[3, p])
            xi, res = invert_ffd_point(
                ffd, pt;
                seed_tree = seed_tree, seed_pts = seed_pts, seed_xis = seed_xis,
                tol = tol, max_iter = max_iter
            )
            if res <= res_tol
                @inbounds for d in 1:3
                    params[d, p] = xi[d]
                end
                residuals[p] = res
                statuses[p] = :inside
                continue
            end
            xi, res, kkt_ok, active_codes = _polish_box_constrained_projection(ffd, pt, xi)
            @inbounds for d in 1:3
                params[d, p] = xi[d]
            end
            residuals[p] = res
            if res <= res_tol
                statuses[p] = :inside
                continue
            end
            has_viol = any(!=(0), active_codes)
            if kkt_ok && has_viol &&
               _is_on_clamped_exterior_halfspace(ffd, pt, xi, active_codes, res_tol)
                statuses[p] = :outside_clamped_cut
            elseif curved_boundary_tol > 0 && res <= curved_tol &&
                   _is_on_param_boundary(xi)
                _, J = _eval_ffd_val_and_jac(ffd, xi)
                L_act = raw_diag
                eps_b = T(1.0e-6)
                @inbounds for d in 1:3
                    if active_codes[d] != 0 || xi[d] <= eps_b || xi[d] >= one(T) - eps_b
                        L_act = min(L_act, norm(J[:, d]))
                    end
                end
                local_curved_tol = max(T(curved_boundary_tol) * L_act, res_tol)
                if res <= local_curved_tol
                    statuses[p] = :inside
                else
                    statuses[p] = :outside_invalid
                    @inbounds for d in 1:3
                        ac = active_codes[d]
                        ac == 0 && continue
                        side = ac < 0 ? 1 : 2
                        ffd.clamped_faces[d][side] >= 1 || push!(overflow_set, (d, side))
                    end
                end
            else
                statuses[p] = :outside_invalid
                @inbounds for d in 1:3
                    ac = active_codes[d]
                    ac == 0 && continue
                    side = ac < 0 ? 1 : 2
                    ffd.clamped_faces[d][side] >= 1 || push!(overflow_set, (d, side))
                end
            end
        end
    end
    overflow_faces = sort!(collect(overflow_set))
    return (statuses, params, residuals, overflow_faces, is_affine)
end

function _assemble_sparse_weights(
        ffd::BSplineFFD{Dim, T},
        params::Matrix{T};
        active_mask::Union{Nothing, AbstractVector{Bool}} = nothing
)::SparseMatrixCSC{T, Int} where {Dim, T <: AbstractFloat}
    n_pts = size(params, 2)
    n_cp = n_cp_per_axis(ffd)
    degs = ffd.degrees
    nnz_per_pt = prod(ntuple(d -> degs[d] + 1, Val(Dim)))
    n_active = active_mask === nothing ? n_pts : count(active_mask)

    rows = Vector{Int}(undef, n_active * nnz_per_pt)
    cols = Vector{Int}(undef, n_active * nnz_per_pt)
    vals = Vector{T}(undef, n_active * nnz_per_pt)

    ptr = 0
    if Dim == 2
        Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nv = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        nu = n_cp[1]
        @inbounds for p in 1:n_pts
            active_mask !== nothing && !active_mask[p] && continue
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
            active_mask !== nothing && !active_mask[p] && continue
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
            mode in (:param_space, :physical_additive, :rigid_translate) || throw(
                ArgumentError("Child block $i must have mode `:param_space`, `:physical_additive`, or `:rigid_translate`, got `:$mode`.")
            )
            if (mode in (:param_space, :rigid_translate) && parent_indices[pid] > 0) ||
               nesting_modes[pid] in (:param_space, :rigid_translate)
                throw(
                    ArgumentError(
                    "Invalid `:$mode` nesting for block `$(blocks[i].name)` under parent `$(blocks[pid].name)`; `:param_space` and `:rigid_translate` are limited to 2 levels with no grandchildren."
                )
                )
            end
            if mode == :rigid_translate &&
               any(p -> p[1] != 0 || p[2] != 0, blocks[i].clamped_faces)
                throw(
                    ArgumentError(
                    "Block `$(blocks[i].name)` with mode `:rigid_translate` cannot specify non-zero `clamped_faces`."
                )
                )
            end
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
        elseif pid > 0 && mode == :rigid_translate
            cp_flat = flat_control_points(blocks[i])
            xi_c = SVector{Dim, T}(ntuple(_ -> T(0.5), Val(Dim)))
            c0_vec = _eval_flat_ffd(
                cp_flat, n_cp_per_axis(blocks[i]), blocks[i].degrees, blocks[i].knots, xi_c
            )
            c0_mat = Matrix{T}(undef, Dim, 1)
            @inbounds for d in 1:Dim
                c0_mat[d, 1] = c0_vec[d]
            end
            embed_points(blocks[pid], c0_mat; tol = tol, max_iter = max_iter)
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
