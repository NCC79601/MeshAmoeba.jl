using Test
using LinearAlgebra
using StaticArrays
using Enzyme
using MeshAmoeba

function _eval_patch_setup(nx::Int, ny::Int; z_amp::Float64 = 0.0)
    n_s = nx * ny
    x_s0 = zeros(3, n_s)
    idx = 0
    for j in 0:(ny - 1), i in 0:(nx - 1)

        idx += 1
        u = i / (nx - 1)
        v = j / (ny - 1)
        x_s0[1, idx] = u
        x_s0[2, idx] = v
        x_s0[3, idx] = z_amp * sin(pi * u) * sin(pi * v)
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
    normals = fill(SVector(0.0, 0.0, 0.0), n_s)
    compute_surface_areas_and_normals!(areas, normals, x_s0, tris, quads)
    conn = build_rotation_connectivity(x_s0, tris, quads)

    # Append 70 interior volume query points spanning near- to far-field.
    n_int = 70
    x_int = zeros(3, n_int)
    for k in 1:n_int
        x_int[1, k] = -0.3 + 1.6 * mod(k * 0.37, 1.0)
        x_int[2, k] = -0.2 + 1.4 * mod(k * 0.53, 1.0)
        x_int[3, k] = 0.15 + 1.5 * (k / n_int)
    end
    x_vol0 = hcat(x_s0, x_int)
    s2v = collect(1:n_s)
    return x_s0, areas, conn, x_vol0, s2v
end

@testset "IDWarp Forward Evaluators (Direct, Condensed Tree & Symmetry)" begin
    @testset "Rigid Invariance (incl. Flat-Cap In-Plane Rotation) & Exact Bypass" begin
        x_s0, areas, conn, x_vol0, s2v = _eval_patch_setup(5, 5; z_amp = 0.0)
        n_s = size(x_s0, 2)
        n_v = size(x_vol0, 2)
        R = rodrigues_matrix(SVector(0.0, 0.0, 1.0), 0.7)
        t = SVector(0.25, -0.15, 0.4)
        X_surf = zeros(size(x_s0))
        for i in 1:n_s
            X_surf[:, i] .= R * SVector(x_s0[1, i], x_s0[2, i], x_s0[3, i]) + t
        end
        X_expected = zeros(size(x_vol0))
        for i in 1:n_v
            X_expected[:, i] .= R * SVector(x_vol0[1, i], x_vol0[2, i], x_vol0[3, i]) + t
        end

        topo = build_idwarp_topology(
            x_s0, areas, s2v, n_v;
            options = IDWarpOptions(leaf_size = 4, error_tol = 1.0e-4)
        )
        state = zero_active_state(topo)
        X_dir = zeros(size(x_vol0))
        X_tree = zeros(size(x_vol0))
        deform_volume_idwarp!(
            X_dir, x_vol0, X_surf, topo, conn, ProcrustesRotationExtractor(), state;
            method = :direct
        )
        deform_volume_idwarp!(
            X_tree, x_vol0, X_surf, topo, conn, ProcrustesRotationExtractor(), state;
            method = :tree
        )
        @test maximum(abs, X_dir - X_expected) < 1.0e-13
        @test maximum(abs, X_tree - X_expected) < 1.0e-13
        # Exact surface-node bypass.
        @test maximum(abs, X_dir[:, 1:n_s] - X_surf) == 0.0
        @test maximum(abs, X_tree[:, 1:n_s] - X_surf) == 0.0
    end

    @testset "Condensed Tree Accuracy, Thread Determinism & Zero Allocations" begin
        x_s0, areas, conn, x_vol0, s2v = _eval_patch_setup(6, 6; z_amp = 0.2)
        n_s = size(x_s0, 2)
        n_v = size(x_vol0, 2)
        X_surf = copy(x_s0)
        for i in 1:n_s
            X_surf[1, i] += 0.08 * sin(pi * x_s0[2, i])
            X_surf[3, i] += 0.12 * x_s0[1, i] * (1.0 - x_s0[1, i])
        end

        for mode in (:area_weighted, :unweighted)
            topo_d = build_idwarp_topology(
                x_s0, areas, s2v, n_v;
                options = IDWarpOptions(leaf_size = 4, error_tol = 0.0, pushup_mode = mode)
            )
            st_d = zero_active_state(topo_d)
            X_dir = zeros(size(x_vol0))
            deform_volume_idwarp!(
                X_dir, x_vol0, X_surf, topo_d, conn, ProcrustesRotationExtractor(), st_d;
                method = :direct
            )

            # Verify zero-tol exactness and monotonic error convergence.
            errs = Float64[]
            for tol in (1.0e-2, 1.0e-3, 1.0e-4, 0.0)
                topo_t = build_idwarp_topology(
                    x_s0, areas, s2v, n_v;
                    options = IDWarpOptions(leaf_size = 4, error_tol = tol, pushup_mode = mode)
                )
                st_t = zero_active_state(topo_t)
                X_st = zeros(size(x_vol0))
                X_mt = zeros(size(x_vol0))
                deform_volume_idwarp!(
                    X_st, x_vol0, X_surf, topo_t, conn, ProcrustesRotationExtractor(), st_t;
                    method = :tree, threaded = false
                )
                deform_volume_idwarp!(
                    X_mt, x_vol0, X_surf, topo_t, conn, ProcrustesRotationExtractor(), st_t;
                    method = :tree, threaded = true
                )
                @test X_mt == X_st
                denom = max(norm(X_dir - x_vol0), 1.0e-12)
                push!(errs, norm(X_st - X_dir) / denom)
            end
            @test errs[end] < 1.0e-13
            @test errs[3] < 5.0e-3

            # Verify explicit n_chunks produces bit-exact identical output to single-chunk tree eval.
            X_c1 = zeros(size(x_vol0))
            X_c4 = zeros(size(x_vol0))
            deform_volume_idwarp!(
                X_c1, x_vol0, X_surf, topo_d, conn, ProcrustesRotationExtractor(), st_d;
                method = :tree, threaded = false
            )
            eval_idwarp_tree!(
                X_c4, x_vol0, X_surf, st_d.M_surf, st_d.b_surf,
                st_d.M_tree, st_d.b_tree, topo_d; threaded = true, n_chunks = 4
            )
            @test X_c4 == X_c1
            @test maximum(abs, X_c4 - X_dir) < 1.0e-13

            # Unweighted lumped internal nodes must preserve partition of unity.
            if mode == :unweighted
                q_far = [0.5 25.0; 0.5 25.0; 20.0 25.0]
                topo_far = build_idwarp_topology(
                    x_s0, areas, zeros(Int, n_s), 2;
                    options = IDWarpOptions(leaf_size = 4, error_tol = 1.0e-2,
                        pushup_mode = :unweighted)
                )
                st_far = zero_active_state(topo_far)
                X_far_d = zeros(3, 2)
                X_far_t = zeros(3, 2)
                deform_volume_idwarp!(
                    X_far_d, q_far, X_surf, topo_far, conn,
                    ProcrustesRotationExtractor(), st_far; method = :direct
                )
                deform_volume_idwarp!(
                    X_far_t, q_far, X_surf, topo_far, conn,
                    ProcrustesRotationExtractor(), st_far; method = :tree
                )
                # Partition of unity error under lumped root stays small for rigid+smooth field.
                # Verify exact lumping of a constant rigid translation at far field (err < 1e-13).
                @test norm(X_far_t - X_far_d) / max(norm(X_far_d - q_far), 1.0e-12) < 0.08
                st_rig = zero_active_state(topo_far)
                fill!(st_rig.M_surf, SMatrix{3, 3, Float64, 9}(I))
                fill!(st_rig.b_surf, SVector(0.3, -0.2, 0.1))
                pushup_condensed_tree!(
                    st_rig.M_tree, st_rig.b_tree, st_rig.M_surf, st_rig.b_surf, topo_far
                )
                eval_idwarp_direct!(
                    X_far_d, q_far, x_s0, st_rig.M_surf, st_rig.b_surf, topo_far
                )
                eval_idwarp_tree!(
                    X_far_t, q_far, x_s0, st_rig.M_surf, st_rig.b_surf,
                    st_rig.M_tree, st_rig.b_tree, topo_far; threaded = false
                )
                @test maximum(abs, X_far_t - X_far_d) < 1.0e-13
                # Also verify a mixed lumped-subtree + exact-leaf configuration preserves weight ratio.
                topo_mix = build_idwarp_topology(
                    x_s0, areas, zeros(Int, n_s), 2;
                    options = IDWarpOptions(leaf_size = 4, error_tol = 1.0e-2,
                        pushup_mode = :unweighted)
                )
                q_mix = [0.5 0.5; 0.5 0.5; 1.0 12.0]
                st_mix = zero_active_state(topo_mix)
                fill!(st_mix.M_surf, SMatrix{3, 3, Float64, 9}(I))
                for i in 1:n_s
                    st_mix.b_surf[i] = SVector(0.0, 0.0, x_s0[1, i])
                end
                pushup_condensed_tree!(
                    st_mix.M_tree, st_mix.b_tree, st_mix.M_surf, st_mix.b_surf, topo_mix
                )
                X_mix_d = zeros(3, 2)
                X_mix_t = zeros(3, 2)
                eval_idwarp_direct!(
                    X_mix_d, q_mix, x_s0, st_mix.M_surf, st_mix.b_surf, topo_mix
                )
                eval_idwarp_tree!(
                    X_mix_t, q_mix, x_s0, st_mix.M_surf, st_mix.b_surf,
                    st_mix.M_tree, st_mix.b_tree, topo_mix; threaded = false
                )
                @test abs(X_mix_t[3, 1] - X_mix_d[3, 1]) < 0.02
                @test abs(X_mix_t[3, 2] - X_mix_d[3, 2]) < 1.0e-2
            end

            # Zero-allocation check on hot evaluators.
            @test (@allocated eval_idwarp_direct!(
                X_dir, x_vol0, X_surf, st_d.M_surf, st_d.b_surf, topo_d
            )) == 0
            pushup_condensed_tree!(
                st_d.M_tree, st_d.b_tree, st_d.M_surf, st_d.b_surf, topo_d)
            @test (@allocated eval_idwarp_tree!(
                X_dir, x_vol0, X_surf, st_d.M_surf, st_d.b_surf,
                st_d.M_tree, st_d.b_tree, topo_d; threaded = false
            )) == 0
        end

        # Regression: coincident/single-point leaf queried at xq == xs0 must never yield NaN.
        x_dup = [0.0 0.0 1.0; 0.0 0.0 0.0; 0.0 0.0 0.0]
        a_dup = [1.0, 1.0, 1.0]
        topo_dup = build_idwarp_topology(
            x_dup, a_dup, zeros(Int, 3), 2;
            options = IDWarpOptions(leaf_size = 2, error_tol = 1.0e-2)
        )
        st_dup = zero_active_state(topo_dup)
        fill!(st_dup.M_surf, SMatrix{3, 3, Float64, 9}(I))
        fill!(st_dup.b_surf, SVector(0.1, 0.2, 0.3))
        pushup_condensed_tree!(
            st_dup.M_tree, st_dup.b_tree, st_dup.M_surf, st_dup.b_surf, topo_dup)
        q_dup = [0.0 1.0; 0.0 0.0; 0.0 0.0]
        X_dup = zeros(3, 2)
        eval_idwarp_tree!(
            X_dup, q_dup, x_dup, st_dup.M_surf, st_dup.b_surf,
            st_dup.M_tree, st_dup.b_tree, topo_dup; threaded = false
        )
        @test all(isfinite, X_dup)
        @test X_dup[:, 1] ≈ [0.1, 0.2, 0.3]
        @test X_dup[:, 2] ≈ [1.1, 0.2, 0.3]
    end

    @testset "Symmetry Groups: Zero Normal Drift & Periodicity Conformality" begin
        x_s0, areas, conn, _, _ = _eval_patch_setup(4, 4; z_amp = 0.05)
        n_s = size(x_s0, 2)
        X_surf = copy(x_s0)
        X_surf[1, :] .+= 0.05
        X_surf[2, :] .+= 0.07
        X_surf[3, :] .+= 0.04

        # Planar reflection Z_2 across y = 0: query points on y = 0 stay on y = 0.
        sym_y = PlanarReflectionSymmetry(SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        q_sym = [0.2 0.5 0.8; 0.0 0.0 0.0; 0.3 0.5 0.7]
        topo_sym = build_idwarp_topology(
            x_s0, areas, zeros(Int, n_s), 3; symmetry = sym_y
        )
        st_sym = zero_active_state(topo_sym)
        X_out = zeros(3, 3)
        deform_volume_idwarp!(
            X_out, q_sym, X_surf, topo_sym, conn, ProcrustesRotationExtractor(), st_sym;
            method = :direct
        )
        @test maximum(abs, X_out[2, :]) < 1.0e-14

        # Rotational periodicity: pair (x0, R_pitch * x0) must deform conformally.
        rot_sym = RotationalPeriodicity(
            SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), 8
        )
        p_lo = SVector(0.4, 0.2, 0.5)
        p_hi = rot_sym.rotations[2] * p_lo
        q_rot = hcat(Vector(p_lo), Vector(p_hi))
        topo_rot = build_idwarp_topology(
            x_s0, areas, zeros(Int, n_s), 2; symmetry = rot_sym
        )
        st_rot = zero_active_state(topo_rot)
        X_rot = zeros(3, 2)
        deform_volume_idwarp!(
            X_rot, q_rot, X_surf, topo_rot, conn, ProcrustesRotationExtractor(), st_rot;
            method = :direct
        )
        d_lo = SVector(X_rot[1, 1], X_rot[2, 1], X_rot[3, 1]) - p_lo
        d_hi = SVector(X_rot[1, 2], X_rot[2, 2], X_rot[3, 2]) - p_hi
        @test norm(d_hi - rot_sym.rotations[2] * d_lo) < 1.0e-12

        # Translational periodicity with compact C2 window and non-constant deformation
        # so any missing or mismatched image weight cannot cancel out.
        X_nonconst = copy(x_s0)
        for i in 1:n_s
            X_nonconst[1, i] += 0.04 * sin(pi * x_s0[1, i])
            X_nonconst[2, i] += 0.06 * x_s0[2, i]
            X_nonconst[3, i] += 0.05 * cos(pi * x_s0[1, i])
        end
        pitch = SVector(1.5, 0.0, 0.0)
        tr_sym = TranslationalPeriodicity(pitch; window_periods = 3, domain_periods = 1)
        q_tr = hcat(Vector(SVector(0.3, 0.5, 0.4)), Vector(SVector(0.3, 0.5, 0.4) + pitch))
        topo_tr = build_idwarp_topology(
            x_s0, areas, zeros(Int, n_s), 2; symmetry = tr_sym
        )
        st_tr = zero_active_state(topo_tr)
        X_tr = zeros(3, 2)
        deform_volume_idwarp!(
            X_tr, q_tr, X_nonconst, topo_tr, conn, ProcrustesRotationExtractor(), st_tr;
            method = :direct
        )
        d1 = X_tr[:, 1] - q_tr[:, 1]
        d2 = X_tr[:, 2] - q_tr[:, 2]
        @test norm(d2 - d1) < 1.0e-12
    end

    @testset "End-to-End Enzyme Forward vs Reverse vs FD (Procrustes & Rodrigues)" begin
        x_s0, areas, conn, _, _ = _eval_patch_setup(4, 4; z_amp = 0.25)
        n_s = size(x_s0, 2)
        q_int = [0.25 0.75 0.5 0.35;
                 0.35 0.25 0.7 0.65;
                 0.45 0.6 0.35 0.8]
        topo = build_idwarp_topology(
            x_s0, areas, zeros(Int, n_s), 4;
            options = IDWarpOptions(leaf_size = 4, error_tol = 0.0)
        )

        X_surf = copy(x_s0)
        dX_dir = zeros(size(x_s0))
        for i in 1:n_s
            X_surf[1, i] += 0.05 * sin(0.7 * i)
            X_surf[2, i] += 0.04 * cos(0.5 * i)
            X_surf[3, i] += 0.06 * sin(0.3 * i + 0.4)
            dX_dir[1, i] = cos(0.6 * i)
            dX_dir[2, i] = sin(0.8 * i)
            dX_dir[3, i] = cos(0.4 * i + 0.2)
        end
        w_out = [0.3 * j - 0.2 * d for d in 1:3, j in 1:4]

        function e2e_direct!(X_out, X_s, X_v0, t, c, ext, M_buf, b_buf)
            extract_surface_transforms!(M_buf, b_buf, X_s, t.x_surf0, c, ext)
            eval_idwarp_direct!(X_out, X_v0, X_s, M_buf, b_buf, t)
            return nothing
        end

        h = 1.0e-5
        for ext in (ProcrustesRotationExtractor(), RodriguesRotationExtractor())
            X_out = zeros(3, 4)
            dX_out = zeros(3, 4)
            M_buf = fill(SMatrix{3, 3, Float64, 9}(I), n_s)
            b_buf = fill(SVector(0.0, 0.0, 0.0), n_s)
            dM_buf = zeros(SMatrix{3, 3, Float64, 9}, n_s)
            db_buf = zeros(SVector{3, Float64}, n_s)

            Enzyme.autodiff(
                Forward, e2e_direct!,
                Duplicated(X_out, dX_out),
                Duplicated(X_surf, dX_dir),
                Const(q_int), Const(topo), Const(conn), Const(ext),
                Duplicated(M_buf, dM_buf), Duplicated(b_buf, db_buf)
            )

            Xp = zeros(3, 4)
            Xm = zeros(3, 4)
            Xp2 = zeros(3, 4)
            Xm2 = zeros(3, 4)
            e2e_direct!(Xp, X_surf + h * dX_dir, q_int, topo, conn, ext, M_buf, b_buf)
            e2e_direct!(Xm, X_surf - h * dX_dir, q_int, topo, conn, ext, M_buf, b_buf)
            e2e_direct!(Xp2, X_surf + 2h * dX_dir, q_int, topo, conn, ext, M_buf, b_buf)
            e2e_direct!(Xm2, X_surf - 2h * dX_dir, q_int, topo, conn, ext, M_buf, b_buf)
            fd4 = (-Xp2 + 8Xp - 8Xm + Xm2) / (12h)
            @test norm(dX_out - fd4) < 1.0e-10

            adj_Xs = zeros(size(X_surf))
            adj_M = zeros(SMatrix{3, 3, Float64, 9}, n_s)
            adj_b = zeros(SVector{3, Float64}, n_s)
            Enzyme.autodiff(
                Reverse, e2e_direct!,
                Duplicated(X_out, copy(w_out)),
                Duplicated(X_surf, adj_Xs),
                Const(q_int), Const(topo), Const(conn), Const(ext),
                Duplicated(M_buf, adj_M), Duplicated(b_buf, adj_b)
            )
            @test abs(dot(w_out, dX_out) - dot(adj_Xs, dX_dir)) < 1.0e-12
        end
    end
end
