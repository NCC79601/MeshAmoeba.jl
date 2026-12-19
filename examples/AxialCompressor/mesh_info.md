# AxialCompressor — Mesh Info

This case includes 3 single-passage CGNS **ADF** meshes exported from ANSYS TurboGrid
(Base: `Base`, Zone: `Passage`, `Unstructured`, `Float64`, units not explicitly stored,
rotation axis along `z`, radial coordinate `r_xy = hypot(x, y)`).

## 1. Mesh Overview & Quality (`compute_mesh_quality`)

| Filename | Size | Nodes | Cells & Types | Bounding Box & Radial Range | Quality (`min_vol` / `min_sj` / `min_ang` / inverted / neg_sj) | `CGNSReader` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `R1_mesh.cgns` | 8.07 MB | `126,214` | `118,783` (`HEXA_8` `117,873` + `PENTA_6` `910`) | `x in [-0.05153, 0.01167]`, `y in [0.05418, 0.11]`, `z in [-0.07, 0.0247]`, `r_xy in [0.06, 0.11]` | `1.2149e-14` / `0.25785` / `12.9033 deg` / `0` / `0` | **PASS** |
| `R1_nonconformal_mesh.cgns` | 7.70 MB | `127,488` | `118,757` (`HEXA_8` `118,757`) | Shroud tip includes non-conformal GGI seam | `1.18022e-14` / `0.44989` / `26.7369 deg` / `0` / `0` (with `check_conformal=false`) | **Rejected by default** (non-conformal slit) |
| `S1_mesh.cgns` | 4.39 MB | `70,479` | `65,000` (`HEXA_8` `65,000`) | `x in [-0.00788, 0.03314]`, `y in [0.06192, 0.1074]`, `z in [0.02236, 0.12]`, `r_xy in [0.06385, 0.1074]` | `1.72245e-14` / `0.80362` / `53.477 deg` / `0` / `0` | **PASS** |

## 2. Boundary Patches & TurboGrid Export Characteristics

- **Rotational Periodicity (about `z` axis)**:
  - `R1_mesh` / `R1_nonconformal_mesh`: `INBlock PER1/2` and `Passage PER1/2` span `24.0 deg` (`15` blades).
  - `S1_mesh`: `OUTBlock PER1/2` and `Passage PER1/2` span `15.6522 deg` (`23` blades).
- **Conformal Internal Block Interfaces inside `ZoneBC` (`PointRange` / `FaceCenter`, 17 patches total)**:
  - Alongside physical patches (`BLADE` `3,438` faces: `70 TRI_3 + 3,368 QUAD_4`; `Passage SHROUD` `3,085` faces: `70 TRI_3 + 3,015 QUAD_4`; `Passage HUB` `2,227` faces; `INBlock INFLOW`; `Passage OUTFLOW`; `PER1/2`), TurboGrid retains conformal block-to-block internal faces inside `ZoneBC`:
    - `R1`: `INFLOW Passage` (`989` faces) <-> `OUTFLOW INBlock` (`989` faces), sharing all `1,056 / 1,056` node IDs.
    - `S1`: `INFLOW OUTBlock` (`600` faces) <-> `OUTFLOW Passage` (`600` faces).
  - **Topology Verification (`validate_zone_topology`)**: Both `R1_mesh` and `S1_mesh` satisfy `is_conformal = true`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`, and `mixed_interface_patches = []`. Pure interior patches (face incidence `2`) are automatically identified in `internal_interface_patches` (`R1`: `["INFLOW Passage", "OUTFLOW INBlock"]`; `S1`: `["INFLOW OUTBlock", "OUTFLOW Passage"]`) and removable via `strip_internal_interface_patches`.

## 3. `R1_nonconformal_mesh.cgns` Non-Conformal Seam Details

- Compared with `R1_mesh`, `ZoneBC` contains two tip-gap GGI interface patches (with **no** `ZoneGridConnectivity` entry):
  - `SHROUD TIP GGI SIDE 1`: `715` `QUAD_4` faces, `784` nodes, `z in [-0.01364, 0.01083]`, `r_xy in [0.10789, 0.10974]`
  - `SHROUD TIP GGI SIDE 2`: `819` `QUAD_4` faces, `896` nodes, identical spatial footprint, sharing only `28` node IDs (`44` coincident coordinates) with `SIDE 1`.
- **Rejection Verification**: `read_mesh(CGNSReader(), ...)` with default `check_conformal = true` detects the zero-gap opposite-normal overlap (`709` slit faces under tightened `min_edge` tolerance and `-0.98` normal threshold) on `(SHROUD TIP GGI SIDE 1, SHROUD TIP GGI SIDE 2)` and raises an error. Pass `check_conformal = false` to inspect for diagnostics.
