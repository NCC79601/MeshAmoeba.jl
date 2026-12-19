using Test
using LinearAlgebra: norm
using StaticArrays: SVector
using MeshAmoeba

@testset "Showcase Surface FFD & Coordinate Smoke Tests" begin
    # 1. In-repo SimpleEllipsoid surface FFD deformation (zero-deform identity + non-trivial).
    ellip_cfg = load_config(
        normpath(joinpath(
        @__DIR__, "..", "..", "examples", "SimpleEllipsoid", "config.yml"))
    )
    ellip_mesh = read_mesh(ellip_cfg)
    z_e = get_zone(ellip_mesh, 1)
    p_e = z_e.patches["ellipsoid"]
    nids_e = sort!(unique(p_e.face_nodes))
    X0_e = z_e.coords[:, nids_e]
    bmin_e = SVector(minimum(X0_e[1, :]) - 0.05, minimum(X0_e[2, :]) - 0.05,
        minimum(X0_e[3, :]) - 0.05)
    bmax_e = SVector(maximum(X0_e[1, :]) + 0.05, maximum(X0_e[2, :]) + 0.05,
        maximum(X0_e[3, :]) + 0.05)
    ffd_e = create_box_ffd("ellip_box", bmin_e, bmax_e, (4, 4, 4))
    emb_e = embed_points(ffd_e, X0_e)
    dP_zero = zeros(Float64, 3, n_cp_total(ffd_e))
    dX_e = zeros(Float64, size(X0_e))
    eval_ffd_displacement!(dX_e, dP_zero, emb_e)
    @test maximum(abs, dX_e) == 0.0

    dP_shift = zeros(Float64, 3, n_cp_total(ffd_e))
    dP_shift[1, :] .= 0.02
    eval_ffd_displacement!(dX_e, dP_shift, emb_e)
    @test maximum(abs.(dX_e[1, :] .- 0.02)) < 1.0e-13

    # 2. Optional external showcase meshes under .tmp/MeshAmoeba_showcase/.
    showcase_root = normpath(joinpath(@__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase"))

    blunt_path = joinpath(showcase_root, "BluntBodyChannel", "BluntBodyChannel_mesh.cgns")
    if isfile(blunt_path)
        z_b = get_zone(read_mesh(CGNSReader(), blunt_path), 1)
        # Blunt body surface FFD embedding and deformation with floor projection.
        body_ids = sort!(unique(z_b.patches["BLUNTBODY_2D"].face_nodes))
        X0_body = z_b.coords[:, body_ids]
        bmin_b = SVector(minimum(X0_body[1, :]) - 0.05, minimum(X0_body[2, :]) - 0.05,
            minimum(X0_body[3, :]) - 0.05)
        bmax_b = SVector(maximum(X0_body[1, :]) + 0.05, maximum(X0_body[2, :]) + 0.05,
            maximum(X0_body[3, :]) + 0.05)
        ffd_b = create_box_ffd("blunt_box", bmin_b, bmax_b, (4, 4, 4))
        emb_b = embed_points(ffd_b, X0_body)
        dP_b = zeros(Float64, 3, n_cp_total(ffd_b))
        dP_b[3, :] .= 0.01
        dX_b = zeros(Float64, size(X0_body))
        eval_ffd_displacement!(dX_b, dP_b, emb_b)
        @test maximum(abs.(dX_b[3, :] .- 0.01)) < 1.0e-13

        bot_ids = sort!(unique(z_b.patches["BOTTOM_2D"].face_nodes))
        X_b = z_b.coords[:, bot_ids]
        X_b[3, :] .+= 0.01
        plane_z0 = RefPlane("floor", SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        apply_surface_constraint!(
            X_b, PlaneProjectionConstraint("floor_proj", collect(1:length(bot_ids)), plane_z0)
        )
        @test maximum(abs, X_b[3, :]) < 1.0e-14
    end

    cascade_path = joinpath(showcase_root, "Cascade", "Cascade_mesh.cgns")
    if isfile(cascade_path)
        z_c = get_zone(read_mesh(CGNSReader(), cascade_path), 1)
        hi_ids = sort!(unique(z_c.patches["PERIODICHIGH_2D"].face_nodes))
        lo_ids = sort!(unique(z_c.patches["PERIODICLOW_2D"].face_nodes))
        @test length(hi_ids) == length(lo_ids)
        lo_pts = [SVector(z_c.coords[1, i], z_c.coords[2, i], z_c.coords[3, i])
                  for i in lo_ids]
        lo_tree = build_point_tree(lo_pts)
        pitch = SVector(0.2, 0.0, 0.0)
        max_err = 0.0
        for i in hi_ids
            q = SVector(z_c.coords[1, i], z_c.coords[2, i], z_c.coords[3, i]) - pitch
            _, d = nearest_point(lo_tree, lo_pts, q)
            max_err = max(max_err, d)
        end
        @test max_err < 1.0e-7
    end

    inlet_path = joinpath(showcase_root, "StrangeInlet", "StrangeInlet_mesh.cgns")
    if isfile(inlet_path)
        z_i = get_zone(read_mesh(CGNSReader(), inlet_path), 1)
        sym_ids = sort!(unique(z_i.patches["SYMMETRY_2D"].face_nodes))
        X_s = z_i.coords[:, sym_ids]
        plane_y0 = RefPlane("sym_y0", SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        X_s_pert = copy(X_s)
        X_s_pert[2, :] .+= 0.05
        apply_surface_constraint!(
            X_s_pert,
            PlaneProjectionConstraint("sym_proj", collect(1:length(sym_ids)), plane_y0)
        )
        @test maximum(abs, X_s_pert[2, :]) < 1.0e-14

        # Verify mirrored control-point constraint across y = 0.
        dP_sym = zeros(Float64, 3, 3)
        dP_sym[:, 1] .= (0.1, 0.2, -0.05)
        dP_sym[:, 3] .= (0.0, 0.3, 0.0)
        apply_cp_constraint!(
            dP_sym,
            MirroredCPConstraint(
                "sym_mirror", plane_y0;
                src_indices = [1], mirror_indices = [2], clamped_indices = [3]
            )
        )
        @test dP_sym[:, 2] ≈ [0.1, -0.2, -0.05]
        @test dP_sym[2, 3] == 0.0
    end

    cs_z = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
    r1_path = joinpath(showcase_root, "AxialCompressor", "R1_mesh.cgns")
    if isfile(r1_path)
        z_r = get_zone(read_mesh(CGNSReader(), r1_path), 1)
        blade_name = first(filter(k -> occursin("BLADE", uppercase(k)), collect(keys(z_r.patches))))
        br_ids = sort!(unique(z_r.patches[blade_name].face_nodes))
        X0_r = z_r.coords[:, br_ids]
        bmin_r = SVector(minimum(X0_r[1, :]) - 0.01, minimum(X0_r[2, :]) - 0.01,
            minimum(X0_r[3, :]) - 0.01)
        bmax_r = SVector(maximum(X0_r[1, :]) + 0.01, maximum(X0_r[2, :]) + 0.01,
            maximum(X0_r[3, :]) + 0.01)
        ffd_r = create_box_ffd("r1_blade_box", bmin_r, bmax_r, (4, 4, 4))
        emb_r = embed_points(ffd_r, X0_r)
        dP_r = zeros(Float64, 3, n_cp_total(ffd_r))
        dP_r[3, :] .= 0.002
        dX_r = zeros(Float64, size(X0_r))
        eval_ffd_displacement!(dX_r, dP_r, emb_r)
        @test maximum(abs.(dX_r[3, :] .- 0.002)) < 1.0e-13
    end
    for (rel, ph, pl, nb, tol) in (
        (joinpath("AxialCompressor", "R1_mesh.cgns"), "Passage PER2", "Passage PER1", 15,
        1.0e-8),
        (
        joinpath("CentrifugalCompressor", "IMP_mesh.cgns"), "Passage PER2", "Passage PER1",
        7, 1.0e-7),
        (joinpath("VariableNGV", "VariableNGV_mesh.cgns"), "Passage.PeriodicHigh",
        "Passage.PeriodicLow", 12, 1.0e-7)
    )
        fpath = joinpath(showcase_root, rel)
        isfile(fpath) || continue
        z = get_zone(read_mesh(CGNSReader(), fpath), 1)
        uw = unwrap_cylindrical_coords(cs_z, z)
        res = verify_periodic_theta_shift(cs_z, uw, z, ph, pl, nb; tol = tol)
        @test res.matched
    end

    star_path = joinpath(showcase_root, "STARCompressor", "STARCompressor_mesh.cgns")
    if isfile(star_path)
        m_s = read_mesh(CGNSReader(), star_path)
        z_r1 = get_zone(m_s, "R1.FlowpathR1")
        z_s1 = get_zone(m_s, "S1.FlowpathS1")
        @test verify_periodic_theta_shift(
            cs_z, unwrap_cylindrical_coords(cs_z, z_r1), z_r1,
            "R1PeriodicHigh", "R1PeriodicLow", 15; tol = 1.0e-7
        ).matched
        @test verify_periodic_theta_shift(
            cs_z, unwrap_cylindrical_coords(cs_z, z_s1), z_s1,
            "S1PeriodicHigh", "S1PeriodicLow", 23; tol = 1.0e-7
        ).matched
    end

    vngv_path = joinpath(showcase_root, "VariableNGV", "VariableNGV_mesh.cgns")
    if isfile(vngv_path)
        z_v = get_zone(read_mesh(CGNSReader(), vngv_path), 1)
        b_ids = sort!(unique(z_v.patches["Passage.Blade"].face_nodes))
        X0_v = z_v.coords[:, b_ids]
        Xv_a = copy(X0_v)
        hinge = RefAxis("v_hinge", SVector(0.0, 0.025, 0.0), SVector(0.0, 1.0, 0.0))
        dv_rot = RigidAxisRotationDV("stagger", collect(1:length(b_ids)), hinge; scale = 1.0)
        apply_design_var!(Xv_a, dv_rot, view([deg2rad(5.0)], 1:1))
        # Mode A pure rigid rotation preserves pairwise distances.
        @test abs(norm(Xv_a[:, 1] - Xv_a[:, end]) - norm(X0_v[:, 1] - X0_v[:, end])) <
              1.0e-14
    end
end
