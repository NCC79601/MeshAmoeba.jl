using Test
using Aqua
using JET
using LinearAlgebra: I
using StaticArrays: SMatrix, SVector
using MeshAmoeba

@testset "Package Hygiene & Static Analysis (Aqua & JET)" begin
    @testset "Aqua.test_all" begin
        Aqua.test_all(MeshAmoeba; ambiguities = false)
    end

    @testset "Exported Public API Docstring Coverage" begin
        exported = filter(s -> s !== :MeshAmoeba, names(MeshAmoeba))
        missing_docs = Symbol[]
        for sym in exported
            d = Base.Docs.doc(Base.Docs.Binding(MeshAmoeba, sym))
            if occursin("No documentation found", string(d))
                push!(missing_docs, sym)
            end
        end
        @test isempty(missing_docs)
    end

    @testset "JET Type Stability on Mesh & Quality Hot Kernels" begin
        coords = [0.0 1.0 0.0 0.0;
                  0.0 0.0 1.0 0.0;
                  0.0 0.0 0.0 1.0]
        patch = BoundaryPatch("tri", UInt8[CGNS_TRI_3], [1, 2, 3], [1, 4])
        zone = UnstructuredZone{Float64}(
            "tet_zone",
            coords,
            UInt8[CGNS_TETRA_4],
            [1, 2, 3, 4],
            [1, 5],
            Dict("tri" => patch)
        )
        mesh = DeformableMesh(zone)

        JET.@test_opt node_coord(zone, 1)
        JET.@test_opt cell_vertices(zone, 1)
        JET.@test_opt patch_face_vertices(patch, 1)
        JET.@test_opt cgns_num_nodes(CGNS_TETRA_4)
        JET.@test_opt get_zone(mesh, 1)
        JET.@test_opt cell_volume(zone, 1)
        JET.@test_opt cell_scaled_jacobian(zone, 1)
        JET.@test_opt cell_min_angle_deg(zone, 1)
        JET.@test_opt compute_zone_quality(zone)
        JET.@test_opt compute_mesh_quality(mesh)
        rep_q = compute_zone_quality(zone)
        JET.@test_opt is_valid_quality(rep_q)
        JET.@test_opt MeshAmoeba._canon_tri(3, 1, 2)
        JET.@test_opt MeshAmoeba._canon_quad(4, 2, 3, 1)
        JET.@test_opt MeshAmoeba._cell_outward_face(
            zone.cell_nodes, 1, CGNS_TETRA_4, 1
        )
        rep_t = validate_zone_topology(zone; check_nonconformal = false)
        JET.@test_opt strip_internal_interface_patches(zone; report = rep_t)
        JET.@test_opt source_patch_name(PatchConfig(
            "blade", "Passage.Blade", :wall, :deform, ""))

        # Geometry hot kernels
        pts3 = [SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0)]
        tree3 = build_point_tree(pts3)
        JET.@test_opt nearest_point(tree3, pts3, SVector(0.1, 0.2, 0.0))

        cs_cyl = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        JET.@test_opt coord_forward(cs_cyl, SVector(1.0, 0.5, 0.2))
        JET.@test_opt coord_inverse(cs_cyl, SVector(0.2, 1.0, 0.5))

        k1 = clamped_uniform_knots(2, 1)
        cps_c = [0.0 1.0; 0.2 0.4]
        JET.@test_opt eval_bspline_curve(cps_c, 0.5, 1, k1)
        cps_v = zeros(Float64, 3, 2, 2, 2)
        JET.@test_opt eval_bspline_volume(cps_v, 0.5, 0.5, 0.5, (1, 1, 1), (k1, k1, k1))
        mc = MeridionalCurve([0.0 0.5 1.0; 0.2 0.3 0.25]; degree = 2)
        JET.@test_opt project_meridional_curve(mc, SVector(0.5, 0.4))

        # FFD hot kernels
        ffd = create_box_ffd(
            "jet_box", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (3, 3, 3)
        )
        pts_ffd = [0.2 0.8; 0.3 0.7; 0.4 0.6]
        emb_ffd = embed_points(ffd, pts_ffd)
        dP_ffd = zeros(Float64, 3, n_cp_total(ffd))
        dX_ffd = zeros(Float64, 3, 2)
        JET.@test_opt eval_ffd_displacement!(dX_ffd, dP_ffd, emb_ffd)
        ntree = build_nested_ffd_tree([ffd], [0], [:root])
        nws = FFDWorkspace(ntree)
        nembs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[emb_ffd]
        JET.@test_opt deform_nested_ffd!(dX_ffd, pts_ffd, ntree, nembs, [dP_ffd], nws)
        dv_jet = LocalShiftDV("s", [1, 2], SVector(1.0, 0.0, 0.0))
        JET.@test_opt apply_design_var!(dP_ffd, dv_jet, view([0.1], 1:1))
        rp = RefPlane("p", SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        JET.@test_opt apply_cp_constraint!(
            dP_ffd, MirroredCPConstraint("m", rp; clamped_indices = [1, 2])
        )
        JET.@test_opt apply_surface_constraint!(
            dX_ffd, PlaneProjectionConstraint("proj", [1, 2], rp)
        )

        # Turbomachinery kernels
        ffd2 = create_box_ffd("m2", SVector(0.0, 0.2), SVector(0.5, 0.5), (4, 3))
        spec = TipClearanceSpec([0.2, 0.5, 0.8], 0.01)
        tip_buf = zeros(Float64, 2, 3)
        JET.@test_opt eval_tip_clearance_curve!(
            tip_buf, ffd2.control_points, ffd2.degrees, ffd2.knots, spec
        )
        cs_tm = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0))
        ew_c = EndwallProjectionConstraint("ew", cs_tm, [1, 2], ffd2; side = :hub)
        cps_buf = zeros(Float64, 2, 4)
        JET.@test_opt apply_endwall_projection!(dX_ffd, ew_c, ffd2.control_points, cps_buf)
        mp_uv = [0.5 0.5 0.5; 0.0 0.5 1.0]
        mp_c = MixingPlaneConstraint("mp", cs_tm, [1, 2], ffd2, mp_uv; degree = 2)
        mp_s = zeros(Float64, 2, 3)
        mp_cp = zeros(Float64, 2, 3)
        JET.@test_opt apply_mixing_plane_projection!(
            dX_ffd, mp_c, ffd2.control_points, mp_s, mp_cp
        )

        # IDWarp Wave 1 hot kernels
        JET.@test_opt idw_distance_weight(0.25, 1.5, 0.25, 3.0, 5.0)
        JET.@test_opt c2_compact_window(0.4)
        H_id = SMatrix{3, 3, Float64, 9}(1.0, 0.1, 0.0, 0.0, 1.2, 0.1, 0.0, 0.0, 0.9)
        JET.@test_opt polar_so3(H_id)
        JET.@test_opt rodrigues_between_normals(
            SVector(0.0, 0.0, 1.0), SVector(0.0, 0.6, 0.8)
        )
        JET.@test_opt rotation_2d_between_tangents(
            SVector(1.0, 0.0), SVector(0.6, 0.8)
        )
        x_s_jet = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
        tris_jet = reshape([1, 2, 3], 3, 1)
        quads_jet = Matrix{Int}(undef, 4, 0)
        conn_jet = build_rotation_connectivity(x_s_jet, tris_jet, quads_jet)
        M_jet = fill(SMatrix{3, 3, Float64, 9}(I), 3)
        b_jet = fill(SVector(0.0, 0.0, 0.0), 3)
        JET.@test_opt extract_surface_transforms!(
            M_jet, b_jet, x_s_jet, x_s_jet, conn_jet, ProcrustesRotationExtractor()
        )
        JET.@test_opt extract_surface_transforms!(
            M_jet, b_jet, x_s_jet, x_s_jet, conn_jet, RodriguesRotationExtractor()
        )
        # IDWarp Wave 2 hot kernels
        topo_jet = build_idwarp_topology(
            x_s_jet, ones(3), [1, 2, 3], 3;
            options = IDWarpOptions(leaf_size = 2, error_tol = 1.0e-3)
        )
        st_jet = zero_active_state(topo_jet)
        X_out_jet = copy(x_s_jet)
        JET.@test_opt pushup_condensed_tree!(
            st_jet.M_tree, st_jet.b_tree, st_jet.M_surf, st_jet.b_surf, topo_jet
        )
        JET.@test_opt pushdown_condensed_tree!(
            st_jet.M_surf, st_jet.b_surf, st_jet.M_tree, st_jet.b_tree, topo_jet
        )
        JET.@test_opt eval_idwarp_direct!(
            X_out_jet, x_s_jet, x_s_jet, st_jet.M_surf, st_jet.b_surf, topo_jet
        )
        JET.@test_opt target_modules = (MeshAmoeba,) eval_idwarp_tree!(
            X_out_jet, x_s_jet, x_s_jet, st_jet.M_surf, st_jet.b_surf,
            st_jet.M_tree, st_jet.b_tree, topo_jet; threaded = false
        )
        # Flowpath plan/state evaluation hot kernel
        fp_x = [0.2 0.2 0.4 0.4 0.2 0.2 0.4 0.4;
                0.0 0.05 0.0 0.1 0.0 0.05 0.0 0.1;
                0.0 0.0 0.0 0.0 0.4 0.4 0.4 0.4]
        fp_cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        fp_zone = UnstructuredZone("z_jet", fp_x, UInt8[], Int[], Int[1],
            Dict("hub" => BoundaryPatch("hub", UInt8[CGNS_QUAD_4], [1, 2, 6, 5], [1, 5]),
                "shroud" =>
                    BoundaryPatch("shroud", UInt8[CGNS_QUAD_4], [3, 4, 8, 7], [1, 5]),
                "blade" => BoundaryPatch("blade", UInt8[CGNS_QUAD_4], [1, 3, 7, 5], [1, 5])))
        fp_plan = build_flowpath_plan(
            fp_zone, fp_x, nothing, fp_cs;
            blade_verts = [1, 3, 5, 7],
            hub_verts = [1, 2, 5, 6],
            shroud_verts = [3, 4, 7, 8]
        )
        fp_state = FlowpathState(fp_plan)
        fp_out = copy(fp_x)
        JET.@test_opt target_modules = (MeshAmoeba,) evaluate_mesh!(
            fp_out, fp_plan, fp_state, 1:size(fp_x, 2); threaded = false
        )

        # Geometric constraint hot kernels
        ks_vals = [1.0, 2.0, 1.5]
        JET.@test_opt ks_max(ks_vals, 1, 3, 20.0)
        JET.@test_opt ks_min(ks_vals, 1, 3, 20.0)
        JET.@test_opt menger_curvature_sq(
            SVector(0.0, 0.0, 0.0), SVector(0.5, 0.2, 0.0), SVector(1.0, 0.0, 0.0)
        )
        Xc = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
              0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
              0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
        qc = [1 5 1 2 3 4; 4 6 2 3 4 1; 3 7 6 7 8 5; 2 8 5 6 7 8]
        tm_c = SurfaceTriMesh(Xc, zeros(Int, 3, 0); quads = qc)
        g_buf_c = zeros(4)
        c_gv = build_gauss_volume_constraint("gv", Xc, tm_c.tris)
        c_sa = build_surface_area_constraint("sa", Xc, tm_c.tris)
        c_hpv = build_hexa_partial_volume_constraint(
            "hpv", tm_c,
            SVector(0.2, 0.2, 0.5), SVector(0.8, 0.2, 0.5),
            SVector(0.2, 0.8, 0.5), SVector(0.8, 0.8, 0.5),
            2, 2, SVector(0.0, 0.0, 1.0)
        )
        c_mc = build_menger_curvature_constraint("mc", Xc, [1, 2, 3, 4])
        c_tr = build_thickness_1d(
            "t_raw", tm_c, SVector(0.2, 0.5, 0.5), SVector(0.8, 0.5, 0.5), 2,
            SVector(0.0, 0.0, 1.0); aggregation = :raw
        )
        c_tk = build_thickness_1d(
            "t_ks", tm_c, SVector(0.2, 0.5, 0.5), SVector(0.8, 0.5, 0.5), 2,
            SVector(0.0, 0.0, 1.0); aggregation = :ks, ks_rho = 40.0, sense = :min
        )
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_gv, Xc)
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_sa, Xc)
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_hpv, Xc)
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_mc, Xc)
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_tr, Xc)
        JET.@test_opt eval_constraint!(g_buf_c, 1, c_tk, Xc)
        cset_jet = ConstraintSet(c_gv, c_sa, c_tr, c_tk)
        g_all_jet = zeros(n_total_outputs(cset_jet))
        JET.@test_opt eval_constraints!(g_all_jet, cset_jet, Xc)

        # Obstacle containment & tri-tri primitive hot kernels
        pa = SVector(0.2, 0.3, 0.5)
        qa = SVector(0.8, 0.3, 0.5)
        ta1 = SVector(0.0, 0.0, 0.0)
        ta2 = SVector(1.0, 0.0, 0.0)
        ta3 = SVector(0.0, 1.0, 0.0)
        tb1 = SVector(0.1, 0.1, -0.5)
        tb2 = SVector(0.9, 0.1, 0.5)
        tb3 = SVector(0.1, 0.9, 0.5)
        JET.@test_opt point_triangle_closest(pa, ta1, ta2, ta3)
        JET.@test_opt segment_segment_closest(pa, qa, tb1, tb2)
        JET.@test_opt tri_tri_15_dists_sq(ta1, ta2, ta3, tb1, tb2, tb3)
        JET.@test_opt aabb_dist_sq(ta1, SVector(1.0, 1.0, 1.0), tb1, SVector(0.9, 0.9, 0.9))
        JET.@test_opt tri_tri_intersection_length(ta1, ta2, ta3, tb1, tb2, tb3)
        obs_x_jet = Xc .+ [2.0, 0.0, 0.0]
        obs_tm_jet = SurfaceTriMesh(obs_x_jet, zeros(Int, 3, 0); quads = qc)
        c_oc = build_obstacle_containment_constraint(
            "oc", Xc, tm_c.tris, obs_tm_jet; mode = :keep_out, min_clearance = 0.05
        )
        JET.@test_opt target_modules = (MeshAmoeba,) eval_constraint!(g_buf_c, 1, c_oc, Xc)
        JET.@test_opt target_modules = (MeshAmoeba,) eval_clearance_ks(
            Xc, tm_c.tris, obs_tm_jet, 0.05, 50.0; threaded = true, normalize_ks = true
        )
        JET.@test_opt target_modules = (MeshAmoeba,) total_intersection_length(
            Xc, tm_c.tris, obs_tm_jet; threaded = true
        )

        # YAML serializer config_to_dict type stability
        cfg_jet_path = normpath(
            joinpath(@__DIR__, "..", "..", "examples", "SimpleEllipsoid", "config.yml")
        )
        cfg_jet = load_config(cfg_jet_path)
        JET.@test_opt target_modules = (MeshAmoeba,) config_to_dict(cfg_jet)
    end
end
