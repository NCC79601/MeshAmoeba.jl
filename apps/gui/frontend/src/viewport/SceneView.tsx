import { useEffect, useRef, useState } from "react";
import * as THREE from "three";
import { Line2 } from "three/examples/jsm/lines/Line2.js";
import { LineGeometry } from "three/examples/jsm/lines/LineGeometry.js";
import { LineMaterial } from "three/examples/jsm/lines/LineMaterial.js";
import { CadTrackballControls } from "./CadTrackballControls";
import { acceleratedRaycast, computeBoundsTree, disposeBoundsTree } from "three-mesh-bvh";
import type {
  Ffd2dPreviewData,
  PeriodicGhostPreview,
  SceneViewProps,
  SelectedPatchRef,
  ThemeMode,
  ToolMode,
  Vec3,
  VisibilityMode,
  ViewportContextTarget
} from "../api/types";
import { getPatchVisibility, isItemHidden } from "../state/store";
import { FFDGizmo } from "./FFDGizmo";
import { ViewCube } from "./ViewCube";
import { deform2DMeridionalCurve, meridionalFrameFromAxis } from "./bsplineEval";

// Wire three-mesh-bvh acceleration once on module load.
THREE.BufferGeometry.prototype.computeBoundsTree = computeBoundsTree;
THREE.BufferGeometry.prototype.disposeBoundsTree = disposeBoundsTree;
THREE.Mesh.prototype.raycast = acceleratedRaycast;

import { getPatchKindColor } from "../theme/cadTheme";

function patchKindColorHex(kind: string, motion: string, theme: ThemeMode): number {
  const css = getPatchKindColor(kind, motion, theme);
  if (kind === "boundary" && motion === "fixed" && theme === "light") return 0xcbd5e1;
  if (kind === "boundary" && motion === "fixed" && theme === "dark") return 0x475569;
  if (kind === "boundary" && motion === "free" && theme === "light") return 0x60a5fa;
  return parseInt(css.replace("#", ""), 16);
}

const PATCH_PALETTE_LIGHT: number[] = [
  0x3b82f6, // Blue
  0x60a5fa, // Sky
  0x8b5cf6, // Violet
  0xf59e0b, // Amber
  0xec4899, // Pink
  0x06b6d4, // Cyan
  0xf97316, // Coral
  0x6366f1, // Indigo
  0x84cc16, // Lime
  0x14b8a6, // Aqua
  0xeab308, // Gold
  0xa855f7, // Purple
  0xf43f5e, // Rose
  0x0ea5e9, // Cerulean
  0x94a3b8, // Slate
  0x22c55e // Emerald
];

const PATCH_PALETTE_DARK: number[] = [
  0x60a5fa,
  0x38bdf8,
  0xa78bfa,
  0xfbbf24,
  0xf472b6,
  0x22d3ee,
  0xfb923c,
  0x818cf8,
  0xa3e635,
  0x2dd4bf,
  0xfacc15,
  0xc084fc,
  0xfb7185,
  0x7dd3fc,
  0x94a3b8,
  0x4ade80
];

/**
 * Spherical linear interpolation between two unit directions around the origin,
 * with a deterministic orthogonal rotation axis for antipodal (`dot < -0.999`) views.
 */
export function slerpDirection(
  startDir: THREE.Vector3,
  endDir: THREE.Vector3,
  t: number,
  out: THREE.Vector3 = new THREE.Vector3()
): THREE.Vector3 {
  const s = startDir.clone().normalize();
  const e = endDir.clone().normalize();
  const dot = Math.max(-1, Math.min(1, s.dot(e)));
  if (dot > 0.9999) {
    return out.copy(s).lerp(e, t).normalize();
  }
  if (dot < -0.999) {
    const ref = Math.abs(s.y) < 0.9 ? new THREE.Vector3(0, 1, 0) : new THREE.Vector3(1, 0, 0);
    const axis = new THREE.Vector3().crossVectors(s, ref).normalize();
    return out.copy(s).applyAxisAngle(axis, Math.PI * t).normalize();
  }
  const omega = Math.acos(dot);
  const sinO = Math.sin(omega);
  const w0 = Math.sin((1 - t) * omega) / sinO;
  const w1 = Math.sin(t * omega) / sinO;
  return out
    .set(s.x * w0 + e.x * w1, s.y * w0 + e.y * w1, s.z * w0 + e.z * w1)
    .normalize();
}

function buildFadeAxesGroup(length: number, theme: ThemeMode): THREE.Group {
  const group = new THREE.Group();
  group.name = "fade_axes_group";
  group.renderOrder = 2;
  const segs = 16;
  const defs: Array<{ dir: Vec3; color: number }> =
    theme === "light"
      ? [
          { dir: [1, 0, 0], color: 0xdc2626 },
          { dir: [0, 1, 0], color: 0x16a34a },
          { dir: [0, 0, 1], color: 0x2563eb }
        ]
      : [
          { dir: [1, 0, 0], color: 0xf87171 },
          { dir: [0, 1, 0], color: 0x4ade80 },
          { dir: [0, 0, 1], color: 0x60a5fa }
        ];
  const vertShader = `
    attribute float aAlpha;
    varying float vAlpha;
    void main() {
      vAlpha = aAlpha;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  `;
  const fragShader = `
    uniform vec3 uColor;
    varying float vAlpha;
    void main() {
      gl_FragColor = vec4(uColor, vAlpha);
    }
  `;
  for (const def of defs) {
    const pos = new Float32Array((segs + 1) * 3);
    const alphas = new Float32Array(segs + 1);
    for (let i = 0; i <= segs; i += 1) {
      const t = i / segs;
      pos[i * 3] = def.dir[0] * length * t;
      pos[i * 3 + 1] = def.dir[1] * length * t;
      pos[i * 3 + 2] = def.dir[2] * length * t;
      alphas[i] = 1.0 - t;
    }
    const geo = new THREE.BufferGeometry();
    geo.setAttribute("position", new THREE.BufferAttribute(pos, 3));
    geo.setAttribute("aAlpha", new THREE.BufferAttribute(alphas, 1));
    const mat = new THREE.ShaderMaterial({
      uniforms: { uColor: { value: new THREE.Color(def.color) } },
      vertexShader: vertShader,
      fragmentShader: fragShader,
      transparent: true,
      depthWrite: false
    });
    const line = new THREE.Line(geo, mat);
    line.renderOrder = 2;
    group.add(line);
  }
  return group;
}

function disposeObjectGroup(group: THREE.Group): void {
  while (group.children.length > 0) {
    const child = group.children[0] as THREE.Object3D;
    const maybe = child as {
      geometry?: THREE.BufferGeometry;
      material?: THREE.Material | THREE.Material[];
    };
    maybe.geometry?.dispose();
    if (maybe.material) {
      (Array.isArray(maybe.material) ? maybe.material : [maybe.material]).forEach((m) =>
        m.dispose()
      );
    }
    group.remove(child);
  }
}

export function getPatchColorHex(index: number, theme: ThemeMode): number {
  const palette = theme === "light" ? PATCH_PALETTE_LIGHT : PATCH_PALETTE_DARK;
  const i = ((Math.floor(index) % palette.length) + palette.length) % palette.length;
  return palette[i];
}

export function getPatchColorCss(index: number, theme: ThemeMode): string {
  return `#${getPatchColorHex(index, theme).toString(16).padStart(6, "0")}`;
}

const REF_POINT_RADIUS_PX = 6.0;
const PICK_MARKER_RADIUS_PX = 6.5;
const MEASURE_POINT_RADIUS_PX = 6.5;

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

export function computeAdaptiveClipPlanes(
  targetDist: number,
  distToCenter: number,
  radius: number
): { near: number; far: number } {
  const td = Math.max(1e-4, targetDist);
  const r = Math.max(1e-3, radius);
  const safeNearFromSphere = distToCenter - r * 2.5;
  const near = Math.max(r * 1e-4, Math.min(td * 0.25, Math.max(td * 0.02, safeNearFromSphere)));
  const far = Math.max(near * 20, distToCenter + r * 4.0, td * 10);
  return { near, far };
}

function syncOrthoFrustum(
  ortho: THREE.OrthographicCamera,
  persp: THREE.PerspectiveCamera,
  target: THREE.Vector3,
  width: number,
  height: number,
  sceneRadius = 0
): void {
  const dist = Math.max(1e-4, persp.position.distanceTo(target));
  const halfH = dist * Math.tan(THREE.MathUtils.degToRad(persp.fov * 0.5));
  const aspect = Math.max(0.1, width / Math.max(1, height));
  ortho.left = -halfH * aspect;
  ortho.right = halfH * aspect;
  ortho.top = halfH;
  ortho.bottom = -halfH;
  ortho.zoom = 1;
  const halfDepth = Math.max(1.0, sceneRadius * 6.0, dist * 4.0);
  ortho.near = -halfDepth;
  ortho.far = halfDepth;
  ortho.updateProjectionMatrix();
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

interface Mag2ZoneForEdges {
  indices: Uint32Array;
  edgeIndices: Uint32Array;
  featureEdgeIndices?: Uint32Array;
  meta: {
    patches: Array<{
      tri_start: number;
      tri_count: number;
      edge_start?: number;
      edge_count?: number;
    }>;
  };
}

/**
 * Extract feature edges: prefer backend-supplied raw CGNS patch boundaries union
 * CGNS BAR_2 feature edges; otherwise fall back to inter-patch boundary edges only
 * (no angle-based crease heuristic).
 */
function extractZoneFeatureEdgePairs(zone: Mag2ZoneForEdges): number[] {
  if (zone.featureEdgeIndices && zone.featureEdgeIndices.length >= 2) {
    return Array.from(zone.featureEdgeIndices);
  }
  const edgePatchMap = new Map<string, number>();
  const sharedPairs: number[] = [];
  const seenShared = new Set<string>();
  const hasEdges = Boolean(zone.edgeIndices && zone.edgeIndices.length > 0);
  for (let pi = 0; pi < zone.meta.patches.length; pi += 1) {
    const patch = zone.meta.patches[pi];
    const addEdge = (a: number, b: number) => {
      const lo = a < b ? a : b;
      const hi = a < b ? b : a;
      const k = `${lo}:${hi}`;
      const prev = edgePatchMap.get(k);
      if (prev === undefined) {
        edgePatchMap.set(k, pi);
      } else if (prev !== pi && !seenShared.has(k)) {
        seenShared.add(k);
        sharedPairs.push(lo, hi);
      }
    };
    if (
      hasEdges &&
      typeof patch.edge_start === "number" &&
      typeof patch.edge_count === "number" &&
      patch.edge_start >= 0 &&
      patch.edge_count > 0 &&
      (patch.edge_start + patch.edge_count) * 2 <= zone.edgeIndices.length
    ) {
      const start = patch.edge_start * 2;
      const end = start + patch.edge_count * 2;
      for (let i = start; i < end; i += 2) {
        addEdge(zone.edgeIndices[i], zone.edgeIndices[i + 1]);
      }
    } else {
      const start = patch.tri_start * 3;
      const end = start + patch.tri_count * 3;
      for (let i = start; i < end; i += 3) {
        const a = zone.indices[i];
        const b = zone.indices[i + 1];
        const c = zone.indices[i + 2];
        addEdge(a, b);
        addEdge(b, c);
        addEdge(c, a);
      }
    }
  }
  return sharedPairs;
}

import {
  buildCreaseSplitGeometry,
  DEFAULT_CREASE_ANGLE_DEG,
  syncCreaseSplitPositions
} from "./creaseNormals";

interface PatchEntry {
  zoneIndex: number;
  patchName: string;
  kind: string;
  motion: string;
  globalPatchIndex: number;
  key: string;
  pickable: boolean;
  mesh: THREE.Mesh;
  edgeObject: THREE.LineSegments | THREE.Mesh;
  edgeGeometry: THREE.BufferGeometry | null; // null when shared directly with mesh geometry
  geometry: THREE.BufferGeometry;
  srcVertMap: Uint32Array;
}

export function classifyWheelGesture(
  ev: {
    ctrlKey: boolean;
    shiftKey: boolean;
    deltaMode: number;
    deltaX: number;
    deltaY: number;
  },
  inTrackpadInertia = false
): "zoom" | "orbit" | "pan" {
  if (ev.ctrlKey || ev.deltaMode !== 0) {
    return "zoom";
  }
  const isMouseWheelTick =
    !inTrackpadInertia &&
    ev.deltaX === 0 &&
    Number.isInteger(ev.deltaY) &&
    Math.abs(ev.deltaY) >= 100 &&
    Math.abs(ev.deltaY) % 120 === 0;
  if (isMouseWheelTick) {
    return "zoom";
  }
  return ev.shiftKey ? "pan" : "orbit";
}

function buildPitchMatrices(
  preview: PeriodicGhostPreview
): [THREE.Matrix4, THREE.Matrix4] | null {
  if (preview.type === "rotational") {
    const nBlades = preview.n_blades ?? 0;
    if (!Number.isFinite(nBlades) || nBlades < 1) return null;
    const angle = (2 * Math.PI) / nBlades;
    const origin = preview.origin ?? [0, 0, 0];
    const axisArr = preview.axis ?? [0, 0, 1];
    const axis = new THREE.Vector3(axisArr[0], axisArr[1], axisArr[2]);
    if (axis.lengthSq() < 1e-12) return null;
    axis.normalize();
    const mkRot = (theta: number) => {
      const tNeg = new THREE.Matrix4().makeTranslation(-origin[0], -origin[1], -origin[2]);
      const rot = new THREE.Matrix4().makeRotationAxis(axis, theta);
      const tPos = new THREE.Matrix4().makeTranslation(origin[0], origin[1], origin[2]);
      return tPos.multiply(rot).multiply(tNeg);
    };
    return [mkRot(angle), mkRot(-angle)];
  }
  const pv = preview.pitch_vector;
  if (!pv) return null;
  if (pv[0] * pv[0] + pv[1] * pv[1] + pv[2] * pv[2] < 1e-12) return null;
  return [
    new THREE.Matrix4().makeTranslation(pv[0], pv[1], pv[2]),
    new THREE.Matrix4().makeTranslation(-pv[0], -pv[1], -pv[2])
  ];
}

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
    periodicGhostPreview = null,
    showBsplineOutline = true,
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
    projectionMode = "perspective",
    showGrid = true,
    showAxes = true,
    showFeatureEdges = true,
    meridionalSliceThetaDeg = 90,
    meridionalFlowpath = null,
    showMeridionalHalfPlane = false,
    showMeridionalFlowpath = true,
    showMeridionalAutoCurves = true,
    alignMeridionalTrigger = 0,
    surfaceColorMode = "role",
    xrayUnselectedOnSelect = false,
    boxSelectTarget = "patch",
    negativeCells = null,
    showNegativeCells = true,
    cpStatusMap,
    referenceAxis = null,
    cylindricalFrame = null,
    isCurvilinearParamSpace = false,
    selectedCpIndices,
    gizmoTransformMode = "translate",
    selectionBoxMode = "aabb",
    show2dFfdIn3d = false,
    ffd2dPreviews,
    brushSelect = true,
    layerEditMode = "none",
    onInsertLayer,
    onDeleteLayer,
    hoveredClampFace = null,
    showClampFaceLabels = false,
    coverageOverlay = null,
    gridPlane,
    navInputMode,
    onFitVisibleTrigger = 0,
    onHomeViewTrigger = 0,
    tabKey,
    initialCamera,
    onCameraChange,
    onSelectPatch,
    onSelectPatches,
    onTogglePatchSelection,
    onEmptyViewportClick,
    onAddMeasurePoint,
    onToolMode,
    onPickHit,
    onClearPick,
    onSelectCp,
    onSelectCpIndices,
    onCpDelta,
    onCpDragEnd,
    onCpsBatchDelta,
    onCpsBatchDragEnd,
    onBaselineCpChange,
    onBaselineCpsBatchChange,
    onCp2dDragEnd,
    onCps2dBatchDragEnd,
    onBaselineCp2dChange,
    onBaselineCp2dBatchChange,
    onViewportContextMenu,
    onFitCamera,
    lastPick,
    toastInfo
  } = props;

  const effectiveShowFfd = showFfdControls !== undefined ? showFfdControls : showFfd;
  const effectiveGizmoActive = !readOnly && toolMode === "gizmo";

  const containerRef = useRef<HTMLDivElement | null>(null);
  const [threeCtx, setThreeCtx] = useState<{
    scene: THREE.Scene;
    perspCamera: THREE.PerspectiveCamera;
    orthoCamera: THREE.OrthographicCamera;
    renderer: THREE.WebGLRenderer;
    controls: CadTrackballControls;
  } | null>(null);
  const [activeCamera, setActiveCamera] = useState<THREE.Camera | null>(null);
  const [marquee, setMarquee] = useState<{ x1: number; y1: number; x2: number; y2: number } | null>(
    null
  );

  const activeCameraRef = useRef<THREE.Camera | null>(null);
  const lastAppliedCamRef = useRef<typeof initialCamera>(undefined);
  const cameraAnimRef = useRef<{
    startQuat: THREE.Quaternion;
    endQuat: THREE.Quaternion;
    radius: number;
    startTime: number;
    durationMs: number;
  } | null>(null);

  const surfaceGroupRef = useRef<THREE.Group | null>(null);
  const obstacleGroupRef = useRef<THREE.Group | null>(null);
  const refGeomGroupRef = useRef<THREE.Group | null>(null);
  const refPointMeshesRef = useRef<THREE.Mesh[]>([]);
  const refAxisGroupRef = useRef<THREE.Group | null>(null);
  const ffd2dPreviewGroupRef = useRef<THREE.Group | null>(null);
  const featureEdgesGroupRef = useRef<THREE.Group | null>(null);
  const measureGroupRef = useRef<THREE.Group | null>(null);
  const measureMeshesRef = useRef<THREE.Mesh[]>([]);
  const sliceGroupRef = useRef<THREE.Group | null>(null);
  const negativeCellsGroupRef = useRef<THREE.Group | null>(null);
  const periodicGhostGroupRef = useRef<THREE.Group | null>(null);
  const coverageGroupRef = useRef<THREE.Group | null>(null);
  const pivotMarkerRef = useRef<THREE.Group | null>(null);
  const gridRef = useRef<THREE.GridHelper | null>(null);
  const zoomToBoxActiveRef = useRef<boolean>(false);
  const [navMenu, setNavMenu] = useState<{
    x: number;
    y: number;
    hitPoint: Vec3 | null;
  } | null>(null);
  const [gridPlanePref, setGridPlanePref] = useState<"xy" | "xz" | "yz" | "off">(() => {
    try {
      const saved = window.localStorage.getItem("mesh_amoeba_grid_plane");
      if (saved === "xy" || saved === "xz" || saved === "yz" || saved === "off") return saved;
    } catch {
      // ignore storage errors
    }
    return "xz";
  });
  const [navInputPref, setNavInputPref] = useState<"auto" | "mouse" | "trackpad">(() => {
    try {
      const saved = window.localStorage.getItem("mesh_amoeba_nav_input");
      if (saved === "auto" || saved === "mouse" || saved === "trackpad") return saved;
    } catch {
      // ignore storage errors
    }
    return "auto";
  });
  const effectiveGridPlane = gridPlane ?? gridPlanePref;
  const effectiveNavInput = navInputMode ?? navInputPref;
  const lastFitVisibleTriggerRef = useRef<number>(onFitVisibleTrigger);
  const lastHomeTriggerRef = useRef<number>(onHomeViewTrigger);
  const axesRef = useRef<THREE.Group | null>(null);
  const pickMarkerRef = useRef<THREE.Mesh | null>(null);
  const patchEntriesRef = useRef<PatchEntry[]>([]);
  const zonePosAttrsRef = useRef<Map<number, THREE.BufferAttribute>>(new Map());
  const baseBoxRef = useRef<THREE.Box3>(new THREE.Box3());
  const hasMovingRef = useRef<boolean>(false);
  const lastFitKeyRef = useRef<number>(-1);
  const restoredTabKeyRef = useRef<string | undefined>(undefined);
  const initialCameraRef = useRef(initialCamera);
  initialCameraRef.current = initialCamera;
  const preRenderCallbacksRef = useRef<Set<() => void>>(new Set());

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
  const onSelectPatchesRef = useRef(onSelectPatches);
  onSelectPatchesRef.current = onSelectPatches;
  const onTogglePatchRef = useRef(onTogglePatchSelection);
  onTogglePatchRef.current = onTogglePatchSelection;
  const onEmptyViewportClickRef = useRef(onEmptyViewportClick);
  onEmptyViewportClickRef.current = onEmptyViewportClick;
  const boxSelectTargetRef = useRef(boxSelectTarget);
  boxSelectTargetRef.current = boxSelectTarget;
  const brushSelectRef = useRef(brushSelect);
  brushSelectRef.current = brushSelect;
  const selectedPatchesRef = useRef<SelectedPatchRef[]>(selectedPatches);
  selectedPatchesRef.current = selectedPatches;
  const activePatchSelRef = useRef(activePatchSelection);
  activePatchSelRef.current = activePatchSelection;
  const selectedCpIndicesRef = useRef<number[]>(selectedCpIndices ?? []);
  selectedCpIndicesRef.current = selectedCpIndices ?? [];
  const onSelectCpRef = useRef(onSelectCp);
  onSelectCpRef.current = onSelectCp;
  const onSelectCpIndicesRef = useRef(onSelectCpIndices);
  onSelectCpIndicesRef.current = onSelectCpIndices;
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

    const perspCamera = new THREE.PerspectiveCamera(
      45,
      Math.max(1, el.clientWidth) / Math.max(1, el.clientHeight),
      1e-4,
      1e4
    );
    perspCamera.position.set(1.5, 1.2, 1.8);
    const orthoCamera = new THREE.OrthographicCamera(-1, 1, 1, -1, -100, 100);
    orthoCamera.position.copy(perspCamera.position);
    syncOrthoFrustum(
      orthoCamera,
      perspCamera,
      new THREE.Vector3(0, 0, 0),
      Math.max(1, el.clientWidth),
      Math.max(1, el.clientHeight)
    );
    const initialCam: THREE.Camera =
      projectionMode === "orthographic" ? orthoCamera : perspCamera;
    activeCameraRef.current = initialCam;

    const renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: "high-performance" });
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    renderer.setSize(el.clientWidth, el.clientHeight);
    renderer.domElement.className = "viewport-canvas";
    el.appendChild(renderer.domElement);

    const controls = new CadTrackballControls(initialCam, renderer.domElement);
    // UI-4: LMB orbit around pivot/hit, RMB drag or Alt+LMB dolly, MMB/Shift+LMB/2-finger Pan, wheel zoom-to-cursor.
    controls.enableZoom = true;
    controls.navInputMode = effectiveNavInput;

    const onControlsStart = () => {
      cameraAnimRef.current = null;
    };
    const onControlsEnd = () => {
      const cam = activeCameraRef.current ?? initialCam;
      const isOrtho = Boolean((cam as THREE.OrthographicCamera).isOrthographicCamera);
      onCameraChangeRef.current?.({
        position: [cam.position.x, cam.position.y, cam.position.z],
        target: [controls.target.x, controls.target.y, controls.target.z],
        up: [cam.up.x, cam.up.y, cam.up.z],
        ...(isOrtho ? { orthoZoom: (cam as THREE.OrthographicCamera).zoom } : {})
      });
    };
    controls.addEventListener("start", onControlsStart);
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
    grid.renderOrder = 0;
    (Array.isArray(grid.material) ? grid.material : [grid.material]).forEach((m) => {
      m.depthWrite = false;
    });
    grid.visible = showGrid;
    scene.add(grid);
    gridRef.current = grid;

    const axes = buildFadeAxesGroup(0.35, theme);
    axes.visible = showAxes;
    scene.add(axes);
    axesRef.current = axes;

    const surfaceGroup = new THREE.Group();
    const obstacleGroup = new THREE.Group();
    const refGeomGroup = new THREE.Group();
    const refAxisGroup = new THREE.Group();
    refAxisGroup.name = "reference_axis_group";
    const ffd2dPreviewGroup = new THREE.Group();
    ffd2dPreviewGroup.name = "ffd2d_preview_group";
    const featureEdgesGroup = new THREE.Group();
    featureEdgesGroup.name = "feature_edges_group";
    const measureGroup = new THREE.Group();
    const sliceGroup = new THREE.Group();
    const negativeCellsGroup = new THREE.Group();
    negativeCellsGroup.name = "negative_cells_group";
    const periodicGhostGroup = new THREE.Group();
    periodicGhostGroup.name = "periodic_ghost_group";
    const coverageGroup = new THREE.Group();
    coverageGroup.name = "ffd_coverage_overlay_group";
    const pivotMarker = new THREE.Group();
    pivotMarker.name = "orbit_pivot_marker";
    const pmGeo = new THREE.BufferGeometry();
    pmGeo.setAttribute(
      "position",
      new THREE.BufferAttribute(
        new Float32Array([
          -1, 0, 0, 1, 0, 0,
          0, -1, 0, 0, 1, 0,
          0, 0, -1, 0, 0, 1
        ]),
        3
      )
    );
    const pmMat = new THREE.LineBasicMaterial({ color: 0x06b6d4, depthTest: false, depthWrite: false });
    pivotMarker.add(new THREE.LineSegments(pmGeo, pmMat));
    pivotMarker.visible = false;
    pivotMarker.renderOrder = 33;
    scene.add(
      surfaceGroup,
      obstacleGroup,
      refGeomGroup,
      refAxisGroup,
      ffd2dPreviewGroup,
      featureEdgesGroup,
      measureGroup,
      sliceGroup,
      negativeCellsGroup,
      periodicGhostGroup,
      coverageGroup,
      pivotMarker
    );
    surfaceGroupRef.current = surfaceGroup;
    obstacleGroupRef.current = obstacleGroup;
    refGeomGroupRef.current = refGeomGroup;
    refAxisGroupRef.current = refAxisGroup;
    ffd2dPreviewGroupRef.current = ffd2dPreviewGroup;
    featureEdgesGroupRef.current = featureEdgesGroup;
    measureGroupRef.current = measureGroup;
    sliceGroupRef.current = sliceGroup;
    negativeCellsGroupRef.current = negativeCellsGroup;
    periodicGhostGroupRef.current = periodicGhostGroup;
    coverageGroupRef.current = coverageGroup;
    pivotMarkerRef.current = pivotMarker;

    // Unit sphere scaled each frame for constant screen-pixel marker size.
    const markerGeo = new THREE.SphereGeometry(1, 14, 12);
    const markerMat = new THREE.MeshBasicMaterial({ color: 0xb86b00 });
    const marker = new THREE.Mesh(markerGeo, markerMat);
    marker.visible = false;
    scene.add(marker);
    pickMarkerRef.current = marker;

    setThreeCtx({ scene, perspCamera, orthoCamera, renderer, controls });
    setActiveCamera(initialCam);

    const resizeObserver = new ResizeObserver(() => {
      const w = Math.max(1, el.clientWidth);
      const h = Math.max(1, el.clientHeight);
      perspCamera.aspect = w / h;
      perspCamera.updateProjectionMatrix();
      const aspect = Math.max(0.1, w / h);
      const halfH = Math.max(1e-4, (orthoCamera.top - orthoCamera.bottom) * 0.5);
      orthoCamera.left = -halfH * aspect;
      orthoCamera.right = halfH * aspect;
      orthoCamera.updateProjectionMatrix();
      renderer.setSize(w, h);
    });
    resizeObserver.observe(el);

    let raf = 0;
    const animQuatScratch = new THREE.Quaternion();
    const animDirScratch = new THREE.Vector3();
    const animUpScratch = new THREE.Vector3();
    const clipSphereScratch = new THREE.Sphere();
    const renderLoop = (nowMs: number) => {
      const activeCam = activeCameraRef.current ?? initialCam;
      const anim = cameraAnimRef.current;
      if (anim) {
        const rawT = (nowMs - anim.startTime) / anim.durationMs;
        const t = Math.min(1, Math.max(0, rawT));
        const eased = 1 - Math.pow(1 - t, 3);
        // Interpolate a single orthonormal orientation quaternion so dir perp up identically.
        animQuatScratch.slerpQuaternions(anim.startQuat, anim.endQuat, eased);
        animDirScratch.set(0, 0, 1).applyQuaternion(animQuatScratch).normalize();
        animUpScratch.set(0, 1, 0).applyQuaternion(animQuatScratch).normalize();
        activeCam.position.copy(controls.target).addScaledVector(animDirScratch, anim.radius);
        activeCam.up.copy(animUpScratch);
        activeCam.lookAt(controls.target);
        if (t >= 1) {
          cameraAnimRef.current = null;
          const isOrtho = Boolean((activeCam as THREE.OrthographicCamera).isOrthographicCamera);
          onCameraChangeRef.current?.({
            position: [activeCam.position.x, activeCam.position.y, activeCam.position.z],
            target: [controls.target.x, controls.target.y, controls.target.z],
            up: [activeCam.up.x, activeCam.up.y, activeCam.up.z],
            ...(isOrtho ? { orthoZoom: (activeCam as THREE.OrthographicCamera).zoom } : {})
          });
        }
      }
      controls.update();
      if (activeCam === perspCamera && !baseBoxRef.current.isEmpty()) {
        baseBoxRef.current.getBoundingSphere(clipSphereScratch);
        const td = perspCamera.position.distanceTo(controls.target);
        const dc = perspCamera.position.distanceTo(clipSphereScratch.center);
        const { near, far } = computeAdaptiveClipPlanes(td, dc, clipSphereScratch.radius);
        const relNear = Math.abs(near - perspCamera.near) / Math.max(1e-12, perspCamera.near);
        const relFar = Math.abs(far - perspCamera.far) / Math.max(1e-12, perspCamera.far);
        if (relNear > 0.02 || relFar > 0.02) {
          perspCamera.near = near;
          perspCamera.far = far;
          perspCamera.updateProjectionMatrix();
        }
      }
      const hPx = renderer.domElement.clientHeight || 1;
      if (marker.visible) {
        marker.scale.setScalar(
          Math.max(1e-6, PICK_MARKER_RADIUS_PX * computeWorldPerPx(activeCam, marker.position, hPx))
        );
      }
      const refPts = refPointMeshesRef.current;
      for (let i = 0; i < refPts.length; i += 1) {
        const pt = refPts[i];
        pt.scale.setScalar(
          Math.max(1e-6, REF_POINT_RADIUS_PX * computeWorldPerPx(activeCam, pt.position, hPx))
        );
      }
      const measPts = measureMeshesRef.current;
      for (let i = 0; i < measPts.length; i += 1) {
        const mp = measPts[i];
        mp.scale.setScalar(
          Math.max(1e-6, MEASURE_POINT_RADIUS_PX * computeWorldPerPx(activeCam, mp.position, hPx))
        );
      }
      preRenderCallbacksRef.current.forEach((cb) => cb());
      renderer.render(scene, activeCam);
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
    let leftDownLocalX = 0;
    let leftDownLocalY = 0;
    let leftDownValid = false;
    let marqueeActive = false;

    const toPointerNdc = (ev: PointerEvent | MouseEvent) => {
      const rect = renderer.domElement.getBoundingClientRect();
      pointer.x = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((ev.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, activeCameraRef.current ?? initialCam);
    };

    const refitPickableSurfaces = () => {
      const entries = patchEntriesRef.current.filter((e) => e.mesh.visible && e.pickable);
      for (const e of entries) {
        e.geometry.boundsTree?.refit?.();
      }
      return entries;
    };

    // UI-4: Per-drag BVH surface pivot query (falls back to controls.target, never world origin).
    controls.pickPivot = (clientX: number, clientY: number) => {
      const entries = patchEntriesRef.current.filter(
        (e) => (e.mesh.visible || e.edgeObject.visible) && e.pickable
      );
      if (entries.length === 0) return null;
      const rect = renderer.domElement.getBoundingClientRect();
      pointer.x = ((clientX - rect.left) / rect.width) * 2 - 1;
      pointer.y = -((clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointer, activeCameraRef.current ?? initialCam);
      for (const e of entries) e.geometry.boundsTree?.refit?.();
      const hits = raycaster.intersectObjects(
        entries.map((e) => e.mesh),
        false
      );
      return hits.length > 0 ? hits[0].point.clone() : null;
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
      setNavMenu(null);
      if (ev.button === 2) {
        rightDownX = ev.clientX;
        rightDownY = ev.clientY;
        rightDownValid = true;
        return;
      }
      if (ev.button === 0 && zoomToBoxActiveRef.current) {
        const rect = renderer.domElement.getBoundingClientRect();
        leftDownX = ev.clientX;
        leftDownY = ev.clientY;
        leftDownLocalX = ev.clientX - rect.left;
        leftDownLocalY = ev.clientY - rect.top;
        leftDownValid = true;
        marqueeActive = true;
        controls.enabled = false;
        return;
      }
      if (ev.button === 0) {
        const rect = renderer.domElement.getBoundingClientRect();
        leftDownX = ev.clientX;
        leftDownY = ev.clientY;
        leftDownLocalX = ev.clientX - rect.left;
        leftDownLocalY = ev.clientY - rect.top;
        leftDownValid = true;
        marqueeActive = false;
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

    let brushRafId = 0;
    let pendingBrushEv: PointerEvent | null = null;
    let brushActive = false;
    let brushEntriesCache: PatchEntry[] = [];
    const brushPatchSet = new Map<string, SelectedPatchRef>();
    const brushCpSet = new Set<number>();

    const fadeOutBrushTrail = () => {
      if (brushRafId) {
        window.cancelAnimationFrame(brushRafId);
        brushRafId = 0;
      }
      pendingBrushEv = null;
      brushActive = false;
      brushEntriesCache = [];
      brushPatchSet.clear();
      brushCpSet.clear();
    };

    const sampleCpIdsNearScreenPoint = (lx: number, ly: number, radiusPx: number): number[] => {
      const ffdGroup = scene.getObjectByName("ffd_lattice_group");
      if (!ffdGroup || !ffdGroup.visible) return [];
      const rect = renderer.domElement.getBoundingClientRect();
      const cam = activeCameraRef.current ?? initialCam;
      cam.updateMatrixWorld();
      const hits: Array<{ id: number; d2: number; depth: number }> = [];
      const r2 = radiusPx * radiusPx;
      const pTmp = new THREE.Vector3();
      for (const obj of ffdGroup.children) {
        if (!(obj as THREE.Mesh).isMesh || typeof obj.userData.cpIndex1Based !== "number") continue;
        pTmp.copy(obj.position).project(cam);
        if (pTmp.z < -1 || pTmp.z > 1) continue;
        const sx = (pTmp.x * 0.5 + 0.5) * rect.width;
        const sy = (-pTmp.y * 0.5 + 0.5) * rect.height;
        const dx = sx - lx;
        const dy = sy - ly;
        const d2 = dx * dx + dy * dy;
        if (d2 <= r2) {
          hits.push({ id: obj.userData.cpIndex1Based as number, d2, depth: pTmp.z });
        }
      }
      // Prefer closest screen hit, breaking ties by front-most camera depth.
      hits.sort((a, b) => (Math.abs(a.d2 - b.d2) > 9 ? a.d2 - b.d2 : a.depth - b.depth));
      return hits.map((h) => h.id);
    };

    const processBrushSample = () => {
      brushRafId = 0;
      const ev = pendingBrushEv;
      pendingBrushEv = null;
      if (!ev || !leftDownValid || toolModeRef.current !== "select") return;
      const rect = renderer.domElement.getBoundingClientRect();
      const lx = ev.clientX - rect.left;
      const ly = ev.clientY - rect.top;

      if (boxSelectTargetRef.current === "cp" && onSelectCpIndicesRef.current) {
        const hitCps = sampleCpIdsNearScreenPoint(lx, ly, 16);
        let changed = false;
        for (const id of hitCps) {
          if (!brushCpSet.has(id)) {
            brushCpSet.add(id);
            changed = true;
          }
        }
        if (changed) onSelectCpIndicesRef.current(Array.from(brushCpSet));
        return;
      }

      const entries = brushEntriesCache;
      if (entries.length === 0) return;
      toPointerNdc(ev);
      const hits = raycaster.intersectObjects(
        entries.map((e) => e.mesh),
        false
      );
      if (hits.length > 0) {
        const entry = entries.find((e) => e.mesh === hits[0].object);
        if (entry) {
          const key = `${entry.zoneIndex}:${entry.patchName}`;
          if (!brushPatchSet.has(key)) {
            brushPatchSet.set(key, { zoneIndex: entry.zoneIndex, name: entry.patchName });
            const merged = Array.from(brushPatchSet.values());
            if (onSelectPatchesRef.current) {
              onSelectPatchesRef.current(merged, false);
            } else {
              onSelectPatchRef.current?.({ zoneIndex: entry.zoneIndex, patchName: entry.patchName });
            }
          }
        }
      }
    };

    let lastHoverPatch: PatchEntry | null = null;
    const onWindowPointerMove = (ev: PointerEvent) => {
      if (!leftDownValid) {
        const m = toolModeRef.current;
        if (
          renderer.domElement.dataset.ffdHoverCursor !== "1" &&
          (m === "select" || m === "pick_point" || m === "pick_face")
        ) {
          const entries = patchEntriesRef.current.filter((e) => e.mesh.visible && e.pickable);
          if (entries.length > 0) {
            toPointerNdc(ev);
            const hits = raycaster.intersectObjects(
              entries.map((e) => e.mesh),
              false
            );
            const hitEntry =
              hits.length > 0 ? entries.find((e) => e.mesh === hits[0].object) ?? null : null;
            if (hitEntry !== lastHoverPatch) {
              if (lastHoverPatch) {
                const mat = lastHoverPatch.mesh.material as THREE.MeshStandardMaterial;
                mat.emissiveIntensity = Math.max(0, mat.emissiveIntensity - 0.14);
              }
              lastHoverPatch = hitEntry;
              if (hitEntry) {
                const mat = hitEntry.mesh.material as THREE.MeshStandardMaterial;
                if (mat.emissive.getHex() === 0) mat.emissive.setHex(0xffffff);
                mat.emissiveIntensity = Math.min(0.42, mat.emissiveIntensity + 0.14);
              }
            }
            renderer.domElement.style.cursor = hitEntry
              ? m === "pick_point" || m === "pick_face"
                ? "crosshair"
                : "pointer"
              : "";
          }
        }
        return;
      }
      if (toolModeRef.current !== "select" && !zoomToBoxActiveRef.current) return;
      if (Math.hypot(ev.clientX - leftDownX, ev.clientY - leftDownY) < 5) return;
      if (zoomToBoxActiveRef.current) {
        const rect = renderer.domElement.getBoundingClientRect();
        marqueeActive = true;
        setMarquee({
          x1: leftDownLocalX,
          y1: leftDownLocalY,
          x2: ev.clientX - rect.left,
          y2: ev.clientY - rect.top
        });
        return;
      }
      if (brushSelectRef.current) {
        if (!brushActive) {
          brushActive = true;
          // Refit BVH trees once at stroke start rather than every rAF move event.
          brushEntriesCache = boxSelectTargetRef.current === "cp" ? [] : refitPickableSurfaces();
          const isAdditive = ev.shiftKey || ev.metaKey || ev.ctrlKey;
          brushPatchSet.clear();
          brushCpSet.clear();
          if (isAdditive) {
            for (const p of selectedPatchesRef.current) {
              brushPatchSet.set(`${p.zoneIndex}:${p.name}`, p);
            }
            for (const id of selectedCpIndicesRef.current) brushCpSet.add(id);
          }
        }
        pendingBrushEv = ev;
        if (!brushRafId) brushRafId = window.requestAnimationFrame(processBrushSample);
        return;
      }
      const rect = renderer.domElement.getBoundingClientRect();
      marqueeActive = true;
      setMarquee({
        x1: leftDownLocalX,
        y1: leftDownLocalY,
        x2: ev.clientX - rect.left,
        y2: ev.clientY - rect.top
      });
    };

    const projectWorldToLocal = (v: THREE.Vector3, cam: THREE.Camera, rect: DOMRect): [number, number, boolean] => {
      const p = v.clone().project(cam);
      const inDepth = p.z >= -1 && p.z <= 1;
      return [(p.x * 0.5 + 0.5) * rect.width, (-p.y * 0.5 + 0.5) * rect.height, inDepth];
    };

    const onWindowPointerUp = (ev: PointerEvent) => {
      // macOS right-drag dolly fires contextmenu on mouseup; trigger custom menu ONLY on short right-click.
      if (ev.button === 2 && rightDownValid) {
        rightDownValid = false;
        if (controls.getLastMaxExcursion() < 4 && Math.hypot(ev.clientX - rightDownX, ev.clientY - rightDownY) < 4) {
          const hitPt = controls.pickPivot?.(ev.clientX, ev.clientY) ?? null;
          if (!onContextRef.current) {
            setNavMenu({
              x: ev.clientX,
              y: ev.clientY,
              hitPoint: hitPt ? [hitPt.x, hitPt.y, hitPt.z] : null
            });
          } else {
            openContextMenuAt(ev);
          }
        }
        return;
      }
      if (ev.button === 0 && leftDownValid && zoomToBoxActiveRef.current) {
        leftDownValid = false;
        marqueeActive = false;
        zoomToBoxActiveRef.current = false;
        controls.enabled = true;
        const rect = renderer.domElement.getBoundingClientRect();
        const curX = ev.clientX - rect.left;
        const curY = ev.clientY - rect.top;
        setMarquee(null);
        if (Math.hypot(curX - leftDownLocalX, curY - leftDownLocalY) >= 8) {
          const cx = (leftDownLocalX + curX) * 0.5;
          const cy = (leftDownLocalY + curY) * 0.5;
          const boxFrac = Math.max(
            0.08,
            Math.max(Math.abs(curX - leftDownLocalX) / rect.width, Math.abs(curY - leftDownLocalY) / rect.height)
          );
          const cam = activeCameraRef.current ?? initialCam;
          const ndcX = (cx / rect.width) * 2 - 1;
          const ndcY = -(cy / rect.height) * 2 + 1;
          const dist = Math.max(1e-3, cam.position.distanceTo(controls.target));
          const ray = new THREE.Raycaster();
          ray.setFromCamera(new THREE.Vector2(ndcX, ndcY), cam);
          const newTarget = ray.ray.origin.clone().addScaledVector(ray.ray.direction, dist);
          const shift = newTarget.clone().sub(controls.target);
          controls.target.copy(newTarget);
          cam.position.add(shift);
          if ((cam as THREE.PerspectiveCamera).isPerspectiveCamera) {
            const off = cam.position.clone().sub(controls.target);
            off.multiplyScalar(boxFrac);
            cam.position.copy(controls.target).add(off);
          } else {
            const oCam = cam as THREE.OrthographicCamera;
            oCam.zoom = Math.max(0.01, Math.min(500, oCam.zoom / boxFrac));
            oCam.updateProjectionMatrix();
          }
          cam.updateMatrixWorld();
          controls.update();
        }
        return;
      }
      if (ev.button === 0 && leftDownValid) {
        leftDownValid = false;
        const mode = toolModeRef.current;
        const isAdditive = ev.shiftKey || ev.metaKey || ev.ctrlKey;

        if (brushActive && mode === "select") {
          fadeOutBrushTrail();
          return;
        }
        if (marqueeActive && mode === "select") {
          marqueeActive = false;
          const rect = renderer.domElement.getBoundingClientRect();
          const curX = ev.clientX - rect.left;
          const curY = ev.clientY - rect.top;
          const minX = Math.min(leftDownLocalX, curX);
          const maxX = Math.max(leftDownLocalX, curX);
          const minY = Math.min(leftDownLocalY, curY);
          const maxY = Math.max(leftDownLocalY, curY);
          setMarquee(null);
          const cam = activeCameraRef.current ?? initialCam;
          cam.updateMatrixWorld();

          if (boxSelectTargetRef.current === "cp" && onSelectCpIndicesRef.current) {
            const ffdGroup = scene.getObjectByName("ffd_lattice_group");
            const pickedCps: number[] = [];
            if (ffdGroup && ffdGroup.visible) {
              for (const obj of ffdGroup.children) {
                if (!(obj as THREE.Mesh).isMesh || typeof obj.userData.cpIndex1Based !== "number") {
                  continue;
                }
                const [sx, sy, ok] = projectWorldToLocal(obj.position, cam, rect);
                if (ok && sx >= minX && sx <= maxX && sy >= minY && sy <= maxY) {
                  pickedCps.push(obj.userData.cpIndex1Based as number);
                }
              }
            }
            const nextCps = isAdditive
              ? Array.from(new Set([...selectedCpIndicesRef.current, ...pickedCps]))
              : pickedCps;
            onSelectCpIndicesRef.current(nextCps);
            return;
          }

          if (onSelectPatchesRef.current) {
            const entries = refitPickableSurfaces();
            const matched: Array<{ zoneIndex: number; name: string }> = [];
            const vTmp = new THREE.Vector3();
            for (const entry of entries) {
              const posAttr = entry.geometry.getAttribute("position") as THREE.BufferAttribute;
              const idxAttr = entry.geometry.getIndex();
              let hit = false;
              // Check projected bbox intersection as a broad filter only when all 8 corners lie in view depth.
              if (entry.geometry.boundingBox) {
                const bb = entry.geometry.boundingBox;
                let pMinX = Infinity;
                let pMaxX = -Infinity;
                let pMinY = Infinity;
                let pMaxY = -Infinity;
                let allInDepth = true;
                for (let ci = 0; ci < 8; ci += 1) {
                  vTmp.set(
                    ci & 1 ? bb.max.x : bb.min.x,
                    ci & 2 ? bb.max.y : bb.min.y,
                    ci & 4 ? bb.max.z : bb.min.z
                  );
                  const [sx, sy, ok] = projectWorldToLocal(vTmp, cam, rect);
                  if (!ok) {
                    allInDepth = false;
                    break;
                  }
                  if (sx < pMinX) pMinX = sx;
                  if (sx > pMaxX) pMaxX = sx;
                  if (sy < pMinY) pMinY = sy;
                  if (sy > pMaxY) pMaxY = sy;
                }
                if (allInDepth && (pMaxX < minX || pMinX > maxX || pMaxY < minY || pMinY > maxY)) {
                  continue;
                }
              }
              if (idxAttr && idxAttr.count > 0) {
                const step = Math.max(1, Math.floor(idxAttr.count / 900));
                for (let i = 0; i < idxAttr.count; i += step) {
                  const vi = idxAttr.getX(i);
                  vTmp.fromBufferAttribute(posAttr, vi);
                  const [sx, sy, ok] = projectWorldToLocal(vTmp, cam, rect);
                  if (ok && sx >= minX && sx <= maxX && sy >= minY && sy <= maxY) {
                    hit = true;
                    break;
                  }
                }
              } else {
                const step = Math.max(1, Math.floor(posAttr.count / 450));
                for (let i = 0; i < posAttr.count; i += step) {
                  vTmp.fromBufferAttribute(posAttr, i);
                  const [sx, sy, ok] = projectWorldToLocal(vTmp, cam, rect);
                  if (ok && sx >= minX && sx <= maxX && sy >= minY && sy <= maxY) {
                    hit = true;
                    break;
                  }
                }
              }
              if (hit) {
                matched.push({ zoneIndex: entry.zoneIndex, name: entry.patchName });
              }
            }
            onSelectPatchesRef.current(matched, isAdditive);
          }
          return;
        }
        marqueeActive = false;
        setMarquee(null);

        if (Math.hypot(ev.clientX - leftDownX, ev.clientY - leftDownY) >= 5) return;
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
        if (
          mode === "select" &&
          boxSelectTargetRef.current === "cp" &&
          (onSelectCpIndicesRef.current || onSelectCpRef.current)
        ) {
          const rect = renderer.domElement.getBoundingClientRect();
          const lx = ev.clientX - rect.left;
          const ly = ev.clientY - rect.top;
          const nearIds = sampleCpIdsNearScreenPoint(lx, ly, 16);
          if (nearIds.length > 0) {
            const idx = nearIds[0];
            if (isAdditive && onSelectCpIndicesRef.current) {
              const prev = selectedCpIndicesRef.current;
              const next = prev.includes(idx) ? prev.filter((x) => x !== idx) : [...prev, idx];
              onSelectCpIndicesRef.current(next);
            } else if (onSelectCpIndicesRef.current) {
              const prev = selectedCpIndicesRef.current;
              const next =
                prev.length === 1 && prev[0] === idx ? [] : [idx];
              onSelectCpIndicesRef.current(next);
            } else {
              onSelectCpRef.current?.(idx);
            }
          } else if (!isAdditive) {
            onSelectCpIndicesRef.current?.([]);
          }
          return;
        }
        if ((mode === "orbit" || mode === "select") && (onSelectPatchRef.current || onTogglePatchRef.current || onSelectPatchesRef.current)) {
          const entries = refitPickableSurfaces();
          if (entries.length === 0) {
            if (!isAdditive) {
              onEmptyViewportClickRef.current?.();
              onSelectPatchRef.current?.(null);
              onSelectPatchesRef.current?.([], false);
            }
            return;
          }
          toPointerNdc(ev);
          const hits = raycaster.intersectObjects(
            entries.map((e) => e.mesh),
            false
          );
          if (hits.length === 0) {
            if (!isAdditive) {
              onEmptyViewportClickRef.current?.();
              onSelectPatchRef.current?.(null);
              onSelectPatchesRef.current?.([], false);
            }
            return;
          }
          const entry = entries.find((e) => e.mesh === hits[0].object);
          if (!entry) {
            if (!isAdditive) {
              onEmptyViewportClickRef.current?.();
              onSelectPatchRef.current?.(null);
              onSelectPatchesRef.current?.([], false);
            }
            return;
          }
          const isAlreadyActive =
            activePatchSelRef.current?.zoneIndex === entry.zoneIndex &&
            activePatchSelRef.current?.patchName === entry.patchName;
          const isAlreadyMulti = selectedPatchesRef.current.some(
            (p) => p.zoneIndex === entry.zoneIndex && p.name === entry.patchName
          );
          if (isAdditive && onTogglePatchRef.current) {
            onTogglePatchRef.current({ zoneIndex: entry.zoneIndex, name: entry.patchName });
          } else if (mode === "select" && (isAlreadyActive || isAlreadyMulti) && onTogglePatchRef.current) {
            onTogglePatchRef.current({ zoneIndex: entry.zoneIndex, name: entry.patchName });
          } else {
            onSelectPatchRef.current?.({ zoneIndex: entry.zoneIndex, patchName: entry.patchName });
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

    const cancelMarquee = () => {
      if (brushActive) fadeOutBrushTrail();
      if (!leftDownValid && !marqueeActive) return;
      leftDownValid = false;
      marqueeActive = false;
      setMarquee(null);
    };

    renderer.domElement.addEventListener("pointerdown", onPointerDown);
    renderer.domElement.addEventListener("contextmenu", onContextMenu);
    window.addEventListener("pointermove", onWindowPointerMove);
    window.addEventListener("pointerup", onWindowPointerUp);
    window.addEventListener("pointercancel", cancelMarquee);
    window.addEventListener("blur", cancelMarquee);
    window.addEventListener("keydown", onKeyDown);

    return () => {
      window.cancelAnimationFrame(raf);
      if (brushRafId) window.cancelAnimationFrame(brushRafId);
      resizeObserver.disconnect();
      renderer.domElement.removeEventListener("pointerdown", onPointerDown);
      renderer.domElement.removeEventListener("contextmenu", onContextMenu);
      window.removeEventListener("pointermove", onWindowPointerMove);
      window.removeEventListener("pointerup", onWindowPointerUp);
      window.removeEventListener("pointercancel", cancelMarquee);
      window.removeEventListener("blur", cancelMarquee);
      window.removeEventListener("keydown", onKeyDown);
      controls.removeEventListener("start", onControlsStart);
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
      const activeAxes = axesRef.current;
      if (activeAxes) {
        scene.remove(activeAxes);
        disposeObjectGroup(activeAxes);
      }
      markerGeo.dispose();
      markerMat.dispose();
      renderer.forceContextLoss();
      renderer.dispose();
      if (renderer.domElement.parentNode === el) {
        el.removeChild(renderer.domElement);
      }
      periodicGhostGroupRef.current = null;
      negativeCellsGroupRef.current = null;
      ffd2dPreviewGroupRef.current = null;
      refAxisGroupRef.current = null;
      gridRef.current = null;
      axesRef.current = null;
      activeCameraRef.current = null;
      setActiveCamera(null);
      setThreeCtx(null);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Switch seamlessly between Perspective and Orthographic cameras without recreating threeCtx/BVH.
  useEffect(() => {
    if (!threeCtx || !containerRef.current) return;
    const { perspCamera, orthoCamera, controls } = threeCtx;
    const prevCam = activeCameraRef.current ?? perspCamera;
    const nextCam: THREE.Camera =
      projectionMode === "orthographic" ? orthoCamera : perspCamera;
    if (prevCam === nextCam) return;

    nextCam.position.copy(prevCam.position);
    nextCam.up.copy(prevCam.up);
    if (projectionMode === "orthographic") {
      syncOrthoFrustum(
        orthoCamera,
        perspCamera,
        controls.target,
        Math.max(1, containerRef.current.clientWidth),
        Math.max(1, containerRef.current.clientHeight)
      );
    } else {
      const halfH = Math.max(1e-4, (orthoCamera.top - orthoCamera.bottom) * 0.5 / Math.max(1e-5, orthoCamera.zoom));
      const newDist = halfH / Math.tan(THREE.MathUtils.degToRad(perspCamera.fov * 0.5));
      const dir = prevCam.position.clone().sub(controls.target);
      if (dir.lengthSq() > 1e-12) {
        dir.setLength(newDist);
        perspCamera.position.copy(controls.target).add(dir);
      }
      perspCamera.updateProjectionMatrix();
    }
    nextCam.lookAt(controls.target);
    activeCameraRef.current = nextCam;
    controls.object = nextCam;
    controls.update();
    setActiveCamera(nextCam);
  }, [projectionMode, threeCtx]);

  // Disable left-drag orbit while in Select mode so dragging draws the marquee selection box.
  useEffect(() => {
    if (!threeCtx) return;
    threeCtx.controls.enableRotate = toolMode !== "select";
    if (toolMode !== "select") {
      setMarquee(null);
    }
  }, [toolMode, threeCtx]);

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
    const radius = baseBoxRef.current.isEmpty()
      ? 2
      : Math.max(0.25, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.9);
    const gridSize = Math.pow(10, Math.ceil(Math.log10(radius * 2.2)));
    const nextGrid = new THREE.GridHelper(
      gridSize,
      20,
      theme === "light" ? 0xcbd3df : 0x2e3542,
      theme === "light" ? 0xdce2ea : 0x222833
    );
    if (effectiveGridPlane === "xy") {
      nextGrid.rotation.x = Math.PI * 0.5;
    } else if (effectiveGridPlane === "yz") {
      nextGrid.rotation.z = Math.PI * 0.5;
    }
    nextGrid.renderOrder = 0;
    (Array.isArray(nextGrid.material) ? nextGrid.material : [nextGrid.material]).forEach((m) => {
      m.depthWrite = false;
    });
    nextGrid.visible = showGrid && effectiveGridPlane !== "off";
    threeCtx.scene.add(nextGrid);
    gridRef.current = nextGrid;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [theme, threeCtx, effectiveGridPlane, surface]);

  const animateToView = (direction: Vec3, upHint?: Vec3) => {
    if (!threeCtx) return;
    const cam = activeCameraRef.current ?? threeCtx.perspCamera;
    const offset = cam.position.clone().sub(threeCtx.controls.target);
    const radius = Math.max(1e-3, offset.length());
    const startDir = offset.lengthSq() > 1e-12 ? offset.normalize() : new THREE.Vector3(0, 0, 1);
    const endDir = new THREE.Vector3(direction[0], direction[1], direction[2]);
    if (endDir.lengthSq() < 1e-12) return;
    endDir.normalize();
    const startUp = cam.up.clone().normalize();
    const endUp = upHint
      ? new THREE.Vector3(upHint[0], upHint[1], upHint[2]).normalize()
      : Math.abs(endDir.y) > 0.92
        ? new THREE.Vector3(0, 0, -Math.sign(endDir.y || 1))
        : new THREE.Vector3(0, 1, 0);
    const mStart = new THREE.Matrix4().lookAt(
      threeCtx.controls.target.clone().addScaledVector(startDir, radius),
      threeCtx.controls.target,
      startUp
    );
    const mEnd = new THREE.Matrix4().lookAt(
      threeCtx.controls.target.clone().addScaledVector(endDir, radius),
      threeCtx.controls.target,
      endUp
    );
    cameraAnimRef.current = {
      startQuat: new THREE.Quaternion().setFromRotationMatrix(mStart),
      endQuat: new THREE.Quaternion().setFromRotationMatrix(mEnd),
      radius,
      startTime: performance.now(),
      durationMs: 220
    };
  };

  const computeVisibleLiveBox = (): THREE.Box3 => {
    const box = new THREE.Box3();
    const v = new THREE.Vector3();
    for (const entry of patchEntriesRef.current) {
      if (!entry.mesh.visible && !entry.edgeObject.visible) continue;
      const posAttr = entry.geometry.getAttribute("position") as THREE.BufferAttribute | undefined;
      const idxAttr = entry.geometry.getIndex();
      if (!posAttr || !idxAttr) continue;
      const arr = posAttr.array as Float32Array;
      const idx = idxAttr.array;
      for (let i = 0; i < idx.length; i += 1) {
        const vi = idx[i] * 3;
        v.set(arr[vi], arr[vi + 1], arr[vi + 2]);
        box.expandByPoint(v);
      }
    }
    return box.isEmpty() ? baseBoxRef.current.clone() : box;
  };

  const applyCameraBoxFit = (box: THREE.Box3, resetOrientation: boolean) => {
    if (!threeCtx || box.isEmpty()) return;
    cameraAnimRef.current = null;
    const center = new THREE.Vector3();
    const size = new THREE.Vector3();
    box.getCenter(center);
    box.getSize(size);
    const radius = Math.max(1e-3, size.length() * 0.5);
    const dist = radius * 2.5;
    const cam = activeCameraRef.current ?? threeCtx.perspCamera;
    const dir = resetOrientation
      ? new THREE.Vector3(0.75, 0.6, 0.85).normalize()
      : cam.position.clone().sub(threeCtx.controls.target).lengthSq() > 1e-12
        ? cam.position.clone().sub(threeCtx.controls.target).normalize()
        : new THREE.Vector3(0.75, 0.6, 0.85).normalize();
    threeCtx.controls.target.copy(center);
    if (resetOrientation) {
      const canonUp =
        effectiveGridPlane === "xy"
          ? new THREE.Vector3(0, 0, 1)
          : effectiveGridPlane === "yz"
            ? new THREE.Vector3(1, 0, 0)
            : new THREE.Vector3(0, 1, 0);
      threeCtx.perspCamera.up.copy(canonUp);
      threeCtx.orthoCamera.up.copy(canonUp);
    }
    threeCtx.perspCamera.position.copy(center).addScaledVector(dir, dist);
    const { near, far } = computeAdaptiveClipPlanes(dist, dist, radius);
    threeCtx.perspCamera.near = near;
    threeCtx.perspCamera.far = far;
    threeCtx.perspCamera.updateProjectionMatrix();
    if (containerRef.current) {
      threeCtx.orthoCamera.position.copy(threeCtx.perspCamera.position);
      syncOrthoFrustum(
        threeCtx.orthoCamera,
        threeCtx.perspCamera,
        center,
        Math.max(1, containerRef.current.clientWidth),
        Math.max(1, containerRef.current.clientHeight),
        radius
      );
    }
    threeCtx.controls.update();
    preRenderCallbacksRef.current.forEach((cb) => cb());
    onFitCamera?.();
  };

  const fitCamera = () => {
    applyCameraBoxFit(computeVisibleLiveBox(), true);
  };

  const fitVisibleCamera = () => {
    applyCameraBoxFit(computeVisibleLiveBox(), false);
  };

  // Build role-colored surface patch meshes, true unsplit quad/tri edge overlays & BVH trees on MAG2 reload.
  useEffect(() => {
    const group = surfaceGroupRef.current;
    if (!group || !threeCtx) return;

    baseBoxRef.current.makeEmpty();
    hasMovingRef.current = false;

    if (surface) {
      const hasMoving = surface.zones.some((z) => z.meta.patches.some((p) => p.motion === "deform"));
      hasMovingRef.current = hasMoving;
      const edgeColor = theme === "light" ? 0x1e293b : 0xcbd5e1;
      const nextEntries: PatchEntry[] = [];
      const nextZonePosAttrs = new Map<number, THREE.BufferAttribute>();
      let globalPatchIdx = 0;
      for (const zone of surface.zones) {
        const hasTrueEdges = zone.edgeIndices && zone.edgeIndices.length > 0;
        // One unsplit position buffer per zone keeps Wireframe / Surface+Edges aligned with edgeIndices.
        const zonePosAttr = new THREE.BufferAttribute(zone.positions.slice(), 3);
        nextZonePosAttrs.set(zone.meta.zone_index, zonePosAttr);
        for (const patch of zone.meta.patches) {
          const patchIdx = globalPatchIdx;
          globalPatchIdx += 1;
          const subIdx = zone.indices.slice(patch.tri_start * 3, (patch.tri_start + patch.tri_count) * 3);
          const split = buildCreaseSplitGeometry(zone.positions, subIdx, DEFAULT_CREASE_ANGLE_DEG);
          const posAttr = new THREE.BufferAttribute(split.positions, 3);
          const geo = new THREE.BufferGeometry();
          geo.setAttribute("position", posAttr);
          geo.setIndex(new THREE.BufferAttribute(split.indices, 1));
          geo.computeVertexNormals();
          // UI-2: Compute bbox strictly over this patch's compact vertex buffer.
          geo.computeBoundingBox();
          geo.computeBoundingSphere();
          geo.computeBoundsTree?.();
          if (geo.boundingBox && !geo.boundingBox.isEmpty()) baseBoxRef.current.union(geo.boundingBox);

          const roleColor = patchKindColorHex(patch.kind, patch.motion, theme);
          const mat = new THREE.MeshStandardMaterial({
            color: roleColor,
            roughness: 0.52,
            metalness: 0.12,
            side: THREE.DoubleSide,
            wireframe: false
          });
          const mesh = new THREE.Mesh(geo, mat);
          mesh.frustumCulled = false;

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
            // Share the unsplit per-zone BufferAttribute so edgeIndices stay valid across MAG1 updates.
            edgeGeometry = new THREE.BufferGeometry();
            edgeGeometry.setAttribute("position", zonePosAttr);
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
          edgeObject.frustumCulled = false;
          edgeObject.raycast = () => undefined;

          group.add(mesh);
          group.add(edgeObject);
          nextEntries.push({
            zoneIndex: zone.meta.zone_index,
            patchName: patch.name,
            kind: patch.kind,
            motion: patch.motion,
            globalPatchIndex: patchIdx,
            key: `patch:${zone.meta.zone_index}:${patch.name}`,
            pickable: true,
            mesh,
            edgeObject,
            edgeGeometry,
            geometry: geo,
            srcVertMap: split.srcVertMap
          });
        }
      }
      zonePosAttrsRef.current = nextZonePosAttrs;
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
      zonePosAttrsRef.current.clear();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [surface, threeCtx]);

  // Build Feature Edges from raw CGNS patch boundaries union CGNS BAR_2 feature edges.
  useEffect(() => {
    const group = featureEdgesGroupRef.current;
    if (!group || !threeCtx) return;
    disposeObjectGroup(group);
    if (!surface || !showFeatureEdges) return;
    const feMat = new THREE.LineBasicMaterial({
      color: theme === "light" ? 0x0f172a : 0xf1f5f9,
      transparent: true,
      opacity: theme === "light" ? 0.78 : 0.84,
      depthWrite: false
    });
    for (const zone of surface.zones) {
      const nVerts = zone.meta.n_verts || zone.positions.length / 3;
      const srcCoords = liveCoords[zone.meta.zone_index] ?? zone.positions;
      const posArr =
        srcCoords.length === nVerts * 3 ? srcCoords.slice() : zone.positions.slice();
      const sharedPairs = extractZoneFeatureEdgePairs(zone);
      if (sharedPairs.length === 0) continue;
      const geo = new THREE.BufferGeometry();
      geo.setAttribute("position", new THREE.BufferAttribute(posArr, 3));
      geo.setIndex(new THREE.BufferAttribute(new Uint32Array(sharedPairs), 1));
      const lines = new THREE.LineSegments(geo, feMat);
      lines.renderOrder = 10;
      lines.frustumCulled = false;
      lines.raycast = () => undefined;
      lines.userData = { zoneIndex: zone.meta.zone_index };
      group.add(lines);
    }
    return () => {
      disposeObjectGroup(group);
      feMat.dispose();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [surface, showFeatureEdges, theme, threeCtx]);

  // Keep Feature Edges synced to live MAG1 deformation coordinates.
  useEffect(() => {
    const group = featureEdgesGroupRef.current;
    if (!group || !showFeatureEdges) return;
    for (const child of group.children) {
      const zi = child.userData?.zoneIndex as number | undefined;
      if (zi === undefined) continue;
      const coords = liveCoords[zi];
      if (!coords) continue;
      const ls = child as THREE.LineSegments;
      const attr = ls.geometry.getAttribute("position") as THREE.BufferAttribute | undefined;
      if (attr && attr.array.length === coords.length) {
        (attr.array as Float32Array).set(coords);
        attr.needsUpdate = true;
        ls.geometry.computeBoundingSphere();
      }
    }
  }, [liveCoords, showFeatureEdges]);

  // Rebuild dynamic bbox-scaled gradient-fade axes flush on y = 0 after baseBoxRef is populated.
  useEffect(() => {
    if (!threeCtx) return;
    const oldAxes = axesRef.current;
    if (oldAxes) {
      threeCtx.scene.remove(oldAxes);
      disposeObjectGroup(oldAxes);
    }
    const axisLen = baseBoxRef.current.isEmpty()
      ? 0.35
      : Math.max(0.04, Math.min(50, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.45));
    const nextAxes = buildFadeAxesGroup(axisLen, theme);
    nextAxes.visible = showAxes;
    threeCtx.scene.add(nextAxes);
    axesRef.current = nextAxes;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [surface, theme, threeCtx]);

  // Bind reference grid and coordinate axes visibility toggles.
  useEffect(() => {
    if (gridRef.current) gridRef.current.visible = showGrid && effectiveGridPlane !== "off";
    if (axesRef.current) axesRef.current.visible = showAxes;
  }, [showGrid, effectiveGridPlane, showAxes, threeCtx]);

  // Sync UI-4 navInputMode into controls.
  useEffect(() => {
    if (threeCtx) threeCtx.controls.navInputMode = effectiveNavInput;
  }, [threeCtx, effectiveNavInput]);

  // UI-2: Handle external Fit Visible / Home View triggers and 'F' hotkey.
  useEffect(() => {
    if (onFitVisibleTrigger !== lastFitVisibleTriggerRef.current) {
      lastFitVisibleTriggerRef.current = onFitVisibleTrigger;
      fitVisibleCamera();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [onFitVisibleTrigger]);

  useEffect(() => {
    if (onHomeViewTrigger !== lastHomeTriggerRef.current) {
      lastHomeTriggerRef.current = onHomeViewTrigger;
      fitCamera();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [onHomeViewTrigger]);

  useEffect(() => {
    const onKeyDown = (ev: KeyboardEvent) => {
      const el = ev.target as HTMLElement | null;
      if (el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable)) return;
      if ((ev.key === "f" || ev.key === "F") && !ev.metaKey && !ev.ctrlKey && !ev.altKey) {
        ev.preventDefault();
        fitVisibleCamera();
      }
    };
    const onViewportCmd = (ev: Event) => {
      const detail = (ev as CustomEvent<{
        type: string;
        clientX?: number;
        clientY?: number;
        plane?: "xy" | "xz" | "yz" | "off";
        mode?: "auto" | "mouse" | "trackpad";
      }>).detail;
      if (!detail) return;
      if (detail.type === "fit_visible") fitVisibleCamera();
      else if (detail.type === "home_view") fitCamera();
      else if (detail.type === "zoom_to_box") zoomToBoxActiveRef.current = true;
      else if (detail.type === "reset_pivot" && threeCtx) {
        threeCtx.controls.pinnedPivot = null;
        if (pivotMarkerRef.current) pivotMarkerRef.current.visible = false;
      } else if (
        detail.type === "set_pivot_at_cursor" &&
        threeCtx &&
        typeof detail.clientX === "number" &&
        typeof detail.clientY === "number"
      ) {
        const hit = threeCtx.controls.pickPivot?.(detail.clientX, detail.clientY);
        if (hit) {
          threeCtx.controls.pinnedPivot = hit.clone();
          if (pivotMarkerRef.current) {
            pivotMarkerRef.current.position.copy(hit);
            pivotMarkerRef.current.scale.setScalar(
              Math.max(0.01, threeCtx.perspCamera.position.distanceTo(threeCtx.controls.target) * 0.015)
            );
            pivotMarkerRef.current.visible = true;
          }
        }
      } else if (detail.type === "set_grid_plane" && detail.plane) {
        setGridPlanePref(detail.plane);
        try {
          window.localStorage.setItem("mesh_amoeba_grid_plane", detail.plane);
        } catch {
          // ignore
        }
      } else if (detail.type === "set_nav_input" && detail.mode) {
        setNavInputPref(detail.mode);
        try {
          window.localStorage.setItem("mesh_amoeba_nav_input", detail.mode);
        } catch {
          // ignore
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    window.addEventListener("mesh-amoeba-viewport-cmd", onViewportCmd);
    return () => {
      window.removeEventListener("keydown", onKeyDown);
      window.removeEventListener("mesh-amoeba-viewport-cmd", onViewportCmd);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [threeCtx, surface, effectiveGridPlane]);

  // UI-8: Opaque vertexColors coverage overlay + 1-px cut-contour LineSegments (never mat.transparent!).
  useEffect(() => {
    const group = coverageGroupRef.current;
    if (!group || !threeCtx) return;
    disposeObjectGroup(group);
    if (!coverageOverlay?.enabled || !surface) return;

    const cInside = [0.22, 0.78, 0.9];
    const cCut = [0.58, 0.62, 0.68];
    const cMixed = [0.96, 0.68, 0.16];
    const cInvalid = [0.92, 0.25, 0.25];
    const contourVerts: number[] = [];

    for (const zone of surface.zones) {
      const vStatus = coverageOverlay.zones[zone.meta.zone_index];
      if (!vStatus) continue;
      const pos = liveCoords[zone.meta.zone_index] ?? zone.positions;
      const triPos: number[] = [];
      const triCol: number[] = [];

      for (const patch of zone.meta.patches) {
        if (patch.kind === "internal") continue;
        const start = patch.tri_start;
        const end = start + patch.tri_count;
        for (let t = start; t < end; t += 1) {
          const i0 = zone.indices[t * 3];
          const i1 = zone.indices[t * 3 + 1];
          const i2 = zone.indices[t * 3 + 2];
          const s0 = vStatus[i0] ?? 0;
          const s1 = vStatus[i1] ?? 0;
          const s2 = vStatus[i2] ?? 0;
          if (s0 === 0 || s1 === 0 || s2 === 0) continue;

          const hasInvalid = s0 === 3 || s1 === 3 || s2 === 3;
          const hasIn = s0 === 1 || s1 === 1 || s2 === 1;
          const hasCut = s0 === 2 || s1 === 2 || s2 === 2;
          const col = hasInvalid ? cInvalid : hasIn && hasCut ? cMixed : hasIn ? cInside : cCut;

          const idxs = [i0, i1, i2];
          for (let c = 0; c < 3; c += 1) {
            const vi = idxs[c] * 3;
            triPos.push(pos[vi], pos[vi + 1], pos[vi + 2]);
            triCol.push(col[0], col[1], col[2]);
          }
          if (hasIn && (hasCut || hasInvalid)) {
            const pairs: Array<[number, number, number, number]> = [
              [i0, i1, s0, s1],
              [i1, i2, s1, s2],
              [i2, i0, s2, s0]
            ];
            for (const [a, b, sa, sb] of pairs) {
              if ((sa === 1) !== (sb === 1)) {
                const mx = 0.5 * (pos[a * 3] + pos[b * 3]);
                const my = 0.5 * (pos[a * 3 + 1] + pos[b * 3 + 1]);
                const mz = 0.5 * (pos[a * 3 + 2] + pos[b * 3 + 2]);
                contourVerts.push(mx, my, mz);
              }
            }
          }
        }
      }

      if (triPos.length > 0) {
        const geo = new THREE.BufferGeometry();
        geo.setAttribute("position", new THREE.BufferAttribute(new Float32Array(triPos), 3));
        geo.setAttribute("color", new THREE.BufferAttribute(new Float32Array(triCol), 3));
        geo.computeVertexNormals();
        const mat = new THREE.MeshStandardMaterial({
          vertexColors: true,
          roughness: 0.62,
          metalness: 0.05,
          side: THREE.DoubleSide,
          depthWrite: true,
          polygonOffset: true,
          polygonOffsetFactor: -1,
          polygonOffsetUnits: -1
        });
        const mesh = new THREE.Mesh(geo, mat);
        mesh.renderOrder = 3;
        mesh.raycast = () => undefined;
        group.add(mesh);
      }
    }

    if (contourVerts.length >= 6) {
      const evenLen = contourVerts.length - (contourVerts.length % 6);
      const lg = new THREE.BufferGeometry();
      lg.setAttribute(
        "position",
        new THREE.BufferAttribute(new Float32Array(contourVerts.slice(0, evenLen)), 3)
      );
      const lm = new THREE.LineBasicMaterial({ color: 0xf59e0b, depthTest: false });
      const lines = new THREE.LineSegments(lg, lm);
      lines.renderOrder = 12;
      lines.raycast = () => undefined;
      group.add(lines);
    }

    return () => {
      disposeObjectGroup(group);
    };
  }, [coverageOverlay, surface, liveCoords, threeCtx]);

  // Render optional 3D cylindrical reference axis arrow (origin + axis) after baseBoxRef is populated.
  useEffect(() => {
    const group = refAxisGroupRef.current;
    if (!group || !threeCtx || !referenceAxis) return;
    const dir = new THREE.Vector3(referenceAxis.axis[0], referenceAxis.axis[1], referenceAxis.axis[2]);
    if (dir.lengthSq() < 1e-12) return;
    dir.normalize();
    const len = baseBoxRef.current.isEmpty()
      ? 1.0
      : Math.max(0.2, baseBoxRef.current.getSize(new THREE.Vector3()).length() * 0.7);
    const origin = new THREE.Vector3(
      referenceAxis.origin[0],
      referenceAxis.origin[1],
      referenceAxis.origin[2]
    );
    const start = origin.clone().addScaledVector(dir, -len * 0.35);
    const lineGeo = new THREE.BufferGeometry().setFromPoints([
      start,
      origin.clone().addScaledVector(dir, len)
    ]);
    const color = theme === "light" ? 0x0284c7 : 0x38bdf8;
    const lineMat = new THREE.LineBasicMaterial({ color, depthTest: false, transparent: true, opacity: 0.9 });
    const line = new THREE.Line(lineGeo, lineMat);
    line.renderOrder = 15;
    const arrow = new THREE.ArrowHelper(dir, origin, len, color, len * 0.14, len * 0.065);
    arrow.renderOrder = 16;
    group.add(line, arrow);
    return () => {
      group.remove(line, arrow);
      lineGeo.dispose();
      lineMat.dispose();
      arrow.dispose();
    };
  }, [referenceAxis, surface, theme, threeCtx]);

  // Restore saved per-tab camera on mount / tabKey switch or explicit same-tab replay camera change.
  useEffect(() => {
    if (!threeCtx) return;
    const saved = initialCamera;
    if (!saved) return;
    const isTabSwitch = restoredTabKeyRef.current !== tabKey;
    const isNewCamRef = lastAppliedCamRef.current !== saved;
    if (!isTabSwitch && !isNewCamRef) return;
    const cam = activeCameraRef.current ?? threeCtx.perspCamera;
    const posDiff = Math.hypot(
      cam.position.x - saved.position[0],
      cam.position.y - saved.position[1],
      cam.position.z - saved.position[2]
    );
    const tgtDiff = Math.hypot(
      threeCtx.controls.target.x - saved.target[0],
      threeCtx.controls.target.y - saved.target[1],
      threeCtx.controls.target.z - saved.target[2]
    );
    if (!isTabSwitch && posDiff < 1e-4 && tgtDiff < 1e-4) {
      lastAppliedCamRef.current = saved;
      return;
    }
    restoredTabKeyRef.current = tabKey;
    lastAppliedCamRef.current = saved;
    cameraAnimRef.current = null;
    threeCtx.perspCamera.position.set(saved.position[0], saved.position[1], saved.position[2]);
    threeCtx.orthoCamera.position.set(saved.position[0], saved.position[1], saved.position[2]);
    if (saved.up) {
      threeCtx.perspCamera.up.set(saved.up[0], saved.up[1], saved.up[2]).normalize();
      threeCtx.orthoCamera.up.set(saved.up[0], saved.up[1], saved.up[2]).normalize();
    }
    threeCtx.controls.target.set(saved.target[0], saved.target[1], saved.target[2]);
    threeCtx.perspCamera.updateProjectionMatrix();
    if (containerRef.current) {
      syncOrthoFrustum(
        threeCtx.orthoCamera,
        threeCtx.perspCamera,
        threeCtx.controls.target,
        Math.max(1, containerRef.current.clientWidth),
        Math.max(1, containerRef.current.clientHeight)
      );
      if (typeof saved.orthoZoom === "number" && saved.orthoZoom > 0) {
        threeCtx.orthoCamera.zoom = saved.orthoZoom;
        threeCtx.orthoCamera.updateProjectionMatrix();
      }
    } else {
      if (typeof saved.orthoZoom === "number" && saved.orthoZoom > 0) {
        threeCtx.orthoCamera.zoom = saved.orthoZoom;
      }
      threeCtx.orthoCamera.updateProjectionMatrix();
    }
    threeCtx.controls.update();
    lastFitKeyRef.current = cameraFitKey;
  }, [tabKey, initialCamera, threeCtx, cameraFitKey]);

  // Fit camera strictly when cameraFitKey increments (unless tab already restored a saved camera).
  useEffect(() => {
    if (!surface || !threeCtx) return;
    if (cameraFitKey === lastFitKeyRef.current) return;
    lastFitKeyRef.current = cameraFitKey;
    fitCamera();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cameraFitKey, surface, threeCtx]);

  // Apply live MAG1 vertex coordinate updates in-place, or restore baseline when liveCoords is cleared.
  useEffect(() => {
    for (const [zi, zonePosAttr] of zonePosAttrsRef.current.entries()) {
      const coords =
        liveCoords[zi] ?? surface?.zones.find((z) => z.meta.zone_index === zi)?.positions;
      if (!coords || zonePosAttr.array.length !== coords.length) continue;
      (zonePosAttr.array as Float32Array).set(coords);
      zonePosAttr.needsUpdate = true;
    }
    for (const entry of patchEntriesRef.current) {
      const coords =
        liveCoords[entry.zoneIndex] ??
        surface?.zones.find((z) => z.meta.zone_index === entry.zoneIndex)?.positions;
      const zpa = zonePosAttrsRef.current.get(entry.zoneIndex);
      if (!coords || !zpa || zpa.array.length !== coords.length) continue;
      const attr = entry.geometry.getAttribute("position") as THREE.BufferAttribute;
      syncCreaseSplitPositions(attr.array as Float32Array, coords, entry.srcVertMap);
      attr.needsUpdate = true;
      entry.geometry.computeVertexNormals();
      entry.geometry.computeBoundingSphere();
      if (entry.edgeGeometry) {
        entry.edgeGeometry.computeBoundingSphere();
      }
    }
  }, [liveCoords, surface, threeCtx]);

  // Update 3-state visibility, Surface/Surface+Edges/Wireframe renderMode, theme color & selection.
  useEffect(() => {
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
      const isSelected = selectedKeySet.has(entry.key);
      const mat = entry.mesh.material as THREE.MeshStandardMaterial;
      const edgeMat = entry.edgeObject.material as THREE.LineBasicMaterial | THREE.MeshBasicMaterial;
      const baseColor =
        surfaceColorMode === "patch"
          ? getPatchColorHex(entry.globalPatchIndex, theme)
          : patchKindColorHex(entry.kind, entry.motion, theme);
      const prevVisible = entry.mesh.visible;
      const prevTransparent = mat.transparent;
      const prevPolygonOffset = mat.polygonOffset;
      const prevWireframe = mat.wireframe;
      const prevEdgeOpacity = edgeMat.opacity;

      mat.color.setHex(baseColor);
      mat.roughness = 0.52;
      mat.metalness = 0.12;
      edgeMat.color.setHex(isSelected ? activeEdgeColor : edgeColor);

      const wantEdges = renderMode === "surface_edges";
      const wantWire = renderMode === "wireframe";
      const xrayMode = xrayUnselectedOnSelect && selectedKeySet.size > 0;
      mat.wireframe = false;
      mat.polygonOffset = wantEdges || showFeatureEdges || (xrayMode && isSelected);
      mat.polygonOffsetFactor = 1;
      mat.polygonOffsetUnits = 1;

      if (mode === "hidden") {
        entry.mesh.visible = false;
        entry.edgeObject.visible = false;
        entry.pickable = false;
      } else if (wantWire) {
        // Diagonal-free quad/tri wireframe: hide triangulated solid mesh, show true unsplit edges.
        entry.mesh.visible = false;
        entry.edgeObject.visible = true;
        entry.pickable = mode !== "ghost";
        edgeMat.color.setHex(isSelected ? activeEdgeColor : baseColor);
        edgeMat.opacity = mode === "ghost" ? 0.2 : xrayMode && !isSelected ? 0.18 : 0.92;
      } else if (xrayMode && !isSelected) {
        // Solid X-ray on unselected patches (no mesh edges) when xrayUnselectedOnSelect is active.
        entry.mesh.visible = true;
        entry.edgeObject.visible = false;
        entry.pickable = mode !== "ghost";
        mat.transparent = true;
        mat.opacity = 0.16;
        mat.depthWrite = false;
      } else if (xrayMode && isSelected) {
        entry.mesh.visible = true;
        entry.edgeObject.visible = wantEdges;
        edgeMat.opacity = 0.65;
        entry.pickable = true;
        mat.transparent = false;
        mat.opacity = 1.0;
        mat.depthWrite = true;
      } else if (mode === "ghost") {
        entry.mesh.visible = true;
        entry.edgeObject.visible = wantEdges;
        edgeMat.opacity = isSelected ? 0.85 : 0.28;
        // Exclude ghost surfaces from raycast picking so interior geometry is directly clickable.
        entry.pickable = false;
        mat.transparent = true;
        mat.opacity = 0.16;
        mat.depthWrite = false;
      } else {
        entry.mesh.visible = true;
        entry.edgeObject.visible = wantEdges;
        edgeMat.opacity = isSelected ? 0.85 : 0.36;
        entry.pickable = true;
        mat.transparent = false;
        mat.opacity = 1.0;
        mat.depthWrite = true;
      }

      mat.emissive.setHex(isSelected ? 0x1a5fb4 : 0x000000);
      mat.emissiveIntensity = isSelected ? 0.35 : 0.0;

      // Always recompile shader state when transparency, wireframe, polygonOffset, or visibility transitions.
      if (
        mat.transparent !== prevTransparent ||
        mat.polygonOffset !== prevPolygonOffset ||
        mat.wireframe !== prevWireframe ||
        entry.mesh.visible !== prevVisible
      ) {
        mat.needsUpdate = true;
      }
      if (edgeMat.opacity !== prevEdgeOpacity || entry.mesh.visible !== prevVisible) {
        edgeMat.needsUpdate = true;
      }
    }
  }, [
    surface,
    threeCtx,
    theme,
    surfaceColorMode,
    xrayUnselectedOnSelect,
    globalSurfaceMode,
    surfaceModes,
    hiddenKeys,
    renderMode,
    showFeatureEdges,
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

  // Render volume slice scaled-Jacobian heatmap (SJ <= 0 bright magenta) + cell-boundary wireframe.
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
        side: THREE.DoubleSide,
        polygonOffset: true,
        polygonOffsetFactor: 1,
        polygonOffsetUnits: 1
      });
      const sliceMesh = new THREE.Mesh(geo, mat);
      sliceMesh.renderOrder = 1;
      group.add(sliceMesh);

      if (sliceData.edge_positions && sliceData.edge_positions.length >= 6) {
        const edgeGeo = new THREE.BufferGeometry();
        edgeGeo.setAttribute(
          "position",
          new THREE.BufferAttribute(new Float32Array(sliceData.edge_positions), 3)
        );
        const edgeMat = new THREE.LineBasicMaterial({
          color: 0x0f172a,
          transparent: true,
          opacity: 0.65
        });
        const edgeLines = new THREE.LineSegments(edgeGeo, edgeMat);
        edgeLines.renderOrder = 2;
        edgeLines.raycast = () => undefined;
        group.add(edgeLines);
      }
    }
    return () => {
      disposeObjectGroup(group);
    };
  }, [sliceEnabled, sliceData, threeCtx]);

  // Render 3D inverted/negative volume cells overlay with glowing faces and crisp edges.
  useEffect(() => {
    const group = negativeCellsGroupRef.current;
    if (!group || !threeCtx) return;
    if (showNegativeCells && negativeCells && negativeCells.shown_count > 0) {
      if (negativeCells.tri_positions.length >= 9) {
        const triGeo = new THREE.BufferGeometry();
        triGeo.setAttribute(
          "position",
          new THREE.BufferAttribute(new Float32Array(negativeCells.tri_positions), 3)
        );
        const triMat = new THREE.MeshBasicMaterial({
          color: 0xff006e,
          transparent: true,
          opacity: 0.62,
          side: THREE.DoubleSide,
          depthTest: false,
          depthWrite: false
        });
        const triMesh = new THREE.Mesh(triGeo, triMat);
        triMesh.renderOrder = 24;
        triMesh.raycast = () => undefined;
        group.add(triMesh);
      }
      if (negativeCells.edge_positions.length >= 6) {
        const edgeGeo = new THREE.BufferGeometry();
        edgeGeo.setAttribute(
          "position",
          new THREE.BufferAttribute(new Float32Array(negativeCells.edge_positions), 3)
        );
        const edgeMat = new THREE.LineBasicMaterial({
          color: 0xff2a85,
          transparent: true,
          opacity: 0.95,
          depthTest: false,
          depthWrite: false
        });
        const edgeLines = new THREE.LineSegments(edgeGeo, edgeMat);
        edgeLines.renderOrder = 25;
        edgeLines.raycast = () => undefined;
        group.add(edgeLines);
      }
    }
    return () => {
      disposeObjectGroup(group);
    };
  }, [negativeCells, showNegativeCells, threeCtx]);

  // Align camera orthogonally to the active meridional half-plane when triggered.
  useEffect(() => {
    if (!threeCtx || !alignMeridionalTrigger) return;
    const frameOrigin: Vec3 = cylindricalFrame?.origin ?? referenceAxis?.origin ?? [0, 0, 0];
    const frameAxis: Vec3 = cylindricalFrame?.axis ?? referenceAxis?.axis ?? [0, 0, 1];
    const mf = meridionalFrameFromAxis(frameOrigin, frameAxis, meridionalSliceThetaDeg);
    animateToView(mf.normal, mf.er);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [alignMeridionalTrigger, threeCtx]);

  // Render unified 3D meridional half-plane (live-warped flowpath, hub/shroud curves,
  // rotation axis r=0, and 2D FFD blocks) or revolved sector previews.
  useEffect(() => {
    const group = ffd2dPreviewGroupRef.current;
    if (!group || !threeCtx) return;
    const previews = (ffd2dPreviews ?? []) as Ffd2dPreviewData[];
    const wantHalfPlane = Boolean(showMeridionalHalfPlane);
    const wantRevolved = !wantHalfPlane && show2dFfdIn3d && previews.length > 0;
    if (!wantHalfPlane && !wantRevolved) {
      return () => {
        disposeObjectGroup(group);
      };
    }

    const frameOrigin: Vec3 =
      previews[0]?.origin ?? cylindricalFrame?.origin ?? referenceAxis?.origin ?? [0, 0, 0];
    const frameAxis: Vec3 =
      previews[0]?.axis ?? cylindricalFrame?.axis ?? referenceAxis?.axis ?? [0, 0, 1];
    const mf = meridionalFrameFromAxis(frameOrigin, frameAxis, meridionalSliceThetaDeg);
    const toV3 = (z: number, r: number) => {
      const p = mf.to3d(z, r);
      return new THREE.Vector3(p[0], p[1], p[2]);
    };

    const lineMat = new THREE.LineBasicMaterial({
      color: theme === "light" ? 0x0ea5e9 : 0x38bdf8,
      transparent: true,
      opacity: 0.78,
      depthWrite: false
    });
    const arcMat = new THREE.LineBasicMaterial({
      color: theme === "light" ? 0x0284c7 : 0x7dd3fc,
      transparent: true,
      opacity: 0.45,
      depthWrite: false
    });
    const extraMats: THREE.Material[] = [lineMat, arcMat];
    const noopRaycast = () => undefined;

    if (wantHalfPlane) {
      // Compute (z, r) bounds from flowpath, surface, and 2D previews.
      let zMin = Infinity;
      let zMax = -Infinity;
      let rMax = 0;
      const includeZR = (z: number, r: number) => {
        if (!Number.isFinite(z) || !Number.isFinite(r)) return;
        if (z < zMin) zMin = z;
        if (z > zMax) zMax = z;
        if (r > rMax) rMax = r;
      };
      if (meridionalFlowpath) {
        includeZR(meridionalFlowpath.bounds.z_min, meridionalFlowpath.bounds.r_min);
        includeZR(meridionalFlowpath.bounds.z_max, meridionalFlowpath.bounds.r_max);
      }
      for (const p of previews) {
        for (const cp of p.cpFlat) includeZR(cp[0], cp[1]);
      }
      if (surface) {
        const ezV = new THREE.Vector3(...mf.ez);
        const e1V = new THREE.Vector3(...mf.e1);
        const e2V = new THREE.Vector3(...mf.e2);
        const orgV = new THREE.Vector3(...mf.origin);
        const tmp = new THREE.Vector3();
        for (const zone of surface.zones) {
          const coords = liveCoords[zone.meta.zone_index] ?? zone.positions;
          const nV = Math.floor(coords.length / 3);
          const step = Math.max(1, Math.floor(nV / 150));
          for (let i = 0; i < nV; i += step) {
            tmp.set(coords[i * 3], coords[i * 3 + 1], coords[i * 3 + 2]).sub(orgV);
            includeZR(tmp.dot(ezV), Math.hypot(tmp.dot(e1V), tmp.dot(e2V)));
          }
        }
      }
      if (!Number.isFinite(zMin)) {
        zMin = -0.2;
        zMax = 0.2;
        rMax = 0.2;
      }
      const zSpan = Math.max(1e-3, zMax - zMin);
      const rSpan = Math.max(1e-3, rMax);
      const padZ = zSpan * 0.12;
      const padR = rSpan * 0.15;

      // Subtle translucent half-plane backing (r >= 0)
      const p00 = toV3(zMin - padZ, 0);
      const p10 = toV3(zMax + padZ, 0);
      const p11 = toV3(zMax + padZ, rMax + padR);
      const p01 = toV3(zMin - padZ, rMax + padR);
      const planeGeo = new THREE.BufferGeometry();
      planeGeo.setAttribute(
        "position",
        new THREE.BufferAttribute(
          new Float32Array([
            p00.x, p00.y, p00.z, p10.x, p10.y, p10.z, p11.x, p11.y, p11.z,
            p00.x, p00.y, p00.z, p11.x, p11.y, p11.z, p01.x, p01.y, p01.z
          ]),
          3
        )
      );
      const planeMat = new THREE.MeshBasicMaterial({
        color: theme === "light" ? 0x0ea5e9 : 0x38bdf8,
        transparent: true,
        opacity: 0.055,
        side: THREE.DoubleSide,
        depthWrite: false
      });
      extraMats.push(planeMat);
      const planeMesh = new THREE.Mesh(planeGeo, planeMat);
      planeMesh.renderOrder = 2;
      planeMesh.raycast = noopRaycast;
      group.add(planeMesh);

      // Highlighted rotation axis r = 0
      const axisGeo = new THREE.BufferGeometry().setFromPoints([
        toV3(zMin - padZ * 1.4, 0),
        toV3(zMax + padZ * 1.4, 0)
      ]);
      const axisMat = new THREE.LineBasicMaterial({
        color: theme === "light" ? 0x0369a1 : 0x7dd3fc,
        transparent: true,
        opacity: 0.9,
        depthWrite: false
      });
      extraMats.push(axisMat);
      const axisLine = new THREE.Line(axisGeo, axisMat);
      axisLine.renderOrder = 11;
      axisLine.raycast = noopRaycast;
      group.add(axisLine);

      // Half-plane outer border
      const borderGeo = new THREE.BufferGeometry().setFromPoints([p00, p10, p11, p01, p00]);
      const borderMat = new THREE.LineBasicMaterial({
        color: theme === "light" ? 0x0284c7 : 0x38bdf8,
        transparent: true,
        opacity: 0.28,
        depthWrite: false
      });
      extraMats.push(borderMat);
      const borderLine = new THREE.Line(borderGeo, borderMat);
      borderLine.renderOrder = 3;
      borderLine.raycast = noopRaycast;
      group.add(borderLine);

      let syncLineRes: (() => void) | null = null;
      const lineMatsToSync: LineMaterial[] = [];
      if (showMeridionalFlowpath && surface) {
        const ezV = new THREE.Vector3(...mf.ez);
        const e1V = new THREE.Vector3(...mf.e1);
        const e2V = new THREE.Vector3(...mf.e2);
        const orgV = new THREE.Vector3(...mf.origin);
        const erV = new THREE.Vector3(...mf.er);
        const zonePalette = [0x0f766e, 0x2563eb, 0x16a34a, 0x7c3aed];
        const MAX_PROJECTED_EDGES = 150000;
        surface.zones.forEach((zone, zIdx) => {
          const coords = liveCoords[zone.meta.zone_index] ?? zone.positions;
          const pushPt = (out: number[], vi: number) => {
            const dx = coords[vi * 3] - orgV.x;
            const dy = coords[vi * 3 + 1] - orgV.y;
            const dz = coords[vi * 3 + 2] - orgV.z;
            const zc = dx * ezV.x + dy * ezV.y + dz * ezV.z;
            const c1 = dx * e1V.x + dy * e1V.y + dz * e1V.z;
            const c2 = dx * e2V.x + dy * e2V.y + dz * e2V.z;
            const rc = Math.hypot(c1, c2);
            out.push(
              orgV.x + zc * ezV.x + rc * erV.x,
              orgV.y + zc * ezV.y + rc * erV.y,
              orgV.z + zc * ezV.z + rc * erV.z
            );
          };

          // Layer 1: full projected mesh wireframe (unstrided up to MAX_PROJECTED_EDGES).
          const wireVerts: number[] = [];
          if (zone.edgeIndices && zone.edgeIndices.length >= 2) {
            const totalEdges = Math.floor(zone.edgeIndices.length / 2);
            const step = totalEdges > MAX_PROJECTED_EDGES ? Math.ceil(totalEdges / MAX_PROJECTED_EDGES) : 1;
            for (let e = 0; e < totalEdges; e += step) {
              pushPt(wireVerts, zone.edgeIndices[e * 2]);
              pushPt(wireVerts, zone.edgeIndices[e * 2 + 1]);
            }
          } else {
            const totalTris = Math.floor(zone.indices.length / 3);
            const step = totalTris * 3 > MAX_PROJECTED_EDGES ? Math.ceil((totalTris * 3) / MAX_PROJECTED_EDGES) : 1;
            for (let t = 0; t < totalTris; t += step) {
              const a = zone.indices[t * 3];
              const b = zone.indices[t * 3 + 1];
              const c = zone.indices[t * 3 + 2];
              pushPt(wireVerts, a);
              pushPt(wireVerts, b);
              pushPt(wireVerts, b);
              pushPt(wireVerts, c);
              pushPt(wireVerts, c);
              pushPt(wireVerts, a);
            }
          }
          if (wireVerts.length >= 6) {
            const wg = new THREE.BufferGeometry();
            wg.setAttribute("position", new THREE.BufferAttribute(new Float32Array(wireVerts), 3));
            const wm = new THREE.LineBasicMaterial({
              color: zonePalette[zIdx % zonePalette.length],
              transparent: true,
              opacity: ffdEditMode === "baseline" ? 0.22 : 0.14,
              depthWrite: false
            });
            extraMats.push(wm);
            const wl = new THREE.LineSegments(wg, wm);
            wl.renderOrder = 11;
            wl.frustumCulled = false;
            wl.raycast = noopRaycast;
            group.add(wl);
          }

          // Layer 2: crisp projected feature-edge overlay (raw patch boundaries + CGNS BAR_2).
          const edgePairs = extractZoneFeatureEdgePairs(zone);
          const verts: number[] = [];
          for (let i = 0; i < edgePairs.length; i += 2) {
            pushPt(verts, edgePairs[i]);
            pushPt(verts, edgePairs[i + 1]);
          }
          if (verts.length >= 6) {
            const fg = new THREE.BufferGeometry();
            fg.setAttribute("position", new THREE.BufferAttribute(new Float32Array(verts), 3));
            const fm = new THREE.LineBasicMaterial({
              color: zonePalette[zIdx % zonePalette.length],
              transparent: true,
              opacity: ffdEditMode === "baseline" ? 0.72 : 0.45,
              depthWrite: false
            });
            extraMats.push(fm);
            const fl = new THREE.LineSegments(fg, fm);
            fl.renderOrder = 12;
            fl.frustumCulled = false;
            fl.raycast = noopRaycast;
            group.add(fl);
          }
        });
      }

      // Hub & shroud annotation curves rendered as solid thick 3.5 px Line2 segments (live-deformed in deform mode).
      if (showMeridionalAutoCurves && meridionalFlowpath) {
        const isDeform = ffdEditMode === "deform";
        const active2dBlk =
          isDeform && ffdBlocks
            ? ffdBlocks.find((b) => b.index === activeFfdBlockIndex && b.dim === 2) ??
              ffdBlocks.find((b) => b.dim === 2) ??
              null
            : null;
        const active2dLive = active2dBlk
          ? liveBlockCpCoords?.[active2dBlk.index - 1] ?? active2dBlk.cp_coords
          : null;
        const resW = Math.max(1, threeCtx.renderer.domElement.clientWidth || 1);
        const resH = Math.max(1, threeCtx.renderer.domElement.clientHeight || 1);
        const addCurve = (pts: [number, number][], color: number) => {
          if (pts.length < 2) return;
          const drawPts =
            active2dBlk && active2dLive
              ? deform2DMeridionalCurve(
                  pts,
                  active2dBlk.cp_coords0,
                  active2dLive,
                  [active2dBlk.n_cp[0] ?? 2, active2dBlk.n_cp[1] ?? 2],
                  [active2dBlk.degrees[0] ?? 1, active2dBlk.degrees[1] ?? 1]
                )
              : pts;
          const flat: number[] = new Array(drawPts.length * 3);
          for (let i = 0; i < drawPts.length; i += 1) {
            const p = toV3(drawPts[i][0], drawPts[i][1]);
            flat[i * 3] = p.x;
            flat[i * 3 + 1] = p.y;
            flat[i * 3 + 2] = p.z;
          }
          const g = new LineGeometry();
          g.setPositions(flat);
          const m = new LineMaterial({
            color,
            linewidth: 3.5,
            dashed: false,
            transparent: true,
            opacity: isDeform ? 0.92 : 0.98,
            depthTest: false,
            resolution: new THREE.Vector2(resW, resH)
          });
          extraMats.push(m);
          lineMatsToSync.push(m);
          const l = new Line2(g, m);
          l.renderOrder = 14;
          l.frustumCulled = false;
          l.raycast = noopRaycast;
          group.add(l);
        };
        if (meridionalFlowpath.zones && meridionalFlowpath.zones.length > 0) {
          const zColors: Array<[number, number]> = [
            [0x0d9488, 0xea580c],
            [0x2563eb, 0xd946ef],
            [0x16a34a, 0xd97706],
            [0x7c3aed, 0xca8a04]
          ];
          meridionalFlowpath.zones.forEach((zd, idx) => {
            const [hc, sc] = zColors[idx % zColors.length];
            addCurve(zd.hub_curve, hc);
            addCurve(zd.shroud_curve, sc);
          });
        } else {
          addCurve(meridionalFlowpath.hub_curve, 0x0d9488);
          addCurve(meridionalFlowpath.shroud_curve, 0xea580c);
        }
      }
      syncLineRes = () => {
        if (lineMatsToSync.length === 0) return;
        const w = Math.max(1, threeCtx.renderer.domElement.clientWidth || 1);
        const h = Math.max(1, threeCtx.renderer.domElement.clientHeight || 1);
        for (const lm of lineMatsToSync) lm.resolution.set(w, h);
      };
      if (lineMatsToSync.length > 0) preRenderCallbacksRef.current.add(syncLineRes);

      // Draw non-active 2D FFD preview outlines on the meridional half-plane.
      const active2dName = ffdBlocks?.find((b) => b.index === activeFfdBlockIndex)?.name;
      for (const p of previews) {
        if (p.blockName === active2dName) continue;
        for (const curve of p.curves) {
          if (curve.length < 2) continue;
          const g = new THREE.BufferGeometry().setFromPoints(curve.map(([z, r]) => toV3(z, r)));
          const l = new THREE.Line(g, lineMat);
          l.renderOrder = 15;
          l.frustumCulled = false;
          l.raycast = noopRaycast;
          group.add(l);
        }
      }
      return () => {
        if (syncLineRes) preRenderCallbacksRef.current.delete(syncLineRes);
        disposeObjectGroup(group);
        for (const m of extraMats) m.dispose();
      };
    } else if (wantRevolved) {
      for (const p of previews) {
        const origin = new THREE.Vector3(...p.origin);
        const ez = new THREE.Vector3(...mf.ez);
        const e1 = new THREE.Vector3(...mf.e1);
        const e2 = new THREE.Vector3(...mf.e2);
        const thMid = (meridionalSliceThetaDeg * Math.PI) / 180;
        const halfSpan = Math.max(0.08, (p.thetaMax - p.thetaMin) * 0.5);
        const tMin = thMid - halfSpan;
        const tMax = thMid + halfSpan;
        const to3dRev = (z: number, r: number, th: number) =>
          origin
            .clone()
            .addScaledVector(ez, z)
            .addScaledVector(e1, r * Math.cos(th))
            .addScaledVector(e2, r * Math.sin(th));
        for (const th of [tMin, tMax]) {
          for (const curve of p.curves) {
            if (curve.length < 2) continue;
            const g = new THREE.BufferGeometry().setFromPoints(curve.map(([z, r]) => to3dRev(z, r, th)));
            const l = new THREE.Line(g, lineMat);
            l.raycast = noopRaycast;
            group.add(l);
          }
        }
        const [nu, nv] = p.nCp;
        const cornerIdxs = [0, nu - 1, (nv - 1) * nu, nu * nv - 1];
        const segs = 24;
        for (const ci of cornerIdxs) {
          const cp = p.cpFlat[ci];
          if (!cp) continue;
          const [z, r] = cp;
          const pts: THREE.Vector3[] = [];
          for (let s = 0; s <= segs; s += 1) {
            const th = tMin + ((tMax - tMin) * s) / segs;
            pts.push(to3dRev(z, r, th));
          }
          const g = new THREE.BufferGeometry().setFromPoints(pts);
          const l = new THREE.Line(g, arcMat);
          l.raycast = noopRaycast;
          group.add(l);
        }
      }
    }

    return () => {
      disposeObjectGroup(group);
      for (const m of extraMats) m.dispose();
    };
  }, [
    showMeridionalHalfPlane,
    showMeridionalFlowpath,
    showMeridionalAutoCurves,
    show2dFfdIn3d,
    ffd2dPreviews,
    meridionalSliceThetaDeg,
    meridionalFlowpath,
    surface,
    liveCoords,
    ffdEditMode,
    ffdBlocks,
    liveBlockCpCoords,
    activeFfdBlockIndex,
    cylindricalFrame,
    referenceAxis,
    theme,
    threeCtx
  ]);

  // Render +/-1 pitch translucent ghost copies for periodic interface preview across all periodic zones.
  useEffect(() => {
    const group = periodicGhostGroupRef.current;
    const ghostSpecs = !periodicGhostPreview
      ? []
      : (Array.isArray(periodicGhostPreview) ? periodicGhostPreview : [periodicGhostPreview]).filter(
          (g) => g && g.enabled
        );
    if (!group || !threeCtx || ghostSpecs.length === 0) return;
    const ghostMat = new THREE.MeshStandardMaterial({
      color: theme === "light" ? 0x7c3aed : 0x8b5cf6,
      transparent: true,
      opacity: 0.18,
      roughness: 0.6,
      metalness: 0.05,
      side: THREE.DoubleSide,
      depthWrite: false
    });
    const noopRaycast = () => undefined;
    for (const spec of ghostSpecs) {
      const matrices = buildPitchMatrices(spec);
      if (!matrices) continue;
      const [matPlus, matMinus] = matrices;
      const targetZone = spec.zoneIndex;
      for (const entry of patchEntriesRef.current) {
        // Respect explicit visibility while keeping wireframe/ghost surfaces eligible for ±1 pitch previews.
        const vis = getPatchVisibility(
          globalSurfaceMode,
          surfaceModes,
          entry.zoneIndex,
          entry.patchName,
          hiddenKeys
        );
        if (vis === "hidden") continue;
        if (targetZone !== undefined && entry.zoneIndex !== targetZone) continue;
        // Reuse entry.geometry so live deformation frames propagate without reallocating.
        const mPlus = new THREE.Mesh(entry.geometry, ghostMat);
        mPlus.matrixAutoUpdate = false;
        mPlus.matrix.copy(matPlus);
        mPlus.matrixWorldNeedsUpdate = true;
        mPlus.frustumCulled = false;
        mPlus.raycast = noopRaycast;
        const mMinus = new THREE.Mesh(entry.geometry, ghostMat);
        mMinus.matrixAutoUpdate = false;
        mMinus.matrix.copy(matMinus);
        mMinus.matrixWorldNeedsUpdate = true;
        mMinus.frustumCulled = false;
        mMinus.raycast = noopRaycast;
        group.add(mPlus, mMinus);
      }
    }
    return () => {
      while (group.children.length > 0) {
        group.remove(group.children[0]);
      }
      ghostMat.dispose();
    };
  }, [
    periodicGhostPreview,
    surface,
    theme,
    globalSurfaceMode,
    surfaceModes,
    hiddenKeys,
    renderMode,
    threeCtx
  ]);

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

  return (
    <div className="viewport-wrap">
      <div ref={containerRef} style={{ width: "100%", height: "100%" }} />

      <FFDGizmo
        scene={threeCtx?.scene ?? null}
        camera={activeCamera}
        domElement={threeCtx?.renderer.domElement ?? null}
        orbitControls={threeCtx?.controls ?? null}
        ffd={ffd}
        ffdBlocks={ffdBlocks}
        activeFfdBlockIndex={activeFfdBlockIndex}
        cpCoords={cpCoords}
        liveBlockCpCoords={liveBlockCpCoords}
        visible={effectiveShowFfd}
        soloActiveFfd={soloActiveFfd}
        showBsplineOutline={showBsplineOutline}
        gizmoActive={effectiveGizmoActive}
        gizmoTransformMode={gizmoTransformMode}
        selectionBoxMode={selectionBoxMode}
        cylindricalFrame={cylindricalFrame ?? referenceAxis ?? null}
        meridionalSliceThetaDeg={meridionalSliceThetaDeg}
        isCurvilinearParamSpace={isCurvilinearParamSpace}
        cpStatusMap={cpStatusMap}
        hoveredClampFace={hoveredClampFace}
        showClampFaceLabels={showClampFaceLabels}
        ffdEditMode={ffdEditMode}
        selectedCpIndex={selection.kind === "cp" ? selection.index : null}
        selectedCpIndices={selectedCpIndices}
        onSelectCp={onSelectCp}
        onSelectCpIndices={onSelectCpIndices}
        onCpDelta={onCpDelta}
        onCpDragEnd={onCpDragEnd}
        onCpsBatchDelta={onCpsBatchDelta}
        onCpsBatchDragEnd={onCpsBatchDragEnd}
        onBaselineCpChange={onBaselineCpChange}
        onBaselineCpsBatchChange={onBaselineCpsBatchChange}
        onCp2dDragEnd={onCp2dDragEnd}
        onCps2dBatchDragEnd={onCps2dBatchDragEnd}
        onBaselineCp2dChange={onBaselineCp2dChange}
        onBaselineCp2dBatchChange={onBaselineCp2dBatchChange}
        preRenderCallbacks={preRenderCallbacksRef.current}
        layerEditMode={layerEditMode}
        onInsertLayer={onInsertLayer}
        onDeleteLayer={onDeleteLayer}
      />

      {marquee && (
        <div
          style={{
            position: "absolute",
            left: Math.min(marquee.x1, marquee.x2),
            top: Math.min(marquee.y1, marquee.y2),
            width: Math.abs(marquee.x2 - marquee.x1),
            height: Math.abs(marquee.y2 - marquee.y1),
            border: "1px solid #2563eb",
            background: "rgba(37, 99, 235, 0.14)",
            pointerEvents: "none",
            zIndex: 15
          }}
        />
      )}

      {navMenu && (
        <div
          className="acrylic-popover"
          style={{
            position: "fixed",
            left: navMenu.x,
            top: navMenu.y,
            zIndex: 60,
            minWidth: 196,
            padding: 4,
            borderRadius: 6,
            display: "flex",
            flexDirection: "column",
            gap: 2,
            fontSize: 12
          }}
          onMouseLeave={() => setNavMenu(null)}
        >
          {navMenu.hitPoint && (
            <button
              className="cad-menu-item"
              onClick={() => {
                if (!threeCtx || !navMenu.hitPoint) return;
                const [x, y, z] = navMenu.hitPoint;
                threeCtx.controls.pinnedPivot = new THREE.Vector3(x, y, z);
                if (pivotMarkerRef.current) {
                  pivotMarkerRef.current.position.set(x, y, z);
                  pivotMarkerRef.current.scale.setScalar(
                    Math.max(0.01, threeCtx.perspCamera.position.distanceTo(threeCtx.controls.target) * 0.015)
                  );
                  pivotMarkerRef.current.visible = true;
                }
                setNavMenu(null);
              }}
            >
              Set Center of Rotation Here
            </button>
          )}
          <button
            className="cad-menu-item"
            onClick={() => {
              if (!threeCtx) return;
              threeCtx.controls.pinnedPivot = null;
              if (pivotMarkerRef.current) pivotMarkerRef.current.visible = false;
              setNavMenu(null);
            }}
          >
            Reset Center of Rotation
          </button>
          <button
            className="cad-menu-item"
            onClick={() => {
              fitVisibleCamera();
              setNavMenu(null);
            }}
          >
            Fit Visible (F)
          </button>
          <button
            className="cad-menu-item"
            onClick={() => {
              fitCamera();
              setNavMenu(null);
            }}
          >
            Home View
          </button>
          <button
            className="cad-menu-item"
            onClick={() => {
              zoomToBoxActiveRef.current = true;
              setNavMenu(null);
            }}
          >
            Zoom to Box
          </button>
          <div style={{ borderTop: "1px solid var(--colorNeutralStroke2)", margin: "2px 0" }} />
          <div style={{ display: "flex", gap: 2, padding: "2px 4px", fontSize: 10.5 }}>
            <span style={{ opacity: 0.7, marginRight: 4 }}>Grid:</span>
            {(["xy", "xz", "yz", "off"] as const).map((gp) => (
              <button
                key={gp}
                className="cad-menu-item"
                style={{ fontWeight: effectiveGridPlane === gp ? 700 : 400, padding: "1px 4px" }}
                onClick={() => {
                  setGridPlanePref(gp);
                  try {
                    window.localStorage.setItem("mesh_amoeba_grid_plane", gp);
                  } catch {
                    // ignore
                  }
                  setNavMenu(null);
                }}
              >
                {gp.toUpperCase()}
              </button>
            ))}
          </div>
          <div style={{ display: "flex", gap: 2, padding: "2px 4px", fontSize: 10.5 }}>
            <span style={{ opacity: 0.7, marginRight: 4 }}>Input:</span>
            {(["auto", "mouse", "trackpad"] as const).map((nm) => (
              <button
                key={nm}
                className="cad-menu-item"
                style={{ fontWeight: effectiveNavInput === nm ? 700 : 400, padding: "1px 4px" }}
                onClick={() => {
                  setNavInputPref(nm);
                  try {
                    window.localStorage.setItem("mesh_amoeba_nav_input", nm);
                  } catch {
                    // ignore
                  }
                  setNavMenu(null);
                }}
              >
                {nm}
              </button>
            ))}
          </div>
        </div>
      )}

      <ViewCube
        camera={activeCamera}
        theme={theme}
        onSelectView={animateToView}
      />

      {anyViolated && !constraintsStale && (
        <div className="violation-toast">
          VIOLATED — {violatedMsgs.slice(0, 2).join(" | ")}
        </div>
      )}

      {toastInfo && <div className="info-toast">{toastInfo}</div>}
    </div>
  );
}
