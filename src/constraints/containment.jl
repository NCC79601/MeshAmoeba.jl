"""
    ObstacleContainmentConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint

Differentiable geometric containment constraint coupling a CFD surface mesh
`(X_surf, tris_cfd)` against a watertight triangulated obstacle STL `obs_trimesh`
(Brelje et al., 2020).

Emits two scalar outputs in `eval_constraint!`:
1. `KS_clear`: smooth shift-stabilized clearance violation (`<= 0` means clearance
   `>= min_clearance`).
2. `L_intersect`: total exact non-coplanar triangle-triangle intersection curve length
   (`0` when non-penetrating).

Supports two modes:
- `:keep_out`: CFD surface (may be open/non-watertight) must stay strictly outside
  `obs_trimesh`. Rays are cast from `tris_cfd` connected-component representatives
  against `obs_trimesh` (use `:contain_inside` when a closed CFD shell encloses an
  obstacle).
- `:contain_inside`: closed watertight CFD surface must strictly enclose `obs_trimesh`.
"""
struct ObstacleContainmentConstraint{T <: AbstractFloat} <: AbstractGeometricConstraint
    name::String
    mode::Symbol
    tris_cfd::Matrix{Int}
    comp_rep_verts::Vector{Int}
    obs_trimesh::SurfaceTriMesh{T}
    min_clearance::T
    ks_rho::T
    normalize_ks::Bool
    threaded::Bool
end

function _connected_component_reps(tris::Matrix{Int})::Vector{Int}
    adj = Dict{Int, Vector{Int}}()
    @inbounds for f in axes(tris, 2)
        a, b, c = tris[1, f], tris[2, f], tris[3, f]
        for (u, v) in ((a, b), (b, c), (c, a))
            push!(get!(adj, u, Int[]), v)
            push!(get!(adj, v, Int[]), u)
        end
    end
    verts = sort!(collect(keys(adj)))
    visited = Set{Int}()
    reps = Int[]
    queue = Int[]
    for v0 in verts
        v0 in visited && continue
        push!(reps, v0)
        push!(visited, v0)
        empty!(queue)
        push!(queue, v0)
        head = 1
        while head <= length(queue)
            u = queue[head]
            head += 1
            for w in adj[u]
                if !(w in visited)
                    push!(visited, w)
                    push!(queue, w)
                end
            end
        end
    end
    return reps
end

@inline function _parity_rays(::Type{T})::NTuple{
        3, SVector{3, T}} where {T <: AbstractFloat}
    r1 = SVector{3, T}(one(T), sqrt(T(2)), sqrt(T(3)))
    r2 = SVector{3, T}(sqrt(T(5)), -one(T), sqrt(T(7)))
    r3 = SVector{3, T}(-sqrt(T(3)), sqrt(T(11)), one(T))
    return (r1 / norm(r1), r2 / norm(r2), r3 / norm(r3))
end

"""
    build_obstacle_containment_constraint(name, X_surf0, tris_cfd, obs_trimesh; mode = :keep_out, min_clearance = 0.0, ks_rho = 50.0, normalize_ks = false, threaded = true) -> ObstacleContainmentConstraint{T}

Validate inputs and construct an [`ObstacleContainmentConstraint`](@ref). Always
requires `obs_trimesh` to be a closed watertight 2-manifold; requires `tris_cfd` to be
watertight when `mode == :contain_inside`. When `normalize_ks = true`, shifts `KS_clear`
by `-log(15 * n_tris_cfd * n_tris_obs) / ks_rho`. When `threaded = true`, enables
race-free chunked multi-threading in dual-BVH clearance and intersection evaluation.
"""
function build_obstacle_containment_constraint(
        name::AbstractString,
        X_surf0::AbstractMatrix{T},
        tris_cfd::AbstractMatrix{Int},
        obs_trimesh::SurfaceTriMesh{T};
        mode::Symbol = :keep_out,
        min_clearance::T = zero(T),
        ks_rho::T = T(50),
        normalize_ks::Bool = false,
        threaded::Bool = true
)::ObstacleContainmentConstraint{T} where {T <: AbstractFloat}
    isempty(strip(name)) &&
        throw(ArgumentError("ObstacleContainmentConstraint name must not be empty."))
    (mode === :keep_out || mode === :contain_inside) ||
        throw(ArgumentError("`mode` must be :keep_out or :contain_inside, got :$mode."))
    min_clearance >= zero(T) ||
        throw(ArgumentError("`min_clearance` must be >= 0, got $min_clearance."))
    ks_rho > zero(T) || throw(ArgumentError("`ks_rho` must be > 0, got $ks_rho."))
    tris_m = Matrix{Int}(tris_cfd)
    _validate_surface_tris_bounds(X_surf0, tris_m, name)
    check_watertight_manifold(obs_trimesh.tris)
    if mode === :contain_inside
        check_watertight_manifold(tris_m)
        reps = _connected_component_reps(obs_trimesh.tris)
    else
        reps = _connected_component_reps(tris_m)
    end
    return ObstacleContainmentConstraint{T}(
        String(name), mode, tris_m, reps, obs_trimesh, min_clearance, ks_rho,
        normalize_ks, threaded
    )
end

"""
    is_topologically_valid(c::ObstacleContainmentConstraint, X_surf; tol = 1e-10) -> Bool

Verify non-penetration (`total_intersection_length <= tol`) and strict topological
separation using 3-ray majority parity along three fixed non-coplanar irrational-ratio
directions for every connected component representative vertex (Brelje et al., 2020,
Theorem 1).
"""
function is_topologically_valid(
        c::ObstacleContainmentConstraint{T},
        X_surf::AbstractMatrix{T};
        tol::T = T(1e-10)
)::Bool where {T <: AbstractFloat}
    _validate_surface_tris_bounds(X_surf, c.tris_cfd, "is_topologically_valid")
    total_intersection_length(
        X_surf, c.tris_cfd, c.obs_trimesh; threaded = c.threaded
    ) <= tol || return false
    rays = _parity_rays(T)
    if c.mode === :keep_out
        for v in c.comp_rep_verts
            p = _pt3(X_surf, v)
            even_votes = 0
            for dir in rays
                hits = cast_ray_all_hits(c.obs_trimesh, p, dir; tol = tol)
                fwd_count = count(h -> h[1] > tol, hits)
                iseven(fwd_count) && (even_votes += 1)
            end
            even_votes >= 2 || return false
        end
    else
        cfd_tm = SurfaceTriMesh(X_surf, c.tris_cfd)
        for v in c.comp_rep_verts
            p = _pt3(c.obs_trimesh.coords0, v)
            odd_votes = 0
            for dir in rays
                hits = cast_ray_all_hits(cfd_tm, p, dir; tol = tol)
                fwd_count = count(h -> h[1] > tol, hits)
                isodd(fwd_count) && (odd_votes += 1)
            end
            odd_votes >= 2 || return false
        end
    end
    return true
end

@inline n_constraint_outputs(::ObstacleContainmentConstraint)::Int = 2

"""
    eval_constraint!(g_out, offset, c::ObstacleContainmentConstraint, X_surf) -> Int

Write `[KS_clear, L_intersect]` into `g_out[offset:(offset + 1)]` and return
`offset + 2`.
"""
@inline function eval_constraint!(
        g_out::AbstractVector{T},
        offset::Int,
        c::ObstacleContainmentConstraint{T},
        X_surf::AbstractMatrix{T}
)::Int where {T <: AbstractFloat}
    @inbounds begin
        g_out[offset] = eval_clearance_ks(
            X_surf, c.tris_cfd, c.obs_trimesh, c.min_clearance, c.ks_rho;
            threaded = c.threaded, normalize_ks = c.normalize_ks
        )
        g_out[offset + 1] = total_intersection_length(
            X_surf, c.tris_cfd, c.obs_trimesh; threaded = c.threaded
        )
    end
    return offset + 2
end
