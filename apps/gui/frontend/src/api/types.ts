export type Vec3 = [number, number, number];
export type VisibilityMode = "solid" | "ghost" | "hidden";
export type ThemeMode = "light" | "dark";
export type SurfaceRenderMode = "surface" | "surface_edges" | "wireframe";
export type FfdEditMode = "deform" | "baseline";

export interface CoordinateSystemConfig {
  type: "cartesian" | "cylindrical";
  origin: Vec3;
  axis: Vec3;
}

export interface PeriodicityInfo {
  type: "none" | "rotational" | "translational";
  n_blades?: number;
  pitch_vector?: Vec3;
  window_periods?: number;
}

export interface SymmetryPlaneInfo {
  name: string;
  origin: Vec3;
  normal: Vec3;
  patches: string[];
}

export interface EndwallFollowInfo {
  mode: "idw_2d" | "none";
  metric: "auto" | "conformal" | "arc_length";
  local_rotation_2d: boolean;
  alpha_2d: number;
  freeze_u_on_patches: string[];
  freeze_theta_on_patches: string[];
}

export interface IDWarpInfo {
  rotation_extractor: "procrustes" | "rodrigues";
  a_exp: number;
  b_exp: number;
  alpha: number;
  l_def_factor: number;
  leaf_size: number;
  error_tol: number;
  pushup_mode: "area_weighted" | "unweighted";
  n_chunks: number;
  endwall_follow: EndwallFollowInfo | null;
}

export interface OutputInfo {
  directory: string;
  cgns_export: boolean;
  cgns_filename: string;
  vtk_export: boolean;
  vtk_surface: boolean;
  vtk_volume: boolean;
}

export interface PatchInfo {
  name: string;
  role: string;
  cgns_patch?: string;
  partner?: string;
}

export interface ZoneInfo {
  zone_index: number;
  name: string;
  n_nodes: number;
  n_cells: number;
  patches: PatchInfo[];
  source_path?: string;
  transformed?: boolean;
  periodicity?: PeriodicityInfo;
  symmetry_planes?: SymmetryPlaneInfo[];
}

export interface RefGeomItem {
  name: string;
  kind: string;
  origin: Vec3;
  vector: Vec3;
  points: Vec3[];
  dependencies: string[];
}

export interface FFDInfo {
  name: string;
  kind?: "box" | "control_points";
  n_cp: [number, number, number];
  degrees: [number, number, number];
  bmin: Vec3;
  bmax: Vec3;
  cp_coords0: Vec3[];
  cp_coords: Vec3[];
  edges: [number, number][];
}

export interface FFDBlockInfo {
  index: number;
  name: string;
  kind: "box" | "control_points" | "meridional_2d";
  dim: 2 | 3;
  bmin: number[];
  bmax: number[];
  n_cp: number[];
  degrees: number[];
  clamped_faces: [number, number][];
  parent: string;
  nesting_mode: "root" | "param_space" | "physical_additive";
  cp_coords0: number[][];
  cp_coords: number[][];
  edges: [number, number][];
  cp_offset: number;
}

export interface TurbomachineryInfo {
  tip_clearance: number | null;
  tip_clearance_profile: number[];
  endwall_patches: string[];
  mixing_plane_patches: string[];
  mixing_plane_uv: [number, number][];
}

export interface DesignVarItem {
  name: string;
  kind: string;
  bounds: [number, number] | null;
  scale: number;
  n_params: number;
  values: number[];
  target_indices?: number[];
  components?: number[];
  origin?: Vec3;
  axis?: Vec3;
  ref_axis?: string;
  scale_mask?: Vec3;
}

export interface SurfaceConstraintItem {
  name: string;
  kind: string;
  origin: Vec3;
  normal: Vec3;
  patches?: string[];
  src_indices?: number[];
  mirror_indices?: number[];
  clamped_indices?: number[];
  node_indices?: number[];
  ref_plane?: string;
}

export interface ConstraintTelemetry {
  name: string;
  type: string;
  values: number[];
  violated: boolean;
  topologically_valid: boolean | null;
  message: string;
}

export interface ConstraintItem extends ConstraintTelemetry {
  surface_patches: string[];
  has_min: boolean;
  min_value: number;
  has_max: boolean;
  max_value: number;
  min_clearance: number;
  mode: string;
  aggregation?: string;
  ks_rho?: number;
  relative?: boolean;
  sense?: string;
  projection_dir?: number[];
  grid_samples?: number[];
  points?: Vec3[];
  curve_ref?: string;
  plane_ref?: string;
  obstacle_file?: string;
  obstacle_scale?: number;
  obstacle_unit?: string;
  normalize_ks?: boolean;
}

export interface ObstacleInfo {
  index: number;
  name: string;
  mode: string;
  n_verts: number;
  n_tris: number;
}

export interface ZoneQualityItem {
  zone_index: number;
  name: string;
  min_scaled_jacobian: number;
  min_volume: number;
  min_angle_deg: number;
  n_inverted: number;
  eval_ms: number;
}

export interface AppStatePayload {
  ok: true;
  config_path: string;
  metadata: {
    name: string;
    description: string;
  };
  coordinate_system?: CoordinateSystemConfig;
  zones: ZoneInfo[];
  ref_geom: RefGeomItem[];
  ffd: FFDInfo | null;
  ffd_blocks?: FFDBlockInfo[];
  turbomachinery?: TurbomachineryInfo | null;
  design_variables: DesignVarItem[];
  surface_constraints: SurfaceConstraintItem[];
  constraints: ConstraintItem[];
  obstacles: ObstacleInfo[];
  idwarp?: IDWarpInfo | null;
  output?: OutputInfo;
  last_quality: ZoneQualityItem[] | null;
  any_violated: boolean;
  constraints_stale?: boolean;
  has_moving_patches?: boolean;
  workflow?: WorkflowGraph | null;
  alpha: number[];
}

export interface ApiErrorPayload {
  ok: false;
  error: string;
}

export type ApiResponse<T> = (T & { ok: true }) | ApiErrorPayload;

export interface SliceResponse {
  n_tris: number;
  positions: number[];
  sj_values: number[];
  min_sj: number;
  max_sj: number;
  n_inverted: number;
}

export interface StressSample {
  id: number;
  alpha: number[];
  min_sj: number;
  n_inverted: number;
  max_constraint_val: number;
  any_violated: boolean;
  feasible: boolean;
}

export interface Mag1ZoneRef {
  zone_index: number;
  n_verts: number;
  byte_offset: number;
}

export interface Mag1Header {
  seq: number;
  eval_ms: number;
  alpha: number[];
  cp_coords: Vec3[];
  cp_block_coords?: number[][][];
  constraints: ConstraintTelemetry[];
  any_violated: boolean;
  constraints_stale?: boolean;
  zones: Mag1ZoneRef[];
}

export interface Mag1Frame {
  header: Mag1Header;
  zoneCoords: Map<number, Float32Array>;
}

export type WorkflowNodeKind =
  | "import_mesh"
  | "patch_rename"
  | "mesh_assembly"
  | "coordinate_transform"
  | "periodic_interfaces"
  | "define_2d_ffd"
  | "define_3d_ffd"
  | "surface_projection"
  | "define_reference"
  | "define_design_variables"
  | "define_constraints"
  | "deform_mesh";

export type WorkflowPortKind = "mesh" | "ffd" | "ref_geom" | "design_vars" | "constraints";
export type WorkflowEdgeStyle = "bezier" | "smoothstep";

export interface WorkflowNodeData {
  label: string;
  nodeType: WorkflowNodeKind;
  phase: "3A" | "3B" | "3C";
  status?: "ready" | "warning" | "error";
  statusMessage?: string;
  configRef?: string;
}

export interface WorkflowNode {
  id: string;
  type: WorkflowNodeKind;
  position: { x: number; y: number };
  data: WorkflowNodeData;
}

export interface WorkflowEdge {
  id: string;
  source: string;
  sourceHandle: string;
  target: string;
  targetHandle: string;
  data?: { portKind: WorkflowPortKind };
}

export interface WorkflowGraph {
  version: number;
  edge_style: WorkflowEdgeStyle;
  nodes: WorkflowNode[];
  edges: WorkflowEdge[];
}

export interface WorkflowCompileResult {
  ok: true;
  valid: boolean;
  errors: string[];
  node_status: Record<string, { status: "ready" | "warning" | "error"; message: string }>;
}

export interface TabCameraState {
  position: Vec3;
  target: Vec3;
}

export interface EditorTab {
  id: string;
  kind: "workflow" | WorkflowNodeKind;
  title: string;
  pinned?: boolean;
  nodeId?: string;
}

export interface Mag2PatchRange {
  name: string;
  role: string;
  tri_start: number;
  tri_count: number;
  edge_start?: number;
  edge_count?: number;
}

export interface Mag2ZoneMeta {
  zone_index: number;
  name: string;
  n_verts: number;
  n_tris: number;
  n_edges?: number;
  verts_byte_offset: number;
  tris_byte_offset: number;
  edges_byte_offset?: number;
  patches: Mag2PatchRange[];
}

export interface Mag2ZoneMesh {
  meta: Mag2ZoneMeta;
  positions: Float32Array;
  indices: Uint32Array;
  edgeIndices: Uint32Array;
}

export interface Mag2SurfaceBundle {
  zones: Mag2ZoneMesh[];
}

export interface Mag3ObstacleMeta {
  name: string;
  mode: string;
  n_verts: number;
  n_tris: number;
  verts_byte_offset: number;
  tris_byte_offset: number;
}

export interface Mag3ObstacleMesh {
  meta: Mag3ObstacleMeta;
  positions: Float32Array;
  indices: Uint32Array;
}

export type ToolMode = "orbit" | "select" | "pick_point" | "pick_face" | "measure" | "gizmo";

export interface SelectedPatchRef {
  zoneIndex: number;
  name: string;
}

export type SelectionItem =
  | { kind: "none" }
  | { kind: "metadata" }
  | { kind: "coord_system" }
  | { kind: "periodicity"; zoneIndex?: number }
  | { kind: "symmetry_planes"; zoneIndex?: number }
  | { kind: "idwarp" }
  | { kind: "output" }
  | { kind: "surface_constraint"; name: string }
  | { kind: "zone"; zoneIndex: number }
  | { kind: "patch"; zoneIndex: number; name: string }
  | { kind: "ref_geom"; name: string }
  | { kind: "ffd" }
  | { kind: "ffd_block"; index: number }
  | { kind: "turbomachinery" }
  | { kind: "cp"; index: number }
  | { kind: "dv"; name: string }
  | { kind: "constraint"; name: string }
  | { kind: "obstacle"; index: number };

export type ViewportContextTarget =
  | { kind: "patch"; zoneIndex: number; patchName: string; point: Vec3; normal: Vec3; faceIndex: number }
  | { kind: "cp"; index: number }
  | { kind: "ref_geom"; name: string }
  | { kind: "obstacle"; index: number }
  | { kind: "empty" };

export interface PickedSurfaceHit {
  mode: "point" | "face";
  zoneIndex: number;
  patchName: string;
  point: Vec3;
  normal: Vec3;
  faceIndex: number;
}

export interface SliceSettings {
  enabled: boolean;
  zoneIndex: number;
  axis: "x" | "y" | "z";
  position: number;
  maxCells: number;
  data: SliceResponse | null;
}

export type WsStatus = "connecting" | "connected" | "disconnected";
export type WsClientMessage =
  | { type: "set_alpha"; seq: number; alpha: number[]; eval_constraints?: boolean }
  | {
      type: "set_cp";
      seq: number;
      cp_index: number;
      delta: Vec3;
      block_index?: number;
      eval_constraints?: boolean;
    }
  | { type: "eval_constraints"; seq: number }
  | { type: "reset"; seq: number };

export interface SceneViewProps {
  theme: ThemeMode;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  obstacles: Record<number, Mag3ObstacleMesh>;
  refGeom: RefGeomItem[];
  ffd: FFDInfo | null;
  ffdBlocks?: FFDBlockInfo[];
  activeFfdBlockIndex?: number;
  cpCoords: Vec3[];
  liveBlockCpCoords?: number[][][];
  sliceData: SliceResponse | null;
  sliceEnabled: boolean;
  renderMode: SurfaceRenderMode;
  showFfd: boolean;
  showObstacles: boolean;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selectedPatches: SelectedPatchRef[];
  toolMode: ToolMode;
  selection: SelectionItem;
  constraints: ConstraintTelemetry[];
  anyViolated: boolean;
  constraintsStale?: boolean;
  cameraFitKey: number;
  ffdEditMode: FfdEditMode;
  onToolMode: (m: ToolMode) => void;
  onGlobalSurfaceMode?: (mode: VisibilityMode) => void;
  onCycleRenderMode?: () => void;
  onToggleSlice?: () => void;
  onPickHit?: (hit: PickedSurfaceHit) => void;
  onClearPick?: () => void;
  onSelectCp?: (idx1Based: number) => void;
  onCpDelta?: (idx1Based: number, delta: Vec3) => void;
  onCpDragEnd?: (idx1Based: number, delta: Vec3) => void;
  onBaselineCpChange?: (idx1Based: number, pos: Vec3) => void;
  onViewportContextMenu?: (target: ViewportContextTarget, clientX: number, clientY: number) => void;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
  tabKey?: string;
  initialCamera?: TabCameraState;
  onCameraChange?: (cam: TabCameraState) => void;
  activePatchSelection?: { zoneIndex: number; patchName: string } | null;
  onSelectPatch?: (sel: { zoneIndex: number; patchName: string } | null) => void;
  measurePoints?: Vec3[];
  onAddMeasurePoint?: (pt: Vec3) => void;
  soloActiveFfd?: boolean;
  readOnly?: boolean;
  showFfdControls?: boolean;
  onFitCamera?: () => void;
}
