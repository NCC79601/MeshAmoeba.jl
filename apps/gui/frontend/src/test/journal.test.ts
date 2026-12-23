import { describe, expect, it, vi } from "vitest";
import { JournalPlayer, type JournalPlayerHost } from "../journal/journalPlayer";
import { JournalRecorder, serializeJournalScript } from "../journal/journalRecorder";
import type { JournalStepMeta, ReplayState } from "../journal/journalTypes";

function makeMockHost() {
  const log: string[] = [];
  const prepared: Array<{ meta: JournalStepMeta; silent: boolean }> = [];

  const noop = (name: string) =>
    vi.fn(async (...args: unknown[]) => {
      log.push(`${name}:${JSON.stringify(args)}`);
    });

  const host: JournalPlayerHost = {
    resetSession: vi.fn(async () => {
      log.push("RESET");
    }),
    prepareStep: vi.fn(async (meta: JournalStepMeta, silent = false) => {
      prepared.push({ meta, silent });
    }),
    api: {
      openNode: noop("openNode"),
      focusTab: noop("focusTab"),
      syncWorkflow: noop("syncWorkflow"),
      importMesh: noop("importMesh"),
      nodeAction: noop("nodeAction"),
      updateNode: noop("updateNode"),
      resetNode: noop("resetNode"),
      updateAllNodes: noop("updateAllNodes"),
      patchAction: noop("patchAction"),
      transformMesh: noop("transformMesh"),
      updateConfigSection: noop("updateConfigSection"),
      ffdAction: noop("ffdAction"),
      surfaceConstraintAction: noop("surfaceConstraintAction"),
      dvAction: noop("dvAction"),
      constraintAction: noop("constraintAction"),
      refGeomAction: noop("refGeomAction"),
      obstacleAction: noop("obstacleAction"),
      setAlpha: noop("setAlpha"),
      setCpDelta: noop("setCpDelta"),
      setCpsBatchDelta: noop("setCpsBatchDelta"),
      setCp2dDelta: noop("setCp2dDelta"),
      setCpBaseline: noop("setCpBaseline"),
      setCpsBaselineBatch: noop("setCpsBaselineBatch"),
      runVolumeDeform: noop("runVolumeDeform")
    }
  };

  return { host, log, prepared };
}

describe("JS Journal Recorder & Step-by-Step Player", () => {
  it("records only while active, serializes clean .js script, and replays step-by-step", async () => {
    const rec = new JournalRecorder();
    expect(rec.isRecording()).toBe(false);

    // Ignored while not recording
    rec.record({ label: "Ignored step" }, "updateAllNodes");
    expect(rec.getCount()).toBe(0);

    rec.start();
    expect(rec.isRecording()).toBe(true);

    rec.record(
      {
        label: "Import rotor mesh",
        nodeId: "import_1",
        camera: { position: [1, 2, 3], target: [0, 0, 0], up: [0, 1, 0] }
      },
      "importMesh",
      { paths: ["rotor.cgns"], unit: "m", append: false, node_id: "import_1" }
    );
    rec.record(
      { label: "Rename zone", nodeId: "asm_1" },
      "nodeAction",
      "asm_1",
      { action: "rename_zone", zone_index: 1, new_name: "Rotor" }
    );
    rec.record(
      { label: "Set DV #1", nodeId: "deform_1" },
      "setAlpha",
      1,
      0.25
    );

    const steps = rec.stop();
    expect(rec.isRecording()).toBe(false);
    expect(steps).toHaveLength(3);

    const script = serializeJournalScript(steps, { title: "Rotor Demo" });
    expect(script).toContain("// Rotor Demo");
    expect(script).toContain("await gui.step(");
    expect(script).toContain("await gui.importMesh(");
    expect(script).toContain("await gui.nodeAction(");
    expect(script).toContain("await gui.setAlpha(1, 0.25);");

    // Load into JournalPlayer
    const { host, log, prepared } = makeMockHost();
    let latestState: ReplayState | null = null;
    const player = new JournalPlayer(host, (st) => {
      latestState = st;
    });

    const count = await player.load(script, "rotor_demo.js");
    expect(count).toBe(3);
    expect(latestState!.active).toBe(true);
    expect(latestState!.currentStep).toBe(0);
    expect(latestState!.totalSteps).toBe(3);
    expect(log).toEqual([]); // Dry-collect pass does NOT mutate live state

    // Step forward twice
    expect(await player.stepForward()).toBe(true);
    expect(latestState!.currentStep).toBe(1);
    expect(prepared[0].meta.nodeId).toBe("import_1");
    expect(prepared[0].meta.camera?.position).toEqual([1, 2, 3]);

    expect(await player.stepForward()).toBe(true);
    expect(latestState!.currentStep).toBe(2);
    expect(log).toHaveLength(2);
    expect(log[0]).toContain("importMesh:");
    expect(log[1]).toContain("nodeAction:");

    // Step back cleanly resets and replays strictly up to step 1
    expect(await player.stepBack()).toBe(true);
    expect(latestState!.currentStep).toBe(1);
    expect(log[2]).toBe("RESET");
    expect(log[3]).toContain("importMesh:");
    expect(log).toHaveLength(4);

    // Jump to end
    expect(await player.stepTo(3)).toBe(true);
    expect(latestState!.currentStep).toBe(3);
    expect(latestState!.currentLabel).toContain("Completed");

    // Jump backwards to step 1 (replays from reset)
    expect(await player.stepTo(1)).toBe(true);
    expect(latestState!.currentStep).toBe(1);
    expect(log[log.length - 1]).toContain("importMesh");

    // Jump to 0 resets cleanly
    expect(await player.stepTo(0)).toBe(true);
    expect(latestState!.currentStep).toBe(0);
    expect(log[log.length - 1]).toBe("RESET");

    // Restart returns to step 0
    await player.restart();
    expect(latestState!.currentStep).toBe(0);

    // Speed change & exit
    player.setSpeed(2);
    expect(latestState!.speed).toBe(2);
    player.exit();
    expect(latestState!.active).toBe(false);
    expect(latestState!.totalSteps).toBe(0);
  });

  it("supports hand-written scripts calling gui methods directly without gui.step wrappers", async () => {
    const { host, log } = makeMockHost();
    let latestState: ReplayState | null = null;
    const player = new JournalPlayer(host, (st) => {
      latestState = st;
    });

    const rawScript = `
      await gui.updateNode("n1");
      await gui.updateAllNodes();
    `;
    const count = await player.load(rawScript, "direct.js");
    expect(count).toBe(2);
    expect(await player.stepForward()).toBe(true);
    expect(await player.stepForward()).toBe(true);
    expect(await player.stepForward()).toBe(false);
    expect(latestState!.currentStep).toBe(2);
    expect(log).toEqual(['updateNode:["n1"]', "updateAllNodes:[]"]);
  });

  it("supports declarative step object syntax and strips newlines from serialized comments", async () => {
    const rec = new JournalRecorder();
    rec.start();
    rec.record({ label: "Line1\nfetch('http://evil')\r\nLine2" }, "updateAllNodes");
    const script = serializeJournalScript(rec.stop(), { title: "Title\nwindow.alert(1)" });
    expect(script).not.toContain("\nwindow.alert(1)");
    expect(script).not.toContain("\nfetch(");

    const { host, log } = makeMockHost();
    const player = new JournalPlayer(host, () => undefined);
    expect(await player.load(script, "sanitized.js")).toBe(1);
    expect(await player.stepForward()).toBe(true);
    expect(log).toEqual(["updateAllNodes:[]"]);

    const declarative = `
      await gui.step({"label":"Sync","nodeId":"n1"}, {"op":"updateNode","args":["n1"]});
    `;
    expect(await player.load(declarative, "decl.js")).toBe(1);
    expect(await player.stepForward()).toBe(true);
    expect(log).toEqual(["updateAllNodes:[]", 'updateNode:["n1"]']);
  });

  it("rejects arbitrary JavaScript payloads and unknown operations without executing code", async () => {
    const { host, log } = makeMockHost();
    const player = new JournalPlayer(host, () => undefined);

    const maliciousPayloads = [
      `fetch("/api/config/save", { method: "POST" });`,
      `window.location = "https://example.invalid";`,
      `await gui.step({"label":"x"}, async () => { fetch("/api/export"); });`,
      `await gui.evalEvil("payload");`,
      `await gui.step({"label":"x"}, {"op":"unknownOp","args":[]});`,
      `await gui.updateNode(window.location.href);`
    ];

    for (const payload of maliciousPayloads) {
      await expect(player.load(payload, "evil.js")).rejects.toThrow();
    }
    expect(log).toEqual([]);
  });
});
