import { useEffect, useMemo, useState } from "react";
import { Button, Checkbox, Spinner, Switch, ToggleButton } from "@fluentui/react-components";
import { ArrowSync16Regular, Cursor16Regular } from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  PeriodicGhostPreview,
  PeriodicInferResponse,
  PeriodicityInfo,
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
import { SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface PeriodicInterfacesEditorProps {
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
  periodicGhostPreview: PeriodicGhostPreview | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPeriodicGhostChange: (preview: PeriodicGhostPreview | null) => void;
  onNotify: (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => void;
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
  onPatchAction: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix" | "merge_patches" | "split_patch";
    patch_names: string[];
    cgns_patches?: string[];
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
    periodicity?: PeriodicityInfo;
  }) => Promise<boolean>;
}

const DETECT_MODE_OPTIONS = [
  { value: "auto", label: "Auto" },
  { value: "rotational", label: "Rotational" },
  { value: "translational", label: "Translational" }
];

const INTERFACE_TYPE_OPTIONS = [
  { value: "rotational", label: "Rotational" },
  { value: "translational", label: "Translational" }
];

function num(raw: string, fallback: number): number {
  const v = parseFloat(raw);
  return Number.isFinite(v) ? v : fallback;
}

export function PeriodicInterfacesEditor(props: PeriodicInterfacesEditorProps) {
  const { app, surface, busy, periodicGhostPreview, onPeriodicGhostChange } = props;
  const zones = app?.zones ?? [];
  const hasZones = zones.length > 0;

  const [zoneIndex, setZoneIndex] = useState<number>(zones[0]?.zone_index ?? 1);
  const [sideAPatches, setSideAPatches] = useState<string[]>([]);
  const [sideBPatches, setSideBPatches] = useState<string[]>([]);
  const [pickSlot, setPickSlot] = useState<"a" | "b" | null>(null);
  const [inferMode, setInferMode] = useState<"auto" | "rotational" | "translational">("auto");
  const [inferring, setInferring] = useState(false);
  const [inferred, setInferred] = useState<PeriodicInferResponse | null>(null);

  const [perType, setPerType] = useState<"rotational" | "translational">("rotational");
  const [nBlades, setNBlades] = useState("12");
  const [pitchVec, setPitchVec] = useState<[string, string, string]>(["0", "1", "0"]);
  const [windowPeriods, setWindowPeriods] = useState("1");

  const activeZone = useMemo(
    () => zones.find((z) => z.zone_index === zoneIndex) ?? zones[0] ?? null,
    [zones, zoneIndex]
  );

  // Sync defaults from active zone
  useEffect(() => {
    if (!activeZone) return;
    if (activeZone.zone_index !== zoneIndex) {
      setZoneIndex(activeZone.zone_index);
    }
    const validNames = new Set(activeZone.patches.map((p) => p.name));
    setSideAPatches((prev) => prev.filter((n) => validNames.has(n)));
    setSideBPatches((prev) => prev.filter((n) => validNames.has(n)));

    const perPatches = activeZone.patches.filter((p) => p.role === "periodic");
    if (perPatches.length >= 1) {
      setSideAPatches((prev) => (prev.length > 0 ? prev : [perPatches[0].name]));
      const partner = perPatches[0].partner || perPatches[1]?.name || "";
      if (partner) {
        setSideBPatches((prev) => (prev.length > 0 ? prev : [partner]));
      }
    }
    const per = activeZone.periodicity;
    if (per && per.type !== "none") {
      setPerType(per.type);
      if (per.n_blades) setNBlades(String(per.n_blades));
      if (per.pitch_vector) {
        setPitchVec([
          String(per.pitch_vector[0]),
          String(per.pitch_vector[1]),
          String(per.pitch_vector[2])
        ]);
      }
      if (per.window_periods) setWindowPeriods(String(per.window_periods));
    }
  }, [activeZone, zoneIndex]);

  const patchA = sideAPatches[0] ?? "";
  const patchB = sideBPatches[0] ?? "";

  const buildGhostPreview = (enabled: boolean): PeriodicGhostPreview | null => {
    if (!enabled) return null;
    const cs = app?.coordinate_system;
    const origin: Vec3 = inferred?.origin ?? cs?.origin ?? [0, 0, 0];
    const axis: Vec3 = inferred?.axis ?? cs?.axis ?? [0, 0, 1];
    const blades = Math.max(2, parseInt(nBlades, 10) || 2);
    const pv: Vec3 = [num(pitchVec[0], 0), num(pitchVec[1], 1), num(pitchVec[2], 0)];
    return {
      enabled: true,
      zoneIndex: activeZone?.zone_index,
      type: perType,
      n_blades: perType === "rotational" ? blades : undefined,
      origin,
      axis,
      pitch_vector: perType === "translational" ? pv : undefined
    };
  };

  const ghostEnabled = Boolean(periodicGhostPreview?.enabled);
  const needsCylindrical =
    perType === "rotational" && app?.coordinate_system?.type !== "cylindrical";

  useEffect(() => {
    if (!ghostEnabled) return;
    onPeriodicGhostChange(buildGhostPreview(true));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [perType, nBlades, pitchVec[0], pitchVec[1], pitchVec[2], inferred, activeZone?.zone_index]);

  const handleToolModeChange = (mode: ToolMode) => {
    if (mode !== "select") setPickSlot(null);
    props.onToolMode(mode);
  };

  const toggleSidePatch = (side: "a" | "b", name: string, checked: boolean) => {
    if (side === "a") {
      setSideAPatches((prev) =>
        checked ? (prev.includes(name) ? prev : [...prev, name]) : prev.filter((x) => x !== name)
      );
      if (checked) setSideBPatches((prev) => prev.filter((x) => x !== name));
    } else {
      setSideBPatches((prev) =>
        checked ? (prev.includes(name) ? prev : [...prev, name]) : prev.filter((x) => x !== name)
      );
      if (checked) setSideAPatches((prev) => prev.filter((x) => x !== name));
    }
  };

  const pickUniqueMergeName = (base: string, mergingNames: string[], extraUsed?: string): string => {
    const existing = new Set(
      (activeZone?.patches ?? [])
        .map((p) => p.name)
        .filter((nm) => !mergingNames.includes(nm))
    );
    if (extraUsed) existing.add(extraUsed);
    if (!existing.has(base)) return base;
    let idx = 2;
    while (existing.has(`${base}_${idx}`)) idx += 1;
    return `${base}_${idx}`;
  };

  const ensureMergedSide = async (
    names: string[],
    fallbackBase: string,
    extraUsed?: string
  ): Promise<string | null> => {
    if (!activeZone || names.length === 0) return null;
    if (names.length === 1) return names[0];
    const targetName = pickUniqueMergeName(fallbackBase, names, extraUsed);
    const cgnsList: string[] = [];
    for (const nm of names) {
      const info = activeZone.patches.find((p) => p.name === nm);
      const srcs =
        info?.cgns_patches && info.cgns_patches.length > 0
          ? info.cgns_patches
          : [info?.cgns_patch || nm];
      for (const s of srcs) {
        if (!cgnsList.includes(s)) cgnsList.push(s);
      }
    }
    const ok = await props.onPatchAction({
      zone_index: activeZone.zone_index,
      action: "merge_patches",
      patch_names: names,
      cgns_patches: cgnsList,
      new_name: targetName
    });
    return ok ? targetName : null;
  };

  const nodeId = props.tabId.startsWith("node:") ? props.tabId.slice(5) : undefined;

  const handleAutoDetect = async () => {
    if (!activeZone || sideAPatches.length === 0 || sideBPatches.length === 0 || patchA === patchB) {
      props.onNotify("warning", "Select Periodic Pair", "Select patches on both Side A and Side B.");
      return;
    }
    setInferring(true);
    try {
      const res = await api.inferPeriodicity({
        zone_index: activeZone.zone_index,
        node_id: nodeId,
        patch_a: patchA,
        patch_b: patchB,
        patches_a: sideAPatches,
        patches_b: sideBPatches,
        mode: inferMode
      });
      setInferred(res);
      setPerType(res.recommended_type);
      if (res.recommended_type === "rotational") {
        setNBlades(String(Math.max(2, res.n_blades)));
      } else {
        setPitchVec([
          String(Number(res.pitch_vector[0].toFixed(6))),
          String(Number(res.pitch_vector[1].toFixed(6))),
          String(Number(res.pitch_vector[2].toFixed(6)))
        ]);
      }
      props.onNotify(
        "success",
        "Pitch Detected",
        res.recommended_type === "rotational"
          ? `Rotational: ${res.n_blades} blades (${res.delta_theta_deg.toFixed(2)}°)`
          : `Translational: |v| = ${res.distance.toFixed(5)}`
      );
    } catch (err) {
      props.onNotify(
        "error",
        "Pitch Detection Failed",
        err instanceof Error ? err.message : String(err)
      );
    } finally {
      setInferring(false);
    }
  };

  const handleApply = async () => {
    if (!activeZone || sideAPatches.length === 0 || sideBPatches.length === 0) {
      props.onNotify("warning", "Invalid Pair", "Select patches on both Side A and Side B.");
      return;
    }
    if (needsCylindrical) {
      props.onNotify(
        "warning",
        "Cylindrical Coordinate System Required",
        "Switch the Reference Frame to Cylindrical in Coordinate Transform before applying rotational periodicity."
      );
      return;
    }
    const resolvedA = await ensureMergedSide(sideAPatches, "PeriodicHigh");
    if (!resolvedA) return;
    const resolvedB = await ensureMergedSide(sideBPatches, "PeriodicLow", resolvedA);
    if (!resolvedB || resolvedA === resolvedB) return;

    if (sideAPatches.length > 1) setSideAPatches([resolvedA]);
    if (sideBPatches.length > 1) setSideBPatches([resolvedB]);

    const blades = Math.max(2, parseInt(nBlades, 10) || 2);
    const periodicity: PeriodicityInfo =
      perType === "rotational"
        ? {
            type: "rotational",
            n_blades: blades,
            window_periods: Math.max(1, parseInt(windowPeriods, 10) || 1)
          }
        : {
            type: "translational",
            pitch_vector: [num(pitchVec[0], 0), num(pitchVec[1], 1), num(pitchVec[2], 0)],
            window_periods: Math.max(1, parseInt(windowPeriods, 10) || 1)
          };

    await props.onPatchAction({
      zone_index: activeZone.zone_index,
      action: "set_role",
      patch_names: [resolvedA, resolvedB],
      role: "periodic",
      partner: "",
      periodicity
    });
  };

  const handleClear = async () => {
    if (!activeZone) return;
    onPeriodicGhostChange(null);
    const periodicNames = activeZone.patches
      .filter((p) => p.role === "periodic")
      .map((p) => p.name);
    if (periodicNames.length > 0) {
      await props.onPatchAction({
        zone_index: activeZone.zone_index,
        action: "set_role",
        patch_names: periodicNames,
        role: "free",
        partner: "",
        periodicity: { type: "none" }
      });
    } else {
      await props.onUpdateConfigSection({
        section: "periodicity",
        zone_index: activeZone.zone_index,
        data: { type: "none" }
      });
    }
    setInferred(null);
  };

  const selectedPatches: SelectedPatchRef[] = useMemo(() => {
    if (!activeZone) return [];
    const seen = new Set<string>();
    const list: SelectedPatchRef[] = [];
    for (const nm of [...sideAPatches, ...sideBPatches]) {
      if (!seen.has(nm)) {
        seen.add(nm);
        list.push({ zoneIndex: activeZone.zone_index, name: nm });
      }
    }
    return list;
  }, [activeZone, sideAPatches, sideBPatches]);

  const zoneOptions = useMemo(
    () => zones.map((z) => ({ value: String(z.zone_index), label: z.name })),
    [zones]
  );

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
          selectedPatches={selectedPatches}
          xrayUnselectedOnSelect={true}
          brushSelect={true}
          periodicGhostPreview={periodicGhostPreview}
          onSelectPatches={(patches, additive) => {
            if (!pickSlot) return;
            const zonePatches = patches
              .filter((p) => !activeZone || p.zoneIndex === activeZone.zone_index)
              .map((p) => p.name);
            if (pickSlot === "a") {
              setSideAPatches((prev) =>
                additive
                  ? Array.from(new Set([...prev, ...zonePatches]))
                  : Array.from(new Set(zonePatches))
              );
              setSideBPatches((prev) => prev.filter((x) => !zonePatches.includes(x)));
            } else {
              setSideBPatches((prev) =>
                additive
                  ? Array.from(new Set([...prev, ...zonePatches]))
                  : Array.from(new Set(zonePatches))
              );
              setSideAPatches((prev) => prev.filter((x) => !zonePatches.includes(x)));
            }
          }}
          onTogglePatchSelection={(patch) => {
            if (!pickSlot) return;
            if (activeZone && patch.zoneIndex !== activeZone.zone_index) return;
            const list = pickSlot === "a" ? sideAPatches : sideBPatches;
            toggleSidePatch(pickSlot, patch.name, !list.includes(patch.name));
          }}
          onSelectPatch={(sel) => {
            if (!sel || !pickSlot) return;
            const changedZone = Boolean(activeZone && sel.zoneIndex !== activeZone.zone_index);
            if (changedZone) {
              setZoneIndex(sel.zoneIndex);
              setInferred(null);
              setSideAPatches(pickSlot === "a" ? [sel.patchName] : []);
              setSideBPatches(pickSlot === "b" ? [sel.patchName] : []);
            } else {
              toggleSidePatch(pickSlot, sel.patchName, true);
            }
            setPickSlot(null);
          }}
          toolMode={pickSlot ? "select" : props.toolMode}
          selection={{ kind: "periodicity", zoneIndex }}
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

        <FloatingMicaRail railLabel="Periodic Interface Panels" width={344}>
          {!hasZones || !activeZone ? (
            <FloatingMicaCard title="Periodic Pair" defaultOpen={true}>
              <div className="hint-text">Import a mesh first to configure periodic boundaries.</div>
            </FloatingMicaCard>
          ) : (
            <>
              <FloatingMicaCard
                title="Periodic Pair"
                defaultOpen={true}
                highlighted
                statusPill={(() => {
                  const applied = Boolean(
                    activeZone.periodicity_applied ??
                      (activeZone.periodicity && activeZone.periodicity.type !== "none")
                  );
                  const savedPeriodicNames = activeZone.patches
                    .filter((p) => p.role === "periodic")
                    .map((p) => p.name)
                    .sort()
                    .join("|");
                  const draftNames = [...sideAPatches, ...sideBPatches].sort().join("|");
                  const savedType = activeZone.periodicity?.type ?? "none";
                  const savedBlades = String(activeZone.periodicity?.n_blades ?? 1);
                  const matchesSaved =
                    applied &&
                    savedType === perType &&
                    savedPeriodicNames === draftNames &&
                    (perType !== "rotational" || savedBlades === nBlades);
                  return matchesSaved ? (
                    <span className="status-badge ok">Applied</span>
                  ) : (
                    <span className="status-badge warn">Unsaved Draft</span>
                  );
                })()}
              >
                {zones.length > 1 && (
                  <div className="field-row">
                    <span className="field-label">Zone</span>
                    <FluentDropdown
                      ariaLabel="Zone"
                      style={{ width: 186 }}
                      value={String(activeZone.zone_index)}
                      options={zoneOptions}
                      onChange={(v) => {
                        setZoneIndex(parseInt(v, 10) || 1);
                        setSideAPatches([]);
                        setSideBPatches([]);
                        setInferred(null);
                      }}
                    />
                  </div>
                )}

                {/* Side A & Side B Compact Multi-Select Lists (supports merged PeriodicHigh/Low) */}
                <div className="periodic-sides-grid">
                  <div className="periodic-side-col">
                    <div className="periodic-side-head">
                      <span className="field-label" style={{ fontWeight: 600 }}>
                        Side A
                      </span>
                      <ToggleButton
                        size="small"
                        appearance="subtle"
                        icon={<Cursor16Regular />}
                        checked={pickSlot === "a"}
                        onClick={() => {
                          setPickSlot((prev) => (prev === "a" ? null : "a"));
                          props.onToolMode("select");
                        }}
                      >
                        Pick
                      </ToggleButton>
                    </div>
                    <div className="periodic-check-list mica-scroll-fade">
                      {activeZone.patches.map((p) => (
                        <Checkbox
                          key={`pa-${p.name}`}
                          size="medium"
                          label={p.name}
                          checked={sideAPatches.includes(p.name)}
                          onChange={(_, d) => toggleSidePatch("a", p.name, Boolean(d.checked))}
                        />
                      ))}
                    </div>
                  </div>

                  <div className="periodic-side-col">
                    <div className="periodic-side-head">
                      <span className="field-label" style={{ fontWeight: 600 }}>
                        Side B
                      </span>
                      <ToggleButton
                        size="small"
                        appearance="subtle"
                        icon={<Cursor16Regular />}
                        checked={pickSlot === "b"}
                        onClick={() => {
                          setPickSlot((prev) => (prev === "b" ? null : "b"));
                          props.onToolMode("select");
                        }}
                      >
                        Pick
                      </ToggleButton>
                    </div>
                    <div className="periodic-check-list mica-scroll-fade">
                      {activeZone.patches.map((p) => (
                        <Checkbox
                          key={`pb-${p.name}`}
                          size="medium"
                          label={p.name}
                          checked={sideBPatches.includes(p.name)}
                          onChange={(_, d) => toggleSidePatch("b", p.name, Boolean(d.checked))}
                        />
                      ))}
                    </div>
                  </div>
                </div>

                <div className="field-row" style={{ marginTop: 6 }}>
                  <span className="field-label">Detection Mode</span>
                  <FluentDropdown
                    ariaLabel="Detection Mode"
                    style={{ width: 156 }}
                    value={inferMode}
                    options={DETECT_MODE_OPTIONS}
                    onChange={(v) => setInferMode(v as "auto" | "rotational" | "translational")}
                  />
                </div>

                <Button
                  size="small"
                  appearance="secondary"
                  icon={inferring ? <Spinner size="tiny" /> : <ArrowSync16Regular />}
                  style={{ width: "100%", marginTop: 2 }}
                  disabled={inferring || !patchA || !patchB || patchA === patchB}
                  onClick={() => void handleAutoDetect()}
                >
                  {inferring ? "Detecting..." : "Auto-Detect Pitch"}
                </Button>

                {/* Fixed-Height Detection Readout Slot (Zero Vertical Jump) */}
                <div className="periodic-readout-slot">
                  {inferred ? (
                    <div className="kv-grid">
                      <span className="kv-k">Detected Type</span>
                      <span className="kv-v" style={{ fontWeight: 600 }}>
                        {inferred.recommended_type === "rotational"
                          ? "Rotational"
                          : "Translational"}
                      </span>
                      {inferred.recommended_type === "rotational" ? (
                        <>
                          <span className="kv-k">Blades (n_blades)</span>
                          <span className="kv-v">{inferred.n_blades}</span>
                          <span className="kv-k">Pitch Angle</span>
                          <span className="kv-v">{inferred.delta_theta_deg.toFixed(3)}°</span>
                          <span className="kv-k">Angular Residual</span>
                          <span className="kv-v">{inferred.angular_residual_deg.toFixed(3)}°</span>
                        </>
                      ) : (
                        <>
                          <span className="kv-k">Pitch Vector</span>
                          <span className="kv-v">
                            ({inferred.pitch_vector.map((v) => v.toFixed(4)).join(", ")})
                          </span>
                          <span className="kv-k">Pitch Distance</span>
                          <span className="kv-v">{inferred.distance.toFixed(5)}</span>
                        </>
                      )}
                    </div>
                  ) : (
                    <div className="hint-text">
                      {pickSlot
                        ? `Click a surface patch in 3D to add to Side ${pickSlot.toUpperCase()}.`
                        : "Select Side A & Side B patches, then run Auto-Detect Pitch."}
                    </div>
                  )}
                </div>
              </FloatingMicaCard>

              <FloatingMicaCard title="Preview & Apply" defaultOpen={true}>
                <div className="field-row">
                  <span className="field-label">Interface Type</span>
                  <FluentDropdown
                    ariaLabel="Interface Type"
                    style={{ width: 156 }}
                    value={perType}
                    options={INTERFACE_TYPE_OPTIONS}
                    onChange={(v) => setPerType(v as "rotational" | "translational")}
                  />
                </div>

                {perType === "rotational" ? (
                  <>
                    <div className="field-row">
                      <span className="field-label">Blades (n_blades)</span>
                      <input
                        className="cad-input"
                        style={{ width: 112 }}
                        type="number"
                        min={2}
                        step={1}
                        value={nBlades}
                        onChange={(e) => setNBlades(e.target.value)}
                      />
                    </div>
                    {needsCylindrical && (
                      <div className="field-row" style={{ marginTop: 2 }}>
                        <span className="hint-text">Cylindrical frame required</span>
                        <Button
                          size="small"
                          appearance="subtle"
                          disabled={busy}
                          onClick={() =>
                            void props.onUpdateConfigSection({
                              section: "coordinate_system",
                              data: {
                                type: "cylindrical",
                                origin: inferred?.origin ?? [0, 0, 0],
                                axis: inferred?.axis ?? [0, 0, 1]
                              }
                            })
                          }
                        >
                          Switch to Cylindrical
                        </Button>
                      </div>
                    )}
                  </>
                ) : (
                  <div className="field-stack">
                    <span className="field-label">Pitch Vector (x, y, z)</span>
                    <div className="vec3-grid">
                      {(["X", "Y", "Z"] as const).map((ax, i) => (
                        <div key={ax} className="vec3-cell">
                          <span className="vec3-axis">{ax}</span>
                          <input
                            className="cad-input"
                            type="number"
                            step="0.01"
                            value={pitchVec[i]}
                            onChange={(e) => {
                              const next: [string, string, string] = [...pitchVec];
                              next[i] = e.target.value;
                              setPitchVec(next);
                            }}
                          />
                        </div>
                      ))}
                    </div>
                  </div>
                )}

                <div className="field-row">
                  <span className="field-label">Window Periods</span>
                  <input
                    className="cad-input"
                    style={{ width: 112 }}
                    type="number"
                    min={1}
                    step={1}
                    value={windowPeriods}
                    onChange={(e) => setWindowPeriods(e.target.value)}
                  />
                </div>

                <div className="field-row">
                  <span className="field-label">Show ±1 Pitch Ghost</span>
                  <Switch
                    checked={ghostEnabled}
                    onChange={(_, d) => onPeriodicGhostChange(buildGhostPreview(d.checked))}
                  />
                </div>

                <div className="field-row" style={{ marginTop: 8, marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="primary"
                    className="fluent-cta-btn"
                    style={{ flex: 1 }}
                    icon={busy ? <Spinner size="tiny" /> : undefined}
                    disabled={busy || sideAPatches.length === 0 || sideBPatches.length === 0}
                    onClick={() => void handleApply()}
                  >
                    Apply Periodic Interface
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    disabled={busy}
                    onClick={() => void handleClear()}
                  >
                    Clear
                  </Button>
                </div>
              </FloatingMicaCard>
            </>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
