"""
    ConfigError(msg::String)

Exception thrown when configuration loading, type resolution, or validation fails.
"""
struct ConfigError <: Exception
    msg::String
end

Base.showerror(io::IO, e::ConfigError) = print(io, "ConfigError: ", e.msg)

"""
    config_name(::Type{T}) -> String

Return the YAML identifier string associated with concrete component type `T`.
Every extensible subtype participating in YAML auto-discovery must implement this method.
"""
function config_name end

"""
    from_config(::Type{T}, dict::AbstractDict; kwargs...) -> T

Construct an instance of concrete component type `T` from a parsed YAML mapping `dict`.
"""
function from_config end

"""
    validate_component(component, context::AbstractString = "")

Validate a concrete configuration component, throwing `ConfigError` on invalid values.
Components without extra constraints inherit the no-op fallback.
"""
validate_component(::Any, ::AbstractString = "") = nothing

"""
    available_types(::Type{A}) -> Vector{Type}

Recursively discover all non-abstract subtypes of `A` that implement `config_name`.
"""
function available_types(::Type{A}) where {A}
    discovered = Type[]
    stack = Any[A]
    while !isempty(stack)
        curr = pop!(stack)
        for sub in subtypes(curr)
            if isabstracttype(sub)
                push!(stack, sub)
            elseif hasmethod(config_name, Tuple{Type{sub}})
                push!(discovered, sub)
            end
        end
    end
    return discovered
end

"""
    available_names(::Type{A}) -> Vector{String}

Return a sorted list of all valid YAML configuration names registered under abstract type `A`.
"""
function available_names(::Type{A}) where {A}
    names = String[config_name(T) for T in available_types(A)]
    sort!(names)
    return names
end

function _resolve_type(::Type{A}, name::AbstractString; field::AbstractString = "") where {A}
    matches = Type[T for T in available_types(A) if config_name(T) == name]
    if isempty(matches)
        supported = available_names(A)
        ctx = isempty(field) ? string(A) : "`$field` ($A)"
        supported_str = isempty(supported) ? "<none registered>" : join(supported, ", ")
        throw(
            ConfigError(
            "Unknown value \"$name\" for $ctx. Supported options: [$supported_str]."
        )
        )
    elseif length(matches) > 1
        throw(
            ConfigError(
            "Ambiguous configuration name \"$name\" for $A: matched $(matches)."
        )
        )
    end
    return first(matches)
end

function _parse_component(
        ::Type{A},
        name::AbstractString,
        dict;
        field::AbstractString = "",
        kwargs...
) where {A}
    T = _resolve_type(A, name; field = field)
    mapping = dict === nothing ? Dict{String, Any}() : dict
    if !(mapping isa AbstractDict)
        throw(ConfigError("Expected a YAML mapping for `$field`, got $(typeof(mapping))."))
    end
    return from_config(T, mapping; kwargs...)
end

function _require_key(dict::AbstractDict, key::AbstractString, context::AbstractString)
    if !haskey(dict, key) || dict[key] === nothing
        throw(ConfigError("Missing required key `$key` in $context."))
    end
    return dict[key]
end

function _parse_float(val, field::AbstractString)::Float64
    if val isa Real && !(val isa Bool)
        f = Float64(val)
        isfinite(f) ||
            throw(ConfigError("Expected a finite number for `$field`, got $(repr(val))."))
        return f
    end
    if val isa AbstractString
        parsed = tryparse(Float64, strip(val))
        if parsed !== nothing && isfinite(parsed)
            return parsed
        end
    end
    throw(ConfigError("Expected a floating-point number for `$field`, got $(repr(val))."))
end

function _parse_int(val, field::AbstractString)::Int
    if val isa Integer && !(val isa Bool)
        return Int(val)
    end
    if val isa AbstractString
        parsed = tryparse(Int, strip(val))
        parsed !== nothing && return parsed
    end
    throw(ConfigError("Expected an integer for `$field`, got $(repr(val))."))
end

function _parse_bool(val, field::AbstractString)::Bool
    val isa Bool && return val
    if val isa AbstractString
        low = lowercase(strip(val))
        low == "true" && return true
        low == "false" && return false
    end
    throw(ConfigError("Expected a boolean for `$field`, got $(repr(val))."))
end

function _optional_float(
        dict::AbstractDict,
        key::AbstractString,
        default::Float64,
        field::AbstractString
)::Float64
    val = get(dict, key, nothing)
    return val === nothing ? default : _parse_float(val, field)
end

function _optional_int(
        dict::AbstractDict,
        key::AbstractString,
        default::Int,
        field::AbstractString
)::Int
    val = get(dict, key, nothing)
    return val === nothing ? default : _parse_int(val, field)
end

function _optional_bool(
        dict::AbstractDict,
        key::AbstractString,
        default::Bool,
        field::AbstractString
)::Bool
    val = get(dict, key, nothing)
    return val === nothing ? default : _parse_bool(val, field)
end

function _optional_string(
        dict::AbstractDict,
        key::AbstractString,
        default::AbstractString
)::String
    val = get(dict, key, nothing)
    return val === nothing ? String(default) : String(strip(String(val)))
end

function _parse_vec3(val, field::AbstractString)::SVector{3, Float64}
    if !(val isa AbstractVector) || length(val) != 3
        throw(ConfigError("Expected a 3-element vector for `$field`, got $(repr(val))."))
    end
    return SVector{3, Float64}(
        _parse_float(val[1], "$field[1]"),
        _parse_float(val[2], "$field[2]"),
        _parse_float(val[3], "$field[3]")
    )
end

function _parse_string_vec(val, field::AbstractString)::Vector{String}
    val isa AbstractString && return String[String(strip(val))]
    if val isa AbstractVector
        return String[String(strip(String(item))) for item in val]
    end
    throw(
        ConfigError("Expected a string or list of strings for `$field`, got $(repr(val)).")
    )
end

const _UNIT_FACTORS = Dict{String, Float64}(
    "m" => 1.0,
    "meter" => 1.0,
    "meters" => 1.0,
    "cm" => 1.0e-2,
    "mm" => 1.0e-3,
    "in" => 0.0254,
    "inch" => 0.0254,
    "inches" => 0.0254
)

function _unit_to_meters(unit::AbstractString)::Float64
    key = lowercase(strip(unit))
    if !haskey(_UNIT_FACTORS, key)
        supported = sort!(collect(keys(_UNIT_FACTORS)))
        throw(
            ConfigError(
            "Unknown length unit \"$unit\". Supported units: [$(join(supported, ", "))]."
        )
        )
    end
    return _UNIT_FACTORS[key]
end
