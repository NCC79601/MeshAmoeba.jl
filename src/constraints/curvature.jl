"""
    menger_curvature_sq(q1::SVector{3, T}, q2::SVector{3, T}, q3::SVector{3, T}) -> T

Compute the rational squared Menger curvature of triplet `(q1, q2, q3)`:

`kappa^2 = 4 * ||(q2 - q1) x (q3 - q1)||^2 / (||q1 - q2||^2 * ||q2 - q3||^2 * ||q3 - q1||^2)`

Requires zero square roots, equals `0` smoothly with zero derivative at collinear/flat
configurations, and guards against degenerate zero-length edges.
"""
@inline function menger_curvature_sq(
        q1::SVector{3, T},
        q2::SVector{3, T},
        q3::SVector{3, T}
)::T where {T <: AbstractFloat}
    e12 = q2 - q1
    e13 = q3 - q1
    e23 = q3 - q2
    l12 = dot(e12, e12)
    l23 = dot(e23, e23)
    l13 = dot(e13, e13)
    denom = l12 * l23 * l13
    denom <= floatmin(T) && return zero(T)
    c = cross(e12, e13)
    return T(4) * dot(c, c) / denom
end

"""
    MengerCurvatureSqConstraint{T<:AbstractFloat}

Differentiable squared Menger curvature constraint over an ordered list of embedded
surface triplets. Supports `:raw` (one output per triplet) and `:ks` (single smooth
maximum output via [`ks_max`](@ref)) aggregation modes.
"""
struct MengerCurvatureSqConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    triplets::Vector{NTuple{3, BarycentricPoint{T}}}
    aggregation::Symbol
    ks_rho::T
    relative::Bool
    ref_values::Vector{T}
    ref_scalar::T
end

"""
    build_menger_curvature_constraint(name, X_surf0, triplets; aggregation = :raw, ks_rho = 50.0, relative = false) -> MengerCurvatureSqConstraint
    build_menger_curvature_constraint(name, X_surf0, vertex_indices::AbstractVector{Int}; kwargs...) -> MengerCurvatureSqConstraint

Construct a [`MengerCurvatureSqConstraint`](@ref) from explicit vertex-index triplets or
an ordered polyline of surface vertex indices (using sliding triplets `(i-1, i, i+1)`).
"""
function build_menger_curvature_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        triplets::AbstractVector{NTuple{3, Int}};
        aggregation::Symbol = :raw,
        ks_rho::Real = 50.0,
        relative::Bool = false
)::MengerCurvatureSqConstraint{T} where {T <: AbstractFloat}
    isempty(strip(name)) && throw(ArgumentError("Constraint name must not be empty."))
    isempty(triplets) &&
        throw(ArgumentError("`MengerCurvatureSqConstraint` requires at least one triplet."))
    aggregation in (:raw, :ks) ||
        throw(ArgumentError("`aggregation` must be `:raw` or `:ks`, got `:$aggregation`."))
    trho = T(ks_rho)
    trho > zero(T) || throw(ArgumentError("`ks_rho` must be positive, got $ks_rho."))
    n_surf = size(X_surf0, 2)

    bp_triplets = Vector{NTuple{3, BarycentricPoint{T}}}(undef, length(triplets))
    ref_vals = Vector{T}(undef, length(triplets))
    for (i, (a, b, c)) in enumerate(triplets)
        (1 <= a <= n_surf && 1 <= b <= n_surf && 1 <= c <= n_surf) ||
            throw(ArgumentError("Triplet index out of bounds in `$name`: ($a, $b, $c)."))
        bp1 = BarycentricPoint{T}(a, a, a, one(T), zero(T), zero(T))
        bp2 = BarycentricPoint{T}(b, b, b, one(T), zero(T), zero(T))
        bp3 = BarycentricPoint{T}(c, c, c, one(T), zero(T), zero(T))
        bp_triplets[i] = (bp1, bp2, bp3)
        q1 = eval_barycentric_point(X_surf0, bp1)
        q2 = eval_barycentric_point(X_surf0, bp2)
        q3 = eval_barycentric_point(X_surf0, bp3)
        ref_vals[i] = menger_curvature_sq(q1, q2, q3)
    end

    if relative
        if aggregation == :raw
            all(v -> v > floatmin(T), ref_vals) || throw(
                ArgumentError("Relative `:raw` curvature requires strictly positive baseline curvature.")
            )
        end
    end
    ref_scalar = aggregation == :ks ? ks_max(ref_vals, trho) : one(T)
    if relative && aggregation == :ks
        ref_scalar > floatmin(T) || throw(
            ArgumentError("Relative `:ks` curvature requires positive baseline KS curvature.")
        )
    end
    return MengerCurvatureSqConstraint{T}(
        String(name), bp_triplets, aggregation, trho, relative,
        ref_vals, ref_scalar
    )
end

function build_menger_curvature_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        vertex_indices::AbstractVector{Int};
        aggregation::Symbol = :raw,
        ks_rho::Real = 50.0,
        relative::Bool = false
)::MengerCurvatureSqConstraint{T} where {T <: AbstractFloat}
    length(vertex_indices) >= 3 ||
        throw(ArgumentError("Ordered `vertex_indices` requires at least 3 vertices."))
    triplets = [(vertex_indices[i - 1], vertex_indices[i], vertex_indices[i + 1])
                for i in 2:(length(vertex_indices) - 1)]
    return build_menger_curvature_constraint(
        name, X_surf0, triplets;
        aggregation = aggregation, ks_rho = ks_rho, relative = relative
    )
end

@inline function n_constraint_outputs(c::MengerCurvatureSqConstraint)::Int
    return c.aggregation == :ks ? 1 : length(c.triplets)
end

function eval_constraint!(
        g_out::AbstractVector{T},
        offset::Int,
        c::MengerCurvatureSqConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    nt = length(c.triplets)
    if c.aggregation == :raw
        @inbounds for i in 1:nt
            bp1, bp2, bp3 = c.triplets[i]
            k2 = menger_curvature_sq(
                eval_barycentric_point(X_surf, bp1),
                eval_barycentric_point(X_surf, bp2),
                eval_barycentric_point(X_surf, bp3)
            )
            g_out[offset + i - 1] = scale_constraint_value(k2, c.ref_values[i], c.relative)
        end
        return offset + nt
    else
        # Zero-allocation two-pass shift-stabilized KS loop (stateless under Const Enzyme).
        rho = c.ks_rho
        m = -typemax(T)
        @inbounds for i in 1:nt
            bp1, bp2, bp3 = c.triplets[i]
            ki = menger_curvature_sq(
                eval_barycentric_point(X_surf, bp1),
                eval_barycentric_point(X_surf, bp2),
                eval_barycentric_point(X_surf, bp3)
            )
            ki > m && (m = ki)
        end
        acc = zero(T)
        @inbounds for i in 1:nt
            bp1, bp2, bp3 = c.triplets[i]
            ki = menger_curvature_sq(
                eval_barycentric_point(X_surf, bp1),
                eval_barycentric_point(X_surf, bp2),
                eval_barycentric_point(X_surf, bp3)
            )
            acc += exp(rho * (ki - m))
        end
        kv = m + log(acc) / rho
        @inbounds g_out[offset] = scale_constraint_value(kv, c.ref_scalar, c.relative)
        return offset + 1
    end
end
