using Test
using YAML
using MeshAmoeba

@testset "Constraints YAML Config" begin
    @testset "Absent section returns empty vector" begin
        @test isempty(parse_constraints_config(Dict{String, Any}()))
        @test isempty(parse_constraints_config(Dict{String, Any}("constraints" => nothing)))
    end

    @testset "All 7 supported constraint types round-trip" begin
        yaml_str = """
        constraints:
          - name: te_thickness_pt
            type: thickness_0d
            surface_patches: [blade]
            aggregation: raw
            relative: false
            sense: min
            min_value: 0.002
            projection_dir: [0.0, 1.0, 0.0]
            points:
              - [0.1, 0.0, 0.05]
          - name: spar_thickness_line
            type: thickness_1d
            surface_patches: [upper, lower]
            aggregation: ks
            ks_rho: 80.0
            relative: true
            sense: min
            min_value: 0.9
            projection_dir: [0.0, 0.0, 1.0]
            grid_samples: [12]
            points:
              - [0.2, 0.0, 0.0]
              - [0.8, 0.0, 0.0]
          - name: wing_thickness_grid
            type: thickness_2d
            surface_patches: [wing]
            aggregation: ks
            ks_rho: 50.0
            sense: max
            max_value: 0.25
            projection_dir: [0.0, 0.0, 1.0]
            grid_samples: [5, 4]
            points:
              - [0.1, 0.0, 0.0]
              - [0.9, 0.0, 0.0]
              - [0.1, 1.0, 0.0]
              - [0.9, 1.0, 0.0]
          - name: enclosed_vol
            type: gauss_volume
            surface_patches: [body]
            relative: true
            sense: min
            min_value: 1.0
          - name: tank_vol
            type: hexa_partial_volume
            surface_patches: [wing]
            relative: false
            sense: min
            min_value: 0.05
            plane_ref: cut_plane
            points:
              - [0.2, 0.1, 0.0]
              - [0.8, 0.1, 0.0]
              - [0.2, 0.9, 0.0]
              - [0.8, 0.9, 0.0]
          - name: wetted_area
            type: surface_area
            surface_patches: [body, wing]
            sense: max
            max_value: 12.5
          - name: le_curvature
            type: menger_curvature_sq
            surface_patches: [blade]
            aggregation: ks
            ks_rho: 40.0
            sense: max
            max_value: 500.0
            curve_ref: le_curve
            grid_samples: [20]
        """
        raw = YAML.load(yaml_str)
        cfgs = parse_constraints_config(raw)
        @test length(cfgs) == 7
        @test cfgs isa Vector{GeometricConstraintConfig{Float64}}

        @test cfgs[1].name == "te_thickness_pt"
        @test cfgs[1].type === :thickness_0d
        @test cfgs[1].surface_patches == ["blade"]
        @test cfgs[1].aggregation === :raw
        @test cfgs[1].ks_rho == 50.0
        @test cfgs[1].relative == false
        @test cfgs[1].sense === :min
        @test cfgs[1].has_min == true && cfgs[1].min_value == 0.002
        @test cfgs[1].has_max == false
        @test cfgs[1].projection_dir == [0.0, 1.0, 0.0]
        @test cfgs[1].points == [[0.1, 0.0, 0.05]]

        @test cfgs[2].type === :thickness_1d
        @test cfgs[2].aggregation === :ks
        @test cfgs[2].ks_rho == 80.0
        @test cfgs[2].relative == true
        @test cfgs[2].grid_samples == [12]
        @test length(cfgs[2].points) == 2

        @test cfgs[3].type === :thickness_2d
        @test cfgs[3].sense === :max
        @test cfgs[3].has_max == true && cfgs[3].max_value == 0.25
        @test cfgs[3].grid_samples == [5, 4]
        @test length(cfgs[3].points) == 4

        @test cfgs[4].type === :gauss_volume
        @test cfgs[4].relative == true

        @test cfgs[5].type === :hexa_partial_volume
        @test cfgs[5].plane_ref == "cut_plane"

        @test cfgs[6].type === :surface_area
        @test cfgs[6].surface_patches == ["body", "wing"]

        @test cfgs[7].type === :menger_curvature_sq
        @test cfgs[7].curve_ref == "le_curve"
        @test cfgs[7].grid_samples == [20]
    end

    @testset "Backward compatibility across all 9 showcase configs" begin
        examples_dir = normpath(joinpath(@__DIR__, "..", "..", "examples"))
        cases = sort!(filter(
            d -> isfile(joinpath(examples_dir, d, "config.yml")),
            readdir(examples_dir)
        ))
        @test length(cases) == 9
        for case in cases
            raw = YAML.load_file(joinpath(examples_dir, case, "config.yml"))
            @test isempty(parse_constraints_config(raw))
        end
    end

    @testset "Strict validation throws ConfigError" begin
        base = Dict{String, Any}(
            "name" => "c1",
            "type" => "surface_area",
            "surface_patches" => ["wall"]
        )
        wrap(x) = Dict{String, Any}("constraints" => x)

        # Not a list
        @test_throws ConfigError parse_constraints_config(wrap(Dict("a" => 1)))
        # Entry not a mapping
        @test_throws ConfigError parse_constraints_config(wrap(["bad"]))
        # Unknown key
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("extra_key" =>
            1))]))
        # Missing name / type / surface_patches
        @test_throws ConfigError parse_constraints_config(wrap([delete!(copy(base), "name")]))
        @test_throws ConfigError parse_constraints_config(wrap([delete!(copy(base), "type")]))
        @test_throws ConfigError parse_constraints_config(wrap([delete!(copy(base), "surface_patches")]))
        # Empty name / empty surface_patches
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("name" => "  "))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("surface_patches" => String[]))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("surface_patches" =>
            [""]))]))
        # Duplicate name
        @test_throws ConfigError parse_constraints_config(wrap([base, copy(base)]))
        # Invalid type
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("type" => "unknown_metric"))]))
        # Invalid aggregation / ks_rho / sense
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("aggregation" => "max"))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("ks_rho" =>
            0.0))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("ks_rho" =>
            -5.0))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("sense" => "equal"))]))
        # Invalid bounds
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("min_value" => 2.0, "max_value" => 1.0))]))
        # Invalid projection_dir (length != 3, zero norm)
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("projection_dir" => [1.0, 0.0]))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("projection_dir" => [0.0, 0.0, 0.0]))]))
        # Invalid grid_samples (non-positive, non-list)
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("grid_samples" =>
            [0]))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("grid_samples" =>
            [4, -2]))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("grid_samples" =>
            4))]))
        # Invalid points
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("points" =>
            [[0.0, 1.0]]))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(base, Dict("points" => "bad"))]))
        # Negative min_clearance
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("min_clearance" => -1.0e-3))]))
        # mode / obstacle_file rejected on non-obstacle constraint types
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("mode" => "keep_out"))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("obstacle_file" => "box.stl"))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("obstacle_scale" => 2.0))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("obstacle_unit" => "mm"))]))
        @test_throws ConfigError parse_constraints_config(wrap([merge(
            base, Dict("normalize_ks" => true))]))
    end

    @testset "Obstacle containment config & 16-arg/19-arg compatibility constructors" begin
        yaml_str = """
        constraints:
          - name: spar_keep_out
            type: obstacle_containment
            mode: keep_out
            surface_patches: [wing]
            obstacle_file: obstacles/spar.stl
            obstacle_unit: mm
            normalize_ks: true
            ks_rho: 80.0
            min_clearance: 0.005
          - name: battery_inside
            type: obstacle_containment
            mode: contain_inside
            surface_patches: [fuselage]
            obstacle_file: obstacles/battery.stl
            obstacle_scale: 0.5
            ks_rho: 60.0
        """
        cfgs = parse_constraints_config(YAML.load(yaml_str))
        @test length(cfgs) == 2
        @test cfgs[1].type === :obstacle_containment
        @test cfgs[1].mode === :keep_out
        @test cfgs[1].obstacle_file == "obstacles/spar.stl"
        @test cfgs[1].obstacle_unit == "mm"
        @test cfgs[1].obstacle_scale == 1.0e-3
        @test cfgs[1].normalize_ks == true
        @test cfgs[1].ks_rho == 80.0
        @test cfgs[1].min_clearance == 0.005

        @test cfgs[2].type === :obstacle_containment
        @test cfgs[2].mode === :contain_inside
        @test cfgs[2].obstacle_file == "obstacles/battery.stl"
        @test cfgs[2].obstacle_unit == ""
        @test cfgs[2].obstacle_scale == 0.5
        @test cfgs[2].normalize_ks == false
        @test cfgs[2].min_clearance == 0.0

        obs_base = Dict{String, Any}(
            "name" => "o1",
            "type" => "obstacle_containment",
            "surface_patches" => ["wall"],
            "mode" => "keep_out",
            "obstacle_file" => "obs.stl"
        )
        wrap(x) = Dict{String, Any}("constraints" => [x])
        @test_throws ConfigError parse_constraints_config(wrap(delete!(copy(obs_base), "mode")))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("mode" => "outside"))))
        @test_throws ConfigError parse_constraints_config(wrap(delete!(
            copy(obs_base), "obstacle_file")))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_file" => "   "))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("min_clearance" => -0.1))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_unit" => "mm", "obstacle_scale" => 1.0e-3))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_unit" => "parsec"))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_scale" => 0.0))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_scale" => -2.0))))
        @test_throws ConfigError parse_constraints_config(wrap(merge(
            obs_base, Dict("obstacle_scale" => "NaN"))))

        # 16-arg and 19-arg outer constructor backward compatibility
        compat16 = GeometricConstraintConfig{Float64}(
            "old16", :surface_area, ["wall"], :raw, 50.0, false, :min,
            false, 0.0, false, 0.0, Float64[], Int[], Vector{Float64}[], "", ""
        )
        @test compat16.mode === :none
        @test compat16.obstacle_file == ""
        @test compat16.min_clearance == 0.0
        @test compat16.obstacle_scale == 1.0
        @test compat16.obstacle_unit == ""
        @test compat16.normalize_ks == false

        compat19 = GeometricConstraintConfig{Float64}(
            "old19", :obstacle_containment, ["wall"], :raw, 50.0, false, :min,
            false, 0.0, false, 0.0, Float64[], Int[], Vector{Float64}[], "", "",
            :keep_out, "obs.stl", 0.01
        )
        @test compat19.obstacle_scale == 1.0
        @test compat19.obstacle_unit == ""
        @test compat19.normalize_ks == false

        # load_config resolves relative obstacle_file against dirname(abspath(cfg_path))
        mktempdir() do dir
            abs_obs = normpath(joinpath(dir, "abs_obs.stl"))
            cfg_path = joinpath(dir, "case.yml")
            write(
                cfg_path,
                """
                metadata:
                  name: obs_path_test
                  schema_version: 1
                mesh:
                  name: m1
                  cgns_zone: Z1
                  reader:
                    type: cgns
                    path: dummy.cgns
                    unit: m
                  patches:
                    wing:
                      kind: wall
                      motion: deform
                constraints:
                  - name: rel_obs
                    type: obstacle_containment
                    mode: keep_out
                    surface_patches: [wing]
                    obstacle_file: obstacles/spar.stl
                  - name: abs_obs
                    type: obstacle_containment
                    mode: contain_inside
                    surface_patches: [wing]
                    obstacle_file: $(abs_obs)
                """
            )
            cfg = load_config(cfg_path)
            @test length(cfg.constraints) == 2
            @test cfg.constraints[1].obstacle_file ==
                  normpath(joinpath(dir, "obstacles", "spar.stl"))
            @test cfg.constraints[2].obstacle_file == abs_obs
        end
    end
end
