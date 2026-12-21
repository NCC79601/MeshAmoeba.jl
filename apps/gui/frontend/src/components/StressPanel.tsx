import { useState } from "react";
import type { StressSample } from "../api/types";

export interface StressPanelProps {
  open: boolean;
  samples: StressSample[];
  running: boolean;
  onClose: () => void;
  onRun: (params: {
    n_samples: number;
    method: "lhs" | "random";
    scale: number;
    run_volume: boolean;
    seed: number;
  }) => void;
  onPreviewSample: (alpha: number[]) => void;
}

export function StressPanel(props: StressPanelProps) {
  const [nSamples, setNSamples] = useState(12);
  const [method, setMethod] = useState<"lhs" | "random">("lhs");
  const [scale, setScale] = useState(1.0);
  const [runVolume, setRunVolume] = useState(true);
  const [seed, setSeed] = useState(42);

  if (!props.open) return null;

  const samples = props.samples;
  const W = 320;
  const H = 190;
  const pad = 28;

  const sjs = samples.map((s) => s.min_sj);
  const cvals = samples.map((s) => s.max_constraint_val);
  const minX = sjs.length > 0 ? Math.min(-0.1, ...sjs) : -0.2;
  const maxX = sjs.length > 0 ? Math.max(1.0, ...sjs) : 1.0;
  const minY = cvals.length > 0 ? Math.min(-0.1, ...cvals) : -0.5;
  const maxY = cvals.length > 0 ? Math.max(0.1, ...cvals) : 0.5;

  const sx = (x: number) => pad + ((x - minX) / Math.max(1e-6, maxX - minX)) * (W - 2 * pad);
  const sy = (y: number) => H - pad - ((y - minY) / Math.max(1e-6, maxY - minY)) * (H - 2 * pad);
  const xZero = sx(0);
  const yZero = sy(0);

  return (
    <div className="modal-backdrop" onClick={props.onClose}>
      <div className="modal-card" onClick={(e) => e.stopPropagation()}>
        <div className="modal-header">
          <span>Perturbation Stress Test</span>
          <button className="icon-btn" onClick={props.onClose}>
            ×
          </button>
        </div>
        <div className="modal-body">
          <div style={{ display: "flex", gap: 8, flexWrap: "wrap", alignItems: "center", marginBottom: 12 }}>
            <label className="field-label">
              Samples
              <input
                className="input"
                style={{ width: 64, marginLeft: 4 }}
                type="number"
                min={1}
                max={200}
                value={nSamples}
                onChange={(e) => setNSamples(parseInt(e.target.value, 10) || 1)}
              />
            </label>
            <label className="field-label">
              Method
              <select
                className="select"
                style={{ width: 90, marginLeft: 4 }}
                value={method}
                onChange={(e) => setMethod(e.target.value as "lhs" | "random")}
              >
                <option value="lhs">LHS</option>
                <option value="random">Random</option>
              </select>
            </label>
            <label className="field-label">
              Scale
              <input
                className="input"
                style={{ width: 64, marginLeft: 4 }}
                type="number"
                step="0.1"
                value={scale}
                onChange={(e) => {
                  const v = parseFloat(e.target.value);
                  setScale(Number.isNaN(v) ? 1.0 : v);
                }}
              />
            </label>
            <label className="field-label">
              Seed
              <input
                className="input"
                style={{ width: 64, marginLeft: 4 }}
                type="number"
                value={seed}
                onChange={(e) => {
                  const v = parseInt(e.target.value, 10);
                  setSeed(Number.isNaN(v) ? 42 : v);
                }}
              />
            </label>
            <label className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 4 }}>
              <input type="checkbox" checked={runVolume} onChange={(e) => setRunVolume(e.target.checked)} />
              Volume IDWarp
            </label>
            <button
              className="btn primary"
              disabled={props.running}
              onClick={() => props.onRun({ n_samples: nSamples, method, scale, run_volume: runVolume, seed })}
            >
              {props.running ? "Running..." : "Run Sweep"}
            </button>
          </div>

          <div style={{ display: "flex", gap: 14, flexWrap: "wrap", alignItems: "flex-start" }}>
            <svg
              width={W}
              height={H}
              style={{ background: "var(--bg-viewport)", border: "1px solid var(--border)", borderRadius: 6 }}
            >
              {/* 2x2 feasibility quadrant reference lines */}
              <line x1={xZero} y1={pad} x2={xZero} y2={H - pad} stroke="#3a4454" strokeDasharray="3,3" />
              <line x1={pad} y1={yZero} x2={W - pad} y2={yZero} stroke="#3a4454" strokeDasharray="3,3" />
              <rect x={pad} y={pad} width={W - 2 * pad} height={H - 2 * pad} fill="none" stroke="#262d38" />
              {samples
                .filter((s) => Number.isFinite(s.min_sj) && Number.isFinite(s.max_constraint_val))
                .map((s) => (
                <circle
                  key={s.id}
                  cx={sx(s.min_sj)}
                  cy={sy(s.max_constraint_val)}
                  r={5}
                  fill={s.feasible ? "#10b981" : "#ef4444"}
                  stroke="#0f1217"
                  strokeWidth={1}
                  style={{ cursor: "pointer" }}
                  onClick={() => props.onPreviewSample(s.alpha)}
                >
                  <title>{`#${s.id}: min_sj=${s.min_sj.toFixed(4)}, max_c=${s.max_constraint_val.toExponential(2)}`}</title>
                </circle>
              ))}
              <text x={W / 2} y={H - 6} fill="#8b949e" fontSize="10" textAnchor="middle" fontFamily="monospace">
                min scaled Jacobian
              </text>
              <text
                x={10}
                y={H / 2}
                fill="#8b949e"
                fontSize="10"
                textAnchor="middle"
                fontFamily="monospace"
                transform={`rotate(-90 10 ${H / 2})`}
              >
                max constraint
              </text>
            </svg>

            <div style={{ flex: 1, minWidth: 260, maxHeight: 260, overflowY: "auto" }}>
              <table className="table">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>min SJ</th>
                    <th>Inv</th>
                    <th>max c</th>
                    <th>Status</th>
                  </tr>
                </thead>
                <tbody>
                  {samples.map((s) => (
                    <tr key={s.id} className="clickable" onClick={() => props.onPreviewSample(s.alpha)}>
                      <td>{s.id}</td>
                      <td>{s.min_sj.toFixed(4)}</td>
                      <td>{s.n_inverted}</td>
                      <td>{s.max_constraint_val.toExponential(2)}</td>
                      <td style={{ color: s.feasible ? "var(--ok)" : "var(--err)" }}>
                        {s.feasible ? "FEAS" : "FAIL"}
                      </td>
                    </tr>
                  ))}
                  {samples.length === 0 && (
                    <tr>
                      <td colSpan={5} style={{ textAlign: "center", color: "var(--text-muted)" }}>
                        Run sweep to populate feasibility samples.
                      </td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
