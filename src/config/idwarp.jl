"""
    PostSmoothingConfig{T <: AbstractFloat}

Validated YAML configuration for optional Stage-2 boundary-layer-aware variational
post-smoothing (`E_core + E_BL + C² E_det`). Inlet/outlet and fixed wall patches remain
strictly fixed at Stage 1, while configured sliding surfaces move tangentially with
zero normal error on the deformed parametric geometry.
"""
struct PostSmoothingConfig{T <: AbstractFloat}
    enabled::Bool
    target_scaled_jacobian::T
    bl_weight::T
    untangle_weight::T
    grad_tol::T
    max_newton_iter::Int
    wall_patches::Vector{String}
end

function PostSmoothingConfig(;
        enabled::Bool = false,
        target_scaled_jacobian::Float64 = 0.10,
        bl_weight::Float64 = 1.0,
        untangle_weight::Float64 = 100.0,
        grad_tol::Float64 = 1.0e-8,
        max_newton_iter::Int = 50,
        wall_patches::Vector{String} = String[]
)
    return PostSmoothingConfig{Float64}(
        enabled, target_scaled_jacobian, bl_weight, untangle_weight, grad_tol,
        max_newton_iter, copy(wall_patches)
    )
end

@inline function _is_default_post_smoothing(ps::PostSmoothingConfig)::Bool
    return !ps.enabled &&
           ps.target_scaled_jacobian == 0.10 &&
           ps.bl_weight == 1.0 &&
           ps.untangle_weight == 100.0 &&
           ps.grad_tol == 1.0e-8 &&
           ps.max_newton_iter == 50 &&
           isempty(ps.wall_patches)
end

"""
    IDWarpConfig{T <: AbstractFloat}

Validated YAML configuration for volume IDWarp deformation and optional Stage-2
variational post-smoothing.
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
    post_smoothing::PostSmoothingConfig{T}
end

const _IDWARP_KEYS = Set{String}([
    "rotation_extractor", "a_exp", "b_exp", "alpha", "l_def_factor",
    "leaf_size", "error_tol", "pushup_mode", "n_chunks", "post_smoothing"
])
const _POST_SMOOTHING_KEYS = Set{String}([
    "enabled", "target_scaled_jacobian", "bl_weight", "untangle_weight",
    "grad_tol", "max_newton_iter", "wall_patches"
])

function _parse_post_smoothing_config(val)::PostSmoothingConfig{Float64}
    val isa AbstractDict ||
        throw(ConfigError("Expected a YAML mapping for `idwarp.post_smoothing`."))
    _reject_unknown_keys(val, _POST_SMOOTHING_KEYS, "`idwarp.post_smoothing`")

    enabled = _optional_bool(val, "enabled", false, "idwarp.post_smoothing.enabled")
    target_sj = _optional_float(
        val, "target_scaled_jacobian", 0.10, "idwarp.post_smoothing.target_scaled_jacobian"
    )
    bl_weight = _optional_float(val, "bl_weight", 1.0, "idwarp.post_smoothing.bl_weight")
    untangle_weight = _optional_float(
        val, "untangle_weight", 100.0, "idwarp.post_smoothing.untangle_weight"
    )
    grad_tol = _optional_float(val, "grad_tol", 1.0e-8, "idwarp.post_smoothing.grad_tol")
    max_newton_iter = _optional_int(
        val, "max_newton_iter", 50, "idwarp.post_smoothing.max_newton_iter"
    )
    wall_patches = haskey(val, "wall_patches") && val["wall_patches"] !== nothing ?
                   _parse_string_vec(
        val["wall_patches"], "idwarp.post_smoothing.wall_patches"
    ) : String[]

    0.0 < target_sj < 1.0 || throw(
        ConfigError(
        "`idwarp.post_smoothing.target_scaled_jacobian` must satisfy 0 < value < 1, got $target_sj."
    )
    )
    bl_weight >= 0.0 || throw(
        ConfigError(
        "`idwarp.post_smoothing.bl_weight` must be >= 0, got $bl_weight."
    )
    )
    untangle_weight >= 0.0 || throw(
        ConfigError(
        "`idwarp.post_smoothing.untangle_weight` must be >= 0, got $untangle_weight."
    )
    )
    grad_tol > 0.0 || throw(
        ConfigError("`idwarp.post_smoothing.grad_tol` must be > 0, got $grad_tol.")
    )
    max_newton_iter >= 1 || throw(
        ConfigError(
        "`idwarp.post_smoothing.max_newton_iter` must be >= 1, got $max_newton_iter."
    )
    )
    return PostSmoothingConfig{Float64}(
        enabled, target_sj, bl_weight, untangle_weight, grad_tol, max_newton_iter,
        wall_patches
    )
end

"""
    parse_idwarp_config(raw_dict::AbstractDict) -> Union{Nothing, IDWarpConfig{Float64}}

Parse and validate the optional `idwarp:` YAML section. Returns `nothing` when absent.
Throws `ConfigError` on unknown keys or invalid values.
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

    ps_raw = get(sec, "post_smoothing", nothing)
    ps = ps_raw === nothing ? PostSmoothingConfig() : _parse_post_smoothing_config(ps_raw)

    return IDWarpConfig{Float64}(
        Symbol(ext_s), a_exp, b_exp, alpha, l_def_factor, leaf_size, error_tol,
        Symbol(push_s), n_chunks, ps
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
    build_post_smoothing_options(cfg::Union{Nothing, IDWarpConfig}) -> PostSmoothingOptions{Float64}

Convert a validated [`IDWarpConfig`](@ref) into runtime [`PostSmoothingOptions`](@ref).
"""
function build_post_smoothing_options(
        cfg::Union{Nothing, IDWarpConfig}
)::PostSmoothingOptions{Float64}
    cfg === nothing && return PostSmoothingOptions()
    ps = cfg.post_smoothing
    return PostSmoothingOptions{Float64}(
        ps.enabled, ps.target_scaled_jacobian, ps.bl_weight,
        ps.untangle_weight, ps.grad_tol, ps.max_newton_iter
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
