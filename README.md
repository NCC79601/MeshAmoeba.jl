# MeshAmoeba.jl

[![Docs (dev)](https://img.shields.io/badge/docs-dev-blue.svg)](https://NCC79601.github.io/MeshAmoeba.jl/dev/)
[![CI](https://github.com/NCC79601/MeshAmoeba.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/NCC79601/MeshAmoeba.jl/actions/workflows/ci.yml)
[![Codecov](https://codecov.io/gh/NCC79601/MeshAmoeba.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/NCC79601/MeshAmoeba.jl)
[![Code Style: SciML](https://img.shields.io/badge/code%20style-SciML-9558B2.svg)](https://github.com/SciML/SciMLStyle)

Pure-Julia 3D mesh deformation, geometric parameterization, and geometric constraint library designed as an infrastructure for CFD / FEM optimization workflows.

> [!warning]
> This repository is intended for personal learning and experimentation only; it is NOT suitable for production use. Further maintenance is not guaranteed.
> 
> Much (or most) of the code was generated using AI. I have worked to guide the agents toward clean, elegant, maintainable implementations and thorough unit tests. However, hallucination and naive workaround may still exist. Use it at your own risk!

---

## Current Capabilities (Sprint 01)

- **Multi-Zone Conformal Unstructured Meshes**: Supports single- and multi-zone unstructured meshes (`TETRA_4`, `PYRA_5`, `PENTA_6`, `HEXA_8` volume cells and `TRI_3`, `QUAD_4` boundary faces) with named `BoundaryPatch`es.
- **HDF5 CGNS I/O**: Reads unstructured CGNS zones (`MIXED` including `ElementStartOffset` and homogeneous `Elements_t`, `ZoneBC` via `PointRange`/`ElementRange`/`PointList`/`ElementList`) with unit scaling, and performs lossless coordinate-overwrite export preserving all non-coordinate HDF5 groups and attributes.
- **YAML Configuration Registry**: Self-discovery YAML configuration schema (`load_config`, `validate_config`, `from_config`) supporting both single-zone and multi-zone setups, coordinate systems, boundary patch roles, rotational/translational periodicity, and symmetry planes.
- **Diagnostics & VTK Export**: Zero-allocation cell quality kernels (`cell_volume`, `cell_scaled_jacobian`, `cell_min_angle_deg`, `compute_zone_quality`, `compute_mesh_quality`) and ParaView `.vtu` export (`export_zone_vtk`, `export_patches_vtk`, `export_mesh_vtk`).

---

## Testing & Coverage

```bash
# Fast tier (Aqua/JET + unit suites)
MA_TEST_SUITE=fast julia --project=. -e 'using Pkg; Pkg.test()'

# Full tier
julia --project=. -e 'using Pkg; Pkg.test()'

# LCOV coverage report
julia --project=. scripts/coverage.jl --suite full --lcov lcov.info --clean
```

---

## Interactive Web GUI

An optional, decoupled 3D Web GUI lives under [`apps/gui/`](apps/gui/README.md) with a
standalone Julia HTTP/WebSocket backend (`apps/gui/backend/`) and a React + TypeScript +
Three.js frontend (`apps/gui/frontend/`). Zero web dependencies are added to the root
`Project.toml`; see [`apps/gui/README.md`](apps/gui/README.md) for setup, launch, and
development instructions.

---

## Project Layout

```text
├── src/                  # Core library (config, mesh, io, quality)
├── apps/gui/             # Optional decoupled Web GUI (backend + frontend)
├── scripts/              # LCOV coverage report generator
├── docs/                 # Documenter.jl guide, YAML reference, and API manual
└── test/                 # QA (Aqua/JET) and unit test suites
```
