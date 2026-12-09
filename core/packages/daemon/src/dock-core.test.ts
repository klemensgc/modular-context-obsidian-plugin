/** DockCore (krok 8): FakeHost zapisuje wywołania i daje kontrolowane fakty; źródła są atrapami. */
import test from "node:test";
import assert from "node:assert/strict";
import { DockCore, type DockCoreDeps } from "./dock-core";
import type { CommanderOptions, Commander } from "./core/commander";
import { ProcTable } from "./proc-table";
import { SessionStore } from "./session-store";
import { agent, baseFixture, coreFromFixture, JUDGE_DIR, NOW, transcript, verdict, VAULT } from "./testing/fixtures";
import type { DockFixture } from "./testing/legacy-collect";
import { FakeHost } from "./testing/fake-host";

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const B = "bbbbbbbb-1111-4222-8333-000000000002";
const C = "cccccccc-1111-4222-8333-000000000003";
const Z = "dddddddd-1111-4222-8333-000000000004";
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function until(check: () => boolean, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (check()) return; await sleep(2); }
  assert.fail("warunek nie spełniony w czasie");
}

/** Jeden widok, terminal 1 (pty 101) z claude A bezczynnym przy pustym prompcie. */
function readyFx(over: Partial<DockFixture> = {}): DockFixture {
  const tA = transcript({ mtime: NOW - 30_000, firstUser: "Plan", lastAssistant: "Mam kontynuować?", question: "Mam kontynuować?", turns: 2, lastEvent: "assistant-text" });
  return baseFixture("ready", {
    claude: [agent({ sessionId: A, pid: 1001, status: "idle" })],
    transcripts: { [A]: tA },
    hosts: { 1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 1000, 101, 50] } },
    descendants: { "1001>101": true },
    views: [{ viewNo: 1, active: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1", editorEmpty: true, recent: ["❯", "Mam kontynuować?"] }] }],
    ...over,
  });
}
/** Werdykt z bezpiecznym nudge dla A. */
function withNudge(fx: DockFixture, text = "tak"): DockFixture {
  fx.master = { judge: true, nudges: true };
  fx.verdicts[A] = verdict("needs_decision", fx.transcripts[A], { question: "Mam kontynuować?", now: "Pyta o zgodę.", nudge: text });
  return fx;
}
const rowOf = (core: DockCore, id: string) => core.listAgents().find((a) => a.id === id);

// ── id wiersza, where, terminalIndex ──────────────────────────────────────────

test("id wiersza p:<view.index>:<termNo>, where z jednym i dwoma widokami, terminalIndex z pozycji wśród żywych", async (t) => {
  const fx = baseFixture("id", {
    claude: [agent({ sessionId: A, pid: 1001, name: "", cwd: "/Users/x/projects/app" })],
    transcripts: { [A]: transcript() },
    hosts: { 1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 302] } },
    views: [
      { viewNo: 7, sessions: [{ id: 4, pid: 201, cwd: VAULT, name: "zsh 4" }] },
      { viewNo: 9, sessions: [{ id: 1, pid: 301, cwd: VAULT, name: "zsh 1", destroyed: true }, { id: 2, pid: 302, cwd: VAULT, name: "zsh 2" }] },
    ],
  });
  const { core } = await coreFromFixture(fx);
  t.after(() => core.stop());
  const ids = core.listAgents().map((a) => [a.id, a.where, a.name]);
  assert.deepEqual(ids, [
    ["p:0:4", "Obsidian 1 · terminal 1/1", "zsh 4"],
    // Pozycja 1/1 wśród żywych (zniszczony terminal się nie liczy); nazwa zastępcza z tej pozycji.
    ["p:1:2", "Obsidian 2 · terminal 1/1", "app · terminal 1"],
  ]);
  fx.views.pop();
  assert.equal(core.listAgents()[0].where, "Obsidian · terminal 1/1");
});

// ── wiązanie sesji z terminalem ───────────────────────────────────────────────

const PS = [
  "   50     1 ??       Ss   10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  101    50 ttys001  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
  " 1000   101 ttys001  Ss   01:00 -zsh",
  ` 1001  1000 ttys001  S+   01:00 /Users/x/.local/bin/claude --session-id ${A}`,
  ` 1002  1000 ttys001  S+   00:30 /Users/x/.local/bin/claude`,
  "  104    50 ttys004  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
  " 1040   104 ttys004  Ss   01:00 -zsh",
  ` 1041  1040 ttys004  S+   00:01 /Users/x/.local/bin/claude --session-id ${C}`,
].join("\n");

test("pinning: ProcTable zna pid → potomek ptyPid; pierwszy sid na terminal wygrywa; reszta jako c:", async (t) => {
  const fx = baseFixture("pin", {
    claude: [agent({ sessionId: A, pid: 1001 }), agent({ sessionId: B, pid: 1002 })],
    transcripts: { [A]: transcript(), [B]: transcript() },
    views: [{ viewNo: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1" }] }],
  });
  const procTable = new ProcTable({ run: async () => PS });
  const { core } = await coreFromFixture(fx, { procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  const rows = core.listAgents();
  assert.equal(rows.find((a) => a.id === "p:0:1")?.sessionId, A);
  assert.ok(rows.some((a) => a.id === `c:${B}`), "drugi claude pod tym samym PTY zostaje wierszem c:");
});

test("pinning: ProcTable nie zna pid (świeży proces) → fallback do hostOf", async (t) => {
  const fx = baseFixture("fallback", {
    claude: [agent({ sessionId: B, pid: 2001 })],
    transcripts: { [B]: transcript() },
    hosts: { 2001: { app: "Obsidian", appPath: null, tty: null, chain: [2001, 2000, 101] } },
    views: [{ viewNo: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1" }] }],
  });
  const procTable = new ProcTable({ run: async () => PS });
  const { core } = await coreFromFixture(fx, { procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  assert.equal(procTable.ok, true);
  assert.equal(rowOf(core, "p:0:1")?.sessionId, B);
  assert.equal(rowOf(core, `c:${B}`), undefined, "bez podwójnego wiersza c: + p:");
});

// Tabela procesów bez żadnego agenta (tylko helpery PTY i powłoki).
const PS_NO_AGENTS = PS.split("\n").filter((l) => !l.includes("claude")).join("\n");

// Terminal 1 (pty 101) ze zwykłym `claude` bez sid w argv (pid 1001); terminal 3 (pty 104) z claude C.
const PS_PLAIN = [
  "   50     1 ??       Ss   10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  101    50 ttys001  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
  " 1000   101 ttys001  Ss   01:00 -zsh",
  " 1001  1000 ttys001  S+   01:00 /Users/x/.local/bin/claude",
  "  104    50 ttys004  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
  " 1040   104 ttys004  Ss   01:00 -zsh",
  ` 1041  1040 ttys004  S+   00:01 /Users/x/.local/bin/claude --session-id ${C}`,
].join("\n");

test("wiązanie (b): hook z MC_TERMINAL_ID tylko z dowodem życia — żywy pid pod tym PTY; ended, bez pid i obcy pid pomijane", async (t) => {
  const fx = baseFixture("hooks", {
    views: [{ viewNo: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1" }, { id: 3, pid: 104, cwd: VAULT, name: "zsh 3" }] }],
  });
  const sessions = new SessionStore();
  const procTable = new ProcTable({ run: async () => PS_PLAIN });
  const { core } = await coreFromFixture(fx, { sessions, procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  const term = { mcTerminalId: "obsidian:1:1" };
  sessions.dispatch({ kind: "session.start", sid: A, agent: "claude", at: NOW - 5_000, cwd: VAULT, source: "startup", terminal: term });
  // Bez pid (zwykłe `claude`, którego `claude agents` jeszcze nie pokazuje) rekord niczego nie dowodzi.
  assert.equal(rowOf(core, "p:0:1")?.sessionId ?? null, null);
  sessions.dispatch({ kind: "proc.sync", at: NOW, sessions: [{ sid: A, pid: 1001, tty: "ttys001" }] });
  assert.equal(rowOf(core, "p:0:1")?.sessionId, A, "pid 1001 żyje pod pty 101");
  // Nowszy rekord z tym samym MC_TERMINAL_ID, ale bez pid (np. claude padł bez SessionEnd) → pomijany.
  sessions.dispatch({ kind: "session.start", sid: B, agent: "claude", at: NOW - 1_000, cwd: VAULT, source: "startup", terminal: term });
  assert.equal(rowOf(core, "p:0:1")?.sessionId, A);
  // Podproces z odziedziczonym MC_TERMINAL_ID, którego pid żyje pod innym PTY → pomijany.
  sessions.dispatch({ kind: "proc.sync", at: NOW, sessions: [{ sid: A, pid: 1001, tty: "ttys001" }, { sid: B, pid: 1041, tty: "ttys004" }] });
  assert.equal(rowOf(core, "p:0:1")?.sessionId, A);
  sessions.dispatch({ kind: "session.end", sid: A, agent: "claude", at: NOW, reason: "exit" });
  assert.equal(rowOf(core, "p:0:1")?.sessionId ?? null, null);
});

test("wiązanie (b): rekord odtworzony z dysku, rekord z innego okna i martwy pid nie wiążą terminala", async (t) => {
  const fx = baseFixture("hooks-restored", {
    views: [{ viewNo: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1" }] }],
  });
  const sessions = new SessionStore();
  const procTable = new ProcTable({ run: async () => PS_PLAIN });
  const { core } = await coreFromFixture(fx, { sessions, procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  // Terminal sprzed restartu Obsidiana z tym samym identyfikatorem: faza working, lastHookAt świeży.
  sessions.dispatch({ kind: "restore", at: NOW, snapshot: { rev: 3, sessions: [{
    sid: A, agent: "claude", cwd: VAULT, phase: "working", lastHookAt: NOW - 60_000, lastEventAt: NOW - 60_000, startedAt: NOW - 3_600_000,
    terminal: { mcTerminalId: "obsidian:1:1" },
  }] } } as any);
  assert.equal(sessions.state.sessions[A].phaseSrc, "restored");
  // Nawet gdy argv/proc.sync dałoby mu pid pod tym PTY, rekord z dysku nie wiąże terminala.
  assert.equal(rowOf(core, "p:0:1")?.sessionId ?? null, null);
  // Drugie okno vaulta: inny znacznik instancji w MC_TERMINAL_ID.
  sessions.dispatch({ kind: "session.start", sid: B, agent: "claude", at: NOW - 1_000, cwd: VAULT, source: "startup", terminal: { mcTerminalId: "obsidian:other:1:1" } });
  sessions.dispatch({ kind: "proc.sync", at: NOW, sessions: [{ sid: B, pid: 1001, tty: "ttys001" }] });
  assert.equal(rowOf(core, "p:0:1")?.sessionId ?? null, null);
  // Martwy pid (brak w tabeli procesów i w hostOf) nie jest dowodem życia.
  sessions.dispatch({ kind: "session.start", sid: Z, agent: "claude", at: NOW - 500, cwd: VAULT, source: "startup", terminal: { mcTerminalId: "obsidian:1:1" } });
  sessions.dispatch({ kind: "proc.sync", at: NOW, sessions: [{ sid: B, pid: 1001, tty: "ttys001" }, { sid: Z, pid: 9999, tty: "ttys001" }] });
  assert.equal(rowOf(core, "p:0:1")?.sessionId ?? null, null);
});

test("faza z hooków liczy się tylko dla żywej sesji: proces zniknął bez SessionEnd → stara logika", async (t) => {
  const tA = transcript({ mtime: NOW - 30_000, firstUser: "Plan", lastAssistant: "Mam kontynuować?", question: "Mam kontynuować?", turns: 2, lastEvent: "assistant-text" });
  const mk = () => baseFixture("hook-dead", {
    claude: [agent({ sessionId: A, pid: 1001, status: "idle" })],
    transcripts: { [A]: tA },
    hosts: { 1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 1000, 101, 50] } },
    views: [{ viewNo: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1", claudeSessionId: A }] }],
  });
  const fx = mk();
  const sessions = new SessionStore();
  const { core } = await coreFromFixture(fx, { sessions });
  t.after(() => core.stop());
  // Hook: tura trwa (nowszy niż mtime transkryptu).
  sessions.dispatch({ kind: "session.start", sid: A, agent: "claude", at: NOW - 40_000, cwd: VAULT, source: "startup" });
  sessions.dispatch({ kind: "prompt", sid: A, agent: "claude", at: NOW - 29_000 } as any);
  assert.equal(sessions.state.sessions[A].phase, "working");
  assert.equal(rowOf(core, "p:0:1")?.group, "working", "żywa sesja (pid w świeżym feedzie) → faza z hooka");
  // kill -9: proces znika z `claude agents`, transkrypt stoi, rekord zostaje w working na zawsze.
  fx.claude = [];
  const base = mk();
  base.claude = [];
  const { core: plain } = await coreFromFixture(base);
  t.after(() => plain.stop());
  const expected = rowOf(plain, "p:0:1");
  const got = rowOf(core, "p:0:1");
  assert.equal(got?.sessionId, A, "wiersz nadal związany przez boundSessionId");
  assert.equal(got?.group, expected?.group);
  assert.notEqual(got?.group, "working");
  // Nieświeży feed też nie jest dowodem życia.
  fx.claude = mk().claude;
  fx.lastSuccessAt = NOW - 60_000;
  assert.notEqual(rowOf(core, "p:0:1")?.group, "working");
});

test("wiązanie (c): argv `claude --session-id` pod PTY przed `claude agents`; (d): boundSessionId", async (t) => {
  const fx = baseFixture("argv", {
    transcripts: { [C]: transcript(), [Z]: transcript() },
    views: [{ viewNo: 1, sessions: [{ id: 4, pid: 104, cwd: VAULT, name: "zsh 4" }, { id: 5, pid: 105, cwd: VAULT, name: "zsh 5", claudeSessionId: Z }] }],
  });
  const procTable = new ProcTable({ run: async () => PS });
  const { core } = await coreFromFixture(fx, { procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  assert.equal(rowOf(core, "p:0:4")?.sessionId, C);
  assert.equal(rowOf(core, "p:0:5")?.sessionId, Z);
});

test("wiązanie (c): claude zagnieżdżony w innym agencie i argv wbrew boundSessionId nie wiążą terminala", async (t) => {
  const PS_NESTED = [
    "   50     1 ??       Ss   10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
    "  101    50 ttys001  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
    " 1000   101 ttys001  Ss   01:00 -zsh",
    " 1001  1000 ttys001  S+   01:00 /Users/x/.local/bin/claude",
    ` 1005  1001 ttys001  S+   00:05 /Users/x/.local/bin/claude --session-id ${B}`,
    "  104    50 ttys004  Ss   01:00 /usr/bin/python3 /x/pty-helper.py",
    " 1040   104 ttys004  Ss   01:00 -zsh",
    ` 1041  1040 ttys004  S+   00:01 /Users/x/.local/bin/claude -r ${C}`,
  ].join("\n");
  const fx = baseFixture("argv-nested", {
    transcripts: { [B]: transcript(), [C]: transcript(), [Z]: transcript() },
    views: [{ viewNo: 1, sessions: [
      { id: 1, pid: 101, cwd: VAULT, name: "zsh 1", claudeSessionId: A },
      { id: 4, pid: 104, cwd: VAULT, name: "zsh 4", claudeSessionId: Z },
    ] }],
  });
  fx.transcripts[A] = transcript();
  const procTable = new ProcTable({ run: async () => PS_NESTED });
  const { core } = await coreFromFixture(fx, { procTable });
  t.after(() => core.stop());
  await procTable.refresh();
  // claude B uruchomiony przez claude w terminalu (skrypt, workflow) to nie sesja terminala.
  assert.equal(rowOf(core, "p:0:1")?.sessionId, A);
  // `claude -r C` sforkował się w Z (binder już to wie) → zostaje Z.
  assert.equal(rowOf(core, "p:0:4")?.sessionId, Z);
});

test("sesje nadzorcy (judge.dir) i Glauki (commander.cwd) nie trafiają na tablicę", async (t) => {
  const fx = readyFx({ commanderCwd: "/tmp/glauka" });
  fx.claude.push(agent({ sessionId: B, pid: 3001, cwd: JUDGE_DIR }), agent({ sessionId: C, pid: 3002, cwd: "/tmp/glauka" }));
  fx.hosts[3001] = { app: "Obsidian", appPath: null, tty: null, chain: [3001, 101] };
  const { core } = await coreFromFixture(fx);
  t.after(() => core.stop());
  const rows = core.listAgents();
  assert.deepEqual(rows.map((a) => [a.id, a.sessionId]), [["p:0:1", A]]);
  const cli = await core.cliSessions();
  assert.deepEqual(cli.map((s) => s.sid), [A]);
});

// ── nudge ─────────────────────────────────────────────────────────────────────

test("nudge: plan → po odliczaniu typeText + submit; ten sam stan nigdy drugi raz; lastNudge", async (t) => {
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx, { nudgeDelayMs: 20 });
  t.after(() => core.stop());
  const row = rowOf(core, "p:0:1")!;
  assert.deepEqual(row.nudge, { text: "tak", fireAt: NOW + 20 });
  await until(() => host.ops("submit").length === 1);
  assert.deepEqual(host.ops("type").map((c) => [c.termId, c.text, c.mode]), [["obsidian:1:1", "tak", "nudge"]]);
  const after = rowOf(core, "p:0:1")!;
  assert.equal(after.nudge, null);
  assert.deepEqual(after.lastNudge, { text: "tak", at: NOW });
  await sleep(40);
  assert.equal(host.ops("type").length, 1);
});

test("nudge: cancel; NUDGE_DENY; za długi tekst; otwarta decyzja (hasPending) → bez planu", async (t) => {
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx, { nudgeDelayMs: 20 });
  t.after(() => core.stop());
  assert.ok(rowOf(core, "p:0:1")!.nudge);
  assert.equal(await core.nudgeAction("p:0:1", "cancel"), true);
  assert.equal(rowOf(core, "p:0:1")!.nudge, null, "anulowany stan nie wraca");
  await sleep(40);
  assert.equal(host.ops("type").length, 0);
  for (const [nudge, extra] of [["wypchnij na prod", {}], ["x".repeat(41), {}], ["tak", { pending: [A] }]] as const) {
    const f2 = withNudge(readyFx(extra as Partial<DockFixture>), nudge);
    const { core: c2 } = await coreFromFixture(f2, { nudgeDelayMs: 20 });
    assert.equal(rowOf(c2, "p:0:1")!.nudge, null, nudge);
    if (f2.pending.length) assert.equal(rowOf(c2, "p:0:1")!.canPrompt, false);
    c2.stop();
  }
});

test("nudge: wyłączenie master.nudges kasuje timery; stop() też", async (t) => {
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx, { nudgeDelayMs: 20 });
  t.after(() => core.stop());
  assert.ok(rowOf(core, "p:0:1")!.nudge);
  await core.setMaster({ nudges: false });
  await sleep(40);
  assert.equal(host.ops("type").length, 0);
  const f2 = withNudge(readyFx());
  const { core: c2, host: h2 } = await coreFromFixture(f2, { nudgeDelayMs: 20 });
  assert.ok(rowOf(c2, "p:0:1")!.nudge);
  c2.stop();
  await sleep(40);
  assert.equal(h2.ops("type").length, 0);
});

test("nudge trafia do termId z chwili planu mimo zmiany kolejności liści", async (t) => {
  const fx = withNudge(readyFx());
  fx.views.unshift({ viewNo: 5, sessions: [{ id: 1, pid: 501, cwd: VAULT, name: "zsh 1" }] });
  const { core, host } = await coreFromFixture(fx, { nudgeDelayMs: 30 });
  t.after(() => core.stop());
  assert.ok(rowOf(core, "p:1:1")!.nudge);
  fx.views.reverse(); // teraz terminal z claude to p:0:1
  await until(() => host.ops("submit").length === 1);
  assert.equal(host.ops("type")[0].termId, "obsidian:1:1");
});

// ── wysyłka dwufazowa ─────────────────────────────────────────────────────────

test("wysyłka: klawisz użytkownika między fazami (inputRev) → release, bez submit", async (t) => {
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx);
  t.after(() => core.stop());
  rowOf(core, "p:0:1");
  host.onTyped = () => { fx.views[0].sessions[0].inputRev = 1; };
  assert.equal(await core.nudgeAction("p:0:1", "now"), false);
  assert.equal(host.ops("type").length, 1);
  assert.equal(host.ops("submit").length, 0);
  assert.equal(host.ops("release").length, 1);
});

test("wysyłka: nowy stan transkryptu w trakcie echa → release bez \\r; stop() w trakcie echa → cancelled", async (t) => {
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx);
  t.after(() => core.stop());
  rowOf(core, "p:0:1");
  host.manualEcho = true;
  const sent = core.nudgeAction("p:0:1", "now");
  await until(() => host.pendingEchoes === 1);
  fx.transcripts[A] = { ...fx.transcripts[A]!, mtime: NOW - 10 };
  host.flushEcho();
  assert.equal(await sent, false);
  assert.equal(host.ops("submit").length, 0);
  assert.equal(host.ops("release").length, 1);

  const f2 = withNudge(readyFx());
  const { core: c2, host: h2 } = await coreFromFixture(f2);
  rowOf(c2, "p:0:1");
  h2.manualEcho = true;
  const s2 = c2.nudgeAction("p:0:1", "now");
  await until(() => h2.pendingEchoes === 1);
  c2.stop();
  assert.equal(await s2, false);
  assert.equal(h2.ops("submit").length, 0);
  assert.ok(h2.ops("cancel").length >= 1);
});

test("wysyłka: równoległa na ten sam terminal → odmowa; Glauka (commander) nie pisze lastNudge", async (t) => {
  let captured: CommanderOptions | null = null;
  const fx = withNudge(readyFx());
  const { core, host } = await coreFromFixture(fx, {
    commanderFactory: (o) => { captured = o; return { cwd: null, close: () => undefined } as unknown as Commander; },
  });
  t.after(() => core.stop());
  rowOf(core, "p:0:1");
  host.manualEcho = true;
  const first = core.nudgeAction("p:0:1", "now");
  await until(() => host.pendingEchoes === 1);
  const second = await captured!.deliver("p:0:1", A, "Zrób przegląd.");
  assert.equal(second.ok, false);
  assert.equal(second.message, "Terminal nie jest gotowy: agent pracuje, czeka na decyzję, ma szkic lub utracił połączenie z tablicą.");
  assert.equal(host.ops("type").length, 1);
  host.flushEcho();
  assert.equal(await first, true);
  // Glauka: nowy stan transkryptu (po nudge), prompt wysłany, lastNudge zostaje z nudge.
  fx.transcripts[A] = { ...fx.transcripts[A]!, mtime: NOW - 5 };
  host.manualEcho = false;
  const ok = await captured!.deliver("p:0:1", A, "Zrób przegląd.");
  assert.deepEqual(ok, { ok: true, message: "Prompt wysłany do terminala." });
  assert.equal(host.ops("type")[1].mode, "commander");
  assert.deepEqual(rowOf(core, "p:0:1")!.lastNudge, { text: "tak", at: NOW });
});

test("commander: deliver przy !canPrompt i po nieudanym Enter — komunikaty dosłownie", async (t) => {
  let captured: CommanderOptions | null = null;
  const fx = readyFx();
  fx.views[0].sessions[0].editorEmpty = false;
  const { core, host } = await coreFromFixture(fx, {
    commanderFactory: (o) => { captured = o; return { cwd: null, close: () => undefined } as unknown as Commander; },
  });
  t.after(() => core.stop());
  assert.deepEqual(await captured!.deliver("p:0:1", A, "Hej"), { ok: false, message: "Terminal nie jest gotowy: agent pracuje, czeka na decyzję, ma szkic lub utracił połączenie z tablicą." });
  assert.equal((await captured!.deliver("p:0:1", B, "Hej")).ok, false, "inna sesja");
  fx.views[0].sessions[0].editorEmpty = true;
  // Szkic zmieniony po wklejeniu: host nie potwierdza tekstu → bez Entera.
  host.onTyped = () => { fx.views[0].sessions[0].draft = "Hej i coś jeszcze"; };
  assert.deepEqual(await captured!.deliver("p:0:1", A, "Hej"), { ok: false, message: "Nie wysłano Enter. Stan terminala się zmienił lub nie można potwierdzić całego tekstu. Otwórz terminal i sprawdź szkic." });
  assert.equal(host.ops("submit").length, 1);
  assert.equal(captured!.listAgents().length, 1, "listAgents Glauki = collect (bez zamkniętych)");
  // Superagent = model widgetu (16.11): ten sam zbiór „moich” co pole `mine` w GET /api/agents.
  const rows = captured!.listAgents();
  assert.deepEqual(captured!.mine?.(rows), core.mineView(rows), "mine Glauki = mineView demona");
});

// ── retry ─────────────────────────────────────────────────────────────────────

function netFx(over: Partial<DockFixture> = {}): DockFixture {
  const fx = readyFx(over);
  fx.transcripts[A] = transcript({ mtime: NOW - 30_000, firstUser: "Plan", error: "API Error: Connection error.", networkError: true, turns: 1, lastEvent: "error" });
  return fx;
}

test("retry: tylko przy networkError i połączeniu online ≤45 s; dockRetried przed wysyłką", async (t) => {
  const fx = netFx();
  const { core, host } = await coreFromFixture(fx);
  t.after(() => core.stop());
  assert.equal(rowOf(core, "p:0:1")!.canRetry, true);
  host.manualEcho = true;
  const pending = core.retryAgents(["p:0:1"]);
  await until(() => host.pendingEchoes === 1);
  assert.equal(rowOf(core, "p:0:1")!.canRetry, false, "w trakcie wysyłki i po niej ten stan nie jest już do ponowienia");
  host.flushEcho();
  assert.deepEqual(await pending, { ok: true, results: [{ id: "p:0:1", ok: true }] });
  assert.equal(host.ops("type")[0].text, "kontynuuj");
  assert.equal(rowOf(core, "p:0:1")!.lastNudge?.text, "kontynuuj");
  host.manualEcho = false;
  assert.deepEqual(await core.retryAgents(["p:0:1"]), { ok: false, results: [{ id: "p:0:1", ok: false, error: "Ta sesja wymaga otwarcia terminala." }] });

  for (const over of [{ connection: { ...fx.connection, checkedAt: NOW - 46_000 } }, { connection: { ...fx.connection, online: null } }]) {
    const { core: c2 } = await coreFromFixture(netFx(over));
    assert.equal(rowOf(c2, "p:0:1")!.canRetry, false);
    c2.stop();
  }
  const { core: c3 } = await coreFromFixture(readyFx());
  assert.equal(rowOf(c3, "p:0:1")!.canRetry, false, "bez błędu sieci");
  c3.stop();
});

// ── resume ────────────────────────────────────────────────────────────────────

function closedFx(name = "Old refactor"): DockFixture {
  return readyFx({
    transcripts: { ...readyFx().transcripts, [Z]: transcript() },
    registry: { [Z]: { id: `c:${Z}`, name, cwd: "/Users/x/projects/old", kind: "interactive", topic: null, report: null,
      where: "Obsidian · terminal 2/3", model: "", glyphSvg: "", lastActive: NOW - 7_200_000, firstSeen: NOW - 9_000_000, lastSeen: NOW - 7_000_000, closedAt: NOW - 7_000_000 } },
  });
}
const fsWith = (files: string[], dirs: string[]) => ({ exists: async (p: string) => files.some((f) => p.endsWith(f)), isDir: async (p: string) => dirs.includes(p) });

test("resume: 409 dla żywej sesji i podwójnego tapnięcia; 404 bez transkryptu i bez folderu", async (t) => {
  const fx = closedFx();
  const { core, host } = await coreFromFixture(fx, { fs: fsWith([`${Z}.jsonl`], ["/Users/x/projects/old"]) });
  t.after(() => core.stop());
  assert.deepEqual(await core.resumeAgent("p:0:1"), { ok: false, status: 409, error: "This session is still open." });
  assert.deepEqual(await core.resumeAgent(`c:${A}`), { ok: false, status: 409, error: "This session is still open." });
  assert.deepEqual(await core.resumeAgent("c:nieznana-sesja"), { ok: false, status: 404, error: "The session transcript no longer exists." });
  let release!: () => void;
  const orig = host.openResume.bind(host);
  host.openResume = async (req) => { await new Promise<void>((r) => { release = r; }); return orig(req); };
  const first = core.resumeAgent(`c:${Z}`);
  await until(() => !!release);
  assert.deepEqual(await core.resumeAgent(`c:${Z}`), { ok: false, status: 409, error: "This session is already being resumed." });
  release();
  assert.deepEqual(await first, { ok: true, terminal: 3, id: "p:0:99" });

  const { core: c2 } = await coreFromFixture(closedFx(), { fs: fsWith([], ["/Users/x/projects/old"]) });
  assert.deepEqual(await c2.resumeAgent(`c:${Z}`), { ok: false, status: 404, error: "The session transcript no longer exists." });
  c2.stop();
  const { core: c3 } = await coreFromFixture(closedFx(), { fs: fsWith([`${Z}.jsonl`], []) });
  assert.deepEqual(await c3.resumeAgent(`c:${Z}`), { ok: false, status: 404, error: "The session folder no longer exists." });
  c3.stop();
  assert.deepEqual(await core.resumeAgent("x:1"), { ok: false, status: 404, error: "Unknown session." });
});

test("resume: prawdziwy tytuł idzie do hosta, zastępczy nie; markResumed po ok; błąd hosta przechodzi dalej", async (t) => {
  const fs = fsWith([`${Z}.jsonl`], ["/Users/x/projects/old"]);
  const { core, host, registry } = await coreFromFixture(closedFx(), { fs });
  t.after(() => core.stop());
  assert.equal((await core.resumeAgent(`c:${Z}`)).ok, true);
  assert.deepEqual(host.ops("resume")[0], { op: "resume", sessionId: Z, cwd: "/Users/x/projects/old", title: "Old refactor" });
  assert.equal(registry.get(Z)?.closedAt, null);

  const { core: c2, host: h2, registry: r2 } = await coreFromFixture(closedFx("old · terminal 2"), { fs });
  h2.resumeResult = { ok: false, status: 500, error: "Resume needs Claude Code as the AI provider." };
  assert.deepEqual(await c2.resumeAgent(`c:${Z}`), { ok: false, status: 500, error: "Resume needs Claude Code as the AI provider." });
  assert.equal("title" in h2.ops("resume")[0], false);
  assert.notEqual(r2.get(Z)?.closedAt, null, "bez markResumed przy błędzie");
  c2.stop();
});

// ── focus ─────────────────────────────────────────────────────────────────────

test("focus: seen ustawiane (done → idle), gone, attach → opened, zewnętrzna aplikacja przez focusHost", async (t) => {
  const fx = readyFx();
  fx.claude[0] = agent({ sessionId: A, pid: 1001, status: "idle", state: "done" });
  fx.transcripts[A] = transcript({ mtime: NOW - 60_000, firstUser: "x", lastAssistant: "Gotowe.", turns: 1, lastEvent: "assistant-text" });
  fx.claude.push(agent({ sessionId: B, pid: 4001, kind: "background", shortId: "1a2b3c4d", name: "nightly" }), agent({ sessionId: C, pid: 5001 }));
  fx.hosts[5001] = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [5001, 5000] };
  const focused: unknown[] = [];
  const { core, host } = await coreFromFixture(fx, { focusHost: (h) => { focused.push(h); return true; } });
  t.after(() => core.stop());
  assert.equal(rowOf(core, "p:0:1")!.group, "done");
  assert.equal(await core.focusAgent("p:0:1"), "focused");
  assert.deepEqual(host.ops("focus").map((c) => c.termId), ["obsidian:1:1"]);
  assert.equal(rowOf(core, "p:0:1")!.group, "idle", "obejrzany po zakończeniu");
  assert.equal(await core.focusAgent("p:0:9"), "gone");
  assert.equal(await core.focusAgent(`c:${A}`), "focused", "c: przypięty łańcuchem do terminala");
  assert.equal(host.ops("focus").length, 2);
  assert.equal(await core.focusAgent(`c:${B}`), "opened");
  assert.deepEqual(host.ops("attach")[0], { op: "attach", sessionId: B, shortId: "1a2b3c4d", name: "nightly" });
  host.attachResult = { ok: false, status: 404, error: "no view" };
  assert.equal(await core.focusAgent(`c:${B}`), "focused", "bez widoku → aplikacja-gospodarz");
  host.attachResult = { ok: false, status: 500, error: "limit" };
  assert.equal(await core.focusAgent(`c:${B}`), "elsewhere");
  assert.equal(await core.focusAgent(`c:${C}`), "focused");
  assert.deepEqual(focused.at(-1), fx.hosts[5001]);
  assert.equal(await core.focusAgent("c:nieznana-sesja-x"), "gone");
});

/** Atrapa Terminal.app: zapis wywołań, wyniki sterowane z testu. */
function fakeTerminalApp() {
  const calls: { op: string; arg: string }[] = [];
  const ta = {
    lastTcc: "not-checked" as const,
    focusResult: "focused" as "focused" | "mismatch" | "notfound" | "tcc" | "error" | "timeout" | "not-running",
    openResult: { ok: true, tty: "/dev/ttys099" } as { ok: true; tty: string | null } | { ok: false; error: "tcc" },
    calls,
    listTabs: async () => ({ ok: true as const, tabs: [] }),
    readTab: async () => ({ ok: false as const, error: "notfound" as const }),
    sendToTab: async () => "notfound" as const,
    probeTcc: async () => "ok" as const,
    focusTab: async (tty: string) => { calls.push({ op: "focus", arg: tty }); return ta.focusResult; },
    openInNewWindow: async (cmd: string) => { calls.push({ op: "open", arg: cmd }); return ta.openResult; },
  };
  return ta;
}

test("krok 11 focus: sesja w Terminal.app → focusTab(tty), nie focusHost; notfound/tcc → elsewhere; iTerm dalej przez focusHost", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: C, pid: 5001 }), agent({ sessionId: Z, pid: 6001 }));
  fx.hosts[5001] = { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys004", chain: [5001, 5000] };
  fx.hosts[6001] = { app: "iTerm", appPath: "/Applications/iTerm.app", tty: "/dev/ttys007", chain: [6001, 6000] };
  const ta = fakeTerminalApp();
  const focused: unknown[] = [];
  const { core } = await coreFromFixture(fx, { terminalApp: ta, focusHost: (h) => { focused.push(h); return true; } });
  t.after(() => core.stop());
  assert.equal(await core.focusAgent(`c:${C}`), "focused");
  assert.deepEqual(ta.calls, [{ op: "focus", arg: "/dev/ttys004" }]);
  assert.equal(focused.length, 0, "Terminal.app nie idzie przez focusHost (stary osascript po windows)");
  ta.focusResult = "notfound";
  assert.equal(await core.focusAgent(`c:${C}`), "elsewhere");
  ta.focusResult = "tcc";
  assert.equal(await core.focusAgent(`c:${C}`), "elsewhere");
  assert.equal(await core.focusAgent(`c:${Z}`), "focused");
  assert.deepEqual(focused, [fx.hosts[6001]]);
  assert.equal(ta.calls.length, 3);
});

test("krok 11 focus: sesja w tle bez widoku hosta (404) → `claude attach` w nowym oknie Terminal.app; bez binarki → jak dawniej", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: B, pid: 4001, kind: "background", shortId: "1a2b3c4d", name: "nightly" }));
  const ta = fakeTerminalApp();
  const { core, host } = await coreFromFixture(fx, { terminalApp: ta, claudeBin: "/Users/x/.local/bin/claude", focusHost: () => true });
  t.after(() => core.stop());
  host.attachResult = { ok: false, status: 404, error: "no view" };
  assert.equal(await core.focusAgent(`c:${B}`), "opened");
  assert.deepEqual(ta.calls, [{ op: "open", arg: "'/Users/x/.local/bin/claude' attach 1a2b3c4d" }]);
  ta.openResult = { ok: false, error: "tcc" };
  assert.equal(await core.focusAgent(`c:${B}`), "elsewhere");
  host.attachResult = { ok: false, status: 500, error: "limit" };
  assert.equal(await core.focusAgent(`c:${B}`), "elsewhere", "inny błąd hosta — bez nowego okna");
  assert.equal(ta.calls.length, 2);
  // Bez ścieżki claude (bins.claude: null) — stare zachowanie: aplikacja-gospodarz.
  const { core: c2, host: h2 } = await coreFromFixture(fx, { terminalApp: fakeTerminalApp(), claudeBin: null, focusHost: () => true });
  h2.attachResult = { ok: false, status: 404, error: "no view" };
  assert.equal(await c2.focusAgent(`c:${B}`), "focused");
  c2.stop();
});

test("krok 11 resume: host bez widoku (404) → `cd <cwd> && claude -r <sid>` w nowym oknie; markResumed; porażka okna → 404 jak dawniej", async (t) => {
  const fs = fsWith([`${Z}.jsonl`], ["/Users/x/projects/old"]);
  const ta = fakeTerminalApp();
  const { core, host, registry } = await coreFromFixture(closedFx(), { fs, terminalApp: ta, claudeBin: "/Users/x/bin/claude" });
  t.after(() => core.stop());
  host.resumeResult = { ok: false, status: 404, error: "Brak hosta terminali." };
  assert.deepEqual(await core.resumeAgent(`c:${Z}`), { ok: true, id: `c:${Z}` });
  assert.deepEqual(ta.calls, [{ op: "open", arg: `cd '/Users/x/projects/old' && '/Users/x/bin/claude' -r ${Z}` }]);
  assert.equal(registry.get(Z)?.closedAt, null, "markResumed po otwarciu okna");
  const { core: c2, host: h2, registry: r2 } = await coreFromFixture(closedFx(), { fs, terminalApp: { ...fakeTerminalApp(), openInNewWindow: async () => ({ ok: false as const, error: "tcc" as const }) }, claudeBin: "/Users/x/bin/claude" });
  h2.resumeResult = { ok: false, status: 404, error: "Brak hosta terminali." };
  assert.deepEqual(await c2.resumeAgent(`c:${Z}`), { ok: false, status: 404, error: "Brak hosta terminali." });
  assert.notEqual(r2.get(Z)?.closedAt, null);
  c2.stop();
  // 500 hosta nie otwiera okna.
  const ta3 = fakeTerminalApp();
  const { core: c3, host: h3 } = await coreFromFixture(closedFx(), { fs, terminalApp: ta3, claudeBin: "/Users/x/bin/claude" });
  h3.resumeResult = { ok: false, status: 500, error: "x" };
  assert.equal((await c3.resumeAgent(`c:${Z}`)).ok, false);
  assert.equal(ta3.calls.length, 0);
  c3.stop();
});

// ── archiwum ──────────────────────────────────────────────────────────────────

test("archiwum: ukrywa do zmiany grupy; zamknięte wiersze przez pamięć sesji", async (t) => {
  const fx = closedFx();
  fx.claude[0] = agent({ sessionId: A, pid: 1001, state: "done" });
  const { core } = await coreFromFixture(fx, { fs: fsWith([], []) });
  t.after(() => core.stop());
  assert.equal(core.archiveAgent("p:0:1"), true);
  assert.equal(rowOf(core, "p:0:1"), undefined);
  assert.equal(core.archivedCount(), 1);
  fx.claude[0] = agent({ sessionId: A, pid: 1001, status: "busy", state: "working" });
  assert.equal(rowOf(core, "p:0:1")?.group, "working", "zmiana grupy zwalnia archiwum");
  assert.equal(core.archivedCount(), 0);
  assert.ok(rowOf(core, `c:${Z}`)?.closed);
  assert.equal(core.archiveAgent(`c:${Z}`), true);
  assert.equal(rowOf(core, `c:${Z}`), undefined);
  assert.equal(core.unarchiveAgents(`c:${Z}`), 1);
  assert.ok(rowOf(core, `c:${Z}`));
  assert.equal(core.archiveAgent("p:9:9"), false);
});

// ── ustawienia ────────────────────────────────────────────────────────────────

test("ustawienia: save dostaje wyłącznie klucze dock*, obce klucze przetrwają; migracja dockTheme", async (t) => {
  const data: Record<string, unknown> = { foo: 1, deepHooks: true, dockTheme: "mint", dockJudge: false };
  const saves: Record<string, unknown>[] = [];
  const persistence = {
    load: async () => structuredClone(data),
    save: async (fields: Record<string, unknown>) => { saves.push(fields); Object.assign(data, fields); },
  };
  const { core } = await coreFromFixture(readyFx(), { persistence });
  t.after(() => core.stop());
  assert.deepEqual(core.master(), { judge: false, nudges: false });
  assert.equal(core.settings().accent, "#3ddc97");
  const s = await core.setSettings({ tone: "black" });
  assert.equal(s.tone, "black");
  assert.equal(s.theme, "dark");
  assert.equal(s.accent, "#3ddc97");
  await core.setMaster({ nudges: true });
  for (const f of saves) for (const k of Object.keys(f)) assert.match(k, /^dock[A-Z]/, k);
  assert.equal(data.foo, 1);
  assert.equal(data.deepHooks, true);
  assert.equal(data.dockTone, "black");
  assert.equal(data.dockNudges, true);
  assert.deepEqual(saves.at(-1), { dockJudge: false, dockNudges: true });
});

// ── pozostałe hooki serwera ───────────────────────────────────────────────────

test("ownerIdleMs: pierwszy odczyt null, potem wartość z cache", async (t) => {
  let reads = 0;
  const { core } = await coreFromFixture(readyFx(), { ownerIdle: async () => { reads++; return 4242; } });
  t.after(() => core.stop());
  assert.equal(core.ownerIdleMs(), null);
  await sleep(1);
  assert.equal(core.ownerIdleMs(), 4242);
  assert.equal(core.ownerIdleMs(), 4242);
  assert.equal(reads, 1);
});

test("cliSessions: mapowanie stanów CLI; nieświeży feed → odrzucenie", async (t) => {
  const fx = baseFixture("cli", {
    claude: [
      agent({ sessionId: A, state: "blocked", status: "idle", name: "a", cwd: "/w", startedAt: 5 }),
      agent({ sessionId: B, state: null, status: "waiting" }),
      agent({ sessionId: C, state: "working", status: null }),
      agent({ sessionId: Z, state: null, status: "busy", kind: "background" }),
      agent({ sessionId: "eeeeeeee-1111-4222-8333-000000000005", state: "done", status: "idle" }),
      agent({ sessionId: "ffffffff-1111-4222-8333-000000000006", state: null, status: "idle", name: "" }),
    ],
  });
  const { core } = await coreFromFixture(fx);
  t.after(() => core.stop());
  const list = await core.cliSessions();
  assert.deepEqual(list.map((s) => s.state), ["blocked", "blocked", "working", "working", "done", "idle"]);
  assert.deepEqual(list[0], { sid: A, state: "blocked", name: "a", cwd: "/w", kind: "interactive", startedAt: 5 });
  assert.equal(list[5].name, null);
  assert.equal(list[3].kind, "background");
  fx.lastSuccessAt = NOW - 10_000;
  await assert.rejects(core.cliSessions());
  fx.lastSuccessAt = NOW;
  fx.feedOk = false;
  await assert.rejects(core.cliSessions());
});

test("connection: snapshot + stalled z wierszy z błędem sieci; judgeStats", async (t) => {
  const { core } = await coreFromFixture(netFx());
  t.after(() => core.stop());
  const agents = core.listAgents();
  assert.deepEqual(core.connection(agents).stalled, ["p:0:1"]);
  assert.equal(core.judgeStats()?.capPerHour, 60);
  assert.ok(core.commander());
});

// ── efekty uboczne collect() (ryzyko 10) ──────────────────────────────────────

test("collect() jest wołane przez list, Glaukę (listAgents, deliver), retry, resume i archive", async (t) => {
  let captured: CommanderOptions | null = null;
  const { core, registry } = await coreFromFixture(withNudge(readyFx()), {
    commanderFactory: (o) => { captured = o; return { cwd: null, close: () => undefined } as unknown as Commander; },
    fs: fsWith([], []),
  });
  t.after(() => core.stop());
  let observed = 0;
  const orig = registry.observe.bind(registry);
  registry.observe = (live, now, complete) => { observed++; orig(live, now, complete); };
  const step = async (what: string, fn: () => unknown) => {
    const before = observed;
    await fn();
    assert.ok(observed > before, what);
  };
  await step("list", () => core.listAgents());
  await step("commander.listAgents", () => captured!.listAgents());
  await step("deliver", () => captured!.deliver("p:0:1", A, "x"));
  await step("retry", () => core.retryAgents(["p:0:1"]));
  await step("resume", () => core.resumeAgent(`c:${Z}`));
  await step("archive", () => core.archiveAgent("p:0:1"));
});

// ── cykl życia ────────────────────────────────────────────────────────────────

test("start/stop: stop() w trakcie start() → false, serwer nie zostaje; ponowny start działa", async (t) => {
  let release!: () => void;
  let servers = 0, closed = 0;
  const persistence = { load: () => new Promise<Record<string, unknown>>((r) => { release = () => r({}); }), save: async () => undefined };
  const startServer = (async () => { servers++; return { port: 4, close: () => { closed++; }, hasPending: () => false }; }) as unknown as DockCoreDeps["startServer"];
  const { core } = await coreFromFixture(readyFx(), { persistence, startServer }, { start: false });
  t.after(() => core.stop());
  const p = core.start();
  await until(() => !!release);
  core.stop();
  release();
  assert.equal(await p, false);
  assert.equal(servers, 0);
  assert.equal(core.running, false);

  // Anulowanie, gdy serwer już wstaje: zamknięty od razu.
  let releaseServer!: () => void;
  const slow = (async () => { await new Promise<void>((r) => { releaseServer = r; }); servers++; return { port: 5, close: () => { closed++; }, hasPending: () => false }; }) as unknown as DockCoreDeps["startServer"];
  const { core: c2 } = await coreFromFixture(readyFx(), { startServer: slow }, { start: false });
  const p2 = c2.start();
  await until(() => !!releaseServer);
  c2.stop();
  releaseServer();
  assert.equal(await p2, false);
  assert.equal(closed, 1);
  assert.equal(c2.port, null);

  // Normalny start po stop.
  const { core: c3 } = await coreFromFixture(readyFx(), {}, { start: false });
  assert.equal(await c3.start(), true);
  assert.equal(c3.port, 1);
  c3.stop();
  assert.equal(c3.running, false);
  assert.equal(await c3.start(), true);
  c3.stop();
});

test("start: błąd serwera → onStartError z portem; port spoza zakresu → domyślny 47823", async () => {
  const errors: unknown[] = [];
  const ports: number[] = [];
  const failing = (async (port: number) => { ports.push(port); throw new Error("EADDRINUSE"); }) as unknown as DockCoreDeps["startServer"];
  const { core } = await coreFromFixture(readyFx(), { startServer: failing, onStartError: (p, e) => errors.push([p, (e as Error).message]) }, { start: false });
  assert.equal(await core.start(80), false);
  assert.deepEqual(errors, [[47823, "EADDRINUSE"]]);
  assert.equal(await core.start(50123), false);
  assert.deepEqual(ports, [47823, 50123]);
  core.stop();
});

test("start: błąd po starcie serwera → stop() i onStartError ze stopped=true (plugin zamyka okno); błąd serwera → stopped=false", async () => {
  const infos: unknown[] = [];
  let closed = 0;
  const server = (async () => ({ port: 1, close: () => { closed++; }, hasPending: () => false })) as unknown as DockCoreDeps["startServer"];
  const feed = { list: () => [], transcript: () => null, start: () => { throw new Error("spawn failed"); }, stop: () => undefined, ok: false, lastSuccessAt: 0 };
  const { core } = await coreFromFixture(readyFx(), { startServer: server, claudeAgents: feed, onStartError: (_p, _e, info) => infos.push(info) }, { start: false });
  assert.equal(await core.start(), false);
  assert.deepEqual(infos, [{ stopped: true }]);
  assert.equal(closed, 1);
  assert.equal(core.running, false);
  const failing = (async () => { throw new Error("EADDRINUSE"); }) as unknown as DockCoreDeps["startServer"];
  const { core: c2 } = await coreFromFixture(readyFx(), { startServer: failing, onStartError: (_p, _e, info) => infos.push(info) }, { start: false });
  assert.equal(await c2.start(), false);
  assert.deepEqual(infos[1], { stopped: false });
});

test("start: stop() w trakcie sessions.load(), które potem rzuca → lokalny magazyn i tak zamknięty", async () => {
  let release!: () => void;
  let closes = 0;
  const store = {
    state: { sessions: {}, rev: 0, lastSuperseded: [] },
    load: () => new Promise<void>((_r, reject) => { release = () => reject(new Error("bad file")); }),
    close: async () => { closes++; },
    dispatch: () => undefined, onChange: () => () => undefined,
  } as unknown as SessionStore;
  const { core } = await coreFromFixture(readyFx(), { sessions: store }, { start: false });
  const p = core.start();
  await sleep(5);
  core.stop();
  release();
  assert.equal(await p, false);
  assert.equal(closes, 1);
});

test("DockCore przed startem: puste wiersze, brak nadzorcy i Glauki", async () => {
  const core = new DockCore({
    host: new FakeHost([]), persistence: { load: async () => ({}), save: async () => undefined }, judgeCacheFile: null,
    startServer: (async () => ({ port: 9, close: () => undefined, hasPending: () => false })) as unknown as DockCoreDeps["startServer"],
    claudeAgents: { list: () => [], transcript: () => null, start: () => undefined, stop: () => undefined, ok: false, lastSuccessAt: 0 },
    procTable: new ProcTable({ run: () => Promise.reject(new Error("x")) }), sessions: new SessionStore(),
    registry: undefined, workflows: { runsFor: () => [] }, connection: { start: () => undefined, stop: () => undefined, snapshot: () => ({ online: null, target: "", checkedAt: 0, outages: [], stalled: [] }) },
    claudeBin: null, commanderFactory: () => null, ownerIdle: async () => null, notifier: null,
  });
  // Bez startu (domyślny DockSessionRegistry czytałby ~/.claude — tu nie startujemy).
  assert.deepEqual(core.listAgents(), [], "przed startem");
  assert.equal(core.port, null);
  assert.equal(core.judgeStats(), null);
  assert.equal(core.commander(), null);
});

// ── integracja z prawdziwym serwerem tablicy ──────────────────────────────────

async function freePort(): Promise<number> {
  const { createServer } = await import("node:net");
  return new Promise((resolve, reject) => {
    const srv = createServer();
    srv.once("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const port = (srv.address() as { port: number }).port;
      srv.close(() => resolve(port));
    });
  });
}

test("integracja: DockCore jako DockServerHooks — /api/agents, /api/focus (async), cli.sync do magazynu", async (t) => {
  const port = await freePort();
  const sessions = new SessionStore();
  const fx = readyFx();
  const { startDockServer } = await import("./core/dock-server");
  const { core, host } = await coreFromFixture(fx, { sessions, startServer: startDockServer, serverOptions: { syncIntervalMs: 20 } }, { start: false });
  t.after(() => core.stop());
  assert.equal(await core.start(port), true);
  assert.equal(core.port, port);
  const base = `http://127.0.0.1:${port}`;
  const res = await fetch(`${base}/api/agents?monitor=1`);
  const agents = await res.json() as any;
  assert.equal(res.status, 200, JSON.stringify(agents));
  assert.deepEqual(agents.agents.map((a: any) => [a.id, a.sessionId, a.canPrompt]), [["p:0:1", A, true]]);
  assert.deepEqual(agents.master, { judge: true, nudges: false });
  const r = await fetch(`${base}/api/focus`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: "p:0:1" }) });
  assert.deepEqual(await r.json(), { ok: true, result: "focused", app: "obsidian", reason: "terminal" }, "UX1 P1: aplikacja hosta, którą widget wyciąga na wierzch; KLIK: klasa wyniku");
  assert.equal(host.ops("focus").length, 1);
  await until(() => !!sessions.state.sessions[A]);
  assert.equal(sessions.state.sessions[A].phaseSrc, "cli");
  // Rekord z CLI (niepewny) nie zmienia wiersza.
  assert.equal(core.listAgents()[0].group, "needs");
  core.stop();
  await assert.rejects(fetch(`${base}/api/agents`));
});

// ── krok 12: banery ───────────────────────────────────────────────────────────

test("krok 12: DockCore podpina notifier pod magazyn sesji — hook wyzwala, dockNotify:false wycisza, stop() odpina", async () => {
  const sent: { sid: string; kind: string }[] = [];
  const sessions = new SessionStore();
  // Runda 2 widgetu (D6): baner tylko sesji z dzwonkiem (albo workflowem) — dzwonki po sessionId w `dockPins`.
  const bells = Object.fromEntries(["sess-notify-short", "sess-notify-0001", "sess-notify-0002", "sess-notify-0003"].map((sid) => [sid, { pinned: false, bell: true, at: 1 }]));
  let data: Record<string, unknown> = { dockNotify: true, dockPins: bells };
  const { core } = await coreFromFixture(readyFx(), {
    sessions, notifier: { notify: async (n) => { sent.push({ sid: n.sid, kind: n.kind }); } },
    persistence: { load: async () => ({ ...data }), save: async () => undefined },
  });
  assert.equal(core.settings().notify, true);
  // Zgoda po 90 s tury (≥ próg uwagi 60 s, UX1 P4).
  const hook = (sid: string, at: number, waitAfter = 90_000) => {
    sessions.dispatch({ kind: "session.start", sid, agent: "claude", at, cwd: "/w/repo", source: "startup" });
    sessions.dispatch({ kind: "prompt", sid, agent: "claude", at: at + 1 });
    sessions.dispatch({ kind: "permission.shown", sid, agent: "claude", at: at + 1 + waitAfter, toolName: "Bash" });
  };
  assert.equal(core.settings().attentionMinTurnMs, 60_000);
  hook("sess-notify-short", NOW, 20_000);
  assert.deepEqual(sent, [], "zgoda po 20 s tury — bez banera (UX1 P4)");
  hook("sess-notify-0001", NOW);
  assert.deepEqual(sent, [{ sid: "sess-notify-0001", kind: "permission" }]);
  hook("sess-notify-nobell", NOW + 50);
  assert.equal(sent.length, 1, "D6: sesja bez dzwonka i bez workflowu nie dostaje banera");
  // cli.sync (sesja spoza hooków) nie wyzwala.
  sessions.dispatch({ kind: "cli.sync", at: NOW + 10, sessions: [{ sid: "sess-cli-00000001", state: "blocked", name: null, cwd: "/w", kind: "interactive", startedAt: NOW }] });
  assert.equal(sent.length, 1);
  data = { dockNotify: false, dockPins: bells };
  await core.reloadPersisted();
  hook("sess-notify-0002", NOW + 100);
  assert.equal(sent.length, 1, "dockNotify:false");
  data = { dockNotify: true, dockPins: bells };
  await core.reloadPersisted();
  core.stop();
  hook("sess-notify-0003", NOW + 200);
  assert.equal(sent.length, 1, "po stop() subskrypcja odpięta");
});

test("krok 12 (review): terminal sesji jako aktywna karta (`active`, host bez `focused`) + właściciel aktywny < 60 s → baner wyciszony", async () => {
  const sent: string[] = [];
  const sessions = new SessionStore();
  const logs: { event: string; fields?: Record<string, unknown> }[] = [];
  const idle = 10_000;
  const { core, host } = await coreFromFixture(readyFx(), {
    sessions, notifier: { notify: async (n) => { sent.push(n.sid); } },
    ownerIdle: async () => idle,
    log: (event, fields) => logs.push({ event, fields }),
    // Runda 2 (D6): obie sesje z dzwonkiem — ten test sprawdza wyciszenie fokusem, nie dzwonek.
    persistence: { load: async () => ({ dockNotify: true, dockPins: { "sess-focus-000001": { pinned: false, bell: true, at: 1 }, "sess-focus-000002": { pinned: false, bell: true, at: 1 } } }), save: async () => undefined },
  });
  const termId = host.terminals()[0].termId;
  assert.equal(host.terminal(termId)?.active, true, "fixture: jedyny terminal jest aktywną kartą");
  assert.equal(host.terminal(termId)?.focused, undefined, "host nie przysyła focused");
  // Pierwsze próbkowanie bezczynności (leniwe) — potem wartość jest znana.
  (core as unknown as { idle: { get(): unknown; settle(): Promise<void> } }).idle.get();
  await (core as unknown as { idle: { settle(): Promise<void> } }).idle.settle();
  const hook = (sid: string, at: number, mcTerminalId: string | null) => {
    sessions.dispatch({ kind: "session.start", sid, agent: "claude", at, cwd: "/w/repo", source: "startup", terminal: { mcTerminalId } });
    sessions.dispatch({ kind: "prompt", sid, agent: "claude", at: at + 1 });
    sessions.dispatch({ kind: "permission.shown", sid, agent: "claude", at: at + 90_000, toolName: "Bash" });
  };
  hook("sess-focus-000001", NOW, termId);
  assert.deepEqual(sent, [], "aktywna karta + idle 10 s → wyciszone");
  assert.ok(logs.some((l) => l.event === "notify.muted" && l.fields?.reason === "focused"), JSON.stringify(logs));
  hook("sess-focus-000002", NOW + 100, null);
  assert.deepEqual(sent, ["sess-focus-000002"], "sesja bez terminala hosta → baner");
  core.stop();
});

// ── Review kroku 11 ───────────────────────────────────────────────────────────

test("review: retry przekazuje peer z guardu /api/retry do InputService (audyt)", async (t) => {
  const { core } = await coreFromFixture(netFx());
  t.after(() => core.stop());
  const peers: unknown[] = [];
  const orig = core.input.send.bind(core.input);
  core.input.send = (r) => { peers.push(r.peer); return orig(r); };
  const peer = { pid: 4242, kind: "human" as const };
  assert.equal((await core.retryAgents(["p:0:1"], peer)).ok, true);
  assert.deepEqual(peers, [peer]);
});

test("review: fokus świeżego procesu (migawka ProcTable go nie zna) → jedno odświeżenie, potem karta Terminal.app", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: C, pid: 5001 }));
  let known = false;
  let refreshes = 0;
  const ta = fakeTerminalApp();
  const { core } = await coreFromFixture(fx, {
    terminalApp: ta, focusHost: () => false,
    hostOf: (pid) => known ? { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [pid, 5000] } : { app: null, appPath: null, tty: null, chain: [pid] },
    refreshProcs: async () => { refreshes++; known = true; },
  });
  t.after(() => core.stop());
  const before = refreshes;
  assert.equal(await core.focusAgent(`c:${C}`), "focused");
  assert.equal(refreshes - before, 1);
  assert.deepEqual(ta.calls, [{ op: "focus", arg: "/dev/ttys004" }]);
});

test("review: focusTab mismatch → jedna powtórka; nadal mismatch → elsewhere (nie „focused”)", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: C, pid: 5001 }));
  fx.hosts[5001] = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [5001, 5000] };
  const ta = fakeTerminalApp();
  const { core } = await coreFromFixture(fx, { terminalApp: ta });
  t.after(() => core.stop());
  ta.focusResult = "mismatch";
  assert.equal(await core.focusAgent(`c:${C}`), "elsewhere");
  assert.equal(ta.calls.length, 2);
  let n = 0;
  ta.focusTab = async (tty: string) => { ta.calls.push({ op: "focus", arg: tty }); return n++ === 0 ? "mismatch" : "focused"; };
  assert.equal(await core.focusAgent(`c:${C}`), "focused");
  assert.equal(ta.calls.length, 4);
});

test("review: attach w nowym oknie — mayOpen=false (agent) nie otwiera okna; podwójne kliknięcie otwiera jedno okno", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: B, pid: 4001, kind: "background", shortId: "1a2b3c4d", name: "nightly" }));
  const ta = fakeTerminalApp();
  const { core, host } = await coreFromFixture(fx, { terminalApp: ta, claudeBin: "/Users/x/.local/bin/claude", focusHost: () => false });
  t.after(() => core.stop());
  host.attachResult = { ok: false, status: 404, error: "no view" };
  assert.equal(await core.focusAgent(`c:${B}`, { mayOpen: async () => false }), "elsewhere");
  assert.equal(ta.calls.length, 0);
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  ta.openInNewWindow = async (cmd: string) => { ta.calls.push({ op: "open", arg: cmd }); await gate; return ta.openResult; };
  const first = core.focusAgent(`c:${B}`, { mayOpen: async () => true });
  await new Promise((r) => setImmediate(r));
  assert.equal(await core.focusAgent(`c:${B}`), "opened", "drugie kliknięcie w trakcie otwierania");
  release();
  assert.equal(await first, "opened");
  assert.equal(ta.calls.filter((c) => c.op === "open").length, 1);
});

test("UX1 P1: fokus z widgetu (open:false) — terminal hosta → onApp obsidian; Terminal.app → terminal; sesja w tle bez terminala → elsewhere bez otwierania", async (t) => {
  const fx = readyFx();
  fx.claude.push(agent({ sessionId: B, pid: 4001, kind: "background", shortId: "1a2b3c4d", name: "nightly" }));
  fx.claude.push(agent({ sessionId: C, pid: 5001 }));
  fx.hosts[5001] = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [5001, 5000] };
  const ta = fakeTerminalApp();
  const { core, host } = await coreFromFixture(fx, { terminalApp: ta, claudeBin: "/Users/x/.local/bin/claude", focusHost: () => false });
  t.after(() => core.stop());
  const apps: string[] = [];
  const onApp = (a: string) => { apps.push(a); };
  assert.equal(await core.focusAgent("p:0:1", { open: false, onApp }), "focused");
  assert.equal(await core.focusAgent(`c:${C}`, { open: false, onApp }), "focused");
  assert.deepEqual(apps, ["obsidian", "terminal"]);
  // Sesja w tle: widget nie otwiera terminala `claude attach` ani nowego okna Terminala.
  const attachBefore = host.calls.filter((c) => c.op === "attach").length;
  assert.equal(await core.focusAgent(`c:${B}`, { open: false, onApp, mayOpen: async () => true }), "elsewhere");
  assert.equal(host.calls.filter((c) => c.op === "attach").length, attachBefore, "bez openAttach");
  assert.equal(ta.calls.filter((c) => c.op === "open").length, 0, "bez nowego okna");
  assert.equal(await core.focusAgent("p:0:9", { open: false, onApp }), "gone");
  assert.deepEqual(apps, ["obsidian", "terminal"]);
});

// ── WP1-E10: rutyny (spec D2 v2 §9.2, R20; K0-25, K0-14) ───────────────────────────────────────

async function routineDirs(t: test.TestContext) {
  const { mkdtemp, mkdir, realpath, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const dir = await realpath(await mkdtemp(join(tmpdir(), "mc-core-rt-")));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const home = join(dir, "home");
  const proj = join(home, "proj");
  await mkdir(join(proj, ".git"), { recursive: true });
  return { dir, home, proj, files: { history: join(dir, "history.jsonl"), store: join(dir, "routines.json") } };
}

test("WP1-E10: rutyny tylko w trybie daemon (R20) — embedded bez usługi; daemon: RoutineService jako DockServerHooks.routines, po Glauce, z profilem rdzenia", async (t) => {
  const { RoutineService } = await import("./core/routines");
  const d = await routineDirs(t);
  const routines = { files: d.files, enabled: () => true, home: d.home, judgeCwd: "/nieuzywany/judge-cwd" };
  const { core: embedded } = await coreFromFixture(readyFx(), { routines });
  t.after(() => embedded.stop());
  assert.equal(embedded.routines, null, "embedded (plugin Obsidiana): bez rutyn");
  const fx = readyFx({ commanderCwd: "/var/folders/ab/T/mc-dock-mars-1" });
  let opts: import("./core/routines").RoutineServiceOptions | null = null;
  const { core } = await coreFromFixture(fx, {
    routines: { ...routines, create: (o) => { opts = o; return new RoutineService(o); } },
    serverOptions: { mode: "daemon" },
    profile: () => ({ ownerName: "Tadeusz", language: "en", voice: { backend: "auto", appleServerConsent: false } }),
  });
  t.after(() => core.stop());
  assert.ok(core.routines instanceof RoutineService);
  await core.routines!.start();
  assert.equal(core.routines!.loaded, true);
  assert.equal(core.routines!.enabled, true);
  const o = opts!;
  assert.equal(o.profile().language, "en", "deps.profile() rdzenia (K0-14)");
  assert.equal(o.detectorCwd!(), JUDGE_DIR, "detektor w katalogu sędziego");
  assert.deepEqual(o.neutralDirs!(), [JUDGE_DIR, "/var/folders/ab/T/mc-dock-mars-1"], "sędzia + Glauka");
  assert.equal(o.notifier, null, "deps.notifier null (MC_DOCK_NOTIFY=0) → bez banerów rutyn");
  assert.equal(o.banners!(), core.settings().notify);
  assert.equal(o.viewerActive!(), false);
  const svc = core.routines!;
  assert.equal(svc.timersArmed.tick, true);
  core.stop();
  assert.equal(core.routines, null);
  assert.deepEqual(svc.timersArmed, { tick: false, alarm: false }, "stop() zatrzymuje timery rutyn");
});

test("WP1-E10 (K0-25): shutdown() czeka na routines.close() (historia i magazyn na dysku) przed sessions.close()", async (t) => {
  const { RoutineService } = await import("./core/routines");
  const { readFile } = await import("node:fs/promises");
  const d = await routineDirs(t);
  const order: string[] = [];
  let release!: () => void;
  const held = new Promise<void>((r) => { release = r; });
  const sessions = new SessionStore();
  const closeSessions = sessions.close.bind(sessions);
  sessions.close = async () => { order.push("sessions.close"); return closeSessions(); };
  const { core } = await coreFromFixture(readyFx(), {
    sessions, serverOptions: { mode: "daemon" },
    routines: {
      files: d.files, enabled: () => true, home: d.home,
      create: (o) => {
        const s = new RoutineService(o);
        const close = s.close.bind(s);
        let p: Promise<void> | null = null;
        s.close = () => (p ??= (async () => { order.push("routines.close"); await held; await close(); order.push("routines.closed"); })());
        return s;
      },
    },
  });
  const svc = core.routines!;
  await svc.start();
  svc.onTaskStarted({ taskId: "t_0000aaaa", sid: A, cwd: d.proj, prompt: "Przygotuj notatkę z dzisiejszych spotkań", source: "board" });
  svc.store.createRoutine({ title: "Rutyna przy zamknięciu", projectId: "p_0123abcd", template: "Zrób przegląd tablicy", trigger: "manual" }, { root: d.proj, label: "proj" });
  let done = false;
  const p = core.shutdown().then(() => { done = true; });
  await sleep(20);
  assert.equal(done, false, "shutdown czeka na zapis rutyn");
  assert.equal(order[0], "routines.close");
  release();
  await p;
  const closed = order.indexOf("routines.closed");
  assert.ok(closed >= 0 && order.lastIndexOf("sessions.close") > closed, `kolejność: ${order.join(" → ")}`);
  const store = JSON.parse(await readFile(d.files.store, "utf8"));
  assert.equal(store.routines.length, 1, "magazyn zapisany przed końcem shutdown (bez czekania na odroczenie)");
  assert.equal((await readFile(d.files.history, "utf8")).trim().split("\n").length, 1, "historia dopisana");
  assert.equal(core.routines, null);
});

test("WP1-E10 (K0-14): setConfig z łatką routines → setEnabled(routines.enabled z pliku); inne łatki nie ruszają włącznika", async (t) => {
  const d = await routineDirs(t);
  let enabled = false;
  const config = {
    get: async () => ({ owner: { name: null }, language: "pl", voice: { backend: "auto", appleServerConsent: false }, routines: { enabled }, bins: {}, nodePath: null }) as any,
    set: async (patch: { routines?: { enabled?: boolean } }) => { if (patch.routines?.enabled !== undefined) enabled = patch.routines.enabled; },
  };
  const { core } = await coreFromFixture(readyFx(), {
    config, serverOptions: { mode: "daemon" }, routines: { files: d.files, enabled: () => enabled, home: d.home },
  });
  t.after(() => core.stop());
  const svc = core.routines!;
  await svc.start();
  assert.equal(svc.enabled, false, "brak klucza = wyłączone (K0-13a)");
  await core.setConfig!({ routines: { enabled: true } }, null);
  assert.equal(svc.enabled, true);
  await core.setConfig!({ language: "en" }, null);
  assert.equal(svc.enabled, true);
  await core.setConfig!({ routines: { enabled: false } }, null);
  assert.equal(svc.enabled, false);
});

test("WP1-E10: integracja z prawdziwym serwerem — /hook/observe (SessionStart z shima, cli) + UserPromptSubmit → history.jsonl; Codex i lite nie", async (t) => {
  const { readFile } = await import("node:fs/promises");
  const d = await routineDirs(t);
  const port = await freePort();
  const { startDockServer } = await import("./core/dock-server");
  const { core } = await coreFromFixture(readyFx(), {
    startServer: startDockServer, serverOptions: { mode: "daemon", syncIntervalMs: 60_000 },
    routines: { files: d.files, enabled: () => true, home: d.home },
  }, { start: false });
  t.after(() => core.stop());
  assert.equal(await core.start(port), true);
  await core.routines!.start();
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body),
  });
  const base = { session_id: B, cwd: d.proj, transcript_path: join_(d.home, ".claude/projects/x/s.jsonl") };
  assert.equal((await post("/hook/observe", { ...base, hook_event_name: "SessionStart", source: "startup", mc_agent: "claude", mc_pid: 4242,
    mc_env: { CLAUDE_CODE_ENTRYPOINT: "cli" } })).status, 200);
  assert.equal((await post("/hook/observe", { ...base, hook_event_name: "UserPromptSubmit", prompt: "Zrób przegląd otwartych zgłoszeń w Acme" })).status, 200);
  assert.equal((await post("/hook/observe-lite", { ...base, session_id: C, hook_event_name: "UserPromptSubmit", prompt: "z trasy lite" })).status, 200);
  assert.equal((await post("/hook/observe", { ...base, session_id: Z, hook_event_name: "SessionStart", source: "startup", mc_agent: "codex", mc_pid: 4243,
    mc_env: { CLAUDE_CODE_ENTRYPOINT: "cli" } })).status, 200);
  assert.equal((await post("/hook/observe", { ...base, session_id: Z, hook_event_name: "UserPromptSubmit", prompt: "Polecenie z sesji Codexa w projekcie", mc_agent: "codex" })).status, 200);
  await until(() => core.routines!.history.entries().length === 1);
  await core.routines!.history.flush();
  const lines = (await readFile(d.files.history, "utf8")).trim().split("\n").map((l) => JSON.parse(l));
  assert.equal(lines.length, 1);
  assert.equal(lines[0].src, "hook");
  assert.equal(lines[0].root, d.proj);
  assert.equal(lines[0].text, "Zrób przegląd otwartych zgłoszeń w Acme");
  assert.equal(core.routines!.gate.stats().pending, 0, "Codex i lite nie czekają w buforze bramki");
  assert.equal(JSON.stringify(sessionsStateOf(core)).includes("zgłoszeń"), false, "treść polecenia nie trafia do stanu sesji");
});

function join_(a: string, b: string): string {
  return `${a.replace(/\/$/, "")}/${b}`;
}

function sessionsStateOf(core: DockCore): unknown {
  return core.sessions?.state ?? null;
}


test("Codex: wiersz z hooków bez feedu Claude; praca, zgoda, koniec tury i sesji", async (t) => {
  const fx = baseFixture("codex-hooks", { claude: [], views: [] });
  const sessions = new SessionStore();
  const { core } = await coreFromFixture(fx, { sessions });
  t.after(() => core.stop());
  const ev = { sid: A, agent: "codex" as const, at: NOW, cwd: VAULT };
  sessions.dispatch({ ...ev, kind: "session.start", source: "startup", title: "Codex test", model: "gpt-6" });
  sessions.dispatch({ ...ev, kind: "prompt" });
  let a = core.collect().find((r) => r.sessionId === A)!;
  assert.deepEqual([a.name, a.group, a.empty, a.model, a.canPrompt, a.canRetry], ["Codex test", "working", false, "gpt-6", false, false]);
  fx.now = NOW + 61_000;
  sessions.dispatch({ ...ev, at: fx.now, kind: "codex.permission", toolName: "shell" });
  a = core.collect().find((r) => r.sessionId === A)!;
  assert.equal(a.group, "needs");
  assert.equal(a.detail.text, "allow shell?");
  fx.now += 1000;
  sessions.dispatch({ ...ev, at: fx.now, kind: "codex.stop" });
  a = core.collect().find((r) => r.sessionId === A)!;
  assert.deepEqual([a.group, a.empty], ["done", false]);
  sessions.dispatch({ ...ev, at: fx.now + 1, kind: "prompt" });
  sessions.dispatch({ ...ev, at: fx.now + 2, kind: "codex.interrupt" });
  assert.equal(core.collect().find((r) => r.sessionId === A)?.group, "idle");
  sessions.dispatch({ ...ev, at: fx.now + 3, kind: "session.end", reason: "exit" });
  assert.equal(core.collect().some((r) => r.sessionId === A), false);
});

test("Codex: odtworzony stan nie udaje pracy, a stary hook znika", async (t) => {
  const fx = baseFixture("codex-restored", { claude: [], views: [] });
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: A, agent: "codex", at: NOW - 1000, cwd: VAULT, source: "startup" });
  sessions.dispatch({ kind: "prompt", sid: A, agent: "codex", at: NOW - 500 });
  const { snapshotForStorage } = await import("./state");
  const restored = new SessionStore();
  restored.dispatch({ kind: "restore", at: NOW, snapshot: JSON.parse(snapshotForStorage(sessions.state)) });
  const { core } = await coreFromFixture(fx, { sessions: restored });
  t.after(() => core.stop());
  const a = core.collect().find((r) => r.sessionId === A)!;
  assert.ok(a);
  assert.equal(a.group, "idle");
  assert.equal(a.elapsedMs, null);
  fx.now += 49 * 3600_000;
  assert.equal(core.collect().some((r) => r.sessionId === A), false);
});

// ── Telefon K1: wąskie API furtki (sessionFile, closedSessions) ───────────────

async function remoteFor(fx: DockFixture) {
  let ref: DockCore | null = null;
  const local = { agents: () => ({ now: NOW, agents: ref!.list() }) };
  const { core, registry } = await coreFromFixture(fx, { startServer: async () => ({ port: 1, close: () => undefined, hasPending: () => false, local }) as never });
  ref = core;
  core.list(); // pierwsza migawka zasila rejestr
  return { core, registry, api: core.remoteApi()! };
}

test("remoteApi.closedSessions: zakończone z rejestru niezależnie od showClosed; żywe i schowane poza listą", async (t) => {
  const fx = closedFx();
  fx.showClosed = false;
  const { core, registry, api } = await remoteFor(fx);
  t.after(() => core.stop());
  assert.deepEqual(api.closedSessions!().map((a) => a.id), [`c:${Z}`]);
  assert.equal(api.closedSessions!()[0].closed, true);
  registry.archive(Z);
  assert.deepEqual(api.closedSessions!(), []);
});

test("remoteApi.sessionFile: żywy wiersz, zakończona sesja z rejestru (ścieżka z cwd), nieznany = null", async (t) => {
  const { core, api } = await remoteFor(closedFx());
  t.after(() => core.stop());
  const row = core.list().find((x) => x.sessionId === A && !x.closed)!;
  const live = api.sessionFile!(row.id);
  assert.equal(live?.provider, "claude");
  assert.equal(live?.sid, A);
  assert.equal(live?.ended, false);
  assert.ok(live?.path?.endsWith(`${A}.jsonl`));
  const ended = api.sessionFile!(`c:${Z}`);
  assert.equal(ended?.ended, true);
  assert.equal(typeof ended?.endedAt, "number");
  assert.ok(ended?.path?.endsWith(`/-Users-x-projects-old/${Z}.jsonl`));
  assert.equal(ended?.name, "Old refactor");
  assert.equal(api.sessionFile!("c:13131313-1111-4222-8333-444444444444"), null);
});
