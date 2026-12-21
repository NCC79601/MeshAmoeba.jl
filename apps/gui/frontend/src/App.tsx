import { useCallback, useEffect, useReducer, useRef, useState } from "react";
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
  Label
} from "@fluentui/react-components";
import { FolderOpen16Regular } from "@fluentui/react-icons";
import { api, DeformSocketClient } from "./api/client";
import type {
  PickedSurfaceHit,
  SelectedPatchRef,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "./api/types";
import { ContextMenu, type ContextMenuState, type ContextMenuTarget } from "./components/ContextMenu";
import { Inspector } from "./components/Inspector";
import { MenuBar } from "./components/MenuBar";
import { MeshImportDialog } from "./components/MeshImportDialog";
import { ObjectTree } from "./components/ObjectTree";
import { StressPanel } from "./components/StressPanel";
import { guiReducer, initialStoreState } from "./state/store";
import { cadDarkTheme, cadLightTheme } from "./theme/cadTheme";
import { SceneView } from "./viewport/SceneView";

type PathModalMode = null | "load" | "save" | "export";

interface BatchAliasModalState {
  zoneIndex: number;
  patchNames: string[];
  prefix: string;
}

export function App() {
  const [state, dispatch] = useReducer(guiReducer, initialStoreState);
  const wsRef = useRef<DeformSocketClient | null>(null);
  const toastTimerRef = useRef<number | null>(null);

  const [pathModal, setPathModal] = useState<PathModalMode>(null);
  const [modalPath, setModalPath] = useState("");
  const [pathPickerNote, setPathPickerNote] = useState<string | null>(null);
  const [meshImportOpen, setMeshImportOpen] = useState(false);
  const [batchAliasModal, setBatchAliasModal] = useState<BatchAliasModalState | null>(null);
  const [contextMenu, setContextMenu] = useState<ContextMenuState | null>(null);
  const [externalRenameKey, setExternalRenameKey] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [stressRunning, setStressRunning] = useState(false);

  // Sync theme attribute on document root for CSS variables and native scrollbars.
  useEffect(() => {
    document.documentElement.dataset.theme = state.theme;
  }, [state.theme]);

  const flashInfo = useCallback((message: string) => {
    if (toastTimerRef.current !== null) {
      window.clearTimeout(toastTimerRef.current);
    }
    dispatch({ type: "SET_TOAST", message });
    toastTimerRef.current = window.setTimeout(() => {
      toastTimerRef.current = null;
      dispatch({ type: "SET_TOAST", message: null });
    }, 2800);
  }, []);

  useEffect(() => {
    return () => {
      if (toastTimerRef.current !== null) {
        window.clearTimeout(toastTimerRef.current);
      }
    };
  }, []);

  const reportError = useCallback((err: unknown) => {
    dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
  }, []);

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

  const refreshAll = useCallback(async () => {
    try {
      const appState = await api.state();
      dispatch({ type: "SET_APP_STATE", payload: appState });
      await refreshBinaryAssets(appState.obstacles.map((o) => o.index), true);
    } catch (err) {
      reportError(err);
    }
  }, [refreshBinaryAssets, reportError]);

  useEffect(() => {
    const client = new DeformSocketClient({
      onFrame: (frame) => dispatch({ type: "APPLY_MAG1", frame }),
      onStatus: (status) => dispatch({ type: "SET_WS_STATUS", status }),
      onError: (msg) => dispatch({ type: "SET_ERROR", error: msg })
    });
    wsRef.current = client;
    client.connect();
    void refreshAll();
    return () => {
      client.disconnect();
      wsRef.current = null;
    };
  }, [refreshAll]);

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

  // Fast WS interaction channel (live constraints default OFF for 60 FPS drag)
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

  // File operations with native system picker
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

  const handlePathSubmit = async () => {
    const trimmed = modalPath.trim();
    if (!trimmed || !pathModal) return;
    setPathModal(null);
    setBusy(true);
    try {
      if (pathModal === "load") {
        const next = await api.loadConfig(trimmed);
        dispatch({ type: "RESET_SESSION_UI" });
        dispatch({ type: "SET_APP_STATE", payload: next });
        await refreshBinaryAssets(next.obstacles.map((o) => o.index), true);
        flashInfo(`Loaded ${trimmed}`);
      } else if (pathModal === "save") {
        const res = await api.saveConfig(trimmed, true);
        flashInfo(`Saved config to ${res.path}`);
      } else if (pathModal === "export") {
        const res = await api.exportOutputs(trimmed);
        flashInfo(`Exported ${res.files.length} file(s).`);
      }
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleImportMesh = async (params: { paths: string[]; unit: string; append: boolean }) => {
    setBusy(true);
    try {
      const next = await api.importMesh(params);
      setMeshImportOpen(false);
      if (!params.append) {
        dispatch({ type: "RESET_SESSION_UI" });
      }
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), !params.append);
      flashInfo(`Imported ${params.paths.length} mesh file(s) (${next.zones.length} zone(s)).`);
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
      await refreshBinaryAssets(next.obstacles.map((o) => o.index));
      flashInfo(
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
  }) => {
    setBusy(true);
    try {
      const next = await api.patchAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index));
      if (body.action === "rename_alias" && body.new_name) {
        dispatch({
          type: "SET_SELECTION",
          selection: { kind: "patch", zoneIndex: body.zone_index, name: body.new_name }
        });
        dispatch({
          type: "SET_SELECTED_PATCHES",
          patches: [{ zoneIndex: body.zone_index, name: body.new_name }]
        });
      } else if (body.action === "batch_alias_prefix") {
        dispatch({ type: "SET_SELECTED_PATCHES", patches: [] });
        dispatch({
          type: "SET_SELECTION",
          selection: { kind: "zone", zoneIndex: body.zone_index }
        });
      }
      flashInfo("Updated patch configuration.");
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleUpdateConfigSection = async (body: {
    section: "metadata" | "coordinate_system" | "periodicity" | "symmetry_planes" | "idwarp" | "output";
    zone_index?: number;
    data: Record<string, unknown>;
  }) => {
    setBusy(true);
    try {
      const next = await api.updateConfigSection(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      flashInfo(`Updated ${body.section.replace("_", " ")} settings.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  // Reference geometry, FFD, DV, Constraints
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

  const handleClearPick = useCallback(() => {
    dispatch({ type: "SET_PICK", hit: null });
  }, []);

  const handleCreateOrRebuildFfd = async (nCp: [number, number, number] = [2, 2, 2]) => {
    setBusy(true);
    try {
      const next = await api.ffdAction({ action: "create_default", n_cp: nCp });
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
      if (state.selection.kind === "cp" || state.selection.kind === "dv") {
        dispatch({
          type: "SET_SELECTION",
          selection: next.ffd ? { kind: "ffd" } : { kind: "none" }
        });
      }
      flashInfo(`Built ${nCp.join("×")} box FFD.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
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
        dispatch({ type: "SET_SELECTION", selection: { kind: "ffd_block", index: lastIdx } });
      } else if (act === "delete_block" || act === "delete") {
        if (
          state.selection.kind === "ffd" ||
          state.selection.kind === "ffd_block" ||
          state.selection.kind === "cp" ||
          state.selection.kind === "dv"
        ) {
          dispatch({
            type: "SET_SELECTION",
            selection: next.ffd_blocks && next.ffd_blocks.length > 0 ? { kind: "ffd_block", index: 1 } : { kind: "none" }
          });
        }
      }
      flashInfo(`FFD ${act.replace(/_/g, " ")} completed.`);
    } catch (err) {
      reportError(err);
    } finally {
      setBusy(false);
    }
  };

  const handleSetBaselineCp = async (cpIndex: number, position: Vec3) => {
    await handleFfdAction({
      action: "set_baseline_cp",
      block_index: state.activeFfdBlockIndex,
      cp_index: cpIndex,
      position
    });
  };

  const handleSetCpDeltaExact = useCallback(
    (cpIndex: number, delta: Vec3) => {
      wsRef.current?.sendCpDelta(cpIndex, delta, true, state.activeFfdBlockIndex);
      flashInfo(`Applied offset ΔP to CP #${cpIndex}.`);
    },
    [flashInfo, state.activeFfdBlockIndex]
  );

  const handleDeleteFfd = async () => {
    await handleFfdAction({ action: "delete" });
  };

  const handleDvAction = async (body: Record<string, unknown>): Promise<boolean> => {
    setBusy(true);
    try {
      const next = await api.dvAction(body);
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index), false);
      if (body.action === "delete" && state.selection.kind === "dv" && state.selection.name === body.name) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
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
      if (
        body.action === "delete" &&
        state.selection.kind === "surface_constraint" &&
        state.selection.name === body.name
      ) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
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
      if (
        body.action === "delete" &&
        state.selection.kind === "constraint" &&
        state.selection.name === body.name
      ) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
      flashInfo(`Constraint ${String(body.action ?? "update")}d.`);
      return true;
    } catch (err) {
      reportError(err);
      return false;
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

  const handleCreateDvOnCp = async (
    cpIndex: number,
    components: number[] = [1, 2, 3],
    scale = 0.1,
    bounds: [number, number] = [-1, 1]
  ) => {
    await handleDvAction({
      action: "create",
      name: "",
      kind: "bare_cp",
      type: "bare_cp",
      target_indices: [cpIndex],
      components,
      scale,
      bounds
    });
  };

  const handleRenameRefGeom = async (oldName: string, newName: string) => {
    try {
      const next = await api.refGeomAction({ action: "rename", name: oldName, new_name: newName });
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (state.selection.kind === "ref_geom" && state.selection.name === oldName) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "ref_geom", name: newName } });
      }
    } catch (err) {
      reportError(err);
    }
  };

  const handleDeleteRefGeom = async (name: string) => {
    try {
      const next = await api.refGeomAction({ action: "delete", name });
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (state.selection.kind === "ref_geom" && state.selection.name === name) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
    } catch (err) {
      reportError(err);
    }
  };

  const handleRenameDv = async (oldName: string, newName: string) => {
    try {
      const next = await api.dvAction({ action: "rename", name: oldName, new_name: newName });
      dispatch({ type: "SET_APP_STATE", payload: next });
      if (state.selection.kind === "dv" && state.selection.name === oldName) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "dv", name: newName } });
      }
    } catch (err) {
      reportError(err);
    }
  };

  const handleDeleteDv = async (name: string) => {
    try {
      const next = await api.dvAction({ action: "delete", name });
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index));
      if (state.selection.kind === "dv" && state.selection.name === name) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
    } catch (err) {
      reportError(err);
    }
  };

  const handleDeleteConstraint = async (name: string) => {
    try {
      const next = await api.constraintAction({ action: "delete", name });
      dispatch({ type: "SET_APP_STATE", payload: next });
      await refreshBinaryAssets(next.obstacles.map((o) => o.index));
      if (state.selection.kind === "constraint" && state.selection.name === name) {
        dispatch({ type: "SET_SELECTION", selection: { kind: "none" } });
      }
    } catch (err) {
      reportError(err);
    }
  };

  const handleRunVolume = async () => {
    setBusy(true);
    try {
      const res = await api.runVolume();
      dispatch({ type: "SET_QUALITY", quality: res.quality });
      const surface = await api.fetchSurfaceMesh();
      dispatch({ type: "SET_SURFACE", surface, fitCamera: false });
      flashInfo("Volume IDWarp & quality check finished.");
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

  // Visibility & selection helpers
  const setPatchVisibilities = useCallback((patches: SelectedPatchRef[], mode: VisibilityMode) => {
    dispatch({
      type: "SET_MANY_SURFACE_MODES",
      entries: patches.map((p) => ({ key: `patch:${p.zoneIndex}:${p.name}`, mode }))
    });
  }, []);

  const showAllSurfaces = useCallback(
    (mode: VisibilityMode) => {
      dispatch({ type: "SET_GLOBAL_SURFACE_MODE", mode });
      const entries = allPatchKeys().map((key) => ({ key, mode }));
      for (const z of state.app?.zones ?? []) {
        entries.push({ key: `zone:${z.zone_index}`, mode });
      }
      if (entries.length > 0) {
        dispatch({ type: "SET_MANY_SURFACE_MODES", entries });
      }
    },
    [allPatchKeys, state.app]
  );

  const handleTreeContextMenu = useCallback(
    (data: ContextMenuTarget, x: number, y: number) => {
      setContextMenu({ x, y, data });
    },
    []
  );

  const handleViewportContextMenu = useCallback(
    (target: ViewportContextTarget, x: number, y: number) => {
      setContextMenu({ x, y, data: { source: "viewport", target } });
    },
    []
  );

  return (
    <FluentProvider theme={state.theme === "dark" ? cadDarkTheme : cadLightTheme}>
      <div className="app-shell" data-theme={state.theme}>
        <MenuBar
          wsStatus={state.wsStatus}
          evalMs={state.evalMs}
          anyViolated={state.anyViolated}
          constraintsStale={state.constraintsStale}
          hasConfig={state.app !== null}
          hasFfd={state.app?.ffd !== null && state.app !== null}
          theme={state.theme}
          globalSurfaceMode={state.globalSurfaceMode}
          renderMode={state.renderMode}
          showFfd={state.showFfd}
          showObstacles={state.showObstacles}
          sliceEnabled={state.slice.enabled}
          onImportMesh={() => setMeshImportOpen(true)}
          onOpenConfig={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "examples/SimpleEllipsoid/config.yml");
            setPathModal("load");
          }}
          onSaveConfig={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.config_path ?? "output/saved_config.yml");
            setPathModal("save");
          }}
          onExport={() => {
            setPathPickerNote(null);
            setModalPath(state.app?.output?.directory ?? "output/gui_export");
            setPathModal("export");
          }}
          onOpenTransform={() => {
            const firstZone = state.app?.zones[0]?.zone_index ?? 1;
            dispatch({ type: "SET_SELECTION", selection: { kind: "zone", zoneIndex: firstZone } });
          }}
          onPickPoint={() => dispatch({ type: "SET_TOOL_MODE", mode: "pick_point" })}
          onPickFace={() => dispatch({ type: "SET_TOOL_MODE", mode: "pick_face" })}
          onCreateDefaultFfd={() => void handleCreateOrRebuildFfd([2, 2, 2])}
          onResetCps={() => void handleResetCps()}
          onSelectSection={(sec) => dispatch({ type: "SET_SELECTION", selection: { kind: sec } })}
          onGlobalSurfaceMode={(mode) => dispatch({ type: "SET_GLOBAL_SURFACE_MODE", mode })}
          onSetRenderMode={(mode) => dispatch({ type: "SET_RENDER_MODE", mode })}
          onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
          onToggleObstacles={() => dispatch({ type: "TOGGLE_OBSTACLES" })}
          onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
          onToggleTheme={() => dispatch({ type: "TOGGLE_THEME" })}
          onRunVolume={() => void handleRunVolume()}
          onEvaluateConstraints={handleEvaluateConstraints}
          onOpenStress={() => dispatch({ type: "SET_STRESS_OPEN", open: true })}
          onResetAlpha={handleResetAlpha}
        />

        <div className="workspace">
          <ObjectTree
            app={state.app}
            liveConstraints={state.liveConstraints}
            constraintsStale={state.constraintsStale}
            selection={state.selection}
            selectedPatches={state.selectedPatches}
            activeFfdBlockIndex={state.activeFfdBlockIndex}
            globalSurfaceMode={state.globalSurfaceMode}
            surfaceModes={state.surfaceModes}
            hiddenKeys={state.hiddenKeys}
            externalRenameKey={externalRenameKey}
            onClearExternalRename={() => setExternalRenameKey(null)}
            onSelect={(sel) => {
              dispatch({ type: "SET_SELECTION", selection: sel });
              if (sel.kind !== "patch") {
                dispatch({ type: "SET_SELECTED_PATCHES", patches: [] });
              }
            }}
            onSelectFfdBlock={(index) => {
              dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index });
              dispatch({ type: "SET_SELECTION", selection: { kind: "ffd_block", index } });
            }}
            onSelectPatches={(patches, primary) => {
              dispatch({ type: "SET_SELECTED_PATCHES", patches });
              dispatch({
                type: "SET_SELECTION",
                selection: { kind: "patch", zoneIndex: primary.zoneIndex, name: primary.name }
              });
            }}
            onSetSurfaceMode={(key, mode) => dispatch({ type: "SET_SURFACE_MODE", key, mode })}
            onToggleVisibility={(key) => dispatch({ type: "TOGGLE_VISIBILITY", key })}
            onContextMenu={handleTreeContextMenu}
            onRenamePatch={(zoneIndex, oldName, newName) =>
              void handlePatchAction({
                zone_index: zoneIndex,
                action: "rename_alias",
                patch_names: [oldName],
                new_name: newName
              })
            }
            onRenameRefGeom={(oldName, newName) => void handleRenameRefGeom(oldName, newName)}
            onDeleteRefGeom={(name) => void handleDeleteRefGeom(name)}
            onCreateDefaultFfd={() => void handleCreateOrRebuildFfd([2, 2, 2])}
            onRenameDv={(oldName, newName) => void handleRenameDv(oldName, newName)}
            onDeleteDv={(name) => void handleDeleteDv(name)}
            onDeleteSurfaceConstraint={(name) =>
              void handleSurfaceConstraintAction({ action: "delete", name })
            }
            onDeleteConstraint={(name) => void handleDeleteConstraint(name)}
          />

          <SceneView
            theme={state.theme}
            surface={state.surface}
            liveCoords={state.liveCoords}
            obstacles={state.obstacles}
            refGeom={state.app?.ref_geom ?? []}
            ffd={state.app?.ffd ?? null}
            ffdBlocks={state.app?.ffd_blocks}
            activeFfdBlockIndex={state.activeFfdBlockIndex}
            cpCoords={state.liveCpCoords}
            liveBlockCpCoords={state.liveBlockCpCoords}
            sliceData={state.slice.data}
            sliceEnabled={state.slice.enabled}
            renderMode={state.renderMode}
            cameraFitKey={state.cameraFitKey}
            ffdEditMode={state.ffdEditMode}
            showFfd={state.showFfd}
            showObstacles={state.showObstacles}
            globalSurfaceMode={state.globalSurfaceMode}
            surfaceModes={state.surfaceModes}
            hiddenKeys={state.hiddenKeys}
            selectedPatches={state.selectedPatches}
            toolMode={state.toolMode}
            selection={state.selection}
            constraints={state.liveConstraints}
            anyViolated={state.anyViolated}
            constraintsStale={state.constraintsStale}
            onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
            onGlobalSurfaceMode={(mode) => dispatch({ type: "SET_GLOBAL_SURFACE_MODE", mode })}
            onCycleRenderMode={() => dispatch({ type: "CYCLE_RENDER_MODE" })}
            onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
            onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
            onClearPick={handleClearPick}
            onSelectCp={(idx) => {
              dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
              dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
            }}
            onCpDelta={handleCpDelta}
            onCpDragEnd={handleCpDragEnd}
            onBaselineCpChange={(idx, pos) => void handleSetBaselineCp(idx, pos)}
            onViewportContextMenu={handleViewportContextMenu}
            lastPick={state.lastPick}
            evalMs={state.evalMs}
            toastInfo={state.toastInfo}
          />

          <Inspector
            app={state.app}
            liveConstraints={state.liveConstraints}
            liveCpCoords={state.liveCpCoords}
            liveBlockCpCoords={state.liveBlockCpCoords}
            alpha={state.alpha}
            unitMode={state.unitMode}
            selection={state.selection}
            selectedPatches={state.selectedPatches}
            activeFfdBlockIndex={state.activeFfdBlockIndex}
            lastPick={state.lastPick}
            slice={state.slice}
            liveConstraintsEnabled={state.liveConstraintsEnabled}
            constraintsStale={state.constraintsStale}
            ffdEditMode={state.ffdEditMode}
            busy={busy}
            onUnitMode={(mode) => dispatch({ type: "SET_UNIT_MODE", mode })}
            onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
            onSelectFfdBlock={(index) => {
              dispatch({ type: "SET_ACTIVE_FFD_BLOCK", index });
              dispatch({ type: "SET_SELECTION", selection: { kind: "ffd_block", index } });
            }}
            onFfdEditMode={(mode) => {
              dispatch({ type: "SET_FFD_EDIT_MODE", mode });
              if (mode === "baseline") {
                dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
              }
            }}
            onClearPick={handleClearPick}
            onAlphaChange={handleAlphaChange}
            onAlphaCommit={handleAlphaCommit}
            onToggleLiveConstraints={(enabled) => {
              dispatch({ type: "SET_LIVE_CONSTRAINTS", enabled });
              if (enabled && state.constraintsStale) {
                wsRef.current?.sendEvalConstraints();
              }
            }}
            onEvaluateConstraints={handleEvaluateConstraints}
            onCreateRefFromPick={(kind, name) => void handleCreateRefFromPick(kind, name)}
            onRenameRefGeom={(oldName, newName) => void handleRenameRefGeom(oldName, newName)}
            onDeleteRefGeom={(name) => void handleDeleteRefGeom(name)}
            onFfdAction={(b) => void handleFfdAction(b)}
            onDvAction={(b) => handleDvAction(b)}
            onSurfaceConstraintAction={(b) => handleSurfaceConstraintAction(b)}
            onConstraintAction={(b) => handleConstraintAction(b)}
            onResetCps={() => void handleResetCps()}
            onResetSingleCp={handleResetSingleCp}
            onSetBaselineCp={(idx, pos) => void handleSetBaselineCp(idx, pos)}
            onSetCpDelta={handleSetCpDeltaExact}
            onCreateDvOnCp={(idx, comps, scale, bounds) =>
              void handleCreateDvOnCp(idx, comps, scale, bounds)
            }
            onTransformMesh={(p) => void handleTransformMesh(p)}
            onPatchAction={(b) => void handlePatchAction(b)}
            onSetPatchVisibility={setPatchVisibilities}
            onUpdateConfigSection={(b) => void handleUpdateConfigSection(b)}
            onRunVolume={() => void handleRunVolume()}
            onSliceChange={(patch) => dispatch({ type: "SET_SLICE", patch })}
            onFetchSlice={() => void handleFetchSlice()}
            onOpenStress={() => dispatch({ type: "SET_STRESS_OPEN", open: true })}
          />

          {state.errorBanner && (
            <div
              className="violation-toast mono"
              style={{ top: state.anyViolated ? 44 : 10, cursor: "pointer" }}
              onClick={() => dispatch({ type: "SET_ERROR", error: null })}
            >
              ERROR: {state.errorBanner} (click to dismiss)
            </div>
          )}
        </div>

        {/* Unified Context Menu (Tree + 3D Viewport) */}
        <ContextMenu
          menu={contextMenu}
          hasLastPick={state.lastPick !== null}
          onClose={() => setContextMenu(null)}
          onClearPick={handleClearPick}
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
          onStartRenamePatch={(zoneIndex, name) => setExternalRenameKey(`patch:${zoneIndex}:${name}`)}
          onOpenBatchAlias={(zoneIndex, patchNames) =>
            setBatchAliasModal({ zoneIndex, patchNames, prefix: "patch_" })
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
            void handleCreateDvOnCp(globalIdx);
          }}
          onFocusCp={(idx) => {
            dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } });
            dispatch({ type: "SET_TOOL_MODE", mode: "gizmo" });
          }}
          onToggleVisibilityKey={(key) => dispatch({ type: "TOGGLE_VISIBILITY", key })}
          onFocusRefGeom={(name) => dispatch({ type: "SET_SELECTION", selection: { kind: "ref_geom", name } })}
          onStartRenameRefGeom={(name) => setExternalRenameKey(`ref:${name}`)}
          onDeleteRefGeom={(name) => void handleDeleteRefGeom(name)}
          onFocusObstacle={(index) =>
            dispatch({ type: "SET_SELECTION", selection: { kind: "obstacle", index } })
          }
          onCreateDefaultFfd={() => void handleCreateOrRebuildFfd([2, 2, 2])}
          onResetCps={() => void handleResetCps()}
          onDeleteFfd={() => void handleDeleteFfd()}
          onStartRenameDv={(name) => setExternalRenameKey(`dv:${name}`)}
          onDeleteDv={(name) => void handleDeleteDv(name)}
          onEvaluateConstraints={handleEvaluateConstraints}
          onDeleteConstraint={(name) => void handleDeleteConstraint(name)}
          onOpenZoneTransform={(zoneIndex) =>
            dispatch({ type: "SET_SELECTION", selection: { kind: "zone", zoneIndex } })
          }
          onSelectPeriodicity={(zoneIndex) =>
            dispatch({ type: "SET_SELECTION", selection: { kind: "periodicity", zoneIndex } })
          }
          onSelectSymmetry={(zoneIndex) =>
            dispatch({ type: "SET_SELECTION", selection: { kind: "symmetry_planes", zoneIndex } })
          }
          onShowAllSurfaces={showAllSurfaces}
          onSetToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
        />

        {/* Raw CGNS Multi-Zone Mesh Import Dialog */}
        <MeshImportDialog
          open={meshImportOpen}
          hasExistingConfig={state.app !== null}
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

        {/* Config Load / Save / Export Path Dialog with Browse... */}
        <Dialog
          open={pathModal !== null}
          onOpenChange={(_, data) => {
            if (!data.open) setPathModal(null);
          }}
        >
          <DialogSurface style={{ maxWidth: 480, width: "92vw" }}>
            <DialogBody>
              <DialogTitle>
                {pathModal === "load"
                  ? "Open YAML Configuration"
                  : pathModal === "save"
                    ? "Save YAML Configuration"
                    : "Export CGNS / VTK Outputs"}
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

        {/* Batch Alias Prefix Dialog */}
        <Dialog
          open={batchAliasModal !== null}
          onOpenChange={(_, data) => {
            if (!data.open) setBatchAliasModal(null);
          }}
        >
          <DialogSurface style={{ maxWidth: 400, width: "90vw" }}>
            <DialogBody>
              <DialogTitle>Batch Alias Prefix</DialogTitle>
              <DialogContent>
                <div className="field-stack">
                  <Label size="small">
                    Rename {batchAliasModal?.patchNames.length ?? 0} patch(es) with prefix:
                  </Label>
                  <Input
                    size="small"
                    autoFocus
                    value={batchAliasModal?.prefix ?? ""}
                    onChange={(_, d) =>
                      setBatchAliasModal((prev) => (prev ? { ...prev, prefix: d.value } : null))
                    }
                    onKeyDown={(e) => {
                      if (e.key === "Enter" && batchAliasModal && batchAliasModal.prefix.trim()) {
                        const target = batchAliasModal;
                        setBatchAliasModal(null);
                        void handlePatchAction({
                          zone_index: target.zoneIndex,
                          action: "batch_alias_prefix",
                          patch_names: target.patchNames,
                          prefix: target.prefix.trim()
                        });
                      }
                    }}
                  />
                  <div className="hint-text">
                    Patches will be named <code>{batchAliasModal?.prefix || "prefix_"}1</code>,{" "}
                    <code>{batchAliasModal?.prefix || "prefix_"}2</code>, ...
                  </div>
                </div>
              </DialogContent>
              <DialogActions>
                <Button size="small" appearance="secondary" onClick={() => setBatchAliasModal(null)}>
                  Cancel
                </Button>
                <Button
                  size="small"
                  appearance="primary"
                  disabled={!batchAliasModal?.prefix.trim() || busy}
                  onClick={() => {
                    if (!batchAliasModal || !batchAliasModal.prefix.trim()) return;
                    const target = batchAliasModal;
                    setBatchAliasModal(null);
                    void handlePatchAction({
                      zone_index: target.zoneIndex,
                      action: "batch_alias_prefix",
                      patch_names: target.patchNames,
                      prefix: target.prefix.trim()
                    });
                  }}
                >
                  Apply Prefix
                </Button>
              </DialogActions>
            </DialogBody>
          </DialogSurface>
        </Dialog>
      </div>
    </FluentProvider>
  );
}
