import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { PointerEvent as ReactPointerEvent } from "react";
import { Button, Checkbox, Input, Spinner, Switch, ToggleButton } from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowSync16Regular,
  Delete16Regular,
  FullScreenMaximize16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type { AppStatePayload, FFDBlockInfo, FlowpathResponse, ThemeMode } from "../../api/types";
import { getRoleSwatchColor } from "../../theme/cadTheme";
import { sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";
import { FfdHierarchyTree } from "../FfdHierarchyTree";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";

export interface Define2DFfdEditorProps {
  tabId?: string;
  app: AppStatePayload | null;
  theme: ThemeMode;
  showGrid: boolean;
  showAxes: boolean;
  activeFfdBlockIndex: number;
  hubPatches: string[];
  shroudPatches: string[];
  busy?: boolean;
  onSelectFfdBlock: (index: number) => void;
  onFlowpathPatchesChange: (hubPatches: string[], shroudPatches: string[]) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onNotify: (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => void;
}

const COUPLING_OPTIONS = [
  { value: "param_space", label: "Parametric Space" },
  { value: "physical_additive", label: "Physical Additive" }
];

const ZONE_FLOWPATH_PALETTE: ReadonlyArray<readonly [string, string]> = [
  ["#0d9488", "#f59e0b"],
  ["#2563eb", "#ec4899"],
  ["#16a34a", "#ea580c"],
  ["#7c3aed", "#ca8a04"]
];

function intVal(raw: string, fallback: number, minVal = 0): number {
  const n = parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : Math.max(minVal, n);
}

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

function niceStep(span: number): number {
  if (!Number.isFinite(span) || span <= 0) return 0.1;
  const raw = span / 6;
  const pow = Math.pow(10, Math.floor(Math.log10(raw)));
  const norm = raw / pow;
  if (norm < 1.5) return 1 * pow;
  if (norm < 3) return 2 * pow;
  if (norm < 7) return 5 * pow;
  return 10 * pow;
}

export function Define2DFfdEditor(props: Define2DFfdEditorProps) {
  const {
    app,
    theme,
    showGrid,
    showAxes,
    activeFfdBlockIndex,
    hubPatches,
    shroudPatches,
    busy,
    onSelectFfdBlock,
    onFlowpathPatchesChange,
    onFfdAction,
    onNotify
  } = props;

  const blocks2d = useMemo(
    () => (app?.ffd_blocks ?? []).filter((b) => b.dim === 2),
    [app?.ffd_blocks]
  );
  const activeBlock: FFDBlockInfo | null = useMemo(
    () => blocks2d.find((b) => b.index === activeFfdBlockIndex) ?? blocks2d[0] ?? null,
    [blocks2d, activeFfdBlockIndex]
  );

  const [flowpath, setFlowpath] = useState<FlowpathResponse | null>(null);
  const [loadingFp, setLoadingFp] = useState(false);
  const [showFlowpath, setShowFlowpath] = useState(true);
  const [showAutoCurves, setShowAutoCurves] = useState(true);

  // Create form
  const [createOpen, setCreateOpen] = useState(false);
  const [newName, setNewName] = useState("");
  const [newNcp, setNewNcp] = useState<[string, string]>(["4", "3"]);
  const [newDeg, setNewDeg] = useState<[string, string]>(["3", "2"]);
  const [newParent, setNewParent] = useState("");
  const [newNesting, setNewNesting] = useState<"param_space" | "physical_additive">("param_space");
  const [newTargetZones, setNewTargetZones] = useState<string[]>([]);

  // Active block edits
  const [editNcp, setEditNcp] = useState<[string, string]>(["4", "3"]);
  const [editDeg, setEditDeg] = useState<[string, string]>(["3", "2"]);
  const [editClamp, setEditClamp] = useState<[[string, string], [string, string]]>([
    ["0", "0"],
    ["0", "0"]
  ]);
  const [editParent, setEditParent] = useState("");
  const [editNesting, setEditNesting] = useState<"param_space" | "physical_additive">("param_space");
  const [editTargetZones, setEditTargetZones] = useState<string[]>([]);

  // Canvas2D 60 FPS state (strict 1:1 equal aspect ratio!)
  const stageRef = useRef<HTMLDivElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const [canvasSize, setCanvasSize] = useState({ w: 960, h: 640 });
  const [hasMeasuredSize, setHasMeasuredSize] = useState(false);
  const cameraRef = useRef({ centerZ: 0.5, centerR: 0.5, scale: 320, initialized: false });
  const [renderTick, setRenderTick] = useState(0);

  const [localPts, setLocalPts] = useState<[number, number][]>([]);
  const localPtsRef = useRef<[number, number][]>([]);
  const [selectedCp, setSelectedCp] = useState(1);
  const [zDraft, setZDraft] = useState("0");
  const [rDraft, setRDraft] = useState("0");
  const [draggingCp, setDraggingCp] = useState(false);

  const dragModeRef = useRef<null | { type: "cp"; idx: number; startX: number; startY: number; moved: boolean; latest: [number, number] | null; orig: [number, number][] } | { type: "pan"; startX: number; startY: number; startCZ: number; startCR: number }>(null);

  const hasZones = Boolean(app && app.zones.length > 0);
  const multiZone = (app?.zones.length ?? 0) > 1;
  const allPatches = useMemo(
    () => Array.from(new Set((app?.zones ?? []).flatMap((z) => z.patches.map((p) => p.name)))),
    [app?.zones]
  );

  const toggleItem = (list: string[], item: string, checked: boolean) =>
    checked ? (list.includes(item) ? list : [...list, item]) : list.filter((x) => x !== item);

  const nodeId = props.tabId?.startsWith("node:") ? props.tabId.slice(5) : undefined;
  const loadFlowpath = useCallback(
    async (hubList = hubPatches, shroudList = shroudPatches) => {
      if (!hasZones) {
        setFlowpath(null);
        return;
      }
      setLoadingFp(true);
      try {
        const res = await api.fetchFlowpath({
          zone_index: 0,
          node_id: nodeId,
          hub_patches: hubList.length > 0 ? hubList : undefined,
          shroud_patches: shroudList.length > 0 ? shroudList : undefined
        });
        setFlowpath(res);
      } catch (err) {
        onNotify("warning", "Flowpath Unavailable", err instanceof Error ? err.message : String(err));
      } finally {
        setLoadingFp(false);
      }
    },
    [hasZones, nodeId, hubPatches, shroudPatches, onNotify]
  );

  useEffect(() => {
    void loadFlowpath(hubPatches, shroudPatches);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [hasZones, app?.zones.length, hubPatches.join("|"), shroudPatches.join("|")]);

  // Sync block geometry & form fields only when activeBlock changes
  useEffect(() => {
    if (!activeBlock) {
      setLocalPts([]);
      localPtsRef.current = [];
      return;
    }
    const pts = activeBlock.cp_coords0.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
    setLocalPts(pts);
    localPtsRef.current = pts;
    setEditNcp([String(activeBlock.n_cp[0] ?? 2), String(activeBlock.n_cp[1] ?? 2)]);
    setEditDeg([String(activeBlock.degrees[0] ?? 1), String(activeBlock.degrees[1] ?? 1)]);
    setEditClamp([
      [String(activeBlock.clamped_faces[0]?.[0] ?? 0), String(activeBlock.clamped_faces[0]?.[1] ?? 0)],
      [String(activeBlock.clamped_faces[1]?.[0] ?? 0), String(activeBlock.clamped_faces[1]?.[1] ?? 0)]
    ]);
    setEditParent(activeBlock.parent ?? "");
    setEditNesting(
      activeBlock.nesting_mode === "physical_additive" ? "physical_additive" : "param_space"
    );
    setEditTargetZones(activeBlock.target_zones ?? []);
    setSelectedCp((prev) => Math.min(Math.max(1, prev), Math.max(1, pts.length)));
  }, [activeBlock]);

  // Sync selected CP readout
  useEffect(() => {
    if (!activeBlock || draggingCp) return;
    const pt = localPts[selectedCp - 1] ?? activeBlock.cp_coords0[selectedCp - 1];
    if (!pt) return;
    setZDraft(String(Number((pt[0] ?? 0).toFixed(5))));
    setRDraft(String(Number((pt[1] ?? 0).toFixed(5))));
  }, [activeBlock, selectedCp, localPts, draggingCp]);

  // Track canvas viewport size via ResizeObserver
  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const ro = new ResizeObserver((entries) => {
      for (const entry of entries) {
        const w = Math.max(200, Math.round(entry.contentRect.width));
        const h = Math.max(200, Math.round(entry.contentRect.height));
        setCanvasSize({ w, h });
        setHasMeasuredSize(true);
      }
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Fit 1:1 equal-aspect camera to flowpath + 2D FFD bounds (accounting for left floating Mica rail!)
  const fitCanvasView = useCallback(() => {
    let minZ = Infinity;
    let maxZ = -Infinity;
    let minR = Infinity;
    let maxR = -Infinity;
    const include = (z: number, r: number) => {
      if (!Number.isFinite(z) || !Number.isFinite(r)) return;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
      if (r < minR) minR = r;
      if (r > maxR) maxR = r;
    };
    if (flowpath) {
      include(flowpath.bounds.z_min, flowpath.bounds.r_min);
      include(flowpath.bounds.z_max, flowpath.bounds.r_max);
    }
    for (const b of blocks2d) {
      for (const p of b.cp_coords0) include(p[0], p[1]);
    }
    if (!Number.isFinite(minZ)) {
      cameraRef.current = { centerZ: 0.5, centerR: 0.5, scale: 320, initialized: true };
      setRenderTick((t) => t + 1);
      return;
    }
    const leftReserve = Math.min(350, canvasSize.w * 0.4);
    const usableW = Math.max(160, canvasSize.w - leftReserve - 64);
    const usableH = Math.max(160, canvasSize.h - 96);
    const spanZ = Math.max(1e-4, maxZ - minZ);
    const spanR = Math.max(1e-4, maxR - minR);
    const equalScale = Math.min(usableW / spanZ, usableH / spanR) * 0.84;
    // Shift centerZ slightly left in world space so data centers in the open right canvas region
    const shiftPx = leftReserve / 2;
    const centerZ = 0.5 * (minZ + maxZ) - shiftPx / Math.max(1e-6, equalScale);
    const centerR = 0.5 * (minR + maxR);
    cameraRef.current = { centerZ, centerR, scale: equalScale, initialized: true };
    setRenderTick((t) => t + 1);
  }, [flowpath, blocks2d, canvasSize.w, canvasSize.h]);

  useEffect(() => {
    if (hasMeasuredSize && !cameraRef.current.initialized && (flowpath || blocks2d.length > 0)) {
      fitCanvasView();
    }
  }, [hasMeasuredSize, flowpath, blocks2d.length, fitCanvasView]);

  // 1:1 coordinate transforms
  const worldToScreen = useCallback(
    (z: number, r: number): [number, number] => {
      const { centerZ, centerR, scale } = cameraRef.current;
      return [
        canvasSize.w / 2 + (z - centerZ) * scale,
        canvasSize.h / 2 - (r - centerR) * scale
      ];
    },
    [canvasSize.w, canvasSize.h]
  );

  const screenToWorld = useCallback(
    (sx: number, sy: number): [number, number] => {
      const { centerZ, centerR, scale } = cameraRef.current;
      const inv = 1 / Math.max(1e-9, scale);
      return [
        centerZ + (sx - canvasSize.w / 2) * inv,
        centerR - (sy - canvasSize.h / 2) * inv
      ];
    },
    [canvasSize.w, canvasSize.h]
  );

  // Wheel zoom (non-passive so page never scrolls)
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      if (!Number.isFinite(e.deltaY)) return;
      const deltaPx = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      const rect = canvas.getBoundingClientRect();
      const sx = e.clientX - rect.left;
      const sy = e.clientY - rect.top;
      const [wzBefore, wrBefore] = screenToWorld(sx, sy);
      const factor = Math.exp(-Math.max(-180, Math.min(180, deltaPx)) * 0.0018);
      const nextScale = Math.max(1e-2, Math.min(1e6, cameraRef.current.scale * factor));
      cameraRef.current.scale = nextScale;
      // Keep world point under cursor stationary
      cameraRef.current.centerZ = wzBefore - (sx - canvasSize.w / 2) / nextScale;
      cameraRef.current.centerR = wrBefore + (sy - canvasSize.h / 2) / nextScale;
      setRenderTick((t) => t + 1);
    };
    canvas.addEventListener("wheel", onWheel, { passive: false });
    return () => canvas.removeEventListener("wheel", onWheel);
  }, [screenToWorld, canvasSize.w, canvasSize.h]);

  // 60 FPS Canvas2D draw loop (triggered on state/camera/drag updates)
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const pw = Math.round(canvasSize.w * dpr);
    const ph = Math.round(canvasSize.h * dpr);
    if (canvas.width !== pw || canvas.height !== ph) {
      canvas.width = pw;
      canvas.height = ph;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const rafId = window.requestAnimationFrame(() => {
      ctx.save();
      ctx.scale(dpr, dpr);
      const isDark = theme === "dark";
      ctx.fillStyle = isDark ? "#14171c" : "#eef1f6";
      ctx.fillRect(0, 0, canvasSize.w, canvasSize.h);

      const { centerZ, centerR, scale } = cameraRef.current;
      const toX = (z: number) => canvasSize.w / 2 + (z - centerZ) * scale;
      const toY = (r: number) => canvasSize.h / 2 - (r - centerR) * scale;

      const minVisZ = centerZ - canvasSize.w / (2 * Math.max(1e-9, scale));
      const maxVisZ = centerZ + canvasSize.w / (2 * Math.max(1e-9, scale));
      const minVisR = centerR - canvasSize.h / (2 * Math.max(1e-9, scale));
      const maxVisR = centerR + canvasSize.h / (2 * Math.max(1e-9, scale));
      const step = niceStep(Math.max(maxVisZ - minVisZ, maxVisR - minVisR));

      // 1. Equal-aspect Grid
      if (showGrid) {
        ctx.strokeStyle = isDark ? "rgba(70, 79, 94, 0.35)" : "rgba(180, 190, 206, 0.48)";
        ctx.lineWidth = 1;
        const zStart = Math.floor(minVisZ / step) * step;
        for (let z = zStart; z <= maxVisZ + step; z += step) {
          const x = Math.round(toX(z)) + 0.5;
          ctx.beginPath();
          ctx.moveTo(x, 0);
          ctx.lineTo(x, canvasSize.h);
          ctx.stroke();
        }
        const rStart = Math.floor(minVisR / step) * step;
        for (let r = rStart; r <= maxVisR + step; r += step) {
          const y = Math.round(toY(r)) + 0.5;
          ctx.beginPath();
          ctx.moveTo(0, y);
          ctx.lineTo(canvasSize.w, y);
          ctx.stroke();
        }
      }

      // 2. Reference Axes (z=0 and r=0) + crisp tick labels
      if (showAxes) {
        const x0 = toX(0);
        const y0 = toY(0);
        ctx.lineWidth = 1.4;
        ctx.strokeStyle = isDark ? "rgba(96, 165, 250, 0.45)" : "rgba(26, 95, 180, 0.35)";
        if (y0 >= 0 && y0 <= canvasSize.h) {
          ctx.beginPath();
          ctx.moveTo(0, y0);
          ctx.lineTo(canvasSize.w, y0);
          ctx.stroke();
        }
        if (x0 >= 0 && x0 <= canvasSize.w) {
          ctx.beginPath();
          ctx.moveTo(x0, 0);
          ctx.lineTo(x0, canvasSize.h);
          ctx.stroke();
        }
        ctx.font = '11px -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, sans-serif';
        ctx.fillStyle = isDark ? "#8792a2" : "#6b7280";
        ctx.textAlign = "center";
        const zStart = Math.floor(minVisZ / step) * step;
        for (let z = zStart; z <= maxVisZ; z += step) {
          const x = toX(z);
          if (x > 360 && x < canvasSize.w - 30) {
            const lbl = Math.abs(z) < 1e-10 * step ? "0" : Number(z.toPrecision(4)).toString();
            ctx.fillText(lbl, x, canvasSize.h - 10);
          }
        }
        ctx.textAlign = "right";
        const rStart = Math.floor(minVisR / step) * step;
        for (let r = rStart; r <= maxVisR; r += step) {
          const y = toY(r);
          if (y > 24 && y < canvasSize.h - 32) {
            const lbl = Math.abs(r) < 1e-10 * step ? "0" : Number(r.toPrecision(4)).toString();
            ctx.fillText(lbl, canvasSize.w - 10, y + 3);
          }
        }
      }

      // 3. Projected (z, r) Flowpath Boundary Segments
      if (showFlowpath && flowpath) {
        ctx.lineWidth = 1.1;
        ctx.globalAlpha = 0.42;
        for (const patch of flowpath.patches) {
          ctx.strokeStyle = getRoleSwatchColor(patch.role, theme);
          ctx.beginPath();
          for (const seg of patch.segments) {
            ctx.moveTo(toX(seg[0]), toY(seg[1]));
            ctx.lineTo(toX(seg[2]), toY(seg[3]));
          }
          ctx.stroke();
        }
        ctx.globalAlpha = 1;
      }

      // 4. Auto-computed Hub & Shroud curves (crisp solid lines only)
      const drawPolyline = (pts: number[][], color: string, width: number) => {
        if (pts.length < 2) return;
        ctx.save();
        ctx.strokeStyle = color;
        ctx.lineWidth = width;
        ctx.beginPath();
        ctx.moveTo(toX(pts[0][0]), toY(pts[0][1]));
        for (let i = 1; i < pts.length; i++) {
          ctx.lineTo(toX(pts[i][0]), toY(pts[i][1]));
        }
        ctx.stroke();
        ctx.restore();
      };

      if (showAutoCurves && flowpath) {
        if (flowpath.zones && flowpath.zones.length > 0) {
          flowpath.zones.forEach((zd, idx) => {
            const [hubColor, shroudColor] =
              ZONE_FLOWPATH_PALETTE[idx % ZONE_FLOWPATH_PALETTE.length];
            drawPolyline(zd.hub_curve, hubColor, 2.4);
            drawPolyline(zd.shroud_curve, shroudColor, 2.4);
            if (zd.shroud_curve.length > 0) {
              const mid = zd.shroud_curve[Math.floor(zd.shroud_curve.length / 2)];
              const lx = toX(mid[0]);
              const ly = toY(mid[1]) - 10;
              ctx.save();
              ctx.font = '600 11px -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, sans-serif';
              ctx.textAlign = "center";
              ctx.fillStyle = shroudColor;
              ctx.fillText(zd.name, lx, ly);
              ctx.restore();
            }
          });
        } else {
          drawPolyline(flowpath.hub_curve, "#0d9488", 2.4);
          drawPolyline(flowpath.shroud_curve, "#f59e0b", 2.4);
        }
      }

      // 5. Secondary & Active 2D FFD blocks (Control Net + Live B-Spline Boundary Curves + CPs)
      for (const b of blocks2d) {
        const isActive = b.index === activeBlock?.index;
        const pts = isActive ? localPtsRef.current : b.cp_coords0;

        // Control polygon lattice (crisp solid lines)
        ctx.save();
        ctx.strokeStyle = isActive
          ? isDark
            ? "rgba(79, 141, 240, 0.55)"
            : "rgba(26, 95, 180, 0.52)"
          : "rgba(100, 116, 139, 0.35)";
        ctx.lineWidth = isActive ? 1.2 : 1;
        ctx.beginPath();
        for (const [a, c] of b.edges) {
          const pa = pts[a];
          const pc = pts[c];
          if (!pa || !pc) continue;
          ctx.moveTo(toX(pa[0]), toY(pa[1]));
          ctx.lineTo(toX(pc[0]), toY(pc[1]));
        }
        ctx.stroke();
        ctx.restore();

        // Exact curved B-spline boundary outlines (live evaluated for active block!)
        const curves = isActive
          ? sample2DBlockBoundaryCurves(pts, b.n_cp, b.degrees, 25)
          : (b.boundary_curves ?? []);
        const outlineColor = isActive ? "#0284c7" : "rgba(100, 116, 139, 0.55)";
        for (const curve of curves) {
          drawPolyline(curve, outlineColor, isActive ? 2.4 : 1.4);
        }

        // Control point handles on active block
        if (isActive) {
          for (let i = 0; i < pts.length; i++) {
            const cpIdx = i + 1;
            const isSel = cpIdx === selectedCp;
            const x = toX(pts[i][0]);
            const y = toY(pts[i][1]);
            ctx.beginPath();
            ctx.arc(x, y, isSel ? 6.5 : 5, 0, Math.PI * 2);
            ctx.fillStyle = isSel ? "#f97316" : "#2563eb";
            ctx.fill();
            ctx.lineWidth = 1.6;
            ctx.strokeStyle = isDark ? "#252930" : "#ffffff";
            ctx.stroke();
          }
        }
      }

      ctx.restore();
    });

    return () => window.cancelAnimationFrame(rafId);
  }, [
    canvasSize,
    theme,
    showGrid,
    showAxes,
    showFlowpath,
    showAutoCurves,
    flowpath,
    blocks2d,
    activeBlock,
    localPts,
    selectedCp,
    renderTick
  ]);

  const commitCp = (cpIdx: number, pt: [number, number]) => {
    if (!activeBlock) return;
    onFfdAction({
      action: "set_baseline_cp",
      block_index: activeBlock.index,
      cp_index: cpIdx,
      position: pt
    });
  };

  const handlePointerDown = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    if (e.button !== 0) return;
    const canvas = canvasRef.current;
    if (!canvas) return;
    const rect = canvas.getBoundingClientRect();
    const sx = e.clientX - rect.left;
    const sy = e.clientY - rect.top;

    // Hit-test active block CPs first
    if (activeBlock) {
      let bestIdx = -1;
      let bestDist = 11;
      const pts = localPtsRef.current;
      for (let i = 0; i < pts.length; i++) {
        const [cx, cy] = worldToScreen(pts[i][0], pts[i][1]);
        const d = Math.hypot(sx - cx, sy - cy);
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i + 1;
        }
      }
      if (bestIdx > 0) {
        canvas.setPointerCapture?.(e.pointerId);
        setSelectedCp(bestIdx);
        setDraggingCp(true);
        dragModeRef.current = {
          type: "cp",
          idx: bestIdx,
          startX: e.clientX,
          startY: e.clientY,
          moved: false,
          latest: null,
          orig: pts.map((p) => [p[0], p[1]])
        };
        return;
      }
    }

    // Background drag pans the 2D canvas
    canvas.setPointerCapture?.(e.pointerId);
    dragModeRef.current = {
      type: "pan",
      startX: e.clientX,
      startY: e.clientY,
      startCZ: cameraRef.current.centerZ,
      startCR: cameraRef.current.centerR
    };
  };

  const handlePointerMove = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    const mode = dragModeRef.current;
    if (!mode) return;
    if (mode.type === "pan") {
      const dx = e.clientX - mode.startX;
      const dy = e.clientY - mode.startY;
      const inv = 1 / Math.max(1e-9, cameraRef.current.scale);
      cameraRef.current.centerZ = mode.startCZ - dx * inv;
      cameraRef.current.centerR = mode.startCR + dy * inv;
      setRenderTick((t) => t + 1);
      return;
    }
    const canvas = canvasRef.current;
    if (!canvas) return;
    if (!mode.moved && Math.hypot(e.clientX - mode.startX, e.clientY - mode.startY) <= 2) return;
    mode.moved = true;
    const rect = canvas.getBoundingClientRect();
    const pt = screenToWorld(e.clientX - rect.left, e.clientY - rect.top);
    if (!Number.isFinite(pt[0]) || !Number.isFinite(pt[1])) return;
    mode.latest = pt;
    const nextPts = localPtsRef.current.map((p, i) => (i === mode.idx - 1 ? pt : p));
    localPtsRef.current = nextPts;
    setLocalPts(nextPts);
    setZDraft(String(Number(pt[0].toFixed(5))));
    setRDraft(String(Number(pt[1].toFixed(5))));
  };

  const handlePointerUp = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    const mode = dragModeRef.current;
    if (!mode) return;
    try {
      canvasRef.current?.releasePointerCapture?.(e.pointerId);
    } catch {
      // Ignore if pointer capture wasn't active.
    }
    dragModeRef.current = null;
    if (mode.type === "cp") {
      setDraggingCp(false);
      if (mode.moved && mode.latest) {
        commitCp(mode.idx, mode.latest);
      }
    }
  };

  const handlePointerCancel = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    const mode = dragModeRef.current;
    if (!mode) return;
    try {
      canvasRef.current?.releasePointerCapture?.(e.pointerId);
    } catch {
      // Ignore.
    }
    dragModeRef.current = null;
    if (mode.type === "cp") {
      setDraggingCp(false);
      localPtsRef.current = mode.orig;
      setLocalPts(mode.orig);
    }
  };

  const handleCreate2DBlock = () => {
    const ncp = [intVal(newNcp[0], 4, 2), intVal(newNcp[1], 3, 2)];
    const deg = [
      Math.min(intVal(newDeg[0], 3, 1), Math.min(ncp[0] - 1, 3)),
      Math.min(intVal(newDeg[1], 2, 1), Math.min(ncp[1] - 1, 3))
    ];
    const body: Record<string, unknown> = {
      action: "create_block",
      name: newName.trim(),
      kind: "meridional_2d",
      dim: 2,
      n_cp: ncp,
      degrees: deg,
      parent: newParent || "",
      nesting_mode: newParent ? newNesting : "root",
      target_zones: newTargetZones
    };
    if (flowpath) {
      body.bmin = [flowpath.bounds.z_min, flowpath.bounds.r_min];
      body.bmax = [flowpath.bounds.z_max, flowpath.bounds.r_max];
    }
    onFfdAction(body);
    setNewName("");
    setNewTargetZones([]);
    setCreateOpen(false);
  };

  const handleUpdateBlock = () => {
    if (!activeBlock) return;
    const ncp = [intVal(editNcp[0], 2, 2), intVal(editNcp[1], 2, 2)];
    const deg = [
      Math.min(intVal(editDeg[0], 1, 1), Math.min(ncp[0] - 1, 3)),
      Math.min(intVal(editDeg[1], 1, 1), Math.min(ncp[1] - 1, 3))
    ];
    const clamped = [
      [intVal(editClamp[0][0], 0, 0), intVal(editClamp[0][1], 0, 0)],
      [intVal(editClamp[1][0], 0, 0), intVal(editClamp[1][1], 0, 0)]
    ];
    onFfdAction({
      action: "update_block",
      block_index: activeBlock.index,
      name: activeBlock.name,
      bmin: activeBlock.bmin,
      bmax: activeBlock.bmax,
      reset_box: false,
      n_cp: ncp,
      degrees: deg,
      clamped_faces: clamped,
      parent: editParent || "",
      nesting_mode: editParent ? editNesting : "root",
      target_zones: editTargetZones
    });
  };

  const toggleHubPatch = (pn: string, checked: boolean) => {
    const next = checked
      ? hubPatches.includes(pn)
        ? hubPatches
        : [...hubPatches, pn]
      : hubPatches.filter((x) => x !== pn);
    onFlowpathPatchesChange(next, shroudPatches);
  };

  const toggleShroudPatch = (pn: string, checked: boolean) => {
    const next = checked
      ? shroudPatches.includes(pn)
        ? shroudPatches
        : [...shroudPatches, pn]
      : shroudPatches.filter((x) => x !== pn);
    onFlowpathPatchesChange(hubPatches, next);
  };

  const block2dOptions = useMemo(
    () => blocks2d.map((b) => ({ value: String(b.index), label: `${b.name} (${b.n_cp.join("×")})` })),
    [blocks2d]
  );

  const parentOptions = useMemo(
    () => [
      { value: "", label: "(Root)" },
      ...blocks2d.map((b) => ({ value: b.name, label: b.name }))
    ],
    [blocks2d]
  );

  const editParentOptions = useMemo(
    () => [
      { value: "", label: "(Root)" },
      ...blocks2d
        .filter((b) => b.name !== activeBlock?.name)
        .map((b) => ({ value: b.name, label: b.name }))
    ],
    [blocks2d, activeBlock?.name]
  );

  return (
    <div className="editor-workspace">
      <div className="editor-cmdbar">
        <div className="editor-cmdbar-group">
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={showFlowpath}
            onClick={() => setShowFlowpath((v) => !v)}
          >
            Flowpath Mesh
          </ToggleButton>
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={showAutoCurves}
            onClick={() => setShowAutoCurves((v) => !v)}
          >
            Auto Hub &amp; Shroud
          </ToggleButton>
          <Button
            size="small"
            appearance="subtle"
            icon={loadingFp ? <Spinner size="tiny" /> : <ArrowSync16Regular />}
            disabled={!hasZones || loadingFp}
            onClick={() => void loadFlowpath()}
          >
            Refresh
          </Button>
          <Button
            size="small"
            appearance="subtle"
            icon={<FullScreenMaximize16Regular />}
            onClick={fitCanvasView}
          >
            Fit View
          </Button>
        </div>

        <div className="editor-cmdbar-group">
          <FfdHierarchyTree
            blocks={app?.ffd_blocks ?? []}
            activeBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
            onSelectBlock={onSelectFfdBlock}
          />
          {blocks2d.length > 0 && (
            <FluentDropdown
              ariaLabel="Active 2D Meridional Block"
              style={{ width: 168 }}
              value={String(activeBlock?.index ?? "")}
              options={block2dOptions}
              onChange={(v) => onSelectFfdBlock(parseInt(v, 10) || blocks2d[0].index)}
            />
          )}
        </div>
      </div>

      <div ref={stageRef} className="editor-viewport-stage meridional-stage">
        <canvas
          ref={canvasRef}
          className="meridional-canvas"
          style={{ cursor: draggingCp ? "grabbing" : "grab" }}
          onPointerDown={handlePointerDown}
          onPointerMove={handlePointerMove}
          onPointerUp={handlePointerUp}
          onPointerCancel={handlePointerCancel}
        />

        <FloatingMicaRail railLabel="2D FFD Panels" width={346}>
          <FloatingMicaCard
            title="Meridional 2D Blocks"
            defaultOpen={true}
            highlighted
            headerActions={
              <Button
                size="small"
                appearance="subtle"
                icon={<Add16Regular />}
                disabled={!hasZones}
                onClick={() => setCreateOpen((v) => !v)}
              >
                New 2D FFD
              </Button>
            }
          >
            {!hasZones ? (
              <div className="hint-text">Import a mesh first to define meridional 2D FFD blocks.</div>
            ) : (
              <>
                {createOpen && (
                  <div className="mica-subform">
                    <div className="field-row">
                      <span className="field-label">Name</span>
                      <Input
                        size="small"
                        style={{ width: 152 }}
                        placeholder="Auto (e.g. merid_1)"
                        value={newName}
                        onChange={(_, d) => setNewName(d.value)}
                      />
                    </div>
                    <div className="field-row">
                      <span className="field-label">Control Points (z, r)</span>
                      <div className="path-row" style={{ width: 132 }}>
                        <input
                          className="cad-input"
                          type="number"
                          min={2}
                          value={newNcp[0]}
                          onChange={(e) => setNewNcp([e.target.value, newNcp[1]])}
                        />
                        <input
                          className="cad-input"
                          type="number"
                          min={2}
                          value={newNcp[1]}
                          onChange={(e) => setNewNcp([newNcp[0], e.target.value])}
                        />
                      </div>
                    </div>
                    <div className="field-row">
                      <span className="field-label">Degrees (z, r)</span>
                      <div className="path-row" style={{ width: 132 }}>
                        <input
                          className="cad-input"
                          type="number"
                          min={1}
                          max={3}
                          value={newDeg[0]}
                          onChange={(e) => setNewDeg([e.target.value, newDeg[1]])}
                        />
                        <input
                          className="cad-input"
                          type="number"
                          min={1}
                          max={3}
                          value={newDeg[1]}
                          onChange={(e) => setNewDeg([newDeg[0], e.target.value])}
                        />
                      </div>
                    </div>
                    {blocks2d.length > 0 && (
                      <>
                        <div className="field-row">
                          <span className="field-label">Parent Block</span>
                          <FluentDropdown
                            ariaLabel="Parent Block"
                            style={{ width: 152 }}
                            value={newParent}
                            options={parentOptions}
                            onChange={setNewParent}
                          />
                        </div>
                        {newParent && (
                          <div className="field-row">
                            <span className="field-label">Coupling</span>
                            <FluentDropdown
                              ariaLabel="Coupling"
                              style={{ width: 152 }}
                              value={newNesting}
                              options={COUPLING_OPTIONS}
                              onChange={(v) =>
                                setNewNesting(v as "param_space" | "physical_additive")
                              }
                            />
                          </div>
                        )}
                      </>
                    )}
                    {multiZone && (
                      <div className="field-stack">
                        <span className="field-label">Target Zones (empty = all)</span>
                        <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                          {(app?.zones ?? []).map((z) => (
                            <Checkbox
                              key={`n2tz-${z.zone_index}`}
                              size="medium"
                              label={z.name}
                              checked={newTargetZones.includes(z.name)}
                              onChange={(_, d) =>
                                setNewTargetZones((prev) =>
                                  toggleItem(prev, z.name, Boolean(d.checked))
                                )
                              }
                            />
                          ))}
                        </div>
                      </div>
                    )}
                    <div className="field-row" style={{ marginBottom: 0 }}>
                      <Button
                        size="small"
                        appearance="primary"
                        className="fluent-cta-btn"
                        style={{ flex: 1 }}
                        icon={busy ? <Spinner size="tiny" /> : undefined}
                        disabled={busy}
                        onClick={handleCreate2DBlock}
                      >
                        Create 2D Block
                      </Button>
                      <Button
                        size="small"
                        appearance="secondary"
                        onClick={() => setCreateOpen(false)}
                      >
                        Cancel
                      </Button>
                    </div>
                  </div>
                )}

                {blocks2d.length === 0 ? (
                  <div className="hint-text">
                    No meridional 2D blocks yet. Click New 2D FFD above to create one.
                  </div>
                ) : (
                  <>
                    <div style={{ display: "flex", flexDirection: "column", gap: 3, marginBottom: 8 }}>
                      {blocks2d.map((b) => {
                        const isAct = b.index === activeBlock?.index;
                        return (
                          <div
                            key={b.index}
                            className={`tree-row ${isAct ? "selected" : ""}`}
                            style={{ paddingLeft: 6 }}
                            onClick={() => onSelectFfdBlock(b.index)}
                          >
                            <span className="tree-label">
                              <span className="tree-label-text" style={{ fontWeight: isAct ? 600 : 400 }}>
                                {b.name}
                              </span>
                            </span>
                            <span className="tree-actions">
                              <span className="hint-text tabular-num">{b.n_cp.join("×")}</span>
                              <button
                                type="button"
                                className="vis-btn"
                                title={`Delete ${b.name}`}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  onFfdAction({ action: "delete_block", block_index: b.index });
                                }}
                              >
                                <Delete16Regular />
                              </button>
                            </span>
                          </div>
                        );
                      })}
                    </div>

                    {activeBlock && (
                      <>
                        <div className="field-row">
                          <span className="field-label">Control Points (z, r)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={2}
                              value={editNcp[0]}
                              onChange={(e) => setEditNcp([e.target.value, editNcp[1]])}
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={2}
                              value={editNcp[1]}
                              onChange={(e) => setEditNcp([editNcp[0], e.target.value])}
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Degrees (z, r)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={1}
                              max={3}
                              value={editDeg[0]}
                              onChange={(e) => setEditDeg([e.target.value, editDeg[1]])}
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={1}
                              max={3}
                              value={editDeg[1]}
                              onChange={(e) => setEditDeg([editDeg[0], e.target.value])}
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Clamped z (- / +)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[0][0]}
                              onChange={(e) =>
                                setEditClamp([[e.target.value, editClamp[0][1]], editClamp[1]])
                              }
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[0][1]}
                              onChange={(e) =>
                                setEditClamp([[editClamp[0][0], e.target.value], editClamp[1]])
                              }
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Clamped r (- / +)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[1][0]}
                              onChange={(e) =>
                                setEditClamp([editClamp[0], [e.target.value, editClamp[1][1]]])
                              }
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[1][1]}
                              onChange={(e) =>
                                setEditClamp([editClamp[0], [editClamp[1][0], e.target.value]])
                              }
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Parent Block</span>
                          <FluentDropdown
                            ariaLabel="Parent Block"
                            style={{ width: 152 }}
                            value={editParent}
                            options={editParentOptions}
                            onChange={setEditParent}
                          />
                        </div>
                        {editParent && (
                          <div className="field-row">
                            <span className="field-label">Coupling</span>
                            <FluentDropdown
                              ariaLabel="Coupling"
                              style={{ width: 152 }}
                              value={editNesting}
                              options={COUPLING_OPTIONS}
                              onChange={(v) =>
                                setEditNesting(v as "param_space" | "physical_additive")
                              }
                            />
                          </div>
                        )}
                        {multiZone && (
                          <div className="field-stack">
                            <span className="field-label">Target Zones (empty = all)</span>
                            <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                              {(app?.zones ?? []).map((z) => (
                                <Checkbox
                                  key={`e2tz-${z.zone_index}`}
                                  size="medium"
                                  label={z.name}
                                  checked={editTargetZones.includes(z.name)}
                                  onChange={(_, d) =>
                                    setEditTargetZones((prev) =>
                                      toggleItem(prev, z.name, Boolean(d.checked))
                                    )
                                  }
                                />
                              ))}
                            </div>
                          </div>
                        )}
                        <Button
                          size="small"
                          appearance="primary"
                          className="fluent-cta-btn"
                          style={{ width: "100%", marginBottom: 8 }}
                          icon={busy ? <Spinner size="tiny" /> : undefined}
                          disabled={busy}
                          onClick={handleUpdateBlock}
                        >
                          Update 2D Block
                        </Button>

                        {localPts.length > 0 && (
                          <div className="field-row" style={{ marginBottom: 0 }}>
                            <span className="field-label">CP #{selectedCp} (z, r)</span>
                            <div className="path-row" style={{ width: 184 }}>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={zDraft}
                                onChange={(e) => setZDraft(e.target.value)}
                              />
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={rDraft}
                                onChange={(e) => setRDraft(e.target.value)}
                              />
                              <Button
                                size="small"
                                appearance="secondary"
                                disabled={busy}
                                onClick={() =>
                                  commitCp(selectedCp, [
                                    numVal(zDraft, localPts[selectedCp - 1]?.[0] ?? 0),
                                    numVal(rDraft, localPts[selectedCp - 1]?.[1] ?? 0)
                                  ])
                                }
                              >
                                Set
                              </Button>
                            </div>
                          </div>
                        )}
                      </>
                    )}
                  </>
                )}
              </>
            )}
          </FloatingMicaCard>

          <FloatingMicaCard title="Meridional Bounds" defaultOpen={false}>
            <div className="field-row">
              <span className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span className="legend-line" style={{ background: "#0284c7" }} />
                FFD Outline / Flowpath
              </span>
              <Switch checked={showFlowpath} onChange={(_, d) => setShowFlowpath(d.checked)} />
            </div>
            <div className="field-row">
              <span className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span className="legend-line" style={{ background: "#0d9488" }} />
                Auto Hub &amp; Shroud
              </span>
              <Switch checked={showAutoCurves} onChange={(_, d) => setShowAutoCurves(d.checked)} />
            </div>
            {flowpath?.zones && flowpath.zones.length > 1 && (
              <div style={{ display: "flex", flexWrap: "wrap", gap: 8, marginBottom: 4 }}>
                {flowpath.zones.map((zd, idx) => {
                  const [hubColor, shroudColor] =
                    ZONE_FLOWPATH_PALETTE[idx % ZONE_FLOWPATH_PALETTE.length];
                  return (
                    <span
                      key={`zleg-${zd.zone_index}`}
                      className="hint-text"
                      style={{ display: "inline-flex", alignItems: "center", gap: 4 }}
                    >
                      <span className="legend-line" style={{ background: hubColor, width: 8 }} />
                      <span className="legend-line" style={{ background: shroudColor, width: 8 }} />
                      {zd.name}
                    </span>
                  );
                })}
              </div>
            )}

            <div className="bounds-grid-2x2" style={{ marginTop: 6 }}>
              <div>
                <div
                  className="insp-subtitle"
                  style={{ marginTop: 0, display: "flex", alignItems: "center", gap: 5 }}
                >
                  <span className="legend-line" style={{ background: "#0d9488", width: 10 }} />
                  Hub Patches
                </div>
                <div className="bounds-check-list mica-scroll-fade">
                  {multiZone
                    ? (app?.zones ?? []).map((z) => (
                        <div key={`hubg-${z.zone_index}`}>
                          <div className="hint-text" style={{ fontWeight: 600, marginTop: 2 }}>
                            {z.name}
                          </div>
                          {z.patches
                            .filter((p) => p.role !== "internal")
                            .map((p) => {
                              const qual = `${z.name}:${p.name}`;
                              return (
                                <Checkbox
                                  key={`hub-${qual}`}
                                  size="medium"
                                  label={p.name}
                                  checked={hubPatches.includes(qual) || hubPatches.includes(p.name)}
                                  onChange={(_, d) => toggleHubPatch(qual, Boolean(d.checked))}
                                />
                              );
                            })}
                        </div>
                      ))
                    : allPatches.map((pn) => (
                        <Checkbox
                          key={`hub-${pn}`}
                          size="medium"
                          label={pn}
                          checked={hubPatches.includes(pn)}
                          onChange={(_, d) => toggleHubPatch(pn, Boolean(d.checked))}
                        />
                      ))}
                </div>
              </div>

              <div>
                <div
                  className="insp-subtitle"
                  style={{ marginTop: 0, display: "flex", alignItems: "center", gap: 5 }}
                >
                  <span className="legend-line" style={{ background: "#f59e0b", width: 10 }} />
                  Shroud Patches
                </div>
                <div className="bounds-check-list mica-scroll-fade">
                  {multiZone
                    ? (app?.zones ?? []).map((z) => (
                        <div key={`shroudg-${z.zone_index}`}>
                          <div className="hint-text" style={{ fontWeight: 600, marginTop: 2 }}>
                            {z.name}
                          </div>
                          {z.patches
                            .filter((p) => p.role !== "internal")
                            .map((p) => {
                              const qual = `${z.name}:${p.name}`;
                              return (
                                <Checkbox
                                  key={`shroud-${qual}`}
                                  size="medium"
                                  label={p.name}
                                  checked={
                                    shroudPatches.includes(qual) || shroudPatches.includes(p.name)
                                  }
                                  onChange={(_, d) => toggleShroudPatch(qual, Boolean(d.checked))}
                                />
                              );
                            })}
                        </div>
                      ))
                    : allPatches.map((pn) => (
                        <Checkbox
                          key={`shroud-${pn}`}
                          size="medium"
                          label={pn}
                          checked={shroudPatches.includes(pn)}
                          onChange={(_, d) => toggleShroudPatch(pn, Boolean(d.checked))}
                        />
                      ))}
                </div>
              </div>
            </div>
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
