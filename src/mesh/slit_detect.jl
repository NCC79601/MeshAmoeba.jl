struct _ExtFaceGeom
    vids::NTuple{4, Int}
    key::NTuple{4, Int}
    patch_idx::Int
    bmin::SVector{3, Float64}
    bmax::SVector{3, Float64}
    centroid::SVector{3, Float64}
    normal::SVector{3, Float64}
    char_len::Float64
    min_edge::Float64
end

@inline function _point_in_triangle(
        p::SVector{3, Float64},
        a::SVector{3, Float64},
        b::SVector{3, Float64},
        c::SVector{3, Float64}
)::Bool
    n = cross(b - a, c - a)
    area2 = dot(n, n)
    area2 <= floatmin(Float64) && return false
    inv_a2 = 1.0 / area2
    w1 = dot(n, cross(b - p, c - p)) * inv_a2
    w2 = dot(n, cross(c - p, a - p)) * inv_a2
    w3 = dot(n, cross(a - p, b - p)) * inv_a2
    return min(w1, min(w2, w3)) >= -1.0e-3
end

function _point_in_face(
        p::SVector{3, Float64}, zone::UnstructuredZone{T}, vids::NTuple{4, Int}
)::Bool where {T}
    @inbounds begin
        q1 = SVector{3, Float64}(node_coord(zone, vids[1]))
        q2 = SVector{3, Float64}(node_coord(zone, vids[2]))
        q3 = SVector{3, Float64}(node_coord(zone, vids[3]))
    end
    vids[4] == 0 && return _point_in_triangle(p, q1, q2, q3)
    @inbounds q4 = SVector{3, Float64}(node_coord(zone, vids[4]))

    # Choose the interior diagonal for concave quads: if vertex q2 or q4 is reflex
    # relative to the signed quad normal, split along (q2, q4); otherwise along (q1, q3).
    n_quad = cross(q3 - q1, q4 - q2)
    s2 = dot(n_quad, cross(q3 - q2, q1 - q2))
    s4 = dot(n_quad, cross(q1 - q4, q3 - q4))
    if s2 < 0.0 || s4 < 0.0
        return _point_in_triangle(p, q1, q2, q4) || _point_in_triangle(p, q2, q3, q4)
    end
    return _point_in_triangle(p, q1, q2, q3) || _point_in_triangle(p, q1, q3, q4)
end

function _collect_exterior_faces(
        zone::UnstructuredZone{T},
        face_incidence::Dict{NTuple{4, Int}, Int},
        covered_ext::Dict{NTuple{4, Int}, Int}
)::Vector{_ExtFaceGeom} where {T}
    faces = _ExtFaceGeom[]
    cn = zone.cell_nodes
    for (fk, cell_idx) in face_incidence
        cell_idx > 0 || continue
        et = zone.cell_types[cell_idx]
        off = zone.cell_offsets[cell_idx]
        nf = _cell_n_faces(et)
        fverts = (0, 0, 0, 0)
        for lf in 1:nf
            cand = _cell_outward_face(cn, off, et, lf)
            ck = cand[4] == 0 ?
                 _canon_tri(cand[1], cand[2], cand[3]) :
                 _canon_quad(cand[1], cand[2], cand[3], cand[4])
            if ck == fk
                fverts = cand
                break
            end
        end
        @inbounds begin
            p1 = SVector{3, Float64}(node_coord(zone, fverts[1]))
            p2 = SVector{3, Float64}(node_coord(zone, fverts[2]))
            p3 = SVector{3, Float64}(node_coord(zone, fverts[3]))
        end
        if fverts[4] == 0
            n_raw = cross(p2 - p1, p3 - p1)
            n_norm = norm(n_raw)
            n_norm <= floatmin(Float64) && continue
            n_hat = n_raw / n_norm
            centroid = (p1 + p2 + p3) / 3.0
            bmin = min.(p1, min.(p2, p3))
            bmax = max.(p1, max.(p2, p3))
            char_len = sqrt(0.5 * n_norm)
            min_edge = min(norm(p2 - p1), min(norm(p3 - p2), norm(p1 - p3)))
        else
            @inbounds p4 = SVector{3, Float64}(node_coord(zone, fverts[4]))
            n_raw = cross(p3 - p1, p4 - p2)
            n_norm = norm(n_raw)
            n_norm <= floatmin(Float64) && continue
            n_hat = n_raw / n_norm
            centroid = 0.25 * (p1 + p2 + p3 + p4)
            bmin = min.(min.(p1, p2), min.(p3, p4))
            bmax = max.(max.(p1, p2), max.(p3, p4))
            char_len = sqrt(0.5 * n_norm)
            min_edge = min(
                min(norm(p2 - p1), norm(p3 - p2)),
                min(norm(p4 - p3), norm(p1 - p4))
            )
        end
        pidx = get(covered_ext, fk, 0)
        push!(
            faces,
            _ExtFaceGeom(fverts, fk, pidx, bmin, bmax, centroid, n_hat, char_len, min_edge)
        )
    end
    return faces
end

function _detect_nonconformal_slits(
        zone::UnstructuredZone{T},
        face_incidence::Dict{NTuple{4, Int}, Int},
        covered_ext::Dict{NTuple{4, Int}, Int},
        patch_names::Vector{String}
)::Tuple{Int, Vector{Tuple{String, String}}} where {T}
    faces = _collect_exterior_faces(zone, face_incidence, covered_ext)
    n_ext = length(faces)
    n_ext <= 1 && return 0, Tuple{String, String}[]

    nn = n_nodes(zone)
    bbox_min = SVector{3, Float64}(Inf, Inf, Inf)
    bbox_max = SVector{3, Float64}(-Inf, -Inf, -Inf)
    @inbounds for i in 1:nn
        p = SVector{3, Float64}(node_coord(zone, i))
        bbox_min = min.(bbox_min, p)
        bbox_max = max.(bbox_max, p)
    end
    l_bbox = norm(bbox_max - bbox_min)
    floor_tol = 1.0e-8 * max(l_bbox, 1.0)

    mins = SVector{3, Float64}[f.bmin for f in faces]
    maxs = SVector{3, Float64}[f.bmax for f in faces]
    centroids = SVector{3, Float64}[f.centroid for f in faces]
    bvh = build_aabb_tree(mins, maxs, centroids; leaf_size = 8)

    flagged = falses(n_ext)
    pair_set = Set{Tuple{Int, Int}}()
    stack = Int[]
    hits = Int[]
    sizehint!(stack, 64)
    sizehint!(hits, 64)

    @inbounds for i in 1:n_ext
        fi = faces[i]
        tol_box = max(0.01 * fi.char_len, floor_tol)
        qmin = fi.centroid .- tol_box
        qmax = fi.centroid .+ tol_box

        query_box!(hits, bvh, qmin, qmax, stack)
        for j in hits
            j == i && continue
            fj = faces[j]
            dot(fi.normal, fj.normal) < -0.98 || continue
            q1 = SVector{3, Float64}(node_coord(zone, fj.vids[1]))
            signed_dist = dot(fi.centroid - q1, fj.normal)
            tol_plane = max(0.01 * min(fi.min_edge, fj.min_edge), floor_tol)
            abs(signed_dist) <= tol_plane || continue
            p_proj = fi.centroid - signed_dist * fj.normal
            if _point_in_face(p_proj, zone, fj.vids)
                flagged[i] = true
                flagged[j] = true
                p1, p2 = fi.patch_idx, fj.patch_idx
                push!(pair_set, p1 <= p2 ? (p1, p2) : (p2, p1))
            end
        end
    end

    n_nc = count(flagged)
    pairs = Tuple{String, String}[]
    for (p1, p2) in pair_set
        n1 = p1 > 0 ? patch_names[p1] : "<uncovered>"
        n2 = p2 > 0 ? patch_names[p2] : "<uncovered>"
        push!(pairs, n1 <= n2 ? (n1, n2) : (n2, n1))
    end
    sort!(pairs)
    return n_nc, pairs
end
