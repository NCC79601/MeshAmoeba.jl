@inline function _aabb_overlap_3d(
        mn1::SVector{3, T}, mx1::SVector{3, T},
        mn2::SVector{3, T}, mx2::SVector{3, T}, pad::T
)::Bool where {T <: AbstractFloat}
    @inbounds return (mx1[1] + pad >= mn2[1] && mx2[1] + pad >= mn1[1]) &&
                     (mx1[2] + pad >= mn2[2] && mx2[2] + pad >= mn1[2]) &&
                     (mx1[3] + pad >= mn2[3] && mx2[3] + pad >= mn1[3])
end

@inline _aabb_perim_3d(mn::SVector{3, T}, mx::SVector{
    3, T}) where {T <: AbstractFloat} = sum(mx - mn)

"""
    collect_overlapping_tri_pairs(bvh_a::FlatAABBTree{3, T}, bvh_b::FlatAABBTree{3, T}; pad = T(1e-12)) -> Vector{Tuple{Int, Int}}

Iteratively collect candidate triangle index pairs `(f_a, f_b)` whose leaf AABBs overlap
within tolerance `pad` using a dynamic stack. Returns empty when either tree is empty.
"""
function collect_overlapping_tri_pairs(
        bvh_a::FlatAABBTree{3, T}, bvh_b::FlatAABBTree{3, T};
        pad::T = T(1.0e-12)
)::Vector{Tuple{Int, Int}} where {T <: AbstractFloat}
    pairs = Tuple{Int, Int}[]
    (n_tree_nodes(bvh_a) == 0 || n_tree_nodes(bvh_b) == 0) && return pairs
    stack = Tuple{Int, Int}[(1, 1)]
    @inbounds while !isempty(stack)
        na, nb = pop!(stack)
        _aabb_overlap_3d(
            bvh_a.bmin[na], bvh_a.bmax[na], bvh_b.bmin[nb], bvh_b.bmax[nb], pad) ||
            continue
        la, lb = bvh_a.left[na], bvh_b.left[nb]
        if la == 0 && lb == 0
            for ia in bvh_a.start_idx[na]:bvh_a.end_idx[na]
                fa = bvh_a.perm[ia]
                for ib in bvh_b.start_idx[nb]:bvh_b.end_idx[nb]
                    push!(pairs, (fa, bvh_b.perm[ib]))
                end
            end
        elseif la != 0 && (lb == 0 ||
                _aabb_perim_3d(bvh_a.bmin[na], bvh_a.bmax[na]) >=
                _aabb_perim_3d(bvh_b.bmin[nb], bvh_b.bmax[nb]))
            push!(stack, (bvh_a.right[na], nb), (la, nb))
        else
            push!(stack, (na, bvh_b.right[nb]), (na, lb))
        end
    end
    return pairs
end

struct _SegEp{T <: AbstractFloat}
    is_a::Bool
    u::Int
    v::Int
    lam::T
    p::SVector{3, T}
end

@inline function _extract_plane_segment(
        vs::NTuple{3, SVector{3, T}}, hs::NTuple{3, T}, htol::T,
        is_a::Bool
)::Tuple{Bool, _SegEp{T}, _SegEp{T}} where {T <: AbstractFloat}
    ep0 = _SegEp{T}(is_a, 0, 0, zero(T), zero(SVector{3, T}))
    ss = ntuple(k -> hs[k] > htol ? 1 : (hs[k] < -htol ? -1 : 0), 3)
    (ss[1] == 0 && ss[2] == 0 && ss[3] == 0) && return (false, ep0, ep0)
    if (ss[1] >= 0 && ss[2] >= 0 && ss[3] >= 0) || (ss[1] <= 0 && ss[2] <= 0 && ss[3] <= 0)
        # Handle edge lying directly in the other triangle's plane (two zero heights).
        ((ss[1] == 0) + (ss[2] == 0) + (ss[3] == 0)) == 2 || return (false, ep0, ep0)
        i, j = ss[1] != 0 ? (2, 3) : (ss[2] != 0 ? (1, 3) : (1, 2))
        return (true, _SegEp{T}(is_a, i, i, zero(T), vs[i]),
            _SegEp{T}(is_a, j, j, zero(T), vs[j]))
    end
    cnt, e1, e2 = 0, ep0, ep0
    @inbounds for k in 1:3
        if ss[k] == 0
            cnt += 1
            ep = _SegEp{T}(is_a, k, k, zero(T), vs[k])
            cnt == 1 ? (e1 = ep) : (e2 = ep)
        end
    end
    @inbounds for (a, b) in ((1, 2), (2, 3), (3, 1))
        if ss[a] * ss[b] < 0
            lam = hs[a] / (hs[a] - hs[b])
            ep = _SegEp{T}(is_a, a, b, lam, (one(T) - lam) * vs[a] + lam * vs[b])
            cnt += 1
            cnt == 1 ? (e1 = ep) : (e2 = ep)
        end
    end
    return cnt == 2 ? (true, e1, e2) : (false, ep0, ep0)
end

@inline function _tri_tri_intersect_data(
        as::NTuple{3, SVector{3, T}}, bs::NTuple{3, SVector{3, T}}, tol::T
) where {T <: AbstractFloat}
    eA1, eA2 = as[2] - as[1], as[3] - as[1]
    eB1, eB2 = bs[2] - bs[1], bs[3] - bs[1]
    nA, nB = cross(eA1, eA2), cross(eB1, eB2)
    normA, normB = norm(nA), norm(nB)
    sA2 = max(dot(eA1, eA1), max(dot(eA2, eA2), dot(as[3] - as[2], as[3] - as[2])))
    sB2 = max(dot(eB1, eB1), max(dot(eB2, eB2), dot(bs[3] - bs[2], bs[3] - bs[2])))
    ep0 = _SegEp{T}(false, 0, 0, zero(T), zero(SVector{3, T}))
    z3, zt = zero(SVector{3, T}), (zero(T), zero(T), zero(T))
    fail = (false, zero(T), z3, ep0, ep0, nA, nB, zt, zt)
    (normA <= tol * max(sA2, floatmin(T)) || normB <= tol * max(sB2, floatmin(T))) &&
        return fail
    d = cross(nA, nB)
    norm(d) <= tol * normA * normB && return fail
    char_len = sqrt(max(sA2, sB2))
    hAs = ntuple(k -> dot(nB, as[k] - bs[1]), 3)
    okA, a1e, a2e = _extract_plane_segment(as, hAs, tol * normB * char_len, true)
    okA || return fail
    hBs = ntuple(k -> dot(nA, bs[k] - as[1]), 3)
    okB, b1e, b2e = _extract_plane_segment(bs, hBs, tol * normA * char_len, false)
    okB || return fail
    tA1, tA2 = dot(d, a1e.p), dot(d, a2e.p)
    tA1 > tA2 && ((tA1, tA2, a1e, a2e) = (tA2, tA1, a2e, a1e))
    tB1, tB2 = dot(d, b1e.p), dot(d, b2e.p)
    tB1 > tB2 && ((tB1, tB2, b1e, b2e) = (tB2, tB1, b2e, b1e))
    max(tA1, tB1) >= min(tA2, tB2) && return fail
    ep_s = tA1 >= tB1 ? a1e : b1e
    ep_e = tA2 <= tB2 ? a2e : b2e
    delta = ep_e.p - ep_s.p
    L = norm(delta)
    L <= tol * char_len && return fail
    return (true, L, delta / L, ep_s, ep_e, nA, nB, hAs, hBs)
end

"""
    tri_tri_intersection_length(a1, a2, a3, b1, b2, b3; tol = T(1e-12)) -> T

Compute the exact Euclidean intersection segment length between two non-coplanar 3D
triangles `(a1, a2, a3)` and `(b1, b2, b3)` using plane-plane segment clipping
(Möller, 1997). Returns `0` for disjoint, tangent, degenerate, parallel, or coplanar
pairs.
"""
@inline function tri_tri_intersection_length(
        a1::SVector{3, T}, a2::SVector{3, T}, a3::SVector{3, T},
        b1::SVector{3, T}, b2::SVector{3, T}, b3::SVector{3, T};
        tol::T = T(1.0e-12)
)::T where {T <: AbstractFloat}
    data = _tri_tri_intersect_data((a1, a2, a3), (b1, b2, b3), tol)
    return data[1] ? data[2] : zero(T)
end

@inline function _ep_fwd(
        ep::_SegEp{T}, as, das, bs, nA, dnA, nB, hAs, hBs
)::SVector{3, T} where {T <: AbstractFloat}
    if ep.is_a
        ep.u == ep.v && return das[ep.u]
        den = hAs[ep.u] - hAs[ep.v]
        dlam = (hAs[ep.u] * dot(nB, das[ep.v]) - hAs[ep.v] * dot(nB, das[ep.u])) /
               (den * den)
        return (one(T) - ep.lam) * das[ep.u] + ep.lam * das[ep.v] +
               (as[ep.v] - as[ep.u]) * dlam
    else
        ep.u == ep.v && return zero(SVector{3, T})
        den = hBs[ep.u] - hBs[ep.v]
        dhu = dot(dnA, bs[ep.u] - as[1]) - dot(nA, das[1])
        dhv = dot(dnA, bs[ep.v] - as[1]) - dot(nA, das[1])
        return (bs[ep.v] - bs[ep.u]) * ((hBs[ep.u] * dhv - hBs[ep.v] * dhu) / (den * den))
    end
end

@inline function _ep_rev(
        qbar::SVector{3, T}, ep::_SegEp{T}, as, bs, nA, nB, hAs,
        hBs
)::NTuple{3, SVector{3, T}} where {T <: AbstractFloat}
    z3 = zero(SVector{3, T})
    if ep.is_a
        if ep.u == ep.v
            return ntuple(k -> k == ep.u ? qbar : z3, 3)
        end
        inv_d2 = one(T) / (hAs[ep.u] - hAs[ep.v])^2
        lbar = dot(qbar, as[ep.v] - as[ep.u])
        gu = (one(T) - ep.lam) * qbar + (-lbar * hAs[ep.v] * inv_d2) * nB
        gv = ep.lam * qbar + (lbar * hAs[ep.u] * inv_d2) * nB
        return ntuple(k -> (k == ep.u ? gu : z3) + (k == ep.v ? gv : z3), 3)
    else
        ep.u == ep.v && return (z3, z3, z3)
        inv_d2 = one(T) / (hBs[ep.u] - hBs[ep.v])^2
        lbar = dot(qbar, bs[ep.v] - bs[ep.u])
        dhu_b, dhv_b = -lbar * hBs[ep.v] * inv_d2, lbar * hBs[ep.u] * inv_d2
        nA_b = dhu_b * (bs[ep.u] - as[1]) + dhv_b * (bs[ep.v] - as[1])
        e1_b = cross(as[3] - as[1], nA_b)
        e2_b = cross(nA_b, as[2] - as[1])
        return (-(dhu_b + dhv_b) * nA - e1_b - e2_b, e1_b, e2_b)
    end
end

@inline function _load_tri_pts(
        X::AbstractMatrix{T}, tris::AbstractMatrix{Int}, f::Int
) where {T}
    @inbounds ntuple(3) do k
        i = tris[k, f]
        SVector{3, T}(X[1, i], X[2, i], X[3, i])
    end
end

@inline function _intersect_pad(
        obs_bvh::FlatAABBTree{3, T}, tol::T
)::T where {T <: AbstractFloat}
    root_diag = n_tree_nodes(obs_bvh) > 0 ? norm(obs_bvh.bmax[1] - obs_bvh.bmin[1]) :
                zero(T)
    return max(tol, T(1.0e-10) * root_diag)
end

function _build_intersect_bvh(
        X::AbstractMatrix{T}, tris::AbstractMatrix{Int}; leaf_size::Int = 8
) where {T}
    n_t = size(tris, 2)
    mins = Vector{SVector{3, T}}(undef, n_t)
    maxs = Vector{SVector{3, T}}(undef, n_t)
    cents = Vector{SVector{3, T}}(undef, n_t)
    inv3 = one(T) / T(3)
    @inbounds for f in 1:n_t
        p1, p2, p3 = _load_tri_pts(X, tris, f)
        mins[f], maxs[f], cents[f] = min.(p1, min.(p2, p3)), max.(p1, max.(p2, p3)),
        (p1 + p2 + p3) * inv3
    end
    return build_aabb_tree(mins, maxs, cents; leaf_size = leaf_size)
end

function _intersect_primal_chunk(
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        X_surf::AbstractMatrix{T}, tris_cfd::AbstractMatrix{Int},
        obs_coords::Matrix{T}, obs_tris::Matrix{Int}, tol::T
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        data = _tri_tri_intersect_data(
            _load_tri_pts(X_surf, tris_cfd, fa), _load_tri_pts(obs_coords, obs_tris, fb), tol
        )
        data[1] && (acc += data[2])
    end
    return acc
end

function _intersect_fwd_chunk(
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        X_surf::AbstractMatrix{T}, dX_surf::AbstractMatrix{T},
        tris_cfd::AbstractMatrix{Int}, obs_coords::Matrix{T}, obs_tris::Matrix{Int},
        tol::T, ::Val{Active}
)::Tuple{T, T} where {T <: AbstractFloat, Active}
    p, dp = zero(T), zero(T)
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        as = _load_tri_pts(X_surf, tris_cfd, fa)
        bs = _load_tri_pts(obs_coords, obs_tris, fb)
        d = _tri_tri_intersect_data(as, bs, tol)
        d[1] || continue
        p += d[2]
        if Active
            das = _load_tri_pts(dX_surf, tris_cfd, fa)
            dnA = cross(das[2] - das[1], as[3] - as[1]) +
                  cross(as[2] - as[1], das[3] - das[1])
            dp += dot(d[3],
                _ep_fwd(d[5], as, das, bs, d[6], dnA, d[7], d[8], d[9]) -
                _ep_fwd(d[4], as, das, bs, d[6], dnA, d[7], d[8], d[9]))
        end
    end
    return (p, dp)
end

function _intersect_rev_chunk!(
        dX::AbstractMatrix{T},
        pairs::Vector{Tuple{Int, Int}}, lo::Int, hi::Int,
        x_saved::Matrix{T}, tris_cfd::AbstractMatrix{Int},
        obs_coords::Matrix{T}, obs_tris::Matrix{Int}, tol::T, dL::T
)::Nothing where {T <: AbstractFloat}
    @inbounds for idx in lo:hi
        fa, fb = pairs[idx]
        as = _load_tri_pts(x_saved, tris_cfd, fa)
        bs = _load_tri_pts(obs_coords, obs_tris, fb)
        d = _tri_tri_intersect_data(as, bs, tol)
        d[1] || continue
        u = dL * d[3]
        gs = _ep_rev(-u, d[4], as, bs, d[6], d[7], d[8], d[9])
        ge = _ep_rev(u, d[5], as, bs, d[6], d[7], d[8], d[9])
        for k in 1:3
            vidx, gk = tris_cfd[k, fa], gs[k] + ge[k]
            dX[1, vidx] += gk[1]
            dX[2, vidx] += gk[2]
            dX[3, vidx] += gk[3]
        end
    end
    return nothing
end

function _total_intersection_length_kernel(
        X_surf::AbstractMatrix{T}, tris_cfd::AbstractMatrix{Int}, obs_coords::Matrix{T},
        obs_tris::Matrix{Int}, obs_bvh::FlatAABBTree{3, T}, threaded::Bool
)::T where {T <: AbstractFloat}
    (size(tris_cfd, 2) == 0 || n_tree_nodes(obs_bvh) == 0) && return zero(T)
    tol = T(1.0e-12)
    pad = _intersect_pad(obs_bvh, tol)
    pairs = collect_overlapping_tri_pairs(
        _build_intersect_bvh(X_surf, tris_cfd), obs_bvh; pad = pad
    )
    np = length(pairs)
    if threaded && np >= 1024 && Threads.nthreads() > 1
        n_chunks = min(Threads.nthreads(), cld(np, 512))
        chunk_sz = cld(np, n_chunks)
        partials = zeros(T, n_chunks)
        Threads.@threads :static for tid in 1:n_chunks
            lo = (tid - 1) * chunk_sz + 1
            hi = min(tid * chunk_sz, np)
            if lo <= hi
                partials[tid] = _intersect_primal_chunk(
                    pairs, lo, hi, X_surf, tris_cfd, obs_coords, obs_tris, tol
                )
            end
        end
        acc = zero(T)
        @inbounds for tid in 1:n_chunks
            acc += partials[tid]
        end
        return acc
    end
    return _intersect_primal_chunk(
        pairs, 1, np, X_surf, tris_cfd, obs_coords, obs_tris, tol
    )
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_total_intersection_length_kernel)}, ::Type{RT},
        X_surf::Annotation{<:AbstractMatrix{T}}, tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}}, obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}}, threaded::Const{Bool}
) where {RT, T <: AbstractFloat}
    p, dp = zero(T), zero(T)
    if size(tris_cfd.val, 2) > 0 && n_tree_nodes(obs_bvh.val) > 0
        tol = T(1.0e-12)
        pad = _intersect_pad(obs_bvh.val, tol)
        pairs = collect_overlapping_tri_pairs(
            _build_intersect_bvh(X_surf.val, tris_cfd.val), obs_bvh.val; pad = pad
        )
        np = length(pairs)
        active = !(X_surf isa Const)
        dX_v = active ? X_surf.dval : X_surf.val
        if threaded.val && np >= 1024 && Threads.nthreads() > 1
            n_chunks = min(Threads.nthreads(), cld(np, 512))
            chunk_sz = cld(np, n_chunks)
            partials_p = zeros(T, n_chunks)
            partials_dp = zeros(T, n_chunks)
            X_v, tc = X_surf.val, tris_cfd.val
            oc, ot = obs_coords.val, obs_tris.val
            Threads.@threads :static for tid in 1:n_chunks
                lo = (tid - 1) * chunk_sz + 1
                hi = min(tid * chunk_sz, np)
                if lo <= hi
                    pc, dpc = active ?
                              _intersect_fwd_chunk(
                        pairs, lo, hi, X_v, dX_v, tc, oc, ot, tol, Val(true)) :
                              _intersect_fwd_chunk(
                        pairs, lo, hi, X_v, dX_v, tc, oc, ot, tol, Val(false))
                    partials_p[tid] = pc
                    partials_dp[tid] = dpc
                end
            end
            @inbounds for tid in 1:n_chunks
                p += partials_p[tid]
                dp += partials_dp[tid]
            end
        else
            p, dp = active ?
                    _intersect_fwd_chunk(
                pairs, 1, np, X_surf.val, dX_v, tris_cfd.val,
                obs_coords.val, obs_tris.val, tol, Val(true)) :
                    _intersect_fwd_chunk(
                pairs, 1, np, X_surf.val, dX_v, tris_cfd.val,
                obs_coords.val, obs_tris.val, tol, Val(false))
        end
    end
    if RT <: Enzyme.Duplicated
        return Enzyme.Duplicated(EnzymeRules.needs_primal(config) ? p : zero(T), dp)
    elseif RT <: Enzyme.DuplicatedNoNeed
        return dp
    else
        return EnzymeRules.needs_primal(config) ? p : nothing
    end
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_total_intersection_length_kernel)}, ::Type{RT},
        X_surf::Annotation{<:AbstractMatrix{T}}, tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}}, obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}}, threaded::Const{Bool}
) where {RT, T <: AbstractFloat}
    p = zero(T)
    if size(tris_cfd.val, 2) == 0 || n_tree_nodes(obs_bvh.val) == 0
        return EnzymeRules.AugmentedReturn(
            EnzymeRules.needs_primal(config) ? p : nothing,
            nothing,
            (Tuple{Int, Int}[], Matrix{T}(undef, 0, 0))
        )
    end
    tol = T(1.0e-12)
    pad = _intersect_pad(obs_bvh.val, tol)
    pairs = collect_overlapping_tri_pairs(
        _build_intersect_bvh(X_surf.val, tris_cfd.val), obs_bvh.val; pad = pad
    )
    if EnzymeRules.needs_primal(config)
        np = length(pairs)
        if threaded.val && np >= 1024 && Threads.nthreads() > 1
            n_chunks = min(Threads.nthreads(), cld(np, 512))
            chunk_sz = cld(np, n_chunks)
            partials = zeros(T, n_chunks)
            X_v, tc = X_surf.val, tris_cfd.val
            oc, ot = obs_coords.val, obs_tris.val
            Threads.@threads :static for tid in 1:n_chunks
                lo = (tid - 1) * chunk_sz + 1
                hi = min(tid * chunk_sz, np)
                if lo <= hi
                    partials[tid] = _intersect_primal_chunk(
                        pairs, lo, hi, X_v, tc, oc, ot, tol
                    )
                end
            end
            @inbounds for tid in 1:n_chunks
                p += partials[tid]
            end
        else
            p = _intersect_primal_chunk(
                pairs, 1, np, X_surf.val, tris_cfd.val, obs_coords.val, obs_tris.val, tol
            )
        end
    end
    x_copy = isempty(pairs) ? Matrix{T}(undef, 0, 0) : Matrix{T}(X_surf.val)
    return EnzymeRules.AugmentedReturn(
        EnzymeRules.needs_primal(config) ? p : nothing, nothing, (pairs, x_copy)
    )
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_total_intersection_length_kernel)}, dret::Active{T},
        tape::Tuple{Vector{Tuple{Int, Int}}, Matrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}}, tris_cfd::Const{<:AbstractMatrix{Int}},
        obs_coords::Const{Matrix{T}}, obs_tris::Const{Matrix{Int}},
        obs_bvh::Const{FlatAABBTree{3, T}}, threaded::Const{Bool}
) where {T <: AbstractFloat}
    if !(X_surf isa Const)
        pairs, x_saved = tape
        tol, dL, dX, tc = T(1.0e-12), dret.val, X_surf.dval, tris_cfd.val
        np = length(pairs)
        if threaded.val && np >= 1024 && Threads.nthreads() > 1
            n_chunks = min(Threads.nthreads(), cld(np, 512))
            chunk_sz = cld(np, n_chunks)
            sz = size(dX)
            dX_locals = [zeros(T, sz) for _ in 1:n_chunks]
            oc, ot = obs_coords.val, obs_tris.val
            Threads.@threads :static for tid in 1:n_chunks
                lo = (tid - 1) * chunk_sz + 1
                hi = min(tid * chunk_sz, np)
                if lo <= hi
                    _intersect_rev_chunk!(
                        dX_locals[tid], pairs, lo, hi, x_saved, tc, oc, ot, tol, dL
                    )
                end
            end
            @inbounds for tid in 1:n_chunks
                dl = dX_locals[tid]
                for j in axes(dX, 2), i in axes(dX, 1)

                    dX[i, j] += dl[i, j]
                end
            end
        else
            _intersect_rev_chunk!(
                dX, pairs, 1, np, x_saved, tc, obs_coords.val, obs_tris.val, tol, dL
            )
        end
    end
    return (nothing, nothing, nothing, nothing, nothing, nothing)
end

"""
    total_intersection_length(X_surf, tris_cfd, obs_trimesh::SurfaceTriMesh{T}; threaded = true) -> T

Sum exact non-coplanar triangle-triangle intersection segment lengths between deformed
surface `(X_surf, tris_cfd)` and static obstacle mesh `obs_trimesh` via dual-BVH pruning.
When `threaded = true`, uses race-free chunked multi-threading for large overlap candidate
sets (`>= 1024`). Equipped with exact analytical Forward and Reverse `EnzymeRules`
supporting any `AbstractMatrix{T}` (including `SubArray` views). At non-generic edge-edge
coincidences (`tA == tB`), derivatives follow a deterministic branch yielding a valid
subgradient.
"""
@inline function total_intersection_length(
        X_surf::AbstractMatrix{T}, tris_cfd::AbstractMatrix{Int},
        obs_trimesh::SurfaceTriMesh{T};
        threaded::Bool = true
)::T where {T <: AbstractFloat}
    return _total_intersection_length_kernel(
        X_surf, tris_cfd, obs_trimesh.coords0, obs_trimesh.tris, obs_trimesh.bvh,
        threaded
    )
end
