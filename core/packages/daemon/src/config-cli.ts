/** `dockd config get|set [--json]` — ustawienia demona z wiersza poleceń (spec D5 v2 §8.3, P10 część CLI;
 *  K0-13a, K0-14, K0-14b). `main.ts` oddaje tu `argv.slice(1)`, gdy `argv[0] === "config"` (przed `parseArgs`).
 *
 *  dockd config get [--json]
 *  dockd config set <klucz>=<wartość>… [--json]
 *    owner.name=<imię>|                              (puste = usuń)
 *    language=pl|en
 *    voice.backend=auto|speech-device|speech-server|whisper|off
 *    voice.appleServerConsent=true|false
 *    routines.enabled=true|false
 *    bins.<claude|codex|whisper|ffmpeg>=<ścieżka abs>|null|   (puste = usuń klucz, wraca wyszukiwanie)
 *    nodePath=<ścieżka abs>|                         (puste = usuń)
 *    tasks.<maxConcurrent|perHour|maxMinutes|decisionTimeoutMin>=<liczba>|   (puste = domyślna; K0-13a)
 *
 *  Dwie drogi zapisu (K0-14, K0-13a):
 *  - klucze demona (`owner.name`, `language`, `voice.*`, `routines.*`): demon działa → `POST /api/config`
 *    z `X-MC-Dock: 1` (`via: "daemon"`; peer guard 403 → exit 2 `agent-caller`/`peer-unknown`); demon
 *    zatrzymany → zapis bezpośredni pisarzem `cli` (`setDaemonKeys`, `via: "file"`); żywy lock bez
 *    odpowiedzi HTTP → exit 1 `daemon-unresponsive`;
 *  - klucze CLI (`bins.*`, `nodePath`, `tasks.*`): tylko przy zatrzymanym demonie (pisarz `cli`,
 *    `restartRequired: true`); demon działa albo żywy lock → exit 2 `daemon-running`. Klucze obu rodzajów
 *    przy działającym demonie → odmowa całości (bez częściowych zapisów).
 *  Każda wartość jest sprawdzana, zanim cokolwiek trafi na dysk albo do demona.
 *
 *  „Demon działa” = **nasz** demon: `<dir>/dockd.lock` z żywym pid i `/api/health` na porcie z locka
 *  z `mode: "daemon"` i tym samym `daemon.instanceId` co w locku. Bez locka nie ma żadnego żądania HTTP:
 *  demon słuchający na porcie z innym `MC_DOCK_DIR` pisze własny `settings.json`, więc ani nie blokuje
 *  zapisu tego pliku, ani nie dostaje cudzej zmiany. Żywy lock (pid + `ps` „dockd.cjs run”) bez zgodnej
 *  odpowiedzi = demon startuje albo nie może zająć portu.
 *
 *  Wyjście (spec D5 §8.3): kody 0 OK · 2 zła wartość, nieznany klucz, błąd użycia, odmowa · 1 I/O, demon
 *  nie odpowiada. `--json`: stdout = jeden dokument `schema: 1`, stderr pusty. `config` = treść jak
 *  `GET /api/config` + `tasks` (limity zadań, tylko do odczytu w widoku demona). Wartość `owner.name`
 *  nigdy nie trafia do stderr ani do komunikatów błędów (walidacja podaje tylko klucz i regułę); widzi
 *  ją tylko stdout `config get` i pole `config` dokumentu JSON. Bez `*Sync`-spawnów (zapadka
 *  `sync-spawn.test.ts`). */
import { request } from "node:http";
import { chmod, lstat, mkdir, readFile } from "node:fs/promises";
import { isAbsolute } from "node:path";
import { DockPathsError, resolveDockPaths, type DockPaths } from "./paths";
import { pidAlive, psIsDockd, readLock, type LockInfo } from "./lock";
import {
  BIN_KEYS, SettingsReadOnlyError, SettingsStore, SettingsValidationError, TASK_LIMIT_KEYS, checkTaskLimit, parseProfilePatch,
  settingsKeyWriter, TASK_LIMIT_RANGES,
  type BinKey, type BinsPatch, type ProfilePatch, type TaskLimitKey, type TaskLimits, type TasksPatch,
} from "./settings-store";
import { configBins } from "./daemon";
import { resolveClaudeBin } from "./core/claude-agents";
import { CommanderVoice, voiceDefaultModel } from "./core/commander-voice";
import type { DockConfigView } from "./core/dock-server";

export const CONFIG_USAGE = "użycie: dockd config get [--json]\n"
  + "       dockd config set <klucz>=<wartość>… [--json]   klucze: owner.name, language, voice.backend, voice.appleServerConsent,\n"
  + "         routines.enabled (na żywo przez demona); bins.<claude|codex|whisper|ffmpeg>, nodePath, tasks.<maxConcurrent|perHour|\n"
  + "         maxMinutes|decisionTimeoutMin> (tylko przy zatrzymanym demonie)\n";

/** Klucze demona w kolejności tekstu `config get` (sekcje demona, K0-14). */
export const CONFIG_DAEMON_KEYS = ["owner.name", "language", "voice.backend", "voice.appleServerConsent", "routines.enabled"] as const;
/** Klucze CLI (K0-13a): zmiana tylko przy zatrzymanym demonie. */
export const CONFIG_CLI_KEYS: readonly string[] = [
  ...TASK_LIMIT_KEYS.map((k) => `tasks.${k}`), ...BIN_KEYS.map((k) => `bins.${k}`), "nodePath",
];
const KNOWN_KEYS = new Set<string>([...CONFIG_DAEMON_KEYS, ...CONFIG_CLI_KEYS]);

/** Limit czasu sondy `/api/health` (jak `dockd status`). */
export const HEALTH_TIMEOUT_MS = 1500;
/** Limit `GET/POST /api/config` (peer guard pyta `lsof`); całość mieści się w 15 s `DaemonCLI` aplikacji. */
export const CONFIG_REQUEST_TIMEOUT_MS = 8000;
const REPLY_MAX_BYTES = 1024 * 1024;

// ── Argumenty i plan zmiany ─────────────────────────────────────────────────────────────────

export type ConfigAction = "get" | "set";
export interface ConfigPair { key: string; value: string }
export interface ConfigArgs { action: ConfigAction; json: boolean; pairs: ConfigPair[] }

/** Zły argv (exit 2, `error.kind: "usage"`). Komunikat nigdy nie powtarza wartości. */
export class ConfigUsageError extends Error {
  constructor(message: string) { super(message); this.name = "ConfigUsageError"; }
}
/** Odmowa (exit 2, `error.kind: "refusal"`): `daemon-running`, `agent-caller`, `peer-unknown`, `settings-read-only`, `symlink`, `owner`. */
export class ConfigRefusal extends Error {
  constructor(readonly code: string, message: string) { super(message); this.name = "ConfigRefusal"; }
}
/** Błąd (exit 1, `error.kind: "io"`): `daemon-unresponsive`, `daemon-error`, `settings-corrupt`. */
export class ConfigIoError extends Error {
  constructor(readonly code: string, message: string) { super(message); this.name = "ConfigIoError"; }
}

/** Klucz bezpieczny do powtórzenia w komunikacie (nazwa klucza, nigdy wartość). */
const SAFE_KEY_RE = /^[A-Za-z][A-Za-z0-9._-]{0,63}$/;

export function parseConfigArgs(argv: ReadonlyArray<string>): ConfigArgs {
  let action: ConfigAction | null = null;
  let json = false;
  const pairs: ConfigPair[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--json") { json = true; continue; }
    if (a.startsWith("-")) throw new ConfigUsageError(`nieznana flaga (argument ${i + 1})`);
    if (action === null) {
      if (a !== "get" && a !== "set") throw new ConfigUsageError("podkomenda: get albo set");
      action = a;
      continue;
    }
    if (action === "get") throw new ConfigUsageError("config get nie przyjmuje argumentów poza --json");
    const eq = a.indexOf("=");
    if (eq <= 0) throw new ConfigUsageError(`oczekiwano <klucz>=<wartość> (argument ${i + 1})`);
    pairs.push({ key: a.slice(0, eq), value: a.slice(eq + 1) });
  }
  if (action === null) throw new ConfigUsageError("podkomenda: get albo set");
  if (action === "set" && !pairs.length) throw new ConfigUsageError("config set: podaj co najmniej jedną parę <klucz>=<wartość>");
  return { action, json, pairs };
}

/** Zmiana z par `set`, sprawdzona w całości, zanim cokolwiek zostanie zapisane. */
export interface ConfigChange {
  /** Klucze w kolejności argv. */
  keys: string[];
  daemonKeys: string[];
  cliKeys: string[];
  /** Klucze demona po `parseProfilePatch` (znormalizowane: imię po NFC i `trim`). */
  profile: ProfilePatch | null;
  bins: BinsPatch | null;
  nodePath: { value: string | null } | null;
  tasks: TasksPatch | null;
}

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const isAbsPath = (v: string) => v.length > 0 && isAbsolute(v) && !v.includes("\0");

function bool(key: string, v: string): boolean {
  if (v === "true") return true;
  if (v === "false") return false;
  throw new SettingsValidationError(key, "invalid", "true|false");
}

/** Pary → zmiana. Nieznany albo powtórzony klucz, zła wartość → wyjątek bez wartości w komunikacie. */
export function parseConfigChange(pairs: ReadonlyArray<ConfigPair>): ConfigChange {
  const keys: string[] = [];
  const body: Record<string, unknown> = {};
  const sub = (section: string): Record<string, unknown> => {
    if (!isObj(body[section])) body[section] = {};
    return body[section] as Record<string, unknown>;
  };
  const bins: BinsPatch = {};
  const tasks: TasksPatch = {};
  let nodePath: { value: string | null } | null = null;
  for (const [i, { key, value }] of pairs.entries()) {
    if (!KNOWN_KEYS.has(key)) {
      if (SAFE_KEY_RE.test(key)) throw new SettingsValidationError(key, "unknown-key", "nieznany klucz");
      throw new ConfigUsageError(`nieznany klucz (argument ${i + 1})`);
    }
    if (keys.includes(key)) throw new ConfigUsageError(`klucz ${key} podany więcej niż raz`);
    keys.push(key);
    const [section, leaf] = key.split(".") as [string, string | undefined];
    if (key === "owner.name") sub("owner").name = value === "" ? null : value;
    else if (key === "language") body.language = value;
    else if (key === "voice.backend") sub("voice").backend = value;
    else if (key === "voice.appleServerConsent") sub("voice").appleServerConsent = bool(key, value);
    else if (key === "routines.enabled") sub("routines").enabled = bool(key, value);
    else if (key === "nodePath") {
      if (value !== "" && !isAbsPath(value)) throw new SettingsValidationError(key, "invalid", "ścieżka absolutna albo puste (usuń)");
      nodePath = { value: value === "" ? null : value };
    } else if (section === "bins") {
      let v: string | null | undefined;
      if (value === "") v = undefined;
      else if (value === "null") v = null;
      else if (isAbsPath(value)) v = value;
      else throw new SettingsValidationError(key, "invalid", "ścieżka absolutna, null albo puste (usuń)");
      bins[leaf as BinKey] = v;
    } else {
      // tasks.<limit>
      const limit = leaf as TaskLimitKey;
      let n: number | undefined;
      if (value !== "") {
        if (!/^[0-9]{1,6}$/.test(value)) throw new SettingsValidationError(key, "invalid", "liczba całkowita");
        n = Number(value);
        const check = checkTaskLimit(limit, n);
        if (check !== "ok") {
          const [min, max] = TASK_LIMIT_RANGES[limit];
          throw new SettingsValidationError(key, check, check === "range" ? `${min}–${max}` : "liczba całkowita");
        }
      }
      tasks[limit] = n;
    }
  }
  const daemonKeys = keys.filter((k) => settingsKeyWriter(k) === "daemon");
  const cliKeys = keys.filter((k) => settingsKeyWriter(k) === "cli");
  const profile = daemonKeys.length ? parseProfilePatch(body) : null;
  const has = (prefix: string) => keys.some((k) => k.startsWith(prefix));
  return { keys, daemonKeys, cliKeys, profile, bins: has("bins.") ? bins : null, nodePath, tasks: has("tasks.") ? tasks : null };
}

// ── Wykrycie demona ─────────────────────────────────────────────────────────────────────────

export type DaemonState =
  | { state: "stopped"; lock: "none" | "stale" }
  | { state: "running"; port: number; lock: LockInfo }
  | { state: "unresponsive"; lock: LockInfo };

export interface ConfigCliDeps {
  /** Czy pid żyje (domyślnie `kill 0`). */
  isAlive?: (pid: number) => boolean;
  /** Czy pid to `dockd.cjs run`, który założył lock (domyślnie asynchroniczne `ps`). */
  isDockd?: (pid: number, startedAt: number) => Promise<boolean>;
  healthTimeoutMs?: number;
  requestTimeoutMs?: number;
  /** Zegar `SettingsStore` (nazwa `.bad-<ts>` uszkodzonego pliku). */
  now?: () => number;
}

interface HttpReply { status: number; json: unknown }

/** Żądanie do demona na 127.0.0.1; `null` = brak odpowiedzi (odmowa połączenia, limit czasu, ucięta treść). */
function httpJson(port: number, method: "GET" | "POST", path: string, body: unknown, timeoutMs: number): Promise<HttpReply | null> {
  return new Promise((resolve) => {
    const payload = body === undefined ? null : JSON.stringify(body);
    const headers: Record<string, string> = { "X-MC-Dock": "1" };
    if (payload !== null) { headers["Content-Type"] = "application/json"; headers["Content-Length"] = String(Buffer.byteLength(payload)); }
    let done = false;
    const finish = (v: HttpReply | null) => { if (!done) { done = true; resolve(v); } };
    const req = request({ host: "127.0.0.1", port, path, method, headers, timeout: timeoutMs }, (res) => {
      const chunks: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => {
        size += c.length;
        if (size > REPLY_MAX_BYTES) { req.destroy(); finish(null); return; }
        chunks.push(c);
      });
      res.on("end", () => {
        let json: unknown = null;
        try { json = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch {}
        finish({ status: res.statusCode ?? 0, json });
      });
      res.on("error", () => finish(null));
    });
    req.on("timeout", () => { req.destroy(); finish(null); });
    req.on("error", () => finish(null));
    req.end(payload ?? undefined);
  });
}

const validPort = (p: number) => Number.isInteger(p) && p >= 1 && p <= 65535;

/** Nasz demon (lock w `<dir>` + zgodny `instanceId` w `/api/health`), demon bez odpowiedzi albo brak. */
export async function detectDaemon(paths: Pick<DockPaths, "lock" | "port">, deps: ConfigCliDeps = {}): Promise<DaemonState> {
  const lock = await readLock(paths.lock);
  if (!lock) return { state: "stopped", lock: "none" };
  if (!(deps.isAlive ?? pidAlive)(lock.pid)) return { state: "stopped", lock: "stale" };
  const port = validPort(lock.port) ? lock.port : paths.port;
  const h = await httpJson(port, "GET", "/api/health", undefined, deps.healthTimeoutMs ?? HEALTH_TIMEOUT_MS);
  const j = h?.json;
  if (h?.status === 200 && isObj(j) && j.mode === "daemon" && isObj(j.daemon) && j.daemon.instanceId === lock.instanceId) {
    return { state: "running", port, lock };
  }
  if (await (deps.isDockd ?? psIsDockd)(lock.pid, lock.startedAt)) return { state: "unresponsive", lock };
  return { state: "stopped", lock: "stale" };
}

// ── Widok i wynik ───────────────────────────────────────────────────────────────────────────

/** `config` w JSON: treść `GET /api/config` + limity zadań (`null`, gdy pliku nie da się odczytać). */
export interface ConfigView extends DockConfigView { tasks: TaskLimits | null }

export interface ConfigWarning { code: string; message: string }

export interface ConfigCliError {
  kind: "usage" | "refusal" | "io";
  code: string;
  message: string;
  /** Klucz, którego dotyczy błąd walidacji (`tasks.maxConcurrent`); `null` poza walidacją. */
  key: string | null;
  exitCode: 1 | 2;
}

export interface ConfigOutcome {
  action: ConfigAction | null;
  config: ConfigView | null;
  restartRequired: boolean;
  via: "daemon" | "file" | null;
  /** Klucze `set` (bez wartości). */
  keys: string[];
  warnings: ConfigWarning[];
  error: ConfigCliError | null;
  /** `<dir>/settings.json` (tekst wyniku). */
  settings: string | null;
  port: number | null;
}

type FileState = "missing" | "ok" | "corrupt";

/** Stan pliku bez efektów ubocznych (`SettingsStore.init()` przemianowuje uszkodzony plik — tu nie). */
async function fileState(file: string): Promise<FileState> {
  let text: string;
  try { text = await readFile(file, "utf8"); }
  catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return "missing";
    throw Object.assign(e as Error, { path: file });
  }
  try { return isObj(JSON.parse(text)) ? "ok" : "corrupt"; } catch { return "corrupt"; }
}

/** Store tylko do odczytu: `null`, gdy plik jest uszkodzony (wtedy `init()` by go przemianował). */
async function readStore(file: string): Promise<SettingsStore | null> {
  if ((await fileState(file)) === "corrupt") return null;
  const store = new SettingsStore(file);
  await store.init();
  return store;
}

/** Widok `GET /api/config` policzony z pliku (demon zatrzymany): binarki jak `configBins` demona
 *  (claude rozwiązany jak przy starcie, `null` = wyłączony), `daemonTranscription` jak `CommanderVoice`
 *  demona z `voice.backend` (D5-11) i modelem pod `<HOME>`. */
export async function fileConfigView(store: SettingsStore, home: string): Promise<ConfigView> {
  const bins = store.bins;
  const claudeBin = bins.claude === null ? null : resolveClaudeBin(bins.claude);
  const voice = new CommanderVoice({
    ...(bins.ffmpeg ? { ffmpeg: bins.ffmpeg } : {}), ...(bins.whisper ? { whisper: bins.whisper } : {}),
    model: voiceDefaultModel(home), backend: () => store.voice.backend,
  });
  return {
    owner: store.owner, language: store.language,
    voice: { ...store.voice, daemonTranscription: voice.available() },
    routines: store.routines, bins: await configBins(bins, claudeBin, home), nodePath: store.nodePath,
    tasks: store.tasks,
  };
}

/** Limity zadań z pliku (widok demona ich nie niesie); `null` przy pliku uszkodzonym albo nieczytelnym. */
async function fileTasks(file: string): Promise<TaskLimits | null> {
  try { return (await readStore(file))?.tasks ?? null; } catch { return null; }
}

/** Odpowiedź demona → widok albo wyjątek (403 → odmowa, 400 → walidacja, reszta → `daemon-error`). */
function daemonReply(r: HttpReply | null): DockConfigView {
  if (!r) throw new ConfigIoError("daemon-unresponsive", "demon nie odpowiada — spróbuj ponownie");
  const j = isObj(r.json) ? r.json : {};
  if (r.status === 200 && isObj(r.json) && isObj(r.json.owner)) return r.json as unknown as DockConfigView;
  if (r.status === 403) {
    if (j.error === "agent-caller") {
      throw new ConfigRefusal("agent-caller", "demon odrzucił wywołanie z sesji agenta (peer guard) — zmień ustawienia w moduleONE albo w terminalu bez agenta");
    }
    throw new ConfigRefusal("peer-unknown", "demon nie rozpoznał procesu wywołującego (peer guard, fail-closed) — spróbuj ponownie");
  }
  if (r.status === 400) {
    const code = typeof j.code === "string" && /^[a-z-]{1,32}$/.test(j.code) ? j.code : "invalid";
    const key = typeof j.key === "string" && SAFE_KEY_RE.test(j.key) ? j.key : null;
    const message = typeof j.error === "string" ? j.error.slice(0, 200) : "demon odrzucił zmianę";
    throw new SettingsValidationError(key ?? "config", code as SettingsValidationError["code"], message.replace(/^[^:]*: /, ""));
  }
  throw new ConfigIoError("daemon-error", `demon odpowiedział kodem HTTP ${r.status} na /api/config`);
}

/** Katalog demona jak `ensureDir` w `daemon.ts`: tworzy (0700), odmawia dowiązania i cudzego właściciela. */
async function ensureDockDir(dir: string): Promise<void> {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const st = await lstat(dir);
  if (st.isSymbolicLink() || !st.isDirectory()) throw new ConfigRefusal("symlink", `katalog demona nie jest zwykłym katalogiem: ${dir}`);
  if (typeof process.getuid === "function" && st.uid !== process.getuid()) throw new ConfigRefusal("owner", `katalog demona należy do innego użytkownika: ${dir}`);
  if ((st.mode & 0o077) !== 0) await chmod(dir, 0o700);
}

const READ_ONLY = "settings.json zapisała nowsza wersja moduleONE — ta wersja go nie zmienia";

async function configGet(paths: DockPaths, deps: ConfigCliDeps): Promise<Partial<ConfigOutcome>> {
  const daemon = await detectDaemon(paths, deps);
  if (daemon.state === "running") {
    const view = daemonReply(await httpJson(daemon.port, "GET", "/api/config", undefined, deps.requestTimeoutMs ?? CONFIG_REQUEST_TIMEOUT_MS));
    return { config: { ...view, tasks: await fileTasks(paths.settings) }, via: "daemon", port: daemon.port };
  }
  if (daemon.state === "unresponsive") throw new ConfigIoError("daemon-unresponsive", "demon nie odpowiada — spróbuj ponownie");
  const store = await readStore(paths.settings);
  if (!store) {
    throw new ConfigIoError("settings-corrupt", "settings.json jest uszkodzony (to nie obiekt JSON) — demon przy starcie odłoży go jako settings.json.bad-<czas>");
  }
  const warnings = store.readOnly ? [{ code: "settings-newer", message: READ_ONLY }] : [];
  return { config: await fileConfigView(store, paths.home), via: "file", warnings };
}

async function configSet(paths: DockPaths, change: ConfigChange, deps: ConfigCliDeps): Promise<Partial<ConfigOutcome>> {
  const daemon = await detectDaemon(paths, deps);
  if (daemon.state !== "stopped") {
    if (change.cliKeys.length) {
      throw new ConfigRefusal("daemon-running",
        `${change.cliKeys.join(", ")}: zatrzymaj demona; moduleONE robi to sama: stop → config set → start`
        + (change.daemonKeys.length ? " (nic nie zapisano, także kluczy demona)" : ""));
    }
    if (daemon.state === "unresponsive") throw new ConfigIoError("daemon-unresponsive", "demon nie odpowiada — spróbuj ponownie");
    const view = daemonReply(await httpJson(daemon.port, "POST", "/api/config", change.profile ?? {}, deps.requestTimeoutMs ?? CONFIG_REQUEST_TIMEOUT_MS));
    return { config: { ...view, tasks: await fileTasks(paths.settings) }, via: "daemon", port: daemon.port };
  }
  await ensureDockDir(paths.dir);
  const before = await fileState(paths.settings);
  const store = new SettingsStore(paths.settings, { writer: "cli", ...(deps.now ? { now: deps.now } : {}) });
  await store.init();
  if (store.readOnly) throw new ConfigRefusal("settings-read-only", READ_ONLY);
  const writes: Array<Promise<void>> = [];
  if (change.profile) writes.push(store.setDaemonKeys(change.profile));
  if (change.bins) writes.push(store.setBins(change.bins));
  if (change.nodePath) writes.push(store.setNodePath(change.nodePath.value));
  if (change.tasks) writes.push(store.setTasks(change.tasks));
  const failed = (await Promise.allSettled(writes)).find((r): r is PromiseRejectedResult => r.status === "rejected");
  // Plik nowszej wersji pojawił się między odczytem a zapisem: SettingsStore odmówił zapisu.
  if (failed) throw failed.reason instanceof SettingsReadOnlyError ? new ConfigRefusal("settings-read-only", READ_ONLY) : failed.reason;
  if (store.readOnly) throw new ConfigRefusal("settings-read-only", READ_ONLY);
  const warnings = before === "corrupt"
    ? [{ code: "settings-corrupt-moved", message: "uszkodzony settings.json odłożono jako settings.json.bad-<czas>; zapisano nowy z tą zmianą" }]
    : [];
  return { config: await fileConfigView(store, paths.home), via: "file", restartRequired: change.cliKeys.length > 0, warnings };
}

export function classifyConfigError(e: unknown): ConfigCliError {
  if (e instanceof ConfigUsageError || e instanceof DockPathsError) return { kind: "usage", code: "usage", message: e.message, key: null, exitCode: 2 };
  if (e instanceof SettingsValidationError) return { kind: "usage", code: e.code, message: e.message, key: e.key, exitCode: 2 };
  if (e instanceof ConfigRefusal) return { kind: "refusal", code: e.code, message: e.message, key: null, exitCode: 2 };
  if (e instanceof SettingsReadOnlyError) return { kind: "refusal", code: "settings-read-only", message: READ_ONLY, key: null, exitCode: 2 };
  if (e instanceof ConfigIoError) return { kind: "io", code: e.code, message: e.message, key: null, exitCode: 1 };
  const err = e as NodeJS.ErrnoException | null;
  if (err && typeof err.code === "string" && /^E[A-Z0-9]+$/.test(err.code)) {
    return { kind: "io", code: err.code, message: typeof err.path === "string" ? `${err.code}: ${err.path}` : err.code, key: null, exitCode: 1 };
  }
  return { kind: "io", code: "unexpected", message: "nieoczekiwany błąd", key: null, exitCode: 1 };
}

// ── Wejście/wyjście i render ────────────────────────────────────────────────────────────────

export interface ConfigCliIo {
  /** Zapis na stdout; obietnica = dane oddane do systemu (przed `process.exit` w `main.ts`). */
  stdout(text: string): void | Promise<void>;
  stderr(text: string): void | Promise<void>;
  env: Readonly<Record<string, string | undefined>>;
}

const write = (stream: NodeJS.WriteStream) => (text: string) =>
  new Promise<void>((resolve) => { stream.write(text, () => resolve()); });

/** Wejście/wyjście procesu (`main.ts`). */
export function processConfigIo(): ConfigCliIo {
  return { stdout: write(process.stdout), stderr: write(process.stderr), env: process.env };
}

/** Wykonanie bez renderowania (testy i `configMain`). */
export async function runConfigCli(argv: ReadonlyArray<string>, io: Pick<ConfigCliIo, "env">, deps: ConfigCliDeps = {}): Promise<ConfigOutcome> {
  const out: ConfigOutcome = { action: null, config: null, restartRequired: false, via: null, keys: [], warnings: [], error: null, settings: null, port: null };
  try {
    const args = parseConfigArgs(argv);
    out.action = args.action;
    const paths = resolveDockPaths({ env: { ...io.env } });
    out.settings = paths.settings;
    let part: Partial<ConfigOutcome>;
    if (args.action === "get") part = await configGet(paths, deps);
    else {
      const change = parseConfigChange(args.pairs);
      out.keys = change.keys;
      part = await configSet(paths, change, deps);
    }
    return { ...out, ...part };
  } catch (e) {
    if (out.action === null) out.action = argv.includes("set") ? "set" : argv.includes("get") ? "get" : null;
    return { ...out, config: null, via: null, restartRequired: false, error: classifyConfigError(e) };
  }
}

export const configExitCode = (o: ConfigOutcome): number => o.error?.exitCode ?? 0;

/** Dokument `--json` (`schema: 1`, spec D5 §8.3; `action`, `keys`, `warnings`, `error.key` i `config.tasks` to dodatki). */
export function configJsonDocument(o: ConfigOutcome): Record<string, unknown> {
  return {
    schema: 1,
    command: "config",
    action: o.action,
    result: o.error ? (o.error.kind === "refusal" ? "refused" : "error") : "ok",
    exitCode: configExitCode(o),
    config: o.config,
    restartRequired: o.restartRequired,
    via: o.via,
    keys: o.keys,
    warnings: o.warnings,
    ...(o.error ? { error: { kind: o.error.kind, code: o.error.code, message: o.error.message, key: o.error.key } } : {}),
  };
}

export const renderConfigJson = (o: ConfigOutcome): string => JSON.stringify(configJsonDocument(o), null, 2) + "\n";

function binLine(key: string, b: { path: string | null; ok: boolean; source: string }): string {
  if (b.path === null) return `${key}=${b.source === "settings" ? "null   # wyłączony" : "   # brak (domyślna nie istnieje)"}`;
  return `${key}=${b.path}   # ${b.ok ? "wykonywalny" : "niewykonywalny albo brak pliku"}, ${b.source === "settings" ? "z settings.json" : "domyślna"}`;
}

/** Tekst dla człowieka: `get` → `klucz=wartość` (składnia `set`); wynik `set` bez wartości; błędy na stderr. */
export function renderConfigText(o: ConfigOutcome): { stdout: string; stderr: string } {
  const warn = o.warnings.map((w) => `ostrzeżenie: ${w.message}\n`).join("");
  if (o.error) {
    const e = o.error;
    const line = e.kind === "refusal" ? `ODMOWA: ${e.message}\n` : e.kind === "io" ? `BŁĄD: ${e.message}\n`
      : e.code === "invalid" || e.code === "range" ? `dockd config: zła wartość — ${e.message}\n` : `dockd config: ${e.message}\n`;
    return { stdout: "", stderr: warn + line + (e.code === "usage" ? CONFIG_USAGE : "") };
  }
  const c = o.config!;
  const source = o.via === "daemon" ? `demon na porcie ${o.port}` : `plik ${o.settings}`;
  if (o.action === "set") {
    const how = o.via === "daemon" ? "Zmieniono na żywo (demon)" : `Zapisano w ${o.settings}`;
    const restart = o.restartRequired ? " Zmiana zadziała po ponownym uruchomieniu demona." : "";
    return { stdout: `${how}: ${o.keys.join(", ")}.${restart}\n`, stderr: warn };
  }
  const lines = [
    `owner.name=${c.owner.name ?? ""}`,
    `language=${c.language}`,
    `voice.backend=${c.voice.backend}`,
    `voice.appleServerConsent=${c.voice.appleServerConsent}`,
    `voice.daemonTranscription=${c.voice.daemonTranscription}   # tylko do odczytu`,
    `routines.enabled=${c.routines.enabled}`,
    ...TASK_LIMIT_KEYS.map((k) => `tasks.${k}=${c.tasks ? c.tasks[k] : "?"}`),
    ...BIN_KEYS.map((k) => binLine(`bins.${k}`, c.bins[k])),
    `nodePath=${c.nodePath ?? "   # domyślny (node, którym uruchomiono dockd)"}`,
    `# źródło: ${source}`,
  ];
  return { stdout: lines.join("\n") + "\n", stderr: warn };
}

/** `dockd config …`: wynik na stdout/stderr, zwraca kod wyjścia (= `exitCode` w JSON). Tryb JSON rozpoznany
 *  przed parserem, więc także błąd użycia przy `--json` jest dokumentem JSON. */
export async function configMain(argv: ReadonlyArray<string>, io: Partial<ConfigCliIo> = {}, deps: ConfigCliDeps = {}): Promise<number> {
  const full: ConfigCliIo = { ...processConfigIo(), ...io };
  const outcome = await runConfigCli(argv, full, deps);
  if (argv.includes("--json")) await full.stdout(renderConfigJson(outcome));
  else {
    const text = renderConfigText(outcome);
    if (text.stdout) await full.stdout(text.stdout);
    if (text.stderr) await full.stderr(text.stderr);
  }
  return configExitCode(outcome);
}
