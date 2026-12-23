import type { Vec3, WorkflowEdge, WorkflowNode } from "../api/types";

export interface JournalCamera {
  position: Vec3;
  target: Vec3;
  up?: Vec3;
}

export interface JournalStepMeta {
  label: string;
  nodeId?: string;
  camera?: JournalCamera;
}

export type JournalMethodName =
  | "openNode"
  | "focusTab"
  | "syncWorkflow"
  | "importMesh"
  | "nodeAction"
  | "updateNode"
  | "resetNode"
  | "updateAllNodes"
  | "patchAction"
  | "transformMesh"
  | "updateConfigSection"
  | "ffdAction"
  | "surfaceConstraintAction"
  | "dvAction"
  | "constraintAction"
  | "refGeomAction"
  | "obstacleAction"
  | "setAlpha"
  | "setCpDelta"
  | "setCpsBatchDelta"
  | "setCp2dDelta"
  | "setCpBaseline"
  | "setCpsBaselineBatch"
  | "runVolumeDeform";

export interface JournalStepRecord {
  meta: JournalStepMeta;
  method: JournalMethodName;
  args: unknown[];
  timestamp: number;
}

export interface JournalRuntimeApi {
  step: (meta: JournalStepMeta, fn: () => Promise<void> | void) => Promise<void>;
  openNode: (nodeId: string) => Promise<void>;
  focusTab: (tabId: string) => Promise<void>;
  syncWorkflow: (nodes: WorkflowNode[], edges: WorkflowEdge[]) => Promise<void>;
  importMesh: (body: Record<string, unknown>) => Promise<void>;
  nodeAction: (nodeId: string, body: Record<string, unknown>) => Promise<void>;
  updateNode: (nodeId: string) => Promise<void>;
  resetNode: (nodeId: string) => Promise<void>;
  updateAllNodes: () => Promise<void>;
  patchAction: (body: Record<string, unknown>) => Promise<void>;
  transformMesh: (body: Record<string, unknown>) => Promise<void>;
  updateConfigSection: (section: string, data: unknown, nodeId?: string) => Promise<void>;
  ffdAction: (body: Record<string, unknown>) => Promise<void>;
  surfaceConstraintAction: (body: Record<string, unknown>) => Promise<void>;
  dvAction: (body: Record<string, unknown>) => Promise<void>;
  constraintAction: (body: Record<string, unknown>) => Promise<void>;
  refGeomAction: (body: Record<string, unknown>) => Promise<void>;
  obstacleAction: (body: Record<string, unknown>) => Promise<void>;
  setAlpha: (dvIndex: number, value: number) => Promise<void>;
  setCpDelta: (blockIndex: number, cpIndex: number, delta: Vec3) => Promise<void>;
  setCpsBatchDelta: (
    blockIndex: number,
    updates: Array<{ cp_index: number; delta: Vec3 | [number, number] }>
  ) => Promise<void>;
  setCp2dDelta: (blockIndex: number, cpIndex: number, delta: [number, number]) => Promise<void>;
  setCpBaseline: (blockIndex: number, cpIndex: number, position: Vec3) => Promise<void>;
  setCpsBaselineBatch: (
    blockIndex: number,
    updates: { cp_index: number; position: Vec3 }[]
  ) => Promise<void>;
  runVolumeDeform: (body?: Record<string, unknown>) => Promise<void>;
}

export type ReplaySpeed = 0.5 | 1 | 2;

export interface ReplayState {
  active: boolean;
  scriptName: string;
  currentStep: number;
  totalSteps: number;
  currentLabel: string;
  playing: boolean;
  busy: boolean;
  speed: ReplaySpeed;
  error: string | null;
}

export const INITIAL_REPLAY_STATE: ReplayState = {
  active: false,
  scriptName: "",
  currentStep: 0,
  totalSteps: 0,
  currentLabel: "",
  playing: false,
  busy: false,
  speed: 1,
  error: null
};
