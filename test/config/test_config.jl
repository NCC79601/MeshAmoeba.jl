using Test
using LinearAlgebra: norm
using MeshAmoeba
using StaticArrays: SVector

@testset "Configuration Registry & YAML Loader" begin
    @testset "Self-Discovery Registry" begin
        @test "cgns" in available_names(AbstractMeshReader)
        @test "cgns_overwrite" in available_names(AbstractMeshWriter)
        @test "cartesian" in available_names(AbstractCoordinateSystem)
        @test "cylindrical" in available_names(AbstractCoordinateSystem)
        @test "rotational" in available_names(AbstractPeriodicityConfig)
        @test "translational" in available_names(AbstractPeriodicityConfig)
        @test "none" in available_names(AbstractPeriodicityConfig)
    end

    @testset "Schema v2 Strict BC Matrix & patch_bc_schema" begin
        # Schema v1 must be rejected with clear ConfigError
        mktempdir() do dir
            v1_path = joinpath(dir, "legacy_v1.yml")
            write(
                v1_path,
                """
                metadata:
                  name: "legacy_case"
                  schema_version: 1
                mesh:
                  reader: { type: "cgns", path: "dummy.cgns", unit: "m" }
                  patches:
                    wing: { kind: "wall", motion: "deform" }
                output:
                  directory: "out"
                """
            )
            @test_throws ConfigError load_config(v1_path)
        end

        # (mixing_plane, free) and Cartesian (boundary, slide) must be rejected
        mktempdir() do dir
            bad_mp = joinpath(dir, "bad_mp.yml")
            write(
                bad_mp,
                """
                metadata: { name: "bad_mp", schema_version: 2 }
                mesh:
                  coordinate_system:
                    type: cylindrical
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 1.0]
                  reader: { type: "cgns", path: "dummy.cgns", unit: "m" }
                  patches:
                    inlet: { kind: "mixing_plane", motion: "free" }
                output:
                  directory: "out"
                """
            )
            @test_throws ConfigError load_config(bad_mp)

            bad_cart_slide = joinpath(dir, "bad_cart_slide.yml")
            write(
                bad_cart_slide,
                """
                metadata: { name: "bad_cart_slide", schema_version: 2 }
                mesh:
                  reader: { type: "cgns", path: "dummy.cgns", unit: "m" }
                  patches:
                    inlet: { kind: "boundary", motion: "slide" }
                output:
                  directory: "out"
                """
            )
            @test_throws ConfigError load_config(bad_cart_slide)
        end

        # patch_bc_schema single source of truth & centralized schema version constants
        @test CURRENT_CONFIG_SCHEMA_VERSION == 2
        @test CURRENT_STATE_SCHEMA_VERSION == 1
        s_cart = patch_bc_schema(CartesianCoordSystem())
        @test s_cart["coordinate_system"] == "cartesian"
        @test !("slide" in s_cart["allowed_motions"]["boundary"])
        @test s_cart["default_motion"]["wall"] == "fixed"
        @test !haskey(s_cart["allowed_motions"], "mixing_plane")
        s_cyl = patch_bc_schema(
            CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        )
        @test s_cyl["coordinate_system"] == "cylindrical"
        @test "slide" in s_cyl["allowed_motions"]["boundary"]
        @test s_cyl["allowed_motions"]["mixing_plane"] == ["slide", "fixed"]
        @test s_cyl["default_motion"]["mixing_plane"] == "slide"
        @test s_cyl["default_motion"]["hub"] == "slide"
        @test s_cyl["default_motion"]["shroud"] == "slide"
    end

    @testset "Single-Zone YAML Loading" begin
        mktempdir() do dir
            yml_path = joinpath(dir, "wing.yml")
            write(
                yml_path,
                """
                metadata:
                  name: "crm_wing"
                  description: "Single-zone test"
                  schema_version: 2
                mesh:
                  reader:
                    type: "cgns"
                    path: "meshes/wing.cgns"
                    unit: "mm"
                  patches:
                    wing:     { kind: "wall", motion: "deform" }
                    farfield: { kind: "boundary", motion: "fixed" }
                    sym_y0:   { kind: "symmetry", motion: "slide" }
                  symmetry_planes:
                    - name: "sym_y0_plane"
                      origin: [0.0, 0.0, 0.0]
                      normal: [0.0, 2.0, 0.0]
                      patches: ["sym_y0"]
                output:
                  directory: "out"
                  cgns_export:
                    enabled: true
                    mode: "cgns_overwrite"
                    filename: "wing_def.cgns"
                  vtk_export:
                    enabled: true
                    surface: true
                    volume: false
                """
            )
            cfg = load_config(yml_path)
            @test cfg.metadata.name == "crm_wing"
            @test cfg.mesh.coordinate_system isa CartesianCoordSystem
            @test length(cfg.mesh.zones) == 1
            z = only(cfg.mesh.zones)
            @test z.name == "zone_1"
            @test z.unit_scale ≈ 1.0e-3
            @test length(z.patches) == 3
            @test z.periodicity isa NoPeriodicity
            @test length(z.symmetry_planes) == 1
            @test z.symmetry_planes[1].normal ≈ SVector(0.0, 1.0, 0.0)
            @test cfg.output.cgns_export
            @test cfg.output.cgns_writer isa CGNSOverwriteWriter
            @test cfg.output.vtk_export
        end
    end

    @testset "Multi-Zone Turbomachinery YAML Loading" begin
        mktempdir() do dir
            yml_path = joinpath(dir, "stage.yml")
            write(
                yml_path,
                """
                metadata:
                  name: "compressor_stage"
                mesh:
                  coordinate_system:
                    type: "cylindrical"
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 3.0]
                  reader:
                    type: "cgns"
                    path: "stage.cgns"
                    unit: "in"
                  zones:
                    - name: "rotor"
                      cgns_zone: "Rotor"
                      patches:
                        blade:    { kind: "wall", motion: "deform" }
                        hub:      { kind: "wall", motion: "deform" }
                        shroud:   { kind: "wall", motion: "deform" }
                        per_low:  { kind: "periodic", motion: "free", partner: "per_high" }
                        per_high: { kind: "periodic", motion: "free", partner: "per_low" }
                      periodicity:
                        type: "rotational"
                        n_blades: 36
                    - name: "stator"
                      cgns_zone: "Stator"
                      patches:
                        vane:     { kind: "wall", motion: "deform" }
                        inlet:    { kind: "boundary", motion: "fixed" }
                        outlet:   { kind: "boundary", motion: "free" }
                        per_a:    { kind: "periodic", motion: "free", partner: "per_b" }
                        per_b:    { kind: "periodic", motion: "free", partner: "per_a" }
                      periodicity:
                        type: "translational"
                        pitch_vector: [0.0, 0.05, 0.0]
                        window_periods: 3
                """
            )
            cfg = load_config(yml_path)
            @test cfg.mesh.coordinate_system isa CylindricalCoordSystem
            @test cfg.mesh.coordinate_system.axis ≈ SVector(0.0, 0.0, 1.0)
            @test length(cfg.mesh.zones) == 2
            @test cfg.mesh.zones[1].unit_scale ≈ 0.0254
            @test cfg.mesh.zones[1].periodicity isa RotationalPeriodicityConfig
            @test cfg.mesh.zones[1].periodicity.n_blades == 36
            @test cfg.mesh.zones[2].periodicity isa TranslationalPeriodicityConfig
            @test cfg.mesh.zones[2].periodicity.window_periods == 3
        end
    end

    @testset "Validation & Error Handling" begin
        @test_throws ConfigError load_config("/nonexistent/path/config.yml")
        mktempdir() do dir
            bad_yml = joinpath(dir, "bad_reader.yml")
            write(
                bad_yml,
                """
                mesh:
                  reader:
                    type: "unknown_format"
                    path: "a.cgns"
                """
            )
            @test_throws ConfigError load_config(bad_yml)

            bad_partner = joinpath(dir, "bad_partner.yml")
            write(
                bad_partner,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    p1: { kind: "periodic", motion: "free", partner: "p2" }
                    p2: { kind: "boundary", motion: "fixed" }
                """
            )
            @test_throws ConfigError load_config(bad_partner)

            bad_sym = joinpath(dir, "bad_sym.yml")
            write(
                bad_sym,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    wall: { kind: "boundary", motion: "fixed" }
                  symmetry_planes:
                    - name: "s"
                      normal: [0.0, 1.0, 0.0]
                      patches: ["wall"]
                """
            )
            @test_throws ConfigError load_config(bad_sym)

            # Non-orthogonal symmetry planes and >3 symmetry planes.
            bad_nonorth = joinpath(dir, "bad_nonorth.yml")
            write(
                bad_nonorth,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  symmetry_planes:
                    - name: "s1"
                      normal: [1.0, 0.0, 0.0]
                    - name: "s2"
                      normal: [1.0, 1.0, 0.0]
                """
            )
            @test_throws ConfigError load_config(bad_nonorth)

            # Rotational periodicity requires cylindrical coordinate system.
            bad_rot_cs = joinpath(dir, "bad_rot_cs.yml")
            write(
                bad_rot_cs,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    p1: { kind: "periodic", motion: "free", partner: "p2" }
                    p2: { kind: "periodic", motion: "free", partner: "p1" }
                  periodicity:
                    type: "rotational"
                    n_blades: 12
                """
            )
            @test_throws ConfigError load_config(bad_rot_cs)

            # Self-partnering, n_blades < 2, zero pitch, unknown unit, bad float/bool/output.
            bad_self_p = joinpath(dir, "bad_self_p.yml")
            write(
                bad_self_p,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    p1: { kind: "periodic", motion: "free", partner: "p1" }
                  periodicity:
                    type: "translational"
                    pitch_vector: [0.0, 1.0, 0.0]
                """
            )
            @test_throws ConfigError load_config(bad_self_p)

            bad_blades = joinpath(dir, "bad_blades.yml")
            write(
                bad_blades,
                """
                mesh:
                  coordinate_system:
                    type: "cylindrical"
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    p1: { kind: "periodic", motion: "free", partner: "p2" }
                    p2: { kind: "periodic", motion: "free", partner: "p1" }
                  periodicity:
                    type: "rotational"
                    n_blades: 1
                """
            )
            @test_throws ConfigError load_config(bad_blades)

            bad_pitch = joinpath(dir, "bad_pitch.yml")
            write(
                bad_pitch,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    p1: { kind: "periodic", motion: "free", partner: "p2" }
                    p2: { kind: "periodic", motion: "free", partner: "p1" }
                  periodicity:
                    type: "translational"
                    pitch_vector: [0.0, 0.0, 0.0]
                """
            )
            @test_throws ConfigError load_config(bad_pitch)

            bad_unit = joinpath(dir, "bad_unit.yml")
            write(
                bad_unit,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                    unit: "furlong"
                """
            )
            @test_throws ConfigError load_config(bad_unit)

            bad_dup_zone = joinpath(dir, "bad_dup_zone.yml")
            write(
                bad_dup_zone,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  zones:
                    - name: "z"
                      cgns_zone: "Z1"
                    - name: "z"
                      cgns_zone: "Z2"
                """
            )
            @test_throws ConfigError load_config(bad_dup_zone)

            bad_same_cgns_zone = joinpath(dir, "bad_same_cgns.yml")
            write(
                bad_same_cgns_zone,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  zones:
                    - name: "z1"
                      cgns_zone: "Z1"
                    - name: "z2"
                      cgns_zone: "Z1"
                """
            )
            @test_throws ConfigError load_config(bad_same_cgns_zone)

            bad_out = joinpath(dir, "bad_out.yml")
            write(
                bad_out,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                output:
                  cgns_export:
                    enabled: true
                    filename: ""
                """
            )
            @test_throws ConfigError load_config(bad_out)

            # Registry parser type errors (bool rejected as float, NaN rejected).
            @test_throws ConfigError MeshAmoeba._parse_float(true, "x")
            @test_throws ConfigError MeshAmoeba._parse_float(NaN, "x")
            @test_throws ConfigError MeshAmoeba._parse_int(true, "i")
            @test_throws ConfigError MeshAmoeba._parse_bool("maybe", "b")
            @test_throws ConfigError MeshAmoeba._parse_vec3([1.0, 2.0], "v")
        end
    end

    @testset "Patch Aliasing (`cgns_patch`)" begin
        @test source_patch_name(PatchConfig("blade", :wall, :deform)) == "blade"
        @test source_patch_name(PatchConfig("blade", "Passage.Blade", :wall, :deform)) ==
              "Passage.Blade"

        mktempdir() do dir
            alias_yml = joinpath(dir, "alias.yml")
            write(
                alias_yml,
                """
                mesh:
                  coordinate_system:
                    type: "cylindrical"
                  reader:
                    type: "cgns"
                    path: "stage.cgns"
                  periodicity:
                    type: "rotational"
                    n_blades: 12
                  patches:
                    blade:
                      cgns_patch: "Passage.Blade"
                      kind: "wall"
                      motion: "deform"
                    per_low:
                      cgns_patch: "Passage.PeriodicLow"
                      kind: "periodic"
                      motion: "free"
                      partner: "per_high"
                    per_high:
                      cgns_patch: "Passage.PeriodicHigh"
                      kind: "periodic"
                      motion: "free"
                      partner: "per_low"
                    symmetry:
                      cgns_patch: "Fluid.Enclosure.Symmetry"
                      kind: "symmetry"
                      motion: "slide"
                  symmetry_planes:
                    - name: "y_sym"
                      normal: [0.0, 1.0, 0.0]
                      patches: ["symmetry"]
                """
            )
            cfg = load_config(alias_yml)
            z = only(cfg.mesh.zones)
            pmap = Dict(p.name => p for p in z.patches)
            @test source_patch_name(pmap["blade"]) == "Passage.Blade"
            @test pmap["per_low"].partner == "per_high"
            @test source_patch_name(pmap["per_low"]) == "Passage.PeriodicLow"
            @test only(z.symmetry_planes).patches == ["symmetry"]

            # Reject duplicate source CGNS patch mapping within one zone.
            dup_src_yml = joinpath(dir, "dup_src.yml")
            write(
                dup_src_yml,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "a.cgns"
                  patches:
                    blade_a:
                      cgns_patch: "Passage.Blade"
                      kind: "wall"
                      motion: "deform"
                    blade_b:
                      cgns_patch: "Passage.Blade"
                      kind: "boundary"
                      motion: "fixed"
                """
            )
            @test_throws ConfigError load_config(dup_src_yml)
        end
    end

    @testset "Multi-Raw-Patch Union & Overlap Detection (`cgns_patches`)" begin
        pm = PatchConfig(
            "per_low", ["Passage PER1", "INBlock PER1"], :periodic, :free, "per_high"
        )
        @test source_patch_name(pm) == "Passage PER1"
        @test source_patch_names(pm) == ["Passage PER1", "INBlock PER1"]
        @test source_patch_names(PatchConfig("blade", :wall, :deform)) == ["blade"]
        @test source_patch_names(PatchConfig("blade", "RawBlade", :wall, :deform)) ==
              ["RawBlade"]

        mktempdir() do dir
            merge_yml = joinpath(dir, "merge.yml")
            write(
                merge_yml,
                """
                mesh:
                  reader:
                    type: "cgns"
                    path: "stage.cgns"
                  patches:
                    per_low:
                      cgns_patches: ["Passage PER1", "INBlock PER1"]
                      kind: "wall"
                      motion: "deform"
                    hub:
                      cgns_patch: "HubWall"
                      kind: "boundary"
                      motion: "fixed"
                """
            )
            cfg = load_config(merge_yml)
            z = only(cfg.mesh.zones)
            pmap = Dict(p.name => p for p in z.patches)
            @test source_patch_names(pmap["per_low"]) == ["Passage PER1", "INBlock PER1"]

            # Round-trip serialization preserves `cgns_patches`
            rt_yml = joinpath(dir, "merge_rt.yml")
            save_config(rt_yml, cfg)
            cfg2 = load_config(rt_yml)
            pmap2 = Dict(p.name => p for p in only(cfg2.mesh.zones).patches)
            @test source_patch_names(pmap2["per_low"]) == ["Passage PER1", "INBlock PER1"]
            @test source_patch_name(pmap2["hub"]) == "HubWall"

            # Reject both cgns_patch and cgns_patches on same entry
            both_yml = joinpath(dir, "both.yml")
            write(
                both_yml,
                """
                mesh:
                  reader: { type: "cgns", path: "a.cgns" }
                  patches:
                    p1:
                      cgns_patch: "A"
                      cgns_patches: ["A", "B"]
                      kind: "wall"
                      motion: "deform"
                """
            )
            @test_throws ConfigError load_config(both_yml)

            # Reject overlapping raw source claimed by two logical patches
            claim_yml = joinpath(dir, "claim.yml")
            write(
                claim_yml,
                """
                mesh:
                  reader: { type: "cgns", path: "a.cgns" }
                  patches:
                    p1: { cgns_patches: ["A", "B"], kind: "wall", motion: "deform" }
                    p2: { cgns_patch: "B", kind: "boundary", motion: "fixed" }
                """
            )
            @test_throws ConfigError load_config(claim_yml)
        end

        # Direct overlap detection and deduplicated merge test
        coords = Float64[0 1 0 1; 0 0 1 1; 0 0 0 0]
        p_a = BoundaryPatch("raw_a", UInt8[CGNS_TRI_3, CGNS_TRI_3], [1, 2, 3, 2, 4, 3], [
            1, 4, 7])
        p_b = BoundaryPatch("raw_b", UInt8[CGNS_TRI_3], [3, 2, 1], [1, 4]) # same face, reversed winding
        z_raw = UnstructuredZone{Float64}(
            "z", coords, UInt8[], Int[], Int[1],
            Dict("raw_a" => p_a, "raw_b" => p_b)
        )
        ov = detect_cgns_patch_overlaps(z_raw)
        @test ov["raw_a"] == [("raw_b", 1)]
        @test ov["raw_b"] == [("raw_a", 1)]

        zcfg = MeshZoneConfig(
            "z", "", CGNSReader(), "dummy.cgns", 1.0,
            [PatchConfig("merged", ["raw_a", "raw_b"], :wall, :deform)],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        z_merged = MeshAmoeba._apply_patch_aliases(z_raw, zcfg)
        @test haskey(z_merged.patches, "merged")
        @test n_faces(z_merged.patches["merged"]) == 2
        @test isempty(detect_cgns_patch_overlaps(z_merged))
    end

    @testset "Cross-Dimension 2D -> 3D FFD Coupling Round-Trip" begin
        mktempdir() do dir
            p = joinpath(dir, "cross_ffd.yml")
            write(
                p,
                """
                mesh:
                  coordinate_system: { type: cylindrical, origin: [0,0,0], axis: [0,0,1] }
                  reader: { type: cgns, path: "stage.cgns" }
                  patches: { blade: { kind: wall, motion: deform } }
                ffd:
                  blocks:
                    - { name: ffd_2d, type: meridional_2d, dim: 2, min: [0, 0.1], max: [1, 0.5], n_cp: [2, 2], bind: { zones: [zone_1] } }
                    - { name: ffd_3d, type: box, dim: 3, min: [0, -0.1, 0], max: [1, 0.5, 1], n_cp: [2, 2, 2], parent: ffd_2d, nesting_mode: physical_additive, bind: { patches: [blade] } }
                """
            )
            cfg = load_config(p)
            @test length(cfg.ffd.blocks) == 2
            rt = joinpath(dir, "cross_ffd_rt.yml")
            save_config(rt, cfg)
            cfg2 = load_config(rt)
            c2 = only(filter(c -> c.block_name == "ffd_3d", cfg2.ffd.couplings))
            @test c2.parent_name == "ffd_2d"
            @test c2.mode == :physical_additive
        end
    end

    @testset "PatchAtomSpec, cgns_atoms & Venn Partitioning" begin
        mktempdir() do dir
            p = joinpath(dir, "atoms.yml")
            write(
                p,
                """
                mesh:
                  reader: { type: cgns, path: "stage.cgns" }
                  patches:
                    hub_clean:
                      kind: boundary
                      motion: fixed
                      cgns_atoms:
                        - include: [raw_hub]
                          exclude: [raw_blade]
                    hub_junction:
                      kind: wall
                      motion: deform
                      cgns_atoms:
                        - include: [raw_hub, raw_blade]
                    blade_only:
                      kind: wall
                      motion: deform
                      cgns_atoms:
                        - include: [raw_blade]
                          exclude: [raw_hub]
                """
            )
            cfg = load_config(p)
            @test length(cfg.mesh.zones[1].patches) == 3
            by_name = Dict(pc.name => pc for pc in cfg.mesh.zones[1].patches)
            @test by_name["hub_clean"].cgns_atoms ==
                  [PatchAtomSpec(["raw_hub"], ["raw_blade"])]
            rt = joinpath(dir, "atoms_rt.yml")
            save_config(rt, cfg)
            cfg2 = load_config(rt)
            by_name2 = Dict(pc.name => pc for pc in cfg2.mesh.zones[1].patches)
            @test by_name2["hub_clean"].cgns_atoms ==
                  [PatchAtomSpec(["raw_hub"], ["raw_blade"])]
            @test by_name2["hub_junction"].cgns_atoms ==
                  [PatchAtomSpec(["raw_hub", "raw_blade"], String[])]

            # Mutual exclusivity with cgns_patch / cgns_patches
            p_bad = joinpath(dir, "atoms_bad.yml")
            write(
                p_bad,
                """
                mesh:
                  reader: { type: cgns, path: "stage.cgns" }
                  patches:
                    bad:
                      kind: wall
                      motion: deform
                      cgns_patch: raw_hub
                      cgns_atoms:
                        - include: [raw_hub]
                """
            )
            @test_throws ConfigError load_config(p_bad)

            # Empty include rejected
            p_empty = joinpath(dir, "atoms_empty.yml")
            write(
                p_empty,
                """
                mesh:
                  reader: { type: cgns, path: "stage.cgns" }
                  patches:
                    bad:
                      kind: wall
                      motion: deform
                      cgns_atoms:
                        - include: []
                """
            )
            @test_throws ConfigError load_config(p_empty)
        end

        # Synthetic zone with overlapping raw patches (faces 1..3, 2..4, and disjoint 5)
        coords = zeros(Float64, 3, 12)
        for i in 1:12
            coords[1, i] = Float64(i)
        end
        p_a = BoundaryPatch(
            "wall_a",
            UInt8[7, 7, 7],
            Int[1, 2, 3, 4, 2, 3, 4, 5, 3, 4, 5, 6],
            Int[1, 5, 9, 13]
        )
        p_b = BoundaryPatch(
            "wall_b",
            UInt8[7, 7, 7],
            Int[2, 3, 4, 5, 3, 4, 5, 6, 4, 5, 6, 7],
            Int[1, 5, 9, 13]
        )
        p_c = BoundaryPatch("wall_c", UInt8[7], Int[8, 9, 10, 11], Int[1, 5])
        zone = UnstructuredZone(
            "Z1", coords, UInt8[], Int[], Int[1],
            Dict("wall_a" => p_a, "wall_b" => p_b, "wall_c" => p_c)
        )
        parts = partition_cgns_patches(zone; preserved = ["wall_c"])
        @test sum(x -> x.n_faces, parts) == 5
        by_name = Dict(x.name => x for x in parts)
        @test haskey(by_name, "wall_c") && by_name["wall_c"].locked
        @test by_name["wall_c"].n_faces == 1
        @test any(x -> !x.locked && x.n_faces == 2 && length(x.atom.include_all) == 2, parts)
        @test any(
            x -> !x.locked && x.n_faces == 1 && x.atom.include_all == ["wall_a"] &&
                 x.atom.exclude_any == ["wall_b"],
            parts)
        @test any(
            x -> !x.locked && x.n_faces == 1 && x.atom.include_all == ["wall_b"] &&
                 x.atom.exclude_any == ["wall_a"],
            parts)

        @test_throws ArgumentError partition_cgns_patches(
            zone; preserved = ["wall_a", "wall_b"]
        )
        @test_throws ArgumentError partition_cgns_patches(zone; preserved = ["missing"])

        # Exact Venn evaluation inside `_apply_patch_aliases`
        zc = MeshZoneConfig(
            "Z1", "Z1", CGNSReader(), "dummy.cgns", 1.0,
            [
                PatchConfig(
                    "a_only", [PatchAtomSpec(["wall_a"], ["wall_b"])], :boundary, :fixed
                ),
                PatchConfig(
                    "ab_union",
                    [
                        PatchAtomSpec(["wall_a", "wall_b"], String[]),
                        PatchAtomSpec(["wall_c"], String[])
                    ],
                    :wall, :deform
                )
            ],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        aliased = MeshAmoeba._apply_patch_aliases(zone, zc)
        @test sort(collect(keys(aliased.patches))) == ["a_only", "ab_union"]
        @test n_faces(aliased.patches["a_only"]) == 1
        @test n_faces(aliased.patches["ab_union"]) == 3

        # Exclude-only raw patch stays preserved in passthrough
        zc_excl = MeshZoneConfig(
            "Z1", "Z1", CGNSReader(), "dummy.cgns", 1.0,
            [PatchConfig("a_only", [PatchAtomSpec(["wall_a"], ["wall_b"])], :boundary, :fixed)],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        aliased_excl = MeshAmoeba._apply_patch_aliases(zone, zc_excl)
        @test haskey(aliased_excl.patches, "wall_b")
        @test haskey(aliased_excl.patches, "wall_c")
        @test n_faces(aliased_excl.patches["a_only"]) == 1

        # Mixing cgns_atoms and legacy cgns_patch on the same raw patch is rejected
        zc_mix = MeshZoneConfig(
            "Z1", "Z1", CGNSReader(), "dummy.cgns", 1.0,
            [
                PatchConfig("legacy_a", "wall_a", :boundary, :fixed),
                PatchConfig("atom_a", [PatchAtomSpec(["wall_a"], ["wall_b"])], :wall, :deform)
            ],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        @test_throws ConfigError MeshAmoeba.validate_component(zc_mix, "zone")
        @test_throws ErrorException MeshAmoeba._apply_patch_aliases(zone, zc_mix)

        # Empty combined cgns_atoms patch (e.g., accidental intersection of disjoint patches) is rejected
        zc_empty = MeshZoneConfig(
            "Z1", "Z1", CGNSReader(), "dummy.cgns", 1.0,
            [
                PatchConfig(
                "bad_union",
                [PatchAtomSpec(["wall_a", "wall_c"], String[])],
                :wall, :deform
            )
            ],
            NoPeriodicity(), SymmetryPlaneConfig[]
        )
        err_empty = try
            MeshAmoeba._apply_patch_aliases(zone, zc_empty)
            nothing
        catch e
            e
        end
        @test err_empty isa ErrorException
        @test occursin("0 faces", sprint(showerror, err_empty))
        @test occursin("intersection", sprint(showerror, err_empty))
    end

    @testset "ZoneClearanceConfig & Schema v2 Strict Validation" begin
        mktempdir() do dir
            p = joinpath(dir, "tips.yml")
            write(
                p,
                """
                metadata:
                  name: tips_v2
                  schema_version: 2
                mesh:
                  coordinate_system: { type: cylindrical, origin: [0,0,0], axis: [0,0,1] }
                  reader: { type: cgns, path: "stage.cgns" }
                  zones:
                    - name: Z1
                      cgns_zone: Z1
                      patches:
                        blade:  { kind: wall, motion: deform }
                        hub:    { kind: hub, motion: slide }
                        shroud: { kind: shroud, motion: slide }
                      clearances:
                        - { endwall: shroud, patches: [blade], mode: prescribed, clearance: 0.0025 }
                        - { endwall: hub, patches: [blade], mode: preserve_baseline }
                    - name: Z2
                      cgns_zone: Z2
                      patches:
                        vane: { kind: wall, motion: deform }
                        hub:  { kind: hub, motion: slide }
                      clearances:
                        - { endwall: hub, patches: [vane], mode: prescribed, clearance: 0.0015 }
                ffd:
                  blocks:
                    - { name: ffd_2d, type: meridional_2d, dim: 2, min: [0, 0.1], max: [1, 0.5], n_cp: [2, 2], bind: { zones: [Z1, Z2] } }
                """
            )
            cfg = load_config(p)
            @test cfg.mesh.zones[1].clearances == [
                ZoneClearanceConfig(:shroud, "", ["blade"], :prescribed, 0.0025),
                ZoneClearanceConfig(:hub, "", ["blade"], :preserve_baseline, nothing)
            ]
            @test cfg.mesh.zones[2].clearances == [
                ZoneClearanceConfig(:hub, "", ["vane"], :prescribed, 0.0015)
            ]
            rt = joinpath(dir, "tips_rt.yml")
            save_config(rt, cfg)
            cfg2 = load_config(rt)
            @test cfg2.mesh.zones[1].clearances == cfg.mesh.zones[1].clearances
            @test cfg2.mesh.zones[2].clearances == cfg.mesh.zones[2].clearances

            # Reject negative clearance, legacy role, legacy turbomachinery, cylindrical kind in cartesian
            p_neg = joinpath(dir, "tips_neg.yml")
            write(p_neg, replace(read(p, String), "clearance: 0.0015" => "clearance: -0.001"))
            @test_throws ConfigError load_config(p_neg)

            p_role = joinpath(dir, "leg_role.yml")
            write(p_role, replace(read(p, String), "kind: wall, motion: deform" =>
                "ro" * "le: moving"))
            @test_throws ConfigError load_config(p_role)

            p_turbo = joinpath(dir, "leg_turbo.yml")
            write(p_turbo, read(p, String) *
                           "\nturbomachinery:\n  endwall_patches: [hub]\n")
            @test_throws ConfigError load_config(p_turbo)

            p_cart = joinpath(dir, "bad_cart.yml")
            write(
                p_cart,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    hub: { kind: hub, motion: slide }
                """
            )
            @test_throws ConfigError load_config(p_cart)

            p_incompat = joinpath(dir, "bad_motion.yml")
            write(
                p_incompat,
                """
                mesh:
                  coordinate_system: { type: cylindrical, origin: [0,0,0], axis: [0,0,1] }
                  reader: { type: cgns, path: "stage.cgns" }
                  patches:
                    hub: { kind: hub, motion: deform }
                """
            )
            @test_throws ConfigError load_config(p_incompat)

            # Per-block bind.free_exterior: valid subset of bind.patches, omitted when empty.
            p_fe = joinpath(dir, "free_ext_ok.yml")
            write(
                p_fe,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    nacelle: { kind: wall, motion: deform }
                    wing: { kind: wall, motion: deform }
                    pylon_free: { kind: wall, motion: free }
                    far: { kind: boundary, motion: fixed }
                ffd:
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind:
                        patches: ["wing", "nacelle"]
                        free_exterior: ["nacelle"]
                """
            )
            cfg_fe = load_config(p_fe)
            @test cfg_fe.ffd.blocks[1].bind.free_exterior == ["nacelle"]
            ps_fe = Dict(p.name => p for p in cfg_fe.mesh.zones[1].patches)
            @test ps_fe["pylon_free"].kind === :wall && ps_fe["pylon_free"].motion === :free
            ser_fe = config_to_dict(cfg_fe)
            @test ser_fe["ffd"]["blocks"][1]["bind"]["free_exterior"] == ["nacelle"]
            @test !haskey(ser_fe["ffd"], "free_exterior_patches")
            @test !haskey(ser_fe["mesh"]["patches"]["nacelle"], "free_exterior")

            # Empty bind.free_exterior omitted from serialized YAML.
            p_fe_empty = joinpath(dir, "free_ext_empty.yml")
            write(
                p_fe_empty,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["wing"] }
                """
            )
            cfg_fe0 = load_config(p_fe_empty)
            @test isempty(cfg_fe0.ffd.blocks[1].bind.free_exterior)
            @test !haskey(config_to_dict(cfg_fe0)["ffd"]["blocks"][1]["bind"], "free_exterior")

            # Legacy patch-level free_exterior and top-level ffd.free_exterior_patches are rejected.
            p_fe_legacy = joinpath(dir, "free_ext_legacy.yml")
            write(
                p_fe_legacy,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    nacelle: { kind: wall, motion: deform, free_exterior: true }
                """
            )
            @test_throws ConfigError load_config(p_fe_legacy)

            p_fe_top_legacy = joinpath(dir, "free_ext_top_legacy.yml")
            write(
                p_fe_top_legacy,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                ffd:
                  free_exterior_patches: ["wing"]
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["wing"] }
                """
            )
            @test_throws ConfigError load_config(p_fe_top_legacy)

            # bind.free_exterior not a subset of bind.patches, duplicate, or with container rejected.
            p_fe_bad = joinpath(dir, "free_ext_bad.yml")
            write(
                p_fe_bad,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                    nacelle: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["wing"], free_exterior: ["nacelle"] }
                """
            )
            @test_throws ConfigError load_config(p_fe_bad)

            p_fe_dup = joinpath(dir, "free_ext_dup.yml")
            write(
                p_fe_dup,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["wing"], free_exterior: ["wing", "wing"] }
                """
            )
            @test_throws ConfigError load_config(p_fe_dup)

            p_fe_cnt = joinpath(dir, "free_ext_cnt.yml")
            write(
                p_fe_cnt,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "b3"
                      type: "box"
                      dim: 3
                      min: [0.0, 0.0, 0.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true, free_exterior: ["wing"] }
                """
            )
            @test_throws ConfigError load_config(p_fe_cnt)

            # nesting_mode: rigid_translate round-trip & strict validation guards
            p_rt = joinpath(dir, "rigid_translate_ok.yml")
            write(
                p_rt,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    wing: { kind: wall, motion: deform }
                    nacelle: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "parent_root"
                      type: "box"
                      dim: 3
                      min: [-2.0, -2.0, -2.0]
                      max: [2.0, 2.0, 2.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: "child_rigid"
                      type: "box"
                      dim: 3
                      parent: "parent_root"
                      nesting_mode: "rigid_translate"
                      min: [-0.5, -0.5, -0.5]
                      max: [0.5, 0.5, 0.5]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      clamped_faces: [[0, 0], [0, 0], [0, 0]]
                      bind:
                        patches: ["nacelle"]
                        free_exterior: ["nacelle"]
                """
            )
            cfg_rt = load_config(p_rt)
            @test cfg_rt.ffd.couplings[2] ==
                  NestedCouplingConfig("child_rigid", "parent_root", :rigid_translate)
            ser_rt = joinpath(dir, "rigid_translate_rt.yml")
            save_config(ser_rt, cfg_rt)
            cfg_rt2 = load_config(ser_rt)
            @test cfg_rt2.ffd.couplings[2] ==
                  NestedCouplingConfig("child_rigid", "parent_root", :rigid_translate)

            # Reject root :rigid_translate
            p_rt_root = joinpath(dir, "rt_root.yml")
            write(
                p_rt_root,
                replace(
                    read(p_rt, String),
                    "parent: \"parent_root\"\n      nesting_mode: \"rigid_translate\"" => "nesting_mode: \"rigid_translate\""
                )
            )
            @test_throws ConfigError load_config(p_rt_root)

            # Reject non-zero clamped_faces on :rigid_translate
            p_rt_clamp = joinpath(dir, "rt_clamp.yml")
            write(
                p_rt_clamp,
                replace(
                    read(p_rt, String),
                    "clamped_faces: [[0, 0], [0, 0], [0, 0]]" => "clamped_faces: [[1, 0], [0, 0], [0, 0]]"
                )
            )
            @test_throws ConfigError load_config(p_rt_clamp)

            # Reject cross-dimension 2D -> 3D :rigid_translate
            p_rt_2d = joinpath(dir, "rt_2d.yml")
            write(
                p_rt_2d,
                """
                mesh:
                  name: "Z1"
                  coordinate_system: { type: cylindrical, origin: [0,0,0], axis: [0,0,1] }
                  reader: { type: cgns, path: "stage.cgns" }
                  patches:
                    blade: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "m2d"
                      type: "meridional_2d"
                      dim: 2
                      min: [0.0, 0.1]
                      max: [1.0, 0.5]
                      n_cp: [2, 2]
                      bind: { zones: ["Z1"] }
                    - name: "c3d"
                      type: "box"
                      dim: 3
                      parent: "m2d"
                      nesting_mode: "rigid_translate"
                      min: [-0.2, -0.2, -0.2]
                      max: [0.2, 0.2, 0.2]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["blade"] }
                """
            )
            @test_throws ConfigError load_config(p_rt_2d)

            # Reject :rigid_translate under non-root parent
            p_rt_nonroot = joinpath(dir, "rt_nonroot.yml")
            write(
                p_rt_nonroot,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    nacelle: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "p0"
                      type: "box"
                      dim: 3
                      min: [-2.0, -2.0, -2.0]
                      max: [2.0, 2.0, 2.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: "p1"
                      type: "box"
                      dim: 3
                      parent: "p0"
                      nesting_mode: "physical_additive"
                      min: [-1.0, -1.0, -1.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: "c2"
                      type: "box"
                      dim: 3
                      parent: "p1"
                      nesting_mode: "rigid_translate"
                      min: [-0.5, -0.5, -0.5]
                      max: [0.5, 0.5, 0.5]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["nacelle"] }
                """
            )
            @test_throws ConfigError load_config(p_rt_nonroot)

            # Reject grandchildren under a :rigid_translate parent
            p_rt_grand = joinpath(dir, "rt_grand.yml")
            write(
                p_rt_grand,
                """
                mesh:
                  coordinate_system: { type: cartesian }
                  reader: { type: cgns, path: "box.cgns" }
                  patches:
                    nacelle: { kind: wall, motion: deform }
                ffd:
                  blocks:
                    - name: "p0"
                      type: "box"
                      dim: 3
                      min: [-2.0, -2.0, -2.0]
                      max: [2.0, 2.0, 2.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: "c1"
                      type: "box"
                      dim: 3
                      parent: "p0"
                      nesting_mode: "rigid_translate"
                      min: [-1.0, -1.0, -1.0]
                      max: [1.0, 1.0, 1.0]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { container: true }
                    - name: "g2"
                      type: "box"
                      dim: 3
                      parent: "c1"
                      nesting_mode: "physical_additive"
                      min: [-0.5, -0.5, -0.5]
                      max: [0.5, 0.5, 0.5]
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      bind: { patches: ["nacelle"] }
                """
            )
            @test_throws ConfigError load_config(p_rt_grand)
        end
    end
end
