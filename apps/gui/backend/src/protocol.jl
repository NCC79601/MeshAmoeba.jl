const MAGIC_MAG1::UInt32 = 0x4D414731 # "MAG1"
const MAGIC_MAG2::UInt32 = 0x4D414732 # "MAG2"
const MAGIC_MAG3::UInt32 = 0x4D414733 # "MAG3"

@inline _pad4(n::Int)::Int = (4 - (n % 4)) % 4

function _write_u32_le!(io::IOBuffer, val::UInt32)
    write(io, htol(val))
    return nothing
end

function _write_f32_le_vec!(io::IOBuffer, verts::Matrix{Float64})
    @inbounds for j in axes(verts, 2)
        write(io, htol(Float32(verts[1, j])))
        write(io, htol(Float32(verts[2, j])))
        write(io, htol(Float32(verts[3, j])))
    end
    return nothing
end

function _write_u32_le_tris!(io::IOBuffer, tris::Matrix{Int})
    @inbounds for f in axes(tris, 2)
        write(io, htol(UInt32(tris[1, f] - 1)))
        write(io, htol(UInt32(tris[2, f] - 1)))
        write(io, htol(UInt32(tris[3, f] - 1)))
    end
    return nothing
end

function _write_u32_le_edges!(io::IOBuffer, edges::Matrix{Int})
    @inbounds for e in axes(edges, 2)
        write(io, htol(UInt32(edges[1, e] - 1)))
        write(io, htol(UInt32(edges[2, e] - 1)))
    end
    return nothing
end

function _build_aligned_header(magic::UInt32, build_json::Function)
    json_bytes = Vector{UInt8}()
    payload_offset = 0
    for _ in 1:6
        json_str = JSON3.write(build_json(payload_offset))
        json_bytes = Vector{UInt8}(codeunits(json_str))
        next_offset = 8 + length(json_bytes) + _pad4(length(json_bytes))
        if next_offset == payload_offset
            break
        end
        payload_offset = next_offset
    end
    # Final safety pass if byte_offset digit count changed on iteration 6.
    final_str = JSON3.write(build_json(payload_offset))
    json_bytes = Vector{UInt8}(codeunits(final_str))
    pad = _pad4(length(json_bytes))
    io = IOBuffer()
    _write_u32_le!(io, magic)
    _write_u32_le!(io, UInt32(length(json_bytes)))
    write(io, json_bytes)
    for _ in 1:pad
        write(io, UInt8(0))
    end
    return io, payload_offset
end

"""
    pack_mag1_frame(seq, eval_ms, alpha, cp_coords, constraints, any_violated, zone_verts) -> Vector{UInt8}

Encode a live deformation update into a single Little-Endian `MAG1` binary WebSocket frame.
Layout: `UInt32(0x4D414731)`, `UInt32(json_len)`, UTF-8 JSON header, 4-byte zero padding,
and tightly packed `Float32` LE `[x1, y1, z1, ...]` surface coordinates per zone.
"""
function pack_mag1_frame(
        seq::Int,
        eval_ms::Float64,
        alpha::Vector{Float64},
        cp_coords::Vector{Vector{Float64}},
        constraints::Vector{Dict{String, Any}},
        any_violated::Bool,
        zone_verts::Vector{Matrix{Float64}};
        constraints_stale::Bool = false,
        cp_block_coords = nothing,
        volume_stale::Bool = false
)::Vector{UInt8}
    io, _ = _build_aligned_header(MAGIC_MAG1,
        base_off -> begin
            zones = Vector{Dict{String, Any}}(undef, length(zone_verts))
            off = base_off
            for (iz, vmat) in enumerate(zone_verts)
                nv = size(vmat, 2)
                zones[iz] = Dict{String, Any}(
                    "zone_index" => iz,
                    "n_verts" => nv,
                    "byte_offset" => off
                )
                off += nv * 3 * 4
            end
            hdr = Dict{String, Any}(
                "seq" => seq,
                "eval_ms" => eval_ms,
                "alpha" => alpha,
                "cp_coords" => cp_coords,
                "constraints" => constraints,
                "any_violated" => any_violated,
                "constraints_stale" => constraints_stale,
                "zones" => zones
            )
            if cp_block_coords !== nothing
                hdr["cp_block_coords"] = cp_block_coords
            end
            hdr["volume_stale"] = volume_stale
            hdr
        end)
    for vmat in zone_verts
        _write_f32_le_vec!(io, vmat)
    end
    return take!(io)
end

"""
    pack_mag2_surface(zones) -> Vector{UInt8}

Encode baseline triangulated zone surfaces, unsplit boundary edges, and patch ranges into
a Little-Endian `MAG2` binary payload (`UInt32(0x4D414732)` header + aligned `Float32`
vertices + 0-based `UInt32` triangle indices + 0-based `UInt32` edge vertex pairs).
"""
function pack_mag2_surface(zones)::Vector{UInt8}
    io, _ = _build_aligned_header(MAGIC_MAG2,
        base_off -> begin
            zlist = Vector{Dict{String, Any}}(undef, length(zones))
            off = base_off
            for (iz, zc) in enumerate(zones)
                vmat = hasproperty(zc, :verts0) ? zc.verts0 : zc.verts
                nv = size(vmat, 2)
                nt = size(zc.tris, 2)
                edges = hasproperty(zc, :edges) ? zc.edges : zeros(Int, 2, 0)
                ne = size(edges, 2)
                fedges = hasproperty(zc, :feature_edges) ? zc.feature_edges :
                         zeros(Int, 2, 0)
                nfe = size(fedges, 2)
                v_off = off
                off += nv * 3 * 4
                t_off = off
                off += nt * 3 * 4
                e_off = off
                off += ne * 2 * 4
                fe_off = off
                off += nfe * 2 * 4
                zlist[iz] = Dict{String, Any}(
                    "zone_index" => iz,
                    "name" => zc.name,
                    "n_verts" => nv,
                    "n_tris" => nt,
                    "n_edges" => ne,
                    "n_feature_edges" => nfe,
                    "verts_byte_offset" => v_off,
                    "tris_byte_offset" => t_off,
                    "edges_byte_offset" => e_off,
                    "feature_edges_byte_offset" => fe_off,
                    "patches" => zc.patches
                )
            end
            Dict{String, Any}("zones" => zlist)
        end)
    for zc in zones
        vmat = hasproperty(zc, :verts0) ? zc.verts0 : zc.verts
        _write_f32_le_vec!(io, vmat)
        _write_u32_le_tris!(io, zc.tris)
        if hasproperty(zc, :edges)
            _write_u32_le_edges!(io, zc.edges)
        end
        if hasproperty(zc, :feature_edges)
            _write_u32_le_edges!(io, zc.feature_edges)
        end
    end
    return take!(io)
end

"""
    pack_mag3_obstacle(name, mode, verts, tris) -> Vector{UInt8}

Encode a triangulated obstacle STL mesh into a Little-Endian `MAG3` binary payload
(`UInt32(0x4D414733)` header + aligned `Float32` vertices + 0-based `UInt32` indices).
"""
function pack_mag3_obstacle(
        name::AbstractString,
        mode::AbstractString,
        verts::Matrix{Float64},
        tris::Matrix{Int}
)::Vector{UInt8}
    nv = size(verts, 2)
    nt = size(tris, 2)
    io, _ = _build_aligned_header(MAGIC_MAG3,
        base_off -> begin
            v_off = base_off
            t_off = base_off + nv * 3 * 4
            Dict{String, Any}(
                "name" => String(name),
                "mode" => String(mode),
                "n_verts" => nv,
                "n_tris" => nt,
                "verts_byte_offset" => v_off,
                "tris_byte_offset" => t_off
            )
        end)
    _write_f32_le_vec!(io, verts)
    _write_u32_le_tris!(io, tris)
    return take!(io)
end

"""
    unpack_mag_frame(bytes::Vector{UInt8}) -> (magic::UInt32, header::Dict{String, Any}, payload_offset::Int)

Parse the magic tag, UTF-8 JSON header, and 4-byte-aligned binary payload offset of any
`MAG1`, `MAG2`, or `MAG3` frame. Used by tests and diagnostics.
"""
function unpack_mag_frame(bytes::Vector{UInt8})
    length(bytes) >= 8 || throw(ArgumentError("Binary frame shorter than 8-byte header."))
    io = IOBuffer(bytes)
    magic = ltoh(read(io, UInt32))
    json_len = Int(ltoh(read(io, UInt32)))
    pad = _pad4(json_len)
    payload_offset = 8 + json_len + pad
    length(bytes) >= payload_offset ||
        throw(ArgumentError("Binary frame truncated before end of padded header."))
    json_str = String(bytes[9:(8 + json_len)])
    header = JSON3.read(json_str, Dict{String, Any})
    return magic, header, payload_offset
end
