"""
    MeshAmoeba

Pure-Julia 3D mesh deformation, geometric parameterization, and geometric constraint
infrastructure for CFD, FVM, and FEM workflows.
"""
module MeshAmoeba

using CGNS_jll: CGNS_jll
using Enzyme: Enzyme, Active, Annotation, Const, Duplicated, EnzymeRules
using HDF5: HDF5, attrs, h5open, read_attribute
using InteractiveUtils: subtypes
using Krylov: Krylov
using LinearAlgebra: LinearAlgebra, I, Symmetric, axpby!, axpy!, cross, det, dot, eigen,
                     ldiv!, mul!, norm, rmul!, svd, svdvals
using SparseArrays: SparseMatrixCSC, sparse
using StaticArrays: MMatrix, MVector, SMatrix, SVector
using WriteVTK: MeshCell, VTKCellTypes, vtk_grid
using YAML: YAML

# 1. Abstract extension interfaces
include("abstract_types.jl")

# 2. Configuration schema, self-discovery registry, and YAML loader
include("config/registry.jl")
include("config/mesh.jl")
include("config/output.jl")
include("config/ffd.jl")
include("config/design_vars.jl")
include("config/idwarp.jl")
include("config/constraints.jl")
include("config/loader.jl")
include("config/serializer.jl")
include("config/state_io.jl")

# 3. Spatial tree, B-spline kernel, and differentiable meridional curves
include("geometry/spatial_tree.jl")
include("geometry/bspline.jl")
include("geometry/curves.jl")
include("geometry/ref_geom.jl")

# 4. Unstructured multi-zone mesh types, I/O, and quality metrics
include("mesh/types.jl")
include("mesh/topology.jl")
include("mesh/slit_detect.jl")
include("mesh/io/abstract_io.jl")
include("mesh/io/cgns_common.jl")
include("mesh/io/cgns_reader.jl")
include("mesh/io/cgns_writer.jl")
include("mesh/io/vtk_writer.jl")
include("mesh/quality.jl")

# 5. Coordinate transforms and offline cylindrical branch-cut unwrapping
include("geometry/coordinates.jl")

# 6. B-spline FFD core, nested trees, design variables, planar constraints, and turbomachinery
include("ffd/types.jl")
include("ffd/embed.jl")
include("ffd/evaluate.jl")
include("ffd/design_vars.jl")
include("ffd/planar_constraints.jl")
include("ffd/turbomachinery.jl")
include("ffd/meridional_2d_ad.jl")

# 7. Inverse-distance volume mesh deformation and unified flowpath mapping
include("idwarp/types.jl")
include("idwarp/weights.jl")
include("idwarp/symmetry.jl")
include("idwarp/rotations.jl")
include("idwarp/condensed_tree.jl")
include("idwarp/evaluate.jl")
include("idwarp/pushdown.jl")
include("idwarp/adjoint.jl")
include("idwarp/phase_transport.jl")
include("idwarp/flowpath_plan.jl")
include("idwarp/flowpath_eval.jl")

# 7b. General 3D boundary-layer-aware variational post-smoothing
include("mesh_optimization/slide.jl")
include("mesh_optimization/types.jl")
include("mesh_optimization/bl_stencils.jl")
include("mesh_optimization/energy.jl")
include("mesh_optimization/linear_solver.jl")
include("mesh_optimization/solver.jl")
include("mesh_optimization/adjoint.jl")

# 8. Differentiable geometric constraints
include("constraints/types.jl")
include("constraints/aggregation.jl")
include("constraints/ray_embed.jl")
include("mesh/io/stl_reader.jl") # depends on SurfaceTriMesh
include("constraints/volume_area.jl")
include("constraints/curvature.jl")
include("constraints/thickness.jl")
include("constraints/tri_primitives.jl")
include("constraints/tri_distance.jl")
include("constraints/tri_intersect.jl")
include("constraints/containment.jl")
include("mesh/quality_diagnostics.jl")

# 9. Solver-agnostic single- and multi-zone deformation pipeline and session API
include("pipeline.jl")
include("session/types.jl")
include("session/constraints_builder.jl")
include("session/builders.jl")
include("session/evaluate.jl")
include("session/adjoint.jl")

# Abstract extension interfaces
export AbstractMeshReader,
       AbstractMeshWriter,
       AbstractCoordinateSystem,
       AbstractPeriodicityConfig

# Configuration API and self-discovery traits
export ConfigError,
       CURRENT_CONFIG_SCHEMA_VERSION,
       CURRENT_STATE_SCHEMA_VERSION,
       MetadataConfig,
       patch_bc_schema,
       CGNSReader,
       CGNSOverwriteWriter,
       CartesianCoordSystem,
       CylindricalCoordSystem,
       NoPeriodicity,
       RotationalPeriodicityConfig,
       TranslationalPeriodicityConfig,
       PatchAtomSpec,
       PatchConfig,
       is_wall_patch,
       is_endwall_patch,
       source_patch_name,
       source_patch_names,
       ZoneClearanceConfig,
       SymmetryPlaneConfig,
       MeshZoneConfig,
       MeshConfig,
       OutputConfig,
       DeformationConfig,
       config_name,
       from_config,
       validate_component,
       available_types,
       available_names,
       load_config,
       validate_config,
       config_to_dict,
       save_config,
       save_deformation_state,
       load_deformation_state

# Mesh types, I/O, and quality diagnostics
export CGNS_TRI_3,
       CGNS_QUAD_4,
       CGNS_TETRA_4,
       CGNS_PYRA_5,
       CGNS_PENTA_6,
       CGNS_HEXA_8,
       CGNS_MIXED,
       cgns_num_nodes,
       BoundaryPatch,
       UnstructuredZone,
       DeformableMesh,
       n_faces,
       patch_face_vertices,
       n_nodes,
       n_cells,
       node_coord,
       cell_vertices,
       n_zones,
       zone_names,
       get_zone,
       total_nodes,
       total_cells,
       read_mesh,
       read_zone,
       write_mesh,
       export_zone_vtk,
       export_patches_vtk,
       export_mesh_vtk,
       ZoneQualityReport,
       is_valid_quality,
       ZoneTopologyReport,
       validate_zone_topology,
       validate_mesh_topology,
       detect_cgns_patch_overlaps,
       partition_cgns_patches,
       strip_internal_interface_patches,
       cell_volume,
       cell_scaled_jacobian,
       cell_min_angle_deg,
       compute_zone_quality,
       compute_mesh_quality,
       BaselineRepairReport,
       repair_baseline_mesh!,
       wall_boundary_layer_stats,
       wall_junction_compatibility,
       hex_bernstein_validity,
       surface_clearance_stats

# Spatial tree, B-spline kernel, meridional curves, coordinates, and reference geometry
export FlatAABBTree,
       n_tree_nodes,
       build_aabb_tree,
       build_point_tree,
       nearest_point,
       query_box!,
       clamped_uniform_knots,
       piecewise_cubic_bezier_knots,
       find_span,
       basis_funs!,
       ders_basis_funs!,
       eval_bspline_curve,
       eval_bspline_curve_ders,
       eval_bspline_surface,
       eval_bspline_surface_jacobian,
       eval_bspline_volume,
       eval_bspline_volume_jacobian,
       fit_cubic_bspline_curve,
       MeridionalCurve,
       eval_meridional_curve,
       eval_meridional_curve_ders,
       project_meridional_param,
       project_meridional_curve,
       solve_meridional_param_at_z,
       orthonormal_frame,
       coord_forward,
       coord_inverse,
       unwrap_cylindrical_coords,
       verify_periodic_theta_shift,
       AbstractRefGeometry,
       RefPoint,
       RefAxis,
       RefPlane,
       RefCurve,
       RefGeometryRegistry,
       register_ref!,
       get_ref,
       resolve_ref_order

# FFD core, nested trees, design variables, and planar constraints
export AbstractDesignVariable,
       AbstractBoundaryConstraint,
       BSplineFFD,
       n_cp_per_axis,
       n_cp_total,
       flat_control_points,
       create_box_ffd,
       FFDBlockEmbedding,
       NestedFFDNode,
       NestedFFDTree,
       FFDWorkspace,
       validate_ffd_jacobian,
       invert_ffd_point,
       classify_ffd_points,
       embed_points,
       build_nested_ffd_tree,
       apply_face_clamping_flat!,
       apply_face_clamping!,
       eval_ffd_displacement!,
       eval_ffd_points!,
       deform_nested_ffd!,
       rodrigues_matrix,
       BareCPDV,
       LocalShiftDV,
       SectionTwistDV,
       SectionScaleDV,
       RigidAxisRotationDV,
       n_params,
       total_dv_params,
       apply_design_var!,
       apply_design_variables!,
       check_dv_jacobian_rank,
       MirroredCPConstraint,
       PlaneProjectionConstraint,
       apply_cp_constraint!,
       apply_surface_constraint!,
       TipClearanceSpec,
       eval_tip_clearance_curve!,
       couple_blade_shroud_layer!,
       EndwallProjectionConstraint,
       apply_endwall_projection!,
       MixingPlaneConstraint,
       apply_mixing_plane_projection!,
       apply_variable_stagger!,
       eval_meridional_2d_point,
       invert_meridional_2d_point,
       apply_meridional_2d_map!,
       RefGeomEntryConfig,
       FFDBlockBind,
       FFDBlockConfig,
       NestedCouplingConfig,
       FFDConfig,
       parse_ref_geom_config,
       parse_ffd_config,
       DesignVarConfig,
       SurfaceConstraintConfig,
       parse_design_variables_config,
       parse_surface_constraints_config,
       build_design_variable,
       build_planar_constraint

# IDWarp types, weights, symmetry groups, and local rotation extractors
export AbstractRotationExtractor,
       AbstractSymmetryGroup,
       IDWarpOptions,
       IDWarpTopology,
       IDWarpActiveState,
       zero_active_state,
       compute_l_def,
       idw_distance_weight,
       c2_compact_window,
       compute_surface_areas_and_normals!,
       compute_curve_arclength_weights,
       NoSymmetry,
       RotationalPeriodicity,
       TranslationalPeriodicity,
       PlanarReflectionSymmetry,
       CompositeSymmetryGroup,
       n_group_elements,
       group_transform_query,
       group_rotate_numerator,
       group_window_weight,
       ProcrustesRotationExtractor,
       RodriguesRotationExtractor,
       RotationConnectivity,
       build_rotation_connectivity,
       polar_so3,
       rodrigues_between_normals,
       rotation_2d_between_tangents,
       extract_surface_transforms!,
       build_idwarp_topology,
       pushup_condensed_tree!,
       eval_idwarp_direct!,
       eval_idwarp_tree!,
       deform_volume_idwarp!,
       group_rotate_numerator_adj,
       pushdown_condensed_tree!,
       FlowpathPlan,
       FlowpathState,
       build_flowpath_plan,
       update_flowpath_state!,
       evaluate_mesh!,
       PostSmoothingConfig,
       PostSmoothingOptions,
       PostSmoothingPlan,
       PostSmoothingStats,
       build_post_smoothing_plan,
       build_post_smoothing_options,
       post_smooth_mesh!,
       IDWarpConfig,
       parse_idwarp_config,
       build_idwarp_options,
       build_rotation_extractor

# Solver-agnostic deformation pipeline
export ZoneDeformationStage,
       DeformationPipeline,
       deform!,
       deform_jvp!,
       deform_vjp!,
       volume_vjp!,
       surface_vjp!

# Differentiable geometric constraints
export AbstractGeometricConstraint,
       BarycentricPoint,
       eval_barycentric_point,
       n_constraint_outputs,
       eval_constraint!,
       ConstraintSet,
       n_total_outputs,
       eval_constraints!,
       constraints_jvp!,
       constraints_vjp!,
       scale_constraint_value,
       ks_max,
       ks_min,
       SurfaceTriMesh,
       extract_surface_trimesh,
       ray_triangle_intersect,
       cast_ray_all_hits,
       embed_opposing_pair,
       check_watertight_manifold,
       GaussVolumeConstraint,
       build_gauss_volume_constraint,
       HexaPartialVolumeConstraint,
       build_hexa_partial_volume_constraint,
       SurfaceAreaConstraint,
       build_surface_area_constraint,
       menger_curvature_sq,
       MengerCurvatureSqConstraint,
       build_menger_curvature_constraint,
       ThicknessConstraint,
       build_thickness_constraint,
       build_thickness_0d,
       build_thickness_1d,
       build_thickness_2d,
       GeometricConstraintConfig,
       parse_constraints_config,
       read_stl,
       write_stl,
       point_triangle_closest,
       point_triangle_dist_sq,
       segment_segment_closest,
       segment_segment_dist_sq,
       tri_tri_15_dists_sq,
       aabb_dist_sq,
       eval_clearance_ks,
       collect_overlapping_tri_pairs,
       tri_tri_intersection_length,
       total_intersection_length,
       ObstacleContainmentConstraint,
       build_obstacle_containment_constraint,
       is_topologically_valid

# High-level DeformationSession orchestration API
export DeformationSession,
       build_session,
       eval_session_constraints!,
       session_jvp!,
       session_vjp!,
       session_constraints_vjp!,
       deform_session_composite!,
       export_session

end # module MeshAmoeba
