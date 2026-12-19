# SimpleEllipsoid — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `SimpleEllipsoid_mesh.cgns` |
| Size / Format | 0.86 MB / CGNS **ADF** (transparently converted to HDF5 via `CGNS_jll.cgnsconvert` on read) |
| Base / Dimensions | `BASE#1` (`cell_dim = 3`, `phys_dim = 3`) |
| Zone | `SimpleEllipsoid_mesh` (`Unstructured`, `Float64`) |
| Units | Not explicitly stored (dimensionless, `D ~= 1.0`) |
| Nodes / Cells | `6,085` nodes / `33,744` cells |
| Cell Type Distribution | `TETRA_4`: `33,744` (Section `SOLID_1_1_SOLID`, code=10) |
| Bounding Box | `x in [-0.5, 0.49992]`, `y in [-0.49929, 0.4996]`, `z in [-0.49964, 0.49942]` |

## 2. Boundary Patches (`ZoneBC`, `PointList` / `FaceCenter`)

| Patch Name | Face Types & Count | Nodes | Role & Geometry |
| :--- | :--- | :--- | :--- |
| `ELLIPSOID_2D` | `TRI_3`: `818` | `411` | Centered ellipsoid/sphere body surface (deforming target) |
| `FARFIELD_2D` | `TRI_3`: `860` | `432` | Outer spherical farfield boundary (fixed) |

## 3. Mesh Quality (`compute_mesh_quality`)

- `min_vol = 1.93926e-8` (`n_inverted = 0`)
- `min_sj = 0.238427` (`n_negative_jacobian = 0`)
- `min_ang = 11.4347 deg`

## 4. `MeshAmoeba.CGNSReader` Compatibility & Deformation Notes

- **Read Status**: **PASS** (directly readable via `CGNSReader`).
- **Coordinate System & Usage**: Origin-centered external-flow tetrahedral mesh; compact (0.86 MB) and clean, ideal as a lightweight CI end-to-end smoke test for FFD, IDWarp, and AD verification.
- **Boundary & Constraint Notes**: `ELLIPSOID_2D` deforms freely while `FARFIELD_2D` remains fixed; no periodic interfaces or symmetry planes.
