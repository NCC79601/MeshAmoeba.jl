import { describe, expect, it } from "vitest";
import { classifyAffineBoxVertices } from "../viewport/coverage";
import type { Vec3 } from "../api/types";

function unitBoxCPs(xMax = 1, yMax = 1, zMax = 1): Vec3[] {
  const out: Vec3[] = [];
  for (let k = 0; k < 2; k += 1) {
    for (let j = 0; j < 2; j += 1) {
      for (let i = 0; i < 2; i += 1) {
        out.push([i * xMax, j * yMax, k * zMax]);
      }
    }
  }
  return out;
}

describe("classifyAffineBoxVertices", () => {
  it("accepts corner vertices outside a clamped face and an unclamped face (anyClamped)", () => {
    const cps = unitBoxCPs(1, 1, 1);
    // Only +j is clamped.
    const clamped: Array<[number, number]> = [
      [0, 0],
      [0, 1],
      [0, 0]
    ];
    // v0: inside; v1: outside +j AND -k (valid cut); v2: outside -k only (invalid).
    const pos = new Float32Array([
      0.5, 0.5, 0.5,
      0.5, 1.2, -0.1,
      0.5, 0.5, -0.1
    ]);
    const bound = new Uint8Array([1, 1, 1]);
    const res = classifyAffineBoxVertices(cps, [2, 2, 2], clamped, pos, bound);
    expect(res).not.toBeNull();
    expect(Array.from(res!.status)).toEqual([1, 2, 3]);
    expect(res!.counts).toEqual({ inside: 1, outside_clamped: 1, outside_invalid: 1 });
    expect(res!.overflowFaces).toEqual(["-k"]);
  });

  it("treats exterior vertices of freeExteriorMask patches as valid status 2 without overflowFaces", () => {
    const cps = unitBoxCPs(1, 1, 1);
    const clamped: Array<[number, number]> = [
      [0, 0],
      [0, 0],
      [0, 0]
    ];
    // v0: inside; v1: outside +k on free-exterior patch (status 2); v2: outside +k on strict patch (status 3).
    const pos = new Float32Array([
      0.5, 0.5, 0.5,
      0.5, 0.5, 1.5,
      0.5, 0.5, 1.5
    ]);
    const bound = new Uint8Array([1, 1, 1]);
    const freeExt = new Uint8Array([0, 1, 0]);
    const res = classifyAffineBoxVertices(cps, [2, 2, 2], clamped, pos, bound, freeExt);
    expect(res).not.toBeNull();
    expect(Array.from(res!.status)).toEqual([1, 2, 3]);
    expect(res!.counts).toEqual({ inside: 1, outside_clamped: 1, outside_invalid: 1 });
    expect(res!.overflowFaces).toEqual(["+k"]);
  });
});
