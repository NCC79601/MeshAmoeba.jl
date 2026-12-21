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

@testset "DeformationSession End-to-End API & AD" begin
    mktempdir() do tmp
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
              schema_version: 1
            mesh:
              name: z1
              cgns_zone: Z1
              reader:
                type: cgns
                path: cube1.cgns
                unit: m
              patches:
                bottom:
                  role: fixed
                top:
                  role: moving
                front:
                  role: free
                back:
                  role: free
                left:
                  role: fixed
                right:
                  role: moving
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
        cgns2 = _write_synth_hex_cgns(joinpath(tmp, "cube2.cgns"), "Z2", 2.0)
        cfg_mz = joinpath(tmp, "session_mz.yml")
        write(
            cfg_mz,
            """
            metadata:
              name: synth_mz
              schema_version: 1
            mesh:
              zones:
                - name: z1
                  cgns_zone: Z1
                  reader:
                    type: cgns
                    path: cube1.cgns
                    unit: m
                  patches:
                    bottom: { role: fixed }
                    top: { role: moving }
                    left: { role: fixed }
                    right: { role: free }
                    front: { role: free }
                    back: { role: free }
                - name: z2
                  cgns_zone: Z2
                  reader:
                    type: cgns
                    path: cube2.cgns
                    unit: m
                  patches:
                    bottom: { role: fixed }
                    top: { role: moving }
                    left: { role: free }
                    right: { role: fixed }
                    front: { role: free }
                    back: { role: free }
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
        cfg_id = joinpath(tmp, "session_id.yml")
        write(
            cfg_id,
            """
            metadata:
              name: synth_id
              schema_version: 1
            mesh:
              name: z1
              cgns_zone: Z1
              reader:
                type: cgns
                path: cube1.cgns
                unit: m
              patches:
                bottom: { role: fixed }
                top: { role: moving }
            """
        )
        sid = build_session(cfg_id; method = :tree, threaded = false)
        @test sid.ffd_tree === nothing
        @test sid.n_dv == 0
        @test sid.n_constraints == 0
        deform!(sid, Float64[])
        @test sid.mesh.zones[1].coords ≈ sid.pipeline.zones[1].X_vol0

        # @view SubArray safety for dg_out and alpha_bar + length validation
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
            metadata: { name: synth_free, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { role: fixed }
                right: { role: moving }
                free_sides: { role: free }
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
        for nmode in ("param_space", "physical_additive")
            cfg_mb = joinpath(tmp, "nested_$(nmode).yml")
            write(
                cfg_mb,
                """
                metadata: { name: nested_$(nmode), schema_version: 1 }
                mesh:
                  name: z1
                  cgns_zone: Z1
                  reader: { type: cgns, path: cube1.cgns, unit: m }
                  patches: { bottom: { role: fixed }, top: { role: moving } }
                ffd:
                  blocks:
                    - { name: parent_b, type: box, dim: 3, min: [-0.2, -0.2, -0.2], max: [1.2, 1.2, 1.2], n_cp: [2, 2, 2], degrees: [1, 1, 1] }
                    - { name: child_b, type: box, dim: 3, min: [-0.1, -0.1, 0.5], max: [1.1, 1.1, 1.1], n_cp: [2, 2, 2], degrees: [1, 1, 1], parent: parent_b, nesting_mode: $(nmode) }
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
        cfg_turbo = joinpath(tmp, "turbo_merid.yml")
        write(
            cfg_turbo,
            """
            metadata: { name: turbo_merid, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              coordinate_system:
                type: cylindrical
                origin: [0.0, 0.0, 0.0]
                axis: [0.0, 0.0, 1.0]
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches:
                bottom: { role: fixed }
                top: { role: moving }
            ffd:
              blocks:
                - name: merid
                  type: meridional_2d
                  dim: 2
                  min: [-0.2, 0.0]
                  max: [1.8, 1.8]
                  n_cp: [2, 2]
                  degrees: [1, 1]
            turbomachinery:
              tip_clearance: 0.002
              endwall_patches: [bottom]
              mixing_plane_uv:
                - [0.5, 0.0]
                - [0.5, 0.5]
                - [0.5, 1.0]
              mixing_plane_patches: [top]
            design_variables:
              - name: merid_shift
                type: local_shift
                target_indices: [3, 4]
                axis: [1.0, 0.0, 0.0]
                scale: 0.05
            surface_constraints:
              - name: ew_hub
                type: endwall_projection
                patches: [bottom]
              - name: mp_out
                type: mixing_plane
                patches: [top]
            """
        )
        sturbo = build_session(cfg_turbo; method = :tree, threaded = false)
        @test sturbo.ffd_tree === nothing
        @test sturbo.ffd_2d !== nothing
        @test length(sturbo.surface_constraints) == 2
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
        cfg_pp_patch = joinpath(tmp, "pp_patches.yml")
        write(
            cfg_pp_patch,
            """
            metadata: { name: pp_patches, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { role: fixed }, top: { role: moving } }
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
            metadata: { name: ok_mc, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { role: fixed }
                right: { role: moving }
                free_sides: { role: free }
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
            metadata: { name: bad_trip_mc, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { role: fixed }
                right: { role: moving }
                free_sides: { role: free }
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
            metadata: { name: bad_ew, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { role: fixed }, top: { role: moving } }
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
            metadata: { name: bad_mc, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: cube1.cgns, unit: m }
              patches: { bottom: { role: fixed }, top: { role: moving } }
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
            metadata: { name: bad_fc, schema_version: 1 }
            mesh:
              name: z1
              cgns_zone: Z1
              reader: { type: cgns, path: strip3.cgns, unit: m }
              patches:
                left: { role: fixed }
                right: { role: moving }
                free_sides: { role: free }
            constraints:
              - name: free_area
                type: surface_area
                surface_patches: [free_sides]
            """
        )
        @test_throws ConfigError build_session(cfg_bad_free_con)
    end
end
