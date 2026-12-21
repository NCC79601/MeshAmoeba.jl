import { useCallback, useEffect, useReducer, useRef, useState } from "react";
import { api, DeformSocketClient } from "./api/client";
import type { PickedSurfaceHit, Vec3 } from "./api/types";
import { Inspector } from "./components/Inspector";
import { MenuBar } from "./components/MenuBar";
import { ObjectTree } from "./components/ObjectTree";
import { StressPanel } from "./components/StressPanel";
import { guiReducer, initialStoreState } from "./state/store";
import { SceneView } from "./viewport/SceneView";

type PathModalMode = null | "load" | "save" | "export";

export function App() {
  const [state, dispatch] = useReducer(guiReducer, initialStoreState);
  const wsRef = useRef<DeformSocketClient | null>(null);
  const toastTimerRef = useRef<number | null>(null);
  const [pathModal, setPathModal] = useState<PathModalMode>(null);
  const [modalPath, setModalPath] = useState("");
  const [stressRunning, setStressRunning] = useState(false);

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

  const refreshBinaryAssets = useCallback(async (obstacleIndices: number[]) => {
    dispatch({ type: "CLEAR_OBSTACLES" });
    const surface = await api.fetchSurfaceMesh();
    dispatch({ type: "SET_SURFACE", surface });
    for (const idx of obstacleIndices) {
      const obs = await api.fetchObstacleMesh(idx);
      dispatch({ type: "SET_OBSTACLE", index: idx, mesh: obs });
    }
  }, []);

  const refreshAll = useCallback(async () => {
    try {
      const appState = await api.state();
      dispatch({ type: "SET_APP_STATE", payload: appState });
      await refreshBinaryAssets(appState.obstacles.map((o) => o.index));
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    }
  }, [refreshBinaryAssets]);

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

  const handleAlphaChange = useCallback((nextAlpha: number[]) => {
    dispatch({ type: "SET_ALPHA_LOCAL", alpha: nextAlpha, pushHistory: true });
    wsRef.current?.sendAlpha(nextAlpha);
  }, []);

  const handleCpDelta = useCallback((idx1Based: number, delta: Vec3) => {
    wsRef.current?.sendCpDelta(idx1Based, delta);
  }, []);

  const handleResetAlpha = useCallback(() => {
    wsRef.current?.sendReset();
    flashInfo("Reset design variables to baseline.");
  }, [flashInfo]);

  const handlePathSubmit = async () => {
    const trimmed = modalPath.trim();
    if (!trimmed || !pathModal) return;
    setPathModal(null);
    try {
      if (pathModal === "load") {
        const next = await api.loadConfig(trimmed);
        dispatch({ type: "RESET_SESSION_UI" });
        dispatch({ type: "SET_APP_STATE", payload: next });
        await refreshBinaryAssets(next.obstacles.map((o) => o.index));
        flashInfo(`Loaded ${trimmed}`);
      } else if (pathModal === "save") {
        const res = await api.saveConfig(trimmed, true);
        flashInfo(`Saved config to ${res.path}`);
      } else if (pathModal === "export") {
        const res = await api.exportOutputs(trimmed);
        flashInfo(`Exported ${res.files.length} file(s).`);
      }
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    }
  };

  const handleCreateRefFromPick = async (kind: "point" | "axis" | "plane", name: string) => {
    const hit: PickedSurfaceHit | null = state.lastPick;
    if (!hit) return;
    try {
      const next = await api.refGeomAction({
        action: "create",
        name: name.trim() || `${kind}_${Date.now()}`,
        kind,
        origin: hit.point,
        vector: hit.normal
      });
      dispatch({ type: "SET_APP_STATE", payload: next });
      flashInfo(`Created ${kind} reference geometry.`);
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    }
  };

  const handleCreateDefaultFfd = async () => {
    try {
      const next = await api.ffdAction({ action: "create_default" });
      dispatch({ type: "SET_APP_STATE", payload: next });
      flashInfo("Created default box FFD.");
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    }
  };

  const handleResetCps = async () => {
    try {
      const next = await api.ffdAction({ action: "reset_cps" });
      dispatch({ type: "SET_APP_STATE", payload: next });
      // Sync deformed surface coords while preserving current alpha values.
      wsRef.current?.sendAlpha(next.alpha);
      flashInfo("Control points reset.");
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    }
  };

  const handleRunVolume = async () => {
    try {
      const res = await api.runVolume();
      dispatch({ type: "SET_QUALITY", quality: res.quality });
      flashInfo("Volume IDWarp & quality check finished.");
    } catch (err) {
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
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
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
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
      dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
    } finally {
      setStressRunning(false);
    }
  };

  return (
    <div className="app-shell">
      <MenuBar
        wsStatus={state.wsStatus}
        evalMs={state.evalMs}
        anyViolated={state.anyViolated}
        hasConfig={state.app !== null}
        hasFfd={state.app?.ffd !== null && state.app !== null}
        onOpenConfig={() => {
          setModalPath(state.app?.config_path ?? "examples/SimpleEllipsoid/config.yml");
          setPathModal("load");
        }}
        onSaveConfig={() => {
          setModalPath(state.app?.config_path ?? "output/saved_config.yml");
          setPathModal("save");
        }}
        onExport={() => {
          setModalPath("output/gui_export");
          setPathModal("export");
        }}
        onPickPoint={() => dispatch({ type: "SET_TOOL_MODE", mode: "pick_point" })}
        onPickFace={() => dispatch({ type: "SET_TOOL_MODE", mode: "pick_face" })}
        onCreateDefaultFfd={handleCreateDefaultFfd}
        onResetCps={handleResetCps}
        onToggleWireframe={() => dispatch({ type: "TOGGLE_WIREFRAME" })}
        onToggleFfd={() => dispatch({ type: "TOGGLE_FFD" })}
        onToggleObstacles={() => dispatch({ type: "TOGGLE_OBSTACLES" })}
        onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
        onRunVolume={handleRunVolume}
        onOpenStress={() => dispatch({ type: "SET_STRESS_OPEN", open: true })}
        onResetAlpha={handleResetAlpha}
      />

      <div className="workspace">
        <ObjectTree
          app={state.app}
          liveConstraints={state.liveConstraints}
          selection={state.selection}
          hiddenKeys={state.hiddenKeys}
          onSelect={(sel) => dispatch({ type: "SET_SELECTION", selection: sel })}
          onToggleVisibility={(key) => dispatch({ type: "TOGGLE_VISIBILITY", key })}
          onRenameRefGeom={async (oldName, newName) => {
            try {
              const next = await api.refGeomAction({ action: "rename", name: oldName, new_name: newName });
              dispatch({ type: "SET_APP_STATE", payload: next });
            } catch (err) {
              dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
            }
          }}
          onDeleteRefGeom={async (name) => {
            try {
              const next = await api.refGeomAction({ action: "delete", name });
              dispatch({ type: "SET_APP_STATE", payload: next });
            } catch (err) {
              dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
            }
          }}
          onRenameDv={async (oldName, newName) => {
            try {
              const next = await api.dvAction({ action: "rename", name: oldName, new_name: newName });
              dispatch({ type: "SET_APP_STATE", payload: next });
            } catch (err) {
              dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
            }
          }}
          onDeleteDv={async (name) => {
            try {
              const next = await api.dvAction({ action: "delete", name });
              dispatch({ type: "SET_APP_STATE", payload: next });
            } catch (err) {
              dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
            }
          }}
          onDeleteConstraint={async (name) => {
            try {
              const next = await api.constraintAction({ action: "delete", name });
              dispatch({ type: "SET_APP_STATE", payload: next });
              await refreshBinaryAssets(next.obstacles.map((o) => o.index));
            } catch (err) {
              dispatch({ type: "SET_ERROR", error: err instanceof Error ? err.message : String(err) });
            }
          }}
        />

        <SceneView
          surface={state.surface}
          liveCoords={state.liveCoords}
          obstacles={state.obstacles}
          refGeom={state.app?.ref_geom ?? []}
          ffd={state.app?.ffd ?? null}
          cpCoords={state.liveCpCoords}
          sliceData={state.slice.data}
          sliceEnabled={state.slice.enabled}
          wireframe={state.wireframe}
          showFfd={state.showFfd}
          showObstacles={state.showObstacles}
          hiddenKeys={state.hiddenKeys}
          toolMode={state.toolMode}
          selection={state.selection}
          constraints={state.liveConstraints}
          anyViolated={state.anyViolated}
          onToolMode={(mode) => dispatch({ type: "SET_TOOL_MODE", mode })}
          onToggleWireframe={() => dispatch({ type: "TOGGLE_WIREFRAME" })}
          onToggleSlice={() => dispatch({ type: "SET_SLICE", patch: { enabled: !state.slice.enabled } })}
          onPickHit={(hit) => dispatch({ type: "SET_PICK", hit })}
          onSelectCp={(idx) => dispatch({ type: "SET_SELECTION", selection: { kind: "cp", index: idx } })}
          onCpDelta={handleCpDelta}
          lastPick={state.lastPick}
          evalMs={state.evalMs}
          toastInfo={state.toastInfo}
        />

        <Inspector
          app={state.app}
          liveConstraints={state.liveConstraints}
          liveCpCoords={state.liveCpCoords}
          alpha={state.alpha}
          unitMode={state.unitMode}
          selection={state.selection}
          lastPick={state.lastPick}
          slice={state.slice}
          onUnitMode={(mode) => dispatch({ type: "SET_UNIT_MODE", mode })}
          onAlphaChange={handleAlphaChange}
          onCreateRefFromPick={handleCreateRefFromPick}
          onCreateDefaultFfd={handleCreateDefaultFfd}
          onResetCps={handleResetCps}
          onRunVolume={handleRunVolume}
          onSliceChange={(patch) => dispatch({ type: "SET_SLICE", patch })}
          onFetchSlice={handleFetchSlice}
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

      <StressPanel
        open={state.stressOpen}
        samples={state.stressSamples}
        running={stressRunning}
        onClose={() => dispatch({ type: "SET_STRESS_OPEN", open: false })}
        onRun={handleRunStress}
        onPreviewSample={(sampleAlpha) => {
          handleAlphaChange(sampleAlpha);
          flashInfo("Previewing perturbation sample in 3D.");
        }}
      />

      {pathModal && (
        <div className="modal-backdrop" onClick={() => setPathModal(null)}>
          <div className="modal-card small" onClick={(e) => e.stopPropagation()}>
            <div className="modal-header">
              <span>
                {pathModal === "load"
                  ? "Load YAML Configuration"
                  : pathModal === "save"
                    ? "Save YAML Configuration"
                    : "Export CGNS / VTK"}
              </span>
              <button className="icon-btn" onClick={() => setPathModal(null)}>
                ×
              </button>
            </div>
            <div className="modal-body">
              <div className="field-row">
                <input
                  className="input"
                  autoFocus
                  value={modalPath}
                  onChange={(e) => setModalPath(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") void handlePathSubmit();
                  }}
                />
              </div>
              <div style={{ display: "flex", justifyContent: "flex-end", gap: 6, marginTop: 10 }}>
                <button className="btn" onClick={() => setPathModal(null)}>
                  Cancel
                </button>
                <button className="btn primary" onClick={() => void handlePathSubmit()}>
                  Confirm
                </button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
