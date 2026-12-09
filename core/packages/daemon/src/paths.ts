/** Jedno źródło ścieżek demona tablicy (dockd) — krok 9.
 *
 *  Katalog bazowy ~/.modular-context/dock (0700). MC_DOCK_DIR przenosi tam WSZYSTKO, łącznie
 *  z rejestrem sesji, katalogiem roboczym sędziego i logiem, żeby smoke i testy nie dotykały
 *  prawdziwych plików. Bez MC_DOCK_DIR rejestr sesji zostaje wspólny z trybem embedded
 *  (~/.claude/mc-dock-sessions.json), więc pamięć sesji przetrwa przełączenie backendu.
 *  Pliki hooków (krok 10, tylko do odczytu przez doctor): MC_DOCK_CLAUDE_SETTINGS i
 *  MC_DOCK_CODEX_DIR (potem CODEX_HOME) przenoszą je w testach i E2E.
 *  Zadania (spec D1 v2 §4.2, §5.1): tasks.json, projects.json i katalog zrzutów captures/ leżą
 *  zawsze w <dir>, więc MC_DOCK_DIR przenosi je razem z resztą.
 *  Rutyny (spec D2 v2 §3.3, §5, R14): history.jsonl i routines.json też zawsze w <dir>.
 *  Hooki (spec D5 v2 §6.5, K0-01): launcher <dir>/dock-hook.sh, blokada hooks.lock, kopie backups/
 *  i install-state.json (ten sam plik co instalator Pythona); shim Node nie ma kopii w <dir> (czytany
 *  z bundla obok dockd.cjs), a stary shim Pythona to legacyShimPy/legacyShimPySha (nieużywany po
 *  `dockd hooks install`, zostaje na dysku do odinstalowania).
 *  Moduł bez efektów ubocznych (nic nie tworzy, nic nie czyta z dysku). */
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";

export const DOCK_LABEL = "com.modular-context.dock";
export const DOCK_PORT_DEFAULT = 47823;
/** Port furtki zdalnego dostępu (WP-REMOTE, plan Z16): stały, żeby komenda `tailscale serve` była jedna. */
export const DOCK_REMOTE_PORT_DEFAULT = 47824;
/** Multiplayer entrance port (experimental): fixed, so the `tailscale serve --https=8443` command is one. */
export const DOCK_PEER_PORT_DEFAULT = 47825;
/** Limit sun_path gniazda uniksowego na macOS (104 B z NUL-em). */
const SUN_PATH_MAX = 103;

export interface DockPaths {
  home: string;
  dir: string;
  /** true, gdy katalog pochodzi z MC_DOCK_DIR. */
  custom: boolean;
  port: number;
  /** Port furtki zdalnego dostępu (WP-REMOTE, Z16): MC_DOCK_REMOTE_PORT (1025..65535, różny od `port`) albo
   *  47824 przy katalogu domyślnym; przy MC_DOCK_DIR bez zmiennej null (furtka nie startuje: `no-port`). */
  remotePort: number | null;
  /** Multiplayer entrance: MC_DOCK_PEER_PORT (1025..65535, different from `port` and `remotePort`) or 47825 with the
   *  default directory; with MC_DOCK_DIR and no variable null (the entrance never opens). */
  peerPort: number | null;
  /** <dir>/multiplayer — Multiplayer state (0700, files 0600). */
  multiplayerDir: string;
  /** Claude Code transcripts read for Multiplayer answers: ~/.claude/projects; in a sandbox (MC_DOCK_DIR) <dir>/claude-projects,
   *  so a sandbox never reads the real transcripts. */
  multiplayerSessionsRoot: string;
  label: string;
  /** <dir>/daemon */
  bundleDir: string;
  /** <dir>/daemon/dockd.cjs */
  bundle: string;
  lock: string;
  socket: string;
  token: string;
  settings: string;
  state: string;
  /** <dir>/judge.json */
  judgeCache: string;
  /** custom ? <dir>/sessions.json : ~/.claude/mc-dock-sessions.json */
  sessionsRegistry: string;
  /** custom ? <dir>/judge-cwd : ~/.claude/mc-dock-judge */
  judgeCwd: string;
  /** custom ? <dir> : ~/Library/Logs/modular-context */
  logDir: string;
  log: string;
  launchdOut: string;
  launchdErr: string;
  /** ~/Library/LaunchAgents/<label>.plist */
  plist: string;
  // ── Hooki (krok 10; spec D5 v2 §6.5): pliki, które zapisuje `dockd hooks` i sprawdza doctor ──
  /** MC_DOCK_CLAUDE_SETTINGS albo ~/.claude/settings.json */
  claudeSettings: string;
  /** settings.local.json obok claudeSettings */
  claudeLocalSettings: string;
  /** MC_DOCK_CODEX_DIR, potem CODEX_HOME, potem ~/.codex */
  codexDir: string;
  /** <codexDir>/hooks.json (globalne hooki Codexa) */
  codexHooks: string;
  /** <codexDir>/config.toml (zatwierdzenia hooków w [hooks.state]) */
  codexConfig: string;
  /** <dir>/dock-hook.sh — launcher shima (polecenie `MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe …`; 0600). */
  hookLauncher: string;
  /** <dir>/hooks.lock — blokada zapisów `dockd hooks install|uninstall` (`open wx`, D5-16). */
  hooksLock: string;
  /** <dir>/backups — kopie plików ustawień i launchera przed zmianą (`<nazwa>-<sha8>-<czas>.bak`, 0700). */
  backups: string;
  /** <dir>/install-state.json — co utworzył instalator (wspólny format z hooks/install-dock-hooks.py). */
  installState: string;
  /** <dir>/dock-hook.py — stara kopia shima Pythona (instalator Pythona; nieużywana po `dockd hooks install`). */
  legacyShimPy: string;
  /** <dir>/dock-hook.sha256 — suma starej kopii shima Pythona. */
  legacyShimPySha: string;
  /** <dir>/audit — dziennik wysyłek do terminali input-YYYY-MM.jsonl (krok 11; 0700, pliki 0600). */
  audit: string;
  // ── Zadania POST /api/tasks (spec D1 v2 §5.1, §4.2) ──
  /** <dir>/tasks.json — magazyn zadań TaskStore (`version:1`, 0600). */
  tasks: string;
  /** <dir>/projects.json — rejestr projektów ProjectRegistry (`version:1`, 0600). */
  projects: string;
  /** <dir>/captures — zrzuty ekranu `<name>.png` od moduleONE.app (0700, pliki 0600, retencja 24 h). */
  captures: string;
  // ── Rutyny (spec D2 v2 §3.3–§3.4, §5, R14) ──
  /** <dir>/history.jsonl — historia poleceń RoutineHistory (append-only, 0600; odinstalowanie zawsze ją usuwa, R33). */
  history: string;
  /** <dir>/routines.json — magazyn RoutineStore (`version:1`, zapis atomowy, 0600). */
  routines: string;
  // ── Projekty agentów (WP-NOC K.8, K0-60) ──
  /** <dir>/agent-projects.json — nazwy projektów, grupy ręczne i przypisania sesji (`version:1`, 0600). */
  agentProjects: string;
}

export class DockPathsError extends Error {}

export interface ResolveDockPathsInput {
  env?: Record<string, string | undefined>;
  home?: string;
  label?: string;
}

/** Ścieżki demona z env (MC_DOCK_DIR, MC_DOCK_PORT), katalogu domowego i etykiety launchd. */
export function resolveDockPaths(input: ResolveDockPathsInput = {}): DockPaths {
  const env = input.env ?? {};
  const home = input.home ?? env.HOME ?? homedir();
  const rawDir = env.MC_DOCK_DIR?.trim();
  const custom = !!rawDir;
  const dir = custom ? resolve(rawDir!) : join(home, ".modular-context", "dock");
  let port = DOCK_PORT_DEFAULT;
  const rawPort = env.MC_DOCK_PORT?.trim();
  if (rawPort) {
    const n = Number(rawPort);
    if (!/^\d+$/.test(rawPort) || !Number.isInteger(n) || n < 1025 || n > 65535) {
      throw new DockPathsError(`MC_DOCK_PORT musi być liczbą całkowitą 1025..65535 (jest: ${rawPort.slice(0, 20)})`);
    }
    port = n;
  }
  let remotePort: number | null = custom ? null : DOCK_REMOTE_PORT_DEFAULT;
  const rawRemote = env.MC_DOCK_REMOTE_PORT?.trim();
  if (rawRemote) {
    const n = Number(rawRemote);
    if (!/^\d+$/.test(rawRemote) || !Number.isInteger(n) || n < 1025 || n > 65535) {
      throw new DockPathsError(`MC_DOCK_REMOTE_PORT must be an integer from 1025 to 65535 (got: ${rawRemote.slice(0, 20)})`);
    }
    if (n === port) throw new DockPathsError(`MC_DOCK_REMOTE_PORT must differ from the board port (${port})`);
    remotePort = n;
  } else if (remotePort === port) {
    // MC_DOCK_PORT=47824 przy katalogu domyślnym: furtka nie dzieli portu z tablicą — bez portu (`no-port`).
    remotePort = null;
  }
  let peerPort: number | null = custom ? null : DOCK_PEER_PORT_DEFAULT;
  const rawPeer = env.MC_DOCK_PEER_PORT?.trim();
  if (rawPeer) {
    const n = Number(rawPeer);
    if (!/^\d+$/.test(rawPeer) || !Number.isInteger(n) || n < 1025 || n > 65535) {
      throw new DockPathsError(`MC_DOCK_PEER_PORT must be an integer from 1025 to 65535 (got: ${rawPeer.slice(0, 20)})`);
    }
    if (n === port || n === remotePort) throw new DockPathsError("MC_DOCK_PEER_PORT must differ from the board and remote ports");
    peerPort = n;
  } else if (peerPort === port || peerPort === remotePort) {
    peerPort = null;
  }
  const label = input.label ?? DOCK_LABEL;
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(label)) throw new DockPathsError("nieprawidłowa etykieta launchd");
  // --label izoluje tylko nazwę plista: bez własnego katalogu i portu smoke nadpisałby prawdziwe
  // settings.json, bundel i lock oraz drugi job launchd stanąłby na porcie 47823.
  if (label !== DOCK_LABEL && (!custom || port === DOCK_PORT_DEFAULT)) {
    throw new DockPathsError(`--label wymaga MC_DOCK_DIR i MC_DOCK_PORT różnego od ${DOCK_PORT_DEFAULT}`);
  }
  const socket = join(dir, "host.sock");
  if (Buffer.byteLength(socket) > SUN_PATH_MAX) {
    throw new DockPathsError(`ścieżka gniazda za długa (${Buffer.byteLength(socket)} B > ${SUN_PATH_MAX} B, limit sun_path macOS): ${socket}`);
  }
  const logDir = custom ? dir : join(home, "Library", "Logs", "modular-context");
  const claudeSettings = env.MC_DOCK_CLAUDE_SETTINGS?.trim() ? resolve(env.MC_DOCK_CLAUDE_SETTINGS.trim()) : join(home, ".claude", "settings.json");
  const codexDir = env.MC_DOCK_CODEX_DIR?.trim() ? resolve(env.MC_DOCK_CODEX_DIR.trim())
    : env.CODEX_HOME?.trim() ? resolve(env.CODEX_HOME.trim()) : join(home, ".codex");
  const bundleDir = join(dir, "daemon");
  return {
    home, dir, custom, port, remotePort, peerPort, label,
    multiplayerDir: join(dir, "multiplayer"),
    multiplayerSessionsRoot: custom ? join(dir, "claude-projects") : join(home, ".claude", "projects"),
    bundleDir, bundle: join(bundleDir, "dockd.cjs"),
    lock: join(dir, "dockd.lock"),
    socket,
    token: join(dir, "host.token"),
    settings: join(dir, "settings.json"),
    state: join(dir, "state.json"),
    judgeCache: join(dir, "judge.json"),
    sessionsRegistry: custom ? join(dir, "sessions.json") : join(home, ".claude", "mc-dock-sessions.json"),
    judgeCwd: custom ? join(dir, "judge-cwd") : join(home, ".claude", "mc-dock-judge"),
    logDir,
    log: join(logDir, "dockd.log"),
    launchdOut: join(logDir, "dockd.stdout.log"),
    launchdErr: join(logDir, "dockd.stderr.log"),
    plist: join(home, "Library", "LaunchAgents", `${label}.plist`),
    claudeSettings,
    claudeLocalSettings: join(dirname(claudeSettings), "settings.local.json"),
    codexDir,
    codexHooks: join(codexDir, "hooks.json"),
    codexConfig: join(codexDir, "config.toml"),
    hookLauncher: join(dir, "dock-hook.sh"),
    hooksLock: join(dir, "hooks.lock"),
    backups: join(dir, "backups"),
    installState: join(dir, "install-state.json"),
    legacyShimPy: join(dir, "dock-hook.py"),
    legacyShimPySha: join(dir, "dock-hook.sha256"),
    audit: join(dir, "audit"),
    tasks: join(dir, "tasks.json"),
    projects: join(dir, "projects.json"),
    captures: join(dir, "captures"),
    history: join(dir, "history.jsonl"),
    routines: join(dir, "routines.json"),
    agentProjects: join(dir, "agent-projects.json"),
  };
}
