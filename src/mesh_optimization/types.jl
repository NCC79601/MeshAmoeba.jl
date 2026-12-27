"""
    PostSmoothingOptions{T <: AbstractFloat}

Runtime options for general 3D boundary-layer-aware variational post-smoothing.
When `enabled == false`, Stage 2 is skipped completely with zero runtime overhead.
"""
struct PostSmoothingOptions{T <: AbstractFloat}
    enabled::Bool
    target_scaled_jacobian::T
    bl_weight::T
    untangle_weight::T
    grad_tol::T
    max_newton_iter::Int
end

function PostSmoothingOptions(;
        enabled::Bool = false,
        target_scaled_jacobian::Real = 0.10,
        bl_weight::Real = 1.0,
        untangle_weight::Real = 100.0,
        grad_tol::Real = 1.0e-8,
        max_newton_iter::Int = 50
)
    return PostSmoothingOptions{Float64}(
        enabled, Float64(target_scaled_jacobian), Float64(bl_weight),
        Float64(untangle_weight), Float64(grad_tol), Int(max_newton_iter)
    )
end

const _MO_HEX_CORNERS = (
    (1, 2, 4, 5), (2, 3, 1, 6), (3, 4, 2, 7), (4, 1, 3, 8),
    (5, 8, 6, 1), (6, 5, 7, 2), (7, 6, 8, 3), (8, 7, 5, 4)
)
const _MO_HEX_EDGES = (
    (1, 2), (2, 3), (3, 4), (4, 1),
    (5, 6), (6, 7), (7, 8), (8, 5),
    (1, 5), (2, 6), (3, 7), (4, 8)
)
const _MO_HEX_FACES = (
    (1, 2, 3, 4), (5, 8, 7, 6), (1, 5, 6, 2), (2, 6, 7, 3), (3, 7, 8, 4), (4, 8, 5, 1)
)
const _MO_HEX_OPP = (
    (5, 6, 7, 8), (1, 4, 3, 2), (4, 8, 7, 3), (1, 5, 8, 4), (2, 6, 5, 1), (3, 7, 6, 2)
)
const _MO_PEN_CORNERS = (
    (1, 2, 3, 4), (2, 3, 1, 5), (3, 1, 2, 6),
    (4, 6, 5, 1), (5, 4, 6, 2), (6, 5, 4, 3)
)
const _MO_PEN_EDGES = (
    (1, 2), (2, 3), (3, 1), (4, 5), (5, 6), (6, 4), (1, 4), (2, 5), (3, 6)
)
const _MO_PEN_TRI_FACES = ((1, 2, 3), (4, 6, 5))
const _MO_PEN_TRI_OPP = ((4, 5, 6), (1, 3, 2))
const _MO_PEN_QUAD_FACES = ((1, 2, 5, 4), (2, 3, 6, 5), (3, 1, 4, 6))
const _MO_TET_CORNERS = ((1, 2, 3, 4), (2, 3, 1, 4), (3, 1, 2, 4), (4, 1, 3, 2))
const _MO_TET_EDGES = ((1, 2), (2, 3), (3, 1), (1, 4), (2, 4), (3, 4))
const _MO_PYR_CORNERS = ((1, 2, 4, 5), (2, 3, 1, 5), (3, 4, 2, 5), (4, 1, 3, 5))
const _MO_PYR_EDGES = ((1, 2), (2, 3), (3, 4), (4, 1), (1, 5), (2, 5), (3, 5), (4, 5))

# Root boundary face whose Stage-1 frame M_f = QA(ref_v) * Q0_t drives 1 or more marched BL layers.
# Always references fixed root boundary vertices so M_f never depends on interior/curtain vertices.
struct _BLRefFace{T <: AbstractFloat}
    is_quad::Bool
    ref_v::NTuple{4, Int}
    n_sign::T
    Q0_t::SMatrix{3, 3, T, 9}
end

# Individual marched boundary-layer edge anchored to its column's root _BLRefFace.
struct _BLEdgeStencil{T <: AbstractFloat}
    ref_idx::Int
    gw::Int
    gl::Int
    l0_sq::T
    inv_deg::T
    s_blend::T
    h_a::T
    e0::SVector{3, T}
end

"""
    PostSmoothingStats{T <: AbstractFloat}

Structured solver and adjoint convergence diagnostics produced by Stage-2 physical-space
post-smoothing (`post_smooth_mesh!`).
"""
struct PostSmoothingStats{T <: AbstractFloat}
    converged::Bool
    status::Symbol
    grel::T
    newton_iters::Int
    cg_iters::Int
    n_active_corners::Int
    ic0_shift::T
    solve_time_s::T
    asm_time_s::T
    fac_time_s::T
    spmv_time_s::T
    sol_time_s::T
    adj_cg_iters::Int
    adj_rel_res::T
end

function PostSmoothingStats{T}(;
        converged::Bool = true,
        status::Symbol = :skipped,
        grel::Real = zero(T),
        newton_iters::Int = 0,
        cg_iters::Int = 0,
        n_active_corners::Int = 0,
        ic0_shift::Real = zero(T),
        solve_time_s::Real = zero(T),
        asm_time_s::Real = zero(T),
        fac_time_s::Real = zero(T),
        spmv_time_s::Real = zero(T),
        sol_time_s::Real = zero(T),
        adj_cg_iters::Int = 0,
        adj_rel_res::Real = zero(T)
) where {T <: AbstractFloat}
    return PostSmoothingStats{T}(
        converged, status, T(grel), newton_iters, cg_iters, n_active_corners,
        T(ic0_shift), T(solve_time_s), T(asm_time_s), T(fac_time_s),
        T(spmv_time_s), T(sol_time_s), adj_cg_iters, T(adj_rel_res)
    )
end

"""
    PostSmoothingPlan{T <: AbstractFloat, S <: Union{Nothing, AbstractSlideSurface{T}}}

Immutable offline topology and reference-geometry plan for Stage-2 physical-space
post-smoothing (`E_core + E_BL + C² E_det`) supporting fixed outer boundaries, optional
2-DOF tangential surface sliding on an [`AbstractSlideSurface`](@ref), multi-layer
marched boundary-layer columns with pure-`Hex8` gap-curtain continuation, rotational
periodic aliasing, Reverse Cuthill-McKee ordering, and compact edge-only lower-triangular
`3×3` block CSR sparsity (with precomputed O(1) scatter slots and dynamic active-corner
face-diagonal merging for cache-hot serial SpMV interleaved with block `IC(0)`).
"""
struct PostSmoothingPlan{T <: AbstractFloat, S}
    n_vol::Int
    n_free::Int
    # RCM-ordered free master vertex indices (1:n_free)
    free_verts::Vector{Int}
    # For every vertex v in 1:n_vol:
    #   v2dof[v] == 0 => fixed at Stage 1 X^A
    #   v2dof[v] >  0 => free master (or periodic slave mapped to master dof index)
    v2dof::Vector{Int}
    is_slave::BitVector
    # True for interior-sliding manifold vertices (masters and periodic slaves)
    is_sliding::BitVector
    # Per-vertex rotation matrix master -> vertex (I_3 for free masters, R_Δθ for slaves)
    v_rot::Vector{SMatrix{3, 3, T, 9}}
    # Slave vertex list for fast scatter & pullback
    slave_verts::Vector{Int}
    slave_master::Vector{Int}
    slave_rot::Vector{SMatrix{3, 3, T, 9}}
    slave_dth::Vector{T}
    # Optional 2-DOF sliding manifold (nothing for strictly fixed-boundary zones)
    slide_surf::S
    # Core edges (edges \ BL_marched touching at least one moving DOF)
    core_u::Vector{Int}
    core_v::Vector{Int}
    # Compact root boundary faces & marched BL edges
    bl_refs::Vector{_BLRefFace{T}}
    bl_edges::Vector{_BLEdgeStencil{T}}
    # Aggregated unique undirected edges (core ∪ BL, oriented u < v) for single-pass assembly/eval
    agg_u::Vector{Int}
    agg_v::Vector{Int}
    agg_slots::Matrix{Int}
    core_to_agg::Vector{Int}
    bl_to_agg::Vector{Int}
    bl_flip::BitVector
    # Corner validity table (all Hex8/Penta6/Tetra4/Pyra5 corners touching >= 1 moving DOF)
    cor_v::Matrix{Int}
    cor_edge_agg::Matrix{Int}
    cor_s::Vector{T}
    cor_tau0::Vector{T}
    cor_eps_sq::Vector{T}
    # Compact lower-triangular (diagonal-first) edge-only CSR graph on 1:n_free for 3x3 block IC(0)
    csr_colptr::Vector{Int}
    csr_rowval::Vector{Int}
    # Precomputed O(1) scatter slot indices (+slot if da>=db, -slot transpose if da<db, 0 fixed)
    cor_slots::Matrix{Int}
    # Baseline coordinates (Const)
    X0::Matrix{T}
    n_bl_edges::Int
    target_sj::T
end

@inline function _mo_find_slot_raw(
        colptr::Vector{Int}, rowval::Vector{Int}, col::Int, row::Int
)::Int
    p0 = colptr[col]
    p1 = colptr[col + 1] - 1
    row == col && return p0
    lo = p0 + 1
    hi = p1
    @inbounds while lo <= hi
        mid = (lo + hi) >>> 1
        rv = rowval[mid]
        if rv == row
            return mid
        elseif rv < row
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    return 0
end

@inline function _mo_get_pt(X::AbstractMatrix{T}, v::Int)::SVector{3, T} where {T}
    @inbounds return SVector{3, T}(X[1, v], X[2, v], X[3, v])
end

# Closed-form 3-cross-product diagonal triad Q ∈ SO(3) (zero SVD, zero atan2/acos, C^∞).
# Uses offline reference orientation n_sign ∈ {-1, +1} so Stage-1 wall inversion cannot flip n.
@inline function _mo_face_triad_quad(
        p1::SVector{3, T}, p2::SVector{3, T}, p3::SVector{3, T}, p4::SVector{3, T},
        n_sign::T
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    d1 = p3 - p1
    d2 = p4 - p2
    n_raw = cross(d1, d2)
    nn = norm(n_raw)
    n = nn > T(1.0e-30) ? (n_sign * (n_raw / nn)) :
        SVector{3, T}(zero(T), zero(T), n_sign)
    t1_raw = d1 - dot(d1, n) * n
    nt1 = norm(t1_raw)
    t1 = nt1 > T(1.0e-30) ? (t1_raw / nt1) : SVector{3, T}(one(T), zero(T), zero(T))
    t2 = cross(n, t1)
    return SMatrix{3, 3, T, 9}(
        t1[1], t1[2], t1[3], t2[1], t2[2], t2[3], n[1], n[2], n[3]
    )
end

@inline function _mo_face_triad_tri(
        p1::SVector{3, T}, p2::SVector{3, T}, p3::SVector{3, T},
        n_sign::T
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    d1 = p2 - p1
    d2 = p3 - p1
    n_raw = cross(d1, d2)
    nn = norm(n_raw)
    n = nn > T(1.0e-30) ? (n_sign * (n_raw / nn)) :
        SVector{3, T}(zero(T), zero(T), n_sign)
    t1_raw = d1 - dot(d1, n) * n
    nt1 = norm(t1_raw)
    t1 = nt1 > T(1.0e-30) ? (t1_raw / nt1) : SVector{3, T}(one(T), zero(T), zero(T))
    t2 = cross(n, t1)
    return SMatrix{3, 3, T, 9}(
        t1[1], t1[2], t1[3], t2[1], t2[2], t2[3], n[1], n[2], n[3]
    )
end

function _mo_rot_matrix_axis(axis::SVector{3, T}, angle::T)::SMatrix{3, 3, T, 9} where {T}
    a = axis / max(norm(axis), T(1.0e-30))
    s, c = sincos(angle)
    omc = one(T) - c
    x, y, z = a[1], a[2], a[3]
    return SMatrix{3, 3, T, 9}(
        c + x * x * omc, y * x * omc + z * s, z * x * omc - y * s,
        x * y * omc - z * s, c + y * y * omc, z * y * omc + x * s,
        x * z * omc + y * s, y * z * omc - x * s, c + z * z * omc
    )
end

function _mo_rcm_order(adj::Vector{Vector{Int}})::Vector{Int}
    n = length(adj)
    n == 0 && return Int[]
    deg = Int[length(adj[i]) for i in 1:n]
    visited = falses(n)
    order = Int[]
    sizehint!(order, n)
    queue = Int[]
    sizehint!(queue, n)
    while length(order) < n
        seed = 0
        best_d = typemax(Int)
        @inbounds for i in 1:n
            if !visited[i] && deg[i] < best_d
                best_d = deg[i]
                seed = i
            end
        end
        visited[seed] = true
        push!(queue, seed)
        head = 1
        while head <= length(queue)
            u = queue[head]
            head += 1
            push!(order, u)
            nbrs = Int[v for v in adj[u] if !visited[v]]
            if !isempty(nbrs)
                sort!(nbrs; by = v -> deg[v])
                for v in nbrs
                    if !visited[v]
                        visited[v] = true
                        push!(queue, v)
                    end
                end
            end
        end
        empty!(queue)
    end
    reverse!(order)
    return order
end

function _mo_match_interior_periodic!(
        slave_map::Dict{Int, Tuple{Int, SMatrix{3, 3, T, 9}, T}},
        zone::UnstructuredZone{T},
        X0::AbstractMatrix{T},
        outer_fixed::BitVector,
        periodic_patch_names::Vector{String},
        cs::CylindricalCoordSystem,
        n_blades::Int
) where {T <: AbstractFloat}
    (n_blades > 1 && length(periodic_patch_names) >= 2) || return nothing
    per_verts = Int[]
    for pn in periodic_patch_names
        haskey(zone.patches, pn) || continue
        for v in zone.patches[pn].face_nodes
            outer_fixed[v] && continue
            push!(per_verts, v)
        end
    end
    sort!(unique!(per_verts))
    isempty(per_verts) && return nothing

    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    dth_pitch = T(2) * T(pi) / T(n_blades)
    R_pos = _mo_rot_matrix_axis(e3, dth_pitch)
    R_neg = _mo_rot_matrix_axis(e3, -dth_pitch)

    np = length(per_verts)
    zs = Vector{T}(undef, np)
    rs = Vector{T}(undef, np)
    @inbounds for i in 1:np
        d = _mo_get_pt(X0, per_verts[i]) - origin
        zs[i] = dot(d, e3)
        rs[i] = hypot(dot(d, e1), dot(d, e2))
    end
    span_char = max(maximum(zs) - minimum(zs), maximum(rs) - minimum(rs), T(1.0e-3))
    tol = T(1.0e-5) * span_char
    tol_sq = tol * tol
    perm = sortperm(zs)
    paired = falses(np)
    @inbounds for a_pos in 1:np
        ia = perm[a_pos]
        paired[ia] && continue
        va = per_verts[ia]
        pa = _mo_get_pt(X0, va) - origin
        pa_p = origin + R_pos * pa
        pa_n = origin + R_neg * pa
        za = zs[ia]
        best_ib = 0
        best_d2 = tol_sq
        best_R = R_pos
        best_dth = dth_pitch
        for b_pos in (a_pos + 1):np
            ib = perm[b_pos]
            (zs[ib] - za > tol) && break
            paired[ib] && continue
            abs(rs[ib] - rs[ia]) > tol && continue
            pb = _mo_get_pt(X0, per_verts[ib])
            dp2 = dot(pb - pa_p, pb - pa_p)
            if dp2 < best_d2
                best_d2 = dp2
                best_ib = ib
                best_R = R_pos
                best_dth = dth_pitch
            end
            dn2 = dot(pb - pa_n, pb - pa_n)
            if dn2 < best_d2
                best_d2 = dn2
                best_ib = ib
                best_R = R_neg
                best_dth = -dth_pitch
            end
        end
        if best_ib > 0
            vb = per_verts[best_ib]
            paired[ia] = true
            paired[best_ib] = true
            slave_map[vb] = (va, best_R, best_dth)
        end
    end
    return nothing
end

# Helper: find adjacent cell sharing face `fv[1:n_e]` other than `prev_c`, returning matched opposite face.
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
# with pure-Hex8 gap-curtain continuation, edge-degree averaging, and smoothstep blending.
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
    @inbounds for (_, e, fi, is_fx) in raw_hex_faces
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
        push!(cols, (4, length(bl_refs), wv, ov, e, is_fx))
    end
    @inbounds for (_, e, fi, is_fx) in raw_tri_faces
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
        push!(cols, (3, length(bl_refs), wv, ov, e, is_fx))
    end

    # Direct topological extruded-stack correspondence for narrow-gap curtains:
    # retain ordered layer chains from fixed cap faces to sliding walls and match
    # perimeter lateral edges directly to adjacent non-gap fixed wall references
    # (zero BFS, zero normal-dot cutoff).
    in_gap_stack = falses(nc)
    stacks = Tuple{Int, Vector{Int}, Vector{NTuple{4, Int}}}[]
    if !isempty(slide_wall_v) && !isempty(fixed_wall_v)
        for ci in eachindex(cols)
            n_e, _, wv0, ov0, e0, is_fx = cols[ci]
            is_fx || continue
            sc = Int[e0]
            lns = NTuple{4, Int}[wv0, ov0]
            co = ov0
            ce = e0
            hit = false
            for _ in 1:k_gap
                all_sl = true
                for k in 1:n_e
                    if !(co[k] in slide_wall_v)
                        all_sl = false
                        break
                    end
                end
                if all_sl
                    hit = true
                    break
                end
                ne, _, no = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                ne == 0 && break
                push!(sc, ne)
                push!(lns, no)
                co = no
                ce = ne
            end
            if hit
                for ec in sc
                    in_gap_stack[ec] = true
                end
                push!(stacks, (n_e, sc, lns))
            end
        end
    end

    curtain_out = Tuple{
        NTuple{4, Int}, Int, Int, NTuple{4, Int}, NTuple{4, Int}, NTuple{4, T}}[]
    curtain_in = Tuple{
        NTuple{4, Int}, Int, Int, NTuple{4, Int}, NTuple{4, Int}, NTuple{4, T}}[]
    if !isempty(stacks)
        edge_to_fixed_refs = Dict{Tuple{Int, Int}, Vector{Int}}()
        for ci in eachindex(cols)
            n_e, r_idx, wv, _, e0, is_fx = cols[ci]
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
        seen_in = Set{Tuple{NTuple{4, Int}, Int}}()
        for (n_e, sc, lns) in stacks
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
                for k in 1:nl
                    e_k = sc[k]
                    fv = (lns[k][a], lns[k][b], lns[k + 1][b], lns[k + 1][a])
                    fk = _mo_canon_face4(fv[1], fv[2], fv[3], fv[4])
                    z_fv = (
                        z_chain[a, k], z_chain[b, k], z_chain[b, k + 1], z_chain[a, k + 1])
                    e_out, wv_o, ov_o = _mo_find_next_cell(zone, v_cells, fv, 4, e_k)
                    (e_out == 0 || in_gap_stack[e_out]) && continue
                    e_in_chk, wv_i, ov_i = _mo_find_next_cell(zone, v_cells, fv, 4, e_out)
                    for ri in ris
                        if !((fk, ri) in seen_out)
                            push!(seen_out, (fk, ri))
                            push!(curtain_out, (fk, ri, e_out, wv_o, ov_o, z_fv))
                        end
                        if e_in_chk == e_k && !((fk, ri) in seen_in)
                            push!(seen_in, (fk, ri))
                            push!(curtain_in, (fk, ri, e_k, wv_i, ov_i, z_fv))
                        end
                    end
                end
            end
        end
        sort!(curtain_out; by = x -> (x[1], x[2]))
        sort!(curtain_in; by = x -> (x[1], x[2]))
    end

    # Zone-global K_eff = min(k_bl, median(M_topo)) over multilayer columns only
    # (excluding m=1-only sliding wall columns and cap faces inside gap stacks).
    has_multilayer = !isempty(slide_wall_v)
    k_eff = k_bl
    if has_multilayer
        topo_depths = Int[]
        for ci in eachindex(cols)
            n_e, _, _, ov0, e0, is_fx = cols[ci]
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
        for (_, _, e0, _, ov0, _) in curtain_out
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

    # Symmetric column marching with 1/deg(u, v) edge-level averaging:
    # never kill a column due to another column claiming an edge.
    raw_stencils = _BLEdgeStencil{T}[]
    edge_deg = Dict{Tuple{Int, Int}, Int}()
    claimed_edges = Set{Tuple{Int, Int}}()
    den_s = T(max(k_eff - m_inner, 1))
    @inbounds for ci in eachindex(cols)
        n_e, r_idx, wv, ov, e0, is_fx = cols[ci]
        bf = bl_refs[r_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        ce = e0
        cw = wv
        co = ov
        m_cap = is_fx ? max_layers : 1
        for m in 1:m_cap
            (m > 1 && in_gap_stack[ce]) && break
            if m > 1
                ne, wn, on = _mo_find_next_cell(zone, v_cells, co, n_e, ce)
                (ne == 0 || in_gap_stack[ne]) && break
                ce = ne
                cw = wn
                co = on
            end
            s_val = (has_multilayer && m > m_inner) ?
                    _mo_smoothstep3(T(m - m_inner) / den_s) : zero(T)
            for k in 1:n_e
                gw, gl = cw[k], co[k]
                ek = gw < gl ? (gw, gl) : (gl, gw)
                push!(claimed_edges, ek)
                (raw_v2f[gw] == 0 && raw_v2f[gl] == 0) && continue
                edge_deg[ek] = get(edge_deg, ek, 0) + 1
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

    # Two-sided harmonic continuation across the virtual gap curtain:
    # lambda(x, z) = 0.5 + atan(x, z) / pi, s_eff = 1 - lambda * (1 - s_g4),
    # with x > 0 outward from the curtain and x < 0 inward inside gap stacks.
    function march_curtain!(curtain_list, inward::Bool)
        x_dir = inward ? -one(T) : one(T)
        @inbounds for (_, r_idx, e0, wv0, ov0, z_fv) in curtain_list
            bf = bl_refs[r_idx]
            n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
            ce = e0
            cw = wv0
            co = ov0
            x_cum = (zero(T), zero(T), zero(T), zero(T))
            for m in 1:max_layers
                if m > 1
                    ne, wn, on = _mo_find_next_cell(zone, v_cells, co, 4, ce)
                    (ne == 0 || (inward ? !in_gap_stack[ne] : in_gap_stack[ne])) && break
                    ce = ne
                    cw = wn
                    co = on
                end
                s_g4 = (has_multilayer && m > m_inner) ?
                       _mo_smoothstep3(T(m - m_inner) / den_s) : zero(T)
                x_next = ntuple(4) do k
                    x_cum[k] + x_dir * norm(_mo_get_pt(X0, co[k]) - _mo_get_pt(X0, cw[k]))
                end
                for k in 1:4
                    # Orient inward edges outward (co -> cw) so dot(n0, e0_v) > 0 matches outward.
                    gw, gl = inward ? (co[k], cw[k]) : (cw[k], co[k])
                    ek = gw < gl ? (gw, gl) : (gl, gw)
                    push!(claimed_edges, ek)
                    (raw_v2f[gw] == 0 && raw_v2f[gl] == 0) && continue
                    x_mid = T(0.5) * (x_cum[k] + x_next[k])
                    z_mid = max(z_fv[k], zero(T))
                    lam = T(0.5) + atan(x_mid, z_mid) / T(pi)
                    s_eff = one(T) - lam * (one(T) - s_g4)
                    edge_deg[ek] = get(edge_deg, ek, 0) + 1
                    e0_v = _mo_get_pt(X0, gl) - _mo_get_pt(X0, gw)
                    push!(
                        raw_stencils,
                        _BLEdgeStencil{T}(
                            r_idx, gw, gl, dot(e0_v, e0_v), one(T), s_eff, dot(n0, e0_v),
                            e0_v
                        )
                    )
                end
                x_cum = x_next
            end
        end
    end
    march_curtain!(curtain_out, false)
    march_curtain!(curtain_in, true)

    bl_edges = Vector{_BLEdgeStencil{T}}(undef, length(raw_stencils))
    @inbounds for i in eachindex(raw_stencils)
        st = raw_stencils[i]
        ek = st.gw < st.gl ? (st.gw, st.gl) : (st.gl, st.gw)
        bl_edges[i] = _BLEdgeStencil{T}(
            st.ref_idx, st.gw, st.gl, st.l0_sq, one(T) / T(edge_deg[ek]),
            st.s_blend, st.h_a, st.e0
        )
    end
    return bl_refs, bl_edges, claimed_edges
end

"""
    build_post_smoothing_plan(zone, X0, wall_verts; opts, periodic_patch_names, coord_sys, n_blades, ...) -> PostSmoothingPlan

Build the immutable offline [`PostSmoothingPlan`](@ref) for a general 3D unstructured zone.
When `slide_surface` and `slide_patch_names` are provided, interior vertices of those
surfaces slide tangentially as 2-DOF manifold nodes while remaining strictly locked to the
deformed geometry, and multi-layer boundary-layer columns (with pure-`Hex8` gap-curtain
continuation when narrow gaps exist) are marched outward from fixed walls.
"""
function build_post_smoothing_plan(
        zone::UnstructuredZone{T},
        X0::AbstractMatrix{T},
        wall_verts::AbstractVector{Int};
        opts::PostSmoothingOptions = PostSmoothingOptions(),
        periodic_patch_names::Vector{String} = String[],
        coord_sys::AbstractCoordinateSystem = CartesianCoordSystem(),
        n_blades::Int = 0,
        fixed_wall_patch_names::Vector{String} = String[],
        slide_patch_names::Vector{String} = String[],
        slide_surface::S = nothing,
        k_bl::Int = 18,
        m_inner::Int = 3,
        k_gap::Int = 24
)::PostSmoothingPlan{T, S} where {T <: AbstractFloat, S}
    nv = size(X0, 2)
    per_set = Set{String}(periodic_patch_names)
    has_slide = slide_surface !== nothing && !isempty(slide_patch_names)
    slide_pname_set = Set{String}(has_slide ? slide_patch_names : String[])

    outer_fixed = falses(nv)
    per_node_flag = falses(nv)
    slide_cand = falses(nv)
    for (pn, pv) in zone.patches
        if pn in per_set
            for v in pv.face_nodes
                per_node_flag[v] = true
            end
        elseif pn in slide_pname_set
            for v in pv.face_nodes
                slide_cand[v] = true
            end
        else
            for v in pv.face_nodes
                outer_fixed[v] = true
            end
        end
    end
    # Never slide exterior vertices outside the parametric surface domain.
    if has_slide && slide_surface isa MeridionalSlideSurface
        @inbounds for v in 1:nv
            slide_surface.is_ext[v] && slide_cand[v] && (outer_fixed[v] = true)
        end
    end

    # Match periodic pairs not touching fixed outer boundaries (interior + sliding ∩ periodic).
    slave_map = Dict{Int, Tuple{Int, SMatrix{3, 3, T, 9}, T}}()
    if coord_sys isa CylindricalCoordSystem && n_blades > 1 && !isempty(per_set)
        _mo_match_interior_periodic!(
            slave_map, zone, X0, outer_fixed, periodic_patch_names, coord_sys, n_blades
        )
    end

    fixed = copy(outer_fixed)
    for v in 1:nv
        if per_node_flag[v] && !outer_fixed[v] && !haskey(slave_map, v)
            fixed[v] = true
        end
    end
    for (_, (m, _, _)) in slave_map
        fixed[m] = false
    end

    raw_is_slide = BitVector(slide_cand[v] && !fixed[v] for v in 1:nv)
    for (s, (m, _, _)) in slave_map
        if raw_is_slide[m] || raw_is_slide[s]
            raw_is_slide[m] = true
            raw_is_slide[s] = true
        end
    end

    raw_free = Int[v for v in 1:nv if !fixed[v] && !haskey(slave_map, v)]
    n_free = length(raw_free)
    raw_v2f = zeros(Int, nv)
    for (i, v) in enumerate(raw_free)
        raw_v2f[v] = i
    end
    for (s, (m, _, _)) in slave_map
        raw_v2f[s] = raw_v2f[m]
    end

    # Build actual patch-face sets (zero fake union faces).
    if has_slide
        fx_q, fx_t, fx_v = _mo_build_patch_face_sets(zone, fixed_wall_patch_names)
        sl_q, sl_t, sl_v = _mo_build_patch_face_sets(zone, slide_patch_names)
    else
        # Backward-compatible path for callers supplying only flat wall_verts:
        # match faces strictly belonging to a single patch containing wall_verts.
        fx_q = Set{NTuple{4, Int}}()
        fx_t = Set{NTuple{3, Int}}()
        fx_v = Set{Int}(wall_verts)
        for (pn, pa) in zone.patches
            pn in per_set && continue
            any(v -> v in fx_v, pa.face_nodes) || continue
            for f in 1:n_faces(pa)
                ft = pa.face_types[f]
                fv = patch_face_vertices(pa, f)
                if ft == CGNS_QUAD_4 && all(v -> v in fx_v, fv)
                    push!(fx_q, _mo_canon_face4(fv[1], fv[2], fv[3], fv[4]))
                elseif ft == CGNS_TRI_3 && all(v -> v in fx_v, fv)
                    push!(fx_t, _mo_canon_face3(fv[1], fv[2], fv[3]))
                end
            end
        end
        # Fallback if synthetic test zone carries no boundary patches on wall_verts
        if isempty(fx_q) && isempty(fx_t) && !isempty(fx_v)
            for e in 1:n_cells(zone)
                ct = zone.cell_types[e]
                cv = cell_vertices(zone, e)
                if ct == CGNS_HEXA_8
                    for ft in _MO_HEX_FACES
                        all(k -> cv[ft[k]] in fx_v, 1:4) && push!(
                            fx_q, _mo_canon_face4(cv[ft[1]], cv[ft[2]], cv[ft[3]], cv[ft[4]])
                        )
                    end
                elseif ct == CGNS_PENTA_6
                    for ft in _MO_PEN_TRI_FACES
                        all(k -> cv[ft[k]] in fx_v, 1:3) && push!(
                            fx_t, _mo_canon_face3(cv[ft[1]], cv[ft[2]], cv[ft[3]])
                        )
                    end
                end
            end
        end
        sl_q = Set{NTuple{4, Int}}()
        sl_t = Set{NTuple{3, Int}}()
        sl_v = Set{Int}()
    end

    bl_refs, bl_edges, claimed_bl = _mo_build_marched_bl!(
        zone, X0, fx_q, fx_t, fx_v, sl_q, sl_t, sl_v, raw_v2f;
        k_bl = k_bl, m_inner = m_inner, k_gap = k_gap
    )

    edge_set = Set{Tuple{Int, Int}}()
    @inbounds for e in 1:n_cells(zone)
        ct = zone.cell_types[e]
        cv = cell_vertices(zone, e)
        et = ct == CGNS_HEXA_8 ? _MO_HEX_EDGES :
             ct == CGNS_PENTA_6 ? _MO_PEN_EDGES :
             ct == CGNS_TETRA_4 ? _MO_TET_EDGES :
             ct == CGNS_PYRA_5 ? _MO_PYR_EDGES : ()
        for (va, vb) in et
            ga, gb = cv[va], cv[vb]
            push!(edge_set, ga < gb ? (ga, gb) : (gb, ga))
        end
    end

    core_u = Int[]
    core_v = Int[]
    sizehint!(core_u, length(edge_set))
    sizehint!(core_v, length(edge_set))
    raw_adj = [Int[] for _ in 1:n_free]
    for (u, v) in sort!(collect(edge_set))
        fu = raw_v2f[u]
        fv = raw_v2f[v]
        (fu == 0 && fv == 0) && continue
        ((u, v) in claimed_bl) && continue
        push!(core_u, u)
        push!(core_v, v)
        if fu > 0 && fv > 0 && fu != fv
            push!(raw_adj[fu], fv)
            push!(raw_adj[fv], fu)
        end
    end
    for be in bl_edges
        fw = raw_v2f[be.gw]
        fl = raw_v2f[be.gl]
        if fw > 0 && fl > 0 && fw != fl
            push!(raw_adj[fw], fl)
            push!(raw_adj[fl], fw)
        end
    end

    # Build corner validity table for dynamic active-corner face-diagonal assembly.
    # Static RCM ordering and lower-triangular CSR stay compact (edge-only).
    t_sj = T(opts.target_scaled_jacobian)
    cor_list_v = NTuple{4, Int}[]
    cor_s = T[]
    cor_tau0 = T[]
    cor_eps_sq = T[]
    @inbounds for e in 1:n_cells(zone)
        ct = zone.cell_types[e]
        ctup = ct == CGNS_HEXA_8 ? _MO_HEX_CORNERS :
               ct == CGNS_PENTA_6 ? _MO_PEN_CORNERS :
               ct == CGNS_TETRA_4 ? _MO_TET_CORNERS :
               ct == CGNS_PYRA_5 ? _MO_PYR_CORNERS : ()
        isempty(ctup) && continue
        cv = cell_vertices(zone, e)
        for (ci, (a, b, c, d)) in enumerate(ctup)
            ga, gb, gc, gd = cv[a], cv[b], cv[c], cv[d]
            p0 = _mo_get_pt(X0, ga)
            e1 = _mo_get_pt(X0, gb) - p0
            e2 = _mo_get_pt(X0, gc) - p0
            e3 = _mo_get_pt(X0, gd) - p0
            l_ref = max((norm(e1) + norm(e2) + norm(e3)) / T(3), T(1.0e-12))
            eps_sq = (T(1.0e-12) * l_ref)^2
            det0 = dot(e1, cross(e2, e3))
            den0 = sqrt((dot(e1, e1) + eps_sq) * (dot(e2, e2) + eps_sq) *
                        (dot(e3, e3) + eps_sq))
            sj0 = det0 / max(den0, T(1.0e-30))
            if det0 <= zero(T) || !isfinite(sj0)
                throw(ArgumentError(
                    "Invalid baseline reference orientation in zone \"$(zone.name)\": " *
                    "cell=$(e) cell_type=$(Int(ct)) corner=$(ci) verts=($(ga), $(gb), $(gc), $(gd)) " *
                    "scaled_jacobian=$(sj0). Post-smoothing requires positive canonical reference " *
                    "orientation; repair the baseline mesh explicitly before building a smoothing plan."
                ))
            end
            fa, fb, fc, fd = raw_v2f[ga], raw_v2f[gb], raw_v2f[gc], raw_v2f[gd]
            (fa == 0 && fb == 0 && fc == 0 && fd == 0) && continue
            push!(cor_list_v, (ga, gb, gc, gd))
            push!(cor_s, one(T))
            push!(cor_tau0, min(t_sj, max(T(0.5) * sj0, T(1.0e-6))))
            push!(cor_eps_sq, eps_sq)
        end
    end
    for i in 1:n_free
        sort!(unique!(raw_adj[i]))
    end

    id3 = SMatrix{3, 3, T, 9}(I)
    rcm = _mo_rcm_order(raw_adj)
    free_verts = Int[raw_free[rcm[k]] for k in 1:n_free]
    v2dof = zeros(Int, nv)
    is_slave = falses(nv)
    is_sliding = falses(nv)
    v_rot = fill(id3, nv)
    for k in 1:n_free
        v = free_verts[k]
        v2dof[v] = k
        is_sliding[v] = raw_is_slide[v]
    end
    slave_verts = Int[]
    slave_master = Int[]
    slave_rot = SMatrix{3, 3, T, 9}[]
    slave_dth = T[]
    for (s, (m, R, dth)) in sort!(collect(slave_map); by = first)
        dm = v2dof[m]
        dm > 0 || continue
        v2dof[s] = dm
        is_slave[s] = true
        is_sliding[s] = is_sliding[m]
        v_rot[s] = R
        push!(slave_verts, s)
        push!(slave_master, m)
        push!(slave_rot, R)
        push!(slave_dth, dth)
    end

    nc = length(cor_list_v)
    cor_v = Matrix{Int}(undef, 4, nc)
    @inbounds for i in 1:nc
        t = cor_list_v[i]
        cor_v[1, i] = t[1]
        cor_v[2, i] = t[2]
        cor_v[3, i] = t[3]
        cor_v[4, i] = t[4]
    end

    # Compact cache-friendly edge-only lower-triangular CSR (active corner face-diagonals
    # are merged dynamically only when n_act > 0, keeping working set in L2/SLC cache).
    adj_rcm = [Int[] for _ in 1:n_free]
    for k in eachindex(core_u)
        du = v2dof[core_u[k]]
        dv = v2dof[core_v[k]]
        if du > 0 && dv > 0 && du != dv
            lo, hi = du < dv ? (du, dv) : (dv, du)
            push!(adj_rcm[lo], hi)
        end
    end
    for be in bl_edges
        dw = v2dof[be.gw]
        dl = v2dof[be.gl]
        if dw > 0 && dl > 0 && dw != dl
            lo, hi = dw < dl ? (dw, dl) : (dl, dw)
            push!(adj_rcm[lo], hi)
        end
    end
    csr_colptr = Vector{Int}(undef, n_free + 1)
    csr_rowval = Int[]
    sizehint!(csr_rowval, n_free + 2 * length(core_u))
    csr_colptr[1] = 1
    for j in 1:n_free
        push!(csr_rowval, j)
        nbrs = adj_rcm[j]
        if !isempty(nbrs)
            sort!(unique!(nbrs))
            append!(csr_rowval, nbrs)
        end
        csr_colptr[j + 1] = length(csr_rowval) + 1
    end

    # Precompute unique undirected aggregated edge table (core ∪ BL, oriented u < v)
    # and O(1) CSR scatter slots for aggregated edges and all 10 corner pairs.
    n_core = length(core_u)
    n_bl = length(bl_edges)
    agg_u = copy(core_u)
    agg_v = copy(core_v)
    core_to_agg = collect(1:n_core)
    bl_to_agg = Vector{Int}(undef, n_bl)
    bl_flip = falses(n_bl)
    bl_edge_idx = Dict{Tuple{Int, Int}, Int}()
    @inbounds for bi in 1:n_bl
        be = bl_edges[bi]
        if be.gw <= be.gl
            ek = (be.gw, be.gl)
            fl = false
        else
            ek = (be.gl, be.gw)
            fl = true
        end
        bl_flip[bi] = fl
        ai = get(bl_edge_idx, ek, 0)
        if ai == 0
            push!(agg_u, ek[1])
            push!(agg_v, ek[2])
            ai = length(agg_u)
            bl_edge_idx[ek] = ai
        end
        bl_to_agg[bi] = ai
    end
    agg_slots = zeros(Int, 3, length(agg_u))
    @inbounds for k in eachindex(agg_u)
        du = v2dof[agg_u[k]]
        dv = v2dof[agg_v[k]]
        du > 0 && (agg_slots[1, k] = csr_colptr[du])
        dv > 0 && (agg_slots[2, k] = csr_colptr[dv])
        if du > 0 && dv > 0
            agg_slots[3, k] = du >= dv ?
                              _mo_find_slot_raw(csr_colptr, csr_rowval, dv, du) :
                              -_mo_find_slot_raw(csr_colptr, csr_rowval, du, dv)
        end
    end
    cor_slots = zeros(Int, 10, nc)
    pairs = ((1, 1), (1, 2), (1, 3), (1, 4), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (4, 4))
    @inbounds for c in 1:nc
        ds = (
            v2dof[cor_v[1, c]], v2dof[cor_v[2, c]], v2dof[cor_v[3, c]], v2dof[cor_v[4, c]])
        for k in 1:10
            a, b = pairs[k]
            da, db = ds[a], ds[b]
            (da > 0 && db > 0) || continue
            cor_slots[k, c] = da >= db ? _mo_find_slot_raw(csr_colptr, csr_rowval, db, da) :
                              -_mo_find_slot_raw(csr_colptr, csr_rowval, da, db)
        end
    end

    # Map each corner edge (cor_v[1,c] -> cor_v[j+1,c]) to its aggregated target index
    # (0 for fixed-fixed edges absent from agg_u/agg_v).
    agg_edge_lookup = Dict{Tuple{Int, Int}, Int}()
    sizehint!(agg_edge_lookup, 2 * length(agg_u))
    @inbounds for k in eachindex(agg_u)
        u = agg_u[k]
        v = agg_v[k]
        ek = u <= v ? (u, v) : (v, u)
        agg_edge_lookup[ek] = k
    end
    cor_edge_agg = zeros(Int, 3, nc)
    @inbounds for c in 1:nc
        ga = cor_v[1, c]
        for j in 1:3
            gb = cor_v[j + 1, c]
            ek = ga <= gb ? (ga, gb) : (gb, ga)
            cor_edge_agg[j, c] = get(agg_edge_lookup, ek, 0)
        end
    end

    return PostSmoothingPlan{T, S}(
        nv, n_free, free_verts, v2dof, is_slave, is_sliding, v_rot,
        slave_verts, slave_master, slave_rot, slave_dth, slide_surface,
        core_u, core_v, bl_refs, bl_edges,
        agg_u, agg_v, agg_slots, core_to_agg, bl_to_agg, bl_flip,
        cor_v, cor_edge_agg, cor_s, cor_tau0, cor_eps_sq,
        csr_colptr, csr_rowval, cor_slots,
        Matrix{T}(X0), n_bl, t_sj
    )
end
