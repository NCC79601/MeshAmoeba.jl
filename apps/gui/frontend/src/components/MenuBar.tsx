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
  ArrowResetRegular,
  Cube16Regular,
  DocumentAdd16Regular,
  Eye16Regular,
  FolderOpen16Regular,
  Grid16Regular,
  LayerRegular,
  Play16Filled,
  PulseRegular,
  Save16Regular,
  Settings16Regular,
  Target16Regular,
  WeatherMoon16Regular,
  WeatherSunny16Regular
} from "@fluentui/react-icons";
import type { SurfaceRenderMode, ThemeMode, VisibilityMode, WsStatus } from "../api/types";

export interface MenuBarProps {
  wsStatus: WsStatus;
  evalMs: number;
  anyViolated: boolean;
  constraintsStale: boolean;
  hasConfig: boolean;
  hasFfd: boolean;
  theme: ThemeMode;
  globalSurfaceMode: VisibilityMode;
  renderMode: SurfaceRenderMode;
  showFfd: boolean;
  showObstacles: boolean;
  sliceEnabled: boolean;
  onImportMesh: () => void;
  onOpenConfig: () => void;
  onSaveConfig: () => void;
  onExport: () => void;
  onOpenTransform: () => void;
  onPickPoint: () => void;
  onPickFace: () => void;
  onCreateDefaultFfd: () => void;
  onResetCps: () => void;
  onSelectSection: (section: "ffd" | "idwarp" | "output" | "metadata" | "coord_system") => void;
  onGlobalSurfaceMode: (mode: VisibilityMode) => void;
  onSetRenderMode: (mode: SurfaceRenderMode) => void;
  onToggleFfd: () => void;
  onToggleObstacles: () => void;
  onToggleSlice: () => void;
  onToggleTheme: () => void;
  onRunVolume: () => void;
  onEvaluateConstraints: () => void;
  onOpenStress: () => void;
  onResetAlpha: () => void;
}

export function MenuBar(props: MenuBarProps) {
  const wsDotClass =
    props.wsStatus === "connected" ? "ok" : props.wsStatus === "connecting" ? "warn" : "err";

  const constraintBadge = props.constraintsStale
    ? { cls: "warn", label: "STALE" }
    : props.anyViolated
      ? { cls: "err", label: "VIOLATED" }
      : { cls: "ok", label: "FEASIBLE" };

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
          <MenuPopover>
            <MenuList>
              <MenuItem icon={<DocumentAdd16Regular />} onClick={props.onImportMesh}>
                Import Mesh (.cgns)...
              </MenuItem>
              <MenuItem icon={<FolderOpen16Regular />} onClick={props.onOpenConfig}>
                Open Config (.yml)...
              </MenuItem>
              <MenuItem
                icon={<Save16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onSaveConfig}
              >
                Save Config (.yml)...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<ArrowExport16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onExport}
              >
                Export Outputs...
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Geometry Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Geometry
            </Button>
          </MenuTrigger>
          <MenuPopover>
            <MenuList>
              <MenuItem icon={<DocumentAdd16Regular />} onClick={props.onImportMesh}>
                Import / Append Mesh (.cgns)...
              </MenuItem>
              <MenuItem
                icon={<Cube16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onOpenTransform}
              >
                Transform Baseline Mesh...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Target16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onPickPoint}
              >
                Pick Point on Surface
              </MenuItem>
              <MenuItem
                icon={<LayerRegular fontSize={16} />}
                disabled={!props.hasConfig}
                onClick={props.onPickFace}
              >
                Pick Face on Surface
              </MenuItem>
              <MenuDivider />
              <MenuItem
                disabled={!props.hasConfig}
                onClick={() => props.onSelectSection("coord_system")}
              >
                Coordinate System...
              </MenuItem>
              <MenuItem
                disabled={!props.hasConfig}
                onClick={() => props.onSelectSection("metadata")}
              >
                Case Metadata...
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Parameterization Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              <span className="menu-label-full">Parameterization</span>
              <span className="menu-label-compact">Param</span>
            </Button>
          </MenuTrigger>
          <MenuPopover>
            <MenuList>
              <MenuItem
                icon={<Grid16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onCreateDefaultFfd}
              >
                Create Default Box FFD
              </MenuItem>
              <MenuItem
                icon={<ArrowResetRegular fontSize={16} />}
                disabled={!props.hasFfd}
                onClick={props.onResetCps}
              >
                Reset Control Points
              </MenuItem>
              <MenuDivider />
              <MenuItem
                disabled={!props.hasConfig}
                onClick={() => props.onSelectSection("ffd")}
              >
                FFD Block Properties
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
          <MenuPopover>
            <MenuList>
              <MenuItem icon={<Eye16Regular />} onClick={() => props.onGlobalSurfaceMode("solid")}>
                Surfaces: Solid {props.globalSurfaceMode === "solid" ? "✓" : ""}
              </MenuItem>
              <MenuItem icon={<Eye16Regular />} onClick={() => props.onGlobalSurfaceMode("ghost")}>
                Surfaces: Ghost (X-Ray) {props.globalSurfaceMode === "ghost" ? "✓" : ""}
              </MenuItem>
              <MenuItem icon={<Eye16Regular />} onClick={() => props.onGlobalSurfaceMode("hidden")}>
                Surfaces: Hidden {props.globalSurfaceMode === "hidden" ? "✓" : ""}
              </MenuItem>
              <MenuDivider />
              <MenuItem onClick={() => props.onSetRenderMode("surface")}>
                Surface {props.renderMode === "surface" ? "✓" : ""}
              </MenuItem>
              <MenuItem onClick={() => props.onSetRenderMode("surface_edges")}>
                Surface with Edges {props.renderMode === "surface_edges" ? "✓" : ""}
              </MenuItem>
              <MenuItem onClick={() => props.onSetRenderMode("wireframe")}>
                Wireframe {props.renderMode === "wireframe" ? "✓" : ""}
              </MenuItem>
              <MenuDivider />
              <MenuItem onClick={props.onToggleFfd}>
                FFD Lattice {props.showFfd ? "✓" : ""}
              </MenuItem>
              <MenuItem onClick={props.onToggleObstacles}>
                Obstacles {props.showObstacles ? "✓" : ""}
              </MenuItem>
              <MenuItem onClick={props.onToggleSlice}>
                Volume Slice {props.sliceEnabled ? "✓" : ""}
              </MenuItem>
              <MenuDivider />
              <MenuItem onClick={props.onToggleTheme}>
                Switch to {props.theme === "light" ? "Dark" : "Light"} Theme
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Solve Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Solve
            </Button>
          </MenuTrigger>
          <MenuPopover>
            <MenuList>
              <MenuItem
                icon={<Play16Filled />}
                disabled={!props.hasConfig}
                onClick={props.onRunVolume}
              >
                Run Volume Deformation
              </MenuItem>
              <MenuItem
                icon={<PulseRegular fontSize={16} />}
                disabled={!props.hasConfig}
                onClick={props.onEvaluateConstraints}
              >
                Evaluate Constraints
              </MenuItem>
              <MenuItem
                disabled={!props.hasConfig}
                onClick={props.onOpenStress}
              >
                Perturbation Stress Test...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Settings16Regular />}
                disabled={!props.hasConfig}
                onClick={() => props.onSelectSection("idwarp")}
              >
                IDWarp Settings...
              </MenuItem>
              <MenuItem
                disabled={!props.hasConfig}
                onClick={() => props.onSelectSection("output")}
              >
                Output Settings...
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<ArrowResetRegular fontSize={16} />}
                disabled={!props.hasConfig}
                onClick={props.onResetAlpha}
              >
                Reset Design Variables
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        <span className="menubar-divider" />

        {/* Global 3-State Surface Mode */}
        <div className="cad-segmented" role="group" aria-label="Global Surface Visibility">
          {(["solid", "ghost", "hidden"] as const).map((mode) => (
            <button
              key={mode}
              type="button"
              className={`cad-segmented-btn ${props.globalSurfaceMode === mode ? "active" : ""}`}
              title={`Global surfaces: ${mode}`}
              onClick={() => props.onGlobalSurfaceMode(mode)}
            >
              {mode === "solid" ? "Solid" : mode === "ghost" ? "Ghost" : "Hidden"}
            </button>
          ))}
        </div>
      </div>

      <div className="menu-right">
        <Button
          size="small"
          appearance="primary"
          className="menubar-cta-btn"
          icon={<Play16Filled />}
          title="Run Volume Deformation (IDWarp & Quality Check)"
          aria-label="Run Volume Deformation"
          disabled={!props.hasConfig}
          onClick={props.onRunVolume}
        >
          Run Volume
        </Button>

        <Button
          size="small"
          appearance="secondary"
          className="menubar-reset-btn"
          icon={<ArrowResetRegular fontSize={16} />}
          disabled={!props.hasConfig}
          onClick={props.onResetAlpha}
        >
          Reset
        </Button>

        <div className="status-strip" title={`WebSocket: ${props.wsStatus}`}>
          <span className="status-item">
            <span className={`status-dot ${wsDotClass}`} />
            <span>{props.evalMs.toFixed(1)} ms</span>
          </span>
          <span className={`status-badge ${constraintBadge.cls}`}>
            {constraintBadge.label}
          </span>
        </div>

        <Tooltip
          content={props.theme === "light" ? "Switch to Dark Theme" : "Switch to Light Theme"}
          relationship="label"
        >
          <Button
            size="small"
            appearance="subtle"
            aria-label="Toggle Light or Dark Theme"
            icon={props.theme === "light" ? <WeatherMoon16Regular /> : <WeatherSunny16Regular />}
            onClick={props.onToggleTheme}
          />
        </Tooltip>
      </div>
    </header>
  );
}
