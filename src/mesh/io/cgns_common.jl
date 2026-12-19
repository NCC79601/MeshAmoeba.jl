const CGNS_NGON_N = UInt8(22)
const CGNS_NFACE_N = UInt8(23)

const _ADF_MAGIC_TAG = UInt8[0xc0, 0xa8, 0xa3, 0xa9]
const _ADF_HEADER_SIGNATURE = Vector{UInt8}(codeunits("ADF Database Version"))

function _is_adf_cgns(path::AbstractString)::Bool
    isfile(path) || return false
    HDF5.ishdf5(path) && return false
    bytes = open(path, "r") do io
        read(io, 64)
    end
    n_sig = length(_ADF_HEADER_SIGNATURE)
    length(bytes) >= n_sig || return false
    # Standard CGNS ADF v2.x files begin with the 4-byte binary tag (0xc0a8a3a9) followed
    # immediately by "ADF Database Version", while legacy variants omit the 4-byte prefix.
    if length(bytes) >= 4 + n_sig &&
       @view(bytes[1:4]) == _ADF_MAGIC_TAG &&
       @view(bytes[5:(4 + n_sig)]) == _ADF_HEADER_SIGNATURE
        return true
    end
    return @view(bytes[1:n_sig]) == _ADF_HEADER_SIGNATURE
end

function _run_cgnsconvert(flag::String, src::AbstractString, dst::AbstractString)
    err_buf = IOBuffer()
    exe = CGNS_jll.cgnsconvert()
    proc = run(
        ignorestatus(pipeline(`$exe $flag $src $dst`; stdout = err_buf, stderr = err_buf))
    )
    if !success(proc) || !isfile(dst)
        msg = strip(String(take!(err_buf)))
        error("`cgnsconvert $flag` failed for \"$src\": $msg")
    end
    return nothing
end

@inline function _read_cgns_label(obj)::String
    haskey(attrs(obj), "label") || return ""
    val = read_attribute(obj, "label")
    if val isa AbstractVector{UInt8} || val isa AbstractVector{Int8}
        bytes = reinterpret(UInt8, val)
        nul = findfirst(==(0x00), bytes)
        return String(nul === nothing ? bytes : bytes[1:(nul - 1)])
    end
    return string(val)
end

@inline function _read_cgns_string_data(group)::String
    raw = read(group[" data"])
    if raw isa AbstractVector{UInt8} || raw isa AbstractVector{Int8}
        bytes = reinterpret(UInt8, raw)
        nul = findfirst(==(0x00), bytes)
        return String(nul === nothing ? bytes : bytes[1:(nul - 1)])
    end
    return string(raw)
end

function _find_cgns_base_and_zones(file::HDF5.File)
    base_group = nothing
    for key in keys(file)
        child = file[key]
        if child isa HDF5.Group && _read_cgns_label(child) == "CGNSBase_t"
            base_group = child
            break
        end
    end
    base_group === nothing && error("No `CGNSBase_t` group found in CGNS file.")

    zones = Pair{String, HDF5.Group}[]
    for key in sort!(collect(keys(base_group)))
        child = base_group[key]
        if child isa HDF5.Group && _read_cgns_label(child) == "Zone_t"
            push!(zones, String(key) => child)
        end
    end
    isempty(zones) && error("No `Zone_t` group found in CGNS base.")
    return base_group, zones
end

function _find_grid_coordinates(zone::HDF5.Group)::HDF5.Group
    haskey(zone, "GridCoordinates") && return zone["GridCoordinates"]
    for key in keys(zone)
        child = zone[key]
        if child isa HDF5.Group && _read_cgns_label(child) == "GridCoordinates_t"
            return child
        end
    end
    error("No `GridCoordinates_t` group found in CGNS zone.")
end

function _find_zone_bc(zone::HDF5.Group)::Union{Nothing, HDF5.Group}
    haskey(zone, "ZoneBC") && return zone["ZoneBC"]
    for key in sort!(collect(keys(zone)))
        child = zone[key]
        if child isa HDF5.Group && _read_cgns_label(child) == "ZoneBC_t"
            return child
        end
    end
    return nothing
end
