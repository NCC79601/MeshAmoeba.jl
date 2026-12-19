using Test
using LinearAlgebra: I, dot, norm
using StaticArrays: SMatrix, SVector
using Enzyme
using MeshAmoeba

function _adj_test_scene_3d(; n_surf = 16, n_vol = 80, mode = :area_weighted, tol = 1e-2,
        sym = NoSymmetry{3}(), include_coincident = false, n_chunks = 0)
    xs0 = Matrix{Float64}(undef, 3, n_surf)
    area0 = Vector{Float64}(undef, n_surf)
    for i in 1:n_surf
        t = (i - 1) / max(n_surf - 1, 1)
        xs0[1, i] = 0.05 + 0.85 * t
        xs0[2, i] = 0.15 + 0.30 * sin(2 * pi * t)
        xs0[3, i] = 0.20 + 0.25 * cos(pi * t)
        area0[i] = 0.5 + 0.7 * (i % 3 == 0 ? 1.5 : 0.6)
    end
    xv0 = Matrix{Float64}(undef, 3, n_vol)
    for v in 1:n_vol
        xv0[1, v] = 0.02 + 0.95 * ((v * 37) % n_vol) / n_vol
        xv0[2, v] = -0.20 + 0.90 * ((v * 53) % n_vol) / n_vol
        xv0[3, v] = -0.15 + 0.85 * ((v * 29) % n_vol) / n_vol
    end
    # Map all surface nodes to distinct volume nodes (bypass check)
    s2v = collect(1:n_surf)
    for (s, v) in enumerate(s2v)
        xv0[:, v] .= xs0[:, s]
    end
    if include_coincident
        # Volume node n_surf + 1 coincides with surface node 7 without being bypassed!
        xv0[:, n_surf + 1] .= xs0[:, 7]
    end
    opts = IDWarpOptions{Float64}(3.0, 5.0, 0.25, 1.0, 4, tol, mode, :procrustes, n_chunks)
    topo = build_idwarp_topology(xs0, area0, s2v, n_vol; options = opts, symmetry = sym)
    return xs0, xv0, topo
end

function _adj_test_scene_2d(; mode = :area_weighted, tol = 1e-2,
        sym = NoSymmetry{2}())
    n_surf, n_vol = 12, 64
    xs0 = [0.1 + 0.8 * (i - 1) / (n_surf - 1) for _ in 1:1, i in 1:n_surf]
    xs0 = vcat(xs0, [0.2 + 0.2 * sin(2 * pi * (i - 1) / n_surf) for _ in 1:1, i in 1:n_surf])
    area0 = [0.4 + 0.3 * (i % 4) for i in 1:n_surf]
    xv0 = Matrix{Float64}(undef, 2, n_vol)
    for v in 1:n_vol
        xv0[1, v] = 0.0 + 1.0 * ((v * 17) % n_vol) / n_vol
        xv0[2, v] = -0.2 + 0.8 * ((v * 31) % n_vol) / n_vol
    end
    s2v = collect(1:n_surf)
    for s in 1:n_surf
        xv0[:, s] .= xs0[:, s]
    end
    opts = IDWarpOptions{Float64}(3.0, 5.0, 0.25, 1.0, 3, tol, mode, :procrustes, 0)
    topo = build_idwarp_topology(xs0, area0, s2v, n_vol; options = opts, symmetry = sym)
    return xs0, xv0, topo
end

function _check_tree_ad(xs0, xv0, topo; threaded = false, n_chunks = 0)
    Dim = size(xs0, 1)
    D2 = Dim * Dim
    ns = size(xs0, 2)
    nt = n_tree_nodes(topo.tree)
    nv = size(xv0, 2)
    X_surf = xs0 .+ 0.03 .* reshape([sin(0.8 * i) for i in eachindex(xs0)], size(xs0))
    dX_surf = 0.05 .* reshape([cos(1.1 * i) for i in eachindex(xs0)], size(xs0))
    M_s = [SMatrix{Dim, Dim, Float64, D2}(I) +
           0.04 .* SMatrix{Dim, Dim, Float64, D2}(ntuple(k -> sin(0.5 * (i + k)), D2))
           for i in 1:ns]
    b_s = [0.02 .* SVector{Dim, Float64}(ntuple(k -> cos(0.7 * (i + k)), Dim))
           for i in 1:ns]
    dM_s = [0.05 .* SMatrix{Dim, Dim, Float64, D2}(ntuple(k -> cos(0.6 * (i + k)), D2))
            for i in 1:ns]
    db_s = [0.05 .* SVector{Dim, Float64}(ntuple(k -> sin(0.9 * (i + k)), Dim))
            for i in 1:ns]
    W = reshape([sin(0.4 * i) for i in 1:(Dim * nv)], Dim, nv)

    function obj(X_out, M_t, b_t, X_s, M_si, b_si, X_v0, t, thr, nc, w)
        pushup_condensed_tree!(M_t, b_t, M_si, b_si, t)
        eval_idwarp_tree!(X_out, X_v0, X_s, M_si, b_si, M_t, b_t, t;
            threaded = thr, n_chunks = nc)
        return dot(X_out, w)
    end

    Mt_f, bt_f = fill(zero(M_s[1]), nt), fill(zero(b_s[1]), nt)
    dMt_f, dbt_f = zero(Mt_f), zero(bt_f)
    fwd = Enzyme.autodiff(
        Forward, obj,
        Duplicated(zeros(Dim, nv), zeros(Dim, nv)),
        Duplicated(Mt_f, dMt_f), Duplicated(bt_f, dbt_f),
        Duplicated(X_surf, dX_surf), Duplicated(M_s, dM_s), Duplicated(b_s, db_s),
        Const(xv0), Const(topo), Const(threaded), Const(n_chunks), Const(W)
    )[1]

    Mt_r, bt_r = fill(zero(M_s[1]), nt), fill(zero(b_s[1]), nt)
    gMt_r, gbt_r = zero(Mt_r), zero(bt_r)
    gXs = zeros(size(X_surf))
    gMs, gbs = zero(M_s), zero(b_s)
    Enzyme.autodiff(
        Reverse, obj, Active,
        Duplicated(zeros(Dim, nv), zeros(Dim, nv)),
        Duplicated(Mt_r, gMt_r), Duplicated(bt_r, gbt_r),
        Duplicated(X_surf, gXs), Duplicated(M_s, gMs), Duplicated(b_s, gbs),
        Const(xv0), Const(topo), Const(threaded), Const(n_chunks), Const(W)
    )
    rev = sum(dot(gMs[i], dM_s[i]) + dot(gbs[i], db_s[i]) for i in 1:ns) + dot(gXs, dX_surf)

    h = 1e-4
    eval_p = sgn -> obj(
        zeros(Dim, nv), fill(zero(M_s[1]), nt), fill(zero(b_s[1]), nt),
        X_surf .+ (sgn * h) .* dX_surf,
        M_s .+ (sgn * h) .* dM_s, b_s .+ (sgn * h) .* db_s,
        xv0, topo, threaded, n_chunks, W
    )
    fd4 = (-eval_p(2) + 8 * eval_p(1) - 8 * eval_p(-1) + eval_p(-2)) / (12h)
    return (fwd = fwd, rev = rev, fd4 = fd4, gXs = gXs, gMs = gMs, gbs = gbs,
        gMt_left = gMt_r, gbt_left = gbt_r)
end

@testset "Tapeless IDWarp Reverse-Mode Adjoint (EnzymeRules)" begin
    @testset "pushup/pushdown Exact Adjoint & ReverseWithPrimal" begin
        for mode in (:area_weighted, :unweighted)
            xs0, _, topo = _adj_test_scene_3d(; mode = mode, tol = 1e-2)
            ns, nt = size(xs0, 2), n_tree_nodes(topo.tree)
            M_s = [SMatrix{3, 3, Float64, 9}(ntuple(k -> sin(0.3 * (i + k)), 9))
                   for i in 1:ns]
            b_s = [SVector{3, Float64}(ntuple(k -> cos(0.5 * (i + k)), 3)) for i in 1:ns]
            dM_t = [SMatrix{3, 3, Float64, 9}(ntuple(k -> cos(0.4 * (i + k)), 9))
                    for i in 1:nt]
            db_t = [SVector{3, Float64}(ntuple(k -> sin(0.6 * (i + k)), 3)) for i in 1:nt]

            M_t, b_t = fill(zero(M_s[1]), nt), fill(zero(b_s[1]), nt)
            pushup_condensed_tree!(M_t, b_t, M_s, b_s, topo)
            lhs = sum(dot(M_t[i], dM_t[i]) + dot(b_t[i], db_t[i]) for i in 1:nt)

            gM_s, gb_s = zero(M_s), zero(b_s)
            pushdown_condensed_tree!(gM_s, gb_s, copy(dM_t), copy(db_t), topo)
            rhs = sum(dot(gM_s[i], M_s[i]) + dot(gb_s[i], b_s[i]) for i in 1:ns)
            @test abs(lhs - rhs) < 1e-13

            f_pu = (mt, bt, ms, bs, t, wm, wb) -> begin
                pushup_condensed_tree!(mt, bt, ms, bs, t)
                acc = 0.0
                @inbounds for i in eachindex(mt)
                    acc += dot(mt[i], wm[i]) + dot(bt[i], wb[i])
                end
                return acc
            end
            rp = Enzyme.autodiff(
                ReverseWithPrimal, f_pu, Active,
                Duplicated(zero(M_t), zero(M_t)), Duplicated(zero(b_t), zero(b_t)),
                Duplicated(M_s, zero(M_s)), Duplicated(b_s, zero(b_s)),
                Const(topo), Const(dM_t), Const(db_t)
            )
            @test abs(rp[2] - lhs) < 1e-13

            # Partial-Const Forward & Reverse checks with pre-seeded stale dM_tree / db_tree.
            dM_s_dir = [SMatrix{3, 3, Float64, 9}(ntuple(k -> sin(0.7 * i + k), 9))
                        for i in 1:ns]
            db_s_dir = [SVector{3, Float64}(ntuple(k -> cos(0.8 * i + k), 3))
                        for i in 1:ns]
            dM_t_ref = zero(M_t)
            db_t_ref = zero(b_t)
            pushup_condensed_tree!(dM_t_ref, db_t_ref, dM_s_dir, db_s_dir, topo)

            dM_t_stale = fill(SMatrix{3, 3, Float64, 9}(ntuple(_ -> 9.0, 9)), nt)
            db_t_stale = fill(SVector(7.0, -5.0, 3.0), nt)
            dM_t_m = copy(dM_t_stale)
            db_t_m = copy(db_t_stale)
            Enzyme.autodiff(
                Forward, pushup_condensed_tree!,
                Duplicated(zero(M_t), dM_t_m), Duplicated(zero(b_t), db_t_m),
                Duplicated(M_s, dM_s_dir), Const(b_s), Const(topo)
            )
            @test all(iszero, db_t_m)
            @test maximum(i -> norm(dM_t_m[i] - dM_t_ref[i]), 1:nt) < 1e-13

            # Reverse with Const(M_surf) and pre-seeded non-zero dM_tree must zero dM_tree.
            dM_t_rev = copy(dM_t_stale)
            db_t_rev = copy(db_t)
            gb_s_only = zero(b_s)
            Enzyme.autodiff(
                Reverse, pushup_condensed_tree!,
                Duplicated(zero(M_t), dM_t_rev), Duplicated(zero(b_t), db_t_rev),
                Const(M_s), Duplicated(b_s, gb_s_only), Const(topo)
            )
            @test all(iszero, dM_t_rev)
            @test all(iszero, db_t_rev)
            @test abs(dot(gb_s_only, db_s_dir) -
                      sum(dot(db_t[i], db_t_ref[i]) for i in 1:nt)) < 1e-13
        end
    end

    @testset "All 5 Symmetry Groups, Dim 2/3, Modes, Coincidence & Tol" begin
        sym_rot = RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(1.0, 0.0, 0.0), 4)
        sym_tr3 = TranslationalPeriodicity(SVector(0.0, 1.4, 0.0); window_periods = 2)
        sym_z2 = PlanarReflectionSymmetry(SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0))
        sym_z22 = PlanarReflectionSymmetry(
            [SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0)],
            [SVector(0.0, 1.0, 0.0), SVector(0.0, 0.0, 1.0)]
        )
        sym_comp = CompositeSymmetryGroup(sym_rot, sym_z2)

        for (label, sym, mode, tol, coinc) in (
            ("NoSym aw tol=1e-2", NoSymmetry{3}(), :area_weighted, 1e-2, false),
            ("NoSym uw tol=1e-2", NoSymmetry{3}(), :unweighted, 1e-2, false),
            ("NoSym aw tol=0.0", NoSymmetry{3}(), :area_weighted, 0.0, false),
            ("NoSym coincident", NoSymmetry{3}(), :area_weighted, 1e-2, true),
            ("Rot4 aw", sym_rot, :area_weighted, 1e-2, false),
            ("Trans3 aw", sym_tr3, :area_weighted, 1e-2, false),
            ("Z2 aw", sym_z2, :area_weighted, 1e-2, false),
            ("Z2^2 aw", sym_z22, :area_weighted, 1e-2, false),
            ("Composite non-commuting aw", sym_comp, :area_weighted, 1e-2, false)
        )
            xs0, xv0, topo = _adj_test_scene_3d(; mode = mode, tol = tol, sym = sym,
                include_coincident = coinc)
            r = _check_tree_ad(xs0, xv0, topo)
            @test abs(r.fwd - r.rev) < 1e-13
            @test abs(r.fwd - r.fd4) < 1e-10
            @test all(iszero, r.gMt_left)
            @test all(iszero, r.gbt_left)
        end

        # Dim = 2 coverage (NoSymmetry & TranslationalPeriodicity)
        for sym2 in (NoSymmetry{2}(), TranslationalPeriodicity(SVector(0.0, 1.2); window_periods = 2))
            xs2, xv2, topo2 = _adj_test_scene_2d(; sym = sym2)
            r2 = _check_tree_ad(xs2, xv2, topo2)
            @test abs(r2.fwd - r2.rev) < 1e-13
            @test abs(r2.fwd - r2.fd4) < 1e-10
        end
    end

    @testset "Const X_surf & End-to-End deform_volume_idwarp! AD" begin
        # 3x3 flat quad cap with volume cloud
        xs0 = zeros(3, 9)
        idx = 0
        for j in 0:2, i in 0:2

            idx += 1
            xs0[:, idx] .= (0.5 * i, 0.5 * j, 0.0)
        end
        quads = [1 2 4 5; 2 3 5 6; 5 6 8 9; 4 5 7 8]
        tris = zeros(Int, 3, 0)
        area0 = fill(0.25, 9)
        xv0 = hcat(xs0,
            [0.1 + 0.1 * i for _ in 1:1, i in 1:16] |>
            x -> vcat(x, [0.2 + 0.05 * i for _ in 1:1, i in 1:16],
                [0.3 + 0.08 * i for _ in 1:1, i in 1:16]))
        opts = IDWarpOptions{Float64}(
            3.0, 5.0, 0.25, 1.0, 3, 1e-2, :area_weighted, :procrustes, 0)
        topo = build_idwarp_topology(xs0, area0, collect(1:9), size(xv0, 2); options = opts)
        conn = build_rotation_connectivity(xs0, tris, quads)
        X_surf = xs0 .+ 0.02 .* reshape([sin(i) for i in 1:27], 3, 9)
        dX_surf = 0.04 .* reshape([cos(0.9 * i) for i in 1:27], 3, 9)
        W = reshape([sin(0.5 * i) for i in 1:length(xv0)], size(xv0))

        function e2e(X_out, X_s, t, c, ext, st, w)
            deform_volume_idwarp!(
                X_out, xv0, X_s, t, c, ext, st; method = :tree, threaded = false)
            return dot(X_out, w)
        end

        for ext in (ProcrustesRotationExtractor(), RodriguesRotationExtractor())
            st_f, dst_f = IDWarpActiveState(topo), zero_active_state(topo)
            fwd = Enzyme.autodiff(
                Forward, e2e,
                Duplicated(zeros(size(xv0)), zeros(size(xv0))),
                Duplicated(X_surf, dX_surf),
                Const(topo), Const(conn), Const(ext), Duplicated(st_f, dst_f), Const(W)
            )[1]
            st_r, dst_r = IDWarpActiveState(topo), zero_active_state(topo)
            gXs = zeros(size(X_surf))
            Enzyme.autodiff(
                Reverse, e2e, Active,
                Duplicated(zeros(size(xv0)), zeros(size(xv0))),
                Duplicated(X_surf, gXs),
                Const(topo), Const(conn), Const(ext), Duplicated(st_r, dst_r), Const(W)
            )
            h = 1e-4
            fd4 = (
                -e2e(zeros(size(xv0)), X_surf .+ (2h) .* dX_surf,
                topo, conn, ext, IDWarpActiveState(topo), W) +
                8 * e2e(zeros(size(xv0)), X_surf .+ h .* dX_surf,
                topo, conn, ext, IDWarpActiveState(topo), W) -
                8 * e2e(zeros(size(xv0)), X_surf .- h .* dX_surf,
                topo, conn, ext, IDWarpActiveState(topo), W) +
                e2e(zeros(size(xv0)), X_surf .- (2h) .* dX_surf,
                topo, conn, ext, IDWarpActiveState(topo), W)
            ) / (12h)
            @test abs(fwd - dot(gXs, dX_surf)) < 1e-12
            @test abs(fwd - fd4) < 1e-10
        end
    end

    @testset "Deterministic Multithreaded Reverse (n_chunks = 4)" begin
        xs0, xv0, topo = _adj_test_scene_3d(; n_surf = 24, n_vol = 200, n_chunks = 4)
        r_st = _check_tree_ad(xs0, xv0, topo; threaded = false, n_chunks = 1)
        r_mt1 = _check_tree_ad(xs0, xv0, topo; threaded = true, n_chunks = 4)
        r_mt2 = _check_tree_ad(xs0, xv0, topo; threaded = true, n_chunks = 4)
        # Bit-exact repeatability across threaded runs
        @test maximum(abs, r_mt1.gXs - r_mt2.gXs) == 0.0
        @test maximum(norm(r_mt1.gMs[i] - r_mt2.gMs[i]) for i in eachindex(r_mt1.gMs)) ==
              0.0
        @test maximum(norm(r_mt1.gbs[i] - r_mt2.gbs[i]) for i in eachindex(r_mt1.gbs)) ==
              0.0
        # Matches serial to machine epsilon
        @test abs(r_mt1.rev - r_st.rev) < 1e-13
        @test maximum(norm(r_mt1.gMs[i] - r_st.gMs[i]) for i in eachindex(r_mt1.gMs)) <
              1e-13
        @test maximum(norm(r_mt1.gbs[i] - r_st.gbs[i]) for i in eachindex(r_mt1.gbs)) <
              1e-13
    end
end
