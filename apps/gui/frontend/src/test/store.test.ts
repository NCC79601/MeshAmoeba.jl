import * as THREE from "three";
import { describe, expect, it, vi } from "vitest";
import { DeformSocketClient } from "../api/client";
import type { AppStatePayload, Mag1Frame } from "../api/types";
import {
  addMeasurePoint,
  clearMeasure,
  closeTab,
  computeMeasureStats,
  getPatchVisibility,
  guiReducer,
  initialStoreState,
  openOrFocusTab,
  setTabCamera
} from "../state/store";
import { pruneReverseTranslateHandles } from "../viewport/FFDGizmo";

const sampleApp: AppStatePayload = {
  ok: true,
  config_path: "examples/SimpleEllipsoid/config.yml",
  metadata: { name: "SimpleEllipsoid", description: "test case" },
  zones: [{ zone_index: 1, name: "z1", n_nodes: 4, n_cells: 1, patches: [{ name: "wall", role: "moving" }] }],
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
      cp_offset: 0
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
      cp_offset: 0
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

  it("prunes only negative-axis translate cones/pickers from TransformControls helper", () => {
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
    pickerTranslate.add(pPosZ, pNegX, pNegY, pNegZ);

    const gizmoRoot = Object.assign(new THREE.Object3D(), {
      isTransformControlsGizmo: true,
      gizmo: { translate: gizmoTranslate },
      picker: { translate: pickerTranslate }
    });
    const rootHelper = new THREE.Object3D();
    rootHelper.add(gizmoRoot);

    const pruned = pruneReverseTranslateHandles(rootHelper);
    expect(pruned).toBe(6);
    expect(gizmoTranslate.children).toEqual([posX, shaftX, xyz, planeXY]);
    expect(pickerTranslate.children).toEqual([pPosZ]);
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
