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

        zc = (name = "z1", verts = verts, tris = tris,
            patches = [Dict{String, Any}("name" => "wall", "role" => "moving",
                "tri_start" => 0, "tri_count" => 1)])
        frame2 = pack_mag2_surface([zc])
        magic2, hdr2, off2 = unpack_mag_frame(frame2)
        @test magic2 == 0x4D414732
        @test off2 % 4 == 0
        v_off2 = hdr2["zones"][1]["verts_byte_offset"]
        t_off2 = hdr2["zones"][1]["tris_byte_offset"]
        @test v_off2 == off2
        @test t_off2 == off2 + 3 * 3 * 4
        got_t2 = reinterpret(UInt32, frame2[(t_off2 + 1):end])
        @test [Int(ltoh(got_t2[k])) for k in 1:3] == [0, 1, 2]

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
                @test occursin("\"cgns\"", mac_ctrl.exec[3])
                @test occursin("\"stl\"", mac_ctrl.exec[3])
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
            finally
                close(server)
            end
        end
    end
end
