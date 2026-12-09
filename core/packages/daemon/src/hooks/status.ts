/** `dockd hooks status [--json]` — tylko odczyt (spec D5 v2 P8, D5-19, D5-20, D5-21, §2.5, §2.6, §3.4, §9.3;
 *  K0-15, K0-15a, K0-15d, K0-16, K0-19, K0-19a). Wołane z `cli.ts` (`runHooksStatusCli`); aplikacja woła
 *  `hooks status --json --node <Helpers/node> [--codex]` przy każdym starcie (K0-16, D3 §4.8).
 *
 *  Przebieg `hooksStatus`:
 *    1. odczyt tolerancyjny plików Claude (zapis + `settings.local.json`) i Codexa — wyłącznie do sygnałów
 *       (`disableAllHooks`, stary shim Pythona, czy Codex ma nasze wpisy); błędy pliku zgłasza plan;
 *    2. jedna sonda serwera (`GET /api/health` + `GET /api/capabilities`, 2 × 0,5 s; `probeServer` z
 *       `install.ts`): stan serwera, `hooks.shim`/`hooks.http` (liczniki z `HookIntake`) i `claude` (wersja
 *       Claude Code z demona, `ClaudeVersionProbe`) — CLI sam nie uruchamia `claude`;
 *    3. TEN SAM plan co `install --dry-run` (D5-19): `runHooks({command: "install", dryRun: true,
 *       strictRuntime: false})` — bez zapisu, bez blokady, z Codexem przy `--codex` albo gdy plik Codexa ma
 *       nasze wpisy, z node według D5-05 (`--node`, w trybie bundla `execPath`, w instalacji deweloperskiej
 *       `nodePath`/`stableNodePath`; wybiera `cli.ts`), sonda z kroku 2 (bez drugiej), jedno odczytanie
 *       `CLAUDE_CONFIG_DIR` (env albo `deps.loginVar` = `loginShellVar`, ≤3 s) → ostrzeżenie `claude-config-dir`;
 *    4. wynik (pierwszy pasujący, §2.6):
 *       - `broken`: plan kończy się błędem (odmowa `symlink`, `legacy-other-file`, `duplicate-set`,
 *         `legacy-would-stay`, `lossy-json`; `bad-json`, `bad-structure`; błąd I/O) — `error` jak w `install`
 *         (te same przyciski w aplikacji) — albo launcher istnieje, a nie jest launcherem `launcherScript`
 *         (ręczna edycja: `error.code = "launcher-edited"`);
 *       - `not-installed`: plik zapisu Claude nie ma naszych wpisów (bieżących ani starych `MC_DESK_BOARD`;
 *         wpisy w innych plikach Claude kończą plan odmową → `broken`);
 *       - `outdated`: `install` coś by zmienił — plik `new`/`change` albo launcher `new`/`change`;
 *       - `broken` (luka tabeli §2.6, rozstrzygnięcie WP1-C8): nic do zmiany, ale `nodeOk`/`shimOk` fałszywe —
 *         `error.code` `node-missing` / `shim-missing` (tak samo odmówiłby `install`) albo `shim-mismatch`
 *         (shim obok `dockd.cjs` z innej wersji niż tekst osadzony; `install` niczego by nie zmienił, więc
 *         `outdated` dawałoby kartę „Zaktualizuj hooki” bez skutku);
 *       - `ok`: wszystko `unchanged`, `nodeOk && shimOk`.
 *       `exitCode` 0 tylko przy `ok`, inaczej 1 (nigdy 3, §2.2);
 *    5. ostrzeżenia (nie zmieniają wyniku; §2.6): z planu (`server-old|stale|unknown`, `claude-config-dir`;
 *       `server-none` zastępuje `daemon-down`), `shim-silent` (tylko przy zainstalowanych hookach:
 *       `health.shim.observed === 0 && health.http.unknownSids > 0`), `claude-missing` (demon odpowiada,
 *       a `claude.path === null`), `claude-too-old` (`claude.minOk === false`, `MIN_CLAUDE`),
 *       `disable-all-hooks`, `managed-hooks-policy` (H-7: `MANAGED_SETTINGS_PATH`), `legacy-python-shim`,
 *       `codex-skipped` (bez `--codex` nieczytelny albo niezapisywalny plik Codexa pominięty, jak przy odinstalowaniu).
 *
 *  JSON (`schema: 1`, ten sam kształt co `install`, §2.5): `command: "status"`, `dryRun: false`, `expect`
 *  (suma planu, ta sama co z `install --dry-run` z tymi samymi flagami; `null` bez planu), `files[].diff`
 *  zawsze `null` (bez diffu), `launcher`, `server` i `claude` z sondy (także przy `broken` — sygnały życia nie
 *  zależą od planu; `launcher` i `expect` = `null`, gdy planu nie ma, K0-15d), `error` tylko przy `broken`,
 *  `backups: []`, `restartSessions`/`codexTrustInvalidated` = `false` (status niczego nie zmienia), na końcu
 *  dodatki `health` (`null`, gdy demon nie odpowiada albo nie ma liczników) i `legacyPythonShim`.
 *  Dokument nie zawiera treści plików. Bez `*Sync` i bez spawnów (zapadka `sync-spawn.test.ts`). */
import { readFile, stat } from "node:fs/promises";
import {
  absolutePath, childPath, probeServer, readJson, runHooks, serverNote,
  type ClaudeInfo, type HooksDeps, type HooksReport, type HooksWarning, type ServerProbe, type ServerState,
} from "./install";
import { LAUNCHER_NAME, parseLauncher } from "./launcher";
import { messages, type HooksLang } from "./messages";
import { countOursCurrent, isObject, sha256Hex, walkHooks, type JsonObject } from "./plan";
import { HOOKS_JSON_SCHEMA, hooksJsonDocument, type HooksCliError, type HooksJsonError, type HooksJsonFile, type HooksJsonLauncher } from "./render";
import { shellSplit } from "./shell";
import HOOK_SHIM from "./shim-text";
import { MIN_CLAUDE } from "./table";

/** Ustawienia zarządzane Claude Code (HIPOTEZA H-7: ścieżka i klucze `disableAllHooks`, `allowManagedHooksOnly`). */
export const MANAGED_SETTINGS_PATH = "/Library/Application Support/ClaudeCode/managed-settings.json";
/** Stary shim Pythona w `<dir>` (zostaje po migracji nieużywany, D5-07). */
export const LEGACY_SHIM_PY = "dock-hook.py";

export type HooksStatusResult = "ok" | "outdated" | "not-installed" | "broken";

export interface HooksStatusOptions {
  claudeSettings: string;
  claudeLocalSettings: string;
  codexHooks: string;
  /** `<dir>`: launcher, `install-state.json`, stary `dock-hook.py`. */
  clientDir: string;
  port: number;
  /** `N` po `resolveHookNode` (D5-05) — plan launchera. */
  node: string;
  /** `S` = `dock-hook.cjs` obok `dockd.cjs`. */
  shim: string;
  /** `--codex`: Codex wymagany (plan jak `install --codex`); bez flagi — gdy plik Codexa ma nasze wpisy. */
  codex?: boolean;
  cwd?: string;
  home?: string;
  /** Tylko `CLAUDE_CONFIG_DIR` (ostrzeżenie `claude-config-dir`); brak klucza = `deps.loginVar`. */
  env?: Readonly<Record<string, string | undefined>>;
  /** Język zdań (`summary`, ostrzeżenia, notatka serwera); domyślnie angielski (`messages.ts`). */
  lang?: HooksLang | null;
}

export interface HooksStatusDeps extends HooksDeps {
  /** Plik ustawień zarządzanych (domyślnie `MANAGED_SETTINGS_PATH`; testy podają plik z piaskownicy). */
  managedSettings?: string;
}

/** Klasyfikacja wyjątku planu (`classifyHooksError` z `cli.ts`; parametr — bez cyklu importów). */
export type ClassifyHooksError = (e: unknown) => HooksCliError;

/** Liczniki z `/api/health.hooks` (spec D5 v2 §2.6, §9.3). */
export interface HooksHealth {
  shim: { observed: number; lastAt: number | null };
  http: { observed: number; lastAt: number | null; unknownSids: number };
}

export interface LegacyPythonShim {
  /** `<dir>/dock-hook.py` istnieje. */
  present: boolean;
  /** Któryś wpis w plikach Claude/Codexa wskazuje `<dir>/dock-hook.py`. */
  referenced: boolean;
}

export interface HooksStatusServer { state: ServerState; ok: boolean; url: string; note: string }

export interface HooksStatusReport {
  result: HooksStatusResult;
  exitCode: 0 | 1;
  /** Plan `install --dry-run` (pliki, launcher, `expect`); `null`, gdy plan skończył się błędem. */
  plan: HooksReport | null;
  /** Tylko `broken`. */
  error: HooksCliError | null;
  server: HooksStatusServer;
  claude: ClaudeInfo | null;
  health: HooksHealth | null;
  legacyPythonShim: LegacyPythonShim;
  warnings: HooksWarning[];
  summary: string;
}

// ── Odczyty pomocnicze ────────────────────────────────────────────────────────────────────

const MISSING = new Set(["ENOENT", "ENOTDIR", "ELOOP"]);

/** Dane pliku JSON albo `null` (brak, nieczytelny, uszkodzony) — tylko do sygnałów; błędy zgłasza plan. */
async function tolerantJson(path: string): Promise<{ exists: boolean; data: unknown | null }> {
  try {
    const file = await readJson(path);
    return { exists: file.bytes !== null, data: file.bytes === null ? null : file.data };
  } catch (e) {
    return { exists: !MISSING.has((e as NodeJS.ErrnoException | null)?.code ?? ""), data: null };
  }
}

async function fileExists(path: string): Promise<boolean> {
  try { return (await stat(path)).isFile(); } catch { return false; }
}

const count = (v: unknown): number => (typeof v === "number" && Number.isSafeInteger(v) && v >= 0 ? v : 0);
const stamp = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** `hooks` z `/api/health` → liczniki kanałów; `null`, gdy brak obiektu albo serwer bez liczników (stary kod). */
export function healthOf(hooks: JsonObject | null): HooksHealth | null {
  if (!hooks || !isObject(hooks.shim) || !isObject(hooks.http)) return null;
  const { shim, http } = hooks;
  return {
    shim: { observed: count(shim.observed), lastAt: stamp(shim.lastAt) },
    http: { observed: count(http.observed), lastAt: stamp(http.lastAt), unknownSids: count(http.unknownSids) },
  };
}

/** Czy któryś wpis `command` wskazuje `legacyPath` (token polecenia po `shellSplit`, a gdy się nie da — podciąg). */
export function referencesPath(data: unknown, legacyPath: string): boolean {
  for (const hook of walkHooks(data)) {
    if (!isObject(hook) || hook.type !== "command" || typeof hook.command !== "string") continue;
    const tokens = shellSplit(hook.command);
    if (tokens ? tokens.includes(legacyPath) : hook.command.includes(legacyPath)) return true;
  }
  return false;
}

/** `disableAllHooks: true` (ustawienia użytkownika) — Claude Code po cichu ignoruje wtedy hooki (R-4, H-2). */
const disablesHooks = (data: unknown): boolean => isObject(data) && data.disableAllHooks === true;

/** Polityka zarządzana (H-7): `disableAllHooks` albo `allowManagedHooksOnly` = nasze hooki nie zadziałają. */
async function managedPolicy(path: string): Promise<boolean> {
  let data: unknown;
  try { data = JSON.parse(await readFile(path, "utf8")); } catch { return false; }
  return isObject(data) && (data.disableAllHooks === true || data.allowManagedHooksOnly === true);
}

// ── Zdania ────────────────────────────────────────────────────────────────────────────────

/** Etykieta wyniku w tekście CLI (`hooki: …`): rama tekstu CLI jest polska (jak `ostrzeżenie:`, `ODMOWA:`);
 *  zdania ekranu (`summary`) idą przez `messages(lang)`. */
export const STATUS_TEXT: Readonly<Record<HooksStatusResult, string>> = messages("pl").status;

export const MSG_NOT_INSTALLED = messages("en").notInstalled;

function warn(code: string, message: string): HooksWarning { return { code, message }; }

// ── hooksStatus ───────────────────────────────────────────────────────────────────────────

/** `dockd hooks status` bez warstwy CLI. Nie rzuca dla błędów planu (to wynik `broken`); błędy opcji
 *  (np. zły port) idą dalej do `cli.ts`. */
export async function hooksStatus(opts: HooksStatusOptions, deps: HooksStatusDeps, classify: ClassifyHooksError): Promise<HooksStatusReport> {
  const ctx = { cwd: opts.cwd, home: opts.home };
  const claudePath = absolutePath(opts.claudeSettings, ctx);
  const localPath = absolutePath(opts.claudeLocalSettings, ctx);
  const codexPath = absolutePath(opts.codexHooks, ctx);
  const dir = absolutePath(opts.clientDir, ctx);
  const launcherPath = childPath(dir, LAUNCHER_NAME);
  const legacyPath = childPath(dir, LEGACY_SHIM_PY);
  const warnings: HooksWarning[] = [];
  const m = messages(opts.lang);

  // 1. Sygnały z plików (tolerancyjnie).
  const [claudeFile, localFile, codexFile] = await Promise.all([tolerantJson(claudePath), tolerantJson(localPath), tolerantJson(codexPath)]);
  // Bez `--codex` plik Codexa z naszymi wpisami planuje sam `install` (ta sama autodetekcja co przy zapisie): plik,
  // którego nie da się zapisać, daje wtedy ostrzeżenie `codex-skipped`, a nie wynik `broken`, którego „Napraw” nie
  // umie naprawić.
  const codex = opts.codex === true;
  if (!codex && codexFile.exists && codexFile.data === null) warnings.push(warn("codex-skipped", m.codexSkippedStatus(codexPath)));

  // 2. Jedna sonda serwera.
  const probe: ServerProbe = await (deps.probe ?? probeServer)(opts.port);
  const server: HooksStatusServer = {
    state: probe.state, ok: probe.state === "ok", url: `http://127.0.0.1:${opts.port}`, note: serverNote(probe.state, opts.port, opts.lang),
  };
  const health = healthOf(probe.hooks);

  // 3. Plan `install --dry-run` (ta sama sonda, bez blokady i bez zapisu).
  let plan: HooksReport | null = null;
  let error: HooksCliError | null = null;
  try {
    plan = await runHooks({
      command: "install", dryRun: true, strictRuntime: false, codex, forceOffline: false,
      claudeSettings: opts.claudeSettings, claudeLocalSettings: opts.claudeLocalSettings, codexHooks: opts.codexHooks,
      clientDir: opts.clientDir, port: opts.port, node: opts.node, shim: opts.shim, cwd: opts.cwd, home: opts.home, env: opts.env,
      lang: opts.lang,
    }, { ...deps, probe: async () => probe });
  } catch (e) {
    error = classify(e);
  }

  // 4. Wynik.
  let result: HooksStatusResult;
  let summary: string;
  const claudePlan = plan?.files.find((f) => f.target === "claude") ?? null;
  if (plan === null || claudePlan === null) {
    result = "broken";
    error ??= classify(new Error("brak planu pliku Claude")); // runHooks zawsze planuje plik Claude
    summary = error.message;
  } else {
    const launcherEdited = plan.launcher.status === "change" && await launcherIsForeign(launcherPath);
    const installed = claudePlan.before.ours > 0 || claudePlan.before.legacy > 0;
    const pending = plan.files.some((f) => f.status !== "unchanged" && f.status !== "absent") || plan.launcher.status !== "unchanged";
    if (launcherEdited) {
      result = "broken";
      error = {
        kind: "bad-structure", code: "launcher-edited", path: launcherPath, hint: null, exitCode: 1,
        message: `launcher ${launcherPath} zmieniony ręcznie (nie jest launcherem zapisanym przez dockd hooks install) — `
          + "dockd hooks install zapisze go od nowa (kopia w backups/)",
      };
      summary = error.message;
    } else if (!installed) {
      result = "not-installed";
      summary = m.notInstalled;
    } else if (pending) {
      result = "outdated";
      summary = m.outdated(plan.summary);
    } else if (!plan.launcher.nodeOk || !plan.launcher.shimOk) {
      result = "broken";
      error = await runtimeError(plan, opts);
      summary = error.message;
    } else {
      result = "ok";
      summary = m.ok(plan.counts);
    }
  }

  // 5. Ostrzeżenia.
  if (plan) {
    for (const w of plan.warnings) if (w.code !== "server-none") warnings.push(w);
  } else if (probe.state !== "ok" && probe.state !== "none") {
    warnings.push(warn(`server-${probe.state}`, server.note));
  }
  if (probe.state === "none") {
    warnings.push(warn("daemon-down", m.statusWarn.daemonDown(opts.port)));
  }
  const hooksInstalled = claudePlan ? claudePlan.before.ours > 0 : countOursCurrent(claudeFile.data) > 0;
  if (hooksInstalled && health && health.shim.observed === 0 && health.http.unknownSids > 0) {
    warnings.push(warn("shim-silent", m.statusWarn.shimSilent(health.http.unknownSids)));
  }
  const claude = probe.claude;
  const daemonAnswered = probe.state !== "none" && probe.state !== "old";
  if (daemonAnswered && claude !== null && claude.path === null) {
    warnings.push(warn("claude-missing", m.statusWarn.claudeMissing));
  } else if (claude?.minOk === false) {
    warnings.push(warn("claude-too-old", m.statusWarn.claudeTooOld(claude.version ?? "?", MIN_CLAUDE)));
  }
  if (disablesHooks(claudeFile.data) || disablesHooks(localFile.data)) {
    warnings.push(warn("disable-all-hooks", m.statusWarn.disableAllHooks));
  }
  if (await managedPolicy(deps.managedSettings ?? MANAGED_SETTINGS_PATH)) {
    warnings.push(warn("managed-hooks-policy", m.statusWarn.managedPolicy));
  }
  const legacyPythonShim: LegacyPythonShim = {
    present: await fileExists(legacyPath),
    referenced: [claudeFile.data, localFile.data, codexFile.data].some((d) => d !== null && referencesPath(d, legacyPath)),
  };
  if (legacyPythonShim.referenced) {
    warnings.push(warn("legacy-python-shim", m.statusWarn.legacyPythonShim(legacyPath)));
  }

  return {
    result, exitCode: result === "ok" ? 0 : 1, plan, error: result === "broken" ? error : null, server, claude, health,
    legacyPythonShim, warnings, summary,
  };
}

/** Launcher na dysku nie jest launcherem `launcherScript` (ręczna edycja, cudzy plik); brak pliku → `false`. */
async function launcherIsForeign(path: string): Promise<boolean> {
  let text: string;
  try { text = await readFile(path, "utf8"); } catch { return false; }
  return parseLauncher(text) === null;
}

/** Błąd środowiska launchera przy planie bez zmian (rozstrzygnięcie luki §2.6, nagłówek pkt 4). */
async function runtimeError(plan: HooksReport, opts: HooksStatusOptions): Promise<HooksCliError> {
  const l = plan.launcher;
  if (!l.nodeOk) {
    return { kind: "refusal", code: "node-missing", path: l.node, hint: null, exitCode: 1,
      message: `node nie istnieje albo nie jest wykonywalny: ${l.node ?? opts.node} — uruchom moduleONE albo dockd hooks install --node <ścieżka>` };
  }
  let shimBytes: Buffer | null = null;
  try { shimBytes = await readFile(opts.shim); } catch { shimBytes = null; }
  if (shimBytes === null) {
    return { kind: "refusal", code: "shim-missing", path: opts.shim, hint: null, exitCode: 1,
      message: `brak shima hooków obok dockd.cjs: ${opts.shim}` };
  }
  return { kind: "bad-structure", code: "shim-mismatch", path: opts.shim, hint: null, exitCode: 1,
    message: `shim ${opts.shim} (sha256 ${sha256Hex(shimBytes).slice(0, 12)}…) jest z innej wersji niż dockd.cjs `
      + `(${sha256Hex(HOOK_SHIM).slice(0, 12)}…) — przebuduj demona albo zainstaluj moduleONE ponownie` };
}

// ── JSON (§2.5) i tekst (§2.3) ────────────────────────────────────────────────────────────

/** Dokument `dockd hooks status --json` (`schema: 1`). Kolejność kluczy jak `install` (§2.5) + `health`,
 *  `legacyPythonShim` na końcu. */
export interface HooksStatusJsonDocument {
  schema: typeof HOOKS_JSON_SCHEMA;
  command: "status";
  dryRun: false;
  result: HooksStatusResult;
  exitCode: 0 | 1;
  expect: string | null;
  files: HooksJsonFile[];
  launcher: HooksJsonLauncher | null;
  server: { ok: boolean; url: string; state: ServerState };
  claude: ClaudeInfo | null;
  error?: HooksJsonError;
  summary: string;
  backups: string[];
  warnings: HooksWarning[];
  restartSessions: false;
  codexTrustInvalidated: false;
  health: HooksHealth | null;
  legacyPythonShim: LegacyPythonShim;
}

export function statusJsonDocument(report: HooksStatusReport): HooksStatusJsonDocument {
  const base = report.plan ? hooksJsonDocument({ command: "install", dryRun: true, report: report.plan, error: null }) : null;
  const e = report.error;
  return {
    schema: HOOKS_JSON_SCHEMA, command: "status", dryRun: false, result: report.result, exitCode: report.exitCode,
    expect: report.plan ? report.plan.expect : null,
    files: base ? base.files.map((f) => ({ ...f, diff: null })) : [],
    launcher: base?.launcher ?? null,
    server: { ok: report.server.ok, url: report.server.url, state: report.server.state },
    claude: report.claude ? { path: report.claude.path, version: report.claude.version, minOk: report.claude.minOk } : null,
    ...(e ? { error: { kind: e.kind, code: e.code, message: e.message, path: e.path, hint: e.hint ? [...e.hint] : null } } : {}),
    summary: report.summary,
    backups: [],
    warnings: report.warnings.map((w) => ({ code: w.code, message: w.message })),
    restartSessions: false,
    codexTrustInvalidated: false,
    health: report.health ? { shim: { ...report.health.shim }, http: { ...report.health.http } } : null,
    legacyPythonShim: { ...report.legacyPythonShim },
  };
}

/** Jeden dokument JSON (wcięcie 2) zakończony `\n`. */
export function renderStatusJson(report: HooksStatusReport): string {
  return `${JSON.stringify(statusJsonDocument(report), null, 2)}\n`;
}

const line = (s: string) => (s.endsWith("\n") ? s : `${s}\n`);

/** Tekst dla człowieka: stan, pliki, launcher, serwer, Claude Code, liczniki; ostrzeżenia na stderr. */
export function renderStatusText(report: HooksStatusReport): { stdout: string; stderr: string } {
  let stdout = `hooki: ${STATUS_TEXT[report.result]}\n`;
  if (report.plan) {
    for (const f of report.plan.files) stdout += `=== ${f.path} (${f.statusText})\n`;
    const l = report.plan.launcher;
    stdout += `launcher: ${l.path} (${l.statusText}) node ${l.node ?? "?"}${l.nodeOk ? "" : " (brak)"} shim ${l.shim ?? "?"}${l.shimOk ? "" : " (brak albo inna wersja)"}\n`;
  }
  stdout += `serwer: ${report.server.note}\n`;
  const c = report.claude;
  stdout += `claude: ${c === null ? "nieznany (demon nie podał)" : c.path === null ? "nie znaleziono" : `${c.path} ${c.version ?? "?"}${c.minOk === false ? " (za stary)" : ""}`}\n`;
  const h = report.health;
  stdout += h
    ? `zdarzenia od startu demona: shim ${h.shim.observed}, http ${h.http.observed} (nowe sesje tylko przez http: ${h.http.unknownSids})\n`
    : "zdarzenia: brak danych (demon nie odpowiada albo nie podaje liczników)\n";
  if (report.legacyPythonShim.present) {
    stdout += `stary shim Pythona: ${report.legacyPythonShim.referenced ? "używany" : "nieużywany"}\n`;
  }
  stdout += line(report.summary);
  let stderr = "";
  for (const w of report.warnings) stderr += `ostrzeżenie: ${line(w.message)}`;
  return { stdout, stderr };
}
