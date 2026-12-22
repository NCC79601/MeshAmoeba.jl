import { useState } from "react";
import {
  Button,
  Checkbox,
  Dialog,
  DialogActions,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle
} from "@fluentui/react-components";
import { Play16Filled } from "@fluentui/react-icons";
import type { StressSample } from "../api/types";
import { FluentDropdown } from "./FloatingMicaCard";

const METHOD_OPTIONS = [
  { value: "lhs", label: "LHS" },
  { value: "random", label: "Random" }
];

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

  const samples = props.samples;
  const W = 330;
  const H = 200;
  const pad = 30;

  const finiteSamples = samples.filter(
    (s) => Number.isFinite(s.min_sj) && Number.isFinite(s.max_constraint_val)
  );
  const sjs = finiteSamples.map((s) => s.min_sj);
  const cvals = finiteSamples.map((s) => s.max_constraint_val);
  const minX = sjs.length > 0 ? Math.min(-0.1, ...sjs) : -0.2;
  const maxX = sjs.length > 0 ? Math.max(1.0, ...sjs) : 1.0;
  const minY = cvals.length > 0 ? Math.min(-0.1, ...cvals) : -0.5;
  const maxY = cvals.length > 0 ? Math.max(0.1, ...cvals) : 0.5;

  const sx = (x: number) => {
    const val = pad + ((x - minX) / Math.max(1e-6, maxX - minX)) * (W - 2 * pad);
    return Number.isFinite(val) ? val : pad;
  };
  const sy = (y: number) => {
    const val = H - pad - ((y - minY) / Math.max(1e-6, maxY - minY)) * (H - 2 * pad);
    return Number.isFinite(val) ? val : H - pad;
  };
  const xZero = sx(0);
  const yZero = sy(0);

  return (
    <Dialog
      open={props.open}
      onOpenChange={(_, data) => {
        if (!data.open) props.onClose();
      }}
    >
      <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 780, width: "92vw" }}>
        <DialogBody>
          <DialogTitle>Perturbation Stress Test</DialogTitle>
          <DialogContent>
            <div
              style={{
                display: "flex",
                gap: 10,
                flexWrap: "wrap",
                alignItems: "center",
                marginBottom: 12,
                padding: "8px 10px",
                background: "var(--cad-bg-surface-alt)",
                border: "1px solid var(--cad-border)",
                borderRadius: 4
              }}
            >
              <label className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
                Samples
                <input
                  className="cad-input"
                  style={{ width: 60 }}
                  type="number"
                  min={1}
                  max={200}
                  value={nSamples}
                  onChange={(e) => {
                    const v = parseInt(e.target.value, 10);
                    setNSamples(Number.isNaN(v) ? 1 : Math.max(1, v));
                  }}
                />
              </label>

              <div className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
                <span>Method</span>
                <FluentDropdown
                  ariaLabel="Sampling Method"
                  style={{ width: 102 }}
                  value={method}
                  options={METHOD_OPTIONS}
                  onChange={(v) => setMethod(v as "lhs" | "random")}
                />
              </div>

              <label className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
                Scale
                <input
                  className="cad-input"
                  style={{ width: 64 }}
                  type="number"
                  step="0.1"
                  value={scale}
                  onChange={(e) => {
                    const v = parseFloat(e.target.value);
                    setScale(Number.isNaN(v) ? 1.0 : v);
                  }}
                />
              </label>

              <label className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
                Seed
                <input
                  className="cad-input"
                  style={{ width: 64 }}
                  type="number"
                  value={seed}
                  onChange={(e) => {
                    const v = parseInt(e.target.value, 10);
                    setSeed(Number.isNaN(v) ? 0 : v);
                  }}
                />
              </label>

              <Checkbox
                size="medium"
                label="Volume IDWarp"
                checked={runVolume}
                onChange={(_, d) => setRunVolume(Boolean(d.checked))}
              />

              <Button
                size="small"
                appearance="primary"
                icon={<Play16Filled />}
                disabled={props.running}
                onClick={() =>
                  props.onRun({
                    n_samples: nSamples,
                    method,
                    scale,
                    run_volume: runVolume,
                    seed
                  })
                }
              >
                {props.running ? "Running..." : "Run Sweep"}
              </Button>
            </div>

            <div style={{ display: "flex", gap: 14, flexWrap: "wrap", alignItems: "flex-start" }}>
              <svg
                width={W}
                height={H}
                style={{
                  background: "var(--cad-bg-viewport)",
                  border: "1px solid var(--cad-border)",
                  borderRadius: 4,
                  flexShrink: 0
                }}
              >
                <line
                  x1={xZero}
                  y1={pad}
                  x2={xZero}
                  y2={H - pad}
                  stroke="var(--cad-svg-grid)"
                  strokeDasharray="3,3"
                />
                <line
                  x1={pad}
                  y1={yZero}
                  x2={W - pad}
                  y2={yZero}
                  stroke="var(--cad-svg-grid)"
                  strokeDasharray="3,3"
                />
                <rect
                  x={pad}
                  y={pad}
                  width={W - 2 * pad}
                  height={H - 2 * pad}
                  fill="none"
                  stroke="var(--cad-border-strong)"
                />
                {finiteSamples.map((s) => {
                  const cx = sx(s.min_sj);
                  const cy = sy(s.max_constraint_val);
                  if (!Number.isFinite(cx) || !Number.isFinite(cy)) return null;
                  return (
                    <circle
                      key={s.id}
                      cx={cx}
                      cy={cy}
                      r={5}
                      fill={s.feasible ? "var(--cad-ok)" : "var(--cad-err)"}
                      stroke="var(--cad-bg-panel)"
                      strokeWidth={1.2}
                      style={{ cursor: "pointer" }}
                      onClick={() => props.onPreviewSample(s.alpha)}
                    >
                      <title>{`#${s.id}: min_sj=${s.min_sj.toFixed(4)}, max_c=${s.max_constraint_val.toExponential(2)}`}</title>
                    </circle>
                  );
                })}
                <text
                  x={W / 2}
                  y={H - 8}
                  fill="var(--cad-text-muted)"
                  fontSize="10"
                  textAnchor="middle"
                  fontFamily="var(--cad-font-sans)"
                >
                  min scaled Jacobian
                </text>
                <text
                  x={11}
                  y={H / 2}
                  fill="var(--cad-text-muted)"
                  fontSize="10"
                  textAnchor="middle"
                  fontFamily="var(--cad-font-sans)"
                  transform={`rotate(-90 11 ${H / 2})`}
                >
                  max constraint
                </text>
              </svg>

              <div
                style={{
                  flex: 1,
                  minWidth: 260,
                  maxHeight: 240,
                  overflowY: "auto",
                  border: "1px solid var(--cad-border)",
                  borderRadius: 4
                }}
              >
                <table className="cad-table">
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
                      <tr
                        key={s.id}
                        className="clickable"
                        onClick={() => props.onPreviewSample(s.alpha)}
                      >
                        <td>{s.id}</td>
                        <td>{Number.isFinite(s.min_sj) ? s.min_sj.toFixed(4) : "NaN"}</td>
                        <td>{s.n_inverted}</td>
                        <td>
                          {Number.isFinite(s.max_constraint_val)
                            ? s.max_constraint_val.toExponential(2)
                            : "NaN"}
                        </td>
                        <td style={{ color: s.feasible ? "var(--cad-ok)" : "var(--cad-err)", fontWeight: 600 }}>
                          {s.feasible ? "FEAS" : "FAIL"}
                        </td>
                      </tr>
                    ))}
                    {samples.length === 0 && (
                      <tr>
                        <td colSpan={5} style={{ textAlign: "center", color: "var(--cad-text-muted)", padding: 14 }}>
                          Run sweep to populate feasibility samples.
                        </td>
                      </tr>
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          </DialogContent>
          <DialogActions>
            <Button size="small" appearance="secondary" onClick={props.onClose}>
              Close
            </Button>
          </DialogActions>
        </DialogBody>
      </DialogSurface>
    </Dialog>
  );
}
