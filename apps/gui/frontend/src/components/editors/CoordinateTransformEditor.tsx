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
import { SceneView } from "../../viewport/SceneView";
import { ConfigSectionEditor } from "../ConfigSectionEditor";
import { MeshTransformPanel } from "../MeshTransformPanel";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface CoordinateTransformEditorProps {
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
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onCycleRenderMode: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onTransformMesh: (payload: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) => void;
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

export function CoordinateTransformEditor(props: CoordinateTransformEditorProps) {
  const { app, surface, busy } = props;
  const hasDownstreamFfd = Boolean(app?.ffd || (app?.ffd_blocks?.length ?? 0) > 0);

  return (
    <div className="editor-workspace">
      <div className="editor-viewport-col">
        <ViewportCommandBar
          toolMode={props.toolMode}
          renderMode={props.renderMode}
          showMeasureTool={false}
          onToolMode={props.onToolMode}
          onCycleRenderMode={props.onCycleRenderMode}
          onFitView={props.onFitView}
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
            selection={{ kind: "coord_system" }}
            constraints={[]}
            anyViolated={false}
            showFfdControls={false}
            initialCamera={props.initialCamera}
            onCameraChange={props.onCameraChange}
            onToolMode={props.onToolMode}
            onCycleRenderMode={props.onCycleRenderMode}
            onViewportContextMenu={props.onViewportContextMenu}
            lastPick={null}
            evalMs={props.evalMs}
            toastInfo={props.toastInfo}
          />
        </div>
      </div>

      <aside className="side-panel right-panel" style={{ width: 332, minWidth: 332 }}>
        <div className="panel-header">
          <span>Coordinate Transform</span>
        </div>

        <div className="panel-scroll">
          {!app ? (
            <div className="hint-text" style={{ padding: 8 }}>
              Import a mesh before applying baseline coordinate transforms.
            </div>
          ) : (
            <>
              {hasDownstreamFfd && (
                <div className="cad-warn-banner">
                  An FFD parameterization exists downstream. Baseline Translate / Rotate / Scale
                  requires removing or rebuilding FFD blocks first so control-point embeddings stay consistent.
                </div>
              )}

              <ConfigSectionEditor
                app={app}
                selection={{ kind: "coord_system" }}
                busy={busy}
                onUpdateConfigSection={props.onUpdateConfigSection}
              />

              {app.zones.length > 0 && (
                <MeshTransformPanel
                  zones={app.zones}
                  busy={busy}
                  onApplyTransform={props.onTransformMesh}
                />
              )}
            </>
          )}
        </div>
      </aside>
    </div>
  );
}
