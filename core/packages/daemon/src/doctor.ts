/** dockd doctor (krok 9): sondy po stronie DZIAŁAJĄCEGO demona (GET /api/health?probe=1)
 *  i renderer wyniku w CLI. Bez `claude -p` (kosztuje) poza flagą --deep. Krok 10: hooki Claude
 *  Code i Codexa (wpisy, port, zatwierdzenia) oraz launcher (src/hooks-check.ts). Krok 11:
 *  sonda TCC „tcc.terminal" (zgoda Automation demona na sterowanie Terminal.app) — bez --deep tylko
 *  pasywnie (ostatni wynik osascript), z --deep `count windows` (może wywołać prompt systemu).
 *  WP1-D9: linia `voice.wav` — tor WAV z aplikacji (whisper-cli + model, bez ffmpeg; spec D1 v2 §3.5).
 *  WP1-C10 (spec D5 v2 P9, §6.4–§6.5, §8.5d; K0-01, K0-15c, K0-22b):
 *  - linia `launcher`: `<dir>/dock-hook.sh` → `N` (node) i `S` (shim) z bundla, sha256 `S` ==
 *    `BUNDLED_SHIM` = tekst shima Node osadzony w `dockd.cjs` (`mc:dock-hook-shim` przez
 *    `hooks/shim-text.ts`; te same bajty co `dist/dock-hook.cjs`); pole JSON zostaje `shim`;
 *  - linia INFO `stary shim Pythona` (`legacyShimPy`: `<dir>/dock-hook.py` na dysku / wskazywany przez wpis);
 *  - linie `claude.version` i `claude.auth` (spec D1 v2 §8.1): wersja z fasady `src/claude-version.ts`
 *    (migawka jedynej instancji `ClaudeCli` demona; `claude --version` tylko po zmianie binarki, K0-19a/K0-15e) i
 *    `claude auth status` asynchronicznie przez tę samą instancję (pamięć 10 min; `--deep` wymusza).
 *    Bez fasady w `ProbeContext` (tryb embedded, starszy demon) obie linie znikają.
 *  WP1-B4 (spec D5 v2 P12, §8.5d; K0-22c):
 *  - linia `claude.flags`: jedno `claude --help` (async, ≤5 s, env z `LoginEnv.childEnv` fasady) i obecność flag
 *    argv zadań (`CLAUDE_TASK_FLAGS`, K0-18a); wynik pamiętany per binarka i wersja (`--deep` sprawdza od nowa);
 *    brak flagi = warn (jak wersja < MIN), niejednoznaczne wyjście = info; tylko przy znanej binarce;
 *  - linia INFO `profil` (`config`): imię ustawione/nie (imię nigdy nie trafia do raportu, K0-32), język,
 *    `voice.backend`, rutyny — z `deps.profile()` i `store.routinesEnabled` demona.
 *  WP1-A2 (spec D5 v2 §8.5d, K0-22d):
 *  - `bins.claude.source` (`settings` / `default`): klucz `bins.claude` w settings.json (także `null` = jawnie
 *    wyłączone) albo jego brak (wyszukiwanie: 4 ścieżki + PATH z powłoki logowania) — ta sama reguła co
 *    `configBins` w `GET /api/config`;
 *  - linia INFO `nodePath` (`nodePath`): node, którego bez `--node` użyją `dockd install` (plist) i `dockd hooks
 *    install` (launcher) — `resolveHookNode` z `nodePath` z settings.json (odczyt pliku: to sekcja CLI) i node
 *    demona; źródło `settings` / `default`, w bundlu moduleONE.app ustawienie jest pomijane (`bundle: true`). */
import { spawn } from "node:child_process";
import { access, constants, lstat, mkdir, readFile, realpath, stat } from "node:fs/promises";
import { join } from "node:path";
import { parseLauncher } from "./hooks/launcher";
import HOOK_SHIM from "./hooks/shim-text";
import { referencesPath } from "./hooks/status";
import { MIN_CLAUDE } from "./hooks/table";
import {
  checkClaudeHooks, checkCodexEntries, checkCodexHooks, checkHookRuntime, scanHooks, shellSplit, trustFromHooksList,
  type CommandEnv, type HookCheck, type HookFile, type HookRuntimeCheck,
} from "./hooks-check";
import type { ClaudeVersionProbe } from "./claude-version";
import { CLAUDE_EXEC_TIMEOUT_MS, type ClaudeCli } from "./core/claude-cli";
import { filterLoginEnv, pathWithFallback, runBounded, type Env, type LoginEnv, type Runner } from "./core/login-env";
import { DISABLE_ALL_HOOKS } from "./core/judge";
import { VOICE_DEFAULT_FFMPEG, VOICE_DEFAULT_WHISPER, voiceBackendUsesDaemon, voiceDefaultModel } from "./core/commander-voice";
import { readLock } from "./lock";
import { plistPathDirs, run, stableNodePath } from "./launchd";
import { locateDockd, readNodePathSetting, resolveHookNode } from "./node-path";
import type { DockBins, DockProfile, Language, VoiceBackend } from "./settings-store";
import type { HostSummary } from "./hosts";
import type { ClaudeFeed } from "./dock-core";
import type { DockPaths } from "./paths";
import { errorClass } from "./logger";
import type { TccState, TerminalAppLike } from "./terminal-app";
/** Shim hooków Node wbudowany w bundel demona (`mc:dock-hook-shim`, te same bajty co `dist/dock-hook.cjs`
 *  obok `dockd.cjs`) — wzorzec sumy `S` w sondzie launchera (spec D5 v2 §6.4, K0-15c). */
export const BUNDLED_SHIM: string = HOOK_SHIM;

/** Górny limit czekania doctora na sondy Claude Code (wyszukiwanie + `--version` z fasady i `auth status`:
 *  powłoka logowania ≤3 s + proces ≤5 s); po nim linie pokazują stan „w toku”. `dockd doctor` czeka 10 s. */
export const CLAUDE_PROBE_WAIT_MS = 8000;

/** source "default" = brak w settings.json, sondowana ścieżka, której użyje runtime; "settings" = wpis w settings.json
 *  (WP1-A2: zawsze przy `claude`, przy pozostałych binarkach tylko "default", jak dotąd). */
export interface BinProbe { path: string | null; ok: boolean; disabled?: boolean; source?: "settings" | "default" }
/** Głos demona (spec D1 v2 §3.5): `wav` = tor WAV z aplikacji (whisper-cli + model, bez ffmpeg),
 *  `page` = tor strony (ffmpeg + whisper-cli + model). `backend`/`language` = null, gdy demon nie
 *  podał profilu (ProbeContext.profile). */
export interface VoiceProbe {
  wav: boolean;
  page: boolean;
  model: { path: string; ok: boolean };
  backend: VoiceBackend | null;
  language: Language | null;
}
/** Stary shim Pythona `<dir>/dock-hook.py` (spec D5 v2 §6.5, §8.5d): nieużywany po `dockd hooks install`,
 *  zostaje na dysku do odinstalowania; `referenced` = któryś nasz wpis Claude/Codexa nadal go wskazuje. */
export interface LegacyShimProbe { path: string; present: boolean; referenced: boolean }

/** Claude Code z fasady `ClaudeVersionProbe` (spec D1 v2 §8.1, K0-22b). `state`: `found` — binarka znana;
 *  `missing` — brak albo `bins.claude = null`; `pending` — pierwsze wyszukiwanie jeszcze trwa. `loggedIn` z
 *  `claude auth status` (`null` = nie sprawdzono albo odpowiedź niejednoznaczna, H-D1-22). Bez ścieżki
 *  (ta jest w `bins.claude`). */
export interface ClaudeCodeProbe {
  state: "found" | "missing" | "pending";
  version: string | null;
  minOk: boolean | null;
  min: string;
  loggedIn: boolean | null;
}

/** Fasada wersji Claude Code demona (`deps.claudeVersion`, `src/claude-version.ts`) nad jedyną instancją
 *  `ClaudeCli` (K0-19a): `cli.version()` (wyszukiwanie z pamięcią 30 s jak przy `POST /api/tasks`; wersja
 *  pamiętana per binarka, więc `claude --version` tylko po zmianie binarki; sonda startowa w locie nie jest
 *  dublowana), `info()` (migawka `{path, version, minOk}` jak w `/api/health.claude`), `cli.authStatus()`
 *  (`claude auth status`, pamięć 10 min). */
export type ClaudeVersionSource = Pick<ClaudeVersionProbe, "info"> & {
  /** `loginEnv` (WP1-B4): env procesu `claude --help` jak dla `--version`; brak = lista K0-03a z env demona. */
  readonly cli: Pick<ClaudeCli, "version" | "authStatus"> & { readonly loginEnv?: Pick<LoginEnv, "childEnv"> };
};

/** Flagi argv zadań `claude -p` (K0-18a), których obecność doctor sprawdza w `claude --help` (K0-22c). */
export const CLAUDE_TASK_FLAGS = ["--session-id", "--input-format", "--permission-prompt-tool", "--name", "--append-system-prompt"] as const;
/** Górna granica wyjścia `claude --help` (dziś ~10 KB). */
const CLAUDE_HELP_MAX_BYTES = 256 * 1024;

/** Flagi zadań w `claude --help` (K0-22c). `missing` = flagi, których pomoc nie wymienia; `null` = nie da się
 *  ustalić (limit 5 s, błąd uruchomienia, kod ≠ 0, wyjście bez `--help`). */
export interface ClaudeFlagsProbe { required: string[]; missing: string[] | null }

/** Profil demona w raporcie (spec D5 v2 §8.5d): imię tylko jako `set`/`unset` (K0-32). `routinesEnabled` = `null`,
 *  gdy demon nie podał (`ProbeContext.routinesEnabled`). */
export interface ProfileProbe { ownerName: "set" | "unset"; language: Language; voiceBackend: VoiceBackend; routinesEnabled: boolean | null }

/** Node dla `dockd install` i launchera hooków bez `--node` (spec D5 v2 §8.5d): `path` = `resolveHookNode`,
 *  `source` = `settings` (klucz `nodePath`) albo `default` (node demona po `stableNodePath`; w bundlu node
 *  aplikacji). `bundle` = demon działa z `…/X.app/Contents/Resources/daemon/` (moduleONE podaje własny `--node`,
 *  `nodePath` pomijany). */
export interface NodePathProbe { path: string; source: "settings" | "default"; bundle: boolean }

export interface DaemonProbe {
  bins: Record<"claude" | "codex" | "whisper" | "ffmpeg", BinProbe>;
  claudeAgents: { ok: boolean; disabled?: boolean; lastSuccessAgeMs: number | null; check?: { ok: boolean; error?: string } };
  lock: { ok: boolean; pid: number | null };
  socket: { ok: boolean; isSocket: boolean; mode: string | null };
  hosts: { count: number; list: HostSummary[] };
  port: { listening: boolean; port: number };
  deep?: { ok: boolean; ms: number; error?: string };
  tcc: { terminal: TccState };
  hooksClaude: HookCheck;
  hooksCodex: HookCheck;
  /** Launcher `<dir>/dock-hook.sh` i shim z bundla (`checkHookRuntime`; nazwa pola z kroku 10, linia `launcher`).
   *  JSON starszego demona ma tu sondę kopii `dock-hook.py` bez `node`/`shim` (renderer bierze tylko poziom i opis). */
  shim: HookCheck & Partial<Omit<HookRuntimeCheck, keyof HookCheck>>;
  /** Opcjonalne: JSON starszego demona go nie ma (renderer pomija linię). */
  legacyShimPy?: LegacyShimProbe;
  /** Opcjonalne: tylko gdy demon podał fasadę wersji (`ProbeContext.claudeVersion`). */
  claude?: ClaudeCodeProbe;
  /** Opcjonalne: JSON starszego demona go nie ma (renderer pomija linię). */
  voice?: VoiceProbe;
  /** Opcjonalne (WP1-B4): flagi zadań w `claude --help`; tylko przy fasadzie i znanej binarce. */
  claudeFlags?: ClaudeFlagsProbe;
  /** Opcjonalne (WP1-B4): profil bez imienia; tylko gdy demon podał `ProbeContext.profile`. */
  config?: ProfileProbe;
  /** Opcjonalne (WP1-A2): JSON starszego demona go nie ma (renderer pomija linię). */
  nodePath?: NodePathProbe;
}

export interface ProbeContext {
  paths: DockPaths;
  bins: DockBins;
  /** Rozwiązana ścieżka claude (null = brak albo wyłączone). */
  claudeBin: string | null;
  feed: Pick<ClaudeFeed, "ok" | "lastSuccessAt"> | null;
  instanceId: string;
  hosts: () => HostSummary[];
  listening: () => boolean;
  now?: () => number;
  /** Wykonanie procesu (testy); domyślnie launchd.run. */
  run?: typeof run;
  /** Terminal.app demona (sonda TCC); null/brak = not-checked. */
  terminalApp?: Pick<TerminalAppLike, "lastTcc" | "probeTcc"> | null;
  /** `codex app-server` → hooks/list (--deep); testy podmieniają. null = nieudane. */
  codexHooksList?: (bin: string, codexDir: string, cwd: string) => Promise<unknown | null>;
  /** Profil z `deps.profile()` (K0-14): `voice.backend` i `language` do linii głosu, `ownerName` (tylko
   *  obecność) do linii `profil`. Brak = nieznane (bez linii `profil`). */
  profile?: Pick<DockProfile, "language" | "voice"> & Partial<Pick<DockProfile, "ownerName">>;
  /** `routines.enabled` z settings.json (`store.routinesEnabled`) do linii `profil`. */
  routinesEnabled?: boolean;
  /** Model whispera; domyślnie ta sama ścieżka co CommanderVoice (`voiceDefaultModel(paths.home)`). */
  whisperModel?: string;
  /** Wersja i logowanie Claude Code (`deps.claudeVersion` demona; spec D1 v2 §8.1). Brak = bez linii `claude.*`. */
  claudeVersion?: ClaudeVersionSource | null;
  /** Limit czekania na sondy Claude Code (testy); domyślnie `CLAUDE_PROBE_WAIT_MS`. */
  claudeWaitMs?: number;
  /** Wykonanie `claude --help` (atrapa w testach); domyślnie `runBounded` (async, grupa procesów, limity). */
  claudeRun?: Runner;
  /** `nodePath` z settings.json (`undefined` = odczyt pliku `paths.settings`, `null` = brak klucza). */
  nodePath?: string | null;
  /** Node demona; domyślnie `process.execPath`. */
  execPath?: string;
  /** Uruchomiony `dockd.cjs` (tryb bundla); domyślnie `process.argv[1]`. */
  script?: string;
}

/** argv sondy `doctor --deep`: jak sędzia — bez hooków, bez ustawień projektu/użytkownika, bez
 *  serwerów MCP użytkownika, bez narzędzi. Uruchamiana w neutralnym paths.judgeCwd. */
export function deepProbeArgs(): string[] {
  return [
    "-p", "Odpowiedz jednym słowem: OK", "--setting-sources", "local", "--settings", DISABLE_ALL_HOOKS,
    "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
    "--tools", "", "--no-session-persistence", "--model", "haiku",
  ];
}

/** Ścieżki domyślne runtime przy braku bins.* w settings.json: ffmpeg/whisper jak CommanderVoice,
 *  codex pierwszy wykonywalny z PATH plista. */
async function defaultBin(name: "codex" | "whisper" | "ffmpeg", home: string): Promise<string | null> {
  if (name === "ffmpeg") return VOICE_DEFAULT_FFMPEG;
  if (name === "whisper") return VOICE_DEFAULT_WHISPER;
  for (const dir of plistPathDirs(home)) {
    const p = join(dir, "codex");
    try { await access(p, constants.X_OK); if ((await stat(p)).isFile()) return p; } catch {}
  }
  return null;
}

async function binOrDefault(name: "codex" | "whisper" | "ffmpeg", configured: string | null | undefined, home: string): Promise<BinProbe> {
  // Runtime (CommanderVoice) bierze ścieżkę domyślną także przy null — sonda robi to samo.
  if (configured) return binProbe(configured);
  const p = await defaultBin(name, home);
  return { ...(await binProbe(p)), path: p, source: "default" };
}

async function readableFile(path: string): Promise<boolean> {
  try { await access(path, constants.R_OK); return (await stat(path)).isFile(); } catch { return false; }
}

/** Tor WAV (spec D1 v2 §3.5): te same pliki co CommanderVoice.availableWav() — whisper z `bins`
 *  albo domyślny, model pod stałą ścieżką w HOME; ffmpeg tylko dla toru strony. */
async function probeVoice(c: ProbeContext, bins: DaemonProbe["bins"]): Promise<VoiceProbe> {
  const path = c.whisperModel ?? voiceDefaultModel(c.paths.home);
  const model = { path, ok: await readableFile(path) };
  return {
    wav: bins.whisper.ok && model.ok, page: bins.ffmpeg.ok && bins.whisper.ok && model.ok, model,
    backend: c.profile?.voice.backend ?? null, language: c.profile?.language ?? null,
  };
}

async function binProbe(path: string | null | undefined): Promise<BinProbe> {
  if (path === null) return { path: null, ok: false, disabled: true };
  if (!path) return { path: null, ok: false };
  try {
    await access(path, constants.X_OK);
    return { path, ok: (await stat(path)).isFile() };
  } catch { return { path, ok: false }; }
}

/** `p` albo `fallback` po `ms` (timer bez trzymania procesu). Nie rzuca, gdy `p` się odrzuci (→ `fallback`). */
function within<T>(p: Promise<T>, ms: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve) => {
    const timer = setTimeout(() => resolve(fallback), ms);
    timer.unref?.();
    p.then((v) => { clearTimeout(timer); resolve(v); }, () => { clearTimeout(timer); resolve(fallback); });
  });
}

/** Wersja z migawki fasady (po `cli.version()`: aktualne wyszukiwanie, bez nowego `claude --version` dla
 *  znanej binarki) i `claude auth status` przez tę samą instancję `ClaudeCli` (asynchronicznie, ≤5 s;
 *  `deep` = bez pamięci 10 min). Wspólny limit `waitMs`. Nie rzuca. */
export async function probeClaudeCode(src: ClaudeVersionSource, deep: boolean, waitMs = CLAUDE_PROBE_WAIT_MS): Promise<ClaudeCodeProbe> {
  return (await probeClaude(src, deep, waitMs, null, "")).claude;
}

/** `probeClaudeCode` + (gdy `helpRun`) flagi zadań w `claude --help` równolegle z `auth status`, w tym samym
 *  limicie `waitMs`. Flagi tylko przy znanej binarce. Nie rzuca. */
async function probeClaude(src: ClaudeVersionSource, deep: boolean, waitMs: number, helpRun: Runner | null, home: string):
  Promise<{ claude: ClaudeCodeProbe; flags: ClaudeFlagsProbe | null }> {
  const started = Date.now();
  await within(src.cli.version(), waitMs, null);
  const info = src.info();
  if (info === null) return { claude: { state: "pending", version: null, minOk: null, min: MIN_CLAUDE, loggedIn: null }, flags: null };
  if (info.path === null) return { claude: { state: "missing", version: null, minOk: null, min: MIN_CLAUDE, loggedIn: null }, flags: null };
  const left = Math.max(0, waitMs - (Date.now() - started));
  const unknown: ClaudeFlagsProbe = { required: [...CLAUDE_TASK_FLAGS], missing: null };
  const [loggedIn, flags] = await Promise.all([
    within(src.cli.authStatus(deep ? { force: true } : {}), left, null),
    helpRun ? within(claudeFlags(src, info.path, info.version, deep, helpRun, home), left, unknown) : Promise.resolve(null),
  ]);
  return { claude: { state: "found", version: info.version, minOk: info.minOk, min: MIN_CLAUDE, loggedIn }, flags };
}

/** Flagi `CLAUDE_TASK_FLAGS`, których tekst `claude --help` nie wymienia (`--name` nie pasuje do `--name-x`);
 *  `null`, gdy tekst nie wygląda na pomoc (brak `--help`). */
export function missingClaudeFlags(help: string): string[] | null {
  // Flagi to stałe z liter i myślników — bez ucieczek w wyrażeniu.
  const listed = (flag: string) => new RegExp(`(?:^|[\\s,])${flag}(?![\\w-])`, "m").test(help);
  if (!listed("--help")) return null;
  return CLAUDE_TASK_FLAGS.filter((f) => !listed(f));
}

/** Pamięć wyniku `claude --help` per fasada demona (`src.cli`), binarka i wersja: Stan aplikacji odpytuje
 *  `?probe=1` przy każdym „Odśwież”, a pomoc zmienia się tylko z wersją. Wynik nieznany nie jest pamiętany. */
const helpMemo = new WeakMap<object, { path: string; version: string | null; missing: Promise<string[] | null> }>();

async function claudeFlags(src: ClaudeVersionSource, path: string, version: string | null, deep: boolean, run: Runner, home: string): Promise<ClaudeFlagsProbe> {
  const key = src.cli as object;
  let memo = helpMemo.get(key);
  if (deep || !memo || memo.path !== path || memo.version !== version) {
    const missing = (async () => {
      let env: Env;
      try { env = src.cli.loginEnv ? await src.cli.loginEnv.childEnv(path) : fallbackChildEnv(path); }
      catch { env = fallbackChildEnv(path); }
      const r = await run(path, ["--help"], { timeoutMs: CLAUDE_EXEC_TIMEOUT_MS, env, ...(home ? { cwd: home } : {}), maxBytes: CLAUDE_HELP_MAX_BYTES });
      if (r.timedOut || r.error || r.truncated || r.code !== 0) return null;
      return missingClaudeFlags(r.stdout.toString("utf8"));
    })().catch(() => null);
    const entry = { path, version, missing };
    helpMemo.set(key, entry);
    // Nieznany wynik (limit, błąd) nie zostaje w pamięci: następny doctor spróbuje ponownie.
    void missing.then((m) => { if (m === null && helpMemo.get(key) === entry) helpMemo.delete(key); });
    memo = entry;
  }
  const missing = await memo.missing;
  return { required: [...CLAUDE_TASK_FLAGS], missing: missing ? [...missing] : null };
}

/** Env `claude --help` bez `LoginEnv` fasady: lista K0-03a z env demona, PATH z zapasami (D1-21). */
function fallbackChildEnv(bin: string): Env {
  const env = filterLoginEnv(process.env);
  env.PATH = pathWithFallback(null, process.env.PATH ?? null, bin);
  return env;
}

/** Node `dockd install`/launchera bez `--node` (spec D5 v2 §8.5d): ta sama `resolveHookNode` co CLI. Nie rzuca. */
async function nodePathProbe(c: ProbeContext): Promise<NodePathProbe> {
  const execPath = c.execPath ?? process.execPath;
  const bundle = (await locateDockd(c.script ?? process.argv[1] ?? "")).bundleApp !== null;
  const configured = c.nodePath !== undefined ? c.nodePath : await readNodePathSetting(c.paths.settings);
  const path = await resolveHookNode({ nodePath: configured, execPath, bundle }).catch(() => execPath);
  return { path, source: !bundle && typeof configured === "string" && configured.startsWith("/") ? "settings" : "default", bundle };
}

/** Profil bez imienia (spec D5 v2 §8.5d, K0-32). */
function profileProbe(c: ProbeContext): ProfileProbe | null {
  const p = c.profile;
  if (!p) return null;
  return {
    ownerName: typeof p.ownerName === "string" && p.ownerName.trim() ? "set" : "unset",
    language: p.language, voiceBackend: p.voice.backend, routinesEnabled: typeof c.routinesEnabled === "boolean" ? c.routinesEnabled : null,
  };
}

export async function probeDaemon(c: ProbeContext, deep: boolean): Promise<DaemonProbe> {
  const now = (c.now ?? Date.now)();
  // Claude Code równolegle z resztą sond (≤ CLAUDE_PROBE_WAIT_MS), żeby nie wydłużać doctora ponad limit CLI.
  const claudeCode = c.claudeVersion
    ? probeClaude(c.claudeVersion, deep, c.claudeWaitMs ?? CLAUDE_PROBE_WAIT_MS, c.claudeRun ?? runBounded, c.paths.home) : null;
  // `source` jak `configBins` (`GET /api/config`): klucz `bins.claude` w pliku (także `null`) = settings, brak = default.
  // `claudeBin === null` bez `bins.claude: null` = nie znaleziono (nie „wyłączony w settings.json”).
  const bins = {
    claude: { ...(c.bins.claude === null ? { path: null, ok: false, disabled: true } : await binProbe(c.claudeBin ?? undefined)),
      source: c.bins.claude !== undefined ? "settings" as const : "default" as const },
    codex: await binOrDefault("codex", c.bins.codex, c.paths.home),
    whisper: await binOrDefault("whisper", c.bins.whisper, c.paths.home),
    ffmpeg: await binOrDefault("ffmpeg", c.bins.ffmpeg, c.paths.home),
  };
  const feedOk = !!c.feed?.ok;
  const claudeAgents: DaemonProbe["claudeAgents"] = {
    ok: feedOk, lastSuccessAgeMs: c.feed?.lastSuccessAt ? now - c.feed.lastSuccessAt : null,
    ...(c.claudeBin ? {} : { disabled: true }),
  };
  if (!feedOk && c.claudeBin) {
    const r = await (c.run ?? run)(c.claudeBin, ["agents", "--json"], 5000);
    let ok = r.code === 0;
    if (ok) { try { ok = Array.isArray(JSON.parse(r.stdout)); } catch { ok = false; } }
    claudeAgents.check = ok ? { ok } : { ok, error: r.code === 0 ? "bad-output" : `exit-${r.code}` };
  }
  const lockInfo = await readLock(c.paths.lock);
  let socket: DaemonProbe["socket"] = { ok: false, isSocket: false, mode: null };
  try {
    const st = await lstat(c.paths.socket);
    const mode = (st.mode & 0o777).toString(8).padStart(4, "0");
    socket = { ok: st.isSocket() && (st.mode & 0o077) === 0, isSocket: st.isSocket(), mode };
  } catch {}
  const list = c.hosts();
  const out: DaemonProbe = {
    bins, claudeAgents,
    lock: { ok: !!lockInfo && lockInfo.pid === process.pid && lockInfo.instanceId === c.instanceId, pid: lockInfo?.pid ?? null },
    socket,
    hosts: { count: list.length, list },
    port: { listening: c.listening(), port: c.paths.port },
    tcc: { terminal: c.terminalApp ? (deep ? await c.terminalApp.probeTcc().catch(() => "error" as const) : c.terminalApp.lastTcc) : "not-checked" },
    ...(await probeHooks(c, bins.codex, deep)),
    voice: await probeVoice(c, bins),
  };
  if (claudeCode) {
    const cc = await claudeCode;
    out.claude = cc.claude;
    if (cc.flags) out.claudeFlags = cc.flags;
  }
  const config = profileProbe(c);
  if (config) out.config = config;
  out.nodePath = await nodePathProbe(c);
  if (deep) {
    if (!c.claudeBin) out.deep = { ok: false, ms: 0, error: "no-claude" };
    else {
      const t0 = Date.now();
      await mkdir(c.paths.judgeCwd, { recursive: true, mode: 0o700 }).catch(() => undefined);
      const r = await (c.run ?? run)(c.claudeBin, deepProbeArgs(), 60_000, { cwd: c.paths.judgeCwd })
        .catch((e) => ({ code: -1, stdout: "", stderr: errorClass(e) }));
      out.deep = r.code === 0 ? { ok: true, ms: Date.now() - t0 } : { ok: false, ms: Date.now() - t0, error: `exit-${r.code}` };
    }
  }
  return out;
}

/** Tekst pliku: null = brak (ENOENT), error = inny błąd odczytu (klasa). */
async function readText(path: string): Promise<{ text: string | null; error?: string }> {
  try { return { text: await readFile(path, "utf8") }; }
  catch (e) { return errorClass(e) === "ENOENT" ? { text: null } : { text: null, error: errorClass(e) }; }
}

async function readBytes(path: string): Promise<Buffer | null> {
  try { return await readFile(path); } catch { return null; }
}

/** Sondy hooków (krok 10): pliki ustawień Claude Code, hooks.json + config.toml Codexa, launcher z shimem
 *  z bundla (WP1-C10) i stary shim Pythona. */
async function probeHooks(c: ProbeContext, codex: BinProbe, deep: boolean): Promise<Pick<DaemonProbe, "hooksClaude" | "hooksCodex" | "shim" | "legacyShimPy">> {
  const p = c.paths;
  const claudeFiles: HookFile[] = [];
  for (const path of [p.claudeSettings, p.claudeLocalSettings]) claudeFiles.push({ path, ...(await readText(path)) });
  const hooksFile: HookFile = { path: p.codexHooks, ...(await readText(p.codexHooks)) };
  const config = await readText(p.codexConfig);
  const hooksRealPath = await realpath(p.codexHooks).catch(() => null);
  const mtime = async (path: string) => { try { return (await stat(path)).mtimeMs; } catch { return null; } };
  // Polecenie shima: interpreter wykonywalny (`/bin/sh`; w starej instalacji python) i ścieżka launchera
  // tam, gdzie sprawdza go linia `launcher`. Interpretery z poleceń i `N` z launchera sprawdzane z góry
  // (asynchronicznie) — parsery w hooks-check są czyste.
  const executables = new Set<string>();
  const parsedFiles: unknown[] = [];
  for (const f of [...claudeFiles, hooksFile]) {
    let data: unknown = null;
    try { data = f.text ? JSON.parse(f.text) : null; } catch { continue; }
    parsedFiles.push(data);
    for (const h of scanHooks(data).ours) {
      const argv = h.route === "command" ? shellSplit(String(h.raw?.command ?? "")) : null;
      if (argv && argv.length > 1) executables.add(argv[1]);
    }
  }
  const launcherText = (await readText(p.hookLauncher)).text;
  const launcherPaths = launcherText === null ? null : parseLauncher(launcherText);
  if (launcherPaths) executables.add(launcherPaths.node);
  const runnable = new Set<string>();
  for (const bin of executables) if ((await binProbe(bin)).ok) runnable.add(bin);
  const env: CommandEnv = { shim: p.hookLauncher, isExecutable: (bin) => runnable.has(bin) };
  let deepTrust: Map<string, string> | null = null;
  if (deep && codex.ok && codex.path && checkCodexEntries(hooksFile, p.port, true).ours.length) {
    const result = await (c.codexHooksList ?? codexHooksList)(codex.path, p.codexDir, p.home).catch(() => null);
    deepTrust = result ? trustFromHooksList(result) : null;
  }
  return {
    hooksClaude: checkClaudeHooks(claudeFiles, p.port, env),
    hooksCodex: checkCodexHooks({
      hooks: hooksFile, hooksRealPath, port: p.port, codexInstalled: codex.ok,
      configText: config.text, ...(config.error ? { configError: config.error } : {}), deepTrust,
      hooksMtimeMs: await mtime(p.codexHooks), configMtimeMs: await mtime(p.codexConfig), env,
    }),
    shim: checkHookRuntime({
      launcherPath: p.hookLauncher, launcherText, bundled: BUNDLED_SHIM, isExecutable: (bin) => runnable.has(bin),
      shimBytes: launcherPaths ? await readBytes(launcherPaths.shim) : null,
    }),
    legacyShimPy: {
      path: p.legacyShimPy,
      present: await lstat(p.legacyShimPy).then(() => true, () => false),
      referenced: parsedFiles.some((d) => d !== null && referencesPath(d, p.legacyShimPy)),
    },
  };
}

/** `codex app-server` (JSON-RPC na stdio): initialize → hooks/list {cwds:[cwd]} → wynik albo null.
 *  Nie odpytuje modelu. CODEX_HOME = codexDir (ten sam config, który czyta Codex). Limit 10 s. */
export function codexHooksList(bin: string, codexDir: string, cwd: string, timeoutMs = 10_000): Promise<unknown | null> {
  return new Promise((resolve) => {
    let done = false;
    let buf = "";
    const child = spawn(bin, ["app-server"], { cwd, env: { ...process.env, CODEX_HOME: codexDir }, stdio: ["pipe", "pipe", "ignore"] });
    const finish = (value: unknown | null) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      child.kill();
      resolve(value);
    };
    const timer = setTimeout(() => finish(null), timeoutMs);
    const send = (o: object) => { try { child.stdin.write(JSON.stringify(o) + "\n"); } catch { finish(null); } };
    child.on("error", () => finish(null));
    child.on("exit", () => finish(null));
    child.stdin.on("error", () => finish(null));
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      buf += chunk;
      if (buf.length > 4 * 1024 * 1024) return finish(null);
      let nl: number;
      while ((nl = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, nl);
        buf = buf.slice(nl + 1);
        let msg: any;
        try { msg = JSON.parse(line); } catch { continue; }
        if (msg?.id === 1) {
          send({ jsonrpc: "2.0", method: "initialized" });
          send({ jsonrpc: "2.0", id: 2, method: "hooks/list", params: { cwds: [cwd] } });
        } else if (msg?.id === 2) finish(msg.result ?? null);
      }
    });
    send({ jsonrpc: "2.0", id: 1, method: "initialize", params: { clientInfo: { name: "dockd-doctor", version: "0" } } });
  });
}

// ── Renderer CLI ──────────────────────────────────────────────────────────────

export type Level = "ok" | "warn" | "fail" | "info";
export interface DoctorLine { level: Level; label: string; detail: string }

export function doctorLines(probe: DaemonProbe): DoctorLine[] {
  const lines: DoctorLine[] = [];
  const bin = (name: keyof DaemonProbe["bins"], required: boolean) => {
    const b = probe.bins[name];
    // `claude` bez klucza w settings.json jest wyszukiwany (K0-19a), więc bez rady `dockd install` — w moduleONE
    // to normalny stan (aplikacja nie uruchamia `dockd install`).
    const fromDefault = b.source !== "default" ? "" : name === "claude"
      ? " (wyszukana — brak bins.claude w settings.json)" : " (domyślna — brak w settings.json, uruchom dockd install)";
    lines.push({
      level: b.ok ? "ok" : required ? "fail" : "warn",
      label: `bin ${name}`,
      detail: (b.ok ? b.path! : b.disabled ? "wyłączony w settings.json" : b.path ? `${b.path} (brak albo niewykonywalny)` : "nie znaleziono")
        + fromDefault,
    });
  };
  bin("claude", true);
  bin("codex", false);
  bin("whisper", false);
  bin("ffmpeg", false);
  if (probe.voice) lines.push(voiceLine(probe.voice, probe.bins.whisper));
  if (probe.claude) lines.push(...claudeLines(probe.claude, probe.bins.claude));
  if (probe.claude?.state === "found" && probe.claudeFlags) lines.push(flagsLine(probe.claudeFlags));
  const ca = probe.claudeAgents;
  lines.push({
    level: ca.ok ? "ok" : "fail", label: "claude agents --json",
    detail: ca.ok ? `odpowiada (ostatni sukces ${Math.round((ca.lastSuccessAgeMs ?? 0) / 1000)} s temu)`
      : ca.disabled ? "wyłączone (brak claude)" : ca.check ? (ca.check.ok ? "odpowiada na żądanie, feed jeszcze nie" : `błąd: ${ca.check.error}`) : "feed nie działa",
  });
  lines.push({ level: probe.lock.ok ? "ok" : "fail", label: "lock", detail: probe.lock.ok ? `pid ${probe.lock.pid}` : `obcy albo brak (pid ${probe.lock.pid ?? "-"})` });
  lines.push({ level: probe.socket.ok ? "ok" : "fail", label: "host.sock", detail: probe.socket.isSocket ? `tryb ${probe.socket.mode}` : "brak gniazda" });
  lines.push({ level: probe.hosts.count ? "ok" : "warn", label: "hosty terminali", detail: probe.hosts.count
    ? probe.hosts.list.map((h) => `${h.app} pid ${h.pid} (${h.terminals} term.)`).join(", ") : "żaden host nie jest podłączony" });
  lines.push({ level: probe.port.listening ? "ok" : "fail", label: "port", detail: `${probe.port.port} ${probe.port.listening ? "nasłuchuje" : "nie nasłuchuje (backoff)"}` });
  if (probe.deep) lines.push({ level: probe.deep.ok ? "ok" : "fail", label: "claude -p (deep)", detail: probe.deep.ok ? `${probe.deep.ms} ms` : probe.deep.error ?? "błąd" });
  lines.push({ level: probe.hooksClaude.level, label: "hooks.claude", detail: probe.hooksClaude.detail });
  lines.push({ level: probe.hooksCodex.level, label: "hooks.codex", detail: probe.hooksCodex.detail });
  lines.push({ level: probe.shim.level, label: "launcher", detail: probe.shim.detail });
  const legacy = probe.legacyShimPy;
  if (legacy && (legacy.present || legacy.referenced)) {
    lines.push({ level: "info", label: "stary shim Pythona", detail: legacy.referenced
      ? `${legacy.path}${legacy.present ? "" : " (brak pliku)"} — wskazywany przez hooki; dockd hooks install przełączy je na node`
      : `${legacy.path} — nieużywany (zostaje na dysku do odinstalowania)` });
  }
  if (probe.nodePath) lines.push(nodePathLine(probe.nodePath));
  const tcc = probe.tcc?.terminal ?? "not-checked";
  const TCC_DETAIL: Record<TccState, string> = {
    "not-checked": "nie sprawdzano (dockd doctor --deep sprawdza; może pokazać prompt systemu)",
    "not-running": "Terminal nie działa — nie sprawdzono",
    ok: "zgoda na sterowanie Terminal.app",
    denied: "brak zgody (-1743): Ustawienia systemowe → Prywatność i ochrona → Automatyzacja → node → Terminal",
    error: "błąd osascript",
  };
  lines.push({ level: tcc === "ok" ? "ok" : tcc === "denied" ? "warn" : "info", label: "tcc.terminal", detail: TCC_DETAIL[tcc] ?? String(tcc) });
  if (probe.config) lines.push(profileLine(probe.config));
  return lines;
}

/** Linia `claude.flags` (K0-22c): brak flagi zadań w `claude --help` = warn (jak wersja < MIN: zadania z
 *  tablicy mogą nie ruszyć), niejednoznaczne = info. */
function flagsLine(f: ClaudeFlagsProbe): DoctorLine {
  const label = "claude.flags";
  if (f.missing === null) return { level: "info", label, detail: "nie da się ustalić (claude --help bez odpowiedzi w 5 s albo nieznane wyjście)" };
  if (f.missing.length) {
    return { level: "warn", label, detail: `claude --help nie wymienia: ${f.missing.join(", ")} — zadania z tablicy mogą nie ruszyć; zaktualizuj Claude Code (claude update)` };
  }
  return { level: "ok", label, detail: `flagi zadań w claude --help: ${f.required.join(" ")}` };
}

/** Linia INFO `nodePath` (spec D5 v2 §8.5d): node dla `dockd install` i launchera hooków bez `--node`. */
function nodePathLine(n: NodePathProbe): DoctorLine {
  const source = n.bundle ? "node aplikacji moduleONE; nodePath z settings.json pomijany"
    : n.source === "settings" ? "nodePath z settings.json" : "domyślna: node demona — dockd config set nodePath=… zmienia";
  return { level: "info", label: "nodePath", detail: `${n.path} (${source}) — node dla dockd install i dockd hooks install bez --node` };
}

/** Linia INFO `profil` (spec D5 v2 §8.5d): bez imienia (K0-32). */
function profileLine(p: ProfileProbe): DoctorLine {
  const routines = p.routinesEnabled === null ? "nieznane" : p.routinesEnabled ? "włączone" : "wyłączone";
  return { level: "info", label: "profil", detail: `imię właściciela: ${p.ownerName === "set" ? "ustawione" : "brak"}; język: ${p.language}; voice.backend: ${p.voiceBackend}; rutyny: ${routines}` };
}

/** Linie `claude.version` i `claude.auth` (spec D1 v2 §8.1; teksty jak D1 §12). Wersja poniżej `MIN_CLAUDE`
 *  i wersja nieznana to `warn` (hooki sprawdzone od `min`); niezalogowany to `fail` (zadania i rutyny nie
 *  ruszą: 503 `not-logged-in`); niejednoznaczne `auth status` to `info`. Brak binarki: linię `bin claude`
 *  uzupełnia tylko rozjazd (feed widzi binarkę, wyszukiwanie zadań nie). */
function claudeLines(cc: ClaudeCodeProbe, bin: BinProbe): DoctorLine[] {
  if (cc.state === "pending") return [{ level: "info", label: "claude.version", detail: "wyszukiwanie binarki jeszcze trwa — sprawdź ponownie za chwilę" }];
  if (cc.state === "missing") {
    return bin.ok
      ? [{ level: "warn", label: "claude.version", detail: "zadania nie znalazły binarki claude, którą widzi feed — uruchom ponownie tablicę" }]
      : [];
  }
  const version: DoctorLine = cc.version === null
    ? { level: "warn", label: "claude.version", detail: "wersja nieznana (claude --version bez odpowiedzi w 5 s albo nieznane wyjście)" }
    : cc.minOk === false
      ? { level: "warn", label: "claude.version", detail: `${cc.version} < ${cc.min} — zaktualizuj Claude Code (claude update)` }
      : { level: "ok", label: "claude.version", detail: `${cc.version} (≥ ${cc.min})` };
  const auth: DoctorLine = cc.loggedIn === true
    ? { level: "ok", label: "claude.auth", detail: "zalogowany (claude auth status)" }
    : cc.loggedIn === false
      ? { level: "fail", label: "claude.auth", detail: "Claude Code nie jest zalogowany. Otwórz Terminal, wpisz claude i /login." }
      : { level: "info", label: "claude.auth", detail: "nie da się ustalić (claude auth status bez jednoznacznej odpowiedzi albo w toku)" };
  return [version, auth];
}

/** Linia `voice.wav`: tor WAV z aplikacji (whisper bez ffmpeg). Whisper jest opcją zaawansowaną
 *  (K0-22), więc brak to `info`; `warn`, gdy whisper wybrano jawnie albo jest bez modelu. */
function voiceLine(v: VoiceProbe, whisper: BinProbe): DoctorLine {
  const label = "voice.wav";
  const page = `; tor strony (ffmpeg): ${v.page ? "tak" : "nie"}`;
  if (v.backend && !voiceBackendUsesDaemon(v.backend)) {
    return { level: "info", label, detail: `nieużywany: voice.backend=${v.backend} (demon nie transkrybuje)${v.wav ? "; whisper-cli i model są" : ""}` };
  }
  if (v.wav) {
    return { level: "ok", label, detail: `whisper-cli + model: WAV 16 kHz mono z aplikacji bez ffmpeg${v.language ? `, -l ${v.language}` : ""}${page}` };
  }
  const missing = !whisper.ok ? `brak whisper-cli (${whisper.path ?? "nie znaleziono"})` : `brak modelu ${v.model.path}`;
  if (v.backend === "whisper") return { level: "warn", label, detail: `voice.backend=whisper, ale ${missing}` };
  return whisper.ok
    ? { level: "warn", label, detail: `${missing} (whisper-cli jest)` }
    : { level: "info", label, detail: `${missing} — opcja zaawansowana; bez niej głos rozpoznaje aplikacja albo tylko tekst` };
}

export function renderLines(lines: DoctorLine[], color: boolean): string {
  const tag: Record<Level, [string, string]> = { ok: ["OK  ", "32"], warn: ["WARN", "33"], fail: ["FAIL", "31"], info: ["INFO", "90"] };
  return lines.map((l) => {
    const [t, c] = tag[l.level];
    const mark = color ? `\x1b[${c}m${t}\x1b[0m` : t;
    return `${mark} ${l.label}: ${l.detail}`;
  }).join("\n") + "\n";
}
