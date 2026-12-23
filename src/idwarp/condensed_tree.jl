# Unit directions for spherical-mean error-sphere calibration (zero allocations).
# 2D: 12 uniformly spaced points on the unit circle.
const _SPHERE_DIRS_2D = ntuple(
    k -> SVector{2, Float64}(
        cos(2.0 * pi * (k - 1) / 12.0),
        sin(2.0 * pi * (k - 1) / 12.0)
    ),
    12
)

# 3D: 20 unit vertices of a regular dodecahedron (8 cube corners + 12 cyclic permutations
# of (0, +-phi, +-1/phi) / sqrt(3), where phi = (1 + sqrt(5)) / 2; Secco et al., 2021).
const _DODEC_PHI = 0.5 * (1.0 + sqrt(5.0))
const _DODEC_A = 1.0 / sqrt(3.0)
const _DODEC_B = _DODEC_PHI / sqrt(3.0)
const _DODEC_C = (1.0 / _DODEC_PHI) / sqrt(3.0)
const _SPHERE_DIRS_3D = (
    SVector(_DODEC_A, _DODEC_A, _DODEC_A),
    SVector(-_DODEC_A, _DODEC_A, _DODEC_A),
    SVector(_DODEC_A, -_DODEC_A, _DODEC_A),
    SVector(-_DODEC_A, -_DODEC_A, _DODEC_A),
    SVector(_DODEC_A, _DODEC_A, -_DODEC_A),
    SVector(-_DODEC_A, _DODEC_A, -_DODEC_A),
    SVector(_DODEC_A, -_DODEC_A, -_DODEC_A),
    SVector(-_DODEC_A, -_DODEC_A, -_DODEC_A),
    SVector(0.0, _DODEC_B, _DODEC_C),
    SVector(0.0, -_DODEC_B, _DODEC_C),
    SVector(0.0, _DODEC_B, -_DODEC_C),
    SVector(0.0, -_DODEC_B, -_DODEC_C),
    SVector(_DODEC_C, 0.0, _DODEC_B),
    SVector(-_DODEC_C, 0.0, _DODEC_B),
    SVector(_DODEC_C, 0.0, -_DODEC_B),
    SVector(-_DODEC_C, 0.0, -_DODEC_B),
    SVector(_DODEC_B, _DODEC_C, 0.0),
    SVector(-_DODEC_B, _DODEC_C, 0.0),
    SVector(_DODEC_B, -_DODEC_C, 0.0),
    SVector(-_DODEC_B, -_DODEC_C, 0.0)
)

const _BRACKET_SCALES = (
    1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 24.0, 32.0,
    48.0, 64.0, 96.0, 128.0, 256.0, 512.0, 1024.0
)

@inline _sphere_dirs(::Val{2}) = _SPHERE_DIRS_2D
@inline _sphere_dirs(::Val{3}) = _SPHERE_DIRS_3D

@inline function _node_radius_sq(
        pts::Vector{SVector{Dim, T}},
        perm::Vector{Int},
        s::Int,
        e::Int,
        c::SVector{Dim, T}
)::T where {Dim, T <: AbstractFloat}
    r2 = zero(T)
    @inbounds for idx in s:e
        diff = pts[perm[idx]] - c
        d2 = dot(diff, diff)
        d2 > r2 && (r2 = d2)
    end
    return r2
end

function _calibrate_rcut_sq(
        pts::Vector{SVector{Dim, T}},
        area0::Vector{T},
        perm::Vector{Int},
        s::Int,
        e::Int,
        c::SVector{Dim, T},
        a_sum::T,
        L_def::T,
        alpha::T,
        a_exp::T,
        b_exp::T,
        error_tol::T,
        pushup_mode::Symbol
)::T where {Dim, T <: AbstractFloat}
    error_tol <= zero(T) && return T(Inf)
    s == e && return T(Inf)
    r_node = sqrt(_node_radius_sq(pts, perm, s, e, c))
    r_node <= floatmin(T) && return T(Inf)

    # Evaluate exact vs lumped inverse-distance sum on test spheres centered at `c`
    # using the spherical mean relative error over regular dodecahedron/circle samples.
    n_leaf = e - s + 1
    weighted = pushup_mode == :area_weighted
    w_mass = weighted ? a_sum : T(n_leaf)
    w_mass <= zero(T) && return T(Inf)
    dirs = _sphere_dirs(Val(Dim))

    function mean_rel_err(radius::T)::T
        err_sum = zero(T)
        n_valid = 0
        for dir in dirs
            q = c + radius * SVector{Dim, T}(dir)
            diff_c = q - c
            dc2 = dot(diff_c, diff_c)
            dc2 <= zero(T) && return T(Inf)
            w_lump = w_mass * idw_distance_weight(dc2, L_def, alpha, a_exp, b_exp)
            w_exact = zero(T)
            @inbounds for idx in s:e
                pidx = perm[idx]
                dp = q - pts[pidx]
                dp2 = dot(dp, dp)
                dp2 <= zero(T) && return T(Inf)
                wt = weighted ? area0[pidx] : one(T)
                w_exact += wt * idw_distance_weight(dp2, L_def, alpha, a_exp, b_exp)
            end
            w_exact <= zero(T) && continue
            err_sum += abs(w_exact - w_lump) / w_exact
            n_valid += 1
        end
        return n_valid > 0 ? (err_sum / T(n_valid)) : T(Inf)
    end

    # Fast geometric shell bracketing followed by 6-step bisection refinement.
    r_lo = r_node * T(1.01)
    r_hi = zero(T)
    found = false
    hit_first = false
    for (k, scale) in enumerate(_BRACKET_SCALES)
        r_try = r_node * T(scale)
        if mean_rel_err(r_try) <= error_tol
            r_hi = r_try
            found = true
            hit_first = (k == 1)
            break
        end
        r_lo = r_try
    end
    found || return T(Inf)
    if hit_first && mean_rel_err(r_lo) <= error_tol
        return r_lo * r_lo
    end

    for _ in 1:6
        r_mid = T(0.5) * (r_lo + r_hi)
        if mean_rel_err(r_mid) <= error_tol
            r_hi = r_mid
        else
            r_lo = r_mid
        end
    end
    return r_hi * r_hi
end

"""
    build_idwarp_topology(x_surf0, area0, surface_to_vol_idx, n_vol; options, symmetry) -> IDWarpTopology

Construct the immutable (`Const`) spatial hierarchy and calibrated error-sphere cutoff radii
for inverse-distance weighted volume deformation (Secco et al., 2021).

Uses preorder node numbering (`parent < left < right`) from [`build_point_tree`](@ref) so
bottom-up pushup traversals execute iteratively without recursion. Setting
`options.error_tol == 0` forces exact descent to all leaves (`tree_rcut_sq .= Inf`).
"""
function build_idwarp_topology(
        x_surf0::AbstractMatrix{T},
        area0::AbstractVector{T},
        surface_to_vol_idx::AbstractVector{Int},
        n_vol::Int;
        options::IDWarpOptions = IDWarpOptions(),
        symmetry::G = NoSymmetry{size(x_surf0, 1)}()
)::IDWarpTopology{
        size(x_surf0, 1), T, G} where {T <: AbstractFloat, G <: AbstractSymmetryGroup}
    dim, n_surf = size(x_surf0)
    (dim == 2 || dim == 3) ||
        throw(ArgumentError("`x_surf0` must have 2 or 3 rows, got $dim."))
    n_surf >= 1 || throw(ArgumentError("`x_surf0` must contain at least one surface node."))
    length(area0) == n_surf ||
        throw(ArgumentError("`area0` length ($(length(area0))) must match surface nodes ($n_surf)."))
    length(surface_to_vol_idx) == n_surf ||
        throw(ArgumentError("`surface_to_vol_idx` length must match surface nodes ($n_surf)."))
    n_vol >= 0 || throw(ArgumentError("`n_vol` must be >= 0, got $n_vol."))

    xs_mat = Matrix{T}(x_surf0)
    a_vec = Vector{T}(area0)
    s2v = Vector{Int}(surface_to_vol_idx)
    v2s = zeros(Int, n_vol)
    @inbounds for s in 1:n_surf
        vi = s2v[s]
        if 1 <= vi <= n_vol
            v2s[vi] = s
        end
    end

    pts = Vector{SVector{dim, T}}(undef, n_surf)
    @inbounds for i in 1:n_surf
        pts[i] = SVector{dim, T}(ntuple(d -> xs_mat[d, i], Val(dim)))
    end
    tree = build_point_tree(pts; leaf_size = options.leaf_size)
    n_nodes = n_tree_nodes(tree)

    tree_area = zeros(T, n_nodes)
    tree_count = zeros(Int, n_nodes)
    tree_centroid = Vector{SVector{dim, T}}(undef, n_nodes)
    tree_rcut_sq = zeros(T, n_nodes)

    L_def = compute_l_def(xs_mat; factor = options.l_def_factor)
    a_exp = T(options.a_exp)
    b_exp = T(options.b_exp)
    alpha = T(options.alpha)
    error_tol = T(options.error_tol)
    mode = options.pushup_mode
    weighted = mode == :area_weighted

    # Precompute node radii and leaf spans for each tree node during a bottom-up sweep.
    sub_start = Vector{Int}(undef, n_nodes)
    sub_end = Vector{Int}(undef, n_nodes)

    @inbounds for nid in n_nodes:-1:1
        l = tree.left[nid]
        if l == 0
            s = tree.start_idx[nid]
            e = tree.end_idx[nid]
            sub_start[nid] = s
            sub_end[nid] = e
            a_sum = zero(T)
            c_acc = zero(SVector{dim, T})
            for idx in s:e
                pidx = tree.perm[idx]
                w = weighted ? a_vec[pidx] : one(T)
                a_sum += a_vec[pidx]
                c_acc += w * pts[pidx]
            end
            denom = weighted ? a_sum : T(e - s + 1)
            c = denom > zero(T) ? (c_acc / denom) : pts[tree.perm[s]]
            tree_area[nid] = a_sum
            tree_count[nid] = e - s + 1
            tree_centroid[nid] = c
        else
            r = tree.right[nid]
            s = sub_start[l]
            e = sub_end[r]
            sub_start[nid] = s
            sub_end[nid] = e
            a_l = tree_area[l]
            a_r = tree_area[r]
            a_sum = a_l + a_r
            n_l = tree_count[l]
            n_r = tree_count[r]
            if weighted && a_sum > zero(T)
                c = (a_l * tree_centroid[l] + a_r * tree_centroid[r]) / a_sum
            else
                c = (T(n_l) * tree_centroid[l] + T(n_r) * tree_centroid[r]) / T(n_l + n_r)
            end
            tree_area[nid] = a_sum
            tree_count[nid] = n_l + n_r
            tree_centroid[nid] = c
        end
    end

    # Calibrate node error-sphere cutoff radii in parallel (pure read-only geometry).
    if Threads.nthreads() > 1 && n_nodes >= 64
        Threads.@threads :dynamic for nid in 1:n_nodes
            @inbounds tree_rcut_sq[nid] = _calibrate_rcut_sq(
                pts, a_vec, tree.perm, sub_start[nid], sub_end[nid],
                tree_centroid[nid], tree_area[nid],
                L_def, alpha, a_exp, b_exp, error_tol, mode
            )
        end
    else
        @inbounds for nid in 1:n_nodes
            tree_rcut_sq[nid] = _calibrate_rcut_sq(
                pts, a_vec, tree.perm, sub_start[nid], sub_end[nid],
                tree_centroid[nid], tree_area[nid],
                L_def, alpha, a_exp, b_exp, error_tol, mode
            )
        end
    end

    return IDWarpTopology{dim, T, G}(
        xs_mat, a_vec, tree, tree_area, tree_count, tree_centroid, tree_rcut_sq,
        s2v, v2s, L_def, a_exp, b_exp, alpha, mode, options.n_chunks, symmetry
    )
end

"""
    pushup_condensed_tree!(M_tree, b_tree, M_surf, b_surf, topo)

Perform a recursion-free preorder bottom-up aggregation (`nid = n_nodes:-1:1`) of per-node
local rigid-transform moments `(M_surf, b_surf)` into `(M_tree, b_tree)`.

Supports `:area_weighted` and `:unweighted` aggregation modes configured in `topo`.
Zero heap allocations and natively Enzyme Forward/Reverse differentiable.
"""
function pushup_condensed_tree!(
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        topo::IDWarpTopology{Dim, T}
) where {Dim, T <: AbstractFloat, D2}
    tree = topo.tree
    n_nodes = n_tree_nodes(tree)
    weighted = topo.pushup_mode == :area_weighted
    area0 = topo.area0
    tree_area = topo.tree_area
    tree_count = topo.tree_count
    perm = tree.perm
    left = tree.left
    right = tree.right
    sidx = tree.start_idx
    eidx = tree.end_idx

    zM = zero(SMatrix{Dim, Dim, T, D2})
    zb = zero(SVector{Dim, T})

    @inbounds for nid in n_nodes:-1:1
        l = left[nid]
        if l == 0
            s = sidx[nid]
            e = eidx[nid]
            m_acc = zM
            b_acc = zb
            if weighted
                for idx in s:e
                    pidx = perm[idx]
                    w = area0[pidx]
                    m_acc += w * M_surf[pidx]
                    b_acc += w * b_surf[pidx]
                end
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    M_tree[nid] = m_acc * inv_d
                    b_tree[nid] = b_acc * inv_d
                else
                    M_tree[nid] = zM
                    b_tree[nid] = zb
                end
            else
                for idx in s:e
                    pidx = perm[idx]
                    m_acc += M_surf[pidx]
                    b_acc += b_surf[pidx]
                end
                inv_n = one(T) / T(e - s + 1)
                M_tree[nid] = m_acc * inv_n
                b_tree[nid] = b_acc * inv_n
            end
        else
            r = right[nid]
            if weighted
                denom = tree_area[nid]
                if denom > zero(T)
                    inv_d = one(T) / denom
                    wl = tree_area[l] * inv_d
                    wr = tree_area[r] * inv_d
                    M_tree[nid] = wl * M_tree[l] + wr * M_tree[r]
                    b_tree[nid] = wl * b_tree[l] + wr * b_tree[r]
                else
                    M_tree[nid] = zM
                    b_tree[nid] = zb
                end
            else
                inv_n = one(T) / T(tree_count[nid])
                wl = T(tree_count[l]) * inv_n
                wr = T(tree_count[r]) * inv_n
                M_tree[nid] = wl * M_tree[l] + wr * M_tree[r]
                b_tree[nid] = wl * b_tree[l] + wr * b_tree[r]
            end
        end
    end
    return nothing
end
