import type {
  AppStatePayload,
  ConstraintTelemetry,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  ProjectionMode,
  SelectionItem,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { SceneView } from "../../viewport/SceneView";
import { ConstraintEditor } from "../ConstraintEditor";
import { FloatingMicaCard, FloatingMicaRail } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface DefineConstraintsEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  obstacles: Record<number, Mag3ObstacleMesh>;
  liveConstraints: ConstraintTelemetry[];
  anyViolated: boolean;
  constraintsStale: boolean;
  liveConstraintsEnabled: boolean;
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  showObstacles: boolean;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onClearPick: () => void;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSelect: (sel: SelectionItem) => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

export function DefineConstraintsEditor(props: DefineConstraintsEditorProps) {
  const { app, surface, theme, busy } = props;
  const hasZones = Boolean(app && app.zones.length > 0);

  const statusPill = props.constraintsStale ? (
    <span className="status-badge warn">Stale</span>
  ) : props.anyViolated ? (
    <span className="status-badge err">Violated</span>
  ) : undefined;

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showPickTools={true}
        showMeasureTool={false}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onFitView={props.onFitView}
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={theme}
          surface={surface}
          liveCoords={EMPTY_LIVE_COORDS}
          obstacles={props.obstacles}
          refGeom={app?.ref_geom ?? []}
          ffd={null}
          cpCoords={[]}
          sliceData={null}
          sliceEnabled={false}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          surfaceColorMode={props.surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="deform"
          showFfd={false}
          showObstacles={props.showObstacles}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={[]}
          toolMode={props.toolMode}
          selection={props.selection}
          constraints={props.liveConstraints}
          anyViolated={props.anyViolated}
          constraintsStale={props.constraintsStale}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onPickHit={props.onPickHit}
          onClearPick={props.onClearPick}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={props.lastPick}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Geometric Constraints Panels" width={346}>
          <FloatingMicaCard
            title="Geometric Constraints"
            defaultOpen={true}
            highlighted
            statusPill={statusPill}
          >
            {!hasZones || !app ? (
              <div className="hint-text">
                Import a mesh first to configure geometric constraints.
              </div>
            ) : (
              <ConstraintEditor
                app={app}
                liveConstraints={props.liveConstraints}
                selection={props.selection}
                lastPick={props.lastPick}
                liveConstraintsEnabled={props.liveConstraintsEnabled}
                constraintsStale={props.constraintsStale}
                busy={busy}
                embedded
                onToggleLiveConstraints={props.onToggleLiveConstraints}
                onEvaluateConstraints={props.onEvaluateConstraints}
                onConstraintAction={props.onConstraintAction}
                onSelectConstraint={(name) => props.onSelect({ kind: "constraint", name })}
              />
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
