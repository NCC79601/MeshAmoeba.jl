import { useEffect, useState } from "react";
import { Button, Checkbox, Switch, ToggleButton } from "@fluentui/react-components";
import { ArrowResetRegular } from "@fluentui/react-icons";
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
import { FloatingMicaCard, FloatingMicaRail } from "../FloatingMicaCard";
import { finiteOr, FluentNumberInput } from "../FluentInputs";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface MeshTransformEditorProps {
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
  onTransformMesh: (payload: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) => void;
}

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function MeshTransformEditor(props: MeshTransformEditorProps) {
  const { app, surface, busy } = props;
  const hasZones = Boolean(app && app.zones.length > 0);
  const hasDownstreamFfd = Boolean(app?.ffd || (app?.ffd_blocks?.length ?? 0) > 0);

  const [tab, setTab] = useState<"translate" | "rotate" | "scale">("translate");
  const [selectedZones, setSelectedZones] = useState<number[]>([]);
  const [tx, setTx] = useState("0");
  const [ty, setTy] = useState("0");
  const [tz, setTz] = useState("0");
  const [ox, setOx] = useState("0");
  const [oy, setOy] = useState("0");
  const [oz, setOz] = useState("0");
  const [ax, setAx] = useState("0");
  const [ay, setAy] = useState("0");
  const [az, setAz] = useState("1");
  const [angleDeg, setAngleDeg] = useState("0");
  const [uniformScale, setUniformScale] = useState(true);
  const [sx, setSx] = useState("1");
  const [sy, setSy] = useState("1");
  const [sz, setSz] = useState("1");
  const [transformError, setTransformError] = useState<string | null>(null);

  useEffect(() => {
    const zones = app?.zones ?? [];
    const validIds = new Set(zones.map((z) => z.zone_index));
    setSelectedZones((prev) => {
      const kept = prev.filter((id) => validIds.has(id));
      return kept.length > 0 ? kept : zones.map((z) => z.zone_index);
    });
  }, [app?.zones]);

  const toggleZone = (zi: number, checked: boolean) => {
    setSelectedZones((prev) => {
      if (checked) return prev.includes(zi) ? prev : [...prev, zi];
      return prev.filter((id) => id !== zi);
    });
  };

  const anyTransformed = Boolean(
    app?.zones.some((z) => selectedZones.includes(z.zone_index) && z.transformed)
  );

  const handleApplyTransform = () => {
    if (selectedZones.length === 0) return;
    setTransformError(null);
    if (tab === "translate") {
      props.onTransformMesh({
        zone_indices: selectedZones,
        op: "translate",
        vector: [numVal(tx, 0), numVal(ty, 0), numVal(tz, 0)]
      });
    } else if (tab === "rotate") {
      const rotAxis: Vec3 = [numVal(ax, 0), numVal(ay, 0), numVal(az, 1)];
      if (Math.hypot(rotAxis[0], rotAxis[1], rotAxis[2]) <= 0) {
        setTransformError("Rotation axis must be a non-zero vector.");
        return;
      }
      props.onTransformMesh({
        zone_indices: selectedZones,
        op: "rotate",
        origin: [numVal(ox, 0), numVal(oy, 0), numVal(oz, 0)],
        axis: rotAxis,
        angle_deg: numVal(angleDeg, 0)
      });
    } else {
      const fx = parseFloat(sx);
      const fy = uniformScale ? fx : parseFloat(sy);
      const fz = uniformScale ? fx : parseFloat(sz);
      if (
        !Number.isFinite(fx) ||
        !Number.isFinite(fy) ||
        !Number.isFinite(fz) ||
        fx <= 0 ||
        fy <= 0 ||
        fz <= 0
      ) {
        setTransformError("Scale factors must be finite and greater than 0.");
        return;
      }
      props.onTransformMesh({
        zone_indices: selectedZones,
        op: "scale",
        factors: [fx, fy, fz]
      });
    }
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
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Mesh Transform Panels" width={334}>
          <FloatingMicaCard
            title="Mesh Transform"
            defaultOpen={true}
            highlighted
            statusPill={
              anyTransformed ? <span className="status-badge warn">Transformed</span> : undefined
            }
          >
            {!hasZones || !app ? (
              <div className="hint-text">
                Connect an upstream mesh before applying baseline transforms.
              </div>
            ) : (
              <>
                {hasDownstreamFfd && (
                  <div className="cad-warn-banner">
                    An FFD parameterization exists downstream. Baseline transforms require
                    rebuilding FFD blocks so control-point embeddings stay consistent.
                  </div>
                )}

                <div className="field-stack" style={{ marginBottom: 8 }}>
                  <div className="field-row" style={{ marginBottom: 2 }}>
                    <span className="field-label">Target Zones</span>
                    <Button
                      size="small"
                      appearance="subtle"
                      onClick={() => setSelectedZones(app.zones.map((z) => z.zone_index))}
                    >
                      All
                    </Button>
                  </div>
                  <div style={{ display: "flex", flexDirection: "column", gap: 1 }}>
                    {app.zones.map((z) => (
                      <div key={z.zone_index} className="field-row" style={{ marginBottom: 0 }}>
                        <Checkbox
                          size="medium"
                          label={z.name}
                          checked={selectedZones.includes(z.zone_index)}
                          onChange={(_, d) => toggleZone(z.zone_index, Boolean(d.checked))}
                        />
                        {z.transformed && <span className="status-badge warn">MOD</span>}
                      </div>
                    ))}
                  </div>
                </div>

                <div style={{ display: "flex", gap: 4, marginBottom: 8 }}>
                  {(["translate", "rotate", "scale"] as const).map((m) => (
                    <ToggleButton
                      key={m}
                      size="small"
                      appearance="subtle"
                      style={{ flex: 1 }}
                      checked={tab === m}
                      onClick={() => {
                        setTransformError(null);
                        setTab(m);
                      }}
                    >
                      {m === "translate" ? "Translate" : m === "rotate" ? "Rotate" : "Scale"}
                    </ToggleButton>
                  ))}
                </div>

                {tab === "translate" && (
                  <div className="field-stack">
                    <span className="field-label">Translation Vector (dx, dy, dz)</span>
                    <div className="vec3-grid">
                      <div className="vec3-cell">
                        <span className="vec3-axis">X</span>
                        <FluentNumberInput ariaLabel="Translate X" value={parseFloat(tx) || 0} onChange={(v) => setTx(String(v))} />
                      </div>
                      <div className="vec3-cell">
                        <span className="vec3-axis">Y</span>
                        <FluentNumberInput ariaLabel="Translate Y" value={parseFloat(ty) || 0} onChange={(v) => setTy(String(v))} />
                      </div>
                      <div className="vec3-cell">
                        <span className="vec3-axis">Z</span>
                        <FluentNumberInput ariaLabel="Translate Z" value={parseFloat(tz) || 0} onChange={(v) => setTz(String(v))} />
                      </div>
                    </div>
                  </div>
                )}

                {tab === "rotate" && (
                  <>
                    <div className="field-stack">
                      <span className="field-label">Origin</span>
                      <div className="vec3-grid">
                        <div className="vec3-cell">
                          <span className="vec3-axis">X</span>
                          <FluentNumberInput ariaLabel="Rotate origin X" value={parseFloat(ox) || 0} onChange={(v) => setOx(String(v))} />
                        </div>
                        <div className="vec3-cell">
                          <span className="vec3-axis">Y</span>
                          <FluentNumberInput ariaLabel="Rotate origin Y" value={parseFloat(oy) || 0} onChange={(v) => setOy(String(v))} />
                        </div>
                        <div className="vec3-cell">
                          <span className="vec3-axis">Z</span>
                          <FluentNumberInput ariaLabel="Rotate origin Z" value={parseFloat(oz) || 0} onChange={(v) => setOz(String(v))} />
                        </div>
                      </div>
                    </div>
                    <div className="field-stack">
                      <div className="field-row" style={{ marginBottom: 0 }}>
                        <span className="field-label">Axis</span>
                        <div style={{ display: "flex", gap: 3 }}>
                          <Button size="small" appearance="subtle" onClick={() => { setAx("1"); setAy("0"); setAz("0"); }}>X</Button>
                          <Button size="small" appearance="subtle" onClick={() => { setAx("0"); setAy("1"); setAz("0"); }}>Y</Button>
                          <Button size="small" appearance="subtle" onClick={() => { setAx("0"); setAy("0"); setAz("1"); }}>Z</Button>
                        </div>
                      </div>
                      <div className="vec3-grid">
                        <div className="vec3-cell">
                          <span className="vec3-axis">X</span>
                          <FluentNumberInput ariaLabel="Rotate axis X" value={parseFloat(ax) || 0} onChange={(v) => setAx(String(v))} />
                        </div>
                        <div className="vec3-cell">
                          <span className="vec3-axis">Y</span>
                          <FluentNumberInput ariaLabel="Rotate axis Y" value={parseFloat(ay) || 0} onChange={(v) => setAy(String(v))} />
                        </div>
                        <div className="vec3-cell">
                          <span className="vec3-axis">Z</span>
                          <FluentNumberInput ariaLabel="Rotate axis Z" value={parseFloat(az) || 0} onChange={(v) => setAz(String(v))} />
                        </div>
                      </div>
                    </div>
                    <div className="field-row">
                      <span className="field-label">Angle (deg)</span>
                      <FluentNumberInput
                        ariaLabel="Rotate angle"
                        style={{ width: 96 }}
                        value={parseFloat(angleDeg) || 0}
                        onChange={(v) => setAngleDeg(String(v))}
                      />
                    </div>
                  </>
                )}

                {tab === "scale" && (
                  <>
                    <div className="field-row">
                      <span className="field-label">Uniform Scale</span>
                      <Switch checked={uniformScale} onChange={(_, d) => setUniformScale(d.checked)} />
                    </div>
                    {uniformScale ? (
                      <div className="field-row">
                        <span className="field-label">Factor</span>
                        <FluentNumberInput
                          ariaLabel="Scale factor"
                          style={{ width: 96 }}
                          min={0.0001}
                          positive
                          value={finiteOr(sx, 1)}
                          onChange={(v) => setSx(String(v))}
                        />
                      </div>
                    ) : (
                      <div className="field-stack">
                        <span className="field-label">Scale Factors (sx, sy, sz)</span>
                        <div className="vec3-grid">
                          <div className="vec3-cell">
                            <span className="vec3-axis">X</span>
                            <FluentNumberInput ariaLabel="Scale X" min={0.0001} positive value={finiteOr(sx, 1)} onChange={(v) => setSx(String(v))} />
                          </div>
                          <div className="vec3-cell">
                            <span className="vec3-axis">Y</span>
                            <FluentNumberInput ariaLabel="Scale Y" min={0.0001} positive value={finiteOr(sy, 1)} onChange={(v) => setSy(String(v))} />
                          </div>
                          <div className="vec3-cell">
                            <span className="vec3-axis">Z</span>
                            <FluentNumberInput ariaLabel="Scale Z" min={0.0001} positive value={finiteOr(sz, 1)} onChange={(v) => setSz(String(v))} />
                          </div>
                        </div>
                      </div>
                    )}
                  </>
                )}

                {transformError && (
                  <div className="hint-text" style={{ color: "var(--cad-err)", marginTop: 4 }}>
                    {transformError}
                  </div>
                )}

                <div className="field-row" style={{ marginTop: 8, marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="primary"
                    className="fluent-cta-btn"
                    style={{ flex: 1 }}
                    disabled={busy || selectedZones.length === 0}
                    onClick={handleApplyTransform}
                  >
                    Apply {tab === "translate" ? "Translate" : tab === "rotate" ? "Rotate" : "Scale"}
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    icon={<ArrowResetRegular fontSize={16} />}
                    disabled={busy || selectedZones.length === 0}
                    onClick={() =>
                      props.onTransformMesh({ zone_indices: selectedZones, op: "reset" })
                    }
                    title="Restore unmodified baseline coordinates"
                  >
                    Reset
                  </Button>
                </div>
              </>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
