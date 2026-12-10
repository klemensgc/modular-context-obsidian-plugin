import test from "node:test";
import assert from "node:assert/strict";
import { boardSafeName, buildDockAgent, fallbackDockName, hookBucket, isCliPlaceholder, isFallbackDockName, isPathName, isTempDir, sessionTitle, stripLeadingPaths, type DockFacts, type DockSessionFacts, type DockTerminalFacts } from "./dock-model";
import type { JudgeVerdict } from "./judge";
import type { ClaudeAgentInfo, TranscriptInfo } from "./claude-agents";

const NOW = 1_800_000_000_000;
const ca = (name: string): ClaudeAgentInfo => ({ sessionId: "s-1", shortId: null, name, kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/Users/x/projects/dock-board", pid: 1, startedAt: NOW - 60_000 });
const tr = (firstUser: string): TranscriptInfo => ({ mtime: NOW - 1000, firstUser, lastUser: firstUser, lastUserAt: NOW - 2000, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: firstUser ? 1 : 0, lastEvent: null });
const term = (name: string, extra: Partial<DockTerminalFacts> = {}): DockTerminalFacts => ({ name, nameLocked: false, skill: null, glyphSvg: "", active: false, lastStdoutAt: 0, lastLine: "", tracker: null, ...extra });
const facts = (f: Partial<DockFacts>): DockFacts => ({ id: "p:0:1", sid: "s-1", tr: null, workflows: [], cwd: "/Users/x/projects/dock-board", vaultPath: "/Users/x/vault", seenAt: 0, where: "Obsidian · terminal 1/1", ...f });
const name = (f: Partial<DockFacts>) => buildDockAgent(NOW, facts(f)).name;

test("CLI placeholder suggestions are recognised in every quote style", () => {
  for (const s of ['Try "fix typecheck errors"', "Try „add tests for dock-model.ts”", "Try “explain this codebase”", "Try 'refactor main.ts'", "try ‚x‘", '❯ Try "fix lint errors"']) {
    assert.equal(isCliPlaceholder(s), true, s);
  }
  for (const s of ["Fix typecheck errors in dock", "Trying a new layout", "Try to reproduce the bug", "", null, undefined]) {
    assert.equal(isCliPlaceholder(s), false, String(s));
  }
});

test("a Try placeholder never becomes the session title", () => {
  // The terminal auto-name and Claude's record both picked up the empty-prompt suggestion.
  assert.equal(name({ ca: ca('Try "fix typecheck errors"'), terminal: term('Try "fix typecheck errors"'), terminalIndex: 3 }), "dock-board · terminal 3");
  // Even a locked terminal name is not trusted when it is the placeholder.
  assert.equal(name({ terminal: term('Try "fix typecheck errors"', { nameLocked: true }), tr: tr("Rotate the agents icon") }), "Rotate the agents icon");
});

test("name order: locked name, supervisor topic, claude -n title, first prompt, terminal auto name, skill", () => {
  const verdict = { kind: "working" as any, topic: "Dock settings and pets", now: "", question: "", nudge: "", sig: "x", at: NOW };
  assert.equal(name({ terminal: term("My locked name", { nameLocked: true }), ca: ca("Claude title"), tr: tr("first prompt"), verdict }), "My locked name");
  assert.equal(name({ ca: ca("Claude title"), tr: tr("first prompt"), verdict }), "Dock settings and pets");
  // A name given with claude -n beats the first prompt (owner's decision R6).
  assert.equal(name({ ca: ca("Claude title"), tr: tr("first prompt") }), "Claude title");
  assert.equal(name({ ca: ca(""), tr: tr("first prompt"), terminal: term("auto name") }), "first prompt");
  assert.equal(name({ ca: ca(""), tr: tr(""), terminal: term("auto name") }), "auto name");
  assert.equal(name({ ca: ca('Try "x"'), terminal: term("zsh 3", { skill: "process-transcripts" }) }), "process-transcripts");
  // A restored terminal locks its old "zsh N" name: that is not a title either.
  assert.equal(name({ terminal: term("zsh 4", { nameLocked: true }), tr: tr("first prompt") }), "first prompt");
});

test("fallback: <cwd basename> · terminal N, · background, New session; a plain shell keeps its terminal name", () => {
  assert.equal(name({ ca: ca(""), terminal: term("zsh 2"), terminalIndex: 3 }), "dock-board · terminal 3");
  assert.equal(name({ id: "c:s-1", ca: ca("dock-board"), cwd: "/Users/x/projects/dock-board" }), "dock-board · terminal");
  assert.equal(name({ id: "c:s-1", ca: { ...ca(""), kind: "background" } }), "dock-board · background");
  assert.equal(name({ sid: null, terminal: term("zsh 4") }), "zsh 4");
  assert.equal(name({ sid: null, ca: undefined, cwd: "/" }), "New session");
  assert.equal(fallbackDockName("modular-context", 3), "modular-context · terminal 3");
  for (const s of ["modular-context · terminal 3", "x · background", "x · terminal", "New session", "", null]) assert.equal(isFallbackDockName(s), true, String(s));
  for (const s of ["Fix the dock", "Dock settings and pets"]) assert.equal(isFallbackDockName(s), false, s);
});

// A row was named "var/folders/…/<screenshot>.png" (a screenshot dragged into the first
// prompt locked the plugin terminal's name) and "mc-dock-mars-ab12cd-89" (a session in a temporary folder).
test("a file path or a temporary folder never names a row", () => {
  const shot = "var/folders/ab/demo/T/screenshot.png";
  const prompt = "/var/folders/ab/demo/T/screenshot.png - connect this to the demo app";
  // the locked terminal name is a path: the supervisor's topic wins, as for any generic locked name
  const verdict = { kind: "working" as any, topic: "Analytics for the demo app", now: "", question: "", nudge: "", sig: "x", at: NOW };
  assert.equal(name({ terminal: term(shot, { nameLocked: true }), tr: tr(prompt), verdict }), "Analytics for the demo app");
  // without a topic: the first prompt without the path in front of it
  assert.equal(name({ terminal: term(shot, { nameLocked: true }), ca: ca(""), tr: tr(prompt) }), "connect this to the demo app");
  // a prompt that is only a path, a terminal named after it: the fallback, not the path
  assert.equal(name({ terminal: term(shot), ca: ca(""), tr: tr("'/Users/x/Desktop/a b.png'"), terminalIndex: 2 }), "dock-board · terminal 2");
  // a session in a temporary folder: Claude's lowercased "<folder>-<hex>" and the folder itself say nothing
  const tmp = "/private/var/folders/ab/demo/T/mc-dock-mars-Ab12Cd";
  assert.equal(name({ id: "c:s-1", ca: ca("mc-dock-mars-ab12cd-89"), cwd: tmp }), "New session");
  assert.equal(name({ ca: ca(""), terminal: term("zsh 2"), cwd: tmp, terminalIndex: 4 }), "Terminal 4");
  assert.equal(name({ id: "c:s-1", ca: { ...ca(""), kind: "background" }, cwd: "/tmp/x" }), "Background session");
  // a real title in a temporary folder stays
  assert.equal(name({ ca: ca("Fix the login page"), cwd: tmp }), "Fix the login page");
  // slash commands are not paths
  assert.equal(name({ ca: ca(""), tr: tr("/review the dock") }), "/review the dock");
  for (const s of [shot, "/Users/x/a/b.png", "~/notes.md", "'/Users/x/a b/c.png'"]) assert.equal(isPathName(s), true, s);
  for (const s of ["/review", "/process-transcripts", "Fix the dock", "Podłączenie / rozłączenie", "mc-dock-mars-ab12cd-89"]) assert.equal(isPathName(s), false, s);
  assert.equal(stripLeadingPaths(prompt), "connect this to the demo app");
  assert.equal(stripLeadingPaths("no path here"), "no path here");
  assert.equal(isTempDir(tmp), true);
  assert.equal(isTempDir("/tmp/x"), true);
  assert.equal(isTempDir("/Users/x/projects"), false);
  for (const s of ["Terminal 4", "Background session"]) assert.equal(isFallbackDockName(s), true, s);
  // a name recorded earlier (closed-session memory) is checked again
  assert.equal(boardSafeName(shot, "/Users/x/vault", "interactive", "Analytics for the demo app"), "Analytics for the demo app");
  assert.equal(boardSafeName(shot, "/Users/x/vault", "interactive", null), "vault · terminal");
  assert.equal(boardSafeName("mc-dock-mars-ab12cd-89", tmp, "interactive", null), "New session");
  assert.equal(boardSafeName("Fix the dock", tmp, "interactive", "x"), "Fix the dock");
});

test("live rows carry the memory fields: closed false, closedAt null, not resumable, cwd, lastActive", () => {
  const a = buildDockAgent(NOW, facts({ ca: ca("t"), tr: tr("p") }));
  assert.equal(a.closed, false);
  assert.equal(a.closedAt, null);
  assert.equal(a.resumable, false);
  assert.equal(a.cwd, "/Users/x/projects/dock-board");
  assert.equal(a.lastActive, NOW - 1000);
});

// ── Krok 8: faza z hooków (SessionRec) ────────────────────────────────────────

const rec = (over: Partial<DockSessionFacts> = {}): DockSessionFacts => ({
  phase: "working", phaseSrc: "hook", certainty: "certain", lastHookAt: NOW - 500, lastStop: null, waitTool: null, endedAt: null, ...over,
});
const stop = { at: NOW - 400, messageHead: "Gotowe." };

test("hookBucket: każda faza przy pewnym fakcie z hooka", () => {
  assert.equal(hookBucket(rec({ phase: "working" }), NOW - 1000), "working");
  assert.equal(hookBucket(rec({ phase: "waiting" }), NOW - 1000), "needs");
  assert.equal(hookBucket(rec({ phase: "blocked" }), NOW - 1000), "needs");
  assert.equal(hookBucket(rec({ phase: "idle", lastStop: stop }), NOW - 1000), "done");
  // idle bez Stop i ended → stara logika.
  assert.equal(hookBucket(rec({ phase: "idle" }), NOW - 1000), null);
  assert.equal(hookBucket(rec({ phase: "ended", lastStop: stop }), NOW - 1000), null);
});

test("hookBucket: tylko źródło hook i pewność certain; bez lastHookAt nic", () => {
  for (const phaseSrc of ["cli", "restored"] as const) assert.equal(hookBucket(rec({ phaseSrc }), NOW - 1000), null, phaseSrc);
  for (const certainty of ["probable", "guess"] as const) assert.equal(hookBucket(rec({ certainty }), NOW - 1000), null, certainty);
  assert.equal(hookBucket(rec({ lastHookAt: null }), NOW - 1000), null);
  assert.equal(hookBucket(null, NOW), null);
  assert.equal(hookBucket(undefined, NOW), null);
});

test("hookBucket: granica 2 s względem mtime transkryptu; brak transkryptu = 0", () => {
  const mtime = NOW;
  assert.equal(hookBucket(rec({ lastHookAt: mtime - 1999 }), mtime), "working");
  assert.equal(hookBucket(rec({ lastHookAt: mtime - 2000 }), mtime), "working");
  assert.equal(hookBucket(rec({ lastHookAt: mtime - 2001 }), mtime), null);
  assert.equal(hookBucket(rec({ lastHookAt: 1 }), null), "working");
});

test("hook needs + CLI idle → needs z potwierdzeniem narzędzia, pewne", () => {
  const a = buildDockAgent(NOW, facts({ ca: ca("t"), tr: tr("p"), session: rec({ phase: "blocked", waitTool: { toolUseId: "x", toolName: "Bash" } }) }));
  assert.equal(a.group, "needs");
  assert.deepEqual(a.detail, { kind: "confirm", text: "allow Bash?" });
  assert.equal(a.certainty, "certain");
  // Bez nazwy narzędzia: dalej dawne needs() (tu: pierwszy prompt był → "asked").
  const b = buildDockAgent(NOW, facts({ ca: ca("t"), tr: tr("p"), session: rec({ phase: "waiting" }) }));
  assert.equal(b.group, "needs");
  assert.equal(b.detail.kind, "asked");
});

test("hook working + błąd w transkrypcie → working (gałąź working pierwsza)", () => {
  const t = { ...tr("p"), error: "API Error", lastEvent: "error" as const };
  const a = buildDockAgent(NOW, facts({ ca: ca("t"), tr: t, session: rec({ phase: "working" }) }));
  assert.equal(a.group, "working");
  assert.equal(a.detail.kind, "doing");
  // Bez hooka ten sam transkrypt przy CLI idle → needs/error (dzisiejsza logika).
  assert.equal(buildDockAgent(NOW, facts({ ca: ca("t"), tr: t })).detail.kind, "error");
});

test("hook bez CLI wygrywa z trackerem terminala i daje pewność", () => {
  const term2 = term("zsh 1", { tracker: { status: "working", reason: null, lastActivityAt: NOW - 1000, stateChangedAt: NOW - 5000 } });
  const a = buildDockAgent(NOW, facts({ tr: tr("p"), terminal: term2, session: rec({ phase: "idle", lastStop: stop }) }));
  assert.equal(a.group, "done");
  assert.equal(a.certainty, "certain");
});

test("świeży werdykt: starszy niż hook nie zmienia grupy, nowszy zmienia", () => {
  const t = tr("p");
  const v = (at: number): JudgeVerdict => ({ kind: "done_verified", topic: "", now: "Zrobione.", question: "", nudge: "", sig: String(Math.round(t.mtime)), at });
  const session = rec({ phase: "blocked", lastHookAt: NOW - 500 });
  const older = buildDockAgent(NOW, facts({ ca: ca("t"), tr: t, session, verdict: v(NOW - 900), verdictFresh: true }));
  assert.equal(older.group, "needs");
  const newer = buildDockAgent(NOW, facts({ ca: ca("t"), tr: t, session, verdict: v(NOW - 100), verdictFresh: true }));
  assert.equal(newer.group, "done");
  assert.equal(newer.detail.text, "Zrobione.");
});

test("brak session (albo session null) → wynik bajt w bajt jak przed hookami", () => {
  const t = { ...tr("p"), lastAssistant: "ok", question: "Which?" };
  const cases: Array<Partial<DockFacts>> = [
    { ca: ca("t"), tr: t },
    { ca: { ...ca("t"), status: "busy" }, tr: t },
    { ca: { ...ca("t"), state: "blocked", waitingFor: "dialog open" }, tr: { ...t, lastTool: "Bash ls" } },
    { tr: t, terminal: term("zsh 1", { tracker: { status: "waiting", reason: "cli-waiting", lastActivityAt: NOW - 1000, stateChangedAt: NOW - 1000 } }) },
    { sid: null, terminal: term("zsh 2") },
  ];
  for (const c of cases) {
    const base = buildDockAgent(NOW, facts(c));
    assert.deepStrictEqual(buildDockAgent(NOW, facts({ ...c, session: null })), base);
    assert.deepStrictEqual(buildDockAgent(NOW, facts({ ...c, session: undefined })), base);
    // Rekord niepewny (z CLI) też niczego nie zmienia.
    assert.deepStrictEqual(buildDockAgent(NOW, facts({ ...c, session: rec({ phaseSrc: "cli", certainty: "probable" }) })), base);
  }
});

// Multiplayer lists (who answers, where the answer goes back, the request card) name a session by its short task title,
// the project stands beside it as its own label. The board's names stay as they are.
test("sessionTitle: '<folder> · ' dropped only for the session's own folder; fallback tails become titles; project apart", () => {
  const repo = "/Users/x/work/repo";
  assert.deepEqual(sessionTitle("repo · terminal 2", repo), { title: "Terminal 2", project: "repo" });
  assert.deepEqual(sessionTitle("repo · terminal", repo), { title: "New session", project: "repo" });
  assert.deepEqual(sessionTitle("repo · background", repo), { title: "Background session", project: "repo" });
  assert.deepEqual(sessionTitle("Repo · fix login", repo), { title: "fix login", project: "repo" }, "any case");
  assert.deepEqual(sessionTitle("repo-a1f", repo), { title: "New session", project: "repo" }, "Claude's <folder>-<hex> names nothing");
  assert.deepEqual(sessionTitle("REPO-0b", repo), { title: "New session", project: "repo" });
  // A real title stays: another word in front, the folder without the separator, a dash title that is not hex.
  assert.deepEqual(sessionTitle("api · notes on the release", repo), { title: "api · notes on the release", project: "repo" });
  assert.deepEqual(sessionTitle("repository cleanup", repo), { title: "repository cleanup", project: "repo" });
  assert.deepEqual(sessionTitle("repo-docs", repo), { title: "repo-docs", project: "repo" });
  assert.deepEqual(sessionTitle("Fix the dock", repo), { title: "Fix the dock", project: "repo" });
  // A temporary folder is no project; its own prefix still goes.
  const tmp = "/private/var/folders/ab/xyz/T/mc-dock-mars-ab12cd-89";
  assert.deepEqual(sessionTitle("mc-dock-mars-ab12cd-89 · terminal 1", tmp), { title: "Terminal 1", project: null });
  assert.deepEqual(sessionTitle("Analytics", "/tmp/x"), { title: "Analytics", project: null });
  // No folder: the name as it is (the board already says "Terminal N" / "New session" without one).
  assert.deepEqual(sessionTitle("Terminal 3", ""), { title: "Terminal 3", project: null });
  assert.deepEqual(sessionTitle("repo · terminal 2", null), { title: "repo · terminal 2", project: null });
  assert.deepEqual(sessionTitle("", repo), { title: "New session", project: "repo" });
  // The board's own names are untouched.
  assert.equal(fallbackDockName("repo", 2), "repo · terminal 2");
  assert.equal(isFallbackDockName("repo · terminal 2"), true);
});
