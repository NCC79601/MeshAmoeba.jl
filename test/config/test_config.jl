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

    @testset "Single-Zone YAML Loading" begin
        mktempdir() do dir
            yml_path = joinpath(dir, "wing.yml")
            write(
                yml_path,
                """
                metadata:
                  name: "crm_wing"
                  description: "Single-zone test"
                  schema_version: 1
                mesh:
                  reader:
                    type: "cgns"
                    path: "meshes/wing.cgns"
                    unit: "mm"
                  patches:
                    wing:     { role: "moving" }
                    farfield: { role: "fixed" }
                    sym_y0:   { role: "symmetry" }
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
                        blade:    { role: "moving" }
                        hub:      { role: "moving" }
                        shroud:   { role: "moving" }
                        per_low:  { role: "periodic", partner: "per_high" }
                        per_high: { role: "periodic", partner: "per_low" }
                      periodicity:
                        type: "rotational"
                        n_blades: 36
                    - name: "stator"
                      cgns_zone: "Stator"
                      patches:
                        vane:     { role: "moving" }
                        inlet:    { role: "fixed" }
                        outlet:   { role: "free" }
                        per_a:    { role: "periodic", partner: "per_b" }
                        per_b:    { role: "periodic", partner: "per_a" }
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
                    p1: { role: "periodic", partner: "p2" }
                    p2: { role: "fixed" }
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
                    wall: { role: "fixed" }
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
                    p1: { role: "periodic", partner: "p2" }
                    p2: { role: "periodic", partner: "p1" }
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
                    p1: { role: "periodic", partner: "p1" }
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
                    p1: { role: "periodic", partner: "p2" }
                    p2: { role: "periodic", partner: "p1" }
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
                    p1: { role: "periodic", partner: "p2" }
                    p2: { role: "periodic", partner: "p1" }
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
        @test source_patch_name(PatchConfig("blade", :moving, "")) == "blade"
        @test source_patch_name(PatchConfig("blade", "Passage.Blade", :moving, "")) ==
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
                      role: "moving"
                    per_low:
                      cgns_patch: "Passage.PeriodicLow"
                      role: "periodic"
                      partner: "per_high"
                    per_high:
                      cgns_patch: "Passage.PeriodicHigh"
                      role: "periodic"
                      partner: "per_low"
                    symmetry:
                      cgns_patch: "Fluid.Enclosure.Symmetry"
                      role: "symmetry"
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
                      role: "moving"
                    blade_b:
                      cgns_patch: "Passage.Blade"
                      role: "fixed"
                """
            )
            @test_throws ConfigError load_config(dup_src_yml)
        end
    end
end
