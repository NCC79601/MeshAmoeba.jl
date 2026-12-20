# Geometry & FFD API

Public types and functions for spatial bounding-volume trees, cylindrical coordinate
unwrapping, B-spline kernels, meridional curves, reference geometry primitives,
free-form deformation (FFD) blocks, design variable operators, planar constraints, and
turbomachinery projections.

```@autodocs
Modules = [MeshAmoeba]
Pages = [
    "geometry/spatial_tree.jl",
    "geometry/coordinates.jl",
    "geometry/bspline.jl",
    "geometry/curves.jl",
    "geometry/ref_geom.jl",
    "ffd/types.jl",
    "ffd/embed.jl",
    "ffd/evaluate.jl",
    "ffd/design_vars.jl",
    "ffd/planar_constraints.jl",
    "ffd/turbomachinery.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
