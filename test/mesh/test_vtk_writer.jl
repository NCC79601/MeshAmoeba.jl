using Test
using MeshAmoeba

isdefined(@__MODULE__, :create_synthetic_multizone_cgns) ||
    include(joinpath(@__DIR__, "..", "helpers", "synthetic_cgns.jl"))

@testset "VTK Debug Export" begin
    mktempdir() do dir
        cgns_path = joinpath(dir, "stage.cgns")
        create_synthetic_multizone_cgns(cgns_path)
        mesh = read_mesh(CGNSReader(), cgns_path)

        prefix = joinpath(dir, "vtk", "stage")
        files = export_mesh_vtk(
            prefix, mesh; include_volume = true, include_patches = true, include_quality = true
        )
        @test length(files) == 4
        @test all(isfile, files)
        @test all(f -> endswith(f, ".vtu"), files)
    end
end
