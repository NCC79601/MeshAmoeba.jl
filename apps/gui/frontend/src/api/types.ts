export type Vec3 = [number, number, number];

export interface PatchInfo {
  name: string;
  role: string;
}

export interface ZoneInfo {
  zone_index: number;
  name: string;
  n_nodes: number;
  n_cells: number;
  patches: PatchInfo[];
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
  n_cp: [number, number, number];
  degrees: [number, number, number];
  bmin: Vec3;
  bmax: Vec3;
  cp_coords0: Vec3[];
  cp_coords: Vec3[];
  edges: [number, number][];
}

export interface DesignVarItem {
  name: string;
  kind: string;
  bounds: [number, number] | null;
  scale: number;
  n_params: number;
  values: number[];
}

export interface SurfaceConstraintItem {
  name: string;
  kind: string;
  origin: Vec3;
  normal: Vec3;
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
  zones: ZoneInfo[];
  ref_geom: RefGeomItem[];
  ffd: FFDInfo | null;
  design_variables: DesignVarItem[];
  surface_constraints: SurfaceConstraintItem[];
  constraints: ConstraintItem[];
  obstacles: ObstacleInfo[];
  last_quality: ZoneQualityItem[] | null;
  any_violated: boolean;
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
  constraints: ConstraintTelemetry[];
  any_violated: boolean;
  zones: Mag1ZoneRef[];
}

export interface Mag1Frame {
  header: Mag1Header;
  zoneCoords: Map<number, Float32Array>;
}

export interface Mag2PatchRange {
  name: string;
  role: string;
  tri_start: number;
  tri_count: number;
}

export interface Mag2ZoneMeta {
  zone_index: number;
  name: string;
  n_verts: number;
  n_tris: number;
  verts_byte_offset: number;
  tris_byte_offset: number;
  patches: Mag2PatchRange[];
}

export interface Mag2ZoneMesh {
  meta: Mag2ZoneMeta;
  positions: Float32Array;
  indices: Uint32Array;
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

export type ToolMode = "orbit" | "pick_point" | "pick_face" | "gizmo";

export type SelectionItem =
  | { kind: "none" }
  | { kind: "patch"; zoneIndex: number; name: string }
  | { kind: "ref_geom"; name: string }
  | { kind: "ffd" }
  | { kind: "cp"; index: number }
  | { kind: "dv"; name: string }
  | { kind: "constraint"; name: string }
  | { kind: "obstacle"; index: number };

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
  | { type: "set_alpha"; seq: number; alpha: number[] }
  | { type: "set_cp"; seq: number; cp_index: number; delta: Vec3 }
  | { type: "reset"; seq: number };
