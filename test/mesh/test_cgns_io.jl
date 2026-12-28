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
                        blade: { kind: "wall", motion: "deform" }
                    - name: "stator_alias"
                      cgns_zone: "Stator"
                      patches:
                        blade: { kind: "boundary", motion: "fixed" }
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

            # Perturb node coordinates in meters (0.25 mm / 0.5 mm outward) and verify round-trip back to millimeters.
            get_zone(mesh, "rotor_alias").coords[3, 5] += 0.25e-3
            get_zone(mesh, "stator_alias").coords[1, 9] += 0.5e-3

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
                  1.0e-3 atol = 1.0e-9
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

    @testset "ANSYS MIXED Corrupt ElementStartOffset Fallback, Polyhedral Rejection & ADF Round-Trip" begin
        mktempdir() do dir
            # 1. Corrupt constant ElementStartOffset ([10, ...] / [5, ...]) inside MIXED sections.
            bad_off_path = joinpath(dir, "mixed_bad_offsets.cgns")
            h5open(bad_off_path, "w") do f
                base = HDF5.create_group(f, "BASE#1")
                attrs(base)["label"] = "CGNSBase_t"
                base[" data"] = Int32[3, 3]
                z = HDF5.create_group(base, "Z_MIXED")
                attrs(z)["label"] = "Zone_t"
                z[" data"] = Int32[5, 2, 0]
                _write_cgns_string_node(z, "ZoneType", "ZoneType_t", "Unstructured")
                gc = HDF5.create_group(z, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                _write_cgns_coord_node(gc, "CoordinateX", [0.0, 1.0, 0.0, 0.0, 1.0])
                _write_cgns_coord_node(gc, "CoordinateY", [0.0, 0.0, 1.0, 0.0, 1.0])
                _write_cgns_coord_node(gc, "CoordinateZ", [0.0, 0.0, 0.0, 1.0, 1.0])

                sec_v = _write_cgns_int_node(z, "SOLID", "Elements_t", Int32[20, 0])
                _write_cgns_int_node(sec_v, "ElementRange", "IndexRange_t", Int32[1, 2])
                _write_cgns_int_node(
                    sec_v,
                    "ElementConnectivity",
                    "DataArray_t",
                    Int32[10, 1, 2, 3, 4, 10, 2, 3, 5, 4]
                )
                # Repeating constant 10 mimics ANSYS ADF->HDF5 MIXED offset artifact.
                _write_cgns_int_node(
                    sec_v, "ElementStartOffset", "DataArray_t", Int32[10, 10, 10]
                )

                sec_s = _write_cgns_int_node(z, "WALL", "Elements_t", Int32[20, 0])
                _write_cgns_int_node(sec_s, "ElementRange", "IndexRange_t", Int32[3, 4])
                _write_cgns_int_node(
                    sec_s,
                    "ElementConnectivity",
                    "DataArray_t",
                    Int32[5, 1, 3, 2, 5, 1, 2, 4]
                )
                _write_cgns_int_node(
                    sec_s, "ElementStartOffset", "DataArray_t", Int32[5, 5, 5]
                )

                zbc = HDF5.create_group(z, "ZoneBC")
                attrs(zbc)["label"] = "ZoneBC_t"
                bc = _write_cgns_string_node(zbc, "WALL_2D", "BC_t", "BCWall")
                _write_cgns_string_node(bc, "GridLocation", "GridLocation_t", "FaceCenter")
                _write_cgns_int_node(bc, "PointList", "IndexArray_t", Int32[3, 4])
            end

            m_mixed = read_mesh(CGNSReader(), bad_off_path)
            z_mixed = get_zone(m_mixed, "Z_MIXED")
            @test n_cells(z_mixed) == 2
            @test z_mixed.cell_types == UInt8[CGNS_TETRA_4, CGNS_TETRA_4]
            @test n_faces(z_mixed.patches["WALL_2D"]) == 2

            # 2. Clear error on NGON_n (22) / NFACE_n (23) polyhedral sections.
            poly_path = joinpath(dir, "poly.cgns")
            h5open(poly_path, "w") do f
                base = HDF5.create_group(f, "Base")
                attrs(base)["label"] = "CGNSBase_t"
                base[" data"] = Int32[3, 3]
                z = HDF5.create_group(base, "PolyZone")
                attrs(z)["label"] = "Zone_t"
                z[" data"] = Int32[4, 1, 0]
                _write_cgns_string_node(z, "ZoneType", "ZoneType_t", "Unstructured")
                gc = HDF5.create_group(z, "GridCoordinates")
                attrs(gc)["label"] = "GridCoordinates_t"
                _write_cgns_coord_node(gc, "CoordinateX", [0.0, 1.0, 0.0, 0.0])
                _write_cgns_coord_node(gc, "CoordinateY", [0.0, 0.0, 1.0, 0.0])
                _write_cgns_coord_node(gc, "CoordinateZ", [0.0, 0.0, 0.0, 1.0])
                sec_p = _write_cgns_int_node(z, "Polyfaces", "Elements_t", Int32[22, 0])
                _write_cgns_int_node(sec_p, "ElementRange", "IndexRange_t", Int32[1, 1])
                _write_cgns_int_node(sec_p, "ElementConnectivity", "DataArray_t", Int32[1, 2, 3])
            end
            poly_err = try
                read_mesh(CGNSReader(), poly_path)
                nothing
            catch e
                e
            end
            @test poly_err isa ErrorException
            @test occursin("NGON_n", sprint(showerror, poly_err))

            # 3. Transparent ADF read + coordinate overwrite write preserving ADF & converting H5<->ADF.
            adf_src = joinpath(dir, "src_adf.cgns")
            create_synthetic_adf_cgns(adf_src)
            @test MeshAmoeba._is_adf_cgns(adf_src)

            m_adf = read_mesh(CGNSReader(), adf_src)
            z_adf = get_zone(m_adf, "Z1")
            @test n_cells(z_adf) == 1
            @test n_faces(z_adf.patches["WALL"]) == 1
            z_adf.coords[1, 2] += 0.25

            adf_dst = joinpath(dir, "dst_adf.cgns")
            write_mesh(CGNSOverwriteWriter(), adf_dst, m_adf; src_path = adf_src)
            @test MeshAmoeba._is_adf_cgns(adf_dst)

            m_adf_rt = read_mesh(CGNSReader(), adf_dst)
            @test get_zone(m_adf_rt, "Z1").coords[1, 2] ≈ 1.25

            h5_dst = joinpath(dir, "dst_h5.cgns")
            write_mesh(
                CGNSOverwriteWriter(),
                h5_dst,
                m_adf;
                src_path = adf_src,
                output_format = :hdf5
            )
            @test HDF5.ishdf5(h5_dst)
            @test get_zone(read_mesh(CGNSReader(), h5_dst), "Z1").coords[1, 2] ≈ 1.25

            adf_from_h5 = joinpath(dir, "from_h5_adf.cgns")
            write_mesh(
                CGNSOverwriteWriter(),
                adf_from_h5,
                m_adf;
                src_path = h5_dst,
                output_format = :adf
            )
            @test MeshAmoeba._is_adf_cgns(adf_from_h5)
            @test get_zone(read_mesh(CGNSReader(), adf_from_h5), "Z1").coords[1, 2] ≈ 1.25
        end
    end

    @testset "Patch Aliasing on Read & Lossless Round-Trip" begin
        mktempdir() do dir
            src_cgns = joinpath(dir, "single.cgns")
            create_synthetic_single_zone_cgns(src_cgns)
            dst_cgns = joinpath(dir, "out", "aliased.cgns")

            yml_ok = joinpath(dir, "alias_ok.yml")
            write(
                yml_ok,
                """
                metadata:
                  name: "alias_smoke"
                mesh:
                  name: "flow"
                  cgns_zone: "FlowDomain"
                  reader:
                    type: "cgns"
                    path: "single.cgns"
                  patches:
                    main_blade:
                      cgns_patch: "blade"
                      kind: "wall"
                      motion: "deform"
                    lower_wall:
                      cgns_patch: "hub"
                      kind: "boundary"
                      motion: "fixed"
                output:
                  directory: "out"
                  cgns_export:
                    enabled: true
                    mode: "cgns_overwrite"
                    filename: "aliased.cgns"
                """
            )
            cfg = load_config(yml_ok)
            mesh = read_mesh(cfg)
            z = get_zone(mesh, "flow")
            @test haskey(z.patches, "main_blade")
            @test haskey(z.patches, "lower_wall")
            @test haskey(z.patches, "shroud")
            @test !haskey(z.patches, "blade")
            @test !haskey(z.patches, "hub")
            @test z.patches["main_blade"].name == "main_blade"
            @test n_faces(z.patches["main_blade"]) == 2

            # Lossless CGNS export preserves original source patch names in file.
            out_path = write_mesh(cfg, mesh)
            @test isfile(out_path)
            @test abspath(out_path) == abspath(dst_cgns)
            raw_rt = read_mesh(CGNSReader(), out_path)
            @test Set(keys(get_zone(raw_rt, "FlowDomain").patches)) ==
                  Set(["hub", "shroud", "blade"])

            # Missing source CGNS patch throws descriptive error.
            yml_missing = joinpath(dir, "alias_missing.yml")
            write(
                yml_missing,
                """
                mesh:
                  name: "flow"
                  cgns_zone: "FlowDomain"
                  reader:
                    type: "cgns"
                    path: "single.cgns"
                  patches:
                    main_blade:
                      cgns_patch: "nonexistent_patch"
                      kind: "wall"
                      motion: "deform"
                """
            )
            @test_throws ErrorException read_mesh(load_config(yml_missing))

            # Alias colliding with an unmapped existing CGNS patch throws descriptive error.
            yml_collide = joinpath(dir, "alias_collide.yml")
            write(
                yml_collide,
                """
                mesh:
                  name: "flow"
                  cgns_zone: "FlowDomain"
                  reader:
                    type: "cgns"
                    path: "single.cgns"
                  patches:
                    shroud:
                      cgns_patch: "blade"
                      kind: "wall"
                      motion: "deform"
                """
            )
            @test_throws ErrorException read_mesh(load_config(yml_collide))
        end
    end
end
