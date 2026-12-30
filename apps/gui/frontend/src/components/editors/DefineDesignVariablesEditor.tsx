import { useMemo, useState } from "react";
import { Button, ToggleButton, Tooltip } from "@fluentui/react-components";
import { Add16Regular, Dismiss16Regular, Sparkle16Regular } from "@fluentui/react-icons";
import type {
  AppStatePayload,
  CpDofStatus,
  FFDBlockInfo,
  Mag2SurfaceBundle,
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
import { DesignVarEditor } from "../DesignVarEditor";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { FluentTextInput } from "../FluentInputs";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface DefineDesignVariablesEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCpCoords: Vec3[];
  liveBlockCpCoords: number[][][];
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  activeFfdBlockIndex: number;
  selectedCpIndices: number[];
  soloActiveFfd: boolean;
  showFfd: boolean;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selection: SelectionItem;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onToggleFfd: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectFfdBlock: (index: number) => void;
  onToggleSoloActiveFfd: (solo: boolean) => void;
  onSelectCp: (idx: number) => void;
  onSelectCpIndices: (idxs: number[]) => void;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSelect: (sel: SelectionItem) => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onNotify: (intent: "success" | "warning" | "error" | "info", title: string, body?: string) => void;
}

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

function parseRange(raw: string, maxVal: number): [number, number] | null {
  const s = raw.trim().toLowerCase();
  if (!s || s === "*" || s === "all") return [1, maxVal];
  if (s.includes("..")) {
    const [aStr, bStr] = s.split("..");
    const a = parseInt(aStr.trim(), 10);
    const b = parseInt(bStr.trim(), 10);
    if (!Number.isFinite(a) || !Number.isFinite(b)) return null;
    const lo = Math.max(1, Math.min(maxVal, Math.min(a, b)));
    const hi = Math.max(1, Math.min(maxVal, Math.max(a, b)));
    return [lo, hi];
  }
  if (s.includes("-")) {
    const [aStr, bStr] = s.split("-");
    const a = parseInt(aStr.trim(), 10);
    const b = parseInt(bStr.trim(), 10);
    if (!Number.isFinite(a) || !Number.isFinite(b)) return null;
    const lo = Math.max(1, Math.min(maxVal, Math.min(a, b)));
    const hi = Math.max(1, Math.min(maxVal, Math.max(a, b)));
    return [lo, hi];
  }
  const single = parseInt(s, 10);
  if (!Number.isFinite(single)) return null;
  const clamped = Math.max(1, Math.min(maxVal, single));
  return [clamped, clamped];
}

function cpIndex1Based(i: number, j: number, k: number, ni: number, nj: number): number {
  return (k - 1) * ni * nj + (j - 1) * ni + i;
}

export function DefineDesignVariablesEditor(props: DefineDesignVariablesEditorProps) {
  const {
    app,
    surface,
    activeFfdBlockIndex,
    selectedCpIndices,
    soloActiveFfd,
    surfaceColorMode,
    theme,
    busy,
    onToggleSoloActiveFfd
  } = props;

  const allBlocks = app?.ffd_blocks ?? [];
  const blocks3d = useMemo(() => allBlocks.filter((b) => b.dim === 3), [allBlocks]);
  const activeBlock: FFDBlockInfo | null = useMemo(
    () => blocks3d.find((b) => b.index === activeFfdBlockIndex) ?? blocks3d[0] ?? null,
    [blocks3d, activeFfdBlockIndex]
  );

  const [iRange, setIRange] = useState("All");
  const [jRange, setJRange] = useState("All");
  const [kRange, setKRange] = useState("All");
  const [activeDvName, setActiveDvName] = useState<string | null>(
    props.selection.kind === "dv" ? props.selection.name : null
  );
  const [wizardAxis, setWizardAxis] = useState<"i" | "j" | "k">("k");
  const [wizardRefAxis, setWizardRefAxis] = useState("");
  const [wizardBusy, setWizardBusy] = useState(false);

  const axisRefs = useMemo(
    () => (app?.ref_geom ?? []).filter((r) => r.kind === "axis"),
    [app?.ref_geom]
  );

  const blockOptions = useMemo(
    () => blocks3d.map((b) => ({ value: String(b.index), label: `${b.name} (${b.n_cp.join("×")})` })),
    [blocks3d]
  );

  const spanAxisOptions = [
    { value: "i", label: "i-axis slices" },
    { value: "j", label: "j-axis slices" },
    { value: "k", label: "k-axis slices" }
  ];

  const refAxisOptions = useMemo(
    () => [
      { value: "", label: "Default Z-Axis" },
      ...axisRefs.map((r) => ({ value: r.name, label: r.name }))
    ],
    [axisRefs]
  );

  // 4-color DOF status map for active 3D FFD block CPs (1-based block-local index)
  const cpStatusMap = useMemo<Record<number, CpDofStatus>>(() => {
    if (!activeBlock || !app) return {};
    const ni = activeBlock.n_cp[0] ?? 1;
    const nj = activeBlock.n_cp[1] ?? 1;
    const nk = activeBlock.n_cp[2] ?? 1;
    const total = ni * nj * nk;
    const offset = activeBlock.cp_offset ?? 0;

    const clampedSet = new Set<number>();
    const cf = activeBlock.clamped_faces ?? [
      [0, 0],
      [0, 0],
      [0, 0]
    ];
    for (let k = 1; k <= nk; k++) {
      for (let j = 1; j <= nj; j++) {
        for (let i = 1; i <= ni; i++) {
          const isClamped =
            i <= (cf[0]?.[0] ?? 0) ||
            i > ni - (cf[0]?.[1] ?? 0) ||
            j <= (cf[1]?.[0] ?? 0) ||
            j > nj - (cf[1]?.[1] ?? 0) ||
            k <= (cf[2]?.[0] ?? 0) ||
            k > nk - (cf[2]?.[1] ?? 0);
          if (isClamped) {
            clampedSet.add(cpIndex1Based(i, j, k, ni, nj));
          }
        }
      }
    }

    const effectiveActiveDv =
      activeDvName ?? (props.selection.kind === "dv" ? props.selection.name : null);
    const selectedDvSet = new Set<number>();
    const otherDvSet = new Set<number>();
    for (const dv of app.design_variables) {
      for (const gIdx of dv.target_indices ?? []) {
        const localIdx = gIdx - offset;
        if (localIdx < 1 || localIdx > total) continue;
        if (dv.name === effectiveActiveDv) {
          selectedDvSet.add(localIdx);
        } else {
          otherDvSet.add(localIdx);
        }
      }
    }

    const map: Record<number, CpDofStatus> = {};
    for (let idx = 1; idx <= total; idx++) {
      if (clampedSet.has(idx)) {
        map[idx] = "clamped";
      } else if (selectedDvSet.has(idx)) {
        map[idx] = "selected_dv";
      } else if (otherDvSet.has(idx)) {
        map[idx] = "other_dv";
      } else {
        map[idx] = "fixed";
      }
    }
    return map;
  }, [activeBlock, app, activeDvName, props.selection]);

  const handleSelectSlice = () => {
    if (!activeBlock) return;
    const ni = activeBlock.n_cp[0] ?? 1;
    const nj = activeBlock.n_cp[1] ?? 1;
    const nk = activeBlock.n_cp[2] ?? 1;
    const ir = parseRange(iRange, ni);
    const jr = parseRange(jRange, nj);
    const kr = parseRange(kRange, nk);
    if (!ir || !jr || !kr) {
      props.onNotify("warning", "Invalid Slice Range", 'Use "All", a single index, or "lo..hi".');
      return;
    }
    const indices: number[] = [];
    for (let k = kr[0]; k <= kr[1]; k++) {
      for (let j = jr[0]; j <= jr[1]; j++) {
        for (let i = ir[0]; i <= ir[1]; i++) {
          indices.push(cpIndex1Based(i, j, k, ni, nj));
        }
      }
    }
    props.onSelectCpIndices(indices);
    props.onNotify("info", "Slice Selected", `Selected ${indices.length} control points.`);
  };

  const handleAddSpanTwist = async () => {
    if (!activeBlock || !app) return;
    const ni = activeBlock.n_cp[0] ?? 1;
    const nj = activeBlock.n_cp[1] ?? 1;
    const nk = activeBlock.n_cp[2] ?? 1;
    const offset = activeBlock.cp_offset ?? 0;
    const nSlices = wizardAxis === "i" ? ni : wizardAxis === "j" ? nj : nk;
    const axisIdx = wizardAxis === "i" ? 0 : wizardAxis === "j" ? 1 : 2;
    const clampLo = activeBlock.clamped_faces?.[axisIdx]?.[0] ?? 0;
    const clampHi = activeBlock.clamped_faces?.[axisIdx]?.[1] ?? 0;
    const axisVec: Vec3 =
      wizardAxis === "i" ? [1, 0, 0] : wizardAxis === "j" ? [0, 1, 0] : [0, 0, 1];
    const usedNames = new Set(app.design_variables.map((d) => d.name));

    const uniqueName = (base: string): string => {
      if (!usedNames.has(base)) {
        usedNames.add(base);
        return base;
      }
      let k = 2;
      while (usedNames.has(`${base}_${k}`)) k += 1;
      const cand = `${base}_${k}`;
      usedNames.add(cand);
      return cand;
    };

    setWizardBusy(true);
    let created = 0;
    try {
      for (let s = 1; s <= nSlices; s++) {
        // Skip slices that lie entirely on clamped boundary faces.
        if (s <= clampLo || s > nSlices - clampHi) continue;
        const targets: number[] = [];
        let cx = 0;
        let cy = 0;
        let cz = 0;
        for (let k = 1; k <= nk; k++) {
          for (let j = 1; j <= nj; j++) {
            for (let i = 1; i <= ni; i++) {
              const match =
                (wizardAxis === "i" && i === s) ||
                (wizardAxis === "j" && j === s) ||
                (wizardAxis === "k" && k === s);
              if (!match) continue;
              const localIdx = cpIndex1Based(i, j, k, ni, nj);
              targets.push(offset + localIdx);
              const pt = activeBlock.cp_coords0[localIdx - 1];
              if (pt) {
                cx += pt[0] ?? 0;
                cy += pt[1] ?? 0;
                cz += pt[2] ?? 0;
              }
            }
          }
        }
        if (targets.length === 0) continue;
        const inv = 1 / targets.length;
        const dvName = uniqueName(`twist_${activeBlock.name}_${wizardAxis}${s}`);
        const ok = await props.onDvAction({
          action: "create",
          name: dvName,
          kind: "section_twist",
          type: "section_twist",
          target_indices: targets,
          origin: [cx * inv, cy * inv, cz * inv],
          axis: axisVec,
          scale: 0.1,
          bounds: [-1, 1]
        });
        if (ok) created += 1;
      }
      if (created > 0) {
        props.onNotify("success", "Twist Variables Added", `Created ${created} spanwise section_twist DVs.`);
      } else {
        props.onNotify("info", "No Unclamped Slices", "All slices along this axis are clamped.");
      }
    } finally {
      setWizardBusy(false);
    }
  };

  const handleAddRigidRotation = async () => {
    if (!activeBlock) return;
    const offset = activeBlock.cp_offset ?? 0;
    const total = activeBlock.cp_coords0.length;
    const targets =
      selectedCpIndices.length > 0
        ? selectedCpIndices.map((idx) => offset + idx)
        : Array.from({ length: total }, (_, i) => offset + i + 1);
    if (targets.length === 0) return;

    const refObj = axisRefs.find((r) => r.name === wizardRefAxis);
    const origin: Vec3 = refObj?.origin ?? [0, 0, 0];
    const axis: Vec3 = refObj?.vector ?? [0, 0, 1];

    setWizardBusy(true);
    try {
      const ok = await props.onDvAction({
        action: "create",
        name: "",
        kind: "rigid_axis_rotation",
        type: "rigid_axis_rotation",
        target_indices: targets,
        ref_axis: wizardRefAxis,
        origin,
        axis,
        scale: 0.1,
        bounds: [-1, 1]
      });
      if (ok) {
        props.onNotify(
          "success",
          "Rigid Rotation Added",
          `Created rigid_axis_rotation DV on ${targets.length} CPs.`
        );
      }
    } finally {
      setWizardBusy(false);
    }
  };

  const globalSelectedCps = useMemo(() => {
    const offset = activeBlock?.cp_offset ?? 0;
    return selectedCpIndices.map((idx) => offset + idx);
  }, [activeBlock?.cp_offset, selectedCpIndices]);

  const baselineCpCoords = useMemo<Vec3[]>(
    () =>
      activeBlock
        ? activeBlock.cp_coords0.map((p) => [p[0] ?? 0, p[1] ?? 0, p[2] ?? 0] as Vec3)
        : [],
    [activeBlock]
  );

  const rightSlot = (
    <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
      {blocks3d.length > 0 && (
        <>
          <FluentDropdown
            ariaLabel="Active 3D FFD Block"
            style={{ width: 162 }}
            value={String(activeBlock?.index ?? "")}
            options={blockOptions}
            onChange={(v) => props.onSelectFfdBlock(parseInt(v, 10) || blocks3d[0].index)}
          />
          {blocks3d.length > 1 && (
            <Tooltip
              content={soloActiveFfd ? "Show all FFD blocks" : "Solo active FFD block"}
              relationship="label"
              positioning="below"
            >
              <ToggleButton
                size="small"
                appearance="subtle"
                checked={soloActiveFfd}
                onClick={() => onToggleSoloActiveFfd(!soloActiveFfd)}
              >
                {soloActiveFfd ? "Solo Block" : `All (${blocks3d.length})`}
              </ToggleButton>
            </Tooltip>
          )}
        </>
      )}
    </div>
  );

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={false}
        showFfdToggle={blocks3d.length > 0}
        showFfd={props.showFfd}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onToggleFfd={props.onToggleFfd}
        onFitView={props.onFitView}
        rightSlot={rightSlot}
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={theme}
          surface={surface}
          liveCoords={EMPTY_LIVE_COORDS}
          obstacles={{}}
          refGeom={app?.ref_geom ?? []}
          ffd={app?.ffd ?? null}
          ffdBlocks={app?.ffd_blocks}
          activeFfdBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
          soloActiveFfd={soloActiveFfd}
          showBsplineOutline={true}
          cpCoords={baselineCpCoords}
          liveBlockCpCoords={undefined}
          selectedCpIndices={selectedCpIndices}
          cpStatusMap={cpStatusMap}
          boxSelectTarget="cp"
          onSelectCpIndices={props.onSelectCpIndices}
          onSelectCp={props.onSelectCp}
          sliceData={null}
          sliceEnabled={false}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          showFeatureEdges={props.showFeatureEdges}
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="baseline"
          readOnly={true}
          showFfd={props.showFfd}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={[]}
          toolMode={props.toolMode}
          selection={props.selection}
          constraints={[]}
          anyViolated={false}
          showFfdControls={props.showFfd}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Design Variable Panels" width={346}>
          {!app || blocks3d.length === 0 ? (
            <FloatingMicaCard title="Design Variables" defaultOpen={true} highlighted>
              <div className="hint-text">
                Create a 3D FFD block first to select control points and define design variables.
              </div>
            </FloatingMicaCard>
          ) : (
            <>
              <FloatingMicaCard title="Block & (i, j, k) Slice" defaultOpen={true} highlighted>
                {activeBlock && (
                  <>
                    <div className="field-row">
                      <span className="field-label">Active Block</span>
                      <FluentDropdown
                        ariaLabel="Active Block"
                        style={{ width: 162 }}
                        value={String(activeBlock.index)}
                        options={blockOptions}
                        onChange={(v) => props.onSelectFfdBlock(parseInt(v, 10) || blocks3d[0].index)}
                      />
                    </div>
                    <div className="vec3-grid" style={{ marginBottom: 6 }}>
                      <div className="vec3-cell">
                        <span className="vec3-axis">i</span>
                        <FluentTextInput
                          ariaLabel="i range"
                          placeholder={`1..${activeBlock.n_cp[0]}`}
                          value={iRange}
                          onChange={setIRange}
                        />
                      </div>
                      <div className="vec3-cell">
                        <span className="vec3-axis">j</span>
                        <FluentTextInput
                          ariaLabel="j range"
                          placeholder={`1..${activeBlock.n_cp[1]}`}
                          value={jRange}
                          onChange={setJRange}
                        />
                      </div>
                      <div className="vec3-cell">
                        <span className="vec3-axis">k</span>
                        <FluentTextInput
                          ariaLabel="k range"
                          placeholder={`1..${activeBlock.n_cp[2]}`}
                          value={kRange}
                          onChange={setKRange}
                        />
                      </div>
                    </div>
                    <div className="field-row" style={{ marginBottom: 4 }}>
                      <Button
                        size="small"
                        appearance="primary"
                        className="fluent-cta-btn"
                        style={{ flex: 1 }}
                        onClick={handleSelectSlice}
                      >
                        Select Slice
                      </Button>
                      <Button
                        size="small"
                        appearance="secondary"
                        icon={<Dismiss16Regular />}
                        disabled={selectedCpIndices.length === 0}
                        onClick={() => props.onSelectCpIndices([])}
                      >
                        Clear ({selectedCpIndices.length})
                      </Button>
                    </div>
                    <div className="dof-legend-row">
                      <span className="dof-legend-item">
                        <span className="dof-dot" style={{ background: "#f97316" }} />
                        Selected DV
                      </span>
                      <span className="dof-legend-item">
                        <span className="dof-dot" style={{ background: "#10b981" }} />
                        Other DV
                      </span>
                      <span className="dof-legend-item">
                        <span className="dof-dot" style={{ background: "#ef4444" }} />
                        Clamped
                      </span>
                      <span className="dof-legend-item">
                        <span className="dof-dot" style={{ background: "#64748b" }} />
                        Fixed
                      </span>
                    </div>
                  </>
                )}
              </FloatingMicaCard>

              <FloatingMicaCard title="Quick Wizards" defaultOpen={false}>
                <div className="field-row">
                  <span className="field-label">Span Axis</span>
                  <FluentDropdown
                    ariaLabel="Span Axis"
                    style={{ width: 152 }}
                    value={wizardAxis}
                    options={spanAxisOptions}
                    onChange={(v) => setWizardAxis(v as "i" | "j" | "k")}
                  />
                </div>
                <Button
                  size="small"
                  appearance="secondary"
                  icon={<Sparkle16Regular />}
                  style={{ width: "100%", marginBottom: 8 }}
                  disabled={busy || wizardBusy || !activeBlock}
                  onClick={() => void handleAddSpanTwist()}
                >
                  Add Section Twist Along Span
                </Button>

                <div className="field-row">
                  <span className="field-label">Reference Axis</span>
                  <FluentDropdown
                    ariaLabel="Wizard Reference Axis"
                    style={{ width: 152 }}
                    value={wizardRefAxis}
                    options={refAxisOptions}
                    onChange={setWizardRefAxis}
                  />
                </div>
                <Button
                  size="small"
                  appearance="secondary"
                  icon={<Add16Regular />}
                  style={{ width: "100%" }}
                  disabled={busy || wizardBusy || !activeBlock}
                  onClick={() => void handleAddRigidRotation()}
                >
                  Add Rigid Axis Rotation
                </Button>
              </FloatingMicaCard>

              <FloatingMicaCard title="Design Variables" defaultOpen={true}>
                <DesignVarEditor
                  app={app}
                  alpha={props.alpha}
                  unitMode={props.unitMode}
                  selection={props.selection}
                  busy={busy || wizardBusy}
                  embedded
                  selectedCpIndices={globalSelectedCps}
                  onActiveDvChange={setActiveDvName}
                  onUnitMode={props.onUnitMode}
                  onAlphaChange={props.onAlphaChange}
                  onAlphaCommit={props.onAlphaCommit}
                  onDvAction={props.onDvAction}
                  onSelectDv={(name) => {
                    setActiveDvName(name);
                    props.onSelect({ kind: "dv", name });
                  }}
                />
              </FloatingMicaCard>
            </>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
