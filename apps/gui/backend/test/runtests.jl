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
            finally
                close(server)
            end
        end
    end
end
