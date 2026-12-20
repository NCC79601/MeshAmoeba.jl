# Geometric Constraints API

Public types and functions for barycentric surface embeddings, ray-BVH intersection,
smooth Kreisselmeier--Steinhauser aggregation, volume and surface-area integration,
squared Menger curvature, and 0D/1D/2D thickness constraints.

```@autodocs
Modules = [MeshAmoeba]
Pages = [
    "constraints/types.jl",
    "constraints/aggregation.jl",
    "constraints/ray_embed.jl",
    "constraints/volume_area.jl",
    "constraints/curvature.jl",
    "constraints/thickness.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
