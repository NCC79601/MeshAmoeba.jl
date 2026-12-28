import { useEffect, useMemo, useRef, useState } from "react";
import {
  Button,
  Checkbox,
  Input,
  Spinner,
  Switch,
  Table,
  TableBody,
  TableCell,
  TableRow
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
  ProjectionMode,
  SelectedPatchRef,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { computeMeasureStats, formatPatchDisplayName, getPatchVisibility } from "../../state/store";
import { getPatchKindColor } from "../../theme/cadTheme";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface ImportMeshEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  activePatchSelection: { zoneIndex: number; patchName: string } | null;
  measurePoints: Vec3[];
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onSurfaceColorModeChange: (mode: SurfaceColorMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectPatch: (sel: { zoneIndex: number; patchName: string } | null) => void;
  onImportMesh: (params: {
    paths: string[];
    unit: string;
    append: boolean;
    zone_name?: string;
  }) => void;
  onRepairBaseline?: () => void;
  onClearMesh: () => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onIsolatePatches: (patches: SelectedPatchRef[]) => void;
  onShowAllSurfaces: () => void;
  onAddMeasurePoint: (pt: Vec3) => void;
  onClearMeasure: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

const UNIT_OPTIONS = [
  { value: "m", label: "Meters (m)" },
  { value: "cm", label: "Centimeters (cm)" },
  { value: "mm", label: "Millimeters (mm)" },
  { value: "in", label: "Inches (in)" }
];

function nextVis(m: VisibilityMode): VisibilityMode {
  return m === "solid" ? "ghost" : m === "ghost" ? "hidden" : "solid";
}

export function ImportMeshEditor(props: ImportMeshEditorProps) {
  const { app, surface, measurePoints, activePatchSelection, surfaceColorMode, theme, busy } =
    props;
  const [pathInput, setPathInput] = useState(app?.zones[0]?.source_path ?? "");
  const [zoneNameInput, setZoneNameInput] = useState(app?.zones[0]?.name ?? "");
  const [unit, setUnit] = useState("m");
  const [append, setAppend] = useState(false);
  const [pickerNote, setPickerNote] = useState<string | null>(null);
  const [picking, setPicking] = useState(false);
  const [checkedPatches, setCheckedPatches] = useState<SelectedPatchRef[]>([]);
  const rowRefs = useRef<Record<string, HTMLDivElement | null>>({});

  const firstZonePath = app?.zones[0]?.source_path ?? "";
  const firstZoneName = app?.zones[0]?.name ?? "";
  useEffect(() => {
    setPathInput(firstZonePath);
    setZoneNameInput(firstZoneName);
  }, [firstZonePath, firstZoneName, props.tabId]);

  useEffect(() => {
    if (!activePatchSelection) return;
    const key = `patch:${activePatchSelection.zoneIndex}:${activePatchSelection.patchName}`;
    rowRefs.current[key]?.scrollIntoView?.({ block: "nearest" });
  }, [activePatchSelection]);

  useEffect(() => {
    setCheckedPatches([]);
  }, [app?.zones.length]);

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

  const hasZones = Boolean(app && app.zones.length > 0);
  const totalNodes = app?.zones.reduce((acc, z) => acc + z.n_nodes, 0) ?? 0;
  const totalCells = app?.zones.reduce((acc, z) => acc + z.n_cells, 0) ?? 0;
  const totalPatches = app?.zones.reduce((acc, z) => acc + z.patches.length, 0) ?? 0;
  const hasInvalidBaseline = Boolean(
    app?.zones.some((z) => z.baseline_quality?.has_invalid_cells)
  );
  const hasAnyBaselineQuality = Boolean(app?.zones.some((z) => Boolean(z.baseline_quality)));

  const flatPatchIndexMap = useMemo(() => {
    const map = new Map<string, number>();
    let idx = 0;
    for (const z of app?.zones ?? []) {
      for (const p of z.patches) {
        map.set(`${z.zone_index}:${p.name}`, idx);
        idx += 1;
      }
    }
    return map;
  }, [app?.zones]);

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
          props.onImportMesh({ paths: res.paths, unit, append: hasZones && append });
        }
      }
    } catch (err) {
      setPickerNote(err instanceof Error ? err.message : String(err));
    } finally {
      setPicking(false);
    }
  };

  const toggleChecked = (ref: SelectedPatchRef, checked: boolean) => {
    setCheckedPatches((prev) => {
      const exists = prev.some((p) => p.zoneIndex === ref.zoneIndex && p.name === ref.name);
      if (checked) return exists ? prev : [...prev, ref];
      return prev.filter((p) => !(p.zoneIndex === ref.zoneIndex && p.name === ref.name));
    });
  };

  const highlightedPatches = useMemo<SelectedPatchRef[]>(() => {
    if (checkedPatches.length > 0) return checkedPatches;
    if (activePatchSelection) {
      return [{ zoneIndex: activePatchSelection.zoneIndex, name: activePatchSelection.patchName }];
    }
    return [];
  }, [checkedPatches, activePatchSelection]);

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={true}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onFitView={props.onFitView}
        rightSlot={
          <Button size="small" appearance="secondary" onClick={props.onShowAllSurfaces}>
            Show All
          </Button>
        }
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={theme}
          surface={surface}
          liveCoords={props.liveCoords}
          obstacles={{}}
          refGeom={[]}
          ffd={null}
          cpCoords={[]}
          sliceData={null}
          sliceEnabled={false}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          showFeatureEdges={props.showFeatureEdges}
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="deform"
          showFfd={false}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={highlightedPatches}
          xrayUnselectedOnSelect={true}
          brushSelect={true}
          activePatchSelection={activePatchSelection}
          onSelectPatch={(sel) => {
            setCheckedPatches([]);
            props.onSelectPatch(sel);
          }}
          onSelectPatches={(patches, additive) => {
            setCheckedPatches((prev) => {
              if (!additive) return patches;
              const next = [...prev];
              for (const p of patches) {
                if (!next.some((x) => x.zoneIndex === p.zoneIndex && x.name === p.name)) {
                  next.push(p);
                }
              }
              return next;
            });
            if (patches.length > 0) {
              props.onSelectPatch({
                zoneIndex: patches[0].zoneIndex,
                patchName: patches[0].name
              });
            } else if (!additive) {
              props.onSelectPatch(null);
            }
          }}
          onTogglePatchSelection={(patch) => {
            setCheckedPatches((prev) => {
              const exists = prev.some(
                (x) => x.zoneIndex === patch.zoneIndex && x.name === patch.name
              );
              return exists
                ? prev.filter((x) => !(x.zoneIndex === patch.zoneIndex && x.name === patch.name))
                : [...prev, patch];
            });
          }}
          toolMode={props.toolMode}
          selection={
            activePatchSelection
              ? {
                  kind: "patch",
                  zoneIndex: activePatchSelection.zoneIndex,
                  name: activePatchSelection.patchName
                }
              : { kind: "none" }
          }
          constraints={[]}
          anyViolated={false}
          readOnly={true}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          measurePoints={measurePoints}
          onAddMeasurePoint={props.onAddMeasurePoint}
          onToolMode={props.onToolMode}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Import Mesh Panels" width={330}>
          <FloatingMicaCard title="CGNS Source" defaultOpen={true} highlighted>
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
              <span className="field-label">Zone Name</span>
              <Input
                size="small"
                style={{ width: 156 }}
                placeholder="Auto from CGNS"
                value={zoneNameInput}
                onChange={(_, d) => setZoneNameInput(d.value)}
              />
            </div>
            <div className="field-row">
              <span className="field-label">Length Unit</span>
              <FluentDropdown
                ariaLabel="Length Unit"
                style={{ width: 156 }}
                value={unit}
                options={UNIT_OPTIONS}
                onChange={setUnit}
              />
            </div>
            {hasZones && (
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
            <div className="field-row" style={{ marginTop: 6, marginBottom: 0 }}>
              <Button
                size="small"
                appearance="primary"
                className="fluent-cta-btn"
                style={{ flex: 1 }}
                icon={busy ? <Spinner size="tiny" /> : undefined}
                disabled={busy || !pathInput.trim()}
                onClick={() =>
                  props.onImportMesh({
                    paths: [pathInput.trim()],
                    unit,
                    append: hasZones && append,
                    zone_name: zoneNameInput.trim() || undefined
                  })
                }
              >
                {busy ? "Importing..." : "Import CGNS Mesh"}
              </Button>
              <Button
                size="small"
                appearance="secondary"
                disabled={busy || !hasZones}
                onClick={() => {
                  setPathInput("");
                  setZoneNameInput("");
                  setCheckedPatches([]);
                  props.onClearMesh();
                }}
              >
                Clear Mesh
              </Button>
            </div>
          </FloatingMicaCard>

          <FloatingMicaCard title="Mesh Summary" defaultOpen={true}>
            <Table size="extra-small" className="fluent-summary-table" aria-label="Mesh Summary">
              <TableBody>
                <TableRow>
                  <TableCell className="summary-k">Zones</TableCell>
                  <TableCell className="summary-v">{app?.zones.length ?? 0}</TableCell>
                </TableRow>
                <TableRow>
                  <TableCell className="summary-k">Total Nodes</TableCell>
                  <TableCell className="summary-v">{totalNodes.toLocaleString()}</TableCell>
                </TableRow>
                <TableRow>
                  <TableCell className="summary-k">Total Cells</TableCell>
                  <TableCell className="summary-v">{totalCells.toLocaleString()}</TableCell>
                </TableRow>
                <TableRow>
                  <TableCell className="summary-k">Boundary Patches</TableCell>
                  <TableCell className="summary-v">{totalPatches}</TableCell>
                </TableRow>
                {bbox && (
                  <>
                    <TableRow>
                      <TableCell className="summary-k">Bounds X</TableCell>
                      <TableCell className="summary-v">
                        [{bbox.min[0].toFixed(3)}, {bbox.max[0].toFixed(3)}]
                      </TableCell>
                    </TableRow>
                    <TableRow>
                      <TableCell className="summary-k">Bounds Y</TableCell>
                      <TableCell className="summary-v">
                        [{bbox.min[1].toFixed(3)}, {bbox.max[1].toFixed(3)}]
                      </TableCell>
                    </TableRow>
                    <TableRow>
                      <TableCell className="summary-k">Bounds Z</TableCell>
                      <TableCell className="summary-v">
                        [{bbox.min[2].toFixed(3)}, {bbox.max[2].toFixed(3)}]
                      </TableCell>
                    </TableRow>
                    <TableRow>
                      <TableCell className="summary-k">Span (X, Y, Z)</TableCell>
                      <TableCell className="summary-v">
                        {bbox.span.map((v) => v.toFixed(3)).join(" × ")}
                      </TableCell>
                    </TableRow>
                  </>
                )}
              </TableBody>
            </Table>
          </FloatingMicaCard>

          {hasZones && hasAnyBaselineQuality && app && (
            <FloatingMicaCard
              title="Baseline Mesh Quality"
              defaultOpen={true}
              highlighted={hasInvalidBaseline}
            >
              {hasInvalidBaseline ? (
                <div
                  role="alert"
                  style={{
                    padding: "6px 8px",
                    marginBottom: 8,
                    borderRadius: 4,
                    border: "1px solid var(--cad-warn)",
                    background: "rgba(217, 119, 6, 0.12)",
                    color: "var(--cad-warn)",
                    fontSize: 12,
                    lineHeight: 1.4
                  }}
                >
                  Invalid baseline cells detected. Stage-2 post-smoothing requires strictly positive
                  volumes and corner Jacobians. Use Repair Baseline Mesh to nudge strictly interior
                  vertices while keeping boundaries fixed.
                </div>
              ) : (
                <div
                  style={{
                    padding: "5px 8px",
                    marginBottom: 6,
                    borderRadius: 4,
                    border: "1px solid var(--cad-ok, #107c10)",
                    background: "rgba(16, 124, 16, 0.08)",
                    color: "var(--cad-ok, #107c10)",
                    fontSize: 12
                  }}
                >
                  Baseline mesh valid (0 invalid cells)
                </div>
              )}

              {app.zones.map((z) => {
                const q = z.baseline_quality;
                const rr = z.repair_report;
                if (!q) return null;
                return (
                  <div
                    key={`bq-${z.zone_index}`}
                    style={{
                      marginBottom: 8,
                      paddingBottom: 6,
                      borderBottom:
                        app.zones.length > 1 ? "1px solid var(--cad-border)" : undefined
                    }}
                  >
                    {app.zones.length > 1 && (
                      <div className="insp-subtitle" style={{ marginTop: 0 }}>
                        {z.name}
                      </div>
                    )}
                    <Table
                      size="extra-small"
                      className="fluent-summary-table"
                      aria-label={`Baseline quality ${z.name}`}
                    >
                      <TableBody>
                        <TableRow>
                          <TableCell className="summary-k">Min Scaled Jacobian</TableCell>
                          <TableCell
                            className="summary-v"
                            style={{
                              color: q.min_scaled_jacobian <= 0 ? "var(--cad-err, #c50f1f)" : undefined,
                              fontWeight: q.min_scaled_jacobian <= 0 ? 600 : undefined
                            }}
                          >
                            {q.min_scaled_jacobian.toFixed(5)}
                          </TableCell>
                        </TableRow>
                        <TableRow>
                          <TableCell className="summary-k">Min Volume</TableCell>
                          <TableCell
                            className="summary-v"
                            style={{
                              color: q.min_volume <= 0 ? "var(--cad-err, #c50f1f)" : undefined,
                              fontWeight: q.min_volume <= 0 ? 600 : undefined
                            }}
                          >
                            {q.min_volume.toExponential(3)}
                          </TableCell>
                        </TableRow>
                        <TableRow>
                          <TableCell className="summary-k">Negative Jacobian Corners</TableCell>
                          <TableCell
                            className="summary-v"
                            style={{
                              color: q.n_negative_jacobian > 0 ? "var(--cad-err, #c50f1f)" : undefined,
                              fontWeight: q.n_negative_jacobian > 0 ? 600 : undefined
                            }}
                          >
                            {q.n_negative_jacobian}
                          </TableCell>
                        </TableRow>
                        <TableRow>
                          <TableCell className="summary-k">Inverted Cells</TableCell>
                          <TableCell
                            className="summary-v"
                            style={{
                              color: q.n_inverted > 0 ? "var(--cad-err, #c50f1f)" : undefined,
                              fontWeight: q.n_inverted > 0 ? 600 : undefined
                            }}
                          >
                            {q.n_inverted}
                          </TableCell>
                        </TableRow>
                        <TableRow>
                          <TableCell className="summary-k">Min Angle</TableCell>
                          <TableCell className="summary-v">{q.min_angle_deg.toFixed(2)}°</TableCell>
                        </TableRow>
                      </TableBody>
                    </Table>
                    {rr && (
                      <div
                        style={{
                          marginTop: 5,
                          padding: "4px 7px",
                          borderRadius: 4,
                          border: "1px solid var(--cad-ok, #107c10)",
                          background: "rgba(16, 124, 16, 0.08)",
                          color: "var(--cad-ok, #107c10)",
                          fontSize: 11.5,
                          lineHeight: 1.35
                        }}
                      >
                        Repaired: moved {rr.n_moved} interior vertex
                        {rr.n_moved === 1 ? "" : "es"} (max{" "}
                        {(rr.max_disp * 1e6).toFixed(2)} μm), bad cells {rr.n_bad_before} →{" "}
                        {rr.n_bad_after}.
                      </div>
                    )}
                  </div>
                );
              })}

              {hasInvalidBaseline && props.onRepairBaseline && (
                <Button
                  size="small"
                  appearance="primary"
                  className="fluent-cta-btn"
                  style={{ width: "100%", marginTop: 2 }}
                  disabled={busy}
                  icon={busy ? <Spinner size="tiny" /> : undefined}
                  onClick={props.onRepairBaseline}
                >
                  {busy ? "Repairing..." : "Repair Baseline Mesh"}
                </Button>
              )}
            </FloatingMicaCard>
          )}

          <FloatingMicaCard title="Raw Patches" defaultOpen={hasZones}>
            {!hasZones || !app ? (
              <div className="hint-text">No mesh loaded yet.</div>
            ) : (
              <>
                <div className="field-row" style={{ marginBottom: 6 }}>
                  <span className="field-label">Color by Patch</span>
                  <Switch
                    checked={surfaceColorMode === "patch"}
                    onChange={(_, d) =>
                      props.onSurfaceColorModeChange(d.checked ? "patch" : "role")
                    }
                  />
                </div>
                <div className="field-row" style={{ marginBottom: 6 }}>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    disabled={checkedPatches.length === 0}
                    onClick={() => props.onIsolatePatches(checkedPatches)}
                  >
                    Isolate Selected
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    onClick={() => {
                      setCheckedPatches([]);
                      props.onShowAllSurfaces();
                    }}
                  >
                    Show All
                  </Button>
                </div>

                <div className="mica-scroll-list mica-scroll-fade">
                  {app.zones.map((z) => (
                    <div key={z.zone_index} style={{ marginBottom: 6 }}>
                      {app.zones.length > 1 && (
                        <div className="insp-subtitle" style={{ marginTop: 2 }}>
                          {z.name}
                        </div>
                      )}
                      {z.patches.map((p) => {
                        const key = `patch:${z.zone_index}:${p.name}`;
                        const vis = getPatchVisibility(
                          props.globalSurfaceMode,
                          props.surfaceModes,
                          z.zone_index,
                          p.name,
                          props.hiddenKeys
                        );
                        const isSel =
                          activePatchSelection?.zoneIndex === z.zone_index &&
                          activePatchSelection?.patchName === p.name;
                        const isChecked = checkedPatches.some(
                          (c) => c.zoneIndex === z.zone_index && c.name === p.name
                        );
                        const flatIdx = flatPatchIndexMap.get(`${z.zone_index}:${p.name}`) ?? 0;
                        const swatchColor =
                          surfaceColorMode === "patch"
                            ? getPatchColorCss(flatIdx, theme)
                            : getPatchKindColor(p.kind, p.motion, theme);
                        const disp = formatPatchDisplayName(z.name, p.name, app.zones);
                        return (
                          <div
                            key={key}
                            ref={(el) => {
                              rowRefs.current[key] = el;
                            }}
                            className={`tree-row ${isSel ? "selected" : ""}`}
                            style={{ paddingLeft: 2 }}
                            onClick={() =>
                              props.onSelectPatch({ zoneIndex: z.zone_index, patchName: p.name })
                            }
                          >
                            <span className="tree-label">
                              <Checkbox
                                size="medium"
                                checked={isChecked}
                                onClick={(e) => e.stopPropagation()}
                                onChange={(_, d) =>
                                  toggleChecked(
                                    { zoneIndex: z.zone_index, name: p.name },
                                    Boolean(d.checked)
                                  )
                                }
                              />
                              <span
                                className="role-swatch"
                                style={{ background: swatchColor }}
                              />
                              <span className="tree-label-text" title={p.name}>
                                {disp.name}
                              </span>
                              {disp.zoneTag && (
                                <span className="zone-tag-muted">{disp.zoneTag}</span>
                              )}
                            </span>
                            <span className="tree-actions">
                              <button
                                type="button"
                                className={`vis-btn mode-${vis}`}
                                title={`Visibility: ${vis}`}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  props.onSetSurfaceMode(key, nextVis(vis));
                                }}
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
                  ))}
                </div>
              </>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>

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
              <div className="hint-text tabular-num">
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
  );
}
