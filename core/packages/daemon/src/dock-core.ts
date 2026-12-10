/** DockCore — rdzeń tablicy agentów w trybie embedded (krok 8).
 *
 *  Przejmuje cały dawny „klej" z main.ts pluginu: składanie wierszy tablicy z faktów
 *  hosta terminali + `claude agents` + transkryptów + nadzorcy, plan i wysyłkę nudge,
 *  retry, wiadomości Glauki (commander), wznawianie, fokus, archiwum i ustawienia.
 *  Implementuje DockServerHooks, więc serwer tablicy dostaje go wprost.
 *
 *  Host terminali (TerminalHost z @mc/shared) dostarcza wyłącznie fakty i operacje,
 *  które sam umie sprawdzić; bramki stanu (CLI, transkrypt, sędzia, połączenie,
 *  drzewo procesów) zostają tutaj. Wysyłka jest dwufazowa: typeText → bramka
 *  rdzenia → submit — Enter nie przechodzi przez zmianę stanu między fazami.
 *
 *  Krok 11: każda wysyłka tekstu (retry, nudge, Glauka, POST /api/terminal/send) idzie przez
 *  InputService (input-service.ts) — mutex, limity, audyt, `confirmed`. Fokus i wznowienie sesji
 *  poza hostem korzystają z Terminal.app (terminal-app.ts).
 *
 *  Zero *Sync w całym demonie (zapadka sync-spawn.test.ts): hostOf i bramka potomków liczą na
 *  migawce ProcTable (hostOfTable, tableDescendant) — także w trybie embedded. */
import { randomBytes, randomUUID } from "node:crypto";
import { access, mkdir, readFile as fsReadFile, realpath as fsRealpath, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import {
  NUDGE_DELAY_MS, NUDGE_DENY, NUDGE_MAX_CHARS, SPAWN_PROMPT_MAX, SPAWN_RATE, validVerifiedText,
  type AgentProjectRef, type HostCap, type HostCmdArgs, type HostCmdValue, type HostOpenResult, type HostSendMode, type HostTerminalFact,
  type ProjectRow, type SpawnCaps, type SpawnRequest, type SpawnResult, type TerminalHost,
} from "@mc/shared";
import {
  startDockServer, applyDockSettingsPatch, sanitizeDockSettings, DOCK_SETTINGS_DEFAULTS,
  type DockAgent, type DockBoardSettings, type DockConnection, type DockFocusResult, type DockGroup,
  type DockConfigState, type DockConfigView,
  type DockMasterSettings, type DockResumeResult, type DockServerHandle, type DockServerHooks,
  type DockServerOptions, type DockSettingsPatch, type DockClient,
} from "./core/dock-server";
import { CodexSessionMonitor } from "./codex-session-monitor";
import { AGENT_HOOK_PIDS, type HookPids } from "./core/agent-verdict";
import { ClaudeAgentsSource, PromptsSinceCache, resolveClaudeBin, transcriptPath, type ClaudeAgentInfo, type TranscriptInfo } from "./core/claude-agents";
import { DockSessionRegistry, type DockSessionRecord } from "./core/dock-sessions";
import { workArchiveFor, type WorkArchive } from "./core/work-archive";
import { AgentJudge, type AgentJudgeOptions, type JudgeCalls, type JudgeVerdict } from "./core/judge";
import { CardStore, cardForView, cardId, cleanField, emptyCard, factsOnly, type CardView } from "./core/agent-card";
import { codexPromptsSince } from "./core/codex-transcript";
import { looksPrivate, projectName, shortSid } from "./core/glauka-prompts-sources";
import { autopilotDirFor } from "./core/glauka-files";
import { GlaukaModels, glaukaModelsRoute, type GlaukaModelPatch, type GlaukaModelSettings } from "./core/glauka-model";
import { focusHost as realFocusHost, hostClient, hostOfTable, type HostApp } from "./core/host-app";
import { appClass, CLAUDE_BUNDLE_ID, CODEX_BUNDLE_ID, codexThreadUrl, isCodexDesktop, JUMP_WAIT_DEFAULT, openBundle, openUrl, waitSteps, type JumpReason, type JumpWait } from "./core/agent-jump";
import { WorkflowReader } from "./core/workflows";
import {
  buildDockAgent, buildCodexDockAgent, cardTabName, dedupeClaudeAgents, finalizeDockAgents, isCliPlaceholder, isFallbackDockName, workflowHolds,
  type DockTerminalFacts,
} from "./core/dock-model";
import { ClaudeConnectionMonitor } from "./core/connection";
import { tableDescendant } from "./core/terminal-input";
import { Commander, type CommanderAction, type CommanderOptions } from "./core/commander";
import { FocusController, FocusError, defaultAlarmPlayer, defaultKill, type CloseTarget, type FocusClosing, type FocusState } from "./core/focus";
import type { CommanderActionsOutcome } from "./core/dock-server";
import { phoneGlauka, type RemoteGlauka } from "./core/glauka-phone-core";
import { dockTabs, type DockTab, type DockTabsView } from "./core/dock-tabs";
import { awayWatched, computeMine, isCardAgent, isEmptyTerminal, isMineRow, pickTabRow, PinError, tidyTargets, urgencyCompare, type MineView, type PinFlags, type RowPinFlags } from "./core/mine";
import { buildGroups, DotsSourcePicker, mainEligibleFor, memberProjectCount, type DotsSource, type FilterView, type GroupsView } from "./core/groups";
import type { FollowGroupJump } from "./core/follow-routes";
import {
  activeFollow, FollowError, FollowStore, followView, followedViaOf, FOLLOW_MIGRATE_PENDING_MS, migrateFollow, parseFollowTarget,
  sanitizeFollow, type FollowEntry, type FollowView,
} from "./core/follow";
import { DISMISS_GRACE_MS, effectiveTidyRules, TidyBook, TidyError, type TidyRules } from "./core/tidy";
import { RetryingWriter } from "./core/retrying-writer";
import { shortTurnApplies, workflowTurnMs, type InterruptSource } from "./core/attention";
import { SessionStore } from "./session-store";
import { ProcTable, agentOf, type ProcInfo } from "./proc-table";
import type { CliSessionInfo, SessionRec } from "./state";
import { OwnerIdleSampler, readHidIdleMs } from "./owner-idle";
import { MacBannerNotifier, NoticeController, type Notifier } from "./notify";
import { errorClass, type LogFields } from "./logger";
import { CODEX_CONFIRM_MS, InputAudit, InputService, type InputCaller, type InputReason, type InputResult, type InputStatus, type ResolvedTarget, type SessionView } from "./input-service";
import { attachCommand, resumeCommand, spawnCommand, TerminalApp, type TerminalAppLike } from "./terminal-app";
import { ProjectError, type AgentProjects } from "./core/agent-projects";
import { SpawnRateLimiter, guideSpawnMode, type SpawnRequestMode } from "./core/spawn";
import type { PeerInfo } from "./core/peer-guard";
import { defaultDockProfile, SettingsReadOnlyError, type DockProfile, type ProfilePatch } from "./settings-store";
import { RoutineService, type RoutineClaude, type RoutineServiceOptions } from "./core/routines";
// R3 C1 (kontrakt R3 §6): skupienie, końce workflowów, krótka tura (S7), karta powrotu.
import { TurnClock } from "./core/turn-clock";
import { FocusModeError, FocusModeStore, focusModeView, FOCUS_MODE_MAX, type FocusModeEntry, type FocusModeView } from "./core/focus-mode";
import { WorkflowEndLedger, WORKFLOW_SEEN_PROMPT_MS, type WorkflowEnd } from "./core/workflow-ends";
import { AwayTracker, type AwayView } from "./core/away";
import type { Env } from "./core/login-env";
import { R3Bridge } from "./core/r3-bridge";
import { Journal, JournalRecorder, PROMPT_BY_WINDOW_MS, type JournalBy, type RecorderRow } from "./core/journal";
import { JournalReader, fallbackLabel, type BackfillSession, type BackfillSources } from "./core/journal-backfill";
import { codexLastPrompt, gitCommitsSince, humanPromptVerdict, readTail, turnResults, type ExecGit } from "./core/journal-results";
import { rowQuestionOf } from "./core/glauka-context";
import type { GlaukaJournalHooks } from "./core/dock-server";
import type { DraftSource, FlowHost, FlowSession } from "./multiplayer/host";
import { readTurnFromTranscript } from "./multiplayer/answer-reader";
import { readLiveFromTranscript } from "./multiplayer/live-tap";
import type { AppHost } from "./hosts";

/** R3 C1 (S3): prompt najpóźniej tyle po wyniku automatycznej wysyłki to jeszcze jej prompt (hook UserPromptSubmit). */
const AUTO_PROMPT_WINDOW_MS = 5_000;
/** Ostatnie czytanie karty po końcu sesji czeka najwyżej tyle, potem wpis powstaje z tego, co karta już wie. */
const WORK_LAST_READ_MS = 90_000;
/** Glauka's send to a Codex session: typing plus waiting for the new turn, ms. The app waits 10 s for the send route
 *  (`GlaukaDraftRoute.send`), so the answer, also "typed, no new turn", arrives with 1.5 s to spare. */
export const CODEX_SEND_BUDGET_MS = CODEX_CONFIRM_MS + 1_500;

export const DOCK_DEFAULT_PORT = 47823;

/** Persystencja ustawień tablicy (data.json pluginu). */
export interface DockSettingsPersistence {
  load(): Promise<Record<string, unknown>>;
  /** read-modify-write TYLKO tych kluczy. */
  save(fields: Record<string, unknown>): Promise<void>;
}

/** Profil demona dla GET/POST /api/config (K0-14, spec D5 §8.4); podaje go wyłącznie daemon.ts. */
export interface ConfigAccess {
  /** Stan z settings.json i binarki — bez `voice.daemonTranscription`, które zna commander rdzenia. */
  get(): Promise<DockConfigState>;
  /** Zapis łatki na żywo (pisarz `daemon`, `SettingsStore.setProfile`); działa od następnego użycia. */
  set(patch: ProfilePatch): Promise<void>;
}

/** Rutyny w demonie (spec D2 v2 §9.2, R20; WP1-E10): pliki, włącznik i zależności, których rdzeń nie ma
 *  sam. Usługa (`RoutineService`) powstaje w `start()` po Glauce wyłącznie przy `serverOptions.mode === "daemon"`. */
export interface DockRoutinesDeps {
  /** `paths.history`, `paths.routines`. */
  files: { history: string; store: string };
  /** `routines.enabled` z sekcji demona (`SettingsStore.routinesEnabled`; brak klucza = wyłączone, K0-13a). */
  enabled: () => boolean;
  /** Resolver Claude Code demona (`ClaudeCli`, K0-19a); brak = binarka z chwili startu, bez sygnału logowania. */
  claude?: RoutineClaude;
  /** Env `claude -p` detektora (`LoginEnv.childEnv`, K0-03a). */
  env?: (bin: string) => Promise<Env>;
  /** Katalog roboczy detektora bez sędziego (`paths.judgeCwd`); z sędzią = `judge.dir` (ten sam). */
  judgeCwd?: string;
  /** `$HOME` (`paths.home`). */
  home?: string;
  /** Katalogi wykluczone z projektów rutyn poza listą D1 (`paths.dir`). */
  exclude?: readonly string[];
  /** Tylko testy: własna fabryka usługi (atrapa wywołania modelu, timery). */
  create?: (o: RoutineServiceOptions) => RoutineService;
}

/** Źródło `claude agents --json` + transkryptów (ClaudeAgentsSource albo atrapa w testach). */
export type ClaudeFeed = Pick<ClaudeAgentsSource, "list" | "transcript" | "start" | "stop" | "ok" | "lastSuccessAt">
  & { /** Start udanego przebiegu CLI (ClaudeAgentsSource); brak = lastSuccessAt. */ lastSnapshotAt?: number };
type JudgeLike = Pick<AgentJudge, "dir" | "get" | "isJudging" | "want" | "stats" | "stop"> & {
  reloadCache?(): void;
  /** Karty agentów (null = bez kart). */
  readonly cards?: CardStore | null;
  refresh?: AgentJudge["refresh"];
  readInfo?: AgentJudge["readInfo"];
};
type ConnectionLike = Pick<ClaudeConnectionMonitor, "start" | "stop" | "snapshot">;

export interface DockCoreDeps {
  host: TerminalHost;
  port?: number;
  persistence: DockSettingsPersistence;
  /** <vault>/<manifest.dir>/dock-judge.json; null = bez nadzorcy. */
  judgeCacheFile: string | null;
  /** Migawka stanu sesji z hooków (np. ~/.modular-context/dock/state.json); null = bez zapisu. */
  sessionStatePath?: string | null;
  /** Lokalny indeks i JSONL Codexa; brak = bez monitora (embedded/testy). */
  codexDir?: string;
  now?: () => number;
  serverOptions?: DockServerOptions;
  /** Błąd startu (nie anulowanie) — plugin pokazuje Notice. */
  onStartError?: (port: number, error: unknown, info: { stopped: boolean }) => void;
  // wstrzykiwane w testach, domyślnie prawdziwe:
  claudeAgents?: ClaudeFeed;
  /** Proces, który uruchomił hook → sesja (polecenie `modularos`); brak = wspólne `AGENT_HOOK_PIDS`. */
  hookPids?: Pick<HookPids, "sidOf">;
  procTable?: ProcTable;
  sessions?: SessionStore;
  registry?: DockSessionRegistry;
  workflows?: Pick<WorkflowReader, "runsFor">;
  connection?: ConnectionLike;
  /** Ścieżka CLI claude dla nadzorcy i Glauki; undefined = resolveClaudeBin(). */
  claudeBin?: string | null;
  judgeFactory?: (bin: string | null, cache: string, opts?: AgentJudgeOptions) => JudgeLike | null;
  /** Plik sesji Claude Code (karta agenta); domyślnie `~/.claude/projects/…/<sid>.jsonl`. */
  transcriptFile?: (cwd: string, sid: string) => string;
  /** Neutralny katalog wywołań czytania agentów; domyślnie `~/.claude/mc-dock-judge`. */
  judgeDir?: string;
  commanderFactory?: (o: CommanderOptions) => Commander | null;
  ownerIdle?: () => Promise<number | null>;
  isLiveDescendant?: (pid: number, ancestor: number) => boolean;
  hostOf?: (pid: number) => HostApp;
  focusHost?: (h: HostApp, terminalApp?: TerminalAppLike | null) => boolean | Promise<boolean>;
  /** KLIK (16.11): ponawianie skoku w karencji hosta (domyślnie 3 s co 250 ms) i otwieranie linku/aplikacji Codexa
   *  (`open <url>`, `open -b`). Testy wstrzykują atrapy — żadnego `open` w testach. */
  jumpWait?: JumpWait;
  openUrl?: (url: string) => Promise<boolean>;
  openBundle?: (bundleId: string) => Promise<boolean>;
  fs?: { exists(p: string): Promise<boolean>; isDir(p: string): Promise<boolean> };
  startServer?: typeof startDockServer;
  /** Odliczanie nudge (domyślnie NUDGE_DELAY_MS); krótsze tylko w testach. */
  nudgeDelayMs?: number;
  /** Codex: confirmation window of a send (default CODEX_CONFIRM_MS) and the whole budget of Glauka's send (default
   *  CODEX_SEND_BUDGET_MS); shorter only in tests. */
  codexConfirmMs?: number;
  codexSendBudgetMs?: number;
  /** Demon (krok 9): świeża tabela procesów przed każdą bramką wysyłki — claude, który wyszedł
   *  przed chwilą, nie może dalej uchodzić za potomka PTY. Embedded: brak (bramka bez zmian). */
  refreshProcs?: () => Promise<void>;
  /** Banery (krok 12): undefined = MacBannerNotifier na macOS (no-op gdzie indziej), null = wyłączone. */
  notifier?: Notifier | null;
  /** Log klas zdarzeń (demon: dockd.log); embedded: brak. */
  log?: (event: string, fields?: LogFields) => void;
  /** Terminal.app (krok 11): undefined = TerminalApp na macOS (null gdzie indziej), null = wyłączone
   *  (testy — żaden osascript). Fokus i otwieranie okien działają zawsze; wysyłka tylko z flagą. */
  terminalApp?: TerminalAppLike | null;
  /** Katalog audytu wysyłek (<dockDir>/audit); null/brak = bez zapisu (testy nie piszą do HOME). */
  auditDir?: string | null;
  /** Jeden getter profilu właściciela (K0-14, spec D5 §8.4: `deps.profile()`), czytany przy każdym
   *  użyciu (commander, zadania D1, rutyny D2). Demon: settings.json; brak (embedded) = domyślny. */
  profile?: () => DockProfile;
  /** GET/POST /api/config — tylko demon; brak (embedded) = trasy odpowiadają 501. */
  config?: ConfigAccess;
  /** Rutyny (WP1-E10) — tylko demon; brak/null = bez rutyn (embedded, testy). */
  routines?: DockRoutinesDeps | null;
  // ── Runda focus (WP-FOCUS F1) ──
  /** Dźwięk alarmu: undefined = /usr/bin/afplay w tle (macOS, nigdy pod `node --test`), null = bez dźwięku. */
  alarmSound?: (() => void) | null;
  /** Sygnał do potwierdzonego procesu agenta; undefined = process.kill. Testy zawsze wstrzykują atrapę. */
  killProcess?: (pid: number, signal: "SIGTERM" | "SIGKILL") => void;
  /** Okres zegara alarmu (ms, domyślnie 1500; 0 = bez zegara — tylko przegląd przy GET /api/agents). */
  focusTickMs?: number;
  /** Karencja zamknięcia i odstęp SIGTERM → SIGKILL (ms, domyślnie 5000 i 5000); krótsze tylko w testach. */
  closeGraceMs?: number;
  killAfterMs?: number;
  // ── Runda nocna (WP-NOC K.1–K.5; K0-60…K0-62, K0-65) ──
  /** Projekty agentów (rejestr + agent-projects.json). Brak/null = bez projektów, spawn i interrupt: trasy 501,
   *  `/api/agents` bez nowych pól (tryb embedded i testy parzystości). */
  projects?: AgentProjects | null;
  /** Binarka codex (spawn przez Terminal.app, `spawn.providers`); getter — demon rozwiązuje ją w tle. */
  codexBin?: () => string | null;
  /** Codex jako silnik Glauki, gdy nie ma Claude Code (rozmowa, szkice, notatki, doradcy, karty); brak = bez silnika Codexa. */
  glaukaCodexBin?: () => string | null;
  /** Droga Terminal.app działa teraz (demon pod aplikacją: podłączony host moduleONE). Brak = jest terminalApp. */
  terminalSpawnAvailable?: () => boolean;
  /** Katalog domowy z folderem przewodnika (tryb startu `guideSpawnMode`); brak = katalog domowy procesu. Testy. */
  guideHome?: () => string;
  /** Wersja Claude Code znana usłudze; brak = pole `claude.version` z `serverOptions.health`. Testy. */
  guideClaudeVersion?: () => string | null;
  /** Okno „człowiek pisał” przy przerwaniu tury (ms, domyślnie 1500). */
  interruptQuietMs?: number;
  // ── R3 C1 (kontrakt R3 §5, §6) ──
  /** Katalog stanu rundy 3 (`<dockDir>/r3`, 0700): księga końców workflowów (C1) i stan superagenta (C2).
   *  Brak/null = tylko w pamięci (tryb embedded, testy). */
  r3StateDir?: string | null;
  // ── WP-GLAUKA-ROZMOWA (§2, §5.6) ──
  /** Katalog dziennika pracy (`~/.modular-context/journal` albo `<MC_DOCK_DIR>/journal`); brak/null = bez dziennika
   *  i bez Glauki w planie (tryb embedded, testy). */
  journalDir?: string | null;
  /** Sekcja `glauka` settings.json (`journal`); brak = dziennik zawsze włączony, bez zapisu ustawienia. */
  glaukaSettings?: { get(): { journal: boolean }; set(patch: { journal?: boolean }): Promise<void> } | null;
  /** `glauka.models` settings.json (model i wysiłek rozmowy i czytania); brak = wartości domyślne w pamięci procesu. */
  glaukaModels?: { get(): GlaukaModelSettings; set(patch: GlaukaModelPatch): Promise<void> } | null;
  /** Strefa dnia roboczego (testy); brak = strefa Maca. */
  journalTimeZone?: string;
  /** `git` dla commitów tury (testy wstrzykują atrapę). */
  journalGit?: ExecGit;
}

/** Host z trasowaniem spawn/keys po możliwościach (HostRegistry demona). */
interface SpawnRoutingHost {
  spawnHosts(): { hostId: string; label: string }[];
  spawnOn(hostId: string, req: HostCmdArgs["spawn"]): Promise<HostOpenResult | null>;
  capsFor(termId: string): HostCap[];
  sendKey(req: HostCmdArgs["keys"]): Promise<HostCmdValue["keys"]>;
  /** UX1 P1 (opcjonalne: starsze atrapy hostów go nie mają). */
  appFor?(termId: string): string | null;
}
const isRoutingHost = (h: unknown): h is SpawnRoutingHost =>
  !!h && typeof (h as SpawnRoutingHost).spawnHosts === "function" && typeof (h as SpawnRoutingHost).spawnOn === "function"
  && typeof (h as SpawnRoutingHost).capsFor === "function";

interface PlannedNudge {
  key: string;
  cwd: string;
  text: string;
  fireAt: number;
  /** Terminal z chwili planu — nudge trafia tam, nawet gdy zmieni się kolejność liści. */
  termId: string;
  timer: ReturnType<typeof setTimeout>;
}

/** data.json pluginu → ustawienia tablicy (bez zmian względem dawnego TerminalPlugin.readDockSettings). */
export function readDockSettings(data: Record<string, any>): DockBoardSettings {
  return sanitizeDockSettings({
    ambientAfterMs: data.dockAmbientAfterMs, fluxAmbient: data.dockFluxAmbient,
    theme: data.dockTheme, accent: data.dockAccent, tone: data.dockTone, watermark: data.dockWatermark,
    companion: data.dockCompanion, pet: data.dockPet, list: data.dockList, laneWindow: data.dockLaneWindow, clock: data.dockClock, notify: data.dockNotify,
    terminalAppSend: data.dockTerminalAppSend, alarmSound: data.dockAlarmSound, glauka: data.dockGlauka,
    attentionMinTurnMs: data.dockAttentionMinTurnMs, mineHideAfterMs: data.dockMineHideAfterMs, awayAfterMs: data.dockAwayAfterMs,
    tidy: data.dockTidy, dotsSource: data.dockDotsSource,
  });
}

/** Ustawienia tablicy → klucze dock* w data.json (tylko te). */
export function dockSettingsToData(s: DockBoardSettings): Record<string, unknown> {
  return {
    dockAmbientAfterMs: s.ambientAfterMs, dockFluxAmbient: s.fluxAmbient, dockTheme: s.theme, dockAccent: s.accent,
    dockTone: s.tone, dockWatermark: s.watermark, dockCompanion: s.companion, dockPet: s.pet, dockList: { ...s.list },
    dockLaneWindow: s.laneWindow, dockClock: s.clock, dockNotify: s.notify, dockTerminalAppSend: s.terminalAppSend,
    dockAlarmSound: s.alarmSound, dockGlauka: s.glauka, dockAttentionMinTurnMs: s.attentionMinTurnMs,
    dockMineHideAfterMs: s.mineHideAfterMs, dockAwayAfterMs: s.awayAfterMs, dockTidy: { ...(s.tidy ?? {}) },
    dockDotsSource: s.dotsSource,
  };
}

/** Klucze data.json, które zmienia łatka (pola obecne w `patch`), z wartościami z `next`. */
export function dockSettingsPatchData(next: DockBoardSettings, patch: DockSettingsPatch): Record<string, unknown> {
  const full = dockSettingsToData(next);
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(patch)) {
    if (v === undefined) continue;
    const key = `dock${k[0]!.toUpperCase()}${k.slice(1)}`;
    if (key in full) out[key] = full[key];
  }
  return out;
}

export function readDockMaster(data: Record<string, any>): DockMasterSettings {
  return { judge: data.dockJudge !== false, nudges: data.dockNudges === true };
}

const ROW_RE = /^p:(\d+):(\d+)$/;

/** Opcje skoku do terminala (POST /api/focus, /api/focus-tab, tablica, menu paska). */
type FocusOpts = { mayOpen?: () => Promise<boolean>; open?: boolean; onApp?: (app: string) => void; resume?: boolean; onReason?: (r: JumpReason) => void };
/** Ślad jednego skoku do dziennika `focus.jump` (klasy, bez id). */
interface JumpTrace { kind: "p" | "c" | "codex"; reason: JumpReason | null; app: string | null; waits: number }

/** Getter włącznika bez wyjątku (wyjątek = wyłączone). */
function safeBool(get: () => boolean): boolean {
  try { return get() === true; } catch { return false; }
}

/** WP-REMOTE (plan §3 p. 3): wąskie API rdzenia dla furtki telefonu (`src/remote/api.ts`). Typ zdefiniowany tutaj,
 *  strukturalnie — dock-core.ts nic z `src/remote` nie importuje (bundel wtyczki nie wciąga furtki). Tekst promptu
 *  wchodzi wyłącznie przez `send` (InputService, nadawca `remote`); `widget` nigdy nie pisze do terminala. */
export interface RemoteCoreApi {
  /** Ciało GET /api/agents jak przy `monitor=1` (bez `viewer.touch`). */
  agents(): Record<string, unknown> & { now: number; agents: DockAgent[] };
  widget(path: "/api/answer" | "/api/permission", body: Record<string, unknown>, peer: PeerInfo): Promise<{ status: number; body: Record<string, unknown> }>;
  viewerLease(viewerId: string, ready: boolean): void;
  /** Bramki InputService na sucho z limitami nadawcy `remote`. */
  inputStatus(id: string): InputStatus | null;
  send(req: { id: string; text: string; mode: "line" | "commander" }, peer: PeerInfo): Promise<InputResult>;
  /** „Stop turn” (Esc): wynik zamiast wyjątku ProjectError. */
  interrupt(id: string, peer: PeerInfo): Promise<{ ok: true; key: "esc" } | { ok: false; status: number; error: string }>;
  ownerIdleMs(): number | null;
  /** Każda zmiana magazynu stanu sesji (hooki); zwraca wypięcie. */
  onSessionChange(cb: () => void): () => void;
  /** Telefon K1: plik sesji wiersza żywego albo zakończonego (ścieżkę sprawdza furtka); null = nieznany wiersz. */
  sessionFile?(id: string): { provider: "claude" | "codex"; sid: string | null; path: string | null; ended: boolean; endedAt: number | null; name: string } | null;
  /** Telefon K1: zakończone sesje z rejestru, niezależnie od ustawienia „Show closed sessions”. */
  closedSessions?(): DockAgent[];
  /** Telefon, etap I: wiersze schowane gestem (księga `tidy`) i wiersze z zaplanowanym zamknięciem (okno Undo). */
  closeInfo?(): { tidied: Set<string>; closing: Set<string> };
  /** Telefon, etap I: to samo `focus.close` co `POST /api/close` (zero nowego mechanizmu kończenia procesów). */
  close?(ids: string[], opts: { confirm?: boolean; partial?: boolean }, peer: PeerInfo):
    Promise<{ ok: true; closing: { closeId: string; ids: string[]; at: number } | null; skipped: { id: string; error: string }[] } | { ok: false; status: number; error: string }>;
  undoClose?(closeId: string): boolean;
  /** Telefon, etap I: „×” z Maca (`POST /api/dismiss`) i jego cofnięcie. */
  dismiss?(id: string, peer: PeerInfo): Promise<{ ok: true } | { ok: false; status: number; error: string }>;
  undismiss?(id: string): boolean;
  /** Glauka na telefonie: ta sama instancja co trasy Maca (rozmowa, kolejka szkiców, karty, archiwum); null = bez Glauki. */
  glauka?(): RemoteGlauka | null;
}

export class DockCore implements DockServerHooks {
  private readonly deps: DockCoreDeps;
  readonly r3 = new R3Bridge();
  private readonly host: TerminalHost;
  private readonly now: () => number;
  private readonly hostOf: (pid: number) => HostApp;
  private readonly focusHostApp: (h: HostApp, terminalApp?: TerminalAppLike | null) => boolean | Promise<boolean>;
  private readonly refreshProcs: () => Promise<void>;
  private readonly terminalApp: TerminalAppLike | null;
  /** Jedna ścieżka wysyłki tekstu do terminali (krok 11). */
  readonly input: InputService;
  /** Ścieżka CLI claude z chwili startu (resume/attach w nowym oknie Terminal.app). */
  private bin: string | null = null;
  private readonly isLiveDescendant: (pid: number, ancestor: number) => boolean;
  private readonly fs: { exists(p: string): Promise<boolean>; isDir(p: string): Promise<boolean> };
  private readonly idle: OwnerIdleSampler;
  private readonly conn: ConnectionLike;

  private gen = 0;
  private server: DockServerHandle | null = null;
  private servingAt: number | null = null;
  private claudeAgents: ClaudeFeed | null = null;
  /** Tury za kartą (stany „stale” i „reading”) z pamięcią według pliku sesji i kursora. */
  private behindCache = new PromptsSinceCache();
  private codexBehindCache = new PromptsSinceCache(64, codexPromptsSince);
  private codexSessions: CodexSessionMonitor | null = null;
  private registry: DockSessionRegistry | null = null;
  private workflows: Pick<WorkflowReader, "runsFor"> | null = null;
  private judge: JudgeLike | null = null;
  private commanderInst: Commander | null = null;
  /** Model i wysiłek Glauki: wspólne dla rozmowy (Commander) i czytania agentów (AgentJudge). */
  readonly glaukaModelState: GlaukaModels;
  /** Magazyn stanu sesji z hooków — DockServerHooks.sessions (ustawiany przed startem serwera). */
  sessions?: SessionStore;
  /** Tabela procesów — DockServerHooks.procTable (ustawiana przed startem serwera). */
  procTable?: ProcTable;
  /** Usługa rutyn — DockServerHooks.routines (serwer czyta ją leniwie przy każdym hooku); tylko demon. */
  routines: RoutineService | null = null;

  private masterState: DockMasterSettings = { judge: true, nudges: false };
  private settingsState: DockBoardSettings = { ...DOCK_SETTINGS_DEFAULTS, list: { ...DOCK_SETTINGS_DEFAULTS.list } };
  /** Rows the board swiped away: hidden while the row still sits in that group. */
  private archived = new Map<string, DockGroup>();
  /** Board taps per agent id — a completed agent tapped after it finished reads as seen (idle). */
  private seen = new Map<string, number>();
  /** Supervisor replies waiting for their countdown, per board id. */
  private nudges = new Map<string, PlannedNudge>();
  /** `${sid}|${state}` already nudged or stopped — the same state is never nudged twice. */
  private nudgeDone = new Set<string>();
  private nudgeLog = new Map<string, { text: string; at: number }>();
  private retried = new Set<string>();
  /** Session ids a board Resume is opening right now. */
  private resuming = new Set<string>();
  /** sid-y, dla których właśnie otwieramy okno `claude attach` (blokada podwójnego kliknięcia). */
  private attaching = new Set<string>();
  /** Odpięcie NoticeController od SessionStore (krok 12). */
  private unsubscribeNotices: (() => void) | null = null;
  /** Obserwacja, alarm i zamykanie (runda focus); nowa instancja przy każdym start(). */
  private focus: FocusController;
  /** WP-FOLLOW-CUSTOMIZE: jeden zbiór śledzonych (`dockFollow`) zamiast pinezek, dzwonków, skupienia tabów i „Watch”. */
  private readonly follow = new FollowStore();
  /** Zapis `dockFollow` w tle: nieudany wraca po chwili, licznik w /api/health (`stores.follow`). */
  private readonly followWriter = new RetryingWriter({
    write: () => this.deps.persistence.save({ dockFollow: this.follow.toData() }),
    onError: (e) => this.deps.log?.("follow.save-failed", { code: errorClass(e) }),
    permanent: (e) => e instanceof SettingsReadOnlyError,
  });
  /** Migracja „Watch” wierszy `p:…` (§2.4): czekają na pierwszy przegląd, w którym wiersz ma sesję. */
  private followPending: { rowId: string; at: number }[] = [];
  private followPendingSince = 0;
  /** Żywe pozycje Follow (≤ 5, kolejność `at`) z ostatniego przeglądu i sesje z żywym wierszem w `mine`. */
  private followActive: FollowEntry[] = [];
  private followKeys = new Set<string>();
  private liveSids = new Set<string>();
  /** id wiersza → projekt z ostatniej dekoracji (dzwonek śledzonego projektu przed dekoracją wierszy). */
  private lastRowProject = new Map<string, string>();
  /** Lista projektów (`id → etykieta`) z ostatniej dekoracji; null = demon bez projektów. */
  private lastProjectLabels: Map<string, string> | null = null;
  /** WP-FOLLOW-CUSTOMIZE §3: źródło kropek (Auto z histerezą) i ostatni wynik. */
  private readonly dotsPicker = new DotsSourcePicker();
  private dots: { source: DotsSource; fallback: boolean } | null = null;
  /** Ostatnie znane taby (kropki tabów w oknie histerezy, gdy host chwilowo zniknął). */
  private lastTabsSeen: DockTab[] | null = null;
  /** sessionId → pierwsze i ostatnie zobaczenie żywego wiersza (kolejność kropek źródła agentów). */
  private sidSeen = new Map<string, { first: number; last: number }>();
  /** sid → wiersze ostatniego collect() (dzwonek obserwowanego i workflow dla banerów, D6). */
  private lastBySid = new Map<string, DockAgent[]>();
  private focusTimer: ReturnType<typeof setInterval> | null = null;
  private lastObserveAt = 0;
  /** GET/POST /api/config (DockServerHooks): ustawiane wyłącznie przy `deps.config` (demon). */
  readonly getConfig?: () => Promise<DockConfigView>;
  readonly setConfig?: (patch: ProfilePatch, peer: PeerInfo | null) => Promise<DockConfigView>;
  // ── Runda nocna: haki serwera tylko przy `deps.projects` (inaczej brak = 501 i brak pól) ──
  readonly projectList?: () => ProjectRow[];
  readonly projectsRev?: () => number;
  readonly spawnCaps?: () => SpawnCaps;
  readonly addProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<{ existed: boolean; project: ProjectRow }>;
  readonly removeProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<void>;
  readonly renameProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<ProjectRow>;
  readonly groupProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<ProjectRow>;
  readonly updateGroupProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<ProjectRow>;
  readonly assignProject?: (body: Record<string, unknown>, peer: PeerInfo | null) => Promise<AgentProjectRef | null>;
  readonly spawnAgent?: (req: SpawnRequest, peer: PeerInfo | null) => Promise<SpawnResult>;
  readonly interruptAgent?: (id: string, peer: PeerInfo | null) => Promise<{ ok: true; key: "esc" }>;
  /** projectId z faktów hosta per wiersz p: (K.1 krok 1) — z ostatniego collect(). */
  private factProjects = new Map<string, string>();
  /** Ostatnia zmiana inputRev per terminal (K.4: busy przy pisaniu człowieka w ostatnich 1500 ms). */
  private inputSeen = new Map<string, { rev: number; at: number }>();
  private lastProjects: { at: number; list: ProjectRow[] } | null = null;
  private readonly spawnRate: SpawnRateLimiter;
  // ── R3 C1: skupienie, końce workflowów, krótka tura, powrót ──
  /** Długość ostatniej tury KAŻDEGO wiersza (S7). */
  private readonly turnClock = new TurnClock();
  /** Księga końców ważnych workflowów i „obejrzane” (S3). */
  private readonly ledger: WorkflowEndLedger;
  /** Nieobecność właściciela i karta powrotu (S6). */
  private readonly away: AwayTracker;
  /** Sprzątanie listy (16.11): schowania gestem (trwałe) i koniec/obejrzenie tur (`tidy.ts`). */
  private readonly tidyBook: TidyBook;
  /** id wiersza → tabId i `tabs[]` z ostatniego collect() (dzwonek skupienia, księga końców). */
  private lastRowTab = new Map<string, string>();
  private lastTabs: DockTab[] | null = null;
  /** id wiersza → sessionId z ostatniego collect(). */
  private lastRowSid = new Map<string, string>();
  /** Fakty panelu per wiersz z poprzedniego collect() (S3: karta TO REVIEW zdjęta / terminal aktywny = obejrzane). */
  private prevPanel = new Map<string, { tracker: string | null; active: boolean }>();
  /** sid → okno automatycznej wysyłki (każdy caller InputService poza `api`: nudge, retry, commander/Glauka, superagent):
   *  prompt z tego okna nie jest promptem właściciela (S3 „obejrzane”). `to` = Infinity, dopóki wysyłka trwa. */
  private autoSends = new Map<string, { from: number; to: number }>();
  private shortLogged = new Set<string>();
  private unsubscribePrompts: (() => void) | null = null;
  // ── WP-GLAUKA-ROZMOWA ──
  private journal: Journal | null = null;
  private journalRecorder: JournalRecorder | null = null;
  private journalReader: JournalReader | null = null;
  private journalClosing: Promise<void> | null = null;
  private unsubscribeJournal: (() => void) | null = null;
  /** sid → ostatnia wysyłka InputService (kto: `by` promptu, §2.3). */
  private lastSendBy = new Map<string, { caller: InputCaller; at: number }>();
  /** Dziennik dla serwera (prompty, pytania, odpowiedzi, ustawienie); null bez dziennika. */
  glaukaJournal: GlaukaJournalHooks | null = null;
  /** WP-REMOTE: słuchacze zmian magazynu sesji (dyspozytor kolejki promptów telefonu). */
  private readonly remoteListeners = new Set<() => void>();
  private unsubscribeRemote: (() => void) | null = null;
  /** Archiwum pracy: wpis przy końcu sesji (bez dziennika, w trybie embedded, nie ma archiwum). */
  private unsubscribeWork: (() => void) | null = null;
  private workQueue: Promise<void> = Promise.resolve();

  constructor(deps: DockCoreDeps) {
    this.deps = deps;
    this.glaukaModelState = new GlaukaModels({ store: deps.glaukaModels ?? null, ...(deps.log ? { log: deps.log } : {}) });
    this.host = deps.host;
    this.now = deps.now ?? Date.now;
    // Domyślnie (embedded) ta sama migawka ProcTable co w demonie — bez `ps` na żądanie.
    this.hostOf = deps.hostOf ?? hostOfTable(() => this.procTable);
    this.focusHostApp = deps.focusHost ?? realFocusHost;
    this.isLiveDescendant = deps.isLiveDescendant ?? tableDescendant(() => this.procTable, () => Date.now(), 3000);
    this.refreshProcs = deps.refreshProcs ?? (() => this.procTable?.refresh() ?? Promise.resolve());
    this.terminalApp = deps.terminalApp !== undefined ? deps.terminalApp
      : process.platform === "darwin" ? new TerminalApp({ log: deps.log }) : null;
    this.input = new InputService({
      now: this.now,
      host: this.host,
      feed: () => this.claudeAgents,
      procTable: () => this.procTable,
      refreshProcs: () => this.refreshProcs(),
      hasPending: (sid) => !!this.server?.hasPending(sid),
      legacyReady: (sid, state, ca, tr, ptyPid, mode) => this.coreReady(sid, state, ca, tr, ptyPid, mode),
      isLiveDescendant: (pid, ancestor) => this.isLiveDescendant(pid, ancestor),
      resolve: (target) => this.resolveInputTarget(target),
      view: (sid) => this.sessionView(sid),
      generation: () => this.gen,
      terminalApp: this.terminalApp,
      terminalAppSend: () => this.settingsState.terminalAppSend === true,
      audit: deps.auditDir ? new InputAudit(deps.auditDir, { log: deps.log }) : null,
      log: deps.log,
      // Codex: the turn state and the open approval question come from the session file monitor (only with a Codex dir).
      ...(deps.codexDir ? { codex: {
        turn: (sid: string) => this.codexSessions?.turnState(sid) ?? null,
        pendingAction: (sid: string) => !!this.codexSessions?.pendingAction(sid, this.now()),
      } } : {}),
      ...(deps.codexConfirmMs !== undefined ? { codexConfirmMs: deps.codexConfirmMs } : {}),
    });
    this.markAutoSends(this.input);
    this.markSendCallers(this.input);
    this.fs = deps.fs ?? {
      exists: (p) => access(p).then(() => true, () => false),
      isDir: (p) => stat(p).then((s) => s.isDirectory(), () => false),
    };
    this.idle = new OwnerIdleSampler(deps.ownerIdle ?? readHidIdleMs, 5000, this.now);
    this.conn = deps.connection ?? new ClaudeConnectionMonitor();
    this.focus = this.makeFocus();
    this.spawnRate = new SpawnRateLimiter(this.now);
    this.ledger = new WorkflowEndLedger({
      file: deps.r3StateDir ? join(deps.r3StateDir, "workflow-ends.json") : null, now: this.now,
      emit: (e) => this.r3.emitWorkflowEnd(e), ...(deps.log ? { log: deps.log } : {}),
    });
    this.away = new AwayTracker({ awayAfterMs: () => this.settingsState.awayAfterMs, ...(deps.log ? { log: deps.log } : {}) });
    this.tidyBook = new TidyBook({ file: deps.r3StateDir ? join(deps.r3StateDir, "tidy.json") : null, ...(deps.log ? { log: deps.log } : {}) });
    // R3: alarm superagenta (C2 woła przy blokadzie auto, limicie i zgodzie/planie w sesji auto); kontroler czytany przy wywołaniu.
    this.r3.raiseAlarm = (rowId, kind, reason) => { try { return this.focus.raise(rowId, kind, reason); } catch { return false; } };
    const projects = deps.projects;
    if (projects) {
      const rows = () => this.list();
      const done = <T>(p: Promise<T>): Promise<T> => p.finally(() => { this.lastProjects = null; });
      this.projectList = () => this.currentProjects();
      this.projectsRev = () => projects.rev;
      this.spawnCaps = () => this.spawnCapsNow();
      this.addProject = (body) => done(projects.add(body, rows));
      this.removeProject = (body) => done(projects.remove(body));
      this.renameProject = (body) => done(projects.rename(body, rows));
      this.groupProject = (body) => done(projects.group(body, rows));
      this.updateGroupProject = (body) => done(projects.updateGroup(body, rows));
      this.assignProject = (body) => done(projects.assign(body, rows, () => this.factProjects));
      this.spawnAgent = (req, peer) => done(this.spawnNow(projects, req, peer));
      this.interruptAgent = (id, peer) => this.interruptNow(id, peer);
    }
    const config = deps.config;
    if (config) {
      this.getConfig = () => this.configView(config);
      this.setConfig = async (patch, peer) => {
        const keys = Object.keys(patch);
        if (keys.length) {
          await config.set(patch);
          // Włącznik rutyn na żywo (K0-14): zapis już w settings.json, usługa dostaje nową wartość.
          if (patch.routines !== undefined && deps.routines) this.routines?.setEnabled(safeBool(deps.routines.enabled));
          // Klasa zdarzenia bez wartości (imię nie trafia do logu, spec D5 §8.3).
          deps.log?.("config.set", { keys: keys.sort().join(","), peer: peer?.kind ?? null });
        }
        return this.configView(config);
      };
    }
  }

  // ── Cykl życia ──────────────────────────────────────────────────────────────

  get port(): number | null { return this.server?.port ?? null; }
  get running(): boolean { return !!this.server; }
  /** Od kiedy serwer tablicy działa (zegar `now`); null = nie działa. */
  get servingSince(): number | null { return this.server ? this.servingAt : null; }
  /** Rośnie przy każdym stop(); plugin deduplikuje nim równoległe startDock. */
  get generation(): number { return this.gen; }

  /** load ustawień → sessions.load() → serwer → źródła → nadzorca, Glauka. false = anulowane
   *  przez stop() w trakcie albo błąd (wtedy onStartError). `port` nadpisuje deps.port. */
  async start(port?: number): Promise<boolean> {
    if (this.server) return true;
    const generation = this.gen;
    const want = port ?? this.deps.port;
    const p = Number.isInteger(want) && (want as number) > 1024 && (want as number) <= 65535 ? (want as number) : DOCK_DEFAULT_PORT;
    const cancelled = () => generation !== this.gen;
    let server: DockServerHandle | null = null;
    let sessions: SessionStore | null = null;
    let procTable: ProcTable | null = null;
    /** sessions/procTable przypięte do this — od tej chwili zamyka je stop(). */
    let attached = false;
    try {
      const data = (await this.deps.persistence.load()) ?? {};
      if (cancelled()) return false;
      this.masterState = readDockMaster(data);
      this.settingsState = readDockSettings(data);
      this.focus.stop();
      this.focus = this.makeFocus();
      this.focus.load([]);
      this.loadFollow(data);
      await this.ledger.load();
      await this.tidyBook.load();
      if (cancelled()) return false;
      const persistPath = this.deps.sessionStatePath ?? null;
      sessions = this.deps.sessions ?? new SessionStore({ persistPath });
      if (!this.deps.sessions && persistPath) await mkdir(dirname(persistPath), { recursive: true }).catch(() => undefined);
      await sessions.load();
      if (cancelled()) { void sessions.close().catch(() => undefined); return false; }
      procTable = this.deps.procTable ?? new ProcTable();
      this.sessions = sessions;
      this.procTable = procTable;
      attached = true;
      server = await (this.deps.startServer ?? startDockServer)(p, this, this.deps.serverOptions);
      if (cancelled()) {
        server.close();
        void sessions.close().catch(() => undefined);
        return false;
      }
      this.server = server;
      this.servingAt = this.now();
      this.attachNotices(sessions, server);
      this.attachPrompts(sessions);
      this.unsubscribeRemote?.();
      this.unsubscribeRemote = sessions.onChange(() => {
        for (const cb of [...this.remoteListeners]) { try { cb(); } catch { /* słuchacz furtki jest dodatkiem */ } }
      });
      if (this.deps.codexDir) {
        this.codexSessions = new CodexSessionMonitor({ sessions, codexDir: this.deps.codexDir });
        this.codexSessions.start();
      }
      const claudeAgents = this.deps.claudeAgents ?? new ClaudeAgentsSource();
      this.claudeAgents = claudeAgents;
      claudeAgents.start();
      this.registry = this.deps.registry ?? new DockSessionRegistry();
      this.unsubscribeWork?.();
      this.unsubscribeWork = this.registry.onClose((rec) => { this.workQueue = this.workQueue.then(() => this.fileWork(rec)).catch(() => undefined); });
      this.workflows = this.deps.workflows ?? new WorkflowReader();
      this.conn.start();
      procTable.start();
      const bin = this.deps.claudeBin !== undefined ? this.deps.claudeBin : resolveClaudeBin();
      this.bin = bin;
      this.input.attach(sessions);
      await this.startJournal(sessions);
      if (cancelled()) return false;
      const journalReader = this.journalReader;
      const journal = this.journal;
      this.commanderInst = (this.deps.commanderFactory ?? ((o: CommanderOptions) => new Commander(o)))({
        bin, listAgents: () => this.collect(), models: this.glaukaModelState,
        // WP-GLAUKA-ROZMOWA: Glauka (persona) z dziennikiem pracy — tylko gdy jest dziennik (demon).
        ...(journal && journalReader ? { glauka: {
          readDay: (day: string) => journalReader.readDay(day),
          agentLog: (sid: string, hours: number) => journal.forAgent(sid, hours),
          journalOn: () => journal.enabled(),
          record: (e: { at: number; text: string; by: JournalBy; sid?: string | null; agent?: string; project?: string | null }) =>
            { journal.add({ at: e.at, kind: "glauka", sid: e.sid ?? null, agent: e.agent ?? "Glauka", project: e.project ?? null, by: e.by, text: e.text }); },
          ...(this.deps.journalTimeZone ? { timeZone: this.deps.journalTimeZone } : {}),
          canFollow: () => true,
          canInterrupt: () => !!this.interruptAgent,
          ...(this.deps.log ? { log: this.deps.log } : {}),
          // GLAUKA-AUTOPILOT §7: `autopilot/` obok katalogu dziennika (prompt w plikach, licznik wywołań).
          ...(this.deps.journalDir ? { journalDir: this.deps.journalDir } : {}),
        } } : {}),
        // Superagent = model widgetu (16.11): ten sam zbiór „moich” co `mine` w GET /api/agents, z tej samej migawki.
        mine: (rows) => this.mineShape(rows),
        // GLAUKA-AUTOPILOT F2 (§13 rows[].reach, adresat): suche sprawdzenie InputService (bez osascript), kanał Terminal.app, śledzeni.
        // A Codex row is asked as the caller its send uses (Glauka's click), other rows as before.
        inputStatus: (id: string) => { let s = this.input.status(id); if (s?.agent === "codex") s = this.input.status(id, "commander"); return s ? { reason: s.reason, target: s.target } : null; },
        terminalAppSend: () => this.settingsState.terminalAppSend === true,
        followedIds: () => this.followedRowIds(this.collect()),
        // Bez Claude Code model Glauki (rozmowa, szkice, notatki, doradcy) idzie przez `codex exec`.
        codexBin: () => this.glaukaCodexBin(),
        deliver: (id, sid, prompt, ctx) => this.sendCommanderPrompt(id, sid, prompt, ctx?.peer ?? null),
        // Runda nocna (K.7): planer widzi projekty i może tylko PROPONOWAĆ uruchomienie.
        ...(this.projectList ? { listProjects: () => this.currentProjects().map((p) => ({ id: p.id, label: p.label, state: p.state, open: p.counts.open, canSpawn: p.canSpawn })) } : {}),
        // Czytanie plików z wiadomości: katalogi projektów z rejestru bez pytania; pliki z karty agenta tylko jako prośba.
        ...(this.projectList ? { readRoots: () => this.currentProjects().map((p) => p.cwd).filter((c): c is string => typeof c === "string" && c.length > 0) } : {}),
        cardFiles: (id: string) => this.cardFilesOf(id),
      });
      // Czytanie agentów startuje po Glauce: wspólny licznik wywołań (pliki Glauki) i karty w folderze autopilota.
      const cache = this.deps.judgeCacheFile;
      this.judge = cache === null ? null
        : (this.deps.judgeFactory ?? ((b: string | null, c: string, o?: AgentJudgeOptions) => new AgentJudge(b, c, 60, 2, o)))(bin, cache, this.judgeOptions());
      this.routines = this.startRoutines(server);
      this.startFocusTicker();
      return true;
    } catch (e) {
      if (cancelled()) {
        server?.close();
        // stop() zamknął już to, co było przypięte; lokalnych, nieprzypiętych nikt inny nie zamknie.
        if (!attached) { if (sessions) void sessions.close().catch(() => undefined); procTable?.stop(); }
        return false;
      }
      // Jak dawny stopDock(): serwer już działał → pełne zatrzymanie (plugin zamyka też okno tablicy).
      const stopped = !!server && this.server === server;
      if (stopped) this.stop();
      else {
        server?.close();
        this.codexSessions?.stop();
        this.codexSessions = null;
        if (sessions && this.sessions === sessions) { void sessions.close().catch(() => undefined); this.sessions = undefined; }
        else if (sessions && !attached) void sessions.close().catch(() => undefined);
        if (procTable && this.procTable === procTable) { procTable.stop(); this.procTable = undefined; }
      }
      this.deps.onStartError?.(p, e, { stopped });
      return false;
    }
  }

  stop(): void {
    this.gen++;
    if (this.focusTimer) clearInterval(this.focusTimer);
    this.focusTimer = null;
    // Zaplanowane zamknięcia przepadają: po zatrzymaniu demona nic nie dostaje sygnału.
    this.focus.stop();
    this.input.detach();
    this.unsubscribeNotices?.();
    this.unsubscribeNotices = null;
    this.unsubscribePrompts?.();
    this.unsubscribePrompts = null;
    this.stopJournal();
    this.unsubscribeRemote?.();
    this.unsubscribeRemote = null;
    this.unsubscribeWork?.();
    this.unsubscribeWork = null;
    this.commanderInst?.close();
    this.commanderInst = null;
    // Rutyny: timery i detektor od razu; zapis historii i magazynu w tle (shutdown() na niego czeka).
    const routines = this.routines;
    this.routines = null;
    if (routines) { routines.stop(); void routines.close().catch(() => undefined); }
    this.host.cancelPending();
    this.conn.stop();
    this.server?.close();
    this.server = null;
    this.codexSessions?.stop();
    this.codexSessions = null;
    this.claudeAgents?.stop();
    this.claudeAgents = null;
    this.workflows = null;
    this.judge?.stop();
    this.judge = null;
    this.registry?.stop();
    this.registry = null;
    this.procTable?.stop();
    this.procTable = undefined;
    const sessions = this.sessions;
    this.sessions = undefined;
    if (sessions) void sessions.close().catch(() => undefined);
    for (const n of this.nudges.values()) clearTimeout(n.timer);
    this.nudges.clear();
  }

  /** Banery (krok 12): polityka z notify.ts na przejściach rekordów magazynu sesji. Kontekst
   *  chwili: ustawienie dockNotify, lease widza tablicy, bezczynność właściciela, fokus terminala. */
  private attachNotices(sessions: SessionStore, server: DockServerHandle): void {
    const notifier = this.deps.notifier === undefined ? new MacBannerNotifier({ log: this.deps.log }) : this.deps.notifier;
    if (!notifier) return;
    const controller = new NoticeController({
      initial: sessions.state, notifier, now: this.now, log: this.deps.log,
      minTurnMs: () => this.settingsState.attentionMinTurnMs,
      // Runda 2 (D6): baner tylko sesji z dzwonkiem albo workflowem (ta sama reguła co alarm).
      interrupt: (sid, turnStartedAt) => this.interruptSourceFor(sid, turnStartedAt),
      ctx: (rec) => ({
        enabled: this.settingsState.notify,
        viewerActive: server.viewerActive?.() ?? false,
        ownerIdleMs: this.idle.get(),
        terminalFocused: this.terminalInFront(rec.terminal.mcTerminalId),
      }),
    });
    const off = sessions.onChange((state, info) => controller.onChange(state, info.event));
    this.unsubscribeNotices = () => { off(); controller.dispose(); };
  }

  /** Terminal sesji na pierwszym planie: fakt hosta `focused`, a gdy host go nie przysyła (plugin
   *  Obsidiana dziś nie przysyła) — `active` (aktywna karta terminala w widoku). Wycisza baner
   *  tylko razem z bezczynnością właściciela < 60 s (notify.ts). */
  private terminalInFront(termId: string | null | undefined): boolean {
    if (!termId) return false;
    const fact = this.host.terminal(termId);
    return !!fact && (fact.focused ?? fact.active) === true;
  }

  /** Demon: ponowny odczyt mastera i ustawień z persistence (po zasianiu z hello hosta)
   *  i scalenie cache nadzorcy z plikiem (po jednorazowym imporcie z pluginu). */
  async reloadPersisted(): Promise<void> {
    const data = (await this.deps.persistence.load()) ?? {};
    this.masterState = readDockMaster(data);
    this.settingsState = readDockSettings(data);
    this.focus.load([]);
    this.loadFollow(data);
    if (!this.masterState.nudges) for (const id of [...this.nudges.keys()]) void this.nudgeAction(id, "cancel");
    this.judge?.reloadCache?.();
  }

  /** Łagodny koniec procesu (demon, SIGTERM): stop() — oczekujące decyzje dostają {} — potem zapis
   *  historii i magazynu rutyn (K0-25: `await routines.close()` przed `sessions.close()`) i dopiero
   *  migawka stanu sesji na dysk (stop() zamyka oba bez czekania). */
  async shutdown(): Promise<void> {
    const sessions = this.sessions;
    const routines = this.routines;
    this.stop();
    if (this.journalClosing) await this.journalClosing.catch(() => undefined);
    if (routines) await routines.close().catch(() => undefined);
    await this.ledger.flush().catch(() => undefined);
    await this.tidyBook.flush().catch(() => undefined);
    await this.followWriter.flush().catch(() => undefined);
    if (sessions) await sessions.close().catch(() => undefined);
  }

  /** Usługa rutyn (spec D2 v2 §9.2, R20): tylko demon; tasks/projects D1 dochodzą w WP1-E12. */
  private startRoutines(server: DockServerHandle): RoutineService | null {
    const r = this.deps.routines;
    if (!r || this.deps.serverOptions?.mode !== "daemon") return null;
    const notifier = this.deps.notifier === undefined ? new MacBannerNotifier({ log: this.deps.log }) : this.deps.notifier;
    const opts: RoutineServiceOptions = {
      files: r.files,
      enabled: r.enabled,
      profile: () => this.profile(),
      claude: r.claude ?? { resolve: async () => this.bin, notLoggedIn: () => false },
      net: this.conn,
      notifier,
      banners: () => this.settingsState.notify,
      viewerActive: () => server.viewerActive?.() ?? false,
      detectorCwd: () => this.judge?.dir ?? r.judgeCwd ?? null,
      neutralDirs: () => [this.judge?.dir, this.commanderInst?.cwd],
      ...(r.env ? { env: r.env } : {}),
      sessionRec: (sid) => this.sessions?.state.sessions[sid] ?? null,
      ...(r.home !== undefined ? { home: r.home } : {}),
      ...(r.exclude ? { exclude: r.exclude } : {}),
      now: this.now,
      ...(this.deps.log ? { log: this.deps.log } : {}),
    };
    let svc: RoutineService;
    try {
      svc = (r.create ?? ((o: RoutineServiceOptions) => new RoutineService(o)))(opts);
    } catch (e) {
      this.deps.log?.("routines.start-failed", { code: errorClass(e) });
      return null;
    }
    void svc.start().catch(() => undefined);
    return svc;
  }

  // ── Wiersze tablicy ─────────────────────────────────────────────────────────

  /** Żywe wiersze (dawne collectDockAgents): terminale hosta + sesje claude poza nimi. */
  collect(): DockAgent[] {
    const now = this.now();
    const host = this.host;
    const vaultPath = host.hello.vaultPath ?? "";
    const judgeDir = this.judge?.dir;
    const feed = this.claudeAgents;
    const claude = dedupeClaudeAgents((feed?.list() ?? []).filter((a) => a.cwd !== judgeDir && a.cwd !== this.commanderInst?.cwd));
    const facts = host.terminals();
    const fresh = !!feed?.ok && now - feed.lastSuccessAt < 10_000;
    const bound = this.bindTerminals(facts, claude, fresh);
    const used = new Set<string>();
    const out: DockAgent[] = [];
    const row = (
      id: string, sid: string | null, ca: ClaudeAgentInfo | undefined, cwd: string, where: string,
      terminal?: DockTerminalFacts, fact?: HostTerminalFact, terminalIndex?: number,
    ) => {
      const tr = sid ? feed?.transcript({ sessionId: sid, cwd }) ?? null : null;
      const state = tr ? String(Math.round(tr.mtime)) : "";
      const verdict = sid && this.masterState.judge ? this.judge?.get(sid) ?? null : null;
      const a = buildDockAgent(now, {
        id, sid, ca, cwd, vaultPath, terminal, tr, where, terminalIndex: terminalIndex ?? null,
        workflows: sid ? this.workflows?.runsFor(cwd, sid) ?? [] : [],
        seenAt: this.seen.get(id) ?? 0,
        verdict,
        verdictFresh: !!verdict && verdict.sig === state,
        judging: !!sid && !!this.judge?.isJudging(sid),
        lastNudge: sid ? this.nudgeLog.get(sid) ?? null : null,
        session: sid ? this.liveSession(sid, ca, fresh) : null,
      });
      if (sid && tr) {
        this.consider(a, sid, state, cwd, ca, tr, fact, now);
        if (fact && verdict && verdict.sig === state) a.nudge = this.planNudge(a, sid, state, cwd, verdict, tr, fact.termId);
        a.canRetry = !!fact && this.canRetry(sid, state, ca, tr, fact);
        a.canPrompt = !!fact && !this.input.busyTerm(fact.termId) && !fact.sending && this.factReady(sid, state, ca, tr, fact, "commander");
      }
      return a;
    };
    const label = host.hello.app === "app" ? "App" : "Obsidian";
    const factProjects = new Map<string, string>();
    this.trackInput(facts, now);
    for (const fact of facts) {
      if (fact.projectId) factProjects.set(`p:${fact.view.index}:${fact.slot.termNo}`, fact.projectId);
      const sid = bound.get(fact.termId) ?? null;
      const ca = sid ? claude.get(sid) : undefined;
      if (sid) used.add(sid);
      // wherePrefix ustawia tylko HostRegistry demona (kilka hostów); embedded: dzisiejsze wyrażenie.
      const where = `${fact.wherePrefix ?? `${label}${fact.view.count > 1 ? ` ${fact.view.index + 1}` : ""}`} · terminal ${fact.slot.index}/${fact.slot.count}`;
      const t = fact.tracker;
      const a = row(`p:${fact.view.index}:${fact.slot.termNo}`, sid, ca, ca?.cwd || fact.cwd || vaultPath, where, {
        name: fact.name,
        nameLocked: fact.nameLocked,
        skill: fact.skill,
        glyphSvg: fact.glyphSvg,
        active: fact.active,
        lastStdoutAt: fact.lastStdoutAt,
        lastLine: fact.lastLine,
        tracker: t ? { status: t.status, reason: t.reason ?? null, lastActivityAt: t.lastActivityAt, stateChangedAt: t.stateChangedAt } : null,
      }, fact, fact.slot.index);
      // Karencja rejestru (HOST-IDLE): host chwilowo rozłączony, wiersz zostaje z tym samym id.
      if (fact.reconnecting) a.reconnecting = true;
      a.client = "obsidian";
      out.push(a);
    }
    for (const [sid, ca] of claude) {
      if (used.has(sid)) continue;
      let where = "background" + (ca.shortId ? ` · ${ca.shortId}` : "");
      let client: DockClient = "background";
      if (ca.kind !== "background") {
        // Nazwa aplikacji („Cursor", „Terminal") z host-app.ts — ProcTable zna tylko rodzaj gospodarza.
        const h = ca.pid ? this.hostOf(ca.pid) : null;
        where = h?.app === "Obsidian" ? "Obsidian · closed terminal"
          : [h?.app ?? "terminal", h?.tty?.replace("/dev/", "") ?? ""].filter(Boolean).join(" · ");
        client = h?.app === "Obsidian" ? "obsidian" : hostClient(h);
      }
      const a = row(`c:${sid}`, sid, ca, ca.cwd || vaultPath, where);
      a.client = client;
      out.push(a);
    }
    // Hooki Codexa są niezależnym źródłem, którego nie ma w `claude agents`.
    const listed = new Set(out.map((a) => a.sessionId));
    for (const rec of Object.values(this.sessions?.state.sessions ?? {})) {
      if (listed.has(rec.sid)) continue;
      // Werdykt Glauki tylko dla bieżącego stanu pliku sesji Codexa (sygnatura = czas zmiany pliku).
      const ro = rec.agent === "codex" ? this.codexSessions?.rollout(rec.sid) ?? null : null;
      const sig = ro ? String(Math.round(ro.mtimeMs)) : "";
      const v = sig && this.masterState.judge ? this.judge?.get(rec.sid) ?? null : null;
      const a = buildCodexDockAgent(now, rec, this.seen.get(`c:${rec.sid}`) ?? 0, this.codexSessions?.lastActivity(rec.sid),
        this.codexSessions?.pendingAction(rec.sid, now), v && v.sig === sig ? v : null);
      if (a) {
        a.client = isCodexDesktop(rec) ? "codex-app" : "terminal";
        a.judging = !!this.judge?.isJudging(rec.sid);
        if (ro) this.considerCodex(a, rec, sig, ro.path, ro.mtimeMs, now);
        // Codex in a terminal of the host: Send is lit by the same gates the send goes through (dry run, no typing).
        if (this.deps.codexDir && a.client === "terminal") a.canPrompt = this.input.status(a.id, "commander")?.reason === null;
        out.push(a); listed.add(rec.sid);
      }
    }
    // After finalize: a running workflow can move a row to "working", which must
    // also release an archive made while it sat in "done". The session memory sees
    // every live row (an archived row is still running); it closes sessions only
    // when the CLI feed is fresh, so a failing `claude agents` closes nothing.
    const live = finalizeDockAgents(out, now);
    // WP-GLAUKA-ROZMOWA §5.7: tryb bypass z hooka (sama nazwa trybu).
    for (const a of live) if (a.sessionId && this.sessions?.state.sessions[a.sessionId]?.permissionMode === "bypassPermissions") a.bypass = true;
    // R3 C1: zegar tur, reguła krótkiej tury (S7), skupienie, księga końców, panel jako „obejrzane”, nieobecność.
    this.observeR3(live, facts, now);
    this.registry?.observe(live, now, fresh);
    const bySid = new Map<string, DockAgent[]>();
    for (const a of live) if (a.sessionId) bySid.set(a.sessionId, [...(bySid.get(a.sessionId) ?? []), a]);
    this.lastBySid = bySid;
    this.factProjects = factProjects;
    return this.applyArchive(live);
  }

  /** Ostatnia zmiana inputRev per terminal; pierwsze zobaczenie nie liczy się jako pisanie (at = 0). */
  private trackInput(facts: HostTerminalFact[], now: number): void {
    const live = new Set<string>();
    for (const f of facts) {
      live.add(f.termId);
      const prev = this.inputSeen.get(f.termId);
      if (!prev) this.inputSeen.set(f.termId, { rev: f.inputRev, at: 0 });
      else if (prev.rev !== f.inputRev) this.inputSeen.set(f.termId, { rev: f.inputRev, at: now });
    }
    for (const id of [...this.inputSeen.keys()]) if (!live.has(id)) this.inputSeen.delete(id);
  }

  /** What the board lists: live rows plus, when the list setting allows, closed sessions from memory. */
  list(): DockAgent[] {
    const live = this.collect();
    // collect() already fed the memory; this only appends the closed rows.
    return this.registry ? this.registry.listWith(live, this.now(), this.settingsState.list.showClosed) : live;
  }

  /** Terminal → sid. Pierwsza trafiona reguła wygrywa:
   *  (a) drzewo procesów: claude z pid, którego łańcuch przodków przechodzi przez helper PTY
   *      (ProcTable, a gdy nie zna pid — host-app hostOf); pierwszy sid na terminal wygrywa;
   *  (b) hooki: najświeższy rekord z MC_TERMINAL_ID tego terminala, który ma dowód życia
   *      (nie odtworzony z dysku, pid znany i żywy pod tym PTY);
   *  (c) ProcTable z argv: `claude --session-id/-r <sid>` pod tym PTY (okno, zanim CLI je pokaże),
   *      tylko najbliższy PTY claude (nie zagnieżdżony w innym agencie) i nie wbrew boundSessionId;
   *  (d) fact.boundSessionId (powiązanie z transkryptu albo attach z tablicy). */
  private bindTerminals(facts: HostTerminalFact[], claude: Map<string, ClaudeAgentInfo>, fresh: boolean): Map<string, string> {
    const byPty = new Map<number, HostTerminalFact>();
    for (const f of facts) if (typeof f.ptyPid === "number") byPty.set(f.ptyPid, f);
    const out = new Map<string, string>();
    for (const [sid, ca] of claude) {
      if (ca.kind === "background" || !ca.pid) continue;
      const f = this.chainOf(ca.pid).map((p) => byPty.get(p)).find(Boolean);
      if (f && !out.has(f.termId)) out.set(f.termId, sid);
    }
    for (const f of facts) {
      if (out.has(f.termId)) continue;
      const sid = this.hookSid(f, claude, fresh) ?? this.argvSid(f) ?? f.boundSessionId;
      if (sid) out.set(f.termId, sid);
    }
    return out;
  }

  /** pid i jego przodkowie: z ProcTable, gdy zna pid; inaczej hostOf (też migawka ProcTable — sam pid i odświeżenie w tle). */
  private chainOf(pid: number): number[] {
    const t = this.procTable;
    if (t?.ok && t.get(pid)) return [pid, ...t.ancestors(pid).map((p) => p.pid)];
    return this.hostOf(pid).chain;
  }

  /** Pid żywego procesu sesji: rekord (proc.sync), świeży feed CLI albo argv w ProcTable; null = brak dowodu życia. */
  private livePid(sid: string, rec: SessionRec | null, ca: ClaudeAgentInfo | undefined, fresh: boolean): number | null {
    const t = this.procTable;
    if (rec?.pid && t?.ok && t.get(rec.pid)) return rec.pid;
    if (fresh && ca?.pid) return ca.pid;
    return t?.ok ? t.pidOf(sid) : null;
  }

  /** Rekord stanu z hooków dla wiersza — tylko dla sesji z dowodem życia. Proces zabity bez
   *  SessionEnd zostawia rekord w „working"/„needs" na zawsze (transkrypt też stoi, więc brama
   *  mtime−2 s go nie odsiewa); bez żywego pid wiersz wraca do logiki CLI/transkryptu. */
  private liveSession(sid: string, ca: ClaudeAgentInfo | undefined, fresh: boolean): SessionRec | null {
    const rec = this.sessions?.state.sessions[sid] ?? null;
    if (!rec) return null;
    return this.livePid(sid, rec, ca, fresh) !== null ? rec : null;
  }

  private hookSid(f: HostTerminalFact, claude: Map<string, ClaudeAgentInfo>, fresh: boolean): string | null {
    const st = this.sessions?.state;
    if (!st || f.ptyPid === null) return null;
    let best: SessionRec | null = null;
    for (const rec of Object.values(st.sessions)) {
      if (rec.agent !== "claude" || rec.terminal.mcTerminalId !== f.termId || rec.phase === "ended") continue;
      // Rekord z dysku nie dowodzi niczego o terminalu, który dziś nosi ten sam identyfikator.
      if (rec.phaseSrc === "restored") continue;
      // Dowód życia: pid znany i żywy, a jego łańcuch przodków przechodzi przez ten PTY. Chroni przed
      // martwą sesją (crash bez SessionEnd) i podprocesami, które odziedziczyły MC_TERMINAL_ID.
      const pid = this.livePid(rec.sid, rec, claude.get(rec.sid), fresh);
      if (pid === null || !this.chainOf(pid).includes(f.ptyPid)) continue;
      if (!best || rec.lastEventAt > best.lastEventAt) best = rec;
    }
    return best?.sid ?? null;
  }

  /** claude z sid w argv pod tym PTY, najbliższy PTY: claude zagnieżdżony w innym agencie
   *  (skrypt, workflow) nie jest sesją terminala. Nie nadpisuje innego boundSessionId. */
  private argvSid(f: HostTerminalFact): string | null {
    const t = this.procTable;
    const pty = f.ptyPid;
    if (!t?.ok || pty === null) return null;
    const agents = t.agentSessions();
    const agentPids = new Set(agents.map((a) => a.pid));
    for (const a of agents) {
      if (a.agent !== "claude" || !a.sessionId) continue;
      const up = t.ancestors(a.pid);
      const at = up.findIndex((p) => p.pid === pty);
      if (at < 0 || up.slice(0, at).some((p) => agentPids.has(p.pid))) continue;
      if (f.boundSessionId && f.boundSessionId !== a.sessionId) continue;
      return a.sessionId;
    }
    return null;
  }

  private factForRow(id: string): HostTerminalFact | undefined {
    const m = ROW_RE.exec(id);
    if (!m) return undefined;
    const view = Number(m[1]), termNo = Number(m[2]);
    return this.host.terminals().find((f) => f.view.index === view && f.slot.termNo === termNo);
  }

  // ── Archiwum ────────────────────────────────────────────────────────────────

  /** Swipe-away on the board: the row stays hidden until it changes group. */
  archiveAgent(id: string): boolean {
    const row = this.list().find((a) => a.id === id);
    if (!row) return false;
    // A closed session leaves the board's memory list (Undo brings it back).
    if (row.closed) return !!row.sessionId && !!this.registry?.archive(row.sessionId);
    this.archived.set(id, row.group);
    return true;
  }

  /** Undo / "Archived · Show" on the board: bring one archived row (or all) back. */
  unarchiveAgents(id?: string): number {
    if (id !== undefined) {
      if (this.archived.delete(id)) return 1;
      return id.startsWith("c:") ? this.registry?.unarchive(id.slice(2)) ?? 0 : 0;
    }
    const n = this.archived.size + (this.registry?.unarchive() ?? 0);
    this.archived.clear();
    return n;
  }

  archivedCount(): number {
    return this.archived.size + (this.registry?.archivedCount() ?? 0);
  }

  private applyArchive(agents: DockAgent[]): DockAgent[] {
    if (!this.archived.size) return agents;
    return agents.filter((a) => {
      const archivedGroup = this.archived.get(a.id);
      if (archivedGroup === undefined) return true;
      if (archivedGroup === a.group) return false;
      this.archived.delete(a.id);
      return true;
    });
  }

  // ── Nadzorca i nudge ────────────────────────────────────────────────────────

  /** Queue a supervisor verdict when an agent waits, finishes or stalls (one per transcript state). */
  private consider(
    a: DockAgent, sid: string, state: string, cwd: string, ca: ClaudeAgentInfo | undefined,
    tr: TranscriptInfo, fact: HostTerminalFact | undefined, now: number,
  ) {
    if (!this.judge || !this.masterState.judge || a.empty) return;
    if (a.ageMs !== null && a.ageMs > 12 * 3600_000) return;
    const quietMs = now - tr.mtime;
    let priority: number;
    if (a.group === "needs") priority = 0;
    // A session whose workflow still runs (or ended a moment ago and is about to read the result) is not done: its own turn ended,
    // but the run goes on and reports back as a task notification. A verdict on that pause ("waits for the owner") would raise a
    // false needs alarm on a watched agent and take the board off its dial (FOCUS-WF 14.11), so the supervisor waits for the run.
    else if (a.group === "done" && quietMs > 20_000 && !workflowHolds(a.workflows, now)) priority = 1;
    else if (a.group === "working" && quietMs > 4 * 60_000 && !a.workflows.some((r) => r.state === "running")) priority = 2;
    else return;
    const facts = [
      ca ? `Claude Code ${ca.kind} session, state=${ca.state ?? "-"}, status=${ca.status ?? "-"}${ca.waitingFor ? `, waiting for: ${ca.waitingFor}` : ""}` : "terminal session",
      `no transcript activity for ${Math.round(quietMs / 60_000)} min`,
      `board heuristic: ${a.group} — ${a.detail.kind}: ${a.detail.text}`,
    ].join("; ");
    const termId = fact?.termId;
    // Host oddaje linie od najstarszej (dawniej: readRecentLines(...).reverse()).
    const screen = termId
      ? () => this.host.readRecentLines(termId, 40).then((lines) => lines.join("\n"))
      : () => "";
    this.judge.want({ sid, sig: state, cwd, facts, screen, priority });
  }

  /** Czytanie sesji Codexa na tych samych zasadach co Claude Code: pytanie od razu, koniec tury po 20 s ciszy, praca po
   *  4 min ciszy. Plik sesji wskazuje monitor (ścieżka pod `sessions/` z identyfikatorem sesji); ekranu terminala brak. */
  private considerCodex(a: DockAgent, rec: SessionRec, sig: string, file: string, mtimeMs: number, now: number) {
    if (!this.judge || !this.masterState.judge || a.empty) return;
    if (a.ageMs !== null && a.ageMs > 12 * 3600_000) return;
    const quietMs = now - mtimeMs;
    let priority: number;
    if (a.group === "needs") priority = 0;
    else if (a.group === "done" && quietMs > 20_000) priority = 1;
    else if (a.group === "working" && quietMs > 4 * 60_000) priority = 2;
    else return;
    const facts = [
      `Codex session, phase=${rec.phase}`,
      `no session activity for ${Math.round(quietMs / 60_000)} min`,
      `board heuristic: ${a.group} — ${a.detail.kind}: ${a.detail.text}`,
    ].join("; ");
    this.judge.want({ sid: rec.sid, sig, cwd: rec.cwd || "", facts, screen: () => "", priority, provider: "codex", transcript: file });
  }

  /** Schedule (or keep) the supervisor's go-ahead reply for a host terminal; null when it must not type. */
  private planNudge(
    a: DockAgent, sid: string, state: string, cwd: string, v: JudgeVerdict, tr: TranscriptInfo, termId: string,
  ): DockAgent["nudge"] {
    if (this.server?.hasPending(sid)) return null;
    if (!this.masterState.nudges || !v.nudge || a.group !== "needs") return null;
    const key = `${sid}|${state}`;
    if (this.nudgeDone.has(key)) return null;
    const context = [v.nudge, v.question, v.now, tr.lastAssistant, tr.question].join(" ");
    if (v.nudge.length > NUDGE_MAX_CHARS || NUDGE_DENY.test(context)) {
      this.nudgeDone.add(key);
      return null;
    }
    let p = this.nudges.get(a.id);
    if (p && p.key !== key) {
      clearTimeout(p.timer);
      this.nudges.delete(a.id);
      p = undefined;
    }
    if (!p) {
      const delay = this.deps.nudgeDelayMs ?? NUDGE_DELAY_MS;
      const id = a.id;
      const timer = setTimeout(() => { void this.nudgeAction(id, "now"); }, delay);
      timer.unref?.();
      p = { key, cwd, text: v.nudge, fireAt: this.now() + delay, termId, timer };
      this.nudges.set(id, p);
    }
    return { text: p.text, fireAt: p.fireAt };
  }

  /** Stop a pending supervisor reply, or type it now — only if the terminal is still in the state it was judged in. */
  async nudgeAction(id: string, action: "cancel" | "now", peer: PeerInfo | null = null): Promise<boolean> {
    const p = this.nudges.get(id);
    if (!p) return false;
    clearTimeout(p.timer);
    this.nudges.delete(id);
    this.nudgeDone.add(p.key);
    if (action === "cancel") return true;
    // Wołane z timera przez `void` — wyjątek hosta (np. getIcon w faktach) nie może uciec jako unhandled rejection.
    try {
      if (!this.host.terminal(p.termId) || !this.masterState.nudges) return false;
      const [sid, state] = p.key.split("|");
      return await this.send(sid, state, p.termId, p.text, "nudge", "nudge", peer);
    } catch {
      return false;
    }
  }

  // ── Wysyłka ─────────────────────────────────────────────────────────────────

  /** Bramka rdzenia (część dawnego dockInputReady, której host nie sprawdzi): świeży feed CLI,
   *  interaktywna bezczynna sesja z pid, brak otwartej decyzji, ten sam stan transkryptu,
   *  tryb (retry: błąd sieci i potwierdzone połączenie ≤45 s; nudge: włączone nudge) i na końcu
   *  żywe pochodzenie claude od helpera PTY. Fail closed. */
  private coreReady(sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo, ptyPid: number | null, mode: HostSendMode): boolean {
    const feed = this.claudeAgents;
    const now = this.now();
    if (!this.server || !feed?.ok || now - feed.lastSuccessAt > 10_000
      || !ca || ca.sessionId !== sid || ca.kind !== "interactive"
      || ca.status !== "idle" || ca.state === "working" || ca.state === "blocked"
      || !ca.pid || !ptyPid || this.server.hasPending(sid)
      || String(Math.round(tr.mtime)) !== state) return false;
    if (mode === "retry") {
      const connection = this.conn.snapshot();
      if (!tr.networkError || tr.lastEvent !== "error" || connection.online !== true
        || now - connection.checkedAt > 45_000 || connection.checkedAt > now) return false;
    } else if (mode === "nudge" && !this.masterState.nudges) return false;
    return this.isLiveDescendant(ca.pid, ptyPid);
  }

  /** Bramka dla wiersza: fakty hosta (jak host-ready("")) + bramka rdzenia. */
  private factReady(sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo, fact: HostTerminalFact, mode: HostSendMode): boolean {
    if (!fact.stdinWritable || fact.tracker?.status === "working" || !fact.editorEmpty) return false;
    return this.coreReady(sid, state, ca, tr, fact.ptyPid, mode);
  }

  private canRetry(sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo, fact: HostTerminalFact): boolean {
    return !this.input.busyTerm(fact.termId) && !fact.sending && !this.retried.has(`${sid}|${state}`)
      && this.factReady(sid, state, ca, tr, fact, "retry");
  }

  /** Retries, nudges i Glauka idą przez InputService tą samą dwufazową ścieżką co dawniej: bramka →
   *  typeText (host: gotowość, tekst, echo) → bramka → submit (host: gotowość z tekstem, Enter).
   *  Żaden Enter nie przeżyje stop(), zmienionego szkicu, nowego stanu transkryptu ani zmiany
   *  pid/cwd. InputService dokłada mutex, audyt, `confirmed` i limit nudge 12/h. */
  private async send(sid: string, state: string, termId: string, text: string, mode: HostSendMode, caller: InputCaller, peer: PeerInfo | null): Promise<boolean> {
    const r = await this.input.send({ target: `c:${sid}`, text, mode, caller, peer, pin: { termId, state } });
    if (r.outcome !== "sent") return false;
    if (mode !== "commander") this.nudgeLog.set(sid, { text, at: this.now() });
    return true;
  }

  private async sendCommanderPrompt(id: string, sid: string, prompt: string, peer: PeerInfo | null = null): Promise<{ ok: boolean; message: string; say?: string }> {
    const row = this.collect().find((a) => a.id === id);
    if (row?.provider === "codex") return this.sendCodexPrompt(row, sid, prompt, peer);
    const fact = this.factForRow(id);
    const ca = dedupeClaudeAgents(this.claudeAgents?.list() ?? []).get(sid);
    const tr = ca ? this.claudeAgents?.transcript(ca) : null;
    if (!row?.canPrompt || row.sessionId !== sid || !fact || !tr) {
      this.input.auditRefusal("commander", peer, "not-ready", sid, id);
      return { ok: false, message: "Terminal nie jest gotowy: agent pracuje, czeka na decyzję, ma szkic lub utracił połączenie z tablicą." };
    }
    const ok = await this.send(sid, String(Math.round(tr.mtime)), fact.termId, prompt, "commander", "commander", peer);
    return { ok, message: ok ? "Prompt wysłany do terminala." : "Nie wysłano Enter. Stan terminala się zmienił lub nie można potwierdzić całego tekstu. Otwórz terminal i sprawdź szkic." };
  }

  /** Glauka's prompt to a Codex session (after a person's click on Send): InputService types it into the Codex composer of the
   *  host terminal only when the session is proven idle, presses Enter once, and the send counts only when the session
   *  file shows a new turn. Three honest results: sent and confirmed, not typed (with the reason), typed but no new turn. */
  private async sendCodexPrompt(row: DockAgent, sid: string, prompt: string, peer: PeerInfo | null): Promise<{ ok: boolean; message: string; say?: string }> {
    // Typing and waiting share one budget, so the app (limit 10 s on the send route) gets the honest result, not a timeout.
    const end = Date.now() + (this.deps.codexSendBudgetMs ?? CODEX_SEND_BUDGET_MS);
    const n = row.name;
    if (row.sessionId !== sid) {
      this.input.auditRefusal("commander", peer, "not-ready", sid, row.id);
      return { ok: false, message: "session-changed", say: `${n} started a new session. Pick it again to send.` };
    }
    const r = await this.input.send({ target: row.id, text: prompt, mode: "commander", caller: "commander", peer });
    if (r.outcome === "typed-not-submitted") return { ok: false, message: "typed-not-submitted", say: `The prompt is in ${n}'s prompt, but Enter was not pressed. Check it there.` };
    if (r.outcome === "refused") return { ok: false, message: r.reason ?? "refused", say: codexRefusalText(n, r.reason) };
    for (;;) {
      const last = this.input.lastSendOf(sid);
      if (!last || last.requestId !== r.requestId) break;
      if (last.confirmed === true) return { ok: true, message: "Codex started a turn." };
      if (!last.awaiting || Date.now() > end) break;
      await new Promise((res) => { const t = setTimeout(res, Math.max(10, Math.min(200, end - Date.now()))); t.unref?.(); });
    }
    return { ok: false, message: "unconfirmed", say: `Typed into ${n} and pressed Enter, but its session file shows no new turn. Check ${n} before you send again.` };
  }

  /** Only explicit network failures at an empty Claude prompt are eligible.
   * Busy agents, permission dialogs, typed drafts and external terminals stay untouched. */
  async retryAgents(ids: string[], peer: PeerInfo | null = null): Promise<{ ok: boolean; results: { id: string; ok: boolean; error?: string }[] }> {
    const generation = this.gen;
    const agents = this.collect();
    const results: Array<{ id: string; ok: boolean; error?: string }> = [];
    for (const id of [...new Set(ids)]) {
      const a = agents.find((item) => item.id === id);
      const fact = this.factForRow(id);
      const ca = a?.sessionId ? dedupeClaudeAgents(this.claudeAgents?.list() ?? []).get(a.sessionId) : undefined;
      const tr = ca ? this.claudeAgents?.transcript(ca) : null;
      const state = tr ? String(Math.round(tr.mtime)) : "";
      if (generation !== this.gen || !a?.canRetry || !a.sessionId || !fact || !tr || !this.canRetry(a.sessionId, state, ca, tr, fact)) {
        results.push({ id, ok: false, error: "Ta sesja wymaga otwarcia terminala." });
        continue;
      }
      this.retried.add(`${a.sessionId}|${state}`);
      // Peer z guardu /api/retry (do audytu); wywołanie bez serwera = klient nieustalony.
      const ok = await this.send(a.sessionId, state, fact.termId, "kontynuuj", "retry", "retry", peer ?? { pid: null, kind: "unknown" });
      results.push(ok ? { id, ok: true } : { id, ok: false, error: "Nie wysłano Enter. Otwórz terminal i sprawdź jego stan." });
    }
    return { ok: results.length > 0 && results.every((r) => r.ok), results };
  }

  // ── Wznawianie i fokus ──────────────────────────────────────────────────────

  /** Board "Resume" on a closed session: a new host terminal in the session's own folder runs
   *  `claude -r <id>` and is bound to that session, so the row turns live again. */
  async resumeAgent(dockId: string, opts: { terminalApp?: boolean } = {}): Promise<DockResumeResult> {
    const live = this.collect();
    const hit = live.find((a) => a.id === dockId);
    if (hit) return { ok: false, status: 409, error: "This session is still open." };
    const sid = dockId.startsWith("c:") ? dockId.slice(2) : null;
    if (!sid) return { ok: false, status: 404, error: "Unknown session." };
    const running = dedupeClaudeAgents(this.claudeAgents?.list() ?? []).get(sid);
    if (live.some((a) => a.sessionId === sid) || running?.pid) return { ok: false, status: 409, error: "This session is still open." };
    // A double tap must not open two terminals while the first one is still being created.
    if (this.resuming.has(sid)) return { ok: false, status: 409, error: "This session is already being resumed." };
    this.resuming.add(sid);
    try { return await this.resumeSession(sid, running?.cwd ?? "", opts.terminalApp !== false); }
    finally { this.resuming.delete(sid); }
  }

  private async resumeSession(sid: string, runningCwd: string, terminalApp = true): Promise<DockResumeResult> {
    const rec = this.registry?.get(sid) ?? null;
    const cwd = rec?.cwd || runningCwd;
    let hasTranscript = false;
    try { hasTranscript = !!cwd && await this.fs.exists(transcriptPath(cwd, sid)); } catch {}
    if (!hasTranscript) return { ok: false, status: 404, error: "The session transcript no longer exists." };
    let folderOk = false;
    try { folderOk = await this.fs.isDir(cwd); } catch {}
    if (!folderOk) return { ok: false, status: 404, error: "The session folder no longer exists." };
    // A real title names (and locks) the terminal; a fallback like "x · terminal 3" would be stale.
    const title = rec && !isFallbackDockName(rec.name) && !isCliPlaceholder(rec.name) ? rec.name : undefined;
    const r = await this.host.openResume({ sessionId: sid, cwd, ...(title !== undefined ? { title } : {}) });
    if (!r.ok) {
      // Brak hosta z widokiem terminali (404): `claude -r` w nowym oknie Terminal.app.
      // KLIK: skok z widgetu (`open: false`) nie otwiera okna Terminal.app — tylko terminal w Obsidianie.
      const cmd = terminalApp && r.status === 404 && this.terminalApp && this.bin ? resumeCommand(cwd, this.bin, sid) : null;
      if (cmd) {
        const o = await this.terminalApp!.openInNewWindow(cmd);
        if (o.ok) { this.registry?.markResumed(sid, this.now()); void this.seedCardFromWork(sid); return { ok: true, id: `c:${sid}` }; }
      }
      return { ok: false, status: r.status, error: r.error };
    }
    this.registry?.markResumed(sid, this.now());
    void this.seedCardFromWork(sid);
    return { ok: true, terminal: r.slot.index, id: `p:${r.view.index}:${r.slot.termNo}` };
  }

  // ── Archiwum pracy ──────────────────────────────────────────────────────────

  /** Archiwum w `<autopilot>/vault/work` (ta sama instancja co w galerii); bez dziennika nie ma archiwum. */
  workArchive(): WorkArchive | null {
    const dir = this.deps.journalDir;
    return dir ? workArchiveFor(join(autopilotDirFor(dir), "vault")) : null;
  }

  /** Koniec sesji: ostatnie odświeżenie karty (gdy Glauka nie przeczytała końca rozmowy), wpis w archiwum, karta robocza
   *  znika. Rejestr zna tylko sesje Claude Code: karta Codexa nie trafia do archiwum. */
  async fileWork(rec: DockSessionRecord): Promise<void> {
    const archive = this.workArchive();
    const judge = this.judge;
    const cards = judge?.cards ?? null;
    if (!archive || !cards || rec.closedAt === null) return;
    const id = cardId("claude", rec.sid);
    let card = await cards.get(id).catch(() => null);
    const tr = this.claudeAgents?.transcript({ sessionId: rec.sid, cwd: rec.cwd }) ?? null;
    const sig = tr ? String(Math.round(tr.mtime)) : "";
    if (judge && this.masterState.judge && sig && card?.sig !== sig && !card?.facts) {
      judge.want({ sid: rec.sid, sig, cwd: rec.cwd, screen: () => "", priority: 5, facts: "session ended; the terminal is closed" });
      const until = this.now() + WORK_LAST_READ_MS;
      while (judge.isJudging(rec.sid) && this.now() < until) await new Promise((r) => { const t = setTimeout(r, 250); t.unref?.(); });
      card = await cards.get(id).catch(() => null);
    }
    if (!card) return;
    const entry = await archive.file({ sid: rec.sid, provider: "claude", card, agent: rec.name, cwd: rec.cwd, model: rec.model,
      startedAt: rec.firstSeen, endedAt: rec.closedAt, private: looksPrivate(rec.cwd) }).catch(() => null);
    if (entry) await cards.remove(id);
  }

  /** Wznowienie sesji z archiwum: karta zasiana z wpisu, jeśli roboczej karty już nie ma. */
  private async seedCardFromWork(sid: string): Promise<void> {
    const cards = this.judge?.cards ?? null;
    const archive = this.workArchive();
    if (!cards || !archive) return;
    const id = cardId("claude", sid);
    if (await cards.get(id).catch(() => null)) return;
    const seed = await archive.seedCard(id).catch(() => null);
    if (seed) await cards.put(seed);
  }

  /** Switch to (or open) the terminal for this agent and bring the app forward.
   *  `open: false` (widget, UX1 P1): only an existing terminal — no `claude attach` terminal or new Terminal window
   *  for a background session ("elsewhere" instead). `onApp` reports which app got the focus.
   *  KLIK (16.11): `resume: true` = zamknięta sesja wznawia się w nowym terminalu Obsidiana (bez okna Terminal.app przy
   *  `open: false`); host w karencji → ponowienie do `jumpWait.budgetMs`; rozmowa aplikacji Codex → `codex://threads/<id>`;
   *  `onReason` podaje klasę wyniku (`JumpReason`). Każdy skok = jeden wpis `focus.jump` w dzienniku (bez id i nazw). */
  async focusAgent(dockId: string, opts: FocusOpts = {}): Promise<DockFocusResult> {
    const t0 = Date.now();
    const j: JumpTrace = { kind: dockId.startsWith("p:") ? "p" : "c", reason: null, app: null, waits: 0 };
    // ODMOWY (16.11): odmowa peer guard przy otwieraniu (attach, wznowienie, link Codexa) ma własną klasę — wcześniej
    // kończyła się bezimiennym „no-terminal”, także gdy samą aplikację wzięto za agenta.
    let refused = false;
    const mayOpen = opts.mayOpen;
    const r = await this.focusAgentNow(dockId, {
      ...opts,
      ...(mayOpen ? { mayOpen: async () => { const ok = await mayOpen(); if (!ok) refused = true; return ok; } } : {}),
      onApp: (a) => { j.app = a; try { opts.onApp?.(a); } catch {} },
    }, j);
    const reason: JumpReason = j.reason ?? (r === "focused" ? "terminal" : refused ? "agent-caller" : "no-terminal");
    try { opts.onReason?.(reason); } catch {}
    this.deps.log?.("focus.jump", { kind: j.kind, result: r, reason, app: appClass(j.app), waits: j.waits, ms: Date.now() - t0 });
    // R3 C1 (S3): fokus terminala wiersza (widget, tablica „Open”, /api/focus-tab) = właściciel ogląda wyniki. Tylko
    // gdy terminal naprawdę stanął przed właścicielem — „elsewhere” (sesja w tle, okno się nie otworzyło) to nie obejrzenie.
    if (r === "focused" || r === "opened") { try { this.ledger.markSeenFor(dockId, this.sidOfRow(dockId), "focus", this.now()); } catch { /* dodatek */ } }
    return r;
  }

  /** Stan hostów terminali Obsidiana: połączony, w karencji (HOST-IDLE) albo brak. */
  private obsidianHosts(): "up" | "reconnecting" | "none" {
    const h = this.host as TerminalHost & { hosts?: () => { app: string; reconnecting?: true }[] };
    if (typeof h.hosts !== "function") return h.hello?.app === "obsidian" ? "up" : "none";
    let list: { app: string; reconnecting?: true }[] = [];
    try { list = h.hosts(); } catch { return "none"; }
    const obs = list.filter((x) => x.app === "obsidian");
    if (obs.some((x) => !x.reconnecting)) return "up";
    return obs.length ? "reconnecting" : "none";
  }

  /** Fokus terminala hosta z ponowieniem w karencji: fakt w karencji (`reconnecting`) albo host Obsidiana chwilowo
   *  rozłączony → próba co `stepMs`, aż host wróci (najwyżej `budgetMs`). `wait: false` = jedna próba. */
  private async focusFact(find: () => HostTerminalFact | null, j: JumpTrace, report: (app: string | null) => void,
    wait = true): Promise<"focused" | "gone" | "reconnecting"> {
    const w = this.deps.jumpWait ?? JUMP_WAIT_DEFAULT;
    const steps = waitSteps(w);
    for (let i = 0; ; i++) {
      const fact = find();
      if (fact && (await this.host.focus(fact.termId)) === "focused") { report(this.hostAppOf(fact.termId)); return "focused"; }
      const waiting = wait && (!!fact?.reconnecting || this.obsidianHosts() === "reconnecting");
      if (!waiting) return "gone";
      if (i >= steps) return "reconnecting";
      j.waits++;
      await w.sleep(w.stepMs);
    }
  }

  private async focusAgentNow(dockId: string, opts: FocusOpts, j: JumpTrace): Promise<DockFocusResult> {
    this.seen.set(dockId, this.now());
    const report = (app: string | null) => { if (app) { try { opts.onApp?.(app); } catch {} } };
    const why = (r: JumpReason) => { j.reason = r; };
    const m = ROW_RE.exec(dockId);
    if (m) {
      const view = Number(m[1]), termNo = Number(m[2]);
      const r = await this.focusFact(() => this.host.terminals().find((f) => f.view.index === view && f.slot.termNo === termNo) ?? null, j, report);
      if (r === "reconnecting") why("reconnecting");
      return r === "focused" ? "focused" : "gone";
    }
    const sid = dockId.slice(2);
    const ca = dedupeClaudeAgents(this.claudeAgents?.list() ?? []).get(sid);
    const chain = ca?.pid && ca.kind !== "background" ? this.chainOf(ca.pid) : [];
    const bound = () => this.host.terminals().find((f) => f.boundSessionId === sid || (f.ptyPid !== null && chain.includes(f.ptyPid))) ?? null;
    // Czekamy na hosta tylko wtedy, gdy terminal tej sesji MA być w Obsidianie (proces pod Obsidianem albo fakt w karencji).
    const inObsidian = !!ca?.pid && ca.kind !== "background" && this.hostOf(ca.pid).app === "Obsidian";
    const first = await this.focusFact(bound, j, report, inObsidian || !!bound()?.reconnecting);
    if (first === "focused") return "focused";
    if (first === "reconnecting") { why("reconnecting"); return "elsewhere"; }
    const rec = this.sessions?.state.sessions[sid] ?? null;
    // Rozmowa aplikacji Codex: link do tej rozmowy; bez linku (albo gdy `open` zawiedzie) — sama aplikacja na wierzch.
    if (!ca && isCodexDesktop(rec)) return this.openCodex(sid, opts, j, report);
    // Sesja bez wiersza CLI (np. demon bez `claude agents`): pid z rekordu hooków albo z ProcTable.
    const pid = ca?.pid ?? (this.terminalApp ? this.livePid(sid, rec, undefined, false) : null);
    if (!ca && !pid) {
      // Zamknięta sesja z pamięci tablicy: nowy terminal w Obsidianie z `claude -r` (odwracalne — terminal można zamknąć).
      if (opts.resume && this.registry?.get(sid)) return this.resumeFromJump(dockId, opts, j, report);
      return "gone";
    }
    // A background session runs headless — open a host terminal attached to it (not for `open: false`).
    if (ca?.kind === "background" && opts.open === false) { why("background"); return "elsewhere"; }
    if (ca?.kind === "background" && ca.shortId && /^[0-9a-f-]+$/.test(ca.shortId)) {
      const r = await this.host.openAttach({ sessionId: sid, shortId: ca.shortId, name: ca.name });
      if (r.ok) return "opened";
      // 404 = host nie ma widoku terminali → `claude attach` w nowym oknie Terminal.app; bez niego jak
      // dawniej: aplikacja-gospodarz.
      if (r.status !== 404) return "elsewhere";
      const cmd = this.terminalApp && this.bin ? attachCommand(this.bin, ca.shortId) : null;
      if (cmd) {
        // Podwójne kliknięcie nie otwiera dwóch okien (jak `resuming` przy resume).
        if (this.attaching.has(sid)) return "opened";
        this.attaching.add(sid);
        try {
          // Peer guard /api/focus: agent nie otwiera sobie okien z `claude attach`.
          if (opts.mayOpen && !(await opts.mayOpen())) return "elsewhere";
          return (await this.terminalApp!.openInNewWindow(cmd)).ok ? "opened" : "elsewhere";
        } finally { this.attaching.delete(sid); }
      }
    }
    if (!pid) return "elsewhere";
    let h = this.hostOf(pid);
    // Świeży proces (≤ 2 s od startu) nie jest jeszcze w migawce ProcTable: jedno odświeżenie zamiast
    // dawnego synchronicznego `ps`, żeby skok nie kończył się „elsewhere".
    if (h.app === null) {
      try { await this.refreshProcs(); } catch {}
      h = this.hostOf(pid);
    }
    // Sesja w Terminal.app: karta po tty (window id + tty), nie „repeat with w in windows".
    if (this.terminalApp && h.app === "Terminal" && h.tty) {
      let f = await this.terminalApp.focusTab(h.tty);
      // mismatch = na wierzchu inna karta (wyścig z aktywacją) — jedna powtórka, potem uczciwe „elsewhere".
      if (f === "mismatch") f = await this.terminalApp.focusTab(h.tty);
      if (f === "tcc") why("automation");
      if (f !== "focused") return "elsewhere";
      report("terminal");
      return "focused";
    }
    // KLIK: proces żyje pod Obsidianem, host jest połączony, a terminala nie ma (zamknięty widok, stara instancja
    // wtyczki) — samo wyciągnięcie Obsidiana niczego by nie pokazało.
    if (h.app === "Obsidian" && this.obsidianHosts() === "up") { why("terminal-closed"); return "elsewhere"; }
    // C-7: sesja aplikacji Claude — aplikacja na wierzch (`open -b`), bez wewnętrznej binarki agenta i bez zgadywania linku.
    if (hostClient(h) === "claude-app") return this.openClaudeApp(opts, j, report);
    // An interactive session in another app — bring that app (and its tab) forward.
    if (await this.focusHostApp(h, this.terminalApp)) { report("other"); return "focused"; }
    return "elsewhere";
  }

  /** Skok do zamkniętej sesji (KLIK 3b): wznowienie w nowym terminalu Obsidiana tą samą drogą co „Resume” tablicy.
   *  Host w karencji → czekamy, aż wróci; `open: false` → bez okna Terminal.app. Peer guard jak przy otwieraniu okna. */
  private async resumeFromJump(dockId: string, opts: FocusOpts, j: JumpTrace, report: (app: string | null) => void): Promise<DockFocusResult> {
    if (opts.mayOpen && !(await opts.mayOpen())) return "elsewhere";
    const w = this.deps.jumpWait ?? JUMP_WAIT_DEFAULT;
    for (let i = 0, n = waitSteps(w); i < n && this.obsidianHosts() === "reconnecting"; i++) { j.waits++; await w.sleep(w.stepMs); }
    const r = await this.resumeAgent(dockId, { terminalApp: opts.open !== false });
    if (r.ok) {
      j.reason = "resumed";
      report(r.id?.startsWith("p:") ? "obsidian" : "terminal");
      return "opened";
    }
    // Drugie kliknięcie w trakcie wznawiania: terminal już powstaje.
    if (r.status === 409 && /being resumed/i.test(r.error)) { j.reason = "resumed"; report("obsidian"); return "opened"; }
    j.reason = r.status === 404 && /transcript|folder/i.test(r.error) ? "transcript-gone"
      : this.obsidianHosts() === "reconnecting" ? "reconnecting" : "no-terminal";
    return r.status === 409 ? "elsewhere" : "gone";
  }

  /** Rozmowa aplikacji Codex (KLIK 4): `codex://threads/<id>`; gdy link nie wyjdzie — aplikacja na wierzch i zdanie. */
  private async openCodex(sid: string, opts: FocusOpts, j: JumpTrace, report: (app: string | null) => void): Promise<DockFocusResult> {
    j.kind = "codex";
    if (opts.mayOpen && !(await opts.mayOpen())) return "elsewhere";
    const url = codexThreadUrl(sid);
    if (url && (await (this.deps.openUrl ?? openUrl)(url))) { j.reason = "codex-thread"; report("codex"); return "opened"; }
    j.reason = "codex-app";
    if (await (this.deps.openBundle ?? openBundle)(CODEX_BUNDLE_ID)) report("codex");
    return "elsewhere";
  }

  /** Sesja aplikacji Claude (C-7): `open -b com.anthropic.claudefordesktop` i powód `claude-app` („elsewhere” — rozmowy
   *  nie da się wskazać, jak przy aplikacji Codex bez linku). Peer guard jak przy otwieraniu okna. */
  private async openClaudeApp(opts: FocusOpts, j: JumpTrace, report: (app: string | null) => void): Promise<DockFocusResult> {
    if (opts.mayOpen && !(await opts.mayOpen())) return "elsewhere";
    j.reason = "claude-app";
    if (await (this.deps.openBundle ?? openBundle)(CLAUDE_BUNDLE_ID)) report("claude");
    return "elsewhere";
  }

  /** Aplikacja hosta terminala (`obsidian`, `app`); null = nie wiadomo. */
  private hostAppOf(termId: string): string | null {
    const h = this.host;
    try {
      if (isRoutingHost(h)) return h.appFor?.(termId) ?? null;
      return h.hello?.app ?? null;
    } catch { return null; }
  }

  // ── Kanał „wpisz do terminala" (krok 11) ────────────────────────────────────

  /** Cel wysyłki: p:V:T → fakt hosta i sesja z wiązania; c:<sid> / goły UUID → sesja z dowodem
   *  życia (żywy rekord hooków, pid w ProcTable albo wiersz CLI) i ewentualnie jej terminal hosta.
   *  null = nieznany cel. Bez efektów ubocznych (bez sędziego, nudge i pamięci sesji). */
  private resolveInputTarget(target: string): ResolvedTarget | null {
    const facts = this.host.terminals();
    const feed = this.claudeAgents;
    const judgeDir = this.judge?.dir;
    const claude = dedupeClaudeAgents((feed?.list() ?? []).filter((a) => a.cwd !== judgeDir && a.cwd !== this.commanderInst?.cwd));
    const fresh = !!feed?.ok && this.now() - feed.lastSuccessAt < 10_000;
    const m = ROW_RE.exec(target);
    if (m) {
      const fact = facts.find((f) => f.view.index === Number(m[1]) && f.slot.termNo === Number(m[2]));
      if (!fact) return null;
      return { row: target, sid: this.bindTerminals(facts, claude, fresh).get(fact.termId) ?? null, fact };
    }
    const raw = target.startsWith("c:") ? target.slice(2) : target;
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(raw)) return null;
    const sid = raw.toLowerCase();
    const binds = this.bindTerminals(facts, claude, fresh);
    for (const [termId, bound] of binds) {
      if (bound !== sid) continue;
      const fact = facts.find((f) => f.termId === termId)!;
      return { row: `p:${fact.view.index}:${fact.slot.termNo}`, sid, fact };
    }
    const v = this.sessionView(sid);
    if (!v.rec && !v.pid && !v.ca && v.agent !== "codex") return null;
    // Codex row (`c:<sid>`) living in a terminal of the host: that terminal's facts, so InputService checks its screen.
    const codex = this.codexTerminal(this.sessions?.state.sessions[sid] ?? null);
    if (codex && !binds.has(codex.fact.termId)) return { row: `c:${sid}`, sid, fact: codex.fact };
    return { row: `c:${sid}`, sid, fact: null };
  }

  private sessionView(sid: string): SessionView {
    const feed = this.claudeAgents;
    const fresh = !!feed?.ok && this.now() - feed.lastSuccessAt < 10_000;
    const ca = dedupeClaudeAgents(feed?.list() ?? []).get(sid);
    const raw = this.sessions?.state.sessions[sid] ?? null;
    const pid = this.livePid(sid, raw, ca, fresh) ?? (raw?.agent === "codex" ? this.codexTerminal(raw)?.pid ?? null : null);
    const rec = raw && pid !== null && raw.phase !== "ended" ? raw : null;
    const cwd = rec?.cwd || ca?.cwd || raw?.cwd || "";
    const tr = feed && cwd ? feed.transcript({ sessionId: sid, cwd }) ?? null : null;
    return { rec, pid, ca, feedFresh: fresh, tr, feedSnapshotAt: feed ? feed.lastSnapshotAt ?? feed.lastSuccessAt : null, agent: raw && raw.phase !== "ended" ? raw.agent : null };
  }

  /** A Codex session in a terminal of the host: its hooks named that terminal (MC_TERMINAL_ID) and exactly one outermost
   *  live `codex` process runs under that terminal's PTY (fresh process table), and that process is this session's: a
   *  process that names its session (`codex resume <id>`) must name this one; a process that does not is this session's
   *  only when no other live Codex record names the same terminal (a session that never sent SessionEnd, or a nested
   *  run, would otherwise let a send meant for one session reach another). Anything less proves nothing: null. */
  private codexTerminal(rec: SessionRec | null): { fact: HostTerminalFact; pid: number } | null {
    if (!rec || rec.agent !== "codex" || rec.phase === "ended" || rec.phaseSrc === "restored" || !rec.terminal.mcTerminalId) return null;
    const termId = rec.terminal.mcTerminalId;
    const fact = this.host.terminals().find((f) => f.termId === termId);
    const t = this.procTable;
    if (!fact || fact.ptyPid === null || !t?.ok) return null;
    const under = t.agentSessions().filter((a) => a.agent === "codex" && t.ancestors(a.pid).some((p) => p.pid === fact.ptyPid));
    const pids = new Set(under.map((a) => a.pid));
    const outer = under.filter((a) => !t.ancestors(a.pid).some((p) => pids.has(p.pid)));
    if (outer.length !== 1) return null;
    const proc = outer[0];
    if (proc.sessionId) return proc.sessionId.toLowerCase() === rec.sid.toLowerCase() ? { fact, pid: proc.pid } : null;
    const rivals = Object.values(this.sessions?.state.sessions ?? {})
      .some((s) => s.sid !== rec.sid && s.agent === "codex" && s.phase !== "ended" && s.terminal.mcTerminalId === termId);
    return rivals ? null : { fact, pid: proc.pid };
  }

  /** POST /api/terminal/send (DockServerHooks). */
  terminalSend(body: { id: string; text: string; mode: "line" | "commander"; rev?: string }, peer: PeerInfo | null): Promise<InputResult> {
    return this.input.send({ target: body.id, text: body.text, mode: body.mode, ...(body.rev !== undefined ? { rev: body.rev } : {}), caller: "api", peer });
  }

  /** WP-REMOTE: API dla furtki telefonu; null, gdy serwer tablicy nie działa (furtka odpowiada wtedy 503). */
  /** Multiplayer (experimental): what the flow needs — live sessions, one guarded send through InputService
   *  (callers `peer` / `peer-answer`, a grant is still required there), confirmation, the marked turn from the
   *  transcript and Stop of a session. `sessionsRoot` = the Claude sessions directory (transcripts live under it). */
  multiplayerHost(sessionsRoot: string): FlowHost {
    const rows = () => (this.server?.local?.agents().agents ?? []).filter((a) => !a.closed && a.sessionId);
    const pathOf = (sid: string): string | null => {
      const row = rows().find((a) => a.sessionId === sid);
      const cwd = row?.cwd ?? this.sessions?.state.sessions[sid]?.cwd ?? "";
      return this.sessions?.state.sessions[sid]?.transcriptPath || (cwd ? transcriptPath(cwd, sid) : null);
    };
    const host: FlowHost = {
      sessions: (): FlowSession[] => rows().map((a) => {
        const st = this.input.status(a.id, "peer");
        return { sid: a.sessionId as string, name: a.name, cwd: a.cwd ?? null, agent: a.provider === "codex" ? "codex" : "claude",
          idle: st?.ready === true, terminalApp: st?.target === "terminal-app", pending: a.group === "needs",
          permissionMode: this.sessions?.state.sessions[a.sessionId as string]?.permissionMode ?? null };
      }),
      // Projects a new Codex task may run in: the board's projects (the flow checks each path again).
      projects: () => (this.projectList ? this.currentProjects().map((p) => ({ cwd: p.cwd, name: p.label })) : []),
      // The session that asks (an agent's request to a person): the board row whose live process is in the caller's
      // process chain. None, or more than one (a session started inside another), is no answer.
      sessionOfChain: (chain) => {
        const feed = this.claudeAgents;
        const fresh = !!feed?.ok && this.now() - feed.lastSuccessAt < 10_000;
        const cas = dedupeClaudeAgents(feed?.list() ?? []);
        const found = new Set<string>();
        for (const a of rows()) {
          const sid = a.sessionId as string;
          const raw = this.sessions?.state.sessions[sid] ?? null;
          const pid = this.livePid(sid, raw, cas.get(sid), fresh) ?? (raw?.agent === "codex" ? this.codexTerminal(raw)?.pid ?? null : null);
          if (pid !== null && chain.includes(pid)) found.add(sid);
        }
        return found.size === 1 ? [...found][0] : null;
      },
      send: (r) => this.input.send({ target: r.sid, text: r.text, mode: "commander", caller: r.caller, grant: r.grant }),
      confirmed: async (requestId, sid) => {
        for (let i = 0; i < 30; i++) {
          const l = this.input.lastSendOf(sid);
          if (!l || l.requestId !== requestId) return null;
          if (!l.awaiting) return l.confirmed;
          await new Promise((res) => setTimeout(res, 250));
        }
        return null;
      },
      readTurn: (sid, marker) => readTurnFromTranscript(sessionsRoot, pathOf(sid), sid, marker),
      readLive: (sid, marker, cursor) => readLiveFromTranscript(sessionsRoot, pathOf(sid), sid, marker, cursor),
      interrupt: async (sid) => {
        const row = rows().find((a) => a.sessionId === sid);
        if (!row) return false;
        try { await this.interruptNow(row.id, null); return true; } catch { return false; }
      },
      // A draft of an answer (multiplayer/draft.ts): the board rows, the person's consent to past prompts and, only
      // with it, the last prompts of the Recent window, the bottom of each terminal screen, Glauka's Claude Code binary
      // and the conversation's model. One source per draft: the Recent window is read at most once for it.
      draft: (): DraftSource => this.draftSource(rows),
      onTurnEnd: (cb) => {
        let off: (() => void) | null = null;
        let stopped = false;
        const attach = () => {
          if (stopped) return;
          const s = this.sessions;
          if (!s) { const t = setTimeout(attach, 1000); t.unref?.(); return; }
          off = s.onChange((_st, info) => {
            const ev = info.event;
            if (ev && (ev.kind === "stop" || ev.kind === "stop.failure")) cb(ev.sid, ev.kind === "stop.failure");
          });
        };
        attach();
        return () => { stopped = true; off?.(); };
      },
    };
    // Etap 2 ("Start an agent"): a new Claude Code session, without a first prompt, in the board's project at this real
    // path (the same start as the board's "+": its checks, its limit and its terminal). null = no such project or no start.
    const spawn = async (cwd: string): Promise<string | null> => {
      const start = this.spawnAgent;
      if (!start || !this.projectList) return null;
      let proj: ProjectRow | undefined;
      for (const p of this.currentProjects()) {
        if (!p.cwd || !p.canSpawn) continue;
        const real = await fsRealpath(p.cwd).catch(() => null);
        if (real === cwd) { proj = p; break; }
      }
      if (!proj) return null;
      try {
        const r = await start({ project: proj.id, prompt: null, provider: "claude", name: null, target: "auto", hostId: null }, null);
        return r.sessionId;
      } catch { return null; }
    };
    return Object.assign(host, { spawn });
  }

  /** Sources of one draft of an answer to another person (see `multiplayer/draft.ts`). The consent is the one the app
   *  shows as `agents.past-prompts` (the prompt collection's consent, asked through the Recent route with a window of
   *  0, which reads no file); without it the Recent window is never asked. A project that looks private gives no screen. */
  private draftSource(rows: () => DockAgent[]): DraftSource {
    const prompts = (o: Record<string, unknown>) => {
      const c = this.commanderInst as (Commander & { glaukaPrompts?: Commander["glaukaPrompts"] }) | null;
      return c && typeof c.glaukaPrompts === "function" ? c.glaukaPrompts("/api/glauka/recent", o) : Promise.resolve(null);
    };
    let window: Promise<{ at: number; sid: string; kind: string; text: string }[]> | null = null;
    const recent = async () => {
      const r = await prompts({ op: "get", n: 100 });
      const w = r && r.status === 200 ? (r.body as { window?: { entries?: unknown } }).window : null;
      return Array.isArray(w?.entries) ? w.entries as { at: number; sid: string; kind: string; text: string }[] : [];
    };
    const STATE: Record<string, string> = { needs: "waiting for a decision", working: "working", done: "done", idle: "idle", terminal: "terminal" };
    return {
      agents: () => rows().map((a) => ({ sid: a.sessionId as string, name: a.name, project: a.cwd ? projectName(a.cwd) : null,
        state: STATE[a.group] ?? "idle", now: a.report?.now || null })),
      pastPromptsAllowed: async () => (await prompts({ op: "get", n: 0 }))?.status === 200,
      recentPrompts: async (sid) => {
        const short = shortSid(sid);
        const all = await (window ??= recent());
        return all.filter((e) => e && e.sid === short && e.kind === "prompt" && typeof e.text === "string")
          .sort((a, b) => a.at - b.at).map((e) => e.text);
      },
      screenTail: async (sid) => {
        const row = rows().find((a) => a.sessionId === sid);
        if (!row || (row.cwd && looksPrivate(row.cwd))) return "";
        const termId = this.factForRow(row.id)?.termId;
        return termId ? (await this.host.readRecentLines(termId, 40)).join("\n") : "";
      },
      claudeBin: () => this.bin,
      model: () => this.glaukaModelState.choice("conversation"),
    };
  }

  remoteApi(): RemoteCoreApi | null {
    const local = this.server?.local;
    if (!local) return null;
    return {
      agents: () => local.agents(),
      widget: (path, body, peer) => local.widget(path, body, peer),
      viewerLease: (viewerId, ready) => local.viewerLease(viewerId, ready),
      inputStatus: (id) => this.input.status(id, "remote"),
      send: (req, peer) => this.input.send({ target: req.id, text: req.text, mode: req.mode, caller: "remote", peer }),
      interrupt: async (id, peer) => {
        try { return await this.interruptNow(id, peer); }
        catch (e) {
          if (e instanceof ProjectError) return { ok: false, status: e.status, error: e.body.error };
          throw e;
        }
      },
      ownerIdleMs: () => this.idle.get(),
      onSessionChange: (cb) => { this.remoteListeners.add(cb); return () => { this.remoteListeners.delete(cb); }; },
      closedSessions: () => {
        const live = new Set(local.agents().agents.filter((a) => !a.closed && a.sessionId).map((a) => a.sessionId as string));
        return this.registry?.closedRows(this.now(), live) ?? [];
      },
      sessionFile: (id) => {
        const row = local.agents().agents.find((a) => a.id === id && !a.closed);
        const sid = row ? row.sessionId ?? null : id.startsWith("c:") ? id.slice(2) : null;
        const ended = row ? null : this.registry?.closedRows(this.now()).find((a) => a.sessionId === sid) ?? null;
        if (!row && !ended) return null;
        const provider = row?.provider === "codex" ? "codex" : "claude";
        const cwd = (row ?? ended)?.cwd ?? "";
        const hook = sid ? this.sessions?.state.sessions[sid]?.transcriptPath ?? null : null;
        const path = provider === "codex" || !sid ? null : hook || (cwd ? transcriptPath(cwd, sid) : null);
        return { provider, sid, path, ended: !row, endedAt: ended?.closedAt ?? null, name: (row ?? ended)!.name };
      },
      closeInfo: () => {
        const tidied = new Set<string>();
        for (const a of local.agents().agents) if (!a.closed && this.tidyBook.isDismissed(a.sessionId)) tidied.add(a.id);
        const closing = new Set<string>();
        for (const p of this.focus.state().closing) for (const id of p.ids) closing.add(id);
        return { tidied, closing };
      },
      close: async (ids, opts, peer) => {
        try {
          const r = await this.focus.close(ids, opts);
          this.deps.log?.("focus.close.request", { n: ids.length, peer: peer.kind });
          return { ok: true, closing: r.closing, skipped: r.skipped };
        } catch (e) {
          if (e instanceof FocusError) return { ok: false, status: e.status, error: e.body.error };
          throw e;
        }
      },
      undoClose: (closeId) => this.focus.undo(closeId),
      dismiss: async (id, peer) => {
        try { await this.dismissAgent(id, peer); return { ok: true }; }
        catch (e) {
          if (e instanceof TidyError) return { ok: false, status: e.status, error: e.code };
          throw e;
        }
      },
      undismiss: (id) => {
        const row = local.agents().agents.find((a) => a.id === id && !a.closed);
        return !!row?.sessionId && this.tidyBook.undismiss(row.sessionId);
      },
      glauka: () => {
        const cmd = this.commanderInst;
        return cmd ? phoneGlauka(cmd, { ...(local.decorate ? { decorate: (rows: DockAgent[]) => local.decorate!(rows) } : {}), card: (id) => this.agentCard(id, "get") }) : null;
      },
    };
  }

  /** GET /api/input/<id> (DockServerHooks). */
  inputStatus(id: string): InputStatus | null {
    return this.input.status(id);
  }

  inputInfo(): { capabilities: object; stats: object } {
    return { capabilities: this.input.capabilities(), stats: this.input.stats() };
  }

  auditInputRefusal(caller: InputCaller, peer: PeerInfo | null, reason: InputReason): void {
    this.input.auditRefusal(caller, peer, reason);
  }

  // ── Ustawienia ──────────────────────────────────────────────────────────────

  master(): DockMasterSettings {
    return this.masterState;
  }

  async setMaster(patch: Partial<DockMasterSettings>): Promise<DockMasterSettings> {
    const before = this.masterState;
    const next = { ...this.masterState, ...patch };
    this.masterState = next;
    if (!next.nudges) for (const id of [...this.nudges.keys()]) void this.nudgeAction(id, "cancel");
    try { await this.deps.persistence.save({ dockJudge: next.judge, dockNudges: next.nudges }); }
    catch (e) {
      // Nieudany zapis: włącznik wraca do stanu sprzed zmiany (jak plik), wywołujący dostaje błąd.
      if (this.masterState === next) this.masterState = before;
      throw e;
    }
    return this.masterState;
  }

  settings(): DockBoardSettings {
    return this.settingsState;
  }

  async setSettings(patch: DockSettingsPatch): Promise<DockBoardSettings> {
    // Plugin data is the source of truth; the in-memory copy only mirrors it.
    // Old preset names stored in dockTheme migrate here (dark + that accent).
    const data = (await this.deps.persistence.load()) ?? {};
    const before = this.settingsState;
    const next = applyDockSettingsPatch(readDockSettings(data), patch);
    this.settingsState = next;
    // Zapis tylko kluczy, których dotyka łatka: przepisanie całości utrwaliłoby wartość z innej, jeszcze
    // niezapisanej zmiany, a porównanie z danymi wczytanymi na początku pominęłoby klucz, który inna
    // nakładająca się zmiana właśnie ustawiła na coś innego.
    const changed = dockSettingsPatchData(next, patch);
    try { await this.deps.persistence.save(changed); }
    catch (e) {
      if (this.settingsState === next) this.settingsState = before;
      else {
        // Późniejsza zmiana zbudowana na tej: kopia w pamięci wraca do tego, co magazyn trzyma po cofnięciu.
        try { this.settingsState = readDockSettings((await this.deps.persistence.load()) ?? {}); } catch { /* zostaje bieżąca */ }
      }
      throw e;
    }
    return this.settingsState;
  }

  /** Profil właściciela (K0-14): jedno źródło dla commandera, zadań i rutyn; czytany przy każdym
   *  wywołaniu, więc zmiana z POST /api/config działa bez restartu. Embedded: `defaultDockProfile()`. */
  profile(): DockProfile {
    return this.deps.profile?.() ?? defaultDockProfile();
  }

  private async configView(config: ConfigAccess): Promise<DockConfigView> {
    const state = await config.get();
    let daemonTranscription = false;
    try { daemonTranscription = this.commanderInst?.capabilities().transcription === true; } catch {}
    return { ...state, voice: { ...state.voice, daemonTranscription } };
  }

  // ── Runda focus: obserwacja, alarm, zamykanie (WP-FOCUS F1; K0-54, K0-55, K0-58) ──────────────

  private makeFocus(): FocusController {
    const deps = this.deps;
    return new FocusController({
      now: this.now,
      rows: () => this.collect(),
      confirm: (row) => this.confirmClose(row),
      recheck: (t) => this.recheckClose(t),
      kill: deps.killProcess ?? defaultKill,
      play: deps.alarmSound === undefined ? defaultAlarmPlayer() : deps.alarmSound,
      soundOn: () => this.settingsState.alarmSound === true,
      minTurnMs: () => this.settingsState.attentionMinTurnMs,
      // DT-12: komentarze Glauki z szablonu (zero wywołań modelu); język profilu czytany przy każdym alarmie.
      remarks: { on: () => this.settingsState.glauka !== false, language: () => this.profile().language },
      // Follow (§2.6): obserwowani = śledzeni agenci; `dockWatched` nie jest już czytane ani pisane.
      saveWatched: async () => undefined,
      watchedFrom: (rows) => this.followedRowIds(rows),
      // Follow: przerywa śledzony wprost albo przez grupę (tab, projekt); sesja prowadzona przez superagenta (C2) nie
      // przerywa końcem tury. Sam workflow nie przerywa (§9 P1 → B, `mayInterrupt`).
      interrupt: {
        bell: (row) => this.followBell(row),
        any: () => this.followKeys.size > 0,
        muted: (row) => this.autoQuiet(row.sessionId),
      },
      background: (row) => this.hasBackground(row),
      log: deps.log,
      ...(deps.closeGraceMs !== undefined ? { graceMs: deps.closeGraceMs } : {}),
      ...(deps.killAfterMs !== undefined ? { killAfterMs: deps.killAfterMs } : {}),
    });
  }

  /** Zegar alarmu: przejście obserwowanego agenta ma zadzwonić także wtedy, gdy nikt nie czyta tablicy.
   *  Tylko przy niepustej liście obserwowanych i nie częściej niż co sekundę (collect() ma efekty uboczne). */
  private startFocusTicker(): void {
    const ms = this.deps.focusTickMs ?? 1500;
    if (ms <= 0 || this.focusTimer) return;
    this.focusTimer = setInterval(() => {
      if (!this.server) return;
      // R3 C1 (S6): nieobecność właściciela próbkowana zawsze (tani odczyt z pamięci podręcznej HID).
      try { this.away.tick(this.now(), this.idle.get()); } catch { /* następny tick */ }
      if (!(this.focus.wants() || this.r3Wants()) || this.now() - this.lastObserveAt < 1000) return;
      this.lastObserveAt = this.now();
      try { this.focus.observe(this.collect()); } catch { /* następny tick */ }
    }, ms);
    this.focusTimer.unref?.();
  }

  /** Chwila startu procesu z migawki ps (ochrona przed ponownym użyciem pidu); null = nieznana. */
  private procStart(info: ProcInfo): number | null {
    return info.elapsedSec === null ? null : this.now() - info.elapsedSec * 1000;
  }

  /** PID procesu agenta tej sesji, potwierdzony na świeżej migawce ps: proces `claude` (agentOf — bez `-p`,
   *  podkomend i zombie) z tym samym --session-id/-r w argv; gdy argv nie niesie sesji — wyłącznie pid, który
   *  `claude agents` przypisuje tej sesji. Nigdy pid z samego rekordu bez potwierdzenia w tabeli procesów. */
  private async confirmClose(row: DockAgent): Promise<CloseTarget | null> {
    const sid = row.sessionId;
    const t = this.procTable;
    if (!sid || !t) return null;
    await t.refresh({ fresh: true });
    if (!t.ok) return null;
    const want = sid.toLowerCase();
    const recPid = this.sessions?.state.sessions[sid]?.pid ?? null;
    const caPid = (this.claudeAgents?.list() ?? []).find((a) => a.sessionId.toLowerCase() === want && !!a.pid)?.pid ?? null;
    for (const pid of new Set([recPid, caPid, t.pidOf(sid)])) {
      if (typeof pid !== "number" || pid <= 1 || pid === process.pid) continue;
      const info = t.get(pid);
      const a = info ? agentOf(info) : null;
      if (!info || !a || a.agent !== "claude") continue;
      if (a.sessionId ? a.sessionId !== want : pid !== caPid) continue;
      return { id: row.id, sid, pid, startedAt: this.procStart(info) };
    }
    return null;
  }

  /** Tuż przed sygnałem: ten sam proces (pid, agent claude, zgodna sesja, ta sama chwila startu ±2,5 s). */
  private async recheckClose(target: CloseTarget): Promise<boolean> {
    const t = this.procTable;
    if (!t) return false;
    await t.refresh({ fresh: true });
    if (!t.ok) return false;
    const info = t.get(target.pid);
    const a = info ? agentOf(info) : null;
    if (!info || !a || a.agent !== "claude") return false;
    if (a.sessionId && a.sessionId !== target.sid.toLowerCase()) return false;
    const start = this.procStart(info);
    if (target.startedAt === null || start === null) return a.sessionId === target.sid.toLowerCase();
    return Math.abs(start - target.startedAt) <= 2500;
  }

  /** Taby pluginu dla widgetu (kontrakt 14.11): z żywych faktów hostów i podanej migawki wierszy;
   *  null = żaden fakt nie niesie taba (stary plugin, brak hostów). */
  tabList(rows: DockAgent[]): DockTabsView | null {
    return dockTabs(this.host.terminals(), rows);
  }

  focusState(): FocusState {
    return this.focus.state();
  }

  // ── Runda 2 widgetu: zbiór „moich”, pinezka i dzwonek (D6, D7) ──────────────────────────

  /** Pole `mine` w GET /api/agents (te same wiersze co `agents[]`, już z `watched`). */
  mineView(rows: DockAgent[]): MineView {
    this.resolveDots(rows, this.now());
    return this.mineShape(rows);
  }

  /** Kształt `mine` bez rozstrzygania źródła kropek (superagent czyta ten sam zbiór co widget, bez efektów ubocznych).
   *  WP-FOLLOW-CUSTOMIZE (§6.1): `followed` = śledzeni wprost (najpilniejszy pierwszy); `pinned` zostaje jego kopią. */
  private mineShape(rows: readonly DockAgent[]): MineView {
    const layout = this.cardLayout(rows);
    const view = this.computeMineNow(rows, this.now(), layout);
    const out: MineView = { ...view, followed: [...view.pinned] };
    if (view.cards && layout) {
      const byId = new Map(rows.map((a) => [a.id, a]));
      const names: Record<string, string> = {};
      for (const id of view.cards) {
        const n = layout.names.get(id);
        if (n && n !== byId.get(id)?.name) names[id] = n;
      }
      out.cardNames = names;
    }
    return out;
  }

  /** Jedno miejsce wywołania `computeMine` w demonie: progi sprzątania z ustawień i fakty księgi (16.11); przy kartach
   *  wtyczki z agentem — ich kolejność (`cardLayout`). */
  private computeMineNow(rows: readonly DockAgent[], now: number, layout = this.cardLayout(rows)): MineView {
    return computeMine(rows, { now, rules: this.tidyRules(), flags: (a) => this.followFlags(a), tidy: (a) => this.tidyBook.info(a),
      mainEligible: mainEligibleFor(this.dots?.source ?? (this.lastTabs ? "obsidian-tabs" : "agents")),
      ...(layout ? { cards: layout.ids } : {}) });
  }

  /** Karty wtyczki Obsidiana z agentem (`isCardAgent`) w kolejności, w jakiej człowiek widzi je we wtyczce: widok, tab,
   *  pozycja karty. Fakty w karencji hosta (`reconnecting`) liczą się jak żywe, więc krótkie zerwanie nie przestawia
   *  listy. `names` = nazwa karty (`cardTabName`; pusta = wiersz zostaje przy swojej nazwie). null = brak hosta wtyczki
   *  albo żadnej karty z agentem (zachowanie bez wtyczki). */
  private cardLayout(rows: readonly DockAgent[]): { ids: string[]; names: Map<string, string> } | null {
    let facts: HostTerminalFact[];
    try { facts = this.host.terminals(); } catch { return null; }
    if (!facts.length) return null;
    const byId = new Map(rows.map((a) => [a.id, a]));
    const list: { id: string; view: number; tab: number; slot: number; i: number; name: string }[] = [];
    facts.forEach((f, i) => {
      if (this.hostAppOf(f.termId) !== "obsidian") return;
      const id = `p:${f.view.index}:${f.slot.termNo}`;
      const a = byId.get(id);
      if (!a || !isCardAgent(a)) return;
      list.push({ id, view: f.view.index, tab: typeof f.tabOrder === "number" ? f.tabOrder : Number.MAX_SAFE_INTEGER,
        slot: f.slot.index, i, name: cardTabName(f.name) });
    });
    if (!list.length) return null;
    list.sort((x, y) => x.view - y.view || x.tab - y.tab || x.slot - y.slot || x.i - y.i);
    return { ids: list.map((x) => x.id), names: new Map(list.filter((x) => x.name).map((x) => [x.id, x.name])) };
  }

  private tidyRules(): TidyRules {
    return effectiveTidyRules(this.settingsState.tidy);
  }

  /** Flagi wiersza dla `computeMine` z Follow: `pinned`/`bell` = śledzony wprost (lista główna, reguła 8, `mine.pins`),
   *  `focusBell` = śledzony tylko przez grupę (`mine.autoBell`). Prawo do przerwania liczy `followBell`. */
  private followFlags(a: DockAgent): RowPinFlags {
    const at = a.sessionId ? this.followActive.find((e) => e.key === `agent:${a.sessionId}`)?.at : undefined;
    const direct = at !== undefined;
    const via = !direct && this.followGroupOf(a) !== null;
    return { pinned: direct, bell: direct, ...(direct ? { pinnedAt: at } : {}), ...(via ? { focusBell: true } : {}) };
  }

  /** Klucz śledzonej grupy (tab, projekt), do której należy wiersz; null = żadna. */
  private followGroupOf(a: Pick<DockAgent, "id" | "tabId" | "project">): string | null {
    if (!this.followActive.length) return null;
    return followedViaOf(a, this.followActive, (id) => this.lastRowTab.get(id), (id) => this.lastRowProject.get(id));
  }

  /** Follow = może przerwać: agent śledzony wprost albo wiersz śledzonej grupy (żywe pozycje ostatniego przeglądu). */
  private followBell(a: DockAgent): boolean {
    if (!this.followKeys.size) return false;
    if (a.sessionId && this.followKeys.has(`agent:${a.sessionId}`)) return true;
    return this.followGroupOf(a) !== null;
  }

  /** §2.6: `watched[]` = id wierszy śledzonych agentów (≤ 5, kolejność `at`). */
  private followedRowIds(rows: readonly DockAgent[]): string[] {
    const out: string[] = [];
    for (const e of this.followActive) {
      if (!e.key.startsWith("agent:")) continue;
      const sid = e.key.slice(6);
      const row = rows.find((a) => a.sessionId === sid && isMineRow(a));
      if (row && !out.includes(row.id)) out.push(row.id);
    }
    return out;
  }

  /** `dockFollow` z ustawień; brak klucza = jednorazowa migracja §2.4 (stare klucze zostają w pliku nietknięte). */
  private loadFollow(data: Record<string, any>): void {
    const saved = sanitizeFollow(data.dockFollow);
    if (saved) {
      this.follow.load(saved);
      this.followPending = [];
    } else {
      const now = this.now();
      const m = migrateFollow(data, now);
      this.follow.load(m.entries);
      this.followPending = m.pendingRows;
      this.followPendingSince = now;
      // Pusto (nowa instalacja, nic do przeniesienia): bez zapisu i bez logu — następny start migruje znowu to samo nic.
      if (m.entries.length || m.pendingRows.length) this.deps.log?.("follow.migrate", { ...m.counts, entries: m.entries.length });
      // Z kolejką `p:…` zapis czeka na jej rozwiązanie (restart w tym czasie migruje jeszcze raz, z tym samym wynikiem).
      if (m.entries.length && !this.followPending.length) void this.saveFollow();
    }
    this.recomputeFollow(null);
  }

  /** Zapis Follow: czeka na pierwszą próbę; nieudana jest ponawiana w tle i widoczna w /api/health. */
  private async saveFollow(): Promise<void> {
    this.followWriter.request();
    await this.followWriter.idle();
  }

  /** Stan zapisu magazynów stanu tablicy (`GET /api/health` → `stores`): nieudane zapisy, zmiana czekająca na dysk,
   *  plik nieczytelny przy starcie. */
  storesHealth(): Record<string, { saveErrors: number; pending: boolean; unreadable?: string | null }> {
    return { follow: this.followWriter.status(), tidy: this.tidyBook.saveStatus(), workflowEnds: this.ledger.saveStatus(),
      sessions: this.sessions?.saveStatus() ?? { saveErrors: 0, pending: false } };
  }

  /** Żywe pozycje z wierszy (`null` = bez zmiany zbioru żywych sesji). */
  private recomputeFollow(live: readonly DockAgent[] | null): void {
    if (live) {
      const sids = new Set<string>();
      for (const a of live) if (a.sessionId && isMineRow(a)) sids.add(a.sessionId);
      this.liveSids = sids;
    }
    this.followActive = activeFollow(this.follow.entries(), (sid) => this.liveSids.has(sid));
    this.followKeys = new Set(this.followActive.map((e) => e.key));
  }

  /** Przegląd Follow na migawce collect(): kolejka migracji `p:…`, uzgodnienie grup (24 h), żywe pozycje. */
  private observeFollow(live: DockAgent[], facts: HostTerminalFact[], now: number): void {
    let changed = false;
    if (this.followPending.length) {
      const rest: { rowId: string; at: number }[] = [];
      for (const p of this.followPending) {
        const row = live.find((a) => a.id === p.rowId && !a.closed);
        if (row?.sessionId) changed = this.follow.add(`agent:${row.sessionId}`, p.at) || changed;
        else rest.push(p);
      }
      // Pierwsza pełna migawka hosta (są fakty terminali) albo 10 min: nierozwiązane odpadają.
      if (rest.length && (facts.length > 0 || now - this.followPendingSince > FOLLOW_MIGRATE_PENDING_MS)) {
        this.deps.log?.("follow.migrate.drop", { n: rest.length });
        this.followPending = [];
        changed = true;
      } else {
        if (rest.length < this.followPending.length) changed = true;
        this.followPending = rest;
      }
    }
    const projects = this.lastProjectLabels ? new Set(this.lastProjectLabels.keys()) : null;
    const r = this.follow.reconcile(this.lastTabs, projects, now);
    for (const e of r.dropped) this.deps.log?.("follow.drop", { reason: "gone", kind: e.key.slice(0, e.key.indexOf(":")) });
    if (r.changed) changed = true;
    if (changed && !this.followPending.length) void this.saveFollow();
    this.recomputeFollow(live);
    // Kolejność kropek agentów: pierwsze zobaczenie sesji; krótkie zniknięcie (przeładowanie wtyczki) jej nie zmienia.
    for (const sid of this.liveSids) {
      const e = this.sidSeen.get(sid);
      if (e) e.last = now; else this.sidSeen.set(sid, { first: now, last: now });
    }
    for (const [sid, e] of this.sidSeen) if (now - e.last > 10 * 60_000) this.sidSeen.delete(sid);
    if (this.lastTabs) this.lastTabsSeen = this.lastTabs;
  }

  /** §3.2: źródło kropek dla tej migawki (`rows` z `project`). Auto: taby, gdy host wtyczki z tabami jest podłączony;
   *  inaczej projekty przy ≥ 2 projektach członków (lista liczona jak przy źródle projektów); inaczej agenci. */
  private resolveDots(rows: readonly DockAgent[], now: number): { source: DotsSource; fallback: boolean } {
    const setting = this.settingsState.dotsSource ?? "auto";
    const tabsPresent = this.lastTabs !== null;
    let projects = 0;
    if (!tabsPresent && (setting === "auto" || setting === "obsidian-tabs")) {
      const m = computeMine(rows, { now, rules: this.tidyRules(), flags: (a) => this.followFlags(a), tidy: (a) => this.tidyBook.info(a),
        mainEligible: mainEligibleFor("projects") });
      projects = memberProjectCount(rows, m);
    }
    const pick = this.dotsPicker.pick(setting, tabsPresent, projects, now);
    if (this.dots?.source !== pick.source) this.deps.log?.("groups.source", { source: pick.source, setting, fallback: pick.fallback });
    this.dots = pick;
    return pick;
  }

  /** POST /api/follow: agent (wiersz albo `agent:<sid>`), tab albo projekt. Rzuca FollowError. */
  async setFollow(id: string, on: boolean, _peer: PeerInfo | null = null): Promise<{ key: string; on: boolean; items: FollowEntry[] }> {
    const target = parseFollowTarget(id);
    if (!target) throw new FollowError(400, "bad id");
    if (target.kind === "not-followable") throw new FollowError(409, "not-followable");
    const rows = this.list();
    this.recomputeFollow(rows);
    let key: string;
    if (target.kind === "row") {
      const row = rows.find((a) => a.id === target.rowId && !a.closed);
      if (!row) throw new FollowError(404, "unknown");
      if (!row.sessionId) throw new FollowError(409, "no-session");
      // Sprzątanie (reguła 1): pusty terminal nie jest agentem — nie da się go śledzić.
      if (on && isEmptyTerminal(row)) throw new FollowError(409, "empty");
      key = `agent:${row.sessionId}`;
    } else {
      key = target.key;
      const p = target.parts;
      if (on && !this.follow.has(key)) {
        if (p.kind === "agent" && !this.liveSids.has(p.sid)) throw new FollowError(404, "unknown");
        if (p.kind === "tab" && !(this.tabList(rows)?.tabs ?? []).some((t) => t.id === p.tabId)) throw new FollowError(404, "unknown");
        if (p.kind === "proj" && !this.projectKnown(p.projectId)) throw new FollowError(404, "unknown");
      }
    }
    const r = this.follow.set(key, on, this.now(), (sid) => this.liveSids.has(sid));
    this.recomputeFollow(null);
    // Punkt odniesienia alarmu od razu (jak dawne „Watch”): koniec tury tuż po włączeniu ma zadzwonić.
    if (r.changed) { try { this.focus.observe(rows); } catch { /* alarm jest dodatkiem */ } }
    if (r.changed) {
      await this.saveFollow();
      this.deps.log?.("follow.set", { on, kind: key.slice(0, key.indexOf(":")), n: this.followActive.length });
    }
    return { key, on, items: this.followActive.map((e) => ({ ...e })) };
  }

  /** POST /api/follow/clear („Unfollow All”): także pamięć zamkniętych sesji; `cleared` = zdjęte żywe pozycje. */
  async clearFollow(_peer: PeerInfo | null = null): Promise<{ cleared: number }> {
    const cleared = this.followActive.length;
    this.follow.clear();
    this.followPending = [];
    this.recomputeFollow(null);
    await this.saveFollow();
    this.deps.log?.("follow.clear", { n: cleared });
    return { cleared };
  }

  /** Projekt znany demonowi (lista z ostatniej dekoracji albo rejestr). */
  private projectKnown(id: string): boolean {
    if (this.lastProjectLabels?.has(id)) return true;
    try { return this.deps.projects?.info(id) != null; } catch { return false; }
  }

  /** Pole `follow` i flagi wierszy (`followed`, `followedVia`) dla GET /api/agents; `rows` = wiersze odpowiedzi (z `tabId`
   *  i `project`), `mine` z tej samej migawki. */
  followFields(rows: DockAgent[], tabs: DockTab[] | null, mine: MineView | null, filter: string | null = null):
    { follow: FollowView; groups?: GroupsView; filter?: FilterView; rows: Map<string, Partial<DockAgent>> } {
    const stale = new Set(mine?.stale ?? []);
    const members = mine ? [...mine.visible, ...mine.others].filter((id) => !stale.has(id)) : rows.filter(isMineRow).map((a) => a.id);
    const follow = followView(this.followActive, { rows, tabs, members, projects: this.lastProjectLabels, now: this.now() });
    const flags = new Map<string, Partial<DockAgent>>();
    const direct = new Set(follow.items.filter((x) => x.kind === "agent").map((x) => x.id));
    for (const a of rows) {
      if (direct.has(a.id)) { flags.set(a.id, { followed: true }); continue; }
      if (!isMineRow(a)) continue;
      const via = followedViaOf(a, this.followActive, (id) => this.lastRowTab.get(id), (id) => this.lastRowProject.get(id));
      if (via) flags.set(a.id, { followedVia: via });
    }
    if (!mine) return { follow, rows: flags };
    const g = this.groupsOf(rows, tabs, mine, new Set(flags.keys()), filter);
    for (const [id, gid] of g.rowGroup) flags.set(id, { ...(flags.get(id) ?? {}), groupId: gid });
    return { follow, groups: g.view, ...(filter !== null ? { filter: this.filterView(rows, mine, filter) } : {}), rows: flags };
  }

  /** §4: lista, „Recent” (limit liczony w obrębie projektu) i „Clear finished” dla projektu filtra; `mine` zostaje całe. */
  private filterView(rows: DockAgent[], mine: MineView, projectId: string): FilterView {
    const inProject = (a: DockAgent) => (a.project?.id ?? "other") === projectId;
    const own = rows.filter(inProject);
    const m = this.computeMineNow(own, this.now());
    const byId = new Map(rows.map((a) => [a.id, a]));
    const outsideWaiting = [...new Set([...mine.visible, ...mine.othersWaiting])]
      .filter((id) => { const a = byId.get(id); return !!a && !inProject(a) && a.group === "needs"; }).length;
    const label = projectId === "other" ? "Other" : this.lastProjectLabels?.get(projectId) ?? own.find((a) => a.project)?.project?.label ?? "";
    const present = projectId === "other" ? own.some(isMineRow) : this.projectKnown(projectId);
    return { projectId, label, present, visible: m.visible, others: m.others, tidyable: m.tidyable ?? 0, outsideWaiting };
  }

  /** Kropki (`groups.ts`) dla migawki; `followedRows` = wiersze strony śledzonych (nie potrzebują „reszty”). */
  private groupsOf(rows: DockAgent[], tabs: DockTab[] | null, mine: MineView, followedRows: ReadonlySet<string>, filter: string | null) {
    const now = this.now();
    const dots = this.dots ?? this.resolveDots(rows, now);
    const setting = this.settingsState.dotsSource ?? "auto";
    // Karty wtyczki z agentem: przy Auto i przy kropkach agentów kropka = karta (kolejność i nazwa karty). Jawny wybór
    // tabów albo projektów zostaje przy swoim źródle.
    const cards = mine.cards?.length && (setting === "auto" || setting === "agents")
      ? mine.cards.map((id) => ({ id, name: mine.cardNames?.[id] ?? rows.find((a) => a.id === id)?.name ?? "" })) : null;
    const source = cards ? "agents" as const : dots.source;
    return buildGroups({ source, setting, fallback: cards ? false : dots.fallback, rows,
      tabs: tabs ?? (source === "obsidian-tabs" ? this.lastTabsSeen : null), tabsPresent: tabs !== null, mine,
      followKeys: this.followKeys, followedRows, firstSeen: (sid) => this.sidSeen.get(sid)?.first ?? Number.MAX_SAFE_INTEGER, filter, now,
      cards });
  }

  /** POST /api/focus-group: skok do najpilniejszego agenta grupy tą samą drogą co klik w wiersz (`focusAgent`, bez nowych
   *  okien). Tab bez agentów: terminal aktywny albo pierwszy (jak `/api/focus-tab`). null = nieznana grupa. */
  async focusGroup(id: string): Promise<FollowGroupJump | null> {
    const now = this.now();
    const base = this.listAgents();
    const tv = this.tabList(base);
    const rows = base.map((a) => { const t = tv?.rowTab.get(a.id); return t ? { ...a, tabId: t } : a; });
    let pick: DockAgent | null = null;
    if (id.startsWith("tab:")) {
      const tabId = id.slice(4);
      if (!tv?.tabs.some((t) => t.id === tabId)) return null;
      pick = pickTabRow(rows.filter((a) => a.tabId === tabId), now);
    } else {
      const mine = this.mineView(rows);
      const stale = new Set(mine.stale ?? []);
      const members = [...mine.visible, ...mine.others].filter((x) => !stale.has(x)).map((x) => rows.find((a) => a.id === x))
        .filter((a): a is DockAgent => !!a).sort(urgencyCompare(now));
      if (id.startsWith("agent:")) pick = members.find((a) => a.sessionId === id.slice(6)) ?? null;
      // Kropka karty bez sesji (`groups.ts`): id grupy = id wiersza karty.
      else if (id.startsWith("p:")) pick = members.find((a) => a.id === id) ?? null;
      else if (id.startsWith("proj:")) pick = members.find((a) => (a.project?.id ?? "other") === id.slice(5)) ?? null;
      else if (id === "rest") {
        const f = this.followFields(rows, tv?.tabs ?? null, mine);
        const rest = f.groups?.items.find((g) => g.id === "rest");
        pick = rest?.urgentId ? rows.find((a) => a.id === rest.urgentId) ?? null : null;
      }
    }
    if (!pick) return null;
    let app: string | null = null, reason: string | null = null;
    const result = await this.focusAgent(pick.id, { open: false, onApp: (a) => { app = a; }, onReason: (r) => { reason = r; } });
    this.deps.log?.("groups.focus", { kind: id.slice(0, Math.max(0, id.indexOf(":"))) || id, result });
    return { result, id: pick.id, app, reason };
  }

  /** Alias `/api/pin` (przestarzały, jedno wydanie): `pinned` decyduje, a bez niego `bell` → follow agenta. */
  async setPin(id: string, patch: { pinned?: boolean; bell?: boolean }): Promise<{ id: string; sessionId: string } & PinFlags> {
    const on = patch.pinned ?? patch.bell;
    if (on === undefined) throw new PinError(400, "bad-request");
    try {
      await this.setFollow(id, on);
    } catch (e) {
      if (e instanceof FollowError) {
        if (e.code === "limit" || e.code === "no-session" || e.code === "empty") throw new PinError(e.status, e.code);
        throw new PinError(404, "unknown");
      }
      throw e;
    }
    const row = this.list().find((a) => a.id === id && !a.closed);
    const sid = row?.sessionId ?? "";
    const followed = !!sid && this.follow.has(`agent:${sid}`);
    this.deps.log?.("widget.pin", { pinned: followed, bell: followed });
    return { id, sessionId: sid, pinned: followed, bell: followed };
  }

  /** D6 dla banerów (NoticeController): dzwonek sesji i najdłuższy przebieg workflow, który teraz przerywa. */
  private interruptSourceFor(sid: string, turnStartedAt: number | null = null): InterruptSource {
    // R3 (C2): sesja prowadzona teraz przez superagenta — koniec tury nie przerywa (odliczanie przerywa samo, W2).
    if (this.autoQuiet(sid)) return { bell: false, workflowMs: null };
    const rows = this.lastBySid.get(sid) ?? [];
    let workflowMs: number | null = null;
    const now = this.now();
    for (const a of rows) {
      const ms = workflowTurnMs(a.workflows, now, turnStartedAt);
      if (ms !== null && (workflowMs === null || ms > workflowMs)) workflowMs = ms;
    }
    // Sesja bez wiersza (same hooki, np. przed pierwszym odczytem `claude agents`): śledzona wprost = dzwonek.
    const key = `agent:${sid}`;
    const bell = this.followKeys.has(key) || (!rows.length && this.follow.has(key)) || rows.some((a) => this.followBell(a));
    return { bell, workflowMs };
  }

  async closeAgents(ids: string[], confirm: boolean, peer: PeerInfo | null = null): Promise<FocusClosing> {
    const r = await this.focus.close(ids, { confirm });
    this.deps.log?.("focus.close.request", { n: ids.length, peer: peer?.kind ?? null });
    // Bez partial: brak zaplanowanych = wyjątek już rzucony; tu zawsze jest wpis.
    if (!r.closing) throw new FocusError(404, { error: "no-process", ids });
    return r.closing;
  }

  undoClose(closeId: string): boolean {
    return this.focus.undo(closeId);
  }

  /** Alias `/api/watch` (moduł, zostaje na stałe): follow agenta wiersza; wynik = `watched[]` po zmianie. */
  async watchAgent(id: string, on: boolean): Promise<string[]> {
    try { await this.setFollow(id, on); }
    catch (e) {
      if (!(e instanceof FollowError)) throw e;
      if (e.code === "limit") throw new FocusError(409, { error: "limit" });
      if (e.code === "no-session" || e.code === "empty") throw new FocusError(409, { error: e.code, ids: [id] });
      throw new FocusError(404, { error: "unknown", ids: [id] });
    }
    return this.followedRowIds(this.list());
  }

  ackAlarm(id: string): void {
    this.focus.ack(id);
    // Sprzątanie (reguła 2): OK na module = koniec tury obejrzany.
    try { this.tidyBook.markSeen({ id, sessionId: this.sidOfRow(id) }, this.now()); } catch { /* dodatek */ }
    // R3 C1 (S3): OK alarmu na module = obejrzane końce tego wiersza.
    try { this.ledger.markSeenFor(id, this.sidOfRow(id), "ack", this.now()); } catch { /* dodatek */ }
  }

  /** Akcje planu komendanta (K0-58), od razu: najpierw obserwacja, potem jedno zamknięcie wszystkich wskazanych
   *  (pracujący i bez potwierdzonego PID pomijani — zamknięcie pracującego wymaga karty na tablicy). */
  async commanderActions(actions: CommanderAction[], peer: PeerInfo | null = null): Promise<CommanderActionsOutcome> {
    const results: CommanderActionsOutcome["results"] = [];
    for (const a of actions) {
      if (a.kind !== "watch") continue;
      try { await this.watchAgent(a.id, a.on); results.push({ kind: "watch", id: a.id, ok: true }); }
      catch (e) {
        if (!(e instanceof FocusError)) throw e;
        results.push({ kind: "watch", id: a.id, ok: false, error: e.body.error });
      }
    }
    const closeIds = [...new Set(actions.flatMap((a) => a.kind === "close" ? a.ids : []))];
    let undo: FocusClosing | null = null;
    if (closeIds.length) {
      const r = await this.focus.close(closeIds, { partial: true });
      undo = r.closing;
      for (const id of closeIds) {
        const skip = r.skipped.find((s) => s.id === id);
        results.push(skip ? { kind: "close", id, ok: false, error: skip.error } : { kind: "close", id, ok: true });
      }
    }
    this.deps.log?.("focus.commander", { actions: actions.length, closing: undo?.ids.length ?? 0, peer: peer?.kind ?? null });
    return { undo, results, watched: this.followedRowIds(this.list()) };
  }

  // ── R3 C1: skupienie, końce workflowów, krótka tura, powrót (kontrakt R3 §6) ─────────────

  /** Sesja wiersza ma licznik poleceń w tle z ostatniego Stopu (tura `<task-notification>` go jeszcze nie skasowała). */
  private hasBackground(a: DockAgent): boolean {
    return !!a.sessionId && (this.sessions?.state.sessions[a.sessionId]?.background ?? 0) > 0;
  }

  /** Jeden przegląd rundy 3 na migawce collect() (po finalizeDockAgents, przed archiwum):
   *  1. taby (`dockTabs`) → mapa wiersz→tab dla dzwonka skupienia; uzgodnienie skupienia z tabami;
   *  2. `TurnClock` i reguła S7: wiersz `done` po krótkiej turze dostaje `shortTurn` (bez workflowu) i zostaje `done`:
   *     kropka agenta, który skończył, zostaje zielona; krótka tura nie daje tylko alarmu, dźwięku ani karty TO REVIEW;
   *  3. księga końców workflowów i panel pluginu jako „obejrzane”;
   *  4. zdarzenia nieobecności właściciela (karta powrotu). Każdy krok połyka własne błędy — wiersze zostają. */
  private observeR3(live: DockAgent[], facts: HostTerminalFact[], now: number): void {
    const minTurnMs = this.settingsState.attentionMinTurnMs;
    const rowSid = new Map<string, string>();
    for (const a of live) if (a.sessionId) rowSid.set(a.id, a.sessionId);
    this.lastRowSid = rowSid;
    try {
      const tabs = dockTabs(facts, live);
      this.lastRowTab = tabs?.rowTab ?? new Map();
      this.lastTabs = tabs?.tabs ?? null;
    } catch { /* taby są dodatkiem */ }
    // Follow: projekt wierszy przed dekoracją GET (dzwonek śledzonego projektu także przy samym zegarze demona).
    if (this.deps.projects) {
      try {
        const fp = new Map<string, string>();
        for (const f of facts) if (f.projectId) fp.set(`p:${f.view.index}:${f.slot.termNo}`, f.projectId);
        const view = this.deps.projects.decorate(live, fp);
        const rp = new Map<string, string>();
        for (const a of view.rows) if (a.project) rp.set(a.id, a.project.id);
        this.lastRowProject = rp;
        this.lastProjectLabels = new Map(view.all.map((p) => [p.id, p.label]));
      } catch { /* projekty są dodatkiem */ }
    }
    try { this.observeFollow(live, facts, now); } catch { /* follow jest dodatkiem */ }
    try {
      this.turnClock.observe(live, now, (a) => this.hasBackground(a));
      for (const a of live) {
        if (a.closed || a.group === "working") continue;
        const t = this.turnClock.lastTurnMs(a.id);
        if (t === null) continue;
        a.turnMs = t;
        if (a.group !== "done") continue;
        // Sesja z workflowem (biegnącym albo ważnym przebiegiem tej tury) nie podlega regule: jej turą jest przebieg.
        // Ta sama funkcja co w FocusController (weryfikacja C1: dwie reguły potrafiły zostawić `done` bez alarmu).
        const endedAt = this.turnClock.lastTurnEndedAt(a.id);
        if (!shortTurnApplies(t, a.workflows, now, endedAt !== null ? endedAt - t : null, minTurnMs)) continue;
        a.shortTurn = true;
        const key = `${a.id}|${this.turnClock.lastTurnEndedAt(a.id) ?? 0}`;
        if (!this.shortLogged.has(key)) {
          this.shortLogged.add(key);
          if (this.shortLogged.size > 256) this.shortLogged.delete(this.shortLogged.values().next().value!);
          this.deps.log?.("turn.short", {});
        }
      }
    } catch { /* S7 jest dodatkiem */ }
    try {
      this.ledger.observe(live, now, minTurnMs, this.lastRowTab);
      // Panel pluginu: karta TO REVIEW zdjęta (to-review → dismissed) albo terminal sesji stał się aktywny.
      const panel = new Map<string, { tracker: string | null; active: boolean }>();
      for (const f of facts) {
        const id = `p:${f.view.index}:${f.slot.termNo}`;
        const cur = { tracker: f.tracker?.status ?? null, active: f.active === true };
        panel.set(id, cur);
        const prev = this.prevPanel.get(id);
        if (!prev) continue;
        if ((prev.tracker === "to-review" && cur.tracker === "dismissed") || (!prev.active && cur.active)) {
          this.ledger.markSeenFor(id, rowSid.get(id) ?? null, "panel", now);
        }
      }
      this.prevPanel = panel;
    } catch { /* księga jest dodatkiem */ }
    // Sprzątanie (16.11): koniec i obejrzenie tur, powrót schowanych przy nowej aktywności — po S7 (grupy ostateczne).
    try { this.tidyBook.observe(live, now, (a, at, group) => this.freshSince(a, at, group)); } catch { /* sprzątanie jest dodatkiem */ }
    try {
      // Tryb kart: także interaktywni agenci spoza wtyczki z „Others” (`awayWatched`); bez kart sama lista główna.
      const visible = awayWatched(live, this.computeMineNow(live, now));
      const w = this.away.window(now);
      this.away.observe(live, visible, (id) => this.turnClock.lastTurnMs(id), minTurnMs, w ? this.ledger.endedBetween(w.from, w.to) : []);
    } catch { /* karta powrotu jest dodatkiem */ }
  }

  /** Nowy prompt w sesji (hook UserPromptSubmit, bez treści — samo zdarzenie z magazynu stanu): prompt właściciela
   *  ≥ 60 s po końcu workflowu = właściciel obejrzał wynik (S3). Prompt z automatycznej wysyłki (≤ 5 s) się nie liczy. */
  private attachPrompts(sessions: SessionStore): void {
    this.unsubscribePrompts?.();
    this.unsubscribePrompts = sessions.onChange((_state, info) => {
      const ev = info.event;
      if (!ev || ev.kind !== "prompt") return;
      if (this.isAutoPrompt(ev.sid, ev.at)) return;
      try { this.ledger.markSeenFor(null, ev.sid, "prompt", this.now(), ev.at - WORKFLOW_SEEN_PROMPT_MS); } catch { /* dodatek */ }
    });
  }

  // ── WP-GLAUKA-ROZMOWA: dziennik pracy ──────────────────────────────────────────────────────────

  /** Kto ostatnio wysłał tekst do sesji (każdy caller, także `api`) — `by` promptu w dzienniku. */
  private markSendCallers(input: InputService): void {
    const send = input.send.bind(input);
    input.send = async (r) => {
      const sid = this.sidOfTarget(r.target);
      if (sid) {
        this.lastSendBy.set(sid, { caller: r.caller, at: this.now() });
        if (this.lastSendBy.size > 256) this.lastSendBy.delete(this.lastSendBy.keys().next().value!);
      }
      return send(r);
    };
  }

  private journalBy(sid: string, at: number): JournalBy {
    const s = this.lastSendBy.get(sid);
    if (!s || at - s.at > PROMPT_BY_WINDOW_MS || s.at - at > 2_000) return "owner";
    return s.caller === "commander" ? "glauka" : s.caller === "api" || s.caller === "board" ? "module" : "other";
  }

  /** Wiersz sesji dla dziennika: tylko sesje z `/api/agents` poza katalogami sędziego i planera (§2.3). */
  private journalRow(sid: string): RecorderRow | null {
    const a = this.lastBySid.get(sid)?.[0];
    if (!a) return null;
    const cwd = a.cwd ?? this.sessions?.state.sessions[sid]?.cwd ?? null;
    if (cwd && this.neutralDirs().some((d) => cwd === d || cwd.startsWith(d + "/"))) return null;
    const pid = this.lastRowProject.get(a.id);
    const label = (pid ? this.lastProjectLabels?.get(pid) : null) ?? a.project?.label ?? null;
    return { name: a.name, project: label ?? (cwd ? basename(cwd) || null : null), cwd };
  }

  private async startJournal(sessions: SessionStore): Promise<void> {
    const dir = this.deps.journalDir;
    if (!dir) return;
    const settings = this.deps.glaukaSettings ?? null;
    const enabled = () => { try { return settings ? settings.get().journal !== false : true; } catch { return true; } };
    const tz = this.deps.journalTimeZone;
    const journal = new Journal({ dir, now: this.now, ...(tz ? { timeZone: tz } : {}), enabled, ...(this.deps.log ? { log: this.deps.log } : {}) });
    await journal.init();
    const recorder = new JournalRecorder({
      journal, now: this.now,
      row: (sid) => this.journalRow(sid),
      session: (sid) => { const r = this.sessions?.state.sessions[sid]; return r ? { agent: r.agent, cwd: r.cwd, transcriptPath: r.transcriptPath, turnStartedAt: r.turnStartedAt } : null; },
      byOf: (sid, at) => this.journalBy(sid, at),
      verdict: (sid) => { const v = this.judge?.get(sid) ?? null; return v ? { now: v.now, at: v.at } : null; },
      readTail,
      git: (cwd, since) => gitCommitsSince(cwd, since, this.deps.journalGit),
      humanPrompt: humanPromptVerdict,
      results: turnResults,
      codexPrompt: codexLastPrompt,
      ...(this.deps.log ? { log: this.deps.log } : {}),
    });
    const sources: BackfillSources = {
      now: this.now,
      sessions: () => Object.values(this.sessions?.state.sessions ?? {}).map((r): BackfillSession => ({
        sid: r.sid, agent: r.agent, cwd: r.cwd, title: r.title, startedAt: r.startedAt, lastEventAt: r.lastEventAt, transcriptPath: r.transcriptPath })),
      label: (s) => {
        const row = this.journalRow(s.sid);
        if (row) return { name: row.name, project: row.project };
        if (s.cwd && this.neutralDirs().some((d) => s.cwd === d || s.cwd!.startsWith(d + "/"))) return null;
        return fallbackLabel(s);
      },
      judge: () => {
        const out: Record<string, { topic?: string; now?: string; at?: number }> = {};
        for (const sid of Object.keys(this.sessions?.state.sessions ?? {})) {
          const v = this.judge?.get(sid);
          if (v) out[sid] = { topic: v.topic, now: v.now, at: v.at };
        }
        return out;
      },
      workflowEnds: () => this.workflowEnds(),
      readTail,
    };
    this.journal = journal;
    this.journalRecorder = recorder;
    this.journalReader = new JournalReader(journal, sources, this.now);
    const offTurns = sessions.onChange((_state, info) => {
      const ev = info.event;
      if (!ev) return;
      if (ev.kind === "stop" || ev.kind === "codex.stop" || ev.kind === "stop.failure") {
        void recorder.onTurnEnd({ sid: ev.sid, at: ev.at, messageHead: "messageHead" in ev ? ev.messageHead ?? null : null,
          failed: ev.kind === "stop.failure", agent: ev.agent }).catch(() => undefined);
      }
    });
    const offWf = this.r3.onWorkflowEnd((e) => {
      const row = this.journalRow(e.sessionId);
      journal.add({ at: e.endedAt, kind: "workflow", sid: e.sessionId || null, agent: row?.name ?? "Workflow", project: row?.project ?? null,
        text: `"${e.name}" ${e.outcome}, phases ${e.phases.done}/${e.phases.total}, agents ${e.agents.done}/${e.agents.total}`,
        outcome: e.outcome, durMs: Math.max(0, e.endedAt - e.startedAt) });
    });
    this.unsubscribeJournal = () => { offTurns(); offWf(); };
    this.glaukaJournal = {
      onPrompt: (p) => recorder.onPrompt({ sid: p.sid, at: p.at, text: p.text, agent: p.agent ?? "claude" }),
      onRows: (rows) => {
        for (const a of rows) {
          if (a.request?.type !== "question" || !a.sessionId) continue;
          const row = this.journalRow(a.sessionId);
          const q = rowQuestionOf(a);
          if (!row || !q) continue;
          recorder.onQuestion({ sid: a.sessionId, requestId: q.requestId, agent: row.name, project: row.project, text: q.text, options: q.options });
        }
      },
      onAnswer: (a, label, by) => {
        const row = a.sessionId ? this.journalRow(a.sessionId) : null;
        journal.add({ at: this.now(), kind: "answer", sid: a.sessionId ?? null, agent: row?.name ?? a.name, project: row?.project ?? null, by,
          text: label ?? "typed answer" });
      },
      settings: () => ({ journal: enabled() }),
      setSettings: async (patch) => {
        if (patch.journal !== undefined && settings) await settings.set({ journal: patch.journal });
        this.deps.log?.("glauka.settings", { journal: enabled() });
        return { journal: enabled() };
      },
    };
  }

  private stopJournal(): void {
    this.unsubscribeJournal?.();
    this.unsubscribeJournal = null;
    this.glaukaJournal = null;
    const j = this.journal;
    // Najpierw shutdown dziennika (synchronicznie kończy bufor tur i promptów), potem odpięcie rekordera.
    if (j) this.journalClosing = j.shutdown().catch(() => undefined);
    this.journalRecorder?.close();
    this.journalReader?.close();
    this.journal = null;
    this.journalRecorder = null;
    this.journalReader = null;
  }

  /** Weryfikacja C1 (MAJOR 3): każda wysyłka przez InputService z callerem innym niż `api` (POST /api/terminal/send)
   *  otwiera okno „automatyczna” dla sesji JUŻ PRZED `await` — hook UserPromptSubmit potrafi przyjść, zanim wysyłka się
   *  rozstrzygnie — i domyka je 5 s po wyniku. Owinięcie samego `InputService.send` łapie każdą ścieżkę: `DockCore.send`
   *  (nudge, retry, Glauka) i bezpośrednie wywołania (`caller: "superagent"` w C2). Odmowa bez `uncertain` zamyka okno. */
  private markAutoSends(input: InputService): void {
    const send = input.send.bind(input);
    input.send = async (r) => {
      // Prompt z telefonu (`remote`) to prompt właściciela, nie automatyczna wysyłka — jak `api`.
      const sid = r.caller === "api" || r.caller === "remote" ? null : this.sidOfTarget(r.target);
      if (!sid) return send(r);
      const mark = { from: this.now(), to: Infinity };
      this.autoSends.set(sid, mark);
      let res: Awaited<ReturnType<InputService["send"]>> | null = null;
      try { res = await send(r); return res; }
      finally {
        if (this.autoSends.get(sid) === mark) {
          if (res && res.outcome === "refused" && !res.uncertain) this.autoSends.delete(sid);
          else mark.to = this.now() + AUTO_PROMPT_WINDOW_MS;
        }
      }
    };
  }

  /** Prompt sesji `sid` o chwili `at` pochodzi z automatycznej wysyłki (okno `markAutoSends`). */
  private isAutoPrompt(sid: string, at: number): boolean {
    const m = this.autoSends.get(sid);
    if (!m) return false;
    if (m.to !== Infinity && this.now() - m.to > 60_000) { this.autoSends.delete(sid); return false; }
    return at >= m.from - 1_000 && at <= m.to;
  }

  /** Cel InputRequest → sessionId: `c:<sid>`, goły UUID albo id wiersza `p:V:T` (z ostatniego collect()). */
  private sidOfTarget(target: string): string | null {
    if (typeof target !== "string" || !target) return null;
    if (target.startsWith("c:")) return target.slice(2) || null;
    if (target.startsWith("p:")) return this.lastRowSid.get(target) ?? null;
    return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(target) ? target : null;
  }

  private sidOfRow(id: string): string | null {
    return this.lastRowSid.get(id) ?? (id.startsWith("c:") ? id.slice(2) : null);
  }

  /** `R3Bridge.autoQuiet` (ustawia C2) bez wyjątku. */
  private autoQuiet(sid: string | null | undefined): boolean {
    if (!sid) return false;
    try { return this.r3.autoQuiet(sid) === true; } catch { return false; }
  }

  /** Zegar demona ma przeglądać wiersze także bez obserwowanych: skupienie (dzwonek tabów) albo nieobecność (zdarzenia). */
  private r3Wants(): boolean {
    return this.followKeys.size > 0 || this.away.state === "away";
  }

  /** Śledzone taby (żywe pozycje Follow `tab:…`, kolejność `at`). */
  private followedTabs(): FocusModeEntry[] {
    return this.followActive.filter((e) => e.key.startsWith("tab:")).map((e) => ({ tabId: e.key.slice(4), at: e.at }));
  }

  /** Pole `focusMode` (widok zgodności wstecz §6.1): śledzone taby, pierwsze 3; `rows` z `tabId`, `tabs` z tej samej migawki. */
  focusModeView(rows: DockAgent[], tabs: DockTab[] | null): FocusModeView {
    const store = new FocusModeStore();
    store.load(this.followedTabs().slice(0, FOCUS_MODE_MAX));
    return focusModeView(rows, tabs, store, this.now());
  }

  /** Alias `/api/focus-mode` (przestarzały, jedno wydanie): follow `tab:<tabId>`. Czwarty tab nie zastępuje już najstarszego —
   *  limit Follow (5 żywych pozycji) daje 409 `limit`. Rzuca FocusModeError / FollowError. */
  async setFocusMode(tabId: string, on: boolean, _peer: PeerInfo | null = null): Promise<{ tabs: FocusModeEntry[]; replaced: string | null }> {
    if (on) {
      const tabs = this.tabList(this.list())?.tabs ?? null;
      if (!tabs) throw new FocusModeError(404, "no-tabs");
      if (!tabs.some((t) => t.id === tabId)) throw new FocusModeError(404, "unknown-tab");
    }
    await this.setFollow(`tab:${tabId}`, on);
    return { tabs: this.followedTabs(), replaced: null };
  }

  /** Pole `workflowEnds` (DockServerHooks): bez obejrzanych sukcesów starszych niż `tidy.workflowSeenKeepMs` (reguła 7). */
  workflowEnds(): WorkflowEnd[] {
    return this.ledger.view({ now: this.now(), seenMs: this.tidyRules().workflowSeenKeepMs });
  }

  // ── Sprzątanie listy (`tidy.ts`) ───────────────────────────────

  /** Nowa aktywność wiersza po schowaniu (`at`): praca, nowe pytanie, koniec nowej tury. Sam ruch w terminalu (stdout)
   *  i werdykt nadzorcy się nie liczą. */
  private freshSince(a: DockAgent, at: number, group: DockGroup): boolean {
    const after = at + DISMISS_GRACE_MS;
    if (a.group === "working") return true;
    if (a.group === "needs" && group !== "needs") return true;
    if ((this.turnClock.lastTurnEndedAt(a.id) ?? 0) > after) return true;
    if (a.provider === "codex" && (a.lastActive ?? 0) > after) return true;
    const rec = a.sessionId ? this.sessions?.state.sessions[a.sessionId] : undefined;
    if (!rec) return false;
    if ((rec.turnStartedAt ?? 0) > at || (rec.lastStop?.at ?? 0) > after) return true;
    return (rec.phase === "waiting" || rec.phase === "blocked") && rec.lastEventAt > after;
  }

  /** POST /api/dismiss: wiersz z listy (główna albo „Recent”) chowa się do nowej aktywności. Trwałe po sessionId. */
  async dismissAgent(id: string, _peer: PeerInfo | null = null): Promise<{ id: string; sessionId: string }> {
    const rows = this.list();
    const view = this.computeMineNow(rows, this.now());
    const row = rows.find((a) => a.id === id && !a.closed);
    if (!row || (!view.visible.includes(id) && !view.others.includes(id))) throw new TidyError(404, "unknown");
    if (view.pinned.includes(id)) throw new TidyError(409, "pinned");
    if (!row.sessionId) throw new TidyError(409, "no-session");
    if (row.group === "working") throw new TidyError(409, "working");
    this.tidyBook.dismiss(row.sessionId, row.group, this.now());
    this.deps.log?.("tidy.dismiss", { group: row.group });
    return { id, sessionId: row.sessionId };
  }

  /** POST /api/tidy {scope:"finished"}: chowa naraz nieprzypięte skończone i bezczynne (także nieobejrzane — klik znaczy
   *  „widziałem”) i zamyka zakończone sukcesem workflowy; pracujący, czekający i przypięci zostają. */
  async tidyAgents(_scope: "finished", _peer: PeerInfo | null = null, projectId: string | null = null): Promise<{ hidden: number; ids: string[]; workflows: number }> {
    const now = this.now();
    let rows = this.list();
    // WP-FOLLOW-CUSTOMIZE §4: „Clear finished” przy filtrze sprząta tylko wiersze (i workflowy) tego projektu.
    let inProject: ((a: DockAgent) => boolean) | null = null;
    if (projectId !== null) {
      if (projectId !== "other" && !this.projectKnown(projectId)) throw new TidyError(404, "unknown-project");
      if (this.deps.projects) rows = this.decorateRows(rows);
      inProject = (a) => (a.project?.id ?? this.lastRowProject.get(a.id) ?? "other") === projectId;
    }
    const ids: string[] = [];
    const sids = new Set<string>();
    for (const a of tidyTargets(rows, this.computeMineNow(rows, now))) {
      if (!a.sessionId || (inProject && !inProject(a))) continue;
      this.tidyBook.dismiss(a.sessionId, a.group, now);
      ids.push(a.id);
    }
    if (inProject) for (const a of rows) if (a.sessionId && inProject(a)) sids.add(a.sessionId);
    let workflows = 0;
    try { workflows = this.ledger.clearSucceeded(now, inProject ? (sid) => sids.has(sid) : undefined); } catch { /* księga jest dodatkiem */ }
    this.deps.log?.("tidy.clear", { hidden: ids.length, workflows, project: projectId !== null });
    return { hidden: ids.length, ids, workflows };
  }

  /** POST /api/workflow-ends/seen. */
  markWorkflowSeen(id: string, via: "open" | "ok"): { id: string; seenAt: number } | null {
    return this.ledger.markSeen(id, via, this.now());
  }

  /** Pole `away` (DockServerHooks); null przy `awayAfterMs = 0`. */
  awayView(): AwayView | null {
    return this.away.view();
  }

  /** POST /api/away/ack. */
  ackAway(id: string): boolean {
    return this.away.ack(id);
  }

  // ── Pozostałe hooki serwera ─────────────────────────────────────────────────

  /** Wiersze tablicy; przy okazji przegląd alarmów (ten sam odczyt, bez drugiego collect()). Pole `watched`
   *  per wiersz dokleja serwer z focusState() (GET /api/agents) — lista zostaje w parytecie z dawnym klejem. */
  listAgents(): DockAgent[] {
    try { this.away.tick(this.now(), this.idle.get()); } catch { /* karta powrotu jest dodatkiem */ }
    const rows = this.list();
    // Runda 2 (D6): przegląd także bez obserwowanych i dzwonków — dopiero on zauważa workflow, który może przerwać
    // (bez śledzonych wierszy observe() wychodzi od razu po jednym przejściu listy).
    this.lastObserveAt = this.now();
    try { this.focus.observe(rows); } catch { /* alarm jest dodatkiem */ }
    return this.deps.projects ? this.decorateRows(rows) : rows;
  }

  // ── Runda nocna: projekty, spawn, interrupt (WP-NOC K.1–K.5) ─────────────────────────────────────

  /** Katalogi, których agenci nie tworzą projektów (sędzia, komendant) — dla resolvera projektów. */
  neutralDirs(): string[] {
    return [this.judge?.dir, this.commanderInst?.cwd].filter((d): d is string => typeof d === "string" && !!d);
  }

  /** `project`, `branch` i `canInterrupt` na wierszach; `projects[]` zapamiętane dla tej samej migawki. */
  private decorateRows(rows: DockAgent[]): DockAgent[] {
    const projects = this.deps.projects!;
    let view;
    try { view = projects.decorate(rows, this.factProjects); }
    catch (e) { this.deps.log?.("projects.decorate-failed", { code: errorClass(e) }); return rows; }
    this.lastProjects = { at: this.now(), list: view.projects };
    const facts = new Map<string, HostTerminalFact>(this.host.terminals().map((f) => [`p:${f.view.index}:${f.slot.termNo}`, f]));
    return view.rows.map((a) => {
      const f = a.id.startsWith("p:") && a.group === "working" ? facts.get(a.id) : undefined;
      return { ...a, canInterrupt: !!f && this.hostCaps(f.termId).includes("keys") };
    });
  }

  /** `projects[]` z ostatniej dekoracji (≤ 2 s), inaczej liczone od nowa. */
  private currentProjects(): ProjectRow[] {
    const last = this.lastProjects;
    if (last && this.now() - last.at < 2000) return last.list;
    this.decorateRows(this.list());
    return this.lastProjects?.list ?? [];
  }

  private hostCaps(termId: string): HostCap[] {
    const h = this.host;
    if (isRoutingHost(h)) return h.capsFor(termId);
    return [...(h.caps ?? h.hello.caps ?? [])];
  }

  /** Hosty z caps `spawn` w kolejności trasowania (K.5: Obsidian w kolejności slotów). */
  private spawnHostList(): { hostId: string; label: string }[] {
    const h = this.host;
    if (isRoutingHost(h)) return h.spawnHosts().map((x) => ({ hostId: x.hostId, label: x.label }));
    const caps = h.caps ?? h.hello.caps ?? [];
    return caps.includes("spawn") && typeof h.openSpawn === "function" && h.hello.app !== "moduleone"
      ? [{ hostId: h.hello.hostId, label: h.hello.app === "app" ? "App" : "Obsidian" }] : [];
  }

  private async spawnOnHost(hostId: string, req: HostCmdArgs["spawn"]): Promise<HostOpenResult | null> {
    const h = this.host;
    if (isRoutingHost(h)) return h.spawnOn(hostId, req);
    return hostId === h.hello.hostId && h.openSpawn ? h.openSpawn(req) : null;
  }

  private sendHostKey(req: HostCmdArgs["keys"]): Promise<HostCmdValue["keys"]> {
    const h = this.host;
    if (isRoutingHost(h)) return h.sendKey(req);
    return h.sendKey ? h.sendKey(req) : Promise.resolve({ ok: false, reason: "write-failed" });
  }

  private codexBin(): string | null {
    try { return this.deps.codexBin?.() ?? null; } catch { return null; }
  }

  private glaukaCodexBin(): string | null {
    try { return this.deps.glaukaCodexBin?.() ?? null; } catch { return null; }
  }

  private terminalSpawnOk(): boolean {
    if (!this.terminalApp) return false;
    try { return this.deps.terminalSpawnAvailable?.() ?? true; } catch { return false; }
  }

  /** SpawnCaps (K.2): dostawcy z binarek demona, cele z hostów z caps `spawn` i drogi Terminal.app. */
  private spawnCapsNow(): SpawnCaps {
    const hosts = this.spawnHostList();
    const providers: SpawnCaps["providers"] = [];
    if (this.bin) providers.push("claude");
    if (this.codexBin()) providers.push("codex");
    const targets: SpawnCaps["targets"] = [];
    if (hosts.length) targets.push("obsidian");
    if (providers.length && this.terminalSpawnOk()) targets.push("terminal");
    return {
      available: providers.length > 0 && targets.length > 0, providers, targets, hosts,
      maxPromptChars: SPAWN_PROMPT_MAX,
      rate: { perMinute: SPAWN_RATE.perMinute, perHour: SPAWN_RATE.perHour, remaining: this.spawnRate.remaining() },
    };
  }

  /** POST /api/spawn (K.5) po walidacji wejścia i guardzie. Nigdy pomijanie uprawnień; `--permission-mode auto`
   *  wyłącznie dla Claude Code w folderze przewodnika (`guideSpawnMode`). Audyt bez treści i ścieżek. */
  private async spawnNow(projects: AgentProjects, req: SpawnRequest, peer: PeerInfo | null): Promise<SpawnResult> {
    const view = await projects.view(this.list(), this.factProjects);
    const proj = view.all.find((p) => p.id === req.project);
    if (!proj) throw new ProjectError(404, { error: "unknown-project" });
    // Katalog w chwili żądania: cwd + polecenie = wykonanie kodu (K0-24).
    const check = await projects.resolver.valid(proj.cwd, true);
    if (!check.ok) throw new ProjectError(400, { error: "bad-path", reason: check.reason });
    const caps = this.spawnCapsNow();
    if (!caps.providers.includes(req.provider)) throw new ProjectError(409, { error: "provider-unavailable", provider: req.provider });
    // Tryb uprawnień: wyłącznie `auto` i wyłącznie sesja Claude Code w folderze przewodnika (`guideSpawnMode`).
    const pm = await guideSpawnMode(check.path, req.provider, (req as SpawnRequestMode).permissionMode, {
      home: this.deps.guideHome?.() ?? homedir(), port: this.port, claudeVersion: this.knownClaudeVersion(),
      realpath: (p) => fsRealpath(p), readFile: (p) => fsReadFile(p, "utf8"),
    });
    if (!pm.ok) throw new ProjectError(400, { error: "bad-request", field: "permissionMode" });
    const mode = pm.mode;
    // Trasowanie (K.5 pkt 4): hostId z caps spawn → pierwszy host (Obsidian w kolejności slotów) → Terminal.app.
    const hostId = req.target === "terminal" ? null
      : (req.hostId && caps.hosts.some((h) => h.hostId === req.hostId) ? req.hostId : caps.hosts[0]?.hostId ?? null);
    const terminalOk = req.target !== "obsidian" && caps.targets.includes("terminal");
    if (!hostId && !terminalOk) throw new ProjectError(409, { error: "no-host" });
    // Limit sprawdzany i zapisywany synchronicznie (bez await pomiędzy): równoległe żądania go nie obejdą.
    const wait = this.spawnRate.retryAfterMs();
    if (wait > 0) throw new ProjectError(429, { error: "rate-limit", retryAfterMs: wait });
    this.spawnRate.take();
    const spawnId = "s_" + randomBytes(4).toString("hex");
    const sessionId = req.provider === "claude" ? randomUUID() : null;
    const project: AgentProjectRef = { id: proj.id, label: proj.label };
    let target: SpawnResult["target"] | null = null;
    let id: string | null = null;
    if (hostId) {
      let r: HostOpenResult | null;
      try {
        r = await this.spawnOnHost(hostId, { spawnId, cwd: check.path, provider: req.provider, sessionId, prompt: req.prompt, name: req.name ?? "", projectId: proj.id,
          ...(mode ? { permissionMode: mode } : {}) });
      } catch {
        throw new ProjectError(502, { error: "host-error", message: "The terminal host failed while starting the agent." });
      }
      if (r?.ok) { target = "obsidian"; id = `p:${r.view.index}:${r.slot.termNo}`; }
      else if (r && r.status === 409) throw new ProjectError(409, { error: "limit", message: "The terminal host refused: too many sessions or text it cannot type." });
      else if (r) throw new ProjectError(502, { error: "host-error", message: "The terminal host could not open a new terminal." });
      else if (!terminalOk) throw new ProjectError(409, { error: "no-host" });
    }
    if (!target) {
      const bin = req.provider === "claude" ? this.bin : this.codexBin();
      const cmd = bin ? spawnCommand(check.path, bin, req.provider, sessionId, req.prompt, req.name, mode) : null;
      if (!cmd || !this.terminalApp) throw new ProjectError(502, { error: "host-error", message: "Terminal.app command could not be prepared." });
      const o = await this.terminalApp.openInNewWindow(cmd);
      if (!o.ok) throw new ProjectError(502, { error: "host-error", message: `Terminal.app did not open a window (${o.error}).` });
      target = "terminal";
      id = sessionId ? `c:${sessionId}` : null;
    }
    // Sesja claude trafia do projektu od razu (K.1 krok 0), zanim terminal zgłosi znacznik.
    // Terminal już otwarty: błąd zapisu przypisania nie może zmienić odpowiedzi, bo ponowienie dałoby drugiego agenta.
    if (sessionId) await projects.store.setAssign(sessionId, proj.id).catch(() => { this.deps.log?.("spawn.assign-failed", { spawnId, projectId: proj.id }); });
    if (proj.pinned && proj.kind !== "group") void projects.registry?.touch(proj.id).catch(() => undefined);
    this.deps.log?.("spawn.start", { spawnId, projectId: proj.id, provider: req.provider, target, promptLen: req.prompt ? [...req.prompt].length : 0, peer: peer?.kind ?? null,
      ...(mode ? { mode } : {}) });
    return { ok: true, spawnId, provider: req.provider, sessionId, target, id, project };
  }

  /** Wersja Claude Code znana usłudze (to samo pole co `GET /api/health` → `claude.version`); null = nieznana. */
  private knownClaudeVersion(): string | null {
    try {
      if (this.deps.guideClaudeVersion) return this.deps.guideClaudeVersion();
      const info = this.deps.serverOptions?.health?.info() as { claude?: { version?: unknown } | null } | undefined;
      const v = info?.claude?.version;
      return typeof v === "string" ? v : null;
    } catch { return null; }
  }

  /** POST /api/interrupt (K.4, K0-65): Esc do terminala hosta z caps `keys`; proces i terminal zostają. */
  private async interruptNow(id: string, peer: PeerInfo | null): Promise<{ ok: true; key: "esc" }> {
    const row = this.list().find((a) => a.id === id);
    if (!row) throw new ProjectError(404, { error: "unknown-agent" });
    if (row.group !== "working") throw new ProjectError(409, { error: "not-working" });
    const fact = id.startsWith("p:") ? this.factForRow(id) : undefined;
    if (!fact || !this.hostCaps(fact.termId).includes("keys")) throw new ProjectError(409, { error: "no-terminal" });
    const now = this.now();
    this.trackInput(this.host.terminals(), now);
    const seen = this.inputSeen.get(fact.termId);
    if (fact.sending || this.input.busyTerm(fact.termId) || (seen && seen.at > 0 && now - seen.at < (this.deps.interruptQuietMs ?? 1500))) {
      throw new ProjectError(409, { error: "busy" });
    }
    let r: HostCmdValue["keys"];
    try { r = await this.sendHostKey({ termId: fact.termId, key: "esc" }); }
    catch { throw new ProjectError(502, { error: "host-error", message: "The terminal host failed to send Esc." }); }
    this.deps.log?.("interrupt", { ok: r.ok, reason: r.ok ? null : r.reason, peer: peer?.kind ?? null });
    if (r.ok) return { ok: true, key: "esc" };
    if (r.reason === "busy") throw new ProjectError(409, { error: "busy" });
    if (r.reason === "gone") throw new ProjectError(409, { error: "no-terminal" });
    throw new ProjectError(502, { error: "host-error", message: "The terminal host did not accept Esc." });
  }

  connection(agents: DockAgent[]): DockConnection {
    return { ...this.conn.snapshot(), stalled: agents.filter((a) => a.networkError).map((a) => a.id) };
  }

  commander(): Commander | null {
    return this.commanderInst;
  }

  /** Owner presence: HIDIdleTime z pamięci podręcznej (odświeżana w tle co ≥5 s). */
  ownerIdleMs(): number | null {
    return this.idle.get();
  }

  /** Polecenie `modularos` (kontrakt N17 §5, reguła obcej tury): sesje, na które wskazuje żywy proces agenta o tym
   *  pidzie, z tych samych źródeł, z których InputService bierze sesję wpisu. Kolejność = pewność: proces, który
   *  uruchomił hooki sesji (najnowszy hook, więc po `/clear` nowa sesja), feed `claude agents` (także nieświeży),
   *  sesja terminala, pod którego PTY biegnie proces (to ją znakuje wpis z telefonu), Codex w terminalu, rekord
   *  z hooków z żywym pidem, na końcu argv (po `/clear` nieaktualne). Werdykt sprawdza obcą turę na każdej z nich;
   *  pusta lista = sesja nieznana (odmowa). */
  agentSessionsForPid(pid: number): string[] {
    if (!Number.isSafeInteger(pid) || pid <= 1) return [];
    const out: string[] = [];
    const add = (s: string | null | undefined) => {
      if (typeof s === "string" && s && !out.some((x) => x.toLowerCase() === s.toLowerCase())) out.push(s);
    };
    const guard = (f: () => void) => { try { f(); } catch { /* źródło niedostępne */ } };
    guard(() => add((this.deps.hookPids ?? AGENT_HOOK_PIDS).sidOf(pid)));
    const feed = this.claudeAgents;
    const fresh = !!feed?.ok && this.now() - feed.lastSuccessAt < 10_000;
    let claude = new Map<string, ClaudeAgentInfo>();
    guard(() => {
      claude = dedupeClaudeAgents(feed?.list() ?? []);
      for (const [sid, ca] of claude) if (ca.pid === pid) add(sid);
    });
    guard(() => {
      const chain = this.chainOf(pid);
      const facts = this.host.terminals().filter((f) => typeof f.ptyPid === "number" && chain.includes(f.ptyPid));
      if (!facts.length) return;
      const binds = this.bindTerminals(this.host.terminals(), claude, fresh);
      for (const f of facts) { add(this.hookSid(f, claude, fresh)); add(binds.get(f.termId)); }
    });
    const st = this.sessions?.state;
    if (st) {
      for (const rec of Object.values(st.sessions)) {
        if (rec.phase === "ended") continue;
        guard(() => { if (rec.agent === "codex" && this.codexTerminal(rec)?.pid === pid) add(rec.sid); });
        guard(() => { if (this.livePid(rec.sid, rec, claude.get(rec.sid), fresh) === pid) add(rec.sid); });
      }
    }
    guard(() => {
      const t = this.procTable;
      if (t?.ok) for (const a of t.agentSessions()) if (a.pid === pid && a.sessionId) add(a.sessionId);
    });
    return out;
  }

  /** Nazwa folderu sesji (bez ścieżki) dla pytania aplikacji; "" = nieznana. */
  agentFolderOf(sid: string | null): string {
    if (!sid) return "";
    const cwd = this.sessions?.state.sessions[sid]?.cwd;
    return typeof cwd === "string" && cwd ? basename(cwd) : "";
  }

  /** Wykonawca `app.*`: host `moduleone` o pid nadzorcy (tylko HostRegistry demona); null = brak. */
  agentAppHost(supervisorPid: number | null): AppHost | null {
    const h = this.deps.host as TerminalHost & { appHost?: (pid: number | null) => AppHost | null };
    return typeof h.appHost === "function" ? h.appHost(supervisorPid) : null;
  }

  judgeStats(): ReturnType<AgentJudge["stats"]> | null {
    return this.judge?.stats() ?? null;
  }

  /** Karty w `<autopilot>/cards` i wspólny licznik Glauki; bez dziennika (tryb embedded) — bez kart, limit w pamięci. */
  private judgeOptions(): AgentJudgeOptions {
    const dir = this.deps.journalDir;
    const files = this.commanderInst?.glaukaFiles?.() ?? null;
    const calls: JudgeCalls | null = files ? { reserve: (r) => files.reserveCall(r) } : null;
    return { ...(dir ? { cards: new CardStore(join(autopilotDirFor(dir), "cards")) } : {}), ...(calls ? { calls } : {}),
      ...(this.deps.transcriptFile ? { transcriptFile: this.deps.transcriptFile } : {}),
      ...(this.deps.judgeDir ? { dir: this.deps.judgeDir } : {}), models: this.glaukaModelState, ...(this.deps.log ? { log: this.deps.log } : {}),
      codexBin: () => this.glaukaCodexBin(), clock: { now: () => this.now(),
      setTimeout: (fn, ms) => { const t = setTimeout(fn, ms); t.unref?.(); return t; }, clearTimeout: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) } };
  }

  /** Settings › models (`POST /api/glauka/models`): `get` = model i wysiłek obu grup, znacznik poziomu nieprzyjętego, licznik
   *  wywołań z kategoriami i czy jest Claude Code; `set` = zmiana grupy (wartości z zamkniętej listy, inaczej 400 i nic
   *  nie zapisane). Błąd zapisu = 500, a usługa zostaje przy poprzednich wartościach. */
  async glaukaModels(o: Record<string, unknown>): Promise<{ status: number; body: Record<string, unknown> }> {
    return glaukaModelsRoute(this.glaukaModelState, o, async () => {
      const files = this.commanderInst?.glaukaFiles?.() ?? null;
      let calls: unknown = null;
      try { calls = files ? await files.calls() : null; } catch { calls = null; }
      return { calls, claude: !!this.bin };
    });
  }

  /** Pliki z karty agenta (względne, wewnątrz projektu) i katalog projektu; projekt prywatny i Codex = brak. */
  private async cardFilesOf(id: string): Promise<{ cwd: string; files: string[] } | null> {
    const row = this.list().find((a) => a.id === id);
    const cards = this.judge?.cards ?? null;
    if (!row?.sessionId || !row.cwd || row.provider === "codex" || !cards || looksPrivate(row.cwd)) return null;
    const card = await cards.get(cardId("claude", row.sessionId)).catch(() => null);
    return card && !card.facts ? { cwd: row.cwd, files: card.files.slice(0, 3) } : null;
  }

  /** Karta agenta dla aplikacji (`POST /api/glauka/card`): `get` = karta i stan czytania, `refresh` = czytanie na żądanie
   *  (pula rozmowy) i ten sam widok. Treść karty to dane z transkryptu: aplikacja rysuje ją jako zwykły tekst. Projekt
   *  prywatny ma stan `private` od pierwszego otwarcia (także przed pierwszą kartą): widok z samych faktów (nazwa projektu
   *  ze ścieżki, bez czytania plików), a czytanie na żądanie = 403 `private-project`. */
  async agentCard(id: string, op: "get" | "refresh"): Promise<{ status: number; body: Record<string, unknown> }> {
    const row = this.list().find((a) => a.id === id);
    if (!row) return { status: 404, body: { ok: false, error: "unknown-agent" } };
    const sid = row.sessionId ?? null;
    const view = (v: Omit<CardView, "id">, cid: string) => ({ status: 200, body: { ok: true, card: { id: cid, ...v } } });
    if (!sid) return { status: 404, body: { ok: false, error: "no-session" } };
    // Sesja Codexa: karta, gdy usługa zna pliki sesji Codexa (monitor); bez niego dawny stan „codex”.
    const codex = row.provider === "codex";
    if (codex && !this.codexSessions) return view({ state: "codex", behind: 0, resumesAt: null, limit: null, card: null }, cardId("codex", sid));
    // Without Claude Code and Codex nothing reads the session: an honest state and no reading, also on refresh.
    if (codex && !this.bin && !this.glaukaCodexBin()) return view({ state: "needs-claude", behind: 0, resumesAt: null, limit: null, card: null }, cardId("codex", sid));
    const judge = this.judge;
    const cards = judge?.cards ?? null;
    if (!judge || !cards) return { status: 501, body: { ok: false, error: "cards-unavailable" } };
    const provider = codex ? "codex" as const : "claude" as const;
    const cid = cardId(provider, sid);
    const cwd = row.cwd ?? "";
    const priv = looksPrivate(cwd);
    if (op === "refresh" && priv) return { status: 403, body: { ok: false, error: "private-project" } };
    // Stan pliku sesji: Claude Code z listy CLI, Codex z monitora (ścieżka po sprawdzeniu).
    const ro = codex ? this.codexSessions?.rollout(sid) ?? null : null;
    const sigNow = () => {
      if (codex) return ro ? String(Math.round(ro.mtimeMs)) : "";
      const tr = this.claudeAgents?.transcript({ sessionId: sid, cwd }) ?? null;
      return tr ? String(Math.round(tr.mtime)) : "";
    };
    let refreshed = false;
    // Codex bez znanego pliku sesji: nie ma czego czytać (wywołanie modelu bez rozmowy).
    if (op === "refresh" && this.masterState.judge && judge.refresh && (!codex || ro)) {
      const fact = this.factForRow(row.id);
      const termId = fact?.termId;
      const screen = termId ? () => this.host.readRecentLines(termId, 40).then((lines) => lines.join("\n")) : () => "";
      refreshed = judge.refresh({ sid, sig: sigNow(), cwd, screen, priority: -1, onDemand: true,
        facts: `on-demand read; board heuristic: ${row.group} — ${row.detail.kind}: ${row.detail.text}`,
        ...(codex ? { provider: "codex" as const, transcript: ro?.path ?? null } : {}) });
    }
    const card = await cards.get(cid).catch(() => null);
    const info = judge.readInfo?.(sid) ?? { reading: judge.isJudging(sid), limitUntil: null, limit: null };
    const sig = sigNow();
    let state: CardView["state"];
    let behind = 0;
    const turnsBehind = () => (codex
      ? (ro ? this.codexBehindCache.get(ro.path, card?.cursor ?? null) : Promise.resolve(null))
      : this.behindCache.get((this.deps.transcriptFile ?? transcriptPath)(cwd, sid), card?.cursor ?? null)).catch(() => null);
    if (card?.facts) state = card.facts;
    else if (priv) state = "private";
    else if (info.reading || refreshed) {
      // „reading 2 new turns…”: tury od kursora karty (bez karty: od ogona pliku); 0 = samo „reading…”.
      state = "reading";
      behind = Math.max(0, (await turnsBehind()) ?? 0);
    } else if (info.limitUntil !== null && (!card || card.sig !== sig)) state = "limit";
    else if (!card) state = "none";
    else if (sig && card.sig !== sig) {
      state = "stale";
      behind = Math.max(1, (await turnsBehind()) ?? 1);
    } else state = "fresh";
    // Projekt prywatny: nigdy pól modelu w widoku; przed pierwszą kartą same fakty ze ścieżki.
    const shown = !priv || card?.facts ? card
      : factsOnly(card ?? { ...emptyCard(cid), provider, project: cleanField(projectName(cwd), 80) }, "private");
    return view({ state, behind, resumesAt: state === "limit" ? info.limitUntil : null, limit: state === "limit" ? info.limit : null, card: cardForView(shown) }, cid);
  }

  /** Migawka CLI dla cli.sync; nieświeży feed = odrzucenie (ten tick bez uzgodnienia). */
  cliSessions(): Promise<CliSessionInfo[]> {
    const feed = this.claudeAgents;
    if (!feed || !feed.ok || this.now() - feed.lastSuccessAt >= 10_000) return Promise.reject(new Error("claude agents feed is stale"));
    const judgeDir = this.judge?.dir;
    const commanderCwd = this.commanderInst?.cwd;
    const list = dedupeClaudeAgents(feed.list().filter((a) => a.cwd !== judgeDir && a.cwd !== commanderCwd));
    return Promise.resolve([...list.values()].map((a) => ({
      sid: a.sessionId,
      state: a.state === "blocked" || a.status === "waiting" ? "blocked"
        : a.state === "working" || a.status === "busy" ? "working"
        : a.state ?? a.status,
      name: a.name || null,
      cwd: a.cwd || null,
      kind: a.kind || null,
      startedAt: a.startedAt,
    })));
  }
}

/** Why a prompt was not typed into a Codex session, in one English sentence for the draft card. */
function codexRefusalText(name: string, reason: InputReason | undefined): string {
  switch (reason) {
    case "not-idle": case "unstable": return `${name} is working. Send again when it stops.`;
    case "pending": return `${name} is waiting for your answer in Codex. Answer it there first.`;
    case "draft": return `${name} has text typed in its prompt. Clear it, then send.`;
    case "unsupported-terminal": return `${name} runs Codex outside a modularOS or Obsidian terminal. Copy the prompt and paste it there.`;
    case "unsupported": return `Glauka can't type into ${name}. Copy the prompt and paste it there.`;
    default: return `${name} isn't ready for a prompt. Nothing was typed. Check its terminal.`;
  }
}
