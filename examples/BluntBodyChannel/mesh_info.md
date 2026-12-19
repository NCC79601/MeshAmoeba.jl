# BluntBodyChannel — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `BluntBodyChannel_mesh.cgns` |
| Size / Format | 4.80 MB / CGNS **ADF** (exported from ANSYS Meshing) |
| Base / Dimensions | `BASE#1` (`cell_dim = 3`, `phys_dim = 3`) |
| Zone | `BluntBodyChannel_mesh` (`Unstructured`, `Float64`) |
| Units | Not explicitly stored |
| Nodes / Cells | `35,098` nodes / `124,966` cells |
| Cell Type Distribution | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `88,646` + `PENTA_6` `36,320` |
| Bounding Box | `x in [-1.5, 2.5]`, `y in [-1.0, 1.0]`, `z in [0.0, 2.0]` |

## 2. Boundary Patches (`ZoneBC`, `PointList` / `FaceCenter`)

| Patch Name | Section | Face Types & Count | Nodes | Geometry |
| :--- | :--- | :--- | :--- | :--- |
| `BLUNTBODY_2D` | `BLUNTBODY` | `TRI_3`: `5,262` | `2,690` | `x in [-0.2, 0.2]`, `y in [-0.1, 0.1]`, `z in [0.0, 0.15]` (blunt body surface) |
| `BOTTOM_2D` | `BOTTOM` | `TRI_3`: `1,344` | `756` | `z = 0.0` channel floor |
| `INLET_2D` | `INLET` (`MIXED`) | `TRI_3`: `86` + `QUAD_4`: `180` (`266` total) | `242` | `x = -1.5` inlet plane |
| `OUTLET_2D` | `OUTLET` (`MIXED`) | `TRI_3`: `86` + `QUAD_4`: `180` (`266` total) | `242` | `x = 2.5` outlet plane |
| `SIDE1_2D` | `SIDE1` | `TRI_3`: `216` | `135` | `y = -1.0` side wall |
| `SIDE2_2D` | `SIDE2` | `TRI_3`: `218` | `136` | `y = 1.0` side wall |
| `TOP_2D` | `TOP` | `TRI_3`: `224` | `139` | `z = 2.0` top wall |

## 3. Mesh Quality & Topology (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 7.36147e-9` (`n_inverted = 0` — no inverted cells)
- `min_sj = 0.175542` (`n_negative_jacobian = 0`)
- `min_ang = 7.9985 deg`, `is_valid_quality = true`
- Topology: `is_conformal = true`, `n_exterior_faces = 7,796`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` / `CGNSOverwriteWriter` Compatibility & Deformation Notes

- **Read/Write Status**: **PASS**. Verified transparent ADF reading via `read_mesh(CGNSReader(), ...)` and lossless ADF coordinate overwrite round-trip via `write_mesh(CGNSOverwriteWriter(), ...)` (`max_diff = 0.0`).
- **Resolved `CGNS_MIXED` Artifact**: Sections `SOLID_1_1_SOLID`, `INLET`, and `OUTLET` (`MIXED`, code=20) contain constant placeholder `ElementStartOffset` arrays (`[10, 10, ...]`, `[5, 5, ...]`). The reader validates offsets via `_is_valid_mixed_offsets` and falls back to sequential `ElementConnectivity` scanning for lossless decoding.
- **Coordinate System & Deformation Notes**:
  - `x` is streamwise, `y` is spanwise, and `z` is wall-normal (`BOTTOM_2D` lies at `z = 0.0`).
  - `BLUNTBODY_2D` deforms (including volume-control constraint testing); `BOTTOM_2D` (`z = 0`) slides **tangentially** along the floor to track the body footprint without leaving the plane (via planar projection or 2-layer FFD constraint), while outer walls (`INLET_2D`, `OUTLET_2D`, `TOP_2D`, `SIDE1_2D`, `SIDE2_2D`) stay fixed.
