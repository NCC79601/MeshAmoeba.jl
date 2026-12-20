# Geometric Constraints API

Public types and functions for barycentric surface embeddings, ray-BVH intersection,
smooth Kreisselmeier--Steinhauser aggregation, volume and surface-area integration,
squared Menger curvature, 0D/1D/2D thickness constraints, exact triangle-triangle
distance and intersection kernels, and 3-ray parity obstacle containment constraints.

```@autodocs
Modules = [MeshAmoeba]
Pages = [
    "constraints/types.jl",
    "constraints/aggregation.jl",
    "constraints/ray_embed.jl",
    "constraints/volume_area.jl",
    "constraints/curvature.jl",
    "constraints/thickness.jl",
    "constraints/tri_primitives.jl",
    "constraints/tri_distance.jl",
    "constraints/tri_intersect.jl",
    "constraints/containment.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
