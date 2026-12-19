using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using MeshAmoeba

function _make_pipeline_zone(
        nx::Int, ny::Int, z_offset::Float64, sym, n_int::Int;
        n_chunks::Int = 0, error_tol::Float64 = 1.0e-2
)
    n_s = nx * ny
    xs0 = zeros(3, n_s)
    idx = 0
    for j in 0:(ny - 1), i in 0:(nx - 1)

        idx += 1
        u = i / (nx - 1)
        v = j / (ny - 1)
        xs0[1, idx] = u
        xs0[2, idx] = v
        xs0[3, idx] = z_offset + 0.12 * sin(pi * u) * sin(pi * v)
    end
    quads = Matrix{Int}(undef, 4, (nx - 1) * (ny - 1))
    qf = 0
    for j in 1:(ny - 1), i in 1:(nx - 1)

        qf += 1
        n1 = i + (j - 1) * nx
        quads[:, qf] .= (n1, n1 + 1, n1 + 1 + nx, n1 + nx)
    end
    tris = Matrix{Int}(undef, 3, 0)
    areas = zeros(n_s)
    norms = fill(SVector(0.0, 0.0, 0.0), n_s)
    compute_surface_areas_and_normals!(areas, norms, xs0, tris, quads)
    conn = build_rotation_connectivity(xs0, tris, quads)

    x_int = zeros(3, n_int)
    for k in 1:n_int
        x_int[1, k] = -0.15 + 1.3 * mod(k * 0.37, 1.0)
        x_int[2, k] = -0.15 + 1.3 * mod(k * 0.53, 1.0)
        x_int[3, k] = z_offset + 0.25 + 0.9 * (k / n_int)
    end
    xv0 = hcat(xs0, x_int)
    s2v = collect(1:n_s)
    topo = build_idwarp_topology(
        xs0, areas, s2v, size(xv0, 2);
        options = IDWarpOptions(leaf_size = 4, error_tol = error_tol, n_chunks = n_chunks),
        symmetry = sym
    )
    return ZoneDeformationStage(xv0, xs0, topo, conn, ProcrustesRotationExtractor())
end

@testset "DeformationPipeline End-to-End JVP, VJP & Split Hooks" begin
    @testset "Single-Zone FFD + IDWarp" begin
        z1 = _make_pipeline_zone(4, 4, 0.0, NoSymmetry{3}(), 70; n_chunks = 1)
        z4 = _make_pipeline_zone(4, 4, 0.0, NoSymmetry{3}(), 70; n_chunks = 4)
        ffd = create_box_ffd(
            "pbox", SVector(-0.1, -0.1, -0.1), SVector(1.1, 1.1, 0.4), (3, 3, 2)
        )
        emb = embed_points(ffd, z1.X_surf0)
        n_cp = n_cp_total(ffd)

        function surf_map!(X_surfs, alpha)
            # Local dP keeps surf_map! stateless under Const Enzyme differentiation.
            dP = zeros(eltype(alpha), 3, n_cp)
            @inbounds for k in 1:n_cp
                dP[1, k] = alpha[1] * 0.03 * (1.0 + 0.1 * (k % 3))
                dP[2, k] = alpha[2] * 0.025 * (1.0 - 0.1 * (k % 2))
                dP[3, k] = alpha[3] * 0.04 * (k <= 9 ? 0.5 : 1.0)
            end
            eval_ffd_displacement!(X_surfs[1], dP, emb)
            return nothing
        end

        pipe1 = DeformationPipeline(surf_map!, (z1,); method = :tree, threaded = true)
        pipe4 = DeformationPipeline(surf_map!, (z4,); method = :tree, threaded = true)

        # Bit-exact zero-deformation identity (both single-matrix and vector overloads).
        Xv_id = similar(z1.X_vol0)
        deform!(Xv_id, pipe1, zeros(3))
        @test maximum(abs, Xv_id - z1.X_vol0) < 1.0e-15
        Xv_vec = [similar(z1.X_vol0)]
        deform!(Xv_vec, pipe1, zeros(3))
        @test maximum(abs, Xv_vec[1] - z1.X_vol0) < 1.0e-15

        alpha = [0.25, -0.18, 0.31]
        d_alpha = [0.7, -0.4, 0.9]
        X_bar = [0.3 * sin(0.1 * j) + 0.05 * d for d in 1:3, j in 1:size(z1.X_vol0, 2)]

        # JVP vs 4th-order central FD.
        dX_jvp = [zeros(size(z1.X_vol0))]
        deform_jvp!(dX_jvp, pipe1, alpha, d_alpha)
        h = 1.0e-4
        Xp = [similar(z1.X_vol0)]
        Xm = [similar(z1.X_vol0)]
        Xp2 = [similar(z1.X_vol0)]
        Xm2 = [similar(z1.X_vol0)]
        deform!(Xp, pipe1, alpha + h * d_alpha)
        deform!(Xm, pipe1, alpha - h * d_alpha)
        deform!(Xp2, pipe1, alpha + 2h * d_alpha)
        deform!(Xm2, pipe1, alpha - 2h * d_alpha)
        fd4 = (-Xp2[1] + 8Xp[1] - 8Xm[1] + Xm2[1]) / (12h)
        @test norm(dX_jvp[1] - fd4) < 1.0e-10

        # Pre-seed output buffers with non-zero sentinels to verify overwrite contract.
        g_full = fill(99.0, 3)
        deform_vjp!(g_full, pipe1, alpha, [X_bar])
        lhs = dot(dX_jvp[1], X_bar)
        rhs = dot(g_full, d_alpha)
        @test abs(lhs - rhs) / max(abs(lhs), 1.0) < 1.0e-13

        # Split hooks: volume_vjp! + surface_vjp! == deform_vjp!.
        Xs_bar = [fill(-7.0, size(z1.X_surf0))]
        g_split = fill(42.0, 3)
        volume_vjp!(Xs_bar, pipe1, alpha, [X_bar])
        surface_vjp!(g_split, pipe1, alpha, Xs_bar)
        @test norm(g_split - g_full) < 1.0e-13

        # Multi-chunk Reverse matches single-chunk accurately and is bit-exact repeatable.
        g_c4_a = zeros(3)
        g_c4_b = zeros(3)
        deform_vjp!(g_c4_a, pipe4, alpha, [X_bar])
        deform_vjp!(g_c4_b, pipe4, alpha, [X_bar])
        @test g_c4_a == g_c4_b
        @test norm(g_c4_a - g_full) < 1.0e-13

        # Dimension mismatch validation guard.
        @test_throws ArgumentError deform!([zeros(3, 2)], pipe1, alpha)
    end

    @testset "Heterogeneous Multi-Zone Pipeline Sharing Global Design Vector" begin
        sym_r1 = RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), 4)
        zr = _make_pipeline_zone(4, 4, 0.0, sym_r1, 40; n_chunks = 2)
        zs = _make_pipeline_zone(4, 4, 1.5, NoSymmetry{3}(), 40; n_chunks = 2)

        function multi_surf_map!(X_surfs, alpha)
            for (zi, xs) in enumerate(X_surfs)
                sgn = zi == 1 ? 1.0 : -0.7
                @inbounds for j in axes(xs, 2)
                    xs[1, j] += alpha[1] * 0.03 * sgn
                    xs[2, j] += alpha[2] * 0.025 * (1.0 + 0.2 * xs[1, j])
                    xs[3, j] += alpha[3] * 0.02 * sgn * xs[2, j]
                end
            end
            return nothing
        end

        pipe = DeformationPipeline(multi_surf_map!, (zr, zs); method = :tree, threaded = true)
        Xv_id = [similar(zr.X_vol0), similar(zs.X_vol0)]
        deform!(Xv_id, pipe, zeros(3))
        @test maximum(abs, Xv_id[1] - zr.X_vol0) < 1.0e-15
        @test maximum(abs, Xv_id[2] - zs.X_vol0) < 1.0e-15

        alpha = [0.2, -0.15, 0.28]
        d_alpha = [0.6, 0.8, -0.5]
        Xb = [
            [0.2 * cos(0.2 * j) + 0.04 * d for d in 1:3, j in 1:size(zr.X_vol0, 2)],
            [0.15 * sin(0.3 * j) - 0.03 * d for d in 1:3, j in 1:size(zs.X_vol0, 2)]
        ]
        dX_jvp = [zeros(size(zr.X_vol0)), zeros(size(zs.X_vol0))]
        deform_jvp!(dX_jvp, pipe, alpha, d_alpha)

        g_full = zeros(3)
        deform_vjp!(g_full, pipe, alpha, Xb)
        lhs = dot(dX_jvp[1], Xb[1]) + dot(dX_jvp[2], Xb[2])
        rhs = dot(g_full, d_alpha)
        @test abs(lhs - rhs) / max(abs(lhs), 1.0) < 1.0e-13

        Xs_bar = [zeros(size(zr.X_surf0)), zeros(size(zs.X_surf0))]
        g_split = zeros(3)
        volume_vjp!(Xs_bar, pipe, alpha, Xb)
        surface_vjp!(g_split, pipe, alpha, Xs_bar)
        @test norm(g_split - g_full) < 1.0e-13
    end
end
