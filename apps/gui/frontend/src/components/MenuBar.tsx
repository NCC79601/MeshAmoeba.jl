import { useEffect, useState } from "react";
import {
  Button,
  Menu,
  MenuDivider,
  MenuItem,
  MenuList,
  MenuPopover,
  MenuTrigger,
  Tooltip
} from "@fluentui/react-components";
import {
  ArrowExport16Regular,
  ArrowRedo16Regular,
  ArrowUndo16Regular,
  Checkmark16Regular,
  Document16Regular,
  FolderOpen16Regular,
  Play16Regular,
  Record16Regular,
  RecordStop16Regular,
  Save16Regular,
  WeatherMoon16Regular,
  WeatherSunny16Regular
} from "@fluentui/react-icons";
import type { ProjectionMode, SurfaceColorMode, ThemeMode } from "../api/types";

export interface MenuBarProps {
  hasConfig: boolean;
  canUndo: boolean;
  canRedo: boolean;
  theme: ThemeMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode: SurfaceColorMode;
  isRecording?: boolean;
  recordedStepsCount?: number;
  onNewBlankWorkflow: () => void;
  onOpenConfig: () => void;
  onSaveConfig: () => void;
  onSaveConfigAs: () => void;
  onSaveState?: () => void;
  onLoadState?: () => void;
  onExport: () => void;
  onUndo: () => void;
  onRedo: () => void;
  onSetProjectionMode: (mode: ProjectionMode) => void;
  onToggleShowGrid: () => void;
  onToggleShowAxes: () => void;
  onToggleShowFeatureEdges?: () => void;
  onSetSurfaceColorMode: (mode: SurfaceColorMode) => void;
  onStartRecording?: () => void;
  onStopAndSaveScript?: () => void;
  onLoadReplayScript?: () => void;
  onToggleTheme: () => void;
}

const CHECK_PLACEHOLDER = <span style={{ display: "inline-block", width: 16 }} />;

export function MenuBar(props: MenuBarProps) {
  const [navInputMode, setNavInputMode] = useState<"mouse" | "trackpad">(() => {
    try {
      const saved = window.localStorage.getItem("mesh_amoeba_nav_input");
      if (saved === "mouse" || saved === "trackpad") return saved;
    } catch {
      // ignore storage errors
    }
    return "mouse";
  });
  const [gridPlane, setGridPlane] = useState<"xy" | "xz" | "yz" | "off">(() => {
    try {
      const saved = window.localStorage.getItem("mesh_amoeba_grid_plane");
      if (saved === "xy" || saved === "xz" || saved === "yz" || saved === "off") return saved;
    } catch {
      // ignore storage errors
    }
    return "xz";
  });

  useEffect(() => {
    const onViewportCmd = (ev: Event) => {
      const detail = (ev as CustomEvent<{ type?: string; mode?: string; plane?: string }>).detail;
      if (!detail) return;
      if (
        detail.type === "set_nav_input" &&
        (detail.mode === "mouse" || detail.mode === "trackpad")
      ) {
        setNavInputMode(detail.mode);
      } else if (
        detail.type === "set_grid_plane" &&
        (detail.plane === "xy" ||
          detail.plane === "xz" ||
          detail.plane === "yz" ||
          detail.plane === "off")
      ) {
        setGridPlane(detail.plane);
      }
    };
    window.addEventListener("mesh-amoeba-viewport-cmd", onViewportCmd);
    return () => window.removeEventListener("mesh-amoeba-viewport-cmd", onViewportCmd);
  }, []);

  return (
    <header className="menubar">
      <div className="menu-left">
        <div className="brand-mark" title="MeshAmoeba Workbench">
          <span className="brand-glyph" />
          <span className="brand-name">MeshAmoeba</span>
        </div>

        {/* File Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              File
            </Button>
          </MenuTrigger>
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem icon={<Document16Regular />} onClick={props.onNewBlankWorkflow}>
                New Blank Workflow
              </MenuItem>
              <MenuItem icon={<FolderOpen16Regular />} onClick={props.onOpenConfig}>
                Open YAML...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Save16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onSaveConfig}
              >
                Save YAML
              </MenuItem>
              <MenuItem
                icon={<Save16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onSaveConfigAs}
              >
                Save YAML As...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Save16Regular />}
                disabled={!props.hasConfig}
                onClick={() => props.onSaveState?.()}
              >
                Save State...
              </MenuItem>
              <MenuItem
                icon={<FolderOpen16Regular />}
                disabled={!props.hasConfig}
                onClick={() => props.onLoadState?.()}
              >
                Load State...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<ArrowExport16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onExport}
              >
                Export Deformed Mesh...
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Edit Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Edit
            </Button>
          </MenuTrigger>
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem
                icon={<ArrowUndo16Regular />}
                disabled={!props.canUndo}
                secondaryContent="Ctrl+Z"
                onClick={props.onUndo}
              >
                Undo
              </MenuItem>
              <MenuItem
                icon={<ArrowRedo16Regular />}
                disabled={!props.canRedo}
                secondaryContent="Ctrl+Shift+Z"
                onClick={props.onRedo}
              >
                Redo
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* View Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              View
            </Button>
          </MenuTrigger>
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem
                icon={
                  props.projectionMode === "perspective" ? <Checkmark16Regular /> : CHECK_PLACEHOLDER
                }
                onClick={() => props.onSetProjectionMode("perspective")}
              >
                Perspective Projection
              </MenuItem>
              <MenuItem
                icon={
                  props.projectionMode === "orthographic" ? <Checkmark16Regular /> : CHECK_PLACEHOLDER
                }
                onClick={() => props.onSetProjectionMode("orthographic")}
              >
                Orthographic Projection
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={props.showGrid ? <Checkmark16Regular /> : CHECK_PLACEHOLDER}
                onClick={props.onToggleShowGrid}
              >
                Show Reference Grid
              </MenuItem>
              <Menu>
                <MenuTrigger disableButtonEnhancement>
                  <MenuItem icon={CHECK_PLACEHOLDER}>Reference Grid Plane</MenuItem>
                </MenuTrigger>
                <MenuPopover className="acrylic-popover">
                  <MenuList>
                    {(["xy", "xz", "yz", "off"] as const).map((gp) => (
                      <MenuItem
                        key={gp}
                        icon={gridPlane === gp ? <Checkmark16Regular /> : CHECK_PLACEHOLDER}
                        onClick={() =>
                          window.dispatchEvent(
                            new CustomEvent("mesh-amoeba-viewport-cmd", {
                              detail: { type: "set_grid_plane", plane: gp }
                            })
                          )
                        }
                      >
                        {gp === "xy"
                          ? "XY Plane (+Z up)"
                          : gp === "xz"
                            ? "XZ Plane (+Y up)"
                            : gp === "yz"
                              ? "YZ Plane (+X up)"
                              : "Off"}
                      </MenuItem>
                    ))}
                  </MenuList>
                </MenuPopover>
              </Menu>
              <Menu>
                <MenuTrigger disableButtonEnhancement>
                  <MenuItem icon={CHECK_PLACEHOLDER}>Navigation Input</MenuItem>
                </MenuTrigger>
                <MenuPopover className="acrylic-popover">
                  <MenuList>
                    {(["mouse", "trackpad"] as const).map((mode) => (
                      <MenuItem
                        key={mode}
                        icon={navInputMode === mode ? <Checkmark16Regular /> : CHECK_PLACEHOLDER}
                        onClick={() =>
                          window.dispatchEvent(
                            new CustomEvent("mesh-amoeba-viewport-cmd", {
                              detail: { type: "set_nav_input", mode }
                            })
                          )
                        }
                      >
                        {mode === "mouse"
                          ? "Mouse (Wheel: Zoom)"
                          : "Trackpad (2-Finger: Pan, Pinch: Zoom)"}
                      </MenuItem>
                    ))}
                  </MenuList>
                </MenuPopover>
              </Menu>
              <MenuItem
                icon={props.showAxes ? <Checkmark16Regular /> : CHECK_PLACEHOLDER}
                onClick={props.onToggleShowAxes}
              >
                Show Coordinate Axes
              </MenuItem>
              <MenuItem
                icon={(props.showFeatureEdges ?? true) ? <Checkmark16Regular /> : CHECK_PLACEHOLDER}
                onClick={() => props.onToggleShowFeatureEdges?.()}
              >
                Show Feature Edges
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={
                  props.surfaceColorMode === "role" ? <Checkmark16Regular /> : CHECK_PLACEHOLDER
                }
                onClick={() => props.onSetSurfaceColorMode("role")}
              >
                Color by Boundary Role
              </MenuItem>
              <MenuItem
                icon={
                  props.surfaceColorMode === "patch" ? <Checkmark16Regular /> : CHECK_PLACEHOLDER
                }
                onClick={() => props.onSetSurfaceColorMode("patch")}
              >
                Color by Patch
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Script Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Script
            </Button>
          </MenuTrigger>
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem
                icon={<Record16Regular />}
                disabled={Boolean(props.isRecording)}
                onClick={() => props.onStartRecording?.()}
              >
                Start Recording
              </MenuItem>
              <MenuItem
                icon={<RecordStop16Regular />}
                disabled={!props.isRecording}
                onClick={() => props.onStopAndSaveScript?.()}
              >
                Stop &amp; Save Script (.js)...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Play16Regular />}
                onClick={() => props.onLoadReplayScript?.()}
              >
                Load &amp; Replay Script (.js)...
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        <span className="menubar-divider" />

        <Tooltip content="Undo" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="subtle"
            className="menu-icon-btn"
            aria-label="Undo"
            disabled={!props.canUndo}
            icon={<ArrowUndo16Regular />}
            onClick={props.onUndo}
          />
        </Tooltip>

        <Tooltip content="Redo" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="subtle"
            className="menu-icon-btn"
            aria-label="Redo"
            disabled={!props.canRedo}
            icon={<ArrowRedo16Regular />}
            onClick={props.onRedo}
          />
        </Tooltip>
      </div>

      <div className="menu-right">
        {props.isRecording && (
          <Tooltip content="Stop and save recorded journal script" relationship="label" positioning="below">
            <button
              type="button"
              className="recording-indicator"
              onClick={() => props.onStopAndSaveScript?.()}
            >
              <span className="recording-dot" />
              <span>REC ({props.recordedStepsCount ?? 0})</span>
            </button>
          </Tooltip>
        )}
        <Tooltip
          content={props.theme === "light" ? "Dark Theme" : "Light Theme"}
          relationship="label"
          positioning="below"
        >
          <Button
            size="small"
            appearance="subtle"
            className="menu-icon-btn"
            aria-label="Toggle Light or Dark Theme"
            icon={props.theme === "light" ? <WeatherMoon16Regular /> : <WeatherSunny16Regular />}
            onClick={props.onToggleTheme}
          />
        </Tooltip>
      </div>
    </header>
  );
}
