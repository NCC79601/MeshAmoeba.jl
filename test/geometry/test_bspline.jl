using Test
using LinearAlgebra: dot, norm
using StaticArrays: SMatrix, SVector, MVector, MMatrix
using JET
using MeshAmoeba

@testset "B-Spline Kernel (Piegl & Tiller)" begin
    @testset "Clamped Uniform Knots & Span Search" begin
        k = clamped_uniform_knots(6, 3)
        @test length(k) == 10
        @test k[1:4] == [0.0, 0.0, 0.0, 0.0]
        @test k[7:10] == [1.0, 1.0, 1.0, 1.0]
        @test issorted(k)
        @test k ≈ [0.0, 0.0, 0.0, 0.0, 1 / 3, 2 / 3, 1.0, 1.0, 1.0, 1.0]

        @test find_span(6, 3, 0.0, k) == 4
        @test find_span(6, 3, -0.2, k) == 4
        @test find_span(6, 3, 0.2, k) == 4
        @test find_span(6, 3, 1 / 3, k) == 5
        @test find_span(6, 3, 0.5, k) == 5
        @test find_span(6, 3, 2 / 3, k) == 6
        @test find_span(6, 3, 1.0, k) == 6
        @test find_span(6, 3, 1.5, k) == 6

        @test_throws ArgumentError clamped_uniform_knots(3, 3)
        @test_throws ArgumentError clamped_uniform_knots(4, -1)
        @test_throws ArgumentError clamped_uniform_knots(12, 8)
    end

    @testset "Partition of Unity, Non-Negativity & Zero Allocation" begin
        for deg in (1, 2, 3, 4, 5)
            n_cp = deg + 4
            k = clamped_uniform_knots(n_cp, deg)
            N = zeros(deg + 1)
            for u in range(0.0, 1.0; length = 25)
                span = find_span(n_cp, deg, u, k)
                basis_funs!(N, span, u, deg, k)
                @test all(x -> x >= -1e-15, N)
                @test abs(sum(N) - 1.0) < 1e-14
            end
        end

        k3 = clamped_uniform_knots(6, 3)
        N3 = MVector{4, Float64}(undef)
        sp = find_span(6, 3, 0.42, k3)
        basis_funs!(N3, sp, 0.42, 3, k3)
        @test (@allocated basis_funs!(N3, sp, 0.42, 3, k3)) == 0
        ders = MMatrix{3, 4, Float64}(undef)
        ders_basis_funs!(ders, sp, 0.42, 3, 2, k3)
        @test (@allocated ders_basis_funs!(ders, sp, 0.42, 3, 2, k3)) == 0
    end

    @testset "Curve Evaluation, Derivatives vs FD & C1 Extrapolation" begin
        cps2 = [0.0 0.3 0.7 1.2 1.8 2.1;
                0.5 0.9 0.4 1.1 0.8 1.5]
        deg = 3
        k = clamped_uniform_knots(size(cps2, 2), deg)

        # Endpoint interpolation
        @test eval_bspline_curve(cps2, 0.0, deg, k, Val(2)) ≈ SVector(0.0, 0.5) atol = 1e-14
        @test eval_bspline_curve(cps2, 1.0, deg, k, Val(2)) ≈ SVector(2.1, 1.5) atol = 1e-14
        @test eval_bspline_curve(cps2, 0.37, deg, k) ≈
              eval_bspline_curve(cps2, 0.37, deg, k, Val(2))

        # 1st and 2nd derivatives vs central finite differences
        h = 1e-6
        h2 = 1e-4
        for u in (0.05, 0.23, 0.5, 0.71, 0.94)
            c, dc, d2c = eval_bspline_curve_ders(cps2, u, deg, k, Val(2))
            cp = eval_bspline_curve(cps2, u + h, deg, k, Val(2))
            cm = eval_bspline_curve(cps2, u - h, deg, k, Val(2))
            cp2 = eval_bspline_curve(cps2, u + h2, deg, k, Val(2))
            cm2 = eval_bspline_curve(cps2, u - h2, deg, k, Val(2))
            dc_fd = (cp - cm) / (2h)
            d2c_fd = (cp2 - 2c + cm2) / h2^2
            @test norm(dc - dc_fd) < 1e-9
            @test norm(d2c - d2c_fd) < 1e-6

            # Tighter check for 2nd derivative using first-derivative central FD
            h_d = 1e-5
            _, dcp, _ = eval_bspline_curve_ders(cps2, u + h_d, deg, k, Val(2))
            _, dcm, _ = eval_bspline_curve_ders(cps2, u - h_d, deg, k, Val(2))
            @test norm(d2c - (dcp - dcm) / (2h_d)) < 1e-9
        end

        # C1 linear tangent extrapolation continuity
        eps_u = 1e-7
        c0, dc0, _ = eval_bspline_curve_ders(cps2, 0.0, deg, k, Val(2))
        c0_m, dc0_m, d2c0_m = eval_bspline_curve_ders(cps2, -eps_u, deg, k, Val(2))
        @test norm(c0_m - (c0 - eps_u * dc0)) < 1e-14
        @test norm(dc0_m - dc0) < 1e-14
        @test norm(d2c0_m) == 0.0

        c1, dc1, _ = eval_bspline_curve_ders(cps2, 1.0, deg, k, Val(2))
        c1_p, dc1_p, d2c1_p = eval_bspline_curve_ders(cps2, 1.0 + eps_u, deg, k, Val(2))
        @test norm(c1_p - (c1 + eps_u * dc1)) < 1e-14
        @test norm(dc1_p - dc1) < 1e-14
        @test norm(d2c1_p) == 0.0

        # 3D curve support and JET
        cps3 = [0.0 0.5 1.0 1.5 2.0;
                0.0 0.4 -0.2 0.6 0.3;
                0.1 0.3 0.8 0.5 1.0]
        k3 = clamped_uniform_knots(5, 3)
        @test eval_bspline_curve(cps3, 0.4, 3, k3) isa SVector{3, Float64}
        JET.@test_opt eval_bspline_curve(cps2, 0.4, deg, k, Val(2))
        JET.@test_opt eval_bspline_curve_ders(cps2, 0.4, deg, k, Val(2))
        @test (@allocated eval_bspline_curve(cps2, 0.4, deg, k, Val(2))) == 0
        @test (@allocated eval_bspline_curve_ders(cps2, 0.4, deg, k, Val(2))) == 0
        @test_throws ArgumentError eval_bspline_curve(zeros(4, 5), 0.5, 3, k3)
    end

    @testset "2D Surface & 3D Volume Jacobians vs Central FD" begin
        nu, nv, nw = 5, 4, 4
        du, dv, dw = 3, 2, 3
        ku = clamped_uniform_knots(nu, du)
        kv = clamped_uniform_knots(nv, dv)
        kw = clamped_uniform_knots(nw, dw)

        # Surface
        scps = Array{Float64, 3}(undef, 3, nu, nv)
        for j in 1:nv, i in 1:nu

            x = (i - 1) / (nu - 1)
            y = (j - 1) / (nv - 1)
            scps[1, i, j] = x + 0.1 * sin(2 * y)
            scps[2, i, j] = y + 0.15 * x * y
            scps[3, i, j] = 0.2 * cos(1.5 * x) * sin(y)
        end
        u, v = 0.37, 0.62
        h = 1e-6
        p, dpu, dpv = eval_bspline_surface_jacobian(scps, u, v, du, dv, ku, kv, Val(3))
        @test p ≈ eval_bspline_surface(scps, u, v, du, dv, ku, kv) atol = 1e-14
        dpu_fd = (
            eval_bspline_surface(scps, u + h, v, du, dv, ku, kv, Val(3)) -
            eval_bspline_surface(scps, u - h, v, du, dv, ku, kv, Val(3))
        ) / (2h)
        dpv_fd = (
            eval_bspline_surface(scps, u, v + h, du, dv, ku, kv, Val(3)) -
            eval_bspline_surface(scps, u, v - h, du, dv, ku, kv, Val(3))
        ) / (2h)
        @test norm(dpu - dpu_fd) < 1e-9
        @test norm(dpv - dpv_fd) < 1e-9
        JET.@test_opt eval_bspline_surface(scps, u, v, du, dv, ku, kv, Val(3))
        JET.@test_opt eval_bspline_surface_jacobian(scps, u, v, du, dv, ku, kv, Val(3))
        @test (@allocated eval_bspline_surface(scps, u, v, du, dv, ku, kv, Val(3))) == 0
        @test (@allocated eval_bspline_surface_jacobian(
            scps, u, v, du, dv, ku, kv, Val(3)
        )) == 0

        # Volume
        vcps = Array{Float64, 4}(undef, 3, nu, nv, nw)
        for k_i in 1:nw, j in 1:nv, i in 1:nu
            x = (i - 1) / (nu - 1)
            y = (j - 1) / (nv - 1)
            z = (k_i - 1) / (nw - 1)
            vcps[1, i, j, k_i] = x + 0.08 * y * z
            vcps[2, i, j, k_i] = y + 0.1 * sin(2 * x) * z
            vcps[3, i, j, k_i] = z + 0.07 * cos(x + y)
        end
        w = 0.53
        degs = (du, dv, dw)
        knots = (ku, kv, kw)
        pv, J = eval_bspline_volume_jacobian(vcps, u, v, w, degs, knots)
        @test pv ≈ eval_bspline_volume(vcps, u, v, w, degs, knots) atol = 1e-14
        @test J isa SMatrix{3, 3, Float64, 9}
        du_fd = (
            eval_bspline_volume(vcps, u + h, v, w, degs, knots) -
            eval_bspline_volume(vcps, u - h, v, w, degs, knots)
        ) / (2h)
        dv_fd = (
            eval_bspline_volume(vcps, u, v + h, w, degs, knots) -
            eval_bspline_volume(vcps, u, v - h, w, degs, knots)
        ) / (2h)
        dw_fd = (
            eval_bspline_volume(vcps, u, v, w + h, degs, knots) -
            eval_bspline_volume(vcps, u, v, w - h, degs, knots)
        ) / (2h)
        @test norm(J[:, 1] - du_fd) < 1e-9
        @test norm(J[:, 2] - dv_fd) < 1e-9
        @test norm(J[:, 3] - dw_fd) < 1e-9
        JET.@test_opt eval_bspline_volume(vcps, u, v, w, degs, knots)
        JET.@test_opt eval_bspline_volume_jacobian(vcps, u, v, w, degs, knots)
        @test (@allocated eval_bspline_volume(vcps, u, v, w, degs, knots)) == 0
        @test (@allocated eval_bspline_volume_jacobian(vcps, u, v, w, degs, knots)) == 0
    end

    @testset "Global Cubic B-Spline Interpolation (Algorithm A9.1)" begin
        # 2D non-monotone bend (simulating 90-degree centrifugal meridional curve)
        theta = range(0.0, pi / 2; length = 9)
        pts = vcat(transpose(0.1 .+ 0.25 .* sin.(theta)),
            transpose(0.15 .+ 0.25 .* (1.0 .- cos.(theta))))
        cps, deg, knots = fit_cubic_bspline_curve(pts; degree = 3)
        @test deg == 3
        @test size(cps) == size(pts)
        # Recompute chord-length params to verify exact interpolation
        d = [0.0; cumsum([norm(pts[:, i] - pts[:, i - 1]) for i in 2:size(pts, 2)])]
        d ./= d[end]
        for i in eachindex(d)
            p_eval = eval_bspline_curve(cps, d[i], deg, knots, Val(2))
            @test norm(p_eval - SVector(pts[1, i], pts[2, i])) < 1e-13
        end

        # Fallbacks for n_pts < 4
        pts2 = [0.0 1.0; 0.0 2.0]
        cps2, deg2, _ = fit_cubic_bspline_curve(pts2; degree = 3)
        @test deg2 == 1
        @test cps2 ≈ pts2 atol = 1e-14

        pts3 = [0.0 0.5 1.0; 0.0 0.8 0.2]
        cps3, deg3, knots3 = fit_cubic_bspline_curve(pts3; degree = 3)
        @test deg3 == 2
        @test eval_bspline_curve(cps3, 0.0, deg3, knots3, Val(2)) ≈
              SVector(pts3[1, 1], pts3[2, 1]) atol = 1e-13
        @test eval_bspline_curve(cps3, 1.0, deg3, knots3, Val(2)) ≈
              SVector(pts3[1, 3], pts3[2, 3]) atol = 1e-13

        @test_throws ArgumentError fit_cubic_bspline_curve([1.0 1.0; 2.0 2.0])
        @test_throws ArgumentError fit_cubic_bspline_curve([0.0 0.5 0.5 1.0;
                                                            0.0 0.2 0.2 0.4])
        @test_throws ArgumentError fit_cubic_bspline_curve(reshape([1.0, 2.0], 2, 1))
    end
end
