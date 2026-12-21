import { useEffect, useState } from "react";
import { Button, Checkbox, Select } from "@fluentui/react-components";
import { Add16Regular, Delete16Regular, Edit16Regular } from "@fluentui/react-icons";
import type { AppStatePayload, SelectionItem, SurfaceConstraintItem, Vec3 } from "../api/types";

export interface SurfaceConstraintEditorProps {
  app: AppStatePayload;
  selection: SelectionItem;
  busy?: boolean;
  onSurfaceConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onSelectSurfaceConstraint: (name: string) => void;
}

type ScKind = "mirrored_cp" | "plane_projection" | "endwall_projection" | "mixing_plane";

const SC_BADGE_LABELS: Record<string, string> = {
  mirrored_cp: "MIRROR",
  plane_projection: "PLANE",
  endwall_projection: "ENDWALL",
  mixing_plane: "MIXING"
};

function parseIntList(raw: string): number[] {
  return raw
    .split(",")
    .map((s) => parseInt(s.trim(), 10))
    .filter((v) => !Number.isNaN(v) && v >= 1);
}

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function SurfaceConstraintEditor(props: SurfaceConstraintEditorProps) {
  const { app, selection, busy } = props;
  const [formOpen, setFormOpen] = useState(false);
  const [editingName, setEditingName] = useState<string | null>(null);

  const [name, setName] = useState("");
  const [kind, setKind] = useState<ScKind>("mirrored_cp");
  const [patches, setPatches] = useState<string[]>([]);
  const [srcIdx, setSrcIdx] = useState("1");
  const [mirIdx, setMirIdx] = useState("2");
  const [clampIdx, setClampIdx] = useState("");
  const [nodeIdx, setNodeIdx] = useState("");
  const [refPlane, setRefPlane] = useState("");
  const [origin, setOrigin] = useState<[string, string, string]>(["0", "0", "0"]);
  const [normal, setNormal] = useState<[string, string, string]>(["0", "1", "0"]);
  const [formError, setFormError] = useState<string | null>(null);

  const allPatches = app.zones.flatMap((z) => z.patches.map((p) => p.name));
  const planeRefs = app.ref_geom.filter((r) => r.kind === "plane");

  const loadIntoForm = (sc: SurfaceConstraintItem) => {
    setEditingName(sc.name);
    setName(sc.name);
    setKind((sc.kind as ScKind) || "mirrored_cp");
    setPatches([...(sc.patches ?? [])]);
    setSrcIdx((sc.src_indices ?? []).join(", "));
    setMirIdx((sc.mirror_indices ?? []).join(", "));
    setClampIdx((sc.clamped_indices ?? []).join(", "));
    setNodeIdx((sc.node_indices ?? []).join(", "));
    setRefPlane(sc.ref_plane ?? "");
    const o = sc.origin ?? [0, 0, 0];
    setOrigin([String(o[0]), String(o[1]), String(o[2])]);
    const n = sc.normal ?? [0, 1, 0];
    setNormal([String(n[0]), String(n[1]), String(n[2])]);
    setFormError(null);
    setFormOpen(true);
  };

  const openCreateForm = () => {
    setEditingName(null);
    setName("");
    setKind("mirrored_cp");
    setPatches([]);
    setSrcIdx("1");
    setMirIdx("2");
    setClampIdx("");
    setNodeIdx("");
    setRefPlane("");
    setOrigin(["0", "0", "0"]);
    setNormal(["0", "1", "0"]);
    setFormError(null);
    setFormOpen(true);
  };

  useEffect(() => {
    if (selection.kind === "surface_constraint") {
      const sc = app.surface_constraints.find((s) => s.name === selection.name);
      if (sc) loadIntoForm(sc);
    }
  }, [selection, app.surface_constraints]);

  const handleSubmit = async () => {
    const src = parseIntList(srcIdx);
    const mir = parseIntList(mirIdx);
    const clp = parseIntList(clampIdx);
    const nidx = parseIntList(nodeIdx);
    const origVec: Vec3 = [num(origin[0], 0), num(origin[1], 0), num(origin[2], 0)];
    const normVec: Vec3 = [num(normal[0], 0), num(normal[1], 1), num(normal[2], 0)];

    if (kind === "mirrored_cp" && src.length !== mir.length) {
      setFormError("src_indices and mirror_indices must have equal length.");
      return;
    }
    if ((kind === "mirrored_cp" || kind === "plane_projection") && !refPlane) {
      if (Math.hypot(normVec[0], normVec[1], normVec[2]) <= 0) {
        setFormError("Normal vector must be non-zero when no ref_plane is chosen.");
        return;
      }
    }
    setFormError(null);

    const ok = await props.onSurfaceConstraintAction({
      action: editingName ? "update" : "create",
      name: editingName ?? name.trim(),
      kind,
      type: kind,
      patches,
      src_indices: kind === "mirrored_cp" ? src : [],
      mirror_indices: kind === "mirrored_cp" ? mir : [],
      clamped_indices: kind === "mirrored_cp" ? clp : [],
      node_indices: kind === "mirrored_cp" ? [] : nidx,
      origin: origVec,
      normal: normVec,
      ref_plane: kind === "mirrored_cp" || kind === "plane_projection" ? refPlane : ""
    });
    if (ok) {
      setFormOpen(false);
      setEditingName(null);
    }
  };

  const togglePatch = (pn: string, checked: boolean) => {
    setPatches((prev) =>
      checked ? (prev.includes(pn) ? prev : [...prev, pn]) : prev.filter((x) => x !== pn)
    );
  };

  return (
    <div className={`insp-card ${selection.kind === "surface_constraint" ? "highlighted" : ""}`}>
      <div className="insp-header">
        <span>Surface Constraints</span>
        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <Button
            size="small"
            appearance="subtle"
            icon={<Add16Regular />}
            onClick={openCreateForm}
            title="Add Surface Constraint"
          />
          <span className="tree-count">{app.surface_constraints.length}</span>
        </div>
      </div>

      {formOpen && (
        <div
          style={{
            padding: 7,
            marginBottom: 8,
            border: "1px solid var(--cad-accent-border)",
            borderRadius: 4,
            background: "var(--cad-bg-panel)"
          }}
        >
          <div className="insp-subtitle" style={{ marginTop: 0 }}>
            {editingName ? `Edit: ${editingName}` : "New Surface Constraint"}
          </div>
          {!editingName && (
            <div className="field-row">
              <span className="field-label">Name</span>
              <input
                className="cad-input"
                style={{ width: 145 }}
                placeholder="Auto (e.g. sc_1)"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </div>
          )}
          <div className="field-row">
            <span className="field-label">Type</span>
            <Select
              size="small"
              style={{ width: 145 }}
              value={kind}
              onChange={(_, d) => setKind(d.value as ScKind)}
            >
              <option value="mirrored_cp">mirrored_cp</option>
              <option value="plane_projection">plane_projection</option>
              <option value="endwall_projection">endwall_projection</option>
              <option value="mixing_plane">mixing_plane</option>
            </Select>
          </div>

          {kind === "mirrored_cp" ? (
            <>
              <div className="field-row">
                <span className="field-label">src_indices</span>
                <input
                  className="cad-input"
                  style={{ width: 145 }}
                  placeholder="1, 3"
                  value={srcIdx}
                  onChange={(e) => setSrcIdx(e.target.value)}
                />
              </div>
              <div className="field-row">
                <span className="field-label">mirror_indices</span>
                <input
                  className="cad-input"
                  style={{ width: 145 }}
                  placeholder="2, 4"
                  value={mirIdx}
                  onChange={(e) => setMirIdx(e.target.value)}
                />
              </div>
              <div className="field-row">
                <span className="field-label">clamped_indices</span>
                <input
                  className="cad-input"
                  style={{ width: 145 }}
                  placeholder="optional"
                  value={clampIdx}
                  onChange={(e) => setClampIdx(e.target.value)}
                />
              </div>
            </>
          ) : (
            <>
              <div className="field-stack">
                <span className="field-label">Patches</span>
                <div className="chip-check-grid">
                  {allPatches.map((pn) => (
                    <Checkbox
                      key={`sc-p-${pn}`}
                      size="medium"
                      label={pn}
                      checked={patches.includes(pn)}
                      onChange={(_, d) => togglePatch(pn, Boolean(d.checked))}
                    />
                  ))}
                </div>
              </div>
              <div className="field-row">
                <span className="field-label">node_indices</span>
                <input
                  className="cad-input"
                  style={{ width: 145 }}
                  placeholder="optional (CSV)"
                  value={nodeIdx}
                  onChange={(e) => setNodeIdx(e.target.value)}
                />
              </div>
            </>
          )}

          {(kind === "mirrored_cp" || kind === "plane_projection") && (
            <>
              <div className="field-row">
                <span className="field-label">Ref Plane</span>
                <Select
                  size="small"
                  style={{ width: 145 }}
                  value={refPlane}
                  onChange={(_, d) => setRefPlane(d.value)}
                >
                  <option value="">(custom plane)</option>
                  {planeRefs.map((r) => (
                    <option key={r.name} value={r.name}>
                      {r.name}
                    </option>
                  ))}
                </Select>
              </div>
              {!refPlane && (
                <>
                  <div className="field-stack">
                    <span className="field-label">Origin</span>
                    <div className="vec3-grid">
                      {(["X", "Y", "Z"] as const).map((lbl, i) => (
                        <div key={lbl} className="vec3-cell">
                          <span className="vec3-axis">{lbl}</span>
                          <input
                            className="cad-input"
                            type="number"
                            step="0.01"
                            value={origin[i]}
                            onChange={(e) => {
                              const next = [...origin] as [string, string, string];
                              next[i] = e.target.value;
                              setOrigin(next);
                            }}
                          />
                        </div>
                      ))}
                    </div>
                  </div>
                  <div className="field-stack">
                    <span className="field-label">Normal</span>
                    <div className="vec3-grid">
                      {(["X", "Y", "Z"] as const).map((lbl, i) => (
                        <div key={lbl} className="vec3-cell">
                          <span className="vec3-axis">{lbl}</span>
                          <input
                            className="cad-input"
                            type="number"
                            step="0.1"
                            value={normal[i]}
                            onChange={(e) => {
                              const next = [...normal] as [string, string, string];
                              next[i] = e.target.value;
                              setNormal(next);
                            }}
                          />
                        </div>
                      ))}
                    </div>
                  </div>
                </>
              )}
            </>
          )}

          {formError && (
            <div className="hint-text" style={{ color: "var(--cad-err)", marginBottom: 4 }}>
              {formError}
            </div>
          )}
          <div className="field-row" style={{ marginBottom: 0 }}>
            <Button size="small" appearance="primary" style={{ flex: 1 }} disabled={busy} onClick={() => void handleSubmit()}>
              {editingName ? "Save" : "Create"}
            </Button>
            <Button
              size="small"
              appearance="secondary"
              onClick={() => {
                setFormOpen(false);
                setEditingName(null);
              }}
            >
              Cancel
            </Button>
          </div>
        </div>
      )}

      {app.surface_constraints.length === 0 ? (
        <div className="hint-text">No surface constraints configured.</div>
      ) : (
        app.surface_constraints.map((sc) => (
          <div
            key={sc.name}
            className="field-row"
            style={{
              padding: "3px 5px",
              borderRadius: 4,
              background:
                selection.kind === "surface_constraint" && selection.name === sc.name
                  ? "var(--cad-bg-selected)"
                  : "transparent"
            }}
          >
            <span
              style={{ fontWeight: 500, cursor: "pointer", overflow: "hidden", textOverflow: "ellipsis" }}
              onClick={() => props.onSelectSurfaceConstraint(sc.name)}
            >
              {sc.name}
            </span>
            <div style={{ display: "flex", alignItems: "center", gap: 2 }}>
              <span className="role-pill">{SC_BADGE_LABELS[sc.kind] ?? sc.kind.toUpperCase()}</span>
              <button
                type="button"
                className="vis-btn"
                title="Edit"
                onClick={() => loadIntoForm(sc)}
              >
                <Edit16Regular />
              </button>
              <button
                type="button"
                className="vis-btn"
                title="Delete"
                disabled={busy}
                onClick={() =>
                  props.onSurfaceConstraintAction({ action: "delete", name: sc.name })
                }
              >
                <Delete16Regular />
              </button>
            </div>
          </div>
        ))
      )}
    </div>
  );
}
