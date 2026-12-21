import { useMemo, useState } from "react";
import {
  Badge,
  Button,
  Checkbox,
  Input,
  Select
} from "@fluentui/react-components";
import {
  Dismiss16Regular,
  Eye16Regular,
  EyeOff16Regular,
  FolderOpen16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { computeMeasureStats, getPatchVisibility } from "../../state/store";
import { PATCH_ROLE_META } from "../../theme/cadTheme";
import { SceneView } from "../../viewport/SceneView";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface ImportMeshEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  renderMode: SurfaceRenderMode;
  toolMode: ToolMode;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  measurePoints: Vec3[];
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onCycleRenderMode: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onImportMesh: (params: { paths: string[]; unit: string; append: boolean }) => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onIsolatePatch: (zoneIndex: number, name: string) => void;
  onShowAllSurfaces: () => void;
  onAddMeasurePoint: (pt: Vec3) => void;
  onClearMeasure: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

function nextVis(m: VisibilityMode): VisibilityMode {
  return m === "solid" ? "ghost" : m === "ghost" ? "hidden" : "solid";
}

export function ImportMeshEditor(props: ImportMeshEditorProps) {
  const { app, surface, measurePoints, busy } = props;
  const [pathInput, setPathInput] = useState("");
  const [unit, setUnit] = useState("m");
  const [append, setAppend] = useState(false);
  const [pickerNote, setPickerNote] = useState<string | null>(null);
  const [picking, setPicking] = useState(false);

  const bbox = useMemo(() => {
    if (!surface || surface.zones.length === 0) return null;
    let minX = Infinity;
    let minY = Infinity;
    let minZ = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    let maxZ = -Infinity;
    for (const z of surface.zones) {
      const pos = z.positions;
      for (let i = 0; i < pos.length; i += 3) {
        const x = pos[i];
        const y = pos[i + 1];
        const zc = pos[i + 2];
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (zc < minZ) minZ = zc;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        if (zc > maxZ) maxZ = zc;
      }
    }
    if (!Number.isFinite(minX)) return null;
    return {
      min: [minX, minY, minZ] as Vec3,
      max: [maxX, maxY, maxZ] as Vec3,
      span: [maxX - minX, maxY - minY, maxZ - minZ] as Vec3
    };
  }, [surface]);

  const measureStats = useMemo(() => computeMeasureStats(measurePoints), [measurePoints]);

  const totalNodes = app?.zones.reduce((acc, z) => acc + z.n_nodes, 0) ?? 0;
  const totalCells = app?.zones.reduce((acc, z) => acc + z.n_cells, 0) ?? 0;
  const totalPatches = app?.zones.reduce((acc, z) => acc + z.patches.length, 0) ?? 0;

  const handleBrowse = async () => {
    setPicking(true);
    setPickerNote(null);
    try {
      const res = await api.pickPath({
        mode: "open_file",
        title: "Select CGNS Mesh File(s)",
        extensions: ["cgns"],
        multiple: true
      });
      if (res.available === false) {
        setPickerNote(res.error || "Native picker unavailable; enter path manually.");
        return;
      }
      if (!res.cancelled && res.paths.length > 0) {
        if (res.paths.length === 1) {
          setPathInput(res.paths[0]);
        } else {
          props.onImportMesh({ paths: res.paths, unit, append: Boolean(app) && append });
        }
      }
    } catch (err) {
      setPickerNote(err instanceof Error ? err.message : String(err));
    } finally {
      setPicking(false);
    }
  };

  return (
    <div className="editor-workspace">
      <div className="editor-viewport-col">
        <ViewportCommandBar
          toolMode={props.toolMode}
          renderMode={props.renderMode}
          showMeasureTool={true}
          onToolMode={props.onToolMode}
          onCycleRenderMode={props.onCycleRenderMode}
          onFitView={props.onFitView}
          rightSlot={
            <Button size="small" appearance="subtle" onClick={props.onShowAllSurfaces}>
              Show All
            </Button>
          }
        />

        <div className="editor-viewport-stage">
          <SceneView
            tabKey={props.tabId}
            theme={props.theme}
            surface={surface}
            liveCoords={props.liveCoords}
            obstacles={{}}
            refGeom={[]}
            ffd={null}
            cpCoords={[]}
            sliceData={null}
            sliceEnabled={false}
            renderMode={props.renderMode}
            cameraFitKey={props.cameraFitKey}
            ffdEditMode="deform"
            showFfd={false}
            showObstacles={false}
            globalSurfaceMode={props.globalSurfaceMode}
            surfaceModes={props.surfaceModes}
            hiddenKeys={props.hiddenKeys}
            selectedPatches={[]}
            toolMode={props.toolMode}
            selection={{ kind: "none" }}
            constraints={[]}
            anyViolated={false}
            readOnly={true}
            showFfdControls={false}
            initialCamera={props.initialCamera}
            onCameraChange={props.onCameraChange}
            measurePoints={measurePoints}
            onAddMeasurePoint={props.onAddMeasurePoint}
            onToolMode={props.onToolMode}
            onCycleRenderMode={props.onCycleRenderMode}
            onViewportContextMenu={props.onViewportContextMenu}
            lastPick={null}
            evalMs={props.evalMs}
            toastInfo={props.toastInfo}
          />

          {/* 2-Point Measure Floating HUD */}
          {(props.toolMode === "measure" || measurePoints.length > 0) && (
            <div className="measure-hud mica-surface">
              <div className="measure-hud-head">
                <span>2-Point Measure</span>
                {measurePoints.length > 0 && (
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Dismiss16Regular />}
                    onClick={props.onClearMeasure}
                  >
                    Clear
                  </Button>
                )}
              </div>
              {measurePoints.length === 0 ? (
                <div className="hint-text">Click first point on any mesh surface.</div>
              ) : measurePoints.length === 1 ? (
                <div className="hint-text mono">
                  P1: ({measurePoints[0].map((v) => v.toFixed(4)).join(", ")}) — click P2.
                </div>
              ) : (
                measureStats && (
                  <div className="kv-grid">
                    <span className="kv-k">Distance</span>
                    <span className="kv-v" style={{ fontWeight: 600 }}>
                      {measureStats.distance.toFixed(5)}
                    </span>
                    <span className="kv-k">Δx / Δy / Δz</span>
                    <span className="kv-v">
                      {measureStats.dx.toFixed(4)}, {measureStats.dy.toFixed(4)},{" "}
                      {measureStats.dz.toFixed(4)}
                    </span>
                  </div>
                )
              )}
            </div>
          )}
        </div>
      </div>

      {/* Right Side Inspector */}
      <aside className="side-panel right-panel">
        <div className="panel-header">
          <span>Import Mesh</span>
          <Badge size="small" appearance="tint" color="informative">
            Read-Only 3D
          </Badge>
        </div>

        <div className="panel-scroll">
          <div className="insp-card highlighted">
            <div className="insp-header">
              <span>CGNS Source</span>
            </div>
            <div className="field-stack">
              <span className="field-label">Mesh File (.cgns)</span>
              <div className="path-row">
                <Input
                  size="small"
                  style={{ flex: 1 }}
                  placeholder="path/to/mesh.cgns"
                  value={pathInput}
                  onChange={(_, d) => setPathInput(d.value)}
                />
                <Button
                  size="small"
                  appearance="secondary"
                  icon={<FolderOpen16Regular />}
                  disabled={picking}
                  onClick={() => void handleBrowse()}
                >
                  Browse...
                </Button>
              </div>
            </div>
            <div className="field-row">
              <span className="field-label">Length Unit</span>
              <Select size="small" style={{ width: 145 }} value={unit} onChange={(_, d) => setUnit(d.value)}>
                <option value="m">Meters (m)</option>
                <option value="cm">Centimeters (cm)</option>
                <option value="mm">Millimeters (mm)</option>
                <option value="in">Inches (in)</option>
              </Select>
            </div>
            {app && (
              <Checkbox
                label="Append to existing zones"
                checked={append}
                onChange={(_, d) => setAppend(Boolean(d.checked))}
              />
            )}
            {pickerNote && (
              <div className="hint-text" style={{ color: "var(--cad-warn)", marginTop: 4 }}>
                {pickerNote}
              </div>
            )}
            <Button
              size="small"
              appearance="primary"
              style={{ width: "100%", marginTop: 6 }}
              disabled={busy || !pathInput.trim()}
              onClick={() =>
                props.onImportMesh({
                  paths: [pathInput.trim()],
                  unit,
                  append: Boolean(app) && append
                })
              }
            >
              {busy ? "Importing..." : "Import CGNS Mesh"}
            </Button>
          </div>

          <div className="insp-card">
            <div className="insp-header">
              <span>Mesh Summary</span>
              <span className="tree-count">{app?.zones.length ?? 0} zone(s)</span>
            </div>
            <div className="kv-grid">
              <span className="kv-k">Total Nodes</span>
              <span className="kv-v">{totalNodes.toLocaleString()}</span>
              <span className="kv-k">Total Cells</span>
              <span className="kv-v">{totalCells.toLocaleString()}</span>
              <span className="kv-k">Boundary Patches</span>
              <span className="kv-v">{totalPatches}</span>
              {bbox && (
                <>
                  <span className="kv-k">Bounds X</span>
                  <span className="kv-v">
                    [{bbox.min[0].toFixed(3)}, {bbox.max[0].toFixed(3)}]
                  </span>
                  <span className="kv-k">Bounds Y</span>
                  <span className="kv-v">
                    [{bbox.min[1].toFixed(3)}, {bbox.max[1].toFixed(3)}]
                  </span>
                  <span className="kv-k">Bounds Z</span>
                  <span className="kv-v">
                    [{bbox.min[2].toFixed(3)}, {bbox.max[2].toFixed(3)}]
                  </span>
                  <span className="kv-k">Span (X, Y, Z)</span>
                  <span className="kv-v">{bbox.span.map((v) => v.toFixed(3)).join(" × ")}</span>
                </>
              )}
            </div>
          </div>

          <div className="insp-card">
            <div className="insp-header">
              <span>Zones &amp; Patch Visibility</span>
              <Button size="small" appearance="subtle" onClick={props.onShowAllSurfaces}>
                Show All
              </Button>
            </div>
            {!app || app.zones.length === 0 ? (
              <div className="hint-text">No mesh loaded yet.</div>
            ) : (
              app.zones.map((z) => (
                <div key={z.zone_index} style={{ marginBottom: 8 }}>
                  <div className="field-row" style={{ marginBottom: 3 }}>
                    <span style={{ fontWeight: 600 }}>{z.name}</span>
                    <span className="tree-count">{z.patches.length}</span>
                  </div>
                  {z.patches.map((p) => {
                    const key = `patch:${z.zone_index}:${p.name}`;
                    const vis = getPatchVisibility(
                      props.globalSurfaceMode,
                      props.surfaceModes,
                      z.zone_index,
                      p.name,
                      props.hiddenKeys
                    );
                    const meta = PATCH_ROLE_META[p.role] ?? PATCH_ROLE_META.free;
                    return (
                      <div key={key} className="tree-row" style={{ paddingLeft: 6 }}>
                        <span className="tree-label">
                          <span className="role-swatch" style={{ background: meta.color }} />
                          <span className="tree-label-text">{p.name}</span>
                        </span>
                        <span className="tree-actions">
                          <Button
                            size="small"
                            appearance="transparent"
                            style={{ minWidth: "auto", padding: "0 4px", height: 20, fontSize: 10 }}
                            onClick={() => props.onIsolatePatch(z.zone_index, p.name)}
                            title="Isolate patch (ghost others)"
                          >
                            Isolate
                          </Button>
                          <button
                            type="button"
                            className={`vis-btn mode-${vis}`}
                            title={`Visibility: ${vis} (click to cycle Solid / Ghost / Hidden)`}
                            onClick={() => props.onSetSurfaceMode(key, nextVis(vis))}
                          >
                            {vis === "solid" ? (
                              <Eye16Regular />
                            ) : vis === "ghost" ? (
                              <span>◐</span>
                            ) : (
                              <EyeOff16Regular />
                            )}
                          </button>
                        </span>
                      </div>
                    );
                  })}
                </div>
              ))
            )}
          </div>
        </div>
      </aside>
    </div>
  );
}
