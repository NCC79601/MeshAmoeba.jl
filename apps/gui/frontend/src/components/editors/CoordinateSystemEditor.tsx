import { useEffect, useState } from "react";
import { Button, Spinner } from "@fluentui/react-components";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  ProjectionMode,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface CoordinateSystemEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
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
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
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
  }) => Promise<boolean>;
}

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

const FRAME_OPTIONS = [
  { value: "cartesian", label: "Cartesian (X, Y, Z)" },
  { value: "cylindrical", label: "Cylindrical (z, r, θ)" }
];

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function CoordinateSystemEditor(props: CoordinateSystemEditorProps) {
  const { app, surface, busy } = props;
  const hasZones = Boolean(app && app.zones.length > 0);

  const [frameType, setFrameType] = useState<"cartesian" | "cylindrical">("cartesian");
  const [originDraft, setOriginDraft] = useState<[string, string, string]>(["0", "0", "0"]);
  const [axisDraft, setAxisDraft] = useState<[string, string, string]>(["0", "0", "1"]);
  const [frameError, setFrameError] = useState<string | null>(null);

  useEffect(() => {
    const cs = app?.coordinate_system;
    if (!cs) return;
    setFrameType(cs.type === "cylindrical" ? "cylindrical" : "cartesian");
    setOriginDraft([String(cs.origin[0]), String(cs.origin[1]), String(cs.origin[2])]);
    setAxisDraft([String(cs.axis[0]), String(cs.axis[1]), String(cs.axis[2])]);
    setFrameError(null);
  }, [app?.coordinate_system]);

  const parsedOrigin: Vec3 = [
    numVal(originDraft[0], 0),
    numVal(originDraft[1], 0),
    numVal(originDraft[2], 0)
  ];
  const parsedAxis: Vec3 = [
    numVal(axisDraft[0], 0),
    numVal(axisDraft[1], 0),
    numVal(axisDraft[2], 1)
  ];
  const axisNorm = Math.hypot(parsedAxis[0], parsedAxis[1], parsedAxis[2]);
  const referenceAxis =
    frameType === "cylindrical" && axisNorm > 1e-12
      ? { origin: parsedOrigin, axis: parsedAxis }
      : null;

  const handleSaveFrame = async () => {
    if (frameType === "cylindrical" && axisNorm <= 1e-12) {
      setFrameError("Cylindrical axis must be a non-zero vector.");
      return;
    }
    setFrameError(null);
    await props.onUpdateConfigSection({
      section: "coordinate_system",
      data: {
        type: frameType,
        origin: parsedOrigin,
        axis: parsedAxis
      }
    });
  };

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={false}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onFitView={props.onFitView}
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={props.theme}
          surface={surface}
          liveCoords={EMPTY_LIVE_COORDS}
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
          surfaceColorMode={props.surfaceColorMode}
          referenceAxis={referenceAxis}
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
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Coordinate System Panels" width={334}>
          <FloatingMicaCard title="Reference Frame" defaultOpen={true} highlighted>
            {!hasZones || !app ? (
              <div className="hint-text">
                Connect an upstream mesh to configure the coordinate system.
              </div>
            ) : (
              <>
                <div className="field-row">
                  <span className="field-label">System Type</span>
                  <FluentDropdown
                    ariaLabel="Coordinate System Type"
                    style={{ width: 174 }}
                    value={frameType}
                    options={FRAME_OPTIONS}
                    onChange={(v) => setFrameType(v as "cartesian" | "cylindrical")}
                  />
                </div>

                {frameType === "cylindrical" && (
                  <>
                    <div className="field-stack">
                      <span className="field-label">Axis Origin (x, y, z)</span>
                      <div className="vec3-grid">
                        {(["X", "Y", "Z"] as const).map((ax, i) => (
                          <div key={ax} className="vec3-cell">
                            <span className="vec3-axis">{ax}</span>
                            <input
                              className="cad-input"
                              type="number"
                              step="0.01"
                              value={originDraft[i]}
                              onChange={(e) => {
                                const next: [string, string, string] = [...originDraft];
                                next[i] = e.target.value;
                                setOriginDraft(next);
                              }}
                            />
                          </div>
                        ))}
                      </div>
                    </div>

                    <div className="field-stack">
                      <div className="field-row" style={{ marginBottom: 0 }}>
                        <span className="field-label">Rotation Axis (dx, dy, dz)</span>
                        <div style={{ display: "flex", gap: 3 }}>
                          <Button size="small" appearance="subtle" onClick={() => setAxisDraft(["1", "0", "0"])}>
                            X
                          </Button>
                          <Button size="small" appearance="subtle" onClick={() => setAxisDraft(["0", "1", "0"])}>
                            Y
                          </Button>
                          <Button size="small" appearance="subtle" onClick={() => setAxisDraft(["0", "0", "1"])}>
                            Z
                          </Button>
                        </div>
                      </div>
                      <div className="vec3-grid">
                        {(["X", "Y", "Z"] as const).map((ax, i) => (
                          <div key={ax} className="vec3-cell">
                            <span className="vec3-axis">{ax}</span>
                            <input
                              className="cad-input"
                              type="number"
                              step="0.01"
                              value={axisDraft[i]}
                              onChange={(e) => {
                                const next: [string, string, string] = [...axisDraft];
                                next[i] = e.target.value;
                                setAxisDraft(next);
                              }}
                            />
                          </div>
                        ))}
                      </div>
                    </div>
                  </>
                )}

                {frameError && <div className="cad-warn-banner">{frameError}</div>}

                <Button
                  size="small"
                  appearance="primary"
                  className="fluent-cta-btn"
                  style={{ width: "100%", marginTop: 4 }}
                  icon={busy ? <Spinner size="tiny" /> : undefined}
                  disabled={busy}
                  onClick={() => void handleSaveFrame()}
                >
                  Apply Reference Frame
                </Button>
              </>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
