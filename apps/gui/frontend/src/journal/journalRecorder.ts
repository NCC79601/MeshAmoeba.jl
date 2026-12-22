import type {
  JournalCamera,
  JournalMethodName,
  JournalStepMeta,
  JournalStepRecord
} from "./journalTypes";

function cloneJson<T>(val: T): T {
  return JSON.parse(JSON.stringify(val)) as T;
}

function roundNum(v: number): number {
  if (!Number.isFinite(v)) return 0;
  return Math.round(v * 1e6) / 1e6;
}

function cleanCamera(cam?: JournalCamera): JournalCamera | undefined {
  if (!cam) return undefined;
  const out: JournalCamera = {
    position: [roundNum(cam.position[0]), roundNum(cam.position[1]), roundNum(cam.position[2])],
    target: [roundNum(cam.target[0]), roundNum(cam.target[1]), roundNum(cam.target[2])]
  };
  if (cam.up) {
    out.up = [roundNum(cam.up[0]), roundNum(cam.up[1]), roundNum(cam.up[2])];
  }
  return out;
}

export class JournalRecorder {
  private recording = false;
  private steps: JournalStepRecord[] = [];
  private listeners = new Set<() => void>();

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  private emit() {
    for (const fn of this.listeners) {
      fn();
    }
  }

  isRecording(): boolean {
    return this.recording;
  }

  getCount(): number {
    return this.steps.length;
  }

  getSteps(): readonly JournalStepRecord[] {
    return this.steps;
  }

  start(): void {
    this.steps = [];
    this.recording = true;
    this.emit();
  }

  stop(): JournalStepRecord[] {
    this.recording = false;
    const out = this.steps.slice();
    this.emit();
    return out;
  }

  clear(): void {
    this.steps = [];
    this.recording = false;
    this.emit();
  }

  record(meta: JournalStepMeta, method: JournalMethodName, ...args: unknown[]): void {
    if (!this.recording) return;
    const label = meta.label.trim();
    if (!label) return;
    const cleanedMeta: JournalStepMeta = { label };
    if (meta.nodeId) cleanedMeta.nodeId = meta.nodeId;
    const cam = cleanCamera(meta.camera);
    if (cam) cleanedMeta.camera = cam;

    this.steps.push({
      meta: cleanedMeta,
      method,
      args: cloneJson(args),
      timestamp: Date.now()
    });
    this.emit();
  }
}

function sanitizeCommentLine(raw: string): string {
  return raw.replace(/[\r\n\u2028\u2029]+/g, " ").trim();
}

export function serializeJournalScript(
  steps: readonly JournalStepRecord[],
  options?: { title?: string }
): string {
  const title = sanitizeCommentLine(options?.title ?? "MeshAmoeba GUI Journal") || "MeshAmoeba GUI Journal";
  const lines: string[] = [
    `// ${title}`,
    `// Recorded steps: ${steps.length}`,
    `// Execute via Script -> Load & Replay Script (.js) in MeshAmoeba Workbench.`,
    ""
  ];

  for (let i = 0; i < steps.length; i += 1) {
    const s = steps[i];
    const safeLabel = sanitizeCommentLine(s.meta.label);
    const metaJson = JSON.stringify(s.meta);
    const serializedArgs = s.args.map((a) => JSON.stringify(a)).join(", ");
    lines.push(`// Step ${i + 1}: ${safeLabel}`);
    lines.push(`await gui.step(${metaJson}, async () => {`);
    lines.push(`  await gui.${s.method}(${serializedArgs});`);
    lines.push("});");
    lines.push("");
  }

  return lines.join("\n");
}
