"""
    BarycentricPoint{T<:AbstractFloat}

Immutable constant embedding of a surface query point inside triangle `(v1, v2, v3)` with
barycentric weights `(w1, w2, w3)`.
"""
struct BarycentricPoint{T <: AbstractFloat}
    v1::Int
    v2::Int
    v3::Int
    w1::T
    w2::T
    w3::T
end

"""
    eval_barycentric_point(X_surf::AbstractMatrix{T}, bp::BarycentricPoint{T}) -> SVector{3, T}

Evaluate the 3D position of embedded point `bp` on deformed surface coordinates `X_surf`.
Zero heap allocations and natively Enzyme Forward/Reverse differentiable.
"""
@inline function eval_barycentric_point(
        X_surf::AbstractMatrix{T},
        bp::BarycentricPoint{T}
)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds begin
        x = bp.w1 * X_surf[1, bp.v1] + bp.w2 * X_surf[1, bp.v2] + bp.w3 * X_surf[1, bp.v3]
        y = bp.w1 * X_surf[2, bp.v1] + bp.w2 * X_surf[2, bp.v2] + bp.w3 * X_surf[2, bp.v3]
        z = bp.w1 * X_surf[3, bp.v1] + bp.w2 * X_surf[3, bp.v2] + bp.w3 * X_surf[3, bp.v3]
        return SVector{3, T}(x, y, z)
    end
end

"""
    n_constraint_outputs(c::AbstractGeometricConstraint) -> Int

Return the number of scalar constraint values written by [`eval_constraint!`](@ref).
"""
function n_constraint_outputs end

"""
    eval_constraint!(g_out, offset, c::AbstractGeometricConstraint, X_surf) -> Int

Evaluate geometric constraint `c` on deformed surface matrix `X_surf`, writing its outputs
into `g_out[offset:(offset + n_constraint_outputs(c) - 1)]`, and return the next free
1-based index `offset + n_constraint_outputs(c)`.
"""
function eval_constraint! end

"""
    ConstraintSet{C<:Tuple}

Concrete heterogeneous tuple of [`AbstractGeometricConstraint`](@ref) entries evaluated
via compile-time unrolling for zero runtime dispatch overhead and direct Enzyme AD
compatibility.
"""
struct ConstraintSet{C <: Tuple}
    constraints::C

    function ConstraintSet(constraints::C) where {C <: Tuple}
        for c in constraints
            c isa AbstractGeometricConstraint || throw(
                ArgumentError("All entries of `ConstraintSet` must subtype `AbstractGeometricConstraint`.")
            )
        end
        return new{C}(constraints)
    end
end

ConstraintSet(cs::AbstractGeometricConstraint...) = ConstraintSet(cs)

@inline _n_total_outputs(::Tuple{})::Int = 0
@inline _n_total_outputs(cs::Tuple)::Int = n_constraint_outputs(first(cs)) +
                                           _n_total_outputs(Base.tail(cs))

"""
    n_total_outputs(cset::ConstraintSet) -> Int

Return the total number of scalar constraint outputs across all entries in `cset`.
"""
@inline n_total_outputs(cset::ConstraintSet)::Int = _n_total_outputs(cset.constraints)

@inline _eval_constraints_unrolled!(
    ::AbstractVector{T},
    ::Int,
    ::Tuple{},
    ::AbstractMatrix{T}
) where {T <: AbstractFloat} = nothing
@inline function _eval_constraints_unrolled!(
        g_out::AbstractVector{T},
        offset::Int,
        cs::Tuple,
        X_surf::AbstractMatrix{T}
) where {T <: AbstractFloat}
    next_off = eval_constraint!(g_out, offset, first(cs), X_surf)
    return _eval_constraints_unrolled!(g_out, next_off, Base.tail(cs), X_surf)
end

"""
    eval_constraints!(g_out, cset::ConstraintSet, X_surf)

Evaluate every constraint in `cset` sequentially into `g_out` with zero heap allocations.
Returns `nothing`.
"""
function eval_constraints!(
        g_out::AbstractVector{T},
        cset::ConstraintSet,
        X_surf::AbstractMatrix{T}
) where {T <: AbstractFloat}
    n_tot = n_total_outputs(cset)
    length(g_out) == n_tot ||
        throw(ArgumentError("`g_out` length ($(length(g_out))) must equal `n_total_outputs(cset)` ($n_tot)."))
    _eval_constraints_unrolled!(g_out, 1, cset.constraints, X_surf)
    return nothing
end

"""
    constraints_jvp!(dg_out, cset::ConstraintSet, X_surf, dX_surf)

Compute the forward-mode Jacobian-vector product `dg_out = (∂g/∂X_surf) * dX_surf` using
Enzyme forward mode. Overwrites `dg_out` and returns `nothing`.
"""
function constraints_jvp!(
        dg_out::AbstractVector{T},
        cset::ConstraintSet,
        X_surf::AbstractMatrix{T},
        dX_surf::AbstractMatrix{T}
) where {T <: AbstractFloat}
    n_tot = n_total_outputs(cset)
    length(dg_out) == n_tot ||
        throw(ArgumentError("`dg_out` length ($(length(dg_out))) must equal `n_total_outputs(cset)` ($n_tot)."))
    size(X_surf, 1) == 3 ||
        throw(ArgumentError("`X_surf` must have 3 rows, got $(size(X_surf, 1))."))
    size(dX_surf) == size(X_surf) ||
        throw(ArgumentError("`dX_surf` size must match `X_surf` size."))
    g_buf = zeros(T, n_tot)
    fill!(dg_out, zero(T))
    Enzyme.autodiff(
        Enzyme.Forward,
        eval_constraints!,
        Duplicated(g_buf, dg_out),
        Const(cset),
        Duplicated(X_surf, dX_surf)
    )
    return nothing
end

"""
    constraints_vjp!(X_surf_bar, cset::ConstraintSet, X_surf, g_bar)

Compute the reverse-mode vector-Jacobian product `X_surf_bar = (∂g/∂X_surf)' * g_bar`
using Enzyme reverse mode. Overwrites `X_surf_bar` (zeroed before accumulation) and leaves
caller `g_bar` unmodified. Returns `nothing`.
"""
function constraints_vjp!(
        X_surf_bar::AbstractMatrix{T},
        cset::ConstraintSet,
        X_surf::AbstractMatrix{T},
        g_bar::AbstractVector{T}
) where {T <: AbstractFloat}
    n_tot = n_total_outputs(cset)
    length(g_bar) == n_tot ||
        throw(ArgumentError("`g_bar` length ($(length(g_bar))) must equal `n_total_outputs(cset)` ($n_tot)."))
    size(X_surf, 1) == 3 ||
        throw(ArgumentError("`X_surf` must have 3 rows, got $(size(X_surf, 1))."))
    size(X_surf_bar) == size(X_surf) ||
        throw(ArgumentError("`X_surf_bar` size must match `X_surf` size."))
    fill!(X_surf_bar, zero(T))
    g_buf = zeros(T, n_tot)
    g_seed = copy(g_bar)
    Enzyme.autodiff(
        Enzyme.Reverse,
        eval_constraints!,
        Duplicated(g_buf, g_seed),
        Const(cset),
        Duplicated(X_surf, X_surf_bar)
    )
    return nothing
end
