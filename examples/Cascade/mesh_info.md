# Cascade — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `Cascade_mesh.cgns` |
| Size / Format | 10.85 MB / CGNS **ADF** (exported from ANSYS Meshing) |
| Base / Dimensions | `BASE#1` (`cell_dim = 3`, `phys_dim = 3`) |
| Zone | `Cascade_mesh` (`Unstructured`, `Float64`) |
| Units | Not explicitly stored |
| Nodes / Cells | `80,754` nodes / `277,719` cells |
| Cell Type Distribution | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `192,969` + `PENTA_6` `84,750` |
| Bounding Box | `x in [-0.40605, 0.10347]`, `y in [0.0, 0.35]`, `z in [-0.26481, 0.41993]` |

## 2. Boundary Patches (`ZoneBC`, `PointList` / `FaceCenter`, 7 patches)

| Patch Name | Section | Face Types & Count | Nodes | Geometry (`z` main flow, `y` span, `x` pitch) |
| :--- | :--- | :--- | :--- | :--- |
| `BLADE_2D` | `BLADE` | `TRI_3`: `14,642` | `7,381` | `x in [-0.1520, 0.0080]`, `y in [0.0, 0.35]`, `z in [-0.0050, 0.1520]` |
| `HUB_2D` | `HUB` | `TRI_3`: `1,148` | `655` | `y = 0.0` lower endwall plane |
| `SHROUD_2D` | `SHROUD` | `TRI_3`: `1,160` | `660` | `y = 0.35` upper endwall plane |
| `INLET_2D` | `INLET` (`MIXED`) | `TRI_3`: `90` + `QUAD_4`: `50` (`140`) | `121` | `z = 0.41993` inlet plane (`x in [-0.40605, -0.20605]`) |
| `OUTLET_2D` | `OUTLET` (`MIXED`) | `TRI_3`: `68` + `QUAD_4`: `50` (`118`) | `109` | `z = -0.26481` outlet plane (`x in [-0.09653, 0.10347]`) |
| `PERIODICHIGH_2D` | `PERIODICHIGH` (`MIXED`) | `TRI_3`: `2,500` + `QUAD_4`: `455` (`2,955`) | `1,771` | Centroid `(-0.09814, 0.17304, 0.17474)` |
| `PERIODICLOW_2D` | `PERIODICLOW` (`MIXED`) | `TRI_3`: `2,500` + `QUAD_4`: `455` (`2,955`) | `1,771` | Centroid `(-0.29814, 0.17304, 0.17474)` |

- **Periodicity**: `PERIODICLOW_2D` to `PERIODICHIGH_2D` forms a **translational periodicity** pair along `x` with pitch vector `dx = +0.20, dy = 0, dz = 0`. No `ZoneGridConnectivity` node is stored (verify point-to-point matching via spatial k-d tree pairing).

## 3. Mesh Quality & Topology (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 2.31891e-11` (`n_inverted = 0` — no inverted cells)
- `min_sj = 0.178844` (`n_negative_jacobian = 0`)
- `min_ang = 8.2491 deg`, `is_valid_quality = true`
- Topology: `is_conformal = true`, `n_exterior_faces = 23,118`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` Compatibility & Deformation Notes

- **Read Status**: **PASS** (all 277,719 cells and 7 patches read losslessly via transparent ADF conversion and `CGNS_MIXED` sequential fallback).
- **Coordinate System & Deformation Notes**:
  - Linear cascade frame: `y` is spanwise height (`HUB_2D` at `y = 0`, `SHROUD_2D` at `y = 0.35`), `z` is streamwise (flow enters at `z ~= 0.42` and exits at `z ~= -0.265`, along `-z`), and `x` is the translational pitch direction.
  - Primary testbed for blade FFD deformation, planar endwall sliding constraints (`HUB_2D` / `SHROUD_2D`), and translational periodic pairing.
