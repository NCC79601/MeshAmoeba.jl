import { useState } from "react";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  PickedSurfaceHit,
  SelectionItem,
  SliceSettings,
  Vec3
} from "../api/types";

export interface InspectorProps {
  app: AppStatePayload | null;
  liveConstraints: ConstraintTelemetry[];
  liveCpCoords: Vec3[];
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  slice: SliceSettings;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onCreateRefFromPick: (kind: "point" | "axis" | "plane", name: string) => void;
  onCreateDefaultFfd: () => void;
  onResetCps: () => void;
  onRunVolume: () => void;
  onSliceChange: (patch: Partial<SliceSettings>) => void;
  onFetchSlice: () => void;
  onOpenStress: () => void;
}

export function Inspector(props: InspectorProps) {
  const { app, liveConstraints, liveCpCoords, alpha, unitMode, selection, lastPick, slice } = props;
  const [rgName, setRgName] = useState("picked_ref");

  // Compute flat DV offsets matching alpha ordering.
  const dvOffsets: number[] = [];
  let cursor = 0;
  for (const dv of app?.design_variables ?? []) {
    dvOffsets.push(cursor);
    cursor += dv.n_params;
  }

  return (
    <aside className="side-panel right-panel">
      <div className="panel-header">
        <span>Inspector</span>
        <div className="segmented">
          <button
            className={unitMode === "dimensionless" ? "active" : ""}
            onClick={() => props.onUnitMode("dimensionless")}
          >
            α
          </button>
          <button
            className={unitMode === "dimensional" ? "active" : ""}
            onClick={() => props.onUnitMode("dimensional")}
          >
            Phys
          </button>
        </div>
      </div>

      <div className="panel-scroll">
        {!app ? (
          <div className="field-label" style={{ padding: 6 }}>
            Waiting for backend case state.
          </div>
        ) : (
          <>
            {/* Pick-to-Create RefGeom */}
            {lastPick && (
              <div className="insp-section">
                <div className="insp-title">
                  <span>Surface Pick ({lastPick.patchName})</span>
                </div>
                <div className="kv-grid" style={{ marginBottom: 6 }}>
                  <span className="kv-k">Point</span>
                  <span className="kv-v">{lastPick.point.map((v) => v.toFixed(4)).join(", ")}</span>
                  <span className="kv-k">Normal</span>
                  <span className="kv-v">{lastPick.normal.map((v) => v.toFixed(3)).join(", ")}</span>
                </div>
                <div className="field-row">
                  <input className="input" value={rgName} onChange={(e) => setRgName(e.target.value)} />
                </div>
                <div className="field-row" style={{ gap: 4 }}>
                  <button className="btn" onClick={() => props.onCreateRefFromPick("point", rgName)}>
                    + Point
                  </button>
                  <button className="btn" onClick={() => props.onCreateRefFromPick("axis", rgName)}>
                    + Axis
                  </button>
                  <button className="btn" onClick={() => props.onCreateRefFromPick("plane", rgName)}>
                    + Plane
                  </button>
                </div>
              </div>
            )}

            {/* Selected Control Point / FFD Actions */}
            {selection.kind === "cp" && app.ffd && (
              <div className="insp-section">
                <div className="insp-title">Control Point #{selection.index}</div>
                <div className="kv-grid">
                  <span className="kv-k">Base</span>
                  <span className="kv-v">
                    {(app.ffd.cp_coords0[selection.index - 1] ?? [0, 0, 0]).map((v) => v.toFixed(4)).join(", ")}
                  </span>
                  <span className="kv-k">Live</span>
                  <span className="kv-v">
                    {(liveCpCoords[selection.index - 1] ?? [0, 0, 0]).map((v) => v.toFixed(4)).join(", ")}
                  </span>
                </div>
              </div>
            )}

            <div className="insp-section">
              <div className="insp-title">
                <span>FFD Control</span>
                {app.ffd && <span className="badge-tiny">{app.ffd.n_cp.join("×")}</span>}
              </div>
              {!app.ffd ? (
                <button className="btn primary" style={{ width: "100%" }} onClick={props.onCreateDefaultFfd}>
                  Create Default Box FFD
                </button>
              ) : (
                <button className="btn" style={{ width: "100%" }} onClick={props.onResetCps}>
                  Reset Control Points
                </button>
              )}
            </div>

            {/* Design Variable Sliders */}
            <div className="insp-section">
              <div className="insp-title">
                <span>Design Variables</span>
                <span className="badge-tiny">{alpha.length}</span>
              </div>
              {app.design_variables.length === 0 ? (
                <div className="field-label">No design variables defined.</div>
              ) : (
                app.design_variables.map((dv, di) => {
                  const baseOff = dvOffsets[di];
                  const lo = dv.bounds ? dv.bounds[0] : -1.0;
                  const hi = dv.bounds ? dv.bounds[1] : 1.0;
                  return (
                    <div key={dv.name} style={{ marginBottom: 8 }}>
                      <div className="field-row" style={{ marginBottom: 2 }}>
                        <span style={{ fontWeight: 500 }}>{dv.name}</span>
                        <span className="badge-tiny">{dv.kind}</span>
                      </div>
                      {Array.from({ length: dv.n_params }).map((_, pi) => {
                        const idx = baseOff + pi;
                        const val = alpha[idx] ?? 0;
                        const displayVal = unitMode === "dimensional" ? val * dv.scale : val;
                        const formatted =
                          Math.abs(displayVal) < 1e-3 && displayVal !== 0
                            ? displayVal.toExponential(2)
                            : displayVal.toFixed(4);
                        const step = (hi - lo) / 200;
                        return (
                          <div key={idx} style={{ marginBottom: 4 }}>
                            <div className="field-row" style={{ marginBottom: 0 }}>
                              <span className="field-label mono">
                                {dv.n_params > 1 ? `[${pi + 1}]` : unitMode === "dimensional" ? "phys" : "α"}
                              </span>
                              <span className="mono">{formatted}</span>
                            </div>
                            <input
                              className="slider"
                              type="range"
                              min={lo}
                              max={hi}
                              step={step > 0 ? step : 0.01}
                              value={val}
                              onChange={(e) => {
                                const next = [...alpha];
                                next[idx] = parseFloat(e.target.value);
                                props.onAlphaChange(next);
                              }}
                            />
                          </div>
                        );
                      })}
                    </div>
                  );
                })
              )}
            </div>

            {/* Live Constraint Telemetry */}
            <div className="insp-section">
              <div className="insp-title">
                <span>Constraint Telemetry</span>
                <span className="badge-tiny">{liveConstraints.length}</span>
              </div>
              {liveConstraints.length === 0 ? (
                <div className="field-label">No constraints configured.</div>
              ) : (
                liveConstraints.map((c) => {
                  const v0 = c.values[0] ?? 0;
                  const v1 = c.values[1];
                  const isObs = c.type === "obstacle_containment";
                  const fillPct = isObs
                    ? Math.max(4, Math.min(100, (v0 + 0.25) * 200))
                    : Math.max(4, Math.min(100, Math.abs(v0) * 80));
                  return (
                    <div key={c.name} style={{ marginBottom: 8 }}>
                      <div className="field-row" style={{ marginBottom: 1 }}>
                        <span style={{ fontWeight: 500 }}>{c.name}</span>
                        <span className={`badge-tiny ${c.violated ? "err" : "ok"}`}>
                          {c.violated ? "VIOLATED" : "OK"}
                        </span>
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
                        {c.topologically_valid !== null && (
                          <>
                            <span className="kv-k">Parity</span>
                            <span className="kv-v" style={{ color: c.topologically_valid ? "var(--ok)" : "var(--err)" }}>
                              {c.topologically_valid ? "valid" : "INVALID"}
                            </span>
                          </>
                        )}
                      </div>
                      <div className="meter-bar">
                        <div
                          className="meter-fill"
                          style={{
                            width: `${fillPct}%`,
                            background: c.violated ? "var(--err)" : "var(--ok)"
                          }}
                        />
                      </div>
                    </div>
                  );
                })
              )}
            </div>

            {/* Volume IDWarp & Quality */}
            <div className="insp-section">
              <div className="insp-title">Volume IDWarp &amp; Quality</div>
              <div className="field-row" style={{ gap: 4 }}>
                <button className="btn primary" style={{ flex: 1 }} onClick={props.onRunVolume}>
                  Run Quality
                </button>
                <button className="btn" onClick={props.onOpenStress}>
                  Stress
                </button>
              </div>
              {app.last_quality &&
                app.last_quality.map((q) => (
                  <div key={q.zone_index} className="kv-grid" style={{ marginTop: 4 }}>
                    <span className="kv-k">{q.name} min SJ</span>
                    <span className="kv-v" style={{ color: q.n_inverted > 0 ? "var(--err)" : "var(--ok)" }}>
                      {q.min_scaled_jacobian.toFixed(4)}
                    </span>
                    <span className="kv-k">Inverted</span>
                    <span className="kv-v" style={{ color: q.n_inverted > 0 ? "var(--err)" : "var(--text)" }}>
                      {q.n_inverted}
                    </span>
                    <span className="kv-k">Min Angle</span>
                    <span className="kv-v">{q.min_angle_deg.toFixed(2)}°</span>
                  </div>
                ))}
            </div>

            {/* Volume Slice Controls */}
            <div className="insp-section">
              <div className="insp-title">
                <span>Volume Slice Heatmap</span>
                <input
                  type="checkbox"
                  checked={slice.enabled}
                  onChange={(e) => props.onSliceChange({ enabled: e.target.checked })}
                />
              </div>
              <div className="field-row">
                <span className="field-label">Axis</span>
                <select
                  className="select"
                  style={{ width: 70 }}
                  value={slice.axis}
                  onChange={(e) => props.onSliceChange({ axis: e.target.value as "x" | "y" | "z" })}
                >
                  <option value="x">X</option>
                  <option value="y">Y</option>
                  <option value="z">Z</option>
                </select>
              </div>
              <div className="field-row">
                <span className="field-label">Position</span>
                <input
                  className="input"
                  style={{ width: 96 }}
                  type="number"
                  step="0.01"
                  value={slice.position}
                  onChange={(e) => props.onSliceChange({ position: parseFloat(e.target.value) || 0 })}
                />
              </div>
              <button className="btn" style={{ width: "100%" }} onClick={props.onFetchSlice}>
                Compute Slice
              </button>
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
