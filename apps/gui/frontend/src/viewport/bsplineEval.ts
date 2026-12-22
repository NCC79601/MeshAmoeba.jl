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

/**
 * Evaluate a clamped open uniform B-spline curve through 2D or 3D control points.
 * Returns `nSamples` points uniformly sampled over `u in [0, 1]`.
 */
export function evalClampedUniformBSplineCurve(
  ctrlPts: number[][],
  degree: number,
  nSamples = 25
): number[][] {
  const nCp = ctrlPts.length;
  if (nCp === 0) return [];
  const dim = ctrlPts[0].length;
  if (nCp === 1) return [ctrlPts[0].slice()];

  const p = Math.max(1, Math.min(degree, nCp - 1));
  const ns = Math.max(2, nSamples);
  const knots = clampedUniformKnots(nCp, p);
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
  nSamples = 25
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
    curves.push(evalClampedUniformBSplineCurve(row, du, nSamples));
  }
  for (const iFixed of [0, nu - 1]) {
    const col: number[][] = new Array(nv);
    for (let j = 0; j < nv; j += 1) col[j] = at(iFixed, j);
    curves.push(evalClampedUniformBSplineCurve(col, dv, nSamples));
  }
  return curves;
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
