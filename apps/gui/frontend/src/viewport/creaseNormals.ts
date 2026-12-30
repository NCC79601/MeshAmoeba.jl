export const DEFAULT_CREASE_ANGLE_DEG = 35;

export interface CreaseSplitGeometry {
  positions: Float32Array;
  indices: Uint32Array;
  srcVertMap: Uint32Array;
}

/**
 * Copy updated unsplit zone vertex coordinates into a crease-split patch position buffer.
 */
export function syncCreaseSplitPositions(
  targetPositions: Float32Array,
  zoneCoords: Float32Array,
  srcVertMap: Uint32Array
): void {
  const n = srcVertMap.length;
  for (let i = 0; i < n; i += 1) {
    const s = srcVertMap[i] * 3;
    const d = i * 3;
    targetPositions[d] = zoneCoords[s];
    targetPositions[d + 1] = zoneCoords[s + 1];
    targetPositions[d + 2] = zoneCoords[s + 2];
  }
}

/**
 * Build a compact crease-split indexed triangle mesh for a single patch.
 *
 * Incident triangles at each vertex are grouped into smooth fans across manifold edges
 * whose face-normal dihedral angle is strictly less than `creaseAngleDeg`. Only vertices
 * straddling a sharp crease (or opposite winding / non-manifold edge) are duplicated,
 * preserving smooth curved shading while keeping sharp dihedral edges crisp.
 *
 * Degenerate zero-area triangles (`|cross|^2 <= 1e-24`) never fuse across edges or
 * produce `NaN` normals.
 */
export function buildCreaseSplitGeometry(
  zonePositions: Float32Array,
  subIdx: Uint32Array,
  creaseAngleDeg: number = DEFAULT_CREASE_ANGLE_DEG
): CreaseSplitGeometry {
  const nTris = Math.floor(subIdx.length / 3);
  const nZoneVerts = Math.floor(zonePositions.length / 3);
  if (nTris === 0 || nZoneVerts === 0) {
    return {
      positions: new Float32Array(0),
      indices: new Uint32Array(0),
      srcVertMap: new Uint32Array(0)
    };
  }

  const cosThresh = Math.cos((Math.max(0, Math.min(180, creaseAngleDeg)) * Math.PI) / 180);

  // Remap referenced zone vertices to dense local indices [0, nLocalVerts).
  const zoneToLocal = new Map<number, number>();
  const localToZone: number[] = [];
  const localIdx = new Uint32Array(nTris * 3);
  for (let i = 0; i < nTris * 3; i += 1) {
    const zv = subIdx[i];
    let lv = zoneToLocal.get(zv);
    if (lv === undefined) {
      lv = localToZone.length;
      zoneToLocal.set(zv, lv);
      localToZone.push(zv);
    }
    localIdx[i] = lv;
  }
  const nLocal = localToZone.length;

  // Compute unit face normals and validity flags (skip zero-area degenerate triangles).
  const fnx = new Float32Array(nTris);
  const fny = new Float32Array(nTris);
  const fnz = new Float32Array(nTris);
  const triValid = new Uint8Array(nTris);
  for (let t = 0; t < nTris; t += 1) {
    const z0 = subIdx[t * 3] * 3;
    const z1 = subIdx[t * 3 + 1] * 3;
    const z2 = subIdx[t * 3 + 2] * 3;
    const ux = zonePositions[z1] - zonePositions[z0];
    const uy = zonePositions[z1 + 1] - zonePositions[z0 + 1];
    const uz = zonePositions[z1 + 2] - zonePositions[z0 + 2];
    const vx = zonePositions[z2] - zonePositions[z0];
    const vy = zonePositions[z2 + 1] - zonePositions[z0 + 1];
    const vz = zonePositions[z2 + 2] - zonePositions[z0 + 2];
    const cx = uy * vz - uz * vy;
    const cy = uz * vx - ux * vz;
    const cz = ux * vy - uy * vx;
    const lenSq = cx * cx + cy * cy + cz * cz;
    if (lenSq > 1e-24 && Number.isFinite(lenSq)) {
      const invLen = 1 / Math.sqrt(lenSq);
      fnx[t] = cx * invLen;
      fny[t] = cy * invLen;
      fnz[t] = cz * invLen;
      triValid[t] = 1;
    }
  }

  // Build CSR incident-triangle lists per local vertex.
  const incCount = new Int32Array(nLocal);
  for (let i = 0; i < nTris * 3; i += 1) {
    incCount[localIdx[i]] += 1;
  }
  const incOffset = new Int32Array(nLocal + 1);
  for (let lv = 0; lv < nLocal; lv += 1) {
    incOffset[lv + 1] = incOffset[lv] + incCount[lv];
  }
  const incCursor = incOffset.slice();
  const incTris = new Int32Array(nTris * 3);
  const incCorner = new Uint8Array(nTris * 3);
  for (let t = 0; t < nTris; t += 1) {
    for (let c = 0; c < 3; c += 1) {
      const lv = localIdx[t * 3 + c];
      const pos = incCursor[lv];
      incTris[pos] = t;
      incCorner[pos] = c;
      incCursor[lv] = pos + 1;
    }
  }

  // Record manifold edge pairs with numeric keys (lo * nLocal + hi).
  // Non-manifold edges (3+ incident faces) store -2 so creases never bleed across them.
  const edgeFirst = new Map<number, number>();
  const edgeSecond = new Map<number, number>();
  const registerEdge = (a: number, b: number, t: number) => {
    const lo = a < b ? a : b;
    const hi = a < b ? b : a;
    const key = lo * nLocal + hi;
    const f = edgeFirst.get(key);
    if (f === undefined) {
      edgeFirst.set(key, t);
    } else if (f !== t) {
      const s = edgeSecond.get(key);
      if (s === undefined) {
        edgeSecond.set(key, t);
      } else if (s !== t) {
        edgeSecond.set(key, -2);
      }
    }
  };
  for (let t = 0; t < nTris; t += 1) {
    const a = localIdx[t * 3];
    const b = localIdx[t * 3 + 1];
    const c = localIdx[t * 3 + 2];
    registerEdge(a, b, t);
    registerEdge(b, c, t);
    registerEdge(c, a, t);
  }

  const getManifoldNeighbor = (lv: number, other: number, t: number): number => {
    const lo = lv < other ? lv : other;
    const hi = lv < other ? other : lv;
    const key = lo * nLocal + hi;
    const f = edgeFirst.get(key);
    const s = edgeSecond.get(key);
    if (f === undefined || s === undefined || s === -2) return -1;
    return f === t ? s : f;
  };

  // Flood-fill smooth fans per local vertex and emit compact split indices.
  const outIdx = new Uint32Array(nTris * 3);
  const srcVertList: number[] = [];
  const fanVisited = new Int32Array(nTris * 3);
  const stack: number[] = [];

  for (let lv = 0; lv < nLocal; lv += 1) {
    const start = incOffset[lv];
    const end = incOffset[lv + 1];
    const zv = localToZone[lv];
    for (let p = start; p < end; p += 1) {
      if (fanVisited[p]) continue;
      const outV = srcVertList.length;
      srcVertList.push(zv);
      fanVisited[p] = 1;
      stack.length = 0;
      stack.push(p);

      while (stack.length > 0) {
        const curPos = stack.pop() as number;
        const curT = incTris[curPos];
        const curC = incCorner[curPos];
        outIdx[curT * 3 + curC] = outV;
        if (!triValid[curT]) continue;

        const n1 = localIdx[curT * 3 + ((curC + 1) % 3)];
        const n2 = localIdx[curT * 3 + ((curC + 2) % 3)];
        for (const other of [n1, n2]) {
          const nbT = getManifoldNeighbor(lv, other, curT);
          if (nbT < 0 || !triValid[nbT]) continue;
          const dot = fnx[curT] * fnx[nbT] + fny[curT] * fny[nbT] + fnz[curT] * fnz[nbT];
          if (dot < cosThresh) continue;
          for (let q = start; q < end; q += 1) {
            if (!fanVisited[q] && incTris[q] === nbT) {
              fanVisited[q] = 1;
              stack.push(q);
              break;
            }
          }
        }
      }
    }
  }

  const srcVertMap = new Uint32Array(srcVertList);
  const positions = new Float32Array(srcVertMap.length * 3);
  syncCreaseSplitPositions(positions, zonePositions, srcVertMap);
  return { positions, indices: outIdx, srcVertMap };
}
