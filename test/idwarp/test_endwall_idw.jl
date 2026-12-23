using Test
using LinearAlgebra: dot, norm
using StaticArrays: SMatrix, SVector
using Enzyme
using JET
using MeshAmoeba

function _make_centrifugal_endwall(; r_in = 0.10, r_out = 0.40)
    # 90-degree centrifugal bend with radius ratio r_out / r_in = 4
    phi = range(0.0, Float64(pi / 2); length = 9)
    pts = vcat(
        transpose(0.02 .+ (r_out - r_in) .* sin.(phi)),
        transpose(r_in .+ (r_out - r_in) .* (1.0 .- cos.(phi)))
    )
    return MeridionalCurve(pts)
end

function _make_endwall_patch(pitch::Float64 = 0.4)
    # Structured grid in (u, theta): 5 blade nodes along midline, 4 fixed hub/outlet nodes, rest free
    us = [0.1, 0.25, 0.4, 0.55, 0.7, 0.85]
    ts = [-0.15, -0.05, 0.0, 0.05, 0.15]
    u0, th0 = Float64[], Float64[]
    for j in eachindex(ts), i in eachindex(us)

        push!(u0, us[i])
        push!(th0, ts[j])
    end
    # Blade junction along row j=3 (ts=0.0), indices i=2..5
    blade_idx = [12 + i for i in 2:5]
    # Fixed corners at inlet (i=1) and outlet (i=6)
    fixed_idx = [1, 6, 25, 30]
    freeze_u_idx = [7, 13, 19] # inlet edge u frozen, theta free
    freeze_th_idx = [12, 18, 24] # outlet edge theta frozen, u free
    return u0, th0, blade_idx, fixed_idx, freeze_u_idx, freeze_th_idx
end

@testset "Pure-Algebraic 2D Endwall IDW" begin
    curve = _make_centrifugal_endwall(; r_in = 0.10, r_out = 0.40)
    u0, th0, blade_idx, fixed_idx, fu_idx, ft_idx = _make_endwall_patch(0.4)

    @testset "Conformal Metric, Axis Fallback & Zero-Deform Identity" begin
        st_conf = EndwallIDWState(
            curve, u0, th0, blade_idx, fixed_idx;
            freeze_u_indices = fu_idx, freeze_theta_indices = ft_idx,
            pitch_theta = 0.4, metric = :auto
        )
        @test st_conf.metric === :conformal
        ws = EndwallIDWWorkspace(st_conf)
        u_out, th_out = similar(u0), similar(th0)
        z_du, z_dt = zeros(length(blade_idx)), zeros(length(blade_idx))
        eval_endwall_idw!(u_out, th_out, z_du, z_dt, st_conf, ws)
        # Bit-exact zero-deform identity
        @test u_out == u0
        @test th_out == th0
        @test (@allocated eval_endwall_idw!(u_out, th_out, z_du, z_dt, st_conf, ws)) == 0
        JET.@test_opt eval_endwall_idw!(u_out, th_out, z_du, z_dt, st_conf, ws)

        # Conformal ratio check: dσ / ds_m ≈ 1 / r
        u_lo, u_hi = 0.1, 0.9
        p_lo, dp_lo, _ = eval_meridional_curve_ders(curve, u_lo)
        p_hi, dp_hi, _ = eval_meridional_curve_ders(curve, u_hi)
        h = 1e-6
        ds_lo = (MeshAmoeba._eval_pchip(st_conf.sigma_of_u, u_lo + h) -
                 MeshAmoeba._eval_pchip(st_conf.sigma_of_u, u_lo - h)) / (2h)
        ds_hi = (MeshAmoeba._eval_pchip(st_conf.sigma_of_u, u_hi + h) -
                 MeshAmoeba._eval_pchip(st_conf.sigma_of_u, u_hi - h)) / (2h)
        @test abs(ds_lo - norm(dp_lo) / p_lo[2]) / (norm(dp_lo) / p_lo[2]) < 1e-3
        @test abs(ds_hi - norm(dp_hi) / p_hi[2]) / (norm(dp_hi) / p_hi[2]) < 1e-3

        # Automatic fallback to :arc_length when min(r) <= axis_tol
        axis_curve = MeridionalCurve([0.0 0.2 0.5 0.8; 0.0 0.05 0.15 0.22])
        st_ax = EndwallIDWState(axis_curve, u0, th0, blade_idx, fixed_idx; metric = :auto)
        @test st_ax.metric === :arc_length
        eval_endwall_idw!(u_out, th_out, z_du, z_dt, st_ax, EndwallIDWWorkspace(st_ax))
        @test u_out == u0 && th_out == th0
    end

    @testset "Component-Wise Freezing, Periodicity & Local SO(2) Rotation" begin
        st_rot = EndwallIDWState(
            curve, u0, th0, blade_idx, fixed_idx;
            freeze_u_indices = fu_idx, freeze_theta_indices = ft_idx,
            pitch_theta = 0.4, local_rotation_2d = true, metric = :conformal
        )
        st_norot = EndwallIDWState(
            curve, u0, th0, blade_idx, fixed_idx;
            freeze_u_indices = fu_idx, freeze_theta_indices = ft_idx,
            pitch_theta = 0.4, local_rotation_2d = false, metric = :conformal
        )
        # Rotate blade junction rigidly in (u, theta) by 15° about its midpoint
        ang = deg2rad(15.0)
        ca, sa = cos(ang), sin(ang)
        uc = sum(u0[blade_idx]) / length(blade_idx)
        tc = sum(th0[blade_idx]) / length(blade_idx)
        du_b = [(ca * (u0[i] - uc) - sa * (th0[i] - tc)) + uc - u0[i] for i in blade_idx]
        dt_b = [(sa * (u0[i] - uc) + ca * (th0[i] - tc)) + tc - th0[i] for i in blade_idx]

        ur, tr = similar(u0), similar(th0)
        un, tn = similar(u0), similar(th0)
        eval_endwall_idw!(ur, tr, du_b, dt_b, st_rot, EndwallIDWWorkspace(st_rot))
        eval_endwall_idw!(un, tn, du_b, dt_b, st_norot, EndwallIDWWorkspace(st_norot))

        # Exact blade & fixed source enforcement
        for (k, idx) in enumerate(blade_idx)
            @test abs(ur[idx] - (u0[idx] + du_b[k])) < 1e-14
            @test abs(tr[idx] - (th0[idx] + dt_b[k])) < 1e-14
        end
        for idx in fixed_idx
            @test ur[idx] == u0[idx] && tr[idx] == th0[idx]
        end
        # Component-wise freezing: fu_idx freezes u while allowing θ to move; vice versa for ft_idx
        for idx in fu_idx
            @test ur[idx] == u0[idx]
            @test abs(tr[idx] - th0[idx]) > 1e-6
        end
        for idx in ft_idx
            @test tr[idx] == th0[idx]
            @test abs(ur[idx] - u0[idx]) > 1e-6
        end
        # Local SO(2) produces distinct, rotation-aware interior field
        @test norm(ur - un) + norm(tr - tn) > 1e-4

        # Periodic conformality: identical queries shifted by pitch produce identical displacement
        pitch = 0.5
        u_p = [0.25, 0.45, 0.65, 0.35, 0.35]
        t_p = [0.0, 0.0, 0.0, -0.25, 0.25]
        st_p = EndwallIDWState(curve, u_p, t_p, [1, 2, 3]; pitch_theta = pitch)
        up_o, tp_o = similar(u_p), similar(t_p)
        eval_endwall_idw!(
            up_o, tp_o, [0.01, 0.02, -0.01], [0.02, -0.01, 0.015], st_p,
            EndwallIDWWorkspace(st_p)
        )
        @test abs((up_o[4] - u_p[4]) - (up_o[5] - u_p[5])) < 1e-12
        @test abs((tp_o[4] - t_p[4]) - (tp_o[5] - t_p[5])) < 1e-12
    end

    @testset "Enzyme Forward vs Reverse (< 1e-13) & vs Central FD (< 1e-10)" begin
        function ew_obj(u_o, t_o, du, dt, st, ws, wu, wt)
            eval_endwall_idw!(u_o, t_o, du, dt, st, ws)
            return dot(u_o, wu) + dot(t_o, wt)
        end
        du = [0.01, -0.015, 0.02, -0.008]
        dt = [0.012, 0.005, -0.01, 0.009]
        ddu = [0.2, -0.3, 0.4, -0.1]
        ddt = [-0.15, 0.25, -0.35, 0.2]
        wu = [sin(0.7 * i) for i in eachindex(u0)]
        wt = [cos(0.9 * i) for i in eachindex(th0)]

        for metric in (:conformal, :arc_length), lrot in (true, false)

            st = EndwallIDWState(
                curve, u0, th0, blade_idx, fixed_idx;
                freeze_u_indices = fu_idx, freeze_theta_indices = ft_idx,
                pitch_theta = 0.4, local_rotation_2d = lrot, metric = metric
            )
            ws_f = EndwallIDWWorkspace(st)
            dws_f = EndwallIDWWorkspace(st)
            fill!(dws_f.src_q0, 0.0)
            fill!(dws_f.src_q, 0.0)
            fill!(dws_f.M_blade, zero(SMatrix{2, 2, Float64, 4}))
            fill!(dws_f.b_blade, zero(SVector{2, Float64}))
            fwd = Enzyme.autodiff(
                Forward, ew_obj,
                Duplicated(similar(u0), zeros(length(u0))),
                Duplicated(similar(th0), zeros(length(th0))),
                Duplicated(du, ddu), Duplicated(dt, ddt),
                Const(st), Duplicated(ws_f, dws_f), Const(wu), Const(wt)
            )[1]

            ws_r = EndwallIDWWorkspace(st)
            dws_r = EndwallIDWWorkspace(st)
            fill!(dws_r.src_q0, 0.0)
            fill!(dws_r.src_q, 0.0)
            fill!(dws_r.M_blade, zero(SMatrix{2, 2, Float64, 4}))
            fill!(dws_r.b_blade, zero(SVector{2, Float64}))
            gdu, gdt = zeros(length(du)), zeros(length(dt))
            Enzyme.autodiff(
                Reverse, ew_obj, Active,
                Duplicated(similar(u0), zeros(length(u0))),
                Duplicated(similar(th0), zeros(length(th0))),
                Duplicated(du, gdu), Duplicated(dt, gdt),
                Const(st), Duplicated(ws_r, dws_r), Const(wu), Const(wt)
            )
            rev = dot(gdu, ddu) + dot(gdt, ddt)

            h = 1e-5
            fd = (
                ew_obj(similar(u0), similar(th0), du .+ h .* ddu, dt .+ h .* ddt, st,
                EndwallIDWWorkspace(st), wu, wt) -
                ew_obj(similar(u0), similar(th0), du .- h .* ddu, dt .- h .* ddt, st,
                EndwallIDWWorkspace(st), wu, wt)
            ) / (2h)

            @test abs(fwd - rev) < 1e-13
            @test abs(fwd - fd) < 1e-9

            # Defensive dimension check against undersized output/driver buffers
            @test_throws DimensionMismatch eval_endwall_idw!(
                zeros(length(u0) - 1), similar(th0), du, dt, st, EndwallIDWWorkspace(st)
            )
            @test_throws DimensionMismatch eval_endwall_idw!(
                similar(u0), similar(th0), zeros(max(0, length(du) - 1)), dt, st,
                EndwallIDWWorkspace(st)
            )
        end
    end
end
