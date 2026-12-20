using Test
using LinearAlgebra: cross, det, dot, norm
using StaticArrays: SMatrix, SVector
using Enzyme
using JET
using MeshAmoeba

function _unit_cube_mesh()
    X = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
         0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
         0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
    # Explicit 4 x 6 outward-oriented quads
    q = [1 5 1 2 3 4;
         4 6 2 3 4 1;
         3 7 6 7 8 5;
         2 8 5 6 7 8]
    tm = SurfaceTriMesh(X, zeros(Int, 3, 0); quads = q)
    return X, tm.tris, tm
end

function _check_constraint_ad(c, X0)
    dX = 0.05 .* reshape([sin(0.9 * i) for i in eachindex(X0)], size(X0))
    f_eval = (out, X, con) -> begin
        eval_constraint!(out, 1, con, X)
        return out[1]
    end
    out_f, dout_f = zeros(1), zeros(1)
    fwd = Enzyme.autodiff(
        Forward, f_eval, Duplicated(out_f, dout_f), Duplicated(X0, dX), Const(c)
    )[1]
    gX = zeros(size(X0))
    Enzyme.autodiff(
        Reverse, f_eval, Active, Duplicated(zeros(1), zeros(1)), Duplicated(X0, gX), Const(c)
    )
    h = 1e-4
    fd4 = (
        -f_eval(zeros(1), X0 .+ (2h) .* dX, c) +
        8 * f_eval(zeros(1), X0 .+ h .* dX, c) -
        8 * f_eval(zeros(1), X0 .- h .* dX, c) +
        f_eval(zeros(1), X0 .- (2h) .* dX, c)
    ) / (12h)
    @test abs(fwd - dot(gX, dX)) < 1e-13
    @test abs(fwd - fd4) < 1e-10
end

@testset "Triangle-BVH Ray Embedding & Volume/Area Constraints" begin
    X_cube, tris_cube, tm_cube = _unit_cube_mesh()

    @testset "Watertight Manifold Validation" begin
        @test check_watertight_manifold(tris_cube) == 1
        # Missing face
        @test_throws ArgumentError check_watertight_manifold(tris_cube[:, 1:(end - 1)])
        # Flipped triangle
        tris_flip = copy(tris_cube)
        tris_flip[2, 1], tris_flip[3, 1] = tris_flip[3, 1], tris_flip[2, 1]
        @test_throws ArgumentError check_watertight_manifold(tris_flip)
        # Non-manifold edge (duplicate triangle)
        @test_throws ArgumentError check_watertight_manifold(hcat(tris_cube, tris_cube[:, 1]))
    end

    @testset "Two-Sided Ray-BVH Hits & Opposing Pair" begin
        hits = cast_ray_all_hits(tm_cube, SVector(0.3, 0.4, 0.5), SVector(0.0, 0.0, 1.0))
        @test length(hits) == 2
        @test abs(hits[1][1] - (-0.5)) < 1e-12
        @test abs(hits[2][1] - 0.5) < 1e-12
        bp_lo, bp_hi = embed_opposing_pair(
            tm_cube, SVector(0.5, 0.5, 0.5), SVector(0.0, 0.0, 1.0)
        )
        @test abs(eval_barycentric_point(X_cube, bp_lo)[3] - 0.0) < 1e-12
        @test abs(eval_barycentric_point(X_cube, bp_hi)[3] - 1.0) < 1e-12
        # Ray missing geometry throws cleanly
        @test_throws ArgumentError embed_opposing_pair(
            tm_cube, SVector(5.0, 5.0, 0.5), SVector(0.0, 0.0, 1.0)
        )
    end

    @testset "GaussVolumeConstraint" begin
        gv = build_gauss_volume_constraint("cube_vol", X_cube, tris_cube)
        gv_rel = build_gauss_volume_constraint(
            "cube_vol_rel", X_cube, tris_cube; relative = true
        )
        g = zeros(1)
        @test eval_constraint!(g, 1, gv, X_cube) == 2
        @test abs(g[1] - 1.0) < 1e-13
        @test (@allocated eval_constraint!(g, 1, gv, X_cube)) == 0
        JET.@test_opt eval_constraint!(g, 1, gv, X_cube)

        # Affine scaling invariance: V(A X) == det(A) * V(X)
        A = SMatrix{3, 3, Float64, 9}(1.3, 0.1, 0.0, 0.2, 0.9, -0.1, 0.0, 0.15, 1.5)
        X_aff = Matrix(A) * X_cube
        @test eval_constraint!(g, 1, gv, X_aff) == 2
        @test abs(g[1] - det(A)) < 1e-13
        @test eval_constraint!(g, 1, gv_rel, X_aff) == 2
        @test abs(g[1] - det(A)) < 1e-13

        _check_constraint_ad(gv, X_aff)
        _check_constraint_ad(gv_rel, X_aff)
        @test_throws ArgumentError build_gauss_volume_constraint(
            "open", X_cube, tris_cube[:, 1:(end - 2)]
        )
    end

    @testset "HexaPartialVolumeConstraint (Open Two-Plate Slab & Curved Patch)" begin
        # Open slab: z = 0 bottom, z = 0.4 top (NOT watertight!)
        Lx, Ly, H = 2.0, 1.5, 0.4
        Xo = [0.0 Lx Lx 0.0 0.0 Lx Lx 0.0;
              0.0 0.0 Ly Ly 0.0 0.0 Ly Ly;
              0.0 0.0 0.0 0.0 H H H H]
        quads_open = [1 5; 2 6; 3 7; 4 8]
        tm_open = SurfaceTriMesh(Xo, zeros(Int, 3, 0); quads = quads_open)
        hv = build_hexa_partial_volume_constraint(
            "slab_vol", tm_open,
            SVector(0.2, 0.2, 0.2), SVector(1.8, 0.2, 0.2),
            SVector(0.2, 1.3, 0.2), SVector(1.8, 1.3, 0.2),
            4, 3, SVector(0.0, 0.0, 1.0)
        )
        hv_rel = build_hexa_partial_volume_constraint(
            "slab_rel", tm_open,
            SVector(0.2, 0.2, 0.2), SVector(1.8, 0.2, 0.2),
            SVector(0.2, 1.3, 0.2), SVector(1.8, 1.3, 0.2),
            4, 3, SVector(0.0, 0.0, 1.0); relative = true
        )
        g = zeros(1)
        @test eval_constraint!(g, 1, hv, Xo) == 2
        @test abs(g[1] - 1.6 * 1.1 * H) < 1e-13
        @test (@allocated eval_constraint!(g, 1, hv, Xo)) == 0
        JET.@test_opt eval_constraint!(g, 1, hv, Xo)
        @test eval_constraint!(g, 1, hv_rel, Xo) == 2
        @test abs(g[1] - 1.0) < 1e-13

        # Warped deformation AD
        Xw = copy(Xo)
        Xw[3, 5:8] .+= [0.05, -0.04, 0.08, 0.02]
        _check_constraint_ad(hv, Xw)
        _check_constraint_ad(hv_rel, Xw)
    end

    @testset "SurfaceAreaConstraint (Total & Projected Area)" begin
        sa = build_surface_area_constraint("cube_area", X_cube, tris_cube)
        sa_rel = build_surface_area_constraint(
            "cube_area_rel", X_cube, tris_cube; relative = true
        )
        g = zeros(1)
        @test eval_constraint!(g, 1, sa, X_cube) == 2
        @test abs(g[1] - 6.0) < 1e-13
        @test (@allocated eval_constraint!(g, 1, sa, X_cube)) == 0
        JET.@test_opt eval_constraint!(g, 1, sa, X_cube)
        _check_constraint_ad(sa, X_cube .+ 0.05 .* reshape(sin.(1:24), 3, 8))
        _check_constraint_ad(sa_rel, X_cube .+ 0.05 .* reshape(sin.(1:24), 3, 8))

        # Tilted plate projected area == A * cos(θ)
        ang = deg2rad(35.0)
        Xp = [0.0 2.0 2.0 0.0;
              0.0 0.0 1.5 * cos(ang) 1.5 * cos(ang);
              0.0 0.0 1.5 * sin(ang) 1.5 * sin(ang)]
        tp = [1 1; 2 3; 3 4]
        sp = build_surface_area_constraint(
            "plate_proj", Xp, tp; proj_normal = SVector(0.0, 0.0, 1.0)
        )
        @test eval_constraint!(g, 1, sp, Xp) == 2
        @test abs(g[1] - 3.0 * cos(ang)) < 1e-13
        _check_constraint_ad(sp, Xp)
        @test_throws ArgumentError build_surface_area_constraint(
            "bad", Xp, tp; proj_normal = SVector(0.0, 0.0, 0.0)
        )
    end
end
