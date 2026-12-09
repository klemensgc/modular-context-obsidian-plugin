/** WP1-C8 (spec D5 v2 D5-20, §9.3, §11.2 `claude --version`; K0-15, K0-19a): `ClaudeVersionProbe` — fasada nad
 *  `ClaudeCli` dla `/api/health.claude`. Parsowanie wersji, limit 5 s → `version: null`, `bins.claude = null` →
 *  bez spawnu, `refresh()`, `null` przed pierwszym wyszukiwaniem, `minOk` wg `MIN_CLAUDE`. Bez prawdziwego
 *  `claude` i bez `/bin/zsh -lc`: powłoka logowania to atrapa `run`, `claude` — atrapa `run` albo skrypt `/bin/sh`
 *  w katalogu tymczasowym (ścieżka prawdziwego procesu `runBounded`). */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ClaudeVersionProbe, claudeVersionInfo } from "./claude-version";
import { CLAUDE_EXEC_TIMEOUT_MS, ClaudeCli } from "./core/claude-cli";
import { LoginEnv, type RunOptions, type RunResult, type Runner } from "./core/login-env";
import { MIN_CLAUDE } from "./hooks/table";

const HOME = "/Users/u";
const BIN = "/Users/u/.local/bin/claude";
const BASE: Omit<RunResult, "stdout" | "code"> = { signal: null, timedOut: false, truncated: false, matched: false, error: null };
const out = (code: number | null, stdout: string, over: Partial<RunResult> = {}): RunResult => ({ ...BASE, code, stdout: Buffer.from(stdout), ...over });

/** Atrapa powłoki logowania: odpowiada znacznikami z argv (nigdy nie startuje `/bin/zsh`). */
const fakeLogin: Runner = async (_file, args) => out(null, `${args[3]}PATH=/usr/bin:/bin\0${args[4]}`, { matched: true });

type Call = { file: string; args: readonly string[]; opts: RunOptions };

function cliWith(o: { bins?: { claude?: string | null }; exec?: (p: string) => Promise<boolean>; version?: () => RunResult; calls?: Call[] }) {
  const calls = o.calls ?? [];
  const run: Runner = async (file, args, opts) => {
    calls.push({ file, args, opts });
    if (args[0] === "--version") return o.version ? o.version() : out(0, "2.1.310 (Claude Code)\n");
    if (args[0] === "auth") return out(0, `{"loggedIn": true}`);
    return out(127, "");
  };
  const cli = new ClaudeCli({
    bins: () => o.bins ?? {}, home: HOME, run, isExecutable: o.exec ?? (async (p) => p === BIN),
    loginEnv: new LoginEnv({ run: fakeLogin, env: () => ({ HOME }) }),
  });
  return { cli, calls };
}

test("claude --version: przed wyszukiwaniem null; po start() {path, version, minOk}; jedno --version z limitem 5 s", async () => {
  const { cli, calls } = cliWith({});
  const probe = new ClaudeVersionProbe(cli);
  assert.equal(probe.info(), null, "przed pierwszym wyszukiwaniem: nie wiadomo (hooks status nie zgłasza claude-missing)");
  await probe.start();
  await probe.start(); // idempotentne
  assert.deepEqual(probe.info(), { path: BIN, version: "2.1.310", minOk: true });
  const versions = calls.filter((c) => c.args[0] === "--version");
  assert.equal(versions.length, 1, "jedno claude --version po starcie");
  assert.equal(versions[0].file, BIN);
  assert.equal(versions[0].opts.timeoutMs, CLAUDE_EXEC_TIMEOUT_MS);
  assert.equal(CLAUDE_EXEC_TIMEOUT_MS, 5000, "limit 5 s (D5-20)");
  assert.equal(versions[0].opts.cwd, HOME);
});

test("claude --version: parsowanie; wersja starsza niż MIN_CLAUDE → minOk false; śmieci, kod ≠ 0 i limit → version null, minOk null", async () => {
  assert.equal(MIN_CLAUDE, "2.1.303");
  const cases: Array<[() => RunResult, string | null, boolean | null]> = [
    [() => out(0, "2.1.303 (Claude Code)\n"), "2.1.303", true],
    [() => out(0, "v2.2.0\n"), "2.2.0", true],
    [() => out(0, "2.1.302 (Claude Code)\n"), "2.1.302", false],
    [() => out(0, "Claude Code\n"), null, null],
    [() => out(1, "2.1.310\n"), null, null],
    [() => out(null, "", { timedOut: true }), null, null],
    [() => out(null, "", { error: "ENOENT" }), null, null],
  ];
  for (const [version, v, minOk] of cases) {
    const probe = new ClaudeVersionProbe(cliWith({ version }).cli);
    await probe.start();
    assert.deepEqual(probe.info(), { path: BIN, version: v, minOk }, `wyjście → ${v}`);
  }
});

test("bins.claude = null → {path: null, version: null, minOk: null} bez spawnu i bez powłoki; brak binarki → to samo", async () => {
  const calls: Call[] = [];
  const disabled = new ClaudeVersionProbe(cliWith({ bins: { claude: null }, calls, exec: async (p) => { throw new Error(`fs: ${p}`); } }).cli);
  assert.deepEqual(disabled.info(), { path: null, version: null, minOk: null }, "jawne wyłączenie widać od razu");
  await disabled.start();
  assert.deepEqual(disabled.info(), { path: null, version: null, minOk: null });
  assert.equal(calls.length, 0, "żadnego procesu");

  const missingCalls: Call[] = [];
  const missing = new ClaudeVersionProbe(cliWith({ exec: async () => false, calls: missingCalls }).cli);
  await missing.start();
  assert.deepEqual(missing.info(), { path: null, version: null, minOk: null });
  assert.equal(missingCalls.filter((c) => c.args[0] === "--version").length, 0);
});

test("refresh(): nowe wyszukiwanie i nowe --version (POST /api/tasks/rescan → ta sama instancja ClaudeCli)", async () => {
  let reply = "2.1.290 (Claude Code)\n";
  const { cli, calls } = cliWith({ version: () => out(0, reply) });
  const probe = new ClaudeVersionProbe(cli);
  await probe.start();
  assert.deepEqual(probe.info(), { path: BIN, version: "2.1.290", minOk: false });
  reply = "2.1.310 (Claude Code)\n"; // użytkownik zrobił `claude update`
  assert.deepEqual(await probe.refresh(), { path: BIN, version: "2.1.310", minOk: true });
  assert.deepEqual(probe.info(), { path: BIN, version: "2.1.310", minOk: true });
  assert.equal(calls.filter((c) => c.args[0] === "--version").length, 2);
  assert.equal(probe.cli, cli, "fasada nie ma własnego stanu poza ClaudeCli");
});

test("wersja z system/init zadania wygrywa z sondą (jedna migawka ClaudeCli)", async () => {
  const { cli } = cliWith({ version: () => out(0, "2.1.300\n") });
  const probe = new ClaudeVersionProbe(cli);
  await probe.start();
  assert.equal(probe.info()?.minOk, false);
  cli.noteInitVersion("2.1.311");
  assert.deepEqual(probe.info(), { path: BIN, version: "2.1.311", minOk: true });
});

test("claudeVersionInfo: czysta funkcja nad ClaudeCli.info()", () => {
  const base = { disabled: false, found: true, path: BIN, source: "known" as const, version: "2.1.310", versionSource: "probe" as const,
    loggedIn: null, authAt: null, resolvedAt: 1 };
  assert.deepEqual(claudeVersionInfo({ info: () => base }), { path: BIN, version: "2.1.310", minOk: true });
  assert.deepEqual(claudeVersionInfo({ info: () => base }, "3.0.0"), { path: BIN, version: "2.1.310", minOk: false });
  assert.equal(claudeVersionInfo({ info: () => ({ ...base, found: false, path: null, resolvedAt: null }) }), null);
  assert.deepEqual(claudeVersionInfo({ info: () => ({ ...base, found: false, path: null }) }), { path: null, version: null, minOk: null });
  assert.deepEqual(claudeVersionInfo({ info: () => ({ ...base, disabled: true, resolvedAt: null }) }), { path: null, version: null, minOk: null });
  assert.deepEqual(claudeVersionInfo({ info: () => ({ ...base, version: null }) }), { path: BIN, version: null, minOk: null });
});

test("claude --version przez prawdziwy proces (runBounded): atrapa claude w /bin/sh; zawieszona atrapa → limit → version null", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-claude-version-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const fake = join(dir, "claude");
  await writeFile(fake, `#!/bin/sh\n[ "$1" = "--version" ] && { echo "2.1.310 (Claude Code)"; exit 0; }\nexit 1\n`);
  await chmod(fake, 0o755);
  const login = new LoginEnv({ run: fakeLogin, env: () => ({ HOME: dir }) });
  const ok = new ClaudeVersionProbe(new ClaudeCli({ bins: () => ({ claude: fake }), home: dir, loginEnv: login }));
  await ok.start();
  assert.deepEqual(ok.info(), { path: fake, version: "2.1.310", minOk: true });

  const hang = join(dir, "claude-hang");
  await writeFile(hang, "#!/bin/sh\nexec sleep 30\n");
  await chmod(hang, 0o755);
  const started = Date.now();
  const slow = new ClaudeVersionProbe(new ClaudeCli({ bins: () => ({ claude: hang }), home: dir, loginEnv: login, execTimeoutMs: 300 }));
  await slow.start();
  assert.ok(Date.now() - started < 5000, "limit zadziałał");
  assert.deepEqual(slow.info(), { path: hang, version: null, minOk: null });
});
