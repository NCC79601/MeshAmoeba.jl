const _MIME_TYPES = Dict{String, String}(
    ".html" => "text/html; charset=utf-8",
    ".js" => "application/javascript; charset=utf-8",
    ".mjs" => "application/javascript; charset=utf-8",
    ".css" => "text/css; charset=utf-8",
    ".json" => "application/json; charset=utf-8",
    ".svg" => "image/svg+xml",
    ".png" => "image/png",
    ".woff2" => "font/woff2",
    ".wasm" => "application/wasm"
)

const _LOCALHOST_ORIGIN_RE = r"^https?://(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$"

function _is_allowed_origin(origin::AbstractString)::Bool
    return isempty(origin) || occursin(_LOCALHOST_ORIGIN_RE, origin)
end

function _cors_headers(origin::AbstractString)::Vector{Pair{String, String}}
    if isempty(origin) || !occursin(_LOCALHOST_ORIGIN_RE, origin)
        return ["Vary" => "Origin"]
    end
    return [
        "Access-Control-Allow-Origin" => String(origin),
        "Access-Control-Allow-Methods" => "GET, POST, OPTIONS",
        "Access-Control-Allow-Headers" => "Content-Type",
        "Vary" => "Origin"
    ]
end

function _json_resp(status::Int, payload, origin::AbstractString = "")::HTTP.Response
    hdrs = vcat(["Content-Type" => "application/json; charset=utf-8"], _cors_headers(origin))
    return HTTP.Response(status, hdrs, JSON3.write(payload))
end

function _bin_resp(bytes::Vector{UInt8}, origin::AbstractString = "")::HTTP.Response
    hdrs = vcat(["Content-Type" => "application/octet-stream"], _cors_headers(origin))
    return HTTP.Response(200, hdrs, bytes)
end

function _parse_json_body(req::HTTP.Request)
    isempty(req.body) && return Dict{String, Any}()
    return JSON3.read(String(req.body), Dict{String, Any})
end

function _serve_static(
        dist_dir::AbstractString, path::AbstractString, origin::AbstractString
)::HTTP.Response
    isempty(dist_dir) &&
        return _json_resp(404, Dict("ok" => false, "error" => "No dist directory."), origin)
    decoded = HTTP.URIs.unescapeuri(path)
    occursin('\0', decoded) && return HTTP.Response(403, _cors_headers(origin), "Forbidden")
    rel = decoded == "/" ? "index.html" : lstrip(decoded, '/')
    root = normpath(abspath(dist_dir))
    sep = Base.Filesystem.path_separator
    root_prefix = endswith(root, sep) ? root : root * sep
    candidate = normpath(joinpath(root, rel))
    if candidate != root && !startswith(candidate, root_prefix)
        return HTTP.Response(403, _cors_headers(origin), "Forbidden")
    end
    if !isfile(candidate)
        return HTTP.Response(404, _cors_headers(origin), "Not Found")
    end
    real_root = realpath(root)
    real_prefix = endswith(real_root, sep) ? real_root : real_root * sep
    real_cand = realpath(candidate)
    if !startswith(real_cand, real_prefix)
        return HTTP.Response(403, _cors_headers(origin), "Forbidden")
    end
    ext = lowercase(splitext(real_cand)[2])
    ctype = get(_MIME_TYPES, ext, "application/octet-stream")
    hdrs = vcat(["Content-Type" => ctype], _cors_headers(origin))
    return HTTP.Response(200, hdrs, read(real_cand))
end

function _route_api(
        st::GUIState,
        method::AbstractString,
        path::AbstractString,
        body,
        origin::AbstractString;
        query::AbstractDict{String, String} = Dict{String, String}()
)::HTTP.Response
    if method == "GET" && path == "/api/health"
        return _json_resp(200, Dict("ok" => true, "status" => "ready"), origin)
    elseif method == "GET" && path == "/api/state"
        return _json_resp(200, state_dict(st), origin)
    elseif method == "GET" && path == "/api/mesh/surface"
        bytes = lock(st.lock) do
            pack_mag2_surface(st.surfaces)
        end
        return _bin_resp(bytes, origin)
    elseif method == "GET" && path == "/api/mesh/deformed"
        bytes = lock(st.lock) do
            zverts = [sc.verts for sc in st.surfaces]
            pack_mag1_frame(
                0, 0.0, copy(st.alpha), deepcopy(st.cp_coords),
                deepcopy(st.last_constraints), st.any_violated, zverts;
                constraints_stale = st.constraints_stale,
                cp_block_coords = deepcopy(st.cp_block_coords),
                volume_stale = st.volume_stale
            )
        end
        return _bin_resp(bytes, origin)
    elseif method == "GET" && startswith(path, "/api/mesh/obstacle/")
        idx_s = path[(length("/api/mesh/obstacle/") + 1):end]
        idx = tryparse(Int, idx_s)
        idx === nothing &&
            return _json_resp(
                400, Dict("ok" => false, "error" => "Invalid obstacle index."), origin
            )
        obs = lock(st.lock) do
            (1 <= idx <= length(st.obstacles)) ? st.obstacles[idx] : nothing
        end
        obs === nothing &&
            return _json_resp(
                404, Dict("ok" => false, "error" => "Obstacle $idx not found."), origin
            )
        return _bin_resp(pack_mag3_obstacle(obs.name, obs.mode, obs.verts, obs.tris), origin)
    elseif method == "POST" && path == "/api/fs/pick"
        # Run native system file dialog OUTSIDE st.lock so live WS frames never block.
        return _json_resp(200, pick_system_path(body), origin)
    elseif method == "POST" && path == "/api/mesh/import"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(200, handle_node_action!(st, String(body["node_id"]), body), origin)
        end
        return _json_resp(200, handle_mesh_import!(st, body), origin)
    elseif method == "POST" && path == "/api/mesh/repair-baseline"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(
                    st, String(body["node_id"]),
                    Dict{String, Any}("action" => "repair_baseline")
                ),
                origin
            )
        end
        return _json_resp(200, handle_mesh_repair_baseline!(st), origin)
    elseif method == "POST" && path == "/api/mesh/transform"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(200, handle_node_action!(st, String(body["node_id"]), body), origin)
        end
        return _json_resp(200, handle_mesh_transform!(st, body), origin)
    elseif method == "GET" && path == "/api/mesh/raw-patches"
        nid_q = strip(get(query, "node_id", ""))
        payload = lock(st.lock) do
            if !isempty(nid_q)
                sync_node_records!(st)
                if haskey(st.node_records, nid_q) &&
                   st.node_records[nid_q].stage_config !== nothing
                    ns = node_state_dict(st, nid_q)
                    Dict{String, Any}(
                        "ok" => true,
                        "zones" => [Dict{String, Any}(
                             "zone_index" => z["zone_index"],
                             "name" => z["name"],
                             "raw_patches" => z["raw_patches"]
                         ) for z in ns["zones"]]
                    )
                else
                    Dict{String, Any}("ok" => true, "zones" => Dict{String, Any}[])
                end
            elseif st.config === nothing
                Dict{String, Any}("ok" => true, "zones" => Dict{String, Any}[])
            else
                Dict{String, Any}(
                    "ok" => true,
                    "zones" => [Dict{String, Any}(
                         "zone_index" => iz,
                         "name" => st.config.mesh.zones[iz].name,
                         "raw_patches" => _annotate_raw_patches(st, iz)
                     ) for iz in eachindex(st.config.mesh.zones)]
                )
            end
        end
        return _json_resp(200, payload, origin)
    elseif method == "POST" && (path == "/api/mesh/patches" || path == "/api/patches")
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body;
                    domain = "patches"),
                origin
            )
        end
        return _json_resp(200, handle_mesh_patches!(st, body), origin)
    elseif method == "POST" && path == "/api/mesh/periodic/infer"
        return _json_resp(200, infer_periodicity(st, body), origin)
    elseif (method == "POST" || method == "GET") && path == "/api/mesh/flowpath"
        return _json_resp(200, compute_flowpath(st, body), origin)
    elseif method == "POST" && path == "/api/history/undo"
        nid_opt = String(strip(String(get(body, "node_id", ""))))
        snap_res = lock(st.lock) do
            if !isempty(st.undo_stack)
                prev = pop!(st.undo_stack)
                cur = _capture_matching_snapshot(st, prev)
                push!(st.redo_stack, cur)
                _restore_history_snapshot!(st, prev)
            end
            (!isempty(nid_opt) && haskey(st.node_records, nid_opt)) ?
            node_state_dict(st, nid_opt) : state_dict(st)
        end
        return _json_resp(200, snap_res, origin)
    elseif method == "POST" && path == "/api/history/redo"
        nid_opt = String(strip(String(get(body, "node_id", ""))))
        snap_res = lock(st.lock) do
            if !isempty(st.redo_stack)
                nxt = pop!(st.redo_stack)
                cur = _capture_matching_snapshot(st, nxt)
                push!(st.undo_stack, cur)
                _restore_history_snapshot!(st, nxt)
            end
            (!isempty(nid_opt) && haskey(st.node_records, nid_opt)) ?
            node_state_dict(st, nid_opt) : state_dict(st)
        end
        return _json_resp(200, snap_res, origin)
    elseif method == "POST" &&
           (path == "/api/config/sections" || path == "/api/config/section")
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(200, handle_node_action!(st, String(body["node_id"]), body), origin)
        end
        return _json_resp(200, handle_config_sections!(st, body), origin)
    elseif method == "POST" && path == "/api/config/load"
        load_case!(st, String(body["path"]))
        return _json_resp(200, state_dict(st), origin)
    elseif method == "POST" && path == "/api/state/save"
        dst = abspath(String(body["path"]))
        out_path = lock(st.lock) do
            st.session === nothing && throw(ArgumentError("No active session loaded."))
            save_deformation_state(
                dst, st.session;
                alpha = st.alpha,
                cp_deltas_3d = st.cp_deltas,
                cp_deltas_2d = st.cp_deltas_2d
            )
        end
        return _json_resp(200, Dict("ok" => true, "path" => out_path), origin)
    elseif method == "POST" && path == "/api/state/load"
        src = abspath(String(body["path"]))
        res = lock(st.lock) do
            st.session === nothing && throw(ArgumentError("No active session loaded."))
            alpha_l, cp3_l, cp2_l = load_deformation_state(src, st.session)
            if length(alpha_l) == length(st.alpha)
                copyto!(st.alpha, alpha_l)
            end
            if size(cp3_l) == size(st.cp_deltas)
                copyto!(st.cp_deltas, cp3_l)
            end
            if size(cp2_l) == size(st.cp_deltas_2d)
                copyto!(st.cp_deltas_2d, cp2_l)
            end
            eval_surface_and_constraints!(st)
            st.volume_solved = false
            st.volume_stale = st.last_quality !== nothing
            state_dict(st)
        end
        return _json_resp(200, res, origin)
    elseif method == "POST" && path == "/api/script/save"
        dst = abspath(String(body["path"]))
        content = String(get(body, "content", ""))
        mkpath(dirname(dst))
        write(dst, content)
        return _json_resp(200, Dict("ok" => true, "path" => dst), origin)
    elseif method == "POST" && path == "/api/script/load"
        src = abspath(String(body["path"]))
        isfile(src) || throw(ArgumentError("Script file not found: `$src`."))
        content = read(src, String)
        return _json_resp(
            200,
            Dict("ok" => true, "path" => src, "name" => basename(src), "content" =>
                content),
            origin
        )
    elseif method == "POST" && path == "/api/config/save"
        dst = String(body["path"])
        rel = Bool(get(body, "relativize", true))
        has_wf = haskey(body, "workflow")
        transformed_files = String[]
        lock(st.lock) do
            if has_wf
                st.workflow = normalize_workflow(body["workflow"])
                sync_node_records!(st)
                _resync_all_node_specs_to_workflow!(st)
            else
                _resync_all_node_specs_to_workflow!(st)
            end
            save_cfg, mesh_rec = _assemble_save_config(st)
            save_cfg === nothing && throw(ArgumentError("No active config loaded."))
            abs_dst = abspath(dst)
            save_cfg, written = _write_transformed_cgns_and_repoint(
                st, dirname(abs_dst); cfg = save_cfg, mesh_rec = mesh_rec
            )
            append!(transformed_files, written)
            mkpath(dirname(abs_dst))
            bdir = rel ? dirname(abs_dst) : ""
            out_dict = MeshAmoeba.config_to_dict(save_cfg; base_dir = bdir)
            if st.workflow !== nothing
                out_dict["workflow"] = deepcopy(st.workflow)
            end
            MeshAmoeba.YAML.write_file(abs_dst, out_dict)
        end
        return _json_resp(
            200,
            Dict("ok" => true, "path" => abspath(dst), "transformed_files" =>
                transformed_files),
            origin
        )
    elseif method == "POST" && path == "/api/workflow/state"
        wf, statuses = lock(st.lock) do
            st.workflow = normalize_workflow(get(body, "workflow", nothing))
            sync_node_records!(st)
            _resync_all_node_specs_to_workflow!(st)
            (
                st.workflow === nothing ? nothing : deepcopy(st.workflow),
                _node_statuses_dict(st)
            )
        end
        return _json_resp(
            200, Dict("ok" => true, "workflow" => wf, "node_statuses" => statuses), origin
        )
    elseif method == "POST" && path == "/api/workflow/update-all"
        return _json_resp(200, update_all_nodes!(st), origin)
    elseif startswith(path, "/api/node/")
        rest = path[(length("/api/node/") + 1):end]
        parts = split(rest, '/')
        length(parts) == 2 ||
            return _json_resp(
                400, Dict("ok" => false, "error" => "Invalid node route: $path"), origin
            )
        nid = HTTP.URIs.unescapeuri(String(parts[1]))
        sub = String(parts[2])
        if method == "GET" && sub == "state"
            return _json_resp(200, node_state_dict(st, nid), origin)
        elseif method == "GET" && sub == "surface"
            return _bin_resp(pack_node_mag2_surface(st, nid), origin)
        elseif method == "POST" && sub == "update"
            return _json_resp(200, update_node!(st, nid), origin)
        elseif method == "POST" && sub == "reset"
            return _json_resp(200, reset_node!(st, nid), origin)
        elseif method == "POST" && sub == "action"
            return _json_resp(200, handle_node_action!(st, nid, body), origin)
        end
        return _json_resp(
            404, Dict("ok" => false, "error" => "Unknown node endpoint: $method $path"),
            origin
        )
    elseif method == "POST" && path == "/api/workflow/from-yaml"
        wf = lock(st.lock) do
            synthesized = synthesize_workflow_from_state(st)
            if Bool(get(body, "persist", true))
                st.workflow = deepcopy(synthesized)
                empty!(st.node_records)
                _seed_node_specs_from_config!(st)
                st.workflow === nothing ? synthesized : deepcopy(st.workflow)
            else
                synthesized
            end
        end
        return _json_resp(200, Dict("ok" => true, "workflow" => wf), origin)
    elseif method == "POST" && path == "/api/workflow/compile"
        res = lock(st.lock) do
            compile_workflow_graph(st, body)
        end
        return _json_resp(200, res, origin)
    elseif method == "POST" && path == "/api/export"
        resp = lock(st.lock) do
            st.session === nothing && throw(ArgumentError("No active session loaded."))
            out_dir = haskey(body, "output_dir") ? String(body["output_dir"]) :
                      st.config.output.directory
            reused_volume = st.volume_solved && !st.volume_stale
            qlist = st.last_quality
            if reused_volume
                _sync_surfaces_from_volume!(st)
            else
                qlist = run_volume_quality!(st)
            end
            ps_active, ps_agg = qlist === nothing ? (false, nothing) :
                                _aggregate_post_smoothing_stats(qlist)
            exp_files = export_session(st.session; output_dir = out_dir)
            Dict{String, Any}(
                "ok" => true,
                "files" => exp_files,
                "reused_volume" => reused_volume,
                "quality" => qlist,
                "post_smoothing_active" => ps_active,
                "post_smoothing_stats" => ps_agg
            )
        end
        return _json_resp(200, resp, origin)
    elseif method == "POST" && path == "/api/ref-geom"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body;
                    domain = "ref_geom"),
                origin
            )
        end
        return _json_resp(200, handle_ref_geom!(st, body), origin)
    elseif method == "GET" && path == "/api/ffd/coverage"
        bidx = parse(Int, get(query, "block_index", "1"))
        nid_q = strip(get(query, "node_id", ""))
        return _json_resp(200, compute_ffd_coverage(st, bidx; node_id = nid_q), origin)
    elseif method == "POST" && path == "/api/ffd"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body; domain = "ffd"),
                origin
            )
        end
        return _json_resp(200, handle_ffd!(st, body), origin)
    elseif method == "POST" && path == "/api/dv"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body; domain = "dv"),
                origin
            )
        end
        return _json_resp(200, handle_dv!(st, body), origin)
    elseif method == "POST" && path == "/api/surface-constraints"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body;
                    domain = "surface_constraints"),
                origin
            )
        end
        return _json_resp(200, handle_surface_constraints!(st, body), origin)
    elseif method == "POST" && path == "/api/constraints"
        if haskey(body, "node_id") && body["node_id"] !== nothing &&
           !isempty(String(body["node_id"]))
            return _json_resp(
                200,
                handle_node_action!(st, String(body["node_id"]), body;
                    domain = "constraints"),
                origin
            )
        end
        return _json_resp(200, handle_constraints!(st, body), origin)
    elseif method == "POST" && path == "/api/session/reset"
        return _json_resp(200, reset_session!(st), origin)
    elseif method == "POST" && path == "/api/idwarp/preview"
        enabled = Bool(get(body, "enabled", true))
        res = lock(st.lock) do
            st.preview_idwarp = enabled
            if st.session !== nothing && st.config !== nothing
                if enabled && st.volume_solved && !st.volume_stale
                    _sync_surfaces_from_volume!(st)
                else
                    eval_surface_fast!(st; run_preview = enabled, mark_volume_stale = false)
                end
            end
            state_dict(st)
        end
        return _json_resp(200, res, origin)
    elseif method == "POST" && path == "/api/volume/run"
        max_neg = Int(get(body, "max_negative_cells", 200))
        qlist = run_volume_quality!(st)
        neg = extract_negative_cells(st; max_cells = max_neg)
        ps_active, ps_agg = _aggregate_post_smoothing_stats(qlist)
        return _json_resp(
            200,
            Dict(
                "ok" => true,
                "quality" => qlist,
                "negative_cells" => neg,
                "post_smoothing_active" => ps_active,
                "post_smoothing_stats" => ps_agg
            ),
            origin
        )
    elseif method == "POST" && path == "/api/volume/negative-cells"
        max_cells = Int(get(body, "max_cells", 200))
        neg = extract_negative_cells(st; max_cells = max_cells)
        return _json_resp(200, merge(Dict{String, Any}("ok" => true), neg), origin)
    elseif method == "POST" && path == "/api/volume/slice"
        zidx = Int(get(body, "zone_index", 1))
        ax = String(get(body, "axis", "x"))
        pos = Float64(get(body, "position", 0.0))
        mc = Int(get(body, "max_cells", 20_000))
        return _json_resp(
            200, extract_volume_slice(st, zidx, ax, pos; max_cells = mc), origin
        )
    elseif method == "POST" && path == "/api/stress-test"
        ns = Int(get(body, "n_samples", 12))
        mth = String(get(body, "method", "lhs"))
        sc = Float64(get(body, "scale", 1.0))
        rv = Bool(get(body, "run_volume", true))
        sd = Int(get(body, "seed", 42))
        res = run_stress_test!(st; n_samples = ns, method = mth, scale = sc,
            run_volume = rv, seed = sd)
        return _json_resp(200, Dict("ok" => true, "samples" => res), origin)
    end
    return _json_resp(
        404, Dict("ok" => false, "error" => "Unknown endpoint: $method $path"), origin
    )
end

function _aggregate_post_smoothing_stats(
        qlist::Vector{Dict{String, Any}}
)::Tuple{Bool, Union{Nothing, Dict{String, Any}}}
    ps_active = any(q -> get(q, "post_smoothing_active", false) === true, qlist)
    ps_items = [q["post_smoothing_stats"]
                for q in qlist
                if get(q, "post_smoothing_stats", nothing) !== nothing]
    ps_agg = if ps_active && !isempty(ps_items)
        Dict{String, Any}(
            "converged" => all(d -> Bool(d["converged"]), ps_items),
            "grel" => maximum(d -> Float64(d["grel"]), ps_items),
            "newton_iters" => sum(d -> Int(d["newton_iters"]), ps_items),
            "cg_iters" => sum(d -> Int(d["cg_iters"]), ps_items),
            "n_active_corners" => sum(d -> Int(d["n_active_corners"]), ps_items),
            "ic0_shift" => maximum(d -> Float64(d["ic0_shift"]), ps_items),
            "solve_time_s" => sum(d -> Float64(d["solve_time_s"]), ps_items),
            "adj_cg_iters" => sum(d -> Int(d["adj_cg_iters"]), ps_items),
            "adj_rel_res" => maximum(d -> Float64(d["adj_rel_res"]), ps_items)
        )
    else
        nothing
    end
    return ps_active, ps_agg
end

"""
    handle_http_request(st::GUIState, req::HTTP.Request; dist_dir = "") -> HTTP.Response

Dispatch a single REST API or static-asset HTTP request against `st`, enforcing localhost
origin restrictions.
"""
function handle_http_request(
        st::GUIState,
        req::HTTP.Request;
        dist_dir::AbstractString = ""
)::HTTP.Response
    origin = String(HTTP.header(req, "Origin", ""))
    if !_is_allowed_origin(origin)
        return _json_resp(
            403, Dict("ok" => false, "error" => "Forbidden cross-origin request."), origin
        )
    end
    method = uppercase(String(req.method))
    uri = HTTP.URI(req.target)
    path = uri.path
    query = Dict{String, String}(String(k) => String(v) for (k, v) in HTTP.queryparams(uri))
    method == "OPTIONS" && return HTTP.Response(204, _cors_headers(origin))
    if startswith(path, "/api/")
        try
            body = method == "POST" ? _parse_json_body(req) : Dict{String, Any}()
            return _route_api(st, method, path, body, origin; query = query)
        catch err
            return _json_resp(
                400, Dict("ok" => false, "error" => sprint(showerror, err)), origin
            )
        end
    end
    return _serve_static(dist_dir, path, origin)
end

function _handle_ws_deform(st::GUIState, ws)
    for msg in ws
        txt = msg isa AbstractString ? String(msg) : String(copy(msg))
        data = try
            JSON3.read(txt, Dict{String, Any})
        catch
            HTTP.WebSockets.send(
                ws, JSON3.write(Dict("ok" => false, "error" => "Invalid JSON payload."))
            )
            continue
        end
        mtype = String(get(data, "type", ""))
        seq = Int(get(data, "seq", 0))
        eval_c = Bool(get(data, "eval_constraints", true))
        run_prev = Bool(get(data, "run_preview", eval_c))
        frame = try
            lock(st.lock) do
                override_frame = nothing
                eval_ms = if mtype == "set_alpha"
                    vals = Float64[Float64(x) for x in data["alpha"]]
                    length(vals) == length(st.alpha) ||
                        throw(ArgumentError("alpha length mismatch"))
                    all(isfinite, vals) ||
                        throw(ArgumentError("`alpha` values must be finite."))
                    copyto!(st.alpha, vals)
                    eval_c ? eval_surface_and_constraints!(st; run_preview = run_prev) :
                    eval_surface_fast!(st; run_preview = run_prev)
                elseif mtype == "set_cp"
                    if eval_c || Bool(get(data, "commit", false))
                        push_deform_undo_snapshot!(st)
                    end
                    _apply_cp_delta_unlocked!(
                        st, Int(data["cp_index"]), data["delta"];
                        eval_constraints = eval_c,
                        block_index = Int(get(data, "block_index", 1)),
                        run_preview = run_prev,
                        world_space = lowercase(string(get(data, "space", "local"))) ==
                                      "world"
                    )
                elseif mtype == "set_cps"
                    if eval_c || Bool(get(data, "commit", false))
                        push_deform_undo_snapshot!(st)
                    end
                    _apply_cp_deltas_batch_unlocked!(
                        st, get(data, "updates", Any[]);
                        eval_constraints = eval_c,
                        block_index = Int(get(data, "block_index", 1)),
                        run_preview = run_prev,
                        world_space = lowercase(string(get(data, "space", "local"))) ==
                                      "world"
                    )
                elseif mtype == "eval_constraints"
                    eval_constraints_only!(st)
                elseif mtype == "eval_preview"
                    if st.volume_solved && !st.volume_stale
                        ms = st.constraints_stale ? eval_constraints_only!(st) : 0.0
                        _sync_surfaces_from_volume!(st)
                        ms
                    else
                        eval_surface_and_constraints!(st; run_preview = true)
                    end
                elseif mtype == "preview_scale"
                    sc = Float64(get(data, "scale", 1.0))
                    (isfinite(sc) && 0.0 <= sc <= 1.0) ||
                        throw(ArgumentError("`scale` must be finite and in [0, 1]."))
                    if sc == 1.0 && st.volume_solved && !st.volume_stale
                        _sync_surfaces_from_volume!(st)
                        0.0
                    else
                        a_saved = copy(st.alpha)
                        d3_saved = copy(st.cp_deltas)
                        d2_saved = copy(st.cp_deltas_2d)
                        verts_saved = [copy(sc_z.verts) for sc_z in st.surfaces]
                        cp_saved = deepcopy(st.cp_coords)
                        cp_blk_saved = deepcopy(st.cp_block_coords)
                        cs_saved = st.constraints_stale
                        vs_saved = st.volume_stale
                        vsol_saved = st.volume_solved
                        try
                            st.alpha .*= sc
                            st.cp_deltas .*= sc
                            st.cp_deltas_2d .*= sc
                            ms_s = eval_surface_fast!(
                                st; run_preview = run_prev, mark_volume_stale = false
                            )
                            zverts_s = [sc_z.verts for sc_z in st.surfaces]
                            override_frame = pack_mag1_frame(
                                seq, ms_s, copy(a_saved), deepcopy(st.cp_coords),
                                deepcopy(st.last_constraints), st.any_violated, zverts_s;
                                constraints_stale = cs_saved,
                                cp_block_coords = deepcopy(st.cp_block_coords),
                                volume_stale = vs_saved
                            )
                            ms_s
                        finally
                            copyto!(st.alpha, a_saved)
                            copyto!(st.cp_deltas, d3_saved)
                            copyto!(st.cp_deltas_2d, d2_saved)
                            st.cp_coords = cp_saved
                            st.cp_block_coords = cp_blk_saved
                            st.constraints_stale = cs_saved
                            st.volume_stale = vs_saved
                            st.volume_solved = vsol_saved
                            if vsol_saved && !vs_saved
                                _sync_surfaces_from_volume!(st)
                            else
                                for iz in eachindex(st.surfaces)
                                    copyto!(st.surfaces[iz].verts, verts_saved[iz])
                                end
                            end
                        end
                    end
                elseif mtype == "reset"
                    push_deform_undo_snapshot!(st)
                    fill!(st.alpha, 0.0)
                    fill!(st.cp_deltas, 0.0)
                    fill!(st.cp_deltas_2d, 0.0)
                    eval_surface_and_constraints!(st)
                else
                    throw(ArgumentError("Unsupported WebSocket message type: `$mtype`."))
                end
                if override_frame !== nothing
                    override_frame
                else
                    zverts = [sc.verts for sc in st.surfaces]
                    pack_mag1_frame(
                        seq, eval_ms, copy(st.alpha), deepcopy(st.cp_coords),
                        deepcopy(st.last_constraints), st.any_violated, zverts;
                        constraints_stale = st.constraints_stale,
                        cp_block_coords = deepcopy(st.cp_block_coords),
                        volume_stale = st.volume_stale
                    )
                end
            end
        catch err
            JSON3.write(
                Dict("ok" => false, "seq" => seq, "error" => sprint(showerror, err))
            )
        end
        HTTP.WebSockets.send(ws, frame)
    end
    return nothing
end

function start_server(
        st::GUIState;
        host::AbstractString = "127.0.0.1",
        port::Int = 8080,
        dist_dir::AbstractString = ""
)
    return HTTP.listen!(host, port; readtimeout = 0) do http::HTTP.Stream
        origin = String(HTTP.header(http.message, "Origin", ""))
        path = HTTP.URI(http.message.target).path
        if HTTP.WebSockets.isupgrade(http.message) && path == "/ws/deform"
            if !_is_allowed_origin(origin)
                HTTP.setstatus(http, 403)
                HTTP.setheader(http, "Vary" => "Origin")
                HTTP.startwrite(http)
                write(http, "Forbidden")
                return
            end
            HTTP.WebSockets.upgrade(http) do ws
                _handle_ws_deform(st, ws)
            end
        else
            req = http.message
            req.body = read(http)
            resp = handle_http_request(st, req; dist_dir = dist_dir)
            HTTP.setstatus(http, resp.status)
            for (k, v) in resp.headers
                HTTP.setheader(http, k => v)
            end
            HTTP.startwrite(http)
            write(http, resp.body)
        end
    end
end
