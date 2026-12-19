using Test
using HDF5: HDF5, attrs, h5open
using StaticArrays: StaticArrays
using MeshAmoeba

isdefined(@__MODULE__, :_write_cgns_string_node) ||
    include(joinpath(@__DIR__, "..", "helpers", "synthetic_cgns.jl"))

function _write_two_cube_conformal_cgns(
        path::AbstractString; include_internal_bc::Bool = true
)
    # Two stacked unit cubes sharing interface z = 1 (nodes 5,6,7,8):
    # Cell 1: [1,2,3,4, 5,6,7,8] (z in [0,1])
    # Cell 2: [5,6,7,8, 9,10,11,12] (z in [1,2])
    coords = Float64[0 1 1 0 0 1 1 0 0 1 1 0;
                     0 0 1 1 0 0 1 1 0 0 1 1;
                     0 0 0 0 1 1 1 1 2 2 2 2]
    conn = Int32[
        1, 2, 3, 4, 5, 6, 7, 8,
        5, 6, 7, 8, 9, 10, 11, 12
    ]
    h5open(path, "w") do f
        base = HDF5.create_group(f, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        base[" data"] = Int32[3, 3]
        z = HDF5.create_group(base, "Domain")
        attrs(z)["label"] = "Zone_t"
        z[" data"] = Int32[12, 2, 0]
        _write_cgns_string_node(z, "ZoneType", "ZoneType_t", "Unstructured")
        gc = HDF5.create_group(z, "GridCoordinates")
        attrs(gc)["label"] = "GridCoordinates_t"
        _write_cgns_coord_node(gc, "CoordinateX", coords[1, :])
        _write_cgns_coord_node(gc, "CoordinateY", coords[2, :])
        _write_cgns_coord_node(gc, "CoordinateZ", coords[3, :])

        sec_v = _write_cgns_int_node(z, "Vols", "Elements_t", Int32[17, 0])
        _write_cgns_int_node(sec_v, "ElementRange", "IndexRange_t", Int32[1, 2])
        _write_cgns_int_node(sec_v, "ElementConnectivity", "DataArray_t", conn)

        # Exterior faces (bottom and top) + shared internal face (5,6,7,8).
        quads = Int32[
            1, 4, 3, 2,
            9, 10, 11, 12,
            5, 6, 7, 8
        ]
        sec_f = _write_cgns_int_node(z, "Faces", "Elements_t", Int32[7, 0])
        _write_cgns_int_node(sec_f, "ElementRange", "IndexRange_t", Int32[3, 5])
        _write_cgns_int_node(sec_f, "ElementConnectivity", "DataArray_t", quads)

        zbc = HDF5.create_group(z, "ZoneBC")
        attrs(zbc)["label"] = "ZoneBC_t"
        bc_bot = _write_cgns_string_node(zbc, "bottom", "BC_t", "BCWall")
        _write_cgns_int_node(bc_bot, "PointRange", "IndexRange_t", Int32[3, 3])
        bc_top = _write_cgns_string_node(zbc, "top", "BC_t", "BCWall")
        _write_cgns_int_node(bc_top, "PointRange", "IndexRange_t", Int32[4, 4])
        if include_internal_bc
            bc_int = _write_cgns_string_node(zbc, "BlockInterface", "BC_t", "Null")
            _write_cgns_int_node(bc_int, "PointRange", "IndexRange_t", Int32[5, 5])
        end
    end
    return path
end

function _write_nonconformal_ggi_cgns(path::AbstractString)
    # Bottom cube z in [0,1] (nodes 1..8, top face = 5,6,7,8)
    # Top non-conformal 2x2 cube layer z in [1,2] (nodes 9..26, duplicate vertices on z=1)
    # Bottom faces of top 4 cells lie at z=1 and overlap face (5,6,7,8) with opposite normal!
    xs = Float64[]
    ys = Float64[]
    zs = Float64[]
    # 1..8: bottom cube
    for z in (0.0, 1.0), (x, y) in ((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0))

        push!(xs, x)
        push!(ys, y)
        push!(zs, z)
    end
    # 9..26: 3x3 grid at z=1 (9..17) and z=2 (18..26) -> 4 hexahedra
    for z in (1.0, 2.0), j in 0:2, i in 0:2
        push!(xs, 0.5 * i)
        push!(ys, 0.5 * j)
        push!(zs, z)
    end

    conn = Int32[1, 2, 3, 4, 5, 6, 7, 8]
    for j in 0:1, i in 0:1

        b1 = 9 + j * 3 + i
        b2 = b1 + 1
        b3 = b1 + 4
        b4 = b1 + 3
        append!(conn, Int32[b1, b2, b3, b4, b1 + 9, b2 + 9, b3 + 9, b4 + 9])
    end

    # Slit faces at z=1: side1 = [5,6,7,8], side2 = 4 quads of top layer bottom faces.
    s_quads = Int32[5, 6, 7, 8]
    for j in 0:1, i in 0:1

        b1 = 9 + j * 3 + i
        b2 = b1 + 1
        b3 = b1 + 4
        b4 = b1 + 3
        append!(s_quads, Int32[b1, b4, b3, b2])
    end

    h5open(path, "w") do f
        base = HDF5.create_group(f, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        base[" data"] = Int32[3, 3]
        z = HDF5.create_group(base, "GGI_Zone")
        attrs(z)["label"] = "Zone_t"
        z[" data"] = Int32[length(xs), 5, 0]
        _write_cgns_string_node(z, "ZoneType", "ZoneType_t", "Unstructured")
        gc = HDF5.create_group(z, "GridCoordinates")
        attrs(gc)["label"] = "GridCoordinates_t"
        _write_cgns_coord_node(gc, "CoordinateX", xs)
        _write_cgns_coord_node(gc, "CoordinateY", ys)
        _write_cgns_coord_node(gc, "CoordinateZ", zs)

        sec_v = _write_cgns_int_node(z, "Vols", "Elements_t", Int32[17, 0])
        _write_cgns_int_node(sec_v, "ElementRange", "IndexRange_t", Int32[1, 5])
        _write_cgns_int_node(sec_v, "ElementConnectivity", "DataArray_t", conn)

        sec_f = _write_cgns_int_node(z, "GGIFaces", "Elements_t", Int32[7, 0])
        _write_cgns_int_node(sec_f, "ElementRange", "IndexRange_t", Int32[6, 10])
        _write_cgns_int_node(sec_f, "ElementConnectivity", "DataArray_t", s_quads)

        zbc = HDF5.create_group(z, "ZoneBC")
        attrs(zbc)["label"] = "ZoneBC_t"
        bc1 = _write_cgns_string_node(zbc, "GGI_SIDE_1", "BC_t", "Null")
        _write_cgns_int_node(bc1, "PointRange", "IndexRange_t", Int32[6, 6])
        bc2 = _write_cgns_string_node(zbc, "GGI_SIDE_2", "BC_t", "Null")
        _write_cgns_int_node(bc2, "PointRange", "IndexRange_t", Int32[7, 10])
    end
    return path
end

@testset "Mesh Topology Validation & Internal/Non-Conformal Detection" begin
    @testset "Conformal Multi-Cell Zone & Internal Interface Stripping" begin
        mktempdir() do dir
            p = joinpath(dir, "two_cubes.cgns")
            _write_two_cube_conformal_cgns(p; include_internal_bc = true)
            mesh = read_mesh(CGNSReader(), p)
            reps = validate_mesh_topology(mesh)
            @test length(reps) == 1
            rep = only(reps)
            @test rep.is_conformal
            @test rep.n_exterior_faces == 10
            @test rep.n_interior_faces == 1
            @test rep.n_nonmanifold_faces == 0
            @test rep.n_orphan_patch_faces == 0
            @test rep.n_nonconformal_faces == 0
            @test isempty(rep.nonconformal_patch_pairs)
            @test rep.internal_interface_patches == ["BlockInterface"]
            @test isempty(rep.mixed_interface_patches)

            z_raw = get_zone(mesh, "Domain")
            z_stripped = strip_internal_interface_patches(z_raw; report = rep)
            @test Set(keys(z_stripped.patches)) == Set(["bottom", "top"])
            @test strip_internal_interface_patches(z_stripped) === z_stripped
        end
    end

    @testset "Non-Conformal GGI Slit Detection & Reader Rejection" begin
        mktempdir() do dir
            p = joinpath(dir, "ggi.cgns")
            _write_nonconformal_ggi_cgns(p)

            # Default check_conformal = true must reject non-conformal GGI slit meshes.
            @test_throws ErrorException read_mesh(CGNSReader(), p)

            # Inspectable when check_conformal = false.
            mesh = read_mesh(CGNSReader(), p; check_conformal = false)
            rep = validate_zone_topology(only(mesh.zones))
            @test !rep.is_conformal
            @test rep.n_nonconformal_faces >= 4
            @test ("GGI_SIDE_1", "GGI_SIDE_2") in rep.nonconformal_patch_pairs
        end
    end

    @testset "Orphan Patch Faces & Non-Manifold Faces" begin
        coords = [0.0 1.0 0.0 0.0 1.0 1.0;
                  0.0 0.0 1.0 0.0 1.0 0.0;
                  0.0 0.0 0.0 1.0 0.0 1.0]
        # Three tets all sharing face (1, 2, 3) -> non-manifold incidence = 3.
        zone_nm = UnstructuredZone{Float64}(
            "nm",
            coords,
            UInt8[CGNS_TETRA_4, CGNS_TETRA_4, CGNS_TETRA_4],
            [1, 2, 3, 4, 1, 3, 2, 5, 1, 2, 3, 6],
            [1, 5, 9, 13],
            Dict("orphan" => BoundaryPatch("orphan", UInt8[CGNS_TRI_3], [1, 4, 6], [1, 4]))
        )
        rep_nm = validate_zone_topology(zone_nm; check_nonconformal = false)
        @test !rep_nm.is_conformal
        @test rep_nm.n_nonmanifold_faces == 1
        @test rep_nm.n_orphan_patch_faces == 1
    end

    @testset "Mixed Internal/Exterior Interface Patch Detection" begin
        mktempdir() do dir
            p = joinpath(dir, "two_cubes_mixed.cgns")
            _write_two_cube_conformal_cgns(p; include_internal_bc = false)
            mesh = read_mesh(CGNSReader(), p)
            z = get_zone(mesh, "Domain")
            # Combine one exterior face (bottom: 1,4,3,2) and one interior face (5,6,7,8).
            mixed = BoundaryPatch(
                "MixedPatch",
                UInt8[CGNS_QUAD_4, CGNS_QUAD_4],
                [1, 4, 3, 2, 5, 6, 7, 8],
                [1, 5, 9]
            )
            z_mixed = UnstructuredZone{Float64}(
                z.name,
                z.coords,
                z.cell_types,
                z.cell_nodes,
                z.cell_offsets,
                Dict("MixedPatch" => mixed, "top" => z.patches["top"])
            )
            rep = validate_zone_topology(z_mixed; check_nonconformal = false)
            @test !rep.is_conformal
            @test rep.mixed_interface_patches == ["MixedPatch"]
            @test isempty(rep.internal_interface_patches)
        end
    end

    @testset "Concave Quad Point-In-Face Diagonal Selection" begin
        # Arrowhead quad with reflex vertex at q2 = (0.2, 0.2, 0.0).
        coords = [0.0 0.2 1.0 0.0;
                  0.0 0.2 0.0 1.0;
                  0.0 0.0 0.0 0.0]
        zone = UnstructuredZone{Float64}(
            "concave",
            coords,
            UInt8[],
            Int[],
            Int[1],
            Dict{String, BoundaryPatch}()
        )
        vids = (1, 2, 3, 4)
        # (0.3, 0.05) lies inside triangle (q1, q2, q3) outside the true concave quad!
        @test !MeshAmoeba._point_in_face(StaticArrays.SVector(0.3, 0.05, 0.0), zone, vids)
        # (0.1, 0.4) lies inside the true concave quad.
        @test MeshAmoeba._point_in_face(StaticArrays.SVector(0.1, 0.4, 0.0), zone, vids)
        # Rotate ordering so the reflex vertex is at q4 = (0.2, 0.2, 0.0).
        vids_rot = (3, 4, 1, 2)
        @test !MeshAmoeba._point_in_face(
            StaticArrays.SVector(0.3, 0.05, 0.0), zone, vids_rot
        )
        @test MeshAmoeba._point_in_face(
            StaticArrays.SVector(0.1, 0.4, 0.0), zone, vids_rot
        )
    end
end
