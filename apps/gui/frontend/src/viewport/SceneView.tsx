import { useEffect, useRef, useState } from "react";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { acceleratedRaycast, computeBoundsTree, disposeBoundsTree } from "three-mesh-bvh";
import type { SceneViewProps, ToolMode, VisibilityMode, ViewportContextTarget } from "../api/types";
import { getPatchVisibility, isItemHidden } from "../state/store";
import { FFDGizmo } from "./FFDGizmo";

// Wire three-mesh-bvh acceleration once on module load.
THREE.BufferGeometry.prototype.computeBoundsTree = computeBoundsTree;
THREE.BufferGeometry.prototype.disposeBoundsTree = disposeBoundsTree;
THREE.Mesh.prototype.raycast = acceleratedRaycast;

const ROLE_COLORS_LIGHT: Record<string, number> = {
  moving: 0x2563eb,
  fixed: 0x94a3b8,
  free: 0x0d9488,
  periodic: 0x7c3aed,
  symmetry: 0xd97706
};

const ROLE_COLORS_DARK: Record<string, number> = {
  moving: 0x3b82f6,
  fixed: 0x64748b,
  free: 0x14b8a6,
  periodic: 0x8b5cf6,
  symmetry: 0xf59e0b
};

const REF_POINT_RADIUS_PX = 6.0;
const PICK_MARKER_RADIUS_PX = 6.5;
const MEASURE_POINT_RADIUS_PX = 6.5;

function computeWorldPerPx(camera: THREE.PerspectiveCamera, point: THREE.Vector3, heightPx: number): number {
  const h = Math.max(1, heightPx);
  const dist = Math.max(1e-5, camera.position.distanceTo(point));
  return (2 * dist * Math.tan(THREE.MathUtils.degToRad(camera.fov) * 0.5)) / h;
}

function sjToRgb(sj: number): [number, number, number] {
  if (sj <= 0) return [1.0, 0.0, 0.83]; // bright magenta for inverted cells
  const t = Math.max(0, Math.min(1, sj));
  if (t < 0.5) {
    const u = t * 2;
    return [0.94, 0.27 + 0.55 * u, 0.27 - 0.1 * u];
  }
  const u = (t - 0.5) * 2;
  return [0.94 - 0.88 * u, 0.82 - 0.09 * u, 0.17 + 0.34 * u];
}

interface PatchEntry {
  zoneIndex: number;
  patchName: string;
  role: string;
  key: string;
  pickable: boolean;
  mesh: THREE.Mesh;
  edgeObject: THREE.LineSegments | THREE.Mesh;
  edgeGeometry: THREE.BufferGeometry | null; // null when shared directly with mesh geometry
  geometry: THREE.BufferGeometry;
}

const TOOL_MODE_LABELS: Record<ToolMode, string> = {
  orbit: "Orbit",
  select: "Select",
  pick_point: "Pick Point",
  pick_face: "Pick Face",
  measure: "Measure",
  gizmo: "Control Points"
};

const SURFACE_RENDER_LABELS: Record<SceneViewProps["renderMode"], string> = {
  surface: "Solid",
  surface_edges: "Surface with Edges",
  wireframe: "Wireframe"
};

export function SceneView(props: SceneViewProps) {
  const {
    theme,
    surface,
    liveCoords,
    obstacles,
    refGeom,
    ffd,
    ffdBlocks,
    activeFfdBlockIndex,
    cpCoords,
    liveBlockCpCoords,
    sliceData,
    sliceEnabled,
    renderMode,
    showFfd,
    showFfdControls,
    showObstacles,
    soloActiveFfd = false,
    readOnly = false,
    globalSurfaceMode,
    surfaceModes,
    hiddenKeys,
    selectedPatches,
    activePatchSelection,
    measurePoints,
    toolMode,
    selection,
    constraints,
    anyViolated,
    constraintsStale,
    cameraFitKey,
    ffdEditMode,
    tabKey,
    initialCamera,
    onCameraChange,
    onSelectPatch,
    onAddMeasurePoint,
    onToolMode,
    onPickHit,
    onClearPick,
    onSelectCp,
    onCpDelta,
    onCpDragEnd,
    onBaselineCpChange,
    onViewportContextMenu,
    onFitCamera,
    lastPick,
    evalMs,
    toastInfo
  } = props;

  const effectiveShowFfd = showFfdControls !== undefined ? showFfdControls : showFfd;
  const effectiveGizmoActive = !readOnly && toolMode === "gizmo";

  const containerRef = useRef<HTMLDivElement | null>(null);
  const [threeCtx, setThreeCtx] = useState<{
    scene: THREE.Scene;
    camera: THREE.PerspectiveCamera;
    renderer: THREE.WebGLRenderer;
    controls: OrbitControls;
  } | null>(null);

  const surfaceGroupRef = useRef<THREE.Group | null>(null);
  const obstacleGroupRef = useRef<THREE.Group | null>(null);
  const refGeomGroupRef = useRef<THREE.Group | null>(null);
  const refPointMeshesRef = useRef<THREE.Mesh[]>([]);
  const measureGroupRef = useRef<THREE.Group | null>(null);
  const measureMeshesRef = useRef<THREE.Mesh[]>([]);
  const sliceGroupRef = useRef<THREE.Group | null>(null);
  const gridRef = useRef<THREE.GridHelper | null>(null);
  const pickMarkerRef = useRef<THREE.Mesh | null>(null);
  const patchEntriesRef = useRef<PatchEntry[]>([]);
  const baseBoxRef = useRef<THREE.Box3>(new THREE.Box3());
  const hasMovingRef = useRef<boolean>(false);
  const lastFitKeyRef = useRef<number>(-1);
  const restoredTabKeyRef = useRef<string | undefined>(undefined);
  const initialCameraRef = useRef(initialCamera);
  initialCameraRef.current = initialCamera;

  const toolModeRef = useRef<ToolMode>(toolMode);
  toolModeRef.current = toolMode;
  const showFfdRef = useRef<boolean>(effectiveShowFfd);
  showFfdRef.current = effectiveShowFfd;
  const onPickRef = useRef(onPickHit);
  onPickRef.current = onPickHit;
  const onClearPickRef = useRef(onClearPick);
  onClearPickRef.current = onClearPick;
  const onSelectPatchRef = useRef(onSelectPatch);
  onSelectPatchRef.current = onSelectPatch;
  const onAddMeasureRef = useRef(onAddMeasurePoint);
  onAddMeasureRef.current = onAddMeasurePoint;
  const onToolModeRef = useRef(onToolMode);
  onToolModeRef.current = onToolMode;
  const onContextRef = useRef(onViewportContextMenu);
  onContextRef.current = onViewportContextMenu;
  const onCameraChangeRef = useRef(onCameraChange);
  onCameraChangeRef.current = onCameraChange;

  // Initialize Three.js WebGL2 renderer, camera, lights, grid, and OrbitControls.
  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;

    const scene = new THREE.Scene();
    scene.background = new THREE.Color(theme === "light" ? 0xeef1f6 : 0x14171c);

    const camera = new THREE.PerspectiveCamera(
      45,
      Math.max(1, el.clientWidth) / Math.max(1, el.clientHeight),
      1e-4,
      1e4
    );
    camera.position.set(1.5, 1.2, 1.8);

    const renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: "high-performance" });
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    renderer.setSize(el.clientWidth, el.clientHeight);
    renderer.domElement.className = "viewport-canvas";
    el.appendChild(renderer.domElement);

    const controls = new OrbitControls(camera, renderer.domElement);
    controls.enableDamping = true;
    controls.dampingFactor = 0.08;
    // Match CAD conventions: left-orbit, middle/right-pan (context menu opens on short right-click).
    controls.mouseButtons = {
      LEFT: THREE.MOUSE.ROTATE,
      MIDDLE: THREE.MOUSE.PAN,
      RIGHT: THREE.MOUSE.PAN
    };

    const onControlsEnd = () => {
      onCameraChangeRef.current?.({
        position: [camera.position.x, camera.position.y, camera.position.z],
        target: [controls.target.x, controls.target.y, controls.target.z]
      });
    };
    controls.addEventListener("end", onControlsEnd);

    scene.add(new THREE.HemisphereLight(0xf8fafc, 0x475569, 1.05));
    const dirLight1 = new THREE.DirectionalLight(0xffffff, 0.78);
    dirLight1.position.set(4, 6, 5);
    scene.add(dirLight1);
    const dirLight2 = new THREE.DirectionalLight(0xcbd5e1, 0.42);
    dirLight2.position.set(-4, -3, -5);
    scene.add(dirLight2);

    const grid = new THREE.GridHelper(
      4,
      16,
      theme === "light" ? 0xcbd3df : 0x2e3542,
      theme === "light" ? 0xdce2ea : 0x222833
    );
    scene.add(grid);
    gridRef.current = grid;

    const axes = new THREE.AxesHelper(0.35);
    scene.add(axes);

    const surfaceGroup = new THREE.Group();
    const obstacleGroup = new THREE.Group();
    const refGeomGroup = new THREE.Group();
    const measureGroup = new THREE.Group();
    const sliceGroup = new THREE.Group();
    scene.add(surfaceGroup, obstacleGroup, refGeomGroup, measureGroup, sliceGroup);
    surfaceGroupRef.current = surfaceGroup;
    obstacleGroupRef.current = obstacleGroup;
    refGeomGroupRef.current = refGeomGroup;
    measureGroupRef.current = measureGroup;
    sliceGroupRef.current = sliceGroup;

    // Unit sphere scaled each frame for constant screen-pixel marker size.
    const markerGeo = new THREE.SphereGeometry(1, 14, 12);
    const markerMat = new THREE.MeshBasicMaterial({ color: 0xb86b00 });
    const marker = new THREE.Mesh(markerGeo, markerMat);
    marker.visible = false;
    scene.add(marker);
    pickMarkerRef.current = marker;

    setThreeCtx({ scene, camera, renderer, controls });

    const resizeObserver = new ResizeObserver(() => {
      const w = Math.max(1, el.clientWidth);
      const h = Math.max(1, el.clientHeight);
      camera.aspect = w / h;
      camera.updateProjectionMatrix();
      renderer.setSize(w, h);
    });
    resizeObserver.observe(el);

    let raf = 0;
    const renderLoop = () => {
      controls.update();
      const hPx = renderer.domElement.clientHeight || 1;
      if (marker.visible) {
        marker.scale.setScalar(
          Math.max(1e-6, PICK_MARKER_RADIUS_PX * computeWorldPerPx(camera, marker.position, hPx))
        );
      }
      const refPts = refPointMeshesRef.current;
      for (let i = 0; i < refPts.length; i += 1) {
        const pt = refPts[i];
        pt.scale.setScalar(
          Math.max(1e-6, REF_POINT_RADIUS_PX * computeWorldPerPx(camera, pt.position, hPx))
        );
      }
      const measPts = measureMeshesRef.current;
      for (let i = 0; i < measPts.length; i += 1) {
        const mp = measPts[i];
        mp.scale.setScalar(
          Math.max(1e-6, MEASURE_POINT_RADIUS_PX * computeWorldPerPx(camera, mp.position, hPx))
        );
      }
      renderer.render(scene, camera);
      raf = window.requestAnimationFrame(renderLoop);
    };
    raf = window.requestAnimationFrame(renderLoop);

    const raycaster = new THREE.Raycaster();
    raycaster.firstHitOnly = true;
    const pointer = new THREE.Vector2();
    let rightDownX = 0;
    let rightDownY = 0;
    let rightDownValid = false;
    let leftDownX = 0;
    let leftDownY = 0;
    let leftDownValid = false;

    const toPointerNdc = (ev: PointerEvent | MouseEvent) => {
      const rect = renderer.domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
    };

    const refitPickableSurfaces = () => {
      const entries = patchEntriesRef.current.filter((e) => e.mesh.visible && e.pickable);
      for (const e of entries) {
        e.geometry.boundsTree?.refit?.();
      }
      return entries;
    };

    const openContextMenuAt = (ev: PointerEvent) => {
      if (!onContextRef.current) return;
      toPointerNdc(ev);
      let target: ViewportContextTarget = { kind: "empty" };

      // Priority: 1. CP spheres, 2. RefGeom markers, 3. Solid pickable patches, 4. Obstacles.
      if (showFfdRef.current) {
        const ffdGroup = scene.getObjectByName("ffd_lattice_group");
        if (ffdGroup && ffdGroup.visible) {
          const cpMeshes = ffdGroup.children.filter(
            (obj) => (obj as THREE.Mesh).isMesh && typeof obj.userData.cpIndex1Based === "number"
          );
          const cpHits = raycaster.intersectObjects(cpMeshes, false);
          if (cpHits.length > 0) {
            target = { kind: "cp", index: cpHits[0].object.userData.cpIndex1Based as number };
            onContextRef.current(target, ev.clientX, ev.clientY);
            return;
          }
        }
      }

      const refHits = raycaster.intersectObjects(refPointMeshesRef.current, false);
      if (refHits.length > 0 && typeof refHits[0].object.userData.refGeomName === "string") {
        target = { kind: "ref_geom", name: refHits[0].object.userData.refGeomName as string };
        onContextRef.current(target, ev.clientX, ev.clientY);
        return;
      }

      const entries = refitPickableSurfaces();
      if (entries.length > 0) {
        const surfHits = raycaster.intersectObjects(
          entries.map((e) => e.mesh),
          false
        );
        if (surfHits.length > 0) {
          const h = surfHits[0];
          const entry = entries.find((e) => e.mesh === h.object);
          if (entry) {
            const n = h.face ? h.face.normal.clone().normalize() : new THREE.Vector3(0, 0, 1);
            target = {
              kind: "patch",
              zoneIndex: entry.zoneIndex,
              patchName: entry.patchName,
              point: [h.point.x, h.point.y, h.point.z],
              normal: [n.x, n.y, n.z],
              faceIndex: h.faceIndex ?? 0
            };
            onContextRef.current(target, ev.clientX, ev.clientY);
            return;
          }
        }
      }

      const obsMeshes = obstacleGroup.children.filter((obj) => (obj as THREE.Mesh).isMesh);
      if (obsMeshes.length > 0) {
        const obsHits = raycaster.intersectObjects(obsMeshes, false);
        if (obsHits.length > 0 && typeof obsHits[0].object.userData.obstacleIndex === "number") {
          target = { kind: "obstacle", index: obsHits[0].object.userData.obstacleIndex as number };
          onContextRef.current(target, ev.clientX, ev.clientY);
          return;
        }
      }

      onContextRef.current(target, ev.clientX, ev.clientY);
    };

    const onPointerDown = (ev: PointerEvent) => {
      if (ev.button === 2) {
        rightDownX = ev.clientX;
        rightDownY = ev.clientY;
        rightDownValid = true;
        return;
      }
      if (ev.button === 0) {
        leftDownX = ev.clientX;
        leftDownY = ev.clientY;
        leftDownValid = true;
      }
      const mode = toolModeRef.current;
      if (ev.button !== 0 || (mode !== "pick_point" && mode !== "pick_face")) return;
      const entries = refitPickableSurfaces();
      if (entries.length === 0) {
        onClearPickRef.current?.();
        return;
      }
      toPointerNdc(ev);
      const hits = raycaster.intersectObjects(
        entries.map((e) => e.mesh),
        false
      );
      if (hits.length === 0) {
        onClearPickRef.current?.();
        return;
      }
      const h = hits[0];
      const entry = entries.find((e) => e.mesh === h.object);
      if (!entry) return;
      const n = h.face ? h.face.normal.clone().normalize() : new THREE.Vector3(0, 0, 1);
      onPickRef.current?.({
        mode: mode === "pick_face" ? "face" : "point",
        zoneIndex: entry.zoneIndex,
        patchName: entry.patchName,
        point: [h.point.x, h.point.y, h.point.z],
        normal: [n.x, n.y, n.z],
        faceIndex: h.faceIndex ?? 0
      });
    };

    const onWindowPointerUp = (ev: PointerEvent) => {
      // macOS right-drag pan fires contextmenu on mouseup; trigger custom menu ONLY on short right-click.
      if (ev.button === 2 && rightDownValid) {
        rightDownValid = false;
        if (Math.hypot(ev.clientX - rightDownX, ev.clientY - rightDownY) < 4) {
          openContextMenuAt(ev);
        }
        return;
      }
      if (ev.button === 0 && leftDownValid) {
        leftDownValid = false;
        if (Math.hypot(ev.clientX - leftDownX, ev.clientY - leftDownY) >= 4) return;
        const mode = toolModeRef.current;
        if (mode === "measure" && onAddMeasureRef.current) {
          const entries = refitPickableSurfaces();
          if (entries.length === 0) return;
          toPointerNdc(ev);
          const hits = raycaster.intersectObjects(
            entries.map((e) => e.mesh),
            false
          );
          if (hits.length > 0) {
            const p = hits[0].point;
            onAddMeasureRef.current([p.x, p.y, p.z]);
          }
          return;
        }
        if ((mode === "orbit" || mode === "select") && onSelectPatchRef.current) {
          const entries = refitPickableSurfaces();
          if (entries.length === 0) {
            if (mode === "select") onSelectPatchRef.current(null);
            return;
          }
          toPointerNdc(ev);
          const hits = raycaster.intersectObjects(
            entries.map((e) => e.mesh),
            false
          );
          if (hits.length === 0) {
            if (mode === "select") onSelectPatchRef.current(null);
            return;
          }
          const entry = entries.find((e) => e.mesh === hits[0].object);
          if (entry) {
            onSelectPatchRef.current({ zoneIndex: entry.zoneIndex, patchName: entry.patchName });
          } else if (mode === "select") {
            onSelectPatchRef.current(null);
          }
        }
      }
    };

    const onContextMenu = (ev: MouseEvent) => {
      // Unconditionally suppress native browser menu so right-drag pan stays seamless on macOS.
      ev.preventDefault();
    };

    const onKeyDown = (ev: KeyboardEvent) => {
      if (ev.key === "Escape") {
        onClearPickRef.current?.();
        if (toolModeRef.current === "pick_point" || toolModeRef.current === "pick_face") {
          onToolModeRef.current("orbit");
        }
      }
    };

    renderer.domElement.addEventListener("pointerdown", onPointerDown);
    renderer.domElement.addEventListener("contextmenu", onContextMenu);
    window.addEventListener("pointerup", onWindowPointerUp);
    window.addEventListener("keydown", onKeyDown);

    return () => {
      window.cancelAnimationFrame(raf);
      resizeObserver.disconnect();
      renderer.domElement.removeEventListener("pointerdown", onPointerDown);
      renderer.domElement.removeEventListener("contextmenu", onContextMenu);
      window.removeEventListener("pointerup", onWindowPointerUp);
      window.removeEventListener("keydown", onKeyDown);
      controls.removeEventListener("end", onControlsEnd);
      controls.dispose();
      const activeGrid = gridRef.current;
      if (activeGrid) {
        scene.remove(activeGrid);
        activeGrid.geometry.dispose();
        (Array.isArray(activeGrid.material) ? activeGrid.material : [activeGrid.material]).forEach((m) =>
          m.dispose()
        );
      }
      axes.geometry.dispose();
      (Array.isArray(axes.material) ? axes.material : [axes.material]).forEach((m) => m.dispose());
      markerGeo.dispose();
      markerMat.dispose();
      renderer.forceContextLoss();
      renderer.dispose();
      if (renderer.domElement.parentNode === el) {
        el.removeChild(renderer.domElement);
      }
      gridRef.current = null;
      setThreeCtx(null);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Synchronize light/dark viewport background & subtle grid colors.
  useEffect(() => {
    if (!threeCtx) return;
    threeCtx.scene.background = new THREE.Color(theme === "light" ? 0xeef1f6 : 0x14171c);
    const oldGrid = gridRef.current;
    if (oldGrid) {
      threeCtx.scene.remove(oldGrid);
      oldGrid.geometry.dispose();
      (Array.isArray(oldGrid.material) ? oldGrid.material : [oldGrid.material]).forEach((m) => m.dispose());
    }
    const nextGrid = new THREE.GridHelper(
      4,
      16,
      theme === "light" ? 0xcbd3df : 0x2e3542,
      theme === "light" ? 0xdce2ea : 0x222833
    );
    threeCtx.scene.add(nextGrid);
    gridRef.current = nextGrid;
  }, [theme, threeCtx]);

  const fitCamera = () => {
    if (!threeCtx || baseBoxRef.current.isEmpty()) return;
    const center = new THREE.Vector3();
    const size = new THREE.Vector3();
    baseBoxRef.current.getCenter(center);
    baseBoxRef.current.getSize(size);
    const radius = Math.max(1e-3, size.length() * 0.5);
    const dist = radius * 2.5;
    threeCtx.controls.target.copy(center);
    threeCtx.camera.position.set(center.x + dist * 0.75, center.y + dist * 0.6, center.z + dist * 0.85);
    threeCtx.camera.near = Math.max(1e-5, radius * 1e-3);
    threeCtx.camera.far = Math.max(10, radius * 60);
    threeCtx.camera.updateProjectionMatrix();
    threeCtx.controls.update();
    onFitCamera?.();
  };

  // Build role-colored surface patch meshes, true unsplit quad/tri edge overlays & BVH trees on MAG2 reload.
  useEffect(() => {
    const group = surfaceGroupRef.current;
    if (!group || !threeCtx) return;

    baseBoxRef.current.makeEmpty();
    hasMovingRef.current = false;

    if (surface) {
      const hasMoving = surface.zones.some((z) => z.meta.patches.some((p) => p.role === "moving"));
      hasMovingRef.current = hasMoving;
      const palette = theme === "light" ? ROLE_COLORS_LIGHT : ROLE_COLORS_DARK;
      const edgeColor = theme === "light" ? 0x1e293b : 0xcbd5e1;
      const nextEntries: PatchEntry[] = [];
      for (const zone of surface.zones) {
        const hasTrueEdges = zone.edgeIndices && zone.edgeIndices.length > 0;
        for (const patch of zone.meta.patches) {
          const posAttr = new THREE.BufferAttribute(zone.positions.slice(), 3);
          const subIdx = zone.indices.slice(patch.tri_start * 3, (patch.tri_start + patch.tri_count) * 3);
          const geo = new THREE.BufferGeometry();
          geo.setAttribute("position", posAttr);
          geo.setIndex(new THREE.BufferAttribute(subIdx, 1));
          geo.computeVertexNormals();
          geo.computeBoundingBox();
          geo.computeBoundingSphere();
          geo.computeBoundsTree?.();
          if (geo.boundingBox) baseBoxRef.current.union(geo.boundingBox);

          const roleColor = palette[patch.role] ?? 0x64748b;
          const mat = new THREE.MeshStandardMaterial({
            color: roleColor,
            roughness: 0.52,
            metalness: 0.12,
            side: THREE.DoubleSide,
            wireframe: false
          });
          const mesh = new THREE.Mesh(geo, mat);

          let edgeObject: THREE.LineSegments | THREE.Mesh;
          let edgeGeometry: THREE.BufferGeometry | null = null;
          if (
            hasTrueEdges &&
            typeof patch.edge_start === "number" &&
            typeof patch.edge_count === "number" &&
            patch.edge_start >= 0 &&
            patch.edge_count > 0 &&
            (patch.edge_start + patch.edge_count) * 2 <= zone.edgeIndices.length
          ) {
            // Share the exact position BufferAttribute so MAG1 updates deform edges automatically.
            edgeGeometry = new THREE.BufferGeometry();
            edgeGeometry.setAttribute("position", posAttr);
            const subEdges = zone.edgeIndices.slice(
              patch.edge_start * 2,
              (patch.edge_start + patch.edge_count) * 2
            );
            edgeGeometry.setIndex(new THREE.BufferAttribute(subEdges, 1));
            const edgeMat = new THREE.LineBasicMaterial({
              color: edgeColor,
              transparent: true,
              opacity: 0.36,
              depthWrite: false
            });
            edgeObject = new THREE.LineSegments(edgeGeometry, edgeMat);
          } else {
            // Legacy fallback when MAG2 zone omits unsplit edge buffer.
            const edgeMat = new THREE.MeshBasicMaterial({
              color: edgeColor,
              wireframe: true,
              transparent: true,
              opacity: 0.28,
              depthWrite: false
            });
            edgeObject = new THREE.Mesh(geo, edgeMat);
          }
          edgeObject.visible = false;
          edgeObject.raycast = () => undefined;

          group.add(mesh);
          group.add(edgeObject);
          nextEntries.push({
            zoneIndex: zone.meta.zone_index,
            patchName: patch.name,
            role: patch.role,
            key: `patch:${zone.meta.zone_index}:${patch.name}`,
            pickable: true,
            mesh,
            edgeObject,
            edgeGeometry,
            geometry: geo
          });
        }
      }
      patchEntriesRef.current = nextEntries;
    }

    return () => {
      for (const entry of patchEntriesRef.current) {
        entry.geometry.disposeBoundsTree?.();
        entry.geometry.dispose();
        entry.edgeGeometry?.dispose();
        (entry.mesh.material as THREE.Material).dispose();
        (entry.edgeObject.material as THREE.Material).dispose();
        group.remove(entry.mesh);
        group.remove(entry.edgeObject);
      }
      patchEntriesRef.current = [];
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [surface, threeCtx]);

  // Restore saved per-tab camera on mount / tabKey switch; auto-fit only if no saved camera exists.
  useEffect(() => {
    if (!threeCtx) return;
    if (restoredTabKeyRef.current === tabKey) return;
    const saved = initialCameraRef.current;
    if (saved) {
      restoredTabKeyRef.current = tabKey;
      threeCtx.camera.position.set(saved.position[0], saved.position[1], saved.position[2]);
      threeCtx.controls.target.set(saved.target[0], saved.target[1], saved.target[2]);
      threeCtx.camera.updateProjectionMatrix();
      threeCtx.controls.update();
      lastFitKeyRef.current = cameraFitKey;
    }
  }, [tabKey, threeCtx, cameraFitKey]);

  // Fit camera strictly when cameraFitKey increments (unless tab already restored a saved camera).
  useEffect(() => {
    if (!surface || !threeCtx) return;
    if (cameraFitKey === lastFitKeyRef.current) return;
    lastFitKeyRef.current = cameraFitKey;
    fitCamera();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cameraFitKey, surface, threeCtx]);

  // Apply live MAG1 vertex coordinate updates in-place (zero allocation per frame).
  useEffect(() => {
    for (const entry of patchEntriesRef.current) {
      const coords = liveCoords[entry.zoneIndex];
      if (!coords) continue;
      const attr = entry.geometry.getAttribute("position") as THREE.BufferAttribute;
      if (attr.array.length === coords.length) {
        (attr.array as Float32Array).set(coords);
        attr.needsUpdate = true;
        entry.geometry.computeVertexNormals();
        entry.geometry.computeBoundingSphere();
      }
    }
  }, [liveCoords, surface, threeCtx]);

  // Update 3-state visibility, Surface/Surface+Edges/Wireframe renderMode, theme color & selection.
  useEffect(() => {
    const palette = theme === "light" ? ROLE_COLORS_LIGHT : ROLE_COLORS_DARK;
    const edgeColor = theme === "light" ? 0x1e293b : 0xcbd5e1;
    const activeEdgeColor = theme === "light" ? 0x0284c7 : 0x38bdf8;
    const selectedKeySet = new Set(selectedPatches.map((p) => `patch:${p.zoneIndex}:${p.name}`));
    if (selection.kind === "patch") {
      selectedKeySet.add(`patch:${selection.zoneIndex}:${selection.name}`);
    }
    if (activePatchSelection) {
      selectedKeySet.add(`patch:${activePatchSelection.zoneIndex}:${activePatchSelection.patchName}`);
    }

    for (const entry of patchEntriesRef.current) {
      const mode: VisibilityMode = getPatchVisibility(
        globalSurfaceMode,
        surfaceModes,
        entry.zoneIndex,
        entry.patchName,
        hiddenKeys
      );
      const explicitOverride = surfaceModes[entry.key] !== undefined;
      const isSelected = selectedKeySet.has(entry.key);
      const mat = entry.mesh.material as THREE.MeshStandardMaterial;
      const edgeMat = entry.edgeObject.material as THREE.LineBasicMaterial | THREE.MeshBasicMaterial;
      mat.color.setHex(palette[entry.role] ?? 0x64748b);
      edgeMat.color.setHex(isSelected ? activeEdgeColor : edgeColor);

      const wantEdges = renderMode === "surface_edges";
      const wantWire = renderMode === "wireframe";
      mat.wireframe = wantWire;
      if (mat.polygonOffset !== wantEdges) {
        mat.polygonOffset = wantEdges;
        mat.polygonOffsetFactor = 1;
        mat.polygonOffsetUnits = 1;
        mat.needsUpdate = true;
      }

      if (mode === "hidden") {
        entry.mesh.visible = false;
        entry.edgeObject.visible = false;
        entry.pickable = false;
      } else if (mode === "ghost") {
        entry.mesh.visible = true;
        entry.edgeObject.visible = wantEdges || isSelected;
        edgeMat.opacity = isSelected ? 0.85 : 0.14;
        // Exclude ghost surfaces from raycast picking so interior geometry is directly clickable.
        entry.pickable = false;
        mat.transparent = true;
        mat.opacity = 0.16;
        mat.depthWrite = false;
      } else {
        entry.mesh.visible = true;
        entry.edgeObject.visible = wantEdges || isSelected;
        edgeMat.opacity = isSelected ? 0.85 : 0.36;
        entry.pickable = true;
        // Keep un-overridden fixed outer enclosures softly translucent when moving patches exist.
        const softFixed = !explicitOverride && hasMovingRef.current && entry.role === "fixed";
        mat.transparent = softFixed;
        mat.opacity = softFixed ? 0.3 : 1.0;
        mat.depthWrite = !softFixed;
      }

      mat.emissive.setHex(isSelected ? 0x1a5fb4 : 0x000000);
      mat.emissiveIntensity = isSelected ? 0.35 : 0.0;
    }
  }, [
    surface,
    threeCtx,
    theme,
    globalSurfaceMode,
    surfaceModes,
    hiddenKeys,
    renderMode,
    selection,
    selectedPatches,
    activePatchSelection
  ]);

  // Render translucent obstacle STL overlays (MAG3).
  useEffect(() => {
    const group = obstacleGroupRef.current;
    if (!group) return;
    if (showObstacles) {
      for (const [idxStr, obs] of Object.entries(obstacles)) {
        if (isItemHidden(hiddenKeys, `obstacle:${idxStr}`)) continue;
        const geo = new THREE.BufferGeometry();
        geo.setAttribute("position", new THREE.BufferAttribute(obs.positions.slice(), 3));
        geo.setIndex(new THREE.BufferAttribute(obs.indices.slice(), 1));
        geo.computeVertexNormals();
        const mat = new THREE.MeshStandardMaterial({
          color: obs.meta.mode === "contain_inside" ? 0x107c10 : 0xb86b00,
          transparent: true,
          opacity: 0.28,
          roughness: 0.4,
          side: THREE.DoubleSide,
          depthWrite: false
        });
        const mesh = new THREE.Mesh(geo, mat);
        mesh.userData = { obstacleIndex: parseInt(idxStr, 10) };
        group.add(mesh);
      }
    }
    return () => {
      while (group.children.length > 0) {
        const child = group.children[0] as THREE.Mesh;
        child.geometry.dispose();
        (child.material as THREE.Material).dispose();
        group.remove(child);
      }
    };
  }, [obstacles, showObstacles, hiddenKeys, threeCtx]);

  // Render reference geometry markers (unit sphere scaled to constant screen pixels) & axes.
  useEffect(() => {
    const group = refGeomGroupRef.current;
    if (!group) return;
    const pts: THREE.Mesh[] = [];
    const axisLen = baseBoxRef.current.isEmpty()
      ? 0.25
      : Math.max(0.05, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.25);
    for (const rg of refGeom) {
      if (isItemHidden(hiddenKeys, `ref:${rg.name}`)) continue;
      const isSelected = selection.kind === "ref_geom" && selection.name === rg.name;
      const color = isSelected ? 0x1a5fb4 : 0x107c10;
      const g = new THREE.SphereGeometry(1, 12, 10);
      const m = new THREE.MeshBasicMaterial({ color });
      const pt = new THREE.Mesh(g, m);
      pt.position.set(rg.origin[0], rg.origin[1], rg.origin[2]);
      pt.userData = { refGeomName: rg.name };
      group.add(pt);
      pts.push(pt);
      if (rg.kind === "axis" || rg.kind === "plane") {
        const p0 = new THREE.Vector3(...rg.origin);
        const dir = new THREE.Vector3(...rg.vector).normalize();
        const lg = new THREE.BufferGeometry().setFromPoints([
          p0.clone().addScaledVector(dir, -axisLen * 0.5),
          p0.clone().addScaledVector(dir, axisLen)
        ]);
        const lm = new THREE.LineBasicMaterial({ color });
        group.add(new THREE.Line(lg, lm));
      }
    }
    refPointMeshesRef.current = pts;
    return () => {
      refPointMeshesRef.current = [];
      while (group.children.length > 0) {
        const child = group.children[0] as THREE.Object3D;
        const maybe = child as { geometry?: THREE.BufferGeometry; material?: THREE.Material };
        maybe.geometry?.dispose();
        maybe.material?.dispose();
        group.remove(child);
      }
    };
  }, [refGeom, hiddenKeys, selection, threeCtx]);

  // Render 2-point measurement markers & connecting line segment.
  useEffect(() => {
    const group = measureGroupRef.current;
    if (!group) return;
    const pts: THREE.Mesh[] = [];
    const list = measurePoints ?? [];
    if (list.length > 0) {
      const mColor = theme === "light" ? 0xdc2626 : 0xf87171;
      for (const p of list.slice(0, 2)) {
        const g = new THREE.SphereGeometry(1, 14, 12);
        const m = new THREE.MeshBasicMaterial({ color: mColor, depthTest: false });
        const s = new THREE.Mesh(g, m);
        s.position.set(p[0], p[1], p[2]);
        s.renderOrder = 20;
        group.add(s);
        pts.push(s);
      }
      if (list.length >= 2) {
        const lg = new THREE.BufferGeometry().setFromPoints([
          new THREE.Vector3(list[0][0], list[0][1], list[0][2]),
          new THREE.Vector3(list[1][0], list[1][1], list[1][2])
        ]);
        const lm = new THREE.LineBasicMaterial({ color: mColor, depthTest: false });
        const line = new THREE.Line(lg, lm);
        line.renderOrder = 19;
        group.add(line);
      }
    }
    measureMeshesRef.current = pts;
    return () => {
      measureMeshesRef.current = [];
      while (group.children.length > 0) {
        const child = group.children[0] as THREE.Object3D;
        const maybe = child as { geometry?: THREE.BufferGeometry; material?: THREE.Material };
        maybe.geometry?.dispose();
        maybe.material?.dispose();
        group.remove(child);
      }
    };
  }, [measurePoints, theme, threeCtx]);

  // Render volume slice scaled-Jacobian heatmap (SJ <= 0 bright magenta).
  useEffect(() => {
    const group = sliceGroupRef.current;
    if (!group) return;
    if (sliceEnabled && sliceData && sliceData.n_tris > 0) {
      const geo = new THREE.BufferGeometry();
      const pos = new Float32Array(sliceData.positions);
      geo.setAttribute("position", new THREE.BufferAttribute(pos, 3));
      const colors = new Float32Array(sliceData.n_tris * 9);
      for (let t = 0; t < sliceData.n_tris; t += 1) {
        const [r, g, b] = sjToRgb(sliceData.sj_values[t] ?? 0);
        for (let v = 0; v < 3; v += 1) {
          const off = (t * 3 + v) * 3;
          colors[off] = r;
          colors[off + 1] = g;
          colors[off + 2] = b;
        }
      }
      geo.setAttribute("color", new THREE.BufferAttribute(colors, 3));
      const mat = new THREE.MeshBasicMaterial({
        vertexColors: true,
        side: THREE.DoubleSide
      });
      group.add(new THREE.Mesh(geo, mat));
    }
    return () => {
      while (group.children.length > 0) {
        const child = group.children[0] as THREE.Mesh;
        child.geometry.dispose();
        (child.material as THREE.Material).dispose();
        group.remove(child);
      }
    };
  }, [sliceEnabled, sliceData, threeCtx]);

  // Pick marker sphere position (constant screen-pixel scaling happens in renderLoop).
  useEffect(() => {
    const m = pickMarkerRef.current;
    if (!m) return;
    if (lastPick) {
      m.position.set(lastPick.point[0], lastPick.point[1], lastPick.point[2]);
      m.visible = true;
    } else {
      m.visible = false;
    }
  }, [lastPick, threeCtx]);

  const violatedMsgs = constraints.filter((c) => c.violated).map((c) => `${c.name}: ${c.message || "violated"}`);
  const showEvalTelemetry = !readOnly && effectiveShowFfd;

  return (
    <div className="viewport-wrap">
      <div ref={containerRef} style={{ width: "100%", height: "100%" }} />

      <FFDGizmo
        scene={threeCtx?.scene ?? null}
        camera={threeCtx?.camera ?? null}
        domElement={threeCtx?.renderer.domElement ?? null}
        orbitControls={threeCtx?.controls ?? null}
        ffd={ffd}
        ffdBlocks={ffdBlocks}
        activeFfdBlockIndex={activeFfdBlockIndex}
        cpCoords={cpCoords}
        liveBlockCpCoords={liveBlockCpCoords}
        visible={effectiveShowFfd}
        soloActiveFfd={soloActiveFfd}
        gizmoActive={effectiveGizmoActive}
        ffdEditMode={ffdEditMode}
        selectedCpIndex={selection.kind === "cp" ? selection.index : null}
        onSelectCp={onSelectCp}
        onCpDelta={onCpDelta}
        onCpDragEnd={onCpDragEnd}
        onBaselineCpChange={onBaselineCpChange}
      />

      {anyViolated && !constraintsStale && (
        <div className="violation-toast mono">
          VIOLATED — {violatedMsgs.slice(0, 2).join(" | ")}
        </div>
      )}

      {toastInfo && <div className="info-toast">{toastInfo}</div>}

      <div className="viewport-hud">
        <span>
          Mode: {TOOL_MODE_LABELS[toolMode]} | Surface: {SURFACE_RENDER_LABELS[renderMode]}
          {showEvalTelemetry ? ` | Eval: ${evalMs.toFixed(1)} ms` : ""}
          {showEvalTelemetry && constraintsStale ? " | Constraints: stale" : ""}
        </span>
        {lastPick && (
          <span style={{ display: "inline-flex", alignItems: "center", gap: 4, marginLeft: 6 }}>
            | Pick: {lastPick.patchName} ({lastPick.point.map((v) => v.toFixed(3)).join(", ")})
            <button
              className="hud-clear-btn"
              title="Clear picked point (Esc)"
              aria-label="Clear picked point"
              onClick={() => onClearPick?.()}
            >
              ×
            </button>
          </span>
        )}
      </div>
    </div>
  );
}
