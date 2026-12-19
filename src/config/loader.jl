"""
    DeformationConfig(metadata::MetadataConfig, mesh::MeshConfig, output::OutputConfig)

Top-level validated configuration loaded from a monolithic YAML file.
"""
struct DeformationConfig
    metadata::MetadataConfig
    mesh::MeshConfig
    output::OutputConfig
end

"""
    load_config(path::AbstractString) -> DeformationConfig

Load, parse, and validate a YAML configuration file from `path`. Relative paths in
`mesh` and `output` are resolved relative to the directory containing `path`.
"""
function load_config(path::AbstractString)::DeformationConfig
    abs_path = abspath(path)
    isfile(abs_path) || throw(ConfigError("Configuration file not found: $abs_path"))
    raw = YAML.load_file(abs_path)
    if !(raw isa AbstractDict)
        throw(ConfigError("Top-level YAML document must be a mapping: $abs_path"))
    end

    base_dir = dirname(abs_path)
    meta_raw = get(raw, "metadata", Dict{String, Any}())
    meta_raw isa AbstractDict || throw(ConfigError("Expected mapping for `metadata`."))
    metadata = MetadataConfig(meta_raw)

    mesh_raw = _require_key(raw, "mesh", "root")
    mesh_raw isa AbstractDict || throw(ConfigError("Expected mapping for `mesh`."))
    mesh = MeshConfig(mesh_raw; base_dir = base_dir)

    out_raw = get(raw, "output", Dict{String, Any}())
    out_raw isa AbstractDict || throw(ConfigError("Expected mapping for `output`."))
    output = OutputConfig(out_raw; base_dir = base_dir, case_name = metadata.name)

    cfg = DeformationConfig(metadata, mesh, output)
    validate_config(cfg)
    return cfg
end

"""
    validate_config(cfg::DeformationConfig)

Validate all subsystems of `cfg`, throwing `ConfigError` on invalid settings.
"""
function validate_config(cfg::DeformationConfig)
    cfg.metadata.schema_version >= 1 ||
        throw(ConfigError("`metadata.schema_version` must be >= 1."))
    validate_component(cfg.mesh, "mesh")
    validate_component(cfg.output, "output")
    return nothing
end
