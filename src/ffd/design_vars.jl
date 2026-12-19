@inline function _rodrigues_unit(
        a::SVector{
            3, T}, angle::T)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    s, c = sin(angle), cos(angle)
    omc = one(T) - c
    ax, ay, az = a[1], a[2], a[3]
    return SMatrix{3, 3, T, 9}(
        c + ax * ax * omc, ay * ax * omc + az * s, az * ax * omc - ay * s,
        ax * ay * omc - az * s, c + ay * ay * omc, az * ay * omc + ax * s,
        ax * az * omc + ay * s, ay * az * omc - ax * s, c + az * az * omc
    )
end

"""
    rodrigues_matrix(axis::SVector{3, T}, angle::T) -> SMatrix{3, 3, T, 9}

Compute the exact 3D rotation matrix about `axis` by `angle` radians using the
closed-form Rodrigues formula (`C^∞` at `angle = 0`, zero-allocation, AD-safe).
"""
function rodrigues_matrix(
        axis::SVector{
            3, T}, angle::T)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    nrm = norm(axis)
    nrm > zero(T) || throw(ArgumentError("Rotation axis must be non-zero."))
    return _rodrigues_unit(axis / nrm, angle)
end

@inline function _norm_axis3(axis::SVector{3, T},
        label::AbstractString)::SVector{3, T} where {T <: AbstractFloat}
    nrm = norm(axis)
    nrm > zero(T) || throw(ArgumentError("$label axis must be non-zero."))
    return axis / nrm
end

@inline function _make_1d_bounds(bounds::Tuple{Real, Real},
        ::Type{T})::Tuple{Vector{T}, Vector{T}} where {T <: AbstractFloat}
    lo, hi = T(bounds[1]), T(bounds[2])
    lo <= hi || throw(ArgumentError("Lower bound ($lo) must not exceed upper bound ($hi)."))
    return (T[lo], T[hi])
end

@inline function _check_indices(indices::Vector{Int}, label::AbstractString)
    all(>(0), indices) || throw(ArgumentError("$label indices must be positive."))
    return nothing
end

"""
    BareCPDV{T <: AbstractFloat} <: AbstractDesignVariable

Direct displacement operator moving each `(index, component)` control-point entry by
`scale * α[k]`.
"""
struct BareCPDV{T <: AbstractFloat} <: AbstractDesignVariable
    name::String
    indices::Vector{Int}
    components::Vector{Int}
    scale::T
    bounds::Tuple{Vector{T}, Vector{T}}
end

function BareCPDV(
        name::AbstractString, indices::Vector{Int}, components::Vector{Int};
        scale::T = 1.0, bounds::Union{Tuple{Real, Real}, Tuple{Vector{T}, Vector{T}}} = (
            -Inf, Inf)
) where {T <: AbstractFloat}
    _check_indices(indices, "BareCPDV")
    (!isempty(components) && all(c -> 1 <= c <= 3, components) && allunique(components)) ||
        throw(ArgumentError("BareCPDV components must be unique integers in 1:3."))
    np = length(indices) * length(components)
    b = bounds isa Tuple{Real, Real} ? (fill(T(bounds[1]), np), fill(T(bounds[2]), np)) :
        bounds
    length(b[1]) == np && length(b[2]) == np ||
        throw(ArgumentError("Bounds length must equal $np."))
    return BareCPDV{T}(String(name), indices, components, scale, b)
end

"""
    LocalShiftDV{T <: AbstractFloat} <: AbstractDesignVariable

Rigid translation of selected points along unit `direction` by `scale * α[1]`.
"""
struct LocalShiftDV{T <: AbstractFloat} <: AbstractDesignVariable
    name::String
    indices::Vector{Int}
    direction::SVector{3, T}
    scale::T
    bounds::Tuple{Vector{T}, Vector{T}}
end

function LocalShiftDV(
        name::AbstractString, indices::Vector{Int}, direction::SVector{3, T};
        scale::T = one(T), bounds::Tuple{Real, Real} = (-Inf, Inf)
) where {T <: AbstractFloat}
    _check_indices(indices, "LocalShiftDV")
    return LocalShiftDV{T}(String(name), indices, _norm_axis3(direction, "LocalShiftDV"),
        scale, _make_1d_bounds(bounds, T))
end

"""
    SectionTwistDV{T <: AbstractFloat} <: AbstractDesignVariable

Exact Rodrigues rotation of selected points about `(origin, axis)` by `scale * α[1]` radians.
"""
struct SectionTwistDV{T <: AbstractFloat} <: AbstractDesignVariable
    name::String
    indices::Vector{Int}
    origin::SVector{3, T}
    axis::SVector{3, T}
    scale::T
    bounds::Tuple{Vector{T}, Vector{T}}
end

function SectionTwistDV(
        name::AbstractString, indices::Vector{Int}, origin::SVector{3, T}, axis::SVector{
            3, T};
        scale::T = one(T), bounds::Tuple{Real, Real} = (-Inf, Inf)
) where {T <: AbstractFloat}
    _check_indices(indices, "SectionTwistDV")
    return SectionTwistDV{T}(
        String(name), indices, origin, _norm_axis3(axis, "SectionTwistDV"),
        scale, _make_1d_bounds(bounds, T))
end

function SectionTwistDV(
        name::AbstractString, indices::Vector{Int}, ref::RefAxis{T}; scale::T = one(T),
        bounds::Tuple{Real, Real} = (-Inf, Inf)) where {T <: AbstractFloat}
    SectionTwistDV(name, indices, ref.origin, ref.direction; scale = scale, bounds = bounds)
end

"""
    SectionScaleDV{T <: AbstractFloat} <: AbstractDesignVariable

Local scaling of selected points relative to `origin` in orthonormal frame `axes` along
directions enabled by `scale_mask` using factor `1 + scale * α[1]`.
"""
struct SectionScaleDV{T <: AbstractFloat} <: AbstractDesignVariable
    name::String
    indices::Vector{Int}
    origin::SVector{3, T}
    axes::SMatrix{3, 3, T, 9}
    scale_mask::SVector{3, T}
    scale::T
    bounds::Tuple{Vector{T}, Vector{T}}
end

function SectionScaleDV(
        name::AbstractString, indices::Vector{Int}, origin::SVector{3, T};
        axes::SMatrix{3, 3, T, 9} = SMatrix{3, 3, T, 9}(
            one(T), 0, 0, 0, one(T), 0, 0, 0, one(T)),
        scale_mask::SVector{3, T} = SVector{3, T}(one(T), one(T), one(T)),
        scale::T = one(T), bounds::Tuple{Real, Real} = (-Inf, Inf)
) where {T <: AbstractFloat}
    _check_indices(indices, "SectionScaleDV")
    norm(transpose(axes) * axes - I) < T(1e-10) ||
        throw(ArgumentError("SectionScaleDV axes must be orthonormal."))
    return SectionScaleDV{T}(
        String(name), indices, origin, axes, scale_mask, scale, _make_1d_bounds(bounds, T))
end

"""
    RigidAxisRotationDV{T <: AbstractFloat} <: AbstractDesignVariable

Exact rigid-body Rodrigues rotation of a control-point block or surface node set about a
hinge axis `(origin, axis)` by `scale * α[1]` radians. Constructible directly from `RefAxis`.
"""
struct RigidAxisRotationDV{T <: AbstractFloat} <: AbstractDesignVariable
    name::String
    indices::Vector{Int}
    origin::SVector{3, T}
    axis::SVector{3, T}
    scale::T
    bounds::Tuple{Vector{T}, Vector{T}}
end

function RigidAxisRotationDV(
        name::AbstractString, indices::Vector{Int}, origin::SVector{3, T}, axis::SVector{
            3, T};
        scale::T = one(T), bounds::Tuple{Real, Real} = (-Inf, Inf)
) where {T <: AbstractFloat}
    _check_indices(indices, "RigidAxisRotationDV")
    return RigidAxisRotationDV{T}(
        String(name), indices, origin, _norm_axis3(axis, "RigidAxisRotationDV"),
        scale, _make_1d_bounds(bounds, T))
end

function RigidAxisRotationDV(
        name::AbstractString, indices::Vector{Int}, ref::RefAxis{T}; scale::T = one(T),
        bounds::Tuple{Real, Real} = (-Inf, Inf)) where {T <: AbstractFloat}
    RigidAxisRotationDV(
        name, indices, ref.origin, ref.direction; scale = scale, bounds = bounds)
end

"""
    n_params(dv::AbstractDesignVariable) -> Int

Return the number of scalar parameters owned by design variable `dv`.
"""
n_params(dv::BareCPDV)::Int = length(dv.indices) * length(dv.components)
n_params(::Union{
    LocalShiftDV, SectionTwistDV, SectionScaleDV, RigidAxisRotationDV})::Int = 1

"""
    total_dv_params(dvs) -> Int

Return the total number of scalar parameters across a tuple or vector of design variables.
"""
total_dv_params(::Tuple{})::Int = 0
total_dv_params(dvs::Tuple)::Int = n_params(first(dvs)) + total_dv_params(Base.tail(dvs))
total_dv_params(dvs::AbstractVector{<:AbstractDesignVariable})::Int = sum(n_params, dvs; init = 0)

@inline function _apply_dv_at!(P::Matrix{T}, dv::BareCPDV{T}, α::AbstractVector{T},
        offset::Int) where {T <: AbstractFloat}
    k = offset
    @inbounds for idx in dv.indices, comp in dv.components

        k += 1
        P[comp, idx] += dv.scale * α[k]
    end
    return nothing
end

function _apply_dv_at!(P::Matrix{T}, dv::LocalShiftDV{T}, α::AbstractVector{T},
        offset::Int) where {T <: AbstractFloat}
    shift = (dv.scale * @inbounds(α[offset + 1])) * dv.direction
    @inbounds for idx in dv.indices
        P[1, idx] += shift[1]
        P[2, idx] += shift[2]
        P[3, idx] += shift[3]
    end
    return nothing
end

@inline function _apply_rotate!(P::Matrix{T}, indices::Vector{Int}, origin::SVector{3, T},
        axis::SVector{3, T}, angle::T) where {T <: AbstractFloat}
    rot = _rodrigues_unit(axis, angle)
    @inbounds for idx in indices
        rel = SVector{3, T}(P[1, idx] - origin[1], P[2, idx] - origin[2], P[3, idx] -
                                                                          origin[3])
        pn = origin + rot * rel
        P[1, idx], P[2, idx], P[3, idx] = pn[1], pn[2], pn[3]
    end
    return nothing
end

@inline _apply_dv_at!(P::Matrix{T}, dv::SectionTwistDV{T}, α::AbstractVector{T},
    offset::Int) where {T <: AbstractFloat} = _apply_rotate!(
    P, dv.indices, dv.origin, dv.axis, dv.scale * @inbounds(α[offset + 1]))

@inline _apply_dv_at!(P::Matrix{T}, dv::RigidAxisRotationDV{T}, α::AbstractVector{T},
    offset::Int) where {T <: AbstractFloat} = _apply_rotate!(
    P, dv.indices, dv.origin, dv.axis, dv.scale * @inbounds(α[offset + 1]))

function _apply_dv_at!(P::Matrix{T}, dv::SectionScaleDV{T}, α::AbstractVector{T},
        offset::Int) where {T <: AbstractFloat}
    δ = dv.scale * @inbounds(α[offset + 1])
    factors = SVector{3, T}(one(T) + dv.scale_mask[1] * δ, one(T) + dv.scale_mask[2] * δ,
        one(T) + dv.scale_mask[3] * δ)
    axes_t = transpose(dv.axes)
    @inbounds for idx in dv.indices
        rel = SVector{3, T}(P[1, idx] - dv.origin[1], P[2, idx] - dv.origin[2], P[3, idx] -
                                                                                dv.origin[3])
        pn = dv.origin + dv.axes * ((axes_t * rel) .* factors)
        P[1, idx], P[2, idx], P[3, idx] = pn[1], pn[2], pn[3]
    end
    return nothing
end

"""
    apply_design_var!(P::Matrix{T}, dv::AbstractDesignVariable, α_view::AbstractVector{T})

Apply design variable `dv` in-place to coordinate matrix `P` (`3 × n_pts` for 3D operators,
`Dim × n_pts` for `BareCPDV`) using parameter vector `α_view`. Zero-allocation and AD-safe.
"""
@inline function apply_design_var!(P::Matrix{T}, dv::AbstractDesignVariable,
        α_view::AbstractVector{T}) where {T <: AbstractFloat}
    _apply_dv_at!(P, dv, α_view, 0)
    return P
end

@inline _apply_dvs_tuple!(
    ::Matrix{T}, ::Tuple{}, ::AbstractVector{T}, ::Int) where {T <: AbstractFloat} = nothing
@inline function _apply_dvs_tuple!(P::Matrix{T}, dvs::Tuple, α::AbstractVector{T},
        offset::Int) where {T <: AbstractFloat}
    dv = first(dvs)
    _apply_dv_at!(P, dv, α, offset)
    return _apply_dvs_tuple!(P, Base.tail(dvs), α, offset + n_params(dv))
end

"""
    apply_design_variables!(P_out, P_0, dvs, α) -> P_out

Reset `P_out` from `P_0` and apply all design variables in `dvs` (tuple or vector) in
strict declared order, preserving non-commutativity of finite 3D rotations and translations.
Zero-allocation when `dvs` is a `Tuple`.
"""
function apply_design_variables!(P_out::Matrix{T}, P_0::Matrix{T}, dvs::Tuple,
        α::AbstractVector{T}) where {T <: AbstractFloat}
    copyto!(P_out, P_0)
    _apply_dvs_tuple!(P_out, dvs, α, 0)
    return P_out
end

function apply_design_variables!(
        P_out::Matrix{T}, P_0::Matrix{T}, dvs::AbstractVector{<:AbstractDesignVariable},
        α::AbstractVector{T}) where {T <: AbstractFloat}
    copyto!(P_out, P_0)
    offset = 0
    for dv in dvs
        _apply_dv_at!(P_out, dv, α, offset)
        offset += n_params(dv)
    end
    return P_out
end

"""
    check_dv_jacobian_rank(P_0, dvs, α_0; rtol = 1e-10) -> NamedTuple

Assemble `∂P / ∂α` at `α_0` via `Enzyme` forward mode and inspect its singular values to
detect linearly dependent or redundant design variables. Returns
`(rank, n_params, singular_values, is_full_rank)`.
"""
function check_dv_jacobian_rank(
        P_0::Matrix{T}, dvs, α_0::AbstractVector{T}; rtol::T = T(1e-10)
) where {T <: AbstractFloat}
    n_p = total_dv_params(dvs)
    length(α_0) == n_p ||
        throw(ArgumentError("Expected $n_p parameters, got $(length(α_0))."))
    jac = zeros(T, length(P_0), n_p)
    P_out, dP, α_buf, dα = similar(P_0), similar(P_0), collect(T, α_0), zeros(T, n_p)
    for j in 1:n_p
        fill!(dα, zero(T))
        dα[j] = one(T)
        fill!(dP, zero(T))
        Enzyme.autodiff(
            Enzyme.Forward, apply_design_variables!,
            Duplicated(P_out, dP), Const(P_0), Const(dvs), Duplicated(α_buf, dα)
        )
        @inbounds copyto!(view(jac, :, j), vec(dP))
    end
    sv = n_p == 0 ? T[] : svdvals(jac)
    rk = count(>(isempty(sv) ? zero(T) : rtol * sv[1]), sv)
    return (rank = rk, n_params = n_p, singular_values = sv, is_full_rank = rk == n_p)
end
