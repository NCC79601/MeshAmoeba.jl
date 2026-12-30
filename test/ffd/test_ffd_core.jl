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

    @testset "Core-2: Separable Box Classification, Clamped Cut, 3-Level Additive & AD" begin
        # Separable box with non-Greville uniform CPs (n_cp = 5, degree = 3) must classify analytically.
        blk = create_box_ffd(
            "wing_cut", SVector(0.0, 0.0, 0.0), SVector(2.0, 1.0, 1.0), (5, 5, 4);
            degrees = (3, 3, 3), clamped_faces = ((0, 0), (0, 2), (0, 0))
        )
        pts = [0.5 0.5 0.5 2.5;
               0.5 1.0 1.25 0.5;
               0.5 0.5 0.5 0.5]
        statuses, params, res, ovf, is_aff = classify_ffd_points(blk, pts)
        @test is_aff
        @test statuses == [:inside, :inside, :outside_clamped_cut, :outside_invalid]
        @test ovf == [(1, 2)]
        @test res[1] < 1.0e-10
        @test res[3] ≈ 0.25 atol = 1.0e-10
        @test all(0.0 .<= params .<= 1.0)

        # Curved cage exterior points use KKT active-set clamped-cut certification:
        # +j is clamped (cut allowed), +i is unclamped (rejected with exact overflow face).
        blk_curved = create_box_ffd(
            "curved_cut", SVector(0.0, 0.0, 0.0), SVector(2.0, 1.0, 1.0), (4, 4, 4);
            degrees = (3, 3, 3), clamped_faces = ((0, 0), (0, 2), (0, 0))
        )
        blk_curved.control_points[3, 2, 2, 2] += 0.12
        st_c, _, _, ovf_c, is_aff_c = classify_ffd_points(
            blk_curved, [0.5 2.5; 1.25 0.5; 0.5 0.5]
        )
        @test !is_aff_c
        @test st_c == [:outside_clamped_cut, :outside_invalid]
        @test ovf_c == [(1, 2)]

        # Swept + tapered trapezoidal cage (oblique J+ clamped root face):
        # active-set KKT polish certifies root cuts where unconstrained 3D Newton stalls.
        blk_swept = create_box_ffd(
            "swept_tail", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 0.4), (3, 4, 2);
            degrees = (2, 3, 1), clamped_faces = ((0, 0), (0, 2), (0, 0))
        )
        nu_s, nv_s, nw_s = n_cp_per_axis(blk_swept)
        for k in 1:nw_s, j in 1:nv_s, i in 1:nu_s
            u = (i - 1) / (nu_s - 1)
            v = (j - 1) / (nv_s - 1)
            w = (k - 1) / (nw_s - 1)
            # Sweep aft and taper chord toward tip (v = 0); root is at v = 1 (y = 1).
            x_le = 0.55 * (1.0 - v)
            chord = 0.90 - 0.45 * (1.0 - v)
            blk_swept.control_points[1, i, j, k] = x_le + chord * u
            blk_swept.control_points[2, i, j, k] = v
            blk_swept.control_points[3, i, j, k] = 0.05 + 0.25 * w
        end
        # Point 1: interior; Point 2: past clamped J+ root (y > 1); Point 3: past unclamped -i LE;
        # Point 4: past unclamped +k; Point 5: fillet corner past BOTH clamped J+ (y > 1) and unclamped -k (z < 0.05).
        pts_sw = [0.55 0.45 -0.35 0.55 0.45;
                  0.50 1.18 0.50 0.50 1.18;
                  0.175 0.175 0.175 0.60 -0.02]
        st_sw, _, _, ovf_sw, is_aff_sw = classify_ffd_points(blk_swept, pts_sw)
        @test !is_aff_sw
        @test st_sw ==
              [:inside, :outside_clamped_cut, :outside_invalid, :outside_invalid,
            :outside_clamped_cut]
        @test ovf_sw == [(1, 1), (3, 2)]

        # Affine any_clamped: corner past BOTH clamped +j and unclamped -k is valid cut.
        blk_aff_any = create_box_ffd(
            "aff_any", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (2, 2, 2);
            degrees = (1, 1, 1), clamped_faces = ((0, 0), (0, 1), (0, 0))
        )
        st_aa, _, _, ovf_aa, is_aff_aa = classify_ffd_points(
            blk_aff_any, [0.5 0.5; 1.2 0.5; -0.1 -0.1]
        )
        @test is_aff_aa
        @test st_aa == [:outside_clamped_cut, :outside_invalid]
        @test ovf_aa == [(3, 1)]

        # Acute 45-degree swept parallelogram counterexample:
        # P = (2.2, 0.9, 0.5) is strictly inside the active span (y = 0.9 < 1.0)
        # sticking out of unclamped +i; contravariant normal guard MUST reject it.
        blk_acute = create_box_ffd(
            "acute_sweep", SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), (2, 3, 2);
            degrees = (1, 1, 1), clamped_faces = ((0, 0), (1, 1), (0, 0))
        )
        for k in 1:2, j in 1:3, i in 1:2
            u = Float64(i - 1)
            v = Float64(j - 1) / 2.0
            w = Float64(k - 1)
            blk_acute.control_points[1, i, j, k] = u + v
            blk_acute.control_points[2, i, j, k] = v
            blk_acute.control_points[3, i, j, k] = w
        end
        # Perturb one interior-corner CP slightly so it exercises the KKT !is_affine path.
        blk_acute.control_points[1, 2, 3, 2] += 0.01
        st_ac, _, _, ovf_ac, is_aff_ac = classify_ffd_points(
            blk_acute, [2.2 1.8 -0.5; 0.9 1.15 0.0; 0.5 0.5 0.5]
        )
        @test !is_aff_ac
        @test st_ac == [:outside_invalid, :outside_clamped_cut, :outside_invalid]
        @test (1, 2) in ovf_ac
        @test (1, 1) in ovf_ac

        # 2-level cap on :param_space.
        b_a = create_box_ffd("A", SVector(-1.0, -1.0, -1.0), SVector(3.0, 3.0, 3.0), (
            2, 2, 2))
        b_b = create_box_ffd("B", SVector(-0.5, -0.5, -0.5), SVector(2.5, 2.5, 2.5), (
            2, 2, 2))
        b_c = create_box_ffd(
            "C", SVector(0.0, 0.0, 0.0), SVector(2.0, 1.0, 1.0), (4, 4, 4);
            clamped_faces = ((0, 0), (0, 2), (0, 0))
        )
        @test_throws ArgumentError build_nested_ffd_tree(
            [b_a, b_b, b_c], [0, 1, 2], [:root, :physical_additive, :param_space]
        )
        # Child under a :param_space parent (even :physical_additive) must be rejected.
        @test_throws ArgumentError build_nested_ffd_tree(
            [b_a, b_b, b_c], [0, 1, 2], [:root, :param_space, :physical_additive]
        )

        # 3-level :physical_additive (A -> B -> C) with 0-nnz clamped-cut point inheriting u_A + u_B.
        tree3 = build_nested_ffd_tree(
            [b_a, b_b, b_c], [0, 1, 2], [:root, :physical_additive, :physical_additive]
        )
        X3 = [0.5 0.5;
              0.4 1.3;
              0.5 0.5]
        st3, prm3, _, _, _ = classify_ffd_points(b_c, X3)
        @test st3 == [:inside, :outside_clamped_cut]
        W3 = MeshAmoeba._assemble_sparse_weights(b_c, prm3; active_mask = st3 .== :inside)
        @test count(!iszero, view(W3, :, 2)) == 0
        emb_c = FFDBlockEmbedding{3, Float64}("C", [1, 2], prm3, W3)
        emb_a = embed_points(b_a, X3; point_indices = [1, 2])
        emb_b = embed_points(b_b, X3; point_indices = [1, 2])
        embs3 = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, nothing, emb_c]
        pembs3 = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, nothing, emb_b]
        anc3 = [
            Tuple{Int, FFDBlockEmbedding{3, Float64}}[],
            Tuple{Int, FFDBlockEmbedding{3, Float64}}[],
            [(2, emb_b), (1, emb_a)]
        ]
        dP3 = [Float64[0.03 * nid + 0.01 * d + 0.002 * j
                       for d in 1:3, j in 1:n_cp_total(n.block)]
               for (nid, n) in enumerate(tree3.nodes)]
        X_out3 = similar(X3)
        ws3 = FFDWorkspace(tree3)
        deform_nested_ffd!(X_out3, X3, tree3, embs3, pembs3, anc3, dP3, ws3)
        dA = zeros(3, 2)
        dB = zeros(3, 2)
        dC = zeros(3, 2)
        eval_ffd_displacement!(dA, dP3[1], emb_a)
        eval_ffd_displacement!(dB, dP3[2], emb_b)
        eval_ffd_displacement!(dC, ws3.clamped_deltas[3], emb_c)
        @test norm(dC[:, 2]) == 0.0
        @test norm(dA[:, 2]) > 0.01
        @test norm(dB[:, 2]) > 0.01
        @test X_out3[:, 1] ≈ X3[:, 1] + dA[:, 1] + dB[:, 1] + dC[:, 1] atol = 1.0e-13
        @test X_out3[:, 2] ≈ X3[:, 2] + dA[:, 2] + dB[:, 2] atol = 1.0e-13

        # Enzyme Forward & Reverse AD parity on 8-arg deform_nested_ffd!.
        dP3_dir = [Float64[cos(0.4 * nid + 0.3 * j + d)
                           for d in 1:3, j in 1:n_cp_total(n.block)]
                   for (nid, n) in enumerate(tree3.nodes)]
        X_fwd3 = zeros(size(X3))
        ws3_fwd = FFDWorkspace(tree3)
        Enzyme.autodiff(
            Forward, deform_nested_ffd!,
            Duplicated(X_out3, X_fwd3), Const(X3), Const(tree3),
            Const(embs3), Const(pembs3), Const(anc3),
            Duplicated(dP3, dP3_dir), Duplicated(ws3, ws3_fwd)
        )
        bX3 = [0.7 -0.3; 0.2 0.9; -0.5 0.4]
        bP3 = [zeros(size(m)) for m in dP3]
        ws3_rev = FFDWorkspace(tree3)
        Enzyme.autodiff(
            Reverse, deform_nested_ffd!,
            Duplicated(X_out3, copy(bX3)), Const(X3), Const(tree3),
            Const(embs3), Const(pembs3), Const(anc3),
            Duplicated(dP3, bP3), Duplicated(ws3, ws3_rev)
        )
        rhs3 = sum(dot(bP3[i], dP3_dir[i]) for i in eachindex(dP3))
        @test abs(dot(bX3, X_fwd3) - rhs3) < 1.0e-13
    end

    @testset "Curved-cage boundary bowing tolerance vs strict affine exterior" begin
        # Build a right-handed curved cylindrical sector (degree 2 along theta).
        ni, nj, nk = 2, 2, 3
        degs = (1, 1, 2)
        knots = (
            clamped_uniform_knots(ni, degs[1]),
            clamped_uniform_knots(nj, degs[2]),
            clamped_uniform_knots(nk, degs[3])
        )
        cp = Array{Float64, 4}(undef, 3, ni, nj, nk)
        z_vals = (0.0, 0.05)
        r_vals = (0.09, 0.12)
        t_vals = (-0.25, 0.0, 0.25)
        for k in 1:nk, j in 1:nj, i in 1:ni
            zv = z_vals[i]
            rv = r_vals[j]
            tv = t_vals[k]
            cp[1, i, j, k] = zv
            cp[2, i, j, k] = rv * cos(tv)
            cp[3, i, j, k] = rv * sin(tv)
        end
        blk_cyl = BSplineFFD{3, Float64}(
            "cyl_bow", degs, knots, cp, ((0, 0), (0, 0), (0, 0)))
        raw_diag = MeshAmoeba._ffd_cp_bbox_diag(blk_cyl)
        @test raw_diag < 0.1

        # Exact surface point on the theta=0 (k=0) face? No, push slightly outside the bowed k=1 face.
        p_face = eval_bspline_volume(cp, 0.5, 0.5, 0.0, degs, knots)
        p_in = eval_bspline_volume(cp, 0.5, 0.5, 0.1, degs, knots)
        n_out = (p_face - p_in) / norm(p_face - p_in)
        p_bow = p_face + (0.003 * raw_diag) * n_out
        p_far = p_face + (0.03 * raw_diag) * n_out
        pts = hcat(p_face, p_bow, p_far)

        st_def, _, res_def, _, is_aff = classify_ffd_points(blk_cyl, pts)
        @test !is_aff
        @test st_def == [:inside, :inside, :outside_invalid]
        @test res_def[2] > 1.0e-6 * raw_diag
        @test res_def[2] <= 0.01 * raw_diag

        st_strict, _, _, _, _ = classify_ffd_points(
            blk_cyl, pts; curved_boundary_tol = 0.0
        )
        @test st_strict == [:inside, :outside_invalid, :outside_invalid]

        # Affine box with identical 0.3% unclamped exterior protrusion must stay strictly invalid.
        blk_aff = create_box_ffd(
            "aff_strict", SVector(0.0, 0.0, 0.0), SVector(0.05, 0.05, 0.05), (2, 2, 2)
        )
        aff_diag = MeshAmoeba._ffd_cp_bbox_diag(blk_aff)
        p_aff_out = reshape([0.025, 0.025, 0.05 + 0.003 * aff_diag], 3, 1)
        st_aff, _, _, ovf_aff, is_aff2 = classify_ffd_points(blk_aff, p_aff_out)
        @test is_aff2
        @test st_aff == [:outside_invalid]
        @test ovf_aff == [(3, 2)]
    end

    @testset "3D->3D :param_space exact physical identity & cross-derivative AD" begin
        # Non-Greville uniform cubic parent: F_base(u) is strongly nonlinear in u!
        p_ng = create_box_ffd(
            "p_non_greville", SVector(0.0, 0.0, 0.0), SVector(4.0, 3.0, 2.0), (5, 5, 5);
            degrees = (3, 3, 3)
        )
        c_ng = create_box_ffd(
            "c_phys", SVector(0.8, 0.6, 0.4), SVector(3.2, 2.4, 1.6), (4, 4, 4);
            degrees = (3, 3, 3), clamped_faces = ((1, 0), (0, 0), (0, 0))
        )
        tree_ng = build_nested_ffd_tree([p_ng, c_ng], [0, 1], [:root, :param_space])
        ws_ng = FFDWorkspace(tree_ng)
        pts = [1.2 2.0 2.8;
               0.9 1.5 2.1;
               0.7 1.0 1.3]
        emb_c = embed_points(c_ng, pts; point_indices = [1, 2, 3])
        emb_p = embed_points(p_ng, pts; point_indices = [1, 2, 3])
        embs_ng = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, emb_c]
        pembs_ng = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, emb_p]

        # 1) With dP_parent == 0, physical displacement MUST equal W_c * dP_child_cl EXACTLY.
        dP_p0 = zeros(Float64, 3, n_cp_total(p_ng))
        dP_c1 = Float64[0.05 * sin(0.4 * j + d) for d in 1:3, j in 1:n_cp_total(c_ng)]
        dP_c1_cl = copy(dP_c1)
        apply_face_clamping_flat!(dP_c1_cl, n_cp_per_axis(c_ng), c_ng.clamped_faces)
        dX_expected = zeros(3, 3)
        eval_ffd_displacement!(dX_expected, dP_c1_cl, emb_c)
        X_out = similar(pts)
        deform_nested_ffd!(X_out, pts, tree_ng, embs_ng, pembs_ng, [dP_p0, dP_c1], ws_ng)
        @test maximum(abs, X_out .- (pts .+ dX_expected)) < 1.0e-12

        # 2) Critical cross-derivative AD test at (dP_parent != 0, dP_child == 0)!
        dP_p1 = Float64[0.12 * cos(0.3 * j + 1.1 * d)
                        for d in 1:3, j in 1:n_cp_total(p_ng)]
        dP_c0 = zeros(Float64, 3, n_cp_total(c_ng))
        dP_val = [dP_p1, dP_c0]
        dP_dir = [
            zeros(Float64, size(dP_p1)),
            Float64[sin(0.6 * j + 0.7 * d) for d in 1:3, j in 1:n_cp_total(c_ng)]
        ]
        X_fwd = zeros(size(pts))
        ws_fwd = FFDWorkspace(tree_ng)
        Enzyme.autodiff(
            Forward, deform_nested_ffd!,
            Duplicated(X_out, X_fwd), Const(pts), Const(tree_ng),
            Const(embs_ng), Const(pembs_ng),
            Duplicated(dP_val, dP_dir), Duplicated(ws_ng, ws_fwd)
        )
        h = 1.0e-6
        Xp = similar(pts)
        Xm = similar(pts)
        deform_nested_ffd!(
            Xp, pts, tree_ng, embs_ng, pembs_ng,
            [dP_p1, h .* dP_dir[2]], ws_ng
        )
        deform_nested_ffd!(
            Xm, pts, tree_ng, embs_ng, pembs_ng,
            [dP_p1, -h .* dP_dir[2]], ws_ng
        )
        @test norm(X_fwd .- (Xp .- Xm) ./ (2h)) < 1.0e-9

        # Reverse mode parity against Forward mode on the exact same cross-derivative!
        bX = [0.4 -0.7 0.2; 0.5 0.1 -0.6; -0.3 0.8 0.3]
        bP = [zeros(size(m)) for m in dP_val]
        ws_rev = FFDWorkspace(tree_ng)
        Enzyme.autodiff(
            Reverse, deform_nested_ffd!,
            Duplicated(X_out, copy(bX)), Const(pts), Const(tree_ng),
            Const(embs_ng), Const(pembs_ng),
            Duplicated(dP_val, bP), Duplicated(ws_ng, ws_rev)
        )
        @test abs(dot(bX, X_fwd) - dot(bP[2], dP_dir[2])) < 1.0e-12

        # 3) Boundary-face convergence & large-scale residual scaling in _invert_parent_baseline.
        p_mm = create_box_ffd(
            "p_mm", SVector(0.0, 0.0, 0.0), SVector(4.0e3, 3.0e3, 2.0e3), (5, 5, 5);
            degrees = (3, 3, 3)
        )
        pn_mm = MeshAmoeba.build_nested_ffd_tree([p_mm], [0], [:root]).nodes[1]
        u_bnd_true = SVector{3, Float64}(0.0, 0.35, 0.6)
        x_bnd = MeshAmoeba._eval_flat_ffd(
            pn_mm.base_cp_flat, pn_mm.n_cp, pn_mm.degrees, pn_mm.knots, u_bnd_true
        )
        u_bnd_seed = SVector{3, Float64}(0.05, 0.4, 0.55)
        u_bnd_got = MeshAmoeba._invert_parent_baseline(
            pn_mm.base_cp_flat, pn_mm.n_cp, pn_mm.degrees, pn_mm.knots,
            x_bnd, u_bnd_seed, 1.0e-6, "p_mm", 1
        )
        @test norm(u_bnd_got - u_bnd_true) < 1.0e-10

        # 4) Anisotropic active-axis scaling for curved-cage bowing tolerance:
        # Thin 3.0 x 1.0 x 0.15 quadratic curved wing cage has raw_diag ~ 3.16,
        # so 1% isotropic raw_diag would be 0.0316 (>20% of thickness).
        # With L_act scaling along -k (thickness = 0.15), 1% is 0.0015:
        # -0.010 (0.32% of diag, 6.7% of thickness) MUST be rejected as :outside_invalid,
        # while -0.00075 (0.5% of thickness) is accepted as :inside (and rejected if tol=0.0).
        cp_thin = Array{Float64, 4}(undef, 3, 3, 3, 3)
        for k in 1:3, j in 1:3, i in 1:3
            x = 1.5 * (i - 1)
            y = 0.5 * (j - 1)
            z = 0.075 * (k - 1) + (j == 2 ? 0.01 : 0.0)
            cp_thin[1, i, j, k] = x
            cp_thin[2, i, j, k] = y
            cp_thin[3, i, j, k] = z
        end
        knots3 = (
            clamped_uniform_knots(3, 2),
            clamped_uniform_knots(3, 2),
            clamped_uniform_knots(3, 2)
        )
        thin_blk = BSplineFFD{3, Float64}(
            "thin_curved", (2, 2, 2), knots3, cp_thin, ((0, 0), (0, 0), (0, 0))
        )
        p_bot = MeshAmoeba._eval_ffd_val(thin_blk, SVector(0.5, 0.5, 0.0))
        pts_test = hcat(
            p_bot + SVector(0.0, 0.0, -0.010),
            p_bot + SVector(0.0, 0.0, -0.00075)
        )
        sts_aniso, _, _, ovf_aniso, is_aff_aniso = classify_ffd_points(thin_blk, pts_test)
        @test !is_aff_aniso
        @test sts_aniso[1] === :outside_invalid
        @test sts_aniso[2] === :inside
        @test (3, 1) in ovf_aniso
        sts_strict, _, _, _, _ = classify_ffd_points(
            thin_blk, pts_test; curved_boundary_tol = 0.0
        )
        @test sts_strict[1] === :outside_invalid
        @test sts_strict[2] === :outside_invalid
    end

    @testset "Nested FFD :rigid_translate, exact SE(3), 0-alloc, AD & guards" begin
        p_rt = create_box_ffd(
            "p_rt", SVector(0.0, 0.0, 0.0), SVector(4.0, 2.0, 2.0), (4, 3, 3);
            degrees = (3, 2, 2)
        )
        c_rt = create_box_ffd(
            "c_rt", SVector(1.0, 0.4, 0.5), SVector(2.2, 1.4, 1.5), (3, 2, 2);
            degrees = (2, 1, 1)
        )
        # Error guards: non-zero clamped_faces, 3-level cap, center outside parent.
        c_clamped = create_box_ffd(
            "c_clamped", SVector(1.0, 0.4, 0.5), SVector(2.2, 1.4, 1.5), (3, 2, 2);
            degrees = (2, 1, 1), clamped_faces = ((1, 0), (0, 0), (0, 0))
        )
        @test_throws ArgumentError build_nested_ffd_tree(
            [p_rt, c_clamped], [0, 1], [:root, :rigid_translate]
        )
        c_mid = create_box_ffd(
            "c_mid", SVector(0.5, 0.2, 0.2), SVector(3.0, 1.8, 1.8), (2, 2, 2);
            degrees = (1, 1, 1)
        )
        @test_throws ArgumentError build_nested_ffd_tree(
            [p_rt, c_mid, c_rt], [0, 1, 2], [:root, :physical_additive, :rigid_translate]
        )
        @test_throws ArgumentError build_nested_ffd_tree(
            [p_rt, c_rt, c_mid], [0, 1, 2], [:root, :rigid_translate, :physical_additive]
        )
        c_out = create_box_ffd(
            "c_out", SVector(5.0, 0.4, 0.5), SVector(6.0, 1.4, 1.5), (2, 2, 2);
            degrees = (1, 1, 1)
        )
        @test_throws ArgumentError build_nested_ffd_tree(
            [p_rt, c_out], [0, 1], [:root, :rigid_translate]
        )

        # Build valid 2-level :rigid_translate tree (reuses child_in_parent for 1-col center).
        tree_rt = build_nested_ffd_tree([p_rt, c_rt], [0, 1], [:root, :rigid_translate])
        @test tree_rt.nodes[2].child_in_parent !== nothing
        @test size(tree_rt.nodes[2].child_in_parent.params) == (3, 1)

        # Test points inside c_rt.
        X0 = hcat(
            [1.1, 0.5, 0.6],
            [2.0, 1.2, 1.3],
            [1.6, 0.9, 1.0],
            [1.3, 1.3, 0.7]
        )
        emb_c = embed_points(c_rt, X0)
        embs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, emb_c]
        pembs = Union{Nothing, FFDBlockEmbedding{3, Float64}}[nothing, nothing]
        ancs = [
            Tuple{Int, FFDBlockEmbedding{3, Float64}}[],
            Tuple{Int, FFDBlockEmbedding{3, Float64}}[]
        ]
        ws = FFDWorkspace(tree_rt)

        # Strong nonlinear shear/bend on parent; zero local delta on child -> pure rigid shift!
        cp_p = flat_control_points(p_rt)
        dP_p = zeros(3, size(cp_p, 2))
        for j in axes(cp_p, 2)
            x, y, z = cp_p[1, j], cp_p[2, j], cp_p[3, j]
            dP_p[1, j] = 0.08 * y + 0.03 * x^2
            dP_p[2, j] = 0.12 * sin(0.6 * x) - 0.05 * z
            dP_p[3, j] = 0.15 * (x / 4.0)^2 + 0.04 * y * z
        end
        dP_c0 = zeros(3, n_cp_total(c_rt))
        X_out6 = zeros(size(X0))
        X_out7 = zeros(size(X0))
        X_out8 = zeros(size(X0))
        deform_nested_ffd!(X_out6, X0, tree_rt, embs, [dP_p, dP_c0], ws)
        deform_nested_ffd!(X_out7, X0, tree_rt, embs, pembs, [dP_p, dP_c0], ws)
        deform_nested_ffd!(X_out8, X0, tree_rt, embs, pembs, ancs, [dP_p, dP_c0], ws)

        @test X_out6 == X_out7
        @test X_out7 == X_out8
        # Verify exact uniform translation (all pairwise distances and displacements identical).
        shifts = X_out7 .- X0
        t_ref = shifts[:, 1]
        @test maximum(abs.(shifts .- t_ref)) < 1.0e-13
        c0_emb = tree_rt.nodes[2].child_in_parent
        t_chk = zeros(3, 1)
        eval_ffd_displacement!(t_chk, dP_p, c0_emb)
        @test maximum(abs.(t_ref .- t_chk[:, 1])) < 1.0e-13
        @test norm(t_ref) > 0.05

        # Zero allocation check for 6-arg, 7-arg, and 8-arg overloads.
        dPs = [dP_p, dP_c0]
        deform_nested_ffd!(X_out6, X0, tree_rt, embs, dPs, ws)
        deform_nested_ffd!(X_out7, X0, tree_rt, embs, pembs, dPs, ws)
        deform_nested_ffd!(X_out8, X0, tree_rt, embs, pembs, ancs, dPs, ws)
        @test (@allocated deform_nested_ffd!(X_out6, X0, tree_rt, embs, dPs, ws)) == 0
        @test (@allocated deform_nested_ffd!(X_out7, X0, tree_rt, embs, pembs, dPs, ws)) ==
              0
        @test (@allocated deform_nested_ffd!(
            X_out8, X0, tree_rt, embs, pembs, ancs, dPs, ws
        )) == 0

        # Exact SE(3) when combining parent :rigid_translate with child LocalShiftDV + RigidAxisRotationDV.
        cp_c = flat_control_points(c_rt)
        c0_pt = MeshAmoeba._eval_flat_ffd(
            cp_c, n_cp_per_axis(c_rt), c_rt.degrees, c_rt.knots, SVector(0.5, 0.5, 0.5)
        )
        all_idx = collect(1:n_cp_total(c_rt))
        dv_shift = LocalShiftDV("shift", all_idx, SVector(1.0, 0.0, 0.0); scale = 0.25)
        dv_rot = RigidAxisRotationDV(
            "rot", all_idx, c0_pt, SVector(0.0, 0.0, 1.0); scale = 0.35
        )
        P_se3_c = zeros(3, n_cp_total(c_rt))
        apply_design_variables!(P_se3_c, cp_c, [dv_shift, dv_rot], [0.6, -0.4])
        dP_se3 = [copy(dP_p), P_se3_c .- cp_c]
        X_se3 = zeros(size(X0))
        deform_nested_ffd!(X_se3, X0, tree_rt, embs, pembs, dP_se3, ws)
        # Pairwise distances stay invariant to machine precision under SE(3)!
        for i in axes(X0, 2), j in (i + 1):size(X0, 2)

            @test norm(X_se3[:, i] - X_se3[:, j]) ≈ norm(X0[:, i] - X0[:, j]) atol = 1.0e-12
        end

        # Enzyme Forward & Reverse AD parity vs central finite differences.
        d_dP = [0.3 .* sin.(cp_p), 0.2 .* cos.(cp_c)]
        dX_fwd = zeros(size(X0))
        Enzyme.autodiff(
            Forward, deform_nested_ffd!,
            Duplicated(X_out7, dX_fwd), Const(X0), Const(tree_rt),
            Const(embs), Const(pembs), Duplicated(dP_se3, d_dP), Duplicated(ws, FFDWorkspace(tree_rt))
        )
        h = 1.0e-6
        Xp = zeros(size(X0))
        Xm = zeros(size(X0))
        deform_nested_ffd!(
            Xp, X0, tree_rt, embs, pembs,
            [dP_se3[1] .+ h .* d_dP[1], dP_se3[2] .+ h .* d_dP[2]], ws
        )
        deform_nested_ffd!(
            Xm, X0, tree_rt, embs, pembs,
            [dP_se3[1] .- h .* d_dP[1], dP_se3[2] .- h .* d_dP[2]], ws
        )
        fd = (Xp .- Xm) ./ (2h)
        @test norm(dX_fwd .- fd) / max(norm(fd), 1.0e-12) < 1.0e-6

        X_bar = [0.1 * (i + j) for i in 1:3, j in axes(X0, 2)]
        dP_bar = [zeros(size(dP_se3[1])), zeros(size(dP_se3[2]))]
        Enzyme.autodiff(
            Reverse, deform_nested_ffd!,
            Duplicated(copy(X_out7), copy(X_bar)), Const(X0), Const(tree_rt),
            Const(embs), Const(pembs), Duplicated(dP_se3, dP_bar),
            Duplicated(ws, FFDWorkspace(tree_rt))
        )
        lhs = dot(X_bar, dX_fwd)
        rhs = dot(dP_bar[1], d_dP[1]) + dot(dP_bar[2], d_dP[2])
        @test isapprox(lhs, rhs; rtol = 1.0e-10)
    end
end
