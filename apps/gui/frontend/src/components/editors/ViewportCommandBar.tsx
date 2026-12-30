import type { ReactNode } from "react";
import { Button, ToggleButton, Tooltip } from "@fluentui/react-components";
import {
  ArrowMoveRegular,
  Cube16Regular,
  Cursor16Regular,
  FullScreenMaximize16Regular,
  Globe16Regular,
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
  compact?: boolean;
  showPickTools?: boolean;
  showMeasureTool?: boolean;
  showGizmoTool?: boolean;
  showGizmoFrameToggle?: boolean;
  selectionBoxMode?: "aabb" | "local";
  onSelectionBoxModeChange?: (mode: "aabb" | "local") => void;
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
    compact = false,
    showPickTools = false,
    showMeasureTool = true,
    showGizmoTool = false,
    showGizmoFrameToggle = false,
    selectionBoxMode = "aabb",
    onSelectionBoxModeChange,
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
            aria-label="Orbit"
            checked={toolMode === "orbit"}
            icon={<Cube16Regular />}
            onClick={() => props.onToolMode("orbit")}
          >
            {compact ? null : "Orbit"}
          </ToggleButton>
        </Tooltip>

        <Tooltip content="Select or box-select" relationship="label" positioning="below">
          <ToggleButton
            size="small"
            appearance="subtle"
            aria-label="Select"
            checked={toolMode === "select"}
            icon={<Cursor16Regular />}
            onClick={() => props.onToolMode("select")}
          >
            {compact ? null : "Select"}
          </ToggleButton>
        </Tooltip>

        {showPickTools && (
          <>
            <Tooltip content="Pick Point" relationship="label" positioning="below">
              <ToggleButton
                size="small"
                appearance="subtle"
                aria-label="Pick Point"
                checked={toolMode === "pick_point"}
                icon={<Target16Regular />}
                onClick={() => props.onToolMode("pick_point")}
              >
                {compact ? null : "Pick Point"}
              </ToggleButton>
            </Tooltip>
            <Tooltip content="Pick Face" relationship="label" positioning="below">
              <ToggleButton
                size="small"
                appearance="subtle"
                aria-label="Pick Face"
                checked={toolMode === "pick_face"}
                icon={<LayerRegular fontSize={16} />}
                onClick={() => props.onToolMode("pick_face")}
              >
                {compact ? null : "Pick Face"}
              </ToggleButton>
            </Tooltip>
          </>
        )}

        {showMeasureTool && (
          <Tooltip content="Measure distance" relationship="label" positioning="below">
            <ToggleButton
              size="small"
              appearance="subtle"
              aria-label="Measure"
              checked={toolMode === "measure"}
              icon={<Ruler16Regular />}
              onClick={() => props.onToolMode("measure")}
            >
              {compact ? null : "Measure"}
            </ToggleButton>
          </Tooltip>
        )}

        {showGizmoTool && (
          <Tooltip content="Move Control Points" relationship="label" positioning="below">
            <ToggleButton
              size="small"
              appearance="subtle"
              aria-label="Move Control Points"
              checked={toolMode === "gizmo"}
              icon={<ArrowMoveRegular fontSize={16} />}
              onClick={() => props.onToolMode("gizmo")}
            >
              {compact ? "CPs" : "Move Control Points"}
            </ToggleButton>
          </Tooltip>
        )}

        {showGizmoTool && showGizmoFrameToggle && onSelectionBoxModeChange && (
          <Tooltip
            content={
              selectionBoxMode === "local"
                ? "Gizmo Frame: Local (follows FFD lattice). Click to lock to World X/Y/Z."
                : "Gizmo Frame: World (fixed X/Y/Z). Click to align with local FFD lattice."
            }
            relationship="label"
            positioning="below"
          >
            <ToggleButton
              size="small"
              appearance="subtle"
              aria-label="Gizmo Frame"
              checked={selectionBoxMode === "local"}
              icon={selectionBoxMode === "local" ? <Cube16Regular /> : <Globe16Regular />}
              onClick={() =>
                onSelectionBoxModeChange(selectionBoxMode === "local" ? "aabb" : "local")
              }
            >
              {selectionBoxMode === "local" ? "Local" : "World"}
            </ToggleButton>
          </Tooltip>
        )}

        <span className="menubar-divider" />

        <FluentDropdown
          ariaLabel="Surface Shading Mode"
          className="cmdbar-render-select"
          style={compact ? { width: 104 } : undefined}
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

        <Tooltip content="Fit Visible (F)" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Fit Visible"
            icon={<FullScreenMaximize16Regular />}
            onClick={() =>
              window.dispatchEvent(
                new CustomEvent("mesh-amoeba-viewport-cmd", { detail: { type: "fit_visible" } })
              )
            }
          >
            {compact ? null : "Fit Visible"}
          </Button>
        </Tooltip>

        {showFfdToggle && props.onToggleFfd && (
          <Tooltip content="Toggle FFD visibility" relationship="label" positioning="below">
            <ToggleButton
              size="small"
              appearance="subtle"
              aria-label="Show FFD"
              icon={<Grid16Regular />}
              checked={showFfd}
              onClick={props.onToggleFfd}
            >
              {compact ? "FFD" : "Show FFD"}
            </ToggleButton>
          </Tooltip>
        )}

        {showSliceToggle && props.onToggleSlice && (
          <Tooltip content="Volume slice overlay" relationship="label" positioning="below">
            <ToggleButton
              size="small"
              appearance="subtle"
              aria-label="Slice"
              icon={<SplitHorizontal16Regular />}
              checked={sliceEnabled}
              onClick={props.onToggleSlice}
            >
              {compact ? null : "Slice"}
            </ToggleButton>
          </Tooltip>
        )}
      </div>

      {props.rightSlot && <div className="editor-cmdbar-group">{props.rightSlot}</div>}
    </div>
  );
}
