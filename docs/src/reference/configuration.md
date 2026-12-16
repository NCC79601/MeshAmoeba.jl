# Configuration Reference

`MeshAmoeba.jl` uses a single monolithic `.yml` configuration file parsed through the
type-registry pattern (`config_name`, `from_config`, `validate_component`).

## Top-Level Sections

- `metadata`: `name`, `description`, `schema_version` (`>= 1`).
- `mesh`:
  - `coordinate_system`: `"cartesian"` (default) or `"cylindrical"` (`origin`, `axis`).
  - `reader`: `"cgns"` with `path` and `unit` (`"m"`, `"cm"`, `"mm"`, `"in"`).
  - Single-zone (`mesh.patches`) or multi-zone (`mesh.zones`) definitions, where each zone
    specifies per-patch roles (`moving`, `fixed`, `free`, `periodic`, `symmetry`),
    `periodicity` (`none`, `rotational`, `translational`), and `symmetry_planes`.
- `output`:
  - `directory`, `cgns_export` (`enabled`, `mode: "cgns_overwrite"`, `filename`), and
    `vtk_export` (`enabled`, `surface`, `volume`).
