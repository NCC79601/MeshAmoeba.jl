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
  keywords: string[];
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
    keywords: ["cgns", "load", "file", "zone", "measure", "geometry"],
    inputs: [],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "patch_rename",
    title: "Patch Manager",
    category: "Mesh Setup",
    phase: "3A",
    description: "Rename, merge, split, and inspect boundary patches and raw CGNS sections.",
    keywords: ["patch", "patch manager", "group", "merge", "split", "alias", "rename", "boundary", "cgns"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "mesh_assembly",
    title: "Mesh Assembly",
    category: "Mesh Setup",
    phase: "3A",
    description: "Combine multiple upstream mesh zones into one multi-zone domain and manage zone names.",
    keywords: ["multi-zone", "assembly", "append", "merge", "zones", "cgns"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "coordinate_system",
    title: "Coordinate System",
    category: "Mesh Setup",
    phase: "3A",
    description: "Configure Cartesian or Cylindrical (origin, rotation axis) reference frame.",
    keywords: ["coordinate", "system", "cylindrical", "cartesian", "axis", "origin", "frame"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "mesh_transform",
    title: "Mesh Transform",
    category: "Mesh Setup",
    phase: "3A",
    description: "Translate, rotate, or scale baseline mesh zones prior to parameterization.",
    keywords: ["transform", "translate", "rotate", "scale", "move", "baseline"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "periodic_interfaces",
    title: "Periodic Interfaces",
    category: "Mesh Setup",
    phase: "3B",
    description: "Configure rotational or translational periodicity, auto-detect pitch, and preview ghost copies.",
    keywords: ["periodic", "periodic interface", "rotational", "translational", "pitch", "blades", "symmetry", "ghost"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "mesh-out", label: "Mesh", kind: "mesh" }]
  },
  {
    kind: "define_reference",
    title: "Define Reference",
    category: "Parameterization",
    phase: "3B",
    description: "Pick points, axes, planes, and curves on surfaces as reusable geometric references.",
    keywords: ["reference", "point", "axis", "plane", "curve", "pick", "ref_geom"],
    inputs: [{ id: "mesh-in", label: "Mesh", kind: "mesh" }],
    outputs: [{ id: "ref-out", label: "Reference Geometry", kind: "ref_geom" }]
  },
  {
    kind: "define_2d_ffd",
    title: "Define 2D Meridional FFD",
    category: "Parameterization",
    phase: "3B",
    description: "Author 2D (z, r) meridional B-spline control grids over projected flowpath geometry.",
    keywords: ["2d ffd", "meridional", "flowpath", "hub", "shroud", "bspline", "turbomachinery"],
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
    keywords: ["3d ffd", "box", "nested", "control points", "bspline", "volume", "lattice"],
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "Parent FFD", kind: "ffd" }
    ],
    outputs: [{ id: "ffd-out", label: "FFD", kind: "ffd" }]
  },
  {
    kind: "surface_projection",
    title: "Surface Projection",
    category: "Deformation & Constraints",
    phase: "3B",
    description: "Enforce endwall projection, hub/shroud tip clearance, axisymmetric inlet/outlet boundaries, and surface constraints.",
    keywords: ["projection", "surface projection", "endwall", "tip clearance", "axisymmetric", "inlet", "outlet", "mirror", "plane"],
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
    keywords: ["dv", "design variable", "twist", "shift", "scale", "rotation", "alpha", "operator"],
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
    keywords: ["constraint", "thickness", "volume", "area", "curvature", "obstacle", "stl", "clearance"],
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
    description: "Interactive FFD deformation preview, boundary roles, IDWarp volume solve, quality audit, slice heatmap, and export.",
    keywords: ["deform", "idwarp", "volume", "quality", "slice", "stress", "export", "boundary roles"],
    inputs: [
      { id: "mesh-in", label: "Mesh", kind: "mesh" },
      { id: "ffd-in", label: "FFD", kind: "ffd" },
      { id: "dv-in", label: "Design Variables", kind: "design_vars" },
      { id: "con-in", label: "Constraints", kind: "constraints" }
    ],
    outputs: []
  }
];

const MESH_TRANSFORM_ENTRY = NODE_CATALOG.find((e) => e.kind === "mesh_transform")!;

export const NODE_CATALOG_BY_KIND: Record<WorkflowNodeKind, NodeCatalogEntry> = {
  ...(Object.fromEntries(NODE_CATALOG.map((entry) => [entry.kind, entry])) as Record<
    WorkflowNodeKind,
    NodeCatalogEntry
  >),
  coordinate_transform: {
    ...MESH_TRANSFORM_ENTRY,
    kind: "coordinate_transform"
  }
};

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
