const _DAG_UNIT_SCALES = Dict{String, Float64}(
    "m" => 1.0, "cm" => 1.0e-2, "mm" => 1.0e-3, "in" => 0.0254
)

function _node_spec_from_wf_node(rn)::Dict{String, Any}
    rdata = get(rn, "data", nothing)
    if rdata isa AbstractDict && haskey(rdata, "spec") && rdata["spec"] isa AbstractDict
        return _deep_str_keys(rdata["spec"])
    end
    return Dict{String, Any}()
end

function _sync_node_spec_to_workflow!(st::GUIState, rec::NodeRecord)
    st.workflow === nothing && return nothing
    for n in get(st.workflow, "nodes", Any[])
        if n isa AbstractDict && String(get(n, "id", "")) == rec.id
            d = get!(n, "data", Dict{String, Any}())
            if d isa AbstractDict
                d["spec"] = deepcopy(rec.spec)
                d["status"] = rec.status
                d["statusMessage"] = rec.status_message
            end
            break
        end
    end
    return nothing
end

function _resync_all_node_specs_to_workflow!(st::GUIState)
    st.workflow === nothing && return nothing
    for rec in values(st.node_records)
        _sync_node_spec_to_workflow!(st, rec)
    end
    return nothing
end

function _node_statuses_dict(st::GUIState)::Dict{String, Any}
    return Dict{String, Any}(
        nid => Dict{String, Any}("status" => r.status, "message" => r.status_message)
    for (nid, r) in st.node_records
    )
end

function _incoming_edge_sig(
        st::GUIState, nid::AbstractString
)::Vector{Tuple{String, String}}
    sig = Tuple{String, String}[]
    for e in _dag_edges(st)
        String(get(e, "target", "")) == nid || continue
        src = String(get(e, "source", ""))
        haskey(st.node_records, src) || continue
        pk = if haskey(e, "data") && e["data"] isa AbstractDict &&
                haskey(e["data"], "portKind")
            String(e["data"]["portKind"])
        else
            _infer_port_kind(String(get(e, "targetHandle", "")))
        end
        push!(sig, (src, pk))
    end
    sort!(sig)
    return sig
end

function _has_required_inputs(st::GUIState, rec::NodeRecord)::Tuple{Bool, String}
    k = rec.kind
    if k == "import_mesh"
        path = strip(String(get(rec.spec, "path", "")))
        return (!isempty(path), "No CGNS file selected.")
    elseif k in ("define_2d_ffd", "define_3d_ffd", "surface_projection")
        has_mesh = !isempty(_upstream_ids(st, rec.id; port_kind = "mesh"))
        return (has_mesh, "Connect an upstream Mesh.")
    elseif k == "define_design_variables"
        has_ffd = !isempty(_upstream_ids(st, rec.id; port_kind = "ffd"))
        return (has_ffd, "Connect an upstream FFD.")
    elseif k == "mesh_assembly"
        has_mesh = !isempty(_upstream_ids(st, rec.id; port_kind = "mesh"))
        return (has_mesh, "Connect at least one upstream Mesh.")
    else
        has_mesh = !isempty(_upstream_ids(st, rec.id; port_kind = "mesh"))
        return (has_mesh, "Connect an upstream Mesh.")
    end
end

"""
    sync_node_records!(st::GUIState)

Synchronize `st.node_records` with `st.workflow["nodes"]`, creating records for new nodes,
updating labels/kinds, pruning removed node IDs, and reconciling `"unconnected"` /
`"outdated"` statuses when incoming edges change. Caller must hold `st.lock`.
"""
function sync_node_records!(st::GUIState)
    if st.workflow === nothing
        empty!(st.node_records)
        return nothing
    end
    nodes = get(st.workflow, "nodes", Any[])
    live_ids = Set{String}()
    for rn in nodes
        rn isa AbstractDict || continue
        nid = String(get(rn, "id", ""))
        isempty(nid) && continue
        push!(live_ids, nid)
        ntype = String(get(rn, "type", ""))
        rdata = get(rn, "data", Dict{String, Any}())
        lbl = rdata isa AbstractDict ? String(get(rdata, "label", ntype)) : ntype
        if haskey(st.node_records, nid)
            rec = st.node_records[nid]
            rec.kind = ntype
            rec.label = lbl
            if rdata isa AbstractDict && haskey(rdata, "spec") &&
               rdata["spec"] isa AbstractDict && !isempty(rdata["spec"]) &&
               isempty(rec.spec)
                rec.spec = _deep_str_keys(rdata["spec"])
            end
        else
            st.node_records[nid] = NodeRecord(
                nid, ntype, lbl, _node_spec_from_wf_node(rn)
            )
        end
    end
    for nid in collect(keys(st.node_records))
        !(nid in live_ids) && delete!(st.node_records, nid)
    end
    # Reconcile edge-driven readiness in topological order so newly added or wired
    # nodes never stay falsely green ("ready") with empty stage caches.
    dirty_ids = Set{String}()
    for uid in _topo_order_all(st)
        rec = st.node_records[uid]
        sig = _incoming_edge_sig(st, uid)
        ok_in, missing_msg = _has_required_inputs(st, rec)
        if !ok_in
            _clear_record_stage!(rec)
            rec.status = "unconnected"
            rec.status_message = missing_msg
            rec.last_edge_sig = sig
            push!(dirty_ids, uid)
            _sync_node_spec_to_workflow!(st, rec)
            continue
        end
        edge_changed = rec.last_edge_sig != sig
        up_dirty = any(
            src -> begin
                (src in dirty_ids) && return true
                haskey(st.node_records, src) || return false
                st.node_records[src].status in ("unconnected", "outdated", "error")
            end,
            first.(sig))
        if edge_changed || up_dirty || rec.stage_config === nothing ||
           rec.status == "unconnected"
            if rec.status != "error" || edge_changed
                rec.status = "outdated"
                rec.status_message = edge_changed ?
                                     "Input changed — update required." :
                                     (up_dirty ?
                                      "Upstream changed — update required." :
                                      "Stage not yet updated.")
            end
            push!(dirty_ids, uid)
            _sync_node_spec_to_workflow!(st, rec)
        end
    end
    return nothing
end

function _dag_edges(st::GUIState)::Vector{Dict{String, Any}}
    st.workflow === nothing && return Dict{String, Any}[]
    raw = get(st.workflow, "edges", Any[])
    return Dict{String, Any}[Dict{String, Any}(String(k) => v for (k, v) in e)
                             for e in raw if e isa AbstractDict]
end

function _upstream_ids(
        st::GUIState, node_id::AbstractString;
        port_kind::Union{Nothing, String} = nothing
)::Vector{String}
    out = String[]
    for e in _dag_edges(st)
        String(get(e, "target", "")) == node_id || continue
        if port_kind !== nothing
            pk = if haskey(e, "data") && e["data"] isa AbstractDict &&
                    haskey(e["data"], "portKind")
                String(e["data"]["portKind"])
            else
                _infer_port_kind(String(get(e, "targetHandle", "")))
            end
            pk == port_kind || continue
        end
        src = String(get(e, "source", ""))
        haskey(st.node_records, src) && push!(out, src)
    end
    return out
end

function _downstream_ids(st::GUIState, node_id::AbstractString)::Vector{String}
    out = String[]
    for e in _dag_edges(st)
        if String(get(e, "source", "")) == node_id
            dst = String(get(e, "target", ""))
            haskey(st.node_records, dst) && !(dst in out) && push!(out, dst)
        end
    end
    return out
end

function _mark_descendants_outdated!(st::GUIState, root_id::AbstractString)
    seen = Set{String}([String(root_id)])
    queue = _downstream_ids(st, root_id)
    while !isempty(queue)
        nid = popfirst!(queue)
        nid in seen && continue
        push!(seen, nid)
        rec = st.node_records[nid]
        if rec.status != "unconnected"
            rec.status = "outdated"
            rec.status_message = "Upstream changed — update required."
            _sync_node_spec_to_workflow!(st, rec)
        end
        for nxt in _downstream_ids(st, nid)
            nxt in seen || push!(queue, nxt)
        end
    end
    return nothing
end

function _topo_order_subset(st::GUIState, ids::Set{String})::Vector{String}
    adj = Dict{String, Vector{String}}(nid => String[] for nid in ids)
    indeg = Dict{String, Int}(nid => 0 for nid in ids)
    for e in _dag_edges(st)
        src = String(get(e, "source", ""))
        dst = String(get(e, "target", ""))
        if (src in ids) && (dst in ids) && src != dst
            push!(adj[src], dst)
            indeg[dst] += 1
        end
    end
    q = sort!(String[nid for nid in ids if indeg[nid] == 0])
    order = String[]
    while !isempty(q)
        u = popfirst!(q)
        push!(order, u)
        for v in adj[u]
            indeg[v] -= 1
            indeg[v] == 0 && push!(q, v)
        end
    end
    if length(order) < length(ids)
        for nid in sort!(collect(ids))
            !(nid in order) && push!(order, nid)
        end
    end
    return order
end

function _topo_order_ancestors(st::GUIState, target_id::AbstractString)::Vector{String}
    needed = Set{String}([String(target_id)])
    stack = String[String(target_id)]
    while !isempty(stack)
        cur = pop!(stack)
        for up in _upstream_ids(st, cur)
            if !(up in needed)
                push!(needed, up)
                push!(stack, up)
            end
        end
    end
    return _topo_order_subset(st, needed)
end

function _topo_order_all(st::GUIState)::Vector{String}
    return _topo_order_subset(st, Set{String}(keys(st.node_records)))
end

function _clear_record_stage!(rec::NodeRecord)
    rec.stage_config = nothing
    rec.stage_surfaces = SurfaceZoneCache[]
    rec.stage_raw_patches = Vector{Dict{String, Any}}[]
    rec.stage_ffd_blocks = Dict{String, Any}[]
    rec.stage_cp_coords = Vector{Float64}[]
    rec.stage_ref_geom = Dict{String, Any}[]
    rec.stage_zone_transformed = Bool[]
    rec.stage_baseline_coords = Matrix{Float64}[]
    rec.stage_baseline_quality = Dict{String, Any}[]
    rec.stage_repair_reports = Dict{String, Any}[]
    rec.stage_obstacles = ObstacleCache[]
    rec.stage_session = nothing
    return nothing
end

function _read_raw_zone_for_cfg(zc::MeshZoneConfig)::UnstructuredZone{Float64}
    p_abs = abspath(zc.mesh_file)
    raw_mesh = read_mesh(
        CGNSReader(), p_abs; unit_scale = zc.unit_scale, check_conformal = false
    )
    if !isempty(zc.cgns_zone)
        for z in raw_mesh.zones
            z.name == zc.cgns_zone && return z
        end
    end
    return raw_mesh.zones[1]
end

function _raw_patch_entries(raw_zone::UnstructuredZone{Float64})::Vector{Dict{String, Any}}
    ov = detect_cgns_patch_overlaps(raw_zone)
    pnames = sort!(collect(keys(raw_zone.patches)))
    return [Dict{String, Any}(
                "name" => pn,
                "n_faces" => n_faces(raw_zone.patches[pn]),
                "overlaps" => [Dict{String, Any}("patch" => other, "shared_faces" => cnt)
                 for (other, cnt) in get(ov, pn, Tuple{String, Int}[])]
            ) for pn in pnames]
end

function _atom_to_dict(a::PatchAtomSpec)::Dict{String, Any}
    return Dict{String, Any}(
        "include" => copy(a.include_all),
        "exclude" => copy(a.exclude_any)
    )
end

function _serialize_node_ffd_blocks(
        ffd_cfg::Union{Nothing, FFDConfig}
)::Vector{Dict{String, Any}}
    (ffd_cfg === nothing || isempty(ffd_cfg.blocks)) && return Dict{String, Any}[]
    cpl_map = Dict{String, NestedCouplingConfig}(c.block_name => c
    for c in ffd_cfg.couplings)
    out = Dict{String, Any}[]
    off3 = 0
    for (idx, b) in enumerate(ffd_cfg.blocks)
        p0_flat = _block_base_cp_flat(b)
        cp0 = _mat_to_pts(p0_flat)
        bmin = [minimum(@view p0_flat[d, :]) for d in 1:b.dim]
        bmax = [maximum(@view p0_flat[d, :]) for d in 1:b.dim]
        cpl = get(cpl_map, b.name, NestedCouplingConfig(b.name, "", :root))
        edges = b.dim == 3 ? _ffd_edges_0based((b.n_cp[1], b.n_cp[2], b.n_cp[3])) :
                _ffd_edges_2d_0based((b.n_cp[1], b.n_cp[2]))
        cp_off = b.dim == 3 ? off3 : -1
        b.dim == 3 && (off3 += size(p0_flat, 2))
        bcurves = sample_ffd_boundary_curves(b, p0_flat)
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
                "cp_coords0" => cp0, "cp_coords" => deepcopy(cp0), "edges" => edges,
                "cp_offset" => cp_off, "boundary_curves" => bcurves
            )
        )
    end
    return out
end

function _serialize_ref_geom_list(
        refs::Vector{RefGeomEntryConfig}
)::Vector{Dict{String, Any}}
    return [Dict{String, Any}(
                "name" => r.name, "kind" => string(r.kind),
                "origin" => collect(r.origin), "vector" => collect(r.vector),
                "points" => _mat_to_pts(r.points),
                "dependencies" => copy(r.dependencies)
            ) for r in refs]
end

function _parse_ref_geom_list(raw_list)::Vector{RefGeomEntryConfig}
    out = RefGeomEntryConfig[]
    raw_list isa AbstractVector || return out
    for d in raw_list
        d isa AbstractDict || continue
        kind = Symbol(lowercase(strip(String(get(d, "kind", "point")))))
        name = String(get(d, "name", "ref"))
        orig = haskey(d, "origin") ? _vec3_s(d["origin"]) : SVector(0.0, 0.0, 0.0)
        vec = haskey(d, "vector") ? _vec3_s(d["vector"]) : SVector(0.0, 0.0, 1.0)
        pts_raw = get(d, "points", Any[])
        pts = zeros(Float64, 3, length(pts_raw))
        for (j, p) in enumerate(pts_raw)
            pts[1, j], pts[2, j], pts[3, j] = Float64(p[1]), Float64(p[2]), Float64(p[3])
        end
        deps = String[String(x) for x in get(d, "dependencies", String[])]
        push!(out, RefGeomEntryConfig(name, kind, orig, vec, pts, deps))
    end
    return out
end

function _serialize_ffd_block_spec(b::FFDBlockConfig)::Dict{String, Any}
    bd = Dict{String, Any}(
        "kind" => string(b.bind.kind),
        "targets" => copy(b.bind.targets)
    )
    !isempty(b.bind.free_exterior) && (bd["free_exterior"] = copy(b.bind.free_exterior))
    d = Dict{String, Any}(
        "name" => b.name,
        "kind" => string(b.kind),
        "dim" => b.dim,
        "bmin" => copy(b.bmin),
        "bmax" => copy(b.bmax),
        "n_cp" => copy(b.n_cp),
        "degrees" => copy(b.degrees),
        "clamped_faces" => [Int[p[1], p[2]] for p in b.clamped_faces],
        "bind" => bd
    )
    if b.control_points !== nothing
        d["control_points_flat"] = vec(b.control_points)
    end
    return d
end

function _parse_ffd_block_spec(d::AbstractDict)::FFDBlockConfig
    dim = Int(get(d, "dim", 3))
    ncp = Int[Int(x) for x in d["n_cp"]]
    degs = Int[Int(x) for x in d["degrees"]]
    bmin = Float64[Float64(x) for x in d["bmin"]]
    bmax = Float64[Float64(x) for x in d["bmax"]]
    cf = Tuple{Int, Int}[(Int(p[1]), Int(p[2])) for p in d["clamped_faces"]]
    kind = Symbol(lowercase(String(get(d, "kind", dim == 2 ? "meridional_2d" : "box"))))
    cp_arr = if haskey(d, "control_points_flat") && d["control_points_flat"] !== nothing
        flat = Float64[Float64(x) for x in d["control_points_flat"]]
        reshape(flat, dim, ncp...)
    else
        nothing
    end
    bind = if haskey(d, "bind") && d["bind"] isa AbstractDict
        bd = d["bind"]
        bk = Symbol(lowercase(String(get(bd, "kind", dim == 2 ? "zones" : "container"))))
        ts = String[String(x)
                    for x in get(bd, "targets", String[]) if !isempty(strip(String(x)))]
        fe = bk === :patches ?
             String[String(x)
                    for x in get(bd, "free_exterior", String[])
                    if !isempty(strip(String(x))) && String(x) in ts] :
             String[]
        FFDBlockBind(bk, ts, fe)
    else
        FFDBlockBind(dim == 2 ? :zones : :container, String[])
    end
    return FFDBlockConfig(
        String(d["name"]), kind, dim, bmin, bmax, ncp, degs, cf, cp_arr, bind)
end

function _copy_surface_cache(sc::SurfaceZoneCache)::SurfaceZoneCache
    return SurfaceZoneCache(
        sc.name, copy(sc.verts0), copy(sc.verts0), copy(sc.tris), copy(sc.edges),
        copy(sc.vol_indices), copy(sc.surf_map_indices), deepcopy(sc.patches),
        copy(sc.feature_edges)
    )
end

function _apply_patch_ops_to_zone!(
        raw_zone::UnstructuredZone{Float64},
        atoms_init::Vector{PatchConfig},
        locked_set::Set{String},
        ops::Vector{Any}
)::Vector{PatchConfig}
    patches = copy(atoms_init)
    for op in ops
        op isa AbstractDict || continue
        act = lowercase(strip(String(get(op, "action", ""))))
        if act == "rename_alias"
            old_n = if haskey(op, "old_name")
                String(op["old_name"])
            elseif haskey(op, "patch_names") && op["patch_names"] isa AbstractVector &&
                   !isempty(op["patch_names"])
                String(op["patch_names"][1])
            elseif haskey(op, "patch_name")
                String(op["patch_name"])
            else
                throw(ArgumentError("`rename_alias` requires `old_name` or `patch_names`."))
            end
            new_n = strip(String(op["new_name"]))
            old_n in locked_set &&
                throw(ArgumentError("Patch `$old_n` is preserved and locked."))
            isempty(new_n) && throw(ArgumentError("`new_name` must be non-empty."))
            idx = findfirst(p -> p.name == old_n, patches)
            idx === nothing && throw(ArgumentError("Patch `$old_n` not found."))
            (old_n != new_n && any(p -> p.name == new_n, patches)) &&
                throw(ArgumentError("Duplicate patch alias `$new_n`."))
            p = patches[idx]
            patches[idx] = PatchConfig(
                String(new_n), p.cgns_patch, p.kind, p.motion, p.partner,
                p.cgns_patches, copy(p.cgns_atoms)
            )
            for (k, pk) in enumerate(patches)
                if pk.partner == old_n
                    patches[k] = PatchConfig(
                        pk.name, pk.cgns_patch, pk.kind, pk.motion, String(new_n),
                        pk.cgns_patches, copy(pk.cgns_atoms)
                    )
                end
            end

        elseif act == "merge_patches"
            target_names = String[String(x) for x in get(op, "patch_names", String[])]
            new_n = strip(String(op["new_name"]))
            isempty(target_names) && continue
            tset = Set{String}(target_names)
            for tn in target_names
                tn in locked_set &&
                    throw(ArgumentError("Patch `$tn` is preserved and locked."))
            end
            replaced = PatchConfig[]
            kept = PatchConfig[]
            insert_pos = 0
            for p in patches
                if p.name in tset
                    insert_pos == 0 && (insert_pos = length(kept) + 1)
                    push!(replaced, p)
                else
                    push!(kept, p)
                end
            end
            isempty(replaced) && continue
            merged_atoms = PatchAtomSpec[]
            merged_srcs = String[]
            for p in replaced
                if !isempty(p.cgns_atoms)
                    append!(merged_atoms, p.cgns_atoms)
                else
                    for rn in source_patch_names(p)
                        !(rn in merged_srcs) && push!(merged_srcs, rn)
                    end
                end
            end
            cks = Set{Tuple{Symbol, Symbol}}((p.kind, p.motion) for p in replaced)
            kind_sym, motion_sym = length(cks) == 1 ? first(cks) : (:boundary, :fixed)
            merged_partner = ""
            if kind_sym === :periodic
                partners = unique(String[p.partner for p in replaced if !isempty(p.partner)])
                if length(partners) == 1 && !(partners[1] in tset)
                    merged_partner = partners[1]
                else
                    kind_sym = :boundary
                    motion_sym = :fixed
                end
            end
            merged = if !isempty(merged_atoms)
                PatchConfig(
                    String(new_n), merged_atoms, kind_sym, motion_sym, merged_partner)
            else
                PatchConfig(
                    String(new_n), merged_srcs, kind_sym, motion_sym, merged_partner)
            end
            insert!(kept, insert_pos, merged)
            patches = kept
        elseif act == "split_patch"
            tn = if haskey(op, "patch_name")
                String(op["patch_name"])
            elseif haskey(op, "patch_names") && op["patch_names"] isa AbstractVector &&
                   !isempty(op["patch_names"])
                String(op["patch_names"][1])
            else
                throw(ArgumentError("`split_patch` requires `patch_name` or `patch_names`."))
            end
            tn in locked_set &&
                throw(ArgumentError("Patch `$tn` is preserved and locked."))
            idx = findfirst(p -> p.name == tn, patches)
            idx === nothing && continue
            p_old = patches[idx]
            expanded = PatchConfig[]
            taken = String[p.name for (i, p) in enumerate(patches) if i != idx]
            if length(p_old.cgns_atoms) > 1
                for a in p_old.cgns_atoms
                    base_nm = length(a.include_all) == 1 && isempty(a.exclude_any) ?
                              a.include_all[1] : join(a.include_all, " & ")
                    alias = base_nm in taken ? _next_unique_name(base_nm, taken) : base_nm
                    push!(taken, alias)
                    push!(expanded, PatchConfig(alias, PatchAtomSpec[a], :boundary, :fixed))
                end
            elseif length(source_patch_names(p_old)) > 1
                for rn in source_patch_names(p_old)
                    alias = rn in taken ? _next_unique_name(rn, taken) : rn
                    push!(taken, alias)
                    push!(expanded, PatchConfig(alias, String[rn], :boundary, :fixed))
                end
            else
                continue
            end
            next_p = PatchConfig[]
            for (i, p) in enumerate(patches)
                i == idx ? append!(next_p, expanded) : push!(next_p, p)
            end
            patches = next_p
        elseif act == "batch_alias_prefix"
            pnames = String[String(x) for x in get(op, "patch_names", String[])]
            prefix = strip(String(op["prefix"]))
            isempty(prefix) && continue
            taken = Set{String}(p.name for p in patches if !(p.name in pnames))
            for (k, old_n) in enumerate(pnames)
                old_n in locked_set &&
                    throw(ArgumentError("Patch `$old_n` is preserved and locked."))
                idx = findfirst(p -> p.name == old_n, patches)
                idx === nothing && continue
                cand = "$(prefix)$(k)"
                suf = 2
                while cand in taken
                    cand = "$(prefix)$(k)_$(suf)"
                    suf += 1
                end
                push!(taken, cand)
                p = patches[idx]
                patches[idx] = PatchConfig(
                    cand, p.cgns_patch, p.kind, p.motion, p.partner, p.cgns_patches,
                    copy(p.cgns_atoms)
                )
            end
        end
    end
    return patches
end

function _eval_import_node!(rec::NodeRecord)
    path = strip(String(get(rec.spec, "path", "")))
    if isempty(path)
        _clear_record_stage!(rec)
        rec.status = "unconnected"
        rec.status_message = "No CGNS file selected."
        return nothing
    end
    p_abs = abspath(path)
    if !isfile(p_abs)
        _clear_record_stage!(rec)
        rec.status = "error"
        rec.status_message = "CGNS file not found: $p_abs"
        return nothing
    end
    unit_s = lowercase(strip(String(get(rec.spec, "unit", "m"))))
    scale = get(_DAG_UNIT_SCALES, unit_s, 1.0)
    z_override = strip(String(get(rec.spec, "zone_name", "")))
    cgns_z_filter = strip(String(get(rec.spec, "cgns_zone", "")))
    mesh = read_mesh(CGNSReader(), p_abs; unit_scale = scale, check_conformal = false)
    src_zones = isempty(cgns_z_filter) ? mesh.zones :
                [z for z in mesh.zones if z.name == cgns_z_filter]
    if isempty(src_zones)
        _clear_record_stage!(rec)
        rec.status = "error"
        rec.status_message = "CGNS zone `$cgns_z_filter` not found in `$p_abs`."
        return nothing
    end
    zones_cfg = MeshZoneConfig[]
    surfs = SurfaceZoneCache[]
    raws = Vector{Dict{String, Any}}[]
    bcoords = Matrix{Float64}[]
    bqual = Dict{String, Any}[]
    rreps = Dict{String, Any}[]
    ztx = Bool[]
    taken = String[]
    do_repair = Bool(get(rec.spec, "repair_baseline", false))
    for (zi, z) in enumerate(src_zones)
        zname = (!isempty(z_override) && zi == 1) ? String(z_override) : z.name
        zname in taken && (zname = _next_unique_name(zname, taken))
        push!(taken, zname)
        q0 = compute_zone_quality(z)
        repaired_here = false
        rep_d = Dict{String, Any}()
        if do_repair && (q0.n_inverted > 0 || q0.n_negative_jacobian > 0)
            rep = repair_baseline_mesh!(z)
            rep_d = _repair_report_dict(rep)
            repaired_here = rep.n_moved_verts > 0
        end
        pnames = sort!(collect(keys(z.patches)))
        patches = PatchConfig[PatchConfig(pn, String[pn], :boundary, :fixed)
                              for pn in pnames]
        zc = MeshZoneConfig(
            zname, z.name, CGNSReader(), p_abs, scale,
            patches, NoPeriodicity(), SymmetryPlaneConfig[]
        )
        push!(zones_cfg, zc)
        z_view = UnstructuredZone{Float64}(
            zname, z.coords, z.cell_types, z.cell_nodes, z.cell_offsets, z.patches
        )
        push!(surfs, _extract_all_zone_surface(z_view, zc, Int[]))
        push!(raws, _raw_patch_entries(z))
        push!(bcoords, copy(z.coords))
        push!(bqual, _zone_baseline_quality_dict(z_view, zi))
        push!(rreps, rep_d)
        push!(ztx, repaired_here)
    end
    stem = splitext(basename(p_abs))[1]
    out_cfg = OutputConfig(
        joinpath(dirname(p_abs), "output"), true, CGNSOverwriteWriter(),
        "$(stem)_deformed.cgns", false, true, false
    )
    rec.stage_config = DeformationConfig(
        MetadataConfig(stem, "Node stage", MeshAmoeba.CURRENT_CONFIG_SCHEMA_VERSION),
        MeshConfig(CartesianCoordSystem(), zones_cfg),
        out_cfg, RefGeomEntryConfig[], nothing, DesignVarConfig[],
        SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
    )
    rec.stage_surfaces = surfs
    rec.stage_raw_patches = raws
    rec.stage_baseline_coords = bcoords
    rec.stage_baseline_quality = bqual
    rec.stage_repair_reports = rreps
    rec.stage_zone_transformed = ztx
    rec.stage_ffd_blocks = Dict{String, Any}[]
    rec.stage_cp_coords = Vector{Float64}[]
    rec.stage_ref_geom = Dict{String, Any}[]
    has_invalid = any(q -> Bool(get(q, "has_invalid_cells", false)), bqual)
    if has_invalid
        rec.status = "warning"
        rec.status_message = "$(length(zones_cfg)) zone(s) loaded — invalid baseline cells detected (repair recommended)"
    elseif do_repair && any(ztx)
        rec.status = "ready"
        rec.status_message = "$(length(zones_cfg)) zone(s) loaded (baseline repaired)"
    else
        rec.status = "ready"
        rec.status_message = "$(length(zones_cfg)) zone(s) loaded"
    end
    return nothing
end

function _first_upstream_error(
        st::GUIState, ups::AbstractVector{<:AbstractString}
)::Union{Nothing, NodeRecord}
    for uid in ups
        haskey(st.node_records, uid) || continue
        urec = st.node_records[uid]
        urec.status == "error" && return urec
    end
    return nothing
end

function _eval_assembly_node!(st::GUIState, rec::NodeRecord)
    ups = _upstream_ids(st, rec.id; port_kind = "mesh")
    if isempty(ups)
        _clear_record_stage!(rec)
        rec.status = "unconnected"
        rec.status_message = "Connect at least one upstream Mesh."
        return nothing
    end
    renames = get(rec.spec, "zone_renames", Dict{String, Any}())
    zones_cfg = MeshZoneConfig[]
    surfs = SurfaceZoneCache[]
    raws = Vector{Dict{String, Any}}[]
    bcoords = Matrix{Float64}[]
    bqual = Dict{String, Any}[]
    rreps = Dict{String, Any}[]
    ztx = Bool[]
    taken = String[]
    first_cfg = nothing
    err_up = _first_upstream_error(st, ups)
    if err_up !== nothing
        _clear_record_stage!(rec)
        rec.status = "error"
        rec.status_message = "Upstream node `$(err_up.label)` failed: $(err_up.status_message)"
        return nothing
    end
    for uid in ups
        urec = st.node_records[uid]
        urec.stage_config === nothing && continue
        first_cfg === nothing && (first_cfg = urec.stage_config)
        for (iz, zc) in enumerate(urec.stage_config.mesh.zones)
            new_idx = length(zones_cfg) + 1
            req = if renames isa AbstractDict && haskey(renames, string(new_idx))
                strip(String(renames[string(new_idx)]))
            else
                zc.name
            end
            zname = isempty(req) ? zc.name : String(req)
            zname in taken && (zname = _next_unique_name(zname, taken))
            push!(taken, zname)
            push!(
                zones_cfg,
                MeshZoneConfig(
                    zname, zc.cgns_zone, zc.reader, zc.mesh_file, zc.unit_scale,
                    copy(zc.patches), zc.periodicity, copy(zc.symmetry_planes),
                    copy(zc.clearances)
                )
            )
            sc = _copy_surface_cache(urec.stage_surfaces[iz])
            sc.name = zname
            push!(surfs, sc)
            push!(
                raws,
                iz <= length(urec.stage_raw_patches) ?
                deepcopy(urec.stage_raw_patches[iz]) : Dict{String, Any}[]
            )
            push!(
                bcoords,
                iz <= length(urec.stage_baseline_coords) ?
                copy(urec.stage_baseline_coords[iz]) : Matrix{Float64}(undef, 3, 0)
            )
            if iz <= length(urec.stage_baseline_quality)
                qd = deepcopy(urec.stage_baseline_quality[iz])
                qd["zone_index"] = new_idx
                qd["name"] = zname
                push!(bqual, qd)
            end
            push!(
                rreps,
                iz <= length(urec.stage_repair_reports) ?
                deepcopy(urec.stage_repair_reports[iz]) : Dict{String, Any}()
            )
            push!(
                ztx,
                iz <= length(urec.stage_zone_transformed) ?
                urec.stage_zone_transformed[iz] : false
            )
        end
    end
    if isempty(zones_cfg)
        _clear_record_stage!(rec)
        rec.status = "unconnected"
        rec.status_message = "Upstream meshes not ready."
        return nothing
    end
    rec.stage_config = DeformationConfig(
        first_cfg.metadata,
        MeshConfig(first_cfg.mesh.coordinate_system, zones_cfg),
        first_cfg.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
        SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
    )
    rec.stage_surfaces = surfs
    rec.stage_raw_patches = raws
    rec.stage_baseline_coords = bcoords
    rec.stage_baseline_quality = bqual
    rec.stage_repair_reports = rreps
    rec.stage_zone_transformed = ztx
    rec.stage_ffd_blocks = Dict{String, Any}[]
    rec.stage_cp_coords = Vector{Float64}[]
    rec.stage_ref_geom = Dict{String, Any}[]
    rec.status = "ready"
    rec.status_message = "$(length(zones_cfg)) zone(s) assembled"
    return nothing
end

function _eval_patch_rename_node!(st::GUIState, rec::NodeRecord)
    ups = _upstream_ids(st, rec.id; port_kind = "mesh")
    err_up = _first_upstream_error(st, ups)
    if err_up !== nothing
        _clear_record_stage!(rec)
        rec.status = "error"
        rec.status_message = "Upstream node `$(err_up.label)` failed: $(err_up.status_message)"
        return nothing
    end
    if isempty(ups) || st.node_records[ups[1]].stage_config === nothing
        _clear_record_stage!(rec)
        rec.status = "unconnected"
        rec.status_message = "Connect an upstream Mesh."
        return nothing
    end
    urec = st.node_records[ups[1]]
    ucfg = urec.stage_config
    pres_map = get(rec.spec, "preserved_raw", Dict{String, Any}())
    ops_map = get(rec.spec, "ops", Dict{String, Any}())
    locked_by_zone = Dict{String, Any}()
    new_zones = MeshZoneConfig[]
    new_surfs = SurfaceZoneCache[]
    new_raws = Vector{Dict{String, Any}}[]
    for (iz, zc) in enumerate(ucfg.mesh.zones)
        zkey = string(iz)
        raw_zone = _read_raw_zone_for_cfg(zc)
        # Keep any full-volume baseline transform applied upstream (interior + boundary).
        if iz <= length(urec.stage_zone_transformed) && urec.stage_zone_transformed[iz]
            if iz <= length(urec.stage_baseline_coords) &&
               size(urec.stage_baseline_coords[iz]) == size(raw_zone.coords)
                copyto!(raw_zone.coords, urec.stage_baseline_coords[iz])
            else
                sc_up = urec.stage_surfaces[iz]
                @inbounds for k in eachindex(sc_up.vol_indices)
                    gv = sc_up.vol_indices[k]
                    raw_zone.coords[1, gv] = sc_up.verts0[1, k]
                    raw_zone.coords[2, gv] = sc_up.verts0[2, k]
                    raw_zone.coords[3, gv] = sc_up.verts0[3, k]
                end
            end
        end
        push!(new_raws, _raw_patch_entries(raw_zone))
        pres = (pres_map isa AbstractDict && haskey(pres_map, zkey)) ?
               String[String(x) for x in pres_map[zkey]] : String[]
        loaded_map = get(rec.spec, "loaded_patches", nothing)
        loaded_by_name = get(rec.spec, "loaded_patches_by_name", nothing)
        parts = partition_cgns_patches(raw_zone; preserved = pres)
        loaded_entry = if loaded_by_name isa AbstractDict &&
                          haskey(loaded_by_name, zc.name) &&
                          loaded_by_name[zc.name] isa AbstractVector &&
                          !isempty(loaded_by_name[zc.name])
            loaded_by_name[zc.name]
        elseif loaded_map isa AbstractDict && haskey(loaded_map, zkey) &&
               loaded_map[zkey] isa AbstractVector && !isempty(loaded_map[zkey])
            loaded_map[zkey]
        else
            nothing
        end
        atoms_init = if loaded_entry !== nothing
            _parse_loaded_patch_list(loaded_entry)
        else
            PatchConfig[PatchConfig(pt.name, PatchAtomSpec[pt.atom], :boundary, :fixed)
                        for pt in parts]
        end
        locked_set = Set{String}(String[pt.name for pt in parts if pt.locked])
        z_ops = (ops_map isa AbstractDict && haskey(ops_map, zkey)) ?
                Any[o for o in ops_map[zkey]] : Any[]
        final_patches = _apply_patch_ops_to_zone!(raw_zone, atoms_init, locked_set, z_ops)
        locked_by_zone[zkey] = sort!(collect(locked_set))
        zc_new = MeshZoneConfig(
            zc.name, zc.cgns_zone, zc.reader, zc.mesh_file, zc.unit_scale,
            final_patches, zc.periodicity, copy(zc.symmetry_planes), copy(zc.clearances)
        )
        push!(new_zones, zc_new)
        aliased_zone = MeshAmoeba._apply_patch_aliases(raw_zone, zc_new)
        push!(new_surfs, _extract_all_zone_surface(aliased_zone, zc_new, Int[]))
    end
    rec.spec["locked_patches"] = locked_by_zone
    rec.stage_config = DeformationConfig(
        ucfg.metadata, MeshConfig(ucfg.mesh.coordinate_system, new_zones),
        ucfg.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
        SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
    )
    rec.stage_surfaces = new_surfs
    rec.stage_raw_patches = new_raws
    rec.stage_baseline_coords = [copy(m) for m in urec.stage_baseline_coords]
    rec.stage_baseline_quality = deepcopy(urec.stage_baseline_quality)
    rec.stage_repair_reports = deepcopy(urec.stage_repair_reports)
    rec.stage_zone_transformed = copy(urec.stage_zone_transformed)
    rec.stage_ffd_blocks = Dict{String, Any}[]
    rec.stage_cp_coords = Vector{Float64}[]
    rec.stage_ref_geom = Dict{String, Any}[]
    _apply_patch_bc_overrides!(rec)
    rec.status = "ready"
    rec.status_message = "$(sum(length(z.patches) for z in new_zones)) patch(es)"
    return nothing
end

function _serialize_loaded_patch(p::PatchConfig)::Dict{String, Any}
    d = Dict{String, Any}(
        "name" => p.name,
        "kind" => string(p.kind),
        "motion" => string(p.motion),
        "partner" => p.partner
    )
    if !isempty(p.cgns_atoms)
        d["cgns_atoms"] = [_atom_to_dict(a) for a in p.cgns_atoms]
    elseif !isempty(p.cgns_patches)
        d["cgns_patches"] = copy(p.cgns_patches)
    else
        d["cgns_patch"] = p.cgns_patch
    end
    return d
end

function _parse_loaded_patch_list(raw_list)::Vector{PatchConfig}
    out = PatchConfig[]
    for d in raw_list
        d isa AbstractDict || continue
        nm = String(d["name"])
        kind = Symbol(lowercase(strip(String(get(d, "kind", "boundary")))))
        motion = Symbol(lowercase(strip(String(get(
            d, "motion", string(MeshAmoeba._DEFAULT_MOTION_BY_KIND[kind]))))))
        partner = String(get(d, "partner", ""))
        if haskey(d, "cgns_atoms") && d["cgns_atoms"] isa AbstractVector &&
           !isempty(d["cgns_atoms"])
            atoms = PatchAtomSpec[PatchAtomSpec(
                                      String[String(x) for x in get(a, "include", String[])],
                                      String[String(x) for x in get(a, "exclude", String[])]
                                  ) for a in d["cgns_atoms"] if a isa AbstractDict]
            push!(out, PatchConfig(nm, atoms, kind, motion, partner))
        elseif haskey(d, "cgns_patches") && d["cgns_patches"] isa AbstractVector &&
               !isempty(d["cgns_patches"])
            srcs = String[String(x) for x in d["cgns_patches"]]
            push!(out, PatchConfig(nm, srcs, kind, motion, partner))
        else
            src = String(get(d, "cgns_patch", nm))
            push!(out, PatchConfig(nm, src, kind, motion, partner))
        end
    end
    return out
end

function _apply_patch_bc_overrides_to_cfg(
        cfg::DeformationConfig, pr_map
)::DeformationConfig
    (pr_map isa AbstractDict && !isempty(pr_map)) || return cfg
    zones = copy(cfg.mesh.zones)
    changed = false
    for (zkey, zov) in pr_map
        iz = tryparse(Int, String(zkey))
        (iz === nothing || iz < 1 || iz > length(zones)) && continue
        zov isa AbstractDict || continue
        z = zones[iz]
        patches = copy(z.patches)
        z_changed = false
        for (pi, p) in enumerate(patches)
            haskey(zov, p.name) || continue
            ov = zov[p.name]
            ov isa AbstractDict || continue
            kind = Symbol(lowercase(strip(String(get(ov, "kind", string(p.kind))))))
            motion = Symbol(lowercase(strip(String(get(ov, "motion",
                string(get(MeshAmoeba._DEFAULT_MOTION_BY_KIND, kind, p.motion)))))))
            partner = String(get(ov, "partner", p.partner))
            kind !== :periodic && (partner = "")
            patches[pi] = PatchConfig(
                p.name, p.cgns_patch, kind, motion, partner, p.cgns_patches,
                copy(p.cgns_atoms)
            )
            z_changed = true
        end
        if z_changed
            zones[iz] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                patches, z.periodicity, z.symmetry_planes, z.clearances
            )
            changed = true
        end
    end
    changed || return cfg
    return DeformationConfig(
        cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
        cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
        cfg.idwarp, cfg.constraints
    )
end

"""
    _assemble_save_config(st::GUIState) -> (Union{Nothing, DeformationConfig}, Union{Nothing, NodeRecord})

Assemble the latest `DeformationConfig` directly from live DAG node `stage_config`s
without invoking `validate_config` or `build_session`, so saving an uncompiled or
currently errored workflow always preserves every user edit (FFD boxes, BCs, DVs,
constraints, and reference geometry).
"""
function _assemble_save_config(
        st::GUIState
)::Tuple{Union{Nothing, DeformationConfig}, Union{Nothing, NodeRecord}}
    isempty(st.node_records) && return (st.config, nothing)
    topo = _topo_order_all(st)
    isempty(topo) && (topo = sort!(collect(keys(st.node_records))))
    deform_rec = nothing
    for nid in topo
        rec = get(st.node_records, nid, nothing)
        if rec !== nothing && rec.kind == "deform_mesh"
            deform_rec = rec
            break
        end
    end
    if deform_rec !== nothing
        m_ups = _upstream_ids(st, deform_rec.id; port_kind = "mesh")
        f_ups = _upstream_ids(st, deform_rec.id; port_kind = "ffd")
        dv_ups = _upstream_ids(st, deform_rec.id; port_kind = "design_vars")
        c_ups = _upstream_ids(st, deform_rec.id; port_kind = "constraints")
    else
        m_ups = String[]
        f_ups = String[]
        dv_ups = String[]
        c_ups = String[]
        for nid in topo
            rec = get(st.node_records, nid, nothing)
            (rec === nothing || rec.stage_config === nothing) && continue
            if rec.kind in ("import_mesh", "mesh_assembly", "patch_rename",
                "coordinate_system", "boundary_conditions", "mesh_transform")
                pushfirst!(m_ups, nid)
            elseif rec.kind in ("define_2d_ffd", "define_3d_ffd", "surface_projection")
                push!(f_ups, nid)
            elseif rec.kind == "define_design_variables"
                pushfirst!(dv_ups, nid)
            elseif rec.kind == "define_constraints"
                pushfirst!(c_ups, nid)
            end
        end
    end
    mrec = nothing
    for mid in m_ups
        r = get(st.node_records, mid, nothing)
        if r !== nothing && r.stage_config !== nothing
            mrec = r
            break
        end
    end
    mrec === nothing && return (st.config, nothing)
    mcfg = mrec.stage_config
    ffd_cfg = if isempty(f_ups)
        mcfg.ffd
    else
        merged_blks = FFDBlockConfig[]
        merged_cpls = NestedCouplingConfig[]
        for fid in f_ups
            frec = get(st.node_records, fid, nothing)
            (frec === nothing || frec.stage_config === nothing ||
             frec.stage_config.ffd === nothing) && continue
            ff = frec.stage_config.ffd
            for b in ff.blocks
                idx = findfirst(x -> x.name == b.name, merged_blks)
                idx === nothing ? push!(merged_blks, b) : (merged_blks[idx] = b)
            end
            for c in ff.couplings
                idx = findfirst(x -> x.block_name == c.block_name, merged_cpls)
                idx === nothing ? push!(merged_cpls, c) : (merged_cpls[idx] = c)
            end
        end
        isempty(merged_blks) ? nothing : FFDConfig(merged_blks, merged_cpls)
    end
    scs = if isempty(f_ups)
        mcfg.surface_constraints
    else
        merged_scs = SurfaceConstraintConfig[]
        for fid in f_ups
            frec = get(st.node_records, fid, nothing)
            (frec === nothing || frec.stage_config === nothing) && continue
            for sc in frec.stage_config.surface_constraints
                idx = findfirst(x -> x.name == sc.name, merged_scs)
                idx === nothing ? push!(merged_scs, sc) : (merged_scs[idx] = sc)
            end
        end
        merged_scs
    end
    dvs = (!isempty(dv_ups) && haskey(st.node_records, dv_ups[1]) &&
           st.node_records[dv_ups[1]].stage_config !== nothing) ?
          st.node_records[dv_ups[1]].stage_config.design_variables : mcfg.design_variables
    cs = (!isempty(c_ups) && haskey(st.node_records, c_ups[1]) &&
          st.node_records[c_ups[1]].stage_config !== nothing) ?
         st.node_records[c_ups[1]].stage_config.constraints : mcfg.constraints
    refs = copy(mcfg.ref_geom)
    for rid in vcat(f_ups, dv_ups, c_ups)
        rrec = get(st.node_records, rid, nothing)
        (rrec === nothing || rrec.stage_config === nothing) && continue
        for rg in rrec.stage_config.ref_geom
            any(x -> x.name == rg.name, refs) || push!(refs, rg)
        end
    end
    meta_cfg = st.config !== nothing ? st.config.metadata : mcfg.metadata
    out_cfg = st.config !== nothing ? st.config.output :
              ((deform_rec !== nothing && deform_rec.stage_config !== nothing) ?
               deform_rec.stage_config.output : mcfg.output)
    iw_cfg = st.config !== nothing ? st.config.idwarp : mcfg.idwarp
    assembled = DeformationConfig(
        meta_cfg, mcfg.mesh, out_cfg, refs, ffd_cfg, dvs, scs, iw_cfg, cs
    )
    if deform_rec !== nothing
        assembled = _apply_patch_bc_overrides_to_cfg(
            assembled, get(deform_rec.spec, "patch_bcs", nothing)
        )
    end
    return (assembled, mrec)
end

function _apply_patch_bc_overrides!(rec::NodeRecord)
    cfg = rec.stage_config
    cfg === nothing && return nothing
    pr_map = get(rec.spec, "patch_bcs", nothing)
    (pr_map isa AbstractDict && !isempty(pr_map)) || return nothing
    zones = copy(cfg.mesh.zones)
    changed = false
    for (zkey, zov) in pr_map
        iz = tryparse(Int, String(zkey))
        (iz === nothing || iz < 1 || iz > length(zones)) && continue
        zov isa AbstractDict || continue
        z = zones[iz]
        patches = copy(z.patches)
        z_changed = false
        for (pi, p) in enumerate(patches)
            haskey(zov, p.name) || continue
            ov = zov[p.name]
            ov isa AbstractDict || continue
            kind = Symbol(lowercase(strip(String(get(ov, "kind", string(p.kind))))))
            motion = Symbol(lowercase(strip(String(get(ov, "motion",
                string(get(MeshAmoeba._DEFAULT_MOTION_BY_KIND, kind, p.motion)))))))
            partner = String(get(ov, "partner", p.partner))
            kind !== :periodic && (partner = "")
            patches[pi] = PatchConfig(
                p.name, p.cgns_patch, kind, motion, partner, p.cgns_patches,
                copy(p.cgns_atoms)
            )
            z_changed = true
            if iz <= length(rec.stage_surfaces)
                for pm in rec.stage_surfaces[iz].patches
                    if String(pm["name"]) == p.name
                        pm["kind"] = string(kind)
                        pm["motion"] = string(motion)
                    end
                end
            end
        end
        if z_changed
            zones[iz] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                patches, z.periodicity, copy(z.symmetry_planes), copy(z.clearances)
            )
            changed = true
        end
    end
    if changed
        rec.stage_config = DeformationConfig(
            cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones),
            cfg.output, cfg.ref_geom, cfg.ffd, cfg.design_variables,
            cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
    end
    return nothing
end

function _record_patch_bc_override!(
        rec::NodeRecord, body;
        coord_sys::AbstractCoordinateSystem = CartesianCoordSystem()
)
    zkey = string(Int(get(body, "zone_index", 1)))
    pnames = if haskey(body, "patch_names") && body["patch_names"] isa AbstractVector
        String[String(x) for x in body["patch_names"]]
    elseif haskey(body, "patch_name")
        String[String(body["patch_name"])]
    else
        String[]
    end
    isempty(pnames) && throw(ArgumentError("`patch_names` must be non-empty."))
    kind = Symbol(lowercase(strip(String(body["kind"]))))
    kind in MeshAmoeba._VALID_PATCH_KINDS ||
        throw(ArgumentError("Invalid patch kind `:$kind`."))
    is_cyl = coord_sys isa CylindricalCoordSystem
    if !is_cyl && kind in MeshAmoeba._VALID_CYL_PATCH_KINDS
        throw(
            ArgumentError(
            "Patch kind `:$kind` requires `coordinate_system: cylindrical`."
        )
        )
    end
    motion = if haskey(body, "motion") && body["motion"] !== nothing &&
                !isempty(strip(String(body["motion"])))
        Symbol(lowercase(strip(String(body["motion"]))))
    else
        MeshAmoeba._DEFAULT_MOTION_BY_KIND[kind]
    end
    allowed_m = MeshAmoeba._ALLOWED_MOTIONS_BY_KIND[kind]
    motion in allowed_m ||
        throw(ArgumentError("Incompatible (`kind: $kind`, `motion: $motion`). Allowed: $allowed_m."))
    if !is_cyl && kind === :boundary && motion === :slide
        throw(
            ArgumentError(
            "(`kind: boundary`, `motion: slide`) requires `coordinate_system: cylindrical`."
        )
        )
    end
    partner_in = String(get(body, "partner", ""))
    auto_pair = kind === :periodic && length(pnames) == 2 && isempty(partner_in)
    pr_map = get!(rec.spec, "patch_bcs", Dict{String, Any}())
    zov = get!(pr_map, zkey, Dict{String, Any}())
    if auto_pair
        pset = Set{String}(pnames)
        for (existing_pn, existing_ov) in zov
            if !(existing_pn in pset) && existing_ov isa AbstractDict &&
               get(existing_ov, "kind", "") == "periodic"
                zov[existing_pn] = Dict{String, Any}(
                    "kind" => "boundary", "motion" => "fixed", "partner" => ""
                )
            end
        end
    end
    for pn in pnames
        part = if kind !== :periodic
            ""
        elseif auto_pair
            pn == pnames[1] ? pnames[2] : pnames[1]
        else
            partner_in
        end
        zov[pn] = Dict{String, Any}(
            "kind" => string(kind), "motion" => string(motion), "partner" => part
        )
    end
    if auto_pair
        zmap = get!(rec.spec, "zones", Dict{String, Any}())
        zd = get!(zmap, zkey, Dict{String, Any}())
        zd["partner_pairs"] = Any[String[pnames[1], pnames[2]]]
    elseif kind !== :periodic
        zmap = get(rec.spec, "zones", nothing)
        if zmap isa AbstractDict && haskey(zmap, zkey) && zmap[zkey] isa AbstractDict
            zd = zmap[zkey]
            if haskey(zd, "partner_pairs") && zd["partner_pairs"] isa AbstractVector
                pset = Set{String}(pnames)
                kept = Any[pair
                           for pair in zd["partner_pairs"]
                           if length(pair) == 2 &&
                                  !(String(pair[1]) in pset) && !(String(pair[2]) in pset)]
                if isempty(kept)
                    delete!(zd, "partner_pairs")
                else
                    zd["partner_pairs"] = kept
                end
            end
        end
    end
    return nothing
end

function _make_temp_gui_state(rec::NodeRecord)::GUIState
    tmp = GUIState()
    tmp.config = deepcopy(rec.stage_config)
    tmp.surfaces = [_copy_surface_cache(s) for s in rec.stage_surfaces]
    tmp.raw_patches = deepcopy(rec.stage_raw_patches)
    tmp.baseline_coords = [copy(m) for m in rec.stage_baseline_coords]
    tmp.zone_transformed = copy(rec.stage_zone_transformed)
    tmp.session = build_session(tmp.config; method = :tree, threaded = true)
    if any(rec.stage_zone_transformed)
        coords_next = [copy(z.coords) for z in tmp.session.mesh.zones]
        for iz in eachindex(coords_next)
            if iz <= length(rec.stage_zone_transformed) && rec.stage_zone_transformed[iz]
                if iz <= length(rec.stage_baseline_coords) &&
                   size(rec.stage_baseline_coords[iz]) == size(coords_next[iz])
                    copyto!(coords_next[iz], rec.stage_baseline_coords[iz])
                elseif iz <= length(rec.stage_surfaces)
                    sc = rec.stage_surfaces[iz]
                    @inbounds for k in eachindex(sc.vol_indices)
                        gv = sc.vol_indices[k]
                        coords_next[iz][1, gv] = sc.verts0[1, k]
                        coords_next[iz][2, gv] = sc.verts0[2, k]
                        coords_next[iz][3, gv] = sc.verts0[3, k]
                    end
                end
            end
        end
        _rebuild_session_with_coords!(tmp, coords_next)
    end
    return tmp
end

function _serialize_sc_entry(sc::SurfaceConstraintConfig)::Dict{String, Any}
    return Dict{String, Any}(
        "name" => sc.name, "kind" => string(sc.kind),
        "patches" => copy(sc.patch_names),
        "src_indices" => copy(sc.src_indices),
        "mirror_indices" => copy(sc.mirror_indices),
        "clamped_indices" => copy(sc.clamped_indices),
        "node_indices" => copy(sc.node_indices),
        "origin" => collect(sc.origin), "normal" => collect(sc.normal),
        "ref_plane" => sc.ref_plane
    )
end

function _serialize_dv_entry(dv::DesignVarConfig)::Dict{String, Any}
    lo, hi = dv.bounds
    return Dict{String, Any}(
        "name" => dv.name, "kind" => string(dv.kind),
        "target_indices" => copy(dv.target_indices),
        "components" => copy(dv.components),
        "origin" => collect(dv.origin), "axis" => collect(dv.axis),
        "ref_axis" => dv.ref_axis, "scale" => dv.scale,
        "scale_mask" => collect(dv.scale_mask),
        "bounds" => (isfinite(lo) && isfinite(hi)) ? Float64[lo, hi] : nothing
    )
end

function _serialize_constraint_entry(cc::GeometricConstraintConfig{Float64})::Dict{
        String, Any}
    d = Dict{String, Any}(
        "name" => cc.name, "type" => string(cc.type),
        "surface_patches" => copy(cc.surface_patches),
        "aggregation" => string(cc.aggregation), "ks_rho" => cc.ks_rho,
        "relative" => cc.relative, "sense" => string(cc.sense),
        "projection_dir" => copy(cc.projection_dir),
        "grid_samples" => copy(cc.grid_samples),
        "points" => [copy(p) for p in cc.points],
        "curve_ref" => cc.curve_ref, "plane_ref" => cc.plane_ref
    )
    cc.has_min && (d["min_value"] = cc.min_value)
    cc.has_max && (d["max_value"] = cc.max_value)
    if cc.type === :obstacle_containment || cc.mode !== :none
        d["mode"] = string(cc.mode)
        d["obstacle_file"] = cc.obstacle_file
        d["min_clearance"] = cc.min_clearance
        d["normalize_ks"] = cc.normalize_ks
        if !isempty(strip(cc.obstacle_unit))
            d["obstacle_unit"] = cc.obstacle_unit
        else
            d["obstacle_scale"] = cc.obstacle_scale
        end
    end
    return d
end

function _collect_mesh_import_ancestors(
        st::GUIState,
        nid::AbstractString
)::Vector{String}
    out = String[]
    seen_visit = Set{String}()
    seen_out = Set{String}()
    function _walk(cur::AbstractString)
        cur in seen_visit && return nothing
        push!(seen_visit, String(cur))
        haskey(st.node_records, cur) || return nothing
        rec = st.node_records[cur]
        if rec.kind == "import_mesh"
            if !(rec.id in seen_out)
                push!(seen_out, rec.id)
                push!(out, rec.id)
            end
            return nothing
        end
        for uid in _upstream_ids(st, cur; port_kind = "mesh")
            _walk(uid)
        end
        return nothing
    end
    _walk(nid)
    return out
end

function _seed_node_specs_from_config!(st::GUIState)
    cfg = st.config
    cfg === nothing && return nothing
    sync_node_records!(st)
    isempty(st.node_records) && return nothing

    # Order import_mesh nodes deterministically so multi-zone configs map each
    # zone to a distinct import_mesh node (tracing through pre-assembly nodes such
    # as patch_rename/mesh_transform, then any remaining import_mesh nodes in
    # workflow node order).
    import_order = String[]
    seen_import = Set{String}()
    for e in _dag_edges(st)
        tgt = String(get(e, "target", ""))
        src = String(get(e, "source", ""))
        (haskey(st.node_records, tgt) && st.node_records[tgt].kind == "mesh_assembly" &&
         haskey(st.node_records, src)) || continue
        for aid in _collect_mesh_import_ancestors(st, src)
            if !(aid in seen_import)
                push!(import_order, aid)
                push!(seen_import, aid)
            end
        end
    end
    if st.workflow !== nothing
        for rn in get(st.workflow, "nodes", Any[])
            rn isa AbstractDict || continue
            nid = String(get(rn, "id", ""))
            (haskey(st.node_records, nid) && st.node_records[nid].kind == "import_mesh") ||
                continue
            if !(nid in seen_import)
                push!(import_order, nid)
                push!(seen_import, nid)
            end
        end
    end
    import_zone_map = Dict{String, Int}()
    used_zones = Set{Int}()
    # Prefer matching existing import_mesh specs by zone_name or normalized path.
    for nid in import_order
        rec = st.node_records[nid]
        isempty(rec.spec) && continue
        spec_zname = strip(String(get(rec.spec, "zone_name", "")))
        spec_path = strip(String(get(rec.spec, "path", "")))
        matched = 0
        if !isempty(spec_zname)
            for (iz, z) in enumerate(cfg.mesh.zones)
                if !(iz in used_zones) && z.name == spec_zname
                    matched = iz
                    break
                end
            end
        end
        if matched == 0 && !isempty(spec_path)
            norm_p = abspath(spec_path)
            for (iz, z) in enumerate(cfg.mesh.zones)
                if !(iz in used_zones) && abspath(z.mesh_file) == norm_p
                    matched = iz
                    break
                end
            end
        end
        if matched > 0
            import_zone_map[nid] = matched
            push!(used_zones, matched)
        end
    end
    rem_zones = Int[iz for iz in 1:length(cfg.mesh.zones) if !(iz in used_zones)]
    rem_idx = 1
    for nid in import_order
        haskey(import_zone_map, nid) && continue
        if rem_idx <= length(rem_zones)
            import_zone_map[nid] = rem_zones[rem_idx]
            rem_idx += 1
        elseif !isempty(cfg.mesh.zones)
            import_zone_map[nid] = length(cfg.mesh.zones)
        end
    end

    reconcile_ffd_2d = NodeRecord[]
    reconcile_ffd_3d = NodeRecord[]
    for rec in values(st.node_records)
        k = rec.kind
        anc_imports = _collect_mesh_import_ancestors(st, rec.id)
        z_idxs = isempty(anc_imports) ? collect(1:length(cfg.mesh.zones)) :
                 Int[get(import_zone_map, aid, 1) for aid in anc_imports]
        if !isempty(rec.spec)
            if k == "define_2d_ffd" && cfg.ffd !== nothing
                push!(reconcile_ffd_2d, rec)
            elseif k == "define_3d_ffd" && cfg.ffd !== nothing
                push!(reconcile_ffd_3d, rec)
            elseif k == "boundary_conditions"
                pr_ov = get(rec.spec, "patch_bcs", nothing)
                if pr_ov isa AbstractDict
                    changed_bc = false
                    for (local_iz, global_iz) in enumerate(z_idxs)
                        zkey = string(local_iz)
                        zov = get(pr_ov, zkey, nothing)
                        zov isa AbstractDict || continue
                        z = cfg.mesh.zones[global_iz]
                        for p in z.patches
                            haskey(zov, p.name) || continue
                            new_entry = Dict{String, Any}(
                                "kind" => string(p.kind),
                                "motion" => string(p.motion),
                                "partner" => p.partner
                            )
                            if zov[p.name] != new_entry
                                zov[p.name] = new_entry
                                changed_bc = true
                            end
                        end
                    end
                    changed_bc && _sync_node_spec_to_workflow!(st, rec)
                end
            end
            continue
        end
        if k == "import_mesh" && !isempty(cfg.mesh.zones)
            zi = get(import_zone_map, rec.id, 1)
            z = cfg.mesh.zones[zi]
            rec.spec["path"] = z.mesh_file
            rec.spec["unit"] = z.unit_scale ≈ 1.0e-3 ? "mm" :
                               (z.unit_scale ≈ 1.0e-2 ? "cm" :
                                (z.unit_scale ≈ 0.0254 ? "in" : "m"))
            rec.spec["zone_name"] = z.name
            !isempty(z.cgns_zone) && (rec.spec["cgns_zone"] = z.cgns_zone)
        elseif k == "patch_rename"
            lp = Dict{String, Any}()
            lp_by_name = Dict{String, Any}()
            for (local_iz, global_iz) in enumerate(z_idxs)
                z = cfg.mesh.zones[global_iz]
                ser = Any[_serialize_loaded_patch(p) for p in z.patches]
                lp[string(local_iz)] = ser
                lp_by_name[z.name] = deepcopy(ser)
            end
            rec.spec["loaded_patches"] = lp
            rec.spec["loaded_patches_by_name"] = lp_by_name
        elseif k in ("coordinate_system", "coordinate_transform")
            rec.spec["coordinate_system"] = _coord_sys_dict(cfg.mesh.coordinate_system)
        elseif k == "boundary_conditions"
            zm = Dict{String, Any}()
            for (local_iz, global_iz) in enumerate(z_idxs)
                z = cfg.mesh.zones[global_iz]
                has_per = !(z.periodicity isa NoPeriodicity)
                has_sym = !isempty(z.symmetry_planes)
                has_cl = !isempty(z.clearances)
                (has_per || has_sym || has_cl) || continue
                zd = Dict{String, Any}()
                if has_per
                    pairs = Any[]
                    seen_p = Set{String}()
                    for p in z.patches
                        if p.kind === :periodic && !isempty(p.partner) &&
                           !(p.name in seen_p) && !(p.partner in seen_p)
                            push!(pairs, String[p.name, p.partner])
                            push!(seen_p, p.name, p.partner)
                        end
                    end
                    zd["periodicity"] = _periodicity_dict(z.periodicity)
                    !isempty(pairs) && (zd["partner_pairs"] = pairs)
                end
                if has_sym
                    zd["symmetry_planes"] = Any[Dict{String, Any}(
                                                    "name" => sp.name,
                                                    "origin" => collect(sp.origin),
                                                    "normal" => collect(sp.normal),
                                                    "patches" => copy(sp.patches)
                                                ) for sp in z.symmetry_planes]
                end
                if !isempty(z.clearances)
                    zd["clearances"] = _clearances_dict(z)
                end
                zm[string(local_iz)] = zd
            end
            !isempty(zm) && (rec.spec["zones"] = zm)
            pr_seed = Dict{String, Any}()
            for (local_iz, global_iz) in enumerate(z_idxs)
                z = cfg.mesh.zones[global_iz]
                zov = Dict{String, Any}()
                for p in z.patches
                    zov[p.name] = Dict{String, Any}(
                        "kind" => string(p.kind),
                        "motion" => string(p.motion),
                        "partner" => p.partner
                    )
                end
                pr_seed[string(local_iz)] = zov
            end
            rec.spec["patch_bcs"] = pr_seed
        elseif k == "define_reference" && !isempty(cfg.ref_geom)
            rec.spec["ref_geom"] = _serialize_ref_geom_list(cfg.ref_geom)
        elseif k == "define_2d_ffd" && cfg.ffd !== nothing
            b2 = filter(b -> b.dim == 2, cfg.ffd.blocks)
            if !isempty(b2)
                bnames = Set{String}(b.name for b in b2)
                rec.spec["blocks"] = Any[_serialize_ffd_block_spec(b) for b in b2]
                rec.spec["couplings"] = Any[Dict{String, Any}(
                                                "block_name" => c.block_name,
                                                "parent_name" => c.parent_name,
                                                "mode" => string(c.mode)
                                            )
                                            for c in cfg.ffd.couplings
                                            if c.block_name in bnames]
            end
        elseif k == "define_3d_ffd" && cfg.ffd !== nothing
            b3 = filter(b -> b.dim == 3, cfg.ffd.blocks)
            if !isempty(b3)
                bnames = Set{String}(b.name for b in b3)
                rec.spec["blocks"] = Any[_serialize_ffd_block_spec(b) for b in b3]
                rec.spec["couplings"] = Any[Dict{String, Any}(
                                                "block_name" => c.block_name,
                                                "parent_name" => c.parent_name,
                                                "mode" => string(c.mode)
                                            )
                                            for c in cfg.ffd.couplings
                                            if c.block_name in bnames]
            end
        elseif k == "surface_projection"
            if !isempty(cfg.surface_constraints)
                rec.spec["surface_constraints"] = Any[_serialize_sc_entry(sc)
                                                      for sc in cfg.surface_constraints]
            end
        elseif k == "define_design_variables" && !isempty(cfg.design_variables)
            rec.spec["design_variables"] = Any[_serialize_dv_entry(dv)
                                               for dv in cfg.design_variables]
        elseif k == "define_constraints" && !isempty(cfg.constraints)
            rec.spec["constraints"] = Any[_serialize_constraint_entry(cc)
                                          for cc in cfg.constraints]
        end
        !isempty(rec.spec) && _sync_node_spec_to_workflow!(st, rec)
    end
    # Reconcile top-level YAML `ffd:` edits into pre-existing saved workflow FFD nodes.
    if cfg.ffd !== nothing
        for (dim, recs) in ((2, reconcile_ffd_2d), (3, reconcile_ffd_3d))
            isempty(recs) && continue
            sort!(recs; by = r -> r.id)
            cfg_blks = Dict{String, FFDBlockConfig}(
                b.name => b for b in cfg.ffd.blocks if b.dim == dim
            )
            cfg_cpls = Dict{String, NestedCouplingConfig}(
                c.block_name => c
            for c in cfg.ffd.couplings if haskey(cfg_blks, c.block_name)
            )
            claimed = Set{String}()
            deleted_all = Set{String}()
            for rec in recs
                for dn in get(rec.spec, "deleted_blocks", String[])
                    push!(deleted_all, String(dn))
                end
                raw_blks = get(rec.spec, "blocks", Any[])
                if raw_blks isa AbstractVector
                    new_blks = Any[]
                    changed_r = false
                    rec_claimed = Set{String}()
                    for bd in raw_blks
                        if bd isa AbstractDict
                            bn = String(get(bd, "name", ""))
                            if haskey(cfg_blks, bn)
                                fresh = _serialize_ffd_block_spec(cfg_blks[bn])
                                push!(new_blks, fresh)
                                push!(claimed, bn)
                                push!(rec_claimed, bn)
                                bd != fresh && (changed_r = true)
                            else
                                push!(new_blks, bd)
                            end
                        end
                    end
                    raw_cpls = get(rec.spec, "couplings", Any[])
                    new_cpls = Any[]
                    seen_c = Set{String}()
                    if raw_cpls isa AbstractVector
                        for cd in raw_cpls
                            if cd isa AbstractDict
                                bn = String(get(cd, "block_name", ""))
                                if haskey(cfg_cpls, bn)
                                    c = cfg_cpls[bn]
                                    fresh_c = Dict{String, Any}(
                                        "block_name" => c.block_name,
                                        "parent_name" => c.parent_name,
                                        "mode" => string(c.mode)
                                    )
                                    push!(new_cpls, fresh_c)
                                    push!(seen_c, bn)
                                    cd != fresh_c && (changed_r = true)
                                else
                                    push!(new_cpls, cd)
                                end
                            end
                        end
                    end
                    for bn in rec_claimed
                        if haskey(cfg_cpls, bn) && !(bn in seen_c)
                            c = cfg_cpls[bn]
                            push!(
                                new_cpls,
                                Dict{String, Any}(
                                    "block_name" => c.block_name,
                                    "parent_name" => c.parent_name,
                                    "mode" => string(c.mode)
                                )
                            )
                            changed_r = true
                        end
                    end
                    if changed_r
                        rec.spec["blocks"] = new_blks
                        rec.spec["couplings"] = new_cpls
                        _sync_node_spec_to_workflow!(st, rec)
                    end
                end
            end
            # Attach brand-new top-level blocks not claimed by any saved FFD node.
            target_rec = recs[end]
            target_blks = get!(target_rec.spec, "blocks", Any[])
            target_cpls = get!(target_rec.spec, "couplings", Any[])
            attached = false
            for b in cfg.ffd.blocks
                (b.dim == dim && !(b.name in claimed) && !(b.name in deleted_all)) ||
                    continue
                push!(target_blks, _serialize_ffd_block_spec(b))
                if haskey(cfg_cpls, b.name)
                    c = cfg_cpls[b.name]
                    push!(
                        target_cpls,
                        Dict{String, Any}(
                            "block_name" => c.block_name,
                            "parent_name" => c.parent_name,
                            "mode" => string(c.mode)
                        )
                    )
                end
                attached = true
            end
            attached && _sync_node_spec_to_workflow!(st, target_rec)
        end
    end
    # Evaluate all non-terminal DAG nodes without rebuilding global st.session.
    for uid in _topo_order_all(st)
        rec = st.node_records[uid]
        if rec.kind == "deform_mesh"
            rec.stage_config = deepcopy(st.config)
            rec.stage_surfaces = [_copy_surface_cache(s) for s in st.surfaces]
            rec.stage_raw_patches = deepcopy(st.raw_patches)
            rec.stage_baseline_coords = [copy(m) for m in st.baseline_coords]
            rec.stage_baseline_quality = deepcopy(st.baseline_quality)
            rec.stage_repair_reports = deepcopy(st.repair_reports)
            rec.stage_zone_transformed = copy(st.zone_transformed)
            rec.stage_ffd_blocks = _ffd_blocks_dict(st)
            rec.stage_cp_coords = deepcopy(st.cp_coords)
            rec.stage_ref_geom = _serialize_ref_geom_list(st.config.ref_geom)
            rec.status = "ready"
            rec.status_message = "ready"
            rec.last_edge_sig = _incoming_edge_sig(st, uid)
            _sync_node_spec_to_workflow!(st, rec)
        else
            _evaluate_node!(st, uid)
        end
    end
    return nothing
end

function _copy_upstream_mesh!(rec::NodeRecord, urec::NodeRecord)
    rec.stage_config = deepcopy(urec.stage_config)
    rec.stage_surfaces = [_copy_surface_cache(s) for s in urec.stage_surfaces]
    rec.stage_raw_patches = deepcopy(urec.stage_raw_patches)
    rec.stage_baseline_coords = [copy(m) for m in urec.stage_baseline_coords]
    rec.stage_baseline_quality = deepcopy(urec.stage_baseline_quality)
    rec.stage_repair_reports = deepcopy(urec.stage_repair_reports)
    rec.stage_zone_transformed = copy(urec.stage_zone_transformed)
    rec.stage_ffd_blocks = deepcopy(urec.stage_ffd_blocks)
    rec.stage_cp_coords = deepcopy(urec.stage_cp_coords)
    rec.stage_ref_geom = deepcopy(urec.stage_ref_geom)
    return nothing
end

function _evaluate_node!(st::GUIState, nid::String)
    haskey(st.node_records, nid) || return nothing
    rec = st.node_records[nid]
    rec.status = "updating"
    try
        k = rec.kind
        if k == "import_mesh"
            _eval_import_node!(rec)
        elseif k == "mesh_assembly"
            _eval_assembly_node!(st, rec)
        elseif k == "patch_rename"
            _eval_patch_rename_node!(st, rec)
        elseif k in ("mesh_transform", "coordinate_system", "coordinate_transform")
            ups = _upstream_ids(st, nid; port_kind = "mesh")
            err_up = _first_upstream_error(st, ups)
            if err_up !== nothing
                _clear_record_stage!(rec)
                rec.status = "error"
                rec.status_message = "Upstream node `$(err_up.label)` failed: $(err_up.status_message)"
                return nothing
            end
            if isempty(ups) || st.node_records[ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            urec = st.node_records[ups[1]]
            _copy_upstream_mesh!(rec, urec)
            cfg = rec.stage_config
            # Coordinate system spec
            if k in ("coordinate_system", "coordinate_transform") &&
               haskey(rec.spec, "coordinate_system")
                csd = rec.spec["coordinate_system"]
                cs = if lowercase(String(get(csd, "type", "cartesian"))) == "cylindrical"
                    ax_raw = _vec3_s(csd["axis"])
                    ax_n = norm(ax_raw)
                    ax_n > 0.0 || throw(ArgumentError("Cylindrical axis must be non-zero."))
                    CylindricalCoordSystem(_vec3_s(csd["origin"]), ax_raw / ax_n)
                else
                    CartesianCoordSystem()
                end
                rec.stage_config = DeformationConfig(
                    cfg.metadata, MeshConfig(cs, cfg.mesh.zones), cfg.output,
                    cfg.ref_geom, cfg.ffd, cfg.design_variables,
                    cfg.surface_constraints, cfg.idwarp, cfg.constraints
                )
            end
            # Mesh transform ops
            if k in ("mesh_transform", "coordinate_transform") && haskey(rec.spec, "ops")
                for op in rec.spec["ops"]
                    op isa AbstractDict || continue
                    op_name = lowercase(String(get(op, "op", "")))
                    zidxs = haskey(op, "zone_indices") ?
                            Int[Int(i) for i in op["zone_indices"]] :
                            collect(eachindex(rec.stage_surfaces))
                    for iz in zidxs
                        (1 <= iz <= length(rec.stage_surfaces)) || continue
                        sc = rec.stage_surfaces[iz]
                        if op_name == "reset"
                            copyto!(sc.verts0, urec.stage_surfaces[iz].verts0)
                            copyto!(sc.verts, sc.verts0)
                            if iz <= length(rec.stage_baseline_coords) &&
                               iz <= length(urec.stage_baseline_coords) &&
                               size(rec.stage_baseline_coords[iz]) ==
                               size(urec.stage_baseline_coords[iz])
                                copyto!(
                                    rec.stage_baseline_coords[iz],
                                    urec.stage_baseline_coords[iz]
                                )
                            end
                            rec.stage_zone_transformed[iz] = urec.stage_zone_transformed[iz]
                        else
                            _apply_transform_matrix!(sc.verts0, op_name, op)
                            copyto!(sc.verts, sc.verts0)
                            if iz <= length(rec.stage_baseline_coords) &&
                               size(rec.stage_baseline_coords[iz], 2) > 0
                                _apply_transform_matrix!(
                                    rec.stage_baseline_coords[iz], op_name, op
                                )
                            end
                            rec.stage_zone_transformed[iz] = true
                        end
                    end
                end
            end
            rec.status = "ready"
            rec.status_message = k == "coordinate_system" ?
                                 config_name(typeof(rec.stage_config.mesh.coordinate_system)) :
                                 "ready"
        elseif k == "boundary_conditions"
            ups = _upstream_ids(st, nid; port_kind = "mesh")
            err_up = _first_upstream_error(st, ups)
            if err_up !== nothing
                _clear_record_stage!(rec)
                rec.status = "error"
                rec.status_message = "Upstream node `$(err_up.label)` failed: $(err_up.status_message)"
                return nothing
            end
            if isempty(ups) || st.node_records[ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[ups[1]])
            cfg = rec.stage_config
            zones = copy(cfg.mesh.zones)
            zspec = get(rec.spec, "zones", Dict{String, Any}())
            if zspec isa AbstractDict
                for (zkey, zd) in zspec
                    iz = tryparse(Int, String(zkey))
                    (iz === nothing || iz < 1 || iz > length(zones)) && continue
                    zd isa AbstractDict || continue
                    z = zones[iz]
                    per = haskey(zd, "periodicity") ?
                          _parse_periodicity_payload(zd["periodicity"]) : z.periodicity
                    patches = copy(z.patches)
                    if haskey(zd, "partner_pairs") && zd["partner_pairs"] isa AbstractVector
                        paired_names = Dict{String, String}()
                        for pair in zd["partner_pairs"]
                            length(pair) == 2 || continue
                            pa, pb = String(pair[1]), String(pair[2])
                            paired_names[pa] = pb
                            paired_names[pb] = pa
                        end
                        for (pi, p) in enumerate(patches)
                            if haskey(paired_names, p.name)
                                patches[pi] = PatchConfig(
                                    p.name, p.cgns_patch, :periodic, :free, paired_names[p.name],
                                    p.cgns_patches, copy(p.cgns_atoms)
                                )
                                if iz <= length(rec.stage_surfaces)
                                    for pm in rec.stage_surfaces[iz].patches
                                        if String(pm["name"]) == p.name
                                            pm["kind"] = "periodic"
                                            pm["motion"] = "free"
                                        end
                                    end
                                end
                            elseif p.kind === :periodic
                                patches[pi] = PatchConfig(
                                    p.name, p.cgns_patch, :boundary, :fixed, "",
                                    p.cgns_patches, copy(p.cgns_atoms)
                                )
                                if iz <= length(rec.stage_surfaces)
                                    for pm in rec.stage_surfaces[iz].patches
                                        if String(pm["name"]) == p.name
                                            pm["kind"] = "boundary"
                                            pm["motion"] = "fixed"
                                        end
                                    end
                                end
                            end
                        end
                    end
                    sym_planes = if haskey(zd, "symmetry_planes") &&
                                    zd["symmetry_planes"] isa AbstractVector
                        SymmetryPlaneConfig[SymmetryPlaneConfig(
                                                String(sp["name"]),
                                                _vec3_s(sp["origin"]),
                                                _vec3_s(sp["normal"]),
                                                String[String(x)
                                                       for x in get(sp, "patches", String[])]
                                            )
                                            for sp in zd["symmetry_planes"]
                                            if sp isa AbstractDict]
                    else
                        copy(z.symmetry_planes)
                    end
                    cls = if haskey(zd, "clearances") && zd["clearances"] isa AbstractVector
                        MeshAmoeba._parse_zone_clearances(zd["clearances"], "mesh.zones[$iz]")
                    else
                        copy(z.clearances)
                    end
                    zones[iz] = MeshZoneConfig(
                        z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                        patches, per, sym_planes, cls
                    )
                end
            end
            rec.stage_config = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones),
                cfg.output, cfg.ref_geom, cfg.ffd, cfg.design_variables,
                cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            _apply_patch_bc_overrides!(rec)
            rec.status = "ready"
            rec.status_message = "configured"
        elseif k == "define_reference"
            ups = _upstream_ids(st, nid; port_kind = "mesh")
            if isempty(ups) || st.node_records[ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[ups[1]])
            refs = _parse_ref_geom_list(get(rec.spec, "ref_geom", Any[]))
            cfg = rec.stage_config
            # Strict stage isolation: define_reference NEVER carries downstream FFD blocks.
            rec.stage_config = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, refs, nothing,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp,
                GeometricConstraintConfig{Float64}[]
            )
            rec.stage_ffd_blocks = Dict{String, Any}[]
            rec.stage_cp_coords = Vector{Float64}[]
            rec.stage_ref_geom = _serialize_ref_geom_list(refs)
            rec.status = "ready"
            rec.status_message = "$(length(refs)) ref(s)"
        elseif k in ("define_2d_ffd", "define_3d_ffd")
            m_ups = _upstream_ids(st, nid; port_kind = "mesh")
            f_ups = _upstream_ids(st, nid; port_kind = "ffd")
            if isempty(m_ups) || st.node_records[m_ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[m_ups[1]])
            blks = FFDBlockConfig[]
            cpls = NestedCouplingConfig[]
            deleted_set = Set{String}(
                String[String(x) for x in get(rec.spec, "deleted_blocks", String[])]
            )
            for fid in f_ups
                frec = st.node_records[fid]
                if frec.stage_config !== nothing && frec.stage_config.ffd !== nothing
                    for b in frec.stage_config.ffd.blocks
                        (b.name in deleted_set) && continue
                        any(x -> x.name == b.name, blks) || push!(blks, b)
                    end
                    for c in frec.stage_config.ffd.couplings
                        (c.block_name in deleted_set || c.parent_name in deleted_set) &&
                            continue
                        any(x -> x.block_name == c.block_name, cpls) || push!(cpls, c)
                    end
                end
            end
            for bd in get(rec.spec, "blocks", Any[])
                bd isa AbstractDict || continue
                b = _parse_ffd_block_spec(bd)
                idx = findfirst(x -> x.name == b.name, blks)
                idx === nothing ? push!(blks, b) : (blks[idx] = b)
            end
            for cd in get(rec.spec, "couplings", Any[])
                cd isa AbstractDict || continue
                c = NestedCouplingConfig(
                    String(cd["block_name"]),
                    String(get(cd, "parent_name", "")),
                    Symbol(lowercase(String(get(cd, "mode", "root"))))
                )
                idx = findfirst(x -> x.block_name == c.block_name, cpls)
                idx === nothing ? push!(cpls, c) : (cpls[idx] = c)
            end
            cfg = rec.stage_config
            ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls)
            rec.stage_config = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_next,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            _apply_patch_bc_overrides!(rec)
            rec.stage_ffd_blocks = _serialize_node_ffd_blocks(ffd_next)
            rec.status = "ready"
            rec.status_message = "$(length(blks)) block(s)"
        elseif k == "surface_projection"
            m_ups = _upstream_ids(st, nid; port_kind = "mesh")
            f_ups = _upstream_ids(st, nid; port_kind = "ffd")
            r_ups = _upstream_ids(st, nid; port_kind = "ref_geom")
            if isempty(m_ups) || st.node_records[m_ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[m_ups[1]])
            cfg = rec.stage_config
            blks = FFDBlockConfig[]
            cpls = NestedCouplingConfig[]
            if !isempty(f_ups)
                empty!(blks)
                empty!(cpls)
                for fid in f_ups
                    frec = st.node_records[fid]
                    if frec.stage_config !== nothing && frec.stage_config.ffd !== nothing
                        for b in frec.stage_config.ffd.blocks
                            any(x -> x.name == b.name, blks) || push!(blks, b)
                        end
                        for c in frec.stage_config.ffd.couplings
                            any(x -> x.block_name == c.block_name, cpls) || push!(cpls, c)
                        end
                    end
                end
            elseif cfg.ffd !== nothing
                append!(blks, cfg.ffd.blocks)
                append!(cpls, cfg.ffd.couplings)
            end
            refs = (!isempty(r_ups) && st.node_records[r_ups[1]].stage_config !== nothing) ?
                   st.node_records[r_ups[1]].stage_config.ref_geom : cfg.ref_geom
            ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls)
            scs = SurfaceConstraintConfig[_parse_sc_entry(sd, String[])
                                          for sd in get(rec.spec, "surface_constraints", Any[])
                                          if sd isa AbstractDict]
            rec.stage_config = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, refs, ffd_next,
                cfg.design_variables, scs, cfg.idwarp, cfg.constraints
            )
            _apply_patch_bc_overrides!(rec)
            rec.stage_ffd_blocks = _serialize_node_ffd_blocks(ffd_next)
            rec.stage_ref_geom = _serialize_ref_geom_list(refs)
            rec.status = "ready"
            rec.status_message = "configured"
        elseif k == "define_design_variables"
            f_ups = _upstream_ids(st, nid; port_kind = "ffd")
            r_ups = _upstream_ids(st, nid; port_kind = "ref_geom")
            if isempty(f_ups) || st.node_records[f_ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream FFD."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[f_ups[1]])
            cfg = rec.stage_config
            refs = (!isempty(r_ups) && st.node_records[r_ups[1]].stage_config !== nothing) ?
                   st.node_records[r_ups[1]].stage_config.ref_geom : cfg.ref_geom
            dvs = DesignVarConfig[_parse_dv_entry(dd, String[])
                                  for dd in get(rec.spec, "design_variables", Any[])
                                  if dd isa AbstractDict]
            rec.stage_config = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, refs, cfg.ffd,
                dvs, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            rec.stage_ref_geom = _serialize_ref_geom_list(refs)
            rec.status = "ready"
            rec.status_message = "$(length(dvs)) DV(s)"
        elseif k == "define_constraints"
            m_ups = _upstream_ids(st, nid; port_kind = "mesh")
            r_ups = _upstream_ids(st, nid; port_kind = "ref_geom")
            if isempty(m_ups) || st.node_records[m_ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            _copy_upstream_mesh!(rec, st.node_records[m_ups[1]])
            cfg = rec.stage_config
            refs = (!isempty(r_ups) && st.node_records[r_ups[1]].stage_config !== nothing) ?
                   st.node_records[r_ups[1]].stage_config.ref_geom : cfg.ref_geom
            raw_cs = get(rec.spec, "constraints", Any[])
            cs = isempty(raw_cs) ? GeometricConstraintConfig{Float64}[] :
                 parse_constraints_config(Dict("constraints" => raw_cs))
            rec.stage_config = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, refs, cfg.ffd,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cs
            )
            rec.stage_ref_geom = _serialize_ref_geom_list(refs)
            rec.status = "ready"
            rec.status_message = "$(length(cs)) constraint(s)"
        elseif k == "deform_mesh"
            m_ups = _upstream_ids(st, nid; port_kind = "mesh")
            f_ups = _upstream_ids(st, nid; port_kind = "ffd")
            dv_ups = _upstream_ids(st, nid; port_kind = "design_vars")
            c_ups = _upstream_ids(st, nid; port_kind = "constraints")
            err_up = _first_upstream_error(st, vcat(m_ups, f_ups, dv_ups, c_ups))
            if err_up !== nothing
                _clear_record_stage!(rec)
                rec.status = "error"
                rec.status_message = "Upstream node `$(err_up.label)` failed: $(err_up.status_message)"
                return nothing
            end
            if isempty(m_ups) || st.node_records[m_ups[1]].stage_config === nothing
                _clear_record_stage!(rec)
                rec.status = "unconnected"
                rec.status_message = "Connect an upstream Mesh."
                return nothing
            end
            mrec = st.node_records[m_ups[1]]
            mcfg = mrec.stage_config
            # Merge FFD blocks, couplings, and surface constraints across
            # ALL upstream FFD nodes so parallel branches (e.g. R1 & S1 3D FFDs) are kept.
            ffd_cfg = if isempty(f_ups)
                mcfg.ffd
            else
                merged_blks = FFDBlockConfig[]
                merged_cpls = NestedCouplingConfig[]
                for fid in f_ups
                    frec = st.node_records[fid]
                    (frec.stage_config === nothing || frec.stage_config.ffd === nothing) &&
                        continue
                    ff = frec.stage_config.ffd
                    for b in ff.blocks
                        idx = findfirst(x -> x.name == b.name, merged_blks)
                        idx === nothing ? push!(merged_blks, b) : (merged_blks[idx] = b)
                    end
                    for c in ff.couplings
                        idx = findfirst(x -> x.block_name == c.block_name, merged_cpls)
                        idx === nothing ? push!(merged_cpls, c) : (merged_cpls[idx] = c)
                    end
                end
                isempty(merged_blks) ? nothing :
                FFDConfig(merged_blks, merged_cpls)
            end
            scs = if isempty(f_ups)
                mcfg.surface_constraints
            else
                merged_scs = SurfaceConstraintConfig[]
                for fid in f_ups
                    frec = st.node_records[fid]
                    frec.stage_config === nothing && continue
                    for sc in frec.stage_config.surface_constraints
                        idx = findfirst(x -> x.name == sc.name, merged_scs)
                        idx === nothing ? push!(merged_scs, sc) : (merged_scs[idx] = sc)
                    end
                end
                merged_scs
            end
            dvs = (!isempty(dv_ups) &&
                   st.node_records[dv_ups[1]].stage_config !== nothing) ?
                  st.node_records[dv_ups[1]].stage_config.design_variables :
                  mcfg.design_variables
            cs = (!isempty(c_ups) && st.node_records[c_ups[1]].stage_config !== nothing) ?
                 st.node_records[c_ups[1]].stage_config.constraints : mcfg.constraints
            refs = copy(mcfg.ref_geom)
            for rid in vcat(f_ups, dv_ups, c_ups)
                rrec = st.node_records[rid]
                rrec.stage_config === nothing && continue
                for rg in rrec.stage_config.ref_geom
                    any(x -> x.name == rg.name, refs) || push!(refs, rg)
                end
            end
            full_cfg = DeformationConfig(
                mcfg.metadata, mcfg.mesh, mcfg.output, refs, ffd_cfg,
                dvs, scs, st.config === nothing ? mcfg.idwarp : st.config.idwarp, cs
            )
            validate_config(full_cfg)
            _copy_upstream_mesh!(rec, mrec)
            rec.stage_config = full_cfg
            _apply_patch_bc_overrides!(rec)
            full_cfg = rec.stage_config
            saved_cp3 = copy(st.cp_deltas)
            saved_cp2 = copy(st.cp_deltas_2d)
            override_coords = (any(rec.stage_zone_transformed) &&
                               !isempty(rec.stage_baseline_coords)) ?
                              [copy(m) for m in rec.stage_baseline_coords] : nothing
            _install_session!(st, full_cfg, ""; preserve_alpha = true,
                preserve_baselines = false, override_coords = override_coords)
            if override_coords !== nothing &&
               length(rec.stage_baseline_coords) == length(st.session.mesh.zones) &&
               all(
                   i -> size(rec.stage_baseline_coords[i]) ==
                        size(st.session.mesh.zones[i].coords),
                   eachindex(st.session.mesh.zones))
                st.baseline_coords = [copy(m) for m in rec.stage_baseline_coords]
                st.zone_transformed = copy(rec.stage_zone_transformed)
                st.repair_reports = deepcopy(rec.stage_repair_reports)
            end
            restored_cp = false
            if size(st.cp_deltas) == size(saved_cp3) && any(!iszero, saved_cp3)
                copyto!(st.cp_deltas, saved_cp3)
                restored_cp = true
            end
            if size(st.cp_deltas_2d) == size(saved_cp2) && any(!iszero, saved_cp2)
                copyto!(st.cp_deltas_2d, saved_cp2)
                restored_cp = true
            end
            if restored_cp
                eval_surface_and_constraints!(st; run_preview = true)
            end
            rec.stage_ffd_blocks = _ffd_blocks_dict(st)
            rec.stage_cp_coords = deepcopy(st.cp_coords)
            rec.stage_ref_geom = _serialize_ref_geom_list(refs)
            rec.status = "ready"
            rec.status_message = "ready"
        end
    catch err
        rec.status = "error"
        rec.status_message = sprint(showerror, err)
    finally
        rec.last_edge_sig = _incoming_edge_sig(st, nid)
        _sync_node_spec_to_workflow!(st, rec)
    end
    return nothing
end

"""
    update_node!(st::GUIState, nid::AbstractString) -> Dict{String, Any}

Topologically evaluate all outdated or uninitialized ancestors up to `nid`, then return
`node_state_dict(st, nid)`.
"""
function update_node!(st::GUIState, nid::AbstractString)::Dict{String, Any}
    return lock(st.lock) do
        sync_node_records!(st)
        haskey(st.node_records, nid) ||
            throw(ArgumentError("Workflow node `$nid` not found."))
        for uid in _topo_order_ancestors(st, nid)
            rec = st.node_records[uid]
            if uid == nid || rec.stage_config === nothing ||
               rec.status in ("outdated", "unconnected", "error")
                _evaluate_node!(st, uid)
            end
        end
        if st.node_records[nid].kind != "deform_mesh"
            _mark_descendants_outdated!(st, nid)
        end
        node_state_dict(st, nid)
    end
end

"""
    update_all_nodes!(st::GUIState) -> Dict{String, Any}

Topologically evaluate the entire DAG, syncing `deform_mesh` to `st.session`, and return
the updated global state snapshot.
"""
function update_all_nodes!(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        sync_node_records!(st)
        for uid in _topo_order_all(st)
            _evaluate_node!(st, uid)
        end
        state_dict(st)
    end
end

"""
    reset_node!(st::GUIState, nid::AbstractString) -> Dict{String, Any}

Clear user-authored `spec` on node `nid`, re-evaluate `nid`, mark topological descendants
`"outdated"`, and return `node_state_dict(st, nid)`.
"""
function reset_node!(st::GUIState, nid::AbstractString)::Dict{String, Any}
    return lock(st.lock) do
        sync_node_records!(st)
        haskey(st.node_records, nid) ||
            throw(ArgumentError("Workflow node `$nid` not found."))
        rec = st.node_records[nid]
        empty!(rec.spec)
        _evaluate_node!(st, nid)
        _mark_descendants_outdated!(st, nid)
        node_state_dict(st, nid)
    end
end

"""
    node_state_dict(st::GUIState, nid::AbstractString) -> Dict{String, Any}

Build a node-scoped `AppStatePayload`-compatible JSON snapshot strictly from node `nid`'s
isolated stage state.
"""
function node_state_dict(st::GUIState, nid::AbstractString)::Dict{String, Any}
    return lock(st.lock) do
        sync_node_records!(st)
        haskey(st.node_records, nid) ||
            throw(ArgumentError("Workflow node `$nid` not found."))
        rec = st.node_records[nid]
        if rec.kind == "deform_mesh" && st.config !== nothing && st.session !== nothing &&
           rec.status == "ready"
            d = state_dict(st)
            d["node_id"] = rec.id
            d["node_kind"] = rec.kind
            d["node_status"] = rec.status
            d["status_message"] = rec.status_message
            return d
        end
        base = _empty_state_dict()
        base["node_id"] = rec.id
        base["node_kind"] = rec.kind
        base["node_status"] = rec.status
        base["status_message"] = rec.status_message
        base["node_statuses"] = _node_statuses_dict(st)
        base["workflow"] = st.workflow === nothing ? nothing : deepcopy(st.workflow)
        base["can_undo"] = !isempty(st.undo_stack)
        base["can_redo"] = !isempty(st.redo_stack)
        cfg = rec.stage_config
        cfg === nothing && return base

        locked_map = get(rec.spec, "locked_patches", Dict{String, Any}())
        zones_out = Dict{String, Any}[]
        for (iz, zc) in enumerate(cfg.mesh.zones)
            locked_z = (locked_map isa AbstractDict && haskey(locked_map, string(iz))) ?
                       Set{String}(String[String(x) for x in locked_map[string(iz)]]) :
                       Set{String}()
            raw_z = iz <= length(rec.stage_raw_patches) ? rec.stage_raw_patches[iz] :
                    Dict{String, Any}[]
            owner_map = Dict{String, String}()
            for p in zc.patches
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
            raw_ann = [Dict{String, Any}(
                           "name" => e["name"],
                           "n_faces" => e["n_faces"],
                           "overlaps" => e["overlaps"],
                           "owned_by" => get(owner_map, e["name"], "")
                       ) for e in raw_z]
            n_v = (iz <= length(rec.stage_baseline_coords) &&
                   size(rec.stage_baseline_coords[iz], 2) > 0) ?
                  size(rec.stage_baseline_coords[iz], 2) :
                  (iz <= length(rec.stage_surfaces) ?
                   size(rec.stage_surfaces[iz].verts0, 2) : 0)
            bq_here = iz <= length(rec.stage_baseline_quality) ?
                      rec.stage_baseline_quality[iz] : nothing
            rr_here = (iz <= length(rec.stage_repair_reports) &&
                       !isempty(rec.stage_repair_reports[iz])) ?
                      rec.stage_repair_reports[iz] : nothing
            n_c = bq_here !== nothing ? Int(get(bq_here, "n_cells", 0)) : 0
            sc_faces = Dict{String, Int}()
            if iz <= length(rec.stage_surfaces)
                for pm in rec.stage_surfaces[iz].patches
                    sc_faces[String(pm["name"])] = Int(
                        get(pm, "n_faces", get(pm, "tri_count", 0))
                    )
                end
            end
            push!(
                zones_out,
                Dict{String, Any}(
                    "zone_index" => iz,
                    "name" => zc.name,
                    "n_nodes" => n_v,
                    "n_cells" => n_c,
                    "source_path" => zc.mesh_file,
                    "transformed" =>
                        iz <= length(rec.stage_zone_transformed) ?
                        rec.stage_zone_transformed[iz] : false,
                    "baseline_quality" => bq_here,
                    "repair_report" => rr_here,
                    "periodicity" => _periodicity_dict(zc.periodicity),
                    "periodicity_applied" =>
                        !(zc.periodicity isa NoPeriodicity) &&
                        any(p -> p.kind === :periodic && !isempty(p.partner), zc.patches),
                    "clearances" => _clearances_dict(zc),
                    "symmetry_planes" => [Dict{String, Any}(
                         "name" => sp.name, "origin" => collect(sp.origin),
                         "normal" => collect(sp.normal), "patches" => copy(sp.patches)
                     ) for sp in zc.symmetry_planes],
                    "patches" => [Dict{String, Any}(
                         "name" => p.name,
                         "cgns_patch" => p.cgns_patch,
                         "cgns_patches" => source_patch_names(p),
                         "cgns_atoms" => [_atom_to_dict(a) for a in p.cgns_atoms],
                         "kind" => string(p.kind),
                         "motion" => string(p.motion),
                         "partner" => p.partner,
                         "locked" => p.name in locked_z,
                         "n_faces" => get(sc_faces, p.name, 0)
                     ) for p in zc.patches],
                    "raw_patches" => raw_ann
                )
            )
        end
        base["metadata"] = Dict{String, Any}(
            "name" => cfg.metadata.name, "description" => cfg.metadata.description
        )
        base["coordinate_system"] = _coord_sys_dict(cfg.mesh.coordinate_system)
        base["bc_schema"] = MeshAmoeba.patch_bc_schema(cfg.mesh.coordinate_system)
        base["zones"] = zones_out
        base["ref_geom"] = rec.stage_ref_geom
        base["ffd_blocks"] = rec.stage_ffd_blocks
        base["resolved_boundaries"] = _resolved_boundaries_dict(cfg)
        base["design_variables"] = [begin
                                        np = dvc.kind === :bare_cp ?
                                             length(dvc.target_indices) *
                                             max(1, length(dvc.components)) : 1
                                        lo, hi = dvc.bounds
                                        bnds = (isfinite(lo) && isfinite(hi)) ?
                                               Float64[lo, hi] : nothing
                                        Dict{String, Any}(
                                            "name" => dvc.name,
                                            "kind" => string(dvc.kind),
                                            "target_indices" => copy(dvc.target_indices),
                                            "components" => copy(dvc.components),
                                            "origin" => collect(dvc.origin),
                                            "axis" => collect(dvc.axis),
                                            "ref_axis" => dvc.ref_axis,
                                            "scale" => dvc.scale,
                                            "scale_mask" => collect(dvc.scale_mask),
                                            "bounds" => bnds,
                                            "n_params" => np,
                                            "values" => zeros(Float64, np)
                                        )
                                    end
                                    for dvc in cfg.design_variables]
        base["surface_constraints"] = [Dict{String, Any}(
                                           "name" => sc.name,
                                           "kind" => string(sc.kind),
                                           "patches" => copy(sc.patch_names),
                                           "src_indices" => copy(sc.src_indices),
                                           "mirror_indices" => copy(sc.mirror_indices),
                                           "clamped_indices" => copy(sc.clamped_indices),
                                           "node_indices" => copy(sc.node_indices),
                                           "origin" => collect(sc.origin),
                                           "normal" => collect(sc.normal),
                                           "ref_plane" => sc.ref_plane
                                       )
                                       for sc in cfg.surface_constraints]
        base["constraints"] = [Dict{String, Any}(
                                   "name" => cc.name,
                                   "type" => string(cc.type),
                                   "surface_patches" => copy(cc.surface_patches),
                                   "aggregation" => string(cc.aggregation),
                                   "ks_rho" => cc.ks_rho,
                                   "relative" => cc.relative,
                                   "sense" => string(cc.sense),
                                   "has_min" => cc.has_min,
                                   "min_value" => cc.has_min ? cc.min_value : nothing,
                                   "has_max" => cc.has_max,
                                   "max_value" => cc.has_max ? cc.max_value : nothing,
                                   "projection_dir" => copy(cc.projection_dir),
                                   "grid_samples" => copy(cc.grid_samples),
                                   "points" => [copy(p) for p in cc.points],
                                   "curve_ref" => cc.curve_ref,
                                   "plane_ref" => cc.plane_ref,
                                   "mode" => cc.mode === :none ? "" : string(cc.mode),
                                   "obstacle_file" => cc.obstacle_file,
                                   "obstacle_unit" => cc.obstacle_unit,
                                   "obstacle_scale" => cc.obstacle_scale,
                                   "min_clearance" => cc.min_clearance,
                                   "normalize_ks" => cc.normalize_ks,
                                   "values" => Float64[],
                                   "violated" => false,
                                   "topologically_valid" => nothing,
                                   "message" => ""
                               )
                               for cc in cfg.constraints]
        base["output"] = _output_dict(cfg.output)
        base["idwarp"] = _idwarp_dict(cfg.idwarp)
        base["has_moving_patches"] = any(
            any(p -> p.motion === :deform, z.patches) for z in cfg.mesh.zones
        )
        return base
    end
end

function pack_node_mag2_surface(st::GUIState, nid::AbstractString)::Vector{UInt8}
    return lock(st.lock) do
        sync_node_records!(st)
        haskey(st.node_records, nid) ||
            throw(ArgumentError("Workflow node `$nid` not found."))
        rec = st.node_records[nid]
        pack_mag2_surface(rec.stage_surfaces)
    end
end

"""
    handle_node_action!(st::GUIState, nid::AbstractString, body) -> Dict{String, Any}

Apply a node-scoped mutation to `nid`'s `spec`, re-evaluate `nid`, mark topological
descendants `"outdated"`, and return `node_state_dict(st, nid)`.
"""
const _FFD_NODE_ACTIONS = Set{String}([
    "create_block", "create_default", "update", "update_box", "update_block",
    "reinit_block", "set_baseline_cp", "set_baseline_cps",
    "delete_block", "delete", "reset_cps", "insert_layer", "delete_layer"
])

function _ensure_node_stage_ready!(st::GUIState, nid::AbstractString)
    rec = st.node_records[nid]
    if rec.stage_config === nothing
        for uid in _topo_order_ancestors(st, nid)
            ur = st.node_records[uid]
            if uid == nid || ur.stage_config === nothing ||
               ur.status in ("outdated", "unconnected", "error")
                _evaluate_node!(st, uid)
            end
        end
    end
    return nothing
end

function _upstream_ffd_maps(st::GUIState, nid::AbstractString)
    up_blocks = Dict{String, Dict{String, Any}}()
    up_cpls = Dict{String, Dict{String, Any}}()
    for fid in _upstream_ids(st, nid; port_kind = "ffd")
        frec = st.node_records[fid]
        (frec.stage_config === nothing || frec.stage_config.ffd === nothing) && continue
        for b in frec.stage_config.ffd.blocks
            up_blocks[b.name] = _serialize_ffd_block_spec(b)
        end
        for c in frec.stage_config.ffd.couplings
            up_cpls[c.block_name] = Dict{String, Any}(
                "block_name" => c.block_name,
                "parent_name" => c.parent_name,
                "mode" => string(c.mode)
            )
        end
    end
    return up_blocks, up_cpls
end

function _apply_ffd_action_to_node!(st::GUIState, rec::NodeRecord, body, act::String)
    _ensure_node_stage_ready!(st, rec.id)
    rec.stage_config === nothing &&
        throw(ArgumentError("Connect an upstream Mesh or FFD before editing FFD blocks."))
    if act == "reset_cps"
        return nothing
    end
    old_blocks = rec.stage_config.ffd === nothing ? FFDBlockConfig[] :
                 copy(rec.stage_config.ffd.blocks)
    up_blocks, up_cpls = _upstream_ffd_maps(st, rec.id)
    if act == "delete"
        new_ffd = nothing
    else
        new_ffd = _mutate_ffd_config(rec.stage_config, rec.stage_surfaces, body, act)
    end
    if act == "delete"
        rec.spec["blocks"] = Any[]
        rec.spec["couplings"] = Any[]
        rec.spec["deleted_blocks"] = sort!(collect(keys(up_blocks)))
        return nothing
    elseif act in ("create_default", "update")
        b_list = new_ffd === nothing ? Any[] :
                 Any[_serialize_ffd_block_spec(b) for b in new_ffd.blocks]
        c_list = new_ffd === nothing ? Any[] :
                 Any[Dict{String, Any}(
                         "block_name" => c.block_name,
                         "parent_name" => c.parent_name,
                         "mode" => string(c.mode)
                     ) for c in new_ffd.couplings]
        rec.spec["blocks"] = b_list
        rec.spec["couplings"] = c_list
        rec.spec["deleted_blocks"] = sort!(collect(keys(up_blocks)))
        return nothing
    end
    # Delta sync for create_block / update_box / update_block / set_baseline_cp(s) / delete_block
    new_names = new_ffd === nothing ? Set{String}() :
                Set{String}(b.name for b in new_ffd.blocks)
    del_set = Set{String}(
        String[String(x) for x in get(rec.spec, "deleted_blocks", String[])]
    )
    for b in old_blocks
        if !(b.name in new_names) && haskey(up_blocks, b.name)
            push!(del_set, b.name)
        end
    end
    own_blocks = Any[]
    own_cpls = Any[]
    if new_ffd !== nothing
        for b in new_ffd.blocks
            bd = _serialize_ffd_block_spec(b)
            delete!(del_set, b.name)
            if !haskey(up_blocks, b.name) || up_blocks[b.name] != bd
                push!(own_blocks, bd)
            end
        end
        for c in new_ffd.couplings
            cd = Dict{String, Any}(
                "block_name" => c.block_name,
                "parent_name" => c.parent_name,
                "mode" => string(c.mode)
            )
            if !haskey(up_cpls, c.block_name) || up_cpls[c.block_name] != cd
                push!(own_cpls, cd)
            end
        end
    end
    rec.spec["blocks"] = own_blocks
    rec.spec["couplings"] = own_cpls
    isempty(del_set) ? delete!(rec.spec, "deleted_blocks") :
    (rec.spec["deleted_blocks"] = sort!(collect(del_set)))
    return nothing
end

function handle_node_action!(
        st::GUIState, nid::AbstractString, body;
        domain::AbstractString = ""
)::Dict{String, Any}
    return lock(st.lock) do
        sync_node_records!(st)
        haskey(st.node_records, nid) ||
            throw(ArgumentError("Workflow node `$nid` not found."))
        rec = st.node_records[nid]
        act = lowercase(strip(String(get(body, "action", ""))))
        dom = lowercase(strip(String(domain)))
        pushed_patch_op = nothing
        had_pres = haskey(rec.spec, "preserved_raw")
        snap_pres = had_pres ? deepcopy(rec.spec["preserved_raw"]) : nothing
        had_proles = haskey(rec.spec, "patch_bcs")
        snap_proles = had_proles ? deepcopy(rec.spec["patch_bcs"]) : nothing
        touched_pres = false
        touched_proles = false
        pushed_undo = false
        if rec.kind != "deform_mesh" && act != "reset_cps"
            push_node_undo_snapshot!(st, nid)
            pushed_undo = true
        end
        if rec.kind == "import_mesh"
            if act == "repair_baseline"
                rec.spec["repair_baseline"] = true
            elseif haskey(body, "path") || haskey(body, "paths")
                p = haskey(body, "path") ? String(body["path"]) :
                    String(body["paths"][1])
                rec.spec["path"] = p
                delete!(rec.spec, "repair_baseline")
                haskey(body, "unit") && (rec.spec["unit"] = String(body["unit"]))
                haskey(body, "zone_name") &&
                    (rec.spec["zone_name"] = String(body["zone_name"]))
            elseif haskey(body, "unit") || haskey(body, "zone_name")
                haskey(body, "unit") && (rec.spec["unit"] = String(body["unit"]))
                haskey(body, "zone_name") &&
                    (rec.spec["zone_name"] = String(body["zone_name"]))
            else
                throw(ArgumentError("Unsupported node action `$act` for `import_mesh`."))
            end
        elseif rec.kind == "mesh_assembly"
            if act == "rename_zone"
                zidx = string(Int(body["zone_index"]))
                rm = get!(rec.spec, "zone_renames", Dict{String, Any}())
                rm[zidx] = strip(String(body["new_name"]))
            else
                throw(ArgumentError("Unsupported node action `$act` for `mesh_assembly`."))
            end
        elseif rec.kind == "patch_rename"
            zkey = string(Int(get(body, "zone_index", 1)))
            if act == "set_preserve"
                _ensure_node_stage_ready!(st, nid)
                pres = String[String(x) for x in get(body, "cgns_patches", String[])]
                # Validate requested preserved raw patches do not overlap each other.
                if rec.stage_config !== nothing
                    iz = Int(get(body, "zone_index", 1))
                    if 1 <= iz <= length(rec.stage_config.mesh.zones)
                        raw_zone = _read_raw_zone_for_cfg(rec.stage_config.mesh.zones[iz])
                        partition_cgns_patches(raw_zone; preserved = pres)
                    end
                end
                pmap = get!(rec.spec, "preserved_raw", Dict{String, Any}())
                pmap[zkey] = pres
                touched_pres = true
            elseif act in ("rename_alias", "merge_patches", "split_patch",
                "batch_alias_prefix")
                omap = get!(rec.spec, "ops", Dict{String, Any}())
                zops = get!(omap, zkey, Any[])
                push!(zops, _deep_str_keys(body))
                pushed_patch_op = zops
            else
                throw(ArgumentError("Unsupported node action `$act` for `patch_rename`."))
            end
        elseif rec.kind in ("mesh_transform", "coordinate_system", "coordinate_transform")
            if haskey(body, "section") && body["section"] == "coordinate_system"
                rec.spec["coordinate_system"] = _deep_str_keys(body["data"])
            elseif haskey(body, "coordinate_system")
                rec.spec["coordinate_system"] = _deep_str_keys(body["coordinate_system"])
            elseif haskey(body, "op")
                ops = get!(rec.spec, "ops", Any[])
                if lowercase(String(body["op"])) == "reset"
                    empty!(ops)
                else
                    push!(ops, _deep_str_keys(body))
                end
            else
                throw(ArgumentError("Unsupported node action `$act` for `$(rec.kind)`."))
            end
        elseif rec.kind == "boundary_conditions"
            if act == "set_bc"
                cs_cur = rec.stage_config !== nothing ?
                         rec.stage_config.mesh.coordinate_system : CartesianCoordSystem()
                _record_patch_bc_override!(rec, body; coord_sys = cs_cur)
                touched_proles = true
                if haskey(body, "periodicity") && body["periodicity"] !== nothing
                    zkey = string(Int(get(body, "zone_index", 1)))
                    zmap = get!(rec.spec, "zones", Dict{String, Any}())
                    zd = get!(zmap, zkey, Dict{String, Any}())
                    zd["periodicity"] = _deep_str_keys(body["periodicity"])
                    if lowercase(strip(String(get(body["periodicity"], "type", "")))) ==
                       "none"
                        delete!(zd, "partner_pairs")
                    end
                end
            elseif act == "set_clearances"
                zkey = string(Int(get(body, "zone_index", 1)))
                raw_cls = get(body, "clearances", Any[])
                MeshAmoeba._parse_zone_clearances(raw_cls, "mesh.zones[$zkey]")
                zmap = get!(rec.spec, "zones", Dict{String, Any}())
                zd = get!(zmap, zkey, Dict{String, Any}())
                zd["clearances"] = _deep_str_keys(raw_cls)
            elseif act == "symmetry_planes" ||
                   (haskey(body, "section") && body["section"] == "symmetry_planes")
                zkey = string(Int(get(body, "zone_index", 1)))
                raw_d = get(body, "data", body)
                raw_planes = raw_d isa AbstractVector ? raw_d : get(raw_d, "planes", Any[])
                zmap = get!(rec.spec, "zones", Dict{String, Any}())
                zd = get!(zmap, zkey, Dict{String, Any}())
                zd["symmetry_planes"] = _deep_str_keys(raw_planes)
            elseif haskey(body, "periodicity") || haskey(body, "patch_names")
                zkey = string(Int(get(body, "zone_index", 1)))
                zmap = get!(rec.spec, "zones", Dict{String, Any}())
                zd = get!(zmap, zkey, Dict{String, Any}())
                if haskey(body, "periodicity") && body["periodicity"] !== nothing
                    zd["periodicity"] = _deep_str_keys(body["periodicity"])
                end
                if haskey(body, "patch_names") && length(body["patch_names"]) == 2
                    zd["partner_pairs"] = Any[String[String(x) for x in body["patch_names"]]]
                end
            else
                throw(ArgumentError("Unsupported node action `$act` for `boundary_conditions`."))
            end
        elseif rec.kind == "define_reference"
            if act in ("create", "rename", "delete")
                _ensure_node_stage_ready!(st, nid)
                rec.stage_config === nothing &&
                    throw(ArgumentError("Connect an upstream Mesh before editing references."))
                tmp = _make_temp_gui_state(rec)
                handle_ref_geom!(tmp, body)
                rec.spec["ref_geom"] = _serialize_ref_geom_list(tmp.config.ref_geom)
            elseif haskey(body, "ref_geom")
                rec.spec["ref_geom"] = _deep_str_keys(body["ref_geom"])
            else
                throw(ArgumentError("Unsupported node action `$act` for `define_reference`."))
            end
        elseif rec.kind in ("define_2d_ffd", "define_3d_ffd")
            if act in _FFD_NODE_ACTIONS
                _apply_ffd_action_to_node!(st, rec, body, act)
            elseif haskey(body, "blocks") || haskey(body, "couplings")
                haskey(body, "blocks") &&
                    (rec.spec["blocks"] = _deep_str_keys(body["blocks"]))
                haskey(body, "couplings") &&
                    (rec.spec["couplings"] = _deep_str_keys(body["couplings"]))
            else
                throw(ArgumentError("Unsupported node action `$act` for `$(rec.kind)`."))
            end
        elseif rec.kind == "surface_projection"
            if act in ("create", "update", "delete")
                _ensure_node_stage_ready!(st, nid)
                rec.stage_config === nothing &&
                    throw(ArgumentError("Connect an upstream Mesh or FFD first."))
                tmp = _make_temp_gui_state(rec)
                handle_surface_constraints!(tmp, body)
                rec.spec["surface_constraints"] = Any[_serialize_sc_entry(sc)
                                                      for sc in tmp.config.surface_constraints]
            elseif haskey(body, "surface_constraints")
                rec.spec["surface_constraints"] = _deep_str_keys(body["surface_constraints"])
            else
                throw(ArgumentError("Unsupported node action `$act` for `surface_projection`."))
            end
        elseif rec.kind == "define_design_variables"
            if act in ("create", "rename", "update", "move", "reorder", "delete")
                _ensure_node_stage_ready!(st, nid)
                rec.stage_config === nothing &&
                    throw(ArgumentError("Connect an upstream FFD first."))
                tmp = _make_temp_gui_state(rec)
                handle_dv!(tmp, body)
                rec.spec["design_variables"] = Any[_serialize_dv_entry(dv)
                                                   for dv in tmp.config.design_variables]
            elseif haskey(body, "design_variables")
                rec.spec["design_variables"] = _deep_str_keys(body["design_variables"])
            else
                throw(ArgumentError("Unsupported node action `$act` for `define_design_variables`."))
            end
        elseif rec.kind == "define_constraints"
            if act in ("create", "update", "delete")
                _ensure_node_stage_ready!(st, nid)
                rec.stage_config === nothing &&
                    throw(ArgumentError("Connect an upstream Mesh first."))
                tmp = _make_temp_gui_state(rec)
                handle_constraints!(tmp, body)
                rec.spec["constraints"] = Any[_serialize_constraint_entry(cc)
                                              for cc in tmp.config.constraints]
            elseif haskey(body, "constraints")
                rec.spec["constraints"] = _deep_str_keys(body["constraints"])
            else
                throw(ArgumentError("Unsupported node action `$act` for `define_constraints`."))
            end
        elseif rec.kind == "deform_mesh"
            _ensure_node_stage_ready!(st, nid)
            if dom == "ffd" || act in _FFD_NODE_ACTIONS
                handle_ffd!(st, body)
            elseif dom == "dv"
                handle_dv!(st, body)
            elseif dom == "surface_constraints"
                handle_surface_constraints!(st, body)
            elseif dom == "constraints"
                handle_constraints!(st, body)
            elseif dom == "ref_geom"
                handle_ref_geom!(st, body)
            elseif haskey(body, "section")
                handle_config_sections!(st, body)
            elseif act in ("create", "update", "delete", "rename", "move", "reorder")
                if haskey(body, "target_indices") || haskey(body, "order")
                    handle_dv!(st, body)
                elseif haskey(body, "kind") &&
                       String(body["kind"]) in
                       ("mirrored_cp", "plane_projection")
                    handle_surface_constraints!(st, body)
                elseif haskey(body, "type")
                    handle_constraints!(st, body)
                else
                    throw(ArgumentError("Unsupported node action `$act` for `deform_mesh`."))
                end
            else
                throw(ArgumentError("Unsupported node action `$act` for `deform_mesh`."))
            end
            if st.config !== nothing
                rec.stage_config = deepcopy(st.config)
                rec.stage_surfaces = [_copy_surface_cache(s) for s in st.surfaces]
                rec.stage_raw_patches = deepcopy(st.raw_patches)
                rec.stage_ffd_blocks = _ffd_blocks_dict(st)
                rec.stage_cp_coords = deepcopy(st.cp_coords)
                rec.stage_ref_geom = _serialize_ref_geom_list(st.config.ref_geom)
                rec.status = "ready"
                rec.status_message = "ready"
                rec.last_edge_sig = _incoming_edge_sig(st, nid)
            end
            _sync_node_spec_to_workflow!(st, rec)
            _mark_descendants_outdated!(st, nid)
            return node_state_dict(st, nid)
        else
            throw(ArgumentError("Unsupported node kind `$(rec.kind)`."))
        end
        _evaluate_node!(st, nid)
        if rec.status == "error"
            if pushed_patch_op !== nothing && !isempty(pushed_patch_op)
                pop!(pushed_patch_op)
            end
            if touched_pres
                had_pres ? (rec.spec["preserved_raw"] = snap_pres) :
                delete!(rec.spec, "preserved_raw")
            end
            if touched_proles
                had_proles ? (rec.spec["patch_bcs"] = snap_proles) :
                delete!(rec.spec, "patch_bcs")
            end
            if pushed_undo && !isempty(st.undo_stack) &&
               st.undo_stack[end].kind === :node_spec &&
               st.undo_stack[end].node_id == nid
                pop!(st.undo_stack)
            end
        end
        _mark_descendants_outdated!(st, nid)
        node_state_dict(st, nid)
    end
end
