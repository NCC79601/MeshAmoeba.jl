function _with_hdf5_cgns(f::Function, path::AbstractString)
    if HDF5.ishdf5(path)
        return h5open(f, path, "r")
    elseif _is_adf_cgns(path)
        return mktempdir() do tmpdir
            tmp_h5 = joinpath(tmpdir, "converted.cgns")
            _run_cgnsconvert("-h", path, tmp_h5)
            return h5open(f, tmp_h5, "r")
        end
    else
        error("File \"$path\" is neither a valid HDF5 nor ADF CGNS file.")
    end
end

function _polyhedral_error(code::UInt8)
    cname = code == CGNS_NGON_N ? "NGON_n" : "NFACE_n"
    error(
        "Unsupported polyhedral/polygonal CGNS Elements_t type code $(Int(code)) ($cname). " *
        "Only standard conformal 3D elements (TETRA_4, PYRA_5, PENTA_6, HEXA_8) and surface " *
        "faces (TRI_3, QUAD_4) are supported; re-export the mesh without general polyhedral cells."
    )
end

function _is_valid_mixed_offsets(
        offsets::AbstractVector{Int}, n_elems::Int, conn_len::Int
)::Bool
    n_elems > 0 || return false
    m = length(offsets)
    (m == n_elems + 1 || m == n_elems) || return false
    @inbounds offsets[1] == 0 || return false
    @inbounds for k in 2:m
        offsets[k] > offsets[k - 1] || return false
    end
    @inbounds if m == n_elems + 1
        offsets[m] == conn_len || return false
    else
        offsets[m] < conn_len || return false
    end
    return true
end

function _assert_conformal_zone(zone::UnstructuredZone)
    rep = validate_zone_topology(zone; check_nonconformal = true)
    if !rep.is_conformal
        pair_str = isempty(rep.nonconformal_patch_pairs) ? "none" :
                   join(["($(p[1]), $(p[2]))" for p in rep.nonconformal_patch_pairs], ", ")
        mixed_str = isempty(rep.mixed_interface_patches) ? "none" :
                    join(rep.mixed_interface_patches, ", ")
        error(
            "Non-conformal mesh topology detected in zone \"$(zone.name)\": " *
            "non-manifold faces = $(rep.n_nonmanifold_faces), " *
            "orphan patch faces = $(rep.n_orphan_patch_faces), " *
            "non-conformal slit faces = $(rep.n_nonconformal_faces), " *
            "mixed interface patches = [$mixed_str], " *
            "patch pairs = [$pair_str]. Export a conformal mesh or pass `check_conformal = false` to inspect."
        )
    end
    return nothing
end

@inline function _is_volume_element(etype::UInt8)::Bool
    return etype in (CGNS_TETRA_4, CGNS_PYRA_5, CGNS_PENTA_6, CGNS_HEXA_8)
end

@inline function _is_surface_element(etype::UInt8)::Bool
    return etype in (CGNS_TRI_3, CGNS_QUAD_4)
end

@inline function _auxiliary_num_nodes(etype::UInt8)::Int
    etype == UInt8(2) && return 1  # NODE
    etype == UInt8(3) && return 2  # BAR_2
    return 0
end

@inline function _check_mixed_offset_stride(
        start_offsets::Vector{Int}, k::Int, stride::Int
)
    if k < length(start_offsets)
        actual = start_offsets[k + 1] - start_offsets[k]
        actual == stride || error(
            "MIXED section ElementStartOffset stride mismatch at element $k: " *
            "expected $stride, got $actual."
        )
    end
    return nothing
end

function _parse_element_section!(
        cell_types::Vector{UInt8},
        cell_nodes::Vector{Int},
        cell_offsets::Vector{Int},
        face_map::Dict{Int, Tuple{UInt8, NTuple{4, Int}}},
        sec_group::HDF5.Group
)
    sec_meta = read(sec_group[" data"])
    etype = UInt8(sec_meta[1])
    erange = Int.(vec(read(sec_group["ElementRange"][" data"])))
    length(erange) == 2 && erange[1] <= erange[2] ||
        error("Invalid ElementRange $(erange) in Elements_t section.")
    e_start, e_end = erange[1], erange[2]
    conn = Int.(vec(read(sec_group["ElementConnectivity"][" data"])))

    if etype == CGNS_MIXED
        n_elems = e_end - e_start + 1
        has_offsets = haskey(sec_group, "ElementStartOffset")
        start_offsets = has_offsets ?
                        Int.(vec(read(sec_group["ElementStartOffset"][" data"]))) : Int[]
        use_offsets = has_offsets &&
                      _is_valid_mixed_offsets(start_offsets, n_elems, length(conn))
        idx = 1
        for (k, eid) in enumerate(e_start:e_end)
            pos = use_offsets ? (start_offsets[k] + 1) : idx
            1 <= pos <= length(conn) || error(
                "MIXED section ElementConnectivity truncated at element $k (position $pos of $(length(conn)))."
            )
            raw_code = conn[pos]
            (0 <= raw_code <= 255) || error(
                "Invalid element type code $raw_code in MIXED section at element $k (position $pos)."
            )
            elem_code = UInt8(raw_code)
            aux_nv = _auxiliary_num_nodes(elem_code)
            if aux_nv > 0
                pos + aux_nv <= length(conn) || error(
                    "MIXED section ElementConnectivity truncated reading auxiliary element $k."
                )
                use_offsets && _check_mixed_offset_stride(start_offsets, k, 1 + aux_nv)
                idx = pos + 1 + aux_nv
                continue
            end
            if elem_code == CGNS_NGON_N || elem_code == CGNS_NFACE_N
                _polyhedral_error(elem_code)
            end
            nv = cgns_num_nodes(elem_code)
            pos + nv <= length(conn) || error(
                "MIXED section ElementConnectivity truncated at element $k (need $nv vertices)."
            )
            use_offsets && _check_mixed_offset_stride(start_offsets, k, 1 + nv)
            if _is_volume_element(elem_code)
                push!(cell_types, elem_code)
                for j in 1:nv
                    push!(cell_nodes, conn[pos + j])
                end
                push!(cell_offsets, length(cell_nodes) + 1)
            elseif _is_surface_element(elem_code)
                v4 = nv == 4 ? conn[pos + 4] : 0
                face_map[eid] = (
                    elem_code, (conn[pos + 1], conn[pos + 2], conn[pos + 3], v4))
            else
                error("Unsupported element code $(Int(elem_code)) inside MIXED section.")
            end
            idx = pos + 1 + nv
        end
        use_offsets || idx - 1 == length(conn) ||
            error(
                "MIXED section ElementConnectivity length mismatch: decoded $(idx - 1) entries, file has $(length(conn))."
            )
    elseif _auxiliary_num_nodes(etype) > 0
        # Skip auxiliary 0D/1D sections (NODE, BAR_2) cleanly.
        return nothing
    elseif _is_volume_element(etype)
        nv = cgns_num_nodes(etype)
        n_elems = e_end - e_start + 1
        length(conn) == n_elems * nv ||
            error("ElementConnectivity length mismatch for volume section.")
        sizehint!(cell_types, length(cell_types) + n_elems)
        sizehint!(cell_nodes, length(cell_nodes) + length(conn))
        sizehint!(cell_offsets, length(cell_offsets) + n_elems)
        idx = 1
        for _ in 1:n_elems
            push!(cell_types, etype)
            for j in 0:(nv - 1)
                push!(cell_nodes, conn[idx + j])
            end
            push!(cell_offsets, length(cell_nodes) + 1)
            idx += nv
        end
    elseif _is_surface_element(etype)
        nv = cgns_num_nodes(etype)
        n_elems = e_end - e_start + 1
        length(conn) == n_elems * nv ||
            error("ElementConnectivity length mismatch for surface section.")
        idx = 1
        for eid in e_start:e_end
            v4 = nv == 4 ? conn[idx + 3] : 0
            face_map[eid] = (etype, (conn[idx], conn[idx + 1], conn[idx + 2], v4))
            idx += nv
        end
    elseif etype == CGNS_NGON_N || etype == CGNS_NFACE_N
        _polyhedral_error(etype)
    else
        error("Unsupported CGNS Elements_t type code $(Int(etype)).")
    end
    return nothing
end

function _build_patch_from_eids(
        patch_name::String,
        eids::AbstractVector{Int},
        face_map::Dict{Int, Tuple{UInt8, NTuple{4, Int}}}
)::BoundaryPatch
    ftypes = Vector{UInt8}(undef, length(eids))
    fnodes = Int[]
    foffsets = Vector{Int}(undef, length(eids) + 1)
    sizehint!(fnodes, 3 * length(eids))
    foffsets[1] = 1
    for (i, eid) in enumerate(eids)
        haskey(face_map, eid) ||
            error("Boundary patch \"$patch_name\" references missing surface element $eid.")
        etype, verts = face_map[eid]
        nv = cgns_num_nodes(etype)
        ftypes[i] = etype
        for k in 1:nv
            push!(fnodes, verts[k])
        end
        foffsets[i + 1] = length(fnodes) + 1
    end
    return BoundaryPatch(patch_name, ftypes, fnodes, foffsets)
end

function _read_cgns_zone(
        zname::String,
        zone::HDF5.Group;
        unit_scale::Float64 = 1.0
)::UnstructuredZone{Float64}
    zone_type = haskey(zone, "ZoneType") ? _read_cgns_string_data(zone["ZoneType"]) : ""
    if !isempty(zone_type) && zone_type != "Unstructured"
        error("Only Unstructured CGNS zones are supported, got \"$zone_type\" in zone \"$zname\".")
    end

    zone_dims = Int.(vec(read(zone[" data"])))
    n_verts = zone_dims[1]
    n_vol_expected = zone_dims[2]

    gc = _find_grid_coordinates(zone)
    cx = Float64.(vec(read(gc["CoordinateX"][" data"])))
    cy = Float64.(vec(read(gc["CoordinateY"][" data"])))
    cz = Float64.(vec(read(gc["CoordinateZ"][" data"])))
    length(cx) == n_verts || error("CoordinateX length $(length(cx)) != $n_verts.")
    length(cy) == n_verts || error("CoordinateY length $(length(cy)) != $n_verts.")
    length(cz) == n_verts || error("CoordinateZ length $(length(cz)) != $n_verts.")

    coords = Matrix{Float64}(undef, 3, n_verts)
    @inbounds for i in 1:n_verts
        coords[1, i] = cx[i] * unit_scale
        coords[2, i] = cy[i] * unit_scale
        coords[3, i] = cz[i] * unit_scale
    end

    cell_types = UInt8[]
    cell_nodes = Int[]
    cell_offsets = Int[1]
    face_map = Dict{Int, Tuple{UInt8, NTuple{4, Int}}}()
    surface_sections = Tuple{String, UnitRange{Int}}[]

    for key in sort!(collect(keys(zone)))
        child = zone[key]
        if child isa HDF5.Group && _read_cgns_label(child) == "Elements_t"
            _parse_element_section!(cell_types, cell_nodes, cell_offsets, face_map, child)
            sec_meta = read(child[" data"])
            etype = UInt8(sec_meta[1])
            if _is_surface_element(etype)
                er = Int.(vec(read(child["ElementRange"][" data"])))
                push!(surface_sections, (String(key), er[1]:er[2]))
            end
        end
    end

    length(cell_types) == n_vol_expected || error(
        "Read $(length(cell_types)) volume cells in zone \"$zname\", expected $n_vol_expected from Zone_t."
    )

    patches = Dict{String, BoundaryPatch}()
    zbc = _find_zone_bc(zone)
    if zbc !== nothing
        for key in sort!(collect(keys(zbc)))
            bc_grp = zbc[key]
            bc_grp isa HDF5.Group || continue
            _read_cgns_label(bc_grp) == "BC_t" || continue
            if haskey(bc_grp, "GridLocation")
                gloc = _read_cgns_string_data(bc_grp["GridLocation"])
                gloc == "FaceCenter" || error(
                    "BC_t \"$key\" in zone \"$zname\" has unsupported GridLocation \"$gloc\" (expected \"FaceCenter\")."
                )
            end
            eids = if haskey(bc_grp, "PointRange")
                pr = Int.(vec(read(bc_grp["PointRange"][" data"])))
                length(pr) == 2 && pr[1] <= pr[2] ||
                    error("Invalid PointRange $(pr) in BC_t \"$key\".")
                collect(pr[1]:pr[2])
            elseif haskey(bc_grp, "ElementRange")
                er = Int.(vec(read(bc_grp["ElementRange"][" data"])))
                length(er) == 2 && er[1] <= er[2] ||
                    error("Invalid ElementRange $(er) in BC_t \"$key\".")
                collect(er[1]:er[2])
            elseif haskey(bc_grp, "PointList")
                Int.(vec(read(bc_grp["PointList"][" data"])))
            elseif haskey(bc_grp, "ElementList")
                Int.(vec(read(bc_grp["ElementList"][" data"])))
            else
                error(
                    "BC_t \"$key\" in zone \"$zname\" has no PointRange/ElementRange/PointList."
                )
            end
            pname = String(key)
            patches[pname] = _build_patch_from_eids(pname, eids, face_map)
        end
    else
        if isempty(surface_sections) && !isempty(face_map)
            @warn "Zone \"$zname\" has no ZoneBC group and surface faces inside a MIXED section; no patches constructed."
        end
        for (pname, erange) in surface_sections
            patches[pname] = _build_patch_from_eids(pname, collect(erange), face_map)
        end
    end

    return UnstructuredZone{Float64}(
        zname, coords, cell_types, cell_nodes, cell_offsets, patches
    )
end

"""
    read_zone(::CGNSReader, path::AbstractString; zone_name="", unit_scale=1.0, check_conformal=true) -> UnstructuredZone{Float64}

Read a single unstructured zone from HDF5 or ADF `.cgns` file `path`. When `zone_name` is
empty, the file must contain exactly one `Zone_t`. When `check_conformal` is `true`,
validates zone topology via [`validate_zone_topology`](@ref) and rejects non-manifold,
orphan-patch, or zero-gap non-conformal interfaces.
"""
function read_zone(
        ::CGNSReader,
        path::AbstractString;
        zone_name::AbstractString = "",
        unit_scale::Float64 = 1.0,
        check_conformal::Bool = true
)::UnstructuredZone{Float64}
    isfile(path) || throw(SystemError("Mesh file not found: $path", 2))
    unit_scale > 0 || throw(ArgumentError("`unit_scale` must be > 0."))
    return _with_hdf5_cgns(path) do file
        _, zone_pairs = _find_cgns_base_and_zones(file)
        target_name, target_grp = if isempty(zone_name)
            length(zone_pairs) == 1 || error(
                "CGNS file contains $(length(zone_pairs)) zones ($(join(first.(zone_pairs), ", "))); specify `zone_name`."
            )
            only(zone_pairs)
        else
            idx = findfirst(p -> first(p) == zone_name, zone_pairs)
            idx === nothing && error(
                "Zone \"$zone_name\" not found in CGNS file (available: $(join(first.(zone_pairs), ", ")))."
            )
            zone_pairs[idx]
        end
        zone = _read_cgns_zone(target_name, target_grp; unit_scale = unit_scale)
        check_conformal && _assert_conformal_zone(zone)
        return zone
    end
end

"""
    read_mesh(::CGNSReader, path::AbstractString; unit_scale=1.0, check_conformal=true) -> DeformableMesh{Float64}

Read all unstructured `Zone_t`s from HDF5 or ADF `.cgns` file `path` into a
`DeformableMesh{Float64}`. When `check_conformal` is `true`, validates each zone via
[`validate_zone_topology`](@ref).
"""
function read_mesh(
        ::CGNSReader,
        path::AbstractString;
        unit_scale::Float64 = 1.0,
        check_conformal::Bool = true
)::DeformableMesh{Float64}
    isfile(path) || throw(SystemError("Mesh file not found: $path", 2))
    unit_scale > 0 || throw(ArgumentError("`unit_scale` must be > 0."))
    return _with_hdf5_cgns(path) do file
        _, zone_pairs = _find_cgns_base_and_zones(file)
        zones = UnstructuredZone{Float64}[]
        sizehint!(zones, length(zone_pairs))
        for (zname, zgrp) in zone_pairs
            zone = _read_cgns_zone(zname, zgrp; unit_scale = unit_scale)
            check_conformal && _assert_conformal_zone(zone)
            push!(zones, zone)
        end
        return DeformableMesh{Float64}(zones)
    end
end
