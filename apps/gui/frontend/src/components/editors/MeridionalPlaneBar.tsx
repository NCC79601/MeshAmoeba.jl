import { Button, Input, Tooltip } from "@fluentui/react-components";
import { AlignCenterHorizontal16Regular } from "@fluentui/react-icons";

export interface MeridionalPlaneBarProps {
  thetaDeg: number;
  midPitchDeg?: number | null;
  onThetaChange: (thetaDeg: number) => void;
  onAlignView: () => void;
}

export function MeridionalPlaneBar({
  thetaDeg,
  midPitchDeg = null,
  onThetaChange,
  onAlignView
}: MeridionalPlaneBarProps) {
  const normDeg = (((thetaDeg % 360) + 360) % 360);
  const isPreset = (target: number) => Math.abs(normDeg - target) < 0.5;
  const roundedMid =
    midPitchDeg !== null && Number.isFinite(midPitchDeg)
      ? Math.round((((midPitchDeg % 360) + 360) % 360) * 10) / 10
      : null;

  return (
    <div
      className="acrylic-popover meridional-plane-bar"
      role="region"
      aria-label="Meridional Half-Plane Controls"
      style={{
        position: "absolute",
        bottom: 14,
        left: "50%",
        transform: "translateX(-50%)",
        zIndex: 11,
        display: "flex",
        alignItems: "center",
        gap: 6,
        padding: "5px 10px",
        borderRadius: 8,
        fontSize: 12,
        whiteSpace: "nowrap"
      }}
    >
      <span style={{ fontWeight: 600, opacity: 0.8 }}>θ Plane</span>
      <Button
        size="small"
        appearance={isPreset(0) ? "primary" : "subtle"}
        onClick={() => onThetaChange(0)}
      >
        XOZ 0°
      </Button>
      <Button
        size="small"
        appearance={isPreset(90) ? "primary" : "subtle"}
        onClick={() => onThetaChange(90)}
      >
        YOZ 90°
      </Button>
      {roundedMid !== null && (
        <Button
          size="small"
          appearance={isPreset(roundedMid) ? "primary" : "subtle"}
          onClick={() => onThetaChange(roundedMid)}
        >
          Mid {roundedMid.toFixed(0)}°
        </Button>
      )}
      <input
        type="range"
        min={0}
        max={360}
        step={1}
        value={Math.round(normDeg)}
        aria-label="Meridional plane angle"
        style={{ width: 92 }}
        onChange={(e) => onThetaChange(Number(e.target.value))}
      />
      <Input
        size="small"
        type="number"
        min={0}
        max={360}
        step={1}
        style={{ width: 64 }}
        value={String(Math.round(normDeg * 10) / 10)}
        onChange={(_, d) => {
          const n = parseFloat(d.value);
          if (Number.isFinite(n)) onThetaChange((((n % 360) + 360) % 360));
        }}
      />
      <span style={{ opacity: 0.7 }}>°</span>
      <Tooltip content="Align camera orthogonally to this meridional plane" relationship="label">
        <Button
          size="small"
          appearance="secondary"
          icon={<AlignCenterHorizontal16Regular />}
          onClick={onAlignView}
        >
          Align View
        </Button>
      </Tooltip>
    </div>
  );
}
