/** WP1-D2 (spec D1 v2 §5.1, D1-21, §9.1; K0-03, K0-03a, K0-19), WP1-A4 (K0-03b, K0-03d): środowisko z powłoki
 *  logowania — lista dozwolona K0-03b (lustro `LoginEnvPolicy` aplikacji), parsowanie po znaczniku, pusty wynik
 *  `env -0` = `empty` z zapasem, limit czasu, pamięć 30 s, zapasy PATH.
 *  Żaden test nie uruchamia `/bin/zsh -lc`: jednostki dostają atrapę `run`, ścieżka prawdziwego procesu
 *  (`runBounded`) — atrapę powłoki w `/bin/sh` z katalogu tymczasowego. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { chmod, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  FALLBACK_PATH_DIRS, LOGIN_ENV_CACHE_MS, LOGIN_ENV_DROP, LOGIN_ENV_KEYS, LOGIN_ENV_PREFIXES, LOGIN_ENV_TIMEOUT_MS,
  LOGIN_SHELL, LoginEnv, filterLoginEnv, isLoginEnvKey, parseLoginEnvEntries, parseLoginEnvOutput, pathWithFallback,
  probeBaseEnv, probeLoginEnv, runBounded,
  type RunOptions, type RunResult, type Runner,
} from "./login-env";

const OK: Omit<RunResult, "stdout"> = { code: 0, signal: null, timedOut: false, truncated: false, matched: true, error: null };

/** Atrapa powłoki: śmieci profilu, znacznik `$1`, zmienne rozdzielone NUL-ami, znacznik `$2`, śmieci `.zlogout`. */
function fakeShell(vars: Record<string, string>, calls: Array<{ file: string; args: readonly string[]; opts: RunOptions }> = []): Runner {
  return async (file, args, opts) => {
    calls.push({ file, args, opts });
    const [, , , start, end] = args;
    const body = Object.entries(vars).map(([k, v]) => `${k}=${v}\0`).join("");
    return { ...OK, stdout: Buffer.from(`Last login: wczoraj\nwitaj z .zprofile\n${start}${body}${end}bye z .zlogout\n`) };
  };
}

async function tempDir(t: { after: (fn: () => Promise<void>) => void }): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "mc-login-env-"));
  t.after(async () => { await rm(dir, { recursive: true, force: true }); });
  return dir;
}

async function script(dir: string, name: string, body: string): Promise<string> {
  const path = join(dir, name);
  await writeFile(path, `#!/bin/sh\n${body}\n`);
  await chmod(path, 0o755);
  return path;
}

/** Sprzątanie po teście: `pid > 0` = proces, `pid < 0` = grupa procesów. */
function killLater(t: { after: (fn: () => Promise<void>) => void }, pids: number[]): void {
  t.after(async () => { for (const pid of pids) { if (pid) { try { process.kill(pid, "SIGKILL"); } catch {} } } });
}

/** Proces zniknął (ESRCH) w ciągu `ms` — zombie czeka chwilę na zebranie przez launchd. */
async function goneWithin(pid: number, ms: number): Promise<boolean> {
  const end = Date.now() + ms;
  for (;;) {
    try { process.kill(pid, 0); } catch { return true; }
    if (Date.now() > end) return false;
    await new Promise((r) => setTimeout(r, 50));
  }
}

test("K0-03b (K0-03d): lista dozwolona dosłownie = K0-03a + USER TMPDIR SHELL; NODE_OPTIONS/NODE_PATH/DYLD_*, zmienne terminala, CLAUDE_CODE_ENTRYPOINT i CLAUDECODE odpadają", () => {
  // Lustro `LoginEnvPolicy` aplikacji (apps/macos, `MOCore/Config/LoginShellParse.swift`): te same klucze, przedrostki i zrzut.
  assert.deepEqual([...LOGIN_ENV_KEYS].sort(), ["CLAUDE_CONFIG_DIR", "DO_NOT_TRACK", "HOME", "HTTPS_PROXY", "HTTP_PROXY", "LANG", "MODULAROS_TELEMETRY_DISABLED",
    "MO_TELEMETRY", "NO_PROXY", "PATH", "SHELL", "TMPDIR", "USER", "http_proxy", "https_proxy", "no_proxy"]);
  assert.deepEqual([...LOGIN_ENV_PREFIXES], ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_"]);
  assert.deepEqual([...LOGIN_ENV_DROP].sort(), ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"]);
  for (const k of LOGIN_ENV_KEYS) assert.equal(isLoginEnvKey(k), true, k);
  for (const k of ["USER", "TMPDIR", "SHELL", "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_MAX_OUTPUT_TOKENS",
    "AWS_PROFILE", "AWS_REGION"]) {
    assert.equal(isLoginEnvKey(k), true, k);
  }
  for (const k of ["NODE_OPTIONS", "NODE_PATH", "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
    "TERM_PROGRAM", "TERM_SESSION_ID", "MC_TERMINAL_ID", "LOGNAME", "ANTHROPIC_", "AWS_", "CLAUDE_CODE_", "LC_ALL",
    "home", "Path", "user", "TMPDIR2", "HTTP_PROXY2", "A-B", "", "1PATH"]) {
    assert.equal(isLoginEnvKey(k), false, JSON.stringify(k));
  }
  assert.deepEqual(filterLoginEnv({ HOME: "/h", PATH: "/bin", NODE_OPTIONS: "--inspect", CLAUDECODE: "1", CLAUDE_CODE_ENTRYPOINT: "cli", LANG: "",
    X: undefined, https_proxy: "p", USER: "u", LOGNAME: "u", TMPDIR: "/var/folders/x/T/", SHELL: "/bin/zsh" }),
    { HOME: "/h", PATH: "/bin", LANG: "", https_proxy: "p", USER: "u", TMPDIR: "/var/folders/x/T/", SHELL: "/bin/zsh" });
});

test("lustro aplikacji: LOGIN_ENV_KEYS = `LoginEnvPolicy.keys` z LoginShellParse.swift (te same nazwy, także wyłączniki telemetrii)", (t) => {
  const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
  const swift = join(root, "../../../apps/macos/Sources/MOCore/Config/LoginShellParse.swift");
  if (!existsSync(swift)) return t.skip("brak źródeł aplikacji obok pakietu");
  const body = /public static let keys: Set<String> = \[([\s\S]*?)\]/.exec(readFileSync(swift, "utf8"))?.[1] ?? "";
  const keys = [...body.replace(/\/\/[^\n]*/g, "").matchAll(/"([A-Za-z_][A-Za-z0-9_]*)"/g)].map((m) => m[1]).sort();
  assert.ok(keys.length > 0, "nie znaleziono listy kluczy w źródle aplikacji");
  assert.deepEqual([...LOGIN_ENV_KEYS].sort(), keys);
});

test("probeBaseEnv: powłoka sondy startuje z listy K0-03a + tożsamości, bez śmieci terminala", () => {
  const base = probeBaseEnv({ HOME: "/h", PATH: "/usr/bin", USER: "u", LOGNAME: "u", SHELL: "/bin/zsh", TMPDIR: "/t/", TERM_PROGRAM: "iTerm",
    NODE_OPTIONS: "--x", CLAUDECODE: "1", CLAUDE_CODE_ENTRYPOINT: "cli", ANTHROPIC_API_KEY: "k", DYLD_FOO: "1" });
  assert.deepEqual(base, { HOME: "/h", PATH: "/usr/bin", USER: "u", LOGNAME: "u", SHELL: "/bin/zsh", TMPDIR: "/t/", ANTHROPIC_API_KEY: "k" });
});

test("parseLoginEnvOutput: śmieci przed znacznikiem i po końcu pominięte; wartości z = i nową linią; brak znacznika → null", () => {
  const start = "__S__", end = "__E__";
  const out = Buffer.from(`echo z profilu __S fałszywy\n${start}HOME=/h\0PATH=/a:/b\0X=1\0ANTHROPIC_CUSTOM_HEADERS=a=b\nc=d\0=bez-nazwy\0bez-rownosci\0${end}śmieci .zlogout PATH=/zle\0`);
  assert.deepEqual(parseLoginEnvOutput(out, start, end), { HOME: "/h", PATH: "/a:/b", ANTHROPIC_CUSTOM_HEADERS: "a=b\nc=d" });
  assert.equal(parseLoginEnvOutput(Buffer.from(`HOME=/h\0${end}`), start, end), null, "bez znacznika początku");
  assert.equal(parseLoginEnvOutput(Buffer.from(`${start}HOME=/h\0`), start, end), null, "bez znacznika końca (urwane)");
  assert.deepEqual(parseLoginEnvOutput(Buffer.from(`${end}${start}PATH=/p\0${end}`), start, end), { PATH: "/p" }, "znacznik końca przed początkiem nie myli");
  // Liczą się tylko wpisy zakończone `\0` (jak `LoginShellParse.parse`): `env` bez `-0` nie skleja całego env w jedną zmienną.
  assert.deepEqual(parseLoginEnvEntries(Buffer.from(`${start}HOME=/h\nPATH=/p\nLANG=pl\n${end}`), start, end), {}, "env bez -0 = pusty wynik");
  assert.deepEqual(parseLoginEnvOutput(Buffer.from(`${start}HOME=/h\nPATH=/p\n${end}`), start, end), {}, "nie HOME=\"/h\\nPATH=/p\\n\"");
  assert.deepEqual(parseLoginEnvEntries(Buffer.from(`${start}PATH=/p\0HOME=/urwane${end}`), start, end), { PATH: "/p" }, "fragment po ostatnim \\0 to nie wpis");
  assert.deepEqual(parseLoginEnvEntries(Buffer.from(`${start}${end}`), start, end), {}, "nic między znacznikami");
  assert.deepEqual(parseLoginEnvEntries(Buffer.from(`${start}=x\0A-B=1\0bez\0\0${end}`), start, end), {}, "same złe wpisy = pusty wynik");
  assert.deepEqual(parseLoginEnvEntries(Buffer.from(`${start}TERM_PROGRAM=x\0HOME=/h\0${end}`), start, end), { TERM_PROGRAM: "x", HOME: "/h" },
    "wpisy przed filtrem K0-03b");
});

test("pathWithFallback (D1-21): powłoka logowania → PATH demona → dirname(bin) + stałe katalogi", () => {
  assert.equal(pathWithFallback("/login/bin:/usr/bin", "/env/bin", "/x/claude"), "/login/bin:/usr/bin");
  assert.equal(pathWithFallback(null, "/env/bin", "/x/claude"), "/env/bin");
  assert.equal(pathWithFallback(null, "", "/x/bin/claude"), ["/x/bin", ...FALLBACK_PATH_DIRS].join(":"));
  assert.equal(pathWithFallback(null, null, null), FALLBACK_PATH_DIRS.join(":"));
  assert.equal(pathWithFallback(null, null, "/usr/local/bin/claude"), "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin", "dirname(bin) pierwszy, bez powtórzeń");
  assert.equal(pathWithFallback(null, null, "claude"), FALLBACK_PATH_DIRS.join(":"), "ścieżka względna pominięta");
});

test("probeLoginEnv: /bin/zsh -lc, znaczniki jako argumenty pozycyjne, env bazowy K0-03a, limit 3 s, wynik po filtrze", async () => {
  const calls: Array<{ file: string; args: readonly string[]; opts: RunOptions }> = [];
  const run = fakeShell({ HOME: "/Users/u", PATH: "/opt/homebrew/bin:/usr/bin:/bin", CLAUDE_CONFIG_DIR: "/Users/u/.claude-alt",
    NODE_OPTIONS: "--require x", TERM_PROGRAM: "Apple_Terminal", CLAUDE_CODE_ENTRYPOINT: "cli", CLAUDECODE: "1", LANG: "pl_PL.UTF-8",
    USER: "u", LOGNAME: "u", TMPDIR: "/var/folders/u/T/", SHELL: "/bin/zsh" }, calls);
  const r = await probeLoginEnv({ run, env: () => ({ HOME: "/Users/u", PATH: "/usr/bin", CLAUDECODE: "1", USER: "u" }) });
  assert.equal(r.ok, true);
  assert.deepEqual(r.ok && r.env, { HOME: "/Users/u", PATH: "/opt/homebrew/bin:/usr/bin:/bin", CLAUDE_CONFIG_DIR: "/Users/u/.claude-alt", LANG: "pl_PL.UTF-8",
    USER: "u", TMPDIR: "/var/folders/u/T/", SHELL: "/bin/zsh" }, "K0-03b: USER TMPDIR SHELL zostają; LOGNAME, CLAUDECODE, CLAUDE_CODE_ENTRYPOINT odpadają");
  assert.equal(calls.length, 1);
  const c = calls[0];
  assert.equal(c.file, LOGIN_SHELL);
  assert.equal(LOGIN_SHELL, "/bin/zsh");
  assert.equal(c.args[0], "-lc");
  assert.match(c.args[1], /\/usr\/bin\/env -0/);
  assert.equal(c.args[2], "zsh");
  assert.match(c.args[3], /^__MC_LOGIN_ENV_[0-9a-f]{16}_START__$/);
  assert.match(c.args[4], /^__MC_LOGIN_ENV_[0-9a-f]{16}_END__$/);
  assert.ok(!c.args[1].includes(c.args[3]), "znacznik nie jest w skrypcie (bez cytowania)");
  assert.equal(c.opts.timeoutMs, LOGIN_ENV_TIMEOUT_MS);
  assert.equal(LOGIN_ENV_TIMEOUT_MS, 3000);
  assert.deepEqual(c.opts.env, { HOME: "/Users/u", PATH: "/usr/bin", USER: "u" }, "bez CLAUDECODE w bazie");
  assert.equal(c.opts.cwd, "/Users/u");
  assert.deepEqual(c.opts.until, Buffer.from(c.args[4]));
  // Drugie wywołanie: inne znaczniki.
  await probeLoginEnv({ run, env: () => ({}) });
  assert.notEqual(calls[1].args[3], c.args[3]);
});

test("probeLoginEnv: porażki → timeout | spawn | too-big | exit | no-marker | empty (nie rzuca)", async () => {
  const res = (over: Partial<RunResult>): Runner => async () => ({ ...OK, matched: false, stdout: Buffer.from("śmieci"), ...over });
  const reason = async (over: Partial<RunResult>) => {
    const r = await probeLoginEnv({ run: res(over), env: () => ({}) });
    assert.equal(r.ok, false);
    return r.ok ? null : r.reason;
  };
  assert.equal(await reason({ code: null, timedOut: true }), "timeout");
  assert.equal(await reason({ code: null, error: "ENOENT" }), "spawn");
  assert.equal(await reason({ code: null, truncated: true }), "too-big");
  assert.equal(await reason({ code: 1 }), "exit");
  assert.equal(await reason({ code: 0 }), "no-marker");
  // K0-03b: znaczniki są, ale `env -0` nie dało ani jednego wpisu → `empty` (zapas z ostrzeżeniem), nie sukces z `{}`.
  const between = (body: string, over: Partial<RunResult> = {}): Runner => async (_f, a) => ({ ...OK, stdout: Buffer.from(`profil\n${a[3]}${body}${a[4]}`), ...over });
  const empty = async (run: Runner) => {
    const r = await probeLoginEnv({ run, env: () => ({}) });
    return r.ok ? `ok:${JSON.stringify(r.env)}` : r.reason;
  };
  assert.equal(await empty(between("")), "empty", "nic między znacznikami");
  assert.equal(await empty(between("HOME=/h\nPATH=/p\n")), "empty", "env bez -0 (wpisy bez \\0)");
  assert.equal(await empty(between("=x\0A-B=1\0\0")), "empty", "same złe wpisy");
  assert.equal(await empty(between("", { code: 1 })), "empty", "kod wyjścia bez znaczenia, gdy znaczniki przyszły");
  assert.equal(await empty(between("TERM_PROGRAM=x\0")), "ok:{}", "wpisy są, tylko żaden nie przechodzi listy = sukces (jak w aplikacji)");
});

test("LoginEnv przy pustym wyniku env -0 (K0-03b): ostrzeżenie w logu, childEnv = zapas z env demona, path() = null", async () => {
  const logs: Array<{ event: string; fields?: Record<string, unknown> }> = [];
  const own = { HOME: "/Users/u", LANG: "pl_PL.UTF-8", PATH: "/usr/bin:/bin", USER: "u", LOGNAME: "u", TMPDIR: "/var/folders/u/T/", SHELL: "/bin/zsh",
    ANTHROPIC_API_KEY: "z-demona", HTTPS_PROXY: "http://proxy:3128", CLAUDECODE: "1", CLAUDE_CODE_ENTRYPOINT: "cli", NODE_OPTIONS: "--x", TERM_PROGRAM: "iTerm" };
  const run: Runner = async (_f, a) => ({ ...OK, stdout: Buffer.from(`${a[3]}${a[4]}`) });
  const env = new LoginEnv({ run, env: () => own, log: (event, fields) => logs.push({ event, fields }) });
  const r = await env.get();
  assert.deepEqual(r.ok ? null : r.reason, "empty");
  assert.equal(await env.path(), null, "PATH z pustej sondy nie udaje sukcesu");
  assert.deepEqual(await env.childEnv("/Users/u/.local/bin/claude"), {
    HOME: "/Users/u", LANG: "pl_PL.UTF-8", PATH: "/usr/bin:/bin", USER: "u", TMPDIR: "/var/folders/u/T/", SHELL: "/bin/zsh",
    ANTHROPIC_API_KEY: "z-demona", HTTPS_PROXY: "http://proxy:3128",
  }, "zapas = env demona po filtrze K0-03b (z ANTHROPIC_*, proxy, USER/TMPDIR/SHELL), bez CLAUDECODE/CLAUDE_CODE_ENTRYPOINT");
  assert.equal(logs.length, 1);
  assert.equal(logs[0].event, "login-env.probe");
  assert.deepEqual({ ...logs[0].fields, ms: 0 }, { ok: false, reason: "empty", ms: 0, warn: "fallback" }, "ostrzeżenie, nie cichy sukces");
  // Pusty wynik też jest pamiętany 30 s (jak każda porażka) i nie zostawia wartości w logu.
  await env.get();
  assert.equal(logs.length, 1);
  assert.ok(!JSON.stringify(logs).includes("z-demona"));
});

test("LoginEnv: pamięć 30 s (także porażki), jedno wywołanie naraz, refresh() czyści, path()", async () => {
  let now = 1_000_000;
  let runs = 0;
  let fail = false;
  const inner = fakeShell({ PATH: "/login/bin:/usr/bin", HOME: "/h" });
  const run: Runner = async (file, args, opts) => {
    runs++;
    await new Promise((r) => setTimeout(r, 5));
    return fail ? { ...OK, matched: false, code: null, timedOut: true, stdout: Buffer.alloc(0) } : inner(file, args, opts);
  };
  const env = new LoginEnv({ run, env: () => ({ HOME: "/h" }), now: () => now });
  assert.equal(env.peek(), null);
  const [a, b] = await Promise.all([env.get(), env.get()]);
  assert.equal(runs, 1, "równoległe get() = jedna sonda");
  assert.equal(a, b);
  assert.equal(await env.path(), "/login/bin:/usr/bin");
  now += LOGIN_ENV_CACHE_MS - 1;
  await env.get();
  assert.equal(runs, 1, "w oknie 30 s z pamięci");
  assert.equal(LOGIN_ENV_CACHE_MS, 30_000);
  now += 1;
  fail = true;
  const failed = await env.get();
  assert.equal(runs, 2, "po 30 s nowa sonda");
  assert.equal(failed.ok, false);
  assert.equal(await env.path(), null);
  now += 10_000;
  await env.get();
  assert.equal(runs, 2, "porażka też pamiętana 30 s");
  fail = false;
  env.refresh();
  assert.equal(await env.path(), "/login/bin:/usr/bin");
  assert.equal(runs, 3, "refresh() → nowa sonda od razu");
});

test("LoginEnv.refresh() w trakcie sondy: stary wynik nie nadpisuje nowego", async () => {
  const gate: { release?: () => void } = {};
  let n = 0;
  const run: Runner = async (file, args, opts) => {
    const mine = ++n;
    if (mine === 1) await new Promise<void>((r) => { gate.release = r; });
    return fakeShell({ PATH: mine === 1 ? "/stary" : "/nowy" })(file, args, opts);
  };
  const env = new LoginEnv({ run, env: () => ({}) });
  const first = env.get();
  await new Promise((r) => setTimeout(r, 5));
  env.refresh();
  assert.equal(await env.path(), "/nowy");
  gate.release?.();
  await first;
  assert.equal(await env.path(), "/nowy");
  assert.equal(n, 2);
});

test("LoginEnv.childEnv (D1-21): lista K0-03a z powłoki; HOME/LANG z demona, gdy profil ich nie dał; porażka → env demona po filtrze", async () => {
  const own = { HOME: "/Users/u", LANG: "en_US.UTF-8", PATH: "/usr/bin:/bin", NODE_OPTIONS: "--x", TERM_PROGRAM: "iTerm", ANTHROPIC_API_KEY: "z-demona" };
  const ok = new LoginEnv({ run: fakeShell({ PATH: "/Users/u/.local/bin:/usr/bin", AWS_PROFILE: "p", ANTHROPIC_API_KEY: "z-profilu" }), env: () => own });
  assert.deepEqual(await ok.childEnv("/Users/u/.local/bin/claude"),
    { PATH: "/Users/u/.local/bin:/usr/bin", AWS_PROFILE: "p", ANTHROPIC_API_KEY: "z-profilu", HOME: "/Users/u", LANG: "en_US.UTF-8" });
  const broken: Runner = async () => ({ ...OK, matched: false, code: null, timedOut: true, stdout: Buffer.alloc(0) });
  const fallback = new LoginEnv({ run: broken, env: () => own });
  assert.deepEqual(await fallback.childEnv("/x/claude"), { HOME: "/Users/u", LANG: "en_US.UTF-8", PATH: "/usr/bin:/bin", ANTHROPIC_API_KEY: "z-demona" });
  const bare = new LoginEnv({ run: broken, env: () => ({ HOME: "/Users/u" }) });
  assert.equal((await bare.childEnv("/Users/u/.local/bin/claude")).PATH, ["/Users/u/.local/bin", ...FALLBACK_PATH_DIRS].join(":"));
});

// ── prawdziwy proces (atrapa powłoki w /bin/sh, nigdy /bin/zsh -lc) ─────────────────────────────

test("runBounded + probeLoginEnv na atrapie powłoki: profil drukuje śmieci i eksportuje zmienne, wynik po filtrze", async (t) => {
  const dir = await tempDir(t);
  // Atrapa `/bin/zsh -lc <skrypt> zsh <start> <end>`: „profil”, potem skrypt sondy w /bin/sh.
  const shell = await script(dir, "zsh", [
    `echo "Witaj z .zprofile"`,
    `export CLAUDE_CONFIG_DIR=/tmp/cfg-alt TERM_PROGRAM=smiec NODE_OPTIONS=--zle`,
    `export ANTHROPIC_CUSTOM_HEADERS="$(printf 'a: 1\\nb: 2')"`,
    `[ "$1" = "-lc" ] || exit 9`,
    `s="$2"; shift 2`,
    `/bin/sh -c "$s" "$@"`,
    `echo "do widzenia z .zlogout"`,
  ].join("\n"));
  const r = await probeLoginEnv({ shell, timeoutMs: 10_000, env: () => ({ HOME: dir, PATH: "/usr/bin:/bin", ANTHROPIC_API_KEY: "k", CLAUDECODE: "1", NODE_PATH: "/n",
    USER: "u", LOGNAME: "u", TMPDIR: `${dir}/`, SHELL: "/bin/zsh" }) });
  assert.equal(r.ok, true, JSON.stringify(r));
  if (!r.ok) return;
  assert.equal(r.env.USER, "u");
  assert.equal(r.env.TMPDIR, `${dir}/`);
  assert.equal(r.env.SHELL, "/bin/zsh");
  assert.equal(r.env.CLAUDE_CONFIG_DIR, "/tmp/cfg-alt");
  assert.equal(r.env.ANTHROPIC_API_KEY, "k");
  assert.equal(r.env.ANTHROPIC_CUSTOM_HEADERS, "a: 1\nb: 2");
  assert.equal(r.env.PATH, "/usr/bin:/bin");
  assert.equal(r.env.HOME, dir);
  for (const k of ["TERM_PROGRAM", "NODE_OPTIONS", "NODE_PATH", "CLAUDECODE", "LOGNAME", "PWD", "SHLVL"]) assert.equal(k in r.env, false, k);
});

test("runBounded + probeLoginEnv na atrapie powłoki, której `env` nie zna `-0` (K0-03b, K0-39): wynik `empty`, nie sklejone env", async (t) => {
  const dir = await tempDir(t);
  // Atrapa `/bin/zsh -lc <skrypt> zsh <start> <end>`: zamiast skryptu sondy znaczniki wokół `env` bez `-0` (wpisy po \n).
  const shell = await script(dir, "zsh", [
    `echo "Witaj z .zprofile"`,
    `[ "$1" = "-lc" ] || exit 9`,
    `printf '%s' "$4"; /usr/bin/env; printf '%s' "$5"`,
  ].join("\n"));
  const r = await probeLoginEnv({ shell, timeoutMs: 10_000, env: () => ({ HOME: dir, PATH: "/usr/bin:/bin", ANTHROPIC_API_KEY: "k" }) });
  assert.deepEqual(r.ok ? r.env : r.reason, "empty");
});

test("runBounded: limit czasu → SIGKILL grupy i `timeout` (zawieszony profil nie blokuje)", async (t) => {
  const dir = await tempDir(t);
  const shell = await script(dir, "zsh", `sleep 30 & echo "PID:$! LEADER:$$"; sleep 30`);
  // Limit 3 s (jak LOGIN_ENV_TIMEOUT_MS) z zapasem na start atrapy przy obciążonym, równoległym przebiegu testów
  // (load 3–7, K0-40b): `PID:` musi dojść przed limitem. Sprawdzane zachowanie, nie dokładny czas: wynik
  // z `timedOut` zamiast czekania na atrapę (śpi 30 s) i SIGKILL całej grupy.
  const t0 = Date.now();
  const r = await runBounded(shell, ["-lc", "x"], { timeoutMs: 3000, env: { PATH: "/usr/bin:/bin" } });
  const elapsed = Date.now() - t0;
  assert.ok(elapsed < 20_000, `wynik czekał na atrapę zamiast na limit (${elapsed} ms)`);
  assert.equal(r.timedOut, true);
  assert.equal(r.code, null);
  assert.equal(r.matched, false);
  const out = r.stdout.toString();
  const pid = Number(/PID:(\d+)/.exec(out)?.[1]);
  const leader = Number(/LEADER:(\d+)/.exec(out)?.[1]);
  assert.ok(pid > 0 && leader > 0, `atrapa nie wypisała PID przed limitem: ${JSON.stringify(out)}`);
  killLater(t, [pid, -leader]);
  assert.equal(await goneWithin(pid, 5000), true, "proces w tle z tej samej grupy też dostał SIGKILL");
  assert.equal(await goneWithin(-leader, 5000), true, "cała grupa (powłoka, sleep na pierwszym planie i w tle) zniknęła");
  const p = await probeLoginEnv({ shell, env: () => ({ PATH: "/usr/bin:/bin" }), timeoutMs: 200 });
  assert.deepEqual(p.ok ? null : p.reason, "timeout");
});

test("runBounded: `until` oddaje wynik od razu, choć proces w tle trzyma rurę; bez `until` — po wyjściu procesu", async (t) => {
  const dir = await tempDir(t);
  const pids: number[] = [];
  killLater(t, pids);
  const held = await script(dir, "held", `sleep 30 & echo "PID:$! LEADER:$$"; printf 'START-x-END'; sleep 30`);
  const t0 = Date.now();
  const r = await runBounded(held, [], { timeoutMs: 15_000, env: { PATH: "/usr/bin:/bin" }, until: Buffer.from("END") });
  assert.ok(Date.now() - t0 < 7000, `until nie zadziałał (${Date.now() - t0} ms)`);
  assert.equal(r.matched, true);
  assert.equal(r.timedOut, false);
  assert.match(r.stdout.toString(), /START-x-END/);
  pids.push(Number(/PID:(\d+)/.exec(r.stdout.toString())?.[1]), -Number(/LEADER:(\d+)/.exec(r.stdout.toString())?.[1]));
  // Proces kończy się sam, wnuk zostaje z rurą: wynik po wyjściu (z kodem), bez czekania na limit.
  const exits = await script(dir, "exits", `sleep 30 & echo "PID:$!"; echo hello; exit 3`);
  const t1 = Date.now();
  const e = await runBounded(exits, [], { timeoutMs: 15_000, env: { PATH: "/usr/bin:/bin" } });
  assert.ok(Date.now() - t1 < 7000, `wnuk trzymający rurę zablokował wynik (${Date.now() - t1} ms)`);
  assert.equal(e.code, 3);
  assert.equal(e.timedOut, false);
  assert.match(e.stdout.toString(), /hello/);
  pids.push(Number(/PID:(\d+)/.exec(e.stdout.toString())?.[1]));
});

test("runBounded: limit rozmiaru stdout → `truncated`, błąd uruchomienia → klasa błędu, zwykłe wyjście → kod i stdout", async (t) => {
  const dir = await tempDir(t);
  const big = await script(dir, "big", `i=0; while [ $i -lt 2000 ]; do echo 0123456789012345678901234567890123456789; i=$((i+1)); done`);
  const r = await runBounded(big, [], { timeoutMs: 10_000, env: { PATH: "/usr/bin:/bin" }, maxBytes: 1000 });
  assert.equal(r.truncated, true);
  assert.equal(r.stdout.length, 1000);
  assert.equal(r.code, null);
  const missing = await runBounded(join(dir, "nie-ma"), [], { timeoutMs: 1000, env: {} });
  assert.equal(missing.error, "ENOENT");
  assert.equal(missing.code, null);
  const plain = await script(dir, "plain", `echo "$1-$2"; echo "na stderr" >&2; exit 0`);
  const ok = await runBounded(plain, ["a b", "c"], { timeoutMs: 10_000, env: { PATH: "/usr/bin:/bin" } });
  assert.equal(ok.code, 0);
  assert.equal(ok.stdout.toString(), "a b-c\n", "argumenty bez powłoki, stderr odrzucony");
  // stdin = /dev/null: `read` w profilu dostaje EOF, nie wisi.
  const reader = await script(dir, "reader", `if read x; then echo "czytal:$x"; else echo eof; fi`);
  assert.equal((await runBounded(reader, [], { timeoutMs: 10_000, env: { PATH: "/usr/bin:/bin" } })).stdout.toString(), "eof\n");
});
