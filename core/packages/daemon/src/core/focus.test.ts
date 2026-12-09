/** Runda focus (WP-FOCUS F1): FocusController — obserwacja ≤ 5, alarm raz na wejście do stanu, zamykanie z karencją,
 *  cofnięcie, SIGTERM → SIGKILL tylko dla ponownie potwierdzonego procesu. Sygnały i dźwięk są atrapami. */
import test from "node:test";
import assert from "node:assert/strict";
import { FocusController, FocusError, WATCH_MAX, defaultAlarmPlayer, sanitizeWatched, type CloseTarget, type FocusDeps } from "./focus";
import { buildDockAgent } from "./dock-model";
import type { DockAgent, DockGroup } from "./dock-server";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;

function row(n: number, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  const a = buildDockAgent(1_800_000_000_000, { id: `c:${SID(n)}`, sid: SID(n), tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  return { ...a, group, ...over };
}

interface Rig {
  focus: FocusController;
  rows: DockAgent[];
  kills: [number, string][];
  sounds: number;
  saved: string[][];
  alive: Set<number>;
  logs: string[];
  soundOn: boolean;
}

function rig(over: Partial<FocusDeps> = {}): Rig {
  const r: Rig = { focus: null as unknown as FocusController, rows: [], kills: [], sounds: 0, saved: [], alive: new Set(), logs: [], soundOn: true };
  r.focus = new FocusController({
    now: () => 1_000,
    rows: () => r.rows,
    // Atrapa potwierdzenia: pid = 5000 + numer sesji; proces „żyje”, dopóki jest w r.alive.
    confirm: async (a) => {
      const n = Number(a.sessionId!.slice(-12));
      const pid = 5000 + n;
      return r.alive.has(pid) ? { id: a.id, sid: a.sessionId!, pid, startedAt: 100 } : null;
    },
    recheck: async (t) => r.alive.has(t.pid),
    kill: (pid, sig) => { r.kills.push([pid, sig]); if (sig === "SIGKILL") r.alive.delete(pid); },
    play: () => { r.sounds++; },
    soundOn: () => r.soundOn,
    saveWatched: async (ids) => { r.saved.push(ids); },
    log: (e) => { r.logs.push(e); },
    // Bez progu uwagi (zachowanie sprzed UX1 P4); próg sprawdza osobny test.
    minTurnMs: () => 0,
    graceMs: 40,
    killAfterMs: 40,
    ...over,
  });
  return r;
}

test("watch: do 5 obserwowanych, szósty → 409 limit; nieznany wiersz → 404; zapis przy każdej zmianie; off idempotentne", async () => {
  const r = rig();
  r.rows = [1, 2, 3, 4, 5, 6].map((n) => row(n, "working"));
  for (let n = 1; n <= WATCH_MAX; n++) await r.focus.watch(`c:${SID(n)}`, true);
  assert.equal(r.focus.watched().length, 5);
  await assert.rejects(r.focus.watch(`c:${SID(6)}`, true), (e: unknown) => e instanceof FocusError && e.status === 409 && e.body.error === "limit");
  // Ponowne włączenie obserwowanego nie liczy się do limitu.
  assert.deepEqual(await r.focus.watch(`c:${SID(1)}`, true), r.focus.watched());
  const fresh = rig();
  await assert.rejects(fresh.focus.watch(`c:${SID(9)}`, true), (e: unknown) => e instanceof FocusError && e.status === 404 && e.body.error === "unknown");
  fresh.rows = [row(9, "done", { closed: true })];
  await assert.rejects(fresh.focus.watch(`c:${SID(9)}`, true), (e: unknown) => e instanceof FocusError && e.status === 404, "zamknięty wiersz nie jest do obserwacji");
  assert.equal(r.saved.length, 5);
  await r.focus.watch(`c:${SID(2)}`, false);
  assert.equal(r.focus.watched().includes(`c:${SID(2)}`), false);
  assert.equal(r.saved.length, 6);
  await r.focus.watch(`c:${SID(2)}`, false);
  assert.equal(r.saved.length, 6, "wyłączenie nieobserwowanego niczego nie zapisuje");
  await r.focus.watch(`c:${SID(6)}`, true);
  assert.equal(r.focus.watched().length, 5);
});

test("alarm: wejście obserwowanego do done albo needs → jeden wpis i jeden dźwięk; ten sam stan nie dzwoni drugi raz", async () => {
  const r = rig();
  r.rows = [row(1, "working"), row(2, "working")];
  await r.focus.watch(`c:${SID(1)}`, true);
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms, []);
  r.rows = [row(1, "done"), row(2, "done")];
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms, [{ id: `c:${SID(1)}`, kind: "done", at: 1_000, turnMs: 0, quiet: false }], "nieobserwowany 2 nie dzwoni");
  assert.equal(r.sounds, 1);
  for (let i = 0; i < 5; i++) r.focus.observe(r.rows);
  assert.equal(r.sounds, 1, "raz na stan");
  r.focus.ack(`c:${SID(1)}`);
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms, [], "potwierdzony alarm nie wraca w tym samym stanie");
  // Nowa tura: working → needs dzwoni jako pytanie.
  r.rows = [row(1, "working")];
  r.focus.observe(r.rows);
  r.rows = [row(1, "needs")];
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms.map((a) => a.kind), ["needs"]);
  assert.equal(r.sounds, 2);
  // done → idle → done: każde wejście do done to nowy alarm (nadpisuje stary wpis tego id).
  r.rows = [row(1, "done")];
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms.map((a) => a.kind), ["done"]);
  assert.equal(r.sounds, 3);
});

test("alarm: punkt odniesienia — obserwacja włączona na skończonym i pierwsza obserwacja po starcie nie dzwonią", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "needs")];
  await r.focus.watch(`c:${SID(1)}`, true);
  r.focus.observe(r.rows);
  assert.deepEqual(r.focus.state().alarms, []);
  // Restart: lista z ustawień bez punktów odniesienia.
  const r2 = rig();
  r2.focus.load([`c:${SID(1)}`, `c:${SID(2)}`, "zła", `c:${SID(1)}`]);
  assert.deepEqual(r2.focus.watched(), [`c:${SID(1)}`, `c:${SID(2)}`]);
  r2.focus.observe(r.rows);
  assert.equal(r2.sounds, 0);
  assert.deepEqual(r2.focus.state().alarms, []);
});

test("alarm: dwa naraz = jeden dźwięk; alarmSound=false i play=null wyciszają, wpis zostaje; wyłączenie obserwacji zdejmuje alarm", async () => {
  const r = rig();
  r.rows = [row(1, "working"), row(2, "working")];
  await r.focus.watch(`c:${SID(1)}`, true);
  await r.focus.watch(`c:${SID(2)}`, true);
  r.rows = [row(1, "done"), row(2, "needs")];
  r.focus.observe(r.rows);
  assert.equal(r.focus.state().alarms.length, 2);
  assert.equal(r.sounds, 1);
  r.soundOn = false;
  // Sesja 2 nadal czeka (needs); wyjście z needs zdjęłoby jej alarm (runda poprawek C1, osobny test w turn-clock.test.ts).
  r.rows = [row(1, "working"), row(2, "needs")];
  r.focus.observe(r.rows);
  r.rows = [row(1, "done"), row(2, "needs")];
  r.focus.observe(r.rows);
  assert.equal(r.sounds, 1, "alarmSound=false");
  await r.focus.watch(`c:${SID(1)}`, false);
  assert.deepEqual(r.focus.state().alarms.map((a) => a.id), [`c:${SID(2)}`]);
  // Wyjście z needs (odpowiedź w terminalu) zdejmuje nieaktualny alarm needs.
  r.focus.observe([row(2, "working")]);
  assert.deepEqual(r.focus.state().alarms, []);
  const silent = rig({ play: null });
  silent.rows = [row(1, "working")];
  await silent.focus.watch(`c:${SID(1)}`, true);
  silent.focus.observe([row(1, "done")]);
  assert.equal(silent.focus.state().alarms.length, 1);
});

test("close: nieznany / bez sesji / bez potwierdzonego PID → 404 no-process; pracujący bez confirm → 409 needs-confirm; nic nie zaplanowane", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "working"), row(3, "idle", { sessionId: null })];
  r.alive.add(5001).add(5002);
  await assert.rejects(r.focus.close([`c:${SID(1)}`, `c:${SID(7)}`]), (e: unknown) => e instanceof FocusError && e.status === 404 && JSON.stringify(e.body) === JSON.stringify({ error: "no-process", ids: [`c:${SID(7)}`] }));
  await assert.rejects(r.focus.close([`c:${SID(3)}`]), (e: unknown) => e instanceof FocusError && e.status === 404);
  await assert.rejects(r.focus.close([`c:${SID(1)}`, `c:${SID(2)}`]), (e: unknown) => e instanceof FocusError && e.status === 409 && JSON.stringify(e.body) === JSON.stringify({ error: "needs-confirm", ids: [`c:${SID(2)}`] }));
  r.alive.delete(5001);
  await assert.rejects(r.focus.close([`c:${SID(1)}`]), (e: unknown) => e instanceof FocusError && e.status === 404 && e.body.error === "no-process");
  assert.deepEqual(r.focus.state().closing, []);
  await sleep(100);
  assert.deepEqual(r.kills, []);
});

test("close: karencja 5 s (tu 40 ms) → SIGTERM; po kolejnej chwili bez wyjścia SIGKILL; zamknięty przestaje być obserwowany", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "working")];
  r.alive.add(5001).add(5002);
  await r.focus.watch(`c:${SID(1)}`, true);
  const { closing } = await r.focus.close([`c:${SID(1)}`, `c:${SID(2)}`], { confirm: true });
  assert.ok(closing);
  assert.deepEqual(closing.ids, [`c:${SID(1)}`, `c:${SID(2)}`]);
  assert.equal(closing.at, 1_000 + 40, "at = chwila wykonania (koniec karencji)");
  assert.deepEqual(r.focus.state().closing, [closing]);
  assert.deepEqual(r.kills, [], "nic przed końcem karencji");
  await sleep(60);
  assert.deepEqual(r.kills, [[5001, "SIGTERM"], [5002, "SIGTERM"]]);
  assert.deepEqual(r.focus.state().closing, [], "po wykonaniu cofnięcie jest za późno");
  assert.equal(r.focus.undo(closing.closeId), false);
  assert.deepEqual(r.focus.watched(), []);
  // 5001 wychodzi po SIGTERM, 5002 nie → SIGKILL tylko dla 5002.
  r.alive.delete(5001);
  await sleep(70);
  assert.deepEqual(r.kills, [[5001, "SIGTERM"], [5002, "SIGTERM"], [5002, "SIGKILL"]]);
  assert.ok(r.logs.includes("focus.close.scheduled") && r.logs.includes("focus.close.term") && r.logs.includes("focus.close.kill"));
});

test("close/undo: w oknie karencji anuluje (żadnego sygnału); drugi undo i nieznany uchwyt = za późno", async () => {
  const r = rig();
  r.rows = [row(1, "done")];
  r.alive.add(5001);
  const { closing } = await r.focus.close([`c:${SID(1)}`]);
  assert.ok(closing);
  assert.equal(r.focus.undo(closing.closeId), true);
  assert.equal(r.focus.undo(closing.closeId), false);
  assert.equal(r.focus.undo("00000000-0000-4000-8000-000000000000"), false);
  await sleep(100);
  assert.deepEqual(r.kills, []);
  assert.deepEqual(r.focus.state().closing, []);
});

test("close: proces podmieniony w karencji (recheck = false) nie dostaje sygnału; wiersz już w zamknięciu → 404", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "done")];
  r.alive.add(5001).add(5002);
  await r.focus.close([`c:${SID(1)}`]);
  await assert.rejects(r.focus.close([`c:${SID(1)}`]), (e: unknown) => e instanceof FocusError && e.status === 404);
  r.alive.delete(5001);
  await sleep(70);
  assert.deepEqual(r.kills, []);
  assert.ok(r.logs.includes("focus.close.skip"));
});

test("close bez confirm: agent, który w karencji zaczął pracować albo pyta, nie dostaje sygnału; z confirm i pracujący od początku — dostaje", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "done"), row(3, "done"), row(4, "working")];
  r.alive.add(5001).add(5002).add(5003).add(5004);
  await r.focus.close([`c:${SID(1)}`, `c:${SID(2)}`, `c:${SID(3)}`]);
  await r.focus.close([`c:${SID(4)}`], { confirm: true });
  r.rows = [row(1, "working"), row(2, "needs"), row(3, "done"), row(4, "working")];
  await sleep(70);
  const termed = r.kills.filter(([, s]) => s === "SIGTERM").map(([p]) => p).sort();
  assert.deepEqual(termed, [5003, 5004]);
  assert.ok(r.logs.includes("focus.close.skip"));
  r.focus.stop();
});

test("close partial (komendant): pracujący i bez PID pominięci z powodem, reszta zaplanowana; nic do zamknięcia → closing null", async () => {
  const r = rig();
  r.rows = [row(1, "done"), row(2, "working"), row(3, "done")];
  r.alive.add(5001).add(5002);
  const out = await r.focus.close([`c:${SID(1)}`, `c:${SID(2)}`, `c:${SID(3)}`, `c:${SID(8)}`], { partial: true });
  assert.deepEqual(out.closing?.ids, [`c:${SID(1)}`]);
  assert.deepEqual(out.skipped.sort((a, b) => a.id.localeCompare(b.id)), [
    { id: `c:${SID(2)}`, error: "needs-confirm" }, { id: `c:${SID(3)}`, error: "no-process" }, { id: `c:${SID(8)}`, error: "no-process" },
  ]);
  const none = await r.focus.close([`c:${SID(2)}`], { partial: true });
  assert.equal(none.closing, null);
  r.focus.undo(out.closing!.closeId);
});

test("stop: zaplanowane zamknięcia i SIGKILL przepadają; potwierdzenie z pidem demona albo ≤ 1 odrzucone", async () => {
  const r = rig();
  r.rows = [row(1, "done")];
  r.alive.add(5001);
  await r.focus.close([`c:${SID(1)}`]);
  r.focus.stop();
  await sleep(100);
  assert.deepEqual(r.kills, []);
  for (const pid of [process.pid, 1, 0]) {
    const bad = rig({ confirm: async (a): Promise<CloseTarget> => ({ id: a.id, sid: a.sessionId!, pid, startedAt: null }) });
    bad.rows = [row(1, "done")];
    await assert.rejects(bad.focus.close([`c:${SID(1)}`]), (e: unknown) => e instanceof FocusError && e.status === 404, String(pid));
  }
});

test("sanitizeWatched i domyślny odtwarzacz: pod node --test nigdy nie gra", () => {
  assert.deepEqual(sanitizeWatched(null), []);
  assert.deepEqual(sanitizeWatched(["p:0:1", "p:0:1", 3, "x", "c:aaaaaaaa-1", "p:0:2", "p:0:3", "p:0:4", "p:0:5", "p:0:6"]), ["p:0:1", "c:aaaaaaaa-1", "p:0:2", "p:0:3", "p:0:4"]);
  assert.ok(process.env.NODE_TEST_CONTEXT, "test uruchomiony przez node --test");
  assert.equal(defaultAlarmPlayer(), null);
});

test("próg uwagi (UX1 P4 + R3 S7): tura 20 s → bez wpisu done i bez dźwięku; tura 90 s → dźwięk; przejście bez zaobserwowanej pracy = cicho", async () => {
  let now = 1_000_000;
  const r = rig({ now: () => now, minTurnMs: undefined });
  r.rows = [row(1, "idle")];
  await r.focus.watch(`c:${SID(1)}`, true);
  // Krótka tura: /effort albo szybka odpowiedź — 20 s pracy (elapsedMs liczy demon od promptu).
  now += 5_000;
  r.focus.observe([row(1, "working", { elapsedMs: 5_000 })]);
  now += 15_000;
  r.focus.observe([row(1, "done")]);
  // R3 S7: krótka tura nie daje wpisu `done` w ogóle (dotąd cichy wpis).
  assert.deepEqual(r.focus.state().alarms, []);
  assert.equal(r.sounds, 0, "krótka tura nie dzwoni");
  // Długa tura: 90 s — pierwsza obserwacja pracy już w trakcie (elapsedMs 30 s).
  now += 60_000;
  r.focus.observe([row(1, "working", { elapsedMs: 30_000 })]);
  now += 60_000;
  r.focus.observe([row(1, "needs")]);
  const [a] = r.focus.state().alarms;
  assert.deepEqual([a.kind, a.turnMs, a.quiet], ["needs", 90_000, false]);
  assert.equal(r.sounds, 1, "tura ≥ 60 s dzwoni");
  // needs → done bez zaobserwowanej pracy: długość nieznana → cicho.
  now += 1_000;
  r.focus.observe([row(1, "done")]);
  const [b] = r.focus.state().alarms;
  assert.deepEqual([b.kind, b.turnMs, b.quiet], ["done", null, true]);
  assert.equal(r.sounds, 1);
  // Próg z ustawienia czytany przy każdym alarmie (0 = każda tura).
  const r0 = rig({ now: () => now, minTurnMs: () => 0 });
  r0.rows = [row(2, "working")];
  await r0.focus.watch(`c:${SID(2)}`, true);
  r0.focus.observe([row(2, "done")]);
  assert.equal(r0.sounds, 1);
});

test("próg uwagi (UX1 P4, poprawka): krótka praca bez nowego promptu (/effort, task-notification) nie dziedziczy wieku starego promptu", async () => {
  let now = 2_000_000;
  const r = rig({ now: () => now, minTurnMs: undefined });
  r.rows = [row(1, "done")];
  await r.focus.watch(`c:${SID(1)}`, true);
  // Ostatni prawdziwy prompt 30 min temu: /effort nie przesuwa lastUserAt, więc elapsedMs = 30 min.
  now += 1_500;
  r.focus.observe([row(1, "working", { elapsedMs: 30 * 60_000 })]);
  now += 3_000;
  r.focus.observe([row(1, "working", { elapsedMs: 30 * 60_000 + 3_000 })]);
  now += 1_500;
  r.focus.observe([row(1, "done")]);
  // R3 S7: chwila pracy po /effort to krótka tura → bez wpisu `done` (dotąd cichy wpis).
  assert.deepEqual(r.focus.state().alarms, [], "chwila pracy po /effort nie daje alarmu");
  assert.equal(r.sounds, 0, "bez dźwięku");
  // Ta sama chwila pracy kończąca się pytaniem: `needs` zostaje (cichy), z długością liczoną od wejścia do pracy.
  now += 1_500;
  r.focus.observe([row(1, "working", { elapsedMs: 30 * 60_000 + 6_000 })]);
  now += 4_000;
  r.focus.observe([row(1, "needs")]);
  const [a] = r.focus.state().alarms;
  assert.equal(a.quiet, true, "chwila pracy po /effort jest cicha");
  assert.ok(a.turnMs !== null && a.turnMs <= 6_000, `turnMs liczony od zaobserwowanego wejścia do pracy (${a.turnMs})`);
  // To samo z długą pracą po wybudzeniu bez promptu: ≥ 60 s od wejścia do working → dzwoni.
  r.focus.ack(`c:${SID(1)}`);
  now += 10_000;
  r.focus.observe([row(1, "working", { elapsedMs: 40 * 60_000 })]);
  now += 70_000;
  r.focus.observe([row(1, "working", { elapsedMs: 40 * 60_000 + 70_000 })]);
  now += 1_500;
  r.focus.observe([row(1, "done")]);
  const [b] = r.focus.state().alarms;
  assert.deepEqual([b.quiet, b.turnMs !== null && b.turnMs >= 60_000 && b.turnMs <= 90_000], [false, true]);
  assert.equal(r.sounds, 1, "długa praca dzwoni");
  // Świeży prompt w środku przerwy między przeglądami: elapsedMs krótszy niż odstęp → liczy się elapsedMs.
  r.focus.ack(`c:${SID(1)}`);
  now += 120_000;
  r.focus.observe([row(1, "working", { elapsedMs: 2_000 })]);
  now += 10_000;
  r.focus.observe([row(1, "needs")]);
  assert.equal(r.focus.state().alarms[0].turnMs, 12_000);
  // Bez wcześniejszej obserwacji (włączenie obserwacji w trakcie pracy, restart) zostaje elapsedMs.
  const r2 = rig({ now: () => now, minTurnMs: undefined });
  r2.rows = [row(2, "working", { elapsedMs: 80_000 })];
  await r2.focus.watch(`c:${SID(2)}`, true);
  now += 1_500;
  r2.focus.observe([row(2, "done")]);
  assert.deepEqual([r2.focus.state().alarms[0].turnMs, r2.focus.state().alarms[0].quiet], [81_500, false]);
});

test("krótka tura samego polecenia w tle (bez prawdziwego promptu, licznik z poprzedniego Stopu) nie zdejmuje alarmu `done` długiej tury; /effort bez licznika zdejmuje jak dotąd", async () => {
  let now = 3_000_000;
  let background = false;
  const r = rig({ now: () => now, minTurnMs: undefined, background: () => background });
  r.rows = [row(1, "idle")];
  await r.focus.watch(`c:${SID(1)}`, true);
  // Długa tura: 10 min od promptu, Stop z poleceniem w tle → alarm `done`.
  now += 1_000;
  r.focus.observe([row(1, "working", { elapsedMs: 1_000 })]);
  now += 10 * 60_000;
  background = true;
  r.focus.observe([row(1, "done")]);
  assert.deepEqual(r.focus.state().alarms.map((a) => a.kind), ["done"]);
  // Polecenie się kończy: tura <task-notification> (prompt sprzed 10 min, ~2 s pracy), jej Stop kasuje licznik.
  now += 20_000;
  r.focus.observe([row(1, "working", { elapsedMs: 10 * 60_000 + 21_000 })]);
  now += 2_000;
  background = false;
  r.focus.observe([row(1, "done")]);
  assert.deepEqual(r.focus.state().alarms.map((a) => [a.kind, a.turnMs]), [["done", 10 * 60_000 + 1_000]], "alarm i kropka modułu zostają");
  // /effort bez licznika poleceń w tle: krótka tura bez prawdziwego promptu zdejmuje alarm (reguła krótkiej tury).
  now += 5_000;
  r.focus.observe([row(1, "working", { elapsedMs: 10 * 60_000 + 30_000 })]);
  now += 2_000;
  r.focus.observe([row(1, "done")]);
  assert.deepEqual(r.focus.state().alarms, []);
});
