# Mesh & Configuration API

Public types and functions for core abstract interfaces, YAML configuration loading,
mesh data structures, conformal topology validation, cell quality metrics, and CGNS / VTK
input-output.

```@autodocs
Modules = [MeshAmoeba]
Pages = [
    "MeshAmoeba.jl",
    "abstract_types.jl",
    "config/registry.jl",
    "config/mesh.jl",
    "config/output.jl",
    "config/ffd.jl",
    "config/design_vars.jl",
    "config/idwarp.jl",
    "config/constraints.jl",
    "config/loader.jl",
    "config/serializer.jl",
    "config/state_io.jl",
    "mesh/types.jl",
    "mesh/topology.jl",
    "mesh/slit_detect.jl",
    "mesh/quality.jl",
    "mesh/quality_diagnostics.jl",
    "mesh/repair.jl",
    "mesh/io/abstract_io.jl",
    "mesh/io/cgns_common.jl",
    "mesh/io/cgns_reader.jl",
    "mesh/io/cgns_writer.jl",
    "mesh/io/vtk_writer.jl",
    "mesh/io/stl_reader.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
