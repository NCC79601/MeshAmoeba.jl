using Test
using Enzyme
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using JET
using MeshAmoeba

@testset "Coordinate Transforms & Cylindrical Branch-Cut Unwrapping" begin
    @testset "Cartesian & Cylindrical Round-Trip (Tilted Axis)" begin
        cs_cart = CartesianCoordSystem()
        x = SVector(1.2, -0.7, 3.4)
        @test coord_forward(cs_cart, x) == x
        @test coord_inverse(cs_cart, x) == x

        axis_raw = SVector(1.0, -2.0, 3.0)
        origin = SVector(0.5, -1.0, 0.25)
        cs_cyl = CylindricalCoordSystem(origin, axis_raw / norm(axis_raw))
        e1, e2, e3 = orthonormal_frame(cs_cyl.axis)
        @test norm(e1) ≈ 1.0 atol = 1.0e-15
        @test norm(e2) ≈ 1.0 atol = 1.0e-15
        @test norm(e3) ≈ 1.0 atol = 1.0e-15
        @test dot(e1, e2) ≈ 0.0 atol = 1.0e-15
        @test dot(e2, e3) ≈ 0.0 atol = 1.0e-15
        @test dot(e3, e1) ≈ 0.0 atol = 1.0e-15

        for pt in (
            SVector(2.0, 0.5, -1.3),
            SVector(-3.1, 4.2, 0.8),
            origin + 0.7 * e3 - 1.5 * e1
        )
            q = coord_forward(cs_cyl, pt)
            pt_rt = coord_inverse(cs_cyl, q)
            @test norm(pt_rt - pt) < 1.0e-14
        end

        JET.@test_opt coord_forward(cs_cyl, x)
        JET.@test_opt coord_inverse(cs_cyl, x)
    end

    @testset "Enzyme Forward & Reverse AD on Cylindrical Inverse" begin
        cs = CylindricalCoordSystem(SVector(0.1, -0.2, 0.3), SVector(0.0, 0.0, 1.0))
        q = SVector(0.45, 0.12, 2.7)
        dq = SVector(0.3, -0.7, 1.1)

        f_inv(qv) = coord_inverse(cs, qv)
        d_fwd = Enzyme.autodiff(Forward, f_inv, Duplicated(q, dq))[1]

        eps_fd = 1.0e-5
        d_fd = (f_inv(q + eps_fd * dq) - f_inv(q - eps_fd * dq)) / (2.0 * eps_fd)
        @test norm(d_fwd - d_fd) < 1.0e-10

        # Check each output component gradient in Reverse mode.
        for k in 1:3
            fk(qv) = coord_inverse(cs, qv)[k]
            g_rev = Enzyme.autodiff(Reverse, fk, Active, Active(q))[1][1]
            @test abs(dot(g_rev, dq) - d_fwd[k]) < 1.0e-14
        end

        # Verify smoothness at axis r = 0.
        q_axis = SVector(0.2, 0.0, 1.3)
        d_axis = Enzyme.autodiff(Forward, f_inv, Duplicated(q_axis, SVector(1.0, 0.0, 1.0)))[1]
        @test all(isfinite, d_axis)
        @test d_axis ≈ SVector(0.0, 0.0, 1.0) atol = 1.0e-14
    end

    @testset "Volume-Edge BFS Unwrapping Across theta = +/- pi & Axis Nodes" begin
        # Two stacked hexahedral sectors straddling theta = pi (from 160 deg to 200 deg)
        # plus one prism wedge touching the rotation axis r = 0.
        thetas_deg = (160.0, 185.0, 210.0) # raw atan jumps from +160 to -175 to -150!
        rs = (0.5, 1.0)
        zs = (0.0, 0.2)
        xs = Float64[]
        ys = Float64[]
        zvals = Float64[]
        for z in zs, r in rs, th in thetas_deg
            push!(xs, r * cosd(th))
            push!(ys, r * sind(th))
            push!(zvals, z)
        end
        # Append 2 axis nodes (ids 13, 14) at r = 0.
        append!(xs, [0.0, 0.0])
        append!(ys, [0.0, 0.0])
        append!(zvals, [0.0, 0.2])

        coords = permutedims(hcat(xs, ys, zvals))
        # Build 2 hexes across the branch cut + 1 wedge touching axis (nodes 13, 14).
        # Bottom layer (z=0): r=0.5 -> [1,2,3], r=1.0 -> [4,5,6]
        # Top layer    (z=0.2): r=0.5 -> [7,8,9], r=1.0 -> [10,11,12]
        cell_types = UInt8[CGNS_HEXA_8, CGNS_HEXA_8, CGNS_PENTA_6]
        cell_nodes = [
            # Hex 1: 160..185 deg
            1, 2, 5, 4, 7, 8, 11, 10,
            # Hex 2: 185..210 deg
            2, 3, 6, 5, 8, 9, 12, 11,
            # Wedge connecting axis (13, 14) to inner arc (1, 2, 7, 8)
            13, 1, 2, 14, 7, 8
        ]
        cell_offsets = [1, 9, 17, 23]
        p_low = BoundaryPatch("per_low", UInt8[CGNS_QUAD_4], [1, 4, 10, 7], [1, 5])
        p_high = BoundaryPatch("per_high", UInt8[CGNS_QUAD_4], [3, 6, 12, 9], [1, 5])
        zone = UnstructuredZone{Float64}(
            "branch_cut", coords, cell_types, cell_nodes, cell_offsets,
            Dict("per_low" => p_low, "per_high" => p_high)
        )
        cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        unwrapped = unwrap_cylindrical_coords(cs, zone)

        # Axis nodes must be pinned to theta = 0.
        @test unwrapped[2, 13] == 0.0
        @test unwrapped[3, 13] == 0.0
        @test unwrapped[2, 14] == 0.0
        @test unwrapped[3, 14] == 0.0

        # Across theta = 160 -> 185 -> 210 deg, unwrapped jump must be strictly +25 deg (no 360 jump).
        @test unwrapped[3, 2] - unwrapped[3, 1] ≈ deg2rad(25.0) atol = 1.0e-13
        @test unwrapped[3, 3] - unwrapped[3, 2] ≈ deg2rad(25.0) atol = 1.0e-13
        @test unwrapped[3, 6] - unwrapped[3, 4] ≈ deg2rad(50.0) atol = 1.0e-13

        # Periodic pitch shift verification (50 deg = 2pi / 7.2; test with 6 sectors -> 60 deg via exact check).
        res_bad = verify_periodic_theta_shift(cs, unwrapped, zone, "per_high", "per_low", 6)
        @test !res_bad.matched
        @test res_bad.max_zr_err < 1.0e-14
        @test abs(res_bad.max_theta_err - deg2rad(10.0)) < 1.0e-13
    end

    @testset "Real Showcase Periodic Theta Check (Optional)" begin
        r1_path = normpath(
            joinpath(
            @__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase",
            "AxialCompressor", "R1_mesh.cgns"
        )
        )
        imp_path = normpath(
            joinpath(
            @__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase",
            "CentrifugalCompressor", "IMP_mesh.cgns"
        )
        )
        cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        if isfile(r1_path)
            z = get_zone(read_mesh(CGNSReader(), r1_path), 1)
            uw = unwrap_cylindrical_coords(cs, z)
            res = verify_periodic_theta_shift(
                cs, uw, z, "Passage PER2", "Passage PER1", 15; tol = 1.0e-8
            )
            @test res.matched
            @test res.max_theta_err < 1.0e-8
        end
        if isfile(imp_path)
            z = get_zone(read_mesh(CGNSReader(), imp_path), 1)
            uw = unwrap_cylindrical_coords(cs, z)
            res = verify_periodic_theta_shift(
                cs, uw, z, "Passage PER2", "Passage PER1", 7; tol = 1.0e-7
            )
            @test res.matched
            @test res.max_theta_err < 1.0e-7
        end
    end
end
