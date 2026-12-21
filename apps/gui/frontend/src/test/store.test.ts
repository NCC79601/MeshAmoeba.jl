import { describe, expect, it } from "vitest";
import type { AppStatePayload, Mag1Frame } from "../api/types";
import { guiReducer, initialStoreState } from "../state/store";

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
});
