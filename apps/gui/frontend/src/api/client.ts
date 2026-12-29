import { parseMag1Frame, parseMag2Surface, parseMag3Obstacle } from "./protocol";
import type {
  ApiResponse,
  AppStatePayload,
  FfdCoverageResponse,
  FlowpathResponse,
  Mag1Frame,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  NegativeCellsPayload,
  PeriodicityInfo,
  PeriodicInferResponse,
  PostSmoothingStats,
  RawPatchInfo,
  SliceResponse,
  StressSample,
  Vec3,
  WorkflowCompileResult,
  WorkflowGraph,
  WsClientMessage,
  WsStatus,
  ZoneClearanceInfo,
  ZoneQualityItem
} from "./types";

async function jsonRequest<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    headers: { "Content-Type": "application/json" },
    ...init
  });
  const text = await res.text();
  let payload: ApiResponse<T>;
  try {
    payload = JSON.parse(text) as ApiResponse<T>;
  } catch {
    throw new Error(`Invalid JSON from ${url} (HTTP ${res.status})`);
  }
  if (!res.ok || !payload.ok) {
    const errMsg = !payload.ok && payload.error ? payload.error : `HTTP ${res.status}`;
    throw new Error(errMsg);
  }
  return payload as T;
}

export const api = {
  fetchFfdCoverage: (blockIndex: number, nodeId?: string) => {
    const qs = new URLSearchParams({ block_index: String(blockIndex) });
    if (nodeId) qs.set("node_id", nodeId);
    return jsonRequest<FfdCoverageResponse>(`/api/ffd/coverage?${qs.toString()}`);
  },

  health: () => jsonRequest<{ status: string }>("/api/health"),
  state: () => jsonRequest<AppStatePayload>("/api/state"),

  async fetchSurfaceMesh(): Promise<Mag2SurfaceBundle> {
    const res = await fetch("/api/mesh/surface");
    if (!res.ok) throw new Error(`Failed to fetch surface mesh (HTTP ${res.status})`);
    return parseMag2Surface(await res.arrayBuffer());
  },

  async fetchDeformedFrame(): Promise<Mag1Frame> {
    const res = await fetch("/api/mesh/deformed");
    if (!res.ok) throw new Error(`Failed to fetch deformed mesh frame (HTTP ${res.status})`);
    return parseMag1Frame(await res.arrayBuffer());
  },

  resetSession: () =>
    jsonRequest<AppStatePayload>("/api/session/reset", {
      method: "POST",
      body: JSON.stringify({})
    }),

  setPreviewIdwarp: (enabled: boolean) =>
    jsonRequest<AppStatePayload>("/api/idwarp/preview", {
      method: "POST",
      body: JSON.stringify({ enabled })
    }),

  async fetchObstacleMesh(index: number): Promise<Mag3ObstacleMesh> {
    const res = await fetch(`/api/mesh/obstacle/${index}`);
    if (!res.ok) throw new Error(`Failed to fetch obstacle ${index} (HTTP ${res.status})`);
    return parseMag3Obstacle(await res.arrayBuffer());
  },

  pickPath: (body: {
    mode: "open_file" | "save_file" | "open_dir";
    title?: string;
    extensions?: string[];
    multiple?: boolean;
  }) =>
    jsonRequest<{ cancelled: boolean; available?: boolean; paths: string[]; error?: string }>(
      "/api/fs/pick",
      {
        method: "POST",
        body: JSON.stringify(body)
      }
    ),

  importMesh: (body: {
    paths: string[];
    unit?: string;
    append?: boolean;
    zone_name?: string;
    node_id?: string;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/import", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  repairBaselineMesh: (nodeId?: string) =>
    nodeId
      ? jsonRequest<AppStatePayload>(`/api/node/${encodeURIComponent(nodeId)}/action`, {
          method: "POST",
          body: JSON.stringify({ action: "repair_baseline" })
        })
      : jsonRequest<AppStatePayload>("/api/mesh/repair-baseline", {
          method: "POST",
          body: JSON.stringify({})
        }),

  transformMesh: (body: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
    node_id?: string;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/transform", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  fetchRawPatches: (nodeId?: string) =>
    jsonRequest<{ zones: Array<{ zone_index: number; name?: string; raw_patches: RawPatchInfo[] }> }>(
      nodeId
        ? `/api/mesh/raw-patches?node_id=${encodeURIComponent(nodeId)}`
        : "/api/mesh/raw-patches"
    ),

  patchAction: (body: {
    zone_index: number;
    action:
      | "set_bc"
      | "set_clearances"
      | "rename_alias"
      | "batch_alias_prefix"
      | "merge_patches"
      | "split_patch"
      | "set_preserve";
    patch_names: string[];
    cgns_patches?: string[];
    raw_patch?: string;
    preserved?: boolean;
    kind?: string;
    motion?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
    periodicity?: PeriodicityInfo;
    clearances?: ZoneClearanceInfo[];
    node_id?: string;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/patches", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  setPatchPreserve: (body: {
    zone_index: number;
    raw_patch: string;
    preserved: boolean;
    node_id?: string;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/patches", {
      method: "POST",
      body: JSON.stringify({
        action: "set_preserve",
        patch_names: [body.raw_patch],
        ...body
      })
    }),

  fetchNodeState: (nodeId: string) =>
    jsonRequest<AppStatePayload>(`/api/node/${encodeURIComponent(nodeId)}/state`),

  async fetchNodeSurface(nodeId: string): Promise<Mag2SurfaceBundle> {
    const res = await fetch(`/api/node/${encodeURIComponent(nodeId)}/surface`);
    if (!res.ok) throw new Error(`Failed to fetch stage surface for ${nodeId} (HTTP ${res.status})`);
    return parseMag2Surface(await res.arrayBuffer());
  },

  updateNode: (nodeId: string) =>
    jsonRequest<AppStatePayload>(`/api/node/${encodeURIComponent(nodeId)}/update`, {
      method: "POST",
      body: JSON.stringify({})
    }),

  resetNode: (nodeId: string) =>
    jsonRequest<AppStatePayload>(`/api/node/${encodeURIComponent(nodeId)}/reset`, {
      method: "POST",
      body: JSON.stringify({})
    }),

  nodeAction: (nodeId: string, body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>(`/api/node/${encodeURIComponent(nodeId)}/action`, {
      method: "POST",
      body: JSON.stringify(body)
    }),

  updateAllNodes: () =>
    jsonRequest<AppStatePayload>("/api/workflow/update-all", {
      method: "POST",
      body: JSON.stringify({})
    }),

  updateConfigSection: (body: {
    section: "metadata" | "coordinate_system" | "periodicity" | "symmetry_planes" | "idwarp" | "output";
    zone_index?: number;
    data: Record<string, unknown>;
    node_id?: string;
  }) =>
    jsonRequest<AppStatePayload>("/api/config/sections", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  loadConfig: (path: string) =>
    jsonRequest<AppStatePayload>("/api/config/load", {
      method: "POST",
      body: JSON.stringify({ path })
    }),

  saveState: (path: string) =>
    jsonRequest<{ path: string }>("/api/state/save", {
      method: "POST",
      body: JSON.stringify({ path })
    }),

  loadState: (path: string) =>
    jsonRequest<AppStatePayload>("/api/state/load", {
      method: "POST",
      body: JSON.stringify({ path })
    }),

  saveScript: (path: string, content: string) =>
    jsonRequest<{ path: string }>("/api/script/save", {
      method: "POST",
      body: JSON.stringify({ path, content })
    }),

  loadScript: (path: string) =>
    jsonRequest<{ path: string; name: string; content: string }>("/api/script/load", {
      method: "POST",
      body: JSON.stringify({ path })
    }),

  saveConfig: (path: string, relativize = true, workflow?: WorkflowGraph | null) =>
    jsonRequest<{ path: string }>("/api/config/save", {
      method: "POST",
      body: JSON.stringify(
        workflow !== undefined ? { path, relativize, workflow } : { path, relativize }
      )
    }),

  saveWorkflowState: (workflow: WorkflowGraph | null) =>
    jsonRequest<{
      workflow: WorkflowGraph | null;
      node_statuses?: Record<string, { status: import("./types").WorkflowNodeStatus; message: string }>;
    }>("/api/workflow/state", {
      method: "POST",
      body: JSON.stringify({ workflow })
    }),

  workflowFromYaml: () =>
    jsonRequest<{ workflow: WorkflowGraph }>("/api/workflow/from-yaml", {
      method: "POST",
      body: JSON.stringify({})
    }),

  compileWorkflow: (workflow: WorkflowGraph, persist = true) =>
    jsonRequest<WorkflowCompileResult>("/api/workflow/compile", {
      method: "POST",
      body: JSON.stringify({ workflow, persist })
    }),

  exportOutputs: (output_dir: string) =>
    jsonRequest<{
      files: string[];
      reused_volume?: boolean;
      quality?: ZoneQualityItem[] | null;
      post_smoothing_active?: boolean;
      post_smoothing_stats?: PostSmoothingStats | null;
    }>("/api/export", {
      method: "POST",
      body: JSON.stringify({ output_dir })
    }),

  refGeomAction: (body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>("/api/ref-geom", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  ffdAction: (body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>("/api/ffd", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  dvAction: (body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>("/api/dv", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  surfaceConstraintAction: (body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>("/api/surface-constraints", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  constraintAction: (body: Record<string, unknown>) =>
    jsonRequest<AppStatePayload>("/api/constraints", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  runVolume: (maxNegativeCells = 200) =>
    jsonRequest<{
      quality: ZoneQualityItem[];
      negative_cells?: NegativeCellsPayload;
      post_smoothing_active?: boolean;
      post_smoothing_stats?: PostSmoothingStats | null;
    }>("/api/volume/run", {
      method: "POST",
      body: JSON.stringify({ max_negative_cells: maxNegativeCells })
    }),

  fetchNegativeCells: (maxCells: number) =>
    jsonRequest<NegativeCellsPayload>("/api/volume/negative-cells", {
      method: "POST",
      body: JSON.stringify({ max_cells: maxCells })
    }),

  fetchVolumeSlice: (params: {
    zone_index: number;
    axis: "x" | "y" | "z";
    position: number;
    max_cells?: number;
  }) =>
    jsonRequest<SliceResponse>("/api/volume/slice", {
      method: "POST",
      body: JSON.stringify({ max_cells: 20000, ...params })
    }),

  runStressTest: (params: {
    n_samples: number;
    method: "lhs" | "random";
    scale: number;
    run_volume: boolean;
    seed: number;
  }) =>
    jsonRequest<{ samples: StressSample[] }>("/api/stress-test", {
      method: "POST",
      body: JSON.stringify(params)
    }),

  undo: (nodeId?: string) =>
    jsonRequest<AppStatePayload>("/api/history/undo", {
      method: "POST",
      body: JSON.stringify(nodeId ? { node_id: nodeId } : {})
    }),

  redo: (nodeId?: string) =>
    jsonRequest<AppStatePayload>("/api/history/redo", {
      method: "POST",
      body: JSON.stringify(nodeId ? { node_id: nodeId } : {})
    }),

  inferPeriodicity: (body: {
    zone_index: number;
    node_id?: string;
    patch_a?: string;
    patch_b?: string;
    patches_a?: string[];
    patches_b?: string[];
    mode?: "auto" | "rotational" | "translational";
  }) =>
    jsonRequest<PeriodicInferResponse>("/api/mesh/periodic/infer", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  fetchFlowpath: (body?: {
    zone_index?: number;
    node_id?: string;
    hub_patches?: string[];
    shroud_patches?: string[];
  }) =>
    jsonRequest<FlowpathResponse>("/api/mesh/flowpath", {
      method: "POST",
      body: JSON.stringify(body ?? {})
    })
};

export interface DeformSocketCallbacks {
  onFrame: (frame: Mag1Frame) => void;
  onStatus: (status: WsStatus) => void;
  onError: (msg: string) => void;
}

export class DeformSocketClient {
  private ws: WebSocket | null = null;
  private closedByUser = false;
  private reconnectTimer: number | null = null;
  private retryDelayMs = 400;
  private seq = 0;
  private pendingMessage: WsClientMessage | null = null;
  private rafId: number | null = null;
  private frameWaiters: Array<{ seq: number; resolve: () => void; timer: number }> = [];
  private readonly callbacks: DeformSocketCallbacks;

  constructor(callbacks: DeformSocketCallbacks) {
    this.callbacks = callbacks;
  }

  connect(): void {
    this.closedByUser = false;
    this.openSocket();
  }

  disconnect(): void {
    this.closedByUser = true;
    if (this.reconnectTimer !== null) {
      window.clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    this.cancelPending();
    this.resolveAllFrameWaiters();
    if (this.ws) {
      this.ws.close();
      this.ws = null;
    }
    this.callbacks.onStatus("disconnected");
  }

  nextSeq(): number {
    this.seq += 1;
    return this.seq;
  }

  sendAlpha(alpha: number[], evalConstraints = true, runPreview = evalConstraints): number {
    const seq = this.nextSeq();
    const msg: WsClientMessage = {
      type: "set_alpha",
      seq,
      alpha,
      eval_constraints: evalConstraints,
      run_preview: runPreview
    };
    if (evalConstraints || runPreview) {
      // Flush immediately and drop any queued fast-drag frame so commit cannot be overtaken.
      this.cancelPending();
      this.sendNow(msg);
    } else {
      this.queueMessage(msg);
    }
    return seq;
  }

  sendCpDelta(
    cpIndex1Based: number,
    delta: Vec3 | [number, number],
    evalConstraints = true,
    blockIndex = 1,
    runPreview = evalConstraints,
    opts?: { space?: "local" | "world"; commit?: boolean }
  ): number {
    const seq = this.nextSeq();
    const msg: WsClientMessage = {
      type: "set_cp",
      seq,
      cp_index: cpIndex1Based,
      delta,
      block_index: blockIndex,
      eval_constraints: evalConstraints,
      run_preview: runPreview,
      ...(opts?.space ? { space: opts.space } : {}),
      ...(opts?.commit !== undefined ? { commit: opts.commit } : {})
    };
    if (evalConstraints || runPreview || opts?.commit) {
      this.cancelPending();
      this.sendNow(msg);
    } else {
      this.queueMessage(msg);
    }
    return seq;
  }

  sendCpsBatch(
    updates: Array<{ cp_index: number; delta: number[] }>,
    evalConstraints = true,
    blockIndex = 1,
    runPreview = evalConstraints,
    opts?: { space?: "local" | "world"; commit?: boolean }
  ): number {
    const seq = this.nextSeq();
    const msg: WsClientMessage = {
      type: "set_cps",
      seq,
      block_index: blockIndex,
      updates,
      eval_constraints: evalConstraints,
      run_preview: runPreview,
      ...(opts?.space ? { space: opts.space } : {}),
      ...(opts?.commit !== undefined ? { commit: opts.commit } : {})
    };
    if (evalConstraints || runPreview || opts?.commit) {
      this.cancelPending();
      this.sendNow(msg);
    } else {
      this.queueMessage(msg);
    }
    return seq;
  }

  sendEvalConstraints(): number {
    const pending = this.cancelPending();
    if (
      pending &&
      (pending.type === "set_alpha" || pending.type === "set_cp" || pending.type === "set_cps")
    ) {
      const upgraded: WsClientMessage = { ...pending, eval_constraints: true };
      this.sendNow(upgraded);
      return upgraded.seq;
    }
    const seq = this.nextSeq();
    this.sendNow({ type: "eval_constraints", seq });
    return seq;
  }

  sendEvalPreview(): number {
    const pending = this.cancelPending();
    if (
      pending &&
      (pending.type === "set_alpha" || pending.type === "set_cp" || pending.type === "set_cps")
    ) {
      const upgraded: WsClientMessage = {
        ...pending,
        eval_constraints: true,
        run_preview: true
      };
      this.sendNow(upgraded);
      return upgraded.seq;
    }
    const seq = this.nextSeq();
    this.sendNow({ type: "eval_preview", seq });
    return seq;
  }

  sendPreviewScale(scale: number, runPreview = true): number {
    this.cancelPending();
    const seq = this.nextSeq();
    const clamped = Number.isFinite(scale) ? Math.max(0, Math.min(1, scale)) : 1;
    this.sendNow({ type: "preview_scale", seq, scale: clamped, run_preview: runPreview });
    return seq;
  }

  sendPreviewScaleAndWait(scale: number, runPreview = true, timeoutMs = 15000): Promise<void> {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) {
      return Promise.resolve();
    }
    const seq = this.sendPreviewScale(scale, runPreview);
    return new Promise<void>((resolve) => {
      const timer = window.setTimeout(() => {
        this.frameWaiters = this.frameWaiters.filter((w) => w.seq !== seq);
        resolve();
      }, timeoutMs);
      this.frameWaiters.push({ seq, resolve, timer });
    });
  }

  private resolveFrameWaitersUpTo(ackSeq: number): void {
    const keep: Array<{ seq: number; resolve: () => void; timer: number }> = [];
    for (const w of this.frameWaiters) {
      if (w.seq <= ackSeq) {
        window.clearTimeout(w.timer);
        w.resolve();
      } else {
        keep.push(w);
      }
    }
    this.frameWaiters = keep;
  }

  private resolveAllFrameWaiters(): void {
    const all = this.frameWaiters;
    this.frameWaiters = [];
    for (const w of all) {
      window.clearTimeout(w.timer);
      w.resolve();
    }
  }

  sendReset(): number {
    this.cancelPending();
    const seq = this.nextSeq();
    this.sendNow({ type: "reset", seq });
    return seq;
  }

  private cancelPending(): WsClientMessage | null {
    if (this.rafId !== null) {
      window.cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
    const pending = this.pendingMessage;
    this.pendingMessage = null;
    return pending;
  }

  private queueMessage(msg: WsClientMessage): void {
    this.pendingMessage = msg;
    if (this.rafId === null) {
      this.rafId = window.requestAnimationFrame(() => {
        this.rafId = null;
        if (this.pendingMessage) {
          const toSend = this.pendingMessage;
          this.pendingMessage = null;
          this.sendNow(toSend);
        }
      });
    }
  }

  private sendNow(msg: WsClientMessage): void {
    if (this.ws && this.ws.readyState === WebSocket.OPEN) {
      this.ws.send(JSON.stringify(msg));
    }
  }

  private openSocket(): void {
    if (this.closedByUser) return;
    this.callbacks.onStatus("connecting");
    const proto = window.location.protocol === "https:" ? "wss:" : "ws:";
    const url = `${proto}//${window.location.host}/ws/deform`;
    const ws = new WebSocket(url);
    ws.binaryType = "arraybuffer";
    this.ws = ws;

    ws.onopen = () => {
      this.retryDelayMs = 400;
      this.callbacks.onStatus("connected");
    };

    ws.onmessage = (ev: MessageEvent) => {
      if (ev.data instanceof ArrayBuffer) {
        try {
          const frame = parseMag1Frame(ev.data);
          this.resolveFrameWaitersUpTo(frame.header.seq);
          this.callbacks.onFrame(frame);
        } catch (err) {
          this.callbacks.onError(err instanceof Error ? err.message : String(err));
        }
      } else if (typeof ev.data === "string") {
        try {
          const parsed = JSON.parse(ev.data) as { ok?: boolean; error?: string };
          if (parsed.ok === false && parsed.error) {
            this.resolveAllFrameWaiters();
            this.callbacks.onError(parsed.error);
          }
        } catch {
          // Ignore non-JSON text frame.
        }
      }
    };

    ws.onerror = () => {
      this.resolveAllFrameWaiters();
      this.callbacks.onStatus("disconnected");
    };

    ws.onclose = () => {
      this.ws = null;
      this.resolveAllFrameWaiters();
      this.callbacks.onStatus("disconnected");
      if (!this.closedByUser) {
        const delay = this.retryDelayMs;
        this.retryDelayMs = Math.min(4000, this.retryDelayMs * 1.6);
        this.reconnectTimer = window.setTimeout(() => this.openSocket(), delay);
      }
    };
  }
}
