import { useEffect, useRef } from "react";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { TransformControls } from "three/examples/jsm/controls/TransformControls.js";
import type { FFDInfo, Vec3 } from "../api/types";

export interface FFDGizmoProps {
  scene: THREE.Scene | null;
  camera: THREE.PerspectiveCamera | null;
  domElement: HTMLElement | null;
  orbitControls: OrbitControls | null;
  ffd: FFDInfo | null;
  cpCoords: Vec3[];
  visible: boolean;
  gizmoActive: boolean;
  selectedCpIndex: number | null;
  onSelectCp: (idx1Based: number) => void;
  onCpDelta: (idx1Based: number, delta: Vec3) => void;
}

export function FFDGizmo({
  scene,
  camera,
  domElement,
  orbitControls,
  ffd,
  cpCoords,
  visible,
  gizmoActive,
  selectedCpIndex,
  onSelectCp,
  onCpDelta
}: FFDGizmoProps) {
  const groupRef = useRef<THREE.Group | null>(null);
  const linesRef = useRef<THREE.LineSegments | null>(null);
  const spheresRef = useRef<THREE.Mesh[]>([]);
  const transformRef = useRef<TransformControls | null>(null);
  const helperRef = useRef<THREE.Object3D | null>(null);
  const targetRef = useRef<THREE.Object3D | null>(null);
  const isDraggingRef = useRef<boolean>(false);
  const cpCoordsRef = useRef<Vec3[]>(cpCoords);
  cpCoordsRef.current = cpCoords;
  const gizmoActiveRef = useRef<boolean>(gizmoActive);
  gizmoActiveRef.current = gizmoActive;
  const selectedRef = useRef<number | null>(selectedCpIndex);
  selectedRef.current = selectedCpIndex;
  const onSelectRef = useRef(onSelectCp);
  onSelectRef.current = onSelectCp;
  const onDeltaRef = useRef(onCpDelta);
  onDeltaRef.current = onCpDelta;
  const ffdRef = useRef(ffd);
  ffdRef.current = ffd;

  // Compute characteristic CP sphere radius from FFD bounding box.
  const sphereRadius = ffd
    ? Math.max(
        1e-4,
        0.02 *
          Math.hypot(
            ffd.bmax[0] - ffd.bmin[0],
            ffd.bmax[1] - ffd.bmin[1],
            ffd.bmax[2] - ffd.bmin[2]
          )
      )
    : 0.01;

  // Build lattice group, CP spheres, and TransformControls.
  useEffect(() => {
    if (!scene || !camera || !domElement || !ffd) return;

    const group = new THREE.Group();
    group.name = "ffd_lattice_group";
    scene.add(group);
    groupRef.current = group;

    const lineGeo = new THREE.BufferGeometry();
    const edgeVerts = new Float32Array(ffd.edges.length * 6);
    lineGeo.setAttribute("position", new THREE.BufferAttribute(edgeVerts, 3));
    const lineMat = new THREE.LineBasicMaterial({
      color: 0x3b82f6,
      transparent: true,
      opacity: 0.65
    });
    const lines = new THREE.LineSegments(lineGeo, lineMat);
    group.add(lines);
    linesRef.current = lines;

    const sphereGeo = new THREE.SphereGeometry(sphereRadius, 12, 10);
    const spheres: THREE.Mesh[] = [];
    for (let i = 0; i < ffd.cp_coords0.length; i += 1) {
      const mat = new THREE.MeshStandardMaterial({
        color: 0x60a5fa,
        emissive: 0x1e3a8a,
        emissiveIntensity: 0.35,
        roughness: 0.35,
        metalness: 0.2
      });
      const mesh = new THREE.Mesh(sphereGeo, mat);
      mesh.userData = { cpIndex1Based: i + 1 };
      group.add(mesh);
      spheres.push(mesh);
    }
    spheresRef.current = spheres;

    const target = new THREE.Object3D();
    scene.add(target);
    targetRef.current = target;

    const tc = new TransformControls(camera, domElement);
    tc.setSize(0.7);
    tc.setMode("translate");
    tc.enabled = false;
    const helper = tc.getHelper();
    helper.visible = false;
    scene.add(helper);
    transformRef.current = tc;
    helperRef.current = helper;

    const onDraggingChanged = (ev: { value: unknown }) => {
      const dragging = Boolean(ev.value);
      isDraggingRef.current = dragging;
      if (orbitControls) {
        orbitControls.enabled = !dragging;
      }
      // Snap gizmo back to server-projected coordinates when drag ends.
      if (!dragging) {
        const idx = selectedRef.current;
        const curCoords = cpCoordsRef.current;
        if (idx !== null && curCoords[idx - 1]) {
          const p = curCoords[idx - 1];
          target.position.set(p[0], p[1], p[2]);
        }
      }
    };
    const onObjectChange = () => {
      if (!isDraggingRef.current) return;
      const idx = selectedRef.current;
      const curFfd = ffdRef.current;
      if (idx === null || !curFfd) return;
      const base = curFfd.cp_coords0[idx - 1];
      if (!base) return;
      const p = target.position;
      onDeltaRef.current(idx, [p.x - base[0], p.y - base[1], p.z - base[2]]);
    };
    tc.addEventListener("dragging-changed", onDraggingChanged);
    tc.addEventListener("objectChange", onObjectChange);

    // Click picking on CP spheres ONLY when gizmo mode is active.
    const raycaster = new THREE.Raycaster();
    const pointer = new THREE.Vector2();
    const onPointerDown = (ev: PointerEvent) => {
      if (ev.button !== 0 || !group.visible || !gizmoActiveRef.current) return;
      const rect = domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
      const hits = raycaster.intersectObjects(spheres, false);
      if (hits.length > 0) {
        const idx = hits[0].object.userData.cpIndex1Based as number;
        onSelectRef.current(idx);
      }
    };
    domElement.addEventListener("pointerdown", onPointerDown);

    return () => {
      domElement.removeEventListener("pointerdown", onPointerDown);
      tc.removeEventListener("dragging-changed", onDraggingChanged);
      tc.removeEventListener("objectChange", onObjectChange);
      tc.detach();
      tc.dispose();
      scene.remove(helper);
      scene.remove(target);
      scene.remove(group);
      lineGeo.dispose();
      lineMat.dispose();
      sphereGeo.dispose();
      for (const s of spheres) {
        (s.material as THREE.Material).dispose();
      }
      groupRef.current = null;
      linesRef.current = null;
      spheresRef.current = [];
      transformRef.current = null;
      helperRef.current = null;
      targetRef.current = null;
    };
  }, [scene, camera, domElement, orbitControls, ffd?.name, ffd?.cp_coords0.length, sphereRadius]);

  // Update CP sphere positions, highlight color, edge lines, and visibility.
  useEffect(() => {
    const group = groupRef.current;
    const lines = linesRef.current;
    const spheres = spheresRef.current;
    if (!group || !lines || !ffd) return;

    group.visible = visible;
    const coords = cpCoords.length === ffd.cp_coords0.length ? cpCoords : ffd.cp_coords;

    for (let i = 0; i < spheres.length; i += 1) {
      const p = coords[i];
      if (!p) continue;
      spheres[i].position.set(p[0], p[1], p[2]);
      const mat = spheres[i].material as THREE.MeshStandardMaterial;
      const isSelected = selectedCpIndex === i + 1;
      mat.color.setHex(isSelected ? 0xf59e0b : 0x60a5fa);
      mat.emissive.setHex(isSelected ? 0x92400e : 0x1e3a8a);
      spheres[i].scale.setScalar(isSelected ? 1.35 : 1.0);
    }

    const posAttr = lines.geometry.getAttribute("position") as THREE.BufferAttribute;
    const arr = posAttr.array as Float32Array;
    for (let e = 0; e < ffd.edges.length; e += 1) {
      const [i0, i1] = ffd.edges[e];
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

    const tc = transformRef.current;
    const helper = helperRef.current;
    const target = targetRef.current;
    if (tc && helper && target) {
      if (visible && gizmoActive && selectedCpIndex !== null && coords[selectedCpIndex - 1]) {
        if (!isDraggingRef.current) {
          const p = coords[selectedCpIndex - 1];
          target.position.set(p[0], p[1], p[2]);
        }
        tc.attach(target);
        helper.visible = true;
        tc.enabled = true;
      } else {
        tc.detach();
        helper.visible = false;
        tc.enabled = false;
      }
    }
  }, [ffd, cpCoords, visible, gizmoActive, selectedCpIndex]);

  return null;
}
