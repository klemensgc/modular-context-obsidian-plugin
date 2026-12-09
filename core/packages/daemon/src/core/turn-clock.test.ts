/** R3 C1 (S7): zegar tur (`TurnClock`) i reguła krótkiej tury w DockCore: krótka tura (np. po /effort) nie przerywa.
 *  /effort (tura 4 s) → `done` (kropka zostaje zielona) + `shortTurn`, bez alarmu `done`;
 *  tura 61 s → `done` + alarm; `needs` po krótkiej turze zostaje `needs`; nieznana długość → jak dotąd. */
import test from "node:test";
import assert from "node:assert/strict";
import { TurnClock } from "./turn-clock";
import { isShortTurn } from "./attention";
import type { DockAgent, DockGroup } from "./dock-server";
import { NOW, r3Rig, rowId, SID } from "../testing/r3-c1-rig";
import { transcript } from "../testing/fixtures";

function row(id: string, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: null, name: id, glyphSvg: "", group, kind: "interactive", detail: { kind: "doing", text: "" }, meta: "",
    certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}

test("isShortTurn: znana długość < próg; 0 = reguła wyłączona; null/NaN = nie krótka", () => {
  assert.equal(isShortTurn(4_000, 60_000), true);
  assert.equal(isShortTurn(59_999, 60_000), true);
  assert.equal(isShortTurn(60_000, 60_000), false);
  assert.equal(isShortTurn(null, 60_000), false);
  assert.equal(isShortTurn(undefined, 60_000), false);
  assert.equal(isShortTurn(Number.NaN, 60_000), false);
  assert.equal(isShortTurn(4_000, 0), false, "próg 0 = reguła wyłączona");
});

test("TurnClock: początek = zaobserwowane wejście w working (nie wiek starego promptu), koniec = pierwszy przegląd bez pracy", () => {
  const c = new TurnClock();
  let now = 1_000_000;
  c.observe([row("p:0:1", "done")], now);
  assert.equal(c.lastTurnMs("p:0:1"), null, "pierwszy przegląd zastaje spoczywającego — długość nieznana");
  // /effort: elapsedMs liczy od promptu sprzed 30 min, ale wejście w pracę widzimy dopiero teraz.
  now += 1_500;
  c.observe([row("p:0:1", "working", { elapsedMs: 30 * 60_000 })], now);
  assert.equal(c.workingSince("p:0:1"), now - 1_500, "dolna granica = ostatni przegląd bez pracy");
  assert.equal(c.lastTurnMs("p:0:1"), null, "na pracującym brak długości");
  now += 2_500;
  c.observe([row("p:0:1", "done")], now);
  assert.equal(c.lastTurnMs("p:0:1"), 4_000);
  assert.equal(c.lastTurnEndedAt("p:0:1"), now);
  // Kolejny przegląd w tej samej grupie nie zmienia długości.
  now += 10_000;
  c.observe([row("p:0:1", "idle")], now);
  assert.equal(c.lastTurnMs("p:0:1"), 4_000);
  // Świeży prompt między przeglądami: elapsedMs krótszy niż odstęp → liczy się elapsedMs.
  now += 120_000;
  c.observe([row("p:0:1", "working", { elapsedMs: 2_000 })], now);
  now += 59_000;
  c.observe([row("p:0:1", "working", { elapsedMs: 61_000 })], now);
  now += 1_000;
  c.observe([row("p:0:1", "done")], now);
  assert.equal(c.lastTurnMs("p:0:1"), 62_000);
  // Pierwsza obserwacja już w trakcie pracy (restart demona): now − elapsedMs.
  const d = new TurnClock();
  d.observe([row("c:x", "working", { elapsedMs: 80_000 })], 5_000_000);
  d.observe([row("c:x", "needs")], 5_001_500);
  assert.equal(d.lastTurnMs("c:x"), 81_500);
  // Zamknięte wiersze są pomijane.
  d.observe([row("c:y", "working", { closed: true })], 5_002_000);
  assert.equal(d.workingSince("c:y"), null);
});

// ── DockCore: reguła S7 w collect() ──────────────────────────────────────────────────────────────

test("S7 DockCore: /effort (tura 4 s) → done + shortTurn + turnMs, bez alarmu done i bez dźwięku (dzwonek włączony)", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  await r.core.setPin(rowId(1), { bell: true });
  assert.equal(r.row(1)?.group, "done", "pierwszy odczyt: długość nieznana → jak dziś");
  r.work(1, NOW + 1_000);
  assert.equal(r.row(1)?.group, "working");
  r.finish(1, NOW + 4_500);
  const a = r.row(1)!;
  assert.equal(a.group, "done", "krótka tura zostaje done (zielona kropka), tylko nie przerywa");
  assert.equal(a.shortTurn, true);
  assert.equal(a.turnMs, 4_500, "od promptu (500 ms przed pierwszym odczytem pracy) do końca");
  assert.deepEqual(r.core.focusState().alarms, []);
  assert.equal(r.sounds, 0);
  assert.equal(r.logs.filter(([e]) => e === "turn.short").length, 1, "turn.short raz na turę");
  r.rows();
  assert.equal(r.logs.filter(([e]) => e === "turn.short").length, 1);
});

test("S7 DockCore: tura 61 s → done + alarm (dzwonek); needs po krótkiej turze zostaje needs; próg 0 wyłącza regułę", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }]);
  await r.core.setPin(rowId(1), { bell: true });
  r.rows();
  r.work(1, NOW + 1_000);
  r.rows();
  r.finish(1, NOW + 61_500);
  const a = r.row(1)!;
  assert.equal(a.group, "done");
  assert.equal("shortTurn" in a, false);
  assert.equal(a.turnMs, 61_500);
  assert.deepEqual(r.core.focusState().alarms.map((x) => [x.id, x.kind, x.quiet]), [[rowId(1), "done", false]]);
  assert.equal(r.sounds, 1);
  // Krótka tura kończąca się pytaniem: needs bez zmian.
  r.work(2, NOW + 70_000);
  r.rows();
  r.finish(2, NOW + 73_000, { ask: true });
  const b = r.row(2)!;
  assert.equal(b.group, "needs", "needs po krótkiej turze zostaje needs");
  assert.equal("shortTurn" in b, false);
  // Próg 0 = reguła wyłączona.
  await r.core.setSettings({ attentionMinTurnMs: 0 });
  r.work(1, NOW + 80_000);
  r.rows();
  r.finish(1, NOW + 82_000);
  assert.equal(r.row(1)?.group, "done");
});

test("S7 DockCore: sesja z biegnącym albo świeżo zakończonym ważnym workflowem nie podlega regule (turą jest przebieg)", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  r.rows();
  r.work(1, NOW + 1_000);
  r.rows();
  // Przebieg 10 min zakończył się przed chwilą; tura podsumowania trwała 3 s.
  r.runs(1, [{ id: "wf_ab12cd34", name: "Fala", state: "done", outcome: "completed", startedAt: NOW - 600_000, updatedAt: NOW + 2_000,
    endedAt: NOW + 2_000, total: 4, done: 4, phases: [{ title: "A", total: 4, done: 4, running: 0 }], running: [] }]);
  r.finish(1, NOW + 4_000);
  r.setNow(NOW + 40_000);
  const a = r.row(1)!;
  assert.notEqual(a.group, "idle", "krótka tura podsumowania workflowu nie znika z done");
  assert.equal("shortTurn" in a, false);
});

test("S7 DockCore: nieznana długość (pierwszy odczyt po starcie, koniec bez zaobserwowanej pracy) → done jak dotąd, bez turnMs", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }, { n: 2, working: true }]);
  const rows = r.rows();
  const one = rows.find((x) => x.sessionId === SID(1))!;
  assert.equal(one.group, "done");
  assert.equal("turnMs" in one, false);
  // Sesja 2 pracowała przy pierwszym odczycie (elapsedMs ≈ 1,5 s od promptu) i kończy po 1 s → krótka (wiek promptu znany).
  r.finish(2, NOW + 1_000);
  assert.equal(r.row(2)?.group, "done");
  assert.equal(r.row(2)?.shortTurn, true);
});

// ── Pauza w środku tury i nieaktualny alarm `needs` ────────────────────

test("TurnClock: working → needs → working bez nowego promptu to ta sama tura (20 min + zgoda + 30 s = 20,5 min)", () => {
  const c = new TurnClock();
  const promptAt = 1_000_500;
  let now = 1_000_000;
  c.observe([row("p:0:1", "idle")], now);
  for (let i = 0; i <= 800; i++) { now += 1_500; c.observe([row("p:0:1", "working", { elapsedMs: now - promptAt })], now); }
  const since = c.workingSince("p:0:1");
  assert.equal(since, promptAt);
  now += 1_500; c.observe([row("p:0:1", "needs")], now);
  assert.equal(c.lastTurnMs("p:0:1"), now - promptAt, "odcinek do pytania o zgodę");
  now += 1_500; c.observe([row("p:0:1", "needs")], now);
  now += 1_500; c.observe([row("p:0:1", "working", { elapsedMs: now - promptAt })], now);
  assert.equal(c.workingSince("p:0:1"), promptAt, "zgoda bez nowego promptu przywraca początek tury");
  for (let i = 0; i < 20; i++) { now += 1_500; c.observe([row("p:0:1", "working", { elapsedMs: now - promptAt })], now); }
  now += 1_500; c.observe([row("p:0:1", "done")], now);
  assert.equal(c.lastTurnMs("p:0:1"), now - promptAt);
  assert.ok(c.lastTurnMs("p:0:1")! > 20 * 60_000);
  // Nieznany prompt po pauzie (elapsedMs null) też przywraca — nieznane = jak dotąd (długa tura).
  const d = new TurnClock();
  d.observe([row("c:x", "working", { elapsedMs: 300_000 })], 2_000_000);
  d.observe([row("c:x", "needs")], 2_001_500);
  d.observe([row("c:x", "working")], 2_010_000);
  d.observe([row("c:x", "done")], 2_020_000);
  assert.equal(d.lastTurnMs("c:x"), 320_000);
});

test("TurnClock: nowy prompt w czasie pauzy (odpowiedź wpisana jako wiadomość) zaczyna nową turę; needs → idle zapomina pauzę", () => {
  const c = new TurnClock();
  let now = 1_000_000;
  c.observe([row("p:0:1", "idle")], now);
  now += 1_500; c.observe([row("p:0:1", "working", { elapsedMs: 1_000 })], now);
  now += 120_000; c.observe([row("p:0:1", "working", { elapsedMs: 121_000 })], now);
  now += 1_500; c.observe([row("p:0:1", "needs")], now);
  now += 10_000; c.observe([row("p:0:1", "working", { elapsedMs: 500 })], now);
  assert.equal(c.workingSince("p:0:1"), now - 500, "prompt po ostatnim przeglądzie w pracy = nowa tura");
  now += 20_000; c.observe([row("p:0:1", "done")], now);
  assert.equal(c.lastTurnMs("p:0:1"), 20_500);
  // needs → idle → working: pauza zapomniana, wejście z idle jak dotąd (dolna granica = ostatni przegląd).
  const d = new TurnClock();
  d.observe([row("c:y", "working", { elapsedMs: 300_000 })], 3_000_000);
  d.observe([row("c:y", "needs")], 3_001_500);
  d.observe([row("c:y", "idle")], 3_003_000);
  d.observe([row("c:y", "working", { elapsedMs: 303_000 })], 3_004_500);
  assert.equal(d.workingSince("c:y"), 3_003_000);
});

test("S7 DockCore: 20 min pracy, zgoda w środku, koniec 30 s po zgodzie → done + alarm done (nie krótka tura)", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  await r.core.setPin(rowId(1), { bell: true });
  r.rows();
  const promptAt = NOW + 1_000;
  const set = (status: string, state: string, at: number, extra: Record<string, unknown> = {}) => {
    r.f.claude = r.f.claude.map((a) => (a.sessionId === SID(1) ? { ...a, status, state, waitingFor: null, ...extra } as typeof a : a));
    r.f.transcripts[SID(1)] = transcript({ mtime: at, firstUser: "Go", lastTool: "Edit a.ts", lastUserAt: promptAt, turns: 3, lastEvent: "tool" });
    r.f.now = at;
  };
  set("busy", "working", promptAt + 500); r.rows();
  for (let i = 1; i <= 20; i++) { set("busy", "working", promptAt + i * 60_000); r.rows(); }
  set("waiting", "blocked", promptAt + 20 * 60_000 + 1_000, { waitingFor: "permission" });
  assert.equal(r.row(1)?.group, "needs");
  assert.deepEqual(r.core.focusState().alarms.map((x) => [x.kind, x.quiet]), [["needs", false]]);
  set("busy", "working", promptAt + 20 * 60_000 + 5_000); r.rows();
  assert.deepEqual(r.core.focusState().alarms, [], "zgoda udzielona: alarm needs zdjęty");
  set("busy", "working", promptAt + 20 * 60_000 + 25_000); r.rows();
  r.finish(1, promptAt + 20 * 60_000 + 35_000);
  const a = r.row(1)!;
  assert.equal(a.group, "done");
  assert.equal("shortTurn" in a, false);
  assert.ok((a.turnMs ?? 0) > 20 * 60_000, `turnMs ${a.turnMs}`);
  const al = r.core.focusState().alarms;
  assert.deepEqual(al.map((x) => [x.id, x.kind, x.quiet]), [[rowId(1), "done", false]]);
  assert.ok(al[0].turnMs! > 20 * 60_000, "alarm liczy całą turę");
  assert.equal(r.sounds, 2, "dzwonek przy zgodzie i przy końcu");
});

test("S7 DockCore: pytanie, odpowiedź w terminalu, 20 s pracy → done + shortTurn i BEZ nieaktualnego alarmu needs", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  await r.core.setPin(rowId(1), { bell: true });
  r.rows();
  r.work(1, NOW + 1_000); r.rows();
  r.work(1, NOW + 120_000); r.rows();
  r.finish(1, NOW + 125_000, { ask: true });
  assert.equal(r.row(1)?.group, "needs");
  assert.deepEqual(r.core.focusState().alarms.map((x) => [x.kind, x.quiet]), [["needs", false]]);
  r.work(1, NOW + 140_000); r.rows();
  assert.deepEqual(r.core.focusState().alarms, [], "wyjście z needs zdejmuje alarm needs");
  r.finish(1, NOW + 160_000);
  const a = r.row(1)!;
  assert.equal(a.group, "done");
  assert.equal(a.shortTurn, true);
  assert.deepEqual(r.core.focusState().alarms, []);
});

test("Alarm superagenta (`raise`, kind needs) zostaje po wyjściu wiersza z needs — zdejmuje go tylko ack", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  await r.core.setPin(rowId(1), { bell: true });
  r.rows();
  r.work(1, NOW + 1_000); r.rows();
  r.work(1, NOW + 120_000); r.rows();
  r.finish(1, NOW + 125_000, { ask: true });
  r.rows();
  assert.equal(r.core.r3.raiseAlarm(rowId(1), "needs", "never-alone"), true);
  r.work(1, NOW + 140_000); r.rows();
  r.finish(1, NOW + 150_000);
  assert.equal(r.row(1)?.group, "done", "krótka tura po odpowiedzi (S7) zostaje done");
  assert.equal(r.row(1)?.shortTurn, true);
  const al = r.core.focusState().alarms;
  assert.deepEqual(al.map((x) => [x.kind, x.source ?? null]), [["needs", "superagent"]]);
  r.core.ackAlarm(rowId(1));
  assert.deepEqual(r.core.focusState().alarms, []);
});
