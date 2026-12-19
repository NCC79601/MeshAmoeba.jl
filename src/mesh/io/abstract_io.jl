"""
    read_zone(reader::AbstractMeshReader, path::AbstractString; zone_name="", unit_scale=1.0) -> UnstructuredZone{Float64}

Read a single unstructured zone from `path` using `reader` and scale coordinates by `unit_scale`.
"""
function read_zone end

"""
    read_mesh(reader::AbstractMeshReader, path::AbstractString; unit_scale=1.0, check_conformal=true) -> DeformableMesh{Float64}
    read_mesh(cfg::DeformationConfig; check_conformal=true) -> DeformableMesh{Float64}

Read all unstructured zones from `path` using `reader`, or load all zones configured in `cfg`.
"""
function read_mesh end

function _apply_patch_aliases(
        zone::UnstructuredZone{T}, zcfg::MeshZoneConfig
)::UnstructuredZone{T} where {T <: AbstractFloat}
    isempty(zcfg.patches) && return zone

    available_str() = join(sort!(collect(keys(zone.patches))), ", ")
    rename_map = Dict{String, String}()
    alias_targets = Set{String}()

    for p in zcfg.patches
        src_name = source_patch_name(p)
        haskey(zone.patches, src_name) || error(
            "Configured patch \"$(p.name)\" (source CGNS patch \"$src_name\") not found in " *
            "zone \"$(zcfg.name)\" (available: $(available_str()))."
        )
        rename_map[src_name] = p.name
        push!(alias_targets, p.name)
    end

    aliased = Dict{String, BoundaryPatch}()
    sizehint!(aliased, length(zone.patches))

    # First keep unconfigured patches under their original names, checking for alias collisions.
    for (orig_name, patch) in zone.patches
        haskey(rename_map, orig_name) && continue
        if orig_name in alias_targets
            error(
                "Patch alias \"$orig_name\" in zone \"$(zcfg.name)\" collides with an " *
                "existing unmapped CGNS patch of the same name."
            )
        end
        aliased[orig_name] = patch
    end

    # Then insert configured patches under their alias names (sharing face storage arrays).
    for (src_name, alias_name) in rename_map
        patch = zone.patches[src_name]
        aliased[alias_name] = if patch.name == alias_name
            patch
        else
            BoundaryPatch(
                alias_name, patch.face_types, patch.face_nodes, patch.face_offsets
            )
        end
    end

    return UnstructuredZone{T}(
        zone.name,
        zone.coords,
        zone.cell_types,
        zone.cell_nodes,
        zone.cell_offsets,
        aliased
    )
end

function read_mesh(
        cfg::DeformationConfig; check_conformal::Bool = true
)::DeformableMesh{Float64}
    zones = UnstructuredZone{Float64}[]
    sizehint!(zones, length(cfg.mesh.zones))
    for zcfg in cfg.mesh.zones
        raw_zone = if zcfg.reader isa CGNSReader
            read_zone(
                zcfg.reader,
                zcfg.mesh_file;
                zone_name = zcfg.cgns_zone,
                unit_scale = zcfg.unit_scale,
                check_conformal = check_conformal
            )
        else
            read_zone(
                zcfg.reader,
                zcfg.mesh_file;
                zone_name = zcfg.cgns_zone,
                unit_scale = zcfg.unit_scale
            )
        end
        # Rename zone to the configured alias when provided so multi-zone configs stay consistent.
        renamed_zone = if raw_zone.name == zcfg.name
            raw_zone
        else
            UnstructuredZone{Float64}(
                zcfg.name,
                raw_zone.coords,
                raw_zone.cell_types,
                raw_zone.cell_nodes,
                raw_zone.cell_offsets,
                raw_zone.patches
            )
        end
        push!(zones, _apply_patch_aliases(renamed_zone, zcfg))
    end
    return DeformableMesh{Float64}(zones)
end

"""
    write_mesh(writer::AbstractMeshWriter, dst_path::AbstractString, mesh::DeformableMesh; kwargs...)
    write_mesh(cfg::DeformationConfig, mesh::DeformableMesh; dst_path=nothing)

Write deformed coordinates from `mesh` using `writer` or `cfg.output`.
"""
function write_mesh end

function write_mesh(
        cfg::DeformationConfig,
        mesh::DeformableMesh;
        dst_path::Union{Nothing, AbstractString} = nothing
)
    cfg.output.cgns_export || return nothing
    out_path = dst_path === nothing ?
               joinpath(cfg.output.directory, cfg.output.cgns_filename) : String(dst_path)

    src_files = unique([z.mesh_file for z in cfg.mesh.zones])
    length(src_files) == 1 || throw(
        ArgumentError(
        "Single-file CGNS export requires all configured zones to originate from one CGNS file; found $(length(src_files))."
    )
    )

    zone_map = Tuple{String, String, Float64}[(z.name,
                                                  isempty(z.cgns_zone) ? "" : z.cgns_zone,
                                                  z.unit_scale)
                                              for z in cfg.mesh.zones]
    return write_mesh(
        cfg.output.cgns_writer,
        out_path,
        mesh;
        src_path = only(src_files),
        zone_mappings = zone_map
    )
end
