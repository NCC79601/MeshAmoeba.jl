import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type PointerEvent as ReactPointerEvent
} from "react";
import { Button } from "@fluentui/react-components";
import { ArrowResetRegular } from "@fluentui/react-icons";
import { api } from "../../api/client";
import type { FFDBlockInfo, FlowpathResponse, ThemeMode } from "../../api/types";
import {
  eval2DBSplineDisplacement,
  invert2DBSplineParam,
  sample2DBlockBoundaryCurves
} from "../../viewport/bsplineEval";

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

const ZONE_FLOWPATH_PALETTE: ReadonlyArray<readonly [string, string]> = [
  ["#0d9488", "#f59e0b"],
  ["#2563eb", "#ec4899"],
  ["#16a34a", "#ea580c"],
  ["#7c3aed", "#ca8a04"]
];

interface EmbeddedPt {
  z0: number;
  r0: number;
  uv: [number, number] | null;
}

interface EmbeddedSeg {
  a: EmbeddedPt;
  b: EmbeddedPt;
}

interface EmbeddedZone {
  name: string;
  zoneIndex: number;
  hubColor: string;
  shroudColor: string;
  segs: EmbeddedSeg[];
  hubPts: EmbeddedPt[];
  shroudPts: EmbeddedPt[];
}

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
      .fetchFlowpath({ zone_index: zoneIndex ?? 0 })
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

  const embeddedZones = useMemo<EmbeddedZone[]>(() => {
    if (!flowpath) return [];
    const targetSet =
      block.bind.kind === "zones" && block.bind.targets.length > 0
        ? new Set(block.bind.targets)
        : null;
    const cp0 = block.cp_coords0;
    const nCp = [block.n_cp[0] ?? 2, block.n_cp[1] ?? 2];
    const deg = [block.degrees[0] ?? 1, block.degrees[1] ?? 1];
    const embCache = new Map<string, [number, number] | null>();
    const embed = (z: number, r: number, allowWarp: boolean): EmbeddedPt => {
      if (!allowWarp) return { z0: z, r0: r, uv: null };
      const key = `${z.toFixed(6)},${r.toFixed(6)}`;
      let uv = embCache.get(key);
      if (uv === undefined) {
        uv = invert2DBSplineParam(z, r, cp0, nCp, deg);
        embCache.set(key, uv);
      }
      return { z0: z, r0: r, uv };
    };

    const rawZones =
      flowpath.zones && flowpath.zones.length > 0
        ? flowpath.zones
        : [
            {
              zone_index: 1,
              name: "Flowpath",
              bounds: flowpath.bounds,
              patches: flowpath.patches,
              hub_curve: flowpath.hub_curve,
              shroud_curve: flowpath.shroud_curve
            }
          ];

    return rawZones.map((zd, idx) => {
      const [hubColor, shroudColor] = ZONE_FLOWPATH_PALETTE[idx % ZONE_FLOWPATH_PALETTE.length];
      const allowWarp = !targetSet || targetSet.has(zd.name);
      const segs: EmbeddedSeg[] = [];
      for (const patch of zd.patches) {
        for (const seg of patch.segments) {
          segs.push({
            a: embed(seg[0], seg[1], allowWarp),
            b: embed(seg[2], seg[3], allowWarp)
          });
        }
      }
      return {
        name: zd.name,
        zoneIndex: zd.zone_index,
        hubColor,
        shroudColor,
        segs,
        hubPts: zd.hub_curve.map((pt) => embed(pt[0], pt[1], allowWarp)),
        shroudPts: zd.shroud_curve.map((pt) => embed(pt[0], pt[1], allowWarp))
      };
    });
  }, [flowpath, block.cp_coords0, block.n_cp, block.degrees, block.bind]);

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

    const nCp = [block.n_cp[0] ?? 2, block.n_cp[1] ?? 2];
    const deg = [block.degrees[0] ?? 1, block.degrees[1] ?? 1];
    const pts = localPts;
    const dP: [number, number][] = pts.map((p, i) => {
      const p0 = block.cp_coords0[i];
      return [p[0] - (p0?.[0] ?? 0), p[1] - (p0?.[1] ?? 0)];
    });
    const hasDelta = dP.some((d) => Math.abs(d[0]) > 1e-12 || Math.abs(d[1]) > 1e-12);
    const warp = (ep: EmbeddedPt): [number, number] => {
      if (!hasDelta || !ep.uv) return [ep.z0, ep.r0];
      const [dz, dr] = eval2DBSplineDisplacement(ep.uv[0], ep.uv[1], dP, nCp, deg);
      return [ep.z0 + dz, ep.r0 + dr];
    };

    ctx.save();
    ctx.scale(dpr, dpr);
    const isDark = theme === "dark";
    ctx.fillStyle = isDark ? "rgba(20, 23, 28, 0.92)" : "rgba(241, 244, 249, 0.92)";
    ctx.fillRect(0, 0, MINI_W, MINI_H);

    // Multi-zone flowpath wireframe + baseline reference + live deformed hub/shroud curves
    const drawCurve = (
      curvePts: EmbeddedPt[],
      color: string,
      width: number,
      warped: boolean,
      dashed = false
    ) => {
      if (curvePts.length < 2) return;
      ctx.save();
      ctx.strokeStyle = color;
      ctx.lineWidth = width;
      if (dashed) ctx.setLineDash([4, 3]);
      ctx.beginPath();
      for (let idx = 0; idx < curvePts.length; idx += 1) {
        const ep = curvePts[idx];
        const [wz, wr] = warped ? warp(ep) : [ep.z0, ep.r0];
        const [x, y] = toScr(wz, wr);
        if (idx === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.stroke();
      ctx.restore();
    };

    for (const ez of embeddedZones) {
      // Warped flowpath mesh segments
      ctx.strokeStyle = isDark ? "rgba(148, 163, 184, 0.30)" : "rgba(100, 116, 139, 0.34)";
      ctx.lineWidth = 0.9;
      ctx.beginPath();
      for (const seg of ez.segs) {
        const [za, ra] = warp(seg.a);
        const [zb, rb] = warp(seg.b);
        const [x1, y1] = toScr(za, ra);
        const [x2, y2] = toScr(zb, rb);
        ctx.moveTo(x1, y1);
        ctx.lineTo(x2, y2);
      }
      ctx.stroke();

      // Faint baseline reference hub/shroud silhouette when deformed
      if (hasDelta) {
        const refColor = isDark ? "rgba(148, 163, 184, 0.35)" : "rgba(71, 85, 105, 0.35)";
        drawCurve(ez.hubPts, refColor, 1, false, true);
        drawCurve(ez.shroudPts, refColor, 1, false, true);
      }

      // Live deformed hub & shroud curves
      drawCurve(ez.hubPts, ez.hubColor, 1.8, true);
      drawCurve(ez.shroudPts, ez.shroudColor, 1.8, true);

      // Small crisp zone label above mid shroud curve when multi-zone
      if (embeddedZones.length > 1 && ez.shroudPts.length > 0) {
        const mid = ez.shroudPts[Math.floor(ez.shroudPts.length / 2)];
        const [mz, mr] = warp(mid);
        const [lx, ly] = toScr(mz, mr);
        ctx.save();
        ctx.font = '600 10px -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, sans-serif';
        ctx.textAlign = "center";
        ctx.fillStyle = ez.shroudColor;
        ctx.fillText(ez.name, lx, ly - 5);
        ctx.restore();
      }
    }

    if (pts.length > 0) {
      // Straight CP lattice edges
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
      const curves = sample2DBlockBoundaryCurves(pts, nCp, deg, 24);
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
  }, [block, localPts, activeCp, embeddedZones, theme, computeTransform]);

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
