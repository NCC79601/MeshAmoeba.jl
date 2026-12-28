import { useEffect, useState } from "react";
import { Button, Checkbox, Switch, ToggleButton } from "@fluentui/react-components";
import {
  Add16Regular,
  Delete16Regular,
  Edit16Regular,
  FolderOpen16Regular,
  PulseRegular
} from "@fluentui/react-icons";
import { api } from "../api/client";
import type {
  AppStatePayload,
  ConstraintItem,
  ConstraintTelemetry,
  PickedSurfaceHit,
  SelectionItem,
  Vec3
} from "../api/types";
import { FluentDropdown } from "./FloatingMicaCard";

export interface ConstraintEditorProps {
  app: AppStatePayload;
  liveConstraints: ConstraintTelemetry[];
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  liveConstraintsEnabled: boolean;
  constraintsStale: boolean;
  busy?: boolean;
  embedded?: boolean;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSelectConstraint: (name: string) => void;
}

type ConType =
  | "thickness_0d"
  | "thickness_1d"
  | "thickness_2d"
  | "gauss_volume"
  | "hexa_partial_volume"
  | "surface_area"
  | "menger_curvature_sq"
  | "obstacle_containment";

const CON_TYPE_OPTIONS: Array<{ value: ConType; label: string }> = [
  { value: "gauss_volume", label: "Volume (Gauss)" },
  { value: "surface_area", label: "Surface Area" },
  { value: "thickness_0d", label: "Thickness (0D)" },
  { value: "thickness_1d", label: "Thickness (1D)" },
  { value: "thickness_2d", label: "Thickness (2D)" },
  { value: "hexa_partial_volume", label: "Partial Volume" },
  { value: "menger_curvature_sq", label: "Curvature² (Menger)" },
  { value: "obstacle_containment", label: "Obstacle Containment" }
];

const AGG_OPTIONS = [
  { value: "raw", label: "Raw" },
  { value: "ks", label: "KS Smooth" }
];

const SENSE_OPTIONS = [
  { value: "min", label: "Min" },
  { value: "max", label: "Max" }
];

const OBS_MODE_OPTIONS = [
  { value: "contain_inside", label: "Contain Inside" },
  { value: "keep_out", label: "Keep Out" }
];

const OBS_UNIT_OPTIONS = [
  { value: "m", label: "Meters (m)" },
  { value: "cm", label: "Centimeters (cm)" },
  { value: "mm", label: "Millimeters (mm)" },
  { value: "in", label: "Inches (in)" }
];

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function parseIntList(raw: string): number[] {
  return raw
    .split(",")
    .map((s) => parseInt(s.trim(), 10))
    .filter((v) => !Number.isNaN(v) && v >= 1);
}

export function ConstraintEditor(props: ConstraintEditorProps) {
  const {
    app,
    liveConstraints,
    selection,
    lastPick,
    liveConstraintsEnabled,
    constraintsStale,
    busy,
    embedded = false
  } = props;

  const [formOpen, setFormOpen] = useState(false);
  const [editingName, setEditingName] = useState<string | null>(null);

  const [name, setName] = useState("");
  const [conType, setConType] = useState<ConType>("gauss_volume");
  const [surfacePatches, setSurfacePatches] = useState<string[]>([]);
  const [aggregation, setAggregation] = useState<"raw" | "ks">("raw");
  const [ksRho, setKsRho] = useState("50");
  const [relative, setRelative] = useState(false);
  const [sense, setSense] = useState<"min" | "max">("min");
  const [hasMin, setHasMin] = useState(false);
  const [minVal, setMinVal] = useState("0");
  const [hasMax, setHasMax] = useState(false);
  const [maxVal, setMaxVal] = useState("1");
  const [useAreaProj, setUseAreaProj] = useState(false);
  const [projDir, setProjDir] = useState<[string, string, string]>(["0", "0", "1"]);
  const [gridSamples, setGridSamples] = useState("5");
  const [points, setPoints] = useState<[string, string, string][]>([]);
  const [curveRef, setCurveRef] = useState("");
  const [planeRef, setPlaneRef] = useState("");

  // Obstacle fields
  const [obsFile, setObsFile] = useState("");
  const [obsScaleMode, setObsScaleMode] = useState<"unit" | "scale">("unit");
  const [obsUnit, setObsUnit] = useState("m");
  const [obsScale, setObsScale] = useState("1");
  const [obsMode, setObsMode] = useState<"contain_inside" | "keep_out">("contain_inside");
  const [minClearance, setMinClearance] = useState("0");
  const [normalizeKs, setNormalizeKs] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);

  const allPatches = app.zones.flatMap((z) => z.patches.map((p) => p.name));
  const curveRefs = app.ref_geom.filter((r) => r.kind === "curve");
  const planeRefs = app.ref_geom.filter((r) => r.kind === "plane");
  const liveByName = new Map(liveConstraints.map((c) => [c.name, c]));

  const loadIntoForm = (c: ConstraintItem) => {
    setEditingName(c.name);
    setName(c.name);
    setConType((c.type as ConType) || "gauss_volume");
    setSurfacePatches([...(c.surface_patches ?? [])]);
    setAggregation(c.aggregation === "ks" ? "ks" : "raw");
    setKsRho(String(c.ks_rho ?? 50));
    setRelative(Boolean(c.relative));
    setSense(c.sense === "max" ? "max" : "min");
    setHasMin(Boolean(c.has_min));
    setMinVal(String(c.min_value ?? 0));
    setHasMax(Boolean(c.has_max));
    setMaxVal(String(c.max_value ?? 1));
    const hasPd = Boolean(c.projection_dir && c.projection_dir.length === 3);
    const pd = hasPd && c.projection_dir ? c.projection_dir : [0, 0, 1];
    setUseAreaProj(c.type === "surface_area" && hasPd);
    setProjDir([String(pd[0]), String(pd[1]), String(pd[2])]);
    setGridSamples((c.grid_samples ?? []).join(", "));
    setPoints((c.points ?? []).map((p) => [String(p[0]), String(p[1]), String(p[2])]));
    setCurveRef(c.curve_ref ?? "");
    setPlaneRef(c.plane_ref ?? "");
    setObsFile(c.obstacle_file ?? "");
    if (c.obstacle_unit) {
      setObsScaleMode("unit");
      setObsUnit(c.obstacle_unit);
      setObsScale("1");
    } else {
      setObsScaleMode("scale");
      setObsUnit("m");
      setObsScale(String(c.obstacle_scale ?? 1));
    }
    setObsMode(c.mode === "keep_out" ? "keep_out" : "contain_inside");
    setMinClearance(String(c.min_clearance ?? 0));
    setNormalizeKs(Boolean(c.normalize_ks));
    setFormError(null);
    setFormOpen(true);
  };

  const openCreateForm = () => {
    const movingPatches = app.zones.flatMap((z) =>
      z.patches.filter((p) => p.motion === "deform").map((p) => p.name)
    );
    setEditingName(null);
    setName("");
    setConType("gauss_volume");
    setSurfacePatches(movingPatches.length > 0 ? movingPatches : allPatches.slice(0, 1));
    setAggregation("raw");
    setKsRho("50");
    setRelative(false);
    setSense("min");
    setHasMin(true);
    setMinVal("0");
    setHasMax(false);
    setMaxVal("1");
    setUseAreaProj(false);
    setProjDir(["0", "0", "1"]);
    setGridSamples("5");
    setPoints([]);
    setCurveRef("");
    setPlaneRef("");
    setObsFile("");
    setObsScaleMode("unit");
    setObsUnit("m");
    setObsScale("1");
    setObsMode("contain_inside");
    setMinClearance("0");
    setNormalizeKs(false);
    setFormError(null);
    setFormOpen(true);
  };

  useEffect(() => {
    if (selection.kind === "constraint") {
      const c = app.constraints.find((item) => item.name === selection.name);
      if (c) loadIntoForm(c);
    }
  }, [selection, app.constraints]);

  const handleBrowseStl = async () => {
    try {
      const res = await api.pickPath({
        mode: "open_file",
        title: "Select Obstacle STL File",
        extensions: ["stl"],
        multiple: false
      });
      if (!res.cancelled && res.paths.length > 0) {
        setObsFile(res.paths[0]);
      }
    } catch {
      // Fallback: user enters path manually.
    }
  };

  const handleSubmit = async () => {
    if (surfacePatches.length === 0) {
      setFormError("Select at least one surface patch.");
      return;
    }
    if (conType === "obstacle_containment") {
      if (!obsFile.trim()) {
        setFormError("Obstacle STL file path is required.");
        return;
      }
      if (obsScaleMode === "scale") {
        const scVal = parseFloat(obsScale);
        if (!Number.isFinite(scVal) || scVal <= 0) {
          setFormError("Obstacle scale must be finite and greater than 0.");
          return;
        }
      }
    }
    setFormError(null);

    const body: Record<string, unknown> = {
      action: editingName ? "update" : "create",
      name: editingName ?? name.trim(),
      type: conType,
      surface_patches: surfacePatches,
      aggregation,
      ks_rho: Math.max(1e-6, num(ksRho, 50)),
      relative,
      sense
    };
    if (hasMin) body.min_value = num(minVal, 0);
    if (hasMax) body.max_value = num(maxVal, 1);

    const needsProj =
      conType === "thickness_0d" ||
      conType === "thickness_1d" ||
      conType === "thickness_2d" ||
      conType === "hexa_partial_volume" ||
      (conType === "surface_area" && useAreaProj);
    if (needsProj) {
      body.projection_dir = [num(projDir[0], 0), num(projDir[1], 0), num(projDir[2], 1)];
    }

    const needsGrid =
      conType === "thickness_1d" || conType === "thickness_2d" || conType === "hexa_partial_volume";
    if (needsGrid) {
      const gs = parseIntList(gridSamples);
      if (gs.length > 0) body.grid_samples = gs;
    }

    const needsPts =
      conType === "thickness_0d" ||
      conType === "thickness_1d" ||
      conType === "thickness_2d" ||
      conType === "hexa_partial_volume" ||
      conType === "menger_curvature_sq";
    if (needsPts && points.length > 0) {
      body.points = points.map((p) => [num(p[0], 0), num(p[1], 0), num(p[2], 0)] as Vec3);
    }

    if (conType === "menger_curvature_sq" && curveRef.trim()) {
      body.curve_ref = curveRef.trim();
    }
    if ((conType === "thickness_2d" || conType === "hexa_partial_volume") && planeRef.trim()) {
      body.plane_ref = planeRef.trim();
    }

    if (conType === "obstacle_containment") {
      body.mode = obsMode;
      body.obstacle_file = obsFile.trim();
      body.min_clearance = Math.max(0, num(minClearance, 0));
      body.normalize_ks = normalizeKs;
      if (obsScaleMode === "unit") {
        body.obstacle_unit = obsUnit;
      } else {
        body.obstacle_scale = parseFloat(obsScale);
      }
    }

    const ok = await props.onConstraintAction(body);
    if (ok) {
      setFormOpen(false);
      setEditingName(null);
    }
  };

  const togglePatch = (pn: string, checked: boolean) => {
    setSurfacePatches((prev) =>
      checked ? (prev.includes(pn) ? prev : [...prev, pn]) : prev.filter((x) => x !== pn)
    );
  };

  const needsPoints =
    conType === "thickness_0d" ||
    conType === "thickness_1d" ||
    conType === "thickness_2d" ||
    conType === "hexa_partial_volume" ||
    conType === "menger_curvature_sq";

  const needsProj =
    conType === "thickness_0d" ||
    conType === "thickness_1d" ||
    conType === "thickness_2d" ||
    conType === "hexa_partial_volume";

  const needsGrid =
    conType === "thickness_1d" || conType === "thickness_2d" || conType === "hexa_partial_volume";

  const curveRefOptions = [
    { value: "", label: "Use Points Below" },
    ...curveRefs.map((r) => ({ value: r.name, label: r.name }))
  ];
  const planeRefOptions = [
    { value: "", label: "None" },
    ...planeRefs.map((r) => ({ value: r.name, label: r.name }))
  ];

  const bodyContent = (
    <>
      {!embedded && (
        <div className="insp-header">
          <span>Geometric Constraints</span>
          <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
            {constraintsStale && <span className="status-badge warn">Stale</span>}
            <Button
              size="small"
              appearance="subtle"
              icon={<Add16Regular />}
              onClick={openCreateForm}
              title="Add Geometric Constraint"
            />
          </div>
        </div>
      )}

      <div className="field-row">
        <span className="field-label">Live Evaluation</span>
        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <Switch
            checked={liveConstraintsEnabled}
            onChange={(_, d) => props.onToggleLiveConstraints(d.checked)}
          />
          {embedded && (
            <Button
              size="small"
              appearance="secondary"
              icon={<Add16Regular />}
              onClick={openCreateForm}
              title="Add Geometric Constraint"
            >
              Add
            </Button>
          )}
        </div>
      </div>
      <Button
        size="small"
        appearance={constraintsStale ? "primary" : "secondary"}
        icon={<PulseRegular fontSize={16} />}
        style={{ width: "100%", marginBottom: 8 }}
        onClick={props.onEvaluateConstraints}
      >
        Evaluate Constraints
      </Button>

      {formOpen && (
        <div className="mica-subform">
          <div className="insp-subtitle" style={{ marginTop: 0 }}>
            {editingName ? `Edit Constraint: ${editingName}` : "New Geometric Constraint"}
          </div>
          {!editingName && (
            <div className="field-row">
              <span className="field-label">Name</span>
              <input
                className="cad-input"
                style={{ width: 152 }}
                placeholder="Auto (e.g. con_1)"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </div>
          )}
          <div className="field-row">
            <span className="field-label">Type</span>
            <FluentDropdown
              ariaLabel="Constraint Type"
              style={{ width: 152 }}
              value={conType}
              options={CON_TYPE_OPTIONS}
              onChange={(v) => setConType(v as ConType)}
            />
          </div>

          <div className="field-stack">
            <span className="field-label">Surface Patches</span>
            <div className="chip-check-grid">
              {allPatches.map((pn) => (
                <Checkbox
                  key={`con-p-${pn}`}
                  size="medium"
                  label={pn}
                  checked={surfacePatches.includes(pn)}
                  onChange={(_, d) => togglePatch(pn, Boolean(d.checked))}
                />
              ))}
            </div>
          </div>

          {conType !== "obstacle_containment" ? (
            <>
              <div className="field-row">
                <span className="field-label">Aggregation</span>
                <FluentDropdown
                  ariaLabel="Aggregation"
                  style={{ width: 152 }}
                  value={aggregation}
                  options={AGG_OPTIONS}
                  onChange={(v) => setAggregation(v as "raw" | "ks")}
                />
              </div>
              {aggregation === "ks" && (
                <div className="field-row">
                  <span className="field-label">KS Rho / Sense</span>
                  <div style={{ display: "flex", gap: 4, width: 152 }}>
                    <input
                      className="cad-input"
                      type="number"
                      step="5"
                      value={ksRho}
                      onChange={(e) => setKsRho(e.target.value)}
                    />
                    <FluentDropdown
                      ariaLabel="KS Sense"
                      style={{ width: 74 }}
                      value={sense}
                      options={SENSE_OPTIONS}
                      onChange={(v) => setSense(v as "min" | "max")}
                    />
                  </div>
                </div>
              )}
              <Checkbox
                label="Relative to baseline"
                checked={relative}
                onChange={(_, d) => setRelative(Boolean(d.checked))}
              />
              <div className="field-row" style={{ marginTop: 4 }}>
                <Checkbox
                  label="Min"
                  checked={hasMin}
                  onChange={(_, d) => setHasMin(Boolean(d.checked))}
                />
                <input
                  className="cad-input"
                  style={{ width: 135 }}
                  type="number"
                  step="0.01"
                  disabled={!hasMin}
                  value={minVal}
                  onChange={(e) => setMinVal(e.target.value)}
                />
              </div>
              <div className="field-row">
                <Checkbox
                  label="Max"
                  checked={hasMax}
                  onChange={(_, d) => setHasMax(Boolean(d.checked))}
                />
                <input
                  className="cad-input"
                  style={{ width: 135 }}
                  type="number"
                  step="0.01"
                  disabled={!hasMax}
                  value={maxVal}
                  onChange={(e) => setMaxVal(e.target.value)}
                />
              </div>
            </>
          ) : (
            <>
              <div className="field-stack">
                <span className="field-label">Obstacle STL File</span>
                <div className="path-row">
                  <input
                    className="cad-input"
                    placeholder="path/to/obstacle.stl"
                    value={obsFile}
                    onChange={(e) => setObsFile(e.target.value)}
                  />
                  <Button
                    size="small"
                    appearance="secondary"
                    icon={<FolderOpen16Regular />}
                    onClick={() => void handleBrowseStl()}
                  >
                    Browse...
                  </Button>
                </div>
              </div>
              <div className="field-row">
                <span className="field-label">Mode</span>
                <FluentDropdown
                  ariaLabel="Obstacle Mode"
                  style={{ width: 152 }}
                  value={obsMode}
                  options={OBS_MODE_OPTIONS}
                  onChange={(v) => setObsMode(v as "contain_inside" | "keep_out")}
                />
              </div>
              <div className="field-row">
                <span className="field-label">Sizing</span>
                <div style={{ display: "inline-flex", gap: 2 }}>
                  <ToggleButton
                    size="small"
                    appearance="subtle"
                    checked={obsScaleMode === "unit"}
                    onClick={() => setObsScaleMode("unit")}
                  >
                    Unit
                  </ToggleButton>
                  <ToggleButton
                    size="small"
                    appearance="subtle"
                    checked={obsScaleMode === "scale"}
                    onClick={() => setObsScaleMode("scale")}
                  >
                    Scale
                  </ToggleButton>
                </div>
              </div>
              {obsScaleMode === "unit" ? (
                <div className="field-row">
                  <span className="field-label">Obstacle Unit</span>
                  <FluentDropdown
                    ariaLabel="Obstacle Unit"
                    style={{ width: 152 }}
                    value={obsUnit}
                    options={OBS_UNIT_OPTIONS}
                    onChange={setObsUnit}
                  />
                </div>
              ) : (
                <div className="field-row">
                  <span className="field-label">Obstacle Scale</span>
                  <input
                    className="cad-input"
                    style={{ width: 152 }}
                    type="number"
                    step="0.01"
                    value={obsScale}
                    onChange={(e) => setObsScale(e.target.value)}
                  />
                </div>
              )}
              <div className="field-row">
                <span className="field-label">Min Clearance / KS Rho</span>
                <div style={{ display: "flex", gap: 4, width: 152 }}>
                  <input
                    className="cad-input"
                    type="number"
                    step="0.001"
                    value={minClearance}
                    onChange={(e) => setMinClearance(e.target.value)}
                  />
                  <input
                    className="cad-input"
                    type="number"
                    step="5"
                    value={ksRho}
                    onChange={(e) => setKsRho(e.target.value)}
                  />
                </div>
              </div>
              <Checkbox
                label="Normalize KS clearance"
                checked={normalizeKs}
                onChange={(_, d) => setNormalizeKs(Boolean(d.checked))}
              />
            </>
          )}

          {conType === "surface_area" && (
            <Checkbox
              label="Projected area"
              checked={useAreaProj}
              onChange={(_, d) => setUseAreaProj(Boolean(d.checked))}
            />
          )}

          {(needsProj || (conType === "surface_area" && useAreaProj)) && (
            <div className="field-stack">
              <div className="field-row" style={{ marginBottom: 2 }}>
                <span className="field-label">Projection Direction</span>
                {lastPick && (
                  <Button
                    size="small"
                    appearance="secondary"
                    onClick={() =>
                      setProjDir([
                        lastPick.normal[0].toFixed(4),
                        lastPick.normal[1].toFixed(4),
                        lastPick.normal[2].toFixed(4)
                      ])
                    }
                  >
                    Use Picked Normal
                  </Button>
                )}
              </div>
              <div className="vec3-grid">
                {(["X", "Y", "Z"] as const).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.1"
                      value={projDir[i]}
                      onChange={(e) => {
                        const next = [...projDir] as [string, string, string];
                        next[i] = e.target.value;
                        setProjDir(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
          )}

          {needsGrid && (
            <div className="field-row">
              <span className="field-label">Grid Samples</span>
              <input
                className="cad-input"
                style={{ width: 152 }}
                placeholder="e.g. 5 or 4, 4"
                value={gridSamples}
                onChange={(e) => setGridSamples(e.target.value)}
              />
            </div>
          )}

          {conType === "menger_curvature_sq" && (
            <div className="field-row">
              <span className="field-label">Reference Curve</span>
              <FluentDropdown
                ariaLabel="Reference Curve"
                style={{ width: 152 }}
                value={curveRef}
                options={curveRefOptions}
                onChange={setCurveRef}
              />
            </div>
          )}

          {(conType === "thickness_2d" || conType === "hexa_partial_volume") && (
            <div className="field-row">
              <span className="field-label">Reference Plane</span>
              <FluentDropdown
                ariaLabel="Reference Plane"
                style={{ width: 152 }}
                value={planeRef}
                options={planeRefOptions}
                onChange={setPlaneRef}
              />
            </div>
          )}

          {needsPoints && (
            <div className="field-stack">
              <div className="field-row" style={{ marginBottom: 2 }}>
                <span className="field-label">Points ({points.length})</span>
                <div style={{ display: "flex", gap: 3 }}>
                  {lastPick && (
                    <Button
                      size="small"
                      appearance="secondary"
                      onClick={() =>
                        setPoints((prev) => [
                          ...prev,
                          [
                            lastPick.point[0].toFixed(4),
                            lastPick.point[1].toFixed(4),
                            lastPick.point[2].toFixed(4)
                          ]
                        ])
                      }
                    >
                      Insert Picked
                    </Button>
                  )}
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Add16Regular />}
                    onClick={() => setPoints((prev) => [...prev, ["0", "0", "0"]])}
                  />
                </div>
              </div>
              {points.map((pt, idx) => (
                <div key={idx} style={{ display: "flex", gap: 3, alignItems: "center", marginBottom: 3 }}>
                  {[0, 1, 2].map((axisIdx) => (
                    <input
                      key={axisIdx}
                      className="cad-input"
                      type="number"
                      step="0.01"
                      value={pt[axisIdx]}
                      onChange={(e) =>
                        setPoints((prev) =>
                          prev.map((row, rIdx) => {
                            if (rIdx !== idx) return row;
                            const next = [...row] as [string, string, string];
                            next[axisIdx] = e.target.value;
                            return next;
                          })
                        )
                      }
                    />
                  ))}
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Delete16Regular />}
                    onClick={() => setPoints((prev) => prev.filter((_, i) => i !== idx))}
                  />
                </div>
              ))}
            </div>
          )}

          {formError && (
            <div className="hint-text" style={{ color: "var(--cad-err)", marginBottom: 4 }}>
              {formError}
            </div>
          )}
          <div className="field-row" style={{ marginTop: 6, marginBottom: 0 }}>
            <Button size="small" appearance="primary" style={{ flex: 1 }} disabled={busy} onClick={() => void handleSubmit()}>
              {editingName ? "Save Constraint" : "Create Constraint"}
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

      {app.constraints.length === 0 ? (
        <div className="hint-text">No geometric constraints configured.</div>
      ) : (
        app.constraints.map((c) => {
          const live = liveByName.get(c.name) ?? c;
          const v0 = live.values[0] ?? 0;
          const v1 = live.values[1];
          const isObs = c.type === "obstacle_containment";
          const fillPct = isObs
            ? Math.max(4, Math.min(100, (v0 + 0.25) * 200))
            : Math.max(4, Math.min(100, Math.abs(v0) * 80));
          return (
            <div key={c.name} style={{ marginBottom: 8 }}>
              <div className="field-row" style={{ marginBottom: 2 }}>
                <span
                  style={{ fontWeight: 600, cursor: "pointer" }}
                  onClick={() => props.onSelectConstraint(c.name)}
                >
                  {c.name}
                </span>
                <div style={{ display: "flex", alignItems: "center", gap: 3 }}>
                  <span
                    className={`status-badge ${
                      constraintsStale ? "warn" : live.violated ? "err" : "ok"
                    }`}
                  >
                    {constraintsStale ? "STALE" : live.violated ? "VIOLATED" : "OK"}
                  </span>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Edit Constraint"
                    onClick={() => loadIntoForm(c)}
                  >
                    <Edit16Regular />
                  </button>
                  <button
                    type="button"
                    className="vis-btn"
                    title="Delete Constraint"
                    disabled={busy}
                    onClick={() => props.onConstraintAction({ action: "delete", name: c.name })}
                  >
                    <Delete16Regular />
                  </button>
                </div>
              </div>
              <div className="kv-grid">
                <span className="kv-k">{isObs ? "KS_clear" : "Value"}</span>
                <span className="kv-v">{v0.toExponential(3)}</span>
                {isObs && v1 !== undefined && (
                  <>
                    <span className="kv-k">L_intersect</span>
                    <span className="kv-v">{v1.toExponential(3)}</span>
                  </>
                )}
                {live.topologically_valid !== null && (
                  <>
                    <span className="kv-k">Parity</span>
                    <span
                      className="kv-v"
                      style={{ color: live.topologically_valid ? "var(--cad-ok)" : "var(--cad-err)" }}
                    >
                      {live.topologically_valid ? "valid" : "INVALID"}
                    </span>
                  </>
                )}
              </div>
              <div className="meter-bar">
                <div
                  className="meter-fill"
                  style={{
                    width: `${fillPct}%`,
                    background: constraintsStale
                      ? "var(--cad-warn)"
                      : live.violated
                        ? "var(--cad-err)"
                        : "var(--cad-ok)"
                  }}
                />
              </div>
            </div>
          );
        })
      )}
    </>
  );

  if (embedded) return bodyContent;
  return (
    <div className={`insp-card ${selection.kind === "constraint" ? "highlighted" : ""}`}>
      {bodyContent}
    </div>
  );
}
