import type {
  AppStatePayload,
  ConstraintTelemetry,
  EditorTab,
  FfdEditMode,
  GizmoTransformMode,
  Mag1Frame,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  NegativeCellsPayload,
  PeriodicGhostPreview,
  PickedSurfaceHit,
  PostSmoothingStats,
  ProjectionMode,
  SelectedPatchRef,
  SelectionItem,
  SliceResponse,
  SliceSettings,
  StressSample,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  VisibilityMode,
  WorkflowGraph,
  WorkflowNodeStatus,
  WsStatus,
  ZoneInfo,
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
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  surfaceColorMode: SurfaceColorMode;
  selectedCpIndices: number[];
  gizmoTransformMode: GizmoTransformMode;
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
  workflowPast: WorkflowGraph[];
  workflowFuture: WorkflowGraph[];
  openTabs: EditorTab[];
  activeTabId: string;
  tabViewStates: Record<string, { camera?: TabCameraState; hiddenKeys?: string[] }>;
  activePatchSelection: { zoneIndex: number; patchName: string } | null;
  measurePoints: Vec3[];
  soloActiveFfd: boolean;
  periodicGhostPreview: PeriodicGhostPreview | null;
  negativeCells: NegativeCellsPayload | null;
  showNegativeCells: boolean;
  maxNegativeCells: number;
  stageStateByTab: Record<string, AppStatePayload>;
  stageSurfaceByTab: Record<string, Mag2SurfaceBundle>;
  selectionBoxMode: "aabb" | "local";
  show2dFfdIn3d: boolean;
  showFeatureEdges: boolean;
  meridionalSliceThetaDeg: number;
  deformRevision: number;
  solvedVolumeRevision: number | null;
  lastVolumeStats: PostSmoothingStats | null;
}

export type PreviewSyncStatus = "solved" | "draft" | "explicit";

export function derivePreviewSyncStatus(params: {
  postSmoothingEnabled: boolean;
  volumeStale: boolean;
  hasSolvedQuality: boolean;
  deformRevision: number;
  solvedVolumeRevision: number | null;
  previewIdwarp?: boolean;
}): PreviewSyncStatus {
  if (!params.postSmoothingEnabled) return "explicit";
  if (params.previewIdwarp === false) return "draft";
  if (
    params.hasSolvedQuality &&
    !params.volumeStale &&
    params.solvedVolumeRevision !== null &&
    params.solvedVolumeRevision === params.deformRevision
  ) {
    return "solved";
  }
  return "draft";
}

const MAX_WORKFLOW_HISTORY = 40;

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
  projectionMode: "perspective",
  showGrid: true,
  showAxes: true,
  surfaceColorMode: "role",
  selectedCpIndices: [],
  gizmoTransformMode: "translate",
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
  workflowPast: [],
  workflowFuture: [],
  openTabs: [DEFAULT_WORKFLOW_TAB],
  activeTabId: "workflow",
  tabViewStates: {},
  activePatchSelection: null,
  measurePoints: [],
  soloActiveFfd: false,
  periodicGhostPreview: null,
  negativeCells: null,
  showNegativeCells: true,
  maxNegativeCells: 200,
  stageStateByTab: {},
  stageSurfaceByTab: {},
  selectionBoxMode: "local",
  show2dFfdIn3d: true,
  showFeatureEdges: true,
  meridionalSliceThetaDeg: 90,
  deformRevision: 0,
  solvedVolumeRevision: null,
  lastVolumeStats: null
};

export type GuiAction =
  | { type: "SET_THEME"; theme: ThemeMode }
  | { type: "TOGGLE_THEME" }
  | { type: "SET_APP_STATE"; payload: AppStatePayload }
  | { type: "SET_SURFACE"; surface: Mag2SurfaceBundle; fitCamera?: boolean }
  | { type: "CLEAR_OBSTACLES" }
  | { type: "RESET_SESSION_UI"; preserveActiveTab?: boolean }
  | { type: "SET_OBSTACLE"; index: number; mesh: Mag3ObstacleMesh }
  | { type: "APPLY_MAG1"; frame: Mag1Frame }
  | { type: "SET_ALPHA_LOCAL"; alpha: number[]; pushHistory?: boolean }
  | { type: "UNDO_ALPHA" }
  | { type: "SET_WS_STATUS"; status: WsStatus }
  | { type: "SET_TOOL_MODE"; mode: ToolMode }
  | { type: "CYCLE_RENDER_MODE" }
  | { type: "SET_RENDER_MODE"; mode: SurfaceRenderMode }
  | { type: "SET_PROJECTION_MODE"; mode: ProjectionMode }
  | { type: "SET_SHOW_GRID"; show: boolean }
  | { type: "SET_SHOW_AXES"; show: boolean }
  | { type: "SET_SURFACE_COLOR_MODE"; mode: SurfaceColorMode }
  | { type: "SET_SELECTED_CP_INDICES"; indices: number[] }
  | { type: "SET_GIZMO_TRANSFORM_MODE"; mode: GizmoTransformMode }
  | { type: "FIT_CAMERA" }
  | { type: "SET_FFD_EDIT_MODE"; mode: FfdEditMode }
  | { type: "SET_ACTIVE_FFD_BLOCK"; index: number }
  | { type: "TOGGLE_FFD" }
  | { type: "TOGGLE_OBSTACLES" }
  | { type: "SET_GLOBAL_SURFACE_MODE"; mode: VisibilityMode }
  | { type: "SET_SURFACE_MODE"; key: string; mode: VisibilityMode }
  | { type: "SET_MANY_SURFACE_MODES"; entries: Array<{ key: string; mode: VisibilityMode }> }
  | { type: "ISOLATE_PATCH"; zoneIndex: number; name: string; allKeys: string[]; othersMode?: VisibilityMode }
  | { type: "SET_SELECTED_PATCHES"; patches: SelectedPatchRef[]; additive?: boolean }
  | { type: "TOGGLE_SELECTED_PATCH"; patch: SelectedPatchRef }
  | { type: "CLEAR_LIVE_COORDS" }
  | { type: "SET_NEGATIVE_CELLS"; cells: NegativeCellsPayload | null }
  | { type: "SET_SHOW_NEGATIVE_CELLS"; show: boolean }
  | { type: "SET_MAX_NEGATIVE_CELLS"; maxCells: number }
  | { type: "SET_LIVE_CONSTRAINTS"; enabled: boolean }
  | { type: "SET_CONSTRAINTS_STALE"; stale: boolean }
  | { type: "SET_SELECTION"; selection: SelectionItem }
  | { type: "TOGGLE_VISIBILITY"; key: string }
  | { type: "SET_PICK"; hit: PickedSurfaceHit | null }
  | { type: "SET_UNIT_MODE"; mode: "dimensionless" | "dimensional" }
  | { type: "SET_SLICE"; patch: Partial<SliceSettings> }
  | { type: "SET_SLICE_DATA"; data: SliceResponse | null }
  | {
      type: "SET_QUALITY";
      quality: ZoneQualityItem[];
      revision?: number;
      stats?: PostSmoothingStats | null;
    }
  | { type: "BUMP_DEFORM_REVISION" }
  | { type: "SET_STRESS_OPEN"; open: boolean }
  | { type: "SET_STRESS_SAMPLES"; samples: StressSample[] }
  | { type: "SET_ERROR"; error: string | null }
  | { type: "SET_TOAST"; message: string | null }
  | { type: "SET_WORKFLOW"; workflow: WorkflowGraph | null }
  | { type: "PUSH_WORKFLOW_HISTORY"; workflow: WorkflowGraph }
  | { type: "UNDO_WORKFLOW" }
  | { type: "REDO_WORKFLOW" }
  | { type: "OPEN_OR_FOCUS_TAB"; tab: EditorTab }
  | { type: "CLOSE_TAB"; tabId: string }
  | { type: "REORDER_TABS"; fromIndex: number; toIndex: number }
  | { type: "SET_TAB_CAMERA"; tabId: string; camera: TabCameraState }
  | { type: "SET_TAB_HIDDEN_KEYS"; tabId: string; hiddenKeys: string[] }
  | { type: "SET_ACTIVE_PATCH_SELECTION"; selection: { zoneIndex: number; patchName: string } | null }
  | { type: "ADD_MEASURE_POINT"; point: Vec3 }
  | { type: "CLEAR_MEASURE" }
  | { type: "SET_SOLO_ACTIVE_FFD"; solo: boolean }
  | { type: "SET_PERIODIC_GHOST"; preview: PeriodicGhostPreview | null }
  | {
      type: "SET_NODE_STATUSES";
      nodeStatuses: Record<string, { status: WorkflowNodeStatus; message: string }>;
    }
  | {
      type: "OPTIMISTIC_STAGE_FFD_CPS";
      tabId: string;
      blockIndex: number;
      updates: Array<{ cp_index: number; position: number[] }>;
    }
  | {
      type: "OPTIMISTIC_DEFORM_CPS";
      blockIndex: number;
      updates: Array<{ cp_index: number; position: number[] }>;
    }
  | { type: "SET_TAB_STAGE_STATE"; tabId: string; payload: AppStatePayload }
  | { type: "SET_TAB_STAGE_SURFACE"; tabId: string; surface: Mag2SurfaceBundle | null; fitCamera?: boolean }
  | { type: "CLEAR_ALL_TAB_STAGES" }
  | { type: "SET_SELECTION_BOX_MODE"; mode: "aabb" | "local" }
  | { type: "SET_SHOW_2D_FFD_IN_3D"; show: boolean }
  | { type: "SET_SHOW_FEATURE_EDGES"; show: boolean }
  | { type: "SET_MERIDIONAL_SLICE_THETA"; thetaDeg: number };

function applyNodeStatusesToWorkflow(
  wf: WorkflowGraph | null,
  statuses?: Record<string, { status: WorkflowNodeStatus; message: string }>
): WorkflowGraph | null {
  if (!wf || !statuses) return wf;
  let changed = false;
  const nodes = wf.nodes.map((n) => {
    const st = statuses[n.id];
    if (!st) return n;
    if (n.data.status === st.status && n.data.statusMessage === st.message) return n;
    changed = true;
    return {
      ...n,
      data: {
        ...n.data,
        status: st.status,
        statusMessage: st.message
      }
    };
  });
  return changed ? { ...wf, nodes } : wf;
}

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
        const current = blocks.find((b) => b.index === nextBlockIdx);
        const first3d = blocks.find((b) => b.dim === 3);
        if (!current) {
          nextBlockIdx = first3d ? first3d.index : blocks[0].index;
        }
      } else {
        nextBlockIdx = 1;
      }
      let nextStageStateByTab = state.stageStateByTab;
      let stageChanged = false;
      const stageCopy: typeof state.stageStateByTab = { ...state.stageStateByTab };
      for (const [tid, st] of Object.entries(stageCopy)) {
        if (st && st.node_kind === "deform_mesh") {
          stageCopy[tid] = {
            ...st,
            ...(p.preview_idwarp !== undefined ? { preview_idwarp: p.preview_idwarp } : {}),
            ...(p.volume_stale !== undefined ? { volume_stale: p.volume_stale } : {}),
            last_quality: p.last_quality,
            constraints_stale: p.constraints_stale ?? false,
            any_violated: p.any_violated
          };
          stageChanged = true;
        }
      }
      if (stageChanged) nextStageStateByTab = stageCopy;
      const nextSolvedRev =
        p.last_quality === null || p.volume_stale === true ? null : state.solvedVolumeRevision;
      return {
        ...state,
        app: p,
        stageStateByTab: nextStageStateByTab,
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
        negativeCells: p.last_quality ? state.negativeCells : null,
        solvedVolumeRevision: nextSolvedRev,
        lastVolumeStats: nextSolvedRev === null ? null : state.lastVolumeStats,
        workflow: applyNodeStatusesToWorkflow(
          p.workflow !== null && p.workflow !== undefined ? p.workflow : state.workflow,
          p.node_statuses
        ),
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
    case "RESET_SESSION_UI": {
      const keepTabs = action.preserveActiveTab === true;
      return {
        ...state,
        surface: null,
        liveCoords: {},
        liveCpCoords: [],
        obstacles: {},
        surfaceModes: {},
        selectedPatches: [],
        selectedCpIndices: [],
        hiddenKeys: {},
        alphaHistory: [],
        lastPick: null,
        stressSamples: [],
        selection: { kind: "none" },
        activeFfdBlockIndex: 1,
        liveBlockCpCoords: [],
        constraintsStale: false,
        slice: { ...state.slice, data: null },
        openTabs: keepTabs ? state.openTabs : [DEFAULT_WORKFLOW_TAB],
        activeTabId: keepTabs ? state.activeTabId : "workflow",
        tabViewStates: keepTabs ? state.tabViewStates : {},
        activePatchSelection: null,
        measurePoints: [],
        soloActiveFfd: false,
        workflowPast: [],
        workflowFuture: [],
        periodicGhostPreview: null,
        negativeCells: null,
        showNegativeCells: true,
        deformRevision: 0,
        solvedVolumeRevision: null,
        lastVolumeStats: null,
        stageStateByTab: {},
        stageSurfaceByTab: {}
      };
    }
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
      const nextApp =
        state.app && header.volume_stale !== undefined
          ? { ...state.app, volume_stale: header.volume_stale }
          : state.app;
      let nextStageStateByTab = state.stageStateByTab;
      if (header.volume_stale !== undefined) {
        let changed = false;
        const copy: typeof state.stageStateByTab = { ...state.stageStateByTab };
        for (const [tid, st] of Object.entries(copy)) {
          if (st && st.node_kind === "deform_mesh") {
            copy[tid] = { ...st, volume_stale: header.volume_stale };
            changed = true;
          }
        }
        if (changed) nextStageStateByTab = copy;
      }
      return {
        ...state,
        app: nextApp,
        stageStateByTab: nextStageStateByTab,
        liveCoords: nextCoords,
        liveCpCoords: header.cp_coords.length > 0 ? header.cp_coords : state.liveCpCoords,
        liveBlockCpCoords:
          header.cp_block_coords && header.cp_block_coords.length > 0
            ? header.cp_block_coords
            : state.liveBlockCpCoords,
        liveConstraints: keepExistingConstraints ? state.liveConstraints : header.constraints,
        anyViolated: keepExistingConstraints ? state.anyViolated : header.any_violated,
        constraintsStale: isStale,
        negativeCells: header.volume_stale ? null : state.negativeCells,
        solvedVolumeRevision: header.volume_stale ? null : state.solvedVolumeRevision,
        lastVolumeStats: header.volume_stale ? null : state.lastVolumeStats,
        alpha: [...header.alpha],
        evalMs: header.eval_ms,
        lastSeq: header.seq > 0 ? header.seq : state.lastSeq
      };
    }
    case "SET_ALPHA_LOCAL": {
      const alphaHistory = action.pushHistory
        ? [...state.alphaHistory.slice(-24), [...state.alpha]]
        : state.alphaHistory;
      return {
        ...state,
        alpha: [...action.alpha],
        alphaHistory,
        deformRevision: state.deformRevision + 1
      };
    }
    case "UNDO_ALPHA": {
      if (state.alphaHistory.length === 0) return state;
      const prev = state.alphaHistory[state.alphaHistory.length - 1];
      return {
        ...state,
        alpha: [...prev],
        alphaHistory: state.alphaHistory.slice(0, -1),
        deformRevision: state.deformRevision + 1
      };
    }
    case "BUMP_DEFORM_REVISION":
      return { ...state, deformRevision: state.deformRevision + 1 };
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
    case "SET_PROJECTION_MODE":
      return { ...state, projectionMode: action.mode };
    case "SET_SHOW_GRID":
      return { ...state, showGrid: action.show };
    case "SET_SHOW_AXES":
      return { ...state, showAxes: action.show };
    case "SET_SURFACE_COLOR_MODE":
      return { ...state, surfaceColorMode: action.mode };
    case "SET_SELECTED_CP_INDICES": {
      const nextIndices = [...action.indices];
      let nextSelection = state.selection;
      if (state.selection.kind === "cp") {
        if (nextIndices.length === 0) {
          nextSelection = { kind: "none" };
        } else if (!nextIndices.includes(state.selection.index)) {
          nextSelection = { kind: "cp", index: nextIndices[nextIndices.length - 1] };
        }
      }
      return { ...state, selectedCpIndices: nextIndices, selection: nextSelection };
    }
    case "SET_GIZMO_TRANSFORM_MODE":
      return { ...state, gizmoTransformMode: action.mode };
    case "FIT_CAMERA":
      return { ...state, cameraFitKey: state.cameraFitKey + 1 };
    case "SET_FFD_EDIT_MODE":
      return { ...state, ffdEditMode: action.mode };
    case "SET_ACTIVE_FFD_BLOCK":
      return { ...state, activeFfdBlockIndex: action.index, selectedCpIndices: [] };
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
    case "SET_SELECTED_PATCHES": {
      if (action.additive) {
        const merged = [...state.selectedPatches];
        for (const p of action.patches) {
          if (!merged.some((m) => m.zoneIndex === p.zoneIndex && m.name === p.name)) {
            merged.push(p);
          }
        }
        return { ...state, selectedPatches: merged };
      }
      return { ...state, selectedPatches: [...action.patches] };
    }
    case "TOGGLE_SELECTED_PATCH": {
      const exists = state.selectedPatches.some(
        (m) => m.zoneIndex === action.patch.zoneIndex && m.name === action.patch.name
      );
      const next = exists
        ? state.selectedPatches.filter(
            (m) => !(m.zoneIndex === action.patch.zoneIndex && m.name === action.patch.name)
          )
        : [...state.selectedPatches, action.patch];
      return { ...state, selectedPatches: next };
    }
    case "CLEAR_LIVE_COORDS":
      return { ...state, liveCoords: {} };
    case "SET_NEGATIVE_CELLS":
      return { ...state, negativeCells: action.cells };
    case "SET_SHOW_NEGATIVE_CELLS":
      return { ...state, showNegativeCells: action.show };
    case "SET_MAX_NEGATIVE_CELLS":
      return { ...state, maxNegativeCells: Math.max(0, Math.round(action.maxCells)) };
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
    case "SET_QUALITY": {
      if (!state.app) return state;
      // Ignore stale in-flight volume results if newer deformation edits occurred.
      if (action.revision !== undefined && action.revision !== state.deformRevision) {
        return state;
      }
      const nextSolvedRev = action.revision ?? state.deformRevision;
      let nextStageStateByTab = state.stageStateByTab;
      let changed = false;
      const copy: typeof state.stageStateByTab = { ...state.stageStateByTab };
      for (const [tid, st] of Object.entries(copy)) {
        if (st && st.node_kind === "deform_mesh") {
          copy[tid] = { ...st, last_quality: action.quality, volume_stale: false };
          changed = true;
        }
      }
      if (changed) nextStageStateByTab = copy;
      return {
        ...state,
        app: { ...state.app, last_quality: action.quality, volume_stale: false },
        stageStateByTab: nextStageStateByTab,
        solvedVolumeRevision: nextSolvedRev,
        lastVolumeStats: action.stats !== undefined ? action.stats : state.lastVolumeStats
      };
    }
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
    case "PUSH_WORKFLOW_HISTORY": {
      const nextPast = [
        ...state.workflowPast.slice(-(MAX_WORKFLOW_HISTORY - 1)),
        cloneWorkflow(action.workflow)
      ];
      return { ...state, workflowPast: nextPast, workflowFuture: [] };
    }
    case "UNDO_WORKFLOW": {
      if (state.workflowPast.length === 0) return state;
      const prev = state.workflowPast[state.workflowPast.length - 1];
      const nextPast = state.workflowPast.slice(0, -1);
      const nextFuture = state.workflow
        ? [...state.workflowFuture.slice(-(MAX_WORKFLOW_HISTORY - 1)), cloneWorkflow(state.workflow)]
        : state.workflowFuture;
      return {
        ...state,
        workflow: cloneWorkflow(prev),
        workflowPast: nextPast,
        workflowFuture: nextFuture
      };
    }
    case "REDO_WORKFLOW": {
      if (state.workflowFuture.length === 0) return state;
      const next = state.workflowFuture[state.workflowFuture.length - 1];
      const nextFuture = state.workflowFuture.slice(0, -1);
      const nextPast = state.workflow
        ? [...state.workflowPast.slice(-(MAX_WORKFLOW_HISTORY - 1)), cloneWorkflow(state.workflow)]
        : state.workflowPast;
      return {
        ...state,
        workflow: cloneWorkflow(next),
        workflowPast: nextPast,
        workflowFuture: nextFuture
      };
    }
    case "OPEN_OR_FOCUS_TAB":
      return openOrFocusTab(state, action.tab);
    case "CLOSE_TAB":
      return closeTab(state, action.tabId);
    case "REORDER_TABS":
      return { ...state, openTabs: reorderTabs(state.openTabs, action.fromIndex, action.toIndex) };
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
    case "SET_PERIODIC_GHOST":
      return { ...state, periodicGhostPreview: action.preview };
    case "SET_NODE_STATUSES":
      return {
        ...state,
        app: state.app ? { ...state.app, node_statuses: action.nodeStatuses } : state.app,
        workflow: applyNodeStatusesToWorkflow(state.workflow, action.nodeStatuses)
      };
    case "OPTIMISTIC_STAGE_FFD_CPS": {
      const stage = state.stageStateByTab[action.tabId];
      if (!stage?.ffd_blocks) return state;
      let changed = false;
      const nextBlocks = stage.ffd_blocks.map((b) => {
        if (b.index !== action.blockIndex) return b;
        const next0 = b.cp_coords0.map((p) => [...p]);
        const nextC = b.cp_coords.map((p) => [...p]);
        for (const u of action.updates) {
          const i0 = u.cp_index - 1;
          if (i0 >= 0 && i0 < next0.length) {
            next0[i0] = [...u.position];
            changed = true;
          }
          if (i0 >= 0 && i0 < nextC.length) {
            nextC[i0] = [...u.position];
          }
        }
        return { ...b, cp_coords0: next0, cp_coords: nextC };
      });
      if (!changed) return state;
      const first3d = nextBlocks.find((b) => b.dim === 3);
      const nextFfd =
        stage.ffd && first3d
          ? {
              ...stage.ffd,
              cp_coords0: first3d.cp_coords0.map((p) => [...p] as Vec3),
              cp_coords: first3d.cp_coords.map((p) => [...p] as Vec3)
            }
          : stage.ffd;
      return {
        ...state,
        stageStateByTab: {
          ...state.stageStateByTab,
          [action.tabId]: {
            ...stage,
            ffd_blocks: nextBlocks,
            ffd: nextFfd
          }
        }
      };
    }
    case "OPTIMISTIC_DEFORM_CPS": {
      const blocks = state.app?.ffd_blocks;
      const bArrayIdx = action.blockIndex - 1;
      if (bArrayIdx < 0) return state;
      const nextBlockCoords = state.liveBlockCpCoords.map((arr) => arr.map((p) => [...p]));
      if (!nextBlockCoords[bArrayIdx]) {
        const src = blocks?.find((b) => b.index === action.blockIndex);
        if (!src) return state;
        nextBlockCoords[bArrayIdx] = src.cp_coords.map((p) => [...p]);
      }
      const target = nextBlockCoords[bArrayIdx];
      let changed = false;
      for (const u of action.updates) {
        const i0 = u.cp_index - 1;
        if (i0 >= 0 && i0 < target.length) {
          target[i0] = [...u.position];
          changed = true;
        }
      }
      if (!changed) return state;
      const first3d = blocks?.find((b) => b.dim === 3);
      const nextLiveCpCoords =
        first3d && first3d.index === action.blockIndex
          ? target.map((p) => [p[0] ?? 0, p[1] ?? 0, p[2] ?? 0] as Vec3)
          : state.liveCpCoords;
      return {
        ...state,
        liveBlockCpCoords: nextBlockCoords,
        liveCpCoords: nextLiveCpCoords,
        deformRevision: state.deformRevision + 1
      };
    }
    case "SET_TAB_STAGE_STATE":
      return {
        ...state,
        app:
          state.app && action.payload.node_statuses
            ? { ...state.app, node_statuses: action.payload.node_statuses }
            : state.app,
        workflow: applyNodeStatusesToWorkflow(state.workflow, action.payload.node_statuses),
        stageStateByTab: { ...state.stageStateByTab, [action.tabId]: action.payload }
      };
    case "SET_TAB_STAGE_SURFACE": {
      const nextMap = { ...state.stageSurfaceByTab };
      if (action.surface === null) {
        delete nextMap[action.tabId];
      } else {
        nextMap[action.tabId] = action.surface;
      }
      return {
        ...state,
        stageSurfaceByTab: nextMap,
        cameraFitKey: action.fitCamera ? state.cameraFitKey + 1 : state.cameraFitKey
      };
    }
    case "CLEAR_ALL_TAB_STAGES":
      return { ...state, stageStateByTab: {}, stageSurfaceByTab: {} };
    case "SET_SELECTION_BOX_MODE":
      return { ...state, selectionBoxMode: action.mode };
    case "SET_SHOW_2D_FFD_IN_3D":
      return { ...state, show2dFfdIn3d: action.show };
    case "SET_SHOW_FEATURE_EDGES":
      return { ...state, showFeatureEdges: action.show };
    case "SET_MERIDIONAL_SLICE_THETA":
      return { ...state, meridionalSliceThetaDeg: action.thetaDeg };
    default:
      return state;
  }
}

function cloneWorkflow(wf: WorkflowGraph): WorkflowGraph {
  return {
    version: wf.version,
    edge_style: wf.edge_style,
    nodes: wf.nodes.map((n) => ({
      ...n,
      position: { x: n.position.x, y: n.position.y },
      data: { ...n.data }
    })),
    edges: wf.edges.map((e) => ({
      ...e,
      data: e.data ? { ...e.data } : undefined
    })),
    ...(wf.patch_groups
      ? {
          patch_groups: wf.patch_groups.map((g) => ({
            ...g,
            patches: [...g.patches]
          }))
        }
      : {}),
    ...(wf.flowpath_hub_patches ? { flowpath_hub_patches: [...wf.flowpath_hub_patches] } : {}),
    ...(wf.flowpath_shroud_patches ? { flowpath_shroud_patches: [...wf.flowpath_shroud_patches] } : {})
  };
}

export function reorderTabs(tabs: EditorTab[], fromIndex: number, toIndex: number): EditorTab[] {
  if (
    fromIndex <= 0 ||
    toIndex <= 0 ||
    fromIndex >= tabs.length ||
    toIndex >= tabs.length ||
    fromIndex === toIndex
  ) {
    return tabs;
  }
  const next = [...tabs];
  const [moved] = next.splice(fromIndex, 1);
  next.splice(toIndex, 0, moved);
  return next;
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
  const nextStageStates = { ...state.stageStateByTab };
  const nextStageSurfaces = { ...state.stageSurfaceByTab };
  delete nextStageStates[tabId];
  delete nextStageSurfaces[tabId];
  return {
    ...state,
    openTabs: finalTabs,
    activeTabId: nextActive,
    stageStateByTab: nextStageStates,
    stageSurfaceByTab: nextStageSurfaces
  };
}

/**
 * Formats a patch label with a subtle zone disambiguation tag ONLY when
 * the same patch name exists in two or more zones.
 */
export function formatPatchDisplayName(
  zoneName: string,
  patchName: string,
  allZones: ZoneInfo[]
): { name: string; zoneTag?: string } {
  let count = 0;
  for (const z of allZones) {
    if (z.patches.some((p) => p.name === patchName)) {
      count += 1;
      if (count >= 2) break;
    }
  }
  return count >= 2 ? { name: patchName, zoneTag: zoneName } : { name: patchName };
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
