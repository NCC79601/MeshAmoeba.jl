"""
    check_watertight_manifold(tris::AbstractMatrix{Int}) -> Int

Validate that triangle connectivity `tris` (`3 × n_tris`) forms a closed, watertight,
consistently oriented 2-manifold (every undirected edge shared by exactly two triangles
with opposite directed half-edges). Throws `ArgumentError` otherwise; returns `1`.
"""
function check_watertight_manifold(tris::AbstractMatrix{Int})::Int
    size(tris, 1) == 3 ||
        throw(ArgumentError("`tris` must have 3 rows, got $(size(tris, 1))."))
    n_t = size(tris, 2)
    n_t >= 4 || throw(ArgumentError("A closed 3D surface requires >= 4 triangles."))
    half_edges = Dict{Tuple{Int, Int}, Int}()
    sizehint!(half_edges, 3 * n_t)
    @inbounds for f in 1:n_t
        a, b, c = tris[1, f], tris[2, f], tris[3, f]
        (a > 0 && b > 0 && c > 0) ||
            throw(ArgumentError("Triangle $f contains non-positive vertex index."))
        (a != b && b != c && c != a) ||
            throw(ArgumentError("Triangle $f is degenerate (repeated vertex)."))
        for he in ((a, b), (b, c), (c, a))
            cnt = get(half_edges, he, 0) + 1
            cnt == 1 || throw(
                ArgumentError("Non-manifold or inconsistently oriented edge $he.")
            )
            half_edges[he] = cnt
        end
    end
    for he in keys(half_edges)
        rev = (he[2], he[1])
        haskey(half_edges, rev) || throw(
            ArgumentError("Open boundary detected at unpaired half-edge $he.")
        )
    end
    return 1
end

@inline function _pt3(X::AbstractMatrix{T}, idx::Int)::SVector{3, T} where {T}
    return @inbounds SVector{3, T}(X[1, idx], X[2, idx], X[3, idx])
end

@inline function _signed_tet_vol6(
        a::SVector{3, T}, b::SVector{3, T}, c::SVector{3, T}, d::SVector{3, T}
)::T where {T <: AbstractFloat}
    return dot(cross(b - a, c - a), d - a)
end

@inline function _gauss_volume_raw(
        X::AbstractMatrix{T}, tris::Matrix{Int}, orient::T
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for f in axes(tris, 2)
        p1 = _pt3(X, tris[1, f])
        p2 = _pt3(X, tris[2, f])
        p3 = _pt3(X, tris[3, f])
        acc += dot(p1, cross(p2, p3))
    end
    return (orient / T(6)) * acc
end

"""
    GaussVolumeConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint

Exact enclosed volume constraint computed via the divergence theorem over a watertight,
consistently oriented triangulated surface (`V = (orient / 6) ∑ p₁ · (p₂ × p₃)`).
"""
struct GaussVolumeConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    tris::Matrix{Int}
    orient::T
    relative::Bool
    ref_value::T
end

function _validate_surface_tris_bounds(
        X_surf0::AbstractMatrix, tris::AbstractMatrix{Int}, ctx::AbstractString
)
    size(X_surf0, 1) == 3 ||
        throw(ArgumentError("`$ctx`: `X_surf0` must have 3 rows, got $(size(X_surf0, 1))."))
    n_pts = size(X_surf0, 2)
    @inbounds for f in axes(tris, 2), k in 1:3

        idx = tris[k, f]
        (1 <= idx <= n_pts) ||
            throw(ArgumentError("`$ctx`: triangle $f vertex index $idx out of bounds (1:$n_pts)."))
    end
    return nothing
end

"""
    build_gauss_volume_constraint(name, X_surf0, tris; relative = false) -> GaussVolumeConstraint{T}

Validate watertightness of `tris` and construct a [`GaussVolumeConstraint`](@ref) with
`orient ∈ {+1, -1}` chosen so the baseline volume is strictly positive.
"""
function build_gauss_volume_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        tris::AbstractMatrix{Int};
        relative::Bool = false
)::GaussVolumeConstraint{T} where {T <: AbstractFloat}
    check_watertight_manifold(tris)
    _validate_surface_tris_bounds(X_surf0, tris, "GaussVolumeConstraint")
    tris_m = Matrix{Int}(tris)
    v_raw = _gauss_volume_raw(X_surf0, tris_m, one(T))
    abs(v_raw) > floatmin(T) ||
        throw(ArgumentError("GaussVolumeConstraint `$name` has zero baseline volume."))
    orient = v_raw > zero(T) ? one(T) : -one(T)
    return GaussVolumeConstraint{T}(String(name), tris_m, orient, relative, abs(v_raw))
end

@inline function _hexa_partial_vol_raw(
        X::AbstractMatrix{T}, cells::Vector{NTuple{8, BarycentricPoint{T}}},
        orient::T
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for cell in cells
        p1 = eval_barycentric_point(X, cell[1])
        p2 = eval_barycentric_point(X, cell[2])
        p3 = eval_barycentric_point(X, cell[3])
        p4 = eval_barycentric_point(X, cell[4])
        p5 = eval_barycentric_point(X, cell[5])
        p6 = eval_barycentric_point(X, cell[6])
        p7 = eval_barycentric_point(X, cell[7])
        p8 = eval_barycentric_point(X, cell[8])
        # Conforming 6-tetrahedron split sharing diagonal (p1, p7): C^∞, zero abs().
        acc += _signed_tet_vol6(p1, p2, p3, p7) +
               _signed_tet_vol6(p1, p3, p4, p7) +
               _signed_tet_vol6(p1, p4, p8, p7) +
               _signed_tet_vol6(p1, p8, p5, p7) +
               _signed_tet_vol6(p1, p5, p6, p7) +
               _signed_tet_vol6(p1, p6, p2, p7)
    end
    return (orient / T(6)) * acc
end

"""
    HexaPartialVolumeConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint

Partial volume constraint for open or closed surfaces constructed by projecting a
bilinear grid onto opposing surface hits and integrating hexahedral columns via a
conforming 6-tetrahedron decomposition (`C^∞`, zero `abs`).
"""
struct HexaPartialVolumeConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    cells::Vector{NTuple{8, BarycentricPoint{T}}}
    orient::T
    relative::Bool
    ref_value::T
end

"""
    build_hexa_partial_volume_constraint(name, trimesh, p00, p10, p01, p11, n_u, n_v, dir; relative = false, tol = 1e-10) -> HexaPartialVolumeConstraint{T}

Embed an `n_u × n_v` bilinear sample grid along `dir` between opposing surface hits on
`trimesh` and assemble `(n_u - 1) × (n_v - 1)` hexahedral volume cells.
"""
function build_hexa_partial_volume_constraint(
        name::AbstractString,
        trimesh::SurfaceTriMesh{T},
        p00::SVector{3, T}, p10::SVector{3, T}, p01::SVector{3, T}, p11::SVector{3, T},
        n_u::Int, n_v::Int,
        dir::SVector{3, T};
        relative::Bool = false,
        tol::T = T(1e-10)
)::HexaPartialVolumeConstraint{T} where {T <: AbstractFloat}
    (n_u >= 2 && n_v >= 2) ||
        throw(ArgumentError("Grid dimensions must satisfy n_u >= 2 and n_v >= 2."))
    low = Matrix{BarycentricPoint{T}}(undef, n_u, n_v)
    high = Matrix{BarycentricPoint{T}}(undef, n_u, n_v)
    for j in 1:n_v, i in 1:n_u

        u = T(i - 1) / T(n_u - 1)
        v = T(j - 1) / T(n_v - 1)
        orig = (one(T) - u) * (one(T) - v) * p00 +
               u * (one(T) - v) * p10 +
               (one(T) - u) * v * p01 +
               u * v * p11
        low[i, j], high[i, j] = embed_opposing_pair(trimesh, orig, dir; tol = tol)
    end
    cells = Vector{NTuple{8, BarycentricPoint{T}}}(undef, (n_u - 1) * (n_v - 1))
    idx = 0
    for j in 1:(n_v - 1), i in 1:(n_u - 1)

        idx += 1
        cells[idx] = (
            low[i, j], low[i + 1, j], low[i + 1, j + 1], low[i, j + 1],
            high[i, j], high[i + 1, j], high[i + 1, j + 1], high[i, j + 1]
        )
    end
    v_raw = _hexa_partial_vol_raw(trimesh.coords0, cells, one(T))
    abs(v_raw) > floatmin(T) ||
        throw(ArgumentError("HexaPartialVolumeConstraint `$name` has zero baseline volume."))
    orient = v_raw > zero(T) ? one(T) : -one(T)
    return HexaPartialVolumeConstraint{T}(String(name), cells, orient, relative, abs(v_raw))
end

@inline function _surface_area_raw(
        X::AbstractMatrix{T}, tris::Matrix{Int}, has_proj::Bool,
        proj_n::SVector{3, T}
)::T where {T <: AbstractFloat}
    acc = zero(T)
    @inbounds for f in axes(tris, 2)
        p1 = _pt3(X, tris[1, f])
        p2 = _pt3(X, tris[2, f])
        p3 = _pt3(X, tris[3, f])
        c = cross(p2 - p1, p3 - p1)
        if has_proj
            acc += dot(c, proj_n)
        else
            c2 = dot(c, c)
            acc += c2 > floatmin(T) ? sqrt(c2) : zero(T)
        end
    end
    return T(0.5) * acc
end

"""
    SurfaceAreaConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint

Total triangulated surface area constraint (`has_proj = false`) or *signed* oriented
projected area constraint along unit vector `proj_normal` (`has_proj = true`). On a closed
surface, the total signed projected area is identically zero, so `relative = true` is
rejected for degenerate zero baseline area.
"""
struct SurfaceAreaConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    tris::Matrix{Int}
    has_proj::Bool
    proj_normal::SVector{3, T}
    relative::Bool
    ref_value::T
end

"""
    build_surface_area_constraint(name, X_surf0, tris; proj_normal = nothing, relative = false) -> SurfaceAreaConstraint{T}

Construct a [`SurfaceAreaConstraint`](@ref) over triangulated faces `tris`. When
`proj_normal` is provided, it is normalized to unit length to evaluate oriented
projected area.
"""
function build_surface_area_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        tris::AbstractMatrix{Int};
        proj_normal::Union{Nothing, SVector{3, T}} = nothing,
        relative::Bool = false
)::SurfaceAreaConstraint{T} where {T <: AbstractFloat}
    size(tris, 1) == 3 && size(tris, 2) >= 1 ||
        throw(ArgumentError("`tris` must have shape (3, n_tris) with n_tris >= 1."))
    _validate_surface_tris_bounds(X_surf0, tris, "SurfaceAreaConstraint")
    tris_m = Matrix{Int}(tris)
    has_proj = proj_normal !== nothing
    pn = if has_proj
        nrm = norm(proj_normal)
        nrm > floatmin(T) || throw(ArgumentError("`proj_normal` must be non-zero."))
        proj_normal / nrm
    else
        zero(SVector{3, T})
    end
    a0 = _surface_area_raw(X_surf0, tris_m, has_proj, pn)
    (!relative || abs(a0) > floatmin(T)) ||
        throw(ArgumentError("Relative SurfaceAreaConstraint `$name` has zero baseline area."))
    return SurfaceAreaConstraint{T}(String(name), tris_m, has_proj, pn, relative, a0)
end

@inline n_constraint_outputs(::Union{
    GaussVolumeConstraint, HexaPartialVolumeConstraint, SurfaceAreaConstraint
})::Int = 1

@inline function eval_constraint!(
        g_out::AbstractVector{T}, offset::Int, c::GaussVolumeConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    val = _gauss_volume_raw(X_surf, c.tris, c.orient)
    @inbounds g_out[offset] = scale_constraint_value(val, c.ref_value, c.relative)
    return offset + 1
end

@inline function eval_constraint!(
        g_out::AbstractVector{T}, offset::Int, c::HexaPartialVolumeConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    val = _hexa_partial_vol_raw(X_surf, c.cells, c.orient)
    @inbounds g_out[offset] = scale_constraint_value(val, c.ref_value, c.relative)
    return offset + 1
end

@inline function eval_constraint!(
        g_out::AbstractVector{T}, offset::Int, c::SurfaceAreaConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    val = _surface_area_raw(X_surf, c.tris, c.has_proj, c.proj_normal)
    @inbounds g_out[offset] = scale_constraint_value(val, c.ref_value, c.relative)
    return offset + 1
end
