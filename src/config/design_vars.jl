"""
    DesignVarConfig

Immutable ordered specification for a single design-variable operator (`:bare_cp`,
`:local_shift`, `:section_twist`, `:section_scale`, or `:rigid_axis_rotation`).
"""
struct DesignVarConfig
    name::String
    kind::Symbol
    target_indices::Vector{Int}
    components::Vector{Int}
    origin::SVector{3, Float64}
    axis::SVector{3, Float64}
    ref_axis::String
    scale::Float64
    scale_mask::SVector{3, Float64}
    bounds::Tuple{Float64, Float64}
end

"""
    SurfaceConstraintConfig

Immutable ordered specification for a boundary/surface constraint (`:mirrored_cp`,
`:plane_projection`, `:endwall_projection`, or `:mixing_plane`).
"""
struct SurfaceConstraintConfig
    name::String
    kind::Symbol
    patch_names::Vector{String}
    src_indices::Vector{Int}
    mirror_indices::Vector{Int}
    clamped_indices::Vector{Int}
    node_indices::Vector{Int}
    origin::SVector{3, Float64}
    normal::SVector{3, Float64}
    ref_plane::String
end

const _VALID_DV_KINDS = Set([
    :bare_cp, :local_shift, :section_twist, :section_scale, :rigid_axis_rotation
])
const _VALID_DV_KEYS = Set([
    "name", "type", "target_indices", "components", "origin", "axis", "direction",
    "ref_axis", "scale", "scale_mask", "bounds"
])
const _VALID_SC_KINDS = Set([
    :mirrored_cp, :plane_projection, :endwall_projection, :mixing_plane
])
const _VALID_SC_KEYS = Set([
    "name", "type", "patches", "src_indices", "mirror_indices", "clamped_indices",
    "node_indices", "origin", "normal", "ref_plane"
])

"""
    parse_design_variables_config(raw) -> Vector{DesignVarConfig}

Parse and validate an optional ordered `design_variables` YAML sequence. Returns an empty
vector when `raw === nothing`.
"""
function parse_design_variables_config(raw)::Vector{DesignVarConfig}
    raw === nothing && return DesignVarConfig[]
    raw isa AbstractVector ||
        throw(ConfigError("Expected sequence for `design_variables`."))
    dvs = DesignVarConfig[]
    seen = Set{String}()
    for (i, item) in enumerate(raw)
        ctx = "design_variables[$i]"
        item isa AbstractDict || throw(ConfigError("Expected mapping for `$ctx`."))
        _reject_unknown_keys(item, _VALID_DV_KEYS, ctx)
        name = _optional_string(item, "name", "")
        isempty(name) && throw(ConfigError("Missing `name` in `$ctx`."))
        name in seen && throw(ConfigError("Duplicate design variable name `$name`."))
        push!(seen, name)

        kind = Symbol(lowercase(_optional_string(item, "type", "")))
        kind in _VALID_DV_KINDS ||
            throw(ConfigError("Unsupported design variable type `:$kind` in `$ctx`."))

        tidx = haskey(item, "target_indices") ?
               _parse_int_vec(item["target_indices"], "$ctx.target_indices") : Int[]
        isempty(tidx) && throw(ConfigError("`$ctx.target_indices` must be non-empty."))
        any(k -> k < 1, tidx) &&
            throw(ConfigError("`$ctx.target_indices` entries must be >= 1."))

        comps = haskey(item, "components") ?
                _parse_int_vec(item["components"], "$ctx.components") : Int[]
        if kind == :bare_cp
            isempty(comps) &&
                throw(ConfigError("`bare_cp` DV `$name` requires non-empty `components`."))
            all(c -> 1 <= c <= 3, comps) ||
                throw(ConfigError("`$ctx.components` entries must lie in 1..3."))
        end

        ov = haskey(item, "origin") ? _parse_float_vec(item["origin"], "$ctx.origin") :
             [0.0, 0.0, 0.0]
        length(ov) == 3 || throw(ConfigError("`$ctx.origin` must have length 3."))
        av = if haskey(item, "axis")
            _parse_float_vec(item["axis"], "$ctx.axis")
        elseif haskey(item, "direction")
            _parse_float_vec(item["direction"], "$ctx.direction")
        else
            [0.0, 0.0, 1.0]
        end
        length(av) == 3 || throw(ConfigError("`$ctx.axis` must have length 3."))
        ax_sv = SVector{3, Float64}(av[1], av[2], av[3])
        ref_axis = _optional_string(item, "ref_axis", "")
        if kind in (:local_shift, :section_twist) && norm(ax_sv) == 0.0
            throw(ConfigError("DV `$name` requires a non-zero axis/direction vector."))
        end
        if kind == :rigid_axis_rotation && isempty(ref_axis) && norm(ax_sv) == 0.0
            throw(ConfigError("DV `$name` requires `ref_axis` or non-zero `axis`."))
        end

        scale = _optional_float(item, "scale", 1.0, "$ctx.scale")
        sm_v = haskey(item, "scale_mask") ?
               _parse_float_vec(item["scale_mask"], "$ctx.scale_mask") : [1.0, 1.0, 1.0]
        length(sm_v) == 3 || throw(ConfigError("`$ctx.scale_mask` must have length 3."))

        bnds = (-Inf, Inf)
        if haskey(item, "bounds") && item["bounds"] !== nothing
            bv = _parse_float_vec(item["bounds"], "$ctx.bounds")
            (length(bv) == 2 && bv[1] <= bv[2]) || throw(
                ConfigError("`$ctx.bounds` must be `[lower, upper]` with lower <= upper.")
            )
            bnds = (bv[1], bv[2])
        end

        push!(
            dvs,
            DesignVarConfig(
                name, kind, tidx, comps,
                SVector{3, Float64}(ov[1], ov[2], ov[3]),
                norm(ax_sv) > 0.0 ? ax_sv / norm(ax_sv) : ax_sv,
                ref_axis, scale,
                SVector{3, Float64}(sm_v[1], sm_v[2], sm_v[3]),
                bnds
            )
        )
    end
    return dvs
end

"""
    parse_surface_constraints_config(raw) -> Vector{SurfaceConstraintConfig}

Parse and validate an optional ordered `surface_constraints` YAML sequence. Returns an
empty vector when `raw === nothing`.
"""
function parse_surface_constraints_config(raw)::Vector{SurfaceConstraintConfig}
    raw === nothing && return SurfaceConstraintConfig[]
    raw isa AbstractVector ||
        throw(ConfigError("Expected sequence for `surface_constraints`."))
    scs = SurfaceConstraintConfig[]
    seen = Set{String}()
    for (i, item) in enumerate(raw)
        ctx = "surface_constraints[$i]"
        item isa AbstractDict || throw(ConfigError("Expected mapping for `$ctx`."))
        _reject_unknown_keys(item, _VALID_SC_KEYS, ctx)
        name = _optional_string(item, "name", "")
        isempty(name) && throw(ConfigError("Missing `name` in `$ctx`."))
        name in seen && throw(ConfigError("Duplicate surface constraint name `$name`."))
        push!(seen, name)

        kind = Symbol(lowercase(_optional_string(item, "type", "")))
        kind in _VALID_SC_KINDS ||
            throw(ConfigError("Unsupported surface constraint type `:$kind` in `$ctx`."))

        patches = haskey(item, "patches") ?
                  _parse_string_vec(item["patches"], "$ctx.patches") : String[]
        src = haskey(item, "src_indices") ?
              _parse_int_vec(item["src_indices"], "$ctx.src_indices") : Int[]
        mir = haskey(item, "mirror_indices") ?
              _parse_int_vec(item["mirror_indices"], "$ctx.mirror_indices") : Int[]
        clp = haskey(item, "clamped_indices") ?
              _parse_int_vec(item["clamped_indices"], "$ctx.clamped_indices") : Int[]
        nidx = haskey(item, "node_indices") ?
               _parse_int_vec(item["node_indices"], "$ctx.node_indices") : Int[]
        if kind == :mirrored_cp && length(src) != length(mir)
            throw(
                ConfigError("`mirrored_cp` constraint `$name` requires equal `src_indices` and `mirror_indices` lengths.")
            )
        end

        ov = haskey(item, "origin") ? _parse_float_vec(item["origin"], "$ctx.origin") :
             [0.0, 0.0, 0.0]
        nv = haskey(item, "normal") ? _parse_float_vec(item["normal"], "$ctx.normal") :
             [0.0, 1.0, 0.0]
        (length(ov) == 3 && length(nv) == 3) ||
            throw(ConfigError("Plane vectors in `$ctx` must have length 3."))
        n_sv = SVector{3, Float64}(nv[1], nv[2], nv[3])
        ref_plane = _optional_string(item, "ref_plane", "")
        if kind in (:mirrored_cp, :plane_projection) && isempty(ref_plane) &&
           norm(n_sv) == 0.0
            throw(
                ConfigError("Constraint `$name` requires `ref_plane` or non-zero `normal`.")
            )
        end

        push!(
            scs,
            SurfaceConstraintConfig(
                name, kind, patches, src, mir, clp, nidx,
                SVector{3, Float64}(ov[1], ov[2], ov[3]),
                norm(n_sv) > 0.0 ? n_sv / norm(n_sv) : n_sv,
                ref_plane
            )
        )
    end
    return scs
end

"""
    build_design_variable(cfg::DesignVarConfig; ref_registry = nothing) -> AbstractDesignVariable

Construct the concrete runtime `AbstractDesignVariable` corresponding to `cfg`.
"""
function build_design_variable(
        cfg::DesignVarConfig;
        ref_registry = nothing
)::AbstractDesignVariable
    if cfg.kind == :bare_cp
        return BareCPDV(
            cfg.name, cfg.target_indices, cfg.components;
            scale = cfg.scale, bounds = cfg.bounds
        )
    elseif cfg.kind == :local_shift
        return LocalShiftDV(
            cfg.name, cfg.target_indices, cfg.axis;
            scale = cfg.scale, bounds = cfg.bounds
        )
    elseif cfg.kind == :section_twist
        return SectionTwistDV(
            cfg.name, cfg.target_indices, cfg.origin, cfg.axis;
            scale = cfg.scale, bounds = cfg.bounds
        )
    elseif cfg.kind == :section_scale
        return SectionScaleDV(
            cfg.name, cfg.target_indices, cfg.origin;
            scale_mask = cfg.scale_mask, scale = cfg.scale, bounds = cfg.bounds
        )
    elseif cfg.kind == :rigid_axis_rotation
        if !isempty(cfg.ref_axis)
            ref_registry === nothing && throw(
                ConfigError("`ref_registry` required to resolve `ref_axis = \"$(cfg.ref_axis)\"`.")
            )
            ax = get_ref(ref_registry, cfg.ref_axis)
            return RigidAxisRotationDV(
                cfg.name, cfg.target_indices, ax;
                scale = cfg.scale, bounds = cfg.bounds
            )
        end
        return RigidAxisRotationDV(
            cfg.name, cfg.target_indices, cfg.origin, cfg.axis;
            scale = cfg.scale, bounds = cfg.bounds
        )
    end
    throw(ConfigError("Unsupported design variable kind `$(cfg.kind)`."))
end

"""
    build_planar_constraint(cfg::SurfaceConstraintConfig; ref_registry = nothing) -> AbstractBoundaryConstraint

Construct a planar runtime constraint (`MirroredCPConstraint` or
`PlaneProjectionConstraint`) from `cfg`. Turbomachinery curve constraints
(`:endwall_projection`, `:mixing_plane`) are constructed via their respective
turbomachinery constructors.
"""
function build_planar_constraint(
        cfg::SurfaceConstraintConfig;
        ref_registry = nothing
)::AbstractBoundaryConstraint
    plane = if !isempty(cfg.ref_plane)
        ref_registry === nothing && throw(
            ConfigError("`ref_registry` required to resolve `ref_plane = \"$(cfg.ref_plane)\"`.")
        )
        get_ref(ref_registry, cfg.ref_plane)
    else
        RefPlane(cfg.name * "_plane", cfg.origin, cfg.normal)
    end
    if cfg.kind == :mirrored_cp
        return MirroredCPConstraint(
            cfg.name, plane;
            src_indices = cfg.src_indices,
            mirror_indices = cfg.mirror_indices,
            clamped_indices = cfg.clamped_indices
        )
    elseif cfg.kind == :plane_projection
        return PlaneProjectionConstraint(cfg.name, cfg.node_indices, plane)
    end
    throw(
        ConfigError("Constraint kind `:$(cfg.kind)` requires a turbomachinery curve constructor.")
    )
end
