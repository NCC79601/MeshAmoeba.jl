import { useMemo, useState } from "react";
import { Button, Input, Spinner, ToggleButton } from "@fluentui/react-components";
import {
  Add16Regular,
  Cursor16Regular,
  Delete16Regular,
  Dismiss12Regular,
  Search16Regular
} from "@fluentui/react-icons";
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
import { formatPatchDisplayName } from "../../state/store";
import { SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface SurfaceProjectionEditorProps {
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
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onSurfaceConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
}

const SC_KIND_OPTIONS = [
  { value: "plane_projection", label: "Plane Projection" },
  { value: "mirrored_cp", label: "Mirrored Control Points" }
];

function parseIntList(raw: string): number[] {
  return raw
    .split(",")
    .map((s) => parseInt(s.trim(), 10))
    .filter((v) => !Number.isNaN(v) && v >= 1);
}

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function SurfaceProjectionEditor(props: SurfaceProjectionEditorProps) {
  const { app, surface, busy } = props;
  const hasZones = Boolean(app && app.zones.length > 0);
  const patchEntries = useMemo(() => {
    const zones = app?.zones ?? [];
    const nameCounts = new Map<string, number>();
    for (const z of zones) {
      for (const p of z.patches) {
        nameCounts.set(p.name, (nameCounts.get(p.name) ?? 0) + 1);
      }
    }
    return zones.flatMap((z) =>
      z.patches.map((p) => {
        const dup = (nameCounts.get(p.name) ?? 0) > 1;
        const key = dup ? `${z.name}:${p.name}` : p.name;
        const disp = formatPatchDisplayName(z.name, p.name, zones);
        const label = disp.zoneTag ? `${disp.zoneTag} ${disp.name}` : disp.name;
        return { key, label, zoneIndex: z.zone_index, zoneName: z.name, patchName: p.name };
      })
    );
  }, [app?.zones]);

  const planeRefs = useMemo(
    () => (app?.ref_geom ?? []).filter((r) => r.kind === "plane"),
    [app?.ref_geom]
  );

  const [pickingPatches, setPickingPatches] = useState(false);
  const [scOpen, setScOpen] = useState(false);
  const [scKind, setScKind] = useState<"plane_projection" | "mirrored_cp">("plane_projection");
  const [scName, setScName] = useState("");
  const [scPatches, setScPatches] = useState<string[]>([]);
  const [scSearch, setScSearch] = useState("");
  const [scRefPlane, setScRefPlane] = useState("");
  const [scOrigin, setScOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [scNormal, setScNormal] = useState<[string, string, string]>(["0", "1", "0"]);
  const [scSrcIdx, setScSrcIdx] = useState("1");
  const [scMirIdx, setScMirIdx] = useState("2");
  const [scClampIdx, setScClampIdx] = useState("");
  const [scError, setScError] = useState<string | null>(null);

  const handleToolModeChange = (mode: ToolMode) => {
    if (mode !== "select") setPickingPatches(false);
    props.onToolMode(mode);
  };

  const handleCreateSc = async () => {
    const originVec: Vec3 = [numVal(scOrigin[0], 0), numVal(scOrigin[1], 0), numVal(scOrigin[2], 0)];
    const normalVec: Vec3 = [numVal(scNormal[0], 0), numVal(scNormal[1], 1), numVal(scNormal[2], 0)];
    if (!scRefPlane && Math.hypot(normalVec[0], normalVec[1], normalVec[2]) <= 1e-12) {
      setScError("Plane normal must be a non-zero vector when no Reference Plane is chosen.");
      return;
    }
    const srcList = parseIntList(scSrcIdx);
    const mirList = parseIntList(scMirIdx);
    if (scKind === "plane_projection" && scPatches.length === 0) {
      setScError("Select at least one target patch for Plane Projection.");
      return;
    }
    if (scKind === "mirrored_cp") {
      if (srcList.length === 0 || srcList.length !== mirList.length) {
        setScError("Source CPs and Mirror CPs must be non-empty and have equal length.");
        return;
      }
    }
    setScError(null);
    const ok = await props.onSurfaceConstraintAction({
      action: "create",
      name: scName.trim(),
      kind: scKind,
      type: scKind,
      patches: scKind === "plane_projection" ? scPatches : [],
      src_indices: scKind === "mirrored_cp" ? srcList : [],
      mirror_indices: scKind === "mirrored_cp" ? mirList : [],
      clamped_indices: scKind === "mirrored_cp" ? parseIntList(scClampIdx) : [],
      node_indices: [],
      origin: originVec,
      normal: normalVec,
      ref_plane: scRefPlane
    });
    if (ok) {
      setScOpen(false);
      setScName("");
      setScPatches([]);
      setScError(null);
      setPickingPatches(false);
    }
  };

  const planeAndMirror = useMemo(
    () =>
      (app?.surface_constraints ?? []).filter(
        (sc) => sc.kind === "plane_projection" || sc.kind === "mirrored_cp"
      ),
    [app?.surface_constraints]
  );

  const refPlaneOptions = useMemo(
    () => [
      { value: "", label: "(Explicit Origin / Normal)" },
      ...planeRefs.map((r) => ({ value: r.name, label: r.name }))
    ],
    [planeRefs]
  );

  const resolvePatchKey = (zoneIndex: number, patchName: string): string => {
    const found = patchEntries.find(
      (e) => e.zoneIndex === zoneIndex && e.patchName === patchName
    );
    return found ? found.key : patchName;
  };

  const selectedPatches: SelectedPatchRef[] = useMemo(() => {
    const out: SelectedPatchRef[] = [];
    const fallbackZone = app?.zones[0]?.zone_index ?? 1;
    for (const k of scPatches) {
      const hit = patchEntries.find((e) => e.key === k || e.patchName === k);
      if (hit) out.push({ zoneIndex: hit.zoneIndex, name: hit.patchName });
      else out.push({ zoneIndex: fallbackZone, name: k });
    }
    return out;
  }, [app?.zones, patchEntries, scPatches]);

  const filteredCandidates = useMemo(() => {
    const q = scSearch.trim().toLowerCase();
    return patchEntries.filter(
      (e) =>
        !scPatches.includes(e.key) &&
        (!q || e.label.toLowerCase().includes(q) || e.key.toLowerCase().includes(q))
    );
  }, [patchEntries, scPatches, scSearch]);

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={false}
        onToolMode={handleToolModeChange}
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
          selectedPatches={selectedPatches}
          xrayUnselectedOnSelect={pickingPatches}
          brushSelect={pickingPatches}
          onSelectPatches={(patches, additive) => {
            if (!pickingPatches) return;
            const keys = patches.map((p) => resolvePatchKey(p.zoneIndex, p.name));
            setScPatches((prev) =>
              additive ? Array.from(new Set([...prev, ...keys])) : Array.from(new Set(keys))
            );
          }}
          onTogglePatchSelection={(patch) => {
            if (!pickingPatches) return;
            const key = resolvePatchKey(patch.zoneIndex, patch.name);
            setScPatches((prev) =>
              prev.includes(key) ? prev.filter((x) => x !== key) : [...prev, key]
            );
          }}
          onSelectPatch={(sel) => {
            if (!sel || !pickingPatches) return;
            const key = resolvePatchKey(sel.zoneIndex, sel.patchName);
            setScPatches((prev) => (prev.includes(key) ? prev : [...prev, key]));
          }}
          toolMode={pickingPatches ? "select" : props.toolMode}
          selection={{ kind: "none" }}
          constraints={[]}
          anyViolated={false}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={handleToolModeChange}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Surface Projection Panels" width={348}>
          {!hasZones || !app ? (
            <FloatingMicaCard title="Surface Projection" defaultOpen={true}>
              <div className="hint-text">Import a mesh first to configure surface constraints.</div>
            </FloatingMicaCard>
          ) : (
            <FloatingMicaCard
              title="Surface Constraints"
              defaultOpen={true}
              highlighted
              headerActions={
                <Button
                  size="small"
                  appearance="subtle"
                  icon={<Add16Regular />}
                  onClick={() => setScOpen((v) => !v)}
                >
                  New
                </Button>
              }
            >
              <div className="hint-text" style={{ marginBottom: 6 }}>
                Optional post-FFD <strong>Plane Projection</strong> and{" "}
                <strong>Mirrored Control Points</strong> constraints. Configure endwalls,
                periodicity, and tip clearances in <strong>Boundary Conditions</strong>.
              </div>

              {scOpen && (
                <div className="mica-subform" style={{ marginBottom: 8 }}>
                  <div className="field-row">
                    <span className="field-label">Type</span>
                    <FluentDropdown
                      ariaLabel="Surface Constraint Type"
                      style={{ width: 176 }}
                      value={scKind}
                      options={SC_KIND_OPTIONS}
                      onChange={(v) => setScKind(v as "plane_projection" | "mirrored_cp")}
                    />
                  </div>
                  <div className="field-row">
                    <span className="field-label">Name</span>
                    <Input
                      size="small"
                      style={{ width: 176 }}
                      placeholder="Auto"
                      value={scName}
                      onChange={(_, d) => setScName(d.value)}
                    />
                  </div>
                  <div className="field-row">
                    <span className="field-label">Reference Plane</span>
                    <FluentDropdown
                      ariaLabel="Reference Plane"
                      style={{ width: 176 }}
                      value={scRefPlane}
                      options={refPlaneOptions}
                      onChange={setScRefPlane}
                    />
                  </div>

                  {!scRefPlane && (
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
                                value={scOrigin[i]}
                                onChange={(e) => {
                                  const next: [string, string, string] = [...scOrigin];
                                  next[i] = e.target.value;
                                  setScOrigin(next);
                                }}
                              />
                            </div>
                          ))}
                        </div>
                      </div>
                      <div className="field-stack">
                        <span className="field-label">Normal (nx, ny, nz)</span>
                        <div className="vec3-grid">
                          {(["X", "Y", "Z"] as const).map((ax, i) => (
                            <div key={ax} className="vec3-cell">
                              <span className="vec3-axis">{ax}</span>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={scNormal[i]}
                                onChange={(e) => {
                                  const next: [string, string, string] = [...scNormal];
                                  next[i] = e.target.value;
                                  setScNormal(next);
                                }}
                              />
                            </div>
                          ))}
                        </div>
                      </div>
                    </>
                  )}

                  {scKind === "plane_projection" ? (
                    <div className="field-stack" style={{ marginTop: 4 }}>
                      <div className="field-row" style={{ marginBottom: 2 }}>
                        <span className="field-label">Target Patches</span>
                        <ToggleButton
                          size="small"
                          appearance={pickingPatches ? "primary" : "subtle"}
                          checked={pickingPatches}
                          icon={<Cursor16Regular />}
                          onClick={() => {
                            const next = !pickingPatches;
                            setPickingPatches(next);
                            if (next) props.onToolMode("select");
                          }}
                        >
                          {pickingPatches ? "Picking…" : "Pick 3D"}
                        </ToggleButton>
                      </div>
                      <div style={{ display: "flex", flexWrap: "wrap", gap: 4, marginBottom: 4 }}>
                        {scPatches.map((k) => (
                          <span
                            key={k}
                            className="role-pill"
                            style={{ display: "inline-flex", alignItems: "center", gap: 4 }}
                          >
                            {k}
                            <button
                              type="button"
                              className="vis-btn"
                              style={{ padding: 0 }}
                              onClick={() => setScPatches((prev) => prev.filter((x) => x !== k))}
                            >
                              <Dismiss12Regular />
                            </button>
                          </span>
                        ))}
                      </div>
                      <Input
                        size="small"
                        contentBefore={<Search16Regular />}
                        placeholder="Search patches..."
                        value={scSearch}
                        onChange={(_, d) => setScSearch(d.value)}
                      />
                      <div style={{ maxHeight: 110, overflowY: "auto", marginTop: 4 }}>
                        {filteredCandidates.slice(0, 40).map((e) => (
                          <button
                            key={e.key}
                            type="button"
                            className="tree-row"
                            style={{ width: "100%", textAlign: "left", paddingLeft: 6 }}
                            onClick={() =>
                              setScPatches((prev) =>
                                prev.includes(e.key) ? prev : [...prev, e.key]
                              )
                            }
                          >
                            <span className="tree-label-text">{e.label}</span>
                          </button>
                        ))}
                      </div>
                    </div>
                  ) : (
                    <>
                      <div className="field-row">
                        <span className="field-label">Source CPs</span>
                        <Input
                          size="small"
                          style={{ width: 156 }}
                          placeholder="1, 3"
                          value={scSrcIdx}
                          onChange={(_, d) => setScSrcIdx(d.value)}
                        />
                      </div>
                      <div className="field-row">
                        <span className="field-label">Mirror CPs</span>
                        <Input
                          size="small"
                          style={{ width: 156 }}
                          placeholder="2, 4"
                          value={scMirIdx}
                          onChange={(_, d) => setScMirIdx(d.value)}
                        />
                      </div>
                      <div className="field-row">
                        <span className="field-label">Clamped CPs</span>
                        <Input
                          size="small"
                          style={{ width: 156 }}
                          placeholder="Optional"
                          value={scClampIdx}
                          onChange={(_, d) => setScClampIdx(d.value)}
                        />
                      </div>
                    </>
                  )}

                  {scError && (
                    <div className="cad-warn-banner" style={{ marginTop: 6, marginBottom: 0 }}>
                      {scError}
                    </div>
                  )}

                  <div className="field-row" style={{ marginTop: 6, marginBottom: 0 }}>
                    <Button
                      size="small"
                      appearance="primary"
                      className="fluent-cta-btn"
                      style={{ flex: 1 }}
                      icon={busy ? <Spinner size="tiny" /> : undefined}
                      disabled={busy}
                      onClick={() => void handleCreateSc()}
                    >
                      Create
                    </Button>
                    <Button size="small" appearance="secondary" onClick={() => setScOpen(false)}>
                      Cancel
                    </Button>
                  </div>
                </div>
              )}

              {planeAndMirror.length === 0 ? (
                <div className="hint-text">No plane projection or mirror constraints configured.</div>
              ) : (
                <div className="mica-scroll-list mica-scroll-fade">
                  {planeAndMirror.map((sc) => (
                    <div key={sc.name} className="tree-row" style={{ paddingLeft: 6 }}>
                      <span className="tree-label">
                        <span className="tree-label-text">{sc.name}</span>
                      </span>
                      <span className="tree-actions">
                        <span className="role-pill">
                          {sc.kind === "plane_projection" ? "Plane" : "Mirror"}
                        </span>
                        <button
                          type="button"
                          className="vis-btn"
                          title={`Delete ${sc.name}`}
                          onClick={() =>
                            void props.onSurfaceConstraintAction({
                              action: "delete",
                              name: sc.name
                            })
                          }
                        >
                          <Delete16Regular />
                        </button>
                      </span>
                    </div>
                  ))}
                </div>
              )}
            </FloatingMicaCard>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
