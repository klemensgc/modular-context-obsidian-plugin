/** `dockd hooks install|uninstall|status …` — warstwa CLI nad `runHooks` (spec D5 v2 P6, §2.1–§2.5; K0-15,
 *  K0-15a, K0-15c, K0-02, K0-01). `main.ts` oddaje tu `argv.slice(1)`, gdy `argv[0] === "hooks"` (przed
 *  `parseArgs`). `status` (WP1-C8): `runHooksStatusCli` → `hooksStatus` (`status.ts`) = plan `install
 *  --dry-run` + sygnały życia; node jak przy instalacji (D5-05), bez sprawdzenia miejsca aplikacji
 *  (`status` działa z każdego miejsca, D5-18), jawne `--node` musi istnieć (§2.1: `node-missing`, exit 2).
 *  `CLAUDE_CONFIG_DIR` z powłoki logowania (D5-21, K0-15d): `io.loginVar` = `loginShellVar` w
 *  `processHooksIo()` (wejście `main.ts`) — wyłącznie z jawnie podanego `io` albo `deps.loginVar`, więc
 *  testy z własnym `io` nie uruchamiają powłoki logowania.
 *
 *  Przebieg: parser (§2.1: flagi kontraktu K0-15 + deweloperskie, tabela flag per podkomenda, walidacja;
 *  `--flaga wartość` i `--flaga=wartość`) → Node z `context.source` (`node-too-old`) → domyślne ścieżki i port
 *  z `resolveDockPaths(env)` (O-8: `MC_DOCK_DIR`, `MC_DOCK_PORT`, `MC_DOCK_CLAUDE_SETTINGS`, `MC_DOCK_CODEX_DIR`;
 *  flagi wygrywają) → instalacja: shim `S` = `dock-hook.cjs` obok `dockd.cjs`, node `N` = `resolveHookNode`
 *  (`--node` > `nodePath` z `<dir>/settings.json` > `stableNodePath(execPath)`; w trybie bundla bez flagi
 *  `execPath`), tryb bundla: odmowa `app-location` dla aplikacji albo `N` spoza `/Applications`,
 *  `~/Applications` (zwolnienie `MC_DOCK_DEV=1`, K0-15a) → `runHooks` → render (tekst albo JSON).
 *  Kody wyjścia (§2.2): 0 raport; 2 odmowa i błąd użycia; 3 zły JSON i zła struktura; 1 wyścig, `--expect`
 *  niezgodne, blokada, błąd I/O (`BŁĄD: <kod>: <ścieżka>`, bez `strerror`) i każdy inny wyjątek
 *  (`nieoczekiwany błąd`, nigdy stos ani treść pliku). Przy `--json` stdout = jeden dokument, stderr pusty.
 *
 *  Łańcuch importu `main.ts → cli.ts → install.ts → shim-text.ts` osadza tekst shima (`mc:dock-hook-shim`) w
 *  `dist/dockd.cjs`; `launcher.shimOk` porównuje go z `dock-hook.cjs` obok bundla (K0-15c).
 *  Bez `*Sync` (zapadka `sync-spawn.test.ts`); jedyny proces potomny to asynchroniczna powłoka logowania
 *  `io.loginVar` (≤3 s, `login-env.ts`), nigdy `claude`.
 *
 *  WP1-A2 (spec D5 v2 §8.5c, K0-22d): `installShimBeside` — shim `S` obok kopii bundla, którą robi `dockd install`
 *  (`<dir>/daemon/`), żeby `dockd hooks install` uruchomiony stamtąd miał `S` (bez tego `shim-missing`). */
import { constants as fsConstants } from "node:fs";
import { access, lstat, readFile, realpath as fsRealpath, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { loginShellVar } from "../core/login-env";
import { DockPathsError, resolveDockPaths, type DockPaths } from "../paths";
import { SHIM_FILE, appLocationProblem, devMode, locateDockd, readNodePathSetting, resolveHookNode, type Realpath } from "../node-path";
import {
  HooksLockedError, HooksRaceError, HooksRefusal, HooksStructureError, absolutePath, atomicWrite, childPath, runHooks,
  type HooksDeps, type HooksOptions,
} from "./install";
import HOOK_SHIM from "./shim-text";
import { hasReviverSource } from "./json-read";
import { hooksLang } from "./messages";
import { EXPECT_RE } from "./plan";
import { exitCodeOf, renderJson, renderText, type HooksCliError, type HooksOutcome, type HooksSubcommand } from "./render";
import { hooksStatus, renderStatusJson, renderStatusText, type HooksStatusDeps, type HooksStatusOptions, type HooksStatusReport } from "./status";

// ── Argumenty ─────────────────────────────────────────────────────────────────────────────

export interface HooksArgs {
  command: HooksSubcommand;
  json: boolean;
  dryRun: boolean;
  expect: string | null;
  node: string | null;
  only: "claude" | "codex" | null;
  codex: boolean;
  claudeSettings: string | null;
  claudeLocalSettings: string | null;
  codexHooks: string | null;
  clientDir: string | null;
  port: number | null;
  forceOffline: boolean;
}

/** Zły argument, nieznana flaga, brak podkomendy (exit 2, `error.kind: "usage"`). */
export class HooksUsageError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "HooksUsageError";
  }
}

const SUBCOMMANDS: ReadonlyArray<HooksSubcommand> = ["install", "uninstall", "status"];
const BOOL_FLAGS = new Set(["--json", "--dry-run", "--codex", "--force-offline"]);
const VALUE_FLAGS = new Set([
  "--expect", "--node", "--only", "--claude-settings", "--claude-local-settings", "--codex-hooks", "--client-dir", "--port",
]);
/** Flagi deweloperskie i testowe (poza kontraktem aplikacji) — każda podkomenda. */
const DEV_FLAGS = ["--claude-local-settings", "--codex-hooks", "--client-dir", "--port", "--force-offline"];
/** Tabela §2.1: która podkomenda przyjmuje którą flagę kontraktu. */
const ACCEPTS: Readonly<Record<HooksSubcommand, ReadonlySet<string>>> = Object.freeze({
  install: new Set(["--json", "--dry-run", "--expect", "--node", "--codex", "--claude-settings", ...DEV_FLAGS]),
  uninstall: new Set(["--json", "--dry-run", "--expect", "--only", "--codex", "--claude-settings", ...DEV_FLAGS]),
  status: new Set(["--json", "--codex", "--node", "--claude-settings", ...DEV_FLAGS]),
});

/** Parser `dockd hooks …` (§2.1). Nieznana flaga (`--preview`, `--python`, `--install`, `--uninstall`, …), brak albo
 *  nieznana podkomenda, flaga spoza tabeli podkomendy, zła wartość → `HooksUsageError`. Powtórzona flaga: ostatnia
 *  wygrywa (jak argparse). Ścieżka `--node` sprawdzana później (odmowa `node-missing`, §2.1). */
export function parseHooksArgs(argv: ReadonlyArray<string>): HooksArgs {
  let command: HooksSubcommand | null = null;
  const seen = new Map<string, string | true>();
  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (!token.startsWith("-")) {
      if (command !== null) throw new HooksUsageError(`nieoczekiwany argument: ${token}`);
      if (!(SUBCOMMANDS as ReadonlyArray<string>).includes(token)) throw new HooksUsageError(`nieznane polecenie: ${token}`);
      command = token as HooksSubcommand;
      continue;
    }
    const eq = token.indexOf("=");
    const name = eq > 0 ? token.slice(0, eq) : token;
    if (BOOL_FLAGS.has(name)) {
      if (eq > 0) throw new HooksUsageError(`flaga ${name} nie przyjmuje wartości`);
      seen.set(name, true);
    } else if (VALUE_FLAGS.has(name)) {
      const value = eq > 0 ? token.slice(eq + 1) : argv[++i];
      if (value === undefined) throw new HooksUsageError(`flaga ${name} wymaga wartości`);
      if (value === "") throw new HooksUsageError(`flaga ${name} wymaga niepustej wartości`);
      seen.set(name, value);
    } else {
      throw new HooksUsageError(`nieznana flaga: ${name}`);
    }
  }
  if (command === null) throw new HooksUsageError("brak polecenia (install, uninstall albo status)");
  for (const name of seen.keys()) {
    if (!ACCEPTS[command].has(name)) throw new HooksUsageError(`flaga ${name} nie dotyczy polecenia ${command}`);
  }
  const str = (name: string): string | null => {
    const v = seen.get(name);
    return typeof v === "string" ? v : null;
  };
  const expect = str("--expect");
  if (expect !== null && !EXPECT_RE.test(expect)) throw new HooksUsageError("--expect musi mieć 64 znaki hex (pole expect z podglądu)");
  const only = str("--only");
  if (only !== null && only !== "claude" && only !== "codex") throw new HooksUsageError("--only przyjmuje wartość claude albo codex");
  const rawPort = str("--port");
  let port: number | null = null;
  if (rawPort !== null) {
    port = /^\d{1,5}$/.test(rawPort) ? Number(rawPort) : NaN;
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new HooksUsageError("--port musi być w zakresie 1..65535");
  }
  return {
    command, json: seen.has("--json"), dryRun: seen.has("--dry-run"), expect, node: str("--node"), only: only === "claude" || only === "codex" ? only : null,
    codex: seen.has("--codex"), claudeSettings: str("--claude-settings"), claudeLocalSettings: str("--claude-local-settings"),
    codexHooks: str("--codex-hooks"), clientDir: str("--client-dir"), port, forceOffline: seen.has("--force-offline"),
  };
}

// ── Shim obok kopii bundla (`dockd install`, §8.5c) ───────────────────────────────────────

/** Wynik `installShimBeside`: ścieżka `S` i czy plik trzeba było zapisać. */
export interface ShimBeside { path: string; written: boolean }

/** `dockd install` (instalacja deweloperska) kopiuje bundel do `<dir>/daemon/dockd.cjs`, a `dockd hooks install`
 *  uruchomiony stamtąd bierze `S` = `dock-hook.cjs` z tego samego katalogu (§2.1). Obok kopii trafia więc shim
 *  tego bundla (spec D5 v2 §8.5c, K0-22d): tekst osadzony w `dockd.cjs` (`HOOK_SHIM` — te same bajty co
 *  `dist/dock-hook.cjs`, test `embedded shim equals dist file`), nie plik spod źródła — kopia nie zależy od tego,
 *  czy obok źródła leży shim, a `launcher.shimOk` i doctor porównują `S` właśnie z tym tekstem. Zapis atomowy 0600
 *  (`atomicWrite`: tmp + fsync + rename, jak kopia bundla); zwykły plik 0600 z tymi samymi bajtami → bez zapisu. */
export async function installShimBeside(script: string, text: string = HOOK_SHIM): Promise<ShimBeside> {
  const path = join(dirname(script), SHIM_FILE);
  const bytes = Buffer.from(text, "utf8");
  const st = await lstat(path).catch(() => null);
  if (st?.isFile() && (st.mode & 0o777) === 0o600 && (await readFile(path).catch(() => null))?.equals(bytes)) return { path, written: false };
  await atomicWrite(path, bytes, 0o600);
  return { path, written: true };
}

// ── Klasyfikacja błędów (§2.2) ────────────────────────────────────────────────────────────

const BAD_JSON_PATH_RE = /^uszkodzony JSON w (.+): (?:SyntaxError|utf8|BOM)$/;

/** Wyjątek → klasa, kod, komunikat i kod wyjścia (§2.2, §2.4). Nigdy stos ani treść pliku. */
export function classifyHooksError(e: unknown): HooksCliError {
  if (e instanceof HooksUsageError || e instanceof DockPathsError || e instanceof RangeError) {
    return { kind: "usage", code: "usage", message: e.message, path: null, hint: null, exitCode: 2 };
  }
  if (e instanceof HooksRefusal) {
    return { kind: "refusal", code: e.code, message: e.message, path: e.path, hint: e.hint ? [...e.hint] : null, exitCode: 2 };
  }
  if (e instanceof HooksStructureError) {
    const path = BAD_JSON_PATH_RE.exec(e.message)?.[1] ?? null;
    return { kind: e.kind, code: e.code ?? e.kind, message: e.message, path, hint: null, exitCode: 3 };
  }
  if (e instanceof HooksRaceError) return { kind: e.kind, code: e.kind, message: e.message, path: e.path, hint: null, exitCode: 1 };
  if (e instanceof HooksLockedError) return { kind: "locked", code: "locked", message: e.message, path: e.path, hint: null, exitCode: 1 };
  const errno = e as NodeJS.ErrnoException | null;
  if (errno && typeof errno.code === "string" && /^E[A-Z0-9]+$/.test(errno.code)) {
    const path = typeof errno.path === "string" ? errno.path : null;
    return { kind: "io", code: errno.code, message: path ? `${errno.code}: ${path}` : errno.code, path, hint: null, exitCode: 1 };
  }
  return { kind: "io", code: "unexpected", message: "nieoczekiwany błąd", path: null, hint: null, exitCode: 1 };
}

// ── Wejście/wyjście ───────────────────────────────────────────────────────────────────────

export interface HooksCliIo {
  /** Zapis na stdout; obietnica = dane oddane do systemu (przed `process.exit` w `main.ts`). */
  stdout(text: string): void | Promise<void>;
  stderr(text: string): void | Promise<void>;
  env: Readonly<Record<string, string | undefined>>;
  cwd: string;
  /** Ścieżka uruchomionego `dockd.cjs` (`process.argv[1]`, bez `realpath`): shim i tryb bundla. */
  script: string;
  /** `process.execPath` (node bez `--node`). */
  execPath: string;
  /** Zmienna z powłoki logowania (`CLAUDE_CONFIG_DIR`, D5-21). Brana wyłącznie z jawnie podanego `io`
   *  (`processHooksIo()` w `main.ts`); `deps.loginVar` wygrywa. */
  loginVar?: (name: string) => Promise<string | null>;
}

export interface HooksCliDeps extends HooksDeps, HooksStatusDeps {
  /** `realpath` dla trybu bundla i `stableNodePath` (testy). */
  realpath?: Realpath;
}

const write = (stream: NodeJS.WriteStream) => (text: string) =>
  new Promise<void>((resolve) => { stream.write(text, () => resolve()); });

/** Wejście/wyjście procesu (`main.ts`). */
export function processHooksIo(): HooksCliIo {
  return {
    stdout: write(process.stdout), stderr: write(process.stderr), env: process.env, cwd: process.cwd(),
    script: process.argv[1] ?? "", execPath: process.execPath,
    loginVar: (name) => loginShellVar(name, { env: process.env }),
  };
}

// ── Wykonanie ─────────────────────────────────────────────────────────────────────────────

const isAbsPath = (p: string) => p.startsWith("/") && !p.includes("\0");

async function isExecutableFile(path: string): Promise<boolean> {
  try {
    if (!(await stat(path)).isFile()) return false;
    await access(path, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/** Ścieżki i port wspólne dla wszystkich podkomend: flagi, a gdy brak — `DockPaths` z env (O-8). */
interface CommonPaths {
  home: string;
  ctx: { cwd: string; home: string };
  claudeSettings: string;
  claudeLocalSettings: string;
  codexHooks: string;
  clientDir: string;
  port: number;
}

function commonPaths(args: HooksArgs, io: HooksCliIo): CommonPaths {
  const home = io.env.HOME || homedir();
  // Domyślne z `DockPaths` liczone leniwie — tylko gdy brakuje flagi: `resolveDockPaths` odrzuca też zbyt długą
  // ścieżkę gniazda `host.sock` (limit sun_path), której `dockd hooks` nie używa.
  let paths: DockPaths | null = null;
  const dock = (): DockPaths => (paths ??= resolveDockPaths({ env: { ...io.env }, home }));
  return {
    home, ctx: { cwd: io.cwd, home },
    claudeSettings: args.claudeSettings ?? dock().claudeSettings,
    claudeLocalSettings: args.claudeLocalSettings ?? dock().claudeLocalSettings,
    codexHooks: args.codexHooks ?? dock().codexHooks,
    clientDir: args.clientDir ?? dock().dir,
    port: args.port ?? dock().port,
  };
}

/** Node `N` i shim `S` launchera (D5-05, §2.1): `--node` (absolutne) > w trybie bundla `execPath` > `nodePath`
 *  z `<dir>/settings.json` > `stableNodePath(execPath)`; `S` = `dock-hook.cjs` obok `dockd.cjs`. */
async function launcherRuntime(args: HooksArgs, io: HooksCliIo, deps: HooksCliDeps, p: CommonPaths) {
  if (args.node !== null && !isAbsPath(args.node)) {
    throw new HooksRefusal("node-missing", `--node musi być ścieżką absolutną do pliku wykonywalnego: ${args.node}`, { path: args.node });
  }
  const realpath = deps.realpath ?? fsRealpath;
  const where = await locateDockd(io.script, realpath);
  const bundle = where.bundleApp !== null;
  const nodePath = bundle ? null : await readNodePathSetting(childPath(absolutePath(p.clientDir, p.ctx), "settings.json"));
  const node = await resolveHookNode({ flag: args.node, nodePath, execPath: io.execPath, bundle, realpath });
  return { where, node, realpath };
}

/** Opcje `runHooks` z argumentów (domyślne z `DockPaths`, O-8) — instalacja z node, shimem i trybem bundla. */
export async function hooksOptions(args: HooksArgs, io: HooksCliIo, deps: HooksCliDeps = {}): Promise<HooksOptions> {
  if (args.command === "status") throw new RangeError("hooksOptions: status → statusOptions");
  const p = commonPaths(args, io);
  const { home } = p;
  const base: HooksOptions = {
    command: args.command, dryRun: args.dryRun, expect: args.expect, codex: args.codex, forceOffline: args.forceOffline,
    claudeSettings: p.claudeSettings, claudeLocalSettings: p.claudeLocalSettings, codexHooks: p.codexHooks,
    clientDir: p.clientDir, port: p.port, cwd: io.cwd, home,
    env: { CLAUDE_CONFIG_DIR: io.env.CLAUDE_CONFIG_DIR }, lang: hooksLang(io.env),
  };
  if (args.command === "uninstall") return { ...base, only: args.only };
  const { where, node, realpath } = await launcherRuntime(args, io, deps, p);
  if (where.bundleApp !== null && !devMode(io.env)) {
    const problem = await appLocationProblem({ app: where.bundleApp, node, home, realpath });
    if (problem) {
      throw new HooksRefusal("app-location", `Przenieś moduleONE do folderu Aplikacje i uruchom ponownie — ${problem}`,
        { path: where.bundleApp });
    }
  }
  return { ...base, node, shim: where.shim };
}

/** Opcje `hooksStatus` (§2.6): te same ścieżki, port i node co instalacja, ale bez sprawdzenia miejsca aplikacji
 *  (`status` działa z każdego miejsca, D5-18); jawne `--node` musi być wykonywalnym plikiem (§2.1, exit 2). */
export async function statusOptions(args: HooksArgs, io: HooksCliIo, deps: HooksCliDeps = {}): Promise<HooksStatusOptions> {
  if (args.command !== "status") throw new RangeError("statusOptions: tylko status");
  const p = commonPaths(args, io);
  const { where, node } = await launcherRuntime(args, io, deps, p);
  if (args.node !== null && !(await isExecutableFile(args.node))) {
    throw new HooksRefusal("node-missing", `node nie istnieje albo nie jest wykonywalny: ${args.node}`, { path: args.node });
  }
  return {
    claudeSettings: p.claudeSettings, claudeLocalSettings: p.claudeLocalSettings, codexHooks: p.codexHooks,
    clientDir: p.clientDir, port: p.port, node, shim: where.shim, codex: args.codex, cwd: io.cwd, home: p.home,
    env: { CLAUDE_CONFIG_DIR: io.env.CLAUDE_CONFIG_DIR }, lang: hooksLang(io.env),
  };
}

/** Wynik `dockd hooks status`: raport (`ok|outdated|not-installed|broken`, exit 0/1) albo błąd przed planem
 *  (użycie, `node-too-old`, `node-missing`, zły `MC_DOCK_PORT`) jako zwykły dokument błędu C6 (exit 2). */
export type HooksStatusCliResult = { status: HooksStatusReport; outcome: null } | { status: null; outcome: HooksOutcome };

/** `dockd hooks status …` bez renderowania; `null`, gdy argv to nie `status` (albo parser odrzuca argv — błąd
 *  użycia renderuje wtedy `runHooksCli`, ten sam dokument co dla `install`/`uninstall`). */
export async function runHooksStatusCli(argv: ReadonlyArray<string>, io: HooksCliIo, deps: HooksCliDeps = {}): Promise<HooksStatusCliResult | null> {
  let args: HooksArgs;
  try { args = parseHooksArgs(argv); } catch { return null; }
  if (args.command !== "status") return null;
  try {
    if (!hasReviverSource()) throw new HooksRefusal("node-too-old", "dockd hooks wymaga Node ≥ 22 (JSON.parse bez context.source)");
    return { status: await hooksStatus(await statusOptions(args, io, deps), deps, classifyHooksError), outcome: null };
  } catch (e) {
    return { status: null, outcome: { command: "status", dryRun: false, report: null, error: classifyHooksError(e) } };
  }
}

/** Wykonanie bez renderowania (testy i `hooksMain`). */
export async function runHooksCli(argv: ReadonlyArray<string>, io: HooksCliIo, deps: HooksCliDeps = {}): Promise<HooksOutcome> {
  let args: HooksArgs | null = null;
  try {
    args = parseHooksArgs(argv);
    if (!hasReviverSource()) throw new HooksRefusal("node-too-old", "dockd hooks wymaga Node ≥ 22 (JSON.parse bez context.source)");
    // `status` ma własny raport (`runHooksStatusCli`; `hooksMain` kieruje tam przed tą funkcją).
    if (args.command === "status") throw new HooksUsageError("dockd hooks status: wykonanie przez runHooksStatusCli");
    const report = await runHooks(await hooksOptions(args, io, deps), deps);
    return { command: args.command, dryRun: args.dryRun, report, error: null };
  } catch (e) {
    const command = args?.command ?? (SUBCOMMANDS.find((c) => argv.includes(c)) ?? null);
    return { command, dryRun: args?.dryRun ?? argv.includes("--dry-run"), report: null, error: classifyHooksError(e) };
  }
}

/** `dockd hooks …`: wynik na stdout/stderr, zwraca kod wyjścia (= `exitCode` w JSON). Tryb JSON rozpoznany
 *  przed parserem, więc także błąd użycia przy `--json` jest dokumentem JSON. */
export async function hooksMain(argv: ReadonlyArray<string>, io: Partial<HooksCliIo> = {}, deps: HooksCliDeps = {}): Promise<number> {
  const full: HooksCliIo = { ...processHooksIo(), ...io };
  // Powłoka logowania tylko z jawnie podanego `io` (main.ts: `processHooksIo()`), nie z domyślnych.
  const d: HooksCliDeps = io.loginVar ? { loginVar: io.loginVar, ...deps } : deps;
  const status = await runHooksStatusCli(argv, full, d);
  if (status?.status) {
    const report = status.status;
    if (argv.includes("--json")) {
      await full.stdout(renderStatusJson(report));
    } else {
      const text = renderStatusText(report);
      if (text.stdout) await full.stdout(text.stdout);
      if (text.stderr) await full.stderr(text.stderr);
    }
    return report.exitCode;
  }
  const outcome = status?.outcome ?? await runHooksCli(argv, full, d);
  if (argv.includes("--json")) {
    await full.stdout(renderJson(outcome));
  } else {
    const text = renderText(outcome);
    if (text.stdout) await full.stdout(text.stdout);
    if (text.stderr) await full.stderr(text.stderr);
  }
  return exitCodeOf(outcome);
}
