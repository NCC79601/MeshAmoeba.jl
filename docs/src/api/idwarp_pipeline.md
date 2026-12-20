# IDWarp & Pipeline API

Public types and functions for inverse-distance weighted volume mesh deformation,
symmetry groups, local rotation fitting, condensed spatial trees, tapeless reverse-mode
pushdown, pure-algebraic 2D endwall following, and the end-to-end deformation pipeline.

```@autodocs
Modules = [MeshAmoeba]
Pages = [
    "idwarp/types.jl",
    "idwarp/weights.jl",
    "idwarp/symmetry.jl",
    "idwarp/rotations.jl",
    "idwarp/condensed_tree.jl",
    "idwarp/evaluate.jl",
    "idwarp/pushdown.jl",
    "idwarp/adjoint.jl",
    "idwarp/endwall_idw.jl",
    "pipeline.jl",
    "session_builders.jl",
    "session.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
