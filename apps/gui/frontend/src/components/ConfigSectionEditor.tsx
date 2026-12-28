import { useEffect, useState } from "react";
import { Button, Checkbox, Divider, Switch } from "@fluentui/react-components";
import { Add16Regular, Delete16Regular, FolderOpen16Regular } from "@fluentui/react-icons";
import { api } from "../api/client";
import type {
  AppStatePayload,
  IDWarpInfo,
  PeriodicityInfo,
  PostSmoothingInfo,
  SelectionItem,
  SymmetryPlaneInfo
} from "../api/types";
import { FluentDropdown } from "./FloatingMicaCard";

export interface ConfigSectionEditorProps {
  app: AppStatePayload;
  selection: SelectionItem;
  busy?: boolean;
  embedded?: boolean;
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
}

const CS_TYPE_OPTIONS = [
  { value: "cartesian", label: "Cartesian" },
  { value: "cylindrical", label: "Cylindrical" }
];

const PER_TYPE_OPTIONS = [
  { value: "none", label: "None" },
  { value: "rotational", label: "Rotational" },
  { value: "translational", label: "Translational" }
];

const ROTATION_EXTRACTOR_OPTIONS = [
  { value: "procrustes", label: "Procrustes SVD" },
  { value: "rodrigues", label: "Rodrigues" }
];

const PUSHUP_MODE_OPTIONS = [
  { value: "area_weighted", label: "Area-Weighted" },
  { value: "unweighted", label: "Unweighted" }
];

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function intNum(raw: string, fallback: number, minVal = 1): number {
  const n = parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : Math.max(minVal, n);
}

export const DEFAULT_POST_SMOOTHING: PostSmoothingInfo = {
  enabled: false,
  target_scaled_jacobian: 0.1,
  bl_weight: 1.0,
  untangle_weight: 100.0,
  grad_tol: 1e-8,
  max_newton_iter: 50,
  wall_patches: []
};

export function normalizePostSmoothing(raw?: Partial<PostSmoothingInfo> | null): PostSmoothingInfo {
  const base = { ...DEFAULT_POST_SMOOTHING, wall_patches: [] };
  if (!raw) return base;
  const targetSj =
    typeof raw.target_scaled_jacobian === "number" && Number.isFinite(raw.target_scaled_jacobian)
      ? Math.max(1e-4, Math.min(0.99, raw.target_scaled_jacobian))
      : base.target_scaled_jacobian;
  const blWeight =
    typeof raw.bl_weight === "number" && Number.isFinite(raw.bl_weight)
      ? Math.max(0, raw.bl_weight)
      : base.bl_weight;
  const untangleWeight =
    typeof raw.untangle_weight === "number" && Number.isFinite(raw.untangle_weight)
      ? Math.max(0, raw.untangle_weight)
      : base.untangle_weight;
  const gradTol =
    typeof raw.grad_tol === "number" && Number.isFinite(raw.grad_tol) && raw.grad_tol > 0
      ? raw.grad_tol
      : base.grad_tol;
  const maxNewtonIter =
    typeof raw.max_newton_iter === "number" && Number.isFinite(raw.max_newton_iter)
      ? Math.max(1, Math.round(raw.max_newton_iter))
      : base.max_newton_iter;
  const wallPatches: string[] = [];
  if (Array.isArray(raw.wall_patches)) {
    const seen = new Set<string>();
    for (const item of raw.wall_patches) {
      if (typeof item !== "string") continue;
      const trimmed = item.trim();
      if (trimmed.length > 0 && !seen.has(trimmed)) {
        seen.add(trimmed);
        wallPatches.push(trimmed);
      }
    }
  }
  return {
    enabled: Boolean(raw.enabled),
    target_scaled_jacobian: targetSj,
    bl_weight: blWeight,
    untangle_weight: untangleWeight,
    grad_tol: gradTol,
    max_newton_iter: maxNewtonIter,
    wall_patches: wallPatches
  };
}

const DEFAULT_IDWARP: IDWarpInfo = {
  rotation_extractor: "procrustes",
  a_exp: 3.0,
  b_exp: 5.0,
  alpha: 0.25,
  l_def_factor: 1.0,
  leaf_size: 16,
  error_tol: 0.05,
  pushup_mode: "area_weighted",
  n_chunks: 1,
  post_smoothing: { ...DEFAULT_POST_SMOOTHING }
};

export function ConfigSectionEditor(props: ConfigSectionEditorProps) {
  const { app, selection, busy, embedded = false } = props;
  const zoneOptions = app.zones.map((z) => ({ value: String(z.zone_index), label: z.name }));

  const [metaName, setMetaName] = useState("");
  const [metaDesc, setMetaDesc] = useState("");

  const [csType, setCsType] = useState<"cartesian" | "cylindrical">("cartesian");
  const [csOrigin, setCsOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [csAxis, setCsAxis] = useState<[string, string, string]>(["0", "0", "1"]);

  const [perZoneIdx, setPerZoneIdx] = useState(1);
  const [perType, setPerType] = useState<"none" | "rotational" | "translational">("none");
  const [perNBlades, setPerNBlades] = useState("1");
  const [perWinPeriods, setPerWinPeriods] = useState("1");
  const [perPitch, setPerPitch] = useState<[string, string, string]>(["0", "1", "0"]);

  const [symZoneIdx, setSymZoneIdx] = useState(1);
  const [symPlanes, setSymPlanes] = useState<SymmetryPlaneInfo[]>([]);
  const [newSymName, setNewSymName] = useState("sym_1");
  const [newSymOrigin, setNewSymOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [newSymNormal, setNewSymNormal] = useState<[string, string, string]>(["0", "1", "0"]);
  const [newSymPatches, setNewSymPatches] = useState("");

  const [iw, setIw] = useState<IDWarpInfo>(DEFAULT_IDWARP);
  const [gradTolDraft, setGradTolDraft] = useState(String(DEFAULT_POST_SMOOTHING.grad_tol));

  const [outDir, setOutDir] = useState("output");
  const [outCgns, setOutCgns] = useState(true);
  const [outCgnsFile, setOutCgnsFile] = useState("deformed.cgns");
  const [outVtk, setOutVtk] = useState(true);
  const [outVtkSurf, setOutVtkSurf] = useState(true);
  const [outVtkVol, setOutVtkVol] = useState(false);

  useEffect(() => {
    setMetaName(app.metadata.name);
    setMetaDesc(app.metadata.description);

    const cs = app.coordinate_system;
    setCsType(cs?.type ?? "cartesian");
    setCsOrigin(cs ? [String(cs.origin[0]), String(cs.origin[1]), String(cs.origin[2])] : ["0", "0", "0"]);
    setCsAxis(cs ? [String(cs.axis[0]), String(cs.axis[1]), String(cs.axis[2])] : ["0", "0", "1"]);

    const nextPs = normalizePostSmoothing(app.idwarp?.post_smoothing);
    setIw(
      app.idwarp
        ? { ...app.idwarp, post_smoothing: nextPs }
        : { ...DEFAULT_IDWARP, post_smoothing: nextPs }
    );
    setGradTolDraft(String(nextPs.grad_tol));

    if (app.output) {
      setOutDir(app.output.directory);
      setOutCgns(app.output.cgns_export);
      setOutCgnsFile(app.output.cgns_filename);
      setOutVtk(app.output.vtk_export);
      setOutVtkSurf(app.output.vtk_surface);
      setOutVtkVol(app.output.vtk_volume);
    }
  }, [app]);

  useEffect(() => {
    if (selection.kind === "periodicity" && selection.zoneIndex) {
      setPerZoneIdx(selection.zoneIndex);
    }
    if (selection.kind === "symmetry_planes" && selection.zoneIndex) {
      setSymZoneIdx(selection.zoneIndex);
    }
  }, [selection]);

  const activePerZone =
    app.zones.find((z) => z.zone_index === perZoneIdx)?.zone_index ?? app.zones[0]?.zone_index ?? 1;
  const activeSymZone =
    app.zones.find((z) => z.zone_index === symZoneIdx)?.zone_index ?? app.zones[0]?.zone_index ?? 1;

  useEffect(() => {
    const pz = app.zones.find((z) => z.zone_index === activePerZone);
    if (pz) {
      const p: PeriodicityInfo = pz.periodicity ?? { type: "none" };
      setPerType(p.type);
      setPerNBlades(String(p.n_blades ?? 1));
      setPerWinPeriods(String(p.window_periods ?? 1));
      const pv = p.pitch_vector ?? [0, 1, 0];
      setPerPitch([String(pv[0]), String(pv[1]), String(pv[2])]);
    }
    const sz = app.zones.find((z) => z.zone_index === activeSymZone);
    if (sz) {
      setSymPlanes((sz.symmetry_planes ?? []).map((sp) => ({ ...sp, patches: [...sp.patches] })));
    }
  }, [app, activePerZone, activeSymZone]);

  const handleBrowseOutputDir = async () => {
    try {
      const res = await api.pickPath({ mode: "open_dir", title: "Select Output Directory" });
      if (!res.cancelled && res.paths.length > 0) {
        setOutDir(res.paths[0]);
      }
    } catch {
      // Fallback: user edits input manually.
    }
  };

  if (selection.kind === "metadata") {
    return (
      <div className="insp-card highlighted">
        <div className="insp-header">
          <span>Case Metadata</span>
        </div>
        <div className="field-stack">
          <span className="field-label">Case Name</span>
          <input className="cad-input" value={metaName} onChange={(e) => setMetaName(e.target.value)} />
        </div>
        <div className="field-stack">
          <span className="field-label">Description</span>
          <input className="cad-input" value={metaDesc} onChange={(e) => setMetaDesc(e.target.value)} />
        </div>
        <Button
          size="small"
          appearance="primary"
          style={{ width: "100%" }}
          disabled={busy}
          onClick={() =>
            props.onUpdateConfigSection({
              section: "metadata",
              data: { name: metaName, description: metaDesc }
            })
          }
        >
          Save Metadata
        </Button>
      </div>
    );
  }

  if (selection.kind === "coord_system") {
    return (
      <div className="insp-card highlighted">
        <div className="insp-header">
          <span>Coordinate System</span>
        </div>
        <div className="field-row">
          <span className="field-label">Type</span>
          <FluentDropdown
            ariaLabel="Coordinate System Type"
            style={{ width: 145 }}
            value={csType}
            options={CS_TYPE_OPTIONS}
            onChange={(v) => setCsType(v as "cartesian" | "cylindrical")}
          />
        </div>
        {csType === "cylindrical" && (
          <>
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
                      value={csOrigin[i]}
                      onChange={(e) => {
                        const next = [...csOrigin] as [string, string, string];
                        next[i] = e.target.value;
                        setCsOrigin(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
            <div className="field-stack">
              <span className="field-label">Axis</span>
              <div className="vec3-grid">
                {(["X", "Y", "Z"] as const).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.1"
                      value={csAxis[i]}
                      onChange={(e) => {
                        const next = [...csAxis] as [string, string, string];
                        next[i] = e.target.value;
                        setCsAxis(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
          </>
        )}
        <Button
          size="small"
          appearance="primary"
          style={{ width: "100%", marginTop: 4 }}
          disabled={busy}
          onClick={() =>
            props.onUpdateConfigSection({
              section: "coordinate_system",
              data: {
                type: csType,
                origin: [num(csOrigin[0], 0), num(csOrigin[1], 0), num(csOrigin[2], 0)],
                axis: [num(csAxis[0], 0), num(csAxis[1], 0), num(csAxis[2], 1)]
              }
            })
          }
        >
          Apply Coordinate System
        </Button>
      </div>
    );
  }

  if (selection.kind === "periodicity") {
    return (
      <div className="insp-card highlighted">
        <div className="insp-header">
          <span>Zone Periodicity</span>
        </div>
        <div className="field-row">
          <span className="field-label">Zone</span>
          <FluentDropdown
            ariaLabel="Periodicity Zone"
            style={{ width: 155 }}
            value={String(activePerZone)}
            options={zoneOptions}
            onChange={(v) => setPerZoneIdx(parseInt(v, 10) || 1)}
          />
        </div>
        <div className="field-row">
          <span className="field-label">Mode</span>
          <FluentDropdown
            ariaLabel="Periodicity Mode"
            style={{ width: 155 }}
            value={perType}
            options={PER_TYPE_OPTIONS}
            onChange={(v) => setPerType(v as "none" | "rotational" | "translational")}
          />
        </div>
        {perType === "rotational" && (
          <>
            <div className="field-row">
              <span className="field-label">Blades (n_blades)</span>
              <input
                className="cad-input"
                style={{ width: 96 }}
                type="number"
                min={1}
                value={perNBlades}
                onChange={(e) => setPerNBlades(e.target.value)}
              />
            </div>
            <div className="field-row">
              <span className="field-label">Window Periods</span>
              <input
                className="cad-input"
                style={{ width: 96 }}
                type="number"
                min={1}
                value={perWinPeriods}
                onChange={(e) => setPerWinPeriods(e.target.value)}
              />
            </div>
          </>
        )}
        {perType === "translational" && (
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
                    value={perPitch[i]}
                    onChange={(e) => {
                      const next = [...perPitch] as [string, string, string];
                      next[i] = e.target.value;
                      setPerPitch(next);
                    }}
                  />
                </div>
              ))}
            </div>
          </div>
        )}
        <Button
          size="small"
          appearance="primary"
          style={{ width: "100%", marginTop: 4 }}
          disabled={busy}
          onClick={() =>
            props.onUpdateConfigSection({
              section: "periodicity",
              zone_index: activePerZone,
              data:
                perType === "rotational"
                  ? {
                      type: "rotational",
                      n_blades: intNum(perNBlades, 1, 1),
                      window_periods: intNum(perWinPeriods, 1, 1)
                    }
                  : perType === "translational"
                    ? {
                        type: "translational",
                        pitch_vector: [num(perPitch[0], 0), num(perPitch[1], 1), num(perPitch[2], 0)],
                        window_periods: intNum(perWinPeriods, 1, 1)
                      }
                    : { type: "none" }
            })
          }
        >
          Apply Periodicity
        </Button>
      </div>
    );
  }

  if (selection.kind === "symmetry_planes") {
    const savePlanes = (nextList: SymmetryPlaneInfo[]) => {
      props.onUpdateConfigSection({
        section: "symmetry_planes",
        zone_index: activeSymZone,
        data: { planes: nextList }
      });
    };

    return (
      <div className="insp-card highlighted">
        <div className="insp-header">
          <span>Symmetry Planes</span>
        </div>
        <div className="field-row">
          <span className="field-label">Zone</span>
          <FluentDropdown
            ariaLabel="Symmetry Zone"
            style={{ width: 155 }}
            value={String(activeSymZone)}
            options={zoneOptions}
            onChange={(v) => setSymZoneIdx(parseInt(v, 10) || 1)}
          />
        </div>
        {symPlanes.map((sp, i) => (
          <div
            key={`${sp.name}-${i}`}
            style={{
              padding: "5px 6px",
              border: "1px solid var(--cad-border)",
              borderRadius: 4,
              marginBottom: 5,
              background: "var(--cad-bg-surface-alt)"
            }}
          >
            <div className="field-row" style={{ marginBottom: 2 }}>
              <span style={{ fontWeight: 600 }}>{sp.name}</span>
              <Button
                size="small"
                appearance="subtle"
                icon={<Delete16Regular />}
                aria-label="Delete symmetry plane"
                onClick={() => savePlanes(symPlanes.filter((_, idx) => idx !== i))}
              />
            </div>
            <div className="kv-grid">
              <span className="kv-k">Origin</span>
              <span className="kv-v">{sp.origin.map((v) => v.toFixed(3)).join(", ")}</span>
              <span className="kv-k">Normal</span>
              <span className="kv-v">{sp.normal.map((v) => v.toFixed(3)).join(", ")}</span>
              <span className="kv-k">Patches</span>
              <span className="kv-v">{sp.patches.join(", ") || "—"}</span>
            </div>
          </div>
        ))}

        <div className="insp-subtitle">Add Symmetry Plane</div>
        <div className="field-row">
          <span className="field-label">Name</span>
          <input
            className="cad-input"
            style={{ width: 155 }}
            value={newSymName}
            onChange={(e) => setNewSymName(e.target.value)}
          />
        </div>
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
        </div>
        <div className="field-stack">
          <span className="field-label">Normal</span>
          <div className="vec3-grid">
            {(["X", "Y", "Z"] as const).map((lbl, i) => (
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
        </div>
        <div className="field-stack">
          <span className="field-label">Patches (comma-separated)</span>
          <input
            className="cad-input"
            placeholder="sym_ymin, sym_ymax"
            value={newSymPatches}
            onChange={(e) => setNewSymPatches(e.target.value)}
          />
        </div>
        <Button
          size="small"
          appearance="primary"
          icon={<Add16Regular />}
          style={{ width: "100%" }}
          disabled={busy || !newSymName.trim()}
          onClick={() => {
            const pList = newSymPatches
              .split(",")
              .map((s) => s.trim())
              .filter(Boolean);
            savePlanes([
              ...symPlanes,
              {
                name: newSymName.trim(),
                origin: [num(newSymOrigin[0], 0), num(newSymOrigin[1], 0), num(newSymOrigin[2], 0)],
                normal: [num(newSymNormal[0], 0), num(newSymNormal[1], 1), num(newSymNormal[2], 0)],
                patches: pList
              }
            ]);
            setNewSymName(`sym_${symPlanes.length + 2}`);
          }}
        >
          Add &amp; Save Plane
        </Button>
      </div>
    );
  }

  if (selection.kind === "idwarp") {
    const ps: PostSmoothingInfo = iw.post_smoothing ?? DEFAULT_POST_SMOOTHING;
    const setPs = (patch: Partial<PostSmoothingInfo>) =>
      setIw({ ...iw, post_smoothing: { ...ps, ...patch } });
    const idwarpBody = (
      <>
        {!embedded && (
          <div className="insp-header">
            <span>IDWarp Parameters</span>
          </div>
        )}
        <div className="field-row">
          <span className="field-label">Rotation</span>
          <FluentDropdown
            ariaLabel="Rotation Extractor"
            style={{ width: 152 }}
            value={iw.rotation_extractor}
            options={ROTATION_EXTRACTOR_OPTIONS}
            onChange={(v) =>
              setIw({ ...iw, rotation_extractor: v as "procrustes" | "rodrigues" })
            }
          />
        </div>
        <div className="field-row">
          <span className="field-label">Pushup Mode</span>
          <FluentDropdown
            ariaLabel="Pushup Mode"
            style={{ width: 152 }}
            value={iw.pushup_mode}
            options={PUSHUP_MODE_OPTIONS}
            onChange={(v) =>
              setIw({ ...iw, pushup_mode: v as "area_weighted" | "unweighted" })
            }
          />
        </div>
        <div className="field-row">
          <span className="field-label">a / b Exponents</span>
          <div style={{ display: "flex", gap: 4, width: 152 }}>
            <input
              className="cad-input"
              type="number"
              step="0.5"
              value={iw.a_exp}
              onChange={(e) => setIw({ ...iw, a_exp: num(e.target.value, iw.a_exp) })}
            />
            <input
              className="cad-input"
              type="number"
              step="0.5"
              value={iw.b_exp}
              onChange={(e) => setIw({ ...iw, b_exp: num(e.target.value, iw.b_exp) })}
            />
          </div>
        </div>
        <div className="field-row">
          <span className="field-label">Alpha / Decay Factor</span>
          <div style={{ display: "flex", gap: 4, width: 152 }}>
            <input
              className="cad-input"
              type="number"
              step="0.05"
              value={iw.alpha}
              onChange={(e) => setIw({ ...iw, alpha: num(e.target.value, iw.alpha) })}
            />
            <input
              className="cad-input"
              type="number"
              step="0.1"
              value={iw.l_def_factor}
              onChange={(e) => setIw({ ...iw, l_def_factor: num(e.target.value, iw.l_def_factor) })}
            />
          </div>
        </div>
        <div className="field-row">
          <span className="field-label">Leaf Size / Chunks</span>
          <div style={{ display: "flex", gap: 4, width: 152 }}>
            <input
              className="cad-input"
              type="number"
              min={1}
              value={iw.leaf_size}
              onChange={(e) => setIw({ ...iw, leaf_size: intNum(e.target.value, iw.leaf_size, 1) })}
            />
            <input
              className="cad-input"
              type="number"
              min={1}
              value={iw.n_chunks}
              onChange={(e) => setIw({ ...iw, n_chunks: intNum(e.target.value, iw.n_chunks, 1) })}
            />
          </div>
        </div>
        <div className="field-row">
          <span className="field-label">Error Tolerance</span>
          <input
            className="cad-input"
            style={{ width: 152 }}
            type="number"
            step="0.01"
            value={iw.error_tol}
            onChange={(e) => setIw({ ...iw, error_tol: num(e.target.value, iw.error_tol) })}
          />
        </div>
        <Divider style={{ margin: "6px 0" }} />
        <div
          className="field-row"
          style={{ marginBottom: ps.enabled ? 6 : 2, alignItems: "center" }}
          title="Optional interior variational smoothing run on volume deformation and export."
        >
          <span className="field-label">Post-Smoothing</span>
          <Switch
            aria-label="Post-Smoothing"
            aria-expanded={ps.enabled}
            checked={ps.enabled}
            disabled={busy}
            onChange={(_, d) => setPs({ enabled: d.checked })}
          />
        </div>
        {!ps.enabled && (
          <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
            Optional interior volume smoothing on run and export (zero cost when off).
          </div>
        )}
        {ps.enabled && (
          <div className="mica-subform" role="region" aria-label="Post-Smoothing Options">
            <div className="field-row">
              <span className="field-label">Target Min SJ</span>
              <input
                className="cad-input"
                style={{ width: 136 }}
                type="number"
                min={0.01}
                max={0.99}
                step="0.01"
                aria-label="Target Min SJ"
                value={ps.target_scaled_jacobian}
                onChange={(e) => {
                  const v = num(e.target.value, ps.target_scaled_jacobian);
                  setPs({ target_scaled_jacobian: Math.max(1e-4, Math.min(0.99, v)) });
                }}
              />
            </div>
            <div className="field-row">
              <span className="field-label">BL Weight</span>
              <input
                className="cad-input"
                style={{ width: 136 }}
                type="number"
                min={0}
                step="0.5"
                aria-label="BL Weight"
                value={ps.bl_weight}
                onChange={(e) =>
                  setPs({ bl_weight: Math.max(0, num(e.target.value, ps.bl_weight)) })
                }
              />
            </div>
            <div className="field-row">
              <span className="field-label">Untangle Weight</span>
              <input
                className="cad-input"
                style={{ width: 136 }}
                type="number"
                min={0}
                step="10"
                aria-label="Untangle Weight"
                value={ps.untangle_weight}
                onChange={(e) =>
                  setPs({
                    untangle_weight: Math.max(0, num(e.target.value, ps.untangle_weight))
                  })
                }
              />
            </div>
            <div className="field-row">
              <span className="field-label">Gradient Tol</span>
              <input
                className="cad-input"
                style={{ width: 136 }}
                type="text"
                inputMode="decimal"
                aria-label="Gradient Tolerance"
                value={gradTolDraft}
                onChange={(e) => {
                  const raw = e.target.value;
                  setGradTolDraft(raw);
                  const parsed = parseFloat(raw);
                  if (Number.isFinite(parsed) && parsed > 0) {
                    setPs({ grad_tol: parsed });
                  }
                }}
                onBlur={() => {
                  const parsed = parseFloat(gradTolDraft);
                  if (Number.isFinite(parsed) && parsed > 0) {
                    setPs({ grad_tol: parsed });
                    setGradTolDraft(String(parsed));
                  } else {
                    setGradTolDraft(String(ps.grad_tol));
                  }
                }}
              />
            </div>
            <div className="field-row" style={{ marginBottom: 4 }}>
              <span className="field-label">Max Newton Iters</span>
              <input
                className="cad-input"
                style={{ width: 136 }}
                type="number"
                min={1}
                step={10}
                aria-label="Max Newton Iters"
                value={ps.max_newton_iter}
                onChange={(e) =>
                  setPs({ max_newton_iter: intNum(e.target.value, ps.max_newton_iter, 1) })
                }
              />
            </div>
            <div className="field-stack" style={{ marginTop: 6 }}>
              <span className="field-label">Wall Patches (optional)</span>
              <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                Leave all unchecked to infer wall patches automatically.
              </div>
              <div
                style={{
                  maxHeight: 132,
                  overflowY: "auto",
                  border: "1px solid var(--cad-border)",
                  borderRadius: 4,
                  padding: "4px 6px",
                  background: "var(--cad-bg-surface-alt)"
                }}
              >
                {app.zones.flatMap((z) =>
                  z.patches
                    .filter((p) => p.role !== "periodic" && p.role !== "internal")
                    .map((p) => {
                      const spec = `${z.name}:${p.name}`;
                      const cur = ps.wall_patches ?? [];
                      const checked = cur.includes(spec) || cur.includes(p.name);
                      return (
                        <Checkbox
                          key={`wp-${spec}`}
                          size="medium"
                          label={app.zones.length > 1 ? spec : p.name}
                          checked={checked}
                          onChange={(_, d) => {
                            const next = cur.filter((x) => x !== spec && x !== p.name);
                            if (d.checked) next.push(spec);
                            setPs({ wall_patches: next });
                          }}
                        />
                      );
                    })
                )}
              </div>
            </div>
          </div>
        )}
        <Button
          size="small"
          appearance="primary"
          className="fluent-cta-btn"
          style={{ width: "100%", marginTop: 4 }}
          disabled={busy}
          onClick={() =>
            props.onUpdateConfigSection({
              section: "idwarp",
              data: {
                rotation_extractor: iw.rotation_extractor,
                a_exp: iw.a_exp,
                b_exp: iw.b_exp,
                alpha: iw.alpha,
                l_def_factor: iw.l_def_factor,
                leaf_size: iw.leaf_size,
                error_tol: iw.error_tol,
                pushup_mode: iw.pushup_mode,
                n_chunks: iw.n_chunks,
                post_smoothing: {
                  enabled: ps.enabled,
                  target_scaled_jacobian: ps.target_scaled_jacobian,
                  bl_weight: ps.bl_weight,
                  untangle_weight: ps.untangle_weight,
                  grad_tol: ps.grad_tol,
                  max_newton_iter: ps.max_newton_iter,
                  wall_patches: ps.wall_patches ?? []
                }
              }
            })
          }
        >
          Apply IDWarp Settings
        </Button>
      </>
    );
    return embedded ? idwarpBody : <div className="insp-card highlighted">{idwarpBody}</div>;
  }

  if (selection.kind === "output") {
    return (
      <div className="insp-card highlighted">
        <div className="insp-header">
          <span>Output Configuration</span>
        </div>
        <div className="field-stack">
          <span className="field-label">Output Directory</span>
          <div className="path-row">
            <input className="cad-input" value={outDir} onChange={(e) => setOutDir(e.target.value)} />
            <Button
              size="small"
              appearance="secondary"
              icon={<FolderOpen16Regular />}
              onClick={() => void handleBrowseOutputDir()}
            >
              Browse...
            </Button>
          </div>
        </div>
        <div className="field-row">
          <span className="field-label">CGNS Export</span>
          <Switch checked={outCgns} onChange={(_, d) => setOutCgns(d.checked)} />
        </div>
        {outCgns && (
          <div className="field-row">
            <span className="field-label">CGNS File</span>
            <input
              className="cad-input"
              style={{ width: 155 }}
              value={outCgnsFile}
              onChange={(e) => setOutCgnsFile(e.target.value)}
            />
          </div>
        )}
        <div className="field-row">
          <span className="field-label">VTK Export</span>
          <Switch checked={outVtk} onChange={(_, d) => setOutVtk(d.checked)} />
        </div>
        {outVtk && (
          <div className="field-row" style={{ justifyContent: "flex-start", gap: 12 }}>
            <Checkbox
              label="Surface"
              checked={outVtkSurf}
              onChange={(_, d) => setOutVtkSurf(Boolean(d.checked))}
            />
            <Checkbox
              label="Volume"
              checked={outVtkVol}
              onChange={(_, d) => setOutVtkVol(Boolean(d.checked))}
            />
          </div>
        )}
        <Button
          size="small"
          appearance="primary"
          style={{ width: "100%", marginTop: 4 }}
          disabled={busy}
          onClick={() =>
            props.onUpdateConfigSection({
              section: "output",
              data: {
                directory: outDir,
                cgns_export: outCgns,
                cgns_filename: outCgnsFile,
                vtk_export: outVtk,
                vtk_surface: outVtkSurf,
                vtk_volume: outVtkVol
              }
            })
          }
        >
          Apply Output Settings
        </Button>
      </div>
    );
  }

  return null;
}
