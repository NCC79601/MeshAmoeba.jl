import type { Vec3 } from "../api/types";

export type CoverageVertexStatus = 0 | 1 | 2 | 3;
// 0 = unrelated, 1 = inside, 2 = outside_clamped_cut, 3 = outside_invalid

export interface ClientCoverageResult {
  isAffine: boolean;
  counts: { inside: number; outside_clamped: number; outside_invalid: number };
  overflowFaces: string[];
  /** Vertex status map aligned to zone vertex indices (`0..nVerts-1`). */
  status: Uint8Array;
}

function det3(
  a00: number, a01: number, a02: number,
  a10: number, a11: number, a12: number,
  a20: number, a21: number, a22: number
): number {
  return (
    a00 * (a11 * a22 - a12 * a21) -
    a01 * (a10 * a22 - a12 * a20) +
    a02 * (a10 * a21 - a11 * a20)
  );
}

function invert3(m: number[]): number[] | null {
  const [a, b, c, d, e, f, g, h, i] = m;
  const det = det3(a, b, c, d, e, f, g, h, i);
  if (!Number.isFinite(det) || Math.abs(det) < 1e-24) return null;
  const invD = 1 / det;
  return [
    (e * i - f * h) * invD,
    (c * h - b * i) * invD,
    (b * f - c * e) * invD,
    (f * g - d * i) * invD,
    (a * i - c * g) * invD,
    (c * d - a * f) * invD,
    (d * h - e * g) * invD,
    (b * g - a * h) * invD,
    (a * e - b * d) * invD
  ];
}

function detectSeparableBox(
  coords: Vec3[],
  nCp: [number, number, number]
): { p0: Vec3; Ainv: number[] } | null {
  const [nu, nv, nw] = nCp;
  if (coords.length !== nu * nv * nw || nu < 2 || nv < 2 || nw < 2) return null;
  const at = (i: number, j: number, k: number): Vec3 => coords[i + nu * (j + nv * k)];
  const p0 = at(0, 0, 0);
  const p1 = at(nu - 1, 0, 0);
  const p2 = at(0, nv - 1, 0);
  const p3 = at(0, 0, nw - 1);
  const a1: Vec3 = [p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2]];
  const a2: Vec3 = [p2[0] - p0[0], p2[1] - p0[1], p2[2] - p0[2]];
  const a3: Vec3 = [p3[0] - p0[0], p3[1] - p0[1], p3[2] - p0[2]];
  const n1 = Math.hypot(a1[0], a1[1], a1[2]);
  const n2 = Math.hypot(a2[0], a2[1], a2[2]);
  const n3 = Math.hypot(a3[0], a3[1], a3[2]);
  const lBox = Math.max(n1, n2, n3);
  if (lBox <= 0 || n1 <= 0 || n2 <= 0 || n3 <= 0) return null;
  const det = det3(a1[0], a2[0], a3[0], a1[1], a2[1], a3[1], a1[2], a2[2], a3[2]);
  if (Math.abs(det) <= 1e-10 * n1 * n2 * n3) return null;

  const alpha1 = new Float64Array(nu);
  const alpha2 = new Float64Array(nv);
  const alpha3 = new Float64Array(nw);
  for (let i = 0; i < nu; i += 1) {
    const q = at(i, 0, 0);
    alpha1[i] = ((q[0] - p0[0]) * a1[0] + (q[1] - p0[1]) * a1[1] + (q[2] - p0[2]) * a1[2]) / (n1 * n1);
    if (i > 0 && alpha1[i] <= alpha1[i - 1]) return null;
  }
  for (let j = 0; j < nv; j += 1) {
    const q = at(0, j, 0);
    alpha2[j] = ((q[0] - p0[0]) * a2[0] + (q[1] - p0[1]) * a2[1] + (q[2] - p0[2]) * a2[2]) / (n2 * n2);
    if (j > 0 && alpha2[j] <= alpha2[j - 1]) return null;
  }
  for (let k = 0; k < nw; k += 1) {
    const q = at(0, 0, k);
    alpha3[k] = ((q[0] - p0[0]) * a3[0] + (q[1] - p0[1]) * a3[1] + (q[2] - p0[2]) * a3[2]) / (n3 * n3);
    if (k > 0 && alpha3[k] <= alpha3[k - 1]) return null;
  }
  const tol = 1e-8 * Math.max(lBox, 1);
  for (let k = 0; k < nw; k += 1) {
    for (let j = 0; j < nv; j += 1) {
      for (let i = 0; i < nu; i += 1) {
        const q = at(i, j, k);
        const ex = p0[0] + alpha1[i] * a1[0] + alpha2[j] * a2[0] + alpha3[k] * a3[0];
        const ey = p0[1] + alpha1[i] * a1[1] + alpha2[j] * a2[1] + alpha3[k] * a3[1];
        const ez = p0[2] + alpha1[i] * a1[2] + alpha2[j] * a2[2] + alpha3[k] * a3[2];
        if (Math.hypot(q[0] - ex, q[1] - ey, q[2] - ez) > tol) return null;
      }
    }
  }
  const Ainv = invert3([
    a1[0], a2[0], a3[0],
    a1[1], a2[1], a3[1],
    a1[2], a2[2], a3[2]
  ]);
  return Ainv ? { p0, Ainv } : null;
}

const FACE_NAMES: Array<[string, string]> = [
  ["-i", "+i"],
  ["-j", "+j"],
  ["-k", "+k"]
];

/**
 * Fast client-side classification for affine/separable parallelepiped boxes during live drag.
 * Returns null for curved cages so callers show stale/pending status and rely on `/api/ffd/coverage`.
 */
export function classifyAffineBoxVertices(
  cpCoords: Vec3[],
  nCp: [number, number, number],
  clampedFaces: Array<[number, number]>,
  positions: Float32Array,
  boundVertexMask: Uint8Array,
  freeExteriorMask?: Uint8Array
): ClientCoverageResult | null {
  const box = detectSeparableBox(cpCoords, nCp);
  if (!box) return null;
  const nVerts = Math.floor(positions.length / 3);
  const status = new Uint8Array(nVerts);
  const { p0, Ainv } = box;
  const tolS = 1e-6;
  let inside = 0;
  let outsideClamped = 0;
  let outsideInvalid = 0;
  const ovfSet = new Set<string>();

  for (let v = 0; v < nVerts; v += 1) {
    if (!boundVertexMask[v]) continue;
    const dx = positions[v * 3] - p0[0];
    const dy = positions[v * 3 + 1] - p0[1];
    const dz = positions[v * 3 + 2] - p0[2];
    const s0 = Ainv[0] * dx + Ainv[1] * dy + Ainv[2] * dz;
    const s1 = Ainv[3] * dx + Ainv[4] * dy + Ainv[5] * dz;
    const s2 = Ainv[6] * dx + Ainv[7] * dy + Ainv[8] * dz;
    const sv = [s0, s1, s2];
    let outAny = false;
    let anyClamped = false;
    const unclampedFaces: string[] = [];
    for (let d = 0; d < 3; d += 1) {
      if (sv[d] < -tolS) {
        outAny = true;
        if ((clampedFaces[d]?.[0] ?? 0) >= 1) {
          anyClamped = true;
        } else {
          unclampedFaces.push(FACE_NAMES[d][0]);
        }
      } else if (sv[d] > 1 + tolS) {
        outAny = true;
        if ((clampedFaces[d]?.[1] ?? 0) >= 1) {
          anyClamped = true;
        } else {
          unclampedFaces.push(FACE_NAMES[d][1]);
        }
      }
    }
    if (!outAny) {
      status[v] = 1;
      inside += 1;
    } else if (anyClamped || freeExteriorMask?.[v] === 1) {
      status[v] = 2;
      outsideClamped += 1;
    } else {
      status[v] = 3;
      outsideInvalid += 1;
      for (const fn of unclampedFaces) ovfSet.add(fn);
    }
  }
  return {
    isAffine: true,
    counts: { inside, outside_clamped: outsideClamped, outside_invalid: outsideInvalid },
    overflowFaces: Array.from(ovfSet).sort(),
    status
  };
}
