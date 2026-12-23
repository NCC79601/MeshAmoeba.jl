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

// 45-degree chamfered cube (S=1.0, C=0.66, K=0.44) -> 6 octagonal faces, 12 rectangular edge chamfers, 8 coplanar corner facets.
const S = 1.0;
const C = 0.66;
const K = 0.44;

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

function nearestOrthoUp(dir: Vec3, currentUp: Vec3 | null, fallback: Vec3): Vec3 {
  if (!currentUp) return fallback;
  const n = normalize3(dir);
  const d = dot3(currentUp, n);
  const proj: Vec3 = [currentUp[0] - d * n[0], currentUp[1] - d * n[1], currentUp[2] - d * n[2]];
  if (Math.hypot(proj[0], proj[1], proj[2]) < 1e-4) return fallback;
  const p = normalize3(proj);
  const baseV = fallback;
  const baseU = normalize3(cross3(baseV, n));
  const candidates: Vec3[] = [
    baseV,
    [-baseV[0], -baseV[1], -baseV[2]],
    baseU,
    [-baseU[0], -baseU[1], -baseU[2]]
  ];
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

/**
 * Interactive SVG 45-degree chamfered 3D orientation cube with rigidly attached
 * corner-mounted RGB XYZ triad synchronized live with the main camera quaternion.
 */
export function ViewCube({ camera, theme, onSelectView }: ViewCubeProps) {
  const [hoveredId, setHoveredId] = useState<string | null>(null);
  const [, setTick] = useState(0);
  const lastQuatRef = useRef<[number, number, number, number]>([0, 0, 0, 1]);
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

  const drawItems = useMemo<DrawItem[]>(() => {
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
    const strokeColor = isLight ? "rgba(71, 85, 105, 0.34)" : "rgba(148, 163, 184, 0.32)";
    const textColor = isLight ? "#1e293b" : "#f1f5f9";
    const hoverFill = isLight ? "rgba(37, 99, 235, 0.88)" : "rgba(56, 189, 248, 0.88)";

    const fillFor = (shade: number, kind: CubeRegion["kind"], active: boolean) => {
      if (active) return hoverFill;
      if (isLight) {
        const base = kind === "face" ? 242 : kind === "edge" ? 224 : 210;
        const tone = Math.round(base - (1 - shade) * 32);
        return `rgba(${tone}, ${Math.min(255, tone + 2)}, ${Math.min(255, tone + 7)}, 0.9)`;
      }
      const base = kind === "face" ? 58 : kind === "edge" ? 46 : 38;
      const tone = Math.round(base + shade * 30);
      return `rgba(${tone}, ${tone + 6}, ${tone + 15}, 0.88)`;
    };

    const items: DrawItem[] = [];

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
              const snappedUp =
                region.kind === "face"
                  ? nearestOrthoUp(region.dir, curUp, region.upHint)
                  : region.upHint;
              onSelectView(region.dir, snappedUp);
            }}
          >
            <polygon
              points={pointsAttr}
              fill={fillFor(shade, region.kind, isHover)}
              stroke={strokeColor}
              strokeWidth={region.kind === "face" ? 0.95 : 0.65}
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
    items.push({
      key: "triad:origin",
      depth: originP[2],
      kind: "origin",
      node: (
        <circle
          key="triad:origin"
          cx={originP[0]}
          cy={originP[1]}
          r={2.5}
          fill={isLight ? "#334155" : "#cbd5e1"}
          style={{ pointerEvents: "none" }}
        />
      )
    });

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
      const midZ = (originP[2] + tipP[2]) * 0.5;
      items.push({
        key: `triad:${ax.label}`,
        depth: midZ,
        kind: "axis",
        node: (
          <g key={`triad:${ax.label}`} style={{ pointerEvents: "none" }}>
            <line
              x1={originP[0]}
              y1={originP[1]}
              x2={tipP[0]}
              y2={tipP[1]}
              stroke={color}
              strokeWidth={2.0}
              strokeLinecap="round"
            />
            <text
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
          </g>
        )
      });
    }

    items.sort((a, b) => a.depth - b.depth);
    return items;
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
      <svg width={SIZE} height={SIZE} viewBox={`0 0 ${SIZE} ${SIZE}`} style={{ overflow: "visible" }}>
        {drawItems.map((item) => item.node)}
      </svg>
    </div>
  );
}
