import { useState } from "react";
import { Button } from "@fluentui/react-components";
import { Delete16Regular, Dismiss16Regular } from "@fluentui/react-icons";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  FfdEditMode,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  SelectedPatchRef,
  SelectionItem,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode,
  WorkflowNodeKind
} from "../../api/types";
import { SceneView } from "../../viewport/SceneView";
import { ConfigSectionEditor } from "../ConfigSectionEditor";
import { ConstraintEditor } from "../ConstraintEditor";
import { DesignVarEditor } from "../DesignVarEditor";
import { FfdBlockEditor } from "../FfdBlockEditor";
import { SurfaceConstraintEditor } from "../SurfaceConstraintEditor";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface CompatNodeEditorProps {
  tabId: string;
  nodeKind: WorkflowNodeKind;
  title: string;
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
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelect: (sel: SelectionItem) => void;
  onSelectFfdBlock: (index: number) => void;
  onFfdEditMode: (mode: FfdEditMode) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onResetCps: () => void;
  onSelectCp: (idx: number) => void;
  onCpDelta: (idx: number, delta: Vec3) => void;
  onCpDragEnd: (idx: number, delta: Vec3) => void;
  onBaselineCpChange: (idx: number, pos: Vec3) => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onClearPick: () => void;
  onCreateRefFromPick: (kind: "point" | "axis" | "plane", name: string) => void;
  onDeleteRefGeom: (name: string) => void;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSurfaceConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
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
}

export function CompatNodeEditor(props: CompatNodeEditorProps) {
  const { app, nodeKind, lastPick, busy } = props;
  const [rgName, setRgName] = useState("");
  const showFfdTools =
    nodeKind === "define_2d_ffd" ||
    nodeKind === "define_3d_ffd" ||
    nodeKind === "define_design_variables" ||
    nodeKind === "surface_projection";

  const renderPanelContent = () => {
    if (!app) {
      return (
        <div className="hint-text" style={{ padding: 8 }}>
          Import a mesh or open a YAML configuration first.
        </div>
      );
    }

    if (nodeKind === "periodic_interfaces") {
      return (
        <>
          <ConfigSectionEditor
            app={app}
            selection={{ kind: "periodicity", zoneIndex: app.zones[0]?.zone_index ?? 1 }}
            busy={busy}
            onUpdateConfigSection={props.onUpdateConfigSection}
          />
          <ConfigSectionEditor
            app={app}
            selection={{ kind: "symmetry_planes", zoneIndex: app.zones[0]?.zone_index ?? 1 }}
            busy={busy}
            onUpdateConfigSection={props.onUpdateConfigSection}
          />
        </>
      );
    }

    if (nodeKind === "define_reference") {
      return (
        <>
          <div className="insp-card highlighted">
            <div className="insp-header">
              <span>Pick on Surface</span>
              {lastPick && (
                <Button
                  size="small"
                  appearance="subtle"
                  icon={<Dismiss16Regular />}
                  onClick={props.onClearPick}
                >
                  Clear
                </Button>
              )}
            </div>
            {lastPick ? (
              <>
                <div className="kv-grid" style={{ marginBottom: 6 }}>
                  <span className="kv-k">Patch</span>
                  <span className="kv-v">{lastPick.patchName}</span>
                  <span className="kv-k">Point</span>
                  <span className="kv-v">{lastPick.point.map((v) => v.toFixed(4)).join(", ")}</span>
                  <span className="kv-k">Normal</span>
                  <span className="kv-v">{lastPick.normal.map((v) => v.toFixed(3)).join(", ")}</span>
                </div>
                <div className="field-row">
                  <input
                    className="cad-input"
                    placeholder="Auto name (e.g. point_1)"
                    value={rgName}
                    onChange={(e) => setRgName(e.target.value)}
                  />
                </div>
                <div className="field-row" style={{ marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="primary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("point", rgName);
                      setRgName("");
                    }}
                  >
                    + Point
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("axis", rgName);
                      setRgName("");
                    }}
                  >
                    + Axis
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("plane", rgName);
                      setRgName("");
                    }}
                  >
                    + Plane
                  </Button>
                </div>
              </>
            ) : (
              <div className="hint-text">
                Select Pick Point or Pick Face in the command bar, then click a surface in 3D.
              </div>
            )}
          </div>

          <div className="insp-card">
            <div className="insp-header">
              <span>Reference Geometry</span>
              <span className="tree-count">{app.ref_geom.length}</span>
            </div>
            {app.ref_geom.length === 0 ? (
              <div className="hint-text">No reference geometry defined yet.</div>
            ) : (
              app.ref_geom.map((rg) => (
                <div key={rg.name} className="field-row">
                  <span style={{ fontWeight: 500 }}>{rg.name}</span>
                  <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                    <span className="role-pill">{rg.kind}</span>
                    <button
                      type="button"
                      className="vis-btn"
                      title="Delete reference"
                      onClick={() => props.onDeleteRefGeom(rg.name)}
                    >
                      <Delete16Regular />
                    </button>
                  </div>
                </div>
              ))
            )}
          </div>
        </>
      );
    }

    if (nodeKind === "define_2d_ffd" || nodeKind === "define_3d_ffd") {
      return (
        <FfdBlockEditor
          app={app}
          selection={props.selection}
          activeFfdBlockIndex={props.activeFfdBlockIndex}
          ffdEditMode={props.ffdEditMode}
          busy={busy}
          onSelectBlock={props.onSelectFfdBlock}
          onSelectTurbomachinery={() => props.onSelect({ kind: "turbomachinery" })}
          onFfdEditMode={props.onFfdEditMode}
          onFfdAction={props.onFfdAction}
          onResetCps={props.onResetCps}
        />
      );
    }

    if (nodeKind === "surface_projection") {
      return (
        <SurfaceConstraintEditor
          app={app}
          selection={props.selection}
          busy={busy}
          onSurfaceConstraintAction={props.onSurfaceConstraintAction}
          onSelectSurfaceConstraint={(name) => props.onSelect({ kind: "surface_constraint", name })}
        />
      );
    }

    if (nodeKind === "define_design_variables") {
      return (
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
      );
    }

    return (
      <ConstraintEditor
        app={app}
        liveConstraints={props.liveConstraints}
        selection={props.selection}
        lastPick={lastPick}
        liveConstraintsEnabled={props.liveConstraintsEnabled}
        constraintsStale={props.constraintsStale}
        busy={busy}
        onToggleLiveConstraints={props.onToggleLiveConstraints}
        onEvaluateConstraints={props.onEvaluateConstraints}
        onConstraintAction={props.onConstraintAction}
        onSelectConstraint={(name) => props.onSelect({ kind: "constraint", name })}
      />
    );
  };

  return (
    <div className="editor-workspace">
      <div className="editor-viewport-col">
        <ViewportCommandBar
          toolMode={props.toolMode}
          renderMode={props.renderMode}
          showPickTools={nodeKind === "define_reference" || nodeKind === "define_constraints"}
          showMeasureTool={false}
          showGizmoTool={showFfdTools}
          showFfdToggle={showFfdTools}
          showFfd={props.showFfd}
          onToolMode={props.onToolMode}
          onCycleRenderMode={props.onCycleRenderMode}
          onToggleFfd={props.onToggleFfd}
          onFitView={props.onFitView}
        />

        <div className="editor-viewport-stage">
          <SceneView
            tabKey={props.tabId}
            theme={props.theme}
            surface={props.surface}
            liveCoords={props.liveCoords}
            obstacles={props.obstacles}
            refGeom={app?.ref_geom ?? []}
            ffd={app?.ffd ?? null}
            ffdBlocks={app?.ffd_blocks}
            activeFfdBlockIndex={props.activeFfdBlockIndex}
            soloActiveFfd={props.soloActiveFfd}
            cpCoords={props.liveCpCoords}
            liveBlockCpCoords={props.liveBlockCpCoords}
            sliceData={null}
            sliceEnabled={false}
            renderMode={props.renderMode}
            cameraFitKey={props.cameraFitKey}
            ffdEditMode={props.ffdEditMode}
            showFfd={showFfdTools && props.showFfd}
            showObstacles={nodeKind === "define_constraints" && props.showObstacles}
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
            onToggleSlice={() => undefined}
            onPickHit={props.onPickHit}
            onClearPick={props.onClearPick}
            onSelectCp={props.onSelectCp}
            onCpDelta={props.onCpDelta}
            onCpDragEnd={props.onCpDragEnd}
            onBaselineCpChange={props.onBaselineCpChange}
            onViewportContextMenu={props.onViewportContextMenu}
            lastPick={lastPick}
            evalMs={props.evalMs}
            toastInfo={props.toastInfo}
          />
        </div>
      </div>

      <aside className="side-panel right-panel" style={{ width: 344, minWidth: 344 }}>
        <div className="panel-header">
          <span>{props.title}</span>
        </div>
        <div className="panel-scroll">{renderPanelContent()}</div>
      </aside>
    </div>
  );
}
