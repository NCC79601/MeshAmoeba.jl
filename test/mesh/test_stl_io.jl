using Test
using MeshAmoeba

function _stl_unit_cube()
    coords = [0.0 1.0 1.0 0.0 0.0 1.0 1.0 0.0;
              0.0 0.0 1.0 1.0 0.0 0.0 1.0 1.0;
              0.0 0.0 0.0 0.0 1.0 1.0 1.0 1.0]
    tris = [1 1 5 5 1 1 2 2 3 3 4 4;
            4 3 6 7 2 6 3 7 4 8 1 5;
            3 2 7 8 6 5 7 6 8 7 5 8]
    return coords, tris
end

function _stl_octahedron()
    coords = [1.0 -1.0 0.0 0.0 0.0 0.0;
              0.0 0.0 1.0 -1.0 0.0 0.0;
              0.0 0.0 0.0 0.0 1.0 -1.0]
    tris = [1 3 2 4 3 2 4 1;
            3 2 4 1 1 3 2 4;
            5 5 5 5 6 6 6 6]
    return coords, tris
end

@testset "STL Binary & ASCII I/O with Spatial-Hash Welding" begin
    mktempdir() do dir
        cube_x, cube_t = _stl_unit_cube()
        oct_x, oct_t = _stl_octahedron()

        @testset "Binary & ASCII Round-Trip on Watertight Meshes" begin
            for (name, X, T) in (("cube", cube_x, cube_t), ("octa", oct_x, oct_t))
                p_bin = joinpath(dir, "$(name)_bin.stl")
                p_asc = joinpath(dir, "$(name)_asc.stl")
                @test write_stl(p_bin, X, T; binary = true, solid_name = name) == p_bin
                @test write_stl(p_asc, X, T; binary = false, solid_name = name) == p_asc

                mb = read_stl(p_bin; weld_tol = 1.0e-6)
                ma = read_stl(p_asc; weld_tol = 1.0e-12)
                @test size(mb.coords0) == size(X)
                @test size(mb.tris) == size(T)
                @test check_watertight_manifold(mb.tris) == 1
                @test size(ma.coords0) == size(X)
                @test size(ma.tris) == size(T)
                @test check_watertight_manifold(ma.tris) == 1

                # Binary Float32 accuracy and ASCII Float64 accuracy.
                for f in axes(T, 2), k in 1:3

                    ref = X[:, T[k, f]]
                    @test maximum(abs, mb.coords0[:, mb.tris[k, f]] .- ref) < 1.0e-6
                    @test maximum(abs, ma.coords0[:, ma.tris[k, f]] .- ref) < 1.0e-12
                end
            end
        end

        @testset "Binary Header Starting with 'solid ' & >80-Byte Truncation" begin
            tricky_name = "solid tricky_binary_" * repeat("x", 90)
            p_tricky = joinpath(dir, "tricky.stl")
            write_stl(p_tricky, cube_x, cube_t; binary = true, solid_name = tricky_name)
            bytes = read(p_tricky)
            @test length(bytes) == 84 + 50 * size(cube_t, 2)
            @test startswith(String(bytes[1:80]), "solid tricky_binary_")

            mt = read_stl(p_tricky)
            @test size(mt.coords0, 2) == 8
            @test check_watertight_manifold(mt.tris) == 1
        end

        @testset "Exact Welding (weld_tol=0) & Cell-Boundary Straddling" begin
            p_asc = joinpath(dir, "cube_exact.stl")
            write_stl(p_asc, cube_x, cube_t; binary = false)
            m0 = read_stl(p_asc; weld_tol = 0.0)
            @test size(m0.coords0, 2) == 8
            @test check_watertight_manifold(m0.tris) == 1

            # Vertices at x = -0.4*tol and x = +0.4*tol straddle cell boundary x = 0.0.
            wtol = 1.0e-4
            p_straddle = joinpath(dir, "straddle.stl")
            write(
                p_straddle,
                """
                solid straddle
                  facet normal 0 0 1
                    outer loop
                      vertex -0.00004 0.0 0.0
                      vertex 1.0 0.0 0.0
                      vertex 0.0 1.0 0.0
                    endloop
                  endfacet
                  facet normal 0 0 1
                    outer loop
                      vertex 0.00004 0.0 0.0
                      vertex 0.0 1.0 0.0
                      vertex -1.0 0.0 0.0
                    endloop
                  endfacet
                endsolid straddle
                """
            )
            ms = read_stl(p_straddle; weld_tol = wtol)
            @test size(ms.coords0, 2) == 4
        end

        @testset "Error Handling on Invalid Inputs" begin
            @test_throws ArgumentError read_stl(joinpath(dir, "missing.stl"))

            p_empty = joinpath(dir, "empty.stl")
            write(p_empty, UInt8[])
            @test_throws ArgumentError read_stl(p_empty)

            p_zero_bin = joinpath(dir, "zero_bin.stl")
            buf_zero = zeros(UInt8, 84)
            write(p_zero_bin, buf_zero)
            @test_throws ArgumentError read_stl(p_zero_bin)

            p_trunc = joinpath(dir, "trunc.stl")
            write(p_trunc, rand(UInt8, 100))
            @test_throws ArgumentError read_stl(p_trunc)

            p_bad_asc = joinpath(dir, "bad_asc.stl")
            write(
                p_bad_asc,
                """
                solid bad
                  facet normal 0 0 1
                    outer loop
                      vertex 0 0 0
                      vertex 1 0 0
                    endloop
                  endfacet
                endsolid bad
                """
            )
            @test_throws ArgumentError read_stl(p_bad_asc)

            p_degen = joinpath(dir, "degen.stl")
            write(
                p_degen,
                """
                solid degen
                  facet normal 0 0 1
                    outer loop
                      vertex 0.0 0.0 0.0
                      vertex 1.0e-13 0.0 0.0
                      vertex 0.0 1.0 0.0
                    endloop
                  endfacet
                endsolid degen
                """
            )
            @test_throws ArgumentError read_stl(p_degen; weld_tol = 1.0e-12)

            p_out = joinpath(dir, "invalid_out.stl")
            @test_throws ArgumentError read_stl(p_degen; weld_tol = -1.0e-6)
            @test_throws ArgumentError read_stl(p_degen; scale = 0.0)
            @test_throws ArgumentError read_stl(p_degen; scale = -1.0e-3)
            @test_throws ArgumentError read_stl(p_degen; scale = NaN)
            @test_throws ArgumentError read_stl(p_degen; scale = Inf)
            @test_throws ArgumentError write_stl(p_out, zeros(2, 3), [1; 2; 3;;])
            @test_throws ArgumentError write_stl(p_out, zeros(3, 2), [1; 2; 3;;])
            @test_throws ArgumentError write_stl(p_out, zeros(3, 3), zeros(Int, 3, 0))
        end

        @testset "Unit Scaling Before Vertex Welding" begin
            p_mm = joinpath(dir, "cube_mm.stl")
            write_stl(p_mm, 1000.0 .* cube_x, cube_t; binary = false, solid_name = "mm")
            m_scaled = read_stl(p_mm; scale = 1.0e-3, weld_tol = 1.0e-9)
            @test size(m_scaled.coords0) == size(cube_x)
            @test check_watertight_manifold(m_scaled.tris) == 1
            for f in axes(cube_t, 2), k in 1:3

                ref = cube_x[:, cube_t[k, f]]
                @test maximum(abs, m_scaled.coords0[:, m_scaled.tris[k, f]] .- ref) <
                      1.0e-12
            end

            p_ovf = joinpath(dir, "cube_ovf.stl")
            write_stl(p_ovf, 1.0e20 .* cube_x, cube_t; binary = true, solid_name = "ovf")
            @test_throws ArgumentError read_stl(p_ovf; scale = 1.0e290)
        end
    end
end
