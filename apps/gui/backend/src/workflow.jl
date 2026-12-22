const _WORKFLOW_NODE_TYPES = Set{String}([
    "import_mesh",
    "patch_rename",
    "mesh_assembly",
    "coordinate_system",
    "mesh_transform",
    "coordinate_transform",
    "periodic_interfaces",
    "define_2d_ffd",
    "define_3d_ffd",
    "surface_projection",
    "define_reference",
    "define_design_variables",
    "define_constraints",
    "deform_mesh"
])

const _WORKFLOW_PORT_KINDS = Set{String}([
    "mesh",
    "ffd",
    "ref_geom",
    "design_vars",
    "constraints"
])

const _FFD_NODE_TYPES = Set{String}(["define_2d_ffd", "define_3d_ffd"])
const _WORKFLOW_EDGE_STYLES = Set{String}(["bezier", "smoothstep"])
const _WORKFLOW_PHASES = Set{String}(["3A", "3B", "3C"])
const _WORKFLOW_STATUSES = Set{String}(["ready", "warning", "error"])

function _default_node_phase(node_type::AbstractString)::String
    if node_type in (
        "import_mesh", "patch_rename", "mesh_assembly",
        "coordinate_system", "mesh_transform", "coordinate_transform", "deform_mesh"
    )
        return "3A"
    elseif node_type in (
        "periodic_interfaces", "define_2d_ffd", "define_3d_ffd",
        "surface_projection", "define_reference"
    )
        return "3B"
    end
    return "3C"
end

const _LEGACY_HANDLE_TO_CANONICAL_OUT = Dict{String, String}(
    "mesh" => "mesh-out",
    "ffd" => "ffd-out",
    "ref_geom" => "ref-out",
    "design_vars" => "dv-out",
    "constraints" => "con-out"
)

const _LEGACY_HANDLE_TO_CANONICAL_IN = Dict{String, String}(
    "mesh" => "mesh-in",
    "ffd" => "ffd-in",
    "ref_geom" => "ref-in",
    "design_vars" => "dv-in",
    "constraints" => "con-in"
)

function _canonical_handle(handle::AbstractString, direction::Symbol)::String
    h = strip(String(handle))
    isempty(h) && return ""
    tbl = direction === :out ? _LEGACY_HANDLE_TO_CANONICAL_OUT :
          _LEGACY_HANDLE_TO_CANONICAL_IN
    return get(tbl, lowercase(h), h)
end

function _infer_port_kind(handle::AbstractString)::Union{Nothing, String}
    h = lowercase(strip(handle))
    isempty(h) && return nothing
    if h == "mesh-out" || h == "mesh-in" || h == "mesh" || startswith(h, "mesh-")
        return "mesh"
    elseif h == "ffd-out" || h == "ffd-in" || h == "ffd" || startswith(h, "ffd-")
        return "ffd"
    elseif h == "ref-out" || h == "ref-in" || h == "ref_geom" || startswith(h, "ref-")
        return "ref_geom"
    elseif h == "dv-out" || h == "dv-in" || h == "design_vars" || startswith(h, "dv-")
        return "design_vars"
    elseif h == "con-out" || h == "con-in" || h == "constraints" || startswith(h, "con-")
        return "constraints"
    end
    return nothing
end

function _status_rank(s::AbstractString)::Int
    s == "error" && return 2
    s == "warning" && return 1
    return 0
end

"""
    normalize_workflow(raw) -> Union{Nothing, Dict{String, Any}}

Validate and deep-normalize a serialized `WorkflowGraph` mapping using `String` keys and
canonical field shapes. Returns `nothing` when `raw === nothing`.
"""
function normalize_workflow(raw)::Union{Nothing, Dict{String, Any}}
    raw === nothing && return nothing
    raw isa AbstractDict ||
        throw(ArgumentError("`workflow` must be a mapping or null."))
    d = _deep_str_keys(raw)
    version = Int(get(d, "version", 1))
    edge_style = String(get(d, "edge_style", "bezier"))
    edge_style in _WORKFLOW_EDGE_STYLES ||
        throw(ArgumentError("Unsupported workflow edge_style `$edge_style`."))

    raw_nodes = get(d, "nodes", Any[])
    raw_nodes isa AbstractVector ||
        throw(ArgumentError("`workflow.nodes` must be a list."))
    nodes = Dict{String, Any}[]
    for rn in raw_nodes
        rn isa AbstractDict || throw(ArgumentError("Each workflow node must be a mapping."))
        nid = strip(String(get(rn, "id", "")))
        isempty(nid) && throw(ArgumentError("Workflow node `id` must be non-empty."))
        ntype = strip(String(get(rn, "type", "")))
        isempty(ntype) && throw(ArgumentError("Workflow node `$nid` missing `type`."))
        rpos = get(rn, "position", Dict{String, Any}("x" => 0.0, "y" => 0.0))
        rpos isa AbstractDict ||
            throw(ArgumentError("Workflow node `$nid` `position` must be a mapping."))
        px = Float64(get(rpos, "x", 0.0))
        py = Float64(get(rpos, "y", 0.0))
        (isfinite(px) && isfinite(py)) ||
            throw(ArgumentError("Workflow node `$nid` position must be finite."))

        rdata = get(rn, "data", Dict{String, Any}())
        rdata isa AbstractDict ||
            throw(ArgumentError("Workflow node `$nid` `data` must be a mapping."))
        d_type = strip(String(get(rdata, "nodeType", ntype)))
        phase = String(get(rdata, "phase", _default_node_phase(d_type)))
        phase in _WORKFLOW_PHASES || (phase = _default_node_phase(d_type))
        nd = Dict{String, Any}(
            "label" => String(get(rdata, "label", ntype)),
            "nodeType" => d_type,
            "phase" => phase
        )
        if haskey(rdata, "status") && rdata["status"] !== nothing
            st_s = String(rdata["status"])
            st_s in _WORKFLOW_STATUSES && (nd["status"] = st_s)
        end
        if haskey(rdata, "statusMessage") && rdata["statusMessage"] !== nothing
            nd["statusMessage"] = String(rdata["statusMessage"])
        end
        if haskey(rdata, "configRef") && rdata["configRef"] !== nothing
            nd["configRef"] = String(rdata["configRef"])
        end
        if haskey(rdata, "spec") && rdata["spec"] isa AbstractDict
            nd["spec"] = _deep_str_keys(rdata["spec"])
        end
        push!(
            nodes,
            Dict{String, Any}(
                "id" => nid,
                "type" => ntype,
                "position" => Dict{String, Any}("x" => px, "y" => py),
                "data" => nd
            )
        )
    end

    raw_edges = get(d, "edges", Any[])
    raw_edges isa AbstractVector ||
        throw(ArgumentError("`workflow.edges` must be a list."))
    edges = Dict{String, Any}[]
    for re in raw_edges
        re isa AbstractDict || throw(ArgumentError("Each workflow edge must be a mapping."))
        eid = strip(String(get(re, "id", "")))
        isempty(eid) && throw(ArgumentError("Workflow edge `id` must be non-empty."))
        src = strip(String(get(re, "source", "")))
        dst = strip(String(get(re, "target", "")))
        (isempty(src) || isempty(dst)) &&
            throw(ArgumentError("Workflow edge `$eid` requires non-empty source/target."))
        sh = _canonical_handle(String(get(re, "sourceHandle", "")), :out)
        th = _canonical_handle(String(get(re, "targetHandle", "")), :in)
        ed = Dict{String, Any}(
            "id" => eid,
            "source" => src,
            "sourceHandle" => sh,
            "target" => dst,
            "targetHandle" => th
        )
        if haskey(re, "data") && re["data"] isa AbstractDict &&
           haskey(re["data"], "portKind") && re["data"]["portKind"] !== nothing
            ed["data"] = Dict{String, Any}("portKind" => String(re["data"]["portKind"]))
        end
        push!(edges, ed)
    end

    out = Dict{String, Any}(
        "version" => version,
        "edge_style" => edge_style,
        "nodes" => nodes,
        "edges" => edges
    )
    if haskey(d, "patch_groups") && d["patch_groups"] !== nothing
        raw_pgs = d["patch_groups"]
        raw_pgs isa AbstractVector ||
            throw(ArgumentError("`workflow.patch_groups` must be a list."))
        pgs = Dict{String, Any}[]
        for rg in raw_pgs
            rg isa AbstractDict ||
                throw(ArgumentError("Each patch group must be a mapping."))
            gname = strip(String(get(rg, "name", "")))
            isempty(gname) &&
                throw(ArgumentError("Patch group `name` must be non-empty."))
            zidx = Int(get(rg, "zone_index", 1))
            raw_ps = get(rg, "patches", Any[])
            raw_ps isa AbstractVector ||
                throw(ArgumentError("Patch group `$gname` `patches` must be a list."))
            push!(
                pgs,
                Dict{String, Any}(
                    "name" => gname,
                    "zone_index" => zidx,
                    "patches" => String[String(p) for p in raw_ps]
                )
            )
        end
        out["patch_groups"] = pgs
    end
    for key in ("flowpath_hub_patches", "flowpath_shroud_patches")
        if haskey(d, key) && d[key] !== nothing
            raw_list = d[key]
            raw_list isa AbstractVector ||
                throw(ArgumentError("`workflow.$key` must be a list of patch names."))
            out[key] = String[String(p) for p in raw_list]
        end
    end
    return out
end

function _saved_node_lookup(wf::Union{Nothing, Dict{String, Any}})
    by_id = Dict{String, Dict{String, Any}}()
    wf === nothing && return by_id
    for n in get(wf, "nodes", Any[])
        if n isa AbstractDict && haskey(n, "id")
            by_id[String(n["id"])] = Dict{String, Any}(String(k) => v for (k, v) in n)
        end
    end
    return by_id
end

"""
    synthesize_workflow_from_state(st::GUIState) -> Dict{String, Any}

Synthesize a canonical left-to-right `WorkflowGraph` from `st.config`, preserving saved
node positions, labels, and `edge_style` from `st.workflow` whenever node IDs and types
match.
"""
function synthesize_workflow_from_state(st::GUIState)::Dict{String, Any}
    edge_style = (st.workflow !== nothing &&
                  get(st.workflow, "edge_style", "bezier") in _WORKFLOW_EDGE_STYLES) ?
                 String(st.workflow["edge_style"]) : "bezier"
    cfg = st.config
    if cfg === nothing
        return Dict{String, Any}(
            "version" => 1,
            "edge_style" => edge_style,
            "nodes" => Dict{String, Any}[],
            "edges" => Dict{String, Any}[]
        )
    end

    saved = _saved_node_lookup(st.workflow)
    nodes = Dict{String, Any}[]
    edges = Dict{String, Any}[]

    function add_node!(
            id::String, ntype::String, label::String, x::Float64, y::Float64;
            status::String = "ready", msg::String = "",
            config_ref::Union{Nothing, String} = nothing
    )
        pos = Dict{String, Any}("x" => x, "y" => y)
        final_label = label
        if haskey(saved, id)
            sn = saved[id]
            if String(get(sn, "type", "")) == ntype
                sp = get(sn, "position", nothing)
                if sp isa AbstractDict && haskey(sp, "x") && haskey(sp, "y")
                    sx = Float64(sp["x"])
                    sy = Float64(sp["y"])
                    if isfinite(sx) && isfinite(sy)
                        pos = Dict{String, Any}("x" => sx, "y" => sy)
                    end
                end
                sd = get(sn, "data", nothing)
                if sd isa AbstractDict && haskey(sd, "label")
                    sl = strip(String(sd["label"]))
                    !isempty(sl) && (final_label = sl)
                end
            end
        end
        nd = Dict{String, Any}(
            "label" => final_label,
            "nodeType" => ntype,
            "phase" => _default_node_phase(ntype),
            "status" => status,
            "statusMessage" => msg
        )
        config_ref !== nothing && (nd["configRef"] = config_ref)
        if haskey(saved, id)
            sd = get(saved[id], "data", nothing)
            if sd isa AbstractDict && haskey(sd, "spec") && sd["spec"] isa AbstractDict
                nd["spec"] = deepcopy(sd["spec"])
            end
        end
        push!(
            nodes,
            Dict{String, Any}(
                "id" => id,
                "type" => ntype,
                "position" => pos,
                "data" => nd
            )
        )
        return id
    end

    function add_edge!(
            src::String, sh::String, dst::String, th::String, port_kind::String
    )
        eid = "e_$(src)_$(sh)__$(dst)_$(th)"
        push!(
            edges,
            Dict{String, Any}(
                "id" => eid,
                "source" => src,
                "sourceHandle" => sh,
                "target" => dst,
                "targetHandle" => th,
                "data" => Dict{String, Any}("portKind" => port_kind)
            )
        )
        return eid
    end

    x = 40.0
    dx = 260.0
    y_main = 160.0
    y_sub = 340.0

    import_id = add_node!(
        "import_mesh_1", "import_mesh", "Import Mesh", x, y_main;
        msg = "$(length(cfg.mesh.zones)) zone(s)", config_ref = "mesh"
    )
    x += dx
    mesh_tail = import_id

    patch_id = add_node!(
        "patch_rename_1", "patch_rename", "Patch Rename", x, y_main;
        msg = "$(sum(length(z.patches) for z in cfg.mesh.zones)) patch(es)",
        config_ref = "mesh.patches"
    )
    add_edge!(mesh_tail, "mesh-out", patch_id, "mesh-in", "mesh")
    mesh_tail = patch_id
    x += dx

    if length(cfg.mesh.zones) > 1
        asm_id = add_node!(
            "mesh_assembly_1", "mesh_assembly", "Mesh Assembly", x, y_main;
            msg = "$(length(cfg.mesh.zones)) zones", config_ref = "mesh.zones"
        )
        add_edge!(mesh_tail, "mesh-out", asm_id, "mesh-in", "mesh")
        mesh_tail = asm_id
        x += dx
    end

    if any(st.zone_transformed)
        xf_id = add_node!(
            "coordinate_transform_1", "coordinate_transform", "Coordinate Transform",
            x, y_main; msg = "transformed", config_ref = "mesh.transform"
        )
        add_edge!(mesh_tail, "mesh-out", xf_id, "mesh-in", "mesh")
        mesh_tail = xf_id
        x += dx
    end

    has_per = any(
        !(z.periodicity isa NoPeriodicity) || !isempty(z.symmetry_planes)
    for z in cfg.mesh.zones
    )
    if has_per
        per_id = add_node!(
            "periodic_interfaces_1", "periodic_interfaces", "Periodic / Symmetry",
            x, y_main; msg = "configured", config_ref = "mesh.periodicity"
        )
        add_edge!(mesh_tail, "mesh-out", per_id, "mesh-in", "mesh")
        mesh_tail = per_id
        x += dx
    end

    ref_id = nothing
    if !isempty(cfg.ref_geom)
        ref_id = add_node!(
            "define_reference_1", "define_reference", "Reference Geometry",
            max(300.0, x - dx), y_sub;
            msg = "$(length(cfg.ref_geom)) ref(s)", config_ref = "ref_geom"
        )
        add_edge!(mesh_tail, "mesh-out", ref_id, "mesh-in", "mesh")
    end

    ffd_tail = nothing
    if cfg.ffd !== nothing && !isempty(cfg.ffd.blocks)
        n2d = count(b -> b.dim == 2, cfg.ffd.blocks)
        n3d = count(b -> b.dim == 3, cfg.ffd.blocks)
        if n2d > 0
            f2_id = add_node!(
                "define_2d_ffd_1", "define_2d_ffd", "Define 2D FFD", x, y_main;
                msg = "$n2d block(s)", config_ref = "ffd"
            )
            add_edge!(mesh_tail, "mesh-out", f2_id, "mesh-in", "mesh")
            ffd_tail = f2_id
            x += dx
        end
        if n3d > 0
            f3_id = add_node!(
                "define_3d_ffd_1", "define_3d_ffd", "Define 3D FFD", x, y_main;
                msg = "$n3d block(s)", config_ref = "ffd"
            )
            if ffd_tail !== nothing
                add_edge!(ffd_tail, "ffd-out", f3_id, "ffd-in", "ffd")
            else
                add_edge!(mesh_tail, "mesh-out", f3_id, "mesh-in", "mesh")
            end
            ffd_tail = f3_id
            x += dx
        end
        if !isempty(cfg.surface_constraints)
            proj_id = add_node!(
                "surface_projection_1", "surface_projection", "Surface Constraints",
                x, y_main;
                msg = "$(length(cfg.surface_constraints)) rule(s)",
                config_ref = "surface_constraints"
            )
            add_edge!(mesh_tail, "mesh-out", proj_id, "mesh-in", "mesh")
            ffd_tail !== nothing &&
                add_edge!(ffd_tail, "ffd-out", proj_id, "ffd-in", "ffd")
            ref_id !== nothing &&
                add_edge!(ref_id, "ref-out", proj_id, "ref-in", "ref_geom")
            ffd_tail = proj_id
            x += dx
        end
    end

    dv_id = nothing
    if !isempty(cfg.design_variables)
        dv_id = add_node!(
            "define_design_variables_1", "define_design_variables", "Design Variables",
            x, y_main;
            msg = "$(length(cfg.design_variables)) DV(s)",
            config_ref = "design_variables"
        )
        ffd_tail !== nothing && add_edge!(ffd_tail, "ffd-out", dv_id, "ffd-in", "ffd")
        ref_id !== nothing && add_edge!(ref_id, "ref-out", dv_id, "ref-in", "ref_geom")
    end

    con_id = nothing
    if !isempty(cfg.constraints)
        con_id = add_node!(
            "define_constraints_1", "define_constraints", "Constraints",
            x, y_sub;
            msg = "$(length(cfg.constraints)) constraint(s)",
            config_ref = "constraints"
        )
        add_edge!(mesh_tail, "mesh-out", con_id, "mesh-in", "mesh")
        ref_id !== nothing && add_edge!(ref_id, "ref-out", con_id, "ref-in", "ref_geom")
    end

    (dv_id !== nothing || con_id !== nothing) && (x += dx)

    def_id = add_node!(
        "deform_mesh_1", "deform_mesh", "Deform Mesh", x, y_main;
        msg = "live preview", config_ref = "output"
    )
    add_edge!(mesh_tail, "mesh-out", def_id, "mesh-in", "mesh")
    ffd_tail !== nothing && add_edge!(ffd_tail, "ffd-out", def_id, "ffd-in", "ffd")
    dv_id !== nothing &&
        add_edge!(dv_id, "dv-out", def_id, "dv-in", "design_vars")
    con_id !== nothing &&
        add_edge!(con_id, "con-out", def_id, "con-in", "constraints")

    out = Dict{String, Any}(
        "version" => 1,
        "edge_style" => edge_style,
        "nodes" => nodes,
        "edges" => edges
    )
    if st.workflow !== nothing && haskey(st.workflow, "patch_groups")
        out["patch_groups"] = deepcopy(st.workflow["patch_groups"])
    end
    if st.workflow !== nothing
        for key in ("flowpath_hub_patches", "flowpath_shroud_patches")
            if haskey(st.workflow, key)
                out[key] = deepcopy(st.workflow[key])
            end
        end
    end
    return out
end

"""
    compile_workflow_graph(st::GUIState, body) -> Dict{String, Any}

Validate a `WorkflowGraph` DAG for acyclicity (Kahn's topological sort), port type
compatibility, `coordinate_transform` ordering relative to FFD nodes, and upstream
`import_mesh` reachability. Persists the normalized graph to `st.workflow` unless
`body["persist"] === false`.
"""
function compile_workflow_graph(st::GUIState, body)::Dict{String, Any}
    raw_wf = if haskey(body, "workflow")
        body["workflow"]
    elseif haskey(body, "nodes") || haskey(body, "edges")
        body
    else
        st.workflow
    end
    wf = normalize_workflow(raw_wf)
    if wf === nothing
        return Dict{String, Any}(
            "ok" => true,
            "valid" => false,
            "errors" => String["No workflow graph provided."],
            "node_status" => Dict{String, Dict{String, Any}}()
        )
    end

    nodes = wf["nodes"]
    edges = wf["edges"]
    errors = String[]
    node_status = Dict{String, Dict{String, Any}}()
    node_types = Dict{String, String}()

    function flag!(nid::AbstractString, level::AbstractString, msg::AbstractString)
        key = String(nid)
        lvl = String(level)
        m = String(msg)
        cur = get!(node_status, key) do
            Dict{String, Any}("status" => "ready", "message" => "")
        end
        if _status_rank(lvl) > _status_rank(cur["status"])
            cur["status"] = lvl
            cur["message"] = m
        elseif _status_rank(lvl) == _status_rank(cur["status"]) && !isempty(m)
            cur["message"] = isempty(cur["message"]) ? m : "$(cur["message"]); $m"
        end
        return nothing
    end

    node_ids = String[]
    for n in nodes
        nid = n["id"]
        ntype = n["type"]
        if haskey(node_types, nid)
            push!(errors, "Duplicate node id `$nid`.")
            flag!(nid, "error", "Duplicate node id")
            continue
        end
        node_types[nid] = ntype
        push!(node_ids, nid)
        node_status[nid] = Dict{String, Any}("status" => "ready", "message" => "")
        if !(ntype in _WORKFLOW_NODE_TYPES)
            msg = "Unknown node type `$ntype`."
            push!(errors, msg)
            flag!(nid, "error", msg)
        end
    end

    adj = Dict{String, Vector{String}}(nid => String[] for nid in node_ids)
    indeg = Dict{String, Int}(nid => 0 for nid in node_ids)
    seen_edges = Set{NTuple{4, String}}()

    for e in edges
        eid = e["id"]
        src = e["source"]
        dst = e["target"]
        sh = e["sourceHandle"]
        th = e["targetHandle"]
        if !haskey(node_types, src) || !haskey(node_types, dst)
            msg = "Edge `$eid` references missing node (`$src` -> `$dst`)."
            push!(errors, msg)
            haskey(node_types, src) && flag!(src, "error", "Missing edge target")
            haskey(node_types, dst) && flag!(dst, "error", "Missing edge source")
            continue
        end
        ekey = (src, sh, dst, th)
        if ekey in seen_edges
            msg = "Duplicate edge `$eid` (`$src:$sh` -> `$dst:$th`)."
            push!(errors, msg)
            flag!(src, "error", msg)
            flag!(dst, "error", msg)
            continue
        end
        push!(seen_edges, ekey)
        if src == dst
            msg = "Self-loop detected on node `$src`."
            push!(errors, msg)
            flag!(src, "error", msg)
        end

        src_kind = _infer_port_kind(sh)
        dst_kind = _infer_port_kind(th)
        decl_kind = nothing
        if haskey(e, "data") && e["data"] isa AbstractDict &&
           haskey(e["data"], "portKind")
            pk = String(e["data"]["portKind"])
            if pk in _WORKFLOW_PORT_KINDS
                decl_kind = pk
            else
                msg = "Edge `$eid` has invalid portKind `$pk`."
                push!(errors, msg)
                flag!(src, "error", msg)
                flag!(dst, "error", msg)
            end
        end
        if src_kind !== nothing && dst_kind !== nothing && src_kind != dst_kind
            msg = "Incompatible ports on edge `$eid`: `$src_kind` -> `$dst_kind`."
            push!(errors, msg)
            flag!(src, "error", msg)
            flag!(dst, "error", msg)
        elseif decl_kind !== nothing &&
               ((src_kind !== nothing && src_kind != decl_kind) ||
                (dst_kind !== nothing && dst_kind != decl_kind))
            msg = "Edge `$eid` portKind `$decl_kind` mismatches handles."
            push!(errors, msg)
            flag!(src, "error", msg)
            flag!(dst, "error", msg)
        end

        push!(adj[src], dst)
        indeg[dst] += 1
    end

    # Kahn's topological sort for cycle detection.
    queue = String[nid for nid in node_ids if indeg[nid] == 0]
    visited_count = 0
    while !isempty(queue)
        u = popfirst!(queue)
        visited_count += 1
        for v in adj[u]
            indeg[v] -= 1
            indeg[v] == 0 && push!(queue, v)
        end
    end
    if visited_count < length(node_ids)
        push!(errors, "Workflow graph contains a cycle.")
        for nid in node_ids
            if indeg[nid] > 0
                flag!(nid, "error", "Part of a cycle")
            end
        end
    end

    # Enforce `coordinate_transform` strictly upstream of FFD nodes (never downstream / between).
    for nid in node_ids
        node_types[nid] in _FFD_NODE_TYPES || continue
        seen = Set{String}([nid])
        stack = copy(adj[nid])
        while !isempty(stack)
            cur = pop!(stack)
            cur in seen && continue
            push!(seen, cur)
            if node_types[cur] == "coordinate_transform"
                msg = "`coordinate_transform` node `$cur` cannot be downstream of or between FFD nodes (`$nid`)."
                push!(errors, msg)
                flag!(nid, "error", "coordinate_transform downstream of FFD")
                flag!(cur, "error", "Must be upstream of all FFD nodes")
            end
            for nxt in adj[cur]
                nxt in seen || push!(stack, nxt)
            end
        end
    end

    # Enforce upstream `import_mesh` presence and reachability.
    import_ids = String[nid for nid in node_ids if node_types[nid] == "import_mesh"]
    if !isempty(node_ids) && isempty(import_ids)
        push!(errors, "Workflow must include an `import_mesh` node.")
        for nid in node_ids
            if node_types[nid] in _FFD_NODE_TYPES || node_types[nid] == "deform_mesh"
                flag!(nid, "error", "Missing upstream import_mesh")
            end
        end
    elseif !isempty(import_ids)
        reachable = Set{String}(import_ids)
        bfs = copy(import_ids)
        while !isempty(bfs)
            u = popfirst!(bfs)
            for v in adj[u]
                if !(v in reachable)
                    push!(reachable, v)
                    push!(bfs, v)
                end
            end
        end
        for nid in node_ids
            ntype = node_types[nid]
            if !(nid in reachable) && ntype != "define_reference"
                if ntype in _FFD_NODE_TYPES || ntype == "deform_mesh"
                    msg = "Node `$nid` ($ntype) has no upstream `import_mesh` connection."
                    push!(errors, msg)
                    flag!(nid, "error", "No upstream import_mesh")
                else
                    flag!(nid, "warning", "Not connected to an upstream import_mesh")
                end
            end
        end
    end

    if Bool(get(body, "persist", true))
        st.workflow = wf
    end

    return Dict{String, Any}(
        "ok" => true,
        "valid" => isempty(errors),
        "errors" => errors,
        "node_status" => node_status
    )
end
