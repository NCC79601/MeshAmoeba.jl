# Target-matrix mean-ratio metric, regularized determinant, periodic vertex aliasing,
# corner CSR topology, greedy coloring, and builder for ConformalTMSmoother.
#
# References:
# - Knupp, P. M. (2001). Algebraic mesh quality metrics. SIAM J. Sci. Comput., 23(1), 193-218.
# - Knupp, P. M. (2012). Introducing the target-matrix paradigm for mesh optimization.
#   Eng. Comput., 28(4), 419-429.
# - Garanzha, V. A., & Kaporin, I. E. (1999). Regularization of the barrier variational
#   method for grid generation. Comput. Math. Math. Phys., 39(9), 1426-1440.

const _TM_HEX_CORNERS = (
    (1, 2, 4, 5), (2, 3, 1, 6), (3, 4, 2, 7), (4, 1, 3, 8),
    (5, 8, 6, 1), (6, 5, 7, 2), (7, 6, 8, 3), (8, 7, 5, 4)
)
const _TM_PEN_CORNERS = (
    (1, 2, 3, 4), (2, 3, 1, 5), (3, 1, 2, 6),
    (4, 6, 5, 1), (5, 4, 6, 2), (6, 5, 4, 3)
)
const _TM_TET_CORNERS = ((1, 2, 3, 4), (2, 3, 1, 4), (3, 1, 2, 4), (4, 1, 3, 2))
const _TM_PYR_CORNERS = ((1, 2, 4, 5), (2, 3, 1, 5), (3, 4, 2, 5), (4, 1, 3, 5))

"""
    regularized_det(tau, delta) -> (chi, dchi, d2chi)

Smooth positive determinant regularization `χ(τ) = ½ (τ + √(τ² + 4δ²))` for untangling
inverted corners when `delta > 0`, reducing exactly to `(τ, 1, 0)` when `delta <= 0`.

# References
- Garanzha, V. A., & Kaporin, I. E. (1999). *Comput. Math. Math. Phys.*, 39(9), 1426-1440.
"""
@inline function regularized_det(tau::T, delta::T) where {T <: AbstractFloat}
    delta <= zero(T) && return tau, one(T), zero(T)
    sq = sqrt(tau * tau + T(4) * delta * delta)
    chi = T(0.5) * (tau + sq)
    dchi = T(0.5) * (one(T) + tau / sq)
    d2chi = T(2) * delta * delta / (sq * sq * sq)
    return chi, dchi, d2chi
end

"""
    target_matrix_mean_ratio(M, delta=0.0) -> T

Evaluate the 3D target-matrix mean-ratio distortion metric
`μ(M) = ‖M‖_F² / (3 χ(det(M))^{2/3})`, attaining its unique global minimum `1` when
`M = s R` for any `s > 0` and `R ∈ SO(3)`.

# References
- Knupp, P. M. (2001). *SIAM J. Sci. Comput.*, 23(1), 193-218.
- Knupp, P. M. (2012). *Eng. Comput.*, 28(4), 419-429.
"""
@inline function target_matrix_mean_ratio(
        M::SMatrix{3, 3, T, 9}, delta::T = zero(T)
)::T where {T <: AbstractFloat}
    tau = det(M)
    (delta <= zero(T) && tau <= zero(T)) && return T(Inf)
    chi, _, _ = regularized_det(tau, delta)
    chi <= T(1.0e-30) && return T(Inf)
    return sum(abs2, M) / (T(3) * chi^(T(2) / T(3)))
end

@inline function _tm_apply_eg_left(
        s::T, M::SMatrix{3, 3, T, 9}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    # Left-multiply by unimodular gauge matrix E_g(s) = [1 0 -s; 0 1 0; 0 0 1]
    @inbounds return SMatrix{3, 3, T, 9}(
        M[1, 1] - s * M[3, 1], M[2, 1], M[3, 1],
        M[1, 2] - s * M[3, 2], M[2, 2], M[3, 2],
        M[1, 3] - s * M[3, 3], M[2, 3], M[3, 3]
    )
end

@inline function _tm_apply_eg_t_grad(
        s::T, g::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds return SVector{3, T}(g[1], g[2], g[3] - s * g[1])
end

@inline function _tm_apply_eg_t_hess_eg(
        s::T, H::SMatrix{3, 3, T, 9}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    @inbounds begin
        h11, h21, h31 = H[1, 1], H[2, 1], H[3, 1]
        h12, h22, h32 = H[1, 2], H[2, 2], H[3, 2]
        h13, h23, h33 = H[1, 3], H[2, 3], H[3, 3]
        c13 = h13 - s * h11
        c23 = h23 - s * h21
        c33 = h33 - s * h31
        return SMatrix{3, 3, T, 9}(
            h11, h21, h31 - s * h11,
            h12, h22, h32 - s * h12,
            c13, c23, c33 - s * c13
        )
    end
end

@inline function _tm_cofactor(M::SMatrix{
        3, 3, T, 9})::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    @inbounds begin
        c11 = M[2, 2] * M[3, 3] - M[2, 3] * M[3, 2]
        c21 = -(M[1, 2] * M[3, 3] - M[1, 3] * M[3, 2])
        c31 = M[1, 2] * M[2, 3] - M[1, 3] * M[2, 2]
        c12 = -(M[2, 1] * M[3, 3] - M[2, 3] * M[3, 1])
        c22 = M[1, 1] * M[3, 3] - M[1, 3] * M[3, 1]
        c32 = -(M[1, 1] * M[2, 3] - M[1, 3] * M[2, 1])
        c13 = M[2, 1] * M[3, 2] - M[2, 2] * M[3, 1]
        c23 = -(M[1, 1] * M[3, 2] - M[1, 2] * M[3, 1])
        c33 = M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]
        return SMatrix{3, 3, T, 9}(c11, c21, c31, c12, c22, c32, c13, c23, c33)
    end
end

struct _ConformalZoneTopology{T <: AbstractFloat}
    n_corners::Int
    n_canon::Int
    canon::Vector{Int}
    v2c::Vector{Int}
    is_canon::BitVector
    v_raw::Matrix{Int}
    inc_ptr::Vector{Int}
    inc_cid::Vector{Int}
    inc_pos::Vector{Int}
    Winv::Vector{SMatrix{3, 3, T, 9}}
    E0::Vector{SMatrix{3, 3, T, 9}}
    wt::Vector{T}
    colors::Vector{Vector{Int}}
    mask_3d::Vector{Int}
    mask_fixed_eta::Vector{Int}
end

struct _ZoneTMSmoothSpec
    blade_verts::Vector{Int}
    fixed_verts::Vector{Int}
    hub_verts::Vector{Int}
    shroud_verts::Vector{Int}
    inlet_verts::Vector{Int}
    outlet_verts::Vector{Int}
    per_pairs::Vector{Tuple{Vector{Int}, Vector{Int}}}
    n_blades::Int
    cache::Base.RefValue{Any}
end

function _ZoneTMSmoothSpec(
        blade_verts::Vector{Int},
        fixed_verts::Vector{Int},
        hub_verts::Vector{Int},
        shroud_verts::Vector{Int},
        inlet_verts::Vector{Int},
        outlet_verts::Vector{Int},
        per_pairs::Vector{Tuple{Vector{Int}, Vector{Int}}},
        n_blades::Int
)
    return _ZoneTMSmoothSpec(
        blade_verts, fixed_verts, hub_verts, shroud_verts, inlet_verts, outlet_verts,
        per_pairs, n_blades, Ref{Any}(nothing)
    )
end

"""
    ConformalTMSmoother{T <: AbstractFloat}

Matrix-free 3D corner target-matrix mean-ratio smoother operating on a cached
[`ConformalFlowpathChart`](@ref).

The online solve executes three parameter-free phases:
1. Monotone determinant-regularized 3D untangling (only when `min τ ≤ 0`),
2. Colored local block-coordinate Newton sweeps with span coordinate `η` fixed to preserve
   exact boundary-layer spacing at the endwalls, and
3. Block-Jacobi-preconditioned L-BFGS on `(σ, θ)` with strict positivity barrier.

# References
- Knupp, P. M. (2012). *Eng. Comput.*, 28(4), 419-429.
- Garanzha, V. A., & Kaporin, I. E. (1999). *Comput. Math. Math. Phys.*, 39(9), 1426-1440.
- Freitag, L. A., & Knupp, P. M. (2002). *Int. J. Numer. Methods Eng.*, 53(6), 1377-1391.
"""
struct ConformalTMSmoother{T <: AbstractFloat}
    chart::ConformalFlowpathChart{T}
    topo::_ConformalZoneTopology{T}
    n_local_sweeps::Int
    max_lbfgs_iters::Int
    m_hist::Int
end

function _zone_bbox_scale(X::AbstractMatrix{T})::T where {T <: AbstractFloat}
    isempty(X) && return one(T)
    mn1, mx1 = T(Inf), T(-Inf)
    mn2, mx2 = T(Inf), T(-Inf)
    mn3, mx3 = T(Inf), T(-Inf)
    @inbounds for j in axes(X, 2)
        x, y, z = X[1, j], X[2, j], X[3, j]
        x < mn1 && (mn1 = x)
        x > mx1 && (mx1 = x)
        y < mn2 && (mn2 = y)
        y > mx2 && (mx2 = y)
        z < mn3 && (mn3 = z)
        z > mx3 && (mx3 = z)
    end
    return max(sqrt((mx1 - mn1)^2 + (mx2 - mn2)^2 + (mx3 - mn3)^2), one(T))
end

function _build_periodic_alias_map(
        X_vol0::AbstractMatrix{T},
        per_pairs::AbstractVector{<:Tuple{<:AbstractVector{Int}, <:AbstractVector{Int}}},
        n_blades::Int,
        orig::SVector{3, T},
        e1::SVector{3, T},
        e2::SVector{3, T},
        e3::SVector{3, T}
)::Vector{Int} where {T <: AbstractFloat}
    nv = size(X_vol0, 2)
    canon = collect(1:nv)
    (n_blades >= 2 && !isempty(per_pairs)) || return canon
    dth = T(2) * T(pi) / T(n_blades)
    tol_per = T(1.0e-6) * _zone_bbox_scale(X_vol0)

    for (per_low, per_high) in per_pairs
        (isempty(per_low) || isempty(per_high)) && continue
        pts_l = SVector{3, T}[SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v])
                              for v in per_low]
        tree_l = build_point_tree(pts_l)
        best_sgn = one(T)
        best_err = T(Inf)
        n_probe = min(20, length(per_high))
        for sgn in (one(T), -one(T))
            mx = zero(T)
            for k in 1:n_probe
                v = per_high[k]
                x = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v])
                zz, rr, tt = _cf_to_cyl(x, orig, e1, e2, e3)
                _, d = nearest_point(tree_l, pts_l, _cf_from_cyl(
                    zz, rr, tt + sgn * dth, orig, e1, e2, e3))
                mx = max(mx, d)
            end
            if mx < best_err
                best_err = mx
                best_sgn = sgn
            end
        end
        # Skip non-matching periodic pairs rather than corrupting topology
        best_err <= tol_per || continue
        for vh in per_high
            x = SVector{3, T}(X_vol0[1, vh], X_vol0[2, vh], X_vol0[3, vh])
            zz, rr, tt = _cf_to_cyl(x, orig, e1, e2, e3)
            k, d = nearest_point(tree_l, pts_l, _cf_from_cyl(
                zz, rr, tt + best_sgn * dth, orig, e1, e2, e3))
            if d <= tol_per
                canon[vh] = per_low[k]
            end
        end
    end
    # Flatten chains in case pairs share corner vertices
    for v in 1:nv
        r = canon[v]
        while canon[r] != r
            r = canon[r]
        end
        canon[v] = r
    end
    return canon
end

function _build_conformal_topology(
        zone::UnstructuredZone{T},
        chart::ConformalFlowpathChart{T},
        canon::Vector{Int},
        blade_verts::AbstractVector{Int},
        fixed_verts::AbstractVector{Int},
        hub_verts::AbstractVector{Int},
        shroud_verts::AbstractVector{Int},
        inlet_verts::AbstractVector{Int},
        outlet_verts::AbstractVector{Int}
)::_ConformalZoneTopology{T} where {T <: AbstractFloat}
    nv = length(chart.sig0)
    is_canon = falses(nv)
    @inbounds for v in 1:nv
        is_canon[canon[v]] = true
    end
    v2c = zeros(Int, nv)
    nc = 0
    @inbounds for v in 1:nv
        if is_canon[v]
            nc += 1
            v2c[v] = nc
        end
    end
    @inbounds for v in 1:nv
        v2c[v] = v2c[canon[v]]
    end

    mask_3d = fill(3, nc)
    mask_fixed_eta = fill(2, nc)
    for v in hub_verts
        c = v2c[v]
        mask_3d[c] = min(mask_3d[c], 2)
        mask_fixed_eta[c] = min(mask_fixed_eta[c], 2)
    end
    for v in shroud_verts
        c = v2c[v]
        mask_3d[c] = min(mask_3d[c], 2)
        mask_fixed_eta[c] = min(mask_fixed_eta[c], 2)
    end
    # Lock axisymmetric mixing planes so Stage 1+2 Nyquist swirl remains exact and smooth
    for v in inlet_verts
        c = v2c[v]
        mask_3d[c] = 0
        mask_fixed_eta[c] = 0
    end
    for v in outlet_verts
        c = v2c[v]
        mask_3d[c] = 0
        mask_fixed_eta[c] = 0
    end
    for v in fixed_verts
        c = v2c[v]
        mask_3d[c] = 0
        mask_fixed_eta[c] = 0
    end
    for v in blade_verts
        c = v2c[v]
        mask_3d[c] = 0
        mask_fixed_eta[c] = 0
    end

    ncell = n_cells(zone)
    tot_c = 0
    @inbounds for e in 1:ncell
        ct = zone.cell_types[e]
        tot_c += ct == CGNS_HEXA_8 ? 8 : ct == CGNS_PENTA_6 ? 6 : 4
    end

    v_raw = Matrix{Int}(undef, 4, tot_c)
    Winv = Vector{SMatrix{3, 3, T, 9}}(undef, tot_c)
    E0 = Vector{SMatrix{3, 3, T, 9}}(undef, tot_c)
    wt = Vector{T}(undef, tot_c)
    inc_cnt = zeros(Int, nc)
    cell_adj = [Int[] for _ in 1:nc]
    c_free = Int[]

    sig0, th0, eta0 = chart.sig0, chart.th0, chart.eta0
    cid = 0
    for e in 1:ncell
        ct = zone.cell_types[e]
        cv = cell_vertices(zone, e)
        ctuples = ct == CGNS_HEXA_8 ? _TM_HEX_CORNERS :
                  ct == CGNS_PENTA_6 ? _TM_PEN_CORNERS :
                  ct == CGNS_PYRA_5 ? _TM_PYR_CORNERS : _TM_TET_CORNERS
        w_e = one(T) / T(length(ctuples))
        empty!(c_free)
        for v in cv
            cc = v2c[v]
            if mask_3d[cc] > 0 && !(cc in c_free)
                push!(c_free, cc)
            end
        end
        for i in 1:length(c_free), j in (i + 1):length(c_free)

            a, b = c_free[i], c_free[j]
            push!(cell_adj[a], b)
            push!(cell_adj[b], a)
        end
        for tup in ctuples
            cid += 1
            @inbounds begin
                v0, v1, v2, v3 = cv[tup[1]], cv[tup[2]], cv[tup[3]], cv[tup[4]]
                v_raw[1, cid] = v0
                v_raw[2, cid] = v1
                v_raw[3, cid] = v2
                v_raw[4, cid] = v3
                t0 = th0[v0]
                e1v = SVector{3, T}(sig0[v1] - sig0[v0], _cf_wrap_diff(th0[v1], t0), eta0[v1] -
                                                                                     eta0[v0])
                e2v = SVector{3, T}(sig0[v2] - sig0[v0], _cf_wrap_diff(th0[v2], t0), eta0[v2] -
                                                                                     eta0[v0])
                e3v = SVector{3, T}(sig0[v3] - sig0[v0], _cf_wrap_diff(th0[v3], t0), eta0[v3] -
                                                                                     eta0[v0])
                W = SMatrix{3, 3, T, 9}(
                    e1v[1], e1v[2], e1v[3], e2v[1], e2v[2], e2v[3], e3v[1], e3v[2], e3v[3]
                )
                E0[cid] = W
                s0_c = T(0.25) * (
                    chart.s0_vert[v0] + chart.s0_vert[v1] +
                    chart.s0_vert[v2] + chart.s0_vert[v3]
                )
                W_g = _tm_apply_eg_left(s0_c, W)
                if abs(det(W_g)) > T(1.0e-30)
                    Winv[cid] = inv(W_g)
                    wt[cid] = w_e
                else
                    Winv[cid] = SMatrix{3, 3, T, 9}(I)
                    wt[cid] = zero(T)
                end
                for p in 1:4
                    inc_cnt[v2c[v_raw[p, cid]]] += 1
                end
            end
        end
    end

    inc_ptr = Vector{Int}(undef, nc + 1)
    inc_ptr[1] = 1
    @inbounds for c in 1:nc
        inc_ptr[c + 1] = inc_ptr[c] + inc_cnt[c]
    end
    cur = copy(inc_ptr)
    inc_cid = Vector{Int}(undef, tot_c * 4)
    inc_pos = Vector{Int}(undef, tot_c * 4)
    @inbounds for k in 1:tot_c, p in 1:4

        cc = v2c[v_raw[p, k]]
        idx = cur[cc]
        inc_cid[idx] = k
        inc_pos[idx] = p
        cur[cc] = idx + 1
    end

    # Deduplicate adjacency lists before greedy vertex coloring
    for c in 1:nc
        if length(cell_adj[c]) > 1
            sort!(cell_adj[c])
            unique!(cell_adj[c])
        end
    end

    color_of = zeros(Int, nc)
    max_col = 0
    used = Int[]
    for c in 1:nc
        mask_3d[c] == 0 && continue
        empty!(used)
        for nb in cell_adj[c]
            cn = color_of[nb]
            cn > 0 && push!(used, cn)
        end
        col = 1
        while col in used
            col += 1
        end
        color_of[c] = col
        col > max_col && (max_col = col)
    end
    colors = [Int[] for _ in 1:max_col]
    for c in 1:nc
        col = color_of[c]
        col > 0 && push!(colors[col], c)
    end

    return _ConformalZoneTopology{T}(
        tot_c, nc, canon, v2c, is_canon, v_raw,
        inc_ptr, inc_cid, inc_pos, Winv, E0, wt,
        colors, mask_3d, mask_fixed_eta
    )
end

"""
    build_conformal_tm_smoother(zone, X_vol0, blk0, cs, blade_verts, hub_verts, shroud_verts;
                                fixed_verts=Int[], inlet_verts=Int[], outlet_verts=Int[],
                                per_low_verts=Int[], per_high_verts=Int[],
                                per_pairs=Tuple{Vector{Int}, Vector{Int}}[],
                                n_blades=0, n_local_sweeps=5, max_lbfgs_iters=30,
                                m_hist=10, threaded=true) -> Union{Nothing, ConformalTMSmoother{T}}

Construct and cache a [`ConformalTMSmoother`](@ref) for a cylindrical turbomachinery zone.
Returns `nothing` if `blk0` does not enclose all vertices of `zone`.
"""
function build_conformal_tm_smoother(
        zone::UnstructuredZone{T},
        X_vol0::AbstractMatrix{T},
        blk0::BSplineFFD{2, T},
        cs::CylindricalCoordSystem,
        blade_verts::AbstractVector{Int},
        hub_verts::AbstractVector{Int},
        shroud_verts::AbstractVector{Int};
        fixed_verts::AbstractVector{Int} = Int[],
        inlet_verts::AbstractVector{Int} = Int[],
        outlet_verts::AbstractVector{Int} = Int[],
        per_low_verts::AbstractVector{Int} = Int[],
        per_high_verts::AbstractVector{Int} = Int[],
        per_pairs::Vector{Tuple{Vector{Int}, Vector{Int}}} = Tuple{
            Vector{Int}, Vector{Int}}[],
        n_blades::Int = 0,
        n_local_sweeps::Int = 5,
        max_lbfgs_iters::Int = 30,
        m_hist::Int = 10,
        threaded::Bool = true
)::Union{Nothing, ConformalTMSmoother{T}} where {T <: AbstractFloat}
    chart = build_conformal_flowpath_chart(
        X_vol0, blk0, cs, blade_verts, hub_verts, shroud_verts; threaded = threaded
    )
    chart === nothing && return nothing
    all_pairs = if isempty(per_pairs) && !isempty(per_low_verts) && !isempty(per_high_verts)
        Tuple{Vector{Int}, Vector{Int}}[(
            collect(Int, per_low_verts), collect(Int, per_high_verts))]
    else
        per_pairs
    end
    canon = _build_periodic_alias_map(
        X_vol0, all_pairs, n_blades, chart.orig, chart.e1, chart.e2, chart.e3
    )
    topo = _build_conformal_topology(
        zone, chart, canon, blade_verts, fixed_verts, hub_verts, shroud_verts,
        inlet_verts, outlet_verts
    )
    return ConformalTMSmoother{T}(chart, topo, n_local_sweeps, max_lbfgs_iters, m_hist)
end
