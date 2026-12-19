using Test
using MeshAmoeba

@testset "Showcase Examples Configs & SimpleEllipsoid Smoke" begin
    examples_dir = normpath(joinpath(@__DIR__, "..", "..", "examples"))
    cases = (
        "SimpleEllipsoid",
        "BluntBodyChannel",
        "StrangeInlet",
        "Cascade",
        "AxialCompressor",
        "CentrifugalCompressor",
        "STARCompressor",
        "VariableNGV",
        "Transporter"
    )

    @testset "All 9 Example YAML Configs Validate" begin
        for case_name in cases
            cfg_path = joinpath(examples_dir, case_name, "config.yml")
            @test isfile(cfg_path)
            cfg = load_config(cfg_path)
            @test cfg.metadata.name == case_name
            @test !isempty(cfg.mesh.zones)
        end
    end

    @testset "SimpleEllipsoid End-to-End ADF CGNS Smoke" begin
        cfg_path = joinpath(examples_dir, "SimpleEllipsoid", "config.yml")
        cfg = load_config(cfg_path)
        mesh = read_mesh(cfg)
        @test total_nodes(mesh) == 6085
        @test total_cells(mesh) == 33744
        @test Set(keys(get_zone(mesh, 1).patches)) == Set(["ellipsoid", "farfield"])

        topo = validate_mesh_topology(mesh)
        @test length(topo) == 1
        @test only(topo).is_conformal
        @test only(topo).n_nonconformal_faces == 0
        @test isempty(only(topo).mixed_interface_patches)

        qual = compute_mesh_quality(mesh)
        @test is_valid_quality(qual)
        @test only(qual).n_inverted == 0

        mktempdir() do tmpdir
            out_path = joinpath(tmpdir, cfg.output.cgns_filename)
            write_mesh(cfg, mesh; dst_path = out_path)
            @test isfile(out_path)
            reread = read_mesh(CGNSReader(), out_path)
            @test total_nodes(reread) == total_nodes(mesh)
            @test get_zone(reread, 1).coords == get_zone(mesh, 1).coords
        end
    end
end
