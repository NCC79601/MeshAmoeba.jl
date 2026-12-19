using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using JET
using MeshAmoeba

function _make_curved_meridional_ffd()
    nu, nv = 5, 4
    du, dv = 3, 2
    ku = clamped_uniform_knots(nu, du)
    kv = clamped_uniform_knots(nv, dv)
    cp = Array{Float64, 3}(undef, 2, nu, nv)
    for j in 1:nv, i in 1:nu

        u = (i - 1) / (nu - 1)
        v = (j - 1) / (nv - 1)
        # Mildly curved converging annulus (z, r)
        cp[1, i, j] = 0.05 + 0.4 * u
        cp[2, i, j] = 0.25 + 0.08 * sin(pi * u) + v * (0.20 - 0.04 * u)
    end
    return BSplineFFD{2, Float64}("merid", (du, dv), (ku, kv), cp, ((0, 0), (0, 0)))
end

@testset "Turbomachinery FFD Parameterization & Projections" begin
    cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0))
    ffd2d = _make_curved_meridional_ffd()

    @testset "Constant Physical Tip-Clearance Curve & Blade Coupling" begin
        u_samp = collect(range(0.1, 0.9; length = 5))
        gap = 0.015
        spec = TipClearanceSpec(u_samp, gap)
        tip_pts = zeros(2, length(u_samp))
        eval_tip_clearance_curve!(
            tip_pts, ffd2d.control_points, ffd2d.degrees, ffd2d.knots, spec
        )
        @test (@allocated eval_tip_clearance_curve!(
            tip_pts, ffd2d.control_points, ffd2d.degrees, ffd2d.knots, spec
        )) == 0
        JET.@test_opt eval_tip_clearance_curve!(
            tip_pts, ffd2d.control_points, ffd2d.degrees, ffd2d.knots, spec
        )

        # Exact physical distance == gap and inward orientation toward hub
        for k in eachindex(u_samp)
            sh, _, dpdv = eval_bspline_surface_jacobian(
                ffd2d.control_points, u_samp[k], 1.0,
                ffd2d.degrees[1], ffd2d.degrees[2], ffd2d.knots[1], ffd2d.knots[2], Val(2)
            )
            tip = SVector(tip_pts[1, k], tip_pts[2, k])
            @test abs(norm(tip - sh) - gap) < 1e-12
            @test dot(tip - sh, dpdv) < 0.0
        end

        # Blade shroud layer coupling preserves θ and hits tip curve exactly
        blade_cp = zeros(3, 5, 3, 2)
        for i in 1:5, j in 1:3, k in 1:2
            θ = -0.2 + 0.15 * j
            blade_cp[:, i, j, k] .= coord_inverse(cs, SVector(0.1 * i, 0.3 + 0.1 * k, θ))
        end
        θ_before = [coord_forward(cs, SVector(blade_cp[:, i, j, 2]...))[3]
                    for i in 1:5, j in 1:3]
        couple_blade_shroud_layer!(
            blade_cp, cs, ffd2d.control_points, ffd2d.degrees, ffd2d.knots, spec
        )
        for i in 1:5, j in 1:3

            q = coord_forward(cs, SVector(blade_cp[:, i, j, 2]...))
            @test abs(q[1] - tip_pts[1, i]) < 1e-13
            @test abs(q[2] - tip_pts[2, i]) < 1e-13
            @test abs(q[3] - θ_before[i, j]) < 1e-14
        end
    end

    @testset "Axisymmetric Endwall & Mixing-Plane Projections" begin
        # Dynamic hub projection
        ew_hub = EndwallProjectionConstraint("hub", cs, [1, 2, 3], ffd2d; side = :hub)
        X0 = zeros(3, 3)
        for (i, (u, dr, θ)) in enumerate((
            (0.2, 0.012, 0.3), (0.5, -0.008, -0.7), (0.8, 0.015, 1.1)))
            p = eval_bspline_surface(
                ffd2d.control_points, u, 0.0, ffd2d.degrees[1], ffd2d.degrees[2],
                ffd2d.knots[1], ffd2d.knots[2], Val(2)
            )
            X0[:, i] .= coord_inverse(cs, SVector(p[1], p[2] + dr, θ))
        end
        X = copy(X0)
        cps_buf = zeros(2, size(ffd2d.control_points, 2))
        apply_endwall_projection!(X, ew_hub, ffd2d.control_points, cps_buf)
        @test (@allocated apply_endwall_projection!(X, ew_hub, ffd2d.control_points, cps_buf)) ==
              0
        for i in 1:3
            q0 = coord_forward(cs, SVector(X0[:, i]...))
            q1 = coord_forward(cs, SVector(X[:, i]...))
            @test abs(q1[3] - q0[3]) < 1e-14
            s = project_meridional_param(
                ffd2d.control_points[:, :, 1], ffd2d.degrees[1], ffd2d.knots[1], q1[1], q1[2]
            )
            p_on = eval_bspline_curve(
                ffd2d.control_points[:, :, 1], s, ffd2d.degrees[1], ffd2d.knots[1], Val(2)
            )
            @test norm(SVector(q1[1], q1[2]) - p_on) < 1e-13
        end
        # Zero-deform identity for nodes already on hub
        X_id = copy(X)
        apply_endwall_projection!(X_id, ew_hub, ffd2d.control_points, cps_buf)
        @test norm(X_id - X) < 1e-13

        # Mixing-plane parametric curve tracking
        uv_mix = [0.78 0.80 0.83 0.85 0.88;
                  0.0 0.25 0.5 0.75 1.0]
        mp = MixingPlaneConstraint("mix", cs, [1, 2], ffd2d, uv_mix)
        Xm = zeros(3, 2)
        for (i, (s_v, dr, θ)) in enumerate(((0.3, 0.01, 0.2), (0.7, -0.01, -0.5)))
            p = eval_bspline_surface(
                ffd2d.control_points, 0.78 + 0.1 * s_v, s_v, ffd2d.degrees[1],
                ffd2d.degrees[2], ffd2d.knots[1], ffd2d.knots[2], Val(2)
            )
            Xm[:, i] .= coord_inverse(cs, SVector(p[1] + 0.005, p[2] + dr, θ))
        end
        q_buf = zeros(2, size(uv_mix, 2))
        mp_buf = zeros(2, size(uv_mix, 2))
        Xm_out = copy(Xm)
        apply_mixing_plane_projection!(Xm_out, mp, ffd2d.control_points, q_buf, mp_buf)
        @test (@allocated apply_mixing_plane_projection!(
            Xm_out, mp, ffd2d.control_points, q_buf, mp_buf
        )) == 0
        for i in 1:2
            q0 = coord_forward(cs, SVector(Xm[:, i]...))
            q1 = coord_forward(cs, SVector(Xm_out[:, i]...))
            @test abs(q1[3] - q0[3]) < 1e-14
            s = project_meridional_param(mp_buf, mp.degree, mp.knots, q1[1], q1[2])
            pc = eval_bspline_curve(mp_buf, s, mp.degree, mp.knots, Val(2))
            @test norm(SVector(q1[1], q1[2]) - pc) < 1e-13
        end
    end

    @testset "VariableNGV Mode A (Rigid) & Mode B (Rotate + Endwall Project)" begin
        hinge = RefAxis("vngv_hinge", SVector(0.25, 0.35, 0.0), SVector(0.0, 1.0, 0.0))
        dv = RigidAxisRotationDV("stagger", [1, 2, 3], hinge)
        X0 = zeros(3, 3)
        for (i, (u, θ)) in enumerate(((0.4, 0.0), (0.5, 0.05), (0.6, -0.04)))
            p = eval_bspline_surface(
                ffd2d.control_points, u, 0.0, ffd2d.degrees[1], ffd2d.degrees[2],
                ffd2d.knots[1], ffd2d.knots[2], Val(2)
            )
            X0[:, i] .= coord_inverse(cs, SVector(p[1], p[2], θ))
        end
        Xa, Xb = similar(X0), similar(X0)
        apply_variable_stagger!(Xa, X0, dv, [0.12])
        # Mode A preserves pairwise distances exactly
        @test abs(norm(Xa[:, 2] - Xa[:, 1]) - norm(X0[:, 2] - X0[:, 1])) < 1e-14
        # Mode B rotates then projects onto hub endwall
        ew = EndwallProjectionConstraint("vngv_hub", cs, [1, 2, 3], ffd2d; side = :hub)
        cps_buf = zeros(2, size(ffd2d.control_points, 2))
        apply_variable_stagger!(Xb, X0, dv, [0.12]; endwall = ew,
            ffd_cp = ffd2d.control_points, cps_buf = cps_buf)
        @test norm(Xb - Xa) > 1e-4
        for i in 1:3
            q = coord_forward(cs, SVector(Xb[:, i]...))
            s = project_meridional_param(cps_buf, ew.degree, ew.knots, q[1], q[2])
            pc = eval_bspline_curve(cps_buf, s, ew.degree, ew.knots, Val(2))
            @test norm(SVector(q[1], q[2]) - pc) < 1e-13
        end
    end

    @testset "Enzyme AD w.r.t. Meridional FFD Control Points (Fwd/Rev/FD)" begin
        cp0 = copy(ffd2d.control_points)
        dcp = reshape([0.05 * sin(1.1 * i) for i in eachindex(cp0)], size(cp0))
        u_samp = collect(range(0.15, 0.85; length = 4))
        spec = TipClearanceSpec(u_samp, 0.012)
        wt = reshape([cos(0.9 * i) for i in 1:8], 2, 4)

        function tip_obj(out, cp, degs, knots, sp, w)
            eval_tip_clearance_curve!(out, cp, degs, knots, sp)
            return dot(out, w)
        end

        out_buf, dout = zeros(2, 4), zeros(2, 4)
        fwd_t = Enzyme.autodiff(
            Forward, tip_obj, Duplicated(out_buf, dout), Duplicated(cp0, dcp),
            Const(ffd2d.degrees), Const(ffd2d.knots), Const(spec), Const(wt)
        )[1]
        gcp_t = zeros(size(cp0))
        Enzyme.autodiff(
            Reverse, tip_obj, Active, Duplicated(zeros(2, 4), zeros(2, 4)),
            Duplicated(cp0, gcp_t), Const(ffd2d.degrees), Const(ffd2d.knots),
            Const(spec), Const(wt)
        )
        h = 1e-5
        fd_t = (
            tip_obj(zeros(2, 4), cp0 .+ h .* dcp, ffd2d.degrees, ffd2d.knots, spec, wt) -
            tip_obj(zeros(2, 4), cp0 .- h .* dcp, ffd2d.degrees, ffd2d.knots, spec, wt)
        ) / (2h)
        @test abs(fwd_t - dot(gcp_t, dcp)) < 1e-13
        @test abs(fwd_t - fd_t) < 1e-10

        # Endwall projection AD w.r.t. BOTH X and meridional FFD control points
        ew = EndwallProjectionConstraint("hub", cs, [1, 2], ffd2d; side = :hub)
        X0 = Matrix(hcat(coord_inverse(cs, SVector(0.20, 0.30, 0.2)),
            coord_inverse(cs, SVector(0.32, 0.29, -0.3))))
        dX0 = 0.05 .* [0.2 -0.3; 0.4 0.1; -0.1 0.5]
        wx = reshape([sin(0.8 * i) for i in 1:6], 3, 2)

        function ew_obj(X_buf, X_in, con, cp, cps_b, w)
            copyto!(X_buf, X_in)
            apply_endwall_projection!(X_buf, con, cp, cps_b)
            return dot(X_buf, w)
        end

        ncp_u = size(cp0, 2)
        fwd_ew = Enzyme.autodiff(
            Forward, ew_obj,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(X0, dX0),
            Const(ew), Duplicated(cp0, dcp), Duplicated(zeros(2, ncp_u), zeros(2, ncp_u)),
            Const(wx)
        )[1]
        gX_ew, gcp_ew = zeros(size(X0)), zeros(size(cp0))
        Enzyme.autodiff(
            Reverse, ew_obj, Active,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(X0, gX_ew),
            Const(ew), Duplicated(cp0, gcp_ew), Duplicated(zeros(2, ncp_u), zeros(2, ncp_u)),
            Const(wx)
        )
        fd_ew = (
            ew_obj(zeros(3, 2), X0 .+ h .* dX0, ew, cp0 .+ h .* dcp, zeros(2, ncp_u), wx) -
            ew_obj(zeros(3, 2), X0 .- h .* dX0, ew, cp0 .- h .* dcp, zeros(2, ncp_u), wx)
        ) / (2h)
        @test abs(fwd_ew - (dot(gX_ew, dX0) + dot(gcp_ew, dcp))) < 1e-13
        @test abs(fwd_ew - fd_ew) < 1e-10

        # Mixing-plane projection AD w.r.t. BOTH X and meridional FFD control points
        uv_mix = [0.75 0.80 0.84 0.88; 0.0 0.35 0.70 1.0]
        mp = MixingPlaneConstraint("mix", cs, [1, 2], ffd2d, uv_mix)
        Xm0 = Matrix(hcat(coord_inverse(cs, SVector(0.37, 0.32, 0.1)),
            coord_inverse(cs, SVector(0.39, 0.41, -0.2))))

        function mp_obj(X_buf, X_in, con, cp, qb, cb, w)
            copyto!(X_buf, X_in)
            apply_mixing_plane_projection!(X_buf, con, cp, qb, cb)
            return dot(X_buf, w)
        end

        nm = size(uv_mix, 2)
        fwd_mp = Enzyme.autodiff(
            Forward, mp_obj,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(Xm0, dX0),
            Const(mp), Duplicated(cp0, dcp),
            Duplicated(zeros(2, nm), zeros(2, nm)), Duplicated(zeros(2, nm), zeros(2, nm)),
            Const(wx)
        )[1]
        gX_mp, gcp_mp = zeros(size(Xm0)), zeros(size(cp0))
        Enzyme.autodiff(
            Reverse, mp_obj, Active,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(Xm0, gX_mp),
            Const(mp), Duplicated(cp0, gcp_mp),
            Duplicated(zeros(2, nm), zeros(2, nm)), Duplicated(zeros(2, nm), zeros(2, nm)),
            Const(wx)
        )
        fd_mp = (
            mp_obj(zeros(3, 2), Xm0 .+ h .* dX0, mp, cp0 .+ h .* dcp,
            zeros(2, nm), zeros(2, nm), wx) -
            mp_obj(zeros(3, 2), Xm0 .- h .* dX0, mp, cp0 .- h .* dcp,
            zeros(2, nm), zeros(2, nm), wx)
        ) / (2h)
        @test abs(fwd_mp - (dot(gX_mp, dX0) + dot(gcp_mp, dcp))) < 1e-13
        @test abs(fwd_mp - fd_mp) < 1e-10
    end

    @testset "Axis Node (r = 0) Safety & Non-Body-Fitted Meridional FFD" begin
        # Axis node r = 0 must remain finite with exact finite Enzyme Fwd & Rev gradients
        ew_axis = EndwallProjectionConstraint("axis_hub", cs, [1], ffd2d; side = :hub)
        X_axis = reshape([0.25, 0.0, 0.0], 3, 1)
        dX_axis = reshape([0.2, 0.0, 0.0], 3, 1)
        w_axis = reshape([1.0, -0.5, 0.3], 3, 1)
        cp0 = copy(ffd2d.control_points)
        ncp_u = size(cp0, 2)
        function axis_obj(X_buf, X_in, con, cp, cps_b, w)
            copyto!(X_buf, X_in)
            apply_endwall_projection!(X_buf, con, cp, cps_b)
            return dot(X_buf, w)
        end
        fwd_ax = Enzyme.autodiff(
            Forward, axis_obj,
            Duplicated(zeros(3, 1), zeros(3, 1)), Duplicated(X_axis, dX_axis),
            Const(ew_axis), Const(cp0), Const(zeros(2, ncp_u)), Const(w_axis)
        )[1]
        gX_ax = zeros(3, 1)
        Enzyme.autodiff(
            Reverse, axis_obj, Active,
            Duplicated(zeros(3, 1), zeros(3, 1)), Duplicated(X_axis, gX_ax),
            Const(ew_axis), Const(cp0), Const(zeros(2, ncp_u)), Const(w_axis)
        )
        @test isfinite(fwd_ax)
        @test all(isfinite, gX_ax)
        @test abs(fwd_ax - dot(gX_ax, dX_axis)) < 1e-13

        # Non-body-fitted interior hub (v in [0.1, 0.25]) and shroud (v in [0.75, 0.9])
        u_nb = collect(range(0.15, 0.85; length = 5))
        v_hub = 0.10 .+ 0.15 .* u_nb
        v_shr = 0.90 .- 0.15 .* u_nb
        gap_nb = 0.012
        spec_nb = TipClearanceSpec(u_nb, gap_nb; v_samples = v_shr)
        tip_nb = zeros(2, length(u_nb))
        eval_tip_clearance_curve!(
            tip_nb, ffd2d.control_points, ffd2d.degrees, ffd2d.knots, spec_nb
        )
        for k in eachindex(u_nb)
            p_s, dpu, dpv = eval_bspline_surface_jacobian(
                ffd2d.control_points, u_nb[k], v_shr[k],
                ffd2d.degrees[1], ffd2d.degrees[2], ffd2d.knots[1], ffd2d.knots[2], Val(2)
            )
            tip_pt = SVector(tip_nb[1, k], tip_nb[2, k])
            tang = dpu + spec_nb.dv_du[k] * dpv
            @test abs(norm(tip_pt - p_s) - gap_nb) < 1e-12
            @test abs(dot(tip_pt - p_s, tang)) < 1e-12
            @test dot(tip_pt - p_s, dpv) < 0.0
        end

        uv_hub = Matrix(vcat(transpose(u_nb), transpose(v_hub)))
        ew_emb = EndwallProjectionConstraint("emb_hub", cs, [1, 2], ffd2d, uv_hub)
        q_buf = zeros(2, length(u_nb))
        cps_buf = zeros(2, length(u_nb))
        p_h1 = eval_bspline_surface(
            cp0, u_nb[2], v_hub[2], ffd2d.degrees[1], ffd2d.degrees[2],
            ffd2d.knots[1], ffd2d.knots[2], Val(2)
        )
        p_h2 = eval_bspline_surface(
            cp0, u_nb[4], v_hub[4], ffd2d.degrees[1], ffd2d.degrees[2],
            ffd2d.knots[1], ffd2d.knots[2], Val(2)
        )
        Xe0 = Matrix(hcat(
            coord_inverse(cs, SVector(p_h1[1], p_h1[2] + 0.008, 0.25)),
            coord_inverse(cs, SVector(p_h2[1], p_h2[2] - 0.006, -0.35))
        ))
        Xe = copy(Xe0)
        apply_endwall_projection!(Xe, ew_emb, cp0, q_buf, cps_buf)
        for i in 1:2
            q = coord_forward(cs, SVector(Xe[:, i]...))
            s = project_meridional_param(cps_buf, ew_emb.degree, ew_emb.knots, q[1], q[2])
            pc = eval_bspline_curve(cps_buf, s, ew_emb.degree, ew_emb.knots, Val(2))
            @test norm(SVector(q[1], q[2]) - pc) < 1e-13
        end
        dcp = reshape([0.04 * sin(1.1 * i) for i in eachindex(cp0)], size(cp0))
        dXe = 0.03 .* [0.2 -0.3; 0.4 0.1; -0.1 0.5]
        we = reshape([sin(0.9 * i) for i in 1:6], 3, 2)
        function emb_obj(Xb, Xi, con, cp, qb, cb, w)
            copyto!(Xb, Xi)
            apply_endwall_projection!(Xb, con, cp, qb, cb)
            return dot(Xb, w)
        end
        fwd_em = Enzyme.autodiff(
            Forward, emb_obj,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(Xe0, dXe),
            Const(ew_emb), Duplicated(cp0, dcp),
            Duplicated(zeros(2, length(u_nb)), zeros(2, length(u_nb))),
            Duplicated(zeros(2, length(u_nb)), zeros(2, length(u_nb))),
            Const(we)
        )[1]
        gXe, gcp_em = zeros(size(Xe0)), zeros(size(cp0))
        Enzyme.autodiff(
            Reverse, emb_obj, Active,
            Duplicated(zeros(3, 2), zeros(3, 2)), Duplicated(Xe0, gXe),
            Const(ew_emb), Duplicated(cp0, gcp_em),
            Duplicated(zeros(2, length(u_nb)), zeros(2, length(u_nb))),
            Duplicated(zeros(2, length(u_nb)), zeros(2, length(u_nb))),
            Const(we)
        )
        @test abs(fwd_em - (dot(gXe, dXe) + dot(gcp_em, dcp))) < 1e-13
    end

    @testset "Showcase Turbomachinery Smoke Tests (Guarded)" begin
        base = joinpath(@__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase")
        for (rel, zname) in (
            ("AxialCompressor/R1_mesh.cgns", nothing),
            ("CentrifugalCompressor/IMP_mesh.cgns", nothing),
            ("STARCompressor/STARCompressor_mesh.cgns", "R1.FlowpathR1"),
            ("VariableNGV/VariableNGV_mesh.cgns", nothing)
        )
            path = joinpath(base, rel)
            if isfile(path)
                zone = zname === nothing ? read_zone(CGNSReader(), path) :
                       read_zone(CGNSReader(), path; zone_name = zname)
                @test n_nodes(zone) > 0
            end
        end
    end
end
