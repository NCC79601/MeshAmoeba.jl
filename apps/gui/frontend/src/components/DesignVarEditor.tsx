import { useEffect, useState } from "react";
import { Button, ToggleButton } from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowDown16Regular,
  ArrowUp16Regular,
  Delete16Regular,
  Edit16Regular
} from "@fluentui/react-icons";
import type { AppStatePayload, DesignVarItem, SelectionItem, Vec3 } from "../api/types";
import { FluentDropdown } from "./FloatingMicaCard";

export interface DesignVarEditorProps {
  app: AppStatePayload;
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  selection: SelectionItem;
  busy?: boolean;
  embedded?: boolean;
  selectedCpIndices?: number[];
  onActiveDvChange?: (name: string | null) => void;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSelectDv: (name: string) => void;
}

type DvKind = "bare_cp" | "local_shift" | "section_twist" | "section_scale" | "rigid_axis_rotation";

const DV_KIND_OPTIONS: Array<{ value: DvKind; label: string }> = [
  { value: "bare_cp", label: "Control Point" },
  { value: "local_shift", label: "Local Shift" },
  { value: "section_twist", label: "Section Twist" },
  { value: "section_scale", label: "Section Scale" },
  { value: "rigid_axis_rotation", label: "Rigid Axis Rotation" }
];

function formatDvKind(k: string): string {
  return DV_KIND_OPTIONS.find((o) => o.value === k)?.label ?? k;
}

const COMP_PRESETS: Array<{ id: string; label: string; comps: number[] }> = [
  { id: "xyz", label: "XYZ", comps: [1, 2, 3] },
  { id: "xy", label: "XY", comps: [1, 2] },
  { id: "xz", label: "XZ", comps: [1, 3] },
  { id: "yz", label: "YZ", comps: [2, 3] },
  { id: "x", label: "X", comps: [1] },
  { id: "y", label: "Y", comps: [2] },
  { id: "z", label: "Z", comps: [3] }
];

function compsToPreset(comps?: number[]): string {
  const s = (comps ?? [1, 2, 3]).slice().sort().join(",");
  for (const p of COMP_PRESETS) {
    if (p.comps.join(",") === s) return p.id;
  }
  return "xyz";
}

function parseIntList(raw: string): number[] {
  return raw
    .split(",")
    .map((s) => parseInt(s.trim(), 10))
    .filter((v) => !Number.isNaN(v) && v >= 1);
}

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function formatEngineering(v: number): string {
  if (!Number.isFinite(v)) return "NaN";
  if (Math.abs(v) < 1e-3 && v !== 0) return v.toExponential(2);
  return v.toFixed(4);
}

export function DesignVarEditor(props: DesignVarEditorProps) {
  const {
    app,
    alpha,
    unitMode,
    selection,
    busy,
    embedded = false,
    selectedCpIndices = [],
    onActiveDvChange
  } = props;
  const [formOpen, setFormOpen] = useState(false);
  const [editingName, setEditingName] = useState<string | null>(null);

  const [name, setName] = useState("");
  const [kind, setKind] = useState<DvKind>("local_shift");
  const [targets, setTargets] = useState("1");
  const [compPreset, setCompPreset] = useState("xyz");
  const [refAxis, setRefAxis] = useState("");
  const [origin, setOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [axis, setAxis] = useState<[string, string, string]>(["0", "0", "1"]);
  const [scaleMask, setScaleMask] = useState<[string, string, string]>(["1", "1", "1"]);
  const [scale, setScale] = useState("0.1");
  const [lo, setLo] = useState("-1");
  const [hi, setHi] = useState("1");
  const [formError, setFormError] = useState<string | null>(null);

  const axisRefs = app.ref_geom.filter((r) => r.kind === "axis");

  const loadDvIntoForm = (dv: DesignVarItem) => {
    setEditingName(dv.name);
    onActiveDvChange?.(dv.name);
    setName(dv.name);
    setKind((dv.kind as DvKind) || "local_shift");
    setTargets((dv.target_indices ?? [1]).join(", "));
    setCompPreset(compsToPreset(dv.components));
    setRefAxis(dv.ref_axis ?? "");
    const o = dv.origin ?? [0, 0, 0];
    setOrigin([String(o[0]), String(o[1]), String(o[2])]);
    const a = dv.axis ?? [0, 0, 1];
    setAxis([String(a[0]), String(a[1]), String(a[2])]);
    const sm = dv.scale_mask ?? [1, 1, 1];
    setScaleMask([String(sm[0]), String(sm[1]), String(sm[2])]);
    setScale(String(dv.scale));
    setLo(dv.bounds ? String(dv.bounds[0]) : "-1");
    setHi(dv.bounds ? String(dv.bounds[1]) : "1");
    setFormError(null);
    setFormOpen(true);
  };

  const openCreateForm = () => {
    setEditingName(null);
    onActiveDvChange?.(null);
    setName("");
    setKind("local_shift");
    setTargets(selectedCpIndices.length > 0 ? selectedCpIndices.join(", ") : "1");
    setCompPreset("xyz");
    setRefAxis("");
    setOrigin(["0", "0", "0"]);
    setAxis(["0", "0", "1"]);
    setScaleMask(["1", "1", "1"]);
    setScale("0.1");
    setLo("-1");
    setHi("1");
    setFormError(null);
    setFormOpen(true);
  };

  useEffect(() => {
    if (selection.kind === "dv") {
      const dv = app.design_variables.find((d) => d.name === selection.name);
      if (dv) loadDvIntoForm(dv);
    }
  }, [selection, app.design_variables]);

  const handleSubmit = async () => {
    const tidx = parseIntList(targets);
    if (tidx.length === 0) {
      setFormError("Target indices must contain at least one 1-based CP index.");
      return;
    }
    const sc = parseFloat(scale);
    if (!Number.isFinite(sc) || sc <= 0) {
      setFormError("Scale must be finite and > 0.");
      return;
    }
    const loN = num(lo, -1);
    const hiN = num(hi, 1);
    if (loN > hiN) {
      setFormError("Lower bound must be <= upper bound.");
      return;
    }
    const comps = COMP_PRESETS.find((p) => p.id === compPreset)?.comps ?? [1, 2, 3];
    const origVec: Vec3 = [num(origin[0], 0), num(origin[1], 0), num(origin[2], 0)];
    const axisVec: Vec3 = [num(axis[0], 0), num(axis[1], 0), num(axis[2], 1)];
    const maskVec: Vec3 = [num(scaleMask[0], 1), num(scaleMask[1], 1), num(scaleMask[2], 1)];
    setFormError(null);

    const ok = await props.onDvAction({
      action: editingName ? "update" : "create",
      name: editingName ?? name.trim(),
      kind,
      type: kind,
      target_indices: tidx,
      components: comps,
      origin: origVec,
      axis: axisVec,
      ref_axis: kind === "rigid_axis_rotation" ? refAxis : "",
      scale: sc,
      scale_mask: maskVec,
      bounds: [loN, hiN]
    });
    if (ok) {
      setFormOpen(false);
      setEditingName(null);
    }
  };

  const dvOffsets: number[] = [];
  let cursor = 0;
  for (const dv of app.design_variables) {
    dvOffsets.push(cursor);
    cursor += dv.n_params;
  }

  const headerControls = (
    <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
      {app.design_variables.length > 0 && (
        <div
          style={{ display: "inline-flex", gap: 2 }}
          role="group"
          aria-label="Design Variable Units"
          title="Display DV sliders in normalized optimizer units (α) vs physical scaled units (α × scale)"
        >
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={unitMode === "dimensionless"}
            onClick={() => props.onUnitMode("dimensionless")}
          >
            Normalized (α)
          </ToggleButton>
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={unitMode === "dimensional"}
            onClick={() => props.onUnitMode("dimensional")}
          >
            Physical
          </ToggleButton>
        </div>
      )}
      <Button
        size="small"
        appearance={embedded ? "secondary" : "subtle"}
        icon={<Add16Regular />}
        disabled={!app.ffd && (app.ffd_blocks?.length ?? 0) === 0}
        onClick={openCreateForm}
        title="Add Design Variable"
      >
        {embedded ? "Add" : undefined}
      </Button>
    </div>
  );

  const compOptions = COMP_PRESETS.map((p) => ({ value: p.id, label: p.label }));
  const refAxisOptions = [
    { value: "", label: "Custom Axis" },
    ...axisRefs.map((r) => ({ value: r.name, label: r.name }))
  ];

  const bodyContent = (
    <>
      {embedded ? (
        <div className="field-row" style={{ justifyContent: "flex-end", marginBottom: 6 }}>
          {headerControls}
        </div>
      ) : (
        <div className="insp-header">
          <span>Design Variables</span>
          {headerControls}
        </div>
      )}

      {formOpen && (
        <div className="mica-subform">
          <div className="insp-subtitle" style={{ marginTop: 0 }}>
            {editingName ? `Edit DV: ${editingName}` : "New Design Variable"}
          </div>
          {!editingName && (
            <div className="field-row">
              <span className="field-label">Name</span>
              <input
                className="cad-input"
                style={{ width: 152 }}
                placeholder="Auto (e.g. dv_1)"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </div>
          )}
          <div className="field-row">
            <span className="field-label">Type</span>
            <FluentDropdown
              ariaLabel="Design Variable Type"
              style={{ width: 152 }}
              value={kind}
              options={DV_KIND_OPTIONS}
              onChange={(v) => setKind(v as DvKind)}
            />
          </div>
          <div className="field-row">
            <span className="field-label">Target CPs</span>
            <div style={{ display: "flex", gap: 4, width: 152 }}>
              <input
                className="cad-input"
                placeholder="1, 2, 3, 4"
                value={targets}
                onChange={(e) => setTargets(e.target.value)}
              />
              {selectedCpIndices.length > 0 && (
                <Button
                  size="small"
                  appearance="secondary"
                  style={{ flexShrink: 0 }}
                  title="Fill from selected control points"
                  onClick={() => setTargets(selectedCpIndices.join(", "))}
                >
                  Use ({selectedCpIndices.length})
                </Button>
              )}
            </div>
          </div>
          {kind === "bare_cp" && (
            <div className="field-row">
              <span className="field-label">Components</span>
              <FluentDropdown
                ariaLabel="Components"
                style={{ width: 152 }}
                value={compPreset}
                options={compOptions}
                onChange={setCompPreset}
              />
            </div>
          )}
          {kind === "rigid_axis_rotation" && (
            <div className="field-row">
              <span className="field-label">Reference Axis</span>
              <FluentDropdown
                ariaLabel="Reference Axis"
                style={{ width: 152 }}
                value={refAxis}
                options={refAxisOptions}
                onChange={setRefAxis}
              />
            </div>
          )}
          {(kind === "section_twist" ||
            kind === "section_scale" ||
            (kind === "rigid_axis_rotation" && !refAxis)) && (
            <div className="field-stack">
              <span className="field-label">Origin</span>
              <div className="vec3-grid">
                {(["X", "Y", "Z"] as const).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.01"
                      value={origin[i]}
                      onChange={(e) => {
                        const next = [...origin] as [string, string, string];
                        next[i] = e.target.value;
                        setOrigin(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
          )}
          {(kind === "local_shift" ||
            kind === "section_twist" ||
            (kind === "rigid_axis_rotation" && !refAxis)) && (
            <div className="field-stack">
              <span className="field-label">{kind === "local_shift" ? "Direction" : "Axis"}</span>
              <div className="vec3-grid">
                {(["X", "Y", "Z"] as const).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.1"
                      value={axis[i]}
                      onChange={(e) => {
                        const next = [...axis] as [string, string, string];
                        next[i] = e.target.value;
                        setAxis(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
          )}
          {kind === "section_scale" && (
            <div className="field-stack">
              <span className="field-label">Scale Mask</span>
              <div className="vec3-grid">
                {(["X", "Y", "Z"] as const).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.1"
                      value={scaleMask[i]}
                      onChange={(e) => {
                        const next = [...scaleMask] as [string, string, string];
                        next[i] = e.target.value;
                        setScaleMask(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
          )}
          <div className="field-row">
            <span className="field-label">Scale</span>
            <input
              className="cad-input"
              style={{ width: 145 }}
              type="number"
              step="0.01"
              value={scale}
              onChange={(e) => setScale(e.target.value)}
            />
          </div>
          <div className="field-row">
            <span className="field-label">Bounds [lo, hi]</span>
            <div style={{ display: "flex", gap: 4, width: 145 }}>
              <input
                className="cad-input"
                type="number"
                step="0.1"
                value={lo}
                onChange={(e) => setLo(e.target.value)}
              />
              <input
                className="cad-input"
                type="number"
                step="0.1"
                value={hi}
                onChange={(e) => setHi(e.target.value)}
              />
            </div>
          </div>
          {formError && (
            <div className="hint-text" style={{ color: "var(--cad-err)", marginBottom: 4 }}>
              {formError}
            </div>
          )}
          <div className="field-row" style={{ marginBottom: 0 }}>
            <Button size="small" appearance="primary" style={{ flex: 1 }} disabled={busy} onClick={() => void handleSubmit()}>
              {editingName ? "Save DV" : "Create DV"}
            </Button>
            <Button
              size="small"
              appearance="secondary"
              onClick={() => {
                setFormOpen(false);
                setEditingName(null);
              }}
            >
              Cancel
            </Button>
          </div>
        </div>
      )}

      {app.design_variables.length === 0 ? (
        <div className="hint-text">No design variables configured.</div>
      ) : (
        app.design_variables.map((dv, di) => {
          const baseOff = dvOffsets[di];
          const dvLo = dv.bounds ? dv.bounds[0] : -1.0;
          const dvHi = dv.bounds ? dv.bounds[1] : 1.0;
          return (
            <div key={dv.name} style={{ marginBottom: 8 }}>
              <div className="field-row" style={{ marginBottom: 2 }}>
                <span
                  style={{ fontWeight: 600, cursor: "pointer" }}
                  onClick={() => {
                    onActiveDvChange?.(dv.name);
                    props.onSelectDv(dv.name);
                  }}
                >
                  {dv.name}
                </span>
                <div style={{ display: "flex", alignItems: "center", gap: 2 }}>
                  <span className="hint-text" style={{ marginRight: 2 }}>
                    {formatDvKind(dv.kind)}
                  </span>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Move up"
                    disabled={di === 0 || busy}
                    onClick={() => props.onDvAction({ action: "move", name: dv.name, direction: "up" })}
                  >
                    <ArrowUp16Regular />
                  </button>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Move down"
                    disabled={di === app.design_variables.length - 1 || busy}
                    onClick={() => props.onDvAction({ action: "move", name: dv.name, direction: "down" })}
                  >
                    <ArrowDown16Regular />
                  </button>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Edit DV"
                    onClick={() => loadDvIntoForm(dv)}
                  >
                    <Edit16Regular />
                  </button>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Delete DV"
                    disabled={busy}
                    onClick={() => props.onDvAction({ action: "delete", name: dv.name })}
                  >
                    <Delete16Regular />
                  </button>
                </div>
              </div>
              {Array.from({ length: dv.n_params }).map((_, pi) => {
                const idx = baseOff + pi;
                const val = alpha[idx] ?? 0;
                const displayVal = unitMode === "dimensional" ? val * dv.scale : val;
                const step = (dvHi - dvLo) / 200;
                return (
                  <div key={idx} style={{ marginBottom: 4 }}>
                    <div className="field-row" style={{ marginBottom: 0 }}>
                      <span className="field-label mono">
                        {dv.n_params > 1 ? `[${pi + 1}]` : unitMode === "dimensional" ? "phys" : "α"}
                      </span>
                      <span className="mono">{formatEngineering(displayVal)}</span>
                    </div>
                    <input
                      className="cad-slider"
                      type="range"
                      min={dvLo}
                      max={dvHi}
                      step={step > 0 ? step : 0.01}
                      value={val}
                      onChange={(e) => {
                        const next = [...alpha];
                        next[idx] = parseFloat(e.target.value);
                        props.onAlphaChange(next);
                      }}
                      onPointerUp={(e) => {
                        const next = [...alpha];
                        const v = parseFloat(e.currentTarget.value);
                        if (Number.isFinite(v)) next[idx] = v;
                        props.onAlphaCommit(next);
                      }}
                      onKeyUp={(e) => {
                        const next = [...alpha];
                        const v = parseFloat(e.currentTarget.value);
                        if (Number.isFinite(v)) next[idx] = v;
                        props.onAlphaCommit(next);
                      }}
                    />
                  </div>
                );
              })}
            </div>
          );
        })
      )}
    </>
  );

  if (embedded) return bodyContent;
  return (
    <div className={`insp-card ${selection.kind === "dv" ? "highlighted" : ""}`}>
      {bodyContent}
    </div>
  );
}
