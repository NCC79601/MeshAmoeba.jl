# Configuration Reference

`MeshAmoeba.jl` uses a single monolithic `.yml` configuration file parsed through the
type-registry pattern (`config_name`, `from_config`, `validate_component`).

## Top-Level Sections

- `metadata`: `name`, `description`, `schema_version` (`>= 1`).
- `mesh`:
  - `coordinate_system`: `"cartesian"` (default) or `"cylindrical"` (`origin`, `axis`).
  - `reader`: `"cgns"` with `path` and `unit` (`"m"`, `"cm"`, `"mm"`, `"in"`).
  - Single-zone (`mesh.patches`) or multi-zone (`mesh.zones`) definitions, where each zone
    specifies per-patch roles (`moving`, `fixed`, `free`, `periodic`, `symmetry`), optional
    `cgns_patch` aliasing, `periodicity` (`none`, `rotational`, `translational`), and
    `symmetry_planes`.
- `output`:
  - `directory`, `cgns_export` (`enabled`, `mode: "cgns_overwrite"`, `filename`), and
    `vtk_export` (`enabled`, `surface`, `volume`).

## Patch Aliasing (`cgns_patch`)

CGNS patch names exported by commercial meshers can be verbose or truncated at the 32-character
CGNS identifier limit. Each patch entry under `patches` may specify an optional `cgns_patch`
key giving the exact patch name stored in the CGNS file while exposing a clean alias key
inside `MeshAmoeba.jl`.

- When `cgns_patch` is omitted, the YAML key is used directly as the source CGNS patch name.
- Two patches in the same zone cannot map to the same source CGNS patch name.
- Periodic `partner` fields and `symmetry_planes[].patches` always reference the configured
  alias key, not the raw `cgns_patch` string.
- `read_mesh(cfg)` validates that every configured source patch exists in the CGNS zone and
  renames it to its alias without duplicating face connectivity arrays.

```yaml
mesh:
  name: transport_half
  cgns_zone: Region
  reader:
    type: cgns
    path: meshes/Transporter_mesh.cgns
    unit: m
  patches:
    engine_inlet:
      cgns_patch: Fluid.generictransport.EngineInl
      role: free
    engine_outlet:
      cgns_patch: Fluid.generictransport.EngineOut
      role: free
    symmetry:
      cgns_patch: Fluid.Enclosure.Symmetry
      role: symmetry
  symmetry_planes:
    - name: y_symmetry
      origin: [0.0, 0.0, 0.0]
      normal: [0.0, 1.0, 0.0]
      patches:
        - symmetry
```
