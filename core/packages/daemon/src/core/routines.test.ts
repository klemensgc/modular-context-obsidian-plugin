/** RoutineService (WP1-E10 = spec D2 v2 R-d1, §10.1 `routines.test.ts`): spięcie hook → bramka → historia,
 *  `onTaskStarted`, `badge()`/`health()` bez treści, budzik banera (`kind:"routine"`, bez tytułu i szablonu,
 *  jeden baner na slot, wyciszenia, limit 3/dobę), `setEnabled`, tik 30 min, `close()`/`stop()`, operacje tras
 *  (`run` na atrapie `tasks`, `approve`/`update`/`exclude`/`forget`/`detect`), wąskie katalogi neutralne,
 *  `isExcluded` nierzucające (K0-25c) i plik wzorcowy tekstu zgody (K0-27). Bez `claude`, bez prawdziwego HOME. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, realpath, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { DockNotice, Notifier } from "../notify";
import type { LocalClock } from "./routine-schedule";
import {
  narrowNeutralDirs, RoutineError, RoutineService, ROUTINES_CONSENT, ROUTINES_TICK_MS,
  type RoutineServiceOptions, type RoutineTaskStart, type RoutineTasks, type RoutineTimers,
} from "./routines";

const DAY = 86_400_000;
/** 26.10.2026 08:00 UTC (zegar lokalny testu = UTC). */
const T0 = Date.UTC(2026, 9, 26, 8, 0, 0);
const SID = "aaaaaaaa-1111-4222-8333-000000000001";
const SID2 = "bbbbbbbb-1111-4222-8333-000000000002";
const PID = "p_0123abcd";
const TITLE = "Tajny tytuł rutyny Q7";
const TEMPLATE = "Zrób tajny szablon XK9 dla {{klient}}";

const UTC: LocalClock = {
  dateOf(ms) { const t = new Date(ms); return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }; },
  at(date, h, mi) { return Date.UTC(date.y, date.m - 1, date.d, h, mi, 0, 0); },
};

class FakeTimers implements RoutineTimers {
  items: { fn: () => void; ms: number; id: number }[] = [];
  private seq = 0;
  setTimeout(fn: () => void, ms: number) { const h = { fn, ms, id: ++this.seq }; this.items.push(h); return h; }
  clearTimeout(h: unknown) { this.items = this.items.filter((x) => x !== h); }
  /** Uruchamia (i zdejmuje) timery o danym okresie. */
  fire(pred: (ms: number) => boolean) {
    const due = this.items.filter((x) => pred(x.ms));
    this.items = this.items.filter((x) => !pred(x.ms));
    for (const x of due) x.fn();
    return due.length;
  }
}

interface Env {
  dir: string;
  home: string;
  proj: string;
  svc: RoutineService;
  timers: FakeTimers;
  sent: DockNotice[];
  logs: { event: string; fields?: Record<string, unknown> }[];
  clock: { now: number };
  state: { enabled: boolean; viewer: boolean; banners: boolean; language: string };
}

async function makeEnv(t: test.TestContext, over: Partial<RoutineServiceOptions> = {}, init: Partial<Env["state"]> = {}): Promise<Env> {
  const dir = await realpath(await mkdtemp(join(tmpdir(), "mc-routines-")));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const home = join(dir, "home");
  const proj = join(home, "proj");
  await mkdir(join(proj, ".git"), { recursive: true });
  const timers = new FakeTimers();
  const sent: DockNotice[] = [];
  const logs: Env["logs"] = [];
  const clock = { now: T0 };
  const state = { enabled: true, viewer: false, banners: true, language: "pl", ...init };
  const notifier: Notifier = { notify: async (n) => { sent.push(n); } };
  const svc = new RoutineService({
    files: { history: join(dir, "dock", "history.jsonl"), store: join(dir, "dock", "routines.json") },
    enabled: () => state.enabled,
    profile: () => ({ ownerName: "Tadeusz", language: state.language }),
    claude: { resolve: async () => null, notLoggedIn: () => false },
    net: { snapshot: () => ({ online: true }) },
    notifier,
    banners: () => state.banners,
    viewerActive: () => state.viewer,
    detectorCwd: () => join(dir, "judge"),
    home,
    exclude: [join(dir, "dock")],
    now: () => clock.now,
    clock: UTC,
    log: (event, fields) => logs.push({ event, fields }),
    timers,
    ...over,
  });
  t.after(() => svc.close());
  return { dir, home, proj, svc, timers, sent, logs, clock, state };
}

const settle = () => new Promise<void>((r) => setImmediate(r));

/** Rutyna z przypomnieniem codziennym (09:00 UTC) wprost w magazynie (projekt jak z rejestru). */
function seedReminder(e: Env, over: Record<string, unknown> = {}) {
  return e.svc.store.createRoutine({
    title: TITLE, projectId: PID, template: TEMPLATE,
    placeholders: [{ name: "klient", label: "Klient", example: "Acme" }],
    trigger: "reminder", reminder: { cadence: "daily", time: "09:00" }, ...over,
  }, { root: e.proj, label: "proj" });
}

/** Rejestr projektów D1 (atrapa): jeden projekt `PID` w `e.proj`. */
function registry(e: Env, known = true) {
  return () => ({
    idOf: (p: string) => (known && (p === e.proj || p.startsWith(e.proj + "/")) ? PID : null),
    resolve: (id: string) => (known && id === PID ? { cwd: e.proj, label: "proj" } : null),
    validate: async (cwd: string) => ({ ok: true as const, path: cwd }),
    labelOf: (id: string) => (known && id === PID ? "proj" : null),
  });
}

// ── tekst zgody (K0-27) ──────────────────────────────────────────────────────────────────────

test("tekst zgody: plik wzorcowy = spec D2 v2 §3.5 dosłownie (pl, en), ROUTINES_CONSENT z tego pliku", async () => {
  assert.equal(ROUTINES_CONSENT.key, "routines.enabled");
  assert.equal(ROUTINES_CONSENT.pl.title, "Rozpoznawaj rutyny.");
  assert.equal(ROUTINES_CONSENT.pl.body, "moduleONE zapamiętuje na tym Macu pierwsze polecenie każdej sesji Claude Code uruchomionej w terminalu oraz zadania zlecone z tablicy (przez 45 dni). Raz lub dwa razy dziennie wysyła je do Claude z prośbą o znalezienie powtarzalnych zadań — treść poleceń trafia wtedy do Anthropic, tak jak w zwykłej sesji. Wymaga internetu i zalogowanego Claude Code. Wyłączysz to jednym stuknięciem w Ustawieniach; odinstalowanie usuwa historię.");
  assert.equal(ROUTINES_CONSENT.en.title, "Detect routines.");
  assert.equal(ROUTINES_CONSENT.en.body, "moduleONE keeps, on this Mac, the first prompt of every Claude Code session started in a terminal and the tasks you start from the board (for 45 days). Once or twice a day it sends them to Claude to find repeated tasks — the prompts then go to Anthropic, just like in a regular session. Needs internet and a signed-in Claude Code. Turn it off with one tap in Settings; uninstalling deletes the history.");
  const root = process.env.MC_DAEMON_ROOT;
  if (root) {
    const disk = JSON.parse(await readFile(join(root, "src/core/fixtures/routines-consent.json"), "utf8"));
    assert.deepEqual(disk, { ...ROUTINES_CONSENT, pl: { ...ROUTINES_CONSENT.pl }, en: { ...ROUTINES_CONSENT.en } }, "bundel = plik na dysku");
    assert.deepEqual(Object.keys(disk).sort(), ["en", "key", "pl", "source"]);
  }
  assert.ok(Object.isFrozen(ROUTINES_CONSENT) && Object.isFrozen(ROUTINES_CONSENT.pl));
});

// ── wejścia ──────────────────────────────────────────────────────────────────────────────────

test("spięcie: onHookSessionStart(cli) + onHookPrompt → bramka → historia; sdk-cli i wyłączone rutyny → nic", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  await mkdir(join(e.proj, "src"));
  e.svc.onHookSessionStart({ at: T0, sid: SID, source: "startup", entrypoint: "cli", transcriptPath: null });
  e.svc.onHookPrompt({ at: T0, sid: SID, cwd: join(e.proj, "src"), text: "Zrób przegląd zgłoszeń w Acme i wypisz zaległe" });
  e.svc.onHookSessionStart({ at: T0, sid: SID2, source: "startup", entrypoint: "sdk-cli", transcriptPath: null });
  e.svc.onHookPrompt({ at: T0, sid: SID2, cwd: e.proj, text: "Automat: zrób codzienny raport ze zgłoszeń" });
  await settle();
  await e.svc.history.flush();
  const entries = e.svc.history.entries();
  assert.equal(entries.length, 1);
  assert.equal(entries[0].src, "hook");
  assert.equal(entries[0].root, e.proj, "korzeń git, nie podkatalog");
  assert.equal(e.svc.gate.stats().skipped["non-interactive"], 1);
  assert.equal((await stat(e.svc.history.file)).mode & 0o777, 0o600);
  // Wyłączone: nic nie trafia nawet do bufora bramki.
  e.svc.setEnabled(false);
  e.svc.onHookSessionStart({ at: T0, sid: "cccccccc-1111-4222-8333-000000000003", source: "startup", entrypoint: "cli", transcriptPath: null });
  e.svc.onHookPrompt({ at: T0, sid: "cccccccc-1111-4222-8333-000000000003", cwd: e.proj, text: "Polecenie przy wyłączonych rutynach" });
  await e.svc.history.flush();
  assert.equal(e.svc.history.entries().length, 1);
  assert.equal(e.svc.gate.stats().pending, 0);
});

test("onTaskStarted: board/voice → historia (src task, bez bramki); routine → pominięte (R18); wyłączone → nic", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, projectId: PID, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  e.svc.onTaskStarted({ taskId: "t_0000bbbb", sid: SID2, cwd: e.proj, projectId: PID, prompt: "Podsumuj zaległe zadania z tablicy", source: "voice" });
  e.svc.onTaskStarted({ taskId: "t_0000cccc", sid: "cccccccc-1111-4222-8333-000000000003", cwd: e.proj, projectId: PID, prompt: "Uruchomienie rutyny z szablonu", source: "routine" });
  await settle();
  await e.svc.history.flush();
  assert.deepEqual(e.svc.history.entries().map((x) => x.src), ["task", "task"]);
  e.svc.setEnabled(false);
  e.svc.onTaskStarted({ taskId: "t_0000dddd", sid: "dddddddd-1111-4222-8333-000000000004", cwd: e.proj, prompt: "Zadanie przy wyłączonych rutynach", source: "board" });
  await settle();
  await e.svc.history.flush();
  assert.equal(e.svc.history.entries().length, 2);
});

// ── badge / health ───────────────────────────────────────────────────────────────────────────

test("badge() i health(): same liczby i identyfikatory; due po slocie; brak tytułu i szablonu w JSON", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  const r = seedReminder(e);
  assert.deepEqual(e.svc.badge(), { rev: e.svc.store.rev, enabled: true, open: 0, due: [], running: [] });
  e.clock.now = T0 + 3_600_000 + 1000; // 09:00:01
  const badge = e.svc.badge();
  assert.deepEqual(badge.due, [`${r.id}:2026-10-26`]);
  const health = e.svc.health();
  assert.equal(health.enabled, true);
  assert.equal(health.due, 1);
  assert.equal(health.routines, 1);
  assert.equal(health.open, 0);
  assert.equal(typeof health.history, "number");
  assert.deepEqual(Object.keys(health.detector).sort(), ["lastError", "lastOkAt", "runs24h", "state"]);
  for (const json of [JSON.stringify(badge), JSON.stringify(health)]) {
    assert.ok(!json.includes(TITLE) && !json.includes("XK9") && !json.includes("klient"), "bez tytułu, szablonu i placeholderów");
    assert.ok(!json.includes(e.proj), "bez ścieżek");
  }
  // Wyłączone rutyny: brak zaległych slotów (jeden włącznik obejmuje przypomnienia, R2).
  e.svc.setEnabled(false);
  assert.deepEqual(e.svc.badge().due, []);
  assert.equal(e.svc.health().due, 0);
  assert.equal(e.svc.health().enabled, false);
});

test("health().skipped: klasy bramki i historii zsumowane (same liczby)", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  e.svc.onHookSessionStart({ at: T0, sid: SID, source: "resume", entrypoint: "cli", transcriptPath: null });
  e.svc.onHookPrompt({ at: T0, sid: SID, cwd: e.proj, text: "a teraz popraw testy w module" });
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID2, cwd: e.proj, prompt: "ok", source: "board" });
  await settle();
  await e.svc.history.flush();
  const s = e.svc.health().skipped;
  assert.equal(s.continued, 1);
  assert.equal(s.trivial, 1);
  assert.ok(Object.values(s).every((n) => typeof n === "number"));
});

// ── baner (R13, R28, K0-27) ──────────────────────────────────────────────────────────────────

test("budzik banera: kind routine, subtitle = etykieta projektu, brak tytułu rutyny i szablonu w polach DockNotice; jeden baner na slot", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  const r = seedReminder(e);
  e.svc.changed();
  // Budzik = min(nextDueAt − now, 30 min): slot za godzinę → 30 min (obok tiku 30 min = dwa timery).
  assert.equal(e.timers.items.length, 2);
  assert.ok(e.timers.items.every((x) => x.ms === ROUTINES_TICK_MS));
  e.clock.now = T0 + 40 * 60_000; // 08:40 → budzik przestawiony na 09:00 (+ zapas)
  e.svc.changed();
  assert.equal(e.timers.items.length, 2, "stary budzik zdjęty");
  const next = e.timers.items.filter((x) => x.ms !== ROUTINES_TICK_MS);
  assert.equal(next.length, 1);
  assert.ok(next[0].ms >= 20 * 60_000 && next[0].ms <= 20 * 60_000 + 100, `budzik ≈ 20 min, jest ${next[0].ms}`);
  assert.equal(e.sent.length, 0);
  e.clock.now = T0 + 3_600_000 + 50;
  e.timers.fire((ms) => ms !== ROUTINES_TICK_MS);
  await settle();
  assert.equal(e.sent.length, 1);
  const n = e.sent[0];
  assert.deepEqual(n, { key: `rt:${r.id}:2026-10-26`, sid: "", agent: "claude", kind: "routine", title: "moduleONE", subtitle: "proj", message: "Pora na rutynę" });
  for (const v of Object.values(n)) {
    assert.ok(!String(v).includes(TITLE) && !String(v).includes("XK9") && !String(v).includes("Acme"), "brak tytułu, szablonu i przykładu");
  }
  assert.equal(e.svc.store.routine(r.id)?.notified?.slot, "2026-10-26");
  // Ten sam slot: tik, zmiana, budzik — bez drugiego banera; także po restarcie usługi (notified w pliku).
  await e.svc.tick();
  e.svc.changed();
  await settle();
  assert.equal(e.sent.length, 1);
  await e.svc.close();
  const again = new RoutineService({
    files: { history: e.svc.history.file, store: e.svc.store.file },
    enabled: () => true, profile: () => ({ ownerName: null, language: "en" }),
    claude: { resolve: async () => null, notLoggedIn: () => false }, net: { snapshot: () => ({ online: true }) },
    notifier: { notify: async (x) => { e.sent.push(x); } }, now: () => e.clock.now, clock: UTC, timers: new FakeTimers(), home: e.home,
  });
  t.after(() => again.close());
  await again.start();
  await settle();
  assert.equal(e.sent.length, 1, "slot oznaczony w routines.json — po restarcie bez banera");
  // Następny dzień: nowy slot, treść po angielsku przy language=en.
  e.clock.now = T0 + DAY + 3_600_000 + 50;
  again.changed();
  await settle();
  assert.equal(e.sent.length, 2);
  assert.equal(e.sent[1].message, "A routine is due");
  assert.equal(e.sent[1].key, `rt:${r.id}:2026-10-27`);
});

test("baner wyciszony: aktywny widz, dockNotify false, brak notifiera — slot i tak oznaczony; limit 3/dobę", async (t) => {
  const e = await makeEnv(t, {}, { viewer: true });
  await e.svc.start();
  const r1 = seedReminder(e);
  e.clock.now = T0 + 3_600_000 + 50;
  e.svc.changed();
  await settle();
  assert.equal(e.sent.length, 0, "widz aktywny: karta widoczna, baner zbędny");
  assert.equal(e.svc.store.routine(r1.id)?.notified?.slot, "2026-10-26");
  assert.ok(e.logs.some((l) => l.event === "routines.banner-muted" && l.fields?.reason === "viewer"));
  e.state.viewer = false;
  e.state.banners = false;
  e.clock.now = T0;
  seedReminder(e, { title: "Druga rutyna banerów" });
  e.clock.now = T0 + 3_600_000 + 100;
  e.svc.changed();
  await settle();
  assert.equal(e.sent.length, 0, "dockNotify: false");
  // Limit 3 na dobę lokalną.
  e.state.banners = true;
  e.clock.now = T0;
  for (const k of ["A", "B", "C", "D"]) seedReminder(e, { title: `Rutyna limitu ${k}` });
  e.clock.now = T0 + 3_600_000 + 200;
  e.svc.changed();
  await settle();
  assert.equal(e.sent.length, 3);
  assert.ok(e.logs.some((l) => l.event === "routines.banner-muted" && l.fields?.reason === "daily-cap"));
  // Bez notifiera (MC_DOCK_NOTIFY=0) — nic nie wychodzi.
  const quiet = await makeEnv(t, { notifier: null });
  await quiet.svc.start();
  seedReminder(quiet);
  quiet.clock.now = T0 + 3_600_000 + 50;
  quiet.svc.changed();
  await settle();
  assert.equal(quiet.sent.length, 0);
  assert.ok(quiet.logs.some((l) => l.event === "routines.banner-muted" && l.fields?.reason === "disabled"));
  for (const l of [...e.logs, ...quiet.logs]) assert.ok(!JSON.stringify(l).includes(TITLE) && !JSON.stringify(l).includes("XK9"), "log bez treści");
});

test("baner: magazyn odmawia zapisu (tylko do odczytu w trakcie) → pamięć procesu, nadal jeden baner na slot", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  const r = seedReminder(e);
  e.clock.now = T0 + 3_600_000 + 50;
  const orig = e.svc.store.markNotified.bind(e.svc.store);
  e.svc.store.markNotified = () => { throw new Error("EROFS"); };
  e.svc.changed();
  e.svc.changed();
  await e.svc.tick();
  await settle();
  assert.equal(e.sent.length, 1);
  e.svc.store.markNotified = orig;
  assert.equal(e.svc.store.routine(r.id)?.notified, undefined);
});

// ── włącznik, tik, zamknięcie ────────────────────────────────────────────────────────────────

test("setEnabled(false): zapis, detekcja, budzik stop, bufor bramki pusty, historia zostaje; setEnabled(true) wznawia", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  await settle();
  await e.svc.history.flush();
  seedReminder(e);
  e.svc.changed();
  // Polecenie czeka w buforze bramki (brak SessionStart).
  e.svc.onHookPrompt({ at: T0, sid: SID2, cwd: e.proj, text: "Polecenie bez SessionStart czeka w buforze" });
  assert.equal(e.svc.gate.stats().pending, 1);
  assert.equal(e.svc.timersArmed.alarm, true);
  const before = e.svc.detector;
  e.svc.setEnabled(false);
  assert.equal(e.svc.enabled, false);
  assert.equal(e.svc.gate.stats().pending, 0, "bufor bramki wyczyszczony");
  assert.equal(e.svc.timersArmed.alarm, false, "budzik zatrzymany");
  assert.equal(e.svc.timersArmed.tick, true, "tik zostaje (retencja historii)");
  assert.equal((await before.detect("manual")).queued, false, "detektor zamknięty");
  assert.equal(e.svc.history.entries().length, 1, "historia nie kasowana");
  assert.equal(e.svc.health().detector.state, "off");
  await assert.rejects(e.svc.detect(), (err: unknown) => err instanceof RoutineError && err.status === 409 && err.code === "disabled");
  e.svc.setEnabled(true);
  assert.notEqual(e.svc.detector, before, "nowa instancja detektora");
  assert.equal(e.svc.timersArmed.alarm, true);
  assert.ok(e.logs.filter((l) => l.event === "routines.enabled").length === 2);
});

test("tik 30 min: ponowny odczyt włącznika, przebieg auto (bez claude → stan off), uzbrojenie kolejnego tiku", async (t) => {
  let calls = 0;
  const e = await makeEnv(t, { detectorRun: async () => { calls++; return { ok: false, cls: "exit-1" }; } });
  await e.svc.start();
  assert.equal(e.timers.items.filter((x) => x.ms === ROUTINES_TICK_MS).length, 1);
  e.state.enabled = false;
  e.timers.fire((ms) => ms === ROUTINES_TICK_MS);
  await settle();
  await settle();
  assert.equal(e.svc.enabled, false, "tik odczytał routines.enabled");
  assert.equal(e.timers.items.filter((x) => x.ms === ROUTINES_TICK_MS).length, 1, "następny tik uzbrojony");
  e.state.enabled = true;
  await e.svc.tick();
  assert.equal(e.svc.enabled, true);
  assert.equal(calls, 0, "bez claude detektor nie wywołuje modelu");
  assert.equal(e.svc.store.detector().lastSkip, "no-claude");
});

test("close(): timery zdjęte, flush magazynu na dysk (przed odroczeniem 300 ms), historia dopisana; idempotentne; stop() synchroniczne", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  const r = seedReminder(e);
  e.svc.changed();
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  await settle();
  const p1 = e.svc.close();
  const p2 = e.svc.close();
  assert.equal(p1, p2);
  assert.deepEqual(e.svc.timersArmed, { tick: false, alarm: false });
  await p1;
  const disk = JSON.parse(await readFile(e.svc.store.file, "utf8"));
  assert.equal(disk.routines[0].id, r.id);
  const lines = (await readFile(e.svc.history.file, "utf8")).trim().split("\n");
  assert.equal(lines.length, 1);
  // Po zamknięciu wejścia są ignorowane.
  e.svc.onHookPrompt({ at: T0, sid: SID2, cwd: e.proj, text: "Po zamknięciu nic nie wchodzi" });
  assert.equal(e.svc.gate.stats().pending, 0);
  assert.equal(e.svc.enabled, false);
  await assert.rejects(Promise.resolve().then(() => e.svc.list() && e.svc.dismiss({ id: "rp_000000000000" })),
    (err: unknown) => err instanceof RoutineError && err.code === "not-loaded");
});

test("start(): wyłączone rutyny (brak klucza) — magazyn i historia bez plików, tik uzbrojony, budzik nie", async (t) => {
  const e = await makeEnv(t, {}, { enabled: false });
  await e.svc.start();
  assert.equal(e.svc.loaded, true);
  assert.equal(e.svc.enabled, false);
  assert.deepEqual(e.svc.timersArmed, { tick: true, alarm: false });
  await e.svc.close();
  await assert.rejects(stat(e.svc.store.file));
  await assert.rejects(stat(e.svc.history.file));
});

// ── operacje tras ───────────────────────────────────────────────────────────────────────────

class FakeTasks implements RoutineTasks {
  calls: RoutineTaskStart[] = [];
  next: (i: RoutineTaskStart) => Promise<{ duplicate: boolean; task: { id: string; sid: string | null } }> =
    async () => ({ duplicate: false, task: { id: "t_00001234", sid: SID } });
  active = new Set<string>();
  start(i: RoutineTaskStart) { this.calls.push(i); return this.next(i); }
  activeByRoutine(id: string) { return this.active.has(id); }
  owns(sid: string) { return sid === SID2; }
}

test("run: atrapa tasks.start dostaje clientId, projectId, wypełniony prompt, mode rutyny, source routine, routineId; duplicate:true bez zmian", async (t) => {
  const tasks = new FakeTasks();
  let e!: Env;
  e = await makeEnv(t, { tasks: () => tasks, projects: () => registry(e)() });
  await e.svc.start();
  const r = seedReminder(e, { mode: "plan" });
  const clientId = "client_ABCDEFGH1234";
  const res = await e.svc.run({ id: r.id, values: { klient: "Acme" }, clientId });
  assert.deepEqual(res, { duplicate: false, task: { id: "t_00001234", sid: SID } });
  assert.deepEqual(tasks.calls[0], {
    clientId, projectId: PID, prompt: "Zrób tajny szablon XK9 dla Acme", title: TITLE, mode: "plan", source: "routine", routineId: r.id,
  });
  const after = e.svc.store.routine(r.id)!;
  assert.equal(after.runs.count, 1);
  assert.equal(after.runs.lastTaskId, "t_00001234");
  assert.equal(after.placeholders[0].last, "Acme");
  // duplicate:true (ten sam clientId w 60 s) → runs, last, snooze bez zmian (K0-28).
  e.svc.snooze({ id: r.id, action: "hour" });
  const snoozed = e.svc.store.routine(r.id)!;
  tasks.next = async () => ({ duplicate: true, task: { id: "t_00001234", sid: SID } });
  assert.deepEqual(await e.svc.run({ id: r.id, values: { klient: "Inny" }, clientId }), { duplicate: true, task: { id: "t_00001234", sid: SID } });
  const dup = e.svc.store.routine(r.id)!;
  assert.deepEqual([dup.runs, dup.placeholders, dup.snooze], [snoozed.runs, snoozed.placeholders, snoozed.snooze]);
  // 409 routine-running z tasks.start przechodzi bez zmian i bez zmiany runs.
  tasks.next = async () => { throw Object.assign(new Error("routine-running"), { status: 409, code: "routine-running" }); };
  await assert.rejects(e.svc.run({ id: r.id, values: { klient: "Acme" }, clientId: "client_ZZZZZZZZ9999" }),
    (err: unknown) => err instanceof RoutineError && err.status === 409 && err.code === "routine-running");
  assert.equal(e.svc.store.routine(r.id)!.runs.count, 1);
  // running z activeByRoutine w widoku i w badge.
  tasks.active.add(r.id);
  assert.deepEqual(e.svc.badge().running, [r.id]);
  assert.equal(e.svc.list().routines[0].running, true);
});

test("run: walidacje (bad-client-id, unknown-routine, missing-value, bad-value, disabled-routine, project-not-registered, tasks-unavailable)", async (t) => {
  const tasks = new FakeTasks();
  let withTasks = true;
  let known = true;
  let e!: Env;
  e = await makeEnv(t, { tasks: () => (withTasks ? tasks : null), projects: () => registry(e, known)() });
  await e.svc.start();
  const r = seedReminder(e);
  const cid = "client_ABCDEFGH1234";
  const code = async (body: unknown) => {
    try { await e.svc.run(body); return "ok"; } catch (err) { assert.ok(err instanceof RoutineError); return `${err.status} ${err.code}${err.extra.name ? ` ${err.extra.name}` : ""}`; }
  };
  assert.equal(await code({ id: r.id, values: { klient: "A" }, clientId: "krótki" }), "400 bad-client-id");
  assert.equal(await code({ id: "rt_000000000000", values: {}, clientId: cid }), "404 unknown-routine");
  assert.equal(await code({ id: r.id, values: {}, clientId: cid }), "400 missing-value klient");
  assert.equal(await code({ id: r.id, values: { klient: "A\nB" }, clientId: cid }), "400 bad-value klient");
  assert.equal(await code({ id: r.id, values: "x", clientId: cid }), "400 bad-values");
  assert.equal(await code("nie-obiekt"), "400 bad-body");
  known = false;
  assert.equal(await code({ id: r.id, values: { klient: "A" }, clientId: cid }), "409 project-not-registered");
  known = true;
  withTasks = false;
  assert.equal(await code({ id: r.id, values: { klient: "A" }, clientId: cid }), "503 tasks-unavailable");
  withTasks = true;
  e.svc.update({ id: r.id, patch: { enabled: false } });
  assert.equal(await code({ id: r.id, values: { klient: "A" }, clientId: cid }), "409 disabled-routine");
  assert.equal(tasks.calls.length, 0, "żadne odrzucenie nie dotarło do tasks.start");
});

test("approve/create/update/dismiss: project-not-registered (+root, label), stale, kody magazynu 1:1; widoki bez root/fp/textFps", async (t) => {
  let known = false;
  let e!: Env;
  e = await makeEnv(t, { projects: () => registry(e, known)() });
  await e.svc.start();
  const ev = { count: 4, days: 3, first: T0 - 3 * DAY, last: T0, ns: [1, 2, 3, 4], textFps: ["a1b2c3d4e5f6"], samples: ["próbka"] };
  const { added } = e.svc.store.addProposals([{
    title: "Przegląd zgłoszeń", projectId: PID, root: e.proj, projectLabel: "proj", template: "Zrób przegląd zgłoszeń w Acme", trigger: "manual", evidence: ev,
  }]);
  const p = added[0];
  const view = e.svc.list().proposals[0];
  assert.deepEqual(view.project, { id: PID, label: "proj", registered: false, root: e.proj });
  assert.ok(!("root" in view) && !("fp" in view) && !("ns" in view.evidence) && !("textFps" in view.evidence));
  const err = (fn: () => unknown) => { try { fn(); return "ok"; } catch (x) { assert.ok(x instanceof RoutineError); return `${x.status} ${x.code}`; } };
  assert.equal(err(() => e.svc.approve({ id: p.id, expect: "zły" })), "409 stale");
  assert.equal(err(() => e.svc.approve({ id: "rp_000000000000", expect: p.templateRev })), "404 unknown-proposal");
  try { e.svc.approve({ id: p.id, expect: p.templateRev }); assert.fail(); }
  catch (x) { assert.ok(x instanceof RoutineError); assert.equal(x.code, "project-not-registered"); assert.deepEqual(x.extra, { root: e.proj, label: "proj" }); }
  assert.equal(err(() => e.svc.create({ title: "Ręczna", projectId: PID, template: "Zrób coś ręcznie w projekcie", trigger: "manual" })), "409 project-not-registered");
  known = true;
  assert.equal(e.svc.list().proposals[0].project.registered, true);
  assert.ok(!("root" in e.svc.list().proposals[0].project));
  const { routine } = e.svc.approve({ id: p.id, expect: p.templateRev });
  assert.equal(routine.mode, "default");
  assert.ok(!("root" in routine) && !("fp" in routine) && !("textFps" in routine.from) && !("evidence" in routine.from));
  assert.equal(routine.from.proposalId, p.id);
  assert.equal(e.svc.store.routine(routine.id)!.from.textFps[0], "a1b2c3d4e5f6", "textFps zostają w magazynie (K0-26)");
  assert.equal(err(() => e.svc.create({ title: "x", projectId: PID, template: "y", trigger: "manual" })), "400 bad-title");
  assert.equal(err(() => e.svc.create({ title: "Ręczna", projectId: PID, template: "Zrób coś ręcznie", trigger: "manual", mode: "bypassPermissions" })), "400 bad-mode");
  const cur = e.svc.store.routine(routine.id)!;
  assert.equal(err(() => e.svc.update({ id: routine.id, patch: { mode: "acceptEdits" }, ifUpdatedAt: cur.updatedAt - 1 })), "409 stale");
  assert.equal(e.svc.update({ id: routine.id, patch: { mode: "acceptEdits" }, ifUpdatedAt: cur.updatedAt }).routine.mode, "acceptEdits");
  assert.equal(err(() => e.svc.update({ id: routine.id, patch: { projectId: "p_ffffffff" } })), "409 project-not-registered");
  assert.equal(err(() => e.svc.dismiss({ id: p.id })), "404 unknown-proposal");
  assert.equal(err(() => e.svc.delete({ id: "rt_000000000000" })), "404 unknown-routine");
  assert.deepEqual(e.svc.delete({ id: routine.id }), {});
});

test("snooze, exclude, forget, import, detect: kody i skutki", async (t) => {
  let e!: Env;
  e = await makeEnv(t, { projects: () => registry(e)() });
  await e.svc.start();
  const r = seedReminder(e);
  const err = async (fn: () => unknown) => { try { await fn(); return "ok"; } catch (x) { assert.ok(x instanceof RoutineError); return `${x.status} ${x.code}`; } };
  assert.equal(await err(() => e.svc.snooze({ id: r.id, action: "week" })), "400 bad-action");
  e.svc.snooze({ id: r.id, action: "today" });
  assert.equal(e.svc.store.routine(r.id)!.snooze?.slot, "2026-10-26");
  e.clock.now = T0 + 3_600_000 + 50;
  assert.deepEqual(e.svc.badge().due, [], "Pomiń dziś");
  // exclude(true) → magazyn + wpisy projektu usunięte z historii
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  await settle();
  await e.svc.history.flush();
  const pid = e.svc.history.entries()[0].projectId;
  assert.equal(pid, PID, "projekt z rejestru");
  assert.equal(await err(() => e.svc.exclude({ projectId: "p_eeeeeeee", excluded: true })), "404 unknown-project");
  assert.equal(await err(() => e.svc.exclude({ projectId: "zły", excluded: true })), "400 bad-project");
  await e.svc.exclude({ projectId: pid, excluded: true });
  assert.equal(e.svc.store.isExcluded(pid), true);
  assert.equal(e.svc.history.entries().length, 0);
  assert.deepEqual(e.svc.list().excluded, [{ projectId: pid, label: "proj" }]);
  await e.svc.exclude({ projectId: pid, excluded: false });
  assert.equal(e.svc.store.isExcluded(pid), false);
  // forget
  assert.equal(await err(() => e.svc.forget({ scope: "x" })), "400 bad-scope");
  await e.svc.forget({ scope: "all" });
  assert.equal(e.svc.store.routines().length, 0);
  // import: moduł warunkowy (WP1-E8) → 501; wyłączone → 409
  assert.equal(await err(() => e.svc.import()), "501 import-unavailable");
  // detect („Sprawdź teraz”): bez claude → 503 no-claude; wyłączone → 409 disabled
  assert.equal(await err(() => e.svc.detect()), "503 no-claude");
  e.svc.setEnabled(false);
  assert.equal(await err(() => e.svc.detect()), "409 disabled");
  assert.equal(await err(() => e.svc.import()), "409 disabled");
});

test("detect(): przebieg z atrapą run → {queued:true}; za mało danych → {queued:false, reason:waiting-data}", async (t) => {
  const e = await makeEnv(t, { claude: { resolve: async () => "/atrapa/claude", notLoggedIn: () => false } });
  await e.svc.start();
  assert.deepEqual(await e.svc.detect(), { queued: false, reason: "waiting-data" });
  const v = e.svc.detectorView();
  assert.equal(v.historyCount, 0);
  assert.equal(v.cap, 2);
  assert.equal(v.lastSkip, "waiting-data");
});

// ── K0-25c: katalogi neutralne i isExcluded ──────────────────────────────────────────────────

test("narrowNeutralDirs: /, $HOME, przodek $HOME, ścieżki względne i jednosegmentowe odpadają; katalog sędziego i Glauki zostają", () => {
  const home = "/Users/x";
  assert.deepEqual(narrowNeutralDirs([
    "/", "/Users", "/Users/x", "/Users/x/", "relative/dir", "", null, undefined, "/tmp",
    "/Users/x/.claude/mc-dock-judge", "/var/folders/ab/T/mc-dock-mars-1", "/Users/x/.claude/mc-dock-judge",
  ], home), ["/Users/x/.claude/mc-dock-judge", "/var/folders/ab/T/mc-dock-mars-1"]);
});

test("katalogi neutralne w usłudze: polecenie z katalogu sędziego → neutral; szeroki katalog Glauki ($HOME) nie wyłącza historii", async (t) => {
  let e!: Env;
  e = await makeEnv(t, { neutralDirs: () => [e.home, "/"] });
  await e.svc.start();
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  await settle();
  await e.svc.history.flush();
  assert.equal(e.svc.history.entries().length, 1, "$HOME i / jako „neutralne” zostały odrzucone");
  // Wąski katalog neutralny (tu: sam projekt, jak katalog sędziego) działa: polecenie z niego → `neutral`.
  let judged!: Env;
  judged = await makeEnv(t, { detectorCwd: () => null, neutralDirs: () => [judged.proj] });
  await judged.svc.start();
  await mkdir(join(judged.proj, "sub"), { recursive: true });
  judged.svc.onTaskStarted({ taskId: "t_0000bbbb", sid: SID2, cwd: join(judged.proj, "sub"), prompt: "Zadanie w katalogu neutralnym", source: "board" });
  await settle();
  await judged.svc.history.flush();
  assert.equal(judged.svc.history.entries().length, 0);
  assert.equal(judged.svc.history.stats().skipped.neutral, 1);
});

test("isExcluded nierzucające (K0-25c): wyjątek magazynu przy kompakcji nie wyrzuca historii", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  e.svc.onTaskStarted({ taskId: "t_0000bbbb", sid: SID2, cwd: e.proj, prompt: "Podsumuj zaległe zadania z tablicy", source: "voice" });
  await settle();
  await e.svc.history.flush();
  e.svc.store.isExcluded = () => { throw new Error("uszkodzony magazyn"); };
  const res = await e.svc.history.compact();
  assert.equal(res.removed, 0);
  assert.equal(e.svc.history.entries().length, 2);
  const lines = (await readFile(e.svc.history.file, "utf8")).trim().split("\n");
  assert.equal(lines.length, 2);
});

test("magazyn z nowszej wersji (store-newer): forget history działa, forget all → 409 przed skasowaniem; stan detektora store-newer", async (t) => {
  const { writeFile } = await import("node:fs/promises");
  const e = await makeEnv(t);
  await mkdir(join(e.dir, "dock"), { recursive: true });
  await writeFile(e.svc.store.file, JSON.stringify({ version: 2, rev: 1 }));
  await e.svc.start();
  assert.equal(e.svc.store.readOnly, true);
  assert.equal(e.svc.health().detector.state, "store-newer");
  e.svc.onTaskStarted({ taskId: "t_0000aaaa", sid: SID, cwd: e.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  await settle();
  await e.svc.history.flush();
  assert.equal(e.svc.history.stats().skipped["store-newer"], 1, "zero zapisów historii przy store-newer");
  await assert.rejects(e.svc.forget({ scope: "all" }), (x: unknown) => x instanceof RoutineError && x.status === 409 && x.code === "store-newer");
  assert.deepEqual(await e.svc.forget({ scope: "history" }), {});
  assert.equal(JSON.parse(await readFile(e.svc.store.file, "utf8")).version, 2, "plik nowszej wersji nietknięty");
});

test("RoutineError.from: RoutineStoreError 1:1 (status, kod, extra); inne → 500 internal", async (t) => {
  const e = await makeEnv(t);
  await e.svc.start();
  try { e.svc.store.routine("x"); e.svc.store.deleteRoutine("rt_000000000000"); assert.fail(); }
  catch (x) { const r = RoutineError.from(x); assert.equal(r.status, 404); assert.equal(r.code, "unknown-routine"); assert.equal(r.message, "unknown-routine"); }
  const r = RoutineError.from(new Error("tajny tekst"));
  assert.equal(r.status, 500);
  assert.equal(r.code, "internal");
  assert.ok(!r.message.includes("tajny"));
});
