"""
    BSplineFFD{Dim, T<:AbstractFloat}

Tensor-product B-spline free-form deformation (FFD) control volume in `Dim` dimensions
(`Dim in {2, 3}`).

`control_points` has shape `(Dim, n_1, ..., n_Dim)` and `clamped_faces[d] = (cmin, cmax)`
records the number of fixed control-point layers on the lower and upper parametric faces
along axis `d`.
"""
struct BSplineFFD{Dim, T <: AbstractFloat}
    name::String
    degrees::NTuple{Dim, Int}
    knots::NTuple{Dim, Vector{T}}
    control_points::Array{T}
    clamped_faces::NTuple{Dim, Tuple{Int, Int}}

    function BSplineFFD{Dim, T}(
            name::AbstractString,
            degrees::NTuple{Dim, Int},
            knots::NTuple{Dim, Vector{T}},
            control_points::Array{T},
            clamped_faces::NTuple{Dim, Tuple{Int, Int}}
    ) where {Dim, T <: AbstractFloat}
        (Dim == 2 || Dim == 3) ||
            throw(ArgumentError("`BSplineFFD` supports Dim in (2, 3), got $Dim."))
        isempty(strip(name)) && throw(ArgumentError("FFD block name must not be empty."))
        ndims(control_points) == Dim + 1 || throw(
            ArgumentError("`control_points` must have $(Dim + 1) dimensions.")
        )
        size(control_points, 1) == Dim || throw(
            ArgumentError("First dimension of `control_points` must equal Dim ($Dim).")
        )
        for d in 1:Dim
            n_d = size(control_points, d + 1)
            deg_d = degrees[d]
            cmin, cmax = clamped_faces[d]
            deg_d >= 1 || throw(ArgumentError("Degree on axis $d must be >= 1."))
            n_d > deg_d ||
                throw(ArgumentError("Control points ($n_d) must exceed degree ($deg_d) on axis $d."))
            length(knots[d]) == n_d + deg_d + 1 || throw(
                ArgumentError("Invalid knot vector length on axis $d.")
            )
            (cmin >= 0 && cmax >= 0) ||
                throw(ArgumentError("Clamped face layer counts must be >= 0 on axis $d."))
            n_d >= cmin + cmax + 1 || throw(
                ArgumentError(
                "Axis $d has $n_d control points, need at least $(cmin + cmax + 1) for clamped_faces=($cmin, $cmax)."
            )
            )
            max_c = max(cmin, cmax)
            if max_c > 0 && deg_d < max_c
                throw(
                    ArgumentError(
                    "Degree ($deg_d) on axis $d must be >= max clamped layers ($max_c) to preserve continuity."
                )
                )
            end
        end
        return new{Dim, T}(String(name), degrees, knots, control_points, clamped_faces)
    end
end

"""
    n_cp_per_axis(ffd::BSplineFFD{Dim}) -> NTuple{Dim, Int}

Return the number of control points along each parametric axis of `ffd`.
"""
@inline function n_cp_per_axis(ffd::BSplineFFD{Dim})::NTuple{Dim, Int} where {Dim}
    return ntuple(d -> size(ffd.control_points, d + 1), Val(Dim))
end

"""
    n_cp_total(ffd::BSplineFFD) -> Int

Return the total number of control points in `ffd`.
"""
@inline n_cp_total(ffd::BSplineFFD)::Int = prod(n_cp_per_axis(ffd))

"""
    flat_control_points(ffd::BSplineFFD{Dim, T}) -> Matrix{T}

Return a zero-copy `Dim x n_cp_total` view (via `reshape`) over `ffd.control_points`.
"""
@inline function flat_control_points(ffd::BSplineFFD{Dim}) where {Dim}
    return reshape(ffd.control_points, Dim, n_cp_total(ffd))
end

"""
    create_box_ffd(name, bmin, bmax, n_cp; degrees, clamped_faces, curve_type) -> BSplineFFD{Dim, T}

Construct a uniform axis-aligned tensor-product `BSplineFFD{Dim, T}` spanning `[bmin, bmax]`
with `n_cp` control points per axis. Setting `curve_type = :bezier_hermite` on a 2D block
builds a piecewise cubic Bézier / Hermite knot vector along axis 1 (`degrees[1] == 3`,
`n_cp[1] >= 4`, `(n_cp[1] - 1) % 3 == 0`).
"""
function create_box_ffd(
        name::AbstractString,
        bmin::SVector{Dim, T},
        bmax::SVector{Dim, T},
        n_cp::NTuple{Dim, Int};
        degrees::NTuple{Dim, Int} = ntuple(d -> min(3, n_cp[d] - 1), Val(Dim)),
        clamped_faces::NTuple{Dim, Tuple{Int, Int}} = ntuple(_ -> (0, 0), Val(Dim)),
        curve_type::Symbol = :bspline
)::BSplineFFD{Dim, T} where {Dim, T <: AbstractFloat}
    curve_type in (:bspline, :bezier_hermite) || throw(
        ArgumentError("Unsupported `curve_type`: `:$curve_type` (expected `:bspline` or `:bezier_hermite`).")
    )
    if curve_type === :bezier_hermite
        Dim == 2 || throw(
            ArgumentError("`curve_type = :bezier_hermite` is only supported for 2D FFD blocks.")
        )
        (degrees[1] == 3 && n_cp[1] >= 4 && (n_cp[1] - 1) % 3 == 0) || throw(
            ArgumentError(
            "`curve_type = :bezier_hermite` requires `degrees[1] == 3`, `n_cp[1] >= 4`, and `(n_cp[1] - 1) % 3 == 0`."
        )
        )
    end
    for d in 1:Dim
        bmax[d] > bmin[d] ||
            throw(ArgumentError("`bmax[$d]` must exceed `bmin[$d]` in `create_box_ffd`."))
        n_cp[d] >= 2 ||
            throw(ArgumentError("`n_cp[$d]` must be >= 2 in `create_box_ffd`."))
    end
    knots = ntuple(
        d -> T.(ffd_axis_knots(n_cp[d], degrees[d], d == 1 ? curve_type : :bspline)),
        Val(Dim)
    )
    cps = Array{T}(undef, Dim, n_cp...)
    if Dim == 2
        @inbounds for j in 1:n_cp[2], i in 1:n_cp[1]

            u = T(i - 1) / T(n_cp[1] - 1)
            v = T(j - 1) / T(n_cp[2] - 1)
            cps[1, i, j] = bmin[1] + u * (bmax[1] - bmin[1])
            cps[2, i, j] = bmin[2] + v * (bmax[2] - bmin[2])
        end
    else
        @inbounds for k in 1:n_cp[3], j in 1:n_cp[2], i in 1:n_cp[1]
            u = T(i - 1) / T(n_cp[1] - 1)
            v = T(j - 1) / T(n_cp[2] - 1)
            w = T(k - 1) / T(n_cp[3] - 1)
            cps[1, i, j, k] = bmin[1] + u * (bmax[1] - bmin[1])
            cps[2, i, j, k] = bmin[2] + v * (bmax[2] - bmin[2])
            cps[3, i, j, k] = bmin[3] + w * (bmax[3] - bmin[3])
        end
    end
    return BSplineFFD{Dim, T}(name, degrees, knots, cps, clamped_faces)
end

"""
    FFDBlockEmbedding{Dim, T<:AbstractFloat}

Offline constant embedding cache mapping surface points (or child control points) into a
single `BSplineFFD{Dim, T}` block. Column `j` of `weights` (`n_cp_total x n_pts`) stores
the non-zero tensor-product basis weights for `point_indices[j]`.
"""
struct FFDBlockEmbedding{Dim, T <: AbstractFloat}
    block_name::String
    point_indices::Vector{Int}
    params::Matrix{T}
    weights::SparseMatrixCSC{T, Int}
end

"""
    NestedFFDNode{Dim, T<:AbstractFloat}

Single node inside a [`NestedFFDTree`](@ref). `nesting_mode` is `:root`, `:param_space`,
or `:physical_additive`.
"""
struct NestedFFDNode{Dim, T <: AbstractFloat}
    block::BSplineFFD{Dim, T}
    n_cp::NTuple{Dim, Int}
    degrees::NTuple{Dim, Int}
    knots::NTuple{Dim, Vector{T}}
    clamped_faces::NTuple{Dim, Tuple{Int, Int}}
    base_cp_flat::Matrix{T}
    parent_idx::Int
    nesting_mode::Symbol
    child_in_parent::Union{Nothing, FFDBlockEmbedding{Dim, T}}
end

"""
    NestedFFDTree{Dim, T<:AbstractFloat}

Validated hierarchy of `BSplineFFD{Dim, T}` blocks with topological evaluation order
(`eval_order`) ensuring every parent is evaluated before its children.
"""
struct NestedFFDTree{Dim, T <: AbstractFloat}
    nodes::Vector{NestedFFDNode{Dim, T}}
    eval_order::Vector{Int}
end

"""
    FFDWorkspace{T<:AbstractFloat}

Preallocated scratch buffers enabling zero-allocation, AD-compatible evaluation of a
[`NestedFFDTree`](@ref).
"""
struct FFDWorkspace{T <: AbstractFloat}
    total_deltas::Vector{Matrix{T}}
    clamped_deltas::Vector{Matrix{T}}
    parent_cps::Vector{Matrix{T}}
end

function FFDWorkspace(tree::NestedFFDTree{Dim, T}) where {Dim, T <: AbstractFloat}
    total_deltas = [zeros(T, Dim, n_cp_total(n.block)) for n in tree.nodes]
    clamped_deltas = [zeros(T, Dim, n_cp_total(n.block)) for n in tree.nodes]
    parent_cps = [zeros(T, Dim, n_cp_total(n.block)) for n in tree.nodes]
    return FFDWorkspace{T}(total_deltas, clamped_deltas, parent_cps)
end
