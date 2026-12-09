import test from "node:test";
import assert from "node:assert/strict";
import { readFile, readdir, stat } from "node:fs/promises";
import { join } from "node:path";
import { ProcTable, PS_ARGS, agentOf, exeOf, parseEtime, parsePsOutput } from "./proc-table";

const SID_OBS = "3f2a9c1e-7b4d-4e8a-9c21-5d6e7f809a1b";
const SID_TERM = "1a1a1a1a-1111-4111-8111-1a1a1a1a1a1a";
const SID_APP = "2b2b2b2b-2222-4222-8222-2b2b2b2b2b2b";
const SID_CODEX = "01900000-0000-7000-8000-00000000c0de";

// Migawka w formacie `ps -axo pid=,ppid=,tty=,stat=,etime=,args=` (wyrównanie jak w prawdziwym ps).
const FIXTURE = [
  "    1     0 ??       Ss   03-04:05:06 /sbin/launchd",
  "  680     1 ??       S    03-04:05:06 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  880   680 ??       S    03-04:05:00 /Applications/Obsidian.app/Contents/Frameworks/Obsidian Helper (Renderer).app/Contents/MacOS/Obsidian Helper (Renderer) --type=renderer --user-data-dir=/Users/x/Library/Application Support/obsidian",
  " 8320   880 ??       S       07:00:10 /Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python /Users/x/.obsidian/plugins/mc/pty-host.py",
  " 8330  8320 ttys004  Ss      07:00:10 /bin/zsh -i -l",
  ` 8340  8330 ttys004  S+      07:00:09 claude --session-id ${SID_OBS}`,
  "  500     1 ??       S    1-02:03:04 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  510   500 ttys003  Ss         12:01 login -pf x",
  "  511   510 ttys003  S          12:01 -zsh",
  `  512   511 ttys003  S+         11:59 claude --model opus --session-id ${SID_TERM.toUpperCase()} "fix   the   bug"`,
  "  520   512 ttys003  S          00:03 claude agents --json --all",
  `  521   512 ??       S          00:02 /Users/x/.local/bin/claude -p "summarise   this"  --output-format json`,
  "  522   512 ??       Z          00:00 claude",
  `  600   511 ttys003  S          05:00 /opt/homebrew/lib/node_modules/@openai/codex/vendor/aarch64-apple-darwin/bin/codex -c model="gpt-5" resume ${SID_CODEX}`,
  "  700   511 ttys003  S          00:09 node /opt/homebrew/bin/codex exec \"x\"",
  "  701   700 ttys003  S          00:09 /opt/homebrew/lib/node_modules/@openai/codex/vendor/aarch64-apple-darwin/bin/codex exec --json \"x\"",
  " 1200     1 ??       S       06:00:00 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
  "  650  1200 ??       S       05:59:50 /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex -c forced_login_method=\"chatgpt\" app-server --analytics-default-enabled",
  "  900     1 ??       S       03:10:00 /Applications/iTerm.app/Contents/MacOS/iTerm2",
  "  910   900 ttys005  Ss      03:09:59 /usr/bin/login -fpl x /bin/zsh",
  "  911   910 ttys005  S       03:09:59 -zsh",
  "  912   911 ttys005  S+      03:09:00 codex",
  "  950     1 ??       S       00:40:00 /Users/x/src/modular-context-dev/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron /Users/x/src/modular-context-dev/packages/app",
  "  951   950 ttys006  Ss      00:39:00 /bin/zsh -l",
  `  952   951 ttys006  S+      00:38:00 claude --resume ${SID_APP}`,
  "  960     1 ??       S       00:20:00 /Applications/Cursor.app/Contents/MacOS/Cursor",
  "  961   960 ??       S       00:19:00 /Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin) --type=utility",
  "  962   961 ttys007  S+      00:18:00 claude",
  " 1000     1 ??       Ss      01:00:00 /Applications/Claude.app/Contents/MacOS/Claude",
  // Cykl ppid: 800 ↔ 801 (uszkodzona migawka nie może zawiesić spaceru w górę).
  "  800   801 ??       S          00:10 /bin/sh -c while true; do sleep 1; done",
  "  801   800 ??       S          00:10 /usr/bin/python3 loop.py",
  "",
  "garbage line",
].join("\n");

function fixedRun(out: string) {
  const calls: string[][] = [];
  return { calls, run: async (args: string[]) => { calls.push(args); return out; } };
}

test("parseEtime: MM:SS, HH:MM:SS, DD-HH:MM:SS i śmieci", () => {
  assert.equal(parseEtime("00:03"), 3);
  assert.equal(parseEtime("12:01"), 721);
  assert.equal(parseEtime("07:00:10"), 7 * 3600 + 0 * 60 + 10);
  assert.equal(parseEtime("03-04:05:06"), 3 * 86400 + 4 * 3600 + 5 * 60 + 6);
  assert.equal(parseEtime("1-02:03"), null);
  assert.equal(parseEtime("abc"), null);
});

test("exeOf: spacje w paczkach .app, zwykłe ścieżki i nazwy gołe", () => {
  assert.equal(exeOf("/Applications/Obsidian.app/Contents/Frameworks/Obsidian Helper (Renderer).app/Contents/MacOS/Obsidian Helper (Renderer) --type=renderer"),
    "/Applications/Obsidian.app/Contents/Frameworks/Obsidian Helper (Renderer).app/Contents/MacOS/Obsidian Helper (Renderer)");
  assert.equal(exeOf("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex -c x=\"y\" app-server"),
    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex");
  assert.equal(exeOf("/x/Updater.app/Contents/MacOS/Updater /Applications/ChatGPT.app 0"), "/x/Updater.app/Contents/MacOS/Updater");
  assert.equal(exeOf("claude --session-id x"), "claude");
  assert.equal(exeOf("-zsh"), "-zsh");
});

test("parsePsOutput: tty ??→null, stat z flagami, args ze spacjami i cudzysłowami, comm", () => {
  const procs = parsePsOutput(FIXTURE);
  assert.equal(procs.length, 31);
  const byPid = new Map(procs.map((p) => [p.pid, p]));
  const obsidianClaude = byPid.get(8340)!;
  assert.equal(obsidianClaude.tty, "ttys004");
  assert.equal(obsidianClaude.stat, "S+");
  assert.equal(obsidianClaude.comm, "claude");
  assert.equal(obsidianClaude.elapsedSec, 7 * 3600 + 0 * 60 + 9);
  assert.equal(byPid.get(680)!.tty, null);
  assert.equal(byPid.get(8330)!.stat, "Ss");
  assert.equal(byPid.get(512)!.args, `claude --model opus --session-id ${SID_TERM.toUpperCase()} "fix   the   bug"`);
  assert.equal(byPid.get(521)!.args, `/Users/x/.local/bin/claude -p "summarise   this"  --output-format json`);
  assert.equal(byPid.get(521)!.comm, "claude");
  assert.equal(byPid.get(880)!.comm, "Obsidian Helper (Renderer)");
  assert.equal(byPid.get(650)!.comm, "codex");
  assert.equal(byPid.get(700)!.comm, "node");
  assert.equal(byPid.get(511)!.comm, "-zsh");
  assert.equal(byPid.get(1)!.etime, "03-04:05:06");
});

test("agentSessions: claude/codex z sesją i bez, bez procesów pomocniczych i zombie", async () => {
  const { run, calls } = fixedRun(FIXTURE);
  const t = new ProcTable({ run, now: () => 42 });
  await t.refresh();
  assert.deepEqual(calls, [[...PS_ARGS]]);
  assert.equal(t.updatedAt, 42);
  assert.equal(t.ok, true);
  assert.deepEqual(t.agentSessions(), [
    { pid: 512, agent: "claude", sessionId: SID_TERM, tty: "ttys003", ppid: 511, cwdHint: null },
    { pid: 600, agent: "codex", sessionId: SID_CODEX, tty: "ttys003", ppid: 511, cwdHint: null },
    { pid: 912, agent: "codex", sessionId: null, tty: "ttys005", ppid: 911, cwdHint: null },
    { pid: 952, agent: "claude", sessionId: SID_APP, tty: "ttys006", ppid: 951, cwdHint: null },
    { pid: 962, agent: "claude", sessionId: null, tty: "ttys007", ppid: 961, cwdHint: null },
    { pid: 8340, agent: "claude", sessionId: SID_OBS, tty: "ttys004", ppid: 8330, cwdHint: null },
  ]);
  assert.equal(t.ttyOf(SID_TERM), "ttys003");
  assert.equal(t.ttyOf(SID_TERM.toUpperCase()), "ttys003");
  assert.equal(t.pidOf(SID_OBS), 8340);
  assert.equal(t.pidOf("00000000-0000-0000-0000-000000000000"), null);
  assert.equal(t.ttyOf("nope"), null);
});

test("agentOf: --fork-session nie przejmuje id z --resume; --version i podkomendy pomijane", () => {
  const [p] = parsePsOutput(`  5     1 ttys001  S+   00:01 claude --resume ${SID_APP} --fork-session`);
  assert.equal(agentOf(p)?.sessionId, null);
  for (const line of ["claude --version", "claude mcp list", "claude --print hi", "codex login", "codex --help"]) {
    const [q] = parsePsOutput(`  6     1 ttys001  S+   00:01 ${line}`);
    assert.equal(agentOf(q), null, line);
  }
  const [r] = parsePsOutput(`  7     1 ttys001  S+   00:01 /Users/x/.local/share/claude/versions/2.1.5 --session-id=${SID_OBS}`);
  assert.equal(agentOf(r)?.agent, "claude");
  assert.equal(agentOf(r)?.sessionId, SID_OBS);
});

test("ancestors / isDescendant: od rodzica w górę, limit i zabezpieczenie przed cyklem", async () => {
  const t = new ProcTable({ run: fixedRun(FIXTURE).run });
  await t.refresh();
  assert.deepEqual(t.ancestors(8340).map((p) => p.pid), [8330, 8320, 880, 680, 1]);
  assert.deepEqual(t.ancestors(8340, 2).map((p) => p.pid), [8330, 8320]);
  assert.deepEqual(t.ancestors(800).map((p) => p.pid), [801]);
  assert.deepEqual(t.ancestors(801).map((p) => p.pid), [800]);
  assert.deepEqual(t.ancestors(123456), []);
  assert.equal(t.isDescendant(8340, 680), true);
  assert.equal(t.isDescendant(512, 500), true);
  assert.equal(t.isDescendant(512, 680), false);
  assert.equal(t.isDescendant(512, 512), false);
  assert.equal(t.isDescendant(800, 999), false);
  assert.equal(t.get(512)?.comm, "claude");
  assert.equal(t.get(424242), undefined);
});

test("hostOf: Obsidian, Terminal (przez login), iTerm, app (Electron dev), nieznana .app, brak", async () => {
  const t = new ProcTable({ run: fixedRun(FIXTURE).run });
  await t.refresh();
  assert.deepEqual(t.hostOf(8340), { app: "obsidian", hostPid: 680 });
  assert.deepEqual(t.hostOf(512), { app: "terminal", hostPid: 500 });
  assert.deepEqual(t.hostOf(600), { app: "terminal", hostPid: 500 });
  assert.deepEqual(t.hostOf(912), { app: "iterm", hostPid: 900 });
  assert.deepEqual(t.hostOf(952), { app: "app", hostPid: 950 });
  assert.deepEqual(t.hostOf(962), { app: "unknown", hostPid: 960 });
  assert.deepEqual(t.hostOf(800), { app: "unknown", hostPid: null });
  assert.deepEqual(t.hostOf(31337), { app: "unknown", hostPid: null });
});

test("refresh w locie nie dubluje ps; błąd zostawia poprzednią migawkę", async () => {
  let calls = 0;
  let release: (s: string) => void = () => {};
  let fail = false;
  const t = new ProcTable({
    run: () => {
      calls++;
      if (fail) return Promise.reject(new Error("ps padł"));
      return new Promise<string>((r) => { release = r; });
    },
  });
  const a = t.refresh();
  const b = t.refresh();
  assert.equal(a, b);
  assert.equal(calls, 1);
  release(FIXTURE);
  await a;
  assert.equal(t.agentSessions().length, 6);
  fail = true;
  await t.refresh();
  assert.equal(calls, 2);
  assert.equal(t.ok, false);
  assert.equal(t.agentSessions().length, 6);
});

test("onChange: tylko gdy zmienił się zbiór (pid/sessionId/tty); wypisanie działa", async () => {
  let out = FIXTURE;
  const t = new ProcTable({ run: async () => out });
  const seen: number[] = [];
  const off = t.onChange((agents) => seen.push(agents.length));
  await t.refresh();
  await t.refresh();
  assert.deepEqual(seen, [6]);
  out = FIXTURE.replace("ttys007  S+      00:18:00 claude", "ttys009  S+      00:18:00 claude");
  await t.refresh();
  assert.deepEqual(seen, [6, 6]);
  out = FIXTURE.split("\n").filter((l) => !l.includes(SID_OBS)).join("\n");
  await t.refresh();
  assert.deepEqual(seen, [6, 6, 5]);
  off();
  out = FIXTURE;
  await t.refresh();
  assert.deepEqual(seen, [6, 6, 5]);
});

test("start/stop: odświeża od razu i cyklicznie, stop zatrzymuje", async () => {
  let calls = 0;
  const t = new ProcTable({ intervalMs: 10, run: async () => { calls++; return FIXTURE; } });
  t.start();
  t.start();
  await new Promise((r) => setTimeout(r, 60));
  t.stop();
  const after = calls;
  assert.ok(after >= 3, `za mało odświeżeń: ${after}`);
  await new Promise((r) => setTimeout(r, 40));
  assert.equal(calls, after);
});

test("smoke: prawdziwy ps widzi bieżący proces i jego rodzica", { skip: process.platform !== "darwin" }, async () => {
  const t = new ProcTable();
  await t.refresh();
  assert.equal(t.ok, true);
  const me = t.get(process.pid);
  assert.ok(me, "brak bieżącego procesu w tabeli");
  assert.equal(me.ppid, process.ppid);
  assert.ok(t.ancestors(process.pid).length >= 1);
  assert.equal(t.isDescendant(process.pid, process.ppid), true);
  assert.ok(Array.isArray(t.agentSessions()));
});

// Zapadka na synchroniczne wywołania w kodzie runtime demona. Dozwolone:
// - terminal-input.ts i host-app.ts — domyślne deps trybu embedded (żywy `ps`; demon wstrzykuje ProcTable),
// - fatal.ts (krok 9) — ścieżka wyjścia po nieobsłużonym wyjątku: appendFileSync do logu i unlinkSync
//   locka/gniazda, bo pętla zdarzeń może już nie dowieźć zapisu asynchronicznego.
// Pliki z KNOWN_DEBT to synchroniczny fs zastany przy kroku 5 (start, stop albo gorące ścieżki
// opisane w README); test pilnuje, by nie przybywało nowych. Spawn sync pilnuje sync-spawn.test.ts.
const ALLOWED = new Set(["core/terminal-input.ts", "core/host-app.ts", "fatal.ts"]);
const KNOWN_DEBT = new Set([
  "core/claude-agents.ts", "core/commander.ts", "core/commander-voice.ts", "core/dock-pets.ts",
  "core/dock-sessions.ts", "core/judge.ts", "core/workflows.ts",
]);

async function findSrc(): Promise<string | null> {
  for (const c of [join(process.cwd(), "src"), join(process.cwd(), "packages/daemon/src")]) {
    try {
      if ((await stat(join(c, "proc-table.ts"))).isFile()) return c;
    } catch {}
  }
  return null;
}

test("grep: brak wywołań *Sync( w src/*.ts i src/core/*.ts poza dozwolonymi i znanym długiem", async (t) => {
  const src = await findSrc();
  if (!src) return t.skip("nie znaleziono katalogu src (test uruchomiony spoza pakietu)");
  const needle = "Sync" + "(";
  const offenders: string[] = [];
  for (const dir of ["", "core"]) {
    for (const f of await readdir(join(src, dir))) {
      if (!f.endsWith(".ts") || f.endsWith(".test.ts") || f.endsWith(".d.ts")) continue;
      const rel = dir ? `${dir}/${f}` : f;
      if ((await readFile(join(src, rel), "utf8")).includes(needle)) offenders.push(rel);
    }
  }
  assert.ok(!offenders.includes("proc-table.ts"), "proc-table.ts nie może używać *Sync");
  const unexpected = offenders.filter((f) => !ALLOWED.has(f) && !KNOWN_DEBT.has(f));
  assert.deepEqual(unexpected, [], `nowe pliki z *Sync: ${unexpected.join(", ")}`);
});

test("hostApp: jak core/host-app.ts — tty, łańcuch do pierwszej .app spoza .framework, nazwa i ścieżka; nieznany pid → null", async () => {
  const t = new ProcTable({ run: fixedRun(FIXTURE).run });
  await t.refresh();
  assert.deepEqual(t.hostApp(8340), {
    app: "Obsidian", appPath: "/Applications/Obsidian.app", tty: "/dev/ttys004", chain: [8340, 8330, 8320, 880],
  });
  assert.deepEqual(t.hostApp(512), {
    app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys003", chain: [512, 511, 510, 500],
  });
  assert.deepEqual(t.hostApp(962), {
    app: "Cursor", appPath: "/Applications/Cursor.app", tty: "/dev/ttys007", chain: [962, 961],
  });
  assert.equal(t.hostApp(424242), null);
  const loop = t.hostApp(800)!;
  assert.equal(loop.app, null);
  assert.equal(loop.tty, null);
  assert.equal(loop.chain.length, 14, "cykl ppid kończy się na 14 poziomach");
});

test("hostApp (WP-FOLLOW-CUSTOMIZE C-7): sesja aplikacji Claude — spacer pomija wewnętrzną binarkę agenta (…/claude-code/<wersja>/<hash>/claude.app) i staje na Claude.app", async () => {
  const lines = [
    "    1     0 ??       Ss   03-04:05:06 /sbin/launchd",
    " 3000     1 ??       S       05:00:00 /Applications/Claude.app/Contents/MacOS/Claude",
    " 3010  3000 ??       S       04:59:00 /Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=utility",
    ` 3020  3010 ??       S       01:00:00 /Users/x/Library/Application Support/Claude/claude-code/2.1.325/485fdac4332e/claude.app/Contents/MacOS/claude --output-format stream-json --resume ${SID_OBS}`,
  ].join("\n");
  const t = new ProcTable({ run: fixedRun(lines).run });
  await t.refresh();
  assert.deepEqual(t.hostApp(3020), { app: "Claude", appPath: "/Applications/Claude.app", tty: null, chain: [3020, 3010] });
  assert.equal(t.hostOf(3020).app, "unknown", "rodzaj gospodarza: inna aplikacja (nie Obsidian ani terminal)");
  assert.equal(t.hostOf(3020).hostPid, 3000, "gospodarz = najbardziej zewnętrzny proces Claude.app, nie binarka agenta");
});
