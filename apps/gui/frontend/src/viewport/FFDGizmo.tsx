import { useEffect, useMemo, useRef } from "react";
import * as THREE from "three";
import { TransformControls } from "three/examples/jsm/controls/TransformControls.js";
import { Line2 } from "three/examples/jsm/lines/Line2.js";
import { LineGeometry } from "three/examples/jsm/lines/LineGeometry.js";
import { LineMaterial } from "three/examples/jsm/lines/LineMaterial.js";
import type {
  CpDofStatus,
  FFDBlockInfo,
  FFDInfo,
  FfdEditMode,
  GizmoTransformMode,
  ViewportContextTarget,
  Vec3
} from "../api/types";
import {
  evalClampedUniformBSplineCurve,
  meridionalFrameFromAxis,
  sample2DBlockBoundaryCurves,
  sample3DBlockBoundaryCurves,
  type MeridionalFrame
} from "./bsplineEval";

export interface TrackballLikeControls {
  enabled: boolean;
  enableRotate: boolean;
  target: THREE.Vector3;
}

export interface FFDGizmoProps {
  scene: THREE.Scene | null;
  camera: THREE.Camera | null;
  domElement: HTMLElement | null;
  orbitControls: TrackballLikeControls | null;
  ffd: FFDInfo | null;
  ffdBlocks?: FFDBlockInfo[];
  activeFfdBlockIndex?: number;
  cpCoords: Vec3[];
  liveBlockCpCoords?: number[][][];
  visible: boolean;
  soloActiveFfd?: boolean;
  showBsplineOutline?: boolean;
  gizmoActive: boolean;
  ffdEditMode: FfdEditMode;
  gizmoTransformMode?: GizmoTransformMode;
  selectionBoxMode?: "aabb" | "local";
  cylindricalFrame?: { origin: Vec3; axis: Vec3 } | null;
  meridionalSliceThetaDeg?: number;
  isCurvilinearParamSpace?: boolean;
  cpStatusMap?: Record<number, CpDofStatus>;
  selectedCpIndex: number | null;
  selectedCpIndices?: number[];
  onSelectCp?: (idx1Based: number) => void;
  onSelectCpIndices?: (idxs1Based: number[]) => void;
  onCpDelta?: (idx1Based: number, delta: Vec3) => void;
  onCpDragEnd?: (idx1Based: number, delta: Vec3) => void;
  onCpsBatchDelta?: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  onCpsBatchDragEnd?: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  onBaselineCpChange?: (idx1Based: number, pos: Vec3) => void;
  onBaselineCpsBatchChange?: (updates: { cp_index: number; position: Vec3 }[]) => void;
  onCp2dDragEnd?: (blockIndex: number, cpIndex: number, delta: [number, number]) => void;
  onCps2dBatchDragEnd?: (blockIndex: number, updates: Array<{ cp_index: number; delta: [number, number] }>) => void;
  onBaselineCp2dChange?: (blockIndex: number, cpIndex: number, pos: [number, number]) => void;
  onBaselineCp2dBatchChange?: (blockIndex: number, updates: Array<{ cp_index: number; position: [number, number] }>) => void;
  preRenderCallbacks?: Set<() => void>;
  layerEditMode?: "none" | "insert" | "delete";
  onInsertLayer?: (axis: number, spanIndex: number, t: number) => void;
  onDeleteLayer?: (axis: number, layerIndex: number) => void;
  onViewportContextMenu?: (target: ViewportContextTarget, clientX: number, clientY: number) => void;
  bezierSegToggleRequest?: { seq: number; axis: "u" | "v"; lineIdx: number; segIdx: number; straight: boolean } | null;
}

export interface BezierSegRef {
  axis: "u" | "v";
  lineIdx: number;
  segIdx: number;
}

export function bezierSegKey(seg: BezierSegRef): string {
  return `${seg.axis}:${seg.lineIdx}:${seg.segIdx}`;
}

function isBiCubicVBlock(nCp: number[], degrees: number[]): boolean {
  const nv = nCp[1] ?? 1;
  return (degrees[1] ?? 1) === 3 && nv >= 4 && (nv - 1) % 3 === 0;
}

function computeAutoStraightVSegs(coords: Vec3[], nu: number, nv: number): Set<string> {
  const out = new Set<string>();
  const nSegV = Math.floor((nv - 1) / 3);
  for (const col of [0, nu - 1]) {
    for (let s = 0; s < nSegV; s += 1) {
      const p0 = coords[s * 3 * nu + col];
      const p1 = coords[(s * 3 + 1) * nu + col];
      const p2 = coords[(s * 3 + 2) * nu + col];
      const p3 = coords[(s * 3 + 3) * nu + col];
      if (!p0 || !p1 || !p2 || !p3) continue;
      const chord = Math.hypot(p3[0] - p0[0], p3[1] - p0[1], p3[2] - p0[2]);
      const tol = Math.max(1e-5, chord * 1e-3);
      const d1 = Math.hypot(
        p1[0] - (p0[0] + (p3[0] - p0[0]) / 3),
        p1[1] - (p0[1] + (p3[1] - p0[1]) / 3),
        p1[2] - (p0[2] + (p3[2] - p0[2]) / 3)
      );
      const d2 = Math.hypot(
        p2[0] - (p0[0] + (2 * (p3[0] - p0[0])) / 3),
        p2[1] - (p0[1] + (2 * (p3[1] - p0[1])) / 3),
        p2[2] - (p0[2] + (2 * (p3[2] - p0[2])) / 3)
      );
      if (d1 <= tol && d2 <= tol) out.add(`v:${col}:${s}`);
    }
  }
  return out;
}

const CP_RADIUS_PX = 7.0;
const CP_SELECTED_RADIUS_PX = 9.0;
const HANDLE_RADIUS_PX = 5.5;
const OUTLINE_SAMPLES_3D = 17;

export function computeVisibleBezierHandles(
  nu: number,
  nv: number,
  activeIndices: number[],
  revealedSeg: BezierSegRef | null,
  options?: { biCubicV?: boolean; straightSegs?: Set<string> }
): Set<number> {
  const biCubicV = Boolean(options?.biCubicV);
  const straightSegs = options?.straightSegs;
  const vis = new Set<number>();
  const addUHandle = (row: number, i: number) => {
    if (row < 0 || row >= nv || i < 0 || i >= nu || i % 3 === 0) return;
    const segIdx = Math.floor(i / 3);
    if (straightSegs?.has(`u:${row}:${segIdx}`)) return;
    vis.add(row * nu + i + 1);
  };
  const addVHandle = (col: number, j: number) => {
    if (!biCubicV || col < 0 || col >= nu || j < 0 || j >= nv || j % 3 === 0) return;
    const segIdx = Math.floor(j / 3);
    if (straightSegs?.has(`v:${col}:${segIdx}`)) return;
    vis.add(j * nu + col + 1);
  };
  if (revealedSeg) {
    if (revealedSeg.axis === "u") {
      addUHandle(revealedSeg.lineIdx, revealedSeg.segIdx * 3 + 1);
      addUHandle(revealedSeg.lineIdx, revealedSeg.segIdx * 3 + 2);
    } else if (biCubicV) {
      addVHandle(revealedSeg.lineIdx, revealedSeg.segIdx * 3 + 1);
      addVHandle(revealedSeg.lineIdx, revealedSeg.segIdx * 3 + 2);
    }
  }
  for (const idx1 of activeIndices) {
    const idx0 = idx1 - 1;
    const row = Math.floor(idx0 / nu);
    const i = idx0 - row * nu;
    if (i % 3 === 0 && (!biCubicV || row % 3 === 0)) {
      addUHandle(row, i - 1);
      addUHandle(row, i + 1);
      if (biCubicV) {
        addVHandle(i, row - 1);
        addVHandle(i, row + 1);
      }
    } else if (i % 3 !== 0 && (!biCubicV || row % 3 === 0)) {
      addUHandle(row, i);
      const rem = i % 3;
      const oppI = rem === 1 ? i - 2 : i + 2;
      addUHandle(row, oppI);
    } else if (biCubicV && i % 3 === 0 && row % 3 !== 0) {
      addVHandle(i, row);
      const rem = row % 3;
      const oppJ = rem === 1 ? row - 2 : row + 2;
      addVHandle(i, oppJ);
    }
  }
  return vis;
}

function includeAdjacentBezierHandles(
  indices: number[],
  nu: number,
  nv: number,
  biCubicV = false
): number[] {
  const out = new Set<number>(indices);
  for (const idx1 of indices) {
    const idx0 = idx1 - 1;
    const row = Math.floor(idx0 / nu);
    const i = idx0 - row * nu;
    if (i % 3 === 0 && (!biCubicV || row % 3 === 0)) {
      if (row >= 0 && row < nv) {
        if (i - 1 >= 0) out.add(row * nu + i);
        if (i + 1 < nu) out.add(row * nu + i + 2);
      }
      if (biCubicV && i >= 0 && i < nu) {
        if (row - 1 >= 0) out.add((row - 1) * nu + i + 1);
        if (row + 1 < nv) out.add((row + 1) * nu + i + 1);
      }
    }
  }
  return Array.from(out);
}

// Keep straight-locked cubic segments collinear at exact 1/3 and 2/3 after endpoint moves,
// and keep hidden bi-cubic interior twist CPs smoothly blended from their patch boundaries.
function syncStraightAndTwistPoints(
  scratch: Vec3[],
  nu: number,
  nv: number,
  biCubicV: boolean,
  straightSegs: Set<string>,
  changed: Map<number, Vec3>
) {
  const setPt = (i0: number, p: Vec3) => {
    if (!scratch[i0]) return;
    scratch[i0][0] = p[0];
    scratch[i0][1] = p[1];
    scratch[i0][2] = p[2];
    changed.set(i0 + 1, [p[0], p[1], p[2]]);
  };
  for (const key of straightSegs) {
    const [ax, lineStr, segStr] = key.split(":");
    const lineIdx = parseInt(lineStr, 10);
    const segIdx = parseInt(segStr, 10);
    if (ax === "u") {
      const i0 = lineIdx * nu + segIdx * 3;
      const p0 = scratch[i0];
      const p3 = scratch[i0 + 3];
      if (!p0 || !p3) continue;
      setPt(i0 + 1, [
        p0[0] + (p3[0] - p0[0]) / 3,
        p0[1] + (p3[1] - p0[1]) / 3,
        p0[2] + (p3[2] - p0[2]) / 3
      ]);
      setPt(i0 + 2, [
        p0[0] + (2 * (p3[0] - p0[0])) / 3,
        p0[1] + (2 * (p3[1] - p0[1])) / 3,
        p0[2] + (2 * (p3[2] - p0[2])) / 3
      ]);
    } else if (biCubicV) {
      const j0 = segIdx * 3;
      const p0 = scratch[j0 * nu + lineIdx];
      const p3 = scratch[(j0 + 3) * nu + lineIdx];
      if (!p0 || !p3) continue;
      setPt((j0 + 1) * nu + lineIdx, [
        p0[0] + (p3[0] - p0[0]) / 3,
        p0[1] + (p3[1] - p0[1]) / 3,
        p0[2] + (p3[2] - p0[2]) / 3
      ]);
      setPt((j0 + 2) * nu + lineIdx, [
        p0[0] + (2 * (p3[0] - p0[0])) / 3,
        p0[1] + (2 * (p3[1] - p0[1])) / 3,
        p0[2] + (2 * (p3[2] - p0[2])) / 3
      ]);
    }
  }
  if (biCubicV) {
    const nSegU = Math.floor((nu - 1) / 3);
    const nSegV = Math.floor((nv - 1) / 3);
    for (let su = 0; su < nSegU; su += 1) {
      const u0 = su * 3;
      for (let sv = 0; sv < nSegV; sv += 1) {
        const v0 = sv * 3;
        const p00 = scratch[v0 * nu + u0];
        const p30 = scratch[v0 * nu + u0 + 3];
        const p03 = scratch[(v0 + 3) * nu + u0];
        const p33 = scratch[(v0 + 3) * nu + u0 + 3];
        if (!p00 || !p30 || !p03 || !p33) continue;
        for (const du of [1, 2]) {
          const s = du / 3;
          const pu0 = scratch[v0 * nu + u0 + du];
          const pu3 = scratch[(v0 + 3) * nu + u0 + du];
          if (!pu0 || !pu3) continue;
          for (const dv of [1, 2]) {
            const t = dv / 3;
            const p0v = scratch[(v0 + dv) * nu + u0];
            const p3v = scratch[(v0 + dv) * nu + u0 + 3];
            if (!p0v || !p3v) continue;
            // Transfinite Coons blend of the 4 cubic patch boundary curves.
            const outPt: Vec3 = [0, 0, 0];
            for (let c = 0; c < 3; c += 1) {
              const horiz = (1 - t) * pu0[c] + t * pu3[c];
              const vert = (1 - s) * p0v[c] + s * p3v[c];
              const bil =
                (1 - s) * (1 - t) * p00[c] +
                s * (1 - t) * p30[c] +
                (1 - s) * t * p03[c] +
                s * t * p33[c];
              outPt[c] = horiz + vert - bil;
            }
            setPt((v0 + dv) * nu + u0 + du, outPt);
          }
        }
      }
    }
  }
}

function writeCurveLines(lines: THREE.Line[], curves: number[][][]): void {
  for (let c = 0; c < lines.length; c += 1) {
    const line = lines[c];
    const curve = curves[c];
    if (!curve || curve.length < 2) {
      line.visible = false;
      continue;
    }
    const attr = line.geometry.getAttribute("position") as THREE.BufferAttribute;
    const arr = attr.array as Float32Array;
    const count = Math.min(curve.length, Math.floor(arr.length / 3));
    for (let s = 0; s < count; s += 1) {
      const p = curve[s];
      const off = s * 3;
      arr[off] = p[0] ?? 0;
      arr[off + 1] = p[1] ?? 0;
      arr[off + 2] = p[2] ?? 0;
    }
    line.geometry.setDrawRange(0, count);
    attr.needsUpdate = true;
    line.geometry.computeBoundingSphere();
    line.visible = true;
  }
}

/**
 * Pure helper computing updated positions for multi-selected control points under
 * a group translate, scale, or rotate delta around the selection centroid.
 */
export function applyGroupTransform(
  startPositions: Array<{ cp_index: number; position: Vec3 }>,
  startCentroid: Vec3,
  mode: GizmoTransformMode,
  deltaPos: Vec3,
  deltaQuat: [number, number, number, number],
  deltaScale: Vec3
): Array<{ cp_index: number; position: Vec3 }> {
  const q = new THREE.Quaternion(deltaQuat[0], deltaQuat[1], deltaQuat[2], deltaQuat[3]);
  const v = new THREE.Vector3();
  return startPositions.map(({ cp_index, position }) => {
    const rx = position[0] - startCentroid[0];
    const ry = position[1] - startCentroid[1];
    const rz = position[2] - startCentroid[2];
    if (mode === "translate") {
      return {
        cp_index,
        position: [position[0] + deltaPos[0], position[1] + deltaPos[1], position[2] + deltaPos[2]]
      };
    }
    if (mode === "scale") {
      const sx = Math.max(0.05, deltaScale[0]);
      const sy = Math.max(0.05, deltaScale[1]);
      const sz = Math.max(0.05, deltaScale[2]);
      return {
        cp_index,
        position: [
          startCentroid[0] + rx * sx,
          startCentroid[1] + ry * sy,
          startCentroid[2] + rz * sz
        ]
      };
    }
    v.set(rx, ry, rz).applyQuaternion(q);
    return {
      cp_index,
      position: [startCentroid[0] + v.x, startCentroid[1] + v.y, startCentroid[2] + v.z]
    };
  });
}

/**
 * Upgrade Three.js TransformControls rotate gizmo X/Y/Z half-torus arcs into full
 * 2*PI rings while explicitly preserving the outer view-aligned `E` ring and guarding
 * its orientation against top-down lookAt pole singularities.
 */
export function upgradeRotateRingsToFullCircles(helper: THREE.Object3D): number {
  const rotateGroups: THREE.Object3D[] = [];
  const collect = (obj: THREE.Object3D) => {
    const rec = obj as unknown as { gizmo?: { rotate?: THREE.Object3D } };
    if (rec.gizmo?.rotate) rotateGroups.push(rec.gizmo.rotate);
  };
  helper.traverse((obj) => {
    if ((obj as unknown as { isTransformControlsGizmo?: boolean }).isTransformControlsGizmo === true) {
      collect(obj);
    }
  });
  if (rotateGroups.length === 0) collect(helper);

  let upgraded = 0;
  for (const rGroup of rotateGroups) {
    for (const child of rGroup.children) {
      if (child.name !== "X" && child.name !== "Y" && child.name !== "Z") continue;
      const mesh = child as THREE.Mesh;
      if (!mesh.isMesh) continue;
      const fullGeo = new THREE.TorusGeometry(0.5, 0.009, 6, 64, Math.PI * 2);
      fullGeo.rotateY(Math.PI / 2);
      fullGeo.rotateX(Math.PI / 2);
      // Match Three.js TransformControls setupGizmo baked per-axis plane orientations.
      if (child.name === "Y") {
        fullGeo.rotateZ(-Math.PI / 2);
      } else if (child.name === "Z") {
        fullGeo.rotateY(Math.PI / 2);
      }
      if (mesh.geometry) mesh.geometry.dispose();
      mesh.geometry = fullGeo;
      upgraded += 1;
    }
    // Wrap updateMatrixWorld on the rotate group to guard the E ring's lookAt pole at +/-Y.
    const eMesh = rGroup.children.find((c) => c.name === "E");
    const rec = rGroup as unknown as {
      _ePoleGuarded?: boolean;
      parent?: { eye?: THREE.Vector3 };
    };
    if (eMesh && !rec._ePoleGuarded) {
      rec._ePoleGuarded = true;
      const origUpdate = rGroup.updateMatrixWorld.bind(rGroup);
      const safeLook = new THREE.Matrix4();
      const zeroV = new THREE.Vector3(0, 0, 0);
      const altUp = new THREE.Vector3(0, 0, 1);
      rGroup.updateMatrixWorld = (force?: boolean) => {
        origUpdate(force);
        const eye = (rGroup.parent as unknown as { eye?: THREE.Vector3 } | null)?.eye;
        if (eye && Math.abs(eye.y) > 0.992) {
          eMesh.quaternion.setFromRotationMatrix(safeLook.lookAt(eye, zeroV, altUp));
        }
      };
    }
  }
  return upgraded;
}

/**
 * Wrap `updateMatrixWorld` on TransformControls translate gizmo & picker groups so the
 * `XY` plane handle is dynamically shown when `shouldShow()` returns true (e.g. multi-CP
 * 2D selection or any 3D selection) and collapsed/hidden otherwise (e.g. single 2D CP).
 */
export function installXYPlaneVisibilityGuard(
  helper: THREE.Object3D,
  shouldShow: () => boolean
): number {
  const roots: THREE.Object3D[] = [];
  const collect = (obj: THREE.Object3D) => {
    const rec = obj as unknown as {
      gizmo?: { translate?: THREE.Object3D };
      picker?: { translate?: THREE.Object3D };
    };
    if (rec.gizmo?.translate) roots.push(rec.gizmo.translate);
    if (rec.picker?.translate) roots.push(rec.picker.translate);
  };
  helper.traverse((obj) => {
    if ((obj as unknown as { isTransformControlsGizmo?: boolean }).isTransformControlsGizmo === true) {
      collect(obj);
    }
  });
  if (roots.length === 0) collect(helper);

  let wrapped = 0;
  for (const grp of roots) {
    const rec = grp as unknown as { _xyVisGuarded?: boolean };
    if (rec._xyVisGuarded) continue;
    rec._xyVisGuarded = true;
    const origUpdate = grp.updateMatrixWorld.bind(grp);
    grp.updateMatrixWorld = (force?: boolean) => {
      if (!shouldShow()) {
        for (const child of grp.children) {
          if (child.name === "XY") {
            child.visible = false;
            child.scale.set(1e-10, 1e-10, 1e-10);
          }
        }
      }
      origUpdate(force);
    };
    wrapped += 1;
  }
  return wrapped;
}

/**
 * Exact 360-degree angular sweep helper for full-circle TransformControls rotate rings.
 * Uses `atan2((v0 x v1) . axisWorld, v0 . v1)` when viewing the ring plane obliquely,
 * and falls back to exact signed ring tangent `(p1 - p0) . (axisWorld x (pStart - center))`
 * when nearly edge-on, guaranteeing consistent drag direction on every side of the ring.
 */
export function computeFullCircleRotateAngle(
  axisWorld: THREE.Vector3,
  center: THREE.Vector3,
  camDir: THREE.Vector3,
  rayStart: THREE.Ray,
  rayCur: THREE.Ray,
  startHitWorld: THREE.Vector3
): number | null {
  const ax = axisWorld.clone().normalize();
  const cd = camDir.clone().normalize();
  if (Math.abs(ax.dot(cd)) > 0.2) {
    const plane = new THREE.Plane().setFromNormalAndCoplanarPoint(ax, center);
    const p0 = new THREE.Vector3();
    const p1 = new THREE.Vector3();
    if (!rayStart.intersectPlane(plane, p0) || !rayCur.intersectPlane(plane, p1)) return null;
    const v0 = p0.sub(center);
    const v1 = p1.sub(center);
    if (v0.lengthSq() < 1e-12 || v1.lengthSq() < 1e-12) return null;
    const cross = v0.clone().cross(v1);
    return Math.atan2(cross.dot(ax), v0.dot(v1));
  }
  const plane = new THREE.Plane().setFromNormalAndCoplanarPoint(cd, startHitWorld);
  const p0 = new THREE.Vector3();
  const p1 = new THREE.Vector3();
  if (!rayStart.intersectPlane(plane, p0) || !rayCur.intersectPlane(plane, p1)) return null;
  const rVec = startHitWorld.clone().sub(center);
  const radius = rVec.length();
  if (radius < 1e-6) return null;
  const tang = ax.clone().cross(rVec);
  if (tang.lengthSq() < 1e-12) return null;
  tang.normalize();
  return p1.sub(p0).dot(tang) / radius;
}

/**
 * Remove Three.js TransformControls reverse (-X, -Y, -Z) floating translate arrow
 * cones, picker cylinders, and the center `XYZ` octahedron while preserving positive
 * axis shafts/cones and (unless `removeXYPlane` is true) XY/YZ/XZ plane handles.
 */
export function pruneReverseTranslateHandles(helper: THREE.Object3D, removeXYPlane = false): number {
  const roots: THREE.Object3D[] = [];
  const collectTranslateGroups = (obj: THREE.Object3D) => {
    const rec = obj as unknown as {
      gizmo?: { translate?: THREE.Object3D };
      picker?: { translate?: THREE.Object3D };
    };
    if (rec.gizmo?.translate) roots.push(rec.gizmo.translate);
    if (rec.picker?.translate) roots.push(rec.picker.translate);
  };
  helper.traverse((obj) => {
    if ((obj as unknown as { isTransformControlsGizmo?: boolean }).isTransformControlsGizmo === true) {
      collectTranslateGroups(obj);
    }
  });
  if (roots.length === 0) collectTranslateGroups(helper);

  const center = new THREE.Vector3();
  let removed = 0;
  for (const group of roots) {
    for (const child of [...group.children]) {
      if (child.name === "XYZ" || (removeXYPlane && child.name === "XY")) {
        group.remove(child);
        const m = child as THREE.Mesh;
        if (m.isMesh && m.geometry) m.geometry.dispose();
        removed += 1;
        continue;
      }
      if (child.name !== "X" && child.name !== "Y" && child.name !== "Z") continue;
      if (!(child as THREE.Mesh).isMesh) continue;
      const mesh = child as THREE.Mesh;
      if (!mesh.geometry) continue;
      if (!mesh.geometry.boundingBox) mesh.geometry.computeBoundingBox();
      const box = mesh.geometry.boundingBox;
      if (!box) continue;
      box.getCenter(center);
      if (center.x < -0.1 || center.y < -0.1 || center.z < -0.1) {
        group.remove(mesh);
        mesh.geometry.dispose();
        removed += 1;
      }
    }
  }
  return removed;
}

function toVec3(arr: number[] | undefined): Vec3 {
  return [arr?.[0] ?? 0, arr?.[1] ?? 0, arr?.[2] ?? 0];
}

function toVec3List(arr: number[][] | undefined): Vec3[] {
  return (arr ?? []).map((p) => [p[0] ?? 0, p[1] ?? 0, p[2] ?? 0]);
}

function computeWorldPerPx(camera: THREE.Camera, point: THREE.Vector3, heightPx: number): number {
  const h = Math.max(1, heightPx);
  if ((camera as THREE.PerspectiveCamera).isPerspectiveCamera) {
    const pCam = camera as THREE.PerspectiveCamera;
    const dist = Math.max(1e-5, pCam.position.distanceTo(point));
    return (2 * dist * Math.tan(THREE.MathUtils.degToRad(pCam.fov) * 0.5)) / h;
  }
  const oCam = camera as THREE.OrthographicCamera;
  return (oCam.top - oCam.bottom) / (Math.max(1e-5, oCam.zoom) * h);
}

function orthonormalBasisFromAxis(axisRaw: Vec3): { ez: THREE.Vector3; e1: THREE.Vector3; e2: THREE.Vector3 } {
  const ez = new THREE.Vector3(axisRaw[0], axisRaw[1], axisRaw[2]);
  if (ez.lengthSq() < 1e-12) ez.set(0, 0, 1);
  else ez.normalize();
  // Match core orthonormal_frame convention exactly.
  const ref = Math.abs(ez.x) < 0.9 ? new THREE.Vector3(1, 0, 0) : new THREE.Vector3(0, 1, 0);
  const e1 = new THREE.Vector3().crossVectors(ref, ez).normalize();
  const e2 = new THREE.Vector3().crossVectors(ez, e1).normalize();
  return { ez, e1, e2 };
}

function cylindricalLocalFrame(
  point: THREE.Vector3,
  origin: THREE.Vector3,
  basis: { ez: THREE.Vector3; e1: THREE.Vector3; e2: THREE.Vector3 }
): { ez: THREE.Vector3; er: THREE.Vector3; et: THREE.Vector3; z: number; r: number; theta: number; quat: THREE.Quaternion } {
  const rel = point.clone().sub(origin);
  const z = rel.dot(basis.ez);
  const c1 = rel.dot(basis.e1);
  const c2 = rel.dot(basis.e2);
  const r = Math.hypot(c1, c2);
  const theta = r > 1e-9 ? Math.atan2(c2, c1) : 0;
  const er = basis.e1.clone().multiplyScalar(Math.cos(theta)).addScaledVector(basis.e2, Math.sin(theta)).normalize();
  const et = new THREE.Vector3().crossVectors(basis.ez, er).normalize();
  const m = new THREE.Matrix4().makeBasis(basis.ez, er, et);
  const quat = new THREE.Quaternion().setFromRotationMatrix(m);
  return { ez: basis.ez.clone(), er, et, z, r, theta, quat };
}

function cylToWorld(
  origin: THREE.Vector3,
  basis: { ez: THREE.Vector3; e1: THREE.Vector3; e2: THREE.Vector3 },
  z: number,
  r: number,
  theta: number
): THREE.Vector3 {
  const rr = Math.max(0, r);
  return origin
    .clone()
    .addScaledVector(basis.ez, z)
    .addScaledVector(basis.e1, rr * Math.cos(theta))
    .addScaledVector(basis.e2, rr * Math.sin(theta));
}

function makeTextSprite(text: string, colorHex: string): THREE.Sprite {
  const canvas = document.createElement("canvas");
  canvas.width = 64;
  canvas.height = 64;
  const ctx = canvas.getContext("2d");
  if (ctx) {
    ctx.clearRect(0, 0, 64, 64);
    ctx.font = "700 40px system-ui, -apple-system, sans-serif";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.lineWidth = 6;
    ctx.strokeStyle = "rgba(255,255,255,0.85)";
    ctx.strokeText(text, 32, 34);
    ctx.fillStyle = colorHex;
    ctx.fillText(text, 32, 34);
  }
  const tex = new THREE.CanvasTexture(canvas);
  const mat = new THREE.SpriteMaterial({ map: tex, transparent: true, depthTest: false });
  const sprite = new THREE.Sprite(mat);
  sprite.renderOrder = 22;
  sprite.userData = { disposeTexture: tex };
  return sprite;
}

function disposeGroupDeep(group: THREE.Group): void {
  const disposedGeos = new Set<THREE.BufferGeometry>();
  const disposedMats = new Set<THREE.Material>();
  const disposedTexs = new Set<THREE.Texture>();
  group.traverse((obj) => {
    const maybe = obj as {
      geometry?: THREE.BufferGeometry;
      material?: THREE.Material | THREE.Material[];
      userData?: { disposeTexture?: THREE.Texture };
    };
    if (maybe.geometry && !disposedGeos.has(maybe.geometry)) {
      disposedGeos.add(maybe.geometry);
      maybe.geometry.dispose();
    }
    if (maybe.userData?.disposeTexture && !disposedTexs.has(maybe.userData.disposeTexture)) {
      disposedTexs.add(maybe.userData.disposeTexture);
      maybe.userData.disposeTexture.dispose();
    }
    if (maybe.material) {
      const mats = Array.isArray(maybe.material) ? maybe.material : [maybe.material];
      for (const m of mats) {
        if (!disposedMats.has(m)) {
          disposedMats.add(m);
          m.dispose();
        }
      }
    }
  });
  group.clear();
}

function setArrowDepthOverlay(arrow: THREE.ArrowHelper): void {
  arrow.renderOrder = 21;
  arrow.traverse((child) => {
    const m = (child as { material?: THREE.Material | THREE.Material[] }).material;
    if (!m) return;
    const mats = Array.isArray(m) ? m : [m];
    for (const mat of mats) {
      mat.depthTest = false;
      mat.depthWrite = false;
    }
    child.renderOrder = 21;
  });
}

interface BoxBasis {
  origin: THREE.Vector3;
  axes: [THREE.Vector3, THREE.Vector3, THREE.Vector3];
  min: Vec3;
  max: Vec3;
}

function computeLocalAxes(coords: Vec3[], nCp: [number, number, number]): [THREE.Vector3, THREE.Vector3, THREE.Vector3] {
  const [nu, nv, nw] = nCp;
  const a0 = coords[0];
  const vx = nu >= 2 && coords[1] && a0
    ? new THREE.Vector3(coords[1][0] - a0[0], coords[1][1] - a0[1], coords[1][2] - a0[2])
    : new THREE.Vector3(1, 0, 0);
  const vy = nv >= 2 && coords[nu] && a0
    ? new THREE.Vector3(coords[nu][0] - a0[0], coords[nu][1] - a0[1], coords[nu][2] - a0[2])
    : new THREE.Vector3(0, 1, 0);
  const vz = nw >= 2 && coords[nu * nv] && a0
    ? new THREE.Vector3(coords[nu * nv][0] - a0[0], coords[nu * nv][1] - a0[1], coords[nu * nv][2] - a0[2])
    : new THREE.Vector3(0, 0, 1);

  if (vx.lengthSq() < 1e-12) vx.set(1, 0, 0);
  else vx.normalize();
  vy.addScaledVector(vx, -vy.dot(vx));
  if (vy.lengthSq() < 1e-12) {
    const ref = Math.abs(vx.y) < 0.9 ? new THREE.Vector3(0, 1, 0) : new THREE.Vector3(1, 0, 0);
    vy.crossVectors(ref, vx);
  }
  vy.normalize();
  vz.crossVectors(vx, vy).normalize();
  return [vx, vy, vz];
}

function computeSelectionBox(
  selectedCoords: THREE.Vector3[],
  mode: "aabb" | "local",
  allCoords: Vec3[],
  nCp: [number, number, number]
): BoxBasis {
  const axes: [THREE.Vector3, THREE.Vector3, THREE.Vector3] =
    mode === "local"
      ? computeLocalAxes(allCoords, nCp)
      : [new THREE.Vector3(1, 0, 0), new THREE.Vector3(0, 1, 0), new THREE.Vector3(0, 0, 1)];
  const origin = new THREE.Vector3(0, 0, 0);
  for (const p of selectedCoords) origin.add(p);
  if (selectedCoords.length > 0) origin.multiplyScalar(1 / selectedCoords.length);
  const min: Vec3 = [Infinity, Infinity, Infinity];
  const max: Vec3 = [-Infinity, -Infinity, -Infinity];
  const rel = new THREE.Vector3();
  for (const p of selectedCoords) {
    rel.copy(p).sub(origin);
    for (let a = 0; a < 3; a += 1) {
      const c = rel.dot(axes[a]);
      if (c < min[a]) min[a] = c;
      if (c > max[a]) max[a] = c;
    }
  }
  for (let a = 0; a < 3; a += 1) {
    if (!Number.isFinite(min[a])) {
      min[a] = 0;
      max[a] = 0;
    }
  }
  return { origin, axes, min, max };
}

function boxCornerWorld(b: BoxBasis, sx: number, sy: number, sz: number): THREE.Vector3 {
  const lx = sx < 0 ? b.min[0] : sx > 0 ? b.max[0] : (b.min[0] + b.max[0]) * 0.5;
  const ly = sy < 0 ? b.min[1] : sy > 0 ? b.max[1] : (b.min[1] + b.max[1]) * 0.5;
  const lz = sz < 0 ? b.min[2] : sz > 0 ? b.max[2] : (b.min[2] + b.max[2]) * 0.5;
  return b.origin
    .clone()
    .addScaledVector(b.axes[0], lx)
    .addScaledVector(b.axes[1], ly)
    .addScaledVector(b.axes[2], lz);
}

const BOX_EDGES: Array<[Vec3, Vec3]> = [
  [[-1, -1, -1], [1, -1, -1]], [[-1, 1, -1], [1, 1, -1]],
  [[-1, -1, 1], [1, -1, 1]], [[-1, 1, 1], [1, 1, 1]],
  [[-1, -1, -1], [-1, 1, -1]], [[1, -1, -1], [1, 1, -1]],
  [[-1, -1, 1], [-1, 1, 1]], [[1, -1, 1], [1, 1, 1]],
  [[-1, -1, -1], [-1, -1, 1]], [[1, -1, -1], [1, -1, 1]],
  [[-1, 1, -1], [-1, 1, 1]], [[1, 1, -1], [1, 1, 1]]
];

const SCALE_HANDLES: Vec3[] = [
  // 6 face centers
  [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1],
  // 8 corners
  [-1, -1, -1], [1, -1, -1], [-1, 1, -1], [1, 1, -1],
  [-1, -1, 1], [1, -1, 1], [-1, 1, 1], [1, 1, 1]
];

export function FFDGizmo({
  scene,
  camera,
  domElement,
  orbitControls,
  ffd,
  ffdBlocks,
  activeFfdBlockIndex = 1,
  cpCoords,
  liveBlockCpCoords,
  visible,
  soloActiveFfd = false,
  showBsplineOutline = true,
  gizmoActive,
  ffdEditMode,
  selectionBoxMode = "local",
  cylindricalFrame = null,
  meridionalSliceThetaDeg = 90,
  isCurvilinearParamSpace = false,
  cpStatusMap,
  selectedCpIndex,
  selectedCpIndices,
  onSelectCp,
  onSelectCpIndices,
  onCpDragEnd,
  onCpsBatchDragEnd,
  onBaselineCpChange,
  onBaselineCpsBatchChange,
  onCp2dDragEnd,
  onCps2dBatchDragEnd,
  onBaselineCp2dChange,
  onBaselineCp2dBatchChange,
  preRenderCallbacks,
  layerEditMode = "none",
  onInsertLayer,
  onDeleteLayer,
  onViewportContextMenu,
  bezierSegToggleRequest = null
}: FFDGizmoProps) {
  const meridionalFrame = useMemo<MeridionalFrame>(() => {
    const origin: Vec3 = cylindricalFrame?.origin ?? [0, 0, 0];
    const axis: Vec3 = cylindricalFrame?.axis ?? [0, 0, 1];
    return meridionalFrameFromAxis(origin, axis, meridionalSliceThetaDeg);
  }, [cylindricalFrame?.origin, cylindricalFrame?.axis, meridionalSliceThetaDeg]);

  const { activeBlock, activeBlockIdx1, activeIsPrimary, activeIs2d, activeBase2d, activeCurveType, secondaryBlocks } = useMemo(() => {
    const allBlocks = ffdBlocks ?? [];
    if (allBlocks.length === 0) {
      return {
        activeBlock: ffd,
        activeBlockIdx1: 1,
        activeIsPrimary: true,
        activeIs2d: false,
        activeBase2d: null as [number, number][] | null,
        activeCurveType: "bspline" as "bspline" | "bezier_hermite",
        secondaryBlocks: [] as FFDBlockInfo[]
      };
    }
    const chosen = allBlocks.find((b) => b.index === activeFfdBlockIndex) ?? null;
    if (!chosen) {
      return {
        activeBlock: null,
        activeBlockIdx1: 0,
        activeIsPrimary: false,
        activeIs2d: false,
        activeBase2d: null as [number, number][] | null,
        activeCurveType: "bspline" as "bspline" | "bezier_hermite",
        secondaryBlocks: allBlocks.filter((b) => b.dim === 3)
      };
    }
    if (chosen.dim === 2) {
      const base2d = chosen.cp_coords0.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
      const cur2d = chosen.cp_coords.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
      const activeInfo: FFDInfo = {
        name: chosen.name,
        kind: "box",
        n_cp: [chosen.n_cp[0] ?? 2, chosen.n_cp[1] ?? 2, 1],
        degrees: [chosen.degrees[0] ?? 1, chosen.degrees[1] ?? 1, 0],
        bmin: meridionalFrame.to3d(chosen.bmin[0] ?? 0, chosen.bmin[1] ?? 0),
        bmax: meridionalFrame.to3d(chosen.bmax[0] ?? 0, chosen.bmax[1] ?? 0),
        cp_coords0: base2d.map(([z, r]) => meridionalFrame.to3d(z, r)),
        cp_coords: cur2d.map(([z, r]) => meridionalFrame.to3d(z, r)),
        edges: chosen.edges
      };
      return {
        activeBlock: activeInfo,
        activeBlockIdx1: chosen.index,
        activeIsPrimary: false,
        activeIs2d: true,
        activeBase2d: base2d,
        activeCurveType: (chosen.curve_type === "bezier_hermite" ? "bezier_hermite" : "bspline") as "bspline" | "bezier_hermite",
        secondaryBlocks: ffdEditMode === "baseline" ? ([] as FFDBlockInfo[]) : allBlocks.filter((b) => b.dim === 3)
      };
    }
    const blocks3d = allBlocks.filter((b) => b.dim === 3);
    const activeInfo: FFDInfo = {
      name: chosen.name,
      kind: chosen.kind === "control_points" ? "control_points" : "box",
      n_cp: [chosen.n_cp[0] ?? 2, chosen.n_cp[1] ?? 2, chosen.n_cp[2] ?? 2],
      degrees: [chosen.degrees[0] ?? 1, chosen.degrees[1] ?? 1, chosen.degrees[2] ?? 1],
      bmin: toVec3(chosen.bmin),
      bmax: toVec3(chosen.bmax),
      cp_coords0: toVec3List(chosen.cp_coords0),
      cp_coords: toVec3List(chosen.cp_coords),
      edges: chosen.edges
    };
    return {
      activeBlock: activeInfo,
      activeBlockIdx1: chosen.index,
      activeIsPrimary: blocks3d.length > 0 && chosen.index === blocks3d[0].index,
      activeIs2d: false,
      activeBase2d: null as [number, number][] | null,
      activeCurveType: "bspline" as "bspline" | "bezier_hermite",
      secondaryBlocks: blocks3d.filter((b) => b.index !== chosen.index)
    };
  }, [ffd, ffdBlocks, activeFfdBlockIndex, meridionalFrame, ffdEditMode]);

  const activeLiveCoords = useMemo((): Vec3[] => {
    if (!activeBlock) return [];
    const fromBlock = activeBlockIdx1 >= 1 ? liveBlockCpCoords?.[activeBlockIdx1 - 1] : undefined;
    if (fromBlock && fromBlock.length === activeBlock.cp_coords0.length) {
      if (activeIs2d) {
        return fromBlock.map((p) => meridionalFrame.to3d(p[0] ?? 0, p[1] ?? 0));
      }
      return toVec3List(fromBlock);
    }
    if (activeIsPrimary && cpCoords.length === activeBlock.cp_coords0.length) return cpCoords;
    return activeBlock.cp_coords;
  }, [activeBlock, activeBlockIdx1, activeIsPrimary, activeIs2d, liveBlockCpCoords, cpCoords, meridionalFrame]);

  const groupRef = useRef<THREE.Group | null>(null);
  const linesRef = useRef<THREE.LineSegments | null>(null);
  const outlineLinesRef = useRef<THREE.Line[]>([]);
  const outlineMatRef = useRef<THREE.LineBasicMaterial | null>(null);
  const triadGroupRef = useRef<THREE.Group | null>(null);
  const selBoxGroupRef = useRef<THREE.Group | null>(null);
  const scaleHandleMeshesRef = useRef<THREE.Mesh[]>([]);
  const dragCoordsScratchRef = useRef<Vec3[]>([]);
  const spheresRef = useRef<THREE.Mesh[]>([]);
  const tcMoveRef = useRef<TransformControls | null>(null);
  const tcRotateRef = useRef<TransformControls | null>(null);
  const moveHelperRef = useRef<THREE.Object3D | null>(null);
  const rotHelperRef = useRef<THREE.Object3D | null>(null);
  const targetRef = useRef<THREE.Object3D | null>(null);
  const isDraggingRef = useRef<boolean>(false);
  const dragChangedRef = useRef<boolean>(false);

  const cpCoordsRef = useRef<Vec3[]>(activeLiveCoords);
  cpCoordsRef.current = activeLiveCoords;
  const gizmoActiveRef = useRef<boolean>(gizmoActive);
  gizmoActiveRef.current = gizmoActive;
  const editModeRef = useRef<FfdEditMode>(ffdEditMode);
  editModeRef.current = ffdEditMode;
  const boxModeRef = useRef<"aabb" | "local">(selectionBoxMode);
  boxModeRef.current = selectionBoxMode;
  const cylFrameRef = useRef(cylindricalFrame);
  cylFrameRef.current = cylindricalFrame;
  const isCurvRef = useRef(isCurvilinearParamSpace);
  isCurvRef.current = isCurvilinearParamSpace;
  const selectedRef = useRef<number | null>(selectedCpIndex);
  selectedRef.current = selectedCpIndex;
  const selectedMultiRef = useRef<number[]>(selectedCpIndices ?? []);
  selectedMultiRef.current = selectedCpIndices ?? [];
  const onSelectRef = useRef(onSelectCp);
  onSelectRef.current = onSelectCp;
  const onSelectMultiRef = useRef(onSelectCpIndices);
  onSelectMultiRef.current = onSelectCpIndices;
  const onDragEndRef = useRef(onCpDragEnd);
  onDragEndRef.current = onCpDragEnd;
  const onBatchDragEndRef = useRef(onCpsBatchDragEnd);
  onBatchDragEndRef.current = onCpsBatchDragEnd;
  const onBaselineRef = useRef(onBaselineCpChange);
  onBaselineRef.current = onBaselineCpChange;
  const onBaselineBatchRef = useRef(onBaselineCpsBatchChange);
  onBaselineBatchRef.current = onBaselineCpsBatchChange;
  const activeIs2dRef = useRef(activeIs2d);
  activeIs2dRef.current = activeIs2d;
  const showXYPlaneRef = useRef(!activeIs2d);
  const activeCurveTypeRef = useRef<"bspline" | "bezier_hermite">(activeCurveType);
  activeCurveTypeRef.current = activeCurveType;
  const rotDragCaptureRef = useRef<{
    axisWorld: THREE.Vector3;
    center: THREE.Vector3;
    camDir: THREE.Vector3;
    rayStart: THREE.Ray;
    startHitWorld: THREE.Vector3;
  } | null>(null);
  const currentPointerRayRef = useRef<THREE.Ray | null>(null);
  const hoveredCpRef = useRef<number | null>(null);
  const hoveredHandleRef = useRef<number | null>(null);
  const revealedBezierSegRef = useRef<BezierSegRef | null>(null);
  const hoveredBezierSegRef = useRef<BezierSegRef | null>(null);
  const hoverSegLineRef = useRef<Line2 | null>(null);
  const selectedSegLineRef = useRef<Line2 | null>(null);
  const layerPreviewGroupRef = useRef<THREE.Group | null>(null);
  const layerEditModeRef = useRef<"none" | "insert" | "delete">(layerEditMode);
  layerEditModeRef.current = layerEditMode;
  const onInsertLayerRef = useRef(onInsertLayer);
  onInsertLayerRef.current = onInsertLayer;
  const onDeleteLayerRef = useRef(onDeleteLayer);
  onDeleteLayerRef.current = onDeleteLayer;
  const onViewportContextMenuRef = useRef(onViewportContextMenu);
  onViewportContextMenuRef.current = onViewportContextMenu;
  const straightSegsRef = useRef<Set<string>>(new Set());
  const rightDownBezierRef = useRef<{ x: number; y: number; seg: BezierSegRef } | null>(null);
  const lastToggleSeqRef = useRef<number>(0);
  const preRenderCallbacksRef = useRef(preRenderCallbacks);
  preRenderCallbacksRef.current = preRenderCallbacks;
  const hoveredLayerRef = useRef<
    | { kind: "insert"; axis: number; spanIndex: number; t: number }
    | { kind: "delete"; axis: number; layerIndex: number }
    | null
  >(null);
  const emptyClickRef = useRef<{ x: number; y: number; active: boolean }>({
    x: 0,
    y: 0,
    active: false
  });
  const directDragPendingRef = useRef<{
    cpIndex: number;
    startClientX: number;
    startClientY: number;
    pointerId: number;
    plane: THREE.Plane;
    startWorld: THREE.Vector3;
    promoted: boolean;
  } | null>(null);
  const handleStemLinesRef = useRef<THREE.LineSegments | null>(null);
  const activeBlockIdx1Ref = useRef(activeBlockIdx1);
  activeBlockIdx1Ref.current = activeBlockIdx1;
  const activeBase2dRef = useRef(activeBase2d);
  activeBase2dRef.current = activeBase2d;
  const meridionalFrameRef = useRef(meridionalFrame);
  meridionalFrameRef.current = meridionalFrame;
  const onCp2dDragEndRef = useRef(onCp2dDragEnd);
  onCp2dDragEndRef.current = onCp2dDragEnd;
  const onCps2dBatchDragEndRef = useRef(onCps2dBatchDragEnd);
  onCps2dBatchDragEndRef.current = onCps2dBatchDragEnd;
  const onBaselineCp2dRef = useRef(onBaselineCp2dChange);
  onBaselineCp2dRef.current = onBaselineCp2dChange;
  const onBaselineCp2dBatchRef = useRef(onBaselineCp2dBatchChange);
  onBaselineCp2dBatchRef.current = onBaselineCp2dBatchChange;
  onBaselineBatchRef.current = onBaselineCpsBatchChange;
  const ffdRef = useRef<FFDInfo | null>(activeBlock);
  ffdRef.current = activeBlock;

  const dragStateRef = useRef<{
    kind: "single" | "group_move" | "group_rotate" | "scale_handle" | "direct_cp";
    editMode: FfdEditMode;
    prevOrbitEnabled?: boolean;
    prevOrbitEnableRotate?: boolean;
    centroid: THREE.Vector3;
    startTargetPos: THREE.Vector3;
    startTargetQuat: THREE.Quaternion;
    positions: Array<{ cp_index: number; position: Vec3 }>;
    latestUpdates: Array<{ cp_index: number; position: Vec3 }>;
    curvActive: boolean;
    curvOrigin?: THREE.Vector3;
    curvBasis?: { ez: THREE.Vector3; e1: THREE.Vector3; e2: THREE.Vector3 };
    curvStartCenter?: { z: number; r: number; theta: number; er: THREE.Vector3; et: THREE.Vector3 };
    curvStartPts?: Array<{ cp_index: number; z: number; r: number; theta: number }>;
    scaleBox?: BoxBasis;
    scaleDir?: Vec3;
    scalePivotLocal?: Vec3;
    scalePlane?: THREE.Plane;
    scaleStartWorld?: THREE.Vector3;
    scalePointerId?: number;
    directPlane?: THREE.Plane;
    directStartWorld?: THREE.Vector3;
    directPointerId?: number;
    coupledHandles?: Array<{ cp_index: number; position: Vec3 }>;
    oppHandleStart?: { cp_index: number; anchorIdx: number; len: number; ratio: number };
  } | null>(null);

  // Render non-active sibling/parent/child 3D blocks unless soloActiveFfd is enabled.
  useEffect(() => {
    if (!scene || !visible || soloActiveFfd || secondaryBlocks.length === 0) return;
    const refGroup = new THREE.Group();
    refGroup.name = "ffd_ref_blocks_group";
    const createdGeos: THREE.BufferGeometry[] = [];
    const createdMats: THREE.LineBasicMaterial[] = [];

    for (const blk of secondaryBlocks) {
      const liveBlk = liveBlockCpCoords?.[blk.index - 1];
      const coords =
        ffdEditMode === "baseline"
          ? blk.cp_coords0
          : liveBlk && liveBlk.length === blk.cp_coords0.length
            ? liveBlk
            : blk.cp_coords;
      const verts = new Float32Array(blk.edges.length * 6);
      for (let e = 0; e < blk.edges.length; e += 1) {
        const [i0, i1] = blk.edges[e];
        const p0 = coords[i0];
        const p1 = coords[i1];
        if (!p0 || !p1) continue;
        const off = e * 6;
        verts[off] = p0[0] ?? 0;
        verts[off + 1] = p0[1] ?? 0;
        verts[off + 2] = p0[2] ?? 0;
        verts[off + 3] = p1[0] ?? 0;
        verts[off + 4] = p1[1] ?? 0;
        verts[off + 5] = p1[2] ?? 0;
      }
      const geo = new THREE.BufferGeometry();
      geo.setAttribute("position", new THREE.BufferAttribute(verts, 3));
      const liveCurves = showBsplineOutline
        ? sample3DBlockBoundaryCurves(coords, blk.n_cp, blk.degrees, OUTLINE_SAMPLES_3D)
        : [];
      const mat = new THREE.LineBasicMaterial({
        color: ffdEditMode === "baseline" ? 0x0f766e : 0x475569,
        transparent: true,
        opacity: liveCurves.length > 0 ? 0.45 : 0.65,
        depthTest: true,
        depthWrite: false
      });
      createdGeos.push(geo);
      createdMats.push(mat);
      const refSegs = new THREE.LineSegments(geo, mat);
      refSegs.frustumCulled = false;
      refSegs.renderOrder = 12;
      refGroup.add(refSegs);

      if (liveCurves.length > 0) {
        const outlineMat = new THREE.LineBasicMaterial({
          color: ffdEditMode === "baseline" ? 0x0f766e : 0x0284c7,
          transparent: true,
          opacity: 0.72,
          depthTest: true,
          depthWrite: false
        });
        createdMats.push(outlineMat);
        for (const curve of liveCurves) {
          if (curve.length < 2) continue;
          const pts = curve.map((p) => new THREE.Vector3(p[0] ?? 0, p[1] ?? 0, p[2] ?? 0));
          const curveGeo = new THREE.BufferGeometry().setFromPoints(pts);
          createdGeos.push(curveGeo);
          const refOutline = new THREE.Line(curveGeo, outlineMat);
          refOutline.frustumCulled = false;
          refOutline.renderOrder = 12;
          refGroup.add(refOutline);
        }
      }
    }

    scene.add(refGroup);
    return () => {
      scene.remove(refGroup);
      for (const g of createdGeos) g.dispose();
      for (const m of createdMats) m.dispose();
    };
  }, [scene, visible, soloActiveFfd, showBsplineOutline, secondaryBlocks, ffdEditMode, liveBlockCpCoords]);

  // Build active lattice, CP spheres, (i,j,k) triad, selection box, and simultaneous Move+Rotate gizmos.
  useEffect(() => {
    if (!scene || !camera || !domElement || !activeBlock) return;

    const group = new THREE.Group();
    group.name = "ffd_lattice_group";
    scene.add(group);
    groupRef.current = group;

    const lineGeo = new THREE.BufferGeometry();
    const edgeVerts = new Float32Array(activeBlock.edges.length * 6);
    lineGeo.setAttribute("position", new THREE.BufferAttribute(edgeVerts, 3));
    const lineMat = new THREE.LineBasicMaterial({
      color: 0x475569,
      transparent: true,
      opacity: 0.65,
      depthTest: true,
      depthWrite: false
    });
    const lines = new THREE.LineSegments(lineGeo, lineMat);
    lines.frustumCulled = false;
    lines.renderOrder = 13;
    group.add(lines);
    linesRef.current = lines;

    const isBezier2d = activeIs2d && activeCurveType === "bezier_hermite";
    const nuBlock = activeBlock.n_cp[0] ?? 2;
    const nvBlockInit = activeBlock.n_cp[1] ?? 1;
    const biCubicV = isBezier2d && isBiCubicVBlock(activeBlock.n_cp, activeBlock.degrees);
    straightSegsRef.current = biCubicV
      ? computeAutoStraightVSegs(activeBlock.cp_coords0, nuBlock, nvBlockInit)
      : new Set();
    const outlineSamples = activeIs2d
      ? Math.max(64, (Math.max(nuBlock, nvBlockInit) - 1) * 16)
      : OUTLINE_SAMPLES_3D;
    const outlineMat = new THREE.LineBasicMaterial({
      color: 0x0284c7,
      transparent: true,
      opacity: 0.92,
      depthTest: true,
      depthWrite: false
    });
    const outlineLines: THREE.Line[] = [];
    const outlineGeos: THREE.BufferGeometry[] = [];
    for (let c = 0; c < 12; c += 1) {
      const geo = new THREE.BufferGeometry();
      geo.setAttribute("position", new THREE.BufferAttribute(new Float32Array(outlineSamples * 3), 3));
      geo.setDrawRange(0, 0);
      const line = new THREE.Line(geo, outlineMat);
      line.visible = false;
      line.frustumCulled = false;
      line.renderOrder = 13;
      line.userData = { outlineCurveIdx: c };
      line.raycast = () => undefined;
      group.add(line);
      outlineGeos.push(geo);
      outlineLines.push(line);
    }
    outlineLinesRef.current = outlineLines;
    outlineMatRef.current = outlineMat;

    let hoverSegLine: Line2 | null = null;
    let selectedSegLine: Line2 | null = null;
    if (isBezier2d) {
      const resW = Math.max(1, domElement.clientWidth || 1);
      const resH = Math.max(1, domElement.clientHeight || 1);
      const hGeo = new LineGeometry();
      hGeo.setPositions([0, 0, 0, 0, 0, 0]);
      const hMat = new LineMaterial({
        color: 0x38bdf8,
        linewidth: 4.5,
        transparent: true,
        opacity: 0.95,
        depthTest: true,
        depthWrite: false,
        resolution: new THREE.Vector2(resW, resH)
      });
      hoverSegLine = new Line2(hGeo, hMat);
      hoverSegLine.visible = false;
      hoverSegLine.frustumCulled = false;
      hoverSegLine.renderOrder = 14;
      hoverSegLine.raycast = () => undefined;
      group.add(hoverSegLine);

      const sGeo = new LineGeometry();
      sGeo.setPositions([0, 0, 0, 0, 0, 0]);
      const sMat = new LineMaterial({
        color: 0xf97316,
        linewidth: 5.0,
        transparent: true,
        opacity: 0.98,
        depthTest: true,
        depthWrite: false,
        resolution: new THREE.Vector2(resW, resH)
      });
      selectedSegLine = new Line2(sGeo, sMat);
      selectedSegLine.visible = false;
      selectedSegLine.frustumCulled = false;
      selectedSegLine.renderOrder = 15;
      selectedSegLine.raycast = () => undefined;
      group.add(selectedSegLine);
    }
    hoverSegLineRef.current = hoverSegLine;
    selectedSegLineRef.current = selectedSegLine;

    const sphereGeo = new THREE.SphereGeometry(1, 14, 12);
    const handleGeo = new THREE.OctahedronGeometry(0.95, 0);
    const spheres: THREE.Mesh[] = [];
    for (let i = 0; i < activeBlock.cp_coords0.length; i += 1) {
      const iInRow = i % nuBlock;
      const jRow = Math.floor(i / nuBlock);
      const isTwist = isBezier2d && biCubicV && iInRow % 3 !== 0 && jRow % 3 !== 0;
      const isHandle =
        isBezier2d && !isTwist && (iInRow % 3 !== 0 || (biCubicV && jRow % 3 !== 0));
      const mat = new THREE.MeshStandardMaterial({
        color: isHandle ? 0x38bdf8 : 0xfacc15,
        emissive: isHandle ? 0x0369a1 : 0x854d0e,
        emissiveIntensity: 0.3,
        roughness: 0.32,
        metalness: 0.12
      });
      const mesh = new THREE.Mesh(isHandle ? handleGeo : sphereGeo, mat);
      const p0 = activeBlock.cp_coords0[i];
      if (p0) mesh.position.set(p0[0], p0[1], p0[2]);
      mesh.scale.setScalar(1e-6);
      mesh.visible = !isHandle && !isTwist;
      mesh.renderOrder = 20;
      mesh.userData = { cpIndex1Based: i + 1, isBezierHandle: isHandle, isBezierTwist: isTwist };
      group.add(mesh);
      spheres.push(mesh);
    }
    spheresRef.current = spheres;

    const layerPreviewGroup = new THREE.Group();
    layerPreviewGroup.name = "ffd_layer_preview_group";
    group.add(layerPreviewGroup);
    layerPreviewGroupRef.current = layerPreviewGroup;

    let stemGeo: THREE.BufferGeometry | null = null;
    let stemMat: THREE.LineBasicMaterial | null = null;
    if (isBezier2d) {
      const nvBlock = activeBlock.n_cp[1] ?? 1;
      const stemPairs: number[] = [];
      for (let j = 0; j < nvBlock; j += 1) {
        if (biCubicV && j % 3 !== 0) continue;
        const rowOff = j * nuBlock;
        for (let i = 0; i < nuBlock; i += 3) {
          if (i + 1 < nuBlock) stemPairs.push(rowOff + i, rowOff + i + 1);
          if (i - 1 >= 0) stemPairs.push(rowOff + i, rowOff + i - 1);
        }
      }
      if (biCubicV) {
        for (let i = 0; i < nuBlock; i += 3) {
          for (let j = 0; j < nvBlock; j += 3) {
            if (j + 1 < nvBlock) stemPairs.push(j * nuBlock + i, (j + 1) * nuBlock + i);
            if (j - 1 >= 0) stemPairs.push(j * nuBlock + i, (j - 1) * nuBlock + i);
          }
        }
      }
      stemGeo = new THREE.BufferGeometry();
      stemGeo.setAttribute(
        "position",
        new THREE.BufferAttribute(new Float32Array(stemPairs.length * 3), 3)
      );
      stemMat = new THREE.LineBasicMaterial({
        color: 0x38bdf8,
        transparent: true,
        opacity: 0.85,
        depthTest: true,
        depthWrite: false
      });
      const stems = new THREE.LineSegments(stemGeo, stemMat);
      stems.renderOrder = 16;
      stems.frustumCulled = false;
      stems.raycast = () => undefined;
      stems.userData = { stemPairs };
      group.add(stems);
      handleStemLinesRef.current = stems;
    } else {
      handleStemLinesRef.current = null;
    }

    const triadGroup = new THREE.Group();
    triadGroup.name = "ffd_ijk_triad";
    group.add(triadGroup);
    triadGroupRef.current = triadGroup;

    // Cache triad arrows and canvas-texture sprites once per active block.
    const triadSpecs: Array<{ label: string; color: number; css: string }> = [
      { label: "i", color: 0xdc2626, css: "#dc2626" },
      { label: "j", color: 0x16a34a, css: "#16a34a" },
      { label: "k", color: 0x2563eb, css: "#2563eb" }
    ];
    const triadEntries = triadSpecs.map((spec) => {
      const arrow = new THREE.ArrowHelper(new THREE.Vector3(1, 0, 0), new THREE.Vector3(), 0.1, spec.color, 0.028, 0.014);
      setArrowDepthOverlay(arrow);
      const sprite = makeTextSprite(spec.label, spec.css);
      arrow.visible = false;
      sprite.visible = false;
      triadGroup.add(arrow, sprite);
      return { arrow, sprite };
    });

    const updateTriadFromCoords = (coords: Vec3[], curFfd: FFDInfo, show: boolean) => {
      const [nu, nv, nw] = curFfd.n_cp;
      const p0 = coords[0];
      if (!show || !p0) {
        for (const t of triadEntries) {
          t.arrow.visible = false;
          t.sprite.visible = false;
        }
        return;
      }
      const origin = new THREE.Vector3(p0[0], p0[1], p0[2]);
      const targets: Array<Vec3 | undefined> = [
        nu >= 2 ? coords[1] : undefined,
        nv >= 2 ? coords[nu] : undefined,
        nw >= 2 ? coords[nu * nv] : undefined
      ];
      const validLens = targets
        .map((tp) => (tp ? Math.hypot(tp[0] - p0[0], tp[1] - p0[1], tp[2] - p0[2]) : 0))
        .filter((l) => l > 1e-6);
      const arrowLen = validLens.length > 0 ? Math.min(...validLens) * 0.42 : 0.08;
      for (let a = 0; a < 3; a += 1) {
        const tp = targets[a];
        const entry = triadEntries[a];
        if (!tp) {
          entry.arrow.visible = false;
          entry.sprite.visible = false;
          continue;
        }
        const dv = new THREE.Vector3(tp[0] - p0[0], tp[1] - p0[1], tp[2] - p0[2]);
        if (dv.lengthSq() < 1e-12) {
          entry.arrow.visible = false;
          entry.sprite.visible = false;
          continue;
        }
        dv.normalize();
        entry.arrow.position.copy(origin);
        entry.arrow.setDirection(dv);
        entry.arrow.setLength(arrowLen, arrowLen * 0.28, arrowLen * 0.14);
        entry.arrow.visible = true;
        entry.sprite.position.copy(origin).addScaledVector(dv, arrowLen * 1.28);
        entry.sprite.scale.setScalar(arrowLen * 0.38);
        entry.sprite.visible = true;
      }
    };
    triadGroup.userData = { updateTriad: updateTriadFromCoords };

    const selBoxGroup = new THREE.Group();
    selBoxGroup.name = "ffd_selection_box";
    group.add(selBoxGroup);
    selBoxGroupRef.current = selBoxGroup;

    const target = new THREE.Object3D();
    scene.add(target);
    targetRef.current = target;

    const tcMove = new TransformControls(camera, domElement);
    tcMove.setSize(0.76);
    tcMove.setMode("translate");
    tcMove.enabled = false;
    const moveHelper = tcMove.getHelper();
    pruneReverseTranslateHandles(moveHelper, false);
    installXYPlaneVisibilityGuard(moveHelper, () => showXYPlaneRef.current);
    moveHelper.visible = false;
    scene.add(moveHelper);
    tcMoveRef.current = tcMove;
    moveHelperRef.current = moveHelper;

    const tcRotate = new TransformControls(camera, domElement);
    tcRotate.setSize(0.58);
    tcRotate.setMode("rotate");
    tcRotate.enabled = false;
    const rotHelper = tcRotate.getHelper();
    upgradeRotateRingsToFullCircles(rotHelper);
    rotHelper.visible = false;
    scene.add(rotHelper);
    tcRotateRef.current = tcRotate;
    rotHelperRef.current = rotHelper;

    const getLiveScratch = (f: FFDInfo): Vec3[] =>
      dragCoordsScratchRef.current.length === f.cp_coords0.length
        ? dragCoordsScratchRef.current
        : cpCoordsRef.current;

    const updateBezierSegmentOverlay = (
      line2: Line2 | null,
      seg: BezierSegRef | null,
      curFfd: FFDInfo,
      scratch: Vec3[]
    ) => {
      if (!line2) return;
      if (!seg || !activeIs2dRef.current || activeCurveTypeRef.current !== "bezier_hermite") {
        line2.visible = false;
        return;
      }
      const nu = curFfd.n_cp[0] ?? 4;
      const nv = curFfd.n_cp[1] ?? 1;
      const mf = meridionalFrameRef.current;
      const segPts2d: number[][] = [];
      if (seg.axis === "u") {
        const nSegs = Math.max(1, Math.floor((nu - 1) / 3));
        if (seg.lineIdx < 0 || seg.lineIdx >= nv || seg.segIdx < 0 || seg.segIdx >= nSegs) {
          line2.visible = false;
          return;
        }
        const base = seg.lineIdx * nu + seg.segIdx * 3;
        for (let k = 0; k < 4; k += 1) {
          const p = scratch[base + k];
          if (!p) {
            line2.visible = false;
            return;
          }
          const [z, r] = mf.project3d(p);
          segPts2d.push([z, r]);
        }
      } else {
        if (!biCubicV) {
          line2.visible = false;
          return;
        }
        const nSegsV = Math.max(1, Math.floor((nv - 1) / 3));
        if (seg.lineIdx < 0 || seg.lineIdx >= nu || seg.segIdx < 0 || seg.segIdx >= nSegsV) {
          line2.visible = false;
          return;
        }
        for (let k = 0; k < 4; k += 1) {
          const p = scratch[(seg.segIdx * 3 + k) * nu + seg.lineIdx];
          if (!p) {
            line2.visible = false;
            return;
          }
          const [z, r] = mf.project3d(p);
          segPts2d.push([z, r]);
        }
      }
      const sampled = evalClampedUniformBSplineCurve(segPts2d, 3, 33, "bspline");
      const flat: number[] = new Array(sampled.length * 3);
      for (let i = 0; i < sampled.length; i += 1) {
        const p3 = mf.to3d(sampled[i][0] ?? 0, sampled[i][1] ?? 0);
        flat[i * 3] = p3[0];
        flat[i * 3 + 1] = p3[1];
        flat[i * 3 + 2] = p3[2];
      }
      (line2.geometry as LineGeometry).setPositions(flat);
      line2.visible = true;
    };

    const refreshVisualsFromScratch = (curFfd: FFDInfo) => {
      const scratch = getLiveScratch(curFfd);
      for (let i = 0; i < spheres.length; i += 1) {
        const p = scratch[i];
        if (p) spheres[i].position.set(p[0], p[1], p[2]);
      }
      const posAttr = lineGeo.getAttribute("position") as THREE.BufferAttribute;
      const arr = posAttr.array as Float32Array;
      for (let e = 0; e < curFfd.edges.length; e += 1) {
        const [i0, i1] = curFfd.edges[e];
        const p0 = scratch[i0];
        const p1 = scratch[i1];
        if (!p0 || !p1) continue;
        const off = e * 6;
        arr[off] = p0[0];
        arr[off + 1] = p0[1];
        arr[off + 2] = p0[2];
        arr[off + 3] = p1[0];
        arr[off + 4] = p1[1];
        arr[off + 5] = p1[2];
      }
      posAttr.needsUpdate = true;
      lineGeo.computeBoundingSphere();
      if (outlineLines.length > 0 && outlineLines[0].visible) {
        if (activeIs2dRef.current) {
          const mf = meridionalFrameRef.current;
          const pts2d = scratch.map((p) => mf.project3d(p));
          const curves2d = sample2DBlockBoundaryCurves(
            pts2d,
            [curFfd.n_cp[0], curFfd.n_cp[1]],
            [curFfd.degrees[0], curFfd.degrees[1]],
            outlineSamples,
            activeCurveTypeRef.current
          );
          writeCurveLines(
            outlineLines,
            curves2d.map((c) => c.map(([z, r]) => mf.to3d(z, r)))
          );
        } else {
          writeCurveLines(
            outlineLines,
            sample3DBlockBoundaryCurves(scratch, curFfd.n_cp, curFfd.degrees, OUTLINE_SAMPLES_3D)
          );
        }
      }
      if (isBezier2d) {
        updateBezierSegmentOverlay(selectedSegLine, revealedBezierSegRef.current, curFfd, scratch);
        updateBezierSegmentOverlay(hoverSegLine, hoveredBezierSegRef.current, curFfd, scratch);
      }
      const stems = handleStemLinesRef.current;
      if (stems) {
        const pairs = (stems.userData.stemPairs as number[] | undefined) ?? [];
        const sAttr = stems.geometry.getAttribute("position") as THREE.BufferAttribute;
        const sArr = sAttr.array as Float32Array;
        let w = 0;
        for (let k = 0; k < pairs.length; k += 2) {
          const hIdx = pairs[k + 1];
          if (!spheres[hIdx]?.visible) continue;
          const pA = scratch[pairs[k]];
          const pB = scratch[hIdx];
          if (!pA || !pB) continue;
          sArr[w++] = pA[0];
          sArr[w++] = pA[1];
          sArr[w++] = pA[2];
          sArr[w++] = pB[0];
          sArr[w++] = pB[1];
          sArr[w++] = pB[2];
        }
        stems.geometry.setDrawRange(0, w / 3);
        sAttr.needsUpdate = true;
      }
      updateTriadFromCoords(scratch, curFfd, group.visible);
    };
    group.userData = {
      ...group.userData,
      updateBezierSegmentOverlay,
      refreshVisualsFromScratch,
      biCubicV
    };

    const commitUpdates = (editMode: FfdEditMode, curFfd: FFDInfo, updates: Array<{ cp_index: number; position: Vec3 }>) => {
      if (updates.length === 0) return;
      if (activeIs2dRef.current) {
        const mf = meridionalFrameRef.current;
        const bIdx = activeBlockIdx1Ref.current;
        const base2d = activeBase2dRef.current;
        const mapped = updates.map((u) => {
          const [z, r] = mf.project3d(u.position);
          return { cp_index: u.cp_index, position: [z, Math.max(0, r)] as [number, number] };
        });
        if (editMode === "baseline") {
          if (mapped.length === 1) {
            onBaselineCp2dRef.current?.(bIdx, mapped[0].cp_index, mapped[0].position);
          } else {
            onBaselineCp2dBatchRef.current?.(bIdx, mapped);
          }
        } else if (base2d) {
          const deltas = mapped
            .map((u) => {
              const b = base2d[u.cp_index - 1];
              if (!b) return null;
              return {
                cp_index: u.cp_index,
                delta: [u.position[0] - b[0], u.position[1] - b[1]] as [number, number]
              };
            })
            .filter((x): x is { cp_index: number; delta: [number, number] } => x !== null);
          if (deltas.length === 1) {
            onCp2dDragEndRef.current?.(bIdx, deltas[0].cp_index, deltas[0].delta);
          } else if (deltas.length > 0) {
            onCps2dBatchDragEndRef.current?.(bIdx, deltas);
          }
        }
        return;
      }
      if (updates.length === 1) {
        const u = updates[0];
        if (editMode === "baseline") {
          onBaselineRef.current?.(u.cp_index, u.position);
        } else {
          const base = curFfd.cp_coords0[u.cp_index - 1];
          if (base) {
            onDragEndRef.current?.(u.cp_index, [
              u.position[0] - base[0],
              u.position[1] - base[1],
              u.position[2] - base[2]
            ]);
          }
        }
        return;
      }
      if (editMode === "baseline") {
        onBaselineBatchRef.current?.(updates);
      } else {
        const deltaUpdates = updates
          .map((u) => {
            const base = curFfd.cp_coords0[u.cp_index - 1];
            if (!base) return null;
            return {
              cp_index: u.cp_index,
              delta: [u.position[0] - base[0], u.position[1] - base[1], u.position[2] - base[2]] as Vec3
            };
          })
          .filter((x): x is { cp_index: number; delta: Vec3 } => x !== null);
        if (deltaUpdates.length > 0) onBatchDragEndRef.current?.(deltaUpdates);
      }
    };
    group.userData = { ...group.userData, commitUpdates };

    const beginTcDrag = (kind: "move" | "rotate") => {
      const curFfd = ffdRef.current;
      if (!curFfd) return;
      isDraggingRef.current = true;
      dragChangedRef.current = false;
      const prevOrbitEnabled = orbitControls?.enabled;
      const prevOrbitEnableRotate = orbitControls?.enableRotate;
      if (orbitControls) {
        orbitControls.enabled = false;
        orbitControls.enableRotate = false;
      }
      // Disable the sibling gizmo while dragging this one.
      if (kind === "move") tcRotate.enabled = false;
      else tcMove.enabled = false;

      const scratch =
        dragCoordsScratchRef.current.length === curFfd.cp_coords0.length
          ? dragCoordsScratchRef.current
          : cpCoordsRef.current;
      const multi = selectedMultiRef.current.filter((idx1) => Boolean(scratch[idx1 - 1]));
      let activeIndices =
        multi.length > 1
          ? multi
          : selectedRef.current !== null && scratch[selectedRef.current - 1]
            ? [selectedRef.current]
            : [];
      if (activeIndices.length === 0) {
        dragStateRef.current = null;
        return;
      }
      // For multi-CP transforms on 2D bezier_hermite blocks, auto-include adjacent tangent handles.
      if (
        activeIs2dRef.current &&
        activeCurveTypeRef.current === "bezier_hermite" &&
        activeIndices.length > 1
      ) {
        activeIndices = includeAdjacentBezierHandles(
          activeIndices,
          curFfd.n_cp[0] ?? 4,
          curFfd.n_cp[1] ?? 1
        ).filter((idx1) => Boolean(scratch[idx1 - 1]));
      }
      const positions = activeIndices.map((idx1) => {
        const p = scratch[idx1 - 1];
        return { cp_index: idx1, position: [p[0], p[1], p[2]] as Vec3 };
      });
      const centroid = new THREE.Vector3();
      for (const item of positions) centroid.x += item.position[0];
      for (const item of positions) centroid.y += item.position[1];
      for (const item of positions) centroid.z += item.position[2];
      centroid.multiplyScalar(1 / positions.length);

      const useCurv = false;
      let curvOrigin: THREE.Vector3 | undefined;
      let curvBasis: { ez: THREE.Vector3; e1: THREE.Vector3; e2: THREE.Vector3 } | undefined;
      let curvStartCenter: { z: number; r: number; theta: number; er: THREE.Vector3; et: THREE.Vector3 } | undefined;
      let curvStartPts: Array<{ cp_index: number; z: number; r: number; theta: number }> | undefined;
      if (useCurv && cylFrameRef.current) {
        curvOrigin = new THREE.Vector3(...cylFrameRef.current.origin);
        curvBasis = orthonormalBasisFromAxis(cylFrameRef.current.axis);
        const cf = cylindricalLocalFrame(centroid, curvOrigin, curvBasis);
        curvStartCenter = { z: cf.z, r: cf.r, theta: cf.theta, er: cf.er, et: cf.et };
        curvStartPts = positions.map((u) => {
          const pf = cylindricalLocalFrame(new THREE.Vector3(...u.position), curvOrigin!, curvBasis!);
          return { cp_index: u.cp_index, z: pf.z, r: pf.r, theta: pf.theta };
        });
      }

      let coupledHandles: Array<{ cp_index: number; position: Vec3 }> | undefined;
      let oppHandleStart: { cp_index: number; anchorIdx: number; len: number; ratio: number } | undefined;
      if (
        activeIs2dRef.current &&
        activeCurveTypeRef.current === "bezier_hermite" &&
        positions.length === 1
      ) {
        const mf = meridionalFrameRef.current;
        const idx0 = positions[0].cp_index - 1;
        const nu = curFfd.n_cp[0] ?? 4;
        const rowBase = Math.floor(idx0 / nu) * nu;
        const iInRow = idx0 - rowBase;
        if (iInRow % 3 === 0) {
          coupledHandles = [];
          for (const off of [-1, 1]) {
            const ni = iInRow + off;
            if (ni >= 0 && ni < nu && scratch[rowBase + ni]) {
              const hp = scratch[rowBase + ni];
              coupledHandles.push({
                cp_index: rowBase + ni + 1,
                position: [hp[0], hp[1], hp[2]]
              });
            }
          }
        } else {
          const rem = iInRow % 3;
          const anchorI = rem === 1 ? iInRow - 1 : iInRow + 1;
          const oppI = rem === 1 ? iInRow - 2 : iInRow + 2;
          if (anchorI > 0 && anchorI < nu - 1 && oppI >= 0 && oppI < nu) {
            const aPos = scratch[rowBase + anchorI];
            const oPos = scratch[rowBase + oppI];
            const cPos = scratch[idx0];
            if (aPos && oPos && cPos) {
              const [az, ar] = mf.project3d(aPos);
              const [oz, or] = mf.project3d(oPos);
              const [cz, cr] = mf.project3d(cPos);
              const oppLen = Math.hypot(oz - az, or - ar);
              const curLen = Math.hypot(cz - az, cr - ar);
              // Derive proportional C^1 speed ratio from baseline control points when non-degenerate.
              const a0 = curFfd.cp_coords0[rowBase + anchorI];
              const o0 = curFfd.cp_coords0[rowBase + oppI];
              const c0 = curFfd.cp_coords0[idx0];
              let ratio = curLen > 1e-9 ? oppLen / curLen : 1.0;
              if (a0 && o0 && c0) {
                const [az0, ar0] = mf.project3d(a0);
                const [oz0, or0] = mf.project3d(o0);
                const [cz0, cr0] = mf.project3d(c0);
                const ol0 = Math.hypot(oz0 - az0, or0 - ar0);
                const cl0 = Math.hypot(cz0 - az0, cr0 - ar0);
                if (cl0 > 1e-9 && ol0 > 1e-9) ratio = ol0 / cl0;
              }
              oppHandleStart = {
                cp_index: rowBase + oppI + 1,
                anchorIdx: rowBase + anchorI,
                len: oppLen,
                ratio
              };
            }
          }
        }
      }

      dragStateRef.current = {
        kind: activeIndices.length === 1 ? "single" : kind === "move" ? "group_move" : "group_rotate",
        editMode: editModeRef.current,
        prevOrbitEnabled,
        prevOrbitEnableRotate,
        centroid,
        startTargetPos: target.position.clone(),
        startTargetQuat: target.quaternion.clone(),
        positions,
        latestUpdates: positions,
        curvActive: useCurv,
        curvOrigin,
        curvBasis,
        curvStartCenter,
        curvStartPts,
        coupledHandles,
        oppHandleStart
      };
    };

    const endTcDrag = () => {
      const ds = dragStateRef.current;
      dragStateRef.current = null;
      rotDragCaptureRef.current = null;
      isDraggingRef.current = false;
      if (orbitControls && ds) {
        if (ds.prevOrbitEnabled !== undefined) orbitControls.enabled = ds.prevOrbitEnabled;
        if (ds.prevOrbitEnableRotate !== undefined) {
          orbitControls.enableRotate = ds.prevOrbitEnableRotate;
        }
      }
      const curFfd = ffdRef.current;
      if (ds && curFfd && dragChangedRef.current) {
        dragChangedRef.current = false;
        commitUpdates(ds.editMode, curFfd, ds.latestUpdates);
      }
      target.scale.set(1, 1, 1);
      // Keep target locked at dragged coordinates in BOTH baseline and deform modes (zero snap-back!).
      const multi = selectedMultiRef.current;
      const srcCoords =
        dragCoordsScratchRef.current.length === (curFfd?.cp_coords0.length ?? 0)
          ? dragCoordsScratchRef.current
          : cpCoordsRef.current;
      const idxs =
        multi.length > 1 ? multi : selectedRef.current !== null ? [selectedRef.current] : [];
      if (idxs.length > 0) {
        const c = new THREE.Vector3();
        let n = 0;
        for (const i1 of idxs) {
          const p = srcCoords[i1 - 1];
          if (!p) continue;
          c.x += p[0];
          c.y += p[1];
          c.z += p[2];
          n += 1;
        }
        if (n > 0) {
          c.multiplyScalar(1 / n);
          target.position.copy(c);
          if (activeIs2dRef.current) {
            const mf = meridionalFrameRef.current;
            const mMat = new THREE.Matrix4().makeBasis(
              new THREE.Vector3(...mf.ez),
              new THREE.Vector3(...mf.er),
              new THREE.Vector3(...mf.normal)
            );
            target.quaternion.setFromRotationMatrix(mMat);
          } else {
            target.rotation.set(0, 0, 0);
          }
        }
      } else {
        target.rotation.set(0, 0, 0);
      }
      if (gizmoActiveRef.current && group.visible && idxs.length > 0) {
        tcMove.enabled = true;
        if (idxs.length > 1) {
          if (activeIs2dRef.current) {
            tcRotate.setSpace("local");
            tcRotate.showX = false;
            tcRotate.showY = false;
            tcRotate.showZ = true;
          } else {
            tcRotate.setSpace("world");
            tcRotate.showX = true;
            tcRotate.showY = true;
            tcRotate.showZ = true;
          }
          tcRotate.enabled = true;
        }
      }
    };

    const onObjectChange = () => {
      const ds = dragStateRef.current;
      const curFfd = ffdRef.current;
      if (!isDraggingRef.current || !ds || !curFfd) return;
      dragChangedRef.current = true;

      let updates: Array<{ cp_index: number; position: Vec3 }>;
      if (ds.kind === "group_rotate") {
        let dq = target.quaternion.clone().multiply(ds.startTargetQuat.clone().invert());
        const rCap = rotDragCaptureRef.current;
        const rCur = currentPointerRayRef.current;
        if (rCap && rCur) {
          const ang = computeFullCircleRotateAngle(
            rCap.axisWorld,
            rCap.center,
            rCap.camDir,
            rCap.rayStart,
            rCur,
            rCap.startHitWorld
          );
          if (ang !== null && Number.isFinite(ang)) {
            dq = new THREE.Quaternion().setFromAxisAngle(rCap.axisWorld, ang);
            target.quaternion.copy(dq).multiply(ds.startTargetQuat).normalize();
          }
        }
        updates = applyGroupTransform(
          ds.positions,
          [ds.centroid.x, ds.centroid.y, ds.centroid.z],
          "rotate",
          [0, 0, 0],
          [dq.x, dq.y, dq.z, dq.w],
          [1, 1, 1]
        );
        if (activeIs2dRef.current) {
          const mf = meridionalFrameRef.current;
          updates = updates.map((u) => {
            const [z, r] = mf.project3d(u.position);
            return { cp_index: u.cp_index, position: mf.to3d(z, Math.max(0, r)) };
          });
        }
      } else if (ds.curvActive && ds.curvOrigin && ds.curvBasis && ds.curvStartCenter && ds.curvStartPts) {
        const disp = target.position.clone().sub(ds.startTargetPos);
        const dz = disp.dot(ds.curvBasis.ez);
        const dr = disp.dot(ds.curvStartCenter.er);
        const dtArc = disp.dot(ds.curvStartCenter.et);
        const dTheta = ds.curvStartCenter.r > 1e-6 ? dtArc / ds.curvStartCenter.r : 0;
        // Keep target.quaternion fixed during active local-space drag to avoid plane spinning.
        updates = ds.curvStartPts.map((sp) => {
          const wp = cylToWorld(ds.curvOrigin!, ds.curvBasis!, sp.z + dz, sp.r + dr, sp.theta + dTheta);
          return { cp_index: sp.cp_index, position: [wp.x, wp.y, wp.z] };
        });
      } else {
        const deltaPos: Vec3 = [
          target.position.x - ds.startTargetPos.x,
          target.position.y - ds.startTargetPos.y,
          target.position.z - ds.startTargetPos.z
        ];
        if (activeIs2dRef.current) {
          const mf = meridionalFrameRef.current;
          const ezV = new THREE.Vector3(...mf.ez);
          const erV = new THREE.Vector3(...mf.er);
          const dV = new THREE.Vector3(deltaPos[0], deltaPos[1], deltaPos[2]);
          const dz = dV.dot(ezV);
          const dr = dV.dot(erV);
          updates = ds.positions.map((item) => {
            const [z0, r0] = mf.project3d(item.position);
            return { cp_index: item.cp_index, position: mf.to3d(z0 + dz, Math.max(0, r0 + dr)) };
          });
          // Illustrator-style C^1 coupling for single anchor/handle drags in 2D bezier_hermite mode.
          if (activeCurveTypeRef.current === "bezier_hermite" && ds.positions.length === 1) {
            if (ds.coupledHandles && ds.coupledHandles.length > 0) {
              for (const ch of ds.coupledHandles) {
                const [hz0, hr0] = mf.project3d(ch.position);
                updates.push({
                  cp_index: ch.cp_index,
                  position: mf.to3d(hz0 + dz, Math.max(0, hr0 + dr))
                });
              }
            } else if (ds.oppHandleStart && ds.oppHandleStart.len > 1e-9) {
              const baseItem = ds.positions[0];
              const [z0, r0] = mf.project3d(baseItem.position);
              const zNew = z0 + dz;
              const rNew = Math.max(0, r0 + dr);
              const aPos = dragCoordsScratchRef.current[ds.oppHandleStart.anchorIdx];
              if (aPos) {
                const [az, ar] = mf.project3d(aPos);
                const vx = zNew - az;
                const vy = rNew - ar;
                const vLen = Math.hypot(vx, vy);
                if (vLen > 1e-9) {
                  // Illustrator-style G^1 coupling: rotate opposite handle colinearly while keeping its length fixed.
                  const targetOppLen = ds.oppHandleStart.len;
                  const ozNew = az - (vx / vLen) * targetOppLen;
                  const orNew = Math.max(0, ar - (vy / vLen) * targetOppLen);
                  updates.push({
                    cp_index: ds.oppHandleStart.cp_index,
                    position: mf.to3d(ozNew, orNew)
                  });
                }
              }
            }
          }
        } else {
          updates = applyGroupTransform(
            ds.positions,
            [ds.centroid.x, ds.centroid.y, ds.centroid.z],
            "translate",
            deltaPos,
            [0, 0, 0, 1],
            [1, 1, 1]
          );
        }
      }
      ds.latestUpdates = updates;
      const scratch = dragCoordsScratchRef.current;
      for (const u of updates) {
        const i0 = u.cp_index - 1;
        if (scratch[i0]) {
          scratch[i0][0] = u.position[0];
          scratch[i0][1] = u.position[1];
          scratch[i0][2] = u.position[2];
        }
      }
      if (activeIs2dRef.current && activeCurveTypeRef.current === "bezier_hermite") {
        const extra = new Map<number, Vec3>();
        syncStraightAndTwistPoints(
          scratch,
          curFfd.n_cp[0] ?? 4,
          curFfd.n_cp[1] ?? 1,
          biCubicV,
          straightSegsRef.current,
          extra
        );
        if (extra.size > 0) {
          const merged = new Map<number, Vec3>();
          for (const u of updates) merged.set(u.cp_index, u.position);
          for (const [k, v] of extra) merged.set(k, v);
          ds.latestUpdates = Array.from(merged, ([cp_index, position]) => ({ cp_index, position }));
        }
      }
      // Strictly local 60 FPS preview — zero backend/WS calls until pointerup!
      refreshVisualsFromScratch(curFfd);
    };

    const onMoveDrag = (ev: { value: unknown }) => (ev.value ? beginTcDrag("move") : endTcDrag());
    const onRotDrag = (ev: { value: unknown }) => (ev.value ? beginTcDrag("rotate") : endTcDrag());
    tcMove.addEventListener("dragging-changed", onMoveDrag);
    tcRotate.addEventListener("dragging-changed", onRotDrag);
    tcMove.addEventListener("objectChange", onObjectChange);
    tcRotate.addEventListener("objectChange", onObjectChange);

    const raycaster = new THREE.Raycaster();
    const pointer = new THREE.Vector2();
    const toNdc = (ev: PointerEvent) => {
      const rect = domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
    };

      const computeBezierCoupling = (idx1: number) => {
        const curFfd = ffdRef.current;
        const scratch = curFfd ? getLiveScratch(curFfd) : cpCoordsRef.current;
        let coupledHandles: Array<{ cp_index: number; position: Vec3 }> | undefined;
        let oppHandleStart: { cp_index: number; anchorIdx: number; len: number; ratio: number } | undefined;
        if (activeIs2dRef.current && activeCurveTypeRef.current === "bezier_hermite" && curFfd) {
          const mf = meridionalFrameRef.current;
          const idx0 = idx1 - 1;
          const nu = curFfd.n_cp[0] ?? 4;
          const nv = curFfd.n_cp[1] ?? 1;
          const jRow = Math.floor(idx0 / nu);
          const rowBase = jRow * nu;
          const iInRow = idx0 - rowBase;
          const isAnchor = iInRow % 3 === 0 && (!biCubicV || jRow % 3 === 0);
          if (isAnchor) {
            coupledHandles = [];
            for (const off of [-1, 1]) {
              const ni = iInRow + off;
              if (ni >= 0 && ni < nu && scratch[rowBase + ni]) {
                const segIdx = Math.floor(ni / 3);
                if (straightSegsRef.current.has(`u:${jRow}:${segIdx}`)) continue;
                const hp = scratch[rowBase + ni];
                coupledHandles.push({
                  cp_index: rowBase + ni + 1,
                  position: [hp[0], hp[1], hp[2]]
                });
              }
            }
            if (biCubicV) {
              for (const off of [-1, 1]) {
                const nj = jRow + off;
                if (nj >= 0 && nj < nv && scratch[nj * nu + iInRow]) {
                  const segIdx = Math.floor(nj / 3);
                  if (straightSegsRef.current.has(`v:${iInRow}:${segIdx}`)) continue;
                  const hp = scratch[nj * nu + iInRow];
                  coupledHandles.push({
                    cp_index: nj * nu + iInRow + 1,
                    position: [hp[0], hp[1], hp[2]]
                  });
                }
              }
            }
          } else if (iInRow % 3 !== 0 && (!biCubicV || jRow % 3 === 0)) {
            const rem = iInRow % 3;
            const anchorI = rem === 1 ? iInRow - 1 : iInRow + 1;
            const oppI = rem === 1 ? iInRow - 2 : iInRow + 2;
            const oppSegIdx = Math.floor(oppI / 3);
            if (
              anchorI > 0 &&
              anchorI < nu - 1 &&
              oppI >= 0 &&
              oppI < nu &&
              !straightSegsRef.current.has(`u:${jRow}:${oppSegIdx}`)
            ) {
              const aPos = scratch[rowBase + anchorI];
              const oPos = scratch[rowBase + oppI];
              const cPos = scratch[idx0];
              if (aPos && oPos && cPos) {
                const [az, ar] = mf.project3d(aPos);
                const [oz, or] = mf.project3d(oPos);
                const [cz, cr] = mf.project3d(cPos);
                const oppLen = Math.hypot(oz - az, or - ar);
                const curLen = Math.hypot(cz - az, cr - ar);
                const a0 = curFfd.cp_coords0[rowBase + anchorI];
                const o0 = curFfd.cp_coords0[rowBase + oppI];
                const c0 = curFfd.cp_coords0[idx0];
                let ratio = curLen > 1e-9 ? oppLen / curLen : 1.0;
                if (a0 && o0 && c0) {
                  const [az0, ar0] = mf.project3d(a0);
                  const [oz0, or0] = mf.project3d(o0);
                  const [cz0, cr0] = mf.project3d(c0);
                  const ol0 = Math.hypot(oz0 - az0, or0 - ar0);
                  const cl0 = Math.hypot(cz0 - az0, cr0 - ar0);
                  if (cl0 > 1e-9 && ol0 > 1e-9) ratio = ol0 / cl0;
                }
                oppHandleStart = {
                  cp_index: rowBase + oppI + 1,
                  anchorIdx: rowBase + anchorI,
                  len: oppLen,
                  ratio
                };
              }
            }
          } else if (biCubicV && iInRow % 3 === 0 && jRow % 3 !== 0) {
            const rem = jRow % 3;
            const anchorJ = rem === 1 ? jRow - 1 : jRow + 1;
            const oppJ = rem === 1 ? jRow - 2 : jRow + 2;
            const oppSegIdx = Math.floor(oppJ / 3);
            if (
              anchorJ > 0 &&
              anchorJ < nv - 1 &&
              oppJ >= 0 &&
              oppJ < nv &&
              !straightSegsRef.current.has(`v:${iInRow}:${oppSegIdx}`)
            ) {
              const aPos = scratch[anchorJ * nu + iInRow];
              const oPos = scratch[oppJ * nu + iInRow];
              if (aPos && oPos) {
                const [az, ar] = mf.project3d(aPos);
                const [oz, or] = mf.project3d(oPos);
                const oppLen = Math.hypot(oz - az, or - ar);
                oppHandleStart = {
                  cp_index: oppJ * nu + iInRow + 1,
                  anchorIdx: anchorJ * nu + iInRow,
                  len: oppLen,
                  ratio: 1.0
                };
              }
            }
          }
        }
        return { coupledHandles, oppHandleStart };
      };

      const renderLayerPreview = (
        info:
          | { kind: "insert"; axis: number; spanIndex: number; t: number }
          | { kind: "delete"; axis: number; layerIndex: number }
          | null
      ) => {
        const curFfd = ffdRef.current;
        disposeGroupDeep(layerPreviewGroup);
        if (!info || !curFfd) return;
        const scratch = getLiveScratch(curFfd);
        const [nu, nv, nw] = curFfd.n_cp;
        const nwEff = activeIs2dRef.current ? 1 : nw;
        const idxOf = (i: number, j: number, k: number) => (k * nv + j) * nu + i;
        const lerpPt = (i0: number, j0: number, k0: number, i1: number, j1: number, k1: number, t: number): Vec3 => {
          const p0 = scratch[idxOf(i0, j0, k0)];
          const p1 = scratch[idxOf(i1, j1, k1)];
          if (!p0 || !p1) return [0, 0, 0];
          return [
            p0[0] + (p1[0] - p0[0]) * t,
            p0[1] + (p1[1] - p0[1]) * t,
            p0[2] + (p1[2] - p0[2]) * t
          ];
        };
        const verts: number[] = [];
        const addEdge = (a: Vec3, b: Vec3) => verts.push(a[0], a[1], a[2], b[0], b[1], b[2]);
        if (info.kind === "insert") {
          const { axis, spanIndex, t } = info;
          const s0 = spanIndex - 1;
          const s1 = spanIndex;
          const evalBezierSpan = (j: number, b: number, tt: number): Vec3 => {
            const base = s0 * 3;
            const p0 = scratch[idxOf(base, j, b)] ?? [0, 0, 0];
            const p1 = scratch[idxOf(base + 1, j, b)] ?? p0;
            const p2 = scratch[idxOf(base + 2, j, b)] ?? p0;
            const p3 = scratch[idxOf(base + 3, j, b)] ?? p0;
            const om = 1 - tt;
            const b0 = om * om * om;
            const b1 = 3 * om * om * tt;
            const b2 = 3 * om * tt * tt;
            const b3 = tt * tt * tt;
            return [
              b0 * p0[0] + b1 * p1[0] + b2 * p2[0] + b3 * p3[0],
              b0 * p0[1] + b1 * p1[1] + b2 * p2[1] + b3 * p3[1],
              b0 * p0[2] + b1 * p1[2] + b2 * p2[2] + b3 * p3[2]
            ];
          };
          const getPt = (a: number, b: number): Vec3 => {
            if (axis === 1) {
              if (isBezier2d) return evalBezierSpan(a, b, t);
              return lerpPt(s0, a, b, s1, a, b, t);
            }
            if (axis === 2) {
              if (biCubicV) {
                const baseJ = s0 * 3;
                const p0 = scratch[idxOf(a, baseJ, b)] ?? [0, 0, 0];
                const p1 = scratch[idxOf(a, baseJ + 1, b)] ?? p0;
                const p2 = scratch[idxOf(a, baseJ + 2, b)] ?? p0;
                const p3 = scratch[idxOf(a, baseJ + 3, b)] ?? p0;
                const om = 1 - t;
                const b0 = om * om * om;
                const b1 = 3 * om * om * t;
                const b2 = 3 * om * t * t;
                const b3 = t * t * t;
                return [
                  b0 * p0[0] + b1 * p1[0] + b2 * p2[0] + b3 * p3[0],
                  b0 * p0[1] + b1 * p1[1] + b2 * p2[1] + b3 * p3[1],
                  b0 * p0[2] + b1 * p1[2] + b2 * p2[2] + b3 * p3[2]
                ];
              }
              return lerpPt(a, s0, b, a, s1, b, t);
            }
            return lerpPt(a, b, s0, a, b, s1, t);
          };
          const na = axis === 1 ? nv : nu;
          const nb = axis === 3 ? nv : nwEff;
          for (let a = 0; a < na; a += 1) {
            for (let b = 0; b < nb; b += 1) {
              if (a + 1 < na) addEdge(getPt(a, b), getPt(a + 1, b));
              if (b + 1 < nb) addEdge(getPt(a, b), getPt(a, b + 1));
            }
          }
          const g = new THREE.BufferGeometry();
          g.setAttribute("position", new THREE.BufferAttribute(new Float32Array(verts), 3));
          const m = new THREE.LineBasicMaterial({ color: 0x06b6d4, depthTest: false, transparent: true, opacity: 0.95 });
          const segs = new THREE.LineSegments(g, m);
          segs.renderOrder = 32;
          segs.frustumCulled = false;
          layerPreviewGroup.add(segs);
        } else {
          const { axis, layerIndex } = info;
          const L = layerIndex - 1;
          const getPt = (a: number, b: number): Vec3 => {
            const p = axis === 1 ? scratch[idxOf(L, a, b)] : axis === 2 ? scratch[idxOf(a, L, b)] : scratch[idxOf(a, b, L)];
            return p ?? [0, 0, 0];
          };
          const na = axis === 1 ? nv : nu;
          const nb = axis === 3 ? nv : nwEff;
          for (let a = 0; a < na; a += 1) {
            for (let b = 0; b < nb; b += 1) {
              if (a + 1 < na) addEdge(getPt(a, b), getPt(a + 1, b));
              if (b + 1 < nb) addEdge(getPt(a, b), getPt(a, b + 1));
            }
          }
          const g = new THREE.BufferGeometry();
          g.setAttribute("position", new THREE.BufferAttribute(new Float32Array(verts), 3));
          const m = new THREE.LineBasicMaterial({ color: 0xef4444, depthTest: false, transparent: true, opacity: 0.95 });
          const segs = new THREE.LineSegments(g, m);
          segs.renderOrder = 32;
          segs.frustumCulled = false;
          layerPreviewGroup.add(segs);
          const sGeo = new THREE.SphereGeometry(1, 10, 8);
          const sMat = new THREE.MeshBasicMaterial({ color: 0xef4444, depthTest: false, transparent: true, opacity: 0.8 });
          const hPx = domElement.clientHeight || 1;
          for (let a = 0; a < na; a += 1) {
            for (let b = 0; b < nb; b += 1) {
              const p = getPt(a, b);
              const sm = new THREE.Mesh(sGeo, sMat);
              sm.position.set(p[0], p[1], p[2]);
              sm.scale.setScalar(Math.max(1e-6, CP_SELECTED_RADIUS_PX * 1.15 * computeWorldPerPx(camera, sm.position, hPx)));
              sm.renderOrder = 33;
              sm.frustumCulled = false;
              layerPreviewGroup.add(sm);
            }
          }
        }
      };

      const pick2dBezierCurveSegment = (
        clientX: number,
        clientY: number,
        curFfd: FFDInfo
      ): BezierSegRef | null => {
        if (!isBezier2d) return null;
        const rect = domElement.getBoundingClientRect();
        const px = clientX - rect.left;
        const py = clientY - rect.top;
        const nu = curFfd.n_cp[0] ?? 4;
        const nv = curFfd.n_cp[1] ?? 1;
        const nSegsU = Math.max(1, Math.floor((nu - 1) / 3));
        const nSegsV = Math.max(1, Math.floor((nv - 1) / 3));
        const pA = new THREE.Vector3();
        const pB = new THREE.Vector3();
        let bestDistPx = 8.0;
        let best: BezierSegRef | null = null;
        const maxCurveIdx = Math.min(biCubicV ? 4 : 2, outlineLines.length);
        for (let cIdx = 0; cIdx < maxCurveIdx; cIdx += 1) {
          const line = outlineLines[cIdx];
          if (!line.visible) continue;
          const attr = line.geometry.getAttribute("position") as THREE.BufferAttribute;
          const arr = attr.array as Float32Array;
          const count = Math.min(line.geometry.drawRange.count, Math.floor(arr.length / 3));
          if (count < 2) continue;
          const isU = cIdx < 2;
          const nSegs = isU ? nSegsU : nSegsV;
          for (let s = 0; s < count - 1; s += 1) {
            pA.set(arr[s * 3], arr[s * 3 + 1], arr[s * 3 + 2]).project(camera);
            pB.set(arr[(s + 1) * 3], arr[(s + 1) * 3 + 1], arr[(s + 1) * 3 + 2]).project(camera);
            if (pA.z < -1 || pA.z > 1 || pB.z < -1 || pB.z > 1) continue;
            const ax = (pA.x * 0.5 + 0.5) * rect.width;
            const ay = (-pA.y * 0.5 + 0.5) * rect.height;
            const bx = (pB.x * 0.5 + 0.5) * rect.width;
            const by = (-pB.y * 0.5 + 0.5) * rect.height;
            const abx = bx - ax;
            const aby = by - ay;
            const ab2 = abx * abx + aby * aby;
            const t = ab2 > 1e-6 ? Math.max(0, Math.min(1, ((px - ax) * abx + (py - ay) * aby) / ab2)) : 0;
            const dist = Math.hypot(px - (ax + abx * t), py - (ay + aby * t));
            if (dist <= bestDistPx) {
              bestDistPx = dist;
              const segIdx = Math.min(nSegs - 1, Math.floor(((s + t) / Math.max(1, count - 1)) * nSegs));
              if (isU) {
                best = { axis: "u", lineIdx: cIdx === 0 ? 0 : nv - 1, segIdx };
              } else {
                best = { axis: "v", lineIdx: cIdx === 2 ? 0 : nu - 1, segIdx };
              }
            }
          }
        }
        return best;
      };

      const pickNearestLatticeEdge = (clientX: number, clientY: number) => {
        const curFfd = ffdRef.current;
        if (!curFfd) return null;
        const scratch = getLiveScratch(curFfd);
        const rect = domElement.getBoundingClientRect();
        const px = clientX - rect.left;
        const py = clientY - rect.top;
        const [nu, nv] = curFfd.n_cp;
        const proj = new THREE.Vector3();
        const projB = new THREE.Vector3();
        let bestDist = 18;
        let best: { axis: number; spanIndex: number; t: number; layerA: number; layerB: number } | null = null;
        for (let e = 0; e < curFfd.edges.length; e += 1) {
          const [i0, i1] = curFfd.edges[e];
          const p0 = scratch[i0];
          const p1 = scratch[i1];
          if (!p0 || !p1) continue;
          proj.set(p0[0], p0[1], p0[2]).project(camera);
          projB.set(p1[0], p1[1], p1[2]).project(camera);
          const ax = (proj.x * 0.5 + 0.5) * rect.width;
          const ay = (-proj.y * 0.5 + 0.5) * rect.height;
          const bx = (projB.x * 0.5 + 0.5) * rect.width;
          const by = (-projB.y * 0.5 + 0.5) * rect.height;
          const abx = bx - ax;
          const aby = by - ay;
          const ab2 = abx * abx + aby * aby;
          if (ab2 < 1e-4) continue;
          const c0 = [i0 % nu, Math.floor(i0 / nu) % nv, Math.floor(i0 / (nu * nv))];
          const c1 = [i1 % nu, Math.floor(i1 / nu) % nv, Math.floor(i1 / (nu * nv))];
          const axIdx = c0[0] !== c1[0] ? 0 : c0[1] !== c1[1] ? 1 : 2;
          // In 2D bezier_hermite mode, curved spans are picked against evaluated outline polylines.
          if (isBezier2d && (axIdx === 0 || (biCubicV && axIdx === 1))) continue;
          const rawT = Math.max(0, Math.min(1, ((px - ax) * abx + (py - ay) * aby) / ab2));
          const dist = Math.hypot(px - (ax + abx * rawT), py - (ay + aby * rawT));
          if (dist < bestDist) {
            bestDist = dist;
            const lo = Math.min(c0[axIdx], c1[axIdx]);
            const hi = Math.max(c0[axIdx], c1[axIdx]);
            const tDir = c0[axIdx] < c1[axIdx] ? rawT : 1 - rawT;
            const spanIdx = lo + 1;
            const tSpan = Math.max(0.1, Math.min(0.9, tDir));
            best = { axis: axIdx + 1, spanIndex: spanIdx, t: tSpan, layerA: lo + 1, layerB: hi + 1 };
          }
        }
        if (isBezier2d) {
          const nSegsU = Math.max(1, Math.floor((nu - 1) / 3));
          const nSegsV = Math.max(1, Math.floor((nv - 1) / 3));
          const maxCurveIdx = Math.min(biCubicV ? 4 : 2, outlineLines.length);
          for (let cIdx = 0; cIdx < maxCurveIdx; cIdx += 1) {
            const line = outlineLines[cIdx];
            if (!line.visible) continue;
            const attr = line.geometry.getAttribute("position") as THREE.BufferAttribute;
            const count = line.geometry.drawRange.count || attr.count;
            const arr = attr.array as Float32Array;
            const isU = cIdx < 2;
            const nSegs = isU ? nSegsU : nSegsV;
            for (let s = 0; s < count - 1; s += 1) {
              proj.set(arr[s * 3], arr[s * 3 + 1], arr[s * 3 + 2]).project(camera);
              projB.set(arr[(s + 1) * 3], arr[(s + 1) * 3 + 1], arr[(s + 1) * 3 + 2]).project(camera);
              const ax = (proj.x * 0.5 + 0.5) * rect.width;
              const ay = (-proj.y * 0.5 + 0.5) * rect.height;
              const bx = (projB.x * 0.5 + 0.5) * rect.width;
              const by = (-projB.y * 0.5 + 0.5) * rect.height;
              const abx = bx - ax;
              const aby = by - ay;
              const ab2 = abx * abx + aby * aby;
              if (ab2 < 1e-4) continue;
              const tSub = Math.max(0, Math.min(1, ((px - ax) * abx + (py - ay) * aby) / ab2));
              const dist = Math.hypot(px - (ax + abx * tSub), py - (ay + aby * tSub));
              if (dist < bestDist) {
                bestDist = dist;
                const uFrac = (s + tSub) / Math.max(1, count - 1);
                const uScaled = uFrac * nSegs;
                const spanIdx = Math.min(nSegs, Math.floor(uScaled) + 1);
                const tSpan = Math.max(0.1, Math.min(0.9, uScaled - (spanIdx - 1)));
                const baseIdx = (spanIdx - 1) * 3;
                const layerA = tSpan < 0.5 ? baseIdx + 1 : baseIdx + 4;
                const layerB = tSpan < 0.5 ? baseIdx + 4 : baseIdx + 1;
                best = { axis: isU ? 1 : 2, spanIndex: spanIdx, t: tSpan, layerA, layerB };
              }
            }
          }
        }
        return best;
      };

      const isAxisDeletable = (axis: number): boolean => {
        const curFfd = ffdRef.current;
        if (!curFfd) return false;
        const n = curFfd.n_cp[axis - 1] ?? 1;
        if (isBezier2d && (axis === 1 || (biCubicV && axis === 2))) return n >= 7;
        return n >= 3;
      };

      const getNearestOpaqueSurfaceDistance = (): number => {
        const surfGrp = scene.getObjectByName("surface_group");
        if (!surfGrp) return Infinity;
        const opaqueMeshes: THREE.Mesh[] = [];
        surfGrp.traverse((obj) => {
          const m = obj as THREE.Mesh;
          if (!m.isMesh || !m.visible) return;
          const mat = m.material as THREE.Material & { opacity?: number };
          if (mat && mat.transparent && (mat.opacity ?? 1) < 0.8) return;
          opaqueMeshes.push(m);
        });
        if (opaqueMeshes.length === 0) return Infinity;
        const sh = raycaster.intersectObjects(opaqueMeshes, false);
        return sh.length > 0 ? sh[0].distance : Infinity;
      };

      const onPointerDown = (ev: PointerEvent) => {
        const curFfd = ffdRef.current;
        if (ev.button === 2 && group.visible && isBezier2d && curFfd) {
          const segHit = pick2dBezierCurveSegment(ev.clientX, ev.clientY, curFfd);
          rightDownBezierRef.current = segHit
            ? { x: ev.clientX, y: ev.clientY, seg: segHit }
            : null;
          return;
        }
        if (ev.button !== 0 || !group.visible) return;
        const scratch = curFfd ? getLiveScratch(curFfd) : cpCoordsRef.current;
        const lMode = layerEditModeRef.current;
        if (lMode === "insert" || lMode === "delete") {
          const hit = hoveredLayerRef.current;
          if (hit) {
            ev.stopImmediatePropagation();
            ev.preventDefault();
            if (hit.kind === "insert") onInsertLayerRef.current?.(hit.axis, hit.spanIndex, hit.t);
            else onDeleteLayerRef.current?.(hit.axis, hit.layerIndex);
          }
          return;
        }
        if (!gizmoActiveRef.current) return;
        // Capture exact 360-degree rotation reference when clicking a TransformControls rotate ring.
        if (tcRotate.enabled && tcRotate.axis !== null && !tcMove.dragging) {
          const axName = tcRotate.axis;
          if (axName === "X" || axName === "Y" || axName === "Z" || axName === "E") {
            toNdc(ev);
            currentPointerRayRef.current = raycaster.ray.clone();
            const camDir = new THREE.Vector3();
            camera.getWorldDirection(camDir);
            const axisWorld = new THREE.Vector3();
            if (axName === "E") {
              axisWorld.copy(camDir).negate().normalize();
            } else {
              if (axName === "X") axisWorld.set(1, 0, 0);
              else if (axName === "Y") axisWorld.set(0, 1, 0);
              else axisWorld.set(0, 0, 1);
              if (tcRotate.space === "local") axisWorld.applyQuaternion(target.quaternion);
              axisWorld.normalize();
            }
            const center = target.position.clone();
            const hitPlane =
              Math.abs(axisWorld.dot(camDir)) > 0.2
                ? new THREE.Plane().setFromNormalAndCoplanarPoint(axisWorld, center)
                : new THREE.Plane().setFromNormalAndCoplanarPoint(camDir, center);
            const hitWorld = new THREE.Vector3();
            if (raycaster.ray.intersectPlane(hitPlane, hitWorld)) {
              rotDragCaptureRef.current = {
                axisWorld,
                center,
                camDir,
                rayStart: raycaster.ray.clone(),
                startHitWorld: hitWorld
              };
            }
          }
        }
        // 1. Direct scale handles take priority when multi-CP box is shown.
        const handleMeshes = scaleHandleMeshesRef.current;
        if (handleMeshes.length > 0 && selectedMultiRef.current.length > 1) {
          toNdc(ev);
          const hHits = raycaster.intersectObjects(handleMeshes, false);
          if (hHits.length > 0 && curFfd) {
            ev.stopImmediatePropagation();
            ev.preventDefault();
            emptyClickRef.current.active = false;
            const dir = hHits[0].object.userData.scaleDir as Vec3;
            const b = hHits[0].object.userData.scaleBox as BoxBasis;
            const pivotLocal: Vec3 = [
              dir[0] !== 0 ? (dir[0] > 0 ? b.min[0] : b.max[0]) : (b.min[0] + b.max[0]) * 0.5,
              dir[1] !== 0 ? (dir[1] > 0 ? b.min[1] : b.max[1]) : (b.min[1] + b.max[1]) * 0.5,
              dir[2] !== 0 ? (dir[2] > 0 ? b.min[2] : b.max[2]) : (b.min[2] + b.max[2]) * 0.5
            ];
            const hitPt = hHits[0].point.clone();
            const camDir = new THREE.Vector3();
            camera.getWorldDirection(camDir);
            const plane = new THREE.Plane().setFromNormalAndCoplanarPoint(camDir, hitPt);
            let scaleIds = selectedMultiRef.current.filter((i1) => Boolean(scratch[i1 - 1]));
            if (activeIs2dRef.current && activeCurveTypeRef.current === "bezier_hermite") {
              scaleIds = includeAdjacentBezierHandles(
                scaleIds,
                curFfd.n_cp[0] ?? 4,
                curFfd.n_cp[1] ?? 1,
                biCubicV
              ).filter((i1) => Boolean(scratch[i1 - 1]));
            }
            const positions = scaleIds.map((i1) => ({
              cp_index: i1,
              position: [scratch[i1 - 1][0], scratch[i1 - 1][1], scratch[i1 - 1][2]] as Vec3
            }));
            isDraggingRef.current = true;
            dragChangedRef.current = false;
            const prevOrbitEnabled = orbitControls?.enabled;
            const prevOrbitEnableRotate = orbitControls?.enableRotate;
            if (orbitControls) {
              orbitControls.enabled = false;
              orbitControls.enableRotate = false;
            }
            tcMove.enabled = false;
            tcRotate.enabled = false;
            dragStateRef.current = {
              kind: "scale_handle",
              editMode: editModeRef.current,
              prevOrbitEnabled,
              prevOrbitEnableRotate,
              centroid: b.origin.clone(),
              startTargetPos: target.position.clone(),
              startTargetQuat: target.quaternion.clone(),
              positions,
              latestUpdates: positions,
              curvActive: false,
              scaleBox: b,
              scaleDir: dir,
              scalePivotLocal: pivotLocal,
              scalePlane: plane,
              scaleStartWorld: hitPt,
              scalePointerId: ev.pointerId
            };
            return;
          }
        }

        if (tcMove.dragging || tcMove.axis !== null || tcRotate.dragging || tcRotate.axis !== null) return;
        toNdc(ev);
        const visibleSpheres = spheres.filter((s) => s.visible);
        const rawHits = raycaster.intersectObjects(visibleSpheres, false);
        const opaqueDist = rawHits.length > 0 ? getNearestOpaqueSurfaceDistance() : Infinity;
        const hits = rawHits.filter((h) => h.distance <= opaqueDist + 1e-4);
        if (hits.length > 0) {
          emptyClickRef.current.active = false;
          const idx = hits[0].object.userData.cpIndex1Based as number;
          const isAdditive = ev.shiftKey || ev.metaKey || ev.ctrlKey;
          if (isAdditive && onSelectMultiRef.current) {
            const prev =
              selectedMultiRef.current.length > 0
                ? selectedMultiRef.current
                : selectedRef.current !== null
                  ? [selectedRef.current]
                  : [];
            const next = prev.includes(idx) ? prev.filter((x) => x !== idx) : [...prev, idx];
            onSelectMultiRef.current(next);
          } else {
            const isHandleClick = isBezier2d && Boolean(hits[0].object.userData.isBezierHandle);
            if (isBezier2d && !isHandleClick) {
              revealedBezierSegRef.current = null;
              if (selectedSegLine) selectedSegLine.visible = false;
            }
            if (!isHandleClick) {
              onSelectMultiRef.current?.([idx]);
              onSelectRef.current?.(idx);
            }
            // Enable direct pointer free-drag on this CP/handle sphere while keeping gizmo anchored.
            ev.stopImmediatePropagation();
            const hitPt = hits[0].point.clone();
            const normal = activeIs2dRef.current
              ? new THREE.Vector3(...meridionalFrameRef.current.normal)
              : camera.getWorldDirection(new THREE.Vector3());
            directDragPendingRef.current = {
              cpIndex: idx,
              startClientX: ev.clientX,
              startClientY: ev.clientY,
              pointerId: ev.pointerId,
              plane: new THREE.Plane().setFromNormalAndCoplanarPoint(normal, hitPt),
              startWorld: hitPt,
              promoted: false
            };
          }
          return;
        }
        // In 2D bezier_hermite mode, clicking a boundary curve segment (within 8 px) reveals its tangent handles
        // and clears any previously selected anchor gizmo.
        if (isBezier2d && curFfd) {
          const pickedSeg = pick2dBezierCurveSegment(ev.clientX, ev.clientY, curFfd);
          if (pickedSeg) {
            const nu = curFfd.n_cp[0] ?? 4;
            const nv = curFfd.n_cp[1] ?? 1;
            revealedBezierSegRef.current = pickedSeg;
            onSelectMultiRef.current?.([]);
            tcMove.detach();
            tcRotate.detach();
            moveHelper.visible = false;
            rotHelper.visible = false;
            tcMove.enabled = false;
            tcRotate.enabled = false;
            const visSet = computeVisibleBezierHandles(nu, nv, [], pickedSeg, {
              biCubicV,
              straightSegs: straightSegsRef.current
            });
            for (let i = 0; i < spheres.length; i += 1) {
              if (spheres[i].userData.isBezierTwist) spheres[i].visible = false;
              else if (spheres[i].userData.isBezierHandle) spheres[i].visible = visSet.has(i + 1);
            }
            updateBezierSegmentOverlay(selectedSegLine, pickedSeg, curFfd, scratch);
            refreshVisualsFromScratch(curFfd);
            emptyClickRef.current.active = false;
            return;
          }
        }
        if (!ev.shiftKey && !ev.metaKey && !ev.ctrlKey) {
          emptyClickRef.current = { x: ev.clientX, y: ev.clientY, active: true };
        }
      };

      const onWindowPointerMove = (ev: PointerEvent) => {
        if (rotDragCaptureRef.current) {
          toNdc(ev);
          currentPointerRayRef.current = raycaster.ray.clone();
        }
        const curFfd = ffdRef.current;
        const scratch = curFfd ? getLiveScratch(curFfd) : cpCoordsRef.current;
        const lMode = layerEditModeRef.current;
        if (lMode === "insert" || lMode === "delete") {
          if (!group.visible || !curFfd) return;
          if (lMode === "insert") {
            const hit = pickNearestLatticeEdge(ev.clientX, ev.clientY);
            if (hit) {
              hoveredLayerRef.current = { kind: "insert", axis: hit.axis, spanIndex: hit.spanIndex, t: hit.t };
              renderLayerPreview(hoveredLayerRef.current);
              domElement.style.cursor = "crosshair";
              domElement.dataset.ffdHoverCursor = "1";
            } else {
              hoveredLayerRef.current = null;
              renderLayerPreview(null);
              if (domElement.dataset.ffdHoverCursor === "1") {
                delete domElement.dataset.ffdHoverCursor;
                domElement.style.cursor = "";
              }
            }
          } else {
            const hit = pickNearestLatticeEdge(ev.clientX, ev.clientY);
            let delInfo: { kind: "delete"; axis: number; layerIndex: number } | null = null;
            if (hit && isAxisDeletable(hit.axis)) {
              delInfo = { kind: "delete", axis: hit.axis, layerIndex: hit.t < 0.5 ? hit.layerA : hit.layerB };
            } else {
              toNdc(ev);
              const cpH = raycaster.intersectObjects(spheres.filter((s) => s.visible), false);
              if (cpH.length > 0) {
                const idx0 = (cpH[0].object.userData.cpIndex1Based as number) - 1;
                const [nu, nv] = curFfd.n_cp;
                const coordsIdx = [idx0 % nu, Math.floor(idx0 / nu) % nv, Math.floor(idx0 / (nu * nv))];
                const delAxes = (activeIs2dRef.current ? [1, 2] : [1, 2, 3]).filter(isAxisDeletable);
                if (delAxes.length > 0) {
                  const ax = delAxes[0];
                  delInfo = { kind: "delete", axis: ax, layerIndex: coordsIdx[ax - 1] + 1 };
                }
              }
            }
            hoveredLayerRef.current = delInfo;
            renderLayerPreview(delInfo);
            if (delInfo) {
              domElement.style.cursor = "pointer";
              domElement.dataset.ffdHoverCursor = "1";
            } else if (domElement.dataset.ffdHoverCursor === "1") {
              delete domElement.dataset.ffdHoverCursor;
              domElement.style.cursor = "";
            }
          }
          return;
        }
        // Check pending direct CP drag promotion.
        const pend = directDragPendingRef.current;
        if (pend && !pend.promoted && curFfd && ev.pointerId === pend.pointerId) {
          if (Math.hypot(ev.clientX - pend.startClientX, ev.clientY - pend.startClientY) >= 4) {
            pend.promoted = true;
            const p0 = scratch[pend.cpIndex - 1];
            if (p0) {
              const positions = [{ cp_index: pend.cpIndex, position: [p0[0], p0[1], p0[2]] as Vec3 }];
              const { coupledHandles, oppHandleStart } = computeBezierCoupling(pend.cpIndex);
              isDraggingRef.current = true;
              dragChangedRef.current = false;
              const prevOrbitEnabled = orbitControls?.enabled;
              const prevOrbitEnableRotate = orbitControls?.enableRotate;
              if (orbitControls) {
                orbitControls.enabled = false;
                orbitControls.enableRotate = false;
              }
              tcMove.enabled = false;
              tcRotate.enabled = false;
              dragStateRef.current = {
                kind: "direct_cp",
                editMode: editModeRef.current,
                prevOrbitEnabled,
                prevOrbitEnableRotate,
                centroid: new THREE.Vector3(p0[0], p0[1], p0[2]),
                startTargetPos: target.position.clone(),
                startTargetQuat: target.quaternion.clone(),
                positions,
                latestUpdates: positions,
                curvActive: false,
                directPlane: pend.plane,
                directStartWorld: pend.startWorld,
                directPointerId: pend.pointerId,
                coupledHandles,
                oppHandleStart
              };
            }
          }
        }
        const ds = dragStateRef.current;
        if (!ds) {
          if (group.visible && gizmoActiveRef.current && !isDraggingRef.current) {
            toNdc(ev);
            const hMeshes = scaleHandleMeshesRef.current;
            if (hMeshes.length > 0 && selectedMultiRef.current.length > 1) {
              const hh = raycaster.intersectObjects(hMeshes, false);
              if (hh.length > 0) {
                hoveredHandleRef.current = hMeshes.indexOf(hh[0].object as THREE.Mesh);
                hoveredCpRef.current = null;
                domElement.style.cursor = "nwse-resize";
                domElement.dataset.ffdHoverCursor = "1";
                return;
              }
            }
            hoveredHandleRef.current = null;
            if (tcMove.axis !== null || tcRotate.axis !== null) {
              hoveredCpRef.current = null;
              domElement.style.cursor = "grab";
              domElement.dataset.ffdHoverCursor = "1";
              return;
            }
            const rawCpH = raycaster.intersectObjects(spheres.filter((s) => s.visible), false);
            const opaqueDistH = rawCpH.length > 0 ? getNearestOpaqueSurfaceDistance() : Infinity;
            const cpH = rawCpH.filter((h) => h.distance <= opaqueDistH + 1e-4);
            if (cpH.length > 0) {
              if (hoveredBezierSegRef.current !== null) {
                hoveredBezierSegRef.current = null;
                if (hoverSegLine) hoverSegLine.visible = false;
              }
              hoveredCpRef.current = cpH[0].object.userData.cpIndex1Based as number;
              domElement.style.cursor = "grab";
              domElement.dataset.ffdHoverCursor = "1";
              return;
            }
            if (isBezier2d && curFfd) {
              const segHit = pick2dBezierCurveSegment(ev.clientX, ev.clientY, curFfd);
              if (segHit) {
                const prev = hoveredBezierSegRef.current;
                if (!prev || prev.axis !== segHit.axis || prev.lineIdx !== segHit.lineIdx || prev.segIdx !== segHit.segIdx) {
                  hoveredBezierSegRef.current = segHit;
                  updateBezierSegmentOverlay(hoverSegLine, segHit, curFfd, scratch);
                }
                hoveredCpRef.current = null;
                domElement.style.cursor = "pointer";
                domElement.dataset.ffdHoverCursor = "1";
                return;
              }
              if (hoveredBezierSegRef.current !== null) {
                hoveredBezierSegRef.current = null;
                if (hoverSegLine) hoverSegLine.visible = false;
              }
            }
            if (hoveredCpRef.current !== null || domElement.dataset.ffdHoverCursor === "1") {
              hoveredCpRef.current = null;
              delete domElement.dataset.ffdHoverCursor;
              domElement.style.cursor = "";
            }
          }
          return;
        }
        if (ds.kind === "direct_cp" && curFfd && ds.directPlane && ds.directStartWorld) {
          if (ds.directPointerId !== undefined && ev.pointerId !== ds.directPointerId) return;
          toNdc(ev);
          const curHit = new THREE.Vector3();
          if (!raycaster.ray.intersectPlane(ds.directPlane, curHit)) return;
          dragChangedRef.current = true;
          const dV = curHit.clone().sub(ds.directStartWorld);
          let updates: Array<{ cp_index: number; position: Vec3 }>;
          if (activeIs2dRef.current) {
            const mf = meridionalFrameRef.current;
            const dz = dV.dot(new THREE.Vector3(...mf.ez));
            const dr = dV.dot(new THREE.Vector3(...mf.er));
            const [z0, r0] = mf.project3d(ds.positions[0].position);
            updates = [{ cp_index: ds.positions[0].cp_index, position: mf.to3d(z0 + dz, Math.max(0, r0 + dr)) }];
            if (activeCurveTypeRef.current === "bezier_hermite") {
              if (ds.coupledHandles && ds.coupledHandles.length > 0) {
                for (const ch of ds.coupledHandles) {
                  const [hz0, hr0] = mf.project3d(ch.position);
                  updates.push({ cp_index: ch.cp_index, position: mf.to3d(hz0 + dz, Math.max(0, hr0 + dr)) });
                }
              } else if (ds.oppHandleStart && ds.oppHandleStart.len > 1e-9) {
                const aPos = scratch[ds.oppHandleStart.anchorIdx];
                if (aPos) {
                  const [az, ar] = mf.project3d(aPos);
                  const vx = z0 + dz - az;
                  const vy = Math.max(0, r0 + dr) - ar;
                  const vLen = Math.hypot(vx, vy);
                  if (vLen > 1e-9) {
                    // Preserve opposite handle length while rotating colinearly (Illustrator G^1 behavior).
                    const targetOppLen = ds.oppHandleStart.len;
                    updates.push({
                      cp_index: ds.oppHandleStart.cp_index,
                      position: mf.to3d(az - (vx / vLen) * targetOppLen, Math.max(0, ar - (vy / vLen) * targetOppLen))
                    });
                  }
                }
              }
            }
          } else {
            const bp = ds.positions[0].position;
            updates = [{ cp_index: ds.positions[0].cp_index, position: [bp[0] + dV.x, bp[1] + dV.y, bp[2] + dV.z] }];
          }
          ds.latestUpdates = updates;
          for (const u of updates) {
            const i0 = u.cp_index - 1;
            if (scratch[i0]) {
              scratch[i0][0] = u.position[0];
              scratch[i0][1] = u.position[1];
              scratch[i0][2] = u.position[2];
            }
          }
          if (activeIs2dRef.current && activeCurveTypeRef.current === "bezier_hermite") {
            const extra = new Map<number, Vec3>();
            syncStraightAndTwistPoints(
              scratch,
              curFfd.n_cp[0] ?? 4,
              curFfd.n_cp[1] ?? 1,
              biCubicV,
              straightSegsRef.current,
              extra
            );
            if (extra.size > 0) {
              const merged = new Map<number, Vec3>();
              for (const u of updates) merged.set(u.cp_index, u.position);
              for (const [k, v] of extra) merged.set(k, v);
              ds.latestUpdates = Array.from(merged, ([cp_index, position]) => ({ cp_index, position }));
            }
          }
          // Keep the TransformControls gizmo anchored on the owning anchor (never jump onto a tangent handle).
          const isDraggingHandle =
            activeIs2dRef.current &&
            activeCurveTypeRef.current === "bezier_hermite" &&
            (() => {
              const nu = curFfd.n_cp[0] ?? 4;
              const i0 = ds.positions[0].cp_index - 1;
              const iIn = i0 % nu;
              const jIn = Math.floor(i0 / nu);
              return iIn % 3 !== 0 || (biCubicV && jIn % 3 !== 0);
            })();
          if (!isDraggingHandle) {
            target.position.set(updates[0].position[0], updates[0].position[1], updates[0].position[2]);
          }
          refreshVisualsFromScratch(curFfd);
          return;
        }
        if (ds.kind !== "scale_handle" || !curFfd || !ds.scaleBox || !ds.scaleDir || !ds.scalePivotLocal || !ds.scalePlane || !ds.scaleStartWorld) {
          return;
        }
        if (ds.scalePointerId !== undefined && ev.pointerId !== ds.scalePointerId) return;
        toNdc(ev);
        const curHit = new THREE.Vector3();
        if (!raycaster.ray.intersectPlane(ds.scalePlane, curHit)) return;
        dragChangedRef.current = true;

        const b = ds.scaleBox;
        const piv = ds.scalePivotLocal;
        const startRel = ds.scaleStartWorld.clone().sub(b.origin);
        const curRel = curHit.clone().sub(b.origin);
        const factors: Vec3 = [1, 1, 1];
        for (let a = 0; a < 3; a += 1) {
          if (ds.scaleDir[a] === 0) continue;
          const s0 = startRel.dot(b.axes[a]) - piv[a];
          const s1 = curRel.dot(b.axes[a]) - piv[a];
          if (Math.abs(s0) > 1e-6) {
            factors[a] = Math.max(0.05, Math.min(20, s1 / s0));
          }
        }
        const rel = new THREE.Vector3();
        const updates: Array<{ cp_index: number; position: Vec3 }> = ds.positions.map((item) => {
          rel.set(item.position[0], item.position[1], item.position[2]).sub(b.origin);
          const nextPos = b.origin.clone();
          for (let a = 0; a < 3; a += 1) {
            const coord = piv[a] + (rel.dot(b.axes[a]) - piv[a]) * factors[a];
            nextPos.addScaledVector(b.axes[a], coord);
          }
          return { cp_index: item.cp_index, position: [nextPos.x, nextPos.y, nextPos.z] };
        });
        ds.latestUpdates = updates;
        for (const u of updates) {
          const i0 = u.cp_index - 1;
          if (scratch[i0]) {
            scratch[i0][0] = u.position[0];
            scratch[i0][1] = u.position[1];
            scratch[i0][2] = u.position[2];
          }
        }
        refreshVisualsFromScratch(curFfd);
      };

      const onWindowPointerUp = (ev: PointerEvent) => {
        if (ev.button === 2 && rightDownBezierRef.current) {
          const rb = rightDownBezierRef.current;
          rightDownBezierRef.current = null;
          if (Math.hypot(ev.clientX - rb.x, ev.clientY - rb.y) < 4) {
            ev.stopImmediatePropagation();
            const isStraight = straightSegsRef.current.has(bezierSegKey(rb.seg));
            onViewportContextMenuRef.current?.(
              {
                kind: "bezier_segment",
                axis: rb.seg.axis,
                lineIdx: rb.seg.lineIdx,
                segIdx: rb.seg.segIdx,
                isStraight
              },
              ev.clientX,
              ev.clientY
            );
            return;
          }
        }
        directDragPendingRef.current = null;
        if (dragStateRef.current?.kind === "scale_handle" || dragStateRef.current?.kind === "direct_cp") {
          endTcDrag();
          return;
        }
        if (emptyClickRef.current.active) {
          const dx = ev.clientX - emptyClickRef.current.x;
          const dy = ev.clientY - emptyClickRef.current.y;
          emptyClickRef.current.active = false;
          if (Math.hypot(dx, dy) < 4 && !tcMove.dragging && !tcRotate.dragging) {
            revealedBezierSegRef.current = null;
            hoveredBezierSegRef.current = null;
            if (selectedSegLine) selectedSegLine.visible = false;
            if (hoverSegLine) hoverSegLine.visible = false;
            const curFfd = ffdRef.current;
            if (isBezier2d && curFfd) {
              for (let i = 0; i < spheres.length; i += 1) {
                if (spheres[i].userData.isBezierHandle) spheres[i].visible = false;
              }
              refreshVisualsFromScratch(curFfd);
            }
            onSelectMultiRef.current?.([]);
          }
        }
      };

      domElement.addEventListener("pointerdown", onPointerDown, { capture: true });
      window.addEventListener("pointermove", onWindowPointerMove, { capture: true });
      window.addEventListener("pointerup", onWindowPointerUp, { capture: true });
      window.addEventListener("pointercancel", onWindowPointerUp);

      const updateScreenScales = () => {
        if (!group.visible) return;
        const hPx = domElement.clientHeight || 1;
        const selIdx = selectedRef.current;
        const multiSet = selectedMultiRef.current;
        const hovCp = hoveredCpRef.current;
        const hovH = hoveredHandleRef.current;
        for (let i = 0; i < spheres.length; i += 1) {
          const s = spheres[i];
          if (!s.visible) continue;
          const wpp = computeWorldPerPx(camera, s.position, hPx);
          const isPicked = selIdx === i + 1 || multiSet.includes(i + 1);
          const isHov = hovCp === i + 1;
          const isHandle = Boolean(s.userData.isBezierHandle);
          const basePx = isPicked ? CP_SELECTED_RADIUS_PX : isHandle ? CP_RADIUS_PX * 0.85 : CP_RADIUS_PX;
          s.scale.setScalar(Math.max(1e-6, basePx * (isHov ? 1.28 : 1.0) * wpp));
        }
        const hMeshes = scaleHandleMeshesRef.current;
        for (let i = 0; i < hMeshes.length; i += 1) {
          const hm = hMeshes[i];
          const wpp = computeWorldPerPx(camera, hm.position, hPx);
          hm.scale.setScalar(Math.max(1e-6, HANDLE_RADIUS_PX * (hovH === i ? 1.35 : 1.0) * wpp));
        }
        const resW = Math.max(1, domElement.clientWidth || 1);
        const resH = Math.max(1, hPx);
        if (hoverSegLine) (hoverSegLine.material as LineMaterial).resolution.set(resW, resH);
        if (selectedSegLine) (selectedSegLine.material as LineMaterial).resolution.set(resW, resH);
      };
      updateScreenScales();
      let rafId = 0;
      const prSet = preRenderCallbacksRef.current;
      if (prSet) {
        prSet.add(updateScreenScales);
      } else {
        const scaleLoop = () => {
          updateScreenScales();
          rafId = window.requestAnimationFrame(scaleLoop);
        };
        rafId = window.requestAnimationFrame(scaleLoop);
      }
      group.userData = { ...group.userData, updateScreenScales };

      return () => {
        if (prSet) prSet.delete(updateScreenScales);
        if (rafId) window.cancelAnimationFrame(rafId);
        const activeDs = dragStateRef.current;
        dragStateRef.current = null;
        if (orbitControls && activeDs) {
          if (activeDs.prevOrbitEnabled !== undefined) orbitControls.enabled = activeDs.prevOrbitEnabled;
          if (activeDs.prevOrbitEnableRotate !== undefined) {
            orbitControls.enableRotate = activeDs.prevOrbitEnableRotate;
          }
        }
        domElement.removeEventListener("pointerdown", onPointerDown, { capture: true });
        window.removeEventListener("pointermove", onWindowPointerMove, { capture: true });
        window.removeEventListener("pointerup", onWindowPointerUp, { capture: true });
        window.removeEventListener("pointercancel", onWindowPointerUp);
        tcMove.removeEventListener("dragging-changed", onMoveDrag);
        tcRotate.removeEventListener("dragging-changed", onRotDrag);
        tcMove.removeEventListener("objectChange", onObjectChange);
        tcRotate.removeEventListener("objectChange", onObjectChange);
        tcMove.detach();
        tcRotate.detach();
        tcMove.dispose();
        tcRotate.dispose();
        disposeGroupDeep(triadGroup);
        disposeGroupDeep(selBoxGroup);
        disposeGroupDeep(layerPreviewGroup);
        scene.remove(moveHelper);
        scene.remove(rotHelper);
        scene.remove(target);
        scene.remove(group);
        lineGeo.dispose();
        lineMat.dispose();
        for (const og of outlineGeos) og.dispose();
        outlineMat.dispose();
        if (hoverSegLine) {
          hoverSegLine.geometry.dispose();
          (hoverSegLine.material as THREE.Material).dispose();
        }
        if (selectedSegLine) {
          selectedSegLine.geometry.dispose();
          (selectedSegLine.material as THREE.Material).dispose();
        }
        sphereGeo.dispose();
        handleGeo.dispose();
        stemGeo?.dispose();
        stemMat?.dispose();
        for (const s of spheres) (s.material as THREE.Material).dispose();
        delete domElement.dataset.ffdHoverCursor;
        hoverSegLineRef.current = null;
        selectedSegLineRef.current = null;
        handleStemLinesRef.current = null;
        layerPreviewGroupRef.current = null;
        groupRef.current = null;
        linesRef.current = null;
        outlineLinesRef.current = [];
        outlineMatRef.current = null;
        triadGroupRef.current = null;
        selBoxGroupRef.current = null;
        scaleHandleMeshesRef.current = [];
        spheresRef.current = [];
        tcMoveRef.current = null;
        tcRotateRef.current = null;
        moveHelperRef.current = null;
        rotHelperRef.current = null;
        targetRef.current = null;
      };
  }, [
    scene,
    camera,
    domElement,
    orbitControls,
    activeBlock?.name,
    activeBlock?.cp_coords0.length,
    activeBlock?.n_cp.join(","),
    activeBlock?.edges.length,
    activeIs2d,
    activeCurveType
  ]);

  // Update CP spheres, lattice, B-spline outlines, (i,j,k) triad, selection box, and gizmo attachments.
  useEffect(() => {
    const group = groupRef.current;
    const lines = linesRef.current;
    const spheres = spheresRef.current;
    const triadGroup = triadGroupRef.current;
    const selBoxGroup = selBoxGroupRef.current;
    if (!group || !lines || !activeBlock) return;

    group.visible = visible;
    const isBaseline = ffdEditMode === "baseline";
    const coords = isBaseline ? activeBlock.cp_coords0 : activeLiveCoords;

    const lineMat = lines.material as THREE.LineBasicMaterial;
    lineMat.color.setHex(isBaseline ? 0x0f766e : 0x475569);
    const outlineLines = outlineLinesRef.current;
    const outlineMat = outlineMatRef.current;
    if (outlineMat) outlineMat.color.setHex(isBaseline ? 0x0d9488 : 0x0284c7);
    if (!isDraggingRef.current) {
      dragCoordsScratchRef.current = coords.map((p) => [p[0], p[1], p[2]]);
    }

    const outlineSamples2d = activeIs2d ? Math.max(64, (activeBlock.n_cp[0] - 1) * 16) : OUTLINE_SAMPLES_3D;
    const liveCurves =
      showBsplineOutline && coords.length > 0
        ? activeIs2d
          ? sample2DBlockBoundaryCurves(
              coords.map((p) => meridionalFrame.project3d(p)),
              [activeBlock.n_cp[0], activeBlock.n_cp[1]],
              [activeBlock.degrees[0], activeBlock.degrees[1]],
              outlineSamples2d,
              activeCurveType
            ).map((c) => c.map(([z, r]) => meridionalFrame.to3d(z, r)))
          : sample3DBlockBoundaryCurves(coords, activeBlock.n_cp, activeBlock.degrees, OUTLINE_SAMPLES_3D)
        : [];
    lineMat.opacity = liveCurves.length > 0 ? 0.58 : 0.78;
    if (liveCurves.length > 0) writeCurveLines(outlineLines, liveCurves);
    else for (const l of outlineLines) l.visible = false;

    const multiSet = new Set(selectedCpIndices ?? []);
    const isBezier2dNow = activeIs2d && activeCurveType === "bezier_hermite";
    const biCubicVNow = isBezier2dNow && isBiCubicVBlock(activeBlock.n_cp, activeBlock.degrees);
    const activeSelForHandles =
      multiSet.size > 0 ? Array.from(multiSet) : selectedCpIndex !== null ? [selectedCpIndex] : [];
    const visHandles = isBezier2dNow
      ? computeVisibleBezierHandles(
          activeBlock.n_cp[0] ?? 4,
          activeBlock.n_cp[1] ?? 1,
          activeSelForHandles,
          revealedBezierSegRef.current,
          { biCubicV: biCubicVNow, straightSegs: straightSegsRef.current }
        )
      : null;
    for (let i = 0; i < spheres.length; i += 1) {
      const p = coords[i];
      if (!p) continue;
      spheres[i].position.set(p[0], p[1], p[2]);
      const mat = spheres[i].material as THREE.MeshStandardMaterial;
      const idx1 = i + 1;
      const isTwist = Boolean(spheres[i].userData.isBezierTwist);
      const isHandle = Boolean(spheres[i].userData.isBezierHandle);
      spheres[i].visible = isTwist ? false : isHandle && visHandles ? visHandles.has(idx1) : true;
      const isSelected = selectedCpIndex === idx1 || multiSet.has(idx1);
      const isMulti = multiSet.size > 1 && multiSet.has(idx1);
      const status = cpStatusMap?.[idx1];

      if (status) {
        if (status === "selected_dv") {
          mat.color.setHex(0xf97316);
          mat.emissive.setHex(isSelected ? 0xfbbf24 : 0x9a3412);
        } else if (status === "other_dv") {
          mat.color.setHex(0x10b981);
          mat.emissive.setHex(isSelected ? 0x22d3ee : 0x065f46);
        } else if (status === "clamped") {
          mat.color.setHex(0xef4444);
          mat.emissive.setHex(isSelected ? 0xfca5a5 : 0x7f1d1d);
        } else {
          mat.color.setHex(0x64748b);
          mat.emissive.setHex(isSelected ? 0x22d3ee : 0x1e293b);
        }
        mat.emissiveIntensity = isSelected ? 0.85 : 0.25;
      } else if (selectedCpIndex === idx1) {
        mat.color.setHex(0xf97316);
        mat.emissive.setHex(0x9a3412);
        mat.emissiveIntensity = 0.5;
      } else if (isMulti) {
        mat.color.setHex(0xe879f9);
        mat.emissive.setHex(0x86198f);
        mat.emissiveIntensity = 0.45;
      } else if (Boolean(spheres[i].userData.isBezierHandle)) {
        mat.color.setHex(0x38bdf8);
        mat.emissive.setHex(0x0369a1);
        mat.emissiveIntensity = 0.35;
      } else {
        mat.color.setHex(0xfacc15);
        mat.emissive.setHex(0x854d0e);
        mat.emissiveIntensity = 0.3;
      }
    }

    const stems = handleStemLinesRef.current;
    if (stems) {
      const pairs = (stems.userData.stemPairs as number[] | undefined) ?? [];
      const sAttr = stems.geometry.getAttribute("position") as THREE.BufferAttribute;
      const sArr = sAttr.array as Float32Array;
      let w = 0;
      for (let k = 0; k < pairs.length; k += 2) {
        const hIdx = pairs[k + 1];
        if (!spheres[hIdx]?.visible) continue;
        const pA = coords[pairs[k]];
        const pB = coords[hIdx];
        if (!pA || !pB) continue;
        sArr[w++] = pA[0];
        sArr[w++] = pA[1];
        sArr[w++] = pA[2];
        sArr[w++] = pB[0];
        sArr[w++] = pB[1];
        sArr[w++] = pB[2];
      }
      stems.geometry.setDrawRange(0, w / 3);
      sAttr.needsUpdate = true;
    }

    const posAttr = lines.geometry.getAttribute("position") as THREE.BufferAttribute;
    const arr = posAttr.array as Float32Array;
    for (let e = 0; e < activeBlock.edges.length; e += 1) {
      const [i0, i1] = activeBlock.edges[e];
      const p0 = coords[i0];
      const p1 = coords[i1];
      if (!p0 || !p1) continue;
      const off = e * 6;
      arr[off] = p0[0];
      arr[off + 1] = p0[1];
      arr[off + 2] = p0[2];
      arr[off + 3] = p1[0];
      arr[off + 4] = p1[1];
      arr[off + 5] = p1[2];
    }
    posAttr.needsUpdate = true;
    lines.geometry.computeBoundingSphere();

    if (typeof group.userData.updateBezierSegmentOverlay === "function") {
      const fn = group.userData.updateBezierSegmentOverlay as (
        l: Line2 | null,
        s: BezierSegRef | null,
        f: FFDInfo,
        sc: Vec3[]
      ) => void;
      fn(selectedSegLineRef.current, revealedBezierSegRef.current, activeBlock, coords);
      fn(hoverSegLineRef.current, hoveredBezierSegRef.current, activeBlock, coords);
    }

    // Update cached local (i, j, k) triad anchored at CP(0, 0, 0).
    if (triadGroup && typeof triadGroup.userData.updateTriad === "function") {
      (triadGroup.userData.updateTriad as (c: Vec3[], f: FFDInfo, s: boolean) => void)(
        coords,
        activeBlock,
        visible
      );
    }

    // Rebuild multi-CP selection wireframe box + direct face/corner scale handles.
    const validMulti = (selectedCpIndices ?? []).filter((idx1) => Boolean(coords[idx1 - 1]));
    if (selBoxGroup) {
      disposeGroupDeep(selBoxGroup);
      scaleHandleMeshesRef.current = [];
      if (visible && validMulti.length > 1) {
        const selPts = validMulti.map((idx1) => new THREE.Vector3(...coords[idx1 - 1]));
        const box = computeSelectionBox(selPts, selectionBoxMode, coords, activeBlock.n_cp);
        const boxMat = new THREE.LineBasicMaterial({
          color: 0x06b6d4,
          transparent: true,
          opacity: 0.9,
          depthWrite: false
        });

        const edgeVerts: number[] = [];
        for (const [a, b] of BOX_EDGES) {
          const pa = boxCornerWorld(box, a[0], a[1], a[2]);
          const pb = boxCornerWorld(box, b[0], b[1], b[2]);
          edgeVerts.push(pa.x, pa.y, pa.z, pb.x, pb.y, pb.z);
        }
        const eg = new THREE.BufferGeometry();
        eg.setAttribute("position", new THREE.BufferAttribute(new Float32Array(edgeVerts), 3));
        const boxSegs = new THREE.LineSegments(eg, boxMat);
        boxSegs.frustumCulled = false;
        selBoxGroup.add(boxSegs);

        if (gizmoActive) {
          const spans: Vec3 = [
            box.max[0] - box.min[0],
            box.max[1] - box.min[1],
            box.max[2] - box.min[2]
          ];
          const activeHandles = SCALE_HANDLES.filter(
            (dir) =>
              (dir[0] === 0 || spans[0] > 1e-6) &&
              (dir[1] === 0 || spans[1] > 1e-6) &&
              (dir[2] === 0 || spans[2] > 1e-6)
          );
          if (activeHandles.length > 0) {
            const hGeo = new THREE.BoxGeometry(1, 1, 1);
            const hMatFace = new THREE.MeshBasicMaterial({
              color: 0x06b6d4,
              depthTest: false,
              depthWrite: false,
              transparent: true,
              opacity: 0.96
            });
            const hMatCorner = new THREE.MeshBasicMaterial({
              color: 0xf97316,
              depthTest: false,
              depthWrite: false,
              transparent: true,
              opacity: 0.96
            });
            const created: THREE.Mesh[] = [];
            const hPxInit = domElement?.clientHeight || 1;
            for (const dir of activeHandles) {
              const isFace = Math.abs(dir[0]) + Math.abs(dir[1]) + Math.abs(dir[2]) === 1;
              const hm = new THREE.Mesh(hGeo, isFace ? hMatFace : hMatCorner);
              hm.position.copy(boxCornerWorld(box, dir[0], dir[1], dir[2]));
              // Immediately scale to screen-pixel size on creation (zero 1-frame 1m orange flash!).
              if (camera) {
                const wppInit = computeWorldPerPx(camera, hm.position, hPxInit);
                hm.scale.setScalar(Math.max(1e-6, HANDLE_RADIUS_PX * wppInit));
              } else {
                hm.scale.setScalar(1e-4);
              }
              hm.renderOrder = 30;
              hm.userData = { scaleDir: dir, scaleBox: box };
              selBoxGroup.add(hm);
              created.push(hm);
            }
            scaleHandleMeshesRef.current = created;
          }
        }
      }
    }

    // Attach simultaneous Move + Rotate gizmos for multi-CP, or Move-only for single CP.
    const tcMove = tcMoveRef.current;
    const tcRotate = tcRotateRef.current;
    const moveHelper = moveHelperRef.current;
    const rotHelper = rotHelperRef.current;
    const target = targetRef.current;
    if (tcMove && tcRotate && moveHelper && rotHelper && target) {
      const idxs =
        validMulti.length > 1
          ? validMulti
          : selectedCpIndex !== null && coords[selectedCpIndex - 1]
            ? [selectedCpIndex]
            : [];
      if (
        visible &&
        gizmoActive &&
        idxs.length > 0 &&
        !(
          activeIs2d &&
          activeCurveType === "bezier_hermite" &&
          revealedBezierSegRef.current &&
          validMulti.length === 0
        )
      ) {
        showXYPlaneRef.current = !activeIs2d || idxs.length > 1;
        // If a single 2D bezier_hermite tangent handle is somehow selected, anchor the gizmo on its owner anchor.
        let effectivePosIdxs = idxs;
        if (activeIs2d && activeCurveType === "bezier_hermite" && idxs.length === 1) {
          const nu = activeBlock.n_cp[0] ?? 4;
          const nv = activeBlock.n_cp[1] ?? 1;
          const i0 = idxs[0] - 1;
          const jRow = Math.floor(i0 / nu);
          const rowBase = jRow * nu;
          const iInRow = i0 - rowBase;
          const remU = iInRow % 3;
          const remV = biCubicVNow ? jRow % 3 : 0;
          if (remU !== 0) {
            const anchorI = remU === 1 ? iInRow - 1 : iInRow + 1;
            if (anchorI >= 0 && anchorI < nu && coords[rowBase + anchorI]) {
              effectivePosIdxs = [rowBase + anchorI + 1];
            }
          } else if (remV !== 0) {
            const anchorJ = remV === 1 ? jRow - 1 : jRow + 1;
            if (anchorJ >= 0 && anchorJ < nv && coords[anchorJ * nu + iInRow]) {
              effectivePosIdxs = [anchorJ * nu + iInRow + 1];
            }
          }
        }
        if (!isDraggingRef.current) {
          const c = new THREE.Vector3();
          for (const i1 of effectivePosIdxs) {
            const p = coords[i1 - 1];
            c.x += p[0];
            c.y += p[1];
            c.z += p[2];
          }
          c.multiplyScalar(1 / effectivePosIdxs.length);
          target.position.copy(c);
          if (activeIs2d) {
            const mMat = new THREE.Matrix4().makeBasis(
              new THREE.Vector3(...meridionalFrame.ez),
              new THREE.Vector3(...meridionalFrame.er),
              new THREE.Vector3(...meridionalFrame.normal)
            );
            target.quaternion.setFromRotationMatrix(mMat);
            tcMove.setSpace("local");
            tcMove.showZ = false;
          } else {
            target.quaternion.identity();
            tcMove.setSpace("world");
            tcMove.showZ = true;
          }
          target.scale.set(1, 1, 1);
        }
        tcMove.attach(target);
        moveHelper.visible = true;
        tcMove.enabled = true;
        if (idxs.length > 1) {
          if (activeIs2d) {
            tcRotate.setSpace("local");
            tcRotate.showX = false;
            tcRotate.showY = false;
            tcRotate.showZ = true;
          } else {
            tcRotate.setSpace("world");
            tcRotate.showX = true;
            tcRotate.showY = true;
            tcRotate.showZ = true;
          }
          tcRotate.attach(target);
          rotHelper.visible = true;
          tcRotate.enabled = true;
        } else {
          tcRotate.detach();
          rotHelper.visible = false;
          tcRotate.enabled = false;
        }
      } else {
        tcMove.detach();
        tcRotate.detach();
        moveHelper.visible = false;
        rotHelper.visible = false;
        tcMove.enabled = false;
        tcRotate.enabled = false;
      }
    }
    if (layerEditMode === "none" && layerPreviewGroupRef.current) {
      disposeGroupDeep(layerPreviewGroupRef.current);
      hoveredLayerRef.current = null;
    }
    if (typeof group.userData.updateScreenScales === "function") {
      (group.userData.updateScreenScales as () => void)();
    }
  }, [
    scene,
    camera,
    domElement,
    activeBlock,
    activeLiveCoords,
    activeIs2d,
    meridionalFrame,
    showBsplineOutline,
    selectionBoxMode,
    cylindricalFrame,
    isCurvilinearParamSpace,
    visible,
    gizmoActive,
    cpStatusMap,
    ffdEditMode,
    selectedCpIndex,
    selectedCpIndices,
    layerEditMode
  ]);

  // Apply right-click "Convert Segment to Straight Line / Curve" toggle requests.
  useEffect(() => {
    if (!bezierSegToggleRequest || bezierSegToggleRequest.seq === lastToggleSeqRef.current) return;
    lastToggleSeqRef.current = bezierSegToggleRequest.seq;
    if (!activeBlock || !activeIs2d || activeCurveType !== "bezier_hermite") return;
    const grp = groupRef.current;
    if (!grp) return;
    const seg: BezierSegRef = {
      axis: bezierSegToggleRequest.axis,
      lineIdx: bezierSegToggleRequest.lineIdx,
      segIdx: bezierSegToggleRequest.segIdx
    };
    const key = bezierSegKey(seg);
    const nu = activeBlock.n_cp[0] ?? 4;
    const nv = activeBlock.n_cp[1] ?? 1;
    const biCubicVNow = isBiCubicVBlock(activeBlock.n_cp, activeBlock.degrees);
    const scratch: Vec3[] = activeLiveCoords.map((p) => [p[0], p[1], p[2]]);
    const spheres = spheresRef.current;
    if (bezierSegToggleRequest.straight) {
      straightSegsRef.current.add(key);
      const changed = new Map<number, Vec3>();
      syncStraightAndTwistPoints(scratch, nu, nv, biCubicVNow, straightSegsRef.current, changed);
      if (revealedBezierSegRef.current && bezierSegKey(revealedBezierSegRef.current) === key) {
        revealedBezierSegRef.current = null;
        if (selectedSegLineRef.current) selectedSegLineRef.current.visible = false;
      }
      const visSet = computeVisibleBezierHandles(nu, nv, [], revealedBezierSegRef.current, {
        biCubicV: biCubicVNow,
        straightSegs: straightSegsRef.current
      });
      for (let i = 0; i < spheres.length; i += 1) {
        if (spheres[i].userData.isBezierTwist) spheres[i].visible = false;
        else if (spheres[i].userData.isBezierHandle) spheres[i].visible = visSet.has(i + 1);
      }
      dragCoordsScratchRef.current = scratch;
      if (typeof grp.userData.refreshVisualsFromScratch === "function") {
        (grp.userData.refreshVisualsFromScratch as (f: FFDInfo) => void)(activeBlock);
      }
      if (changed.size > 0 && typeof grp.userData.commitUpdates === "function") {
        const updates = Array.from(changed, ([cp_index, position]) => ({ cp_index, position }));
        (grp.userData.commitUpdates as (m: FfdEditMode, f: FFDInfo, u: Array<{ cp_index: number; position: Vec3 }>) => void)(
          editModeRef.current,
          activeBlock,
          updates
        );
      }
    } else {
      straightSegsRef.current.delete(key);
      revealedBezierSegRef.current = seg;
      const visSet = computeVisibleBezierHandles(nu, nv, [], seg, {
        biCubicV: biCubicVNow,
        straightSegs: straightSegsRef.current
      });
      for (let i = 0; i < spheres.length; i += 1) {
        if (spheres[i].userData.isBezierTwist) spheres[i].visible = false;
        else if (spheres[i].userData.isBezierHandle) spheres[i].visible = visSet.has(i + 1);
      }
      if (typeof grp.userData.updateBezierSegmentOverlay === "function") {
        (grp.userData.updateBezierSegmentOverlay as (
          l: Line2 | null,
          s: BezierSegRef | null,
          f: FFDInfo,
          sc: Vec3[]
        ) => void)(selectedSegLineRef.current, seg, activeBlock, scratch);
      }
      if (typeof grp.userData.refreshVisualsFromScratch === "function") {
        (grp.userData.refreshVisualsFromScratch as (f: FFDInfo) => void)(activeBlock);
      }
    }
  }, [bezierSegToggleRequest, activeBlock, activeIs2d, activeCurveType, activeLiveCoords]);

  return null;
}
