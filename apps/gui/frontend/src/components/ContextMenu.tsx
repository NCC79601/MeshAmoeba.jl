import { useMemo } from "react";
import {
  Menu,
  MenuDivider,
  MenuItem,
  MenuList,
  MenuPopover,
  MenuTrigger
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowResetRegular,
  Cube16Regular,
  Delete16Regular,
  Edit16Regular,
  Eye16Regular,
  EyeOff16Regular,
  FullScreenMaximize16Regular,
  Target16Regular
} from "@fluentui/react-icons";
import type {
  SelectedPatchRef,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../api/types";

export type ContextMenuTarget =
  | { source: "viewport"; target: ViewportContextTarget }
  | { source: "tree_zone"; zoneIndex: number; zoneName: string }
  | { source: "tree_patch"; patches: SelectedPatchRef[]; primary: SelectedPatchRef }
  | { source: "tree_ref_geom"; name: string }
  | { source: "tree_ffd"; hasFfd: boolean }
  | { source: "tree_dv"; name: string }
  | { source: "tree_constraint"; name: string }
  | { source: "tree_obstacle"; index: number; name: string };

export interface ContextMenuState {
  x: number;
  y: number;
  data: ContextMenuTarget;
}

export interface ContextMenuProps {
  menu: ContextMenuState | null;
  hasLastPick: boolean;
  readOnly?: boolean;
  onClose: () => void;
  onFitView?: () => void;
  onClearPick: () => void;
  onSetPatchVisibility: (patches: SelectedPatchRef[], mode: VisibilityMode) => void;
  onSetZoneVisibility: (zoneIndex: number, mode: VisibilityMode) => void;
  onIsolatePatch: (zoneIndex: number, name: string) => void;
  onSetPatchRole: (zoneIndex: number, patchNames: string[], role: string) => void;
  onStartRenamePatch?: (zoneIndex: number, name: string) => void;
  onOpenBatchAlias?: (zoneIndex: number, patchNames: string[]) => void;
  onCreateRefAtPoint: (kind: "point" | "plane", point: Vec3, normal: Vec3) => void;
  onResetCp: (cpIndex: number) => void;
  onCreateDvOnCp: (cpIndex: number) => void;
  onFocusCp: (cpIndex: number) => void;
  onToggleVisibilityKey: (key: string) => void;
  onFocusRefGeom: (name: string) => void;
  onStartRenameRefGeom?: (name: string) => void;
  onDeleteRefGeom: (name: string) => void;
  onFocusObstacle: (index: number) => void;
  onCreateDefaultFfd: () => void;
  onResetCps: () => void;
  onDeleteFfd: () => void;
  onStartRenameDv?: (name: string) => void;
  onDeleteDv: (name: string) => void;
  onEvaluateConstraints: () => void;
  onDeleteConstraint: (name: string) => void;
  onOpenZoneTransform?: (zoneIndex: number) => void;
  onSelectPeriodicity?: (zoneIndex: number) => void;
  onSelectSymmetry?: (zoneIndex: number) => void;
  onShowAllSurfaces: (mode: VisibilityMode) => void;
  onSetToolMode: (mode: ToolMode) => void;
}

const ROLES: Array<{ id: string; label: string }> = [
  { id: "moving", label: "Deforming" },
  { id: "fixed", label: "Fixed" },
  { id: "free", label: "Volume-Follow" },
  { id: "periodic", label: "Periodic" },
  { id: "symmetry", label: "Symmetry" },
  { id: "internal", label: "Internal (Ignored)" }
];

export function ContextMenu(props: ContextMenuProps) {
  const { menu, onClose } = props;

  const virtualTarget = useMemo(() => {
    if (!menu) return undefined;
    const x = menu.x;
    const y = menu.y;
    return {
      getBoundingClientRect: () => ({
        width: 0,
        height: 0,
        x,
        y,
        top: y,
        left: x,
        right: x,
        bottom: y,
        toJSON: () => ({})
      })
    };
  }, [menu]);

  if (!menu) return null;

  const act = (fn: () => void) => {
    onClose();
    fn();
  };

  const renderRoleSubmenu = (zoneIndex: number, patchNames: string[]) => (
    <Menu>
      <MenuTrigger disableButtonEnhancement>
        <MenuItem>Set Role</MenuItem>
      </MenuTrigger>
      <MenuPopover className="acrylic-popover">
        <MenuList>
          {ROLES.map((r) => (
            <MenuItem
              key={r.id}
              onClick={() => act(() => props.onSetPatchRole(zoneIndex, patchNames, r.id))}
            >
              {r.label}
            </MenuItem>
          ))}
        </MenuList>
      </MenuPopover>
    </Menu>
  );

  const renderItems = () => {
    const d = menu.data;
    const isReadOnly = Boolean(props.readOnly);

    if (d.source === "tree_zone") {
      const hasZoneActions =
        !isReadOnly &&
        Boolean(props.onOpenZoneTransform || props.onSelectPeriodicity || props.onSelectSymmetry);
      return (
        <>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onSetZoneVisibility(d.zoneIndex, "solid"))}
          >
            Show Zone Surface
          </MenuItem>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onSetZoneVisibility(d.zoneIndex, "ghost"))}
          >
            Ghost Zone
          </MenuItem>
          <MenuItem
            icon={<EyeOff16Regular />}
            onClick={() => act(() => props.onSetZoneVisibility(d.zoneIndex, "hidden"))}
          >
            Hide Zone
          </MenuItem>
          {hasZoneActions && <MenuDivider />}
          {!isReadOnly && props.onOpenZoneTransform && (
            <MenuItem onClick={() => act(() => props.onOpenZoneTransform?.(d.zoneIndex))}>
              Transform Zone...
            </MenuItem>
          )}
          {!isReadOnly && props.onSelectPeriodicity && (
            <MenuItem onClick={() => act(() => props.onSelectPeriodicity?.(d.zoneIndex))}>
              Edit Periodicity...
            </MenuItem>
          )}
          {!isReadOnly && props.onSelectSymmetry && (
            <MenuItem onClick={() => act(() => props.onSelectSymmetry?.(d.zoneIndex))}>
              Edit Symmetry Planes...
            </MenuItem>
          )}
        </>
      );
    }

    if (d.source === "tree_patch") {
      const sameZone = d.patches.every((p) => p.zoneIndex === d.primary.zoneIndex);
      const names = d.patches.map((p) => p.name);
      const countLabel = d.patches.length > 1 ? ` (${d.patches.length})` : "";
      return (
        <>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onSetPatchVisibility(d.patches, "solid"))}
          >
            Show Surface{countLabel}
          </MenuItem>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onSetPatchVisibility(d.patches, "ghost"))}
          >
            Ghost{countLabel}
          </MenuItem>
          <MenuItem
            icon={<EyeOff16Regular />}
            onClick={() => act(() => props.onSetPatchVisibility(d.patches, "hidden"))}
          >
            Hide{countLabel}
          </MenuItem>
          <MenuItem
            icon={<Target16Regular />}
            onClick={() => act(() => props.onIsolatePatch(d.primary.zoneIndex, d.primary.name))}
          >
            Isolate {d.primary.name}
          </MenuItem>
          {!isReadOnly && (
            <>
              <MenuDivider />
              {sameZone && renderRoleSubmenu(d.primary.zoneIndex, names)}
              {d.patches.length === 1 && props.onStartRenamePatch && (
                <MenuItem
                  icon={<Edit16Regular />}
                  onClick={() =>
                    act(() => props.onStartRenamePatch?.(d.primary.zoneIndex, d.primary.name))
                  }
                >
                  Rename Alias
                </MenuItem>
              )}
              {sameZone && props.onOpenBatchAlias && (
                <MenuItem
                  icon={<Edit16Regular />}
                  onClick={() => act(() => props.onOpenBatchAlias?.(d.primary.zoneIndex, names))}
                >
                  Batch Alias Prefix...
                </MenuItem>
              )}
            </>
          )}
        </>
      );
    }

    if (d.source === "tree_ref_geom") {
      return (
        <>
          <MenuItem onClick={() => act(() => props.onToggleVisibilityKey(`ref:${d.name}`))}>
            Toggle Visibility
          </MenuItem>
          {!isReadOnly && props.onStartRenameRefGeom && (
            <MenuItem onClick={() => act(() => props.onStartRenameRefGeom?.(d.name))}>
              Rename
            </MenuItem>
          )}
          {!isReadOnly && (
            <>
              <MenuDivider />
              <MenuItem onClick={() => act(() => props.onDeleteRefGeom(d.name))}>
                Delete
              </MenuItem>
            </>
          )}
        </>
      );
    }

    if (d.source === "tree_ffd") {
      if (isReadOnly) return null;
      return d.hasFfd ? (
        <>
          <MenuItem onClick={() => act(props.onResetCps)}>Reset Control Points</MenuItem>
          <MenuDivider />
          <MenuItem onClick={() => act(props.onDeleteFfd)}>Delete FFD Block</MenuItem>
        </>
      ) : (
        <MenuItem onClick={() => act(props.onCreateDefaultFfd)}>Create Default Box FFD</MenuItem>
      );
    }

    if (d.source === "tree_dv") {
      if (isReadOnly) return null;
      return (
        <>
          {props.onStartRenameDv && (
            <>
              <MenuItem onClick={() => act(() => props.onStartRenameDv?.(d.name))}>
                Rename
              </MenuItem>
              <MenuDivider />
            </>
          )}
          <MenuItem onClick={() => act(() => props.onDeleteDv(d.name))}>Delete</MenuItem>
        </>
      );
    }

    if (d.source === "tree_constraint") {
      return (
        <>
          <MenuItem onClick={() => act(props.onEvaluateConstraints)}>Evaluate Constraints</MenuItem>
          {!isReadOnly && (
            <>
              <MenuDivider />
              <MenuItem onClick={() => act(() => props.onDeleteConstraint(d.name))}>Delete</MenuItem>
            </>
          )}
        </>
      );
    }

    if (d.source === "tree_obstacle") {
      return (
        <MenuItem onClick={() => act(() => props.onToggleVisibilityKey(`obstacle:${d.index}`))}>
          Toggle Visibility
        </MenuItem>
      );
    }

    // 3D Viewport targets
    const t = d.target;
    if (t.kind === "patch") {
      const ref: SelectedPatchRef = { zoneIndex: t.zoneIndex, name: t.patchName };
      return (
        <>
          <MenuItem
            icon={<EyeOff16Regular />}
            onClick={() => act(() => props.onSetPatchVisibility([ref], "hidden"))}
          >
            Hide Patch ({t.patchName})
          </MenuItem>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onSetPatchVisibility([ref], "ghost"))}
          >
            Ghost Patch
          </MenuItem>
          <MenuItem
            icon={<Target16Regular />}
            onClick={() => act(() => props.onIsolatePatch(t.zoneIndex, t.patchName))}
          >
            Isolate Patch
          </MenuItem>
          <MenuDivider />
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onShowAllSurfaces("solid"))}
          >
            Show All Surfaces
          </MenuItem>
          {props.onFitView && (
            <MenuItem
              icon={<FullScreenMaximize16Regular />}
              onClick={() => act(() => props.onFitView?.())}
            >
              Fit View
            </MenuItem>
          )}
          {!isReadOnly && (
            <>
              <MenuDivider />
              {renderRoleSubmenu(t.zoneIndex, [t.patchName])}
              <MenuDivider />
              <MenuItem
                icon={<Add16Regular />}
                onClick={() => act(() => props.onCreateRefAtPoint("point", t.point, t.normal))}
              >
                Create Reference Point Here
              </MenuItem>
              <MenuItem
                icon={<Add16Regular />}
                onClick={() => act(() => props.onCreateRefAtPoint("plane", t.point, t.normal))}
              >
                Create Reference Plane
              </MenuItem>
              {props.hasLastPick && (
                <>
                  <MenuDivider />
                  <MenuItem icon={<Delete16Regular />} onClick={() => act(props.onClearPick)}>
                    Clear Picked Point
                  </MenuItem>
                </>
              )}
            </>
          )}
        </>
      );
    }

    if (t.kind === "cp") {
      return (
        <>
          <MenuItem icon={<Target16Regular />} onClick={() => act(() => props.onFocusCp(t.index))}>
            Inspect Control Point #{t.index}
          </MenuItem>
          {!isReadOnly && (
            <>
              <MenuItem
                icon={<ArrowResetRegular fontSize={16} />}
                onClick={() => act(() => props.onResetCp(t.index))}
              >
                Reset Control Point #{t.index}
              </MenuItem>
              <MenuDivider />
              <MenuItem
                icon={<Add16Regular />}
                onClick={() => act(() => props.onCreateDvOnCp(t.index))}
              >
                Create Design Variable on CP #{t.index}
              </MenuItem>
            </>
          )}
        </>
      );
    }

    if (t.kind === "ref_geom") {
      return (
        <>
          <MenuItem
            icon={<Target16Regular />}
            onClick={() => act(() => props.onFocusRefGeom(t.name))}
          >
            Inspect {t.name}
          </MenuItem>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onToggleVisibilityKey(`ref:${t.name}`))}
          >
            Toggle Visibility
          </MenuItem>
          {!isReadOnly && (
            <>
              <MenuDivider />
              <MenuItem
                icon={<Delete16Regular />}
                onClick={() => act(() => props.onDeleteRefGeom(t.name))}
              >
                Delete {t.name}
              </MenuItem>
            </>
          )}
        </>
      );
    }

    if (t.kind === "obstacle") {
      return (
        <>
          <MenuItem
            icon={<Target16Regular />}
            onClick={() => act(() => props.onFocusObstacle(t.index))}
          >
            Inspect Obstacle #{t.index}
          </MenuItem>
          <MenuItem
            icon={<Eye16Regular />}
            onClick={() => act(() => props.onToggleVisibilityKey(`obstacle:${t.index}`))}
          >
            Toggle Visibility
          </MenuItem>
        </>
      );
    }

    // Empty viewport space
    return (
      <>
        <MenuItem
          icon={<Eye16Regular />}
          onClick={() => act(() => props.onShowAllSurfaces("solid"))}
        >
          Show All Surfaces
        </MenuItem>
        <MenuItem
          icon={<Eye16Regular />}
          onClick={() => act(() => props.onShowAllSurfaces("ghost"))}
        >
          Ghost All Surfaces
        </MenuItem>
        {props.onFitView && (
          <MenuItem
            icon={<FullScreenMaximize16Regular />}
            onClick={() =>
              act(() => window.dispatchEvent(new CustomEvent("mesh-amoeba-viewport-cmd", { detail: { type: "fit_visible" } })))
            }
          >
            Fit Visible (F)
          </MenuItem>
        )}
        <MenuItem
          icon={<ArrowResetRegular />}
          onClick={() =>
            act(() => window.dispatchEvent(new CustomEvent("mesh-amoeba-viewport-cmd", { detail: { type: "home_view" } })))
          }
        >
          Home View
        </MenuItem>
        <MenuItem
          icon={<FullScreenMaximize16Regular />}
          onClick={() =>
            act(() => window.dispatchEvent(new CustomEvent("mesh-amoeba-viewport-cmd", { detail: { type: "zoom_to_box" } })))
          }
        >
          Zoom to Box
        </MenuItem>
        <MenuItem
          icon={<Target16Regular />}
          onClick={() =>
            act(() =>
              window.dispatchEvent(
                new CustomEvent("mesh-amoeba-viewport-cmd", {
                  detail: { type: "set_pivot_at_cursor", clientX: menu.x, clientY: menu.y }
                })
              )
            )
          }
        >
          Set Center of Rotation Here
        </MenuItem>
        <MenuItem
          icon={<ArrowResetRegular />}
          onClick={() =>
            act(() => window.dispatchEvent(new CustomEvent("mesh-amoeba-viewport-cmd", { detail: { type: "reset_pivot" } })))
          }
        >
          Reset Center of Rotation
        </MenuItem>
        <MenuDivider />
        {!isReadOnly && (
          <>
            <MenuItem
              icon={<Target16Regular />}
              onClick={() => act(() => props.onSetToolMode("pick_point"))}
            >
              Pick Point
            </MenuItem>
            <MenuItem
              icon={<Target16Regular />}
              onClick={() => act(() => props.onSetToolMode("pick_face"))}
            >
              Pick Face
            </MenuItem>
          </>
        )}
        <MenuItem icon={<Cube16Regular />} onClick={() => act(() => props.onSetToolMode("orbit"))}>
          Orbit Mode
        </MenuItem>
        {!isReadOnly && props.hasLastPick && (
          <>
            <MenuDivider />
            <MenuItem icon={<Delete16Regular />} onClick={() => act(props.onClearPick)}>
              Clear Picked Point
            </MenuItem>
          </>
        )}
      </>
    );
  };

  return (
    <Menu
      open={true}
      onOpenChange={(_, data) => {
        if (!data.open) onClose();
      }}
      positioning={{
        target: virtualTarget,
        position: "below",
        align: "start",
        fallbackPositions: ["above-start", "below-end", "above-end"]
      }}
    >
      <MenuPopover className="acrylic-popover">
        <MenuList>{renderItems()}</MenuList>
      </MenuPopover>
    </Menu>
  );
}
