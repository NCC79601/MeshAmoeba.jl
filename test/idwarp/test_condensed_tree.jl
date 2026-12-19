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
end
