/** FOCUS-WF (ekran nie może utknąć na postępie workflowu): koniec przebiegu workflow z rekordu Claude Code, nie z ciszy agentów; cisza bez rekordu nie zatrzymuje
 *  przebiegu na stałe (dawny cache „stopped”); wiersz sesji zostaje Working, dopóki przebieg biegnie i chwilę po jego końcu.
 *  Dane w katalogu tymczasowym (HOME atrapy przez opcję `home`), czas z atrapy `now` — bez prawdziwego ~/.claude. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { WorkflowReader, type WorkflowRun } from "./workflows";
import { buildDockAgent, finalizeDockAgents, WORKFLOW_SETTLE_MS, type DockFacts } from "./dock-model";

const T = 1_800_000_000_000;
const CWD = "/Users/x/projects/flow";
const SID = "aaaaaaaa-1111-4222-8333-0000000000f1";
const WF = "wf_12345678-abc";
const MIN = 60_000;

/** Przebieg na dysku: journal (started/result), transkrypty agentów, skrypt z meta i opcjonalny rekord końca. */
function rig(t: { after(fn: () => void): void }) {
  const home = mkdtempSync(join(tmpdir(), "mc-focus-wf-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const proj = join(home, ".claude", "projects", CWD.replace(/[^a-zA-Z0-9]/g, "-"));
  const dir = join(proj, SID, "subagents", "workflows", WF);
  const recDir = join(proj, SID, "workflows");
  mkdirSync(dir, { recursive: true });
  mkdirSync(join(recDir, "scripts"), { recursive: true });
  writeFileSync(join(recDir, "scripts", `focus-wf-${WF}.js`),
    "export const meta = {\n  name: 'focus-wf',\n  phases: [\n    { title: 'Zwiad' },\n    { title: 'Projekt' },\n    { title: 'Wdrożenie' },\n    { title: 'Weryfikacja' },\n  ],\n}\n");
  const at = (file: string, ms: number) => utimesSync(file, new Date(ms), new Date(ms));
  return {
    home,
    journal(lines: object[], mtime: number) {
      const f = join(dir, "journal.jsonl");
      writeFileSync(f, [{ type: "launched" }, ...lines].map((l) => JSON.stringify(l)).join("\n") + "\n");
      at(f, mtime);
    },
    agent(id: string, mtime: number) {
      const f = join(dir, `agent-${id}.jsonl`);
      writeFileSync(f, JSON.stringify({ type: "assistant", message: { content: [{ type: "tool_use", name: "Bash", input: { description: "npm run test" } }] } }) + "\n");
      at(f, mtime);
    },
    record(status: string, ended: number) {
      const f = join(recDir, `${WF}.json`);
      writeFileSync(f, JSON.stringify({ runId: WF, status, timestamp: new Date(ended).toISOString(), agentCount: 3 }));
      at(f, ended);
    },
  };
}
const started = (id: string, phase: string) => ({ type: "started", agentId: id, label: id, phase });
const result = (id: string) => ({ type: "result", agentId: id });

function reader(home: string, clock: { now: number }) {
  return new WorkflowReader({ home, now: () => clock.now });
}

test("przebieg: cichy agent bez rekordu biegnie dalej (długi Bash, zadanie w tle) — do 30 min; dopiero potem przerwany (i znika z listy)", (t) => {
  const r = rig(t), clock = { now: T };
  r.journal([started("a1", "Zwiad"), result("a1"), started("a2", "Projekt")], T - 20 * MIN);
  r.agent("a2", T - 15 * MIN);
  const run = reader(r.home, clock).runsFor(CWD, SID)[0];
  assert.equal(run.state, "running", "15 min ciszy agenta to nie koniec (przed 14.11: stopped po 10 min)");
  assert.deepEqual(run.phases.map((p) => [p.title, p.total, p.done, p.running]),
    [["Zwiad", 1, 1, 0], ["Projekt", 1, 0, 1], ["Wdrożenie", 0, 0, 0], ["Weryfikacja", 0, 0, 0]], "fazy z meta skryptu, także jeszcze nie zaczęte");
  assert.equal(run.outcome, undefined);
  assert.equal(run.endedAt, undefined);
  clock.now = T + 16 * MIN;
  // 31 min bez ruchu i bez rekordu: przerwany (zabita sesja); ostatni ruch starszy niż 30 min pokazywania skończonych → poza listą
  assert.deepEqual(reader(r.home, clock).runsFor(CWD, SID), []);
});

test("przebieg: odczyt „przerwany” bez rekordu nie zostaje w cache, gdy agent znów pisze (journal stoi)", (t) => {
  const r = rig(t), clock = { now: T };
  r.journal([started("a1", "Wdrożenie")], T - 40 * MIN);
  r.agent("a1", T - 31 * MIN);
  const wr = reader(r.home, clock);
  assert.deepEqual(wr.runsFor(CWD, SID), [], "przerwany i stary: poza listą");
  r.agent("a1", T + 1000);
  clock.now = T + 5_000;
  assert.deepEqual(wr.runsFor(CWD, SID), [], "w oknie 15 s ten sam odczyt z cache (bez czytania dysku przy każdym GET)");
  clock.now = T + 20_000;
  assert.equal(wr.runsFor(CWD, SID)[0].state, "running", "po 15 s czytany od nowa: agent pisze, przebieg biegnie");
});

test("przebieg: rekord completed kończy od razu (done, outcome, endedAt), bez biegnących agentów", (t) => {
  const r = rig(t), clock = { now: T };
  r.journal([started("a1", "Zwiad"), result("a1"), started("a2", "Projekt"), result("a2"), started("a3", "Wdrożenie")], T - 30_000);
  r.agent("a3", T - 20_000);
  const wr = reader(r.home, clock);
  assert.equal(wr.runsFor(CWD, SID)[0].state, "running");
  r.record("completed", T - 5_000);
  const run = wr.runsFor(CWD, SID)[0];
  assert.equal(run.state, "done");
  assert.equal(run.outcome, "completed");
  assert.equal(run.endedAt, T - 5_000);
  assert.deepEqual(run.running, []);
  assert.ok(run.phases.every((p) => p.running === 0), "koniec: żadna faza nie biegnie");
  assert.equal(run.done, 2);
  assert.equal(run.total, 3);
  assert.ok(run.updatedAt >= T - 5_000);
});

test("przebieg: rekord failed / killed = stopped z outcome; nieznany status rekordu jest pomijany", (t) => {
  for (const [status, state] of [["failed", "stopped"], ["killed", "stopped"]] as const) {
    const r = rig(t), clock = { now: T };
    r.journal([started("a1", "Zwiad"), started("a2", "Zwiad")], T - 10_000);
    r.agent("a1", T - 9_000);
    r.record(status, T - 2_000);
    const run = reader(r.home, clock).runsFor(CWD, SID)[0];
    assert.equal(run.state, state, status);
    assert.equal(run.outcome, status);
    assert.deepEqual(run.running, []);
  }
  const r = rig(t), clock = { now: T };
  r.journal([started("a1", "Zwiad")], T - 10_000);
  r.agent("a1", T - 9_000);
  r.record("running", T - 2_000);
  const run = reader(r.home, clock).runsFor(CWD, SID)[0];
  assert.equal(run.state, "running", "status spoza completed/failed/killed nie kończy przebiegu");
  assert.equal(run.outcome, undefined);
});

test("przebieg bez rekordu i bez biegnącego agenta: przerwa między fazami do 3 min to dalej running, potem done", (t) => {
  const r = rig(t), clock = { now: T };
  r.journal([started("a1", "Zwiad"), result("a1")], T - 2 * MIN);
  assert.equal(reader(r.home, clock).runsFor(CWD, SID)[0].state, "running", "przed 14.11: done po 90 s");
  clock.now = T + 2 * MIN;
  assert.equal(reader(r.home, clock).runsFor(CWD, SID)[0].state, "done");
});

// ── wiersz sesji (finalizeDockAgents) ─────────────────────────────────────────────────────────────────────

const run = (over: Partial<WorkflowRun>): WorkflowRun => ({ id: WF, name: "focus-wf", state: "running", startedAt: T - 20 * MIN, updatedAt: T - 1000,
  total: 5, done: 2, phases: [{ title: "Zwiad", total: 2, done: 2, running: 0 }, { title: "Projekt", total: 3, done: 0, running: 3 }], running: [], ...over });
/** Sesja, która uruchomiła workflow i skończyła własną turę („Workflow started.”) — sama z siebie Done. */
function row(workflows: WorkflowRun[], lastActive = T - 5 * MIN) {
  const facts: DockFacts = {
    id: "p:0:4", sid: SID, cwd: CWD, vaultPath: "/Users/x/vault", where: "Obsidian · terminal 4/5", seenAt: 0, workflows,
    tr: { mtime: lastActive, firstUser: "Run the focus workflow", lastUser: "", lastUserAt: T - 21 * MIN, lastAssistant: "Workflow started.", lastTool: "Workflow",
      question: "", error: "", model: "claude-opus-5-5", turns: 2, lastEvent: "assistant-text" },
    ca: { sessionId: SID, shortId: null, name: "", kind: "interactive", state: "done", status: "idle", waitingFor: null, cwd: CWD, pid: 4242, startedAt: T - 60 * MIN },
  };
  return buildDockAgent(T, facts);
}

test("wiersz: tura agenta skończona + workflow biegnie → Working z postępem (bez done)", () => {
  const a = row([run({})]);
  assert.equal(a.group, "done", "bez przebiegu ten sam wiersz byłby Done");
  const [f] = finalizeDockAgents([a], T);
  assert.equal(f.group, "working");
  assert.deepEqual(f.detail, { kind: "doing", text: "workflow focus-wf · 2/5" });
  assert.equal(f.elapsedMs, 20 * MIN);
});

test("wiersz: po końcu przebiegu Working jeszcze ≤ 30 s, dopóki sesja nie ruszyła; potem zwykła grupa", () => {
  const ended = run({ state: "done", outcome: "completed", endedAt: T - 5_000, done: 5, total: 5 });
  assert.equal(finalizeDockAgents([row([ended])], T)[0].group, "working", "rekord jest, powiadomienie do sesji jeszcze nie doszło");
  assert.deepEqual(finalizeDockAgents([row([ended])], T)[0].detail, { kind: "doing", text: "workflow focus-wf · finishing" });
  const late = run({ state: "done", outcome: "completed", endedAt: T - WORKFLOW_SETTLE_MS - 1 });
  assert.equal(finalizeDockAgents([row([late])], T)[0].group, "done", "po oknie: koniec, alarm done może zadzwonić");
  // sesja przeczytała wynik i napisała podsumowanie: jej transkrypt jest nowszy niż koniec przebiegu — bez wstrzymania
  assert.equal(finalizeDockAgents([row([ended], T - 1_000)], T)[0].group, "done");
  const failed = run({ state: "stopped", outcome: "failed", endedAt: T - 5_000 });
  assert.equal(finalizeDockAgents([row([failed])], T)[0].group, "working", "porażka też czeka na turę sesji");
  // przebieg bez rekordu (stara wersja CLI, zabita sesja) nie ma endedAt: bez wstrzymania
  assert.equal(finalizeDockAgents([row([run({ state: "done" })])], T)[0].group, "done");
});
