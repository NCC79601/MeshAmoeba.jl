using Test
using YAML
using StaticArrays: SVector
using MeshAmoeba

@testset "FFD, Design Variable & Turbomachinery YAML Config" begin
    @testset "Backward Compatibility with Absent Sections" begin
        @test isempty(parse_ref_geom_config(nothing))
        @test parse_ffd_config(nothing, nothing) === nothing
        @test isempty(parse_design_variables_config(nothing))
        @test isempty(parse_surface_constraints_config(nothing))
    end

    @testset "Nested Meridional + Blade FFD, VariableNGV & Mixing-Plane YAML Round-Trip" begin
        yml_text = """
        ref_geom:
          - name: hinge_axis
            type: axis
            origin: [0.0, 0.02, 0.0]
            direction: [0.0, 1.0, 0.0]
          - name: sym_plane
            type: plane
            origin: [0.0, 0.0, 0.0]
            normal: [0.0, 1.0, 0.0]
        ffd:
          blocks:
            - name: meridional
              type: meridional_2d
              dim: 2
              min: [-0.02, 0.06]
              max: [0.06, 0.11]
              n_cp: [5, 4]
              clamped_faces: [[1, 1], [0, 0]]
            - name: blade_box
              type: box
              dim: 3
              min: [-0.01, 0.06, -0.02]
              max: [0.02, 0.11, 0.02]
              n_cp: [4, 4, 3]
              parent: meridional
              nesting_mode: physical_additive
        turbomachinery:
          tip_clearance: 0.0005
          endwall_patches: [hub, shroud]
          mixing_plane_uv:
            - [0.5, 0.0]
            - [0.5, 0.5]
            - [0.5, 1.0]
          mixing_plane_patches: [outlet]
        design_variables:
          - name: shift_x
            type: local_shift
            target_indices: [1, 2, 3]
            direction: [1.0, 0.0, 0.0]
            scale: 0.01
            bounds: [-1.0, 1.0]
          - name: ngv_stagger
            type: rigid_axis_rotation
            target_indices: [1, 2, 3, 4]
            ref_axis: hinge_axis
            scale: 0.1
            bounds: [-2.0, 2.0]
        surface_constraints:
          - name: sym_mirror
            type: mirrored_cp
            ref_plane: sym_plane
            src_indices: [1, 2]
            mirror_indices: [3, 4]
            clamped_indices: [5]
          - name: floor_proj
            type: plane_projection
            ref_plane: sym_plane
            node_indices: [1, 2]
          - name: ew_proj
            type: endwall_projection
            patches: [hub, shroud]
          - name: mix_proj
            type: mixing_plane
            patches: [outlet]
        """
        raw = YAML.load(yml_text)

        refs = parse_ref_geom_config(raw["ref_geom"])
        @test length(refs) == 2
        reg = RefGeometryRegistry()
        for r in refs
            r.kind == :axis && register_ref!(reg, RefAxis(r.name, r.origin, r.vector))
            r.kind == :plane && register_ref!(reg, RefPlane(r.name, r.origin, r.vector))
        end

        fcfg = parse_ffd_config(raw["ffd"], raw["turbomachinery"])
        @test length(fcfg.blocks) == 2
        @test fcfg.blocks[1].dim == 2
        @test fcfg.couplings[2].parent_name == "meridional"
        @test fcfg.couplings[2].mode == :physical_additive
        @test fcfg.turbomachinery.tip_clearance == 0.0005
        @test size(fcfg.turbomachinery.mixing_plane_uv) == (2, 3)

        dvs = parse_design_variables_config(raw["design_variables"])
        @test [d.name for d in dvs] == ["shift_x", "ngv_stagger"]
        dv1 = build_design_variable(dvs[1]; ref_registry = reg)
        dv2 = build_design_variable(dvs[2]; ref_registry = reg)
        @test dv1 isa LocalShiftDV
        @test dv2 isa RigidAxisRotationDV
        @test_throws ConfigError build_design_variable(dvs[2])

        scs = parse_surface_constraints_config(raw["surface_constraints"])
        @test [s.kind for s in scs] ==
              [:mirrored_cp, :plane_projection, :endwall_projection, :mixing_plane]
        @test build_planar_constraint(scs[1]; ref_registry = reg) isa MirroredCPConstraint
        @test build_planar_constraint(scs[2]; ref_registry = reg) isa
              PlaneProjectionConstraint
        @test_throws ConfigError build_planar_constraint(scs[1])
        @test_throws ConfigError build_planar_constraint(scs[3]; ref_registry = reg)
    end

    @testset "Validation, Cross-Validation & Unknown Field Rejection" begin
        @test_throws ConfigError parse_ffd_config(
            Dict("blocks" => [Dict("name" => "a", "type" => "box", "n_cp" => [2, 2, 2],
            "degrees" => [3, 1, 1])])
        )
        @test_throws ConfigError parse_ffd_config(
            Dict("blocks" => [Dict("name" => "a", "type" => "box", "n_cp" => [4, 4, 4],
            "parent" => "missing")])
        )
        @test_throws ConfigError parse_ffd_config(
            Dict("blocks" => [Dict("name" => "a", "type" => "box", "n_cp" => [4, 4, 4],
            "bogus" => 1)])
        )
        @test_throws ConfigError parse_design_variables_config([
            Dict("name" => "d", "type" => "unknown", "target_indices" => [1])
        ])
        @test_throws ConfigError parse_design_variables_config([
            Dict("name" => "bad_bounds", "type" => "local_shift",
            "target_indices" => [1], "bounds" => [2.0, 1.0])
        ])
        @test_throws ConfigError parse_design_variables_config([
            Dict("name" => "empty_idx", "type" => "local_shift",
            "target_indices" => Int[])
        ])
        @test_throws ConfigError parse_surface_constraints_config([
            Dict("name" => "c", "type" => "mirrored_cp", "src_indices" => [1, 2],
            "mirror_indices" => [3], "normal" => [0.0, 1.0, 0.0])
        ])
        @test_throws ConfigError parse_ffd_config(
            nothing, Dict("tip_clearance" => -0.01)
        )

        # validate_config cross-checks ref_axis and ref_plane references.
        base_cfg = load_config(
            normpath(joinpath(
            @__DIR__, "..", "..", "examples", "SimpleEllipsoid", "config.yml"))
        )
        refs = parse_ref_geom_config([
            Dict("name" => "ax1", "type" => "axis", "origin" => [0.0, 0.0, 0.0],
                "direction" => [0.0, 1.0, 0.0]),
            Dict("name" => "pl1", "type" => "plane", "origin" => [0.0, 0.0, 0.0],
                "normal" => [0.0, 1.0, 0.0])
        ])
        dv_missing_axis = parse_design_variables_config([
            Dict("name" => "rot", "type" => "rigid_axis_rotation",
            "target_indices" => [1], "ref_axis" => "no_such_axis")
        ])
        @test_throws ConfigError validate_config(
            DeformationConfig(
            base_cfg.metadata, base_cfg.mesh, base_cfg.output,
            refs, nothing, dv_missing_axis, SurfaceConstraintConfig[]
        )
        )
        dv_wrong_kind = parse_design_variables_config([
            Dict("name" => "rot", "type" => "rigid_axis_rotation",
            "target_indices" => [1], "ref_axis" => "pl1")
        ])
        @test_throws ConfigError validate_config(
            DeformationConfig(
            base_cfg.metadata, base_cfg.mesh, base_cfg.output,
            refs, nothing, dv_wrong_kind, SurfaceConstraintConfig[]
        )
        )
        sc_missing_plane = parse_surface_constraints_config([
            Dict("name" => "proj", "type" => "plane_projection",
            "node_indices" => [1], "ref_plane" => "no_such_plane")
        ])
        @test_throws ConfigError validate_config(
            DeformationConfig(
            base_cfg.metadata, base_cfg.mesh, base_cfg.output,
            refs, nothing, DesignVarConfig[], sc_missing_plane
        )
        )
        sc_wrong_kind = parse_surface_constraints_config([
            Dict("name" => "proj", "type" => "plane_projection",
            "node_indices" => [1], "ref_plane" => "ax1")
        ])
        @test_throws ConfigError validate_config(
            DeformationConfig(
            base_cfg.metadata, base_cfg.mesh, base_cfg.output,
            refs, nothing, DesignVarConfig[], sc_wrong_kind
        )
        )
    end

    @testset "Target Zones/Patches YAML Round-Trip" begin
        yml_t = """
        blocks:
          - name: merid_shared
            type: meridional_2d
            dim: 2
            min: [0.0, 0.1]
            max: [1.0, 0.5]
            n_cp: [3, 2]
            target_zones: [R1, S1]
          - name: r1_box
            type: box
            dim: 3
            min: [0.0, -0.2, 0.1]
            max: [0.5, 0.2, 0.5]
            n_cp: [2, 2, 2]
            parent: merid_shared
            nesting_mode: param_space
            target_zones: [R1]
            target_patches: ["R1:Blade", "R1:BladeTip"]
        """
        fcfg = parse_ffd_config(YAML.load(yml_t), nothing)
        @test fcfg.blocks[1].target_zones == ["R1", "S1"]
        @test isempty(fcfg.blocks[1].target_patches)
        @test fcfg.blocks[2].target_zones == ["R1"]
        @test fcfg.blocks[2].target_patches == ["R1:Blade", "R1:BladeTip"]
    end

    @testset "Multi-Stage TipClearanceConfig Round-Trip" begin
        yml_tc = """
        tip_clearances:
          - endwall: shroud
            clearance: 0.0005
            patches: ["R1:Blade"]
          - endwall: hub
            clearance: 0.0003
            patches: ["S1:Blade"]
        endwall_patches: ["R1:Hub", "R1:Shroud", "S1:Hub", "S1:Shroud"]
        """
        fcfg = parse_ffd_config(YAML.load("blocks: []"), YAML.load(yml_tc))
        @test fcfg.turbomachinery !== nothing
        tcs = fcfg.turbomachinery.tip_clearances
        @test length(tcs) == 2
        @test tcs[1] == TipClearanceConfig(:shroud, 0.0005, ["R1:Blade"])
        @test tcs[2] == TipClearanceConfig(:hub, 0.0003, ["S1:Blade"])
        # Legacy compatibility when tip_clearances is absent
        yml_leg = """
        shroud_tip_clearance: 0.0004
        shroud_tip_patches: ["Blade"]
        """
        fcfg_leg = parse_ffd_config(YAML.load("blocks: []"), YAML.load(yml_leg))
        @test fcfg_leg.turbomachinery.shroud_tip_clearance == 0.0004
        @test fcfg_leg.turbomachinery.shroud_tip_patches == ["Blade"]
    end

    @testset "Bi-Cubic 2D Bezier, Legacy Compat & Container-Only 3D" begin
        yml_bc = """
        blocks:
          - name: merid_bc
            type: meridional_2d
            dim: 2
            min: [0.0, 0.1]
            max: [1.0, 0.5]
            n_cp: [7, 4]
            degrees: [3, 3]
            curve_type: bezier_hermite
          - name: merid_leg
            type: meridional_2d
            dim: 2
            min: [0.0, 0.1]
            max: [1.0, 0.5]
            n_cp: [7, 2]
            degrees: [3, 1]
            curve_type: bezier_hermite
          - name: wing_container
            type: box
            dim: 3
            min: [-1.0, -1.0, -1.0]
            max: [1.0, 1.0, 1.0]
            n_cp: [2, 2, 2]
            degrees: [1, 1, 1]
            container_only: true
        """
        fcfg = parse_ffd_config(YAML.load(yml_bc))
        @test fcfg.blocks[1].curve_type === :bezier_hermite
        @test fcfg.blocks[1].n_cp == [7, 4]
        @test fcfg.blocks[1].degrees == [3, 3]
        @test fcfg.blocks[2].degrees == [3, 1]
        @test fcfg.blocks[3].container_only == true
        d_ffd = MeshAmoeba._ffd_to_dict(fcfg)
        @test d_ffd["blocks"][3]["container_only"] == true
        @test !haskey(d_ffd["blocks"][1], "container_only")

        @test_throws ConfigError parse_ffd_config(
            Dict("blocks" => [Dict(
            "name" => "bad_2d_co", "type" => "meridional_2d", "dim" => 2,
            "min" => [0.0, 0.1], "max" => [1.0, 0.5],
            "n_cp" => [2, 2], "degrees" => [1, 1], "container_only" => true
        )])
        )
    end
end
