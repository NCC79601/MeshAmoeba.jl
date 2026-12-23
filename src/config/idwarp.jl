"""
    EndwallFollowConfig{T <: AbstractFloat}

Validated YAML configuration for pure-algebraic 2D endwall surface deformation.
"""
struct EndwallFollowConfig{T <: AbstractFloat}
    mode::Symbol
    metric::Symbol
    local_rotation_2d::Bool
    alpha_2d::T
    freeze_u_on_patches::Vector{String}
    freeze_theta_on_patches::Vector{String}
end

"""
    IDWarpConfig{T <: AbstractFloat}

Validated YAML configuration for volume IDWarp deformation and optional 2D endwall
surface following.
"""
struct IDWarpConfig{T <: AbstractFloat}
    rotation_extractor::Symbol
    a_exp::T
    b_exp::T
    alpha::T
    l_def_factor::T
    leaf_size::Int
    error_tol::T
    pushup_mode::Symbol
    n_chunks::Int
    endwall_follow::Union{Nothing, EndwallFollowConfig{T}}
end

const _IDWARP_KEYS = Set{String}([
    "rotation_extractor", "a_exp", "b_exp", "alpha", "l_def_factor",
    "leaf_size", "error_tol", "pushup_mode", "n_chunks", "endwall_follow"
])
const _ENDWALL_FOLLOW_KEYS = Set{String}([
    "mode", "metric", "local_rotation_2d", "alpha_2d",
    "freeze_u_on_patches", "freeze_theta_on_patches"
])

function _parse_endwall_follow_config(val)::EndwallFollowConfig{Float64}
    val isa AbstractDict ||
        throw(ConfigError("Expected a YAML mapping for `idwarp.endwall_follow`."))
    _reject_unknown_keys(val, _ENDWALL_FOLLOW_KEYS, "`idwarp.endwall_follow`")

    mode_s = lowercase(_optional_string(val, "mode", "idw_2d"))
    mode_s in ("idw_2d", "none") ||
        throw(ConfigError("Invalid `idwarp.endwall_follow.mode`: \"$mode_s\" (expected idw_2d or none)."))
    metric_s = lowercase(_optional_string(val, "metric", "auto"))
    metric_s in ("auto", "conformal", "arc_length") ||
        throw(ConfigError("Invalid `idwarp.endwall_follow.metric`: \"$metric_s\" (expected auto, conformal, or arc_length)."))
    local_rot = _optional_bool(val, "local_rotation_2d", true, "idwarp.endwall_follow.local_rotation_2d")
    alpha_2d = _optional_float(val, "alpha_2d", 0.20, "idwarp.endwall_follow.alpha_2d")
    alpha_2d > 0.0 ||
        throw(ConfigError("`idwarp.endwall_follow.alpha_2d` must be > 0, got $alpha_2d."))
    fu_raw = get(val, "freeze_u_on_patches", nothing)
    fu = fu_raw === nothing ? String[] :
         _parse_string_vec(fu_raw, "idwarp.endwall_follow.freeze_u_on_patches")
    ft_raw = get(val, "freeze_theta_on_patches", nothing)
    ft = ft_raw === nothing ? String[] :
         _parse_string_vec(ft_raw, "idwarp.endwall_follow.freeze_theta_on_patches")
    return EndwallFollowConfig{Float64}(
        Symbol(mode_s), Symbol(metric_s), local_rot, alpha_2d, fu, ft
    )
end

"""
    parse_idwarp_config(raw_dict::AbstractDict) -> Union{Nothing, IDWarpConfig{Float64}}

Parse and validate the optional `idwarp:` YAML section. Returns `nothing` when absent
for full backward compatibility. Throws `ConfigError` on unknown keys or invalid values.
"""
function parse_idwarp_config(raw_dict::AbstractDict)::Union{Nothing, IDWarpConfig{Float64}}
    sec = get(raw_dict, "idwarp", nothing)
    sec === nothing && return nothing
    sec isa AbstractDict || throw(ConfigError("Expected a YAML mapping for `idwarp`."))
    _reject_unknown_keys(sec, _IDWARP_KEYS, "`idwarp`")

    ext_s = lowercase(_optional_string(sec, "rotation_extractor", "procrustes"))
    ext_s in ("procrustes", "rodrigues") ||
        throw(ConfigError("Invalid `idwarp.rotation_extractor`: \"$ext_s\" (expected procrustes or rodrigues)."))
    push_s = lowercase(_optional_string(sec, "pushup_mode", "area_weighted"))
    push_s in ("area_weighted", "unweighted") ||
        throw(ConfigError("Invalid `idwarp.pushup_mode`: \"$push_s\" (expected area_weighted or unweighted)."))

    a_exp = _optional_float(sec, "a_exp", 3.0, "idwarp.a_exp")
    b_exp = _optional_float(sec, "b_exp", 5.0, "idwarp.b_exp")
    alpha = _optional_float(sec, "alpha", 0.25, "idwarp.alpha")
    l_def_factor = _optional_float(sec, "l_def_factor", 1.0, "idwarp.l_def_factor")
    leaf_size = _optional_int(sec, "leaf_size", 16, "idwarp.leaf_size")
    error_tol = _optional_float(sec, "error_tol", 5.0e-2, "idwarp.error_tol")
    a_exp > 0.0 || throw(ConfigError("`idwarp.a_exp` must be > 0, got $a_exp."))
    b_exp >= a_exp ||
        throw(ConfigError("`idwarp.b_exp` ($b_exp) must be >= `idwarp.a_exp` ($a_exp)."))
    0.0 < alpha <= 1.0 ||
        throw(ConfigError("`idwarp.alpha` must satisfy 0 < alpha <= 1, got $alpha."))
    l_def_factor > 0.0 ||
        throw(ConfigError("`idwarp.l_def_factor` must be > 0, got $l_def_factor."))
    leaf_size >= 1 || throw(ConfigError("`idwarp.leaf_size` must be >= 1, got $leaf_size."))
    error_tol >= 0.0 ||
        throw(ConfigError("`idwarp.error_tol` must be >= 0, got $error_tol."))

    nc_raw = get(sec, "n_chunks", nothing)
    n_chunks = if nc_raw === nothing
        0
    elseif nc_raw isa AbstractString && lowercase(strip(nc_raw)) == "auto"
        0
    else
        v = _parse_int(nc_raw, "idwarp.n_chunks")
        v >= 0 || throw(ConfigError("`idwarp.n_chunks` must be >= 0 or \"auto\", got $v."))
        v
    end

    ew_raw = get(sec, "endwall_follow", nothing)
    ew = ew_raw === nothing ? nothing : _parse_endwall_follow_config(ew_raw)

    return IDWarpConfig{Float64}(
        Symbol(ext_s), a_exp, b_exp, alpha, l_def_factor, leaf_size, error_tol,
        Symbol(push_s), n_chunks, ew
    )
end

"""
    build_idwarp_options(cfg::IDWarpConfig) -> IDWarpOptions{Float64}

Convert a validated [`IDWarpConfig`](@ref) into runtime [`IDWarpOptions`](@ref).
"""
function build_idwarp_options(cfg::IDWarpConfig)::IDWarpOptions{Float64}
    return IDWarpOptions{Float64}(
        cfg.a_exp, cfg.b_exp, cfg.alpha, cfg.l_def_factor,
        cfg.leaf_size, cfg.error_tol, cfg.pushup_mode,
        cfg.rotation_extractor, cfg.n_chunks
    )
end

"""
    build_rotation_extractor(cfg::IDWarpConfig) -> AbstractRotationExtractor

Instantiate the runtime rotation extractor selected by `cfg.rotation_extractor`.
"""
function build_rotation_extractor(cfg::IDWarpConfig)::AbstractRotationExtractor
    cfg.rotation_extractor === :procrustes && return ProcrustesRotationExtractor()
    return RodriguesRotationExtractor()
end
