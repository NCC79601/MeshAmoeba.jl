using Test
using LinearAlgebra: I, det, dot, norm
using StaticArrays: SMatrix, SVector
using Enzyme
using JET
using MeshAmoeba

function _rot_grid_mesh()
    # 3x3 flat quad cap in z = 0 (center node 5 has 4 quads, 4 edges, normal +z)
    x0 = zeros(3, 9)
    idx = 0
    for j in 0:2, i in 0:2

        idx += 1
        x0[:, idx] .= (Float64(i) * 0.5, Float64(j) * 0.5, 0.0)
    end
    quads = [1 2 4 5;
             2 3 5 6;
             5 6 8 9;
             4 5 7 8]
    tris = zeros(Int, 3, 0)
    return x0, tris, quads
end

function _curved_tri_patch()
    x0 = [0.0 0.5 1.0 0.0 0.5 1.0;
          0.0 0.0 0.0 0.8 0.8 0.8;
          0.0 0.25 0.0 0.05 0.30 0.05]
    tris = [1 2 2 3;
            2 5 3 6;
            4 4 5 5]
    quads = zeros(Int, 4, 0)
    return x0, tris, quads
end

@testset "IDWarp Local Rotation Extractors & Polar Sylvester AD" begin
    @testset "polar_so3 Recovery & Sylvester EnzymeRules (Incl. Repeated Singular Values)" begin
        I3 = SMatrix{3, 3, Float64, 9}(1, 0, 0, 0, 1, 0, 0, 0, 1)
        R90 = rodrigues_matrix(SVector(0.0, 0.0, 1.0), Float64(pi / 2))
        R170 = rodrigues_matrix(SVector(0.0, 0.0, 1.0), deg2rad(170.0))
        Rgen = rodrigues_matrix(SVector(1.0, -2.0, 0.5), 0.73)
        spd = SMatrix{3, 3, Float64, 9}(2.1, 0.3, -0.1, 0.3, 1.4, 0.2, -0.1, 0.2, 0.9)

        W = SMatrix{3, 3, Float64, 9}(0.3, -0.5, 0.2, 0.7, 0.4, -0.1, -0.6, 0.8, 0.5)
        dH = SMatrix{3, 3, Float64, 9}(0.1, -0.2, 0.3, 0.4, -0.1, 0.2, -0.3, 0.5, -0.2)
        f_pol(H, w) = dot(polar_so3(H), w)

        for (label, H) in (
            (:identity, 2.5 * I3),
            (:rot90, R90 * spd),
            (:rot170, R170 * spd),
            (:general, Rgen * spd)
        )
            M = polar_so3(H)
            @test norm(transpose(M) * M - I) < 1e-14
            @test abs(det(M) - 1.0) < 1e-14
            @test norm(transpose(M) * H - transpose(transpose(M) * H)) < 1e-13

            fwd = Enzyme.autodiff(Forward, f_pol, Duplicated(H, dH), Const(W))[1]
            rev_g, _ = Enzyme.autodiff(Reverse, f_pol, Active, Active(H), Const(W))[1]
            rev_p = Enzyme.autodiff(ReverseWithPrimal, f_pol, Active, Active(H), Const(W))
            rev = dot(rev_g, dH)
            h = 1e-4
            fd = (
                -f_pol(H + (2h) * dH, W) + 8 * f_pol(H + h * dH, W) -
                8 * f_pol(H - h * dH, W) + f_pol(H - (2h) * dH, W)
            ) / (12h)
            @test isfinite(fwd) && isfinite(rev)
            @test abs(fwd - rev) < 1e-13
            @test abs(fwd - fd) < 1e-10
            @test abs(rev_p[2] - f_pol(H, W)) < 1e-14
            @test norm(rev_p[1][1] - rev_g) < 1e-14
        end

        # Degenerate zero matrix returns I with zero derivative (no NaN/Inf)
        H0 = zero(SMatrix{3, 3, Float64, 9})
        @test polar_so3(H0) == I3
        @test Enzyme.autodiff(Forward, f_pol, Duplicated(H0, dH), Const(W))[1] == 0.0
        @test Enzyme.autodiff(Reverse, f_pol, Active, Active(H0), Const(W))[1][1] == H0
        JET.@test_opt polar_so3(Rgen * spd)
    end

    @testset "2D SO(2) & 3D Rodrigues Recovery + AD" begin
        for ang in (0.0, Float64(pi / 2), Float64(pi), -Float64(pi / 3), 2.1)
            t0 = SVector(0.8, 0.6)
            t1 = SVector(cos(ang) * t0[1] - sin(ang) * t0[2],
                sin(ang) * t0[1] + cos(ang) * t0[2])
            R2 = rotation_2d_between_tangents(t0, t1)
            @test norm(R2 * t0 - t1) < 1e-14
            @test abs(det(R2) - 1.0) < 1e-14
            w2 = SMatrix{2, 2, Float64, 4}(0.3, -0.7, 0.4, 0.9)
            dt1 = SVector(-0.2, 0.5)
            f2(t, a, w) = dot(rotation_2d_between_tangents(a, t), w)
            fwd2 = Enzyme.autodiff(Forward, f2, Duplicated(t1, dt1), Const(t0), Const(w2))[1]
            rev2 = dot(
                Enzyme.autodiff(
                    Reverse, f2, Active, Active(t1), Const(t0), Const(w2))[1][1], dt1)
            h = 1e-4
            fd2 = (
                -f2(t1 + (2h) * dt1, t0, w2) + 8 * f2(t1 + h * dt1, t0, w2) -
                8 * f2(t1 - h * dt1, t0, w2) + f2(t1 - (2h) * dt1, t0, w2)
            ) / (12h)
            @test abs(fwd2 - rev2) < 1e-13
            @test abs(fwd2 - fd2) < 1e-10
        end

        n0 = SVector(0.0, 0.0, 1.0)
        for n1 in (n0, SVector(0.0, 1.0, 0.0), SVector(0.3, -0.4, 0.8), SVector(0.0, 0.0, -1.0))
            R = rodrigues_between_normals(n0, n1)
            @test norm(R * n0 - n1 / norm(n1)) < 1e-14
            @test abs(det(R) - 1.0) < 1e-14
        end
    end

    @testset "Flat Cap In-Plane Rotation, Curved Patch, Symmetry & Zero Alloc" begin
        x0, tris, quads = _rot_grid_mesh()
        conn = build_rotation_connectivity(x0, tris, quads)
        Ms = Vector{SMatrix{3, 3, Float64, 9}}(undef, 9)
        bs = Vector{SVector{3, Float64}}(undef, 9)
        ext_p = ProcrustesRotationExtractor()
        ext_r = RodriguesRotationExtractor()

        # Pure in-plane rotation by 90° and 170° around center (0.5, 0.5, 0.0)
        cen = SVector(0.5, 0.5, 0.0)
        for ang in (Float64(pi / 2), deg2rad(170.0))
            R_true = rodrigues_matrix(SVector(0.0, 0.0, 1.0), ang)
            X = similar(x0)
            for i in 1:9
                X[:, i] .= cen + R_true * (SVector(x0[1, i], x0[2, i], x0[3, i]) - cen)
            end
            extract_surface_transforms!(Ms, bs, X, x0, conn, ext_p)
            @test maximum(norm(Ms[i] - R_true) for i in 1:9) < 1e-14
            @test maximum(norm(X[:, i] - (Ms[i] * SVector(x0[:, i]...) + bs[i]))
            for i in 1:9) < 1e-14
            extract_surface_transforms!(Ms, bs, X, x0, conn, ext_r)
            @test maximum(norm(Ms[i] - I) for i in 1:9) < 1e-14
        end

        # Curved tri patch: general 3D rotation recovered by Procrustes & Rodrigues matches normal
        xc0, tc, qc = _curved_tri_patch()
        connc = build_rotation_connectivity(xc0, tc, qc)
        Msc = Vector{SMatrix{3, 3, Float64, 9}}(undef, 6)
        bsc = Vector{SVector{3, Float64}}(undef, 6)
        R3d = rodrigues_matrix(SVector(1.0, -0.5, 0.8), 0.65)
        Xc = similar(xc0)
        for i in 1:6
            Xc[:, i] .= SVector(0.1, -0.2, 0.3) + R3d * SVector(xc0[:, i]...)
        end
        extract_surface_transforms!(Msc, bsc, Xc, xc0, connc, ext_p)
        @test maximum(norm(Msc[i] - R3d) for i in 1:6) < 1e-14
        extract_surface_transforms!(Msc, bsc, Xc, xc0, connc, ext_r)
        for i in 1:6
            n0 = SVector(connc.node_n0[:, i]...)
            @test norm(Msc[i] * n0 - R3d * n0) < 1e-13
        end

        # Zero allocation & JET
        extract_surface_transforms!(Ms, bs, x0, x0, conn, ext_p)
        @test (@allocated extract_surface_transforms!(Ms, bs, x0, x0, conn, ext_p)) == 0
        @test (@allocated extract_surface_transforms!(Ms, bs, x0, x0, conn, ext_r)) == 0
        JET.@test_opt extract_surface_transforms!(Ms, bs, x0, x0, conn, ext_p)
        JET.@test_opt extract_surface_transforms!(Ms, bs, x0, x0, conn, ext_r)

        # Symmetry plane: H M_i H == M_i to < 1e-14 on nodes lying on y = 0
        sym_plane = (SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        H_sym = SMatrix{3, 3, Float64, 9}(1, 0, 0, 0, -1, 0, 0, 0, 1)
        conn_s = build_rotation_connectivity(x0, tris, quads; mirror_planes = (sym_plane,))
        Xs = copy(x0)
        Xs[2, :] .*= 1.2
        Xs[3, 4:6] .+= 0.15
        for ext in (ext_p, ext_r)
            extract_surface_transforms!(Ms, bs, Xs, x0, conn_s, ext)
            for i in (1, 2, 3) # lie on y = 0
                @test norm(H_sym * Ms[i] * H_sym - Ms[i]) < 1e-14
            end
        end

        # Full extract_surface_transforms! Enzyme Forward vs Reverse vs FD
        dX = reshape([0.04 * sin(1.3 * i) for i in eachindex(Xc)], size(Xc))
        WM = [SMatrix{3, 3, Float64, 9}(ntuple(k -> cos(0.7 * (i + k)), 9)) for i in 1:6]
        Wb = [SVector{3, Float64}(sin(0.5 * i), cos(0.9 * i), -0.4 * i) for i in 1:6]
        function ext_obj(Ms_b, bs_b, X, X0, c, e, wm, wb)
            extract_surface_transforms!(Ms_b, bs_b, X, X0, c, e)
            acc = 0.0
            @inbounds for i in eachindex(Ms_b)
                acc += dot(Ms_b[i], wm[i]) + dot(bs_b[i], wb[i])
            end
            return acc
        end
        for (ext, X_test) in ((ext_p, xc0), (ext_p, Xc), (ext_r, Xc))
            Mf, bf = similar(Msc), similar(bsc)
            fwd = Enzyme.autodiff(
                Forward, ext_obj,
                Duplicated(Mf, zero(Mf)), Duplicated(bf, zero(bf)),
                Duplicated(X_test, dX), Const(xc0), Const(connc), Const(ext),
                Const(WM), Const(Wb)
            )[1]
            gX = zeros(size(X_test))
            Mr, br = similar(Msc), similar(bsc)
            Enzyme.autodiff(
                Reverse, ext_obj, Active,
                Duplicated(Mr, zero(Mr)), Duplicated(br, zero(br)),
                Duplicated(X_test, gX), Const(xc0), Const(connc), Const(ext),
                Const(WM), Const(Wb)
            )
            h = 1e-4
            fd = (
                -ext_obj(
                similar(Msc), similar(bsc), X_test .+ (2h) .* dX, xc0, connc, ext, WM, Wb) +
                8 * ext_obj(
                similar(Msc), similar(bsc), X_test .+ h .* dX, xc0, connc, ext, WM, Wb) -
                8 * ext_obj(
                similar(Msc), similar(bsc), X_test .- h .* dX, xc0, connc, ext, WM, Wb) +
                ext_obj(
                similar(Msc), similar(bsc), X_test .- (2h) .* dX, xc0, connc, ext, WM, Wb)
            ) / (12h)
            @test abs(fwd - dot(gX, dX)) < 1e-13
            @test abs(fwd - fd) < 1e-10
        end
    end
end
