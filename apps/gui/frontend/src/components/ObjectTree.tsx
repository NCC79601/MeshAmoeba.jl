import { useEffect, useMemo, useState } from "react";
import type { MouseEvent } from "react";
import { Button, Input } from "@fluentui/react-components";
import {
  Add16Regular,
  ChevronDown16Regular,
  ChevronRight16Regular,
  Delete16Regular,
  Dismiss16Regular,
  Edit16Regular,
  Eye16Regular,
  EyeOff16Regular,
  PanelLeftContract16Regular,
  PanelLeftExpand16Regular,
  Search16Regular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  SelectedPatchRef,
  SelectionItem,
  VisibilityMode
} from "../api/types";
import { getPatchVisibility, isItemHidden } from "../state/store";
import { PATCH_ROLE_META } from "../theme/cadTheme";
import type { ContextMenuTarget } from "./ContextMenu";

export interface ObjectTreeProps {
  app: AppStatePayload | null;
  liveConstraints: ConstraintTelemetry[];
  constraintsStale: boolean;
  selection: SelectionItem;
  selectedPatches: SelectedPatchRef[];
  activeFfdBlockIndex: number;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  externalRenameKey: string | null;
  onClearExternalRename: () => void;
  onSelect: (sel: SelectionItem) => void;
  onSelectFfdBlock: (index: number) => void;
  onSelectPatches: (patches: SelectedPatchRef[], primary: SelectedPatchRef) => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onToggleVisibility: (key: string) => void;
  onContextMenu: (target: ContextMenuTarget, clientX: number, clientY: number) => void;
  onRenamePatch: (zoneIndex: number, oldName: string, newName: string) => void;
  onRenameRefGeom: (oldName: string, newName: string) => void;
  onDeleteRefGeom: (name: string) => void;
  onCreateDefaultFfd: () => void;
  onRenameDv: (oldName: string, newName: string) => void;
  onDeleteDv: (name: string) => void;
  onDeleteSurfaceConstraint: (name: string) => void;
  onDeleteConstraint: (name: string) => void;
}

const SC_BADGE_LABELS: Record<string, string> = {
  mirrored_cp: "MIRROR",
  plane_projection: "PLANE",
  endwall_projection: "ENDWALL",
  mixing_plane: "MIXING"
};

function nextVisibilityMode(cur: VisibilityMode): VisibilityMode {
  if (cur === "solid") return "ghost";
  if (cur === "ghost") return "hidden";
  return "solid";
}

function VisibilityGlyph({ mode }: { mode: VisibilityMode }) {
  if (mode === "solid") return <Eye16Regular />;
  if (mode === "ghost") return <span style={{ fontSize: 12, lineHeight: 1 }}>◐</span>;
  return <EyeOff16Regular />;
}

export function ObjectTree(props: ObjectTreeProps) {
  const {
    app,
    liveConstraints,
    constraintsStale,
    selection,
    selectedPatches,
    globalSurfaceMode,
    surfaceModes,
    hiddenKeys
  } = props;

  const [collapsed, setCollapsed] = useState(false);
  const [filterText, setFilterText] = useState("");
  const [openGroups, setOpenGroups] = useState<Record<string, boolean>>({
    setup: true,
    mesh: true,
    ref: true,
    ffd: true,
    dv: true,
    scon: true,
    con: true,
    obs: true,
    solve: true
  });
  const [openZones, setOpenZones] = useState<Record<number, boolean>>({});
  const [editingKey, setEditingKey] = useState<string | null>(null);
  const [draftName, setDraftName] = useState("");
  const [anchorPatch, setAnchorPatch] = useState<SelectedPatchRef | null>(null);

  const query = filterText.trim().toLowerCase();

  useEffect(() => {
    setAnchorPatch(null);
  }, [app?.config_path, app?.zones.length]);

  const visiblePatchList = useMemo<SelectedPatchRef[]>(() => {
    if (!app || !openGroups.mesh) return [];
    const list: SelectedPatchRef[] = [];
    for (const z of app.zones) {
      if (openZones[z.zone_index] === false) continue;
      for (const p of z.patches) {
        const extra = `${p.cgns_patch ?? ""} ${p.role} ${z.name}`;
        if (!query || p.name.toLowerCase().includes(query) || extra.toLowerCase().includes(query)) {
          list.push({ zoneIndex: z.zone_index, name: p.name });
        }
      }
    }
    return list;
  }, [app, openGroups.mesh, openZones, query]);

  useEffect(() => {
    if (!props.externalRenameKey || !app) return;
    const key = props.externalRenameKey;
    if (key.startsWith("patch:")) {
      const parts = key.split(":");
      const name = parts.slice(2).join(":");
      setEditingKey(key);
      setDraftName(name);
    } else if (key.startsWith("ref:")) {
      setEditingKey(key);
      setDraftName(key.slice(4));
    } else if (key.startsWith("dv:")) {
      setEditingKey(key);
      setDraftName(key.slice(3));
    }
    props.onClearExternalRename();
  }, [props.externalRenameKey, app, props.onClearExternalRename]);

  if (collapsed) {
    return (
      <aside className="side-panel left-panel collapsed">
        <Button
          size="small"
          appearance="subtle"
          aria-label="Expand Object Tree"
          title="Expand Object Tree"
          icon={<PanelLeftExpand16Regular />}
          onClick={() => setCollapsed(false)}
        />
      </aside>
    );
  }

  const toggleGroup = (k: string) => setOpenGroups((g) => ({ ...g, [k]: !g[k] }));
  const isZoneOpen = (zi: number) => openZones[zi] !== false;
  const toggleZone = (zi: number) => setOpenZones((z) => ({ ...z, [zi]: !(z[zi] !== false) }));

  const startRename = (key: string, current: string) => {
    setEditingKey(key);
    setDraftName(current);
  };

  const commitRename = (cb: (newName: string) => void, oldName: string) => {
    const trimmed = draftName.trim();
    setEditingKey(null);
    if (trimmed && trimmed !== oldName) cb(trimmed);
  };

  const matches = (label: string, extra?: string) => {
    if (!query) return true;
    return (
      label.toLowerCase().includes(query) ||
      (extra ? extra.toLowerCase().includes(query) : false)
    );
  };

  const statusByName = new Map(liveConstraints.map((c) => [c.name, c]));

  const isPatchMultiSelected = (zi: number, name: string) =>
    selectedPatches.some((p) => p.zoneIndex === zi && p.name === name);

  const handlePatchClick = (e: MouseEvent, zi: number, name: string) => {
    const ref: SelectedPatchRef = { zoneIndex: zi, name };
    if (e.shiftKey && anchorPatch) {
      const aIdx = visiblePatchList.findIndex(
        (p) => p.zoneIndex === anchorPatch.zoneIndex && p.name === anchorPatch.name
      );
      const bIdx = visiblePatchList.findIndex((p) => p.zoneIndex === zi && p.name === name);
      if (aIdx >= 0 && bIdx >= 0) {
        const lo = Math.min(aIdx, bIdx);
        const hi = Math.max(aIdx, bIdx);
        const range = visiblePatchList.slice(lo, hi + 1);
        props.onSelectPatches(range, ref);
        return;
      }
    }
    if (e.metaKey || e.ctrlKey) {
      const exists = isPatchMultiSelected(zi, name);
      const next = exists
        ? selectedPatches.filter((p) => !(p.zoneIndex === zi && p.name === name))
        : [...selectedPatches, ref];
      const finalList = next.length > 0 ? next : [ref];
      setAnchorPatch(ref);
      props.onSelectPatches(finalList, ref);
      return;
    }
    setAnchorPatch(ref);
    props.onSelectPatches([ref], ref);
  };

  const handlePatchContextMenu = (e: MouseEvent, zi: number, name: string) => {
    e.preventDefault();
    e.stopPropagation();
    const primary: SelectedPatchRef = { zoneIndex: zi, name };
    const inSel = isPatchMultiSelected(zi, name);
    const group = inSel && selectedPatches.length > 0 ? selectedPatches : [primary];
    if (!inSel) {
      setAnchorPatch(primary);
      props.onSelectPatches([primary], primary);
    }
    props.onContextMenu({ source: "tree_patch", patches: group, primary }, e.clientX, e.clientY);
  };

  const totalPatches = app ? app.zones.reduce((acc, z) => acc + z.patches.length, 0) : 0;
  const totalSymPlanes = app
    ? app.zones.reduce((acc, z) => acc + (z.symmetry_planes?.length ?? 0), 0)
    : 0;
  const firstPeriodicity = app?.zones[0]?.periodicity?.type ?? "none";

  return (
    <aside className="side-panel left-panel">
      <div className="panel-header">
        <span>Simulation Tree</span>
        <Button
          size="small"
          appearance="subtle"
          aria-label="Collapse Object Tree"
          title="Collapse"
          icon={<PanelLeftContract16Regular />}
          onClick={() => setCollapsed(true)}
        />
      </div>

      {app && (
        <div className="tree-filter-wrap">
          <Input
            size="small"
            style={{ width: "100%" }}
            placeholder="Filter tree..."
            contentBefore={<Search16Regular />}
            contentAfter={
              filterText ? (
                <Button
                  size="small"
                  appearance="transparent"
                  icon={<Dismiss16Regular />}
                  style={{ minWidth: "auto", padding: 0 }}
                  onClick={() => setFilterText("")}
                />
              ) : undefined
            }
            value={filterText}
            onChange={(_, d) => setFilterText(d.value)}
          />
        </div>
      )}

      <div className="panel-scroll">
        {!app ? (
          <div className="hint-text" style={{ padding: 10 }}>
            No active case. Use <strong>File &rarr; Import Mesh (.cgns)</strong> or{" "}
            <strong>Open Config (.yml)</strong>.
          </div>
        ) : (
          <>
            {/* Case Setup Sections */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("setup")}>
                <span className="tree-group-title">
                  {openGroups.setup ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Case Setup</span>
                </span>
                <span className="tree-count">4</span>
              </div>
              {openGroups.setup && (
                <>
                  {matches("Metadata", app.metadata.name) && (
                    <div
                      className={`tree-row ${selection.kind === "metadata" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "metadata" })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Metadata</span>
                      </span>
                      <span className="tree-label-sub">{app.metadata.name || "Untitled"}</span>
                    </div>
                  )}
                  {matches("Coordinate System", app.coordinate_system?.type) && (
                    <div
                      className={`tree-row ${selection.kind === "coord_system" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "coord_system" })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Coordinate System</span>
                      </span>
                      <span className="role-pill">
                        {app.coordinate_system?.type === "cylindrical" ? "CYL" : "CART"}
                      </span>
                    </div>
                  )}
                  {matches("Periodicity", firstPeriodicity) && (
                    <div
                      className={`tree-row ${selection.kind === "periodicity" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "periodicity", zoneIndex: app.zones[0]?.zone_index ?? 1 })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Periodicity</span>
                      </span>
                      <span className="role-pill">{firstPeriodicity.toUpperCase()}</span>
                    </div>
                  )}
                  {matches("Symmetry Planes") && (
                    <div
                      className={`tree-row ${selection.kind === "symmetry_planes" ? "selected" : ""}`}
                      onClick={() =>
                        props.onSelect({ kind: "symmetry_planes", zoneIndex: app.zones[0]?.zone_index ?? 1 })
                      }
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Symmetry Planes</span>
                      </span>
                      <span className="tree-count">{totalSymPlanes}</span>
                    </div>
                  )}
                </>
              )}
            </div>

            {/* Mesh & Patches (Multi-Zone Tree) */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("mesh")}>
                <span className="tree-group-title">
                  {openGroups.mesh ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Mesh &amp; Patches</span>
                </span>
                <span className="tree-count">{totalPatches}</span>
              </div>
              {openGroups.mesh &&
                app.zones.map((z) => {
                  const zKey = `zone:${z.zone_index}`;
                  const zMode: VisibilityMode = surfaceModes[zKey] ?? globalSurfaceMode;
                  const zSelected = selection.kind === "zone" && selection.zoneIndex === z.zone_index;
                  const visiblePatches = z.patches.filter((p) =>
                    matches(p.name, `${p.cgns_patch ?? ""} ${p.role} ${z.name}`)
                  );
                  if (query && !matches(z.name) && visiblePatches.length === 0) return null;

                  return (
                    <div key={zKey}>
                      <div
                        className={`tree-row ${zSelected ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "zone", zoneIndex: z.zone_index })}
                        onContextMenu={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                          props.onContextMenu(
                            { source: "tree_zone", zoneIndex: z.zone_index, zoneName: z.name },
                            e.clientX,
                            e.clientY
                          );
                        }}
                      >
                        <span className="tree-label">
                          <button
                            type="button"
                            className="vis-btn"
                            style={{ width: 16 }}
                            aria-label="Toggle zone expansion"
                            onClick={(e) => {
                              e.stopPropagation();
                              toggleZone(z.zone_index);
                            }}
                          >
                            {isZoneOpen(z.zone_index) ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                          </button>
                          <span className="tree-label-text" style={{ fontWeight: 600 }}>
                            {z.name}
                          </span>
                          {z.transformed && <span className="status-badge warn">T</span>}
                        </span>
                        <span className="tree-actions">
                          <span className="tree-count" title={`${z.n_nodes} nodes, ${z.n_cells} cells`}>
                            {z.patches.length}
                          </span>
                          <button
                            type="button"
                            className={`vis-btn mode-${zMode}`}
                            title={`Zone visibility: ${zMode} (click to cycle)`}
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onSetSurfaceMode(zKey, nextVisibilityMode(zMode));
                            }}
                          >
                            <VisibilityGlyph mode={zMode} />
                          </button>
                        </span>
                      </div>

                      {isZoneOpen(z.zone_index) &&
                        visiblePatches.map((p) => {
                          const key = `patch:${z.zone_index}:${p.name}`;
                          const mode = getPatchVisibility(
                            globalSurfaceMode,
                            surfaceModes,
                            z.zone_index,
                            p.name,
                            hiddenKeys
                          );
                          const roleMeta = PATCH_ROLE_META[p.role] ?? PATCH_ROLE_META.free;
                          const isSelected =
                            isPatchMultiSelected(z.zone_index, p.name) ||
                            (selection.kind === "patch" &&
                              selection.zoneIndex === z.zone_index &&
                              selection.name === p.name);
                          const showRaw = Boolean(p.cgns_patch && p.cgns_patch !== p.name);

                          return (
                            <div
                              key={key}
                              className={`tree-row indent-2 ${isSelected ? "selected" : ""}`}
                              onClick={(e) => handlePatchClick(e, z.zone_index, p.name)}
                              onDoubleClick={(e) => {
                                e.stopPropagation();
                                startRename(key, p.name);
                              }}
                              onContextMenu={(e) => handlePatchContextMenu(e, z.zone_index, p.name)}
                              title={
                                showRaw
                                  ? `${p.name} (CGNS: ${p.cgns_patch}) — ${roleMeta.label}`
                                  : `${p.name} — ${roleMeta.label}`
                              }
                            >
                              <span className="tree-label">
                                <span
                                  className="role-swatch"
                                  style={{ background: roleMeta.color }}
                                />
                                {editingKey === key ? (
                                  <input
                                    className="tree-inline-input"
                                    autoFocus
                                    value={draftName}
                                    onChange={(e) => setDraftName(e.target.value)}
                                    onBlur={() =>
                                      commitRename(
                                        (n) => props.onRenamePatch(z.zone_index, p.name, n),
                                        p.name
                                      )
                                    }
                                    onKeyDown={(e) => {
                                      if (e.key === "Enter") {
                                        commitRename(
                                          (n) => props.onRenamePatch(z.zone_index, p.name, n),
                                          p.name
                                        );
                                      }
                                      if (e.key === "Escape") setEditingKey(null);
                                    }}
                                    onClick={(e) => e.stopPropagation()}
                                  />
                                ) : (
                                  <>
                                    <span className="tree-label-text">{p.name}</span>
                                    {showRaw && <span className="tree-label-sub">({p.cgns_patch})</span>}
                                  </>
                                )}
                              </span>
                              <span className="tree-actions">
                                <span className="role-pill" title={roleMeta.label}>
                                  {roleMeta.code}
                                </span>
                                <button
                                  type="button"
                                  className={`vis-btn mode-${mode}`}
                                  title={`Patch visibility: ${mode} (click to cycle)`}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    props.onSetSurfaceMode(key, nextVisibilityMode(mode));
                                  }}
                                >
                                  <VisibilityGlyph mode={mode} />
                                </button>
                              </span>
                            </div>
                          );
                        })}
                    </div>
                  );
                })}
            </div>

            {/* Reference Geometry */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("ref")}>
                <span className="tree-group-title">
                  {openGroups.ref ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Reference Geometry</span>
                </span>
                <span className="tree-count">{app.ref_geom.length}</span>
              </div>
              {openGroups.ref &&
                app.ref_geom
                  .filter((rg) => matches(rg.name, rg.kind))
                  .map((rg) => {
                    const key = `ref:${rg.name}`;
                    const hidden = isItemHidden(hiddenKeys, key);
                    const sel = selection.kind === "ref_geom" && selection.name === rg.name;
                    return (
                      <div
                        key={key}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "ref_geom", name: rg.name })}
                        onContextMenu={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                          props.onContextMenu(
                            { source: "tree_ref_geom", name: rg.name },
                            e.clientX,
                            e.clientY
                          );
                        }}
                      >
                        <span className="tree-label">
                          <span className="role-swatch" style={{ background: "var(--cad-ok)" }} />
                          {editingKey === key ? (
                            <input
                              className="tree-inline-input"
                              autoFocus
                              value={draftName}
                              onChange={(e) => setDraftName(e.target.value)}
                              onBlur={() =>
                                commitRename((n) => props.onRenameRefGeom(rg.name, n), rg.name)
                              }
                              onKeyDown={(e) => {
                                if (e.key === "Enter") {
                                  commitRename((n) => props.onRenameRefGeom(rg.name, n), rg.name);
                                }
                                if (e.key === "Escape") setEditingKey(null);
                              }}
                              onClick={(e) => e.stopPropagation()}
                            />
                          ) : (
                            <span className="tree-label-text">{rg.name}</span>
                          )}
                        </span>
                        <span className="tree-actions">
                          <span className="role-pill">{rg.kind.slice(0, 3).toUpperCase()}</span>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Rename"
                            onClick={(e) => {
                              e.stopPropagation();
                              startRename(key, rg.name);
                            }}
                          >
                            <Edit16Regular />
                          </button>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Delete"
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onDeleteRefGeom(rg.name);
                            }}
                          >
                            <Delete16Regular />
                          </button>
                          <button
                            type="button"
                            className={`vis-btn ${hidden ? "mode-hidden" : "mode-solid"}`}
                            title={hidden ? "Show" : "Hide"}
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onToggleVisibility(key);
                            }}
                          >
                            {hidden ? <EyeOff16Regular /> : <Eye16Regular />}
                          </button>
                        </span>
                      </div>
                    );
                  })}
            </div>

            {/* FFD Blocks */}
            <div className="tree-group">
              <div
                className="tree-group-header"
                onClick={() => toggleGroup("ffd")}
                onContextMenu={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  props.onContextMenu(
                    { source: "tree_ffd", hasFfd: (app.ffd_blocks?.length ?? (app.ffd ? 1 : 0)) > 0 },
                    e.clientX,
                    e.clientY
                  );
                }}
              >
                <span className="tree-group-title">
                  {openGroups.ffd ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>FFD Blocks</span>
                </span>
                <span className="tree-actions">
                  <button
                    type="button"
                    className="vis-btn"
                    title="Add FFD Block"
                    onClick={(e) => {
                      e.stopPropagation();
                      if ((app.ffd_blocks?.length ?? (app.ffd ? 1 : 0)) === 0) {
                        props.onCreateDefaultFfd();
                      } else {
                        props.onSelect({ kind: "ffd" });
                      }
                    }}
                  >
                    <Add16Regular />
                  </button>
                  <span className="tree-count">{app.ffd_blocks?.length ?? (app.ffd ? 1 : 0)}</span>
                </span>
              </div>
              {openGroups.ffd && (
                <>
                  {(app.ffd_blocks && app.ffd_blocks.length > 0
                    ? app.ffd_blocks
                    : app.ffd
                      ? [
                          {
                            index: 1,
                            name: app.ffd.name,
                            dim: 3 as const,
                            n_cp: app.ffd.n_cp,
                            nesting_mode: "root" as const
                          }
                        ]
                      : []
                  )
                    .filter((b) => matches(b.name, `ffd ${b.dim}d ${b.nesting_mode}`))
                    .map((b) => {
                      const isSel =
                        (selection.kind === "ffd_block" && selection.index === b.index) ||
                        (selection.kind === "ffd" && props.activeFfdBlockIndex === b.index);
                      const nestTag =
                        b.nesting_mode === "param_space"
                          ? "PARAM"
                          : b.nesting_mode === "physical_additive"
                            ? "ADD"
                            : "ROOT";
                      return (
                        <div
                          key={`ffd:${b.index}`}
                          className={`tree-row ${isSel ? "selected" : ""}`}
                          onClick={() => props.onSelectFfdBlock(b.index)}
                          onContextMenu={(e) => {
                            e.preventDefault();
                            e.stopPropagation();
                            props.onSelectFfdBlock(b.index);
                            props.onContextMenu({ source: "tree_ffd", hasFfd: true }, e.clientX, e.clientY);
                          }}
                        >
                          <span className="tree-label">
                            <span
                              className="role-swatch"
                              style={{ background: b.dim === 2 ? "var(--cad-ok)" : "var(--cad-accent)" }}
                            />
                            <span className="tree-label-text">{b.name}</span>
                          </span>
                          <span className="tree-actions">
                            <span className="role-pill">{b.dim}D</span>
                            <span className="role-pill">{nestTag}</span>
                            <span className="tree-count">{b.n_cp.join("×")}</span>
                          </span>
                        </div>
                      );
                    })}
                  {matches("Turbomachinery", "turbo endwall mixing") && (
                    <div
                      className={`tree-row ${selection.kind === "turbomachinery" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "turbomachinery" })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Turbomachinery</span>
                      </span>
                      <span className="role-pill">{app.turbomachinery ? "ON" : "OFF"}</span>
                    </div>
                  )}
                </>
              )}
            </div>

            {/* Design Variables */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("dv")}>
                <span className="tree-group-title">
                  {openGroups.dv ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Design Variables</span>
                </span>
                <span className="tree-actions">
                  <button
                    type="button"
                    className="vis-btn"
                    title="Inspect / Add Design Variable"
                    onClick={(e) => {
                      e.stopPropagation();
                      props.onSelect({ kind: "ffd" });
                    }}
                  >
                    <Add16Regular />
                  </button>
                  <span className="tree-count">{app.design_variables.length}</span>
                </span>
              </div>
              {openGroups.dv &&
                app.design_variables
                  .filter((dv) => matches(dv.name, dv.kind))
                  .map((dv) => {
                    const key = `dv:${dv.name}`;
                    const sel = selection.kind === "dv" && selection.name === dv.name;
                    return (
                      <div
                        key={key}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "dv", name: dv.name })}
                        onContextMenu={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                          props.onContextMenu(
                            { source: "tree_dv", name: dv.name },
                            e.clientX,
                            e.clientY
                          );
                        }}
                      >
                        <span className="tree-label">
                          {editingKey === key ? (
                            <input
                              className="tree-inline-input"
                              autoFocus
                              value={draftName}
                              onChange={(e) => setDraftName(e.target.value)}
                              onBlur={() =>
                                commitRename((n) => props.onRenameDv(dv.name, n), dv.name)
                              }
                              onKeyDown={(e) => {
                                if (e.key === "Enter") {
                                  commitRename((n) => props.onRenameDv(dv.name, n), dv.name);
                                }
                                if (e.key === "Escape") setEditingKey(null);
                              }}
                              onClick={(e) => e.stopPropagation()}
                            />
                          ) : (
                            <span className="tree-label-text">{dv.name}</span>
                          )}
                        </span>
                        <span className="tree-actions">
                          <span className="tree-count">{dv.n_params}</span>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Rename"
                            onClick={(e) => {
                              e.stopPropagation();
                              startRename(key, dv.name);
                            }}
                          >
                            <Edit16Regular />
                          </button>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Delete"
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onDeleteDv(dv.name);
                            }}
                          >
                            <Delete16Regular />
                          </button>
                        </span>
                      </div>
                    );
                  })}
            </div>

            {/* Surface Constraints */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("scon")}>
                <span className="tree-group-title">
                  {openGroups.scon ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Surface Constraints</span>
                </span>
                <span className="tree-actions">
                  <button
                    type="button"
                    className="vis-btn"
                    title="Inspect / Add Surface Constraint"
                    onClick={(e) => {
                      e.stopPropagation();
                      props.onSelect({ kind: "none" });
                    }}
                  >
                    <Add16Regular />
                  </button>
                  <span className="tree-count">{app.surface_constraints.length}</span>
                </span>
              </div>
              {openGroups.scon &&
                app.surface_constraints
                  .filter((sc) => matches(sc.name, sc.kind))
                  .map((sc) => {
                    const sel = selection.kind === "surface_constraint" && selection.name === sc.name;
                    return (
                      <div
                        key={`scon:${sc.name}`}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "surface_constraint", name: sc.name })}
                      >
                        <span className="tree-label">
                          <span className="tree-label-text">{sc.name}</span>
                        </span>
                        <span className="tree-actions">
                          <span className="role-pill">
                            {SC_BADGE_LABELS[sc.kind] ?? sc.kind.toUpperCase()}
                          </span>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Delete"
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onDeleteSurfaceConstraint(sc.name);
                            }}
                          >
                            <Delete16Regular />
                          </button>
                        </span>
                      </div>
                    );
                  })}
            </div>

            {/* Geometric Constraints */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("con")}>
                <span className="tree-group-title">
                  {openGroups.con ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Geometric Constraints</span>
                </span>
                <span className="tree-actions">
                  <button
                    type="button"
                    className="vis-btn"
                    title="Inspect / Add Geometric Constraint"
                    onClick={(e) => {
                      e.stopPropagation();
                      props.onSelect({ kind: "none" });
                    }}
                  >
                    <Add16Regular />
                  </button>
                  <span className="tree-count">{app.constraints.length}</span>
                </span>
              </div>
              {openGroups.con &&
                app.constraints
                  .filter((c) => matches(c.name, c.type))
                  .map((c) => {
                    const live = statusByName.get(c.name) ?? c;
                    const sel = selection.kind === "constraint" && selection.name === c.name;
                    const dotClass = constraintsStale ? "warn" : live.violated ? "err" : "ok";
                    return (
                      <div
                        key={`con:${c.name}`}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "constraint", name: c.name })}
                        onContextMenu={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                          props.onContextMenu(
                            { source: "tree_constraint", name: c.name },
                            e.clientX,
                            e.clientY
                          );
                        }}
                      >
                        <span className="tree-label">
                          <span className={`status-dot ${dotClass}`} />
                          <span className="tree-label-text">{c.name}</span>
                        </span>
                        <span className="tree-actions">
                          <span
                            className={`status-badge ${
                              constraintsStale ? "warn" : live.violated ? "err" : "ok"
                            }`}
                          >
                            {constraintsStale ? "STALE" : live.violated ? "FAIL" : "OK"}
                          </span>
                          <button
                            type="button"
                            className="vis-btn"
                            title="Delete"
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onDeleteConstraint(c.name);
                            }}
                          >
                            <Delete16Regular />
                          </button>
                        </span>
                      </div>
                    );
                  })}
            </div>

            {/* Obstacles */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("obs")}>
                <span className="tree-group-title">
                  {openGroups.obs ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Obstacles</span>
                </span>
                <span className="tree-count">{app.obstacles.length}</span>
              </div>
              {openGroups.obs &&
                app.obstacles
                  .filter((o) => matches(o.name, o.mode))
                  .map((o) => {
                    const key = `obstacle:${o.index}`;
                    const hidden = isItemHidden(hiddenKeys, key);
                    const sel = selection.kind === "obstacle" && selection.index === o.index;
                    return (
                      <div
                        key={key}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "obstacle", index: o.index })}
                        onContextMenu={(e) => {
                          e.preventDefault();
                          e.stopPropagation();
                          props.onContextMenu(
                            { source: "tree_obstacle", index: o.index, name: o.name },
                            e.clientX,
                            e.clientY
                          );
                        }}
                      >
                        <span className="tree-label">
                          <span
                            className="role-swatch"
                            style={{
                              background:
                                o.mode === "contain_inside" ? "var(--cad-ok)" : "var(--cad-warn)"
                            }}
                          />
                          <span className="tree-label-text">{o.name}</span>
                        </span>
                        <span className="tree-actions">
                          <button
                            type="button"
                            className={`vis-btn ${hidden ? "mode-hidden" : "mode-solid"}`}
                            title={hidden ? "Show" : "Hide"}
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onToggleVisibility(key);
                            }}
                          >
                            {hidden ? <EyeOff16Regular /> : <Eye16Regular />}
                          </button>
                        </span>
                      </div>
                    );
                  })}
            </div>

            {/* Solver & Output */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("solve")}>
                <span className="tree-group-title">
                  {openGroups.solve ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
                  <span>Solver &amp; Output</span>
                </span>
                <span className="tree-count">2</span>
              </div>
              {openGroups.solve && (
                <>
                  {matches("IDWarp") && (
                    <div
                      className={`tree-row ${selection.kind === "idwarp" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "idwarp" })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">IDWarp</span>
                      </span>
                      <span className="role-pill">
                        {app.idwarp ? app.idwarp.rotation_extractor.slice(0, 4).toUpperCase() : "DEF"}
                      </span>
                    </div>
                  )}
                  {matches("Output") && (
                    <div
                      className={`tree-row ${selection.kind === "output" ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "output" })}
                    >
                      <span className="tree-label">
                        <span className="tree-label-text">Output</span>
                      </span>
                      <span className="role-pill">
                        {app.output?.cgns_export ? "CGNS" : ""}
                        {app.output?.cgns_export && app.output?.vtk_export ? "+" : ""}
                        {app.output?.vtk_export ? "VTK" : !app.output?.cgns_export ? "NONE" : ""}
                      </span>
                    </div>
                  )}
                </>
              )}
            </div>
          </>
        )}
      </div>
    </aside>
  );
}
