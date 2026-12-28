using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using JET
using MeshAmoeba

@testset "MeridionalCurve Projection & Enzyme IFT Derivatives" begin
    # Helper curves: straight line, smooth curved shroud, 90-degree centrifugal bend
    pts_line = [0.0 0.2 0.6 1.0;
                0.2 0.25 0.35 0.45]
    c_line = MeridionalCurve(pts_line)

    pts_arc = [0.0 0.25 0.5 0.75 1.0 1.25;
               0.3 0.34 0.42 0.46 0.40 0.33]
    c_arc = MeridionalCurve(pts_arc)

    theta = range(0.0, pi / 2; length = 10)
    # Includes slight overshoot past 90° so z is strictly multi-valued!
    phi = range(0.0, 0.62 * pi; length = 11)
    pts_bend = vcat(
        transpose(0.05 .+ 0.2 .* sin.(phi)),
        transpose(0.12 .+ 0.2 .* (1.0 .- cos.(phi)))
    )
    c_bend = MeridionalCurve(pts_bend)

    @testset "Evaluation & Constructor Validation" begin
        @test eval_meridional_curve(c_line, 0.0) ≈ SVector(0.0, 0.2) atol = 1e-14
        @test eval_meridional_curve(c_line, 1.0) ≈ SVector(1.0, 0.45) atol = 1e-14
        c, dc, _ = eval_meridional_curve_ders(c_bend, 0.5)
        @test c isa SVector{2, Float64}
        @test norm(dc) > 0.0
        JET.@test_opt eval_meridional_curve(c_bend, 0.5)
        JET.@test_opt eval_meridional_curve_ders(c_bend, 0.5)
        JET.@test_opt project_meridional_curve(c_bend, SVector(0.18, 0.22))
        @test_throws ArgumentError MeridionalCurve(zeros(3, 5))
    end

    @testset "Projection Optimality Residual < 1e-12" begin
        # Straight line interior & clamped endpoints
        for q in (SVector(0.4, 0.5), SVector(0.75, 0.1), SVector(-0.5, 0.1), SVector(1.5, 0.6))
            s, pt = project_meridional_curve(c_line, q)
            _, dc, _ = eval_meridional_curve_ders(c_line, s)
            f = dot(pt - q, dc)
            if 0.0 < s < 1.0
                @test abs(f) < 1e-12
            elseif s == 0.0
                @test f >= -1e-12
            else
                @test f <= 1e-12
            end
        end

        # Curved shroud interior projections
        for q in (SVector(0.3, 0.5), SVector(0.65, 0.25), SVector(1.05, 0.55))
            s, pt = project_meridional_curve(c_arc, q)
            @test 0.0 < s < 1.0
            _, dc, _ = eval_meridional_curve_ders(c_arc, s)
            @test abs(dot(pt - q, dc)) < 1e-12
        end

        # 90-degree+ centrifugal bend (multi-valued z!)
        for q in (SVector(0.27, 0.28), SVector(0.18, 0.16), SVector(0.21, 0.36))
            s, pt = project_meridional_curve(c_bend, q)
            @test 0.0 < s < 1.0
            _, dc, _ = eval_meridional_curve_ders(c_bend, s)
            @test abs(dot(pt - q, dc)) < 1e-12
            # Verify global optimality against dense sampling
            d2 = dot(pt - q, pt - q)
            for ss in range(0.0, 1.0; length = 201)
                ps = eval_meridional_curve(c_bend, ss)
                @test d2 <= dot(ps - q, ps - q) + 1e-12
            end
        end

        # Clamped endpoints on bend curve
        s0, _ = project_meridional_curve(c_bend, SVector(-0.2, 0.05))
        @test s0 == 0.0
        s1, _ = project_meridional_curve(c_bend, SVector(0.10, 0.55))
        @test s1 == 1.0
    end

    @testset "Enzyme Forward vs Reverse (< 1e-13) & vs Central FD (< 1e-10)" begin
        function proj_obj(cps, deg, knots, qz, qr, wz, wr)
            curve = MeridionalCurve{Float64}(cps, deg, knots)
            s, pt = project_meridional_curve(curve, SVector(qz, qr))
            return s + wz * pt[1] + wr * pt[2]
        end

        function check_ad(curve, q, label)
            wz, wr = 0.7, -0.4
            h = 1e-4
            dq = SVector(0.3, -0.5)
            dcps = zeros(size(curve.cps))
            for idx in eachindex(dcps)
                dcps[idx] = sin(1.3 * idx) * 0.2
            end

            # 1. Derivative w.r.t. query point q (interior or clamped)
            val_fwd_q = Enzyme.autodiff(
                Forward, proj_obj,
                Const(curve.cps), Const(curve.degree), Const(curve.knots),
                Duplicated(q[1], dq[1]), Duplicated(q[2], dq[2]),
                Const(wz), Const(wr)
            )[1]

            _, _, _, gqz, gqr, _, _ = Enzyme.autodiff(
                Reverse, proj_obj, Active,
                Const(curve.cps), Const(curve.degree), Const(curve.knots),
                Active(q[1]), Active(q[2]),
                Const(wz), Const(wr)
            )[1]
            val_rev_q = gqz * dq[1] + gqr * dq[2]

            fd_q = (
                -proj_obj(curve.cps, curve.degree, curve.knots,
                q[1] + 2h * dq[1], q[2] + 2h * dq[2], wz, wr) +
                8 * proj_obj(curve.cps, curve.degree, curve.knots,
                q[1] + h * dq[1], q[2] + h * dq[2], wz, wr) -
                8 * proj_obj(curve.cps, curve.degree, curve.knots,
                q[1] - h * dq[1], q[2] - h * dq[2], wz, wr) +
                proj_obj(curve.cps, curve.degree, curve.knots,
                q[1] - 2h * dq[1], q[2] - 2h * dq[2], wz, wr)
            ) / (12h)

            @test abs(val_fwd_q - val_rev_q) < 1e-13
            @test abs(val_fwd_q - fd_q) < 1e-10

            # 2. Derivative w.r.t. control points cps
            val_fwd_p = Enzyme.autodiff(
                Forward, proj_obj,
                Duplicated(curve.cps, dcps), Const(curve.degree), Const(curve.knots),
                Const(q[1]), Const(q[2]),
                Const(wz), Const(wr)
            )[1]

            gcps = zeros(size(curve.cps))
            Enzyme.autodiff(
                Reverse, proj_obj, Active,
                Duplicated(curve.cps, gcps), Const(curve.degree), Const(curve.knots),
                Const(q[1]), Const(q[2]),
                Const(wz), Const(wr)
            )
            val_rev_p = dot(gcps, dcps)

            fd_p = (
                -proj_obj(curve.cps .+ (2h) .* dcps, curve.degree, curve.knots,
                q[1], q[2], wz, wr) +
                8 * proj_obj(curve.cps .+ h .* dcps, curve.degree, curve.knots,
                q[1], q[2], wz, wr) -
                8 * proj_obj(curve.cps .- h .* dcps, curve.degree, curve.knots,
                q[1], q[2], wz, wr) +
                proj_obj(curve.cps .- (2h) .* dcps, curve.degree, curve.knots,
                q[1], q[2], wz, wr)
            ) / (12h)

            @test abs(val_fwd_p - val_rev_p) < 1e-13
            @test abs(val_fwd_p - fd_p) < 1e-10

            # 3. Joint derivative w.r.t. BOTH q and cps simultaneously
            val_fwd_both = Enzyme.autodiff(
                Forward, proj_obj,
                Duplicated(curve.cps, dcps), Const(curve.degree), Const(curve.knots),
                Duplicated(q[1], dq[1]), Duplicated(q[2], dq[2]),
                Const(wz), Const(wr)
            )[1]
            gcps_both = zeros(size(curve.cps))
            _, _, _, gqz_b, gqr_b, _, _ = Enzyme.autodiff(
                Reverse, proj_obj, Active,
                Duplicated(curve.cps, gcps_both), Const(curve.degree), Const(curve.knots),
                Active(q[1]), Active(q[2]),
                Const(wz), Const(wr)
            )[1]
            val_rev_both = dot(gcps_both, dcps) + gqz_b * dq[1] + gqr_b * dq[2]
            @test abs(val_fwd_both - val_rev_both) < 1e-13
            @test abs(val_fwd_both - (fd_q + fd_p)) < 1e-9

            if label == :clamped_lo || label == :clamped_hi
                # Active-set: parameter sensitivity w.r.t. q must vanish identically!
                s_fwd_q = Enzyme.autodiff(
                    Forward, project_meridional_param,
                    Const(curve.cps), Const(curve.degree), Const(curve.knots),
                    Duplicated(q[1], dq[1]), Duplicated(q[2], dq[2])
                )[1]
                s_fwd_p = Enzyme.autodiff(
                    Forward, project_meridional_param,
                    Duplicated(curve.cps, dcps), Const(curve.degree), Const(curve.knots),
                    Const(q[1]), Const(q[2])
                )[1]
                @test s_fwd_q == 0.0
                @test s_fwd_p == 0.0
            end
        end

        check_ad(c_line, SVector(0.45, 0.42), :line_interior)
        check_ad(c_arc, SVector(0.62, 0.56), :arc_interior)
        check_ad(c_bend, SVector(0.28, 0.25), :bend_interior)
        check_ad(c_bend, SVector(-0.2, 0.05), :clamped_lo)
        check_ad(c_bend, SVector(0.10, 0.55), :clamped_hi)

        # Also test ForwardWithPrimal returns (deriv, primal) tuple properly
        d_primal = Enzyme.autodiff(
            ForwardWithPrimal, project_meridional_param,
            Const(c_bend.cps), Const(c_bend.degree), Const(c_bend.knots),
            Duplicated(0.28, 1.0), Duplicated(0.25, 0.0)
        )
        @test length(d_primal) == 2
        @test 0.0 < d_primal[2] < 1.0

        # Also test ReverseWithPrimal works cleanly (generalized ::Type{RT})
        r_primal = Enzyme.autodiff(
            ReverseWithPrimal, project_meridional_param, Active,
            Const(c_bend.cps), Const(c_bend.degree), Const(c_bend.knots),
            Active(0.28), Active(0.25)
        )
        @test 0.0 < r_primal[2] < 1.0
        @test abs(d_primal[1] - r_primal[1][4]) < 1e-13

        # Reused cps_buf across two distinct curves in one Reverse-mode call (tape aliasing regression)
        pts_hub = [0.0 0.25 0.5 0.75 1.0;
                   0.15 0.17 0.21 0.24 0.22]
        pts_shr = [0.0 0.25 0.5 0.75 1.0;
                   0.40 0.44 0.48 0.46 0.42]
        c_hub = MeridionalCurve(pts_hub)
        c_shr = MeridionalCurve(pts_shr)
        qh = SVector(0.42, 0.26)
        qs = SVector(0.58, 0.39)
        function dual_reuse_obj(buf, cp1, cp2, deg, knots, q1z, q1r, q2z, q2r)
            copyto!(buf, cp1)
            s1 = project_meridional_param(buf, deg, knots, q1z, q1r)
            copyto!(buf, cp2)
            s2 = project_meridional_param(buf, deg, knots, q2z, q2r)
            return 0.8 * s1 - 1.3 * s2
        end
        dcp1 = reshape([0.1 * sin(0.7 * i) for i in eachindex(c_hub.cps)], size(c_hub.cps))
        dcp2 = reshape([0.1 * cos(0.9 * i) for i in eachindex(c_shr.cps)], size(c_shr.cps))
        buf_f = similar(c_hub.cps)
        fwd_reuse = Enzyme.autodiff(
            Forward, dual_reuse_obj,
            Duplicated(buf_f, zeros(size(buf_f))),
            Duplicated(c_hub.cps, dcp1), Duplicated(c_shr.cps, dcp2),
            Const(c_hub.degree), Const(c_hub.knots),
            Duplicated(qh[1], 0.2), Duplicated(qh[2], -0.3),
            Duplicated(qs[1], -0.1), Duplicated(qs[2], 0.4)
        )[1]
        gcp1, gcp2 = zeros(size(c_hub.cps)), zeros(size(c_shr.cps))
        buf_r = similar(c_hub.cps)
        grads_r = Enzyme.autodiff(
            Reverse, dual_reuse_obj, Active,
            Duplicated(buf_r, zeros(size(buf_r))),
            Duplicated(c_hub.cps, gcp1), Duplicated(c_shr.cps, gcp2),
            Const(c_hub.degree), Const(c_hub.knots),
            Active(qh[1]), Active(qh[2]), Active(qs[1]), Active(qs[2])
        )[1]
        rev_reuse = dot(gcp1, dcp1) + dot(gcp2, dcp2) +
                    grads_r[6] * 0.2 + grads_r[7] * (-0.3) +
                    grads_r[8] * (-0.1) + grads_r[9] * 0.4
        h_r = 1e-5
        fd_reuse = (
            dual_reuse_obj(similar(c_hub.cps), c_hub.cps .+ h_r .* dcp1,
            c_shr.cps .+ h_r .* dcp2, c_hub.degree, c_hub.knots,
            qh[1] + h_r * 0.2, qh[2] - h_r * 0.3, qs[1] - h_r * 0.1, qs[2] + h_r * 0.4) -
            dual_reuse_obj(similar(c_hub.cps), c_hub.cps .- h_r .* dcp1,
            c_shr.cps .- h_r .* dcp2, c_hub.degree, c_hub.knots,
            qh[1] - h_r * 0.2, qh[2] + h_r * 0.3, qs[1] + h_r * 0.1, qs[2] - h_r * 0.4)
        ) / (2 * h_r)
        @test abs(fwd_reuse - rev_reuse) < 1e-13
        @test abs(fwd_reuse - fd_reuse) < 1e-9

        # Millimeter-scale physical curve (L = 1e-3 m) optimality & AD invariance
        sc = 1e-3
        c_tiny = MeridionalCurve(sc .* pts_arc)
        qt = sc .* SVector(0.62, 0.56)
        st, ptt = project_meridional_curve(c_tiny, qt)
        _, dct, _ = eval_meridional_curve_ders(c_tiny, st)
        @test 0.0 < st < 1.0
        @test abs(dot(ptt - qt, dct)) <= 1e-12 * norm(dct) * max(norm(ptt - qt), norm(dct))
        dqt = sc .* SVector(0.3, -0.5)
        dcpt = sc .*
               reshape([0.2 * sin(1.3 * i) for i in eachindex(c_tiny.cps)], size(c_tiny.cps))
        fwd_tiny = Enzyme.autodiff(
            Forward, proj_obj,
            Duplicated(c_tiny.cps, dcpt), Const(c_tiny.degree), Const(c_tiny.knots),
            Duplicated(qt[1], dqt[1]), Duplicated(qt[2], dqt[2]),
            Const(0.7), Const(-0.4)
        )[1]
        gcpt = zeros(size(c_tiny.cps))
        gr_tiny = Enzyme.autodiff(
            Reverse, proj_obj, Active,
            Duplicated(c_tiny.cps, gcpt), Const(c_tiny.degree), Const(c_tiny.knots),
            Active(qt[1]), Active(qt[2]),
            Const(0.7), Const(-0.4)
        )[1]
        rev_tiny = dot(gcpt, dcpt) + gr_tiny[4] * dqt[1] + gr_tiny[5] * dqt[2]
        @test abs(fwd_tiny - rev_tiny) < 1e-13
    end

    @testset "solve_meridional_param_at_z Accuracy & IFT Enzyme AD" begin
        pts_sloped = [0.0 0.25 0.5 0.75 1.0;
                      0.12 0.16 0.23 0.30 0.34]
        c_sl = MeridionalCurve(pts_sloped)
        z_tgt = 0.43
        s_sol = solve_meridional_param_at_z(c_sl.cps, c_sl.degree, c_sl.knots, z_tgt, 0.20)
        p_sol = eval_meridional_curve(c_sl, s_sol)
        @test abs(p_sol[1] - z_tgt) < 1e-11
        @test 0.0 < s_sol < 1.0

        # Enzyme forward & reverse AD w.r.t. BOTH control points and z_target
        function z_solve_obj(cps, deg, knots, zt, rh)
            s = solve_meridional_param_at_z(cps, deg, knots, zt, rh)
            return 1.3 * s + 0.4 * s * s
        end
        dcps = reshape([0.05 * sin(1.1 * i) for i in eachindex(c_sl.cps)], size(c_sl.cps))
        dzt = 0.15
        fwd = Enzyme.autodiff(
            Forward, z_solve_obj,
            Duplicated(c_sl.cps, dcps), Const(c_sl.degree), Const(c_sl.knots),
            Duplicated(z_tgt, dzt), Const(0.20)
        )[1]
        gcps = zeros(size(c_sl.cps))
        grads = Enzyme.autodiff(
            Reverse, z_solve_obj, Active,
            Duplicated(c_sl.cps, gcps), Const(c_sl.degree), Const(c_sl.knots),
            Active(z_tgt), Const(0.20)
        )[1]
        rev = dot(gcps, dcps) + grads[4] * dzt
        h = 1e-6
        fd = (
            z_solve_obj(
            c_sl.cps .+ h .* dcps, c_sl.degree, c_sl.knots, z_tgt + h * dzt, 0.20) -
            z_solve_obj(
            c_sl.cps .- h .* dcps, c_sl.degree, c_sl.knots, z_tgt - h * dzt, 0.20)
        ) / (2h)
        @test abs(fwd - rev) < 1e-12
        @test abs(fwd - fd) < 1e-8
    end
end
