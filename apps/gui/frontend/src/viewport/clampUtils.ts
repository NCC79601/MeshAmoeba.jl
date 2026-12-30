import type { CpDofStatus } from "../api/types";

export interface ClampFaceSpec {
  axis: 0 | 1 | 2;
  side: 0 | 1; // 0 = lower (-), 1 = upper (+)
}

export function clampFaceLabel(axis: 0 | 1 | 2, side: 0 | 1): string {
  const letters = ["I", "J", "K"];
  return `${letters[axis]}${side === 0 ? "-" : "+"}`;
}

export function clampMaxLayersForAxis(nCpAxis: number): number {
  return Math.max(0, nCpAxis - 1);
}

/**
 * Compute per-CP 1-based status map marking clamped control-point layers as `"clamped"`.
 * Matches `apply_face_clamping_flat!` in Julia core (column-major i -> j -> k order).
 */
export function computeClampedCpStatusMap(
  nCp: [number, number, number],
  clampedFaces: Array<[number, number]>
): Record<number, CpDofStatus> {
  const [nu, nv, nw] = nCp;
  const [u0, u1] = clampedFaces[0] ?? [0, 0];
  const [v0, v1] = clampedFaces[1] ?? [0, 0];
  const [w0, w1] = clampedFaces[2] ?? [0, 0];
  const out: Record<number, CpDofStatus> = {};
  for (let k = 0; k < nw; k += 1) {
    for (let j = 0; j < nv; j += 1) {
      for (let i = 0; i < nu; i += 1) {
        if (
          i < u0 ||
          i >= nu - u1 ||
          j < v0 ||
          j >= nv - v1 ||
          k < w0 ||
          k >= nw - w1
        ) {
          const idx1 = 1 + i + nu * (j + nv * k);
          out[idx1] = "clamped";
        }
      }
    }
  }
  return out;
}

/**
 * Return 0-based CP indices belonging to the specified face and its clamped layer count
 * (always highlighting at least the boundary face layer 0 when layers === 0).
 */
export function clampedLayerCpIndices0(
  nCp: [number, number, number],
  face: ClampFaceSpec,
  layers: number
): number[] {
  const [nu, nv, nw] = nCp;
  const dims = [nu, nv, nw];
  const count = Math.max(1, Math.min(dims[face.axis], layers));
  const out: number[] = [];
  for (let k = 0; k < nw; k += 1) {
    for (let j = 0; j < nv; j += 1) {
      for (let i = 0; i < nu; i += 1) {
        const coord = face.axis === 0 ? i : face.axis === 1 ? j : k;
        const hit =
          face.side === 0 ? coord < count : coord >= dims[face.axis] - count;
        if (hit) out.push(i + nu * (j + nv * k));
      }
    }
  }
  return out;
}
