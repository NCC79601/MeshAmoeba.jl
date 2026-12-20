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
    end
end
