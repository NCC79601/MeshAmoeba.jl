import { useCallback, useEffect, useId, useReducer, useRef, useState } from "react";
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
  Dismiss12Regular,
  Flow16Regular,
  FolderOpen16Regular
} from "@fluentui/react-icons";
import { api, DeformSocketClient } from "./api/client";
import type {
  EditorTab,
  PickedSurfaceHit,
  SelectedPatchRef,
  TabCameraState,
  Vec3,
  ViewportContextTarget,
  VisibilityMode,
  WorkflowEdgeStyle,
  WorkflowGraph,
  WorkflowNode
} from "./api/types";
import { ContextMenu, type ContextMenuState } from "./components/ContextMenu";
import { MenuBar } from "./components/MenuBar";
import { MeshImportDialog } from "./components/MeshImportDialog";
import { StressPanel } from "./components/StressPanel";
import { CompatNodeEditor } from "./components/editors/CompatNodeEditor";
import { CoordinateTransformEditor } from "./components/editors/CoordinateTransformEditor";
import { DeformMeshEditor } from "./components/editors/DeformMeshEditor";
import { ImportMeshEditor } from "./components/editors/ImportMeshEditor";
import { MeshAssemblyDialog } from "./components/editors/MeshAssemblyDialog";
import { PatchRenameEditor } from "./components/editors/PatchRenameEditor";
import { guiReducer, initialStoreState } from "./state/store";
import { cadDarkTheme, cadLightTheme } from "./theme/cadTheme";
import { WorkflowCanvas } from "./workflow/WorkflowCanvas";
import { NODE_CATALOG_BY_KIND } from "./workflow/nodeCatalog";

type PathModalMode = null | "load" | "save" | "export";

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
  const toasterId = useId();
  const { dispatchToast } = useToastController(toasterId);

  const [pathModal, setPathModal] = useState<PathModalMode>(null);
  const [modalPath, setModalPath] = useState("");
  const [pathPickerNote, setPathPickerNote] = useState<string | null>(null);
  const [meshImportOpen, setMeshImportOpen] = useState(false);
  const [meshAssemblyOpen, setMeshAssemblyOpen] = useState(false);
  const [contextMenu, setContextMenu] = useState<ContextMenuState | null>(null);
  const [pickerRequestSeq, setPickerRequestSeq] = useState(0);
  const [autoLayoutRequestSeq, setAutoLayoutRequestSeq] = useState(0);
  const [busy, setBusy] = useState(false);
  const [stressRunning, setStressRunning] = useState(false);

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

  // Debounced persistence of workflow graph to backend state
  const handleGraphChange = useCallback((next: WorkflowGraph) => {
    dispatch({ type: "SET_WORKFLOW", workflow: next });
    if (workflowSaveTimerRef.current !== null) {
      window.clearTimeout(workflowSaveTimerRef.current);
    }
    workflowSaveTimerRef.current = window.setTimeout(() => {
      workflowSaveTimerRef.current = null;
      void api.saveWorkflowState(next).catch(() => undefined);
    }, 300);
  }, []);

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

  const handleOpenNode = useCallback((node: WorkflowNode) => {
    const spec = NODE_CATALOG_BY_KIND[node.type];
    if (spec?.opensDialog || node.type === "mesh_assembly") {
      setMeshAssemblyOpen(true);
      return;
    }
    const tab: EditorTab = {
      id: `node:${node.id}`,
      kind: node.type,
      title: node.data.label || spec?.title || node.type,
      nodeId: node.id
    };
    dispatch({ type: "OPEN_OR_FOCUS_TAB", tab });
    if (node.type === "patch_rename") {
      dispatch({ type: "SET_TOOL_MODE", mode: "select" });
    } else if (node.type === "import_mesh") {
      dispatch({ type: "SET_TOOL_MODE", mode: "orbit" });
    } else if (node.type === "define_2d_ffd" || node.type === "define_3d_ffd") {
      dispatch({ type: "SET_SELECTION", selection: { kind: "ffd" } });
    }
  }, []);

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

  // Fast WS deformation channel
  const handleAlphaChange = useCallback(
    (nextAlpha: number[]) => {
      dispatch({ type: "SET_ALPHA_LOCAL", alpha: nextAlpha, pushHistory: true });
      wsRef.current?.sendAlpha(nextAlpha, state.liveConstraintsEnabled);
    },
    [state.liveConstraintsEnabled]
  );

  const handleAlphaCommit = useCallback(
    (nextAlpha: number[]) => {
      if (!state.liveConstraintsEnabled) {
        wsRef.current?.sendAlpha(nextAlpha, true);
      }
    },
    [state.liveConstraintsEnabled]
  );

  const handleCpDelta = useCallback(
    (idx1Based: number, delta: Vec3) => {
      wsRef.current?.sendCpDelta(
        idx1Based,
        delta,
        state.liveConstraintsEnabled,
        state.activeFfdBlockIndex
      );
    },
    [state.liveConstraintsEnabled, state.activeFfdBlockIndex]
  );

  const handleCpDragEnd = useCallback(
    (idx1Based: number, delta: Vec3) => {
      if (!state.liveConstraintsEnabled) {
        wsRef.current?.sendCpDelta(idx1Based, delta, true, state.activeFfdBlockIndex);
      }
    },
    [state.liveConstraintsEnabled, state.activeFfdBlockIndex]
  );

  const handleResetSingleCp = useCallback(
    (idx1Based: number) => {
      wsRef.current?.sendCpDelta(idx1Based, [0, 0, 0], true, state.activeFfdBlockIndex);
      flashInfo(`Reset control point #${idx1Based}.`);
    },
    [flashInfo, state.activeFfdBlockIndex]
  );

  const handleEvaluateConstraints = useCallback(() => {
    wsRef.current?.sendEvalConstraints();
  }, []);

  const handleResetAlpha = useCallback(() => {
    wsRef.current?.sendReset();
    flashInfo("Reset design variables to baseline.");
  }, [flashInfo]);

  // File / YAML / Mesh operations
  const handleBrowsePathModal = async () => {
    if (!pathModal) return;
    setPathPickerNote(null);
    try {
      const mode =
        pathModal === "load" ? "open_file" : pathModal === "save" ? "save_file" : "open_dir";
      const res = await api.pickPath({
        mode,
        title:
          pathModal === "load"
            ? "Open YAML Configuration"
            : pathModal === "save"
              ? "Save YAML Configuration"
              : "Select Export Directory",
        extensions: pathModal === "export" ? [] : ["yml", "yaml"],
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

  const handlePathSubmit = async () => {
    const trimmed = modalPath.trim();
    if (!trimmed || !pathModal) return;
    setPathModal(null);
    if (pathModal === "load" || pathModal === "save") {
      cancelPendingWorkflowSave();
    }
    setBusy(true);
    try {
      if (pathModal === "load") {
        const next = await api.loadConfig(trimmed);
        dispatch({ type: "RESET_SESSION_UI" });
        dispatch({ type: "SET_APP_STATE", payload: next });
        await syncWorkflowAfterLoad(next.workflow, next.zones.length > 0);
        await refreshBinaryAssets(next.obstacles.map((o) => o.index), true);
        notify("success", "Configuration Loaded", trimmed);
      } else if (pathModal === "save") {
        const res = await api.saveConfig(trimmed, true, currentWorkflow);
        notify("success", "YAML Saved", `Saved configuration to ${res.path}`);
      } else if (pathModal === "export") {
        const res = await api.exportOutputs(trimmed);
        notify("success", "Export Complete", `Wrote ${res.files.length} file(s).`);
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleImportMesh = async (params: { paths: string[]; unit: string; append: boolean }) => {
    cancelPendingWorkflowSave();
    setBusy(true);
    try {
      const next = await api.importMesh(params);
      setMeshImportOpen(false);
      if (!params.append) {
        dispatch({ type: "RESET_SESSION_UI" });
      }
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), !params.append);
      // If workflow canvas is blank, synthesize an initial starter pipeline cleanly.
      if (currentWorkflow.nodes.length === 0) {
        await syncWorkflowAfterLoad(null, next.zones.length > 0);
      }
      notify("success", "Mesh Imported", `${next.zones.length} zone(s) loaded.`);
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
    setBusy(true);
    try {
      const next = await api.transformMesh(payload);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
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
    action: "set_role" | "rename_alias" | "batch_alias_prefix";
    patch_names: string[];
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
  }): Promise<boolean> => {
    setBusy(true);
    try {
      const next = await api.patchAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
      if (body.action === "rename_alias" && body.new_name) {
        dispatch({
          type: "SET_ACTIVE_PATCH_SELECTION",
          selection: { zoneIndex: body.zone_index, patchName: body.new_name }
        });
      } else if (body.action === "batch_alias_prefix") {
        dispatch({ type: "SET_ACTIVE_PATCH_SELECTION", selection: null });
      }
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
  }) => {
    setBusy(true);
    try {
      const next = await api.updateConfigSection(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      notify("success", "Settings Updated", `Saved ${body.section.replace(/_/g, " ")}.`);
    } catch (err) {
      reportError(err);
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
    try {
      const next = await api.refGeomAction({
        action: "create",
        name: name.trim(),
        kind,
        origin: point,
        vector: normal
      });
      dispatch({ type: "SET_APP_STATE", payload: next });
      flashInfo(`Created ${kind} reference geometry.`);
    } catch (err) {
      reportError(err);
    }
  };

  const handleCreateRefFromPick = async (kind: "point" | "axis" | "plane", name: string) => {
    const hit: PickedSurfaceHit | null = state.lastPick;
    if (!hit) return;
    await handleCreateRefAtPoint(kind, hit.point, hit.normal, name);
    dispatch({ type: "SET_PICK", hit: null });
  };

  const handleDeleteRefGeom = async (name: string) => {
    try {
      const next = await api.refGeomAction({ action: "delete", name });
      dispatch({ type: "SET_APP_STATE", payload: next });
    } catch (err) {
      reportError(err);
    }
  };

  const handleFfdAction = async (body: Record<string, unknown>) => {
    setBusy(true);
    try {
      const next = await api.ffdAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
      const act = String(body.action ?? "");
      if (act === "create_block" && next.ffd_blocks && next.ffd_blocks.length > 0) {
        const lastIdx = next.ffd_blocks[next.ffd_blocks.length - 1].index;
        dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index: lastIdx });
      }
      flashInfo(`FFD ${act.replace(/_/g, " ")} completed.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleResetCps = async () => {
    try {
      const next = await api.ffdAction({ action: "reset_cps" });
      dispatch({ type: "SET_APP_STATE", payload: next });
      wsRef.current?.sendAlpha(next.alpha, true);
      flashInfo("Control points reset.");
    } catch (err) {
      reportError(err);
    }
  };

  const handleDvAction = async (body: Record<string, unknown>): Promise<boolean> => {
    setBusy(true);
    try {
      const next = await api.dvAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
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
    setBusy(true);
    try {
      const next = await api.surfaceConstraintAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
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
    setBusy(true);
    try {
      const next = await api.constraintAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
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
    setBusy(true);
    try {
      const res = await api.runVolume();
      dispatch({ type: "SET_QUALITY", quality: res.quality });
      const surface = await api.fetchSurfaceMesh();
      dispatch({ type: "SET_SURFACE", surface, fitCamera: false });
      notify("success", "Volume Deformation Complete", "Mesh quality metrics updated.");
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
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

  const activeTab: EditorTab =
    state.openTabs.find((t) => t.id === state.activeTabId) ?? state.openTabs[0];

  const handleTabCameraChange = useCallback(
    (cam: TabCameraState) => {
      dispatch({ type: "SET_TAB_CAMERA", tabId: activeTab.id, camera: cam });
    },
    [activeTab.id]
  );

  const renderActiveWorkspace = () => {
    if (activeTab.kind === "workflow") {
      return (
        <WorkflowCanvas
          graph={currentWorkflow}
          theme={state.theme}
          pickerRequestSeq={pickerRequestSeq}
          autoLayoutRequestSeq={autoLayoutRequestSeq}
          onGraphChange={handleGraphChange}
          onOpenNode={handleOpenNode}
          onQuickImportMesh={() => setMeshImportOpen(true)}
          onQuickOpenConfig={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "examples/SimpleEllipsoid/config.yml");
            setPathModal("load");
          }}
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
          app={state.app}
          surface={state.surface}
          liveCoords={state.liveCoords}
          renderMode={state.renderMode}
          toolMode={state.toolMode}
          cameraFitKey={state.cameraFitKey}
          initialCamera={savedCamera}
          globalSurfaceMode={state.globalSurfaceMode}
          surfaceModes={state.surfaceModes}
          hiddenKeys={state.hiddenKeys}
          measurePoints={state.measurePoints}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
          busy={busy}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onImportMesh={(p) => void handleImportMesh(p)}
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
          onAddMeasurePoint={(point) => dispatch({ type: "ADD_MEASURE_POINT", point })}
          onClearMeasure={() => dispatch({ type: "CLEAR_MEASURE" })}
          onViewportContextMenu={handleViewportContextMenu}
        />
      );
    }

    if (activeTab.kind === "patch_rename") {
      return (
        <PatchRenameEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={state.app}
          surface={state.surface}
          liveCoords={state.liveCoords}
          renderMode={state.renderMode}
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
          onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectPatch={(sel) => dispatch({ type: "SET_ACTIVE_PATCH_SELECTION", selection: sel })}
          onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
          onShowAllSurfaces={() => showAllSurfaces("solid")}
          onViewportContextMenu={handleViewportContextMenu}
          onPatchAction={handlePatchAction}
        />
      );
    }

    if (activeTab.kind === "coordinate_transform") {
      return (
        <CoordinateTransformEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={state.app}
          surface={state.surface}
          liveCoords={state.liveCoords}
          renderMode={state.renderMode}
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
          onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onViewportContextMenu={handleViewportContextMenu}
          onTransformMesh={(p) => void handleTransformMesh(p)}
          onUpdateConfigSection={(b) => void handleUpdateConfigSection(b)}
        />
      );
    }

    if (activeTab.kind === "deform_mesh") {
      return (
        <DeformMeshEditor
          tabId={activeTab.id}
          theme={state.theme}
          app={state.app}
          surface={state.surface}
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
          toolMode={state.toolMode}
          ffdEditMode={state.ffdEditMode}
          activeFfdBlockIndex={state.activeFfdBlockIndex}
          soloActiveFfd={state.soloActiveFfd}
          showFfd={state.showFfd}
          showObstacles={state.showObstacles}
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
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
          onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
          onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
          onCameraChange={handleTabCameraChange}
          onFitView={handleFitView}
          onSelectFfdBlock={(index) => dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index })}
          onToggleSoloActiveFfd={(solo) => dispatch({ type: "SET_SOLO_ACTIVE_FFD", solo })}
          onCreateDefaultFfd={() => void handleFfdAction({ action: "create_default", n_cp: [2, 2, 2] })}
          onSelectCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
          }}
          onCpDelta={handleCpDelta}
          onCpDragEnd={handleCpDragEnd}
          onBaselineCpChange={(idx, pos) =>
            void handleFfdAction({
              action: "set_baseline_cp",
              block_index: state.activeFfdBlockIndex,
              cp_index: idx,
              position: pos
            })
          }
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
          onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
          onUpdateConfigSection={(b) => void handleUpdateConfigSection(b)}
          onRunVolume={() => void handleRunVolume()}
          onSliceChange={(patch) => dispatch({ type: "SET_SLICE", patch })}
          onFetchSlice={() => void handleFetchSlice()}
          onOpenStress={() => dispatch({ type: "SET_STRESS_OPEN", open: true })}
          onSaveConfig={() => void handleDirectSave()}
          onExport={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.output?.directory ?? "output/gui_export");
            setPathModal("export");
          }}
        />
      );
    }

    // Phase 3B / 3C compatibility wrapper around Phase 2B editors
    return (
      <CompatNodeEditor
        tabId={activeTab.id}
        nodeKind={activeTab.kind}
        title={activeTab.title}
        theme={state.theme}
        app={state.app}
        surface={state.surface}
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
        toolMode={state.toolMode}
        ffdEditMode={state.ffdEditMode}
        activeFfdBlockIndex={state.activeFfdBlockIndex}
        soloActiveFfd={state.soloActiveFfd}
        showFfd={state.showFfd}
        showObstacles={state.showObstacles}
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
        onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
        onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
        onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
        onCameraChange={handleTabCameraChange}
        onFitView={handleFitView}
        onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
        onSelectFfdBlock={(index) => {
          dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index });
          dispatch({ type: "SET_SELECTION", selection: { kind: "ffd_block", index } });
        }}
        onFfdEditMode={(mode) => {
          dispatch({ type: "SET_FFD_EDIT_MODE", mode });
          if (mode === "baseline") dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
        }}
        onFfdAction={(b) => void handleFfdAction(b)}
        onResetCps={() => void handleResetCps()}
        onSelectCp={(idx) => {
          dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
          dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
        }}
        onCpDelta={handleCpDelta}
        onCpDragEnd={handleCpDragEnd}
        onBaselineCpChange={(idx, pos) =>
          void handleFfdAction({
            action: "set_baseline_cp",
            block_index: state.activeFfdBlockIndex,
            cp_index: idx,
            position: pos
          })
        }
        onViewportContextMenu={handleViewportContextMenu}
        onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
        onClearPick={() => dispatch({ type: "SET_PICK", hit: null })}
        onCreateRefFromPick={(kind, name) => void handleCreateRefFromPick(kind, name)}
        onDeleteRefGeom={(name) => void handleDeleteRefGeom(name)}
        onUnitMode={(mode) => dispatch({ type: "SET_UNIT_MODE", mode })}
        onAlphaChange={handleAlphaChange}
        onAlphaCommit={handleAlphaCommit}
        onDvAction={(b) => handleDvAction(b)}
        onSurfaceConstraintAction={(b) => handleSurfaceConstraintAction(b)}
        onConstraintAction={(b) => handleConstraintAction(b)}
        onToggleLiveConstraints={(enabled) => {
          dispatch({ type: "SET_LIVE_CONSTRAINTS", enabled });
          if (enabled && state.constraintsStale) wsRef.current?.sendEvalConstraints();
        }}
        onEvaluateConstraints={handleEvaluateConstraints}
        onUpdateConfigSection={(b) => void handleUpdateConfigSection(b)}
      />
    );
  };

  return (
    <FluentProvider theme={state.theme === "dark" ? cadDarkTheme : cadLightTheme}>
      <div className="app-shell" data-theme={state.theme}>
        <MenuBar
          wsStatus={state.wsStatus}
          evalMs={state.evalMs}
          anyViolated={state.anyViolated}
          constraintsStale={state.constraintsStale}
          hasConfig={Boolean(state.app && state.app.zones.length > 0)}
          theme={state.theme}
          edgeStyle={currentWorkflow.edge_style}
          onNewBlankWorkflow={() => {
            handleGraphChange(EMPTY_WORKFLOW);
            dispatch({
              type: "OPEN_OR_FOCUS_TAB",
              tab: { id: "workflow", kind: "workflow", title: "Workflow", pinned: true }
            });
            notify("info", "New Blank Workflow", "Double-click anywhere on the canvas to add components.");
          }}
          onImportMesh={() => setMeshImportOpen(true)}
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
          onExport={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.output?.directory ?? "output/gui_export");
            setPathModal("export");
          }}
          onAddComponent={() => {
            dispatch({
              type: "OPEN_OR_FOCUS_TAB",
              tab: { id: "workflow", kind: "workflow", title: "Workflow", pinned: true }
            });
            setPickerRequestSeq((s) => s + 1);
          }}
          onAutoLayout={() => {
            dispatch({
              type: "OPEN_OR_FOCUS_TAB",
              tab: { id: "workflow", kind: "workflow", title: "Workflow", pinned: true }
            });
            setAutoLayoutRequestSeq((s) => s + 1);
          }}
          onSetEdgeStyle={(style: WorkflowEdgeStyle) =>
            handleGraphChange({ ...currentWorkflow, edge_style: style })
          }
          onValidateGraph={() => void handleValidateGraph()}
          onSyncFromYaml={() => void syncWorkflowAfterLoad(null, (state.app?.zones.length ?? 0) > 0)}
          onToggleTheme={() => dispatch({ type: "TOGGLE_THEME" })}
        />

        {/* Persistent Tab Bar (Pinned Tab 0: Workflow + Closable Node Tabs) */}
        <nav className="workbench-tabbar" role="tablist" aria-label="Workbench Tabs">
          {state.openTabs.map((tab) => {
            const isActive = tab.id === activeTab.id;
            return (
              <div
                key={tab.id}
                role="tab"
                aria-selected={isActive}
                className={`workbench-tab ${isActive ? "active" : ""}`}
                onClick={() => dispatch({ type: "OPEN_OR_FOCUS_TAB", tab })}
              >
                {tab.pinned && <Flow16Regular />}
                <span>{tab.title}</span>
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

        <div className="workspace">{renderActiveWorkspace()}</div>

        {/* Top-End Fluent Toast Notifications */}
        <Toaster toasterId={toasterId} position="top-end" />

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
              action: "set_role",
              patch_names: patchNames,
              role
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

        {/* Mesh Assembly Centered Faded-Backdrop Dialog */}
        <MeshAssemblyDialog
          open={meshAssemblyOpen}
          zones={state.app?.zones ?? []}
          busy={busy}
          onClose={() => setMeshAssemblyOpen(false)}
          onAppendMesh={(params) => void handleImportMesh(params)}
        />

        {/* CGNS Import Dialog */}
        <MeshImportDialog
          open={meshImportOpen}
          hasExistingConfig={Boolean(state.app && state.app.zones.length > 0)}
          importing={busy}
          onClose={() => setMeshImportOpen(false)}
          onImport={(params) => void handleImportMesh(params)}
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
                    : "Export Deformed Mesh (CGNS / VTK)"}
              </DialogTitle>
              <DialogContent>
                <div className="field-stack">
                  <Label size="small" weight="semibold">
                    {pathModal === "export" ? "Output Directory" : "Configuration File Path"}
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
