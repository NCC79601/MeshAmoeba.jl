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

struct _FaceBVH
    perm::Vector{Int}
    bmin::Vector{SVector{3, Float64}}
    bmax::Vector{SVector{3, Float64}}
    left::Vector{Int}
    right::Vector{Int}
    start_idx::Vector{Int}
    end_idx::Vector{Int}
end

function _build_bvh_node!(
        perm::Vector{Int},
        bmin::Vector{SVector{3, Float64}},
        bmax::Vector{SVector{3, Float64}},
        left::Vector{Int},
        right::Vector{Int},
        start_idx::Vector{Int},
        end_idx::Vector{Int},
        faces::Vector{_ExtFaceGeom},
        next_id::Int,
        s::Int,
        e::Int
)::Tuple{Int, Int}
    nid = next_id
    next_id += 1

    mn = SVector{3, Float64}(Inf, Inf, Inf)
    mx = SVector{3, Float64}(-Inf, -Inf, -Inf)
    @inbounds for idx in s:e
        f = faces[perm[idx]]
        mn = min.(mn, f.bmin)
        mx = max.(mx, f.bmax)
    end
    bmin[nid] = mn
    bmax[nid] = mx

    if (e - s + 1) <= 8
        start_idx[nid] = s
        end_idx[nid] = e
        return nid, next_id
    end

    span = mx - mn
    axis = span[1] >= span[2] && span[1] >= span[3] ? 1 : (span[2] >= span[3] ? 2 : 3)
    mid = (s + e) >>> 1
    sort!(
        @view(perm[s:e]);
        by = (idx -> (@inbounds faces[idx].centroid[axis])),
        alg = QuickSort
    )
    l_id, next_id = _build_bvh_node!(
        perm, bmin, bmax, left, right, start_idx, end_idx, faces, next_id, s, mid
    )
    r_id, next_id = _build_bvh_node!(
        perm, bmin, bmax, left, right, start_idx, end_idx, faces, next_id, mid + 1, e
    )
    left[nid] = l_id
    right[nid] = r_id
    return nid, next_id
end

function _build_face_bvh(faces::Vector{_ExtFaceGeom})::_FaceBVH
    n = length(faces)
    perm = collect(1:n)
    max_nodes = max(1, 2 * n)
    bmin = Vector{SVector{3, Float64}}(undef, max_nodes)
    bmax = Vector{SVector{3, Float64}}(undef, max_nodes)
    left = zeros(Int, max_nodes)
    right = zeros(Int, max_nodes)
    start_idx = zeros(Int, max_nodes)
    end_idx = zeros(Int, max_nodes)

    used = if n > 0
        _, next_id = _build_bvh_node!(
            perm, bmin, bmax, left, right, start_idx, end_idx, faces, 1, 1, n
        )
        next_id - 1
    else
        0
    end
    resize!(bmin, used)
    resize!(bmax, used)
    resize!(left, used)
    resize!(right, used)
    resize!(start_idx, used)
    resize!(end_idx, used)
    return _FaceBVH(perm, bmin, bmax, left, right, start_idx, end_idx)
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

    bvh = _build_face_bvh(faces)
    flagged = falses(n_ext)
    pair_set = Set{Tuple{Int, Int}}()
    stack = Int[]
    sizehint!(stack, 64)

    @inbounds for i in 1:n_ext
        fi = faces[i]
        tol_box = max(0.01 * fi.char_len, floor_tol)
        qmin = fi.centroid .- tol_box
        qmax = fi.centroid .+ tol_box

        empty!(stack)
        push!(stack, 1)
        while !isempty(stack)
            nid = pop!(stack)
            bm = bvh.bmin[nid]
            bx = bvh.bmax[nid]
            if qmax[1] < bm[1] || qmin[1] > bx[1] ||
               qmax[2] < bm[2] || qmin[2] > bx[2] ||
               qmax[3] < bm[3] || qmin[3] > bx[3]
                continue
            end
            s = bvh.start_idx[nid]
            if s > 0
                e = bvh.end_idx[nid]
                for k in s:e
                    j = bvh.perm[k]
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
            else
                push!(stack, bvh.left[nid])
                push!(stack, bvh.right[nid])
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
