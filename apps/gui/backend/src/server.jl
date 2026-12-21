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
        origin::AbstractString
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
        return _json_resp(200, handle_mesh_import!(st, body), origin)
    elseif method == "POST" && path == "/api/mesh/transform"
        return _json_resp(200, handle_mesh_transform!(st, body), origin)
    elseif method == "POST" && path == "/api/mesh/patches"
        return _json_resp(200, handle_mesh_patches!(st, body), origin)
    elseif method == "POST" && path == "/api/config/sections"
        return _json_resp(200, handle_config_sections!(st, body), origin)
    elseif method == "POST" && path == "/api/config/load"
        load_case!(st, String(body["path"]))
        return _json_resp(200, state_dict(st), origin)
    elseif method == "POST" && path == "/api/config/save"
        dst = String(body["path"])
        rel = Bool(get(body, "relativize", true))
        has_wf = haskey(body, "workflow")
        transformed_files = String[]
        lock(st.lock) do
            st.config === nothing && throw(ArgumentError("No active config loaded."))
            if has_wf
                st.workflow = normalize_workflow(body["workflow"])
            end
            abs_dst = abspath(dst)
            save_cfg, written = _write_transformed_cgns_and_repoint(
                st, dirname(abs_dst)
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
        wf = lock(st.lock) do
            st.workflow = normalize_workflow(get(body, "workflow", nothing))
            st.workflow === nothing ? nothing : deepcopy(st.workflow)
        end
        return _json_resp(200, Dict("ok" => true, "workflow" => wf), origin)
    elseif method == "POST" && path == "/api/workflow/from-yaml"
        wf = lock(st.lock) do
            synthesized = synthesize_workflow_from_state(st)
            if Bool(get(body, "persist", true))
                st.workflow = deepcopy(synthesized)
            end
            synthesized
        end
        return _json_resp(200, Dict("ok" => true, "workflow" => wf), origin)
    elseif method == "POST" && path == "/api/workflow/compile"
        res = lock(st.lock) do
            compile_workflow_graph(st, body)
        end
        return _json_resp(200, res, origin)
    elseif method == "POST" && path == "/api/export"
        written = lock(st.lock) do
            st.session === nothing && throw(ArgumentError("No active session loaded."))
            out_dir = haskey(body, "output_dir") ? String(body["output_dir"]) :
                      st.config.output.directory
            _, tfiles = _write_transformed_cgns_and_repoint(st, out_dir)
            _deform_volume_with_cp_deltas!(st)
            exp_files = export_session(st.session; output_dir = out_dir)
            vcat(exp_files, tfiles)
        end
        return _json_resp(200, Dict("ok" => true, "files" => written), origin)
    elseif method == "POST" && path == "/api/ref-geom"
        return _json_resp(200, handle_ref_geom!(st, body), origin)
    elseif method == "POST" && path == "/api/ffd"
        return _json_resp(200, handle_ffd!(st, body), origin)
    elseif method == "POST" && path == "/api/dv"
        return _json_resp(200, handle_dv!(st, body), origin)
    elseif method == "POST" && path == "/api/surface-constraints"
        return _json_resp(200, handle_surface_constraints!(st, body), origin)
    elseif method == "POST" && path == "/api/constraints"
        return _json_resp(200, handle_constraints!(st, body), origin)
    elseif method == "POST" && path == "/api/volume/run"
        return _json_resp(
            200, Dict("ok" => true, "quality" => run_volume_quality!(st)), origin
        )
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
    path = HTTP.URI(req.target).path
    method == "OPTIONS" && return HTTP.Response(204, _cors_headers(origin))
    if startswith(path, "/api/")
        try
            body = method == "POST" ? _parse_json_body(req) : Dict{String, Any}()
            return _route_api(st, method, path, body, origin)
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
        frame = try
            lock(st.lock) do
                eval_ms = if mtype == "set_alpha"
                    vals = Float64[Float64(x) for x in data["alpha"]]
                    length(vals) == length(st.alpha) ||
                        throw(ArgumentError("alpha length mismatch"))
                    all(isfinite, vals) ||
                        throw(ArgumentError("`alpha` values must be finite."))
                    copyto!(st.alpha, vals)
                    eval_c ? eval_surface_and_constraints!(st) : eval_surface_fast!(st)
                elseif mtype == "set_cp"
                    _apply_cp_delta_unlocked!(
                        st, Int(data["cp_index"]), data["delta"];
                        eval_constraints = eval_c,
                        block_index = Int(get(data, "block_index", 1))
                    )
                elseif mtype == "eval_constraints"
                    eval_constraints_only!(st)
                elseif mtype == "reset"
                    fill!(st.alpha, 0.0)
                    fill!(st.cp_deltas, 0.0)
                    eval_surface_and_constraints!(st)
                else
                    throw(ArgumentError("Unsupported WebSocket message type: `$mtype`."))
                end
                zverts = [sc.verts for sc in st.surfaces]
                pack_mag1_frame(
                    seq, eval_ms, copy(st.alpha), deepcopy(st.cp_coords),
                    deepcopy(st.last_constraints), st.any_violated, zverts;
                    constraints_stale = st.constraints_stale,
                    cp_block_coords = deepcopy(st.cp_block_coords)
                )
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
