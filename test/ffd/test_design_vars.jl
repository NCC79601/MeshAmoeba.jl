using Test
using LinearAlgebra: I, det, dot, norm
using StaticArrays: SMatrix, SVector
using Enzyme
using JET
using MeshAmoeba

@testset "FFD Design Variables & Rodrigues Rotation" begin
    P_0 = [0.0 1.0 0.0 1.0 0.5 0.2;
           0.0 0.0 1.0 1.0 0.3 0.8;
           0.0 0.1 0.2 0.3 0.5 0.9]

    @testset "rodrigues_matrix Orthogonality, det=1 & C∞ at θ=0" begin
        for axis in (SVector(0.0, 0.0, 1.0), SVector(1.0, -2.0, 3.0), SVector(-0.5, 0.7, 0.2))
            for θ in (0.0, 1e-8, 0.37, -1.15, Float64(pi))
                R = rodrigues_matrix(axis, θ)
                @test norm(transpose(R) * R - I) < 1e-14
                @test abs(det(R) - 1.0) < 1e-14
            end
        end
        # C∞ derivative at θ = 0: dR/dθ * v == â × v
        a = SVector(1.0, 2.0, -1.0)
        a_hat = a / norm(a)
        v = SVector(0.3, -0.5, 0.8)
        f_rot(θ) = dot(SVector(0.2, 0.9, -0.4), rodrigues_matrix(a, θ) * v)
        df_fwd = Enzyme.autodiff(Forward, f_rot, Duplicated(0.0, 1.0))[1]
        df_rev = Enzyme.autodiff(Reverse, f_rot, Active, Active(0.0))[1][1]
        exact = dot(SVector(0.2, 0.9, -0.4),
            SVector(a_hat[2] * v[3] - a_hat[3] * v[2],
                a_hat[3] * v[1] - a_hat[1] * v[3],
                a_hat[1] * v[2] - a_hat[2] * v[1]))
        @test abs(df_fwd - exact) < 1e-14
        @test abs(df_rev - exact) < 1e-14
        @test_throws ArgumentError rodrigues_matrix(SVector(0.0, 0.0, 0.0), 0.5)
        JET.@test_opt rodrigues_matrix(a, 0.3)
    end

    @testset "All 5 DV Operators, Non-Commutativity & Zero Allocation" begin
        hinge = RefAxis("hinge", SVector(0.2, 0.1, 0.0), SVector(0.1, 0.2, 1.0))
        dv_bare = BareCPDV("bare", [1, 2], [1, 3]; scale = 0.5, bounds = (-1.0, 1.0))
        dv_shift = LocalShiftDV("shift", [1, 2, 3, 4], SVector(1.0, 1.0, 0.0); scale = 0.2)
        dv_twist = SectionTwistDV(
            "twist", [3, 4, 5], SVector(0.5, 0.5, 0.2), SVector(0.0, 0.0, 1.0); scale = 0.5)
        dv_scale = SectionScaleDV("scale", [2, 4, 6], SVector(0.5, 0.5, 0.5);
            scale_mask = SVector(1.0, 1.0, 0.0), scale = 0.3)
        dv_hinge = RigidAxisRotationDV("hinge_rot", [1, 2, 3, 4, 5, 6], hinge; scale = 0.4)

        @test n_params(dv_bare) == 4
        @test n_params(dv_shift) == 1
        @test n_params(dv_twist) == 1
        @test n_params(dv_scale) == 1
        @test n_params(dv_hinge) == 1

        dvs = (dv_bare, dv_shift, dv_twist, dv_scale, dv_hinge)
        @test total_dv_params(dvs) == 8
        @test total_dv_params(collect(AbstractDesignVariable, dvs)) == 8

        α = [0.2, -0.1, 0.15, 0.05, 0.4, -0.3, 0.25, 0.35]
        P_out = similar(P_0)
        apply_design_variables!(P_out, P_0, dvs, α)
        @test (@allocated apply_design_variables!(P_out, P_0, dvs, α)) == 0
        JET.@test_opt apply_design_variables!(P_out, P_0, dvs, α)

        # Zero parameters recover identity to machine precision (without breaking AD at α = 0)
        apply_design_variables!(P_out, P_0, dvs, zeros(8))
        @test P_out ≈ P_0 atol = 1e-15

        # Ordered non-commutativity: shift then rotate != rotate then shift
        P_a = similar(P_0)
        P_b = similar(P_0)
        apply_design_variables!(P_a, P_0, (dv_shift, dv_hinge), [0.8, 0.9])
        apply_design_variables!(P_b, P_0, (dv_hinge, dv_shift), [0.8, 0.9])
        @test norm(P_a - P_b) > 1e-2

        # Validation checks
        @test_throws ArgumentError BareCPDV("bad", [0], [1])
        @test_throws ArgumentError BareCPDV("bad", [1], [1, 1])
        @test_throws ArgumentError LocalShiftDV("bad", [1], SVector(0.0, 0.0, 0.0))
        @test_throws ArgumentError RigidAxisRotationDV(
            "bad", [1], SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0))
        bad_axes = SMatrix{3, 3, Float64, 9}(2.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
        @test_throws ArgumentError SectionScaleDV("bad", [1], SVector(0.0, 0.0, 0.0); axes = bad_axes)
    end

    @testset "Jacobian Rank Check (Full-Rank vs Redundant)" begin
        dv1 = LocalShiftDV("s1", [1, 2, 3], SVector(1.0, 0.0, 0.0))
        dv2 = LocalShiftDV("s2", [1, 2, 3], SVector(0.0, 1.0, 0.0))
        dv3_dup = LocalShiftDV("s3_dup", [1, 2, 3], SVector(1.0, 1.0, 0.0))

        rep_full = check_dv_jacobian_rank(P_0, (dv1, dv2), [0.0, 0.0])
        @test rep_full.is_full_rank
        @test rep_full.rank == 2
        @test rep_full.n_params == 2

        rep_red = check_dv_jacobian_rank(P_0, (dv1, dv2, dv3_dup), [0.0, 0.0, 0.0])
        @test !rep_red.is_full_rank
        @test rep_red.rank == 2
        @test rep_red.n_params == 3
    end

    @testset "Enzyme Forward vs Reverse (< 1e-13) & vs Central FD (< 1e-10)" begin
        hinge = RefAxis("hinge", SVector(0.2, 0.1, 0.0), SVector(0.1, 0.2, 1.0))
        dvs = (
            BareCPDV("bare", [1, 2], [1, 3]; scale = 0.5),
            LocalShiftDV("shift", [1, 2, 3, 4], SVector(1.0, 1.0, 0.0); scale = 0.2),
            SectionTwistDV("twist", [3, 4, 5], SVector(0.5, 0.5, 0.2),
                SVector(0.0, 0.0, 1.0); scale = 0.5),
            SectionScaleDV("scale", [2, 4, 6], SVector(0.5, 0.5, 0.5);
                scale_mask = SVector(1.0, 1.0, 0.0), scale = 0.3),
            RigidAxisRotationDV("hinge_rot", [1, 2, 3, 4, 5, 6], hinge; scale = 0.4)
        )
        α = [0.2, -0.1, 0.15, 0.05, 0.4, -0.3, 0.25, 0.35]
        dα = [0.3, -0.2, 0.4, 0.1, -0.5, 0.25, -0.15, 0.35]
        W = reshape([cos(0.7 * i) for i in 1:length(P_0)], size(P_0))

        function dv_obj(P_out, P_base, dvs_t, alpha, weights)
            apply_design_variables!(P_out, P_base, dvs_t, alpha)
            return dot(P_out, weights)
        end

        P_out = similar(P_0)
        dP_out = zeros(size(P_0))
        fwd = Enzyme.autodiff(
            Forward, dv_obj,
            Duplicated(P_out, dP_out), Const(P_0), Const(dvs),
            Duplicated(α, dα), Const(W)
        )[1]

        bP_out = similar(P_0)
        gα = zeros(length(α))
        dP_rev = zeros(size(P_0))
        Enzyme.autodiff(
            Reverse, dv_obj, Active,
            Duplicated(bP_out, dP_rev), Const(P_0), Const(dvs),
            Duplicated(α, gα), Const(W)
        )
        rev = dot(gα, dα)

        h = 1e-4
        fd = (
            -dv_obj(similar(P_0), P_0, dvs, α .+ (2h) .* dα, W) +
            8 * dv_obj(similar(P_0), P_0, dvs, α .+ h .* dα, W) -
            8 * dv_obj(similar(P_0), P_0, dvs, α .- h .* dα, W) +
            dv_obj(similar(P_0), P_0, dvs, α .- (2h) .* dα, W)
        ) / (12h)

        @test abs(fwd - rev) < 1e-13
        @test abs(fwd - fd) < 1e-10
    end
end
