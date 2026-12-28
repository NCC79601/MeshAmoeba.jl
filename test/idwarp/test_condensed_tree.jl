using Test
using LinearAlgebra
using StaticArrays
using Enzyme
using MeshAmoeba

function _make_patch_surface(nx::Int, ny::Int; z_amp::Float64 = 0.0)
    n = nx * ny
    x0 = zeros(3, n)
    idx = 0
    for j in 0:(ny - 1), i in 0:(nx - 1)

        idx += 1
        u = i / (nx - 1)
        v = j / (ny - 1)
        x0[1, idx] = u
        x0[2, idx] = v
        x0[3, idx] = z_amp * sin(pi * u) * sin(pi * v)
    end
    quads = Matrix{Int}(undef, 4, (nx - 1) * (ny - 1))
    qf = 0
    for j in 1:(ny - 1), i in 1:(nx - 1)

        qf += 1
        n1 = i + (j - 1) * nx
        quads[:, qf] .= (n1, n1 + 1, n1 + 1 + nx, n1 + nx)
    end
    tris = Matrix{Int}(undef, 3, 0)
    return x0, tris, quads
end

@testset "IDWarp Condensed Tree & Pushup" begin
    x0, tris, quads = _make_patch_surface(6, 6; z_amp = 0.15)
    n_surf = size(x0, 2)
    areas = zeros(n_surf)
    normals = fill(SVector(0.0, 0.0, 0.0), n_surf)
    compute_surface_areas_and_normals!(areas, normals, x0, tris, quads)
    s2v = collect(1:n_surf)

    @testset "Preorder Topology & Pushup Conservation" begin
        opts_w = IDWarpOptions(leaf_size = 4, error_tol = 1.0e-3, pushup_mode = :area_weighted)
        topo_w = build_idwarp_topology(x0, areas, s2v, n_surf; options = opts_w)
        n_nodes = n_tree_nodes(topo_w.tree)
        @test topo_w.tree_area[1] ≈ sum(areas)
        @test all(isfinite, topo_w.tree_rcut_sq)
        @test all(topo_w.vol_to_surf_idx .== s2v)

        # Constant M, b must push up identically at every tree node.
        M0 = SMatrix{3, 3, Float64, 9}(rodrigues_matrix(SVector(0.0, 0.0, 1.0), 0.3))
        b0 = SVector(0.2, -0.1, 0.05)
        st = zero_active_state(topo_w)
        fill!(st.M_surf, M0)
        fill!(st.b_surf, b0)
        pushup_condensed_tree!(st.M_tree, st.b_tree, st.M_surf, st.b_surf, topo_w)
        @test maximum(nid -> norm(st.M_tree[nid] - M0), 1:n_nodes) < 1.0e-14
        @test maximum(nid -> norm(st.b_tree[nid] - b0), 1:n_nodes) < 1.0e-14
        @test (@allocated pushup_condensed_tree!(
            st.M_tree, st.b_tree, st.M_surf, st.b_surf, topo_w
        )) == 0

        # Zero error_tol must force full exact descent (Inf cutoffs).
        opts_exact = IDWarpOptions(leaf_size = 4, error_tol = 0.0, pushup_mode = :unweighted)
        topo_exact = build_idwarp_topology(x0, areas, s2v, n_surf; options = opts_exact)
        @test all(isinf, topo_exact.tree_rcut_sq)

        st_u = zero_active_state(topo_exact)
        fill!(st_u.M_surf, M0)
        fill!(st_u.b_surf, b0)
        pushup_condensed_tree!(
            st_u.M_tree, st_u.b_tree, st_u.M_surf, st_u.b_surf, topo_exact)
        @test maximum(nid -> norm(st_u.M_tree[nid] - M0), 1:n_nodes) < 1.0e-14
        @test maximum(nid -> norm(st_u.b_tree[nid] - b0), 1:n_nodes) < 1.0e-14
        # Unweighted root average must equal exact arithmetic mean over all leaf nodes.
        @test topo_exact.tree_count[1] == n_surf
        b_rand = [SVector(sin(0.7 * i), cos(0.3 * i), 0.1 * i) for i in 1:n_surf]
        pushup_condensed_tree!(st_u.M_tree, st_u.b_tree, st_u.M_surf, b_rand, topo_exact)
        @test norm(st_u.b_tree[1] - sum(b_rand) / n_surf) < 1.0e-14
    end

    @testset "Pushup Enzyme Forward vs Reverse vs FD" begin
        for mode in (:area_weighted, :unweighted)
            opts = IDWarpOptions(leaf_size = 4, error_tol = 1.0e-3, pushup_mode = mode)
            topo = build_idwarp_topology(x0, areas, s2v, n_surf; options = opts)
            n_nodes = n_tree_nodes(topo.tree)
            M_val = [SMatrix{3, 3, Float64, 9}(
                         ntuple(k -> 0.1 * sin(0.3 * i + k), 9)
                     ) for i in 1:n_surf]
            b_val = [SVector(0.2 * cos(0.5 * i), 0.1 * sin(0.7 * i), -0.15 * i / n_surf)
                     for i in 1:n_surf]
            dM = [SMatrix{3, 3, Float64, 9}(
                      ntuple(k -> cos(0.4 * i + 1.1 * k), 9)
                  ) for i in 1:n_surf]
            db = [SVector(sin(0.2 * i), cos(0.6 * i), 0.3) for i in 1:n_surf]

            Mt = zeros(SMatrix{3, 3, Float64, 9}, n_nodes)
            bt = zeros(SVector{3, Float64}, n_nodes)
            dMt = zeros(SMatrix{3, 3, Float64, 9}, n_nodes)
            dbt = zeros(SVector{3, Float64}, n_nodes)

            Enzyme.autodiff(
                Forward, pushup_condensed_tree!,
                Duplicated(Mt, dMt), Duplicated(bt, dbt),
                Duplicated(M_val, dM), Duplicated(b_val, db),
                Const(topo)
            )

            h = 1.0e-5
            Mtp = similar(Mt)
            btp = similar(bt)
            Mtm = similar(Mt)
            btm = similar(bt)
            pushup_condensed_tree!(Mtp, btp, M_val .+ h .* dM, b_val .+ h .* db, topo)
            pushup_condensed_tree!(Mtm, btm, M_val .- h .* dM, b_val .- h .* db, topo)
            @test maximum(i -> norm(dMt[i] - (Mtp[i] - Mtm[i]) / (2h)), 1:n_nodes) < 1.0e-10
            @test maximum(i -> norm(dbt[i] - (btp[i] - btm[i]) / (2h)), 1:n_nodes) < 1.0e-10

            # Inner-product Forward-vs-Reverse check.
            wM = [SMatrix{3, 3, Float64, 9}(ntuple(k -> 0.2 * i - 0.1 * k, 9))
                  for i in 1:n_nodes]
            wb = [SVector(0.3 * i, -0.2 * i, 0.1) for i in 1:n_nodes]
            adj_M = zeros(SMatrix{3, 3, Float64, 9}, n_surf)
            adj_b = zeros(SVector{3, Float64}, n_surf)
            Enzyme.autodiff(
                Reverse, pushup_condensed_tree!,
                Duplicated(Mt, copy(wM)), Duplicated(bt, copy(wb)),
                Duplicated(M_val, adj_M), Duplicated(b_val, adj_b),
                Const(topo)
            )
            lhs = sum(dot(wM[i], dMt[i]) + dot(wb[i], dbt[i]) for i in 1:n_nodes)
            rhs = sum(dot(adj_M[i], dM[i]) + dot(adj_b[i], db[i]) for i in 1:n_surf)
            @test abs(lhs - rhs) < 1.0e-12
        end
    end

    @testset "Continuous C2 Partition-of-Unity Cutoff" begin
        opts_c2 = IDWarpOptions(leaf_size = 4, error_tol = 0.05)
        topo_c2 = build_idwarp_topology(x0, areas, s2v, n_surf; options = opts_c2)
        opts_ex = IDWarpOptions(leaf_size = 4, error_tol = 0.0)
        topo_ex = build_idwarp_topology(x0, areas, s2v, n_surf; options = opts_ex)

        # Verify smoothstep5 weight guards at degenerate boundaries (0, Inf, exact hit).
        @test MeshAmoeba._idw_tree_lump_weight(0.0, 0.0) == 0.0
        @test MeshAmoeba._idw_tree_lump_weight(1.0, 0.0) == 1.0
        @test MeshAmoeba._idw_tree_lump_weight(1.0, Inf) == 0.0
        @test MeshAmoeba._idw_tree_lump_weight(0.5, 1.0) == 0.0
        @test MeshAmoeba._idw_tree_lump_weight(1.5, 1.0) == 1.0
        @test isapprox(MeshAmoeba._idw_tree_lump_weight(1.25, 1.0), 0.5; atol = 1.0e-14)

        # Pick an internal/leaf node with finite cutoff and build a 0.01 mm line crossing r_c.
        nid_test = findfirst(r -> isfinite(r) && r > 0.0, topo_c2.tree_rcut_sq)
        @test nid_test !== nothing
        c_n = topo_c2.tree_centroid[nid_test]
        r_c = sqrt(topo_c2.tree_rcut_sq[nid_test])
        # Sample 21 points with 1e-5 spacing straddling r_c (both inside and inside shell).
        n_q = 21
        Xq = Matrix{Float64}(undef, 3, n_q)
        for i in 1:n_q
            off = (i - 11) * 1.0e-5
            Xq[1, i] = c_n[1] + r_c + off
            Xq[2, i] = c_n[2]
            Xq[3, i] = c_n[3]
        end
        # Non-uniform surface deformation so lumped != exact moments across the cutoff.
        X_def = copy(x0)
        for i in 1:n_surf
            X_def[1, i] += 0.15 * x0[1, i]^2
            X_def[2, i] -= 0.10 * sin(pi * x0[1, i]) * x0[2, i]
            X_def[3, i] += 0.12 * cos(pi * x0[2, i])
        end
        M_s = [SMatrix{3, 3, Float64, 9}(I) for _ in 1:n_surf]
        b_s = [SVector{3, Float64}(
                   X_def[1, i] - x0[1, i], X_def[2, i] - x0[2, i], X_def[3, i] - x0[3, i]
               ) for i in 1:n_surf]
        n_nd = n_tree_nodes(topo_c2.tree)
        M_t = fill(SMatrix{3, 3, Float64, 9}(I), n_nd)
        b_t = fill(zero(SVector{3, Float64}), n_nd)
        pushup_condensed_tree!(M_t, b_t, M_s, b_s, topo_c2)
        M_te = fill(SMatrix{3, 3, Float64, 9}(I), n_nd)
        b_te = fill(zero(SVector{3, Float64}), n_nd)
        pushup_condensed_tree!(M_te, b_te, M_s, b_s, topo_ex)

        # Helper to clone topology with query-only vol_to_surf_idx.
        function _with_v2s(tp, n_q)
            return IDWarpTopology{3, Float64, typeof(tp.symmetry)}(
                tp.x_surf0, tp.area0, tp.tree, tp.tree_area, tp.tree_count,
                tp.tree_centroid, tp.tree_rcut_sq, tp.surface_to_vol_idx, zeros(Int, n_q),
                tp.L_def, tp.a_exp, tp.b_exp, tp.alpha, tp.pushup_mode,
                tp.n_chunks, tp.symmetry
            )
        end
        # Evaluate across r_c using a volume array whose vol_to_surf_idx is all zero.
        topo_q = _with_v2s(topo_c2, n_q)
        topo_q_ex = _with_v2s(topo_ex, n_q)
        Xo = similar(Xq)
        Xo_ex = similar(Xq)
        MeshAmoeba._eval_idwarp_tree_kernel!(
            Xo, Xq, X_def, M_s, b_s, M_t, b_t, topo_q, false, 1
        )
        MeshAmoeba._eval_idwarp_tree_kernel!(
            Xo_ex, Xq, X_def, M_s, b_s, M_te, b_te, topo_q_ex, false, 1
        )
        # No jump across r_c: consecutive edge increment must stay O(1e-5) without step spikes.
        max_step = maximum(norm(Xo[:, i + 1] - Xo[:, i] - (Xq[:, i + 1] - Xq[:, i]))
        for i in 1:(n_q - 1))
        @test max_step < 1.0e-5
        # Exact-hit point inside a surface returns exact surface coordinate.
        s_hit = 5
        xh = SVector{3, Float64}(x0[1, s_hit], x0[2, s_hit], x0[3, s_hit])
        xh_out = MeshAmoeba._eval_node_tree(xh, M_s, b_s, M_t, b_t, topo_q)
        @test norm(xh_out - SVector{3, Float64}(X_def[:, s_hit])) < 1.0e-13
        # error_tol == 0 matches exact direct evaluation to machine precision.
        Xo_dir = similar(Xq)
        eval_idwarp_direct!(Xo_dir, Xq, X_def, M_s, b_s, topo_q_ex)
        @test maximum(abs, Xo_ex .- Xo_dir) < 1.0e-13

        # Enzyme Forward JVP & Reverse VJP directly inside the [r_c^2, 1.5*r_c^2] shell.
        Xs = Matrix{Float64}(undef, 3, 5)
        for i in 1:5
            frac = 0.05 + 0.2 * (i - 1) # strictly inside [0, 1] of shell
            r_s = sqrt((1.0 + 0.5 * frac) * topo_c2.tree_rcut_sq[nid_test])
            Xs[1, i] = c_n[1] + r_s
            Xs[2, i] = c_n[2]
            Xs[3, i] = c_n[3]
        end
        topo_sh = _with_v2s(topo_c2, 5)
        dM_s = [SMatrix{3, 3, Float64, 9}(
                    0.01 * i, 0.0, 0.0, 0.0, -0.02 * i, 0.0, 0.0, 0.0,
                    0.015 * i) for i in 1:n_surf]
        db_s = [SVector{3, Float64}(0.02 * sin(i), -0.03 * cos(i), 0.01 * i)
                for i in 1:n_surf]
        dM_t = fill(zero(SMatrix{3, 3, Float64, 9}), n_nd)
        db_t = fill(zero(SVector{3, Float64}), n_nd)
        pushup_condensed_tree!(dM_t, db_t, dM_s, db_s, topo_sh)
        Yo = similar(Xs)
        dYo = zeros(size(Xs))
        Enzyme.autodiff(
            Forward,
            MeshAmoeba._eval_idwarp_tree_kernel!,
            Duplicated(Yo, dYo),
            Const(Xs),
            Duplicated(copy(X_def), zeros(size(X_def))),
            Duplicated(copy(M_s), copy(dM_s)),
            Duplicated(copy(b_s), copy(db_s)),
            Duplicated(copy(M_t), copy(dM_t)),
            Duplicated(copy(b_t), copy(db_t)),
            Const(topo_sh),
            Const(false),
            Const(1)
        )
        h_fd = 1.0e-6
        Yp = similar(Xs)
        Ym = similar(Xs)
        MeshAmoeba._eval_idwarp_tree_kernel!(
            Yp, Xs, X_def, M_s .+ h_fd .* dM_s, b_s .+ h_fd .* db_s,
            M_t .+ h_fd .* dM_t, b_t .+ h_fd .* db_t, topo_sh, false, 1
        )
        MeshAmoeba._eval_idwarp_tree_kernel!(
            Ym, Xs, X_def, M_s .- h_fd .* dM_s, b_s .- h_fd .* db_s,
            M_t .- h_fd .* dM_t, b_t .- h_fd .* db_t, topo_sh, false, 1
        )
        fd = (Yp .- Ym) ./ (2.0 * h_fd)
        @test norm(dYo .- fd) / max(norm(fd), 1.0e-12) < 1.0e-8

        w_y = [0.3 * i - 0.1 * d for d in 1:3, i in 1:5]
        adj_Ms = zeros(SMatrix{3, 3, Float64, 9}, n_surf)
        adj_bs = zeros(SVector{3, Float64}, n_surf)
        adj_Mt = zeros(SMatrix{3, 3, Float64, 9}, n_nd)
        adj_bt = zeros(SVector{3, Float64}, n_nd)
        Enzyme.autodiff(
            Reverse,
            MeshAmoeba._eval_idwarp_tree_kernel!,
            Duplicated(copy(Yo), copy(w_y)),
            Const(Xs),
            Duplicated(copy(X_def), zeros(size(X_def))),
            Duplicated(copy(M_s), adj_Ms),
            Duplicated(copy(b_s), adj_bs),
            Duplicated(copy(M_t), adj_Mt),
            Duplicated(copy(b_t), adj_bt),
            Const(topo_sh),
            Const(false),
            Const(1)
        )
        lhs = dot(w_y, dYo)
        rhs = sum(dot(adj_Ms[i], dM_s[i]) + dot(adj_bs[i], db_s[i]) for i in 1:n_surf) +
              sum(dot(adj_Mt[i], dM_t[i]) + dot(adj_bt[i], db_t[i]) for i in 1:n_nd)
        @test abs(lhs - rhs) / max(abs(lhs), 1.0e-12) < 1.0e-11
    end
end
