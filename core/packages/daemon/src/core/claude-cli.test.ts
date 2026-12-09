/** WP1-D2 (spec D1 v2 §5.10, D1-33, §9.1; K0-19, K0-19a, K0-15): wykrycie Claude Code — `bins.claude
 *  === null` bez sięgania do dysku i powłoki, kolejne źródła, pamięć 30 s, wersja, `auth status`
 *  (0/1/limit → true/false/null), `refresh()`. Żaden test nie uruchamia prawdziwego `claude` ani
 *  `/bin/zsh -lc`: procesy i powłoka logowania to atrapy (`run`), dysk — katalog tymczasowy albo atrapa. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CLAUDE_AUTH_RECHECK_MS, CLAUDE_BIN_CACHE_MS, CLAUDE_EXEC_TIMEOUT_MS, CLAUDE_NOT_LOGGED_IN_FRESH_MS, ClaudeCli,
  claudeAuthStatus, claudeBinCandidates, claudeVersion, claudeVersionAtLeast, compareClaudeVersions, isExecutableFile,
  parseAuthStatus, parseClaudeVersion, resolveClaudeBinAsync, type ClaudeCliChange,
} from "./claude-cli";
import { LoginEnv, type RunOptions, type RunResult, type Runner } from "./login-env";

const HOME = "/Users/u";
const BASE: Omit<RunResult, "stdout" | "code"> = { signal: null, timedOut: false, truncated: false, matched: false, error: null };
const out = (code: number | null, stdout: string, over: Partial<RunResult> = {}): RunResult => ({ ...BASE, code, stdout: Buffer.from(stdout), ...over });

/** Atrapa powłoki logowania (`/bin/zsh -lc` nigdy nie startuje): odpowiada znacznikami z argv. */
function fakeLogin(vars: Record<string, string>, counter: { n: number } = { n: 0 }): Runner {
  return async (_file, args) => {
    counter.n++;
    const [, , , start, end] = args;
    return out(null, `${start}${Object.entries(vars).map(([k, v]) => `${k}=${v}\0`).join("")}${end}`, { matched: true });
  };
}

type Call = { file: string; args: readonly string[]; opts: RunOptions };
/** Atrapa `claude`: `--version` i `auth status` wg tabeli. */
function fakeClaude(calls: Call[], answers: { version?: () => RunResult; auth?: () => RunResult }): Runner {
  return async (file, args, opts) => {
    calls.push({ file, args, opts });
    if (args[0] === "--version") return answers.version ? answers.version() : out(0, "2.1.310 (Claude Code)\n");
    if (args[0] === "auth" && args[1] === "status") return answers.auth ? answers.auth() : out(0, `{"loggedIn": true, "authMethod": "claude.ai"}`);
    return out(127, "");
  };
}

const neverExec = async (p: string): Promise<boolean> => { throw new Error(`fs dotknięty: ${p}`); };

test("bins.claude === null → null i no-claude bez sięgania do dysku, powłoki i procesów (K0-19a)", async () => {
  let loginCalls = 0;
  assert.equal(await resolveClaudeBinAsync({ bins: { claude: null }, home: HOME, isExecutable: neverExec, loginPath: async () => { loginCalls++; return "/x"; } }), null);
  assert.equal(loginCalls, 0);

  const shell = { n: 0 };
  const calls: Call[] = [];
  const cli = new ClaudeCli({
    bins: () => ({ claude: null }), home: HOME, isExecutable: neverExec, run: fakeClaude(calls, {}),
    loginEnv: new LoginEnv({ run: fakeLogin({ PATH: "/x" }, shell), env: () => ({}) }),
  });
  assert.equal(cli.disabled, true);
  assert.equal(await cli.resolve(), null);
  assert.equal(cli.reason(), "no-claude");
  assert.equal(await cli.version(), null);
  assert.equal(await cli.authStatus(), null);
  assert.deepEqual(await cli.refresh(), { found: false, version: null, loggedIn: null });
  assert.equal(cli.notLoggedIn(), false);
  assert.deepEqual(cli.info(), {
    disabled: true, found: false, path: null, source: null, version: null, versionSource: null, loggedIn: null, authAt: null, resolvedAt: cli.info().resolvedAt,
  });
  assert.equal(shell.n, 0, "bez powłoki logowania");
  assert.equal(calls.length, 0, "bez procesów claude");
});

test("resolveClaudeBinAsync: bins → stałe ścieżki (kolejność claude-agents) → PATH z powłoki logowania; niewykonywalne pomijane", async () => {
  assert.deepEqual(claudeBinCandidates(HOME), [`${HOME}/.local/bin/claude`, `${HOME}/.claude/local/claude`, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]);
  const execs = (ok: string[]) => {
    const seen: string[] = [];
    return { seen, fn: async (p: string) => { seen.push(p); return ok.includes(p); } };
  };
  let e = execs(["/opt/claude"]);
  assert.deepEqual(await resolveClaudeBinAsync({ bins: { claude: "/opt/claude" }, home: HOME, isExecutable: e.fn, loginPath: async () => null }),
    { path: "/opt/claude", source: "bins" });
  assert.deepEqual(e.seen, ["/opt/claude"]);

  // Ścieżka w bins niewykonywalna → kolejne źródła.
  e = execs([`${HOME}/.claude/local/claude`, "/usr/local/bin/claude"]);
  assert.deepEqual(await resolveClaudeBinAsync({ bins: { claude: "/opt/zepsuty" }, home: HOME, isExecutable: e.fn, loginPath: async () => null }),
    { path: `${HOME}/.claude/local/claude`, source: "known" });
  assert.deepEqual(e.seen, ["/opt/zepsuty", `${HOME}/.local/bin/claude`, `${HOME}/.claude/local/claude`]);

  // Brak w stałych miejscach → katalogi PATH powłoki logowania (względne i puste pominięte, bez powtórek).
  let loginCalls = 0;
  e = execs([`${HOME}/.nvm/versions/node/v22/bin/claude`]);
  assert.deepEqual(await resolveClaudeBinAsync({
    bins: {}, home: HOME, isExecutable: e.fn,
    loginPath: async () => { loginCalls++; return `::bin:/opt/homebrew/bin:${HOME}/.nvm/versions/node/v22/bin:/usr/bin`; },
  }), { path: `${HOME}/.nvm/versions/node/v22/bin/claude`, source: "path" });
  assert.equal(loginCalls, 1);
  assert.equal(e.seen.filter((p) => p === "/opt/homebrew/bin/claude").length, 1, "stała ścieżka z PATH nie sprawdzana drugi raz");
  assert.ok(!e.seen.includes("bin/claude"), "katalog względny z PATH pominięty");

  // Stała ścieżka trafia → powłoka nie jest pytana.
  loginCalls = 0;
  e = execs([`${HOME}/.local/bin/claude`]);
  await resolveClaudeBinAsync({ bins: {}, home: HOME, isExecutable: e.fn, loginPath: async () => { loginCalls++; return "/x"; } });
  assert.equal(loginCalls, 0);

  // Nigdzie / powłoka rzuca → null.
  assert.equal(await resolveClaudeBinAsync({ bins: {}, home: HOME, isExecutable: async () => false, loginPath: async () => "/a:/b" }), null);
  assert.equal(await resolveClaudeBinAsync({ bins: {}, home: HOME, isExecutable: async () => false, loginPath: async () => { throw new Error("x"); } }), null);
  // bins.claude względne → pominięte jak brak.
  e = execs([]);
  await resolveClaudeBinAsync({ bins: { claude: "claude" }, home: HOME, isExecutable: e.fn, loginPath: async () => null });
  assert.ok(!e.seen.includes("claude"));
});

test("isExecutableFile na dysku: X_OK i zwykły plik (dowiązanie do pliku tak, katalog i plik bez +x nie)", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-claude-cli-"));
  t.after(async () => { await rm(dir, { recursive: true, force: true }); });
  const home = join(dir, "home");
  await mkdir(join(home, ".local", "bin"), { recursive: true });
  await mkdir(join(home, ".claude", "local"), { recursive: true });
  await writeFile(join(home, ".local", "bin", "claude"), "#!/bin/sh\n", { mode: 0o644 });
  const real = join(dir, "versions", "2.1.310");
  await mkdir(join(dir, "versions"), { recursive: true });
  await writeFile(real, "#!/bin/sh\n");
  await chmod(real, 0o755);
  const { symlink } = await import("node:fs/promises");
  await symlink(real, join(home, ".claude", "local", "claude"));
  await mkdir(join(dir, "katalog"), { mode: 0o755 });
  assert.equal(await isExecutableFile(join(home, ".local", "bin", "claude")), false, "bez +x");
  assert.equal(await isExecutableFile(join(home, ".claude", "local", "claude")), true, "dowiązanie do wykonywalnego pliku");
  assert.equal(await isExecutableFile(join(dir, "katalog")), false, "katalog");
  assert.equal(await isExecutableFile(join(dir, "brak")), false);
  // Domyślny isExecutable: pierwsza stała ścieżka bez +x → druga (dowiązanie).
  assert.deepEqual(await resolveClaudeBinAsync({ bins: {}, home, loginPath: async () => null }), { path: join(home, ".claude", "local", "claude"), source: "known" });
});

test("parseClaudeVersion, compareClaudeVersions, claudeVersionAtLeast", () => {
  assert.equal(parseClaudeVersion("2.1.310 (Claude Code)\n"), "2.1.310");
  assert.equal(parseClaudeVersion(Buffer.from("v2.0.14")), "2.0.14");
  assert.equal(parseClaudeVersion("Claude Code 2.1.310"), null, "wersja musi być na początku");
  assert.equal(parseClaudeVersion(""), null);
  assert.equal(compareClaudeVersions("2.1.310", "2.1.303")! > 0, true);
  assert.equal(compareClaudeVersions("2.1.9", "2.1.10")! < 0, true, "liczbowo, nie leksykalnie");
  assert.equal(compareClaudeVersions("2.1.3", "2.1.3"), 0);
  assert.equal(compareClaudeVersions("2.1", "2.1.3"), null);
  assert.equal(claudeVersionAtLeast("2.1.310", "2.1.303"), true);
  assert.equal(claudeVersionAtLeast("2.1.302", "2.1.303"), false);
  assert.equal(claudeVersionAtLeast(null, "2.1.303"), null);
  assert.equal(claudeVersionAtLeast("x", "2.1.303"), null);
});

test("parseAuthStatus (H-D1-22, kod CLI 2.1.310): 0 → true, 1 z potwierdzeniem → false, 1 bez potwierdzenia / limit / błąd / inny kod → null", () => {
  assert.equal(parseAuthStatus(out(0, `{"loggedIn": true, "authMethod": "claude.ai"}`)), true);
  assert.equal(parseAuthStatus(out(0, "")), true, "kod 0 wystarcza");
  assert.equal(parseAuthStatus(out(0, `{"loggedIn": false}`)), false, "JSON zaprzecza kodowi");
  assert.equal(parseAuthStatus(out(1, `{\n  "loggedIn": false,\n  "authMethod": "none"\n}`)), false);
  assert.equal(parseAuthStatus(out(1, "Not logged in. Run claude auth login to authenticate.")), false, "wariant --text");
  assert.equal(parseAuthStatus(out(1, "error: unknown command 'auth'")), null, "starsze CLI bez podkomendy");
  assert.equal(parseAuthStatus(out(1, "")), null);
  assert.equal(parseAuthStatus(out(null, "", { timedOut: true })), null, "limit 5 s");
  assert.equal(parseAuthStatus(out(null, "", { error: "ENOENT" })), null);
  assert.equal(parseAuthStatus(out(2, `{"loggedIn": false}`)), null, "inny kod");
  assert.equal(parseAuthStatus(out(null, `{"loggedIn": true}`, { truncated: true })), null);
});

test("claudeVersion / claudeAuthStatus: argv, limit 5 s, env i cwd przekazane, błąd → null", async () => {
  const calls: Call[] = [];
  const run = fakeClaude(calls, {});
  const env = { HOME, PATH: "/usr/bin" };
  assert.equal(await claudeVersion("/c/claude", { run, env, cwd: HOME }), "2.1.310");
  assert.equal(await claudeAuthStatus("/c/claude", { run, env, cwd: HOME }), true);
  assert.deepEqual(calls.map((c) => [c.file, c.args, c.opts.timeoutMs, c.opts.cwd]), [
    ["/c/claude", ["--version"], CLAUDE_EXEC_TIMEOUT_MS, HOME],
    ["/c/claude", ["auth", "status"], CLAUDE_EXEC_TIMEOUT_MS, HOME],
  ]);
  assert.equal(CLAUDE_EXEC_TIMEOUT_MS, 5000);
  assert.equal(calls[0].opts.env, env);
  assert.equal(await claudeVersion("/c/claude", { run: fakeClaude([], { version: () => out(null, "", { timedOut: true }) }), env }), null);
  assert.equal(await claudeVersion("/c/claude", { run: fakeClaude([], { version: () => out(1, "2.1.310") }), env }), null);
  assert.equal(await claudeAuthStatus("/c/claude", { run: fakeClaude([], { auth: () => out(null, "", { timedOut: true }) }), env }), null);
});

/** ClaudeCli na atrapach: zegar, wykonywalność, powłoka logowania i proces `claude`. */
function rig(opts: { exec?: string[]; bins?: { claude?: string | null }; version?: () => RunResult; auth?: () => RunResult; login?: Record<string, string> } = {}) {
  let now = 5_000_000;
  const exec = new Set(opts.exec ?? [`${HOME}/.local/bin/claude`]);
  const execCalls: string[] = [];
  const calls: Call[] = [];
  const shell = { n: 0 };
  const logs: Array<[string, unknown]> = [];
  const changes: ClaudeCliChange[] = [];
  const state = { bins: opts.bins ?? {}, version: opts.version, auth: opts.auth };
  const loginEnv = new LoginEnv({
    run: fakeLogin(opts.login ?? { PATH: "/usr/bin:/bin", HOME, ANTHROPIC_API_KEY: "k" }, shell),
    env: () => ({ HOME, PATH: "/usr/bin", NODE_OPTIONS: "--x", CLAUDECODE: "1" }), now: () => now,
  });
  const cli = new ClaudeCli({
    bins: () => state.bins, home: HOME, loginEnv, now: () => now,
    isExecutable: async (p) => { execCalls.push(p); return exec.has(p); },
    run: fakeClaude(calls, { version: () => (state.version ? state.version() : out(0, "2.1.310 (Claude Code)")), auth: () => (state.auth ? state.auth() : out(0, `{"loggedIn":true}`)) }),
    log: (e, f) => logs.push([e, f]),
  });
  cli.onChange((why) => changes.push(why));
  return { cli, exec, execCalls, calls, shell, logs, changes, state, tick: (ms: number) => { now += ms; }, now: () => now };
}

test("ClaudeCli.resolve: pamięć 30 s, potem nowe wyszukiwanie; zmiana binarki → zdarzenie `bin` i log bez ścieżki", async () => {
  const r = rig();
  assert.equal(await r.cli.resolve(), `${HOME}/.local/bin/claude`);
  const searched = r.execCalls.length;
  assert.equal(await r.cli.resolve(), `${HOME}/.local/bin/claude`);
  r.tick(CLAUDE_BIN_CACHE_MS - 1);
  await r.cli.resolve();
  assert.equal(r.execCalls.length, searched, "w oknie 30 s bez sięgania do dysku");
  assert.equal(CLAUDE_BIN_CACHE_MS, 30_000);
  assert.deepEqual(r.changes, [], "pierwsze wyszukiwanie to nie zmiana");
  // Aktualizacja/instalacja w innym miejscu.
  r.exec.clear();
  r.exec.add("/opt/homebrew/bin/claude");
  r.tick(1);
  assert.equal(await r.cli.resolve(), "/opt/homebrew/bin/claude");
  assert.ok(r.execCalls.length > searched);
  assert.deepEqual(r.changes, ["bin"]);
  const ev = r.logs.find(([e]) => e === "tasks.bin-changed");
  assert.deepEqual(ev?.[1], { found: true, source: "known" });
  assert.ok(!JSON.stringify(r.logs).includes("/opt/homebrew"), "log bez ścieżek");
  // Odinstalowanie → null, reason no-claude.
  r.exec.clear();
  r.tick(CLAUDE_BIN_CACHE_MS);
  assert.equal(await r.cli.resolve(), null);
  assert.equal(r.cli.reason(), "no-claude");
  assert.deepEqual(r.changes, ["bin", "bin"]);
  // Równoległe resolve() = jedno wyszukiwanie.
  r.exec.add(`${HOME}/.local/bin/claude`);
  r.tick(CLAUDE_BIN_CACHE_MS);
  const before = r.execCalls.length;
  const [a, b] = await Promise.all([r.cli.resolve(), r.cli.resolve()]);
  assert.equal(a, b);
  assert.equal(r.execCalls.length - before, 1);
});

test("ClaudeCli.version: jedno `claude --version` na binarkę; `system/init` wygrywa; inna wersja z init → zdarzenie `version`", async () => {
  const r = rig();
  assert.equal(await r.cli.version(), "2.1.310");
  assert.equal(await r.cli.version(), "2.1.310");
  assert.equal(r.calls.filter((c) => c.args[0] === "--version").length, 1);
  assert.equal(r.cli.info().versionSource, "probe");
  // env procesu: lista K0-03a z powłoki logowania, cwd = HOME.
  const call = r.calls[0];
  assert.deepEqual(call.opts.env, { PATH: "/usr/bin:/bin", HOME, ANTHROPIC_API_KEY: "k" });
  assert.equal(call.opts.cwd, HOME);
  r.cli.noteInitVersion("2.1.310");
  assert.deepEqual(r.changes, [], "ta sama wersja");
  assert.equal(r.cli.info().versionSource, "init");
  r.cli.noteInitVersion("2.1.311");
  assert.deepEqual(r.changes, ["version"]);
  assert.equal(await r.cli.version(), "2.1.311");
  assert.equal(r.calls.filter((c) => c.args[0] === "--version").length, 1, "bez nowego --version");
  r.cli.noteInitVersion(42);
  r.cli.noteInitVersion("bzdura");
  assert.equal(r.cli.info().version, "2.1.311");
  // Zmiana binarki zeruje wersję.
  r.exec.clear();
  r.exec.add("/usr/local/bin/claude");
  r.tick(CLAUDE_BIN_CACHE_MS);
  r.state.version = () => out(0, "2.1.400 (Claude Code)");
  assert.equal(await r.cli.version(), "2.1.400");
  // Limit --version → null, bez wyjątku.
  const slow = rig({ version: () => out(null, "", { timedOut: true }) });
  assert.equal(await slow.cli.version(), null);
});

test("ClaudeCli.authStatus: wynik pamiętany 10 min; notLoggedIn tylko dla świeżego false (≤10 min); reason not-logged-in", async () => {
  const r = rig({ auth: () => out(1, `{"loggedIn": false, "authMethod": "none"}`) });
  assert.equal(await r.cli.authStatus(), false);
  assert.equal(r.cli.notLoggedIn(), true);
  assert.equal(r.cli.reason(), "not-logged-in");
  const auths = () => r.calls.filter((c) => c.args[0] === "auth").length;
  r.tick(CLAUDE_AUTH_RECHECK_MS - 1);
  assert.equal(await r.cli.authStatus(), false);
  assert.equal(auths(), 1, "w oknie 10 min z pamięci");
  assert.equal(CLAUDE_AUTH_RECHECK_MS, 600_000);
  assert.equal(CLAUDE_NOT_LOGGED_IN_FRESH_MS, 600_000);
  r.tick(2);
  assert.equal(r.cli.notLoggedIn(), false, "stare false nie blokuje");
  assert.equal(r.cli.reason(), null);
  r.state.auth = () => out(0, `{"loggedIn": true}`);
  assert.equal(await r.cli.authStatus(), true);
  assert.equal(auths(), 2, "po 10 min ponowne auth status");
  assert.equal(await r.cli.authStatus({ force: true }), true);
  assert.equal(auths(), 3);
  // Sygnał z zadania (klasa `auth`).
  r.cli.noteAuth(false);
  assert.equal(r.cli.notLoggedIn(), true);
  assert.equal(r.cli.info().loggedIn, false);
  // Bez binarki: bez procesu.
  const none = rig({ exec: [] });
  assert.equal(await none.cli.authStatus(), null);
  assert.equal(none.calls.length, 0);
  assert.equal(none.cli.notLoggedIn(), false);
  // Niejednoznaczne (starsze CLI) → null, nie blokuje.
  const old = rig({ auth: () => out(1, "error: unknown command 'auth'") });
  assert.equal(await old.cli.authStatus(), null);
  assert.equal(old.cli.notLoggedIn(), false);
});

test("ClaudeCli.refresh (POST /api/tasks/rescan): czyści pamięć binarki, wersji, logowania i powłoki; wynik bez ścieżki; zdarzenie `refresh`", async () => {
  const r = rig({ login: { PATH: `${HOME}/.npm-global/bin:/usr/bin:/bin`, HOME } });
  await r.cli.resolve();
  await r.cli.version();
  await r.cli.authStatus();
  const probes = r.shell.n;
  assert.equal(probes, 1, "jedna sonda powłoki na env procesów (pamięć 30 s)");
  r.exec.clear();
  r.exec.add(`${HOME}/.npm-global/bin/claude`);
  const res = await r.cli.refresh();
  assert.deepEqual(res, { found: true, version: "2.1.310", loggedIn: true });
  assert.ok(!("path" in res));
  assert.equal(r.shell.n, probes + 1, "pamięć powłoki wyczyszczona: jedna nowa sonda (PATH + env)");
  assert.deepEqual(r.changes, ["bin", "refresh"]);
  assert.equal(r.calls.filter((c) => c.args[0] === "--version").length, 2);
  assert.equal(r.calls.filter((c) => c.args[0] === "auth").length, 2);
  const info = r.cli.info();
  assert.equal(info.found, true);
  assert.equal(info.path, `${HOME}/.npm-global/bin/claude`);
  assert.equal(info.source, "path");
  assert.equal(info.loggedIn, true);
  // Drugi refresh: znowu sonda powłoki i wymuszone auth status.
  await r.cli.refresh();
  assert.equal(r.shell.n, probes + 2);
  assert.equal(r.calls.filter((c) => c.args[0] === "auth").length, 3);
  assert.deepEqual(r.changes, ["bin", "refresh", "refresh"]);
  // Kreator po instalacji: przed refresh brak, w oknie 30 s nadal brak, po refresh jest.
  const fresh = rig({ exec: [] });
  assert.equal(await fresh.cli.resolve(), null);
  fresh.exec.add(`${HOME}/.local/bin/claude`);
  assert.equal(await fresh.cli.resolve(), null, "w oknie 30 s nadal z pamięci");
  assert.deepEqual(await fresh.cli.refresh(), { found: true, version: "2.1.310", loggedIn: true });
  assert.equal(fresh.cli.reason(), null);
});
