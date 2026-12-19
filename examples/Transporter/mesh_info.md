# Transporter — Mesh Info

## 1. File & Basic Topology

| Field | Value |
| :--- | :--- |
| Filename | `Transporter_mesh.cgns` |
| Size / Format | 29.22 MB / CGNS **HDF5** (exported from STAR-CCM+) |
| Base / Units | `Base` / `Meter` |
| Zone | `Region` (`Unstructured`, `Float64`) |
| Nodes / Cells | `65,535` nodes / `318,832` cells |
| Cell Type Distribution | `TETRA_4`: `307,004` + `PYRA_5`: `11,828` (no `PENTA_6` prisms; pyramids transition directly from quad boundary faces to tetrahedra) |
| Bounding Box | `x in [-9.9976, 9.9976]`, `y in [-9.996, 7.655e-15]`, `z in [-9.9974, 9.9974]` (`y <= 0` half-model) |

## 2. Boundary Patches (`ZoneBC`, `PointRange` / `FaceCenter`, 9 patches)

- Contains fuselage, wing, nacelle, tail surfaces, engine inlet/outlet, farfield, and half-model symmetry plane.
- **32-Character CGNS Identifier Truncation**: STAR-CCM+ hierarchical names hit the CGNS 32-character limit, yielding truncated stored names such as:
  - `Fluid.generictransport.EngineInl`
  - `Fluid.generictransport.EngineOut`
  - `Fluid.generictransport.Horizonta`
- Use `cgns_patch` aliasing in `config.yml` to map these exact stored CGNS names to clean ergonomic aliases (e.g., `engine_inlet`, `engine_outlet`, `horizontal_tail`).

## 3. Mesh Quality (`compute_mesh_quality`)

- `min_vol = 4.9179e-10` (`n_inverted = 0`)
- `min_sj = 0.02927` (`n_negative_jacobian = 0`)
- `min_ang = 2.86 deg` (sharp minimum angle, all volumes and scaled Jacobians strictly positive)

## 4. `MeshAmoeba.CGNSReader` Compatibility & Deformation Notes

- **Read Status**: **PASS** (validates hybrid `TETRA_4 + PYRA_5` cell reading and topology validation).
- **Coordinate System & Deformation Notes**:
  - Full 3D half-model external aerodynamics configuration (`y <= 0` symmetry plane, large farfield domain) validating hybrid `TETRA_4 + PYRA_5` handling, symmetry-plane constraints, and `cgns_patch` aliasing for truncated 32-character CGNS identifiers.
