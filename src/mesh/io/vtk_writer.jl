@inline function _vtk_cell_type(etype::UInt8)
    etype == CGNS_TRI_3 && return VTKCellTypes.VTK_TRIANGLE
    etype == CGNS_QUAD_4 && return VTKCellTypes.VTK_QUAD
    etype == CGNS_TETRA_4 && return VTKCellTypes.VTK_TETRA
    etype == CGNS_PYRA_5 && return VTKCellTypes.VTK_PYRAMID
    etype == CGNS_PENTA_6 && return VTKCellTypes.VTK_WEDGE
    etype == CGNS_HEXA_8 && return VTKCellTypes.VTK_HEXAHEDRON
    throw(ArgumentError("Unsupported CGNS element code $(Int(etype)) for VTK export."))
end

"""
    export_zone_vtk(prefix::AbstractString, zone::UnstructuredZone; quality=nothing) -> Vector{String}

Write the volume cells of `zone` to a `.vtu` file at `prefix`. When `quality` (a
`ZoneQualityReport`) is supplied, `cell_volume`, `scaled_jacobian`, and `min_angle_deg`
cell-data arrays are attached.
"""
function export_zone_vtk(
        prefix::AbstractString,
        zone::UnstructuredZone;
        quality = nothing
)::Vector{String}
    nc = n_cells(zone)
    cells = Vector{MeshCell}(undef, nc)
    for c in 1:nc
        cells[c] = MeshCell(_vtk_cell_type(zone.cell_types[c]), collect(cell_vertices(zone, c)))
    end

    coords_f64 = Float64.(zone.coords)
    mkpath(dirname(abspath(prefix)))
    outfiles = vtk_grid(prefix, coords_f64, cells) do vtk
        if quality !== nothing
            vtk["cell_volume"] = quality.volumes
            vtk["scaled_jacobian"] = quality.scaled_jacobians
            vtk["min_angle_deg"] = quality.min_angles_deg
        end
    end
    return outfiles
end

"""
    export_patches_vtk(prefix::AbstractString, zone::UnstructuredZone) -> Vector{String}

Write all boundary surface patches of `zone` into a `.vtu` file at `prefix` with integer
`patch_id` cell data for visual inspection.
"""
function export_patches_vtk(prefix::AbstractString, zone::UnstructuredZone)::Vector{String}
    patch_names = sort!(collect(keys(zone.patches)))
    total_faces = sum(n_faces(zone.patches[p]) for p in patch_names; init = 0)
    cells = Vector{MeshCell}(undef, total_faces)
    patch_ids = Vector{Int32}(undef, total_faces)

    idx = 1
    for (pid, pname) in enumerate(patch_names)
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            cells[idx] = MeshCell(
                _vtk_cell_type(patch.face_types[f]), collect(patch_face_vertices(patch, f))
            )
            patch_ids[idx] = Int32(pid)
            idx += 1
        end
    end

    coords_f64 = Float64.(zone.coords)
    mkpath(dirname(abspath(prefix)))
    outfiles = vtk_grid(prefix, coords_f64, cells) do vtk
        vtk["patch_id"] = patch_ids
    end
    return outfiles
end

"""
    export_mesh_vtk(
        prefix::AbstractString,
        mesh::DeformableMesh;
        include_volume::Bool = true,
        include_patches::Bool = true,
        include_quality::Bool = false
    ) -> Vector{String}

Export all zones of `mesh` to per-zone `.vtu` files under `prefix`.
"""
function export_mesh_vtk(
        prefix::AbstractString,
        mesh::DeformableMesh;
        include_volume::Bool = true,
        include_patches::Bool = true,
        include_quality::Bool = false
)::Vector{String}
    written = String[]
    for zone in mesh.zones
        zprefix = "$(prefix)_$(zone.name)"
        if include_volume
            q = include_quality ? compute_zone_quality(zone) : nothing
            append!(written, export_zone_vtk("$(zprefix)_volume", zone; quality = q))
        end
        if include_patches
            append!(written, export_patches_vtk("$(zprefix)_patches", zone))
        end
    end
    return written
end
