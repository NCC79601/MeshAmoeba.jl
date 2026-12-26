# IDWarp & Reverse AD

`MeshAmoeba.jl` deforms unstructured 3D volume meshes (and optionally 2D turbomachinery
endwall surfaces) using explicit inverse-distance weighted (IDW) interpolation of surface
displacements and local rigid rotations [luke2012, secco2021](@cite). The formulation is
matrix-free, scales to large meshes via a condensed spatial tree, and supports tapeless
reverse-mode differentiation with Enzyme.

## Explicit Inverse-Distance Formulation

Given baseline surface nodes $x_{s0}$ with area weights $A_{s0}$ and deformed local affine
transforms $x \mapsto M_s x + b_s$ (where $M_s \in SO(3)$ is a local rotation and
$b_s = x_s - M_s x_{s0}$), the displacement of an interior volume node $x_0$ is:

$$\Delta x(x_0) = \frac{\sum_s A_{s0}\, w(\|x_0 - x_{s0}\|)\,(M_s x_0 + b_s - x_0)}{\sum_s A_{s0}\, w(\|x_0 - x_{s0}\|)}.$$

The dual-exponent distance kernel (`idw_distance_weight`) blends a far-field decay
exponent $a$ with a steeper near-field exponent $b \ge a$ [luke2012, secco2021](@cite):

$$w(d) = \left(\frac{L_{\mathrm{def}}}{d}\right)^a + \left(\frac{\alpha\, L_{\mathrm{def}}}{d}\right)^b.$$

- `compute_l_def(x_surf0; factor)` sets $L_{\mathrm{def}}$ to `factor` times the maximum
  distance from the surface-node centroid to any surface node.
- Default exponents are $(a, b) = (3, 5)$ with a multiplication fast path (and binary
  exponentiation for positive integer exponents up to $64$).
- Smaller $\alpha \in (0, 1]$ restricts the steep near-wall term to the boundary layer,
  preserving near-wall orthogonality while smoothly blending far-field motion.
- When a volume node coincides with a surface node ($d = 0$), the kernel returns the exact
  surface displacement directly.

`IDWarpOptions` and `IDWarpTopology` separate immutable topology and metric data (held
`Const` by Enzyme) from mutable per-evaluation buffers stored in `IDWarpActiveState`.
Both `:tree` (default accelerated evaluation) and `:direct` (exact reference sum) modes
are available via `deform_volume_idwarp!`.

## Local Rotation Extraction: Procrustes vs Rodrigues

Two `AbstractRotationExtractor` implementations extract local surface rotations $M_s \in SO(3)$
from deformed surface coordinates:

### `ProcrustesRotationExtractor` (Default)

For each surface node, incident edge directions and partial-face normals are accumulated
into a $3 \times 3$ weighted cross-covariance matrix $H$ controlled by `edge_weight` and
`normal_weight` (incorporating any symmetry-plane reflection operators stored in
`RotationConnectivity`). `polar_so3(H)` finds the closest proper rotation minimizing the
weighted alignment error [schonemann1966](@cite):

$$M = \arg\max_{Q \in SO(3)} \operatorname{tr}(Q^\top H) = U \operatorname{diag}(1, 1, d_3) V^\top,$$

where $H = U \Sigma V^\top$ is the SVD and $d_3 = \operatorname{sign}(\det(U V^\top))$.

Differentiating raw SVD breaks down at repeated singular values (for example, $H = c I$
at zero deformation). Instead, `polar_so3` defines custom forward and reverse
`EnzymeRules` using the exact closed-form Polar Sylvester equation. Writing
$S = M^\top H$ (symmetric positive semidefinite) and $A = \operatorname{tr}(S)\,I - S$:

- **Forward mode**: with $K = M^\top \dot{H}$, solve $A \omega = \operatorname{vee}(K - K^\top)$
  and return $\dot{M} = M [\omega]_\times$.
- **Reverse mode**: with $G = M^\top \bar{M}$, solve $A w = \operatorname{vee}(G - G^\top)$
  and return $\bar{H} = M [w]_\times$.

Because $A$'s eigenvalues are $\sigma_i + \sigma_j$ (for $i \ne j$), the system remains
invertible and exact even at repeated singular values ($\sigma_1 = \sigma_2 = \sigma_3$).

### `RodriguesRotationExtractor`

Computes the shortest-arc geodesic rotation mapping the node's area-weighted reference
unit normal $n_0$ to its deformed unit normal $n_1$ via `rodrigues_between_normals`:

$$M = I + [c]_\times + \frac{[c]_\times^2}{1 + d}, \qquad c = n_0 \times n_1,\quad d = n_0 \cdot n_1,$$

with an anti-parallel fallback when $d \approx -1$. This option requires no SVD and is
lightweight when in-plane surface twist is small.

## Symmetry and Periodicity Groups

Surface contributions can be replicated across exact discrete symmetry groups without
duplicating mesh geometry:

- `NoSymmetry{Dim}`: identity group (single element).
- `RotationalPeriodicity`: cyclic group $C_n$ about `(origin, axis)` with `n_blades`
  passages; precomputes exact $R_g$ and $R_g^\top$ matrices so online evaluation executes
  zero trigonometric calls.
- `TranslationalPeriodicity`: windowed periodic lattice along `pitch` spanning
  `-(window_periods + domain_periods):(window_periods + domain_periods)` with a
  $C^2$-compact cutoff weight (`c2_compact_window`) ensuring uniform image coverage.
- `PlanarReflectionSymmetry`: reflection across one or more symmetry planes.
- `CompositeSymmetryGroup`: Cartesian product of two groups (e.g., reflection combined
  with periodicity).

Each group implements `n_group_elements`, `group_transform_query`,
`group_rotate_numerator`, `group_window_weight`, and the transpose hook
`group_rotate_numerator_adj` used in reverse mode.

## Condensed-Tree Tapeless Pushdown Reverse AD

Direct all-pairs IDW costs $O(N_{\mathrm{vol}} N_{\mathrm{surf}})$ per evaluation.
`IDWarpTopology` builds a flat preorder binary tree over surface nodes and aggregates
subtree statistics bottom-up via `pushup_condensed_tree!` in either `:area_weighted` or
count-weighted `:unweighted` mode [secco2021](@cite).

At build time, each internal node calibrates a cutoff radius `tree_rcut_sq` against
`error_tol` using spherical-mean directions (12 uniform circle directions in 2D; 20
regular dodecahedron vertices in 3D). Whenever a query point satisfies
$\|x_q - c_{\mathrm{node}}\|^2 \ge r_{\mathrm{cut}}^2$, the entire subtree is replaced by
its single condensed node evaluation $(M_{\mathrm{node}}, b_{\mathrm{node}})$.

The reverse-mode pass avoids storing per-node interaction index tapes:

1. For each volume node, the reverse kernel re-traverses the exact same static tree (since
   `x_surf0`, `tree_centroid`, and `tree_rcut_sq` are immutable), accumulating cotangents
   into surface arrays $(\bar{M}_{\mathrm{surf}}, \bar{b}_{\mathrm{surf}})$ and tree
   arrays $(\bar{M}_{\mathrm{tree}}, \bar{b}_{\mathrm{tree}})$ while applying
   `group_rotate_numerator_adj`.
2. `pushdown_condensed_tree!` sweeps the tree in a recursion-free preorder loop
   (`nid = 1:n_nodes`), pushing $(\bar{M}_{\mathrm{tree}}, \bar{b}_{\mathrm{tree}})$ down
   to leaf surface nodes weighted by the exact forward pushup coefficients.
3. Enzyme reverse mode then backpropagates $(\bar{M}_{\mathrm{surf}}, \bar{b}_{\mathrm{surf}})$
   through `extract_surface_transforms!` (using the Polar Sylvester rule when using
   Procrustes) to produce $\bar{X}_{\mathrm{surf}}$.

Volume evaluation and reverse pushdown can be chunked across threads using `threaded` and
`n_chunks` (`auto` or an explicit positive integer). On `DeformationPipeline`, the
reverse pass can be invoked monolithically via `deform_vjp!` or split into
`volume_vjp!` and `surface_vjp!` to inject external surface adjoints such as wall-distance
sensitivities.

## Unified Flowpath Chart & `evaluate_mesh!`

For cylindrical and turbomachinery domains, `FlowpathPlan` and `FlowpathState` unify
meridional 2D FFD, pure-3D blade deformation, GUI preview, volume evaluation, and Enzyme
forward/reverse differentiation inside a single feed-forward kernel (`evaluate_mesh!`):

- **Stage A (Ambient Flowpath Chart $G_\alpha$)**: maps reference coordinates
  $(u_0, h_0, \theta_0)$ through the deformed 2D meridional B-spline, a local shroud-normal
  $C^1$ strictly monotone Hermite remap $h_{\mathrm{eff}}(h_0)$ (preserving exact tip gap
  and hub $y^+$ spacing), and a pre-factored $(8 \times 4)$ $H^1$-regularized bicubic
  B-spline angular field $\psi(\hat{u}_0, h_0)$ fitted to blade azimuthal residuals.
- **Stage B (Blade-Only Condensed-Tree IDWarp)**: evaluates a `Blade`-only condensed k-d
  tree in metric flowpath coordinates with `TranslationalPeriodicity` and precomputed
  `Const` dual-wall damping scales $(s_u, s_h)$ that vanish on endwalls and inlet/outlet
  boundaries for exact watertight locking.
- **Stream-Surface Separation**: On flowpath and tip/hub-clearance blade rows
  (`has_2d_ffd`, `has_tip_gap`, or `has_hub_gap`), the 2D meridional FFD and `h_eff`
  govern spanwise `(z, r)` deformation while the 3D FFD drives constant-span
  stream-surface `(u, θ)` motion (`dh_b = 0`), preventing Cartesian tangential blade
  drags from injecting parasitic radial shear into thin tip gaps or endwall boundary layers.
- **Exact Parity**: GUI surface preview, full volume deformation, constraint evaluation,
  and Enzyme AD invoke the exact same `evaluate_mesh!` kernel.

## Stage 2: Variational Mesh-Optimization Post-Smoothing

When `idwarp.post_smoothing.enabled` is `true`, `evaluate_mesh!` runs an optional
second stage (`post_smooth_mesh!`) on top of the Stage 1 deformed volume mesh $X^A$.
Inlet, outlet, and fixed wall patches remain strictly fixed at Stage 1, while configured
sliding endwall patches slide tangentially on a parametric `MeridionalSlideSurface` in
absolute `(u, θ)` coordinates (zero normal error and exact baseline initialization).
Interior and sliding periodic slave vertices are aliased to their masters by exact rigid
rotation $X_s = X_s^A + R_{\Delta\theta}(X_m - X_m^A)$ (or $\theta_s = \theta_m + \Delta\theta$
on sliding manifolds).

The physical-space objective combines three terms:

$$E(X) = E_{\mathrm{core}}(X) + E_{\mathrm{BL}}(X) + \frac{w_{\mathrm{det}}}{3} \sum_c \max\!\left(0,\, 1 - \frac{\tau_c(X)}{\tau_{0,c}}\right)^3,$$

where $E_{\mathrm{core}}$ is an inverse-squared-length harmonic energy on interior edges
excluding marched boundary-layer columns, $E_{\mathrm{BL}}$ enforces closed-form
diagonal-triad edge-frame alignment across deterministic multi-layer fixed-wall columns
(including direct topological extruded-stack gap-curtain continuation across narrow
clearances with zero-parameter two-sided harmonic blending
$\lambda(x, z) = \tfrac{1}{2} + \tfrac{1}{\pi}\operatorname{atan2}(x, z)$,
$s_{\mathrm{eff}} = 1 - \lambda(x, z)\bigl(1 - s(m)\bigr)$) and first-layer sliding-wall
faces with edge-degree averaging ($1/\deg(u, v)$), a cubic smoothstep transition from pure
boundary-layer target to core edge target beyond inner layers ($m_{\mathrm{inner}} = 3$ up to
$K_{\mathrm{eff}} = \min(18, \operatorname{median}(M_{\mathrm{topo}}))$), and a $C^2$
rational half-space normal-height lift preserving positive boundary-layer spacing. All core
and boundary-layer edge stencils are aggregated once per stage onto unique undirected edges
($W_e = \sum_k w_{ek}$, $F_e = \sum_k w_{ek} t_{ek}$), while the $C^2$ cubic hinge uses the
fixed-scale normalized corner determinant
$\tau_c(X) = s_c \det(e_1, e_2, e_3) / (\|e_1^A\|\,\|e_2^A\|\,\|e_3^A\|)$.
The linear subproblems are solved using `Krylov.jl` (`cg!` with negative-curvature
detection and `linesearch = true` on exact Hessian polish steps, falling back to SPD
Gauss-Newton on indefinite curvature, and `minres!` with an independent Euclidean residual
check for exact implicit-function-theorem adjoints) preconditioned by a 1-level threaded
0-overlap `3×3` Block-Jacobi `IC(0)` preconditioner (general 3D Cartesian and `3×3` PCA
weighted recursive coordinate bisection keeping boundary-layer chains atomic and
preserving global Reverse-Cuthill-McKee elimination order inside each subdomain). Large
threaded solves automatically dispatch over a stateless public `Base`/`LinearAlgebra`-only
threaded vector wrapper with overflow/underflow-safe norm scaling. Custom forward and reverse
`EnzymeRules` differentiate the converged equilibrium `(X*, u*, θ*)` tapelessly via the
implicit function theorem, propagating exact direct and implicit sensitivities with respect
to both `XA` and `cp_def_2d` through $E_{\mathrm{core}}$, blended $E_{\mathrm{BL}}$
(including the $C^2$ half-space lift), active $E_{\mathrm{det}}$ corners, fixed boundary
vertices, sliding manifolds, and periodic slave maps.

See the [IDWarp & Pipeline API](../api/idwarp_pipeline.md) for complete signatures.
