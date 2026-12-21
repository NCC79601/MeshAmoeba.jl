import type { ReactNode } from "react";
import { Button, ToggleButton, Tooltip } from "@fluentui/react-components";
import {
  BorderAll16Regular,
  Cursor16Regular,
  Cube16Regular,
  FullScreenMaximize16Regular,
  LayerRegular,
  Ruler16Regular,
  SplitHorizontal16Regular,
  Target16Regular
} from "@fluentui/react-icons";
import type { SurfaceRenderMode, ToolMode } from "../../api/types";

export interface ViewportCommandBarProps {
  toolMode: ToolMode;
  renderMode: SurfaceRenderMode;
  showPickTools?: boolean;
  showMeasureTool?: boolean;
  showGizmoTool?: boolean;
  showFfdToggle?: boolean;
  showFfd?: boolean;
  showSliceToggle?: boolean;
  sliceEnabled?: boolean;
  onToolMode: (mode: ToolMode) => void;
  onCycleRenderMode: () => void;
  onToggleFfd?: () => void;
  onToggleSlice?: () => void;
  onFitView: () => void;
  rightSlot?: ReactNode;
}

const RENDER_LABELS: Record<SurfaceRenderMode, string> = {
  surface: "Surface",
  surface_edges: "Surface with Edges",
  wireframe: "Wireframe"
};

export function ViewportCommandBar(props: ViewportCommandBarProps) {
  const {
    toolMode,
    renderMode,
    showPickTools = false,
    showMeasureTool = true,
    showGizmoTool = false,
    showFfdToggle = false,
    showFfd = true,
    showSliceToggle = false,
    sliceEnabled = false
  } = props;

  return (
    <div className="editor-cmdbar mica-surface">
      <div className="editor-cmdbar-group">
        <Tooltip content="Orbit and pan camera (Left drag: rotate, Right drag: pan)" relationship="label">
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={toolMode === "orbit"}
            icon={<Cube16Regular />}
            onClick={() => props.onToolMode("orbit")}
          >
            Orbit
          </ToggleButton>
        </Tooltip>

        <Tooltip content="Select surface patches in 3D" relationship="label">
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={toolMode === "select"}
            icon={<Cursor16Regular />}
            onClick={() => props.onToolMode("select")}
          >
            Select
          </ToggleButton>
        </Tooltip>

        {showPickTools && (
          <>
            <ToggleButton
              size="small"
              appearance="subtle"
              checked={toolMode === "pick_point"}
              icon={<Target16Regular />}
              onClick={() => props.onToolMode("pick_point")}
            >
              Pick Point
            </ToggleButton>
            <ToggleButton
              size="small"
              appearance="subtle"
              checked={toolMode === "pick_face"}
              icon={<LayerRegular fontSize={16} />}
              onClick={() => props.onToolMode("pick_face")}
            >
              Pick Face
            </ToggleButton>
          </>
        )}

        {showMeasureTool && (
          <Tooltip content="Click two surface points to measure distance" relationship="label">
            <ToggleButton
              size="small"
              appearance="subtle"
              checked={toolMode === "measure"}
              icon={<Ruler16Regular />}
              onClick={() => props.onToolMode("measure")}
            >
              Measure
            </ToggleButton>
          </Tooltip>
        )}

        {showGizmoTool && (
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={toolMode === "gizmo"}
            onClick={() => props.onToolMode("gizmo")}
          >
            Control Points
          </ToggleButton>
        )}

        <span className="menubar-divider" />

        <Tooltip content="Cycle shading: Surface → Surface with Edges → Wireframe" relationship="label">
          <Button
            size="small"
            appearance={renderMode === "surface_edges" ? "secondary" : "subtle"}
            icon={<BorderAll16Regular />}
            onClick={props.onCycleRenderMode}
          >
            {RENDER_LABELS[renderMode]}
          </Button>
        </Tooltip>

        {showFfdToggle && props.onToggleFfd && (
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={showFfd}
            onClick={props.onToggleFfd}
          >
            Show FFD
          </ToggleButton>
        )}

        {showSliceToggle && props.onToggleSlice && (
          <Tooltip content="Toggle volume slice heatmap overlay" relationship="label">
            <ToggleButton
              size="small"
              appearance="subtle"
              icon={<SplitHorizontal16Regular />}
              checked={sliceEnabled}
              onClick={props.onToggleSlice}
            >
              Slice
            </ToggleButton>
          </Tooltip>
        )}

        <Button
          size="small"
          appearance="subtle"
          icon={<FullScreenMaximize16Regular />}
          onClick={props.onFitView}
        >
          Fit View
        </Button>
      </div>

      {props.rightSlot && <div className="editor-cmdbar-group">{props.rightSlot}</div>}
    </div>
  );
}
