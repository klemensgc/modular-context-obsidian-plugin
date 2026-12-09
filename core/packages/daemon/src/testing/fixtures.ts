/** Fixture'y parzystości kroku 8: realistyczne sytuacje z pracy (scenariusze) i generowana
 *  macierz faktów. Każdy fixture uruchamia się dwa razy — przez wyrocznię (LegacyDock,
 *  kopia dawnego kleju) i przez DockCore z FakeHost — na identycznych danych. */
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { ClaudeAgentInfo, TranscriptInfo } from "../core/claude-agents";
import { DockSessionRegistry } from "../core/dock-sessions";
import type { JudgeKind, JudgeVerdict } from "../core/judge";
import type { WorkflowRun } from "../core/workflows";
import type { Commander } from "../core/commander";
import { DockCore, type DockCoreDeps } from "../dock-core";
import { ProcTable } from "../proc-table";
import { SessionStore } from "../session-store";
import { FakeHost, type FakeSession, type FakeView } from "./fake-host";
import { descendantOfFixture, fixtureJudge, hostOfFixture, LegacyDock, type DockFixture, type JudgeRecorder } from "./legacy-collect";

export const NOW = 1_800_000_000_000;
export const VAULT = "/Users/x/vault";
export const JUDGE_DIR = "/Users/x/.claude/mc-dock-judge";
const sid = (n: number) => `${n.toString(16).padStart(8, "0")}-1111-4222-8333-${n.toString(16).padStart(12, "0")}`;

export function agent(over: Partial<ClaudeAgentInfo> & { sessionId: string }): ClaudeAgentInfo {
  return { shortId: null, name: "", kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/Users/x/projects/app", pid: null, startedAt: NOW - 3_600_000, ...over };
}

export function transcript(over: Partial<TranscriptInfo> = {}): TranscriptInfo {
  return { mtime: NOW - 60_000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "claude-opus-4-7", turns: 0, lastEvent: null, ...over };
}

export function verdict(kind: JudgeKind, tr: TranscriptInfo | null, over: Partial<JudgeVerdict> = {}): JudgeVerdict {
  return { kind, topic: "", now: "", question: "", nudge: "", sig: tr ? String(Math.round(tr.mtime)) : "x", at: NOW - 5_000, ...over };
}

export function baseFixture(name: string, over: Partial<DockFixture> = {}): DockFixture {
  return {
    name, now: NOW, vaultPath: VAULT, claude: [], feedOk: true, lastSuccessAt: NOW - 1_000, transcripts: {}, runs: {},
    verdicts: {}, judging: [], judgeDir: JUDGE_DIR, commanderCwd: null, seen: {}, nudgeLog: {}, archived: {},
    master: { judge: true, nudges: false }, showClosed: true, hosts: {}, pending: [], views: [], descendants: {},
    connection: { online: true, target: "api.anthropic.com", checkedAt: NOW - 10_000, outages: [], stalled: [] },
    ...over,
  };
}

const run = (id: string, state: WorkflowRun["state"], startedAt: number, done = 4): WorkflowRun =>
  ({ id, name: "nightly-digest", state, startedAt, updatedAt: startedAt + 1000, total: 10, done, phases: [], running: [] });

/** Scenariusze z prawdziwej pracy (opis w `name`). */
export function scenarios(): DockFixture[] {
  const out: DockFixture[] = [];
  {
    // 1. Jeden widok: claude pracuje, claude pyta, claude skończył, zwykły shell; sesja c: w Terminal.app.
    const A = sid(1), B = sid(2), C = sid(3), D = sid(4);
    const tA = transcript({ mtime: NOW - 3_000, firstUser: "Refactor the dock", lastTool: "Edit main.ts", lastUserAt: NOW - 60_000, turns: 3, lastEvent: "tool" });
    const tB = transcript({ mtime: NOW - 30_000, firstUser: "Start the board server", question: "Which port should the server use?", lastAssistant: "Which port should the server use?", turns: 2, lastEvent: "assistant-text" });
    const tC = transcript({ mtime: NOW - 120_000, firstUser: "Fix the tests", lastAssistant: "Build passes, tests green.", turns: 5, lastEvent: "assistant-text" });
    const tD = transcript({ mtime: NOW - 200_000, firstUser: "API: add pagination", lastAssistant: "Done.", turns: 4, lastEvent: "assistant-text", model: "claude-sonnet-4-6" });
    out.push(baseFixture("jeden widok: working / needs z pytaniem / done / shell + sesja w Terminalu", {
      claude: [
        agent({ sessionId: A, pid: 1001, status: "busy", state: "working", name: "" }),
        agent({ sessionId: B, pid: 1002, status: "waiting", state: "blocked" }),
        agent({ sessionId: C, pid: 1003, status: "idle", state: "done" }),
        agent({ sessionId: D, pid: 2001, status: "idle", cwd: "/Users/x/projects/api" }),
        // Rekordy nadzorcy i Glauki nigdy nie trafiają na tablicę.
        agent({ sessionId: sid(90), pid: 9001, cwd: JUDGE_DIR }),
        agent({ sessionId: sid(91), pid: 9002, cwd: "/tmp/mc-commander" }),
      ],
      commanderCwd: "/tmp/mc-commander",
      transcripts: { [A]: tA, [B]: tB, [C]: tC, [D]: tD },
      verdicts: { [B]: verdict("needs_input", tB, { topic: "Board server", now: "Asks for the port.", question: "Port 47823 or 47824?" }), [C]: verdict("done_verified", tC, { topic: "Dock tests", now: "Tests pass." }) },
      hosts: {
        1001: { app: "Obsidian", appPath: "/Applications/Obsidian.app", tty: "/dev/ttys001", chain: [1001, 1000, 101, 50] },
        1002: { app: "Obsidian", appPath: "/Applications/Obsidian.app", tty: "/dev/ttys002", chain: [1002, 102, 50] },
        1003: { app: "Obsidian", appPath: "/Applications/Obsidian.app", tty: "/dev/ttys003", chain: [1003, 1300, 103, 50] },
        2001: { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys004", chain: [2001, 2000, 1999] },
      },
      descendants: { "1003>103": true, "1002>102": true },
      views: [{ viewNo: 1, active: 3, sessions: [
        { id: 1, pid: 101, cwd: VAULT, name: "Refactor dock", autoNameLocked: true, glyphSvg: "<svg>1</svg>", lastStdoutAt: NOW - 2_000,
          tracker: { status: "working", reason: null, lastActivityAt: NOW - 2_000, stateChangedAt: NOW - 60_000 }, recent: ["✻ Thinking…", "Edit main.ts"] },
        { id: 2, pid: 102, cwd: VAULT, name: "zsh 2", claudeSessionId: B, glyphSvg: "<svg>2</svg>", editorEmpty: false, recent: ["❯ ", "Which port should the server use?"] },
        { id: 3, pid: 103, cwd: "/Users/x/projects/app", name: "process-transcripts 3", skillName: "process-transcripts", autoNameLocked: true, editorEmpty: true,
          tracker: { status: "to-review", reason: "claude-done", lastActivityAt: NOW - 120_000, stateChangedAt: NOW - 115_000 }, recent: ["❯", "Build passes, tests green."] },
        { id: 4, pid: 104, cwd: VAULT, name: "zsh 4", lastLine: "~/vault %", recent: ["~/vault %"] },
      ] }],
    }));
  }
  {
    // 2. Dwa widoki: claude uruchomiony ręcznie, `claude -r` (fork na nowy id), sesja jeszcze nieznana CLI; nudge.
    const E = sid(5), F = sid(6), Fold = sid(7), G = sid(8);
    const tE = transcript({ mtime: NOW - 40_000, firstUser: "Plan the release notes", lastAssistant: "Mam kontynuować?", turns: 2, lastEvent: "assistant-text" });
    const tF = transcript({ mtime: NOW - 4_000, firstUser: "Continue the migration", lastTool: "Bash npm test", lastUserAt: NOW - 30_000, turns: 9, lastEvent: "tool" });
    const tFold = transcript({ mtime: NOW - 7_200_000, firstUser: "Continue the migration", lastAssistant: "Paused.", turns: 8, lastEvent: "assistant-text" });
    const tG = transcript({ mtime: NOW - 1_000, firstUser: "Write the changelog", turns: 1, lastEvent: "user", lastUserAt: NOW - 1_000 });
    out.push(baseFixture("dwa widoki: claude ręcznie, claude -r, sesja przed CLI, nudge", {
      master: { judge: true, nudges: true },
      claude: [
        agent({ sessionId: E, pid: 3001, status: "waiting", state: "blocked", name: "release notes" }),
        agent({ sessionId: F, pid: 3002, status: "busy", state: "working" }),
        agent({ sessionId: Fold, pid: null, status: null, state: "done" }),
      ],
      transcripts: { [E]: tE, [F]: tF, [Fold]: tFold, [G]: tG },
      verdicts: { [E]: verdict("needs_decision", tE, { topic: "Release notes", now: "Asks to continue.", question: "Mam kontynuować?", nudge: "tak, kontynuuj" }),
        [F]: verdict("working", tFold, { topic: "Migration" }) },
      judging: [F],
      hosts: {
        3001: { app: "Obsidian", appPath: null, tty: "/dev/ttys010", chain: [3001, 3000, 201, 50] },
        3002: { app: "Obsidian", appPath: null, tty: "/dev/ttys011", chain: [3002, 202, 50] },
      },
      descendants: { "3001>201": true },
      nudgeLog: { [F]: { text: "tak", at: NOW - 3_600_000 } },
      views: [
        { viewNo: 1, active: 2, sessions: [
          { id: 1, pid: 201, cwd: VAULT, name: "zsh 1", editorEmpty: true, recent: ["Mam kontynuować?", "❯"] },
          { id: 2, pid: 202, cwd: "/Users/x/projects/app", name: "migration", autoNameLocked: true, claudeSessionId: Fold },
          { id: 3, pid: 203, cwd: VAULT, name: "zsh 3", destroyed: true },
        ] },
        { viewNo: 2, active: 1, sessions: [
          { id: 1, pid: 301, cwd: "/Users/x/projects/docs", name: "changelog", claudeSessionId: G, lastStdoutAt: NOW - 500 },
        ] },
      ],
    }));
  }
  {
    // 3. Sesja w tle, zamknięty terminal Obsidiana, pamięć sesji (zamknięte wiersze), archiwum.
    const H = sid(9), I = sid(10), J = sid(11), K = sid(12);
    const tH = transcript({ mtime: NOW - 2_000, firstUser: "Nightly sync", lastTool: "Read notes.md", lastUserAt: NOW - 900_000, turns: 12, lastEvent: "tool" });
    const tI = transcript({ mtime: NOW - 600_000, firstUser: "Explain the bridge", lastAssistant: "The bridge holds hooks.", turns: 2, lastEvent: "assistant-text" });
    out.push(baseFixture("sesja w tle, zamknięty terminal, pamięć sesji, archiwum", {
      claude: [
        agent({ sessionId: H, pid: 4001, kind: "background", shortId: "1a2b3c4d", status: "busy", state: "working", name: "nightly" }),
        agent({ sessionId: I, pid: 4002, status: "idle" }),
      ],
      transcripts: { [H]: tH, [I]: tI, [J]: transcript({ mtime: NOW - 7_200_000 }) },
      hosts: { 4002: { app: "Obsidian", appPath: null, tty: "/dev/ttys020", chain: [4002, 4000, 77, 50] } },
      // c:H zarchiwizowany jako "done", a pracuje → wraca; shell zarchiwizowany jako "terminal" → ukryty.
      archived: { [`c:${H}`]: "done", "p:0:1": "terminal" },
      views: [{ viewNo: 1, active: 1, sessions: [{ id: 1, pid: 401, cwd: VAULT, name: "zsh 1", lastLine: "% ls" }] }],
      registry: {
        [J]: { id: `c:${J}`, name: "Old refactor", cwd: "/Users/x/projects/old", kind: "interactive", topic: "Old refactor", report: null,
          where: "Obsidian · terminal 2/3", model: "opus 4.7", glyphSvg: "", lastActive: NOW - 7_200_000, firstSeen: NOW - 9_000_000, lastSeen: NOW - 7_000_000, closedAt: NOW - 7_000_000 },
        [K]: { id: `c:${K}`, name: "Gone session", cwd: "/Users/x/projects/gone", kind: "interactive", topic: null, report: null,
          where: "Terminal · ttys004", model: "", glyphSvg: "", lastActive: NOW - 50_000, firstSeen: NOW - 900_000, lastSeen: NOW - 3_000, closedAt: null },
      },
    }));
  }
  {
    // 4. Workflow w toku, czekający dialog z otwartą decyzją, błąd sieci (retry), widziany wiersz.
    const L = sid(13), M = sid(14), N = sid(15), O = sid(16);
    const tL = transcript({ mtime: NOW - 300_000, firstUser: "Run nightly digest", lastAssistant: "Workflow started.", turns: 3, lastEvent: "assistant-text" });
    const tM = transcript({ mtime: NOW - 900_000, firstUser: "Run nightly digest", lastAssistant: "Forked.", turns: 3, lastEvent: "assistant-text" });
    const tN = transcript({ mtime: NOW - 15_000, firstUser: "Publish the plugin", lastTool: "Bash npm publish", turns: 4, lastEvent: "tool" });
    const tO = transcript({ mtime: NOW - 25_000, firstUser: "Summarise the meeting", error: "API Error: Connection error.", networkError: true, turns: 2, lastEvent: "error" });
    out.push(baseFixture("workflow w toku, dialog z decyzją, błąd sieci, widziany wiersz", {
      claude: [
        agent({ sessionId: L, pid: 5001, status: "idle", state: "done" }),
        agent({ sessionId: N, pid: 5002, status: "waiting", state: "blocked", waitingFor: "dialog open" }),
        agent({ sessionId: O, pid: 5003, status: "idle" }),
        agent({ sessionId: M, pid: 5004, status: "idle", state: "done" }),
      ],
      transcripts: { [L]: tL, [M]: tM, [N]: tN, [O]: tO },
      runs: { [L]: [run("wf1", "running", NOW - 600_000)], [M]: [run("wf1", "running", NOW - 600_000), run("wf0", "done", NOW - 7_000_000, 10)] },
      pending: [N],
      verdicts: { [N]: verdict("needs_permission", tN, { nudge: "yes", question: "Allow npm publish?" }) },
      master: { judge: true, nudges: true },
      hosts: {
        5001: { app: "Obsidian", appPath: null, tty: null, chain: [5001, 501, 50] },
        5002: { app: "Obsidian", appPath: null, tty: null, chain: [5002, 502, 50] },
        5003: { app: "Obsidian", appPath: null, tty: null, chain: [5003, 5300, 503, 50] },
        5004: { app: "iTerm2", appPath: "/Applications/iTerm.app", tty: "/dev/ttys009", chain: [5004, 5400] },
      },
      descendants: { "5003>503": true, "5002>502": true },
      seen: { "p:0:1": NOW - 1_000 },
      views: [{ viewNo: 1, active: 1, sessions: [
        { id: 1, pid: 501, cwd: VAULT, name: "recon", autoNameLocked: true, editorEmpty: true },
        { id: 2, pid: 502, cwd: VAULT, name: "publish", editorEmpty: false, recent: ["Allow this command?", "npm publish"] },
        { id: 3, pid: 503, cwd: VAULT, name: "meeting", editorEmpty: true, recent: ["❯", "API Error: Connection error."] },
      ] }],
    }));
  }
  {
    // 5. Nieświeży feed CLI (canPrompt zawsze false, pamięć niczego nie zamyka), Codex z trackerem.
    const P = sid(17);
    const tP = transcript({ mtime: NOW - 50_000, firstUser: "Tidy imports", lastAssistant: "Done tidying.", turns: 2, lastEvent: "assistant-text" });
    out.push(baseFixture("nieświeży feed CLI i Codex z trackerem", {
      lastSuccessAt: NOW - 20_000,
      claude: [agent({ sessionId: P, pid: 6004, status: "idle" })],
      transcripts: { [P]: tP },
      hosts: { 6004: { app: "Obsidian", appPath: null, tty: null, chain: [6004, 604, 50] } },
      descendants: { "6004>604": true },
      views: [{ viewNo: 1, provider: "codex", active: 2, sessions: [
        { id: 1, pid: 601, cwd: VAULT, name: "codex 1", lastLine: "Allow command?", tracker: { status: "waiting", reason: "cli-waiting", lastActivityAt: NOW - 5_000, stateChangedAt: NOW - 5_000 } },
        { id: 2, pid: 602, cwd: VAULT, name: "codex 2", lastLine: "% ", tracker: { status: "to-review", reason: "shell-prompt", lastActivityAt: NOW - 9_000, stateChangedAt: NOW - 8_000 } },
        { id: 3, pid: 603, cwd: VAULT, name: "codex 3", lastLine: "Done.", tracker: { status: "dismissed", reason: "idle-safety", lastActivityAt: NOW - 90_000, stateChangedAt: NOW - 60_000 } },
        { id: 4, pid: 604, cwd: VAULT, name: "zsh 4", editorEmpty: true },
      ] }],
    }));
  }
  return out;
}

/** Deterministyczny PRNG (mulberry32). */
function rng(seed: number) {
  let a = seed >>> 0;
  const next = () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const int = (n: number) => Math.floor(next() * n);
  const pick = <T>(xs: readonly T[]): T => xs[int(xs.length)];
  const chance = (p: number) => next() < p;
  return { next, int, pick, chance };
}

/** Generowana macierz faktów: losowe widoki, sesje CLI, transkrypty, werdykty, trackery. */
export function matrix(seed: number): DockFixture {
  const r = rng(seed);
  const views: FakeView[] = [];
  const viewCount = 1 + r.int(2);
  let pty = 100;
  const sessions: FakeSession[] = [];
  for (let v = 0; v < viewCount; v++) {
    const n = r.int(4);
    const list: FakeSession[] = [];
    for (let i = 1; i <= n; i++) {
      const s: FakeSession = {
        id: i, pid: r.chance(0.9) ? ++pty : null, cwd: r.pick([VAULT, "/Users/x/projects/app", null]),
        name: r.pick(["zsh 1", "Refactor", 'Try "fix lint"', "process-transcripts 2", "notes"]),
        autoNameLocked: r.chance(0.4), skillName: r.chance(0.2) ? "process-transcripts" : null,
        glyphSvg: `<svg>${i}</svg>`, lastStdoutAt: r.chance(0.5) ? NOW - r.int(100_000) : 0, lastLine: r.pick(["", "% ", "Building…"]),
        tracker: r.chance(0.5) ? { status: r.pick(["working", "to-review", "dismissed", "waiting"] as const), reason: r.pick([null, "claude-done", "shell-prompt", "process-exit", "idle-safety", "cli-waiting"]), lastActivityAt: NOW - r.int(200_000), stateChangedAt: NOW - r.int(200_000) } : null,
        editorEmpty: r.chance(0.6), stdinWritable: r.chance(0.9), destroyed: r.chance(0.1), recent: ["a", "b", "c"],
      };
      list.push(s);
      sessions.push(s);
    }
    views.push({ viewNo: v + 1, sessions: list, active: list.length ? r.int(list.length) + 1 : null, provider: r.chance(0.85) ? "claude" : "codex" });
  }
  const fx = baseFixture(`macierz #${seed}`, {
    views, feedOk: r.chance(0.9), lastSuccessAt: NOW - (r.chance(0.8) ? r.int(9_000) : 15_000),
    master: { judge: r.chance(0.8), nudges: r.chance(0.5) }, showClosed: r.chance(0.7),
    connection: { online: r.pick([true, true, false, null]), target: "api.anthropic.com", checkedAt: NOW - r.int(r.chance(0.6) ? 40_000 : 90_000), outages: [], stalled: [] },
  });
  const nClaude = r.int(6);
  for (let k = 0; k < nClaude; k++) {
    const id = sid(1000 + k);
    const pid = r.chance(0.8) ? 7000 + k : null;
    const kind = r.chance(0.15) ? "background" : "interactive";
    // ~30%: agent przy pustym prompcie w terminalu hosta (ścieżka canPrompt / canRetry / nudge).
    const target = pid && sessions.length && r.chance(0.6) ? r.pick(sessions) : null;
    const ready = !!target?.pid && kind === "interactive" && r.chance(0.5);
    if (ready && target) { target.editorEmpty = true; target.stdinWritable = true; target.destroyed = false; if (target.tracker?.status === "working" && r.chance(0.6)) target.tracker = null; }
    fx.claude.push(ready ? agent({ sessionId: id, pid, status: "idle", state: null, cwd: r.pick(["/Users/x/projects/app", VAULT]) }) : agent({
      sessionId: id, pid, kind, shortId: kind === "background" ? r.pick(["1a2b3c4d", "XYZ!", null]) : null,
      state: r.pick([null, "blocked", "working", "done"] as const), status: r.pick([null, "busy", "idle", "waiting"] as const),
      waitingFor: r.chance(0.2) ? "dialog open" : null, name: r.pick(["", "named", 'Try "x"']),
      cwd: r.pick(["/Users/x/projects/app", VAULT, JUDGE_DIR, "/Users/x/projects/api"]), startedAt: NOW - r.int(10_000_000),
    }));
    // Czasem dwa rekordy tej samej sesji (dedupe).
    if (r.chance(0.1)) fx.claude.push(agent({ sessionId: id, pid: null, status: "idle" }));
    if (pid) {
      const chain = [pid, pid + 500];
      if (target?.pid) chain.push(target.pid);
      chain.push(50);
      fx.hosts[pid] = { app: r.pick(["Obsidian", "Terminal", "iTerm2", "Cursor", null]), appPath: null, tty: r.pick(["/dev/ttys001", null]), chain };
      if (target?.pid) fx.descendants[`${pid}>${target.pid}`] = ready || r.chance(0.8);
    }
    if (ready || r.chance(0.85)) {
      const tr = transcript({
        mtime: NOW - r.int(r.chance(0.2) ? 60 * 3_600_000 : 1_000_000), firstUser: r.pick(["", "Do the thing", 'Try "x"']),
        lastAssistant: r.pick(["", "Done.", "Shall I continue?"]), lastTool: r.pick(["", "Bash npm test"]), question: r.pick(["", "", "Which one?"]),
        error: r.pick(["", "API Error"]), networkError: r.chance(ready ? 0.6 : 0.3), turns: r.int(4),
        lastEvent: ready && r.chance(0.6) ? "error" : r.pick([null, "user", "assistant-text", "tool", "error"] as const), lastUserAt: r.chance(0.5) ? NOW - r.int(500_000) : null,
      });
      fx.transcripts[id] = tr;
      if (r.chance(0.5)) {
        fx.verdicts[id] = verdict(r.pick(["done_verified", "done_claimed", "needs_decision", "needs_decision", "needs_input", "needs_permission", "stuck", "error", "working", "empty"] as const),
          r.chance(0.7) ? tr : null, { topic: r.pick(["", "Topic"]), now: "now", question: r.pick(["", "Q?"]), nudge: r.pick(["", "tak", "tak", "push it", "x".repeat(50)]) });
      }
      if (r.chance(0.2)) fx.runs[id] = [run(`wf${r.int(3)}`, r.pick(["running", "done"] as const), NOW - r.int(900_000))];
    }
    if (r.chance(0.1)) fx.pending.push(id);
    if (r.chance(0.1)) fx.judging.push(id);
  }
  // Powiązania z transkryptu / attach i dane tablicy.
  for (const s of sessions) {
    if (fx.claude.length && r.chance(0.3)) s.claudeSessionId = r.pick(fx.claude).sessionId;
    if (fx.claude.length && r.chance(0.1)) s.attached = r.pick(fx.claude).sessionId;
    if (r.chance(0.2)) fx.seen[`p:0:${s.id}`] = NOW - r.int(500_000);
    if (r.chance(0.15)) fx.archived[`p:${r.int(2)}:${s.id}`] = r.pick(["done", "needs", "working", "idle", "terminal"] as const);
  }
  for (const a of fx.claude) if (r.chance(0.1)) fx.archived[`c:${a.sessionId}`] = r.pick(["done", "working", "idle"] as const);
  return fx;
}

function registryFor(fx: DockFixture): DockSessionRegistry {
  const dir = mkdtempSync(join(tmpdir(), "mc-dock-parity-"));
  const file = join(dir, "sessions.json");
  if (fx.registry) writeFileSync(file, JSON.stringify({ version: 1, sessions: fx.registry }));
  return new DockSessionRegistry({ file, saveDelayMs: 3_600_000, transcriptExists: (_cwd, s) => !!fx.transcripts[s] });
}

export function legacyFromFixture(fx: DockFixture): { legacy: LegacyDock; judge: JudgeRecorder; registry: DockSessionRegistry } {
  const judge = fixtureJudge(fx);
  const registry = registryFor(fx);
  return { legacy: new LegacyDock(fx, judge, registry), judge, registry };
}

/** DockCore na danych fixture'a: FakeHost, atrapy źródeł, ProcTable z ok=false (fallback do hostOf). */
export async function coreFromFixture(fx: DockFixture, over: Partial<DockCoreDeps> = {}, opts: { start?: boolean } = {}): Promise<{ core: DockCore; judge: JudgeRecorder; host: FakeHost; registry: DockSessionRegistry }> {
  const judge = fixtureJudge(fx);
  const registry = registryFor(fx);
  const host = (over.host as FakeHost | undefined) ?? new FakeHost(fx.views, fx.vaultPath);
  const core = new DockCore({
    host,
    persistence: { load: async () => ({ dockJudge: fx.master.judge, dockNudges: fx.master.nudges, dockList: { showClosed: fx.showClosed } }), save: async () => undefined },
    judgeCacheFile: "/nonexistent/dock-judge.json",
    judgeFactory: () => judge,
    commanderFactory: () => ({
      cwd: fx.commanderCwd, close: () => undefined,
      capabilities: () => ({ name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, maxMessageChars: 4000, maxTargets: 8 }),
    } as unknown as Commander),
    claudeBin: null,
    // Gettery: testy zmieniają fx w trakcie (stan CLI, mtime transkryptu, świeżość feedu).
    claudeAgents: {
      list: () => fx.claude, transcript: (a) => fx.transcripts[a.sessionId] ?? null,
      start: () => undefined, stop: () => undefined, get ok() { return fx.feedOk; }, get lastSuccessAt() { return fx.lastSuccessAt; },
    },
    procTable: new ProcTable({ run: () => Promise.reject(new Error("no ps in tests")) }),
    sessions: new SessionStore(),
    registry,
    workflows: { runsFor: (_cwd, s) => fx.runs[s] ?? [] },
    connection: { start: () => undefined, stop: () => undefined, snapshot: () => ({ ...fx.connection, outages: [...fx.connection.outages] }) },
    ownerIdle: async () => null,
    isLiveDescendant: descendantOfFixture(fx),
    hostOf: hostOfFixture(fx),
    focusHost: () => false,
    startServer: async () => ({ port: 1, close: () => undefined, hasPending: (s: string) => fx.pending.includes(s) }),
    notifier: null,
    // Żaden osascript w testach: bez Terminal.app (fokus i otwieranie okien jak w 3e19502).
    terminalApp: null,
    now: () => fx.now,
    ...over,
  });
  if (opts.start !== false && !(await core.start())) throw new Error("DockCore nie wystartował");
  const c = core as unknown as { seen: Map<string, number>; nudgeLog: Map<string, unknown>; archived: Map<string, string> };
  c.seen = new Map(Object.entries(fx.seen));
  c.nudgeLog = new Map(Object.entries(fx.nudgeLog));
  c.archived = new Map(Object.entries(fx.archived));
  return { core, judge, host, registry };
}
