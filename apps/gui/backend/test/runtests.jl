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
          schema_version: 1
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
              role: moving
            farfield:
              cgns_patch: FARFIELD_2D
              role: fixed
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

@testset "MeshAmoebaGUI Backend" begin
    @testset "MAG1 / MAG2 / MAG3 Binary Protocol Round-Trip" begin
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
            patches = [Dict{String, Any}("name" => "wall", "role" => "moving",
                "tri_start" => 0, "tri_count" => 1,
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
            [PatchConfig("quad_p", :moving, ""), PatchConfig("tri_p", :fixed, "")],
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
                @test all(p -> p["role"] == "free", j_imp1["zones"][1]["patches"])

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
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_role",
                        "patch_names" => ["ELLIPSOID_2D"], "role" => "moving")))
                @test JSON3.read(String(r_role.body))["ok"] == true
                r_sym_role = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_role",
                        "patch_names" => ["FARFIELD_2D"], "role" => "symmetry")))
                @test JSON3.read(String(r_sym_role.body))["ok"] == true

                # Add a constraint & symmetry plane referencing patches before rename
                r_sp = HTTP.post("$base/api/config/sections",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("section" => "symmetry_planes", "zone_index" => 1,
                        "data" => [Dict("name" => "sym1", "origin" => [0, 0, 0],
                            "normal" => [0, 1, 0], "patches" => ["FARFIELD_2D"])])))
                @test JSON3.read(String(r_sp.body))["ok"] == true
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
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_role",
                        "patch_names" => ["ELLIPSOID_2D"], "role" => "moving")))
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
                HTTP.post("$base/api/mesh/import",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("paths" => [cgns_path], "unit" => "m",
                        "append" => false)))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_role",
                        "patch_names" => ["ELLIPSOID_2D"], "role" => "moving")))
                HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "set_role",
                        "patch_names" => ["FARFIELD_2D"], "role" => "fixed")))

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
                        if pm["role"] == "moving"
                            disp > 1.0e-3 && (mov_moved = true)
                        elseif pm["role"] == "fixed"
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
                r_tb = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "set_turbomachinery", "enabled" => true,
                        "tip_clearance" => 0.001, "endwall_patches" => ["FARFIELD_2D"],
                        "mixing_plane_patches" => String[],
                        "mixing_plane_uv" => Any[])))
                @test JSON3.read(String(r_tb.body))["turbomachinery"]["tip_clearance"] ≈
                      0.001
                r_rn_tb = HTTP.post("$base/api/mesh/patches",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("zone_index" => 1, "action" => "rename_alias",
                        "patch_names" => ["FARFIELD_2D"], "new_name" => "shroud_ew")))
                @test JSON3.read(String(r_rn_tb.body))["turbomachinery"]["endwall_patches"] ==
                      ["shroud_ew"]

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

                # Wave 5C regression: deleting last 2D block clears turbomachinery
                r_del2d = HTTP.post("$base/api/ffd",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("action" => "delete_block", "block_index" => 1)))
                @test JSON3.read(String(r_del2d.body))["turbomachinery"] === nothing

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

                # Simple minimal mesh-only YAML synthesizes 3 nodes and 2 directional edges
                min_yml = normpath(
                    joinpath(@__DIR__, "..", "..", "..", "..",
                    "examples", "SimpleEllipsoid", "config.yml")
                )
                if isfile(min_yml)
                    st_min = GUIState()
                    load_case!(st_min, min_yml)
                    wf_min = synthesize_workflow_from_state(st_min)
                    @test length(wf_min["nodes"]) == 3
                    @test length(wf_min["edges"]) == 2
                    @test all(
                        e -> e["sourceHandle"] == "mesh-out" &&
                             e["targetHandle"] == "mesh-in",
                        wf_min["edges"])
                end

                # Compile valid DAG
                r_cmp_ok = HTTP.post("$base/api/workflow/compile",
                    ["Content-Type" => "application/json"],
                    JSON3.write(Dict("workflow" => wf_custom, "persist" => false)))
                j_cmp_ok = JSON3.read(String(r_cmp_ok.body))
                @test j_cmp_ok["valid"] == true
                @test isempty(j_cmp_ok["errors"])

                # Reject cycle (legacy bare handles normalize to canonical *-out/*-in)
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
                        Dict("id" => "e1", "source" => "n1", "sourceHandle" => "mesh",
                            "target" => "n2", "targetHandle" => "mesh",
                            "data" => Dict("portKind" => "mesh")),
                        Dict("id" => "e2", "source" => "n2", "sourceHandle" => "mesh",
                            "target" => "n1", "targetHandle" => "mesh",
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
            finally
                close(server)
            end
        end
    end
end
