/** FOCUS-WF (14.11) w DockCore: obserwowany agent, który uruchomił workflow i skończył własną turę, nie dostaje alarmu „done”
 *  (ani fałszywego „needs” z werdyktu sędziego), dopóki przebieg biegnie; koniec przebiegu (rekord) → po turze sesji albo po oknie
 *  30 s jeden alarm „done”. Atrapy jak w dock-core-focus.test.ts: fixture, FakeHost, sędzia-rejestrator, bez dźwięku i procesów. */
import test from "node:test";
import assert from "node:assert/strict";
import { agent, baseFixture, coreFromFixture, NOW, transcript, verdict } from "./testing/fixtures";
import type { WorkflowRun } from "./core/workflows";
import { WORKFLOW_SETTLE_MS } from "./core/dock-model";

const W = "aaaaaaaa-1111-4222-8333-0000000000a1";
const run = (over: Partial<WorkflowRun> = {}): WorkflowRun => ({ id: "wf_focus-1", name: "focus-wf", state: "running", startedAt: NOW - 600_000,
  updatedAt: NOW - 2_000, total: 6, done: 2, running: [{ label: "Projektant", phase: "Projekt", tool: "Read dock-page.ts" }],
  phases: [{ title: "Zwiad", total: 2, done: 2, running: 0 }, { title: "Projekt", total: 1, done: 0, running: 1 }, { title: "Wdrożenie", total: 0, done: 0, running: 0 },
    { title: "Weryfikacja", total: 0, done: 0, running: 0 }], ...over });

async function rig(t: { after(fn: () => void): void }) {
  // W: tura skończona („Workflow started.”), CLI: idle/done; przebieg biegnie w tle
  const tr = transcript({ mtime: NOW - 300_000, firstUser: "Run the focus workflow", lastAssistant: "Workflow started — I will report when it ends.", turns: 2, lastEvent: "assistant-text" });
  const f = baseFixture("focus-wf", {
    claude: [agent({ sessionId: W, pid: 4242, status: "idle", state: "done" })],
    transcripts: { [W]: tr },
    runs: { [W]: [run()] },
    views: [],
    master: { judge: true, nudges: false },
  });
  const { core, judge } = await coreFromFixture(f, {
    persistence: { load: async () => ({ dockJudge: true, dockNudges: false }), save: async () => undefined },
    alarmSound: () => undefined,
    focusTickMs: 0,
  });
  t.after(() => core.stop());
  return { core, f, judge };
}
const rowOf = (core: Awaited<ReturnType<typeof rig>>["core"]) => core.listAgents().find((a) => a.id === `c:${W}`)!;
const alarms = (core: Awaited<ReturnType<typeof rig>>["core"]) => core.focusState().alarms.map((a) => [a.id, a.kind]);

test("FOCUS-WF: obserwowany agent idle + workflow running → Working z postępem, bez alarmu i bez sędziego przez 40 min", async (t) => {
  const { core, f, judge } = await rig(t);
  assert.equal(rowOf(core).group, "working");
  await core.watchAgent(`c:${W}`, true);
  for (const dt of [5_000, 60_000, 10 * 60_000, 25 * 60_000, 40 * 60_000]) {
    f.now = NOW + dt;
    f.runs[W] = [run({ done: 2 + Math.min(3, Math.floor(dt / 600_000)), updatedAt: f.now - 1_000 })];
    const a = rowOf(core);
    assert.equal(a.group, "working", `+${dt / 1000} s`);
    assert.match(a.detail.text, /^workflow focus-wf · \d\/6$/);
    assert.deepEqual(alarms(core), [], `+${dt / 1000} s: bez alarmu`);
  }
  assert.deepEqual(judge.wants.filter((w) => w.sid === W), [], "sędzia nie ocenia przerwy sesji, której przebieg biegnie");
});

test("FOCUS-WF: koniec przebiegu (rekord) daje jeden alarm done dopiero po oknie 30 s, gdy sesja milczy; sędzia czeka do końca okna", async (t) => {
  const { core, f, judge } = await rig(t);
  await core.watchAgent(`c:${W}`, true);
  assert.equal(rowOf(core).group, "working");
  // przebieg kończy się rekordem; sesja jeszcze nie ruszyła (powiadomienie w drodze)
  const end = NOW + 60_000;
  f.now = end + 2_000;
  f.runs[W] = [run({ state: "done", outcome: "completed", endedAt: end, done: 6, running: [], phases: run().phases.map((p) => ({ ...p, running: 0 })) })];
  assert.equal(rowOf(core).group, "working", "w oknie 30 s po końcu: jeszcze Working");
  assert.deepEqual(alarms(core), []);
  assert.deepEqual(judge.wants.filter((w) => w.sid === W), [], "w oknie po końcu sędzia nie ocenia przerwy przed turą podsumowania");
  f.now = end + WORKFLOW_SETTLE_MS + 1_000;
  assert.equal(rowOf(core).group, "done");
  assert.deepEqual(alarms(core), [[`c:${W}`, "done"]], "jeden alarm na koniec");
  f.now += 5_000;
  rowOf(core);
  assert.deepEqual(alarms(core), [[`c:${W}`, "done"]], "bez powtórki");
});

test("FOCUS-WF: sesja czyta wynik i pisze podsumowanie → Working, potem jeden alarm done (bez alarmu w przerwie przed turą)", async (t) => {
  const { core, f } = await rig(t);
  await core.watchAgent(`c:${W}`, true);
  const end = NOW + 120_000;
  f.now = end + 1_000;
  f.runs[W] = [run({ state: "done", outcome: "completed", endedAt: end, done: 6, running: [] })];
  assert.equal(rowOf(core).group, "working");
  // tura podsumowania
  f.claude = [agent({ sessionId: W, pid: 4242, status: "busy", state: "working" })];
  f.transcripts[W] = transcript({ mtime: end + 3_000, firstUser: "Run the focus workflow", lastTool: "Read report.md", lastUserAt: end + 1_500, turns: 3, lastEvent: "tool" });
  f.now = end + 4_000;
  assert.equal(rowOf(core).group, "working");
  assert.deepEqual(alarms(core), []);
  f.claude = [agent({ sessionId: W, pid: 4242, status: "idle", state: "done" })];
  f.transcripts[W] = transcript({ mtime: end + 20_000, firstUser: "Run the focus workflow", lastAssistant: "Workflow done: 6/6, tests green.", turns: 3, lastEvent: "assistant-text" });
  f.now = end + 21_000;
  assert.equal(rowOf(core).group, "done", "transkrypt nowszy niż koniec: bez wstrzymania");
  assert.deepEqual(alarms(core), [[`c:${W}`, "done"]]);
});

test("FOCUS-WF: werdykt sędziego „needs_input” wydany na stan bez przebiegu nadal działa (kontrola: reguła dotyczy tylko biegnącego workflow)", async (t) => {
  const { core, f, judge } = await rig(t);
  f.runs[W] = [];
  f.now = NOW + 30_000;
  assert.equal(rowOf(core).group, "done");
  assert.equal(judge.wants.filter((w) => w.sid === W).length, 1, "skończona tura bez przebiegu idzie do sędziego jak dotąd");
  f.verdicts[W] = verdict("needs_input", f.transcripts[W], { question: "Which port?" });
  assert.equal(rowOf(core).group, "needs");
});
