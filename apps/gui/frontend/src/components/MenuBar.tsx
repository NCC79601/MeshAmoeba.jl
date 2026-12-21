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
  Add16Regular,
  ArrowExport16Regular,
  BranchFork16Regular,
  CheckmarkCircle16Regular,
  Document16Regular,
  DocumentAdd16Regular,
  FolderOpen16Regular,
  OrganizationHorizontal16Regular,
  Save16Regular,
  WeatherMoon16Regular,
  WeatherSunny16Regular
} from "@fluentui/react-icons";
import type { ThemeMode, WorkflowEdgeStyle, WsStatus } from "../api/types";

export interface MenuBarProps {
  wsStatus: WsStatus;
  evalMs: number;
  anyViolated: boolean;
  constraintsStale: boolean;
  hasConfig: boolean;
  theme: ThemeMode;
  edgeStyle: WorkflowEdgeStyle;
  onNewBlankWorkflow: () => void;
  onImportMesh: () => void;
  onOpenConfig: () => void;
  onSaveConfig: () => void;
  onSaveConfigAs: () => void;
  onExport: () => void;
  onAddComponent: () => void;
  onAutoLayout: () => void;
  onSetEdgeStyle: (style: WorkflowEdgeStyle) => void;
  onValidateGraph: () => void;
  onSyncFromYaml: () => void;
  onToggleTheme: () => void;
}

export function MenuBar(props: MenuBarProps) {
  const wsDotClass =
    props.wsStatus === "connected" ? "ok" : props.wsStatus === "connecting" ? "warn" : "err";

  const wsLabel =
    props.wsStatus === "connected"
      ? "Connected"
      : props.wsStatus === "connecting"
        ? "Connecting"
        : "Disconnected";

  const constraintBadge = props.constraintsStale
    ? { cls: "warn", label: "Stale" }
    : props.anyViolated
      ? { cls: "err", label: "Violated" }
      : { cls: "ok", label: "Feasible" };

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
              <MenuItem icon={<Document16Regular />} onClick={props.onNewBlankWorkflow}>
                New Blank Workflow
              </MenuItem>
              <MenuItem icon={<DocumentAdd16Regular />} onClick={props.onImportMesh}>
                Import CGNS Mesh...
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
                icon={<ArrowExport16Regular />}
                disabled={!props.hasConfig}
                onClick={props.onExport}
              >
                Export Deformed Mesh...
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Workflow Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Workflow
            </Button>
          </MenuTrigger>
          <MenuPopover>
            <MenuList>
              <MenuItem icon={<Add16Regular />} onClick={props.onAddComponent}>
                Add Component...
              </MenuItem>
              <MenuItem icon={<OrganizationHorizontal16Regular />} onClick={props.onAutoLayout}>
                Auto-Layout
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<BranchFork16Regular />}
                onClick={() => props.onSetEdgeStyle("bezier")}
              >
                Edge Style: Bezier {props.edgeStyle === "bezier" ? "✓" : ""}
              </MenuItem>
              <MenuItem
                icon={<BranchFork16Regular />}
                onClick={() => props.onSetEdgeStyle("smoothstep")}
              >
                Edge Style: SmoothStep {props.edgeStyle === "smoothstep" ? "✓" : ""}
              </MenuItem>
              <MenuDivider />
              <MenuItem icon={<CheckmarkCircle16Regular />} onClick={props.onValidateGraph}>
                Validate Graph
              </MenuItem>
              <MenuItem disabled={!props.hasConfig} onClick={props.onSyncFromYaml}>
                Regenerate Graph from YAML
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>

        {/* Theme Menu */}
        <Menu>
          <MenuTrigger disableButtonEnhancement>
            <Button appearance="subtle" size="small" className="menu-trigger-btn">
              Theme
            </Button>
          </MenuTrigger>
          <MenuPopover>
            <MenuList>
              <MenuItem
                icon={<WeatherSunny16Regular />}
                onClick={() => {
                  if (props.theme !== "light") props.onToggleTheme();
                }}
              >
                Light {props.theme === "light" ? "✓" : ""}
              </MenuItem>
              <MenuItem
                icon={<WeatherMoon16Regular />}
                onClick={() => {
                  if (props.theme !== "dark") props.onToggleTheme();
                }}
              >
                Dark {props.theme === "dark" ? "✓" : ""}
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>
      </div>

      <div className="menu-right">
        <div className="status-strip" title={`Backend WebSocket: ${wsLabel}`}>
          <span className="status-item">
            <span className={`status-dot ${wsDotClass}`} />
            <span>{wsLabel}</span>
          </span>
          {props.hasConfig && (
            <>
              <span className="menubar-divider" style={{ height: 12 }} />
              <span>{props.evalMs.toFixed(1)} ms</span>
              <span className={`status-badge ${constraintBadge.cls}`}>
                {constraintBadge.label}
              </span>
            </>
          )}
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
