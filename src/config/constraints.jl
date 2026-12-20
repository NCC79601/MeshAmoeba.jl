"""
    GeometricConstraintConfig{T <: AbstractFloat}

Validated immutable configuration for a single geometric constraint entry parsed from the
optional `constraints:` YAML section.
"""
struct GeometricConstraintConfig{T <: AbstractFloat}
    name::String
    type::Symbol
    surface_patches::Vector{String}
    aggregation::Symbol
    ks_rho::T
    relative::Bool
    sense::Symbol
    has_min::Bool
    min_value::T
    has_max::Bool
    max_value::T
    projection_dir::Vector{T}
    grid_samples::Vector{Int}
    points::Vector{Vector{T}}
    curve_ref::String
    plane_ref::String
    mode::Symbol
    obstacle_file::String
    min_clearance::T
    obstacle_scale::T
    obstacle_unit::String
    normalize_ks::Bool
end

function GeometricConstraintConfig{T}(
        name::String,
        type::Symbol,
        surface_patches::Vector{String},
        aggregation::Symbol,
        ks_rho::T,
        relative::Bool,
        sense::Symbol,
        has_min::Bool,
        min_value::T,
        has_max::Bool,
        max_value::T,
        projection_dir::Vector{T},
        grid_samples::Vector{Int},
        points::Vector{Vector{T}},
        curve_ref::String,
        plane_ref::String
) where {T <: AbstractFloat}
    return GeometricConstraintConfig{T}(
        name, type, surface_patches, aggregation, ks_rho, relative, sense,
        has_min, min_value, has_max, max_value, projection_dir, grid_samples,
        points, curve_ref, plane_ref, :none, "", zero(T), one(T), "", false
    )
end

function GeometricConstraintConfig{T}(
        name::String,
        type::Symbol,
        surface_patches::Vector{String},
        aggregation::Symbol,
        ks_rho::T,
        relative::Bool,
        sense::Symbol,
        has_min::Bool,
        min_value::T,
        has_max::Bool,
        max_value::T,
        projection_dir::Vector{T},
        grid_samples::Vector{Int},
        points::Vector{Vector{T}},
        curve_ref::String,
        plane_ref::String,
        mode::Symbol,
        obstacle_file::String,
        min_clearance::T
) where {T <: AbstractFloat}
    return GeometricConstraintConfig{T}(
        name, type, surface_patches, aggregation, ks_rho, relative, sense,
        has_min, min_value, has_max, max_value, projection_dir, grid_samples,
        points, curve_ref, plane_ref, mode, obstacle_file, min_clearance,
        one(T), "", false
    )
end

const _CONSTRAINT_KEYS = Set{String}([
    "name",
    "type",
    "surface_patches",
    "aggregation",
    "ks_rho",
    "relative",
    "sense",
    "min_value",
    "max_value",
    "projection_dir",
    "grid_samples",
    "points",
    "curve_ref",
    "plane_ref",
    "mode",
    "obstacle_file",
    "min_clearance",
    "obstacle_scale",
    "obstacle_unit",
    "normalize_ks"
])

const _VALID_CONSTRAINT_TYPES = Set{String}([
    "thickness_0d",
    "thickness_1d",
    "thickness_2d",
    "gauss_volume",
    "hexa_partial_volume",
    "surface_area",
    "menger_curvature_sq",
    "obstacle_containment"
])

function _parse_constraint_dir(val, field::AbstractString)::Vector{Float64}
    val isa AbstractVector && length(val) == 3 ||
        throw(ConfigError("Expected a 3-element vector for `$field`, got $(repr(val))."))
    dir = Float64[
        _parse_float(val[1], "$field[1]"),
        _parse_float(val[2], "$field[2]"),
        _parse_float(val[3], "$field[3]")
    ]
    nrm = sqrt(dir[1]^2 + dir[2]^2 + dir[3]^2)
    nrm > 0.0 ||
        throw(ConfigError("`$field` must have strictly positive norm, got $(repr(dir))."))
    return dir
end

function _parse_constraint_samples(val, field::AbstractString)::Vector{Int}
    val isa AbstractVector ||
        throw(ConfigError("Expected a list of positive integers for `$field`, got $(repr(val))."))
    out = Vector{Int}(undef, length(val))
    for (i, item) in enumerate(val)
        n = _parse_int(item, "$field[$i]")
        n >= 1 || throw(ConfigError("`$field[$i]` must be >= 1, got $n."))
        out[i] = n
    end
    return out
end

function _parse_constraint_points(val, field::AbstractString)::Vector{Vector{Float64}}
    val isa AbstractVector ||
        throw(ConfigError("Expected a list of 3D point vectors for `$field`, got $(repr(val))."))
    out = Vector{Vector{Float64}}(undef, length(val))
    for (i, item) in enumerate(val)
        item isa AbstractVector && length(item) == 3 ||
            throw(ConfigError("Expected a 3-element vector for `$field[$i]`, got $(repr(item))."))
        out[i] = Float64[
            _parse_float(item[1], "$field[$i][1]"),
            _parse_float(item[2], "$field[$i][2]"),
            _parse_float(item[3], "$field[$i][3]")
        ]
    end
    return out
end

function _parse_single_constraint_config(
        item,
        idx::Int
)::GeometricConstraintConfig{Float64}
    ctx = "`constraints[$idx]`"
    item isa AbstractDict || throw(ConfigError("Expected a YAML mapping for $ctx."))
    _reject_unknown_keys(item, _CONSTRAINT_KEYS, ctx)

    name_raw = _require_key(item, "name", ctx)
    name = String(strip(String(name_raw)))
    isempty(name) && throw(ConfigError("`constraints[$idx].name` must be non-empty."))

    type_raw = _require_key(item, "type", ctx)
    type_s = lowercase(strip(String(type_raw)))
    type_s in _VALID_CONSTRAINT_TYPES || throw(
        ConfigError(
        "Invalid `constraints[$idx].type`: \"$type_s\". Supported options: [$(join(sort!(collect(_VALID_CONSTRAINT_TYPES)), ", "))]."
    )
    )

    patches_raw = _require_key(item, "surface_patches", ctx)
    patches = _parse_string_vec(patches_raw, "constraints[$idx].surface_patches")
    isempty(patches) &&
        throw(ConfigError("`constraints[$idx].surface_patches` must be non-empty."))
    for (pi, p) in enumerate(patches)
        isempty(p) &&
            throw(ConfigError("`constraints[$idx].surface_patches[$pi]` must be non-empty."))
    end

    agg_s = lowercase(_optional_string(item, "aggregation", "raw"))
    agg_s in ("raw", "ks") || throw(
        ConfigError("Invalid `constraints[$idx].aggregation`: \"$agg_s\" (expected raw or ks).")
    )

    ks_rho = _optional_float(item, "ks_rho", 50.0, "constraints[$idx].ks_rho")
    ks_rho > 0.0 ||
        throw(ConfigError("`constraints[$idx].ks_rho` must be > 0, got $ks_rho."))

    relative = _optional_bool(item, "relative", false, "constraints[$idx].relative")

    sense_s = lowercase(_optional_string(item, "sense", "min"))
    sense_s in ("min", "max") || throw(
        ConfigError("Invalid `constraints[$idx].sense`: \"$sense_s\" (expected min or max).")
    )

    min_raw = get(item, "min_value", nothing)
    has_min = min_raw !== nothing
    min_value = has_min ? _parse_float(min_raw, "constraints[$idx].min_value") : 0.0

    max_raw = get(item, "max_value", nothing)
    has_max = max_raw !== nothing
    max_value = has_max ? _parse_float(max_raw, "constraints[$idx].max_value") : 0.0

    if has_min && has_max && min_value > max_value
        throw(
            ConfigError(
            "`constraints[$idx].min_value` ($min_value) must be <= `max_value` ($max_value)."
        )
        )
    end

    dir_raw = get(item, "projection_dir", nothing)
    projection_dir = dir_raw === nothing ? Float64[] :
                     _parse_constraint_dir(dir_raw, "constraints[$idx].projection_dir")

    samples_raw = get(item, "grid_samples", nothing)
    grid_samples = samples_raw === nothing ? Int[] :
                   _parse_constraint_samples(samples_raw, "constraints[$idx].grid_samples")

    pts_raw = get(item, "points", nothing)
    points = pts_raw === nothing ? Vector{Float64}[] :
             _parse_constraint_points(pts_raw, "constraints[$idx].points")

    curve_ref = _optional_string(item, "curve_ref", "")
    plane_ref = _optional_string(item, "plane_ref", "")

    min_clearance = _optional_float(
        item, "min_clearance", 0.0, "constraints[$idx].min_clearance"
    )
    min_clearance >= 0.0 || throw(
        ConfigError(
        "`constraints[$idx].min_clearance` must be >= 0, got $min_clearance."
    )
    )

    mode = :none
    obstacle_file = ""
    obstacle_scale = 1.0
    obstacle_unit = ""
    normalize_ks = false
    if type_s == "obstacle_containment"
        mode_raw = _require_key(item, "mode", ctx)
        mode_s = lowercase(strip(String(mode_raw)))
        mode_s in ("keep_out", "contain_inside") || throw(
            ConfigError(
            "Invalid `constraints[$idx].mode`: \"$mode_s\" (expected keep_out or contain_inside)."
        )
        )
        mode = Symbol(mode_s)

        obs_raw = _require_key(item, "obstacle_file", ctx)
        obstacle_file = String(strip(String(obs_raw)))
        isempty(obstacle_file) && throw(
            ConfigError("`constraints[$idx].obstacle_file` must be non-empty.")
        )

        has_unit = haskey(item, "obstacle_unit") && item["obstacle_unit"] !== nothing
        has_scale = haskey(item, "obstacle_scale") && item["obstacle_scale"] !== nothing
        if has_unit && has_scale
            throw(
                ConfigError(
                "`constraints[$idx]` cannot specify both `obstacle_unit` and `obstacle_scale`."
            )
            )
        elseif has_unit
            obstacle_unit = lowercase(strip(String(item["obstacle_unit"])))
            obstacle_scale = _unit_to_meters(obstacle_unit)
        elseif has_scale
            obstacle_scale = _parse_float(
                item["obstacle_scale"], "constraints[$idx].obstacle_scale"
            )
            (isfinite(obstacle_scale) && obstacle_scale > 0.0) || throw(
                ConfigError(
                "`constraints[$idx].obstacle_scale` must be finite and > 0, got $obstacle_scale."
            )
            )
        end
        normalize_ks = _optional_bool(
            item, "normalize_ks", false, "constraints[$idx].normalize_ks"
        )
    else
        for key in ("mode", "obstacle_file", "obstacle_scale", "obstacle_unit",
            "normalize_ks")
            haskey(item, key) && item[key] !== nothing &&
                throw(
                    ConfigError(
                    "`constraints[$idx].$key` is only valid for `type: obstacle_containment`."
                )
                )
        end
    end

    return GeometricConstraintConfig{Float64}(
        name,
        Symbol(type_s),
        patches,
        Symbol(agg_s),
        ks_rho,
        relative,
        Symbol(sense_s),
        has_min,
        min_value,
        has_max,
        max_value,
        projection_dir,
        grid_samples,
        points,
        curve_ref,
        plane_ref,
        mode,
        obstacle_file,
        min_clearance,
        obstacle_scale,
        obstacle_unit,
        normalize_ks
    )
end

"""
    parse_constraints_config(raw_dict::AbstractDict; base_dir::AbstractString = "") -> Vector{GeometricConstraintConfig{Float64}}

Parse and validate the optional `constraints:` YAML section. Returns an empty vector when
absent for backward compatibility with earlier configurations. When `base_dir` is
non-empty, relative `obstacle_file` paths are resolved against `base_dir`. Throws
`ConfigError` on unknown keys, duplicate names, unsupported constraint types, or invalid
parameters.
"""
function parse_constraints_config(
        raw_dict::AbstractDict;
        base_dir::AbstractString = ""
)::Vector{GeometricConstraintConfig{Float64}}
    sec = get(raw_dict, "constraints", nothing)
    sec === nothing && return GeometricConstraintConfig{Float64}[]
    sec isa AbstractVector ||
        throw(ConfigError("Expected a YAML list for `constraints`."))

    configs = Vector{GeometricConstraintConfig{Float64}}(undef, length(sec))
    seen_names = Set{String}()
    for (i, item) in enumerate(sec)
        cfg = _parse_single_constraint_config(item, i)
        if !isempty(base_dir) && !isempty(cfg.obstacle_file) &&
           !isabspath(cfg.obstacle_file)
            resolved = normpath(joinpath(base_dir, cfg.obstacle_file))
            cfg = GeometricConstraintConfig{Float64}(
                cfg.name, cfg.type, cfg.surface_patches, cfg.aggregation, cfg.ks_rho,
                cfg.relative, cfg.sense, cfg.has_min, cfg.min_value, cfg.has_max,
                cfg.max_value, cfg.projection_dir, cfg.grid_samples, cfg.points,
                cfg.curve_ref, cfg.plane_ref, cfg.mode, resolved, cfg.min_clearance,
                cfg.obstacle_scale, cfg.obstacle_unit, cfg.normalize_ks
            )
        end
        if cfg.name in seen_names
            throw(ConfigError("Duplicate constraint name \"$(cfg.name)\" in `constraints`."))
        end
        push!(seen_names, cfg.name)
        configs[i] = cfg
    end
    return configs
end
