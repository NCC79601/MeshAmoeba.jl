"""
    scale_constraint_value(val::T, ref_val::T, relative::Bool) -> T

Return `val / ref_val` when `relative == true`, otherwise `val`.
"""
@inline function scale_constraint_value(
        val::T, ref_val::T, relative::Bool
)::T where {T <: AbstractFloat}
    return relative ? (val / ref_val) : val
end

@inline function _validate_ks_args(
        vals::AbstractVector{T}, lo::Int, hi::Int, rho::T, fname::AbstractString
) where {T <: AbstractFloat}
    (firstindex(vals) <= lo <= hi <= lastindex(vals)) || throw(
        ArgumentError(
        "`$fname` requires valid non-empty range ($lo:$hi) within $(firstindex(vals)):$(lastindex(vals))."
    )
    )
    rho > zero(T) || throw(ArgumentError("`$fname` requires `rho > 0`, got $rho."))
    return nothing
end

"""
    ks_max(vals::AbstractVector{T}, lo::Int, hi::Int, rho::T) -> T
    ks_max(vals::AbstractVector{T}, rho::T) -> T

Overflow-safe, shift-stabilized Kreisselmeier–Steinhauser smooth maximum over
`vals[lo:hi]` with aggregation parameter `rho > 0`.

Uses the exact mathematical identity `m + log(sum(exp(rho * (v - m)))) / rho` where
`m = max(vals[lo:hi])`. Equipped with exact closed-form softmax `EnzymeRules` so
derivatives at tied maxima and extreme magnitudes remain finite and exact.
"""
function ks_max(
        vals::AbstractVector{T},
        lo::Int,
        hi::Int,
        rho::T
)::T where {T <: AbstractFloat}
    _validate_ks_args(vals, lo, hi, rho, "ks_max")
    @inbounds begin
        m = vals[lo]
        for i in (lo + 1):hi
            v = vals[i]
            v > m && (m = v)
        end
        s = zero(T)
        for i in lo:hi
            s += exp(rho * (vals[i] - m))
        end
        return m + log(s) / rho
    end
end

@inline function ks_max(vals::AbstractVector{T}, rho::T)::T where {T <: AbstractFloat}
    return ks_max(vals, firstindex(vals), lastindex(vals), rho)
end

function _ks_max_primal_and_shift(
        vals::AbstractVector{T}, lo::Int, hi::Int, rho::T
)::Tuple{T, T, T} where {T <: AbstractFloat}
    _validate_ks_args(vals, lo, hi, rho, "ks_max")
    @inbounds begin
        m = vals[lo]
        for i in (lo + 1):hi
            v = vals[i]
            v > m && (m = v)
        end
        s = zero(T)
        for i in lo:hi
            s += exp(rho * (vals[i] - m))
        end
        return m + log(s) / rho, m, s
    end
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(ks_max)},
        ::Type{RT},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {RT, T <: AbstractFloat}
    p, m, s = _ks_max_primal_and_shift(vals.val, lo.val, hi.val, rho.val)
    if vals isa Const
        if RT <: Enzyme.Duplicated
            return Enzyme.Duplicated(
                EnzymeRules.needs_primal(config) ? p : zero(T), zero(T)
            )
        elseif RT <: Enzyme.DuplicatedNoNeed
            return zero(T)
        else
            return p
        end
    end
    d_acc = zero(T)
    @inbounds for i in lo.val:hi.val
        d_acc += exp(rho.val * (vals.val[i] - m)) * vals.dval[i]
    end
    dp = d_acc / s
    if RT <: Enzyme.Duplicated
        return Enzyme.Duplicated(EnzymeRules.needs_primal(config) ? p : zero(T), dp)
    elseif RT <: Enzyme.DuplicatedNoNeed
        return dp
    else
        return p
    end
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(ks_max)},
        ::Type{RT},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {RT, T <: AbstractFloat}
    p, m, s = _ks_max_primal_and_shift(vals.val, lo.val, hi.val, rho.val)
    # Save normalized softmax weights so reverse stays exact even if caller mutates `vals`.
    weights = if !(vals isa Const)
        inv_s = one(T) / s
        n = hi.val - lo.val + 1
        w = Vector{T}(undef, n)
        @inbounds for k in 1:n
            w[k] = exp(rho.val * (vals.val[lo.val + k - 1] - m)) * inv_s
        end
        w
    else
        T[]
    end
    primal = EnzymeRules.needs_primal(config) ? p : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, weights)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(ks_max)},
        dret::Active{T},
        weights::Vector{T},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {T <: AbstractFloat}
    if !(vals isa Const)
        dv = dret.val
        @inbounds for i in lo.val:hi.val
            vals.dval[i] += dv * weights[i - lo.val + 1]
        end
    end
    return (nothing, nothing, nothing, nothing)
end

"""
    ks_min(vals::AbstractVector{T}, lo::Int, hi::Int, rho::T) -> T
    ks_min(vals::AbstractVector{T}, rho::T) -> T

Overflow-safe, shift-stabilized smooth minimum over `vals[lo:hi]` with aggregation
parameter `rho > 0`.
"""
function ks_min(
        vals::AbstractVector{T},
        lo::Int,
        hi::Int,
        rho::T
)::T where {T <: AbstractFloat}
    _validate_ks_args(vals, lo, hi, rho, "ks_min")
    @inbounds begin
        m = vals[lo]
        for i in (lo + 1):hi
            v = vals[i]
            v < m && (m = v)
        end
        s = zero(T)
        for i in lo:hi
            s += exp(-rho * (vals[i] - m))
        end
        return m - log(s) / rho
    end
end

@inline function ks_min(vals::AbstractVector{T}, rho::T)::T where {T <: AbstractFloat}
    return ks_min(vals, firstindex(vals), lastindex(vals), rho)
end

function _ks_min_primal_and_shift(
        vals::AbstractVector{T}, lo::Int, hi::Int, rho::T
)::Tuple{T, T, T} where {T <: AbstractFloat}
    _validate_ks_args(vals, lo, hi, rho, "ks_min")
    @inbounds begin
        m = vals[lo]
        for i in (lo + 1):hi
            v = vals[i]
            v < m && (m = v)
        end
        s = zero(T)
        for i in lo:hi
            s += exp(-rho * (vals[i] - m))
        end
        return m - log(s) / rho, m, s
    end
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(ks_min)},
        ::Type{RT},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {RT, T <: AbstractFloat}
    p, m, s = _ks_min_primal_and_shift(vals.val, lo.val, hi.val, rho.val)
    if vals isa Const
        if RT <: Enzyme.Duplicated
            return Enzyme.Duplicated(
                EnzymeRules.needs_primal(config) ? p : zero(T), zero(T)
            )
        elseif RT <: Enzyme.DuplicatedNoNeed
            return zero(T)
        else
            return p
        end
    end
    d_acc = zero(T)
    @inbounds for i in lo.val:hi.val
        d_acc += exp(-rho.val * (vals.val[i] - m)) * vals.dval[i]
    end
    dp = d_acc / s
    if RT <: Enzyme.Duplicated
        return Enzyme.Duplicated(EnzymeRules.needs_primal(config) ? p : zero(T), dp)
    elseif RT <: Enzyme.DuplicatedNoNeed
        return dp
    else
        return p
    end
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(ks_min)},
        ::Type{RT},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {RT, T <: AbstractFloat}
    p, m, s = _ks_min_primal_and_shift(vals.val, lo.val, hi.val, rho.val)
    # Save normalized softmax weights so reverse stays exact even if caller mutates `vals`.
    weights = if !(vals isa Const)
        inv_s = one(T) / s
        n = hi.val - lo.val + 1
        w = Vector{T}(undef, n)
        @inbounds for k in 1:n
            w[k] = exp(-rho.val * (vals.val[lo.val + k - 1] - m)) * inv_s
        end
        w
    else
        T[]
    end
    primal = EnzymeRules.needs_primal(config) ? p : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, weights)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(ks_min)},
        dret::Active{T},
        weights::Vector{T},
        vals::Annotation{<:AbstractVector{T}},
        lo::Const{Int},
        hi::Const{Int},
        rho::Const{T}
) where {T <: AbstractFloat}
    if !(vals isa Const)
        dv = dret.val
        @inbounds for i in lo.val:hi.val
            vals.dval[i] += dv * weights[i - lo.val + 1]
        end
    end
    return (nothing, nothing, nothing, nothing)
end
