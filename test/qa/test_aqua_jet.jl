using Test
using Aqua
using JET
using MeshAmoeba

@testset "Package Hygiene & Static Analysis (Aqua & JET)" begin
    @testset "Aqua.test_all" begin
        Aqua.test_all(MeshAmoeba; ambiguities = false)
    end

    @testset "Exported Public API Docstring Coverage" begin
        exported = filter(s -> s !== :MeshAmoeba, names(MeshAmoeba))
        missing_docs = Symbol[]
        for sym in exported
            d = Base.Docs.doc(Base.Docs.Binding(MeshAmoeba, sym))
            if occursin("No documentation found", string(d))
                push!(missing_docs, sym)
            end
        end
        @test isempty(missing_docs)
    end

    @testset "JET Type Stability on Mesh & Quality Hot Kernels" begin
        coords = [0.0 1.0 0.0 0.0;
                  0.0 0.0 1.0 0.0;
                  0.0 0.0 0.0 1.0]
        patch = BoundaryPatch("tri", UInt8[CGNS_TRI_3], [1, 2, 3], [1, 4])
        zone = UnstructuredZone{Float64}(
            "tet_zone",
            coords,
            UInt8[CGNS_TETRA_4],
            [1, 2, 3, 4],
            [1, 5],
            Dict("tri" => patch)
        )
        mesh = DeformableMesh(zone)

        JET.@test_opt node_coord(zone, 1)
        JET.@test_opt cell_vertices(zone, 1)
        JET.@test_opt patch_face_vertices(patch, 1)
        JET.@test_opt cgns_num_nodes(CGNS_TETRA_4)
        JET.@test_opt get_zone(mesh, 1)
        JET.@test_opt cell_volume(zone, 1)
        JET.@test_opt cell_scaled_jacobian(zone, 1)
        JET.@test_opt cell_min_angle_deg(zone, 1)
        JET.@test_opt compute_zone_quality(zone)
        JET.@test_opt compute_mesh_quality(mesh)
        rep_q = compute_zone_quality(zone)
        JET.@test_opt is_valid_quality(rep_q)
        JET.@test_opt MeshAmoeba._canon_tri(3, 1, 2)
        JET.@test_opt MeshAmoeba._canon_quad(4, 2, 3, 1)
        JET.@test_opt MeshAmoeba._cell_outward_face(
            zone.cell_nodes, 1, CGNS_TETRA_4, 1
        )
        rep_t = validate_zone_topology(zone; check_nonconformal = false)
        JET.@test_opt strip_internal_interface_patches(zone; report = rep_t)
        JET.@test_opt source_patch_name(PatchConfig("blade", "Passage.Blade", :moving, ""))
    end
end
