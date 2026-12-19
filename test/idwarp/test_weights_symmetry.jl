using Test
using LinearAlgebra
using StaticArrays
using Enzyme
using MeshAmoeba

@testset "IDWarp Types, Weights & Symmetry Groups" begin
    @testset "IDWarpOptions & Topology/ActiveState Separation" begin
        opts = IDWarpOptions()
        @test opts.a_exp == 3.0
        @test opts.b_exp == 5.0
        @test opts.alpha == 0.25
        @test opts.pushup_mode == :area_weighted
        @test opts.rotation_extractor == :procrustes

        @test_throws ArgumentError IDWarpOptions(a_exp = 0.0)
        @test_throws ArgumentError IDWarpOptions(a_exp = 4.0, b_exp = 3.0)
        @test_throws ArgumentError IDWarpOptions(alpha = 0.0)
        @test_throws ArgumentError IDWarpOptions(alpha = 1.5)
        @test_throws ArgumentError IDWarpOptions(pushup_mode = :bad)
        @test_throws ArgumentError IDWarpOptions(rotation_extractor = :bad)

        x_surf = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
        pts = [SVector(x_surf[1, i], x_surf[2, i], x_surf[3, i]) for i in 1:3]
        tree = build_point_tree(pts; leaf_size = 2)
        n_nodes = length(tree.left)
        topo = IDWarpTopology{3, Float64, NoSymmetry{3}}(
            x_surf, ones(3), tree,
            ones(n_nodes), ones(Int, n_nodes), fill(SVector(0.0, 0.0, 0.0), n_nodes),
            zeros(n_nodes), [1, 2, 3], [1, 2, 3], 1.0, 3.0, 5.0, 0.25,
            :area_weighted, 0, NoSymmetry{3}()
        )
        state = zero_active_state(topo)
        @test all(iszero, state.M_surf)
        @test all(iszero, state.b_surf)
        @test all(iszero, state.M_tree)
        @test all(iszero, state.b_tree)
    end

    @testset "L_def, Dual-Exponent Weight & C2 Compact Window" begin
        x_s = [0.0 2.0 0.0 2.0; 0.0 0.0 2.0 2.0; 0.0 0.0 0.0 0.0]
        @test compute_l_def(x_s) ≈ sqrt(2.0)
        @test compute_l_def(x_s; factor = 2.0) ≈ 2.0 * sqrt(2.0)
        @test_throws ArgumentError compute_l_def(zeros(3, 3))

        w = idw_distance_weight(0.25, 2.0, 0.25, 3.0, 5.0)
        @test w ≈ (2.0 / 0.5)^3 + (0.5 / 0.5)^5
        @test (@allocated idw_distance_weight(0.25, 2.0, 0.25, 3.0, 5.0)) == 0

        # Enzyme Forward vs Reverse vs Central FD for idw_distance_weight.
        h = 1.0e-6
        dw_fwd = Enzyme.autodiff(
            Forward, idw_distance_weight,
            Duplicated(0.36, 1.0), Const(1.5), Const(0.25), Const(3.0), Const(5.0)
        )[1]
        dw_rev = Enzyme.autodiff(
            Reverse, idw_distance_weight,
            Active(0.36), Const(1.5), Const(0.25), Const(3.0), Const(5.0)
        )[1][1]
        dw_fd = (idw_distance_weight(0.36 + h, 1.5, 0.25, 3.0, 5.0) -
                 idw_distance_weight(0.36 - h, 1.5, 0.25, 3.0, 5.0)) / (2h)
        @test abs(dw_fwd - dw_rev) < 1.0e-13
        @test abs(dw_fwd - dw_fd) / abs(dw_fwd) < 1.0e-10

        # C2 compact window endpoint values and 1st/2nd derivatives.
        @test c2_compact_window(-0.2) == 1.0
        @test c2_compact_window(0.0) == 1.0
        @test c2_compact_window(0.5) ≈ 0.5
        @test c2_compact_window(1.0) == 0.0
        @test c2_compact_window(1.5) == 0.0
        for u in (1.0e-6, 1.0 - 1.0e-6)
            d1 = Enzyme.autodiff(Forward, c2_compact_window, Duplicated(u, 1.0))[1]
            @test abs(d1) < 1.0e-10
        end
        u_lo, u_hi = 1.0e-4, 1.0 - 1.0e-4
        d2_lo = (c2_compact_window(u_lo + h) - 2c2_compact_window(u_lo) +
                 c2_compact_window(u_lo - h)) / h^2
        d2_hi = (c2_compact_window(u_hi + h) - 2c2_compact_window(u_hi) +
                 c2_compact_window(u_hi - h)) / h^2
        @test abs(d2_lo) < 1.0e-2
        @test abs(d2_hi) < 1.0e-2
    end

    @testset "Partial-Face Areas, Normals & 2D Arc-Length Weights" begin
        # Unit square split into 2 triangles and a separate unit quad.
        x_s = [0.0 1.0 1.0 0.0 2.0 3.0 3.0 2.0;
               0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
               0.0 0.0 0.0 0.0 0.0 0.0 0.0 0.0]
        tris = [1 1; 2 3; 3 4]
        quads = reshape([5, 6, 7, 8], 4, 1)
        areas = zeros(8)
        normals = fill(SVector(0.0, 0.0, 0.0), 8)
        compute_surface_areas_and_normals!(areas, normals, x_s, tris, quads)
        @test sum(areas[1:4]) ≈ 1.0
        @test sum(areas[5:8]) ≈ 1.0
        @test all(a -> a ≈ 0.25, areas[5:8])
        @test all(n -> n ≈ SVector(0.0, 0.0, 1.0), normals)

        pts2 = [0.0 1.0 3.0; 0.0 0.0 0.0]
        segs = [1 2; 2 3]
        w2 = compute_curve_arclength_weights(pts2, segs)
        @test w2 ≈ [0.5, 1.5, 1.0]
    end

    @testset "Symmetry Groups Closure, Zero Normal Drift & AD" begin
        # Rotational periodicity C_15.
        rot_sym = RotationalPeriodicity(
            SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 2.0), 15
        )
        @test n_group_elements(rot_sym) == 15
        for g in 1:15
            R = rot_sym.rotations[g]
            @test norm(transpose(R) * R - I) < 1.0e-14
            @test det(R) ≈ 1.0
        end
        x0 = SVector(0.3, -0.2, 0.7)
        xs0 = SVector(0.25, 0.1, 0.65)
        @test group_transform_query(rot_sym, 1, x0) ≈ x0
        @test group_rotate_numerator(rot_sym, 4,
            group_transform_query(rot_sym, 4, x0)) ≈ x0
        @test (@allocated group_transform_query(rot_sym, 4, x0)) == 0
        @test (@allocated group_rotate_numerator(rot_sym, 4, x0)) == 0

        # Non-orthogonal planes must be rejected.
        @test_throws ArgumentError PlanarReflectionSymmetry(
            [SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0)],
            [SVector(0.0, 1.0, 0.0), SVector(0.1, 1.0, 0.0)]
        )

        # Z_2, Z_2^2, Z_2^3 closure and exact zero normal drift on symmetry plane.
        p1 = PlanarReflectionSymmetry(SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        p2 = PlanarReflectionSymmetry(
            [SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0)],
            [SVector(0.0, 1.0, 0.0), SVector(0.0, 0.0, 1.0)]
        )
        p3 = PlanarReflectionSymmetry(
            [SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0), SVector(0.0, 0.0, -0.5)],
            [SVector(1.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0), SVector(0.0, 0.0, 1.0)]
        )
        @test n_group_elements(p1) == 2
        @test n_group_elements(p2) == 4
        @test n_group_elements(p3) == 8
        for sym in (p1, p2, p3)
            for g in 1:n_group_elements(sym)
                H = sym.matrices[g]
                @test norm(transpose(H) * H - I) < 1.0e-14
                # Involution closure: G_g(G_g(x)) = x.
                xg = group_transform_query(sym, g, x0)
                @test norm(group_transform_query(sym, g, xg) - x0) < 1.0e-14
            end
        end
        # Normal component of averaged numerator vanishes identically on y = 0.
        num = SVector(0.15, 0.4, -0.25)
        avg_num = sum(group_rotate_numerator(p1, g, num) for g in 1:2)
        @test avg_num[2] == 0.0

        # Translational periodicity compact C2 window.
        trans = TranslationalPeriodicity(SVector(0.2, 0.0, 0.0); window_periods = 3)
        @test n_group_elements(trans) == 9
        @test group_window_weight(trans, 5, x0, x0) == 1.0
        @test 0.0 < group_window_weight(trans, 3, x0, xs0) < 1.0
        @test group_window_weight(trans, 1, x0, x0 + SVector(2.0, 0.0, 0.0)) == 0.0
        # Exact shift invariance: image k at x0 equals image k+1 at x0 + pitch.
        @test group_window_weight(trans, 5, x0, xs0) ≈
              group_window_weight(trans, 6, x0 + SVector(0.2, 0.0, 0.0), xs0)

        # Composite symmetry group.
        comp = CompositeSymmetryGroup(p1, trans)
        @test n_group_elements(comp) == 18
        @test group_window_weight(comp, 1, x0, xs0) ≈
              group_window_weight(trans, 1, x0, xs0)

        # Enzyme Forward vs Reverse vs FD on a symmetry-accumulated numerator kernel.
        function sym_kernel(num_in::SVector{3, Float64}, sym)
            acc = zero(SVector{3, Float64})
            for g in 1:n_group_elements(sym)
                acc += group_rotate_numerator(sym, g, num_in)
            end
            return dot(acc, SVector(0.3, -0.7, 0.5))
        end
        h_sym = 1.0e-5
        d_dir = SVector(0.4, -0.2, 0.9)
        for sym in (rot_sym, p3)
            fwd = Enzyme.autodiff(
                Forward, sym_kernel, Duplicated(num, d_dir), Const(sym)
            )[1]
            rev_grad = Enzyme.autodiff(
                Reverse, sym_kernel, Active(num), Const(sym)
            )[1][1]
            fd = (sym_kernel(num + h_sym * d_dir, sym) -
                  sym_kernel(num - h_sym * d_dir, sym)) / (2 * h_sym)
            @test abs(fwd - dot(rev_grad, d_dir)) < 1.0e-13
            @test abs(fwd - fd) < 1.0e-10
        end
    end
end
