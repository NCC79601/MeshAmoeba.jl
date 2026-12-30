using Test
using HTTP
using JSON3
using MeshAmoeba
using MeshAmoebaGUI
using Sockets
using StaticArrays

function _write_synth_cube_case(tmp::AbstractString)
    # Build a synthetic unit cube CGNS using MeshAmoeba's own writer/HDF5? Wait: keep zero
    # HDF5 dep in MeshAmoebaGUI by copying SimpleEllipsoid CGNS or writing via repo fixture!
    src_cgns = normpath(
        joinpath(@__DIR__, "..", "..", "..", "..", "examples", "SimpleEllipsoid",
        "meshes", "SimpleEllipsoid_mesh.cgns")
    )
    dst_cgns = joinpath(tmp, "ellipsoid.cgns")
    cp(src_cgns, dst_cgns; force = true)
    # Small box obstacle STL in mm (placed well outside ellipsoid initially)
    coords = 1000.0 .* [0.20 0.25 0.25 0.20 0.20 0.25 0.25 0.20;
              0.0 0.0 0.05 0.05 0.0 0.0 0.05 0.05;
              0.0 0.0 0.0 0.0 0.05 0.05 0.05 0.05]
    tris = [1 1 5 5 1 1 2 2 3 3 4 4;
            4 3 6 7 2 6 3 7 4 8 1 5;
            3 2 7 8 6 5 7 6 8 7 5 8]
    write_stl(joinpath(tmp, "obs_mm.stl"), coords, tris; binary = true, solid_name = "obs")
    cfg_path = joinpath(tmp, "case.yml")
    write(
        cfg_path,
        """
        metadata:
          name: gui_smoke
          schema_version: 2
        mesh:
          name: SimpleEllipsoid_mesh
          cgns_zone: SimpleEllipsoid_mesh
          reader:
            type: cgns
            path: ellipsoid.cgns
            unit: m
          patches:
            ellipsoid:
              cgns_patch: ELLIPSOID_2D
              kind: wall
              motion: deform
            farfield:
              cgns_patch: FARFIELD_2D
              kind: boundary
              motion: fixed
        output:
          directory: out
          cgns_export: { enabled: true, mode: cgns_overwrite, filename: def.cgns }
          vtk_export: { enabled: false }
        ref_geom:
          - name: sym_y
            type: plane
            origin: [0.0, 0.0, 0.0]
            normal: [0.0, 1.0, 0.0]
        ffd:
          blocks:
            - name: box1
              type: box
              dim: 3
              min: [-0.15, -0.08, -0.08]
              max: [0.15, 0.08, 0.08]
              n_cp: [2, 2, 2]
              degrees: [1, 1, 1]
              bind: { patches: [ellipsoid] }
        design_variables:
          - name: shift_x
            type: local_shift
            target_indices: [2, 4, 6, 8]
            axis: [1.0, 0.0, 0.0]
            scale: 0.02
        surface_constraints:
          - name: cp_mirror
            type: mirrored_cp
            src_indices: [2]
            mirror_indices: [4]
            clamped_indices: [6]
            ref_plane: sym_y
        constraints:
          - name: wall_obs
            type: obstacle_containment
            mode: keep_out
            surface_patches: [ellipsoid]
            obstacle_file: obs_mm.stl
            obstacle_unit: mm
            normalize_ks: true
            ks_rho: 40.0
            min_clearance: 0.001
        """
    )
    return cfg_path
end

function _gui_test_progress(step::Int, total::Int, label::AbstractString)
    println("[gui_backend $(step)/$(total)] $(label)...")
    flush(stdout)
    return nothing
end

@testset "MeshAmoebaGUI Backend" begin
    @testset "MAG1 / MAG2 / MAG3 Binary Protocol Round-Trip" begin
        _gui_test_progress(1, 12, "MAG1 / MAG2 / MAG3 binary protocol round-trip")
        verts = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.25 -0.25 0.5]
        tris = reshape([1, 2, 3], 3, 1)
        frame1 = pack_mag1_frame(
            7, 1.25, [0.1], [[0.0, 0.0, 0.0]],
            [Dict{String, Any}("name" => "c1", "type" => "obstacle_containment",
                "values" => [-0.01, 0.0], "violated" => false,
                "topologically_valid" => true, "message" => "ok")],
            false, [verts]
        )
        magic1, hdr1, off1 = unpack_mag_frame(frame1)
        @test magic1 == 0x4D414731
        @test off1 % 4 == 0
        @test hdr1["seq"] == 7
        @test hdr1["zones"][1]["byte_offset"] == off1
        got_v = reinterpret(Float32, frame1[(off1 + 1):end])
        @test ltoh(got_v[1]) ≈ Float32(0.0)
        @test ltoh(got_v[4]) ≈ Float32(1.0)
        @test ltoh(got_v[9]) ≈ Float32(0.5)

        edges = reshape([1, 2, 2, 3, 3, 1], 2, 3)
        zc = (name = "z1", verts = verts, tris = tris, edges = edges,
            patches = [Dict{String, Any}("name" => "wall", "kind" => "wall",
                "motion" => "deform", "tri_start" => 0, "tri_count" => 1,
                "edge_start" => 0, "edge_count" => 3)])
        frame2 = pack_mag2_surface([zc])
        magic2, hdr2, off2 = unpack_mag_frame(frame2)
        @test magic2 == 0x4D414732
        @test off2 % 4 == 0
        v_off2 = hdr2["zones"][1]["verts_byte_offset"]
        t_off2 = hdr2["zones"][1]["tris_byte_offset"]
        e_off2 = hdr2["zones"][1]["edges_byte_offset"]
        @test v_off2 == off2
        @test t_off2 == off2 + 3 * 3 * 4
        @test e_off2 == t_off2 + 1 * 3 * 4
        @test hdr2["zones"][1]["n_edges"] == 3
        got_t2 = reinterpret(UInt32, frame2[(t_off2 + 1):e_off2])
        @test [Int(ltoh(got_t2[k])) for k in 1:3] == [0, 1, 2]
        got_e2 = reinterpret(UInt32, frame2[(e_off2 + 1):end])
        @test [Int(ltoh(got_e2[k])) for k in 1:6] == [0, 1, 1, 2, 2, 0]

        # True unsplit QUAD_4 / TRI_3 boundary edges (no triangulation diagonal on QUAD_4).
        q_coords = [0.0 1.0 1.0 0.0 2.0;
                    0.0 0.0 1.0 1.0 0.5;
                    0.0 0.0 0.0 0.0 0.0]
        p_quad = BoundaryPatch("quad_p", [UInt8(7)], [1, 2, 3, 4], [1, 5])
        p_tri = BoundaryPatch("tri_p", [UInt8(5)], [2, 5, 3], [1, 4])
        q_zone = UnstructuredZone(
            "qt", q_coords, UInt8[], Int[], [1],
            Dict("quad_p" => p_quad, "tri_p" => p_tri)
        )
        q_zc = MeshZoneConfig(
            "qt", "qt", CGNSReader(), "qt.cgns", 1.0,
            [
                PatchConfig("quad_p", :wall, :deform), PatchConfig("tri_p", :boundary, :fixed)],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        sc_qt = MeshAmoebaGUI._extract_all_zone_surface(q_zone, q_zc, Int[])
        pm_quad = only(filter(p -> p["name"] == "quad_p", sc_qt.patches))
        pm_tri = only(filter(p -> p["name"] == "tri_p", sc_qt.patches))
        @test pm_quad["tri_count"] == 2
        @test pm_quad["edge_count"] == 4
        @test pm_tri["tri_count"] == 1
        @test pm_tri["edge_count"] == 3
        @test size(sc_qt.edges) == (2, 7)
        q_frame = pack_mag2_surface([sc_qt])
        _, q_hdr, _ = unpack_mag_frame(q_frame)
        @test q_hdr["zones"][1]["n_edges"] == 7
        qe_off = q_hdr["zones"][1]["edges_byte_offset"]
        qe_raw = reinterpret(UInt32, q_frame[(qe_off + 1):end])
        # Verify quad patch edges contain NO diagonal connecting opposite corners (1,3) or (2,4).
        q_start0 = pm_quad["edge_start"]
        quad_edges = Set{Tuple{Int, Int}}()
        for e in (q_start0 + 1):(q_start0 + pm_quad["edge_count"])
            a = Int(ltoh(qe_raw[2 * e - 1])) + 1
            b = Int(ltoh(qe_raw[2 * e])) + 1
            push!(quad_edges, (min(a, b), max(a, b)))
        end
        @test !((1, 3) in quad_edges)
        @test !((2, 4) in quad_edges)
        @test length(quad_edges) == 4

        frame3 = pack_mag3_obstacle("obs", "keep_out", verts, tris)
        magic3, hdr3, off3 = unpack_mag_frame(frame3)
        @test magic3 == 0x4D414733
        @test off3 % 4 == 0
        @test hdr3["verts_byte_offset"] == off3
        @test hdr3["tris_byte_offset"] == off3 + 3 * 3 * 4
    end

    @testset "REST API, WebSocket /ws/deform, Slice, Stress & Security" begin
        _gui_test_progress(
            2, 12, "Core REST API, WebSocket /ws/deform, slice, stress & security"
        )
        mktempdir() do tmp
            dist_dir = joinpath(tmp, "dist")
            mkpath(dist_dir)
            write(joinpath(dist_dir, "index.html"), "<html>ok</html>")
            cfg_path = _write_synth_cube_case(tmp)
            st = GUIState()
            load_case!(st, cfg_path)

            # Live server on ephemeral port
            sock = listen(IPv4("127.0.0.1"), 0)
            _, port_u = getsockname(sock)
            close(sock)
            port = Int(port_u)
            server = MeshAmoebaGUI.start_server(st; host = "127.0.0.1", port = port,
                dist_dir = dist_dir)
            base = "http://127.0.0.1:$port"
            try
                r_health = HTTP.get("$base/api/health")
                @test r_health.status == 200
                @test JSON3.read(String(r_health.body))["ok"] == true

                r_state = HTTP.get("$base/api/state")
                sjson = JSON3.read(String(r_state.body))
                @test sjson["ok"] == true
                @test length(sjson["obstacles"]) == 1

                r_m2 = HTTP.get("$base/api/mesh/surface")
                m2, h2, _ = unpack_mag_frame(r_m2.body)
                @test m2 == 0x4D414732
                @test length(h2["zones"]) == 1

                r_m3 = HTTP.get("$base/api/mesh/obstacle/1")
                m3, h3, _ = unpack_mag_frame(r_m3.body)
                @test m3 == 0x4D414733
                @test h3["name"] == "wall_obs"

                # WebSocket binary deformation, CP drag projection & reset
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_alpha", "seq" => 1, "alpha" => [0.5]
                        )))
                    raw1 = HTTP.WebSockets.receive(ws)
                    mg1, hd1, _ = unpack_mag_frame(Vector{UInt8}(raw1))
                    @test mg1 == 0x4D414731
                    @test hd1["seq"] == 1
                    @test hd1["alpha"][1] ≈ 0.5

                    # Drag CP 2 while alpha != 0; verify ZERO double-counting & mirror
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_cp", "seq" => 2, "cp_index" => 2,
                            "delta" => [0.02, 0.01, 0.0]
                        )))
                    raw2 = HTTP.WebSockets.receive(ws)
                    _, hd2, _ = unpack_mag_frame(Vector{UInt8}(raw2))
                    cp2_x = hd2["cp_coords"][2][1]
                    cp2_y = hd2["cp_coords"][2][2]
                    cp4_y = hd2["cp_coords"][4][2]
                    @test abs((cp2_x - 0.15) - 0.02) < 1.0e-12
                    @test cp2_y > -0.08
                    @test abs((cp2_y - (-0.08)) + (cp4_y - 0.08)) < 1.0e-12

                    # Non-zero cp_deltas must drive volume quality even when alpha == 0
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_alpha", "seq" => 21, "alpha" => [0.0]
                        )))
                    HTTP.WebSockets.receive(ws)
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_cp", "seq" => 22, "cp_index" => 2,
                            "delta" => [0.015, 0.0, 0.0]
                        )))
                    HTTP.WebSockets.receive(ws)

                    r_vol_cp = HTTP.post("$base/api/volume/run", [], "{}")
                    @test JSON3.read(String(r_vol_cp.body))["ok"] == true
                    coords_cp = copy(st.session.mesh.zones[1].coords)
                    @test maximum(abs, coords_cp .- st.session.pipeline.zones[1].X_vol0) >
                          1.0e-4

                    # /api/export must return "files" and export the deformed mesh
                    out_dir = joinpath(tmp, "exported")
                    r_exp = HTTP.post(
                        "$base/api/export",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("output_dir" => out_dir))
                    )
                    ej = JSON3.read(String(r_exp.body))
                    @test ej["ok"] == true
                    @test haskey(ej, "files")
                    @test length(ej["files"]) >= 1
                    @test all(p -> isfile(p) && filesize(p) > 0, ej["files"])

                    HTTP.WebSockets.send(ws, JSON3.write(Dict("type" => "reset", "seq" =>
                        3)))
                    raw3 = HTTP.WebSockets.receive(ws)
                    _, hd3, _ = unpack_mag_frame(Vector{UInt8}(raw3))
                    @test hd3["alpha"][1] == 0.0
                end

                # Volume run, slice & stress test (verify mesh restoration + signed violation)
                r_vol = HTTP.post("$base/api/volume/run", [], "{}")
                qv = JSON3.read(String(r_vol.body))
                @test qv["ok"] == true
                @test qv["quality"][1]["n_inverted"] == 0

                r_sl = HTTP.post(
                    "$base/api/volume/slice",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "axis" => "x", "position" => 0.0))
                )
                sl = JSON3.read(String(r_sl.body))
                @test sl["ok"] == true
                @test sl["n_tris"] > 0
                @test haskey(sl, "edge_positions")
                @test !isempty(sl["edge_positions"])
                @test length(sl["edge_positions"]) % 6 == 0
                # Exact single-hexahedron slice emits 4 boundary edges (zero diagonal).
                hex_coords = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
                              0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
                              0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
                z_hex = UnstructuredZone(
                    "hex", hex_coords, [UInt8(17)], collect(1:8), [1, 9],
                    Dict{String, BoundaryPatch}()
                )
                st_hex = GUIState()
                st_hex.session = DeformationSession(
                    st.config, DeformableMesh([z_hex]), st.session.ref_registry,
                    nothing, st.session.design_vars, st.session.surface_constraints,
                    st.session.pipeline, st.session.constraints,
                    st.session.constraint_zone_ids, st.session.constraint_local_maps,
                    st.session.zone_s2v, st.session.n_dv, st.session.n_constraints,
                    nothing
                )
                sl_hex = extract_volume_slice(st_hex, 1, "z", 0.5)
                @test sl_hex["n_tris"] == 2
                @test length(sl_hex["edge_positions"]) == 24

                coords_before = copy(st.session.mesh.zones[1].coords)
                r_st = HTTP.post(
                    "$base/api/stress-test",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("n_samples" => 4, "method" => "lhs",
                        "scale" => 0.2, "run_volume" => true, "seed" => 7))
                )
                st_res = JSON3.read(String(r_st.body))
                @test st_res["ok"] == true
                @test length(st_res["samples"]) == 4
                @test st.session.mesh.zones[1].coords == coords_before
                @test all(s -> s["max_constraint_val"] <= 0.0 || !s["feasible"],
                    st_res["samples"])

                # Cross-origin 403 rejection on both HTTP and WebSocket
                r_evil_http = HTTP.get(
                    "$base/api/health",
                    ["Origin" => "https://evil.example"];
                    status_exception = false
                )
                @test r_evil_http.status == 403
                ws_evil_rejected = false
                try
                    HTTP.WebSockets.open(
                        "ws://127.0.0.1:$port/ws/deform";
                        headers = ["Origin" => "https://evil.example"]
                    ) do _
                    end
                catch
                    ws_evil_rejected = true
                end
                @test ws_evil_rejected

                # Save config round-trip
                saved_yml = joinpath(tmp, "saved_gui.yml")
                r_sv = HTTP.post(
                    "$base/api/config/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => saved_yml, "relativize" => true))
                )
                @test JSON3.read(String(r_sv.body))["ok"] == true
                @test isfile(saved_yml)
                @test load_config(saved_yml).metadata.name == "gui_smoke"

                # Static serving & path traversal rejection
                @test HTTP.get("$base/").status == 200
                r_trav = HTTP.get("$base/..%2fcase.yml"; status_exception = false)
                @test r_trav.status in (403, 404)
                r_miss = HTTP.get("$base/missing.js"; status_exception = false)
                @test r_miss.status == 404

                # Fast WS mode (eval_constraints: false -> constraints_stale: true -> clear)
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_alpha", "seq" => 10, "alpha" => [0.25],
                            "eval_constraints" => false
                        )))
                    _, h_fast,
                    _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test h_fast["constraints_stale"] == true
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict("type" => "eval_constraints", "seq" => 11)))
                    _, h_eval,
                    _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test h_eval["constraints_stale"] == false
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict("type" => "eval_preview", "seq" => 12)))
                    m_prev, h_prev,
                    _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test m_prev == 0x4D414731
                    @test h_prev["seq"] == 12
                    @test h_prev["constraints_stale"] == false
                end

                # Auto-incrementing unique names (point_1, point_2, dv_1)
                r_rg1 = HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "point",
                        "origin" => [0.0, 0.0, 0.0])))
                @test JSON3.read(String(r_rg1.body))["ref_geom"][end]["name"] == "point_1"
                r_rg2 = HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "point",
                        "origin" => [0.1, 0.0, 0.0])))
                @test JSON3.read(String(r_rg2.body))["ref_geom"][end]["name"] == "point_2"
                r_dv1 = HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "local_shift",
                        "target_indices" => [2, 4], "axis" => [1.0, 0.0, 0.0],
                        "scale" => 0.01)))
                @test JSON3.read(String(r_dv1.body))["design_variables"][end]["name"] ==
                      "dv_1"

                # _route_api must accept SubString{String} arguments
                ss_req = SubString("GET /api/health", 5, 15)
                r_sub = MeshAmoebaGUI._route_api(
                    st, SubString("GET", 1, 3), ss_req, Dict{String, Any}(),
                    SubString("http://127.0.0.1:5173", 1, 21)
                )
                @test r_sub.status == 200

                # Native picker command escaping helper (no live GUI dialog opened)
                _, mac_cmd = MeshAmoebaGUI._build_picker_cmd(
                    "open_file", "Pick \"Mesh\" \\ Test", [".cgns"], true; os_kind = :macos
                )
                @test mac_cmd.exec[1] == "osascript"
                @test occursin("\\\"Mesh\\\"", mac_cmd.exec[3])
                @test occursin("multiple selections allowed", mac_cmd.exec[3])
                @test !occursin("of type", mac_cmd.exec[3])
                @test occursin("(cgns)", mac_cmd.exec[3])
                _, lin_cmd = MeshAmoebaGUI._build_picker_cmd(
                    "save_file", "Save YAML", ["yml"], false;
                    os_kind = :linux, has_zenity = true, has_kdialog = false
                )
                @test lin_cmd.exec[1] == "zenity"
                @test MeshAmoebaGUI._build_picker_cmd(
                    "open_dir", "Dir", String[], false;
                    os_kind = :linux, has_zenity = false, has_kdialog = false
                ) === nothing
                _, win_cmd = MeshAmoebaGUI._build_picker_cmd(
                    "open_file", "It's a mesh", ["cgns"], false; os_kind = :windows
                )
                @test win_cmd.exec[1] == "powershell"
                @test occursin("It''s a mesh", win_cmd.exec[4])

                # Raw CGNS import (single & append: true multi-zone) + baseline transforms
                cgns_path = joinpath(tmp, "ellipsoid.cgns")
                r_imp1 = HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m", "append" =>
                        false)))
                j_imp1 = JSON3.read(String(r_imp1.body))
                @test j_imp1["ok"] == true
                @test length(j_imp1["zones"]) == 1
                @test all(p -> p["kind"] == "boundary" && p["motion"] == "fixed",
                    j_imp1["zones"][1]["patches"])
                _gui_test_progress(
                    3, 12, "Mesh import, transforms, patch roles & rename propagation"
                )

                r_imp2 = HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m", "append" =>
                        true)))
                j_imp2 = JSON3.read(String(r_imp2.body))
                @test length(j_imp2["zones"]) == 2

                orig_z2 = copy(st.session.mesh.zones[2].coords)
                r_tr = HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [2], "op" => "translate",
                        "vector" => [0.5, 0.0, 0.0])))
                j_tr = JSON3.read(String(r_tr.body))
                @test j_tr["zones"][2]["transformed"] == true
                @test maximum(abs, (st.session.mesh.zones[2].coords .- orig_z2) .-
                                   [0.5, 0.0, 0.0]) < 1.0e-12

                r_rot = HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [2], "op" => "rotate",
                        "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 1.0],
                        "angle_deg" => 90.0)))
                @test JSON3.read(String(r_rot.body))["ok"] == true

                r_sc = HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [2], "op" => "scale",
                        "origin" => [0.0, 0.0, 0.0], "factors" => [2.0, 1.0, 1.0])))
                @test JSON3.read(String(r_sc.body))["ok"] == true

                r_rst = HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [2], "op" => "reset")))
                j_rst = JSON3.read(String(r_rst.body))
                @test j_rst["zones"][2]["transformed"] == false
                @test st.session.mesh.zones[2].coords ≈ orig_z2 atol = 1.0e-14

                # Patch role, rename_alias propagation, and batch_alias_prefix
                HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m", "append" =>
                        false)))
                r_role = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ELLIPSOID_2D"], "kind" => "wall",
                        "motion" => "deform")))
                @test JSON3.read(String(r_role.body))["ok"] == true
                # Setting a non-planar patch to auto-inferred symmetry without an explicit plane fails loudly.
                r_sym_bad = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["FARFIELD_2D"], "kind" => "symmetry",
                        "motion" => "slide"));
                    status_exception = false)
                @test r_sym_bad.status == 400

                # Seed an explicit symmetry plane + symmetry kind together to verify rename/prefix propagation.
                z0_s = st.config.mesh.zones[1]
                ps_s = [p.name == "FARFIELD_2D" ?
                        PatchConfig(p.name, p.cgns_atoms, :symmetry, :slide, p.partner) : p
                        for p in z0_s.patches]
                sp_s = [SymmetryPlaneConfig(
                    "sym1", SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0), ["FARFIELD_2D"]
                )]
                z_list_s = copy(st.config.mesh.zones)
                z_list_s[1] = MeshZoneConfig(
                    z0_s.name, z0_s.cgns_zone, z0_s.reader, z0_s.mesh_file,
                    z0_s.unit_scale, ps_s, z0_s.periodicity, sp_s, z0_s.clearances
                )
                st.config = DeformationConfig(
                    st.config.metadata, MeshConfig(st.config.mesh.coordinate_system, z_list_s),
                    st.config.output, st.config.ref_geom, st.config.ffd,
                    st.config.design_variables, st.config.surface_constraints,
                    st.config.idwarp, st.config.constraints
                )
                st.session = build_session(st.config; method = :tree, threaded = false)
                HTTP.post("$base/api/constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "type" => "surface_area",
                        "surface_patches" => ["ELLIPSOID_2D"])))

                r_ren = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ELLIPSOID_2D"], "new_name" => "body")))
                j_ren = JSON3.read(String(r_ren.body))
                @test j_ren["constraints"][1]["surface_patches"][1] == "body"
                @test any(p -> p["name"] == "body" && p["cgns_patch"] == "ELLIPSOID_2D",
                    j_ren["zones"][1]["patches"])

                r_ren2 = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["FARFIELD_2D"], "new_name" => "ff_sym")))
                j_ren2 = JSON3.read(String(r_ren2.body))
                @test j_ren2["zones"][1]["symmetry_planes"][1]["patches"][1] == "ff_sym"

                r_bp = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "batch_alias_prefix",
                        "patch_names" => ["body", "ff_sym"], "prefix" => "bnd_")))
                j_bp = JSON3.read(String(r_bp.body))
                @test j_bp["constraints"][1]["surface_patches"][1] == "bnd_1"
                @test j_bp["zones"][1]["symmetry_planes"][1]["patches"][1] == "bnd_2"

                # Base YAML sections editor (all 6 sections)
                for (sec, d) in (
                    ("metadata", Dict("name" => "edited", "description" => "desc")),
                    ("coordinate_system",
                    Dict("type" => "cylindrical",
                        "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 1.0])),
                    ("periodicity", Dict("type" => "none")),
                    ("symmetry_planes",
                    [Dict("name" => "s0", "origin" => [0, 0, 0],
                        "normal" => [0, 0, 1], "patches" => String[])]),
                    ("idwarp",
                    Dict("rotation_extractor" => "rodrigues", "a_exp" => 3.5,
                        "b_exp" => 5.5, "alpha" => 0.3)),
                    ("output", Dict("vtk_export" => true, "vtk_volume" => true))
                )
                    r_sec = HTTP.post("$base/api/config/sections",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("section" => sec, "zone_index" => 1, "data" => d)))
                    @test JSON3.read(String(r_sec.body))["ok"] == true
                end
                # Setting rotational periodicity without periodic patches must be rejected
                r_per_bad = HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "periodicity", "zone_index" => 1,
                        "data" => Dict("type" => "rotational", "n_blades" => 12)));
                    status_exception = false)
                @test r_per_bad.status == 400
                sd_final = state_dict(st)
                @test sd_final["metadata"]["name"] == "edited"
                @test sd_final["coordinate_system"]["type"] == "cylindrical"
                @test sd_final["zones"][1]["periodicity"]["type"] == "none"
                @test sd_final["idwarp"]["rotation_extractor"] == "rodrigues"
                @test sd_final["output"]["vtk_export"] == true

                # Wave 3C regression: control chars & invalid extensions in fs_picker
                _, mac_ctrl = MeshAmoebaGUI._build_picker_cmd(
                    "open_file", "Bad\nTitle\r\0Here", [
                        ".cgns", "bad;ext", "yml\"x", "stl"],
                    false; os_kind = :macos
                )
                @test !occursin('\n', mac_ctrl.exec[3])
                @test !occursin('\r', mac_ctrl.exec[3])
                @test !occursin('\0', mac_ctrl.exec[3])
                @test !occursin("of type", mac_ctrl.exec[3])
                @test occursin("(cgns, stl)", mac_ctrl.exec[3])
                @test !occursin("bad;ext", mac_ctrl.exec[3])

                # Wave 3C regression: zero-norm normal/axis & OOB zone_index return 400
                r_bad_cs = HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 0.0])));
                    status_exception = false)
                @test r_bad_cs.status == 400
                r_bad_sp = HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "symmetry_planes", "zone_index" => 1,
                        "data" => [Dict("name" => "z0", "origin" => [0, 0, 0],
                            "normal" => [0, 0, 0], "patches" => String[])]));
                    status_exception = false)
                @test r_bad_sp.status == 400
                r_bad_zi = HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "periodicity", "zone_index" => 99,
                        "data" => Dict("type" => "none")));
                    status_exception = false)
                @test r_bad_zi.status == 400

                # Wave 3C regression: seed < 0 rejected & non-finite CP delta rejected
                @test_throws ArgumentError run_stress_test!(st; seed = -1)
                @test_throws ArgumentError apply_cp_delta!(st, 1, [NaN, 0.0, 0.0])

                # Wave 3C regression: transform preserved across patch role edit
                HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m",
                        "append" => false)))
                HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [1], "op" => "translate",
                        "vector" => [0.25, 0.0, 0.0])))
                x_after_tx = copy(st.session.pipeline.zones[1].X_vol0)
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ELLIPSOID_2D"], "kind" => "wall",
                        "motion" => "deform")))
                @test st.zone_transformed[1] == true
                @test st.session.pipeline.zones[1].X_vol0 ≈ x_after_tx atol = 1.0e-14

                # Wave 3C regression: batch_alias_prefix collision terminates cleanly
                r_col1 = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["FARFIELD_2D"], "new_name" => "p_1")))
                @test JSON3.read(String(r_col1.body))["ok"] == true
                r_col2 = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "batch_alias_prefix",
                        "patch_names" => ["ELLIPSOID_2D"], "prefix" => "p_")))
                j_col2 = JSON3.read(String(r_col2.body))
                @test j_col2["ok"] == true
                p_names_after = [p["name"] for p in j_col2["zones"][1]["patches"]]
                @test "p_1" in p_names_after && "p_1_2" in p_names_after

                # Wave 3C regression: rename_alias on zone 1 does not mutate zone 2 constraints
                cfg_sc = st.config
                c_z1 = GeometricConstraintConfig{Float64}(
                    "cz1", :surface_area, ["ELLIPSOID_2D"], :raw, 50.0, false, :min,
                    false, 0.0, false, 0.0, Float64[], Int[], Vector{Float64}[], "", ""
                )
                c_z2 = GeometricConstraintConfig{Float64}(
                    "cz2", :surface_area, ["ELLIPSOID_2D"], :raw, 50.0, false, :min,
                    false, 0.0, false, 0.0, Float64[], Int[], Vector{Float64}[], "", ""
                )
                z1_cfg = cfg_sc.mesh.zones[1]
                z2_cfg = MeshZoneConfig("z2", z1_cfg.cgns_zone, z1_cfg.reader,
                    z1_cfg.mesh_file, z1_cfg.unit_scale, copy(z1_cfg.patches),
                    z1_cfg.periodicity, SymmetryPlaneConfig[])
                cfg_mz_sc = DeformationConfig(
                    cfg_sc.metadata, MeshConfig(cfg_sc.mesh.coordinate_system, [
                        z1_cfg, z2_cfg]),
                    cfg_sc.output, cfg_sc.ref_geom, cfg_sc.ffd, cfg_sc.design_variables,
                    cfg_sc.surface_constraints, cfg_sc.idwarp, [c_z1, c_z2]
                )
                cfg_ren_sc = MeshAmoebaGUI._propagate_patch_renames(
                    cfg_mz_sc, 1, Dict("ELLIPSOID_2D" => "body_z1"), [1, 2]
                )
                @test cfg_ren_sc.constraints[1].surface_patches == ["body_z1"]
                @test cfg_ren_sc.constraints[2].surface_patches == ["ELLIPSOID_2D"]

                # Round 05: FFD tight :moving bounds, update_box, set_baseline_cp & delete
                _gui_test_progress(
                    4, 12, "FFD tight bounds, update_box, set_baseline_cp & multi-block nesting"
                )
                HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m",
                        "append" => false)))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ELLIPSOID_2D"], "kind" => "wall",
                        "motion" => "deform")))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["FARFIELD_2D"], "kind" => "boundary",
                        "motion" => "fixed")))

                r_ffd_def = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_default", "n_cp" => [2, 2, 2])))
                j_ffd_def = JSON3.read(String(r_ffd_def.body))
                @test j_ffd_def["has_moving_patches"] == true
                @test j_ffd_def["ffd"]["kind"] == "box"
                @test j_ffd_def["ffd"]["bmax"][1] < 0.25

                apply_cp_delta!(st, 2, [0.015, 0.0, 0.0])
                sc_el = st.surfaces[1]
                mov_moved = false
                fix_max = 0.0
                for pm in sc_el.patches
                    tri_rng = (pm["tri_start"] + 1):(pm["tri_start"] + pm["tri_count"])
                    for f in tri_rng, k in 1:3

                        vid = sc_el.tris[k, f]
                        disp = maximum(abs, sc_el.verts[:, vid] .- sc_el.verts0[:, vid])
                        if pm["motion"] == "deform"
                            disp > 1.0e-3 && (mov_moved = true)
                        elseif pm["motion"] == "fixed"
                            fix_max = max(fix_max, disp)
                        end
                    end
                end
                @test mov_moved
                @test fix_max == 0.0

                r_ub_bad = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "update_box",
                        "bmin" => [0.2, -0.1, -0.1], "bmax" => [0.1, 0.1, 0.1]));
                    status_exception = false)
                @test r_ub_bad.status == 400

                r_ub = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "update_box",
                        "bmin" => [-0.12, -0.07, -0.07], "bmax" => [0.12, 0.07, 0.07],
                        "n_cp" => [3, 2, 2])))
                j_ub = JSON3.read(String(r_ub.body))
                @test j_ub["ffd"]["n_cp"] == [3, 2, 2]
                @test j_ub["ffd"]["bmax"][1] ≈ 0.12

                p1_new = [-0.14, -0.07, -0.07]
                r_bcp = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "set_baseline_cp",
                        "cp_index" => 1, "position" => p1_new)))
                j_bcp = JSON3.read(String(r_bcp.body))
                @test j_bcp["ffd"]["kind"] == "control_points"
                @test j_bcp["ffd"]["cp_coords0"][1] ≈ p1_new
                apply_cp_delta!(st, 1, [0.01, 0.0, 0.0])
                @test maximum(abs, st.surfaces[1].verts .- st.surfaces[1].verts0) > 1.0e-4

                r_del = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                @test JSON3.read(String(r_del.body))["ffd"] === nothing

                # Phase 2B: multi-block nested 3D FFD, parent guard, meridional_2d & turbo
                r_root = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "root3d",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.2, -0.1, -0.1], "bmax" => [0.2, 0.1, 0.1],
                        "n_cp" => [2, 2, 2])))
                @test JSON3.read(String(r_root.body))["ok"] == true

                r_ch = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "child3d",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.1, -0.05, -0.05], "bmax" => [0.1, 0.05, 0.05],
                        "n_cp" => [2, 2, 2], "parent" => "root3d",
                        "nesting_mode" => "param_space")))
                j_ch = JSON3.read(String(r_ch.body))
                @test length(j_ch["ffd_blocks"]) == 2
                @test j_ch["ffd_blocks"][2]["parent"] == "root3d"
                @test j_ch["ffd_blocks"][2]["cp_offset"] == 8

                # Deleting parent block while child exists must fail with 400
                r_bad_del = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1));
                    status_exception = false)
                @test r_bad_del.status == 400

                # All 5 DV kinds + move/reorder
                for (nm, knd, extra) in (
                    ("d_bare", "bare_cp", Dict("components" => [1])),
                    ("d_shift", "local_shift", Dict("axis" => [1.0, 0.0, 0.0])),
                    ("d_twist", "section_twist",
                    Dict("origin" => [0.0, 0.0, 0.0],
                        "axis" => [1.0, 0.0, 0.0])),
                    ("d_scale", "section_scale",
                    Dict("origin" => [0.0, 0.0, 0.0],
                        "scale_mask" => [1.0, 1.0, 0.0])),
                    ("d_rot", "rigid_axis_rotation",
                    Dict("origin" => [0.0, 0.0, 0.0],
                        "axis" => [0.0, 0.0, 1.0]))
                )
                    payload = merge(
                        Dict("action" => "create", "name" => nm,
                            "kind" => knd, "target_indices" => [2, 4], "scale" => 0.01),
                        extra)
                    r_dvx = HTTP.post("$base/api/dv",
                        ["Content-Type" => "application/json"], JSON3.write(payload))
                    @test JSON3.read(String(r_dvx.body))["ok"] == true
                end
                r_mv = HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "move", "name" => "d_shift",
                        "direction" => "up")))
                @test JSON3.read(String(r_mv.body))["design_variables"][1]["name"] ==
                      "d_shift"
                r_ro = HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "reorder",
                        "order" => ["d_bare", "d_shift", "d_twist", "d_scale", "d_rot"])))
                @test JSON3.read(String(r_ro.body))["design_variables"][1]["name"] ==
                      "d_bare"

                # Surface constraint create/update/delete (mirrored_cp & plane_projection)
                r_sc1 = HTTP.post("$base/api/surface-constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "mirrored_cp",
                        "src_indices" => [2], "mirror_indices" => [4],
                        "clamped_indices" => [6], "origin" => [0.0, 0.0, 0.0],
                        "normal" => [0.0, 1.0, 0.0])))
                j_sc1 = JSON3.read(String(r_sc1.body))
                @test j_sc1["surface_constraints"][1]["name"] == "sc_1"
                r_sc2 = HTTP.post("$base/api/surface-constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "plane_projection",
                        "patches" => ["ELLIPSOID_2D"], "node_indices" => [1, 2],
                        "origin" => [0.0, 0.0, 0.0], "normal" => [0.0, 1.0, 0.0])))
                @test JSON3.read(String(r_sc2.body))["ok"] == true
                r_sc_del = HTTP.post("$base/api/surface-constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete", "name" => "sc_2")))
                @test length(JSON3.read(String(r_sc_del.body))["surface_constraints"]) == 1

                # Geometric constraint create/update/delete (with auto-name)
                r_gc1 = HTTP.post("$base/api/constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "type" => "surface_area",
                        "surface_patches" => ["ELLIPSOID_2D"])))
                j_gc1 = JSON3.read(String(r_gc1.body))
                @test j_gc1["constraints"][1]["name"] == "con_1"
                r_gc_up = HTTP.post("$base/api/constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "update", "name" => "con_1",
                        "type" => "surface_area", "surface_patches" => ["ELLIPSOID_2D"],
                        "relative" => true)))
                @test JSON3.read(String(r_gc_up.body))["constraints"][1]["relative"] == true

                # Zero-hand-written-YAML save -> load -> run_volume_quality! round-trip
                gui_yml = joinpath(tmp, "phase2b_gui.yml")
                r_sv2 = HTTP.post("$base/api/config/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => gui_yml, "relativize" => true)))
                @test JSON3.read(String(r_sv2.body))["ok"] == true
                @test load_config(gui_yml).ffd !== nothing
                r_q2 = HTTP.post("$base/api/volume/run", [], "{}")
                @test JSON3.read(String(r_q2.body))["ok"] == true

                # Delete child then parent, then test meridional_2d + set_baseline_cp + turbo
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 2)))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1)))
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                r_m2d = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "merid1",
                        "kind" => "meridional_2d", "dim" => 2,
                        "bmin" => [-0.2, 0.0], "bmax" => [0.2, 0.1], "n_cp" => [2, 2])))
                @test JSON3.read(String(r_m2d.body))["ffd_blocks"][1]["dim"] == 2
                r_b2d = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "set_baseline_cp", "block_index" => 1,
                        "cp_index" => 1, "position" => [-0.18, 0.01])))
                j_b2d = JSON3.read(String(r_b2d.body))
                @test j_b2d["ffd_blocks"][1]["kind"] == "control_points"
                @test j_b2d["ffd_blocks"][1]["cp_coords0"][1] ≈ [-0.18, 0.01]
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["FARFIELD_2D"], "kind" => "shroud",
                        "motion" => "slide")))
                r_tb = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_clearances",
                        "clearances" => [Dict("endwall" => "shroud",
                            "mode" => "prescribed", "clearance" => 0.001,
                            "patches" => ["ELLIPSOID_2D"])])))
                j_tb = JSON3.read(String(r_tb.body))
                @test length(j_tb["zones"][1]["clearances"]) == 1
                @test j_tb["zones"][1]["clearances"][1]["clearance"] ≈ 0.001
                @test haskey(j_tb, "resolved_boundaries")
                @test j_tb["resolved_boundaries"]["deforming"] == ["ELLIPSOID_2D"]
                r_rn_tb = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ELLIPSOID_2D"], "new_name" => "blade_ew")))
                @test JSON3.read(String(r_rn_tb.body))["zones"][1]["clearances"][1]["patches"] ==
                      ["blade_ew"]

                # Wave 5C regression: update_block resizing :control_points & bounds
                r_ub2d = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "update_block", "block_index" => 1,
                        "bmin" => [-0.25, 0.0], "bmax" => [0.25, 0.15],
                        "n_cp" => [3, 2], "degrees" => [2, 1],
                        "clamped_faces" => [[0, 0], [0, 0]])))
                j_ub2d = JSON3.read(String(r_ub2d.body))
                @test j_ub2d["ffd_blocks"][1]["kind"] == "meridional_2d"
                @test j_ub2d["ffd_blocks"][1]["n_cp"] == [3, 2]

                # Wave 5C regression: deleting last 2D block leaves zone clearances intact
                r_del2d = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1)))
                @test length(JSON3.read(String(r_del2d.body))["zones"][1]["clearances"]) ==
                      1

                # Wave 5C regression: MAG1 streams cp_block_coords & per-block cp bound
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "r3",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.2, -0.1, -0.1], "bmax" => [0.2, 0.1, 0.1],
                        "n_cp" => [2, 2, 2])))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "c3",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.1, -0.05, -0.05], "bmax" => [0.1, 0.05, 0.05],
                        "n_cp" => [2, 2, 2], "parent" => "r3",
                        "nesting_mode" => "param_space")))
                @test_throws ArgumentError apply_cp_delta!(
                    st, 9, [0.01, 0.0, 0.0]; block_index = 1
                )
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict("type" => "set_cp", "seq" => 99,
                            "block_index" => 2, "cp_index" => 1,
                            "delta" => [0.005, 0.0, 0.0])))
                    _, hm, _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test haskey(hm, "cp_block_coords")
                    @test length(hm["cp_block_coords"]) == 2
                    @test hm["cp_block_coords"][2][1][1] ≈ -0.095
                end

                # Wave 5C regression: DV reorder rejects duplicate/unknown names with 400
                HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "name" => "dv_a",
                        "kind" => "local_shift", "target_indices" => [2],
                        "axis" => [1.0, 0.0, 0.0], "scale" => 0.01)))
                HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "name" => "dv_b",
                        "kind" => "local_shift", "target_indices" => [4],
                        "axis" => [1.0, 0.0, 0.0], "scale" => 0.01)))
                r_bad_ro = HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "reorder",
                        "order" => ["dv_a", "dv_a"])); status_exception = false)
                @test r_bad_ro.status == 400

                # Wave 5C regression: ref_geom rename propagates & delete guards constraint refs
                HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "name" => "ax_ref",
                        "kind" => "axis", "origin" => [0.0, 0.0, 0.0],
                        "vector" => [1.0, 0.0, 0.0])))
                HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "name" => "dv_ax",
                        "kind" => "local_shift", "target_indices" => [2],
                        "ref_axis" => "ax_ref", "scale" => 0.01)))
                r_rg_ren = HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "rename", "name" => "ax_ref",
                        "new_name" => "ax_renamed")))
                j_rg_ren = JSON3.read(String(r_rg_ren.body))
                @test any(d -> d["name"] == "dv_ax" && d["ref_axis"] == "ax_renamed",
                    j_rg_ren["design_variables"])
                r_rg_del = HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete", "name" => "ax_renamed"));
                    status_exception = false)
                @test r_rg_del.status == 400

                # Phase 3A: workflow synthesis, persistence, YAML round-trip, & DAG compile
                _gui_test_progress(
                    5, 12, "Workflow DAG synthesis, persistence, YAML round-trip & compile"
                )
                r_wf_syn = HTTP.post("$base/api/workflow/from-yaml", [], "{}")
                @test r_wf_syn.status == 200
                j_wf_syn = JSON3.read(String(r_wf_syn.body))
                @test j_wf_syn["ok"] == true
                wf_nodes = j_wf_syn["workflow"]["nodes"]
                wf_edges = j_wf_syn["workflow"]["edges"]
                @test any(n -> n["type"] == "import_mesh", wf_nodes)
                @test any(n -> n["type"] == "deform_mesh", wf_nodes)
                @test !isempty(wf_edges)
                # Verify directional canonical handle IDs match frontend nodeCatalog.ts
                @test all(e -> endswith(e["sourceHandle"], "-out"), wf_edges)
                @test all(e -> endswith(e["targetHandle"], "-in"), wf_edges)
                # Verify from-yaml persisted st.workflow so GET /api/state is non-null
                j_st_after_syn = JSON3.read(String(HTTP.get("$base/api/state").body))
                @test j_st_after_syn["workflow"] !== nothing
                @test length(j_st_after_syn["workflow"]["edges"]) == length(wf_edges)

                # Save custom node position and ensure from-yaml preserves it
                wf_custom = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "smoothstep",
                    "nodes" => [Dict{String, Any}(
                         "id" => n["id"],
                         "type" => n["type"],
                         "position" =>
                             n["id"] == "import_mesh_1" ?
                             Dict("x" => 123.5, "y" => 456.0) :
                             Dict("x" => n["position"]["x"],
                                 "y" => n["position"]["y"]),
                         "data" => Dict{String, Any}(
                             "label" => n["data"]["label"],
                             "nodeType" => n["data"]["nodeType"],
                             "phase" => n["data"]["phase"]
                         )
                     ) for n in wf_nodes],
                    "edges" => [Dict{String, Any}(
                         "id" => e["id"],
                         "source" => e["source"],
                         "sourceHandle" => e["sourceHandle"],
                         "target" => e["target"],
                         "targetHandle" => e["targetHandle"],
                         "data" =>
                             Dict{String, Any}("portKind" => e["data"]["portKind"])
                     ) for e in wf_edges]
                )
                r_wf_st = HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_custom)))
                @test JSON3.read(String(r_wf_st.body))["workflow"]["edge_style"] ==
                      "smoothstep"
                r_wf_syn2 = HTTP.post("$base/api/workflow/from-yaml", [], "{}")
                j_wf_syn2 = JSON3.read(String(r_wf_syn2.body))
                @test j_wf_syn2["workflow"]["edge_style"] == "smoothstep"
                imp_node = only(filter(
                    n -> n["id"] == "import_mesh_1", j_wf_syn2["workflow"]["nodes"]
                ))
                @test imp_node["position"]["x"] ≈ 123.5
                @test imp_node["position"]["y"] ≈ 456.0

                # Config save with embedded workflow: round-trips headless load_config & load_case!
                wf_yml = joinpath(tmp, "phase3a_workflow.yml")
                r_wf_sv = HTTP.post("$base/api/config/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "path" => wf_yml, "relativize" => true, "workflow" => wf_custom
                    )))
                @test r_wf_sv.status == 200
                @test load_config(wf_yml).mesh.zones[1].name != ""
                st_rt = GUIState()
                load_case!(st_rt, wf_yml)
                @test st_rt.workflow !== nothing
                @test st_rt.workflow["edge_style"] == "smoothstep"
                rt_imp = only(filter(
                    n -> n["id"] == "import_mesh_1", st_rt.workflow["nodes"]
                ))
                @test rt_imp["position"]["x"] ≈ 123.5
                @test state_dict(st_rt)["workflow"]["edge_style"] == "smoothstep"

                # Multi-section fixture (case.yml) chains surface_projection & define_reference cleanly
                st_multi = GUIState()
                load_case!(st_multi, cfg_path)
                wf_multi = synthesize_workflow_from_state(st_multi)
                m_edges = wf_multi["edges"]
                @test any(
                    e -> e["target"] == "define_reference_1" &&
                         e["targetHandle"] == "mesh-in", m_edges)
                @test any(
                    n -> n["id"] == "coordinate_system_1" &&
                         n["type"] == "coordinate_system",
                    wf_multi["nodes"])
                if any(n -> n["id"] == "define_3d_ffd_1", wf_multi["nodes"])
                    @test any(
                        e -> e["target"] == "define_3d_ffd_1" &&
                             e["targetHandle"] == "mesh-in", m_edges)
                end
                @test !any(
                    e -> e["target"] in ("define_2d_ffd_1", "define_3d_ffd_1") &&
                         e["targetHandle"] == "ref-in",
                    m_edges)
                @test any(
                    e -> e["source"] == "surface_projection_1" &&
                         e["sourceHandle"] == "ffd-out", m_edges)
                @test all(
                    e -> endswith(e["sourceHandle"], "-out") &&
                         endswith(e["targetHandle"], "-in"),
                    m_edges)
                @test compile_workflow_graph(
                    st_multi, Dict("workflow" => wf_multi, "persist" => false)
                )["valid"] == true

                # Simple minimal mesh-only YAML synthesizes 5 nodes (incl. coordinate_system & boundary_conditions) and 4 directional edges
                min_yml = normpath(
                    joinpath(@__DIR__, "..", "..", "..", "..",
                    "examples", "SimpleEllipsoid", "config.yml")
                )
                if isfile(min_yml)
                    st_min = GUIState()
                    load_case!(st_min, min_yml)
                    wf_min = synthesize_workflow_from_state(st_min)
                    @test length(wf_min["nodes"]) == 5
                    @test length(wf_min["edges"]) == 4
                    @test any(n -> n["type"] == "coordinate_system", wf_min["nodes"])
                    @test any(n -> n["type"] == "boundary_conditions", wf_min["nodes"])
                    @test all(
                        e -> e["sourceHandle"] == "mesh-out" &&
                             e["targetHandle"] == "mesh-in",
                        wf_min["edges"])
                end

                # Round 36 regressions: bc_schema single source of truth, schema_version=2 save,
                # and define_3d_ffd strict mesh-in requirement.
                load_case!(st, cfg_path)
                sd_cart = state_dict(st_multi)
                @test haskey(sd_cart, "bc_schema")
                @test sd_cart["bc_schema"]["coordinate_system"] == "cartesian"
                @test sd_cart["bc_schema"]["default_motion"]["wall"] == "fixed"
                @test !("slide" in sd_cart["bc_schema"]["allowed_motions"]["boundary"])
                r_bad_cart = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ellipsoid"],
                        "kind" => "boundary", "motion" => "slide"));
                    status_exception = false)
                @test r_bad_cart.status == 400
                @test occursin("cylindrical", lowercase(String(r_bad_cart.body)))

                # define_3d_ffd with only ffd-in (no mesh-in) must stay unconnected with empty surface
                wf_no_mesh_3d = MeshAmoebaGUI.normalize_workflow(Dict{String, Any}(
                    "version" => 1, "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "f2", "type" => "define_2d_ffd",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "2D", "nodeType" => "define_2d_ffd",
                                    "phase" => "3B")),
                        Dict("id" => "f3", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 200, "y" => 0),
                            "data" =>
                                Dict("label" => "3D", "nodeType" => "define_3d_ffd",
                                    "phase" => "3B"))
                    ],
                    "edges" => [
                        Dict(
                        "id" => "ef", "source" => "f2", "sourceHandle" => "ffd-out",
                        "target" => "f3", "targetHandle" => "ffd-in",
                        "data" => Dict("portKind" => "ffd"))
                    ]
                ))
                st_nm3 = GUIState()
                st_nm3.workflow = wf_no_mesh_3d
                MeshAmoebaGUI.sync_node_records!(st_nm3)
                nd_f3 = MeshAmoebaGUI.node_state_dict(st_nm3, "f3")
                @test nd_f3["node_status"] == "unconnected"
                @test isempty(nd_f3["zones"])
                @test MeshAmoebaGUI.CURRENT_WORKFLOW_SCHEMA_VERSION == 1
                @test_throws ArgumentError MeshAmoebaGUI.normalize_workflow(
                    Dict("version" => 99, "nodes" => Any[], "edges" => Any[])
                )
                # Shared CGNS file cgns_zone filter rejects missing zone cleanly
                st_cgf = GUIState()
                st_cgf.workflow = MeshAmoebaGUI.normalize_workflow(Dict{String, Any}(
                    "version" => MeshAmoebaGUI.CURRENT_WORKFLOW_SCHEMA_VERSION,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im_f", "type" => "import_mesh",
                        "position" => Dict("x" => 0, "y" => 0),
                        "data" => Dict("label" => "Im", "nodeType" => "import_mesh",
                            "phase" => "3A",
                            "spec" => Dict(
                                "path" => st_multi.config.mesh.zones[1].mesh_file,
                                "unit" => "m",
                                "cgns_zone" => "__NO_SUCH_ZONE__"
                            )))
                    ],
                    "edges" => Any[]
                ))
                MeshAmoebaGUI.sync_node_records!(st_cgf)
                MeshAmoebaGUI._evaluate_node!(st_cgf, "im_f")
                @test st_cgf.node_records["im_f"].status == "error"
                @test occursin("not found", lowercase(st_cgf.node_records["im_f"].status_message))

                # Saving a GUI-built config emits schema_version: 2 and reloads cleanly;
                # import_mesh stage node also defaults to schema_version: 2.
                mktempdir() do sv_dir
                    sv_path = joinpath(sv_dir, "saved_v2.yml")
                    if isfile(min_yml)
                        load_case!(st, min_yml)
                        st.workflow = synthesize_workflow_from_state(st)
                        MeshAmoebaGUI._seed_node_specs_from_config!(st)
                        MeshAmoebaGUI._evaluate_node!(st, "import_mesh_1")
                        @test st.node_records["import_mesh_1"].stage_config.metadata.schema_version ==
                              2
                        r_sv = HTTP.post("$base/api/config/save",
                            ["Content-Type" => "application/json"],
                            JSON3.write(Dict("path" => sv_path)))
                        @test r_sv.status == 200
                        raw_sv = MeshAmoeba.YAML.load_file(sv_path)
                        @test raw_sv["metadata"]["schema_version"] == 2
                        cfg_sv = load_config(sv_path)
                        @test cfg_sv.metadata.schema_version == 2
                        load_case!(st, cfg_path)
                    end
                end

                # Multi-zone cylindrical config without workflow: preserves all zones & cylindrical CS
                ex_axial_yml = normpath(
                    joinpath(@__DIR__, "..", "..", "..", "..",
                    "examples", "AxialCompressor", "config.yml")
                )
                if isfile(ex_axial_yml)
                    cfg_ax = load_config(ex_axial_yml)
                    st_ax = GUIState()
                    st_ax.config = cfg_ax
                    wf_ax = synthesize_workflow_from_state(st_ax)
                    ax_nodes = wf_ax["nodes"]
                    ax_edges = wf_ax["edges"]
                    n_imp = count(n -> n["type"] == "import_mesh", ax_nodes)
                    n_pm = count(n -> n["type"] == "patch_rename", ax_nodes)
                    @test n_imp == length(cfg_ax.mesh.zones)
                    @test n_pm == length(cfg_ax.mesh.zones)
                    @test any(
                        n -> n["type"] == "coordinate_system" &&
                             n["data"]["statusMessage"] == "cylindrical",
                        ax_nodes)
                    @test any(n -> n["type"] == "mesh_assembly", ax_nodes)
                    if any(n -> n["id"] == "define_3d_ffd_1", ax_nodes)
                        @test any(
                            e -> e["target"] == "define_3d_ffd_1" &&
                                 e["targetHandle"] == "mesh-in",
                            ax_edges)
                    end
                end

                # Reject cycle using canonical directional handles
                wf_cycle = Dict{String, Any}(
                    "version" => 1, "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "n1", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "In", "nodeType" => "import_mesh",
                                    "phase" => "3A")),
                        Dict("id" => "n2", "type" => "patch_rename",
                            "position" => Dict("x" => 200, "y" => 0),
                            "data" =>
                                Dict("label" => "PR", "nodeType" => "patch_rename",
                                    "phase" => "3A"))
                    ],
                    "edges" => [
                        Dict("id" => "e1", "source" => "n1",
                            "sourceHandle" => "mesh-out",
                            "target" => "n2", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e2", "source" => "n2",
                            "sourceHandle" => "mesh-out",
                            "target" => "n1", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                j_cmp_cyc = JSON3.read(String(HTTP.post("$base/api/workflow/compile",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_cycle, "persist" => false))).body))
                @test j_cmp_cyc["valid"] == false
                @test any(e -> occursin("cycle", lowercase(e)), j_cmp_cyc["errors"])

                # Reject incompatible canonical directional port kinds (ref-out -> dv-in, dv-out -> con-in)
                for (sh, th, pk) in (
                    ("mesh-out", "ffd-in", "mesh"),
                    ("ref-out", "dv-in", "ref_geom"),
                    ("dv-out", "con-in", "design_vars")
                )
                    wf_bad_port = Dict{String, Any}(
                        "version" => 1, "edge_style" => "bezier",
                        "nodes" => wf_cycle["nodes"],
                        "edges" => [
                            Dict("id" => "ep", "source" => "n1", "sourceHandle" => sh,
                            "target" => "n2", "targetHandle" => th,
                            "data" => Dict("portKind" => pk))
                        ]
                    )
                    j_cmp_p = JSON3.read(String(HTTP.post("$base/api/workflow/compile",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("workflow" => wf_bad_port, "persist" => false))).body))
                    @test j_cmp_p["valid"] == false
                    @test any(e -> occursin("port", lowercase(e)), j_cmp_p["errors"])
                end

                # Reject duplicate identical edges
                wf_dup = Dict{String, Any}(
                    "version" => 1, "edge_style" => "bezier",
                    "nodes" => wf_cycle["nodes"],
                    "edges" => [
                        Dict("id" => "ed1", "source" => "n1",
                            "sourceHandle" => "mesh-out",
                            "target" => "n2", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ed2", "source" => "n1",
                            "sourceHandle" => "mesh-out",
                            "target" => "n2", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                j_cmp_dup = JSON3.read(String(HTTP.post("$base/api/workflow/compile",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_dup, "persist" => false))).body))
                @test j_cmp_dup["valid"] == false
                @test any(e -> occursin("duplicate", lowercase(e)), j_cmp_dup["errors"])

                # Reject coordinate_transform downstream of / between nested FFD nodes
                wf_bad_xf = Dict{String, Any}(
                    "version" => 1, "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "In", "nodeType" => "import_mesh",
                                    "phase" => "3A")),
                        Dict("id" => "f2", "type" => "define_2d_ffd",
                            "position" => Dict("x" => 200, "y" => 0),
                            "data" =>
                                Dict("label" => "2D", "nodeType" => "define_2d_ffd",
                                    "phase" => "3B")),
                        Dict("id" => "xf", "type" => "coordinate_transform",
                            "position" => Dict("x" => 400, "y" => 0),
                            "data" => Dict("label" => "XF",
                                "nodeType" => "coordinate_transform", "phase" => "3A")),
                        Dict("id" => "f3", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 600, "y" => 0),
                            "data" =>
                                Dict("label" => "3D", "nodeType" => "define_3d_ffd",
                                    "phase" => "3B"))
                    ],
                    "edges" => [
                        Dict("id" => "ex1", "source" => "im",
                            "sourceHandle" => "mesh-out",
                            "target" => "f2", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ex2", "source" => "f2",
                            "sourceHandle" => "mesh-out",
                            "target" => "xf", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ex3", "source" => "xf",
                            "sourceHandle" => "mesh-out",
                            "target" => "f3", "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                j_cmp_xf = JSON3.read(String(HTTP.post("$base/api/workflow/compile",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_bad_xf, "persist" => false))).body))
                @test j_cmp_xf["valid"] == false
                @test any(
                    e -> occursin("coordinate_transform", e), j_cmp_xf["errors"]
                )

                # Wave 1: Undo/Redo, patch groups, boundary curves, periodic infer, flowpath
                _gui_test_progress(
                    6, 12, "Undo/Redo, B-spline curves, periodicity inference & flowpath"
                )
                # 1. Undo/Redo round-trip across patch rename & FFD create
                st_ur = GUIState()
                load_case!(st_ur, cfg_path)
                @test state_dict(st_ur)["can_undo"] == false
                @test state_dict(st_ur)["can_redo"] == false
                r_wf_pg = HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => merge(
                        wf_custom,
                        Dict("patch_groups" => [Dict(
                            "name" => "body_grp",
                            "zone_index" => 1,
                            "patches" => ["ELLIPSOID_2D"]
                        )])
                    ))))
                @test JSON3.read(String(r_wf_pg.body))["workflow"]["patch_groups"][1]["name"] ==
                      "body_grp"
                # Load clean copy on live server st to test rename propagation & undo/redo
                load_case!(st, cfg_path)
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => Dict(
                        "version" => 1, "edge_style" => "bezier",
                        "nodes" => wf_custom["nodes"], "edges" => wf_custom["edges"],
                        "patch_groups" => [Dict(
                            "name" => "grp_wall",
                            "zone_index" => 1,
                            "patches" => ["ellipsoid"]
                        )]
                    ))))
                r_rn_pg = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ellipsoid"], "new_name" => "body_main")))
                j_rn_pg = JSON3.read(String(r_rn_pg.body))
                @test j_rn_pg["can_undo"] == true
                @test j_rn_pg["can_redo"] == false
                @test j_rn_pg["workflow"]["patch_groups"][1]["patches"] == ["body_main"]

                # Save & reload preserves patch_groups
                pg_yml = joinpath(tmp, "wave1_patch_groups.yml")
                HTTP.post("$base/api/config/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => pg_yml, "relativize" => true)))
                st_pg_rt = GUIState()
                load_case!(st_pg_rt, pg_yml)
                @test st_pg_rt.workflow["patch_groups"][1]["patches"] == ["body_main"]

                # Undo restores original patch name AND original patch_groups
                j_undo1 = JSON3.read(String(HTTP.post("$base/api/history/undo", [], "{}").body))
                @test j_undo1["can_redo"] == true
                @test any(p -> p["name"] == "ellipsoid", j_undo1["zones"][1]["patches"])
                @test j_undo1["workflow"]["patch_groups"][1]["patches"] == ["ellipsoid"]

                # Redo re-applies rename AND patch_groups
                j_redo1 = JSON3.read(String(HTTP.post("$base/api/history/redo", [], "{}").body))
                @test any(p -> p["name"] == "body_main", j_redo1["zones"][1]["patches"])
                @test j_redo1["workflow"]["patch_groups"][1]["patches"] == ["body_main"]

                # FFD block create undo/redo
                n_blk_before = length(j_redo1["ffd_blocks"])
                j_add_blk = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "extra_blk",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.1, -0.1, -0.1], "bmax" => [0.1, 0.1, 0.1],
                        "n_cp" => [3, 2, 2], "degrees" => [2, 1, 1]))).body))
                @test length(j_add_blk["ffd_blocks"]) == n_blk_before + 1
                j_undo_blk = JSON3.read(String(HTTP.post("$base/api/history/undo", [], "{}").body))
                @test length(j_undo_blk["ffd_blocks"]) == n_blk_before

                # 2. B-spline boundary_curves (12 curves for 3D, 4 curves for 2D, curved on bend)
                b3 = FFDBlockConfig(
                    "b3_curve", :box, 3, [-1.0, -1.0, -1.0], [1.0, 1.0, 1.0],
                    [3, 2, 2], [2, 1, 1], [(0, 0), (0, 0), (0, 0)], nothing,
                    FFDBlockBind(:container, String[])
                )
                cp3 = copy(MeshAmoebaGUI._block_base_cp_flat(b3))
                curves3_flat = sample_ffd_boundary_curves(b3, cp3)
                @test length(curves3_flat) == 12
                @test length(curves3_flat[1]) == 25
                # Move middle CP in u (i=2, j=1, k=1 -> linear idx 2) upward in y
                cp3[2, 2] += 1.0
                curves3_bent = sample_ffd_boundary_curves(b3, cp3)
                # At u = 0.5 (sample index 13 of 25), quadratic B-spline with middle CP +1.0 bends to +0.5
                @test curves3_bent[1][13][2] ≈ curves3_flat[1][13][2] + 0.5 atol = 1.0e-12
                # Verify curve stays smooth (strictly below the +1.0 linear control-polygon peak)
                @test curves3_bent[1][13][2] < curves3_flat[1][13][2] + 0.9

                b2 = FFDBlockConfig(
                    "b2_curve", :meridional_2d, 2, [0.0, 0.0], [2.0, 1.0],
                    [3, 2], [2, 1], [(0, 0), (0, 0)], nothing,
                    FFDBlockBind(:zones, ["Z1"])
                )
                cp2 = copy(MeshAmoebaGUI._block_base_cp_flat(b2))
                curves2_flat = sample_ffd_boundary_curves(b2, cp2)
                @test length(curves2_flat) == 4
                @test length(curves2_flat[1]) == 64
                cp2[2, 2] += 0.8
                curves2_bent = sample_ffd_boundary_curves(b2, cp2)
                # Even sample count (64): peak at u=0.5 lies midway between samples 32 and 33.
                mid_y = 0.5 * (curves2_bent[1][32][2] + curves2_bent[1][33][2])
                mid_y0 = 0.5 * (curves2_flat[1][32][2] + curves2_flat[1][33][2])
                @test mid_y ≈ mid_y0 + 0.4 atol = 1.0e-3

                # Check state_dict ffd_blocks emits boundary_curves
                @test haskey(j_add_blk["ffd_blocks"][end], "boundary_curves")
                @test length(j_add_blk["ffd_blocks"][end]["boundary_curves"]) == 12

                # 3. Periodic inference (rotational n_blades & translational pitch_vector)
                st_per = GUIState()
                # Rotational pair: 12 blades (30 deg apart around Z axis at r = 1.0)
                θ_rot = deg2rad(30.0)
                v_rot = [1.0 1.0 1.0 cos(θ_rot) cos(θ_rot) cos(θ_rot);
                         0.0 0.0 0.0 sin(θ_rot) sin(θ_rot) sin(θ_rot);
                         0.0 0.1 0.0 0.0 0.1 0.0]
                v_rot[1, 3] = 1.05
                v_rot[1, 6] = 1.05 * cos(θ_rot)
                v_rot[2, 6] = 1.05 * sin(θ_rot)
                z_rot = UnstructuredZone(
                    "rot", v_rot, UInt8[], Int[], [1],
                    Dict(
                        "per_a" => BoundaryPatch("per_a", [UInt8(5)], [1, 2, 3], [1, 4]),
                        "per_b" => BoundaryPatch("per_b", [UInt8(5)], [4, 5, 6], [1, 4])
                    )
                )
                zc_rot = MeshZoneConfig(
                    "rot", "rot", CGNSReader(), "rot.cgns", 1.0,
                    [PatchConfig("per_a", :boundary, :fixed),
                        PatchConfig("per_b", :boundary, :fixed)],
                    NoPeriodicity(), SymmetryPlaneConfig[]
                )
                st_per.config = DeformationConfig(
                    st.config.metadata, MeshConfig(CartesianCoordSystem(), [zc_rot]),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_per.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_rot, zc_rot, Int[]
                )]
                r_rot = infer_periodicity(st_per,
                    Dict(
                        "zone_index" => 1, "patch_a" => "per_a", "patch_b" => "per_b",
                        "mode" => "auto"
                    ))
                @test r_rot["recommended_type"] == "rotational"
                @test r_rot["n_blades"] == 12
                @test r_rot["delta_theta_deg"] ≈ 30.0 atol = 1.0e-6

                # Translational pair: shifted by [0.2, 0.0, 0.0]
                v_tr = [0.0 0.0 0.05 0.2 0.2 0.25;
                        0.0 0.1 0.0 0.0 0.1 0.0;
                        0.0 0.0 0.1 0.0 0.0 0.1]
                z_tr = UnstructuredZone(
                    "tr", v_tr, UInt8[], Int[], [1],
                    Dict(
                        "tr_a" => BoundaryPatch("tr_a", [UInt8(5)], [1, 2, 3], [1, 4]),
                        "tr_b" => BoundaryPatch("tr_b", [UInt8(5)], [4, 5, 6], [1, 4])
                    )
                )
                zc_tr = MeshZoneConfig(
                    "tr", "tr", CGNSReader(), "tr.cgns", 1.0,
                    [
                        PatchConfig("tr_a", :boundary, :fixed), PatchConfig("tr_b", :boundary, :fixed)],
                    NoPeriodicity(), SymmetryPlaneConfig[]
                )
                st_per.config = DeformationConfig(
                    st.config.metadata, MeshConfig(CartesianCoordSystem(), [zc_tr]),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_per.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_tr, zc_tr, Int[]
                )]
                r_tr = infer_periodicity(st_per,
                    Dict(
                        "zone_index" => 1, "patch_a" => "tr_a", "patch_b" => "tr_b",
                        "mode" => "auto"
                    ))
                @test r_tr["recommended_type"] == "translational"
                @test r_tr["pitch_vector"] ≈ [0.2, 0.0, 0.0] atol = 1.0e-12

                # 4. Flowpath endpoint returns (z, r) segments & monotonic hub/shroud curves
                r_fp = JSON3.read(String(HTTP.post("$base/api/mesh/flowpath",
                    ["Content-Type" => "application/json"], "{}").body))
                @test r_fp["ok"] == true
                @test r_fp["axis_source"] == "z_axis_default"
                @test !isempty(r_fp["patches"])
                @test !isempty(r_fp["hub_curve"])
                @test !isempty(r_fp["shroud_curve"])
                hc_z = [p[1] for p in r_fp["hub_curve"]]
                sc_z = [p[1] for p in r_fp["shroud_curve"]]
                @test issorted(hc_z)
                @test issorted(sc_z)
                r_fp_get = HTTP.get("$base/api/mesh/flowpath")
                @test r_fp_get.status == 200

                # Round 09 audit closure tests:
                # A. Memory-lean HistorySnapshot when !any(zone_transformed)
                load_case!(st, cfg_path)
                @test !any(st.zone_transformed)
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ellipsoid"], "new_name" => "el_lean")))
                @test length(st.undo_stack) == 1
                @test isempty(st.undo_stack[1].baseline_coords)
                @test isempty(st.undo_stack[1].vol0_coords)

                # Undo once so redo_stack is non-empty, then verify failed mutations leave stacks & zone_transformed clean
                HTTP.post("$base/api/history/undo", [], "{}")
                u_len = length(st.undo_stack)
                r_len = length(st.redo_stack)
                @test r_len == 1
                # Remove FFD block, then create/undo a ref point so redo_stack is non-empty without an FFD
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                HTTP.post("$base/api/ref-geom",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "kind" => "point",
                        "origin" => [0.0, 0.0, 0.0])))
                HTTP.post("$base/api/history/undo", [], "{}")
                u_len2 = length(st.undo_stack)
                r_len2 = length(st.redo_stack)
                @test r_len2 == 1
                r_bad_tx = HTTP.post("$base/api/mesh/transform",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_indices" => [1], "op" => "scale",
                        "factors" => [0.0, 1.0, 1.0])); status_exception = false)
                @test r_bad_tx.status == 400
                @test length(st.undo_stack) == u_len2
                @test length(st.redo_stack) == r_len2
                @test !any(st.zone_transformed)
                # Failed _commit_validated_config! leaves stacks untouched
                r_bad_p = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ellipsoid"], "kind" => "periodic",
                        "motion" => "free"));
                    status_exception = false)
                @test r_bad_p.status == 400
                @test length(st.undo_stack) == u_len2
                @test length(st.redo_stack) == r_len2

                # B. Atomic periodic pair set and clear in single REST calls
                load_case!(st, cfg_path)
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                r_per_set = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "set_bc",
                        "patch_names" => ["ellipsoid", "farfield"],
                        "kind" => "periodic",
                        "motion" => "free",
                        "periodicity" => Dict(
                            "type" => "translational",
                            "pitch_vector" => [0.2, 0.0, 0.0],
                            "window_periods" => 2
                        )
                    )))
                @test r_per_set.status == 200
                j_ps = JSON3.read(String(r_per_set.body))
                @test j_ps["zones"][1]["periodicity"]["type"] == "translational"
                @test all(p -> p["kind"] == "periodic" && p["motion"] == "free",
                    j_ps["zones"][1]["patches"])
                r_per_clr = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "set_bc",
                        "patch_names" => ["ellipsoid", "farfield"],
                        "kind" => "boundary",
                        "motion" => "free",
                        "periodicity" => Dict("type" => "none")
                    )))
                @test r_per_clr.status == 200
                j_pclr = JSON3.read(String(r_per_clr.body))
                @test j_pclr["zones"][1]["periodicity"]["type"] == "none"
                @test all(p -> p["kind"] == "boundary" && p["motion"] == "free",
                    j_pclr["zones"][1]["patches"])

                # C. Degenerate infer_periodicity & invalid sample_ffd_boundary_curves guards
                b_bad = FFDBlockConfig(
                    "bad", :box, 3, [0.0, 0.0, 0.0], [1.0, 1.0, 1.0],
                    [2, 2, 2], [0, 1, 1], [(0, 0), (0, 0), (0, 0)], nothing,
                    FFDBlockBind(:container, String[])
                )
                @test isempty(sample_ffd_boundary_curves(b_bad, zeros(3, 8)))
                v_deg = [0.0 0.0 0.0; 0.0 0.0 0.0; 0.0 0.1 0.2]
                z_deg = UnstructuredZone(
                    "deg", v_deg, UInt8[], Int[], [1],
                    Dict(
                        "da" => BoundaryPatch("da", [UInt8(5)], [1, 2, 3], [1, 4]),
                        "db" => BoundaryPatch("db", [UInt8(5)], [1, 2, 3], [1, 4])
                    )
                )
                zc_deg = MeshZoneConfig(
                    "deg", "deg", CGNSReader(), "deg.cgns", 1.0,
                    [
                        PatchConfig("da", :boundary, :fixed), PatchConfig("db", :boundary, :fixed)],
                    NoPeriodicity(), SymmetryPlaneConfig[]
                )
                st_per.config = DeformationConfig(
                    st.config.metadata, MeshConfig(CartesianCoordSystem(), [zc_deg]),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_per.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_deg, zc_deg, Int[]
                )]
                @test_throws ArgumentError infer_periodicity(st_per,
                    Dict(
                        "zone_index" => 1, "patch_a" => "da", "patch_b" => "db",
                        "mode" => "auto"
                    ))
                @test_throws ArgumentError infer_periodicity(st_per,
                    Dict(
                        "zone_index" => 1, "patch_a" => "da", "patch_b" => "db",
                        "mode" => "rotational"
                    ))

                # Round 10 tests:
                _gui_test_progress(
                    7, 12,
                    "Exclusive raw-patch merges/splits, preserve_cp_deltas & batch baseline CPs"
                )
                # 1. Raw patches endpoint, merge_patches & split_patch with reference propagation
                load_case!(st, cfg_path)
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                j_rp = JSON3.read(String(HTTP.get("$base/api/mesh/raw-patches").body))
                @test j_rp["ok"] == true
                @test length(j_rp["zones"]) == 1
                rp_list = j_rp["zones"][1]["raw_patches"]
                @test length(rp_list) == 2
                @test all(e -> e["n_faces"] > 0 && haskey(e, "overlaps"), rp_list)
                @test any(
                    e -> e["name"] == "ELLIPSOID_2D" &&
                         e["owned_by"] == "ellipsoid", rp_list)

                # Merge ELLIPSOID_2D + FARFIELD_2D into combined_wall -> propagates wall_obs constraint
                r_mrg = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "merge_patches",
                        "cgns_patches" => ["ELLIPSOID_2D", "FARFIELD_2D"],
                        "new_name" => "combined_wall"
                    )))
                @test r_mrg.status == 200
                j_mrg = JSON3.read(String(r_mrg.body))
                @test length(j_mrg["zones"][1]["patches"]) == 1
                @test j_mrg["zones"][1]["patches"][1]["name"] == "combined_wall"
                @test j_mrg["zones"][1]["patches"][1]["cgns_patches"] ==
                      ["ELLIPSOID_2D", "FARFIELD_2D"]
                @test j_mrg["constraints"][1]["surface_patches"] == ["combined_wall"]
                j_rp2 = JSON3.read(String(HTTP.get("$base/api/mesh/raw-patches").body))
                @test all(e -> e["owned_by"] == "combined_wall",
                    j_rp2["zones"][1]["raw_patches"])

                # Delete referencing constraint so split_patch passes validation
                HTTP.post("$base/api/constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete", "name" => "wall_obs")))
                r_spl = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "split_patch",
                        "patch_names" => ["combined_wall"]
                    )))
                @test r_spl.status == 200
                j_spl = JSON3.read(String(r_spl.body))
                @test length(j_spl["zones"][1]["patches"]) == 2
                @test all(p -> p["kind"] == "boundary" && p["motion"] == "fixed",
                    j_spl["zones"][1]["patches"])

                # 2. preserve_cp_deltas across IDWarp section update & volume_stale lifecycle
                load_case!(st, cfg_path)
                @test state_dict(st)["volume_stale"] == false
                run_volume_quality!(st)
                @test state_dict(st)["volume_stale"] == false
                apply_cp_delta!(st, 2, [0.012, 0.0, 0.0])
                @test state_dict(st)["volume_stale"] == true
                cp2_before = copy(st.cp_coords[2])
                j_iw = JSON3.read(String(HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "section" => "idwarp",
                        "data" => Dict("a_exp" => 3.5, "b_exp" => 5.0)
                    ))).body))
                @test j_iw["idwarp"]["a_exp"] ≈ 3.5
                @test st.cp_coords[2] ≈ cp2_before atol = 1.0e-12
                @test j_iw["volume_stale"] == true
                # Check MAG1 header emits volume_stale
                f_vs = pack_mag1_frame(
                    1, 0.5, [0.0], st.cp_coords, Dict{String, Any}[], false,
                    [st.surfaces[1].verts]; volume_stale = true
                )
                _, h_vs, _ = unpack_mag_frame(f_vs)
                @test h_vs["volume_stale"] == true

                # 3. Batch set_baseline_cps updates multiple CPs in ONE Undo snapshot
                u_pre_batch = length(st.undo_stack)
                p1_new = [-0.17, -0.09, -0.08]
                p2_new = [0.17, -0.09, -0.08]
                j_bcp = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "set_baseline_cps",
                        "block_index" => 1,
                        "updates" => [
                            Dict("cp_index" => 1, "position" => p1_new),
                            Dict("cp_index" => 2, "position" => p2_new)
                        ]
                    ))).body))
                @test length(st.undo_stack) == u_pre_batch + 1
                @test j_bcp["ffd_blocks"][1]["cp_coords0"][1] ≈ p1_new
                @test j_bcp["ffd_blocks"][1]["cp_coords0"][2] ≈ p2_new
                # Single Undo restores both CPs
                j_u_batch = JSON3.read(String(HTTP.post("$base/api/history/undo", [],
                    "{}").body))
                @test !(j_u_batch["ffd_blocks"][1]["cp_coords0"][1] ≈ p1_new)

                # 4. Flowpath deduplication, name-aware Hub/Shroud & workflow persistence
                st_fp = GUIState()
                v_fp = [0.5 0.5 0.5 1.0 1.0 1.0;
                        0.0 0.0 0.0 0.0 0.0 0.0;
                        0.0 0.0 1.0 0.0 0.0 1.0]
                v_fp[2, 2] = 0.01
                v_fp[2, 5] = 0.01
                z_fp = UnstructuredZone(
                    "fp", v_fp, UInt8[], Int[], [1],
                    Dict(
                        "blade_hub" => BoundaryPatch(
                            "blade_hub", [UInt8(5)], [1, 2, 3], [1, 4]
                        ),
                        "blade_shroud" => BoundaryPatch(
                            "blade_shroud", [UInt8(5)], [4, 5, 6], [1, 4]
                        )
                    )
                )
                zc_fp = MeshZoneConfig(
                    "fp", "fp", CGNSReader(), "fp.cgns", 1.0,
                    [PatchConfig("blade_hub", :hub, :slide),
                        PatchConfig("blade_shroud", :shroud, :slide)],
                    NoPeriodicity(), SymmetryPlaneConfig[]
                )
                st_fp.config = DeformationConfig(
                    st.config.metadata,
                    MeshConfig(
                        CylindricalCoordSystem(
                            SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0)
                        ),
                        [zc_fp]
                    ),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_fp.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_fp, zc_fp, Int[]
                )]
                fp_res = compute_flowpath(st_fp, Dict{String, Any}())
                @test all(p -> isapprox(p[2], 0.5; atol = 1.0e-3), fp_res["hub_curve"])
                @test all(p -> isapprox(p[2], 1.0; atol = 1.0e-3), fp_res["shroud_curve"])

                # Round 10 audit closure regressions:
                # A. merge_patches common non-periodic role preservation + patch_groups remap + split_patch guard & cleanup
                load_case!(st, cfg_path)
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => Dict(
                        "version" => 1, "edge_style" => "bezier",
                        "nodes" => Any[], "edges" => Any[],
                        "patch_groups" => [Dict(
                            "name" => "g_fp", "zone_index" => 1,
                            "patches" => ["ellipsoid", "farfield"]
                        )]
                    ))))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ellipsoid", "farfield"],
                        "kind" => "wall", "motion" => "deform")))
                j_mrg_role = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "merge_patches",
                        "cgns_patches" => ["ELLIPSOID_2D", "FARFIELD_2D"],
                        "new_name" => "merged_mov"
                    ))).body))
                @test j_mrg_role["zones"][1]["patches"][1]["kind"] == "wall"
                @test j_mrg_role["zones"][1]["patches"][1]["motion"] == "deform"
                @test j_mrg_role["workflow"]["patch_groups"][1]["patches"] == ["merged_mov"]
                # split_patch blocked while referenced by wall_obs constraint
                r_spl_blk = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1, "action" => "split_patch",
                        "patch_names" => ["merged_mov"]
                    )); status_exception = false)
                @test r_spl_blk.status == 400
                HTTP.post("$base/api/constraints",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete", "name" => "wall_obs")))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                j_spl_clean = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1, "action" => "split_patch",
                        "patch_names" => ["merged_mov"]
                    ))).body))
                @test isempty(j_spl_clean["workflow"]["patch_groups"][1]["patches"])

                # B. invalidate_volume: metadata preserves false, idwarp flips volume_stale true while keeping cp_deltas
                load_case!(st, cfg_path)
                run_volume_quality!(st)
                @test state_dict(st)["volume_stale"] == false
                j_meta_ok = JSON3.read(String(HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "section" => "metadata", "data" => Dict("name" => "renamed_case")
                    ))).body))
                @test j_meta_ok["volume_stale"] == false
                apply_cp_delta!(st, 2, [0.008, 0.0, 0.0])
                cp2_keep = copy(st.cp_coords[2])
                run_volume_quality!(st)
                @test state_dict(st)["volume_stale"] == false
                j_iw_stale = JSON3.read(String(HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "section" => "idwarp", "data" => Dict("a_exp" => 4.0)
                    ))).body))
                @test j_iw_stale["volume_stale"] == true
                @test st.cp_coords[2] ≈ cp2_keep atol = 1.0e-12

                # C. compute_flowpath with far-offset CAD coordinates (no Int overflow)
                v_far = [1.0e8 1.0e8 1.0e8 + 0.01;
                         0.0 0.0 0.0;
                         1.0e8 1.0e8 + 0.1 1.0e8]
                z_far = UnstructuredZone(
                    "far", v_far, UInt8[], Int[], [1],
                    Dict("p_far" => BoundaryPatch("p_far", [UInt8(5)], [1, 2, 3], [1, 4]))
                )
                zc_far = MeshZoneConfig(
                    "far", "far", CGNSReader(), "far.cgns", 1.0,
                    [PatchConfig("p_far", :boundary, :fixed)], NoPeriodicity(),
                    SymmetryPlaneConfig[]
                )
                st_fp.config = DeformationConfig(
                    st.config.metadata, MeshConfig(CartesianCoordSystem(), [zc_far]),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_fp.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_far, zc_far, Int[]
                )]
                fp_far = compute_flowpath(st_fp, Dict{String, Any}())
                @test fp_far["ok"] == true
                @test !isempty(fp_far["patches"][1]["segments"])

                # D. Multi-patch infer_periodicity via patches_a / patches_b
                v_mp = [0.0 0.0 0.05 0.0 0.0 0.05 0.2 0.2 0.25 0.2 0.2 0.25;
                        0.0 0.1 0.0 0.2 0.3 0.2 0.0 0.1 0.0 0.2 0.3 0.2;
                        0.0 0.0 0.1 0.0 0.0 0.1 0.0 0.0 0.1 0.0 0.0 0.1]
                z_mp = UnstructuredZone(
                    "mp", v_mp, UInt8[], Int[], [1],
                    Dict(
                        "a1" => BoundaryPatch("a1", [UInt8(5)], [1, 2, 3], [1, 4]),
                        "a2" => BoundaryPatch("a2", [UInt8(5)], [4, 5, 6], [1, 4]),
                        "b1" => BoundaryPatch("b1", [UInt8(5)], [7, 8, 9], [1, 4]),
                        "b2" => BoundaryPatch("b2", [UInt8(5)], [10, 11, 12], [1, 4])
                    )
                )
                zc_mp = MeshZoneConfig(
                    "mp", "mp", CGNSReader(), "mp.cgns", 1.0,
                    [PatchConfig("a1", :boundary, :fixed),
                        PatchConfig("a2", :boundary, :fixed),
                        PatchConfig("b1", :boundary, :fixed), PatchConfig("b2", :boundary, :fixed)],
                    NoPeriodicity(), SymmetryPlaneConfig[]
                )
                st_fp.config = DeformationConfig(
                    st.config.metadata, MeshConfig(CartesianCoordSystem(), [zc_mp]),
                    st.config.output, RefGeomEntryConfig[], nothing, DesignVarConfig[],
                    SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
                )
                st_fp.surfaces = [MeshAmoebaGUI._extract_all_zone_surface(
                    z_mp, zc_mp, Int[]
                )]
                r_mp = infer_periodicity(st_fp,
                    Dict(
                        "zone_index" => 1,
                        "patches_a" => ["a1", "a2"],
                        "patches_b" => ["b1", "b2"],
                        "mode" => "auto"
                    ))
                @test r_mp["recommended_type"] == "translational"
                @test r_mp["pitch_vector"] ≈ [0.2, 0.0, 0.0] atol = 1.0e-12

                # Round 11 backend regressions:
                _gui_test_progress(
                    8, 12,
                    "Baseline MAG2 immutability, IDWarp preview, negative cells & 2D WS deltas"
                )
                # 1. MAG2 baseline immutability & GET /api/mesh/deformed
                load_case!(st, cfg_path)
                mag2_base = Vector{UInt8}(HTTP.get("$base/api/mesh/surface").body)
                _, hb2, ob2 = unpack_mag_frame(mag2_base)
                nv_b = Int(hb2["zones"][1]["n_verts"])
                v_base = copy(reinterpret(Float32, mag2_base[(ob2 + 1):(ob2 + nv_b * 12)]))
                apply_cp_delta!(st, 2, [0.015, 0.0, 0.0])
                mag2_after = Vector{UInt8}(HTTP.get("$base/api/mesh/surface").body)
                _, _, oa2 = unpack_mag_frame(mag2_after)
                v_after = reinterpret(Float32, mag2_after[(oa2 + 1):(oa2 + nv_b * 12)])
                @test v_after == v_base
                mag1_def = Vector{UInt8}(HTTP.get("$base/api/mesh/deformed").body)
                m1_tag, _, o1_def = unpack_mag_frame(mag1_def)
                @test m1_tag == 0x4D414731
                v_def = reinterpret(Float32, mag1_def[(o1_def + 1):(o1_def + nv_b * 12)])
                @test maximum(abs.(v_def .- v_base)) > Float32(1.0e-4)

                # 2. preview_idwarp toggle BEFORE first Run Volume must not revert to undeformed X_vol0
                v0_snap = copy(st.surfaces[1].verts)
                lock(st.lock) do
                    st.preview_idwarp = false
                    if size(st.cp_deltas, 2) > 0
                        st.cp_deltas[1, 1] += 1.0e-3
                    elseif size(st.alpha, 1) > 0
                        st.alpha[1] += 1.0e-2
                    end
                    MeshAmoebaGUI.eval_surface_fast!(st; run_preview = false, mark_volume_stale = false)
                end
                j_pw_pre = JSON3.read(String(HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => true))).body))
                @test j_pw_pre["preview_idwarp"] == true
                if size(st.cp_deltas, 2) > 0 || size(st.alpha, 1) > 0
                    @test maximum(abs.(st.surfaces[1].verts .- v0_snap)) > 0.0
                end
                # Restore CP/alpha before Run Volume check
                lock(st.lock) do
                    if size(st.cp_deltas, 2) > 0
                        st.cp_deltas[1, 1] -= 1.0e-3
                    elseif size(st.alpha, 1) > 0
                        st.alpha[1] -= 1.0e-2
                    end
                    MeshAmoebaGUI.eval_surface_fast!(st; run_preview = true, mark_volume_stale = false)
                end

                # 2b. preview_idwarp toggle AFTER Run Volume preserves volume_stale & restores smoothed verts
                j_vr0 = JSON3.read(String(HTTP.post("$base/api/volume/run",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("max_negative_cells" => 50))).body))
                @test j_vr0["ok"] == true
                @test st.volume_stale == false
                j_pw_off = JSON3.read(String(HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => false))).body))
                @test j_pw_off["preview_idwarp"] == false
                @test j_pw_off["volume_stale"] == false
                j_pw_on = JSON3.read(String(HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => true))).body))
                @test j_pw_on["preview_idwarp"] == true
                @test j_pw_on["volume_stale"] == false
                j_vr = j_vr0
                @test j_vr["ok"] == true
                @test haskey(j_vr, "negative_cells")
                @test j_vr["negative_cells"]["total_negative"] == 0
                j_nc = JSON3.read(String(HTTP.post("$base/api/volume/negative-cells",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("max_cells" => 50))).body))
                @test j_nc["ok"] == true
                @test j_nc["shown_count"] == 0

                # 3. extract_negative_cells detects synthetic inverted TETRA_4 cell
                coords_inv = [0.0 1.0 0.0 0.0;
                              0.0 0.0 1.0 0.0;
                              0.0 0.0 0.0 -1.0]
                z_inv = UnstructuredZone(
                    "inv", coords_inv, [UInt8(10)], [1, 2, 3, 4], [1, 5],
                    Dict{String, BoundaryPatch}()
                )
                orig_zone = st.session.mesh.zones[1]
                st.session.mesh.zones[1] = z_inv
                try
                    neg_syn = MeshAmoebaGUI.extract_negative_cells(st; max_cells = 10)
                    @test neg_syn["total_negative"] == 1
                    @test neg_syn["shown_count"] == 1
                    @test length(neg_syn["tri_positions"]) == 4 * 3 * 3
                    @test length(neg_syn["edge_positions"]) == 6 * 2 * 3
                    @test neg_syn["min_sj"] <= 0.0
                finally
                    st.session.mesh.zones[1] = orig_zone
                end

                # 4. WS batch set_cps applies multiple 3D deltas in one MAG1 frame
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict(
                            "type" => "set_cps", "seq" => 42, "block_index" => 1,
                            "updates" => [
                                Dict("cp_index" => 1, "delta" => [0.01, 0.0, 0.0]),
                                Dict("cp_index" => 2, "delta" => [0.02, 0.0, 0.0])
                            ],
                            "eval_constraints" => false
                        )))
                    _, hb, _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test hb["seq"] == 42
                    @test hb["cp_block_coords"][1][1][1] ≈ -0.14 atol = 1.0e-12
                    @test hb["cp_block_coords"][1][2][1] ≈ 0.17 atol = 1.0e-12
                end

                # 5. delete_block cascade deletes parent + child cleanly
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "kid3d",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.1, -0.05, -0.05], "bmax" => [0.1, 0.05, 0.05],
                        "n_cp" => [2, 2, 2], "parent" => "box1",
                        "nesting_mode" => "param_space")))
                r_ncasc = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1));
                    status_exception = false)
                @test r_ncasc.status == 400
                j_casc = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1,
                        "cascade" => true))).body))
                @test isempty(j_casc["ffd_blocks"])

                # 6. Full-span _envelope_curve anchors exact z_min and z_max endpoints
                env_pts = [(0.0, 0.5), (0.25, 0.55), (0.5, 0.6), (0.75, 0.55), (1.0, 0.5)]
                env_c = MeshAmoebaGUI._envelope_curve(env_pts, false; n_bins = 64)
                @test env_c[1][1] ≈ 0.0 atol = 1.0e-12
                @test env_c[end][1] ≈ 1.0 atol = 1.0e-12

                # 7. 2D FFD live set_cp updates cp_deltas_2d & cp_block_coords
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "m2d_live",
                        "kind" => "meridional_2d", "dim" => 2,
                        "bmin" => [-0.2, 0.0], "bmax" => [0.2, 0.1], "n_cp" => [2, 2])))
                apply_cp_delta!(st, 1, [0.01, 0.02]; block_index = 1)
                @test st.cp_block_coords[1][1] ≈ [-0.19, 0.02] atol = 1.0e-12

                # 8. POST /api/session/reset wipes everything cleanly (incl. preview_idwarp = true)
                HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => false)))
                j_rs = JSON3.read(String(HTTP.post("$base/api/session/reset", [],
                    "{}").body))
                @test j_rs["ok"] == true
                @test isempty(j_rs["zones"])
                @test j_rs["config_path"] == ""
                @test j_rs["workflow"] === nothing
                @test j_rs["can_undo"] == false
                @test j_rs["can_redo"] == false
                @test j_rs["preview_idwarp"] == true
                @test st.preview_idwarp == true

                # Round 11 audit closure regressions:
                # A. 2D-only DV alpha deformation + DV-offset subtraction + reset_cps clears 2D deltas
                load_case!(st, cfg_path)
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete")))
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "m2d_dv",
                        "kind" => "meridional_2d", "dim" => 2,
                        "bmin" => [-0.2, 0.0], "bmax" => [0.2, 0.1], "n_cp" => [2, 2])))
                HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create", "name" => "dv2d_shift",
                        "kind" => "local_shift", "target_indices" => [2],
                        "axis" => [1.0, 0.0, 0.0], "scale" => 0.05)))
                cp2_z0 = st.cp_block_coords[1][2][1]
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict("type" => "set_alpha", "seq" => 101,
                            "alpha" => [1.0], "eval_constraints" => false)))
                    _, h_a, _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test h_a["cp_block_coords"][1][2][1] ≈ cp2_z0 + 0.05 atol = 1.0e-12
                    # Setting total desired delta to [0.05, 0.0] while alpha=1.0 stores cp_deltas_2d == 0
                    HTTP.WebSockets.send(ws,
                        JSON3.write(Dict("type" => "set_cp", "seq" => 102,
                            "block_index" => 1, "cp_index" => 2,
                            "delta" => [0.05, 0.0], "eval_constraints" => false)))
                    _, h_c, _ = unpack_mag_frame(Vector{UInt8}(HTTP.WebSockets.receive(ws)))
                    @test h_c["cp_block_coords"][1][2][1] ≈ cp2_z0 + 0.05 atol = 1.0e-12
                    @test st.cp_deltas_2d[1, 2] ≈ 0.0 atol = 1.0e-12
                end
                # reset_cps clears 2D deltas too
                apply_cp_delta!(st, 1, [0.02, 0.01]; block_index = 1)
                @test !all(iszero, st.cp_deltas_2d)
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "reset_cps")))
                @test all(iszero, st.cp_deltas_2d)

                # B. Atomic batch set_cps rolls back on mid-batch validation failure
                cp_2d_snap = copy(st.cp_deltas_2d)
                @test_throws ArgumentError MeshAmoebaGUI._apply_cp_deltas_batch_unlocked!(
                    st,
                    [Dict("cp_index" => 1, "delta" => [0.01, 0.0]),
                        Dict("cp_index" => 999, "delta" => [0.02, 0.0])];
                    eval_constraints = false, block_index = 1
                )
                @test st.cp_deltas_2d == cp_2d_snap

                # C. delete_block preserves zone clearances when a 3D block remains
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "create_block", "name" => "b3_keep",
                        "kind" => "box", "dim" => 3,
                        "bmin" => [-0.2, -0.1, -0.1], "bmax" => [0.2, 0.1, 0.1],
                        "n_cp" => [2, 2, 2])))
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["farfield"], "kind" => "shroud",
                        "motion" => "slide")))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_clearances",
                        "clearances" => [Dict("endwall" => "shroud",
                            "mode" => "prescribed", "clearance" => 0.002,
                            "patches" => ["ellipsoid"])])))
                j_del_2d_keep = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1))).body))
                @test length(j_del_2d_keep["ffd_blocks"]) == 1
                @test j_del_2d_keep["ffd_blocks"][1]["dim"] == 3
                @test length(j_del_2d_keep["zones"][1]["clearances"]) == 1
                @test j_del_2d_keep["zones"][1]["clearances"][1]["clearance"] ≈ 0.002

                # D. preview_idwarp toggle OFF resets :free vertices back to verts0
                load_case!(st, cfg_path)
                HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => true)))
                apply_cp_delta!(st, 2, [0.02, 0.0, 0.0])
                j_off_rst = JSON3.read(String(HTTP.post("$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => false))).body))
                @test j_off_rst["preview_idwarp"] == false
                sc_chk = st.surfaces[1]
                free_err = 0.0
                for k in eachindex(sc_chk.surf_map_indices)
                    if sc_chk.surf_map_indices[k] == 0
                        free_err = max(
                            free_err, maximum(abs, sc_chk.verts[:, k] .-
                                                   sc_chk.verts0[:, k])
                        )
                    end
                end
                @test free_err == 0.0

                # Round 12 backend tests:
                _gui_test_progress(
                    9, 12,
                    "Multi-zone DAG isolation, atomic patch algebra & hub/shroud tip clearances"
                )
                # 1. _envelope_curve exact endpoint accuracy (no corner bevel from wide bin window)
                sloped_pts = [
                    (0.0, 0.50), (0.01, 0.42), (0.5, 0.45), (0.99, 0.42), (1.0, 0.55)
                ]
                ec_shroud = MeshAmoebaGUI._envelope_curve(sloped_pts, true; n_bins = 64)
                @test ec_shroud[1] ≈ [0.0, 0.50] atol = 1.0e-12
                @test ec_shroud[end] ≈ [1.0, 0.55] atol = 1.0e-12
                ec_hub = MeshAmoebaGUI._envelope_curve(sloped_pts, false; n_bins = 64)
                @test ec_hub[1] ≈ [0.0, 0.50] atol = 1.0e-12
                @test ec_hub[end] ≈ [1.0, 0.55] atol = 1.0e-12

                # 2. Multi-zone import_mesh_1 + import_mesh_2 -> mesh_assembly + DAG isolation
                cgns_copy = joinpath(tmp, "ellipsoid_2.cgns")
                cp(cgns_path, cgns_copy; force = true)
                wf_dag = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im1", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Im1", "nodeType" => "import_mesh",
                                    "phase" => "3A",
                                    "spec" => Dict("path" => cgns_path, "unit" => "m",
                                        "zone_name" => "Z1"))),
                        Dict("id" => "im2", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 160),
                            "data" =>
                                Dict("label" => "Im2", "nodeType" => "import_mesh",
                                    "phase" => "3A",
                                    "spec" => Dict("path" => cgns_copy, "unit" => "m",
                                        "zone_name" => "Z2"))),
                        Dict("id" => "asm", "type" => "mesh_assembly",
                            "position" => Dict("x" => 240, "y" => 80),
                            "data" => Dict("label" => "Asm",
                                "nodeType" => "mesh_assembly", "phase" => "3A")),
                        Dict("id" => "pr", "type" => "patch_rename",
                            "position" => Dict("x" => 480, "y" => 80),
                            "data" =>
                                Dict("label" => "PM", "nodeType" => "patch_rename",
                                    "phase" => "3A")),
                        Dict("id" => "ref1", "type" => "define_reference",
                            "position" => Dict("x" => 720, "y" => 220),
                            "data" => Dict("label" => "Ref",
                                "nodeType" => "define_reference", "phase" => "3B")),
                        Dict("id" => "f3d", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 720, "y" => 0),
                            "data" => Dict("label" => "F3D",
                                "nodeType" => "define_3d_ffd", "phase" => "3B",
                                "spec" => Dict("blocks" => [Dict(
                                    "name" => "blk_dag", "kind" => "box", "dim" => 3,
                                    "bmin" => [-0.2, -0.1, -0.1],
                                    "bmax" => [0.2, 0.1, 0.1],
                                    "n_cp" => [2, 2, 2], "degrees" => [1, 1, 1],
                                    "clamped_faces" => [[0, 0], [0, 0], [0, 0]]
                                )])))
                    ],
                    "edges" => [
                        Dict("id" => "e1", "source" => "im1",
                            "sourceHandle" => "mesh-out", "target" => "asm",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e2", "source" => "im2",
                            "sourceHandle" => "mesh-out", "target" => "asm",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e3", "source" => "asm",
                            "sourceHandle" => "mesh-out", "target" => "pr",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e4", "source" => "pr",
                            "sourceHandle" => "mesh-out", "target" => "ref1",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e5", "source" => "pr",
                            "sourceHandle" => "mesh-out", "target" => "f3d",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_dag)))
                j_uall = JSON3.read(String(HTTP.post("$base/api/workflow/update-all", [],
                    "{}").body))
                @test j_uall["node_statuses"]["asm"]["status"] == "ready"
                j_im1 = JSON3.read(String(HTTP.get("$base/api/node/im1/state").body))
                j_im2 = JSON3.read(String(HTTP.get("$base/api/node/im2/state").body))
                @test j_im1["zones"][1]["name"] == "Z1"
                @test j_im2["zones"][1]["name"] == "Z2"
                j_asm = JSON3.read(String(HTTP.get("$base/api/node/asm/state").body))
                @test length(j_asm["zones"]) == 2
                @test j_asm["zones"][1]["name"] == "Z1"
                @test j_asm["zones"][2]["name"] == "Z2"
                # Duplicate patch names preserved across zones
                @test j_asm["zones"][1]["patches"][1]["name"] ==
                      j_asm["zones"][2]["patches"][1]["name"]
                # Stage isolation: define_reference has 0 FFD blocks despite sibling define_3d_ffd
                j_ref = JSON3.read(String(HTTP.get("$base/api/node/ref1/state").body))
                @test isempty(j_ref["ffd_blocks"])
                j_f3 = JSON3.read(String(HTTP.get("$base/api/node/f3d/state").body))
                @test length(j_f3["ffd_blocks"]) == 1
                # Zone rename & outdated propagation
                j_zren = JSON3.read(String(HTTP.post("$base/api/node/asm/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "rename_zone", "zone_index" => 1,
                        "new_name" => "Rotor1"))).body))
                @test j_zren["zones"][1]["name"] == "Rotor1"
                @test j_zren["node_statuses"]["pr"]["status"] == "outdated"
                @test j_zren["node_statuses"]["f3d"]["status"] == "outdated"
                # Node-scoped MAG2 binary surface works
                mag2_n = Vector{UInt8}(HTTP.get("$base/api/node/asm/surface").body)
                m2_t, h2_n, _ = unpack_mag_frame(mag2_n)
                @test m2_t == 0x4D414732
                @test length(h2_n["zones"]) == 2
                # Re-update downstream & verify reset marks descendants outdated
                JSON3.read(String(HTTP.post("$base/api/node/pr/update", [], "{}").body))
                @test st.node_records["pr"].status == "ready"
                JSON3.read(String(HTTP.post("$base/api/node/asm/reset", [], "{}").body))
                @test st.node_records["pr"].status == "outdated"

                # 3. Atomic patch_rename + set_preserve locks preserved patches
                j_pres = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_preserve",
                        "cgns_patches" => ["ELLIPSOID_2D"]))).body))
                @test j_pres["node_status"] == "ready"
                @test any(p -> p["name"] == "ELLIPSOID_2D" && p["locked"] == true,
                    j_pres["zones"][1]["patches"])
                HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "old_name" => "ELLIPSOID_2D", "new_name" => "nope")))
                @test st.node_records["pr"].status == "error"
                # Rejected op was popped so subsequent valid ops still succeed.
                j_pr_rec = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "old_name" => "FARFIELD_2D", "new_name" => "ff_ok"))).body))
                @test j_pr_rec["node_status"] == "ready"
                @test any(p -> p["name"] == "ff_ok", j_pr_rec["zones"][1]["patches"])

                # Regression: frontend PatchRenameEditor sends `patch_names` for rename_alias & split_patch
                j_pr_pn = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ff_ok"], "new_name" => "ff_pn"))).body))
                @test j_pr_pn["node_status"] == "ready"
                @test any(p -> p["name"] == "ff_pn", j_pr_pn["zones"][1]["patches"])

                j_pr_mg = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "merge_patches",
                        "patch_names" => ["ff_pn", "ELLIPSOID_2D"],
                        "new_name" => "tmp_merge_err"))).body))
                @test j_pr_mg["node_status"] == "error"

                # Verify split_patch accepts frontend `patch_names` payload on unlocked patch
                j_pr_mg2 = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "merge_patches",
                        "patch_names" => ["ff_pn"], "new_name" => "ff_single_m"))).body))
                @test j_pr_mg2["node_status"] == "ready"
                j_pr_sp_noop = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "split_patch",
                        "patch_names" => ["ff_single_m"]))).body))
                @test j_pr_sp_noop["node_status"] == "ready"
                # Empty patch_names for split_patch returns error cleanly
                j_pr_sp_err = JSON3.read(String(HTTP.post("$base/api/node/pr/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "split_patch",
                        "patch_names" => String[]))).body))
                @test j_pr_sp_err["node_status"] == "error"

                # Test connecting a fresh Patch Manager node marks it outdated (not ready)
                wf_sync_check = Dict(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => Any[
                        Dict("id" => "imp1", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Import", "nodeType" => "import_mesh",
                                    "phase" => "3A", "status" => "ready", "statusMessage" => "",
                                    "spec" => Dict("path" => cgns_copy, "unit" => "m"))),
                        Dict("id" => "pr_new", "type" => "patch_rename",
                            "position" => Dict("x" => 260, "y" => 0),
                            "data" => Dict("label" => "Patch Manager",
                                "nodeType" => "patch_rename", "phase" => "3A",
                                "status" => "ready", "statusMessage" => ""))
                    ],
                    "edges" => Any[]
                )
                j_wf_unconn = JSON3.read(String(HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_sync_check))).body))
                @test j_wf_unconn["node_statuses"]["pr_new"]["status"] == "unconnected"

                # Wire import_mesh -> patch_rename: must become outdated, then update cleanly
                wf_sync_check["edges"] = Any[
                    Dict("id" => "e_sync_1", "source" => "imp1",
                    "sourceHandle" => "mesh-out", "target" => "pr_new",
                    "targetHandle" => "mesh-in",
                    "data" => Dict("portKind" => "mesh"))
                ]
                j_wf_wired = JSON3.read(String(HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_sync_check))).body))
                @test j_wf_wired["node_statuses"]["pr_new"]["status"] == "outdated"
                j_pr_upd = JSON3.read(String(HTTP.post("$base/api/node/pr_new/update",
                    [], "{}").body))
                @test j_pr_upd["node_status"] == "ready"
                @test !isempty(j_pr_upd["zones"][1]["patches"])

                # 4. Turbomachinery hub_tip/shroud_tip fields + merge_patches preserving :periodic
                load_case!(st, cfg_path)
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["farfield"], "kind" => "shroud",
                        "motion" => "slide")))
                j_tb12s = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "set_clearances",
                        "clearances" => [
                            Dict("endwall" => "shroud", "mode" => "prescribed",
                            "clearance" => 0.0006, "patches" => ["ellipsoid"])
                        ]
                    ))).body))
                @test length(j_tb12s["zones"][1]["clearances"]) == 1
                @test j_tb12s["zones"][1]["clearances"][1]["endwall"] == "shroud"
                @test j_tb12s["zones"][1]["clearances"][1]["clearance"] ≈ 0.0006
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_clearances",
                        "clearances" => Any[])))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["farfield"], "kind" => "hub",
                        "motion" => "slide")))
                j_tb12 = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "set_clearances",
                        "clearances" => [
                            Dict("endwall" => "hub", "mode" => "prescribed",
                            "clearance" => 0.0004, "patches" => ["ellipsoid"])
                        ]
                    ))).body))
                @test length(j_tb12["zones"][1]["clearances"]) == 1
                @test j_tb12["zones"][1]["clearances"][1]["endwall"] == "hub"
                @test j_tb12["zones"][1]["clearances"][1]["clearance"] ≈ 0.0004
                @test haskey(j_tb12["zones"][1], "periodicity_applied")
                @test j_tb12["zones"][1]["periodicity_applied"] == false
                # merge_patches preserves :periodic kind & partner when merging one side
                HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_copy], "unit" => "m")))
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [1.0, 0.0, 0.0]))))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["ELLIPSOID_2D", "FARFIELD_2D"],
                        "kind" => "periodic", "motion" => "free",
                        "partner" => "",
                        "periodicity" => Dict("type" => "rotational", "n_blades" => 12))))
                j_mper = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "merge_patches",
                        "patch_names" => ["ELLIPSOID_2D"],
                        "cgns_patches" => ["ELLIPSOID_2D"],
                        "new_name" => "per_merged"))).body))
                mp_hit = only(filter(p -> p["name"] == "per_merged",
                    j_mper["zones"][1]["patches"]))
                @test mp_hit["kind"] == "periodic"
                @test mp_hit["motion"] == "free"
                @test mp_hit["partner"] == "FARFIELD_2D"

                # Round 12 E2E integration regressions:
                _gui_test_progress(10, 12, "DAG E2E integration regressions")
                # A. Legacy YAML load seeds node_records so FFD node immediately returns blocks
                wf_legacy = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im_l", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Im", "nodeType" => "import_mesh",
                                    "phase" => "3A")),
                        Dict("id" => "pr_l", "type" => "patch_rename",
                            "position" => Dict("x" => 240, "y" => 0),
                            "data" =>
                                Dict("label" => "PM", "nodeType" => "patch_rename",
                                    "phase" => "3A")),
                        Dict("id" => "f3_l", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 480, "y" => 0),
                            "data" =>
                                Dict("label" => "F3", "nodeType" => "define_3d_ffd",
                                    "phase" => "3B"))
                    ],
                    "edges" => [
                        Dict("id" => "el1", "source" => "im_l",
                            "sourceHandle" => "mesh-out", "target" => "pr_l",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "el2", "source" => "pr_l",
                            "sourceHandle" => "mesh-out", "target" => "f3_l",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                cfg_wf_path = joinpath(tmp, "test_with_wf.yml")
                raw_cfg = MeshAmoeba.YAML.load_file(cfg_path)
                raw_cfg["workflow"] = wf_legacy
                MeshAmoeba.YAML.write_file(cfg_wf_path, raw_cfg)
                load_case!(st, cfg_wf_path)
                j_f3_seed = JSON3.read(String(HTTP.get("$base/api/node/f3_l/state").body))
                @test !isempty(j_f3_seed["ffd_blocks"])
                @test all(p -> haskey(p, "n_faces") && p["n_faces"] > 0,
                    j_f3_seed["zones"][1]["patches"])

                # B. Fresh DAG (global st.config === nothing): flowpath, POST /api/ffd, set_role
                HTTP.post("$base/api/session/reset", [], "{}")
                @test st.config === nothing
                wf_fresh = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im_f", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Im", "nodeType" => "import_mesh",
                                    "phase" => "3A",
                                    "spec" => Dict("path" => cgns_path, "unit" => "m"))),
                        Dict("id" => "f3_f", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 260, "y" => 0),
                            "data" =>
                                Dict("label" => "F3", "nodeType" => "define_3d_ffd",
                                    "phase" => "3B"))
                    ],
                    "edges" => [
                        Dict("id" => "ef1", "source" => "im_f",
                        "sourceHandle" => "mesh-out", "target" => "f3_f",
                        "targetHandle" => "mesh-in",
                        "data" => Dict("portKind" => "mesh"))
                    ]
                )
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_fresh)))
                HTTP.post("$base/api/workflow/update-all", [], "{}")
                r_fp_n = HTTP.post("$base/api/mesh/flowpath",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f")))
                @test r_fp_n.status == 200
                @test JSON3.read(String(r_fp_n.body))["ok"] == true

                j_cb = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f", "action" => "create_block",
                        "name" => "blk_n", "kind" => "box", "dim" => 3,
                        "bmin" => [-0.2, -0.1, -0.1], "bmax" => [0.2, 0.1, 0.1],
                        "n_cp" => [2, 2, 2]))).body))
                @test length(j_cb["ffd_blocks"]) == 1
                @test j_cb["ffd_blocks"][1]["name"] == "blk_n"
                cp1_old = Float64.(j_cb["ffd_blocks"][1]["cp_coords0"][1])
                j_scp = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f", "action" => "set_baseline_cp",
                        "block_index" => 1, "cp_index" => 1,
                        "position" => [cp1_old[1] - 0.05, cp1_old[2], cp1_old[3]]))).body))
                @test j_scp["ffd_blocks"][1]["cp_coords0"][1][1] ≈ cp1_old[1] - 0.05 atol = 1.0e-12
                j_def = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f", "action" => "create_default",
                        "name" => "blk_def", "n_cp" => [2, 2, 2]))).body))
                @test length(j_def["ffd_blocks"]) == 1
                @test j_def["ffd_blocks"][1]["name"] == "blk_def"
                j_db = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f", "action" => "delete_block",
                        "block_index" => 1))).body))
                @test isempty(j_db["ffd_blocks"])

                # Option A: set_bc is rejected on define_3d_ffd (only allowed in Boundary Conditions)
                r_sr_bad = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_f", "zone_index" => 1,
                        "action" => "set_bc", "patch_names" => ["ELLIPSOID_2D"],
                        "kind" => "wall", "motion" => "deform"));
                    status_exception = false)
                @test r_sr_bad.status == 400

                # Unknown node action returns HTTP 400 (never silent HTTP 200)
                r_bad = HTTP.post("$base/api/node/f3_f/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "no_such_action"));
                    status_exception = false)
                @test r_bad.status == 400

                # Round 12 audit-closure regressions:
                _gui_test_progress(
                    11, 12,
                    "Audit-closure regressions (raw patches, stale workflow, volume transforms)"
                )
                # 1. GET /api/mesh/raw-patches?node_id=... works when global st.config === nothing
                j_rpn = JSON3.read(String(HTTP.get("$base/api/mesh/raw-patches?node_id=f3_f").body))
                @test j_rpn["ok"] == true
                @test length(j_rpn["zones"]) == 1
                @test !isempty(j_rpn["zones"][1]["raw_patches"])

                # 2. Switching from a prior box FFD workflow with colliding node ID to YAML
                #    clears stale node_records so the loaded YAML's FFD config wins.
                wf_stale = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "define_3d_ffd_1", "type" => "define_3d_ffd",
                        "position" => Dict("x" => 0, "y" => 0),
                        "data" => Dict("label" => "StaleF3",
                            "nodeType" => "define_3d_ffd", "phase" => "3B",
                            "spec" => Dict("blocks" => [Dict(
                                "name" => "stale_box", "kind" => "box", "dim" => 3,
                                "bmin" => [-9.0, -9.0, -9.0],
                                "bmax" => [9.0, 9.0, 9.0],
                                "n_cp" => [2, 2, 2], "degrees" => [1, 1, 1],
                                "clamped_faces" => [[0, 0], [0, 0], [0, 0]]
                            )])))
                    ],
                    "edges" => Any[]
                )
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_stale)))
                # Legacy YAML without workflow: key + POST /api/workflow/from-yaml seeds nodes
                load_case!(st, cfg_path)
                j_fy = JSON3.read(String(HTTP.post("$base/api/workflow/from-yaml",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("persist" => true))).body))
                @test j_fy["ok"] == true
                f3_fy = JSON3.read(String(HTTP.get("$base/api/node/define_3d_ffd_1/state").body))
                @test !isempty(f3_fy["ffd_blocks"])
                @test f3_fy["ffd_blocks"][1]["name"] != "stale_box"

                # 3. update_block preserves :control_points when bmin/bmax match within tolerance
                cp1_orig = Float64.(st.cp_block_coords[1][1])
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "set_baseline_cp", "block_index" => 1,
                        "cp_index" => 1,
                        "position" => [cp1_orig[1] - 0.02, cp1_orig[2], cp1_orig[3]])))
                b0 = st.config.ffd.blocks[1]
                j_ub = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "update_block", "block_index" => 1,
                        "bmin" => b0.bmin .+ 1.0e-11,
                        "bmax" => b0.bmax .- 1.0e-11,
                        "n_cp" => b0.n_cp))).body))
                @test j_ub["ffd_blocks"][1]["kind"] == "control_points"
                @test j_ub["ffd_blocks"][1]["cp_coords0"][1][1] ≈ cp1_orig[1] - 0.02 atol = 1.0e-10

                # 4. deform_mesh DV action carrying a "type" key routes to handle_dv! (not constraints)
                HTTP.post("$base/api/workflow/from-yaml",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("persist" => true)))
                dm_id = only(String[n["id"]
                                    for n in st.workflow["nodes"]
                                    if n["type"] == "deform_mesh"])
                j_dv_dm = JSON3.read(String(HTTP.post("$base/api/dv",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => dm_id, "action" => "create",
                        "name" => "dv_dm_test", "kind" => "local_shift",
                        "type" => "dv_not_constraint",
                        "target_indices" => [1], "axis" => [1.0, 0.0, 0.0],
                        "scale" => 0.01))).body))
                @test any(d -> d["name"] == "dv_dm_test", j_dv_dm["design_variables"])

                # 5. mesh_transform propagates to interior volume nodes in deform_mesh
                raw_m0 = read_mesh(CGNSReader(), cgns_path; check_conformal = false)
                vol0_mean_x = sum(@view raw_m0.zones[1].coords[1, :]) /
                              size(raw_m0.zones[1].coords, 2)
                wf_tx = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im_t", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Im", "nodeType" => "import_mesh",
                                    "phase" => "3A",
                                    "spec" => Dict("path" => cgns_path, "unit" => "m"))),
                        Dict("id" => "mt_t", "type" => "mesh_transform",
                            "position" => Dict("x" => 220, "y" => 0),
                            "data" =>
                                Dict("label" => "Tx", "nodeType" => "mesh_transform",
                                    "phase" => "3A",
                                    "spec" => Dict("ops" => [Dict("op" => "translate",
                                        "vector" => [1.5, 0.0, 0.0])]))),
                        Dict("id" => "per_t", "type" => "boundary_conditions",
                            "position" => Dict("x" => 440, "y" => 0),
                            "data" => Dict("label" => "BC",
                                "nodeType" => "boundary_conditions", "phase" => "3B")),
                        Dict("id" => "dm_t", "type" => "deform_mesh",
                            "position" => Dict("x" => 660, "y" => 0),
                            "data" =>
                                Dict("label" => "DM", "nodeType" => "deform_mesh",
                                    "phase" => "3C"))
                    ],
                    "edges" => [
                        Dict("id" => "et1", "source" => "im_t",
                            "sourceHandle" => "mesh-out", "target" => "mt_t",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "et2", "source" => "mt_t",
                            "sourceHandle" => "mesh-out", "target" => "per_t",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "et3", "source" => "per_t",
                            "sourceHandle" => "mesh-out", "target" => "dm_t",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh"))
                    ]
                )
                HTTP.post("$base/api/session/reset", [], "{}")
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_tx)))
                HTTP.post("$base/api/workflow/update-all", [], "{}")
                vol_tx_mean_x = sum(@view st.session.pipeline.zones[1].X_vol0[1, :]) /
                                size(st.session.pipeline.zones[1].X_vol0, 2)
                @test vol_tx_mean_x ≈ vol0_mean_x + 1.5 atol = 1.0e-10

                # 6. boundary_conditions updates stage_surfaces kind/motion and clears old pair
                j_per1 = JSON3.read(String(HTTP.post("$base/api/node/per_t/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "periodicity" => Dict("type" => "rotational", "n_blades" => 8),
                        "patch_names" => ["ELLIPSOID_2D", "FARFIELD_2D"]))).body))
                @test all(p -> p["kind"] == "periodic" && p["motion"] == "free",
                    j_per1["zones"][1]["patches"])
                @test all(pm -> pm["kind"] == "periodic" && pm["motion"] == "free",
                    st.node_records["per_t"].stage_surfaces[1].patches)
                j_per2 = JSON3.read(String(HTTP.post("$base/api/node/per_t/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "periodicity" => Dict("type" => "rotational", "n_blades" => 8),
                        "patch_names" => ["ELLIPSOID_2D", "MISSING_PATCH"]))).body))
                ff_after = only(filter(p -> p["name"] == "FARFIELD_2D",
                    j_per2["zones"][1]["patches"]))
                @test ff_after["kind"] == "boundary"
                @test ff_after["motion"] == "fixed"
                ff_surf = only(filter(pm -> pm["name"] == "FARFIELD_2D",
                    st.node_records["per_t"].stage_surfaces[1].patches))
                @test ff_surf["kind"] == "boundary"
                @test ff_surf["motion"] == "fixed"

                # 7. Round 12 continuation regressions:
                _gui_test_progress(
                    12, 12, "Atomic patch roles in deform_mesh & zero-session fast FFD edits"
                )
                # A. Atomic patch set_role / merge_patches / split_patch in deform_mesh preserves cgns_atoms
                wf_atom = Dict{String, Any}(
                    "version" => 1,
                    "edge_style" => "bezier",
                    "nodes" => [
                        Dict("id" => "im_a", "type" => "import_mesh",
                            "position" => Dict("x" => 0, "y" => 0),
                            "data" =>
                                Dict("label" => "Im", "nodeType" => "import_mesh",
                                    "phase" => "3A",
                                    "spec" => Dict("path" => cgns_path, "unit" => "m"))),
                        Dict("id" => "pr_a", "type" => "patch_rename",
                            "position" => Dict("x" => 220, "y" => 0),
                            "data" =>
                                Dict("label" => "PR", "nodeType" => "patch_rename",
                                    "phase" => "3A")),
                        Dict("id" => "bc_a", "type" => "boundary_conditions",
                            "position" => Dict("x" => 330, "y" => 0),
                            "data" =>
                                Dict(
                                    "label" => "BC", "nodeType" => "boundary_conditions",
                                    "phase" => "3B")),
                        Dict("id" => "f2_a", "type" => "define_2d_ffd",
                            "position" => Dict("x" => 440, "y" => 0),
                            "data" =>
                                Dict("label" => "F2", "nodeType" => "define_2d_ffd",
                                    "phase" => "3B")),
                        Dict("id" => "f3_a", "type" => "define_3d_ffd",
                            "position" => Dict("x" => 660, "y" => 0),
                            "data" =>
                                Dict("label" => "F3", "nodeType" => "define_3d_ffd",
                                    "phase" => "3B")),
                        Dict("id" => "dm_a", "type" => "deform_mesh",
                            "position" => Dict("x" => 880, "y" => 0),
                            "data" =>
                                Dict("label" => "DM", "nodeType" => "deform_mesh",
                                    "phase" => "3A"))
                    ],
                    "edges" => [
                        Dict("id" => "ea1", "source" => "im_a",
                            "sourceHandle" => "mesh-out", "target" => "pr_a",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ea1b", "source" => "pr_a",
                            "sourceHandle" => "mesh-out", "target" => "bc_a",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ea2", "source" => "bc_a",
                            "sourceHandle" => "mesh-out", "target" => "f2_a",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ea2b", "source" => "bc_a",
                            "sourceHandle" => "mesh-out", "target" => "f3_a",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ea3", "source" => "f2_a",
                            "sourceHandle" => "ffd-out", "target" => "f3_a",
                            "targetHandle" => "ffd-in",
                            "data" => Dict("portKind" => "ffd")),
                        Dict("id" => "ea4", "source" => "bc_a",
                            "sourceHandle" => "mesh-out", "target" => "dm_a",
                            "targetHandle" => "mesh-in",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "ea5", "source" => "f3_a",
                            "sourceHandle" => "ffd-out", "target" => "dm_a",
                            "targetHandle" => "ffd-in",
                            "data" => Dict("portKind" => "ffd"))
                    ]
                )
                HTTP.post("$base/api/session/reset", [], "{}")
                HTTP.post("$base/api/workflow/state",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_atom)))
                HTTP.post("$base/api/workflow/update-all", [], "{}")
                # Rename ELLIPSOID_2D to an alias that does not exist as a raw CGNS name.
                HTTP.post("$base/api/node/pr_a/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["ELLIPSOID_2D"], "new_name" => "BladeAlias")))
                # Mark BladeAlias as wall/deform in boundary_conditions so downstream 3D FFD binds it.
                HTTP.post("$base/api/node/bc_a/action",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["BladeAlias"], "kind" => "wall",
                        "motion" => "deform")))
                # Inject an atomic PatchAtomSpec on the upstream patch config to match multi-section meshes.
                HTTP.post("$base/api/workflow/update-all", [], "{}")
                z1_a = st.config.mesh.zones[1]
                p_idx_a = findfirst(p -> p.name == "BladeAlias", z1_a.patches)
                p_list_a = copy(z1_a.patches)
                p_list_a[p_idx_a] = PatchConfig(
                    "BladeAlias", [PatchAtomSpec(["ELLIPSOID_2D"], String[])], :boundary, :fixed, ""
                )
                z_list_a = copy(st.config.mesh.zones)
                z_list_a[1] = MeshZoneConfig(
                    z1_a.name, z1_a.cgns_zone, z1_a.reader, z1_a.mesh_file,
                    z1_a.unit_scale, p_list_a, z1_a.periodicity, z1_a.symmetry_planes,
                    z1_a.clearances
                )
                st.config = DeformationConfig(
                    st.config.metadata, MeshConfig(st.config.mesh.coordinate_system, z_list_a),
                    st.config.output, st.config.ref_geom, st.config.ffd,
                    st.config.design_variables, st.config.surface_constraints,
                    st.config.idwarp, st.config.constraints
                )
                # Option A: set_bc is rejected on deform_mesh (read-only resolved boundaries)
                r_dm_bc = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "dm_a", "zone_index" => 1,
                        "action" => "set_bc", "patch_names" => ["BladeAlias"],
                        "kind" => "wall", "motion" => "deform"));
                    status_exception = false)
                @test r_dm_bc.status == 400
                # Global set_bc + atomic merge_patches + split_patch preserve cgns_atoms
                j_role_a = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "action" => "set_bc", "patch_names" => ["BladeAlias"],
                        "kind" => "wall", "motion" => "deform"))).body))
                @test j_role_a["ok"] == true
                p_after_a = only(filter(p -> p["name"] == "BladeAlias",
                    st.config.mesh.zones[1].patches |>
                    ps -> [Dict("name" => p.name, "kind" => string(p.kind),
                               "motion" => string(p.motion),
                               "n_atoms" => length(p.cgns_atoms)) for p in ps]))
                @test p_after_a["kind"] == "wall"
                @test p_after_a["motion"] == "deform"
                @test p_after_a["n_atoms"] == 1
                j_mg_a = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "action" => "merge_patches",
                        "patch_names" => ["BladeAlias", "FARFIELD_2D"],
                        "new_name" => "MergedAtom"))).body))
                @test j_mg_a["ok"] == true
                p_mg_a = only(filter(p -> p.name == "MergedAtom",
                    st.config.mesh.zones[1].patches))
                @test length(p_mg_a.cgns_atoms) == 2
                j_sp_a = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "action" => "split_patch",
                        "patch_names" => ["MergedAtom"]))).body))
                @test j_sp_a["ok"] == true
                @test length(st.config.mesh.zones[1].patches) == 2

                # B. Zero-session fast create_block & set_baseline_cp(s) on 2D & 3D FFD nodes
                sess_before = st.session
                j_c2 = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f2_a", "action" => "create_block",
                        "name" => "merid_fast", "kind" => "meridional_2d", "dim" => 2,
                        "n_cp" => [2, 2], "degrees" => [1, 1]))).body))
                @test j_c2["node_status"] == "ready"
                p0_2d = Float64.(j_c2["ffd_blocks"][1]["cp_coords0"][1])
                j_b2 = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f2_a", "action" => "set_baseline_cp",
                        "block_index" => 1, "cp_index" => 1,
                        "position" => [p0_2d[1] + 0.01, p0_2d[2] - 0.005]))).body))
                @test j_b2["node_status"] == "ready"
                @test j_b2["ffd_blocks"][1]["cp_coords0"][1][1] ≈ p0_2d[1] + 0.01 atol = 1.0e-12
                @test st.session === sess_before
                j_c3 = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_a", "action" => "create_block",
                        "name" => "box_fast", "kind" => "box", "dim" => 3,
                        "n_cp" => [2, 2, 2], "degrees" => [1, 1, 1]))).body))
                @test j_c3["node_status"] == "ready"
                blk3_idx = only([b["index"] for b in j_c3["ffd_blocks"] if b["dim"] == 3])
                p0_3d = Float64.(j_c3["ffd_blocks"][blk3_idx]["cp_coords0"][1])
                j_b3 = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_a", "action" => "set_baseline_cps",
                        "block_index" => blk3_idx,
                        "updates" => [Dict("cp_index" => 1,
                            "position" => [p0_3d[1] - 0.01, p0_3d[2], p0_3d[3]])]))).body))
                @test j_b3["node_status"] == "ready"
                @test j_b3["ffd_blocks"][blk3_idx]["cp_coords0"][1][1] ≈ p0_3d[1] - 0.01 atol = 1.0e-12
                @test st.session === sess_before

                # C. Sprint 09: :internal kind, update_block CP preservation, state & script I/O
                j_upd_p = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f3_a", "action" => "update_block",
                        "block_index" => blk3_idx, "name" => "box_fast",
                        "n_cp" => [2, 2, 2], "degrees" => [1, 1, 1],
                        "bind" => Dict("kind" => "patches", "targets" => ["BladeAlias"]),
                        "reset_box" => false))).body))
                @test j_upd_p["ffd_blocks"][blk3_idx]["cp_coords0"][1][1] ≈ p0_3d[1] - 0.01 atol = 1.0e-12
                @test j_upd_p["ffd_blocks"][blk3_idx]["bind"]["kind"] == "patches"
                @test j_upd_p["ffd_blocks"][blk3_idx]["bind"]["targets"] == ["BladeAlias"]

                j_int = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1,
                        "action" => "set_bc", "patch_names" => ["FARFIELD_2D"],
                        "kind" => "internal", "motion" => "free"))).body))
                @test j_int["ok"] == true
                @test any(
                    p -> p["name"] == "FARFIELD_2D" && p["kind"] == "internal" &&
                         p["motion"] == "free",
                    j_int["zones"][1]["patches"])

                # Flowpath returns zones array with configured zone alias name
                j_fp = JSON3.read(String(HTTP.post("$base/api/mesh/flowpath",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 0, "node_id" => "f2_a"))).body))
                @test haskey(j_fp, "zones")
                @test length(j_fp["zones"]) == 1
                @test j_fp["zones"][1]["name"] == st.config.mesh.zones[1].name

                # Script save/load endpoints
                sc_path = joinpath(tmp, "test_replay.js")
                r_ss = HTTP.post("$base/api/script/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => sc_path, "content" => "// replay test\n")))
                @test r_ss.status == 200
                r_sl = HTTP.post("$base/api/script/load",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => sc_path)))
                @test r_sl.status == 200
                @test JSON3.read(String(r_sl.body))["content"] == "// replay test\n"

                # State save/load endpoints
                HTTP.post("$base/api/workflow/update-all", [], "{}")
                st_yml = joinpath(tmp, "gui_state_sidecar.yml")
                r_sts = HTTP.post("$base/api/state/save",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => st_yml)))
                @test r_sts.status == 200
                @test isfile(st_yml)
                r_stl = HTTP.post("$base/api/state/load",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("path" => st_yml)))
                @test r_stl.status == 200

                # D. Round 03: clearances round-trip, cylindrical-sector 3D init,
                # and upstream mutation -> downstream outdated propagation
                HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "coordinate_system",
                        "data" => Dict("type" => "cylindrical",
                            "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 1.0]))))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["BladeAlias"], "kind" => "wall",
                        "motion" => "deform")))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_bc",
                        "patch_names" => ["FARFIELD_2D"], "kind" => "shroud",
                        "motion" => "slide")))
                j_tc = JSON3.read(String(HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "zone_index" => 1,
                        "action" => "set_clearances",
                        "clearances" => [
                            Dict("endwall" => "shroud", "mode" => "prescribed",
                            "clearance" => 0.0005, "patches" => ["BladeAlias"])
                        ]
                    ))).body))
                @test length(j_tc["zones"][1]["clearances"]) == 1
                @test j_tc["zones"][1]["clearances"][1]["endwall"] == "shroud"
                @test j_tc["zones"][1]["clearances"][1]["clearance"] ≈ 0.0005

                # Cylindrical-sector 3D FFD init when parented to a 2D meridional block
                j_c3_cyl = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "node_id" => "f3_a", "action" => "create_block",
                        "name" => "cyl_child_3d", "dim" => 3,
                        "n_cp" => [2, 2, 2], "degrees" => [1, 1, 1],
                        "parent" => "m_fast", "nesting_mode" => "param_space"
                    ))).body))
                cyl_blk = only([b
                                for b in j_c3_cyl["ffd_blocks"]
                                if b["name"] == "cyl_child_3d"])
                @test length(cyl_blk["cp_coords0"]) == 8

                # Curved 3x3x3 cylindrical sector init strictly encloses target points (curved_boundary_tol = 0.0)
                let
                    zc_cyl = MeshAmoeba.MeshZoneConfig(
                        "z", "Z", MeshAmoeba.CGNSReader(), "a.cgns", 1.0,
                        MeshAmoeba.PatchConfig[], MeshAmoeba.NoPeriodicity(),
                        MeshAmoeba.SymmetryPlaneConfig[], MeshAmoeba.ZoneClearanceConfig[]
                    )
                    cfg_t = MeshAmoeba.DeformationConfig(
                        MeshAmoeba.MetadataConfig("cyl_test", "", 2),
                        MeshAmoeba.MeshConfig(
                            MeshAmoeba.CylindricalCoordSystem(
                                [0.0, 0.0, 0.0], [0.0, 0.0, 1.0]
                            ),
                            [zc_cyl]
                        ),
                        MeshAmoeba.OutputConfig(
                            "out", false, MeshAmoeba.CGNSOverwriteWriter(),
                            "o.cgns", false, false, false
                        )
                    )
                    pts_list = Vector{Float64}[]
                    for zi in range(0.0, 0.05; length = 4),
                        ri in range(0.08, 0.12; length = 4),
                        ti in range(-0.35, 0.35; length = 6)
                        push!(pts_list, [ri * cos(ti), ri * sin(ti), zi])
                    end
                    verts = reduce(hcat, pts_list)
                    tris = Matrix{Int}(undef, 3, div(size(verts, 2), 3))
                    for f in axes(tris, 2)
                        tris[:, f] .= (3 * f - 2, 3 * f - 1, 3 * f)
                    end
                    sc_cyl = MeshAmoebaGUI.SurfaceZoneCache(
                        "z", verts, copy(verts), tris, zeros(Int, 2, 0),
                        collect(1:size(verts, 2)), collect(1:size(verts, 2)),
                        [Dict{String, Any}(
                            "name" => "blade", "kind" => "wall",
                            "motion" => "deform", "tri_start" => 0,
                            "tri_count" => size(tris, 2)
                        )]
                    )
                    res_cyl = MeshAmoebaGUI._init_cylindrical_sector_cp(
                        cfg_t, [sc_cyl], [3, 3, 3], ["z"], ["blade"]
                    )
                    @test res_cyl !== nothing
                    cp_c, _, _ = res_cyl
                    degs_c = (2, 2, 2)
                    knots_c = (
                        MeshAmoeba.clamped_uniform_knots(3, 2),
                        MeshAmoeba.clamped_uniform_knots(3, 2),
                        MeshAmoeba.clamped_uniform_knots(3, 2)
                    )
                    blk_c = MeshAmoeba.BSplineFFD{3, Float64}(
                        "test_cyl_init", degs_c, knots_c, cp_c, ((0, 0), (0, 0), (0, 0))
                    )
                    sts_c = MeshAmoeba.classify_ffd_points(
                        blk_c, verts; curved_boundary_tol = 0.0
                    )[1]
                    @test all(==(:inside), sts_c)
                end

                # Upstream update marks downstream deform node outdated
                r_u2 = HTTP.post("$base/api/node/f3_a/update",
                    ["Content-Type" => "application/json"], "{}")
                j_u2 = JSON3.read(String(r_u2.body))
                @test j_u2["node_status"] == "ready"
                @test j_u2["node_statuses"]["dm_a"]["status"] == "outdated"

                # Remove merid_fast so only one 2D block binds SimpleEllipsoid_mesh under Schema v2.
                HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f2_a", "action" => "delete_block",
                        "block_index" => 1)))
                # Round 05: set_baseline_cps preserves bind
                j_b2_bz = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "node_id" => "f2_a", "action" => "create_block",
                        "name" => "merid_bs", "kind" => "meridional_2d", "dim" => 2,
                        "n_cp" => [4, 2], "degrees" => [3, 1]
                    ))).body))
                bz_blk = only([b for b in j_b2_bz["ffd_blocks"] if b["name"] == "merid_bs"])
                @test !haskey(bz_blk, "curve_type")
                @test j_b2_bz["can_undo"] == true

                # Multi-CP baseline edit via canonical set_baseline_cps action
                p0_1 = Float64.(bz_blk["cp_coords0"][1])
                p0_2 = Float64.(bz_blk["cp_coords0"][2])
                j_b2_mv = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "node_id" => "f2_a", "action" => "set_baseline_cps",
                        "block_index" => bz_blk["index"],
                        "updates" => [
                            Dict("cp_index" => 1, "position" =>
                                [p0_1[1] - 0.01, p0_1[2]]),
                            Dict("cp_index" => 2, "position" =>
                                [p0_2[1] - 0.01, p0_2[2]])
                        ]
                    ))).body))
                bz_after = only([b
                                 for b in j_b2_mv["ffd_blocks"] if b["name"] == "merid_bs"])
                @test bz_after["cp_coords0"][1][1] ≈ p0_1[1] - 0.01 atol = 1.0e-12

                # Node-scoped Undo reverts only the last CP move (keeps merid_bs block!)
                j_undo = JSON3.read(String(HTTP.post("$base/api/history/undo",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("node_id" => "f2_a"))).body))
                @test any(b -> b["name"] == "merid_bs", j_undo["ffd_blocks"])
                bz_undone = only([b
                                  for b in j_undo["ffd_blocks"] if b["name"] == "merid_bs"])
                @test bz_undone["cp_coords0"][1][1] ≈ p0_1[1] atol = 1.0e-12
                @test j_undo["can_redo"] == true

                # reinit_block resets baseline cleanly
                j_re = JSON3.read(String(HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "node_id" => "f3_a", "action" => "reinit_block",
                        "block_index" => cyl_blk["index"],
                        "nesting_mode" => "physical_additive"
                    ))).body))
                re_blk = only([b for b in j_re["ffd_blocks"] if b["name"] == "cyl_child_3d"])
                @test re_blk["nesting_mode"] == "physical_additive"

                # Multi-zone _seed_node_specs_from_config! maps each import_mesh to its zone.
                src_el = joinpath(tmp, "ellipsoid.cgns")
                cp(src_el, joinpath(tmp, "mz_a.cgns"); force = true)
                cp(src_el, joinpath(tmp, "mz_b.cgns"); force = true)
                mz_yml = joinpath(tmp, "mz_seed.yml")
                write(
                    mz_yml,
                    """
                    metadata:
                      name: mz_seed
                      schema_version: 2
                    mesh:
                      coordinate_system:
                        type: cylindrical
                        origin: [0.0, 0.0, 0.0]
                        axis: [0.0, 0.0, 1.0]
                      zones:
                        - name: ZA
                          cgns_zone: SimpleEllipsoid_mesh
                          reader: {type: cgns, path: mz_a.cgns, unit: m}
                          patches:
                            ellipsoid: {cgns_patch: ELLIPSOID_2D, kind: wall, motion: deform}
                            farfield: {cgns_patch: FARFIELD_2D, kind: boundary, motion: fixed}
                        - name: ZB
                          cgns_zone: SimpleEllipsoid_mesh
                          reader: {type: cgns, path: mz_b.cgns, unit: m}
                          patches:
                            ellipsoid: {cgns_patch: ELLIPSOID_2D, kind: wall, motion: deform}
                            farfield: {cgns_patch: FARFIELD_2D, kind: boundary, motion: fixed}
                    output:
                      directory: out
                      cgns_export: {enabled: false, mode: cgns_overwrite, filename: out.cgns}
                      vtk_export: {enabled: false, surface: false, volume: false}
                    ffd:
                      blocks:
                        - name: m2_nl
                          type: box
                          dim: 2
                          min: [-0.2, 0.0]
                          max: [0.2, 0.25]
                          n_cp: [3, 2]
                          degrees: [2, 1]
                          clamped_faces: [[1, 0], [0, 0]]
                          bind: {zones: [ZA, ZB]}
                        - name: b3_nl
                          type: box
                          dim: 3
                          parent: m2_nl
                          nesting_mode: param_space
                          min: [-0.15, -0.08, -0.08]
                          max: [0.15, 0.08, 0.08]
                          n_cp: [2, 2, 2]
                          degrees: [1, 1, 1]
                          clamped_faces: [[0, 0], [0, 0], [0, 0]]
                          bind: {patches: ["ZA:ellipsoid", "ZB:ellipsoid"]}
                    workflow:
                      version: 1
                      nodes:
                        - id: imp_1
                          type: import_mesh
                          position: {x: 0, y: 0}
                          data: {label: Import 1, nodeType: import_mesh}
                        - id: imp_2
                          type: import_mesh
                          position: {x: 0, y: 120}
                          data: {label: Import 2, nodeType: import_mesh}
                        - id: asm_1
                          type: mesh_assembly
                          position: {x: 240, y: 60}
                          data: {label: Assembly, nodeType: mesh_assembly}
                        - id: pm_1
                          type: patch_rename
                          position: {x: 480, y: 60}
                          data: {label: Patch Manager, nodeType: patch_rename}
                      edges:
                        - id: e1
                          source: imp_1
                          sourceHandle: mesh-out
                          target: asm_1
                          targetHandle: mesh-in
                          data: {portKind: mesh}
                        - id: e2
                          source: imp_2
                          sourceHandle: mesh-out
                          target: asm_1
                          targetHandle: mesh-in
                          data: {portKind: mesh}
                        - id: e3
                          source: asm_1
                          sourceHandle: mesh-out
                          target: pm_1
                          targetHandle: mesh-in
                          data: {portKind: mesh}
                    """
                )
                mz_st = MeshAmoebaGUI.GUIState()
                MeshAmoebaGUI.load_case!(mz_st, mz_yml)
                @test mz_st.node_records["imp_1"].spec["path"] !=
                      mz_st.node_records["imp_2"].spec["path"]
                @test basename(mz_st.node_records["imp_1"].spec["path"]) == "mz_a.cgns"
                @test basename(mz_st.node_records["imp_2"].spec["path"]) == "mz_b.cgns"
                @test mz_st.node_records["pm_1"].status == "ready"

                # Nonlinear F_2D^-1 world_space 3D CP drag gives < 1e-12 post-release jump
                mz_st.cp_deltas_2d[:, 3] .= (0.04, 0.05)
                mz_st.cp_deltas_2d[:, 6] .= (0.01, 0.07)
                MeshAmoebaGUI.eval_surface_and_constraints!(mz_st; run_preview = false)
                p0_nl = mz_st.session.ffd_tree.nodes[1].base_cp_flat[:, 5]
                d_world = [0.02, 0.03, -0.01]
                target_world = p0_nl .+ d_world
                MeshAmoebaGUI._apply_cp_delta_unlocked!(
                    mz_st, 5, d_world;
                    block_index = 2, eval_constraints = false,
                    run_preview = false, world_space = true
                )
                disp_cp5 = mz_st.cp_block_coords[2][5]
                @test sqrt(sum(abs2, disp_cp5 .- target_world)) < 1.0e-12

                # Round 07: 2D root-only guard on create_block and update_block
                @test_throws ArgumentError MeshAmoebaGUI.handle_ffd!(
                    mz_st,
                    Dict("action" => "create_block", "name" => "bad_m2",
                        "kind" => "meridional_2d", "dim" => 2,
                        "n_cp" => [3, 2], "degrees" => [2, 1],
                        "parent" => "b3")
                )
                @test_throws ArgumentError MeshAmoebaGUI.handle_ffd!(
                    mz_st,
                    Dict("action" => "update_block", "block_index" => 1,
                        "parent" => "b3")
                )

                # Round 07: insert_layer & delete_layer (B-spline 3D + Bezier 2D)
                b3_ncp0 = copy(mz_st.config.ffd.blocks[2].n_cp)
                MeshAmoebaGUI.handle_ffd!(
                    mz_st,
                    Dict("action" => "insert_layer", "block_index" => 2,
                        "axis" => 1, "span_index" => 1, "t" => 0.5)
                )
                @test mz_st.config.ffd.blocks[2].n_cp ==
                      [b3_ncp0[1] + 1, b3_ncp0[2], b3_ncp0[3]]
                MeshAmoebaGUI.handle_ffd!(
                    mz_st,
                    Dict("action" => "delete_layer", "block_index" => 2,
                        "axis" => 1, "layer_index" => 2)
                )
                @test mz_st.config.ffd.blocks[2].n_cp == b3_ncp0
                @test_throws ArgumentError MeshAmoebaGUI.handle_ffd!(
                    mz_st,
                    Dict("action" => "delete_layer", "block_index" => 2,
                        "axis" => 1, "layer_index" => 1)
                )

                # Round 07: transient WS preview_scale restores full deformation state losslessly
                mz_st.cp_deltas_2d[:, 3] .= (0.04, 0.05)
                d2_saved = copy(mz_st.cp_deltas_2d)
                d3_saved = copy(mz_st.cp_deltas)
                port_ps = 18096
                srv_ps = MeshAmoebaGUI.start_server(
                    mz_st; host = "127.0.0.1", port = port_ps, dist_dir = dist_dir
                )
                try
                    HTTP.WebSockets.open("ws://127.0.0.1:$port_ps/ws/deform") do ws
                        HTTP.WebSockets.send(
                            ws,
                            JSON3.write(Dict(
                                "type" => "preview_scale", "seq" => 99,
                                "scale" => 0.5, "run_preview" => false
                            ))
                        )
                        raw = HTTP.WebSockets.receive(ws)
                        @test raw isa Vector{UInt8}
                        m_ps, h_ps, _ = unpack_mag_frame(raw)
                        @test m_ps == 0x4D414731
                        @test h_ps["seq"] == 99
                    end
                    @test mz_st.cp_deltas_2d == d2_saved
                    @test mz_st.cp_deltas == d3_saved
                finally
                    close(srv_ps)
                end

                # Round 12/13: 2D B-spline insert/delete, container 3D bind
                _gui_test_progress(
                    1, 1, "Round 12/13 2D B-spline, container bind"
                )
                r12_st = MeshAmoebaGUI.GUIState()
                MeshAmoebaGUI.load_case!(r12_st, cfg_path)
                # 1. 2D B-spline create, axis-2 insert (4 -> 5), delete (5 -> 4), 2D container reject
                MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "create_block",
                        "name" => "bspline_2d",
                        "kind" => "meridional_2d",
                        "dim" => 2,
                        "n_cp" => [5, 4],
                        "degrees" => [3, 3]
                    )
                )
                b_bc = r12_st.config.ffd.blocks[end]
                @test b_bc.n_cp == [5, 4]
                @test b_bc.degrees == [3, 3]
                @test_throws ArgumentError MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "update_block",
                        "block_index" => length(r12_st.config.ffd.blocks),
                        "bind" => Dict("kind" => "container", "targets" => String[])
                    )
                )
                MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "insert_layer",
                        "block_index" => length(r12_st.config.ffd.blocks),
                        "axis" => 2,
                        "span_index" => 1,
                        "t" => 0.5
                    )
                )
                @test r12_st.config.ffd.blocks[end].n_cp == [5, 5]
                MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "delete_layer",
                        "block_index" => length(r12_st.config.ffd.blocks),
                        "axis" => 2,
                        "layer_index" => 3
                    )
                )
                @test r12_st.config.ffd.blocks[end].n_cp == [5, 4]
                # Verify boundary curves evaluate cleanly with 4 curves
                sd_bc = MeshAmoebaGUI.state_dict(r12_st)
                bc_entry = sd_bc["ffd_blocks"][end]
                @test length(bc_entry["boundary_curves"]) == 4

                # 2. Container-only 3D FFD create, serialize, and preserve across baseline CP move
                MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "create_block",
                        "name" => "parent_container",
                        "kind" => "box",
                        "dim" => 3,
                        "n_cp" => [2, 2, 2],
                        "degrees" => [1, 1, 1],
                        "bind" => Dict("kind" => "container", "targets" => String[])
                    )
                )
                co_idx = length(r12_st.config.ffd.blocks)
                @test r12_st.config.ffd.blocks[co_idx].bind.kind === :container
                @test MeshAmoebaGUI.state_dict(r12_st)["ffd_blocks"][co_idx]["bind"]["kind"] ==
                      "container"
                MeshAmoebaGUI.handle_ffd!(
                    r12_st,
                    Dict(
                        "action" => "set_baseline_cp",
                        "block_index" => co_idx,
                        "cp_index" => 1,
                        "position" => [
                            r12_st.config.ffd.blocks[co_idx].bmin[1] - 0.01,
                            r12_st.config.ffd.blocks[co_idx].bmin[2],
                            r12_st.config.ffd.blocks[co_idx].bmin[3]
                        ]
                    )
                )
                @test r12_st.config.ffd.blocks[co_idx].bind.kind === :container

                # 3. IDWarp post_smoothing round-trip & cp_deltas preservation
                r12_st.cp_deltas .= 0.0
                r12_st.cp_deltas_2d .= 0.0
                size(r12_st.cp_deltas, 2) >= 1 && (r12_st.cp_deltas[1, 1] = 0.002)
                size(r12_st.cp_deltas_2d, 2) >= 1 && (r12_st.cp_deltas_2d[2, 1] = 0.003)
                d3_r12 = copy(r12_st.cp_deltas)
                d2_r12 = copy(r12_st.cp_deltas_2d)
                r12_st.last_quality = [Dict{String, Any}("name" => "dummy")]
                @test length(r12_st.session.pipeline.surf_map!.flowpath_plans) ==
                      length(r12_st.config.mesh.zones)
                @test r12_st.cp_deltas == d3_r12
                @test r12_st.cp_deltas_2d == d2_r12

                # 4. Update IDWarp post_smoothing via config section preserves cp_deltas
                MeshAmoebaGUI.handle_config_sections!(
                    r12_st,
                    Dict(
                        "section" => "idwarp",
                        "data" => Dict(
                            "post_smoothing" => Dict(
                            "enabled" => true,
                            "target_scaled_jacobian" => 0.10,
                            "bl_weight" => 1.0,
                            "untangle_weight" => 100.0,
                            "grad_tol" => 1.0e-8,
                            "max_newton_iter" => 50
                        )
                        )
                    )
                )
                @test r12_st.config.idwarp.post_smoothing.enabled == true
                @test MeshAmoebaGUI.state_dict(r12_st)["idwarp"]["post_smoothing"]["enabled"] ==
                      true
                @test r12_st.session.post_smoothing_options.enabled == true
                @test r12_st.cp_deltas == d3_r12
                @test r12_st.cp_deltas_2d == d2_r12
                MeshAmoebaGUI.handle_config_sections!(
                    r12_st,
                    Dict(
                        "section" => "idwarp",
                        "data" => Dict(
                            "post_smoothing" => Dict("enabled" => false)
                        )
                    )
                )
                @test r12_st.session.post_smoothing_options.enabled == false

                # 5. Round 14: n_negative_jacobian serialized & set_role preserves deformed preview
                q_r14 = MeshAmoebaGUI.run_volume_quality!(r12_st)
                @test !isempty(q_r14)
                for qz in q_r14
                    @test haskey(qz, "n_negative_jacobian")
                    @test qz["n_negative_jacobian"] isa Int
                    @test qz["n_negative_jacobian"] >= 0
                end
                constrained_p = Set{String}(
                    pn for cc in r12_st.config.constraints for pn in cc.surface_patches
                )
                r14_pidx = findfirst(
                    p -> !(p.name in constrained_p), r12_st.config.mesh.zones[1].patches
                )
                r14_pidx = r14_pidx === nothing ? 1 : r14_pidx
                r14_patch = r12_st.config.mesh.zones[1].patches[r14_pidx].name
                r14_old_kind = r12_st.config.mesh.zones[1].patches[r14_pidx].kind
                r14_old_motion = r12_st.config.mesh.zones[1].patches[r14_pidx].motion
                r14_new_kind = !(r14_patch in constrained_p) ? "internal" : "boundary"
                r14_new_motion = "free"
                d3_r14 = copy(r12_st.cp_deltas)
                d2_r14 = copy(r12_st.cp_deltas_2d)
                verts_before_r14 = copy(r12_st.surfaces[1].verts)
                MeshAmoebaGUI.handle_mesh_patches!(
                    r12_st,
                    Dict(
                        "zone_index" => 1,
                        "action" => "set_bc",
                        "patch_names" => [r14_patch],
                        "kind" => r14_new_kind,
                        "motion" => r14_new_motion
                    )
                )
                @test r12_st.config.mesh.zones[1].patches[r14_pidx].kind ===
                      Symbol(r14_new_kind)
                @test r12_st.config.mesh.zones[1].patches[r14_pidx].motion ===
                      Symbol(r14_new_motion)
                @test r12_st.cp_deltas == d3_r14
                @test r12_st.cp_deltas_2d == d2_r14
                @test length(r12_st.session.pipeline.surf_map!.flowpath_plans) ==
                      length(r12_st.config.mesh.zones)
                if any(!iszero, d3_r14) || any(!iszero, d2_r14)
                    @test r12_st.surfaces[1].verts != r12_st.surfaces[1].verts0 ||
                          verts_before_r14 == r12_st.surfaces[1].verts0
                end
                MeshAmoebaGUI.handle_mesh_patches!(
                    r12_st,
                    Dict(
                        "zone_index" => 1,
                        "action" => "set_bc",
                        "patch_names" => [r14_patch],
                        "kind" => string(r14_old_kind),
                        "motion" => string(r14_old_motion)
                    )
                )

                # 6. Round 15: IDWarp config section mutation inside deform_mesh node preserves CP deltas
                if isempty(r12_st.node_records)
                    st_wf = MeshAmoebaGUI.synthesize_workflow_from_state(r12_st)
                    r12_st.workflow = deepcopy(st_wf)
                    MeshAmoebaGUI._seed_node_specs_from_config!(r12_st)
                end
                dm_nid = first(
                    k for (k, v) in r12_st.node_records if v.kind == "deform_mesh"
                )
                d3_r15 = copy(r12_st.cp_deltas)
                d2_r15 = copy(r12_st.cp_deltas_2d)
                r_iw_sec = MeshAmoebaGUI.handle_node_action!(
                    r12_st,
                    dm_nid,
                    Dict(
                        "section" => "idwarp",
                        "data" => Dict(
                            "rotation_extractor" => "rodrigues",
                            "a_exp" => 3.0,
                            "b_exp" => 5.0,
                            "alpha" => 0.25,
                            "l_def_factor" => 1.0,
                            "leaf_size" => 16,
                            "error_tol" => 0.05,
                            "pushup_mode" => "area_weighted",
                            "n_chunks" => 0
                        )
                    )
                )
                @test r_iw_sec["idwarp"]["rotation_extractor"] == "rodrigues"
                @test r12_st.config.idwarp.rotation_extractor === :rodrigues
                @test r12_st.cp_deltas == d3_r15
                @test r12_st.cp_deltas_2d == d2_r15
                MeshAmoebaGUI.handle_node_action!(
                    r12_st,
                    dm_nid,
                    Dict(
                        "section" => "idwarp",
                        "data" => Dict(
                            "rotation_extractor" => "procrustes",
                            "a_exp" => 3.0,
                            "b_exp" => 5.0,
                            "alpha" => 0.25,
                            "l_def_factor" => 1.0,
                            "leaf_size" => 16,
                            "error_tol" => 0.05,
                            "pushup_mode" => "area_weighted",
                            "n_chunks" => 0
                        )
                    )
                )
                @test r12_st.config.idwarp.rotation_extractor === :procrustes
            finally
                close(server)
            end
        end
    end

    @testset "Round 30: Export Reuses Solved Volume & Preserves State Across Config Edits" begin
        _gui_test_progress(
            13, 14, "Export reuses solved volume & preserves state across config edits"
        )
        mktempdir() do tmp
            cfg_path = _write_synth_cube_case(tmp)
            st = GUIState()
            load_case!(st, cfg_path)
            sock = listen(IPv4("127.0.0.1"), 0)
            _, port_u = getsockname(sock)
            close(sock)
            port = Int(port_u)
            server = MeshAmoebaGUI.start_server(
                st; host = "127.0.0.1", port = port, dist_dir = tmp
            )
            base = "http://127.0.0.1:$port"
            try
                # 1. Run Volume -> Export reuses solved coords bit-for-bit without re-solving
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(
                        ws,
                        JSON3.write(
                            Dict("type" => "set_alpha", "seq" => 1, "alpha" => [0.4])
                        )
                    )
                    HTTP.WebSockets.receive(ws)
                end
                @test !st.volume_solved
                r_vol = HTTP.post("$base/api/volume/run", [], "{}")
                @test JSON3.read(String(r_vol.body))["ok"] == true
                @test st.volume_solved == true
                @test st.volume_stale == false
                solved_coords = copy(st.session.mesh.zones[1].coords)
                @test maximum(
                    abs, solved_coords .- st.session.pipeline.zones[1].X_vol0
                ) > 1.0e-4

                # Inject a sentinel perturbation on one interior vertex to prove /api/export
                # writes in-memory solved coordinates directly instead of re-solving.
                orig_sent = solved_coords[1, 1]
                st.session.mesh.zones[1].coords[1, 1] = orig_sent + 1.234e-6
                sent_coords = copy(st.session.mesh.zones[1].coords)
                out_dir_1 = joinpath(tmp, "exp_reused")
                r_exp1 = HTTP.post(
                    "$base/api/export",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("output_dir" => out_dir_1))
                )
                e1 = JSON3.read(String(r_exp1.body))
                @test e1["ok"] == true
                @test e1["reused_volume"] == true
                @test length(e1["files"]) == 1
                m1 = read_mesh(CGNSReader(), e1["files"][1]; check_conformal = false)
                @test maximum(abs, m1.zones[1].coords .- sent_coords) == 0.0
                # Restore clean solved coordinate
                st.session.mesh.zones[1].coords[1, 1] = orig_sent
                MeshAmoebaGUI._sync_surfaces_from_volume!(st)

                # 1b. WS preview_scale(0.5), preview_scale(1.0), and eval_preview must NEVER
                #     corrupt st.surfaces, st.cp_coords, or st.volume_solved.
                solved_surf_pre = copy(st.surfaces[1].verts)
                solved_cps_pre = deepcopy(st.cp_coords)
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(
                        ws,
                        JSON3.write(
                            Dict("type" => "preview_scale", "seq" => 10, "scale" => 0.5)
                        )
                    )
                    raw_sc = HTTP.WebSockets.receive(ws)
                    mg_sc, hd_sc, _ = unpack_mag_frame(Vector{UInt8}(raw_sc))
                    @test mg_sc == 0x4D414731
                    @test hd_sc["seq"] == 10
                    @test st.volume_solved == true
                    @test st.volume_stale == false
                    @test maximum(abs, st.surfaces[1].verts .- solved_surf_pre) == 0.0
                    @test st.cp_coords == solved_cps_pre

                    HTTP.WebSockets.send(
                        ws,
                        JSON3.write(
                            Dict("type" => "preview_scale", "seq" => 11, "scale" => 1.0)
                        )
                    )
                    HTTP.WebSockets.receive(ws)
                    @test st.volume_solved == true
                    @test st.volume_stale == false
                    @test maximum(abs, st.surfaces[1].verts .- solved_surf_pre) == 0.0

                    HTTP.WebSockets.send(
                        ws,
                        JSON3.write(Dict("type" => "eval_preview", "seq" => 12))
                    )
                    HTTP.WebSockets.receive(ws)
                    @test st.volume_solved == true
                    @test st.volume_stale == false
                    @test maximum(abs, st.surfaces[1].verts .- solved_surf_pre) == 0.0
                end

                # 1c. Turning preview_idwarp OFF and then exporting must reuse solved volume
                #     AND re-sync st.surfaces back to the exported Stage-2 mesh.
                r_prev_off = HTTP.post(
                    "$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => false))
                )
                @test JSON3.read(String(r_prev_off.body))["preview_idwarp"] == false
                out_dir_1c = joinpath(tmp, "exp_prev_off")
                r_exp1c = HTTP.post(
                    "$base/api/export",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("output_dir" => out_dir_1c))
                )
                e1c = JSON3.read(String(r_exp1c.body))
                @test e1c["reused_volume"] == true
                @test maximum(abs, st.surfaces[1].verts .- solved_surf_pre) == 0.0
                r_prev_on = HTTP.post(
                    "$base/api/idwarp/preview",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("enabled" => true))
                )
                @test JSON3.read(String(r_prev_on.body))["preview_idwarp"] == true

                # 2. Non-invalidating config edits (output & metadata) preserve solved volume
                #    coordinates, surface cache, quality, and volume_solved flag.
                solved_surf = copy(st.surfaces[1].verts)
                r_out = HTTP.post(
                    "$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(
                        Dict(
                        "section" => "output",
                        "data" => Dict(
                            "directory" => joinpath(tmp, "exp_cfg"),
                            "cgns_export" => true,
                            "cgns_filename" => "after_out.cgns",
                            "vtk_export" => false,
                            "vtk_surface" => true,
                            "vtk_volume" => false
                        )
                    )
                    )
                )
                @test JSON3.read(String(r_out.body))["ok"] == true
                @test st.volume_solved == true
                @test st.volume_stale == false
                @test maximum(abs, st.session.mesh.zones[1].coords .- solved_coords) == 0.0
                @test maximum(abs, st.surfaces[1].verts .- solved_surf) == 0.0

                r_meta = HTTP.post(
                    "$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(
                        Dict(
                        "section" => "metadata",
                        "data" => Dict("name" => "gui_smoke_v2", "description" => "ok")
                    )
                    )
                )
                @test JSON3.read(String(r_meta.body))["ok"] == true
                @test st.volume_solved == true
                @test st.volume_stale == false
                @test maximum(abs, st.session.mesh.zones[1].coords .- solved_coords) == 0.0

                out_dir_2 = joinpath(tmp, "exp_after_cfg")
                r_exp2 = HTTP.post(
                    "$base/api/export",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("output_dir" => out_dir_2))
                )
                e2 = JSON3.read(String(r_exp2.body))
                @test e2["ok"] == true
                @test e2["reused_volume"] == true
                m2 = read_mesh(CGNSReader(), e2["files"][1]; check_conformal = false)
                @test maximum(abs, m2.zones[1].coords .- solved_coords) == 0.0

                # 3. Mutating alpha or idwarp invalidates volume_solved; /api/export then solves,
                #    syncs surfaces & quality, and writes the updated deformed mesh.
                HTTP.WebSockets.open("ws://127.0.0.1:$port/ws/deform") do ws
                    HTTP.WebSockets.send(
                        ws,
                        JSON3.write(
                            Dict("type" => "set_alpha", "seq" => 2, "alpha" => [0.8])
                        )
                    )
                    HTTP.WebSockets.receive(ws)
                end
                @test st.volume_solved == false
                @test st.volume_stale == true
                out_dir_3 = joinpath(tmp, "exp_stale_alpha")
                r_exp3 = HTTP.post(
                    "$base/api/export",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("output_dir" => out_dir_3))
                )
                e3 = JSON3.read(String(r_exp3.body))
                @test e3["ok"] == true
                @test e3["reused_volume"] == false
                @test st.volume_solved == true
                @test st.volume_stale == false
                @test length(e3["quality"]) == 1
                new_coords = copy(st.session.mesh.zones[1].coords)
                @test maximum(abs, new_coords .- solved_coords) > 1.0e-4
                m3 = read_mesh(CGNSReader(), e3["files"][1]; check_conformal = false)
                @test maximum(abs, m3.zones[1].coords .- new_coords) == 0.0
                @test maximum(
                    abs,
                    st.surfaces[1].verts .- new_coords[:, st.surfaces[1].vol_indices]
                ) == 0.0

                # idwarp section edit also marks volume_solved = false, volume_stale = true
                r_iw = HTTP.post(
                    "$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(
                        Dict(
                        "section" => "idwarp",
                        "data" => Dict(
                            "rotation_extractor" => "procrustes",
                            "a_exp" => 3.0,
                            "b_exp" => 5.0,
                            "alpha" => 0.25,
                            "l_def_factor" => 1.0,
                            "leaf_size" => 16,
                            "error_tol" => 0.05,
                            "pushup_mode" => "area_weighted",
                            "n_chunks" => 1,
                            "post_smoothing" => Dict(
                                "enabled" => true,
                                "target_scaled_jacobian" => 0.1,
                                "bl_weight" => 1.0,
                                "untangle_weight" => 100.0,
                                "grad_tol" => 1.0e-8,
                                "max_newton_iter" => 50
                            )
                        )
                    )
                    )
                )
                @test JSON3.read(String(r_iw.body))["ok"] == true
                @test st.volume_solved == false
                @test st.volume_stale == true
                @test st.session.post_smoothing_options.enabled == true

                # 4. Transformed mesh: /api/export writes zero *_transformed.cgns files, and
                #    _rebuild_session_with_coords! preserves post_smoothing_options & plans.
                tx_coords = [copy(s.X_vol0) for s in st.session.pipeline.zones]
                tx_coords[1][1, :] .+= 0.05
                st.zone_transformed[1] = true
                st.baseline_coords = [copy(tx_coords[1])]
                MeshAmoebaGUI._rebuild_session_with_coords!(st, tx_coords)
                @test st.session.post_smoothing_options.enabled == true
                @test st.session.post_smoothing_plans[1] !== nothing
                @test st.volume_solved == false

                r_vol_tx = HTTP.post("$base/api/volume/run", [], "{}")
                @test JSON3.read(String(r_vol_tx.body))["ok"] == true
                @test st.volume_solved == true
                tx_solved = copy(st.session.mesh.zones[1].coords)
                out_dir_4 = joinpath(tmp, "exp_transformed")
                r_exp4 = HTTP.post(
                    "$base/api/export",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("output_dir" => out_dir_4))
                )
                e4 = JSON3.read(String(r_exp4.body))
                @test e4["ok"] == true
                @test e4["reused_volume"] == true
                @test length(e4["files"]) == 1
                @test !any(f -> occursin("_transformed", f), readdir(out_dir_4))
                m4 = read_mesh(CGNSReader(), e4["files"][1]; check_conformal = false)
                @test maximum(abs, m4.zones[1].coords .- tx_solved) == 0.0
            finally
                close(server)
            end
        end
    end

    @testset "Round 30b: Multi-Branch Patch Manager Seeding & Upstream Error Propagation" begin
        _gui_test_progress(
            14, 14, "Multi-branch Patch Manager seeding & upstream error propagation"
        )
        mktempdir() do tmp
            src_cgns = normpath(
                joinpath(
                @__DIR__, "..", "..", "..", "..", "examples", "SimpleEllipsoid",
                "meshes", "SimpleEllipsoid_mesh.cgns"
            )
            )
            z1_cgns = joinpath(tmp, "zone1.cgns")
            z2_cgns = joinpath(tmp, "zone2.cgns")
            cp(src_cgns, z1_cgns; force = true)
            cp(src_cgns, z2_cgns; force = true)
            cfg_path = joinpath(tmp, "multi_branch.yml")
            write(
                cfg_path,
                """
                metadata:
                  name: multi_branch_pm
                  schema_version: 2
                mesh:
                  zones:
                    - name: Z1
                      cgns_zone: SimpleEllipsoid_mesh
                      reader: { type: cgns, path: zone1.cgns, unit: m }
                      patches:
                        Z1_Body:
                          cgns_atoms:
                            - include: [ELLIPSOID_2D]
                          kind: boundary
                          motion: fixed
                        Z1_Far:
                          cgns_atoms:
                            - include: [FARFIELD_2D]
                          kind: boundary
                          motion: fixed
                    - name: Z2
                      cgns_zone: SimpleEllipsoid_mesh
                      reader: { type: cgns, path: zone2.cgns, unit: m }
                      patches:
                        Z2_All:
                          cgns_atoms:
                            - include: [ELLIPSOID_2D]
                            - include: [FARFIELD_2D]
                          kind: boundary
                          motion: fixed
                output:
                  directory: out
                  cgns_export: { enabled: false }
                  vtk_export: { enabled: false }
                workflow:
                  version: 1
                  edge_style: bezier
                  nodes:
                    - id: import_mesh_1
                      type: import_mesh
                      position: { x: 0, y: 0 }
                      data: { label: Import Z1, nodeType: import_mesh, phase: 3A }
                    - id: import_mesh_2
                      type: import_mesh
                      position: { x: 0, y: 120 }
                      data: { label: Import Z2, nodeType: import_mesh, phase: 3A }
                    - id: patch_rename_1
                      type: patch_rename
                      position: { x: 200, y: 0 }
                      data: { label: Patch Manager 1, nodeType: patch_rename, phase: 3A }
                    - id: patch_rename_2
                      type: patch_rename
                      position: { x: 200, y: 120 }
                      data: { label: Patch Manager 2, nodeType: patch_rename, phase: 3A }
                    - id: mesh_assembly_1
                      type: mesh_assembly
                      position: { x: 420, y: 60 }
                      data: { label: Mesh Assembly, nodeType: mesh_assembly, phase: 3A }
                  edges:
                    - id: e1
                      source: import_mesh_1
                      sourceHandle: mesh-out
                      target: patch_rename_1
                      targetHandle: mesh-in
                      data: { portKind: mesh }
                    - id: e2
                      source: import_mesh_2
                      sourceHandle: mesh-out
                      target: patch_rename_2
                      targetHandle: mesh-in
                      data: { portKind: mesh }
                    - id: e3
                      source: patch_rename_1
                      sourceHandle: mesh-out
                      target: mesh_assembly_1
                      targetHandle: mesh-in
                      data: { portKind: mesh }
                    - id: e4
                      source: patch_rename_2
                      sourceHandle: mesh-out
                      target: mesh_assembly_1
                      targetHandle: mesh-in
                      data: { portKind: mesh }
                """
            )
            st = GUIState()
            load_case!(st, cfg_path)
            @test st.node_records["patch_rename_1"].status == "ready"
            @test st.node_records["patch_rename_2"].status == "ready"
            @test st.node_records["mesh_assembly_1"].status == "ready"
            @test st.node_records["mesh_assembly_1"].status_message == "2 zone(s) assembled"
            pm1_spec = st.node_records["patch_rename_1"].spec
            pm2_spec = st.node_records["patch_rename_2"].spec
            @test collect(keys(pm1_spec["loaded_patches"])) == ["1"]
            @test collect(keys(pm2_spec["loaded_patches"])) == ["1"]
            @test sort!(
                String[p["name"] for p in pm1_spec["loaded_patches"]["1"]]
            ) == ["Z1_Body", "Z1_Far"]
            @test String[p["name"] for p in pm2_spec["loaded_patches"]["1"]] == ["Z2_All"]
            @test haskey(pm2_spec["loaded_patches_by_name"], "Z2")

            d2 = update_node!(st, "patch_rename_2")
            @test d2["node_status"] == "ready"
            @test d2["zones"][1]["name"] == "Z2"
            @test String[p["name"] for p in d2["zones"][1]["patches"]] == ["Z2_All"]

            # Intentional error on branch 2 must propagate to mesh_assembly_1
            st.node_records["patch_rename_2"].spec["loaded_patches_by_name"]["Z2"] = Any[
                Dict{String, Any}(
                "name" => "Broken",
                "kind" => "boundary",
                "motion" => "fixed",
                "partner" => "",
                "cgns_atoms" => Dict{String, Any}[
                    Dict{String, Any}(
                    "include" => String["MISSING_RAW_PATCH"],
                    "exclude" => String[]
                )
                ]
            )
            ]
            d_bad = update_node!(st, "patch_rename_2")
            @test d_bad["node_status"] == "error"
            @test occursin("MISSING_RAW_PATCH", d_bad["status_message"])
            d_asm = update_node!(st, "mesh_assembly_1")
            @test d_asm["node_status"] == "error"
            @test occursin("Patch Manager 2", d_asm["status_message"])
            @test occursin("MISSING_RAW_PATCH", d_asm["status_message"])
        end
    end

    @testset "Baseline Quality Warning, Explicit Repair & wall_patches" begin
        mktempdir() do tmp
            src_cgns = normpath(
                joinpath(@__DIR__, "..", "..", "..", "..", "examples",
                "SimpleEllipsoid", "meshes", "SimpleEllipsoid_mesh.cgns")
            )
            m = read_mesh(CGNSReader(), src_cgns)
            z = m.zones[1]
            nv = n_nodes(z)
            is_bnd = falses(nv)
            for (_, p) in z.patches
                for v in p.face_nodes
                    1 <= v <= nv && (is_bnd[v] = true)
                end
            end
            # Pick one strictly interior vertex adjacent to a cell and invert it cleanly
            # by moving it just past the centroid of its first incident cell's opposite face.
            bad_v = 0
            for c in 1:n_cells(z)
                cv = cell_vertices(z, c)
                int_vs = [v for v in cv if !is_bnd[v]]
                if !isempty(int_vs) && length(cv) == 4
                    v0 = int_vs[1]
                    others = [v for v in cv if v != v0]
                    fc = sum(z.coords[:, w] for w in others) / length(others)
                    vec = fc - z.coords[:, v0]
                    z.coords[:, v0] = fc + 0.05 .* vec
                    bad_v = v0
                    break
                end
            end
            if bad_v == 0
                for c in 1:n_cells(z)
                    cv = cell_vertices(z, c)
                    int_vs = [v for v in cv if !is_bnd[v]]
                    if !isempty(int_vs)
                        v0 = int_vs[1]
                        others = [v for v in cv if v != v0]
                        fc = sum(z.coords[:, w] for w in others) / length(others)
                        z.coords[:, v0] = fc + 0.05 .* (fc - z.coords[:, v0])
                        bad_v = v0
                        break
                    end
                end
            end
            @test bad_v > 0
            q_bad = compute_zone_quality(z)
            @test q_bad.n_inverted > 0 || q_bad.n_negative_jacobian > 0

            bad_cgns = joinpath(tmp, "bad_baseline.cgns")
            write_mesh(CGNSOverwriteWriter(), bad_cgns, m; src_path = src_cgns)

            st = GUIState()
            st.workflow = Dict{String, Any}(
                "version" => 1,
                "edge_style" => "bezier",
                "nodes" => Any[
                    Dict{String, Any}(
                        "id" => "import_1",
                        "type" => "import_mesh",
                        "position" => Dict("x" => 0, "y" => 0),
                        "data" => Dict{String, Any}(
                            "label" => "Import",
                            "nodeType" => "import_mesh",
                            "phase" => "3A",
                            "spec" => Dict{String, Any}(
                                "path" => bad_cgns,
                                "unit" => "m"
                            )
                        )
                    ),
                    Dict{String, Any}(
                        "id" => "deform_1",
                        "type" => "deform_mesh",
                        "position" => Dict("x" => 300, "y" => 0),
                        "data" => Dict{String, Any}(
                            "label" => "Deform",
                            "nodeType" => "deform_mesh",
                            "phase" => "3A",
                            "spec" => Dict{String, Any}()
                        )
                    )
                ],
                "edges" => Any[
                    Dict{String, Any}(
                    "id" => "e1",
                    "source" => "import_1",
                    "sourceHandle" => "mesh-out",
                    "target" => "deform_1",
                    "targetHandle" => "mesh-in",
                    "data" => Dict{String, Any}("portKind" => "mesh")
                )
                ]
            )
            d_warn = update_node!(st, "import_1")
            @test d_warn["node_status"] == "warning"
            bq0 = d_warn["zones"][1]["baseline_quality"]
            @test bq0["has_invalid_cells"] == true
            @test (bq0["n_inverted"] > 0 || bq0["n_negative_jacobian"] > 0)
            @test d_warn["zones"][1]["n_cells"] == n_cells(z)
            @test d_warn["zones"][1]["n_nodes"] == n_nodes(z)

            # Capture original boundary coordinates before explicit repair.
            orig_bnd = Dict{Int, Vector{Float64}}()
            for v in 1:nv
                is_bnd[v] && (orig_bnd[v] = copy(z.coords[:, v]))
            end

            d_rep = MeshAmoebaGUI.handle_node_action!(
                st, "import_1", Dict{String, Any}("action" => "repair_baseline")
            )
            @test d_rep["node_status"] == "ready"
            bq1 = d_rep["zones"][1]["baseline_quality"]
            @test bq1["has_invalid_cells"] == false
            @test bq1["n_inverted"] == 0
            @test bq1["n_negative_jacobian"] == 0
            rr = d_rep["zones"][1]["repair_report"]
            @test rr !== nothing
            @test rr["n_moved"] >= 1
            @test rr["n_bad_after"] == 0

            # Verify boundary vertices strictly unchanged after repair.
            rep_coords = st.node_records["import_1"].stage_baseline_coords[1]
            for (v, xyz) in orig_bnd
                @test rep_coords[:, v] == xyz
            end

            # Verify repaired coords propagate cleanly into deform_mesh with post-smoothing enabled
            # and legacy wall_patches is rejected by Schema v2.
            d_def = update_node!(st, "deform_1")
            @test d_def["node_status"] == "ready"
            d_iw = MeshAmoebaGUI.handle_config_sections!(
                st,
                Dict{String, Any}(
                    "section" => "idwarp",
                    "data" => Dict{String, Any}(
                        "rotation_extractor" => "procrustes",
                        "post_smoothing" => Dict{String, Any}(
                            "enabled" => true
                        )
                    )
                )
            )
            @test d_iw["idwarp"]["post_smoothing"]["enabled"] == true
            @test !haskey(d_iw["idwarp"]["post_smoothing"], "wall_patches")
            @test st.session.post_smoothing_plans[1] !== nothing
            @test st.baseline_quality[1]["has_invalid_cells"] == false
            @test_throws ConfigError MeshAmoebaGUI.handle_config_sections!(
                st,
                Dict{String, Any}(
                    "section" => "idwarp",
                    "data" => Dict{String, Any}(
                        "post_smoothing" => Dict{String, Any}(
                        "enabled" => true,
                        "wall_patches" => String["ELLIPSOID_2D"]
                    )
                    )
                )
            )
        end
    end

    @testset "Sprint 10 UI-1 Target Bounds & UI-8 /api/ffd/coverage Endpoint" begin
        mktempdir() do tmp
            cfg_path = joinpath(tmp, "ui1_ui8.yml")
            mesh_src = normpath(
                joinpath(@__DIR__, "..", "..", "..", "..", "examples", "SimpleEllipsoid",
                "meshes", "SimpleEllipsoid_mesh.cgns")
            )
            cp(mesh_src, joinpath(tmp, "SimpleEllipsoid_mesh.cgns"); force = true)
            write(
                cfg_path,
                """
                metadata: { name: ui1_ui8, schema_version: 2 }
                mesh:
                  name: SimpleEllipsoid_mesh
                  cgns_zone: SimpleEllipsoid_mesh
                  reader: { type: cgns, path: SimpleEllipsoid_mesh.cgns, unit: m }
                  patches:
                    ELLIPSOID_2D: { kind: wall, motion: deform }
                    FARFIELD_2D: { kind: boundary, motion: fixed }
                """
            )
            st = GUIState()
            load_case!(st, cfg_path)
            st.config = st.config
            # Compute target patch bbox directly for comparison.
            sc = st.surfaces[1]
            pm_e = only(filter(p -> p["name"] == "ELLIPSOID_2D", sc.patches))
            t0, tc = Int(pm_e["tri_start"]), Int(pm_e["tri_count"])
            e_min = fill(Inf, 3)
            e_max = fill(-Inf, 3)
            for ti in (t0 + 1):(t0 + tc), c in 1:3

                vi = sc.tris[c, ti]
                for d in 1:3
                    e_min[d] = min(e_min[d], sc.verts0[d, vi])
                    e_max[d] = max(e_max[d], sc.verts0[d, vi])
                end
            end

            # UI-1: bind: patches fits target tightly (+5% pad), not full farfield.
            r_fit = MeshAmoebaGUI.handle_http_request(
                st,
                HTTP.Request(
                    "POST", "/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "create_block",
                        "name" => "fit_ell",
                        "kind" => "box",
                        "dim" => 3,
                        "n_cp" => [2, 3, 2],
                        "degrees" => [1, 2, 1],
                        "bind" => Dict("kind" => "patches", "targets" => ["ELLIPSOID_2D"])
                    ))
                )
            )
            @test r_fit.status == 200
            j_fit = JSON3.read(String(r_fit.body))
            b1 = j_fit["ffd_blocks"][1]
            span_x = e_max[1] - e_min[1]
            @test b1["bmin"][1] ≈ e_min[1] - 0.05 * span_x atol = 1.0e-8
            @test b1["bmax"][1] ≈ e_max[1] + 0.05 * span_x atol = 1.0e-8

            # UI-1: bind: container uses +12% padding over deforming patches.
            r_ctr = MeshAmoebaGUI.handle_http_request(
                st,
                HTTP.Request(
                    "POST", "/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "create_block",
                        "name" => "ctr_ell",
                        "kind" => "box",
                        "dim" => 3,
                        "n_cp" => [2, 2, 2],
                        "degrees" => [1, 1, 1],
                        "bind" => Dict("kind" => "container", "targets" => String[])
                    ))
                )
            )
            @test r_ctr.status == 200
            b2 = JSON3.read(String(r_ctr.body))["ffd_blocks"][2]
            @test b2["bmin"][1] ≈ e_min[1] - 0.12 * span_x atol = 1.0e-8
            @test b2["bmax"][1] ≈ e_max[1] + 0.12 * span_x atol = 1.0e-8

            # UI-1: explicit unknown patch target throws HTTP 400.
            r_bad = MeshAmoebaGUI.handle_http_request(
                st,
                HTTP.Request(
                    "POST", "/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "create_block",
                        "name" => "bad_tgt",
                        "kind" => "box",
                        "dim" => 3,
                        "n_cp" => [2, 2, 2],
                        "degrees" => [1, 1, 1],
                        "bind" => Dict("kind" => "patches", "targets" => ["NON_EXISTENT"])
                    ))
                )
            )
            @test r_bad.status == 400

            # UI-8: full coverage returns all inside, zero invalid.
            r_cov1 = MeshAmoebaGUI.handle_http_request(
                st, HTTP.Request("GET", "/api/ffd/coverage?block_index=1")
            )
            @test r_cov1.status == 200
            j_cov1 = JSON3.read(String(r_cov1.body))
            @test j_cov1["ok"] == true
            @test j_cov1["is_affine"] == true
            @test j_cov1["counts"]["inside"] > 0
            @test j_cov1["counts"]["outside_clamped"] == 0
            @test j_cov1["counts"]["outside_invalid"] == 0

            # UI-8: reset case so fit_ell does not mask cut_bad during build_session validation.
            load_case!(st, cfg_path)
            mid_x = 0.5 * (e_min[1] + e_max[1])
            r_cut_bad = MeshAmoebaGUI.handle_http_request(
                st,
                HTTP.Request(
                    "POST", "/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "create_block",
                        "name" => "cut_bad",
                        "kind" => "box",
                        "dim" => 3,
                        "bmin" => [e_min[1] - 0.1, e_min[2] - 0.1, e_min[3] - 0.1],
                        "bmax" => [mid_x, e_max[2] + 0.1, e_max[3] + 0.1],
                        "n_cp" => [4, 2, 2],
                        "degrees" => [3, 1, 1],
                        "clamped_faces" => [[0, 0], [0, 0], [0, 0]],
                        "bind" => Dict("kind" => "patches", "targets" => ["ELLIPSOID_2D"])
                    ))
                )
            )
            # Build fails validation because build_session enforces Core-2 clamped cuts.
            @test r_cut_bad.status == 400
            # Direct compute_ffd_coverage on a valid clamped cut verifies outside_clamped > 0.
            r_cut_ok = MeshAmoebaGUI.handle_http_request(
                st,
                HTTP.Request(
                    "POST", "/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict(
                        "action" => "create_block",
                        "name" => "cut_ok",
                        "kind" => "box",
                        "dim" => 3,
                        "bmin" => [e_min[1] - 0.1, e_min[2] - 0.1, e_min[3] - 0.1],
                        "bmax" => [mid_x, e_max[2] + 0.1, e_max[3] + 0.1],
                        "n_cp" => [4, 2, 2],
                        "degrees" => [3, 1, 1],
                        "clamped_faces" => [[0, 2], [0, 0], [0, 0]],
                        "bind" => Dict("kind" => "patches", "targets" => ["ELLIPSOID_2D"])
                    ))
                )
            )
            @test r_cut_ok.status == 200
            r_cov_ok = MeshAmoebaGUI.handle_http_request(
                st, HTTP.Request("GET", "/api/ffd/coverage?block_index=1")
            )
            @test r_cov_ok.status == 200
            j_cov_ok = JSON3.read(String(r_cov_ok.body))
            @test j_cov_ok["counts"]["inside"] > 0
            @test j_cov_ok["counts"]["outside_clamped"] > 0
            @test j_cov_ok["counts"]["outside_invalid"] == 0
            @test any(==(1), j_cov_ok["zones"][1]["vertex_status"])
            @test any(==(2), j_cov_ok["zones"][1]["vertex_status"])
            @test any(==(0), j_cov_ok["zones"][1]["vertex_status"])

            # Direct coverage check on an unclamped cut verifies status 3 & overflow_faces == ["+i"].
            bad_blk = FFDBlockConfig(
                "cut_unclamped", :box, 3,
                [e_min[1] - 0.1, e_min[2] - 0.1, e_min[3] - 0.1],
                [mid_x, e_max[2] + 0.1, e_max[3] + 0.1],
                [4, 2, 2], [3, 1, 1], [(0, 0), (0, 0), (0, 0)], nothing,
                FFDBlockBind(:patches, ["ELLIPSOID_2D"])
            )
            st.config = DeformationConfig(
                st.config.metadata, st.config.mesh, st.config.output, st.config.ref_geom,
                FFDConfig([bad_blk], [NestedCouplingConfig("cut_unclamped", "", :root)]),
                st.config.design_variables, st.config.surface_constraints,
                st.config.idwarp, st.config.constraints
            )
            r_cov_bad = MeshAmoebaGUI.handle_http_request(
                st, HTTP.Request("GET", "/api/ffd/coverage?block_index=1")
            )
            @test r_cov_bad.status == 200
            j_cov_bad = JSON3.read(String(r_cov_bad.body))
            @test j_cov_bad["counts"]["inside"] > 0
            @test j_cov_bad["counts"]["outside_invalid"] > 0
            @test j_cov_bad["overflow_faces"] == ["+i"]
            @test any(==(3), j_cov_bad["zones"][1]["vertex_status"])
        end

        @testset "3D parent -> child cage propagation & world_space drag round-trip" begin
            p_blk = MeshAmoeba.create_box_ffd(
                "parent_3d", SVector(-1.0, -1.0, -1.0), SVector(3.0, 3.0, 3.0), (4, 3, 3)
            )
            c_ps = MeshAmoeba.create_box_ffd(
                "child_ps", SVector(0.0, 0.0, 0.0), SVector(1.5, 1.5, 1.5), (2, 2, 2)
            )
            c_pa = MeshAmoeba.create_box_ffd(
                "child_pa", SVector(0.0, 0.0, 0.0), SVector(1.5, 1.5, 1.5), (2, 2, 2)
            )
            tree = build_nested_ffd_tree(
                [p_blk, c_ps, c_pa], [0, 1, 1], [:root, :param_space, :physical_additive]
            )
            n_tot = sum(n_cp_total(n.block) for n in tree.nodes)
            P0 = reduce(hcat, (n.base_cp_flat for n in tree.nodes))
            cp_offsets = [0, n_cp_total(p_blk), n_cp_total(p_blk) + n_cp_total(c_ps)]
            dP = zeros(3, n_tot)
            # Apply nonlinear shift + bend to parent_3d
            for j in 1:n_cp_total(p_blk)
                x = P0[1, j]
                dP[2, j] = 0.25 + 0.05 * x
                dP[3, j] = 0.15
            end
            deformed = MeshAmoebaGUI._propagate_3d_child_cps(tree, cp_offsets, P0, dP)
            # Both :param_space and :physical_additive child cages must deform with parent_3d!
            for cid in (2, 3)
                child_base = tree.nodes[cid].base_cp_flat
                @test maximum(abs.(deformed[cid] .- child_base)) > 0.2
                # Verify exact match to parent displacement at child CP #1.
                emb_chk = embed_points(p_blk, child_base[:, 1:1])
                dp_chk = zeros(3, 1)
                eval_ffd_displacement!(dp_chk, dP[:, 1:n_cp_total(p_blk)], emb_chk)
                @test deformed[cid][:, 1] ≈ child_base[:, 1] + dp_chk[:, 1] atol = 1.0e-11
            end

            # :rigid_translate child cage translates uniformly by parent displacement at center c0.
            c_rt = MeshAmoeba.create_box_ffd(
                "child_rt", SVector(0.0, 0.0, 0.0), SVector(1.5, 1.5, 1.5), (2, 2, 2)
            )
            tree_rt = build_nested_ffd_tree(
                [p_blk, c_rt], [0, 1], [:root, :rigid_translate]
            )
            n_tot_rt = n_cp_total(p_blk) + n_cp_total(c_rt)
            P0_rt = reduce(hcat, (n.base_cp_flat for n in tree_rt.nodes))
            offs_rt = [0, n_cp_total(p_blk)]
            dP_rt = zeros(3, n_tot_rt)
            for j in 1:n_cp_total(p_blk)
                x = P0_rt[1, j]
                dP_rt[2, j] = 0.25 + 0.05 * x
                dP_rt[3, j] = 0.15
            end
            def_rt = MeshAmoebaGUI._propagate_3d_child_cps(tree_rt, offs_rt, P0_rt, dP_rt)
            shifts_rt = def_rt[2] .- tree_rt.nodes[2].base_cp_flat
            t_exp = zeros(3, 1)
            eval_ffd_displacement!(
                t_exp, dP_rt[:, 1:n_cp_total(p_blk)], tree_rt.nodes[2].child_in_parent
            )
            @test maximum(abs.(shifts_rt .- t_exp)) < 1.0e-12
        end

        @testset "Save config preserves uncompiled/errored DAG edits & backend specs" begin
            tmp_dir = mktempdir()
            try
                port_sv = 56721
                st_sv = MeshAmoebaGUI.GUIState()
                srv_sv = MeshAmoebaGUI.start_server(
                    st_sv; host = "127.0.0.1", port = port_sv, dist_dir = tmp_dir
                )
                try
                    base_url = "http://127.0.0.1:$port_sv"
                    # Build a temp SimpleEllipsoid config with an initial FFD block so
                    # /api/workflow/from-yaml synthesizes define_3d_ffd_1 -> deform_mesh_1.
                    repo_root = normpath(joinpath(@__DIR__, "..", "..", "..", ".."))
                    raw_cfg = MeshAmoeba.YAML.load_file(
                        joinpath(repo_root, "examples", "SimpleEllipsoid", "config.yml")
                    )
                    raw_cfg["mesh"]["reader"]["path"] = joinpath(
                        repo_root, "examples", "SimpleEllipsoid", "meshes",
                        "SimpleEllipsoid_mesh.cgns"
                    )
                    raw_cfg["ffd"] = Dict(
                        "blocks" => Any[
                        Dict(
                        "name" => "box0",
                        "type" => "box",
                        "dim" => 3,
                        "min" => [-2.0, -2.0, -2.0],
                        "max" => [2.0, 2.0, 2.0],
                        "n_cp" => [2, 2, 2],
                        "degrees" => [1, 1, 1],
                        "clamped_faces" => [[0, 0], [0, 0], [0, 0]],
                        "bind" => Dict("patches" => ["ellipsoid"])
                    )
                    ]
                    )
                    cfg_src = joinpath(tmp_dir, "init_ellipsoid.yml")
                    MeshAmoeba.YAML.write_file(cfg_src, raw_cfg)
                    r_ld = HTTP.post(
                        "$base_url/api/config/load",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("path" => cfg_src))
                    )
                    @test r_ld.status == 200
                    wf_init = JSON3.read(
                        String(HTTP.get("$base_url/api/state").body), Dict{String, Any}
                    )["workflow"]
                    if wf_init === nothing
                        r_wf = HTTP.post(
                            "$base_url/api/workflow/from-yaml",
                            ["Content-Type" => "application/json"],
                            JSON3.write(Dict("persist" => true))
                        )
                        @test r_wf.status == 200
                        wf_init = JSON3.read(String(r_wf.body), Dict{String, Any})["workflow"]
                    end
                    ffd_nid = ""
                    def_nid = ""
                    for n in wf_init["nodes"]
                        if n["type"] == "define_3d_ffd"
                            ffd_nid = String(n["id"])
                        elseif n["type"] == "deform_mesh"
                            def_nid = String(n["id"])
                        end
                    end
                    @test !isempty(ffd_nid)
                    @test !isempty(def_nid)
                    # Add an out-of-bounds patch-bound block to trigger ConfigError on deform_mesh update.
                    r_act = HTTP.post(
                        "$base_url/api/node/$ffd_nid/action",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "create_block",
                            "name" => "unsaved_edit_box",
                            "dim" => 3,
                            "min" => [50.0, 50.0, 50.0],
                            "max" => [55.0, 55.0, 55.0],
                            "n_cp" => [2, 2, 2],
                            "degrees" => [1, 1, 1],
                            "bind" => Dict("patches" => ["ellipsoid"])
                        ))
                    )
                    @test r_act.status == 200
                    # Move the block strictly outside the ellipsoid to trigger ConfigError.
                    r_mv = HTTP.post(
                        "$base_url/api/node/$ffd_nid/action",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_box",
                            "block_index" => 2,
                            "bmin" => [50.0, 50.0, 50.0],
                            "bmax" => [55.0, 55.0, 55.0]
                        ))
                    )
                    @test r_mv.status == 200
                    # Trigger deform_mesh compile error (reproducing the exact Bug A1 state).
                    r_upd = HTTP.post(
                        "$base_url/api/node/$def_nid/update",
                        ["Content-Type" => "application/json"],
                        "{}";
                        status_exception = false
                    )
                    @test r_upd.status == 200
                    j_upd = JSON3.read(String(r_upd.body))
                    @test j_upd["node_statuses"][def_nid]["status"] == "error"
                    # Simulate frontend ReactFlow workflow JSON that omits data.spec!
                    stripped_wf = deepcopy(wf_init)
                    for n in stripped_wf["nodes"]
                        haskey(n["data"], "spec") && delete!(n["data"], "spec")
                    end
                    dst_yml = joinpath(tmp_dir, "saved_uncompiled.yml")
                    r_sv = HTTP.post(
                        "$base_url/api/config/save",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "path" => dst_yml,
                            "relativize" => false,
                            "workflow" => stripped_wf
                        ))
                    )
                    @test r_sv.status == 200
                    saved = MeshAmoeba.YAML.load_file(dst_yml)
                    blk_names = [String(b["name"]) for b in saved["ffd"]["blocks"]]
                    @test "unsaved_edit_box" in blk_names
                    ffd_wn = first(
                        n for n in saved["workflow"]["nodes"] if String(n["id"]) == ffd_nid
                    )
                    @test haskey(ffd_wn["data"], "spec")
                    spec_blks = [String(b["name"])
                                 for b in ffd_wn["data"]["spec"]["blocks"]]
                    @test "unsaved_edit_box" in spec_blks
                finally
                    close(srv_sv)
                end
            finally
                rm(tmp_dir; recursive = true, force = true)
            end
        end

        @testset "bind.free_exterior /api/ffd, DAG reconciliation, Patch Ops & /api/ffd/coverage" begin
            tmp_dir = mktempdir()
            try
                port_fe = 56723
                st_fe = MeshAmoebaGUI.GUIState()
                srv_fe = MeshAmoebaGUI.start_server(
                    st_fe; host = "127.0.0.1", port = port_fe, dist_dir = tmp_dir
                )
                try
                    base_url = "http://127.0.0.1:$port_fe"
                    repo_root = normpath(joinpath(@__DIR__, "..", "..", "..", ".."))
                    raw_cfg = MeshAmoeba.YAML.load_file(
                        joinpath(repo_root, "examples", "SimpleEllipsoid", "config.yml")
                    )
                    raw_cfg["mesh"]["reader"]["path"] = joinpath(
                        repo_root, "examples", "SimpleEllipsoid", "meshes",
                        "SimpleEllipsoid_mesh.cgns"
                    )
                    raw_cfg["ffd"] = Dict(
                        "blocks" => Any[
                        Dict(
                        "name" => "half_box",
                        "type" => "box",
                        "dim" => 3,
                        "min" => [-2.0, -2.0, -2.0],
                        "max" => [2.0, 2.0, 0.0],
                        "n_cp" => [2, 2, 2],
                        "degrees" => [1, 1, 1],
                        "clamped_faces" => [[0, 0], [0, 0], [0, 0]],
                        "bind" => Dict(
                            "patches" => ["ellipsoid"],
                            "free_exterior" => ["ellipsoid"]
                        )
                    )
                    ]
                    )
                    cfg_src = joinpath(tmp_dir, "fe_init.yml")
                    MeshAmoeba.YAML.write_file(cfg_src, raw_cfg)
                    r_ld = HTTP.post(
                        "$base_url/api/config/load",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("path" => cfg_src))
                    )
                    @test r_ld.status == 200
                    s_j = JSON3.read(String(HTTP.get("$base_url/api/state").body))
                    @test collect(
                        String, s_j["ffd_blocks"][1]["bind"]["free_exterior"]
                    ) == ["ellipsoid"]
                    @test !haskey(s_j, :free_exterior_patches)
                    ell_p = first(
                        p for p in s_j["zones"][1]["patches"] if p["name"] == "ellipsoid"
                    )
                    @test !haskey(ell_p, "free_exterior")

                    # Coverage reports exterior vertices of free_exterior patch as status 2 (valid), 0 invalid.
                    r_cov = HTTP.get("$base_url/api/ffd/coverage?block_index=1")
                    @test r_cov.status == 200
                    j_cov = JSON3.read(String(r_cov.body))
                    @test j_cov["counts"]["inside"] > 0
                    @test j_cov["counts"]["outside_clamped"] > 0
                    @test j_cov["counts"]["outside_invalid"] == 0
                    @test isempty(j_cov["overflow_faces"])

                    # Synthesize workflow, then DAG save -> reload round-trip preserves bind.free_exterior.
                    r_wf_init = HTTP.post(
                        "$base_url/api/workflow/from-yaml",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("persist" => true))
                    )
                    @test r_wf_init.status == 200
                    dst_yml = joinpath(tmp_dir, "fe_saved.yml")
                    r_sv = HTTP.post(
                        "$base_url/api/config/save",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("path" => dst_yml, "relativize" => false))
                    )
                    @test r_sv.status == 200
                    saved_fe = MeshAmoeba.YAML.load_file(dst_yml)
                    @test saved_fe["ffd"]["blocks"][1]["bind"]["free_exterior"] ==
                          ["ellipsoid"]
                    @test !haskey(saved_fe["ffd"], "free_exterior_patches")
                    @test !haskey(saved_fe["mesh"]["patches"]["ellipsoid"], "free_exterior")

                    # Reconciliation regression: edit top-level YAML `bind.free_exterior`
                    # while saved `workflow:` still has stale block spec without `free_exterior`.
                    stale_yml = joinpath(tmp_dir, "fe_stale_wf.yml")
                    stale_raw = deepcopy(saved_fe)
                    @test haskey(stale_raw, "workflow")
                    # Strip free_exterior from saved workflow node spec only.
                    for n in stale_raw["workflow"]["nodes"]
                        if n["type"] == "define_3d_ffd"
                            for bd in n["data"]["spec"]["blocks"]
                                haskey(bd["bind"], "free_exterior") &&
                                    delete!(bd["bind"], "free_exterior")
                            end
                        end
                    end
                    MeshAmoeba.YAML.write_file(stale_yml, stale_raw)
                    r_re = HTTP.post(
                        "$base_url/api/config/load",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict("path" => stale_yml))
                    )
                    @test r_re.status == 200
                    wf_re = JSON3.read(
                        String(HTTP.get("$base_url/api/state").body), Dict{String, Any}
                    )["workflow"]
                    ffd3_id = String(first(
                        n["id"]
                    for n in wf_re["nodes"] if n["type"] == "define_3d_ffd"
                    ))
                    nd_re = JSON3.read(
                        String(HTTP.get("$base_url/api/node/$ffd3_id/state").body)
                    )
                    @test collect(
                        String, nd_re["ffd_blocks"][1]["bind"]["free_exterior"]
                    ) == ["ellipsoid"]

                    # /api/ffd update_block removing free_exterior -> rejected under half-box (strict enclosure).
                    r_off = HTTP.post(
                        "$base_url/api/ffd",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_block",
                            "block_index" => 1,
                            "bind" =>
                                Dict("kind" => "patches", "targets" => ["ellipsoid"],
                                    "free_exterior" => String[])
                        ));
                        status_exception = false
                    )
                    @test r_off.status == 400

                    # Node-scoped update_block toggling free_exterior off/on on define_3d_ffd.
                    r_node_off = HTTP.post(
                        "$base_url/api/node/$ffd3_id/action",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_block",
                            "block_index" => 1,
                            "bind" =>
                                Dict("kind" => "patches", "targets" => ["ellipsoid"],
                                    "free_exterior" => String[])
                        ))
                    )
                    @test r_node_off.status == 200
                    j_noff = JSON3.read(String(r_node_off.body))
                    @test isempty(j_noff["ffd_blocks"][1]["bind"]["free_exterior"])
                    r_node_on = HTTP.post(
                        "$base_url/api/node/$ffd3_id/action",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_block",
                            "block_index" => 1,
                            "bind" =>
                                Dict("kind" => "patches", "targets" => ["ellipsoid"],
                                    "free_exterior" => ["ellipsoid"])
                        ))
                    )
                    @test r_node_on.status == 200
                    j_non = JSON3.read(String(r_node_on.body))
                    @test collect(
                        String, j_non["ffd_blocks"][1]["bind"]["free_exterior"]
                    ) == ["ellipsoid"]

                    # Rename patch via /api/mesh/patches remaps both bind.targets and bind.free_exterior.
                    r_ren = HTTP.post(
                        "$base_url/api/mesh/patches",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "zone_index" => 1,
                            "action" => "rename_alias",
                            "patch_names" => ["ellipsoid"],
                            "new_name" => "ell_renamed"
                        ))
                    )
                    @test r_ren.status == 200
                    j_ren = JSON3.read(String(r_ren.body))
                    @test collect(
                        String, j_ren["ffd_blocks"][1]["bind"]["targets"]
                    ) == ["ell_renamed"]
                    @test collect(
                        String, j_ren["ffd_blocks"][1]["bind"]["free_exterior"]
                    ) == ["ell_renamed"]

                    # HTTP create_block / update_block round-trip for nesting_mode: "rigid_translate"
                    r_pc = HTTP.post(
                        "$base_url/api/ffd",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "create_block",
                            "name" => "rt_parent",
                            "kind" => "box",
                            "dim" => 3,
                            "bmin" => [-3.0, -3.0, -3.0],
                            "bmax" => [3.0, 3.0, 3.0],
                            "n_cp" => [2, 2, 2],
                            "degrees" => [1, 1, 1],
                            "bind" => Dict("kind" => "container", "targets" => String[])
                        ))
                    )
                    @test r_pc.status == 200
                    # Reject switching clamped block to rigid_translate
                    r_bad_rt = HTTP.post(
                        "$base_url/api/ffd",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_block",
                            "block_index" => 1,
                            "parent" => "rt_parent",
                            "nesting_mode" => "rigid_translate",
                            "clamped_faces" => [[1, 0], [0, 0], [0, 0]]
                        ));
                        status_exception = false
                    )
                    @test r_bad_rt.status == 400
                    # Valid switch to rigid_translate with zero clamped_faces
                    r_ok_rt = HTTP.post(
                        "$base_url/api/ffd",
                        ["Content-Type" => "application/json"],
                        JSON3.write(Dict(
                            "action" => "update_block",
                            "block_index" => 1,
                            "parent" => "rt_parent",
                            "nesting_mode" => "rigid_translate",
                            "clamped_faces" => [[0, 0], [0, 0], [0, 0]]
                        ))
                    )
                    @test r_ok_rt.status == 200
                    j_rt = JSON3.read(String(r_ok_rt.body))
                    @test j_rt["ffd_blocks"][1]["parent"] == "rt_parent"
                    @test j_rt["ffd_blocks"][1]["nesting_mode"] == "rigid_translate"
                    # Verify _build_3d_parent_inv_ctx returns uniform parent shift at child c0.
                    nid_p = findfirst(
                        n -> n.block.name == "rt_parent", st_fe.session.ffd_tree.nodes
                    )
                    nid_c = findfirst(
                        n -> n.block.name == "half_box", st_fe.session.ffd_tree.nodes
                    )
                    off_p = st_fe.session.pipeline.surf_map!.cp_offsets[nid_p]
                    saved_cp = copy(st_fe.cp_deltas)
                    st_fe.cp_deltas .= 0.0
                    for j in 1:8
                        st_fe.cp_deltas[1, off_p + j] = 0.25 + 0.05 * j
                        st_fe.cp_deltas[3, off_p + j] = -0.1
                    end
                    inv_ctx_rt = MeshAmoebaGUI._build_3d_parent_inv_ctx(st_fe, 1)
                    @test inv_ctx_rt !== nothing
                    @test inv_ctx_rt.mode === :physical_additive
                    t_exp_rt = zeros(3, 1)
                    eval_ffd_displacement!(
                        t_exp_rt,
                        st_fe.cp_deltas[:, (off_p + 1):(off_p + 8)],
                        st_fe.session.ffd_tree.nodes[nid_c].child_in_parent
                    )
                    @test maximum(abs.(inv_ctx_rt.anc_disp .- t_exp_rt)) < 1.0e-12
                    st_fe.cp_deltas .= saved_cp
                finally
                    close(srv_fe)
                end
            finally
                rm(tmp_dir; recursive = true, force = true)
            end
        end
    end
end
