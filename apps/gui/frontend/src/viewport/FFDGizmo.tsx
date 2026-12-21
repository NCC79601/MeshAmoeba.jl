import { useEffect, useMemo, useRef } from "react";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { TransformControls } from "three/examples/jsm/controls/TransformControls.js";
import type { FFDBlockInfo, FFDInfo, FfdEditMode, Vec3 } from "../api/types";

export interface FFDGizmoProps {
  scene: THREE.Scene | null;
  camera: THREE.PerspectiveCamera | null;
  domElement: HTMLElement | null;
  orbitControls: OrbitControls | null;
  ffd: FFDInfo | null;
  ffdBlocks?: FFDBlockInfo[];
  activeFfdBlockIndex?: number;
  cpCoords: Vec3[];
  liveBlockCpCoords?: number[][][];
  visible: boolean;
  soloActiveFfd?: boolean;
  gizmoActive: boolean;
  ffdEditMode: FfdEditMode;
  selectedCpIndex: number | null;
  onSelectCp?: (idx1Based: number) => void;
  onCpDelta?: (idx1Based: number, delta: Vec3) => void;
  onCpDragEnd?: (idx1Based: number, delta: Vec3) => void;
  onBaselineCpChange?: (idx1Based: number, pos: Vec3) => void;
}

const CP_RADIUS_PX = 7.0;
const CP_SELECTED_RADIUS_PX = 9.0;

/**
 * Remove Three.js TransformControls reverse (-X, -Y, -Z) floating translate arrow
 * cones and picker cylinders while preserving all positive axis shafts/cones,
 * XYZ center handle, and XY/YZ/XZ plane handles.
 *
 * In three@0.170.0, `tc.getHelper()` returns `TransformControlsRoot` whose child
 * carries `isTransformControlsGizmo === true`; `setupGizmo()` bakes transforms into
 * each child's cloned geometry (resetting `position` to `(0, 0, 0)`), and
 * `updateMatrixWorld()` resets `visible = true` every frame, so negative handles
 * must be identified via their geometry bounding-box center and removed from
 * their parent groups.
 */
export function pruneReverseTranslateHandles(helper: THREE.Object3D): number {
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
  if (roots.length === 0) {
    // Support direct mock `{ gizmo: { translate }, picker: { translate } }` helpers in unit tests.
    collectTranslateGroups(helper);
  }

  const center = new THREE.Vector3();
  let removed = 0;
  for (const group of roots) {
    for (const child of [...group.children]) {
      if (child.name !== "X" && child.name !== "Y" && child.name !== "Z") continue;
      if (!(child as THREE.Mesh).isMesh) continue;
      const mesh = child as THREE.Mesh;
      if (!mesh.geometry) continue;
      if (!mesh.geometry.boundingBox) {
        mesh.geometry.computeBoundingBox();
      }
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
  gizmoActive,
  ffdEditMode,
  selectedCpIndex,
  onSelectCp,
  onCpDelta,
  onCpDragEnd,
  onBaselineCpChange
}: FFDGizmoProps) {
  // Resolve the active interactive 3D block and muted sibling/parent/child 3D blocks.
  const { activeBlock, activeBlockIdx1, activeIsPrimary, secondaryBlocks } = useMemo(() => {
    const blocks3d = (ffdBlocks ?? []).filter((b) => b.dim === 3);
    if (blocks3d.length === 0) {
      return {
        activeBlock: ffd,
        activeBlockIdx1: 1,
        activeIsPrimary: true,
        secondaryBlocks: [] as FFDBlockInfo[]
      };
    }
    const chosen = blocks3d.find((b) => b.index === activeFfdBlockIndex) ?? null;
    if (!chosen) {
      // Active selection is likely a 2D meridional block; render all 3D blocks as reference wireframes.
      return {
        activeBlock: null,
        activeBlockIdx1: 0,
        activeIsPrimary: false,
        secondaryBlocks: blocks3d
      };
    }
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
      activeIsPrimary: chosen.index === blocks3d[0].index,
      secondaryBlocks: blocks3d.filter((b) => b.index !== chosen.index)
    };
  }, [ffd, ffdBlocks, activeFfdBlockIndex]);

  const activeLiveCoords = useMemo((): Vec3[] => {
    if (!activeBlock) return [];
    const fromBlock =
      activeBlockIdx1 >= 1 ? liveBlockCpCoords?.[activeBlockIdx1 - 1] : undefined;
    if (fromBlock && fromBlock.length === activeBlock.cp_coords0.length) {
      return toVec3List(fromBlock);
    }
    if (activeIsPrimary && cpCoords.length === activeBlock.cp_coords0.length) {
      return cpCoords;
    }
    return activeBlock.cp_coords;
  }, [activeBlock, activeBlockIdx1, activeIsPrimary, liveBlockCpCoords, cpCoords]);

  const groupRef = useRef<THREE.Group | null>(null);
  const linesRef = useRef<THREE.LineSegments | null>(null);
  const spheresRef = useRef<THREE.Mesh[]>([]);
  const transformRef = useRef<TransformControls | null>(null);
  const helperRef = useRef<THREE.Object3D | null>(null);
  const targetRef = useRef<THREE.Object3D | null>(null);
  const isDraggingRef = useRef<boolean>(false);
  const dragChangedRef = useRef<boolean>(false);
  const cpCoordsRef = useRef<Vec3[]>(activeLiveCoords);
  cpCoordsRef.current = activeLiveCoords;
  const gizmoActiveRef = useRef<boolean>(gizmoActive);
  gizmoActiveRef.current = gizmoActive;
  const editModeRef = useRef<FfdEditMode>(ffdEditMode);
  editModeRef.current = ffdEditMode;
  const selectedRef = useRef<number | null>(selectedCpIndex);
  selectedRef.current = selectedCpIndex;
  const onSelectRef = useRef(onSelectCp);
  onSelectRef.current = onSelectCp;
  const onDeltaRef = useRef(onCpDelta);
  onDeltaRef.current = onCpDelta;
  const onDragEndRef = useRef(onCpDragEnd);
  onDragEndRef.current = onCpDragEnd;
  const onBaselineRef = useRef(onBaselineCpChange);
  onBaselineRef.current = onBaselineCpChange;
  const ffdRef = useRef<FFDInfo | null>(activeBlock);
  ffdRef.current = activeBlock;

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
      const mat = new THREE.LineBasicMaterial({
        color: ffdEditMode === "baseline" ? 0x0f766e : 0x64748b,
        transparent: true,
        opacity: 0.35,
        depthWrite: false
      });
      createdGeos.push(geo);
      createdMats.push(mat);
      refGroup.add(new THREE.LineSegments(geo, mat));
    }

    scene.add(refGroup);
    return () => {
      scene.remove(refGroup);
      for (const g of createdGeos) g.dispose();
      for (const m of createdMats) m.dispose();
    };
  }, [scene, visible, soloActiveFfd, secondaryBlocks, ffdEditMode, liveBlockCpCoords]);

  // Build active interactive lattice group, unit-sphere CPs, and forward-only TransformControls.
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
      color: 0x1a5fb4,
      transparent: true,
      opacity: 0.72
    });
    const lines = new THREE.LineSegments(lineGeo, lineMat);
    group.add(lines);
    linesRef.current = lines;

    // Unit sphere scaled each frame to maintain constant pixel size across zooms.
    const sphereGeo = new THREE.SphereGeometry(1, 14, 12);
    const spheres: THREE.Mesh[] = [];
    for (let i = 0; i < activeBlock.cp_coords0.length; i += 1) {
      const mat = new THREE.MeshStandardMaterial({
        color: 0x2563eb,
        emissive: 0x1e3a8a,
        emissiveIntensity: 0.25,
        roughness: 0.35,
        metalness: 0.15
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
    tc.setSize(0.75);
    tc.setMode("translate");
    tc.enabled = false;
    const helper = tc.getHelper();
    pruneReverseTranslateHandles(helper);
    helper.visible = false;
    scene.add(helper);
    transformRef.current = tc;
    helperRef.current = helper;

    const updateLocalCpVisual = (idx0: number, p: THREE.Vector3) => {
      const curFfd = ffdRef.current;
      const sph = spheres[idx0];
      if (sph) sph.position.set(p.x, p.y, p.z);
      if (!curFfd) return;
      const posAttr = lineGeo.getAttribute("position") as THREE.BufferAttribute;
      const arr = posAttr.array as Float32Array;
      for (let e = 0; e < curFfd.edges.length; e += 1) {
        const [i0, i1] = curFfd.edges[e];
        const off = e * 6;
        if (i0 === idx0) {
          arr[off] = p.x;
          arr[off + 1] = p.y;
          arr[off + 2] = p.z;
        } else if (i1 === idx0) {
          arr[off + 3] = p.x;
          arr[off + 4] = p.y;
          arr[off + 5] = p.z;
        }
      }
      posAttr.needsUpdate = true;
    };

    const onDraggingChanged = (ev: { value: unknown }) => {
      const dragging = Boolean(ev.value);
      isDraggingRef.current = dragging;
      if (orbitControls) {
        orbitControls.enabled = !dragging;
      }
      if (dragging) {
        dragChangedRef.current = false;
        return;
      }
      const idx = selectedRef.current;
      const curFfd = ffdRef.current;
      if (idx !== null && curFfd && dragChangedRef.current) {
        dragChangedRef.current = false;
        const p = target.position;
        if (editModeRef.current === "baseline") {
          onBaselineRef.current?.(idx, [p.x, p.y, p.z]);
          return;
        }
        const base = curFfd.cp_coords0[idx - 1];
        if (base) {
          onDragEndRef.current?.(idx, [p.x - base[0], p.y - base[1], p.z - base[2]]);
        }
      }
      // Snap gizmo back to server-projected coordinates when deform drag ends.
      const curCoords = cpCoordsRef.current;
      if (idx !== null && curCoords[idx - 1]) {
        const p = curCoords[idx - 1];
        target.position.set(p[0], p[1], p[2]);
      }
    };
    const onObjectChange = () => {
      if (!isDraggingRef.current) return;
      const idx = selectedRef.current;
      const curFfd = ffdRef.current;
      if (idx === null || !curFfd) return;
      dragChangedRef.current = true;
      const p = target.position;
      if (editModeRef.current === "baseline") {
        // Local 60 FPS preview of baseline P0 reshaping without invoking /ws/deform.
        updateLocalCpVisual(idx - 1, p);
        return;
      }
      const base = curFfd.cp_coords0[idx - 1];
      if (!base) return;
      onDeltaRef.current?.(idx, [p.x - base[0], p.y - base[1], p.z - base[2]]);
    };
    tc.addEventListener("dragging-changed", onDraggingChanged);
    tc.addEventListener("objectChange", onObjectChange);

    // Click picking on CP spheres ONLY when gizmo mode is active and not grabbing a gizmo axis.
    const raycaster = new THREE.Raycaster();
    const pointer = new THREE.Vector2();
    const onPointerDown = (ev: PointerEvent) => {
      if (ev.button !== 0 || !group.visible || !gizmoActiveRef.current) return;
      if (tc.dragging || tc.axis !== null) return;
      const rect = domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
      const hits = raycaster.intersectObjects(spheres, false);
      if (hits.length > 0) {
        const idx = hits[0].object.userData.cpIndex1Based as number;
        onSelectRef.current?.(idx);
      }
    };
    domElement.addEventListener("pointerdown", onPointerDown);

    // Keep CP spheres at constant screen-pixel radius regardless of zoom level.
    let rafId = 0;
    const scaleLoop = () => {
      if (group.visible) {
        const hPx = domElement.clientHeight || 1;
        const selIdx = selectedRef.current;
        for (let i = 0; i < spheres.length; i += 1) {
          const s = spheres[i];
          const wpp = computeWorldPerPx(camera, s.position, hPx);
          const radiusPx = selIdx === i + 1 ? CP_SELECTED_RADIUS_PX : CP_RADIUS_PX;
          s.scale.setScalar(Math.max(1e-6, radiusPx * wpp));
        }
      }
      rafId = window.requestAnimationFrame(scaleLoop);
    };
    rafId = window.requestAnimationFrame(scaleLoop);

    return () => {
      window.cancelAnimationFrame(rafId);
      if (orbitControls) {
        orbitControls.enabled = true;
      }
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
  }, [
    scene,
    camera,
    domElement,
    orbitControls,
    activeBlock?.name,
    activeBlock?.cp_coords0.length,
    activeBlock?.n_cp.join(","),
    activeBlock?.edges.length
  ]);

  // Update CP sphere positions, mode colors, edge lines, and gizmo visibility.
  useEffect(() => {
    const group = groupRef.current;
    const lines = linesRef.current;
    const spheres = spheresRef.current;
    if (!group || !lines || !activeBlock) return;

    group.visible = visible;
    const isBaseline = ffdEditMode === "baseline";
    const coords = isBaseline ? activeBlock.cp_coords0 : activeLiveCoords;

    const lineMat = lines.material as THREE.LineBasicMaterial;
    lineMat.color.setHex(isBaseline ? 0x0f766e : 0x1a5fb4);

    for (let i = 0; i < spheres.length; i += 1) {
      const p = coords[i];
      if (!p) continue;
      spheres[i].position.set(p[0], p[1], p[2]);
      const mat = spheres[i].material as THREE.MeshStandardMaterial;
      const isSelected = selectedCpIndex === i + 1;
      if (isBaseline) {
        mat.color.setHex(isSelected ? 0xea580c : 0x0f766e);
        mat.emissive.setHex(isSelected ? 0x9a3412 : 0x134e4a);
      } else {
        mat.color.setHex(isSelected ? 0xd97706 : 0x2563eb);
        mat.emissive.setHex(isSelected ? 0x92400e : 0x1e3a8a);
      }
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
  }, [activeBlock, activeLiveCoords, visible, gizmoActive, ffdEditMode, selectedCpIndex]);

  return null;
}
