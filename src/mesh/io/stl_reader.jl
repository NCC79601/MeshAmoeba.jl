const _STL_HEADER_BYTES = 80
const _STL_RECORD_BYTES = 50

@inline _norm_zero(x::Float64)::Float64 = x == 0.0 ? 0.0 : x
@inline _d2_3(p::NTuple{3, Float64}, q::NTuple{3, Float64}) = (p[1] - q[1])^2 +
                                                              (p[2] - q[2])^2 +
                                                              (p[3] - q[3])^2

function _parse_binary_stl(data::Vector{UInt8}, n_tris::Int, path::AbstractString)
    n_tris > 0 || throw(ArgumentError("Binary STL file contains 0 triangles: $path"))
    raw = Vector{NTuple{3, Float64}}(undef, 3 * n_tris)
    @inbounds for f in 1:n_tris
        base = 84 + (f - 1) * _STL_RECORD_BYTES + 12
        for v in 1:3
            off = base + (v - 1) * 12
            x = Float64(ltoh(reinterpret(Float32, @view(data[(off + 1):(off + 4)]))[1]))
            y = Float64(ltoh(reinterpret(Float32, @view(data[(off + 5):(off + 8)]))[1]))
            z = Float64(ltoh(reinterpret(Float32, @view(data[(off + 9):(off + 12)]))[1]))
            (isfinite(x) && isfinite(y) && isfinite(z)) || throw(
                ArgumentError("Non-finite vertex in binary STL facet $f: $path")
            )
            raw[3 * (f - 1) + v] = (_norm_zero(x), _norm_zero(y), _norm_zero(z))
        end
    end
    return raw
end

function _parse_ascii_stl(data::Vector{UInt8}, path::AbstractString)
    text = String(copy(data))
    isvalid(text) || throw(
        ArgumentError("Truncated binary STL or invalid UTF-8 in ASCII STL: $path")
    )
    raw = NTuple{3, Float64}[]
    in_facet = false
    n_vf = 0
    for (lineno, raw_line) in enumerate(eachline(IOBuffer(text)))
        line = strip(raw_line)
        isempty(line) && continue
        toks = split(line)
        head = lowercase(toks[1])
        if head == "facet"
            in_facet && throw(ArgumentError("Nested `facet` at line $lineno: $path"))
            in_facet, n_vf = true, 0
        elseif head == "vertex"
            in_facet || throw(ArgumentError("Stray `vertex` at line $lineno: $path"))
            length(toks) == 4 ||
                throw(ArgumentError("Malformed `vertex` at line $lineno: $path"))
            x, y, z = tryparse(Float64, toks[2]), tryparse(Float64, toks[3]),
            tryparse(Float64, toks[4])
            (x !== nothing && y !== nothing && z !== nothing &&
             isfinite(x) && isfinite(y) && isfinite(z)) ||
                throw(ArgumentError("Invalid float at line $lineno: $path"))
            push!(raw, (_norm_zero(x), _norm_zero(y), _norm_zero(z)))
            n_vf += 1
        elseif head == "endfacet"
            in_facet || throw(ArgumentError("Unmatched `endfacet` at line $lineno: $path"))
            n_vf == 3 || throw(
                ArgumentError("Facet at line $lineno has $n_vf vertices (expected 3): $path")
            )
            in_facet = false
        end
    end
    in_facet && throw(ArgumentError("Unclosed `facet` in ASCII STL: $path"))
    !isempty(raw) || throw(ArgumentError("ASCII STL file contains 0 triangles: $path"))
    return raw
end

function _find_or_insert_welded!(
        verts::Vector{NTuple{3, Float64}}, grid::Dict{NTuple{3, Int64}, Vector{Int}},
        p::NTuple{3, Float64}, h::Float64, tol_sq::Float64, can_hash::Bool
)::Int
    best_id, best_d2 = 0, Inf
    if can_hash
        cx, cy, cz = floor(Int64, p[1] / h), floor(Int64, p[2] / h), floor(Int64, p[3] / h)
        @inbounds for dz in Int64(-1):Int64(1), dy in Int64(-1):Int64(1),
            dx in Int64(-1):Int64(1)
            bucket = get(grid, (cx + dx, cy + dy, cz + dz), nothing)
            bucket === nothing && continue
            for vid in bucket
                d2 = _d2_3(p, verts[vid])
                if d2 <= tol_sq && d2 < best_d2
                    best_d2, best_id = d2, vid
                end
            end
        end
        if best_id == 0
            push!(verts, p)
            best_id = length(verts)
            push!(get!(grid, (cx, cy, cz)) do
                    Int[]
                end, best_id)
        end
    else
        @inbounds for vid in eachindex(verts)
            d2 = _d2_3(p, verts[vid])
            if d2 <= tol_sq && d2 < best_d2
                best_d2, best_id = d2, vid
            end
        end
        if best_id == 0
            push!(verts, p)
            best_id = length(verts)
        end
    end
    return best_id
end

function _weld_stl_vertices(
        raw::Vector{NTuple{3, Float64}}, weld_tol::Float64
)::Tuple{Matrix{Float64}, Matrix{Int}}
    n_raw = length(raw)
    n_tris = div(n_raw, 3)
    tris = Matrix{Int}(undef, 3, n_tris)
    verts = NTuple{3, Float64}[]
    sizehint!(verts, div(n_raw, 2))
    if weld_tol <= 0.0
        exact_map = Dict{NTuple{3, Float64}, Int}()
        sizehint!(exact_map, div(n_raw, 2))
        @inbounds for f in 1:n_tris, k in 1:3

            p = raw[3 * (f - 1) + k]
            tris[k, f] = get!(exact_map, p) do
                push!(verts, p)
                length(verts)
            end
        end
    else
        tol_sq = weld_tol * weld_tol
        can_hash = true
        @inbounds for i in eachindex(raw)
            p = raw[i]
            qx, qy, qz = p[1] / weld_tol, p[2] / weld_tol, p[3] / weld_tol
            if !(isfinite(qx) && isfinite(qy) && isfinite(qz) &&
                 abs(qx) < 4.0e18 && abs(qy) < 4.0e18 && abs(qz) < 4.0e18)
                can_hash = false
                break
            end
        end
        grid = Dict{NTuple{3, Int64}, Vector{Int}}()
        can_hash && sizehint!(grid, div(n_raw, 2))
        @inbounds for f in 1:n_tris, k in 1:3

            tris[k, f] = _find_or_insert_welded!(
                verts, grid, raw[3 * (f - 1) + k], weld_tol, tol_sq, can_hash
            )
        end
    end
    @inbounds for f in 1:n_tris
        i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
        (i1 != i2 && i2 != i3 && i3 != i1) || throw(
            ArgumentError("STL triangle $f degenerated after vertex welding.")
        )
    end
    n_v = length(verts)
    coords = Matrix{Float64}(undef, 3, n_v)
    @inbounds for i in 1:n_v
        coords[1, i], coords[2, i], coords[3, i] = verts[i]
    end
    return coords, tris
end

"""
    read_stl(path::AbstractString; weld_tol::Float64 = 1e-12, leaf_size::Int = 8, scale::Float64 = 1.0) -> SurfaceTriMesh{Float64}

Read a binary or ASCII STL file into a welded [`SurfaceTriMesh{Float64}`](@ref).

Detects binary format via exact byte length `84 + 50 * n_tris` first so headers starting
with `"solid "` are never misparsed as ASCII. Coordinates are multiplied by `scale` before
vertex welding so `weld_tol` is always expressed in target physical units. When
`weld_tol > 0`, scans all `3 × 3 × 3` neighboring spatial-hash cells to avoid boundary
straddling. Throws `ArgumentError` on missing, empty, malformed, invalid-scale, or
welded-degenerate meshes.
"""
function read_stl(
        path::AbstractString;
        weld_tol::Float64 = 1.0e-12,
        leaf_size::Int = 8,
        scale::Float64 = 1.0
)::SurfaceTriMesh{Float64}
    isfile(path) || throw(ArgumentError("STL file not found: $path"))
    data = read(path)
    !isempty(data) || throw(ArgumentError("STL file is empty: $path"))
    (isfinite(weld_tol) && weld_tol >= 0.0) ||
        throw(ArgumentError("`weld_tol` must be finite and >= 0, got $weld_tol."))
    (isfinite(scale) && scale > 0.0) ||
        throw(ArgumentError("`scale` must be finite and > 0, got $scale."))
    raw = if length(data) >= 84
        n_tris = Int(ltoh(reinterpret(UInt32, @view(data[81:84]))[1]))
        Int64(84) + Int64(n_tris) * Int64(_STL_RECORD_BYTES) == Int64(length(data)) ?
        _parse_binary_stl(data, n_tris, path) : _parse_ascii_stl(data, path)
    else
        _parse_ascii_stl(data, path)
    end
    if scale != 1.0
        @inbounds for i in eachindex(raw)
            p = raw[i]
            sx, sy, sz = p[1] * scale, p[2] * scale, p[3] * scale
            (isfinite(sx) && isfinite(sy) && isfinite(sz)) || throw(
                ArgumentError(
                "Scaled STL coordinate at vertex $i is non-finite (scale = $scale)."
            )
            )
            raw[i] = (_norm_zero(sx), _norm_zero(sy), _norm_zero(sz))
        end
    end
    coords, tris = _weld_stl_vertices(raw, weld_tol)
    return SurfaceTriMesh(coords, tris; leaf_size = leaf_size)
end

@inline function _unit_facet_normal(
        coords::AbstractMatrix{<:Real}, i1::Int, i2::Int, i3::Int
)::SVector{3, Float64}
    p1 = SVector{3, Float64}(coords[1, i1], coords[2, i1], coords[3, i1])
    p2 = SVector{3, Float64}(coords[1, i2], coords[2, i2], coords[3, i2])
    p3 = SVector{3, Float64}(coords[1, i3], coords[2, i3], coords[3, i3])
    n = cross(p2 - p1, p3 - p1)
    nrm = norm(n)
    return nrm > 0.0 ? (n / nrm) : zero(SVector{3, Float64})
end

"""
    write_stl(path::AbstractString, coords::AbstractMatrix{<:Real}, tris::AbstractMatrix{Int}; binary = true, solid_name = "mesh") -> AbstractString

Write a triangulated surface mesh (`3 × n_verts`, `3 × n_tris`) to a binary or ASCII STL
file and return `path`. Binary headers are padded with `0x00` or truncated to 80 bytes.
"""
function write_stl(
        path::AbstractString, coords::AbstractMatrix{<:Real}, tris::AbstractMatrix{Int};
        binary::Bool = true, solid_name::AbstractString = "mesh"
)
    size(coords, 1) == 3 || throw(ArgumentError("`coords` must have 3 rows."))
    size(tris, 1) == 3 && size(tris, 2) >= 1 ||
        throw(ArgumentError("`tris` must have shape (3, n_tris) with n_tris >= 1."))
    n_v, n_t = size(coords, 2), size(tris, 2)
    @inbounds for f in 1:n_t, k in 1:3

        (1 <= tris[k, f] <= n_v) ||
            throw(ArgumentError("Triangle $f vertex index $(tris[k, f]) out of bounds."))
    end
    open(path, "w") do io
        if binary
            header = zeros(UInt8, _STL_HEADER_BYTES)
            nb = codeunits(solid_name)
            copyto!(header, 1, nb, 1, min(length(nb), _STL_HEADER_BYTES))
            write(io, header, htol(UInt32(n_t)))
            @inbounds for f in 1:n_t
                i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
                n = _unit_facet_normal(coords, i1, i2, i3)
                write(io, htol(Float32(n[1])), htol(Float32(n[2])), htol(Float32(n[3])))
                for idx in (i1, i2, i3)
                    write(io, htol(Float32(coords[1, idx])),
                        htol(Float32(coords[2, idx])), htol(Float32(coords[3, idx])))
                end
                write(io, htol(UInt16(0)))
            end
        else
            println(io, "solid ", solid_name)
            @inbounds for f in 1:n_t
                i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
                n = _unit_facet_normal(coords, i1, i2, i3)
                println(
                    io, "  facet normal ", n[1], " ", n[2], " ", n[3], "\n    outer loop")
                for idx in (i1, i2, i3)
                    println(io, "      vertex ", coords[1, idx], " ", coords[2, idx], " ",
                        coords[3, idx])
                end
                println(io, "    endloop\n  endfacet")
            end
            println(io, "endsolid ", solid_name)
        end
    end
    return path
end
