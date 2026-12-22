import { useEffect, useState } from "react";
import { Button, Checkbox, Switch } from "@fluentui/react-components";
import { Add16Regular, Delete16Regular, FolderOpen16Regular } from "@fluentui/react-icons";
import { api } from "../api/client";
import type {
  AppStatePayload,
  IDWarpInfo,
  PeriodicityInfo,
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

const ENDWALL_METRIC_OPTIONS = [
  { value: "auto", label: "Auto" },
  { value: "conformal", label: "Conformal" },
  { value: "arc_length", label: "Arc-Length" }
];

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function intNum(raw: string, fallback: number, minVal = 1): number {
  const n = parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : Math.max(minVal, n);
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
  endwall_follow: null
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

    setIw(app.idwarp ? { ...app.idwarp } : DEFAULT_IDWARP);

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
    const ew = iw.endwall_follow;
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
        <div className="field-row">
          <span className="field-label">Endwall Follow (2D IDW)</span>
          <Switch
            checked={ew !== null && ew.mode === "idw_2d"}
            onChange={(_, d) =>
              setIw({
                ...iw,
                endwall_follow: d.checked
                  ? {
                      mode: "idw_2d",
                      metric: "auto",
                      local_rotation_2d: true,
                      alpha_2d: 0.25,
                      freeze_u_on_patches: [],
                      freeze_theta_on_patches: []
                    }
                  : null
              })
            }
          />
        </div>
        {ew && ew.mode === "idw_2d" && (
          <div style={{ paddingLeft: 8, borderLeft: "2px solid var(--cad-border)", marginBottom: 6 }}>
            <div className="field-row">
              <span className="field-label">Metric</span>
              <FluentDropdown
                ariaLabel="Endwall Metric"
                style={{ width: 132 }}
                value={ew.metric}
                options={ENDWALL_METRIC_OPTIONS}
                onChange={(v) =>
                  setIw({
                    ...iw,
                    endwall_follow: { ...ew, metric: v as "auto" | "conformal" | "arc_length" }
                  })
                }
              />
            </div>
            <div className="field-row">
              <span className="field-label">2D Alpha</span>
              <input
                className="cad-input"
                style={{ width: 132 }}
                type="number"
                step="0.05"
                value={ew.alpha_2d}
                onChange={(e) =>
                  setIw({ ...iw, endwall_follow: { ...ew, alpha_2d: num(e.target.value, ew.alpha_2d) } })
                }
              />
            </div>
            <Checkbox
              label="2D Local Rotation"
              checked={ew.local_rotation_2d}
              onChange={(_, d) =>
                setIw({ ...iw, endwall_follow: { ...ew, local_rotation_2d: Boolean(d.checked) } })
              }
            />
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
                ...(iw.endwall_follow ? { endwall_follow: iw.endwall_follow } : {})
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
