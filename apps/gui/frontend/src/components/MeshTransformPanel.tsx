import { useEffect, useState } from "react";
import { Button, Checkbox, Switch } from "@fluentui/react-components";
import { ArrowResetRegular } from "@fluentui/react-icons";
import type { Vec3, ZoneInfo } from "../api/types";

export interface MeshTransformPanelProps {
  zones: ZoneInfo[];
  defaultZoneIndex?: number;
  busy?: boolean;
  onApplyTransform: (payload: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) => void;
}

type TransformTab = "translate" | "rotate" | "scale";

function parseFinite(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function MeshTransformPanel(props: MeshTransformPanelProps) {
  const { zones, defaultZoneIndex, busy } = props;
  const [tab, setTab] = useState<TransformTab>("translate");
  const [selectedZones, setSelectedZones] = useState<number[]>(() =>
    defaultZoneIndex ? [defaultZoneIndex] : zones.map((z) => z.zone_index)
  );

  // Translate state
  const [tx, setTx] = useState("0");
  const [ty, setTy] = useState("0");
  const [tz, setTz] = useState("0");

  // Rotate state
  const [ox, setOx] = useState("0");
  const [oy, setOy] = useState("0");
  const [oz, setOz] = useState("0");
  const [ax, setAx] = useState("0");
  const [ay, setAy] = useState("0");
  const [az, setAz] = useState("1");
  const [angleDeg, setAngleDeg] = useState("0");

  // Scale state
  const [uniformScale, setUniformScale] = useState(true);
  const [sx, setSx] = useState("1");
  const [sy, setSy] = useState("1");
  const [sz, setSz] = useState("1");
  const [validationError, setValidationError] = useState<string | null>(null);

  useEffect(() => {
    const validIds = new Set(zones.map((z) => z.zone_index));
    if (defaultZoneIndex !== undefined && validIds.has(defaultZoneIndex)) {
      setSelectedZones([defaultZoneIndex]);
      return;
    }
    setSelectedZones((prev) => {
      const kept = prev.filter((id) => validIds.has(id));
      return kept.length > 0 ? kept : zones.map((z) => z.zone_index);
    });
  }, [zones, defaultZoneIndex]);

  const toggleZone = (zi: number, checked: boolean) => {
    setSelectedZones((prev) => {
      if (checked) return prev.includes(zi) ? prev : [...prev, zi];
      return prev.filter((id) => id !== zi);
    });
  };

  const anyTransformed = zones.some((z) => selectedZones.includes(z.zone_index) && z.transformed);

  const handleApply = () => {
    if (selectedZones.length === 0) return;
    setValidationError(null);
    if (tab === "translate") {
      props.onApplyTransform({
        zone_indices: selectedZones,
        op: "translate",
        vector: [parseFinite(tx, 0), parseFinite(ty, 0), parseFinite(tz, 0)]
      });
    } else if (tab === "rotate") {
      const axisVec: Vec3 = [parseFinite(ax, 0), parseFinite(ay, 0), parseFinite(az, 1)];
      if (Math.hypot(axisVec[0], axisVec[1], axisVec[2]) <= 0) {
        setValidationError("Rotation axis must be a non-zero vector.");
        return;
      }
      props.onApplyTransform({
        zone_indices: selectedZones,
        op: "rotate",
        origin: [parseFinite(ox, 0), parseFinite(oy, 0), parseFinite(oz, 0)],
        axis: axisVec,
        angle_deg: parseFinite(angleDeg, 0)
      });
    } else {
      const fx = parseFloat(sx);
      const fy = uniformScale ? fx : parseFloat(sy);
      const fz = uniformScale ? fx : parseFloat(sz);
      if (!Number.isFinite(fx) || !Number.isFinite(fy) || !Number.isFinite(fz) || fx <= 0 || fy <= 0 || fz <= 0) {
        setValidationError("Scale factors must be finite and greater than 0.");
        return;
      }
      props.onApplyTransform({
        zone_indices: selectedZones,
        op: "scale",
        factors: [fx, fy, fz]
      });
    }
  };

  const handleReset = () => {
    if (selectedZones.length === 0) return;
    props.onApplyTransform({
      zone_indices: selectedZones,
      op: "reset"
    });
  };

  return (
    <div className="insp-card">
      <div className="insp-header">
        <span>Baseline Mesh Transform</span>
        {anyTransformed && <span className="status-badge warn">TRANSFORMED</span>}
      </div>

      {/* Zone selector */}
      <div className="field-stack" style={{ marginBottom: 8 }}>
        <div className="field-row" style={{ marginBottom: 2 }}>
          <span className="field-label">Target Zones</span>
          <Button
            size="small"
            appearance="transparent"
            style={{ minWidth: "auto", padding: "0 4px", height: 18, fontSize: 10 }}
            onClick={() => setSelectedZones(zones.map((z) => z.zone_index))}
          >
            All
          </Button>
        </div>
        <div style={{ display: "flex", flexDirection: "column", gap: 1 }}>
          {zones.map((z) => (
            <div key={z.zone_index} className="field-row" style={{ marginBottom: 0 }}>
              <Checkbox
                size="medium"
                label={z.name}
                checked={selectedZones.includes(z.zone_index)}
                onChange={(_, d) => toggleZone(z.zone_index, Boolean(d.checked))}
              />
              {z.transformed && <span className="status-badge warn">MOD</span>}
            </div>
          ))}
        </div>
      </div>

      {/* Mode segmented selector */}
      <div className="cad-segmented" style={{ width: "100%", marginBottom: 8 }}>
        {(["translate", "rotate", "scale"] as const).map((m) => (
          <button
            key={m}
            type="button"
            className={`cad-segmented-btn ${tab === m ? "active" : ""}`}
            style={{ flex: 1 }}
            onClick={() => {
              setValidationError(null);
              setTab(m);
            }}
          >
            {m === "translate" ? "Translate" : m === "rotate" ? "Rotate" : "Scale"}
          </button>
        ))}
      </div>

      {tab === "translate" && (
        <div className="field-stack">
          <span className="field-label">Translation Vector (dx, dy, dz)</span>
          <div className="vec3-grid">
            <div className="vec3-cell">
              <span className="vec3-axis">X</span>
              <input className="cad-input" type="number" step="0.01" value={tx} onChange={(e) => setTx(e.target.value)} />
            </div>
            <div className="vec3-cell">
              <span className="vec3-axis">Y</span>
              <input className="cad-input" type="number" step="0.01" value={ty} onChange={(e) => setTy(e.target.value)} />
            </div>
            <div className="vec3-cell">
              <span className="vec3-axis">Z</span>
              <input className="cad-input" type="number" step="0.01" value={tz} onChange={(e) => setTz(e.target.value)} />
            </div>
          </div>
        </div>
      )}

      {tab === "rotate" && (
        <>
          <div className="field-stack">
            <span className="field-label">Origin</span>
            <div className="vec3-grid">
              <div className="vec3-cell">
                <span className="vec3-axis">X</span>
                <input className="cad-input" type="number" step="0.01" value={ox} onChange={(e) => setOx(e.target.value)} />
              </div>
              <div className="vec3-cell">
                <span className="vec3-axis">Y</span>
                <input className="cad-input" type="number" step="0.01" value={oy} onChange={(e) => setOy(e.target.value)} />
              </div>
              <div className="vec3-cell">
                <span className="vec3-axis">Z</span>
                <input className="cad-input" type="number" step="0.01" value={oz} onChange={(e) => setOz(e.target.value)} />
              </div>
            </div>
          </div>
          <div className="field-stack">
            <div className="field-row" style={{ marginBottom: 0 }}>
              <span className="field-label">Axis</span>
              <div style={{ display: "flex", gap: 3 }}>
                <button type="button" className="cad-segmented-btn" onClick={() => { setAx("1"); setAy("0"); setAz("0"); }}>X</button>
                <button type="button" className="cad-segmented-btn" onClick={() => { setAx("0"); setAy("1"); setAz("0"); }}>Y</button>
                <button type="button" className="cad-segmented-btn" onClick={() => { setAx("0"); setAy("0"); setAz("1"); }}>Z</button>
              </div>
            </div>
            <div className="vec3-grid">
              <div className="vec3-cell">
                <span className="vec3-axis">X</span>
                <input className="cad-input" type="number" step="0.1" value={ax} onChange={(e) => setAx(e.target.value)} />
              </div>
              <div className="vec3-cell">
                <span className="vec3-axis">Y</span>
                <input className="cad-input" type="number" step="0.1" value={ay} onChange={(e) => setAy(e.target.value)} />
              </div>
              <div className="vec3-cell">
                <span className="vec3-axis">Z</span>
                <input className="cad-input" type="number" step="0.1" value={az} onChange={(e) => setAz(e.target.value)} />
              </div>
            </div>
          </div>
          <div className="field-row">
            <span className="field-label">Angle (deg)</span>
            <input
              className="cad-input"
              style={{ width: 96 }}
              type="number"
              step="1"
              value={angleDeg}
              onChange={(e) => setAngleDeg(e.target.value)}
            />
          </div>
        </>
      )}

      {tab === "scale" && (
        <>
          <div className="field-row">
            <span className="field-label">Uniform Scale</span>
            <Switch checked={uniformScale} onChange={(_, d) => setUniformScale(d.checked)} />
          </div>
          {uniformScale ? (
            <div className="field-row">
              <span className="field-label">Factor</span>
              <input
                className="cad-input"
                style={{ width: 96 }}
                type="number"
                step="0.05"
                min="0.0001"
                value={sx}
                onChange={(e) => setSx(e.target.value)}
              />
            </div>
          ) : (
            <div className="field-stack">
              <span className="field-label">Scale Factors (sx, sy, sz)</span>
              <div className="vec3-grid">
                <div className="vec3-cell">
                  <span className="vec3-axis">X</span>
                  <input className="cad-input" type="number" step="0.05" min="0.0001" value={sx} onChange={(e) => setSx(e.target.value)} />
                </div>
                <div className="vec3-cell">
                  <span className="vec3-axis">Y</span>
                  <input className="cad-input" type="number" step="0.05" min="0.0001" value={sy} onChange={(e) => setSy(e.target.value)} />
                </div>
                <div className="vec3-cell">
                  <span className="vec3-axis">Z</span>
                  <input className="cad-input" type="number" step="0.05" min="0.0001" value={sz} onChange={(e) => setSz(e.target.value)} />
                </div>
              </div>
            </div>
          )}
        </>
      )}

      {validationError && (
        <div className="hint-text" style={{ color: "var(--cad-err)", marginTop: 4 }}>
          {validationError}
        </div>
      )}

      <div className="field-row" style={{ marginTop: 8, marginBottom: 0 }}>
        <Button
          size="small"
          appearance="primary"
          style={{ flex: 1 }}
          disabled={busy || selectedZones.length === 0}
          onClick={handleApply}
        >
          Apply {tab === "translate" ? "Translate" : tab === "rotate" ? "Rotate" : "Scale"}
        </Button>
        <Button
          size="small"
          appearance="secondary"
          icon={<ArrowResetRegular fontSize={16} />}
          disabled={busy || selectedZones.length === 0}
          onClick={handleReset}
          title="Restore unmodified baseline coordinates"
        >
          Reset
        </Button>
      </div>
    </div>
  );
}
