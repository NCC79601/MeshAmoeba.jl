# VariableNGV — Mesh Info

This directory tracks two mesh files (only the conformal mesh is referenced by `config.yml`):
1. `VariableNGV_mesh.cgns` (~10 MB, regenerated): standard conformal tetrahedron + prism + pyramid mesh exported from STAR-CCM+ with `Generate only standard prismatic cells` enabled (primary test case).
2. `VariableNGV_mesh_withpoly.cgns` (~28 MB, retained): initial export containing `NGON_n` / `NFACE_n` polyhedral cells, used strictly as a negative rejection test case.

## 1. Primary Mesh Topology & Cell Distribution (`VariableNGV_mesh.cgns`)

| Field | Value |
| :--- | :--- |
| Filename / Format | `VariableNGV_mesh.cgns` / CGNS **HDF5** (exported from STAR-CCM+) |
| Base / Zone | `Base` / `Region` (`Unstructured`, `Float64`, `Meter`) |
| Nodes / Cells | `58,740` nodes / `158,592` cells |
| Cell Type Distribution (`Section Region`, `CGNS_MIXED`, code=20) | `PENTA_6`: `84,170` + `TETRA_4`: `74,322` + `PYRA_5`: `100` |
| Bounding Box | `x in [-0.01400, 0.00920]`, `y in [0.01772, 0.02983]`, `z in [-0.01927, 0.02116]` (`z` axial, `r_xy` radial) |

## 2. Boundary Patches (`9` Standard `TRI_3` Sections + `ZoneBC`)

| Section / Patch Name | `TRI_3` Faces | Role & Characteristics |
| :--- | :--- | :--- |
| `Passage.Blade` | `4,147` | Main vane airfoil surface |
| `Passage.HubHinge` | `1,046` | Hub rotational hinge region (conformally connected to `Hub` and `Blade`) |
| `Passage.Hub` | `5,024` | Remaining hub endwall surface |
| `Passage.ShroudHinge` | `967` | Shroud rotational hinge region (conformally connected to `Shroud` and `Blade`) |
| `Passage.Shroud` | `4,556` | Remaining shroud endwall surface |
| `Passage.Inlet` | `48` | Inlet boundary |
| `Passage.Outlet` | `84` | Outlet boundary |
| `Passage.PeriodicHigh` | `506` | Rotational periodic high side (`30.0 deg` pitch, `12` blades) |
| `Passage.PeriodicLow` | `506` | Rotational periodic low side |

## 3. Mesh Quality & Topology (`VariableNGV_mesh.cgns`)

- `min_vol = 7.97611e-15` (`n_inverted = 0` — no inverted cells)
- `min_sj = 0.019282` (`n_negative_jacobian = 0`)
- `min_ang = 1.0644 deg`, `is_valid_quality = true`
- Topology: `is_conformal = true`, `n_exterior_faces = 16,884`, `n_uncovered_exterior_faces = 0`, `n_nonconformal_faces = 0`, `mixed_interface_patches = []`
- Write-back: `write_mesh(CGNSOverwriteWriter(), ...)` HDF5 coordinate overwrite round-trip matches exactly (`max_diff = 0.0`).

## 4. Negative Test Case (`VariableNGV_mesh_withpoly.cgns`)

- Contains `Polyfaces_Region` (`NGON_n`, code=22), `Region` (`NFACE_n`, code=23), and 9 `NGON_n` boundary sections.
- `read_mesh(CGNSReader(), "VariableNGV_mesh_withpoly.cgns")` rejects the file with a clear error:
  > `Unsupported polyhedral/polygonal CGNS Elements_t type code 22 (NGON_n)...`

## 5. Deformation Notes

- `Passage.Blade` rotates rigidly (or under combined shape+hinge deformation) by `20 deg+` about a hinge axis while `Passage.HubHinge` and `Passage.ShroudHinge` rotate conformally against the hub and shroud surfaces, testing robustness of dense prism boundary layers and periodic interfaces under large variable-geometry rotations.
