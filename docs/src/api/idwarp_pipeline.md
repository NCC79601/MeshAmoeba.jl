# IDWarp & Pipeline API

Public types and functions for inverse-distance weighted volume mesh deformation,
symmetry groups, local rotation fitting, condensed spatial trees, tapeless reverse-mode
pushdown, pure-algebraic 2D endwall following, variational post-smoothing with implicit
differentiation, and the end-to-end deformation pipeline.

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
    "idwarp/phase_transport.jl",
    "idwarp/flowpath_plan.jl",
    "idwarp/flowpath_eval.jl",
    "mesh_optimization/slide.jl",
    "mesh_optimization/types.jl",
    "mesh_optimization/bl_stencils.jl",
    "mesh_optimization/energy.jl",
    "mesh_optimization/linear_solver.jl",
    "mesh_optimization/solver.jl",
    "mesh_optimization/adjoint.jl",
    "pipeline.jl",
    "session/types.jl",
    "session/constraints_builder.jl",
    "session/builders.jl",
    "session/evaluate.jl",
    "session/adjoint.jl"
]
Order = [:module, :type, :constant, :function, :macro]
```
