/** dockd run (krok 9): rdzeń tablicy jako osobny proces pod launchd.
 *
 *  Składa: lock jednej instancji → token hosta → settings.json → ProcTable → host.sock
 *  (HostRegistry z RemoteHost) → DockCore z deps demona (wszystko oparte na ProcTable, zero
 *  synchronicznego spawnu) → serwer HTTP z backoffem przy zajętym porcie. SIGTERM/SIGINT =
 *  łagodny stop (oczekujące decyzje dostają {}), usunięcie locka, gniazda i tokenu, exit 0.
 *  Pod aplikacją (`MC_DOCK_SUPERVISOR=stdin`, K0-03) koniec rury na stdin = ten sam stop
 *  z twardym limitem 1 s (nadzorca zniknął — bez sieroty na porcie), a AppleScript (Terminal.app,
 *  skok do iTerm, sonda TCC) idzie ramką `osa` do hosta moduleONE zamiast lokalnego osascript (K0-04).
 *  Nieobsłużony wyjątek = fatal.ts, exit 1 (launchd restartuje). */
import { serviceTelemetry, durationBucket, type TelemetryService } from "./telemetry/service";
import { serviceLogRing } from "./telemetry/feedback";
import { telemetryServerHooks } from "./telemetry/routes";
import { collectReportNames } from "./telemetry/agent-report";
import { SNAPSHOT_KEYS } from "./telemetry/snapshot";
import { noteSwallowed } from "./telemetry/counters";
import { createHash, randomBytes } from "node:crypto";
import { constants } from "node:fs";
import { access, chmod, lstat, mkdir, readFile, rename, stat, unlink, writeFile } from "node:fs/promises";
import { basename, join } from "node:path";
import type { Readable } from "node:stream";
import type { ConfigAccess, DockCoreDeps } from "./dock-core";
import { DockCore } from "./dock-core";
import { ClaudeAgentsSource, resolveClaudeBin } from "./core/claude-agents";
import { ClaudeCli } from "./core/claude-cli";
import { ClaudeVersionProbe } from "./claude-version";
import { ClaudeConnectionMonitor, offlineFlag } from "./core/connection";
import { DockSessionRegistry } from "./core/dock-sessions";
import { ProjectRegistry } from "./core/projects";
import { AgentProjects } from "./core/agent-projects";
import { AgentJudge } from "./core/judge";
import { Commander, type CommanderOptions } from "./core/commander";
import { CommanderVoice, VOICE_DEFAULT_FFMPEG, VOICE_DEFAULT_WHISPER, type VoiceOptions } from "./core/commander-voice";
import type { DockConfigBin } from "./core/dock-server";
import { tableDescendant } from "./core/terminal-input";
import { hostOfTable } from "./core/host-app";
import { TerminalApp } from "./terminal-app";
import { ProcTable } from "./proc-table";
import { HostRegistry } from "./hosts";
import { HostSocketServer } from "./host-socket";
import { HOST_TIMING } from "./host-wire";
import { daemonOsaRunner } from "./host-osa";
import { SettingsStore, importJudgeCache, type BinKey, type DockBins, type DockProfile } from "./settings-store";
import { acquireLock, releaseLock, type LockDeps } from "./lock";
import { DockLogger, errorClass, formatLogLine, hardenLogFiles, routeConsole, type LogFields } from "./logger";
import { installFatalHandlers } from "./fatal";
import { probeDaemon } from "./doctor";
import { MacBannerNotifier } from "./notify";
import { plistPathDirs } from "./launchd";
import type { DockPaths } from "./paths";
// WP-REMOTE: zdalny dostęp tylko w trybie demona (dock-core.ts nic z src/remote nie importuje).
import { Remote } from "./remote/remote";
import { AGENT_SWITCH, SupervisorFrameDecoder, type SupervisorFrame } from "./remote/supervisor-frames";
// Multiplayer (experimental, off by default): only with a supervisor on stdin, switched on only by its frame.
import { MultiplayerCore, type MultiplayerCoreOptions } from "./multiplayer/core";
import { LocalRoutes } from "./multiplayer/local-routes";
import { boardFlowHost } from "./multiplayer/board-host";
import { MultiplayerFlow } from "./multiplayer/flow";
import type { FlowHost } from "./multiplayer/host";
import { sanitizeVersion } from "./multiplayer/schema";
// Jedyne źródło wersji demona (WP1-A2, K0-14b): pole `version` z `packages/daemon/package.json`. esbuild wstawia
// do bundla tylko to pole (nazwany import JSON), więc `dist/dockd.cjs` nie czyta `package.json` w czasie działania.
import { version as PACKAGE_VERSION } from "../package.json";

/** Wersja demona `X.Y.Z` z `package.json` (numer budowy dokłada `make-app.sh`, WP3): `dockd.lock`, log
 *  `daemon.start` i `/api/health.daemon.version` (K0-08a). */
export const DOCKD_VERSION: string = PACKAGE_VERSION;

/** Options of the Multiplayer core in the real service. The key always comes from the app (`supervisor-only`):
 *  neither a custom MC_DOCK_DIR nor any environment variable loosens it; `sandbox` only allows test addresses.
 *  `version` (sent to the other side when pairing, shown at the pair): the app version from `MC_APP_VERSION`, which
 *  the app sets when it starts the service (`VERSION+build`); without it the version of this package. */
export function multiplayerCoreOptions(paths: Pick<DockPaths, "multiplayerDir" | "peerPort" | "custom">, log?: MultiplayerCoreOptions["log"],
  env: Record<string, string | undefined> = process.env): MultiplayerCoreOptions {
  const version = sanitizeVersion(env.MC_APP_VERSION) ?? DOCKD_VERSION;
  return { dir: paths.multiplayerDir, peerPort: paths.peerPort, sandbox: paths.custom, keyPolicy: "supervisor-only", version, ...(log ? { log } : {}) };
}
/** Kolejne próby bindu serwera HTTP (s); potem co 60 s. */
export const BIND_BACKOFF_S = [2, 4, 8, 16, 32, 60];
/** Bramka potomków ufa ProcTable najwyżej tyle ms (świeżość zapewnia refreshProcs przed bramką). */
const PROC_FRESH_MS = 3000;
/** Twardy limit łagodnego stopu po SIGTERM/SIGINT (ms). */
export const STOP_HARD_MS = 5000;
/** Twardy limit stopu po zniknięciu nadzorcy (`MC_DOCK_SUPERVISOR=stdin`, K0-03, D5-24): aplikacja
 *  uruchomiona ponownie czeka na zwolniony port i lock, a awaria nie może zostawić sieroty. */
export const SUPERVISOR_HARD_MS = 1000;
/** Po upływie twardego limitu najwyżej tyle ms na dopisanie logu; potem wyjście bez względu na wynik. */
const HARD_FLUSH_MS = 200;

/** Nadzorca demona z env. Tylko dokładne `stdin` (moduleONE.app trzyma rurę na stdin demona);
 *  brak zmiennej albo inna wartość = jak dziś (launchd, ręczne `dockd run`): stdin nieczytany —
 *  pod launchd to `/dev/null`, odczyt dałby natychmiastowy EOF i wyjście. */
export function supervisorMode(env: NodeJS.ProcessEnv): "stdin" | null {
  return env.MC_DOCK_SUPERVISOR === "stdin" ? "stdin" : null;
}

/** pid nadzorcy dla peer guard (`MC_DOCK_SUPERVISOR=stdin`): rodzic demona, o ile żyje (ppid > 1). */
export function supervisorPeerPid(ppid: number = process.ppid): number | null {
  return Number.isInteger(ppid) && ppid > 1 ? ppid : null;
}

export type SupervisorGone = "end" | "close" | "error";

/** Strażnik stdin (D5-24). Koniec rury — EOF, zamknięcie albo błąd strumienia; po awarii aplikacji
 *  jądro zamyka jej koniec, więc wychodzi na to samo — znaczy „nadzorcy nie ma”. Strumień w trybie
 *  płynącym bez słuchacza `data`: dane od nadzorcy przepadają, nic się nie buforuje. `onGone`
 *  najwyżej raz. Zwracana funkcja wyłącza strażnika; pusty słuchacz `error` zostaje, żeby późny
 *  błąd strumienia nie stał się wyjątkiem nieobsłużonym (fatal, exit 1). */
export function watchSupervisorStdin(stdin: Readable, onGone: (why: SupervisorGone) => void): () => void {
  let done = false;
  const fire = (why: SupervisorGone) => { if (done) return; done = true; onGone(why); };
  const onEnd = () => fire("end");
  const onClose = () => fire("close");
  stdin.on("end", onEnd);
  stdin.on("close", onClose);
  stdin.on("error", () => fire("error"));
  stdin.resume();
  // Strumień skończony, zanim strażnik go podpiął: zdarzenia już nie przyjdą — od razu.
  if (stdin.readableEnded || stdin.destroyed) queueMicrotask(() => fire(stdin.readableEnded ? "end" : "close"));
  return () => {
    done = true;
    stdin.off("end", onEnd);
    stdin.off("close", onClose);
  };
}

/** Obietnica `p` albo upływ `ms` — co pierwsze (bez odrzucenia). */
function settleWithin(p: Promise<unknown>, ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    const t = setTimeout(resolve, ms);
    t.unref?.();
    p.then(() => undefined, () => undefined).finally(() => { clearTimeout(t); resolve(); });
  });
}

/** Zapas na resztę stopu (lock, gniazdo, log) po zamknięciu telemetrii, w ms. */
const STOP_TAIL_MS = 150;

/** Kolejność stopu: najpierw magazyny na dysku (rutyny, dziennik, sesje), potem sieć. Wysyłka telemetrii
 *  dostaje tylko czas, który zostaje do `deadline`; niewysłane zdarzenia czekają w kolejce na dysku. */
export async function stopStoresThenTelemetry(
  core: { shutdown(): Promise<unknown> } | null,
  tel: { shutdown(): Promise<unknown> },
  deadline: number,
  now: () => number = Date.now,
): Promise<void> {
  if (core) await core.shutdown().catch(() => undefined);
  await settleWithin(tel.shutdown(), Math.max(0, deadline - now() - STOP_TAIL_MS));
}

export interface DaemonCoreDepsInput {
  paths: DockPaths;
  store: SettingsStore;
  table: ProcTable;
  registry: HostRegistry;
  log: (event: string, fields?: LogFields) => void;
  health?: NonNullable<DockCoreDeps["serverOptions"]>["health"];
  now?: () => number;
  /** Nadzorca z env (`supervisorMode`): `stdin` = osascript ramką `osa` przez host moduleONE (K0-04);
   *  brak/null = lokalny osascript jak dziś. */
  supervisor?: "stdin" | null;
  /** Katalogi sędziego i komendanta z działającego rdzenia (resolver projektów, K.1 krok 2). */
  neutral?: () => readonly (string | null | undefined)[];
}

export interface DaemonCoreDeps extends DockCoreDeps {
  claudeAgents: ClaudeAgentsSource;
  claudeBin: string | null;
  terminalApp: TerminalApp | null;
  /** Jeden getter profilu (K0-14, spec D5 §8.4) z settings.json — commander (WP1-B4), zadania (D1),
   *  rutyny (D2); każdy czyta go przy każdym użyciu. */
  profile: () => DockProfile;
  /** GET/POST /api/config na żywo (pisarz `daemon`). */
  config: ConfigAccess;
  /** Wersja Claude Code dla `/api/health.claude` (spec D5 v2 §9.3, WP1-C8): fasada nad jedną instancją
   *  `ClaudeCli` demona (K0-19a) — zadania i `POST /api/tasks/rescan` (WP1-D7/D8) biorą `claudeVersion.cli`. */
  claudeVersion: ClaudeVersionProbe;
  /** Monitor połączenia demona (jedna instancja dla `DockCore`, rutyn i `/api/health.net`); `MC_DOCK_OFFLINE=1`
   *  wyłącza sondę sieci (K0-39a: `online: null`, `reason: "offline-flag"`, zero żądań). */
  connection: ClaudeConnectionMonitor;
  /** Runda nocna (WP-NOC K.1, K.8): rejestr przypiętych folderów (`projects.json`, dotąd nikt go nie tworzył)
   *  i projekty agentów (`agent-projects.json`); `runDaemon` ładuje je przed startem rdzenia. */
  projects: AgentProjects;
}

async function isExecutableFile(path: string): Promise<boolean> {
  try {
    await access(path, constants.X_OK);
    return (await stat(path)).isFile();
  } catch { return false; }
}

/** Pierwszy wykonywalny `codex` z PATH plista (jak doctor); null = brak. */
export async function codexDefaultBin(home: string): Promise<string | null> {
  for (const dir of plistPathDirs(home)) if (await isExecutableFile(join(dir, "codex"))) return join(dir, "codex");
  return null;
}

/** Binarka codex dla spawn (WP-NOC K.5) i silnika Glauki: `bins.codex` z settings.json (gdy wykonywalna), inaczej z PATH plista. */
export async function resolveCodexBin(bins: DockBins, home: string): Promise<string | null> {
  if (bins.codex) return (await isExecutableFile(bins.codex)) ? bins.codex : null;
  return codexDefaultBin(home);
}

/** Binarki dla GET /api/config (spec D5 §8.4; tylko do odczytu): ścieżka, której użyje runtime —
 *  claude rozwiązany przy starcie (`null` w settings = wyłączony), whisper/ffmpeg jak CommanderVoice
 *  (brak albo `null` → ścieżka domyślna), codex pierwszy wykonywalny z PATH plista (jak doctor).
 *  Bez spawnu, bez *Sync. */
export async function configBins(bins: DockBins, claudeBin: string | null, home: string): Promise<Record<BinKey, DockConfigBin>> {
  const probe = async (path: string | null, source: DockConfigBin["source"]): Promise<DockConfigBin> =>
    ({ path, ok: path ? await isExecutableFile(path) : false, source });
  return {
    claude: bins.claude !== undefined ? await probe(bins.claude, "settings") : await probe(claudeBin, "default"),
    codex: bins.codex ? await probe(bins.codex, "settings") : await probe(await codexDefaultBin(home), "default"),
    whisper: bins.whisper ? await probe(bins.whisper, "settings") : await probe(VOICE_DEFAULT_WHISPER, "default"),
    ffmpeg: bins.ffmpeg ? await probe(bins.ffmpeg, "settings") : await probe(VOICE_DEFAULT_FFMPEG, "default"),
  };
}

/** SHA-256 bundla `dockd.cjs`, z którego działa proces (K0-08a: Stan porównuje demona z bundlem
 *  aplikacji). `null` poza bundlem (testy, źródła) albo przy błędzie odczytu. Liczone raz przy starcie. */
export async function dockdBundleSha256(file: string | undefined): Promise<string | null> {
  if (!file || basename(file) !== "dockd.cjs") return null;
  try { return createHash("sha256").update(await readFile(file)).digest("hex"); }
  catch { return null; }
}

/** Opcje głosu Glauki w demonie (spec D5 v2 §8.5b, K0-14c; WP1-B4): ścieżki whisper/ffmpeg z `bins` (zmiana
 *  po restarcie, jak dziś), a `language` (`-l` whispera) i `voice.backend` (`available()`) jako gettery
 *  `settings.json` czytane przy każdym wywołaniu — `POST /api/config` działa bez restartu. */
export function daemonVoiceOptions(store: Pick<SettingsStore, "language" | "voice">, bins: DockBins): VoiceOptions {
  return {
    ...(bins.ffmpeg ? { ffmpeg: bins.ffmpeg } : {}), ...(bins.whisper ? { whisper: bins.whisper } : {}),
    language: () => store.language, backend: () => store.voice.backend,
  };
}

/** Katalog dziennika pracy Glauki (WP-GLAUKA-ROZMOWA §2.1): `<MC_DOCK_DIR>/journal` albo `~/.modular-context/journal`. */
export function journalDirFor(paths: Pick<DockPaths, "custom" | "dir" | "home">): string {
  return paths.custom ? join(paths.dir, "journal") : join(paths.home, ".modular-context", "journal");
}

/** Deps DockCore w demonie: host = HostRegistry, ścieżki z DockPaths, binarki z settings.json,
 *  hostOf/isLiveDescendant/refreshProcs z ProcTable (bez `ps` na żądanie). */
export function buildDaemonCoreDeps(i: DaemonCoreDepsInput): DaemonCoreDeps {
  const { paths, store, table, registry } = i;
  const now = i.now ?? Date.now;
  const bins: DockBins = store.bins;
  const claudeBin = bins.claude === null ? null : resolveClaudeBin(bins.claude);
  // Te same funkcje co domyślne w DockCore (embedded) — jedna implementacja na ProcTable.
  const hostOf = hostOfTable(() => table);
  const isLiveDescendant = tableDescendant(() => table, now, PROC_FRESH_MS);
  const terminalApp = process.platform === "darwin" ? new TerminalApp({ log: i.log, run: daemonOsaRunner(i.supervisor ?? null, registry) }) : null;
  // Jeden getter profilu (K0-14) dla rdzenia, Glauki (prompt, `capabilities.voice`), zadań i rutyn.
  const profile = () => store.profile();
  // Jedna instancja Claude Code demona (K0-19a): `/api/health.claude`, zadania D1 i detektor rutyn.
  const claudeCli = new ClaudeCli({ bins: () => store.bins, home: paths.home, now, log: i.log });
  // Projekty agentów (WP-NOC K.1, K.8): rejestr przypięć z D1 (K0-24) + nazwy, grupy i przypisania.
  const projects = new AgentProjects({
    file: paths.agentProjects, home: paths.home, exclude: [paths.dir],
    registry: new ProjectRegistry(paths.projects, { home: paths.home, exclude: [paths.dir], log: i.log }),
    neutral: () => [paths.judgeCwd, ...(i.neutral?.() ?? [])],
    now, log: i.log,
  });
  // codex dla spawn: rozwiązany w tle (bez *Sync); do tego czasu dostawcą jest tylko claude.
  let codexBin: string | null = null;
  void resolveCodexBin(bins, paths.home).then((b) => { codexBin = b; }, () => undefined);
  return {
    host: registry,
    port: paths.port,
    persistence: store,
    judgeCacheFile: paths.judgeCache,
    sessionStatePath: paths.state,
    codexDir: paths.codexDir,
    registry: new DockSessionRegistry({ file: paths.sessionsRegistry }),
    claudeAgents: new ClaudeAgentsSource({ bin: claudeBin }),
    claudeBin,
    procTable: table,
    hostOf,
    isLiveDescendant,
    refreshProcs: () => table.refresh(),
    terminalApp,
    auditDir: paths.audit,
    // R3 C1 (kontrakt R3 §5): <dockDir>/r3 — księga końców workflowów (C1) i stan superagenta (C2).
    r3StateDir: join(paths.dir, "r3"),
    // WP-GLAUKA-ROZMOWA §2.1: dziennik pracy obok katalogu demona (~/.modular-context/journal); MC_DOCK_DIR przenosi go do <dir>/journal.
    journalDir: journalDirFor(paths),
    glaukaSettings: { get: () => store.glauka, set: (patch) => store.setGlauka(patch) },
    glaukaModels: { get: () => store.glaukaModels, set: (patch) => store.setGlaukaModels(patch) },
    // Opcje z rdzenia (karty, wspólny licznik, model czytania) plus neutralny katalog wywołań.
    judgeFactory: (b, cache, o) => new AgentJudge(b, cache, 60, 2, { ...(o ?? {}), dir: paths.judgeCwd }),
    commanderFactory: (o: CommanderOptions) => new Commander({
      ...o,
      profile,
      voice: new CommanderVoice(daemonVoiceOptions(store, bins)),
    }),
    serverOptions: {
      mode: "daemon", ...(i.health ? { health: i.health } : {}),
      peerLog: i.log,
      // Pod aplikacją: klient o pidzie nadzorcy (= proces aplikacji, rodzic demona) nie jest oceniany po env
      // odziedziczonym z powłoki, z której ją otwarto. `process.ppid` czytany na żywo: po
      // zniknięciu aplikacji = 1 → bez wyjątku (a demon i tak kończy się ≤ SUPERVISOR_HARD_MS).
      ...(i.supervisor === "stdin" ? { peerSupervisorPid: supervisorPeerPid } : {}),
    },
    // Sonda sieci (HEAD api.anthropic.com co 30 s); MC_DOCK_OFFLINE=1 wyłącza (testy integracyjne, piaskownice, VM; K0-39a).
    connection: new ClaudeConnectionMonitor({ offline: offlineFlag(process.env) }),
    // Banery (krok 12); MC_DOCK_NOTIFY=0 wyłącza (testy, E2E w piaskownicy).
    notifier: process.env.MC_DOCK_NOTIFY === "0" ? null : new MacBannerNotifier({ log: i.log }),
    // Dźwięk alarmu obserwowanego agenta (runda focus, K0-55): /usr/bin/afplay w tle. MC_DOCK_NOTIFY=0 albo
    // MC_DOCK_SOUND=0 wycisza (testy, piaskownice); undefined = domyślny odtwarzacz rdzenia.
    ...(process.env.MC_DOCK_NOTIFY === "0" || process.env.MC_DOCK_SOUND === "0" ? { alarmSound: null } : {}),
    log: i.log,
    onStartError: (port, e) => i.log("server.start-failed", { port, code: errorClass(e) }),
    profile,
    projects,
    codexBin: () => codexBin,
    // Silnik Glauki bez Claude Code (`codex exec`); MC_DOCK_OFFLINE=1 (testy, piaskownice, VM) go nie uruchamia.
    glaukaCodexBin: () => offlineFlag(process.env) ? null : codexBin,
    // Pod aplikacją osascript idzie ramką `osa` do hosta moduleONE: Terminal.app działa tylko, gdy ten host jest podłączony.
    ...(i.supervisor === "stdin" ? { terminalSpawnAvailable: () => registry.osaHost() !== null } : {}),
    // Sonda startuje w runDaemon (po zbudowaniu deps); `bins.claude === null` = bez spawnu (K0-19a, K0-37).
    claudeVersion: new ClaudeVersionProbe(claudeCli),
    // Rutyny (spec D2 v2 §9.2, WP1-E10): `routines.enabled` z sekcji demona (brak klucza = wyłączone, K0-13a),
    // historia i magazyn w <dir>, detektor w katalogu sędziego, env `claude -p` z powłoki logowania (K0-03a).
    routines: {
      files: { history: paths.history, store: paths.routines },
      enabled: () => store.routinesEnabled,
      claude: claudeCli,
      env: (bin) => claudeCli.loginEnv.childEnv(bin),
      judgeCwd: paths.judgeCwd,
      home: paths.home,
      exclude: [paths.dir],
    },
    config: {
      get: async () => ({
        owner: store.owner, language: store.language, voice: store.voice, routines: store.routines,
        bins: await configBins(store.bins, claudeBin, paths.home),
        nodePath: store.nodePath,
      }),
      set: (patch) => store.setProfile(patch),
    },
  };
}

/** Podmienia child_process.*Sync na pułapkę (MC_DOCK_SYNC_TRIPWIRE=1, testy integracyjne):
 *  każde wywołanie loguje `sync-spawn` i rzuca. Bundel cjs rozwiązuje import w chwili wywołania. */
export function installSyncTripwire(log: (event: string, fields?: LogFields) => void): void {
  const cp = require("node:child_process") as Record<string, unknown>;
  // Nazwy składane w locie: zapadka sync-spawn.test.ts grepuje źródła po pełnych nazwach.
  for (const name of ["execFile", "exec", "spawn"].map((n) => `${n}Sync`)) {
    cp[name] = () => { log("sync-spawn", { fn: name }); throw new Error("synchronous spawn is forbidden in dockd"); };
  }
}

export interface RunDaemonOptions {
  exit?: (code: number) => void;
  lockDeps?: LockDeps;
  /** Kopia logu na stderr (uruchomienie ręczne). */
  mirror?: (line: string) => void;
  backoffS?: number[];
  /** Nie przekierowuj console.* do loggera (testy w procesie). */
  keepConsole?: boolean;
}

async function ensureDir(dir: string): Promise<string | null> {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const st = await lstat(dir);
  if (st.isSymbolicLink() || !st.isDirectory()) return "symlink";
  if (typeof process.getuid === "function" && st.uid !== process.getuid()) return "owner";
  if ((st.mode & 0o077) !== 0) await chmod(dir, 0o700);
  return null;
}

async function writeSecret(path: string, value: string): Promise<void> {
  const tmp = `${path}.${process.pid}.tmp`;
  await writeFile(tmp, value, { mode: 0o600 });
  await chmod(tmp, 0o600);
  await rename(tmp, path);
}

/** Pętla życia demona. Rozwiązuje się kodem wyjścia (wołający robi process.exit). */
export async function runDaemon(paths: DockPaths, opts: RunDaemonOptions = {}): Promise<number> {
  const exit = opts.exit ?? ((code: number) => process.exit(code));
  process.umask(0o077);
  try {
    const bad = await ensureDir(paths.dir);
    if (bad) { process.stderr.write(`dockd: katalog ${paths.dir} odrzucony (${bad})\n`); return 1; }
    await mkdir(paths.logDir, { recursive: true, mode: 0o700 });
  } catch (e) {
    process.stderr.write(`dockd: nie można przygotować katalogu (${errorClass(e)})\n`);
    return 1;
  }
  await hardenLogFiles({ logDir: paths.logDir, files: [paths.log, paths.launchdOut, paths.launchdErr], ownDir: !paths.custom });
  const logger = new DockLogger(paths.log, { mirror: opts.mirror });
  // Telemetry listens to the log (tap.ts): line names from a closed list and a few fields checked against fixed sets.
  let telemetry: TelemetryService | null = null;
  // The last 200 lines also stay in memory for a problem report (filtered and scrubbed before anyone sees them).
  const log = (event: string, fields?: LogFields) => {
    logger.log(event, fields);
    try { serviceLogRing.push(formatLogLine(new Date(), event, fields)); } catch {}
    telemetry?.tap(event, fields);
  };
  // console.warn sędziego/SessionStore → klasy zdarzeń w dockd.log (rotowanym), nie pliki launchd.
  const restoreConsole = opts.keepConsole ? () => undefined : routeConsole(log);
  if (process.env.MC_DOCK_SYNC_TRIPWIRE === "1") installSyncTripwire(log);

  const instanceId = randomBytes(8).toString("hex");
  const startedAt = Date.now();
  const lock = await acquireLock(paths.lock, { pid: process.pid, startedAt, instanceId, port: paths.port, version: DOCKD_VERSION }, opts.lockDeps)
    .catch((e) => { log("lock.error", { code: errorClass(e) }); return null; });
  if (!lock) { restoreConsole(); await logger.flush(); return 1; }
  if (!lock.ok) {
    log("lock.busy", { holder: lock.holder?.pid ?? null });
    restoreConsole();
    await logger.flush();
    return 0;
  }
  const supervisor = supervisorMode(process.env);
  log("daemon.start", { pid: process.pid, version: DOCKD_VERSION, port: paths.port, custom: paths.custom, supervisor });
  // Strażnik nadzorcy od zdobycia locka (D5-24). Koniec rury przed startem serwera (aplikacja padła
  // w trakcie uruchamiania) = stop bez próby bindu; potem stop z twardym limitem SUPERVISOR_HARD_MS.
  let requestStop: ((signal: string, hardMs: number) => void) | null = null;
  let supervisorGone = false;
  // WP-REMOTE §5.2: ramki nadzorcy (NDJSON) na tej samej rurze. Słuchacz `data` podpięty PRZED strażnikiem
  // (który robi resume) — nic nie przepada; strażnik dalej sam decyduje o końcu rury. Ramki sprzed startu
  // rdzenia czekają w buforze (najwyżej 64; nadmiar odrzucany jako klasa w logu).
  let remote: Remote | null = null;
  const earlyFrames: SupervisorFrame[] = [];
  if (supervisor === "stdin") {
    const decoder = new SupervisorFrameDecoder((frame) => {
      if (remote) remote.accept(frame);
      else if (earlyFrames.length < 64) earlyFrames.push(frame);
      else log("remote.frame.dropped", { why: "early-buffer" });
    }, (why) => log("remote.frame.skipped", { why }));
    process.stdin.on("data", (chunk: Buffer) => {
      try { decoder.push(chunk); } catch (e) { log("remote.frame.error", { code: errorClass(e) }); }
    });
  }
  const unwatchSupervisor = supervisor === "stdin"
    ? watchSupervisorStdin(process.stdin, (why) => {
        log("supervisor.gone", { why });
        if (requestStop) requestStop("supervisor-gone", SUPERVISOR_HARD_MS);
        else supervisorGone = true;
      })
    : () => undefined;

  // Od teraz posiadamy lock (a za chwilę gniazdo): ścieżka awaryjna je sprząta.
  let socketOwned = false;
  const uninstallFatal = installFatalHandlers({
    log: paths.log,
    owned: () => [paths.lock, ...(socketOwned ? [paths.socket] : [])],
    exit,
    telemetry: () => (telemetry ? (kind, e) => telemetry?.fatal(kind, e) : null),
  });

  const token = randomBytes(32).toString("hex");
  await writeSecret(paths.token, token);
  const store = new SettingsStore(paths.settings, { log });
  await store.init();
  const dockdSHA256 = await dockdBundleSha256(process.argv[1]);
  const table = new ProcTable();
  table.start();
  await table.refresh();
  // Karencja po zerwaniu hosta (HOST-IDLE): wiersze p:… przeżywają krótki reconnect.
  const registry = new HostRegistry({ log, graceMs: HOST_TIMING.graceMs });

  let core: DockCore | null = null;
  let bindTimer: ReturnType<typeof setTimeout> | null = null;
  let bindAttempt = 0;
  let starting = false;
  let stopping = false;
  /** Hello przyszło w trakcie trwającej próby bindu: jeśli się nie uda, następna od razu. */
  let retryNow = false;
  const backoff = opts.backoffS ?? BIND_BACKOFF_S;

  const tryStart = async (): Promise<void> => {
    if (!core || core.running || starting || stopping) return;
    starting = true;
    try {
      const ok = await core.start();
      table.start(); // DockCore przy nieudanym starcie zatrzymuje tabelę; demon jej potrzebuje (pid hosta).
      if (ok) { bindAttempt = 0; log("server.listening", { port: core.port ?? paths.port }); return; }
    } finally { starting = false; }
    if (stopping) return;
    const delay = retryNow ? 0 : backoff[Math.min(bindAttempt, backoff.length - 1)];
    retryNow = false;
    bindAttempt++;
    log("server.retry", { inS: delay });
    bindTimer = setTimeout(() => { bindTimer = null; void tryStart(); }, delay * 1000);
    bindTimer.unref?.();
  };

  const socket = new HostSocketServer({
    path: paths.socket,
    token: Buffer.from(token, "utf8"),
    procTable: table,
    registry,
    daemonInstanceId: instanceId,
    httpPort: () => core?.port ?? paths.port,
    log,
    onHello: (frame) => {
      void (async () => {
        if (frame.app === "obsidian" && await store.seed(frame.settingsSeed)) await core?.reloadPersisted();
        if (await importJudgeCache(frame.pluginDir, paths.judgeCache)) {
          log("judge.imported");
          await core?.reloadPersisted();
        }
      })().catch((e) => { noteSwallowed("hello.followup"); log("hello.followup-failed", { code: errorClass(e) }); });
      // Host czeka na tablicę: przy niedziałającym serwerze próbujemy od razu (zerujemy backoff).
      if (core && !core.running) {
        bindAttempt = 0;
        if (starting) retryNow = true;
        else {
          if (bindTimer) { clearTimeout(bindTimer); bindTimer = null; }
          void tryStart();
        }
      }
    },
  });
  try {
    await socket.listen();
    socketOwned = true;
  } catch (e) {
    log("socket.listen-failed", { code: errorClass(e) });
    unwatchSupervisor();
    table.stop();
    await releaseLock(paths.lock, instanceId);
    uninstallFatal();
    restoreConsole();
    await logger.flush();
    return 1;
  }

  const deps = buildDaemonCoreDeps({
    paths, store, table, registry, log, supervisor, neutral: () => core?.neutralDirs() ?? [],
    health: {
      info: () => ({
        daemon: { pid: process.pid, instanceId, version: DOCKD_VERSION, dockdSHA256, startedAt },
        hosts: registry.size,
        hostList: registry.hosts(),
        tcc: { terminal: deps.terminalApp?.lastTcc ?? null },
        claude: deps.claudeVersion.info(),
        // K0-39a: stan sondy sieci (jak `/api/agents.net` bez `stalled`); przy MC_DOCK_OFFLINE=1 `online: null` + `reason`.
        net: deps.connection.health(),
      }),
      // Profil (linie `profil` i `voice.wav`, bez imienia) i fasada Claude Code (`claude.version`, `claude.auth`,
      // `claude.flags`) — spec D5 v2 §8.5d, K0-22c (WP1-B4).
      probe: (deep) => probeDaemon({
        paths, bins: store.bins, claudeBin: deps.claudeBin, feed: deps.claudeAgents, instanceId,
        hosts: () => registry.hosts(), listening: () => !!core?.running,
        terminalApp: deps.terminalApp,
        profile: deps.profile(), routinesEnabled: store.routinesEnabled, claudeVersion: deps.claudeVersion,
      }, deep),
    },
  });
  await deps.projects.load();
  // WP-REMOTE: autorytet w pamięci + furtka (osobny http.Server). Bez nadzorcy na stdin furtka nigdy nie startuje
  // (`no-supervisor`); trasa GET /api/remote/sync odpowiada wtedy 503.
  const multiplayer = supervisor === "stdin"
    ? new MultiplayerCore(multiplayerCoreOptions(paths, log))
    : null;
  // Telemetry: token from the build config; an empty token, the build channel or MC_DOCK_DIR close the fuse, and then
  // there is neither a queue nor a sender. The switch state arrives only by app frame.
  const tel = serviceTelemetry({
    home: paths.home, dockDir: paths.custom ? paths.dir : null, env: process.env, serviceVersion: DOCKD_VERSION, log,
    features: () => [...(store.routinesEnabled ? ["routines"] : []), ...(multiplayer?.enabled ? ["multiplayer"] : [])],
    // Report snapshot: the app's change log and closed-list state (frames to the app host of the supervisor), the
    // agents switch and Multiplayer pairs as role + state only. snapshot.ts keeps only values from the schema lists.
    snapshot: async () => {
      const host = core?.agentAppHost(deps.serverOptions?.peerSupervisorPid?.() ?? null) ?? null;
      const read = async (keys: readonly string[]) => {
        if (!host) return {};
        const r = await host.app("app.read", { keys: [...keys] }, 1500).catch(() => null);
        return r && r.ok ? r.value.values : {};
      };
      const log = host ? await host.app("app.log", {}, 1500).catch(() => null) : null;
      const appValues = { ...await read(SNAPSHOT_KEYS.base), ...await read(SNAPSHOT_KEYS.late) };
      let peers: { role: string; state: string }[] = [];
      try {
        peers = (multiplayer?.trust?.list() ?? []).map((p) => {
          const v = multiplayer!.peerView(p) as { role?: unknown; state?: unknown };
          return { role: String(v.role), state: String(v.state) };
        });
      } catch { peers = []; }
      return {
        agentChanges: log && log.ok ? log.value.entries : [],
        appValues, agentsSwitch: AGENT_SWITCH.enabled,
        multiplayer: multiplayer ? { gate: multiplayer.gateStatus, peers } : null,
      };
    },
    claudeCliVersion: () => deps.claudeVersion.info()?.version ?? null,
    // Known names the report text scrubber turns into <name>: the name from settings, project labels, group names,
    // session titles and folder names of the agents on the board, and Multiplayer names (this Mac, pairs, logins).
    names: () => collectReportNames({
      owner: () => store.owner.name,
      groups: () => deps.projects.store.groups(),
      projects: () => deps.projects.registry?.list() ?? [],
      agents: () => core?.list() ?? [],
      multiplayer: () => (multiplayer ? { displayName: multiplayer.displayName, selfLogin: multiplayer.selfLogin, peers: multiplayer.trust?.list() ?? [] } : null),
    }),
  });
  telemetry = tel;
  remote = new Remote({ remotePort: paths.remotePort, auditDir: paths.audit, supervisor: supervisor === "stdin", log,
    onTelemetry: (raw) => { tel.acceptStateFrame(raw); },
    // The key frame holds a secret: only the outcome class is logged (inside `acceptKeyFrame`).
    onTelemetryKey: (raw) => { tel.acceptKeyFrame(raw); },
    onMultiplayer: (raw) => { void multiplayer?.acceptFrame(raw).catch(() => log("mp.frame.error")); },
    // The key frame holds a private key: only the outcome class is logged (inside `acceptKey`), never the object.
    onMultiplayerKey: (raw) => { void multiplayer?.acceptKey(raw).catch(() => log("mp.key.error")); },
    // The phone is told that a person waits (name and kind only) and answers nothing: the decision stays on the Mac.
    people: () => multiplayer?.peopleAsks() ?? [] });
  const mpRoutes = multiplayer ? new LocalRoutes(multiplayer) : null;
  // Multiplayer flow: the host is the board core, created below; until then there are no sessions to offer.
  let mpHost: FlowHost | null = null;
  const sessionsRoot = paths.multiplayerSessionsRoot;
  const hostNow = (): FlowHost | null => (mpHost ??= core ? core.multiplayerHost(sessionsRoot) : null);
  const mpFlow = multiplayer && mpRoutes ? new MultiplayerFlow(multiplayer, boardFlowHost({
    host: hostNow,
    servingSince: () => core?.servingSince ?? null,
    // A new Codex task for another person's request: the binary from settings or the service's PATH (never the request).
    codexBin: () => resolveCodexBin(store.bins, paths.home),
    // Etap 2: past sessions the agent that answers others may learn from (only in the projects the person ticked).
  }), { log, sessionsRoot }) : null;
  if (mpFlow && mpRoutes) {
    mpFlow.install(mpRoutes);
    mpRoutes.originOf = (sid) => mpFlow.originOf(sid);
    mpRoutes.controlOf = (sid) => mpFlow.controlOf(sid);
    mpRoutes.runs = () => mpFlow.mpRuns();
  }
  deps.serverOptions = { ...deps.serverOptions, remote: remote.serverHooks, ...(mpRoutes ? { multiplayer: mpRoutes } : {}),
    ...(mpFlow ? { agentServiceRoots: () => [...mpFlow.codexTaskPids(), ...mpFlow.superagentPids()] } : {}),
    telemetry: telemetryServerHooks(tel),
    // `modularos report` and `modularos mark`: reports and setup-flow events go through the telemetry service.
    agent: { ...(deps.serverOptions?.agent ?? {}),
      // Etap 4, `/ask` from the terminal: the Multiplayer side and the outside sends under way (InputService).
      ...(mpFlow ? { askBridge: () => (multiplayer?.enabled ? mpFlow.askBridge() : null) } : {}),
      inputBusy: (sid: string) => core?.input.sendingTo(sid) === true,
      reports: {
      refresh: () => tel.refreshSnapshot(),
      prepare: (i) => tel.agentReportPrepare(i),
      commit: (t) => tel.agentReportCommit(t),
      flow: (event, props) => tel.emitFlow(event, props),
      modes: tel.guideModes,
    } } };
  for (const frame of earlyFrames.splice(0)) remote.accept(frame);
  core = new DockCore(deps);
  if (mpFlow) core.input.setPeerGrants(mpFlow.grants);
  // WP-REMOTE fala 2: rodzaje koperty telefonu nad rdzeniem (null, dopóki serwer tablicy nie działa).
  remote.attachCore(() => core?.remoteApi() ?? null);
  void deps.claudeVersion.start();
  tel.start();
  tel.emit("service_started", { supervised: supervisor === "stdin" });

  return await new Promise<number>((resolve) => {
    /** Łagodny stop; po `hardMs` wyjście bez względu na stan (lock i gniazdo przejmie następny
     *  start: martwy pid w locku, `listen()` usuwa stare gniazdo). Limit obejmuje zapis logu. */
    const shutdown = async (signal: string, hardMs = STOP_HARD_MS) => {
      if (stopping) return;
      stopping = true;
      const stopStarted = Date.now();
      unwatchSupervisor();
      log("daemon.stop", { signal });
      const hard = setTimeout(() => {
        log("daemon.stop-timeout", { signal, ms: hardMs });
        void settleWithin(logger.flush(), HARD_FLUSH_MS).then(() => resolve(0));
      }, hardMs);
      hard.unref?.();
      try {
        if (bindTimer) clearTimeout(bindTimer);
        bindTimer = null;
        await socket.close().catch(() => undefined);
        // Furtka pierwsza: zamknięte gniazdo, zerwane połączenia, autorytet wymazany z pamięci.
        await remote?.close().catch(() => undefined);
        mpFlow?.stop();
        await multiplayer?.close().catch(() => undefined);
        tel.emit("service_stopped", { reason: signal === "SIGTERM" || signal === "SIGINT" ? "signal" : "stop", uptime: durationBucket(Date.now() - startedAt) });
        await stopStoresThenTelemetry(core, tel, stopStarted + hardMs);
        table.stop();
        await unlink(paths.socket).catch(() => undefined);
        socketOwned = false;
        await unlink(paths.token).catch(() => undefined);
        await releaseLock(paths.lock, instanceId);
        log("daemon.exit", { code: 0 });
      } finally {
        uninstallFatal();
        restoreConsole();
        await logger.flush();
        clearTimeout(hard);
        resolve(0);
      }
    };
    requestStop = (signal, hardMs) => void shutdown(signal, hardMs);
    process.once("SIGTERM", () => void shutdown("SIGTERM"));
    process.once("SIGINT", () => void shutdown("SIGINT"));
    if (supervisorGone) void shutdown("supervisor-gone", SUPERVISOR_HARD_MS);
    else void tryStart();
  });
}
