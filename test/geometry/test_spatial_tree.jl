using Test
using LinearAlgebra: norm
using Random: MersenneTwister
using StaticArrays: SVector
using JET
using MeshAmoeba

@testset "FlatAABBTree Spatial Tree (2D & 3D)" begin
    @testset "Preorder Invariant & Exact Nearest-Point (2D & 3D)" begin
        rng = MersenneTwister(42)

        for Dim in (2, 3)
            pts = [SVector{Dim, Float64}(ntuple(_ -> randn(rng), Val(Dim))) for _ in 1:500]
            tree = build_point_tree(pts; leaf_size = 8)
            n_nodes = n_tree_nodes(tree)
            @test n_nodes >= 1

            # Verify preorder invariant: parent < left < right <= n_nodes.
            for nid in 1:n_nodes
                if tree.start_idx[nid] == 0
                    l = tree.left[nid]
                    r = tree.right[nid]
                    @test nid < l < r <= n_nodes
                else
                    @test tree.start_idx[nid] <= tree.end_idx[nid]
                end
            end

            # Verify exact match against brute-force across 200 random queries.
            queries = [SVector{Dim, Float64}(ntuple(_ -> 2.5 * randn(rng), Val(Dim)))
                       for _ in 1:200]
            for q in queries
                idx_tree, dist_tree = nearest_point(tree, pts, q)
                dists = [norm(p - q) for p in pts]
                dist_bf, idx_bf = findmin(dists)
                @test dist_tree ≈ dist_bf atol = 1.0e-14
                @test idx_tree == idx_bf ||
                      isapprox(norm(pts[idx_tree] - q), dist_bf; atol = 1.0e-14)
            end

            # Zero-allocation & JET type stability check after warm-up.
            q0 = queries[1]
            nearest_point(tree, pts, q0)
            @test (@allocated nearest_point(tree, pts, q0)) == 0
            JET.@test_opt nearest_point(tree, pts, q0)
        end
    end

    @testset "Box-Overlap Query Matches Brute-Force" begin
        rng = MersenneTwister(123)
        n = 300
        centers = [SVector{3, Float64}(randn(rng), randn(rng), randn(rng)) for _ in 1:n]
        halfs = [SVector{3, Float64}(0.2 * rand(rng), 0.2 * rand(rng), 0.2 * rand(rng))
                 for _ in 1:n]
        mins = [centers[i] - halfs[i] for i in 1:n]
        maxs = [centers[i] + halfs[i] for i in 1:n]
        tree = build_aabb_tree(mins, maxs, centers; leaf_size = 6)

        qmin = SVector{3, Float64}(-0.4, -0.3, -0.5)
        qmax = SVector{3, Float64}(0.5, 0.4, 0.6)
        hits = Int[]
        stack = Int[]
        sizehint!(hits, n)
        sizehint!(stack, 64)
        query_box!(hits, tree, qmin, qmax, stack)

        # Every primitive whose AABB intersects [qmin, qmax] must appear in candidate hits.
        bf_hits = Int[]
        for i in 1:n
            if all(qmax .>= mins[i]) && all(qmin .<= maxs[i])
                push!(bf_hits, i)
            end
        end
        @test issubset(Set(bf_hits), Set(hits))
        @test length(hits) == length(unique(hits))

        # Repeated call with preallocated buffers must allocate 0 bytes.
        query_box!(hits, tree, qmin, qmax, stack)
        @test (@allocated query_box!(hits, tree, qmin, qmax, stack)) == 0
        JET.@test_opt query_box!(hits, tree, qmin, qmax, stack)
    end

    @testset "Empty Tree & Validation Guards" begin
        empty_pts = SVector{3, Float64}[]
        empty_tree = build_point_tree(empty_pts)
        @test n_tree_nodes(empty_tree) == 0
        @test_throws ArgumentError nearest_point(
            empty_tree, empty_pts, SVector(0.0, 0.0, 0.0)
        )
        hits = Int[]
        stack = Int[]
        @test isempty(
            query_box!(
            hits, empty_tree, SVector(0.0, 0.0, 0.0), SVector(1.0, 1.0, 1.0), stack)
        )
        @test_throws ArgumentError build_point_tree(
            [SVector(0.0, 0.0)]; leaf_size = 0
        )
    end
end
