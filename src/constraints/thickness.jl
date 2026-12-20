"""
    ThicknessConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint

Offline-embedded Euclidean thickness constraint evaluating opposing barycentric surface
pairs `(p_lo, p_hi)` captured once at baseline via two-sided ray-BVH casting. Supports
raw vector output (`:raw`) or smooth shift-stabilized KS aggregation (`:ks`) with
`:min` or `:max` sense. Zero online ray casting and zero heap allocations.
"""
struct ThicknessConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    pairs::Vector{Tuple{BarycentricPoint{T}, BarycentricPoint{T}}}
    aggregation::Symbol
    ks_rho::T
    relative::Bool
    ref_values::Vector{T}
    ref_scalar::T
    sense::Symbol
end

@inline function _thickness_val(
        X_surf::AbstractMatrix{T},
        pair::Tuple{BarycentricPoint{T}, BarycentricPoint{T}}
)::T where {T <: AbstractFloat}
    p_lo = eval_barycentric_point(X_surf, pair[1])
    p_hi = eval_barycentric_point(X_surf, pair[2])
    d = p_hi - p_lo
    d_sq = dot(d, d)
    return d_sq > zero(T) ? sqrt(d_sq) : zero(T)
end

@inline function _validate_thickness_opts(
        aggregation::Symbol, ks_rho::T, sense::Symbol
) where {T <: AbstractFloat}
    (aggregation === :raw || aggregation === :ks) ||
        throw(ArgumentError("`aggregation` must be :raw or :ks, got :$aggregation."))
    ks_rho > zero(T) || throw(ArgumentError("`ks_rho` must be > 0, got $ks_rho."))
    (sense === :min || sense === :max) ||
        throw(ArgumentError("`sense` must be :min or :max, got :$sense."))
    return nothing
end

"""
    build_thickness_constraint(name, X_surf0, pairs; aggregation = :raw, ks_rho = 50.0, relative = false, sense = :min) -> ThicknessConstraint{T}

Construct a [`ThicknessConstraint`](@ref) directly from pre-embedded opposing
[`BarycentricPoint`](@ref) pairs.
"""
function build_thickness_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        pairs::Vector{Tuple{BarycentricPoint{T}, BarycentricPoint{T}}};
        aggregation::Symbol = :raw,
        ks_rho::T = T(50.0),
        relative::Bool = false,
        sense::Symbol = :min
)::ThicknessConstraint{T} where {T <: AbstractFloat}
    !isempty(pairs) ||
        throw(ArgumentError("ThicknessConstraint `$name` requires at least one pair."))
    _validate_thickness_opts(aggregation, ks_rho, sense)
    n = length(pairs)
    refs = Vector{T}(undef, n)
    @inbounds for k in 1:n
        tk = _thickness_val(X_surf0, pairs[k])
        (!relative || tk > floatmin(T)) || throw(
            ArgumentError("Relative ThicknessConstraint `$name` has zero baseline at pair $k.")
        )
        refs[k] = tk
    end
    ref_sc = sense === :min ? minimum(refs) : maximum(refs)
    return ThicknessConstraint{T}(
        String(name), pairs, aggregation, ks_rho, relative, refs, ref_sc, sense
    )
end

"""
    build_thickness_0d(name, trimesh, origins, dir; aggregation = :raw, ks_rho = 50.0, relative = false, sense = :min, tol = 1e-10) -> ThicknessConstraint{T}

Construct a point-wise (0D) [`ThicknessConstraint`](@ref) by casting two-sided rays
along `dir` through one or more `origins` against `trimesh`.
"""
function build_thickness_0d(
        name::AbstractString,
        trimesh::SurfaceTriMesh{T},
        origins::Vector{SVector{3, T}},
        dir::SVector{3, T};
        aggregation::Symbol = :raw,
        ks_rho::T = T(50.0),
        relative::Bool = false,
        sense::Symbol = :min,
        tol::T = T(1e-10)
)::ThicknessConstraint{T} where {T <: AbstractFloat}
    !isempty(origins) || throw(ArgumentError("`origins` must not be empty."))
    pairs = Vector{Tuple{BarycentricPoint{T}, BarycentricPoint{T}}}(undef, length(origins))
    @inbounds for k in eachindex(origins)
        pairs[k] = embed_opposing_pair(trimesh, origins[k], dir; tol = tol)
    end
    return build_thickness_constraint(
        name, trimesh.coords0, pairs;
        aggregation = aggregation, ks_rho = ks_rho, relative = relative, sense = sense
    )
end

function build_thickness_0d(
        name::AbstractString,
        trimesh::SurfaceTriMesh{T},
        origin::SVector{3, T},
        dir::SVector{3, T};
        kwargs...
)::ThicknessConstraint{T} where {T <: AbstractFloat}
    return build_thickness_0d(name, trimesh, SVector{3, T}[origin], dir; kwargs...)
end

"""
    build_thickness_1d(name, trimesh, p_start, p_end, n_pts, dir; aggregation = :raw, ks_rho = 50.0, relative = false, sense = :min, tol = 1e-10) -> ThicknessConstraint{T}

Construct a line-sampled (1D) [`ThicknessConstraint`](@ref) across `n_pts >= 2`
uniformly spaced ray origins from `p_start` to `p_end` along `dir`.
"""
function build_thickness_1d(
        name::AbstractString,
        trimesh::SurfaceTriMesh{T},
        p_start::SVector{3, T},
        p_end::SVector{3, T},
        n_pts::Int,
        dir::SVector{3, T};
        aggregation::Symbol = :raw,
        ks_rho::T = T(50.0),
        relative::Bool = false,
        sense::Symbol = :min,
        tol::T = T(1e-10)
)::ThicknessConstraint{T} where {T <: AbstractFloat}
    n_pts >= 2 || throw(ArgumentError("`n_pts` must be >= 2, got $n_pts."))
    origins = Vector{SVector{3, T}}(undef, n_pts)
    inv_nm1 = one(T) / T(n_pts - 1)
    @inbounds for k in 1:n_pts
        s = T(k - 1) * inv_nm1
        origins[k] = (one(T) - s) * p_start + s * p_end
    end
    return build_thickness_0d(
        name, trimesh, origins, dir;
        aggregation = aggregation, ks_rho = ks_rho, relative = relative,
        sense = sense, tol = tol
    )
end

"""
    build_thickness_2d(name, trimesh, p00, p10, p01, p11, n_u, n_v, dir; aggregation = :raw, ks_rho = 50.0, relative = false, sense = :min, tol = 1e-10) -> ThicknessConstraint{T}

Construct a grid-sampled (2D) [`ThicknessConstraint`](@ref) across a bilinear
`n_u × n_v` array of ray origins along `dir` against `trimesh`.
"""
function build_thickness_2d(
        name::AbstractString,
        trimesh::SurfaceTriMesh{T},
        p00::SVector{3, T},
        p10::SVector{3, T},
        p01::SVector{3, T},
        p11::SVector{3, T},
        n_u::Int,
        n_v::Int,
        dir::SVector{3, T};
        aggregation::Symbol = :raw,
        ks_rho::T = T(50.0),
        relative::Bool = false,
        sense::Symbol = :min,
        tol::T = T(1e-10)
)::ThicknessConstraint{T} where {T <: AbstractFloat}
    (n_u >= 2 && n_v >= 2) ||
        throw(ArgumentError("Grid dimensions must satisfy n_u >= 2 and n_v >= 2."))
    origins = Vector{SVector{3, T}}(undef, n_u * n_v)
    idx = 0
    inv_u = one(T) / T(n_u - 1)
    inv_v = one(T) / T(n_v - 1)
    @inbounds for j in 1:n_v, i in 1:n_u

        u = T(i - 1) * inv_u
        v = T(j - 1) * inv_v
        idx += 1
        origins[idx] = (one(T) - u) * (one(T) - v) * p00 +
                       u * (one(T) - v) * p10 +
                       (one(T) - u) * v * p01 +
                       u * v * p11
    end
    return build_thickness_0d(
        name, trimesh, origins, dir;
        aggregation = aggregation, ks_rho = ks_rho, relative = relative,
        sense = sense, tol = tol
    )
end

@inline function n_constraint_outputs(c::ThicknessConstraint)::Int
    return c.aggregation === :ks ? 1 : length(c.pairs)
end

"""
    eval_constraint!(g_out, offset, c::ThicknessConstraint, X_surf) -> Int

Evaluate Euclidean thicknesses across all embedded pairs of `c` into
`g_out[offset:(offset + n_constraint_outputs(c) - 1)]`, returning the next free 1-based
index `offset + n_constraint_outputs(c)`. For `:ks`, performs a zero-alloc two-pass
shift-stabilized log-sum-exp directly over the pairs (no temporary vector).
"""
function eval_constraint!(
        g_out::AbstractVector{T}, offset::Int, c::ThicknessConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    pairs = c.pairs
    refs = c.ref_values
    rel = c.relative
    n = length(pairs)
    if c.aggregation === :raw
        @inbounds for k in 1:n
            tk = _thickness_val(X_surf, pairs[k])
            g_out[offset + k - 1] = scale_constraint_value(tk, refs[k], rel)
        end
        return offset + n
    end

    # Zero-allocation two-pass shift-stabilized KS (smooth for both :min and :max).
    rho = c.ks_rho
    sgn = c.sense === :min ? -one(T) : one(T)
    m = -typemax(T)
    @inbounds for k in 1:n
        vk = sgn * scale_constraint_value(_thickness_val(X_surf, pairs[k]), refs[k], rel)
        vk > m && (m = vk)
    end
    acc = zero(T)
    @inbounds for k in 1:n
        vk = sgn * scale_constraint_value(_thickness_val(X_surf, pairs[k]), refs[k], rel)
        acc += exp(rho * (vk - m))
    end
    @inbounds g_out[offset] = sgn * (m + log(acc) / rho)
    return offset + 1
end
