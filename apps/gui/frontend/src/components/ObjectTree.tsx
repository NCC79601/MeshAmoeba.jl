import { useState } from "react";
import type { AppStatePayload, ConstraintTelemetry, SelectionItem } from "../api/types";
import { isItemHidden } from "../state/store";

const ROLE_HEX: Record<string, string> = {
  moving: "#4b88c9",
  fixed: "#64748b",
  periodic: "#14b8a6",
  symmetry: "#d97706",
  free: "#94a3b8"
};

export interface ObjectTreeProps {
  app: AppStatePayload | null;
  liveConstraints: ConstraintTelemetry[];
  selection: SelectionItem;
  hiddenKeys: Record<string, boolean>;
  onSelect: (sel: SelectionItem) => void;
  onToggleVisibility: (key: string) => void;
  onRenameRefGeom: (oldName: string, newName: string) => void;
  onDeleteRefGeom: (name: string) => void;
  onRenameDv: (oldName: string, newName: string) => void;
  onDeleteDv: (name: string) => void;
  onDeleteConstraint: (name: string) => void;
}

export function ObjectTree(props: ObjectTreeProps) {
  const { app, liveConstraints, selection, hiddenKeys } = props;
  const [collapsed, setCollapsed] = useState(false);
  const [openGroups, setOpenGroups] = useState<Record<string, boolean>>({
    mesh: true,
    ref: true,
    ffd: true,
    dv: true,
    con: true,
    obs: true
  });
  const [editingKey, setEditingKey] = useState<string | null>(null);
  const [draftName, setDraftName] = useState("");

  if (collapsed) {
    return (
      <aside className="side-panel left-panel collapsed">
        <button className="icon-btn" title="Expand Object Tree" onClick={() => setCollapsed(false)}>
          &raquo;
        </button>
      </aside>
    );
  }

  const toggleGroup = (k: string) => setOpenGroups((g) => ({ ...g, [k]: !g[k] }));
  const startRename = (key: string, current: string) => {
    setEditingKey(key);
    setDraftName(current);
  };
  const commitRename = (cb: (oldName: string, newName: string) => void, oldName: string) => {
    const trimmed = draftName.trim();
    setEditingKey(null);
    if (trimmed && trimmed !== oldName) cb(oldName, trimmed);
  };

  const statusByName = new Map(liveConstraints.map((c) => [c.name, c]));

  return (
    <aside className="side-panel left-panel">
      <div className="panel-header">
        <span>Object Tree</span>
        <button className="icon-btn" title="Collapse" onClick={() => setCollapsed(true)}>
          &laquo;
        </button>
      </div>
      <div className="panel-scroll">
        {!app ? (
          <div className="field-label" style={{ padding: 8 }}>
            No configuration loaded. Use File &rarr; Load Config.
          </div>
        ) : (
          <>
            {/* Mesh & Patches */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("mesh")}>
                <span>{openGroups.mesh ? "▾" : "▸"} Mesh &amp; Patches</span>
                <span className="badge-tiny">
                  {app.zones.reduce((acc, z) => acc + z.patches.length, 0)}
                </span>
              </div>
              {openGroups.mesh &&
                app.zones.map((z) =>
                  z.patches.map((p) => {
                    const key = `patch:${z.zone_index}:${p.name}`;
                    const hidden = isItemHidden(hiddenKeys, key);
                    const sel =
                      selection.kind === "patch" &&
                      selection.zoneIndex === z.zone_index &&
                      selection.name === p.name;
                    return (
                      <div
                        key={key}
                        className={`tree-row ${sel ? "selected" : ""}`}
                        onClick={() => props.onSelect({ kind: "patch", zoneIndex: z.zone_index, name: p.name })}
                      >
                        <span className="tree-label">
                          <span className="role-chip" style={{ background: ROLE_HEX[p.role] ?? "#64748b" }} />
                          <span>{p.name}</span>
                        </span>
                        <span className="tree-actions">
                          <span className="badge-tiny">{p.role}</span>
                          <button
                            className="icon-btn"
                            title={hidden ? "Show" : "Hide"}
                            onClick={(e) => {
                              e.stopPropagation();
                              props.onToggleVisibility(key);
                            }}
                          >
                            {hidden ? "○" : "●"}
                          </button>
                        </span>
                      </div>
                    );
                  })
                )}
            </div>

            {/* Reference Geometry */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("ref")}>
                <span>{openGroups.ref ? "▾" : "▸"} Reference Geometry</span>
                <span className="badge-tiny">{app.ref_geom.length}</span>
              </div>
              {openGroups.ref &&
                app.ref_geom.map((rg) => {
                  const key = `ref:${rg.name}`;
                  const hidden = isItemHidden(hiddenKeys, key);
                  const sel = selection.kind === "ref_geom" && selection.name === rg.name;
                  return (
                    <div
                      key={key}
                      className={`tree-row ${sel ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "ref_geom", name: rg.name })}
                    >
                      <span className="tree-label">
                        <span className="role-chip" style={{ background: "#10b981" }} />
                        {editingKey === key ? (
                          <input
                            className="input"
                            autoFocus
                            value={draftName}
                            onChange={(e) => setDraftName(e.target.value)}
                            onBlur={() => commitRename(props.onRenameRefGeom, rg.name)}
                            onKeyDown={(e) => {
                              if (e.key === "Enter") commitRename(props.onRenameRefGeom, rg.name);
                              if (e.key === "Escape") setEditingKey(null);
                            }}
                            onClick={(e) => e.stopPropagation()}
                          />
                        ) : (
                          <span>{rg.name}</span>
                        )}
                      </span>
                      <span className="tree-actions">
                        <button
                          className="icon-btn"
                          title="Rename"
                          onClick={(e) => {
                            e.stopPropagation();
                            startRename(key, rg.name);
                          }}
                        >
                          ✎
                        </button>
                        <button
                          className="icon-btn"
                          title="Delete"
                          onClick={(e) => {
                            e.stopPropagation();
                            props.onDeleteRefGeom(rg.name);
                          }}
                        >
                          ×
                        </button>
                        <button
                          className="icon-btn"
                          title={hidden ? "Show" : "Hide"}
                          onClick={(e) => {
                            e.stopPropagation();
                            props.onToggleVisibility(key);
                          }}
                        >
                          {hidden ? "○" : "●"}
                        </button>
                      </span>
                    </div>
                  );
                })}
            </div>

            {/* FFD Blocks */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("ffd")}>
                <span>{openGroups.ffd ? "▾" : "▸"} FFD Blocks</span>
                <span className="badge-tiny">{app.ffd ? 1 : 0}</span>
              </div>
              {openGroups.ffd && app.ffd && (
                <div
                  className={`tree-row ${selection.kind === "ffd" ? "selected" : ""}`}
                  onClick={() => props.onSelect({ kind: "ffd" })}
                >
                  <span className="tree-label">
                    <span className="role-chip" style={{ background: "#3b82f6" }} />
                    <span>{app.ffd.name}</span>
                  </span>
                  <span className="badge-tiny">{app.ffd.n_cp.join("×")}</span>
                </div>
              )}
            </div>

            {/* Design Variables */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("dv")}>
                <span>{openGroups.dv ? "▾" : "▸"} Design Variables</span>
                <span className="badge-tiny">{app.design_variables.length}</span>
              </div>
              {openGroups.dv &&
                app.design_variables.map((dv) => {
                  const key = `dv:${dv.name}`;
                  const sel = selection.kind === "dv" && selection.name === dv.name;
                  return (
                    <div
                      key={key}
                      className={`tree-row ${sel ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "dv", name: dv.name })}
                    >
                      <span className="tree-label">
                        {editingKey === key ? (
                          <input
                            className="input"
                            autoFocus
                            value={draftName}
                            onChange={(e) => setDraftName(e.target.value)}
                            onBlur={() => commitRename(props.onRenameDv, dv.name)}
                            onKeyDown={(e) => {
                              if (e.key === "Enter") commitRename(props.onRenameDv, dv.name);
                              if (e.key === "Escape") setEditingKey(null);
                            }}
                            onClick={(e) => e.stopPropagation()}
                          />
                        ) : (
                          <span>{dv.name}</span>
                        )}
                      </span>
                      <span className="tree-actions">
                        <button
                          className="icon-btn"
                          title="Rename"
                          onClick={(e) => {
                            e.stopPropagation();
                            startRename(key, dv.name);
                          }}
                        >
                          ✎
                        </button>
                        <button
                          className="icon-btn"
                          title="Delete"
                          onClick={(e) => {
                            e.stopPropagation();
                            props.onDeleteDv(dv.name);
                          }}
                        >
                          ×
                        </button>
                      </span>
                    </div>
                  );
                })}
            </div>

            {/* Constraints */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("con")}>
                <span>{openGroups.con ? "▾" : "▸"} Constraints</span>
                <span className="badge-tiny">{app.constraints.length}</span>
              </div>
              {openGroups.con &&
                app.constraints.map((c) => {
                  const live = statusByName.get(c.name) ?? c;
                  const sel = selection.kind === "constraint" && selection.name === c.name;
                  return (
                    <div
                      key={`con:${c.name}`}
                      className={`tree-row ${sel ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "constraint", name: c.name })}
                    >
                      <span className="tree-label">
                        <span>{c.name}</span>
                      </span>
                      <span className="tree-actions">
                        <span className={`badge-tiny ${live.violated ? "err" : "ok"}`}>
                          {live.violated ? "FAIL" : "OK"}
                        </span>
                        <button
                          className="icon-btn"
                          title="Delete"
                          onClick={(e) => {
                            e.stopPropagation();
                            props.onDeleteConstraint(c.name);
                          }}
                        >
                          ×
                        </button>
                      </span>
                    </div>
                  );
                })}
            </div>

            {/* Obstacles */}
            <div className="tree-group">
              <div className="tree-group-header" onClick={() => toggleGroup("obs")}>
                <span>{openGroups.obs ? "▾" : "▸"} Obstacles</span>
                <span className="badge-tiny">{app.obstacles.length}</span>
              </div>
              {openGroups.obs &&
                app.obstacles.map((o) => {
                  const key = `obstacle:${o.index}`;
                  const hidden = isItemHidden(hiddenKeys, key);
                  const sel = selection.kind === "obstacle" && selection.index === o.index;
                  return (
                    <div
                      key={key}
                      className={`tree-row ${sel ? "selected" : ""}`}
                      onClick={() => props.onSelect({ kind: "obstacle", index: o.index })}
                    >
                      <span className="tree-label">
                        <span
                          className="role-chip"
                          style={{ background: o.mode === "contain_inside" ? "#10b981" : "#f59e0b" }}
                        />
                        <span>{o.name}</span>
                      </span>
                      <span className="tree-actions">
                        <button
                          className="icon-btn"
                          title={hidden ? "Show" : "Hide"}
                          onClick={(e) => {
                            e.stopPropagation();
                            props.onToggleVisibility(key);
                          }}
                        >
                          {hidden ? "○" : "●"}
                        </button>
                      </span>
                    </div>
                  );
                })}
            </div>
          </>
        )}
      </div>
    </aside>
  );
}
