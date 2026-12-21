import { useEffect, useRef, useState } from "react";
import type { PointerEvent as ReactPointerEvent } from "react";
import { Button, Checkbox, Select, Switch } from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowResetRegular,
  Delete16Regular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  FFDBlockInfo,
  FfdEditMode,
  SelectionItem,
  TurbomachineryInfo
} from "../api/types";

export interface FfdBlockEditorProps {
  app: AppStatePayload;
  selection: SelectionItem;
  activeFfdBlockIndex: number;
  ffdEditMode: FfdEditMode;
  busy?: boolean;
  onSelectBlock: (index: number) => void;
  onSelectTurbomachinery: () => void;
  onFfdEditMode: (mode: FfdEditMode) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onResetCps: () => void;
}

function num(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function intNum(raw: string, fallback: number, minVal = 0): number {
  const n = parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : Math.max(minVal, n);
}

function parseFloatList(raw: string): number[] {
  return raw
    .split(",")
    .map((s) => parseFloat(s.trim()))
    .filter((v) => Number.isFinite(v));
}

function Meridional2DSvgEditor(props: {
  block: FFDBlockInfo;
  busy?: boolean;
  onCommitCp: (cpIndex1Based: number, pos: [number, number]) => void;
}) {
  const { block, busy, onCommitCp } = props;
  const svgRef = useRef<SVGSVGElement | null>(null);
  const [selectedCp, setSelectedCp] = useState<number>(1);
  const [dragIdx, setDragIdx] = useState<number | null>(null);
  const [localPts, setLocalPts] = useState<[number, number][]>([]);
  const [zDraft, setZDraft] = useState("0");
  const [rDraft, setRDraft] = useState("0");
  const dragBoundsRef = useRef<{ minZ: number; maxZ: number; minR: number; maxR: number } | null>(null);
  const dragStartPxRef = useRef<{ x: number; y: number } | null>(null);
  const dragMovedRef = useRef<boolean>(false);
  const dragOrigPtsRef = useRef<[number, number][]>([]);

  useEffect(() => {
    const pts = block.cp_coords0.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
    setLocalPts(pts);
    const clampedIdx = Math.min(Math.max(1, selectedCp), Math.max(1, pts.length));
    setSelectedCp(clampedIdx);
    const cur = pts[clampedIdx - 1];
    if (cur) {
      setZDraft(String(Number(cur[0].toFixed(5))));
      setRDraft(String(Number(cur[1].toFixed(5))));
    }
  }, [block]);

  useEffect(() => {
    const cur = localPts[selectedCp - 1];
    if (cur && dragIdx === null) {
      setZDraft(String(Number(cur[0].toFixed(5))));
      setRDraft(String(Number(cur[1].toFixed(5))));
    }
  }, [selectedCp, localPts, dragIdx]);

  const W = 268;
  const H = 176;
  const pad = 24;

  const zs = localPts.map((p) => p[0]);
  const rs = localPts.map((p) => p[1]);
  const rawMinZ = zs.length > 0 ? Math.min(...zs) : 0;
  const rawMaxZ = zs.length > 0 ? Math.max(...zs) : 1;
  const rawMinR = rs.length > 0 ? Math.min(...rs) : 0;
  const rawMaxR = rs.length > 0 ? Math.max(...rs) : 1;
  const spanZ = Math.max(1e-3, rawMaxZ - rawMinZ);
  const spanR = Math.max(1e-3, rawMaxR - rawMinR);
  const frozen = dragBoundsRef.current;
  const minZ = frozen ? frozen.minZ : rawMinZ - 0.15 * spanZ;
  const maxZ = frozen ? frozen.maxZ : rawMaxZ + 0.15 * spanZ;
  const minR = frozen ? frozen.minR : rawMinR - 0.15 * spanR;
  const maxR = frozen ? frozen.maxR : rawMaxR + 0.15 * spanR;

  const toSx = (z: number) => pad + ((z - minZ) / (maxZ - minZ)) * (W - 2 * pad);
  const toSy = (r: number) => H - pad - ((r - minR) / (maxR - minR)) * (H - 2 * pad);
  const fromClient = (clientX: number, clientY: number): [number, number] => {
    const rect = svgRef.current?.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return [0, 0];
    const x = ((clientX - rect.left) / rect.width) * W;
    const y = ((clientY - rect.top) / rect.height) * H;
    const z = minZ + ((x - pad) / (W - 2 * pad)) * (maxZ - minZ);
    const r = minR + ((H - pad - y) / (H - 2 * pad)) * (maxR - minR);
    return [z, r];
  };

  const handlePointerMove = (e: ReactPointerEvent<SVGSVGElement>) => {
    if (dragIdx === null) return;
    if (!dragMovedRef.current && dragStartPxRef.current) {
      const dist = Math.hypot(
        e.clientX - dragStartPxRef.current.x,
        e.clientY - dragStartPxRef.current.y
      );
      if (dist <= 2) return;
      dragMovedRef.current = true;
    }
    const pt = fromClient(e.clientX, e.clientY);
    if (!Number.isFinite(pt[0]) || !Number.isFinite(pt[1])) return;
    setLocalPts((prev) => prev.map((p, i) => (i === dragIdx - 1 ? pt : p)));
    setZDraft(String(Number(pt[0].toFixed(5))));
    setRDraft(String(Number(pt[1].toFixed(5))));
  };

  const handlePointerUp = () => {
    if (dragIdx === null) return;
    const pt = localPts[dragIdx - 1];
    const idx = dragIdx;
    const didMove = dragMovedRef.current;
    setDragIdx(null);
    dragBoundsRef.current = null;
    dragStartPxRef.current = null;
    dragMovedRef.current = false;
    if (didMove && pt && Number.isFinite(pt[0]) && Number.isFinite(pt[1])) {
      onCommitCp(idx, pt);
    }
  };

  const handlePointerCancel = () => {
    if (dragIdx === null) return;
    setDragIdx(null);
    dragBoundsRef.current = null;
    dragStartPxRef.current = null;
    dragMovedRef.current = false;
    if (dragOrigPtsRef.current.length > 0) {
      setLocalPts(dragOrigPtsRef.current);
    }
  };

  return (
    <div style={{ marginTop: 6 }}>
      <div className="insp-subtitle" style={{ marginTop: 2 }}>
        2D Meridional Control Net (z, r)
      </div>
      <svg
        ref={svgRef}
        viewBox={`0 0 ${W} ${H}`}
        width="100%"
        height={H}
        style={{
          background: "var(--cad-bg-viewport)",
          border: "1px solid var(--cad-border)",
          borderRadius: 4,
          touchAction: "none",
          display: "block"
        }}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerCancel}
      >
        <rect
          x={pad}
          y={pad}
          width={W - 2 * pad}
          height={H - 2 * pad}
          fill="none"
          stroke="var(--cad-border-strong)"
          strokeDasharray="2,2"
        />
        {block.edges.map(([a, b], i) => {
          const pa = localPts[a];
          const pb = localPts[b];
          if (!pa || !pb) return null;
          return (
            <line
              key={i}
              x1={toSx(pa[0])}
              y1={toSy(pa[1])}
              x2={toSx(pb[0])}
              y2={toSy(pb[1])}
              stroke="var(--cad-accent)"
              strokeWidth={1.2}
              strokeOpacity={0.75}
            />
          );
        })}
        {localPts.map((pt, i) => {
          const idx1 = i + 1;
          const isSel = idx1 === selectedCp;
          const cx = toSx(pt[0]);
          const cy = toSy(pt[1]);
          if (!Number.isFinite(cx) || !Number.isFinite(cy)) return null;
          return (
            <circle
              key={idx1}
              cx={cx}
              cy={cy}
              r={isSel ? 6 : 4.5}
              fill={isSel ? "var(--cad-warn)" : "var(--cad-accent)"}
              stroke="var(--cad-bg-panel)"
              strokeWidth={1.2}
              style={{ cursor: "grab" }}
              onPointerDown={(e) => {
                e.stopPropagation();
                svgRef.current?.setPointerCapture?.(e.pointerId);
                dragBoundsRef.current = { minZ, maxZ, minR, maxR };
                dragStartPxRef.current = { x: e.clientX, y: e.clientY };
                dragMovedRef.current = false;
                dragOrigPtsRef.current = localPts.map((p) => [p[0], p[1]] as [number, number]);
                setSelectedCp(idx1);
                setDragIdx(idx1);
              }}
            >
              <title>{`CP #${idx1}: z=${pt[0].toFixed(4)}, r=${pt[1].toFixed(4)}`}</title>
            </circle>
          );
        })}
        <text
          x={W / 2}
          y={H - 6}
          fill="var(--cad-text-muted)"
          fontSize="10"
          textAnchor="middle"
          fontFamily="var(--cad-font-mono)"
        >
          z (axial)
        </text>
        <text
          x={10}
          y={H / 2}
          fill="var(--cad-text-muted)"
          fontSize="10"
          textAnchor="middle"
          fontFamily="var(--cad-font-mono)"
          transform={`rotate(-90 10 ${H / 2})`}
        >
          r (radial)
        </text>
      </svg>

      {localPts.length > 0 && (
        <div style={{ marginTop: 6 }}>
          <div className="field-row" style={{ marginBottom: 4 }}>
            <span className="field-label">2D CP #{selectedCp}</span>
            <div style={{ display: "flex", gap: 4, width: 170 }}>
              <input
                className="cad-input"
                type="number"
                step="0.01"
                value={zDraft}
                onChange={(e) => setZDraft(e.target.value)}
                title="z coordinate"
              />
              <input
                className="cad-input"
                type="number"
                step="0.01"
                value={rDraft}
                onChange={(e) => setRDraft(e.target.value)}
                title="r coordinate"
              />
              <Button
                size="small"
                appearance="secondary"
                disabled={busy}
                onClick={() =>
                  onCommitCp(selectedCp, [
                    num(zDraft, localPts[selectedCp - 1]?.[0] ?? 0),
                    num(rDraft, localPts[selectedCp - 1]?.[1] ?? 0)
                  ])
                }
              >
                Set
              </Button>
            </div>
          </div>
          <div className="hint-text">Drag handles or edit (z, r) to reshape baseline meridional grid.</div>
        </div>
      )}
    </div>
  );
}

export function FfdBlockEditor(props: FfdBlockEditorProps) {
  const { app, selection, activeFfdBlockIndex, ffdEditMode, busy } = props;
  const blocks: FFDBlockInfo[] = app.ffd_blocks ?? [];
  const activeBlock =
    blocks.find((b) => b.index === activeFfdBlockIndex) ?? blocks[0] ?? null;

  const [addOpen, setAddOpen] = useState(false);
  const [showTurbo, setShowTurbo] = useState(false);

  // Add-block form
  const [newName, setNewName] = useState("");
  const [newKind, setNewKind] = useState<"box" | "control_points" | "meridional_2d">("box");
  const [newDim, setNewDim] = useState<2 | 3>(3);
  const [newNcp, setNewNcp] = useState<[string, string, string]>(["2", "2", "2"]);
  const [newDeg, setNewDeg] = useState<[string, string, string]>(["1", "1", "1"]);
  const [newParent, setNewParent] = useState("");
  const [newNesting, setNewNesting] = useState<"root" | "param_space" | "physical_additive">("root");
  const [newAutoBounds, setNewAutoBounds] = useState(true);
  const [newBmin, setNewBmin] = useState<[string, string, string]>(["-0.5", "-0.5", "-0.5"]);
  const [newBmax, setNewBmax] = useState<[string, string, string]>(["0.5", "0.5", "0.5"]);

  // Active block edit state
  const [editName, setEditName] = useState("");
  const [editNcp, setEditNcp] = useState<[string, string, string]>(["2", "2", "2"]);
  const [editDeg, setEditDeg] = useState<[string, string, string]>(["1", "1", "1"]);
  const [editClamp, setEditClamp] = useState<[[string, string], [string, string], [string, string]]>([
    ["0", "0"],
    ["0", "0"],
    ["0", "0"]
  ]);
  const [editParent, setEditParent] = useState("");
  const [editNesting, setEditNesting] = useState<"root" | "param_space" | "physical_additive">("root");
  const [boxMin, setBoxMin] = useState<[string, string, string]>(["-1", "-1", "-1"]);
  const [boxMax, setBoxMax] = useState<[string, string, string]>(["1", "1", "1"]);
  const [boxError, setBoxError] = useState<string | null>(null);

  // Turbomachinery editor state
  const [turboEnabled, setTurboEnabled] = useState(false);
  const [tipClearance, setTipClearance] = useState("");
  const [tipProfile, setTipProfile] = useState("");
  const [endwallPatches, setEndwallPatches] = useState<string[]>([]);
  const [mixingPatches, setMixingPatches] = useState<string[]>([]);
  const [mixingUv, setMixingUv] = useState<[string, string][]>([]);

  const allPatches = app.zones.flatMap((z) => z.patches.map((p) => p.name));

  useEffect(() => {
    if (!activeBlock) return;
    setEditName(activeBlock.name);
    setEditNcp([
      String(activeBlock.n_cp[0] ?? 2),
      String(activeBlock.n_cp[1] ?? 2),
      String(activeBlock.n_cp[2] ?? 2)
    ]);
    setEditDeg([
      String(activeBlock.degrees[0] ?? 1),
      String(activeBlock.degrees[1] ?? 1),
      String(activeBlock.degrees[2] ?? 1)
    ]);
    setEditClamp([
      [String(activeBlock.clamped_faces[0]?.[0] ?? 0), String(activeBlock.clamped_faces[0]?.[1] ?? 0)],
      [String(activeBlock.clamped_faces[1]?.[0] ?? 0), String(activeBlock.clamped_faces[1]?.[1] ?? 0)],
      [String(activeBlock.clamped_faces[2]?.[0] ?? 0), String(activeBlock.clamped_faces[2]?.[1] ?? 0)]
    ]);
    setEditParent(activeBlock.parent ?? "");
    setEditNesting(activeBlock.nesting_mode ?? "root");
    setBoxMin([
      String(Number((activeBlock.bmin[0] ?? -1).toFixed(5))),
      String(Number((activeBlock.bmin[1] ?? -1).toFixed(5))),
      String(Number((activeBlock.bmin[2] ?? -1).toFixed(5)))
    ]);
    setBoxMax([
      String(Number((activeBlock.bmax[0] ?? 1).toFixed(5))),
      String(Number((activeBlock.bmax[1] ?? 1).toFixed(5))),
      String(Number((activeBlock.bmax[2] ?? 1).toFixed(5)))
    ]);
    setBoxError(null);
  }, [activeBlock]);

  useEffect(() => {
    const t: TurbomachineryInfo | null | undefined = app.turbomachinery;
    setTurboEnabled(Boolean(t));
    setTipClearance(t && t.tip_clearance !== null ? String(t.tip_clearance) : "");
    setTipProfile(t ? t.tip_clearance_profile.join(", ") : "");
    setEndwallPatches(t ? [...t.endwall_patches] : []);
    setMixingPatches(t ? [...t.mixing_plane_patches] : []);
    setMixingUv(t ? t.mixing_plane_uv.map(([u, v]) => [String(u), String(v)]) : []);
  }, [app.turbomachinery]);

  const handleCreateBlock = () => {
    const dim: 2 | 3 = newKind === "meridional_2d" ? 2 : newDim;
    const ncp = Array.from({ length: dim }, (_, i) => intNum(newNcp[i], 2, 2));
    const degs = Array.from({ length: dim }, (_, i) =>
      Math.min(intNum(newDeg[i], 1, 1), Math.min(ncp[i] - 1, 3))
    );
    const hasParent = Boolean(newParent);
    const body: Record<string, unknown> = {
      action: "create_block",
      name: newName.trim(),
      kind: newKind,
      dim,
      n_cp: ncp,
      degrees: degs,
      parent: hasParent ? newParent : "",
      nesting_mode: hasParent ? (newNesting === "root" ? "param_space" : newNesting) : "root"
    };
    if (!newAutoBounds) {
      const bmin = Array.from({ length: dim }, (_, i) => parseFloat(newBmin[i]));
      const bmax = Array.from({ length: dim }, (_, i) => parseFloat(newBmax[i]));
      if (
        !bmin.every(Number.isFinite) ||
        !bmax.every(Number.isFinite) ||
        bmin.some((v, i) => v >= bmax[i])
      ) {
        setBoxError("New block Box Min must be strictly less than Box Max.");
        return;
      }
      body.bmin = bmin;
      body.bmax = bmax;
    }
    setBoxError(null);
    props.onFfdAction(body);
    setNewName("");
    setAddOpen(false);
  };

  const handleUpdateActiveBlock = () => {
    if (!activeBlock) return;
    const dim = activeBlock.dim;
    const bmin = Array.from({ length: dim }, (_, i) => parseFloat(boxMin[i]));
    const bmax = Array.from({ length: dim }, (_, i) => parseFloat(boxMax[i]));
    if (
      !bmin.every(Number.isFinite) ||
      !bmax.every(Number.isFinite) ||
      bmin.some((v, i) => v >= bmax[i])
    ) {
      setBoxError("Box Min must be strictly less than Box Max on every axis.");
      return;
    }
    setBoxError(null);
    const ncp = Array.from({ length: dim }, (_, i) => intNum(editNcp[i], 2, 2));
    const degs = Array.from({ length: dim }, (_, i) =>
      Math.min(intNum(editDeg[i], 1, 1), Math.min(ncp[i] - 1, 3))
    );
    const clamped = Array.from({ length: dim }, (_, i) => [
      intNum(editClamp[i][0], 0, 0),
      intNum(editClamp[i][1], 0, 0)
    ]);
    const hasParent = Boolean(editParent);
    props.onFfdAction({
      action: "update_block",
      block_index: activeBlock.index,
      name: editName.trim() || activeBlock.name,
      bmin,
      bmax,
      n_cp: ncp,
      degrees: degs,
      clamped_faces: clamped,
      parent: hasParent ? editParent : "",
      nesting_mode: hasParent ? (editNesting === "root" ? "param_space" : editNesting) : "root"
    });
  };

  const handleSaveTurbo = () => {
    if (!turboEnabled) {
      props.onFfdAction({ action: "set_turbomachinery", enabled: false });
      return;
    }
    const tcRaw = tipClearance.trim();
    const tcVal = tcRaw === "" ? null : parseFloat(tcRaw);
    const uvRows = mixingUv
      .map(([u, v]) => [parseFloat(u), parseFloat(v)])
      .filter(([u, v]) => Number.isFinite(u) && Number.isFinite(v));
    props.onFfdAction({
      action: "set_turbomachinery",
      enabled: true,
      tip_clearance: tcVal !== null && Number.isFinite(tcVal) ? tcVal : null,
      tip_clearance_profile: parseFloatList(tipProfile),
      endwall_patches: endwallPatches,
      mixing_plane_patches: mixingPatches,
      mixing_plane_uv: uvRows
    });
  };

  const toggleInList = (list: string[], val: string, checked: boolean) =>
    checked ? (list.includes(val) ? list : [...list, val]) : list.filter((x) => x !== val);

  const isTurboSelected = selection.kind === "turbomachinery" || showTurbo;
  const isFfdHighlighted = selection.kind === "ffd" || selection.kind === "ffd_block";
  const sameDimParents = (dim: 2 | 3, excludeName?: string) =>
    blocks.filter((b) => b.dim === dim && b.name !== excludeName);

  return (
    <>
      <div className={`insp-card ${isFfdHighlighted ? "highlighted" : ""}`}>
        <div className="insp-header">
          <span>FFD Parameterization</span>
          <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
            <Button
              size="small"
              appearance="subtle"
              icon={<Add16Regular />}
              onClick={() => setAddOpen((v) => !v)}
              title="Add FFD block"
            >
              Add
            </Button>
            <Button
              size="small"
              appearance={isTurboSelected ? "primary" : "subtle"}
              onClick={() => {
                setShowTurbo((v) => !v);
                props.onSelectTurbomachinery();
              }}
              title="Turbomachinery settings"
            >
              Turbo
            </Button>
            <span className="tree-count">{blocks.length}</span>
          </div>
        </div>

        {app.has_moving_patches === false && (
          <div className="cad-warn-banner">
            No patch has role &apos;moving&apos;. Set a patch to Moving so FFD deformations affect the mesh.
          </div>
        )}

        {/* Block selector list */}
        {blocks.length > 0 && (
          <div style={{ display: "flex", flexDirection: "column", gap: 3, marginBottom: 8 }}>
            {blocks.map((b) => {
              const isAct = activeBlock?.index === b.index;
              const nestTag =
                b.nesting_mode === "param_space"
                  ? "Parametric Space"
                  : b.nesting_mode === "physical_additive"
                    ? "Physical Additive"
                    : "Root";
              return (
                <div
                  key={b.index}
                  className={`tree-row ${isAct ? "selected" : ""}`}
                  style={{ paddingLeft: 6 }}
                  onClick={() => props.onSelectBlock(b.index)}
                >
                  <span className="tree-label">
                    <span className="tree-label-text" style={{ fontWeight: isAct ? 600 : 400 }}>
                      {b.name}
                    </span>
                  </span>
                  <span className="tree-actions">
                    <span className="role-pill">{b.dim}D</span>
                    <span className="role-pill">{nestTag}</span>
                    <span className="tree-count">{b.n_cp.join("×")}</span>
                  </span>
                </div>
              );
            })}
          </div>
        )}

        {/* Add New Block Form */}
        {addOpen && (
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
              New FFD Block
            </div>
            <div className="field-row">
              <span className="field-label">Name</span>
              <input
                className="cad-input"
                style={{ width: 145 }}
                placeholder="Auto (e.g. ffd_1)"
                value={newName}
                onChange={(e) => setNewName(e.target.value)}
              />
            </div>
            <div className="field-row">
              <span className="field-label">Kind</span>
              <Select
                size="small"
                style={{ width: 145 }}
                value={newKind}
                onChange={(_, d) => {
                  const k = d.value as "box" | "control_points" | "meridional_2d";
                  const prevDim: 2 | 3 = newKind === "meridional_2d" ? 2 : newDim;
                  const nextDim: 2 | 3 = k === "meridional_2d" ? 2 : newDim;
                  setNewKind(k);
                  if (k === "meridional_2d") setNewDim(2);
                  if (prevDim !== nextDim) {
                    setNewParent("");
                    setNewNesting("root");
                  }
                }}
              >
                <option value="box">Box (3D/2D)</option>
                <option value="control_points">Freeform CPs</option>
                <option value="meridional_2d">Meridional 2D (z, r)</option>
              </Select>
            </div>
            {newKind !== "meridional_2d" && (
              <div className="field-row">
                <span className="field-label">Dimension</span>
                <Select
                  size="small"
                  style={{ width: 145 }}
                  value={String(newDim)}
                  onChange={(_, d) => {
                    const nextDim: 2 | 3 = d.value === "2" ? 2 : 3;
                    if (nextDim !== newDim) {
                      setNewParent("");
                      setNewNesting("root");
                    }
                    setNewDim(nextDim);
                  }}
                >
                  <option value="3">3D</option>
                  <option value="2">2D</option>
                </Select>
              </div>
            )}
            <div className="field-stack">
              <span className="field-label">Control Points</span>
              <div className="vec3-grid">
                {(newKind === "meridional_2d" || newDim === 2 ? ["U", "V"] : ["U", "V", "W"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      min={2}
                      max={20}
                      value={newNcp[i]}
                      onChange={(e) => {
                        const next = [...newNcp] as [string, string, string];
                        next[i] = e.target.value;
                        setNewNcp(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
            <div className="field-stack">
              <span className="field-label">Degrees</span>
              <div className="vec3-grid">
                {(newKind === "meridional_2d" || newDim === 2 ? ["U", "V"] : ["U", "V", "W"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      min={1}
                      max={3}
                      value={newDeg[i]}
                      onChange={(e) => {
                        const next = [...newDeg] as [string, string, string];
                        next[i] = e.target.value;
                        setNewDeg(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
            <div className="field-row">
              <span className="field-label">Parent</span>
              <Select
                size="small"
                style={{ width: 145 }}
                value={newParent}
                onChange={(_, d) => {
                  setNewParent(d.value);
                  if (!d.value) setNewNesting("root");
                  else if (newNesting === "root") setNewNesting("param_space");
                }}
              >
                <option value="">(root block)</option>
                {sameDimParents(newKind === "meridional_2d" ? 2 : newDim).map((b) => (
                  <option key={b.name} value={b.name}>
                    {b.name}
                  </option>
                ))}
              </Select>
            </div>
            {newParent && (
              <div className="field-row">
                <span className="field-label">Nesting</span>
                <Select
                  size="small"
                  style={{ width: 145 }}
                  value={newNesting}
                  onChange={(_, d) =>
                    setNewNesting(d.value as "root" | "param_space" | "physical_additive")
                  }
                >
                  <option value="param_space">param_space</option>
                  <option value="physical_additive">physical_additive</option>
                </Select>
              </div>
            )}
            <Checkbox
              label="Auto-fit bounds to moving patches"
              checked={newAutoBounds}
              onChange={(_, d) => setNewAutoBounds(Boolean(d.checked))}
            />
            {!newAutoBounds && (
              <>
                <div className="field-stack">
                  <span className="field-label">Box Min</span>
                  <div className="vec3-grid">
                    {(newKind === "meridional_2d" || newDim === 2 ? ["Z", "R"] : ["X", "Y", "Z"]).map(
                      (lbl, i) => (
                        <div key={lbl} className="vec3-cell">
                          <span className="vec3-axis">{lbl}</span>
                          <input
                            className="cad-input"
                            type="number"
                            step="0.01"
                            value={newBmin[i]}
                            onChange={(e) => {
                              const next = [...newBmin] as [string, string, string];
                              next[i] = e.target.value;
                              setNewBmin(next);
                            }}
                          />
                        </div>
                      )
                    )}
                  </div>
                </div>
                <div className="field-stack">
                  <span className="field-label">Box Max</span>
                  <div className="vec3-grid">
                    {(newKind === "meridional_2d" || newDim === 2 ? ["Z", "R"] : ["X", "Y", "Z"]).map(
                      (lbl, i) => (
                        <div key={lbl} className="vec3-cell">
                          <span className="vec3-axis">{lbl}</span>
                          <input
                            className="cad-input"
                            type="number"
                            step="0.01"
                            value={newBmax[i]}
                            onChange={(e) => {
                              const next = [...newBmax] as [string, string, string];
                              next[i] = e.target.value;
                              setNewBmax(next);
                            }}
                          />
                        </div>
                      )
                    )}
                  </div>
                </div>
              </>
            )}
            <div className="field-row" style={{ marginTop: 6, marginBottom: 0 }}>
              <Button size="small" appearance="primary" style={{ flex: 1 }} disabled={busy} onClick={handleCreateBlock}>
                Create Block
              </Button>
              <Button size="small" appearance="secondary" onClick={() => setAddOpen(false)}>
                Cancel
              </Button>
            </div>
          </div>
        )}

        {/* Active Block Editor */}
        {activeBlock ? (
          <>
            {activeBlock.dim === 3 && (
              <div className="cad-segmented" style={{ width: "100%", marginBottom: 8 }}>
                <button
                  type="button"
                  className={`cad-segmented-btn ${ffdEditMode === "baseline" ? "active" : ""}`}
                  style={{ flex: 1 }}
                  onClick={() => props.onFfdEditMode("baseline")}
                >
                  Edit Baseline (P0)
                </button>
                <button
                  type="button"
                  className={`cad-segmented-btn ${ffdEditMode === "deform" ? "active" : ""}`}
                  style={{ flex: 1 }}
                  onClick={() => props.onFfdEditMode("deform")}
                >
                  Deform Preview (ΔP)
                </button>
              </div>
            )}

            <div className="field-row">
              <span className="field-label">Block Name</span>
              <input
                className="cad-input"
                style={{ width: 150 }}
                value={editName}
                onChange={(e) => setEditName(e.target.value)}
              />
            </div>

            <div className="field-stack">
              <span className="field-label">Control Points</span>
              <div className="vec3-grid">
                {(activeBlock.dim === 2 ? ["U", "V"] : ["U", "V", "W"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      min={2}
                      max={20}
                      value={editNcp[i]}
                      onChange={(e) => {
                        const next = [...editNcp] as [string, string, string];
                        next[i] = e.target.value;
                        setEditNcp(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>

            <div className="field-stack">
              <span className="field-label">Degrees</span>
              <div className="vec3-grid">
                {(activeBlock.dim === 2 ? ["U", "V"] : ["U", "V", "W"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      min={1}
                      max={3}
                      value={editDeg[i]}
                      onChange={(e) => {
                        const next = [...editDeg] as [string, string, string];
                        next[i] = e.target.value;
                        setEditDeg(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>

            <div className="field-stack">
              <span className="field-label">Clamped Faces (lo, hi)</span>
              <div className="vec3-grid">
                {(activeBlock.dim === 2 ? ["U", "V"] : ["U", "V", "W"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      min={0}
                      max={3}
                      value={editClamp[i][0]}
                      onChange={(e) => {
                        const next = editClamp.map((r) => [...r]) as [
                          [string, string],
                          [string, string],
                          [string, string]
                        ];
                        next[i][0] = e.target.value;
                        setEditClamp(next);
                      }}
                      title={`${lbl} low clamped layers`}
                    />
                    <input
                      className="cad-input"
                      type="number"
                      min={0}
                      max={3}
                      value={editClamp[i][1]}
                      onChange={(e) => {
                        const next = editClamp.map((r) => [...r]) as [
                          [string, string],
                          [string, string],
                          [string, string]
                        ];
                        next[i][1] = e.target.value;
                        setEditClamp(next);
                      }}
                      title={`${lbl} high clamped layers`}
                    />
                  </div>
                ))}
              </div>
            </div>

            <div className="field-row">
              <span className="field-label">Parent</span>
              <Select
                size="small"
                style={{ width: 150 }}
                value={editParent}
                onChange={(_, d) => {
                  setEditParent(d.value);
                  if (!d.value) setEditNesting("root");
                  else if (editNesting === "root") setEditNesting("param_space");
                }}
              >
                <option value="">(root block)</option>
                {sameDimParents(activeBlock.dim, activeBlock.name).map((b) => (
                  <option key={b.name} value={b.name}>
                    {b.name}
                  </option>
                ))}
              </Select>
            </div>
            {editParent && (
              <div className="field-row">
                <span className="field-label">Nesting Mode</span>
                <Select
                  size="small"
                  style={{ width: 150 }}
                  value={editNesting}
                  onChange={(_, d) =>
                    setEditNesting(d.value as "root" | "param_space" | "physical_additive")
                  }
                >
                  <option value="param_space">param_space</option>
                  <option value="physical_additive">physical_additive</option>
                </Select>
              </div>
            )}

            <div className="field-stack">
              <span className="field-label">
                {activeBlock.dim === 2 ? "Bounds Min (Z, R)" : "Box Min (X, Y, Z)"}
              </span>
              <div className="vec3-grid">
                {(activeBlock.dim === 2 ? ["Z", "R"] : ["X", "Y", "Z"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.01"
                      value={boxMin[i]}
                      onChange={(e) => {
                        const next = [...boxMin] as [string, string, string];
                        next[i] = e.target.value;
                        setBoxMin(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>
            <div className="field-stack">
              <span className="field-label">
                {activeBlock.dim === 2 ? "Bounds Max (Z, R)" : "Box Max (X, Y, Z)"}
              </span>
              <div className="vec3-grid">
                {(activeBlock.dim === 2 ? ["Z", "R"] : ["X", "Y", "Z"]).map((lbl, i) => (
                  <div key={lbl} className="vec3-cell">
                    <span className="vec3-axis">{lbl}</span>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.01"
                      value={boxMax[i]}
                      onChange={(e) => {
                        const next = [...boxMax] as [string, string, string];
                        next[i] = e.target.value;
                        setBoxMax(next);
                      }}
                    />
                  </div>
                ))}
              </div>
            </div>

            {boxError && (
              <div className="hint-text" style={{ color: "var(--cad-err)", marginBottom: 4 }}>
                {boxError}
              </div>
            )}

            <div className="field-row" style={{ marginBottom: 4 }}>
              <Button
                size="small"
                appearance="primary"
                style={{ flex: 1 }}
                disabled={busy}
                onClick={handleUpdateActiveBlock}
              >
                Apply Block
              </Button>
              <Button
                size="small"
                appearance="secondary"
                icon={<ArrowResetRegular fontSize={16} />}
                onClick={props.onResetCps}
                title="Reset control point offsets"
              >
                Reset
              </Button>
              <Button
                size="small"
                appearance="subtle"
                icon={<Delete16Regular />}
                disabled={busy}
                onClick={() =>
                  props.onFfdAction({ action: "delete_block", block_index: activeBlock.index })
                }
                aria-label="Delete FFD Block"
                title="Delete FFD Block"
              />
            </div>

            {activeBlock.dim === 2 && (
              <Meridional2DSvgEditor
                block={activeBlock}
                busy={busy}
                onCommitCp={(cpIdx, pos) =>
                  props.onFfdAction({
                    action: "set_baseline_cp",
                    block_index: activeBlock.index,
                    cp_index: cpIdx,
                    position: pos
                  })
                }
              />
            )}
          </>
        ) : (
          <Button
            size="small"
            appearance="primary"
            style={{ width: "100%" }}
            disabled={busy}
            onClick={() => props.onFfdAction({ action: "create_default", n_cp: [2, 2, 2] })}
          >
            Create Default Box FFD
          </Button>
        )}
      </div>

      {/* Turbomachinery Coupling Card */}
      {isTurboSelected && (
        <div className={`insp-card ${selection.kind === "turbomachinery" ? "highlighted" : ""}`}>
          <div className="insp-header">
            <span>Turbomachinery Coupling</span>
            <Switch checked={turboEnabled} onChange={(_, d) => setTurboEnabled(d.checked)} />
          </div>
          {turboEnabled && (
            <>
              <div className="field-row">
                <span className="field-label">Tip Clearance</span>
                <input
                  className="cad-input"
                  style={{ width: 130 }}
                  type="number"
                  step="0.001"
                  placeholder="none"
                  value={tipClearance}
                  onChange={(e) => setTipClearance(e.target.value)}
                />
              </div>
              <div className="field-stack">
                <span className="field-label">Tip Profile (CSV)</span>
                <input
                  className="cad-input"
                  placeholder="0.001, 0.0012, 0.001"
                  value={tipProfile}
                  onChange={(e) => setTipProfile(e.target.value)}
                />
              </div>
              <div className="field-stack">
                <span className="field-label">Endwall Patches</span>
                <div className="chip-check-grid">
                  {allPatches.map((pn) => (
                    <Checkbox
                      key={`ew-${pn}`}
                      size="medium"
                      label={pn}
                      checked={endwallPatches.includes(pn)}
                      onChange={(_, d) =>
                        setEndwallPatches((prev) => toggleInList(prev, pn, Boolean(d.checked)))
                      }
                    />
                  ))}
                </div>
              </div>
              <div className="field-stack">
                <span className="field-label">Mixing Plane Patches</span>
                <div className="chip-check-grid">
                  {allPatches.map((pn) => (
                    <Checkbox
                      key={`mp-${pn}`}
                      size="medium"
                      label={pn}
                      checked={mixingPatches.includes(pn)}
                      onChange={(_, d) =>
                        setMixingPatches((prev) => toggleInList(prev, pn, Boolean(d.checked)))
                      }
                    />
                  ))}
                </div>
              </div>
              <div className="field-stack">
                <div className="field-row" style={{ marginBottom: 2 }}>
                  <span className="field-label">Mixing Plane UV</span>
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Add16Regular />}
                    onClick={() => setMixingUv((prev) => [...prev, ["0.0", "0.5"]])}
                  >
                    Add UV
                  </Button>
                </div>
                {mixingUv.map(([u, v], idx) => (
                  <div key={idx} className="field-row" style={{ marginBottom: 3 }}>
                    <input
                      className="cad-input"
                      type="number"
                      step="0.05"
                      value={u}
                      onChange={(e) =>
                        setMixingUv((prev) => prev.map((r, i) => (i === idx ? [e.target.value, r[1]] : r)))
                      }
                      title="u"
                    />
                    <input
                      className="cad-input"
                      type="number"
                      step="0.05"
                      value={v}
                      onChange={(e) =>
                        setMixingUv((prev) => prev.map((r, i) => (i === idx ? [r[0], e.target.value] : r)))
                      }
                      title="v"
                    />
                    <Button
                      size="small"
                      appearance="subtle"
                      icon={<Delete16Regular />}
                      onClick={() => setMixingUv((prev) => prev.filter((_, i) => i !== idx))}
                    />
                  </div>
                ))}
              </div>
            </>
          )}
          <Button
            size="small"
            appearance="primary"
            style={{ width: "100%", marginTop: 4 }}
            disabled={busy || blocks.length === 0}
            onClick={handleSaveTurbo}
          >
            Apply Turbomachinery
          </Button>
        </div>
      )}
    </>
  );
}
