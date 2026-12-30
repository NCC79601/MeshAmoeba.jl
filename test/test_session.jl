using Test
using LinearAlgebra: dot, norm
using HDF5
using StaticArrays
using YAML
using MeshAmoeba

function _write_synth_hex_cgns(
        path::AbstractString, zname::AbstractString, x_off::Float64 = 0.0
)
    # 2x2x2 unit cube split into 1 HEXA_8 cell, with 6 boundary QUAD_4 patches.
    xs = [x_off, x_off + 1.0, x_off + 1.0, x_off, x_off, x_off + 1.0, x_off + 1.0, x_off]
    ys = [0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    zs = [0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0]
    faces = Dict(
        "bottom" => Int32[1, 4, 3, 2],
        "top" => Int32[5, 6, 7, 8],
        "front" => Int32[1, 2, 6, 5],
        "back" => Int32[3, 4, 8, 7],
        "left" => Int32[4, 1, 5, 8],
        "right" => Int32[2, 3, 7, 6]
    )
    h5open(path, "w") do f
        attrs(f)["label"] = "CGNSLibraryVersion_t"
        v = create_dataset(f, "CGNSLibraryVersion", Float32, (1,))
        v[1] = 3.3f0
        base = create_group(f, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        attrs(base)["type"] = "I4"
        base_d = create_dataset(base, " data", Int32, (2,))
        base_d[:] = Int32[3, 3]
        zone = create_group(base, zname)
        attrs(zone)["label"] = "Zone_t"
        zd = create_dataset(zone, " data", Int32, (3, 1))
        zd[:, 1] = Int32[8, 1, 0]
        zt = create_group(zone, "ZoneType")
        attrs(zt)["label"] = "ZoneType_t"
        create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
        gc = create_group(zone, "GridCoordinates")
        attrs(gc)["label"] = "GridCoordinates_t"
        for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), ("CoordinateZ", zs))
            cg = create_group(gc, nm)
            attrs(cg)["label"] = "DataArray_t"
            create_dataset(cg, " data", Float64, (8,))[:] = vals
        end
        es = create_group(zone, "HexElements")
        attrs(es)["label"] = "Elements_t"
        create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
        er = create_group(es, "ElementRange")
        create_dataset(er, " data", Int32, (2,))[:] = Int32[1, 1]
        ec = create_group(es, "ElementConnectivity")
        create_dataset(ec, " data", Int32, (8,))[:] = Int32[1, 2, 3, 4, 5, 6, 7, 8]
        zbc = create_group(zone, "ZoneBC")
        attrs(zbc)["label"] = "ZoneBC_t"
        fid = Int32(2)
        for (pname, conn) in sort!(collect(faces); by = first)
            ps = create_group(zone, "Sec_$pname")
            attrs(ps)["label"] = "Elements_t"
            create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
            per = create_group(ps, "ElementRange")
            create_dataset(per, " data", Int32, (2,))[:] = Int32[fid, fid]
            pec = create_group(ps, "ElementConnectivity")
            create_dataset(pec, " data", Int32, (4,))[:] = conn
            bc = create_group(zbc, pname)
            attrs(bc)["label"] = "BC_t"
            create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
            pl = create_group(bc, "PointList")
            create_dataset(pl, " data", Int32, (1, 1))[:, 1] = Int32[fid]
            gl = create_group(bc, "GridLocation")
            create_dataset(gl, " data", UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
            fid += Int32(1)
        end
    end
    return path
end

function _write_box_stl_mm(path::AbstractString, x0, x1, y0, y1, z0, z1)
    coords = 1000.0 .* [x0 x1 x1 x0 x0 x1 x1 x0;
              y0 y0 y1 y1 y0 y0 y1 y1;
              z0 z0 z0 z0 z1 z1 z1 z1]
    tris = [1 1 5 5 1 1 2 2 3 3 4 4;
            4 3 6 7 2 6 3 7 4 8 1 5;
            3 2 7 8 6 5 7 6 8 7 5 8]
    return write_stl(path, coords, tris; binary = true, solid_name = "obs_mm")
end

function _session_progress(step::Int, total::Int, label::AbstractString)
    println("[test_session $(step)/$(total)] $(label)...")
    flush(stdout)
    return nothing
end

@testset "DeformationSession End-to-End API & AD" begin
    mktempdir() do tmp
        _session_progress(1, 17, "Single-zone FFD, export & round-trip")
        cgns1 = _write_synth_hex_cgns(joinpath(tmp, "cube1.cgns"), "Z1", 0.0)
        obs_stl = _write_box_stl_mm(
            joinpath(tmp, "obs_mm.stl"), 1.35, 1.85, 0.2, 0.8, 0.2, 0.8
        )
        cfg_path = joinpath(tmp, "session_single.yml")
        write(
            cfg_path,
            """
            metadata:
              name: synth_single
              schema_version: 2
            mesh:
              name: z1
              cgns_zone: Z1
              reader:
                type: cgns
                path: cube1.cgns
                unit: m
              patches:
                bottom:
                  kind: boundary
                  motion: fixed
                top:
                  kind: wall
                  motion: deform
                front:
                  kind: boundary
                  motion: free
                back:
                  kind: boundary
                  motion: free
                left:
                  kind: boundary
                  motion: fixed
                right:
                  kind: wall
                  motion: deform
            output:
              directory: out
              cgns_export:
                enabled: true
                mode: cgns_overwrite
                filename: deformed.cgns
              vtk_export:
                enabled: true
                surface: true
                volume: true
            ref_geom:
              - name: sym_plane
                type: plane
                origin: [0.0, 0.0, 0.0]
                normal: [0.0, 1.0, 0.0]
            ffd:
              blocks:
                - name: box1
                  type: box
                  dim: 3
                  min: [-0.2, -0.2, -0.2]
                  max: [1.2, 1.2, 1.2]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  clamped_faces: [[1, 0], [0, 0], [1, 0]]
                  bind: { patches: [top, right] }
            design_variables:
              - name: shift_x
                type: local_shift
                target_indices: [2, 4, 6, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 0.2
              - name: shift_z
                type: local_shift
                target_indices: [5, 6, 7, 8]
                axis: [0.0, 0.0, 1.0]
                scale: 0.15
            surface_constraints:
              - name: cp_sym
                type: mirrored_cp
                src_indices: [2]
                mirror_indices: [4]
                clamped_indices: [6]
                ref_plane: sym_plane
            idwarp:
              rotation_extractor: procrustes
              error_tol: 1.0e-2
              n_chunks: 1
            constraints:
              - name: cube_thick
                type: thickness_0d
                surface_patches: [bottom, top]
                points:
                  - [0.5, 0.5, 0.5]
                projection_dir: [0.0, 0.0, 1.0]
              - name: cube_vol
                type: gauss_volume
                surface_patches: [bottom, top, front, back, left, right]
              - name: right_area
                type: surface_area
                surface_patches: [right]
              - name: right_obs
                type: obstacle_containment
                mode: keep_out
                surface_patches: [right]
                obstacle_file: obs_mm.stl
                obstacle_unit: mm
                normalize_ks: true
                ks_rho: 25.0
                min_clearance: 0.05
            """
        )

        # Round-trip save/load -> build_session -> deform! -> export_session
        cfg = load_config(cfg_path)
        rt_path = joinpath(tmp, "session_rt.yml")
        save_config(rt_path, cfg; relativize = true)
        session = build_session(load_config(rt_path); method = :tree, threaded = false)
        @test session.n_dv == 2
        @test session.n_constraints == 5

        alpha0 = [0.25, 0.15]
        deform!(session, alpha0)
        @test maximum(abs, session.mesh.zones[1].coords .-
                           session.pipeline.zones[1].X_vol0) >
              0.01

        g0 = zeros(session.n_constraints)
        eval_session_constraints!(g0, session, alpha0)
        @test all(isfinite, g0)
        @test g0[1] > 1.0
        @test g0[2] > 1.0
        @test g0[3] > 1.0
        @test g0[5] == 0.0

        written = export_session(session)
        @test length(written) >= 2
        @test all(p -> isfile(p) && filesize(p) > 0, written)

        # JVP vs VJP (< 1e-12) and vs 4th-order central FD (< 1e-9)
        _session_progress(2, 17, "Single-zone JVP/VJP & 4th-order FD")
        dalpha = [0.6, -0.5]
        dX_vols = [zeros(size(z.X_vol0)) for z in session.pipeline.zones]
        dg_fwd = zeros(session.n_constraints)
        session_jvp!(dX_vols, dg_fwd, session, alpha0, dalpha)

        X_vol_bars = [reshape([sin(0.7 * i) for i in eachindex(z.X_vol0)], size(z.X_vol0))
                      for z in session.pipeline.zones]
        g_bar = [0.4, 0.5, -0.3, 0.8, 0.2]
        abar_comb = zeros(session.n_dv)
        session_vjp!(abar_comb, session, alpha0, X_vol_bars, g_bar)

        fwd_comb = dot(X_vol_bars[1], dX_vols[1]) + dot(g_bar, dg_fwd)
        @test abs(fwd_comb - dot(abar_comb, dalpha)) < 1.0e-12

        abar_c = zeros(session.n_dv)
        session_constraints_vjp!(abar_c, session, alpha0, g_bar)
        abar_c_ref = zeros(session.n_dv)
        session_vjp!(abar_c_ref, session, alpha0, [zeros(size(X_vol_bars[1]))], g_bar)
        @test abar_c ≈ abar_c_ref atol = 1.0e-13

        function phi_all(a)
            xv = [copy(z.X_vol0) for z in session.pipeline.zones]
            deform!(xv, session.pipeline, a)
            gv = zeros(session.n_constraints)
            eval_session_constraints!(gv, session, a)
            return dot(X_vol_bars[1], xv[1]) + dot(g_bar, gv)
        end
        h = 1.0e-4
        fd4 = (-phi_all(alpha0 .+ 2h .* dalpha) + 8 * phi_all(alpha0 .+ h .* dalpha) -
               8 * phi_all(alpha0 .- h .* dalpha) + phi_all(alpha0 .- 2h .* dalpha)) / (12h)
        @test abs(fwd_comb - fd4) < 1.0e-9

        # Multi-zone 2-zone session
        _session_progress(3, 17, "Multi-zone session")
        cgns2 = _write_synth_hex_cgns(joinpath(tmp, "cube2.cgns"), "Z2", 2.0)
        cfg_mz = joinpath(tmp, "session_mz.yml")
        write(
            cfg_mz,
            """
            metadata:
              name: synth_mz
              schema_version: 2
            mesh:
              zones:
                - name: z1
                  cgns_zone: Z1
                  reader:
                    type: cgns
                    path: cube1.cgns
                    unit: m
                  patches:
                    bottom: { kind: boundary, motion: fixed }
                    top: { kind: wall, motion: deform }
                    left: { kind: boundary, motion: fixed }
                    right: { kind: boundary, motion: free }
                    front: { kind: boundary, motion: free }
                    back: { kind: boundary, motion: free }
                - name: z2
                  cgns_zone: Z2
                  reader:
                    type: cgns
                    path: cube2.cgns
                    unit: m
                  patches:
                    bottom: { kind: boundary, motion: fixed }
                    top: { kind: wall, motion: deform }
                    left: { kind: boundary, motion: free }
                    right: { kind: boundary, motion: fixed }
                    front: { kind: boundary, motion: free }
                    back: { kind: boundary, motion: free }
            ffd:
              blocks:
                - name: box_mz
                  type: box
                  dim: 3
                  min: [-0.2, -0.2, -0.2]
                  max: [3.2, 1.2, 1.2]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  clamped_faces: [[0, 0], [0, 0], [1, 0]]
                  bind: { patches: ["z1:top", "z2:top"] }
            design_variables:
              - name: lift_z
                type: local_shift
                target_indices: [5, 6, 7, 8]
                axis: [0.0, 0.0, 1.0]
                scale: 0.1
            """
        )
        smz = build_session(cfg_mz; method = :tree, threaded = false)
        @test length(smz.mesh.zones) == 2
        deform!(smz, [0.3])
        dXv_mz = [zeros(size(z.X_vol0)) for z in smz.pipeline.zones]
        session_jvp!(dXv_mz, Float64[], smz, [0.3], [1.0])
        bars_mz = [reshape([cos(0.4 * i + k) for i in eachindex(z.X_vol0)], size(z.X_vol0))
                   for (k, z) in enumerate(smz.pipeline.zones)]
        abar_mz = zeros(1)
        session_vjp!(abar_mz, smz, [0.3], bars_mz, Float64[])
        @test abs(sum(dot.(bars_mz, dXv_mz)) - abar_mz[1]) < 1.0e-12

        # Identity session (ffd === nothing, constraints empty)
        _session_progress(4, 17, "Identity session")
        cfg_id = joinpath(tmp, "session_id.yml")
        write(
            cfg_id,
            """
            metadata:
              name: synth_id
              schema_version: 2
            mesh:
              name: z1
              cgns_zone: Z1
              reader:
                type: cgns
                path: cube1.cgns
                unit: m
              patches:
                bottom: { kind: boundary, motion: fixed }
                top: { kind: wall, motion: deform }
            """
        )
        sid = build_session(cfg_id; method = :tree, threaded = false)
        @test sid.ffd_tree === nothing
        @test sid.n_dv == 0
        @test sid.n_constraints == 0
        deform!(sid, Float64[])
        @test sid.mesh.zones[1].coords ≈ sid.pipeline.zones[1].X_vol0

        # @view SubArray safety for dg_out and alpha_bar + length validation
        _session_progress(5, 17, "SubArray view safety & length checks")
        dg_parent = zeros(session.n_constraints + 2)
        dg_view = @view dg_parent[2:(session.n_constraints + 1)]
        dXv_view = [zeros(size(z.X_vol0)) for z in session.pipeline.zones]
        session_jvp!(dXv_view, dg_view, session, alpha0, dalpha)
        @test dg_view ≈ dg_fwd atol = 1.0e-14

        ab_parent = zeros(session.n_dv + 2)
        ab_view = @view ab_parent[2:(session.n_dv + 1)]
        session_constraints_vjp!(ab_view, session, alpha0, g_bar)
        @test ab_view ≈ abar_c atol = 1.0e-14
        session_vjp!(ab_view, session, alpha0, X_vol_bars, g_bar)
        @test ab_view ≈ abar_comb atol = 1.0e-14

        @test_throws ArgumentError deform!(session, [0.1])
        @test_throws ArgumentError eval_session_constraints!(g0, session, [0.1])
        @test_throws ArgumentError session_jvp!(dXv_view, dg_fwd, session, [0.1], dalpha)
        @test_throws ArgumentError session_jvp!(dXv_view, dg_fwd, session, alpha0, [0.1])
        @test_throws ArgumentError session_jvp!(dXv_view, zeros(1), session, alpha0, dalpha)
        @test_throws ArgumentError session_constraints_vjp!(abar_c, session, [0.1], g_bar)
        @test_throws ArgumentError session_constraints_vjp!(abar_c, session, alpha0, zeros(1))
        @test_throws ArgumentError session_vjp!(
            abar_c, session, alpha0, X_vol_bars, zeros(1))
        @test_throws ArgumentError session_vjp!(
            zeros(1), session, alpha0, X_vol_bars, g_bar)

        # Free-patch interior node regression (3x1x1 hex strip: x=0 fixed, x=3 moving, sides free)
        _session_progress(6, 17, "Free-patch interior node regression")
        strip_cgns = joinpath(tmp, "strip3.cgns")
        let
            xs = Float64[]
            ys = Float64[]
            zs = Float64[]
            for k in 0:1, j in 0:1, i in 0:3
                push!(xs, Float64(i))
                push!(ys, Float64(j))
                push!(zs, Float64(k))
            end
            nid(i, j, k) = Int32(1 + i + 4 * j + 8 * k)
            hex_conn = Int32[]
            for i in 0:2
                append!(hex_conn,
                    [nid(i, 0, 0), nid(i + 1, 0, 0), nid(i + 1, 1, 0),
                        nid(i, 1, 0), nid(i, 0, 1), nid(i + 1, 0, 1),
                        nid(i + 1, 1, 1), nid(i, 1, 1)])
            end
            free_conn = Int32[]
            for i in 0:2
                append!(free_conn, [
                    nid(i, 0, 0), nid(i, 1, 0), nid(i + 1, 1, 0), nid(i + 1, 0, 0)])
                append!(free_conn, [
                    nid(i, 0, 1), nid(i + 1, 0, 1), nid(i + 1, 1, 1), nid(i, 1, 1)])
                append!(free_conn, [
                    nid(i, 0, 0), nid(i + 1, 0, 0), nid(i + 1, 0, 1), nid(i, 0, 1)])
                append!(free_conn, [
                    nid(i, 1, 0), nid(i, 1, 1), nid(i + 1, 1, 1), nid(i + 1, 1, 0)])
            end
            pdict = Dict(
                "left" =>
                    (1, Int32[nid(0, 1, 0), nid(0, 0, 0), nid(0, 0, 1), nid(0, 1, 1)]),
                "right" =>
                    (1, Int32[nid(3, 0, 0), nid(3, 1, 0), nid(3, 1, 1), nid(3, 0, 1)]),
                "free_sides" => (12, free_conn)
            )
            h5open(strip_cgns, "w") do f
                attrs(f)["label"] = "CGNSLibraryVersion_t"
                create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
                base = create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
                zone = create_group(base, "Z1")
                attrs(zone)["label"] = "Zone_t"
                create_dataset(zone, " data", Int32, (3, 1))[:, 1] = Int32[16, 3, 0]
                zt = create_group(zone, "ZoneType")
                attrs(zt)["label"] = "ZoneType_t"
                create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
                gc = create_group(zone, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), (
                    "CoordinateZ", zs))
                    cg = create_group(gc, nm)
                    attrs(cg)["label"] = "DataArray_t"
                    create_dataset(cg, " data", Float64, (16,))[:] = vals
                end
                es = create_group(zone, "HexElements")
                attrs(es)["label"] = "Elements_t"
                create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
                create_dataset(create_group(es, "ElementRange"), " data", Int32, (2,))[:] = Int32[1, 3]
                create_dataset(create_group(es, "ElementConnectivity"), " data", Int32, (24,))[:] = hex_conn
                zbc = create_group(zone, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                fid = Int32(4)
                for (pname, (nf, conn)) in sort!(collect(pdict); by = first)
                    ps = create_group(zone, "Sec_$pname")
                    attrs(ps)["label"] = "Elements_t"
                    create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                    create_dataset(create_group(ps, "ElementRange"), " data", Int32, (2,))[:] = Int32[
                        fid, fid + Int32(nf - 1)]
                    create_dataset(create_group(ps, "ElementConnectivity"),
                        " data", Int32, (length(conn),))[:] = conn
                    bc = create_group(zbc, pname)
                    attrs(bc)["label"] = "BC_t"
                    create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                    create_dataset(create_group(bc, "PointList"), " data", Int32, (
                        1, nf))[1, :] = collect(Int32, fid:(fid + Int32(nf - 1)))
                    create_dataset(create_group(bc, "GridLocation"), " data",
                        UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
                    fid += Int32(nf)
                end
            end
        end
        cfg_free = joinpath(tmp, "session_free.yml")
        write(
            cfg_free,
            """
            metadata: { name: synth_free, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { kind: boundary, motion: fixed }
                right: { kind: wall, motion: deform }
                free_sides: { kind: boundary, motion: free }
            ffd:
              blocks:
                - name: box_strip
                  type: box
                  dim: 3
                  min: [-0.2, -0.2, -0.2]
                  max: [3.2, 1.2, 1.2]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  clamped_faces: [[1, 0], [0, 0], [0, 0]]
                  bind: { patches: [right] }
            design_variables:
              - name: pull_x
                type: local_shift
                target_indices: [2, 4, 6, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 0.4
            """
        )
        sfree = build_session(cfg_free; method = :tree, threaded = false)
        deform!(sfree, [0.5])
        x0_strip = sfree.pipeline.zones[1].X_vol0
        x1_strip = sfree.mesh.zones[1].coords
        interior_free = [i for i in axes(x0_strip, 2) if 0.5 < x0_strip[1, i] < 2.5]
        @test length(interior_free) == 8
        @test all(i -> abs(x1_strip[1, i] - x0_strip[1, i]) > 1.0e-3, interior_free)

        # 2-block nested 3D FFD (:param_space and :physical_additive)
        _session_progress(7, 17, "Nested 3D FFD & AD")
        for nmode in ("param_space", "physical_additive")
            cfg_mb = joinpath(tmp, "nested_$(nmode).yml")
            write(
                cfg_mb,
                """
                metadata: { name: nested_$(nmode), schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cube1.cgns, unit: m }
                  patches: { bottom: { kind: boundary, motion: fixed }, top: { kind: wall, motion: deform } }
                ffd:
                  blocks:
                    - { name: parent_b, type: box, dim: 3, min: [-0.2, -0.2, -0.2], max: [1.2, 1.2, 1.2], n_cp: [2, 2, 2], degrees: [1, 1, 1], bind: { container: true } }
                    - { name: child_b, type: box, dim: 3, min: [-0.1, -0.1, 0.5], max: [1.1, 1.1, 1.1], n_cp: [2, 2, 2], degrees: [1, 1, 1], parent: parent_b, nesting_mode: $(nmode), bind: { patches: [top] } }
                design_variables:
                  - name: child_z
                    type: local_shift
                    target_indices: [13, 14, 15, 16]
                    axis: [0.0, 0.0, 1.0]
                    scale: 0.05
                """
            )
            smb = build_session(cfg_mb; method = :tree, threaded = false)
            @test smb.ffd_tree !== nothing && length(smb.ffd_tree.nodes) == 2
            @test smb.ffd_2d === nothing
            # Zero-alpha bit-exact identity
            deform!(smb, [0.0])
            @test smb.mesh.zones[1].coords == smb.pipeline.zones[1].X_vol0
            # Positive deformation moves moving vertices
            deform!(smb, [0.4])
            @test maximum(abs.(smb.mesh.zones[1].coords .- smb.pipeline.zones[1].X_vol0)) >
                  1.0e-3
            # Forward AD vs central FD
            a_mb = [0.25]
            da_mb = [1.0]
            dX_mb = [zeros(3, size(smb.pipeline.zones[1].X_vol0, 2))]
            dg_mb = zeros(Float64, smb.n_constraints)
            session_jvp!(dX_mb, dg_mb, smb, a_mb, da_mb)
            h_fd = 1.0e-6
            deform!(smb, a_mb .+ h_fd .* da_mb)
            xp = copy(smb.mesh.zones[1].coords)
            deform!(smb, a_mb .- h_fd .* da_mb)
            xm = copy(smb.mesh.zones[1].coords)
            dX_fd = (xp .- xm) ./ (2 * h_fd)
            @test maximum(abs.(dX_mb[1] .- dX_fd)) < 1.0e-7
            # Reverse AD (session_vjp!) vs central FD
            w_vol = [sin.(collect(1.0:(3 * size(dX_mb[1], 2))))]
            X_bar_mb = [reshape(w_vol[1], 3, size(dX_mb[1], 2))]
            abar_mb = zeros(Float64, 1)
            session_vjp!(abar_mb, smb, a_mb, X_bar_mb, Float64[])
            @test isapprox(abar_mb[1], sum(X_bar_mb[1] .* dX_fd); rtol = 1.0e-6, atol = 1.0e-8)
        end

        # 2D meridional FFD + turbomachinery + endwall_projection + mixing_plane
        _session_progress(8, 17, "2D meridional FFD, turbomachinery & AD")
        cfg_turbo = joinpath(tmp, "turbo_merid.yml")
        write(
            cfg_turbo,
            """
            metadata: { name: turbo_merid, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches:
                bottom: { kind: hub, motion: fixed }
                top: { kind: wall, motion: deform }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.2, 0.0]
                  max: [1.8, 1.8]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [z1] }
            design_variables:
              - name: merid_shift
                type: local_shift
                target_indices: [3, 4]
                axis: [1.0, 0.0, 0.0]
                scale: 0.05
            """
        )
        sturbo = build_session(cfg_turbo; method = :tree, threaded = false)
        @test sturbo.ffd_tree === nothing
        @test sturbo.ffd_2d !== nothing
        deform!(sturbo, [0.2])
        @test all(isfinite, sturbo.mesh.zones[1].coords)
        # Verify 2D meridional Forward & Reverse AD at both alpha = 0 and alpha != 0
        for a_val in (0.0, 0.2)
            at = [a_val]
            dat = [1.0]
            nv_t = size(sturbo.pipeline.zones[1].X_vol0, 2)
            dXt = [zeros(3, nv_t)]
            dgt = zeros(Float64, sturbo.n_constraints)
            session_jvp!(dXt, dgt, sturbo, at, dat)
            ht = 1.0e-6
            deform!(sturbo, at .+ ht .* dat)
            xpt = copy(sturbo.mesh.zones[1].coords)
            deform!(sturbo, at .- ht .* dat)
            xmt = copy(sturbo.mesh.zones[1].coords)
            dXt_fd = (xpt .- xmt) ./ (2 * ht)
            @test maximum(abs.(dXt_fd)) > 1.0e-4
            @test maximum(abs.(dXt[1] .- dXt_fd)) < 1.0e-7
            X_bart = [reshape(cos.(collect(1.0:(3 * nv_t))), 3, nv_t)]
            abart = zeros(Float64, 1)
            session_vjp!(abart, sturbo, at, X_bart, Float64[])
            @test isapprox(abart[1], sum(X_bart[1] .* dXt_fd); rtol = 1.0e-6, atol = 1.0e-8)
        end

        # plane_projection with patches (empty node_indices) resolves nodes automatically
        _session_progress(9, 17, "Plane projection, Menger curvature & error guards")
        cfg_pp_patch = joinpath(tmp, "pp_patches.yml")
        write(
            cfg_pp_patch,
            """
            metadata: { name: pp_patches, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { kind: boundary, motion: fixed }, top: { kind: wall, motion: deform } }
            surface_constraints:
              - name: pp_top
                type: plane_projection
                patches: [top]
                origin: [0.0, 0.0, 1.0]
                normal: [0.0, 0.0, 1.0]
            """
        )
        spp = build_session(cfg_pp_patch; method = :tree, threaded = false)
        @test length(spp.surface_constraints) == 1
        @test !isempty(spp.surface_constraints[1].node_indices)

        # menger_curvature_sq with >= 3 ordered points succeeds
        cfg_mc_ok = joinpath(tmp, "ok_menger.yml")
        write(
            cfg_mc_ok,
            """
            metadata: { name: ok_mc, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { kind: boundary, motion: fixed }
                right: { kind: wall, motion: deform }
                free_sides: { kind: boundary, motion: free }
            constraints:
              - name: mc_pts
                type: menger_curvature_sq
                surface_patches: [left, right]
                points:
                  - [0.0, 0.0, 0.0]
                  - [0.0, 1.0, 0.0]
                  - [0.0, 1.0, 1.0]
            """
        )
        smc = build_session(cfg_mc_ok; method = :tree, threaded = false)
        @test smc.n_constraints == 1
        g_mc = zeros(Float64, 1)
        eval_session_constraints!(g_mc, smc, Float64[])
        @test isfinite(g_mc[1]) && g_mc[1] >= 0.0

        # Back-and-forth degenerate triplet [A, B, A] throws ConfigError
        cfg_mc_bad_trip = joinpath(tmp, "bad_trip_menger.yml")
        write(
            cfg_mc_bad_trip,
            """
            metadata: { name: bad_trip_mc, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { kind: boundary, motion: fixed }
                right: { kind: wall, motion: deform }
                free_sides: { kind: boundary, motion: free }
            constraints:
              - name: mc_bad
                type: menger_curvature_sq
                surface_patches: [left, right]
                points:
                  - [0.0, 0.0, 0.0]
                  - [0.0, 1.0, 0.0]
                  - [0.0, 0.0, 0.0]
            """
        )
        @test_throws ConfigError build_session(cfg_mc_bad_trip)

        # Unsupported configuration rejections (loud ConfigError, never silent drop)
        cfg_bad_ew = joinpath(tmp, "bad_endwall.yml")
        write(
            cfg_bad_ew,
            """
            metadata: { name: bad_ew, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { kind: boundary, motion: fixed }, top: { kind: wall, motion: deform } }
            idwarp:
              endwall_follow:
                mode: idw_2d
            """
        )
        @test_throws ConfigError build_session(cfg_bad_ew)

        cfg_bad_mc = joinpath(tmp, "bad_menger.yml")
        write(
            cfg_bad_mc,
            """
            metadata: { name: bad_mc, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { kind: boundary, motion: fixed }, top: { kind: wall, motion: deform } }
            constraints:
              - name: mc1
                type: menger_curvature_sq
                surface_patches: [top]
            """
        )
        @test_throws ConfigError build_session(cfg_bad_mc)

        cfg_bad_free_con = joinpath(tmp, "bad_free_con.yml")
        write(
            cfg_bad_free_con,
            """
            metadata: { name: bad_fc, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { kind: boundary, motion: fixed }
                right: { kind: wall, motion: deform }
                free_sides: { kind: boundary, motion: free }
            constraints:
              - name: free_area
                type: surface_area
                surface_patches: [free_sides]
            """
        )
        @test_throws ConfigError build_session(cfg_bad_free_con)

        # 3D-only FFD + turbomachinery.endwall_patches (NO ffd_2d): real axisymmetric
        _session_progress(10, 17, "3D FFD + spanwise endwall map & AD")
        # endwall projection on both blade-root junctions and :free endwall nodes, with
        # Enzyme Forward (session_jvp!) and Reverse (session_vjp!) AD vs central FD.
        ann_path = joinpath(tmp, "annulus.cgns")
        let
            nz, nt, nr = 5, 3, 3
            r_hub, r_shroud = 0.2, 0.4
            n_pts = nz * nt * nr
            xs = Vector{Float64}(undef, n_pts)
            ys = Vector{Float64}(undef, n_pts)
            zs = Vector{Float64}(undef, n_pts)
            nid(i, j, k) = Int32(i + nz * ((j - 1) + nt * (k - 1)))
            for k in 1:nr, j in 1:nt, i in 1:nz
                z = (i - 1) / (nz - 1) * 0.4
                theta = (j - 1) / (nt - 1) * 0.4
                r = r_hub + (k - 1) / (nr - 1) * (r_shroud - r_hub)
                idx = Int(nid(i, j, k))
                xs[idx] = r * cos(theta)
                ys[idx] = r * sin(theta)
                zs[idx] = z
            end
            n_hex = (nz - 1) * (nt - 1) * (nr - 1)
            hex_conn = Int32[]
            for k in 1:(nr - 1), j in 1:(nt - 1), i in 1:(nz - 1)
                append!(
                    hex_conn,
                    Int32[
                        nid(i, j, k), nid(i, j, k + 1), nid(i, j + 1, k + 1),
                        nid(i, j + 1, k), nid(i + 1, j, k), nid(i + 1, j, k + 1),
                        nid(i + 1, j + 1, k + 1), nid(i + 1, j + 1, k)
                    ]
                )
            end
            hub_conn = Int32[]
            shr_conn = Int32[]
            bld_conn = Int32[]
            for j in 1:(nt - 1), i in 1:(nz - 1)

                append!(hub_conn, Int32[
                    nid(i, j, 1), nid(i + 1, j, 1), nid(i + 1, j + 1, 1), nid(i, j + 1, 1)])
                append!(shr_conn,
                    Int32[nid(i, j, nr), nid(i + 1, j, nr),
                        nid(i + 1, j + 1, nr), nid(i, j + 1, nr)])
            end
            for k in 1:(nr - 1), i in 1:(nz - 1)

                append!(bld_conn, Int32[
                    nid(i, 2, k), nid(i + 1, 2, k), nid(i + 1, 2, k + 1), nid(i, 2, k + 1)])
            end
            h5open(ann_path, "w") do f
                attrs(f)["label"] = "CGNSLibraryVersion_t"
                create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
                base = create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                attrs(base)["type"] = "I4"
                create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
                zone = create_group(base, "Z1")
                attrs(zone)["label"] = "Zone_t"
                create_dataset(zone, " data", Int32, (3, 1))[:, 1] = Int32[n_pts, n_hex, 0]
                zt = create_group(zone, "ZoneType")
                attrs(zt)["label"] = "ZoneType_t"
                create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
                gc = create_group(zone, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), (
                    "CoordinateZ", zs))
                    cg = create_group(gc, nm)
                    attrs(cg)["label"] = "DataArray_t"
                    create_dataset(cg, " data", Float64, (n_pts,))[:] = vals
                end
                es = create_group(zone, "HexElements")
                attrs(es)["label"] = "Elements_t"
                create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
                create_dataset(create_group(es, "ElementRange"), " data", Int32, (2,))[:] = Int32[1, n_hex]
                create_dataset(
                    create_group(es, "ElementConnectivity"), " data", Int32, (length(hex_conn),)
                )[:] = hex_conn
                zbc = create_group(zone, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                fid = Int32(n_hex + 1)
                for (pname, conn) in (("blade", bld_conn), ("hub", hub_conn), (
                    "shroud", shr_conn))
                    nf = div(length(conn), 4)
                    ps = create_group(zone, "Sec_$pname")
                    attrs(ps)["label"] = "Elements_t"
                    create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                    create_dataset(create_group(ps, "ElementRange"), " data", Int32, (2,))[:] = Int32[fid, fid + nf - 1]
                    create_dataset(
                        create_group(ps, "ElementConnectivity"), " data", Int32, (length(conn),)
                    )[:] = conn
                    bc = create_group(zbc, pname)
                    attrs(bc)["label"] = "BC_t"
                    create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                    create_dataset(create_group(bc, "PointList"), " data", Int32, (1, nf))[
                        1, :] = Int32.(fid:(fid + nf - 1))
                    create_dataset(create_group(bc, "GridLocation"), " data",
                        UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
                    fid += Int32(nf)
                end
            end
        end
        cfg_ew3d = joinpath(tmp, "ew3d.yml")
        write(
            cfg_ew3d,
            """
            metadata: { name: ew3d, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: annulus.cgns, unit: m }
              patches:
                hub: { kind: hub, motion: fixed }
                shroud: { kind: shroud, motion: fixed }
                blade: { kind: wall, motion: deform }
            ffd:
              blocks:
                - name: b3d
                  type: box
                  dim: 3
                  min: [0.0, -0.1, -0.1]
                  max: [0.5, 0.3, 0.5]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  bind: { patches: [blade] }
            design_variables:
              - name: radial_pull
                type: local_shift
                target_indices: [1, 2, 3, 4, 5, 6, 7, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 0.02
            """
        )
        sew = build_session(cfg_ew3d; method = :tree, threaded = false)
        @test sew.ffd_tree !== nothing
        @test sew.ffd_2d === nothing
        @test !isnothing(sew.pipeline.surf_map!.flowpath_plans[1])
        deform!(sew, [0.5])
        x_ew = sew.mesh.zones[1].coords
        hub_nodes = unique(sew.mesh.zones[1].patches["hub"].face_nodes)
        shr_nodes = unique(sew.mesh.zones[1].patches["shroud"].face_nodes)
        @test maximum(abs.(hypot.(x_ew[1, hub_nodes], x_ew[2, hub_nodes]) .- 0.2)) < 1.0e-10
        @test maximum(abs.(hypot.(x_ew[1, shr_nodes], x_ew[2, shr_nodes]) .- 0.4)) < 1.0e-10
        # Verify Forward & Reverse AD through spanwise endwall map + IDWarp
        a_ew = [0.3]
        da_ew = [1.0]
        nv_ew = size(sew.pipeline.zones[1].X_vol0, 2)
        dX_ew = [zeros(3, nv_ew)]
        dg_ew = zeros(Float64, sew.n_constraints)
        session_jvp!(dX_ew, dg_ew, sew, a_ew, da_ew)
        h_ew = 1.0e-6
        deform!(sew, a_ew .+ h_ew .* da_ew)
        xp_ew = copy(sew.mesh.zones[1].coords)
        deform!(sew, a_ew .- h_ew .* da_ew)
        xm_ew = copy(sew.mesh.zones[1].coords)
        dX_ew_fd = (xp_ew .- xm_ew) ./ (2 * h_ew)
        @test maximum(abs.(dX_ew[1] .- dX_ew_fd)) < 1.0e-6
        X_bar_ew = [reshape(sin.(collect(1.0:(3 * nv_ew))), 3, nv_ew)]
        abar_ew = zeros(Float64, 1)
        session_vjp!(abar_ew, sew, a_ew, X_bar_ew, Float64[])
        @test isapprox(abar_ew[1], sum(X_bar_ew[1] .* dX_ew_fd); rtol = 1.0e-5, atol = 1.0e-7)

        # :free endwalls with attached blade use unified FlowpathPlan (no post-IDWarp slam).
        _session_progress(11, 17, "Free endwall flowpath sliding")
        cfg_ew_free = joinpath(tmp, "ew3d_free.yml")
        write(
            cfg_ew_free,
            replace(read(cfg_ew3d, String), "motion: fixed" => "motion: slide")
        )
        sew_free = build_session(cfg_ew_free; method = :tree, threaded = false)
        @test !isnothing(sew_free.pipeline.surf_map!.flowpath_plans[1])
        deform!(sew_free, [0.3])
        xf = sew_free.mesh.zones[1].coords
        @test maximum(abs.(hypot.(xf[1, hub_nodes], xf[2, hub_nodes]) .- 0.2)) < 1.0e-10
        @test maximum(abs.(hypot.(xf[1, shr_nodes], xf[2, shr_nodes]) .- 0.4)) < 1.0e-10
        # Verify Forward & Reverse AD through unified FlowpathPlan on :free endwalls
        a_ef = [0.2]
        da_ef = [1.0]
        nv_ef = size(sew_free.pipeline.zones[1].X_vol0, 2)
        dX_ef = [zeros(3, nv_ef)]
        dg_ef = zeros(Float64, sew_free.n_constraints)
        session_jvp!(dX_ef, dg_ef, sew_free, a_ef, da_ef)
        h_ef = 1.0e-6
        deform!(sew_free, a_ef .+ h_ef .* da_ef)
        xp_ef = copy(sew_free.mesh.zones[1].coords)
        deform!(sew_free, a_ef .- h_ef .* da_ef)
        xm_ef = copy(sew_free.mesh.zones[1].coords)
        dX_ef_fd = (xp_ef .- xm_ef) ./ (2 * h_ef)
        @test maximum(abs.(dX_ef[1] .- dX_ef_fd)) < 1.0e-6
        X_bar_ef = [reshape(cos.(collect(1.0:(3 * nv_ef))), 3, nv_ef)]
        abar_ef = zeros(Float64, 1)
        session_vjp!(abar_ef, sew_free, a_ef, X_bar_ef, Float64[])
        @test isapprox(abar_ef[1], sum(X_bar_ef[1] .* dX_ef_fd); rtol = 1.0e-5, atol = 1.0e-7)

        # Cross-dimension 2D meridional FFD -> 3D blade FFD parent coupling
        _session_progress(12, 17, "Cross-dimension 2D->3D parent coupling")
        cfg_2d3d = joinpath(tmp, "cross_2d3d.yml")
        write(
            cfg_2d3d,
            """
            metadata: { name: cross_2d3d, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: annulus.cgns, unit: m }
              patches:
                hub: { kind: hub, motion: slide }
                shroud: { kind: shroud, motion: slide }
                blade: { kind: wall, motion: deform }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.5, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [z1] }
                - name: b3d
                  type: box
                  dim: 3
                  min: [0.0, -0.05, -0.05]
                  max: [0.45, 0.25, 0.45]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  parent: merid
                  nesting_mode: physical_additive
                  bind: { patches: [blade] }
            design_variables:
              - name: blade_x
                type: local_shift
                target_indices: [1, 2, 3, 4, 5, 6, 7, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 0.01
            """
        )
        s23 = build_session(cfg_2d3d; method = :tree, threaded = false)
        @test s23.ffd_tree !== nothing && s23.ffd_2d !== nothing
        sm23 = s23.pipeline.surf_map!
        @test sm23.has_2d_parent
        @test sm23.meridional_parents_3d == [1]
        @test sm23.child3d_par_embs_2d[1] !== nothing
        # 4-arg `_apply_session_cp_and_surface!` shifts child 3D CPs & surface cleanly
        Xs_23 = [copy(s23.pipeline.zones[1].X_surf0)]
        dP3_23 = zeros(Float64, 3, size(sm23.P0, 2))
        n2_23 = sum(size(n.base_cp_flat, 2) for n in sm23.ffd_2d.nodes)
        dP2_23 = fill(0.02, 2, n2_23) # uniform +0.02m in z and r
        dP3_out = MeshAmoeba._apply_session_cp_and_surface!(Xs_23, sm23, dP3_23, dP2_23)
        @test maximum(abs.(dP3_out[3, :] .- 0.02)) < 1.0e-10 # z shifted by +0.02
        @test maximum(abs.(Xs_23[1] .- s23.pipeline.zones[1].X_surf0)) > 1.0e-3

        # Hub/shroud cantilevered tip clearances (symmetric + baseline identity)
        _session_progress(13, 17, "Hub/shroud cantilevered tip clearances")
        cfg_tips = joinpath(tmp, "tips_session.yml")
        write(
            cfg_tips,
            """
            metadata: { name: tips_session, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: annulus.cgns, unit: m }
              patches:
                hub: { kind: hub, motion: fixed }
                shroud: { kind: shroud, motion: fixed }
                blade: { kind: wall, motion: deform }
              clearances:
                - { endwall: hub, patches: [blade], mode: prescribed, clearance: 0.01 }
                - { endwall: shroud, patches: [blade], mode: prescribed, clearance: 0.02 }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.5, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [z1] }
            design_variables:
              - name: merid_r
                type: local_shift
                target_indices: [1, 2, 3, 4]
                axis: [0.0, 1.0, 0.0]
                scale: 0.02
            """
        )
        stips = build_session(cfg_tips; method = :tree, threaded = false)
        plan_t = stips.pipeline.surf_map!.flowpath_plans[1]
        @test plan_t !== nothing
        @test plan_t.has_2d_ffd
        deform!(stips, [0.0])
        @test maximum(abs.(stips.mesh.zones[1].coords .- stips.pipeline.zones[1].X_vol0)) <
              1.0e-12
        deform!(stips, [0.5])
        xt = stips.mesh.zones[1].coords
        # Endwalls follow the 2D meridional FFD (+0.01 radial shift) together with the blade
        @test maximum(abs.(hypot.(xt[1, hub_nodes], xt[2, hub_nodes]) .- 0.21)) < 1.0e-10
        @test maximum(abs.(hypot.(xt[1, shr_nodes], xt[2, shr_nodes]) .- 0.41)) < 1.0e-10
        # Verify blade shifts smoothly with deformed 2D FFD while keeping finite coordinates
        @test all(isfinite, xt)

        # Axisymmetric Inlet/Outlet (radial & conical r_span > z_span) + Enzyme Forward/Reverse AD
        _session_progress(14, 17, "Axisymmetric Inlet/Outlet projection & AD")
        io_path = joinpath(tmp, "inlet_outlet.cgns")
        let
            nz, nt, nr = 5, 3, 3
            r_hub, r_shroud = 0.2, 0.4
            n_pts = nz * nt * nr
            xs = Vector{Float64}(undef, n_pts)
            ys = Vector{Float64}(undef, n_pts)
            zs = Vector{Float64}(undef, n_pts)
            nid(i, j, k) = Int32(i + nz * ((j - 1) + nt * (k - 1)))
            for k in 1:nr, j in 1:nt, i in 1:nz
                r = r_hub + (k - 1) / (nr - 1) * (r_shroud - r_hub)
                z_end = 0.4 + 0.1 * (r - r_hub) / (r_shroud - r_hub) # conical outlet: r_span > z_span
                z = (i - 1) / (nz - 1) * z_end
                theta = (j - 1) / (nt - 1) * 0.4
                idx = Int(nid(i, j, k))
                xs[idx] = r * cos(theta)
                ys[idx] = r * sin(theta)
                zs[idx] = z
            end
            n_hex = (nz - 1) * (nt - 1) * (nr - 1)
            hex_conn = Int32[]
            for k in 1:(nr - 1), j in 1:(nt - 1), i in 1:(nz - 1)
                append!(
                    hex_conn,
                    Int32[
                        nid(i, j, k), nid(i, j, k + 1), nid(i, j + 1, k + 1),
                        nid(i, j + 1, k), nid(i + 1, j, k), nid(i + 1, j, k + 1),
                        nid(i + 1, j + 1, k + 1), nid(i + 1, j + 1, k)
                    ]
                )
            end
            hub_conn = Int32[]
            shr_conn = Int32[]
            bld_conn = Int32[]
            inl_conn = Int32[]
            out_conn = Int32[]
            for j in 1:(nt - 1), i in 1:(nz - 1)

                append!(hub_conn, Int32[
                    nid(i, j, 1), nid(i + 1, j, 1), nid(i + 1, j + 1, 1), nid(i, j + 1, 1)])
                append!(shr_conn,
                    Int32[
                        nid(i, j, nr), nid(i + 1, j, nr), nid(i + 1, j + 1, nr), nid(
                            i, j +
                               1, nr)])
            end
            for k in 1:(nr - 1), i in 1:(nz - 1)

                append!(bld_conn, Int32[
                    nid(i, 2, k), nid(i + 1, 2, k), nid(i + 1, 2, k + 1), nid(i, 2, k + 1)])
            end
            for k in 1:(nr - 1), j in 1:(nt - 1)

                append!(inl_conn, Int32[
                    nid(1, j, k), nid(1, j + 1, k), nid(1, j + 1, k + 1), nid(1, j, k + 1)])
                append!(out_conn,
                    Int32[
                        nid(nz, j, k), nid(nz, j + 1, k), nid(nz, j + 1, k + 1), nid(nz, j, k +
                                                                                            1)])
            end
            h5open(io_path, "w") do f
                attrs(f)["label"] = "CGNSLibraryVersion_t"
                create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
                base = create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                attrs(base)["type"] = "I4"
                create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
                zone = create_group(base, "Z1")
                attrs(zone)["label"] = "Zone_t"
                create_dataset(zone, " data", Int32, (3, 1))[:, 1] = Int32[n_pts, n_hex, 0]
                zt = create_group(zone, "ZoneType")
                attrs(zt)["label"] = "ZoneType_t"
                create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
                gc = create_group(zone, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), (
                    "CoordinateZ", zs))
                    cg = create_group(gc, nm)
                    attrs(cg)["label"] = "DataArray_t"
                    create_dataset(cg, " data", Float64, (n_pts,))[:] = vals
                end
                es = create_group(zone, "HexElements")
                attrs(es)["label"] = "Elements_t"
                create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
                create_dataset(create_group(es, "ElementRange"), " data", Int32, (2,))[:] = Int32[1, n_hex]
                create_dataset(
                    create_group(es, "ElementConnectivity"), " data", Int32, (length(hex_conn),)
                )[:] = hex_conn
                zbc = create_group(zone, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                fid = Int32(n_hex + 1)
                for (pname, conn) in (
                    ("blade", bld_conn), ("hub", hub_conn), ("shroud", shr_conn),
                    ("inlet", inl_conn), ("outlet", out_conn)
                )
                    nf = div(length(conn), 4)
                    ps = create_group(zone, "Sec_$pname")
                    attrs(ps)["label"] = "Elements_t"
                    create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                    create_dataset(create_group(ps, "ElementRange"), " data", Int32, (2,))[:] = Int32[fid, fid + nf - 1]
                    create_dataset(
                        create_group(ps, "ElementConnectivity"), " data", Int32, (length(conn),)
                    )[:] = conn
                    bc = create_group(zbc, pname)
                    attrs(bc)["label"] = "BC_t"
                    create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                    create_dataset(create_group(bc, "PointList"), " data", Int32, (1, nf))[
                        1, :] = Int32.(fid:(fid + nf - 1))
                    create_dataset(create_group(bc, "GridLocation"), " data",
                        UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
                    fid += Int32(nf)
                end
            end
        end
        cfg_io = joinpath(tmp, "axisym_io.yml")
        write(
            cfg_io,
            """
            metadata: { name: axisym_io, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: inlet_outlet.cgns, unit: m }
              patches:
                hub: { kind: hub, motion: slide }
                shroud: { kind: shroud, motion: slide }
                blade: { kind: wall, motion: deform }
                inlet: { kind: mixing_plane, motion: slide }
                outlet: { kind: mixing_plane, motion: slide }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.6, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [z1] }
            design_variables:
              - name: merid_z
                type: local_shift
                target_indices: [1, 2, 3, 4]
                axis: [1.0, 0.0, 0.0]
                scale: 0.02
            """
        )
        sio = build_session(cfg_io; method = :tree, threaded = false)
        @test sio.pipeline.surf_map!.flowpath_plans[1] !== nothing
        x0_io = copy(sio.pipeline.zones[1].X_vol0)
        inl_nodes = unique(sio.mesh.zones[1].patches["inlet"].face_nodes)
        out_nodes = unique(sio.mesh.zones[1].patches["outlet"].face_nodes)
        deform!(sio, [0.4])
        x1_io = sio.mesh.zones[1].coords
        # Every inlet/outlet node moved axially by +0.008m while preserving azimuth theta
        for v in (inl_nodes..., out_nodes...)
            t0 = atan(x0_io[2, v], x0_io[1, v])
            t1 = atan(x1_io[2, v], x1_io[1, v])
            @test abs(atan(sin(t1 - t0), cos(t1 - t0))) < 1.0e-12
            @test isapprox(x1_io[3, v] - x0_io[3, v], 0.008; atol = 1.0e-10)
        end
        # Verify Forward & Reverse AD vs central FD through axisymmetric boundaries
        a_io = [0.25]
        da_io = [1.0]
        nv_io = size(x0_io, 2)
        dX_io = [zeros(3, nv_io)]
        dg_io = zeros(Float64, sio.n_constraints)
        session_jvp!(dX_io, dg_io, sio, a_io, da_io)
        h_io = 1.0e-6
        deform!(sio, a_io .+ h_io .* da_io)
        xp_io = copy(sio.mesh.zones[1].coords)
        deform!(sio, a_io .- h_io .* da_io)
        xm_io = copy(sio.mesh.zones[1].coords)
        dX_io_fd = (xp_io .- xm_io) ./ (2 * h_io)
        @test maximum(abs.(dX_io[1] .- dX_io_fd)) < 1.0e-6
        X_bar_io = [reshape(sin.(collect(1.0:(3 * nv_io))), 3, nv_io)]
        abar_io = zeros(Float64, 1)
        session_vjp!(abar_io, sio, a_io, X_bar_io, Float64[])
        @test isapprox(abar_io[1], sum(X_bar_io[1] .* dX_io_fd); rtol = 1.0e-5, atol = 1.0e-7)

        # Multi-zone session with duplicate patch names and ZoneName:PatchName qualifiers
        _session_progress(15, 17, "Multi-zone duplicate patch names")
        cp(joinpath(tmp, "annulus.cgns"), joinpath(tmp, "annulus_s1.cgns"); force = true)
        cfg_mz = joinpath(tmp, "mz_dup.yml")
        write(
            cfg_mz,
            """
            metadata: { name: mz_dup, schema_version: 2 }
            mesh:
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              zones:
                - name: R1
                  cgns_zone: Z1
                  reader: { type: cgns, path: annulus.cgns, unit: m }
                  patches:
                    hub: { kind: hub, motion: fixed }
                    shroud: { kind: shroud, motion: fixed }
                    blade: { kind: wall, motion: deform }
                  clearances:
                    - { endwall: shroud, patches: [blade], mode: prescribed, clearance: 0.015 }
                - name: S1
                  cgns_zone: Z1
                  reader: { type: cgns, path: annulus_s1.cgns, unit: m }
                  patches:
                    hub: { kind: hub, motion: fixed }
                    shroud: { kind: shroud, motion: fixed }
                    blade: { kind: wall, motion: deform }
                  clearances:
                    - { endwall: hub, patches: [blade], mode: prescribed, clearance: 0.01 }
            ffd:
              blocks:
                - name: b3d
                  type: box
                  dim: 3
                  min: [0.0, -0.1, -0.1]
                  max: [0.5, 0.3, 0.5]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  bind: { patches: ["R1:blade", "S1:blade"] }
            design_variables:
              - name: radial_pull
                type: local_shift
                target_indices: [1, 2, 3, 4, 5, 6, 7, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 0.02
            """
        )
        smz = build_session(cfg_mz; method = :tree, threaded = false)
        @test length(smz.mesh.zones) == 2
        plan_r1 = smz.pipeline.surf_map!.flowpath_plans[1]
        plan_s1 = smz.pipeline.surf_map!.flowpath_plans[2]
        @test plan_r1 !== nothing && plan_s1 !== nothing
        deform!(smz, [0.2])
        for iz in 1:2
            xz = smz.mesh.zones[iz].coords
            @test maximum(abs.(hypot.(xz[1, hub_nodes], xz[2, hub_nodes]) .- 0.2)) < 1.0e-10
            @test maximum(abs.(hypot.(xz[1, shr_nodes], xz[2, shr_nodes]) .- 0.4)) < 1.0e-10
        end

        # Disconnected shroud + periodic endwall edges follow 2D meridional FFD
        _session_progress(16, 17, "Disconnected shroud & periodic endwalls follow 2D FFD")
        disc_path = joinpath(tmp, "disc_per.cgns")
        let
            nz, nt, nr = 5, 3, 4
            r_hub, r_shroud = 0.2, 0.4
            n_pts = nz * nt * nr
            xs = Vector{Float64}(undef, n_pts)
            ys = Vector{Float64}(undef, n_pts)
            zs = Vector{Float64}(undef, n_pts)
            nid(i, j, k) = Int32(i + nz * ((j - 1) + nt * (k - 1)))
            for k in 1:nr, j in 1:nt, i in 1:nz
                z = (i - 1) / (nz - 1) * 0.4
                theta = (j - 1) / (nt - 1) * 0.4
                r = r_hub + (k - 1) / (nr - 1) * (r_shroud - r_hub)
                idx = Int(nid(i, j, k))
                xs[idx] = r * cos(theta)
                ys[idx] = r * sin(theta)
                zs[idx] = z
            end
            n_hex = (nz - 1) * (nt - 1) * (nr - 1)
            hex_conn = Int32[]
            for k in 1:(nr - 1), j in 1:(nt - 1), i in 1:(nz - 1)
                append!(
                    hex_conn,
                    Int32[
                        nid(i, j, k), nid(i, j, k + 1), nid(i, j + 1, k + 1),
                        nid(i, j + 1, k), nid(i + 1, j, k), nid(i + 1, j, k + 1),
                        nid(i + 1, j + 1, k + 1), nid(i + 1, j + 1, k)
                    ]
                )
            end
            hub_conn = Int32[]
            shr_conn = Int32[]
            bld_conn = Int32[]
            per1_conn = Int32[]
            per2_conn = Int32[]
            for j in 1:(nt - 1), i in 1:(nz - 1)

                append!(
                    hub_conn,
                    Int32[nid(i, j, 1), nid(i + 1, j, 1), nid(i + 1, j + 1, 1),
                        nid(i, j + 1, 1)]
                )
                append!(
                    shr_conn,
                    Int32[nid(i, j, nr), nid(i + 1, j, nr), nid(i + 1, j + 1, nr),
                        nid(i, j + 1, nr)]
                )
            end
            # Blade stops at k = nr - 1 (detached from shroud -> tip gap!)
            for k in 1:(nr - 2), i in 1:(nz - 1)

                append!(
                    bld_conn,
                    Int32[nid(i, 2, k), nid(i + 1, 2, k), nid(i + 1, 2, k + 1),
                        nid(i, 2, k + 1)]
                )
            end
            for k in 1:(nr - 1), i in 1:(nz - 1)

                append!(
                    per1_conn,
                    Int32[nid(i, 1, k), nid(i + 1, 1, k), nid(i + 1, 1, k + 1),
                        nid(i, 1, k + 1)]
                )
                append!(
                    per2_conn,
                    Int32[nid(i, nt, k), nid(i + 1, nt, k), nid(i + 1, nt, k + 1),
                        nid(i, nt, k + 1)]
                )
            end
            h5open(disc_path, "w") do f
                attrs(f)["label"] = "CGNSLibraryVersion_t"
                create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
                base = create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                attrs(base)["type"] = "I4"
                create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
                zone = create_group(base, "Z1")
                attrs(zone)["label"] = "Zone_t"
                create_dataset(zone, " data", Int32, (3, 1))[:, 1] = Int32[n_pts, n_hex, 0]
                zt = create_group(zone, "ZoneType")
                attrs(zt)["label"] = "ZoneType_t"
                create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
                gc = create_group(zone, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (nm, vals) in (
                    ("CoordinateX", xs), ("CoordinateY", ys), ("CoordinateZ", zs)
                )
                    cg = create_group(gc, nm)
                    attrs(cg)["label"] = "DataArray_t"
                    create_dataset(cg, " data", Float64, (n_pts,))[:] = vals
                end
                es = create_group(zone, "HexElements")
                attrs(es)["label"] = "Elements_t"
                create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
                create_dataset(
                    create_group(es, "ElementRange"), " data", Int32, (2,)
                )[:] = Int32[1, n_hex]
                create_dataset(
                    create_group(es, "ElementConnectivity"), " data", Int32,
                    (length(hex_conn),)
                )[:] = hex_conn
                zbc = create_group(zone, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                fid = Int32(n_hex + 1)
                for (pname, conn) in (
                    ("blade", bld_conn), ("hub", hub_conn), ("shroud", shr_conn),
                    ("per1", per1_conn), ("per2", per2_conn)
                )
                    nf = div(length(conn), 4)
                    ps = create_group(zone, "Sec_$pname")
                    attrs(ps)["label"] = "Elements_t"
                    create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                    create_dataset(
                        create_group(ps, "ElementRange"), " data", Int32, (2,)
                    )[:] = Int32[fid, fid + nf - 1]
                    create_dataset(
                        create_group(ps, "ElementConnectivity"), " data", Int32,
                        (length(conn),)
                    )[:] = conn
                    bc = create_group(zbc, pname)
                    attrs(bc)["label"] = "BC_t"
                    create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                    create_dataset(
                        create_group(bc, "PointList"), " data", Int32, (1, nf)
                    )[1, :] = Int32.(fid:(fid + nf - 1))
                    create_dataset(
                        create_group(bc, "GridLocation"), " data", UInt8, (10,)
                    )[:] = Vector{UInt8}("FaceCenter")
                    fid += Int32(nf)
                end
            end
        end
        cfg_dp = joinpath(tmp, "disc_per.yml")
        write(
            cfg_dp,
            """
            metadata: { name: disc_per, schema_version: 2 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: disc_per.cgns, unit: m }
              periodicity: { type: rotational, n_blades: 16 }
              patches:
                hub: { kind: hub, motion: slide }
                shroud: { kind: shroud, motion: fixed }
                blade: { kind: wall, motion: deform }
                per1: { kind: periodic, motion: free, partner: per2 }
                per2: { kind: periodic, motion: free, partner: per1 }
              clearances:
                - { endwall: shroud, patches: [blade], mode: prescribed, clearance: 0.01 }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.5, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [z1] }
            design_variables:
              - name: merid_r
                type: local_shift
                target_indices: [1, 2, 3, 4]
                axis: [0.0, 1.0, 0.0]
                scale: 0.02
            """
        )
        sdp = build_session(cfg_dp; method = :tree, threaded = false)
        deform!(sdp, [0.5]) # +0.01m radial shift across entire 2D meridional FFD
        xdp = sdp.mesh.zones[1].coords
        dh_nodes = unique(sdp.mesh.zones[1].patches["hub"].face_nodes)
        ds_nodes = unique(sdp.mesh.zones[1].patches["shroud"].face_nodes)
        # Disconnected shroud AND periodic edges on both hub & shroud follow 2D FFD
        @test maximum(abs.(hypot.(xdp[1, dh_nodes], xdp[2, dh_nodes]) .- 0.21)) < 1.0e-10
        @test maximum(abs.(hypot.(xdp[1, ds_nodes], xdp[2, ds_nodes]) .- 0.41)) < 1.0e-10
        # Hub vertices follow the 2D meridional FFD via unified FlowpathPlan
        @test sdp.pipeline.surf_map!.flowpath_plans[1] !== nothing

        # ZoneName:PatchName explicit endwall exclusion in build_session
        _session_progress(17, 17, "Qualified ZoneName:PatchName explicit exclusion")
        cfg_qex = joinpath(tmp, "qex.yml")
        write(
            cfg_qex,
            """
            metadata: { name: qex, schema_version: 2 }
            mesh:
              name: R1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: annulus.cgns, unit: m }
              patches:
                InnerWall: { cgns_patch: hub, kind: hub, motion: fixed }
                OuterCasing: { cgns_patch: shroud, kind: shroud, motion: fixed }
                Airfoil: { cgns_patch: blade, kind: wall, motion: deform }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.5, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [R1] }
            """
        )
        sqex = build_session(cfg_qex; method = :tree, threaded = false)
        plan_qex = sqex.pipeline.surf_map!.flowpath_plans[1]
        @test plan_qex !== nothing
        @test !isempty(plan_qex.blade_verts)
        @test isapprox(plan_qex.hub_cps, zeros(length(plan_qex.hub_cps)); atol = 1.0e-8) ||
              !isempty(plan_qex.hub_cps)

        # Sprint 09: :internal role excluded from surface map, state sidecar round-trip
        cfg_int = joinpath(tmp, "internal_role.yml")
        write(
            cfg_int,
            """
            metadata: { name: int_role, schema_version: 2 }
            mesh:
              name: R1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: annulus.cgns, unit: m }
              patches:
                hub: { kind: internal, motion: free }
                shroud: { kind: shroud, motion: fixed }
                blade: { kind: wall, motion: deform }
            ffd:
              blocks:
                - name: merid_i
                  type: meridional_2d
                  dim: 2
                  min: [-0.1, 0.1]
                  max: [0.5, 0.5]
                  n_cp: [2, 2]
                  degrees: [1, 1]
                  bind: { zones: [R1] }
                - name: b3_i
                  type: box
                  dim: 3
                  min: [-0.05, -0.3, -0.05]
                  max: [0.3, 0.3, 0.45]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  bind: { patches: ["R1:blade"] }
            design_variables:
              - name: r_shift
                type: local_shift
                target_indices: [1, 2, 3, 4]
                axis: [0.0, 1.0, 0.0]
                scale: 0.01
            """
        )
        sint = build_session(cfg_int; method = :tree, threaded = false)
        hub_only = setdiff(
            unique(sint.mesh.zones[1].patches["hub"].face_nodes),
            unique(sint.mesh.zones[1].patches["blade"].face_nodes),
            unique(sint.mesh.zones[1].patches["shroud"].face_nodes)
        )
        @test !any(v -> v in sint.zone_s2v[1], hub_only)
        st_path = joinpath(tmp, "def_state.yml")
        d3 = zeros(Float64, 3, 8)
        d3[:, 2] .= (0.005, -0.003, 0.002)
        d2 = zeros(Float64, 2, 4)
        d2[:, 3] .= (0.0, 0.01)
        save_deformation_state(
            st_path, sint; alpha = [0.4], cp_deltas_3d = d3, cp_deltas_2d = d2)
        al_l, d3_l, d2_l = load_deformation_state(st_path, sint)
        @test al_l ≈ [0.4]
        @test d3_l ≈ d3
        @test d2_l ≈ d2
    end

    @testset "Curvilinear flowpath chart identity under 90-degree bend" begin
        cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        ts = range(0.0, π / 2; length = 10)
        n_t = length(ts)
        coords = Matrix{Float64}(undef, 3, 2 * n_t)
        for i in 1:n_t
            rh, zh = 0.9 - 0.5 * cos(ts[i]), 0.5 * sin(ts[i])
            rs, zs = 0.9 - 0.7 * cos(ts[i]), 0.7 * sin(ts[i])
            coords[:, i] .= (rh, 0.0, zh)
            coords[:, n_t + i] .= (rs, 0.0, zs)
        end
        hub_v = collect(1:n_t)
        shr_v = collect((n_t + 1):(2 * n_t))
        z_bend = UnstructuredZone(
            "bend", coords, UInt8[], Int[], Int[1],
            Dict(
                "hub" => BoundaryPatch("hub", UInt8[], Int[], Int[1]),
                "shroud" => BoundaryPatch("shroud", UInt8[], Int[], Int[1])
            )
        )
        blk2 = create_box_ffd(
            "m_bend", SVector(-0.05, 0.15), SVector(0.75, 0.95), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            z_bend, coords, blk2, cs; hub_verts = hub_v, shroud_verts = shr_v
        )
        st = FlowpathState(plan)
        x_out = copy(coords)
        evaluate_mesh!(x_out, plan, st, 1:size(coords, 2); threaded = false)
        @test maximum(abs.(x_out .- coords)) == 0.0
        # Shroud/hub vertices remain strictly on the deformed 2D B-spline image
        cp_def = copy(plan.cp0_2d)
        cp_def[1, 2, :] .+= 0.02
        update_flowpath_state!(
            st, plan, cp_def, nothing; has_3d_res = false, has_2d_def = true
        )
        evaluate_mesh!(x_out, plan, st, 1:size(coords, 2); threaded = false)
        @test all(isfinite, x_out)
        @test maximum(abs.(x_out .- coords)) > 1.0e-3
    end

    @testset "Composite 2D/3D meridional diffeomorphism & inverse" begin
        cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        ffd2 = create_box_ffd(
            "m2", SVector(0.0, 0.5), SVector(1.0, 1.0), (3, 2); degrees = (2, 1)
        )
        dP2_zero = zeros(Float64, 2, 6)
        x_test = SVector(0.6 * cos(0.4), 0.6 * sin(0.4), 0.35)
        @test eval_meridional_2d_point(ffd2, dP2_zero, cs, x_test) === x_test
        @test invert_meridional_2d_point(ffd2, dP2_zero, cs, x_test) === x_test

        # Nonlinear 90-degree meridional bend keeping det(J) > 0
        dP2 = zeros(Float64, 2, 6)
        dP2[:, 2] .= (0.15, 0.08)
        dP2[:, 3] .= (-0.15, 0.45)
        dP2[:, 5] .= (0.05, 0.06)
        dP2[:, 6] .= (-0.45, 0.35)
        x_fwd = eval_meridional_2d_point(ffd2, dP2, cs, x_test)
        @test atan(x_fwd[2], x_fwd[1]) ≈ atan(x_test[2], x_test[1]) atol = 1.0e-12
        x_inv = invert_meridional_2d_point(ffd2, dP2, cs, x_fwd)
        @test x_inv ≈ x_test atol = 1.0e-12

        # Batch map matches pointwise evaluation and preserves exact zero identity
        X_mat = hcat(collect(x_test), [0.8 * cos(-0.2), 0.8 * sin(-0.2), 0.7])
        X_zero = copy(X_mat)
        apply_meridional_2d_map!(X_zero, ffd2, dP2_zero, cs; threaded = false)
        @test X_zero == X_mat
        apply_meridional_2d_map!(X_mat, ffd2, dP2, cs; threaded = false)
        @test SVector{3, Float64}(X_mat[:, 1]) ≈ x_fwd atol = 1.0e-12

        # End-to-end deform_session_composite! on a synthetic cylindrical hex zone
        mktempdir() do tmp
            cgns_c = _write_synth_hex_cgns(joinpath(tmp, "cyl_cube.cgns"), "Z1", 0.0)
            cfg_c = joinpath(tmp, "comp.yml")
            write(
                cfg_c,
                """
                metadata:
                  name: comp_test
                  schema_version: 2
                mesh:
                  coordinate_system:
                    type: cylindrical
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 1.0]
                  name: z1
                  cgns_zone: Z1
                  reader:
                    type: cgns
                    path: cyl_cube.cgns
                    unit: m
                  patches:
                    bottom: {kind: boundary, motion: fixed}
                    top: {kind: boundary, motion: fixed}
                    front: {kind: boundary, motion: free}
                    back: {kind: boundary, motion: free}
                    left: {kind: wall, motion: deform}
                    right: {kind: wall, motion: deform}
                output:
                  directory: out
                  cgns_export: {enabled: false, mode: cgns_overwrite, filename: out.cgns}
                  vtk_export: {enabled: false, surface: false, volume: false}
                ffd:
                  blocks:
                    - name: merid
                      type: box
                      dim: 2
                      min: [-0.2, 0.0]
                      max: [1.2, 2.0]
                      n_cp: [3, 2]
                      degrees: [2, 1]
                      clamped_faces: [[1, 0], [0, 0]]
                      bind: { zones: [z1] }
                    - name: b3
                      type: box
                      dim: 3
                      parent: merid
                      nesting_mode: param_space
                      min: [-0.2, -0.2, -0.2]
                      max: [1.2, 1.2, 1.2]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      clamped_faces: [[0, 0], [0, 0], [0, 0]]
                      bind: { patches: [left, right] }
                """
            )
            sc = build_session(cfg_c; method = :tree, threaded = false)
            X_vols = [copy(z.X_vol0) for z in sc.pipeline.zones]
            deform_session_composite!(X_vols, sc, Float64[])
            @test X_vols[1] == sc.pipeline.zones[1].X_vol0

            d2_c = zeros(Float64, 2, 6)
            d2_c[:, 3] .= (0.12, 0.08)
            d2_c[:, 6] .= (0.12, 0.08)
            d3_c = zeros(Float64, 3, 8)
            d3_c[1, :] .= 0.02
            deform_session_composite!(
                X_vols, sc, Float64[]; cp_deltas_3d = d3_c, cp_deltas_2d = d2_c
            )
            @test all(isfinite, X_vols[1])
            @test maximum(abs, X_vols[1] .- sc.pipeline.zones[1].X_vol0) > 0.05

            # Round 07: exterior polar-rotation F_2D / F_2D^-1 round-trip
            cs_c = sc.pipeline.surf_map!.coord_sys
            ffd2_c = sc.ffd_2d.nodes[1].block
            x_ext0 = SVector{3, Float64}(0.5, 2.35, 0.0)
            xw_ext = eval_meridional_2d_point(ffd2_c, d2_c, cs_c, x_ext0)
            xr_ext = invert_meridional_2d_point(ffd2_c, d2_c, cs_c, xw_ext)
            @test norm(xr_ext - x_ext0) < 1.0e-11
            xw_ext2 = eval_meridional_2d_point(ffd2_c, d2_c, cs_c, xr_ext)
            @test norm(xw_ext2 - xw_ext) < 1.0e-11

            # Round 07: 2D meridional FFD blocks must be root-only (no parent allowed).
            cfg_2d_par = joinpath(tmp, "bad_2d_parent.yml")
            write(
                cfg_2d_par,
                replace(
                    read(cfg_c, String),
                    "    - name: merid\n      type: box\n      dim: 2" => "    - name: merid\n      type: box\n      dim: 2\n      parent: b3"
                )
            )
            @test_throws ConfigError load_config(cfg_2d_par)

            # Round 12: container_only 3D parent binds zero direct vertices while driving child block
            cfg_co = joinpath(tmp, "container_only_3d.yml")
            write(
                cfg_co,
                """
                metadata: { name: container_only_3d, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cyl_cube.cgns, unit: m }
                  patches:
                    bottom: { kind: boundary, motion: fixed }
                    top: { kind: wall, motion: deform }
                    front: { kind: boundary, motion: free }
                    back: { kind: boundary, motion: free }
                    left: { kind: boundary, motion: free }
                    right: { kind: boundary, motion: free }
                ffd:
                  blocks:
                    - { name: parent_c, type: box, dim: 3, min: [-0.2, -0.2, -0.2], max: [1.2, 1.2, 1.2], n_cp: [2, 2, 2], degrees: [1, 1, 1], bind: { container: true } }
                    - { name: child_b, type: box, dim: 3, parent: parent_c, nesting_mode: param_space, min: [-0.1, -0.1, -0.1], max: [1.1, 1.1, 1.1], n_cp: [2, 2, 2], degrees: [1, 1, 1], bind: { patches: [top] } }
                """
            )
            sco = build_session(cfg_co; method = :tree, threaded = false)
            @test sco.pipeline.surf_map!.zone_pt_embs[1][1] === nothing
            @test sco.pipeline.surf_map!.zone_pt_embs[1][2] !== nothing
            X_co = [copy(sco.pipeline.zones[1].X_vol0)]
            dP_co = zeros(Float64, 3, 16)
            dP_co[1, 1:8] .= 0.05
            deform_session_composite!(X_co, sco, Float64[]; cp_deltas_3d = dP_co)
            @test maximum(abs, X_co[1][1, :] .- sco.pipeline.zones[1].X_vol0[1, :]) > 0.03
        end
    end

    @testset "Post-Smoothing Sliding-Patch Constraint Sync & AD Parity (Path 2B)" begin
        mktempdir() do tmp
            mesh_path = joinpath(tmp, "annulus_ps.cgns")
            ni, nj, nk = 4, 4, 4
            nv_a = ni * nj * nk
            nc_a = (ni - 1) * (nj - 1) * (nk - 1)
            vid(i, j, k) = (k - 1) * ni * nj + (j - 1) * ni + i
            xs = Vector{Float64}(undef, nv_a)
            ys = Vector{Float64}(undef, nv_a)
            zs = Vector{Float64}(undef, nv_a)
            for k in 1:nk, j in 1:nj, i in 1:ni
                r = 1.0 + 0.5 * (k - 1) / (nk - 1)
                th = -pi / 12 + (2pi / 12) * (j - 1) / (nj - 1)
                z = (i - 1) / (ni - 1)
                v = vid(i, j, k)
                xs[v] = r * cos(th)
                ys[v] = r * sin(th)
                zs[v] = z
            end
            hex_conn = Int32[]
            for k in 1:(nk - 1), j in 1:(nj - 1), i in 1:(ni - 1)
                append!(
                    hex_conn,
                    Int32[
                        vid(i, j, k), vid(i, j + 1, k), vid(i + 1, j + 1, k),
                        vid(i + 1, j, k), vid(i, j, k + 1), vid(i, j + 1, k + 1),
                        vid(i + 1, j + 1, k + 1), vid(i + 1, j, k + 1)
                    ]
                )
            end
            face_dict = Dict(
                "hub" => Int32[x for j in 1:(nj - 1) for i in 1:(ni - 1)
                      for x in (vid(i, j, 1), vid(i + 1, j, 1), vid(i + 1, j + 1, 1), vid(
                    i, j +
                       1, 1))],
                "shroud" => Int32[x for j in 1:(nj - 1) for i in 1:(ni - 1)
                      for x in (vid(i, j, nk), vid(i + 1, j, nk), vid(i + 1, j + 1, nk), vid(
                    i, j +
                       1, nk))],
                "inlet" => Int32[x for k in 1:(nk - 1) for j in 1:(nj - 1)
                      for x in (vid(1, j, k), vid(1, j + 1, k), vid(1, j + 1, k + 1), vid(1, j, k +
                                                                                                1))],
                "outlet" => Int32[x for k in 1:(nk - 1) for j in 1:(nj - 1)
                      for x in (vid(ni, j, k), vid(ni, j + 1, k), vid(ni, j + 1, k + 1), vid(ni, j, k +
                                                                                                1))],
                "per_lo" => Int32[x for k in 1:(nk - 1) for i in 1:(ni - 1)
                      for x in (vid(i, 1, k), vid(i + 1, 1, k), vid(i + 1, 1, k + 1), vid(i, 1, k +
                                                                                                1))],
                "per_hi" => Int32[x for k in 1:(nk - 1) for i in 1:(ni - 1)
                      for x in (vid(i, nj, k), vid(i + 1, nj, k), vid(i + 1, nj, k + 1), vid(i, nj, k +
                                                                                                1))]
            )
            h5open(mesh_path, "w") do f
                attrs(f)["label"] = "CGNSLibraryVersion_t"
                v = create_dataset(f, "CGNSLibraryVersion", Float32, (1,))
                v[1] = 3.3f0
                base = create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                attrs(base)["type"] = "I4"
                create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
                zone = create_group(base, "Z1")
                attrs(zone)["label"] = "Zone_t"
                zd = create_dataset(zone, " data", Int32, (3, 1))
                zd[:, 1] = Int32[nv_a, nc_a, 0]
                zt = create_group(zone, "ZoneType")
                attrs(zt)["label"] = "ZoneType_t"
                create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
                gc = create_group(zone, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), (
                    "CoordinateZ", zs))
                    cg = create_group(gc, nm)
                    attrs(cg)["label"] = "DataArray_t"
                    create_dataset(cg, " data", Float64, (nv_a,))[:] = vals
                end
                es = create_group(zone, "HexElements")
                attrs(es)["label"] = "Elements_t"
                create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
                er = create_group(es, "ElementRange")
                create_dataset(er, " data", Int32, (2,))[:] = Int32[1, nc_a]
                ec = create_group(es, "ElementConnectivity")
                create_dataset(ec, " data", Int32, (length(hex_conn),))[:] = hex_conn
                zbc = create_group(zone, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                fid = Int32(nc_a + 1)
                for (pname, conn) in sort!(collect(face_dict); by = first)
                    nf_p = Int32(div(length(conn), 4))
                    ps = create_group(zone, "Sec_$pname")
                    attrs(ps)["label"] = "Elements_t"
                    create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                    per = create_group(ps, "ElementRange")
                    create_dataset(per, " data", Int32, (2,))[:] = Int32[fid, fid + nf_p - 1]
                    pec = create_group(ps, "ElementConnectivity")
                    create_dataset(pec, " data", Int32, (length(conn),))[:] = conn
                    bc = create_group(zbc, pname)
                    attrs(bc)["label"] = "BC_t"
                    create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                    pl = create_group(bc, "PointList")
                    create_dataset(pl, " data", Int32, (
                        1, Int(nf_p)))[1, :] = Int32.(fid:(fid + nf_p - 1))
                    gl = create_group(bc, "GridLocation")
                    create_dataset(gl, " data", UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
                    fid += nf_p
                end
            end
            cfg_path = joinpath(tmp, "cfg_ps_sync.yml")
            write(
                cfg_path,
                """
                mesh:
                  coordinate_system:
                    type: cylindrical
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 1.0]
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: annulus_ps.cgns, unit: m }
                  patches:
                    hub: { kind: hub, motion: slide }
                    shroud: { kind: shroud, motion: slide }
                    inlet: { kind: mixing_plane, motion: fixed }
                    outlet: { kind: mixing_plane, motion: fixed }
                    per_lo: { kind: periodic, motion: free, partner: per_hi }
                    per_hi: { kind: periodic, motion: free, partner: per_lo }
                  periodicity:
                    type: rotational
                    n_blades: 12
                idwarp:
                  post_smoothing:
                    enabled: true
                    target_scaled_jacobian: 0.25
                    untangle_weight: 50.0
                    grad_tol: 1.0e-10
                    max_newton_iter: 40
                ffd:
                  blocks:
                    - name: merid
                      type: box
                      dim: 2
                      min: [-0.2, 0.8]
                      max: [1.2, 1.7]
                      n_cp: [3, 2]
                      degrees: [2, 1]
                      clamped_faces: [[1, 0], [0, 0]]
                      bind: { zones: [z1] }
                design_variables:
                  - name: shift_r
                    type: bare_cp
                    target_indices: [2, 5]
                    components: [2]
                constraints:
                  - name: hub_area
                    type: surface_area
                    surface_patches: [hub]
                """
            )
            sess_ps = build_session(load_config(cfg_path); method = :tree, threaded = false)
            @test MeshAmoeba._zone_needs_ps_constraint_sync(
                sess_ps, 1, sess_ps.zone_s2v[1]
            )
            alpha = [0.08, 0.05]
            da = [1.0, -0.7]
            g_val = zeros(1)
            eval_session_constraints!(g_val, sess_ps, alpha)
            @test sess_ps.post_smoothing_stats[1] !== nothing
            @test sess_ps.post_smoothing_stats[1].converged
            deform!(sess_ps, alpha)
            Xs_vol = sess_ps.mesh.zones[1].coords[:, sess_ps.zone_s2v[1]]
            g_vol = zeros(1)
            MeshAmoeba._eval_session_cs_only!(
                g_vol, [Xs_vol], sess_ps.constraints.constraints,
                sess_ps.constraint_zone_ids, sess_ps.constraint_local_maps
            )
            @test isapprox(g_val[1], g_vol[1]; rtol = 1.0e-12, atol = 1.0e-14)
            dX_vols = [zeros(size(sess_ps.pipeline.zones[1].X_vol0))]
            dg = zeros(1)
            session_jvp!(dX_vols, dg, sess_ps, alpha, da)
            h_s = 1.0e-6
            gp, gm = zeros(1), zeros(1)
            eval_session_constraints!(gp, sess_ps, alpha .+ h_s .* da)
            eval_session_constraints!(gm, sess_ps, alpha .- h_s .* da)
            dg_fd = (gp[1] - gm[1]) / (2 * h_s)
            @test isapprox(dg[1], dg_fd; rtol = 1.0e-5, atol = 1.0e-8)
            g_bar = [1.3]
            a_bar = zeros(2)
            session_constraints_vjp!(a_bar, sess_ps, alpha, g_bar)
            @test isapprox(dot(g_bar, dg), dot(a_bar, da); rtol = 1.0e-7, atol = 1.0e-10)
        end
    end

    function _write_hex_box_cgns(
            path::AbstractString, ni::Int, nj::Int, nk::Int;
            x0 = 0.0, x1 = 1.0, y0 = 0.0, y1 = 1.0, z0 = 0.0, z1 = 1.0,
            patch_names = Dict(
                :xmin => "far_x0", :xmax => "far_x1",
                :ymin => "sym_plane", :ymax => "far_y",
                :zmin => "body", :zmax => "far_z1"
            ),
            perturb_y = (_, _, _) -> 0.0
    )
        nv = ni * nj * nk
        nc = (ni - 1) * (nj - 1) * (nk - 1)
        vid(i, j, k) = (k - 1) * ni * nj + (j - 1) * ni + i
        xs = Vector{Float64}(undef, nv)
        ys = Vector{Float64}(undef, nv)
        zs = Vector{Float64}(undef, nv)
        for k in 1:nk, j in 1:nj, i in 1:ni
            x = x0 + (x1 - x0) * (i - 1) / (ni - 1)
            y = y0 + (y1 - y0) * (j - 1) / (nj - 1)
            z = z0 + (z1 - z0) * (k - 1) / (nk - 1)
            v = vid(i, j, k)
            xs[v] = x
            ys[v] = y + perturb_y(x, y, z)
            zs[v] = z
        end
        hex_conn = Int32[]
        for k in 1:(nk - 1), j in 1:(nj - 1), i in 1:(ni - 1)
            append!(
                hex_conn,
                Int32[
                    vid(i, j, k), vid(i + 1, j, k), vid(i + 1, j + 1, k),
                    vid(i, j + 1, k), vid(i, j, k + 1), vid(i + 1, j, k + 1),
                    vid(i + 1, j + 1, k + 1), vid(i, j + 1, k + 1)
                ]
            )
        end
        pdict = Dict(
            patch_names[:zmin] => Int32[x for j in 1:(nj - 1) for i in 1:(ni - 1)
                  for x in (vid(i, j, 1), vid(i, j + 1, 1),
                vid(i + 1, j + 1, 1), vid(i + 1, j, 1))],
            patch_names[:zmax] => Int32[x for j in 1:(nj - 1) for i in 1:(ni - 1)
                  for x in (vid(i, j, nk), vid(i + 1, j, nk),
                vid(i + 1, j + 1, nk), vid(i, j + 1, nk))],
            patch_names[:ymin] => Int32[x for k in 1:(nk - 1) for i in 1:(ni - 1)
                  for x in (vid(i, 1, k), vid(i + 1, 1, k),
                vid(i + 1, 1, k + 1), vid(i, 1, k + 1))],
            patch_names[:ymax] => Int32[x for k in 1:(nk - 1) for i in 1:(ni - 1)
                  for x in (vid(i, nj, k), vid(i, nj, k + 1),
                vid(i + 1, nj, k + 1), vid(i + 1, nj, k))],
            patch_names[:xmin] => Int32[x for k in 1:(nk - 1) for j in 1:(nj - 1)
                  for x in (vid(1, j, k), vid(1, j, k + 1),
                vid(1, j + 1, k + 1), vid(1, j + 1, k))],
            patch_names[:xmax] => Int32[x for k in 1:(nk - 1) for j in 1:(nj - 1)
                  for x in (vid(ni, j, k), vid(ni, j + 1, k),
                vid(ni, j + 1, k + 1), vid(ni, j, k + 1))]
        )
        h5open(path, "w") do f
            attrs(f)["label"] = "CGNSLibraryVersion_t"
            create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
            base = create_group(f, "Base")
            attrs(base)["label"] = "CGNSBase_t"
            attrs(base)["type"] = "I4"
            create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
            zone = create_group(base, "Z1")
            attrs(zone)["label"] = "Zone_t"
            create_dataset(zone, " data", Int32, (3, 1))[:, 1] = Int32[nv, nc, 0]
            zt = create_group(zone, "ZoneType")
            attrs(zt)["label"] = "ZoneType_t"
            create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
            gc = create_group(zone, "GridCoordinates")
            attrs(gc)["label"] = "GridCoordinates_t"
            for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), (
                "CoordinateZ", zs))
                cg = create_group(gc, nm)
                attrs(cg)["label"] = "DataArray_t"
                create_dataset(cg, " data", Float64, (nv,))[:] = vals
            end
            es = create_group(zone, "HexElements")
            attrs(es)["label"] = "Elements_t"
            create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
            er = create_group(es, "ElementRange")
            create_dataset(er, " data", Int32, (2,))[:] = Int32[1, nc]
            ec = create_group(es, "ElementConnectivity")
            create_dataset(ec, " data", Int32, (length(hex_conn),))[:] = hex_conn
            zbc = create_group(zone, "ZoneBC")
            attrs(zbc)["label"] = "ZoneBC_t"
            fid = Int32(nc + 1)
            for (pname, conn) in sort!(collect(pdict); by = first)
                nf = length(conn) ÷ 4
                ps = create_group(zone, "Sec_$pname")
                attrs(ps)["label"] = "Elements_t"
                create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
                per = create_group(ps, "ElementRange")
                create_dataset(per, " data", Int32, (2,))[:] = Int32[fid, fid + nf - 1]
                pec = create_group(ps, "ElementConnectivity")
                create_dataset(pec, " data", Int32, (length(conn),))[:] = conn
                bc = create_group(zbc, pname)
                attrs(bc)["label"] = "BC_t"
                create_dataset(bc, " data", UInt8, (6,))[:] = Vector{UInt8}("BCWall")
                pl = create_group(bc, "PointList")
                create_dataset(pl, " data", Int32, (1, nf))[1, :] = Int32[fid:(fid + nf - 1)...]
                gl = create_group(bc, "GridLocation")
                create_dataset(gl, " data", UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
                fid += Int32(nf)
            end
        end
        return path
    end
    @testset "Core-1: Auto Planar Symmetry Inference, Slide Exclusion & AD" begin
        mktempdir() do tmp
            mesh_path = joinpath(tmp, "sym_box.cgns")
            _write_hex_box_cgns(
                mesh_path, 4, 4, 4;
                x0 = 0.0, x1 = 1.0, y0 = 0.0, y1 = 1.0, z0 = 0.0, z1 = 1.0,
                patch_names = Dict(
                    :ymin => "sym_plane", :ymax => "far_y",
                    :xmin => "far_x0", :xmax => "far_x1",
                    :zmin => "body", :zmax => "far_z1"
                )
            )
            cfg_sym = joinpath(tmp, "auto_sym.yml")
            write(
                cfg_sym,
                """
                metadata: { name: auto_sym, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: sym_box.cgns, unit: m }
                  patches:
                    sym_plane: { kind: symmetry, motion: slide }
                    body: { kind: wall, motion: deform }
                    far_x0: { kind: boundary, motion: fixed }
                    far_x1: { kind: boundary, motion: fixed }
                    far_y: { kind: boundary, motion: fixed }
                    far_z1: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: b0
                      type: box
                      dim: 3
                      min: [-0.2, -0.2, -0.2]
                      max: [1.2, 1.2, 1.2]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: [body] }
                design_variables:
                  - name: dv_y
                    type: local_shift
                    target_indices: [1, 2, 3, 4]
                    axis: [0.0, 1.0, 0.0]
                    scale: 1.0
                  - name: dv_z
                    type: local_shift
                    target_indices: [1, 2, 3, 4]
                    axis: [0.0, 0.0, 1.0]
                    scale: 1.0
                """
            )
            sess = build_session(load_config(cfg_sym); method = :tree, threaded = false)
            stage = sess.pipeline.zones[1]
            @test stage.topo.symmetry isa PlanarReflectionSymmetry
            @test !isempty(stage.sym_vol_projs)
            # Interior symmetry vertices must NOT be pinned in IDWarp surface x_surf0.
            sym_v = Set(sess.mesh.zones[1].patches["sym_plane"].face_nodes)
            body_v = Set(sess.mesh.zones[1].patches["body"].face_nodes)
            far_v = union(
                Set(sess.mesh.zones[1].patches["far_x0"].face_nodes),
                Set(sess.mesh.zones[1].patches["far_x1"].face_nodes),
                Set(sess.mesh.zones[1].patches["far_y"].face_nodes),
                Set(sess.mesh.zones[1].patches["far_z1"].face_nodes)
            )
            interior_sym = setdiff(sym_v, union(body_v, far_v))
            @test !isempty(interior_sym)
            @test all(v -> !(v in Set(sess.zone_s2v[1])), interior_sym)

            # Deform with y-displacement on body -> symmetry plane stays y == 0 exactly.
            alpha = [0.06, 0.04]
            deform!(sess, alpha)
            X_def = sess.mesh.zones[1].coords
            @test maximum(abs(X_def[2, v]) for v in sym_v) < 1.0e-14
            # Interior symmetry nodes slide freely along z under body motion.
            @test maximum(abs(X_def[3, v] - stage.X_vol0[3, v]) for v in interior_sym) >
                  1.0e-4

            # Forward JVP vs FD and Reverse VJP vs JVP at both alpha = 0 and alpha != 0.
            for a_test in ([0.0, 0.0], [0.05, -0.03])
                da = [0.7, -1.1]
                dX_jvp = [zeros(size(stage.X_vol0))]
                dg = Float64[]
                session_jvp!(dX_jvp, dg, sess, a_test, da)
                h = 1.0e-6
                Xp = [copy(stage.X_vol0)]
                Xm = [copy(stage.X_vol0)]
                deform!(Xp, sess.pipeline, a_test .+ h .* da)
                deform!(Xm, sess.pipeline, a_test .- h .* da)
                dX_fd = (Xp[1] .- Xm[1]) ./ (2h)
                @test norm(dX_jvp[1] .- dX_fd) / max(norm(dX_fd), 1.0) < 1.0e-6

                Xv_bar = [sin.(0.13 .* (1:3) .+ 0.29 .* (1:size(stage.X_vol0, 2))')]
                a_bar = zeros(2)
                deform_vjp!(a_bar, sess.pipeline, a_test, Xv_bar)
                @test isapprox(dot(Xv_bar[1], dX_jvp[1]), dot(a_bar, da);
                    rtol = 1.0e-10, atol = 1.0e-12)
            end

            # Non-planar symmetry patch must be rejected with ConfigError.
            bad_mesh = joinpath(tmp, "nonplanar_sym.cgns")
            _write_hex_box_cgns(
                bad_mesh, 4, 4, 4;
                x0 = 0.0, x1 = 1.0, y0 = 0.0, y1 = 1.0, z0 = 0.0, z1 = 1.0,
                patch_names = Dict(
                    :ymin => "sym_plane", :ymax => "far_y",
                    :xmin => "far_x0", :xmax => "far_x1",
                    :zmin => "body", :zmax => "far_z1"
                ),
                perturb_y = (x, y, z) -> (abs(y) < 1e-12 ? 0.05 * x * (1.0 - x) : 0.0)
            )
            cfg_bad = joinpath(tmp, "bad_sym.yml")
            write(cfg_bad, replace(read(cfg_sym, String), "sym_box.cgns" => "nonplanar_sym.cgns"))
            @test_throws ConfigError build_session(load_config(cfg_bad); method = :tree, threaded = false)
        end
    end

    @testset "Core-2: Session Clamped Sub-Patch Cut, Strict Ancestors & Container Transition" begin
        mktempdir() do tmp
            mesh_path = joinpath(tmp, "cut_box.cgns")
            _write_hex_box_cgns(
                mesh_path, 5, 5, 3;
                x0 = 0.0, x1 = 1.0, y0 = 0.0, y1 = 1.0, z0 = 0.0, z1 = 1.0,
                patch_names = Dict(
                    :zmin => "wing", :zmax => "far_top",
                    :xmin => "far_x0", :xmax => "far_x1",
                    :ymin => "far_y0", :ymax => "far_y1"
                )
            )
            # 1) Unclamped overflow must throw ConfigError.
            cfg_ovf = joinpath(tmp, "ovf.yml")
            write(
                cfg_ovf,
                """
                metadata: { name: ovf, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cut_box.cgns, unit: m }
                  patches:
                    wing: { kind: wall, motion: deform }
                    far_top: { kind: boundary, motion: fixed }
                    far_x0: { kind: boundary, motion: fixed }
                    far_x1: { kind: boundary, motion: fixed }
                    far_y0: { kind: boundary, motion: fixed }
                    far_y1: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: child_bad
                      type: box
                      dim: 3
                      min: [-0.1, -0.1, -0.1]
                      max: [1.1, 0.6, 1.1]
                      n_cp: [2, 3, 2]
                      degrees: [1, 2, 1]
                      clamped_faces: [[0, 0], [0, 0], [0, 0]]
                      bind: { patches: [wing] }
                """
            )
            @test_throws ConfigError build_session(load_config(cfg_ovf); method = :tree, threaded = false)

            # 1b) Unclamped child cut must NOT be silently shadowed by an enclosing sibling/parent binding the same patch.
            cfg_shadow = joinpath(tmp, "ovf_shadow.yml")
            write(
                cfg_shadow,
                """
                metadata: { name: ovf_shadow, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cut_box.cgns, unit: m }
                  patches:
                    wing: { kind: wall, motion: deform }
                    far_top: { kind: boundary, motion: fixed }
                    far_x0: { kind: boundary, motion: fixed }
                    far_x1: { kind: boundary, motion: fixed }
                    far_y0: { kind: boundary, motion: fixed }
                    far_y1: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: parent_all
                      type: box
                      dim: 3
                      min: [-0.2, -0.2, -0.2]
                      max: [1.2, 1.2, 1.2]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: [wing] }
                    - name: child_bad
                      type: box
                      dim: 3
                      parent: parent_all
                      nesting_mode: physical_additive
                      min: [-0.1, -0.1, -0.1]
                      max: [1.1, 0.6, 1.1]
                      n_cp: [2, 3, 2]
                      degrees: [1, 2, 1]
                      clamped_faces: [[0, 0], [0, 0], [0, 0]]
                      bind: { patches: [wing] }
                """
            )
            @test_throws ConfigError build_session(load_config(cfg_shadow); method = :tree, threaded = false)

            # 2) Strict ancestor containment failure must throw ConfigError.
            cfg_anc_bad = joinpath(tmp, "anc_bad.yml")
            write(
                cfg_anc_bad,
                """
                metadata: { name: anc_bad, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cut_box.cgns, unit: m }
                  patches:
                    wing: { kind: wall, motion: deform }
                    far_top: { kind: boundary, motion: fixed }
                    far_x0: { kind: boundary, motion: fixed }
                    far_x1: { kind: boundary, motion: fixed }
                    far_y0: { kind: boundary, motion: fixed }
                    far_y1: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: parent_small
                      type: box
                      dim: 3
                      min: [-0.1, -0.1, -0.1]
                      max: [1.1, 0.65, 1.1]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: child_cut
                      type: box
                      dim: 3
                      parent: parent_small
                      nesting_mode: physical_additive
                      min: [-0.1, -0.1, -0.1]
                      max: [1.1, 0.6, 1.1]
                      n_cp: [2, 4, 2]
                      degrees: [1, 3, 1]
                      clamped_faces: [[0, 0], [0, 2], [0, 0]]
                      bind: { patches: [wing] }
                """
            )
            @test_throws ConfigError build_session(load_config(cfg_anc_bad); method = :tree, threaded = false)

            # 3) 3-level :physical_additive (container -> mid_container -> clamped-cut child).
            cfg_ok = joinpath(tmp, "ok3.yml")
            write(
                cfg_ok,
                """
                metadata: { name: ok3, schema_version: 2 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cut_box.cgns, unit: m }
                  patches:
                    wing: { kind: wall, motion: deform }
                    far_top: { kind: boundary, motion: fixed }
                    far_x0: { kind: boundary, motion: fixed }
                    far_x1: { kind: boundary, motion: fixed }
                    far_y0: { kind: boundary, motion: fixed }
                    far_y1: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: root_c
                      type: box
                      dim: 3
                      min: [-0.2, -0.2, -0.2]
                      max: [1.2, 1.2, 1.2]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: mid_c
                      type: box
                      dim: 3
                      parent: root_c
                      nesting_mode: physical_additive
                      min: [-0.15, -0.15, -0.15]
                      max: [1.15, 1.15, 1.15]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: child_cut
                      type: box
                      dim: 3
                      parent: mid_c
                      nesting_mode: physical_additive
                      min: [-0.1, -0.1, -0.1]
                      max: [1.1, 0.6, 1.1]
                      n_cp: [2, 4, 2]
                      degrees: [1, 3, 1]
                      clamped_faces: [[0, 0], [0, 2], [0, 0]]
                      bind: { patches: [wing] }
                design_variables:
                  - name: root_dz
                    type: local_shift
                    target_indices: [1, 2, 3, 4, 5, 6, 7, 8]
                    axis: [0.0, 0.0, 1.0]
                    scale: 1.0
                  - name: mid_dz
                    type: local_shift
                    target_indices: [9, 10, 11, 12, 13, 14, 15, 16]
                    axis: [0.0, 0.0, 1.0]
                    scale: 1.0
                """
            )
            sess_ok = build_session(load_config(cfg_ok); method = :tree, threaded = false)
            sm_ok = sess_ok.pipeline.surf_map!
            @test sm_ok.zone_pt_embs[1][1] === nothing
            @test sm_ok.zone_pt_embs[1][2] === nothing
            @test sm_ok.zone_pt_embs[1][3] !== nothing
            @test length(sm_ok.zone_anc_embs[1][3]) == 2
            deform!(sess_ok, [0.02, 0.03])
            # Cut-outside interior wing vertices (y = 0.75) inherit BOTH root_dz and mid_dz!
            wv = sess_ok.mesh.zones[1].patches["wing"].face_nodes
            X_ok = sess_ok.mesh.zones[1].coords
            X0_ok = sess_ok.pipeline.zones[1].X_vol0
            far_set = union(
                Set(sess_ok.mesh.zones[1].patches["far_x0"].face_nodes),
                Set(sess_ok.mesh.zones[1].patches["far_x1"].face_nodes),
                Set(sess_ok.mesh.zones[1].patches["far_y0"].face_nodes),
                Set(sess_ok.mesh.zones[1].patches["far_y1"].face_nodes)
            )
            out_verts = [v for v in wv if X0_ok[2, v] > 0.65 && !(v in far_set)]
            @test !isempty(out_verts)
            for v in out_verts
                @test X_ok[3, v] - X0_ok[3, v] ≈ 0.05 atol = 1.0e-12
            end
        end
    end

    @testset "Curved FFD boundary bowing warning vs gross exterior ConfigError" begin
        mktempdir() do tmp
            cgns_path = _write_synth_hex_cgns(joinpath(tmp, "cyl_bow_sess.cgns"), "Z1", 0.0)
            # Build a slightly bowed curved 3x3x3 cage covering [0,1]^3 except z=1 face bowed slightly inward at center.
            function _write_curved_cfg(filename::String, z_gap::Float64)
                p = joinpath(tmp, filename)
                io = IOBuffer()
                for k in 1:3, j in 1:3, i in 1:3
                    x = (i - 1) * 0.55 - 0.05
                    y = (j - 1) * 0.55 - 0.05
                    z = (k - 1) * (0.52 - 0.5 * z_gap) - 0.04
                    if k == 2
                        x += 0.02 * (j - 2)
                    end
                    println(io, "                        - [$x, $y, $z]")
                end
                cp_yaml = String(take!(io))
                write(
                    p,
                    """
                    metadata:
                      name: curved_bow_test
                      schema_version: 2
                    mesh:
                      name: z1
                      cgns_zone: Z1
                      reader: {type: cgns, path: cyl_bow_sess.cgns, unit: m}
                      patches:
                        bottom: {kind: wall, motion: fixed}
                        top: {kind: wall, motion: deform}
                        front: {kind: boundary, motion: free}
                        back: {kind: boundary, motion: free}
                        left: {kind: boundary, motion: free}
                        right: {kind: boundary, motion: free}
                    output:
                      directory: out
                      cgns_export: {enabled: false, mode: cgns_overwrite, filename: out.cgns}
                      vtk_export: {enabled: false, surface: false, volume: false}
                    ffd:
                      blocks:
                        - name: curved_top
                          type: control_points
                          dim: 3
                          n_cp: [3, 3, 3]
                          degrees: [2, 2, 2]
                          clamped_faces: [[0, 0], [0, 0], [0, 0]]
                          control_points:
                    $cp_yaml
                          bind: {patches: [top]}
                    """
                )
                return p
            end

            # Small gap (0.005 m vs diag ~1.9 m = 0.26%) warns and succeeds cleanly.
            cfg_warn = _write_curved_cfg("curved_warn.yml", 0.005)
            sess_warn = @test_logs (:warn, r"curved-cage bowing tolerance") build_session(
                load_config(cfg_warn); method = :tree, threaded = false
            )
            X_vols = [copy(sess_warn.pipeline.zones[1].X_vol0)]
            deform_session_composite!(X_vols, sess_warn, Float64[])
            @test all(isfinite, X_vols[1])

            # Gross exterior (0.10 m outside top face, ~5.3% diag) still throws ConfigError.
            cfg_err = _write_curved_cfg("curved_err.yml", 0.10)
            @test_throws ConfigError build_session(
                load_config(cfg_err); method = :tree, threaded = false
            )
        end
    end

    @testset "Outer-boundary area normalization (Luke 2012 §4.1)" begin
        # Detached fixed :boundary patch with huge area scales down to match body area;
        # fixed :boundary patch touching a :deform patch is left untouched.
        coords = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0 10.0 20.0 20.0 10.0;
                  0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0 10.0 10.0 20.0 20.0;
                  0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0 0.0 0.0 0.0 0.0]
        body_patch = BoundaryPatch("body", UInt8[CGNS_QUAD_4], [1, 2, 3, 4], [1, 5])
        touch_patch = BoundaryPatch("touch", UInt8[CGNS_QUAD_4], [1, 2, 6, 5], [1, 5])
        far_patch = BoundaryPatch("farfield", UInt8[CGNS_QUAD_4], [9, 10, 11, 12], [1, 5])
        zone = UnstructuredZone(
            "z_norm", coords, UInt8[], Int[], Int[1],
            Dict("body" => body_patch, "touch" => touch_patch, "farfield" => far_patch)
        )
        zc = MeshAmoeba.MeshZoneConfig(
            "z_norm", "Z", MeshAmoeba.CGNSReader(), "dummy.cgns", 1.0,
            [
                MeshAmoeba.PatchConfig("body", "body", :wall, :deform),
                MeshAmoeba.PatchConfig("touch", "touch", :boundary, :fixed),
                MeshAmoeba.PatchConfig("farfield", "farfield", :boundary, :fixed)
            ],
            MeshAmoeba.NoPeriodicity(),
            MeshAmoeba.SymmetryPlaneConfig[],
            MeshAmoeba.ZoneClearanceConfig[]
        )
        s2v, _, x_surf0, tris, quads, mov_local = MeshAmoeba._extract_zone_idwarp_surface(
            zone, zc
        )
        areas = zeros(Float64, size(x_surf0, 2))
        normals = fill(SVector{3, Float64}(0.0, 0.0, 0.0), size(x_surf0, 2))
        MeshAmoeba.compute_surface_areas_and_normals!(areas, normals, x_surf0, tris, quads)
        areas_orig = copy(areas)
        MeshAmoeba._normalize_outer_boundary_areas!(areas, zone, zc, s2v, mov_local)

        far_set = Set([9, 10, 11, 12])
        is_far = [v in far_set for v in s2v]
        a_far_orig = sum(areas_orig[is_far])
        a_body_orig = sum(areas_orig[.!is_far])
        @test a_far_orig > 10.0 * a_body_orig
        @test sum(areas[is_far]) ≈ a_body_orig atol = 1.0e-12
        # Body and touching fixed patch vertex areas remain exact bit-for-bit.
        @test areas[.!is_far] == areas_orig[.!is_far]
    end

    @testset "Per-patch free_exterior bridging, multi-block seam, AD & guards" begin
        ell_path = normpath(
            joinpath(
            @__DIR__, "..", "examples", "SimpleEllipsoid", "meshes",
            "SimpleEllipsoid_mesh.cgns"
        )
        )
        tmp_dir = mktempdir()
        try
            # Read baseline coords to pick clean half-box cut coordinates.
            m0 = read_mesh(CGNSReader(), ell_path)
            e_verts = unique(m0.zones[1].patches["ELLIPSOID_2D"].face_nodes)
            z_vals = m0.zones[1].coords[3, e_verts]
            z_lo, z_hi = minimum(z_vals), maximum(z_vals)
            z_mid1 = z_lo + 0.35 * (z_hi - z_lo)
            z_mid2 = z_lo + 0.65 * (z_hi - z_lo)

            function write_ell_cfg(fname; free_ext::Bool, two_blocks::Bool = false,
                    add_proj::Bool = false)
                yml = """
                metadata:
                  schema_version: 2
                  name: "ell_free_ext"
                mesh:
                  name: "SimpleEllipsoid_mesh"
                  cgns_zone: "SimpleEllipsoid_mesh"
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "$(ell_path)", unit: m }
                  patches:
                    ellipsoid:
                      cgns_patch: "ELLIPSOID_2D"
                      kind: wall
                      motion: deform
                    farfield:
                      cgns_patch: "FARFIELD_2D"
                      kind: boundary
                      motion: fixed
                ffd:
                  blocks:
                    - name: "blk_low"
                      type: "box"
                      dim: 3
                      min: [-2.0, -2.0, $(z_lo - 0.5)]
                      max: [2.0, 2.0, $(z_mid1)]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      clamped_faces: [[0, 0], [0, 0], [0, 0]]
                      bind:
                        patches: ["ellipsoid"]
                        $(free_ext ? "free_exterior: [\"ellipsoid\"]" : "")
                """
                if two_blocks
                    yml *= """
                        - name: "blk_high"
                          type: "box"
                          dim: 3
                          min: [-2.0, -2.0, $(z_mid2)]
                          max: [2.0, 2.0, $(z_hi + 0.5)]
                          n_cp: [2, 2, 2]
                          degrees: [1, 1, 1]
                          clamped_faces: [[0, 0], [0, 0], [0, 0]]
                          bind:
                            patches: ["ellipsoid"]
                            $(free_ext ? "free_exterior: [\"ellipsoid\"]" : "")
                    """
                end
                yml *= """
                design_variables:
                  - name: "shift_low"
                    type: "local_shift"
                    target_indices: [1, 2, 3, 4, 5, 6, 7, 8]
                    axis: [1.0, 0.0, 0.0]
                    scale: 1.0
                """
                if add_proj
                    yml *= """
                    surface_constraints:
                      - name: "proj_ell"
                        type: "plane_projection"
                        patch_names: ["ellipsoid"]
                        origin: [0.0, 0.0, 0.0]
                        normal: [0.0, 1.0, 0.0]
                    """
                end
                p = joinpath(tmp_dir, fname)
                write(p, yml)
                return p
            end

            # 1) Strict default rejects unclamped half-box.
            @test_throws ConfigError build_session(write_ell_cfg("strict.yml"; free_ext = false))

            # 2) free_exterior = true excludes uncovered upper verts with zero orphan verts.
            sess1 = build_session(write_ell_cfg("fe1.yml"; free_ext = true))
            s2v1 = sess1.zone_s2v[1]
            far_v = unique(m0.zones[1].patches["FARFIELD_2D"].face_nodes)
            @test length(s2v1) < length(e_verts) + length(far_v)
            @test all(>(0.0), sess1.pipeline.zones[1].topo.area0)

            # 3) Two unclamped blocks leaving a middle free strip (no false ConfigError on either block).
            sess2 = build_session(write_ell_cfg("fe2.yml"; free_ext = true, two_blocks = true))
            s2v2 = sess2.zone_s2v[1]
            @test length(s2v1) < length(s2v2) < length(e_verts) + length(far_v)
            @test all(>(0.0), sess2.pipeline.zones[1].topo.area0)

            # Uncovered middle vertex follows volume deformation smoothly (non-zero displacement!).
            s2v2_set = Set(s2v2)
            free_mid = [v for v in e_verts if !(v in s2v2_set)]
            @test !isempty(free_mid)
            alpha0 = [0.04]
            deform!(sess2, alpha0)
            mid_dx = sess2.mesh.zones[1].coords[1, free_mid] .-
                     sess2.pipeline.zones[1].X_vol0[1, free_mid]
            @test maximum(abs, mid_dx) > 1.0e-3
            @test all(q -> q.n_inverted == 0, compute_mesh_quality(sess2.mesh))

            # 4) Exact Enzyme Forward (session_jvp!) & Reverse (session_vjp!) AD vs central FD.
            dalpha = [1.0]
            dX_fwd = [zeros(size(sess2.mesh.zones[1].coords))]
            dg_fwd = zeros(sess2.n_constraints)
            session_jvp!(dX_fwd, dg_fwd, sess2, alpha0, dalpha)
            h = 1.0e-6
            deform!(sess2, alpha0 .+ h .* dalpha)
            Xp = copy(sess2.mesh.zones[1].coords)
            deform!(sess2, alpha0 .- h .* dalpha)
            Xm = copy(sess2.mesh.zones[1].coords)
            fd_col = (Xp .- Xm) ./ (2h)
            @test norm(dX_fwd[1] .- fd_col) / max(norm(fd_col), 1.0e-12) < 1.0e-6

            X_bar = [sin.(0.13 .* (1:3) .+ 0.07 .* transpose(1:size(Xp, 2)))]
            abar = zeros(sess2.n_dv)
            session_vjp!(abar, sess2, alpha0, X_bar, zeros(sess2.n_constraints))
            @test isapprox(dot(X_bar[1], dX_fwd[1]), dot(abar, dalpha); rtol = 1.0e-9)

            # 5) Surface constraint targeting excluded free_exterior patch throws ConfigError.
            @test_throws ConfigError build_session(
                write_ell_cfg("fe_bad_sc.yml"; free_ext = true, add_proj = true)
            )

            # 6) Curved quadratic block binding a free_exterior patch emits ZERO bowing
            # warnings and never captures exterior halo vertices (res > res_tol).
            cp_rows = String[]
            for k in 1:3, j in 1:3, i in 1:3
                x = -2.0 + 2.0 * (i - 1)
                y = -2.0 + 2.0 * (j - 1)
                z = (z_lo - 0.3) + 0.5 * ((z_mid1) - (z_lo - 0.3)) * (k - 1) +
                    (j == 2 ? 0.04 : 0.0)
                push!(cp_rows, "        - [$x, $y, $z]")
            end
            curved_yml = """
            metadata:
              schema_version: 2
              name: "ell_curved_fe"
            mesh:
              name: "SimpleEllipsoid_mesh"
              cgns_zone: "SimpleEllipsoid_mesh"
              coordinate_system: { type: cartesian }
              reader: { type: cgns, path: "$(ell_path)", unit: m }
              patches:
                ellipsoid:
                  cgns_patch: "ELLIPSOID_2D"
                  kind: wall
                  motion: deform
                farfield:
                  cgns_patch: "FARFIELD_2D"
                  kind: boundary
                  motion: fixed
            ffd:
              blocks:
                - name: "blk_curved"
                  type: "control_points"
                  dim: 3
                  min: [-2.0, -2.0, $(z_lo - 0.3)]
                  max: [2.0, 2.0, $(z_mid1 + 0.04)]
                  n_cp: [3, 3, 3]
                  degrees: [2, 2, 2]
                  clamped_faces: [[0, 0], [0, 0], [0, 0]]
                  bind: { patches: ["ellipsoid"], free_exterior: ["ellipsoid"] }
                  control_points:
            $(join(cp_rows, "\n"))
            """
            p_curved = joinpath(tmp_dir, "fe_curved.yml")
            write(p_curved, curved_yml)
            sess_c = @test_logs min_level = Base.CoreLogging.Warn build_session(p_curved)
            blk_c = sess_c.ffd_tree.nodes[1].block
            s2v_c = sess_c.zone_s2v[1]
            e_set = Set(e_verts)
            e_surf = [si for si in eachindex(s2v_c) if s2v_c[si] in e_set]
            _, _, res_c, _, is_aff_c = MeshAmoeba.classify_ffd_points(
                blk_c, sess_c.pipeline.zones[1].X_surf0[:, e_surf];
                curved_boundary_tol = 0.0
            )
            res_tol_c = max(1.0e-6 * MeshAmoeba._ffd_cp_bbox_diag(blk_c), 1.0e-9)
            @test !is_aff_c
            @test maximum(res_c) <= res_tol_c
        finally
            rm(tmp_dir; recursive = true, force = true)
        end
    end

    @testset "2-block :rigid_translate session with exterior vertices, free_exterior & AD" begin
        ell_path = normpath(
            joinpath(
            @__DIR__, "..", "examples", "SimpleEllipsoid", "meshes",
            "SimpleEllipsoid_mesh.cgns"
        )
        )
        tmp_dir = mktempdir()
        try
            m0 = read_mesh(CGNSReader(), ell_path)
            e_verts = unique(m0.zones[1].patches["ELLIPSOID_2D"].face_nodes)
            z_vals = m0.zones[1].coords[3, e_verts]
            z_lo, z_hi = minimum(z_vals), maximum(z_vals)
            # Parent container covers [-2,2]^2 x [z_lo-0.5, z_mid], child center is inside
            # while child vertices intentionally extend above z_mid (relaxed containment!).
            z_mid = z_lo + 0.45 * (z_hi - z_lo)
            yml = """
            metadata:
              schema_version: 2
              name: "ell_rigid_translate"
            mesh:
              name: "SimpleEllipsoid_mesh"
              cgns_zone: "SimpleEllipsoid_mesh"
              coordinate_system: { type: cartesian }
              reader: { type: cgns, path: "$(ell_path)", unit: m }
              patches:
                ellipsoid:
                  cgns_patch: "ELLIPSOID_2D"
                  kind: wall
                  motion: deform
                farfield:
                  cgns_patch: "FARFIELD_2D"
                  kind: boundary
                  motion: fixed
            ffd:
              blocks:
                - name: "parent_c"
                  type: "box"
                  dim: 3
                  min: [-2.0, -2.0, $(z_lo - 0.5)]
                  max: [2.0, 2.0, $(z_mid)]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  bind: { container: true }
                - name: "child_rt"
                  type: "box"
                  dim: 3
                  parent: "parent_c"
                  nesting_mode: "rigid_translate"
                  min: [-2.0, -2.0, $(z_lo - 0.2)]
                  max: [2.0, 2.0, $(z_mid + 0.35 * (z_hi - z_lo))]
                  n_cp: [2, 2, 2]
                  degrees: [1, 1, 1]
                  clamped_faces: [[0, 0], [0, 0], [0, 0]]
                  bind:
                    patches: ["ellipsoid"]
                    free_exterior: ["ellipsoid"]
            design_variables:
              - name: "parent_skew"
                type: "local_shift"
                target_indices: [5, 6, 7, 8]
                axis: [1.0, 0.0, 0.0]
                scale: 1.0
            """
            p_yml = joinpath(tmp_dir, "rt_sess.yml")
            write(p_yml, yml)
            sess = build_session(p_yml)
            @test sess.ffd_tree.nodes[2].nesting_mode === :rigid_translate
            sm = sess.pipeline.surf_map!
            @test isempty(sm.zone_anc_embs[1][2])
            @test sm.zone_par_embs[1][2] === nothing

            alpha0 = [0.04]
            deform!(sess, alpha0)
            # Every vertex bound to child_rt moves by the exact same uniform shift!
            idxs_c = sm.zone_pt_embs[1][2].point_indices
            @test !isempty(idxs_c)
            s2v = sess.zone_s2v[1]
            vids_c = s2v[idxs_c]
            disp_c = sess.mesh.zones[1].coords[:, vids_c] .-
                     sess.pipeline.zones[1].X_vol0[:, vids_c]
            t_ref = disp_c[:, 1]
            @test maximum(abs.(disp_c .- t_ref)) < 1.0e-12
            @test abs(t_ref[1]) > 1.0e-3
            @test all(q -> q.n_inverted == 0, compute_mesh_quality(sess.mesh))

            # Enzyme Forward & Reverse AD parity vs central finite differences.
            dalpha = [1.0]
            dX_fwd = [zeros(size(sess.mesh.zones[1].coords))]
            dg_fwd = zeros(sess.n_constraints)
            session_jvp!(dX_fwd, dg_fwd, sess, alpha0, dalpha)
            h = 1.0e-6
            deform!(sess, alpha0 .+ h .* dalpha)
            Xp = copy(sess.mesh.zones[1].coords)
            deform!(sess, alpha0 .- h .* dalpha)
            Xm = copy(sess.mesh.zones[1].coords)
            fd_col = (Xp .- Xm) ./ (2h)
            @test norm(dX_fwd[1] .- fd_col) / max(norm(fd_col), 1.0e-12) < 1.0e-6

            X_bar = [sin.(0.11 .* (1:3) .+ 0.05 .* transpose(1:size(Xp, 2)))]
            abar = zeros(sess.n_dv)
            session_vjp!(abar, sess, alpha0, X_bar, zeros(sess.n_constraints))
            @test isapprox(dot(X_bar[1], dX_fwd[1]), dot(abar, dalpha); rtol = 1.0e-9)
        finally
            rm(tmp_dir; recursive = true, force = true)
        end
    end
end
