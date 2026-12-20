using Test
using YAML
using StaticArrays
using MeshAmoeba

function _assert_cfg_eq(a::DeformationConfig, b::DeformationConfig)
    @test a.metadata.name == b.metadata.name
    @test a.metadata.description == b.metadata.description
    @test a.metadata.schema_version == b.metadata.schema_version
    @test typeof(a.mesh.coordinate_system) == typeof(b.mesh.coordinate_system)
    if a.mesh.coordinate_system isa CylindricalCoordSystem
        @test a.mesh.coordinate_system.origin ≈ b.mesh.coordinate_system.origin
        @test a.mesh.coordinate_system.axis ≈ b.mesh.coordinate_system.axis
    end
    @test length(a.mesh.zones) == length(b.mesh.zones)
    for (za, zb) in zip(a.mesh.zones, b.mesh.zones)
        @test za.name == zb.name
        @test za.cgns_zone == zb.cgns_zone
        @test za.mesh_file == zb.mesh_file
        @test za.unit_scale ≈ zb.unit_scale
        @test length(za.patches) == length(zb.patches)
        for (pa, pb) in zip(za.patches, zb.patches)
            @test pa == pb
        end
        @test typeof(za.periodicity) == typeof(zb.periodicity)
        @test length(za.symmetry_planes) == length(zb.symmetry_planes)
        for (sa, sb) in zip(za.symmetry_planes, zb.symmetry_planes)
            @test sa.name == sb.name
            @test sa.origin ≈ sb.origin
            @test sa.normal ≈ sb.normal
            @test sa.patches == sb.patches
        end
    end
    @test a.output.directory == b.output.directory
    @test a.output.cgns_export == b.output.cgns_export
    @test a.output.cgns_filename == b.output.cgns_filename
    @test a.output.vtk_export == b.output.vtk_export
    @test a.output.vtk_surface == b.output.vtk_surface
    @test a.output.vtk_volume == b.output.vtk_volume
    @test length(a.ref_geom) == length(b.ref_geom)
    for (ra, rb) in zip(a.ref_geom, b.ref_geom)
        @test ra.name == rb.name && ra.kind === rb.kind
        @test ra.origin ≈ rb.origin && ra.vector ≈ rb.vector
        @test ra.points ≈ rb.points && ra.dependencies == rb.dependencies
    end
    @test length(a.design_variables) == length(b.design_variables)
    for (da, db) in zip(a.design_variables, b.design_variables)
        @test da.name == db.name && da.kind === db.kind
        @test da.target_indices == db.target_indices && da.components == db.components
        @test da.origin ≈ db.origin && da.axis ≈ db.axis && da.ref_axis == db.ref_axis
        @test da.scale ≈ db.scale && da.scale_mask ≈ db.scale_mask
        @test da.bounds == db.bounds
    end
    @test length(a.surface_constraints) == length(b.surface_constraints)
    for (sa, sb) in zip(a.surface_constraints, b.surface_constraints)
        @test sa.name == sb.name && sa.kind === sb.kind
        @test sa.patch_names == sb.patch_names
        @test sa.src_indices == sb.src_indices && sa.mirror_indices == sb.mirror_indices
        @test sa.clamped_indices == sb.clamped_indices &&
              sa.node_indices == sb.node_indices
        @test sa.origin ≈ sb.origin && sa.normal ≈ sb.normal && sa.ref_plane == sb.ref_plane
    end
    @test (a.ffd === nothing) == (b.ffd === nothing)
    if a.ffd !== nothing
        @test length(a.ffd.blocks) == length(b.ffd.blocks)
        for (ba, bb) in zip(a.ffd.blocks, b.ffd.blocks)
            @test ba.name == bb.name && ba.kind === bb.kind && ba.dim == bb.dim
            @test ba.bmin ≈ bb.bmin && ba.bmax ≈ bb.bmax
            @test ba.n_cp == bb.n_cp && ba.degrees == bb.degrees
            @test ba.clamped_faces == bb.clamped_faces
            @test (ba.control_points === nothing) == (bb.control_points === nothing)
            if ba.control_points !== nothing
                @test ba.control_points ≈ bb.control_points
            end
        end
        @test a.ffd.couplings == b.ffd.couplings
        @test (a.ffd.turbomachinery === nothing) == (b.ffd.turbomachinery === nothing)
        if a.ffd.turbomachinery !== nothing
            ta, tb = a.ffd.turbomachinery, b.ffd.turbomachinery
            @test ta.tip_clearance == tb.tip_clearance
            @test ta.tip_clearance_profile ≈ tb.tip_clearance_profile
            @test ta.endwall_patches == tb.endwall_patches
            @test ta.mixing_plane_uv ≈ tb.mixing_plane_uv
            @test ta.mixing_plane_patches == tb.mixing_plane_patches
        end
    end
    @test (a.idwarp === nothing) == (b.idwarp === nothing)
    if a.idwarp !== nothing
        ia, ib = a.idwarp, b.idwarp
        @test ia.rotation_extractor === ib.rotation_extractor
        @test ia.a_exp ≈ ib.a_exp && ia.b_exp ≈ ib.b_exp && ia.alpha ≈ ib.alpha
        @test ia.l_def_factor ≈ ib.l_def_factor && ia.leaf_size == ib.leaf_size
        @test ia.error_tol ≈ ib.error_tol && ia.pushup_mode === ib.pushup_mode
        @test ia.n_chunks == ib.n_chunks
        @test (ia.endwall_follow === nothing) == (ib.endwall_follow === nothing)
        if ia.endwall_follow !== nothing
            ea, eb = ia.endwall_follow, ib.endwall_follow
            @test ea.mode === eb.mode && ea.metric === eb.metric
            @test ea.local_rotation_2d == eb.local_rotation_2d &&
                  ea.alpha_2d ≈ eb.alpha_2d
            @test ea.freeze_u_on_patches == eb.freeze_u_on_patches
            @test ea.freeze_theta_on_patches == eb.freeze_theta_on_patches
        end
    end
    @test length(a.constraints) == length(b.constraints)
    for (ca, cb) in zip(a.constraints, b.constraints)
        @test ca.name == cb.name && ca.type === cb.type
        @test ca.surface_patches == cb.surface_patches
        @test ca.aggregation === cb.aggregation && ca.ks_rho ≈ cb.ks_rho
        @test ca.relative == cb.relative && ca.sense === cb.sense
        @test ca.has_min == cb.has_min && ca.min_value ≈ cb.min_value
        @test ca.has_max == cb.has_max && ca.max_value ≈ cb.max_value
        @test ca.projection_dir ≈ cb.projection_dir && ca.grid_samples == cb.grid_samples
        @test length(ca.points) == length(cb.points)
        @test all(((p, q),) -> p ≈ q, zip(ca.points, cb.points))
        @test ca.curve_ref == cb.curve_ref && ca.plane_ref == cb.plane_ref
        @test ca.mode === cb.mode && ca.obstacle_file == cb.obstacle_file
        @test ca.min_clearance ≈ cb.min_clearance
        @test ca.obstacle_scale ≈ cb.obstacle_scale &&
              ca.obstacle_unit == cb.obstacle_unit
        @test ca.normalize_ks == cb.normalize_ks
    end
end

@testset "YAML Config Serializer Round-Trip" begin
    @testset "All 9 Showcase Example Configs Lossless Round-Trip" begin
        examples_dir = normpath(joinpath(@__DIR__, "..", "..", "examples"))
        cases = sort!(filter(
            d -> isfile(joinpath(examples_dir, d, "config.yml")),
            readdir(examples_dir)
        ))
        @test length(cases) == 9
        mktempdir() do tmp
            for case in cases
                orig = load_config(joinpath(examples_dir, case, "config.yml"))
                out_path = joinpath(tmp, case, "roundtrip.yml")
                @test save_config(out_path, orig) == abspath(out_path)
                rt = load_config(out_path)
                _assert_cfg_eq(orig, rt)
            end
        end
    end

    @testset "Comprehensive Multi-Zone Config & Relativize" begin
        mktempdir() do tmp
            cfg_path = joinpath(tmp, "sub", "full_case.yml")
            mkpath(dirname(cfg_path))
            write(
                cfg_path,
                """
                metadata:
                  name: full_multizone
                  description: Exercises every YAML subsystem.
                  schema_version: 1
                mesh:
                  coordinate_system:
                    type: cylindrical
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 1.0]
                  zones:
                    - name: rotor
                      cgns_zone: R1
                      reader:
                        type: cgns
                        path: meshes/r1.cgns
                        unit: mm
                      periodicity:
                        type: rotational
                        n_blades: 15
                      patches:
                        blade:
                          cgns_patch: BLADE_RAW
                          role: moving
                        per1:
                          role: periodic
                          partner: per2
                        per2:
                          role: periodic
                          partner: per1
                        sym:
                          role: symmetry
                        inlet:
                          role: fixed
                      symmetry_planes:
                        - name: z_sym
                          origin: [0.0, 0.0, 0.0]
                          normal: [0.0, 0.0, 1.0]
                          patches: [sym]
                    - name: duct
                      cgns_zone: D1
                      reader:
                        type: cgns
                        path: meshes/d1.cgns
                        unit: m
                      periodicity:
                        type: translational
                        pitch_vector: [0.2, 0.0, 0.0]
                        window_periods: 2
                      patches:
                        wall:
                          role: free
                        p1:
                          role: periodic
                          partner: p2
                        p2:
                          role: periodic
                          partner: p1
                output:
                  directory: out
                  cgns_export:
                    enabled: true
                    mode: cgns_overwrite
                    filename: deformed.cgns
                  vtk_export:
                    enabled: true
                    surface: true
                    volume: false
                ref_geom:
                  - name: p0
                    type: point
                    coords: [0.1, 0.2, 0.3]
                  - name: hinge
                    type: axis
                    origin: [0.0, 0.0, 0.0]
                    direction: [0.0, 1.0, 0.0]
                  - name: mid_plane
                    type: plane
                    origin: [0.0, 0.0, 0.0]
                    normal: [0.0, 1.0, 0.0]
                  - name: le_curve
                    type: curve
                    points:
                      - [0.0, 0.0, 0.0]
                      - [0.0, 0.1, 0.05]
                ffd:
                  blocks:
                    - name: merid
                      type: meridional_2d
                      dim: 2
                      min: [-0.02, 0.06]
                      max: [0.06, 0.11]
                      n_cp: [4, 3]
                      degrees: [2, 2]
                      clamped_faces: [[1, 1], [0, 0]]
                    - name: blade_box
                      type: box
                      dim: 3
                      min: [-0.01, 0.06, -0.02]
                      max: [0.02, 0.11, 0.02]
                      n_cp: [3, 3, 2]
                      degrees: [2, 2, 1]
                      parent: merid
                      nesting_mode: physical_additive
                    - name: explicit_cp
                      type: control_points
                      dim: 3
                      n_cp: [2, 2, 2]
                      degrees: [1, 1, 1]
                      control_points:
                        - [0.0, 0.0, 0.0]
                        - [1.0, 0.0, 0.0]
                        - [0.0, 1.0, 0.0]
                        - [1.0, 1.0, 0.0]
                        - [0.0, 0.0, 1.0]
                        - [1.0, 0.0, 1.0]
                        - [0.0, 1.0, 1.0]
                        - [1.0, 1.0, 1.0]
                turbomachinery:
                  tip_clearance: 0.0005
                  endwall_patches: [inlet]
                  mixing_plane_uv:
                    - [0.5, 0.0]
                    - [0.5, 1.0]
                  mixing_plane_patches: [wall]
                design_variables:
                  - name: dv_bare
                    type: bare_cp
                    target_indices: [1, 2]
                    components: [1, 3]
                    scale: 0.01
                    bounds: [-1.0, 1.0]
                  - name: dv_shift
                    type: local_shift
                    target_indices: [1, 2]
                    axis: [1.0, 0.0, 0.0]
                  - name: dv_twist
                    type: section_twist
                    target_indices: [1, 2, 3]
                    origin: [0.0, 0.0, 0.0]
                    axis: [0.0, 0.0, 1.0]
                    scale: 0.05
                  - name: dv_scale
                    type: section_scale
                    target_indices: [1, 2, 3]
                    origin: [0.0, 0.0, 0.0]
                    scale_mask: [1.0, 0.5, 1.0]
                  - name: dv_rot
                    type: rigid_axis_rotation
                    target_indices: [1, 2]
                    ref_axis: hinge
                surface_constraints:
                  - name: sc_mir
                    type: mirrored_cp
                    src_indices: [1]
                    mirror_indices: [2]
                    ref_plane: mid_plane
                  - name: sc_proj
                    type: plane_projection
                    node_indices: [1, 2]
                    ref_plane: mid_plane
                  - name: sc_ew
                    type: endwall_projection
                    patches: [inlet]
                  - name: sc_mp
                    type: mixing_plane
                    patches: [wall]
                idwarp:
                  rotation_extractor: procrustes
                  a_exp: 3.0
                  b_exp: 5.0
                  alpha: 0.25
                  l_def_factor: 1.0
                  leaf_size: 8
                  error_tol: 1.0e-3
                  pushup_mode: area_weighted
                  n_chunks: 4
                  endwall_follow:
                    mode: idw_2d
                    metric: conformal
                    local_rotation_2d: true
                    alpha_2d: 0.2
                    freeze_u_on_patches: [inlet]
                constraints:
                  - name: c_t2
                    type: thickness_2d
                    surface_patches: [blade]
                    aggregation: ks
                    ks_rho: 40.0
                    sense: min
                    min_value: 0.001
                    projection_dir: [0.0, 1.0, 0.0]
                    grid_samples: [3, 3]
                    points:
                      - [0.0, 0.0, 0.0]
                      - [0.1, 0.0, 0.0]
                      - [0.0, 0.0, 0.1]
                      - [0.1, 0.0, 0.1]
                  - name: c_obs_unit
                    type: obstacle_containment
                    mode: keep_out
                    surface_patches: [blade]
                    obstacle_file: obs/spar.stl
                    obstacle_unit: mm
                    normalize_ks: true
                    min_clearance: 0.002
                    ks_rho: 80.0
                  - name: c_obs_scale
                    type: obstacle_containment
                    mode: contain_inside
                    surface_patches: [wall]
                    obstacle_file: obs/box.stl
                    obstacle_scale: 0.5
                """
            )
            orig = load_config(cfg_path)
            saved_abs = joinpath(tmp, "out_abs", "saved.yml")
            save_config(saved_abs, orig; relativize = false)
            rt_abs = load_config(saved_abs)
            _assert_cfg_eq(orig, rt_abs)
            @test rt_abs.constraints[2].obstacle_unit == "mm"
            @test rt_abs.constraints[2].obstacle_scale == 1.0e-3
            @test rt_abs.constraints[2].normalize_ks == true
            @test rt_abs.constraints[3].obstacle_unit == ""
            @test rt_abs.constraints[3].obstacle_scale == 0.5
            raw_abs = YAML.load_file(saved_abs)
            @test !haskey(raw_abs["constraints"][2], "obstacle_scale")
            @test !haskey(raw_abs["constraints"][3], "obstacle_unit")

            # relativize = true stores relative paths that re-resolve identically
            saved_rel = joinpath(tmp, "sub", "saved_rel.yml")
            save_config(saved_rel, orig; relativize = true)
            raw_rel = YAML.load_file(saved_rel)
            @test !isabspath(raw_rel["mesh"]["zones"][1]["reader"]["path"])
            @test !isabspath(raw_rel["output"]["directory"])
            @test !isabspath(raw_rel["constraints"][2]["obstacle_file"])
            rt_rel = load_config(saved_rel)
            _assert_cfg_eq(orig, rt_rel)

            # Half-infinite DV bounds and unrecognized unit_scale throw ConfigError
            dv0 = orig.design_variables[1]
            dv_half = DesignVarConfig(
                dv0.name, dv0.kind, dv0.target_indices, dv0.components,
                dv0.origin, dv0.axis, dv0.ref_axis, dv0.scale, dv0.scale_mask,
                (0.0, Inf)
            )
            cfg_half = DeformationConfig(
                orig.metadata, orig.mesh, orig.output, orig.ref_geom, orig.ffd,
                [dv_half], orig.surface_constraints, orig.idwarp, orig.constraints
            )
            @test_throws ConfigError config_to_dict(cfg_half)

            z0 = orig.mesh.zones[1]
            z_bad_unit = MeshZoneConfig(
                z0.name, z0.cgns_zone, z0.reader, z0.mesh_file, 0.3048,
                z0.patches, z0.periodicity, z0.symmetry_planes
            )
            m_bad_unit = MeshConfig(orig.mesh.coordinate_system, [z_bad_unit])
            cfg_bad_unit = DeformationConfig(
                orig.metadata, m_bad_unit, orig.output, orig.ref_geom, orig.ffd,
                orig.design_variables, orig.surface_constraints, orig.idwarp, orig.constraints
            )
            @test_throws ConfigError config_to_dict(cfg_bad_unit)
        end
    end
end
