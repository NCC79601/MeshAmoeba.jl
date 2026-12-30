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
    FFDBlockBind(kind::Symbol, targets::Vector{String}, free_exterior::Vector{String} = String[])

Explicit non-empty target binding for an FFD block (`:zones` for 2D meridional blocks,
`:patches` for active 3D blocks, or `:container` for container-only 3D parent blocks).
For `:patches` bindings, `free_exterior` is an optional subset of `targets` whose
vertices outside this block remain free to follow volume deformation.
"""
struct FFDBlockBind
    kind::Symbol
    targets::Vector{String}
    free_exterior::Vector{String}
end

function FFDBlockBind(kind::Symbol, targets::Vector{String})
    return FFDBlockBind(kind, targets, String[])
end

function Base.:(==)(a::FFDBlockBind, b::FFDBlockBind)
    return a.kind === b.kind && a.targets == b.targets &&
           a.free_exterior == b.free_exterior
end

function Base.hash(a::FFDBlockBind, h::UInt)
    return hash(a.free_exterior, hash(a.targets, hash(a.kind, hash(:FFDBlockBind, h))))
end

"""
    FFDBlockConfig

Immutable configuration for a single 2D or 3D B-spline FFD control block (`:box`,
`:control_points`, or `:meridional_2d`) with explicit [`FFDBlockBind`](@ref).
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
    bind::FFDBlockBind
end

function Base.:(==)(a::FFDBlockConfig, b::FFDBlockConfig)
    return a.name == b.name && a.kind === b.kind && a.dim == b.dim &&
           a.bmin == b.bmin && a.bmax == b.bmax && a.n_cp == b.n_cp &&
           a.degrees == b.degrees && a.clamped_faces == b.clamped_faces &&
           a.control_points == b.control_points && a.bind == b.bind
end

function Base.hash(a::FFDBlockConfig, h::UInt)
    return hash(
        a.bind,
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
                                    hash(a.kind, hash(a.name, hash(:FFDBlockConfig, h)))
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
`:param_space`, `:physical_additive`, or `:rigid_translate`. Supports both
same-dimension hierarchies and cross-dimension 2D meridional (`dim = 2`) to 3D (`dim = 3`)
parent couplings (for `:param_space` and `:physical_additive`).
"""
struct NestedCouplingConfig
    block_name::String
    parent_name::String
    mode::Symbol
end

"""
    FFDConfig

Top-level optional FFD parameterization configuration.
"""
struct FFDConfig
    blocks::Vector{FFDBlockConfig}
    couplings::Vector{NestedCouplingConfig}
end

const _VALID_REF_KINDS = Set([:point, :axis, :plane, :curve])
const _VALID_FFD_BLOCK_KEYS = Set([
    "name", "type", "dim", "min", "max", "n_cp", "degrees", "clamped_faces",
    "control_points", "parent", "nesting_mode", "bind"
])
const _VALID_BIND_KEYS = Set(["zones", "patches", "container", "free_exterior"])
const _VALID_COUPLING_MODES = Set([
    :root, :param_space, :physical_additive, :rigid_translate
])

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

function _parse_ffd_bind(raw, dim::Int, name::String, ctx::AbstractString)::FFDBlockBind
    raw isa AbstractDict || throw(
        ConfigError("Expected mapping for `$ctx.bind` on FFD block `$name`.")
    )
    _reject_unknown_keys(raw, _VALID_BIND_KEYS, "$ctx.bind")
    primary_keys = String[k for k in ("zones", "patches", "container") if haskey(raw, k)]
    length(primary_keys) == 1 || throw(
        ConfigError(
        "`$ctx.bind` on FFD block `$name` must specify exactly one of `zones`, `patches`, or `container`."
    )
    )
    has_fe = haskey(raw, "free_exterior") && raw["free_exterior"] !== nothing
    if has_fe && !haskey(raw, "patches")
        throw(
            ConfigError(
            "Block `$name`: `bind.free_exterior` is only valid with `bind.patches`."
        )
        )
    end
    if haskey(raw, "zones")
        dim == 2 || throw(
            ConfigError("Block `$name`: `bind.zones` is only valid for 2D meridional FFD blocks.")
        )
        zs = _parse_string_vec(raw["zones"], "$ctx.bind.zones")
        isempty(zs) && throw(
            ConfigError("Block `$name`: `bind.zones` must not be empty.")
        )
        all(s -> !isempty(strip(s)), zs) || throw(
            ConfigError("Block `$name`: `bind.zones` contains an empty entry.")
        )
        length(unique(zs)) == length(zs) || throw(
            ConfigError("Block `$name`: `bind.zones` contains duplicate entries.")
        )
        return FFDBlockBind(:zones, zs)
    elseif haskey(raw, "patches")
        dim == 3 || throw(
            ConfigError("Block `$name`: `bind.patches` is only valid for 3D FFD blocks.")
        )
        ps = _parse_string_vec(raw["patches"], "$ctx.bind.patches")
        isempty(ps) && throw(
            ConfigError("Block `$name`: `bind.patches` must not be empty.")
        )
        all(s -> !isempty(strip(s)), ps) || throw(
            ConfigError("Block `$name`: `bind.patches` contains an empty entry.")
        )
        length(unique(ps)) == length(ps) || throw(
            ConfigError("Block `$name`: `bind.patches` contains duplicate entries.")
        )
        fe = String[]
        if has_fe
            fe = _parse_string_vec(raw["free_exterior"], "$ctx.bind.free_exterior")
            all(s -> !isempty(strip(s)), fe) || throw(
                ConfigError("Block `$name`: `bind.free_exterior` contains an empty entry.")
            )
            length(unique(fe)) == length(fe) || throw(
                ConfigError("Block `$name`: `bind.free_exterior` contains duplicate entries.")
            )
            p_set = Set{String}(ps)
            for s in fe
                s in p_set || throw(
                    ConfigError(
                    "Block `$name`: `bind.free_exterior` entry `$s` must also appear in `bind.patches`."
                )
                )
            end
        end
        return FFDBlockBind(:patches, ps, fe)
    else
        dim == 3 || throw(
            ConfigError("Block `$name`: `bind.container` is only valid for 3D FFD blocks.")
        )
        val = raw["container"]
        (val isa Bool && val) || throw(
            ConfigError("Block `$name`: `bind.container` must be boolean `true`.")
        )
        return FFDBlockBind(:container, String[])
    end
end

function _parse_ffd_block(item::AbstractDict, ctx::AbstractString)
    for leg in ("target_zones", "target_patches", "container_only")
        if haskey(item, leg)
            throw(
                ConfigError(
                "Legacy key `$leg` in `$ctx` is no longer supported; use explicit `bind: { zones: [...] }`, `bind: { patches: [...] }`, or `bind: { container: true }`."
            )
            )
        end
    end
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
    if isempty(parent_name) && mode in (:param_space, :rigid_translate)
        throw(
            ConfigError("Block `$name` with `nesting_mode: $mode` requires `parent`.")
        )
    end
    if mode == :rigid_translate && any(p -> p[1] != 0 || p[2] != 0, clamped)
        throw(
            ConfigError(
            "Block `$name` with `nesting_mode: rigid_translate` cannot specify non-zero `clamped_faces`; use `bind.free_exterior` for transition patches."
        )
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
    bind = _parse_ffd_bind(_require_key(item, "bind", ctx), dim, name, ctx)
    blk = FFDBlockConfig(name, kind, dim, bmin, bmax, n_cp, degs, clamped, cp_arr, bind)
    cpl = NestedCouplingConfig(name, parent_name, mode)
    return blk, cpl
end

"""
    parse_ffd_config(raw_ffd) -> Union{Nothing, FFDConfig}

Parse and validate the optional `ffd` YAML section. Returns `nothing` when absent.
"""
function parse_ffd_config(raw_ffd)::Union{Nothing, FFDConfig}
    raw_ffd === nothing && return nothing
    raw_ffd isa AbstractDict || throw(ConfigError("Expected mapping for `ffd`."))
    _reject_unknown_keys(raw_ffd, Set(["blocks", "type"]), "ffd")
    blist = get(raw_ffd, "blocks", nothing)
    blist isa AbstractVector ||
        throw(ConfigError("Expected sequence for `ffd.blocks`."))
    blocks = FFDBlockConfig[]
    couplings = NestedCouplingConfig[]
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
    return FFDConfig(blocks, couplings)
end
