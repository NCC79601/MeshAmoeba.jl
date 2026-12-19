"""
    ZoneTopologyReport

Summary of conformal mesh topology diagnostics for a single `UnstructuredZone`.

# Fields
- `zone_name::String`: Name of the inspected zone.
- `n_exterior_faces::Int`: Number of faces with volume cell incidence equal to 1.
- `n_interior_faces::Int`: Number of shared interior faces with cell incidence equal to 2.
- `n_nonmanifold_faces::Int`: Number of faces shared by more than 2 volume cells.
- `n_uncovered_exterior_faces::Int`: Exterior faces not referenced by any `BoundaryPatch`.
- `n_orphan_patch_faces::Int`: Patch faces not matching any volume cell face.
- `internal_interface_patches::Vector{String}`: Patches whose faces are exclusively conformal interior faces (cell incidence 2).
- `mixed_interface_patches::Vector{String}`: Patches mixing interior faces (incidence 2) with exterior or non-manifold faces.
- `nonconformal_patch_pairs::Vector{Tuple{String, String}}`: Sorted unique patch-name pairs exhibiting zero-gap non-conformal overlap.
- `n_nonconformal_faces::Int`: Number of exterior faces involved in non-conformal slit overlaps.
- `is_conformal::Bool`: `true` iff non-manifold, orphan, non-conformal, and mixed-interface counts are all zero.
"""
struct ZoneTopologyReport
    zone_name::String
    n_exterior_faces::Int
    n_interior_faces::Int
    n_nonmanifold_faces::Int
    n_uncovered_exterior_faces::Int
    n_orphan_patch_faces::Int
    internal_interface_patches::Vector{String}
    mixed_interface_patches::Vector{String}
    nonconformal_patch_pairs::Vector{Tuple{String, String}}
    n_nonconformal_faces::Int
    is_conformal::Bool
end

@inline function _canon_tri(a::Int, b::Int, c::Int)::NTuple{4, Int}
    if a > b
        a, b = b, a
    end
    if b > c
        b, c = c, b
    end
    if a > b
        a, b = b, a
    end
    return (a, b, c, 0)
end

@inline function _canon_quad(a::Int, b::Int, c::Int, d::Int)::NTuple{4, Int}
    if a > b
        a, b = b, a
    end
    if c > d
        c, d = d, c
    end
    if a > c
        a, c = c, a
    end
    if b > d
        b, d = d, b
    end
    if b > c
        b, c = c, b
    end
    return (a, b, c, d)
end

@inline function _canon_face(verts)::NTuple{4, Int}
    if length(verts) == 3
        return @inbounds _canon_tri(verts[1], verts[2], verts[3])
    elseif length(verts) == 4
        return @inbounds _canon_quad(verts[1], verts[2], verts[3], verts[4])
    end
    throw(ArgumentError("Expected triangular or quadrilateral face, got $(length(verts)) vertices."))
end

@inline function _record_face!(
        face_incidence::Dict{NTuple{4, Int}, Int}, fk::NTuple{4, Int}, c::Int
)
    prev = get(face_incidence, fk, -2)
    if prev == -2
        face_incidence[fk] = c
    elseif prev > 0
        face_incidence[fk] = 0
    elseif prev == 0
        face_incidence[fk] = -1
    end
    return nothing
end

@inline function _cell_n_faces(etype::UInt8)::Int
    etype == CGNS_TETRA_4 && return 4
    etype == CGNS_PYRA_5 && return 5
    etype == CGNS_PENTA_6 && return 5
    etype == CGNS_HEXA_8 && return 6
    throw(ArgumentError("Unsupported cell type $(Int(etype)) in topology check."))
end

@inline function _cell_outward_face(
        cn::Vector{Int}, off::Int, etype::UInt8, local_f::Int
)::NTuple{4, Int}
    @inbounds if etype == CGNS_TETRA_4
        v1, v2, v3, v4 = cn[off], cn[off + 1], cn[off + 2], cn[off + 3]
        local_f == 1 && return (v1, v3, v2, 0)
        local_f == 2 && return (v1, v2, v4, 0)
        local_f == 3 && return (v2, v3, v4, 0)
        return (v3, v1, v4, 0)
    elseif etype == CGNS_PYRA_5
        v1, v2, v3, v4, v5 = cn[off], cn[off + 1], cn[off + 2], cn[off + 3], cn[off + 4]
        local_f == 1 && return (v1, v4, v3, v2)
        local_f == 2 && return (v1, v2, v5, 0)
        local_f == 3 && return (v2, v3, v5, 0)
        local_f == 4 && return (v3, v4, v5, 0)
        return (v4, v1, v5, 0)
    elseif etype == CGNS_PENTA_6
        v1, v2, v3, v4, v5, v6 = cn[off],
        cn[off + 1], cn[off + 2], cn[off + 3], cn[off + 4], cn[off + 5]
        local_f == 1 && return (v1, v3, v2, 0)
        local_f == 2 && return (v4, v5, v6, 0)
        local_f == 3 && return (v1, v2, v5, v4)
        local_f == 4 && return (v2, v3, v6, v5)
        return (v3, v1, v4, v6)
    elseif etype == CGNS_HEXA_8
        v1, v2, v3, v4, v5, v6, v7, v8 = cn[off], cn[off + 1], cn[off + 2], cn[off + 3],
        cn[off + 4], cn[off + 5], cn[off + 6], cn[off + 7]
        local_f == 1 && return (v1, v4, v3, v2)
        local_f == 2 && return (v5, v6, v7, v8)
        local_f == 3 && return (v1, v2, v6, v5)
        local_f == 4 && return (v4, v8, v7, v3)
        local_f == 5 && return (v1, v5, v8, v4)
        return (v2, v3, v7, v6)
    end
    throw(ArgumentError("Unsupported cell type $(Int(etype)) in topology check."))
end

function _accumulate_face_incidence(zone::UnstructuredZone)::Dict{NTuple{4, Int}, Int}
    nc = n_cells(zone)
    face_incidence = Dict{NTuple{4, Int}, Int}()
    sizehint!(face_incidence, 3 * nc)
    cn = zone.cell_nodes
    @inbounds for c in 1:nc
        et = zone.cell_types[c]
        off = zone.cell_offsets[c]
        nf = _cell_n_faces(et)
        for lf in 1:nf
            fverts = _cell_outward_face(cn, off, et, lf)
            fk = fverts[4] == 0 ?
                 _canon_tri(fverts[1], fverts[2], fverts[3]) :
                 _canon_quad(fverts[1], fverts[2], fverts[3], fverts[4])
            _record_face!(face_incidence, fk, c)
        end
    end
    return face_incidence
end

"""
    validate_zone_topology(zone::UnstructuredZone; check_nonconformal::Bool = true) -> ZoneTopologyReport

Verify topological conformality of `zone` via volume-face incidence counting and optional
BVH-accelerated detection of zero-gap non-conformal slit overlaps (such as unmatched GGI
interfaces). Conformal interior block-interface patches whose faces all have cell incidence
equal to `2` are recorded in `internal_interface_patches` without failing conformality.
Patches mixing interior faces with exterior or non-manifold faces are recorded in
`mixed_interface_patches` and mark the zone non-conformal.
"""
function validate_zone_topology(
        zone::UnstructuredZone;
        check_nonconformal::Bool = true
)::ZoneTopologyReport
    face_incidence = _accumulate_face_incidence(zone)
    n_ext = 0
    n_int = 0
    n_nonman = 0
    for val in values(face_incidence)
        if val > 0
            n_ext += 1
        elseif val == 0
            n_int += 1
        else
            n_nonman += 1
        end
    end

    patch_names = sort!(collect(keys(zone.patches)))
    covered_ext = Dict{NTuple{4, Int}, Int}()
    sizehint!(covered_ext, n_ext)
    internal_patches = String[]
    mixed_patches = String[]
    n_orphan = 0

    for (pidx, pname) in enumerate(patch_names)
        patch = zone.patches[pname]
        nf = n_faces(patch)
        n_patch_int = 0
        n_patch_ext = 0
        n_patch_nonman = 0
        for f in 1:nf
            fk = _canon_face(patch_face_vertices(patch, f))
            inc = get(face_incidence, fk, -2)
            if inc == -2
                n_orphan += 1
            elseif inc == -1
                # Non-manifold face (shared by > 2 cells); already counted in `n_nonman`.
                n_patch_nonman += 1
            elseif inc == 0
                n_patch_int += 1
            elseif inc > 0
                n_patch_ext += 1
                if !haskey(covered_ext, fk)
                    covered_ext[fk] = pidx
                end
            else
                error("Unexpected face incidence sentinel $inc for patch \"$pname\".")
            end
        end
        if nf > 0 && n_patch_int == nf
            push!(internal_patches, pname)
        elseif n_patch_int > 0 && (n_patch_ext > 0 || n_patch_nonman > 0)
            push!(mixed_patches, pname)
        end
    end

    n_uncovered = n_ext - length(covered_ext)
    n_nc, nc_pairs = if check_nonconformal && n_ext > 1
        _detect_nonconformal_slits(zone, face_incidence, covered_ext, patch_names)
    else
        (0, Tuple{String, String}[])
    end

    is_conf = (n_nonman == 0) && (n_orphan == 0) && (n_nc == 0) && isempty(mixed_patches)
    return ZoneTopologyReport(
        zone.name,
        n_ext,
        n_int,
        n_nonman,
        n_uncovered,
        n_orphan,
        internal_patches,
        mixed_patches,
        nc_pairs,
        n_nc,
        is_conf
    )
end

"""
    validate_mesh_topology(mesh::DeformableMesh; check_nonconformal::Bool = true) -> Vector{ZoneTopologyReport}

Run [`validate_zone_topology`](@ref) for every zone in `mesh`.
"""
function validate_mesh_topology(
        mesh::DeformableMesh;
        check_nonconformal::Bool = true
)::Vector{ZoneTopologyReport}
    return ZoneTopologyReport[validate_zone_topology(z; check_nonconformal = check_nonconformal)
                              for z in mesh.zones]
end

"""
    strip_internal_interface_patches(zone::UnstructuredZone{T}; report = nothing) -> UnstructuredZone{T}

Return a shallow copy of `zone` sharing node and cell storage whose `patches` dictionary
excludes conformal internal interface patches listed in `report.internal_interface_patches`.
When `report === nothing`, [`validate_zone_topology`](@ref) is run with
`check_nonconformal = false`.
"""
function strip_internal_interface_patches(
        zone::UnstructuredZone{T};
        report::Union{Nothing, ZoneTopologyReport} = nothing
)::UnstructuredZone{T} where {T <: AbstractFloat}
    rep = report === nothing ? validate_zone_topology(zone; check_nonconformal = false) :
          report
    isempty(rep.internal_interface_patches) && return zone
    internal_set = Set(rep.internal_interface_patches)
    filtered = Dict{String, BoundaryPatch}(
        k => v for (k, v) in zone.patches if !(k in internal_set)
    )
    return UnstructuredZone{T}(
        zone.name,
        zone.coords,
        zone.cell_types,
        zone.cell_nodes,
        zone.cell_offsets,
        filtered
    )
end
