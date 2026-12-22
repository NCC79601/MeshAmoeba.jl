import type { ReactNode } from "react";
import { Button, ToggleButton, Tooltip } from "@fluentui/react-components";
import {
  ArrowMoveRegular,
  Cube16Regular,
  Cursor16Regular,
  FullScreenMaximize16Regular,
  Grid16Regular,
  LayerRegular,
  Ruler16Regular,
  SplitHorizontal16Regular,
  Target16Regular
} from "@fluentui/react-icons";
import type { SurfaceRenderMode, ToolMode } from "../../api/types";
import { FluentDropdown } from "../FloatingMicaCard";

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
  onRenderModeChange?: (mode: SurfaceRenderMode) => void;
  onCycleRenderMode?: () => void;
  onToggleFfd?: () => void;
  onToggleSlice?: () => void;
  onFitView: () => void;
  rightSlot?: ReactNode;
}

const RENDER_OPTIONS = [
  { value: "surface", label: "Surface" },
  { value: "surface_edges", label: "Surface with Edges" },
  { value: "wireframe", label: "Wireframe" }
];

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
    <div className="editor-cmdbar">
      <div className="editor-cmdbar-group">
        <Tooltip content="Orbit camera" relationship="label" positioning="below">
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

        <Tooltip content="Select or box-select" relationship="label" positioning="below">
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
          <Tooltip content="Measure distance" relationship="label" positioning="below">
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
            icon={<ArrowMoveRegular fontSize={16} />}
            onClick={() => props.onToolMode("gizmo")}
          >
            Move Control Points
          </ToggleButton>
        )}

        <span className="menubar-divider" />

        <FluentDropdown
          ariaLabel="Surface Shading Mode"
          className="cmdbar-render-select"
          value={renderMode}
          options={RENDER_OPTIONS}
          onChange={(val) => {
            const nextMode = val as SurfaceRenderMode;
            if (props.onRenderModeChange) {
              props.onRenderModeChange(nextMode);
            } else {
              props.onCycleRenderMode?.();
            }
          }}
        />

        <Button
          size="small"
          appearance="subtle"
          icon={<FullScreenMaximize16Regular />}
          onClick={props.onFitView}
        >
          Fit View
        </Button>

        {showFfdToggle && props.onToggleFfd && (
          <ToggleButton
            size="small"
            appearance="subtle"
            icon={<Grid16Regular />}
            checked={showFfd}
            onClick={props.onToggleFfd}
          >
            Show FFD
          </ToggleButton>
        )}

        {showSliceToggle && props.onToggleSlice && (
          <Tooltip content="Volume slice overlay" relationship="label" positioning="below">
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
      </div>

      {props.rightSlot && <div className="editor-cmdbar-group">{props.rightSlot}</div>}
    </div>
  );
}
