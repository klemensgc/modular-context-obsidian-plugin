/** Runda focus w DockCore (WP-FOCUS F1): potwierdzenie PID pod zamknięcie na migawce ps (atrapa), ponowne potwierdzenie
 *  przed sygnałem (ponownie użyty pid), trwałość listy obserwowanych, zegar alarmu i ustawienie alarmSound.
 *  Sygnały idą do atrapy killProcess, dźwięk do atrapy alarmSound — żaden prawdziwy proces ani afplay. */
import test from "node:test";
import assert from "node:assert/strict";
import { DockCore } from "./dock-core";
import { ProcTable } from "./proc-table";
import { agent, baseFixture, coreFromFixture, NOW, transcript, VAULT } from "./testing/fixtures";
import type { DockFixture } from "./testing/legacy-collect";
import { FocusError } from "./core/focus";

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const B = "bbbbbbbb-1111-4222-8333-000000000002";
const C = "cccccccc-1111-4222-8333-000000000003";
const D = "dddddddd-1111-4222-8333-000000000004";
const E = "eeeeeeee-1111-4222-8333-000000000005";
const X = "ffffffff-1111-4222-8333-000000000006";
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

const PS_LINES = {
  shell: " 1000     1 ttys001  Ss   01:00 -zsh",
  a: " 1001  1000 ttys001  S+   01:00 /Users/x/.local/bin/claude",
  b: ` 1002  1000 ttys002  S+   01:00 /Users/x/.local/bin/claude --session-id ${B}`,
  c: " 1003  1000 ttys003  S+   01:00 /opt/homebrew/bin/node /x/script.js",
  d: ` 1004  1000 ttys004  S+   01:00 /Users/x/.local/bin/claude -p hej`,
  e: ` 1005  1000 ttys005  S+   01:00 /Users/x/.local/bin/claude --session-id ${X}`,
};

function fx(): DockFixture {
  const done = transcript({ mtime: NOW - 120_000, firstUser: "Fix", lastAssistant: "Tests green.", turns: 3, lastEvent: "assistant-text" });
  const working = transcript({ mtime: NOW - 3_000, firstUser: "Build", lastTool: "Edit a.ts", lastUserAt: NOW - 60_000, turns: 2, lastEvent: "tool" });
  return baseFixture("focus", {
    // A: zwykłe `claude` (sid tylko z `claude agents`), B: --session-id, C: pid to nie claude, D: claude -p, E: argv z inną sesją.
    claude: [
      agent({ sessionId: A, pid: 1001, status: "idle", state: "done" }),
      agent({ sessionId: B, pid: 1002, status: "busy", state: "working" }),
      agent({ sessionId: C, pid: 1003, status: "idle", state: "done" }),
      agent({ sessionId: D, pid: 1004, status: "idle", state: "done" }),
      agent({ sessionId: E, pid: 1005, status: "idle", state: "done" }),
    ],
    transcripts: { [A]: done, [B]: working, [C]: done, [D]: done, [E]: done },
    views: [],
  });
}

async function rig(t: { after(fn: () => void): void }, over: { stored?: Record<string, unknown>; tickMs?: number } = {}) {
  const f = fx();
  const st = { ps: Object.values(PS_LINES).join("\n"), kills: [] as [number, string][], sounds: 0, saves: [] as Record<string, unknown>[], stored: { ...(over.stored ?? {}) } as Record<string, unknown> };
  const procTable = new ProcTable({ run: async () => st.ps });
  const { core } = await coreFromFixture(f, {
    procTable,
    // UX1 P3: dźwięk domyślnie wyłączony — te testy sprawdzają dźwięk, więc go włączają (chyba że `stored` mówi inaczej).
    persistence: { load: async () => ({ dockJudge: false, dockNudges: false, dockAlarmSound: true, ...st.stored }), save: async (fields) => { st.saves.push(fields); Object.assign(st.stored, fields); } },
    killProcess: (pid, sig) => { st.kills.push([pid, sig]); },
    alarmSound: () => { st.sounds++; },
    closeGraceMs: 40,
    killAfterMs: 40,
    focusTickMs: over.tickMs ?? 0,
  });
  t.after(() => core.stop());
  await procTable.refresh();
  return { core, f, st, procTable };
}

const group = (core: DockCore, sid: string) => core.listAgents().find((a) => a.id === `c:${sid}`)?.group;

test("DockCore close: PID potwierdzony (zwykłe claude z `claude agents`, --session-id); obcy proces, claude -p i inna sesja → 404 no-process", async (t) => {
  const { core, st } = await rig(t);
  assert.equal(group(core, A), "done");
  assert.equal(group(core, B), "working");
  for (const sid of [C, D, E]) {
    await assert.rejects(core.closeAgents([`c:${sid}`], false), (e: unknown) => e instanceof FocusError && e.status === 404 && e.body.error === "no-process", sid);
  }
  await assert.rejects(core.closeAgents([`c:${B}`], false), (e: unknown) => e instanceof FocusError && e.status === 409, "pracujący bez confirm");
  const c = await core.closeAgents([`c:${A}`, `c:${B}`], true);
  assert.deepEqual(c.ids, [`c:${A}`, `c:${B}`]);
  assert.deepEqual(core.focusState().closing, [c]);
  await sleep(70);
  assert.deepEqual(st.kills, [[1001, "SIGTERM"], [1002, "SIGTERM"]]);
  // Procesy w atrapie ps nie wychodzą → po killAfterMs SIGKILL po ponownym potwierdzeniu.
  await sleep(80);
  assert.deepEqual(st.kills, [[1001, "SIGTERM"], [1002, "SIGTERM"], [1001, "SIGKILL"], [1002, "SIGKILL"]]);
});

test("DockCore close: pid ponownie użyty w karencji (nowy proces, inny czas startu) i proces, który wyszedł, nie dostają sygnału", async (t) => {
  const { core, st } = await rig(t);
  await core.closeAgents([`c:${A}`, `c:${B}`], true);
  // 1001: ten sam numer, nowy proces (etime 00:01); 1002 wyszedł.
  st.ps = [PS_LINES.shell, " 1001  1000 ttys001  S+   00:01 /Users/x/.local/bin/claude"].join("\n");
  await sleep(150);
  assert.deepEqual(st.kills, []);
});

test("DockCore close: SIGTERM wystarczył (proces wyszedł) → bez SIGKILL; undo w karencji → żadnego sygnału", async (t) => {
  const { core, st } = await rig(t);
  const c = await core.closeAgents([`c:${A}`], false);
  assert.equal(core.undoClose(c.closeId), true);
  await sleep(100);
  assert.deepEqual(st.kills, []);
  await core.closeAgents([`c:${A}`], false);
  await sleep(60);
  assert.deepEqual(st.kills, [[1001, "SIGTERM"]]);
  st.ps = [PS_LINES.shell, PS_LINES.b].join("\n");
  await sleep(80);
  assert.deepEqual(st.kills, [[1001, "SIGTERM"]]);
});

test("DockCore watch → Follow (§2.4, §2.6): dockWatched `c:` zmigrowane po starcie, /api/watch = follow agenta (dockFollow; dockWatched nietknięte); zamknięta sesja nie jest obserwowana, wpis zostaje pamięcią", async (t) => {
  const { core, st, f } = await rig(t, { stored: { dockWatched: [`c:${B}`, "zły", `c:${B}`] } });
  core.listAgents();
  assert.deepEqual(core.focusState().watched, [`c:${B}`]);
  assert.deepEqual(await core.watchAgent(`c:${A}`, true), [`c:${B}`, `c:${A}`]);
  assert.deepEqual((st.stored.dockFollow as { items: { key: string }[] }).items.map((x) => x.key), [`agent:${B}`, `agent:${A}`]);
  assert.deepEqual(st.stored.dockWatched, [`c:${B}`, "zły", `c:${B}`], "stary klucz nie jest pisany");
  await core.closeAgents([`c:${A}`], false);
  await sleep(60);
  // Proces wyszedł (atrapa `claude agents` już go nie zna): sesja nie jest żywa, więc nie jest obserwowana.
  f.claude = f.claude.filter((x) => x.sessionId !== A);
  core.listAgents();
  assert.deepEqual(core.focusState().watched, [`c:${B}`]);
  assert.deepEqual((st.stored.dockFollow as { items: { key: string }[] }).items.map((x) => x.key), [`agent:${B}`, `agent:${A}`], "pamięć na wznowienie");
});

test("DockCore alarm: zegar demona dzwoni bez czytania tablicy (raz na stan); alarmSound=false wycisza, wpis zostaje", async (t) => {
  const { core, st, f } = await rig(t, { tickMs: 10 });
  await core.watchAgent(`c:${B}`, true);
  await sleep(30);
  assert.deepEqual(core.focusState().alarms, []);
  // B kończy turę.
  f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "idle", state: "done" } : a));
  f.transcripts[B] = transcript({ mtime: NOW - 60_000, firstUser: "Build", lastAssistant: "Built.", turns: 2, lastEvent: "assistant-text" });
  f.now = NOW + 2_000;
  await sleep(40);
  assert.deepEqual(core.focusState().alarms.map((a) => [a.id, a.kind]), [[`c:${B}`, "done"]]);
  assert.equal(st.sounds, 1);
  f.now = NOW + 4_000;
  await sleep(40);
  assert.equal(st.sounds, 1, "raz na stan");
  core.ackAlarm(`c:${B}`);
  assert.deepEqual(core.focusState().alarms, []);
  // Wyciszenie: nowa tura i znów koniec — wpis jest, dźwięku nie ma. R3 S7: tura ≥ 60 s (krótsza kończy się `idle`
  // bez wpisu — test S7 w dock-core-r3.test.ts).
  await core.setSettings({ alarmSound: false });
  assert.equal(core.settings().alarmSound, false);
  assert.equal(st.stored.dockAlarmSound, false);
  f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "busy", state: "working" } : a));
  f.transcripts[B] = transcript({ mtime: NOW + 5_000, firstUser: "Build", lastTool: "Edit", lastUserAt: NOW + 4_500, turns: 3, lastEvent: "tool" });
  f.now = NOW + 6_000;
  assert.equal(group(core, B), "working");
  f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "idle", state: "done" } : a));
  f.transcripts[B] = transcript({ mtime: NOW + 80_500, firstUser: "Build", lastAssistant: "Built again.", turns: 3, lastEvent: "assistant-text" });
  f.now = NOW + 82_000;
  assert.equal(group(core, B), "done");
  assert.deepEqual(core.focusState().alarms.map((a) => a.kind), ["done"]);
  assert.equal(st.sounds, 1);
});

test("DockCore commanderActions: watch + close skończonych od razu, pracujący pominięty, undo = closeId", async (t) => {
  const { core, st } = await rig(t);
  const out = await core.commanderActions([{ kind: "watch", id: `c:${B}`, on: true }, { kind: "close", ids: [`c:${A}`, `c:${B}`, `c:${C}`] }]);
  assert.deepEqual(out.undo?.ids, [`c:${A}`]);
  assert.deepEqual(out.results, [
    { kind: "watch", id: `c:${B}`, ok: true },
    { kind: "close", id: `c:${A}`, ok: true },
    { kind: "close", id: `c:${B}`, ok: false, error: "needs-confirm" },
    { kind: "close", id: `c:${C}`, ok: false, error: "no-process" },
  ]);
  assert.deepEqual(out.watched, [`c:${B}`]);
  assert.equal(core.undoClose(out.undo!.closeId), true);
  await sleep(80);
  assert.deepEqual(st.kills, []);
  void VAULT;
});

// ── Runda 2 widgetu (D6): dzwonek po sessionId ───────────────────────────────────────────────────

test("Follow (alias /api/pin): śledzony = obserwowany i przerywa — zegar demona dzwoni po turze ≥ 60 s; po unfollow długa tura bez wpisu i dźwięku; follow z powrotem dzwoni", async (t) => {
  const { core, st, f } = await rig(t, { tickMs: 10 });
  assert.deepEqual(await core.setPin(`c:${B}`, { bell: true }), { id: `c:${B}`, sessionId: B, pinned: true, bell: true });
  assert.deepEqual((st.stored.dockFollow as { items: { key: string }[] }).items.map((x) => x.key), [`agent:${B}`], "follow po sessionId");
  assert.equal(st.stored.dockPins, undefined, "dockPins nie jest pisane");
  await sleep(30);
  assert.deepEqual(core.focusState().watched, [`c:${B}`], "śledzony = obserwowany (tarcza modułu)");
  // B kończy turę (≈ 62 s od promptu).
  f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "idle", state: "done" } : a));
  f.transcripts[B] = transcript({ mtime: NOW - 60_000, firstUser: "Build", lastAssistant: "Built.", turns: 2, lastEvent: "assistant-text" });
  f.now = NOW + 2_000;
  await sleep(40);
  assert.deepEqual(core.focusState().alarms.map((a) => [a.id, a.kind, a.quiet]), [[`c:${B}`, "done", false]]);
  assert.equal(st.sounds, 1);
  core.ackAlarm(`c:${B}`);
  // Unfollow (`pinned: false` decyduje): długa tura (≈ 3 min) → bez wpisu i bez dźwięku.
  await core.setPin(`c:${B}`, { pinned: false, bell: true });
  assert.deepEqual(core.focusState().watched, []);
  const turn = async (at: number) => {
    f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "busy", state: "working" } : a));
    f.transcripts[B] = transcript({ mtime: at, firstUser: "Build", lastTool: "Edit", lastUserAt: at - 500, turns: 3, lastEvent: "tool" });
    f.now = at;
    await sleep(40);
    f.claude = f.claude.map((a) => (a.sessionId === B ? { ...a, status: "idle", state: "done" } : a));
    f.transcripts[B] = transcript({ mtime: at + 180_000, firstUser: "Build", lastAssistant: "Built again.", turns: 3, lastEvent: "assistant-text" });
    f.now = at + 181_000;
    await sleep(40);
  };
  await turn(NOW + 6_000);
  assert.deepEqual(core.focusState().alarms, []);
  assert.equal(st.sounds, 1, "nieśledzony nie przerywa");
  // Kontrola: follow z powrotem → ta sama długa tura dzwoni.
  await core.setPin(`c:${B}`, { bell: true });
  await turn(NOW + 400_000);
  assert.deepEqual(core.focusState().alarms.map((a) => [a.kind, a.quiet]), [["done", false]]);
  assert.equal(st.sounds, 2);
});
