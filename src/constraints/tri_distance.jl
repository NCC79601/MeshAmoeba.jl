function _build_tri_bvh(
        X::AbstractMatrix{T}, tris::AbstractMatrix{Int};
        leaf_size::Int = 8
)::FlatAABBTree{3, T} where {T <: AbstractFloat}
    n_t = size(tris, 2)
    mins = Vector{SVector{3, T}}(undef, n_t)
    maxs = Vector{SVector{3, T}}(undef, n_t)
    cents = Vector{SVector{3, T}}(undef, n_t)
    inv3 = one(T) / T(3)
    @inbounds for f in 1:n_t
        p1, p2, p3 = _tcol3(X, tris[1, f]), _tcol3(X, tris[2, f]), _tcol3(X, tris[3, f])
        mins[f] = min.(p1, min.(p2, p3))
        maxs[f] = max.(p1, max.(p2, p3))
        cents[f] = (p1 + p2 + p3) * inv3
    end
    return build_aabb_tree(mins, maxs, cents; leaf_size = leaf_size)
end

function _dual_bvh_min_dist_sq(
        bvh_a::FlatAABBTree{3, T}, X_a::AbstractMatrix{T}, tris_a::AbstractMatrix{Int},
        bvh_b::FlatAABBTree{3, T}, X_b::Matrix{T}, tris_b::Matrix{Int}
)::T where {T <: AbstractFloat}
    best = typemax(T)
    (n_tree_nodes(bvh_a) == 0 || n_tree_nodes(bvh_b) == 0) && return best
    stack = Tuple{Int, Int}[(1, 1)]
    @inbounds while !isempty(stack)
        na, nb = pop!(stack)
        d2b = aabb_dist_sq(bvh_a.bmin[na], bvh_a.bmax[na], bvh_b.bmin[nb], bvh_b.bmax[nb])
        d2b >= best && continue
        la, lb = bvh_a.left[na], bvh_b.left[nb]
        if la == 0 && lb == 0
            for ia in bvh_a.start_idx[na]:bvh_a.end_idx[na]
                fa = bvh_a.perm[ia]
                a1, a2, a3 = _tcol3(X_a, tris_a[1, fa]), _tcol3(X_a, tris_a[2, fa]),
                _tcol3(X_a, tris_a[3, fa])
                for ib in bvh_b.start_idx[nb]:bvh_b.end_idx[nb]
                    fb = bvh_b.perm[ib]
                    b1, b2, b3 = _tcol3(X_b, tris_b[1, fb]), _tcol3(X_b, tris_b[2, fb]),
                    _tcol3(X_b, tris_b[3, fb])
                    m = minimum(tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3))
                    m < best && (best = m)
                end
            end
        elseif lb == 0 || (la != 0 &&
                sum(bvh_a.bmax[na] - bvh_a.bmin[na]) >=
                sum(bvh_b.bmax[nb] - bvh_b.bmin[nb]))
            ra = bvh_a.right[na]
            dl = aabb_dist_sq(bvh_a.bmin[la], bvh_a.bmax[la], bvh_b.bmin[nb], bvh_b.bmax[nb])
            dr = aabb_dist_sq(bvh_a.bmin[ra], bvh_a.bmax[ra], bvh_b.bmin[nb], bvh_b.bmax[nb])
            if dl <= dr
                dr < best && push!(stack, (ra, nb))
                dl < best && push!(stack, (la, nb))
            else
                dl < best && push!(stack, (la, nb))
                dr < best && push!(stack, (ra, nb))
            end
        else
            rb = bvh_b.right[nb]
            dl = aabb_dist_sq(bvh_a.bmin[na], bvh_a.bmax[na], bvh_b.bmin[lb], bvh_b.bmax[lb])
            dr = aabb_dist_sq(bvh_a.bmin[na], bvh_a.bmax[na], bvh_b.bmin[rb], bvh_b.bmax[rb])
            if dl <= dr
                dr < best && push!(stack, (na, rb))
                dl < best && push!(stack, (na, lb))
            else
                dl < best && push!(stack, (na, lb))
                dr < best && push!(stack, (na, rb))
            end
        end
    end
    return best
end

function _dual_bvh_collect_near_pairs(
        bvh_a::FlatAABBTree{3, T}, bvh_b::FlatAABBTree{3, T},
        cutoff_sq::T
)::Vector{Tuple{Int, Int}} where {T <: AbstractFloat}
    pairs = Tuple{Int, Int}[]
    (n_tree_nodes(bvh_a) == 0 || n_tree_nodes(bvh_b) == 0) && return pairs
    stack = Tuple{Int, Int}[(1, 1)]
    @inbounds while !isempty(stack)
        na, nb = pop!(stack)
        aabb_dist_sq(bvh_a.bmin[na], bvh_a.bmax[na], bvh_b.bmin[nb], bvh_b.bmax[nb]) >
        cutoff_sq && continue
        la, lb = bvh_a.left[na], bvh_b.left[nb]
        if la == 0 && lb == 0
            for ia in bvh_a.start_idx[na]:bvh_a.end_idx[na],
                ib in bvh_b.start_idx[nb]:bvh_b.end_idx[nb]

                push!(pairs, (bvh_a.perm[ia], bvh_b.perm[ib]))
            end
        elseif lb == 0 || (la != 0 &&
                sum(bvh_a.bmax[na] - bvh_a.bmin[na]) >=
                sum(bvh_b.bmax[nb] - bvh_b.bmin[nb]))
            push!(stack, (bvh_a.right[na], nb))
            push!(stack, (la, nb))
        else
            push!(stack, (na, bvh_b.right[nb]))
            push!(stack, (na, lb))
        end
    end
    return pairs
end

@inline function _ks_norm_shift(
        tris_a::AbstractMatrix{Int}, tris_b::Matrix{Int}, rho::T, normalize_ks::Bool
)::T where {T <: AbstractFloat}
    normalize_ks || return zero(T)
    return (log(T(15)) + log(T(size(tris_a, 2))) + log(T(size(tris_b, 2)))) / rho
end

function _ks_sum_exp_chunk(
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        X_a::AbstractMatrix{T}, tris_a::AbstractMatrix{Int},
        X_b::Matrix{T}, tris_b::Matrix{Int},
        d_min::T, rho::T, tol_sq::T
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        a1, a2, a3 = _tcol3(X_a, tris_a[1, fa]), _tcol3(X_a, tris_a[2, fa]),
        _tcol3(X_a, tris_a[3, fa])
        b1, b2, b3 = _tcol3(X_b, tris_b[1, fb]), _tcol3(X_b, tris_b[2, fb]),
        _tcol3(X_b, tris_b[3, fb])
        dists = tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3)
        for k in 1:15
            dk = dists[k] > tol_sq ? sqrt(dists[k]) : zero(T)
            acc += exp(rho * (d_min - dk))
        end
    end
    return acc
end

function _ks_clearance_state(
        X_a::AbstractMatrix{T}, tris_a::AbstractMatrix{Int},
        X_b::Matrix{T}, tris_b::Matrix{Int}, bvh_b::FlatAABBTree{3, T},
        rho::T, threaded::Bool
)::Tuple{Vector{Tuple{Int, Int}}, T, T} where {T <: AbstractFloat}
    if size(tris_a, 2) == 0 || size(tris_b, 2) == 0 || n_tree_nodes(bvh_b) == 0
        return (Tuple{Int, Int}[], typemax(T), zero(T))
    end
    bvh_a = _build_tri_bvh(X_a, tris_a)
    tol_sq = floatmin(T)
    d_min_sq = _dual_bvh_min_dist_sq(bvh_a, X_a, tris_a, bvh_b, X_b, tris_b)
    d_min = d_min_sq > tol_sq ? sqrt(d_min_sq) : zero(T)
    cutoff_sq = if rho <= floatmin(T)
        typemax(T)
    else
        cut = d_min + T(40) / rho
        cut > sqrt(typemax(T)) * T(0.5) ? typemax(T) : max(d_min_sq, cut * cut)
    end
    pairs = _dual_bvh_collect_near_pairs(bvh_a, bvh_b, cutoff_sq)
    np = length(pairs)
    if threaded && np >= 4096 && Threads.nthreads() > 1
        n_chunks = min(Threads.nthreads(), cld(np, 2048))
        chunk_sz = cld(np, n_chunks)
        partials = zeros(T, n_chunks)
        Threads.@threads :static for tid in 1:n_chunks
            lo = (tid - 1) * chunk_sz + 1
            hi = min(tid * chunk_sz, np)
            if lo <= hi
                partials[tid] = _ks_sum_exp_chunk(
                    pairs, lo, hi, X_a, tris_a, X_b, tris_b, d_min, rho, tol_sq
                )
            end
        end
        sum_exp = zero(T)
        @inbounds for tid in 1:n_chunks
            sum_exp += partials[tid]
        end
    else
        sum_exp = _ks_sum_exp_chunk(
            pairs, 1, np, X_a, tris_a, X_b, tris_b, d_min, rho, tol_sq
        )
    end
    return (pairs, d_min, sum_exp)
end

@inline function _add_col3!(dX::AbstractMatrix{T}, idx::Int, g::SVector{3, T}) where {T}
    @inbounds begin
        dX[1, idx] += g[1]
        dX[2, idx] += g[2]
        dX[3, idx] += g[3]
    end
    return nothing
end

# Accumulate exact analytical forward JVP or reverse VJP of the 15 terms for one pair.
@inline function _pair_15_deriv!(
        fwd_acc::Base.RefValue{T}, dX_a::AbstractMatrix{T},
        X_a::AbstractMatrix{T}, tris_a::AbstractMatrix{Int}, fa::Int,
        X_b::Matrix{T}, tris_b::Matrix{Int}, fb::Int,
        d_min::T, inv_sum::T, rho::T, scale::T, ::Val{IsFwd}
) where {T <: AbstractFloat, IsFwd}
    tol_sq = floatmin(T)
    @inbounds begin
        ia1, ia2, ia3 = tris_a[1, fa], tris_a[2, fa], tris_a[3, fa]
        a1, a2, a3 = _tcol3(X_a, ia1), _tcol3(X_a, ia2), _tcol3(X_a, ia3)
        b1, b2, b3 = _tcol3(X_b, tris_b[1, fb]), _tcol3(X_b, tris_b[2, fb]),
        _tcol3(X_b, tris_b[3, fb])
        da1 = _tcol3(dX_a, ia1)
        da2 = _tcol3(dX_a, ia2)
        da3 = _tcol3(dX_a, ia3)
        # 3 vertices of T_a -> T_b
        for (ia, ai, dai) in ((ia1, a1, da1), (ia2, a2, da2), (ia3, a3, da3))
            d2, w1, w2, w3 = point_triangle_closest(ai, b1, b2, b3)
            d2 <= tol_sq && continue
            d = sqrt(d2)
            coeff = -scale * exp(rho * (d_min - d)) * inv_sum
            u = (ai - (w1 * b1 + w2 * b2 + w3 * b3)) / d
            IsFwd ? (fwd_acc[] += coeff * dot(u, dai)) : _add_col3!(dX_a, ia, coeff * u)
        end
        # 3 vertices of T_b -> T_a
        for bj in (b1, b2, b3)
            d2, w1, w2, w3 = point_triangle_closest(bj, a1, a2, a3)
            d2 <= tol_sq && continue
            d = sqrt(d2)
            coeff = -scale * exp(rho * (d_min - d)) * inv_sum
            u = (bj - (w1 * a1 + w2 * a2 + w3 * a3)) / d
            if IsFwd
                fwd_acc[] -= coeff * dot(u, w1 * da1 + w2 * da2 + w3 * da3)
            else
                _add_col3!(dX_a, ia1, (-coeff * w1) * u)
                _add_col3!(dX_a, ia2, (-coeff * w2) * u)
                _add_col3!(dX_a, ia3, (-coeff * w3) * u)
            end
        end
        # 9 edges of T_a <-> T_b
        for (ip, iq, p1, q1, dp1, dq1) in (
            (ia1, ia2, a1, a2, da1, da2),
            (ia2, ia3, a2, a3, da2, da3),
            (ia3, ia1, a3, a1, da3, da1)
        )
            for (p2, q2) in ((b1, b2), (b2, b3), (b3, b1))
                d2, s, t = segment_segment_closest(p1, q1, p2, q2)
                d2 <= tol_sq && continue
                d = sqrt(d2)
                coeff = -scale * exp(rho * (d_min - d)) * inv_sum
                c1 = (one(T) - s) * p1 + s * q1
                c2 = (one(T) - t) * p2 + t * q2
                u = (c1 - c2) / d
                if IsFwd
                    fwd_acc[] += coeff * dot(u, (one(T) - s) * dp1 + s * dq1)
                else
                    _add_col3!(dX_a, ip, (coeff * (one(T) - s)) * u)
                    _add_col3!(dX_a, iq, (coeff * s) * u)
                end
            end
        end
    end
    return nothing
end

function _ks_fwd_chunk(
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        dX_a::AbstractMatrix{T}, X_a::AbstractMatrix{T}, tris_a::AbstractMatrix{Int},
        X_b::Matrix{T}, tris_b::Matrix{Int},
        d_min::T, inv_s::T, rho::T
)::T where {T <: AbstractFloat}
    acc = Ref(zero(T))
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        _pair_15_deriv!(
            acc, dX_a, X_a, tris_a, fa, X_b, tris_b, fb, d_min, inv_s, rho, one(T), Val(true)
        )
    end
    return acc[]
end

function _ks_rev_chunk!(
        dX_out::AbstractMatrix{T},
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        X_snap::Matrix{T}, tris_a::AbstractMatrix{Int},
        X_b::Matrix{T}, tris_b::Matrix{Int},
        d_min::T, inv_s::T, rho::T, scale::T
)::Nothing where {T <: AbstractFloat}
    acc = Ref(zero(T))
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        _pair_15_deriv!(
            acc, dX_out, X_snap, tris_a, fa, X_b, tris_b, fb, d_min, inv_s, rho, scale,
            Val(false)
        )
    end
    return nothing
end

function _eval_clearance_ks_kernel(
        X_surf::AbstractMatrix{T}, tris_cfd::AbstractMatrix{Int},
        obs_coords::Matrix{T}, obs_tris::Matrix{Int}, obs_bvh::FlatAABBTree{3, T},
        d_clear::T, rho::T, threaded::Bool, normalize_ks::Bool
)::T where {T <: AbstractFloat}
    _, d_min, sum_exp = _ks_clearance_state(
        X_surf, tris_cfd, obs_coords, obs_tris, obs_bvh, rho, threaded
    )
    sum_exp > zero(T) || return zero(T)
    return d_clear - d_min + log(sum_exp) / rho -
           _ks_norm_shift(tris_cfd, obs_tris, rho, normalize_ks)
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_eval_clearance_ks_kernel)},
        ::Type{RT},
        X_surf::Annotation{<:AbstractMatrix{T}},
        tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}},
        obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}},
        d_clear::Annotation{T},
        rho::Const{T},
        threaded::Const{Bool},
        normalize_ks::Const{Bool}
) where {RT, T <: AbstractFloat}
    pairs, d_min, sum_exp = _ks_clearance_state(
        X_surf.val, tris_cfd.val, obs_coords.val, obs_tris.val, obs_bvh.val,
        rho.val, threaded.val
    )
    primal = if sum_exp > zero(T)
        d_clear.val - d_min + log(sum_exp) / rho.val -
        _ks_norm_shift(tris_cfd.val, obs_tris.val, rho.val, normalize_ks.val)
    else
        zero(T)
    end
    if !EnzymeRules.needs_shadow(config)
        return EnzymeRules.needs_primal(config) ? primal : nothing
    end
    dval = (sum_exp > zero(T) && !(d_clear isa Const)) ? d_clear.dval : zero(T)
    if sum_exp > zero(T) && !(X_surf isa Const)
        inv_s = one(T) / sum_exp
        np = length(pairs)
        if threaded.val && np >= 4096 && Threads.nthreads() > 1
            n_chunks = min(Threads.nthreads(), cld(np, 2048))
            chunk_sz = cld(np, n_chunks)
            partials = zeros(T, n_chunks)
            dX_v, X_v = X_surf.dval, X_surf.val
            tc, oc, ot, rv = tris_cfd.val, obs_coords.val, obs_tris.val, rho.val
            Threads.@threads :static for tid in 1:n_chunks
                lo = (tid - 1) * chunk_sz + 1
                hi = min(tid * chunk_sz, np)
                if lo <= hi
                    partials[tid] = _ks_fwd_chunk(
                        pairs, lo, hi, dX_v, X_v, tc, oc, ot, d_min, inv_s, rv
                    )
                end
            end
            @inbounds for tid in 1:n_chunks
                dval += partials[tid]
            end
        else
            dval += _ks_fwd_chunk(
                pairs, 1, np, X_surf.dval, X_surf.val, tris_cfd.val,
                obs_coords.val, obs_tris.val, d_min, inv_s, rho.val
            )
        end
    end
    return EnzymeRules.needs_primal(config) ? Duplicated(primal, dval) : dval
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_clearance_ks_kernel)},
        ::Type{RT},
        X_surf::Annotation{<:AbstractMatrix{T}},
        tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}},
        obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}},
        d_clear::Annotation{T},
        rho::Const{T},
        threaded::Const{Bool},
        normalize_ks::Const{Bool}
) where {RT, T <: AbstractFloat}
    pairs, d_min, sum_exp = _ks_clearance_state(
        X_surf.val, tris_cfd.val, obs_coords.val, obs_tris.val, obs_bvh.val,
        rho.val, threaded.val
    )
    primal = if EnzymeRules.needs_primal(config)
        if sum_exp > zero(T)
            d_clear.val - d_min + log(sum_exp) / rho.val -
            _ks_norm_shift(tris_cfd.val, obs_tris.val, rho.val, normalize_ks.val)
        else
            zero(T)
        end
    else
        nothing
    end
    X_snap = isempty(pairs) ? Matrix{T}(undef, 0, 0) : Matrix{T}(X_surf.val)
    tape = (pairs, d_min, sum_exp, X_snap)
    return EnzymeRules.AugmentedReturn(primal, nothing, tape)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_clearance_ks_kernel)},
        dret::Active{T},
        tape::Tuple{Vector{Tuple{Int, Int}}, T, T, Matrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}},
        obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}},
        d_clear::Annotation{T},
        rho::Const{T},
        threaded::Const{Bool},
        normalize_ks::Const{Bool}
) where {T <: AbstractFloat}
    pairs, d_min, sum_exp, X_snap = tape
    if sum_exp > zero(T) && !(X_surf isa Const)
        inv_s = one(T) / sum_exp
        np = length(pairs)
        if threaded.val && np >= 4096 && Threads.nthreads() > 1
            n_chunks = min(Threads.nthreads(), cld(np, 2048))
            chunk_sz = cld(np, n_chunks)
            sz = size(X_surf.dval)
            dX_locals = [zeros(T, sz) for _ in 1:n_chunks]
            tc, oc, ot, rv, dv = tris_cfd.val, obs_coords.val, obs_tris.val, rho.val,
            dret.val
            Threads.@threads :static for tid in 1:n_chunks
                lo = (tid - 1) * chunk_sz + 1
                hi = min(tid * chunk_sz, np)
                if lo <= hi
                    _ks_rev_chunk!(
                        dX_locals[tid], pairs, lo, hi, X_snap, tc, oc, ot,
                        d_min, inv_s, rv, dv
                    )
                end
            end
            dX_out = X_surf.dval
            @inbounds for tid in 1:n_chunks
                dl = dX_locals[tid]
                for j in axes(dX_out, 2), i in axes(dX_out, 1)

                    dX_out[i, j] += dl[i, j]
                end
            end
        else
            _ks_rev_chunk!(
                X_surf.dval, pairs, 1, np, X_snap, tris_cfd.val,
                obs_coords.val, obs_tris.val, d_min, inv_s, rho.val, dret.val
            )
        end
    end
    dd_clear = d_clear isa Active ? (sum_exp > zero(T) ? dret.val : zero(T)) : nothing
    return (
        nothing, nothing, nothing, nothing, nothing, dd_clear, nothing, nothing, nothing)
end

"""
    eval_clearance_ks(X_surf, tris_cfd, obs_trimesh, d_clear, rho; threaded = true, normalize_ks = false) -> T

Evaluate the shift-stabilized smooth obstacle-clearance violation
`KS_clear = d_clear - d_min + log(∑ exp(rho * (d_min - d_k))) / rho` using exact
15-term triangle-triangle distances and two-pass dual-BVH pruning (`cutoff = d_min + 40/rho`).
When `normalize_ks = true` and `sum_exp > 0`, subtracts the constant shift
`(log(15) + log(n_tris_cfd) + log(n_tris_obs)) / rho` without altering gradients, so
`KS_norm <= d_clear - d_min` approaches the clearance violation monotonically from below
(a non-conservative lower bound on violation; pair with `L_intersect == 0` or sufficiently
large `rho` when certifying feasibility). When `threaded = true`, uses race-free chunked
multi-threading for large candidate pair sets (`>= 4096`). Equipped with exact
Envelope-Theorem `EnzymeRules` for forward and reverse AD.
"""
function eval_clearance_ks(
        X_surf::AbstractMatrix{T}, tris_cfd::AbstractMatrix{Int},
        obs_trimesh::SurfaceTriMesh{T}, d_clear::T, rho::T;
        threaded::Bool = true, normalize_ks::Bool = false
)::T where {T <: AbstractFloat}
    rho > zero(T) || throw(ArgumentError("`rho` must be > 0, got $rho."))
    return _eval_clearance_ks_kernel(
        X_surf, tris_cfd, obs_trimesh.coords0, obs_trimesh.tris, obs_trimesh.bvh,
        d_clear, rho, threaded, normalize_ks
    )
end
