import { useEffect, useState } from "react";
import { Button, Select, Switch } from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowResetRegular,
  Delete16Regular,
  Dismiss16Regular,
  Play16Filled
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  FfdEditMode,
  PickedSurfaceHit,
  SelectedPatchRef,
  SelectionItem,
  SliceSettings,
  Vec3,
  VisibilityMode
} from "../api/types";
import { PATCH_ROLE_META } from "../theme/cadTheme";
import { ConfigSectionEditor } from "./ConfigSectionEditor";
import { ConstraintEditor } from "./ConstraintEditor";
import { DesignVarEditor } from "./DesignVarEditor";
import { FfdBlockEditor } from "./FfdBlockEditor";
import { MeshTransformPanel } from "./MeshTransformPanel";
import { SurfaceConstraintEditor } from "./SurfaceConstraintEditor";

export interface InspectorProps {
  app: AppStatePayload | null;
  liveConstraints: ConstraintTelemetry[];
  liveCpCoords: Vec3[];
  liveBlockCpCoords?: number[][][];
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  selection: SelectionItem;
  selectedPatches: SelectedPatchRef[];
  activeFfdBlockIndex: number;
  lastPick: PickedSurfaceHit | null;
  slice: SliceSettings;
  liveConstraintsEnabled: boolean;
  constraintsStale: boolean;
  ffdEditMode: FfdEditMode;
  busy?: boolean;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onSelect: (sel: SelectionItem) => void;
  onSelectFfdBlock: (index: number) => void;
  onFfdEditMode: (mode: FfdEditMode) => void;
  onClearPick: () => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
  onCreateRefFromPick: (kind: "point" | "axis" | "plane", name: string) => void;
  onRenameRefGeom: (oldName: string, newName: string) => void;
  onDeleteRefGeom: (name: string) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSurfaceConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onResetCps: () => void;
  onResetSingleCp: (cpIndex: number) => void;
  onSetBaselineCp: (cpIndex: number, pos: Vec3) => void;
  onSetCpDelta: (cpIndex: number, delta: Vec3) => void;
  onCreateDvOnCp: (cpIndex: number, components: number[], scale: number, bounds: [number, number]) => void;
  onTransformMesh: (payload: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) => void;
  onPatchAction: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix";
    patch_names: string[];
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
  }) => void;
  onSetPatchVisibility: (patches: SelectedPatchRef[], mode: VisibilityMode) => void;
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
  onRunVolume: () => void;
  onSliceChange: (patch: Partial<SliceSettings>) => void;
  onFetchSlice: () => void;
  onOpenStress: () => void;
}

const CP_COMP_PRESETS: Array<{ id: string; label: string; comps: number[] }> = [
  { id: "xyz", label: "XYZ", comps: [1, 2, 3] },
  { id: "xy", label: "XY", comps: [1, 2] },
  { id: "xz", label: "XZ", comps: [1, 3] },
  { id: "yz", label: "YZ", comps: [2, 3] },
  { id: "x", label: "X", comps: [1] },
  { id: "y", label: "Y", comps: [2] },
  { id: "z", label: "Z", comps: [3] }
];

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function formatCompactVol(v: number): string {
  if (!Number.isFinite(v)) return "NaN";
  if (Math.abs(v) < 1e-2 && v !== 0) return v.toExponential(1);
  return v.toFixed(3);
}

export function Inspector(props: InspectorProps) {
  const {
    app,
    liveConstraints,
    liveCpCoords,
    liveBlockCpCoords,
    alpha,
    unitMode,
    selection,
    selectedPatches,
    activeFfdBlockIndex,
    lastPick,
    slice,
    liveConstraintsEnabled,
    constraintsStale,
    ffdEditMode,
    busy
  } = props;

  const [rgName, setRgName] = useState("");
  const [rgRenameDraft, setRgRenameDraft] = useState("");
  const [patchAliasDraft, setPatchAliasDraft] = useState("");
  const [patchRoleDraft, setPatchRoleDraft] = useState("free");
  const [patchPartnerDraft, setPatchPartnerDraft] = useState("");
  const [batchPrefix, setBatchPrefix] = useState("patch_");
  const [batchRole, setBatchRole] = useState("moving");

  const [cpPosDraft, setCpPosDraft] = useState<[string, string, string]>(["0", "0", "0"]);
  const [cpDeltaDraft, setCpDeltaDraft] = useState<[string, string, string]>(["0", "0", "0"]);
  const [cpDvAxis, setCpDvAxis] = useState("xyz");
  const [cpDvScale, setCpDvScale] = useState("0.1");

  const activeBlock =
    app?.ffd_blocks?.find((b) => b.index === activeFfdBlockIndex) ?? app?.ffd_blocks?.[0] ?? null;

  useEffect(() => {
    if (!app) return;
    if (selection.kind === "ref_geom") {
      setRgRenameDraft(selection.name);
    }
    if (selection.kind === "patch") {
      const z = app.zones.find((zi) => zi.zone_index === selection.zoneIndex);
      const p = z?.patches.find((pi) => pi.name === selection.name);
      if (p) {
        setPatchAliasDraft(p.name);
        setPatchRoleDraft(p.role);
        setPatchPartnerDraft(p.partner ?? "");
      }
    }
  }, [app, selection]);

  useEffect(() => {
    if (selection.kind !== "cp" || !app) return;
    const i0 = selection.index - 1;
    const baseSrc =
      activeBlock && activeBlock.dim === 3
        ? (activeBlock.cp_coords0[i0] as Vec3 | undefined)
        : app.ffd?.cp_coords0[i0];
    const base: Vec3 = baseSrc ?? [0, 0, 0];
    const blkLive =
      activeBlock ? (liveBlockCpCoords?.[activeBlock.index - 1]?.[i0] as Vec3 | undefined) : undefined;
    const liveSrc =
      blkLive ??
      (activeBlock && activeBlock.dim === 3
        ? (activeBlock.cp_coords[i0] as Vec3 | undefined)
        : liveCpCoords[i0]);
    const live: Vec3 = liveSrc ?? base;
    setCpPosDraft([
      String(Number(base[0].toFixed(5))),
      String(Number(base[1].toFixed(5))),
      String(Number(base[2].toFixed(5)))
    ]);
    setCpDeltaDraft([
      String(Number((live[0] - base[0]).toFixed(5))),
      String(Number((live[1] - base[1]).toFixed(5))),
      String(Number((live[2] - base[2]).toFixed(5)))
    ]);
  }, [app, activeBlock, selection, liveCpCoords, liveBlockCpCoords]);

  const renderContextualSection = () => {
    if (!app) return null;

    if (
      selection.kind === "metadata" ||
      selection.kind === "coord_system" ||
      selection.kind === "periodicity" ||
      selection.kind === "symmetry_planes" ||
      selection.kind === "idwarp" ||
      selection.kind === "output"
    ) {
      return (
        <ConfigSectionEditor
          app={app}
          selection={selection}
          busy={busy}
          onUpdateConfigSection={props.onUpdateConfigSection}
        />
      );
    }

    if (selection.kind === "zone" || selection.kind === "patch") {
      const zIdx = selection.zoneIndex;
      const zone = app.zones.find((z) => z.zone_index === zIdx) ?? app.zones[0];
      const patch =
        selection.kind === "patch"
          ? zone?.patches.find((p) => p.name === selection.name) ?? null
          : null;
      const multiCount = selectedPatches.length;
      const sameZone =
        multiCount > 0 && selectedPatches.every((p) => p.zoneIndex === selectedPatches[0].zoneIndex);

      return (
        <>
          {multiCount > 1 ? (
            <div className="insp-card highlighted">
              <div className="insp-header">
                <span>Batch Patch Editor</span>
                <span className="status-badge neutral">{multiCount} selected</span>
              </div>
              <div className="field-row">
                <span className="field-label">Visibility</span>
                <div className="cad-segmented">
                  {(["solid", "ghost", "hidden"] as const).map((m) => (
                    <button
                      key={m}
                      type="button"
                      className="cad-segmented-btn"
                      onClick={() => props.onSetPatchVisibility(selectedPatches, m)}
                    >
                      {m === "solid" ? "Solid" : m === "ghost" ? "Ghost" : "Hide"}
                    </button>
                  ))}
                </div>
              </div>
              {sameZone ? (
                <>
                  <div className="field-row">
                    <span className="field-label">Batch Role</span>
                    <div style={{ display: "flex", gap: 4 }}>
                      <Select
                        size="small"
                        style={{ width: 112 }}
                        value={batchRole}
                        onChange={(_, d) => setBatchRole(d.value)}
                      >
                        {Object.entries(PATCH_ROLE_META).map(([id, meta]) => (
                          <option key={id} value={id}>
                            {meta.label}
                          </option>
                        ))}
                      </Select>
                      <Button
                        size="small"
                        appearance="primary"
                        disabled={busy}
                        onClick={() =>
                          props.onPatchAction({
                            zone_index: selectedPatches[0].zoneIndex,
                            action: "set_role",
                            patch_names: selectedPatches.map((p) => p.name),
                            role: batchRole
                          })
                        }
                      >
                        Apply
                      </Button>
                    </div>
                  </div>
                  <div className="field-row">
                    <span className="field-label">Alias Prefix</span>
                    <div style={{ display: "flex", gap: 4 }}>
                      <input
                        className="cad-input"
                        style={{ width: 112 }}
                        value={batchPrefix}
                        onChange={(e) => setBatchPrefix(e.target.value)}
                      />
                      <Button
                        size="small"
                        appearance="secondary"
                        disabled={busy || !batchPrefix.trim()}
                        onClick={() =>
                          props.onPatchAction({
                            zone_index: selectedPatches[0].zoneIndex,
                            action: "batch_alias_prefix",
                            patch_names: selectedPatches.map((p) => p.name),
                            prefix: batchPrefix.trim()
                          })
                        }
                      >
                        Rename
                      </Button>
                    </div>
                  </div>
                </>
              ) : (
                <div className="hint-text">Select patches within one zone to batch-assign role or alias.</div>
              )}
            </div>
          ) : (
            patch &&
            zone && (
              <div className="insp-card highlighted">
                <div className="insp-header">
                  <span>Patch Properties</span>
                  <span className="role-pill">{(PATCH_ROLE_META[patch.role] ?? PATCH_ROLE_META.free).code}</span>
                </div>
                <div className="kv-grid" style={{ marginBottom: 6 }}>
                  <span className="kv-k">Zone</span>
                  <span className="kv-v">{zone.name}</span>
                  <span className="kv-k">CGNS Source</span>
                  <span className="kv-v">{patch.cgns_patch || patch.name}</span>
                </div>
                <div className="field-row">
                  <span className="field-label">Alias</span>
                  <div style={{ display: "flex", gap: 4, flex: 1, justifyContent: "flex-end" }}>
                    <input
                      className="cad-input"
                      style={{ width: 132 }}
                      value={patchAliasDraft}
                      onChange={(e) => setPatchAliasDraft(e.target.value)}
                    />
                    <Button
                      size="small"
                      appearance="secondary"
                      disabled={busy || !patchAliasDraft.trim() || patchAliasDraft.trim() === patch.name}
                      onClick={() =>
                        props.onPatchAction({
                          zone_index: zone.zone_index,
                          action: "rename_alias",
                          patch_names: [patch.name],
                          new_name: patchAliasDraft.trim()
                        })
                      }
                    >
                      Set
                    </Button>
                  </div>
                </div>
                <div className="field-row">
                  <span className="field-label">Role</span>
                  <Select
                    size="small"
                    style={{ width: 155 }}
                    value={patchRoleDraft}
                    onChange={(_, d) => setPatchRoleDraft(d.value)}
                  >
                    {Object.entries(PATCH_ROLE_META).map(([id, meta]) => (
                      <option key={id} value={id}>
                        {meta.label} ({meta.code})
                      </option>
                    ))}
                  </Select>
                </div>
                {patchRoleDraft === "periodic" && (
                  <div className="field-row">
                    <span className="field-label">Partner</span>
                    <Select
                      size="small"
                      style={{ width: 155 }}
                      value={patchPartnerDraft}
                      onChange={(_, d) => setPatchPartnerDraft(d.value)}
                    >
                      <option value="">(select partner)</option>
                      {zone.patches
                        .filter((other) => other.name !== patch.name)
                        .map((other) => (
                          <option key={other.name} value={other.name}>
                            {other.name}
                          </option>
                        ))}
                    </Select>
                  </div>
                )}
                <Button
                  size="small"
                  appearance="primary"
                  style={{ width: "100%", marginTop: 2 }}
                  disabled={busy}
                  onClick={() =>
                    props.onPatchAction({
                      zone_index: zone.zone_index,
                      action: "set_role",
                      patch_names: [patch.name],
                      role: patchRoleDraft,
                      partner: patchRoleDraft === "periodic" ? patchPartnerDraft : ""
                    })
                  }
                >
                  Apply Role
                </Button>
              </div>
            )
          )}

          {app.zones.length > 0 && (
            <MeshTransformPanel
              zones={app.zones}
              defaultZoneIndex={zIdx}
              busy={busy}
              onApplyTransform={props.onTransformMesh}
            />
          )}
        </>
      );
    }

    if (selection.kind === "ref_geom") {
      const rg = app.ref_geom.find((r) => r.name === selection.name);
      if (!rg) return null;
      return (
        <div className="insp-card highlighted">
          <div className="insp-header">
            <span>Reference Geometry</span>
            <span className="role-pill">{rg.kind.toUpperCase()}</span>
          </div>
          <div className="field-row">
            <span className="field-label">Name</span>
            <div style={{ display: "flex", gap: 4 }}>
              <input
                className="cad-input"
                style={{ width: 132 }}
                value={rgRenameDraft}
                onChange={(e) => setRgRenameDraft(e.target.value)}
              />
              <Button
                size="small"
                appearance="secondary"
                disabled={!rgRenameDraft.trim() || rgRenameDraft.trim() === rg.name}
                onClick={() => props.onRenameRefGeom(rg.name, rgRenameDraft.trim())}
              >
                Rename
              </Button>
            </div>
          </div>
          <div className="kv-grid" style={{ marginBottom: 6 }}>
            <span className="kv-k">Origin</span>
            <span className="kv-v">{rg.origin.map((v) => v.toFixed(4)).join(", ")}</span>
            <span className="kv-k">Vector</span>
            <span className="kv-v">{rg.vector.map((v) => v.toFixed(4)).join(", ")}</span>
            <span className="kv-k">Points</span>
            <span className="kv-v">{rg.points.length}</span>
          </div>
          <Button
            size="small"
            appearance="secondary"
            icon={<Delete16Regular />}
            style={{ width: "100%" }}
            onClick={() => props.onDeleteRefGeom(rg.name)}
          >
            Delete Reference Geometry
          </Button>
        </div>
      );
    }

    if (selection.kind === "cp" && (app.ffd || activeBlock)) {
      const idx = selection.index;
      const comps = CP_COMP_PRESETS.find((p) => p.id === cpDvAxis)?.comps ?? [1, 2, 3];
      const basePt: Vec3 =
        (activeBlock && activeBlock.dim === 3
          ? (activeBlock.cp_coords0[idx - 1] as Vec3 | undefined)
          : app.ffd?.cp_coords0[idx - 1]) ?? [0, 0, 0];
      const blkLivePt =
        activeBlock ? (liveBlockCpCoords?.[activeBlock.index - 1]?.[idx - 1] as Vec3 | undefined) : undefined;
      const livePt: Vec3 =
        blkLivePt ??
        (activeBlock && activeBlock.dim === 3
          ? (activeBlock.cp_coords[idx - 1] as Vec3 | undefined)
          : liveCpCoords[idx - 1]) ??
        basePt;
      const globalCpIdx = idx + Math.max(0, activeBlock?.cp_offset ?? 0);

      return (
        <div className="insp-card highlighted">
          <div className="insp-header">
            <span>Control Point #{idx}</span>
            <span className="role-pill">{ffdEditMode === "baseline" ? "P0" : "ΔP"}</span>
          </div>
          <div className="kv-grid" style={{ marginBottom: 8 }}>
            <span className="kv-k">Baseline (P0)</span>
            <span className="kv-v">{basePt.map((v) => v.toFixed(4)).join(", ")}</span>
            <span className="kv-k">Live</span>
            <span className="kv-v">{livePt.map((v) => v.toFixed(4)).join(", ")}</span>
          </div>

          {ffdEditMode === "baseline" ? (
            <>
              <div className="field-stack">
                <span className="field-label">Baseline Position (X, Y, Z)</span>
                <div className="vec3-grid">
                  {(["X", "Y", "Z"] as const).map((lbl, i) => (
                    <div key={lbl} className="vec3-cell">
                      <span className="vec3-axis">{lbl}</span>
                      <input
                        className="cad-input"
                        type="number"
                        step="0.01"
                        value={cpPosDraft[i]}
                        onChange={(e) => {
                          const next = [...cpPosDraft] as [string, string, string];
                          next[i] = e.target.value;
                          setCpPosDraft(next);
                        }}
                      />
                    </div>
                  ))}
                </div>
              </div>
              <Button
                size="small"
                appearance="primary"
                style={{ width: "100%", marginBottom: 4 }}
                disabled={busy}
                onClick={() =>
                  props.onSetBaselineCp(idx, [
                    num(cpPosDraft[0], basePt[0]),
                    num(cpPosDraft[1], basePt[1]),
                    num(cpPosDraft[2], basePt[2])
                  ])
                }
              >
                Apply P0
              </Button>
              <div className="hint-text" style={{ marginBottom: 6 }}>
                Drag the 3D gizmo to reshape baseline P0.
              </div>
            </>
          ) : (
            <>
              <div className="field-stack">
                <span className="field-label">Offset (ΔX, ΔY, ΔZ)</span>
                <div className="vec3-grid">
                  {(["X", "Y", "Z"] as const).map((lbl, i) => (
                    <div key={lbl} className="vec3-cell">
                      <span className="vec3-axis">{lbl}</span>
                      <input
                        className="cad-input"
                        type="number"
                        step="0.01"
                        value={cpDeltaDraft[i]}
                        onChange={(e) => {
                          const next = [...cpDeltaDraft] as [string, string, string];
                          next[i] = e.target.value;
                          setCpDeltaDraft(next);
                        }}
                      />
                    </div>
                  ))}
                </div>
              </div>
              <div className="field-row" style={{ marginBottom: 4 }}>
                <Button
                  size="small"
                  appearance="primary"
                  style={{ flex: 1 }}
                  disabled={busy}
                  onClick={() =>
                    props.onSetCpDelta(idx, [
                      num(cpDeltaDraft[0], 0),
                      num(cpDeltaDraft[1], 0),
                      num(cpDeltaDraft[2], 0)
                    ])
                  }
                >
                  Apply ΔP
                </Button>
                <Button
                  size="small"
                  appearance="secondary"
                  icon={<ArrowResetRegular fontSize={16} />}
                  onClick={() => props.onResetSingleCp(idx)}
                >
                  Reset CP
                </Button>
              </div>
              <div className="hint-text" style={{ marginBottom: 6 }}>
                Drag the 3D gizmo to deform moving surfaces.
              </div>
            </>
          )}

          <div className="insp-subtitle">Quick Design Variable</div>
          <div className="field-row">
            <span className="field-label">Components</span>
            <Select
              size="small"
              style={{ width: 112 }}
              value={cpDvAxis}
              onChange={(_, d) => setCpDvAxis(d.value)}
            >
              {CP_COMP_PRESETS.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.label}
                </option>
              ))}
            </Select>
          </div>
          <div className="field-row">
            <span className="field-label">Scale</span>
            <input
              className="cad-input"
              style={{ width: 112 }}
              type="number"
              step="0.01"
              value={cpDvScale}
              onChange={(e) => setCpDvScale(e.target.value)}
            />
          </div>
          <Button
            size="small"
            appearance="primary"
            icon={<Add16Regular />}
            style={{ width: "100%" }}
            onClick={() =>
              props.onCreateDvOnCp(globalCpIdx, comps, Math.max(1e-6, num(cpDvScale, 0.1)), [-1, 1])
            }
          >
            Create DV on CP #{globalCpIdx}
          </Button>
        </div>
      );
    }

    return null;
  };

  return (
    <aside className="side-panel right-panel">
      <div className="panel-header">
        <span>Inspector</span>
      </div>

      <div className="panel-scroll">
        {!app ? (
          <div className="hint-text" style={{ padding: 8 }}>
            Waiting for active case state.
          </div>
        ) : (
          <>
            {renderContextualSection()}

            {lastPick && (
              <div className="insp-card">
                <div className="insp-header">
                  <span>Surface Pick ({lastPick.patchName})</span>
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Dismiss16Regular />}
                    aria-label="Clear picked point"
                    title="Clear picked point (Esc)"
                    onClick={props.onClearPick}
                  >
                    Clear
                  </Button>
                </div>
                <div className="kv-grid" style={{ marginBottom: 6 }}>
                  <span className="kv-k">Point</span>
                  <span className="kv-v">{lastPick.point.map((v) => v.toFixed(4)).join(", ")}</span>
                  <span className="kv-k">Normal</span>
                  <span className="kv-v">{lastPick.normal.map((v) => v.toFixed(3)).join(", ")}</span>
                </div>
                <div className="field-row">
                  <input
                    className="cad-input"
                    placeholder="Auto name (e.g. point_1)"
                    value={rgName}
                    onChange={(e) => setRgName(e.target.value)}
                  />
                </div>
                <div className="field-row" style={{ marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("point", rgName);
                      setRgName("");
                    }}
                  >
                    + Point
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("axis", rgName);
                      setRgName("");
                    }}
                  >
                    + Axis
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ flex: 1 }}
                    onClick={() => {
                      props.onCreateRefFromPick("plane", rgName);
                      setRgName("");
                    }}
                  >
                    + Plane
                  </Button>
                </div>
              </div>
            )}

            <FfdBlockEditor
              app={app}
              selection={selection}
              activeFfdBlockIndex={activeFfdBlockIndex}
              ffdEditMode={ffdEditMode}
              busy={busy}
              onSelectBlock={props.onSelectFfdBlock}
              onSelectTurbomachinery={() => props.onSelect({ kind: "turbomachinery" })}
              onFfdEditMode={props.onFfdEditMode}
              onFfdAction={props.onFfdAction}
              onResetCps={props.onResetCps}
            />

            <DesignVarEditor
              app={app}
              alpha={alpha}
              unitMode={unitMode}
              selection={selection}
              busy={busy}
              onUnitMode={props.onUnitMode}
              onAlphaChange={props.onAlphaChange}
              onAlphaCommit={props.onAlphaCommit}
              onDvAction={props.onDvAction}
              onSelectDv={(name) => props.onSelect({ kind: "dv", name })}
            />

            <SurfaceConstraintEditor
              app={app}
              selection={selection}
              busy={busy}
              onSurfaceConstraintAction={props.onSurfaceConstraintAction}
              onSelectSurfaceConstraint={(name) =>
                props.onSelect({ kind: "surface_constraint", name })
              }
            />

            <ConstraintEditor
              app={app}
              liveConstraints={liveConstraints}
              selection={selection}
              lastPick={lastPick}
              liveConstraintsEnabled={liveConstraintsEnabled}
              constraintsStale={constraintsStale}
              busy={busy}
              onToggleLiveConstraints={props.onToggleLiveConstraints}
              onEvaluateConstraints={props.onEvaluateConstraints}
              onConstraintAction={props.onConstraintAction}
              onSelectConstraint={(name) => props.onSelect({ kind: "constraint", name })}
            />

            <div className="insp-card">
              <div className="insp-header">
                <span>Volume Deformation &amp; Quality</span>
              </div>
              <div className="field-row">
                <Button
                  size="small"
                  appearance="primary"
                  icon={<Play16Filled />}
                  style={{ flex: 1 }}
                  disabled={busy}
                  onClick={props.onRunVolume}
                >
                  Run Volume
                </Button>
                <Button size="small" appearance="secondary" onClick={props.onOpenStress}>
                  Stress...
                </Button>
              </div>
              {app.last_quality && app.last_quality.length > 0 && (
                <div className="cad-table-wrap" style={{ marginTop: 4 }}>
                  <table className="cad-table cad-table-compact">
                    <thead>
                      <tr>
                        <th>Zone</th>
                        <th>SJ</th>
                        <th>Vol</th>
                        <th>Ang</th>
                        <th>Inv</th>
                      </tr>
                    </thead>
                    <tbody>
                      {app.last_quality.map((q) => (
                        <tr key={q.zone_index} title={`${q.name} — eval_ms: ${q.eval_ms.toFixed(1)} ms`}>
                          <td className="cad-table-zone" title={q.name}>
                            {q.name}
                          </td>
                          <td style={{ color: q.n_inverted > 0 ? "var(--cad-err)" : "var(--cad-ok)" }}>
                            {q.min_scaled_jacobian.toFixed(3)}
                          </td>
                          <td title={q.min_volume.toExponential(4)}>{formatCompactVol(q.min_volume)}</td>
                          <td>{q.min_angle_deg.toFixed(1)}°</td>
                          <td style={{ color: q.n_inverted > 0 ? "var(--cad-err)" : "inherit" }}>
                            {q.n_inverted}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>

            <div className="insp-card">
              <div className="insp-header">
                <span>Volume Slice Heatmap</span>
                <Switch
                  checked={slice.enabled}
                  onChange={(_, d) => props.onSliceChange({ enabled: d.checked })}
                />
              </div>
              {app.zones.length > 1 && (
                <div className="field-row">
                  <span className="field-label">Zone</span>
                  <Select
                    size="small"
                    style={{ width: 140 }}
                    value={String(slice.zoneIndex)}
                    onChange={(_, d) => props.onSliceChange({ zoneIndex: parseInt(d.value, 10) || 1 })}
                  >
                    {app.zones.map((z) => (
                      <option key={z.zone_index} value={String(z.zone_index)}>
                        {z.name}
                      </option>
                    ))}
                  </Select>
                </div>
              )}
              <div className="field-row">
                <span className="field-label">Axis</span>
                <Select
                  size="small"
                  style={{ width: 84 }}
                  value={slice.axis}
                  onChange={(_, d) => props.onSliceChange({ axis: d.value as "x" | "y" | "z" })}
                >
                  <option value="x">X</option>
                  <option value="y">Y</option>
                  <option value="z">Z</option>
                </Select>
              </div>
              <div className="field-row">
                <span className="field-label">Position</span>
                <input
                  className="cad-input"
                  style={{ width: 96 }}
                  type="number"
                  step="0.01"
                  value={slice.position}
                  onChange={(e) => props.onSliceChange({ position: num(e.target.value, 0) })}
                />
              </div>
              <Button
                size="small"
                appearance="secondary"
                style={{ width: "100%" }}
                onClick={props.onFetchSlice}
              >
                Compute Slice
              </Button>
              {slice.data && (
                <div className="kv-grid" style={{ marginTop: 6 }}>
                  <span className="kv-k">Slice Tris</span>
                  <span className="kv-v">{slice.data.n_tris}</span>
                  <span className="kv-k">min SJ</span>
                  <span className="kv-v">{slice.data.min_sj.toFixed(4)}</span>
                  <span className="kv-k">Inverted</span>
                  <span className="kv-v">{slice.data.n_inverted}</span>
                </div>
              )}
            </div>
          </>
        )}
      </div>
    </aside>
  );
}
