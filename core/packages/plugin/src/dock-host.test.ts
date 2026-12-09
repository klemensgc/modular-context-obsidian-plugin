/** PluginDockHost (krok 8): fakty z widoków/sesji i dwufazowe wpisywanie z weryfikacją
 *  bufora — na atrapach sesji (bufor xterm emulowany liniami), bez Obsidiana i PTY. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { PluginDockHost, type HostSessionLike, type HostTrackerLike, type HostViewLike } from "./dock-host";
import { buildSpawnCommand, type SpawnCommandOptions } from "./projects-model";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/** Sesja z buforem: [..., "───", "❯ <szkic>", "───"], kursor w wierszu edytora. */
class FakeSession implements HostSessionLike {
  name: string;
  destroyed = false;
  cwd: string | null = "/v";
  skillName: string | null = null;
  glyph = "circle";
  _lastStdoutAt = 5;
  _dockInputRevision = 0;
  claudeSessionId: string | null = null;
  _claudeLaunchAt: number | null = null;
  mcTerminalId?: string;
  projectId?: string | null;
  tabId?: string | null;
  writes: string[] = [];
  draft = "";
  editor = true;
  process: { pid?: number; stdin: { writable: boolean; write(d: string, cb?: (e?: Error | null) => void): boolean } | null };
  terminal = { buffer: { active: {
    baseY: 0, cursorY: 2,
    getLine: (i: number) => {
      const rows = this.editor ? ["output", "─────", `❯${this.draft ? " " + this.draft : ""}`, "─────"] : ["output", "plain shell %", "", ""];
      const text = rows[i];
      return text === undefined ? undefined : { isWrapped: false, translateToString: () => text };
    },
  } } };

  constructor(public id: number, pid: number | null = 100 + id, name = `zsh ${id}`) {
    this.name = name;
    const self = this;
    this.process = {
      pid: pid ?? undefined,
      stdin: {
        writable: true,
        write(d: string, cb?: (e?: Error | null) => void) {
          self.writes.push(d);
          if (d !== "\r") self.draft = d.replace(/^\x1b\[200~|\x1b\[201~$/g, "");
          cb?.(null);
          return true;
        },
      },
    };
  }
}

class FakeView implements HostViewLike<FakeSession> {
  sessions: FakeSession[];
  activeSession: FakeSession | null;
  aiProvider: "claude" | "codex" = "claude";
  tabs?: Array<{ id: string; name: string }>;
  currentTab?: string;
  tracked: string[] = [];
  switched: number[] = [];
  created: Array<{ name?: string; opts?: unknown }> = [];
  createFails = false;
  tracker = { track: (s: FakeSession, name: string) => { this.tracked.push(`${s.id}:${name}`); } };
  constructor(public viewNo: number, sessions: FakeSession[]) { this.sessions = sessions; this.activeSession = sessions[0] ?? null; }
  createSession(name?: string, opts?: { cwd?: string; launch?: boolean }) {
    this.created.push({ name, opts });
    if (this.createFails) return null;
    const s = new FakeSession(50 + this.created.length);
    if (name) s.name = name;
    this.sessions.push(s);
    return s;
  }
  buildAgentCmd(sid?: string) { return `claude -r ${sid}`; }
  spawnOpts: SpawnCommandOptions[] = [];
  buildSpawnCmd(o: SpawnCommandOptions) { this.spawnOpts.push(o); return buildSpawnCommand(o); }
  switchTo(s: FakeSession) { this.switched.push(s.id); this.activeSession = s; }
}

function setup(views: FakeView[]) {
  const status = new Map<number, string>();
  const dismissed: number[] = [];
  const revealed: unknown[] = [];
  let fronts = 0, ensured = 0;
  const frontLeaves: unknown[] = [];
  const clock = { t: 1_000_000 };
  const tracker: HostTrackerLike<FakeSession> = {
    getTracked: (id) => status.has(id) ? { status: status.get(id) as any, reason: "claude-done", lastActivityAt: 1, stateChangedAt: 2 } : undefined,
    getStatus: (id) => status.get(id),
    dismiss: (id) => { dismissed.push(id); status.set(id, "dismissed"); },
    readRecentLines: () => ["╰──────╯", "? for shortcuts", "❯", "Zbudowane, testy zielone."],
  };
  const leaves = views.map((view, i) => ({ leaf: `leaf${i}`, view }));
  const host = new PluginDockHost<FakeSession, FakeView, string>({
    vaultPath: "/v", leaves: () => leaves.filter((l) => views.includes(l.view)), ensureLeaf: async () => { ensured++; },
    revealLeaf: (l) => revealed.push(l), tracker: () => tracker, glyph: (_v, g) => `<svg data-g="${g}"/>`,
    bringAppToFront: (l) => { fronts++; frontLeaves.push(l); }, echoMs: 5, resumeDelayMs: 5, attachDelayMs: 5, spawnDelayMs: 5, pid: 42,
    instanceId: "i1", now: () => clock.t,
  });
  return { host, status, dismissed, revealed, clock, fronts: () => fronts, frontLeaves, ensured: () => ensured };
}

test("fakty: termId, pozycje bez zniszczonych, nameLocked, powiązanie, edytor, ostatnia linia, tracker", () => {
  const s1 = new FakeSession(1); s1.mcTerminalId = "obsidian:3:1";
  const s2 = new FakeSession(2); s2.destroyed = true;
  const s3 = new FakeSession(3, 103, "process-transcripts 3"); s3.skillName = "process-transcripts"; (s3 as any)._autoNameLocked = true; s3.claudeSessionId = "sid-3"; s3.editor = false;
  const s4 = new FakeSession(4, null, "Mój terminal"); (s4 as any)._autoNameLocked = true;
  const v = new FakeView(3, [s1, s2, s3]);
  const w = new FakeView(4, [s4]); w.aiProvider = "codex";
  const { host, status } = setup([v, w]);
  status.set(1, "to-review");
  const f = host.terminals();
  assert.deepEqual(f.map((x) => [x.termId, x.view.index, x.view.count, x.slot.termNo, x.slot.index, x.slot.count]), [
    ["obsidian:3:1", 0, 2, 1, 1, 2], ["obsidian:i1:3:3", 0, 2, 3, 2, 2], ["obsidian:i1:4:4", 1, 2, 4, 1, 1],
  ]);
  assert.equal(f[0].editorEmpty, true);
  assert.equal(f[1].editorEmpty, false);
  assert.equal(f[1].nameLocked, false, "nazwa od skilla to nie nazwa użytkownika");
  assert.equal(f[2].nameLocked, true);
  assert.equal(f[1].boundSessionId, "sid-3");
  assert.equal(f[2].ptyPid, null);
  assert.equal(f[2].provider, "codex");
  assert.equal(f[0].active, true);
  assert.equal(f[0].lastLine, "Zbudowane, testy zielone.");
  assert.equal(f[0].glyphSvg, '<svg data-g="circle"/>');
  assert.deepEqual(f[0].tracker, { status: "to-review", reason: "claude-done", lastActivityAt: 1, stateChangedAt: 2 });
  assert.equal(host.hello.app, "obsidian");
  assert.equal(host.hello.vaultPath, "/v");
});

test("typeText + submit: tekst, echo, potem \\r; commander jako bracketed paste", async () => {
  const s = new FakeSession(1);
  const { host } = setup([new FakeView(1, [s])]);
  const typed = await host.typeText({ termId: "obsidian:i1:1:1", text: "tak", mode: "nudge", inputRev: 0, ptyPid: 101 });
  assert.equal(typed.ok, true);
  assert.equal(host.terminal("obsidian:i1:1:1")?.sending, true);
  assert.deepEqual(await host.submit("obsidian:i1:1:1", (typed as any).token), { ok: true });
  assert.deepEqual(s.writes, ["tak", "\r"]);
  assert.equal(host.terminal("obsidian:i1:1:1")?.sending, false);
  s.draft = "";
  const c = await host.typeText({ termId: "obsidian:i1:1:1", text: "Linia 1\nLinia 2", mode: "commander", inputRev: 0, ptyPid: 101 });
  assert.equal(c.ok, true);
  assert.equal(s.writes[2], "\x1b[200~Linia 1\nLinia 2\x1b[201~");
});

test("odmowy: gone, changed (rev/pid), not-ready (szkic, tracker working), bad-text, busy", async () => {
  const s = new FakeSession(1);
  const { host, status } = setup([new FakeView(1, [s])]);
  const req = { termId: "obsidian:i1:1:1", text: "tak", mode: "nudge" as const, inputRev: 0, ptyPid: 101 };
  assert.deepEqual(await host.typeText({ ...req, termId: "obsidian:i1:1:9" }), { ok: false, reason: "gone" });
  assert.deepEqual(await host.typeText({ ...req, inputRev: 1 }), { ok: false, reason: "changed" });
  assert.deepEqual(await host.typeText({ ...req, ptyPid: 7 }), { ok: false, reason: "changed" });
  assert.deepEqual(await host.typeText({ ...req, text: "a\nb" }), { ok: false, reason: "bad-text" });
  assert.deepEqual(await host.typeText({ ...req, text: "x".repeat(41) }), { ok: false, reason: "bad-text" });
  assert.deepEqual(await host.typeText({ ...req, mode: "commander", text: "/clear" }), { ok: false, reason: "bad-text" });
  s.draft = "szkic";
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "not-ready" });
  s.draft = "";
  status.set(1, "working");
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "not-ready" });
  status.delete(1);
  const first = host.typeText(req);
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "busy" });
  assert.equal((await first).ok, true);
  assert.deepEqual(s.writes, ["tak"]);
});

test("klawisz między fazami → submit odmawia, tekst zostaje bez \\r; release zwalnia blokadę", async () => {
  const s = new FakeSession(1);
  const { host } = setup([new FakeView(1, [s])]);
  const req = { termId: "obsidian:i1:1:1", text: "tak", mode: "nudge" as const, inputRev: 0, ptyPid: 101 };
  const typed = await host.typeText(req) as { ok: true; token: string };
  s._dockInputRevision++;
  assert.deepEqual(await host.submit(req.termId, typed.token), { ok: false, reason: "not-ready" });
  assert.deepEqual(s.writes, ["tak"]);
  assert.equal(s.draft, "tak", "wpisany tekst nie jest kasowany");
  s.draft = ""; s._dockInputRevision = 0;
  const t2 = await host.typeText(req) as { ok: true; token: string };
  assert.deepEqual(await host.submit(req.termId, "zły-token"), { ok: false, reason: "changed" });
  host.release(req.termId, t2.token);
  assert.equal(host.terminal(req.termId)?.sending, false);
  assert.deepEqual(await host.submit(req.termId, t2.token), { ok: false, reason: "changed" });
});

test("cancelPending w trakcie echa → cancelled; dispose → nic już nie wpisze", async () => {
  const s = new FakeSession(1);
  const { host } = setup([new FakeView(1, [s])]);
  const req = { termId: "obsidian:i1:1:1", text: "tak", mode: "nudge" as const, inputRev: 0, ptyPid: 101 };
  const p = host.typeText(req);
  await sleep(0);
  host.cancelPending();
  assert.deepEqual(await p, { ok: false, reason: "cancelled" });
  assert.equal(host.terminal(req.termId)?.sending, false);
  s.draft = "";
  host.dispose();
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "cancelled" });
});

test("focus: to-review → dismiss, revealLeaf, switchTo, aplikacja na wierzch; gone", async () => {
  const s1 = new FakeSession(1), s2 = new FakeSession(2);
  const v = new FakeView(1, [s1, s2]);
  const { host, status, dismissed, revealed, fronts, frontLeaves } = setup([v]);
  status.set(2, "to-review");
  assert.equal(await host.focus("obsidian:i1:1:2"), "focused");
  assert.deepEqual(dismissed, [2]);
  assert.deepEqual(revealed, ["leaf0"]);
  assert.deepEqual(v.switched, [2]);
  assert.equal(fronts(), 1);
  assert.deepEqual(frontLeaves, ["leaf0"], "KLIK: na wierzch okno TEGO liścia (popout), nie tylko główne");
  assert.equal(await host.focus("obsidian:i1:1:9"), "gone");
});

test("openResume: ensureLeaf, sesja w folderze z tytułem, po opóźnieniu claude -r + tracker; codex i limit → 500", async () => {
  const v = new FakeView(1, [new FakeSession(1)]);
  const { host, ensured } = setup([v]);
  const r = await host.openResume({ sessionId: "sid-z", cwd: "/p/old", title: "Old refactor" });
  assert.deepEqual(r, { ok: true, termId: "obsidian:i1:1:51", view: { index: 0 }, slot: { termNo: 51, index: 2 } });
  assert.equal(ensured(), 1);
  assert.deepEqual(v.created[0], { name: "Old refactor", opts: { cwd: "/p/old", launch: false } });
  const s = v.sessions[1];
  assert.equal(s.claudeSessionId, "sid-z");
  assert.deepEqual(v.switched, [51]);
  await sleep(20);
  assert.deepEqual(s.writes, ["claude -r sid-z\r"]);
  assert.ok(s._claudeLaunchAt);
  assert.deepEqual(v.tracked, ["51:Old refactor"]);
  v.aiProvider = "codex";
  assert.deepEqual(await host.openResume({ sessionId: "x", cwd: "/p" }), { ok: false, status: 500, error: "Resume needs Claude Code as the AI provider." });
  v.aiProvider = "claude"; v.createFails = true;
  assert.deepEqual(await host.openResume({ sessionId: "x", cwd: "/p" }), { ok: false, status: 500, error: "Could not open a terminal (session limit reached?)." });
  const { host: empty } = setup([]);
  assert.deepEqual(await empty.openResume({ sessionId: "x", cwd: "/p" }), { ok: false, status: 500, error: "No terminal view is open in Obsidian." });
});

test("openAttach: zły shortId 409, brak widoku 404, ok → claude attach + powiązanie z sesją", async () => {
  const v = new FakeView(1, []);
  const { host } = setup([v]);
  assert.equal((await host.openAttach({ sessionId: "s", shortId: "1a;rm", name: "n" })).ok, false);
  assert.deepEqual(await setup([]).host.openAttach({ sessionId: "s", shortId: "1a2b", name: "n" }), { ok: false, status: 404, error: "No terminal view is open in Obsidian." });
  const r = await host.openAttach({ sessionId: "sid-bg", shortId: "1a2b3c4d", name: "" });
  assert.equal(r.ok, true);
  assert.equal(v.created[0].name, "1a2b3c4d");
  const fact = host.terminals()[0];
  assert.equal(fact.boundSessionId, "sid-bg");
  await sleep(20);
  assert.deepEqual(v.sessions[0].writes, ["claude attach 1a2b3c4d\r"]);
});

test("blokada wysyłki: wygasła (10 s) zostaje przejęta tylko przy pustym edytorze, a stary token traci moc", async () => {
  const s = new FakeSession(1);
  const { host, clock } = setup([new FakeView(1, [s])]);
  const req = { termId: "obsidian:i1:1:1", text: "tak", mode: "nudge" as const, inputRev: 0, ptyPid: 101 };
  const first = await host.typeText(req);
  assert.equal(first.ok, true);
  // Rdzeń nie wywołał submit ani release; przed upływem 10 s terminal jest zajęty.
  clock.t += 9_999;
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "busy" });
  // Po wygaśnięciu: szkic „tak" nadal w edytorze → host-ready("") odmawia, nic nie dopisuje.
  clock.t += 2;
  const writes = s.writes.length;
  assert.deepEqual(await host.typeText(req), { ok: false, reason: "not-ready" });
  assert.equal(s.writes.length, writes);
  // Użytkownik wyczyścił edytor → przejęcie; stary token nie wciśnie już Entera.
  s.draft = "";
  const second = await host.typeText(req);
  assert.equal(second.ok, true);
  assert.deepEqual(await host.submit(req.termId, (first as any).token), { ok: false, reason: "changed" });
  assert.equal(s.writes.includes("\r"), false);
  assert.deepEqual(await host.submit(req.termId, (second as any).token), { ok: true });
});

test("dispose(): opóźniony `claude attach`/`claude -r` nie pisze po wyładowaniu ani do zamkniętej karty", async () => {
  const v = new FakeView(1, [new FakeSession(1)]);
  const { host } = setup([v]);
  const a = await host.openAttach({ sessionId: "sid-b", shortId: "abc123", name: "bg" });
  assert.equal(a.ok, true);
  const attachSession = v.sessions[v.sessions.length - 1];
  host.dispose();
  const r = await host.openResume({ sessionId: "sid-r", cwd: "/v" });
  assert.equal(r.ok, true);
  const resumeSession = v.sessions[v.sessions.length - 1];
  await sleep(20);
  assert.deepEqual(attachSession.writes, []);
  assert.deepEqual(resumeSession.writes, []);

  const v2 = new FakeView(1, [new FakeSession(1)]);
  const { host: h2 } = setup([v2]);
  await h2.openAttach({ sessionId: "sid-b", shortId: "abc123", name: "bg" });
  const closed = v2.sessions[v2.sessions.length - 1];
  closed.destroyed = true;
  await sleep(20);
  assert.deepEqual(closed.writes, []);
});

// ── Runda nocna (WP-NOC K.6): caps, spawn, keys, projectId ───────────────────

const SID = "8c1e2f30-1111-4222-8333-944455556666";
const spawnReq = (o: Record<string, unknown> = {}) => ({
  spawnId: "s_0a1b2c3d", cwd: "/Users/u/Desktop/workspace/repo", provider: "claude" as const, sessionId: SID,
  prompt: "Fix README", name: "Fix README", projectId: "p_1a2b3c4d", ...o,
}) as any;

/** Argumenty polecenia po przejściu przez prawdziwą powłokę POSIX (bez uruchamiania claude). */
function shellArgs(cmd: string): string[] {
  const out = execFileSync("/bin/sh", ["-c", `set -- ${cmd}; for a in "$@"; do printf '%s\\0' "$a"; done`], { encoding: "utf8" });
  return out.split("\0").slice(0, -1);
}

test("hello.caps = spawn + keys (K0-67); host.caps to samo", () => {
  const { host } = setup([new FakeView(1, [])]);
  assert.deepEqual(host.hello.caps, ["spawn", "keys"]);
  assert.deepEqual(host.caps, ["spawn", "keys"]);
  assert.equal(host.hello.app, "obsidian");
});

test("openSpawn claude: terminal w cwd projektu, znacznik projektu i sesji, polecenie bez trybu auto", async () => {
  const v = new FakeView(1, [new FakeSession(1)]);
  const { host, ensured, revealed, fronts } = setup([v]);
  const r = await host.openSpawn(spawnReq());
  assert.deepEqual(r, { ok: true, termId: "obsidian:i1:1:51", view: { index: 0 }, slot: { termNo: 51, index: 2 } });
  assert.equal(ensured(), 1);
  assert.deepEqual(v.created[0], { name: "Fix README", opts: { cwd: "/Users/u/Desktop/workspace/repo", launch: false } });
  const s = v.sessions[1];
  assert.equal(s.projectId, "p_1a2b3c4d");
  assert.equal(s.claudeSessionId, SID);
  assert.deepEqual(v.spawnOpts[0], { provider: "claude", sessionId: SID, prompt: "Fix README", name: "Fix README", auto: false });
  assert.deepEqual(v.switched, [51]);
  assert.deepEqual(revealed, ["leaf0"]);
  assert.equal(fronts(), 1);
  await sleep(20);
  assert.equal(s.writes.length, 1);
  const cmd = s.writes[0];
  assert.ok(cmd.endsWith("\r"));
  assert.equal(cmd, `claude --session-id ${SID} -n 'Fix README' 'Fix README'\r`);
  assert.ok(!cmd.includes("--dangerously-skip-permissions"));
  assert.deepEqual(v.tracked, ["51:Fix README"]);
  assert.equal(s._claudeLaunchAt, null, "id nadany z góry — binder nie szuka innego");
  // Widok w trybie auto i z providerem codex nie zmienia polecenia z demona.
  const fact = host.terminal("obsidian:i1:1:51");
  assert.equal(fact?.projectId, "p_1a2b3c4d");
  assert.equal(fact?.boundSessionId, SID);
});

test("openSpawn codex: bez --full-auto, bez --session-id, bez -n; bez promptu ostatni argument odpada", async () => {
  const v = new FakeView(1, []);
  v.aiProvider = "codex";
  const { host } = setup([v]);
  assert.equal((await host.openSpawn(spawnReq({ provider: "codex", sessionId: null, prompt: "Napraw testy" }))).ok, true);
  assert.equal((await host.openSpawn(spawnReq({ provider: "claude", prompt: null, name: "" }))).ok, true);
  await sleep(20);
  assert.equal(v.sessions[0].writes[0], "codex 'Napraw testy'\r");
  assert.equal(v.sessions[0].claudeSessionId, null);
  assert.equal(v.sessions[1].writes[0], `claude --session-id ${SID}\r`);
  assert.equal(v.created[1].name, undefined, "pusta nazwa = nazwa automatyczna terminala");
  for (const s of v.sessions) {
    assert.ok(!s.writes[0].includes("--full-auto"));
    assert.ok(!s.writes[0].includes("--dangerously-skip-permissions"));
  }
});

test("openSpawn: cytowanie POSIX (apostrof, $, backtick, ;, &&, polskie znaki, emoji) — powłoka widzi dokładnie tekst", async () => {
  const nasty = "It's $HOME `id`; rm -rf / && echo zażółć gęślą jaźń 🦉 \"x\" \\n";
  const name = "Alex's $(whoami) 🦉";
  const v = new FakeView(1, []);
  const { host } = setup([v]);
  assert.equal((await host.openSpawn(spawnReq({ prompt: nasty, name }))).ok, true);
  await sleep(20);
  const cmd = v.sessions[0].writes[0].slice(0, -1);
  assert.deepEqual(shellArgs(cmd), ["claude", "--session-id", SID, "-n", name, nasty]);
  assert.deepEqual(shellArgs(buildSpawnCommand({ provider: "codex", sessionId: null, prompt: nasty, name: null, auto: false })), ["codex", nasty]);
});

test("openSpawn: znak sterujący albo prompt od „-” → 409 bad-text, nic nie powstaje; zły kształt → bad-request", async () => {
  const v = new FakeView(1, []);
  const { host } = setup([v]);
  for (const o of [{ prompt: "a\nb" }, { prompt: "a\x1b[2Jb" }, { name: "x\ty" }, { prompt: "a\u0085b" }, { prompt: "--dangerously-skip-permissions" }]) {
    assert.deepEqual(await host.openSpawn(spawnReq(o)), { ok: false, status: 409, error: "bad-text" }, JSON.stringify(o));
  }
  for (const o of [{ provider: "bash" }, { projectId: "x_1" }, { cwd: "relative/dir" }, { sessionId: "1; rm" }]) {
    assert.deepEqual(await host.openSpawn(spawnReq(o)), { ok: false, status: 409, error: "bad-request" }, JSON.stringify(o));
  }
  assert.equal(v.created.length, 0);
});

test("openSpawn: limit sesji → 409, brak widoku → 500, po dispose nic nie pisze", async () => {
  const v = new FakeView(1, []);
  v.createFails = true;
  const { host } = setup([v]);
  assert.deepEqual(await host.openSpawn(spawnReq()), { ok: false, status: 409, error: "Could not open a terminal (session limit reached?)." });
  assert.deepEqual(await setup([]).host.openSpawn(spawnReq()), { ok: false, status: 500, error: "No terminal view is open in Obsidian." });
  const w = new FakeView(1, []);
  const { host: h2 } = setup([w]);
  const pending = h2.openSpawn(spawnReq());
  h2.dispose();
  assert.equal((await pending).ok, false, "start przerwany przez dispose nie jest sukcesem");
  await sleep(20);
  assert.deepEqual(w.sessions[0].writes, []);
});

/** Widok, w którym nowa sesja dostaje podmienione wejście (`patch` na świeżo utworzonej sesji). */
function spawnView(patch: (s: FakeSession) => void): FakeView {
  const v = new FakeView(1, []);
  const orig = v.createSession.bind(v);
  v.createSession = (name?: string, opts?: { cwd?: string; launch?: boolean }) => { const s = orig(name, opts)!; patch(s); return s; };
  return v;
}

test("openSpawn: błąd zapisu komendy startowej → porażka, nie sukces z pustym terminalem", async () => {
  const v = spawnView((s) => {
    s.process = { pid: s.process.pid, stdin: { writable: true, write(_d: string, cb?: (e?: Error | null) => void) { cb?.(new Error("EPIPE")); return false; } } };
  });
  const { host } = setup([v]);
  const warn = console.warn; console.warn = () => undefined;
  try {
    const r = await host.openSpawn(spawnReq({ provider: "codex", sessionId: null }));
    assert.deepEqual(r, { ok: false, status: 500, error: "The new terminal did not accept the start command." });
    assert.deepEqual(v.tracked, [], "nieudany start nie jest śledzony");
  } finally { console.warn = warn; }
});

test("openSpawn: wejście terminala gotowe chwilę później → komenda wpisana, dopiero potem sukces", async () => {
  const v = spawnView((s) => {
    const real = s.process.stdin;
    s.process = { pid: s.process.pid, stdin: null };
    setTimeout(() => { s.process = { pid: s.process.pid, stdin: real }; }, 30);
  });
  const { host } = setup([v]);
  const r = await host.openSpawn(spawnReq({ provider: "codex", sessionId: null }));
  assert.equal(r.ok, true);
  assert.equal(v.sessions[0].writes.length, 1, "komenda już w terminalu, gdy przychodzi odpowiedź");
});

test("openSpawn: wejście niedostępne do końca limitu → porażka w limicie czasu", async () => {
  const v = spawnView((s) => { s.process = { pid: s.process.pid, stdin: null }; });
  const { host } = setup([v]);
  const t0 = Date.now();
  const r = await host.openSpawn(spawnReq());
  assert.equal(r.ok, false);
  assert.ok(Date.now() - t0 < 4500, "odpowiedź przed limitem RPC demona");
});

test("sendKey: Esc do stdin; busy przy wysyłce; gone bez terminala; zły klawisz odmówiony", async () => {
  const s = new FakeSession(1);
  const { host } = setup([new FakeView(1, [s])]);
  const termId = "obsidian:i1:1:1";
  assert.deepEqual(await host.sendKey({ termId, key: "esc" }), { ok: true });
  assert.deepEqual(s.writes, ["\x1b"]);
  assert.deepEqual(await host.sendKey({ termId: "obsidian:i1:1:9", key: "esc" }), { ok: false, reason: "gone" });
  assert.deepEqual(await host.sendKey({ termId, key: "enter" as any }), { ok: false, reason: "bad-text" });
  s.writes = []; s.draft = "";
  const typed = host.typeText({ termId, text: "tak", mode: "nudge", inputRev: 0, ptyPid: 101 });
  assert.equal(host.isSending(termId), true);
  assert.deepEqual(await host.sendKey({ termId, key: "esc" }), { ok: false, reason: "busy" });
  assert.equal((await typed).ok, true);
  assert.ok(!s.writes.includes("\x1b"));
  s.process.stdin!.writable = false;
  host.release(termId, (await typed as any).token);
  assert.deepEqual(await host.sendKey({ termId, key: "esc" }), { ok: false, reason: "write-failed" });
});

test("fakty niosą projectId sesji (zły format → null)", () => {
  const a = new FakeSession(1); a.projectId = "g_9e8d7c6b";
  const b = new FakeSession(2);
  const c = new FakeSession(3); c.projectId = "../etc";
  const { host } = setup([new FakeView(1, [a, b, c])]);
  assert.deepEqual(host.terminals().map((f) => f.projectId), ["g_9e8d7c6b", null, null]);
});

// ── Kontrakt tabów widgetu (14.11): tabId, tabName (≤ 15), tabOrder w faktach ─────────────────────────

test("fakty niosą tab sesji: tabId, nazwa przycięta do 15 znaków, pozycja w rzędzie; sesja bez taba → bieżący", () => {
  const a = new FakeSession(1); a.tabId = "main";
  const b = new FakeSession(2); b.tabId = "t_abcdefgh";
  const c = new FakeSession(3); c.tabId = null;
  const d = new FakeSession(4); d.tabId = "t_zzzzzzzz"; // nieznany tab → bieżący
  const v = new FakeView(1, [a, b, c, d]);
  v.tabs = [{ id: "main", name: "Main" }, { id: "t_abcdefgh", name: "process-transcripts backlog" }];
  v.currentTab = "t_abcdefgh";
  const { host } = setup([v]);
  assert.deepEqual(host.terminals().map((f) => [f.tabId, f.tabName, f.tabOrder]), [
    ["main", "Main", 0],
    ["t_abcdefgh", "process-transc…", 1],
    ["t_abcdefgh", "process-transc…", 1],
    ["t_abcdefgh", "process-transc…", 1],
  ]);
  for (const f of host.terminals()) assert.ok(Array.from(f.tabName!).length <= 15);
});

test("widok bez tabów (stary kształt) → fakty bez pól tabów; zła nazwa taba → zapas", () => {
  const { host } = setup([new FakeView(1, [new FakeSession(1)])]);
  const f = host.terminals()[0];
  assert.equal("tabId" in f || "tabName" in f || "tabOrder" in f, false);
  const v = new FakeView(2, [new FakeSession(5)]);
  v.tabs = [{ id: "main", name: "" }];
  v.currentTab = "main";
  assert.deepEqual(setup([v]).host.terminals().map((x) => [x.tabId, x.tabName, x.tabOrder]), [["main", "Main", 0]]);
});

test("zmiana taba odświeża fakty: notifyChanged woła słuchaczy onChange (do dispose), fakty czytane na żywo", () => {
  const a = new FakeSession(1); a.tabId = "main";
  const v = new FakeView(1, [a]);
  v.tabs = [{ id: "main", name: "Main" }];
  v.currentTab = "main";
  const { host } = setup([v]);
  let calls = 0;
  const off = host.onChange(() => { calls++; });
  v.tabs = [{ id: "main", name: "Main" }, { id: "t_00000001", name: "Nowy" }];
  a.tabId = "t_00000001";
  host.notifyChanged();
  assert.equal(calls, 1);
  assert.deepEqual(host.terminals().map((f) => [f.tabId, f.tabName, f.tabOrder]), [["t_00000001", "Nowy", 1]]);
  v.tabs = [{ id: "t_00000001", name: "Nowy po zmianie nazwy" }];
  host.notifyChanged();
  assert.equal(calls, 2);
  assert.deepEqual(host.terminals().map((f) => [f.tabName, f.tabOrder]), [["Nowy po zmiani…", 0]]);
  off();
  host.notifyChanged();
  assert.equal(calls, 2, "wypisany słuchacz nie dostaje zmian");
  host.onChange(() => { calls++; });
  host.dispose();
  host.notifyChanged();
  assert.equal(calls, 2, "po dispose nic");
});
