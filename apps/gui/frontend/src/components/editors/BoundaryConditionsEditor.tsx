import { useEffect, useMemo, useState } from "react";
import {
  Button,
  Checkbox,
  Input,
  Spinner,
  Switch,
  Tab,
  TabList,
  ToggleButton,
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowSync16Regular,
  Cursor16Regular,
  Delete16Regular,
  QuestionCircle16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  PatchKind,
  PatchMotion,
  PeriodicGhostPreview,
  PeriodicInferResponse,
  PeriodicityInfo,
  ProjectionMode,
  SelectedPatchRef,
  SurfaceColorMode,
  SurfaceRenderMode,
  SymmetryPlaneInfo,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode,
  ZoneClearanceInfo
} from "../../api/types";
import { getPatchKindColor } from "../../theme/cadTheme";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface BoundaryConditionsEditorProps {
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
    action:
      | "set_bc"
      | "set_clearances"
      | "rename_alias"
      | "batch_alias_prefix"
      | "merge_patches"
      | "split_patch";
    patch_names: string[];
    cgns_patches?: string[];
    kind?: string;
    motion?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
    periodicity?: PeriodicityInfo;
    clearances?: ZoneClearanceInfo[];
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

const CLEARANCE_MODE_OPTIONS = [
  { value: "preserve_baseline", label: "Preserve Baseline" },
  { value: "prescribed", label: "Prescribed" }
];

interface ClearanceRowState {
  id: string;
  endwall: "hub" | "shroud";
  endwall_patch: string;
  mode: "preserve_baseline" | "prescribed";
  clearance: string;
  unit: "m" | "mm" | "cm" | "in";
  patches: string[];
}

function num(raw: string, fallback: number): number {
  const v = parseFloat(raw);
  return Number.isFinite(v) ? v : fallback;
}

export function BoundaryConditionsEditor(props: BoundaryConditionsEditorProps) {
  const { app, surface, busy, theme, surfaceColorMode, periodicGhostPreview, onPeriodicGhostChange } = props;
  const zones = app?.zones ?? [];
  const hasZones = zones.length > 0;
  const isCylindrical = app?.coordinate_system?.type === "cylindrical";

  const [activeTab, setActiveTab] = useState<"patches" | "periodicity" | "clearances">("patches");
  const [zoneIndex, setZoneIndex] = useState<number>(zones[0]?.zone_index ?? 1);
  const [selectedPatchName, setSelectedPatchName] = useState<string>("");

  // Periodicity & symmetry tab state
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

  const [symPlanes, setSymPlanes] = useState<SymmetryPlaneInfo[]>([]);
  const [newSymName, setNewSymName] = useState("sym_1");
  const [newSymOrigin, setNewSymOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [newSymNormal, setNewSymNormal] = useState<[string, string, string]>(["0", "1", "0"]);
  const [newSymPatches, setNewSymPatches] = useState<string[]>([]);

  // Clearances tab state
  const [clearanceRows, setClearanceRows] = useState<ClearanceRowState[]>([]);

  const activeZone = useMemo(
    () => zones.find((z) => z.zone_index === zoneIndex) ?? zones[0] ?? null,
    [zones, zoneIndex]
  );

  const zoneOptions = useMemo(
    () => zones.map((z) => ({ value: String(z.zone_index), label: z.name })),
    [zones]
  );

  const bcSchema = app?.bc_schema;
  const kindOptions = useMemo(
    () => (bcSchema?.kinds ?? []).map((k) => ({ value: k.value, label: k.label })),
    [bcSchema]
  );
  const kindDescMap = useMemo(() => {
    const m = new Map<string, string>();
    for (const k of bcSchema?.kinds ?? []) m.set(k.value, k.description);
    return m;
  }, [bcSchema]);
  const motionMetaMap = useMemo(() => {
    const m = new Map<string, { label: string; description: string }>();
    for (const mo of bcSchema?.motions ?? []) {
      m.set(mo.value, { label: mo.label, description: mo.description });
    }
    return m;
  }, [bcSchema]);

  const flatPatchIndexMap = useMemo(() => {
    const map = new Map<string, number>();
    let idx = 0;
    for (const z of zones) {
      for (const p of z.patches) {
        map.set(`${z.zone_index}:${p.name}`, idx);
        idx += 1;
      }
    }
    return map;
  }, [zones]);

  useEffect(() => {
    if (!activeZone) return;
    if (activeZone.zone_index !== zoneIndex) setZoneIndex(activeZone.zone_index);
    const validNames = new Set(activeZone.patches.map((p) => p.name));
    setSideAPatches((prev) => prev.filter((n) => validNames.has(n)));
    setSideBPatches((prev) => prev.filter((n) => validNames.has(n)));

    const perPatches = activeZone.patches.filter((p) => p.kind === "periodic");
    if (perPatches.length >= 1) {
      setSideAPatches((prev) => (prev.length > 0 ? prev : [perPatches[0].name]));
      const partner = perPatches[0].partner || perPatches[1]?.name || "";
      if (partner) setSideBPatches((prev) => (prev.length > 0 ? prev : [partner]));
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
    setSymPlanes((activeZone.symmetry_planes ?? []).map((sp) => ({ ...sp, patches: [...sp.patches] })));
    setClearanceRows(
      (activeZone.clearances ?? []).map((cl, idx) => ({
        id: `cl-${activeZone.zone_index}-${idx}`,
        endwall: cl.endwall === "hub" ? "hub" : "shroud",
        endwall_patch: cl.endwall_patch ?? "",
        mode: cl.mode === "prescribed" ? "prescribed" : "preserve_baseline",
        clearance:
          cl.clearance !== null && cl.clearance !== undefined
            ? String(Number((cl.clearance / 0.001).toPrecision(5)))
            : "",
        unit: "mm",
        patches: [...(cl.patches ?? [])]
      }))
    );
  }, [activeZone, zoneIndex]);

  const ghostEnabled = Boolean(periodicGhostPreview?.enabled);
  const needsCylindrical = perType === "rotational" && !isCylindrical;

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

  const nodeId = props.tabId.startsWith("node:") ? props.tabId.slice(5) : undefined;
  const patchA = sideAPatches[0] ?? "";
  const patchB = sideBPatches[0] ?? "";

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

  const handleApplyPeriodic = async () => {
    if (!activeZone || sideAPatches.length === 0 || sideBPatches.length === 0) {
      props.onNotify("warning", "Invalid Pair", "Select patches on both Side A and Side B.");
      return;
    }
    if (needsCylindrical) {
      props.onNotify(
        "warning",
        "Cylindrical Coordinate System Required",
        "Switch Coordinate System to Cylindrical before applying rotational periodicity."
      );
      return;
    }
    if (patchA === patchB) {
      props.onNotify("warning", "Invalid Pair", "Side A and Side B must be distinct patches.");
      return;
    }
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
      action: "set_bc",
      patch_names: [patchA, patchB],
      kind: "periodic",
      motion: "free",
      partner: "",
      periodicity
    });
  };

  const handleClearPeriodic = async () => {
    if (!activeZone) return;
    onPeriodicGhostChange(null);
    const periodicNames = activeZone.patches
      .filter((p) => p.kind === "periodic")
      .map((p) => p.name);
    if (periodicNames.length > 0) {
      await props.onPatchAction({
        zone_index: activeZone.zone_index,
        action: "set_bc",
        patch_names: periodicNames,
        kind: "boundary",
        motion: "fixed",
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

  const handleAddSymPlane = async () => {
    if (!activeZone) return;
    const nm = newSymName.trim();
    const nv: Vec3 = [num(newSymNormal[0], 0), num(newSymNormal[1], 1), num(newSymNormal[2], 0)];
    if (!nm || Math.hypot(nv[0], nv[1], nv[2]) <= 1e-12) {
      props.onNotify("warning", "Invalid Symmetry Plane", "Provide a name and non-zero normal.");
      return;
    }
    const next: SymmetryPlaneInfo[] = [
      ...symPlanes,
      {
        name: nm,
        origin: [num(newSymOrigin[0], 0), num(newSymOrigin[1], 0), num(newSymOrigin[2], 0)],
        normal: nv,
        patches: [...newSymPatches]
      }
    ];
    const ok = await props.onUpdateConfigSection({
      section: "symmetry_planes",
      zone_index: activeZone.zone_index,
      data: { planes: next }
    });
    if (ok) {
      setSymPlanes(next);
      setNewSymName(`sym_${next.length + 1}`);
      setNewSymPatches([]);
    }
  };

  const handleDeleteSymPlane = async (name: string) => {
    if (!activeZone) return;
    const next = symPlanes.filter((sp) => sp.name !== name);
    const ok = await props.onUpdateConfigSection({
      section: "symmetry_planes",
      zone_index: activeZone.zone_index,
      data: { planes: next }
    });
    if (ok) setSymPlanes(next);
  };

  const updateClearanceRow = (id: string, fn: (row: ClearanceRowState) => ClearanceRowState) => {
    setClearanceRows((prev) => prev.map((r) => (r.id === id ? fn(r) : r)));
  };

  const handleSaveClearances = async () => {
    if (!activeZone) return;
    const payload: ZoneClearanceInfo[] = clearanceRows.map((row) => {
      const parsed = parseFloat(row.clearance);
      const valM =
        row.mode === "prescribed" && Number.isFinite(parsed)
          ? parsed * (UNIT_SCALE_TO_METERS[row.unit] ?? 1)
          : null;
      return {
        endwall: row.endwall,
        ...(row.endwall_patch ? { endwall_patch: row.endwall_patch } : {}),
        patches: [...row.patches],
        mode: row.mode,
        clearance: valM
      };
    });
    await props.onPatchAction({
      zone_index: activeZone.zone_index,
      action: "set_clearances",
      patch_names: [],
      clearances: payload
    });
  };

  const selectedPatches: SelectedPatchRef[] = useMemo(() => {
    if (!activeZone) return [];
    if (activeTab === "periodicity") {
      const seen = new Set<string>();
      const list: SelectedPatchRef[] = [];
      for (const nm of [...sideAPatches, ...sideBPatches]) {
        if (!seen.has(nm)) {
          seen.add(nm);
          list.push({ zoneIndex: activeZone.zone_index, name: nm });
        }
      }
      return list;
    }
    if (activeTab === "patches" && selectedPatchName) {
      return [{ zoneIndex: activeZone.zone_index, name: selectedPatchName }];
    }
    return [];
  }, [activeZone, activeTab, sideAPatches, sideBPatches, selectedPatchName]);

  const deformPatches = useMemo(
    () => (activeZone?.patches ?? []).filter((p) => p.motion === "deform"),
    [activeZone?.patches]
  );

  const endwallPatchOptions = useMemo(
    () => [
      { value: "", label: "(Auto from kind)" },
      ...(activeZone?.patches ?? [])
        .filter((p) => p.kind === "hub" || p.kind === "shroud")
        .map((p) => ({ value: p.name, label: p.name }))
    ],
    [activeZone?.patches]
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
          theme={theme}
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
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="deform"
          showFfd={false}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={selectedPatches}
          xrayUnselectedOnSelect={activeTab === "periodicity" || Boolean(selectedPatchName)}
          brushSelect={activeTab === "periodicity" && Boolean(pickSlot)}
          periodicGhostPreview={periodicGhostPreview}
          onSelectPatches={(patches, additive) => {
            if (activeTab !== "periodicity" || !pickSlot) return;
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
          onSelectPatch={(sel) => {
            if (!sel) {
              setSelectedPatchName("");
              return;
            }
            if (activeZone && sel.zoneIndex !== activeZone.zone_index) {
              setZoneIndex(sel.zoneIndex);
            }
            if (activeTab === "periodicity" && pickSlot) {
              toggleSidePatch(pickSlot, sel.patchName, true);
            } else {
              setSelectedPatchName(sel.patchName);
            }
          }}
          toolMode={props.toolMode}
          selection={{ kind: "none" }}
          constraints={[]}
          anyViolated={false}
          onToolMode={handleToolModeChange}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
        />

        <FloatingMicaRail railLabel="Boundary Conditions Panels" width={348}>
          <FloatingMicaCard title="Boundary Conditions">
            {!hasZones ? (
              <div className="hint-text">Connect an upstream Mesh node first.</div>
            ) : (
              <>
                {zones.length > 1 && (
                  <div className="field-row" style={{ marginBottom: 6 }}>
                    <span className="field-label">Zone</span>
                    <FluentDropdown
                      ariaLabel="Active Zone"
                      style={{ width: 155 }}
                      value={String(activeZone?.zone_index ?? 1)}
                      options={zoneOptions}
                      onChange={(v) => setZoneIndex(parseInt(v, 10) || 1)}
                    />
                  </div>
                )}

                <TabList
                  size="small"
                  selectedValue={activeTab}
                  onTabSelect={(_, d) =>
                    setActiveTab(d.value as "patches" | "periodicity" | "clearances")
                  }
                  style={{ marginBottom: 8 }}
                >
                  <Tab value="patches">Patches</Tab>
                  <Tab value="periodicity">Periodicity</Tab>
                  <Tab value="clearances">Clearances</Tab>
                </TabList>

                {activeTab === "patches" && activeZone && (
                  <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                    <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                      <div className="hint-text" style={{ flex: 1 }}>
                        Assign orthogonal <strong>kind</strong> and <strong>motion</strong>.
                      </div>
                      <Tooltip
                        content="Changing kind resets motion to its default. See Boundary Guide below for full descriptions."
                        relationship="label"
                      >
                        <QuestionCircle16Regular
                          style={{ opacity: 0.72, flexShrink: 0, cursor: "help" }}
                          aria-label="Boundary condition help"
                        />
                      </Tooltip>
                    </div>
                    <div style={{ display: "flex", flexDirection: "column", gap: 4, maxHeight: 380, overflowY: "auto" }}>
                      {activeZone.patches.map((p) => {
                        const flatIdx = flatPatchIndexMap.get(`${activeZone.zone_index}:${p.name}`) ?? 0;
                        const swatch =
                          surfaceColorMode === "patch"
                            ? getPatchColorCss(flatIdx, theme)
                            : getPatchKindColor(p.kind, p.motion, theme);
                        const allowedMotions: PatchMotion[] =
                          bcSchema?.allowed_motions[p.kind] ?? [p.motion];
                        const motionOpts = allowedMotions.map((m) => ({
                          value: m,
                          label: motionMetaMap.get(m)?.label ?? m
                        }));
                        const isSel = selectedPatchName === p.name;
                        const isPeriodic = p.kind === "periodic";
                        return (
                          <div
                            key={p.name}
                            className={`role-assign-row ${isSel ? "selected" : ""}`}
                            onClick={() => setSelectedPatchName(p.name)}
                            style={{ flexDirection: "column", alignItems: "stretch", gap: 4, padding: "6px 8px" }}
                          >
                            <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                              <span
                                className="role-swatch"
                                style={{ background: swatch, width: 10, height: 10, borderRadius: 2 }}
                              />
                              <span style={{ flex: 1, fontSize: 12, fontWeight: 500 }}>{p.name}</span>
                              {p.partner && (
                                <span style={{ fontSize: 10, opacity: 0.7 }}>↔ {p.partner}</span>
                              )}
                            </div>
                            <div style={{ display: "flex", gap: 4 }}>
                              <div style={{ flex: 1, minWidth: 0 }}>
                                <FluentDropdown
                                  ariaLabel={`Kind for ${p.name}`}
                                  style={{ width: "100%", minWidth: 0 }}
                                  value={p.kind}
                                  options={kindOptions}
                                  disabled={busy || isPeriodic || kindOptions.length === 0}
                                  onChange={(v) => {
                                    const nextKind = v as PatchKind;
                                    if (nextKind === "periodic") {
                                      setActiveTab("periodicity");
                                      return;
                                    }
                                    const nextMotion =
                                      bcSchema?.default_motion[nextKind] ??
                                      bcSchema?.allowed_motions[nextKind]?.[0] ??
                                      "fixed";
                                    void props.onPatchAction({
                                      zone_index: activeZone.zone_index,
                                      action: "set_bc",
                                      patch_names: [p.name],
                                      kind: nextKind,
                                      motion: nextMotion
                                    });
                                  }}
                                />
                              </div>
                              <div style={{ flex: 1, minWidth: 0 }}>
                                <FluentDropdown
                                  ariaLabel={`Motion for ${p.name}`}
                                  style={{ width: "100%", minWidth: 0 }}
                                  value={p.motion}
                                  options={motionOpts}
                                  disabled={busy || allowedMotions.length <= 1}
                                  onChange={(v) => {
                                    void props.onPatchAction({
                                      zone_index: activeZone.zone_index,
                                      action: "set_bc",
                                      patch_names: [p.name],
                                      kind: p.kind,
                                      motion: v
                                    });
                                  }}
                                />
                              </div>
                            </div>
                          </div>
                        );
                      })}
                    </div>
                    {selectedPatchName && (() => {
                      const selPatch = activeZone.patches.find((x) => x.name === selectedPatchName);
                      if (!selPatch) return null;
                      const kDesc = kindDescMap.get(selPatch.kind) ?? selPatch.kind;
                      const mDesc = motionMetaMap.get(selPatch.motion)?.description ?? selPatch.motion;
                      return (
                        <div
                          className="hint-text"
                          style={{
                            fontSize: 10.5,
                            lineHeight: 1.35,
                            padding: "4px 6px",
                            borderRadius: 4,
                            background: "var(--colorNeutralBackground3)"
                          }}
                        >
                          <strong>{selPatch.name}</strong>: {kDesc} · {mDesc}
                        </div>
                      );
                    })()}
                    {bcSchema && (
                      <details
                        style={{
                          marginTop: 4,
                          padding: "6px 8px",
                          borderRadius: 6,
                          border: "1px solid var(--colorNeutralStroke2)",
                          fontSize: 11
                        }}
                      >
                        <summary style={{ cursor: "pointer", fontWeight: 600 }}>
                          Boundary Guide
                        </summary>
                        <div style={{ display: "flex", flexDirection: "column", gap: 4, marginTop: 6 }}>
                          {bcSchema.kinds.map((k) => (
                            <div key={k.value} className="hint-text" style={{ lineHeight: 1.35 }}>
                              <strong>{k.label}</strong> (default{" "}
                              <code>{bcSchema.default_motion[k.value]}</code>): {k.description}
                            </div>
                          ))}
                          <div style={{ borderTop: "1px solid var(--colorNeutralStroke2)", margin: "3px 0" }} />
                          {bcSchema.motions.map((m) => (
                            <div key={m.value} className="hint-text" style={{ lineHeight: 1.35 }}>
                              <strong>{m.label}</strong>: {m.description}
                            </div>
                          ))}
                        </div>
                      </details>
                    )}
                  </div>
                )}

                {activeTab === "periodicity" && activeZone && (
                  <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                    <div className="field-row">
                      <span className="field-label">Side A</span>
                      <ToggleButton
                        size="small"
                        appearance={pickSlot === "a" ? "primary" : "subtle"}
                        checked={pickSlot === "a"}
                        icon={<Cursor16Regular />}
                        onClick={() => {
                          const next = pickSlot === "a" ? null : "a";
                          setPickSlot(next);
                          if (next) props.onToolMode("select");
                        }}
                      >
                        {sideAPatches.join(", ") || "Pick"}
                      </ToggleButton>
                    </div>
                    <div className="field-row">
                      <span className="field-label">Side B</span>
                      <ToggleButton
                        size="small"
                        appearance={pickSlot === "b" ? "primary" : "subtle"}
                        checked={pickSlot === "b"}
                        icon={<Cursor16Regular />}
                        onClick={() => {
                          const next = pickSlot === "b" ? null : "b";
                          setPickSlot(next);
                          if (next) props.onToolMode("select");
                        }}
                      >
                        {sideBPatches.join(", ") || "Pick"}
                      </ToggleButton>
                    </div>
                    <div className="field-row">
                      <span className="field-label">Detect Mode</span>
                      <FluentDropdown
                        ariaLabel="Detect Mode"
                        style={{ width: 120 }}
                        value={inferMode}
                        options={DETECT_MODE_OPTIONS}
                        onChange={(v) => setInferMode(v as "auto" | "rotational" | "translational")}
                      />
                    </div>
                    <Button
                      size="small"
                      icon={inferring ? <Spinner size="tiny" /> : <ArrowSync16Regular />}
                      disabled={busy || inferring}
                      onClick={() => void handleAutoDetect()}
                    >
                      Auto-Detect Pitch
                    </Button>
                    <div className="field-row">
                      <span className="field-label">Type</span>
                      <FluentDropdown
                        ariaLabel="Interface Type"
                        style={{ width: 130 }}
                        value={perType}
                        options={INTERFACE_TYPE_OPTIONS}
                        onChange={(v) => setPerType(v as "rotational" | "translational")}
                      />
                    </div>
                    {perType === "rotational" ? (
                      <div className="field-row">
                        <span className="field-label">Blades (n_blades)</span>
                        <Input
                          size="small"
                          type="number"
                          style={{ width: 88 }}
                          value={nBlades}
                          onChange={(_, d) => setNBlades(d.value)}
                        />
                      </div>
                    ) : (
                      <div className="field-stack">
                        <span className="field-label">Pitch Vector</span>
                        <div className="vec3-grid">
                          {(["X", "Y", "Z"] as const).map((lbl, i) => (
                            <div key={lbl} className="vec3-cell">
                              <span className="vec3-axis">{lbl}</span>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={pitchVec[i]}
                                onChange={(e) => {
                                  const next = [...pitchVec] as [string, string, string];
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
                      <span className="field-label">Show ±1 Pitch Ghost</span>
                      <Switch
                        checked={ghostEnabled}
                        onChange={(_, d) => onPeriodicGhostChange(buildGhostPreview(d.checked))}
                      />
                    </div>
                    <div style={{ display: "flex", gap: 6 }}>
                      <Button
                        size="small"
                        appearance="primary"
                        style={{ flex: 1 }}
                        disabled={busy || needsCylindrical}
                        onClick={() => void handleApplyPeriodic()}
                      >
                        Apply Pair
                      </Button>
                      <Button
                        size="small"
                        appearance="subtle"
                        disabled={busy}
                        onClick={() => void handleClearPeriodic()}
                      >
                        Clear
                      </Button>
                    </div>
                    {needsCylindrical && (
                      <div className="hint-text" style={{ color: "var(--colorStatusWarningForeground1)" }}>
                        Rotational periodicity requires a Cylindrical coordinate system.
                      </div>
                    )}

                    <div style={{ borderTop: "1px solid var(--colorNeutralStroke2)", paddingTop: 8, marginTop: 4 }}>
                      <div className="field-label" style={{ marginBottom: 4 }}>Symmetry Planes</div>
                      {symPlanes.map((sp) => (
                        <div key={sp.name} className="field-row" style={{ marginBottom: 4 }}>
                          <span style={{ fontSize: 12 }}>
                            {sp.name} ({sp.patches.join(", ") || "no patches"})
                          </span>
                          <Button
                            size="small"
                            appearance="subtle"
                            icon={<Delete16Regular />}
                            disabled={busy}
                            onClick={() => void handleDeleteSymPlane(sp.name)}
                          />
                        </div>
                      ))}
                      <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
                        <Input
                          size="small"
                          placeholder="Plane name"
                          value={newSymName}
                          onChange={(_, d) => setNewSymName(d.value)}
                        />
                        <div className="vec3-grid">
                          {(["Ox", "Oy", "Oz"] as const).map((lbl, i) => (
                            <div key={lbl} className="vec3-cell">
                              <span className="vec3-axis">{lbl}</span>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={newSymOrigin[i]}
                                onChange={(e) => {
                                  const next = [...newSymOrigin] as [string, string, string];
                                  next[i] = e.target.value;
                                  setNewSymOrigin(next);
                                }}
                              />
                            </div>
                          ))}
                        </div>
                        <div className="vec3-grid">
                          {(["Nx", "Ny", "Nz"] as const).map((lbl, i) => (
                            <div key={lbl} className="vec3-cell">
                              <span className="vec3-axis">{lbl}</span>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.1"
                                value={newSymNormal[i]}
                                onChange={(e) => {
                                  const next = [...newSymNormal] as [string, string, string];
                                  next[i] = e.target.value;
                                  setNewSymNormal(next);
                                }}
                              />
                            </div>
                          ))}
                        </div>
                        <div style={{ maxHeight: 90, overflowY: "auto" }}>
                          {activeZone.patches
                            .filter((p) => p.kind === "symmetry")
                            .map((p) => (
                              <Checkbox
                                key={p.name}
                                size="medium"
                                label={p.name}
                                checked={newSymPatches.includes(p.name)}
                                onChange={(_, d) =>
                                  setNewSymPatches((prev) =>
                                    d.checked
                                      ? Array.from(new Set([...prev, p.name]))
                                      : prev.filter((x) => x !== p.name)
                                  )
                                }
                              />
                            ))}
                        </div>
                        <Button
                          size="small"
                          icon={<Add16Regular />}
                          disabled={busy}
                          onClick={() => void handleAddSymPlane()}
                        >
                          Add Symmetry Plane
                        </Button>
                      </div>
                    </div>
                  </div>
                )}

                {activeTab === "clearances" && activeZone && (
                  <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                    {!isCylindrical ? (
                      <div className="hint-text">
                        Tip clearances are only available for Cylindrical coordinate systems.
                      </div>
                    ) : (
                      <>
                        <div className="hint-text">
                          Configure hub/shroud gap clearances for deforming patches in zone <strong>{activeZone.name}</strong>.
                        </div>
                        {clearanceRows.map((row) => (
                          <div
                            key={row.id}
                            style={{
                              border: "1px solid var(--colorNeutralStroke2)",
                              borderRadius: 4,
                              padding: 6,
                              display: "flex",
                              flexDirection: "column",
                              gap: 4
                            }}
                          >
                            <div style={{ display: "flex", gap: 4, alignItems: "center" }}>
                              <FluentDropdown
                                ariaLabel="Endwall"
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
                                onClick={() =>
                                  setClearanceRows((prev) => prev.filter((r) => r.id !== row.id))
                                }
                              />
                            </div>
                            <FluentDropdown
                              ariaLabel="Endwall Patch"
                              value={row.endwall_patch}
                              options={endwallPatchOptions}
                              onChange={(v) =>
                                updateClearanceRow(row.id, (r) => ({ ...r, endwall_patch: v }))
                              }
                            />
                            <FluentDropdown
                              ariaLabel="Clearance Mode"
                              value={row.mode}
                              options={CLEARANCE_MODE_OPTIONS}
                              onChange={(v) =>
                                updateClearanceRow(row.id, (r) => ({
                                  ...r,
                                  mode: v === "prescribed" ? "prescribed" : "preserve_baseline"
                                }))
                              }
                            />
                            {row.mode === "prescribed" && (
                              <div style={{ display: "flex", gap: 4 }}>
                                <Input
                                  size="small"
                                  type="number"
                                  step="0.05"
                                  style={{ flex: 1 }}
                                  value={row.clearance}
                                  onChange={(_, d) =>
                                    updateClearanceRow(row.id, (r) => ({
                                      ...r,
                                      clearance: d.value
                                    }))
                                  }
                                />
                                <FluentDropdown
                                  ariaLabel="Unit"
                                  style={{ width: 68 }}
                                  value={row.unit}
                                  options={CLEARANCE_UNIT_OPTIONS}
                                  onChange={(v) =>
                                    updateClearanceRow(row.id, (r) => {
                                      const oldS = UNIT_SCALE_TO_METERS[r.unit] ?? 1;
                                      const newS = UNIT_SCALE_TO_METERS[v] ?? 1;
                                      const parsed = parseFloat(r.clearance);
                                      return {
                                        ...r,
                                        unit: v as "m" | "mm" | "cm" | "in",
                                        clearance: Number.isFinite(parsed)
                                          ? String(Number(((parsed * oldS) / newS).toPrecision(6)))
                                          : r.clearance
                                      };
                                    })
                                  }
                                />
                              </div>
                            )}
                            <div style={{ maxHeight: 110, overflowY: "auto" }}>
                              {deformPatches.length === 0 ? (
                                <div className="hint-text">
                                  No deforming patches in this zone. Set a patch motion to Deform in the Patches tab.
                                </div>
                              ) : (
                                deformPatches.map((p) => (
                                  <Checkbox
                                    key={`${row.id}-${p.name}`}
                                    size="medium"
                                    label={p.name}
                                    checked={row.patches.includes(p.name)}
                                    onChange={(_, d) =>
                                      updateClearanceRow(row.id, (r) => ({
                                        ...r,
                                        patches: d.checked
                                          ? Array.from(new Set([...r.patches, p.name]))
                                          : r.patches.filter((x) => x !== p.name)
                                      }))
                                    }
                                  />
                                ))
                              )}
                            </div>
                          </div>
                        ))}
                        <div style={{ display: "flex", gap: 6 }}>
                          <Button
                            size="small"
                            icon={<Add16Regular />}
                            disabled={busy}
                            onClick={() =>
                              setClearanceRows((prev) => [
                                ...prev,
                                {
                                  id: `cl-${Date.now()}-${prev.length}`,
                                  endwall: "shroud",
                                  endwall_patch: "",
                                  mode: "preserve_baseline",
                                  clearance: "",
                                  unit: "mm",
                                  patches: []
                                }
                              ])
                            }
                          >
                            Add Clearance
                          </Button>
                          <Button
                            size="small"
                            appearance="primary"
                            style={{ flex: 1 }}
                            disabled={busy}
                            onClick={() => void handleSaveClearances()}
                          >
                            Save
                          </Button>
                        </div>
                      </>
                    )}
                  </div>
                )}
              </>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
