function _overwrite_coordinate_dataset!(
        gc::HDF5.Group,
        coord_name::String,
        coords::AbstractMatrix,
        row::Int,
        inv_scale::Float64
)
    dset = gc[coord_name][" data"]
    T_file = eltype(dset)
    n_pts = size(coords, 2)
    length(dset) == n_pts || error(
        "Dataset `$coord_name/ data` length $(length(dset)) does not match zone node count $n_pts."
    )
    buf = Vector{T_file}(undef, n_pts)
    @inbounds for i in 1:n_pts
        buf[i] = T_file(coords[row, i] * inv_scale)
    end
    if ndims(dset) == 1
        dset[:] = buf
    elseif ndims(dset) == 2
        dset[:, :] = reshape(buf, size(dset))
    else
        error(
            "Unsupported coordinate dataset dimensionality $(ndims(dset)) for `$coord_name`."
        )
    end
    return nothing
end

function _resolve_cgns_zone_for_write(
        zone_pairs::Vector{Pair{String, HDF5.Group}},
        mesh_zone_name::String,
        cgns_zone_name::String,
        total_mesh_zones::Int
)::HDF5.Group
    target = isempty(cgns_zone_name) ? mesh_zone_name : cgns_zone_name
    idx = findfirst(p -> first(p) == target, zone_pairs)
    if idx !== nothing
        return last(zone_pairs[idx])
    elseif isempty(cgns_zone_name) && total_mesh_zones == 1 && length(zone_pairs) == 1
        return last(only(zone_pairs))
    end
    error(
        "Target CGNS zone \"$target\" not found for write (available: $(join(first.(zone_pairs), ", ")))."
    )
end

"""
    write_mesh(
        ::CGNSOverwriteWriter,
        dst_path::AbstractString,
        mesh::DeformableMesh;
        src_path::AbstractString,
        unit_scale::Float64 = 1.0,
        zone_mappings = nothing,
        overwrite_source::Bool = false
    ) -> String

Export deformed vertex coordinates from `mesh` into a lossless copy of `src_path` at
`dst_path`, overwriting only `GridCoordinates/Coordinate{X,Y,Z}/ data` while preserving all
boundary conditions, element connectivity, attributes, and original HDF5 coordinate types.
"""
function write_mesh(
        ::CGNSOverwriteWriter,
        dst_path::AbstractString,
        mesh::DeformableMesh;
        src_path::AbstractString,
        unit_scale::Float64 = 1.0,
        zone_mappings::Union{Nothing, AbstractVector{Tuple{String, String, Float64}}} = nothing,
        overwrite_source::Bool = false
)::String
    isfile(src_path) || throw(SystemError("Source CGNS file not found: $src_path", 2))
    unit_scale > 0 || throw(ArgumentError("`unit_scale` must be > 0."))

    src_abs = abspath(src_path)
    dst_abs = abspath(dst_path)
    if src_abs == dst_abs
        overwrite_source || throw(
            ArgumentError(
            "Refusing to overwrite source CGNS file in place without `overwrite_source = true`."
        )
        )
    else
        mkpath(dirname(dst_abs))
        cp(src_abs, dst_abs; force = true)
        # Ensure copied file is writable even if source had read-only permissions.
        chmod(dst_abs, filemode(dst_abs) | 0o200)
    end

    mappings = if zone_mappings === nothing
        Tuple{String, String, Float64}[(z.name, "", unit_scale) for z in mesh.zones]
    else
        collect(zone_mappings)
    end

    h5open(dst_abs, "r+") do file
        _, zone_pairs = _find_cgns_base_and_zones(file)
        written_targets = Set{String}()
        for (mesh_zname, cgns_zname, zscale) in mappings
            zscale > 0 ||
                throw(ArgumentError("`unit_scale` for zone `$mesh_zname` must be > 0."))
            zone = get_zone(mesh, mesh_zname)
            zgrp = _resolve_cgns_zone_for_write(
                zone_pairs, mesh_zname, cgns_zname, n_zones(mesh)
            )
            target_key = HDF5.name(zgrp)
            target_key in written_targets && error(
                "Duplicate target CGNS zone \"$target_key\" in write mappings."
            )
            push!(written_targets, target_key)
            zone_dims = Int.(vec(read(zgrp[" data"])))
            zone_dims[1] == n_nodes(zone) || error(
                "Node count mismatch writing zone \"$(zone.name)\": mesh has $(n_nodes(zone)), CGNS file has $(zone_dims[1])."
            )
            gc = _find_grid_coordinates(zgrp)
            inv_scale = 1.0 / zscale
            _overwrite_coordinate_dataset!(gc, "CoordinateX", zone.coords, 1, inv_scale)
            _overwrite_coordinate_dataset!(gc, "CoordinateY", zone.coords, 2, inv_scale)
            _overwrite_coordinate_dataset!(gc, "CoordinateZ", zone.coords, 3, inv_scale)
        end
    end

    return String(dst_path)
end
