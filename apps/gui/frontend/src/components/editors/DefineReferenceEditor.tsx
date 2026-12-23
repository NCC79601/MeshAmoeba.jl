import { useEffect, useRef, useState } from "react";
import { Button, Input, Spinner } from "@fluentui/react-components";
import {
  Add16Regular,
  Checkmark16Regular,
  Delete16Regular,
  Dismiss16Regular,
  Edit16Regular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  PickedSurfaceHit,
  ProjectionMode,
  SelectionItem,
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

export interface DefineReferenceEditorProps {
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
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelect: (sel: SelectionItem) => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onClearPick: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onRefGeomAction: (body: Record<string, unknown>) => Promise<boolean>;
}

type RefKind = "point" | "axis" | "plane" | "curve";

const KIND_LABELS: Record<string, string> = {
  point: "Point",
  axis: "Axis",
  plane: "Plane",
  curve: "Curve"
};

const REF_KIND_OPTIONS = [
  { value: "point", label: "Reference Point" },
  { value: "axis", label: "Reference Axis" },
  { value: "plane", label: "Reference Plane" },
  { value: "curve", label: "Reference Curve" }
];

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function DefineReferenceEditor(props: DefineReferenceEditorProps) {
  const { app, surface, lastPick, selection, busy } = props;
  const hasZones = Boolean(app && app.zones.length > 0);
  const ffdBlocks = app?.ffd_blocks ?? [];

  const [kind, setKind] = useState<RefKind>("point");
  const [name, setName] = useState("");
  const [origin, setOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [vector, setVector] = useState<[string, string, string]>(["0", "0", "1"]);
  const [curvePoints, setCurvePoints] = useState<[string, string, string][]>([
    ["0", "0", "0"],
    ["1", "0", "0"]
  ]);
  const [dependencies, setDependencies] = useState<string[]>([]);

  const [renamingName, setRenamingName] = useState<string | null>(null);
  const [renameDraft, setRenameDraft] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const committingRenameRef = useRef(false);

  useEffect(() => {
    if (!lastPick) return;
    setOrigin([
      String(Number(lastPick.point[0].toFixed(5))),
      String(Number(lastPick.point[1].toFixed(5))),
      String(Number(lastPick.point[2].toFixed(5)))
    ]);
    setVector([
      String(Number(lastPick.normal[0].toFixed(5))),
      String(Number(lastPick.normal[1].toFixed(5))),
      String(Number(lastPick.normal[2].toFixed(5)))
    ]);
  }, [lastPick]);

  const toggleDependency = (blockName: string) => {
    setDependencies((prev) =>
      prev.includes(blockName) ? prev.filter((x) => x !== blockName) : [...prev, blockName]
    );
  };

  const handleCreate = async () => {
    const origVec: Vec3 = [numVal(origin[0], 0), numVal(origin[1], 0), numVal(origin[2], 0)];
    const dirVec: Vec3 = [numVal(vector[0], 0), numVal(vector[1], 0), numVal(vector[2], 1)];
    if (
      (kind === "axis" || kind === "plane") &&
      Math.hypot(dirVec[0], dirVec[1], dirVec[2]) <= 1e-12
    ) {
      setFormError(
        kind === "axis"
          ? "Axis direction vector must be non-zero."
          : "Plane normal vector must be non-zero."
      );
      return;
    }
    setFormError(null);
    const pts: Vec3[] =
      kind === "curve"
        ? curvePoints.map((p) => [numVal(p[0], 0), numVal(p[1], 0), numVal(p[2], 0)])
        : [];
    const ok = await props.onRefGeomAction({
      action: "create",
      name: name.trim(),
      kind,
      origin: origVec,
      vector: dirVec,
      points: pts,
      dependencies
    });
    if (ok) {
      setName("");
      props.onClearPick();
    }
  };

  const commitRename = async (oldName: string) => {
    if (committingRenameRef.current) return;
    committingRenameRef.current = true;
    const trimmed = renameDraft.trim();
    setRenamingName(null);
    try {
      if (!trimmed || trimmed === oldName) return;
      await props.onRefGeomAction({ action: "rename", name: oldName, new_name: trimmed });
    } finally {
      committingRenameRef.current = false;
    }
  };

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
          theme={props.theme}
          surface={surface}
          liveCoords={props.liveCoords}
          obstacles={{}}
          refGeom={app?.ref_geom ?? []}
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
          selection={selection}
          constraints={[]}
          anyViolated={false}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onPickHit={props.onPickHit}
          onClearPick={props.onClearPick}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={lastPick}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Reference Geometry Panels" width={334}>
          {!hasZones || !app ? (
            <FloatingMicaCard title="Reference Entities" defaultOpen={true}>
              <div className="hint-text">Import a mesh first to define reference geometry.</div>
            </FloatingMicaCard>
          ) : (
            <>
              <FloatingMicaCard title="Reference Entities" defaultOpen={true}>
                {app.ref_geom.length === 0 ? (
                  <div className="hint-text">
                    No reference geometry yet. Use Pick Point / Pick Face or create one below.
                  </div>
                ) : (
                  <div className="mica-scroll-list mica-scroll-fade">
                    {app.ref_geom.map((r) => {
                      const isSel = selection.kind === "ref_geom" && selection.name === r.name;
                      const isRenaming = renamingName === r.name;
                      return (
                        <div
                          key={r.name}
                          className={`tree-row ${isSel ? "selected" : ""}`}
                          style={{ paddingLeft: 6 }}
                          onClick={() => props.onSelect({ kind: "ref_geom", name: r.name })}
                        >
                          <span className="tree-label">
                            {isRenaming ? (
                              <input
                                className="tree-inline-input"
                                autoFocus
                                value={renameDraft}
                                onClick={(e) => e.stopPropagation()}
                                onChange={(e) => setRenameDraft(e.target.value)}
                                onKeyDown={(e) => {
                                  e.stopPropagation();
                                  if (e.key === "Enter") void commitRename(r.name);
                                  else if (e.key === "Escape") setRenamingName(null);
                                }}
                                onBlur={() => void commitRename(r.name)}
                              />
                            ) : (
                              <span className="tree-label-text">{r.name}</span>
                            )}
                          </span>
                          <span className="tree-actions">
                            {isRenaming ? (
                              <>
                                <button
                                  type="button"
                                  className="vis-btn"
                                  onMouseDown={(e) => {
                                    e.preventDefault();
                                    e.stopPropagation();
                                    void commitRename(r.name);
                                  }}
                                >
                                  <Checkmark16Regular />
                                </button>
                                <button
                                  type="button"
                                  className="vis-btn"
                                  onMouseDown={(e) => {
                                    e.preventDefault();
                                    e.stopPropagation();
                                    setRenamingName(null);
                                  }}
                                >
                                  <Dismiss16Regular />
                                </button>
                              </>
                            ) : (
                              <>
                                <span className="role-pill">{KIND_LABELS[r.kind] ?? r.kind}</span>
                                <button
                                  type="button"
                                  className="vis-btn"
                                  title={`Rename ${r.name}`}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    setRenamingName(r.name);
                                    setRenameDraft(r.name);
                                  }}
                                >
                                  <Edit16Regular />
                                </button>
                                <button
                                  type="button"
                                  className="vis-btn"
                                  title={`Delete ${r.name}`}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    void props.onRefGeomAction({ action: "delete", name: r.name });
                                  }}
                                >
                                  <Delete16Regular />
                                </button>
                              </>
                            )}
                          </span>
                        </div>
                      );
                    })}
                  </div>
                )}
              </FloatingMicaCard>

              <FloatingMicaCard title="Create Reference" defaultOpen={true} highlighted>
                {lastPick && (
                  <div className="mica-subform" style={{ marginBottom: 8 }}>
                    <div className="field-row" style={{ marginBottom: 4 }}>
                      <span style={{ fontWeight: 600, fontSize: 11 }}>
                        Picked on {lastPick.patchName}
                      </span>
                      <Button
                        size="small"
                        appearance="subtle"
                        icon={<Dismiss16Regular />}
                        onClick={props.onClearPick}
                      />
                    </div>
                    <div className="kv-grid">
                      <span className="kv-k">Point</span>
                      <span className="kv-v">
                        {lastPick.point.map((v) => v.toFixed(4)).join(", ")}
                      </span>
                      <span className="kv-k">Normal</span>
                      <span className="kv-v">
                        {lastPick.normal.map((v) => v.toFixed(3)).join(", ")}
                      </span>
                    </div>
                    {kind === "curve" && (
                      <Button
                        size="small"
                        appearance="secondary"
                        style={{ width: "100%", marginTop: 6 }}
                        onClick={() =>
                          setCurvePoints((prev) => [
                            ...prev,
                            [
                              String(Number(lastPick.point[0].toFixed(5))),
                              String(Number(lastPick.point[1].toFixed(5))),
                              String(Number(lastPick.point[2].toFixed(5)))
                            ]
                          ])
                        }
                      >
                        Append Picked Point to Curve
                      </Button>
                    )}
                  </div>
                )}

                <div className="field-row">
                  <span className="field-label">Entity Kind</span>
                  <FluentDropdown
                    ariaLabel="Entity Kind"
                    style={{ width: 162 }}
                    value={kind}
                    options={REF_KIND_OPTIONS}
                    onChange={(v) => setKind(v as RefKind)}
                  />
                </div>

                <div className="field-row">
                  <span className="field-label">Name</span>
                  <Input
                    size="small"
                    style={{ width: 162 }}
                    placeholder={`Auto (e.g. ${kind}_1)`}
                    value={name}
                    onChange={(_, d) => setName(d.value)}
                  />
                </div>

                {kind !== "curve" ? (
                  <>
                    <div className="field-stack">
                      <span className="field-label">Origin (x, y, z)</span>
                      <div className="vec3-grid">
                        {(["X", "Y", "Z"] as const).map((ax, i) => (
                          <div key={ax} className="vec3-cell">
                            <span className="vec3-axis">{ax}</span>
                            <input
                              className="cad-input"
                              type="number"
                              step="0.01"
                              value={origin[i]}
                              onChange={(e) => {
                                const next: [string, string, string] = [...origin];
                                next[i] = e.target.value;
                                setOrigin(next);
                              }}
                            />
                          </div>
                        ))}
                      </div>
                    </div>

                    {(kind === "axis" || kind === "plane") && (
                      <div className="field-stack">
                        <span className="field-label">
                          {kind === "axis" ? "Axis Direction (dx, dy, dz)" : "Plane Normal (nx, ny, nz)"}
                        </span>
                        <div className="vec3-grid">
                          {(["X", "Y", "Z"] as const).map((ax, i) => (
                            <div key={ax} className="vec3-cell">
                              <span className="vec3-axis">{ax}</span>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={vector[i]}
                                onChange={(e) => {
                                  const next: [string, string, string] = [...vector];
                                  next[i] = e.target.value;
                                  setVector(next);
                                }}
                              />
                            </div>
                          ))}
                        </div>
                      </div>
                    )}
                  </>
                ) : (
                  <div className="field-stack">
                    <div className="field-row" style={{ marginBottom: 3 }}>
                      <span className="field-label">Curve Points ({curvePoints.length})</span>
                      <Button
                        size="small"
                        appearance="subtle"
                        icon={<Add16Regular />}
                        onClick={() => setCurvePoints((prev) => [...prev, ["0", "0", "0"]])}
                      >
                        Add Point
                      </Button>
                    </div>
                    <div
                      className="path-row"
                      style={{
                        marginBottom: 2,
                        paddingLeft: 24,
                        paddingRight: curvePoints.length > 2 ? 26 : 0
                      }}
                    >
                      <span className="field-label" style={{ flex: 1, textAlign: "center" }}>
                        X
                      </span>
                      <span className="field-label" style={{ flex: 1, textAlign: "center" }}>
                        Y
                      </span>
                      <span className="field-label" style={{ flex: 1, textAlign: "center" }}>
                        Z
                      </span>
                    </div>
                    {curvePoints.map((pt, idx) => (
                      <div key={`cp-${idx}`} className="path-row" style={{ marginBottom: 3 }}>
                        <span className="field-label" style={{ width: 20 }}>
                          {idx + 1}
                        </span>
                        {[0, 1, 2].map((c) => (
                          <input
                            key={c}
                            className="cad-input"
                            type="number"
                            step="0.01"
                            value={pt[c]}
                            onChange={(e) =>
                              setCurvePoints((prev) =>
                                prev.map((row, rIdx) => {
                                  if (rIdx !== idx) return row;
                                  const next: [string, string, string] = [...row];
                                  next[c] = e.target.value;
                                  return next;
                                })
                              )
                            }
                          />
                        ))}
                        {curvePoints.length > 2 && (
                          <button
                            type="button"
                            className="vis-btn"
                            onClick={() =>
                              setCurvePoints((prev) => prev.filter((_, rIdx) => rIdx !== idx))
                            }
                          >
                            <Delete16Regular />
                          </button>
                        )}
                      </div>
                    ))}
                  </div>
                )}

                {ffdBlocks.length > 0 && (
                  <div className="field-stack">
                    <span className="field-label">Upstream FFD Dependencies</span>
                    <div className="chip-list">
                      {ffdBlocks.map((b) => {
                        const active = dependencies.includes(b.name);
                        return (
                          <button
                            key={b.name}
                            type="button"
                            className={`dep-chip ${active ? "active" : ""}`}
                            onClick={() => toggleDependency(b.name)}
                          >
                            {b.name} ({b.dim}D)
                          </button>
                        );
                      })}
                    </div>
                  </div>
                )}

                {formError && (
                  <div className="cad-warn-banner" style={{ marginTop: 4, marginBottom: 0 }}>
                    {formError}
                  </div>
                )}

                <Button
                  size="small"
                  appearance="primary"
                  className="fluent-cta-btn"
                  style={{ width: "100%", marginTop: 6 }}
                  icon={busy ? <Spinner size="tiny" /> : undefined}
                  disabled={busy}
                  onClick={() => void handleCreate()}
                >
                  Create {KIND_LABELS[kind]}
                </Button>
              </FloatingMicaCard>
            </>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
