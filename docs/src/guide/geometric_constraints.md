# Geometric Constraints

`MeshAmoeba.jl` provides differentiable geometric constraints evaluated directly on
deformed triangulated surface coordinates `X_surf` (`3 × n_surf`). Constraints are stored
in a concrete tuple `ConstraintSet` and evaluated via compile-time unrolling with zero
runtime dispatch overhead, enabling direct Enzyme forward-mode (`constraints_jvp!`) and
reverse-mode (`constraints_vjp!`) differentiation.

## Ray-BVH Barycentric Embedding

To avoid differentiating discontinuous ray-triangle intersection logic online, query
locations for point-wise and grid-based constraints are embedded **once at baseline**:

1. `extract_surface_trimesh(zone, patch_names)` extracts a compact `SurfaceTriMesh`
   backed by a flat preorder bounding-volume hierarchy (`FlatAABBTree{3, T}`).
2. `embed_opposing_pair(trimesh, origin, dir)` performs zero-recursion two-sided ray
   casting (`ray_triangle_intersect`, `cast_ray_all_hits`) along `±dir` to find opposing
   surface hits and records each hit as a constant `BarycentricPoint{T}`:
   `(v1, v2, v3, w1, w2, w3)`.
3. Online evaluation calls `eval_barycentric_point(X_surf, bp)`:
   $$p(X_{\mathrm{surf}}) = w_1 x_{v_1} + w_2 x_{v_2} + w_3 x_{v_3},$$
   which is linear, zero-allocation, and natively differentiable with respect to `X_surf`.

## Thickness Constraints (0D / 1D / 2D)

`ThicknessConstraint{T}` measures Euclidean distances $\|p_{\mathrm{hi}} - p_{\mathrm{lo}}\|$
across embedded opposing `BarycentricPoint` pairs. Three builders cover standard
aerodynamic sampling patterns:

- `build_thickness_0d`: explicit ray origin(s) along a projection direction.
- `build_thickness_1d`: `n_pts >= 2` uniformly spaced origins along a line segment
  `[p_start, p_end]`.
- `build_thickness_2d`: bilinear `n_u × n_v` grid across corners `(p00, p10, p01, p11)`.

Each thickness constraint supports `:raw` output (one scalar per pair) or smooth KS
aggregation (`:ks`) with `sense` set to `:min` or `:max`, and optional baseline scaling
via `relative = true`.

## Volume and Surface Area Constraints

- **`GaussVolumeConstraint` (`gauss_volume`)**: requires a closed, watertight,
  consistently oriented 2-manifold validated by `check_watertight_manifold`. Computes the
  exact enclosed volume via the divergence theorem:
  $$V = \frac{\mathrm{orient}}{6} \sum_{f} p_{1,f} \cdot (p_{2,f} \times p_{3,f}),$$
  where $\mathrm{orient} \in \{+1, -1\}$ is selected so baseline volume is positive.
- **`HexaPartialVolumeConstraint` (`hexa_partial_volume`)**: handles open or partial
  regions (e.g., fuel tanks or blade sections) by embedding an `n_u × n_v` bilinear grid
  along `dir` into `(n_u - 1) × (n_v - 1)` hexahedral columns and integrating each cell
  with a conforming 6-tetrahedron decomposition [grandy1997](@cite). Because it uses no
  `abs` calls, it is $C^\infty$ smooth.
- **`SurfaceAreaConstraint` (`surface_area`)**: evaluates either total triangulated
  surface area ($\frac{1}{2}\sum_f \|(p_2 - p_1) \times (p_3 - p_1)\|$) or signed oriented
  projected area along a unit normal ($\frac{1}{2}\sum_f ((p_2 - p_1) \times (p_3 - p_1)) \cdot \hat{n}$).
  On closed surfaces, total signed projected area is identically zero, so `relative = true`
  is rejected for degenerate zero baselines.

## Squared Menger Curvature

`MengerCurvatureSqConstraint` (`menger_curvature_sq`) monitors local edge or profile
sharpness over vertex triplets $(q_1, q_2, q_3)$ (or sliding triplets along an ordered
polyline). Rather than computing $\kappa$ with square roots, `menger_curvature_sq` uses
the rational squared formula:

$$\kappa^2(q_1, q_2, q_3) = \frac{4\,\|(q_2 - q_1) \times (q_3 - q_1)\|^2}{\|q_1 - q_2\|^2\,\|q_2 - q_3\|^2\,\|q_3 - q_1\|^2}.$$

This expression contains zero square roots, vanishes smoothly with zero derivative at
collinear triplets, guards against degenerate zero-length edges, and supports `:raw` or
`:ks` (`ks_max`) aggregation.

## Smooth KS Aggregation and `normalize_ks`

To collapse large vectors of local thickness, curvature, or clearance constraints into a
single differentiable scalar, `MeshAmoeba.jl` provides shift-stabilized
Kreisselmeier–Steinhauser (KS) smooth extrema with aggregation sharpness $\rho > 0$:

$$\operatorname{ks\_max}(v, \rho) = m + \frac{1}{\rho}\log \sum_i \exp\!\left(\rho (v_i - m)\right), \qquad m = \max_i v_i,$$

$$\operatorname{ks\_min}(v, \rho) = m_{\min} - \frac{1}{\rho}\log \sum_i \exp\!\left(-\rho (v_i - m_{\min})\right), \qquad m_{\min} = \min_i v_i.$$

Both functions attach exact closed-form softmax `EnzymeRules` so forward and reverse
derivatives remain overflow-safe and exact even at tied extrema or large $\rho$.

Relative scaling for single constraints uses `scale_constraint_value(val, ref, relative)`.
For `ObstacleContainmentConstraint` on dense meshes (`m` CFD triangles and `n` obstacle
triangles), setting `normalize_ks = true` computes
$KS_{\mathrm{clear}}^{\mathrm{norm}} = KS_{\mathrm{clear}} - \frac{1}{\rho}\log(15\,m\,n) \le d_{\mathrm{clear}} - d_{\min}$,
approaching the **clearance violation** $d_{\mathrm{clear}} - d_{\min}$ monotonically
from below. Because it is a non-conservative lower bound on violation (it can report
$KS_{\mathrm{clear}}^{\mathrm{norm}} < 0$ when $d_{\min} < d_{\mathrm{clear}}$ by up to
$\frac{1}{\rho}\log(15\,m\,n)$), pair it with $L_{\mathrm{intersect}} = 0$ or a
sufficiently large $\rho$ when verifying feasibility.

## Pure-Julia STL Reading, Welding, and Scaling

Obstacle surfaces are loaded without external dependencies via `read_stl`:

```julia
obs = read_stl("obstacles/spar.stl"; weld_tol = 1.0e-12, leaf_size = 8, scale = 1.0)
write_stl("output/debug_obs.stl", obs.coords0, obs.tris; binary = true)
```

- Binary format is detected first by exact file length `84 + 50 * n_tris`, preventing binary
  headers starting with `"solid "` from being misparsed as ASCII.
- When `weld_tol > 0`, vertex welding scans all $3 \times 3 \times 3$ neighboring
  spatial-hash cells to avoid boundary straddling and rejects facets that degenerate after
  welding.
- The `scale` keyword applies uniform geometric scaling (for example, `scale = 0.001`
  when importing millimeter CAD exports into a meter CFD domain).

## Dual-BVH Obstacle Containment

`ObstacleContainmentConstraint` (`obstacle_containment`) enforces geometric separation
between a deformable CFD surface `(X_surf, tris_cfd)` and a watertight triangulated
obstacle `obs_trimesh` [brelje2020](@cite). Every evaluation emits two scalar outputs:

1. **`KS_clear`**: smooth clearance violation computed by `eval_clearance_ks`:
   $$KS_{\mathrm{clear}} = d_{\mathrm{clear}} - d_{\min} + \frac{1}{\rho}\log \sum_k \exp\!\left(\rho (d_{\min} - d_k)\right),$$
   where $KS_{\mathrm{clear}} \le 0$ indicates clearance satisfies `min_clearance`.
   When `normalize_ks = true`, the normalized violation is
   $$KS_{\mathrm{clear}}^{\mathrm{norm}} = KS_{\mathrm{clear}} - \frac{1}{\rho}\log(15\,m\,n) \le d_{\mathrm{clear}} - d_{\min},$$
   which approaches the clearance violation monotonically from below and should be paired
   with $L_{\mathrm{intersect}} = 0$ or sufficiently large $\rho$.
   Pairwise distances $d_k^2$ are exact 15-term triangle-triangle closest distances
   (`tri_tri_15_dists_sq`: 6 vertex-triangle and 9 edge-edge checks [ericson2004](@cite)).
   A two-pass dual-BVH traversal first finds $d_{\min}^2$, then collects only pairs within
   `cutoff = d_min + 40 / rho`. Custom forward and reverse `EnzymeRules` apply the
   Envelope Theorem directly over the active pruned pair set.
2. **`L_intersect`**: exact total length of non-coplanar triangle-triangle intersection
   segments (`total_intersection_length`, `tri_tri_intersection_length` [moller1997](@cite))
   over overlapping leaf pairs from `collect_overlapping_tri_pairs`. Non-penetrating
   configurations yield $L_{\mathrm{intersect}} = 0$.

### Modes and 3-Ray Topological Parity

Two containment modes are supported:

- `:keep_out`: the CFD surface (which may be open) must stay strictly outside the closed
  watertight `obs_trimesh`.
- `:contain_inside`: a closed watertight CFD surface must strictly enclose `obs_trimesh`.

Because distance and intersection checks alone cannot distinguish a fully nested object
from a fully separated one, `is_topologically_valid(c, X_surf; tol = 1e-10)` checks both
$L_{\mathrm{intersect}} \le \mathrm{tol}$ and 3-ray majority parity [brelje2020](@cite)
along three fixed non-coplanar irrational-ratio directions for every connected-component
representative vertex:

- `:keep_out` requires at least 2 of 3 rays cast against `obs_trimesh` to register an
  **even** forward crossing count.
- `:contain_inside` requires at least 2 of 3 rays cast against the CFD surface to
  register an **odd** forward crossing count.

See the [Geometric Constraints API](../api/constraints.md) for complete signatures.
