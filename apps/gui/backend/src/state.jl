mutable struct SurfaceZoneCache
    name::String
    verts0::Matrix{Float64}
    verts::Matrix{Float64}
    tris::Matrix{Int}
    edges::Matrix{Int}
    vol_indices::Vector{Int}
    surf_map_indices::Vector{Int}
    patches::Vector{Dict{String, Any}}
    feature_edges::Matrix{Int}
end

function SurfaceZoneCache(
        name::String,
        verts0::Matrix{Float64},
        verts::Matrix{Float64},
        tris::Matrix{Int},
        edges::Matrix{Int},
        vol_indices::Vector{Int},
        surf_map_indices::Vector{Int},
        patches::Vector{Dict{String, Any}}
)
    return SurfaceZoneCache(
        name, verts0, verts, tris, edges, vol_indices, surf_map_indices, patches,
        zeros(Int, 2, 0)
    )
end

struct ObstacleCache
    index::Int
    name::String
    mode::String
    verts::Matrix{Float64}
    tris::Matrix{Int}
end

struct HistorySnapshot
    kind::Symbol
    config::Union{Nothing, DeformationConfig}
    baseline_coords::Vector{Matrix{Float64}}
    vol0_coords::Vector{Matrix{Float64}}
    zone_transformed::Vector{Bool}
    workflow::Union{Nothing, Dict{String, Any}}
    node_id::String
    node_spec::Dict{String, Any}
    alpha::Vector{Float64}
    cp_deltas::Matrix{Float64}
    cp_deltas_2d::Matrix{Float64}
end

function HistorySnapshot(
        config::DeformationConfig,
        baseline_coords::Vector{Matrix{Float64}},
        vol0_coords::Vector{Matrix{Float64}},
        zone_transformed::Vector{Bool},
        workflow::Union{Nothing, Dict{String, Any}}
)
    return HistorySnapshot(
        :global, config, baseline_coords, vol0_coords, zone_transformed, workflow,
        "", Dict{String, Any}(), Float64[], zeros(Float64, 3, 0), zeros(Float64, 2, 0)
    )
end

const _MAX_HISTORY_DEPTH = 30

"""
    NodeRecord

Per-node DAG execution record holding user-authored `spec`, lazy propagation status, and
isolated stage snapshots (`stage_config`, `stage_surfaces`, `stage_raw_patches`,
`stage_ffd_blocks`, `stage_cp_coords`, `stage_ref_geom`).
"""
mutable struct NodeRecord
    id::String
    kind::String
    label::String
    spec::Dict{String, Any}
    status::String
    status_message::String
    stage_config::Union{Nothing, DeformationConfig}
    stage_surfaces::Vector{SurfaceZoneCache}
    stage_raw_patches::Vector{Vector{Dict{String, Any}}}
    stage_ffd_blocks::Vector{Dict{String, Any}}
    stage_cp_coords::Vector{Vector{Float64}}
    stage_ref_geom::Vector{Dict{String, Any}}
    stage_zone_transformed::Vector{Bool}
    stage_baseline_coords::Vector{Matrix{Float64}}
    stage_baseline_quality::Vector{Dict{String, Any}}
    stage_repair_reports::Vector{Dict{String, Any}}
    stage_obstacles::Vector{ObstacleCache}
    stage_session::Union{Nothing, DeformationSession}
    last_edge_sig::Vector{Tuple{String, String}}
end

function NodeRecord(
        id::AbstractString,
        kind::AbstractString,
        label::AbstractString = kind,
        spec::Dict{String, Any} = Dict{String, Any}()
)
    return NodeRecord(
        String(id), String(kind), String(label), deepcopy(spec),
        "unconnected", "", nothing, SurfaceZoneCache[],
        Vector{Dict{String, Any}}[], Dict{String, Any}[],
        Vector{Float64}[], Dict{String, Any}[], Bool[],
        Matrix{Float64}[], Dict{String, Any}[], Dict{String, Any}[],
        ObstacleCache[], nothing,
        Tuple{String, String}[]
    )
end

"""
    GUIState

Thread-safe mutable session state backing the MeshAmoeba Web GUI REST API and binary
WebSocket endpoint.
"""
mutable struct GUIState
    lock::ReentrantLock
    config_path::String
    config::Union{Nothing, DeformationConfig}
    session::Union{Nothing, DeformationSession}
    alpha::Vector{Float64}
    cp_deltas::Matrix{Float64}
    cp_deltas_2d::Matrix{Float64}
    cp_coords::Vector{Vector{Float64}}
    cp_block_coords::Vector{Vector{Vector{Float64}}}
    surfaces::Vector{SurfaceZoneCache}
    obstacles::Vector{ObstacleCache}
    baseline_coords::Vector{Matrix{Float64}}
    zone_transformed::Vector{Bool}
    baseline_quality::Vector{Dict{String, Any}}
    repair_reports::Vector{Dict{String, Any}}
    last_constraints::Vector{Dict{String, Any}}
    last_quality::Union{Nothing, Vector{Dict{String, Any}}}
    any_violated::Bool
    constraints_stale::Bool
    volume_stale::Bool
    volume_solved::Bool
    preview_idwarp::Bool
    raw_patches::Vector{Vector{Dict{String, Any}}}
    workflow::Union{Nothing, Dict{String, Any}}
    node_records::Dict{String, NodeRecord}
    undo_stack::Vector{HistorySnapshot}
    redo_stack::Vector{HistorySnapshot}
    surf_2d_embs::Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}
    vol_2d_embs::Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}
end

function GUIState()
    return GUIState(
        ReentrantLock(), "", nothing, nothing, Float64[], zeros(Float64, 3, 0),
        zeros(Float64, 2, 0), Vector{Float64}[], Vector{Vector{Float64}}[],
        SurfaceZoneCache[], ObstacleCache[], Matrix{Float64}[], Bool[],
        Dict{String, Any}[], Dict{String, Any}[],
        Dict{String, Any}[], nothing, false, false, false, false, true,
        Vector{Dict{String, Any}}[], nothing, Dict{String, NodeRecord}(),
        HistorySnapshot[], HistorySnapshot[],
        Union{Nothing, FFDBlockEmbedding{2, Float64}}[],
        Union{Nothing, FFDBlockEmbedding{2, Float64}}[]
    )
end

function _capture_history_snapshot(st::GUIState)::HistorySnapshot
    has_tx = any(st.zone_transformed)
    b_coords = has_tx ? [copy(m) for m in st.baseline_coords] : Matrix{Float64}[]
    vol0 = if !has_tx
        Matrix{Float64}[]
    elseif st.session !== nothing
        [copy(s.X_vol0) for s in st.session.pipeline.zones]
    else
        [copy(m) for m in st.baseline_coords]
    end
    wf_copy = st.workflow === nothing ? nothing : deepcopy(st.workflow)
    return HistorySnapshot(
        deepcopy(st.config),
        b_coords,
        vol0,
        copy(st.zone_transformed),
        wf_copy
    )
end

function _clear_history!(st::GUIState)
    empty!(st.undo_stack)
    empty!(st.redo_stack)
    return nothing
end

function _commit_undo_snapshot!(st::GUIState, snap::HistorySnapshot)
    push!(st.undo_stack, snap)
    while length(st.undo_stack) > _MAX_HISTORY_DEPTH
        popfirst!(st.undo_stack)
    end
    empty!(st.redo_stack)
    return nothing
end

function _capture_node_history_snapshot(
        st::GUIState, nid::AbstractString
)::HistorySnapshot
    rec = st.node_records[nid]
    wf_copy = st.workflow === nothing ? nothing : deepcopy(st.workflow)
    return HistorySnapshot(
        :node_spec, nothing, Matrix{Float64}[], Matrix{Float64}[], Bool[], wf_copy,
        String(nid), deepcopy(rec.spec), Float64[],
        zeros(Float64, 3, 0), zeros(Float64, 2, 0)
    )
end

function _capture_deform_history_snapshot(st::GUIState)::HistorySnapshot
    return HistorySnapshot(
        :deform_state, nothing, Matrix{Float64}[], Matrix{Float64}[], Bool[], nothing,
        "", Dict{String, Any}(),
        copy(st.alpha), copy(st.cp_deltas), copy(st.cp_deltas_2d)
    )
end

function _capture_matching_snapshot(
        st::GUIState, ref_snap::HistorySnapshot
)::HistorySnapshot
    if ref_snap.kind === :node_spec && haskey(st.node_records, ref_snap.node_id)
        return _capture_node_history_snapshot(st, ref_snap.node_id)
    elseif ref_snap.kind === :deform_state
        return _capture_deform_history_snapshot(st)
    end
    return _capture_history_snapshot(st)
end

"""
    push_undo_snapshot!(st::GUIState)

Capture the current configuration, baseline/transformed coordinates, and workflow graph
onto `st.undo_stack` (trimmed to `$_MAX_HISTORY_DEPTH` entries) and clear `st.redo_stack`.
Caller must hold `st.lock`.
"""
function push_undo_snapshot!(st::GUIState)
    st.config === nothing && return nothing
    _commit_undo_snapshot!(st, _capture_history_snapshot(st))
    return nothing
end

"""
    push_node_undo_snapshot!(st::GUIState, nid::AbstractString)

Capture only node `nid`'s `spec` and the current workflow metadata onto `st.undo_stack`
so Undo reverts a single node edit without resetting FFD blocks or invalidating unrelated
workflow stages. Caller must hold `st.lock`.
"""
function push_node_undo_snapshot!(st::GUIState, nid::AbstractString)
    haskey(st.node_records, nid) || return nothing
    _commit_undo_snapshot!(st, _capture_node_history_snapshot(st, nid))
    return nothing
end

"""
    push_deform_undo_snapshot!(st::GUIState)

Capture `alpha`, `cp_deltas`, and `cp_deltas_2d` onto `st.undo_stack` for instant
deformation Undo/Redo without rebuilding the session or workflow graph. Caller must hold
`st.lock`.
"""
function push_deform_undo_snapshot!(st::GUIState)
    st.session === nothing && return nothing
    _commit_undo_snapshot!(st, _capture_deform_history_snapshot(st))
    return nothing
end

function _restore_history_snapshot!(st::GUIState, snap::HistorySnapshot)
    if snap.kind === :node_spec
        haskey(st.node_records, snap.node_id) || return nothing
        rec = st.node_records[snap.node_id]
        rec.spec = deepcopy(snap.node_spec)
        _sync_node_spec_to_workflow!(st, rec)
        _evaluate_node!(st, snap.node_id)
        _mark_descendants_outdated!(st, snap.node_id)
        return nothing
    elseif snap.kind === :deform_state
        if length(st.alpha) == length(snap.alpha)
            copyto!(st.alpha, snap.alpha)
        end
        if size(st.cp_deltas) == size(snap.cp_deltas)
            copyto!(st.cp_deltas, snap.cp_deltas)
        end
        if size(st.cp_deltas_2d) == size(snap.cp_deltas_2d)
            copyto!(st.cp_deltas_2d, snap.cp_deltas_2d)
        end
        eval_surface_and_constraints!(st)
        return nothing
    end
    snap.config === nothing && return nothing
    has_tx = any(snap.zone_transformed) &&
             length(snap.baseline_coords) == length(snap.config.mesh.zones) &&
             length(snap.vol0_coords) == length(snap.config.mesh.zones)
    st.workflow = snap.workflow === nothing ? nothing : deepcopy(snap.workflow)
    empty!(st.node_records)
    if has_tx
        st.baseline_coords = [copy(m) for m in snap.baseline_coords]
        st.zone_transformed = copy(snap.zone_transformed)
        _install_session!(
            st, snap.config, ""; preserve_alpha = false, preserve_baselines = true
        )
        _rebuild_session_with_coords!(st, [copy(m) for m in snap.vol0_coords])
    else
        _install_session!(
            st, snap.config, ""; preserve_alpha = false, preserve_baselines = false
        )
    end
    sync_node_records!(st)
    return nothing
end

function _deep_str_keys(x)
    if x isa AbstractDict
        return Dict{String, Any}(String(k) => _deep_str_keys(v) for (k, v) in x)
    elseif x isa AbstractVector
        return Any[_deep_str_keys(v) for v in x]
    elseif x isa AbstractString
        return String(x)
    end
    return x
end

@inline function _push_unique_edge!(
        edges_list::Vector{NTuple{2, Int}},
        seen::Set{Tuple{Int, Int}},
        a::Int,
        b::Int
)
    key = a < b ? (a, b) : (b, a)
    if !(key in seen)
        push!(seen, key)
        push!(edges_list, key)
    end
    return nothing
end

function _collect_cgns_bar2_edges!(
        edges_list::Vector{NTuple{2, Int}},
        seen_edges::Set{Tuple{Int, Int}},
        mesh_file::AbstractString,
        cgns_zone::AbstractString,
        node_to_local::Dict{Int, Int}
)
    p_abs = abspath(mesh_file)
    isfile(p_abs) || return nothing
    try
        MeshAmoeba._with_hdf5_cgns(p_abs) do file
            _, zone_pairs = MeshAmoeba._find_cgns_base_and_zones(file)
            target_grp = nothing
            if !isempty(cgns_zone)
                for (zname, zgrp) in zone_pairs
                    if zname == cgns_zone
                        target_grp = zgrp
                        break
                    end
                end
            end
            target_grp === nothing && !isempty(zone_pairs) &&
                (target_grp = zone_pairs[1].second)
            target_grp === nothing && return nothing
            for key in keys(target_grp)
                child = target_grp[key]
                child isa MeshAmoeba.HDF5.Group || continue
                MeshAmoeba._read_cgns_label(child) == "Elements_t" || continue
                sec_meta = read(child[" data"])
                etype = UInt8(sec_meta[1])
                if etype == UInt8(3) # BAR_2
                    conn = Int.(vec(read(child["ElementConnectivity"][" data"])))
                    for i in 1:2:(length(conn) - 1)
                        la = get(node_to_local, conn[i], 0)
                        lb = get(node_to_local, conn[i + 1], 0)
                        (la > 0 && lb > 0 && la != lb) &&
                            _push_unique_edge!(edges_list, seen_edges, la, lb)
                    end
                elseif etype == MeshAmoeba.CGNS_MIXED
                    erange = Int.(vec(read(child["ElementRange"][" data"])))
                    n_elems = erange[2] - erange[1] + 1
                    conn = Int.(vec(read(child["ElementConnectivity"][" data"])))
                    has_off = haskey(child, "ElementStartOffset")
                    offs = has_off ?
                           Int.(vec(read(child["ElementStartOffset"][" data"]))) : Int[]
                    use_off = has_off &&
                              MeshAmoeba._is_valid_mixed_offsets(offs, n_elems, length(conn))
                    idx = 1
                    for k in 1:n_elems
                        pos = use_off ? (offs[k] + 1) : idx
                        pos <= length(conn) || break
                        ecode = UInt8(conn[pos])
                        nv = MeshAmoeba._is_volume_element(ecode) ||
                             MeshAmoeba._is_surface_element(ecode) ?
                             MeshAmoeba.cgns_num_nodes(ecode) :
                             MeshAmoeba._auxiliary_num_nodes(ecode)
                        if ecode == UInt8(3) && pos + 2 <= length(conn)
                            la = get(node_to_local, conn[pos + 1], 0)
                            lb = get(node_to_local, conn[pos + 2], 0)
                            (la > 0 && lb > 0 && la != lb) &&
                                _push_unique_edge!(edges_list, seen_edges, la, lb)
                        end
                        idx = pos + 1 + nv
                    end
                end
            end
        end
    catch
        # Gracefully skip auxiliary BAR_2 extraction if file cannot be reopened as CGNS.
    end
    return nothing
end

function _extract_raw_patch_boundary_edges!(
        edges_list::Vector{NTuple{2, Int}},
        seen_edges::Set{Tuple{Int, Int}},
        zone::UnstructuredZone{Float64},
        node_to_local::Dict{Int, Int}
)
    # Strict per-raw-patch perimeter extraction: overlapping raw CGNS patches (e.g.
    # BLADE ∩ BLD HIGH) share interior faces, so inter-patch checks would emit every
    # interior edge. An unsplit edge is a true perimeter edge iff it appears once inside
    # at least one raw patch.
    for pname in sort!(collect(keys(zone.patches)))
        patch = zone.patches[pname]
        seen_in_patch = Dict{Tuple{Int, Int}, Int}()
        for f in 1:n_faces(patch)
            fv = patch_face_vertices(patch, f)
            nf = length(fv)
            nf >= 3 || continue
            for k in 1:nf
                a = fv[k]
                b = fv[k == nf ? 1 : k + 1]
                key = a < b ? (a, b) : (b, a)
                seen_in_patch[key] = get(seen_in_patch, key, 0) + 1
            end
        end
        for (key, cnt) in seen_in_patch
            cnt == 1 || continue
            la = get(node_to_local, key[1], 0)
            lb = get(node_to_local, key[2], 0)
            (la > 0 && lb > 0 && la != lb) &&
                _push_unique_edge!(edges_list, seen_edges, la, lb)
        end
    end
    return nothing
end

function _extract_raw_feature_edges(
        zc::MeshZoneConfig,
        zone::UnstructuredZone{Float64},
        node_to_local::Dict{Int, Int}
)::Matrix{Int}
    edges_list = NTuple{2, Int}[]
    seen_edges = Set{Tuple{Int, Int}}()
    p_abs = abspath(zc.mesh_file)
    got_raw = false
    if isfile(p_abs)
        try
            raw_mesh = read_mesh(
                CGNSReader(), p_abs; unit_scale = zc.unit_scale, check_conformal = false
            )
            raw_zone = nothing
            if !isempty(zc.cgns_zone)
                for rz in raw_mesh.zones
                    if rz.name == zc.cgns_zone
                        raw_zone = rz
                        break
                    end
                end
            end
            raw_zone === nothing && !isempty(raw_mesh.zones) &&
                (raw_zone = raw_mesh.zones[1])
            if raw_zone !== nothing && size(raw_zone.coords, 2) == size(zone.coords, 2)
                _extract_raw_patch_boundary_edges!(
                    edges_list, seen_edges, raw_zone, node_to_local
                )
                got_raw = true
            end
        catch
            got_raw = false
        end
        _collect_cgns_bar2_edges!(
            edges_list, seen_edges, p_abs, zc.cgns_zone, node_to_local
        )
    end
    if !got_raw || isempty(edges_list)
        _extract_raw_patch_boundary_edges!(edges_list, seen_edges, zone, node_to_local)
    end
    fe = Matrix{Int}(undef, 2, length(edges_list))
    @inbounds for (e, ed) in enumerate(edges_list)
        fe[1, e], fe[2, e] = ed
    end
    return fe
end

function _extract_all_zone_surface(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig,
        s2v::Vector{Int}
)::SurfaceZoneCache
    v2s = Dict{Int, Int}(gv => si for (si, gv) in enumerate(s2v))
    kind_map = Dict{String, String}(p.name => string(p.kind) for p in zc.patches)
    motion_map = Dict{String, String}(p.name => string(p.motion) for p in zc.patches)
    pnames = sort!(collect(keys(zone.patches)))
    node_to_local = Dict{Int, Int}()
    vol_indices = Int[]
    tris_list = NTuple{3, Int}[]
    edges_list = NTuple{2, Int}[]
    patches_meta = Dict{String, Any}[]

    local_id(gv::Int) = get!(node_to_local, gv) do
        push!(vol_indices, gv)
        length(vol_indices)
    end

    for pname in pnames
        patch = zone.patches[pname]
        t_start = length(tris_list)
        e_start = length(edges_list)
        seen_edges = Set{Tuple{Int, Int}}()
        for f in 1:n_faces(patch)
            fv = patch_face_vertices(patch, f)
            if length(fv) == 3
                i1, i2, i3 = local_id(fv[1]), local_id(fv[2]), local_id(fv[3])
                push!(tris_list, (i1, i2, i3))
                _push_unique_edge!(edges_list, seen_edges, i1, i2)
                _push_unique_edge!(edges_list, seen_edges, i2, i3)
                _push_unique_edge!(edges_list, seen_edges, i3, i1)
            elseif length(fv) == 4
                i1, i2, i3, i4 = local_id(fv[1]), local_id(fv[2]), local_id(fv[3]),
                local_id(fv[4])
                push!(tris_list, (i1, i2, i3))
                push!(tris_list, (i1, i3, i4))
                # Record only the four outer quad edges (omit the triangulation diagonal).
                _push_unique_edge!(edges_list, seen_edges, i1, i2)
                _push_unique_edge!(edges_list, seen_edges, i2, i3)
                _push_unique_edge!(edges_list, seen_edges, i3, i4)
                _push_unique_edge!(edges_list, seen_edges, i4, i1)
            end
        end
        push!(
            patches_meta,
            Dict{String, Any}(
                "name" => pname,
                "kind" => get(kind_map, pname, "boundary"),
                "motion" => get(motion_map, pname, "fixed"),
                "n_faces" => n_faces(patch),
                "tri_start" => t_start,
                "tri_count" => length(tris_list) - t_start,
                "edge_start" => e_start,
                "edge_count" => length(edges_list) - e_start
            )
        )
    end

    n_v = length(vol_indices)
    verts0 = Matrix{Float64}(undef, 3, n_v)
    surf_map_indices = Vector{Int}(undef, n_v)
    @inbounds for i in 1:n_v
        gv = vol_indices[i]
        verts0[1, i] = zone.coords[1, gv]
        verts0[2, i] = zone.coords[2, gv]
        verts0[3, i] = zone.coords[3, gv]
        surf_map_indices[i] = get(v2s, gv, 0)
    end
    tris = Matrix{Int}(undef, 3, length(tris_list))
    @inbounds for (f, t) in enumerate(tris_list)
        tris[1, f], tris[2, f], tris[3, f] = t
    end
    edges = Matrix{Int}(undef, 2, length(edges_list))
    @inbounds for (e, ed) in enumerate(edges_list)
        edges[1, e], edges[2, e] = ed
    end
    feature_edges = _extract_raw_feature_edges(zc, zone, node_to_local)
    return SurfaceZoneCache(
        zone.name, verts0, copy(verts0), tris, edges, vol_indices, surf_map_indices,
        patches_meta, feature_edges
    )
end

function _collect_obstacles(session::DeformationSession)::Vector{ObstacleCache}
    out = ObstacleCache[]
    idx = 0
    for c in session.constraints.constraints
        if c isa ObstacleContainmentConstraint
            idx += 1
            push!(
                out,
                ObstacleCache(
                    idx, c.name, string(c.mode),
                    copy(c.obs_trimesh.coords0), copy(c.obs_trimesh.tris)
                )
            )
        end
    end
    return out
end

function _ffd_edges_0based(n_cp::NTuple{3, Int})::Vector{Vector{Int}}
    nx, ny, nz = n_cp
    edges = Vector{Int}[]
    lin0(i, j, k) = (i - 1) + nx * ((j - 1) + ny * (k - 1))
    for k in 1:nz, j in 1:ny, i in 1:nx
        u = lin0(i, j, k)
        i < nx && push!(edges, [u, lin0(i + 1, j, k)])
        j < ny && push!(edges, [u, lin0(i, j + 1, k)])
        k < nz && push!(edges, [u, lin0(i, j, k + 1)])
    end
    return edges
end

function _ffd_edges_2d_0based(n_cp::NTuple{2, Int})::Vector{Vector{Int}}
    nu, nv = n_cp
    edges = Vector{Int}[]
    lin0(i, j) = (i - 1) + nu * (j - 1)
    for j in 1:nv, i in 1:nu

        u = lin0(i, j)
        i < nu && push!(edges, [u, lin0(i + 1, j)])
        j < nv && push!(edges, [u, lin0(i, j + 1)])
    end
    return edges
end

function _mat_to_pts(m::AbstractMatrix{<:Real})::Vector{Vector{Float64}}
    if size(m, 1) == 2
        return [Float64[m[1, j], m[2, j]] for j in axes(m, 2)]
    end
    return [Float64[m[1, j], m[2, j], m[3, j]] for j in axes(m, 2)]
end

function _block_base_cp_flat(b::FFDBlockConfig)::Matrix{Float64}
    if b.kind === :control_points && b.control_points !== nothing
        return reshape(b.control_points, b.dim, :)
    end
    if b.dim == 3
        bmin = SVector{3, Float64}(b.bmin[1], b.bmin[2], b.bmin[3])
        bmax = SVector{3, Float64}(b.bmax[1], b.bmax[2], b.bmax[3])
        ncp = (b.n_cp[1], b.n_cp[2], b.n_cp[3])
        degs = (b.degrees[1], b.degrees[2], b.degrees[3])
        cf = (b.clamped_faces[1], b.clamped_faces[2], b.clamped_faces[3])
        ffd = create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
        return copy(flat_control_points(ffd))
    else
        bmin = SVector{2, Float64}(b.bmin[1], b.bmin[2])
        bmax = SVector{2, Float64}(b.bmax[1], b.bmax[2])
        ncp = (b.n_cp[1], b.n_cp[2])
        degs = (b.degrees[1], b.degrees[2])
        cf = (b.clamped_faces[1], b.clamped_faces[2])
        ffd = create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
        return copy(flat_control_points(ffd))
    end
end

function _total_3d_cps(session::DeformationSession)::Int
    session.ffd_tree === nothing && return 0
    return sum(size(n.base_cp_flat, 2) for n in session.ffd_tree.nodes; init = 0)
end

function _total_2d_cps(session::DeformationSession)::Int
    session.ffd_2d === nothing && return 0
    return sum(size(n.base_cp_flat, 2) for n in session.ffd_2d.nodes; init = 0)
end

function _refresh_raw_patches!(st::GUIState)
    cfg = st.config
    if cfg === nothing
        st.raw_patches = Vector{Dict{String, Any}}[]
        return nothing
    end
    n_z = length(cfg.mesh.zones)
    out = Vector{Vector{Dict{String, Any}}}(undef, n_z)
    mesh_cache = Dict{Tuple{String, Float64}, DeformableMesh{Float64}}()
    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        p_abs = abspath(zc.mesh_file)
        if !isfile(p_abs)
            out[iz] = Dict{String, Any}[]
            continue
        end
        mkey = (p_abs, zc.unit_scale)
        raw_mesh = get!(mesh_cache, mkey) do
            read_mesh(CGNSReader(), p_abs; unit_scale = zc.unit_scale,
                check_conformal = false)
        end
        raw_zone = nothing
        if !isempty(zc.cgns_zone)
            for z in raw_mesh.zones
                if z.name == zc.cgns_zone
                    raw_zone = z
                    break
                end
            end
        end
        raw_zone === nothing && (raw_zone = raw_mesh.zones[1])
        ov = detect_cgns_patch_overlaps(raw_zone)
        pnames = sort!(collect(keys(raw_zone.patches)))
        entries = Vector{Dict{String, Any}}(undef, length(pnames))
        for (k, pn) in enumerate(pnames)
            ovs = [Dict{String, Any}("patch" => other, "shared_faces" => cnt)
                   for (other, cnt) in get(ov, pn, Tuple{String, Int}[])]
            entries[k] = Dict{String, Any}(
                "name" => pn,
                "n_faces" => n_faces(raw_zone.patches[pn]),
                "overlaps" => ovs
            )
        end
        out[iz] = entries
    end
    st.raw_patches = out
    return nothing
end

function _annotate_raw_patches(st::GUIState, iz::Int)::Vector{Dict{String, Any}}
    (st.config === nothing || iz < 1 || iz > length(st.config.mesh.zones)) &&
        return Dict{String, Any}[]
    iz <= length(st.raw_patches) || return Dict{String, Any}[]
    owner_map = Dict{String, String}()
    for p in st.config.mesh.zones[iz].patches
        if !isempty(p.cgns_atoms)
            for a in p.cgns_atoms, rn in a.include_all

                owner_map[rn] = p.name
            end
        else
            for rn in source_patch_names(p)
                owner_map[rn] = p.name
            end
        end
    end
    return [Dict{String, Any}(
                "name" => e["name"],
                "n_faces" => e["n_faces"],
                "overlaps" => e["overlaps"],
                "owned_by" => get(owner_map, e["name"], "")
            ) for e in st.raw_patches[iz]]
end

function _zone_baseline_quality_dict(
        z::UnstructuredZone{Float64}, iz::Int
)::Dict{String, Any}
    q = compute_zone_quality(z)
    return Dict{String, Any}(
        "zone_index" => iz,
        "name" => z.name,
        "min_scaled_jacobian" => q.min_scaled_jacobian,
        "min_volume" => q.min_volume,
        "min_angle_deg" => q.min_angle_deg,
        "n_inverted" => q.n_inverted,
        "n_negative_jacobian" => q.n_negative_jacobian,
        "n_cells" => n_cells(z),
        "has_invalid_cells" => (q.n_inverted > 0 || q.n_negative_jacobian > 0)
    )
end

function _repair_report_dict(rep::BaselineRepairReport)::Dict{String, Any}
    return Dict{String, Any}(
        "n_bad_before" => rep.n_bad_cells_before,
        "n_bad_after" => rep.n_bad_cells_after,
        "n_moved" => rep.n_moved_verts,
        "max_disp" => rep.max_disp,
        "min_sj_before" => rep.min_sj_before,
        "min_sj_after" => rep.min_sj_after,
        "all_repaired" => rep.repaired
    )
end

function _install_session!(
        st::GUIState,
        cfg::DeformationConfig,
        cfg_path::AbstractString;
        preserve_alpha::Bool = false,
        preserve_baselines::Bool = false,
        override_coords::Union{Nothing, Vector{Matrix{Float64}}} = nothing
)
    session = build_session(
        cfg; method = :tree, threaded = true, zone_coords = override_coords
    )
    old_n = length(st.alpha)
    n_z = length(session.mesh.zones)
    st.config_path = isempty(cfg_path) ? st.config_path : abspath(cfg_path)
    st.config = cfg
    st.session = session
    if !(preserve_alpha && old_n == session.n_dv)
        st.alpha = zeros(Float64, session.n_dv)
    end
    if session.ffd_tree !== nothing
        tot_cp = _total_3d_cps(session)
        st.cp_deltas = zeros(Float64, 3, tot_cp)
        st.cp_coords = _mat_to_pts(session.ffd_tree.nodes[1].base_cp_flat)
    else
        st.cp_deltas = zeros(Float64, 3, 0)
        st.cp_coords = Vector{Float64}[]
    end
    tot_cp2 = _total_2d_cps(session)
    st.cp_deltas_2d = zeros(Float64, 2, tot_cp2)
    if cfg.ffd !== nothing && !isempty(cfg.ffd.blocks)
        st.cp_block_coords = [_mat_to_pts(_block_base_cp_flat(b)) for b in cfg.ffd.blocks]
    else
        st.cp_block_coords = Vector{Vector{Float64}}[]
    end
    if !(preserve_baselines && length(st.baseline_coords) == n_z)
        st.baseline_coords = [copy(z.coords) for z in session.mesh.zones]
        st.zone_transformed = fill(false, n_z)
        st.repair_reports = Dict{String, Any}[Dict{String, Any}() for _ in 1:n_z]
    end
    st.baseline_quality = [_zone_baseline_quality_dict(z, iz)
                           for (iz, z) in enumerate(session.mesh.zones)]
    st.surfaces = [_extract_all_zone_surface(
                       session.mesh.zones[iz], cfg.mesh.zones[iz], session.zone_s2v[iz]
                   )
                   for iz in 1:n_z]
    st.obstacles = _collect_obstacles(session)
    st.last_quality = nothing
    st.volume_stale = false
    st.volume_solved = false
    empty!(st.surf_2d_embs)
    empty!(st.vol_2d_embs)
    if !preserve_baselines || length(st.raw_patches) != n_z
        _refresh_raw_patches!(st)
    end
    eval_surface_and_constraints!(st)
    return st
end

"""
    load_case!(st::GUIState, cfg_path::AbstractString) -> GUIState

Load a YAML configuration file, construct a fresh [`DeformationSession`](@ref), extract
per-zone surface caches and obstacle meshes, and evaluate baseline telemetry.
"""
function load_case!(st::GUIState, cfg_path::AbstractString)::GUIState
    lock(st.lock) do
        cfg = load_config(cfg_path)
        raw = MeshAmoeba.YAML.load_file(abspath(cfg_path))
        st.workflow = (raw isa AbstractDict && haskey(raw, "workflow") &&
                       raw["workflow"] isa AbstractDict) ?
                      _deep_str_keys(raw["workflow"]) : nothing
        _clear_history!(st)
        empty!(st.node_records)
        _install_session!(st, cfg, cfg_path; preserve_alpha = false,
            preserve_baselines = false)
        _seed_node_specs_from_config!(st)
    end
    return st
end

"""
    reset_state!(st::GUIState) -> Float64

Zero all design-variable values and direct control-point offsets, re-evaluate deformed
surfaces and constraints, and return the elapsed evaluation time in milliseconds.
"""
function reset_state!(st::GUIState)::Float64
    return lock(st.lock) do
        fill!(st.alpha, 0.0)
        fill!(st.cp_deltas, 0.0)
        fill!(st.cp_deltas_2d, 0.0)
        eval_surface_and_constraints!(st)
    end
end

"""
    reset_session!(st::GUIState) -> Dict{String, Any}

Reset the entire GUI backend session back to an empty blank workspace, clearing loaded
config, meshes, workflows, and undo/redo history stacks.
"""
function reset_session!(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        st.config_path = ""
        st.config = nothing
        st.session = nothing
        st.alpha = Float64[]
        st.cp_deltas = zeros(Float64, 3, 0)
        st.cp_deltas_2d = zeros(Float64, 2, 0)
        st.cp_coords = Vector{Float64}[]
        st.cp_block_coords = Vector{Vector{Float64}}[]
        st.surfaces = SurfaceZoneCache[]
        st.obstacles = ObstacleCache[]
        st.baseline_coords = Matrix{Float64}[]
        st.zone_transformed = Bool[]
        st.baseline_quality = Dict{String, Any}[]
        st.repair_reports = Dict{String, Any}[]
        st.last_constraints = Dict{String, Any}[]
        st.last_quality = nothing
        st.any_violated = false
        st.constraints_stale = false
        st.volume_stale = false
        st.volume_solved = false
        st.preview_idwarp = true
        st.raw_patches = Vector{Dict{String, Any}}[]
        st.workflow = nothing
        empty!(st.node_records)
        empty!(st.surf_2d_embs)
        empty!(st.vol_2d_embs)
        _clear_history!(st)
        _empty_state_dict()
    end
end

function _coord_sys_dict(cs)::Dict{String, Any}
    if cs isa CylindricalCoordSystem
        return Dict{String, Any}(
            "type" => "cylindrical", "origin" => collect(cs.origin),
            "axis" => collect(cs.axis)
        )
    end
    return Dict{String, Any}(
        "type" => "cartesian", "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 1.0]
    )
end

function _periodicity_dict(p)::Dict{String, Any}
    if p isa RotationalPeriodicityConfig
        return Dict{String, Any}("type" => "rotational", "n_blades" => p.n_blades)
    elseif p isa TranslationalPeriodicityConfig
        return Dict{String, Any}(
            "type" => "translational", "pitch_vector" => collect(p.pitch_vector),
            "window_periods" => p.window_periods
        )
    end
    return Dict{String, Any}("type" => "none")
end

function _idwarp_dict(iw)
    iw === nothing && return nothing
    ps = iw.post_smoothing
    ps_d = Dict{String, Any}(
        "enabled" => ps.enabled,
        "target_scaled_jacobian" => ps.target_scaled_jacobian,
        "bl_weight" => ps.bl_weight,
        "untangle_weight" => ps.untangle_weight,
        "grad_tol" => ps.grad_tol,
        "max_newton_iter" => ps.max_newton_iter
    )
    return Dict{String, Any}(
        "rotation_extractor" => string(iw.rotation_extractor),
        "a_exp" => iw.a_exp, "b_exp" => iw.b_exp, "alpha" => iw.alpha,
        "l_def_factor" => iw.l_def_factor, "leaf_size" => iw.leaf_size,
        "error_tol" => iw.error_tol, "pushup_mode" => string(iw.pushup_mode),
        "n_chunks" => iw.n_chunks, "post_smoothing" => ps_d
    )
end

function _clearances_dict(z::MeshZoneConfig)::Vector{Dict{String, Any}}
    return [Dict{String, Any}(
                "endwall" => string(cl.endwall),
                "endwall_patch" => cl.endwall_patch,
                "patches" => copy(cl.patches),
                "mode" => string(cl.mode),
                "clearance" => cl.clearance
            ) for cl in z.clearances]
end

function _resolved_boundaries_dict(cfg::DeformationConfig)::Dict{String, Any}
    deforming = String[]
    sliding = String[]
    fixed = String[]
    periodic = String[]
    symmetry = String[]
    mixing_plane = String[]
    internal = String[]
    walls = String[]
    for z in cfg.mesh.zones
        pref = length(cfg.mesh.zones) > 1 ? "$(z.name):" : ""
        for p in z.patches
            label = "$(pref)$(p.name)"
            p.motion === :deform && push!(deforming, label)
            p.motion === :slide && push!(sliding, label)
            p.motion === :fixed && push!(fixed, label)
            p.kind === :periodic && push!(periodic, label)
            p.kind === :symmetry && push!(symmetry, label)
            p.kind === :mixing_plane && push!(mixing_plane, label)
            p.kind === :internal && push!(internal, label)
            is_wall_patch(p) && push!(walls, label)
        end
    end
    return Dict{String, Any}(
        "deforming" => deforming,
        "sliding" => sliding,
        "fixed" => fixed,
        "periodic" => periodic,
        "symmetry" => symmetry,
        "mixing_plane" => mixing_plane,
        "internal" => internal,
        "walls" => walls
    )
end

function _output_dict(out::OutputConfig)::Dict{String, Any}
    return Dict{String, Any}(
        "directory" => out.directory, "cgns_export" => out.cgns_export,
        "cgns_filename" => out.cgns_filename, "vtk_export" => out.vtk_export,
        "vtk_surface" => out.vtk_surface, "vtk_volume" => out.vtk_volume
    )
end

function _ffd_state_dict(st::GUIState)
    (st.session === nothing || st.session.ffd_tree === nothing) && return nothing
    node = st.session.ffd_tree.nodes[1]
    p0 = node.base_cp_flat
    bmin = [minimum(@view p0[d, :]) for d in 1:3]
    bmax = [maximum(@view p0[d, :]) for d in 1:3]
    blk_kind = "box"
    if st.config !== nothing && st.config.ffd !== nothing
        b1 = findfirst(b -> b.dim == 3, st.config.ffd.blocks)
        b1 !== nothing && (blk_kind = string(st.config.ffd.blocks[b1].kind))
    end
    return Dict{String, Any}(
        "name" => node.block.name, "kind" => blk_kind, "n_cp" => collect(node.n_cp),
        "degrees" => collect(node.degrees), "bmin" => bmin, "bmax" => bmax,
        "cp_coords0" => _mat_to_pts(p0), "cp_coords" => st.cp_coords,
        "edges" => _ffd_edges_0based(node.n_cp)
    )
end

function _ffd_blocks_dict(st::GUIState)::Vector{Dict{String, Any}}
    (st.config === nothing || st.config.ffd === nothing) && return Dict{String, Any}[]
    ffd_cfg = st.config.ffd
    cpl_map = Dict{String, NestedCouplingConfig}(c.block_name => c
    for c in ffd_cfg.couplings)
    out = Dict{String, Any}[]
    off3 = 0
    for (idx, b) in enumerate(ffd_cfg.blocks)
        p0_flat = _block_base_cp_flat(b)
        cp0 = _mat_to_pts(p0_flat)
        cpd = idx <= length(st.cp_block_coords) ? st.cp_block_coords[idx] : cp0
        bmin = [minimum(@view p0_flat[d, :]) for d in 1:b.dim]
        bmax = [maximum(@view p0_flat[d, :]) for d in 1:b.dim]
        cpl = get(cpl_map, b.name, NestedCouplingConfig(b.name, "", :root))
        edges = b.dim == 3 ? _ffd_edges_0based((b.n_cp[1], b.n_cp[2], b.n_cp[3])) :
                _ffd_edges_2d_0based((b.n_cp[1], b.n_cp[2]))
        cp_off = b.dim == 3 ? off3 : -1
        b.dim == 3 && (off3 += size(p0_flat, 2))
        cp_eval_flat = if length(cpd) == size(p0_flat, 2)
            m = Matrix{Float64}(undef, b.dim, length(cpd))
            @inbounds for j in eachindex(cpd), d in 1:b.dim

                m[d, j] = cpd[j][d]
            end
            m
        else
            p0_flat
        end
        bcurves = sample_ffd_boundary_curves(b, cp_eval_flat)
        push!(
            out,
            Dict{String, Any}(
                "index" => idx, "name" => b.name, "kind" => string(b.kind), "dim" => b.dim,
                "bmin" => bmin, "bmax" => bmax, "n_cp" => copy(b.n_cp),
                "degrees" => copy(b.degrees),
                "clamped_faces" => [Int[p[1], p[2]] for p in b.clamped_faces],
                "parent" => cpl.parent_name, "nesting_mode" => string(cpl.mode),
                "bind" => Dict{String, Any}(
                    "kind" => string(b.bind.kind),
                    "targets" => copy(b.bind.targets),
                    "free_exterior" => copy(b.bind.free_exterior)
                ),
                "cp_coords0" => cp0, "cp_coords" => cpd, "edges" => edges,
                "cp_offset" => cp_off, "boundary_curves" => bcurves
            )
        )
    end
    return out
end

function _empty_state_dict()::Dict{String, Any}
    return Dict{String, Any}(
        "ok" => true, "config_path" => "",
        "metadata" => Dict("name" => "empty", "description" => ""),
        "coordinate_system" => _coord_sys_dict(CartesianCoordSystem()),
        "bc_schema" => MeshAmoeba.patch_bc_schema(CartesianCoordSystem()),
        "zones" => [], "ref_geom" => [], "ffd" => nothing, "ffd_blocks" => [],
        "design_variables" => [],
        "resolved_boundaries" => Dict{String, Any}(
            "deforming" => String[], "sliding" => String[], "fixed" => String[],
            "periodic" => String[], "symmetry" => String[],
            "mixing_plane" => String[], "internal" => String[], "walls" => String[]
        ),
        "surface_constraints" => [], "constraints" => [], "obstacles" => [],
        "idwarp" => nothing, "output" => nothing, "last_quality" => nothing,
        "any_violated" => false, "constraints_stale" => false,
        "volume_stale" => false, "volume_solved" => false, "preview_idwarp" => true,
        "has_moving_patches" => false, "alpha" => Float64[],
        "n_threads" => Threads.nthreads(),
        "workflow" => nothing, "node_statuses" => Dict{String, Any}(),
        "can_undo" => false, "can_redo" => false
    )
end

"""
    state_dict(st::GUIState) -> Dict{String, Any}

Build a JSON-serializable snapshot dictionary for `GET /api/state`.
"""
function state_dict(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) && return _empty_state_dict()
        cfg, sess = st.config, st.session
        zones = [Dict{String, Any}(
                     "zone_index" => iz, "name" => z.name, "n_nodes" => n_nodes(z),
                     "n_cells" => n_cells(z), "source_path" => cfg.mesh.zones[iz].mesh_file,
                     "transformed" =>
                         iz <= length(st.zone_transformed) ? st.zone_transformed[iz] :
                         false,
                     "baseline_quality" =>
                         iz <= length(st.baseline_quality) ? st.baseline_quality[iz] :
                         nothing,
                     "repair_report" =>
                         (iz <= length(st.repair_reports) &&
                          !isempty(st.repair_reports[iz])) ? st.repair_reports[iz] :
                         nothing,
                     "periodicity" => _periodicity_dict(cfg.mesh.zones[iz].periodicity),
                     "periodicity_applied" =>
                         !(cfg.mesh.zones[iz].periodicity isa NoPeriodicity) &&
                         any(p -> p.kind === :periodic && !isempty(p.partner),
                             cfg.mesh.zones[iz].patches),
                     "clearances" => _clearances_dict(cfg.mesh.zones[iz]),
                     "symmetry_planes" => [Dict{String, Any}(
                          "name" => sp.name, "origin" => collect(sp.origin),
                          "normal" => collect(sp.normal), "patches" => copy(sp.patches)
                      ) for sp in cfg.mesh.zones[iz].symmetry_planes],
                     "patches" => [Dict{String, Any}(
                          "name" => p.name, "cgns_patch" => p.cgns_patch,
                          "cgns_patches" => source_patch_names(p),
                          "cgns_atoms" => [Dict{String, Any}(
                               "include" => copy(a.include_all),
                               "exclude" => copy(a.exclude_any)
                           ) for a in p.cgns_atoms],
                          "kind" => string(p.kind),
                          "motion" => string(p.motion),
                          "partner" => p.partner,
                          "locked" => false,
                          "n_faces" =>
                              haskey(z.patches, p.name) ?
                              n_faces(z.patches[p.name]) : 0
                      ) for p in cfg.mesh.zones[iz].patches],
                     "raw_patches" => _annotate_raw_patches(st, iz)
                 ) for (iz, z) in enumerate(sess.mesh.zones)]
        ref_geom = [Dict{String, Any}(
                        "name" => r.name, "kind" => string(r.kind),
                        "origin" => collect(r.origin), "vector" => collect(r.vector),
                        "points" => _mat_to_pts(r.points),
                        "dependencies" => copy(r.dependencies)
                    ) for r in cfg.ref_geom]
        dvs = Dict{String, Any}[]
        off = 0
        for (i, dvc) in enumerate(cfg.design_variables)
            np = n_params(sess.design_vars[i])
            vals = st.alpha[(off + 1):(off + np)]
            off += np
            lo, hi = dvc.bounds
            bnds = (isfinite(lo) && isfinite(hi)) ? Float64[lo, hi] : nothing
            push!(dvs,
                Dict{String, Any}(
                    "name" => dvc.name, "kind" => string(dvc.kind),
                    "target_indices" => copy(dvc.target_indices),
                    "components" => copy(dvc.components), "origin" => collect(dvc.origin),
                    "axis" => collect(dvc.axis), "ref_axis" => dvc.ref_axis,
                    "scale" => dvc.scale, "scale_mask" => collect(dvc.scale_mask),
                    "bounds" => bnds, "n_params" => np, "values" => vals
                ))
        end
        scs = [Dict{String, Any}(
                   "name" => sc.name, "kind" => string(sc.kind),
                   "patches" => copy(sc.patch_names),
                   "src_indices" => copy(sc.src_indices),
                   "mirror_indices" => copy(sc.mirror_indices),
                   "clamped_indices" => copy(sc.clamped_indices),
                   "node_indices" => copy(sc.node_indices),
                   "origin" => collect(sc.origin), "normal" => collect(sc.normal),
                   "ref_plane" => sc.ref_plane
               ) for sc in cfg.surface_constraints]
        c_full = Dict{String, Any}[]
        for (i, cc) in enumerate(cfg.constraints)
            rep = i <= length(st.last_constraints) ? st.last_constraints[i] :
                  Dict{String, Any}("values" => Float64[], "violated" => false,
                "topologically_valid" => nothing, "message" => "")
            push!(c_full,
                Dict{String, Any}(
                    "name" => cc.name, "type" => string(cc.type),
                    "surface_patches" => copy(cc.surface_patches),
                    "aggregation" => string(cc.aggregation), "ks_rho" => cc.ks_rho,
                    "relative" => cc.relative, "sense" => string(cc.sense),
                    "has_min" => cc.has_min, "min_value" =>
                        cc.has_min ? cc.min_value : nothing,
                    "has_max" => cc.has_max, "max_value" =>
                        cc.has_max ? cc.max_value : nothing,
                    "projection_dir" => copy(cc.projection_dir),
                    "grid_samples" => copy(cc.grid_samples),
                    "points" => [copy(p) for p in cc.points],
                    "curve_ref" => cc.curve_ref, "plane_ref" => cc.plane_ref,
                    "mode" => cc.mode === :none ? "" : string(cc.mode),
                    "obstacle_file" => cc.obstacle_file,
                    "obstacle_unit" => cc.obstacle_unit,
                    "obstacle_scale" => cc.obstacle_scale,
                    "min_clearance" => cc.min_clearance,
                    "normalize_ks" => cc.normalize_ks,
                    "values" => rep["values"], "violated" => rep["violated"],
                    "topologically_valid" => rep["topologically_valid"],
                    "message" => rep["message"]
                ))
        end
        obs = [Dict{String, Any}(
                   "index" => o.index, "name" => o.name, "mode" => o.mode,
                   "n_verts" => size(o.verts, 2), "n_tris" => size(o.tris, 2)
               ) for o in st.obstacles]
        return Dict{String, Any}(
            "ok" => true, "config_path" => st.config_path,
            "metadata" => Dict(
                "name" => cfg.metadata.name, "description" => cfg.metadata.description
            ),
            "coordinate_system" => _coord_sys_dict(cfg.mesh.coordinate_system),
            "bc_schema" => MeshAmoeba.patch_bc_schema(cfg.mesh.coordinate_system),
            "zones" => zones, "ref_geom" => ref_geom, "ffd" => _ffd_state_dict(st),
            "ffd_blocks" => _ffd_blocks_dict(st),
            "resolved_boundaries" => _resolved_boundaries_dict(cfg),
            "design_variables" => dvs, "surface_constraints" => scs,
            "constraints" => c_full, "obstacles" => obs,
            "idwarp" => _idwarp_dict(cfg.idwarp), "output" => _output_dict(cfg.output),
            "last_quality" => st.last_quality, "any_violated" => st.any_violated,
            "constraints_stale" => st.constraints_stale,
            "volume_stale" => st.volume_stale,
            "volume_solved" => st.volume_solved,
            "preview_idwarp" => st.preview_idwarp,
            "has_moving_patches" => any(
                any(p -> p.motion === :deform, z.patches) for z in cfg.mesh.zones
            ),
            "alpha" => copy(st.alpha),
            "n_threads" => Threads.nthreads(),
            "workflow" => st.workflow === nothing ? nothing : deepcopy(st.workflow),
            "node_statuses" => Dict{String, Any}(
                nid => Dict{String, Any}(
                    "status" => r.status, "message" => r.status_message
                ) for (nid, r) in st.node_records
            ),
            "can_undo" => !isempty(st.undo_stack),
            "can_redo" => !isempty(st.redo_stack)
        )
    end
end
