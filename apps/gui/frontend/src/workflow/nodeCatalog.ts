import type { WorkflowNodeKind, WorkflowPortKind } from "../api/types";

export interface NodePortSpec {
  id: string;
  label: string;
  kind: WorkflowPortKind;
}

export interface NodeCatalogEntry {
  kind: WorkflowNodeKind;
  title: string;
  category: "Mesh Setup" | "Parameterization" | "Deformation & Constraints";
  phase: "3A" | "3B" | "3C";
  description: string;
  opensDialog?: boolean;
  inputs: NodePortSpec[];
  outputs: NodePortSpec[];
}

export const NODE_CATALOG: NodeCatalogEntry[] = [
  {
    kind: "import_mesh",
    title: "Import Mesh",
    category: "Mesh Setup",
    phase: "3A",
    description: "Load CGNS mesh files, inspect zones and patches, and measure baseline geometry.",
    inputs: [],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "patch_rename",
    title: "Patch Rename & Roles",
    category: "Mesh Setup",
    phase: "3A",
    description: "Pick faces directly in 3D to assign readable aliases and semantic deformation roles.",
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "mesh_assembly",
    title: "Mesh Assembly",
    category: "Mesh Setup",
    phase: "3A",
    description: "Combine and inspect multiple CGNS zones inside one multi-zone case.",
    opensDialog: true,
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "coordinate_transform",
    title: "Coordinate Transform",
    category: "Mesh Setup",
    phase: "3A",
    description: "Translate, rotate, or scale baseline zones and configure Cartesian or Cylindrical axes.",
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "periodic_interfaces",
    title: "Periodic & Symmetry",
    category: "Mesh Setup",
    phase: "3B",
    description: "Configure rotational or translational periodicity and planar symmetry boundaries.",
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "define_reference",
    title: "Define Reference",
    category: "Parameterization",
    phase: "3B",
    description: "Pick points, axes, planes, and curves on surfaces as reusable geometric references.",
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "ref-out", label: "Reference Geometry", kind: "ref_geom" }]
  },
  {
    kind: "define_2d_ffd",
    title: "Define 2D Meridional FFD",
    category: "Parameterization",
    phase: "3B",
    description: "Author 2D (z, r) meridional B-spline control grids and turbomachinery couplings.",
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "Parent FFD", kind: "ffd" }
    ],
    outputs: [{ id: "ffd-out", label: "FFD", kind: "ffd" }]
  },
  {
    kind: "define_3d_ffd",
    title: "Define 3D FFD",
    category: "Parameterization",
    phase: "3B",
    description: "Build single-block or nested 3D B-spline FFD volumes and reshape baseline control points.",
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "Parent FFD", kind: "ffd" }
    ],
    outputs: [{ id: "ffd-out", label: "FFD", kind: "ffd" }]
  },
  {
    kind: "surface_projection",
    title: "Surface Constraints",
    category: "Deformation & Constraints",
    phase: "3B",
    description: "Enforce mirrored control points, plane projection, endwall projection, or mixing planes.",
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "FFD", kind: "ffd" },
      { id: "ref-in", label: "Reference", kind: "ref_geom" }
    ],
    outputs: [{ id: "ffd-out", label: "Constrained FFD", kind: "ffd" }]
  },
  {
    kind: "define_design_variables",
    title: "Design Variables",
    category: "Parameterization",
    phase: "3C",
    description: "Create ordered bare CP, local shift, twist, scale, and rigid axis rotation operators.",
    inputs: [
      { id: "ffd-in", label: "FFD", kind: "ffd" },
      { id: "ref-in", label: "Reference", kind: "ref_geom" }
    ],
    outputs: [{ id: "dv-out", label: "Design Variables", kind: "design_vars" }]
  },
  {
    kind: "define_constraints",
    title: "Geometric Constraints",
    category: "Deformation & Constraints",
    phase: "3C",
    description: "Configure thickness, volume, area, curvature, and STL obstacle containment constraints.",
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ref-in", label: "Reference", kind: "ref_geom" }
    ],
    outputs: [{ id: "con-out", label: "Constraints", kind: "constraints" }]
  },
  {
    kind: "deform_mesh",
    title: "Deform Mesh",
    category: "Deformation & Constraints",
    phase: "3A",
    description: "Interactive FFD deformation preview, IDWarp volume solve, quality audit, slice heatmap, and export.",
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "FFD", kind: "ffd" },
      { id: "dv-in", label: "Design Variables", kind: "design_vars" },
      { id: "con-in", label: "Constraints", kind: "constraints" }
    ],
    outputs: []
  }
];

export const NODE_CATALOG_BY_KIND: Record<WorkflowNodeKind, NodeCatalogEntry> = Object.fromEntries(
  NODE_CATALOG.map((entry) => [entry.kind, entry])
) as Record<WorkflowNodeKind, NodeCatalogEntry>;

export function getPortSpec(
  nodeKind: WorkflowNodeKind,
  handleId: string | null | undefined,
  direction: "input" | "output"
): NodePortSpec | undefined {
  const entry = NODE_CATALOG_BY_KIND[nodeKind];
  if (!entry) return undefined;
  const list = direction === "input" ? entry.inputs : entry.outputs;
  if (!handleId) return list[0];
  return list.find((p) => p.id === handleId);
}
