"""
    MirroredCPConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint

Planar symmetry constraint for control-point displacements `ΔP` across a plane
`(origin, normal)`. Supports:
- paired symmetric mirroring (`src_indices` reflected onto `mirror_indices`), which
  enforces `C¹` symmetry across the plane when the baseline control lattice and knot
  vector are symmetric about that plane; and/or
- normal-component clamping (`clamped_indices` projected onto the plane tangent to set
  `ΔP · n = 0`), which enforces `C⁰` zero-normal-displacement while permitting tangential
  sliding.
"""
struct MirroredCPConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint
    name::String
    origin::SVector{3, T}
    normal::SVector{3, T}
    src_indices::Vector{Int}
    mirror_indices::Vector{Int}
    clamped_indices::Vector{Int}
end

function MirroredCPConstraint(
        name::AbstractString, origin::SVector{3, T}, normal::SVector{3, T};
        src_indices::Vector{Int} = Int[], mirror_indices::Vector{Int} = Int[],
        clamped_indices::Vector{Int} = Int[]
) where {T <: AbstractFloat}
    nrm = norm(normal)
    nrm > zero(T) || throw(ArgumentError("MirroredCPConstraint normal must be non-zero."))
    length(src_indices) == length(mirror_indices) ||
        throw(ArgumentError("src_indices and mirror_indices must have equal length."))
    all(>(0), src_indices) && all(>(0), mirror_indices) && all(>(0), clamped_indices) ||
        throw(ArgumentError("Constraint control-point indices must be positive."))
    allunique(mirror_indices) && allunique(clamped_indices) ||
        throw(ArgumentError("mirror_indices and clamped_indices must be unique."))
    src_set = Set(src_indices)
    mir_set = Set(mirror_indices)
    isempty(intersect(src_set, mir_set)) ||
        throw(ArgumentError("src_indices and mirror_indices must be disjoint."))
    clm_set = Set(clamped_indices)
    isempty(intersect(clm_set, src_set)) && isempty(intersect(clm_set, mir_set)) ||
        throw(ArgumentError("clamped_indices must be disjoint from paired indices."))
    return MirroredCPConstraint{T}(
        String(name), origin, normal / nrm, src_indices, mirror_indices, clamped_indices
    )
end

function MirroredCPConstraint(
        name::AbstractString, plane::RefPlane{T};
        src_indices::Vector{Int} = Int[], mirror_indices::Vector{Int} = Int[],
        clamped_indices::Vector{Int} = Int[]
) where {T <: AbstractFloat}
    return MirroredCPConstraint(
        name, plane.origin, plane.normal;
        src_indices = src_indices, mirror_indices = mirror_indices,
        clamped_indices = clamped_indices
    )
end

"""
    apply_cp_constraint!(ΔP::Matrix{T}, c::MirroredCPConstraint{T}) -> ΔP

Apply paired `C¹` planar symmetry reflection and/or `C⁰` normal-component clamping
in-place to the `3 × n_cp` displacement matrix `ΔP`. Zero-allocation and
`Enzyme`-differentiable.
"""
function apply_cp_constraint!(
        ΔP::Matrix{T}, c::MirroredCPConstraint{T}
) where {T <: AbstractFloat}
    n = c.normal
    @inbounds for k in eachindex(c.src_indices)
        s = c.src_indices[k]
        m = c.mirror_indices[k]
        d = SVector{3, T}(ΔP[1, s], ΔP[2, s], ΔP[3, s])
        refl = d - (T(2) * dot(d, n)) * n
        ΔP[1, m] = refl[1]
        ΔP[2, m] = refl[2]
        ΔP[3, m] = refl[3]
    end
    @inbounds for idx in c.clamped_indices
        d = SVector{3, T}(ΔP[1, idx], ΔP[2, idx], ΔP[3, idx])
        tang = d - dot(d, n) * n
        ΔP[1, idx] = tang[1]
        ΔP[2, idx] = tang[2]
        ΔP[3, idx] = tang[3]
    end
    return ΔP
end

"""
    PlaneProjectionConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint

Exact linear orthogonal projection `x' = x - dot(x - origin, normal) * normal` enforcing
`C⁰` flat-wall contact on selected surface nodes. Constructible directly from `RefPlane`.
"""
struct PlaneProjectionConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint
    name::String
    origin::SVector{3, T}
    normal::SVector{3, T}
    node_indices::Vector{Int}
end

function PlaneProjectionConstraint(
        name::AbstractString, node_indices::Vector{Int},
        origin::SVector{3, T}, normal::SVector{3, T}
) where {T <: AbstractFloat}
    nrm = norm(normal)
    nrm > zero(T) ||
        throw(ArgumentError("PlaneProjectionConstraint normal must be non-zero."))
    all(>(0), node_indices) ||
        throw(ArgumentError("PlaneProjectionConstraint node_indices must be positive."))
    return PlaneProjectionConstraint{T}(String(name), origin, normal / nrm, node_indices)
end

function PlaneProjectionConstraint(
        name::AbstractString, node_indices::Vector{Int}, plane::RefPlane{T}
) where {T <: AbstractFloat}
    return PlaneProjectionConstraint(name, node_indices, plane.origin, plane.normal)
end

"""
    apply_surface_constraint!(X::Matrix{T}, c::PlaneProjectionConstraint{T}) -> X

Project selected surface node columns of `X` (`3 × n_nodes`) orthogonally onto the
constraint plane in-place. Zero-allocation and `Enzyme`-differentiable.
"""
function apply_surface_constraint!(
        X::Matrix{T}, c::PlaneProjectionConstraint{T}
) where {T <: AbstractFloat}
    o = c.origin
    n = c.normal
    @inbounds for idx in c.node_indices
        p = SVector{3, T}(X[1, idx], X[2, idx], X[3, idx])
        dist = dot(p - o, n)
        X[1, idx] = p[1] - dist * n[1]
        X[2, idx] = p[2] - dist * n[2]
        X[3, idx] = p[3] - dist * n[3]
    end
    return X
end
