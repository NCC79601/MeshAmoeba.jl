import { parseMag1Frame, parseMag2Surface, parseMag3Obstacle } from "./protocol";
import type {
  ApiResponse,
  AppStatePayload,
  Mag1Frame,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  PeriodicityInfo,
  SliceResponse,
  StressSample,
  Vec3,
  WorkflowCompileResult,
  WorkflowGraph,
  WsClientMessage,
  WsStatus,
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
  health: () => jsonRequest<{ status: string }>("/api/health"),
  state: () => jsonRequest<AppStatePayload>("/api/state"),

  async fetchSurfaceMesh(): Promise<Mag2SurfaceBundle> {
    const res = await fetch("/api/mesh/surface");
    if (!res.ok) throw new Error(`Failed to fetch surface mesh (HTTP ${res.status})`);
    return parseMag2Surface(await res.arrayBuffer());
  },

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

  importMesh: (body: { paths: string[]; unit?: string; append?: boolean }) =>
    jsonRequest<AppStatePayload>("/api/mesh/import", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  transformMesh: (body: {
    zone_indices: number[];
    op: "translate" | "rotate" | "scale" | "reset";
    vector?: Vec3;
    origin?: Vec3;
    axis?: Vec3;
    angle_deg?: number;
    factors?: Vec3;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/transform", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  patchAction: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix";
    patch_names: string[];
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
    periodicity?: PeriodicityInfo;
  }) =>
    jsonRequest<AppStatePayload>("/api/mesh/patches", {
      method: "POST",
      body: JSON.stringify(body)
    }),

  updateConfigSection: (body: {
    section: "metadata" | "coordinate_system" | "periodicity" | "symmetry_planes" | "idwarp" | "output";
    zone_index?: number;
    data: Record<string, unknown>;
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

  saveConfig: (path: string, relativize = true, workflow?: WorkflowGraph | null) =>
    jsonRequest<{ path: string }>("/api/config/save", {
      method: "POST",
      body: JSON.stringify(
        workflow !== undefined ? { path, relativize, workflow } : { path, relativize }
      )
    }),

  saveWorkflowState: (workflow: WorkflowGraph | null) =>
    jsonRequest<{ workflow: WorkflowGraph | null }>("/api/workflow/state", {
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
    jsonRequest<{ files: string[] }>("/api/export", {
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

  runVolume: () =>
    jsonRequest<{ quality: ZoneQualityItem[] }>("/api/volume/run", {
      method: "POST",
      body: JSON.stringify({})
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

  sendAlpha(alpha: number[], evalConstraints = true): number {
    const seq = this.nextSeq();
    const msg: WsClientMessage = {
      type: "set_alpha",
      seq,
      alpha,
      eval_constraints: evalConstraints
    };
    if (evalConstraints) {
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
    delta: Vec3,
    evalConstraints = true,
    blockIndex = 1
  ): number {
    const seq = this.nextSeq();
    const msg: WsClientMessage = {
      type: "set_cp",
      seq,
      cp_index: cpIndex1Based,
      delta,
      block_index: blockIndex,
      eval_constraints: evalConstraints
    };
    if (evalConstraints) {
      this.cancelPending();
      this.sendNow(msg);
    } else {
      this.queueMessage(msg);
    }
    return seq;
  }

  sendEvalConstraints(): number {
    const pending = this.cancelPending();
    if (pending && (pending.type === "set_alpha" || pending.type === "set_cp")) {
      const upgraded: WsClientMessage = { ...pending, eval_constraints: true };
      this.sendNow(upgraded);
      return upgraded.seq;
    }
    const seq = this.nextSeq();
    this.sendNow({ type: "eval_constraints", seq });
    return seq;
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
          this.callbacks.onFrame(frame);
        } catch (err) {
          this.callbacks.onError(err instanceof Error ? err.message : String(err));
        }
      } else if (typeof ev.data === "string") {
        try {
          const parsed = JSON.parse(ev.data) as { ok?: boolean; error?: string };
          if (parsed.ok === false && parsed.error) {
            this.callbacks.onError(parsed.error);
          }
        } catch {
          // Ignore non-JSON text frame.
        }
      }
    };

    ws.onerror = () => {
      this.callbacks.onStatus("disconnected");
    };

    ws.onclose = () => {
      this.ws = null;
      this.callbacks.onStatus("disconnected");
      if (!this.closedByUser) {
        const delay = this.retryDelayMs;
        this.retryDelayMs = Math.min(4000, this.retryDelayMs * 1.6);
        this.reconnectTimer = window.setTimeout(() => this.openSocket(), delay);
      }
    };
  }
}
