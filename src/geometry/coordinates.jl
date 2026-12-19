"""
    orthonormal_frame(axis::SVector{3, T}) -> Tuple{SVector{3, T}, SVector{3, T}, SVector{3, T}}

Construct a deterministic right-handed orthonormal basis `(e1, e2, e3)` with
`e3 = axis / norm(axis)`.
"""
@inline function orthonormal_frame(
        axis::SVector{3,
        T}
)::Tuple{SVector{3, T}, SVector{3, T}, SVector{3, T}} where {T <: AbstractFloat}
    nrm = norm(axis)
    nrm > zero(T) || throw(ArgumentError("Axis vector must be non-zero."))
    e3 = axis / nrm
    ref = abs(e3[1]) < T(0.9) ? SVector{3, T}(one(T), zero(T), zero(T)) :
          SVector{3, T}(zero(T), one(T), zero(T))
    e1_raw = cross(ref, e3)
    e1 = e1_raw / norm(e1_raw)
    e2 = cross(e3, e1)
    return e1, e2, e3
end

"""
    coord_forward(cs::AbstractCoordinateSystem, x::SVector{3, T}) -> SVector{3, T}

Transform a physical Cartesian point `x` into coordinate system `cs`:
- `CartesianCoordSystem`: identity `x -> x`.
- `CylindricalCoordSystem`: returns `(z, r, theta)` relative to `(cs.origin, cs.axis)`
  with `theta in (-pi, pi]`.
"""
@inline function coord_forward(
        ::CartesianCoordSystem, x::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    return x
end

@inline function coord_forward(
        cs::CylindricalCoordSystem, x::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    origin = SVector{3, T}(cs.origin)
    axis = SVector{3, T}(cs.axis)
    e1, e2, e3 = orthonormal_frame(axis)
    d = x - origin
    z = dot(d, e3)
    c1 = dot(d, e1)
    c2 = dot(d, e2)
    r = hypot(c1, c2)
    theta = atan(c2, c1)
    return SVector{3, T}(z, r, theta)
end

"""
    coord_inverse(cs::AbstractCoordinateSystem, q::SVector{3, T}) -> SVector{3, T}

Map coordinates `q` from `cs` back to physical Cartesian coordinates. For
`CylindricalCoordSystem`, `q = (z, r, theta)` maps smoothly (`C^inf`, AD-safe) via
`origin + z * e3 + r * (cos(theta) * e1 + sin(theta) * e2)`.
"""
@inline function coord_inverse(
        ::CartesianCoordSystem, q::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    return q
end

@inline function coord_inverse(
        cs::CylindricalCoordSystem, q::SVector{3, T}
)::SVector{3, T} where {T <: AbstractFloat}
    origin = SVector{3, T}(cs.origin)
    axis = SVector{3, T}(cs.axis)
    e1, e2, e3 = orthonormal_frame(axis)
    z, r, theta = q[1], q[2], q[3]
    s, c = sincos(theta)
    return origin + z * e3 + r * (c * e1 + s * e2)
end

@inline function _add_undirected_edge!(adj::Vector{Vector{Int}}, u::Int, v::Int)
    @inbounds begin
        push!(adj[u], v)
        push!(adj[v], u)
    end
    return nothing
end

function _build_volume_edge_adjacency(zone::UnstructuredZone)::Vector{Vector{Int}}
    nn = n_nodes(zone)
    adj = [Int[] for _ in 1:nn]
    cn = zone.cell_nodes
    @inbounds for c in 1:n_cells(zone)
        et = zone.cell_types[c]
        off = zone.cell_offsets[c]
        if et == CGNS_TETRA_4
            v1, v2, v3, v4 = cn[off], cn[off + 1], cn[off + 2], cn[off + 3]
            _add_undirected_edge!(adj, v1, v2)
            _add_undirected_edge!(adj, v2, v3)
            _add_undirected_edge!(adj, v3, v1)
            _add_undirected_edge!(adj, v1, v4)
            _add_undirected_edge!(adj, v2, v4)
            _add_undirected_edge!(adj, v3, v4)
        elseif et == CGNS_PYRA_5
            v1, v2, v3, v4, v5 = cn[off], cn[off + 1], cn[off + 2], cn[off + 3], cn[off + 4]
            _add_undirected_edge!(adj, v1, v2)
            _add_undirected_edge!(adj, v2, v3)
            _add_undirected_edge!(adj, v3, v4)
            _add_undirected_edge!(adj, v4, v1)
            _add_undirected_edge!(adj, v1, v5)
            _add_undirected_edge!(adj, v2, v5)
            _add_undirected_edge!(adj, v3, v5)
            _add_undirected_edge!(adj, v4, v5)
        elseif et == CGNS_PENTA_6
            v1, v2, v3, v4, v5, v6 = cn[off], cn[off + 1], cn[off + 2],
            cn[off + 3], cn[off + 4], cn[off + 5]
            _add_undirected_edge!(adj, v1, v2)
            _add_undirected_edge!(adj, v2, v3)
            _add_undirected_edge!(adj, v3, v1)
            _add_undirected_edge!(adj, v4, v5)
            _add_undirected_edge!(adj, v5, v6)
            _add_undirected_edge!(adj, v6, v4)
            _add_undirected_edge!(adj, v1, v4)
            _add_undirected_edge!(adj, v2, v5)
            _add_undirected_edge!(adj, v3, v6)
        elseif et == CGNS_HEXA_8
            v1, v2, v3, v4, v5, v6, v7, v8 = cn[off],
            cn[off + 1], cn[off + 2], cn[off + 3],
            cn[off + 4], cn[off + 5], cn[off + 6], cn[off + 7]
            _add_undirected_edge!(adj, v1, v2)
            _add_undirected_edge!(adj, v2, v3)
            _add_undirected_edge!(adj, v3, v4)
            _add_undirected_edge!(adj, v4, v1)
            _add_undirected_edge!(adj, v5, v6)
            _add_undirected_edge!(adj, v6, v7)
            _add_undirected_edge!(adj, v7, v8)
            _add_undirected_edge!(adj, v8, v5)
            _add_undirected_edge!(adj, v1, v5)
            _add_undirected_edge!(adj, v2, v6)
            _add_undirected_edge!(adj, v3, v7)
            _add_undirected_edge!(adj, v4, v8)
        else
            throw(ArgumentError("Unsupported cell type $(Int(et)) in edge adjacency."))
        end
    end
    return adj
end

"""
    unwrap_cylindrical_coords(cs::CylindricalCoordSystem, zone::UnstructuredZone{T}; axis_tol = 1e-12) -> Matrix{T}

Convert all vertices of `zone` to cylindrical coordinates `(z, r, theta)` (stored as a
`3 x n_nodes` matrix) and eliminate `theta = +/- pi` branch-cut discontinuities via
offline BFS traversal along all volume-cell edges per connected component.

Traversing volume edges ensures disconnected surface patches (such as unshrouded blades,
splitters, hub, and shroud) share one coherent unwrapped azimuthal sheet. Axis nodes
(`r <= axis_tol`) are pinned to `theta = 0` and excluded from phase propagation.
"""
function unwrap_cylindrical_coords(
        cs::CylindricalCoordSystem,
        zone::UnstructuredZone{T};
        axis_tol::Real = 1.0e-12
)::Matrix{T} where {T <: AbstractFloat}
    nn = n_nodes(zone)
    out = Matrix{T}(undef, 3, nn)
    raw_theta = Vector{T}(undef, nn)
    is_axis = falses(nn)
    tol = T(axis_tol)

    @inbounds for i in 1:nn
        q = coord_forward(cs, node_coord(zone, i))
        out[1, i] = q[1]
        out[2, i] = q[2]
        raw_theta[i] = q[3]
        if q[2] <= tol
            is_axis[i] = true
            out[3, i] = zero(T)
        else
            out[3, i] = q[3]
        end
    end

    adj = _build_volume_edge_adjacency(zone)
    visited = copy(is_axis)
    queue = Int[]
    sizehint!(queue, nn)

    @inbounds for seed in 1:nn
        visited[seed] && continue
        visited[seed] = true
        empty!(queue)
        push!(queue, seed)
        head = 1
        while head <= length(queue)
            u = queue[head]
            head += 1
            tu = out[3, u]
            for v in adj[u]
                visited[v] && continue
                visited[v] = true
                dtheta = rem2pi(raw_theta[v] - tu, RoundNearest)
                # Ensure exact continuity across arbitrary multi-turn sheets.
                out[3, v] = tu + dtheta
                push!(queue, v)
            end
        end
    end
    return out
end

function _unique_patch_node_ids(patch::BoundaryPatch)::Vector{Int}
    seen = Set{Int}()
    ids = Int[]
    @inbounds for vid in patch.face_nodes
        if !(vid in seen)
            push!(seen, vid)
            push!(ids, vid)
        end
    end
    return ids
end

"""
    verify_periodic_theta_shift(cs, unwrapped, zone, patch_high, patch_low, n_blades; tol = 1e-10)

Verify that unwrapped cylindrical coordinates on rotational periodic partner patches
`patch_high` and `patch_low` match in `(z, r)` and differ in azimuthal angle by
`+/- 2*pi / n_blades` within `tol`. Returns a named tuple containing
`(matched, n_pairs, pitch_rad, max_zr_err, max_theta_err)`.
"""
function verify_periodic_theta_shift(
        ::CylindricalCoordSystem,
        unwrapped::AbstractMatrix{T},
        zone::UnstructuredZone{T},
        patch_high::AbstractString,
        patch_low::AbstractString,
        n_blades::Int;
        tol::Real = 1.0e-10
) where {T <: AbstractFloat}
    n_blades >= 2 || throw(ArgumentError("`n_blades` must be >= 2."))
    haskey(zone.patches, patch_high) ||
        throw(KeyError("Patch \"$patch_high\" not found in zone \"$(zone.name)\"."))
    haskey(zone.patches, patch_low) ||
        throw(KeyError("Patch \"$patch_low\" not found in zone \"$(zone.name)\"."))

    ids_high = _unique_patch_node_ids(zone.patches[patch_high])
    ids_low = _unique_patch_node_ids(zone.patches[patch_low])
    length(ids_high) == length(ids_low) || return (
        matched = false,
        n_pairs = 0,
        pitch_rad = T(2) * T(pi) / T(n_blades),
        max_zr_err = T(Inf),
        max_theta_err = T(Inf)
    )

    pts_high = SVector{2, T}[SVector{2, T}(unwrapped[1, i], unwrapped[2, i])
                             for i in ids_high]
    tree = build_point_tree(pts_high)

    pitch = T(2) * T(pi) / T(n_blades)
    max_zr = zero(T)
    dthetas = Vector{T}(undef, length(ids_low))
    @inbounds for (k, ilow) in enumerate(ids_low)
        q = SVector{2, T}(unwrapped[1, ilow], unwrapped[2, ilow])
        j, dist = nearest_point(tree, pts_high, q)
        max_zr = max(max_zr, dist)
        dthetas[k] = unwrapped[3, ids_high[j]] - unwrapped[3, ilow]
    end

    sign_pitch = sum(dthetas) >= zero(T) ? one(T) : -one(T)
    target = sign_pitch * pitch
    max_dth = maximum(abs(dt - target) for dt in dthetas)
    ok = (max_zr <= T(tol)) && (max_dth <= T(tol))
    return (
        matched = ok,
        n_pairs = length(ids_low),
        pitch_rad = pitch,
        max_zr_err = max_zr,
        max_theta_err = max_dth
    )
end
