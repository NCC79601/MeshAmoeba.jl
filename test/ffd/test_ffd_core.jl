using Test
using Enzyme
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using JET
using MeshAmoeba

@testset "BSplineFFD Core, Embedding & Nested Evaluation" begin
    @testset "Box Creation, Clamping Validation & Folded FFD Rejection" begin
        ffd2 = create_box_ffd(
            "meridional", SVector(0.0, 0.1), SVector(1.0, 0.5), (5, 4);
            clamped_faces = ((1, 1), (0, 0))
        )
        @test n_cp_per_axis(ffd2) == (5, 4)
        @test n_cp_total(ffd2) == 20
        validate_ffd_jacobian(ffd2)

        # Insufficient control points for clamped layers.
        @test_throws ArgumentError create_box_ffd(
            "bad_clamp", SVector(0.0, 0.0), SVector(1.0, 1.0), (2, 2);
            clamped_faces = ((1, 1), (0, 0))
        )
        # Degree smaller than clamped layers.
        @test_throws ArgumentError create_box_ffd(
            "bad_deg", SVector(0.0, 0.0), SVector(1.0, 1.0), (6, 4);
            degrees = (1, 1), clamped_faces = ((2, 0), (0, 0))
        )

        # Folded 2D FFD control net must be rejected.
        ffd_fold = create_box_ffd("fold", SVector(0.0, 0.0), SVector(1.0, 1.0), (4, 4))
        ffd_fold.control_points[1, 2, :] .= 2.5
        @test_throws ArgumentError validate_ffd_jacobian(ffd_fold)

        # Folded 3D FFD control net must be rejected.
        ffd_fold3 = create_box_ffd(
            "fold3", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (4, 4, 4)
        )
        ffd_fold3.control_points[1, 2, :, :] .= 2.5
        @test_throws ArgumentError validate_ffd_jacobian(ffd_fold3)

        # Left-handed (det(J) < 0) parameterization must be rejected.
        ffd_lh = create_box_ffd("lh", SVector(0.0, 0.0), SVector(1.0, 1.0), (3, 3))
        ffd_lh.control_points[1, :, :] .= 1.0 .- ffd_lh.control_points[1, :, :]
        @test_throws ArgumentError validate_ffd_jacobian(ffd_lh)
    end

    @testset "2D 90-Degree Centrifugal Bend & 3D Twisted FFD Point Inversion" begin
        # 2D annular 90-degree bend (axial -> radial) with right-handed Jacobian (det > 0).
        nu, nv = 5, 4
        r_in, r_out = 0.06, 0.12
        deg = (3, 3)
        knots = (clamped_uniform_knots(nu, deg[1]), clamped_uniform_knots(nv, deg[2]))
        cps2 = Array{Float64}(undef, 2, nu, nv)
        for j in 1:nv, i in 1:nu

            phi = 0.5 * pi * (i - 1) / (nu - 1)
            r = r_out - (r_out - r_in) * (j - 1) / (nv - 1)
            cps2[1, i, j] = r * sin(phi)
            cps2[2, i, j] = 0.2 - r * cos(phi)
        end
        ffd_bend = BSplineFFD{2, Float64}("bend", deg, knots, cps2, ((0, 0), (0, 0)))
        validate_ffd_jacobian(ffd_bend)

        # Sample points generated from known (u, v) inside the bent channel.
        xi_true = [
            SVector(0.15, 0.2), SVector(0.55, 0.8), SVector(0.92, 0.45), SVector(0.0, 1.0)]
        pts2 = hcat(
            [eval_bspline_surface(
                 cps2, x[1], x[2], deg[1], deg[2], knots[1], knots[2], Val(2))
             for x in xi_true]...
        )
        emb2 = embed_points(ffd_bend, pts2; tol = 1.0e-12)
        for (i, xt) in enumerate(xi_true)
            @test norm(SVector(emb2.params[1, i], emb2.params[2, i]) - xt) < 1.0e-11
        end

        # 3D twisted FFD block.
        ffd3 = create_box_ffd("twist3", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (
            4, 4, 4))
        for k in 1:4, j in 1:4, i in 1:4
            z = (k - 1) / 3.0
            ang = 0.35 * z
            x = ffd3.control_points[1, i, j, k] - 0.5
            y = ffd3.control_points[2, i, j, k] - 0.5
            ffd3.control_points[1, i, j, k] = 0.5 + x * cos(ang) - y * sin(ang)
            ffd3.control_points[2, i, j, k] = 0.5 + x * sin(ang) + y * cos(ang)
        end
        validate_ffd_jacobian(ffd3)
        xi3 = [SVector(0.2, 0.3, 0.7), SVector(0.85, 0.15, 0.4), SVector(0.5, 0.9, 0.95)]
        pts3 = hcat(
            [eval_bspline_volume(
                 ffd3.control_points, x[1], x[2], x[3], ffd3.degrees, ffd3.knots)
             for x in xi3]...
        )
        emb3 = embed_points(ffd3, pts3; tol = 1.0e-12)
        for (i, xt) in enumerate(xi3)
            @test norm(SVector(emb3.params[1, i], emb3.params[2, i], emb3.params[3, i]) -
                       xt) <
                  1.0e-11
        end

        # Out-of-box query clamps parametric coordinates to [0, 1]^Dim cleanly.
        xi_oob, res_oob = invert_ffd_point(
            ffd3, SVector(1.5, -0.2, 0.5); max_iter = 30
        )
        @test all(0.0 .<= xi_oob .<= 1.0)
        @test res_oob > 0.1

        # Millimeter-scale FFD box exercises scale-invariant Levenberg-Marquardt damping.
        ffd_mm = create_box_ffd(
            "mm_box", SVector(0.0, 0.0, 0.0), SVector(1.0e-3, 1.0e-3, 1.0e-3), (3, 3, 3)
        )
        xi_mm_true = SVector(0.3, 0.7, 0.2)
        pt_mm = xi_mm_true * 1.0e-3
        xi_mm, res_mm = invert_ffd_point(ffd_mm, pt_mm; tol = 1.0e-15)
        @test norm(xi_mm - xi_mm_true) < 1.0e-11
        @test res_mm < 1.0e-14
    end

    @testset "Single-Block Zero-Alloc, Zero-Deform Identity & Enzyme AD" begin
        ffd = create_box_ffd(
            "box", SVector(0.0, 0.0, 0.0), SVector(2.0, 1.0, 1.0), (4, 3, 3);
            clamped_faces = ((1, 0), (0, 0), (0, 0))
        )
        pts = [0.4 1.1 1.7 0.8;
               0.2 0.6 0.8 0.5;
               0.3 0.7 0.4 0.9]
        emb = embed_points(ffd, pts)
        dP = zeros(Float64, 3, n_cp_total(ffd))
        dX = zeros(Float64, 3, size(pts, 2))
        eval_ffd_displacement!(dX, dP, emb)
        @test maximum(abs, dX) == 0.0
        @test (@allocated eval_ffd_displacement!(dX, dP, emb)) == 0
        JET.@test_opt eval_ffd_displacement!(dX, dP, emb)

        dP_val = [0.05 * sin(0.7 * j + d) for d in 1:3, j in 1:n_cp_total(ffd)]
        dP_dir = [cos(0.3 * j + 1.1 * d) for d in 1:3, j in 1:n_cp_total(ffd)]
        fill!(dX, 0.0)
        dX_fwd = zeros(Float64, size(dX))
        Enzyme.autodiff(
            Forward, eval_ffd_displacement!,
            Duplicated(dX, dX_fwd), Duplicated(dP_val, dP_dir), Const(emb)
        )
        # Central FD check.
        h = 1.0e-4
        dXp = zeros(size(dX))
        dXm = zeros(size(dX))
        eval_ffd_displacement!(dXp, dP_val + h * dP_dir, emb)
        eval_ffd_displacement!(dXm, dP_val - h * dP_dir, emb)
        @test norm(dX_fwd - (dXp - dXm) / (2h)) < 1.0e-10

        # Reverse vs Forward inner-product test.
        bX = [0.4 * i - 0.3 * d for d in 1:3, i in 1:size(pts, 2)]
        bX_copy = copy(bX)
        bP = zeros(size(dP_val))
        fill!(dX, 0.0)
        Enzyme.autodiff(
            Reverse, eval_ffd_displacement!,
            Duplicated(dX, bX_copy), Duplicated(dP_val, bP), Const(emb)
        )
        @test abs(dot(bX, dX_fwd) - dot(bP, dP_dir)) < 1.0e-13
    end

    @testset "Nested FFD (:param_space & :physical_additive), AD & Nonlinear C0/C1 Continuity" begin
        parent = create_box_ffd(
            "parent", SVector(0.0, 0.0, 0.0), SVector(2.0, 2.0, 2.0), (5, 4, 4)
        )
        child_ps = create_box_ffd(
            "child_ps", SVector(0.4, 0.4, 0.4), SVector(1.6, 1.6, 1.6), (5, 4, 4);
            clamped_faces = ((2, 0), (0, 0), (0, 0))
        )
        child_pa = create_box_ffd(
            "child_pa", SVector(0.2, 0.2, 0.2), SVector(1.8, 1.8, 1.8), (4, 3, 3)
        )

        tree = build_nested_ffd_tree(
            [parent, child_ps, child_pa],
            [0, 1, 1],
            [:root, :param_space, :physical_additive]
        )
        ws = FFDWorkspace(tree)

        pts_p = [0.2 1.8; 0.3 1.7; 0.3 1.7]
        pts_c = [0.5 1.0 1.4; 0.7 1.1 1.3; 0.6 1.0 1.4]
        pts_a = [0.9 1.5; 0.5 1.4; 0.8 1.2]
        X_0 = hcat(pts_p, pts_c, pts_a)
        emb_p = embed_points(parent, pts_p; point_indices = [1, 2])
        emb_c = embed_points(child_ps, pts_c; point_indices = [3, 4, 5])
        emb_a = embed_points(child_pa, pts_a; point_indices = [6, 7])
        pemb_c = embed_points(parent, pts_c; point_indices = [3, 4, 5])
        pemb_a = embed_points(parent, pts_a; point_indices = [6, 7])
        embs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[emb_p, emb_c, emb_a]
        pembs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, pemb_c, pemb_a]

        # Bit-exact zero deformation identity and zero heap allocations.
        dP_zero = [zeros(Float64, 3, n_cp_total(n.block)) for n in tree.nodes]
        X_out = similar(X_0)
        deform_nested_ffd!(X_out, X_0, tree, embs, pembs, dP_zero, ws)
        @test maximum(abs, X_out - X_0) == 0.0
        @test (@allocated deform_nested_ffd!(X_out, X_0, tree, embs, pembs, dP_zero, ws)) ==
              0

        # Guard: 6-arg overload rejects non-:root nodes with embedded points.
        @test_throws ArgumentError deform_nested_ffd!(X_out, X_0, tree, embs, dP_zero, ws)
        # Guard: :param_space requires explicit parent_embeddings entry.
        pembs_missing = Union{Nothing, FFDBlockEmbedding{3, Float64}}[
            nothing, nothing, pemb_a]
        @test_throws ArgumentError deform_nested_ffd!(
            X_out, X_0, tree, embs, pembs_missing, dP_zero, ws
        )

        # Enzyme Forward vs Reverse vs Central FD on exact nested composition.
        dP_val = [Float64[0.02 * sin(0.5 * nid + 0.3 * j + d)
                          for d in 1:3, j in 1:n_cp_total(n.block)]
                  for (nid, n) in enumerate(tree.nodes)]
        dP_dir = [Float64[cos(0.7 * nid + 0.2 * j + 1.3 * d)
                          for d in 1:3, j in 1:n_cp_total(n.block)]
                  for (nid, n) in enumerate(tree.nodes)]
        bP = [zeros(size(m)) for m in dP_val]
        bX = [0.2 * j - 0.1 * d for d in 1:3, j in 1:size(X_0, 2)]
        bX_copy = copy(bX)

        X_fwd = zeros(size(X_0))
        ws_fwd = FFDWorkspace(tree)
        Enzyme.autodiff(
            Forward, deform_nested_ffd!,
            Duplicated(X_out, X_fwd), Const(X_0), Const(tree), Const(embs), Const(pembs),
            Duplicated(dP_val, dP_dir), Duplicated(ws, ws_fwd)
        )

        # Central FD.
        h = 1.0e-5
        Xp = similar(X_0)
        Xm = similar(X_0)
        dPp = [dP_val[i] + h * dP_dir[i] for i in eachindex(dP_val)]
        dPm = [dP_val[i] - h * dP_dir[i] for i in eachindex(dP_val)]
        deform_nested_ffd!(Xp, X_0, tree, embs, pembs, dPp, ws)
        deform_nested_ffd!(Xm, X_0, tree, embs, pembs, dPm, ws)
        @test norm(X_fwd - (Xp - Xm) / (2h)) < 1.0e-9

        # Reverse mode.
        ws_rev = FFDWorkspace(tree)
        Enzyme.autodiff(
            Reverse, deform_nested_ffd!,
            Duplicated(X_out, bX_copy), Const(X_0), Const(tree), Const(embs), Const(pembs),
            Duplicated(dP_val, bP), Duplicated(ws, ws_rev)
        )
        rhs = sum(dot(bP[i], dP_dir[i]) for i in eachindex(dP_val))
        @test abs(dot(bX, X_fwd) - rhs) < 1.0e-13

        # Verify :physical_additive explicitly accumulates direct parent displacement.
        deform_nested_ffd!(X_out, X_0, tree, embs, pembs, dP_val, ws)
        dX_parent_pa = zeros(3, size(X_0, 2))
        dX_child_pa = zeros(3, size(X_0, 2))
        eval_ffd_displacement!(dX_parent_pa, dP_val[1], pemb_a)
        eval_ffd_displacement!(dX_child_pa, dP_val[3], emb_a)
        @test norm(dX_parent_pa[:, 6:7]) > 1.0e-3
        @test norm(X_out[:, 6:7] -
                   (X_0[:, 6:7] + dX_parent_pa[:, 6:7] + dX_child_pa[:, 6:7])) <
              1.0e-13

        # Nonlinear-parent exact C0 & C1 continuity across clamped u=0 child face.
        dP_nl = [zeros(Float64, 3, n_cp_total(n.block)) for n in tree.nodes]
        # Nonlinear parent deformation (quadratic + sinusoidal bend).
        p_flat = flat_control_points(parent)
        for j in 1:n_cp_total(parent)
            x, y, z = p_flat[1, j], p_flat[2, j], p_flat[3, j]
            dP_nl[1][2, j] = 0.08 * sin(pi * x / 2.0) + 0.03 * z^2
            dP_nl[1][3, j] = 0.05 * x * y
        end
        # Non-zero child interior displacement on unlocked layers (i >= 3 since cmin = 2).
        for j in 1:n_cp_total(child_ps)
            dP_nl[2][1, j] = 0.04 * (j % 5)
            dP_nl[2][2, j] = -0.03 * (j % 3)
        end
        eps_c = 1.0e-5
        probe_pts = [0.4 (0.4 + eps_c) (0.4 + 2 * eps_c);
                     1.0 1.0 1.0;
                     1.0 1.0 1.0]
        emb_probe_p = embed_points(parent, probe_pts; point_indices = [1, 2, 3])
        emb_probe_c = embed_points(child_ps, probe_pts; point_indices = [1, 2, 3])
        Xp_nl = zeros(3, 3)
        Xc_nl = zeros(3, 3)
        no_pembs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, nothing, nothing]
        probe_pembs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[
            nothing, emb_probe_p, nothing]
        deform_nested_ffd!(
            Xp_nl, probe_pts, tree,
            Union{Nothing, FFDBlockEmbedding{3, Float64}}[emb_probe_p, nothing, nothing],
            no_pembs,
            dP_nl, ws
        )
        deform_nested_ffd!(
            Xc_nl, probe_pts, tree,
            Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, emb_probe_c, nothing],
            probe_pembs,
            dP_nl, ws
        )
        # Exact C0 continuity across clamped child-parent boundary (zero Schoenberg tear).
        @test norm(Xc_nl[:, 1] - Xp_nl[:, 1]) < 1.0e-13
        # With cmin = 2 layers clamped on degree-3 child, directional slope matches parent.
        slope_diff = norm((Xc_nl[:, 2] - Xc_nl[:, 1]) - (Xp_nl[:, 2] - Xp_nl[:, 1])) / eps_c
        @test slope_diff < 1.0e-4
        # Parent-mapped base face displacement remains non-trivial under nonlinear parent.
        @test norm(Xc_nl[:, 1] - probe_pts[:, 1]) > 1.0e-3
    end

    @testset "2D bezier_hermite piecewise cubic spline FFD" begin
        @test piecewise_cubic_bezier_knots(4) == [0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0]
        @test piecewise_cubic_bezier_knots(7) ≈
              [0.0, 0.0, 0.0, 0.0, 0.5, 0.5, 0.5, 1.0, 1.0, 1.0, 1.0]
        @test_throws ArgumentError piecewise_cubic_bezier_knots(5)
        @test_throws ArgumentError create_box_ffd(
            "bad3d", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (4, 2, 2);
            degrees = (3, 1, 1), curve_type = :bezier_hermite
        )
        ffd_bz = create_box_ffd(
            "merid_bz", SVector(0.0, 0.1), SVector(1.0, 0.5), (7, 2);
            degrees = (3, 1), curve_type = :bezier_hermite
        )
        @test ffd_bz.knots[1] ≈ piecewise_cubic_bezier_knots(7)
        # Interior knot u = 0.5 interpolates anchor control point index 4 (zero overshoot).
        pts_mid = [0.5; 0.3;;]
        emb_mid = embed_points(ffd_bz, pts_mid)
        @test size(emb_mid.weights, 2) == 1
        dP = zeros(Float64, 2, n_cp_total(ffd_bz))
        # Shift only anchor #4 (both j=1 and j=2 rows) by (0.04, -0.02).
        dP[:, 4] .= (0.04, -0.02)
        dP[:, 11] .= (0.04, -0.02)
        dX = zeros(Float64, 2, 1)
        eval_ffd_displacement!(dX, dP, emb_mid)
        @test dX[:, 1] ≈ [0.04, -0.02] atol = 1.0e-12

        # Bi-cubic 2D Bezier (cubic along both u and v)
        ffd_bc = create_box_ffd(
            "merid_bc", SVector(0.0, 0.1), SVector(1.0, 0.5), (7, 4);
            degrees = (3, 3), curve_type = :bezier_hermite
        )
        @test ffd_bc.knots[1] ≈ piecewise_cubic_bezier_knots(7)
        @test ffd_bc.knots[2] ≈ piecewise_cubic_bezier_knots(4)
        # Shift only v-handle j=2 along all columns and verify cubic Bernstein weighting at v=0.5 (3/8).
        dP_bc = zeros(Float64, 2, n_cp_total(ffd_bc))
        for i in 1:7
            dP_bc[1, 7 + i] = 0.08
        end
        emb_bc = embed_points(ffd_bc, [0.5; 0.3;;])
        dX_bc = zeros(Float64, 2, 1)
        eval_ffd_displacement!(dX_bc, dP_bc, emb_bc)
        @test isapprox(dX_bc[1, 1], 0.08 * 0.375; atol = 1.0e-12)
    end
end
