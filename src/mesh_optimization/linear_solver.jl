# Pure-Julia linear algebra infrastructure for Stage-2 variational post-smoothing:
#   - `_MOThreadedVec{T}`: stateless public Base/LinearAlgebra-only threaded vector wrapper
#   - Shared 3x3 block Incomplete Cholesky IC(0) factorization & solve kernels
#   - `_MOBlockRAS{T}`: 1-level threaded 0-overlap 3x3 Block-Jacobi IC(0) with
#     general 3D Cartesian + 3x3 PCA weighted RCB (atomic BL chains, global RCM order)
#   - Reusable `Krylov.jl` `cg!` / `minres!` adapters with split active-corner SpMV

struct _MOThreadedVec{T <: AbstractFloat} <: AbstractVector{T}
    data::Vector{T}
    nt::Int
    function _MOThreadedVec{T}(
            data::Vector{T}, nt::Int = Threads.nthreads()
    ) where {T <: AbstractFloat}
        return new{T}(data, max(1, nt))
    end
end

function _MOThreadedVec(
        data::Vector{T}, nt::Int = Threads.nthreads()
) where {T <: AbstractFloat}
    return _MOThreadedVec{T}(data, nt)
end

Base.size(v::_MOThreadedVec) = size(v.data)
Base.IndexStyle(::Type{<:_MOThreadedVec}) = IndexLinear()
Base.@propagate_inbounds Base.getindex(v::_MOThreadedVec, i::Int) = v.data[i]
Base.@propagate_inbounds Base.setindex!(v::_MOThreadedVec, x, i::Int) = (v.data[i] = x)
Base.similar(v::_MOThreadedVec{T}) where {T} = _MOThreadedVec(similar(v.data), v.nt)
function Base.similar(v::_MOThreadedVec, ::Type{S}) where {S <: AbstractFloat}
    return _MOThreadedVec(similar(v.data, S), v.nt)
end
function Base.similar(
        v::_MOThreadedVec, ::Type{S}, dims::Tuple{Int}
) where {S <: AbstractFloat}
    return _MOThreadedVec(Vector{S}(undef, dims[1]), v.nt)
end
Base.copy(v::_MOThreadedVec) = _MOThreadedVec(copy(v.data), v.nt)

function Base.copyto!(dst::_MOThreadedVec{T}, src::_MOThreadedVec{T}) where {T}
    a, b, n, nt = dst.data, src.data, length(dst.data), dst.nt
    n == length(b) ||
        throw(DimensionMismatch("copyto! length mismatch: $(n) vs $(length(b))"))
    if nt <= 1 || n < 60_000
        copyto!(a, b)
    else
        Threads.@threads for tid in 1:nt
            lo = div((tid - 1) * n, nt) + 1
            hi = div(tid * n, nt)
            @inbounds for i in lo:hi
                a[i] = b[i]
            end
        end
    end
    return dst
end

function Base.fill!(v::_MOThreadedVec{T}, val) where {T}
    a, n, nt, cv = v.data, length(v.data), v.nt, convert(T, val)
    if nt <= 1 || n < 60_000
        fill!(a, cv)
    else
        Threads.@threads for tid in 1:nt
            lo = div((tid - 1) * n, nt) + 1
            hi = div(tid * n, nt)
            @inbounds for i in lo:hi
                a[i] = cv
            end
        end
    end
    return v
end

function LinearAlgebra.rmul!(v::_MOThreadedVec{T}, s::Number) where {T}
    a, n, nt, cs = v.data, length(v.data), v.nt, convert(T, s)
    if nt <= 1 || n < 60_000
        rmul!(a, cs)
    else
        Threads.@threads for tid in 1:nt
            lo = div((tid - 1) * n, nt) + 1
            hi = div(tid * n, nt)
            @inbounds for i in lo:hi
                a[i] *= cs
            end
        end
    end
    return v
end

function LinearAlgebra.dot(x::_MOThreadedVec{T}, y::_MOThreadedVec{T})::T where {T}
    a, b, n, nt = x.data, y.data, length(x.data), x.nt
    n == length(b) || throw(DimensionMismatch("dot length mismatch: $(n) vs $(length(b))"))
    (nt <= 1 || n < 60_000) && return dot(a, b)
    parts = Vector{T}(undef, nt)
    Threads.@threads for tid in 1:nt
        lo = div((tid - 1) * n, nt) + 1
        hi = div(tid * n, nt)
        s = zero(T)
        @inbounds for i in lo:hi
            s += a[i] * b[i]
        end
        @inbounds parts[tid] = s
    end
    acc = zero(T)
    @inbounds for tid in 1:nt
        acc += parts[tid]
    end
    return acc
end

# Overflow/underflow-safe Euclidean norm with direct division by max-abs scale and NaN propagation.
function LinearAlgebra.norm(x::_MOThreadedVec{T})::T where {T}
    a, n, nt = x.data, length(x.data), x.nt
    (nt <= 1 || n < 60_000) && return norm(a)
    maxs = Vector{T}(undef, nt)
    has_nan = zeros(Bool, nt)
    Threads.@threads for tid in 1:nt
        lo = div((tid - 1) * n, nt) + 1
        hi = div(tid * n, nt)
        m = zero(T)
        nan_flag = false
        @inbounds for i in lo:hi
            ai = abs(a[i])
            if isnan(ai)
                nan_flag = true
                break
            end
            ai > m && (m = ai)
        end
        @inbounds maxs[tid] = m
        @inbounds has_nan[tid] = nan_flag
    end
    any(has_nan) && return T(NaN)
    scale = zero(T)
    @inbounds for tid in 1:nt
        maxs[tid] > scale && (scale = maxs[tid])
    end
    (scale == zero(T) || !isfinite(scale)) && return scale
    parts = Vector{T}(undef, nt)
    Threads.@threads for tid in 1:nt
        lo = div((tid - 1) * n, nt) + 1
        hi = div(tid * n, nt)
        s = zero(T)
        @inbounds for i in lo:hi
            t = abs(a[i]) / scale
            s += t * t
        end
        @inbounds parts[tid] = s
    end
    acc = zero(T)
    @inbounds for tid in 1:nt
        acc += parts[tid]
    end
    return scale * sqrt(acc)
end

function LinearAlgebra.axpy!(
        alpha::Number, x::_MOThreadedVec{T}, y::_MOThreadedVec{T}
) where {T}
    a, b, n, nt, ca = x.data, y.data, length(x.data), x.nt, convert(T, alpha)
    n == length(b) ||
        throw(DimensionMismatch("axpy! length mismatch: $(n) vs $(length(b))"))
    if nt <= 1 || n < 60_000
        axpy!(ca, a, b)
    else
        Threads.@threads for tid in 1:nt
            lo = div((tid - 1) * n, nt) + 1
            hi = div(tid * n, nt)
            @inbounds for i in lo:hi
                b[i] += ca * a[i]
            end
        end
    end
    return y
end

function LinearAlgebra.axpby!(
        alpha::Number, x::_MOThreadedVec{T}, beta::Number, y::_MOThreadedVec{T}
) where {T}
    a, b, n, nt = x.data, y.data, length(x.data), x.nt
    n == length(b) ||
        throw(DimensionMismatch("axpby! length mismatch: $(n) vs $(length(b))"))
    ca, cb = convert(T, alpha), convert(T, beta)
    if nt <= 1 || n < 60_000
        axpby!(ca, a, cb, b)
    else
        Threads.@threads for tid in 1:nt
            lo = div((tid - 1) * n, nt) + 1
            hi = div(tid * n, nt)
            @inbounds for i in lo:hi
                b[i] = ca * a[i] + cb * b[i]
            end
        end
    end
    return y
end

# ---------------------------------------------------------------------------
# Shared 3x3 block Cholesky IC(0) kernels (used by serial P=1 and RAS P>=2)
# ---------------------------------------------------------------------------
struct _MOBlockIC0{T <: AbstractFloat}
    L::Vector{SMatrix{3, 3, T, 9}}
    n::Int
    colptr::Vector{Int}
    rowval::Vector{Int}
end

@inline function _mo_chol3(A::SMatrix{
        3, 3, T, 9})::Tuple{SMatrix{3, 3, T, 9}, Bool} where {T}
    a11 = A[1, 1]
    a11 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    l11 = sqrt(a11)
    l21 = A[2, 1] / l11
    l31 = A[3, 1] / l11
    d22 = A[2, 2] - l21 * l21
    d22 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    l22 = sqrt(d22)
    l32 = (A[3, 2] - l31 * l21) / l22
    d33 = A[3, 3] - l31 * l31 - l32 * l32
    d33 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    return (
        SMatrix{3, 3, T, 9}(
            l11, l21, l31, zero(T), l22, l32, zero(T), zero(T), sqrt(d33)
        ),
        true
    )
end

@inline function _mo_solve_l3(L::SMatrix{3, 3, T, 9}, b::SVector{
        3, T})::SVector{3, T} where {T}
    y1 = b[1] / L[1, 1]
    y2 = (b[2] - L[2, 1] * y1) / L[2, 2]
    y3 = (b[3] - L[3, 1] * y1 - L[3, 2] * y2) / L[3, 3]
    return SVector{3, T}(y1, y2, y3)
end

@inline function _mo_solve_lt3(L::SMatrix{3, 3, T, 9}, y::SVector{
        3, T})::SVector{3, T} where {T}
    x3 = y[3] / L[3, 3]
    x2 = (y[2] - L[3, 2] * x3) / L[2, 2]
    x1 = (y[1] - L[2, 1] * x2 - L[3, 1] * x3) / L[1, 1]
    return SVector{3, T}(x1, x2, x3)
end

@inline function _mo_rmul_inv_lt3(
        M::SMatrix{3, 3, T, 9}, L::SMatrix{3, 3, T, 9}
)::SMatrix{3, 3, T, 9} where {T}
    r1 = _mo_solve_l3(L, SVector{3, T}(M[1, 1], M[1, 2], M[1, 3]))
    r2 = _mo_solve_l3(L, SVector{3, T}(M[2, 1], M[2, 2], M[2, 3]))
    r3 = _mo_solve_l3(L, SVector{3, T}(M[3, 1], M[3, 2], M[3, 3]))
    return SMatrix{3, 3, T, 9}(
        r1[1], r2[1], r3[1], r1[2], r2[2], r3[2], r1[3], r2[3], r3[3])
end

@inline function _mo_chol3_guarded(
        A::SMatrix{3, 3, T, 9}, d0::SMatrix{3, 3, T, 9}
)::Tuple{SMatrix{3, 3, T, 9}, Bool} where {T}
    eps_d = T(1.0e-12)
    f1 = eps_d * max(d0[1, 1], T(1.0e-30))
    f2 = eps_d * max(d0[2, 2], T(1.0e-30))
    f3 = eps_d * max(d0[3, 3], T(1.0e-30))
    a11 = A[1, 1]
    a11 > f1 || return (zero(SMatrix{3, 3, T, 9}), false)
    l11 = sqrt(a11)
    l21 = A[2, 1] / l11
    l31 = A[3, 1] / l11
    d22 = A[2, 2] - l21 * l21
    d22 > f2 || return (zero(SMatrix{3, 3, T, 9}), false)
    l22 = sqrt(d22)
    l32 = (A[3, 2] - l31 * l21) / l22
    d33 = A[3, 3] - l31 * l31 - l32 * l32
    d33 > f3 || return (zero(SMatrix{3, 3, T, 9}), false)
    return (
        SMatrix{3, 3, T, 9}(
            l11, l21, l31, zero(T), l22, l32, zero(T), zero(T), sqrt(d33)
        ),
        true
    )
end

# Single-pass local-pivot-regularized 3x3 block IC(0). When a local Schur pivot drops
# below a per-entry anisotropic floor relative to its unfactored diagonal `d0`, that
# single column falls back to block-Jacobi (`chol3(d0)`) with zeroed off-diagonals so
# healthy rows remain unshifted. Returns the regularized column fraction in [0, 1].
function _mo_factor_csr_with_shift!(
        L_out::Vector{SMatrix{3, 3, T, 9}},
        n::Int,
        cp::Vector{Int},
        rv::Vector{Int},
        blk::Vector{SMatrix{3, 3, T, 9}},
        ::T
)::T where {T <: AbstractFloat}
    copyto!(L_out, blk)
    z3 = zero(SMatrix{3, 3, T, 9})
    id3 = SMatrix{3, 3, T, 9}(I)
    pos = zeros(Int, n)
    n_reg = 0
    @inbounds for j in 1:n
        p0 = cp[j]
        p1 = cp[j + 1] - 1
        d0 = T(0.5) * (blk[p0] + adjoint(blk[p0]))
        dj = T(0.5) * (L_out[p0] + adjoint(L_out[p0]))
        Lj, ok = _mo_chol3_guarded(dj, d0)
        if !ok
            n_reg += 1
            Lj, ok0 = _mo_chol3(d0)
            if !ok0
                sc = max(abs(d0[1, 1]), abs(d0[2, 2]), abs(d0[3, 3]), one(T))
                Lj = sqrt(sc) * id3
            end
            L_out[p0] = Lj
            for p in (p0 + 1):p1
                L_out[p] = z3
            end
            continue
        end
        L_out[p0] = Lj
        for p in (p0 + 1):p1
            L_out[p] = _mo_rmul_inv_lt3(L_out[p], Lj)
            pos[rv[p]] = p
        end
        for pk in (p0 + 1):p1
            k = rv[pk]
            Lkj_t = adjoint(L_out[pk])
            for q in cp[k]:(cp[k + 1] - 1)
                pj = pos[rv[q]]
                pj > 0 && (L_out[q] -= L_out[pj] * Lkj_t)
            end
        end
        for p in (p0 + 1):p1
            pos[rv[p]] = 0
        end
    end
    return T(n_reg) / T(max(n, 1))
end

@inline function _mo_ldiv_csr_ic0!(
        z::Vector{SVector{3, T}}, n::Int, cp::Vector{Int}, rv::Vector{Int},
        L::Vector{SMatrix{3, 3, T, 9}}
)::Nothing where {T <: AbstractFloat}
    @inbounds for j in 1:n
        p0 = cp[j]
        p1 = cp[j + 1] - 1
        yj = _mo_solve_l3(L[p0], z[j])
        z[j] = yj
        for p in (p0 + 1):p1
            z[rv[p]] -= L[p] * yj
        end
    end
    @inbounds for j in n:-1:1
        p0 = cp[j]
        p1 = cp[j + 1] - 1
        s = z[j]
        for p in (p0 + 1):p1
            s -= adjoint(L[p]) * z[rv[p]]
        end
        z[j] = _mo_solve_lt3(L[p0], s)
    end
    return nothing
end

function _mo_build_block_ic0_raw_with_shift(
        blocks::Vector{SMatrix{3, 3, T, 9}}, n::Int,
        colptr::Vector{Int}, rowval::Vector{Int};
        hint_shift::T = zero(T)
)::Tuple{_MOBlockIC0{T}, T} where {T <: AbstractFloat}
    L = similar(blocks)
    sh = _mo_factor_csr_with_shift!(L, n, colptr, rowval, blocks, hint_shift)
    return (_MOBlockIC0{T}(L, n, colptr, rowval), sh)
end

function _mo_build_block_ic0_with_shift(
        blocks::Vector{SMatrix{3, 3, T, 9}}, plan::PostSmoothingPlan{T};
        hint_shift::T = zero(T)
)::Tuple{_MOBlockIC0{T}, T} where {T <: AbstractFloat}
    return _mo_build_block_ic0_raw_with_shift(
        blocks, plan.n_free, plan.csr_colptr, plan.csr_rowval; hint_shift = hint_shift
    )
end

function _mo_apply_block_ic0!(
        z::Vector{SVector{3, T}}, P::_MOBlockIC0{T}, r::Vector{SVector{3, T}},
        ::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    copyto!(z, r)
    _mo_ldiv_csr_ic0!(z, P.n, P.colptr, P.rowval, P.L)
    return nothing
end

function _mo_apply_block_ic0_flat!(
        z_flat::AbstractVector{T}, P::_MOBlockIC0{T}, r_flat::AbstractVector{T},
        z_tmp::Vector{SVector{3, T}}
) where {T <: AbstractFloat}
    _mo_unpack_sv!(z_tmp, r_flat)
    _mo_ldiv_csr_ic0!(z_tmp, P.n, P.colptr, P.rowval, P.L)
    _mo_pack_sv!(z_flat, z_tmp)
    return nothing
end

@inline function _mo_vec_dot(
        a::Vector{SVector{3, T}}, b::Vector{SVector{3, T}}
)::T where {T <: AbstractFloat}
    s = zero(T)
    @inbounds for i in eachindex(a)
        s += dot(a[i], b[i])
    end
    return s
end

@inline function _mo_vec_norm(a::Vector{SVector{3, T}})::T where {T <: AbstractFloat}
    return sqrt(max(_mo_vec_dot(a, a), zero(T)))
end

function _mo_block_spmv_raw!(
        y::Vector{SVector{3, T}}, blocks::Vector{SMatrix{3, 3, T, 9}},
        x::Vector{SVector{3, T}}, nf::Int, colptr::Vector{Int}, rowval::Vector{Int}
) where {T <: AbstractFloat}
    fill!(y, zero(SVector{3, T}))
    @inbounds for j in 1:nf
        xj = x[j]
        p0 = colptr[j]
        p1 = colptr[j + 1] - 1
        dacc = blocks[p0] * xj
        for p in (p0 + 1):p1
            i = rowval[p]
            B = blocks[p]
            y[i] += B * xj
            dacc += B' * x[i]
        end
        y[j] += dacc
    end
    return nothing
end

function _mo_block_spmv_raw_flat!(
        y_flat::AbstractVector{T}, blocks::Vector{SMatrix{3, 3, T, 9}},
        x_flat::AbstractVector{T}, nf::Int, colptr::Vector{Int}, rowval::Vector{Int}
) where {T <: AbstractFloat}
    fill!(y_flat, zero(T))
    @inbounds for j in 1:nf
        oj = 3 * (j - 1)
        xj = SVector{3, T}(x_flat[oj + 1], x_flat[oj + 2], x_flat[oj + 3])
        p0 = colptr[j]
        p1 = colptr[j + 1] - 1
        dacc = blocks[p0] * xj
        for p in (p0 + 1):p1
            i = rowval[p]
            oi = 3 * (i - 1)
            xi = SVector{3, T}(x_flat[oi + 1], x_flat[oi + 2], x_flat[oi + 3])
            B = blocks[p]
            yi = B * xj
            y_flat[oi + 1] += yi[1]
            y_flat[oi + 2] += yi[2]
            y_flat[oi + 3] += yi[3]
            dacc += B' * xi
        end
        y_flat[oj + 1] += dacc[1]
        y_flat[oj + 2] += dacc[2]
        y_flat[oj + 3] += dacc[3]
    end
    return nothing
end

@inline function _mo_apply_extra_spmv_flat!(
        y_flat::AbstractVector{T}, extra::_MOExtraFaceDiags{T}, x_flat::AbstractVector{T}
) where {T <: AbstractFloat}
    isempty(extra.da) && return nothing
    @inbounds for k in eachindex(extra.da)
        oi = 3 * (extra.da[k] - 1)
        oj = 3 * (extra.db[k] - 1)
        B = extra.B[k]
        xj = SVector{3, T}(x_flat[oj + 1], x_flat[oj + 2], x_flat[oj + 3])
        xi = SVector{3, T}(x_flat[oi + 1], x_flat[oi + 2], x_flat[oi + 3])
        yi = B * xj
        yj = B' * xi
        y_flat[oi + 1] += yi[1]
        y_flat[oi + 2] += yi[2]
        y_flat[oi + 3] += yi[3]
        y_flat[oj + 1] += yj[1]
        y_flat[oj + 2] += yj[2]
        y_flat[oj + 3] += yj[3]
    end
    return nothing
end

# ---------------------------------------------------------------------------
# 1-level threaded 0-overlap 3x3 Block-Jacobi IC(0) (_MOBlockRAS)
# ---------------------------------------------------------------------------
@inline function _mo_choose_n_subdomains(n_free::Int, n_subdomains::Int = 0)::Int
    n_subdomains > 0 && return min(n_subdomains, max(1, n_free))
    nt = Threads.nthreads()
    (n_free < 200_000 || nt <= 1) && return 1
    return min(nt, 16, max(2, fld(n_free, 64_000)))
end

@inline function _mo_uf_find(par::Vector{Int}, x::Int)::Int
    r = x
    @inbounds while par[r] != r
        r = par[r]
    end
    @inbounds while par[x] != r
        nx = par[x]
        par[x] = r
        x = nx
    end
    return r
end

@inline function _mo_uf_union!(par::Vector{Int}, a::Int, b::Int)::Nothing
    ra = _mo_uf_find(par, a)
    rb = _mo_uf_find(par, b)
    ra == rb && return nothing
    @inbounds (ra < rb ? (par[rb] = ra) : (par[ra] = rb))
    return nothing
end

function _mo_pca_axis(
        pts::Vector{SVector{3, T}}, ids::AbstractVector{Int}
)::SVector{3, T} where {T <: AbstractFloat}
    m = length(ids)
    m <= 2 && return SVector{3, T}(one(T), zero(T), zero(T))
    mu = zero(SVector{3, T})
    @inbounds for id in ids
        mu += pts[id]
    end
    mu /= T(m)
    C = zero(SMatrix{3, 3, T, 9})
    @inbounds for id in ids
        d = pts[id] - mu
        C += d * d'
    end
    ev = eigen(Symmetric(C))
    return SVector{3, T}(ev.vectors[1, 3], ev.vectors[2, 3], ev.vectors[3, 3])
end

# General 3D Cartesian + 3x3 PCA weighted RCB with atomic boundary-layer chains.
function _mo_partition_spatial_bl_rcb(
        blocks_gn::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        XA::AbstractMatrix{T},
        P::Int
)::Vector{Int} where {T <: AbstractFloat}
    nf = plan.n_free
    P <= 1 && return fill(1, nf)
    par = collect(1:nf)
    @inbounds for be in plan.bl_edges
        du = plan.v2dof[be.gw]
        dv = plan.v2dof[be.gl]
        (du > 0 && dv > 0 && du != dv) && _mo_uf_union!(par, du, dv)
    end
    root_to_sn = Dict{Int, Int}()
    dof_to_sn = Vector{Int}(undef, nf)
    sn_counts = Int[]
    sn_sum_x = SVector{3, T}[]
    @inbounds for i in 1:nf
        r = _mo_uf_find(par, i)
        sn = get(root_to_sn, r, 0)
        if sn == 0
            sn = length(sn_counts) + 1
            root_to_sn[r] = sn
            push!(sn_counts, 0)
            push!(sn_sum_x, zero(SVector{3, T}))
        end
        dof_to_sn[i] = sn
        sn_counts[sn] += 1
        sn_sum_x[sn] += _mo_get_pt(XA, plan.free_verts[i])
    end
    nsn = length(sn_counts)
    sn_cent = SVector{3, T}[sn_sum_x[s] / T(sn_counts[s]) for s in 1:nsn]

    cp, rv = plan.csr_colptr, plan.csr_rowval
    sn_edge_w = Dict{Tuple{Int, Int}, T}()
    @inbounds for j in 1:nf
        sj = dof_to_sn[j]
        for p in (cp[j] + 1):(cp[j + 1] - 1)
            si = dof_to_sn[rv[p]]
            si == sj && continue
            ek = si < sj ? (si, sj) : (sj, si)
            sn_edge_w[ek] = get(sn_edge_w, ek, zero(T)) + norm(blocks_gn[p])
        end
    end
    sn_adj = [Tuple{Int, T}[] for _ in 1:nsn]
    for ((u, v), w) in sn_edge_w
        push!(sn_adj[u], (v, w))
        push!(sn_adj[v], (u, w))
    end

    sn_part = zeros(Int, nsn)
    in_side = zeros(Int, nsn)
    next_id = Ref(1)
    axes_base = (
        SVector{3, T}(one(T), zero(T), zero(T)),
        SVector{3, T}(zero(T), one(T), zero(T)),
        SVector{3, T}(zero(T), zero(T), one(T))
    )
    function recurse!(ids::Vector{Int}, k_parts::Int)
        if k_parts <= 1 || length(ids) <= 1
            pid = next_id[]
            next_id[] += 1
            @inbounds for s in ids
                sn_part[s] = pid
            end
            return
        end
        k_l = fld(k_parts, 2)
        tot_c = 0
        @inbounds for s in ids
            tot_c += sn_counts[s]
        end
        target_l = T(tot_c) * (T(k_l) / T(k_parts))
        stamp = next_id[] + 100_000
        cand_axes = (axes_base[1], axes_base[2], axes_base[3], _mo_pca_axis(sn_cent, ids))
        best_cut, best_split, best_ord = T(Inf), 1, ids
        for ax in cand_axes
            ord = copy(ids)
            sort!(ord; by = s -> dot(sn_cent[s], ax))
            acc, sp = 0, 1
            @inbounds for idx in 1:(length(ord) - 1)
                acc += sn_counts[ord[idx]]
                sp = idx
                T(acc) >= target_l && break
            end
            @inbounds for idx in 1:sp
                in_side[ord[idx]] = stamp
            end
            @inbounds for idx in (sp + 1):length(ord)
                in_side[ord[idx]] = -stamp
            end
            cut_w = zero(T)
            @inbounds for idx in 1:sp
                for (v, w) in sn_adj[ord[idx]]
                    in_side[v] == -stamp && (cut_w += w)
                end
            end
            @inbounds for idx in 1:length(ord)
                in_side[ord[idx]] = 0
            end
            if cut_w < best_cut
                best_cut, best_split, best_ord = cut_w, sp, ord
            end
        end
        recurse!(best_ord[1:best_split], k_l)
        recurse!(best_ord[(best_split + 1):end], k_parts - k_l)
    end
    recurse!(collect(1:nsn), P)
    return Int[sn_part[dof_to_sn[i]] for i in 1:nf]
end

mutable struct _MOSubdomain{T <: AbstractFloat}
    gids::Vector{Int}
    nloc::Int
    g2l::Dict{Int, Int}
    l_cp::Vector{Int}
    l_rv::Vector{Int}
    l_sl::Vector{Int}
    l_tr::BitVector
    l_blocks::Vector{SMatrix{3, 3, T, 9}}
    L::Vector{SMatrix{3, 3, T, 9}}
    f_cp::Vector{Int}
    f_rv::Vector{Int}
    f_L::Vector{SMatrix{3, 3, T, 9}}
    s_rp::Vector{Int}
    s_cv::Vector{Int}
    s_sl::Vector{Int}
    s_tr::BitVector
    s_blocks::Vector{SMatrix{3, 3, T, 9}}
    zloc::Vector{SVector{3, T}}
end

struct _MOBlockRAS{T <: AbstractFloat}
    P::Int
    nf::Int
    part::Vector{Int}
    subs::Vector{_MOSubdomain{T}}
    used_shifts::Vector{T}
end

function _mo_build_block_ras(
        blocks_init::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        XA::AbstractMatrix{T};
        n_subdomains::Int = 0
)::_MOBlockRAS{T} where {T <: AbstractFloat}
    nf = plan.n_free
    P = _mo_choose_n_subdomains(nf, n_subdomains)
    P <= 1 && return _MOBlockRAS{T}(1, nf, fill(1, nf), _MOSubdomain{T}[], zeros(T, 1))
    part = _mo_partition_spatial_bl_rcb(blocks_init, plan, XA, P)
    P_act = maximum(part)
    raw_g = [Int[] for _ in 1:P_act]
    @inbounds for i in 1:nf
        push!(raw_g[part[i]], i)
    end
    cp, rv = plan.csr_colptr, plan.csr_rowval
    row_nbrs = [Tuple{Int, Int, Bool}[] for _ in 1:nf]
    @inbounds for j in 1:nf
        p0, p1 = cp[j], cp[j + 1] - 1
        push!(row_nbrs[j], (j, p0, false))
        for p in (p0 + 1):p1
            i = rv[p]
            push!(row_nbrs[i], (j, p, false))
            push!(row_nbrs[j], (i, p, true))
        end
    end
    subs = Vector{_MOSubdomain{T}}(undef, P_act)
    Threads.@threads for p in 1:P_act
        gids = sort(raw_g[p])
        nloc = length(gids)
        g2l = Dict{Int, Int}()
        sizehint!(g2l, 2 * nloc)
        @inbounds for (li, gi) in enumerate(gids)
            g2l[gi] = li
        end
        loc_cols = [Tuple{Int, Int, Bool}[] for _ in 1:nloc]
        @inbounds for (lj, gj) in enumerate(gids)
            for (gi, slot, _) in row_nbrs[gj]
                gi == gj && continue
                li = get(g2l, gi, 0)
                li > lj && push!(loc_cols[lj], (li, slot, gi < gj))
            end
        end
        l_cp = Vector{Int}(undef, nloc + 1)
        l_rv, l_sl, l_tr = Int[], Int[], Bool[]
        l_cp[1] = 1
        @inbounds for lj in 1:nloc
            push!(l_rv, lj)
            push!(l_sl, cp[gids[lj]])
            push!(l_tr, false)
            sort!(loc_cols[lj]; by = first)
            for (li, sl, tr) in loc_cols[lj]
                push!(l_rv, li)
                push!(l_sl, sl)
                push!(l_tr, tr)
            end
            l_cp[lj + 1] = length(l_rv) + 1
        end
        n_l = length(l_rv)
        l_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, n_l)
        L = Vector{SMatrix{3, 3, T, 9}}(undef, n_l)
        s_rp = Vector{Int}(undef, nloc + 1)
        s_cv, s_sl, s_tr = Int[], Int[], Bool[]
        s_rp[1] = 1
        cur_p = 1
        @inbounds for (li, gi) in enumerate(gids)
            for (gj, sl, tr) in row_nbrs[gi]
                push!(s_cv, gj)
                push!(s_sl, sl)
                push!(s_tr, tr)
            end
            cur_p += length(row_nbrs[gi])
            s_rp[li + 1] = cur_p
        end
        subs[p] = _MOSubdomain{T}(
            gids, nloc, g2l, l_cp, l_rv, l_sl, BitVector(l_tr), l_blocks, L,
            l_cp, l_rv, L, s_rp, s_cv, s_sl, BitVector(s_tr),
            Vector{SMatrix{3, 3, T, 9}}(undef, length(s_cv)),
            Vector{SVector{3, T}}(undef, nloc)
        )
    end
    return _MOBlockRAS{T}(P_act, nf, part, subs, zeros(T, P_act))
end

function _mo_factor_ras!(
        ras::_MOBlockRAS{T},
        blocks_gn::Vector{SMatrix{3, 3, T, 9}},
        extra_gn::_MOExtraFaceDiags{T} = _mo_empty_extra_diags(T);
        hint_shift::T = zero(T)
)::T where {T <: AbstractFloat}
    extra_by_sub = [Dict{Int, Vector{Tuple{Int, SMatrix{3, 3, T, 9}}}}() for _ in 1:ras.P]
    extra_cnt = zeros(Int, ras.P)
    if !isempty(extra_gn.da)
        part, subs = ras.part, ras.subs
        @inbounds for k in eachindex(extra_gn.da)
            gi, gj = extra_gn.da[k], extra_gn.db[k]
            p = part[gi]
            p == part[gj] || continue
            li, lj = subs[p].g2l[gi], subs[p].g2l[gj]
            B = extra_gn.B[k]
            if li > lj
                push!(get!(extra_by_sub[p], lj, Tuple{Int, SMatrix{3, 3, T, 9}}[]), (li, B))
                extra_cnt[p] += 1
            elseif lj > li
                push!(
                    get!(extra_by_sub[p], li, Tuple{Int, SMatrix{3, 3, T, 9}}[]),
                    (lj, adjoint(B))
                )
                extra_cnt[p] += 1
            end
        end
    end
    used_sh = ras.used_shifts
    fill!(used_sh, zero(T))
    Threads.@threads for p in 1:ras.P
        sub = ras.subs[p]
        lb, lsl, ltr = sub.l_blocks, sub.l_sl, sub.l_tr
        @inbounds for q in eachindex(lb)
            B = blocks_gn[lsl[q]]
            lb[q] = ltr[q] ? adjoint(B) : B
        end
        if extra_cnt[p] == 0
            fcp, frv, fblk, fL = sub.l_cp, sub.l_rv, lb, sub.L
        else
            fcp, frv, fblk = _mo_merge_csr_extra(
                sub.nloc, sub.l_cp, sub.l_rv, lb, extra_by_sub[p], extra_cnt[p]
            )
            fL = similar(fblk)
        end
        used_sh[p] = _mo_factor_csr_with_shift!(fL, sub.nloc, fcp, frv, fblk, hint_shift)
        sub.f_cp, sub.f_rv, sub.f_L = fcp, frv, fL
    end
    any(s -> s < zero(T), used_sh) && return T(-1.0)
    return maximum(used_sh)
end

function _mo_ras_update_sblocks!(
        ras::_MOBlockRAS{T}, blocks::Vector{SMatrix{3, 3, T, 9}}
)::Nothing where {T <: AbstractFloat}
    Threads.@threads for p in 1:ras.P
        sub = ras.subs[p]
        sb, ssl, str = sub.s_blocks, sub.s_sl, sub.s_tr
        @inbounds for q in eachindex(sb)
            B = blocks[ssl[q]]
            sb[q] = str[q] ? adjoint(B) : B
        end
    end
    return nothing
end

function _mo_ras_mul!(
        y_flat::AbstractVector{T}, ras::_MOBlockRAS{T},
        x_flat::AbstractVector{T}, extra::_MOExtraFaceDiags{T}
)::Nothing where {T <: AbstractFloat}
    Threads.@threads for p in 1:ras.P
        sub = ras.subs[p]
        gids, srp, scv, sblk = sub.gids, sub.s_rp, sub.s_cv, sub.s_blocks
        @inbounds for li in 1:sub.nloc
            acc = zero(SVector{3, T})
            for q in srp[li]:(srp[li + 1] - 1)
                oj = 3 * (scv[q] - 1)
                acc += sblk[q] *
                       SVector{3, T}(x_flat[oj + 1], x_flat[oj + 2], x_flat[oj + 3])
            end
            oi = 3 * (gids[li] - 1)
            y_flat[oi + 1] = acc[1]
            y_flat[oi + 2] = acc[2]
            y_flat[oi + 3] = acc[3]
        end
    end
    _mo_apply_extra_spmv_flat!(y_flat, extra, x_flat)
    return nothing
end

function _mo_ras_ldiv!(
        z_flat::AbstractVector{T}, ras::_MOBlockRAS{T}, r_flat::AbstractVector{T}
)::Nothing where {T <: AbstractFloat}
    Threads.@threads for p in 1:ras.P
        sub = ras.subs[p]
        n, gids, zl = sub.nloc, sub.gids, sub.zloc
        @inbounds for li in 1:n
            oi = 3 * (gids[li] - 1)
            zl[li] = SVector{3, T}(r_flat[oi + 1], r_flat[oi + 2], r_flat[oi + 3])
        end
        _mo_ldiv_csr_ic0!(zl, n, sub.f_cp, sub.f_rv, sub.f_L)
        @inbounds for li in 1:n
            oi = 3 * (gids[li] - 1)
            xi = zl[li]
            z_flat[oi + 1] = xi[1]
            z_flat[oi + 2] = xi[2]
            z_flat[oi + 3] = xi[3]
        end
    end
    return nothing
end

# ---------------------------------------------------------------------------
# Reusable Krylov.jl adapters (cg! / minres!)
# ---------------------------------------------------------------------------
struct _MOSymOp{T <: AbstractFloat, F}
    n::Int
    fn!::F
end
_MOSymOp{T}(n::Int, fn!::F) where {T <: AbstractFloat, F} = _MOSymOp{T, F}(n, fn!)
Base.size(op::_MOSymOp) = (op.n, op.n)
Base.size(op::_MOSymOp, ::Int) = op.n
Base.eltype(::_MOSymOp{T}) where {T} = T
function LinearAlgebra.mul!(y::AbstractVector{T}, op::_MOSymOp{T}, x::AbstractVector{T}) where {T}
    (op.fn!(y, x); y)
end
function LinearAlgebra.ldiv!(y::AbstractVector{T}, op::_MOSymOp{T}, x::AbstractVector{T}) where {T}
    (op.fn!(y, x); y)
end

mutable struct _MOKrylovWork{T <: AbstractFloat, V <: AbstractVector{T}}
    n::Int
    use_threaded_vec::Bool
    b_buf::V
    x_buf::V
    tmp_buf::V
    z_sv::Vector{SVector{3, T}}
    cg_ws::Krylov.CgWorkspace{T, T, V}
    minres_ws::Union{Nothing, Krylov.MinresWorkspace{T, T, V}}
end

function _mo_alloc_krylov_work(
        nf::Int, ras::_MOBlockRAS{T}
)::_MOKrylovWork{T} where {T <: AbstractFloat}
    nd = 3 * nf
    use_t = ras.P >= 4 && nf >= 200_000
    if use_t
        nt = Threads.nthreads()
        b_buf = _MOThreadedVec(zeros(T, nd), nt)
        x_buf = _MOThreadedVec(zeros(T, nd), nt)
        tmp_buf = _MOThreadedVec(zeros(T, nd), nt)
        return _MOKrylovWork{T, _MOThreadedVec{T}}(
            nd, true, b_buf, x_buf, tmp_buf, Vector{SVector{3, T}}(undef, nf),
            Krylov.CgWorkspace(Krylov.KrylovConstructor(b_buf)), nothing
        )
    else
        b_buf = zeros(T, nd)
        x_buf = zeros(T, nd)
        tmp_buf = zeros(T, nd)
        return _MOKrylovWork{T, Vector{T}}(
            nd, false, b_buf, x_buf, tmp_buf, Vector{SVector{3, T}}(undef, nf),
            Krylov.CgWorkspace(Krylov.KrylovConstructor(b_buf)), nothing
        )
    end
end

@inline function _mo_pack_sv!(dst::AbstractVector{T}, src::Vector{SVector{3, T}}) where {T}
    @inbounds for i in eachindex(src)
        o = 3 * (i - 1)
        v = src[i]
        dst[o + 1] = v[1]
        dst[o + 2] = v[2]
        dst[o + 3] = v[3]
    end
    return nothing
end

@inline function _mo_unpack_sv!(dst::Vector{SVector{3, T}}, src::AbstractVector{T}) where {T}
    @inbounds for i in eachindex(dst)
        o = 3 * (i - 1)
        dst[i] = SVector{3, T}(src[o + 1], src[o + 2], src[o + 3])
    end
    return nothing
end

function _mo_krylov_cg_solve!(
        x::Vector{SVector{3, T}},
        kw::_MOKrylovWork{T, V},
        A_edge::Vector{SMatrix{3, 3, T, 9}},
        extra::_MOExtraFaceDiags{T},
        P_ser::_MOBlockIC0{T},
        ras::_MOBlockRAS{T},
        rhs::Vector{SVector{3, T}},
        plan::PostSmoothingPlan{T};
        rel_tol::T = T(0.1),
        maxit::Int = 300,
        linesearch::Bool = false,
        compute_relres::Bool = false
)::Tuple{Int, Bool, T, T, T} where {T <: AbstractFloat, V <: AbstractVector{T}}
    nf = plan.n_free
    nd = 3 * nf
    _mo_pack_sv!(kw.b_buf, rhs)
    use_ras = ras.P >= 2
    use_ras && _mo_ras_update_sblocks!(ras, A_edge)
    t_spmv = Ref(zero(T))
    t_sol = Ref(zero(T))
    cp, rv, z_sv = plan.csr_colptr, plan.csr_rowval, kw.z_sv
    A_op = _MOSymOp{T}(nd, function (y, xv)
        ts = time_ns()
        if use_ras
            _mo_ras_mul!(y, ras, xv, extra)
        else
            _mo_block_spmv_raw_flat!(y, A_edge, xv, nf, cp, rv)
            _mo_apply_extra_spmv_flat!(y, extra, xv)
        end
        t_spmv[] += T((time_ns() - ts) * 1.0e-9)
        return y
    end)
    M_op = _MOSymOp{T}(nd,
        function (y, xv)
            ts = time_ns()
            use_ras ? _mo_ras_ldiv!(y, ras, xv) :
            _mo_apply_block_ic0_flat!(y, P_ser, xv, z_sv)
            t_sol[] += T((time_ns() - ts) * 1.0e-9)
            return y
        end)
    Krylov.cg!(
        kw.cg_ws, A_op, kw.b_buf;
        M = M_op, ldiv = true, atol = zero(T), rtol = rel_tol,
        itmax = maxit, linesearch = linesearch
    )
    stats = kw.cg_ws.stats
    hit_neg = stats.indefinite || stats.npcCount > 0
    _mo_unpack_sv!(x, kw.cg_ws.x)
    rel = zero(T)
    if compute_relres
        bnorm = max(norm(kw.b_buf), T(1.0e-30))
        mul!(kw.tmp_buf, A_op, kw.cg_ws.x)
        axpy!(-one(T), kw.b_buf, kw.tmp_buf)
        rel = norm(kw.tmp_buf) / bnorm
    end
    return (stats.niter, hit_neg, rel, t_spmv[], t_sol[])
end

function _mo_krylov_minres_solve!(
        lam::Vector{SVector{3, T}},
        kw::_MOKrylovWork{T, V},
        A_edge::Vector{SMatrix{3, 3, T, 9}},
        extra::_MOExtraFaceDiags{T},
        P_ser::_MOBlockIC0{T},
        ras::_MOBlockRAS{T},
        rhs::Vector{SVector{3, T}},
        plan::PostSmoothingPlan{T};
        tol::T = T(1.0e-10),
        maxit::Int = 1000
)::Tuple{Int, T} where {T <: AbstractFloat, V <: AbstractVector{T}}
    nf = plan.n_free
    nd = 3 * nf
    _mo_pack_sv!(kw.b_buf, rhs)
    bnorm = norm(kw.b_buf)
    if bnorm <= T(1.0e-30)
        fill!(lam, zero(SVector{3, T}))
        return (0, zero(T))
    end
    if kw.minres_ws === nothing
        kw.minres_ws = Krylov.MinresWorkspace(Krylov.KrylovConstructor(kw.b_buf))
    end
    ws = kw.minres_ws::Krylov.MinresWorkspace{T, T, V}
    use_ras = ras.P >= 2
    use_ras && _mo_ras_update_sblocks!(ras, A_edge)
    cp, rv, z_sv = plan.csr_colptr, plan.csr_rowval, kw.z_sv
    A_op = _MOSymOp{T}(nd, function (y, xv)
        if use_ras
            _mo_ras_mul!(y, ras, xv, extra)
        else
            _mo_block_spmv_raw_flat!(y, A_edge, xv, nf, cp, rv)
            _mo_apply_extra_spmv_flat!(y, extra, xv)
        end
        return y
    end)
    M_op = _MOSymOp{T}(nd,
        function (y, xv)
            use_ras ? _mo_ras_ldiv!(y, ras, xv) : _mo_apply_block_ic0_flat!(y, P_ser, xv, z_sv)
            return y
        end)
    # Iterative refinement in Euclidean norm: Krylov.minres! stops in M^{-1}-norm,
    # which can underestimate ||b - A x||_2 on strongly anisotropic BL-weighted RHS.
    Krylov.minres!(
        ws, A_op, kw.b_buf;
        M = M_op, ldiv = true, atol = zero(T), rtol = tol,
        etol = zero(T), conlim = T(Inf), itmax = maxit
    )
    copyto!(kw.x_buf, ws.x)
    mul!(kw.tmp_buf, A_op, kw.x_buf)
    axpby!(one(T), kw.b_buf, -one(T), kw.tmp_buf)
    rel = norm(kw.tmp_buf) / bnorm
    n_it = ws.stats.niter
    for _ in 1:4
        (rel <= tol || n_it >= maxit) && break
        rem_it = max(1, maxit - n_it)
        step_rtol = max(eps(T), min(tol, T(0.25) * (tol / max(rel, eps(T)))))
        Krylov.minres!(
            ws, A_op, kw.tmp_buf;
            M = M_op, ldiv = true, atol = zero(T), rtol = step_rtol,
            etol = zero(T), conlim = T(Inf), itmax = rem_it
        )
        axpy!(one(T), ws.x, kw.x_buf)
        n_it += ws.stats.niter
        mul!(kw.tmp_buf, A_op, kw.x_buf)
        axpby!(one(T), kw.b_buf, -one(T), kw.tmp_buf)
        rel = norm(kw.tmp_buf) / bnorm
    end
    _mo_unpack_sv!(lam, kw.x_buf)
    return (n_it, rel)
end
