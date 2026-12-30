import * as THREE from "three";
import { describe, expect, it, vi } from "vitest";
import { DeformSocketClient } from "../api/client";
import type { AppStatePayload, Mag1Frame } from "../api/types";
import {
  DEFAULT_POST_SMOOTHING,
  normalizePostSmoothing
} from "../components/ConfigSectionEditor";
import {
  addMeasurePoint,
  clearMeasure,
  closeTab,
  computeMeasureStats,
  derivePreviewSyncStatus,
  formatPatchDisplayName,
  getPatchVisibility,
  guiReducer,
  initialStoreState,
  openOrFocusTab,
  reorderTabs,
  setTabCamera
} from "../state/store";
import { getPatchKindColor } from "../theme/cadTheme";
import { validateConnection } from "../workflow/dagValidation";
import {
  applyGroupTransform,
  computeCpClickSelection,
  computeFullCircleRotateAngle,
  installXYPlaneVisibilityGuard,
  pruneReverseTranslateHandles,
  upgradeRotateRingsToFullCircles
} from "../viewport/FFDGizmo";
import { WheelGestureTracker } from "../viewport/CadTrackballControls";
import {
  computeAdaptiveClipPlanes,
  getPatchColorCss,
  getPatchColorHex,
  slerpDirection
} from "../viewport/SceneView";
import {
  VIEWCUBE_GEOM,
  advanceViewCubeClickState,
  nearestCanonicalUp,
  rollAlignedUpByAngle,
  rollAlignedUpCW
} from "../viewport/ViewCube";
import {
  deform2DMeridionalCurve,
  evalClampedUniformBSplineCurve,
  sample2DBlockBoundaryCurves,
  sample3DBlockBoundaryCurves
} from "../viewport/bsplineEval";
import { buildDeformGhostPreviews } from "../components/editors/DeformMeshEditor";

const sampleApp: AppStatePayload = {
  ok: true,
  config_path: "examples/SimpleEllipsoid/config.yml",
  metadata: { name: "SimpleEllipsoid", description: "test case" },
  zones: [{ zone_index: 1, name: "z1", n_nodes: 4, n_cells: 1, patches: [{ name: "wall", kind: "wall", motion: "deform" }] }],
  ref_geom: [],
  ffd: {
    name: "box",
    n_cp: [2, 2, 2],
    degrees: [1, 1, 1],
    bmin: [0, 0, 0],
    bmax: [1, 1, 1],
    cp_coords0: [[0, 0, 0]],
    cp_coords: [[0, 0, 0]],
    edges: []
  },
  design_variables: [{ name: "shift", kind: "local_shift", bounds: [-1, 1], scale: 0.05, n_params: 1, values: [0] }],
  surface_constraints: [],
  constraints: [],
  obstacles: [],
  last_quality: null,
  any_violated: false,
  alpha: [0]
};

describe("guiReducer store transitions", () => {
  it("loads state, records alpha history, and undoes cleanly", () => {
    let st = guiReducer(initialStoreState, { type: "SET_APP_STATE", payload: sampleApp });
    expect(st.alpha).toEqual([0]);
    st = guiReducer(st, { type: "SET_ALPHA_LOCAL", alpha: [0.3], pushHistory: true });
    expect(st.alpha).toEqual([0.3]);
    st = guiReducer(st, { type: "SET_ALPHA_LOCAL", alpha: [0.6], pushHistory: true });
    st = guiReducer(st, { type: "UNDO_ALPHA" });
    expect(st.alpha).toEqual([0.3]);
    st = guiReducer(st, { type: "UNDO_ALPHA" });
    expect(st.alpha).toEqual([0]);
  });

  it("applies fresh MAG1 frames and drops stale out-of-order frames", () => {
    let st = guiReducer(initialStoreState, { type: "SET_APP_STATE", payload: sampleApp });
    const fresh: Mag1Frame = {
      header: {
        seq: 10,
        eval_ms: 2.5,
        alpha: [0.5],
        cp_coords: [[0.5, 0, 0]],
        constraints: [{ name: "obs", type: "obstacle_containment", values: [0.1, 0.02], violated: true, topologically_valid: false, message: "penetrating" }],
        any_violated: true,
        zones: [{ zone_index: 1, n_verts: 1, byte_offset: 0 }]
      },
      zoneCoords: new Map([[1, new Float32Array([1, 2, 3])]])
    };
    const stale: Mag1Frame = {
      header: { ...fresh.header, seq: 8, alpha: [0.1], any_violated: false },
      zoneCoords: new Map([[1, new Float32Array([9, 9, 9])]])
    };
    st = guiReducer(st, { type: "APPLY_MAG1", frame: fresh });
    expect(st.lastSeq).toBe(10);
    expect(st.anyViolated).toBe(true);
    expect(Array.from(st.liveCoords[1])).toEqual([1, 2, 3]);

    st = guiReducer(st, { type: "APPLY_MAG1", frame: stale });
    expect(st.lastSeq).toBe(10);
    expect(st.alpha).toEqual([0.5]);
    expect(Array.from(st.liveCoords[1])).toEqual([1, 2, 3]);
  });

  it("handles visibility, tool mode, unit mode, and slice toggles", () => {
    let st = guiReducer(initialStoreState, { type: "TOGGLE_VISIBILITY", key: "patch:1:wall" });
    expect(st.hiddenKeys["patch:1:wall"]).toBe(true);
    st = guiReducer(st, { type: "SET_TOOL_MODE", mode: "pick_point" });
    expect(st.toolMode).toBe("pick_point");
    st = guiReducer(st, { type: "SET_UNIT_MODE", mode: "dimensional" });
    expect(st.unitMode).toBe("dimensional");
    st = guiReducer(st, { type: "SET_SLICE", patch: { axis: "x", position: 0.25, enabled: true } });
    expect(st.slice.axis).toBe("x");
    expect(st.slice.enabled).toBe(true);
  });

  it("supports theme toggle, 3-state surface visibility, isolate, and multi-select", () => {
    expect(initialStoreState.theme).toBe("light");
    expect(initialStoreState.liveConstraintsEnabled).toBe(false);
    let st = guiReducer(initialStoreState, { type: "TOGGLE_THEME" });
    expect(st.theme).toBe("dark");
    st = guiReducer(st, { type: "SET_THEME", theme: "light" });
    expect(st.theme).toBe("light");

    st = guiReducer(st, { type: "SET_GLOBAL_SURFACE_MODE", mode: "ghost" });
    expect(getPatchVisibility(st.globalSurfaceMode, st.surfaceModes, 1, "wall", st.hiddenKeys)).toBe("ghost");
    st = guiReducer(st, { type: "SET_SURFACE_MODE", key: "zone:1", mode: "hidden" });
    expect(getPatchVisibility(st.globalSurfaceMode, st.surfaceModes, 1, "wall", st.hiddenKeys)).toBe("hidden");
    st = guiReducer(st, { type: "SET_SURFACE_MODE", key: "patch:1:wall", mode: "solid" });
    expect(getPatchVisibility(st.globalSurfaceMode, st.surfaceModes, 1, "wall", st.hiddenKeys)).toBe("solid");

    st = guiReducer(st, {
      type: "ISOLATE_PATCH",
      zoneIndex: 1,
      name: "wall",
      allKeys: ["patch:1:wall", "patch:1:farfield"]
    });
    expect(getPatchVisibility(st.globalSurfaceMode, st.surfaceModes, 1, "wall")).toBe("solid");
    expect(getPatchVisibility(st.globalSurfaceMode, st.surfaceModes, 1, "farfield")).toBe("ghost");

    st = guiReducer(st, {
      type: "SET_SELECTED_PATCHES",
      patches: [{ zoneIndex: 1, name: "wall" }, { zoneIndex: 1, name: "farfield" }]
    });
    expect(st.selectedPatches).toHaveLength(2);
  });

  it("tracks constraintsStale on fast MAG1 frames while preserving prior constraint list", () => {
    let st = guiReducer(initialStoreState, { type: "SET_APP_STATE", payload: sampleApp });
    const fullFrame: Mag1Frame = {
      header: {
        seq: 2,
        eval_ms: 1.5,
        alpha: [0.2],
        cp_coords: [[0.2, 0, 0]],
        constraints: [{ name: "c1", type: "gauss_volume", values: [1.0], violated: false, topologically_valid: null, message: "ok" }],
        any_violated: false,
        constraints_stale: false,
        zones: [{ zone_index: 1, n_verts: 1, byte_offset: 0 }]
      },
      zoneCoords: new Map([[1, new Float32Array([0, 0, 0])]])
    };
    const staleFrame: Mag1Frame = {
      header: {
        seq: 3,
        eval_ms: 0.4,
        alpha: [0.4],
        cp_coords: [[0.4, 0, 0]],
        constraints: [],
        any_violated: false,
        constraints_stale: true,
        zones: [{ zone_index: 1, n_verts: 1, byte_offset: 0 }]
      },
      zoneCoords: new Map([[1, new Float32Array([0.1, 0, 0])]])
    };
    st = guiReducer(st, { type: "APPLY_MAG1", frame: fullFrame });
    expect(st.constraintsStale).toBe(false);
    expect(st.liveConstraints).toHaveLength(1);
    st = guiReducer(st, { type: "APPLY_MAG1", frame: staleFrame });
    expect(st.constraintsStale).toBe(true);
    expect(st.liveConstraints).toHaveLength(1);
    expect(st.liveConstraints[0].name).toBe("c1");
  });

  it("clears patch overrides on global mode change and zone mode change", () => {
    let st = guiReducer(initialStoreState, {
      type: "ISOLATE_PATCH",
      zoneIndex: 1,
      name: "wall",
      allKeys: ["patch:1:wall", "patch:1:farfield", "patch:2:blade"]
    });
    st = guiReducer(st, { type: "TOGGLE_VISIBILITY", key: "patch:1:farfield" });
    st = guiReducer(st, { type: "SET_SURFACE_MODE", key: "zone:1", mode: "hidden" });
    expect(st.surfaceModes["patch:1:wall"]).toBeUndefined();
    expect(st.surfaceModes["patch:1:farfield"]).toBeUndefined();
    expect(st.surfaceModes["patch:2:blade"]).toBe("ghost");

    st = guiReducer(st, { type: "SET_GLOBAL_SURFACE_MODE", mode: "solid" });
    expect(st.surfaceModes).toEqual({});
    expect(st.hiddenKeys).toEqual({});
  });

  it("cycles renderMode, preserves cameraFitKey, switches ffdEditMode, and clears pick", () => {
    expect(initialStoreState.renderMode).toBe("surface");
    expect(initialStoreState.ffdEditMode).toBe("deform");
    let st = guiReducer(initialStoreState, { type: "CYCLE_RENDER_MODE" });
    expect(st.renderMode).toBe("surface_edges");
    st = guiReducer(st, { type: "CYCLE_RENDER_MODE" });
    expect(st.renderMode).toBe("wireframe");
    st = guiReducer(st, { type: "CYCLE_RENDER_MODE" });
    expect(st.renderMode).toBe("surface");
    st = guiReducer(st, { type: "SET_RENDER_MODE", mode: "surface_edges" });
    expect(st.renderMode).toBe("surface_edges");

    const dummySurface = {
      zones: [
        {
          meta: {
            zone_index: 1,
            name: "z1",
            n_verts: 3,
            n_tris: 1,
            verts_byte_offset: 0,
            tris_byte_offset: 0,
            patches: []
          },
          positions: new Float32Array(9),
          indices: new Uint32Array([0, 1, 2]),
          edgeIndices: new Uint32Array(0)
        }
      ]
    };
    st = guiReducer(st, { type: "SET_SURFACE", surface: dummySurface });
    expect(st.cameraFitKey).toBe(1); // initial load always fits
    st = guiReducer(st, { type: "SET_SURFACE", surface: dummySurface, fitCamera: false });
    expect(st.cameraFitKey).toBe(1); // preserved on Run Volume / mutation refresh
    st = guiReducer(st, { type: "SET_SURFACE", surface: dummySurface, fitCamera: true });
    expect(st.cameraFitKey).toBe(2);

    st = guiReducer(st, { type: "SET_FFD_EDIT_MODE", mode: "baseline" });
    expect(st.ffdEditMode).toBe("baseline");

    st = guiReducer(st, {
      type: "SET_PICK",
      hit: {
        mode: "point",
        zoneIndex: 1,
        patchName: "wall",
        point: [0, 0, 0],
        normal: [0, 0, 1],
        faceIndex: 0
      }
    });
    expect(st.lastPick).not.toBeNull();
    st = guiReducer(st, { type: "SET_PICK", hit: null });
    expect(st.lastPick).toBeNull();
  });

  it("manages activeFfdBlockIndex with clamping and reset on RESET_SESSION_UI", () => {
    const mkBlock = (index: number, name: string) => ({
      index,
      name,
      kind: "box" as const,
      dim: 3 as const,
      bmin: [0, 0, 0],
      bmax: [1, 1, 1],
      n_cp: [2, 2, 2],
      degrees: [1, 1, 1],
      clamped_faces: [] as [number, number][],
      parent: "",
      nesting_mode: "root" as const,
      cp_coords0: [[0, 0, 0]],
      cp_coords: [[0, 0, 0]],
      edges: [] as [number, number][],
      cp_offset: 0,
      bind: { kind: "container" as const, targets: [] as string[] }
    });
    let st = guiReducer(initialStoreState, {
      type: "SET_APP_STATE",
      payload: { ...sampleApp, ffd_blocks: [mkBlock(1, "root"), mkBlock(2, "child")] }
    });
    expect(st.activeFfdBlockIndex).toBe(1);
    st = guiReducer(st, { type: "SET_ACTIVE_FFD_BLOCK", index: 2 });
    expect(st.activeFfdBlockIndex).toBe(2);

    // Clamp back to 1 when ffd_blocks shrinks below activeFfdBlockIndex.
    st = guiReducer(st, {
      type: "SET_APP_STATE",
      payload: { ...sampleApp, ffd_blocks: [mkBlock(1, "root")] }
    });
    expect(st.activeFfdBlockIndex).toBe(1);

    // Reset back to 1 on RESET_SESSION_UI.
    st = guiReducer(st, { type: "SET_ACTIVE_FFD_BLOCK", index: 2 });
    st = guiReducer(st, { type: "RESET_SESSION_UI" });
    expect(st.activeFfdBlockIndex).toBe(1);
    expect(st.liveBlockCpCoords).toEqual([]);
  });

  it("updates liveBlockCpCoords from MAG1 cp_block_coords and clears on RESET_SESSION_UI", () => {
    const mkBlock = (index: number, name: string) => ({
      index,
      name,
      kind: "box" as const,
      dim: 3 as const,
      bmin: [0, 0, 0],
      bmax: [1, 1, 1],
      n_cp: [2, 2, 2],
      degrees: [1, 1, 1],
      clamped_faces: [] as [number, number][],
      parent: "",
      nesting_mode: "root" as const,
      cp_coords0: [[0, 0, 0]],
      cp_coords: [[0, 0, 0]],
      edges: [] as [number, number][],
      cp_offset: 0,
      bind: { kind: "container" as const, targets: [] as string[] }
    });
    let st = guiReducer(initialStoreState, {
      type: "SET_APP_STATE",
      payload: { ...sampleApp, ffd_blocks: [mkBlock(1, "root"), mkBlock(2, "child")] }
    });
    expect(st.liveBlockCpCoords).toEqual([[[0, 0, 0]], [[0, 0, 0]]]);

    const frame: Mag1Frame = {
      header: {
        seq: 5,
        eval_ms: 1.2,
        alpha: [0.1],
        cp_coords: [[0.1, 0, 0]],
        cp_block_coords: [[[0.1, 0, 0]], [[0.2, 0.3, 0.4]]],
        constraints: [],
        any_violated: false,
        constraints_stale: false,
        zones: []
      },
      zoneCoords: new Map()
    };
    st = guiReducer(st, { type: "APPLY_MAG1", frame });
    expect(st.liveBlockCpCoords).toEqual([[[0.1, 0, 0]], [[0.2, 0.3, 0.4]]]);

    st = guiReducer(st, { type: "RESET_SESSION_UI" });
    expect(st.liveBlockCpCoords).toEqual([]);
  });
});

describe("DeformSocketClient rAF throttle cancellation", () => {
  it("cancels queued fast-drag frames on commit, evalConstraints, and reset", () => {
    const sent: string[] = [];
    const fakeWs = { readyState: 1, send: (s: string) => sent.push(s), close: vi.fn() };
    const cancelRaf = vi.fn();
    let rafCb: (() => void) | null = null;
    const origWindow = globalThis.window;
    Object.defineProperty(globalThis, "window", {
      configurable: true,
      value: {
        location: { protocol: "http:", host: "127.0.0.1:8080" },
        requestAnimationFrame: (cb: () => void) => {
          rafCb = cb;
          return 17;
        },
        cancelAnimationFrame: cancelRaf,
        setTimeout,
        clearTimeout
      }
    });
    try {
      const client = new DeformSocketClient({
        onFrame: () => {},
        onStatus: () => {},
        onError: () => {}
      });
      (client as unknown as { ws: unknown }).ws = fakeWs;

      client.sendAlpha([0.1], false);
      expect(sent).toHaveLength(0);
      client.sendEvalConstraints();
      expect(cancelRaf).toHaveBeenCalledWith(17);
      expect(sent).toHaveLength(1);
      expect(JSON.parse(sent[0])).toMatchObject({
        type: "set_alpha",
        alpha: [0.1],
        eval_constraints: true
      });

      client.sendCpDelta(1, [0.1, 0, 0], false);
      client.sendReset();
      expect(cancelRaf).toHaveBeenCalledTimes(2);
      expect(sent).toHaveLength(2);
      expect(JSON.parse(sent[1])).toMatchObject({ type: "reset" });

      client.sendAlpha([0.2], false);
      client.sendAlpha([0.3], true);
      expect(cancelRaf).toHaveBeenCalledTimes(3);
      expect(sent).toHaveLength(3);
      expect(JSON.parse(sent[2])).toMatchObject({
        type: "set_alpha",
        alpha: [0.3],
        eval_constraints: true
      });
      expect(rafCb).not.toBeNull();
    } finally {
      Object.defineProperty(globalThis, "window", { configurable: true, value: origWindow });
    }
  });
});

describe("Phase 3A tabs, camera state, measure stats, and gizmo pruning", () => {
  it("opens, focuses, closes tabs while keeping pinned workflow tab", () => {
    let st = openOrFocusTab(initialStoreState, {
      id: "node:import_1",
      kind: "import_mesh",
      title: "Import Mesh",
      nodeId: "import_1"
    });
    expect(st.openTabs).toHaveLength(2);
    expect(st.activeTabId).toBe("node:import_1");

    st = setTabCamera(st, "node:import_1", { position: [1, 2, 3], target: [0, 0, 0] });
    expect(st.tabViewStates["node:import_1"]?.camera).toEqual({
      position: [1, 2, 3],
      target: [0, 0, 0]
    });

    // Attempting to close pinned workflow tab is a no-op.
    st = closeTab(st, "workflow");
    expect(st.openTabs).toHaveLength(2);

    // Focusing an existing tab updates title without duplicating.
    st = openOrFocusTab(st, {
      id: "node:import_1",
      kind: "import_mesh",
      title: "Import CGNS",
      nodeId: "import_1"
    });
    expect(st.openTabs).toHaveLength(2);
    expect(st.openTabs[1].title).toBe("Import CGNS");

    st = closeTab(st, "node:import_1");
    expect(st.openTabs).toHaveLength(1);
    expect(st.activeTabId).toBe("workflow");
  });

  it("accumulates 2-point measure and computes exact distance/deltas", () => {
    let st = addMeasurePoint(initialStoreState, [1, 2, 3]);
    expect(computeMeasureStats(st.measurePoints)).toBeNull();
    st = addMeasurePoint(st, [4, 6, 3]);
    expect(computeMeasureStats(st.measurePoints)).toEqual({
      distance: 5,
      dx: 3,
      dy: 4,
      dz: 0
    });
    // Third click starts a new measurement pair.
    st = addMeasurePoint(st, [0, 0, 0]);
    expect(st.measurePoints).toEqual([[0, 0, 0]]);
    st = clearMeasure(st);
    expect(st.measurePoints).toEqual([]);
  });

  it("prunes negative-axis translate cones/pickers and center XYZ octahedron from TransformControls helper", () => {
    const mkBakedMesh = (name: string, x: number, y: number, z: number) => {
      const geo = new THREE.CylinderGeometry(0, 0.04, 0.1, 8);
      geo.translate(x, y, z);
      const mesh = new THREE.Mesh(geo, new THREE.MeshBasicMaterial());
      mesh.name = name;
      // Match three@0.170.0 setupGizmo(): transforms are baked into geometry and position is (0, 0, 0).
      mesh.position.set(0, 0, 0);
      return mesh;
    };
    const gizmoTranslate = new THREE.Object3D();
    const posX = mkBakedMesh("X", 0.55, 0, 0);
    const shaftX = mkBakedMesh("X", 0.25, 0, 0);
    const negX = mkBakedMesh("X", -0.55, 0, 0);
    const negY = mkBakedMesh("Y", 0, -0.55, 0);
    const negZ = mkBakedMesh("Z", 0, 0, -0.55);
    const xyz = mkBakedMesh("XYZ", 0, 0, 0);
    const planeXY = mkBakedMesh("XY", 0.15, 0.15, 0);
    gizmoTranslate.add(posX, shaftX, negX, negY, negZ, xyz, planeXY);

    const pickerTranslate = new THREE.Object3D();
    const pPosZ = mkBakedMesh("Z", 0, 0, 0.3);
    const pNegX = mkBakedMesh("X", -0.3, 0, 0);
    const pNegY = mkBakedMesh("Y", 0, -0.3, 0);
    const pNegZ = mkBakedMesh("Z", 0, 0, -0.3);
    const pXyz = mkBakedMesh("XYZ", 0, 0, 0);
    pickerTranslate.add(pPosZ, pNegX, pNegY, pNegZ, pXyz);

    const gizmoRoot = Object.assign(new THREE.Object3D(), {
      isTransformControlsGizmo: true,
      gizmo: { translate: gizmoTranslate },
      picker: { translate: pickerTranslate }
    });
    const rootHelper = new THREE.Object3D();
    rootHelper.add(gizmoRoot);

    const pruned = pruneReverseTranslateHandles(rootHelper);
    expect(pruned).toBe(8);
    expect(gizmoTranslate.children).toEqual([posX, shaftX, planeXY]);
    expect(pickerTranslate.children).toEqual([pPosZ]);
    expect(gizmoTranslate.children).not.toContain(xyz);
    expect(pickerTranslate.children).not.toContain(pXyz);
    expect(gizmoTranslate.children).not.toContain(negX);
    expect(gizmoTranslate.children).not.toContain(negY);
    expect(gizmoTranslate.children).not.toContain(negZ);
    expect(pickerTranslate.children).not.toContain(pNegX);
    expect(pickerTranslate.children).not.toContain(pNegY);
    expect(pickerTranslate.children).not.toContain(pNegZ);
  });

  it("preserves live workflow when SET_APP_STATE returns null workflow", () => {
    const wf = {
      version: 1,
      edge_style: "bezier" as const,
      nodes: [
        {
          id: "n1",
          type: "import_mesh" as const,
          position: { x: 0, y: 0 },
          data: { label: "Import", nodeType: "import_mesh" as const, phase: "3A" as const }
        }
      ],
      edges: []
    };
    let st = guiReducer(initialStoreState, { type: "SET_WORKFLOW", workflow: wf });
    expect(st.workflow).toEqual(wf);
    st = guiReducer(st, { type: "SET_APP_STATE", payload: { ...sampleApp, workflow: null } });
    expect(st.workflow).toEqual(wf);
  });

  it("increments cameraFitKey on FIT_CAMERA without touching liveCoords or slice", () => {
    const coords = new Float32Array([1, 2, 3]);
    let st: typeof initialStoreState = {
      ...initialStoreState,
      liveCoords: { 1: coords },
      slice: {
        ...initialStoreState.slice,
        enabled: true,
        data: { n_tris: 1, positions: [0, 0, 0, 1, 0, 0, 0, 1, 0], sj_values: [1], min_sj: 1, max_sj: 1, n_inverted: 0 }
      }
    };
    st = guiReducer(st, { type: "FIT_CAMERA" });
    expect(st.cameraFitKey).toBe(1);
    expect(st.liveCoords[1]).toBe(coords);
    expect(st.slice.data?.n_tris).toBe(1);
  });

  it("resets tabs, camera states, patch selection, measure points, and soloActiveFfd on RESET_SESSION_UI", () => {
    let st = openOrFocusTab(initialStoreState, {
      id: "node:deform_1",
      kind: "deform_mesh",
      title: "Deform Mesh",
      nodeId: "deform_1"
    });
    st = setTabCamera(st, "node:deform_1", { position: [1, 2, 3], target: [0, 0, 0] });
    st = guiReducer(st, {
      type: "SET_ACTIVE_PATCH_SELECTION",
      selection: { zoneIndex: 1, patchName: "wall" }
    });
    st = guiReducer(st, { type: "ADD_MEASURE_POINT", point: [1, 0, 0] });
    st = guiReducer(st, { type: "SET_SOLO_ACTIVE_FFD", solo: true });

    st = guiReducer(st, { type: "RESET_SESSION_UI" });
    expect(st.openTabs).toHaveLength(1);
    expect(st.openTabs[0].id).toBe("workflow");
    expect(st.activeTabId).toBe("workflow");
    expect(st.tabViewStates).toEqual({});
    expect(st.activePatchSelection).toBeNull();
    expect(st.measurePoints).toEqual([]);
    expect(st.soloActiveFfd).toBe(false);
  });
});

describe("Wave 1 tab reorder, workflow undo/redo, periodic ghost, and wheel gestures", () => {
  it("reorders non-pinned tabs while guarding pinned workflow tab at index 0", () => {
    const tabs = [
      { id: "workflow", kind: "workflow" as const, title: "Workflow", pinned: true },
      { id: "a", kind: "import_mesh" as const, title: "A" },
      { id: "b", kind: "patch_rename" as const, title: "B" },
      { id: "c", kind: "deform_mesh" as const, title: "C" }
    ];
    expect(reorderTabs(tabs, 0, 2)).toBe(tabs);
    expect(reorderTabs(tabs, 2, 0)).toBe(tabs);
    expect(reorderTabs(tabs, 1, 9)).toBe(tabs);
    expect(reorderTabs(tabs, 2, 2)).toBe(tabs);

    const moved = reorderTabs(tabs, 1, 3);
    expect(moved.map((t) => t.id)).toEqual(["workflow", "b", "c", "a"]);

    let st: typeof initialStoreState = { ...initialStoreState, openTabs: tabs };
    st = guiReducer(st, { type: "REORDER_TABS", fromIndex: 3, toIndex: 1 });
    expect(st.openTabs.map((t) => t.id)).toEqual(["workflow", "c", "a", "b"]);
  });

  it("handles PUSH_WORKFLOW_HISTORY, UNDO_WORKFLOW, REDO_WORKFLOW, and RESET_SESSION_UI", () => {
    const mkWf = (label: string) => ({
      version: 1,
      edge_style: "bezier" as const,
      nodes: [
        {
          id: "n1",
          type: "import_mesh" as const,
          position: { x: 0, y: 0 },
          data: { label, nodeType: "import_mesh" as const, phase: "3A" as const }
        }
      ],
      edges: []
    });
    const g0 = mkWf("G0");
    const g1 = mkWf("G1");
    const g2 = mkWf("G2");

    let st = guiReducer(initialStoreState, { type: "SET_WORKFLOW", workflow: g0 });
    st = guiReducer(st, { type: "PUSH_WORKFLOW_HISTORY", workflow: g0 });
    st = guiReducer(st, { type: "SET_WORKFLOW", workflow: g1 });
    expect(st.workflowPast).toHaveLength(1);
    expect(st.workflowFuture).toHaveLength(0);

    st = guiReducer(st, { type: "PUSH_WORKFLOW_HISTORY", workflow: g1 });
    st = guiReducer(st, { type: "SET_WORKFLOW", workflow: g2 });
    expect(st.workflowPast).toHaveLength(2);

    st = guiReducer(st, { type: "UNDO_WORKFLOW" });
    expect(st.workflow?.nodes[0].data.label).toBe("G1");
    expect(st.workflowPast).toHaveLength(1);
    expect(st.workflowFuture).toHaveLength(1);

    st = guiReducer(st, { type: "REDO_WORKFLOW" });
    expect(st.workflow?.nodes[0].data.label).toBe("G2");
    expect(st.workflowPast).toHaveLength(2);
    expect(st.workflowFuture).toHaveLength(0);

    // Undo and push a new branch clears future stack.
    st = guiReducer(st, { type: "UNDO_WORKFLOW" });
    st = guiReducer(st, { type: "PUSH_WORKFLOW_HISTORY", workflow: g1 });
    expect(st.workflowFuture).toHaveLength(0);

    // Enforce max stack depth of 40 and reset on RESET_SESSION_UI.
    for (let i = 0; i < 50; i += 1) {
      st = guiReducer(st, { type: "PUSH_WORKFLOW_HISTORY", workflow: mkWf(`H${i}`) });
    }
    expect(st.workflowPast).toHaveLength(40);
    st = guiReducer(st, {
      type: "SET_PERIODIC_GHOST",
      preview: { enabled: true, type: "rotational", n_blades: 12 }
    });
    expect(st.periodicGhostPreview?.enabled).toBe(true);

    st = guiReducer(st, { type: "RESET_SESSION_UI" });
    expect(st.workflowPast).toEqual([]);
    expect(st.workflowFuture).toEqual([]);
    expect(st.periodicGhostPreview).toBeNull();
  });

  it("routes wheel events deterministically for mouse and trackpad modes with pinch jitter deadzone", () => {
    const tracker = new WheelGestureTracker();

    // Mouse mode: every wheel event zooms immediately regardless of magnitude or ctrlKey.
    expect(tracker.classify({ ctrlKey: false, deltaY: 2, timeStamp: 0 }, "mouse")).toBe("zoom");
    expect(tracker.classify({ ctrlKey: false, deltaY: 4.000244140625, timeStamp: 16 }, "mouse")).toBe("zoom");
    expect(tracker.classify({ ctrlKey: false, deltaY: -120, timeStamp: 32 }, "mouse")).toBe("zoom");
    expect(tracker.classify({ ctrlKey: true, deltaY: -4, timeStamp: 48 }, "mouse")).toBe("zoom");

    // Trackpad mode: all non-pinch scrolling always pans (vertical, small, large, inertia).
    tracker.reset();
    expect(tracker.classify({ ctrlKey: false, deltaY: 2, timeStamp: 0 }, "trackpad")).toBe("pan");
    expect(tracker.classify({ ctrlKey: false, deltaY: 40, timeStamp: 16 }, "trackpad")).toBe("pan");
    expect(tracker.classify({ ctrlKey: false, deltaY: 120, timeStamp: 32 }, "trackpad")).toBe("pan");
    expect(tracker.classify({ ctrlKey: false, deltaY: -3, timeStamp: 48 }, "trackpad")).toBe("pan");

    // Post-pan stray ctrlKey micro-jitter (< 4 px cumulative) is ignored without breaking pan lock.
    expect(tracker.classify({ ctrlKey: true, deltaY: -1.5, timeStamp: 64 }, "trackpad")).toBe("ignore");
    expect(tracker.classify({ ctrlKey: true, deltaY: 1.5, timeStamp: 80 }, "trackpad")).toBe("ignore");
    expect(tracker.classify({ ctrlKey: false, deltaY: 5, timeStamp: 96 }, "trackpad")).toBe("pan");
    // Deliberate pinch (>= 4 px cumulative) transitions to zoom and stays zoomed while held.
    expect(tracker.classify({ ctrlKey: true, deltaY: 4.5, timeStamp: 112 }, "trackpad")).toBe("zoom");
    expect(tracker.classify({ ctrlKey: true, deltaY: 0.5, timeStamp: 128 }, "trackpad")).toBe("zoom");

    // Fresh pinch after gesture gap immediately zooms.
    expect(tracker.classify({ ctrlKey: true, deltaY: -2, timeStamp: 500 }, "trackpad")).toBe("zoom");
  });

  it("evaluates clamped uniform B-spline curves and 2D/3D block boundaries accurately", () => {
    // Quadratic Bezier [0,0], [0.5, 1.0], [1,0] -> midpoint at u=0.5 is [0.5, 0.5].
    const curve = evalClampedUniformBSplineCurve(
      [
        [0, 0],
        [0.5, 1],
        [1, 0]
      ],
      2,
      5
    );
    expect(curve).toHaveLength(5);
    expect(curve[0][0]).toBeCloseTo(0, 12);
    expect(curve[0][1]).toBeCloseTo(0, 12);
    expect(curve[2][0]).toBeCloseTo(0.5, 12);
    expect(curve[2][1]).toBeCloseTo(0.5, 12);
    expect(curve[4][0]).toBeCloseTo(1, 12);
    expect(curve[4][1]).toBeCloseTo(0, 12);

    // 2D 3x3 block -> 4 boundary curves.
    const cps2d: number[][] = [];
    for (let j = 0; j < 3; j += 1) {
      for (let i = 0; i < 3; i += 1) {
        cps2d.push([i, j + (i === 1 && j === 0 ? 0.5 : 0)]);
      }
    }
    const curves2d = sample2DBlockBoundaryCurves(cps2d, [3, 3], [2, 2], 9);
    expect(curves2d).toHaveLength(4);
    expect(curves2d[0][4][1]).toBeCloseTo(0.25, 12);

    // 3D 3x2x2 block -> 12 boundary curves.
    const cps3d: number[][] = [];
    for (let k = 0; k < 2; k += 1) {
      for (let j = 0; j < 2; j += 1) {
        for (let i = 0; i < 3; i += 1) {
          cps3d.push([i, j + (i === 1 && j === 0 && k === 0 ? 1.0 : 0), k]);
        }
      }
    }
    const curves3d = sample3DBlockBoundaryCurves(cps3d, [3, 2, 2], [2, 1, 1], 9);
    expect(curves3d).toHaveLength(12);
    expect(curves3d[0][4][1]).toBeCloseTo(0.5, 12);
  });
});

describe("Round 10 view state, patch palette, preserveActiveTab, and group transform", () => {
  it("updates projectionMode, surfaceColorMode, grid/axes toggles, and gizmo transform mode", () => {
    let st = guiReducer(initialStoreState, { type: "SET_PROJECTION_MODE", mode: "orthographic" });
    expect(st.projectionMode).toBe("orthographic");
    st = guiReducer(st, { type: "SET_SURFACE_COLOR_MODE", mode: "patch" });
    expect(st.surfaceColorMode).toBe("patch");
    st = guiReducer(st, { type: "SET_SHOW_GRID", show: false });
    st = guiReducer(st, { type: "SET_SHOW_AXES", show: false });
    expect(st.showGrid).toBe(false);
    expect(st.showAxes).toBe(false);
    st = guiReducer(st, { type: "SET_SELECTED_CP_INDICES", indices: [2, 5] });
    expect(st.selectedCpIndices).toEqual([2, 5]);
    st = guiReducer(st, { type: "SET_GIZMO_TRANSFORM_MODE", mode: "rotate" });
    expect(st.gizmoTransformMode).toBe("rotate");
  });

  it("preserves active tab on RESET_SESSION_UI when preserveActiveTab is true", () => {
    let st = openOrFocusTab(initialStoreState, {
      id: "node:import_1",
      kind: "import_mesh",
      title: "Import Mesh",
      nodeId: "import_1"
    });
    st = guiReducer(st, { type: "SET_SELECTED_CP_INDICES", indices: [1, 3] });
    st = guiReducer(st, { type: "RESET_SESSION_UI", preserveActiveTab: true });
    expect(st.activeTabId).toBe("node:import_1");
    expect(st.openTabs).toHaveLength(2);
    expect(st.selectedCpIndices).toEqual([]);
  });

  it("preserves valid 2D block selection when a 3D block exists and clears selectedCpIndices on block switch", () => {
    const mkBlk = (index: number, dim: 2 | 3) => ({
      index,
      name: `blk_${index}`,
      kind: dim === 2 ? ("meridional_2d" as const) : ("box" as const),
      dim,
      bmin: [0, 0, 0],
      bmax: [1, 1, 1],
      n_cp: dim === 2 ? [2, 2] : [2, 2, 2],
      degrees: dim === 2 ? [1, 1] : [1, 1, 1],
      clamped_faces: [] as [number, number][],
      parent: "",
      nesting_mode: "root" as const,
      cp_coords0: [[0, 0, 0]],
      cp_coords: [[0, 0, 0]],
      edges: [] as [number, number][],
      cp_offset: 0,
      bind: dim === 2
        ? { kind: "zones" as const, targets: ["z1"] }
        : { kind: "container" as const, targets: [] as string[] }
    });
    let st = guiReducer(initialStoreState, { type: "SET_ACTIVE_FFD_BLOCK", index: 1 });
    st = guiReducer(st, {
      type: "SET_APP_STATE",
      payload: { ...sampleApp, ffd_blocks: [mkBlk(1, 2), mkBlk(2, 3)] }
    });
    expect(st.activeFfdBlockIndex).toBe(1);

    // Falls back to first 3D block when active index is missing/deleted.
    st = guiReducer(st, { type: "SET_ACTIVE_FFD_BLOCK", index: 99 });
    st = guiReducer(st, {
      type: "SET_APP_STATE",
      payload: { ...sampleApp, ffd_blocks: [mkBlk(1, 2), mkBlk(2, 3)] }
    });
    expect(st.activeFfdBlockIndex).toBe(2);

    // Switching blocks clears multi-CP selection.
    st = guiReducer(st, { type: "SET_SELECTED_CP_INDICES", indices: [1, 4, 7] });
    st = guiReducer(st, { type: "SET_ACTIVE_FFD_BLOCK", index: 1 });
    expect(st.selectedCpIndices).toEqual([]);
  });

  it("computes exact group translate, scale (with >=0.05 clamp), and rotate updates around centroid", () => {
    const start: Array<{ cp_index: number; position: [number, number, number] }> = [
      { cp_index: 1, position: [0, 0, 0] },
      { cp_index: 2, position: [2, 0, 0] }
    ];
    const centroid: [number, number, number] = [1, 0, 0];

    const tr = applyGroupTransform(start, centroid, "translate", [0, 3, -1], [0, 0, 0, 1], [1, 1, 1]);
    expect(tr[0].position).toEqual([0, 3, -1]);
    expect(tr[1].position).toEqual([2, 3, -1]);

    const sc = applyGroupTransform(start, centroid, "scale", [0, 0, 0], [0, 0, 0, 1], [2, 1, 1]);
    expect(sc[0].position).toEqual([-1, 0, 0]);
    expect(sc[1].position).toEqual([3, 0, 0]);

    const scClamp = applyGroupTransform(start, centroid, "scale", [0, 0, 0], [0, 0, 0, 1], [-1, 0, 0]);
    expect(scClamp[0].position[0]).toBeCloseTo(0.95, 10);
    expect(scClamp[1].position[0]).toBeCloseTo(1.05, 10);

    const s = Math.SQRT1_2;
    const rt = applyGroupTransform(start, centroid, "rotate", [0, 0, 0], [0, 0, s, s], [1, 1, 1]);
    expect(rt[0].position[0]).toBeCloseTo(1, 10);
    expect(rt[0].position[1]).toBeCloseTo(-1, 10);
    expect(rt[1].position[0]).toBeCloseTo(1, 10);
    expect(rt[1].position[1]).toBeCloseTo(1, 10);
  });

  it("spherical-slerps antipodal ViewCube transitions without passing through the origin", () => {
    const midFB = slerpDirection(new THREE.Vector3(0, 0, 1), new THREE.Vector3(0, 0, -1), 0.5);
    expect(midFB.length()).toBeCloseTo(1, 10);
    expect(Number.isFinite(midFB.x) && Number.isFinite(midFB.y) && Number.isFinite(midFB.z)).toBe(true);

    const midTB = slerpDirection(new THREE.Vector3(0, 1, 0), new THREE.Vector3(0, -1, 0), 0.5);
    expect(midTB.length()).toBeCloseTo(1, 10);
    expect(Math.abs(midTB.y)).toBeLessThan(1e-6);
  });

  it("returns deterministic hex and CSS colors for patch palette wrapping", () => {
    expect(getPatchColorHex(0, "light")).toBe(getPatchColorHex(16, "light"));
    expect(getPatchColorCss(3, "light")).toMatch(/^#[0-9a-f]{6}$/);
    expect(getPatchColorCss(3, "dark")).toMatch(/^#[0-9a-f]{6}$/);
  });

  it("manages negative cells, additive/toggle patch selection, and full session reset", () => {
    let st = guiReducer(initialStoreState, {
      type: "SET_NEGATIVE_CELLS",
      cells: {
        total_negative: 4,
        shown_count: 2,
        tri_positions: [0, 0, 0, 1, 0, 0, 0, 1, 0],
        edge_positions: [0, 0, 0, 1, 0, 0],
        centroids: [[0.3, 0.3, 0]],
        min_sj: -0.15
      }
    });
    expect(st.negativeCells?.total_negative).toBe(4);
    st = guiReducer(st, { type: "SET_SHOW_NEGATIVE_CELLS", show: false });
    expect(st.showNegativeCells).toBe(false);
    st = guiReducer(st, { type: "SET_MAX_NEGATIVE_CELLS", maxCells: 500 });
    expect(st.maxNegativeCells).toBe(500);

    st = guiReducer(st, {
      type: "SET_SELECTED_PATCHES",
      patches: [{ zoneIndex: 1, name: "BLADE" }]
    });
    st = guiReducer(st, {
      type: "SET_SELECTED_PATCHES",
      patches: [{ zoneIndex: 1, name: "HUB" }],
      additive: true
    });
    expect(st.selectedPatches.map((p) => p.name)).toEqual(["BLADE", "HUB"]);
    st = guiReducer(st, {
      type: "TOGGLE_SELECTED_PATCH",
      patch: { zoneIndex: 1, name: "BLADE" }
    });
    expect(st.selectedPatches.map((p) => p.name)).toEqual(["HUB"]);

    st = guiReducer(st, { type: "CLEAR_LIVE_COORDS" });
    expect(st.liveCoords).toEqual({});

    st = guiReducer(st, { type: "RESET_SESSION_UI", preserveActiveTab: false });
    expect(st.surface).toBeNull();
    expect(st.negativeCells).toBeNull();
    expect(st.showNegativeCells).toBe(true);
    expect(st.selectedPatches).toEqual([]);
  });

  it("formats multi-zone patch display names with zoneTag only for duplicate patch names", () => {
    const mkPatch = (name: string) => ({
      name,
      cgns_patch: name,
      kind: "boundary" as const,
      motion: "free" as const,
      partner: ""
    });
    const singleZone = [
      { zone_index: 1, name: "Rotor", n_nodes: 10, n_cells: 4, patches: [mkPatch("BLADE")] }
    ];
    expect(formatPatchDisplayName("Rotor", "BLADE", singleZone)).toEqual({
      name: "BLADE"
    });

    const multiZone = [
      {
        zone_index: 1,
        name: "Rotor",
        n_nodes: 10,
        n_cells: 4,
        patches: [mkPatch("BLADE"), mkPatch("ROTOR_ONLY")]
      },
      {
        zone_index: 2,
        name: "Stator",
        n_nodes: 10,
        n_cells: 4,
        patches: [mkPatch("BLADE"), mkPatch("STATOR_ONLY")]
      }
    ];
    expect(formatPatchDisplayName("Rotor", "BLADE", multiZone)).toEqual({
      zoneTag: "Rotor",
      name: "BLADE"
    });
    expect(formatPatchDisplayName("Stator", "BLADE", multiZone)).toEqual({
      zoneTag: "Stator",
      name: "BLADE"
    });
    expect(formatPatchDisplayName("Rotor", "ROTOR_ONLY", multiZone)).toEqual({
      name: "ROTOR_ONLY"
    });
  });

  it("tracks isolated per-tab stage snapshots, selectionBoxMode, show2dFfdIn3d, and role colors", () => {
    let st = guiReducer(initialStoreState, {
      type: "SET_TAB_STAGE_STATE",
      tabId: "node:n1",
      payload: sampleApp
    });
    expect(st.stageStateByTab["node:n1"]).toBe(sampleApp);
    expect(initialStoreState.selectionBoxMode).toBe("aabb");
    st = guiReducer(st, { type: "SET_SELECTION_BOX_MODE", mode: "local" });
    expect(st.selectionBoxMode).toBe("local");
    st = guiReducer(st, { type: "SET_SELECTION_BOX_MODE", mode: "aabb" });
    expect(st.selectionBoxMode).toBe("aabb");
    st = guiReducer(st, { type: "SET_SHOW_2D_FFD_IN_3D", show: false });
    expect(st.show2dFfdIn3d).toBe(false);

    st = guiReducer(st, { type: "CLEAR_ALL_TAB_STAGES" });
    expect(st.stageStateByTab).toEqual({});
    expect(st.stageSurfaceByTab).toEqual({});

    expect(getPatchKindColor("wall", "deform", "light")).toBe("#E8641B");
    expect(getPatchKindColor("wall", "deform", "dark")).toBe("#FB923C");

    // Verify split coordinate_system and mesh_transform nodes are rejected downstream of FFD
    const ffdNode = {
      id: "ffd3d_1",
      type: "define_3d_ffd" as const,
      position: { x: 0, y: 0 },
      data: { label: "Define 3D FFD", nodeType: "define_3d_ffd" as const, phase: "3B" as const }
    };
    const csNode = {
      id: "cs_1",
      type: "coordinate_system" as const,
      position: { x: 200, y: 0 },
      data: { label: "Coordinate System", nodeType: "coordinate_system" as const, phase: "3A" as const }
    };
    const mtNode = {
      id: "mt_1",
      type: "mesh_transform" as const,
      position: { x: 200, y: 120 },
      data: { label: "Mesh Transform", nodeType: "mesh_transform" as const, phase: "3A" as const }
    };
    expect(
      validateConnection([ffdNode, csNode], [], {
        source: "ffd3d_1",
        sourceHandle: "mesh_ffd_out",
        target: "cs_1",
        targetHandle: "mesh_in"
      }).valid
    ).toBe(false);
    expect(
      validateConnection([ffdNode, mtNode], [], {
        source: "ffd3d_1",
        sourceHandle: "mesh_ffd_out",
        target: "mt_1",
        targetHandle: "mesh_in"
      }).valid
    ).toBe(false);
  });
});

describe("Round 13 FFD CP selection, ViewCube CCW multi-click, and full-circle rotate gizmo", () => {
  it("supports Ctrl/Cmd toggle and Shift diagonal box selection in 2D and 3D", () => {
    // 2D 4x3 grid: anchor=1 (0,0), Shift+click=10 (1,2) -> (0..1)x(0..2) = [1,2,5,6,9,10]
    const r2d = computeCpClickSelection([1], 1, 10, [4, 3, 1], { shiftKey: true });
    expect(r2d.selected).toEqual([1, 2, 5, 6, 9, 10]);
    expect(r2d.anchor).toBe(1);

    // 3D 3x3x3 grid: anchor=1 (0,0,0), Shift+click=14 (1,1,1) -> 2x2x2 cube
    const r3d = computeCpClickSelection([1], 1, 14, [3, 3, 3], { shiftKey: true });
    expect(r3d.selected).toEqual([1, 2, 4, 5, 10, 11, 13, 14]);

    // Ctrl/Cmd toggle adds and removes single CPs without wiping others
    const rAdd = computeCpClickSelection([1, 5], 5, 9, [4, 3, 1], { ctrlKey: true });
    expect(rAdd.selected).toEqual([1, 5, 9]);
    expect(rAdd.anchor).toBe(9);
    const rRem = computeCpClickSelection(rAdd.selected, rAdd.anchor, 5, [4, 3, 1], { metaKey: true });
    expect(rRem.selected).toEqual([1, 9]);
    expect(rRem.anchor).toBe(5);

    // Shift + Ctrl unions diagonal box with existing selection
    const rUnion = computeCpClickSelection([12], 1, 6, [4, 3, 1], { shiftKey: true, ctrlKey: true });
    expect(rUnion.selected).toEqual([1, 2, 5, 6, 12]);
  });

  it("rolls CCW on double-click and accumulates 3x90° CCW across 6 rapid clicks", () => {
    const face = { id: "face:pz", kind: "face" as const, dir: [0, 0, 1] as [number, number, number], upHint: [0, 1, 0] as [number, number, number] };
    let st = { regionId: null as string | null, time: 0, count: 0, pendingDir: null as [number, number, number] | null, pendingUp: null as [number, number, number] | null, pendingTime: 0 };
    const targets: Array<[number, number, number]> = [];
    for (let i = 0; i < 6; i += 1) {
      const res = advanceViewCubeClickState(st, face, [0, 1, 0], 1000 + i * 120);
      st = res.nextState;
      if (res.target) targets.push(res.target.up);
    }
    // Click 1 snaps to +Y; clicks 2, 4, 6 roll -90° CCW each (+Y -> +X -> -Y -> -X)
    expect(targets).toHaveLength(4);
    expect(targets[0][1]).toBeCloseTo(1, 10);
    expect(targets[1][0]).toBeCloseTo(1, 10);
    expect(targets[2][1]).toBeCloseTo(-1, 10);
    expect(targets[3][0]).toBeCloseTo(-1, 10);
  });

  it("upgrades X/Y/Z rotate rings to full 2*PI while preserving the outer E ring", () => {
    const rGroup = new THREE.Group();
    for (const name of ["X", "Y", "Z"]) {
      const m = new THREE.Mesh(
        new THREE.TorusGeometry(0.5, 0.0075, 3, 32, Math.PI),
        new THREE.MeshBasicMaterial()
      );
      m.name = name;
      rGroup.add(m);
    }
    const eRing = new THREE.Mesh(
      new THREE.TorusGeometry(0.75, 0.0075, 3, 32, Math.PI * 2),
      new THREE.MeshBasicMaterial()
    );
    eRing.name = "E";
    rGroup.add(eRing);
    const fakeGizmo = Object.assign(new THREE.Object3D(), {
      isTransformControlsGizmo: true,
      gizmo: { rotate: rGroup }
    });
    expect(upgradeRotateRingsToFullCircles(fakeGizmo)).toBe(3);
    const eAfter = rGroup.children.find((c) => c.name === "E");
    expect(eAfter).toBeDefined();
    const expectedNormalAxis: Record<string, "x" | "y" | "z"> = { X: "x", Y: "y", Z: "z" };
    for (const name of ["X", "Y", "Z"]) {
      const m = rGroup.children.find((c) => c.name === name) as THREE.Mesh;
      const box = new THREE.Box3().setFromObject(m);
      const size = box.getSize(new THREE.Vector3());
      const normAxis = expectedNormalAxis[name];
      expect(size[normAxis]).toBeLessThan(0.05);
      for (const ax of ["x", "y", "z"] as const) {
        if (ax !== normAxis) {
          expect(size[ax]).toBeGreaterThan(0.95);
        }
      }
    }
  });
});

describe("Round 07 ViewCube geometry and 2D root-only validation", () => {
  it("uses exact regular-hexagon corner bevel geometry and rolls aligned face up 90 deg CW", () => {
    const { S, C, K } = VIEWCUBE_GEOM;
    expect(S).toBe(1.0);
    // Regular hexagon requires S - C === C - K identically.
    expect(S - C).toBeCloseTo(C - K, 12);
    // Prominent corner bevel chamfer (>= 0.25).
    expect(S - C).toBeGreaterThanOrEqual(0.25);

    // Looking along -Z from +Z with up=+Y, tilting camera up to -X rolls the scene 90 deg CW.
    const rolled = rollAlignedUpCW([0, 0, 1], [0, 1, 0]);
    expect(rolled[0]).toBeCloseTo(-1, 10);
    expect(rolled[1]).toBeCloseTo(0, 10);
    expect(rolled[2]).toBeCloseTo(0, 10);

    // Three 120-degree CW rolls around a 3-fold corner return to the starting up vector.
    const cDir: [number, number, number] = [1, 1, 1];
    const startUp = nearestCanonicalUp(cDir, "corner", [0, 1, 0], [0, 1, 0]);
    const r1 = rollAlignedUpByAngle(cDir, startUp, (2 * Math.PI) / 3);
    const r2 = rollAlignedUpByAngle(cDir, r1, (2 * Math.PI) / 3);
    const r3 = rollAlignedUpByAngle(cDir, r2, (2 * Math.PI) / 3);
    expect(r3[0]).toBeCloseTo(startUp[0], 10);
    expect(r3[1]).toBeCloseTo(startUp[1], 10);
    expect(r3[2]).toBeCloseTo(startUp[2], 10);

    // Edge chamfer snap picks the nearest projected axis instead of flipping upside down.
    const eDir: [number, number, number] = [1, 0, 1];
    const negUp = nearestCanonicalUp(eDir, "edge", [0, -1, 0], [0, 1, 0]);
    expect(negUp[1]).toBeLessThan(-0.99);
  });

  it("removes XY plane handle only when requested in 2D translate gizmo pruning", () => {
    const makeFakeHelper = () => {
      const gizmoT = new THREE.Group();
      const pickerT = new THREE.Group();
      for (const name of ["X", "Y", "Z", "XY", "XYZ"]) {
        const gm = new THREE.Mesh(new THREE.BoxGeometry(0.1, 0.1, 0.1), new THREE.MeshBasicMaterial());
        gm.name = name;
        gizmoT.add(gm);
        const pm = new THREE.Mesh(new THREE.BoxGeometry(0.1, 0.1, 0.1), new THREE.MeshBasicMaterial());
        pm.name = name;
        pickerT.add(pm);
      }
      const helper = Object.assign(new THREE.Object3D(), {
        isTransformControlsGizmo: true,
        gizmo: { translate: gizmoT },
        picker: { translate: pickerT }
      });
      return { helper, gizmoT, pickerT };
    };

    const h3d = makeFakeHelper();
    pruneReverseTranslateHandles(h3d.helper, false);
    expect(h3d.gizmoT.children.some((c) => c.name === "XYZ")).toBe(false);
    expect(h3d.gizmoT.children.some((c) => c.name === "XY")).toBe(true);
    expect(h3d.pickerT.children.some((c) => c.name === "XY")).toBe(true);

    const h2d = makeFakeHelper();
    pruneReverseTranslateHandles(h2d.helper, true);
    expect(h2d.gizmoT.children.some((c) => c.name === "XYZ")).toBe(false);
    expect(h2d.gizmoT.children.some((c) => c.name === "XY")).toBe(false);
    expect(h2d.pickerT.children.some((c) => c.name === "XY")).toBe(false);
    expect(h2d.gizmoT.children.some((c) => c.name === "X")).toBe(true);
    expect(h2d.gizmoT.children.some((c) => c.name === "Y")).toBe(true);
  });

  it("rejects ffd -> define_2d_ffd connections under the 2D root-only rule", () => {
    const f3 = {
      id: "f3",
      type: "define_3d_ffd" as const,
      position: { x: 0, y: 0 },
      data: { label: "3D FFD", nodeType: "define_3d_ffd" as const, phase: "3B" as const }
    };
    const f2 = {
      id: "f2",
      type: "define_2d_ffd" as const,
      position: { x: 240, y: 0 },
      data: { label: "2D FFD", nodeType: "define_2d_ffd" as const, phase: "3B" as const }
    };
    const res = validateConnection([f3, f2], [], {
      source: "f3",
      sourceHandle: "ffd-out",
      target: "f2",
      targetHandle: "ffd-in"
    });
    expect(res.valid).toBe(false);
  });
});

describe("Round 08 Instant Fix #2 helpers", () => {
  it("deforms 2D meridional curves identically at zero delta and tracks 2D FFD translations", () => {
    const cp0 = [
      [0, 0.05], [0.5, 0.05], [1, 0.05],
      [0, 0.10], [0.5, 0.10], [1, 0.10]
    ];
    const pts: [number, number][] = [[0.2, 0.06], [0.5, 0.075], [0.8, 0.09]];
    const same = deform2DMeridionalCurve(pts, cp0, cp0, [3, 2], [2, 1]);
    expect(same).toEqual(pts);

    const cpLive = cp0.map(([z, r]) => [z + 0.12, r + 0.04]);
    const moved = deform2DMeridionalCurve(pts, cp0, cpLive, [3, 2], [2, 1]);
    for (let i = 0; i < pts.length; i += 1) {
      expect(moved[i][0]).toBeCloseTo(pts[i][0] + 0.12, 6);
      expect(moved[i][1]).toBeCloseTo(pts[i][1] + 0.04, 6);
    }
  });

  it("dynamically hides/shows the XY plane handle via installXYPlaneVisibilityGuard", () => {
    const gizmoT = new THREE.Group();
    const pickerT = new THREE.Group();
    for (const grp of [gizmoT, pickerT]) {
      const xy = new THREE.Mesh(new THREE.BoxGeometry(0.1, 0.1, 0.1), new THREE.MeshBasicMaterial());
      xy.name = "XY";
      grp.add(xy);
    }
    const helper = Object.assign(new THREE.Object3D(), {
      isTransformControlsGizmo: true,
      gizmo: { translate: gizmoT },
      picker: { translate: pickerT }
    });
    let show = false;
    expect(installXYPlaneVisibilityGuard(helper, () => show)).toBe(2);
    gizmoT.updateMatrixWorld(true);
    pickerT.updateMatrixWorld(true);
    expect(gizmoT.children[0].visible).toBe(false);
    expect(pickerT.children[0].visible).toBe(false);

    show = true;
    gizmoT.children[0].visible = true;
    gizmoT.children[0].scale.set(0.03, 0.03, 0.03);
    gizmoT.updateMatrixWorld(true);
    expect(gizmoT.children[0].visible).toBe(true);
    expect(gizmoT.children[0].scale.x).toBeCloseTo(0.03, 8);
  });

  it("produces consistent CCW angle sign on opposite sides of a full-circle rotate ring", () => {
    const axis = new THREE.Vector3(0, 0, 1);
    const center = new THREE.Vector3(0, 0, 0);
    const camDir = new THREE.Vector3(0, 0, -1);
    const rayAt = (x: number, y: number) =>
      new THREE.Ray(new THREE.Vector3(x, y, 5), new THREE.Vector3(0, 0, -1));

    // +X side dragging +Y => CCW (+theta)
    const angRight = computeFullCircleRotateAngle(
      axis,
      center,
      camDir,
      rayAt(1, 0),
      rayAt(1, 0.5),
      new THREE.Vector3(1, 0, 0)
    );
    // -X side dragging -Y => ALSO CCW (+theta)
    const angLeft = computeFullCircleRotateAngle(
      axis,
      center,
      camDir,
      rayAt(-1, 0),
      rayAt(-1, -0.5),
      new THREE.Vector3(-1, 0, 0)
    );
    expect(angRight).not.toBeNull();
    expect(angLeft).not.toBeNull();
    expect(angRight!).toBeGreaterThan(0);
    expect(angLeft!).toBeCloseTo(angRight!, 10);
  });

  it("restores deformed liveCoords when APPLY_MAG1 follows SET_SURFACE", () => {
    const baseZone = {
      meta: {
        zone_index: 1,
        name: "R1",
        n_verts: 2,
        n_tris: 0,
        n_edges: 0,
        verts_byte_offset: 0,
        tris_byte_offset: 0,
        patches: []
      },
      positions: new Float32Array([0, 0, 0, 1, 0, 0]),
      normals: new Float32Array([0, 0, 1, 0, 0, 1]),
      indices: new Uint32Array([]),
      edges: new Uint32Array([]),
      edgeIndices: new Uint32Array([]),
      patchTriRanges: [],
      patchVertIndices: {}
    };
    const st1 = guiReducer(initialStoreState, {
      type: "SET_SURFACE",
      surface: { zones: [baseZone] }
    });
    expect(Array.from(st1.liveCoords[1])).toEqual([0, 0, 0, 1, 0, 0]);
    const deformed = new Float32Array([0.1, 0.2, 0.3, 1.1, 0.2, 0.3]);
    const st2 = guiReducer(st1, {
      type: "APPLY_MAG1",
      frame: {
        header: {
          seq: 1,
          alpha: [],
          zones: [],
          constraints: [],
          any_violated: false,
          constraints_stale: false,
          eval_ms: 1.0,
          cp_coords: []
        },
        zoneCoords: new Map([[1, deformed]])
      }
    });
    expect(st2.liveCoords[1][0]).toBeCloseTo(0.1, 6);
    expect(st2.liveCoords[1][3]).toBeCloseTo(1.1, 6);
  });

  it("buildDeformGhostPreviews returns one ghost entry per periodic zone", () => {
    const multiApp: AppStatePayload = {
      ...sampleApp,
      coordinate_system: { type: "cylindrical", origin: [0, 0, 0], axis: [0, 0, 1] },
      zones: [
        {
          zone_index: 1,
          name: "R1",
          n_nodes: 4,
          n_cells: 1,
          patches: [],
          periodicity: { type: "rotational", n_blades: 15 }
        },
        {
          zone_index: 2,
          name: "S1",
          n_nodes: 4,
          n_cells: 1,
          patches: [],
          periodicity: { type: "rotational", n_blades: 23 }
        },
        {
          zone_index: 3,
          name: "Duct",
          n_nodes: 4,
          n_cells: 1,
          patches: [],
          periodicity: { type: "none" }
        }
      ]
    };
    expect(buildDeformGhostPreviews(multiApp, false)).toBeNull();
    const ghosts = buildDeformGhostPreviews(multiApp, true);
    expect(ghosts).not.toBeNull();
    expect(ghosts).toHaveLength(2);
    expect(ghosts?.[0]).toMatchObject({ enabled: true, zoneIndex: 1, type: "rotational", n_blades: 15 });
    expect(ghosts?.[1]).toMatchObject({ enabled: true, zoneIndex: 2, type: "rotational", n_blades: 23 });
  });

  it("syncs runtime deform_mesh flags into stageStateByTab on SET_APP_STATE without touching other stages", () => {
    const deformStage: AppStatePayload = {
      ...sampleApp,
      node_id: "deform_1",
      node_kind: "deform_mesh",
      preview_idwarp: false,
      volume_stale: false,
      last_quality: [{ zone_index: 1, name: "z1", min_scaled_jacobian: 0.9, min_volume: 1, min_angle_deg: 80, n_inverted: 0, eval_ms: 1 }],
      constraints_stale: true,
      any_violated: true
    };
    const importStage: AppStatePayload = {
      ...sampleApp,
      node_id: "import_1",
      node_kind: "import_mesh",
      preview_idwarp: false,
      volume_stale: false
    };
    let st = guiReducer(initialStoreState, {
      type: "SET_TAB_STAGE_STATE",
      tabId: "node:deform_1",
      payload: deformStage
    });
    st = guiReducer(st, {
      type: "SET_TAB_STAGE_STATE",
      tabId: "node:import_1",
      payload: importStage
    });
    const updatedGlobal: AppStatePayload = {
      ...sampleApp,
      preview_idwarp: true,
      volume_stale: false,
      last_quality: [{ zone_index: 1, name: "z1", min_scaled_jacobian: 0.85, min_volume: 0.9, min_angle_deg: 75, n_inverted: 0, eval_ms: 2 }],
      constraints_stale: false,
      any_violated: false
    };
    st = guiReducer(st, { type: "SET_APP_STATE", payload: updatedGlobal });
    expect(st.app?.preview_idwarp).toBe(true);
    expect(st.stageStateByTab["node:deform_1"].preview_idwarp).toBe(true);
    expect(st.stageStateByTab["node:deform_1"].volume_stale).toBe(false);
    expect(st.stageStateByTab["node:deform_1"].constraints_stale).toBe(false);
    expect(st.stageStateByTab["node:deform_1"].any_violated).toBe(false);
    expect(st.stageStateByTab["node:deform_1"].last_quality?.[0].min_scaled_jacobian).toBe(0.85);
    // Isolated non-deform stage must remain untouched
    expect(st.stageStateByTab["node:import_1"].preview_idwarp).toBe(false);
  });

  it("normalizes PostSmoothingConfig defaults and clamps invalid ranges cleanly", () => {
    expect(normalizePostSmoothing(null)).toEqual(DEFAULT_POST_SMOOTHING);
    expect(normalizePostSmoothing(undefined).enabled).toBe(false);
    expect(
      normalizePostSmoothing({
        enabled: true,
        target_scaled_jacobian: 1.5,
        bl_weight: -2,
        untangle_weight: -10,
        grad_tol: -1,
        max_newton_iter: 0
      })
    ).toEqual({
      enabled: true,
      target_scaled_jacobian: 0.99,
      bl_weight: 0,
      untangle_weight: 0,
      grad_tol: 1e-8,
      max_newton_iter: 1
    });
    expect(
      normalizePostSmoothing({
        enabled: true,
        target_scaled_jacobian: 0.15,
        bl_weight: 2.5,
        untangle_weight: 250,
        grad_tol: 1e-9,
        max_newton_iter: 40
      })
    ).toEqual({
      enabled: true,
      target_scaled_jacobian: 0.15,
      bl_weight: 2.5,
      untangle_weight: 250,
      grad_tol: 1e-9,
      max_newton_iter: 40
    });
  });

  it("tracks Draft vs Solved preview status and rejects stale in-flight volume solves", () => {
    const quality = [
      {
        zone_index: 1,
        name: "R1",
        min_scaled_jacobian: 0.12,
        min_volume: 1e-12,
        min_angle_deg: 55,
        n_inverted: 0,
        eval_ms: 42
      }
    ];
    const stats = {
      converged: true,
      grel: 3.1e-9,
      newton_iters: 18,
      cg_iters: 640,
      solve_time_s: 3.85
    };

    // Post-smoothing OFF always reports explicit mode
    expect(
      derivePreviewSyncStatus({
        postSmoothingEnabled: false,
        volumeStale: true,
        hasSolvedQuality: false,
        deformRevision: 2,
        solvedVolumeRevision: null
      })
    ).toBe("explicit");

    let st = guiReducer(initialStoreState, { type: "SET_APP_STATE", payload: sampleApp });
    expect(st.deformRevision).toBe(0);
    expect(st.solvedVolumeRevision).toBeNull();
    expect(
      derivePreviewSyncStatus({
        postSmoothingEnabled: true,
        volumeStale: Boolean(st.app?.volume_stale),
        hasSolvedQuality: Boolean(st.app?.last_quality?.length),
        deformRevision: st.deformRevision,
        solvedVolumeRevision: st.solvedVolumeRevision
      })
    ).toBe("draft");

    // Matching solve promotes to Solved (Volume-Synced)
    st = guiReducer(st, { type: "SET_QUALITY", quality, revision: 0, stats });
    expect(st.solvedVolumeRevision).toBe(0);
    expect(st.lastVolumeStats).toEqual(stats);
    expect(
      derivePreviewSyncStatus({
        postSmoothingEnabled: true,
        volumeStale: Boolean(st.app?.volume_stale),
        hasSolvedQuality: Boolean(st.app?.last_quality?.length),
        deformRevision: st.deformRevision,
        solvedVolumeRevision: st.solvedVolumeRevision
      })
    ).toBe("solved");

    // Disabling Preview IDWarp must NOT show green Solved over an un-warped viewport
    expect(
      derivePreviewSyncStatus({
        postSmoothingEnabled: true,
        volumeStale: Boolean(st.app?.volume_stale),
        hasSolvedQuality: Boolean(st.app?.last_quality?.length),
        deformRevision: st.deformRevision,
        solvedVolumeRevision: st.solvedVolumeRevision,
        previewIdwarp: false
      })
    ).toBe("draft");

    // Any CP/alpha edit bumps revision and immediately returns to Draft
    st = guiReducer(st, { type: "SET_ALPHA_LOCAL", alpha: [0.25], pushHistory: true });
    expect(st.deformRevision).toBe(1);
    expect(
      derivePreviewSyncStatus({
        postSmoothingEnabled: true,
        volumeStale: Boolean(st.app?.volume_stale),
        hasSolvedQuality: Boolean(st.app?.last_quality?.length),
        deformRevision: st.deformRevision,
        solvedVolumeRevision: st.solvedVolumeRevision
      })
    ).toBe("draft");

    // Stale in-flight solve for revision 0 MUST be ignored
    const prevQuality = st.app?.last_quality;
    st = guiReducer(st, {
      type: "SET_QUALITY",
      quality: [{ ...quality[0], min_scaled_jacobian: 0.99 }],
      revision: 0,
      stats: { ...stats, grel: 1e-12 }
    });
    expect(st.app?.last_quality).toBe(prevQuality);
    expect(st.solvedVolumeRevision).toBe(0);
    expect(st.lastVolumeStats).toEqual(stats);

    // Fresh solve for revision 1 promotes cleanly
    st = guiReducer(st, {
      type: "SET_QUALITY",
      quality: [{ ...quality[0], min_scaled_jacobian: 0.15 }],
      revision: 1,
      stats: { ...stats, solve_time_s: 2.9 }
    });
    expect(st.solvedVolumeRevision).toBe(1);
    expect(st.lastVolumeStats?.solve_time_s).toBe(2.9);

    // Stale MAG1 frame clears solvedVolumeRevision & stats
    st = guiReducer(st, {
      type: "APPLY_MAG1",
      frame: {
        header: {
          seq: 20,
          eval_ms: 1.0,
          alpha: [0.3],
          cp_coords: [[0.3, 0, 0]],
          constraints: [],
          any_violated: false,
          volume_stale: true,
          zones: [{ zone_index: 1, n_verts: 1, byte_offset: 0 }]
        },
        zoneCoords: new Map([[1, new Float32Array([0, 0, 0])]])
      }
    });
    expect(st.solvedVolumeRevision).toBeNull();
    expect(st.lastVolumeStats).toBeNull();

    // Reset clears revision tracking cleanly
    st = guiReducer(st, { type: "BUMP_DEFORM_REVISION" });
    st = guiReducer(st, { type: "RESET_SESSION_UI" });
    expect(st.deformRevision).toBe(0);
    expect(st.solvedVolumeRevision).toBeNull();
    expect(st.lastVolumeStats).toBeNull();
  });

  it("keeps 24-bit depth resolution well below a 0.5 mm tip gap across close and far zoom levels", () => {
    const r = 0.12;
    const distances = [0.005, 0.3, 1.0, 2.5, 5.0];
    for (const d of distances) {
      const { near, far } = computeAdaptiveClipPlanes(d, d, r);
      expect(near).toBeGreaterThan(0);
      expect(far).toBeGreaterThan(near);
      expect(far / near).toBeLessThan(d >= r ? 600 : 10000);
      // Approximate 24-bit perspective depth quantum at distance d
      const dz = (d * d) / (near * 16777216);
      expect(dz).toBeLessThan(5e-5); // < 0.05 mm (< 1/10 of a 0.5 mm tip gap)
    }
  });
});
