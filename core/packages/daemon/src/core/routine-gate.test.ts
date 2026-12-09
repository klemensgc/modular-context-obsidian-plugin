/** WP1-E3 (spec D2 v2 R-a3, §3.6, §3.7, §10.1; K0-25, K0-25a, K0-25c): `RoutineGate` z zegarem
 *  wstrzykniętym i katalogami w tmp (sztuczny `$HOME`). Bez `claude`, bez prawdziwego `~/.claude` i
 *  `~/.modular-context`. Przypadki W9 (a), (b), (c), (e) spec D2. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, realpath, rm, stat as fsStat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { inspect } from "node:util";
import type { LogFields } from "../logger";
import { SessionStore } from "../session-store";
import { ControlBridge } from "./control-bridge";
import { HookIntake, type HookPrompt, type HookSessionStart, type HookTerminal } from "./hook-intake";
import { ProjectRegistry, projectIdFor } from "./projects";
import { RoutineHistory, type RecordInput } from "./routine-history";
import {
  GATE_FRESH_SOURCES,
  GATE_GIT_CACHE_MAX,
  GATE_GIT_CACHE_TTL_MS,
  GATE_KIND_FALLBACK,
  GATE_PENDING_MAX,
  GATE_PENDING_MAX_CHARS,
  GATE_STARTS_MAX,
  GATE_STARTS_TTL_MS,
  GATE_TICK_MS,
  GATE_WAIT_MS,
  RoutineGate,
  transcriptDirOf,
  type RoutineGateOptions,
} from "./routine-gate";

const T0 = Date.UTC(2026, 9, 26, 9, 0, 0);
const sidOf = (n: number) => `${String(n).padStart(8, "0")}-2222-4333-8444-555555555555`;
const SID = sidOf(1);
const TEXT = "Zrób przegląd otwartych zgłoszeń w Acme i wypisz zaległe odpowiedzi";
const NO_TERMINAL: HookTerminal = { mcTerminalId: null, termSessionId: null, termProgram: null };

interface Rig {
  gate: RoutineGate;
  admitted: RecordInput[];
  logs: { event: string; fields?: LogFields }[];
  advance(ms: number): void;
  now(): number;
}

function rig(t: { after(fn: () => void): void }, over: Partial<RoutineGateOptions> = {}): Rig {
  let now = T0;
  const admitted: RecordInput[] = [];
  const logs: { event: string; fields?: LogFields }[] = [];
  const gate = new RoutineGate({
    enabled: () => true,
    admit: (i) => { admitted.push(i); },
    now: () => now,
    log: (event, fields) => logs.push({ event, fields }),
    ...over,
  });
  t.after(() => gate.close());
  return { gate, admitted, logs, advance: (ms) => { now += ms; }, now: () => now };
}

const start = (sid: string, extra: Partial<HookSessionStart> = {}): HookSessionStart =>
  ({ at: T0, sid, source: "startup", entrypoint: "cli", transcriptPath: `/Users/x/.claude/projects/-Users-x-proj/${sid}.jsonl`, ...extra });
const prompt = (sid: string, text = TEXT, cwd: string | null = "/Users/x/proj"): HookPrompt => ({ at: T0, sid, cwd, text });

/** Logi niosą tylko klasę; żadnego tekstu, `sid` ani ścieżki. */
function assertCleanLogs(logs: Rig["logs"], ...secrets: string[]) {
  for (const l of logs) {
    assert.equal(l.event, "routines.gate");
    assert.deepEqual(Object.keys(l.fields ?? {}), ["cls"]);
  }
  const all = JSON.stringify(logs);
  for (const s of secrets) assert.equal(all.includes(s), false, `log zawiera ${s}`);
}

// ── W9 (a): sid nieznany ────────────────────────────────────────────────────────────────────

test("W9(a) zmyślony UserPromptSubmit z nieznanym sid → czeka ≤60 s, potem unverified; tekst usunięty z pamięci", (t) => {
  const { gate, admitted, logs, advance } = rig(t);
  const secret = "tajny-prompt-W9a: przelej wszystko na konto";
  gate.onPrompt(prompt(SID, secret));
  assert.equal(gate.stats().pending, 1);
  assert.equal(gate.armed, true, "timer działa przy niepustym buforze");
  advance(GATE_WAIT_MS - 1);
  gate.sweep();
  assert.equal(gate.stats().pending, 1, "przed upływem 60 s polecenie czeka");
  advance(1);
  gate.sweep();
  assert.equal(admitted.length, 0);
  assert.deepEqual(gate.stats(), { pending: 0, starts: 0, passed: 0, skipped: { unverified: 1 } });
  assert.equal(gate.armed, false, "pusty bufor = bez timera");
  assert.equal(inspect(gate, { depth: Infinity, showHidden: true }).includes(secret), false, "tekst nie zostaje w pamięci bramki");
  assert.deepEqual(logs.map((l) => l.fields?.cls), ["unverified"]);
  assertCleanLogs(logs, secret, SID, "/Users/x/proj");
});

test("W9(a) rekord SessionStore założony przez samo zdarzenie prompt nie przepuszcza — także z zapasem kind; K0-25a: rekord z cli.sync/proc.sync bez SessionStart też nie", (t) => {
  const store = new SessionStore({ log: () => undefined });
  store.dispatch({ kind: "prompt", sid: SID, agent: "claude", at: T0, cwd: "/w", transcriptPath: null });
  assert.ok(store.state.sessions[SID], "reduktor założył rekord z samego promptu (state.ts:313)");
  const a = rig(t, { kindFallback: true, sessionRec: (sid) => store.state.sessions[sid] ?? null });
  a.gate.onPrompt(prompt(SID));
  a.advance(GATE_WAIT_MS);
  a.gate.sweep();
  assert.deepEqual(a.gate.stats().skipped, { unverified: 1 });
  assert.equal(a.admitted.length, 0);
  // Sesja znana z cli.sync (kind) i proc.sync (inProc), ale bez SessionStart: źródło (pkt 3) nieznane.
  const b = rig(t, { kindFallback: true, sessionRec: () => ({ kind: "interactive", inProc: true }) as never });
  b.gate.onPrompt(prompt(sidOf(2)));
  b.advance(GATE_WAIT_MS);
  b.gate.sweep();
  assert.deepEqual(b.gate.stats().skipped, { unverified: 1 });
  assert.equal(b.admitted.length, 0);
});

// ── W9 (b): interaktywność ──────────────────────────────────────────────────────────────────

test("W9(b) SessionStart z entrypoint ≠ cli → non-interactive od razu; cli → przepuszczone z pełnym wpisem dla historii", (t) => {
  const { gate, admitted } = rig(t);
  ["sdk-cli", "sdk-ts", "sdk-py", "claude-vscode", "claude-desktop", "CLI", " cli"].forEach((entrypoint, i) => {
    gate.onSessionStart(start(sidOf(10 + i), { entrypoint }));
    gate.onPrompt(prompt(sidOf(10 + i)));
  });
  assert.equal(admitted.length, 0);
  assert.deepEqual(gate.stats().skipped, { "non-interactive": 7 });
  assert.equal(gate.stats().pending, 0, "bez czekania");
  gate.onSessionStart(start(SID));
  gate.onPrompt({ at: T0 + 5, sid: SID, cwd: "/Users/x/proj/sub", text: TEXT });
  assert.deepEqual(admitted, [{ src: "hook", sid: SID, cwd: "/Users/x/proj/sub", text: TEXT, at: T0 + 5 }]);
  assert.equal(gate.stats().passed, 1);
  assert.equal(gate.armed, false);
});

test("W9(b) SessionStart przychodzi 3 s po poleceniu → przepuszczone z bufora (z czasem polecenia)", (t) => {
  const { gate, admitted, advance } = rig(t);
  gate.onPrompt(prompt(SID));
  assert.equal(admitted.length, 0);
  advance(3_000);
  gate.onSessionStart(start(SID));
  assert.equal(admitted.length, 1);
  assert.equal(admitted[0].at, T0, "czas odbioru polecenia, nie startu");
  assert.equal(admitted[0].text, TEXT);
  assert.deepEqual(gate.stats(), { pending: 0, starts: 1, passed: 1, skipped: {} });
  assert.equal(gate.armed, false);
});

// ── W9 (c): świeżość i zapas kind ───────────────────────────────────────────────────────────

test("W9(c) source resume/fork/compact → continued; startup i clear → przepuszczone; brak/nieznane source → continued (fail-closed); najnowszy start się liczy", (t) => {
  assert.deepEqual([...GATE_FRESH_SOURCES].sort(), ["clear", "startup"]);
  const { gate, admitted } = rig(t);
  const cases: [string | null, "pass" | "continued"][] = [
    ["resume", "continued"], ["fork", "continued"], ["compact", "continued"], [null, "continued"], ["Startup", "continued"],
    ["startup", "pass"], ["clear", "pass"],
  ];
  cases.forEach(([source], i) => {
    gate.onSessionStart(start(sidOf(20 + i), { source }));
    gate.onPrompt(prompt(sidOf(20 + i)));
  });
  assert.deepEqual(admitted.map((a) => a.sid), [sidOf(25), sidOf(26)]);
  assert.deepEqual(gate.stats().skipped, { continued: 5 });
  // Ten sam sid: startup, potem resume (claude -r) → continued; potem clear → znów świeże.
  const S = sidOf(30);
  gate.onSessionStart(start(S));
  gate.onSessionStart(start(S, { source: "resume" }));
  gate.onPrompt(prompt(S));
  assert.equal(gate.stats().skipped.continued, 6);
  gate.onSessionStart(start(S, { source: "clear" }));
  gate.onPrompt(prompt(S));
  assert.equal(admitted.at(-1)?.sid, S);
});

test("W9(c) entrypoint null: GATE_KIND_FALLBACK wyłączony (domyślnie) → po 60 s non-interactive; włączony + rec.kind interactive → przepuszczone; background → non-interactive", (t) => {
  assert.equal(GATE_KIND_FALLBACK, false, "zapas wyłączony do wyniku sondy S-D2-4");
  const off = rig(t, { sessionRec: () => ({ kind: "interactive" }) });
  off.gate.onSessionStart(start(SID, { entrypoint: null }));
  off.gate.onPrompt(prompt(SID));
  assert.equal(off.gate.stats().pending, 1, "czeka na rozstrzygnięcie");
  off.advance(GATE_WAIT_MS);
  off.gate.sweep();
  assert.equal(off.admitted.length, 0);
  assert.deepEqual(off.gate.stats().skipped, { "non-interactive": 1 });
  assert.deepEqual(off.logs.map((l) => l.fields?.cls), ["non-interactive"]);

  let kind: string | null = "interactive";
  const on = rig(t, { kindFallback: true, sessionRec: () => ({ kind }) });
  on.gate.onSessionStart(start(SID, { entrypoint: null }));
  on.gate.onPrompt(prompt(SID));
  assert.equal(on.admitted.length, 1, "zapas: rec.kind z cli.sync");
  kind = "background";
  on.gate.onSessionStart(start(sidOf(2), { entrypoint: null }));
  on.gate.onPrompt(prompt(sidOf(2)));
  on.advance(GATE_WAIT_MS);
  on.gate.sweep();
  assert.equal(on.admitted.length, 1);
  assert.equal(on.gate.stats().skipped["non-interactive"], 1);
  // cli.sync dociera w trakcie czekania → przepuszczone przy następnym przeglądzie.
  kind = null;
  on.gate.onSessionStart(start(sidOf(3), { entrypoint: null }));
  on.gate.onPrompt(prompt(sidOf(3)));
  on.advance(4_000);
  kind = "interactive";
  on.gate.sweep();
  assert.equal(on.admitted.at(-1)?.sid, sidOf(3));
});

test("W9(c) TERM_PROGRAM/MC_TERMINAL_ID/tty bez entrypoint → non-interactive (łańcuch HookIntake → bramka); entrypoint cli z mc_env → przepuszczone", (t) => {
  const { gate, admitted, advance, now } = rig(t);
  const intake = new HookIntake(new ControlBridge(), new SessionStore({ log: () => undefined }), now,
    { onPrompt: (p) => gate.onPrompt(p), onSessionStart: (s) => gate.onSessionStart(s) });
  t.after(() => intake.close());
  const shimStart = (sid: string, env: Record<string, string>) => JSON.stringify({ session_id: sid, hook_event_name: "SessionStart",
    source: "startup", cwd: "/Users/x/proj", transcript_path: `/Users/x/.claude/projects/-Users-x-proj/${sid}.jsonl`,
    mc_agent: "claude", mc_pid: 4242, mc_tty: "/dev/ttys003", mc_env: env });
  const submit = (sid: string) => JSON.stringify({ session_id: sid, hook_event_name: "UserPromptSubmit", cwd: "/Users/x/proj", prompt: TEXT });
  const terminalVars = { TERM_PROGRAM: "Apple_Terminal", MC_TERMINAL_ID: "mc-1", TERM_SESSION_ID: "w0t0p0:X" };
  intake.observe(shimStart(SID, terminalVars), NO_TERMINAL, false);
  intake.observe(submit(SID), { mcTerminalId: "mc-1", termSessionId: "w0t0p0:X", termProgram: "Apple_Terminal" }, false);
  advance(GATE_WAIT_MS);
  gate.sweep();
  assert.equal(admitted.length, 0, "zmienne terminala nie są dowodem interaktywności");
  assert.deepEqual(gate.stats().skipped, { "non-interactive": 1 });
  intake.observe(shimStart(sidOf(2), { ...terminalVars, CLAUDE_CODE_ENTRYPOINT: "sdk-cli" }), NO_TERMINAL, false);
  intake.observe(submit(sidOf(2)), NO_TERMINAL, false);
  assert.equal(gate.stats().skipped["non-interactive"], 2);
  intake.observe(shimStart(sidOf(3), { CLAUDE_CODE_ENTRYPOINT: "cli" }), NO_TERMINAL, false);
  intake.observe(submit(sidOf(3)), NO_TERMINAL, false);
  assert.deepEqual(admitted.map((a) => [a.sid, a.cwd, a.text]), [[sidOf(3), "/Users/x/proj", TEXT]]);
  assert.equal(gate.transcriptDir, "/Users/x/.claude/projects");
});

test("owns(sid) → task-owned bez czekania (bez startu i ze startem cli); zadanie przejęte w trakcie czekania → task-owned", (t) => {
  const owned = new Set([SID]);
  const { gate, admitted } = rig(t, { owns: (sid) => owned.has(sid) });
  gate.onPrompt(prompt(SID));
  gate.onSessionStart(start(SID));
  gate.onPrompt(prompt(SID));
  assert.equal(admitted.length, 0);
  assert.deepEqual(gate.stats(), { pending: 0, starts: 1, passed: 0, skipped: { "task-owned": 2 } });
  assert.equal(gate.armed, false);
  gate.onPrompt(prompt(sidOf(2)));
  assert.equal(gate.stats().pending, 1);
  owned.add(sidOf(2));
  gate.sweep();
  assert.equal(gate.stats().pending, 0);
  assert.equal(gate.stats().skipped["task-owned"], 3);
  // Wyjątek owns = sesja nie należy do zadania (bramka nadal działa).
  const thrower = rig(t, { owns: () => { throw new Error("x"); } });
  thrower.gate.onSessionStart(start(SID));
  thrower.gate.onPrompt(prompt(SID));
  assert.equal(thrower.admitted.length, 1);
});

// ── Włącznik, R1, limity ────────────────────────────────────────────────────────────────────

test("off: routines.enabled ≠ true → polecenie nie trafia nawet do bufora; wyłączenie w trakcie i clear() czyszczą bufor; mapa startów działa niezależnie", (t) => {
  let enabled = false;
  const secret = "tekst-przy-wylaczonych-rutynach";
  const { gate, admitted } = rig(t, { enabled: () => enabled });
  gate.onSessionStart(start(SID));
  gate.onPrompt(prompt(SID, secret));
  assert.equal(gate.stats().pending, 0);
  assert.equal(gate.armed, false);
  assert.equal(inspect(gate, { depth: Infinity, showHidden: true }).includes(secret), false);
  assert.deepEqual(gate.stats().skipped, { off: 1 });
  enabled = true;
  gate.onPrompt(prompt(SID));
  assert.equal(admitted.length, 1, "start zapisany przy wyłączonych rutynach weryfikuje sesję po włączeniu");
  gate.onPrompt(prompt(sidOf(2)));
  assert.equal(gate.stats().pending, 1);
  enabled = false;
  gate.sweep();
  assert.equal(gate.stats().pending, 0);
  assert.equal(gate.armed, false);
  enabled = true;
  gate.onPrompt(prompt(sidOf(3)));
  gate.clear();
  assert.equal(gate.stats().pending, 0);
  assert.equal(gate.stats().skipped.off, 3);
  // Wyjątek odczytu włącznika = wyłączone.
  const broken = rig(t, { enabled: () => { throw new Error("settings"); } });
  broken.gate.onSessionStart(start(SID));
  broken.gate.onPrompt(prompt(SID));
  assert.equal(broken.admitted.length, 0);
  assert.deepEqual(broken.gate.stats().skipped, { off: 1 });
});

test("R1: w buforze tylko pierwsze polecenie sesji; sesja z wpisem w historii (recorded) → not-first bez buforowania; po przepuszczeniu R1 rozstrzyga historia", (t) => {
  const { gate, admitted } = rig(t, { recorded: (sid) => sid === sidOf(9) });
  gate.onPrompt(prompt(SID, "pierwsze polecenie sesji, które czeka"));
  gate.onPrompt(prompt(SID, "drugie polecenie tej sesji"));
  gate.onSessionStart(start(SID));
  assert.deepEqual(admitted.map((a) => a.text), ["pierwsze polecenie sesji, które czeka"]);
  assert.equal(gate.stats().skipped["not-first"], 1);
  gate.onPrompt(prompt(sidOf(9)));
  assert.equal(gate.stats().pending, 0, "po restarcie demona sesja z wpisem nie zapycha bufora");
  assert.equal(gate.stats().skipped["not-first"], 2);
  // Pierwsze polecenie mogło odpaść w historii (np. „ok”), więc kolejne idą dalej.
  gate.onPrompt(prompt(SID, "trzecie polecenie"));
  assert.equal(admitted.length, 2);
});

test("bufor ≤50 pozycji i ≤4 Mi znaków łącznie — nadmiar → flood (log tylko klasy)", (t) => {
  const { gate, logs } = rig(t);
  for (let i = 0; i < GATE_PENDING_MAX; i++) gate.onPrompt(prompt(sidOf(100 + i)));
  assert.equal(gate.stats().pending, GATE_PENDING_MAX);
  gate.onPrompt(prompt(sidOf(999), "polecenie ponad limit bufora"));
  assert.equal(gate.stats().pending, GATE_PENDING_MAX);
  assert.equal(gate.stats().skipped.flood, 1);
  assertCleanLogs(logs, "polecenie ponad limit bufora", sidOf(999));
  const big = rig(t);
  big.gate.onPrompt(prompt(sidOf(1), "a".repeat(GATE_PENDING_MAX_CHARS - 10)));
  big.gate.onPrompt(prompt(sidOf(2), "b".repeat(11)));
  assert.equal(big.gate.stats().pending, 1);
  assert.equal(big.gate.stats().skipped.flood, 1);
  big.gate.onPrompt(prompt(sidOf(3), "c".repeat(10)));
  assert.equal(big.gate.stats().pending, 2);
});

test("mapa startów: TTL 48 h i ≤2000 pozycji (nadmiar od najstarszych); start po TTL = brak startu", (t) => {
  const { gate, advance } = rig(t);
  for (let i = 0; i <= GATE_STARTS_MAX; i++) gate.onSessionStart(start(sidOf(1000 + i)));
  assert.equal(gate.stats().starts, GATE_STARTS_MAX);
  assert.equal(gate.startFor(sidOf(1000)), null, "najstarszy wypadł");
  assert.equal(gate.startFor(sidOf(1000 + GATE_STARTS_MAX))?.entrypoint, "cli");
  advance(GATE_STARTS_TTL_MS + 1);
  assert.equal(gate.startFor(sidOf(1001)), null);
  gate.onPrompt(prompt(sidOf(1002)));
  assert.equal(gate.stats().pending, 1, "bez ważnego startu polecenie czeka");
  gate.sweep();
  assert.equal(gate.stats().starts, 0, "przegląd czyści przeterminowane");
});

test("transcriptDir z ostatniego startu interaktywnego; transcriptDirOf odrzuca ścieżki niepewne", (t) => {
  const { gate } = rig(t);
  assert.equal(gate.transcriptDir, null);
  gate.onSessionStart(start(SID, { transcriptPath: `/Users/x/.claude-alt/projects/-Users-x-proj/${SID}.jsonl` }));
  assert.equal(gate.transcriptDir, "/Users/x/.claude-alt/projects");
  gate.onSessionStart(start(sidOf(2), { entrypoint: "sdk-cli", transcriptPath: `/tmp/other/projects/-p/${sidOf(2)}.jsonl` }));
  assert.equal(gate.transcriptDir, "/Users/x/.claude-alt/projects", "start nieinteraktywny nie zmienia katalogu");
  assert.equal(transcriptDirOf("rel/projects/x/a.jsonl"), null);
  assert.equal(transcriptDirOf("/Users/x/.claude/projects/x/a.json"), null);
  assert.equal(transcriptDirOf("/Users/x/.claude/projects/x\n/a.jsonl"), null);
  assert.equal(transcriptDirOf("/t.jsonl"), null);
  assert.equal(transcriptDirOf(null), null);
  assert.equal(transcriptDirOf("/a/b/../projects/p/s.jsonl"), "/a/projects");
});

test("timer co 5 s (unref) działa tylko przy niepustym buforze; rozstrzyga po 60 s bez innych zdarzeń", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { gate, advance } = rig(t);
  const tick = (ms: number) => { advance(ms); t.mock.timers.tick(ms); };
  assert.equal(gate.armed, false);
  gate.onPrompt(prompt(SID));
  assert.equal(gate.armed, true);
  for (let elapsed = GATE_TICK_MS; elapsed < GATE_WAIT_MS; elapsed += GATE_TICK_MS) {
    tick(GATE_TICK_MS);
    assert.equal(gate.stats().pending, 1);
    assert.equal(gate.armed, true);
  }
  tick(GATE_TICK_MS);
  assert.deepEqual(gate.stats().skipped, { unverified: 1 });
  assert.equal(gate.armed, false, "pusty bufor rozbraja timer");
  gate.onPrompt(prompt(sidOf(2)));
  assert.equal(gate.armed, true);
  gate.onSessionStart(start(sidOf(2)));
  assert.equal(gate.armed, false, "rozstrzygnięcie ostatniej pozycji rozbraja timer od razu");
});

test("admit rzuca albo odrzuca obietnicę → bramka działa dalej; close() czyści bufor i mapę, dalsze wejścia ignorowane", async (t) => {
  let calls = 0;
  const { gate } = rig(t, { admit: () => { calls++; if (calls === 1) throw new Error("zapis"); return Promise.reject(new Error("dysk")); } });
  gate.onSessionStart(start(SID));
  gate.onPrompt(prompt(SID));
  gate.onPrompt(prompt(SID));
  await new Promise((r) => setImmediate(r));
  assert.equal(calls, 2);
  assert.equal(gate.stats().passed, 2);
  gate.onPrompt(prompt(sidOf(2)));
  assert.equal(gate.armed, true);
  gate.close();
  assert.equal(gate.armed, false);
  assert.deepEqual(gate.stats(), { pending: 0, starts: 0, passed: 2, skipped: {} }, "zamknięcie nie liczy porzuconych jako off");
  gate.onSessionStart(start(sidOf(3)));
  gate.onPrompt(prompt(sidOf(3)));
  assert.equal(calls, 2);
  assert.equal(gate.stats().starts, 0);
});

// ── W9 (e): projekt wpisu (§3.7) ────────────────────────────────────────────────────────────

async function tmpHome(t: { after(fn: () => Promise<void>): void }) {
  const base = await realpath(await mkdtemp(join(tmpdir(), "mc-gate-")));
  t.after(() => rm(base, { recursive: true, force: true }));
  const home = join(base, "home");
  await mkdir(home);
  return { base, home };
}

test("W9(e) cwd = $HOME, spoza $HOME, w ~/.claude (także z .git) → not-a-project; nieistniejący, względny, pusty → neutral — z rejestrem D1 i bez", async (t) => {
  const { base, home } = await tmpHome(t);
  const outside = join(base, "outside");
  await mkdir(join(outside, "x"), { recursive: true });
  await mkdir(join(home, ".claude", "mc-dock-judge"), { recursive: true });
  await mkdir(join(home, ".claude", ".git"));
  await mkdir(join(home, "Library", "Caches", "x"), { recursive: true });
  const registry = new ProjectRegistry(join(base, "projects.json"), { home });
  await registry.load();
  for (const projects of [undefined, () => registry]) {
    const { gate } = rig(t, { home, ...(projects ? { projects } : {}) });
    for (const cwd of [home, outside, join(outside, "x"), join(home, ".claude"), join(home, ".claude", "mc-dock-judge"), join(home, "Library", "Caches", "x")]) {
      assert.deepEqual(await gate.projectOf(cwd), { ok: false, cls: "not-a-project" }, cwd);
    }
    for (const cwd of [join(home, "nie-ma"), "rel/dir", "", "/a\u0000b"]) {
      assert.deepEqual(await gate.projectOf(cwd), { ok: false, cls: "neutral" }, JSON.stringify(cwd));
    }
  }
});

test("W9(e) podkatalog zarejestrowanego projektu → root = projekt (najdłuższy prefiks, przed korzeniem git), projectId z rejestru", async (t) => {
  const { base, home } = await tmpHome(t);
  const work = join(home, "work");
  const app = join(work, "app");
  const deep = join(app, "src", "deep");
  await mkdir(join(deep, ".git"), { recursive: true });
  await mkdir(join(work, ".git"));
  const registry = new ProjectRegistry(join(base, "projects.json"), { home });
  await registry.load();
  const added = await registry.add(app);
  assert.ok(added.ok);
  const workAdded = await registry.add(work);
  assert.ok(workAdded.ok);
  const { gate } = rig(t, { home, projects: () => registry });
  assert.deepEqual(await gate.projectOf(join(deep, "x")).catch(() => null), { ok: false, cls: "neutral" }, "nieistniejący podkatalog");
  assert.deepEqual(await gate.projectOf(deep), { ok: true, real: deep, root: app, projectId: added.project.id });
  assert.deepEqual(await gate.projectOf(join(work, ".git")), { ok: true, real: join(work, ".git"), root: work, projectId: workAdded.project.id });
  // Bez rejestru ten sam katalog trafia w najbliższy korzeń git.
  const bare = rig(t, { home });
  assert.deepEqual(await bare.gate.projectOf(deep), { ok: true, real: deep, root: deep, projectId: projectIdFor(deep) });
});

test("W9(e) podkatalog repo spoza rejestru → root = korzeń git (.git katalog albo plik), dowiązanie przez realpath; .git w $HOME pomijany", async (t) => {
  const { base, home } = await tmpHome(t);
  const repo = join(home, "code", "repo");
  await mkdir(join(repo, "a", "b"), { recursive: true });
  await mkdir(join(repo, ".git"));
  const wt = join(home, "code", "wt");
  await mkdir(join(wt, "pkg"), { recursive: true });
  await writeFile(join(wt, ".git"), "gitdir: /elsewhere/.git/worktrees/wt\n");
  await mkdir(join(home, ".git"));
  const loose = join(home, "loose", "x");
  await mkdir(loose, { recursive: true });
  await symlink(join(repo, "a"), join(home, "link"));
  const registry = new ProjectRegistry(join(base, "projects.json"), { home });
  await registry.load();
  const { gate } = rig(t, { home, projects: () => registry });
  assert.deepEqual(await gate.projectOf(join(repo, "a", "b")), { ok: true, real: join(repo, "a", "b"), root: repo, projectId: projectIdFor(repo) });
  assert.deepEqual(await gate.projectOf(join(wt, "pkg")), { ok: true, real: join(wt, "pkg"), root: wt, projectId: projectIdFor(wt) });
  assert.deepEqual(await gate.projectOf(loose), { ok: true, real: loose, root: loose, projectId: projectIdFor(loose) },
    "repo w samym $HOME (dotfiles) nie staje się korzeniem projektu");
  assert.deepEqual(await gate.projectOf(join(home, "link")), { ok: true, real: join(repo, "a"), root: repo, projectId: projectIdFor(repo) });
});

test("W9(e) pamięć korzeni git: drugi odczyt bez stat, TTL 10 min, ≤500 pozycji (od najstarszych)", async (t) => {
  const { home } = await tmpHome(t);
  const repo = join(home, "repo");
  await mkdir(join(repo, "a", "b"), { recursive: true });
  await mkdir(join(repo, ".git"));
  const calls: string[] = [];
  const { gate, advance } = rig(t, { home, stat: (p) => { calls.push(p); return fsStat(p); } });
  const sub = join(repo, "a", "b");
  assert.equal((await gate.projectOf(sub)).ok, true);
  assert.deepEqual(calls, [join(sub, ".git"), join(repo, "a", ".git"), join(repo, ".git")]);
  await gate.projectOf(sub);
  await gate.projectOf(join(repo, "a"));
  assert.equal(calls.length, 3, "katalogi z pamięci");
  advance(GATE_GIT_CACHE_TTL_MS + 1);
  await gate.projectOf(sub);
  assert.equal(calls.length, 6, "po TTL — od nowa");
  // Pojemność: sztuczny realpath (tożsamość) i stat bez plików w wirtualnym $HOME.
  const statCalls: string[] = [];
  const v = rig(t, { home: "/vh", realpath: async (p) => p, stat: async (p) => { statCalls.push(p); throw Object.assign(new Error("x"), { code: "ENOENT" }); } });
  for (let i = 0; i <= GATE_GIT_CACHE_MAX; i++) await v.gate.projectOf(`/vh/d${i}`);
  const before = statCalls.length;
  await v.gate.projectOf(`/vh/d${GATE_GIT_CACHE_MAX}`);
  assert.equal(statCalls.length, before, "najnowszy w pamięci");
  await v.gate.projectOf("/vh/d0");
  assert.equal(statCalls.length, before + 1, "najstarszy wypadł z pamięci");
});

test("spięcie z RoutineHistory: projectOf jako resolveProject, admit = record → wpis z korzeniem git; $HOME → not-a-project", async (t) => {
  const { base, home } = await tmpHome(t);
  const repo = join(home, "code", "zgloszenia");
  await mkdir(join(repo, "src"), { recursive: true });
  await mkdir(join(repo, ".git"));
  let history!: RoutineHistory;
  const { gate } = rig(t, { home, admit: (i) => history.record(i) });
  history = new RoutineHistory({ file: join(base, "dir", "history.jsonl"), enabled: () => true, resolveProject: gate.projectOf, now: () => T0 });
  await history.load();
  gate.onSessionStart(start(SID));
  gate.onPrompt(prompt(SID, TEXT, join(repo, "src")));
  gate.onSessionStart(start(sidOf(2)));
  gate.onPrompt(prompt(sidOf(2), TEXT, home));
  await history.flush();
  const entries = history.entries();
  assert.equal(entries.length, 1);
  assert.equal(entries[0].src, "hook");
  assert.equal(entries[0].sid, SID);
  assert.equal(entries[0].root, repo);
  assert.equal(entries[0].projectId, projectIdFor(repo));
  assert.equal(entries[0].text, TEXT);
  assert.equal(history.stats().skipped["not-a-project"], 1);
  assert.equal(history.hasSid(SID), true);
  await history.close();
});
