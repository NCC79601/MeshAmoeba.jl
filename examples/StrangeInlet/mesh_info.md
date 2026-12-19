# StrangeInlet — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `StrangeInlet_mesh.cgns` |
| Size / Format | 5.26 MB / CGNS **ADF** (exported from ANSYS Meshing) |
| Base / Dimensions | `BASE#1` (`cell_dim = 3`, `phys_dim = 3`) |
| Zone | `StrangeInlet_mesh` (`Unstructured`, `Float64`) |
| Units | Not explicitly stored |
| Nodes / Cells | `36,931` nodes / `136,205` cells |
| Cell Type Distribution | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `105,092` + `PENTA_6` `30,384` + `PYRA_5` `729` |
| Bounding Box | `x in [-14.9853, 14.9808]`, `y in [-1.83e-15, 14.9564]`, `z in [-15.0, 14.9822]` (`y >= 0` half-model) |

## 2. Boundary Patches (`ZoneBC`, `PointList` / `FaceCenter`, 11 patches)

| Patch Name | Section | Face Types & Count | Nodes | Geometry (`x` axial, `r_yz = hypot(y, z)`) |
| :--- | :--- | :--- | :--- | :--- |
| `CENTERBODY_2D` | `CENTERBODY` | `TRI_3`: `534` | `299` | `x in [1.35, 1.90]`, `r_yz in [6.52e-4, 0.20]` |
| `CORECOWL_2D` | `CORECOWL` | `TRI_3`: `462` | `266` | `x in [1.35, 1.60]`, `r_yz in [0.22, 0.28]` |
| `ENGINEINLET_2D` | `ENGINEINLET` (`MIXED`) | `TRI_3`: `71` + `QUAD_4`: `120` (`191`) | `182` | `x = 0.5`, `r_yz in [0.15, 0.40]` |
| `ENGINEOUTLETCORE_2D` | `ENGINEOUTLETCORE` (`MIXED`) | `TRI_3`: `118` + `QUAD_4`: `224` (`342`) | `322` | `x = 1.35`, `r_yz in [0.20, 0.28]` |
| `ENGINEOUTLETFAN_2D` | `ENGINEOUTLETFAN` (`MIXED`) | `TRI_3`: `118` + `QUAD_4`: `233` (`351`) | `334` | `x = 1.20`, `r_yz in [0.38, 0.50]` |
| `FANCOWL_2D` | `FANCOWL` | `TRI_3`: `379` | `226` | `x in [1.20, 1.4711]`, `r_yz in [0.4865, 0.5015]` |
| `FANNOZZLE_2D` | `FANNOZZLE` | `TRI_3`: `687` | `380` | `x in [1.20, 1.60]`, `r_yz in [0.22, 0.38]` |
| `FARFIELD_2D` | `FARFIELD` | `TRI_3`: `682` | `363` | Outer spherical/hemispherical farfield (`R ~= 15`) |
| `FUSELAGE_2D` | `FUSELAGE` | `TRI_3`: `2,766` | `1,457` | `x in [-5.3927, 0.5]`, `r_yz in [0.0, 0.7441]` |
| `NACELLE_2D` | `NACELLE` | `TRI_3`: `1,982` | `1,052` | `x in [-0.1136, 1.4711]`, `r_yz in [0.40, 0.6948]` |
| `SYMMETRY_2D` | `SYMMETRY` (`MIXED`) | `TRI_3`: `3,553` + `QUAD_4`: `1,370` (`4,923`) | `3,354` | `y ~= 0` (`[-1.83e-15, 3.10e-13]`) half-model symmetry plane |

## 3. Mesh Quality & Topology (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 1.05969e-7` (`n_inverted = 0` — no inverted cells)
- `min_sj = 0.026460` (`n_negative_jacobian = 0`)
- `min_ang = 1.7171 deg`, `is_valid_quality = true`
- Topology: `is_conformal = true`, `n_exterior_faces = 13,299`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` Compatibility & Deformation Notes

- **Read Status**: **PASS** (all 136,205 cells and 11 patches read losslessly via transparent ADF conversion and `CGNS_MIXED` sequential fallback).
- **Coordinate System & Deformation Notes**:
  - `x` is the axial direction and `y = 0` is the half-model symmetry plane (fix `y` while permitting in-plane `x, z` sliding); radial coordinates lie in the `y-z` plane (`r_yz`).
  - Multiple adjacent nacelle/fuselage components require careful symmetry-plane FFD constraint enforcement and in-plane sliding or fixing of the engine inlet/exhaust planes (`ENGINEINLET_2D`, `ENGINEOUTLETCORE_2D`, `ENGINEOUTLETFAN_2D`).
