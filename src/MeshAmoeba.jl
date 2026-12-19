"""
    MeshAmoeba

Pure-Julia 3D mesh deformation, geometric parameterization, and geometric constraint
infrastructure for CFD, FVM, and FEM workflows.
"""
module MeshAmoeba

using CGNS_jll: CGNS_jll
using HDF5: HDF5, attrs, h5open, read_attribute
using InteractiveUtils: subtypes
using LinearAlgebra: cross, dot, norm
using StaticArrays: SVector
using WriteVTK: MeshCell, VTKCellTypes, vtk_grid
using YAML: YAML

# 1. Abstract extension interfaces
include("abstract_types.jl")

# 2. Configuration schema, self-discovery registry, and YAML loader
include("config/registry.jl")
include("config/mesh.jl")
include("config/output.jl")
include("config/loader.jl")

# 3. Unstructured multi-zone mesh types, I/O, and quality metrics
include("mesh/types.jl")
include("mesh/topology.jl")
include("mesh/slit_detect.jl")
include("mesh/io/abstract_io.jl")
include("mesh/io/cgns_common.jl")
include("mesh/io/cgns_reader.jl")
include("mesh/io/cgns_writer.jl")
include("mesh/io/vtk_writer.jl")
include("mesh/quality.jl")

# Abstract extension interfaces
export AbstractMeshReader,
       AbstractMeshWriter,
       AbstractCoordinateSystem,
       AbstractPeriodicityConfig

# Configuration API and self-discovery traits
export ConfigError,
       MetadataConfig,
       CGNSReader,
       CGNSOverwriteWriter,
       CartesianCoordSystem,
       CylindricalCoordSystem,
       NoPeriodicity,
       RotationalPeriodicityConfig,
       TranslationalPeriodicityConfig,
       PatchConfig,
       source_patch_name,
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
       validate_config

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
       strip_internal_interface_patches,
       cell_volume,
       cell_scaled_jacobian,
       cell_min_angle_deg,
       compute_zone_quality,
       compute_mesh_quality

end # module MeshAmoeba
