import { useCallback, useEffect, useId, useMemo, useReducer, useRef, useState } from "react";
import {
  Button,
  Dialog,
  DialogActions,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle,
  FluentProvider,
  Input,
  Label,
  Toast,
  ToastBody,
  ToastTitle,
  Toaster,
  useToastController
} from "@fluentui/react-components";
import {
  ArrowSync16Regular,
  Dismiss12Regular,
  Flow16Regular,
  FolderOpen16Regular
} from "@fluentui/react-icons";
import { api, DeformSocketClient } from "./api/client";
import type {
  AppStatePayload,
  EditorTab,
  PeriodicityInfo,
  SelectedPatchRef,
  TabCameraState,
  Vec3,
  ViewportContextTarget,
  VisibilityMode,
  WorkflowEdge,
  WorkflowGraph,
  WorkflowNode,
  WorkflowNodeStatus,
  ZoneClearanceInfo
} from "./api/types";
import { ContextMenu, type ContextMenuState } from "./components/ContextMenu";
import { MenuBar } from "./components/MenuBar";
import { ReplayStepperBar } from "./components/ReplayStepperBar";
import { StressPanel } from "./components/StressPanel";
import { CoordinateSystemEditor } from "./components/editors/CoordinateSystemEditor";
import { Define2DFfdEditor } from "./components/editors/Define2DFfdEditor";
import { Define3DFfdEditor } from "./components/editors/Define3DFfdEditor";
import { DefineConstraintsEditor } from "./components/editors/DefineConstraintsEditor";
import { DefineDesignVariablesEditor } from "./components/editors/DefineDesignVariablesEditor";
import { DefineReferenceEditor } from "./components/editors/DefineReferenceEditor";
import { DeformMeshEditor } from "./components/editors/DeformMeshEditor";
import { ImportMeshEditor } from "./components/editors/ImportMeshEditor";
import { MeshAssemblyEditor } from "./components/editors/MeshAssemblyEditor";
import { MeshTransformEditor } from "./components/editors/MeshTransformEditor";
import { PatchRenameEditor } from "./components/editors/PatchRenameEditor";
import { BoundaryConditionsEditor } from "./components/editors/BoundaryConditionsEditor";
import { SurfaceProjectionEditor } from "./components/editors/SurfaceProjectionEditor";
import { JournalPlayer } from "./journal/journalPlayer";
import { JournalRecorder, serializeJournalScript } from "./journal/journalRecorder";
import {
  INITIAL_REPLAY_STATE,
  type JournalMethodName,
  type JournalStepMeta,
  type ReplaySpeed,
  type ReplayState
} from "./journal/journalTypes";
import { guiReducer, initialStoreState } from "./state/store";
import { cadDarkTheme, cadLightTheme } from "./theme/cadTheme";
import { WorkflowCanvas } from "./workflow/WorkflowCanvas";
import { NODE_CATALOG_BY_KIND } from "./workflow/nodeCatalog";

type PathModalMode =
  | null
  | "load"
  | "save"
  | "export"
  | "save_state"
  | "load_state"
  | "save_script"
  | "load_script";

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

const EMPTY_WORKFLOW: WorkflowGraph = {
  version: 1,
  edge_style: "bezier",
  nodes: [],
  edges: []
};

export function App() {
  const [state, dispatch] = useReducer(guiReducer, initialStoreState);
  const wsRef = useRef<DeformSocketClient | null>(null);
  const toastTimerRef = useRef<number | null>(null);
  const workflowSaveTimerRef = useRef<number | null>(null);
  const pendingWorkflowRef = useRef<WorkflowGraph | null>(null);
  const tabElRefs = useRef<Record<string, HTMLDivElement | null>>({});
  const toasterId = useId();
  const { dispatchToast } = useToastController(toasterId);

  const [pathModal, setPathModal] = useState<PathModalMode>(null);
  const [modalPath, setModalPath] = useState("");
  const [pathPickerNote, setPathPickerNote] = useState<string | null>(null);
  const [contextMenu, setContextMenu] = useState<ContextMenuState | null>(null);
  const [dragTabIdx, setDragTabIdx] = useState<number | null>(null);
  const [dropTabIdx, setDropTabIdx] = useState<number | null>(null);
  const [busy, setBusy] = useState(false);
  const [updatingAll, setUpdatingAll] = useState(false);
  const [stressRunning, setStressRunning] = useState(false);
  const prevWsStatusRef = useRef(state.wsStatus);
  const ffdSaveChainRef = useRef<Promise<void>>(Promise.resolve());
  const ffdSaveSeqRef = useRef(0);
  const previewTimerRef = useRef<number | null>(null);
  const workflowViewportRef = useRef<{ x: number; y: number; zoom: number } | null>(null);
  const deformRevisionRef = useRef(state.deformRevision);
  deformRevisionRef.current = state.deformRevision;

  // JS Journal Record & Step-by-Step Replay
  const recorderRef = useRef<JournalRecorder>(new JournalRecorder());
  const pendingScriptTextRef = useRef<string>("");
  const playerRef = useRef<JournalPlayer | null>(null);
  const [isRecording, setIsRecording] = useState(false);
  const [recordedCount, setRecordedCount] = useState(0);
  const [replayState, setReplayState] = useState<ReplayState>(INITIAL_REPLAY_STATE);

  useEffect(() => {
    const rec = recorderRef.current;
    return rec.subscribe(() => {
      setIsRecording(rec.isRecording());
      setRecordedCount(rec.getCount());
    });
  }, []);

  const notify = useCallback(
    (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => {
      dispatchToast(
        <Toast>
          <ToastTitle>{title}</ToastTitle>
          {body && <ToastBody>{body}</ToastBody>}
        </Toast>,
        { intent, timeout: intent === "error" ? 4500 : 2800 }
      );
    },
    [dispatchToast]
  );

  useEffect(() => {
    document.documentElement.dataset.theme = state.theme;
  }, [state.theme]);

  // Point #9: Disconnect-only notification (no permanent Connected badge)
  useEffect(() => {
    const prev = prevWsStatusRef.current;
    prevWsStatusRef.current = state.wsStatus;
    if (state.wsStatus === "disconnected" && prev !== "disconnected") {
      notify(
        "warning",
        "Backend Disconnected",
        "Live deformation stream lost. Attempting to reconnect..."
      );
    } else if (state.wsStatus === "connected" && prev === "disconnected") {
      notify("success", "Backend Reconnected", "Live stream restored.");
    }
  }, [state.wsStatus, notify]);

  const flashInfo = useCallback(
    (message: string) => {
      if (toastTimerRef.current !== null) {
        window.clearTimeout(toastTimerRef.current);
      }
      dispatch({ type: "SET_TOAST", message });
      toastTimerRef.current = window.setTimeout(() => {
        toastTimerRef.current = null;
        dispatch({ type: "SET_TOAST", message: null });
      }, 2800);
    },
    []
  );

  useEffect(() => {
    return () => {
      if (toastTimerRef.current !== null) window.clearTimeout(toastTimerRef.current);
      if (workflowSaveTimerRef.current !== null) window.clearTimeout(workflowSaveTimerRef.current);
      if (previewTimerRef.current !== null) window.clearTimeout(previewTimerRef.current);
    };
  }, []);

  const reportError = useCallback(
    (err: unknown) => {
      const msg = err instanceof Error ? err.message : String(err);
      dispatch({ type: "SET_ERROR", error: msg });
      notify("error", "Operation Failed", msg);
    },
    [notify]
  );

  const refreshBinaryAssets = useCallback(
    async (obstacleIndices: number[], fitCamera = false) => {
      dispatch({ type: "CLEAR_OBSTACLES" });
      const surface = await api.fetchSurfaceMesh();
      dispatch({ type: "SET_SURFACE", surface, fitCamera });
      try {
        const frame = await api.fetchDeformedFrame();
        dispatch({ type: "APPLY_MAG1", frame });
      } catch {
        // Keep baseline surface when no deformed frame is available yet.
      }
      for (const idx of obstacleIndices) {
        const obs = await api.fetchObstacleMesh(idx);
        dispatch({ type: "SET_OBSTACLE", index: idx, mesh: obs });
      }
    },
    []
  );

  const cancelPendingWorkflowSave = useCallback(() => {
    if (workflowSaveTimerRef.current !== null) {
      window.clearTimeout(workflowSaveTimerRef.current);
      workflowSaveTimerRef.current = null;
    }
    pendingWorkflowRef.current = null;
  }, []);

  const flushPendingWorkflowSave = useCallback(async () => {
    if (workflowSaveTimerRef.current !== null) {
      window.clearTimeout(workflowSaveTimerRef.current);
      workflowSaveTimerRef.current = null;
    }
    const pending = pendingWorkflowRef.current;
    pendingWorkflowRef.current = null;
    if (pending) {
      try {
        const res = await api.saveWorkflowState(pending);
        if (res.node_statuses) {
          dispatch({ type: "SET_NODE_STATUSES", nodeStatuses: res.node_statuses });
        }
      } catch {
        // Ignore transient persist error before next backend request.
      }
    }
  }, []);

  const syncWorkflowAfterLoad = useCallback(async (loadedWorkflow?: WorkflowGraph | null, hasZones = false) => {
    if (loadedWorkflow && Array.isArray(loadedWorkflow.nodes) && loadedWorkflow.nodes.length > 0) {
      dispatch({ type: "SET_WORKFLOW", workflow: loadedWorkflow });
      return;
    }
    if (hasZones) {
      try {
        const res = await api.workflowFromYaml();
        dispatch({ type: "SET_WORKFLOW", workflow: res.workflow });
        return;
      } catch {
        // Fall back to empty canvas if synthesis fails.
      }
    }
    dispatch({ type: "SET_WORKFLOW", workflow: EMPTY_WORKFLOW });
  }, []);

  const refreshAll = useCallback(async () => {
    cancelPendingWorkflowSave();
    try {
      const appState = await api.state();
      dispatch({ type: "SET_APP_STATE", payload: appState });
      await syncWorkflowAfterLoad(appState.workflow, appState.zones.length > 0);
      if (appState.zones.length > 0) {
        await refreshBinaryAssets(appState.obstacles.map((o) => o.index), true);
      }
    } catch (err) {
      reportError(err);
    }
  }, [cancelPendingWorkflowSave, refreshBinaryAssets, reportError, syncWorkflowAfterLoad]);

  useEffect(() => {
    const client = new DeformSocketClient({
      onFrame: (frame) => dispatch({ type: "APPLY_MAG1", frame }),
      onStatus: (status) => dispatch({ type: "SET_WS_STATUS", status }),
      onError: (msg) => reportError(msg)
    });
    wsRef.current = client;
    client.connect();
    void refreshAll();
    return () => {
      client.disconnect();
      wsRef.current = null;
    };
  }, [refreshAll, reportError]);

  const currentWorkflow: WorkflowGraph = state.workflow ?? EMPTY_WORKFLOW;
  const activeTab: EditorTab =
    state.openTabs.find((t) => t.id === state.activeTabId) ?? state.openTabs[0];

  const displayWorkflow: WorkflowGraph = useMemo(() => {
    const statuses = state.app?.node_statuses;
    if (!statuses) return currentWorkflow;
    let changed = false;
    const nodes = currentWorkflow.nodes.map((n) => {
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
    return changed ? { ...currentWorkflow, nodes } : currentWorkflow;
  }, [currentWorkflow, state.app?.node_statuses]);

  const recordStep = useCallback(
    (label: string, method: JournalMethodName, ...args: unknown[]) => {
      if (!recorderRef.current.isRecording()) return;
      const cam = state.tabViewStates[activeTab.id]?.camera;
      const meta: JournalStepMeta = {
        label,
        nodeId: activeTab.nodeId,
        camera: cam
      };
      recorderRef.current.record(meta, method, ...args);
    },
    [activeTab.id, activeTab.nodeId, state.tabViewStates]
  );

  const flushPendingFfdSaves = useCallback(async () => {
    await ffdSaveChainRef.current.catch(() => undefined);
  }, []);

  const loadNodeStage = useCallback(
    async (nodeId: string, fitCamera = false) => {
      const tabId = `node:${nodeId}`;
      try {
        await flushPendingFfdSaves();
        await flushPendingWorkflowSave();
        let nodeState = await api.fetchNodeState(nodeId);
        const shouldAutoUpdate =
          nodeState.node_status === "outdated" ||
          (nodeState.node_status !== "unconnected" &&
            nodeState.node_status !== "error" &&
            nodeState.node_kind !== "import_mesh" &&
            (!nodeState.zones || nodeState.zones.length === 0));
        if (shouldAutoUpdate) {
          try {
            nodeState = await api.updateNode(nodeId);
            if (nodeState.node_kind === "deform_mesh") {
              dispatch({ type: "SET_APP_STATE", payload: nodeState });
              if (nodeState.zones && nodeState.zones.length > 0) {
                try {
                  const fullSurface = await api.fetchSurfaceMesh();
                  dispatch({ type: "SET_SURFACE", surface: fullSurface, fitCamera });
                  try {
                    const frame = await api.fetchDeformedFrame();
                    dispatch({ type: "APPLY_MAG1", frame });
                  } catch {
                    // Ignore if no frame is available yet.
                  }
                } catch {
                  // Fall back to node surface below.
                }
              }
            }
          } catch (err) {
            reportError(err);
          }
        }
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId, payload: nodeState });
        if (nodeState.zones && nodeState.zones.length > 0) {
          try {
            const nodeSurface = await api.fetchNodeSurface(nodeId);
            dispatch({
              type: "SET_TAB_STAGE_SURFACE",
              tabId,
              surface: nodeSurface,
              fitCamera
            });
          } catch {
            dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: null });
          }
        } else {
          dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: null });
        }
      } catch {
        dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: null });
      }
    },
    [flushPendingFfdSaves, flushPendingWorkflowSave, reportError]
  );

  // Sync isolated stage snapshot whenever a node tab is opened or focused
  useEffect(() => {
    if (!activeTab.nodeId) return;
    void loadNodeStage(activeTab.nodeId, false);
  }, [activeTab.nodeId, loadNodeStage]);

  const scheduleWorkflowPersist = useCallback((next: WorkflowGraph) => {
    pendingWorkflowRef.current = next;
    if (workflowSaveTimerRef.current !== null) {
      window.clearTimeout(workflowSaveTimerRef.current);
    }
    workflowSaveTimerRef.current = window.setTimeout(() => {
      workflowSaveTimerRef.current = null;
      const toSave = pendingWorkflowRef.current;
      pendingWorkflowRef.current = null;
      if (toSave) {
        void api
          .saveWorkflowState(toSave)
          .then((res) => {
            if (res.node_statuses) {
              dispatch({ type: "SET_NODE_STATUSES", nodeStatuses: res.node_statuses });
            }
          })
          .catch(() => undefined);
      }
    }, 50);
  }, []);

  // Debounced persistence of workflow graph with Undo/Redo snapshot push
  const handleGraphChange = useCallback(
    (next: WorkflowGraph) => {
      dispatch({ type: "PUSH_WORKFLOW_HISTORY", workflow: currentWorkflow });
      dispatch({ type: "SET_WORKFLOW", workflow: next });
      if (state.app?.node_statuses) {
        const nextStatuses = { ...state.app.node_statuses };
        const liveIds = new Set(next.nodes.map((n) => n.id));
        for (const id of Object.keys(nextStatuses)) {
          if (!liveIds.has(id)) delete nextStatuses[id];
        }
        for (const n of next.nodes) {
          const prev = nextStatuses[n.id];
          if (!prev || prev.status !== n.data.status || prev.message !== n.data.statusMessage) {
            nextStatuses[n.id] = {
              status: n.data.status ?? "unconnected",
              message: n.data.statusMessage ?? ""
            };
          }
        }
        dispatch({ type: "SET_NODE_STATUSES", nodeStatuses: nextStatuses });
      }
      scheduleWorkflowPersist(next);
      // Skip recording pure node-position drags in the journal script.
      const prevSig = JSON.stringify({
        n: currentWorkflow.nodes
          .map((x) => `${x.id}:${x.type}:${x.data.label ?? ""}`)
          .sort(),
        e: currentWorkflow.edges
          .map((x) => `${x.source}->${x.target}:${x.sourceHandle ?? ""}:${x.targetHandle ?? ""}`)
          .sort()
      });
      const nextSig = JSON.stringify({
        n: next.nodes
          .map((x) => `${x.id}:${x.type}:${x.data.label ?? ""}`)
          .sort(),
        e: next.edges
          .map((x) => `${x.source}->${x.target}:${x.sourceHandle ?? ""}:${x.targetHandle ?? ""}`)
          .sort()
      });
      if (prevSig !== nextSig) {
        recordStep("Update workflow graph", "syncWorkflow", next.nodes, next.edges);
      }
    },
    [currentWorkflow, state.app?.node_statuses, scheduleWorkflowPersist, recordStep]
  );

  // Eager persistence for meridional flowpath hub/shroud patches in workflow state
  const handleFlowpathPatchesChange = useCallback(
    (hubPatches: string[], shroudPatches: string[]) => {
      const next: WorkflowGraph = {
        ...currentWorkflow,
        flowpath_hub_patches: hubPatches,
        flowpath_shroud_patches: shroudPatches
      };
      cancelPendingWorkflowSave();
      dispatch({ type: "SET_WORKFLOW", workflow: next });
      void api.saveWorkflowState(next).catch((err) => reportError(err));
    },
    [currentWorkflow, cancelPendingWorkflowSave, reportError]
  );

  const handleNodeDeleted = useCallback(
    (node: WorkflowNode) => {
      dispatch({ type: "CLOSE_TAB", tabId: `node:${node.id}` });
      const remaining = currentWorkflow.nodes.filter((n) => n.id !== node.id);
      const targetDim =
        node.type === "define_2d_ffd" && !remaining.some((n) => n.type === "define_2d_ffd")
          ? 2
          : node.type === "define_3d_ffd" && !remaining.some((n) => n.type === "define_3d_ffd")
            ? 3
            : null;
      if (targetDim !== null) {
        const blockNamesToDelete = (state.app?.ffd_blocks ?? [])
          .filter((b) => b.dim === targetDim)
          .sort((a, b) => b.index - a.index)
          .map((b) => b.name);
        if (blockNamesToDelete.length > 0) {
          void (async () => {
            let latest = state.app;
            const blockedNames: string[] = [];
            for (const blkName of blockNamesToDelete) {
              const liveBlk = (latest?.ffd_blocks ?? []).find((b) => b.name === blkName);
              if (!liveBlk) continue;
              try {
                latest = await api.ffdAction({
                  action: "delete_block",
                  block_index: liveBlk.index,
                  cascade: false
                });
              } catch {
                blockedNames.push(blkName);
              }
            }
            if (latest) {
              dispatch({ type: "SET_APP_STATE", payload: latest });
            }
            if (blockedNames.length > 0) {
              notify(
                "warning",
                "Parent FFD Block Retained",
                `Kept ${blockedNames.join(", ")} because downstream child blocks still reference it.`
              );
            }
          })();
        }
      }
    },
    [currentWorkflow.nodes, state.app, notify]
  );

  const isWorkflowTab = activeTab.kind === "workflow";
  const activeTabStage = state.stageStateByTab[activeTab.id];
  const canUndo = isWorkflowTab
    ? state.workflowPast.length > 0
    : Boolean(activeTabStage?.can_undo ?? state.app?.can_undo);
  const canRedo = isWorkflowTab
    ? state.workflowFuture.length > 0
    : Boolean(activeTabStage?.can_redo ?? state.app?.can_redo);

  const handleUndo = useCallback(async () => {
    if (isWorkflowTab) {
      if (state.workflowPast.length === 0) return;
      const target = state.workflowPast[state.workflowPast.length - 1];
      dispatch({ type: "UNDO_WORKFLOW" });
      scheduleWorkflowPersist(target);
      return;
    }
    if (!canUndo || busy) return;
    await flushPendingWorkflowSave();
    setBusy(true);
    try {
      const targetNodeId = activeTab.nodeId;
      const next = await api.undo(targetNodeId);
      if (targetNodeId && next.node_id) {
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId: activeTab.id, payload: next });
        if (next.zones.length > 0 && activeTab.kind !== "deform_mesh") {
          const mag2 = await api.fetchNodeSurface(targetNodeId);
          dispatch({
            type: "SET_TAB_STAGE_SURFACE",
            tabId: activeTab.id,
            surface: mag2,
            fitCamera: false
          });
        }
      } else {
        dispatch({ type: "SET_APP_STATE", payload: next });
        if (next.zones.length > 0) {
          await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
        }
      }
      flashInfo("Undid last action.");
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  }, [
    isWorkflowTab,
    activeTab.id,
    activeTab.nodeId,
    activeTab.kind,
    state.workflowPast,
    canUndo,
    busy,
    scheduleWorkflowPersist,
    flushPendingWorkflowSave,
    refreshBinaryAssets,
    flashInfo,
    reportError
  ]);

  const handleRedo = useCallback(async () => {
    if (isWorkflowTab) {
      if (state.workflowFuture.length === 0) return;
      const target = state.workflowFuture[0];
      dispatch({ type: "REDO_WORKFLOW" });
      scheduleWorkflowPersist(target);
      return;
    }
    if (!canRedo || busy) return;
    await flushPendingWorkflowSave();
    setBusy(true);
    try {
      const targetNodeId = activeTab.nodeId;
      const next = await api.redo(targetNodeId);
      if (targetNodeId && next.node_id) {
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId: activeTab.id, payload: next });
        if (next.zones.length > 0 && activeTab.kind !== "deform_mesh") {
          const mag2 = await api.fetchNodeSurface(targetNodeId);
          dispatch({
            type: "SET_TAB_STAGE_SURFACE",
            tabId: activeTab.id,
            surface: mag2,
            fitCamera: false
          });
        }
      } else {
        dispatch({ type: "SET_APP_STATE", payload: next });
        if (next.zones.length > 0) {
          await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
        }
      }
      flashInfo("Redid action.");
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  }, [
    isWorkflowTab,
    activeTab.id,
    activeTab.nodeId,
    activeTab.kind,
    state.workflowFuture,
    canRedo,
    busy,
    scheduleWorkflowPersist,
    flushPendingWorkflowSave,
    refreshBinaryAssets,
    flashInfo,
    reportError
  ]);

  // Global Cmd/Ctrl+Z, Cmd/Ctrl+Shift+Z, Ctrl+Y shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey) || e.altKey) return;
      const el = document.activeElement as HTMLElement | null;
      const tag = el?.tagName;
      if (
        tag === "INPUT" ||
        tag === "TEXTAREA" ||
        tag === "SELECT" ||
        el?.isContentEditable
      ) {
        return;
      }
      const key = e.key.toLowerCase();
      if (key === "z" && !e.shiftKey) {
        e.preventDefault();
        void handleUndo();
      } else if ((key === "z" && e.shiftKey) || (key === "y" && !e.metaKey)) {
        e.preventDefault();
        void handleRedo();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [handleUndo, handleRedo]);

  const handleValidateGraph = useCallback(async () => {
    try {
      const res = await api.compileWorkflow(currentWorkflow, true);
      const updatedNodes = currentWorkflow.nodes.map((n) => {
        const st = res.node_status[n.id];
        if (!st) return n;
        return {
          ...n,
          data: {
            ...n.data,
            status: st.status,
            statusMessage: st.message
          }
        };
      });
      dispatch({
        type: "SET_WORKFLOW",
        workflow: { ...currentWorkflow, nodes: updatedNodes }
      });
      if (res.valid) {
        notify("success", "Workflow Valid", "DAG topology and ports passed validation.");
      } else {
        notify("warning", "Workflow Issues Found", res.errors.slice(0, 3).join(" | "));
      }
    } catch (err) {
      reportError(err);
    }
  }, [currentWorkflow, notify, reportError]);

  const handleUpdateNode = useCallback(
    async (nodeId: string, label?: string) => {
      await flushPendingFfdSaves();
      await flushPendingWorkflowSave();
      setBusy(true);
      try {
        const nodeState = await api.updateNode(nodeId);
        const tabId = `node:${nodeId}`;
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId, payload: nodeState });
        if (nodeState.zones.length > 0) {
          try {
            const nodeSurface = await api.fetchNodeSurface(nodeId);
            dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: nodeSurface });
          } catch {
            // Keep existing surface if node has no standalone geometry.
          }
        }
        const globalState = await api.state();
        dispatch({ type: "SET_APP_STATE", payload: globalState });
        if (globalState.zones.length > 0) {
          await refreshBinaryAssets(globalState.obstacles.map((o) => o.index), false);
        }
        recordStep(`Update node ${label ?? nodeId}`, "updateNode", nodeId);
        if (nodeState.node_status === "error") {
          notify(
            "error",
            `${label ?? nodeId} Failed`,
            nodeState.status_message || "Stage update failed."
          );
        } else {
          flashInfo(`Updated ${label ?? nodeId}.`);
        }
      } catch (err) {
        reportError(err);
      } finally {
        setBusy(false);
      }
    },
    [flushPendingFfdSaves, flushPendingWorkflowSave, refreshBinaryAssets, recordStep, notify, flashInfo, reportError]
  );

  const handleResetNode = useCallback(
    async (nodeId: string, label?: string) => {
      await flushPendingFfdSaves();
      await flushPendingWorkflowSave();
      setBusy(true);
      try {
        const nodeState = await api.resetNode(nodeId);
        const tabId = `node:${nodeId}`;
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId, payload: nodeState });
        if (nodeState.zones.length > 0) {
          try {
            const nodeSurface = await api.fetchNodeSurface(nodeId);
            dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: nodeSurface });
          } catch {
            // Ignore missing surface.
          }
        } else {
          dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: null });
        }
        const globalState = await api.state();
        dispatch({ type: "SET_APP_STATE", payload: globalState });
        recordStep(`Reset node ${label ?? nodeId}`, "resetNode", nodeId);
        flashInfo(`Reset ${label ?? nodeId}.`);
      } catch (err) {
        reportError(err);
      } finally {
        setBusy(false);
      }
    },
    [flushPendingFfdSaves, flushPendingWorkflowSave, recordStep, flashInfo, reportError]
  );

  const handleUpdateAllNodes = useCallback(async () => {
    await flushPendingFfdSaves();
    await flushPendingWorkflowSave();
    setUpdatingAll(true);
    setBusy(true);
    try {
      const next = await api.updateAllNodes();
      dispatch({ type: "CLEAR_ALL_TAB_STAGES" });
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (next.zones.length > 0) {
        await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
      }
      if (activeTab.nodeId) {
        await loadNodeStage(activeTab.nodeId, false);
      }
      const failedEntries = Object.entries(next.node_statuses ?? {}).filter(
        ([, v]) => v.status === "error"
      );
      recordStep("Update project DAG", "updateAllNodes");
      if (failedEntries.length > 0) {
        const [firstId, firstInfo] = failedEntries[0];
        const firstLabel =
          displayWorkflow.nodes.find((n) => n.id === firstId)?.data.label ?? firstId;
        const extra = failedEntries.length > 1 ? ` (+${failedEntries.length - 1} more)` : "";
        notify(
          "error",
          `Project Update Failed (${failedEntries.length})`,
          `${firstLabel}: ${firstInfo.message || "Stage error."}${extra}`
        );
      } else {
        notify("success", "Project Updated", "All workflow stages are up to date.");
      }
    } catch (err) {
      reportError(err);
    } finally {
      setUpdatingAll(false);
      setBusy(false);
    }
  }, [
    flushPendingFfdSaves,
    flushPendingWorkflowSave,
    refreshBinaryAssets,
    activeTab.nodeId,
    loadNodeStage,
    displayWorkflow.nodes,
    recordStep,
    notify,
    reportError
  ]);

  const handleOpenNode = useCallback(
    (node: WorkflowNode) => {
      const spec = NODE_CATALOG_BY_KIND[node.type];
      const tab: EditorTab = {
        id: `node:${node.id}`,
        kind: node.type,
        title: node.data.label || spec?.title || node.type,
        nodeId: node.id
      };
      dispatch({ type: "OPEN_OR_FOCUS_TAB", tab });
      if (node.type === "patch_rename" || node.type === "import_mesh" || node.type === "mesh_assembly") {
        dispatch({ type: "SET_TOOL_MODE", mode: "orbit" });
      } else if (node.type === "define_2d_ffd" || node.type === "define_3d_ffd") {
        dispatch({ type: "SET_SELECTION", selection: { kind: "ffd" } });
      }
      if (recorderRef.current.isRecording()) {
        recorderRef.current.record(
          { label: `Open ${tab.title}`, nodeId: node.id },
          "openNode",
          node.id
        );
      }
    },
    []
  );

  const allPatchKeys = useCallback((): string[] => {
    if (!state.app) return [];
    const keys: string[] = [];
    for (const z of state.app.zones) {
      for (const p of z.patches) {
        keys.push(`patch:${z.zone_index}:${p.name}`);
      }
    }
    return keys;
  }, [state.app]);

  const showAllSurfaces = useCallback(
    (mode: VisibilityMode = "solid") => {
      dispatch({ type: "SET_GLOBAL_SURFACE_MODE", mode });
    },
    []
  );

  const cancelDeferredPreview = useCallback(() => {
    if (previewTimerRef.current !== null) {
      window.clearTimeout(previewTimerRef.current);
      previewTimerRef.current = null;
    }
  }, []);

  const scheduleDeferredPreview = useCallback(() => {
    cancelDeferredPreview();
    if (!state.app?.preview_idwarp && (state.app?.constraints.length ?? 0) === 0) return;
    previewTimerRef.current = window.setTimeout(() => {
      previewTimerRef.current = null;
      wsRef.current?.sendEvalPreview();
    }, 120);
  }, [cancelDeferredPreview, state.app?.preview_idwarp, state.app?.constraints.length]);

  // Fast WS deformation channel: skip heavy :free IDWarp preview mid-drag, defer slightly on release.
  const handleAlphaChange = useCallback(
    (nextAlpha: number[]) => {
      cancelDeferredPreview();
      dispatch({ type: "SET_ALPHA_LOCAL", alpha: nextAlpha, pushHistory: true });
      wsRef.current?.sendAlpha(nextAlpha, state.liveConstraintsEnabled, false);
    },
    [cancelDeferredPreview, state.liveConstraintsEnabled]
  );

  const handleAlphaCommit = useCallback(
    (nextAlpha: number[]) => {
      cancelDeferredPreview();
      wsRef.current?.sendAlpha(nextAlpha, false, false);
      scheduleDeferredPreview();
      if (recorderRef.current.isRecording() && nextAlpha.length > 0) {
        for (let i = 0; i < nextAlpha.length; i += 1) {
          recordStep(`Set design variable #${i + 1}`, "setAlpha", i + 1, nextAlpha[i]);
        }
      }
    },
    [cancelDeferredPreview, scheduleDeferredPreview, recordStep]
  );

  const handleCpDelta = useCallback(
    (idx1Based: number, delta: Vec3) => {
      cancelDeferredPreview();
      dispatch({ type: "BUMP_DEFORM_REVISION" });
      wsRef.current?.sendCpDelta(
        idx1Based,
        delta,
        state.liveConstraintsEnabled,
        state.activeFfdBlockIndex,
        false
      );
    },
    [cancelDeferredPreview, state.liveConstraintsEnabled, state.activeFfdBlockIndex]
  );

  const handleCpDragEnd = useCallback(
    (idx1Based: number, delta: Vec3) => {
      cancelDeferredPreview();
      const blk = state.app?.ffd_blocks?.find((b) => b.index === state.activeFfdBlockIndex);
      const base = blk?.cp_coords0[idx1Based - 1];
      if (base) {
        dispatch({
          type: "OPTIMISTIC_DEFORM_CPS",
          blockIndex: state.activeFfdBlockIndex,
          updates: [
            {
              cp_index: idx1Based,
              position: [
                (base[0] ?? 0) + delta[0],
                (base[1] ?? 0) + delta[1],
                (base[2] ?? 0) + delta[2]
              ]
            }
          ]
        });
      }
      wsRef.current?.sendCpDelta(idx1Based, delta, false, state.activeFfdBlockIndex, false, {
        space: "world",
        commit: true
      });
      scheduleDeferredPreview();
      recordStep(
        `Deform CP #${idx1Based}`,
        "setCpDelta",
        state.activeFfdBlockIndex,
        idx1Based,
        delta
      );
    },
    [
      cancelDeferredPreview,
      scheduleDeferredPreview,
      recordStep,
      state.app?.ffd_blocks,
      state.activeFfdBlockIndex
    ]
  );

  const handleCpsBatchDelta = useCallback(
    (updates: Array<{ cp_index: number; delta: Vec3 }>) => {
      cancelDeferredPreview();
      dispatch({ type: "BUMP_DEFORM_REVISION" });
      wsRef.current?.sendCpsBatch(
        updates,
        state.liveConstraintsEnabled,
        state.activeFfdBlockIndex,
        false
      );
    },
    [cancelDeferredPreview, state.liveConstraintsEnabled, state.activeFfdBlockIndex]
  );

  const handleCpsBatchDragEnd = useCallback(
    (updates: Array<{ cp_index: number; delta: Vec3 }>) => {
      cancelDeferredPreview();
      const blk = state.app?.ffd_blocks?.find((b) => b.index === state.activeFfdBlockIndex);
      if (blk) {
        const absUpdates = updates
          .map((u) => {
            const base = blk.cp_coords0[u.cp_index - 1];
            if (!base) return null;
            return {
              cp_index: u.cp_index,
              position: [
                (base[0] ?? 0) + u.delta[0],
                (base[1] ?? 0) + u.delta[1],
                (base[2] ?? 0) + u.delta[2]
              ]
            };
          })
          .filter((x): x is { cp_index: number; position: number[] } => x !== null);
        if (absUpdates.length > 0) {
          dispatch({
            type: "OPTIMISTIC_DEFORM_CPS",
            blockIndex: state.activeFfdBlockIndex,
            updates: absUpdates
          });
        }
      }
      wsRef.current?.sendCpsBatch(updates, false, state.activeFfdBlockIndex, false, {
        space: "world",
        commit: true
      });
      scheduleDeferredPreview();
      recordStep(
        `Deform ${updates.length} CPs`,
        "setCpsBatchDelta",
        state.activeFfdBlockIndex,
        updates
      );
    },
    [
      cancelDeferredPreview,
      scheduleDeferredPreview,
      recordStep,
      state.app?.ffd_blocks,
      state.activeFfdBlockIndex
    ]
  );

  const handleCp2dDelta = useCallback(
    (blockIndex: number, cpIndex1Based: number, delta: [number, number]) => {
      cancelDeferredPreview();
      dispatch({ type: "BUMP_DEFORM_REVISION" });
      wsRef.current?.sendCpDelta(
        cpIndex1Based,
        delta,
        state.liveConstraintsEnabled,
        blockIndex,
        false
      );
    },
    [cancelDeferredPreview, state.liveConstraintsEnabled]
  );

  const handleCps2dBatchDragEnd = useCallback(
    (blockIndex: number, updates: Array<{ cp_index: number; delta: [number, number] }>) => {
      if (updates.length === 0) return;
      cancelDeferredPreview();
      const blk = state.app?.ffd_blocks?.find((b) => b.index === blockIndex);
      if (blk) {
        dispatch({
          type: "OPTIMISTIC_DEFORM_CPS",
          blockIndex,
          updates: updates.map((u) => {
            const base = blk.cp_coords0[u.cp_index - 1];
            return {
              cp_index: u.cp_index,
              position: [(base?.[0] ?? 0) + u.delta[0], (base?.[1] ?? 0) + u.delta[1]]
            };
          })
        });
      }
      wsRef.current?.sendCpsBatch(updates, false, blockIndex, false, { commit: true });
      scheduleDeferredPreview();
    },
    [cancelDeferredPreview, scheduleDeferredPreview, state.app?.ffd_blocks]
  );

  const handleCp2dDragEnd = useCallback(
    (blockIndex: number, cpIndex1Based: number, delta: [number, number]) => {
      cancelDeferredPreview();
      const blk = state.app?.ffd_blocks?.find((b) => b.index === blockIndex);
      const base = blk?.cp_coords0[cpIndex1Based - 1];
      if (base) {
        dispatch({
          type: "OPTIMISTIC_DEFORM_CPS",
          blockIndex,
          updates: [
            {
              cp_index: cpIndex1Based,
              position: [(base[0] ?? 0) + delta[0], (base[1] ?? 0) + delta[1]]
            }
          ]
        });
      }
      wsRef.current?.sendCpDelta(cpIndex1Based, delta, false, blockIndex, false, { commit: true });
      scheduleDeferredPreview();
      recordStep(
        `Deform 2D CP #${cpIndex1Based}`,
        "setCp2dDelta",
        blockIndex,
        cpIndex1Based,
        delta
      );
    },
    [cancelDeferredPreview, scheduleDeferredPreview, recordStep, state.app?.ffd_blocks]
  );

  const handleResetSingleCp = useCallback(
    (idx1Based: number) => {
      dispatch({ type: "BUMP_DEFORM_REVISION" });
      wsRef.current?.sendCpDelta(idx1Based, [0, 0, 0], true, state.activeFfdBlockIndex);
      flashInfo(`Reset control point #${idx1Based}.`);
    },
    [flashInfo, state.activeFfdBlockIndex]
  );

  const handleEvaluateConstraints = useCallback(() => {
    wsRef.current?.sendEvalConstraints();
  }, []);

  const handleResetAlpha = useCallback(() => {
    dispatch({ type: "BUMP_DEFORM_REVISION" });
    wsRef.current?.sendReset();
    dispatch({ type: "SET_NEGATIVE_CELLS", cells: null });
    flashInfo("Reset design variables to baseline.");
  }, [flashInfo]);

  // File / YAML / State / Script / Mesh operations
  const handleBrowsePathModal = async () => {
    if (!pathModal) return;
    setPathPickerNote(null);
    try {
      const mode =
        pathModal === "load" || pathModal === "load_state" || pathModal === "load_script"
          ? "open_file"
          : pathModal === "save" || pathModal === "save_state" || pathModal === "save_script"
            ? "save_file"
            : "open_dir";
      const titleMap: Record<Exclude<PathModalMode, null>, string> = {
        load: "Open YAML Configuration",
        save: "Save YAML Configuration",
        export: "Select Export Directory",
        save_state: "Save Deformation State",
        load_state: "Load Deformation State",
        save_script: "Save Recorded Journal Script",
        load_script: "Load Journal Script for Replay"
      };
      const extMap: Record<Exclude<PathModalMode, null>, string[]> = {
        load: ["yml", "yaml"],
        save: ["yml", "yaml"],
        export: [],
        save_state: ["yml", "yaml"],
        load_state: ["yml", "yaml"],
        save_script: ["js"],
        load_script: ["js"]
      };
      const res = await api.pickPath({
        mode,
        title: titleMap[pathModal],
        extensions: extMap[pathModal],
        multiple: false
      });
      if (res.available === false) {
        setPathPickerNote(res.error || "Native file dialog unavailable; enter path manually.");
        return;
      }
      if (!res.cancelled && res.paths.length > 0) {
        setModalPath(res.paths[0]);
      }
    } catch (err) {
      setPathPickerNote(err instanceof Error ? err.message : String(err));
    }
  };

  const handleDirectSave = async () => {
    const existing = state.app?.config_path?.trim();
    if (!existing) {
      setPathPickerNote(null);
      setModalPath("output/saved_config.yml");
      setPathModal("save");
      return;
    }
    await flushPendingFfdSaves();
    cancelPendingWorkflowSave();
    setBusy(true);
    try {
      const res = await api.saveConfig(existing, true, currentWorkflow);
      notify("success", "YAML Saved", `Saved configuration to ${res.path}`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const openPathModalFor = (mode: Exclude<PathModalMode, null>, defaultPath: string) => {
    setPathPickerNote(null);
    setModalPath(defaultPath);
    setPathModal(mode);
  };

  const handlePathSubmit = async () => {
    const trimmed = modalPath.trim();
    if (!trimmed || !pathModal) return;
    const mode = pathModal;
    setPathModal(null);
    if (mode === "load" || mode === "save") {
      cancelPendingWorkflowSave();
    }
    if (mode === "save" || mode === "export" || mode === "save_state") {
      await flushPendingFfdSaves();
    }
    setBusy(true);
    try {
      if (mode === "load") {
        const next = await api.loadConfig(trimmed);
        workflowViewportRef.current = null;
        dispatch({ type: "RESET_SESSION_UI" });
        dispatch({ type: "SET_APP_STATE", payload: next });
        await syncWorkflowAfterLoad(next.workflow, next.zones.length > 0);
        await refreshBinaryAssets(next.obstacles.map((o) => o.index), true);
        notify("success", "Configuration Loaded", trimmed);
      } else if (mode === "save") {
        const res = await api.saveConfig(trimmed, true, currentWorkflow);
        notify("success", "YAML Saved", `Saved configuration to ${res.path}`);
      } else if (mode === "export") {
        const targetRev = deformRevisionRef.current;
        const res = await api.exportOutputs(trimmed);
        if (targetRev === deformRevisionRef.current) {
          if (!res.reused_volume && res.quality) {
            dispatch({
              type: "SET_QUALITY",
              quality: res.quality,
              revision: targetRev,
              stats: res.post_smoothing_stats ?? null
            });
          }
          const frame = await api.fetchDeformedFrame();
          if (targetRev === deformRevisionRef.current) {
            dispatch({ type: "APPLY_MAG1", frame });
          }
          if (!res.reused_volume && res.quality && state.slice.enabled) {
            try {
              const sliceData = await api.fetchVolumeSlice({
                zone_index: state.slice.zoneIndex,
                axis: state.slice.axis,
                position: state.slice.position,
                max_cells: state.slice.maxCells
              });
              if (targetRev === deformRevisionRef.current) {
                dispatch({ type: "SET_SLICE_DATA", data: sliceData });
              }
            } catch (sliceErr) {
              notify(
                "warning",
                "Slice Refresh Failed",
                sliceErr instanceof Error ? sliceErr.message : String(sliceErr)
              );
            }
          }
        }
        notify(
          "success",
          "Export Complete",
          res.reused_volume
            ? `Wrote ${res.files.length} file(s) from solved volume mesh.`
            : `Solved volume mesh and wrote ${res.files.length} file(s).`
        );
      } else if (mode === "save_state") {
        const res = await api.saveState(trimmed);
        notify("success", "Deformation State Saved", res.path);
      } else if (mode === "load_state") {
        const next = await api.loadState(trimmed);
        dispatch({ type: "BUMP_DEFORM_REVISION" });
        dispatch({ type: "SET_APP_STATE", payload: next });
        if (next.zones.length > 0) {
          const frame = await api.fetchDeformedFrame();
          dispatch({ type: "APPLY_MAG1", frame });
        }
        notify("success", "Deformation State Loaded", trimmed);
      } else if (mode === "save_script") {
        const res = await api.saveScript(trimmed, pendingScriptTextRef.current);
        notify("success", "Script Saved", `Saved recorded journal script to ${res.path}`);
      } else if (mode === "load_script") {
        const res = await api.loadScript(trimmed);
        const player = ensureJournalPlayer();
        const count = await player.load(res.content, res.name || trimmed);
        notify("info", "Script Loaded", `Loaded ${count} step(s) from ${res.name || trimmed}.`);
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const applyNodeOrGlobalMutationResult = useCallback(
    async (
      next: AppStatePayload,
      nodeId: string | undefined,
      fitCamera = false,
      options?: { refreshSurface?: boolean; refreshGlobal?: boolean }
    ) => {
      const shouldRefreshSurface = options?.refreshSurface !== false;
      const shouldRefreshGlobal = options?.refreshGlobal === true;
      if (nodeId) {
        const tabId = `node:${nodeId}`;
        dispatch({ type: "SET_TAB_STAGE_STATE", tabId, payload: next });
        if (shouldRefreshSurface && next.zones.length > 0) {
          try {
            const nodeSurface = await api.fetchNodeSurface(nodeId);
            dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: nodeSurface, fitCamera });
          } catch {
            // Keep existing surface if node surface is unavailable.
          }
        } else if (!next.zones || next.zones.length === 0) {
          dispatch({ type: "SET_TAB_STAGE_SURFACE", tabId, surface: null });
        }
        if (next.node_kind === "deform_mesh") {
          dispatch({ type: "SET_APP_STATE", payload: next });
          if (shouldRefreshGlobal && next.zones.length > 0) {
            await refreshBinaryAssets(next.obstacles.map((o) => o.index), fitCamera);
          }
        }
      } else {
        dispatch({ type: "SET_APP_STATE", payload: next });
        if (shouldRefreshSurface && next.zones.length > 0) {
          await refreshBinaryAssets(next.obstacles.map((o) => o.index), fitCamera);
        }
      }
    },
    [refreshBinaryAssets]
  );

  const handleImportMesh = async (params: {
    paths: string[];
    unit: string;
    append: boolean;
    zone_name?: string;
  }) => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = { ...params, node_id: nodeId };
      const next = await api.importMesh(payload);
      if (!params.append && !nodeId) {
        dispatch({
          type: "RESET_SESSION_UI",
          preserveActiveTab: activeTab.kind === "import_mesh"
        });
      }
      await applyNodeOrGlobalMutationResult(next, nodeId, !params.append);
      // If workflow canvas is blank, synthesize an initial starter pipeline cleanly.
      if (currentWorkflow.nodes.length === 0) {
        await syncWorkflowAfterLoad(null, next.zones.length > 0);
      }
      recordStep(
        `Import mesh (${params.paths.length} file${params.paths.length === 1 ? "" : "s"})`,
        "importMesh",
        payload
      );
      notify("success", "Mesh Imported", `${next.zones.length} zone(s) loaded.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleRepairBaseline = async () => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const next = await api.repairBaselineMesh(nodeId);
      await applyNodeOrGlobalMutationResult(next, nodeId, false);
      if (nodeId) {
        recordStep("Repair baseline mesh", "nodeAction", nodeId, {
          action: "repair_baseline"
        });
      }
      const stillInvalid = next.zones.some((z) => z.baseline_quality?.has_invalid_cells);
      if (stillInvalid) {
        notify(
          "warning",
          "Baseline Repair Incomplete",
          "Some cells remain invalid after interior vertex adjustment."
        );
      } else {
        notify(
          "success",
          "Baseline Repaired",
          "All invalid baseline cells resolved with boundary vertices held fixed."
        );
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleRenameZone = async (zoneIndex: number, newName: string): Promise<boolean> => {
    const nodeId = activeTab.nodeId;
    if (!nodeId) return false;
    await flushPendingWorkflowSave();
    setBusy(true);
    try {
      const body = { action: "rename_zone", zone_index: zoneIndex, new_name: newName };
      const next = await api.nodeAction(nodeId, body);
      await applyNodeOrGlobalMutationResult(next, nodeId, false);
      recordStep(`Rename zone ${zoneIndex} to ${newName}`, "nodeAction", nodeId, body);
      flashInfo(`Renamed zone #${zoneIndex} to ${newName}.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleResetSession = async (preserveActiveTab: boolean) => {
    cancelPendingWorkflowSave();
    setBusy(true);
    try {
      const next = await api.resetSession();
      dispatch({ type: "RESET_SESSION_UI", preserveActiveTab });
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (!preserveActiveTab) {
        dispatch({ type: "SET_WORKFLOW", workflow: EMPTY_WORKFLOW });
        notify("info", "New Blank Workflow", "Double-click anywhere on the canvas to insert components.");
      } else {
        notify("info", "Mesh Cleared", "Workspace mesh and session cleared.");
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleTransformMesh = async (payload: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const body = { ...payload, node_id: nodeId };
      const next = await api.transformMesh(body);
      await applyNodeOrGlobalMutationResult(next, nodeId, false);
      recordStep(`Mesh transform (${payload.op})`, "transformMesh", body);
      notify(
        "success",
        payload.op === "reset" ? "Transform Reset" : "Transform Applied",
        payload.op === "reset"
          ? "Restored unmodified baseline mesh coordinates."
          : `Applied ${payload.op} transform.`
      );
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handlePatchAction = async (body: {
    zone_index: number;
    action:
      | "set_bc"
      | "set_clearances"
      | "rename_alias"
      | "batch_alias_prefix"
      | "merge_patches"
      | "split_patch"
      | "set_preserve";
    patch_names: string[];
    cgns_patches?: string[];
    raw_patch?: string;
    preserved?: boolean;
    kind?: string;
    motion?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
    periodicity?: PeriodicityInfo;
    clearances?: ZoneClearanceInfo[];
  }): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = { ...body, node_id: nodeId };
      const next =
        body.action === "set_preserve" && nodeId
          ? await api.nodeAction(nodeId, {
              action: "set_preserve",
              zone_index: body.zone_index,
              cgns_patches: body.cgns_patches ?? []
            })
          : await api.patchAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: true,
        refreshGlobal: activeTab.kind === "deform_mesh"
      });
      if (next.node_status === "error") {
        reportError(next.status_message || "Patch action failed.");
        return false;
      }
      if ((body.action === "rename_alias" || body.action === "merge_patches") && body.new_name) {
        dispatch({
          type: "SET_ACTIVE_PATCH_SELECTION",
          selection: { zoneIndex: body.zone_index, patchName: body.new_name }
        });
      } else if (
        body.action === "batch_alias_prefix" ||
        body.action === "split_patch" ||
        body.action === "set_preserve"
      ) {
        dispatch({ type: "SET_ACTIVE_PATCH_SELECTION", selection: null });
      }
      recordStep(`Patch ${body.action.replace(/_/g, " ")}`, "patchAction", payload);
      flashInfo("Updated patch configuration.");
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleUpdateConfigSection = async (body: {
    section:
      | "metadata"
      | "coordinate_system"
      | "periodicity"
      | "symmetry_planes"
      | "idwarp"
      | "output";
    zone_index?: number;
    data: Record<string, unknown>;
  }): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const next = await api.updateConfigSection({ ...body, node_id: nodeId });
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: true,
        refreshGlobal: activeTab.kind === "deform_mesh"
      });
      recordStep(
        `Update ${body.section.replace(/_/g, " ")}`,
        "updateConfigSection",
        body.section,
        body.data,
        nodeId
      );
      notify("success", "Settings Updated", `Saved ${body.section.replace(/_/g, " ")}.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleRefGeomAction = async (body: Record<string, unknown>): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      const next = await api.refGeomAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      recordStep(
        `Reference geometry ${String(body.action ?? "update")}`,
        "refGeomAction",
        payload
      );
      flashInfo(`Reference geometry ${String(body.action ?? "update")} completed.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleCreateRefAtPoint = async (
    kind: "point" | "axis" | "plane",
    point: Vec3,
    normal: Vec3,
    name = ""
  ) => {
    const nodeId = activeTab.nodeId;
    try {
      const payload = {
        action: "create",
        name: name.trim(),
        kind,
        origin: point,
        vector: normal,
        ...(nodeId ? { node_id: nodeId } : {})
      };
      const next = await api.refGeomAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      flashInfo(`Created ${kind} reference geometry.`);
    } catch (err) {
      reportError(err);
    }
  };

  const handleDeleteRefGeom = async (name: string) => {
    const nodeId = activeTab.nodeId;
    try {
      const payload = { action: "delete", name, ...(nodeId ? { node_id: nodeId } : {}) };
      const next = await api.refGeomAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
    } catch (err) {
      reportError(err);
    }
  };

  const handleFfdAction = async (body: Record<string, unknown>) => {
    const act = String(body.action ?? "");
    const nodeId = activeTab.nodeId;
    const isFastCpEdit = act === "set_baseline_cp" || act === "set_baseline_cps";
    if (isFastCpEdit) {
      const blockIndex = typeof body.block_index === "number" ? body.block_index : state.activeFfdBlockIndex;
      const updates: Array<{ cp_index: number; position: number[] }> =
        act === "set_baseline_cp" && typeof body.cp_index === "number" && Array.isArray(body.position)
          ? [{ cp_index: body.cp_index, position: body.position as number[] }]
          : act === "set_baseline_cps" && Array.isArray(body.updates)
            ? (body.updates as Array<{ cp_index: number; position: number[] }>)
            : [];
      if (nodeId && updates.length > 0) {
        dispatch({
          type: "OPTIMISTIC_STAGE_FFD_CPS",
          tabId: `node:${nodeId}`,
          blockIndex,
          updates
        });
      }
      const seq = ++ffdSaveSeqRef.current;
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      ffdSaveChainRef.current = ffdSaveChainRef.current
        .catch(() => undefined)
        .then(async () => {
          const next = await api.ffdAction(payload);
          if (seq === ffdSaveSeqRef.current) {
            await applyNodeOrGlobalMutationResult(next, nodeId, false, {
              refreshSurface: false,
              refreshGlobal: false
            });
          } else if (nodeId && next.node_statuses) {
            dispatch({ type: "SET_NODE_STATUSES", nodeStatuses: next.node_statuses });
          }
          recordStep(`FFD ${act.replace(/_/g, " ")}`, "ffdAction", payload);
        })
        .catch((err) => {
          reportError(err);
        });
      return;
    }
    await flushPendingWorkflowSave();
    setBusy(true);
    try {
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      const next = await api.ffdAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      if (
        (act === "create_block" || act === "create_default") &&
        next.ffd_blocks &&
        next.ffd_blocks.length > 0
      ) {
        const lastIdx = next.ffd_blocks[next.ffd_blocks.length - 1].index;
        dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index: lastIdx });
      }
      recordStep(`FFD ${act.replace(/_/g, " ")}`, "ffdAction", payload);
      flashInfo(`FFD ${act.replace(/_/g, " ")} completed.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleResetCps = async () => {
    const nodeId = activeTab.nodeId;
    try {
      const payload = nodeId ? { action: "reset_cps", node_id: nodeId } : { action: "reset_cps" };
      const next = await api.ffdAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      wsRef.current?.sendAlpha(next.alpha, true);
      recordStep("Reset control points", "ffdAction", payload);
      flashInfo("Control points reset.");
    } catch (err) {
      reportError(err);
    }
  };

  const handleDvAction = async (body: Record<string, unknown>): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      const next = await api.dvAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      recordStep(`Design variable ${String(body.action ?? "update")}`, "dvAction", payload);
      flashInfo(`Design variable ${String(body.action ?? "update")}d.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleSurfaceConstraintAction = async (body: Record<string, unknown>): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      const next = await api.surfaceConstraintAction(payload);
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: false
      });
      recordStep(
        `Surface constraint ${String(body.action ?? "update")}`,
        "surfaceConstraintAction",
        payload
      );
      flashInfo(`Surface constraint ${String(body.action ?? "update")}d.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleConstraintAction = async (body: Record<string, unknown>): Promise<boolean> => {
    await flushPendingWorkflowSave();
    setBusy(true);
    const nodeId = activeTab.nodeId;
    try {
      const payload = nodeId ? { ...body, node_id: nodeId } : body;
      const next = await api.constraintAction(payload);
      const needsObstacles =
        activeTab.kind === "deform_mesh" &&
        (body.type === "obstacle_containment" || body.action === "delete");
      await applyNodeOrGlobalMutationResult(next, nodeId, false, {
        refreshSurface: false,
        refreshGlobal: needsObstacles
      });
      recordStep(`Constraint ${String(body.action ?? "update")}`, "constraintAction", payload);
      flashInfo(`Constraint ${String(body.action ?? "update")}d.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const handleRunVolume = async () => {
    cancelDeferredPreview();
    const targetRev = deformRevisionRef.current;
    setBusy(true);
    try {
      const res = await api.runVolume(state.maxNegativeCells);
      if (targetRev !== deformRevisionRef.current) {
        notify(
          "info",
          "Volume Solve Outdated",
          "New edits occurred while solving; re-run volume deformation to sync."
        );
        return;
      }
      dispatch({
        type: "SET_QUALITY",
        quality: res.quality,
        revision: targetRev,
        stats: res.post_smoothing_stats ?? null
      });
      dispatch({ type: "SET_NEGATIVE_CELLS", cells: res.negative_cells ?? null });
      const frame = await api.fetchDeformedFrame();
      if (targetRev !== deformRevisionRef.current) {
        return;
      }
      dispatch({ type: "APPLY_MAG1", frame });
      if (state.slice.enabled) {
        try {
          const sliceData = await api.fetchVolumeSlice({
            zone_index: state.slice.zoneIndex,
            axis: state.slice.axis,
            position: state.slice.position,
            max_cells: state.slice.maxCells
          });
          if (targetRev === deformRevisionRef.current) {
            dispatch({ type: "SET_SLICE_DATA", data: sliceData });
          }
        } catch (sliceErr) {
          notify(
            "warning",
            "Slice Refresh Failed",
            sliceErr instanceof Error ? sliceErr.message : String(sliceErr)
          );
        }
      }
      recordStep("Run volume deformation", "runVolumeDeform", {
        max_negative_cells: state.maxNegativeCells
      });
      notify("success", "Volume Deformation Complete", "Mesh quality metrics updated.");
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleTogglePreviewIdwarp = async (enabled: boolean) => {
    cancelDeferredPreview();
    setBusy(true);
    try {
      const next = await api.setPreviewIdwarp(enabled);
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (next.zones.length > 0) {
        const frame = await api.fetchDeformedFrame();
        dispatch({ type: "APPLY_MAG1", frame });
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleMaxNegativeCellsChange = async (maxCells: number) => {
    dispatch({ type: "SET_MAX_NEGATIVE_CELLS", maxCells });
    if (!state.app?.last_quality) return;
    try {
      const cells = await api.fetchNegativeCells(maxCells);
      dispatch({ type: "SET_NEGATIVE_CELLS", cells });
    } catch (err) {
      reportError(err);
    }
  };

  const handleFetchSlice = async () => {
    try {
      const data = await api.fetchVolumeSlice({
        zone_index: state.slice.zoneIndex,
        axis: state.slice.axis,
        position: state.slice.position,
        max_cells: state.slice.maxCells
      });
      dispatch({ type: "SET_SLICE_DATA", data });
      dispatch({ type: "SET_SLICE", patch: { enabled: true } });
    } catch (err) {
      reportError(err);
    }
  };

  const handleRunStress = async (params: {
    n_samples: number;
    method: "lhs" | "random";
    scale: number;
    run_volume: boolean;
    seed: number;
  }) => {
    setStressRunning(true);
    try {
      const res = await api.runStressTest(params);
      dispatch({ type: "SET_STRESS_SAMPLES", samples: res.samples });
    } catch (err) {
      reportError(err);
    } finally {
      setStressRunning(false);
    }
  };

  const handleFitView = useCallback(() => {
    dispatch({ type: "FIT_CAMERA" });
  }, []);

  const handleViewportContextMenu = useCallback(
    (target: ViewportContextTarget, x: number, y: number) => {
      setContextMenu({ x, y, data: { source: "viewport", target } });
    },
    []
  );

  const setPatchVisibilities = useCallback((patches: SelectedPatchRef[], mode: VisibilityMode) => {
    dispatch({
      type: "SET_MANY_SURFACE_MODES",
      entries: patches.map((p) => ({ key: `patch:${p.zoneIndex}:${p.name}`, mode }))
    });
  }, []);

  const isolateMultiplePatches = useCallback(
    (patches: SelectedPatchRef[]) => {
      if (patches.length === 0) return;
      const keep = new Set(patches.map((p) => `patch:${p.zoneIndex}:${p.name}`));
      dispatch({
        type: "SET_MANY_SURFACE_MODES",
        entries: allPatchKeys().map((key) => ({
          key,
          mode: keep.has(key) ? "solid" : "ghost"
        }))
      });
    },
    [allPatchKeys]
  );

  // Clear periodic ±1 pitch ghost preview when leaving the Periodic Interfaces tab
  useEffect(() => {
    if (activeTab.kind !== "boundary_conditions" && state.periodicGhostPreview !== null) {
      dispatch({ type: "SET_PERIODIC_GHOST", preview: null });
    }
  }, [activeTab.kind, state.periodicGhostPreview]);

  // Keep the active tab scrolled cleanly into view when many tabs are open
  useEffect(() => {
    tabElRefs.current[activeTab.id]?.scrollIntoView?.({ block: "nearest", inline: "nearest" });
  }, [activeTab.id]);

  const handleTabCameraChange = useCallback(
    (cam: TabCameraState) => {
      dispatch({ type: "SET_TAB_CAMERA", tabId: activeTab.id, camera: cam });
    },
    [activeTab.id]
  );

  // Script Record / Save / Replay Handlers
  const handleStartRecording = useCallback(() => {
    recorderRef.current.start();
    notify("info", "Recording Started", "Semantic workflow actions are being captured.");
  }, [notify]);

  const handleStopAndSaveScript = useCallback(() => {
    const steps = recorderRef.current.stop();
    pendingScriptTextRef.current = serializeJournalScript(steps, {
      title: `MeshAmoeba Journal (${state.app?.metadata?.name || "Workbench"})`
    });
    setPathPickerNote(null);
    setModalPath("output/mesh_amoeba_journal.js");
    setPathModal("save_script");
    notify(
      "info",
      "Recording Stopped",
      `Captured ${steps.length} step${steps.length === 1 ? "" : "s"}. Choose where to save the script.`
    );
  }, [notify, state.app?.metadata?.name]);

  const workflowRef = useRef<WorkflowGraph>(displayWorkflow);
  workflowRef.current = displayWorkflow;
  const alphaRef = useRef<number[]>(state.alpha);
  alphaRef.current = state.alpha;
  const openTabsRef = useRef<EditorTab[]>(state.openTabs);
  openTabsRef.current = state.openTabs;
  const blocksRef = useRef(state.app?.ffd_blocks ?? []);
  blocksRef.current = state.app?.ffd_blocks ?? [];
  const journalHostRef = useRef({
    applyNodeOrGlobalMutationResult,
    handleOpenNode,
    loadNodeStage,
    refreshBinaryAssets,
    maxNegativeCells: state.maxNegativeCells,
    activeNodeId: activeTab.nodeId
  });
  journalHostRef.current = {
    applyNodeOrGlobalMutationResult,
    handleOpenNode,
    loadNodeStage,
    refreshBinaryAssets,
    maxNegativeCells: state.maxNegativeCells,
    activeNodeId: activeTab.nodeId
  };

  const ensureJournalPlayer = useCallback(() => {
    if (playerRef.current) return playerRef.current;
    const player = new JournalPlayer(
      {
        resetSession: async () => {
          const next = await api.resetSession();
          dispatch({ type: "RESET_SESSION_UI", preserveActiveTab: false });
          dispatch({ type: "SET_APP_STATE", payload: next });
          dispatch({ type: "SET_WORKFLOW", workflow: EMPTY_WORKFLOW });
        },
        prepareStep: async (meta, silent) => {
          if (silent) return;
          if (meta.nodeId) {
            const node = workflowRef.current.nodes.find((n) => n.id === meta.nodeId);
            if (node) {
              await Promise.resolve(journalHostRef.current.handleOpenNode(node));
              await journalHostRef.current.loadNodeStage(node.id, false);
            }
          }
          if (meta.camera) {
            const tabId = meta.nodeId ? `node:${meta.nodeId}` : "workflow";
            const freshCam: TabCameraState = {
              position: [meta.camera.position[0], meta.camera.position[1], meta.camera.position[2]],
              target: [meta.camera.target[0], meta.camera.target[1], meta.camera.target[2]],
              ...(meta.camera.up
                ? { up: [meta.camera.up[0], meta.camera.up[1], meta.camera.up[2]] as Vec3 }
                : {})
            };
            dispatch({ type: "SET_TAB_CAMERA", tabId, camera: freshCam });
          }
        },
        api: {
          openNode: async (nodeId: string) => {
            const node = workflowRef.current.nodes.find((n) => n.id === nodeId);
            if (node) {
              await Promise.resolve(journalHostRef.current.handleOpenNode(node));
              await journalHostRef.current.loadNodeStage(node.id, false);
            }
          },
          focusTab: async (tabId: string) => {
            const existing = openTabsRef.current.find((t) => t.id === tabId);
            if (existing) {
              dispatch({ type: "OPEN_OR_FOCUS_TAB", tab: existing });
              if (existing.nodeId) {
                await journalHostRef.current.loadNodeStage(existing.nodeId, false);
              }
            } else if (tabId.startsWith("node:")) {
              const nodeId = tabId.slice(5);
              const node = workflowRef.current.nodes.find((n) => n.id === nodeId);
              if (node) {
                await Promise.resolve(journalHostRef.current.handleOpenNode(node));
                await journalHostRef.current.loadNodeStage(node.id, false);
              }
            }
          },
          syncWorkflow: async (nodes: WorkflowNode[], edges: WorkflowEdge[]) => {
            const next: WorkflowGraph = {
              ...workflowRef.current,
              nodes,
              edges
            };
            dispatch({ type: "SET_WORKFLOW", workflow: next });
            await api.saveWorkflowState(next);
            const st = await api.state();
            dispatch({ type: "SET_APP_STATE", payload: st });
          },
          importMesh: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.importMesh({
              paths: (body.paths as string[]) ?? [],
              unit: String(body.unit ?? "m"),
              append: Boolean(body.append),
              node_id: nodeId,
              zone_name: typeof body.zone_name === "string" ? body.zone_name : undefined
            });
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, true);
          },
          nodeAction: async (nodeId: string, body: Record<string, unknown>) => {
            const next = await api.nodeAction(nodeId, body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          updateNode: async (nodeId: string) => {
            const next = await api.updateNode(nodeId);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          resetNode: async (nodeId: string) => {
            const next = await api.resetNode(nodeId);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          updateAllNodes: async () => {
            const next = await api.updateAllNodes();
            dispatch({ type: "CLEAR_ALL_TAB_STAGES" });
            dispatch({ type: "SET_APP_STATE", payload: next });
            if (next.zones.length > 0) {
              await journalHostRef.current.refreshBinaryAssets(
                next.obstacles.map((o) => o.index),
                false
              );
            }
          },
          patchAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next =
              body.action === "set_preserve" && nodeId
                ? await api.nodeAction(nodeId, body)
                : await api.patchAction(
                    body as Parameters<typeof api.patchAction>[0]
                  );
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          transformMesh: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.transformMesh(
              body as Parameters<typeof api.transformMesh>[0]
            );
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          updateConfigSection: async (section: string, data: unknown, nodeId?: string) => {
            const next = await api.updateConfigSection({
              section: section as Parameters<typeof api.updateConfigSection>[0]["section"],
              data: (data as Record<string, unknown>) ?? {},
              node_id: nodeId
            });
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          ffdAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.ffdAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          surfaceConstraintAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.surfaceConstraintAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          dvAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.dvAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          constraintAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.constraintAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          refGeomAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.refGeomAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          obstacleAction: async (body: Record<string, unknown>) => {
            const nodeId = typeof body.node_id === "string" ? body.node_id : undefined;
            const next = await api.constraintAction(body);
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, nodeId, false);
          },
          setAlpha: async (dvIndex: number, value: number) => {
            const nextAlpha = alphaRef.current.slice();
            if (dvIndex >= 1 && dvIndex <= nextAlpha.length) {
              nextAlpha[dvIndex - 1] = value;
              dispatch({ type: "SET_ALPHA_LOCAL", alpha: nextAlpha, pushHistory: false });
              wsRef.current?.sendAlpha(nextAlpha, true, true);
            }
          },
          setCpDelta: async (blockIndex: number, cpIndex: number, delta: Vec3) => {
            const blk = blocksRef.current.find((b) => b.index === blockIndex);
            const base = blk?.cp_coords0[cpIndex - 1];
            if (base) {
              dispatch({
                type: "OPTIMISTIC_DEFORM_CPS",
                blockIndex,
                updates: [
                  {
                    cp_index: cpIndex,
                    position: [
                      (base[0] ?? 0) + delta[0],
                      (base[1] ?? 0) + delta[1],
                      (base[2] ?? 0) + delta[2]
                    ]
                  }
                ]
              });
            }
            wsRef.current?.sendCpDelta(cpIndex, delta, false, blockIndex, true, { commit: true });
          },
          setCpsBatchDelta: async (
            blockIndex: number,
            updates: Array<{ cp_index: number; delta: Vec3 | [number, number] }>
          ) => {
            const blk = blocksRef.current.find((b) => b.index === blockIndex);
            if (blk) {
              const absUpdates = updates
                .map((u) => {
                  const base = blk.cp_coords0[u.cp_index - 1];
                  if (!base) return null;
                  const is2d = blk.dim === 2 || u.delta.length === 2;
                  return {
                    cp_index: u.cp_index,
                    position: is2d
                      ? [(base[0] ?? 0) + u.delta[0], (base[1] ?? 0) + u.delta[1]]
                      : [
                          (base[0] ?? 0) + u.delta[0],
                          (base[1] ?? 0) + u.delta[1],
                          (base[2] ?? 0) + (u.delta[2] ?? 0)
                        ]
                  };
                })
                .filter((x): x is { cp_index: number; position: number[] } => x !== null);
              if (absUpdates.length > 0) {
                dispatch({
                  type: "OPTIMISTIC_DEFORM_CPS",
                  blockIndex,
                  updates: absUpdates
                });
              }
            }
            wsRef.current?.sendCpsBatch(updates, false, blockIndex, true, { commit: true });
          },
          setCp2dDelta: async (blockIndex: number, cpIndex: number, delta: [number, number]) => {
            const blk = blocksRef.current.find((b) => b.index === blockIndex);
            const base = blk?.cp_coords0[cpIndex - 1];
            if (base) {
              dispatch({
                type: "OPTIMISTIC_DEFORM_CPS",
                blockIndex,
                updates: [
                  {
                    cp_index: cpIndex,
                    position: [(base[0] ?? 0) + delta[0], (base[1] ?? 0) + delta[1]]
                  }
                ]
              });
            }
            wsRef.current?.sendCpDelta(cpIndex, delta, false, blockIndex, true, { commit: true });
          },
          setCpBaseline: async (
            blockIndex: number,
            cpIndex: number,
            position: Vec3,
            nodeId?: string
          ) => {
            const targetNodeId = nodeId ?? journalHostRef.current.activeNodeId;
            const next = await api.ffdAction({
              action: "set_baseline_cp",
              block_index: blockIndex,
              cp_index: cpIndex,
              position,
              ...(targetNodeId ? { node_id: targetNodeId } : {})
            });
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, targetNodeId, false);
          },
          setCpsBaselineBatch: async (
            blockIndex: number,
            updates: { cp_index: number; position: Vec3 }[],
            nodeId?: string
          ) => {
            const targetNodeId = nodeId ?? journalHostRef.current.activeNodeId;
            const next = await api.ffdAction({
              action: "set_baseline_cps",
              block_index: blockIndex,
              updates,
              ...(targetNodeId ? { node_id: targetNodeId } : {})
            });
            await journalHostRef.current.applyNodeOrGlobalMutationResult(next, targetNodeId, false);
          },
          runVolumeDeform: async (body?: Record<string, unknown>) => {
            const maxNeg =
              typeof body?.max_negative_cells === "number"
                ? body.max_negative_cells
                : journalHostRef.current.maxNegativeCells;
            const targetRev = deformRevisionRef.current;
            const res = await api.runVolume(maxNeg);
            if (targetRev !== deformRevisionRef.current) return;
            dispatch({
              type: "SET_QUALITY",
              quality: res.quality,
              revision: targetRev,
              stats: res.post_smoothing_stats ?? null
            });
            dispatch({ type: "SET_NEGATIVE_CELLS", cells: res.negative_cells ?? null });
            const frame = await api.fetchDeformedFrame();
            if (targetRev !== deformRevisionRef.current) return;
            dispatch({ type: "APPLY_MAG1", frame });
          }
        }
      },
      (st) => setReplayState(st)
    );
    playerRef.current = player;
    return player;
  }, []);

  const isIsolatedStageTab = Boolean(activeTab.nodeId && activeTab.kind !== "deform_mesh");
  const stageApp: AppStatePayload | null = isIsolatedStageTab
    ? (state.stageStateByTab[activeTab.id] ?? null)
    : ((activeTab.nodeId ? state.stageStateByTab[activeTab.id] : undefined) ?? state.app);
  const stageSurface = isIsolatedStageTab
    ? (state.stageSurfaceByTab[activeTab.id] ?? null)
    : ((activeTab.nodeId ? state.stageSurfaceByTab[activeTab.id] : undefined) ?? state.surface);

  const activeNodeObj = activeTab.nodeId
    ? displayWorkflow.nodes.find((n) => n.id === activeTab.nodeId)
    : undefined;
  const activeNodeStatus: WorkflowNodeStatus | undefined =
    (activeTab.nodeId ? state.app?.node_statuses?.[activeTab.nodeId]?.status : undefined) ??
    (activeTab.nodeId ? state.stageStateByTab[activeTab.id]?.node_status : undefined) ??
    activeNodeObj?.data.status;
  const activeNodeStatusMessage: string =
    (activeTab.nodeId ? state.app?.node_statuses?.[activeTab.nodeId]?.message : undefined) ??
    (activeTab.nodeId ? state.stageStateByTab[activeTab.id]?.status_message : undefined) ??
    activeNodeObj?.data.statusMessage ??
    "";

  const renderActiveWorkspace = () => {
    if (activeTab.kind === "workflow") {
      return (
        <WorkflowCanvas
          graph={displayWorkflow}
          theme={state.theme}
          openNodeIds={state.openTabs.filter((t) => t.nodeId).map((t) => t.nodeId!)}
          updatingAll={updatingAll}
          savedViewport={workflowViewportRef.current}
          onViewportChange={(vp) => {
            workflowViewportRef.current = vp;
          }}
          onGraphChange={handleGraphChange}
          onOpenNode={handleOpenNode}
          onUpdateNode={(node) => void handleUpdateNode(node.id, node.data.label)}
          onResetNode={(node) => void handleResetNode(node.id, node.data.label)}
          onUpdateAll={() => void handleUpdateAllNodes()}
          onNodeDeleted={handleNodeDeleted}
          onValidateGraph={() => void handleValidateGraph()}
          onNotify={notify}
        />
      );
    }

    const savedCamera = state.tabViewStates[activeTab.id]?.camera;

    if (activeTab.kind === "import_mesh") {
      return (
        <ImportMeshEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          activePatchSelection={state.activePatchSelection}
          measurePoints={state.measurePoints}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onSurfaceColorModeChange={(mode) => dispatch({ type: "SET_SURFACE_COLOR_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectPatch={(sel) => dispatch({ type: "SET_ACTIVE_PATCH_SELECTION", selection: sel })}
          onImportMesh={(p) => void handleImportMesh(p)}
          onRepairBaseline={() => void handleRepairBaseline()}
          onClearMesh={() =>
            activeTab.nodeId
              ? void handleResetNode(activeTab.nodeId, activeTab.title)
              : void handleResetSession(true)
          }
          onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
          onIsolatePatches={isolateMultiplePatches}
          onShowAllSurfaces={() => showAllSurfaces("solid")}
          onAddMeasurePoint={(point) => dispatch({ type: "ADD_MEASURE_POINT", point })}
          onClearMeasure={() => dispatch({ type: "CLEAR_MEASURE" })}
          onViewportContextMenu={handleViewportContextMenu}
        />
      );
    }

    if (activeTab.kind === "mesh_assembly") {
      const upstreamLabels = displayWorkflow.edges
        .filter((e) => e.target === activeTab.nodeId)
        .map((e) => displayWorkflow.nodes.find((n) => n.id === e.source)?.data.label ?? e.source);
      return (
        <MeshAssemblyEditor
          tabId={activeTab.id}
          nodeId={activeTab.nodeId}
          upstreamLabels={upstreamLabels}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
          onShowAllSurfaces={() => showAllSurfaces("solid")}
          onRenameZone={handleRenameZone}
          onViewportContextMenu={handleViewportContextMenu}
        />
      );
    }

    if (activeTab.kind === "patch_rename") {
      return (
        <PatchRenameEditor
          tabId={activeTab.id}
          nodeId={activeTab.nodeId}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          activePatchSelection={state.activePatchSelection}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectPatch={(sel) => dispatch({ type: "SET_ACTIVE_PATCH_SELECTION", selection: sel })}
          onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
          onIsolatePatch={(zoneIndex, name) =>
            dispatch({
              type: "ISOLATE_PATCH",
              zoneIndex,
              name,
              allKeys: allPatchKeys(),
              othersMode: "ghost"
            })
          }
          onShowAllSurfaces={() => showAllSurfaces("solid")}
          onViewportContextMenu={handleViewportContextMenu}
          onPatchAction={handlePatchAction}
        />
      );
    }

    if (activeTab.kind === "coordinate_system") {
      return (
        <CoordinateSystemEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onUpdateConfigSection={handleUpdateConfigSection}
        />
      );
    }

    if (activeTab.kind === "mesh_transform" || activeTab.kind === "coordinate_transform") {
      return (
        <MeshTransformEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onTransformMesh={(p) => void handleTransformMesh(p)}
        />
      );
    }

    if (activeTab.kind === "deform_mesh") {
      return (
        <DeformMeshEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={state.liveCoords}
          obstacles={state.obstacles}
          liveCpCoords={state.liveCpCoords}
          liveBlockCpCoords={state.liveBlockCpCoords}
          liveConstraints={state.liveConstraints}
          anyViolated={state.anyViolated}
          constraintsStale={state.constraintsStale}
          liveConstraintsEnabled={state.liveConstraintsEnabled}
          alpha={state.alpha}
          unitMode={state.unitMode}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          ffdEditMode={state.ffdEditMode}
          activeFfdBlockIndex={state.activeFfdBlockIndex}
          selectedCpIndices={state.selectedCpIndices}
          selectionBoxMode={state.selectionBoxMode}
          show2dFfdIn3d={state.show2dFfdIn3d}
          meridionalSliceThetaDeg={state.meridionalSliceThetaDeg}
          onMeridionalSliceThetaChange={(thetaDeg) =>
            dispatch({ type: "SET_MERIDIONAL_SLICE_THETA", thetaDeg })
          }
          soloActiveFfd={state.soloActiveFfd}
          showFfd={state.showFfd}
          showObstacles={state.showObstacles}
          negativeCells={state.negativeCells}
          showNegativeCells={state.showNegativeCells}
          maxNegativeCells={state.maxNegativeCells}
          slice={state.slice}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          selectedPatches={state.selectedPatches}
          selection={state.selection}
          lastPick={state.lastPick}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          deformRevision={state.deformRevision}
          solvedVolumeRevision={state.solvedVolumeRevision}
          lastVolumeStats={state.lastVolumeStats}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
          onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectFfdBlock={(index) => dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index })}
          onToggleSoloActiveFfd={(solo) => dispatch({ type: "SET_SOLO_ACTIVE_FFD", solo })}
          onCreateDefaultFfd={() => void handleFfdAction({ action: "create_default", n_cp: [2, 2, 2] })}
          onSelectCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            if (!state.selectedCpIndices.includes(idx)) {
              dispatch({ type: "SET_SELECTED_CP_INDICES", indices: [idx] });
            }
            dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
          }}
          onSelectCpIndices={(indices) => dispatch({ type: "SET_SELECTED_CP_INDICES", indices })}
          onCpDelta={handleCpDelta}
          onCpDragEnd={handleCpDragEnd}
          onCpsBatchDelta={handleCpsBatchDelta}
          onCpsBatchDragEnd={handleCpsBatchDragEnd}
          onCp2dDelta={handleCp2dDelta}
          onCp2dDragEnd={handleCp2dDragEnd}
          onCps2dBatchDragEnd={handleCps2dBatchDragEnd}
          onBaselineCpChange={(idx, pos) =>
            void handleFfdAction({
              action: "set_baseline_cp",
              block_index: state.activeFfdBlockIndex,
              cp_index: idx,
              position: pos
            })
          }
          onTogglePreviewIdwarp={(enabled) => void handleTogglePreviewIdwarp(enabled)}
          onToggleShowNegativeCells={(show) => dispatch({ type: "SET_SHOW_NEGATIVE_CELLS", show })}
          onMaxNegativeCellsChange={(maxCells) => void handleMaxNegativeCellsChange(maxCells)}
          onViewportContextMenu={handleViewportContextMenu}
          onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
          onClearPick={() => dispatch({ type: "SET_PICK", hit: null })}
          onUnitMode={(mode) => dispatch({ type: "SET_UNIT_MODE", mode })}
          onAlphaChange={handleAlphaChange}
          onAlphaCommit={handleAlphaCommit}
          onResetAlpha={handleResetAlpha}
          onDvAction={(b) => handleDvAction(b)}
          onConstraintAction={(b) => handleConstraintAction(b)}
          onToggleLiveConstraints={(enabled) => {
            dispatch({ type: "SET_LIVE_CONSTRAINTS", enabled });
            if (enabled && state.constraintsStale) wsRef.current?.sendEvalConstraints();
          }}
          onEvaluateConstraints={handleEvaluateConstraints}
          onPreviewScale={(scale) => {
            wsRef.current?.sendPreviewScale(scale);
          }}
          onPreviewScaleAsync={(scale) => {
            return wsRef.current ? wsRef.current.sendPreviewScaleAndWait(scale, true) : Promise.resolve();
          }}
          onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
          onUpdateConfigSection={(b) => void handleUpdateConfigSection(b)}
          onRunVolume={() => void handleRunVolume()}
          onSliceChange={(patch) => dispatch({ type: "SET_SLICE", patch })}
          onFetchSlice={() => void handleFetchSlice()}
          onOpenStress={() => dispatch({ type: "SET_STRESS_OPEN", open: true })}
          onSaveConfig={() => void handleDirectSave()}
          onSaveConfigAs={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "output/saved_config.yml");
            setPathModal("save");
          }}
          onSaveState={() => openPathModalFor("save_state", "output/deformation_state.yml")}
          onLoadState={() => openPathModalFor("load_state", "output/deformation_state.yml")}
          onExport={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.output?.directory ?? "output/gui_export");
            setPathModal("export");
          }}
        />
      );
    }

    if (activeTab.kind === "boundary_conditions") {
      return (
        <BoundaryConditionsEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          periodicGhostPreview={state.periodicGhostPreview}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onPeriodicGhostChange={(preview) => dispatch({ type: "SET_PERIODIC_GHOST", preview })}
          onNotify={notify}
          onUpdateConfigSection={handleUpdateConfigSection}
          onPatchAction={handlePatchAction}
        />
      );
    }

    if (activeTab.kind === "define_2d_ffd") {
      return (
        <Define2DFfdEditor
          tabId={activeTab.id}
          app={stageApp}
          surface={stageSurface}
          theme={state.theme}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          meridionalSliceThetaDeg={state.meridionalSliceThetaDeg}
          onMeridionalSliceThetaChange={(thetaDeg) =>
            dispatch({ type: "SET_MERIDIONAL_SLICE_THETA", thetaDeg })
          }
          activeFfdBlockIndex={state.activeFfdBlockIndex}
          hubPatches={currentWorkflow.flowpath_hub_patches ?? []}
          shroudPatches={currentWorkflow.flowpath_shroud_patches ?? []}
          busy={busy}
          onSelectFfdBlock={(index) => dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index })}
          onSelectCp={(idx) => dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } })}
          onSelectCpIndices={(indices) => dispatch({ type: "SET_SELECTED_CP_INDICES", indices })}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onFlowpathPatchesChange={handleFlowpathPatchesChange}
          onFfdAction={(b) => void handleFfdAction(b)}
          onNotify={notify}
        />
      );
    }

    if (activeTab.kind === "define_3d_ffd") {
      const stageBlocks3d = (stageApp?.ffd_blocks ?? []).filter((b) => b.dim === 3);
      const active3dBlockIndex =
        stageBlocks3d.find((b) => b.index === state.activeFfdBlockIndex)?.index ??
        stageBlocks3d[0]?.index ??
        state.activeFfdBlockIndex;
      const stageBlockCpCoords =
        stageApp?.ffd_blocks && stageApp.ffd_blocks.length > 0
          ? stageApp.ffd_blocks.map((b) => b.cp_coords)
          : state.liveBlockCpCoords;
      const stageCpCoords =
        stageApp?.ffd?.cp_coords && stageApp.ffd.cp_coords.length > 0
          ? stageApp.ffd.cp_coords
          : state.liveCpCoords;
      return (
        <Define3DFfdEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          liveCpCoords={stageCpCoords}
          liveBlockCpCoords={stageBlockCpCoords}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          activeFfdBlockIndex={active3dBlockIndex}
          soloActiveFfd={state.soloActiveFfd}
          showFfd={state.showFfd}
          selectedCpIndices={state.selectedCpIndices}
          gizmoTransformMode={state.gizmoTransformMode}
          selectionBoxMode={state.selectionBoxMode}
          show2dFfdIn3d={state.show2dFfdIn3d}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          selection={state.selection}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectFfdBlock={(index) => dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index })}
          onToggleSoloActiveFfd={(solo) => dispatch({ type: "SET_SOLO_ACTIVE_FFD", solo })}
          onSelectCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            if (!state.selectedCpIndices.includes(idx)) {
              dispatch({ type: "SET_SELECTED_CP_INDICES", indices: [idx] });
            }
            dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
          }}
          onSelectCpIndices={(indices) => dispatch({ type: "SET_SELECTED_CP_INDICES", indices })}
          onGizmoTransformModeChange={(mode) => dispatch({ type: "SET_GIZMO_TRANSFORM_MODE", mode })}
          onSelectionBoxModeChange={(mode) => dispatch({ type: "SET_SELECTION_BOX_MODE", mode })}
          onToggleShow2dFfdIn3d={(show) => dispatch({ type: "SET_SHOW_2D_FFD_IN_3D", show })}
          onBaselineCpChange={(idx, pos) =>
            void handleFfdAction({
              action: "set_baseline_cp",
              block_index: active3dBlockIndex,
              cp_index: idx,
              position: pos
            })
          }
          onBaselineCpsBatchChange={(updates) =>
            void handleFfdAction({
              action: "set_baseline_cps",
              block_index: active3dBlockIndex,
              updates
            })
          }
          onFfdAction={(b) => void handleFfdAction(b)}
          onResetCps={() => void handleResetCps()}
          onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
          onViewportContextMenu={handleViewportContextMenu}
        />
      );
    }

    if (activeTab.kind === "surface_projection") {
      return (
        <SurfaceProjectionEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onSurfaceConstraintAction={handleSurfaceConstraintAction}
        />
      );
    }

    if (activeTab.kind === "define_reference") {
      return (
        <DefineReferenceEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCoords={EMPTY_LIVE_COORDS}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          selection={state.selection}
          lastPick={state.lastPick}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
          onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
          onClearPick={() => dispatch({ type: "SET_PICK", hit: null })}
          onViewportContextMenu={handleViewportContextMenu}
          onRefGeomAction={handleRefGeomAction}
        />
      );
    }

    if (activeTab.kind === "define_design_variables") {
      const dvStageBlockCpCoords =
        state.liveBlockCpCoords.length > 0
          ? state.liveBlockCpCoords
          : (stageApp?.ffd_blocks ?? []).map((b) => b.cp_coords);
      const dvStageCpCoords =
        state.liveCpCoords.length > 0
          ? state.liveCpCoords
          : stageApp?.ffd?.cp_coords ?? [];
      return (
        <DefineDesignVariablesEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={stageApp}
          surface={stageSurface}
          liveCpCoords={dvStageCpCoords}
          liveBlockCpCoords={dvStageBlockCpCoords}
          alpha={state.alpha}
          unitMode={state.unitMode}
          renderMode={state.renderMode}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          toolMode={state.toolMode}
          activeFfdBlockIndex={state.activeFfdBlockIndex}
          selectedCpIndices={state.selectedCpIndices}
          soloActiveFfd={state.soloActiveFfd}
          showFfd={state.showFfd}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          selection={state.selection}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectFfdBlock={(index) => dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index })}
          onToggleSoloActiveFfd={(solo) => dispatch({ type: "SET_SOLO_ACTIVE_FFD", solo })}
          onSelectCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            if (!state.selectedCpIndices.includes(idx)) {
              dispatch({ type: "SET_SELECTED_CP_INDICES", indices: [idx] });
            }
          }}
          onSelectCpIndices={(indices) => dispatch({ type: "SET_SELECTED_CP_INDICES", indices })}
          onUnitMode={(mode) => dispatch({ type: "SET_UNIT_MODE", mode })}
          onAlphaChange={handleAlphaChange}
          onAlphaCommit={handleAlphaCommit}
          onDvAction={(b) => handleDvAction(b)}
          onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
          onViewportContextMenu={handleViewportContextMenu}
          onNotify={notify}
        />
      );
    }

    return (
      <DefineConstraintsEditor
        tabId={activeTab.id}
        theme={state.theme}
        app={stageApp}
        surface={stageSurface}
        obstacles={state.obstacles}
        liveConstraints={state.liveConstraints}
        anyViolated={state.anyViolated}
        constraintsStale={state.constraintsStale}
        liveConstraintsEnabled={state.liveConstraintsEnabled}
        renderMode={state.renderMode}
        projectionMode={state.projectionMode}
        showGrid={state.showGrid}
        showAxes={state.showAxes}
        surfaceColorMode={state.surfaceColorMode}
        toolMode={state.toolMode}
        showObstacles={state.showObstacles}
        cameraFitKey={state.cameraFitKey}
        initialCamera={savedCamera}
        globalSurfaceMode={state.globalSurfaceMode}
        surfaceModes={state.surfaceModes}
        hiddenKeys={state.hiddenKeys}
        selection={state.selection}
        lastPick={state.lastPick}
        evalMs={state.evalMs}
        toastInfo={state.toastInfo}
        busy={busy}
        onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
        onRenderModeChange={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
        onCameraChange={handleTabCameraChange}
        onFitView={handleFitView}
        onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
        onClearPick={() => dispatch({ type: "SET_PICK", hit: null })}
        onToggleLiveConstraints={(enabled) => {
          dispatch({ type: "SET_LIVE_CONSTRAINTS", enabled });
          if (enabled && state.constraintsStale) wsRef.current?.sendEvalConstraints();
        }}
        onEvaluateConstraints={handleEvaluateConstraints}
        onConstraintAction={(b) => handleConstraintAction(b)}
        onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
        onViewportContextMenu={handleViewportContextMenu}
      />
    );
  };

  return (
    <FluentProvider theme={state.theme === "dark" ? cadDarkTheme : cadLightTheme}>
      <div className="app-shell" data-theme={state.theme}>
        <MenuBar
          hasConfig={Boolean(state.app && state.app.zones.length > 0)}
          canUndo={canUndo}
          canRedo={canRedo}
          theme={state.theme}
          projectionMode={state.projectionMode}
          showGrid={state.showGrid}
          showAxes={state.showAxes}
          showFeatureEdges={state.showFeatureEdges}
          surfaceColorMode={state.surfaceColorMode}
          isRecording={isRecording}
          recordedStepsCount={recordedCount}
          onNewBlankWorkflow={() => void handleResetSession(false)}
          onOpenConfig={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "examples/SimpleEllipsoid/config.yml");
            setPathModal("load");
          }}
          onSaveConfig={() => void handleDirectSave()}
          onSaveConfigAs={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "output/saved_config.yml");
            setPathModal("save");
          }}
          onSaveState={() => openPathModalFor("save_state", "output/deformation_state.yml")}
          onLoadState={() => openPathModalFor("load_state", "output/deformation_state.yml")}
          onExport={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.output?.directory ?? "output/gui_export");
            setPathModal("export");
          }}
          onUndo={() => void handleUndo()}
          onRedo={() => void handleRedo()}
          onSetProjectionMode={(mode) => dispatch({ type: "SET_PROJECTION_MODE", mode })}
          onToggleShowGrid={() => dispatch({ type: "SET_SHOW_GRID", show: !state.showGrid })}
          onToggleShowAxes={() => dispatch({ type: "SET_SHOW_AXES", show: !state.showAxes })}
          onToggleShowFeatureEdges={() =>
            dispatch({ type: "SET_SHOW_FEATURE_EDGES", show: !state.showFeatureEdges })
          }
          onSetSurfaceColorMode={(mode) => dispatch({ type: "SET_SURFACE_COLOR_MODE", mode })}
          onStartRecording={handleStartRecording}
          onStopAndSaveScript={handleStopAndSaveScript}
          onLoadReplayScript={() => openPathModalFor("load_script", "output/mesh_amoeba_journal.js")}
          onToggleTheme={() => dispatch({ type: "TOGGLE_THEME" })}
        />

        {/* Chrome-Style Connected & Draggable Tab Bar (Pinned Tab 0: Workflow + Reorderable Node Tabs) */}
        <nav
          className="workbench-tabbar"
          role="tablist"
          aria-label="Workbench Tabs"
          data-active-kind={activeTab.kind}
        >
          {state.openTabs.map((tab, idx) => {
            const isActive = tab.id === activeTab.id;
            const isDragging = dragTabIdx === idx;
            const isDropBefore =
              dropTabIdx === idx && dragTabIdx !== null && dragTabIdx > idx && idx >= 1;
            const isDropAfter =
              dropTabIdx === idx && dragTabIdx !== null && dragTabIdx < idx && idx >= 1;
            return (
              <div
                key={tab.id}
                ref={(el) => {
                  tabElRefs.current[tab.id] = el;
                }}
                role="tab"
                aria-selected={isActive}
                draggable={!tab.pinned && idx >= 1}
                className={[
                  "workbench-tab",
                  tab.pinned ? "pinned" : "",
                  isActive ? "active" : "",
                  isDragging ? "dragging" : "",
                  isDropBefore ? "drag-over-before" : "",
                  isDropAfter ? "drag-over-after" : ""
                ]
                  .filter(Boolean)
                  .join(" ")}
                onClick={() => {
                  dispatch({ type: "OPEN_OR_FOCUS_TAB", tab });
                  if (recorderRef.current.isRecording() && tab.id !== activeTab.id) {
                    recorderRef.current.record(
                      { label: `Focus tab ${tab.title}`, nodeId: tab.nodeId },
                      "focusTab",
                      tab.id
                    );
                  }
                }}
                onDragStart={(e) => {
                  if (tab.pinned || idx < 1) {
                    e.preventDefault();
                    return;
                  }
                  setDragTabIdx(idx);
                  e.dataTransfer.effectAllowed = "move";
                  e.dataTransfer.setData("text/plain", String(idx));
                }}
                onDragOver={(e) => {
                  if (dragTabIdx === null || tab.pinned || idx < 1) return;
                  e.preventDefault();
                  e.dataTransfer.dropEffect = "move";
                  if (dropTabIdx !== idx) setDropTabIdx(idx);
                }}
                onDragLeave={() => {
                  if (dropTabIdx === idx) setDropTabIdx(null);
                }}
                onDrop={(e) => {
                  e.preventDefault();
                  if (dragTabIdx !== null && idx >= 1 && dragTabIdx !== idx) {
                    dispatch({ type: "REORDER_TABS", fromIndex: dragTabIdx, toIndex: idx });
                  }
                  setDragTabIdx(null);
                  setDropTabIdx(null);
                }}
                onDragEnd={() => {
                  setDragTabIdx(null);
                  setDropTabIdx(null);
                }}
              >
                {tab.pinned && <Flow16Regular />}
                <span className="workbench-tab-title" title={tab.title}>
                  {tab.title}
                </span>
                {!tab.pinned && (
                  <button
                    type="button"
                    className="workbench-tab-close"
                    aria-label={`Close ${tab.title}`}
                    onClick={(e) => {
                      e.stopPropagation();
                      dispatch({ type: "CLOSE_TAB", tabId: tab.id });
                    }}
                  >
                    <Dismiss12Regular />
                  </button>
                )}
              </div>
            );
          })}
        </nav>

        <div className="workspace">
          {state.wsStatus === "disconnected" && (
            <div className="ws-disconnect-banner mica-surface" role="alert">
              <span className="status-dot err" />
              <span>Backend disconnected — reconnecting...</span>
            </div>
          )}
          {activeTab.nodeId && activeNodeStatus === "outdated" && (
            <div className="stage-outdated-bar" role="status">
              <span>Upstream changed — stage is outdated</span>
              <Button
                size="small"
                appearance="primary"
                className="fluent-cta-btn"
                icon={<ArrowSync16Regular />}
                disabled={busy}
                onClick={() => void handleUpdateNode(activeTab.nodeId!, activeTab.title)}
              >
                Update
              </Button>
            </div>
          )}
          {activeTab.nodeId && activeNodeStatus === "error" && (
            <div className="stage-error-bar" role="alert">
              <span
                className="stage-error-bar-text"
                title={activeNodeStatusMessage || "Stage error"}
              >
                {activeNodeStatusMessage ||
                  "Stage failed — check upstream inputs or patch definitions."}
              </span>
              <Button
                size="small"
                appearance="secondary"
                icon={<ArrowSync16Regular />}
                disabled={busy}
                onClick={() => void handleUpdateNode(activeTab.nodeId!, activeTab.title)}
              >
                Retry
              </Button>
            </div>
          )}
          {renderActiveWorkspace()}
          <ReplayStepperBar
            state={replayState}
            onRestart={() => void playerRef.current?.restart()}
            onStepBack={() => void playerRef.current?.stepBack()}
            onTogglePlay={() => {
              const p = playerRef.current;
              if (!p) return;
              if (replayState.playing) p.pause();
              else p.play();
            }}
            onStepForward={() => void playerRef.current?.stepForward()}
            onJumpToStep={(step) => void playerRef.current?.stepTo(step)}
            onJumpToEnd={() => void playerRef.current?.stepTo(replayState.totalSteps)}
            onSpeedChange={(speed: ReplaySpeed) => playerRef.current?.setSpeed(speed)}
            onExit={() => playerRef.current?.exit()}
          />
        </div>

        {/* Top-End Fluent Toast Notifications positioned below MenuBar + CommandBar */}
        <Toaster
          toasterId={toasterId}
          position="top-end"
          offset={{ vertical: 86, horizontal: 16 }}
        />

        {/* Viewport Context Menu */}
        <ContextMenu
          menu={contextMenu}
          hasLastPick={state.lastPick !== null}
          readOnly={activeTab.kind === "import_mesh"}
          onClose={() => setContextMenu(null)}
          onFitView={handleFitView}
          onClearPick={() => dispatch({ type: "SET_PICK", hit: null })}
          onSetPatchVisibility={setPatchVisibilities}
          onSetZoneVisibility={(zoneIndex, mode) =>
            dispatch({ type: "SET_SURFACE_MODE", key: `zone:${zoneIndex}`, mode })
          }
          onIsolatePatch={(zoneIndex, name) =>
            dispatch({
              type: "ISOLATE_PATCH",
              zoneIndex,
              name,
              allKeys: allPatchKeys(),
              othersMode: "ghost"
            })
          }
          onSetPatchRole={(zoneIndex, patchNames, role) =>
            void handlePatchAction({
              zone_index: zoneIndex,
              action: "set_bc",
              patch_names: patchNames,
              kind: role === "moving" ? "wall" : role === "symmetry" ? "symmetry" : role === "internal" ? "internal" : role === "periodic" ? "periodic" : "boundary",
              motion: role === "moving" ? "deform" : role === "symmetry" ? "slide" : role === "free" || role === "internal" || role === "periodic" ? "free" : "fixed"
            })
          }
          onCreateRefAtPoint={(kind, point, normal) =>
            void handleCreateRefAtPoint(kind, point, normal, "")
          }
          onResetCp={handleResetSingleCp}
          onCreateDvOnCp={(idx) => {
            const activeBlk =
              state.app?.ffd_blocks?.find((b) => b.index === state.activeFfdBlockIndex) ??
              state.app?.ffd_blocks?.[0];
            const globalIdx = idx + Math.max(0, activeBlk?.cp_offset ?? 0);
            void handleDvAction({
              action: "create",
              name: "",
              kind: "bare_cp",
              type: "bare_cp",
              target_indices: [globalIdx],
              components: [1, 2, 3],
              scale: 0.1,
              bounds: [-1, 1]
            });
          }}
          onFocusCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
          }}
          onToggleVisibilityKey={(key) => dispatch({ type: "TOGGLE_VISIBILITY", key })}
          onFocusRefGeom={(name) => dispatch({ type: "SET_SELECTION", selection: { kind: "ref_geom", name } })}
          onDeleteRefGeom={(name) => void handleDeleteRefGeom(name)}
          onFocusObstacle={(index) =>
            dispatch({ type: "SET_SELECTION", selection: { kind: "obstacle", index } })
          }
          onCreateDefaultFfd={() => void handleFfdAction({ action: "create_default", n_cp: [2, 2, 2] })}
          onResetCps={() => void handleResetCps()}
          onDeleteFfd={() => void handleFfdAction({ action: "delete" })}
          onDeleteDv={(name) => void handleDvAction({ action: "delete", name })}
          onEvaluateConstraints={handleEvaluateConstraints}
          onDeleteConstraint={(name) => void handleConstraintAction({ action: "delete", name })}
          onShowAllSurfaces={showAllSurfaces}
          onSetToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
        />

        {/* Stress Test Dialog */}
        <StressPanel
          open={state.stressOpen}
          samples={state.stressSamples}
          running={stressRunning}
          onClose={() => dispatch({ type: "SET_STRESS_OPEN", open: false })}
          onRun={(p) => void handleRunStress(p)}
          onPreviewSample={(sampleAlpha) => {
            dispatch({ type: "SET_ALPHA_LOCAL", alpha: sampleAlpha, pushHistory: true });
            wsRef.current?.sendAlpha(sampleAlpha, true);
            flashInfo("Previewing perturbation sample in 3D.");
          }}
        />

        {/* Open / Save YAML / Export Path Dialog with Browse... */}
        <Dialog
          open={pathModal !== null}
          onOpenChange={(_, data) => {
            if (!data.open) setPathModal(null);
          }}
        >
          <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 480, width: "92vw" }}>
            <DialogBody>
              <DialogTitle>
                {pathModal === "load"
                  ? "Open YAML Configuration"
                  : pathModal === "save"
                    ? "Save YAML Configuration"
                    : pathModal === "save_state"
                      ? "Save Deformation State (YAML)"
                      : pathModal === "load_state"
                        ? "Load Deformation State (YAML)"
                        : pathModal === "save_script"
                          ? "Save Recorded Journal Script (.js)"
                          : pathModal === "load_script"
                            ? "Load Journal Script (.js)"
                            : "Export Deformed Mesh (CGNS / VTK)"}
              </DialogTitle>
              <DialogContent>
                <div className="field-stack">
                  <Label size="small" weight="semibold">
                    {pathModal === "export"
                      ? "Output Directory"
                      : pathModal === "save_script" || pathModal === "load_script"
                        ? "Script File Path"
                        : pathModal === "save_state" || pathModal === "load_state"
                          ? "Deformation State File Path"
                          : "Configuration File Path"}
                  </Label>
                  <div className="path-row">
                    <Input
                      size="small"
                      style={{ flex: 1 }}
                      autoFocus
                      value={modalPath}
                      onChange={(_, d) => setModalPath(d.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") void handlePathSubmit();
                      }}
                    />
                    <Button
                      size="small"
                      appearance="secondary"
                      icon={<FolderOpen16Regular />}
                      onClick={() => void handleBrowsePathModal()}
                    >
                      Browse...
                    </Button>
                  </div>
                  {pathPickerNote && (
                    <div className="hint-text" style={{ color: "var(--cad-warn)" }}>
                      {pathPickerNote}
                    </div>
                  )}
                </div>
              </DialogContent>
              <DialogActions>
                <Button size="small" appearance="secondary" onClick={() => setPathModal(null)}>
                  Cancel
                </Button>
                <Button
                  size="small"
                  appearance="primary"
                  disabled={!modalPath.trim() || busy}
                  onClick={() => void handlePathSubmit()}
                >
                  Confirm
                </Button>
              </DialogActions>
            </DialogBody>
          </DialogSurface>
        </Dialog>
      </div>
    </FluentProvider>
  );
}
