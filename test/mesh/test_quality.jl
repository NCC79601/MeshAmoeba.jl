using Test
using MeshAmoeba

function _single_cell_zone(etype::UInt8, coords::Matrix{Float64})
    nv = cgns_num_nodes(etype)
    return UnstructuredZone{Float64}(
        "single",
        coords,
        UInt8[etype],
        collect(1:nv),
        Int[1, nv + 1],
        Dict{String, BoundaryPatch}()
    )
end

@testset "Mesh Quality Metrics (Volume, Scaled Jacobian, Min Angle)" begin
    @testset "Ideal Reference Elements" begin
        # Regular right-handed tetrahedron with edge length sqrt(2).
        tet_coords = [0.0 1.0 1.0 0.0;
                      0.0 0.0 1.0 1.0;
                      0.0 1.0 0.0 1.0]
        z_tet = _single_cell_zone(CGNS_TETRA_4, tet_coords)
        @test cell_volume(z_tet, 1) ≈ 1.0 / 3.0 atol = 1.0e-14
        @test cell_scaled_jacobian(z_tet, 1) ≈ 1.0 atol = 1.0e-14
        @test cell_min_angle_deg(z_tet, 1) ≈ asind(sqrt(2.0 / 3.0)) atol = 1.0e-12

        # Equilateral-edge square pyramid: base 1x1, height 1/sqrt(2) -> V = 1/(3*sqrt(2)).
        h_pyra = 1.0 / sqrt(2.0)
        pyra_coords = [0.0 1.0 1.0 0.0 0.5;
                       0.0 0.0 1.0 1.0 0.5;
                       0.0 0.0 0.0 0.0 h_pyra]
        z_pyra = _single_cell_zone(CGNS_PYRA_5, pyra_coords)
        @test cell_volume(z_pyra, 1) ≈ h_pyra / 3.0 atol = 1.0e-14
        @test cell_scaled_jacobian(z_pyra, 1) ≈ 1.0 atol = 1.0e-14
        @test cell_min_angle_deg(z_pyra, 1) ≈ 45.0 atol = 1.0e-12

        # Ideal right equilateral prism: base side 1, height 1 -> V = sqrt(3)/4.
        s3_2 = sqrt(3.0) / 2.0
        penta_coords = [0.0 1.0 0.5 0.0 1.0 0.5;
                        0.0 0.0 s3_2 0.0 0.0 s3_2;
                        0.0 0.0 0.0 1.0 1.0 1.0]
        z_penta = _single_cell_zone(CGNS_PENTA_6, penta_coords)
        @test cell_volume(z_penta, 1) ≈ sqrt(3.0) / 4.0 atol = 1.0e-14
        @test cell_scaled_jacobian(z_penta, 1) ≈ 1.0 atol = 1.0e-14
        @test cell_min_angle_deg(z_penta, 1) ≈ 60.0 atol = 1.0e-12

        # Unit cube hexahedron -> V = 1, SJ = 1, min angle = 90 deg.
        hexa_coords = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
                       0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
                       0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
        z_hexa = _single_cell_zone(CGNS_HEXA_8, hexa_coords)
        @test cell_volume(z_hexa, 1) ≈ 1.0 atol = 1.0e-14
        @test cell_scaled_jacobian(z_hexa, 1) ≈ 1.0 atol = 1.0e-14
        @test cell_min_angle_deg(z_hexa, 1) ≈ 90.0 atol = 1.0e-12
    end

    @testset "Inverted & Zero-Allocation Checks" begin
        # Swap bottom and top faces of unit cube -> globally inverted hexahedron (V = -1).
        inv_hexa = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
                    0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
                    1.0 1.0 1.0 1.0 0.0 0.0 0.0 0.0]
        z_inv = _single_cell_zone(CGNS_HEXA_8, inv_hexa)
        rep = compute_zone_quality(z_inv)
        @test rep.min_volume < 0.0
        @test rep.min_scaled_jacobian < 0.0
        @test rep.min_angle_deg < 0.0
        @test rep.n_inverted == 1
        @test rep.n_negative_jacobian == 1
        @test !is_valid_quality(rep)

        # Warm-up and assert zero heap allocations for single-cell kernels.
        cell_volume(z_inv, 1)
        cell_scaled_jacobian(z_inv, 1)
        cell_min_angle_deg(z_inv, 1)
        @test (@allocated cell_volume(z_inv, 1)) == 0
        @test (@allocated cell_scaled_jacobian(z_inv, 1)) == 0
        @test (@allocated cell_min_angle_deg(z_inv, 1)) == 0
    end

    @testset "RANS BL Scale Invariance, Concave Corner Separation & Edge Cases" begin
        # 1. Tiny RANS BL hexahedron (1e-5 x 1e-5 x 1e-6 m -> vol = 1e-16 < eps(Float64)).
        bl_hexa = [0.0 1e-5 1e-5 0.0 0.0 1e-5 1e-5 0.0;
                   0.0 0.0 1e-5 1e-5 0.0 0.0 1e-5 1e-5;
                   0.0 0.0 0.0 0.0 1e-6 1e-6 1e-6 1e-6]
        z_bl = _single_cell_zone(CGNS_HEXA_8, bl_hexa)
        rep_bl = compute_zone_quality(z_bl)
        @test rep_bl.min_volume ≈ 1.0e-16 rtol = 1.0e-12
        @test rep_bl.min_scaled_jacobian ≈ 1.0 atol = 1.0e-14
        @test rep_bl.min_angle_deg ≈ 90.0 atol = 1.0e-12
        @test rep_bl.n_inverted == 0
        @test rep_bl.n_negative_jacobian == 0
        @test is_valid_quality(compute_mesh_quality(DeformableMesh(z_bl)))

        # 2. Mildly concave hexahedron: strictly positive cell volume but one negative corner SJ.
        concave_hexa = [0.0 1.0 1.0 0.0 0.0 1.0 0.4 0.0;
                        0.0 0.0 1.0 1.0 0.0 0.0 0.4 1.0;
                        0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
        z_concave = _single_cell_zone(CGNS_HEXA_8, concave_hexa)
        rep_concave = compute_zone_quality(z_concave)
        @test rep_concave.min_volume > 0.0
        @test rep_concave.min_scaled_jacobian < 0.0
        @test rep_concave.n_inverted == 0
        @test rep_concave.n_negative_jacobian == 1
        @test !is_valid_quality(rep_concave)

        # Verify physical BL stats, tail percentiles, junction compatibility, Bernstein hex
        # validity, and surface clearance stats.
        bl_st = wall_boundary_layer_stats(z_bl, [1, 2, 3, 4]; X_base = bl_hexa)
        @test bl_st.n_samples == 1
        @test bl_st.min_h ≈ 1.0e-6 rtol = 1.0e-12
        @test bl_st.med_angle_deg ≈ 90.0 atol = 1.0e-12
        @test bl_st.angle_p05 ≈ 90.0 atol = 1.0e-12
        @test bl_st.ratio_p01 ≈ 1.0 atol = 1.0e-12
        @test bl_st.ratio_p95 ≈ 1.0 atol = 1.0e-12
        @test bl_st.ratio_p99 ≈ 1.0 atol = 1.0e-12
        @test bl_st.n_height_outside_15pct == 0
        unit_hexa = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
                     0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
                     0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
        z_unit = _single_cell_zone(CGNS_HEXA_8, unit_hexa)
        jc_ok = wall_junction_compatibility(z_unit, [1, 2, 3, 4], [1, 5, 6, 2])
        @test jc_ok.n_junctions == 1
        @test jc_ok.min_eta ≈ 0.0 atol = 1.0e-12
        @test jc_ok.max_eta ≈ 0.0 atol = 1.0e-12
        @test jc_ok.n_incompatible == 0
        # Shift bottom face tangent by +0.6 along x to induce incompatibility > 0.2182.
        skew_hexa = copy(unit_hexa)
        skew_hexa[1, [3, 4]] .+= 0.6
        z_skew = _single_cell_zone(CGNS_HEXA_8, skew_hexa)
        jc_bad = wall_junction_compatibility(
            z_skew, [1, 2, 3, 4], [1, 5, 6, 2]; X_base = unit_hexa
        )
        @test jc_bad.n_junctions == 1
        @test jc_bad.max_eta > 0.2182
        @test jc_bad.n_incompatible == 1
        @test hex_bernstein_validity(z_bl) == (1, 0)
        @test hex_bernstein_validity(z_concave)[2] == 1
        z_bl_tgt = UnstructuredZone(
            "tgt", copy(bl_hexa), copy(z_bl.cell_types),
            copy(z_bl.cell_nodes), copy(z_bl.cell_offsets),
            Dict("wall" => BoundaryPatch(
                "wall", UInt8[CGNS_QUAD_4], Int[1, 2, 3, 4], Int[1, 5]
            ))
        )
        cl = surface_clearance_stats(bl_hexa, [5, 6, 7, 8], z_bl_tgt, ["wall"])
        @test cl.min_gap ≈ 1.0e-6 rtol = 1.0e-12
        @test cl.max_gap ≈ 1.0e-6 rtol = 1.0e-12

        # 2. Tall 100:1 needle pyramid must be penalized by apex triads.
        needle_pyra = [0.0 1.0 1.0 0.0 0.5;
                       0.0 0.0 1.0 1.0 0.5;
                       0.0 0.0 0.0 0.0 100.0]
        z_needle = _single_cell_zone(CGNS_PYRA_5, needle_pyra)
        @test cell_scaled_jacobian(z_needle, 1) < 0.05
        @test cell_min_angle_deg(z_needle, 1) < 2.0

        # 3. Collapsed zero-length edge cell and empty zone.
        deg_tet = zeros(Float64, 3, 4)
        z_deg = _single_cell_zone(CGNS_TETRA_4, deg_tet)
        @test cell_scaled_jacobian(z_deg, 1) == 0.0
        @test cell_min_angle_deg(z_deg, 1) == 0.0

        z_empty = UnstructuredZone{Float64}(
            "empty", zeros(Float64, 3, 0), UInt8[], Int[], Int[1], Dict{
                String, BoundaryPatch}()
        )
        rep_empty = compute_zone_quality(z_empty)
        @test rep_empty.n_inverted == 0
        @test rep_empty.min_volume == 0.0

        # 4. Unsupported cell code throws ArgumentError.
        z_bad = UnstructuredZone{Float64}(
            "bad", zeros(Float64, 3, 3), UInt8[CGNS_TRI_3],
            [1, 2, 3], [1, 4], Dict{String, BoundaryPatch}()
        )
        @test_throws ArgumentError cell_volume(z_bad, 1)
        @test_throws ArgumentError cell_scaled_jacobian(z_bad, 1)
    end

    @testset "Baseline mesh repair (interior-only)" begin
        # 2-prism block sharing an interior triangle where vertex 7 (wait: make a 2-layer
        # prism column with an interior vertex 4 shifted slightly to create a concave corner).
        # Bottom layer: (1,2,3)-(4,5,6); Top layer: (4,5,6)-(7,8,9).
        # Add a tiny 4th interior point via 4 tets + 1 concave prism, or 2x2x2 prism column
        # with one interior vertex pushed past the mid-plane.
        # Build 3x3x3 grid of vertices? Simpler: 1 central interior vertex connected to outer boundary
        # via a 1-ring of 4 prisms around it + 1 top & 1 bottom layer => 12 prisms, 1 strictly interior vertex!
        coords = zeros(Float64, 3, 21)
        # 3 z-layers (0.0, 0.5, 1.0); each layer has 1 center (idx 1) + 6 ring vertices (idx 2..7)
        for k in 0:2
            z = 0.5 * k
            base = 7 * k
            coords[:, base + 1] = [0.0, 0.0, z]
            for j in 0:5
                ang = j * (pi / 3.0)
                coords[:, base + 2 + j] = [cos(ang), sin(ang), z]
            end
        end
        # Push strictly interior vertex 8 (k=1, center) slightly below z=0.05 to make lower prisms concave!
        coords[3, 8] = -0.15
        cn = Int[]
        co = Int[1]
        ct = UInt8[]
        for k in 0:1
            b0 = 7 * k
            b1 = 7 * (k + 1)
            for j in 0:5
                j2 = mod(j + 1, 6)
                v1, v2, v3 = b0 + 1, b0 + 2 + j, b0 + 2 + j2
                v4, v5, v6 = b1 + 1, b1 + 2 + j, b1 + 2 + j2
                append!(cn, (v1, v2, v3, v4, v5, v6))
                push!(co, length(cn) + 1)
                push!(ct, CGNS_PENTA_6)
            end
        end
        # Mark ALL outer vertices (everything except interior vertex 8) as boundary patch.
        bnd_q = Int[]
        bnd_o = Int[1]
        bnd_t = UInt8[]
        for k in 0:1
            b0 = 7 * k
            b1 = 7 * (k + 1)
            for j in 0:5
                j2 = mod(j + 1, 6)
                append!(bnd_q, (b0 + 2 + j, b0 + 2 + j2, b1 + 2 + j2, b1 + 2 + j))
                push!(bnd_o, length(bnd_q) + 1)
                push!(bnd_t, CGNS_QUAD_4)
            end
        end
        for j in 0:5
            j2 = mod(j + 1, 6)
            append!(bnd_q, (1, 2 + j2, 2 + j))
            push!(bnd_o, length(bnd_q) + 1)
            push!(bnd_t, CGNS_TRI_3)
            append!(bnd_q, (15, 16 + j, 16 + j2))
            push!(bnd_o, length(bnd_q) + 1)
            push!(bnd_t, CGNS_TRI_3)
        end
        z_rep = UnstructuredZone{Float64}(
            "rep_prism", copy(coords), ct, cn, co,
            Dict("outer" => BoundaryPatch("outer", bnd_t, bnd_q, bnd_o))
        )
        X_orig = copy(z_rep.coords)
        @test compute_zone_quality(z_rep).n_negative_jacobian > 0
        rep = repair_baseline_mesh!(z_rep)
        @test rep.repaired
        @test rep.n_bad_cells_before > 0
        @test rep.n_bad_cells_after == 0
        @test rep.min_sj_after > 0.0
        @test rep.n_moved_verts == 1
        @test rep.max_disp > 0.0
        # Verify strictly zero displacement on every boundary vertex
        for v in setdiff(1:21, [8])
            @test z_rep.coords[:, v] == X_orig[:, v]
        end
        # Verify post-smoothing plan now accepts the repaired baseline mesh
        plan_rep = build_post_smoothing_plan(
            z_rep, z_rep.coords, unique(z_rep.patches["outer"].face_nodes)
        )
        @test plan_rep.n_free == 1
    end
end
