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
        zone = if raw_zone.name == zcfg.name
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
        push!(zones, zone)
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
