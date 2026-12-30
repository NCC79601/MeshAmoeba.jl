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

    if haskey(raw, "turbomachinery")
        throw(
            ConfigError(
            "Legacy top-level `turbomachinery` section is no longer supported; classify `hub`, `shroud`, and `mixing_plane` in `mesh.zones[].patches` and declare gaps in `mesh.zones[].clearances`."
        )
        )
    end
    ref_geom = parse_ref_geom_config(get(raw, "ref_geom", nothing))
    ffd = parse_ffd_config(get(raw, "ffd", nothing))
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
    cfg.metadata.schema_version == CURRENT_CONFIG_SCHEMA_VERSION ||
        throw(
            ConfigError(
            "Unsupported `metadata.schema_version`: $(cfg.metadata.schema_version). Schema v2 (`schema_version: $CURRENT_CONFIG_SCHEMA_VERSION`) is required; legacy v1 configs are not supported."
        )
        )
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

    known_zones = Set{String}(z.name for z in cfg.mesh.zones)
    patch_by_qualified = Dict{String, PatchConfig}()
    patch_matches_unqual = Dict{String, Vector{Tuple{String, PatchConfig}}}()
    known_patches = Set{String}()
    for z in cfg.mesh.zones
        for p in z.patches
            push!(known_patches, p.name)
            push!(known_patches, "$(z.name):$(p.name)")
            patch_by_qualified["$(z.name):$(p.name)"] = p
            push!(get!(patch_matches_unqual, p.name, Tuple{String, PatchConfig}[]), (
                z.name, p))
        end
    end

    if cfg.ffd !== nothing
        bound_2d_zones = Dict{String, String}()
        for b in cfg.ffd.blocks
            if b.bind.kind === :zones
                b.dim == 2 || throw(
                    ConfigError("FFD block `$(b.name)`: `bind.zones` requires `dim: 2`.")
                )
                isempty(b.bind.free_exterior) || throw(
                    ConfigError(
                    "FFD block `$(b.name)`: `bind.free_exterior` is only valid with `bind.patches`."
                )
                )
                isempty(b.bind.targets) && throw(
                    ConfigError("FFD block `$(b.name)`: `bind.zones` must not be empty.")
                )
                for zn in b.bind.targets
                    zn in known_zones || throw(
                        ConfigError(
                        "FFD block `$(b.name)` binds unknown zone `$zn`."
                    )
                    )
                    if haskey(bound_2d_zones, zn)
                        throw(
                            ConfigError(
                            "Zone `$zn` is bound by multiple 2D FFD blocks (`$(bound_2d_zones[zn])` and `$(b.name)`)."
                        )
                        )
                    end
                    bound_2d_zones[zn] = b.name
                end
            elseif b.bind.kind === :patches
                b.dim == 3 || throw(
                    ConfigError("FFD block `$(b.name)`: `bind.patches` requires `dim: 3`.")
                )
                isempty(b.bind.targets) && throw(
                    ConfigError("FFD block `$(b.name)`: `bind.patches` must not be empty.")
                )
                for spec in b.bind.targets
                    pc = if occursin(":", spec)
                        haskey(patch_by_qualified, spec) || throw(
                            ConfigError(
                            "FFD block `$(b.name)` binds unknown patch `$spec`."
                        )
                        )
                        patch_by_qualified[spec]
                    else
                        ms = get(patch_matches_unqual, spec, Tuple{String, PatchConfig}[])
                        isempty(ms) && throw(
                            ConfigError(
                            "FFD block `$(b.name)` binds unknown patch `$spec`."
                        )
                        )
                        length(ms) > 1 && throw(
                            ConfigError(
                            "FFD block `$(b.name)` binds ambiguous patch `$spec` across zones $([m[1] for m in ms]); qualify as `Zone:Patch`."
                        )
                        )
                        ms[1][2]
                    end
                    pc.motion === :deform || throw(
                        ConfigError(
                        "FFD block `$(b.name)` binds patch `$spec` with `motion: $(pc.motion)`; only `motion: deform` patches can be bound to a 3D FFD block."
                    )
                    )
                end
                if !isempty(b.bind.free_exterior)
                    all(s -> !isempty(strip(s)), b.bind.free_exterior) || throw(
                        ConfigError(
                        "FFD block `$(b.name)`: `bind.free_exterior` contains an empty entry."
                    )
                    )
                    length(unique(b.bind.free_exterior)) == length(b.bind.free_exterior) ||
                        throw(
                            ConfigError(
                            "FFD block `$(b.name)`: `bind.free_exterior` contains duplicate entries."
                        )
                        )
                    t_set = Set{String}(b.bind.targets)
                    for spec in b.bind.free_exterior
                        spec in t_set || throw(
                            ConfigError(
                            "FFD block `$(b.name)`: `bind.free_exterior` entry `$spec` must also appear in `bind.patches`."
                        )
                        )
                    end
                end
            elseif b.bind.kind === :container
                b.dim == 3 || throw(
                    ConfigError("FFD block `$(b.name)`: `bind.container` requires `dim: 3`.")
                )
                isempty(b.bind.free_exterior) || throw(
                    ConfigError(
                    "FFD block `$(b.name)`: `bind.free_exterior` is only valid with `bind.patches`."
                )
                )
            else
                throw(ConfigError("FFD block `$(b.name)`: invalid bind kind `:$(b.bind.kind)`."))
            end
        end

        blk_by_name = Dict{String, FFDBlockConfig}(b.name => b for b in cfg.ffd.blocks)
        cpl_by_name = Dict{String, NestedCouplingConfig}(
            c.block_name => c for c in cfg.ffd.couplings
        )
        for c in cfg.ffd.couplings
            c.mode in _VALID_COUPLING_MODES || throw(
                ConfigError(
                "FFD coupling for `$(c.block_name)` has invalid `nesting_mode`: `:$(c.mode)`."
            )
            )
            child_blk = get(blk_by_name, c.block_name, nothing)
            if c.mode === :rigid_translate
                isempty(c.parent_name) && throw(
                    ConfigError(
                    "FFD block `$(c.block_name)` with `nesting_mode: rigid_translate` requires `parent`."
                )
                )
                parent_blk = get(blk_by_name, c.parent_name, nothing)
                (child_blk !== nothing && parent_blk !== nothing) || throw(
                    ConfigError(
                    "FFD block `$(c.block_name)` references unknown parent `$(c.parent_name)`."
                )
                )
                (child_blk.dim == 3 && parent_blk.dim == 3) || throw(
                    ConfigError(
                    "FFD block `$(c.block_name)` with `nesting_mode: rigid_translate` requires same-dimension 3D-to-3D coupling (got dim $(parent_blk.dim) -> $(child_blk.dim))."
                )
                )
                any(p -> p[1] != 0 || p[2] != 0, child_blk.clamped_faces) && throw(
                    ConfigError(
                    "FFD block `$(c.block_name)` with `nesting_mode: rigid_translate` cannot specify non-zero `clamped_faces`; use `bind.free_exterior` for transition patches."
                )
                )
                pc = get(cpl_by_name, c.parent_name, nothing)
                (pc === nothing || isempty(pc.parent_name)) || throw(
                    ConfigError(
                    "Invalid `:rigid_translate` nesting for block `$(c.block_name)` under non-root parent `$(c.parent_name)`; `:rigid_translate` is limited to 2 levels with a `:root` parent."
                )
                )
            end
            if !isempty(c.parent_name)
                pc = get(cpl_by_name, c.parent_name, nothing)
                if pc !== nothing && pc.mode === :rigid_translate
                    throw(
                        ConfigError(
                        "Invalid nesting for block `$(c.block_name)` under `:rigid_translate` parent `$(c.parent_name)`; `:rigid_translate` blocks cannot have child blocks."
                    )
                    )
                end
            end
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
