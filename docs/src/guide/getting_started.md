# Getting Started

`MeshAmoeba.jl` provides an end-to-end, Enzyme-differentiable workflow that maps a vector
of design variables $\alpha$ through surface parameterization (B-spline FFD), volume mesh
deformation (IDWarp), and geometric constraints, while keeping mesh I/O and configuration
strictly decoupled from any specific CFD or FEM solver.

For schema details on every YAML section, see the
[Configuration Reference](../reference/configuration.md). For deeper mathematical
formulations, see:

- [FFD Parameterization](ffd_parameterization.md)
- [IDWarp & Reverse AD](idwarp_adjoint.md)
- [Geometric Constraints](geometric_constraints.md)

## Quick Inspection and Lossless CGNS Export

To load a baseline mesh, inspect cell quality [grandy1997, stimpson2007](@cite), and write
diagnostic VTK or lossless CGNS files:

```julia
using MeshAmoeba

cfg = load_config("path/to/config.yml")
mesh = read_mesh(cfg)
reports = compute_mesh_quality(mesh)
export_mesh_vtk("output/baseline", mesh; include_quality = true)

# Copy the source .cgns and overwrite only GridCoordinates in place
write_mesh(cfg, mesh)
```

`CGNSOverwriteWriter` copies the baseline `.cgns` file and updates only
`GridCoordinates/Coordinate{X,Y,Z}/data` using the original HDF5 floating-point type,
preserving all boundary conditions, connectivity, and solver metadata.

## Minimal Configuration Snippet

A monolithic `.yml` file configures mesh I/O, output handling, optional FFD and
design-variable chains, volume IDWarp options, and geometric constraints:

```yaml
metadata:
  name: wing_demo
  description: Minimal FFD + IDWarp + constraint session
  schema_version: 2

mesh:
  name: wing_domain
  cgns_zone: Fluid
  reader:
    type: cgns
    path: meshes/wing.cgns
    unit: m
  patches:
    wing:
      kind: wall
      motion: deform
    farfield:
      kind: boundary
      motion: fixed

output:
  directory: output/wing_demo
  cgns_export:
    enabled: true
    mode: cgns_overwrite
    filename: deformed.cgns
  vtk_export:
    enabled: true
    surface: true
    volume: true

ffd:
  blocks:
    - name: wing_box
      type: box
      dim: 3
      min: [-0.1, -0.1, -0.1]
      max: [1.1, 1.1, 0.2]
      n_cp: [4, 3, 2]
      bind:
        patches: [wing]

design_variables:
  - name: wing_le_z
    type: local_shift
    target_indices: [1, 2, 3, 4]
    direction: [0.0, 0.0, 1.0]
    scale: 0.05
    bounds: [-1.0, 1.0]

idwarp:
  rotation_extractor: procrustes
  a_exp: 3.0
  b_exp: 5.0
  alpha: 0.25
  error_tol: 1.0e-3
  pushup_mode: area_weighted
  n_chunks: auto

constraints:
  - name: enclosed_volume
    type: gauss_volume
    surface_patches: [wing]
    relative: true
    sense: min
    min_value: 1.0
  - name: spar_keepout
    type: obstacle_containment
    mode: keep_out
    surface_patches: [wing]
    obstacle_file: obstacles/spar.stl
    ks_rho: 80.0
    min_clearance: 0.005
```

Obstacle STL files loaded through configuration or directly with `read_stl` support
binary and ASCII formats, spatial-hash vertex welding, and optional unit scaling via
`read_stl(path; scale = 1.0)`.

## End-to-End Session Workflow

`build_session` reads the mesh and constructs a reusable `DeformationSession` combining
the FFD parameterization, design-variable chain, surface constraints, per-zone IDWarp
stages, and geometric constraints. You can pass `threaded = true` (or `false`) to control
chunked parallel volume deformation.

```julia
using MeshAmoeba

# 1. Load and validate configuration, then build a reusable session
cfg = load_config("path/to/config.yml")
session = build_session(cfg)

# 2. Evaluate primal deformation and geometric constraints
alpha = zeros(Float64, session.n_dv)
alpha[1] = 0.2

# Mutates session.mesh in place and returns session.mesh
deform!(session, alpha)
X_vols = [z.coords for z in session.mesh.zones]

g = zeros(Float64, session.n_constraints)
eval_session_constraints!(g, session, alpha)

# 3. Forward-mode JVP for both volume coordinates and constraints
d_alpha = zeros(Float64, session.n_dv)
d_alpha[1] = 1.0
dX_vols = [zeros(Float64, size(z.X_vol0)) for z in session.pipeline.zones]
dg_out = zeros(Float64, session.n_constraints)
session_jvp!(dX_vols, dg_out, session, alpha, d_alpha)

# 4. Reverse-mode VJPs for combined (volume + constraint) and constraint-only gradients
X_vol_bars = [randn(size(z.X_vol0)) for z in session.pipeline.zones]
g_bar = ones(Float64, session.n_constraints)
d_alpha_total = zeros(Float64, session.n_dv)
session_vjp!(d_alpha_total, session, alpha, X_vol_bars, g_bar)

d_alpha_con = zeros(Float64, session.n_dv)
session_constraints_vjp!(d_alpha_con, session, alpha, g_bar)

# 5. Export deformed CGNS / VTK outputs (uses session.mesh) and persist configuration
export_session(session; output_dir = "output/wing_demo")
cfg_dict = config_to_dict(cfg)
save_config("output/wing_demo/resolved_config.yml", cfg)
```

## Working Directly with the Low-Level Pipeline

When embedding `MeshAmoeba.jl` inside an adjoint solver loop that manages surface
wall-distance sensitivities or custom `surf_map!(X_surfs, alpha)` closures, use
`DeformationPipeline` directly:

- `deform!(X_vols, pipeline, alpha)` evaluates $\alpha \to X_{\mathrm{surf}} \to X_{\mathrm{vol}}$.
- `deform_jvp!(dX_vols, pipeline, alpha, d_alpha)` computes directional derivatives in
  Enzyme forward mode.
- `deform_vjp!(d_alpha, pipeline, alpha, X_vol_bars)` computes the full reverse-mode
  gradient $\alpha_{\mathrm{bar}} = (\partial X_{\mathrm{vol}} / \partial \alpha)^\top \bar{X}_{\mathrm{vol}}$.
- `volume_vjp!` and `surface_vjp!` split the reverse pass at the surface interface so
  external wall-distance adjoints can be accumulated onto $\bar{X}_{\mathrm{surf}}$ before
  backpropagating to $\alpha$.

See the [IDWarp & Pipeline API](../api/idwarp_pipeline.md) and
[Mesh & Configuration API](../api/mesh_config.md) for full signatures.

## Next Steps

- Enable `normalize_ks: true` on dense-mesh `obstacle_containment` entries to subtract
  `log(15 * m * n) / ks_rho` from `KS_clear`; see
  [Geometric Constraints](geometric_constraints.md).
- For turbomachinery domains using `meridional_2d` nesting, tip clearance preservation, and
  unified flowpath deformation, see [FFD Parameterization](ffd_parameterization.md) and
  [IDWarp & Reverse AD](idwarp_adjoint.md).
- For interactive 3D mesh inspection, FFD gizmo editing, live constraint telemetry, and
  perturbation stress tests, see the decoupled Web GUI quick start in `apps/gui/README.md`
  (zero web dependencies are added to the core `Project.toml`).
