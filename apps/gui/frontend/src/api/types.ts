export type Vec3 = [number, number, number];
export type VisibilityMode = "solid" | "ghost" | "hidden";
export type ThemeMode = "light" | "dark";
export type SurfaceRenderMode = "surface" | "surface_edges" | "wireframe";
export type FfdEditMode = "deform" | "baseline";
export type ProjectionMode = "perspective" | "orthographic";
export type SurfaceColorMode = "role" | "patch";
export type GizmoTransformMode = "translate" | "scale" | "rotate";
export type CpDofStatus = "selected_dv" | "other_dv" | "clamped" | "fixed";

export interface Ffd2dPreviewData {
  blockName: string;
  nCp: [number, number];
  cpFlat: [number, number][];
  curves: [number, number][][];
  origin: Vec3;
  axis: Vec3;
  thetaMin: number;
  thetaMax: number;
}

export interface NegativeCellsPayload {
  total_negative: number;
  n_inverted?: number;
  shown_count: number;
  tri_positions: number[];
  edge_positions: number[];
  centroids: number[][];
  min_sj: number;
}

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

export type PatchKind =
  | "wall"
  | "boundary"
  | "symmetry"
  | "periodic"
  | "internal"
  | "hub"
  | "shroud"
  | "mixing_plane";

export type PatchMotion = "deform" | "fixed" | "slide" | "free";

export interface PatchKindMeta {
  value: PatchKind;
  label: string;
  description: string;
  cylindrical_only: boolean;
}

export interface PatchMotionMeta {
  value: PatchMotion;
  label: string;
  description: string;
}

export interface PatchBcSchema {
  coordinate_system: "cartesian" | "cylindrical";
  kinds: PatchKindMeta[];
  motions: PatchMotionMeta[];
  allowed_motions: Record<string, PatchMotion[]>;
  default_motion: Record<string, PatchMotion>;
}

export type FfdBlockBind = {
  kind: "zones" | "patches" | "container";
  targets: string[];
  free_exterior?: string[];
};

export interface ZoneClearanceInfo {
  endwall: "hub" | "shroud";
  endwall_patch?: string;
  patches: string[];
  mode: "preserve_baseline" | "prescribed";
  clearance?: number | null;
}

export interface ResolvedBoundariesInfo {
  deforming: string[];
  sliding: string[];
  fixed: string[];
  periodic: string[];
  symmetry: string[];
  mixing_plane: string[];
  internal: string[];
  walls: string[];
}

export interface PostSmoothingInfo {
  enabled: boolean;
  target_scaled_jacobian: number;
  bl_weight: number;
  untangle_weight: number;
  grad_tol: number;
  max_newton_iter: number;
}

export interface BaselineQualityInfo {
  zone_index: number;
  name: string;
  min_scaled_jacobian: number;
  min_volume: number;
  min_angle_deg: number;
  n_inverted: number;
  n_negative_jacobian: number;
  n_cells: number;
  has_invalid_cells: boolean;
}

export interface BaselineRepairReportInfo {
  n_bad_before: number;
  n_bad_after: number;
  n_moved: number;
  max_disp: number;
  min_sj_before: number;
  min_sj_after: number;
  all_repaired: boolean;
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
  post_smoothing?: PostSmoothingInfo;
}

export interface OutputInfo {
  directory: string;
  cgns_export: boolean;
  cgns_filename: string;
  vtk_export: boolean;
  vtk_surface: boolean;
  vtk_volume: boolean;
}

export interface RawPatchOverlap {
  patch: string;
  shared_faces: number;
}

export interface RawPatchInfo {
  name: string;
  n_faces: number;
  overlaps: RawPatchOverlap[];
  owned_by?: string;
}

export interface PatchInfo {
  name: string;
  kind: PatchKind;
  motion: PatchMotion;
  n_faces?: number;
  cgns_patch?: string;
  cgns_patches?: string[];
  cgns_atoms?: Array<{ include: string[]; exclude: string[] }>;
  partner?: string;
  locked?: boolean;
}

export interface ZoneInfo {
  zone_index: number;
  name: string;
  n_nodes: number;
  n_cells: number;
  patches: PatchInfo[];
  raw_patches?: RawPatchInfo[];
  source_path?: string;
  transformed?: boolean;
  baseline_quality?: BaselineQualityInfo | null;
  repair_report?: BaselineRepairReportInfo | null;
  periodicity?: PeriodicityInfo;
  periodicity_applied?: boolean;
  symmetry_planes?: SymmetryPlaneInfo[];
  clearances?: ZoneClearanceInfo[];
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
  nesting_mode: "root" | "param_space" | "physical_additive" | "rigid_translate";
  cp_coords0: number[][];
  cp_coords: number[][];
  edges: [number, number][];
  boundary_curves?: number[][][];
  cp_offset: number;
  bind: FfdBlockBind;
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
  n_negative_jacobian?: number;
  eval_ms: number;
}

export interface PostSmoothingStats {
  converged: boolean;
  grel: number;
  newton_iters: number;
  cg_iters: number;
  n_active_corners?: number;
  ic0_shift?: number;
  solve_time_s?: number;
  adj_cg_iters?: number;
  adj_rel_res?: number;
}

export interface AppStatePayload {
  ok: true;
  config_path: string;
  metadata: {
    name: string;
    description: string;
  };
  coordinate_system?: CoordinateSystemConfig;
  bc_schema?: PatchBcSchema;
  zones: ZoneInfo[];
  ref_geom: RefGeomItem[];
  ffd: FFDInfo | null;
  ffd_blocks?: FFDBlockInfo[];
  resolved_boundaries?: ResolvedBoundariesInfo;
  design_variables: DesignVarItem[];
  surface_constraints: SurfaceConstraintItem[];
  constraints: ConstraintItem[];
  obstacles: ObstacleInfo[];
  idwarp?: IDWarpInfo | null;
  output?: OutputInfo;
  last_quality: ZoneQualityItem[] | null;
  any_violated: boolean;
  constraints_stale?: boolean;
  volume_stale?: boolean;
  preview_idwarp?: boolean;
  has_moving_patches?: boolean;
  workflow?: WorkflowGraph | null;
  node_statuses?: Record<string, { status: WorkflowNodeStatus; message: string }>;
  node_id?: string;
  node_kind?: WorkflowNodeKind;
  node_status?: WorkflowNodeStatus;
  status_message?: string;
  can_undo?: boolean;
  can_redo?: boolean;
  alpha: number[];
  n_threads?: number;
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
  edge_positions?: number[];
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
  volume_stale?: boolean;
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
  | "coordinate_system"
  | "mesh_transform"
  | "coordinate_transform"
  | "boundary_conditions"
  | "define_2d_ffd"
  | "define_3d_ffd"
  | "surface_projection"
  | "define_reference"
  | "define_design_variables"
  | "define_constraints"
  | "deform_mesh";

export type WorkflowPortKind = "mesh" | "ffd" | "ref_geom" | "design_vars" | "constraints";
export type WorkflowEdgeStyle = "bezier" | "smoothstep";
export type WorkflowNodeStatus = "unconnected" | "outdated" | "updating" | "ready" | "warning" | "error";

export interface WorkflowNodeData {
  label: string;
  nodeType: WorkflowNodeKind;
  phase: "3A" | "3B" | "3C";
  status?: WorkflowNodeStatus;
  statusMessage?: string;
  configRef?: string;
  spec?: Record<string, unknown>;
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

export interface PatchGroup {
  name: string;
  zone_index: number;
  patches: string[];
}

export interface WorkflowGraph {
  version: number;
  edge_style: WorkflowEdgeStyle;
  nodes: WorkflowNode[];
  edges: WorkflowEdge[];
  patch_groups?: PatchGroup[];
}

export interface PeriodicGhostPreview {
  enabled: boolean;
  zoneIndex?: number;
  type: "rotational" | "translational";
  n_blades?: number;
  origin?: Vec3;
  axis?: Vec3;
  pitch_vector?: Vec3;
}

export interface PeriodicInferResponse {
  ok: true;
  recommended_type: "rotational" | "translational";
  n_blades: number;
  delta_theta_deg: number;
  angular_residual_deg: number;
  origin: Vec3;
  axis: Vec3;
  pitch_vector: Vec3;
  distance: number;
  centroid_a: Vec3;
  centroid_b: Vec3;
}

export interface FlowpathPatch {
  zone_index: number;
  name: string;
  kind: PatchKind;
  motion: PatchMotion;
  segments: [number, number, number, number][];
}

export interface FlowpathZoneData {
  zone_index: number;
  name: string;
  bounds: { z_min: number; z_max: number; r_min: number; r_max: number };
  patches: FlowpathPatch[];
  hub_curve: [number, number][];
  shroud_curve: [number, number][];
}

export interface FlowpathResponse {
  ok: true;
  axis_source: string;
  bounds: { z_min: number; z_max: number; r_min: number; r_max: number };
  patches: FlowpathPatch[];
  hub_curve: [number, number][];
  shroud_curve: [number, number][];
  zones?: FlowpathZoneData[];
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
  up?: Vec3;
  orthoZoom?: number;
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
  kind: PatchKind;
  motion: PatchMotion;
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
  n_feature_edges?: number;
  verts_byte_offset: number;
  tris_byte_offset: number;
  edges_byte_offset?: number;
  feature_edges_byte_offset?: number;
  patches: Mag2PatchRange[];
}

export interface Mag2ZoneMesh {
  meta: Mag2ZoneMeta;
  positions: Float32Array;
  indices: Uint32Array;
  edgeIndices: Uint32Array;
  featureEdgeIndices?: Uint32Array;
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
  | {
      type: "set_alpha";
      seq: number;
      alpha: number[];
      eval_constraints?: boolean;
      run_preview?: boolean;
    }
  | {
      type: "set_cp";
      seq: number;
      cp_index: number;
      delta: Vec3 | [number, number];
      block_index?: number;
      eval_constraints?: boolean;
      run_preview?: boolean;
      space?: "local" | "world";
      commit?: boolean;
    }
  | {
      type: "set_cps";
      seq: number;
      block_index?: number;
      updates: Array<{ cp_index: number; delta: number[] }>;
      eval_constraints?: boolean;
      run_preview?: boolean;
      space?: "local" | "world";
      commit?: boolean;
    }
  | { type: "eval_constraints"; seq: number }
  | { type: "eval_preview"; seq: number }
  | { type: "preview_scale"; seq: number; scale: number; run_preview?: boolean }
  | { type: "reset"; seq: number };

export interface FfdCoverageZone {
  zone_index: number;
  vertex_status: number[];
}

export interface FfdCoverageResponse {
  ok: true;
  block_name: string;
  is_affine: boolean;
  counts: {
    inside: number;
    outside_clamped: number;
    outside_invalid: number;
  };
  overflow_faces: string[];
  zones: FfdCoverageZone[];
}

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
  projectionMode?: ProjectionMode;
  showGrid?: boolean;
  showAxes?: boolean;
  surfaceColorMode?: SurfaceColorMode;
  referenceAxis?: { origin: Vec3; axis: Vec3 } | null;
  selectedCpIndices?: number[];
  gizmoTransformMode?: GizmoTransformMode;
  onToolMode: (m: ToolMode) => void;
  onGlobalSurfaceMode?: (mode: VisibilityMode) => void;
  onCycleRenderMode?: () => void;
  onToggleSlice?: () => void;
  onPickHit?: (hit: PickedSurfaceHit) => void;
  onClearPick?: () => void;
  onSelectCp?: (idx1Based: number) => void;
  onSelectCpIndices?: (idxs1Based: number[]) => void;
  onCpDelta?: (idx1Based: number, delta: Vec3) => void;
  onCpDragEnd?: (idx1Based: number, delta: Vec3) => void;
  onBaselineCpChange?: (idx1Based: number, pos: Vec3) => void;
  onBaselineCpsBatchChange?: (updates: { cp_index: number; position: Vec3 }[]) => void;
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
  periodicGhostPreview?: PeriodicGhostPreview | PeriodicGhostPreview[] | null;
  showBsplineOutline?: boolean;
  readOnly?: boolean;
  showFfdControls?: boolean;
  onFitCamera?: () => void;
  xrayUnselectedOnSelect?: boolean;
  boxSelectTarget?: "patch" | "cp";
  negativeCells?: NegativeCellsPayload | null;
  showNegativeCells?: boolean;
  cpStatusMap?: Record<number, CpDofStatus>;
  onSelectPatches?: (patches: SelectedPatchRef[], additive: boolean) => void;
  onTogglePatchSelection?: (patch: SelectedPatchRef) => void;
  onCpsBatchDelta?: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  onCpsBatchDragEnd?: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  selectionBoxMode?: "aabb" | "local";
  show2dFfdIn3d?: boolean;
  showFeatureEdges?: boolean;
  meridionalSliceThetaDeg?: number;
  meridionalFlowpath?: FlowpathResponse | null;
  showMeridionalHalfPlane?: boolean;
  showMeridionalFlowpath?: boolean;
  showMeridionalAutoCurves?: boolean;
  alignMeridionalTrigger?: number;
  onCp2dDelta?: (blockIndex: number, cpIndex: number, delta: [number, number]) => void;
  onCp2dDragEnd?: (blockIndex: number, cpIndex: number, delta: [number, number]) => void;
  onCps2dBatchDragEnd?: (blockIndex: number, updates: Array<{ cp_index: number; delta: [number, number] }>) => void;
  onBaselineCp2dChange?: (blockIndex: number, cpIndex: number, pos: [number, number]) => void;
  onBaselineCp2dBatchChange?: (blockIndex: number, updates: Array<{ cp_index: number; position: [number, number] }>) => void;
  onEmptyViewportClick?: () => void;
  ffd2dPreviews?: Ffd2dPreviewData[];
  brushSelect?: boolean;
  cylindricalFrame?: { origin: Vec3; axis: Vec3 } | null;
  isCurvilinearParamSpace?: boolean;
  layerEditMode?: "none" | "insert" | "delete";
  onInsertLayer?: (axis: number, spanIndex: number, t: number) => void;
  onDeleteLayer?: (axis: number, layerIndex: number) => void;
  hoveredClampFace?: { axis: 0 | 1 | 2; side: 0 | 1; layers: number } | null;
  showClampFaceLabels?: boolean;
  coverageOverlay?: {
    enabled: boolean;
    stale?: boolean;
    zones: Record<number, Uint8Array | number[]>;
  } | null;
  gridPlane?: "xy" | "xz" | "yz" | "off";
  navInputMode?: "mouse" | "trackpad";
  onFitVisibleTrigger?: number;
  onHomeViewTrigger?: number;
}
