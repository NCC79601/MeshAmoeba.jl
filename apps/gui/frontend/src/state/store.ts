import type {
  AppStatePayload,
  ConstraintTelemetry,
  EditorTab,
  FfdEditMode,
  Mag1Frame,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  SelectedPatchRef,
  SelectionItem,
  SliceResponse,
  SliceSettings,
  StressSample,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  VisibilityMode,
  WorkflowGraph,
  WsStatus,
  ZoneQualityItem
} from "../api/types";

export interface GuiStoreState {
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  obstacles: Record<number, Mag3ObstacleMesh>;
  liveCoords: Record<number, Float32Array>;
  liveCpCoords: Vec3[];
  liveBlockCpCoords: number[][][];
  liveConstraints: ConstraintTelemetry[];
  anyViolated: boolean;
  liveConstraintsEnabled: boolean;
  constraintsStale: boolean;
  alpha: number[];
  alphaHistory: number[][];
  lastSeq: number;
  evalMs: number;
  wsStatus: WsStatus;
  toolMode: ToolMode;
  renderMode: SurfaceRenderMode;
  cameraFitKey: number;
  ffdEditMode: FfdEditMode;
  activeFfdBlockIndex: number;
  showFfd: boolean;
  showObstacles: boolean;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  selectedPatches: SelectedPatchRef[];
  selection: SelectionItem;
  hiddenKeys: Record<string, boolean>;
  lastPick: PickedSurfaceHit | null;
  unitMode: "dimensionless" | "dimensional";
  slice: SliceSettings;
  stressOpen: boolean;
  stressSamples: StressSample[];
  errorBanner: string | null;
  toastInfo: string | null;
  workflow: WorkflowGraph | null;
  openTabs: EditorTab[];
  activeTabId: string;
  tabViewStates: Record<string, { camera?: TabCameraState; hiddenKeys?: string[] }>;
  activePatchSelection: { zoneIndex: number; patchName: string } | null;
  measurePoints: Vec3[];
  soloActiveFfd: boolean;
}

const DEFAULT_WORKFLOW_TAB: EditorTab = {
  id: "workflow",
  kind: "workflow",
  title: "Workflow",
  pinned: true
};

export const initialStoreState: GuiStoreState = {
  theme: "light",
  app: null,
  surface: null,
  obstacles: {},
  liveCoords: {},
  liveCpCoords: [],
  liveBlockCpCoords: [],
  liveConstraints: [],
  anyViolated: false,
  liveConstraintsEnabled: false,
  constraintsStale: false,
  alpha: [],
  alphaHistory: [],
  lastSeq: 0,
  evalMs: 0,
  wsStatus: "connecting",
  toolMode: "orbit",
  renderMode: "surface",
  cameraFitKey: 0,
  ffdEditMode: "deform",
  activeFfdBlockIndex: 1,
  showFfd: true,
  showObstacles: true,
  globalSurfaceMode: "solid",
  surfaceModes: {},
  selectedPatches: [],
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
  toastInfo: null,
  workflow: null,
  openTabs: [DEFAULT_WORKFLOW_TAB],
  activeTabId: "workflow",
  tabViewStates: {},
  activePatchSelection: null,
  measurePoints: [],
  soloActiveFfd: false
};

export type GuiAction =
  | { type: "SET_THEME"; theme: ThemeMode }
  | { type: "TOGGLE_THEME" }
  | { type: "SET_APP_STATE"; payload: AppStatePayload }
  | { type: "SET_SURFACE"; surface: Mag2SurfaceBundle; fitCamera?: boolean }
  | { type: "CLEAR_OBSTACLES" }
  | { type: "RESET_SESSION_UI" }
  | { type: "SET_OBSTACLE"; index: number; mesh: Mag3ObstacleMesh }
  | { type: "APPLY_MAG1"; frame: Mag1Frame }
  | { type: "SET_ALPHA_LOCAL"; alpha: number[]; pushHistory?: boolean }
  | { type: "UNDO_ALPHA" }
  | { type: "SET_WS_STATUS"; status: WsStatus }
  | { type: "SET_TOOL_MODE"; mode: ToolMode }
  | { type: "CYCLE_RENDER_MODE" }
  | { type: "SET_RENDER_MODE"; mode: SurfaceRenderMode }
  | { type: "FIT_CAMERA" }
  | { type: "SET_FFD_EDIT_MODE"; mode: FfdEditMode }
  | { type: "SET_ACTIVE_FFD_BLOCK"; index: number }
  | { type: "TOGGLE_FFD" }
  | { type: "TOGGLE_OBSTACLES" }
  | { type: "SET_GLOBAL_SURFACE_MODE"; mode: VisibilityMode }
  | { type: "SET_SURFACE_MODE"; key: string; mode: VisibilityMode }
  | { type: "SET_MANY_SURFACE_MODES"; entries: Array<{ key: string; mode: VisibilityMode }> }
  | { type: "ISOLATE_PATCH"; zoneIndex: number; name: string; allKeys: string[]; othersMode?: VisibilityMode }
  | { type: "SET_SELECTED_PATCHES"; patches: SelectedPatchRef[] }
  | { type: "SET_LIVE_CONSTRAINTS"; enabled: boolean }
  | { type: "SET_CONSTRAINTS_STALE"; stale: boolean }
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
  | { type: "SET_TOAST"; message: string | null }
  | { type: "SET_WORKFLOW"; workflow: WorkflowGraph | null }
  | { type: "OPEN_OR_FOCUS_TAB"; tab: EditorTab }
  | { type: "CLOSE_TAB"; tabId: string }
  | { type: "SET_TAB_CAMERA"; tabId: string; camera: TabCameraState }
  | { type: "SET_TAB_HIDDEN_KEYS"; tabId: string; hiddenKeys: string[] }
  | { type: "SET_ACTIVE_PATCH_SELECTION"; selection: { zoneIndex: number; patchName: string } | null }
  | { type: "ADD_MEASURE_POINT"; point: Vec3 }
  | { type: "CLEAR_MEASURE" }
  | { type: "SET_SOLO_ACTIVE_FFD"; solo: boolean };

export function guiReducer(state: GuiStoreState, action: GuiAction): GuiStoreState {
  switch (action.type) {
    case "SET_THEME":
      return { ...state, theme: action.theme };
    case "TOGGLE_THEME":
      return { ...state, theme: state.theme === "light" ? "dark" : "light" };
    case "SET_APP_STATE": {
      const p = action.payload;
      const blocks = p.ffd_blocks;
      let nextBlockIdx = state.activeFfdBlockIndex;
      if (blocks && blocks.length > 0) {
        if (nextBlockIdx < 1 || nextBlockIdx > blocks.length) {
          nextBlockIdx = 1;
        }
      } else {
        nextBlockIdx = 1;
      }
      return {
        ...state,
        app: p,
        alpha: [...p.alpha],
        activeFfdBlockIndex: nextBlockIdx,
        liveCpCoords: p.ffd ? p.ffd.cp_coords.map((c) => [...c] as Vec3) : [],
        liveBlockCpCoords: p.ffd_blocks
          ? p.ffd_blocks.map((b) => b.cp_coords.map((c) => [...c]))
          : [],
        liveConstraints: p.constraints.map((c) => ({
          name: c.name,
          type: c.type,
          values: [...c.values],
          violated: c.violated,
          topologically_valid: c.topologically_valid,
          message: c.message
        })),
        anyViolated: p.any_violated,
        constraintsStale: p.constraints_stale ?? false,
        workflow: p.workflow !== null && p.workflow !== undefined ? p.workflow : state.workflow,
        errorBanner: null
      };
    }
    case "SET_SURFACE": {
      const liveCoords: Record<number, Float32Array> = {};
      for (const z of action.surface.zones) {
        liveCoords[z.meta.zone_index] = z.positions.slice();
      }
      const firstZone = action.surface.zones[0]?.meta.zone_index ?? 1;
      const shouldFit = action.fitCamera === true || state.surface === null;
      return {
        ...state,
        surface: action.surface,
        liveCoords,
        cameraFitKey: shouldFit ? state.cameraFitKey + 1 : state.cameraFitKey,
        slice: { ...state.slice, zoneIndex: firstZone, data: null }
      };
    }
    case "CLEAR_OBSTACLES":
      return { ...state, obstacles: {} };
    case "RESET_SESSION_UI":
      return {
        ...state,
        obstacles: {},
        surfaceModes: {},
        selectedPatches: [],
        hiddenKeys: {},
        alphaHistory: [],
        lastPick: null,
        stressSamples: [],
        selection: { kind: "none" },
        activeFfdBlockIndex: 1,
        liveBlockCpCoords: [],
        constraintsStale: false,
        slice: { ...state.slice, data: null },
        openTabs: [DEFAULT_WORKFLOW_TAB],
        activeTabId: "workflow",
        tabViewStates: {},
        activePatchSelection: null,
        measurePoints: [],
        soloActiveFfd: false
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
      const isStale = header.constraints_stale ?? false;
      const keepExistingConstraints = isStale && header.constraints.length === 0;
      return {
        ...state,
        liveCoords: nextCoords,
        liveCpCoords: header.cp_coords.length > 0 ? header.cp_coords : state.liveCpCoords,
        liveBlockCpCoords:
          header.cp_block_coords && header.cp_block_coords.length > 0
            ? header.cp_block_coords
            : state.liveBlockCpCoords,
        liveConstraints: keepExistingConstraints ? state.liveConstraints : header.constraints,
        anyViolated: keepExistingConstraints ? state.anyViolated : header.any_violated,
        constraintsStale: isStale,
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
    case "CYCLE_RENDER_MODE": {
      const next: SurfaceRenderMode =
        state.renderMode === "surface"
          ? "surface_edges"
          : state.renderMode === "surface_edges"
            ? "wireframe"
            : "surface";
      return { ...state, renderMode: next };
    }
    case "SET_RENDER_MODE":
      return { ...state, renderMode: action.mode };
    case "FIT_CAMERA":
      return { ...state, cameraFitKey: state.cameraFitKey + 1 };
    case "SET_FFD_EDIT_MODE":
      return { ...state, ffdEditMode: action.mode };
    case "SET_ACTIVE_FFD_BLOCK":
      return { ...state, activeFfdBlockIndex: action.index };
    case "TOGGLE_FFD":
      return { ...state, showFfd: !state.showFfd };
    case "TOGGLE_OBSTACLES":
      return { ...state, showObstacles: !state.showObstacles };
    case "SET_GLOBAL_SURFACE_MODE":
      return {
        ...state,
        globalSurfaceMode: action.mode,
        surfaceModes: {},
        hiddenKeys: {}
      };
    case "SET_SURFACE_MODE": {
      const next: Record<string, VisibilityMode> = {
        ...state.surfaceModes,
        [action.key]: action.mode
      };
      if (action.key.startsWith("zone:")) {
        const prefix = `patch:${action.key.slice("zone:".length)}:`;
        for (const k of Object.keys(next)) {
          if (k.startsWith(prefix)) {
            delete next[k];
          }
        }
      }
      return { ...state, surfaceModes: next };
    }
    case "SET_MANY_SURFACE_MODES": {
      const next = { ...state.surfaceModes };
      for (const { key, mode } of action.entries) {
        next[key] = mode;
      }
      return { ...state, surfaceModes: next };
    }
    case "ISOLATE_PATCH": {
      const targetKey = `patch:${action.zoneIndex}:${action.name}`;
      const othersMode: VisibilityMode = action.othersMode ?? "ghost";
      const next: Record<string, VisibilityMode> = { ...state.surfaceModes };
      for (const k of action.allKeys) {
        next[k] = k === targetKey ? "solid" : othersMode;
      }
      next[targetKey] = "solid";
      return {
        ...state,
        globalSurfaceMode: "solid",
        surfaceModes: next
      };
    }
    case "SET_SELECTED_PATCHES":
      return { ...state, selectedPatches: [...action.patches] };
    case "SET_LIVE_CONSTRAINTS":
      return { ...state, liveConstraintsEnabled: action.enabled };
    case "SET_CONSTRAINTS_STALE":
      return { ...state, constraintsStale: action.stale };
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
    case "SET_WORKFLOW":
      return { ...state, workflow: action.workflow };
    case "OPEN_OR_FOCUS_TAB":
      return openOrFocusTab(state, action.tab);
    case "CLOSE_TAB":
      return closeTab(state, action.tabId);
    case "SET_TAB_CAMERA":
      return setTabCamera(state, action.tabId, action.camera);
    case "SET_TAB_HIDDEN_KEYS":
      return setTabHiddenKeys(state, action.tabId, action.hiddenKeys);
    case "SET_ACTIVE_PATCH_SELECTION":
      return setActivePatchSelection(state, action.selection);
    case "ADD_MEASURE_POINT":
      return addMeasurePoint(state, action.point);
    case "CLEAR_MEASURE":
      return clearMeasure(state);
    case "SET_SOLO_ACTIVE_FFD":
      return setSoloActiveFfd(state, action.solo);
    default:
      return state;
  }
}

export function openOrFocusTab(state: GuiStoreState, tab: EditorTab): GuiStoreState {
  const existing = state.openTabs.find((t) => t.id === tab.id);
  if (existing) {
    const nextTabs = state.openTabs.map((t) =>
      t.id === tab.id ? { ...t, title: tab.title } : t
    );
    return { ...state, openTabs: nextTabs, activeTabId: tab.id };
  }
  return {
    ...state,
    openTabs: [...state.openTabs, tab],
    activeTabId: tab.id
  };
}

export function closeTab(state: GuiStoreState, tabId: string): GuiStoreState {
  const target = state.openTabs.find((t) => t.id === tabId);
  if (!target || target.pinned) return state;
  const idx = state.openTabs.findIndex((t) => t.id === tabId);
  const nextTabs = state.openTabs.filter((t) => t.id !== tabId);
  const finalTabs = nextTabs.length > 0 ? nextTabs : [DEFAULT_WORKFLOW_TAB];
  const nextActive =
    state.activeTabId === tabId
      ? finalTabs[Math.max(0, Math.min(idx - 1, finalTabs.length - 1))].id
      : state.activeTabId;
  return { ...state, openTabs: finalTabs, activeTabId: nextActive };
}

export function setTabCamera(
  state: GuiStoreState,
  tabId: string,
  camera: TabCameraState
): GuiStoreState {
  const prev = state.tabViewStates[tabId] ?? {};
  return {
    ...state,
    tabViewStates: {
      ...state.tabViewStates,
      [tabId]: { ...prev, camera }
    }
  };
}

export function setTabHiddenKeys(
  state: GuiStoreState,
  tabId: string,
  hiddenKeys: string[]
): GuiStoreState {
  const prev = state.tabViewStates[tabId] ?? {};
  return {
    ...state,
    tabViewStates: {
      ...state.tabViewStates,
      [tabId]: { ...prev, hiddenKeys: [...hiddenKeys] }
    }
  };
}

export function setActivePatchSelection(
  state: GuiStoreState,
  selection: { zoneIndex: number; patchName: string } | null
): GuiStoreState {
  return { ...state, activePatchSelection: selection };
}

export function addMeasurePoint(state: GuiStoreState, point: Vec3): GuiStoreState {
  const pts = state.measurePoints.length >= 2 ? [point] : [...state.measurePoints, point];
  return { ...state, measurePoints: pts };
}

export function clearMeasure(state: GuiStoreState): GuiStoreState {
  return { ...state, measurePoints: [] };
}

export function computeMeasureStats(
  points: Vec3[]
): { distance: number; dx: number; dy: number; dz: number } | null {
  if (points.length < 2) return null;
  const [a, b] = points;
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  const dz = b[2] - a[2];
  return { distance: Math.hypot(dx, dy, dz), dx, dy, dz };
}

export function setSoloActiveFfd(state: GuiStoreState, solo: boolean): GuiStoreState {
  return { ...state, soloActiveFfd: solo };
}

export function isItemHidden(hiddenKeys: Record<string, boolean>, key: string): boolean {
  return Boolean(hiddenKeys[key]);
}

export function getPatchVisibility(
  globalMode: VisibilityMode,
  surfaceModes: Record<string, VisibilityMode>,
  zoneIndex: number,
  name: string,
  hiddenKeys?: Record<string, boolean>
): VisibilityMode {
  const pKey = `patch:${zoneIndex}:${name}`;
  if (hiddenKeys && hiddenKeys[pKey]) return "hidden";
  const pMode = surfaceModes[pKey];
  if (pMode) return pMode;
  const zKey = `zone:${zoneIndex}`;
  if (hiddenKeys && hiddenKeys[zKey]) return "hidden";
  const zMode = surfaceModes[zKey];
  if (zMode) return zMode;
  return globalMode;
}
