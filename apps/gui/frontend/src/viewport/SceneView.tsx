import { useEffect, useRef, useState } from "react";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { acceleratedRaycast, computeBoundsTree, disposeBoundsTree } from "three-mesh-bvh";
import type {
  ConstraintTelemetry,
  FFDInfo,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PickedSurfaceHit,
  RefGeomItem,
  SelectionItem,
  SliceResponse,
  ToolMode,
  Vec3
} from "../api/types";
import { isItemHidden } from "../state/store";
import { FFDGizmo } from "./FFDGizmo";

// Wire three-mesh-bvh acceleration once on module load.
THREE.BufferGeometry.prototype.computeBoundsTree = computeBoundsTree;
THREE.BufferGeometry.prototype.disposeBoundsTree = disposeBoundsTree;
THREE.Mesh.prototype.raycast = acceleratedRaycast;

const ROLE_COLORS: Record<string, number> = {
  moving: 0x4b88c9,
  fixed: 0x64748b,
  periodic: 0x14b8a6,
  symmetry: 0xd97706,
  free: 0x94a3b8
};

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
  key: string;
  mesh: THREE.Mesh;
  geometry: THREE.BufferGeometry;
  triStart: number;
  triCount: number;
  sourceIndices: Uint32Array;
}

export interface SceneViewProps {
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  obstacles: Record<number, Mag3ObstacleMesh>;
  refGeom: RefGeomItem[];
  ffd: FFDInfo | null;
  cpCoords: Vec3[];
  sliceData: SliceResponse | null;
  sliceEnabled: boolean;
  wireframe: boolean;
  showFfd: boolean;
  showObstacles: boolean;
  hiddenKeys: Record<string, boolean>;
  toolMode: ToolMode;
  selection: SelectionItem;
  constraints: ConstraintTelemetry[];
  anyViolated: boolean;
  onToolMode: (m: ToolMode) => void;
  onToggleWireframe: () => void;
  onToggleSlice: () => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onSelectCp: (idx1Based: number) => void;
  onCpDelta: (idx1Based: number, delta: Vec3) => void;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
}

export function SceneView(props: SceneViewProps) {
  const {
    surface,
    liveCoords,
    obstacles,
    refGeom,
    ffd,
    cpCoords,
    sliceData,
    sliceEnabled,
    wireframe,
    showFfd,
    showObstacles,
    hiddenKeys,
    toolMode,
    selection,
    constraints,
    anyViolated,
    onToolMode,
    onToggleWireframe,
    onToggleSlice,
    onPickHit,
    onSelectCp,
    onCpDelta,
    lastPick,
    evalMs,
    toastInfo
  } = props;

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
  const sliceGroupRef = useRef<THREE.Group | null>(null);
  const pickMarkerRef = useRef<THREE.Mesh | null>(null);
  const patchEntriesRef = useRef<PatchEntry[]>([]);
  const baseBoxRef = useRef<THREE.Box3>(new THREE.Box3());
  const toolModeRef = useRef<ToolMode>(toolMode);
  toolModeRef.current = toolMode;
  const onPickRef = useRef(onPickHit);
  onPickRef.current = onPickHit;

  // Initialize Three.js WebGL2 renderer, camera, lights, grid, and OrbitControls.
  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;

    const scene = new THREE.Scene();
    scene.background = new THREE.Color(0x0f1217);

    const camera = new THREE.PerspectiveCamera(45, Math.max(1, el.clientWidth) / Math.max(1, el.clientHeight), 1e-4, 1e4);
    camera.position.set(1.5, 1.2, 1.8);

    const renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: "high-performance" });
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    renderer.setSize(el.clientWidth, el.clientHeight);
    renderer.domElement.className = "viewport-canvas";
    el.appendChild(renderer.domElement);

    const controls = new OrbitControls(camera, renderer.domElement);
    controls.enableDamping = true;
    controls.dampingFactor = 0.08;

    scene.add(new THREE.HemisphereLight(0xdbeafe, 0x1e293b, 0.95));
    const dirLight1 = new THREE.DirectionalLight(0xffffff, 0.85);
    dirLight1.position.set(4, 6, 5);
    scene.add(dirLight1);
    const dirLight2 = new THREE.DirectionalLight(0x93c5fd, 0.45);
    dirLight2.position.set(-4, -3, -5);
    scene.add(dirLight2);

    const grid = new THREE.GridHelper(4, 16, 0x262d38, 0x1a202c);
    scene.add(grid);
    const axes = new THREE.AxesHelper(0.35);
    scene.add(axes);

    const surfaceGroup = new THREE.Group();
    const obstacleGroup = new THREE.Group();
    const refGeomGroup = new THREE.Group();
    const sliceGroup = new THREE.Group();
    scene.add(surfaceGroup, obstacleGroup, refGeomGroup, sliceGroup);
    surfaceGroupRef.current = surfaceGroup;
    obstacleGroupRef.current = obstacleGroup;
    refGeomGroupRef.current = refGeomGroup;
    sliceGroupRef.current = sliceGroup;

    const markerGeo = new THREE.SphereGeometry(0.015, 14, 12);
    const markerMat = new THREE.MeshBasicMaterial({ color: 0xf59e0b });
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
      renderer.render(scene, camera);
      raf = window.requestAnimationFrame(renderLoop);
    };
    raf = window.requestAnimationFrame(renderLoop);

    // Accelerated BVH raycast picking on baseline/live surface patches.
    const raycaster = new THREE.Raycaster();
    raycaster.firstHitOnly = true;
    const pointer = new THREE.Vector2();
    const onPointerDown = (ev: PointerEvent) => {
      const mode = toolModeRef.current;
      if (ev.button !== 0 || (mode !== "pick_point" && mode !== "pick_face")) return;
      const entries = patchEntriesRef.current.filter((e) => e.mesh.visible);
      if (entries.length === 0) return;
      // Refit BVH lazily on pick so deformed surfaces stay raycast-accurate.
      for (const e of entries) {
        e.geometry.boundsTree?.refit?.();
      }
      const rect = renderer.domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, camera);
      const hits = raycaster.intersectObjects(entries.map((e) => e.mesh), false);
      if (hits.length === 0) return;
      const h = hits[0];
      const entry = entries.find((e) => e.mesh === h.object);
      if (!entry) return;
      const n = h.face ? h.face.normal.clone().normalize() : new THREE.Vector3(0, 0, 1);
      onPickRef.current({
        mode: mode === "pick_face" ? "face" : "point",
        zoneIndex: entry.zoneIndex,
        patchName: entry.patchName,
        point: [h.point.x, h.point.y, h.point.z],
        normal: [n.x, n.y, n.z],
        faceIndex: h.faceIndex ?? 0
      });
    };
    renderer.domElement.addEventListener("pointerdown", onPointerDown);

    return () => {
      window.cancelAnimationFrame(raf);
      resizeObserver.disconnect();
      renderer.domElement.removeEventListener("pointerdown", onPointerDown);
      controls.dispose();
      grid.geometry.dispose();
      (Array.isArray(grid.material) ? grid.material : [grid.material]).forEach((m) => m.dispose());
      axes.geometry.dispose();
      (Array.isArray(axes.material) ? axes.material : [axes.material]).forEach((m) => m.dispose());
      markerGeo.dispose();
      markerMat.dispose();
      renderer.dispose();
      if (renderer.domElement.parentNode === el) {
        el.removeChild(renderer.domElement);
      }
      setThreeCtx(null);
    };
  }, []);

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
  };

  // Build role-colored surface patch meshes & BVH trees whenever MAG2 surface reloads.
  useEffect(() => {
    const group = surfaceGroupRef.current;
    if (!group || !threeCtx) return;

    // Cleanly dispose previous geometries, materials, and BVH trees.
    for (const entry of patchEntriesRef.current) {
      entry.geometry.disposeBoundsTree?.();
      entry.geometry.dispose();
      (entry.mesh.material as THREE.Material).dispose();
      group.remove(entry.mesh);
    }
    patchEntriesRef.current = [];
    baseBoxRef.current.makeEmpty();

    if (surface) {
      const hasMoving = surface.zones.some((z) => z.meta.patches.some((p) => p.role === "moving"));
      const nextEntries: PatchEntry[] = [];
      for (const zone of surface.zones) {
        for (const patch of zone.meta.patches) {
          const subIdx = zone.indices.slice(patch.tri_start * 3, (patch.tri_start + patch.tri_count) * 3);
          const geo = new THREE.BufferGeometry();
          geo.setAttribute("position", new THREE.BufferAttribute(zone.positions.slice(), 3));
          geo.setIndex(new THREE.BufferAttribute(subIdx, 1));
          geo.computeVertexNormals();
          geo.computeBoundingBox();
          geo.computeBoundingSphere();
          geo.computeBoundsTree?.();
          if (geo.boundingBox) baseBoxRef.current.union(geo.boundingBox);

          const roleColor = ROLE_COLORS[patch.role] ?? 0x64748b;
          const translucentFixed = hasMoving && patch.role === "fixed";
          const mat = new THREE.MeshStandardMaterial({
            color: roleColor,
            roughness: 0.55,
            metalness: 0.15,
            side: THREE.DoubleSide,
            transparent: translucentFixed,
            opacity: translucentFixed ? 0.22 : 1.0,
            depthWrite: !translucentFixed,
            wireframe: false
          });
          const mesh = new THREE.Mesh(geo, mat);
          group.add(mesh);
          nextEntries.push({
            zoneIndex: zone.meta.zone_index,
            patchName: patch.name,
            key: `patch:${zone.meta.zone_index}:${patch.name}`,
            mesh,
            geometry: geo,
            triStart: patch.tri_start,
            triCount: patch.tri_count,
            sourceIndices: subIdx
          });
        }
      }
      patchEntriesRef.current = nextEntries;
      fitCamera();
    }

    return () => {
      for (const entry of patchEntriesRef.current) {
        entry.geometry.disposeBoundsTree?.();
        entry.geometry.dispose();
        (entry.mesh.material as THREE.Material).dispose();
        group.remove(entry.mesh);
      }
      patchEntriesRef.current = [];
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [surface, threeCtx]);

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
  }, [liveCoords]);

  // Update patch visibility, wireframe toggle, and selection highlight.
  useEffect(() => {
    for (const entry of patchEntriesRef.current) {
      entry.mesh.visible = !isItemHidden(hiddenKeys, entry.key);
      const mat = entry.mesh.material as THREE.MeshStandardMaterial;
      mat.wireframe = wireframe;
      const isSelected =
        selection.kind === "patch" &&
        selection.zoneIndex === entry.zoneIndex &&
        selection.name === entry.patchName;
      mat.emissive.setHex(isSelected ? 0x1d4ed8 : 0x000000);
      mat.emissiveIntensity = isSelected ? 0.35 : 0.0;
    }
  }, [hiddenKeys, wireframe, selection]);

  // Render translucent obstacle STL overlays (MAG3).
  useEffect(() => {
    const group = obstacleGroupRef.current;
    if (!group) return;
    while (group.children.length > 0) {
      const child = group.children[0] as THREE.Mesh;
      child.geometry.dispose();
      (child.material as THREE.Material).dispose();
      group.remove(child);
    }
    if (showObstacles) {
      for (const [idxStr, obs] of Object.entries(obstacles)) {
        if (isItemHidden(hiddenKeys, `obstacle:${idxStr}`)) continue;
        const geo = new THREE.BufferGeometry();
        geo.setAttribute("position", new THREE.BufferAttribute(obs.positions.slice(), 3));
        geo.setIndex(new THREE.BufferAttribute(obs.indices.slice(), 1));
        geo.computeVertexNormals();
        const mat = new THREE.MeshStandardMaterial({
          color: obs.meta.mode === "contain_inside" ? 0x10b981 : 0xf59e0b,
          transparent: true,
          opacity: 0.28,
          roughness: 0.4,
          side: THREE.DoubleSide,
          depthWrite: false
        });
        group.add(new THREE.Mesh(geo, mat));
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
  }, [obstacles, showObstacles, hiddenKeys]);

  // Render reference geometry markers/axes.
  useEffect(() => {
    const group = refGeomGroupRef.current;
    if (!group) return;
    while (group.children.length > 0) {
      const child = group.children[0] as THREE.Object3D;
      const maybe = child as { geometry?: THREE.BufferGeometry; material?: THREE.Material };
      maybe.geometry?.dispose();
      maybe.material?.dispose();
      group.remove(child);
    }
    const radius = baseBoxRef.current.isEmpty()
      ? 0.02
      : Math.max(1e-4, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.015);
    for (const rg of refGeom) {
      if (isItemHidden(hiddenKeys, `ref:${rg.name}`)) continue;
      const isSelected = selection.kind === "ref_geom" && selection.name === rg.name;
      const color = isSelected ? 0x3b82f6 : 0x10b981;
      const g = new THREE.SphereGeometry(radius, 12, 10);
      const m = new THREE.MeshBasicMaterial({ color });
      const pt = new THREE.Mesh(g, m);
      pt.position.set(rg.origin[0], rg.origin[1], rg.origin[2]);
      group.add(pt);
      if (rg.kind === "axis" || rg.kind === "plane") {
        const len = radius * 14;
        const p0 = new THREE.Vector3(...rg.origin);
        const dir = new THREE.Vector3(...rg.vector).normalize();
        const lg = new THREE.BufferGeometry().setFromPoints([
          p0.clone().addScaledVector(dir, -len * 0.5),
          p0.clone().addScaledVector(dir, len)
        ]);
        const lm = new THREE.LineBasicMaterial({ color });
        group.add(new THREE.Line(lg, lm));
      }
    }
    return () => {
      while (group.children.length > 0) {
        const child = group.children[0] as THREE.Object3D;
        const maybe = child as { geometry?: THREE.BufferGeometry; material?: THREE.Material };
        maybe.geometry?.dispose();
        maybe.material?.dispose();
        group.remove(child);
      }
    };
  }, [refGeom, hiddenKeys, selection]);

  // Render volume slice scaled-Jacobian heatmap (SJ <= 0 bright magenta).
  useEffect(() => {
    const group = sliceGroupRef.current;
    if (!group) return;
    while (group.children.length > 0) {
      const child = group.children[0] as THREE.Mesh;
      child.geometry.dispose();
      (child.material as THREE.Material).dispose();
      group.remove(child);
    }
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
  }, [sliceEnabled, sliceData]);

  // Pick marker sphere.
  useEffect(() => {
    const m = pickMarkerRef.current;
    if (!m) return;
    if (lastPick) {
      m.position.set(lastPick.point[0], lastPick.point[1], lastPick.point[2]);
      const scale = baseBoxRef.current.isEmpty()
        ? 1.0
        : Math.max(0.05, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.6);
      m.scale.setScalar(scale);
      m.visible = true;
    } else {
      m.visible = false;
    }
  }, [lastPick]);

  const violatedMsgs = constraints.filter((c) => c.violated).map((c) => `${c.name}: ${c.message || "violated"}`);

  return (
    <div className="viewport-wrap">
      <div ref={containerRef} style={{ width: "100%", height: "100%" }} />

      <FFDGizmo
        scene={threeCtx?.scene ?? null}
        camera={threeCtx?.camera ?? null}
        domElement={threeCtx?.renderer.domElement ?? null}
        orbitControls={threeCtx?.controls ?? null}
        ffd={ffd}
        cpCoords={cpCoords}
        visible={showFfd}
        gizmoActive={toolMode === "gizmo"}
        selectedCpIndex={selection.kind === "cp" ? selection.index : null}
        onSelectCp={onSelectCp}
        onCpDelta={onCpDelta}
      />

      {anyViolated && (
        <div className="violation-toast mono">
          VIOLATED — {violatedMsgs.slice(0, 2).join(" | ")}
        </div>
      )}

      {toastInfo && <div className="info-toast">{toastInfo}</div>}

      <div className="viewport-hud">
        Mode: {toolMode} | Eval: {evalMs.toFixed(1)} ms
        {lastPick ? ` | Pick: ${lastPick.patchName} (${lastPick.point.map((v) => v.toFixed(3)).join(", ")})` : ""}
      </div>

      <div className="tool-pill">
        <button className={`tool-btn ${toolMode === "orbit" ? "active" : ""}`} onClick={() => onToolMode("orbit")}>
          Orbit
        </button>
        <button
          className={`tool-btn ${toolMode === "pick_point" ? "active" : ""}`}
          onClick={() => onToolMode("pick_point")}
        >
          Pick Point
        </button>
        <button
          className={`tool-btn ${toolMode === "pick_face" ? "active" : ""}`}
          onClick={() => onToolMode("pick_face")}
        >
          Pick Face
        </button>
        <button className={`tool-btn ${toolMode === "gizmo" ? "active" : ""}`} onClick={() => onToolMode("gizmo")}>
          Gizmo
        </button>
        <button className={`tool-btn ${wireframe ? "active" : ""}`} onClick={onToggleWireframe}>
          Wireframe
        </button>
        <button className={`tool-btn ${sliceEnabled ? "active" : ""}`} onClick={onToggleSlice}>
          Slice
        </button>
        <button className="tool-btn" onClick={fitCamera}>
          Reset View
        </button>
      </div>
    </div>
  );
}
