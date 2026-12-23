import type {
  JournalCamera,
  JournalMethodName,
  JournalRuntimeApi,
  JournalStepMeta,
  ReplaySpeed,
  ReplayState
} from "./journalTypes";
import { INITIAL_REPLAY_STATE } from "./journalTypes";

export interface ParsedJournalOp {
  method: JournalMethodName;
  args: unknown[];
}

export interface ParsedJournalStep {
  index: number;
  meta: JournalStepMeta;
  ops: ParsedJournalOp[];
  run: () => Promise<void>;
}

export interface JournalPlayerHost {
  resetSession: () => Promise<void>;
  prepareStep: (meta: JournalStepMeta, silent?: boolean) => Promise<void>;
  api: Omit<JournalRuntimeApi, "step">;
}

const RUNTIME_METHODS: JournalMethodName[] = [
  "openNode",
  "focusTab",
  "syncWorkflow",
  "importMesh",
  "nodeAction",
  "updateNode",
  "resetNode",
  "updateAllNodes",
  "patchAction",
  "transformMesh",
  "updateConfigSection",
  "ffdAction",
  "surfaceConstraintAction",
  "dvAction",
  "constraintAction",
  "refGeomAction",
  "obstacleAction",
  "setAlpha",
  "setCpDelta",
  "setCpsBatchDelta",
  "setCp2dDelta",
  "setCpBaseline",
  "setCpsBaselineBatch",
  "runVolumeDeform"
];

const RUNTIME_METHOD_SET = new Set<string>(RUNTIME_METHODS);

function delayMs(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function isVec3(v: unknown): v is [number, number, number] {
  return (
    Array.isArray(v) &&
    v.length === 3 &&
    v.every((n) => typeof n === "number" && Number.isFinite(n))
  );
}

function validateCamera(raw: unknown): JournalCamera | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new SyntaxError("Invalid journal camera metadata: expected object.");
  }
  const obj = raw as Record<string, unknown>;
  if (!isVec3(obj.position) || !isVec3(obj.target)) {
    throw new SyntaxError("Invalid journal camera metadata: position and target must be Vec3.");
  }
  const out: JournalCamera = {
    position: [obj.position[0], obj.position[1], obj.position[2]],
    target: [obj.target[0], obj.target[1], obj.target[2]]
  };
  if (obj.up !== undefined) {
    if (!isVec3(obj.up)) {
      throw new SyntaxError("Invalid journal camera metadata: up must be Vec3.");
    }
    out.up = [obj.up[0], obj.up[1], obj.up[2]];
  }
  return out;
}

function validateMeta(raw: unknown, fallbackLabel: string): JournalStepMeta {
  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) {
    throw new SyntaxError("Journal step metadata must be a JSON object.");
  }
  const obj = raw as Record<string, unknown>;
  const label =
    typeof obj.label === "string" && obj.label.trim().length > 0
      ? obj.label.trim()
      : fallbackLabel;
  const meta: JournalStepMeta = { label };
  if (obj.nodeId !== undefined) {
    if (typeof obj.nodeId !== "string") {
      throw new SyntaxError("Journal step meta.nodeId must be a string.");
    }
    meta.nodeId = obj.nodeId;
  }
  const cam = validateCamera(obj.camera);
  if (cam) meta.camera = cam;
  return meta;
}

/**
 * Strict, non-evaluating declarative parser for MeshAmoeba `.js` journal scripts.
 *
 * Accepts ONLY comments, whitespace, `gui.step(<jsonMeta>, async () => { <gui.<op>(<jsonArgs>)>... })`,
 * `gui.step(<jsonMeta>, { "op": "<op>", "args": [...] })`, or top-level `gui.<op>(<jsonArgs>)`
 * calls where `<op>` is strictly in `RUNTIME_METHOD_SET` and all arguments are pure JSON literals.
 * No dynamic script evaluation occurs anywhere.
 */
class DeclarativeJournalParser {
  private readonly src: string;
  private pos = 0;

  constructor(source: string) {
    this.src = source;
  }

  parse(): Array<{ meta: JournalStepMeta; ops: ParsedJournalOp[] }> {
    const steps: Array<{ meta: JournalStepMeta; ops: ParsedJournalOp[] }> = [];
    this.skipTrivia();
    while (!this.eof()) {
      const stmt = this.parseStatement(steps.length);
      steps.push(stmt);
      this.skipTrivia();
      if (this.peek() === ";") {
        this.pos += 1;
        this.skipTrivia();
      }
    }
    return steps;
  }

  private eof(): boolean {
    return this.pos >= this.src.length;
  }

  private peek(): string {
    return this.src[this.pos] ?? "";
  }

  private skipTrivia(): void {
    const n = this.src.length;
    while (this.pos < n) {
      const ch = this.src[this.pos];
      if (ch === " " || ch === "\t" || ch === "\r" || ch === "\n") {
        this.pos += 1;
        continue;
      }
      if (ch === "/" && this.src[this.pos + 1] === "/") {
        this.pos += 2;
        while (this.pos < n && this.src[this.pos] !== "\n" && this.src[this.pos] !== "\r") {
          this.pos += 1;
        }
        continue;
      }
      if (ch === "/" && this.src[this.pos + 1] === "*") {
        const end = this.src.indexOf("*/", this.pos + 2);
        if (end < 0) {
          throw new SyntaxError(`Unterminated block comment at offset ${this.pos}.`);
        }
        this.pos = end + 2;
        continue;
      }
      break;
    }
  }

  private readIdentifier(): string {
    const start = this.pos;
    if (this.eof() || !/[A-Za-z_$]/.test(this.src[this.pos])) {
      throw new SyntaxError(
        `Unexpected token '${this.src.slice(this.pos, this.pos + 16)}' at offset ${this.pos}.`
      );
    }
    this.pos += 1;
    while (!this.eof() && /[A-Za-z0-9_$]/.test(this.src[this.pos])) {
      this.pos += 1;
    }
    return this.src.slice(start, this.pos);
  }

  private expectChar(ch: string): void {
    this.skipTrivia();
    if (this.src[this.pos] !== ch) {
      throw new SyntaxError(
        `Expected '${ch}' at offset ${this.pos}, found '${this.src.slice(this.pos, this.pos + 12)}'.`
      );
    }
    this.pos += 1;
  }

  private consumeOptionalKeyword(kw: string): boolean {
    this.skipTrivia();
    const end = this.pos + kw.length;
    if (
      this.src.startsWith(kw, this.pos) &&
      (end >= this.src.length || !/[A-Za-z0-9_$]/.test(this.src[end]))
    ) {
      this.pos = end;
      return true;
    }
    return false;
  }

  private readJsonStringEnd(start: number): number {
    let i = start + 1;
    const n = this.src.length;
    while (i < n) {
      const ch = this.src[i];
      if (ch === "\\") {
        i += 2;
        continue;
      }
      if (ch === '"') {
        return i + 1;
      }
      if (ch === "\n" || ch === "\r") {
        throw new SyntaxError(`Unterminated JSON string at offset ${start}.`);
      }
      i += 1;
    }
    throw new SyntaxError(`Unterminated JSON string at offset ${start}.`);
  }

  private readJsonValue(): unknown {
    this.skipTrivia();
    if (this.eof()) {
      throw new SyntaxError(`Expected JSON value at offset ${this.pos}.`);
    }
    const start = this.pos;
    const ch = this.src[start];

    if (ch === '"') {
      const end = this.readJsonStringEnd(start);
      this.pos = end;
      return JSON.parse(this.src.slice(start, end)) as unknown;
    }

    if (ch === "{" || ch === "[") {
      const stack: string[] = [ch];
      let i = start + 1;
      const n = this.src.length;
      while (i < n && stack.length > 0) {
        const c = this.src[i];
        if (c === '"') {
          i = this.readJsonStringEnd(i);
          continue;
        }
        if (c === "{" || c === "[") {
          stack.push(c);
        } else if (c === "}" || c === "]") {
          const open = stack.pop();
          if ((open === "{" && c !== "}") || (open === "[" && c !== "]")) {
            throw new SyntaxError(`Mismatched JSON delimiter '${c}' at offset ${i}.`);
          }
        }
        i += 1;
      }
      if (stack.length !== 0) {
        throw new SyntaxError(`Unterminated JSON container starting at offset ${start}.`);
      }
      this.pos = i;
      return JSON.parse(this.src.slice(start, i)) as unknown;
    }

    // Primitive JSON literals: number, true, false, null
    let i = start;
    while (i < this.src.length && !/[\s,)\];}]/.test(this.src[i])) {
      i += 1;
    }
    const raw = this.src.slice(start, i);
    if (!raw) {
      throw new SyntaxError(`Expected JSON literal at offset ${start}.`);
    }
    this.pos = i;
    try {
      return JSON.parse(raw) as unknown;
    } catch {
      throw new SyntaxError(`Disallowed non-JSON argument '${raw}' at offset ${start}.`);
    }
  }

  private parseJsonArgList(): unknown[] {
    this.expectChar("(");
    const args: unknown[] = [];
    this.skipTrivia();
    if (this.peek() === ")") {
      this.pos += 1;
      return args;
    }
    while (true) {
      args.push(this.readJsonValue());
      this.skipTrivia();
      if (this.peek() === ",") {
        this.pos += 1;
        this.skipTrivia();
        if (this.peek() === ")") {
          this.pos += 1;
          return args;
        }
        continue;
      }
      if (this.peek() === ")") {
        this.pos += 1;
        return args;
      }
      throw new SyntaxError(
        `Expected ',' or ')' in argument list at offset ${this.pos}.`
      );
    }
  }

  private parseAllowlistedGuiCall(): ParsedJournalOp {
    this.consumeOptionalKeyword("await");
    this.skipTrivia();
    const target = this.readIdentifier();
    if (target !== "gui") {
      throw new SyntaxError(
        `Disallowed statement '${target}' at offset ${this.pos - target.length}. Only 'gui.<op>(...)' is permitted.`
      );
    }
    this.expectChar(".");
    const method = this.readIdentifier();
    if (!RUNTIME_METHOD_SET.has(method)) {
      throw new SyntaxError(`Unknown or disallowed journal operation 'gui.${method}'.`);
    }
    const args = this.parseJsonArgList();
    return { method: method as JournalMethodName, args };
  }

  private parseStepBody(): ParsedJournalOp[] {
    this.skipTrivia();
    // Declarative object form: { "op": "<method>", "args": [...] }
    if (this.peek() === "{") {
      const val = this.readJsonValue();
      if (typeof val !== "object" || val === null || Array.isArray(val)) {
        throw new SyntaxError("Declarative step payload must be a JSON object.");
      }
      const obj = val as Record<string, unknown>;
      if (typeof obj.op !== "string" || !RUNTIME_METHOD_SET.has(obj.op)) {
        throw new SyntaxError(`Unknown or disallowed journal operation '${String(obj.op)}'.`);
      }
      const args = obj.args === undefined ? [] : Array.isArray(obj.args) ? obj.args : [obj.args];
      return [{ method: obj.op as JournalMethodName, args }];
    }

    // Recorded arrow block form: async () => { await gui.<op>(...); ... }
    this.consumeOptionalKeyword("async");
    this.expectChar("(");
    this.expectChar(")");
    this.skipTrivia();
    if (!this.src.startsWith("=>", this.pos)) {
      throw new SyntaxError(`Expected '=>' in gui.step callback at offset ${this.pos}.`);
    }
    this.pos += 2;
    this.expectChar("{");
    const ops: ParsedJournalOp[] = [];
    this.skipTrivia();
    while (!this.eof() && this.peek() !== "}") {
      ops.push(this.parseAllowlistedGuiCall());
      this.skipTrivia();
      if (this.peek() === ";") {
        this.pos += 1;
        this.skipTrivia();
      }
    }
    this.expectChar("}");
    return ops;
  }

  private parseStatement(stepIndex: number): { meta: JournalStepMeta; ops: ParsedJournalOp[] } {
    this.consumeOptionalKeyword("await");
    this.skipTrivia();
    const target = this.readIdentifier();
    if (target !== "gui") {
      throw new SyntaxError(
        `Disallowed statement '${target}' at offset ${this.pos - target.length}. Only 'gui.step(...)' or allowlisted 'gui.<op>(...)' calls are permitted.`
      );
    }
    this.expectChar(".");
    const member = this.readIdentifier();

    if (member === "step") {
      this.expectChar("(");
      const rawMeta = this.readJsonValue();
      const meta = validateMeta(rawMeta, `Step ${stepIndex + 1}`);
      this.expectChar(",");
      const ops = this.parseStepBody();
      this.skipTrivia();
      if (this.peek() === ",") {
        this.pos += 1;
      }
      this.expectChar(")");
      return { meta, ops };
    }

    if (!RUNTIME_METHOD_SET.has(member)) {
      throw new SyntaxError(`Unknown or disallowed journal operation 'gui.${member}'.`);
    }
    const args = this.parseJsonArgList();
    return {
      meta: { label: member },
      ops: [{ method: member as JournalMethodName, args }]
    };
  }
}

export function parseJournalScript(
  scriptSource: string
): Array<{ meta: JournalStepMeta; ops: ParsedJournalOp[] }> {
  return new DeclarativeJournalParser(scriptSource).parse();
}

export class JournalPlayer {
  private host: JournalPlayerHost;
  private onChange: (state: ReplayState) => void;
  private steps: ParsedJournalStep[] = [];
  private state: ReplayState = { ...INITIAL_REPLAY_STATE };
  private playToken = 0;

  constructor(host: JournalPlayerHost, onChange: (state: ReplayState) => void) {
    this.host = host;
    this.onChange = onChange;
  }

  getState(): ReplayState {
    return this.state;
  }

  getSteps(): readonly ParsedJournalStep[] {
    return this.steps;
  }

  private setState(patch: Partial<ReplayState>) {
    this.state = { ...this.state, ...patch };
    this.onChange(this.state);
  }

  async load(scriptSource: string, scriptName = "journal.js"): Promise<number> {
    this.playToken += 1;
    let parsed: Array<{ meta: JournalStepMeta; ops: ParsedJournalOp[] }>;
    try {
      parsed = parseJournalScript(scriptSource);
    } catch (err) {
      this.steps = [];
      this.setState({
        ...INITIAL_REPLAY_STATE,
        active: true,
        scriptName,
        error: `Failed to parse script: ${String(err)}`
      });
      throw err;
    }

    const collected: ParsedJournalStep[] = parsed.map((entry, idx) => ({
      index: idx,
      meta: entry.meta,
      ops: entry.ops,
      run: async () => {
        for (const op of entry.ops) {
          const fn = this.host.api[op.method] as (...a: unknown[]) => Promise<void>;
          await fn(...op.args);
        }
      }
    }));

    this.steps = collected;
    this.setState({
      active: true,
      scriptName,
      currentStep: 0,
      totalSteps: collected.length,
      currentLabel: collected[0]?.meta.label ?? "Empty script",
      playing: false,
      busy: false,
      error: null
    });
    return collected.length;
  }

  private async runSingleStep(step: ParsedJournalStep, silent: boolean): Promise<void> {
    await this.host.prepareStep(step.meta, silent);
    await step.run();
  }

  async stepForward(): Promise<boolean> {
    if (!this.state.active || this.state.busy) return false;
    if (this.state.currentStep >= this.steps.length) return false;
    const step = this.steps[this.state.currentStep];
    this.setState({ busy: true, error: null, currentLabel: step.meta.label });
    try {
      await this.runSingleStep(step, false);
      const nextIdx = this.state.currentStep + 1;
      const nextLabel =
        nextIdx < this.steps.length
          ? this.steps[nextIdx].meta.label
          : `Completed (${this.steps.length}/${this.steps.length})`;
      this.setState({
        currentStep: nextIdx,
        currentLabel: nextLabel,
        busy: false
      });
      return true;
    } catch (err) {
      this.setState({
        busy: false,
        playing: false,
        error: `Step ${step.index + 1} (${step.meta.label}) failed: ${String(err)}`
      });
      return false;
    }
  }

  async restart(): Promise<void> {
    this.playToken += 1;
    if (!this.state.active) return;
    this.setState({ playing: false, busy: true, error: null });
    try {
      await this.host.resetSession();
      this.setState({
        currentStep: 0,
        currentLabel: this.steps[0]?.meta.label ?? "",
        busy: false
      });
    } catch (err) {
      this.setState({ busy: false, error: `Restart failed: ${String(err)}` });
    }
  }

  async stepBack(): Promise<boolean> {
    if (!this.state.active || this.state.busy || this.state.currentStep <= 0) return false;
    return this.stepTo(this.state.currentStep - 1);
  }

  async stepTo(targetStep: number): Promise<boolean> {
    this.playToken += 1;
    if (!this.state.active || this.state.busy) return false;
    const clamped = Math.max(0, Math.min(this.steps.length, Math.round(targetStep)));
    if (clamped === this.state.currentStep) return true;
    this.setState({ playing: false, busy: true, error: null });
    try {
      if (clamped < this.state.currentStep) {
        await this.host.resetSession();
        for (let i = 0; i < clamped; i += 1) {
          const isLast = i === clamped - 1;
          await this.runSingleStep(this.steps[i], !isLast);
        }
      } else {
        for (let i = this.state.currentStep; i < clamped; i += 1) {
          const isLast = i === clamped - 1;
          await this.runSingleStep(this.steps[i], !isLast);
        }
      }
      const label =
        clamped < this.steps.length
          ? this.steps[clamped].meta.label
          : `Completed (${this.steps.length}/${this.steps.length})`;
      this.setState({
        currentStep: clamped,
        currentLabel: label,
        busy: false
      });
      return true;
    } catch (err) {
      this.setState({
        busy: false,
        playing: false,
        error: `Jump to step ${clamped} failed: ${String(err)}`
      });
      return false;
    }
  }

  setSpeed(speed: ReplaySpeed): void {
    this.setState({ speed });
  }

  pause(): void {
    this.playToken += 1;
    this.setState({ playing: false });
  }

  play(): void {
    if (!this.state.active || this.state.playing) return;
    if (this.state.currentStep >= this.steps.length) return;
    const myToken = ++this.playToken;
    this.setState({ playing: true, error: null });

    const pump = async () => {
      while (myToken === this.playToken && this.state.active) {
        if (this.state.currentStep >= this.steps.length) {
          this.setState({ playing: false });
          return;
        }
        const ok = await this.stepForward();
        if (!ok || myToken !== this.playToken) {
          this.setState({ playing: false });
          return;
        }
        if (this.state.currentStep >= this.steps.length) {
          this.setState({ playing: false });
          return;
        }
        const wait = Math.round(900 / this.state.speed);
        await delayMs(wait);
      }
    };
    void pump();
  }

  exit(): void {
    this.playToken += 1;
    this.steps = [];
    this.setState({ ...INITIAL_REPLAY_STATE });
  }
}
