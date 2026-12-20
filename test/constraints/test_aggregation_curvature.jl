using Test
using LinearAlgebra
using StaticArrays
using Enzyme
using MeshAmoeba

@testset "Constraint Types, KS Aggregation & Menger Curvature" begin
    @testset "KS Aggregation Overflow Safety & Tied-Maximum AD" begin
        # Extreme magnitude shift stability.
        v_big = [1.0e6, 1.0e6 - 1.0, 1.0e6 - 2.0]
        @test isfinite(ks_max(v_big, 50.0))
        @test ks_max(v_big, 50.0) ≈ 1.0e6 atol = 1.0e-10
        @test isfinite(ks_min(-v_big, 50.0))
        @test ks_min(-v_big, 50.0) ≈ -1.0e6 atol = 1.0e-10

        # Tied maxima: softmax distributes gradient 0.5 / 0.5 cleanly.
        v_tie = [2.0, 2.0, 1.0]
        d_dir = [0.7, -0.3, 0.5]
        h = 1.0e-5
        for (fn, v_in) in ((ks_max, v_tie), (ks_min, [1.0, 1.0, 2.0]))
            fwd = Enzyme.autodiff(
                Forward, (x, r) -> fn(x, 1, length(x), r),
                Duplicated(v_in, d_dir), Const(40.0)
            )[1]
            grad = zeros(3)
            Enzyme.autodiff(
                Reverse, (x, r) -> fn(x, 1, length(x), r),
                Active, Duplicated(v_in, grad), Const(40.0)
            )
            fd = (fn(v_in + h * d_dir, 40.0) - fn(v_in - h * d_dir, 40.0)) / (2h)
            @test abs(fwd - dot(grad, d_dir)) < 1.0e-13
            @test abs(fwd - fd) < 1.0e-10
            @test grad[1] ≈ grad[2] atol = 1.0e-14

            # Length-1 vector: exact identity and unit gradient.
            v1 = [3.25]
            g1 = zeros(1)
            @test fn(v1, 40.0) == 3.25
            Enzyme.autodiff(
                Reverse, (x, r) -> fn(x, 1, 1, r), Active, Duplicated(v1, g1), Const(40.0)
            )
            @test g1[1] ≈ 1.0 atol = 1.0e-14

            # Invalid bounds / rho throw ArgumentError (primal and under Enzyme).
            @test_throws ArgumentError fn(v_in, 0, 2, 40.0)
            @test_throws ArgumentError fn(v_in, 2, 1, 40.0)
            @test_throws ArgumentError fn(v_in, 1, 4, 40.0)
            @test_throws ArgumentError fn(v_in, 1, 3, -1.0)
            @test_throws ArgumentError Enzyme.autodiff(
                Forward, (x, r) -> fn(x, 1, 4, r), Duplicated(v_in, d_dir), Const(40.0)
            )

            # Const(vals) under Forward returns zero derivative; ReverseWithPrimal matches.
            fwd_c = Enzyme.autodiff(
                ForwardWithPrimal, (x, r) -> fn(x, 1, length(x), r),
                Const(v_in), Const(40.0)
            )
            @test fwd_c[1] == 0.0
            @test fwd_c[2] ≈ fn(v_in, 40.0) atol = 1.0e-14
            grad_rp = zeros(3)
            rp = Enzyme.autodiff(
                ReverseWithPrimal, (x, r) -> fn(x, 1, length(x), r),
                Active, Duplicated(v_in, grad_rp), Const(40.0)
            )
            @test rp[2] ≈ fn(v_in, 40.0) atol = 1.0e-14
            @test grad_rp ≈ grad atol = 1.0e-14

            # Overwritten input buffer between ks call and reverse must preserve exact gradient.
            function reused_ks(x_in, rho)
                buf = copy(x_in)
                out = fn(buf, 1, length(buf), rho)
                buf .= -999.0
                return out
            end
            grad_ov = zeros(3)
            Enzyme.autodiff(
                Reverse, reused_ks, Active, Duplicated(v_in, grad_ov), Const(40.0)
            )
            @test grad_ov ≈ grad atol = 1.0e-14
        end
    end

    @testset "Rational Squared Menger Curvature Exactness & AD" begin
        # Exact circle of radius R = 2.5 -> kappa^2 = 1 / R^2 = 0.16.
        R = 2.5
        q1 = SVector(R * cos(0.2), R * sin(0.2), 0.3)
        q2 = SVector(R * cos(0.7), R * sin(0.7), 0.3)
        q3 = SVector(R * cos(1.3), R * sin(1.3), 0.3)
        @test abs(menger_curvature_sq(q1, q2, q3) - 1.0 / R^2) < 1.0e-13
        @test (@allocated menger_curvature_sq(q1, q2, q3)) == 0

        # Straight line: exactly zero curvature and zero gradient.
        l1 = SVector(0.0, 0.0, 0.0)
        l2 = SVector(1.0, 2.0, 3.0)
        l3 = SVector(2.0, 4.0, 6.0)
        @test menger_curvature_sq(l1, l2, l3) == 0.0
        g_line = Enzyme.autodiff(Reverse, menger_curvature_sq, Active(l1), Active(l2),
            Active(l3))[1]
        @test all(iszero, g_line[1])
        @test all(iszero, g_line[2])
        @test all(iszero, g_line[3])

        # Enzyme Forward vs Reverse vs FD on curved triplet.
        d1 = SVector(0.3, -0.4, 0.2)
        d2 = SVector(-0.1, 0.5, -0.3)
        d3 = SVector(0.4, 0.2, 0.6)
        fwd = Enzyme.autodiff(
            Forward, menger_curvature_sq,
            Duplicated(q1, d1), Duplicated(q2, d2), Duplicated(q3, d3)
        )[1]
        rev = Enzyme.autodiff(
            Reverse, menger_curvature_sq, Active(q1), Active(q2), Active(q3)
        )[1]
        h = 1.0e-5
        fd = (menger_curvature_sq(q1 + h * d1, q2 + h * d2, q3 + h * d3) -
              menger_curvature_sq(q1 - h * d1, q2 - h * d2, q3 - h * d3)) / (2h)
        @test abs(fwd - (dot(rev[1], d1) + dot(rev[2], d2) + dot(rev[3], d3))) < 1.0e-13
        @test abs(fwd - fd) < 1.0e-10
    end

    @testset "ConstraintSet JVP & VJP Adjoint Consistency" begin
        xs0 = Matrix{Float64}(undef, 3, 6)
        for i in 1:6
            th = 0.25 * (i - 1)
            xs0[:, i] .= (2.0 * cos(th), 2.0 * sin(th), 0.1 * sin(2 * th))
        end
        c_raw = build_menger_curvature_constraint(
            "curv_raw", xs0, collect(1:6); aggregation = :raw, relative = true
        )
        c_ks = build_menger_curvature_constraint(
            "curv_ks", xs0, collect(1:6); aggregation = :ks, ks_rho = 30.0, relative = true
        )
        cset = ConstraintSet(c_raw, c_ks)
        @test n_total_outputs(cset) == 5

        g_out = zeros(5)
        eval_constraints!(g_out, cset, xs0)
        @test all(x -> abs(x - 1.0) < 1.0e-13, g_out)
        # Zero-alloc check for BOTH :raw and :ks constraints.
        cset_raw = ConstraintSet(c_raw)
        g_raw = zeros(4)
        eval_constraints!(g_raw, cset_raw, xs0)
        @test (@allocated eval_constraints!(g_raw, cset_raw, xs0)) == 0
        cset_ks = ConstraintSet(c_ks)
        g_ks = zeros(1)
        eval_constraints!(g_ks, cset_ks, xs0)
        @test (@allocated eval_constraints!(g_ks, cset_ks, xs0)) == 0
        @test (@allocated eval_constraints!(g_out, cset, xs0)) == 0

        dX = [0.1 * sin(0.7 * i + d) for d in 1:3, i in 1:6]
        g_bar = [0.4, -0.3, 0.2, 0.5, -0.6]
        dg = zeros(5)
        X_bar = zeros(size(xs0))
        constraints_jvp!(dg, cset, xs0, dX)
        constraints_vjp!(X_bar, cset, xs0, g_bar)
        @test abs(dot(dg, g_bar) - dot(X_bar, dX)) < 1.0e-13
    end
end
