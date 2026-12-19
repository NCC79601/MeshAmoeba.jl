# Getting Started

## Loading a Mesh and Inspecting Quality

```julia
using MeshAmoeba

cfg = load_config("path/to/config.yml")
mesh = read_mesh(cfg)
reports = compute_mesh_quality(mesh)
export_mesh_vtk("output/baseline", mesh; include_quality = true)
```

## Lossless CGNS Coordinate Export

`CGNSOverwriteWriter` copies the baseline `.cgns` file and updates only
`GridCoordinates/Coordinate{X,Y,Z}/ data` in place using the original HDF5 dataset
floating-point type:

```julia
write_mesh(cfg, mesh)
```
