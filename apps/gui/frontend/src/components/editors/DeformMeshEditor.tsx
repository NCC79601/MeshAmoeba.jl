import { useEffect, useState } from "react";
import { Button, Select, Switch, ToggleButton, Tooltip } from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowExport16Regular,
  ArrowResetRegular,
  ChevronDown16Regular,
  ChevronRight16Regular,
  Play16Filled,
  Save16Regular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  FfdEditMode,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  SelectedPatchRef,
  SelectionItem,
  SliceSettings,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { SceneView } from "../../viewport/SceneView";
import { ConfigSectionEditor } from "../ConfigSectionEditor";
import { ConstraintEditor } from "../ConstraintEditor";
import { DesignVarEditor } from "../DesignVarEditor";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface DeformMeshEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  obstacles: Record<number, Mag3ObstacleMesh>;
  liveCpCoords: Vec3[];
  liveBlockCpCoords: number[][][];
  liveConstraints: ConstraintTelemetry[];
  anyViolated: boolean;
  constraintsStale: boolean;
  liveConstraintsEnabled: boolean;
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  renderMode: SurfaceRenderMode;
  toolMode: ToolMode;
  ffdEditMode: FfdEditMode;
  activeFfdBlockIndex: number;
  soloActiveFfd: boolean;
  showFfd: boolean;
  showObstacles: boolean;
  slice: SliceSettings;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selectedPatches: SelectedPatchRef[];
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onCycleRenderMode: () => void;
  onToggleFfd: () => void;
  onToggleSlice: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectFfdBlock: (index: number) => void;
  onToggleSoloActiveFfd: (solo: boolean) => void;
  onCreateDefaultFfd: () => void;
  onSelectCp: (idx: number) => void;
  onCpDelta: (idx: number, delta: Vec3) => void;
  onCpDragEnd: (idx: number, delta: Vec3) => void;
  onBaselineCpChange: (idx: number, pos: Vec3) => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onClearPick: () => void;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onResetAlpha: () => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
  onSelect: (sel: SelectionItem) => void;
  onUpdateConfigSection: (body: {
    section:
      | "metadata"
      | "coordinate_system"
      | "periodicity"
      | "symmetry_planes"
      | "idwarp"
      | "output";
    zone_index?: number;
    data: Record<string, unknown>;
  }) => void;
  onRunVolume: () => void;
  onSliceChange: (patch: Partial<SliceSettings>) => void;
  onFetchSlice: () => void;
  onOpenStress: () => void;
  onSaveConfig: () => void;
  onExport: () => void;
}

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function formatVol(v: number): string {
  if (!Number.isFinite(v)) return "NaN";
  if (Math.abs(v) < 1e-2 && v !== 0) return v.toExponential(2);
  return v.toFixed(4);
}

export function DeformMeshEditor(props: DeformMeshEditorProps) {
  const { app, surface, slice, busy, onToggleSoloActiveFfd, soloActiveFfd } = props;
  const [idwarpOpen, setIdwarpOpen] = useState(false);
  const ffdBlocks = app?.ffd_blocks ?? [];
  const hasZones = Boolean(app && app.zones.length > 0);
  const hasFfd = Boolean(app?.ffd || ffdBlocks.length > 0);

  useEffect(() => {
    if (ffdBlocks.length <= 1 && soloActiveFfd) {
      onToggleSoloActiveFfd(false);
    }
  }, [ffdBlocks.length, soloActiveFfd, onToggleSoloActiveFfd]);

  const ffdNavSlot = (
    <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
      {hasFfd ? (
        <>
          <Select
            size="small"
            style={{ width: 152 }}
            aria-label="Active FFD Block Navigator"
            value={String(props.activeFfdBlockIndex)}
            onChange={(_, d) => props.onSelectFfdBlock(parseInt(d.value, 10) || 1)}
          >
            {ffdBlocks.length > 0 ? (
              ffdBlocks.map((b) => (
                <option key={b.index} value={String(b.index)}>
                  {b.name} ({b.dim}D)
                </option>
              ))
            ) : (
              <option value="1">{app?.ffd?.name ?? "FFD Block 1"} (3D)</option>
            )}
          </Select>
          {ffdBlocks.length > 1 && (
            <>
              <span className="role-pill" title="Viewport FFD visibility scope">
                {soloActiveFfd ? "Solo Block" : `All Blocks (${ffdBlocks.length})`}
              </span>
              <Tooltip
                content={
                  soloActiveFfd
                    ? "Showing only the active FFD block — click to show all blocks"
                    : "Showing all FFD blocks — click to solo only the active block"
                }
                relationship="label"
              >
                <ToggleButton
                  size="small"
                  appearance="subtle"
                  checked={soloActiveFfd}
                  onClick={() => onToggleSoloActiveFfd(!soloActiveFfd)}
                >
                  Solo Active FFD
                </ToggleButton>
              </Tooltip>
            </>
          )}
        </>
      ) : (
        <Button
          size="small"
          appearance="primary"
          icon={<Add16Regular />}
          disabled={!hasZones || busy}
          onClick={props.onCreateDefaultFfd}
        >
          Create Default 3D FFD
        </Button>
      )}
    </div>
  );

  return (
    <div className="editor-workspace">
      <div className="editor-viewport-col">
        <ViewportCommandBar
          toolMode={props.toolMode}
          renderMode={props.renderMode}
          showPickTools={true}
          showMeasureTool={false}
          showGizmoTool={hasFfd}
          showFfdToggle={hasFfd}
          showFfd={props.showFfd}
          showSliceToggle={hasZones}
          sliceEnabled={slice.enabled}
          onToolMode={props.onToolMode}
          onCycleRenderMode={props.onCycleRenderMode}
          onToggleFfd={props.onToggleFfd}
          onToggleSlice={props.onToggleSlice}
          onFitView={props.onFitView}
          rightSlot={ffdNavSlot}
        />

        <div className="editor-viewport-stage">
          <SceneView
            tabKey={props.tabId}
            theme={props.theme}
            surface={surface}
            liveCoords={props.liveCoords}
            obstacles={props.obstacles}
            refGeom={app?.ref_geom ?? []}
            ffd={app?.ffd ?? null}
            ffdBlocks={app?.ffd_blocks}
            activeFfdBlockIndex={props.activeFfdBlockIndex}
            soloActiveFfd={props.soloActiveFfd}
            cpCoords={props.liveCpCoords}
            liveBlockCpCoords={props.liveBlockCpCoords}
            sliceData={slice.data}
            sliceEnabled={slice.enabled}
            renderMode={props.renderMode}
            cameraFitKey={props.cameraFitKey}
            ffdEditMode={props.ffdEditMode}
            showFfd={props.showFfd}
            showObstacles={props.showObstacles}
            globalSurfaceMode={props.globalSurfaceMode}
            surfaceModes={props.surfaceModes}
            hiddenKeys={props.hiddenKeys}
            selectedPatches={props.selectedPatches}
            toolMode={props.toolMode}
            selection={props.selection}
            constraints={props.liveConstraints}
            anyViolated={props.anyViolated}
            constraintsStale={props.constraintsStale}
            initialCamera={props.initialCamera}
            onCameraChange={props.onCameraChange}
            onToolMode={props.onToolMode}
            onCycleRenderMode={props.onCycleRenderMode}
            onToggleSlice={props.onToggleSlice}
            onPickHit={props.onPickHit}
            onClearPick={props.onClearPick}
            onSelectCp={props.onSelectCp}
            onCpDelta={props.onCpDelta}
            onCpDragEnd={props.onCpDragEnd}
            onBaselineCpChange={props.onBaselineCpChange}
            onViewportContextMenu={props.onViewportContextMenu}
            lastPick={props.lastPick}
            evalMs={props.evalMs}
            toastInfo={props.toastInfo}
          />
        </div>
      </div>

      {/* Right Deform Workbench Panel */}
      <aside className="side-panel right-panel" style={{ width: 356, minWidth: 356 }}>
        <div className="panel-header">
          <span>Deform Mesh</span>
          <div style={{ display: "flex", gap: 4 }}>
            <Tooltip
              content={
                app?.config_path
                  ? `Save YAML configuration to ${app.config_path}`
                  : "Save YAML configuration..."
              }
              relationship="label"
            >
              <Button
                size="small"
                appearance="secondary"
                style={{ whiteSpace: "nowrap" }}
                icon={<Save16Regular />}
                disabled={!hasZones || busy}
                onClick={props.onSaveConfig}
              >
                Save YAML
              </Button>
            </Tooltip>
            <Button
              size="small"
              appearance="secondary"
              style={{ whiteSpace: "nowrap" }}
              icon={<ArrowExport16Regular />}
              disabled={!hasZones || busy}
              onClick={props.onExport}
            >
              Export
            </Button>
          </div>
        </div>

        <div className="panel-scroll">
          {!hasZones || !app ? (
            <div className="hint-text" style={{ padding: 8 }}>
              Import a mesh or open a YAML configuration to run deformations.
            </div>
          ) : (
            <>
              {/* Primary Volume Solve Actions */}
              <div className="insp-card highlighted">
                <div className="insp-header">
                  <span>Volume Deformation &amp; Quality</span>
                </div>
                <div className="field-row">
                  <Button
                    size="small"
                    appearance="primary"
                    icon={<Play16Filled />}
                    style={{ flex: 1, whiteSpace: "nowrap" }}
                    disabled={busy}
                    onClick={props.onRunVolume}
                  >
                    Run Volume Deformation
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ whiteSpace: "nowrap" }}
                    icon={<ArrowResetRegular fontSize={16} />}
                    disabled={busy}
                    onClick={props.onResetAlpha}
                    title="Reset design variables to baseline"
                  >
                    Reset
                  </Button>
                </div>
                <div className="field-row" style={{ marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ width: "100%", whiteSpace: "nowrap" }}
                    onClick={props.onOpenStress}
                  >
                    Perturbation Stress Test...
                  </Button>
                </div>

                {app.last_quality && app.last_quality.length > 0 && (
                  <div className="quality-zone-list">
                    {app.last_quality.map((q) => (
                      <div key={q.zone_index} className="quality-zone-card">
                        <div className="quality-zone-head">
                          <span className="quality-zone-name" title={q.name}>
                            {q.name}
                          </span>
                          <span
                            className={`status-badge ${q.n_inverted > 0 ? "err" : "ok"}`}
                          >
                            {q.n_inverted > 0 ? `${q.n_inverted} Inverted` : "Valid"}
                          </span>
                        </div>
                        <div className="kv-grid">
                          <span className="kv-k">Min Scaled Jacobian</span>
                          <span
                            className="kv-v"
                            style={{
                              color: q.n_inverted > 0 ? "var(--cad-err)" : "var(--cad-ok)",
                              fontWeight: 600
                            }}
                          >
                            {q.min_scaled_jacobian.toFixed(4)}
                          </span>
                          <span className="kv-k">Min Volume</span>
                          <span className="kv-v">{formatVol(q.min_volume)}</span>
                          <span className="kv-k">Min Dihedral Angle</span>
                          <span className="kv-v">{q.min_angle_deg.toFixed(1)}°</span>
                          <span className="kv-k">Inverted Cells</span>
                          <span
                            className="kv-v"
                            style={{ color: q.n_inverted > 0 ? "var(--cad-err)" : "inherit" }}
                          >
                            {q.n_inverted}
                          </span>
                          <span className="kv-k">Evaluation Time</span>
                          <span className="kv-v">{q.eval_ms.toFixed(1)} ms</span>
                        </div>
                      </div>
                    ))}
                  </div>
                )}
              </div>

              {/* Design Variables */}
              <DesignVarEditor
                app={app}
                alpha={props.alpha}
                unitMode={props.unitMode}
                selection={props.selection}
                busy={busy}
                onUnitMode={props.onUnitMode}
                onAlphaChange={props.onAlphaChange}
                onAlphaCommit={props.onAlphaCommit}
                onDvAction={props.onDvAction}
                onSelectDv={(name) => props.onSelect({ kind: "dv", name })}
              />

              {/* Geometric Constraints */}
              <ConstraintEditor
                app={app}
                liveConstraints={props.liveConstraints}
                selection={props.selection}
                lastPick={props.lastPick}
                liveConstraintsEnabled={props.liveConstraintsEnabled}
                constraintsStale={props.constraintsStale}
                busy={busy}
                onToggleLiveConstraints={props.onToggleLiveConstraints}
                onEvaluateConstraints={props.onEvaluateConstraints}
                onConstraintAction={props.onConstraintAction}
                onSelectConstraint={(name) => props.onSelect({ kind: "constraint", name })}
              />

              {/* Collapsible IDWarp Solver Parameters */}
              <div className="insp-card">
                <div
                  className="insp-header"
                  style={{ cursor: "pointer", marginBottom: idwarpOpen ? 6 : 0 }}
                  onClick={() => setIdwarpOpen((v) => !v)}
                >
                  <span style={{ display: "inline-flex", alignItems: "center", gap: 4 }}>
                    {idwarpOpen ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                    IDWarp Volume Solver Settings
                  </span>
                  <span className="role-pill">
                    {app.idwarp?.rotation_extractor ?? "procrustes"}
                  </span>
                </div>
                {idwarpOpen && (
                  <ConfigSectionEditor
                    app={app}
                    selection={{ kind: "idwarp" }}
                    busy={busy}
                    onUpdateConfigSection={props.onUpdateConfigSection}
                  />
                )}
              </div>

              {/* Volume Slice Heatmap */}
              <div className="insp-card">
                <div className="insp-header">
                  <span>Volume Slice Heatmap</span>
                  <Switch
                    checked={slice.enabled}
                    onChange={(_, d) => props.onSliceChange({ enabled: d.checked })}
                  />
                </div>
                {app.zones.length > 1 && (
                  <div className="field-row">
                    <span className="field-label">Zone</span>
                    <Select
                      size="small"
                      style={{ width: 150 }}
                      value={String(slice.zoneIndex)}
                      onChange={(_, d) =>
                        props.onSliceChange({ zoneIndex: parseInt(d.value, 10) || 1 })
                      }
                    >
                      {app.zones.map((z) => (
                        <option key={z.zone_index} value={String(z.zone_index)}>
                          {z.name}
                        </option>
                      ))}
                    </Select>
                  </div>
                )}
                <div className="field-row">
                  <span className="field-label">Slice Axis</span>
                  <Select
                    size="small"
                    style={{ width: 96 }}
                    value={slice.axis}
                    onChange={(_, d) => props.onSliceChange({ axis: d.value as "x" | "y" | "z" })}
                  >
                    <option value="x">X</option>
                    <option value="y">Y</option>
                    <option value="z">Z</option>
                  </Select>
                </div>
                <div className="field-row">
                  <span className="field-label">Slice Position</span>
                  <input
                    className="cad-input"
                    style={{ width: 96 }}
                    type="number"
                    step="0.01"
                    value={slice.position}
                    onChange={(e) => props.onSliceChange({ position: num(e.target.value, 0) })}
                  />
                </div>
                <Button
                  size="small"
                  appearance="secondary"
                  style={{ width: "100%" }}
                  onClick={props.onFetchSlice}
                >
                  Compute Volume Slice
                </Button>
                {slice.data && (
                  <div className="kv-grid" style={{ marginTop: 6 }}>
                    <span className="kv-k">Slice Triangles</span>
                    <span className="kv-v">{slice.data.n_tris}</span>
                    <span className="kv-k">Min Scaled Jacobian</span>
                    <span className="kv-v">{slice.data.min_sj.toFixed(4)}</span>
                    <span className="kv-k">Inverted Cells</span>
                    <span className="kv-v">{slice.data.n_inverted}</span>
                  </div>
                )}
              </div>
            </>
          )}
        </div>
      </aside>
    </div>
  );
}
