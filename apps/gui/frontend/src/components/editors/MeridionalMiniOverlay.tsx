import { useCallback, useEffect, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import { Button } from "@fluentui/react-components";
import { ArrowResetRegular } from "@fluentui/react-icons";
import { api } from "../../api/client";
import type { FFDBlockInfo, FlowpathResponse, ThemeMode } from "../../api/types";
import { sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";

export interface MeridionalMiniOverlayProps {
  block: FFDBlockInfo;
  liveBlockCps?: number[][];
  theme: ThemeMode;
  zoneIndex?: number;
  onCp2dDelta?: (blockIndex: number, cpIndex1Based: number, delta: [number, number]) => void;
  onCp2dDragEnd: (blockIndex: number, cpIndex1Based: number, delta: [number, number]) => void;
  onResetAll?: () => void;
}

const MINI_W = 340;
const MINI_H = 220;

export function MeridionalMiniOverlay(props: MeridionalMiniOverlayProps) {
  const { block, liveBlockCps, theme, zoneIndex, onCp2dDragEnd, onResetAll } = props;
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const [flowpath, setFlowpath] = useState<FlowpathResponse | null>(null);
  const [localPts, setLocalPts] = useState<[number, number][]>([]);
  const localPtsRef = useRef<[number, number][]>([]);
  const [activeCp, setActiveCp] = useState<number>(1);
  const dragRef = useRef<{
    idx: number;
    latestDelta: [number, number] | null;
    transform: { cz: number; cr: number; scale: number };
  } | null>(null);

  useEffect(() => {
    let alive = true;
    api
      .fetchFlowpath({ zone_index: zoneIndex })
      .then((res) => {
        if (alive) setFlowpath(res);
      })
      .catch(() => {
        if (alive) setFlowpath(null);
      });
    return () => {
      alive = false;
    };
  }, [zoneIndex]);

  useEffect(() => {
    if (dragRef.current) return;
    const src =
      liveBlockCps && liveBlockCps.length === block.cp_coords0.length
        ? liveBlockCps
        : block.cp_coords;
    const pts = src.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
    setLocalPts(pts);
    localPtsRef.current = pts;
  }, [block, liveBlockCps]);

  const computeTransform = useCallback(() => {
    let minZ = Infinity;
    let maxZ = -Infinity;
    let minR = Infinity;
    let maxR = -Infinity;
    const inc = (z: number, r: number) => {
      if (!Number.isFinite(z) || !Number.isFinite(r)) return;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
      if (r < minR) minR = r;
      if (r > maxR) maxR = r;
    };
    if (flowpath) {
      inc(flowpath.bounds.z_min, flowpath.bounds.r_min);
      inc(flowpath.bounds.z_max, flowpath.bounds.r_max);
    }
    for (const p of block.cp_coords0) inc(p[0], p[1]);
    for (const p of localPtsRef.current) inc(p[0], p[1]);
    if (!Number.isFinite(minZ)) {
      return { cz: 0.5, cr: 0.5, scale: 120 };
    }
    const spanZ = Math.max(1e-4, maxZ - minZ);
    const spanR = Math.max(1e-4, maxR - minR);
    const pad = 22;
    const scale = Math.min((MINI_W - 2 * pad) / spanZ, (MINI_H - 2 * pad) / spanR) * 0.9;
    return {
      cz: 0.5 * (minZ + maxZ),
      cr: 0.5 * (minR + maxR),
      scale
    };
  }, [flowpath, block.cp_coords0]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(MINI_W * dpr);
    canvas.height = Math.round(MINI_H * dpr);
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const { cz, cr, scale } = dragRef.current?.transform ?? computeTransform();
    const toScr = (z: number, r: number): [number, number] => [
      MINI_W / 2 + (z - cz) * scale,
      MINI_H / 2 - (r - cr) * scale
    ];

    ctx.save();
    ctx.scale(dpr, dpr);
    const isDark = theme === "dark";
    ctx.fillStyle = isDark ? "rgba(20, 23, 28, 0.92)" : "rgba(241, 244, 249, 0.92)";
    ctx.fillRect(0, 0, MINI_W, MINI_H);

    // Subtle flowpath silhouette
    if (flowpath) {
      ctx.strokeStyle = isDark ? "rgba(148, 163, 184, 0.28)" : "rgba(100, 116, 139, 0.32)";
      ctx.lineWidth = 1;
      for (const patch of flowpath.patches) {
        ctx.beginPath();
        for (const seg of patch.segments) {
          const [x1, y1] = toScr(seg[0], seg[1]);
          const [x2, y2] = toScr(seg[2], seg[3]);
          ctx.moveTo(x1, y1);
          ctx.lineTo(x2, y2);
        }
        ctx.stroke();
      }
      const drawCurve = (pts: [number, number][], color: string) => {
        if (pts.length < 2) return;
        ctx.strokeStyle = color;
        ctx.lineWidth = 1.6;
        ctx.beginPath();
        pts.forEach((pt, idx) => {
          const [x, y] = toScr(pt[0], pt[1]);
          if (idx === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        });
        ctx.stroke();
      };
      drawCurve(flowpath.hub_curve, "#10b981");
      drawCurve(flowpath.shroud_curve, "#f59e0b");
    }

    const pts = localPts;
    if (pts.length > 0) {
      // Straight CP lattice edges (solid crisp lines)
      ctx.strokeStyle = isDark ? "rgba(125, 211, 252, 0.55)" : "rgba(37, 99, 235, 0.45)";
      ctx.lineWidth = 1;
      ctx.beginPath();
      for (const [a, b] of block.edges) {
        const pa = pts[a];
        const pb = pts[b];
        if (!pa || !pb) continue;
        const [x1, y1] = toScr(pa[0], pa[1]);
        const [x2, y2] = toScr(pb[0], pb[1]);
        ctx.moveTo(x1, y1);
        ctx.lineTo(x2, y2);
      }
      ctx.stroke();

      // Smooth B-spline boundary curves
      const curves = sample2DBlockBoundaryCurves(
        pts,
        [block.n_cp[0] ?? 2, block.n_cp[1] ?? 2],
        [block.degrees[0] ?? 1, block.degrees[1] ?? 1],
        24
      );
      ctx.strokeStyle = isDark ? "#60a5fa" : "#1d4ed8";
      ctx.lineWidth = 2;
      for (const curve of curves) {
        ctx.beginPath();
        curve.forEach((p, idx) => {
          const [x, y] = toScr(p[0], p[1]);
          if (idx === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        });
        ctx.stroke();
      }

      // Control points
      for (let i = 0; i < pts.length; i++) {
        const [x, y] = toScr(pts[i][0], pts[i][1]);
        const isSel = i + 1 === activeCp;
        ctx.beginPath();
        ctx.arc(x, y, isSel ? 5.5 : 4.2, 0, Math.PI * 2);
        ctx.fillStyle = isSel ? "#f97316" : isDark ? "#38bdf8" : "#2563eb";
        ctx.fill();
        ctx.lineWidth = 1.4;
        ctx.strokeStyle = isDark ? "#0f172a" : "#ffffff";
        ctx.stroke();
      }
    }

    ctx.restore();
  }, [block, localPts, activeCp, flowpath, theme, computeTransform]);

  const toWorld = (
    sx: number,
    sy: number,
    tr: { cz: number; cr: number; scale: number }
  ): [number, number] => {
    const inv = 1 / Math.max(1e-9, tr.scale);
    return [tr.cz + (sx - MINI_W / 2) * inv, tr.cr - (sy - MINI_H / 2) * inv];
  };

  const handlePointerDown = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    if (e.button !== 0) return;
    const canvas = canvasRef.current;
    if (!canvas) return;
    const rect = canvas.getBoundingClientRect();
    const sx = e.clientX - rect.left;
    const sy = e.clientY - rect.top;
    const tr = computeTransform();
    const { cz, cr, scale } = tr;
    let bestIdx = -1;
    let bestDist = 11;
    for (let i = 0; i < localPtsRef.current.length; i++) {
      const p = localPtsRef.current[i];
      const cx = MINI_W / 2 + (p[0] - cz) * scale;
      const cy = MINI_H / 2 - (p[1] - cr) * scale;
      const d = Math.hypot(sx - cx, sy - cy);
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i + 1;
      }
    }
    if (bestIdx > 0) {
      canvas.setPointerCapture?.(e.pointerId);
      setActiveCp(bestIdx);
      dragRef.current = { idx: bestIdx, latestDelta: null, transform: tr };
    }
  };

  const handlePointerMove = (e: ReactPointerEvent<HTMLCanvasElement>) => {
    const drag = dragRef.current;
    const canvas = canvasRef.current;
    if (!drag || !canvas) return;
    const rect = canvas.getBoundingClientRect();
    const [wz, wr] = toWorld(e.clientX - rect.left, e.clientY - rect.top, drag.transform);
    const p0 = block.cp_coords0[drag.idx - 1];
    if (!p0) return;
    const delta: [number, number] = [wz - p0[0], wr - p0[1]];
    drag.latestDelta = delta;
    const next = localPtsRef.current.map((pt, i) =>
      i === drag.idx - 1 ? ([wz, wr] as [number, number]) : pt
    );
    localPtsRef.current = next;
    setLocalPts(next);
    // Deferred drag commit (#7): update local 2D canvas at 60 FPS, commit strictly on pointerup.
  };

  const handlePointerUp = () => {
    const drag = dragRef.current;
    if (!drag) return;
    dragRef.current = null;
    if (drag.latestDelta) {
      onCp2dDragEnd(block.index, drag.idx, drag.latestDelta);
    }
  };

  return (
    <div className="meridional-mini-overlay mica-surface" aria-label="2D Meridional FFD Overlay">
      <div className="meridional-mini-header">
        <span>2D Meridional: {block.name} (z, r)</span>
        {onResetAll && (
          <Button
            size="small"
            appearance="subtle"
            icon={<ArrowResetRegular fontSize={14} />}
            onClick={onResetAll}
            title="Reset FFD deformation"
          />
        )}
      </div>
      <canvas
        ref={canvasRef}
        className="meridional-mini-canvas"
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerUp}
      />
    </div>
  );
}
