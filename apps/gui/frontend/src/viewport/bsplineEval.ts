/**
 * Pure TypeScript clamped open uniform B-spline evaluation helpers for live 2D
 * meridional and 3D FFD boundary curves. Matches column-major control-point
 * indexing (`i + j * nu + k * nu * nv`) with zero external dependencies.
 */

function clampedUniformKnots(nCp: number, degree: number): number[] {
  const m = nCp + degree + 1;
  const knots = new Array<number>(m);
  const nInner = nCp - degree;
  for (let i = 0; i <= degree; i += 1) {
    knots[i] = 0;
    knots[m - 1 - i] = 1;
  }
  if (nInner > 1) {
    for (let i = 1; i < nInner; i += 1) {
      knots[degree + i] = i / nInner;
    }
  }
  return knots;
}

function findSpan(nCp: number, degree: number, u: number, knots: number[]): number {
  const lastIdx = nCp - 1;
  if (u >= knots[lastIdx + 1]) return lastIdx;
  if (u <= knots[degree]) return degree;
  let low = degree;
  let high = lastIdx + 1;
  let mid = (low + high) >> 1;
  while (u < knots[mid] || u >= knots[mid + 1]) {
    if (u < knots[mid]) {
      high = mid;
    } else {
      low = mid;
    }
    mid = (low + high) >> 1;
  }
  return mid;
}

export type CurveType = "bspline" | "bezier_hermite";

/**
 * Construct a clamped degree-3 knot vector encoding a piecewise C^1 cubic Bezier /
 * Hermite spline with multiplicity-3 interior knots (`nCp >= 4`, `(nCp - 1) % 3 == 0`).
 */
export function piecewiseCubicBezierKnots(nCp: number): number[] {
  if (nCp < 4 || (nCp - 1) % 3 !== 0) {
    throw new Error(
      `piecewiseCubicBezierKnots requires nCp >= 4 and (nCp - 1) % 3 === 0, got ${nCp}`
    );
  }
  const nSeg = Math.floor((nCp - 1) / 3);
  const knots = new Array<number>(nCp + 4).fill(0);
  for (let s = 1; s < nSeg; s += 1) {
    const u = s / nSeg;
    const base = 4 + 3 * (s - 1);
    knots[base] = u;
    knots[base + 1] = u;
    knots[base + 2] = u;
  }
  for (let i = nCp; i < nCp + 4; i += 1) knots[i] = 1;
  return knots;
}

function axisKnots(nCp: number, degree: number, curveType: CurveType = "bspline"): number[] {
  if (curveType === "bezier_hermite" && degree === 3 && nCp >= 4 && (nCp - 1) % 3 === 0) {
    return piecewiseCubicBezierKnots(nCp);
  }
  return clampedUniformKnots(nCp, degree);
}

/**
 * Evaluate a clamped open uniform B-spline (or piecewise cubic Bezier) curve through
 * 2D or 3D control points. Returns `nSamples` points uniformly sampled over `u in [0, 1]`.
 */
export function evalClampedUniformBSplineCurve(
  ctrlPts: number[][],
  degree: number,
  nSamples = 25,
  curveType: CurveType = "bspline"
): number[][] {
  const nCp = ctrlPts.length;
  if (nCp === 0) return [];
  const dim = ctrlPts[0].length;
  if (nCp === 1) return [ctrlPts[0].slice()];

  const p = Math.max(1, Math.min(degree, nCp - 1));
  const ns = Math.max(2, nSamples);
  const knots = axisKnots(nCp, p, curveType);
  const out: number[][] = new Array(ns);
  const d: number[][] = Array.from({ length: p + 1 }, () => new Array<number>(dim).fill(0));

  for (let s = 0; s < ns; s += 1) {
    const u = s === ns - 1 ? 1 : s / (ns - 1);
    const span = findSpan(nCp, p, u, knots);
    for (let j = 0; j <= p; j += 1) {
      const cp = ctrlPts[span - p + j];
      for (let c = 0; c < dim; c += 1) {
        d[j][c] = cp[c] ?? 0;
      }
    }
    for (let r = 1; r <= p; r += 1) {
      for (let j = p; j >= r; j -= 1) {
        const left = knots[span - p + j];
        const right = knots[span + 1 + j - r];
        const denom = right - left;
        const alpha = denom > 1e-15 ? (u - left) / denom : 0;
        const oneMinus = 1 - alpha;
        for (let c = 0; c < dim; c += 1) {
          d[j][c] = oneMinus * d[j - 1][c] + alpha * d[j][c];
        }
      }
    }
    out[s] = d[p].slice();
  }
  return out;
}

/**
 * Sample the 4 exact boundary curves of a clamped 2D tensor-product B-spline FFD block.
 * Order matches backend: `v=0`, `v=1` along `u`, then `u=0`, `u=1` along `v`.
 */
export function sample2DBlockBoundaryCurves(
  cpCoords: number[][],
  nCp: number[],
  degrees: number[],
  nSamples = 25,
  curveType: CurveType = "bspline"
): number[][][] {
  if (nCp.length < 2 || degrees.length < 2) return [];
  const nu = nCp[0];
  const nv = nCp[1];
  const du = degrees[0];
  const dv = degrees[1];
  if (nu < 2 || nv < 2 || cpCoords.length !== nu * nv) return [];

  const at = (i: number, j: number) => cpCoords[i + j * nu];
  const curves: number[][][] = [];
  for (const jFixed of [0, nv - 1]) {
    const row: number[][] = new Array(nu);
    for (let i = 0; i < nu; i += 1) row[i] = at(i, jFixed);
    curves.push(evalClampedUniformBSplineCurve(row, du, nSamples, curveType));
  }
  for (const iFixed of [0, nu - 1]) {
    const col: number[][] = new Array(nv);
    for (let j = 0; j < nv; j += 1) col[j] = at(iFixed, j);
    curves.push(evalClampedUniformBSplineCurve(col, dv, nSamples, curveType));
  }
  return curves;
}

/**
 * Evaluate 1D clamped open uniform B-spline basis values and first derivatives
 * at parameter `u` for `nCp` control points and degree `p`.
 */
function basisAndDeriv1D(
  u: number,
  nCp: number,
  degree: number,
  curveType: CurveType = "bspline"
): { span: number; N: number[]; dN: number[] } {
  const p = Math.max(1, Math.min(degree, nCp - 1));
  const uc = Math.max(0, Math.min(1, u));
  const knots = axisKnots(nCp, p, curveType);
  const span = findSpan(nCp, p, uc, knots);
  const ndu: number[][] = Array.from({ length: p + 1 }, () => new Array<number>(p + 1).fill(0));
  const left = new Array<number>(p + 1).fill(0);
  const right = new Array<number>(p + 1).fill(0);
  ndu[0][0] = 1;
  for (let j = 1; j <= p; j += 1) {
    left[j] = uc - knots[span + 1 - j];
    right[j] = knots[span + j] - uc;
    let saved = 0;
    for (let r = 0; r < j; r += 1) {
      ndu[j][r] = right[r + 1] + left[j - r];
      const temp = ndu[j][r] > 1e-15 ? ndu[r][j - 1] / ndu[j][r] : 0;
      ndu[r][j] = saved + right[r + 1] * temp;
      saved = left[j - r] * temp;
    }
    ndu[j][j] = saved;
  }
  const N = new Array<number>(p + 1);
  const dN = new Array<number>(p + 1);
  for (let j = 0; j <= p; j += 1) N[j] = ndu[j][p];
  // First derivative via standard Piegl & Tiller formula (k = 1)
  for (let r = 0; r <= p; r += 1) {
    let d = 0;
    if (r >= 1) {
      const denom = ndu[p][r - 1];
      if (denom > 1e-15) d += ndu[r - 1][p - 1] / denom;
    }
    if (r <= p - 1) {
      const denom = ndu[p][r];
      if (denom > 1e-15) d -= ndu[r][p - 1] / denom;
    }
    dN[r] = p * d;
  }
  return { span, N, dN };
}

/**
 * Evaluate a clamped 2D tensor-product B-spline surface and its first partial derivatives
 * at `(u, v) in [0, 1]^2`. Returns `{ pos, du, dv }`.
 */
export function eval2DBSplineSurface(
  u: number,
  v: number,
  cpCoords: number[][],
  nCp: number[],
  degrees: number[],
  curveType: CurveType = "bspline"
): { pos: [number, number]; du: [number, number]; dv: [number, number] } {
  const nu = nCp[0] ?? 2;
  const nv = nCp[1] ?? 2;
  const pu = Math.max(1, Math.min(degrees[0] ?? 1, nu - 1));
  const pv = Math.max(1, Math.min(degrees[1] ?? 1, nv - 1));
  const bu = basisAndDeriv1D(u, nu, pu, curveType);
  const bv = basisAndDeriv1D(v, nv, pv, "bspline");
  let pz = 0;
  let pr = 0;
  let duz = 0;
  let dur = 0;
  let dvz = 0;
  let dvr = 0;
  for (let j = 0; j <= pv; j += 1) {
    const cj = bv.span - pv + j;
    const Nj = bv.N[j];
    const dNj = bv.dN[j];
    for (let i = 0; i <= pu; i += 1) {
      const ci = bu.span - pu + i;
      const cp = cpCoords[ci + cj * nu];
      if (!cp) continue;
      const Ni = bu.N[i];
      const dNi = bu.dN[i];
      const z = cp[0] ?? 0;
      const r = cp[1] ?? 0;
      const w = Ni * Nj;
      const wu = dNi * Nj;
      const wv = Ni * dNj;
      pz += w * z;
      pr += w * r;
      duz += wu * z;
      dur += wu * r;
      dvz += wv * z;
      dvr += wv * r;
    }
  }
  return { pos: [pz, pr], du: [duz, dur], dv: [dvz, dvr] };
}

/**
 * Invert a baseline 2D point `(z, r)` to parametric coordinates `(u, v) in [0, 1]^2`
 * using safeguarded 2D Newton iteration. Returns `null` if the point lies more than
 * 5% of the block span outside the baseline control net bounds.
 */
export function invert2DBSplineParam(
  z: number,
  r: number,
  cpCoords0: number[][],
  nCp: number[],
  degrees: number[],
  curveType: CurveType = "bspline"
): [number, number] | null {
  if (cpCoords0.length === 0 || nCp.length < 2 || degrees.length < 2) return null;
  let zMin = Infinity;
  let zMax = -Infinity;
  let rMin = Infinity;
  let rMax = -Infinity;
  for (const p of cpCoords0) {
    const pz = p[0] ?? 0;
    const pr = p[1] ?? 0;
    if (pz < zMin) zMin = pz;
    if (pz > zMax) zMax = pz;
    if (pr < rMin) rMin = pr;
    if (pr > rMax) rMax = pr;
  }
  const spanZ = Math.max(1e-9, zMax - zMin);
  const spanR = Math.max(1e-9, rMax - rMin);
  const padZ = 0.05 * spanZ;
  const padR = 0.05 * spanR;
  if (z < zMin - padZ || z > zMax + padZ || r < rMin - padR || r > rMax + padR) {
    return null;
  }
  let u = Math.max(0, Math.min(1, (z - zMin) / spanZ));
  let v = Math.max(0, Math.min(1, (r - rMin) / spanR));
  for (let iter = 0; iter < 5; iter += 1) {
    const ev = eval2DBSplineSurface(u, v, cpCoords0, nCp, degrees, curveType);
    const fz = ev.pos[0] - z;
    const fr = ev.pos[1] - r;
    if (fz * fz + fr * fr <= 1e-18 * (spanZ * spanZ + spanR * spanR)) break;
    const det = ev.du[0] * ev.dv[1] - ev.du[1] * ev.dv[0];
    if (Math.abs(det) <= 1e-18) break;
    const invDet = 1 / det;
    const du = (fz * ev.dv[1] - fr * ev.dv[0]) * invDet;
    const dv = (ev.du[0] * fr - ev.du[1] * fz) * invDet;
    u = Math.max(0, Math.min(1, u - du));
    v = Math.max(0, Math.min(1, v - dv));
  }
  return [u, v];
}

/**
 * Evaluate the 2D FFD displacement `[dz, dr]` at parametric coordinates `(u, v)`
 * given control-point delta array `dP`.
 */
export function eval2DBSplineDisplacement(
  u: number,
  v: number,
  dP: number[][],
  nCp: number[],
  degrees: number[]
): [number, number] {
  const nu = nCp[0] ?? 2;
  const nv = nCp[1] ?? 2;
  const pu = Math.max(1, Math.min(degrees[0] ?? 1, nu - 1));
  const pv = Math.max(1, Math.min(degrees[1] ?? 1, nv - 1));
  const bu = basisAndDeriv1D(u, nu, pu);
  const bv = basisAndDeriv1D(v, nv, pv);
  let dz = 0;
  let dr = 0;
  for (let j = 0; j <= pv; j += 1) {
    const cj = bv.span - pv + j;
    const Nj = bv.N[j];
    for (let i = 0; i <= pu; i += 1) {
      const ci = bu.span - pu + i;
      const dp = dP[ci + cj * nu];
      if (!dp) continue;
      const w = bu.N[i] * Nj;
      dz += w * (dp[0] ?? 0);
      dr += w * (dp[1] ?? 0);
    }
  }
  return [dz, dr];
}

/**
 * Sample the 12 exact boundary edge curves of a clamped 3D tensor-product B-spline FFD block.
 * Order matches backend: 4 `u`-edges, 4 `v`-edges, then 4 `w`-edges.
 */
export function sample3DBlockBoundaryCurves(
  cpCoords: number[][],
  nCp: number[],
  degrees: number[],
  nSamples = 17
): number[][][] {
  if (nCp.length < 3 || degrees.length < 3) return [];
  const nu = nCp[0];
  const nv = nCp[1];
  const nw = nCp[2];
  const du = degrees[0];
  const dv = degrees[1];
  const dw = degrees[2];
  if (nu < 2 || nv < 2 || nw < 2 || cpCoords.length !== nu * nv * nw) return [];

  const at = (i: number, j: number, k: number) => cpCoords[i + j * nu + k * nu * nv];
  const curves: number[][][] = [];
  for (const j of [0, nv - 1]) {
    for (const k of [0, nw - 1]) {
      const edge: number[][] = new Array(nu);
      for (let i = 0; i < nu; i += 1) edge[i] = at(i, j, k);
      curves.push(evalClampedUniformBSplineCurve(edge, du, nSamples));
    }
  }
  for (const i of [0, nu - 1]) {
    for (const k of [0, nw - 1]) {
      const edge: number[][] = new Array(nv);
      for (let j = 0; j < nv; j += 1) edge[j] = at(i, j, k);
      curves.push(evalClampedUniformBSplineCurve(edge, dv, nSamples));
    }
  }
  for (const i of [0, nu - 1]) {
    for (const j of [0, nv - 1]) {
      const edge: number[][] = new Array(nw);
      for (let k = 0; k < nw; k += 1) edge[k] = at(i, j, k);
      curves.push(evalClampedUniformBSplineCurve(edge, dw, nSamples));
    }
  }
  return curves;
}

export interface MeridionalFrame {
  origin: [number, number, number];
  ez: [number, number, number];
  e1: [number, number, number];
  e2: [number, number, number];
  er: [number, number, number];
  /** Unit normal pointing from the half-plane toward the camera (`cross(ez, er)`). */
  normal: [number, number, number];
  to3d: (z: number, r: number) => [number, number, number];
  project3d: (p: [number, number, number]) => [number, number];
}

function norm3(v: [number, number, number]): [number, number, number] {
  const len = Math.hypot(v[0], v[1], v[2]);
  return len > 1e-12 ? [v[0] / len, v[1] / len, v[2] / len] : [0, 0, 1];
}

function dot3(a: [number, number, number], b: [number, number, number]): number {
  return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

function cross3(
  a: [number, number, number],
  b: [number, number, number]
): [number, number, number] {
  return [
    a[1] * b[2] - a[2] * b[1],
    a[2] * b[0] - a[0] * b[2],
    a[0] * b[1] - a[1] * b[0]
  ];
}

/**
 * Orthonormal cylindrical frame at meridional azimuth `thetaDeg` around `axis`.
 * For `axis = [0, 0, 1]`, `e1 = +X`, `e2 = +Y`, so `0°` is XOZ and `90°` is YOZ.
 * Looking along `-normal` with `up = er` places `+ez` right and `+er` up.
 */
export function meridionalFrameFromAxis(
  origin: [number, number, number],
  axis: [number, number, number],
  thetaDeg: number
): MeridionalFrame {
  const ez = Math.hypot(axis[0], axis[1], axis[2]) > 1e-12 ? norm3(axis) : ([0, 0, 1] as [number, number, number]);
  const ref: [number, number, number] = Math.abs(ez[0]) < 0.9 ? [1, 0, 0] : [0, 1, 0];
  const d = dot3(ref, ez);
  const e1 = norm3([ref[0] - d * ez[0], ref[1] - d * ez[1], ref[2] - d * ez[2]]);
  const e2 = norm3(cross3(ez, e1));
  const rad = (thetaDeg * Math.PI) / 180;
  const ct = Math.cos(rad);
  const st = Math.sin(rad);
  const er: [number, number, number] = [
    ct * e1[0] + st * e2[0],
    ct * e1[1] + st * e2[1],
    ct * e1[2] + st * e2[2]
  ];
  const normal = norm3(cross3(ez, er));
  const to3d = (z: number, r: number): [number, number, number] => [
    origin[0] + z * ez[0] + r * er[0],
    origin[1] + z * ez[1] + r * er[1],
    origin[2] + z * ez[2] + r * er[2]
  ];
  const project3d = (p: [number, number, number]): [number, number] => {
    const dx = p[0] - origin[0];
    const dy = p[1] - origin[1];
    const dz = p[2] - origin[2];
    const rel: [number, number, number] = [dx, dy, dz];
    return [dot3(rel, ez), Math.max(0, dot3(rel, er))];
  };
  return { origin, ez, e1, e2, er, normal, to3d, project3d };
}

/**
 * Circular mean azimuth (degrees in `[0, 360)`) of sampled mesh vertices around `axis`.
 */
export function computeMeshMidPitchDeg(
  zones: ReadonlyArray<{ positions: Float32Array }> | null | undefined,
  origin: [number, number, number],
  axis: [number, number, number]
): number | null {
  if (!zones || zones.length === 0) return null;
  const { ez, e1, e2 } = meridionalFrameFromAxis(origin, axis, 0);
  let sumC = 0;
  let sumS = 0;
  let count = 0;
  for (const z of zones) {
    const pos = z.positions;
    const nVerts = Math.floor(pos.length / 3);
    const step = Math.max(1, Math.floor(nVerts / 400));
    for (let i = 0; i < nVerts; i += step) {
      const dx = pos[i * 3] - origin[0];
      const dy = pos[i * 3 + 1] - origin[1];
      const dz = pos[i * 3 + 2] - origin[2];
      // Suppress unused ez warning while keeping frame consistent.
      void ez;
      const c1 = dx * e1[0] + dy * e1[1] + dz * e1[2];
      const c2 = dx * e2[0] + dy * e2[1] + dz * e2[2];
      const r = Math.hypot(c1, c2);
      if (r > 1e-6) {
        sumC += c1 / r;
        sumS += c2 / r;
        count += 1;
      }
    }
  }
  if (count === 0 || Math.hypot(sumC, sumS) <= 1e-6) return null;
  const deg = (Math.atan2(sumS, sumC) * 180) / Math.PI;
  return ((deg % 360) + 360) % 360;
}

/**
 * Invert a 2D physical point `(z, r)` into parameter coordinates `(u, v) in [0, 1]^2`
 * on a clamped tensor-product B-spline (or piecewise cubic Bezier) surface using a
 * coarse grid seed followed by damped 2x2 Newton iterations.
 */
export function invert2DBSplinePoint(
  z: number,
  r: number,
  cpCoords: number[][],
  nCp: number[],
  degrees: number[],
  curveType: CurveType = "bspline"
): [number, number] {
  const nu = nCp[0] ?? 2;
  const nv = nCp[1] ?? 2;
  const su = Math.max(12, nu * 2);
  const sv = Math.max(4, nv * 2);
  let bestU = 0.5;
  let bestV = 0.5;
  let bestD2 = Infinity;
  for (let ju = 0; ju <= su; ju += 1) {
    const u = ju / su;
    for (let jv = 0; jv <= sv; jv += 1) {
      const v = jv / sv;
      const { pos } = eval2DBSplineSurface(u, v, cpCoords, nCp, degrees, curveType);
      const dz = pos[0] - z;
      const dr = pos[1] - r;
      const d2 = dz * dz + dr * dr;
      if (d2 < bestD2) {
        bestD2 = d2;
        bestU = u;
        bestV = v;
      }
    }
  }
  let u = bestU;
  let v = bestV;
  for (let it = 0; it < 12; it += 1) {
    const { pos, du, dv } = eval2DBSplineSurface(u, v, cpCoords, nCp, degrees, curveType);
    const fz = pos[0] - z;
    const fr = pos[1] - r;
    if (fz * fz + fr * fr < 1e-20) break;
    const det = du[0] * dv[1] - du[1] * dv[0];
    if (Math.abs(det) < 1e-18) break;
    const stepU = (dv[1] * fz - dv[0] * fr) / det;
    const stepV = (-du[1] * fz + du[0] * fr) / det;
    let alpha = 1.0;
    const curD2 = fz * fz + fr * fr;
    let nextU = Math.max(0, Math.min(1, u - stepU));
    let nextV = Math.max(0, Math.min(1, v - stepV));
    for (let ls = 0; ls < 6; ls += 1) {
      nextU = Math.max(0, Math.min(1, u - alpha * stepU));
      nextV = Math.max(0, Math.min(1, v - alpha * stepV));
      const { pos: np } = eval2DBSplineSurface(nextU, nextV, cpCoords, nCp, degrees, curveType);
      const nd2 = (np[0] - z) ** 2 + (np[1] - r) ** 2;
      if (nd2 < curD2) break;
      alpha *= 0.5;
    }
    const move = Math.hypot(nextU - u, nextV - v);
    u = nextU;
    v = nextV;
    if (move < 1e-10) break;
  }
  return [u, v];
}

/**
 * Push a 2D meridional polyline `[z, r][]` through the deformation from `cpCoords0` to
 * `cpCoordsLive`, preserving exterior offset vectors smoothly for points outside `[0, 1]^2`.
 */
export function deform2DMeridionalCurve(
  pts: [number, number][],
  cpCoords0: number[][],
  cpCoordsLive: number[][],
  nCp: number[],
  degrees: number[],
  curveType: CurveType = "bspline"
): [number, number][] {
  if (
    pts.length === 0 ||
    cpCoords0.length === 0 ||
    cpCoords0.length !== cpCoordsLive.length
  ) {
    return pts;
  }
  let maxDelta = 0;
  for (let i = 0; i < cpCoords0.length; i += 1) {
    const a = cpCoords0[i];
    const b = cpCoordsLive[i];
    const dz = Math.abs((b[0] ?? 0) - (a[0] ?? 0));
    const dr = Math.abs((b[1] ?? 0) - (a[1] ?? 0));
    if (dz > maxDelta) maxDelta = dz;
    if (dr > maxDelta) maxDelta = dr;
  }
  if (maxDelta < 1e-12) return pts;

  return pts.map(([z, r]) => {
    const [u, v] = invert2DBSplinePoint(z, r, cpCoords0, nCp, degrees, curveType);
    const { pos: p0 } = eval2DBSplineSurface(u, v, cpCoords0, nCp, degrees, curveType);
    const { pos: p1 } = eval2DBSplineSurface(u, v, cpCoordsLive, nCp, degrees, curveType);
    const offZ = z - p0[0];
    const offR = r - p0[1];
    return [p1[0] + offZ, Math.max(0, p1[1] + offR)];
  });
}
