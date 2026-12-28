# Boundary-layer stencil construction for Stage-2 physical-space post-smoothing.
# Supports multi-layer fixed and sliding wall marching with per-column topological depth
# capping (for Hex8 and Penta6+Tetra4 meshes), bilateral wall-to-wall gap stacks with
# normalized gap-fraction weights, and outward harmonic continuation across narrow-gap
# lateral curtains.

# Find adjacent cell sharing face `fv[1:n_e]` other than `prev_c`, returning matched opposite face.
function _mo_find_next_cell(
        zone::UnstructuredZone, v_cells::Vector{Vector{Int}},
        fv::NTuple{4, Int}, n_e::Int, prev_c::Int
)::Tuple{Int, NTuple{4, Int}, NTuple{4, Int}}
    @inbounds for e in v_cells[fv[1]]
        e == prev_c && continue
        ct = zone.cell_types[e]
        cv = cell_vertices(zone, e)
        if ct == CGNS_HEXA_8 && n_e == 4
            for fi in 1:6
                ft = _MO_HEX_FACES[fi]
                all_in = true
                for k in 1:4
                    vk = cv[ft[k]]
                    if vk != fv[1] && vk != fv[2] && vk != fv[3] && vk != fv[4]
                        all_in = false
                        break
                    end
                end
                all_in || continue
                ot = _MO_HEX_OPP[fi]
                o_ord = ntuple(4) do k
                    fk = fv[k]
                    j = cv[ft[1]] == fk ? 1 : cv[ft[2]] == fk ? 2 :
                                              cv[ft[3]] == fk ? 3 : 4
                    cv[ot[j]]
                end
                return e, fv, o_ord
            end
        elseif ct == CGNS_PENTA_6 && n_e == 3
            for fi in 1:2
                ft = _MO_PEN_TRI_FACES[fi]
                all_in = true
                for k in 1:3
                    vk = cv[ft[k]]
                    if vk != fv[1] && vk != fv[2] && vk != fv[3]
                        all_in = false
                        break
                    end
                end
                all_in || continue
                ot = _MO_PEN_TRI_OPP[fi]
                j1 = cv[ft[1]] == fv[1] ? 1 : cv[ft[2]] == fv[1] ? 2 : 3
                j2 = cv[ft[1]] == fv[2] ? 1 : cv[ft[2]] == fv[2] ? 2 : 3
                j3 = cv[ft[1]] == fv[3] ? 1 : cv[ft[2]] == fv[3] ? 2 : 3
                return e, (fv[1], fv[2], fv[3], fv[1]),
                (cv[ot[j1]], cv[ot[j2]], cv[ot[j3]], 0)
            end
        end
    end
    return 0, fv, fv
end

@inline function _mo_canon_face4(a::Int, b::Int, c::Int, d::Int)::NTuple{4, Int}
    x1, x2, x3, x4 = a, b, c, d
    x1 > x2 && ((x1, x2) = (x2, x1))
    x3 > x4 && ((x3, x4) = (x4, x3))
    x1 > x3 && ((x1, x3) = (x3, x1))
    x2 > x4 && ((x2, x4) = (x4, x2))
    x2 > x3 && ((x2, x3) = (x3, x2))
    return (x1, x2, x3, x4)
end

@inline function _mo_canon_face3(a::Int, b::Int, c::Int)::NTuple{3, Int}
    x1, x2, x3 = a, b, c
    x1 > x2 && ((x1, x2) = (x2, x1))
    x2 > x3 && ((x2, x3) = (x3, x2))
    x1 > x2 && ((x1, x2) = (x2, x1))
    return (x1, x2, x3)
end

function _mo_build_patch_face_sets(
        zone::UnstructuredZone, pnames::Vector{String}
)::Tuple{Set{NTuple{4, Int}}, Set{NTuple{3, Int}}, Set{Int}}
    qset = Set{NTuple{4, Int}}()
    tset = Set{NTuple{3, Int}}()
    vset = Set{Int}()
    for pn in pnames
        haskey(zone.patches, pn) || continue
        pa = zone.patches[pn]
        union!(vset, pa.face_nodes)
        for f in 1:n_faces(pa)
            ft = pa.face_types[f]
            fv = patch_face_vertices(pa, f)
            if ft == CGNS_QUAD_4
                push!(qset, _mo_canon_face4(fv[1], fv[2], fv[3], fv[4]))
            elseif ft == CGNS_TRI_3
                push!(tset, _mo_canon_face3(fv[1], fv[2], fv[3]))
            end
        end
    end
    return qset, tset, vset
end

@inline function _mo_smoothstep3(xi::T)::T where {T <: AbstractFloat}
    t = clamp(xi, zero(T), one(T))
    return t * t * (T(3) - T(2) * t)
end

# Build compact _BLRefFace table + deterministic multi-layer marched BL edges
# for both fixed and sliding walls, bilateral wall-to-wall gap stacks, and outward
# harmonic continuation across lateral gap curtains.
function _mo_build_marched_bl!(
        zone::UnstructuredZone{T},
        X0::AbstractMatrix{T},
        fixed_wall_q::Set{NTuple{4, Int}},
        fixed_wall_t::Set{NTuple{3, Int}},
        fixed_wall_v::Set{Int},
        slide_wall_q::Set{NTuple{4, Int}},
        slide_wall_t::Set{NTuple{3, Int}},
        slide_wall_v::Set{Int},
        raw_v2f::Vector{Int};
        k_bl::Int = 18,
        m_inner::Int = 3,
        k_gap::Int = 24
)::Tuple{
        Vector{_BLRefFace{T}}, Vector{_BLEdgeStencil{T}}, Set{Tuple{Int, Int}}} where {T}
    nc = n_cells(zone)
    nv = size(X0, 2)
    v_cells = [Int[] for _ in 1:nv]
    @inbounds for e in 1:nc
        for v in cell_vertices(zone, e)
            push!(v_cells[v], e)
        end
    end

    # Collect wall faces sorted by canonical vertex tuple for cell-order invariance.
    raw_hex_faces = Tuple{NTuple{4, Int}, Int, Int, Bool}[]
    raw_tri_faces = Tuple{NTuple{3, Int}, Int, Int, Bool}[]
    @inbounds for e in 1:nc
        ct = zone.cell_types[e]
        cv = cell_vertices(zone, e)
        if ct == CGNS_HEXA_8
            for fi in 1:6
                ft = _MO_HEX_FACES[fi]
                fk = _mo_canon_face4(cv[ft[1]], cv[ft[2]], cv[ft[3]], cv[ft[4]])
                is_fx = fk in fixed_wall_q
                is_sl = fk in slide_wall_q
                (is_fx || is_sl) || continue
                push!(raw_hex_faces, (fk, e, fi, is_fx))
            end
        elseif ct == CGNS_PENTA_6
            for fi in 1:2
                ft = _MO_PEN_TRI_FACES[fi]
                fk = _mo_canon_face3(cv[ft[1]], cv[ft[2]], cv[ft[3]])
                is_fx = fk in fixed_wall_t
                is_sl = fk in slide_wall_t
                (is_fx || is_sl) || continue
                push!(raw_tri_faces, (fk, e, fi, is_fx))
            end
        end
    end
    sort!(raw_hex_faces; by = first)
    sort!(raw_tri_faces; by = first)

    bl_refs = _BLRefFace{T}[]
    # (n_e, ref_idx, wv, ov, cell_e, is_fixed_wall)
    cols = Tuple{Int, Int, NTuple{4, Int}, NTuple{4, Int}, Int, Bool}[]
    ref_by_q = Dict{NTuple{4, Int}, Int}()
    ref_by_t = Dict{NTuple{3, Int}, Int}()
    @inbounds for (fk, e, fi, is_fx) in raw_hex_faces
        cv = cell_vertices(zone, e)
        ft = _MO_HEX_FACES[fi]
        ot = _MO_HEX_OPP[fi]
        wv = (cv[ft[1]], cv[ft[2]], cv[ft[3]], cv[ft[4]])
        ov = (cv[ot[1]], cv[ot[2]], cv[ot[3]], cv[ot[4]])
        p0 = ntuple(k -> _mo_get_pt(X0, wv[k]), 4)
        op0 = T(0.25) * (_mo_get_pt(X0, ov[1]) + _mo_get_pt(X0, ov[2]) +
               _mo_get_pt(X0, ov[3]) + _mo_get_pt(X0, ov[4]))
        cf0 = T(0.25) * (p0[1] + p0[2] + p0[3] + p0[4])
        n_sign = dot(cross(p0[3] - p0[1], p0[4] - p0[2]), op0 - cf0) < zero(T) ?
                 -one(T) : one(T)
        Q0 = _mo_face_triad_quad(p0[1], p0[2], p0[3], p0[4], n_sign)
        push!(bl_refs, _BLRefFace{T}(true, wv, n_sign, Q0'))
        ri = length(bl_refs)
        ref_by_q[fk] = ri
        push!(cols, (4, ri, wv, ov, e, is_fx))
    end
    @inbounds for (fk, e, fi, is_fx) in raw_tri_faces
        cv = cell_vertices(zone, e)
        ft = _MO_PEN_TRI_FACES[fi]
        ot = _MO_PEN_TRI_OPP[fi]
        wv3 = (cv[ft[1]], cv[ft[2]], cv[ft[3]])
        wv = (wv3[1], wv3[2], wv3[3], wv3[1])
        ov = (cv[ot[1]], cv[ot[2]], cv[ot[3]], 0)
        p0 = ntuple(k -> _mo_get_pt(X0, wv3[k]), 3)
        op0 = (_mo_get_pt(X0, ov[1]) + _mo_get_pt(X0, ov[2]) +
               _mo_get_pt(X0, ov[3])) / T(3)
        cf0 = (p0[1] + p0[2] + p0[3]) / T(3)
        n_sign = dot(cross(p0[2] - p0[1], p0[3] - p0[1]), op0 - cf0) < zero(T) ?
                 -one(T) : one(T)
        Q0 = _mo_face_triad_tri(p0[1], p0[2], p0[3], n_sign)
        push!(bl_refs, _BLRefFace{T}(false, wv, n_sign, Q0'))
        ri = length(bl_refs)
        ref_by_t[fk] = ri
        push!(cols, (3, ri, wv, ov, e, is_fx))
    end

    # Direct topological extruded-stack correspondence for narrow wall-to-wall gaps:
    # require canonical sliding-face membership (and resolved r_sl) before marking
    # any gap cells or reserving radial edges, avoiding vertex-only false positives.
    in_gap_stack = falses(nc)
    stacks = Tuple{Int, Int, Int, Vector{Int}, Vector{NTuple{4, Int}}}[]
    gap_radial_edges = Set{Tuple{Int, Int}}()
    if !isempty(slide_wall_v) && !isempty(fixed_wall_v)
        for (n_e, r_fx, wv0, ov0, e0, is_fx) in cols
            is_fx || continue
            sc = Int[e0]
            lns = NTuple{4, Int}[wv0, ov0]
            co = ov0
            ce = e0
            r_sl_hit = 0
            for _ in 1:k_gap
                r_sl_cand = if n_e == 4
                    fk_top = _mo_canon_face4(co[1], co[2], co[3], co[4])
                    (fk_top in slide_wall_q) ? get(ref_by_q, fk_top, 0) : 0
                else
                    fk_top = _mo_canon_face3(co[1], co[2], co[3])
                    (fk_top in slide_wall_t) ? get(ref_by_t, fk_top, 0) : 0
                end
                if r_sl_cand > 0
                    r_sl_hit = r_sl_cand
                    break
                end
                ne, _, no = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                ne == 0 && break
                push!(sc, ne)
                push!(lns, no)
                co = no
                ce = ne
            end
            if r_sl_hit > 0
                for ec in sc
                    in_gap_stack[ec] = true
                end
                for k in eachindex(sc), a in 1:n_e

                    va, vb = lns[k][a], lns[k + 1][a]
                    push!(gap_radial_edges, va < vb ? (va, vb) : (vb, va))
                end
                push!(stacks, (n_e, r_fx, r_sl_hit, sc, lns))
            end
        end
    end

    curtain_out = Tuple{
        NTuple{4, Int}, Int, Int, NTuple{4, Int}, NTuple{4, Int},
        NTuple{4, T}, NTuple{4, T}}[]
    if !isempty(stacks)
        edge_to_fixed_refs = Dict{Tuple{Int, Int}, Vector{Int}}()
        for (n_e, r_idx, wv, _, e0, is_fx) in cols
            (is_fx && n_e == 4 && !in_gap_stack[e0]) || continue
            for (a, b) in ((wv[1], wv[2]), (wv[2], wv[3]), (wv[3], wv[4]), (wv[4], wv[1]))
                ek = a < b ? (a, b) : (b, a)
                push!(get!(edge_to_fixed_refs, ek, Int[]), r_idx)
            end
        end
        for (_, ris) in edge_to_fixed_refs
            sort!(unique!(ris))
        end
        seen_out = Set{Tuple{NTuple{4, Int}, Int}}()
        for (n_e, _, _, sc, lns) in stacks
            nl = length(sc)
            z_chain = zeros(T, n_e, nl + 1)
            @inbounds for k in 1:nl, a in 1:n_e

                z_chain[a, k + 1] = z_chain[a, k] +
                                    norm(_mo_get_pt(X0, lns[k + 1][a]) -
                                         _mo_get_pt(X0, lns[k][a]))
            end
            for a in 1:n_e
                b = mod1(a + 1, n_e)
                va0, vb0 = lns[1][a], lns[1][b]
                ek0 = va0 < vb0 ? (va0, vb0) : (vb0, va0)
                ris = get(edge_to_fixed_refs, ek0, Int[])
                isempty(ris) && continue
                H_a = max(z_chain[a, nl + 1], T(1.0e-12))
                H_b = max(z_chain[b, nl + 1], T(1.0e-12))
                H_fv = (H_a, H_b, H_b, H_a)
                for k in 1:nl
                    e_k = sc[k]
                    fv = (lns[k][a], lns[k][b], lns[k + 1][b], lns[k + 1][a])
                    fk = _mo_canon_face4(fv[1], fv[2], fv[3], fv[4])
                    z_fv = (
                        z_chain[a, k], z_chain[b, k], z_chain[b, k + 1], z_chain[a, k + 1])
                    e_out, wv_o, ov_o = _mo_find_next_cell(zone, v_cells, fv, 4, e_k)
                    (e_out == 0 || in_gap_stack[e_out]) && continue
                    for ri in ris
                        if !((fk, ri) in seen_out)
                            push!(seen_out, (fk, ri))
                            push!(curtain_out, (fk, ri, e_out, wv_o, ov_o, z_fv, H_fv))
                        end
                    end
                end
            end
        end
        sort!(curtain_out; by = x -> (x[1], x[2]))
    end

    # Zone-global K_eff = min(k_bl, median(M_topo)) over multilayer fixed non-gap columns.
    has_multilayer = !isempty(slide_wall_v)
    k_eff = k_bl
    if has_multilayer
        topo_depths = Int[]
        for (n_e, _, _, ov0, e0, is_fx) in cols
            (is_fx && !in_gap_stack[e0]) || continue
            ce = e0
            co = ov0
            d_m = 1
            for m in 2:k_bl
                ne, _, no = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                d_m = m
                ce = ne
                co = no
            end
            push!(topo_depths, d_m)
        end
        for (_, _, e0, _, ov0, _, _) in curtain_out
            ce = e0
            co = ov0
            d_m = 1
            for m in 2:k_bl
                ne, _, no = _mo_find_next_cell(zone, v_cells, co, 4, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                d_m = m
                ce = ne
                co = no
            end
            push!(topo_depths, d_m)
        end
        if !isempty(topo_depths)
            sort!(topo_depths)
            nd = length(topo_depths)
            med_d = isodd(nd) ? topo_depths[(nd + 1) >>> 1] :
                    div(topo_depths[nd >>> 1] + topo_depths[(nd >>> 1) + 1] + 1, 2)
            k_eff = min(k_bl, max(m_inner + 1, med_d))
        end
    end
    max_layers = has_multilayer ? k_eff : 1
    den_s_curtain = T(max(k_eff - m_inner, 1))

    all_wall_q = union(fixed_wall_q, slide_wall_q)
    all_wall_t = union(fixed_wall_t, slide_wall_t)
    # Per-column depth capped by topological termination (e.g. Penta6 -> Tetra4)
    # and half-span for coarse wall-to-wall channels (using canonical face membership)
    # so opposing columns do not overlap or truncate prematurely.
    function col_depth(n_e::Int, e0::Int, ov0::NTuple{4, Int})::Int
        ce = e0
        co = ov0
        d_m = 1
        hit_opp = false
        for m in 2:(2 * k_bl)
            is_wall_face = n_e == 4 ?
                           (_mo_canon_face4(co[1], co[2], co[3], co[4]) in all_wall_q) :
                           (_mo_canon_face3(co[1], co[2], co[3]) in all_wall_t)
            if is_wall_face
                hit_opp = true
                break
            end
            ne, _, no = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
            (ne == 0 || in_gap_stack[ne]) && break
            d_m = m
            ce = ne
            co = no
        end
        return hit_opp ? min(max_layers, max(1, div(d_m, 2))) : min(max_layers, d_m)
    end

    raw_stencils = _BLEdgeStencil{T}[]
    edge_wsum = Dict{Tuple{Int, Int}, T}()
    claimed_edges = Set{Tuple{Int, Int}}()

    # Pass 1: Fixed-wall non-gap columns.
    @inbounds for (n_e, r_idx, wv, ov, e0, is_fx) in cols
        (is_fx && !in_gap_stack[e0]) || continue
        bf = bl_refs[r_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        d_col = has_multilayer ? col_depth(n_e, e0, ov) : 1
        m_in_col = d_col <= 1 ? 1 : min(m_inner, d_col - 1)
        den_s = T(max(d_col - m_in_col, 1))
        ce = e0
        cw = wv
        co = ov
        for m in 1:d_col
            if m > 1
                ne, wn, on = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                ce = ne
                cw = wn
                co = on
            end
            s_val = (has_multilayer && m > m_in_col) ?
                    _mo_smoothstep3(T(m - m_in_col) / den_s) : zero(T)
            for k in 1:n_e
                gw, gl = cw[k], co[k]
                ek = gw < gl ? (gw, gl) : (gl, gw)
                push!(claimed_edges, ek)
                (raw_v2f[gw] == 0 && raw_v2f[gl] == 0) && continue
                edge_wsum[ek] = get(edge_wsum, ek, zero(T)) + one(T)
                e0_v = _mo_get_pt(X0, gl) - _mo_get_pt(X0, gw)
                push!(
                    raw_stencils,
                    _BLEdgeStencil{T}(
                        r_idx, gw, gl, dot(e0_v, e0_v), one(T), s_val, dot(n0, e0_v), e0_v
                    )
                )
            end
        end
    end

    # Pass 2: Sliding-wall non-gap columns (strictly excluding vertical gap-stack edges).
    @inbounds for (n_e, r_idx, wv, ov, e0, is_fx) in cols
        (!is_fx && !in_gap_stack[e0]) || continue
        bf = bl_refs[r_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        d_col = has_multilayer ? col_depth(n_e, e0, ov) : 1
        m_in_col = d_col <= 1 ? 1 : min(m_inner, d_col - 1)
        den_s = T(max(d_col - m_in_col, 1))
        ce = e0
        cw = wv
        co = ov
        for m in 1:d_col
            if m > 1
                ne, wn, on = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                ce = ne
                cw = wn
                co = on
            end
            s_sl = (has_multilayer && m > m_in_col) ?
                   _mo_smoothstep3(T(m - m_in_col) / den_s) : zero(T)
            for k in 1:n_e
                gw, gl = cw[k], co[k]
                ek = gw < gl ? (gw, gl) : (gl, gw)
                ek in gap_radial_edges && continue
                push!(claimed_edges, ek)
                (raw_v2f[gw] == 0 && raw_v2f[gl] == 0) && continue
                edge_wsum[ek] = get(edge_wsum, ek, zero(T)) + one(T)
                e0_v = _mo_get_pt(X0, gl) - _mo_get_pt(X0, gw)
                push!(
                    raw_stencils,
                    _BLEdgeStencil{T}(
                        r_idx, gw, gl, dot(e0_v, e0_v), one(T), s_sl, dot(n0, e0_v), e0_v
                    )
                )
            end
        end
    end

    # Pass 3: Bilateral wall-to-wall gap stacks (s = 0, w_fx = 1 - tau, w_sl = tau).
    @inbounds for (n_e, r_fx, r_sl, sc, lns) in stacks
        nl = length(sc)
        bf_fx = bl_refs[r_fx]
        n0_fx = SVector{3, T}(bf_fx.Q0_t[3, 1], bf_fx.Q0_t[3, 2], bf_fx.Q0_t[3, 3])
        bf_sl = bl_refs[r_sl]
        n0_sl = SVector{3, T}(bf_sl.Q0_t[3, 1], bf_sl.Q0_t[3, 2], bf_sl.Q0_t[3, 3])
        for k in 1:nl
            tau = (T(k) - T(0.5)) / T(nl)
            w_fx = one(T) - tau
            w_sl = tau
            for a in 1:n_e
                va, vb = lns[k][a], lns[k + 1][a]
                ek = va < vb ? (va, vb) : (vb, va)
                push!(claimed_edges, ek)
                (raw_v2f[va] == 0 && raw_v2f[vb] == 0) && continue
                edge_wsum[ek] = get(edge_wsum, ek, zero(T)) + (w_fx + w_sl)
                e0_fx = _mo_get_pt(X0, vb) - _mo_get_pt(X0, va)
                e0_sl = -e0_fx
                push!(
                    raw_stencils,
                    _BLEdgeStencil{T}(
                        r_fx, va, vb, dot(e0_fx, e0_fx), w_fx, zero(T),
                        dot(n0_fx, e0_fx), e0_fx
                    )
                )
                push!(
                    raw_stencils,
                    _BLEdgeStencil{T}(
                        r_sl, vb, va, dot(e0_sl, e0_sl), w_sl, zero(T),
                        dot(n0_sl, e0_sl), e0_sl
                    )
                )
            end
        end
    end

    # Pass 4: Outward harmonic continuation across the virtual gap curtain with a local
    # vertical smoothstep taper to zero at the sliding wall:
    # lam(x, z, H) = (1 - smoothstep3(z / H)) * (0.5 + atan(x, z) / pi),
    # s_eff = 1 - lam * (1 - s_g4).
    # Inward marching into the gap stack is intentionally omitted because negative x
    # drives lambda -> 0 (s_eff -> 1), injecting raw sheared Stage-1 edges onto the rim.
    @inbounds for (_, r_idx, e0, wv0, ov0, z_fv, H_fv) in curtain_out
        bf = bl_refs[r_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        ce = e0
        cw = wv0
        co = ov0
        x_cum = (zero(T), zero(T), zero(T), zero(T))
        for m in 1:max_layers
            if m > 1
                ne, wn, on = _mo_find_next_cell(zone, v_cells, co, 4, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                ce = ne
                cw = wn
                co = on
            end
            s_g4 = (has_multilayer && m > m_inner) ?
                   _mo_smoothstep3(T(m - m_inner) / den_s_curtain) : zero(T)
            x_next = ntuple(4) do k
                x_cum[k] + norm(_mo_get_pt(X0, co[k]) - _mo_get_pt(X0, cw[k]))
            end
            for k in 1:4
                gw, gl = cw[k], co[k]
                # Exclude tangential edges lying wholly on a sliding wall so the imprint loop
                # stays symmetric with the gap interior under E_core.
                (gw in slide_wall_v && gl in slide_wall_v) && continue
                ek = gw < gl ? (gw, gl) : (gl, gw)
                push!(claimed_edges, ek)
                (raw_v2f[gw] == 0 && raw_v2f[gl] == 0) && continue
                x_mid = T(0.5) * (x_cum[k] + x_next[k])
                z_mid = max(z_fv[k], zero(T))
                tau_z = clamp(z_mid / max(H_fv[k], T(1.0e-12)), zero(T), one(T))
                w_z = one(T) - _mo_smoothstep3(tau_z)
                lam = w_z * (T(0.5) + atan(x_mid, z_mid) / T(pi))
                s_eff = one(T) - lam * (one(T) - s_g4)
                edge_wsum[ek] = get(edge_wsum, ek, zero(T)) + one(T)
                e0_v = _mo_get_pt(X0, gl) - _mo_get_pt(X0, gw)
                push!(
                    raw_stencils,
                    _BLEdgeStencil{T}(
                        r_idx, gw, gl, dot(e0_v, e0_v), one(T), s_eff, dot(n0, e0_v), e0_v
                    )
                )
            end
            x_cum = x_next
        end
    end

    bl_edges = Vector{_BLEdgeStencil{T}}(undef, length(raw_stencils))
    @inbounds for i in eachindex(raw_stencils)
        st = raw_stencils[i]
        ek = st.gw < st.gl ? (st.gw, st.gl) : (st.gl, st.gw)
        bl_edges[i] = _BLEdgeStencil{T}(
            st.ref_idx, st.gw, st.gl, st.l0_sq, st.inv_deg / edge_wsum[ek],
            st.s_blend, st.h_a, st.e0
        )
    end
    return bl_refs, bl_edges, claimed_edges
end
