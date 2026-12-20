using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using JET
using MeshAmoeba

function _tapered_wedge_trimesh()
    # Bottom flat plate at z = 0, top tapered plate z(x) = 0.2 + 0.3 * (x / 2.0)
    # x in [0, 2], y in [0, 1]
    X = [0.0 2.0 2.0 0.0 0.0 2.0 2.0 0.0;
         0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
         0.0 0.0 0.0 0.0 0.2 0.5 0.5 0.2]
    quads = [1 5;
             2 6;
             3 7;
             4 8]
    tm = SurfaceTriMesh(X, zeros(Int, 3, 0); quads = quads)
    return X, tm
end

function _check_thickness_ad(c, X0)
    n_out = n_constraint_outputs(c)
    dX = 0.04 .* reshape([sin(0.8 * i) for i in eachindex(X0)], size(X0))
    wg = [cos(0.7 * k) for k in 1:n_out]
    f_eval = (out, X, con, w) -> begin
        eval_constraint!(out, 1, con, X)
        acc = 0.0
        @inbounds for k in eachindex(out)
            acc += out[k] * w[k]
        end
        return acc
    end
    fwd = Enzyme.autodiff(
        Forward, f_eval,
        Duplicated(zeros(n_out), zeros(n_out)), Duplicated(X0, dX), Const(c), Const(wg)
    )[1]
    gX = zeros(size(X0))
    Enzyme.autodiff(
        Reverse, f_eval, Active,
        Duplicated(zeros(n_out), zeros(n_out)), Duplicated(X0, gX), Const(c), Const(wg)
    )
    h = 1e-4
    fd4 = (
        -f_eval(zeros(n_out), X0 .+ (2h) .* dX, c, wg) +
        8 * f_eval(zeros(n_out), X0 .+ h .* dX, c, wg) -
        8 * f_eval(zeros(n_out), X0 .- h .* dX, c, wg) +
        f_eval(zeros(n_out), X0 .- (2h) .* dX, c, wg)
    ) / (12h)
    @test abs(fwd - dot(gX, dX)) < 1e-13
    @test abs(fwd - fd4) < 1e-10
end

@testset "Ray-BVH Edge Cases & 0D/1D/2D Thickness Constraints" begin
    X_wedge, tm = _tapered_wedge_trimesh()
    z_exact(x) = 0.2 + 0.3 * (x / 2.0)

    @testset "Ray-Triangle, QUAD_4 Split & Shared-Edge Deduplication" begin
        ok, t, u, v = ray_triangle_intersect(
            SVector(0.5, 0.2, -1.0), SVector(0.0, 0.0, 1.0),
            SVector(0.0, 0.0, 0.0), SVector(2.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0)
        )
        @test ok && abs(t - 1.0) < 1e-14 && abs((1 - u - v) + u + v - 1.0) < 1e-14

        # Ray hitting shared diagonal of split QUAD_4 must deduplicate to exactly 2 hits
        hits = cast_ray_all_hits(tm, SVector(1.0, 0.5, 0.1), SVector(0.0, 0.0, 1.0))
        @test length(hits) == 2
        @test abs((hits[2][1] - hits[1][1]) - z_exact(1.0)) < 1e-12

        # Single-hit / miss errors
        single_tm = SurfaceTriMesh(X_wedge[:, 1:4], [1 1; 2 3; 3 4])
        @test_throws ArgumentError embed_opposing_pair(
            single_tm, SVector(0.5, 0.5, 0.0), SVector(0.0, 0.0, 1.0)
        )
        @test_throws ArgumentError embed_opposing_pair(
            tm, SVector(5.0, 0.5, 0.0), SVector(0.0, 0.0, 1.0)
        )
    end

    @testset "Thickness0D, Thickness1D, Thickness2D Analytic & Zero-Alloc" begin
        # 0D single point
        t0 = build_thickness_0d("t0", tm, SVector(0.8, 0.4, 0.1), SVector(0.0, 0.0, 1.0))
        g0 = zeros(1)
        @test eval_constraint!(g0, 1, t0, X_wedge) == 2
        @test abs(g0[1] - z_exact(0.8)) < 1e-13
        @test (@allocated eval_constraint!(g0, 1, t0, X_wedge)) == 0
        JET.@test_opt eval_constraint!(g0, 1, t0, X_wedge)

        # 1D line raw & ks (:min / :max), relative true/false
        t1_raw = build_thickness_1d(
            "t1_raw", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 5,
            SVector(0.0, 0.0, 1.0)
        )
        g1 = zeros(5)
        @test eval_constraint!(g1, 1, t1_raw, X_wedge) == 6
        for (k, x) in enumerate(range(0.2, 1.8; length = 5))
            @test abs(g1[k] - z_exact(x)) < 1e-13
        end
        @test (@allocated eval_constraint!(g1, 1, t1_raw, X_wedge)) == 0
        JET.@test_opt eval_constraint!(g1, 1, t1_raw, X_wedge)

        t1_kmin = build_thickness_1d(
            "t1_kmin", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 5,
            SVector(0.0, 0.0, 1.0); aggregation = :ks, ks_rho = 80.0, sense = :min
        )
        t1_kmax = build_thickness_1d(
            "t1_kmax", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 5,
            SVector(0.0, 0.0, 1.0); aggregation = :ks, ks_rho = 80.0, sense = :max
        )
        gk = zeros(1)
        @test eval_constraint!(gk, 1, t1_kmin, X_wedge) == 2
        @test gk[1] <= minimum(g1) + 1e-14
        @test minimum(g1) - gk[1] < log(5) / 80.0 + 1e-12
        @test (@allocated eval_constraint!(gk, 1, t1_kmin, X_wedge)) == 0
        JET.@test_opt eval_constraint!(gk, 1, t1_kmin, X_wedge)
        @test eval_constraint!(gk, 1, t1_kmax, X_wedge) == 2
        @test gk[1] >= maximum(g1) - 1e-14
        @test gk[1] - maximum(g1) < log(5) / 80.0 + 1e-12

        # 2D grid relative
        t2_rel = build_thickness_2d(
            "t2_rel", tm,
            SVector(0.2, 0.2, 0.0), SVector(1.8, 0.2, 0.0),
            SVector(0.2, 0.8, 0.0), SVector(1.8, 0.8, 0.0),
            4, 3, SVector(0.0, 0.0, 1.0);
            aggregation = :ks, ks_rho = 50.0, relative = true, sense = :min
        )
        @test eval_constraint!(gk, 1, t2_rel, X_wedge) == 2
        @test abs(gk[1] - (1.0 - log(12) / 50.0)) < 1e-12
        @test (@allocated eval_constraint!(gk, 1, t2_rel, X_wedge)) == 0

        # Validation errors
        @test_throws ArgumentError build_thickness_1d(
            "bad", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 1,
            SVector(0.0, 0.0, 1.0)
        )
        @test_throws ArgumentError build_thickness_0d(
            "bad", tm, SVector(0.5, 0.5, 0.0), SVector(0.0, 0.0, 1.0); sense = :median
        )
        @test_throws ArgumentError build_thickness_0d(
            "bad", tm, SVector(0.5, 0.5, 0.0), SVector(0.0, 0.0, 1.0); ks_rho = -1.0
        )
    end

    @testset "Enzyme Forward vs Reverse (< 1e-13) & vs 4th-Order FD (< 1e-10)" begin
        t1_raw = build_thickness_1d(
            "t1_raw", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 4,
            SVector(0.0, 0.0, 1.0)
        )
        t1_rel = build_thickness_1d(
            "t1_rel", tm, SVector(0.2, 0.5, 0.0), SVector(1.8, 0.5, 0.0), 4,
            SVector(0.0, 0.0, 1.0); relative = true
        )
        t2_kmin = build_thickness_2d(
            "t2_kmin", tm,
            SVector(0.2, 0.2, 0.0), SVector(1.8, 0.2, 0.0),
            SVector(0.2, 0.8, 0.0), SVector(1.8, 0.8, 0.0),
            3, 3, SVector(0.0, 0.0, 1.0); aggregation = :ks, ks_rho = 40.0, sense = :min
        )
        t2_kmax_rel = build_thickness_2d(
            "t2_kmax_rel", tm,
            SVector(0.2, 0.2, 0.0), SVector(1.8, 0.2, 0.0),
            SVector(0.2, 0.8, 0.0), SVector(1.8, 0.8, 0.0),
            3, 3, SVector(0.0, 0.0, 1.0);
            aggregation = :ks, ks_rho = 40.0, relative = true, sense = :max
        )
        Xw = X_wedge .+
             0.02 .* reshape([cos(0.9 * i) for i in eachindex(X_wedge)], size(X_wedge))
        for c in (t1_raw, t1_rel, t2_kmin, t2_kmax_rel)
            _check_thickness_ad(c, Xw)
        end
        # Tied-minimum KS AD check (uniform slab: all 9 pairs tie identically at 1.0!)
        _check_thickness_ad(t2_kmax_rel, X_wedge)
    end
end
