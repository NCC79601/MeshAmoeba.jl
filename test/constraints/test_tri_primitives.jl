using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using JET
using MeshAmoeba

function _brute_force_ks_clear(X_a, tris_a, X_b, tris_b, d_clear, rho)
    col(X, i) = SVector(X[1, i], X[2, i], X[3, i])
    dists = Float64[]
    for fa in axes(tris_a, 2), fb in axes(tris_b, 2)

        a1, a2, a3 = col(X_a, tris_a[1, fa]), col(X_a, tris_a[2, fa]),
        col(X_a, tris_a[3, fa])
        b1, b2, b3 = col(X_b, tris_b[1, fb]), col(X_b, tris_b[2, fb]),
        col(X_b, tris_b[3, fb])
        for d2 in tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3)
            push!(dists, d2 > floatmin(Float64) ? sqrt(d2) : 0.0)
        end
    end
    d_min = minimum(dists)
    return d_clear - d_min + log(sum(exp(rho * (d_min - d)) for d in dists)) / rho
end

@testset "Exact Tri-Tri Distance Primitives & Dual-BVH KS Clearance" begin
    @testset "point_triangle_closest (All 7 Voronoi Regions + Degenerate)" begin
        a = SVector(0.0, 0.0, 0.0)
        b = SVector(2.0, 0.0, 0.0)
        c = SVector(0.0, 2.0, 0.0)
        cases = (
            (SVector(-1.0, -1.0, 0.5), SVector(0.0, 0.0, 0.0)),   # vertex A
            (SVector(3.0, -0.5, 0.0), SVector(2.0, 0.0, 0.0)),    # vertex B
            (SVector(-0.5, 3.0, 0.0), SVector(0.0, 2.0, 0.0)),    # vertex C
            (SVector(1.0, -1.0, 0.0), SVector(1.0, 0.0, 0.0)),    # edge AB
            (SVector(-1.0, 1.0, 0.0), SVector(0.0, 1.0, 0.0)),    # edge AC
            (SVector(2.0, 2.0, 0.0), SVector(1.0, 1.0, 0.0)),     # edge BC
            (SVector(0.4, 0.5, 1.2), SVector(0.4, 0.5, 0.0)),     # interior
            (SVector(0.3, 0.3, 0.0), SVector(0.3, 0.3, 0.0))      # on triangle
        )
        for (p, q_exp) in cases
            d2, w1, w2, w3 = point_triangle_closest(p, a, b, c)
            q = w1 * a + w2 * b + w3 * c
            @test abs(w1 + w2 + w3 - 1.0) < 1e-14
            @test w1 >= -1e-14 && w2 >= -1e-14 && w3 >= -1e-14
            @test norm(q - q_exp) < 1e-13
            @test abs(d2 - dot(p - q_exp, p - q_exp)) < 1e-13
            @test d2 == point_triangle_dist_sq(p, a, b, c)
        end
        # Degenerate collinear triangle
        d2_deg, w1, w2, w3 = point_triangle_closest(
            SVector(1.0, 1.0, 0.0), SVector(0.0, 0.0, 0.0),
            SVector(1.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0)
        )
        @test isfinite(d2_deg) && abs(d2_deg - 1.0) < 1e-13
        @test abs(w1 + w2 + w3 - 1.0) < 1e-14
        @test (@allocated point_triangle_closest(SVector(0.4, 0.5, 1.2), a, b, c)) == 0
        JET.@test_opt point_triangle_closest(SVector(0.4, 0.5, 1.2), a, b, c)
    end

    @testset "segment_segment_closest (Skew, Crossing, Parallel, Degenerate)" begin
        # Skew segments
        d2, s, t = segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0),
            SVector(1.0, -1.0, 0.5), SVector(1.0, 1.0, 0.5)
        )
        @test abs(d2 - 0.25) < 1e-14 && abs(s - 0.5) < 1e-14 && abs(t - 0.5) < 1e-14
        # Crossing segments
        d2_c, _, _ = segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(2.0, 2.0, 0.0),
            SVector(0.0, 2.0, 0.0), SVector(2.0, 0.0, 0.0)
        )
        @test abs(d2_c) < 1e-14
        # Parallel overlapping
        d2_po, _, _ = segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0),
            SVector(1.0, 0.3, 0.0), SVector(3.0, 0.3, 0.0)
        )
        @test abs(d2_po - 0.09) < 1e-14
        # Parallel disjoint
        d2_pd, _, _ = segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0),
            SVector(3.0, 0.0, 0.0), SVector(4.0, 0.0, 0.0)
        )
        @test abs(d2_pd - 4.0) < 1e-14
        # Degenerate zero-length segment
        d2_dg, _, _ = segment_segment_closest(
            SVector(0.5, 0.5, 0.0), SVector(0.5, 0.5, 0.0),
            SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0)
        )
        @test abs(d2_dg - 0.25) < 1e-14
        @test (@allocated segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0),
            SVector(1.0, -1.0, 0.5), SVector(1.0, 1.0, 0.5)
        )) == 0
        JET.@test_opt segment_segment_closest(
            SVector(0.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0),
            SVector(1.0, -1.0, 0.5), SVector(1.0, 1.0, 0.5)
        )
    end

    @testset "tri_tri_15_dists_sq & aabb_dist_sq" begin
        a1, a2, a3 = SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0)
        b1, b2, b3 = SVector(0.2, 0.2, 0.5), SVector(1.2, 0.1, 0.6), SVector(0.1, 1.3, 0.7)
        ds = tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3)
        @test length(ds) == 15
        @test ds[1] == point_triangle_dist_sq(a1, b1, b2, b3)
        @test ds[4] == point_triangle_dist_sq(b1, a1, a2, a3)
        @test ds[7] == segment_segment_dist_sq(a1, a2, b1, b2)
        @test ds[15] == segment_segment_dist_sq(a3, a1, b3, b1)

        @test aabb_dist_sq(SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0),
            SVector(0.5, 0.5, 0.5), SVector(2.0, 2.0, 2.0)) == 0.0
        @test aabb_dist_sq(SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0),
            SVector(1.0, 0.0, 0.0), SVector(2.0, 1.0, 1.0)) == 0.0
        @test abs(aabb_dist_sq(SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0),
            SVector(2.0, 3.0, 4.0), SVector(3.0, 4.0, 5.0)) - (1.0 + 4.0 + 9.0)) < 1e-14
    end

    @testset "eval_clearance_ks vs Brute-Force & Enzyme AD" begin
        # CFD surface patch (4 tris) separated from obstacle box/patch (4 tris)
        X_a = [0.0 1.0 2.0 0.0 1.0 2.0;
               0.0 0.0 0.0 1.0 1.0 1.0;
               0.0 0.1 0.0 0.05 0.12 0.02]
        tris_a = [1 2 2 3; 2 5 3 6; 4 4 5 5]
        X_b = [0.1 1.1 2.1 0.1 1.1 2.1;
               0.1 0.1 0.1 1.1 1.1 1.1;
               0.45 0.42 0.55 0.48 0.52 0.60]
        tris_b = [1 2 2 3; 2 5 3 6; 4 4 5 5]
        obs_tm = SurfaceTriMesh(X_b, tris_b)
        d_clear, rho = 0.25, 25.0

        val = eval_clearance_ks(X_a, tris_a, obs_tm, d_clear, rho)
        ref = _brute_force_ks_clear(X_a, tris_a, X_b, tris_b, d_clear, rho)
        @test abs(val - ref) < 1e-13

        dX_a = 0.04 .* reshape([sin(0.8 * i) for i in eachindex(X_a)], size(X_a))
        fwd = Enzyme.autodiff(
            Forward, eval_clearance_ks,
            Duplicated(X_a, dX_a), Const(tris_a), Const(obs_tm),
            Duplicated(d_clear, 0.3), Const(rho)
        )[1]
        gX_a = zeros(size(X_a))
        gd_cl = Enzyme.autodiff(
            Reverse, eval_clearance_ks, Active,
            Duplicated(X_a, gX_a), Const(tris_a), Const(obs_tm),
            Active(d_clear), Const(rho)
        )[1][4]
        rev = dot(gX_a, dX_a) + gd_cl * 0.3
        @test abs(fwd - rev) < 1e-12
        @test abs(gd_cl - 1.0) < 1e-14

        # Brute-force Reverse AD match < 1e-13
        gX_bf = zeros(size(X_a))
        Enzyme.autodiff(
            Reverse, _brute_force_ks_clear, Active,
            Duplicated(X_a, gX_bf), Const(tris_a), Const(X_b), Const(tris_b),
            Active(d_clear), Const(rho)
        )
        @test norm(gX_a - gX_bf) < 1e-12

        # 4th-order central FD check
        h = 1e-4
        fd4 = (
            -eval_clearance_ks(
            X_a .+ (2h) .* dX_a, tris_a, obs_tm, d_clear + 2h * 0.3, rho) +
            8 *
            eval_clearance_ks(X_a .+ h .* dX_a, tris_a, obs_tm, d_clear + h * 0.3, rho) -
            8 *
            eval_clearance_ks(X_a .- h .* dX_a, tris_a, obs_tm, d_clear - h * 0.3, rho) +
            eval_clearance_ks(
            X_a .- (2h) .* dX_a, tris_a, obs_tm, d_clear - 2h * 0.3, rho)
        ) / (12h)
        @test abs(fwd - fd4) < 1e-9

        # Touching zero-distance guard: finite value and finite gradient (no NaN!)
        X_touch = copy(X_b)
        v_t = eval_clearance_ks(X_touch, tris_a, obs_tm, d_clear, rho)
        g_t = zeros(size(X_touch))
        Enzyme.autodiff(
            Reverse, eval_clearance_ks, Active,
            Duplicated(X_touch, g_t), Const(tris_a), Const(obs_tm),
            Const(d_clear), Const(rho)
        )
        @test isfinite(v_t)
        @test all(isfinite, g_t)

        # SubArray (@view) Forward + Reverse AD support (no shadow-dropping fallback)
        X_pad = zeros(3, size(X_a, 2) + 2)
        X_pad[:, 2:(end - 1)] .= X_a
        dX_pad = zeros(size(X_pad))
        dX_pad[:, 2:(end - 1)] .= dX_a
        X_view = @view X_pad[:, 2:(end - 1)]
        dX_view = @view dX_pad[:, 2:(end - 1)]
        tris_pad = zeros(Int, 3, size(tris_a, 2) + 1)
        tris_pad[:, 2:end] .= tris_a
        tris_view = @view tris_pad[:, 2:end]
        @test abs(eval_clearance_ks(X_view, tris_view, obs_tm, d_clear, rho) - val) < 1e-14
        fwd_v = Enzyme.autodiff(
            Forward, eval_clearance_ks,
            Duplicated(X_view, dX_view), Const(tris_view), Const(obs_tm),
            Duplicated(d_clear, 0.3), Const(rho)
        )[1]
        gX_pad = zeros(size(X_pad))
        gX_view = @view gX_pad[:, 2:(end - 1)]
        gd_cl_v = Enzyme.autodiff(
            Reverse, eval_clearance_ks, Active,
            Duplicated(X_view, gX_view), Const(tris_view), Const(obs_tm),
            Active(d_clear), Const(rho)
        )[1][4]
        @test abs(fwd_v - fwd) < 1e-13
        @test norm(gX_view - gX_a) < 1e-13
        @test abs(gd_cl_v - 1.0) < 1e-14

        # Empty tris_cfd: zero primal and strictly zero d_clear derivative
        empty_tris = Matrix{Int}(undef, 3, 0)
        @test eval_clearance_ks(X_a, empty_tris, obs_tm, d_clear, rho) == 0.0
        fwd_e = Enzyme.autodiff(
            Forward, eval_clearance_ks,
            Duplicated(X_a, dX_a), Const(empty_tris), Const(obs_tm),
            Duplicated(d_clear, 0.3), Const(rho)
        )[1]
        gX_e = zeros(size(X_a))
        gd_cl_e = Enzyme.autodiff(
            Reverse, eval_clearance_ks, Active,
            Duplicated(X_a, gX_e), Const(empty_tris), Const(obs_tm),
            Active(d_clear), Const(rho)
        )[1][4]
        @test fwd_e == 0.0
        @test gd_cl_e == 0.0
        @test all(iszero, gX_e)
        @test eval_clearance_ks(
            X_a, empty_tris, obs_tm, d_clear, rho; normalize_ks = true
        ) == 0.0
    end

    @testset "normalize_ks & Multi-Threaded Dual-BVH KS_clear" begin
        # Two 8x8 wavy patches -> 98 tris each -> 9604 >= 4096 candidate pairs at rho = 1.0
        function _make_grid_patch(nx, ny, z_fn)
            X = Matrix{Float64}(undef, 3, nx * ny)
            for j in 1:ny, i in 1:nx

                k = (j - 1) * nx + i
                x = (i - 1) / (nx - 1)
                y = (j - 1) / (ny - 1)
                X[1, k], X[2, k], X[3, k] = x, y, z_fn(x, y)
            end
            tris = Matrix{Int}(undef, 3, 2 * (nx - 1) * (ny - 1))
            f = 0
            for j in 1:(ny - 1), i in 1:(nx - 1)

                v1 = (j - 1) * nx + i
                v2, v3, v4 = v1 + 1, v1 + nx + 1, v1 + nx
                f += 1
                tris[1, f], tris[2, f], tris[3, f] = v1, v2, v3
                f += 1
                tris[1, f], tris[2, f], tris[3, f] = v1, v3, v4
            end
            return X, tris
        end
        X_g1, t_g1 = _make_grid_patch(8, 8, (x, y) -> 0.04 * sin(2.3 * x) * cos(1.9 * y))
        X_g2, t_g2 = _make_grid_patch(8, 8, (x, y) -> 0.28 + 0.03 * cos(2.1 * x + y))
        obs_g = SurfaceTriMesh(X_g2, t_g2)
        d_cl, rho_g = 0.20, 1.0
        @test size(t_g1, 2) * size(t_g2, 2) == 9604

        v_seq = eval_clearance_ks(X_g1, t_g1, obs_g, d_cl, rho_g; threaded = false)
        v_thr = eval_clearance_ks(X_g1, t_g1, obs_g, d_cl, rho_g; threaded = true)
        v_norm_seq = eval_clearance_ks(
            X_g1, t_g1, obs_g, d_cl, rho_g; threaded = false, normalize_ks = true
        )
        v_norm = eval_clearance_ks(
            X_g1, t_g1, obs_g, d_cl, rho_g; threaded = true, normalize_ks = true
        )
        shift = log(15.0 * size(t_g1, 2) * size(t_g2, 2)) / rho_g
        @test abs(v_thr - v_seq) < 1e-13
        @test abs(v_norm - v_norm_seq) < 1e-13
        @test abs(v_norm_seq - (v_seq - shift)) < 1e-14
        v_bf = _brute_force_ks_clear(X_g1, t_g1, X_g2, t_g2, d_cl, rho_g)
        @test abs(v_norm - (v_bf - shift)) < 1e-13

        dX_g = 0.02 .* reshape([sin(0.7 * i) for i in eachindex(X_g1)], size(X_g1))
        f_seq = (x, d) -> eval_clearance_ks(x, t_g1, obs_g, d, rho_g; threaded = false)
        f_thr = (x, d) -> eval_clearance_ks(x, t_g1, obs_g, d, rho_g; threaded = true)
        f_nrm = (x,
            d) -> eval_clearance_ks(
            x, t_g1, obs_g, d, rho_g; threaded = false, normalize_ks = true
        )
        fwd_seq = Enzyme.autodiff(
            Forward, Const(f_seq), Duplicated(X_g1, dX_g), Duplicated(d_cl, 0.4)
        )[1]
        fwd_thr = Enzyme.autodiff(
            Forward, Const(f_thr), Duplicated(X_g1, dX_g), Duplicated(d_cl, 0.4)
        )[1]
        fwd_nrm = Enzyme.autodiff(
            Forward, Const(f_nrm), Duplicated(X_g1, dX_g), Duplicated(d_cl, 0.4)
        )[1]
        @test abs(fwd_thr - fwd_seq) < 1e-13
        @test abs(fwd_nrm - fwd_seq) < 1e-14

        g_seq, g_thr, g_nrm = zeros(size(X_g1)), zeros(size(X_g1)), zeros(size(X_g1))
        gd_seq = Enzyme.autodiff(
            Reverse, Const(f_seq), Active, Duplicated(X_g1, g_seq), Active(d_cl)
        )[1][2]
        gd_thr = Enzyme.autodiff(
            Reverse, Const(f_thr), Active, Duplicated(X_g1, g_thr), Active(d_cl)
        )[1][2]
        gd_nrm = Enzyme.autodiff(
            Reverse, Const(f_nrm), Active, Duplicated(X_g1, g_nrm), Active(d_cl)
        )[1][2]
        @test norm(g_thr - g_seq) < 1e-13
        @test norm(g_nrm - g_seq) < 1e-14
        @test abs(gd_seq - 1.0) < 1e-14
        @test abs(gd_thr - 1.0) < 1e-14
        @test abs(gd_nrm - 1.0) < 1e-14
    end
end
