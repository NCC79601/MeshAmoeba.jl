"""
    CURRENT_CONFIG_SCHEMA_VERSION

Active configuration YAML schema version required by [`load_config`](@ref) and emitted by
config serializers.
"""
const CURRENT_CONFIG_SCHEMA_VERSION = 2

"""
    CURRENT_STATE_SCHEMA_VERSION

Active deformation-state sidecar YAML schema version emitted and validated by
[`save_deformation_state`](@ref) and [`load_deformation_state`](@ref).
"""
const CURRENT_STATE_SCHEMA_VERSION = 1

"""
    MetadataConfig(name::String, description::String, schema_version::Int)

Case metadata parsed from the `metadata` YAML section.
"""
struct MetadataConfig
    name::String
    description::String
    schema_version::Int
end

function MetadataConfig(d::AbstractDict)
    return MetadataConfig(
        _optional_string(d, "name", "mesh_amoeba_case"),
        _optional_string(d, "description", ""),
        _optional_int(
            d, "schema_version", CURRENT_CONFIG_SCHEMA_VERSION, "metadata.schema_version"
        )
    )
end

"""
    OutputConfig

Output configuration for deformed CGNS export and ParaView `.vtu` diagnostics.
"""
struct OutputConfig
    directory::String
    cgns_export::Bool
    cgns_writer::AbstractMeshWriter
    cgns_filename::String
    vtk_export::Bool
    vtk_surface::Bool
    vtk_volume::Bool
end

function OutputConfig(
        d::AbstractDict;
        base_dir::AbstractString = pwd(),
        case_name::AbstractString = "mesh_amoeba_case"
)
    raw_dir = _optional_string(d, "directory", "output")
    dir = isabspath(raw_dir) ? raw_dir : normpath(joinpath(base_dir, raw_dir))

    cgns_d = get(d, "cgns_export", Dict{String, Any}())
    cgns_d isa AbstractDict ||
        throw(ConfigError("Expected mapping for `output.cgns_export`."))
    cgns_enabled = _optional_bool(cgns_d, "enabled", true, "output.cgns_export.enabled")
    writer_mode = _optional_string(cgns_d, "mode", "cgns_overwrite")
    writer = _parse_component(
        AbstractMeshWriter, writer_mode, cgns_d; field = "output.cgns_export.mode"
    )
    cgns_filename = _optional_string(cgns_d, "filename", "$(case_name)_deformed.cgns")

    vtk_d = get(d, "vtk_export", Dict{String, Any}())
    vtk_d isa AbstractDict ||
        throw(ConfigError("Expected mapping for `output.vtk_export`."))
    vtk_enabled = _optional_bool(vtk_d, "enabled", false, "output.vtk_export.enabled")
    vtk_surface = _optional_bool(vtk_d, "surface", true, "output.vtk_export.surface")
    vtk_volume = _optional_bool(vtk_d, "volume", false, "output.vtk_export.volume")

    return OutputConfig(
        dir, cgns_enabled, writer, cgns_filename, vtk_enabled, vtk_surface, vtk_volume
    )
end

function validate_component(out::OutputConfig, ctx::AbstractString = "")
    isempty(out.directory) && throw(ConfigError("$(ctx): `directory` must not be empty."))
    if out.cgns_export && isempty(out.cgns_filename)
        throw(
            ConfigError(
            "$(ctx): `cgns_export.filename` must not be empty when `cgns_export.enabled` is true."
        )
        )
    end
    return nothing
end
