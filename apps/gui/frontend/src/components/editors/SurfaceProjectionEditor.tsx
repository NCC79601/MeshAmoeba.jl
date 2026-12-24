import { useEffect, useMemo, useState } from "react";
import { Button, Input, Spinner, Switch, ToggleButton } from "@fluentui/react-components";
import {
  Add16Regular,
  Cursor16Regular,
  Delete16Regular,
  Dismiss12Regular,
  Search16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  FlowpathResponse,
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
  onFfdAction: (body: Record<string, unknown>) => void;
  onSurfaceConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
}

const UNIT_SCALE_TO_METERS: Record<string, number> = {
  m: 1,
  cm: 0.01,
  mm: 0.001,
  in: 0.0254
};

const CLEARANCE_UNIT_OPTIONS = [
  { value: "mm", label: "mm" },
  { value: "cm", label: "cm" },
  { value: "m", label: "m" },
  { value: "in", label: "in" }
];

const CLEARANCE_ENDWALL_OPTIONS = [
  { value: "shroud", label: "Shroud" },
  { value: "hub", label: "Hub" }
];

interface ClearanceRowState {
  id: string;
  endwall: "hub" | "shroud";
  clearance: string;
  unit: "m" | "mm" | "cm" | "in";
  patches: string[];
  search: string;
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

type PickTarget = null | "endwall" | "mixing" | "plane_sc" | `clearance:${string}`;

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

  const [flowpath, setFlowpath] = useState<FlowpathResponse | null>(null);

  const [turboEnabled, setTurboEnabled] = useState(false);
  const [clearanceRows, setClearanceRows] = useState<ClearanceRowState[]>([]);

  const [endwallPatches, setEndwallPatches] = useState<string[]>([]);
  const [endwallSearch, setEndwallSearch] = useState("");
  const [mixingPatches, setMixingPatches] = useState<string[]>([]);
  const [mixingSearch, setMixingSearch] = useState("");
  const [swirlPreconditioning, setSwirlPreconditioning] = useState(false);
  const [pickTarget, setPickTarget] = useState<PickTarget>(null);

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

  const hasFfdBlocks = (app?.ffd_blocks?.length ?? 0) > 0;

  const nodeId = props.tabId.startsWith("node:") ? props.tabId.slice(5) : undefined;

  useEffect(() => {
    if (!hasZones) return;
    void api
      .fetchFlowpath({ zone_index: 0, node_id: nodeId })
      .then((res) => setFlowpath(res))
      .catch(() => undefined);
  }, [hasZones, app?.zones, nodeId]);

  useEffect(() => {
    const t = app?.turbomachinery;
    setTurboEnabled(Boolean(t));
    const rows: ClearanceRowState[] = [];
    if (t?.tip_clearances && t.tip_clearances.length > 0) {
      t.tip_clearances.forEach((entry, idx) => {
        const val = entry.clearance;
        rows.push({
          id: `tc-${idx}-${entry.endwall}`,
          endwall: entry.endwall === "hub" ? "hub" : "shroud",
          clearance: val !== null && val !== undefined ? String(Number((val / 0.001).toPrecision(5))) : "",
          unit: "mm",
          patches: [...(entry.patches ?? [])],
          search: ""
        });
      });
    } else {
      const hVal = t?.hub_tip_clearance ?? null;
      const hPatches = t?.hub_tip_patches ?? [];
      if (hVal !== null || hPatches.length > 0) {
        rows.push({
          id: "tc-legacy-hub",
          endwall: "hub",
          clearance: hVal !== null ? String(Number((hVal / 0.001).toPrecision(5))) : "",
          unit: "mm",
          patches: [...hPatches],
          search: ""
        });
      }
      const sVal = t?.shroud_tip_clearance ?? t?.tip_clearance ?? null;
      const sPatches = t?.shroud_tip_patches ?? [];
      if (sVal !== null || sPatches.length > 0) {
        rows.push({
          id: "tc-legacy-shroud",
          endwall: "shroud",
          clearance: sVal !== null ? String(Number((sVal / 0.001).toPrecision(5))) : "",
          unit: "mm",
          patches: [...sPatches],
          search: ""
        });
      }
    }
    setClearanceRows(rows);
    setEndwallPatches(t ? [...t.endwall_patches] : []);
    setMixingPatches(t ? [...t.mixing_plane_patches] : []);
    setSwirlPreconditioning(Boolean(t?.swirl_preconditioning));
  }, [app?.turbomachinery]);

  const handleToolModeChange = (mode: ToolMode) => {
    if (mode !== "select") setPickTarget(null);
    props.onToolMode(mode);
  };

  const updateClearanceRow = (
    id: string,
    updater: (row: ClearanceRowState) => ClearanceRowState
  ) => {
    setClearanceRows((prev) => prev.map((r) => (r.id === id ? updater(r) : r)));
  };

  const handleClearanceUnitChange = (id: string, nextUnit: "m" | "mm" | "cm" | "in") => {
    updateClearanceRow(id, (row) => {
      const oldScale = UNIT_SCALE_TO_METERS[row.unit] ?? 1;
      const newScale = UNIT_SCALE_TO_METERS[nextUnit] ?? 1;
      const parsed = parseFloat(row.clearance);
      const nextVal = Number.isFinite(parsed)
        ? String(Number(((parsed * oldScale) / newScale).toPrecision(6)))
        : row.clearance;
      return { ...row, unit: nextUnit, clearance: nextVal };
    });
  };

  const handleAddClearance = () => {
    const id = `tc-${Date.now()}-${clearanceRows.length}`;
    setClearanceRows((prev) => [
      ...prev,
      { id, endwall: "shroud", clearance: "", unit: "mm", patches: [], search: "" }
    ]);
  };

  const handleRemoveClearance = (id: string) => {
    setClearanceRows((prev) => prev.filter((r) => r.id !== id));
    if (pickTarget === `clearance:${id}`) setPickTarget(null);
  };

  const handleSaveTurbo = (forceEnable = turboEnabled) => {
    if (!hasFfdBlocks) return;
    if (!forceEnable) {
      props.onFfdAction({ action: "set_turbomachinery", enabled: false });
      return;
    }
    const parseMeters = (raw: string, unit: string): number | null => {
      const trimmed = raw.trim();
      if (!trimmed) return null;
      const p = parseFloat(trimmed);
      return Number.isFinite(p) ? p * (UNIT_SCALE_TO_METERS[unit] ?? 1) : null;
    };
    const tipClearances = clearanceRows.map((row) => ({
      endwall: row.endwall,
      clearance: parseMeters(row.clearance, row.unit) ?? 0,
      patches: [...row.patches]
    }));
    const firstHub = tipClearances.find((r) => r.endwall === "hub");
    const firstShroud = tipClearances.find((r) => r.endwall === "shroud");
    const allHubPatches = Array.from(
      new Set(tipClearances.filter((r) => r.endwall === "hub").flatMap((r) => r.patches))
    );
    const allShroudPatches = Array.from(
      new Set(tipClearances.filter((r) => r.endwall === "shroud").flatMap((r) => r.patches))
    );
    props.onFfdAction({
      action: "set_turbomachinery",
      enabled: true,
      tip_clearances: tipClearances,
      tip_clearance: firstShroud ? firstShroud.clearance : null,
      tip_clearance_profile: app?.turbomachinery?.tip_clearance_profile ?? [],
      hub_tip_patches: allHubPatches,
      hub_tip_clearance: firstHub ? firstHub.clearance : null,
      shroud_tip_patches: allShroudPatches,
      shroud_tip_clearance: firstShroud ? firstShroud.clearance : null,
      endwall_patches: endwallPatches,
      mixing_plane_patches: mixingPatches,
      mixing_plane_uv: app?.turbomachinery?.mixing_plane_uv ?? [],
      swirl_preconditioning: swirlPreconditioning
    });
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
    const clearanceId = pickTarget?.startsWith("clearance:") ? pickTarget.slice(10) : null;
    const activeKeys = clearanceId
      ? (clearanceRows.find((r) => r.id === clearanceId)?.patches ?? [])
      : pickTarget === "mixing"
        ? mixingPatches
        : pickTarget === "plane_sc"
          ? scPatches
          : endwallPatches;
    const out: SelectedPatchRef[] = [];
    const fallbackZone = app?.zones[0]?.zone_index ?? 1;
    for (const k of activeKeys) {
      const hit = patchEntries.find((e) => e.key === k || e.patchName === k);
      if (hit) out.push({ zoneIndex: hit.zoneIndex, name: hit.patchName });
      else out.push({ zoneIndex: fallbackZone, name: k });
    }
    return out;
  }, [
    app?.zones,
    patchEntries,
    pickTarget,
    clearanceRows,
    endwallPatches,
    mixingPatches,
    scPatches
  ]);

  const addUnique = (list: string[], name: string) =>
    list.includes(name) ? list : [...list, name];

  const renderPatchChipPicker = (opts: {
    selected: string[];
    setSelected: (next: string[]) => void;
    search: string;
    setSearch: (s: string) => void;
    target: Exclude<PickTarget, null>;
  }) => {
    const q = opts.search.trim().toLowerCase();
    const candidates = patchEntries.filter(
      (e) =>
        !opts.selected.includes(e.key) &&
        (!q || e.label.toLowerCase().includes(q) || e.key.toLowerCase().includes(q))
    );
    return (
      <div className="field-stack">
        <div className="path-row">
          <Input
            size="small"
            style={{ flex: 1 }}
            placeholder="Search patch..."
            contentBefore={<Search16Regular />}
            value={opts.search}
            onChange={(_, d) => opts.setSearch(d.value)}
          />
          <ToggleButton
            size="small"
            appearance="subtle"
            icon={<Cursor16Regular />}
            checked={pickTarget === opts.target}
            onClick={() => {
              setPickTarget((prev) => (prev === opts.target ? null : opts.target));
              props.onToolMode("select");
            }}
          >
            3D Pick
          </ToggleButton>
        </div>
        <FluentDropdown
          ariaLabel="Add patch"
          style={{ width: "100%" }}
          value=""
          placeholder={
            candidates.length > 0 ? `Add patch (${candidates.length} available)...` : "No matching patches"
          }
          options={candidates.map((e) => ({ value: e.key, label: e.label }))}
          onChange={(val) => {
            if (val) opts.setSelected(addUnique(opts.selected, val));
          }}
        />
        {opts.selected.length > 0 && (
          <div className="chip-list">
            {opts.selected.map((pn) => {
              const entry = patchEntries.find((e) => e.key === pn);
              return (
                <span key={pn} className="patch-chip">
                  {entry ? entry.label : pn}
                  <button
                    type="button"
                    className="chip-remove"
                    aria-label={`Remove ${pn}`}
                    onClick={() => opts.setSelected(opts.selected.filter((x) => x !== pn))}
                  >
                    <Dismiss12Regular />
                  </button>
                </span>
              );
            })}
          </div>
        )}
      </div>
    );
  };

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
          xrayUnselectedOnSelect={true}
          brushSelect={true}
          onSelectPatches={(patches, additive) => {
            if (!pickTarget) return;
            const keys = patches.map((p) => resolvePatchKey(p.zoneIndex, p.name));
            const merge = (prev: string[]) =>
              additive ? Array.from(new Set([...prev, ...keys])) : Array.from(new Set(keys));
            if (pickTarget.startsWith("clearance:")) {
              const cid = pickTarget.slice(10);
              updateClearanceRow(cid, (r) => ({ ...r, patches: merge(r.patches) }));
            } else if (pickTarget === "endwall") setEndwallPatches(merge);
            else if (pickTarget === "mixing") setMixingPatches(merge);
            else if (pickTarget === "plane_sc") setScPatches(merge);
          }}
          onTogglePatchSelection={(patch) => {
            if (!pickTarget) return;
            const key = resolvePatchKey(patch.zoneIndex, patch.name);
            const toggle = (prev: string[]) =>
              prev.includes(key) ? prev.filter((x) => x !== key) : [...prev, key];
            if (pickTarget.startsWith("clearance:")) {
              const cid = pickTarget.slice(10);
              updateClearanceRow(cid, (r) => ({ ...r, patches: toggle(r.patches) }));
            } else if (pickTarget === "endwall") setEndwallPatches(toggle);
            else if (pickTarget === "mixing") setMixingPatches(toggle);
            else if (pickTarget === "plane_sc") setScPatches(toggle);
          }}
          onSelectPatch={(sel) => {
            if (!sel || !pickTarget) return;
            const key = resolvePatchKey(sel.zoneIndex, sel.patchName);
            if (pickTarget.startsWith("clearance:")) {
              const cid = pickTarget.slice(10);
              updateClearanceRow(cid, (r) => ({ ...r, patches: addUnique(r.patches, key) }));
            } else if (pickTarget === "endwall") setEndwallPatches((prev) => addUnique(prev, key));
            else if (pickTarget === "mixing") setMixingPatches((prev) => addUnique(prev, key));
            else if (pickTarget === "plane_sc") setScPatches((prev) => addUnique(prev, key));
          }}
          toolMode={pickTarget ? "select" : props.toolMode}
          selection={{ kind: "turbomachinery" }}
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
            <FloatingMicaCard title="Turbomachinery Projection" defaultOpen={true}>
              <div className="hint-text">Import a mesh first to configure surface projections.</div>
            </FloatingMicaCard>
          ) : (
            <>
              <FloatingMicaCard
                title="Turbomachinery Projection"
                defaultOpen={true}
                highlighted
                statusPill={
                  <span className={`status-badge ${flowpath ? "ok" : "neutral"}`}>
                    {flowpath ? "Auto Hub/Shroud" : "Pending"}
                  </span>
                }
                headerActions={
                  <Switch
                    checked={turboEnabled}
                    onChange={(_, d) => setTurboEnabled(d.checked)}
                  />
                }
              >
                {!hasFfdBlocks && (
                  <div className="hint-text" style={{ marginBottom: 6 }}>
                    Create a 2D or 3D FFD block before saving turbomachinery projections.
                  </div>
                )}

                {turboEnabled && (
                  <>
                    <div className="insp-subtitle" style={{ marginTop: 2 }}>
                      Endwall Patches
                    </div>
                    {renderPatchChipPicker({
                      selected: endwallPatches,
                      setSelected: setEndwallPatches,
                      search: endwallSearch,
                      setSearch: setEndwallSearch,
                      target: "endwall"
                    })}

                    <div
                      className="field-row"
                      style={{ marginTop: 8, marginBottom: 4, justifyContent: "space-between" }}
                    >
                      <div className="insp-subtitle" style={{ marginTop: 0 }}>
                        Tip Clearances ({clearanceRows.length})
                      </div>
                      <Button
                        size="small"
                        appearance="subtle"
                        icon={<Add16Regular />}
                        onClick={handleAddClearance}
                      >
                        Add Clearance
                      </Button>
                    </div>
                    {clearanceRows.length === 0 ? (
                      <div className="hint-text" style={{ marginBottom: 4 }}>
                        No clearance entries configured. Add one per shrouded/cantilevered row.
                      </div>
                    ) : (
                      clearanceRows.map((row, idx) => (
                        <div key={row.id} className="mica-subform" style={{ marginTop: 4 }}>
                          <div className="field-row" style={{ marginBottom: 4 }}>
                            <span className="field-label">#{idx + 1} Endwall</span>
                            <div className="path-row" style={{ width: 174, gap: 4 }}>
                              <FluentDropdown
                                ariaLabel={`Clearance ${idx + 1} Endwall`}
                                style={{ flex: 1 }}
                                value={row.endwall}
                                options={CLEARANCE_ENDWALL_OPTIONS}
                                onChange={(v) =>
                                  updateClearanceRow(row.id, (r) => ({
                                    ...r,
                                    endwall: v === "hub" ? "hub" : "shroud"
                                  }))
                                }
                              />
                              <Button
                                size="small"
                                appearance="subtle"
                                icon={<Delete16Regular />}
                                aria-label={`Remove clearance ${idx + 1}`}
                                onClick={() => handleRemoveClearance(row.id)}
                              />
                            </div>
                          </div>
                          <div className="field-row" style={{ marginBottom: 4 }}>
                            <span className="field-label">Clearance</span>
                            <div className="path-row" style={{ width: 174 }}>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                min="0"
                                placeholder="0.0"
                                value={row.clearance}
                                onChange={(e) =>
                                  updateClearanceRow(row.id, (r) => ({
                                    ...r,
                                    clearance: e.target.value
                                  }))
                                }
                              />
                              <FluentDropdown
                                ariaLabel={`Clearance ${idx + 1} Unit`}
                                style={{ width: 72 }}
                                value={row.unit}
                                options={CLEARANCE_UNIT_OPTIONS}
                                onChange={(v) =>
                                  handleClearanceUnitChange(
                                    row.id,
                                    v as "m" | "mm" | "cm" | "in"
                                  )
                                }
                              />
                            </div>
                          </div>
                          {renderPatchChipPicker({
                            selected: row.patches,
                            setSelected: (next) =>
                              updateClearanceRow(row.id, (r) => ({ ...r, patches: next })),
                            search: row.search,
                            setSearch: (s) =>
                              updateClearanceRow(row.id, (r) => ({ ...r, search: s })),
                            target: `clearance:${row.id}`
                          })}
                        </div>
                      ))
                    )}

                    <div className="insp-subtitle" style={{ marginTop: 8 }}>
                      Axisymmetric Boundaries (Inlet / Outlet)
                    </div>
                    {renderPatchChipPicker({
                      selected: mixingPatches,
                      setSelected: setMixingPatches,
                      search: mixingSearch,
                      setSearch: setMixingSearch,
                      target: "mixing"
                    })}

                    <div
                      className="field-row"
                      style={{ marginTop: 10, marginBottom: 2, alignItems: "center" }}
                    >
                      <span className="field-label">Swirl Pre-Conditioning</span>
                      <Switch
                        aria-label="Swirl Pre-Conditioning"
                        checked={swirlPreconditioning}
                        onChange={(_, d) => setSwirlPreconditioning(d.checked)}
                      />
                    </div>
                    <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                      Optional circumferential pre-conditioning for large tangential blade sweep
                      (default off).
                    </div>
                  </>
                )}

                <Button
                  size="small"
                  appearance="primary"
                  className="fluent-cta-btn"
                  style={{ width: "100%", marginTop: 8 }}
                  icon={busy ? <Spinner size="tiny" /> : undefined}
                  disabled={busy || !hasFfdBlocks}
                  onClick={() => handleSaveTurbo(turboEnabled)}
                >
                  Save Turbomachinery Projection
                </Button>
              </FloatingMicaCard>

              <FloatingMicaCard
                title="General Projections & Mirrors"
                defaultOpen={true}
                headerActions={
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Add16Regular />}
                    onClick={() => setScOpen((v) => !v)}
                  >
                    Add
                  </Button>
                }
              >
                {scOpen && (
                  <div className="mica-subform">
                    <div className="field-row">
                      <span className="field-label">Type</span>
                      <FluentDropdown
                        ariaLabel="Constraint Type"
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
                      renderPatchChipPicker({
                        selected: scPatches,
                        setSelected: setScPatches,
                        search: scSearch,
                        setSearch: setScSearch,
                        target: "plane_sc"
                      })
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
            </>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
