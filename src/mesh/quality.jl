@inline function _tet_signed_volume(
        p1::SVector{3, T},
        p2::SVector{3, T},
        p3::SVector{3, T},
        p4::SVector{3, T}
)::T where {T <: AbstractFloat}
    return dot(p4 - p1, cross(p2 - p1, p3 - p1)) / T(6)
end

@inline function _tri_face_subvolume(
        a::SVector{3, T},
        b::SVector{3, T},
        c::SVector{3, T},
        cell_center::SVector{3, T}
)::T where {T <: AbstractFloat}
    return dot(a - cell_center, cross(b - cell_center, c - cell_center)) / T(6)
end

@inline function _quad_face_subvolume(
        a::SVector{3, T},
        b::SVector{3, T},
        c::SVector{3, T},
        d::SVector{3, T},
        cell_center::SVector{3, T}
)::T where {T <: AbstractFloat}
    fc = T(0.25) * (a + b + c + d)
    fc_c = fc - cell_center
    vol6 = dot(fc_c, cross(a - fc, b - fc)) +
           dot(fc_c, cross(b - fc, c - fc)) +
           dot(fc_c, cross(c - fc, d - fc)) +
           dot(fc_c, cross(d - fc, a - fc))
    return vol6 / T(6)
end

"""
    cell_volume(zone::UnstructuredZone{T}, c::Int) -> T

Compute the signed volume of cell `c` using standard CGNS vertex ordering. For
non-tetrahedral cells (`PYRA_5`, `PENTA_6`, `HEXA_8`), the volume is evaluated via a
face-centroid and cell-centroid sub-tetrahedron decomposition that is invariant to
quadrilateral diagonal selection and exact for bilinear faces.

# References
- Grandy, J. (1997), *Efficient Computation of Volume of Hexahedral Cells*, LLNL UCRL-ID-128886.
"""
function cell_volume(zone::UnstructuredZone{T}, c::Int)::T where {T <: AbstractFloat}
    etype = zone.cell_types[c]
    off = zone.cell_offsets[c]
    cn = zone.cell_nodes

    if etype == CGNS_TETRA_4
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
        end
        return _tet_signed_volume(p1, p2, p3, p4)
    elseif etype == CGNS_PYRA_5
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
        end
        cc = T(0.2) * (p1 + p2 + p3 + p4 + p5)
        return _quad_face_subvolume(p1, p4, p3, p2, cc) +
               _tri_face_subvolume(p1, p2, p5, cc) +
               _tri_face_subvolume(p2, p3, p5, cc) +
               _tri_face_subvolume(p3, p4, p5, cc) +
               _tri_face_subvolume(p4, p1, p5, cc)
    elseif etype == CGNS_PENTA_6
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
            p6 = node_coord(zone, cn[off + 5])
        end
        cc = (p1 + p2 + p3 + p4 + p5 + p6) / T(6)
        return _tri_face_subvolume(p1, p3, p2, cc) +
               _tri_face_subvolume(p4, p5, p6, cc) +
               _quad_face_subvolume(p1, p2, p5, p4, cc) +
               _quad_face_subvolume(p2, p3, p6, p5, cc) +
               _quad_face_subvolume(p3, p1, p4, p6, cc)
    elseif etype == CGNS_HEXA_8
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
            p6 = node_coord(zone, cn[off + 5])
            p7 = node_coord(zone, cn[off + 6])
            p8 = node_coord(zone, cn[off + 7])
        end
        cc = T(0.125) * (p1 + p2 + p3 + p4 + p5 + p6 + p7 + p8)
        return _quad_face_subvolume(p1, p4, p3, p2, cc) +
               _quad_face_subvolume(p5, p6, p7, p8, cc) +
               _quad_face_subvolume(p1, p2, p6, p5, cc) +
               _quad_face_subvolume(p4, p8, p7, p3, cc) +
               _quad_face_subvolume(p1, p5, p8, p4, cc) +
               _quad_face_subvolume(p2, p3, p7, p6, cc)
    else
        throw(ArgumentError("Unsupported cell type $(Int(etype)) in `cell_volume`."))
    end
end

@inline function _triad_metrics(
        e1::SVector{3, T},
        e2::SVector{3, T},
        e3::SVector{3, T}
)::Tuple{T, T} where {T <: AbstractFloat}
    l1 = norm(e1)
    l2 = norm(e2)
    l3 = norm(e3)
    min_edge = floatmin(T)
    if l1 <= min_edge || l2 <= min_edge || l3 <= min_edge
        return zero(T), zero(T)
    end
    # Normalize edges first so Jacobian and corner angles are strictly scale-invariant
    # (avoids underflow on small high-Re boundary-layer cells).
    u1 = e1 / l1
    u2 = e2 / l2
    u3 = e3 / l3
    raw_sj = clamp(dot(u1, cross(u2, u3)), -one(T), one(T))

    # Minimum edge-to-opposite-face corner angle sine across the 3 faces of the triad.
    c23 = norm(cross(u2, u3))
    c31 = norm(cross(u3, u1))
    c12 = norm(cross(u1, u2))
    s1 = c23 > eps(T) ? raw_sj / c23 : zero(T)
    s2 = c31 > eps(T) ? raw_sj / c31 : zero(T)
    s3 = c12 > eps(T) ? raw_sj / c12 : zero(T)
    min_sin = clamp(min(s1, min(s2, s3)), -one(T), one(T))
    angle_deg = asind(min_sin)
    return raw_sj, angle_deg
end

function _cell_corner_stats(
        zone::UnstructuredZone{T},
        c::Int
)::Tuple{T, T} where {T <: AbstractFloat}
    etype = zone.cell_types[c]
    off = zone.cell_offsets[c]
    cn = zone.cell_nodes

    if etype == CGNS_TETRA_4
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
        end
        j1, a1 = _triad_metrics(p2 - p1, p3 - p1, p4 - p1)
        j2, a2 = _triad_metrics(p3 - p2, p1 - p2, p4 - p2)
        j3, a3 = _triad_metrics(p1 - p3, p2 - p3, p4 - p3)
        j4, a4 = _triad_metrics(p1 - p4, p3 - p4, p2 - p4)
        scale = T(sqrt(2.0))
        return clamp(scale * min(min(j1, j2), min(j3, j4)), -one(T), one(T)),
        min(min(a1, a2), min(a3, a4))
    elseif etype == CGNS_PYRA_5
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
        end
        j1, a1 = _triad_metrics(p2 - p1, p4 - p1, p5 - p1)
        j2, a2 = _triad_metrics(p3 - p2, p1 - p2, p5 - p2)
        j3, a3 = _triad_metrics(p4 - p3, p2 - p3, p5 - p3)
        j4, a4 = _triad_metrics(p1 - p4, p3 - p4, p5 - p4)
        j5, a5 = _triad_metrics(p1 - p5, p4 - p5, p2 - p5)
        j6, a6 = _triad_metrics(p2 - p5, p1 - p5, p3 - p5)
        j7, a7 = _triad_metrics(p3 - p5, p2 - p5, p4 - p5)
        j8, a8 = _triad_metrics(p4 - p5, p3 - p5, p1 - p5)
        # An equilateral-edge square pyramid has ideal corner Jacobian 1 / sqrt(2) at both
        # base and apex triads.
        scale = T(sqrt(2.0))
        min_j = min(min(min(j1, j2), min(j3, j4)), min(min(j5, j6), min(j7, j8)))
        min_a = min(min(min(a1, a2), min(a3, a4)), min(min(a5, a6), min(a7, a8)))
        return clamp(scale * min_j, -one(T), one(T)), min_a
    elseif etype == CGNS_PENTA_6
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
            p6 = node_coord(zone, cn[off + 5])
        end
        j1, a1 = _triad_metrics(p2 - p1, p3 - p1, p4 - p1)
        j2, a2 = _triad_metrics(p3 - p2, p1 - p2, p5 - p2)
        j3, a3 = _triad_metrics(p1 - p3, p2 - p3, p6 - p3)
        j4, a4 = _triad_metrics(p6 - p4, p5 - p4, p1 - p4)
        j5, a5 = _triad_metrics(p4 - p5, p6 - p5, p2 - p5)
        j6, a6 = _triad_metrics(p5 - p6, p4 - p6, p3 - p6)
        # Ideal right equilateral prism has corner Jacobian sin(60 deg) = sqrt(3)/2.
        scale = T(2.0 / sqrt(3.0))
        min_j = min(min(min(j1, j2), min(j3, j4)), min(j5, j6))
        min_a = min(min(min(a1, a2), min(a3, a4)), min(a5, a6))
        return clamp(scale * min_j, -one(T), one(T)), min_a
    elseif etype == CGNS_HEXA_8
        @inbounds begin
            p1 = node_coord(zone, cn[off])
            p2 = node_coord(zone, cn[off + 1])
            p3 = node_coord(zone, cn[off + 2])
            p4 = node_coord(zone, cn[off + 3])
            p5 = node_coord(zone, cn[off + 4])
            p6 = node_coord(zone, cn[off + 5])
            p7 = node_coord(zone, cn[off + 6])
            p8 = node_coord(zone, cn[off + 7])
        end
        j1, a1 = _triad_metrics(p2 - p1, p4 - p1, p5 - p1)
        j2, a2 = _triad_metrics(p3 - p2, p1 - p2, p6 - p2)
        j3, a3 = _triad_metrics(p4 - p3, p2 - p3, p7 - p3)
        j4, a4 = _triad_metrics(p1 - p4, p3 - p4, p8 - p4)
        j5, a5 = _triad_metrics(p8 - p5, p6 - p5, p1 - p5)
        j6, a6 = _triad_metrics(p5 - p6, p7 - p6, p2 - p6)
        j7, a7 = _triad_metrics(p6 - p7, p8 - p7, p3 - p7)
        j8, a8 = _triad_metrics(p7 - p8, p5 - p8, p4 - p8)
        min_j = min(min(min(j1, j2), min(j3, j4)), min(min(j5, j6), min(j7, j8)))
        min_a = min(min(min(a1, a2), min(a3, a4)), min(min(a5, a6), min(a7, a8)))
        return min_j, min_a
    else
        throw(ArgumentError("Unsupported cell type $(Int(etype)) in `_cell_corner_stats`."))
    end
end

"""
    cell_scaled_jacobian(zone::UnstructuredZone{T}, c::Int) -> T

Compute the minimum normalized corner scaled Jacobian of cell `c` (clamped to `[-1, 1]`),
where `1.0` corresponds to an ideal regular element and negative values indicate inverted
corners.

# References
- Stimpson, C. J., Ernst, C. D., Knupp, P., Pébay, P. P., & Thompson, D. (2007),
  *The Verdict Geometric Quality Library*, Sandia Report SAND2007-1751.
"""
@inline function cell_scaled_jacobian(
        zone::UnstructuredZone{T}, c::Int
)::T where {T <: AbstractFloat}
    sj, _ = _cell_corner_stats(zone, c)
    return sj
end

"""
    cell_min_angle_deg(zone::UnstructuredZone{T}, c::Int) -> T

Compute the minimum corner orthogonality angle (in degrees) across all corners of cell `c`.
An ideal hexahedral corner evaluates to `90.0` degrees; negative values indicate inverted
corners.
"""
@inline function cell_min_angle_deg(
        zone::UnstructuredZone{T}, c::Int
)::T where {T <: AbstractFloat}
    _, angle_deg = _cell_corner_stats(zone, c)
    return angle_deg
end

"""
    ZoneQualityReport{T<:AbstractFloat}

Per-zone unstructured mesh quality summary holding element-wise arrays and aggregate counts.
`n_inverted` counts cells with non-positive signed volume (`vol <= 0`), while
`n_negative_jacobian` counts cells with any non-positive corner scaled Jacobian
(`sj <= 0`).
"""
struct ZoneQualityReport{T <: AbstractFloat}
    zone_name::String
    volumes::Vector{T}
    scaled_jacobians::Vector{T}
    min_angles_deg::Vector{T}
    min_volume::T
    min_scaled_jacobian::T
    min_angle_deg::T
    n_inverted::Int
    n_negative_jacobian::Int
end

"""
    is_valid_quality(report::ZoneQualityReport) -> Bool
    is_valid_quality(reports::AbstractVector{<:ZoneQualityReport}) -> Bool

Return `true` when every volume cell has strictly positive signed volume and strictly
positive corner scaled Jacobians (`n_inverted == 0 && n_negative_jacobian == 0`).
"""
@inline function is_valid_quality(report::ZoneQualityReport)::Bool
    return report.n_inverted == 0 && report.n_negative_jacobian == 0
end
is_valid_quality(reports::AbstractVector{<:ZoneQualityReport})::Bool = all(
    is_valid_quality, reports
)

"""
    compute_zone_quality(zone::UnstructuredZone{T}) -> ZoneQualityReport{T}

Evaluate `cell_volume`, `cell_scaled_jacobian`, and `cell_min_angle_deg` for every cell in
`zone`.
"""
function compute_zone_quality(zone::UnstructuredZone{T})::ZoneQualityReport{T} where {T}
    nc = n_cells(zone)
    vols = Vector{T}(undef, nc)
    sjs = Vector{T}(undef, nc)
    angs = Vector{T}(undef, nc)

    min_vol = nc > 0 ? typemax(T) : zero(T)
    min_sj = nc > 0 ? typemax(T) : zero(T)
    min_ang = nc > 0 ? typemax(T) : zero(T)
    n_inv = 0
    n_neg_sj = 0

    @inbounds for c in 1:nc
        v = cell_volume(zone, c)
        sj, ang = _cell_corner_stats(zone, c)
        vols[c] = v
        sjs[c] = sj
        angs[c] = ang
        min_vol = min(min_vol, v)
        min_sj = min(min_sj, sj)
        min_ang = min(min_ang, ang)
        if v <= zero(T)
            n_inv += 1
        end
        if sj <= zero(T)
            n_neg_sj += 1
        end
    end

    return ZoneQualityReport{T}(
        zone.name, vols, sjs, angs, min_vol, min_sj, min_ang, n_inv, n_neg_sj
    )
end

"""
    compute_mesh_quality(mesh::DeformableMesh{T}) -> Vector{ZoneQualityReport{T}}

Compute `ZoneQualityReport{T}` for every zone in `mesh`.
"""
function compute_mesh_quality(mesh::DeformableMesh{T}) where {T <: AbstractFloat}
    return ZoneQualityReport{T}[compute_zone_quality(z) for z in mesh.zones]
end

"""
    BaselineRepairReport{T <: AbstractFloat}

Summary returned by [`repair_baseline_mesh!`](@ref).
"""
struct BaselineRepairReport{T <: AbstractFloat}
    n_bad_cells_before::Int
    n_bad_cells_after::Int
    min_sj_before::T
    min_sj_after::T
    n_moved_verts::Int
    max_disp::T
    repaired::Bool
end

function _incident_min_sj(
        zone::UnstructuredZone{T}, inc::Vector{Int}
)::Tuple{T, Bool} where {T <: AbstractFloat}
    msj = typemax(T)
    all_pos_vol = true
    @inbounds for c in inc
        sj, _ = _cell_corner_stats(zone, c)
        sj < msj && (msj = sj)
        if cell_volume(zone, c) <= zero(T)
            all_pos_vol = false
        end
    end
    return msj, all_pos_vol
end

"""
    repair_baseline_mesh!(zone::UnstructuredZone{T}; max_iters=30, target_sj=T(0.02)) -> BaselineRepairReport{T}

Repair isolated non-positive baseline cells (`min_sj <= 0` or `cell_volume <= 0`) by
adjusting strictly interior vertices in the 1-ring of invalid cells while leaving all
boundary patch vertices untouched. Each accepted vertex move strictly improves the
worst corner scaled Jacobian over its incident cells and preserves strictly positive
signed cell volumes.
"""
function repair_baseline_mesh!(
        zone::UnstructuredZone{T};
        max_iters::Int = 30,
        target_sj::T = T(0.02)
)::BaselineRepairReport{T} where {T <: AbstractFloat}
    nv = n_nodes(zone)
    nc = n_cells(zone)
    if nc == 0 || nv == 0
        return BaselineRepairReport{T}(0, 0, zero(T), zero(T), 0, zero(T), true)
    end

    is_bnd = falses(nv)
    for (_, patch) in zone.patches
        @inbounds for v in patch.face_nodes
            1 <= v <= nv && (is_bnd[v] = true)
        end
    end

    v_cells = [Int[] for _ in 1:nv]
    bad_cells = Int[]
    min_sj_before = typemax(T)
    @inbounds for c in 1:nc
        for v in cell_vertices(zone, c)
            push!(v_cells[v], c)
        end
        sj, _ = _cell_corner_stats(zone, c)
        sj < min_sj_before && (min_sj_before = sj)
        if sj <= zero(T) || cell_volume(zone, c) <= zero(T)
            push!(bad_cells, c)
        end
    end
    n_bad_before = length(bad_cells)
    if n_bad_before == 0
        return BaselineRepairReport{T}(
            0, 0, min_sj_before, min_sj_before, 0, zero(T), true
        )
    end

    X0 = copy(zone.coords)
    cand_set = Set{Int}()
    for c in bad_cells
        for v in cell_vertices(zone, c)
            !is_bnd[v] && push!(cand_set, v)
        end
    end
    cands = sort!(collect(cand_set))
    v_nbrs = Dict{Int, Vector{Int}}()
    for v in cands
        ns = Set{Int}()
        for c in v_cells[v]
            for u in cell_vertices(zone, c)
                u != v && push!(ns, u)
            end
        end
        v_nbrs[v] = sort!(collect(ns))
    end

    X = zone.coords
    for _ in 1:max_iters
        still_bad = 0
        for c in bad_cells
            sj, _ = _cell_corner_stats(zone, c)
            if sj < target_sj || cell_volume(zone, c) <= zero(T)
                still_bad += 1
            end
        end
        still_bad == 0 && break

        any_improved = false
        for v in cands
            inc = v_cells[v]
            nbrs = v_nbrs[v]
            isempty(nbrs) && continue
            cur_sj, cur_pos_vol = _incident_min_sj(zone, inc)
            (cur_sj >= target_sj && cur_pos_vol) && continue

            p_cur = SVector{3, T}(X[1, v], X[2, v], X[3, v])
            p_avg = zero(SVector{3, T})
            h_scale = typemax(T)
            @inbounds for u in nbrs
                pu = SVector{3, T}(X[1, u], X[2, u], X[3, u])
                p_avg += pu
                d = norm(pu - p_cur)
                d > zero(T) && d < h_scale && (h_scale = d)
            end
            p_avg /= T(length(nbrs))
            if !isfinite(h_scale) || h_scale == typemax(T)
                h_scale = max(norm(p_avg - p_cur), T(1.0e-6))
            end

            best_sj = cur_sj
            best_vol_ok = cur_pos_vol
            best_p = p_cur

            # Try damped pull toward neighbor centroid.
            dc = p_avg - p_cur
            if norm(dc) > T(1.0e-30)
                for alpha in (T(0.5), T(0.25), T(0.1), T(0.05), T(0.01))
                    pt = p_cur + alpha * dc
                    X[1, v] = pt[1]
                    X[2, v] = pt[2]
                    X[3, v] = pt[3]
                    tsj, tvol = _incident_min_sj(zone, inc)
                    if (tvol && !best_vol_ok) || (tvol == best_vol_ok && tsj > best_sj)
                        best_sj = tsj
                        best_vol_ok = tvol
                        best_p = pt
                    end
                end
                X[1, v] = p_cur[1]
                X[2, v] = p_cur[2]
                X[3, v] = p_cur[3]
            end

            # Try central finite-difference ascent of the worst incident corner Jacobian.
            eps_fd = max(T(1.0e-5) * h_scale, T(1.0e-9))
            g = zero(SVector{3, T})
            gx = zero(T)
            gy = zero(T)
            gz = zero(T)
            for ax in 1:3
                X[ax, v] = p_cur[ax] + eps_fd
                sp, _ = _incident_min_sj(zone, inc)
                X[ax, v] = p_cur[ax] - eps_fd
                sm, _ = _incident_min_sj(zone, inc)
                X[ax, v] = p_cur[ax]
                da = (sp - sm) / (T(2) * eps_fd)
                ax == 1 && (gx = da)
                ax == 2 && (gy = da)
                ax == 3 && (gz = da)
            end
            g = SVector{3, T}(gx, gy, gz)
            gn = norm(g)
            if gn > T(1.0e-30)
                dir = g / gn
                for frac in (T(0.25), T(0.1), T(0.05), T(0.02), T(0.005), T(0.001))
                    pt = p_cur + (frac * h_scale) * dir
                    X[1, v] = pt[1]
                    X[2, v] = pt[2]
                    X[3, v] = pt[3]
                    tsj, tvol = _incident_min_sj(zone, inc)
                    if (tvol && !best_vol_ok) || (tvol == best_vol_ok && tsj > best_sj)
                        best_sj = tsj
                        best_vol_ok = tvol
                        best_p = pt
                    end
                end
            end

            if (best_vol_ok && !cur_pos_vol) ||
               (best_vol_ok == cur_pos_vol && best_sj > cur_sj + T(1.0e-12))
                X[1, v] = best_p[1]
                X[2, v] = best_p[2]
                X[3, v] = best_p[3]
                any_improved = true
            else
                X[1, v] = p_cur[1]
                X[2, v] = p_cur[2]
                X[3, v] = p_cur[3]
            end
        end
        any_improved || break
    end

    n_bad_after = 0
    min_sj_after = typemax(T)
    @inbounds for c in 1:nc
        sj, _ = _cell_corner_stats(zone, c)
        sj < min_sj_after && (min_sj_after = sj)
        if sj <= zero(T) || cell_volume(zone, c) <= zero(T)
            n_bad_after += 1
        end
    end
    n_moved = 0
    max_disp = zero(T)
    @inbounds for v in cands
        dx = X[1, v] - X0[1, v]
        dy = X[2, v] - X0[2, v]
        dz = X[3, v] - X0[3, v]
        d = sqrt(dx * dx + dy * dy + dz * dz)
        if d > zero(T)
            n_moved += 1
            d > max_disp && (max_disp = d)
        end
    end
    return BaselineRepairReport{T}(
        n_bad_before, n_bad_after, min_sj_before, min_sj_after,
        n_moved, max_disp, n_bad_after == 0
    )
end
