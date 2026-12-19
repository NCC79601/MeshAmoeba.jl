# CentrifugalCompressor — Mesh Info

This case includes 3 single-passage centrifugal compressor stage component CGNS **ADF**
meshes exported from ANSYS TurboGrid (Base: `Base`, Zone: `Passage`, `Unstructured`,
`Float64`, units not explicitly stored, rotation axis along `z`, radial coordinate
`r_xy = hypot(x, y)`).

## 1. Mesh Overview & Quality (`compute_mesh_quality`)

| Filename (Component) | Size | Nodes | Cells & Types | Bounding Box & Radial Range | Quality (`min_vol` / `min_sj` / `min_ang` / inverted) | `CGNSReader` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `IMP_mesh.cgns` (Impeller) | 18.34 MB | `284,007` | `265,664` (`HEXA_8` `261,940` + `PENTA_6` `3,724`) | `x in [-0.05772, 0.06011]`, `y in [-0.00674, 0.095]`, `z in [-0.1, 6.251e-6]`, `r_xy in [0.01999, 0.095]` | `1.0043e-14` / `0.14867` / `7.3979 deg` / `0` | **PASS** |
| `RD_mesh.cgns` (Radial Diffuser) | 3.06 MB | `48,515` | `44,070` (`HEXA_8` `44,070`) | `x in [-0.06874, 0.00465]`, `y in [0.09014, 0.12218]`, `z in [-0.02, 4.81e-21]`, `r_xy in [0.095, 0.125]` | `1.80127e-14` / `0.80527` / `53.6364 deg` / `0` | **PASS** |
| `AD_mesh.cgns` (Axial Diffuser / Deswirl) | 2.30 MB | `36,050` | `32,616` (`HEXA_8` `32,616`) | `x in [-0.05163, 0.01022]`, `y in [0.12235, 0.16]`, `z in [-0.02, 0.12]`, `r_xy in [0.125, 0.16]` | `3.72365e-14` / `0.84279` / `57.4358 deg` / `0` | **PASS** |

## 2. Boundary Patches & Periodicity

- **`IMP_mesh.cgns`**: `22` `ZoneBC` patches (`PointRange` / `FaceCenter`), including `Main Blade` (`7,392` faces) and `Splitter Blade 1` (`5,056` faces); rotational pitch `51.4286 deg` about `z` (`7` main+splitter sectors).
- **`RD_mesh.cgns`**: `11` `ZoneBC` patches; rotational pitch `21.1765 deg` about `z` (`17` blades).
- **`AD_mesh.cgns`**: `17` `ZoneBC` patches; rotational pitch `15.6522 deg` about `z` (`23` blades).
- **TurboGrid Export Note**: Like `AxialCompressor`, combined TurboGrid exports retain conformal block-to-block internal interface patches in `ZoneBC` (`INFLOW Passage` / `OUTFLOW INBlock`, etc.), which are detected and stripped via `strip_internal_interface_patches`.

## 3. `MeshAmoeba.CGNSReader` Compatibility & Topology Verification

- **Read & Validation Status**: All three ADF meshes **PASS** `CGNSReader` (`check_conformal = true`) and `validate_zone_topology` with `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`, `mixed_interface_patches = []`, `n_inverted = 0`, `n_negative_jacobian = 0`, and `is_valid_quality = true`.
  - Automatically detected `internal_interface_patches`: `IMP` = `["INFLOW Passage", "OUTFLOW INBlock"]`, `AD` = `["INFLOW OUTBlock", "OUTFLOW Passage"]`, `RD` = `[]`.
- **Key Deformation Scenarios**:
  - `IMP` features a strongly curved axial-to-radial meridional flowpath with main and splitter blades, serving as the primary benchmark for nested meridional-blade FFD and axisymmetric endwall projection.
  - Combined with `RD` (radial channel) and `AD` (turning axial diffuser), the stage validates coordinate mapping and periodic constraints across diverse flowpath orientations.
