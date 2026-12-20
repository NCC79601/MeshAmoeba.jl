"""
    DeformationConfig(metadata, mesh, output[, ref_geom, ffd, design_variables, surface_constraints, idwarp, constraints])

Top-level validated configuration loaded from a monolithic YAML file. Optional
parameterization, volume-deformation, and geometric-constraint sections default to
`nothing` or empty vectors for full backward compatibility.
"""
struct DeformationConfig
    metadata::MetadataConfig
    mesh::MeshConfig
    output::OutputConfig
    ref_geom::Vector{RefGeomEntryConfig}
    ffd::Union{Nothing, FFDConfig}
    design_variables::Vector{DesignVarConfig}
    surface_constraints::Vector{SurfaceConstraintConfig}
    idwarp::Union{Nothing, IDWarpConfig{Float64}}
    constraints::Vector{GeometricConstraintConfig{Float64}}
end

function DeformationConfig(
        metadata::MetadataConfig,
        mesh::MeshConfig,
        output::OutputConfig
)
    return DeformationConfig(
        metadata,
        mesh,
        output,
        RefGeomEntryConfig[],
        nothing,
        DesignVarConfig[],
        SurfaceConstraintConfig[],
        nothing,
        GeometricConstraintConfig{Float64}[]
    )
end

function DeformationConfig(
        metadata::MetadataConfig,
        mesh::MeshConfig,
        output::OutputConfig,
        ref_geom::Vector{RefGeomEntryConfig},
        ffd::Union{Nothing, FFDConfig},
        design_variables::Vector{DesignVarConfig},
        surface_constraints::Vector{SurfaceConstraintConfig}
)
    return DeformationConfig(
        metadata,
        mesh,
        output,
        ref_geom,
        ffd,
        design_variables,
        surface_constraints,
        nothing,
        GeometricConstraintConfig{Float64}[]
    )
end

function DeformationConfig(
        metadata::MetadataConfig,
        mesh::MeshConfig,
        output::OutputConfig,
        ref_geom::Vector{RefGeomEntryConfig},
        ffd::Union{Nothing, FFDConfig},
        design_variables::Vector{DesignVarConfig},
        surface_constraints::Vector{SurfaceConstraintConfig},
        idwarp::Union{Nothing, IDWarpConfig{Float64}}
)
    return DeformationConfig(
        metadata,
        mesh,
        output,
        ref_geom,
        ffd,
        design_variables,
        surface_constraints,
        idwarp,
        GeometricConstraintConfig{Float64}[]
    )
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

    ref_geom = parse_ref_geom_config(get(raw, "ref_geom", nothing))
    ffd = parse_ffd_config(get(raw, "ffd", nothing), get(raw, "turbomachinery", nothing))
    dvs = parse_design_variables_config(get(raw, "design_variables", nothing))
    scs = parse_surface_constraints_config(get(raw, "surface_constraints", nothing))
    idwarp = parse_idwarp_config(raw)
    constraints = parse_constraints_config(raw; base_dir = base_dir)

    cfg = DeformationConfig(
        metadata, mesh, output, ref_geom, ffd, dvs, scs, idwarp, constraints
    )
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

    ref_kinds = Dict{String, Symbol}(r.name => r.kind for r in cfg.ref_geom)
    for dv in cfg.design_variables
        if !isempty(dv.ref_axis)
            haskey(ref_kinds, dv.ref_axis) || throw(
                ConfigError(
                "Design variable `$(dv.name)` references unknown `ref_axis` `$(dv.ref_axis)`."
            )
            )
            ref_kinds[dv.ref_axis] == :axis || throw(
                ConfigError(
                "Design variable `$(dv.name)` references `$(dv.ref_axis)` of type `:$(ref_kinds[dv.ref_axis])`, expected `:axis`."
            )
            )
        end
    end
    for sc in cfg.surface_constraints
        if !isempty(sc.ref_plane)
            haskey(ref_kinds, sc.ref_plane) || throw(
                ConfigError(
                "Surface constraint `$(sc.name)` references unknown `ref_plane` `$(sc.ref_plane)`."
            )
            )
            ref_kinds[sc.ref_plane] == :plane || throw(
                ConfigError(
                "Surface constraint `$(sc.name)` references `$(sc.ref_plane)` of type `:$(ref_kinds[sc.ref_plane])`, expected `:plane`."
            )
            )
        end
    end

    known_patches = Set{String}()
    for z in cfg.mesh.zones
        for p in z.patches
            push!(known_patches, p.name)
        end
    end

    if cfg.idwarp !== nothing && cfg.idwarp.endwall_follow !== nothing
        ef = cfg.idwarp.endwall_follow
        for pname in ef.freeze_u_on_patches
            pname in known_patches || throw(
                ConfigError(
                "`idwarp.endwall_follow.freeze_u_on_patches` references unknown patch `$pname`."
            )
            )
        end
        for pname in ef.freeze_theta_on_patches
            pname in known_patches || throw(
                ConfigError(
                "`idwarp.endwall_follow.freeze_theta_on_patches` references unknown patch `$pname`."
            )
            )
        end
    end

    for c in cfg.constraints
        for pname in c.surface_patches
            pname in known_patches || throw(
                ConfigError(
                "Constraint `$(c.name)` references unknown surface patch `$pname`."
            )
            )
        end
        if !isempty(c.curve_ref)
            haskey(ref_kinds, c.curve_ref) || throw(
                ConfigError(
                "Constraint `$(c.name)` references unknown `curve_ref` `$(c.curve_ref)`."
            )
            )
            ref_kinds[c.curve_ref] == :curve || throw(
                ConfigError(
                "Constraint `$(c.name)` references `$(c.curve_ref)` of type `:$(ref_kinds[c.curve_ref])`, expected `:curve`."
            )
            )
        end
        if !isempty(c.plane_ref)
            haskey(ref_kinds, c.plane_ref) || throw(
                ConfigError(
                "Constraint `$(c.name)` references unknown `plane_ref` `$(c.plane_ref)`."
            )
            )
            ref_kinds[c.plane_ref] == :plane || throw(
                ConfigError(
                "Constraint `$(c.name)` references `$(c.plane_ref)` of type `:$(ref_kinds[c.plane_ref])`, expected `:plane`."
            )
            )
        end
    end
    return nothing
end
