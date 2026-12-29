import { describe, expect, it } from "vitest";
import * as THREE from "three";
import { computeSelectionFrame } from "../viewport/selectionFrame";
import type { Vec3 } from "../api/types";

function makeGrid(nCp: [number, number, number], map?: (u: number, v: number, w: number) => Vec3): Vec3[] {
  const [nu, nv, nw] = nCp;
  const out: Vec3[] = [];
  for (let k = 0; k < nw; k += 1) {
    for (let j = 0; j < nv; j += 1) {
      for (let i = 0; i < nu; i += 1) {
        const u = nu > 1 ? i / (nu - 1) : 0;
        const v = nv > 1 ? j / (nv - 1) : 0;
        const w = nw > 1 ? k / (nw - 1) : 0;
        out.push(map ? map(u, v, w) : [u, v, w]);
      }
    }
  }
  return out;
}

describe("computeSelectionFrame (UI-6)", () => {
  it("locks e_u to the sheet normal on an x=const (v, w) face", () => {
    const nCp: [number, number, number] = [3, 3, 3];
    const coords = makeGrid(nCp);
    const idxs: number[] = [];
    for (let k = 0; k < 3; k += 1) {
      for (let j = 0; j < 3; j += 1) {
        idxs.push(1 + j * 3 + k * 9); // i = 0 face (x = 0)
      }
    }
    const [eu, ev, ew] = computeSelectionFrame(coords, nCp, idxs);
    expect(Math.abs(eu.dot(new THREE.Vector3(1, 0, 0)))).toBeCloseTo(1, 6);
    expect(Math.abs(ev.dot(new THREE.Vector3(0, 1, 0)))).toBeCloseTo(1, 6);
    expect(Math.abs(ew.dot(new THREE.Vector3(0, 0, 1)))).toBeCloseTo(1, 6);
    expect(eu.clone().cross(ev).dot(ew)).toBeGreaterThan(0);
  });

  it("locks e_v to the sheet normal on a tilted y=const (u, w) sheet", () => {
    const nCp: [number, number, number] = [3, 3, 3];
    const ang = Math.PI / 6;
    const c = Math.cos(ang);
    const s = Math.sin(ang);
    const coords = makeGrid(nCp, (u, v, w) => [u * c - v * s, u * s + v * c, w]);
    const idxs: number[] = [];
    for (let k = 0; k < 3; k += 1) {
      for (let i = 0; i < 3; i += 1) {
        idxs.push(i + 1 + 0 * 3 + k * 9); // j = 0 face
      }
    }
    const [eu, ev, ew] = computeSelectionFrame(coords, nCp, idxs);
    const expectedNormal = new THREE.Vector3(-s, c, 0);
    expect(Math.abs(ev.dot(expectedNormal))).toBeCloseTo(1, 6);
    expect(Math.abs(eu.dot(new THREE.Vector3(c, s, 0)))).toBeCloseTo(1, 6);
    expect(Math.abs(ew.dot(new THREE.Vector3(0, 0, 1)))).toBeCloseTo(1, 6);
    expect(eu.clone().cross(ev).dot(ew)).toBeGreaterThan(0);
  });

  it("locks the corresponding lattice axis on a rank-1 edge selection", () => {
    const nCp: [number, number, number] = [4, 3, 3];
    const coords = makeGrid(nCp, (u, v, w) => [u, v + 0.5 * w, w]);
    const idxs = [1, 1 + 12, 1 + 24]; // i=0, j=0, k=0..2
    const [eu, ev, ew] = computeSelectionFrame(coords, nCp, idxs);
    const expectedW = new THREE.Vector3(0, 0.5, 1).normalize();
    expect(Math.abs(ew.dot(expectedW))).toBeCloseTo(1, 6);
    expect(eu.clone().cross(ev).dot(ew)).toBeGreaterThan(0);
  });

  it("preserves axis signs relative to previousFrame", () => {
    const nCp: [number, number, number] = [3, 3, 3];
    const coords = makeGrid(nCp);
    const idxs = [1, 2, 4, 5];
    const prev: [THREE.Vector3, THREE.Vector3, THREE.Vector3] = [
      new THREE.Vector3(1, 0, 0),
      new THREE.Vector3(0, 1, 0),
      new THREE.Vector3(0, 0, 1)
    ];
    const [eu, ev, ew] = computeSelectionFrame(coords, nCp, idxs, prev);
    expect(eu.dot(prev[0])).toBeGreaterThan(0.99);
    expect(ev.dot(prev[1])).toBeGreaterThan(0.99);
    expect(ew.dot(prev[2])).toBeGreaterThan(0.99);
  });
});
