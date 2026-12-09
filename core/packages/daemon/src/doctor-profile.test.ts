/** WP1-B4 (spec D5 v2 §8.5d, P12; K0-22c, K0-32): linie doctora `claude.flags` (jedno `claude --help` na atrapie,
 *  obecność flag argv zadań) i INFO `profil` (bez imienia). Fasada Claude Code jak w doctor.test.ts (C10): prawdziwy
 *  `ClaudeCli` z atrapą procesów i powłoki logowania — ani `claude`, ani `/bin/zsh` nie startują. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CLAUDE_TASK_FLAGS, doctorLines, missingClaudeFlags, probeClaudeCode, probeDaemon, type ClaudeVersionSource, type DaemonProbe, type ProbeContext } from "./doctor";
import { resolveDockPaths } from "./paths";
import { defaultDockProfile } from "./settings-store";
import { ClaudeVersionProbe } from "./claude-version";
import { ClaudeCli } from "./core/claude-cli";
import { LoginEnv, type RunOptions, type RunResult, type Runner } from "./core/login-env";

const BIN = "/Users/u/.local/bin/claude";
const RUN_BASE: Omit<RunResult, "stdout" | "code"> = { signal: null, timedOut: false, truncated: false, matched: false, error: null };
const out = (code: number | null, stdout: string, over: Partial<RunResult> = {}): RunResult => ({ ...RUN_BASE, code, stdout: Buffer.from(stdout), ...over });
const fakeLogin: Runner = async (_file, args) => out(null, `${args[3]}PATH=/login/bin:/usr/bin\0HOME=/Users/u\0ANTHROPIC_API_KEY=k\0${args[4]}`, { matched: true });

/** Pomoc w kształcie `claude --help` (commander.js): wszystkie flagi zadań. */
const HELP = [
  "Usage: claude [options] [command] [prompt]", "", "Options:",
  "  -d, --debug [filter]               Enable debug mode",
  "  -p, --print                        Print response and exit",
  "  --input-format <format>            Input format (only works with --print)",
  "  --permission-prompt-tool <tool>    MCP tool to use for permission prompts",
  "  --session-id <uuid>                Use a specific session ID",
  "  -n, --name <name>                  Display name for the session",
  "  --append-system-prompt <prompt>    Append a system prompt",
  "  -h, --help                         Display help for command", "",
].join("\n");

function facade(o: { version?: string } = {}) {
  const run: Runner = async (_file, args) => {
    if (args[0] === "--version") return out(0, `${o.version ?? "2.1.310"} (Claude Code)\n`);
    if (args[0] === "auth") return out(0, `{"loggedIn": true}`);
    return out(127, "");
  };
  const cli = new ClaudeCli({
    bins: () => ({}), home: "/Users/u", run, isExecutable: async (p) => p === BIN,
    loginEnv: new LoginEnv({ run: fakeLogin, env: () => ({ HOME: "/Users/u" }) }),
  });
  return new ClaudeVersionProbe(cli);
}

/** Atrapa `claude --help`: rejestruje wywołania (plik, argv, opcje), wynik z `respond`. */
function helpRun(respond: () => RunResult | Promise<RunResult> = () => out(0, HELP)) {
  const calls: { file: string; args: readonly string[]; opts: RunOptions }[] = [];
  const run: Runner = async (file, args, opts) => { calls.push({ file, args, opts }); return respond(); };
  return { run, calls };
}

function ctx(home: string, over: Partial<ProbeContext> = {}): ProbeContext {
  return {
    paths: resolveDockPaths({ env: { MC_DOCK_DIR: join(home, "dock"), MC_DOCK_PORT: "47998" }, home }),
    bins: {}, claudeBin: null, feed: null, instanceId: "i", hosts: () => [], listening: () => true, ...over,
  };
}

const line = (p: DaemonProbe, label: string) => doctorLines(p).find((l) => l.label === label);

test("missingClaudeFlags: wszystkie flagi zadań; brakująca bez fałszywych trafień (--name-x, --session-ids); tekst bez --help → null", () => {
  assert.deepEqual([...CLAUDE_TASK_FLAGS], ["--session-id", "--input-format", "--permission-prompt-tool", "--name", "--append-system-prompt"]);
  assert.deepEqual(missingClaudeFlags(HELP), []);
  assert.deepEqual(missingClaudeFlags(HELP.replace("  -n, --name <name>", "  --name-only")), ["--name"]);
  assert.deepEqual(missingClaudeFlags(HELP.replace("--session-id <uuid>", "--session-ids <uuid>")), ["--session-id"]);
  assert.deepEqual(missingClaudeFlags(HELP.replace("--append-system-prompt", "--append-system-prompt-file")), ["--append-system-prompt"]);
  assert.deepEqual(missingClaudeFlags("  --help\n  x--name --input-formats"), [...CLAUDE_TASK_FLAGS], "flaga sklejona z poprzedzającym znakiem nie liczy się");
  assert.equal(missingClaudeFlags(""), null);
  assert.equal(missingClaudeFlags("error: unknown option --hel\n--session-id"), null, "bez --help to nie jest pomoc");
});

test("claude.flags: jedno claude --help z env powłoki logowania i cwd = HOME; ok / warn brakującej flagi / info przy niejednoznacznym wyniku", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-flags-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const h = helpRun();
  const p = await probeDaemon(ctx(home, { claudeVersion: facade(), claudeRun: h.run }), false);
  assert.deepEqual(p.claudeFlags, { required: [...CLAUDE_TASK_FLAGS], missing: [] });
  assert.deepEqual(line(p, "claude.flags"), { level: "ok", label: "claude.flags", detail: `flagi zadań w claude --help: ${CLAUDE_TASK_FLAGS.join(" ")}` });
  assert.equal(h.calls.length, 1);
  assert.equal(h.calls[0].file, BIN);
  assert.deepEqual(h.calls[0].args, ["--help"]);
  assert.equal(h.calls[0].opts.timeoutMs, 5000, "limit jak --version (K0-15)");
  assert.equal(h.calls[0].opts.cwd, home, "cwd = HOME z DockPaths");
  assert.equal(h.calls[0].opts.env.PATH, "/login/bin:/usr/bin", "env z LoginEnv.childEnv fasady (K0-03a)");
  assert.equal(h.calls[0].opts.env.ANTHROPIC_API_KEY, "k");
  assert.ok((h.calls[0].opts.maxBytes ?? 0) > 0, "wyjście ograniczone");
  // Kolejność linii Claude Code: version, auth, flags — po binarkach, przed feedem.
  const labels = doctorLines(p).map((l) => l.label);
  assert.deepEqual(labels.filter((l) => l.startsWith("claude.")), ["claude.version", "claude.auth", "claude.flags"]);
  assert.ok(labels.indexOf("claude.flags") < labels.indexOf("claude agents --json"));
  // JSON z /api/health?probe=1 renderuje się tak samo.
  assert.deepEqual(doctorLines(JSON.parse(JSON.stringify(p))), doctorLines(p));

  const missing = await probeDaemon(ctx(home, { claudeVersion: facade(), claudeRun: helpRun(() => out(0, HELP.replace("  -n, --name <name>", ""))).run }), false);
  assert.deepEqual(missing.claudeFlags?.missing, ["--name"]);
  assert.deepEqual(line(missing, "claude.flags"), { level: "warn", label: "claude.flags",
    detail: "claude --help nie wymienia: --name — zadania z tablicy mogą nie ruszyć; zaktualizuj Claude Code (claude update)" });
  assert.equal(doctorLines(missing).some((l) => l.level === "fail" && l.label.startsWith("claude.")), false, "brak flagi to warn (kod doctora 0)");

  for (const [why, r] of [
    ["kod ≠ 0", out(1, HELP)], ["limit 5 s", out(null, "", { timedOut: true })], ["błąd uruchomienia", out(null, "", { error: "ENOENT" })],
    ["ucięte wyjście", out(null, HELP, { truncated: true })], ["wyjście bez --help", out(0, "2.1.310 (Claude Code)\n")],
  ] as const) {
    const q = await probeDaemon(ctx(home, { claudeVersion: facade(), claudeRun: helpRun(() => r).run }), false);
    assert.deepEqual(q.claudeFlags, { required: [...CLAUDE_TASK_FLAGS], missing: null }, why);
    assert.deepEqual(line(q, "claude.flags"), { level: "info", label: "claude.flags", detail: "nie da się ustalić (claude --help bez odpowiedzi w 5 s albo nieznane wyjście)" }, why);
  }
});

test("claude.flags: pamięć per binarka i wersja (Stan odświeża ?probe=1), --deep i nowa wersja sprawdzają od nowa, wynik nieznany nie jest pamiętany", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-flags-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const f = facade();
  let answer: RunResult = out(0, HELP);
  const h = helpRun(() => answer);
  const c = ctx(home, { claudeVersion: f, claudeRun: h.run });
  await probeDaemon(c, false);
  await probeDaemon(c, false);
  assert.equal(h.calls.length, 1, "drugi doctor z pamięci");
  await probeDaemon(c, true);
  assert.equal(h.calls.length, 2, "--deep od nowa");
  f.cli.noteInitVersion("2.1.320");
  await probeDaemon(c, false);
  assert.equal(h.calls.length, 3, "nowa wersja (system/init zadania) = nowa pomoc");
  // Druga fasada (inny demon) nie dzieli pamięci.
  await probeDaemon(ctx(home, { claudeVersion: facade(), claudeRun: h.run }), false);
  assert.equal(h.calls.length, 4);
  // Nieznany wynik: następny doctor próbuje ponownie, a udany zostaje.
  const g = facade();
  answer = out(null, "", { timedOut: true });
  const c2 = ctx(home, { claudeVersion: g, claudeRun: h.run });
  assert.equal((await probeDaemon(c2, false)).claudeFlags?.missing, null);
  answer = out(0, HELP);
  assert.deepEqual((await probeDaemon(c2, false)).claudeFlags?.missing, []);
  await probeDaemon(c2, false);
  assert.equal(h.calls.length, 6);
});

test("claude.flags w limicie czekania doctora: zawieszone --help → info, a późniejszy wynik trafia do pamięci", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-flags-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  let release!: (r: RunResult) => void;
  const pending = new Promise<RunResult>((r) => { release = r; });
  const h = helpRun(() => pending);
  const f = facade();
  const t0 = Date.now();
  const first = await probeDaemon(ctx(home, { claudeVersion: f, claudeRun: h.run, claudeWaitMs: 60 }), false);
  assert.ok(Date.now() - t0 < 2000);
  assert.equal(first.claudeFlags?.missing, null);
  assert.equal(line(first, "claude.flags")?.level, "info");
  assert.equal(first.claude?.loggedIn, true, "auth status równolegle, nie czeka na --help");
  release(out(0, HELP));
  await pending;
  await new Promise((r) => setImmediate(r));
  const second = await probeDaemon(ctx(home, { claudeVersion: f, claudeRun: h.run, claudeWaitMs: 60 }), false);
  assert.deepEqual(second.claudeFlags?.missing, []);
  assert.equal(h.calls.length, 1, "jedno --help na oba doctory");
});

test("claude.flags tylko przy znanej binarce: brak fasady, brak binarki, bins.claude=null, wyszukiwanie w toku → bez --help i bez linii; probeClaudeCode bez --help", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-flags-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const h = helpRun();
  const none = await probeDaemon(ctx(home, { claudeRun: h.run }), false);
  assert.equal("claudeFlags" in none, false);
  const noBin = new ClaudeVersionProbe(new ClaudeCli({ bins: () => ({}), home: "/Users/u", run: async () => out(127, ""), isExecutable: async () => false,
    loginEnv: new LoginEnv({ run: fakeLogin, env: () => ({ HOME: "/Users/u" }) }) }));
  const disabled = new ClaudeVersionProbe(new ClaudeCli({ bins: () => ({ claude: null }), home: "/Users/u", run: async () => { throw new Error("spawn"); } }));
  const searching: ClaudeVersionSource = { info: () => null, cli: { version: () => new Promise<string | null>(() => undefined), authStatus: async () => true } };
  for (const [why, src, wait] of [["brak binarki", noBin, undefined], ["bins.claude=null", disabled, undefined], ["w toku", searching, 30]] as const) {
    const p = await probeDaemon(ctx(home, { claudeVersion: src, claudeRun: h.run, ...(wait ? { claudeWaitMs: wait } : {}) }), false);
    assert.equal("claudeFlags" in p, false, why);
    assert.equal(doctorLines(p).some((l) => l.label === "claude.flags"), false, why);
  }
  // Starszy JSON z `claudeFlags`, ale bez `claude` — renderer nie pokazuje linii (tylko przy state found).
  const orphan = { ...none, claudeFlags: { required: [...CLAUDE_TASK_FLAGS], missing: [] } } as DaemonProbe;
  assert.equal(doctorLines(orphan).some((l) => l.label === "claude.flags"), false);
  // Eksport C10 `probeClaudeCode` nie uruchamia --help (zakres: wersja i logowanie).
  assert.equal((await probeClaudeCode(facade(), false)).state, "found");
  assert.equal(h.calls.length, 0, "żadnego claude --help");
});

test("profil: linia INFO bez imienia (imię ustawione/brak, język, voice.backend, rutyny); bez profilu brak pola i linii", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mc-doc-profile-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const NAME = "Zażółć Gęślą";
  const named = await probeDaemon(ctx(home, { profile: { ownerName: NAME, language: "en", voice: { backend: "speech-server", appleServerConsent: true } }, routinesEnabled: true }), false);
  assert.deepEqual(named.config, { ownerName: "set", language: "en", voiceBackend: "speech-server", routinesEnabled: true });
  assert.deepEqual(line(named, "profil"), { level: "info", label: "profil", detail: "imię właściciela: ustawione; język: en; voice.backend: speech-server; rutyny: włączone" });
  assert.equal(JSON.stringify(named).includes(NAME), false, "imię nie trafia do JSON sondy (K0-32)");
  assert.equal(doctorLines(named).some((l) => l.detail.includes(NAME)), false, "ani do raportu");
  assert.equal(doctorLines(named).at(-1)?.label, "profil", "na końcu raportu");

  const plain = await probeDaemon(ctx(home, { profile: defaultDockProfile(), routinesEnabled: false }), false);
  assert.deepEqual(plain.config, { ownerName: "unset", language: "en", voiceBackend: "auto", routinesEnabled: false });
  assert.equal(line(plain, "profil")?.detail, "imię właściciela: brak; język: en; voice.backend: auto; rutyny: wyłączone");
  // Profil bez ownerName (kontekst C10/D9: tylko language i voice) i bez routinesEnabled → „brak”, „nieznane”.
  const partial = await probeDaemon(ctx(home, { profile: { language: "pl", voice: { backend: "off", appleServerConsent: false } } }), false);
  assert.deepEqual(partial.config, { ownerName: "unset", language: "pl", voiceBackend: "off", routinesEnabled: null });
  assert.match(line(partial, "profil")!.detail, /rutyny: nieznane$/);
  assert.equal((await probeDaemon(ctx(home, { profile: { ...defaultDockProfile(), ownerName: "   " } }), false)).config?.ownerName, "unset");

  const without = await probeDaemon(ctx(home), false);
  assert.equal("config" in without, false);
  assert.equal(doctorLines(without).some((l) => l.label === "profil"), false, "JSON starszego demona / tryb embedded: bez linii");
  assert.equal(doctorLines(named).filter((l) => l.level === "fail").some((l) => l.label === "profil"), false);
});
