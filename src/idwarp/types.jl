const _VALID_PUSHUP_MODES = (:area_weighted, :unweighted)
const _VALID_ROTATION_EXTRACTORS = (:procrustes, :rodrigues)

"""
    IDWarpOptions{T<:AbstractFloat}

Validated numerical parameters controlling inverse-distance weighted volume mesh
deformation (Luke et al., 2012; Secco et al., 2021).

Fields:
- `a_exp`, `b_exp`: near-field and far-field distance decay exponents (`a_exp > 0`, `b_exp >= a_exp`).
- `alpha`: transition radius fraction relative to `L_def` (`0 < alpha <= 1`).
- `l_def_factor`: multiplier applied to the baseline surface bounding radius (`> 0`).
- `leaf_size`: maximum primitives per leaf node in the spatial tree (`>= 1`).
- `error_tol`: relative error-sphere tolerance for hierarchical tree opening (`>= 0`).
- `pushup_mode`: `:area_weighted` or `:unweighted` multipole aggregation mode.
- `rotation_extractor`: `:procrustes` or `:rodrigues` local rotation extraction method.
- `n_chunks`: parallel chunk hint (`0` selects serial execution).
"""
struct IDWarpOptions{T <: AbstractFloat}
    a_exp::T
    b_exp::T
    alpha::T
    l_def_factor::T
    leaf_size::Int
    error_tol::T
    pushup_mode::Symbol
    rotation_extractor::Symbol
    n_chunks::Int

    function IDWarpOptions{T}(
            a_exp::Real,
            b_exp::Real,
            alpha::Real,
            l_def_factor::Real,
            leaf_size::Int,
            error_tol::Real,
            pushup_mode::Symbol,
            rotation_extractor::Symbol,
            n_chunks::Int
    ) where {T <: AbstractFloat}
        ta = T(a_exp)
        tb = T(b_exp)
        tal = T(alpha)
        tl = T(l_def_factor)
        te = T(error_tol)
        ta > zero(T) || throw(ArgumentError("`a_exp` must be positive, got $a_exp."))
        tb >= ta || throw(ArgumentError("`b_exp` ($b_exp) must be >= `a_exp` ($a_exp)."))
        zero(T) < tal <= one(T) ||
            throw(ArgumentError("`alpha` must satisfy 0 < alpha <= 1, got $alpha."))
        tl > zero(T) ||
            throw(ArgumentError("`l_def_factor` must be positive, got $l_def_factor."))
        leaf_size >= 1 ||
            throw(ArgumentError("`leaf_size` must be >= 1, got $leaf_size."))
        te >= zero(T) || throw(ArgumentError("`error_tol` must be >= 0, got $error_tol."))
        pushup_mode in _VALID_PUSHUP_MODES || throw(
            ArgumentError("`pushup_mode` must be one of $_VALID_PUSHUP_MODES, got `:$pushup_mode`.")
        )
        rotation_extractor in _VALID_ROTATION_EXTRACTORS || throw(
            ArgumentError("`rotation_extractor` must be one of $_VALID_ROTATION_EXTRACTORS, got `:$rotation_extractor`.")
        )
        n_chunks >= 0 || throw(ArgumentError("`n_chunks` must be >= 0, got $n_chunks."))
        return new{T}(
            ta, tb, tal, tl, leaf_size, te, pushup_mode, rotation_extractor, n_chunks)
    end
end

function IDWarpOptions(;
        a_exp::Real = 3.0,
        b_exp::Real = 5.0,
        alpha::Real = 0.25,
        l_def_factor::Real = 1.0,
        leaf_size::Int = 16,
        error_tol::Real = 5.0e-2,
        pushup_mode::Symbol = :area_weighted,
        rotation_extractor::Symbol = :procrustes,
        n_chunks::Int = 0
)::IDWarpOptions{Float64}
    return IDWarpOptions{Float64}(
        a_exp, b_exp, alpha, l_def_factor, leaf_size, error_tol,
        pushup_mode, rotation_extractor, n_chunks
    )
end

"""
    IDWarpTopology{Dim, T<:AbstractFloat, G<:AbstractSymmetryGroup{Dim}}

Immutable offline (`Const`) topology and spatial-tree data for inverse-distance weighted
volume mesh deformation. Strictly separated from [`IDWarpActiveState`](@ref) so reverse-mode
automatic differentiation treats all geometry, areas, tree bounds, and symmetry tables as
inactive constants.
"""
struct IDWarpTopology{Dim, T <: AbstractFloat, G <: AbstractSymmetryGroup{Dim}}
    x_surf0::Matrix{T}
    area0::Vector{T}
    tree::FlatAABBTree{Dim, T}
    tree_area::Vector{T}
    tree_count::Vector{Int}
    tree_centroid::Vector{SVector{Dim, T}}
    tree_rcut_sq::Vector{T}
    surface_to_vol_idx::Vector{Int}
    vol_to_surf_idx::Vector{Int}
    L_def::T
    a_exp::T
    b_exp::T
    alpha::T
    pushup_mode::Symbol
    n_chunks::Int
    symmetry::G

    function IDWarpTopology{Dim, T, G}(
            x_surf0::Matrix{T},
            area0::Vector{T},
            tree::FlatAABBTree{Dim, T},
            tree_area::Vector{T},
            tree_count::Vector{Int},
            tree_centroid::Vector{SVector{Dim, T}},
            tree_rcut_sq::Vector{T},
            surface_to_vol_idx::Vector{Int},
            vol_to_surf_idx::Vector{Int},
            L_def::T,
            a_exp::T,
            b_exp::T,
            alpha::T,
            pushup_mode::Symbol,
            n_chunks::Int,
            symmetry::G
    ) where {Dim, T <: AbstractFloat, G <: AbstractSymmetryGroup{Dim}}
        (Dim == 2 || Dim == 3) ||
            throw(ArgumentError("`IDWarpTopology` supports Dim in (2, 3), got $Dim."))
        size(x_surf0, 1) == Dim ||
            throw(ArgumentError("Expected `x_surf0` with $Dim rows, got $(size(x_surf0, 1))."))
        n_surf = size(x_surf0, 2)
        length(area0) == n_surf ||
            throw(ArgumentError("`area0` length ($(length(area0))) must match surface nodes ($n_surf)."))
        n_nodes = length(tree.left)
        (length(tree_area) == n_nodes &&
         length(tree_count) == n_nodes &&
         length(tree_centroid) == n_nodes &&
         length(tree_rcut_sq) == n_nodes) || throw(
            ArgumentError("Per-node tree arrays must match `length(tree.left)` ($n_nodes).")
        )
        length(surface_to_vol_idx) == n_surf || throw(
            ArgumentError("`surface_to_vol_idx` length must match surface nodes ($n_surf).")
        )
        L_def > zero(T) || throw(ArgumentError("`L_def` must be positive, got $L_def."))
        pushup_mode in _VALID_PUSHUP_MODES || throw(
            ArgumentError("`pushup_mode` must be one of $_VALID_PUSHUP_MODES, got `:$pushup_mode`.")
        )
        n_chunks >= 0 || throw(ArgumentError("`n_chunks` must be >= 0, got $n_chunks."))
        return new{Dim, T, G}(
            x_surf0, area0, tree, tree_area, tree_count, tree_centroid, tree_rcut_sq,
            surface_to_vol_idx, vol_to_surf_idx, L_def, a_exp, b_exp, alpha,
            pushup_mode, n_chunks, symmetry
        )
    end
end

"""
    IDWarpActiveState{Dim, T<:AbstractFloat, D2}

Mutable active online buffers storing per-node and per-tree-node rigid-transform moments
(`M`, `b`) during inverse-distance deformation evaluation. Contains no constant topology or
symmetry metadata so it can be duplicated directly for Enzyme Forward/Reverse AD.
"""
struct IDWarpActiveState{Dim, T <: AbstractFloat, D2}
    M_surf::Vector{SMatrix{Dim, Dim, T, D2}}
    b_surf::Vector{SVector{Dim, T}}
    M_tree::Vector{SMatrix{Dim, Dim, T, D2}}
    b_tree::Vector{SVector{Dim, T}}
end

"""
    IDWarpActiveState(topo::IDWarpTopology{Dim, T}) -> IDWarpActiveState{Dim, T, Dim*Dim}

Allocate a zero-initialized [`IDWarpActiveState`](@ref) sized for `topo`.
"""
function IDWarpActiveState(
        topo::IDWarpTopology{Dim, T}
) where {Dim, T <: AbstractFloat}
    D2 = Dim * Dim
    n_surf = size(topo.x_surf0, 2)
    n_tree = length(topo.tree.left)
    zM = zero(SMatrix{Dim, Dim, T, D2})
    zb = zero(SVector{Dim, T})
    return IDWarpActiveState{Dim, T, D2}(
        fill(zM, n_surf),
        fill(zb, n_surf),
        fill(zM, n_tree),
        fill(zb, n_tree)
    )
end

"""
    zero_active_state(topo::IDWarpTopology) -> IDWarpActiveState

Return a fresh [`IDWarpActiveState`](@ref) with every entry initialized to exact zero,
suitable for Enzyme Reverse shadow buffers.
"""
zero_active_state(topo::IDWarpTopology) = IDWarpActiveState(topo)
