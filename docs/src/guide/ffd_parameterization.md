# FFD Parameterization

`MeshAmoeba.jl` implements 2D and 3D tensor-product B-spline Free-Form Deformation (FFD)
with nested control-volume trees, ordered geometric design variables, planar symmetry
constraints, and turbomachinery meridional-blade coupling. Every online evaluation path is
zero-allocation and compatible with Enzyme forward- and reverse-mode differentiation.

## Tensor-Product B-Spline Basis

A `BSplineFFD{Dim, T}` (`Dim in {2, 3}`) maps local parametric coordinates
$\mathbf{u} = (u_1, \dots, u_{\mathrm{Dim}}) \in [0, 1]^{\mathrm{Dim}}$ to physical
space via a clamped uniform tensor-product B-spline [piegl1997](@cite):

$$S(\mathbf{u}; P) = \sum_{i_1=1}^{n_1} \cdots \sum_{i_{\mathrm{Dim}}=1}^{n_{\mathrm{Dim}}} N_{i_1, p_1}(u_1) \cdots N_{i_{\mathrm{Dim}}, p_{\mathrm{Dim}}}(u_{\mathrm{Dim}})\, P_{i_1, \dots, i_{\mathrm{Dim}}}.$$

Knot vectors are generated with `clamped_uniform_knots(n, p)` (length $n + p + 1$,
end-multiplicity $p + 1$) so the basis satisfies the partition of unity and interpolates
the corner control points. Span lookup (`find_span`), basis evaluation (`basis_funs!`),
and analytical derivative evaluation (`ders_basis_funs!`) run on stack-allocated buffers.

### Offline Embedding and Clamped Faces

During setup, surface points are inverted once against the baseline FFD volume with
`invert_ffd_point` (damped Newton iteration using `eval_bspline_volume_jacobian` or
`eval_bspline_surface_jacobian`). `embed_points` stores the resulting non-zero basis
weights in a sparse matrix `FFDBlockEmbedding{Dim, T}.weights` (`n_cp_total × n_pts`).

Online deformation computes displacements strictly by sparse weighted accumulation:

$$\Delta X_j = \sum_{k} W_{k,j}\, \Delta P_k,$$

via `eval_ffd_displacement!` (or absolute coordinates via `eval_ffd_points!`).

To enforce $C^k$ continuity across fixed outer faces, `clamped_faces[d] = (cmin, cmax)`
zeroes `cmin` lower and `cmax` upper control-point displacement layers along axis `d`
through `apply_face_clamping_flat!` / `apply_face_clamping!`. The constructor requires
degree $p_d \ge \max(c_{\min}, c_{\max})$ to guarantee the requested boundary continuity.

```julia
ffd = create_box_ffd(
    "wing_box",
    SVector(-0.1, -0.1, -0.1),
    SVector(1.1, 1.1, 0.2),
    (4, 3, 2);
    clamped_faces = ((1, 0), (0, 0), (0, 0))
)
```

## Nested FFD Continuity: `param_space`, `physical_additive`, and `rigid_translate`

Multi-scale geometries (for example, a wing mounted on a fuselage or a blade inside a
meridional passage) are organized in a `NestedFFDTree{Dim, T}` evaluated in topological
order (`eval_order`) using preallocated `FFDWorkspace{T}` buffers [hajdik2023](@cite).
Each `NestedFFDNode` declares a `nesting_mode`:

| Mode | Formula for Surface Point $j$ | Continuity & Trade-offs |
| :--- | :--- | :--- |
| `:root` | $\Delta X_j = \sum_k W_{k,j}\, \Delta P^{\mathrm{cl}}_k$ | Top-level block; no parent coupling. |
| `:param_space` | $X_{\mathrm{out},j} = X_{0,j} + \Delta X_{c,j} + \Delta F_p(F_{p,0}^{-1}(F_{p,0}(\mathbf{u}_0) + \Delta X_{c,j});\, \Delta P^{\mathrm{tot}}_p)$ | Exact physical-space diffeomorphism composition (limited to 2 levels); preserves exact identity at $\Delta P_p = 0$ (including non-Greville/curved parents) and $C^0/C^1$ continuity across clamped child-parent boundaries. |
| `:physical_additive` | $\Delta X_j = \sum_k W^{\mathrm{child}}_{k,j}\, \Delta P^{\mathrm{cl}}_k + \sum_m W^{\mathrm{parent}}_{m,j}\, \Delta P^{\mathrm{tot}}_{p,m}$ | Superposition in physical space; cheaper online, exact when the parent acts as an affine or mild deformation. |
| `:rigid_translate` | $X_{\mathrm{out},j} = X_{0,j} + \Delta F_p(\mathbf{u}_c;\, \Delta P^{\mathrm{tot}}_p) + \sum_k W^{\mathrm{child}}_{k,j}\, \Delta P^{\mathrm{cl}}_k$ | Uniform rigid translation evaluated at the child's parametric center $c_0 = F_{c,0}(0.5, \dots)$ (2-level `:root` parent, same-dimension 3D-to-3D, zero `clamped_faces`); avoids shearing rigid sub-assemblies such as engine nacelles. |

In `:param_space` mode, the child displacement
$\Delta X_{c,j} = \sum_k W^{\mathrm{child}}_{k,j}\, \Delta P^{\mathrm{cl}}_k$ is composed in
physical length units via implicit baseline parent inversion (`_invert_parent_baseline`) with
exact implicit-function-theorem rules for forward and reverse AD, and `deform_nested_ffd!`
requires `parent_embeddings[nid]`. In `:rigid_translate` mode, only the single anchor $c_0$
is embedded into the parent block (`child_in_parent`), so child surface vertices may extend
outside the parent domain. For partial-coverage 3D blocks, `bind.free_exterior` marks a
subset of `bind.patches` whose uncovered vertices remain free to follow volume deformation.
All modes preserve bit-exact zero-deformation identity when $\Delta P = 0$.

## Ordered Design Variables (Non-Commuting 3D Transforms)

Control-point displacements are generated from a scalar parameter vector $\alpha$ by a
strictly ordered chain of `AbstractDesignVariable` operators evaluated sequentially via
`apply_design_variables!`:

- `BareCPDV` (`bare_cp`): direct per-component shift `scale * α[k]`.
- `LocalShiftDV` (`local_shift`): rigid translation along a unit `direction`.
- `SectionTwistDV` (`section_twist`): exact Rodrigues rotation about `(origin, axis)`.
- `SectionScaleDV` (`section_scale`): local scaling about `origin` in orthonormal frame
  `axes`, masked by `scale_mask`, by factor `1 + scale * α[1]`.
- `RigidAxisRotationDV` (`rigid_axis_rotation`): rigid rotation of a control-point group
  about a fixed axis (typically a `RefAxis` from `RefGeometryRegistry`).

Because 3D rotations and local scalings do not commute, the YAML list order defines the
exact mathematical composition:

$$P^{(m)} = \mathcal{T}_m\!\left(P^{(m-1)}, \alpha_m\right), \qquad m = 1, \dots, M.$$

Rotations use the closed-form Rodrigues formula (`rodrigues_matrix`), which is $C^\infty$
at zero angle and avoids gimbal lock or trigonometric singularities:

$$R(\hat{a}, \theta) = I \cos\theta + (1 - \cos\theta)\,\hat{a}\hat{a}^\top + [\hat{a}]_\times \sin\theta.$$

Non-differentiated geometric references (`RefPoint`, `RefAxis`, `RefPlane`, `RefCurve`)
are stored in a `RefGeometryRegistry` and resolved in dependency order
(`resolve_ref_order`). Redundant or linearly dependent parameterizations can be diagnosed
at baseline with `check_dv_jacobian_rank`.

## Planar Symmetry Constraints

`MeshAmoeba.jl` provides two distinct mechanisms for symmetry planes and flat walls:

- **`MirroredCPConstraint` (`mirrored_cp`)**: operates on the control-point displacement
  matrix $\Delta P$ via `apply_cp_constraint!`. Paired indices reflect displacements
  across the unit plane normal $\hat{n}$:
  $$\Delta P_m = \Delta P_s - 2(\Delta P_s \cdot \hat{n})\,\hat{n},$$
  enforcing full $C^1$ symmetry across the plane. Indices in `clamped_indices` are
  projected onto the plane tangent ($\Delta P_i \leftarrow \Delta P_i - (\Delta P_i \cdot \hat{n})\,\hat{n}$),
  enforcing $C^0$ zero-normal-displacement while allowing tangential sliding.
- **`PlaneProjectionConstraint` (`plane_projection`)**: operates directly on surface
  node coordinates $X$ via `apply_surface_constraint!`, performing the exact linear
  orthogonal projection
  $$x' = x - ((x - x_0)\cdot \hat{n})\,\hat{n}$$
  to maintain exact $C^0$ flat-wall contact after nonlinear rotations or nesting.

## Turbomachinery Meridional-Blade Nesting

For axial and radial turbomachinery passages, a 2D `meridional_2d` `BSplineFFD{2, T}` in
$(z, r)$ coordinates acts as the parent of 3D blade FFD blocks, paired with cylindrical
coordinate unwrapping (`unwrap_cylindrical_coords`, `verify_periodic_theta_shift`):

1. **Constant Physical Tip Clearance**: `TipClearanceSpec` stores station-wise shroud
   curve samples `(u_samples, v_samples)` (defaulting to the outer boundary $v = 1$) and
   physical gap offsets $\delta_{\mathrm{tip}}(u) \ge 0$. For interior shroud curves
   $v(u)$, slopes $dv/du$ are precomputed via second-order finite differences.
   `eval_tip_clearance_curve!` evaluates the exact tangent
   $$\mathbf{t}(u) = \frac{\partial S}{\partial u} + \frac{dv}{du}\,\frac{\partial S}{\partial v},$$
   rotates it to the inward unit normal $\mathbf{n}_{\mathrm{in}}(u)$, and outputs
   $$c_{\mathrm{tip}}(u) = c_{\mathrm{shroud}}(u) + \delta_{\mathrm{tip}}(u)\,\mathbf{n}_{\mathrm{in}}(u).$$
   `couple_blade_shroud_layer!` projects the blade FFD's shroud-side control-point layer
   onto $c_{\mathrm{tip}}$ while preserving each control point's azimuth without branch
   cuts or axis singularities.
2. **Endwall & Mixing-Plane Tracking**: `EndwallProjectionConstraint` and
   `MixingPlaneConstraint` fit smooth cubic B-spline curves (`fit_cubic_bspline_curve`,
   `MeridionalCurve`) to deformed hub/shroud boundaries and parametric `mixing_plane_uv`
   stations inside $[0, 1]^2$, projecting boundary patches onto the updated meridional
   profile (`apply_endwall_projection!`, `apply_mixing_plane_projection!`).
3. **Variable Stagger**: `apply_variable_stagger!` rotates blade control points about a
   spanwise/radial axis using the exact Rodrigues operator while preserving tip coupling
   and endwall attachment.

See the [Geometry & FFD API](../api/geometry_ffd.md) for complete type and function
references.
