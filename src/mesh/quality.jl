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
(`sj <= 0`) as a diagnostic warning indicator.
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

Return `true` when no volume cell is inverted (`n_inverted == 0`). Negative corner scaled
Jacobians with strictly positive cell volume are treated as diagnostic warnings rather than
hard validity failures.
"""
@inline is_valid_quality(report::ZoneQualityReport)::Bool = report.n_inverted == 0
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
