"""
    RefGeomEntryConfig

Immutable configuration for a single named reference-geometry primitive (`:point`, `:axis`,
`:plane`, or `:curve`).
"""
struct RefGeomEntryConfig
    name::String
    kind::Symbol
    origin::SVector{3, Float64}
    vector::SVector{3, Float64}
    points::Matrix{Float64}
    dependencies::Vector{String}
end

"""
    FFDBlockConfig

Immutable configuration for a single 2D or 3D B-spline FFD control block (`:box`,
`:control_points`, or `:meridional_2d`).
"""
struct FFDBlockConfig
    name::String
    kind::Symbol
    dim::Int
    bmin::Vector{Float64}
    bmax::Vector{Float64}
    n_cp::Vector{Int}
    degrees::Vector{Int}
    clamped_faces::Vector{Tuple{Int, Int}}
    control_points::Union{Nothing, Array{Float64}}
    target_zones::Vector{String}
    target_patches::Vector{String}
    curve_type::Symbol
    container_only::Bool
end

# Backward-compatible 9-argument constructor (defaults empty target filters, :bspline, container_only=false).
function FFDBlockConfig(
        name::String,
        kind::Symbol,
        dim::Int,
        bmin::Vector{Float64},
        bmax::Vector{Float64},
        n_cp::Vector{Int},
        degrees::Vector{Int},
        clamped_faces::Vector{Tuple{Int, Int}},
        control_points::Union{Nothing, Array{Float64}}
)
    return FFDBlockConfig(
        name, kind, dim, bmin, bmax, n_cp, degrees, clamped_faces, control_points,
        String[], String[], :bspline, false
    )
end

# Backward-compatible 11-argument constructor (defaults curve_type = :bspline, container_only=false).
function FFDBlockConfig(
        name::String,
        kind::Symbol,
        dim::Int,
        bmin::Vector{Float64},
        bmax::Vector{Float64},
        n_cp::Vector{Int},
        degrees::Vector{Int},
        clamped_faces::Vector{Tuple{Int, Int}},
        control_points::Union{Nothing, Array{Float64}},
        target_zones::Vector{String},
        target_patches::Vector{String}
)
    return FFDBlockConfig(
        name, kind, dim, bmin, bmax, n_cp, degrees, clamped_faces, control_points,
        target_zones, target_patches, :bspline, false
    )
end

# Backward-compatible 12-argument constructor (defaults container_only=false).
function FFDBlockConfig(
        name::String,
        kind::Symbol,
        dim::Int,
        bmin::Vector{Float64},
        bmax::Vector{Float64},
        n_cp::Vector{Int},
        degrees::Vector{Int},
        clamped_faces::Vector{Tuple{Int, Int}},
        control_points::Union{Nothing, Array{Float64}},
        target_zones::Vector{String},
        target_patches::Vector{String},
        curve_type::Symbol
)
    return FFDBlockConfig(
        name, kind, dim, bmin, bmax, n_cp, degrees, clamped_faces, control_points,
        target_zones, target_patches, curve_type, false
    )
end

function Base.:(==)(a::FFDBlockConfig, b::FFDBlockConfig)
    return a.name == b.name && a.kind == b.kind && a.dim == b.dim &&
           a.bmin == b.bmin && a.bmax == b.bmax && a.n_cp == b.n_cp &&
           a.degrees == b.degrees && a.clamped_faces == b.clamped_faces &&
           a.control_points == b.control_points &&
           a.target_zones == b.target_zones && a.target_patches == b.target_patches &&
           a.curve_type === b.curve_type && a.container_only == b.container_only
end

function Base.hash(a::FFDBlockConfig, h::UInt)
    return hash(
        a.container_only,
        hash(
            a.curve_type,
            hash(
                a.target_patches,
                hash(
                    a.target_zones,
                    hash(
                        a.control_points,
                        hash(
                            a.clamped_faces,
                            hash(
                                a.degrees,
                                hash(
                                    a.n_cp,
                                    hash(
                                        a.bmax,
                                        hash(
                                            a.bmin,
                                            hash(
                                                a.dim,
                                                hash(
                                                    a.kind,
                                                    hash(a.name, hash(:FFDBlockConfig, h))
                                                )
                                            )
                                        )
                                    )
                                )
                            )
                        )
                    )
                )
            )
        )
    )
end

"""
    NestedCouplingConfig

Immutable configuration linking a child FFD block to a parent block via `:root`,
`:param_space`, or `:physical_additive`. Supports both same-dimension hierarchies and
cross-dimension 2D meridional (`dim = 2`) to 3D (`dim = 3`) parent couplings.
"""
struct NestedCouplingConfig
    block_name::String
    parent_name::String
    mode::Symbol
end

"""
    TipClearanceConfig

Immutable configuration entry specifying an endwall clearance (`:hub` or `:shroud`),
physical clearance value (`>= 0`), and the target blade patch names (supporting
`"Patch"` or `"Zone:Patch"`).
"""
struct TipClearanceConfig
    endwall::Symbol
    clearance::Float64
    patches::Vector{String}
end

function Base.:(==)(a::TipClearanceConfig, b::TipClearanceConfig)
    return a.endwall === b.endwall && a.clearance == b.clearance && a.patches == b.patches
end

function Base.hash(a::TipClearanceConfig, h::UInt)
    return hash(a.patches, hash(a.clearance, hash(a.endwall, hash(:TipClearanceConfig, h))))
end

"""
    TurbomachineryConfig

Immutable optional configuration for constant physical tip-clearance offset, axisymmetric
endwall projection, and parametric `(u, v)` mixing-plane curves.
"""
struct TurbomachineryConfig
    tip_clearance::Union{Nothing, Float64}
    tip_clearance_profile::Vector{Float64}
    endwall_patches::Vector{String}
    mixing_plane_uv::Matrix{Float64}
    mixing_plane_patches::Vector{String}
    hub_tip_patches::Vector{String}
    hub_tip_clearance::Union{Nothing, Float64}
    shroud_tip_patches::Vector{String}
    shroud_tip_clearance::Union{Nothing, Float64}
    tip_clearances::Vector{TipClearanceConfig}
    swirl_preconditioning::Bool
end

# Backward-compatible 5-argument constructor.
function TurbomachineryConfig(
        tip_clearance::Union{Nothing, Float64},
        tip_clearance_profile::Vector{Float64},
        endwall_patches::Vector{String},
        mixing_plane_uv::Matrix{Float64},
        mixing_plane_patches::Vector{String}
)
    return TurbomachineryConfig(
        tip_clearance, tip_clearance_profile, endwall_patches, mixing_plane_uv,
        mixing_plane_patches, String[], nothing, String[], nothing,
        TipClearanceConfig[], false
    )
end

# Backward-compatible 9-argument constructor.
function TurbomachineryConfig(
        tip_clearance::Union{Nothing, Float64},
        tip_clearance_profile::Vector{Float64},
        endwall_patches::Vector{String},
        mixing_plane_uv::Matrix{Float64},
        mixing_plane_patches::Vector{String},
        hub_tip_patches::Vector{String},
        hub_tip_clearance::Union{Nothing, Float64},
        shroud_tip_patches::Vector{String},
        shroud_tip_clearance::Union{Nothing, Float64}
)
    return TurbomachineryConfig(
        tip_clearance, tip_clearance_profile, endwall_patches, mixing_plane_uv,
        mixing_plane_patches, hub_tip_patches, hub_tip_clearance,
        shroud_tip_patches, shroud_tip_clearance, TipClearanceConfig[], false
    )
end

# Backward-compatible 10-argument constructor.
function TurbomachineryConfig(
        tip_clearance::Union{Nothing, Float64},
        tip_clearance_profile::Vector{Float64},
        endwall_patches::Vector{String},
        mixing_plane_uv::Matrix{Float64},
        mixing_plane_patches::Vector{String},
        hub_tip_patches::Vector{String},
        hub_tip_clearance::Union{Nothing, Float64},
        shroud_tip_patches::Vector{String},
        shroud_tip_clearance::Union{Nothing, Float64},
        tip_clearances::Vector{TipClearanceConfig}
)
    return TurbomachineryConfig(
        tip_clearance, tip_clearance_profile, endwall_patches, mixing_plane_uv,
        mixing_plane_patches, hub_tip_patches, hub_tip_clearance,
        shroud_tip_patches, shroud_tip_clearance, tip_clearances, false
    )
end

"""
    FFDConfig

Top-level optional FFD parameterization configuration.
"""
struct FFDConfig
    blocks::Vector{FFDBlockConfig}
    couplings::Vector{NestedCouplingConfig}
    turbomachinery::Union{Nothing, TurbomachineryConfig}
end

const _VALID_REF_KINDS = Set([:point, :axis, :plane, :curve])
const _VALID_FFD_BLOCK_KEYS = Set([
    "name", "type", "dim", "min", "max", "n_cp", "degrees", "clamped_faces",
    "control_points", "parent", "nesting_mode", "target_zones", "target_patches",
    "curve_type", "container_only"
])
const _VALID_COUPLING_MODES = Set([:root, :param_space, :physical_additive])

function _reject_unknown_keys(d::AbstractDict, allowed::Set{String}, ctx::AbstractString)
    for k in keys(d)
        ks = String(k)
        ks in allowed || throw(
            ConfigError("Unknown configuration key `$ks` in `$ctx`.")
        )
    end
    return nothing
end

function _parse_float_vec(v, ctx::AbstractString)::Vector{Float64}
    v isa AbstractVector || throw(ConfigError("Expected sequence for `$ctx`."))
    return Float64[_parse_float(x, "$ctx[$i]") for (i, x) in enumerate(v)]
end

function _parse_int_vec(v, ctx::AbstractString)::Vector{Int}
    v isa AbstractVector || throw(ConfigError("Expected integer sequence for `$ctx`."))
    return Int[_parse_int(x, "$ctx[$i]") for (i, x) in enumerate(v)]
end

function _parse_float_matrix(v, nrows::Int, ctx::AbstractString)::Matrix{Float64}
    v isa AbstractVector || throw(ConfigError("Expected list of rows for `$ctx`."))
    n = length(v)
    m = Matrix{Float64}(undef, nrows, n)
    for (j, row) in enumerate(v)
        rf = _parse_float_vec(row, "$ctx[$j]")
        length(rf) == nrows ||
            throw(ConfigError("Expected length $nrows for `$ctx[$j]`, got $(length(rf))."))
        for i in 1:nrows
            m[i, j] = rf[i]
        end
    end
    return m
end

"""
    parse_ref_geom_config(raw) -> Vector{RefGeomEntryConfig}

Parse and validate an optional `ref_geom` YAML sequence. Returns an empty vector when
`raw === nothing`.
"""
function parse_ref_geom_config(raw)::Vector{RefGeomEntryConfig}
    raw === nothing && return RefGeomEntryConfig[]
    raw isa AbstractVector || throw(ConfigError("Expected sequence for `ref_geom`."))
    allowed = Set([
        "name", "type", "origin", "coords", "direction", "normal", "points", "dependencies"
    ])
    entries = RefGeomEntryConfig[]
    seen = Set{String}()
    for (i, item) in enumerate(raw)
        ctx = "ref_geom[$i]"
        item isa AbstractDict || throw(ConfigError("Expected mapping for `$ctx`."))
        _reject_unknown_keys(item, allowed, ctx)
        name = _optional_string(item, "name", "")
        isempty(name) && throw(ConfigError("Missing `name` in `$ctx`."))
        name in seen && throw(ConfigError("Duplicate reference geometry name `$name`."))
        push!(seen, name)
        kind = Symbol(lowercase(_optional_string(item, "type", "")))
        kind in _VALID_REF_KINDS ||
            throw(ConfigError("Invalid `type` (`:$kind`) in `$ctx`."))

        ov = if haskey(item, "coords")
            _parse_float_vec(item["coords"], "$ctx.coords")
        elseif haskey(item, "origin")
            _parse_float_vec(item["origin"], "$ctx.origin")
        else
            [0.0, 0.0, 0.0]
        end
        vv = if haskey(item, "direction")
            _parse_float_vec(item["direction"], "$ctx.direction")
        elseif haskey(item, "normal")
            _parse_float_vec(item["normal"], "$ctx.normal")
        else
            [0.0, 0.0, 1.0]
        end
        (length(ov) == 3 && length(vv) == 3) ||
            throw(ConfigError("Vectors in `$ctx` must have length 3."))
        vec_sv = SVector{3, Float64}(vv[1], vv[2], vv[3])
        if kind in (:axis, :plane) && norm(vec_sv) == 0.0
            throw(ConfigError("`$ctx` requires a non-zero direction/normal vector."))
        end
        pts = haskey(item, "points") ?
              _parse_float_matrix(item["points"], 3, "$ctx.points") :
              zeros(Float64, 3, 0)
        if kind == :curve && size(pts, 2) < 2
            throw(ConfigError("Curve `$name` in `$ctx` requires at least 2 points."))
        end
        deps = haskey(item, "dependencies") ?
               _parse_string_vec(item["dependencies"], "$ctx.dependencies") : String[]
        push!(
            entries,
            RefGeomEntryConfig(
                name, kind, SVector{3, Float64}(ov[1], ov[2], ov[3]),
                kind in (:axis, :plane) ? vec_sv / norm(vec_sv) : vec_sv, pts, deps
            )
        )
    end
    return entries
end

function _parse_turbomachinery_config(raw)::TurbomachineryConfig
    allowed = Set([
        "tip_clearance", "tip_clearance_profile", "endwall_patches",
        "mixing_plane_uv", "mixing_plane_patches",
        "hub_tip_patches", "hub_tip_clearance",
        "shroud_tip_patches", "shroud_tip_clearance",
        "tip_clearances", "swirl_preconditioning"
    ])
    raw isa AbstractDict || throw(ConfigError("Expected mapping for `turbomachinery`."))
    _reject_unknown_keys(raw, allowed, "turbomachinery")
    tc = haskey(raw, "tip_clearance") && raw["tip_clearance"] !== nothing ?
         _parse_float(raw["tip_clearance"], "turbomachinery.tip_clearance") : nothing
    tc !== nothing && tc < 0.0 &&
        throw(ConfigError("`turbomachinery.tip_clearance` must be >= 0."))
    tc_prof = haskey(raw, "tip_clearance_profile") ?
              _parse_float_vec(
        raw["tip_clearance_profile"], "turbomachinery.tip_clearance_profile"
    ) : Float64[]
    any(x -> x < 0.0, tc_prof) &&
        throw(ConfigError("`turbomachinery.tip_clearance_profile` entries must be >= 0."))
    ew = haskey(raw, "endwall_patches") ?
         _parse_string_vec(raw["endwall_patches"], "turbomachinery.endwall_patches") :
         String[]
    mp_uv = haskey(raw, "mixing_plane_uv") ?
            _parse_float_matrix(raw["mixing_plane_uv"], 2, "turbomachinery.mixing_plane_uv") :
            zeros(Float64, 2, 0)
    if size(mp_uv, 2) > 0
        (size(mp_uv, 2) >= 2 && all(x -> 0.0 <= x <= 1.0, mp_uv)) || throw(
            ConfigError("`turbomachinery.mixing_plane_uv` requires >= 2 points inside [0, 1]^2.")
        )
    end
    mp_p = haskey(raw, "mixing_plane_patches") ?
           _parse_string_vec(
        raw["mixing_plane_patches"], "turbomachinery.mixing_plane_patches"
    ) : String[]
    ht_p = haskey(raw, "hub_tip_patches") ?
           _parse_string_vec(raw["hub_tip_patches"], "turbomachinery.hub_tip_patches") :
           String[]
    ht_c = haskey(raw, "hub_tip_clearance") && raw["hub_tip_clearance"] !== nothing ?
           _parse_float(raw["hub_tip_clearance"], "turbomachinery.hub_tip_clearance") :
           nothing
    ht_c !== nothing && ht_c < 0.0 &&
        throw(ConfigError("`turbomachinery.hub_tip_clearance` must be >= 0."))
    st_p = haskey(raw, "shroud_tip_patches") ?
           _parse_string_vec(
        raw["shroud_tip_patches"], "turbomachinery.shroud_tip_patches"
    ) : String[]
    st_c = haskey(raw, "shroud_tip_clearance") && raw["shroud_tip_clearance"] !== nothing ?
           _parse_float(
        raw["shroud_tip_clearance"], "turbomachinery.shroud_tip_clearance"
    ) : nothing
    st_c !== nothing && st_c < 0.0 &&
        throw(ConfigError("`turbomachinery.shroud_tip_clearance` must be >= 0."))
    tc_entries = TipClearanceConfig[]
    if haskey(raw, "tip_clearances") && raw["tip_clearances"] !== nothing
        raw_tcs = raw["tip_clearances"]
        raw_tcs isa AbstractVector ||
            throw(ConfigError("Expected sequence for `turbomachinery.tip_clearances`."))
        for (i, item) in enumerate(raw_tcs)
            item isa AbstractDict || throw(
                ConfigError("Expected mapping for `turbomachinery.tip_clearances[$i]`.")
            )
            _reject_unknown_keys(
                item, Set(["endwall", "clearance", "patches"]),
                "turbomachinery.tip_clearances[$i]"
            )
            ew_sym = Symbol(lowercase(_optional_string(item, "endwall", "shroud")))
            ew_sym in (:hub, :shroud) || throw(
                ConfigError(
                "`turbomachinery.tip_clearances[$i].endwall` must be `hub` or `shroud`."
            )
            )
            cl_val = _parse_float(
                get(item, "clearance", 0.0),
                "turbomachinery.tip_clearances[$i].clearance"
            )
            cl_val >= 0.0 || throw(
                ConfigError(
                "`turbomachinery.tip_clearances[$i].clearance` must be >= 0."
            )
            )
            p_list = haskey(item, "patches") && item["patches"] !== nothing ?
                     _parse_string_vec(
                item["patches"], "turbomachinery.tip_clearances[$i].patches"
            ) : String[]
            push!(tc_entries, TipClearanceConfig(ew_sym, cl_val, p_list))
        end
    end
    swirl_precond = if haskey(raw, "swirl_preconditioning") &&
                       raw["swirl_preconditioning"] !== nothing
        raw["swirl_preconditioning"] isa Bool || throw(
            ConfigError("Expected boolean for `turbomachinery.swirl_preconditioning`.")
        )
        raw["swirl_preconditioning"]::Bool
    else
        false
    end
    return TurbomachineryConfig(
        tc, tc_prof, ew, mp_uv, mp_p, ht_p, ht_c, st_p, st_c, tc_entries, swirl_precond
    )
end

function _parse_ffd_block(item::AbstractDict, ctx::AbstractString)
    _reject_unknown_keys(item, _VALID_FFD_BLOCK_KEYS, ctx)
    name = _optional_string(item, "name", "")
    isempty(name) && throw(ConfigError("Missing `name` in `$ctx`."))
    kind = Symbol(lowercase(_optional_string(item, "type", "box")))
    kind in (:box, :control_points, :meridional_2d) ||
        throw(ConfigError("Unsupported FFD block type `:$kind` in `$ctx`."))
    default_dim = kind == :meridional_2d ? 2 : 3
    dim = _optional_int(item, "dim", default_dim, "$ctx.dim")
    dim in (2, 3) || throw(ConfigError("`$ctx.dim` must be 2 or 3, got $dim."))
    if kind == :meridional_2d && dim != 2
        throw(ConfigError("Block `$name` of type `meridional_2d` requires `dim: 2`."))
    end

    n_cp = _parse_int_vec(get(item, "n_cp", Int[]), "$ctx.n_cp")
    length(n_cp) == dim || throw(ConfigError("`$ctx.n_cp` must have length $dim."))
    degs = haskey(item, "degrees") ? _parse_int_vec(item["degrees"], "$ctx.degrees") :
           [min(3, n - 1) for n in n_cp]
    length(degs) == dim || throw(ConfigError("`$ctx.degrees` must have length $dim."))
    for d in 1:dim
        degs[d] >= 1 || throw(ConfigError("`$ctx.degrees[$d]` must be >= 1."))
        n_cp[d] >= degs[d] + 1 || throw(
            ConfigError("`$ctx.n_cp[$d]` ($(n_cp[d])) must be >= degree + 1 ($(degs[d] + 1)).")
        )
    end

    bmin = haskey(item, "min") ? _parse_float_vec(item["min"], "$ctx.min") : zeros(dim)
    bmax = haskey(item, "max") ? _parse_float_vec(item["max"], "$ctx.max") : ones(dim)
    (length(bmin) == dim && length(bmax) == dim) ||
        throw(ConfigError("`$ctx.min` and `$ctx.max` must have length $dim."))
    if kind != :control_points
        all(bmax[d] > bmin[d] for d in 1:dim) ||
            throw(ConfigError("`$ctx.max` must exceed `$ctx.min` on all axes."))
    end

    clamped = Tuple{Int, Int}[]
    if haskey(item, "clamped_faces") && item["clamped_faces"] !== nothing
        raw_cf = item["clamped_faces"]
        (raw_cf isa AbstractVector && length(raw_cf) == dim) ||
            throw(ConfigError("`$ctx.clamped_faces` must be a list of $dim pairs."))
        for d in 1:dim
            pair = _parse_int_vec(raw_cf[d], "$ctx.clamped_faces[$d]")
            length(pair) == 2 && pair[1] >= 0 && pair[2] >= 0 ||
                throw(ConfigError("Invalid clamped pair in `$ctx.clamped_faces[$d]`."))
            n_cp[d] >= pair[1] + pair[2] + 1 || throw(
                ConfigError("Axis $d of `$name` has too few control points for clamping.")
            )
            push!(clamped, (pair[1], pair[2]))
        end
    else
        append!(clamped, [(0, 0) for _ in 1:dim])
    end

    parent_name = _optional_string(item, "parent", "")
    if dim == 2 && !isempty(parent_name)
        throw(
            ConfigError(
            "2D meridional FFD block `$name` must be a root block and cannot specify a `parent` (`$parent_name`)."
        )
        )
    end
    default_mode = isempty(parent_name) ? :root : :param_space
    mode = Symbol(lowercase(_optional_string(item, "nesting_mode", string(default_mode))))
    mode in _VALID_COUPLING_MODES ||
        throw(ConfigError("Invalid `nesting_mode`: `:$mode` in `$ctx`."))
    if isempty(parent_name) && mode == :param_space
        throw(
            ConfigError("Block `$name` with `nesting_mode: param_space` requires `parent`.")
        )
    end

    cp_arr = nothing
    if kind == :control_points
        raw_cp = get(item, "control_points", nothing)
        raw_cp === nothing && throw(
            ConfigError("Block `$name` of type `control_points` requires `control_points`.")
        )
        mat = _parse_float_matrix(raw_cp, dim, "$ctx.control_points")
        size(mat, 2) == prod(n_cp) || throw(
            ConfigError("Block `$name` expects $(prod(n_cp)) control points, got $(size(mat, 2)).")
        )
        cp_arr = reshape(mat, dim, n_cp...)
    end
    target_zones = haskey(item, "target_zones") && item["target_zones"] !== nothing ?
                   _parse_string_vec(item["target_zones"], "$ctx.target_zones") : String[]
    target_patches = haskey(item, "target_patches") && item["target_patches"] !== nothing ?
                     _parse_string_vec(item["target_patches"], "$ctx.target_patches") :
                     String[]
    container_only = if haskey(item, "container_only") && item["container_only"] !== nothing
        item["container_only"] isa Bool || throw(
            ConfigError("Expected boolean for `$ctx.container_only`.")
        )
        item["container_only"]::Bool
    else
        false
    end
    if container_only && dim != 3
        throw(
            ConfigError(
            "Block `$name`: `container_only: true` is only supported for 3D FFD blocks."
        )
        )
    end
    curve_type = Symbol(lowercase(_optional_string(item, "curve_type", "bspline")))
    curve_type in (:bspline, :bezier_hermite) || throw(
        ConfigError(
        "Invalid `curve_type` (`:$curve_type`) in `$ctx` (expected `bspline` or `bezier_hermite`)."
    )
    )
    if curve_type === :bezier_hermite
        dim == 2 || throw(
            ConfigError("Block `$name`: `curve_type: bezier_hermite` is only supported for 2D FFD blocks.")
        )
        (degs[1] == 3 && n_cp[1] >= 4 && (n_cp[1] - 1) % 3 == 0) || throw(
            ConfigError(
            "Block `$name`: `curve_type: bezier_hermite` requires `degrees[1] == 3`, `n_cp[1] >= 4`, and `(n_cp[1] - 1) % 3 == 0`."
        )
        )
        bicubic_v = degs[2] == 3 && n_cp[2] >= 4 && (n_cp[2] - 1) % 3 == 0
        legacy_v = 1 <= degs[2] < n_cp[2]
        (bicubic_v || legacy_v) || throw(
            ConfigError(
            "Block `$name`: `curve_type: bezier_hermite` has invalid axis-2 degree/control-point count."
        )
        )
    end
    blk = FFDBlockConfig(
        name, kind, dim, bmin, bmax, n_cp, degs, clamped, cp_arr,
        target_zones, target_patches, curve_type, container_only
    )
    cpl = NestedCouplingConfig(name, parent_name, mode)
    return blk, cpl
end

"""
    parse_ffd_config(raw_ffd, raw_turbo = nothing) -> Union{Nothing, FFDConfig}

Parse and validate optional `ffd` and `turbomachinery` YAML sections. Returns `nothing`
when both are absent.
"""
function parse_ffd_config(raw_ffd, raw_turbo = nothing)::Union{Nothing, FFDConfig}
    (raw_ffd === nothing && raw_turbo === nothing) && return nothing
    blocks = FFDBlockConfig[]
    couplings = NestedCouplingConfig[]
    if raw_ffd !== nothing
        raw_ffd isa AbstractDict || throw(ConfigError("Expected mapping for `ffd`."))
        _reject_unknown_keys(raw_ffd, Set(["blocks", "type"]), "ffd")
        blist = get(raw_ffd, "blocks", nothing)
        blist isa AbstractVector ||
            throw(ConfigError("Expected sequence for `ffd.blocks`."))
        seen = Set{String}()
        for (i, item) in enumerate(blist)
            item isa AbstractDict ||
                throw(ConfigError("Expected mapping for `ffd.blocks[$i]`."))
            blk, cpl = _parse_ffd_block(item, "ffd.blocks[$i]")
            blk.name in seen &&
                throw(ConfigError("Duplicate FFD block name `$(blk.name)`."))
            push!(seen, blk.name)
            push!(blocks, blk)
            push!(couplings, cpl)
        end
        for cpl in couplings
            if !isempty(cpl.parent_name)
                cpl.parent_name in seen || throw(
                    ConfigError("FFD block `$(cpl.block_name)` references unknown parent `$(cpl.parent_name)`.")
                )
                cpl.parent_name != cpl.block_name || throw(
                    ConfigError("FFD block `$(cpl.block_name)` cannot be its own parent.")
                )
            end
        end
    end
    turbo = raw_turbo === nothing ? nothing : _parse_turbomachinery_config(raw_turbo)
    return FFDConfig(blocks, couplings, turbo)
end
