"""
    AbstractRefGeometry

Abstract supertype for non-AD reference geometry primitives used to define FFD lattices,
design-variable axes, symmetry/contact planes, and meridional guide curves.
"""
abstract type AbstractRefGeometry end

"""
    RefPoint{T<:AbstractFloat} <: AbstractRefGeometry

Named 3D reference point with optional parent dependency names.
"""
struct RefPoint{T <: AbstractFloat} <: AbstractRefGeometry
    name::String
    coords::SVector{3, T}
    dependencies::Vector{String}
end

function RefPoint(
        name::AbstractString,
        coords::SVector{3, T};
        dependencies::Vector{String} = String[]
) where {T <: AbstractFloat}
    isempty(strip(name)) && throw(ArgumentError("Reference point name must not be empty."))
    return RefPoint{T}(String(name), coords, dependencies)
end

"""
    RefAxis{T<:AbstractFloat} <: AbstractRefGeometry

Named 3D reference axis defined by `origin` and unit `direction`.
"""
struct RefAxis{T <: AbstractFloat} <: AbstractRefGeometry
    name::String
    origin::SVector{3, T}
    direction::SVector{3, T}
    dependencies::Vector{String}
end

function RefAxis(
        name::AbstractString,
        origin::SVector{3, T},
        direction::SVector{3, T};
        dependencies::Vector{String} = String[]
) where {T <: AbstractFloat}
    isempty(strip(name)) && throw(ArgumentError("Reference axis name must not be empty."))
    nrm = norm(direction)
    nrm > zero(T) ||
        throw(ArgumentError("Reference axis `$name` direction must be non-zero."))
    return RefAxis{T}(String(name), origin, direction / nrm, dependencies)
end

function RefAxis(name::AbstractString, p1::RefPoint{T}, p2::RefPoint{T}) where {T <:
                                                                                AbstractFloat}
    return RefAxis(
        name, p1.coords, p2.coords - p1.coords; dependencies = String[p1.name, p2.name]
    )
end

"""
    RefPlane{T<:AbstractFloat} <: AbstractRefGeometry

Named 3D reference plane defined by `origin` and unit `normal`.
"""
struct RefPlane{T <: AbstractFloat} <: AbstractRefGeometry
    name::String
    origin::SVector{3, T}
    normal::SVector{3, T}
    dependencies::Vector{String}
end

function RefPlane(
        name::AbstractString,
        origin::SVector{3, T},
        normal::SVector{3, T};
        dependencies::Vector{String} = String[]
) where {T <: AbstractFloat}
    isempty(strip(name)) && throw(ArgumentError("Reference plane name must not be empty."))
    nrm = norm(normal)
    nrm > zero(T) ||
        throw(ArgumentError("Reference plane `$name` normal must be non-zero."))
    return RefPlane{T}(String(name), origin, normal / nrm, dependencies)
end

function RefPlane(name::AbstractString, p::RefPoint{T}, axis::RefAxis{T}) where {T <:
                                                                                 AbstractFloat}
    return RefPlane(
        name, p.coords, axis.direction; dependencies = String[p.name, axis.name]
    )
end

function RefPlane(
        name::AbstractString, p1::RefPoint{T}, p2::RefPoint{T}, p3::RefPoint{T}
) where {T <: AbstractFloat}
    n_raw = cross(p2.coords - p1.coords, p3.coords - p1.coords)
    nrm = norm(n_raw)
    nrm > zero(T) ||
        throw(ArgumentError("Reference plane `$name` requires three non-collinear points."))
    return RefPlane{T}(
        String(name), p1.coords, n_raw / nrm, String[p1.name, p2.name, p3.name]
    )
end

"""
    RefCurve{T<:AbstractFloat, C} <: AbstractRefGeometry

Named reference curve wrapping either a parametric curve object (such as `MeridionalCurve`)
or an ordered polyline vector of 3D points.
"""
struct RefCurve{T <: AbstractFloat, C} <: AbstractRefGeometry
    name::String
    curve::C
    dependencies::Vector{String}
end

function RefCurve(
        name::AbstractString,
        curve::C;
        dependencies::Vector{String} = String[]
) where {C}
    isempty(strip(name)) && throw(ArgumentError("Reference curve name must not be empty."))
    if curve isa AbstractVector && length(curve) < 2
        throw(ArgumentError("Reference polyline curve `$name` requires at least 2 points."))
    end
    T = eltype(curve) <: SVector ? eltype(eltype(curve)) : Float64
    return RefCurve{T, C}(String(name), curve, dependencies)
end

"""
    RefGeometryRegistry

Named container storing `AbstractRefGeometry` objects with dependency validation and
topological ordering (cycle detection).
"""
struct RefGeometryRegistry
    items::Dict{String, AbstractRefGeometry}
    order::Vector{String}
end

RefGeometryRegistry() = RefGeometryRegistry(Dict{String, AbstractRefGeometry}(), String[])

"""
    register_ref!(reg::RefGeometryRegistry, geom::AbstractRefGeometry) -> AbstractRefGeometry

Register `geom` in `reg`, rejecting duplicate names and self-dependencies.
"""
function register_ref!(
        reg::RefGeometryRegistry, geom::AbstractRefGeometry
)::AbstractRefGeometry
    haskey(reg.items, geom.name) &&
        throw(ArgumentError("Duplicate reference geometry name `$(geom.name)`."))
    geom.name in geom.dependencies &&
        throw(ArgumentError("Reference geometry `$(geom.name)` cannot depend on itself."))
    reg.items[geom.name] = geom
    push!(reg.order, geom.name)
    return geom
end

"""
    get_ref(reg::RefGeometryRegistry, name::AbstractString) -> AbstractRefGeometry

Retrieve a registered reference geometry object by `name`.
"""
function get_ref(reg::RefGeometryRegistry, name::AbstractString)::AbstractRefGeometry
    haskey(reg.items, name) ||
        throw(KeyError("Reference geometry \"$name\" not found in registry."))
    return reg.items[name]
end

"""
    resolve_ref_order(reg::RefGeometryRegistry) -> Vector{String}

Return a topological evaluation order of registered reference geometry names so every
dependency appears before its dependents. Throws `ArgumentError` on missing dependencies
or dependency cycles.
"""
function resolve_ref_order(reg::RefGeometryRegistry)::Vector{String}
    state = Dict{String, Int}() # 0/missing = unvisited, 1 = visiting, 2 = done
    resolved = String[]
    sizehint!(resolved, length(reg.order))

    function visit(name::String)
        st = get(state, name, 0)
        st == 2 && return nothing
        st == 1 &&
            throw(ArgumentError("Dependency cycle detected involving reference geometry `$name`."))
        haskey(reg.items, name) ||
            throw(ArgumentError("Missing reference geometry dependency `$name`."))
        state[name] = 1
        for dep in reg.items[name].dependencies
            visit(dep)
        end
        state[name] = 2
        push!(resolved, name)
        return nothing
    end

    for name in reg.order
        visit(name)
    end
    return resolved
end
