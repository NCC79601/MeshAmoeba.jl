# Examples — Showcase Cases

本目录存放 `MeshAmoeba.jl` 的 9 个基准与工程验证算例（YAML 配置、网格说明 `mesh_info.md` 与冒烟脚本）。
This directory contains the 9 benchmark and engineering showcase cases for `MeshAmoeba.jl` (YAML configs, verified `mesh_info.md` reports, and runnable smoke scripts).

## Showcase Cases

| Case | Meshes | Size / Format | Coordinates & Key Features | In Repo |
| :--- | :--- | :--- | :--- | :--- |
| [`SimpleEllipsoid`](SimpleEllipsoid/mesh_info.md) | `SimpleEllipsoid_mesh.cgns` | 0.86 MB / ADF | Cartesian, `TETRA_4`, CI smoke test | Yes |
| [`BluntBodyChannel`](BluntBodyChannel/mesh_info.md) | `BluntBodyChannel_mesh.cgns` | 4.80 MB / ADF | Cartesian, `MIXED` (`TETRA_4+PENTA_6`), planar `z=0` bottom | No |
| [`StrangeInlet`](StrangeInlet/mesh_info.md) | `StrangeInlet_mesh.cgns` | 5.26 MB / ADF | Cartesian, `MIXED`, `y=0` half-model symmetry plane | No |
| [`Cascade`](Cascade/mesh_info.md) | `Cascade_mesh.cgns` | 10.85 MB / ADF | Cartesian, `MIXED`, translational periodicity (`Δx = 0.2`) | No |
| [`AxialCompressor`](AxialCompressor/mesh_info.md) | `R1_mesh.cgns`, `S1_mesh.cgns` | 12.46 MB / ADF | Cylindrical (`z` axis), `HEXA_8+PENTA_6`, TurboGrid internal interfaces | No |
| [`CentrifugalCompressor`](CentrifugalCompressor/mesh_info.md) | `IMP_mesh.cgns`, `RD_mesh.cgns`, `AD_mesh.cgns` | 23.70 MB / ADF | Cylindrical (`z` axis), main+splitter impeller, radial/axial diffusers | No |
| [`STARCompressor`](STARCompressor/mesh_info.md) | `STARCompressor_mesh.cgns` | 25.64 MB / HDF5 | Cylindrical (`z` axis), 2 zones in 1 file (`R1.FlowpathR1`, `S1.FlowpathS1`), mixing plane | No |
| [`VariableNGV`](VariableNGV/mesh_info.md) | `VariableNGV_mesh.cgns` | 10.85 MB / HDF5 | Cylindrical (`z` axis), `MIXED`, hinge rotation (`HubHinge`/`ShroudHinge`) | No |
| [`Transporter`](Transporter/mesh_info.md) | `Transporter_mesh.cgns` | 29.22 MB / HDF5 | Cartesian, `TETRA_4+PYRA_5`, `y≤0` half-model, 32-char CGNS patch names | No |

> **Note on negative test files**: `AxialCompressor/R1_nonconformal_mesh.cgns` (non-conformal GGI slit) and `VariableNGV/VariableNGV_mesh_withpoly.cgns` (`NGON_n`/`NFACE_n` polyhedral mesh) are intentionally excluded from the default `config.yml` files and used only for negative validation tests.

## Running the In-Repo Smoke Case

```bash
julia --project=. examples/SimpleEllipsoid/run.jl
```

This script executes `load_config` → `read_mesh` → `validate_mesh_topology` → `compute_mesh_quality` → `write_mesh` into a temporary directory.

## External Mesh Resolution (`fetch_examples.jl`)

Only `SimpleEllipsoid/meshes/SimpleEllipsoid_mesh.cgns` is tracked in Git (see [`.gitignore`](../.gitignore)). All other large binary `.cgns` files are resolved via [`fetch_examples.jl`](fetch_examples.jl) in the following order:

1. `examples/<case>/meshes/<filename>` (local per-case directory)
2. `ENV["MESHAMOEBA_EXAMPLES_DIR"]` (checking `<dir>/<case>/<filename>` and `<dir>/<case>/meshes/<filename>`)
3. `.tmp/MeshAmoeba_showcase/<case>/<filename>` (local development fallback)

Check which showcase meshes are currently available:

```bash
julia --project=. examples/fetch_examples.jl
```

Or from Julia:

```julia
include("examples/fetch_examples.jl")
list_examples()
path = resolve_example_mesh("BluntBodyChannel", "BluntBodyChannel_mesh.cgns")
```

### Future Distribution

External showcase meshes are planned to be published as versioned archives on **GitHub Releases** and integrated with **`Pkg.Artifacts`** (`Artifacts.toml`) so `fetch_examples.jl` can download and verify them automatically on demand.
