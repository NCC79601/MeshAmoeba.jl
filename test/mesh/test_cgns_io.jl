using Test
using HDF5: HDF5, attrs, h5open, read_attribute
using MeshAmoeba

isdefined(@__MODULE__, :create_synthetic_single_zone_cgns) ||
    include(joinpath(@__DIR__, "..", "helpers", "synthetic_cgns.jl"))

@testset "CGNS Reader & Lossless Overwrite Writer" begin
    @testset "Single-Zone CGNS Read (MIXED + ElementStartOffset + Float32)" begin
        mktempdir() do dir
            cgns_path = joinpath(dir, "single.cgns")
            create_synthetic_single_zone_cgns(
                cgns_path;
                coord_eltype = Float32,
                use_mixed_with_offsets = true,
                use_point_list = true
            )

            mesh = read_mesh(CGNSReader(), cgns_path; unit_scale = 0.001)
            @test n_zones(mesh) == 1
            @test zone_names(mesh) == ["FlowDomain"]
            @test total_nodes(mesh) == 12
            @test total_cells(mesh) == 4

            z = get_zone(mesh, "FlowDomain")
            @test n_nodes(z) == 12
            @test n_cells(z) == 4
            @test z.cell_types ==
                  UInt8[CGNS_HEXA_8, CGNS_PENTA_6, CGNS_PYRA_5, CGNS_TETRA_4]
            @test node_coord(z, 9)[1] ≈ 2.0e-3
            @test Set(keys(z.patches)) == Set(["hub", "shroud", "blade"])
            @test n_faces(z.patches["hub"]) == 1
            @test n_faces(z.patches["blade"]) == 2
        end
    end

    @testset "Multi-Zone CGNS Read, Alias Mapping & Lossless Overwrite Export" begin
        mktempdir() do dir
            src_cgns = joinpath(dir, "stage.cgns")
            create_synthetic_multizone_cgns(src_cgns)
            dst_cgns = joinpath(dir, "out", "stage_deformed.cgns")

            yml_path = joinpath(dir, "stage.yml")
            write(
                yml_path,
                """
                metadata:
                  name: "stage_test"
                mesh:
                  reader:
                    type: "cgns"
                    path: "stage.cgns"
                    unit: "mm"
                  zones:
                    - name: "rotor_alias"
                      cgns_zone: "Rotor"
                      patches:
                        blade: { role: "moving" }
                    - name: "stator_alias"
                      cgns_zone: "Stator"
                      patches:
                        blade: { role: "fixed" }
                output:
                  directory: "out"
                  cgns_export:
                    enabled: true
                    mode: "cgns_overwrite"
                    filename: "stage_deformed.cgns"
                """
            )
            cfg = load_config(yml_path)
            mesh = read_mesh(cfg)
            @test n_zones(mesh) == 2
            @test zone_names(mesh) == ["rotor_alias", "stator_alias"]

            # Perturb node coordinates in meters and verify round-trip back to millimeters.
            get_zone(mesh, "rotor_alias").coords[3, 5] += 0.25
            get_zone(mesh, "stator_alias").coords[1, 9] -= 0.5

            # Guard against accidental in-place clobber.
            @test_throws ArgumentError write_mesh(
                CGNSOverwriteWriter(), src_cgns, mesh; src_path = src_cgns
            )

            out_written = write_mesh(cfg, mesh)
            @test isfile(out_written)
            @test abspath(out_written) == abspath(dst_cgns)

            # Verify HDF5 coordinate types and untouched metadata/attributes.
            h5open(dst_cgns, "r") do f
                r_gc = f["Base"]["Rotor"]["GridCoordinates"]
                s_gc = f["Base"]["Stator"]["GridCoordinates"]
                @test eltype(r_gc["CoordinateX"][" data"]) == Float64
                @test eltype(s_gc["CoordinateX"][" data"]) == Float32
                @test read_attribute(f["Base"]["Rotor"]["UserDefinedData"], "tag") ==
                      "preserve_me"
                @test read(f["Base"]["Rotor"]["UserDefinedData"]["marker"]) == Int32[42, 99]
            end

            mesh_rt = read_mesh(cfg)
            # Re-reading `src_cgns` is unchanged; reading `dst_cgns` directly reflects perturbed coords.
            dst_mesh = read_mesh(CGNSReader(), dst_cgns; unit_scale = 1.0e-3)
            @test get_zone(dst_mesh, "Rotor").coords[3, 5] ≈
                  get_zone(mesh, "rotor_alias").coords[3, 5] atol = 1.0e-12
            @test get_zone(dst_mesh, "Stator").coords[1, 9] ≈
                  Float64(Float32(get_zone(mesh, "stator_alias").coords[1, 9] * 1.0e3)) *
                  1.0e-3 atol = 1.0e-6
            @test total_cells(mesh_rt) == 8
        end
    end

    @testset "Structured Zone Rejection & Missing Zone Error" begin
        mktempdir() do dir
            sc_path = joinpath(dir, "structured.cgns")
            create_synthetic_structured_cgns(sc_path)
            @test_throws ErrorException read_mesh(CGNSReader(), sc_path)

            mz_path = joinpath(dir, "multi.cgns")
            create_synthetic_multizone_cgns(mz_path)
            @test_throws ErrorException read_zone(CGNSReader(), mz_path)
            @test_throws ErrorException read_zone(
                CGNSReader(), mz_path; zone_name = "NonExistent"
            )
        end
    end

    @testset "Fallback Modes, 2D Datasets & Edge-Case Guards" begin
        mktempdir() do dir
            # 1. MIXED without ElementStartOffset, BAR_2 auxiliary section, no ZoneBC, 2D (n,1) coords.
            fallback_path = joinpath(dir, "fallback.cgns")
            h5open(fallback_path, "w") do f
                base = HDF5.create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                base[" data"] = Int32[3, 3]
                z = HDF5.create_group(base, "Z1")
                attrs(z)["label"] = "Zone_t"
                z[" data"] = Int32[4, 1, 0]
                _write_cgns_string_node(z, "ZoneType", "ZoneType_t", "Unstructured")
                gc = HDF5.create_group(z, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                for (cname, vals) in (
                    ("CoordinateX", [0.0, 1.0, 0.0, 0.0]),
                    ("CoordinateY", [0.0, 0.0, 1.0, 0.0]),
                    ("CoordinateZ", [0.0, 0.0, 0.0, 1.0])
                )
                    g = HDF5.create_group(gc, cname)
                    attrs(g)["label"] = "DataArray_t"
                    g[" data"] = reshape(vals, 4, 1)
                end
                sec_mix = _write_cgns_int_node(z, "MixedNoOff", "Elements_t", Int32[20, 0])
                _write_cgns_int_node(sec_mix, "ElementRange", "IndexRange_t", Int32[1, 1])
                _write_cgns_int_node(
                    sec_mix, "ElementConnectivity", "DataArray_t", Int32[10, 1, 2, 3, 4]
                )
                sec_bar = _write_cgns_int_node(z, "AuxBar", "Elements_t", Int32[3, 0])
                _write_cgns_int_node(sec_bar, "ElementRange", "IndexRange_t", Int32[2, 2])
                _write_cgns_int_node(
                    sec_bar, "ElementConnectivity", "DataArray_t", Int32[1, 2]
                )
                sec_tri = _write_cgns_int_node(z, "WallFaces", "Elements_t", Int32[5, 0])
                _write_cgns_int_node(sec_tri, "ElementRange", "IndexRange_t", Int32[3, 3])
                _write_cgns_int_node(
                    sec_tri, "ElementConnectivity", "DataArray_t", Int32[1, 2, 3]
                )
            end

            mesh_fb = read_mesh(CGNSReader(), fallback_path)
            @test total_cells(mesh_fb) == 1
            z_fb = get_zone(mesh_fb, "Z1")
            @test haskey(z_fb.patches, "WallFaces")
            @test n_faces(z_fb.patches["WallFaces"]) == 1

            # Write back into 2D (4, 1) coordinate datasets.
            z_fb.coords[1, 2] = 1.5
            dst_2d = joinpath(dir, "fallback_out.cgns")
            write_mesh(CGNSOverwriteWriter(), dst_2d, mesh_fb; src_path = fallback_path)
            mesh_fb2 = read_mesh(CGNSReader(), dst_2d)
            @test get_zone(mesh_fb2, "Z1").coords[1, 2] ≈ 1.5

            # Node count mismatch and duplicate target write errors.
            bad_zone = UnstructuredZone{Float64}(
                "Z1",
                zeros(Float64, 3, 2),
                UInt8[],
                Int[],
                Int[1],
                Dict{String, BoundaryPatch}()
            )
            @test_throws ErrorException write_mesh(
                CGNSOverwriteWriter(),
                joinpath(dir, "bad_len.cgns"),
                DeformableMesh(bad_zone);
                src_path = fallback_path
            )
            @test_throws ErrorException write_mesh(
                CGNSOverwriteWriter(),
                joinpath(dir, "dup.cgns"),
                mesh_fb;
                src_path = fallback_path,
                zone_mappings = [("Z1", "Z1", 1.0), ("Z1", "Z1", 1.0)]
            )

            # Reject BC_t with GridLocation == "Vertex".
            vertex_bc_path = joinpath(dir, "vertex_bc.cgns")
            cp(fallback_path, vertex_bc_path; force = true)
            h5open(vertex_bc_path, "r+") do f
                z = f["Base"]["Z1"]
                zbc = HDF5.create_group(z, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                bc = _write_cgns_string_node(zbc, "bad_bc", "BC_t", "BCWall")
                _write_cgns_string_node(bc, "GridLocation", "GridLocation_t", "Vertex")
                _write_cgns_int_node(bc, "PointRange", "IndexRange_t", Int32[1, 4])
            end
            @test_throws ErrorException read_mesh(CGNSReader(), vertex_bc_path)

            # Verify cgns_export = false returns nothing.
            yml_no_exp = joinpath(dir, "no_exp.yml")
            write(
                yml_no_exp,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "fallback.cgns"
                output:
                  cgns_export:
                    enabled: false
                """
            )
            cfg_no_exp = load_config(yml_no_exp)
            @test write_mesh(cfg_no_exp, mesh_fb) === nothing
        end
    end
end
