# MeshAmoeba.jl

`MeshAmoeba.jl` is a pure-Julia 3D mesh deformation, geometric parameterization, and
geometric constraint library designed as an infrastructure for CFD / FEM optimization
workflows.

!!! warning
    This repository is intended for personal learning and experimentation only; it is NOT
    suitable for production use. Further maintenance is not guaranteed.

    Much (or most) of the code was generated using AI. I have worked to guide the agents
    toward clean, elegant, maintainable implementations and thorough unit tests. However,
    hallucination and naive workaround may still exist. Use it at your own risk!

## Sprint 01 Foundation

- **Multi-Zone Conformal Unstructured Meshes**: `DeformableMesh` stores one or more
  `UnstructuredZone` instances (`TETRA_4`, `PYRA_5`, `PENTA_6`, `HEXA_8` cells and
  `TRI_3`, `QUAD_4` boundary faces) with named `BoundaryPatch` groups.
- **HDF5 CGNS I/O**: Reads single- or multi-zone unstructured CGNS files and writes
  deformed coordinates back into a lossless copy of the source file (`CGNSOverwriteWriter`),
  preserving all boundary conditions, connectivity, and solver metadata.
- **Quality & Diagnostics**: Zero-allocation cell volume [grandy1997](@cite), normalized
  scaled Jacobian [stimpson2007](@cite), minimum corner orthogonality angle, and ParaView
  `.vtu` export.
- **Self-Discovery YAML Schema**: Extensible configuration registry for single- and
  multi-zone meshes, coordinate systems, periodicity, and symmetry planes.
