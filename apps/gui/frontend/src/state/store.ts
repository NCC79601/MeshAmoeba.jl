import type {
  AppStatePayload,
  ConstraintTelemetry,
  Mag1Frame,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  SelectionItem,
  SliceResponse,
  SliceSettings,
  StressSample,
  ToolMode,
  Vec3,
  WsStatus,
  ZoneQualityItem
} from "../api/types";

export interface GuiStoreState {
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  obstacles: Record<number, Mag3ObstacleMesh>;
  liveCoords: Record<number, Float32Array>;
  liveCpCoords: Vec3[];
  liveConstraints: ConstraintTelemetry[];
  anyViolated: boolean;
  alpha: number[];
  alphaHistory: number[][];
  lastSeq: number;
  evalMs: number;
  wsStatus: WsStatus;
  toolMode: ToolMode;
  wireframe: boolean;
  showFfd: boolean;
  showObstacles: boolean;
  selection: SelectionItem;
  hiddenKeys: Record<string, boolean>;
  lastPick: PickedSurfaceHit | null;
  unitMode: "dimensionless" | "dimensional";
  slice: SliceSettings;
  stressOpen: boolean;
  stressSamples: StressSample[];
  errorBanner: string | null;
  toastInfo: string | null;
}

export const initialStoreState: GuiStoreState = {
  app: null,
  surface: null,
  obstacles: {},
  liveCoords: {},
  liveCpCoords: [],
  liveConstraints: [],
  anyViolated: false,
  alpha: [],
  alphaHistory: [],
  lastSeq: 0,
  evalMs: 0,
  wsStatus: "connecting",
  toolMode: "orbit",
  wireframe: false,
  showFfd: true,
  showObstacles: true,
  selection: { kind: "none" },
  hiddenKeys: {},
  lastPick: null,
  unitMode: "dimensionless",
  slice: {
    enabled: false,
    zoneIndex: 1,
    axis: "z",
    position: 0,
    maxCells: 20000,
    data: null
  },
  stressOpen: false,
  stressSamples: [],
  errorBanner: null,
  toastInfo: null
};

export type GuiAction =
  | { type: "SET_APP_STATE"; payload: AppStatePayload }
  | { type: "SET_SURFACE"; surface: Mag2SurfaceBundle }
  | { type: "CLEAR_OBSTACLES" }
  | { type: "RESET_SESSION_UI" }
  | { type: "SET_OBSTACLE"; index: number; mesh: Mag3ObstacleMesh }
  | { type: "APPLY_MAG1"; frame: Mag1Frame }
  | { type: "SET_ALPHA_LOCAL"; alpha: number[]; pushHistory?: boolean }
  | { type: "UNDO_ALPHA" }
  | { type: "SET_WS_STATUS"; status: WsStatus }
  | { type: "SET_TOOL_MODE"; mode: ToolMode }
  | { type: "TOGGLE_WIREFRAME" }
  | { type: "TOGGLE_FFD" }
  | { type: "TOGGLE_OBSTACLES" }
  | { type: "SET_SELECTION"; selection: SelectionItem }
  | { type: "TOGGLE_VISIBILITY"; key: string }
  | { type: "SET_PICK"; hit: PickedSurfaceHit | null }
  | { type: "SET_UNIT_MODE"; mode: "dimensionless" | "dimensional" }
  | { type: "SET_SLICE"; patch: Partial<SliceSettings> }
  | { type: "SET_SLICE_DATA"; data: SliceResponse | null }
  | { type: "SET_QUALITY"; quality: ZoneQualityItem[] }
  | { type: "SET_STRESS_OPEN"; open: boolean }
  | { type: "SET_STRESS_SAMPLES"; samples: StressSample[] }
  | { type: "SET_ERROR"; error: string | null }
  | { type: "SET_TOAST"; message: string | null };

export function guiReducer(state: GuiStoreState, action: GuiAction): GuiStoreState {
  switch (action.type) {
    case "SET_APP_STATE": {
      const p = action.payload;
      return {
        ...state,
        app: p,
        alpha: [...p.alpha],
        liveCpCoords: p.ffd ? p.ffd.cp_coords.map((c) => [...c] as Vec3) : [],
        liveConstraints: p.constraints.map((c) => ({
          name: c.name,
          type: c.type,
          values: [...c.values],
          violated: c.violated,
          topologically_valid: c.topologically_valid,
          message: c.message
        })),
        anyViolated: p.any_violated,
        errorBanner: null
      };
    }
    case "SET_SURFACE": {
      const liveCoords: Record<number, Float32Array> = {};
      for (const z of action.surface.zones) {
        liveCoords[z.meta.zone_index] = z.positions.slice();
      }
      const firstZone = action.surface.zones[0]?.meta.zone_index ?? 1;
      return {
        ...state,
        surface: action.surface,
        liveCoords,
        slice: { ...state.slice, zoneIndex: firstZone, data: null }
      };
    }
    case "CLEAR_OBSTACLES":
      return { ...state, obstacles: {} };
    case "RESET_SESSION_UI":
      return {
        ...state,
        obstacles: {},
        alphaHistory: [],
        lastPick: null,
        stressSamples: [],
        selection: { kind: "none" },
        slice: { ...state.slice, data: null }
      };
    case "SET_OBSTACLE":
      return {
        ...state,
        obstacles: { ...state.obstacles, [action.index]: action.mesh }
      };
    case "APPLY_MAG1": {
      const { header, zoneCoords } = action.frame;
      // Drop stale frames that arrive out of sequence.
      if (header.seq > 0 && header.seq < state.lastSeq) {
        return state;
      }
      const nextCoords: Record<number, Float32Array> = { ...state.liveCoords };
      zoneCoords.forEach((arr, zi) => {
        nextCoords[zi] = arr;
      });
      return {
        ...state,
        liveCoords: nextCoords,
        liveCpCoords: header.cp_coords.length > 0 ? header.cp_coords : state.liveCpCoords,
        liveConstraints: header.constraints,
        anyViolated: header.any_violated,
        alpha: [...header.alpha],
        evalMs: header.eval_ms,
        lastSeq: header.seq > 0 ? header.seq : state.lastSeq
      };
    }
    case "SET_ALPHA_LOCAL": {
      const alphaHistory = action.pushHistory
        ? [...state.alphaHistory.slice(-24), [...state.alpha]]
        : state.alphaHistory;
      return { ...state, alpha: [...action.alpha], alphaHistory };
    }
    case "UNDO_ALPHA": {
      if (state.alphaHistory.length === 0) return state;
      const prev = state.alphaHistory[state.alphaHistory.length - 1];
      return {
        ...state,
        alpha: [...prev],
        alphaHistory: state.alphaHistory.slice(0, -1)
      };
    }
    case "SET_WS_STATUS":
      return { ...state, wsStatus: action.status };
    case "SET_TOOL_MODE":
      return { ...state, toolMode: action.mode };
    case "TOGGLE_WIREFRAME":
      return { ...state, wireframe: !state.wireframe };
    case "TOGGLE_FFD":
      return { ...state, showFfd: !state.showFfd };
    case "TOGGLE_OBSTACLES":
      return { ...state, showObstacles: !state.showObstacles };
    case "SET_SELECTION":
      return { ...state, selection: action.selection };
    case "TOGGLE_VISIBILITY": {
      const prev = Boolean(state.hiddenKeys[action.key]);
      return {
        ...state,
        hiddenKeys: { ...state.hiddenKeys, [action.key]: !prev }
      };
    }
    case "SET_PICK":
      return { ...state, lastPick: action.hit };
    case "SET_UNIT_MODE":
      return { ...state, unitMode: action.mode };
    case "SET_SLICE":
      return { ...state, slice: { ...state.slice, ...action.patch } };
    case "SET_SLICE_DATA":
      return { ...state, slice: { ...state.slice, data: action.data } };
    case "SET_QUALITY":
      if (!state.app) return state;
      return { ...state, app: { ...state.app, last_quality: action.quality } };
    case "SET_STRESS_OPEN":
      return { ...state, stressOpen: action.open };
    case "SET_STRESS_SAMPLES":
      return { ...state, stressSamples: action.samples };
    case "SET_ERROR":
      return { ...state, errorBanner: action.error };
    case "SET_TOAST":
      return { ...state, toastInfo: action.message };
    default:
      return state;
  }
}

export function isItemHidden(hiddenKeys: Record<string, boolean>, key: string): boolean {
  return Boolean(hiddenKeys[key]);
}
