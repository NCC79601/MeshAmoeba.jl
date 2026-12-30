# Configuration Reference

`MeshAmoeba.jl` uses a single monolithic `.yml` configuration file parsed through the
type-registry pattern (`config_name`, `from_config`, `validate_component`). Validated
`DeformationConfig` objects can be serialized back to nested dictionaries or YAML files
via `config_to_dict(cfg)` and `save_config(path, cfg)` for reproducible round-trip
workflows.

## Top-Level Sections

- `metadata`: `name`, `description`, `schema_version` (strictly `2`, matching
  `CURRENT_CONFIG_SCHEMA_VERSION`; deformation sidecar state files use
  `CURRENT_STATE_SCHEMA_VERSION = 1`).
- `mesh`:
  - `coordinate_system`: `"cartesian"` (default) or `"cylindrical"` (`origin`, `axis`).
  - `reader`: `"cgns"` with `path` and `unit` (`"m"`, `"cm"`, `"mm"`, `"in"`).
  - Single-zone (`mesh.patches`) or multi-zone (`mesh.zones`) definitions, where each zone
    specifies per-patch orthogonal `kind` (`wall`, `boundary`, `symmetry`, `periodic`,
    `internal`, and in cylindrical coordinates `hub`, `shroud`, `mixing_plane`) and `motion`
    (`deform`, `fixed`, `slide`, `free`; `kind: wall` accepts `motion: free` for unbound
    passive walls), optional `cgns_patch` / `cgns_patches` / `cgns_atoms` selectors,
    `periodicity` (`none`, `rotational`, `translational`), `symmetry_planes`, and optional
    cylindrical `clearances`.
- `output`:
  - `directory`, `cgns_export` (`enabled`, `mode: "cgns_overwrite"`, `filename`), and
    `vtk_export` (`enabled`, `surface`, `volume`).
- Optional parameterization sections (omitted when unused):
  - `ref_geom`: named non-AD reference geometry primitives (`point`, `axis`, `plane`, `curve`).
  - `ffd`: 2D/3D B-spline FFD blocks (`box`, `control_points`, `meridional_2d`) with
    explicit non-empty `bind` (`zones`, `patches` with optional `free_exterior` subset, or
    `container: true`), optional nested couplings (`root`, `param_space`,
    `physical_additive`, `rigid_translate`), and `clamped_faces` (must be zero for
    `rigid_translate`).
  - `design_variables`: strictly ordered operator chain (`bare_cp`, `local_shift`,
    `section_twist`, `section_scale`, `rigid_axis_rotation`).
  - `surface_constraints`: ordered post-FFD constraints (`mirrored_cp`, `plane_projection`).
  - `idwarp`: inverse-distance weighted volume mesh deformation settings
    (`rotation_extractor`, `a_exp`, `b_exp`, `alpha`, `l_def_factor`, `leaf_size`,
    `error_tol`, `pushup_mode`, `n_chunks`, and optional `post_smoothing` variational
    post-smoother settings).
  - `constraints`: optional geometric constraints evaluated on deformed surface patches
    (`thickness_0d`, `thickness_1d`, `thickness_2d`, `gauss_volume`,
    `hexa_partial_volume`, `surface_area`, `menger_curvature_sq`,
    `obstacle_containment`) with `:raw` or smooth Kreisselmeier--Steinhauser (`:ks`)
    aggregation. Obstacle containment entries require `mode` (`"keep_out"` or
    `"contain_inside"`), `obstacle_file` (binary or ASCII STL path), and optional
    non-negative `min_clearance`, `obstacle_unit` (`"m"`, `"cm"`, `"mm"`, `"in"`;
    mutually exclusive with `obstacle_scale`), `obstacle_scale` (positive finite
    `Float64`, default `1.0`), and `normalize_ks` (`Bool`, default `false`, subtracting
    `log(15 * m * n) / ks_rho` for dense meshes).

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
      kind: boundary
      motion: free
    engine_outlet:
      cgns_patch: Fluid.generictransport.EngineOut
      kind: boundary
      motion: free
    symmetry:
      cgns_patch: Fluid.Enclosure.Symmetry
      kind: symmetry
      motion: slide
  symmetry_planes:
    - name: y_symmetry
      origin: [0.0, 0.0, 0.0]
      normal: [0.0, 1.0, 0.0]
      patches:
        - symmetry
```

## Optional FFD, Clearances & Design Variables Schema

```yaml
mesh:
  coordinate_system:
    type: cylindrical
    origin: [0.0, 0.0, 0.0]
    axis: [0.0, 0.0, 1.0]
  zones:
    - name: rotor
      cgns_zone: Rotor
      reader: { type: cgns, path: meshes/rotor.cgns, unit: m }
      patches:
        blade:  { kind: wall, motion: deform }
        hub:    { kind: hub, motion: slide }
        shroud: { kind: shroud, motion: slide }
        inlet:  { kind: mixing_plane, motion: slide }
        outlet: { kind: mixing_plane, motion: slide }
      clearances:
        - endwall: shroud
          patches: [blade]
          mode: prescribed
          clearance: 0.0005

ref_geom:
  - name: hinge_axis
    type: axis
    origin: [0.0, 0.02, 0.0]
    direction: [0.0, 1.0, 0.0]

ffd:
  blocks:
    - name: meridional
      type: meridional_2d
      dim: 2
      min: [-0.02, 0.06]
      max: [0.06, 0.11]
      n_cp: [5, 4]
      clamped_faces: [[1, 1], [0, 0]]
      bind:
        zones: [rotor]
    - name: blade_box
      type: box
      dim: 3
      min: [-0.01, 0.06, -0.02]
      max: [0.02, 0.11, 0.02]
      n_cp: [4, 4, 3]
      parent: meridional
      nesting_mode: physical_additive
      bind:
        patches: ["rotor:blade"]

design_variables:
  - name: ngv_stagger
    type: rigid_axis_rotation
    target_indices: [1, 2, 3, 4]
    ref_axis: hinge_axis
    scale: 0.1
    bounds: [-2.0, 2.0]

surface_constraints:
  - name: sym_plane
    type: plane_projection
    patches: [symmetry]
    origin: [0.0, 0.0, 0.0]
    normal: [0.0, 1.0, 0.0]

idwarp:
  rotation_extractor: procrustes # or rodrigues
  a_exp: 3.0
  b_exp: 5.0
  alpha: 0.25
  l_def_factor: 1.0
  leaf_size: 8
  error_tol: 1.0e-3
  pushup_mode: area_weighted     # or unweighted
  n_chunks: auto                 # integer chunk count or auto (0)
  post_smoothing:
    enabled: false               # opt-in Stage-2 physical-space post-smoothing
    target_scaled_jacobian: 0.10 # per-corner min(target, 0.5 * baseline_sj)
    bl_weight: 1.0               # boundary-layer edge target weight
    untangle_weight: 100.0       # C^2 cubic-hinge untangling weight
    grad_tol: 1.0e-8             # stationarity tolerance for exact IFT adjoint
    max_newton_iter: 50          # maximum Newton-CG iterations

constraints:
  - name: wing_thickness_grid
    type: thickness_2d
    surface_patches: [wing]
    aggregation: ks
    ks_rho: 50.0
    relative: false
    sense: min
    min_value: 0.01
    projection_dir: [0.0, 0.0, 1.0]
    grid_samples: [5, 4]
    points:
      - [0.1, 0.0, 0.0]
      - [0.9, 0.0, 0.0]
      - [0.1, 1.0, 0.0]
      - [0.9, 1.0, 0.0]
  - name: enclosed_volume
    type: gauss_volume
    surface_patches: [body]
    relative: true
    sense: min
    min_value: 1.0
  - name: le_curvature
    type: menger_curvature_sq
    surface_patches: [blade]
    aggregation: ks
    ks_rho: 40.0
    sense: max
    max_value: 500.0
    curve_ref: le_curve
    grid_samples: [20]
  - name: spar_clearance
    type: obstacle_containment
    mode: keep_out                 # or contain_inside
    surface_patches: [wing]
    obstacle_file: obstacles/spar.stl
    obstacle_unit: mm              # "m", "cm", "mm", "in" (or use obstacle_scale)
    ks_rho: 80.0
    min_clearance: 0.005
    normalize_ks: true             # subtract log(15 * m * n) / ks_rho for dense meshes
```
