# STARCompressor — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `STARCompressor_mesh.cgns` |
| Size / Format | 25.64 MB / CGNS **HDF5** (exported from STAR-CCM+) |
| Base / Units | `Base` / `Kilogram, Meter, Second, Kelvin, Degree` (`z` axial, `r_xy` radial) |
| Zone 1 (`R1.FlowpathR1`) | `119,362` nodes / `110,870` cells (`HEXA_8` `110,750` + `PENTA_6` `120`) |
| Zone 2 (`S1.FlowpathS1`) | `109,921` nodes / `101,920` cells (`HEXA_8` `101,920`) |
| Total | `229,283` nodes / `212,790` cells (**multi-zone mesh**) |

## 2. `ZoneGridConnectivity` (Periodic & Stage Interfaces, all `Abutting`)

| Zone | Connectivity Name | Face Counts (side A <-> side B) | Description |
| :--- | :--- | :--- | :--- |
| `R1.FlowpathR1` | `FlowpathR1:FlowpathR1` | `1,920 <-> 1,920` | `R1` self-periodicity (`R1PeriodicHigh/Low`, `15` blades) |
| `S1.FlowpathS1` | `FlowpathS1:FlowpathS1` | `2,320 <-> 2,320` | `S1` self-periodicity (`S1PeriodicHigh/Low`, `23` blades) |
| `R1` <-> `S1` | `FlowpathR1:FlowpathS1` | `1,000 <-> 1,040` | **Non-conformal stage mixing-plane** (unmatched node layout) |

## 3. Mesh Quality & Topology (`compute_zone_quality` / `validate_zone_topology`)

- **Zone 1 (`R1.FlowpathR1`)**:
  - `min_vol = 3.2398e-15` (`n_inverted = 0` — no inverted cells)
  - `min_sj = -6.238e-4` (`n_negative_jacobian = 86`), `min_ang = -83.05 deg`
  - Topology: `is_conformal = true`, `n_exterior_faces = 16,946`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`, `mixed_interface_patches = []`
- **Zone 2 (`S1.FlowpathS1`)**:
  - `min_vol = 1.9792e-14` (`n_inverted = 0` — no inverted cells)
  - `min_sj = -1.328e-3` (`n_negative_jacobian = 80`), `min_ang = -85.94 deg`
  - Topology: `is_conformal = true`, `n_exterior_faces = 15,736`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`, `mixed_interface_patches = []`
- **Overall Validity**: `is_valid_quality = true`. Negative corner scaled Jacobians occur strictly inside thin hub-fillet boundary-layer cells whose total signed volumes remain strictly positive.

## 4. `MeshAmoeba.CGNSReader` Compatibility & Deformation Notes

- **Read/Write Status**: **PASS** (verified multi-zone reading with `check_conformal = true` and lossless multi-zone HDF5 overwrite round-trip with `max_diff = 0.0`).
- **Quality Criterion & Mixing-Plane Strategy**:
  1. `ZoneQualityReport` separates `n_inverted` (`vol <= 0`, hard validity check) from `n_negative_jacobian` (`sj <= 0`, diagnostic warning), so the baseline `STARCompressor` mesh passes `is_valid_quality`.
  2. `FlowpathR1:FlowpathS1` (`1,000 <-> 1,040` non-conformal mixing-plane): modeled in Sprint 02 as a shared axisymmetric meridional curve embedded in the 2D meridional FFD space, permitting tangential sliding on the surface of revolution with active-set implicit-function-theorem (`adjoint method`) `EnzymeRules` differentiation.
