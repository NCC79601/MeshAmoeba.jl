using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using JET
using MeshAmoeba

@testset "Planar Symmetry & Projection Constraints" begin
    @testset "MirroredCPConstraint (Paired + 2-Layer Clamping)" begin
        # Tilted symmetry plane constructed via RefPlane
        plane = RefPlane("sym", SVector(0.1, 0.0, 0.2), SVector(0.2, 1.0, -0.3))
        c = MirroredCPConstraint(
            "sym_c", plane;
            src_indices = [1, 2],
            mirror_indices = [3, 4],
            clamped_indices = [5, 6]
        )

        ΔP = [0.10 0.25 9.9 9.9 -0.30 0.12;
              0.40 -0.15 9.9 9.9 0.50 -0.45;
              -0.20 0.30 9.9 9.9 0.20 0.18]
        ΔP_bak = copy(ΔP)
        apply_cp_constraint!(ΔP, c)
        @test (@allocated apply_cp_constraint!(ΔP, c)) == 0
        JET.@test_opt apply_cp_constraint!(ΔP, c)

        n = plane.normal
        # Check exact reflection for pairs: (d_m + d_s) · n == 0, tangential components equal
        for (s, m) in ((1, 3), (2, 4))
            ds = SVector(ΔP[1, s], ΔP[2, s], ΔP[3, s])
            dm = SVector(ΔP[1, m], ΔP[2, m], ΔP[3, m])
            @test abs(dot(ds + dm, n)) < 1e-14
            @test norm((ds - dot(ds, n) * n) - (dm - dot(dm, n) * n)) < 1e-14
        end
        # Check zero normal displacement on both clamped layers (preserving tangential slip)
        for k in (5, 6)
            dk = SVector(ΔP[1, k], ΔP[2, k], ΔP[3, k])
            d0 = SVector(ΔP_bak[1, k], ΔP_bak[2, k], ΔP_bak[3, k])
            @test abs(dot(dk, n)) < 1e-14
            @test norm(dk - (d0 - dot(d0, n) * n)) < 1e-14
        end

        # Validation errors
        @test_throws ArgumentError MirroredCPConstraint(
            "bad", plane; src_indices = [1], mirror_indices = [1, 2])
        @test_throws ArgumentError MirroredCPConstraint("bad", plane; src_indices = [1], mirror_indices = [1])
        @test_throws ArgumentError MirroredCPConstraint(
            "bad", plane; src_indices = [1], mirror_indices = [2], clamped_indices = [2])
        @test_throws ArgumentError MirroredCPConstraint("bad", SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0))
    end

    @testset "PlaneProjectionConstraint on Tilted Plane" begin
        plane = RefPlane("floor", SVector(0.0, 0.5, -0.1), SVector(0.3, -0.2, 1.0))
        c = PlaneProjectionConstraint("floor_proj", [2, 4, 5], plane)
        X = [0.0 0.3 0.7 1.1 1.5;
             0.2 0.8 0.4 0.9 -0.1;
             0.5 0.6 0.2 -0.4 0.3]
        X_orig = copy(X)
        apply_surface_constraint!(X, c)
        @test (@allocated apply_surface_constraint!(X, c)) == 0
        JET.@test_opt apply_surface_constraint!(X, c)

        for idx in (2, 4, 5)
            p = SVector(X[1, idx], X[2, idx], X[3, idx])
            p0 = SVector(X_orig[1, idx], X_orig[2, idx], X_orig[3, idx])
            @test abs(dot(p - plane.origin, plane.normal)) < 1e-14
            # Displacement must be purely normal
            disp = p - p0
            @test norm(disp - dot(disp, plane.normal) * plane.normal) < 1e-14
        end
        # Unconstrained nodes untouched
        @test X[:, 1] == X_orig[:, 1]
        @test X[:, 3] == X_orig[:, 3]
        @test_throws ArgumentError PlaneProjectionConstraint("bad", [0], plane)
    end

    @testset "Enzyme Forward vs Reverse (< 1e-13) & vs Central FD (< 1e-10)" begin
        sym_plane = RefPlane("sym", SVector(0.0, 0.0, 0.0), SVector(0.2, 1.0, -0.3))
        c_sym = MirroredCPConstraint(
            "sym", sym_plane; src_indices = [1, 2],
            mirror_indices = [3, 4], clamped_indices = [5, 6]
        )
        c_prj = PlaneProjectionConstraint("prj", [1, 3, 5], sym_plane)

        W = reshape([sin(1.1 * i) for i in 1:18], 3, 6)
        ΔP0 = reshape([cos(0.6 * i) * 0.3 for i in 1:18], 3, 6)
        dΔP = reshape([sin(0.9 * i) * 0.2 for i in 1:18], 3, 6)

        function sym_obj(buf, x, c, w)
            copyto!(buf, x)
            apply_cp_constraint!(buf, c)
            return dot(buf, w)
        end

        function prj_obj(buf, x, c, w)
            copyto!(buf, x)
            apply_surface_constraint!(buf, c)
            return dot(buf, w)
        end

        # Affine objectives have zero FD truncation error; h = 1e-4 avoids cancellation.
        h = 1e-4
        for (obj, con) in ((sym_obj, c_sym), (prj_obj, c_prj))
            buf = similar(ΔP0)
            dbuf = zeros(size(ΔP0))
            fwd = Enzyme.autodiff(
                Forward, obj, Duplicated(buf, dbuf), Duplicated(ΔP0, dΔP), Const(con), Const(W)
            )[1]

            rbuf = similar(ΔP0)
            drbuf = zeros(size(ΔP0))
            gx = zeros(size(ΔP0))
            Enzyme.autodiff(
                Reverse, obj, Active,
                Duplicated(rbuf, drbuf), Duplicated(ΔP0, gx), Const(con), Const(W)
            )
            rev = dot(gx, dΔP)
            fd = (obj(similar(ΔP0), ΔP0 .+ h .* dΔP, con, W) -
                  obj(similar(ΔP0), ΔP0 .- h .* dΔP, con, W)) / (2h)

            @test abs(fwd - rev) < 1e-13
            @test abs(fwd - fd) < 1e-10
        end
    end
end
