"""CGNS standard element type code for 3-node triangle (`TRI_3`)."""
const CGNS_TRI_3 = UInt8(5)

"""CGNS standard element type code for 4-node quadrilateral (`QUAD_4`)."""
const CGNS_QUAD_4 = UInt8(7)

"""CGNS standard element type code for 4-node tetrahedron (`TETRA_4`)."""
const CGNS_TETRA_4 = UInt8(10)

"""CGNS standard element type code for 5-node pyramid (`PYRA_5`)."""
const CGNS_PYRA_5 = UInt8(12)

"""CGNS standard element type code for 6-node triangular prism/wedge (`PENTA_6`)."""
const CGNS_PENTA_6 = UInt8(14)

"""CGNS standard element type code for 8-node hexahedron (`HEXA_8`)."""
const CGNS_HEXA_8 = UInt8(17)

"""CGNS standard element type code for mixed-element connectivity sections (`MIXED`)."""
const CGNS_MIXED = UInt8(20)

"""
    cgns_num_nodes(etype::UInt8) -> Int

Return the fixed vertex count for standard 2D/3D CGNS element code `etype`.
"""
@inline function cgns_num_nodes(etype::UInt8)::Int
    etype == CGNS_TRI_3 && return 3
    etype == CGNS_QUAD_4 && return 4
    etype == CGNS_TETRA_4 && return 4
    etype == CGNS_PYRA_5 && return 5
    etype == CGNS_PENTA_6 && return 6
    etype == CGNS_HEXA_8 && return 8
    throw(ArgumentError("Unsupported CGNS element type code: $(Int(etype))."))
end

"""
    BoundaryPatch(name, face_types, face_nodes, face_offsets)

Flat CSR storage of surface faces belonging to a named boundary patch.
"""
struct BoundaryPatch
    name::String
    face_types::Vector{UInt8}
    face_nodes::Vector{Int}
    face_offsets::Vector{Int}
end

"""
    n_faces(patch::BoundaryPatch) -> Int

Return the number of surface faces in `patch`.
"""
@inline n_faces(patch::BoundaryPatch)::Int = length(patch.face_types)

"""
    patch_face_vertices(patch::BoundaryPatch, f::Int) -> SubArray

Return a zero-allocation view of the vertex indices forming face `f` of `patch`.
"""
@inline function patch_face_vertices(patch::BoundaryPatch, f::Int)
    return @view patch.face_nodes[patch.face_offsets[f]:(patch.face_offsets[f + 1] - 1)]
end

"""
    UnstructuredZone{T<:AbstractFloat}

Single conformal unstructured mesh zone with column-major `3 × n_nodes` coordinates,
CSR volume cell connectivity, and named boundary surface patches.
"""
struct UnstructuredZone{T <: AbstractFloat}
    name::String
    coords::Matrix{T}
    cell_types::Vector{UInt8}
    cell_nodes::Vector{Int}
    cell_offsets::Vector{Int}
    patches::Dict{String, BoundaryPatch}
end

"""
    n_nodes(zone::UnstructuredZone) -> Int

Return the total number of vertices in `zone`.
"""
@inline n_nodes(zone::UnstructuredZone)::Int = size(zone.coords, 2)

"""
    n_cells(zone::UnstructuredZone) -> Int

Return the total number of volume cells in `zone`.
"""
@inline n_cells(zone::UnstructuredZone)::Int = length(zone.cell_types)

"""
    node_coord(zone::UnstructuredZone{T}, i::Int) -> SVector{3, T}

Return the 3D coordinate vector of vertex `i` in `zone` as a stack-allocated `SVector{3, T}`.
"""
@inline function node_coord(zone::UnstructuredZone{T}, i::Int) where {T}
    @inbounds return SVector{3, T}(zone.coords[1, i], zone.coords[2, i], zone.coords[3, i])
end

"""
    cell_vertices(zone::UnstructuredZone, c::Int) -> SubArray

Return a zero-allocation view of the vertex indices belonging to volume cell `c`.
"""
@inline function cell_vertices(zone::UnstructuredZone, c::Int)
    return @view zone.cell_nodes[zone.cell_offsets[c]:(zone.cell_offsets[c + 1] - 1)]
end

"""
    DeformableMesh{T<:AbstractFloat}

Multi-zone conformal unstructured mesh container holding one or more `UnstructuredZone{T}`s.
"""
struct DeformableMesh{T <: AbstractFloat}
    zones::Vector{UnstructuredZone{T}}
    zone_index::Dict{String, Int}

    function DeformableMesh{T}(zones::Vector{UnstructuredZone{T}}) where {T <:
                                                                          AbstractFloat}
        isempty(zones) &&
            throw(ArgumentError("`DeformableMesh` requires at least one zone."))
        idx = Dict{String, Int}()
        for (i, z) in enumerate(zones)
            haskey(idx, z.name) &&
                throw(ArgumentError("Duplicate zone name `$(z.name)` in `DeformableMesh`."))
            idx[z.name] = i
        end
        return new{T}(zones, idx)
    end
end

function DeformableMesh(zones::Vector{UnstructuredZone{T}}) where {T <: AbstractFloat}
    DeformableMesh{T}(zones)
end

function DeformableMesh(zone::UnstructuredZone{T}) where {T <: AbstractFloat}
    return DeformableMesh{T}(UnstructuredZone{T}[zone])
end

"""
    n_zones(mesh::DeformableMesh) -> Int

Return the number of unstructured zones in `mesh`.
"""
@inline n_zones(mesh::DeformableMesh)::Int = length(mesh.zones)

"""
    zone_names(mesh::DeformableMesh) -> Vector{String}

Return the ordered list of zone names in `mesh`.
"""
zone_names(mesh::DeformableMesh)::Vector{String} = String[z.name for z in mesh.zones]

"""
    get_zone(mesh::DeformableMesh, name::AbstractString) -> UnstructuredZone
    get_zone(mesh::DeformableMesh, idx::Int) -> UnstructuredZone

Look up an `UnstructuredZone` in `mesh` by name or 1-based index.
"""
@inline function get_zone(mesh::DeformableMesh, name::AbstractString)
    haskey(mesh.zone_index, name) ||
        throw(KeyError("Zone \"$name\" not found in `DeformableMesh`."))
    return mesh.zones[mesh.zone_index[name]]
end

@inline get_zone(mesh::DeformableMesh, idx::Int) = mesh.zones[idx]

"""
    total_nodes(mesh::DeformableMesh) -> Int

Return the total vertex count summed across all zones in `mesh`.
"""
total_nodes(mesh::DeformableMesh)::Int = sum(n_nodes, mesh.zones; init = 0)

"""
    total_cells(mesh::DeformableMesh) -> Int

Return the total volume cell count summed across all zones in `mesh`.
"""
total_cells(mesh::DeformableMesh)::Int = sum(n_cells, mesh.zones; init = 0)
