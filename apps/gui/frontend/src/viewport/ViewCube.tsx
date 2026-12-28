import { useEffect, useMemo, useRef, useState } from "react";
import * as THREE from "three";
import type { ThemeMode, Vec3 } from "../api/types";

export interface ViewCubeProps {
  camera: THREE.Camera | null;
  theme: ThemeMode;
  onSelectView: (direction: Vec3, upHint?: Vec3) => void;
}

interface CubeRegion {
  id: string;
  label?: string;
  kind: "face" | "edge" | "corner";
  dir: Vec3;
  upHint: Vec3;
  normal: Vec3;
  verts: Vec3[];
}

// Exact regular-hexagon corner chamfered cube (S - C == C - K == 0.28) with prominent bevels.
export const VIEWCUBE_GEOM = { S: 1.0, C: 0.72, K: 0.44 } as const;
const S = VIEWCUBE_GEOM.S;
const C = VIEWCUBE_GEOM.C;
const K = VIEWCUBE_GEOM.K;

function computeConvexHull2D(pts: Array<[number, number]>): Array<[number, number]> {
  if (pts.length <= 3) return pts;
  const sorted = pts.slice().sort((a, b) => (a[0] !== b[0] ? a[0] - b[0] : a[1] - b[1]));
  const cross = (o: [number, number], a: [number, number], b: [number, number]) =>
    (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const lower: Array<[number, number]> = [];
  for (const p of sorted) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) {
      lower.pop();
    }
    lower.push(p);
  }
  const upper: Array<[number, number]> = [];
  for (let i = sorted.length - 1; i >= 0; i -= 1) {
    const p = sorted[i];
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) {
      upper.pop();
    }
    upper.push(p);
  }
  lower.pop();
  upper.pop();
  return lower.concat(upper);
}

/**
 * Rotate a camera `up` vector around `dir` by `angleRad` (right-handed Rodrigues rotation).
 * Positive angles rotate the viewed scene clockwise when looking along `-dir`.
 */
export function rollAlignedUpByAngle(dir: Vec3, currentUp: Vec3, angleRad: number): Vec3 {
  const n = normalize3(dir);
  const d = dot3(currentUp, n);
  const u: Vec3 = normalize3([
    currentUp[0] - d * n[0],
    currentUp[1] - d * n[1],
    currentUp[2] - d * n[2]
  ]);
  const v = normalize3(cross3(n, u));
  const c = Math.cos(angleRad);
  const s = Math.sin(angleRad);
  return normalize3([
    u[0] * c + v[0] * s,
    u[1] * c + v[1] * s,
    u[2] * c + v[2] * s
  ]);
}

/**
 * Rotate a camera `up` vector by `dir x up` (CCW camera roll) so the viewed scene
 * rolls 90 degrees clockwise when looking along `-dir` (matches CAD ViewCube roll arrows).
 */
export function rollAlignedUpCW(dir: Vec3, currentUp: Vec3): Vec3 {
  return rollAlignedUpByAngle(dir, currentUp, Math.PI / 2);
}

function normalize3(v: Vec3): Vec3 {
  const len = Math.hypot(v[0], v[1], v[2]) || 1;
  return [v[0] / len, v[1] / len, v[2] / len];
}

function cross3(a: Vec3, b: Vec3): Vec3 {
  return [
    a[1] * b[2] - a[2] * b[1],
    a[2] * b[0] - a[0] * b[2],
    a[0] * b[1] - a[1] * b[0]
  ];
}

function dot3(a: Vec3, b: Vec3): number {
  return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

function canonicalUpForDir(dir: Vec3): Vec3 {
  const worldUp: Vec3 = Math.abs(dir[1]) > 0.92 ? [0, 0, -Math.sign(dir[1] || 1)] : [0, 1, 0];
  const d = dot3(worldUp, dir);
  return normalize3([worldUp[0] - d * dir[0], worldUp[1] - d * dir[1], worldUp[2] - d * dir[2]]);
}

/**
 * Select the nearest canonical camera `up` vector orthogonal to `dir` so clicking any
 * face, edge chamfer, or corner chamfer avoids spinning unnecessarily to a fixed hint.
 */
export function nearestCanonicalUp(
  dir: Vec3,
  kind: "face" | "edge" | "corner",
  currentUp: Vec3 | null,
  fallback: Vec3
): Vec3 {
  if (!currentUp) return fallback;
  const n = normalize3(dir);
  const d = dot3(currentUp, n);
  const proj: Vec3 = [currentUp[0] - d * n[0], currentUp[1] - d * n[1], currentUp[2] - d * n[2]];
  if (Math.hypot(proj[0], proj[1], proj[2]) < 1e-4) return fallback;
  const p = normalize3(proj);
  let candidates: Vec3[];
  if (kind === "face") {
    const baseV = fallback;
    const baseU = normalize3(cross3(baseV, n));
    candidates = [
      baseV,
      [-baseV[0], -baseV[1], -baseV[2]],
      baseU,
      [-baseU[0], -baseU[1], -baseU[2]]
    ];
  } else {
    const axes: Vec3[] = [
      [1, 0, 0], [-1, 0, 0],
      [0, 1, 0], [0, -1, 0],
      [0, 0, 1], [0, 0, -1]
    ];
    candidates = [];
    for (const a of axes) {
      const ad = dot3(a, n);
      if (Math.abs(ad) > 0.95) continue;
      const q: Vec3 = [a[0] - ad * n[0], a[1] - ad * n[1], a[2] - ad * n[2]];
      const ql = Math.hypot(q[0], q[1], q[2]);
      if (ql > 1e-4) candidates.push([q[0] / ql, q[1] / ql, q[2] / ql]);
    }
    if (candidates.length === 0) return fallback;
  }
  let best = fallback;
  let bestDot = -Infinity;
  for (const c of candidates) {
    const score = dot3(p, c);
    if (score > bestDot) {
      bestDot = score;
      best = c;
    }
  }
  return best;
}

function buildCubeRegions(): CubeRegion[] {
  const regions: CubeRegion[] = [];
  const faces: Array<{ id: string; label: string; n: Vec3; up: Vec3; u: Vec3; v: Vec3 }> = [
    { id: "px", label: "+X", n: [1, 0, 0], up: [0, 1, 0], u: [0, 0, -1], v: [0, 1, 0] },
    { id: "nx", label: "-X", n: [-1, 0, 0], up: [0, 1, 0], u: [0, 0, 1], v: [0, 1, 0] },
    { id: "py", label: "+Y", n: [0, 1, 0], up: [0, 0, -1], u: [1, 0, 0], v: [0, 0, -1] },
    { id: "ny", label: "-Y", n: [0, -1, 0], up: [0, 0, 1], u: [1, 0, 0], v: [0, 0, 1] },
    { id: "pz", label: "+Z", n: [0, 0, 1], up: [0, 1, 0], u: [1, 0, 0], v: [0, 1, 0] },
    { id: "nz", label: "-Z", n: [0, 0, -1], up: [0, 1, 0], u: [-1, 0, 0], v: [0, 1, 0] }
  ];

  const facePt = (f: (typeof faces)[number], au: number, av: number): Vec3 => [
    f.n[0] * S + f.u[0] * au + f.v[0] * av,
    f.n[1] * S + f.u[1] * au + f.v[1] * av,
    f.n[2] * S + f.u[2] * au + f.v[2] * av
  ];

  // 6 octagonal main faces.
  for (const f of faces) {
    regions.push({
      id: `face:${f.id}`,
      label: f.label,
      kind: "face",
      dir: f.n,
      upHint: f.up,
      normal: f.n,
      verts: [
        facePt(f, -K, -C),
        facePt(f, K, -C),
        facePt(f, C, -K),
        facePt(f, C, K),
        facePt(f, K, C),
        facePt(f, -K, C),
        facePt(f, -C, K),
        facePt(f, -C, -K)
      ]
    });
  }

  // 12 rectangular 45-degree edge chamfers.
  for (let i = 0; i < faces.length; i += 1) {
    for (let j = i + 1; j < faces.length; j += 1) {
      const f1 = faces[i];
      const f2 = faces[j];
      if (Math.abs(dot3(f1.n, f2.n)) > 0.1) continue;
      const w = cross3(f1.n, f2.n);
      const n = normalize3([f1.n[0] + f2.n[0], f1.n[1] + f2.n[1], f1.n[2] + f2.n[2]]);
      const mk = (a: number, b: number, c: number): Vec3 => [
        f1.n[0] * a + f2.n[0] * b + w[0] * c,
        f1.n[1] * a + f2.n[1] * b + w[1] * c,
        f1.n[2] * a + f2.n[2] * b + w[2] * c
      ];
      regions.push({
        id: `edge:${f1.id}:${f2.id}`,
        kind: "edge",
        dir: n,
        upHint: canonicalUpForDir(n),
        normal: n,
        verts: [mk(S, C, K), mk(S, C, -K), mk(C, S, -K), mk(C, S, K)]
      });
    }
  }

  // 8 coplanar corner facets (ordered CCW around outward corner normal).
  for (const sx of [-1, 1]) {
    for (const sy of [-1, 1]) {
      for (const sz of [-1, 1]) {
        const n = normalize3([sx, sy, sz]);
        const ref: Vec3 = [0, 1, 0];
        const u = normalize3(cross3(ref, n));
        const v = cross3(n, u);
        const pts: Vec3[] = [
          [sx * S, sy * C, sz * K],
          [sx * S, sy * K, sz * C],
          [sx * K, sy * S, sz * C],
          [sx * C, sy * S, sz * K],
          [sx * C, sy * K, sz * S],
          [sx * K, sy * C, sz * S]
        ];
        pts.sort((a, b) => Math.atan2(dot3(a, v), dot3(a, u)) - Math.atan2(dot3(b, v), dot3(b, u)));
        regions.push({
          id: `corner:${sx}:${sy}:${sz}`,
          kind: "corner",
          dir: n,
          upHint: canonicalUpForDir(n),
          normal: n,
          verts: pts
        });
      }
    }
  }
  return regions;
}

const CUBE_REGIONS = buildCubeRegions();

// Corner-mounted RGB triad locked rigidly to the (-1.08, -1.08, -1.08) corner in the same 3D space.
const TRIAD_ORIGIN: Vec3 = [-1.08, -1.08, -1.08];
const TRIAD_LEN = 2.16;
const TRIAD_LABEL_OFFSET = 0.3;
const AXIS_DEFS: Array<{ label: string; dir: Vec3; colorLight: string; colorDark: string }> = [
  { label: "X", dir: [1, 0, 0], colorLight: "#dc2626", colorDark: "#f87171" },
  { label: "Y", dir: [0, 1, 0], colorLight: "#16a34a", colorDark: "#4ade80" },
  { label: "Z", dir: [0, 0, 1], colorLight: "#2563eb", colorDark: "#60a5fa" }
];

const SIZE = 120;
const CX = 60;
const CY = 60;
const SCALE = 26;

interface DrawItem {
  key: string;
  depth: number;
  kind: "region" | "axis" | "origin";
  node: JSX.Element;
}

export interface ViewCubeClickState {
  regionId: string | null;
  time: number;
  count: number;
  pendingDir: Vec3 | null;
  pendingUp: Vec3 | null;
  pendingTime: number;
}

export const VIEWCUBE_MULTI_CLICK_MS = 450;
export const VIEWCUBE_TARGET_MEM_MS = 800;

/**
 * Pure state machine for ViewCube region clicks:
 * - Single click aligns to the clicked region using nearest canonical up.
 * - Even clicks (2, 4, 6, ...) roll counter-clockwise (-90° for faces/edges, -120° for corners).
 * - Rapid odd clicks >= 3 preserve the pending rolled target so continuous multi-clicks
 *   accumulate rotations cleanly (e.g. 6 rapid clicks = 3 x 90° CCW).
 */
export function advanceViewCubeClickState(
  prev: ViewCubeClickState,
  region: { id: string; kind: "face" | "edge" | "corner"; dir: Vec3; upHint: Vec3 },
  currentUp: Vec3 | null,
  nowMs: number
): { nextState: ViewCubeClickState; target: { dir: Vec3; up: Vec3 } | null } {
  const isSame = prev.regionId === region.id && nowMs - prev.time <= VIEWCUBE_MULTI_CLICK_MS;
  const count = isSame ? prev.count + 1 : 1;
  const hasPending =
    prev.regionId === region.id &&
    prev.pendingUp !== null &&
    nowMs - prev.pendingTime <= VIEWCUBE_TARGET_MEM_MS;
  const baseUp = hasPending ? prev.pendingUp! : currentUp ?? region.upHint;

  if (count === 1) {
    const snappedUp = nearestCanonicalUp(region.dir, region.kind, currentUp, region.upHint);
    return {
      nextState: {
        regionId: region.id,
        time: nowMs,
        count: 1,
        pendingDir: region.dir,
        pendingUp: snappedUp,
        pendingTime: nowMs
      },
      target: { dir: region.dir, up: snappedUp }
    };
  }
  if (count % 2 === 0) {
    const rollStep = region.kind === "corner" ? -(2 * Math.PI) / 3 : -Math.PI / 2;
    const nextUp = rollAlignedUpByAngle(region.dir, baseUp, rollStep);
    return {
      nextState: {
        regionId: region.id,
        time: nowMs,
        count,
        pendingDir: region.dir,
        pendingUp: nextUp,
        pendingTime: nowMs
      },
      target: { dir: region.dir, up: nextUp }
    };
  }
  return {
    nextState: {
      regionId: region.id,
      time: nowMs,
      count,
      pendingDir: prev.pendingDir ?? region.dir,
      pendingUp: prev.pendingUp ?? baseUp,
      pendingTime: prev.pendingTime || nowMs
    },
    target: null
  };
}

/**
 * Interactive SVG 45-degree chamfered 3D orientation cube with rigidly attached
 * corner-mounted RGB XYZ triad synchronized live with the main camera quaternion.
 */
export function ViewCube({ camera, theme, onSelectView }: ViewCubeProps) {
  const [hoveredId, setHoveredId] = useState<string | null>(null);
  const [, setTick] = useState(0);
  const lastQuatRef = useRef<[number, number, number, number]>([0, 0, 0, 1]);
  const clickStateRef = useRef<ViewCubeClickState>({
    regionId: null,
    time: 0,
    count: 0,
    pendingDir: null,
    pendingUp: null,
    pendingTime: 0
  });
  const qInvRef = useRef(new THREE.Quaternion());
  const tmpVecRef = useRef(new THREE.Vector3());

  useEffect(() => {
    if (!camera) return;
    let raf = 0;
    const poll = () => {
      const q = camera.quaternion;
      const prev = lastQuatRef.current;
      const diff =
        Math.abs(q.x - prev[0]) +
        Math.abs(q.y - prev[1]) +
        Math.abs(q.z - prev[2]) +
        Math.abs(q.w - prev[3]);
      if (diff > 1e-4) {
        lastQuatRef.current = [q.x, q.y, q.z, q.w];
        setTick((t) => (t + 1) & 0x3fffffff);
      }
      raf = window.requestAnimationFrame(poll);
    };
    raf = window.requestAnimationFrame(poll);
    return () => window.cancelAnimationFrame(raf);
  }, [camera]);

  const { items: drawItems, backTriadNodes, frontTriadNodes, hullClipPath } = useMemo<{
    items: DrawItem[];
    backTriadNodes: JSX.Element[];
    frontTriadNodes: JSX.Element[];
    hullClipPath: string;
  }>(() => {
    const qInv = qInvRef.current;
    if (camera) {
      qInv.copy(camera.quaternion).invert();
    } else {
      qInv.identity();
    }
    const v = tmpVecRef.current;
    const project = (p: Vec3): [number, number, number] => {
      v.set(p[0], p[1], p[2]).applyQuaternion(qInv);
      return [CX + v.x * SCALE, CY - v.y * SCALE, v.z];
    };

    const isLight = theme === "light";
    const strokeColor = isLight ? "rgba(71, 85, 105, 0.36)" : "rgba(203, 213, 225, 0.34)";
    const textColor = isLight ? "#0f172a" : "#f8fafc";
    const hoverFill = isLight ? "rgba(37, 99, 235, 0.72)" : "rgba(56, 189, 248, 0.72)";

    const fillFor = (shade: number, kind: CubeRegion["kind"], active: boolean) => {
      if (active) return hoverFill;
      if (isLight) {
        const base = kind === "face" ? 236 : kind === "edge" ? 214 : 194;
        const tone = Math.round(base - (1 - shade) * 36);
        return `rgba(${tone}, ${Math.min(255, tone + 2)}, ${Math.min(255, tone + 8)}, 0.40)`;
      }
      const base = kind === "face" ? 62 : kind === "edge" ? 46 : 34;
      const tone = Math.round(base + shade * 38);
      return `rgba(${tone}, ${tone + 8}, ${tone + 18}, 0.42)`;
    };

    const items: DrawItem[] = [];
    const hullPts: Array<[number, number]> = [];

    for (const region of CUBE_REGIONS) {
      v.set(region.normal[0], region.normal[1], region.normal[2]).applyQuaternion(qInv);
      const nz = v.z;
      if (nz <= 0.01) continue;
      const shade = Math.max(0.15, Math.min(1, v.x * 0.25 + v.y * 0.52 + nz * 0.82));
      const projected = region.verts.map(project);
      let avgZ = 0;
      let centerX = 0;
      let centerY = 0;
      for (const p of projected) {
        centerX += p[0];
        centerY += p[1];
        avgZ += p[2];
        hullPts.push([p[0], p[1]]);
      }
      const invN = 1 / projected.length;
      centerX *= invN;
      centerY *= invN;
      avgZ *= invN;
      const pointsAttr = projected.map((p) => `${p[0].toFixed(1)},${p[1].toFixed(1)}`).join(" ");
      const isHover = hoveredId === region.id;
      const showLabel = Boolean(region.label) && nz > 0.26;
      const labelOpacity = showLabel ? Math.min(1, (nz - 0.26) / 0.24) : 0;

      items.push({
        key: region.id,
        depth: avgZ,
        kind: "region",
        node: (
          <g
            key={region.id}
            style={{ pointerEvents: "auto", cursor: "pointer" }}
            onMouseEnter={() => setHoveredId(region.id)}
            onMouseLeave={() => setHoveredId((prev) => (prev === region.id ? null : prev))}
            onClick={(ev) => {
              ev.stopPropagation();
              let curUp: Vec3 | null = null;
              if (camera) {
                const upVec = new THREE.Vector3(0, 1, 0).applyQuaternion(camera.quaternion);
                curUp = [upVec.x, upVec.y, upVec.z];
              }
              const { nextState, target } = advanceViewCubeClickState(
                clickStateRef.current,
                region,
                curUp,
                performance.now()
              );
              clickStateRef.current = nextState;
              if (target) onSelectView(target.dir, target.up);
            }}
          >
            <polygon
              points={pointsAttr}
              fill={fillFor(shade, region.kind, isHover)}
              stroke={strokeColor}
              strokeWidth={region.kind === "face" ? 0.95 : 0.70}
              strokeLinejoin="round"
            />
            {showLabel && (
              <text
                x={centerX}
                y={centerY}
                textAnchor="middle"
                dominantBaseline="central"
                fill={isHover ? "#ffffff" : textColor}
                fillOpacity={labelOpacity}
                fontSize={10.2}
                fontWeight={700}
                letterSpacing={0.2}
                style={{ pointerEvents: "none", fontFamily: "var(--cad-font-sans, system-ui, sans-serif)" }}
              >
                {region.label}
              </text>
            )}
          </g>
        )
      });
    }

    const originP = project(TRIAD_ORIGIN);
    const backTriad: JSX.Element[] = [];
    const frontTriad: JSX.Element[] = [];
    const originDot = (
      <circle
        key="triad:origin"
        cx={originP[0]}
        cy={originP[1]}
        r={2.5}
        fill={isLight ? "#334155" : "#cbd5e1"}
        style={{ pointerEvents: "none" }}
      />
    );
    if (originP[2] < 0) backTriad.push(originDot);
    else frontTriad.push(originDot);

    for (const ax of AXIS_DEFS) {
      const tip3: Vec3 = [
        TRIAD_ORIGIN[0] + ax.dir[0] * TRIAD_LEN,
        TRIAD_ORIGIN[1] + ax.dir[1] * TRIAD_LEN,
        TRIAD_ORIGIN[2] + ax.dir[2] * TRIAD_LEN
      ];
      const lbl3: Vec3 = [
        tip3[0] + ax.dir[0] * TRIAD_LABEL_OFFSET,
        tip3[1] + ax.dir[1] * TRIAD_LABEL_OFFSET,
        tip3[2] + ax.dir[2] * TRIAD_LABEL_OFFSET
      ];
      const tipP = project(tip3);
      const lblP = project(lbl3);
      const color = isLight ? ax.colorLight : ax.colorDark;
      const z0 = originP[2];
      const z1 = tipP[2];

      const mkSeg = (key: string, x1: number, y1: number, x2: number, y2: number) => (
        <line
          key={key}
          x1={x1}
          y1={y1}
          x2={x2}
          y2={y2}
          stroke={color}
          strokeWidth={2.0}
          strokeLinecap="round"
        />
      );

      if (z0 < 0 && z1 < 0) {
        backTriad.push(mkSeg(`triad:line:${ax.label}`, originP[0], originP[1], tipP[0], tipP[1]));
      } else if (z0 >= 0 && z1 >= 0) {
        frontTriad.push(mkSeg(`triad:line:${ax.label}`, originP[0], originP[1], tipP[0], tipP[1]));
      } else {
        const t = -z0 / (z1 - z0);
        const mx = originP[0] + t * (tipP[0] - originP[0]);
        const my = originP[1] + t * (tipP[1] - originP[1]);
        if (z0 < 0) {
          backTriad.push(mkSeg(`triad:line:${ax.label}:b`, originP[0], originP[1], mx, my));
          frontTriad.push(mkSeg(`triad:line:${ax.label}:f`, mx, my, tipP[0], tipP[1]));
        } else {
          frontTriad.push(mkSeg(`triad:line:${ax.label}:f`, originP[0], originP[1], mx, my));
          backTriad.push(mkSeg(`triad:line:${ax.label}:b`, mx, my, tipP[0], tipP[1]));
        }
      }

      const lblNode = (
        <text
          key={`triad:lbl:${ax.label}`}
          x={lblP[0]}
          y={lblP[1]}
          textAnchor="middle"
          dominantBaseline="central"
          fill={color}
          fontSize={9.2}
          fontWeight={700}
          style={{ fontFamily: "var(--cad-font-sans, system-ui, sans-serif)" }}
        >
          {ax.label}
        </text>
      );
      if (lblP[2] < 0) backTriad.push(lblNode);
      else frontTriad.push(lblNode);
    }

    items.sort((a, b) => a.depth - b.depth);
    const hull = computeConvexHull2D(hullPts);
    const hullClipPath =
      hull.length >= 3
        ? `polygon(${hull.map((p) => `${p[0].toFixed(1)}px ${p[1].toFixed(1)}px`).join(", ")})`
        : "none";
    return { items, backTriadNodes: backTriad, frontTriadNodes: frontTriad, hullClipPath };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    camera,
    theme,
    hoveredId,
    onSelectView,
    lastQuatRef.current[0],
    lastQuatRef.current[1],
    lastQuatRef.current[2],
    lastQuatRef.current[3]
  ]);

  const isLightMode = theme === "light";
  const cubeItems = drawItems.filter((d) => d.kind === "region");
  return (
    <div
      className="view-cube-widget"
      aria-label="Orientation ViewCube"
      style={{
        position: "absolute",
        right: 12,
        bottom: 12,
        width: SIZE,
        height: SIZE,
        zIndex: 12,
        pointerEvents: "none",
        userSelect: "none"
      }}
    >
      {/* Layer 0: back-half RGB triad occluded & blurred by the Acrylic cube */}
      <svg
        width={SIZE}
        height={SIZE}
        viewBox={`0 0 ${SIZE} ${SIZE}`}
        aria-hidden="true"
        style={{ position: "absolute", inset: 0, overflow: "visible", pointerEvents: "none" }}
      >
        <g>{backTriadNodes}</g>
      </svg>
      {/* Layer 1: frosted Acrylic backdrop clipped strictly to the cube silhouette */}
      <div
        aria-hidden="true"
        style={{
          position: "absolute",
          inset: 0,
          clipPath: hullClipPath,
          WebkitClipPath: hullClipPath,
          backdropFilter: "blur(4.2px) saturate(145%)",
          WebkitBackdropFilter: "blur(4.2px) saturate(145%)",
          background: isLightMode ? "rgba(241, 245, 249, 0.10)" : "rgba(15, 23, 42, 0.16)",
          pointerEvents: "none"
        }}
      />
      {/* Layer 2: frosted cube faces + unoccluded front-half RGB triad */}
      <svg
        width={SIZE}
        height={SIZE}
        viewBox={`0 0 ${SIZE} ${SIZE}`}
        style={{ position: "relative", overflow: "visible" }}
      >
        <defs>
          <filter id="vc-cube-shadow" x="-30%" y="-30%" width="160%" height="160%">
            <feDropShadow
              dx="0"
              dy="4"
              stdDeviation="4.5"
              floodColor={isLightMode ? "#0f172a" : "#000000"}
              floodOpacity={isLightMode ? 0.22 : 0.46}
            />
          </filter>
        </defs>
        <g filter="url(#vc-cube-shadow)">{cubeItems.map((item) => item.node)}</g>
        <g>{frontTriadNodes}</g>
      </svg>
    </div>
  );
}
