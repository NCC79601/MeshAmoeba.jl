import { describe, expect, it } from "vitest";
import * as THREE from "three";
import {
  buildCreaseSplitGeometry,
  DEFAULT_CREASE_ANGLE_DEG,
  syncCreaseSplitPositions
} from "../viewport/creaseNormals";

describe("creaseNormals", () => {
  it("splits a unit cube into 24 corner vertices with exact axis-aligned face normals", () => {
    const pos = new Float32Array([
      0, 0, 0, // 0
      1, 0, 0, // 1
      1, 1, 0, // 2
      0, 1, 0, // 3
      0, 0, 1, // 4
      1, 0, 1, // 5
      1, 1, 1, // 6
      0, 1, 1 // 7
    ]);
    // 12 outward-wound triangles (6 faces x 2)
    const idx = new Uint32Array([
      // -Z
      0, 2, 1, 0, 3, 2,
      // +Z
      4, 5, 6, 4, 6, 7,
      // -Y
      0, 1, 5, 0, 5, 4,
      // +Y
      3, 6, 2, 3, 7, 6,
      // -X
      0, 4, 7, 0, 7, 3,
      // +X
      1, 2, 6, 1, 6, 5
    ]);
    const split = buildCreaseSplitGeometry(pos, idx, DEFAULT_CREASE_ANGLE_DEG);
    expect(split.srcVertMap.length).toBe(24);
    expect(split.indices.length).toBe(36);

    const geo = new THREE.BufferGeometry();
    geo.setAttribute("position", new THREE.BufferAttribute(split.positions, 3));
    geo.setIndex(new THREE.BufferAttribute(split.indices, 1));
    geo.computeVertexNormals();
    const nrm = geo.getAttribute("normal") as THREE.BufferAttribute;
    for (let i = 0; i < nrm.count; i += 1) {
      const nx = Math.abs(nrm.getX(i));
      const ny = Math.abs(nrm.getY(i));
      const nz = Math.abs(nrm.getZ(i));
      expect(nx + ny + nz).toBeCloseTo(1.0, 5);
      expect(Math.max(nx, ny, nz)).toBeCloseTo(1.0, 5);
    }
    geo.dispose();
  });

  it("keeps a smooth triangle fan (< creaseAngleDeg) unsplit", () => {
    const r = 1.0;
    const angles = [0, 0.25, 0.5, 0.75]; // ~14.3 deg steps, well below 35 deg
    const pts: number[] = [0, 0, 0.05];
    for (const a of angles) {
      pts.push(r * Math.cos(a), r * Math.sin(a), 0);
    }
    const pos = new Float32Array(pts);
    const idx = new Uint32Array([
      0, 1, 2,
      0, 2, 3,
      0, 3, 4
    ]);
    const split = buildCreaseSplitGeometry(pos, idx, 35);
    expect(split.srcVertMap.length).toBe(5);
    expect(split.indices.length).toBe(9);
  });

  it("guards degenerate zero-area triangles without NaN normals or crease bleed", () => {
    const pos = new Float32Array([
      0, 0, 0, // 0
      1, 0, 0, // 1
      0, 1, 0, // 2
      0, 0, 1, // 3
      0.5, 0, 0 // 4 (collinear with 0-1)
    ]);
    const idx = new Uint32Array([
      0, 1, 2, // +Z face
      0, 3, 1, // -Y face (90 deg crease along 0-1)
      0, 4, 1 // degenerate zero-area sliver
    ]);
    const split = buildCreaseSplitGeometry(pos, idx, 35);
    const geo = new THREE.BufferGeometry();
    geo.setAttribute("position", new THREE.BufferAttribute(split.positions, 3));
    geo.setIndex(new THREE.BufferAttribute(split.indices, 1));
    geo.computeVertexNormals();
    const nrm = geo.getAttribute("normal") as THREE.BufferAttribute;
    for (let i = 0; i < nrm.count; i += 1) {
      expect(Number.isFinite(nrm.getX(i))).toBe(true);
      expect(Number.isFinite(nrm.getY(i))).toBe(true);
      expect(Number.isFinite(nrm.getZ(i))).toBe(true);
    }
    // Vertices on the 90 deg crease must remain split between the two valid faces.
    expect(split.indices[0]).not.toBe(split.indices[3]);
    geo.dispose();
  });

  it("syncCreaseSplitPositions propagates updated zone coordinates accurately", () => {
    const base = new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]);
    const idx = new Uint32Array([0, 1, 2, 0, 3, 1]);
    const split = buildCreaseSplitGeometry(base, idx, 35);
    const deformed = new Float32Array([10, 0, 0, 11, 2, 0, 10, 3, 0, 10, 0, 5]);
    syncCreaseSplitPositions(split.positions, deformed, split.srcVertMap);
    for (let i = 0; i < split.srcVertMap.length; i += 1) {
      const zv = split.srcVertMap[i];
      expect(split.positions[i * 3]).toBeCloseTo(deformed[zv * 3], 6);
      expect(split.positions[i * 3 + 1]).toBeCloseTo(deformed[zv * 3 + 1], 6);
      expect(split.positions[i * 3 + 2]).toBeCloseTo(deformed[zv * 3 + 2], 6);
    }
  });
});
