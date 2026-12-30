import * as THREE from "three";
import type { Vec3 } from "../api/types";

export type FrameAxes = [THREE.Vector3, THREE.Vector3, THREE.Vector3];

const RANK_SV_TOL = 1e-4;

/**
 * Exact symmetric 3x3 Jacobi eigendecomposition returning eigenvalues and unit eigenvectors
 * sorted in descending eigenvalue order.
 */
function eigenSymmetric3x3(m: number[]): { values: [number, number, number]; vectors: FrameAxes } {
  const a = m.slice();
  const v = [1, 0, 0, 0, 1, 0, 0, 0, 1];
  for (let iter = 0; iter < 32; iter += 1) {
    let p = 0;
    let q = 1;
    let maxOff = Math.abs(a[1]);
    if (Math.abs(a[2]) > maxOff) {
      p = 0;
      q = 2;
      maxOff = Math.abs(a[2]);
    }
    if (Math.abs(a[5]) > maxOff) {
      p = 1;
      q = 2;
      maxOff = Math.abs(a[5]);
    }
    if (maxOff <= 1e-18) break;
    const app = a[p * 3 + p];
    const aqq = a[q * 3 + q];
    const apq = a[p * 3 + q];
    const tau = (aqq - app) / (2 * apq);
    const t = tau >= 0 ? 1 / (tau + Math.sqrt(1 + tau * tau)) : -1 / (-tau + Math.sqrt(1 + tau * tau));
    const c = 1 / Math.sqrt(1 + t * t);
    const s = t * c;

    a[p * 3 + p] = app - t * apq;
    a[q * 3 + q] = aqq + t * apq;
    a[p * 3 + q] = 0;
    a[q * 3 + p] = 0;
    for (let r = 0; r < 3; r += 1) {
      if (r === p || r === q) continue;
      const arp = a[r * 3 + p];
      const arq = a[r * 3 + q];
      a[r * 3 + p] = c * arp - s * arq;
      a[p * 3 + r] = a[r * 3 + p];
      a[r * 3 + q] = s * arp + c * arq;
      a[q * 3 + r] = a[r * 3 + q];
    }
    for (let r = 0; r < 3; r += 1) {
      const vrp = v[r * 3 + p];
      const vrq = v[r * 3 + q];
      v[r * 3 + p] = c * vrp - s * vrq;
      v[r * 3 + q] = s * vrp + c * vrq;
    }
  }

  const order = [0, 1, 2].sort((i, j) => a[j * 3 + j] - a[i * 3 + i]);
  const values: [number, number, number] = [
    Math.max(0, a[order[0] * 3 + order[0]]),
    Math.max(0, a[order[1] * 3 + order[1]]),
    Math.max(0, a[order[2] * 3 + order[2]])
  ];
  const vectors: FrameAxes = [
    new THREE.Vector3(v[order[0]], v[3 + order[0]], v[6 + order[0]]).normalize(),
    new THREE.Vector3(v[order[1]], v[3 + order[1]], v[6 + order[1]]).normalize(),
    new THREE.Vector3(v[order[2]], v[3 + order[2]], v[6 + order[2]]).normalize()
  ];
  return { values, vectors };
}

function canonicalAxis(axis: number): THREE.Vector3 {
  if (axis === 0) return new THREE.Vector3(1, 0, 0);
  if (axis === 1) return new THREE.Vector3(0, 1, 0);
  return new THREE.Vector3(0, 0, 1);
}

function fallbackPerp(ref: THREE.Vector3): THREE.Vector3 {
  const cand = Math.abs(ref.y) < 0.9 ? new THREE.Vector3(0, 1, 0) : new THREE.Vector3(1, 0, 0);
  return cand.addScaledVector(ref, -cand.dot(ref)).normalize();
}

function alignSign(vec: THREE.Vector3, ref?: THREE.Vector3): THREE.Vector3 {
  if (ref && ref.lengthSq() > 1e-18 && vec.dot(ref) < 0) {
    vec.negate();
  }
  return vec;
}

function computeLatticeTangents(
  coords: Vec3[],
  nCp: [number, number, number],
  selectedIndices: number[]
): { tangents: FrameAxes; active: [boolean, boolean, boolean] } {
  const [nu, nv, nw] = nCp;
  const stride: [number, number, number] = [1, nu, nu * nv];
  const dims: [number, number, number] = [nu, nv, nw];
  const sums: FrameAxes = [new THREE.Vector3(), new THREE.Vector3(), new THREE.Vector3()];
  const minI: [number, number, number] = [Infinity, Infinity, Infinity];
  const maxI: [number, number, number] = [-Infinity, -Infinity, -Infinity];
  const idxs = selectedIndices.length > 0 ? selectedIndices : [1];

  for (const idx1 of idxs) {
    const idx0 = idx1 - 1;
    if (idx0 < 0 || idx0 >= coords.length || !coords[idx0]) continue;
    const ijk: [number, number, number] = [
      idx0 % nu,
      Math.floor(idx0 / nu) % nv,
      Math.floor(idx0 / (nu * nv))
    ];
    for (let d = 0; d < 3; d += 1) {
      if (ijk[d] < minI[d]) minI[d] = ijk[d];
      if (ijk[d] > maxI[d]) maxI[d] = ijk[d];
      if (dims[d] < 2) continue;
      const lo = ijk[d] > 0 ? idx0 - stride[d] : idx0;
      const hi = ijk[d] < dims[d] - 1 ? idx0 + stride[d] : idx0;
      const pLo = coords[lo];
      const pHi = coords[hi];
      if (!pLo || !pHi || lo === hi) continue;
      const scale = hi - lo === 2 * stride[d] ? 0.5 : 1.0;
      sums[d].x += (pHi[0] - pLo[0]) * scale;
      sums[d].y += (pHi[1] - pLo[1]) * scale;
      sums[d].z += (pHi[2] - pLo[2]) * scale;
    }
  }

  for (let d = 0; d < 3; d += 1) {
    if (sums[d].lengthSq() <= 1e-18) {
      const a0 = coords[0];
      const a1 = dims[d] >= 2 ? coords[stride[d]] : undefined;
      if (a0 && a1) {
        sums[d].set(a1[0] - a0[0], a1[1] - a0[1], a1[2] - a0[2]);
      }
    }
    if (sums[d].lengthSq() <= 1e-18) {
      sums[d].copy(canonicalAxis(d));
    } else {
      sums[d].normalize();
    }
  }

  const active: [boolean, boolean, boolean] = [
    Number.isFinite(minI[0]) && maxI[0] > minI[0],
    Number.isFinite(minI[1]) && maxI[1] > minI[1],
    Number.isFinite(minI[2]) && maxI[2] > minI[2]
  ];
  return { tangents: sums, active };
}

function mgsWithLocked(
  candidates: FrameAxes,
  locked: Array<number>,
  lockedVecs: Partial<Record<number, THREE.Vector3>>,
  priorityOrder: number[],
  signRefs: FrameAxes
): FrameAxes {
  const out: Array<THREE.Vector3 | null> = [null, null, null];
  const basis: THREE.Vector3[] = [];
  for (const ax of locked) {
    const v = lockedVecs[ax]!.clone().normalize();
    alignSign(v, signRefs[ax]);
    out[ax] = v;
    basis.push(v);
  }
  for (const ax of priorityOrder) {
    if (out[ax]) continue;
    const v = candidates[ax].clone();
    for (const b of basis) v.addScaledVector(b, -v.dot(b));
    if (v.lengthSq() <= 1e-14) {
      if (basis.length === 1) {
        v.copy(fallbackPerp(basis[0]));
      } else if (basis.length === 2) {
        v.crossVectors(basis[0], basis[1]).normalize();
      } else {
        v.copy(canonicalAxis(ax));
      }
    } else {
      v.normalize();
    }
    alignSign(v, signRefs[ax]);
    out[ax] = v;
    basis.push(v);
  }

  const e0 = out[0]!;
  const e1 = out[1]!;
  const e2 = out[2]!;
  const det = e0.clone().cross(e1).dot(e2);
  if (det < 0) {
    // Flip a non-locked axis if possible so locked normals / line directions keep sign continuity.
    const free = [2, 1, 0].find((ax) => !locked.includes(ax));
    const flipAx = free ?? 2;
    out[flipAx]!.negate();
  }
  return [e0, e1, e2];
}

/**
 * Compute a topology-preserving local orthonormal frame `[e_u, e_v, e_w]` over the selected
 * control points using central-difference lattice tangents and scale-relative SVD rank guards.
 *
 * - Rank 1 (collinear edge): locks the corresponding lattice axis to the line tangent.
 * - Rank 2 (coplanar sheet, e.g. x=const (v, w) face): locks the missing lattice axis to the
 *   plane normal, preserving whether it is `u`, `v`, or `w`.
 * - Rank 3 (3D block): runs active-axis-first modified Gram-Schmidt on local tangents.
 */
export function computeSelectionFrame(
  coords: Vec3[],
  nCp: [number, number, number],
  selectedIndices: number[],
  previousFrame?: FrameAxes | null
): FrameAxes {
  const { tangents, active } = computeLatticeTangents(coords, nCp, selectedIndices);
  const signRefs: FrameAxes = previousFrame
    ? [
        previousFrame[0].clone().normalize(),
        previousFrame[1].clone().normalize(),
        previousFrame[2].clone().normalize()
      ]
    : [tangents[0].clone(), tangents[1].clone(), tangents[2].clone()];

  const pts: THREE.Vector3[] = [];
  const mean = new THREE.Vector3();
  for (const idx1 of selectedIndices) {
    const p = coords[idx1 - 1];
    if (!p) continue;
    const v = new THREE.Vector3(p[0], p[1], p[2]);
    pts.push(v);
    mean.add(v);
  }
  if (pts.length <= 1) {
    return mgsWithLocked(tangents, [], {}, [0, 1, 2], signRefs);
  }
  mean.multiplyScalar(1 / pts.length);

  const cov = [0, 0, 0, 0, 0, 0, 0, 0, 0];
  for (const p of pts) {
    const dx = p.x - mean.x;
    const dy = p.y - mean.y;
    const dz = p.z - mean.z;
    cov[0] += dx * dx;
    cov[1] += dx * dy;
    cov[2] += dx * dz;
    cov[3] += dy * dx;
    cov[4] += dy * dy;
    cov[5] += dy * dz;
    cov[6] += dz * dx;
    cov[7] += dz * dy;
    cov[8] += dz * dz;
  }

  const { values, vectors } = eigenSymmetric3x3(cov);
  const lam0 = values[0];
  if (lam0 <= 1e-18) {
    return mgsWithLocked(tangents, [], {}, [0, 1, 2], signRefs);
  }
  const tolSq = RANK_SV_TOL * RANK_SV_TOL * lam0;
  const rank = values[2] > tolSq ? 3 : values[1] > tolSq ? 2 : 1;

  const activeAxes = [0, 1, 2].filter((d) => active[d]);
  const inactiveAxes = [0, 1, 2].filter((d) => !active[d]);
  const priority = [...activeAxes, ...inactiveAxes];

  if (rank === 1) {
    const lineAxis =
      activeAxes.length === 1
        ? activeAxes[0]
        : [0, 1, 2].reduce((best, d) =>
            Math.abs(tangents[d].dot(vectors[0])) > Math.abs(tangents[best].dot(vectors[0]))
              ? d
              : best
          );
    return mgsWithLocked(
      tangents,
      [lineAxis],
      { [lineAxis]: vectors[0] },
      priority,
      signRefs
    );
  }
  if (rank === 2) {
    const normalAxis =
      inactiveAxes.length === 1
        ? inactiveAxes[0]
        : [0, 1, 2].reduce((best, d) =>
            Math.abs(tangents[d].dot(vectors[2])) > Math.abs(tangents[best].dot(vectors[2]))
              ? d
              : best
          );
    return mgsWithLocked(
      tangents,
      [normalAxis],
      { [normalAxis]: vectors[2] },
      priority,
      signRefs
    );
  }
  return mgsWithLocked(tangents, [], {}, priority, signRefs);
}
