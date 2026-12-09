/** Regresja review kroku 9: doctor sonduje te same ścieżki co runtime, a `--deep` nie czyta
 *  ustawień/MCP użytkownika i nie startuje w przypadkowym katalogu. WP1-C10: linia `launcher` (launcher
 *  `<dir>/dock-hook.sh` + shim Node z bundla), INFO `stary shim Pythona`, `claude.version`/`claude.auth`
 *  z fasady `ClaudeVersionProbe`; instalacja hooków przez `runHooks` w procesie — bez Pythona.
 *  WP1-A2 (spec D5 v2 §8.5d, K0-22d): `bins.claude.source` (settings/default, jak `configBins`) i INFO `nodePath`
 *  (`resolveHookNode`: `nodePath` z settings.json > node demona; w bundlu node aplikacji). */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { BUNDLED_SHIM, CLAUDE_PROBE_WAIT_MS, deepProbeArgs, doctorLines, probeDaemon, type ClaudeVersionSource, type DaemonProbe, type ProbeContext } from "./doctor";
import { resolveDockPaths } from "./paths";
import { stableNodePath } from "./launchd";
import { VOICE_DEFAULT_FFMPEG, VOICE_DEFAULT_WHISPER, voiceDefaultModel } from "./core/commander-voice";
import { defaultDockProfile, type VoiceBackend } from "./settings-store";
import { runHooks, type ServerProbe } from "./hooks/install";
import { launcherScript } from "./hooks/launcher";
import { sha256 } from "./hooks-check";
import { ClaudeVersionProbe } from "./claude-version";
import { ClaudeCli } from "./core/claude-cli";
import { LoginEnv, type RunResult, type Runner } from "./core/login-env";
import { MIN_CLAUDE } from "./hooks/table";

function pairs(argv: string[], flag: string): string[] {
  const out: string[] = [];
  argv.forEach((a, i) => { if (a === flag) out.push(argv[i + 1]); });
  return out;
}

function ctx(home: string, over: Partial<ProbeContext> = {}): ProbeContext {
  const dir = join(home, "dock");
  return {
    paths: resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47999" }, home }),
    bins: {}, claudeBin: null, feed: null, instanceId: "i", hosts: () => [], listening: () => true, ...over,
  };
}

test("deepProbeArgs: bez hooków, tylko ustawienia lokalne, pusty MCP w trybie strict, bez narzędzi", () => {
  const argv = deepProbeArgs();
  assert.equal(argv[0], "-p");
  assert.deepEqual(pairs(argv, "--setting-sources"), ["local"]);
  assert.deepEqual(pairs(argv, "--settings"), ['{"disableAllHooks":true}']);
  assert.ok(argv.includes("--strict-mcp-config"));
  assert.deepEqual(pairs(argv, "--mcp-config"), ['{"mcpServers":{}}']);
  assert.deepEqual(pairs(argv, "--tools"), [""]);
  assert.ok(argv.includes("--no-session-persistence"));
});

test("--deep: claude -p w neutralnym paths.judgeCwd z deepProbeArgs; bez --deep zero claude -p", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-"));
  const calls: { args: string[]; cwd?: string }[] = [];
  const run = async (_bin: string, args: string[], _t?: number, o: { cwd?: string } = {}) => {
    calls.push({ args, cwd: o.cwd });
    return { code: 0, stdout: "[]", stderr: "" };
  };
  const c = ctx(home, { claudeBin: "/bin/echo", run, feed: { ok: true, lastSuccessAt: 1 } });
  await probeDaemon(c, false);
  assert.equal(calls.length, 0);
  const p = await probeDaemon(c, true);
  assert.equal(p.deep?.ok, true);
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].args, deepProbeArgs());
  assert.equal(calls[0].cwd, c.paths.judgeCwd);
});

test("brak bins w settings.json → sonda ścieżek domyślnych runtime, oznaczona jako domyślna", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-"));
  mkdirSync(join(home, ".local", "bin"), { recursive: true });
  const codex = join(home, ".local", "bin", "codex");
  writeFileSync(codex, "#!/bin/sh\n");
  chmodSync(codex, 0o755);
  const p = await probeDaemon(ctx(home), false);
  assert.equal(p.bins.ffmpeg.path, VOICE_DEFAULT_FFMPEG);
  assert.equal(p.bins.whisper.path, VOICE_DEFAULT_WHISPER);
  assert.equal(p.bins.ffmpeg.source, "default");
  assert.deepEqual(p.bins.codex, { path: codex, ok: true, source: "default" });
  const line = doctorLines(p).find((l) => l.label === "bin codex")!;
  assert.equal(line.level, "ok");
  assert.match(line.detail, /domyślna — brak w settings\.json, uruchom dockd install/);
  // Jawne bins wygrywają i nie są oznaczane jako domyślne.
  const q = await probeDaemon(ctx(home, { bins: { ffmpeg: codex } }), false);
  assert.deepEqual(q.bins.ffmpeg, { path: codex, ok: true });
});

const NO_SERVER = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });

/** `dockd hooks install` w procesie (`runHooks`) na ścieżkach kontekstu sondy: node = bieżący proces,
 *  shim = `BUNDLED_SHIM` zapisany w `<home>/app/dock-hook.cjs` (jak `Contents/Resources/daemon/`). */
async function installHooks(c: ProbeContext, home: string, o: { codex?: boolean } = {}): Promise<{ shim: string }> {
  const shim = join(home, "app", "dock-hook.cjs");
  mkdirSync(dirname(shim), { recursive: true });
  writeFileSync(shim, BUNDLED_SHIM);
  mkdirSync(dirname(c.paths.claudeSettings), { recursive: true });
  const r = await runHooks({
    command: "install", codex: o.codex === true, claudeSettings: c.paths.claudeSettings, claudeLocalSettings: c.paths.claudeLocalSettings,
    codexHooks: c.paths.codexHooks, clientDir: c.paths.dir, port: c.paths.port, node: process.execPath, shim, cwd: home, home, env: {},
  }, { probe: NO_SERVER });
  assert.equal(r.result, "installed");
  return { shim };
}

test("krok 10 + C10: hooks.claude / hooks.codex / launcher — poziomy z plików na dysku (po dockd hooks install i bez)", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-"));
  const c = ctx(home);
  const emptyProbe = await probeDaemon(c, false);
  const empty = doctorLines(emptyProbe);
  const level = (lines: ReturnType<typeof doctorLines>, label: string) => lines.find((l) => l.label === label)!;
  assert.equal(level(empty, "hooks.claude").level, "warn");
  assert.equal(level(empty, "hooks.claude").detail, "nie zainstalowane (dockd hooks install)");
  // Brak hooks.json: warn, gdy codex jest w PATH plista (np. /opt/homebrew/bin), inaczej info.
  assert.equal(level(empty, "hooks.codex").level, emptyProbe.bins.codex.ok ? "warn" : "info");
  assert.equal(level(empty, "launcher").level, "warn");
  assert.equal(level(empty, "launcher").detail, `brak ${c.paths.hookLauncher} — nie zainstalowane (dockd hooks install)`);
  assert.equal(empty.some((l) => l.label === "shim"), false, "linia sondy kopii dock-hook.py zastąpiona linią launcher");
  assert.deepEqual(emptyProbe.legacyShimPy, { path: c.paths.legacyShimPy, present: false, referenced: false });
  assert.equal(empty.some((l) => l.label === "stary shim Pythona"), false, "bez starego shima — bez linii");
  assert.equal(emptyProbe.tcc.terminal, "not-checked", "bez Terminal.app w kontekście sondy");
  assert.equal(level(empty, "tcc.terminal").level, "info");

  const { shim } = await installHooks(c, home, { codex: true });
  const probe = await probeDaemon(c, false);
  const lines = doctorLines(probe);
  assert.equal(level(lines, "hooks.claude").level, "ok", level(lines, "hooks.claude").detail);
  assert.equal(level(lines, "launcher").level, "ok", level(lines, "launcher").detail);
  assert.equal(level(lines, "launcher").detail,
    `node ${process.execPath}, shim ${shim} (sha256 ${sha256(Buffer.from(BUNDLED_SHIM, "utf8")).slice(0, 12)}…, zgodny z demonem)`);
  assert.deepEqual([probe.shim.node, probe.shim.nodeOk, probe.shim.shim, probe.shim.shimOk], [process.execPath, true, shim, true]);
  assert.equal(level(lines, "hooks.codex").level, "warn", "wpisy są, zatwierdzeń brak");
  assert.match(level(lines, "hooks.codex").detail, /zatwierdzone 0\/6/);
  // JSON z /api/health?probe=1 (CLI renderuje dokument demona) daje te same linie.
  assert.deepEqual(doctorLines(JSON.parse(JSON.stringify(probe))), lines);

  // Interpreter z polecenia SessionStart zniknął z dysku → warn (sprawdzane asynchronicznie w probeHooks).
  const installed = readFileSync(c.paths.claudeSettings, "utf8");
  const writeClaude = (text: string) => { assert.notEqual(text, installed, "podmiana zaszła"); writeFileSync(c.paths.claudeSettings, text); };
  writeClaude(installed.replace(`/bin/sh ${c.paths.hookLauncher}`, `/nie/ma/sh ${c.paths.hookLauncher}`));
  const gone = level(doctorLines(await probeDaemon(c, false)), "hooks.claude");
  assert.equal(gone.level, "warn", gone.detail);
  assert.match(gone.detail, /interpreter \/nie\/ma\/sh nie istnieje/);
  writeFileSync(c.paths.claudeSettings, installed);

  // Launcher: shim innej wersji → warn; brak shima → warn; ręczna edycja → fail; node spoza dysku → warn.
  const launcherLine = async () => level(doctorLines(await probeDaemon(c, false)), "launcher");
  writeFileSync(shim, BUNDLED_SHIM + "\n// inna budowa\n");
  assert.match((await launcherLine()).detail, /^shim z innej wersji niż demon/);
  assert.equal((await launcherLine()).level, "warn");
  rmSync(shim);
  const noShim = await launcherLine();
  assert.equal(noShim.level, "warn");
  assert.match(noShim.detail, /node albo shim nie istnieje .*: shim /);
  writeFileSync(shim, BUNDLED_SHIM);
  const launcherText = readFileSync(c.paths.hookLauncher, "utf8");
  writeFileSync(c.paths.hookLauncher, launcherText + "echo moje\n");
  const edited = await launcherLine();
  assert.equal(edited.level, "fail");
  assert.equal(edited.detail, `${c.paths.hookLauncher} zmieniony ręcznie — dockd hooks install`);
  // Przez launcherScript, nie podmianą tekstu: ścieżka node ze spacją (budowa w ~/Library/Application Support) stoi w '…'.
  writeFileSync(c.paths.hookLauncher, launcherScript("/nie/ma/node", shim));
  const noNode = await launcherLine();
  assert.equal(noNode.level, "warn", noNode.detail);
  assert.match(noNode.detail, /: node \/nie\/ma\/node — uruchom moduleONE albo dockd hooks install$/);
  writeFileSync(c.paths.hookLauncher, launcherText);
  assert.equal((await launcherLine()).level, "ok");

  // Stary shim Pythona: plik w <dir> bez wpisu → INFO „nieużywany”; wpis SessionStart na nim → hooks.claude warn + INFO „wskazywany”.
  writeFileSync(c.paths.legacyShimPy, "# stary shim\n");
  let p = await probeDaemon(c, false);
  assert.deepEqual(p.legacyShimPy, { path: c.paths.legacyShimPy, present: true, referenced: false });
  assert.deepEqual(level(doctorLines(p), "stary shim Pythona"), { level: "info", label: "stary shim Pythona",
    detail: `${c.paths.legacyShimPy} — nieużywany (zostaje na dysku do odinstalowania)` });
  writeClaude(installed.replace(`/bin/sh ${c.paths.hookLauncher}`, `/bin/sh ${c.paths.legacyShimPy}`));
  p = await probeDaemon(c, false);
  assert.deepEqual(p.legacyShimPy, { path: c.paths.legacyShimPy, present: true, referenced: true });
  assert.equal(level(doctorLines(p), "stary shim Pythona").level, "info");
  assert.match(level(doctorLines(p), "stary shim Pythona").detail, /wskazywany przez hooki; dockd hooks install przełączy je na node$/);
  assert.equal(level(doctorLines(p), "hooks.claude").level, "warn", "stary shim działa, dopóki jest Python — warn, nie fail");
  assert.match(level(doctorLines(p), "hooks.claude").detail, /hooki używają shima Pythona — dockd hooks install przełączy je na node$/);
  rmSync(c.paths.legacyShimPy);
  assert.match(level(doctorLines(await probeDaemon(c, false)), "stary shim Pythona").detail, /\(brak pliku\) — wskazywany/);
  writeFileSync(c.paths.claudeSettings, installed);

  // Stary wpis w settings.local.json → fail, mimo kompletnego zestawu.
  writeFileSync(c.paths.claudeLocalSettings, JSON.stringify({ hooks: { PermissionRequest: [{ matcher: "*", hooks: [
    { type: "command", command: "MC_DESK_BOARD=1 /usr/local/bin/python /x/dock-hook.py", timeout: 620 }] }] } }));
  assert.equal(level(doctorLines(await probeDaemon(c, false)), "hooks.claude").level, "fail");
  // --deep z zatwierdzeniami z codex app-server (atrapa).
  const codexBin = join(home, ".local", "bin", "codex");
  mkdirSync(join(home, ".local", "bin"), { recursive: true });
  writeFileSync(codexBin, "#!/bin/sh\n");
  chmodSync(codexBin, 0o755);
  const keys: string[] = [];
  const deep = await probeDaemon(ctx(home, {
    run: async () => ({ code: 1, stdout: "", stderr: "" }),
    codexHooksList: async (_bin, dir) => {
      const { checkCodexEntries, codexTrustKeys } = await import("./hooks-check");
      const path = join(dir, "hooks.json");
      for (const k of codexTrustKeys(path, checkCodexEntries({ path, text: readFileSync(path, "utf8") }, 47999, true).ours)) keys.push(k.key);
      return { data: [{ hooks: keys.map((key) => ({ key, trustStatus: "trusted" })) }] };
    },
  }), true);
  assert.equal(keys.length, 6);
  assert.equal(deep.hooksCodex.level, "ok", deep.hooksCodex.detail);
  assert.match(deep.hooksCodex.detail, /codex app-server/);
});

// ── WP1-C10 · Claude Code z fasady wersji (spec D1 v2 §8.1, K0-22b, K0-19a) ─────────────────────

const BIN = "/Users/u/.local/bin/claude";
const RUN_BASE: Omit<RunResult, "stdout" | "code"> = { signal: null, timedOut: false, truncated: false, matched: false, error: null };
const out = (code: number | null, stdout: string, over: Partial<RunResult> = {}): RunResult => ({ ...RUN_BASE, code, stdout: Buffer.from(stdout), ...over });
/** Atrapa powłoki logowania (nigdy nie startuje `/bin/zsh`; wzór z claude-version.test.ts). */
const fakeLogin: Runner = async (_file, args) => out(null, `${args[3]}PATH=/usr/bin:/bin\0${args[4]}`, { matched: true });

function facadeWith(o: { version?: () => RunResult | Promise<RunResult>; auth?: () => RunResult | Promise<RunResult>; exec?: (p: string) => Promise<boolean>; bins?: { claude?: string | null } } = {}) {
  const calls: string[] = [];
  const run: Runner = async (_file, args) => {
    calls.push(args.join(" "));
    if (args[0] === "--version") return o.version ? o.version() : out(0, "2.1.310 (Claude Code)\n");
    if (args[0] === "auth") return o.auth ? o.auth() : out(0, `{"loggedIn": true, "authMethod": "claude.ai"}`);
    return out(127, "");
  };
  const cli = new ClaudeCli({
    bins: () => o.bins ?? {}, home: "/Users/u", run, isExecutable: o.exec ?? (async (p) => p === BIN),
    loginEnv: new LoginEnv({ run: fakeLogin, env: () => ({ HOME: "/Users/u" }) }),
  });
  return { facade: new ClaudeVersionProbe(cli), calls };
}

test("C10 · claude.version i claude.auth z fasady ClaudeVersionProbe: wersja bez nowego --version, auth status asynchronicznie (pamięć 10 min), --deep wymusza", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-claude-"));
  const { facade, calls } = facadeWith();
  const c = ctx(home, { claudeVersion: facade });
  const line = (p: DaemonProbe, label: string) => doctorLines(p).find((l) => l.label === label);
  let p = await probeDaemon(c, false);
  assert.deepEqual(p.claude, { state: "found", version: "2.1.310", minOk: true, min: MIN_CLAUDE, loggedIn: true });
  assert.deepEqual(line(p, "claude.version"), { level: "ok", label: "claude.version", detail: `2.1.310 (≥ ${MIN_CLAUDE})` });
  assert.deepEqual(line(p, "claude.auth"), { level: "ok", label: "claude.auth", detail: "zalogowany (claude auth status)" });
  assert.deepEqual(calls, ["--version", "auth status"], "jedno --version i jedno auth status");
  const labels = doctorLines(p).map((l) => l.label);
  assert.ok(labels.indexOf("claude.version") > labels.indexOf("bin ffmpeg") && labels.indexOf("claude.auth") < labels.indexOf("claude agents --json"),
    "linie Claude Code po binarkach, przed feedem");
  // Drugi doctor bez --deep: ani --version (fasada pamięta), ani auth status (pamięć 10 min ClaudeCli).
  await probeDaemon(c, false);
  assert.deepEqual(calls, ["--version", "auth status"]);
  // --deep: auth status bez pamięci, wersja nadal z migawki (to nie jest rescan).
  p = await probeDaemon(c, true);
  assert.deepEqual(calls, ["--version", "auth status", "auth status"]);
  assert.equal(p.claude?.loggedIn, true);
  // Sonda startowa demona (`start()`) w locie + doctor: jedno --version (ta sama instancja ClaudeCli).
  const fresh = facadeWith();
  void fresh.facade.start();
  await probeDaemon(ctx(home, { claudeVersion: fresh.facade }), false);
  assert.deepEqual(fresh.calls, ["--version", "auth status"]);
  // Wersja z system/init zadania (noteInitVersion) wygrywa — doctor czyta tę samą migawkę co /api/health.
  fresh.facade.cli.noteInitVersion("2.1.320");
  assert.equal((await probeDaemon(ctx(home, { claudeVersion: fresh.facade }), false)).claude?.version, "2.1.320");
  assert.deepEqual(fresh.calls, ["--version", "auth status"]);
  // JSON z /api/health?probe=1 daje te same linie (renderer CLI).
  assert.deepEqual(doctorLines(JSON.parse(JSON.stringify(p))), doctorLines(p));
  // Bez fasady w kontekście (tryb embedded, starszy demon): brak pola i linii.
  const none = await probeDaemon(ctx(home), false);
  assert.equal("claude" in none, false);
  assert.equal(doctorLines(none).some((l) => l.label.startsWith("claude.")), false);
});

test("C10 · claude.auth: niezalogowany → FAIL (tekst D1 §12), niejednoznaczne → info; claude.version: starsza → warn, nieznana → warn", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-claude-"));
  const get = async (o: Parameters<typeof facadeWith>[0], deep = false) => {
    const p = await probeDaemon(ctx(home, { claudeVersion: facadeWith(o).facade }), deep);
    const lines = doctorLines(p);
    return { p, version: lines.find((l) => l.label === "claude.version")!, auth: lines.find((l) => l.label === "claude.auth")!, lines };
  };
  const notLogged = await get({ auth: () => out(1, `{"loggedIn": false}`) });
  assert.equal(notLogged.p.claude?.loggedIn, false);
  assert.deepEqual(notLogged.auth, { level: "fail", label: "claude.auth", detail: "Claude Code nie jest zalogowany. Otwórz Terminal, wpisz claude i /login." });
  assert.ok(notLogged.lines.some((l) => l.level === "fail"), "dockd doctor kończy się kodem 1");
  const textual = await get({ auth: () => out(1, "Not logged in. Run claude to log in.\n") });
  assert.equal(textual.auth.level, "fail");
  for (const auth of [() => out(1, "error: unknown command 'auth'\n"), () => out(null, "", { timedOut: true }), () => out(2, "")]) {
    const r = await get({ auth });
    assert.equal(r.p.claude?.loggedIn, null);
    assert.deepEqual([r.auth.level, r.auth.detail], ["info", "nie da się ustalić (claude auth status bez jednoznacznej odpowiedzi albo w toku)"]);
  }
  const old = await get({ version: () => out(0, "2.1.290 (Claude Code)\n") });
  assert.deepEqual([old.p.claude?.version, old.p.claude?.minOk], ["2.1.290", false]);
  assert.deepEqual(old.version, { level: "warn", label: "claude.version", detail: `2.1.290 < ${MIN_CLAUDE} — zaktualizuj Claude Code (claude update)` });
  const unknown = await get({ version: () => out(1, "") });
  assert.deepEqual([unknown.version.level, unknown.p.claude?.version, unknown.p.claude?.minOk], ["warn", null, null]);
  assert.match(unknown.version.detail, /^wersja nieznana/);
  assert.equal(unknown.auth.level, "ok", "logowanie sprawdzane niezależnie od wersji");
});

test("C10 · Claude Code bez binarki, przy bins.claude=null, w toku i przy zawieszonym auth status (limit czekania)", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-claude-"));
  const claudeLines = (p: DaemonProbe) => doctorLines(p).filter((l) => l.label.startsWith("claude."));
  // Brak binarki i bins.claude = null: stan `missing`, bez spawnu; linie tylko przy rozjeździe z feedem.
  for (const o of [{ exec: async () => false }, { bins: { claude: null }, exec: async (p: string) => { throw new Error(`fs: ${p}`); } }]) {
    const { facade, calls } = facadeWith(o);
    const p = await probeDaemon(ctx(home, { claudeVersion: facade }), false);
    assert.deepEqual(p.claude, { state: "missing", version: null, minOk: null, min: MIN_CLAUDE, loggedIn: null });
    assert.deepEqual(claudeLines(p), [], "brak binarki pokazuje już `bin claude`");
    assert.deepEqual(calls, [], "żadnego claude --version ani auth status");
  }
  const feedBin = join(home, "claude");
  writeFileSync(feedBin, "#!/bin/sh\n");
  chmodSync(feedBin, 0o755);
  const split = await probeDaemon(ctx(home, { claudeBin: feedBin, feed: { ok: true, lastSuccessAt: 1 }, claudeVersion: facadeWith({ exec: async () => false }).facade }), false);
  assert.deepEqual(claudeLines(split), [{ level: "warn", label: "claude.version", detail: "zadania nie znalazły binarki claude, którą widzi feed — uruchom ponownie tablicę" }]);
  // Pierwsze wyszukiwanie jeszcze trwa (fasada bez wyniku w limicie) → info, bez claude.auth.
  const pending: ClaudeVersionSource = { info: () => null, cli: { version: () => new Promise<string | null>(() => undefined), authStatus: async () => true } };
  const t0 = Date.now();
  const pp = await probeDaemon(ctx(home, { claudeVersion: pending, claudeWaitMs: 30 }), false);
  assert.ok(Date.now() - t0 < 2000, "limit czekania działa");
  assert.equal(pp.claude?.state, "pending");
  assert.deepEqual(claudeLines(pp), [{ level: "info", label: "claude.version", detail: "wyszukiwanie binarki jeszcze trwa — sprawdź ponownie za chwilę" }]);
  // auth status zawieszony dłużej niż limit → loggedIn null (info), wersja z migawki.
  const hung = await probeDaemon(ctx(home, { claudeVersion: facadeWith({ auth: () => new Promise<RunResult>(() => undefined) }).facade, claudeWaitMs: 50 }), false);
  assert.deepEqual([hung.claude?.state, hung.claude?.version, hung.claude?.loggedIn], ["found", "2.1.310", null]);
  assert.equal(claudeLines(hung).find((l) => l.label === "claude.auth")?.level, "info");
  assert.ok(CLAUDE_PROBE_WAIT_MS < 10_000, "doctor CLI czeka na /api/health?probe=1 10 s");
});

test("krok 11: tcc.terminal — pasywnie lastTcc bez --deep, probeTcc tylko z --deep; denied = warn ze wskazówką", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-tcc-"));
  let probes = 0;
  const terminalApp = { lastTcc: "denied" as const, probeTcc: async () => { probes++; return "ok" as const; } };
  const c = { ...ctx(home), terminalApp };
  const passive = await probeDaemon(c, false);
  assert.equal(passive.tcc.terminal, "denied");
  assert.equal(probes, 0, "bez --deep żadnego osascript");
  const line = doctorLines(passive).find((l) => l.label === "tcc.terminal")!;
  assert.equal(line.level, "warn");
  assert.match(line.detail, /Automatyzacja/);
  const deep = await probeDaemon({ ...c, run: async () => ({ code: 0, stdout: "OK", stderr: "" }) }, true);
  assert.equal(deep.tcc.terminal, "ok");
  assert.equal(probes, 1);
  assert.equal(doctorLines(deep).find((l) => l.label === "tcc.terminal")!.level, "ok");
  for (const state of ["not-running", "error", "not-checked"] as const) {
    const p = await probeDaemon({ ...ctx(home), terminalApp: { lastTcc: state, probeTcc: async () => state } }, false);
    assert.equal(doctorLines(p).find((l) => l.label === "tcc.terminal")!.level, "info", state);
  }
});

test("WP1-D9: voice.wav — tor WAV whispera (whisper-cli + model, bez ffmpeg), poziomy wg plików i voice.backend", async () => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-voice-"));
  mkdirSync(join(home, "bin"), { recursive: true });
  const whisper = join(home, "bin", "whisper-cli"), ffmpeg = join(home, "bin", "ffmpeg"), model = voiceDefaultModel(home);
  writeFileSync(whisper, "#!/bin/sh\n");
  chmodSync(whisper, 0o755);
  // Jawne bins: ścieżki domyślne (/opt/homebrew/bin) mogą istnieć na maszynie testowej.
  const bins = { whisper, ffmpeg };
  const line = (p: DaemonProbe) => doctorLines(p).find((l) => l.label === "voice.wav")!;
  const profile = (backend: VoiceBackend, language: "pl" | "en" = "pl") => ({ ...defaultDockProfile(), language, voice: { backend, appleServerConsent: false } });

  let p = await probeDaemon(ctx(home, { bins }), false);
  assert.deepEqual(p.voice, { wav: false, page: false, model: { path: model, ok: false }, backend: null, language: null });
  assert.equal(line(p).level, "warn", "whisper-cli jest, modelu brak");
  assert.match(line(p).detail, /brak modelu .*ggml-large-v3-turbo\.bin/);

  mkdirSync(join(home, ".cache", "whisper"), { recursive: true });
  writeFileSync(model, "synthetic model");
  p = await probeDaemon(ctx(home, { bins }), false);
  assert.equal(p.voice?.wav, true);
  assert.equal(p.voice?.page, false, "tor strony wymaga ffmpeg");
  assert.equal(p.bins.ffmpeg.ok, false);
  assert.equal(line(p).level, "ok");
  assert.match(line(p).detail, /bez ffmpeg/);
  assert.match(line(p).detail, /tor strony \(ffmpeg\): nie/);
  assert.doesNotMatch(line(p).detail, /-l /, "bez profilu język nieznany");
  assert.ok(doctorLines(p).findIndex((l) => l.label === "voice.wav") > doctorLines(p).findIndex((l) => l.label === "bin ffmpeg"), "zaraz po binarkach");

  assert.match(line(await probeDaemon(ctx(home, { bins, profile: profile("auto", "en") }), false)).detail, /-l en/);
  writeFileSync(ffmpeg, "#!/bin/sh\n");
  chmodSync(ffmpeg, 0o755);
  p = await probeDaemon(ctx(home, { bins, profile: profile("whisper") }), false);
  assert.deepEqual([p.voice?.wav, p.voice?.page, p.voice?.backend, p.voice?.language], [true, true, "whisper", "pl"]);
  assert.match(line(p).detail, /-l pl; tor strony \(ffmpeg\): tak/);

  for (const backend of ["speech-device", "speech-server", "off"] as VoiceBackend[]) {
    const l = line(await probeDaemon(ctx(home, { bins, profile: profile(backend) }), false));
    assert.equal(l.level, "info", backend);
    assert.match(l.detail, new RegExp(`nieużywany: voice\\.backend=${backend}`));
  }

  // Bez whisper-cli: opcja zaawansowana (info), chyba że whisper wybrano jawnie (warn).
  const noWhisper = { whisper: join(home, "bin", "brak-whisper"), ffmpeg };
  p = await probeDaemon(ctx(home, { bins: noWhisper }), false);
  assert.equal(p.voice?.wav, false);
  assert.equal(line(p).level, "info");
  assert.match(line(p).detail, /brak whisper-cli .*opcja zaawansowana/);
  const explicit = line(await probeDaemon(ctx(home, { bins: noWhisper, profile: profile("whisper") }), false));
  assert.equal(explicit.level, "warn");
  assert.match(explicit.detail, /^voice\.backend=whisper, ale brak whisper-cli/);
  // Własna ścieżka modelu (ProbeContext.whisperModel) wygrywa z domyślną.
  p = await probeDaemon(ctx(home, { bins, whisperModel: join(home, "inny.bin") }), false);
  assert.deepEqual(p.voice?.model, { path: join(home, "inny.bin"), ok: false });
  // JSON starszego demona bez `voice` → brak linii (renderer CLI nie pada).
  const { voice: _omit, ...older } = p;
  assert.equal(doctorLines(older as DaemonProbe).some((l) => l.label === "voice.wav"), false);
  assert.equal(doctorLines(p).filter((l) => l.level === "fail").some((l) => l.label === "voice.wav"), false, "głos nigdy nie daje FAIL (kod wyjścia doctora)");
});

// ── WP1-A2: bins.claude.source i INFO nodePath (spec D5 v2 §8.5d) ──────────────────────────────────────────

test("A2 · bins.claude.source: klucz w settings.json (także null) = settings, brak = default; linia bez rady dockd install", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-a2-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const bin = join(home, "bin", "claude");
  mkdirSync(dirname(bin), { recursive: true });
  writeFileSync(bin, "#!/bin/sh\n");
  chmodSync(bin, 0o755);
  const claudeLine = (p: DaemonProbe) => doctorLines(p).find((l) => l.label === "bin claude")!;
  // Brak klucza: ścieżka z wyszukiwania (K0-19a) — default.
  const searched = await probeDaemon(ctx(home, { claudeBin: bin, feed: { ok: true, lastSuccessAt: 1 } }), false);
  assert.deepEqual(searched.bins.claude, { path: bin, ok: true, source: "default" });
  assert.deepEqual([claudeLine(searched).level, claudeLine(searched).detail], ["ok", `${bin} (wyszukana — brak bins.claude w settings.json)`]);
  assert.doesNotMatch(claudeLine(searched).detail, /dockd install/, "w moduleONE brak bins.claude to stan normalny");
  // Jawna ścieżka w settings.json.
  const set = await probeDaemon(ctx(home, { bins: { claude: bin }, claudeBin: bin, feed: { ok: true, lastSuccessAt: 1 } }), false);
  assert.deepEqual(set.bins.claude, { path: bin, ok: true, source: "settings" });
  assert.equal(claudeLine(set).detail, bin);
  // Jawne wyłączenie (null) też pochodzi z settings.json.
  const off = await probeDaemon(ctx(home, { bins: { claude: null } }), false);
  assert.deepEqual(off.bins.claude, { path: null, ok: false, disabled: true, source: "settings" });
  assert.deepEqual([claudeLine(off).level, claudeLine(off).detail], ["fail", "wyłączony w settings.json"]);
  // Brak klucza i brak binarki: default, FAIL bez dopisku o wyszukiwaniu ścieżki, której nie ma.
  const missing = await probeDaemon(ctx(home), false);
  assert.deepEqual(missing.bins.claude, { path: null, ok: false, source: "default" });
  assert.equal(claudeLine(missing).level, "fail");
  assert.match(claudeLine(missing).detail, /^nie znaleziono/);
  // Pozostałe binarki bez zmian: `source` tylko przy domyślnej ścieżce, z dotychczasową radą.
  assert.equal(set.bins.ffmpeg.source, "default");
  assert.match(doctorLines(set).find((l) => l.label === "bin ffmpeg")!.detail, /domyślna — brak w settings\.json, uruchom dockd install/);
  // JSON z /api/health?probe=1 daje te same linie.
  assert.deepEqual(doctorLines(JSON.parse(JSON.stringify(searched))), doctorLines(searched));
});

test("A2 · INFO nodePath: nodePath z settings.json > node demona (stableNodePath); bundel aplikacji pomija ustawienie", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-a2-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const c = ctx(home, { script: join(home, "repo/packages/daemon/dist/dockd.cjs") });
  const nodeLine = (p: DaemonProbe) => doctorLines(p).find((l) => l.label === "nodePath");
  // Brak settings.json → default = stableNodePath(execPath) demona.
  const def = await probeDaemon(c, false);
  assert.deepEqual(def.nodePath, { path: await stableNodePath(process.execPath), source: "default", bundle: false });
  assert.deepEqual(nodeLine(def), { level: "info", label: "nodePath",
    detail: `${await stableNodePath(process.execPath)} (domyślna: node demona — dockd config set nodePath=… zmienia) — node dla dockd install i dockd hooks install bez --node` });
  // nodePath w pliku ustawień demona (sekcja CLI) — czytany z dysku przy każdej sondzie.
  mkdirSync(dirname(c.paths.settings), { recursive: true });
  writeFileSync(c.paths.settings, JSON.stringify({ version: 1, nodePath: "/opt/node-22/bin/node" }));
  const fromFile = await probeDaemon(c, false);
  assert.deepEqual(fromFile.nodePath, { path: "/opt/node-22/bin/node", source: "settings", bundle: false });
  assert.match(nodeLine(fromFile)!.detail, /^\/opt\/node-22\/bin\/node \(nodePath z settings\.json\) — /);
  // Wartość nieabsolutna albo zły JSON → default (jak `readNodePathSetting`).
  writeFileSync(c.paths.settings, JSON.stringify({ version: 1, nodePath: "node" }));
  assert.equal((await probeDaemon(c, false)).nodePath?.source, "default");
  writeFileSync(c.paths.settings, "{");
  assert.equal((await probeDaemon(c, false)).nodePath?.source, "default");
  // Jawne pola kontekstu (testy) wygrywają z plikiem i z process.execPath.
  const injected = await probeDaemon({ ...c, nodePath: "/x/node", execPath: "/y/node" }, false);
  assert.deepEqual(injected.nodePath, { path: "/x/node", source: "settings", bundle: false });
  const noSetting = await probeDaemon({ ...c, nodePath: null, execPath: "/y/node" }, false);
  assert.deepEqual(noSetting.nodePath, { path: "/y/node", source: "default", bundle: false }, "nieistniejący execPath → bez zmian");
  // Demon z bundla moduleONE.app: node aplikacji (execPath), nodePath z ustawień pomijany (jak resolveHookNode).
  const app = await probeDaemon({ ...c, nodePath: "/x/node", execPath: "/Applications/moduleONE.app/Contents/Helpers/node",
    script: "/Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs" }, false);
  assert.deepEqual(app.nodePath, { path: "/Applications/moduleONE.app/Contents/Helpers/node", source: "default", bundle: true });
  assert.match(nodeLine(app)!.detail, /\(node aplikacji moduleONE; nodePath z settings\.json pomijany\)/);
  // Kolejność: po `launcher` (i `stary shim Pythona`), przed `tcc.terminal`; zawsze INFO (kod doctora bez zmian).
  const labels = doctorLines(def).map((l) => l.label);
  assert.ok(labels.indexOf("launcher") < labels.indexOf("nodePath") && labels.indexOf("nodePath") < labels.indexOf("tcc.terminal"), labels.join(","));
  // JSON starszego demona bez `nodePath` → brak linii.
  const { nodePath: _omit, ...older } = def;
  assert.equal(nodeLine(older as DaemonProbe), undefined);
  assert.deepEqual(doctorLines(JSON.parse(JSON.stringify(app))), doctorLines(app));
});
