using HDF5: HDF5, attrs, h5open

function _write_cgns_string_node(parent::HDF5.Group, name::String, label::String, val::String)
    g = HDF5.create_group(parent, name)
    attrs(g)["label"] = label
    bytes = Vector{UInt8}(codeunits(val))
    push!(bytes, 0x00)
    g[" data"] = bytes
    return g
end

function _write_cgns_int_node(
        parent::HDF5.Group, name::String, label::String, data::AbstractArray{<:Integer}
)
    g = HDF5.create_group(parent, name)
    attrs(g)["label"] = label
    g[" data"] = Int32.(data)
    return g
end

function _write_cgns_coord_node(
        parent::HDF5.Group, name::String, vals::AbstractVector{T}
) where {T <: AbstractFloat}
    g = HDF5.create_group(parent, name)
    attrs(g)["label"] = "DataArray_t"
    g[" data"] = Vector{T}(vals)
    return g
end

function _write_synthetic_unstructured_zone!(
        base::HDF5.Group,
        zname::String,
        coords::Matrix{Float64};
        coord_eltype::Type{T} = Float64,
        use_mixed_with_offsets::Bool = true,
        use_point_list::Bool = false
) where {T <: AbstractFloat}
    n_verts = size(coords, 2)
    # 1 hexahedron + 1 prism/wedge -> 2 volume cells (or single tet when n_verts == 4).
    if n_verts == 4
        n_vol = 1
        zone = HDF5.create_group(base, zname)
        attrs(zone)["label"] = "Zone_t"
        zone[" data"] = Int32[n_verts, n_vol, 0]
        _write_cgns_string_node(zone, "ZoneType", "ZoneType_t", "Unstructured")

        gc = HDF5.create_group(zone, "GridCoordinates")
        attrs(gc)["label"] = "GridCoordinates_t"
        _write_cgns_coord_node(gc, "CoordinateX", T.(coords[1, :]))
        _write_cgns_coord_node(gc, "CoordinateY", T.(coords[2, :]))
        _write_cgns_coord_node(gc, "CoordinateZ", T.(coords[3, :]))

        sec_v = _write_cgns_int_node(zone, "VolCells", "Elements_t", Int32[10, 0])
        _write_cgns_int_node(sec_v, "ElementRange", "IndexRange_t", Int32[1, 1])
        _write_cgns_int_node(sec_v, "ElementConnectivity", "DataArray_t", Int32[1, 2, 3, 4])

        sec_s = _write_cgns_int_node(zone, "SurfTris", "Elements_t", Int32[5, 0])
        _write_cgns_int_node(sec_s, "ElementRange", "IndexRange_t", Int32[2, 3])
        _write_cgns_int_node(
            sec_s, "ElementConnectivity", "DataArray_t", Int32[1, 2, 3, 1, 2, 4]
        )

        zbc = HDF5.create_group(zone, "ZoneBC")
        attrs(zbc)["label"] = "ZoneBC_t"
        bc1 = _write_cgns_string_node(zbc, "wall", "BC_t", "BCWall")
        _write_cgns_int_node(bc1, "PointRange", "IndexRange_t", Int32[2, 2])
        bc2 = _write_cgns_string_node(zbc, "farfield", "BC_t", "BCFarfield")
        _write_cgns_int_node(bc2, "PointList", "IndexArray_t", Int32[3])
        return zone
    end

    # 12-node mesh: 1 HEXA_8 (1..8) + 1 PENTA_6 (nodes 2,3,9, 6,7,10) + 1 PYRA_5 (9,10,7,3,11) + 1 TETRA_4 (1,2,9,12).
    n_vol = 4
    zone = HDF5.create_group(base, zname)
    attrs(zone)["label"] = "Zone_t"
    zone[" data"] = Int32[n_verts, n_vol, 0]
    _write_cgns_string_node(zone, "ZoneType", "ZoneType_t", "Unstructured")

    gc = HDF5.create_group(zone, "GridCoordinates")
    attrs(gc)["label"] = "GridCoordinates_t"
    _write_cgns_coord_node(gc, "CoordinateX", T.(coords[1, :]))
    _write_cgns_coord_node(gc, "CoordinateY", T.(coords[2, :]))
    _write_cgns_coord_node(gc, "CoordinateZ", T.(coords[3, :]))

    if use_mixed_with_offsets
        sec_v = _write_cgns_int_node(zone, "MixedVolume", "Elements_t", Int32[20, 0])
        _write_cgns_int_node(sec_v, "ElementRange", "IndexRange_t", Int32[1, 4])
        conn = Int32[
            17, 1, 2, 3, 4, 5, 6, 7, 8,
            14, 2, 9, 3, 6, 10, 7,
            12, 3, 9, 10, 7, 11,
            10, 1, 2, 9, 12
        ]
        offs = Int32[0, 9, 16, 22, 27]
        _write_cgns_int_node(sec_v, "ElementConnectivity", "DataArray_t", conn)
        _write_cgns_int_node(sec_v, "ElementStartOffset", "DataArray_t", offs)
    else
        s1 = _write_cgns_int_node(zone, "HexaSec", "Elements_t", Int32[17, 0])
        _write_cgns_int_node(s1, "ElementRange", "IndexRange_t", Int32[1, 1])
        _write_cgns_int_node(
            s1, "ElementConnectivity", "DataArray_t", Int32[1, 2, 3, 4, 5, 6, 7, 8]
        )
        s2 = _write_cgns_int_node(zone, "PentaSec", "Elements_t", Int32[14, 0])
        _write_cgns_int_node(s2, "ElementRange", "IndexRange_t", Int32[2, 2])
        _write_cgns_int_node(
            s2, "ElementConnectivity", "DataArray_t", Int32[2, 9, 3, 6, 10, 7]
        )
        s3 = _write_cgns_int_node(zone, "PyraSec", "Elements_t", Int32[12, 0])
        _write_cgns_int_node(s3, "ElementRange", "IndexRange_t", Int32[3, 3])
        _write_cgns_int_node(
            s3, "ElementConnectivity", "DataArray_t", Int32[3, 9, 10, 7, 11]
        )
        s4 = _write_cgns_int_node(zone, "TetSec", "Elements_t", Int32[10, 0])
        _write_cgns_int_node(s4, "ElementRange", "IndexRange_t", Int32[4, 4])
        _write_cgns_int_node(
            s4, "ElementConnectivity", "DataArray_t", Int32[1, 2, 9, 12]
        )
    end

    sec_q = _write_cgns_int_node(zone, "BoundaryQuads", "Elements_t", Int32[7, 0])
    _write_cgns_int_node(sec_q, "ElementRange", "IndexRange_t", Int32[5, 6])
    _write_cgns_int_node(
        sec_q, "ElementConnectivity", "DataArray_t", Int32[1, 4, 3, 2, 5, 6, 7, 8]
    )

    sec_t = _write_cgns_int_node(zone, "BoundaryTris", "Elements_t", Int32[5, 0])
    _write_cgns_int_node(sec_t, "ElementRange", "IndexRange_t", Int32[7, 8])
    _write_cgns_int_node(
        sec_t, "ElementConnectivity", "DataArray_t", Int32[2, 9, 3, 6, 7, 10]
    )

    zbc = HDF5.create_group(zone, "ZoneBC")
    attrs(zbc)["label"] = "ZoneBC_t"
    bc_hub = _write_cgns_string_node(zbc, "hub", "BC_t", "BCWall")
    _write_cgns_int_node(bc_hub, "PointRange", "IndexRange_t", Int32[5, 5])
    bc_shroud = _write_cgns_string_node(zbc, "shroud", "BC_t", "BCWall")
    _write_cgns_int_node(bc_shroud, "ElementRange", "IndexRange_t", Int32[6, 6])
    bc_blade = _write_cgns_string_node(zbc, "blade", "BC_t", "BCWall")
    if use_point_list
        _write_cgns_int_node(bc_blade, "PointList", "IndexArray_t", Int32[7, 8])
    else
        _write_cgns_int_node(bc_blade, "ElementList", "IndexArray_t", Int32[7, 8])
    end

    # Extra user/solver metadata group that lossless overwrite must preserve untouched.
    extra = HDF5.create_group(zone, "UserDefinedData")
    attrs(extra)["label"] = "UserDefinedData_t"
    attrs(extra)["tag"] = "preserve_me"
    extra["marker"] = Int32[42, 99]
    return zone
end

function _sample_12node_coords(shift_x::Float64 = 0.0)::Matrix{Float64}
    c = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0 2.0 2.0 2.0 0.5;
         0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.5 0.5 0.5 -1.0;
         0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0 0.0 1.0 0.5 0.0]
    c[1, :] .+= shift_x
    return c
end

function create_synthetic_single_zone_cgns(
        path::AbstractString;
        coord_eltype::Type{T} = Float64,
        use_mixed_with_offsets::Bool = true,
        use_point_list::Bool = false
) where {T <: AbstractFloat}
    h5open(path, "w") do file
        base = HDF5.create_group(file, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        base[" data"] = Int32[3, 3]
        _write_synthetic_unstructured_zone!(
            base,
            "FlowDomain",
            _sample_12node_coords();
            coord_eltype = coord_eltype,
            use_mixed_with_offsets = use_mixed_with_offsets,
            use_point_list = use_point_list
        )
    end
    return path
end

function create_synthetic_multizone_cgns(path::AbstractString)
    h5open(path, "w") do file
        base = HDF5.create_group(file, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        base[" data"] = Int32[3, 3]
        _write_synthetic_unstructured_zone!(
            base,
            "Rotor",
            _sample_12node_coords(0.0);
            coord_eltype = Float64,
            use_mixed_with_offsets = true,
            use_point_list = true
        )
        _write_synthetic_unstructured_zone!(
            base,
            "Stator",
            _sample_12node_coords(10.0);
            coord_eltype = Float32,
            use_mixed_with_offsets = false,
            use_point_list = false
        )
    end
    return path
end

function create_synthetic_structured_cgns(path::AbstractString)
    h5open(path, "w") do file
        base = HDF5.create_group(file, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        base[" data"] = Int32[3, 3]
        zone = HDF5.create_group(base, "Block1")
        attrs(zone)["label"] = "Zone_t"
        zone[" data"] = Int32[2, 2, 2, 1, 1, 1, 0, 0, 0]
        _write_cgns_string_node(zone, "ZoneType", "ZoneType_t", "Structured")
    end
    return path
end
