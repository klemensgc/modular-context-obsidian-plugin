/** Local desk board: session monitoring, terminal focus, and explicit human
 *  responses to live Claude Code hooks. Binds to 127.0.0.1 only. */
import { randomUUID } from "node:crypto";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { DOCK_PAGE_HTML } from "./dock-page";
import type { WorkflowRun } from "./workflows";
import { askKey, BridgeError, ControlBridge, type DockRequest, type SettledListener } from "./control-bridge";
import { CommanderError, defaultCommanderCapabilities, type Commander, type CommanderAction } from "./commander";
import { CLOSE_ID_RE, CLOSE_MAX_IDS, FocusError, type FocusClosing, type FocusState } from "./focus";
import { ATTENTION_MIN_TURN_MAX_MS, ATTENTION_MIN_TURN_MS, sanitizeAttentionMinTurnMs } from "./attention";
import { COMMANDER_AUDIO_BODY_LIMIT, CommanderVoiceError } from "./commander-voice";
import { getDockAsset } from "./dock-assets";
import { PET_ID_RE, listPets, petSheet } from "./dock-pets";
import { HookIntake, terminalFromHeaders, type HookPrompt } from "./hook-intake";
import type { RoutineIntakeHooks } from "./routine-gate";
import { RoutineError, type RoutineService } from "./routines";
import { PROPOSAL_ID_RE, ROUTINE_ID_RE } from "./routine-store";
import type { SessionStore } from "../session-store";
import { sessionSources, type CliSessionInfo } from "../state";
import { ProcTable } from "../proc-table";
import { installSecrets, type InstalledSecrets } from "../secrets/service";
import { SECRETS_ROUTE_SET, secretsRoute } from "../secrets/routes";
import { isTelemetryPath } from "../telemetry/routes";
import { noteSwallowed } from "../telemetry/counters";
import { GUARDED_ROUTES, MULTIPLAYER_ROUTE_PREFIX, PeerGuard, PROJECT_GUARDED_ROUTES, ROUTINE_GUARDED_ROUTES, type GuardedRoute, type PeerGuardOptions, type PeerInfo, type PeerPolicy, type ProjectGuardedRoute } from "./peer-guard";
import { ProjectError } from "./agent-projects";
import { AGENT_ROUTE_PREFIX, handleAgentRoute, type AgentRoutesDeps } from "./agent-routes";
import { AGENT_TURNS, ownPackage, promptFromSessionHook, ServiceTree, type AgentTurns } from "./agent-verdict";
import { TypedAsks } from "../multiplayer/ask-typed";
import { AGENT_SWITCH } from "../remote/supervisor-frames";
import type { AppHost } from "../hosts";
import {
  buildAnswers, MINE_HIDE_AFTER_MAX_MS, MINE_HIDE_AFTER_MS, PinError, pickTabRow, rowAsks, rowPermission, rowQuestion, rowTerminalQuestion, sanitizeHideAfterMs,
  type MinePermission, type MineQuestion, type MineTerminalQuestion, type MineView, type PinFlags,
} from "./mine";
import { parseSpawnRequest } from "./spawn";
import type { DockTab, DockTabsView } from "./dock-tabs";
import { R3_C1_ROUTE_SET, r3C1Route, type R3C1RouteHooks } from "./r3-c1-routes";
import { MUTE_SID_RE, type SessionMutes } from "./session-mute";
import { PROJECT_FILTER_RE, TIDY_ROUTE_SET, tidyRoute, type TidyRouteHooks } from "./tidy-routes";
import { FOLLOW_ROUTE_SET, followRoute, type FollowRouteHooks } from "./follow-routes";
import { FOLLOW_MAX, type FollowView } from "./follow";
import { DOTS_DEFAULT, DOTS_SETTINGS, DOTS_SOURCES, sanitizeDotsSetting, type DotsSetting, type FilterView, type GroupsView } from "./groups";
import { parseTidyPatch, sanitizeTidyOverrides, type TidyOverrides } from "./tidy";
import type { FocusModeView } from "./focus-mode";
import type { WorkflowEnd } from "./workflow-ends";
import { AWAY_AFTER_DEFAULT_MS, sanitizeAwayAfterMs, validAwayAfterMs, type AwayView } from "./away";
import type { AgentProjectRef, ProjectRow, SpawnCaps, SpawnRequest, SpawnResult } from "@mc/shared";
import type { InputCaller, InputReason, InputResult, InputStatus } from "../input-service";
import {
  parseProfilePatch, SettingsReadOnlyError, SettingsValidationError,
  type BinKey, type Language, type ProfilePatch, type RoutinesSettings, type VoiceSettings,
} from "../settings-store";

/** Same buckets as Claude Code's agent view, plus plain terminals. */
export type DockGroup = "needs" | "working" | "done" | "idle" | "terminal";
export type DockCertainty = "certain" | "probable" | "guess";
export type DockDetailKind =
  | "answer" | "confirm" | "asked" | "decide" | "stuck" | "error" | "doing" | "done" | "claimed" | "start" | "shell";
export type DockFocusResult = "focused" | "opened" | "elsewhere" | "gone";

export interface DockAgent {
  /** `monitor=1`: sesja wywołała trasę `/api/agent/*` (polecenie `modularos`). */
  usedModularos?: boolean;
  /** `monitor=1`: liczba zakończonych tur sesji (Stop) widzianych przez tę usługę. */
  turnsDone?: number;
  /** Multiplayer (experimental): this session works on another person's approved request; its questions and
   *  permission requests carry the request id and the sender's name. */
  mpOrigin?: { mpTaskId: string; fromDisplayName: string };
  /** Multiplayer stage 1c: this session works on a prompt from another Mac of the owner ("controlled by <name>"). */
  mpControl?: { byName: string; taskId: string; since: number };
  /** Dostawca sesji, niezależnie od hosta terminala. */
  provider?: "claude" | "codex";
  /** Lokalna, nierozstrzygnięta akcja bez przycisków odpowiedzi na module. */
  pendingCodexAction?: number;
  /** "p:<view>:<session>" for a terminal in the plugin, "c:<claude session uuid>" otherwise. */
  id: string;
  sessionId?: string | null;
  /** Transcript event times, not polling-derived decorative ticks. */
  activity?: number[];
  errors?: number[];
  feed?: { at: number; text: string }[];
  activityTruncated?: boolean;
  networkError?: boolean;
  request?: DockRequest | null;
  canRetry?: boolean;
  /** A live bound Claude terminal at a verified empty prompt. */
  canPrompt?: boolean;
  /** Host of this terminal row is briefly disconnected; the row is its last snapshot (HostRegistry grace). */
  reconnecting?: boolean;
  name: string;
  /** Trusted SVG markup from the plugin's own glyph set (never user content). */
  glyphSvg: string;
  group: DockGroup;
  kind: "interactive" | "background" | "terminal";
  detail: { kind: DockDetailKind; text: string };
  meta: string;
  certainty: DockCertainty | null;
  /** ms since the last sign of life. */
  ageMs: number | null;
  /** ms since the current turn started (working only). */
  elapsedMs: number | null;
  inPlugin: boolean;
  active: boolean;
  workflows: WorkflowRun[];
  /** Where the session lives, for context switching: "Obsidian · terminal 3/8", "Terminal · ttys004", "background". */
  where: string;
  /** Supervisor verdict kind (judge.ts), null while not judged. */
  verdict: string | null;
  /** When that verdict was made (ms); absent or null while not judged. */
  verdictAt?: number | null;
  /** The supervisor's words for the current state (topic, what happened, the open question),
   *  so the master tab can report without a second round-trip; null while not judged. */
  report?: { topic: string; now: string; question: string } | null;
  /** A supervisor call for this state is queued or running. */
  judging: boolean;
  /** Never started — the board hides it and only counts it. */
  empty: boolean;
  /** A reply the supervisor will type into this terminal at fireAt unless stopped. */
  nudge: { text: string; fireAt: number } | null;
  /** The last reply the supervisor typed here. */
  lastNudge: { text: string; at: number } | null;
  /** Working folder of the session (the sheet shows it; resume reopens it there). */
  cwd?: string;
  /** Short model label ("opus 4.7"), "" when unknown. */
  model?: string;
  /** Last sign of life (ms epoch), null when unknown; the page sorts "recent" by it. */
  lastActive?: number | null;
  /** From the board's session memory: the session is no longer running anywhere. Live rows: false. */
  closed?: boolean;
  /** When the board first missed it (ms epoch); null on live rows. */
  closedAt?: number | null;
  /** A closed session whose transcript still exists (POST /api/resume can reopen it); false on live rows. */
  resumable?: boolean;
  /** Runda focus (K0-55): wiersz jest obserwowany (tarcza + alarm). Brak = stary demon. */
  watched?: boolean;
  /** Lista zadań agenta z ogona transkryptu (K0-57): tylko przy ≥ 2 pozycjach, inaczej null. */
  tasks?: DockAgentTasks | null;
  /** Runda nocna (WP-NOC K.3): projekt wiersza (null = „Other”); brak = stary demon. */
  project?: AgentProjectRef | null;
  /** Tab pluginu terminala (`tabs[].id` w GET /api/agents); tylko wiersze `p:` przy pluginie z tabami. */
  tabId?: string;
  /** Gałąź własnego checkoutu (worktree) wiersza; null bez gita. */
  branch?: string | null;
  /** „Stop turn” możliwy: wiersz p: z żywym terminalem hosta z caps `keys` i grupa working. */
  canInterrupt?: boolean;
  /** Runda 2 widgetu (D2): oczekujące pytanie AskUserQuestion z mostka (pierwsze pytanie decyzji); tylko w GET /api/agents. */
  question?: MineQuestion;
  /** Pytanie AskUserQuestion, które stoi już tylko w terminalu agenta (mostek oddał hook bez odpowiedzi): karta pokazuje je
   *  do przeczytania i odsyła do terminala. Tylko w GET /api/agents, tylko przy wierszu `needs` bez oczekującej decyzji. */
  terminalQuestion?: MineTerminalQuestion;
  /** Runda 2 widgetu (D9): oczekująca zgoda na narzędzie z pełnym poleceniem; tylko w GET /api/agents. */
  permission?: MinePermission;
  /** R3 C1 (S7): długość ostatniej zakończonej tury zmierzona przez TurnClock (ms); tylko na spoczywających wierszach,
   *  których koniec tury demon widział (brak pola = nieznana). */
  turnMs?: number | null;
  /** R3 C1 (S7): ostatnia tura była krótka (< próg uwagi): bez alarmu `done`, dźwięku i karty TO REVIEW; grupa zostaje `done`. */
  shortTurn?: true;
  /** Sprzątanie (16.11, tylko w GET /api/agents): stare pytanie w sesji bez żywego terminala (`mine.stale`). */
  stale?: true;
  /** Sprzątanie (16.11, tylko w GET /api/agents): koniec tury jeszcze nieobejrzany (`mine.unseen`). */
  unseen?: true;
  /** WP-FOLLOW-CUSTOMIZE (tylko w GET /api/agents): agent śledzony wprost (żywa pozycja `follow`). */
  followed?: true;
  /** WP-FOLLOW-CUSTOMIZE (tylko w GET /api/agents): klucz śledzonej grupy (`tab:…`, `proj:…`), przez którą wiersz przerywa. */
  followedVia?: string;
  /** WP-FOLLOW-CUSTOMIZE: grupa wiersza w bieżącym źródle kropek (`groups.items[].id`). */
  groupId?: string;
  /** WP-FOLLOW-CUSTOMIZE: klient, w którym żyje sesja (grupowanie i skok; `where` to tekst dla człowieka). */
  client?: DockClient;
  /** WP-GLAUKA-ROZMOWA §5.7: sesja w trybie `bypassPermissions` (z hooka). Z rozmowy tylko Open/Follow. Brak = nie albo nieznany. */
  bypass?: true;
}

export type DockClient = "obsidian" | "claude-app" | "codex-app" | "terminal" | "background" | "other";

/** Postęp listy zadań agenta (TodoWrite / TaskCreate+TaskUpdate): `current` = bieżąca pozycja albo "". */
export interface DockAgentTasks { done: number; total: number; current: string }

export interface DockMasterSettings {
  /** AI judge on state changes. */
  judge: boolean;
  /** Judge may type short go-ahead replies into Obsidian terminals. */
  nudges: boolean;
}

/** How the Agents list is laid out (owner's R6 decisions: newest first, one scrolling list). */
export interface DockListSettings {
  /** "recent" = one list by last activity, newest first; "state" = Needs input / Working / Completed / Idle groups. */
  sort: DockListSort;
  /** "scroll" = one momentum-scrolling list; "pages" = the older pager. */
  layout: DockListLayout;
  /** Closed sessions from the board's memory (see dock-sessions.ts) are listed. */
  showClosed: boolean;
  /** Plain shell terminals are listed. */
  showTerminals: boolean;
}

/** Board behaviour the page can change from its own menu; persisted in plugin data. */
export interface DockBoardSettings {
  /** ms of board inactivity before the ambient mode takes over; null = never. */
  ambientAfterMs: number | null;
  /** The embedded Flux (GPU fluid) ambient is offered on the board. */
  fluxAmbient: boolean;
  /** Light or dark board. */
  theme: DockTheme;
  /** Free accent colour, "#rrggbb" lower-case (Obsidian-style picker on the page). */
  accent: string;
  /** Background tone of the dark theme. */
  tone: DockTone;
  /** The publisher's signet as a faint background watermark. */
  watermark: boolean;
  /** Who reports in the second tab: the supervisor chat or a ChatGPT/Codex pet. */
  companion: DockCompanion;
  /** Chosen pet id (see dock-pets.ts), null = none chosen. */
  pet: string | null;
  list: DockListSettings;
  /** Which sessions the lanes band and the home screen show besides the ones working or waiting for a decision (those always):
   *  "3h" = any sign of life in the last 3 hours, "today" = since local midnight (and never less than the last 3 hours). The list (LIST ›) keeps its own settings. */
  laneWindow: DockLaneWindow;
  /** The big clock on the ambient screen (Settings › Appearance › Clock): "minimal" = large light numerals and a date line,
   *  "flip" = two flap cards, "blocks" = square-pixel digits, "particles" = a dial with hands of drifting particles,
   *  "braun" = a classic dial with a copper second hand, "word" = a letter grid that lights the time in words. */
  clock: DockClock;
  /** Baner macOS, gdy agent czeka albo skończył długą turę (krok 12; notify.ts). */
  notify: boolean;
  /** Kanał „wpisz do terminala" do kart Terminal.app (krok 11). Domyślnie wyłączony; włączenie
   *  przez POST /api/settings wymaga klienta-człowieka (peer guard). Strona tablicy go nie pokazuje. */
  terminalAppSend: boolean;
  /** Runda focus (K0-55): jeden systemowy sygnał dźwiękowy na Macu przy alarmie obserwowanego agenta.
   *  UX1 P3: domyślnie wyłączony; włącza go jawne `true`. */
  alarmSound: boolean;
  /** UX1 P4 (`attention.ts`): dźwięk, baner i rozwinięcie widgetu tylko po turze ≥ tyle ms (domyślnie 60 s). */
  attentionMinTurnMs: number;
  /** WP-DESKTOP DT-12 (K0-79): komentarze Glauki (`remark`) na alarmach obserwowanych; wyłącznik w widgecie. */
  glauka: boolean;
  /** Runda 2 widgetu (D7, `mine.ts`): nieprzypięty agent bez ruchu tyle ms chowa się do „Others” (domyślnie 4 h; 0 = nigdy).
   *  Od modelu sprzątania (16.11) demon nie liczy nim listy — próg ciszy to `tidy.idleMs`; klucz zostaje dla zgodności. */
  mineHideAfterMs: number;
  /** R3 C1 (S6, `away.ts`): bezczynność właściciela tyle ms = nieobecność (karta powrotu); 0 = wyłączone, 60 s – 1 h. */
  awayAfterMs: number;
  /** Sprzątanie listy (16.11, `tidy.ts`): nadpisania progów właściciela (puste = domyślne `TIDY_DEFAULTS`). */
  tidy: TidyOverrides;
  /** WP-FOLLOW-CUSTOMIZE §3.2 (`groups.ts`): co znaczą kropki przy wcięciu — `auto` (taby, gdy jest wtyczka, inaczej
   *  projekty albo agenci) albo jawne źródło. Settings › Customize › „Dots show”. */
  dotsSource: DotsSetting;
}

/** A POST /api/settings body after validation: every key optional, `list` merged key by key. */
export type DockSettingsPatch = Partial<Omit<DockBoardSettings, "list" | "tidy">> & { list?: Partial<DockListSettings>;
  /** Surowe ciało `tidy` (sprawdzone kształtem; łączone z bieżącymi nadpisaniami w `applyDockSettingsPatch`). */
  tidy?: Record<string, unknown> };

export const DOCK_THEMES = ["dark", "light"] as const;
export const DOCK_TONES = ["warm", "black", "graphite"] as const;
export const DOCK_COMPANIONS = ["supervisor", "pet"] as const;
export const DOCK_LIST_SORTS = ["recent", "state", "project"] as const;
export const DOCK_LIST_LAYOUTS = ["scroll", "pages"] as const;
export const DOCK_LANE_WINDOWS = ["3h", "today"] as const;
export const DOCK_CLOCKS = ["minimal", "flip", "blocks", "particles", "braun", "word"] as const;
export type DockTheme = typeof DOCK_THEMES[number];
export type DockTone = typeof DOCK_TONES[number];
export type DockCompanion = typeof DOCK_COMPANIONS[number];
export type DockListSort = typeof DOCK_LIST_SORTS[number];
export type DockListLayout = typeof DOCK_LIST_LAYOUTS[number];
export type DockLaneWindow = typeof DOCK_LANE_WINDOWS[number];
export type DockClock = typeof DOCK_CLOCKS[number];
/** R5 accent presets. A preset name arriving as `theme` (old page, old plugin data) means dark + that accent. */
export const DOCK_ACCENT_PRESETS: Record<string, string> = {
  copper: "#eb670f", amber: "#f2a93b", ivory: "#f3ebe3", mint: "#3ddc97", sky: "#5ab4ff",
};
const ACCENT_RE = /^#[0-9a-fA-F]{6}$/;

/** Ambient after 30 min of board inactivity; the page may set 1 min .. 24 h or never. */
export const DOCK_SETTINGS_DEFAULTS: DockBoardSettings = {
  ambientAfterMs: 1_800_000, fluxAmbient: true,
  theme: "dark", accent: "#eb670f", tone: "warm", watermark: true, companion: "supervisor", pet: null,
  list: { sort: "recent", layout: "scroll", showClosed: true, showTerminals: true },
  laneWindow: "3h",
  clock: "minimal",
  // Nowa instalacja: banery wyłączone (`sanitizeDockSettings` rozstrzyga brak zapisu: wcześniejsza wersja = włączone).
  notify: false,
  terminalAppSend: false,
  alarmSound: false,
  attentionMinTurnMs: ATTENTION_MIN_TURN_MS,
  glauka: true,
  mineHideAfterMs: MINE_HIDE_AFTER_MS,
  awayAfterMs: AWAY_AFTER_DEFAULT_MS,
  tidy: {},
  dotsSource: DOTS_DEFAULT,
};
export const AMBIENT_AFTER_MAX_MS = 24 * 60 * 60_000;

const isOneOf = <T extends string>(list: readonly T[], v: unknown): v is T => typeof v === "string" && (list as readonly string[]).includes(v);
const isPlainObject = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const presetAccent = (v: unknown): string | null =>
  typeof v === "string" && Object.prototype.hasOwnProperty.call(DOCK_ACCENT_PRESETS, v) ? DOCK_ACCENT_PRESETS[v] : null;

/** Validates a POST /api/settings body: known keys only, each value checked; unknown keys are ignored.
 *  An R5 preset name in `theme` migrates to theme "dark" + that preset's accent (an explicit `accent` wins).
 *  Throws BridgeError(400) naming the first bad field. */
export function parseDockSettingsPatch(o: Record<string, unknown>): DockSettingsPatch {
  const patch: DockSettingsPatch = {};
  if ("ambientAfterMs" in o) {
    const v = o.ambientAfterMs;
    if (v === null) patch.ambientAfterMs = null;
    else if (typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= AMBIENT_AFTER_MAX_MS) patch.ambientAfterMs = v;
    else throw new BridgeError(400, "bad ambientAfterMs");
  }
  if ("fluxAmbient" in o) {
    if (typeof o.fluxAmbient !== "boolean") throw new BridgeError(400, "bad fluxAmbient");
    patch.fluxAmbient = o.fluxAmbient;
  }
  if ("theme" in o) {
    const preset = presetAccent(o.theme);
    if (preset) { patch.theme = "dark"; patch.accent = preset; }
    else if (isOneOf(DOCK_THEMES, o.theme)) patch.theme = o.theme;
    else throw new BridgeError(400, "bad theme");
  }
  if ("accent" in o) {
    if (typeof o.accent !== "string" || !ACCENT_RE.test(o.accent)) throw new BridgeError(400, "bad accent");
    patch.accent = o.accent.toLowerCase();
  }
  if ("tone" in o) {
    if (!isOneOf(DOCK_TONES, o.tone)) throw new BridgeError(400, "bad tone");
    patch.tone = o.tone;
  }
  if ("watermark" in o) {
    if (typeof o.watermark !== "boolean") throw new BridgeError(400, "bad watermark");
    patch.watermark = o.watermark;
  }
  if ("companion" in o) {
    if (!isOneOf(DOCK_COMPANIONS, o.companion)) throw new BridgeError(400, "bad companion");
    patch.companion = o.companion;
  }
  if ("pet" in o) {
    if (o.pet !== null && (typeof o.pet !== "string" || !PET_ID_RE.test(o.pet))) throw new BridgeError(400, "bad pet");
    patch.pet = o.pet as string | null;
  }
  if ("laneWindow" in o) {
    if (!isOneOf(DOCK_LANE_WINDOWS, o.laneWindow)) throw new BridgeError(400, "bad laneWindow");
    patch.laneWindow = o.laneWindow;
  }
  if ("clock" in o) {
    if (!isOneOf(DOCK_CLOCKS, o.clock)) throw new BridgeError(400, "bad clock");
    patch.clock = o.clock;
  }
  if ("notify" in o) {
    if (typeof o.notify !== "boolean") throw new BridgeError(400, "bad notify");
    patch.notify = o.notify;
  }
  if ("terminalAppSend" in o) {
    if (typeof o.terminalAppSend !== "boolean") throw new BridgeError(400, "bad terminalAppSend");
    patch.terminalAppSend = o.terminalAppSend;
  }
  if ("alarmSound" in o) {
    if (typeof o.alarmSound !== "boolean") throw new BridgeError(400, "bad alarmSound");
    patch.alarmSound = o.alarmSound;
  }
  if ("attentionMinTurnMs" in o) {
    const v = o.attentionMinTurnMs;
    if (typeof v !== "number" || !Number.isInteger(v) || v < 0 || v > ATTENTION_MIN_TURN_MAX_MS) throw new BridgeError(400, "bad attentionMinTurnMs");
    patch.attentionMinTurnMs = v;
  }
  if ("glauka" in o) {
    if (typeof o.glauka !== "boolean") throw new BridgeError(400, "bad glauka");
    patch.glauka = o.glauka;
  }
  if ("mineHideAfterMs" in o) {
    const v = o.mineHideAfterMs;
    if (typeof v !== "number" || !Number.isInteger(v) || v < 0 || v > MINE_HIDE_AFTER_MAX_MS) throw new BridgeError(400, "bad mineHideAfterMs");
    patch.mineHideAfterMs = v;
  }
  if ("awayAfterMs" in o) {
    if (!validAwayAfterMs(o.awayAfterMs)) throw new BridgeError(400, "bad awayAfterMs");
    patch.awayAfterMs = o.awayAfterMs;
  }
  if ("dotsSource" in o) {
    if (!isOneOf(DOTS_SETTINGS, o.dotsSource)) throw new BridgeError(400, "bad dotsSource");
    patch.dotsSource = o.dotsSource;
  }
  if ("tidy" in o) {
    const r = parseTidyPatch({}, o.tidy);
    if (!r.ok) throw new BridgeError(400, `bad ${r.field}`);
    patch.tidy = o.tidy as Record<string, unknown>;
  }
  if ("list" in o) {
    const l = o.list;
    if (!isPlainObject(l)) throw new BridgeError(400, "bad list");
    const list: Partial<DockListSettings> = {};
    if ("sort" in l) {
      if (!isOneOf(DOCK_LIST_SORTS, l.sort)) throw new BridgeError(400, "bad list.sort");
      list.sort = l.sort;
    }
    if ("layout" in l) {
      if (!isOneOf(DOCK_LIST_LAYOUTS, l.layout)) throw new BridgeError(400, "bad list.layout");
      list.layout = l.layout;
    }
    for (const key of ["showClosed", "showTerminals"] as const) {
      if (!(key in l)) continue;
      if (typeof l[key] !== "boolean") throw new BridgeError(400, `bad list.${key}`);
      list[key] = l[key] as boolean;
    }
    patch.list = list;
  }
  return patch;
}

/** Current settings + a validated patch (list merged key by key). */
export function applyDockSettingsPatch(current: DockBoardSettings, patch: DockSettingsPatch): DockBoardSettings {
  const { list, tidy, ...rest } = patch;
  const t = tidy ? parseTidyPatch(current.tidy ?? {}, tidy) : null;
  return { ...current, ...rest, list: { ...current.list, ...(list ?? {}) }, tidy: t && t.ok ? t.tidy : { ...(current.tidy ?? {}) } };
}

/** Klucze ustawień tablicy, które zapisuje wcześniejsza wersja: aplikacja przy każdym starcie usługi przenosi do niej
 *  dźwięk (`alarmSound`), host Obsidiana zasiewa wszystkie, a zmiana w Ustawieniach zapisuje swój klucz. */
const EARLIER_KEYS = ["ambientAfterMs", "fluxAmbient", "theme", "accent", "tone", "watermark", "companion", "pet", "list",
  "laneWindow", "clock", "terminalAppSend", "alarmSound", "attentionMinTurnMs", "glauka", "mineHideAfterMs", "awayAfterMs",
  "tidy", "dotsSource"] as const;

/** Ustawienia, w których `notify` to wartość domyślna nowej instalacji (nic nie było zapisane). Pierwszy zapis
 *  ustawień utrwala ją (`withBannersDecision`), żeby kolejne starty nie wzięły instalacji za aktualizację. */
const FRESH_BANNERS = new WeakSet<object>();

/** Banery bez zapisanej wartości: instalacja z zapisanym jakimkolwiek innym kluczem tablicy pochodzi z wcześniejszej
 *  wersji, w której baner był domyślnie włączony, i zostaje włączona; instalacja bez żadnego zapisu jest nowa
 *  i zaczyna z wyłączonymi. */
function bannersDefault(raw: Record<string, unknown>): boolean {
  return EARLIER_KEYS.some((k) => raw[k] !== undefined);
}

/** Łatka ustawień z rozstrzygnięciem banerów nowej instalacji: gdy bieżące `notify` jest wartością domyślną nowej
 *  instalacji, a łatka go nie zmienia, zapisuje je razem z łatką. Inaczej łatka bez zmian. */
export function withBannersDecision(patch: DockSettingsPatch, current: DockBoardSettings | null | undefined): DockSettingsPatch {
  // Utrwalenie zależy od tożsamości obiektu: `current` musi być tym samym obiektem, który zbudował `sanitizeDockSettings`
  // (`hooks.settings()` oddaje kopię w pamięci, nie świeży odczyt), bo `FRESH_BANNERS` pamięta obiekty, nie wartości.
  if (patch.notify !== undefined || !current || !FRESH_BANNERS.has(current)) return patch;
  return { ...patch, notify: current.notify };
}

/** Stored settings (plugin data, possibly hand-edited or from an older version) → a complete,
 *  valid settings object; anything invalid falls back to its default. An R5 preset name stored
 *  as `theme` becomes theme "dark" with that preset as the accent unless a valid accent is stored. */
export function sanitizeDockSettings(raw: Record<string, unknown>): DockBoardSettings {
  const d = DOCK_SETTINGS_DEFAULTS;
  const a = raw.ambientAfterMs;
  const preset = presetAccent(raw.theme);
  const l = isPlainObject(raw.list) ? raw.list : {};
  const out: DockBoardSettings = {
    ambientAfterMs: a === null ? null : typeof a === "number" && Number.isInteger(a) && a >= 0 && a <= AMBIENT_AFTER_MAX_MS ? a : d.ambientAfterMs,
    fluxAmbient: raw.fluxAmbient !== false,
    theme: isOneOf(DOCK_THEMES, raw.theme) ? raw.theme : d.theme,
    accent: typeof raw.accent === "string" && ACCENT_RE.test(raw.accent) ? raw.accent.toLowerCase() : preset ?? d.accent,
    tone: isOneOf(DOCK_TONES, raw.tone) ? raw.tone : d.tone,
    watermark: raw.watermark !== false,
    companion: isOneOf(DOCK_COMPANIONS, raw.companion) ? raw.companion : d.companion,
    pet: typeof raw.pet === "string" && PET_ID_RE.test(raw.pet) ? raw.pet : null,
    list: {
      sort: isOneOf(DOCK_LIST_SORTS, l.sort) ? l.sort : d.list.sort,
      layout: isOneOf(DOCK_LIST_LAYOUTS, l.layout) ? l.layout : d.list.layout,
      showClosed: l.showClosed !== false,
      showTerminals: l.showTerminals !== false,
    },
    laneWindow: isOneOf(DOCK_LANE_WINDOWS, raw.laneWindow) ? raw.laneWindow : d.laneWindow,
    clock: isOneOf(DOCK_CLOCKS, raw.clock) ? raw.clock : d.clock,
    notify: typeof raw.notify === "boolean" ? raw.notify : bannersDefault(raw),
    terminalAppSend: raw.terminalAppSend === true,
    alarmSound: raw.alarmSound === true,
    attentionMinTurnMs: sanitizeAttentionMinTurnMs(raw.attentionMinTurnMs),
    glauka: raw.glauka !== false,
    mineHideAfterMs: sanitizeHideAfterMs(raw.mineHideAfterMs),
    awayAfterMs: sanitizeAwayAfterMs(raw.awayAfterMs),
    tidy: sanitizeTidyOverrides(raw.tidy),
    dotsSource: sanitizeDotsSetting(raw.dotsSource),
  };
  if (typeof raw.notify !== "boolean" && !out.notify) FRESH_BANNERS.add(out);
  return out;
}

/** Binarka w GET /api/config (tylko do odczytu): ścieżka, której użyje runtime, czy jest wykonywalna
 *  i skąd pochodzi (`settings` = ścieżka z settings.json, dla claude także jawne `null` = wyłączony;
 *  `default` = ścieżka domyślna runtime). */
export interface DockConfigBin { path: string | null; ok: boolean; source: "settings" | "default" }

/** Profil demona z settings.json (K0-13, spec D5 §8.4) bez pól liczonych w rdzeniu. */
export interface DockConfigState {
  owner: { name: string | null };
  language: Language;
  voice: VoiceSettings;
  routines: RoutinesSettings;
  bins: Record<BinKey, DockConfigBin>;
  nodePath: string | null;
}

/** Odpowiedź GET/POST /api/config. `voice.daemonTranscription` = demon sam transkrybuje
 *  (CommanderVoice.available(), to samo co `commander.transcription`). */
export interface DockConfigView extends Omit<DockConfigState, "voice"> {
  voice: VoiceSettings & { daemonTranscription: boolean };
}

/** POST /api/resume outcome: 404 no transcript / unknown, 409 live, 500 failure (with a message). */
export type DockResumeResult =
  /** terminal: pozycja nowego terminala hosta; brak = sesja otwarta w nowym oknie Terminal.app. */
  | { ok: true; terminal?: number; id?: string }
  | { ok: false; status: 404 | 409 | 500; error: string };

/** Operacje tras `POST /api/routines/*` (spec D2 v2 §6.2) — fasada `RoutineService` (WP1-E10): serwer tylko
 *  sprawdza CSRF, guard i format identyfikatora, woła operację i mapuje `RoutineError` na status HTTP. Znacznik
 *  (`badge`) i liczby (`health`) dla `GET /api/agents` i `GET /api/health` bez treści szablonów i tytułów. */
export type DockRoutineOps = Pick<RoutineService,
  "badge" | "health" | "list" | "detect" | "approve" | "create" | "dismiss" | "update" | "delete" | "run" | "snooze"
  | "import" | "forget" | "exclude">;

/** `DockServerHooks.routines`: wejścia z hooków (bramka sesji, WP1-E3) i — w demonie — operacje tras.
 *  Trasy działają tylko w trybie `daemon` i tylko przy komplecie operacji (inaczej 501 `routines-unavailable`, R20).
 *  `importAvailable` (brak = `false`): import 30 dni istnieje dopiero z WP1-E8 (K0-25d). */
export type DockRoutines = RoutineIntakeHooks & Partial<DockRoutineOps> & { importAvailable?(): boolean };

export interface DockServerHooks {
  listAgents(): DockAgent[];
  /** „Hide” przy wcięciu: wyciszenie sesji ukrytego agenta (`POST /api/agents/mute`; DockCore: `r3.mutes`). */
  r3?: { readonly mutes: SessionMutes };
  /** Hide this row until its group changes. False when the row is unknown. */
  archiveAgent?(id: string): boolean | Promise<boolean>;
  /** Un-hide one archived row (id) or all of them (no id); returns how many came back. Backs the page's Undo and "Archived · Show". */
  unarchiveAgents?(id?: string): number | Promise<number>;
  /** How many rows are hidden by archive right now. */
  archivedCount?(): number;
  settings?(): DockBoardSettings;
  setSettings?(patch: DockSettingsPatch): Promise<DockBoardSettings>;
  /** Reopen a closed session in a new Obsidian terminal (claude -r) in its own folder. */
  resumeAgent?(id: string): Promise<DockResumeResult>;
  /** Switch to (or open) the terminal for this agent and bring the app forward. `mayOpen` (peer
   *  guard /api/focus): pytany tuż przed otwarciem NOWEGO okna Terminala (`claude attach`); false =
   *  nie otwieraj (agent po drugiej stronie). Zwykły skok do istniejącej karty go nie woła. */
  /** `open: false` (widget, UX1 P1): tylko istniejący terminal — bez `claude attach` / nowego okna. `onApp`: aplikacja
   *  hosta, która dostała fokus (`obsidian`, `app`, `terminal`, `other`), żeby klient mógł ją wyciągnąć na wierzch. */
  focusAgent(id: string, opts?: { mayOpen?: () => Promise<boolean>; open?: boolean; onApp?: (app: string) => void;
    /** KLIK: zamknięta sesja → nowy terminal Obsidiana z `claude -r`; `onReason` = klasa wyniku (`reason` w odpowiedzi). */
    resume?: boolean; onReason?: (reason: string) => void }): DockFocusResult | Promise<DockFocusResult>;
  master(): DockMasterSettings;
  setMaster(patch: Partial<DockMasterSettings>): Promise<DockMasterSettings>;
  /** Stop a pending nudge or send it right away. */
  nudgeAction(id: string, action: "cancel" | "now", peer?: PeerInfo | null): boolean | Promise<boolean>;
  retryAgents?(ids: string[], peer?: PeerInfo | null): Promise<{ results: { id: string; ok: boolean; error?: string }[] }>;
  connection?(agents: DockAgent[]): DockConnection;
  commander?(): Commander | null;
  /** ms since the owner's last keyboard/mouse input on this Mac (null when unknown). */
  ownerIdleMs?(): number | null;
  // ── Polecenie `modularos` (kontrakt N17 §5, agent-routes.ts). Brak = `no-app` i brak sesji. ──
  /** Sesje żywego procesu agenta o tym pidzie (hooki, feed `claude agents`, terminal, Codex, argv); pusta = żadna. */
  agentSessionsForPid?(pid: number): string[];
  /** Nazwa folderu sesji (sama nazwa, bez ścieżki); "" = nieznana. */
  agentFolderOf?(sid: string | null): string;
  /** Host `moduleone` o pid nadzorcy (`HostRegistry.appHost`); null = `no-app`. */
  agentAppHost?(supervisorPid: number | null): AppHost | null;
  judgeStats?(): { queued: number; running: number; callsLastHour: number; capPerHour: number; lastAt: number | null } | null;
  /** Settings › models (`POST /api/glauka/models`, `op` get/set); brak = 501. */
  glaukaModels?(o: Record<string, unknown>): Promise<{ status: number; body: Record<string, unknown> }>;
  /** Karta agenta (`POST /api/glauka/card`, `op` get/refresh); brak = 501. */
  agentCard?(id: string, op: "get" | "refresh"): Promise<{ status: number; body: Record<string, unknown> }>;
  /** Magazyn stanu sesji z hooków (krok 7). Bez niego trasy /hook/* odpowiadają jak zwykle,
   *  ale nic nie trafia do stanu, a /api/sessions jest puste. */
  sessions?: SessionStore;
  /** Migawka `claude agents --json` dla cli.sync. Serwer sam nie polluje CLI — woła to co syncIntervalMs. */
  cliSessions?(): CliSessionInfo[] | Promise<CliSessionInfo[]>;
  /** Tabela procesów: jej zmiany (i kolejne odświeżenia) idą do stanu jako proc.sync. */
  procTable?: ProcTable;
  /** POST /api/terminal/send (krok 11): InputService. Bez niego trasa = 501. */
  terminalSend?(body: { id: string; text: string; mode: "line" | "commander"; rev?: string }, peer: PeerInfo | null): Promise<InputResult>;
  /** GET /api/input/<id>: gotowość kanału na sucho; null = nieznany cel (404). */
  inputStatus?(id: string): InputStatus | null;
  /** Sekcje `input` w /api/capabilities i /api/health. */
  inputInfo?(): { capabilities: object; stats: object };
  /** Linia audytu dla odmowy peer guard (403) — zanim żądanie dotrze do InputService. */
  auditInputRefusal?(caller: InputCaller, peer: PeerInfo | null, reason: InputReason): void;
  /** GET /api/config (K0-14): profil właściciela i binarki. Brak = 501 (tryb embedded). */
  getConfig?(): DockConfigView | Promise<DockConfigView>;
  /** POST /api/config: łatka po `parseProfilePatch` (tylko `owner`, `language`, `voice`, `routines`),
   *  zapis na żywo; wynik jak GET. Brak = 501 (tryb embedded). */
  setConfig?(patch: ProfilePatch, peer: PeerInfo | null): Promise<DockConfigView>;
  /** Rutyny (spec D2 §3.1): surowy prompt i SessionStart z /hook/observe → bramka sesji; w demonie także trasy
   *  `POST /api/routines/*` i pola `routines` w `/api/agents`, `/api/capabilities`, `/api/health` (WP1-E11).
   *  Czytane leniwie przy każdym żądaniu (usługa rutyn powstaje po serwerze); brak = nic / 501. */
  routines?: DockRoutines | null;
  // ── Runda focus (WP-FOCUS F1; K0-54, K0-55, K0-58). Brak = trasy 501, pola w /api/agents puste. ──
  /** Pola `watched`, `alarms`, `closing` w GET /api/agents. */
  focusState?(): FocusState;
  /** POST /api/close: rzuca FocusError (404 no-process, 409 needs-confirm). */
  closeAgents?(ids: string[], confirm: boolean, peer: PeerInfo | null): Promise<FocusClosing>;
  /** POST /api/close/undo: false = po oknie karencji albo nieznany uchwyt (410 too-late). */
  undoClose?(closeId: string): boolean;
  /** POST /api/watch: lista obserwowanych po zmianie; rzuca FocusError (409 limit, 404 unknown). */
  watchAgent?(id: string, on: boolean): Promise<string[]>;
  /** POST /api/alarm/ack. */
  ackAlarm?(id: string): void;
  /** Akcje planu komendanta (K0-58), wykonywane od razu po planie. */
  commanderActions?(actions: CommanderAction[], peer: PeerInfo | null): Promise<CommanderActionsOutcome>;
  // ── Runda nocna (WP-NOC K.3–K.5; K0-60…K0-62, K0-65). Wszystkie opcjonalne: brak = trasy 501 i brak pól. ──
  /** `projects[]` z ostatniego `listAgents()` (GET /api/agents, GET /api/projects). */
  projectList?(): ProjectRow[];
  /** `rev` GET /api/projects. */
  projectsRev?(): number;
  /** Pole `spawn` w GET /api/agents i GET /api/capabilities. */
  spawnCaps?(): SpawnCaps;
  /** POST /api/projects/{add,remove,rename,group,assign}: ciało JSON; rzucają ProjectError. */
  addProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<{ existed: boolean; project: ProjectRow }>;
  removeProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<void>;
  renameProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<ProjectRow>;
  groupProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<ProjectRow>;
  /** POST /api/projects/group/update (WP-FOLLOW-CUSTOMIZE §4): nazwa i foldery grupy własnej. */
  updateGroupProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<ProjectRow>;
  assignProject?(body: Record<string, unknown>, peer: PeerInfo | null): Promise<AgentProjectRef | null>;
  /** POST /api/spawn po walidacji (parseSpawnRequest) i guardzie; rzuca ProjectError. */
  spawnAgent?(req: SpawnRequest, peer: PeerInfo | null): Promise<SpawnResult>;
  /** POST /api/interrupt: Esc do terminala hosta; rzuca ProjectError. */
  interruptAgent?(id: string, peer: PeerInfo | null): Promise<{ ok: true; key: "esc" }>;
  /** Taby pluginu (kontrakt tabów widgetu, 14.11): `tabs[]` w GET /api/agents i `tabId` na wierszach `p:`,
   *  liczone z żywych terminali hostów i tej samej migawki wierszy. null = żaden fakt nie niesie taba
   *  (stary plugin) → pola nie ma. */
  tabList?(rows: DockAgent[]): DockTabsView | null;
  // ── Runda 2 widgetu (D4–D9). Brak = trasy 501, brak pola `mine` (stary demon). ──
  /** Pole `mine` w GET /api/agents z tej samej migawki wierszy co `agents[]`. */
  mineView?(rows: DockAgent[]): MineView | null;
  /** POST /api/pin: przełączniki sesji wiersza; rzuca PinError (404 unknown, 409 no-session | limit). */
  setPin?(id: string, patch: { pinned?: boolean; bell?: boolean }): Promise<{ id: string; sessionId: string } & PinFlags>;
  // ── R3 C1 (kontrakt R3 §3.3–3.5, §4.1). Brak = trasy 501, brak pól i `widget.r3` (stary demon). ──
  /** Pole `focusMode` z wierszy GET /api/agents (już z `tabId`) i `tabs[]` tej samej migawki. */
  focusModeView?(rows: DockAgent[], tabs: DockTab[] | null): FocusModeView | null;
  /** POST /api/focus-mode (rzuca FocusModeError: 404 unknown-tab | no-tabs). */
  setFocusMode?: R3C1RouteHooks["setFocusMode"];
  /** Pole `workflowEnds` (najnowszy pierwszy, ≤ 20). */
  workflowEnds?(): WorkflowEnd[];
  /** `GET /api/health` → `stores`: stan zapisu magazynów stanu tablicy (Follow, schowania, końce workflowów, migawka sesji). */
  storesHealth?(): Record<string, unknown>;
  /** POST /api/workflow-ends/seen: null = nieznany przebieg (404). */
  markWorkflowSeen?: R3C1RouteHooks["markWorkflowSeen"];
  /** Pole `away`; null = funkcja wyłączona (`awayAfterMs = 0`). */
  awayView?(): AwayView | null;
  /** POST /api/away/ack: false = inne `id` niż bieżące (409 changed). */
  ackAway?: R3C1RouteHooks["ackAway"];
  // ── Sprzątanie listy (16.11, `tidy.ts`). Brak = trasy 501, brak `mine.rules` (widget nie pokazuje gestów). ──
  /** POST /api/dismiss: schowanie wiersza do nowej aktywności; rzuca TidyError (404 unknown, 409 pinned | working | no-session). */
  dismissAgent?: TidyRouteHooks["dismissAgent"];
  /** POST /api/tidy: „Clear finished”. */
  tidyAgents?: TidyRouteHooks["tidyAgents"];
  // ── WP-FOLLOW-CUSTOMIZE (§6). Brak = trasy 501, brak pól `follow`/`groups`/`filter` i `widget.follow` (stary demon). ──
  /** Pole `follow` i flagi wierszy (`followed`, `followedVia`) z wierszy odpowiedzi i `mine` tej samej migawki. */
  followFields?(rows: DockAgent[], tabs: DockTab[] | null, mine: MineView | null, filter?: string | null):
    { follow: FollowView; groups?: GroupsView; filter?: FilterView; rows: Map<string, Partial<DockAgent>> } | null;
  /** POST /api/follow (rzuca FollowError). */
  setFollow?: FollowRouteHooks["setFollow"];
  /** POST /api/follow/clear. */
  clearFollow?: FollowRouteHooks["clearFollow"];
  /** POST /api/focus-group. */
  focusGroup?: FollowRouteHooks["focusGroup"];
  // ── WP-GLAUKA-ROZMOWA (§2, §5). Brak = bez dziennika, `POST /api/glauka/did` → 501, brak `glauka` w GET /api/settings. ──
  glaukaJournal?: GlaukaJournalHooks | null;
}

/** Dziennik pracy Glauki widziany przez serwer: prompty z hooków, pytania z wierszy, odpowiedzi z /api/answer, ustawienie. */
export interface GlaukaJournalHooks {
  /** UserPromptSubmit (Claude z /hook/observe; Codex gdy payload niesie tekst). Nie rzuca. */
  onPrompt(p: HookPrompt): void;
  /** Wiersze GET /api/agents po dekoracji (pierwsze zobaczenie pytania). Nie rzuca. */
  onRows(rows: DockAgent[]): void;
  /** Pytanie rozstrzygnięte przez /api/answer: etykieta opcji albo null („typed answer”). */
  onAnswer(row: DockAgent, label: string | null, by: "owner" | "widget" | "module" | "glauka"): void;
  /** Sekcja `glauka` settings.json. */
  settings(): { journal: boolean };
  setSettings(patch: { journal?: boolean }): Promise<{ journal: boolean }>;
}

/** Wynik akcji komendanta: uchwyt cofnięcia zamknięcia (null = nic nie zaplanowano) i wynik per akcja. */
export interface CommanderActionsOutcome {
  undo: FocusClosing | null;
  results: { kind: "close" | "watch"; id: string; ok: boolean; error?: string }[];
  watched?: string[];
}

export interface DockConnection {
  online: boolean | null;
  checkedAt: number;
  outages: { from: number; to: number | null }[];
  stalled: string[];
}

export interface DockServerHandle {
  port: number;
  close(): void;
  hasPending(sessionId: string): boolean;
  /** Ktoś trzyma tablicę otwartą (lease widza po prune) — wyciszenie banerów (krok 12). */
  viewerActive?(): boolean;
  /** Hak zamknięcia decyzji (tablica, terminal, limit, rozłączenie) — kolejka nadzorcy (S3). */
  onDecisionSettled?(listener: SettledListener): () => void;
  /** WP-REMOTE (§3 p. 3): wywołania w procesie dla furtki telefonu — bez HTTP i bez peer guard (wołający jest
   *  uwierzytelniony w furtce sesją konta i podpisem urządzenia). Trasy portu tablicy się nie zmieniają. */
  local?: DockServerLocal;
}

/** WP-REMOTE: wąskie API serwera tablicy w procesie (furtka telefonu). */
export interface DockServerLocal {
  /** Ciało GET /api/agents jak przy `monitor=1`: bez `viewer.touch`. */
  agents(): Record<string, unknown> & { now: number; agents: DockAgent[] };
  /** POST /api/answer | /api/permission tymi samymi regułami co trasa, ale bez peer guard i NIGDY z wysyłką tekstu
   *  do terminala (tekst bez oczekującego pytania = 409 not-waiting). Wynik zamiast odpowiedzi HTTP. */
  widget(path: "/api/answer" | "/api/permission", body: Record<string, unknown>, peer: PeerInfo): Promise<{ status: number; body: Record<string, unknown> }>;
  /** Jawny lease widza (jak POST /api/viewer); zły `viewerId` = wyjątek. */
  viewerLease(viewerId: string, ready: boolean): void;
  /** Wiersze z decyzjami mostka (pytania agentów), jak w planie Glauki na Macu. */
  decorate?(rows: DockAgent[]): DockAgent[];
}

const MAX_BODY = 512 * 1024;
/** Limit ciała tras /hook/* (PostToolUse niesie całe tool_response). */
const HOOK_MAX_BODY = 4 * 1024 * 1024;
const HOOK_ROUTES = new Set(["/hook/observe", "/hook/observe-lite", "/hook/decide"]);
/** Etap 4: the `PreSkillShellCommand` hook that `modularos /ask` installs (never a hook of the hooks installer). */
export const ASK_TYPED_ROUTE = "/ask/typed";

/** UserPromptSubmit from a hook body: session, prompt id and text; null = another event. */
function promptOf(body: string): { sid: string; promptId: string | null; prompt: string } | null {
  if (!body.includes("UserPromptSubmit")) return null;
  try {
    const o = JSON.parse(body) as Record<string, unknown> | null;
    if (!o || typeof o !== "object" || o.hook_event_name !== "UserPromptSubmit" || typeof o.session_id !== "string" || typeof o.prompt !== "string") return null;
    return { sid: o.session_id, promptId: typeof o.prompt_id === "string" ? o.prompt_id : null, prompt: o.prompt };
  } catch { return null; }
}

/** Sesja UserPromptSubmit z ciała hooka, gdy ma znacznik obcej tury; null = inne zdarzenie albo sesja bez znacznika. */
function markedPromptSid(body: string, turns: Pick<AgentTurns, "isForeign">): string | null {
  if (!body.includes("UserPromptSubmit")) return null;
  try {
    const o = JSON.parse(body) as Record<string, unknown> | null;
    if (!o || typeof o !== "object" || o.hook_event_name !== "UserPromptSubmit" || typeof o.session_id !== "string") return null;
    return turns.isForeign(o.session_id) ? o.session_id : null;
  } catch { return null; }
}
const ID_RE = /^(p:\d{1,4}:\d{1,7}|c:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127})$/;
/** Odmowa POST /api/config dla kluczy sekcji CLI (spec D5 §8.4, K0-13a). */
const CONFIG_CLI_ONLY = "ścieżki binarek i limity zadań zmienia tylko dockd config set przy zatrzymanym demonie";
/** /api/input/<id> i /api/terminal/send: id wiersza albo goły UUID sesji. */
const INPUT_ID_RE = ID_RE;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Pole `remote` w /api/capabilities: tylko {available, enabled, gate, port}; wyjątek = niedostępne. */
function safeRemoteCaps(remote: NonNullable<DockServerOptions["remote"]>): object {
  try {
    const c = remote.capabilities() as Record<string, unknown>;
    return { available: c.available === true, enabled: c.enabled === true, gate: typeof c.gate === "string" ? c.gate : "off",
      port: typeof c.port === "number" ? c.port : null };
  } catch { return { available: false, enabled: false, gate: "off", port: null }; }
}

function safeInputInfo(hooks: DockServerHooks): { capabilities: object; stats: object } | null {
  try { return hooks.inputInfo?.() ?? null; } catch { return null; }
}
/** Build id of the page: an open board reloads itself when the plugin ships a new page. */
const PAGE_BUILD = (() => {
  let h = 5381;
  for (let i = 0; i < DOCK_PAGE_HTML.length; i++) h = ((h << 5) + h + DOCK_PAGE_HTML.charCodeAt(i)) | 0;
  return (h >>> 0).toString(36);
})();
const PAGE_HTML = DOCK_PAGE_HTML.replace("__MC_DOCK_BUILD__", PAGE_BUILD);
/** Jawny widz (POST /api/viewer): losowy identyfikator okna klienta z UI decyzji.
 *  16–128 znaków [A-Za-z0-9_-]. */
const VIEWER_ID_RE = /^[A-Za-z0-9_-]{16,128}$/;
const MAX_VIEWERS = 32;
/** Protokół trybu monitorowania i jawnego lease widza. */
const BRIDGE_PROTOCOL = 1;

export interface DockServerOptions {
  /** Nadpisanie czasu lease widza; używane przez izolowane testy integracyjne. Widz wystarcza, by
   *  decyzja czekała bez okna w terminalu; jego utrata niczego nie zwalnia (S0). */
  viewerTimeoutMs?: number;
  /** Nadpisanie WINDOW_EVIDENCE_MS z hook-intake (testy). */
  windowEvidenceMs?: number;
  /** Nadpisanie CODEX_HOLD_MS — jak długo usługa trzyma zgodę Codexa (testy). */
  codexHoldMs?: number;
  /** Nadpisanie CODEX_GRACE_MS — karencja zgody Codexa przed kartą (testy). */
  codexGraceMs?: number;
  /** Okres cli.sync / proc.sync (ms, domyślnie 2000); nadpisywany w testach. */
  syncIntervalMs?: number;
  /** Kto serwuje tablicę (krok 9): plugin w procesie Obsidiana albo demon dockd. Domyślnie embedded. */
  mode?: "embedded" | "daemon";
  /** Dodatki demona do /api/health: info() zawsze, probe() przy ?probe=1 z X-MC-Dock: 1 (dockd doctor). */
  health?: { info(): object; probe(deep: boolean): Promise<object> };
  /** Peer guard tras decyzyjnych (krok 11). Brak = prawdziwy guard (lsof + ProcTable z hooks.procTable
   *  albo własna) — bezpiecznie domyślnie. Testy w procesie wstrzykują PeerGuard.fixed("human"). */
  peerGuard?: PeerGuard;
  /** Polityka per trasa — punkt rozszerzenia (runda „nadzorcy"); domyślnie defaultPeerPolicy. */
  peerPolicy?: PeerPolicy;
  /** pid nadzorcy demona (aplikacja) dla prawdziwego guardu — patrz `PeerGuardOptions.supervisorPid`. */
  peerSupervisorPid?: () => number | null;
  /** Dziennik guardu (`peer.refused`, `peer.unverified`: trasa i klasy, bez pidów i ciał). */
  peerLog?: PeerGuardOptions["log"];
  /** Zdalny dostęp (WP-REMOTE §5.3, tylko demon): `sync` = dziennik zmian dla aplikacji (`GET /api/remote/sync`,
   *  null bez nadzorcy), `capabilities` = pole `remote` w GET /api/capabilities (bez sekretów). Brak = tryb
   *  embedded: trasa odpowiada 501 remote-unavailable. */
  remote?: { sync(nonce: string): { payload: string; mac: string } | null; capabilities(): object };
  /** Multiplayer (experimental, daemon only): local routes `/api/multiplayer/*`; absent or feature off = 404. */
  multiplayer?: { handle(req: IncomingMessage, res: ServerResponse, url: URL, identify: (req: IncomingMessage) => Promise<PeerInfo>): Promise<void>;
    /** Origin of a question/permission of a session that works on a Multiplayer request (data for the widget). */
    originOf?(sid: string | null | undefined): { mpTaskId: string; fromDisplayName: string } | null;
    /** Stage 1c: the session works on a prompt from another Mac of the owner (trail on every row, not only questions). */
    controlOf?(sid: string | null | undefined): { byName: string; taskId: string; since: number } | null;
    /** Etap 2: the agent that answers other people (Superagent): one row per approved request (name, stage, since;
     *  never text). null = no flow. */
    runs?(): { taskId: string; name: string; state: string; since: number }[] | null };
  /** Sejf haseł (kontrakt sejfu §10): podany = testy; brak = własny, nadzorowany tylko w demonie z `MC_DOCK_SUPERVISOR=stdin`. */
  secrets?: InstalledSecrets;
  /** Trasy `/api/agent/*` (testy podmieniają zależności werdyktu i kanału aplikacji). Brak = prawdziwe: identyfikacja
   *  peer guard, tabela procesów, drzewo procesów usługi, przełącznik z ramki `agent.state`, host o pid nadzorcy. */
  agent?: Partial<AgentRoutesDeps> & { turns?: AgentTurns };
  /** Zapisane pidy procesów uruchomionych przez usługę (zadania Codexa z Multiplayera): korzenie drzewa usługi dla R4,
   *  także gdy próbkowanie co 2 s nie zdążyło zobaczyć potomka zadania. */
  agentServiceRoots?: () => number[];
  /** Telemetria (tylko demon): trasy `/api/telemetry/*` i `/api/feedback*` (brak = 404) i wspólny punkt błędów tras. `routeError`
   *  dostaje ścieżkę, status i błąd; do zdarzenia przechodzi wyłącznie identyfikator trasy z listy, status i klasa. */
  telemetry?: {
    handle(req: IncomingMessage, res: ServerResponse, url: URL, identify: (req: IncomingMessage) => Promise<PeerInfo>): Promise<void>;
    routeError?(pathname: string, status: number, error: unknown): void;
  };
}

/** Jak długo po odczycie listy z `monitor=1` aplikacja liczy się jako podłączona (widget czyta co 1–2 s). */
const MONITOR_PRESENCE_MS = 6_000;

/** Obecność widza: suma legacy zegara (GET /api/agents bez monitor=1) i mapy jawnych widzów.
 *  Od S0 decyzja czeka też bez widza, jeśli terminal agenta potwierdził okno (Notification
 *  permission_prompt); widz wystarcza sam — agent bez okna (`claude -p`) czeka wtedy na tablicę.
 *  Utrata widza niczego nie zwalnia. Poza tym banery (viewerActive) i /api/health. */
interface DockViewer {
  active(): boolean;
  /** Legacy: każdy odczyt tablicy bez monitor=1 odnawia zegar. */
  touch(): void;
  /** Jawny lease; ready:false usuwa tylko wskazanego widza. */
  lease(viewerId: string, ready: boolean): void;
  legacyActive(): boolean;
  explicitCount(): number;
  /** Odczyt listy z `monitor=1` (widget, strona przy hoście) w ostatnich MONITOR_PRESENCE_MS — tylko dla zgody Codexa. */
  monitorActive(): boolean;
  monitorTouch(): void;
  /** Usuwa wygasłe wpisy mapy. */
  prune(): void;
}

interface DockContext {
  options: DockServerOptions;
  bridge: ControlBridge;
  viewer: DockViewer;
  serverInstanceId: string;
  startedAt: number;
  leaseMs: number;
  intake: HookIntake;
  guard: PeerGuard;
  secrets: InstalledSecrets;
  agent: AgentRoutesDeps;
}

export function startDockServer(port: number, hooks: DockServerHooks, options: DockServerOptions = {}): Promise<DockServerHandle> {
  return new Promise((resolve, reject) => {
    const bridge = new ControlBridge();
    const viewerTimeoutMs = options.viewerTimeoutMs ?? 20_000;
    let lastViewerAt: number | null = null;
    let lastMonitorAt: number | null = null;
    // Kolejność wstawiania = kolejność odnowień (delete+set), więc pierwszy klucz jest najstarszy.
    const viewers = new Map<string, number>();
    const fresh = (at: number | null | undefined) => typeof at === "number" && Date.now() - at < viewerTimeoutMs;
    const viewer: DockViewer = {
      legacyActive: () => fresh(lastViewerAt),
      explicitCount: () => { let n = 0; for (const at of viewers.values()) if (fresh(at)) n++; return n; },
      active: () => viewer.legacyActive() || viewer.explicitCount() > 0,
      prune: () => { for (const [id, at] of viewers) if (!fresh(at)) viewers.delete(id); },
      touch: () => { lastViewerAt = Date.now(); },
      monitorActive: () => lastMonitorAt !== null && Date.now() - lastMonitorAt < MONITOR_PRESENCE_MS,
      monitorTouch: () => { lastMonitorAt = Date.now(); },
      // Lease i jego utrata nie zwalniają decyzji: okno w terminalu jest widoczne równolegle,
      // a odpowiedź z tablicy po powrocie (bez aktywnego lease) ma działać.
      lease: (viewerId, ready) => {
        viewer.prune();
        viewers.delete(viewerId);
        if (ready) {
          while (viewers.size >= MAX_VIEWERS) viewers.delete(viewers.keys().next().value!);
          viewers.set(viewerId, Date.now());
        }
      },
    };
    // Widz tablicy = ktoś może odpowiedzieć bez okna w terminalu (np. `claude -p`): wtedy decyzja
    // czeka do limitu hooka; bez widza — tylko gdy terminal potwierdzi okno (hook-intake).
    // Te same tury co w trasach `/api/agent/*` (agent.turns niżej).
    const turns = options.agent?.turns ?? AGENT_TURNS;
    const intake = new HookIntake(bridge, hooks.sessions ?? null, Date.now,
      { turns, viewerActive: () => { viewer.prune(); return viewer.active(); }, windowEvidenceMs: options.windowEvidenceMs, codexHoldMs: options.codexHoldMs,
        codexGraceMs: options.codexGraceMs,
        // Zgoda Codexa: wystarczy podłączona aplikacja (widget czyta listę co 1–2 s), bez rozłożonej karty — karta
        // pojawia się dopiero, gdy usługa trzyma decyzję. Widz nie zmienia przy tym banerów ani decyzji Claude Code.
        codexAudience: () => { viewer.prune(); return viewer.active() || viewer.monitorActive(); },
        // Rutyny (spec D2 §3.1, WP1-E3): odczyt `hooks.routines` przy każdym hooku, nie przy starcie.
        onPrompt: (p) => {
          // Rutyny: wyłącznie Claude (spec D2 §3.1). Dziennik Glauki: Claude i Codex (WP-GLAUKA-ROZMOWA §2.3).
          if (p.agent !== "codex") hooks.routines?.onHookPrompt(p);
          try { hooks.glaukaJournal?.onPrompt(p); } catch { noteSwallowed("board.journal"); /* dziennik jest dodatkiem */ }
        },
        onSessionStart: (s) => hooks.routines?.onHookSessionStart(s) });
    let ownTable: ProcTable | null = null;
    const guard = options.peerGuard ?? new PeerGuard({
      procTable: () => hooks.procTable ?? (ownTable ??= new ProcTable()),
      ...(options.peerPolicy ? { policy: options.peerPolicy } : {}),
      ...(options.peerSupervisorPid ? { supervisorPid: options.peerSupervisorPid } : {}),
      ...(options.peerLog ? { log: options.peerLog } : {}),
    });
    const supervised = options.mode === "daemon" && process.env.MC_DOCK_SUPERVISOR === "stdin";
    const secrets = options.secrets ?? installSecrets({ supervised, ...(supervised ? { stdin: process.stdin } : {}), identify: (req) => guard.identify(req),
      procs: () => hooks.procTable ?? (ownTable ??= new ProcTable()), ...(options.peerLog ? { log: options.peerLog } : {}) });
    const tree = options.agent?.tree ?? new ServiceTree({ selfPid: process.pid,
      roots: () => { try { return options.agentServiceRoots?.() ?? []; } catch { return []; } } });
    if (!options.agent?.tree && options.mode === "daemon") (tree as ServiceTree).start();
    let pkg: Promise<string | null> | null = null;
    const agent: AgentRoutesDeps = {
      identify: (req) => guard.identify(req),
      procs: () => hooks.procTable ?? (ownTable ??= new ProcTable()),
      ownPackage: () => (pkg ??= ownPackage()),
      tree,
      turns,
      sessionForPid: (pid) => hooks.agentSessionsForPid?.(pid) ?? null,
      switchOn: () => AGENT_SWITCH.enabled,
      app: () => hooks.agentAppHost?.(options.peerSupervisorPid?.() ?? null) ?? null,
      folderOf: (sid) => hooks.agentFolderOf?.(sid) ?? "",
      version: () => appVersion(process.env.MC_APP_VERSION),
      ...(options.peerLog ? { log: options.peerLog } : {}),
      // Etap 4: typed `/ask` texts and consents of this service process.
      typed: new TypedAsks(Date.now, process.env.HOME ?? null),
      ...(options.agent ?? {}),
    };
    const ctx: DockContext = { options, bridge, viewer, serverInstanceId: randomUUID(), startedAt: Date.now(), leaseMs: viewerTimeoutMs, intake, guard, secrets, agent };
    const stopReconcile = startReconcile(hooks, intake, options.syncIntervalMs ?? 2_000);
    const stopAll = () => { stopReconcile(); bridge.close(); intake.close(); if (!options.secrets) secrets.close(); if (!options.agent?.tree) (tree as ServiceTree).stop(); };
    const server: Server = createServer((req, res) => {
      void handle(req, res, hooks, ctx).catch((error) => {
        const known = error instanceof BridgeError || error instanceof CommanderError || error instanceof CommanderVoiceError;
        // Telemetry: route id from a closed list, status and error class only; the message never leaves this handler.
        try { options.telemetry?.routeError?.(new URL(req.url ?? "/", "http://127.0.0.1").pathname, known ? error.status : 500, error); } catch {}
        if (error instanceof CommanderError && error.reason) return sendJson(res, error.status, { ok: false, error: error.message, reason: error.reason, ...(error.limitS ? { limitS: error.limitS } : {}) });
        if (known) return sendJson(res, error.status, { ok: false, error: error.message });
        // Plik ustawień nowszej wersji: zmiana nie została zapisana ani zastosowana.
        if (error instanceof SettingsReadOnlyError) return sendJson(res, 409, { ok: false, error: "settings-read-only" });
        // Tool inputs and approval payloads can contain secrets. Never log them.
        sendJson(res, 500, { ok: false, error: "Internal error" });
      });
    });
    // The command hook can wait for a human for up to ten minutes. This is an
    // application timeout, not the HTTP socket's idle timeout.
    server.timeout = 0;
    server.requestTimeout = 30_000;
    server.headersTimeout = 15_000;
    const onListenError = (error: Error) => { stopAll(); reject(error); };
    server.once("error", onListenError);
    server.listen(port, "127.0.0.1", () => {
      server.off("error", onListenError);
      const address = server.address();
      const actualPort = typeof address === "object" && address ? address.port : port;
      resolve({ port: actualPort, hasPending: (sid) => bridge.hasPending(sid), viewerActive: () => { viewer.prune(); return viewer.active(); },
        onDecisionSettled: (listener) => bridge.onSettled(listener), local: localApi(hooks, ctx), close: () => {
        stopAll();
        server.close();
        server.closeIdleConnections?.();
      } });
    });
  });
}

/** Ciało GET /api/agents (bez `viewer.touch`, które robi trasa). WP-REMOTE: to samo ciało dostaje furtka przez
 *  `DockServerHandle.local.agents()` (jak monitor=1) — jedna migawka, żadnej drugiej logiki wierszy. */
function agentsBody(hooks: DockServerHooks, ctx: DockContext, monitorOnly: boolean, filterRaw: string | null): Record<string, unknown> & { now: number; agents: DockAgent[] } {
  const { bridge } = ctx;
  const rows = bridge.decorate(hooks.listAgents());
  // „Hide”: wyciszenie kończy się z sesją (wiersz zamknięty albo nieobecny dłużej niż karencja).
  try { hooks.r3?.mutes.observe(rows); } catch { /* wyciszenie jest dodatkiem */ }
  // Runda focus: stan po odczycie wierszy (listAgents przegląda alarmy), `watched` per wiersz (zawsze boolean)
  // z tej samej migawki co pola na górze.
  const focus = focusFields(hooks);
  const watchedSet = new Set(focus.watched);
  // Taby pluginu (14.11): z wierszy przed doklejeniem `watched`; `tabId` tylko na wierszach żywych terminali.
  const tabView = tabFields(hooks, rows);
  const agents = rows.map((a) => {
    const tabId = tabView?.rowTab.get(a.id);
    // Runda 2 (D2, D9): karta pytania i zgody z oczekującej decyzji mostka (plan zostaje w terminalu).
    const question = rowQuestion(a.request), permission = rowPermission(a.request);
    const out: DockAgent = tabId ? { ...a, watched: watchedSet.has(a.id), tabId } : { ...a, watched: watchedSet.has(a.id) };
    if (question) out.question = question;
    if (permission) out.permission = permission;
    // Okno pytania stoi w terminalu, a hook już oddany: treść do przeczytania, odpowiedź tylko w terminalu.
    if (!a.request && a.group === "needs" && a.sessionId) {
      const asked = rowTerminalQuestion(bridge.terminalAsk(a.sessionId));
      if (asked) out.terminalQuestion = asked;
    }
    if (question || permission) {
      const origin = ctx.options.multiplayer?.originOf?.(a.sessionId);
      if (origin) out.mpOrigin = origin;
    }
    const control = a.sessionId ? ctx.options.multiplayer?.controlOf?.(a.sessionId) : null;
    if (control) out.mpControl = control;
    if (monitorOnly && a.sessionId) {
      try { out.usedModularos = ctx.agent.turns.usedModularos(a.sessionId); out.turnsDone = ctx.agent.turns.turnsDone(a.sessionId); } catch { /* liczniki są dodatkiem */ }
    }
    return out;
  });
  // Okna czekające na człowieka (pytanie, zgoda): widget pokazuje każde nowe od razu, także agenta nieśledzonego.
  const asks = rowAsks(agents, (sid) => bridge.terminalAsk(sid)?.key ?? null, askKey);
  const mine = mineFields(hooks, agents);
  // Sprzątanie (16.11): flagi wiersza z tego samego `mine` (stare pytanie, koniec nieobejrzany); stary klient je pomija.
  if (mine?.stale?.length || mine?.unseen?.length) {
    const st = new Set(mine.stale ?? []), un = new Set(mine.unseen ?? []);
    for (const a of agents) {
      if (st.has(a.id)) a.stale = true;
      if (un.has(a.id)) a.unseen = true;
    }
  }
  // WP-FOLLOW-CUSTOMIZE (§6.1): `follow` i flagi wierszy z tej samej migawki co `mine`.
  // `&filter=<projectId>` (§4, stan widoku widgetu): zawęża `groups` i dokłada `filter`; `mine`, `alarms` i `workflowEnds`
  // nigdy nie są filtrowane. Zły format = bez filtra.
  const filter = filterRaw && PROJECT_FILTER_RE.test(filterRaw) ? filterRaw : null;
  const followed = followFieldsOf(hooks, agents, tabView?.tabs ?? null, mine, filter);
  if (followed) for (const a of agents) { const f = followed.rows.get(a.id); if (f) Object.assign(a, f); }
  const net = hooks.connection?.(agents) ?? { online: null, checkedAt: 0, outages: [], stalled: [] };
  return { now: Date.now(), build: PAGE_BUILD, master: hooks.master(), agents, net,
    owner: { idleMs: hooks.ownerIdleMs?.() ?? null }, judge: hooks.judgeStats?.() ?? null, hidden: hooks.archivedCount?.() ?? 0,
    settings: hooks.settings?.() ?? DOCK_SETTINGS_DEFAULTS,
    commander: hooks.commander?.()?.capabilities() ?? defaultCommanderCapabilities(),
    // Decyzje zamknięte w terminalu agenta (ostatnie 30 s) — strona pokazuje „Answered in terminal”.
    settled: bridge.recentTerminal(),
    asks,
    // Znacznik rutyn (R15): rev, open, due, running — bez tytułów i szablonów; treść przez /api/routines/list.
    routines: routineBadge(routineRoutes(hooks, ctx)),
    // Runda focus (WP-FOCUS): obserwowani, niepotwierdzone alarmy i zamknięcia w karencji.
    ...focus,
    // Runda nocna (WP-NOC K.3): projekty (z tej samej migawki co wiersze) i możliwości uruchamiania.
    ...projectFields(hooks),
    // Kontrakt tabów widgetu (14.11): tylko gdy plugin przysyła tabId w faktach.
    ...(tabView ? { tabs: tabView.tabs } : {}),
    // Runda 2 widgetu (D7): jeden zbiór „moich” agentów liczony w demonie.
    ...(mine ? { mine } : {}),
    // R3 C1 (§3.3–3.5): skupienie, końce workflowów i karta powrotu — tylko przy hakach (stary demon: brak kluczy).
    ...r3c1Fields(hooks, agents, tabView?.tabs ?? null),
    ...(followed ? { follow: followed.follow } : {}),
    // WP-FOLLOW-CUSTOMIZE §3: kropki ze stacku (taby, projekty albo agenci) z „resztą”.
    ...(followed?.groups ? { groups: followed.groups } : {}),
    ...(followed?.filter ? { filter: followed.filter } : {}),
    // Widoczny szkic Glauki (identyfikator i wersja): karta na Macu widzi Send, Discard i nowy szkic z telefonu.
    ...glaukaDraftField(hooks),
    // Etap 2 (Multiplayer): rows of the agent that answers other people; absent = an older service or no flow.
    ...mpRunsField(ctx),
    monitorOnly, serverInstanceId: ctx.serverInstanceId };
}

/** `mpRuns` w GET /api/agents: wiersze agenta odpowiadającego innym (imię, etap, od kiedy; bez treści). */
function mpRunsField(ctx: DockContext): { mpRuns?: { taskId: string; name: string; state: string; since: number; peerId?: string }[] } {
  let runs: { taskId: string; name: string; state: string; since: number; peerId?: string }[] | null | undefined;
  try { runs = ctx.options.multiplayer?.runs?.(); } catch { runs = null; }
  return runs ? { mpRuns: runs } : {};
}

/** `glaukaDraft` w GET /api/agents: tylko przy usłudze ze szkicami (null = brak szkicu; brak klucza = stara usługa). */
function glaukaDraftField(hooks: DockServerHooks): { glaukaDraft?: { id: string; rev: number } | null } {
  try {
    const c = hooks.commander?.();
    if (!c || typeof c.phoneDraftMark !== "function" || !c.capabilities().glauka?.draft) return {};
    const m = c.phoneDraftMark();
    return { glaukaDraft: m ? { id: m.id, rev: m.rev } : null };
  } catch { return {}; }
}

/** WP-REMOTE: `DockServerHandle.local` — te same funkcje co trasy, w procesie. */
function localApi(hooks: DockServerHooks, ctx: DockContext): DockServerLocal {
  return {
    agents: () => agentsBody(hooks, ctx, true, null),
    widget: async (path, body, peer) => {
      if (path !== "/api/answer" && path !== "/api/permission") return { status: 404, body: { ok: false, error: "unknown" } };
      if (!body || typeof body !== "object" || Array.isArray(body)) return { status: 400, body: { ok: false, error: "bad request" } };
      const o = body as Record<string, unknown>;
      const id = typeof o.id === "string" && ID_RE.test(o.id) ? o.id : null;
      let out: { status: number; body: Record<string, unknown> } = { status: 500, body: { ok: false, error: "internal" } };
      try {
        await widgetRoute(path, o, id, (status, b) => { out = { status, body: b }; }, hooks, ctx, async () => true, () => peer, true);
      } catch (e) {
        if (e instanceof BridgeError) return { status: e.status, body: { ok: false, error: e.message } };
        throw e;
      }
      return out;
    },
    viewerLease: (viewerId, ready) => {
      if (!VIEWER_ID_RE.test(viewerId)) throw new Error("invalid viewerId");
      ctx.viewer.lease(viewerId, ready);
    },
    decorate: (rows) => ctx.bridge.decorate(rows),
  };
}

/** cli.sync co intervalMs (gdy są sessions i cliSessions) i proc.sync z tabeli procesów
 *  (gdy są sessions i procTable). Timery unref — nie trzymają procesu przy życiu. */
function startReconcile(hooks: DockServerHooks, intake: HookIntake, intervalMs: number): () => void {
  const sessions = hooks.sessions;
  if (!sessions || (!hooks.cliSessions && !hooks.procTable)) return () => undefined;
  const table = hooks.procTable;
  let procAt = 0;
  const pushProc = () => {
    if (!table || !table.ok || table.updatedAt === procAt) return;
    procAt = table.updatedAt;
    const live = table.agentSessions().filter((a) => !!a.sessionId)
      .map((a) => ({ sid: a.sessionId as string, pid: a.pid, tty: a.tty }));
    intake.dispatch({ kind: "proc.sync", at: Date.now(), sessions: live });
  };
  // onChange daje natychmiastową reakcję na zmianę zbioru procesów; kolejne odświeżenia
  // (w ticku) dają reduktorowi histerezę PROC_GONE_STREAK, której samo onChange nie da.
  const offProc = table ? table.onChange(() => pushProc()) : () => undefined;
  let cliBusy = false;
  const tick = () => {
    pushProc();
    if (!hooks.cliSessions || cliBusy) return;
    cliBusy = true;
    Promise.resolve()
      .then(() => hooks.cliSessions!())
      .then((list) => { if (Array.isArray(list)) intake.dispatch({ kind: "cli.sync", at: Date.now(), sessions: list }); })
      .catch(() => { noteSwallowed("board.reconcile"); }) // błąd CLI = brak uzgodnienia w tym ticku
      .finally(() => { cliBusy = false; });
  };
  const timer = setInterval(tick, Math.max(10, intervalMs));
  timer.unref?.();
  return () => { clearInterval(timer); offProc(); };
}

async function handle(req: IncomingMessage, res: ServerResponse, hooks: DockServerHooks, ctx: DockContext) {
  const { bridge, viewer, intake } = ctx;
  // Compare host AND actual listening port; reject DNS rebinding, cross-port
  // local web origins, opaque origins, and browser cross-site requests.
  const host = req.headers.host;
  const port = req.socket.localPort;
  const allowedHosts = new Set([`127.0.0.1:${port}`, `localhost:${port}`]);
  const origin = req.headers.origin;
  if (typeof host !== "string" || !allowedHosts.has(host)
    || (origin !== undefined && origin !== `http://${host}`)
    || req.headers["sec-fetch-site"] === "cross-site") {
    send(res, 403, "text/plain; charset=utf-8", "Forbidden");
    return;
  }
  const url = new URL(req.url ?? "/", "http://127.0.0.1");
  if (SECRETS_ROUTE_SET.has(url.pathname)) return secretsRoute(req, res, url, ctx.secrets.route);
  // Polecenie `modularos` (kontrakt N17 §5): werdykt na każdej trasie, także odczytu; wykonawcą jest aplikacja.
  if (url.pathname.startsWith(AGENT_ROUTE_PREFIX)) { await handleAgentRoute(req, res, url, ctx.agent); return; }
  if (url.pathname.startsWith(MULTIPLAYER_ROUTE_PREFIX)) {
    const mp = ctx.options.multiplayer;
    if (!mp) { sendJson(res, 404, { ok: false, error: "not found" }); return; }
    return mp.handle(req, res, url, (r) => ctx.guard.identify(r));
  }
  if (isTelemetryPath(url.pathname)) {
    const tel = ctx.options.telemetry;
    if (!tel) { sendJson(res, 404, { ok: false, error: "not found" }); return; }
    return tel.handle(req, res, url, (r) => ctx.guard.identify(r));
  }

  if (req.method === "GET" && url.pathname === "/") {
    send(res, 200, "text/html; charset=utf-8", PAGE_HTML);
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/pets") {
    sendJson(res, 200, { pets: listPets() });
    return;
  }
  const petPath = req.method === "GET" ? /^\/assets\/pet\/([^/]+)\/sheet$/.exec(url.pathname) : null;
  if (petPath) {
    // No decoding: a valid pet id has no escapes, anything else is a 404.
    const sheet = petSheet(petPath[1]);
    if (!sheet) { send(res, 404, "text/plain; charset=utf-8", "Not found"); return; }
    sendFile(res, sheet.file, sheet.contentType, sheet.size, "max-age=300");
    return;
  }
  if (req.method === "GET") {
    const asset = getDockAsset(url.pathname);
    if (asset) { send(res, 200, asset.contentType, asset.body, "no-cache"); return; }
  }
  if (req.method === "GET" && url.pathname === "/api/agents") {
    // monitor=1 (klienci zewnętrzni, health-checki) tylko czyta: nie odnawia obecności widza.
    // Bez parametru zostaje legacy touch — strona tablicy nadal tak sygnalizuje widza (banery).
    const monitorOnly = url.searchParams.get("monitor") === "1";
    if (!monitorOnly) viewer.touch(); else viewer.monitorTouch();
    const body = agentsBody(hooks, ctx, monitorOnly, url.searchParams.get("filter"));
    // WP-GLAUKA-ROZMOWA §2.3: pierwsze zobaczenie pytania agenta trafia do dziennika.
    try { hooks.glaukaJournal?.onRows(body.agents); } catch { /* dziennik jest dodatkiem */ }
    sendJson(res, 200, body);
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/capabilities") {
    // Handshake bez efektów ubocznych: nie dotyka lease ani kolejki.
    // terminalDialogs (S0): pytania, plany i zgody idą przez PermissionRequest, okno jest też w terminalu
    // agenta; decyzja czeka bez lease, gdy terminal potwierdzi okno (albo gdy jest widz).
    const bridgeCaps = { protocol: BRIDGE_PROTOCOL, monitorOnly: true, explicitViewer: true, leaseMs: ctx.leaseMs, respond: true, terminalDialogs: true };
    sendJson(res, 200, { ok: true, protocol: BRIDGE_PROTOCOL, serverInstanceId: ctx.serverInstanceId,
      // Kanoniczny klucz: `controlBridge` (czytają go klienci zewnętrzni).
      controlBridge: bridgeCaps,
      // alias zgodności wstecz
      bridge: bridgeCaps,
      commander: hooks.commander?.()?.capabilities() ?? defaultCommanderCapabilities(), mode: ctx.options.mode ?? "embedded",
      routines: routineCapabilities(routineRoutes(hooks, ctx)),
      ...(hooks.inputInfo ? { input: safeInputInfo(hooks)?.capabilities ?? null } : {}),
      // Runda nocna (WP-NOC K.3): tylko przy hakach — stary demon nie ma tych kluczy.
      ...(hooks.projectList ? { projects: { available: true } } : {}),
      ...(hooks.spawnCaps ? { spawn: safeSpawnCaps(hooks) } : {}),
      ...(hooks.interruptAgent ? { interrupt: true } : {}),
      // Onboarding 2 (plan §1): trasa POST /api/onboarding; brak pola = aplikacja mówi o niezgodnej usłudze.
      ...(hooks.commander?.()?.onboardingAvailable?.() ? { onboarding: 1 } : {}),
      // Karta agenta (`POST /api/glauka/card`); brak pola = aplikacja nie pokazuje „What Glauka knows”.
      ...(hooks.agentCard ? { agentCard: 1 } : {}),
      // WP-REMOTE: stan furtki zdalnego dostępu ({available, enabled, gate, port}); tylko demon.
      ...(ctx.options.remote ? { remote: safeRemoteCaps(ctx.options.remote) } : {}),
      // Runda 2 widgetu: trasy pin/answer/permission/focus-tab (stary demon nie ma klucza — widget jak dziś).
      // `viewer`: widget trzyma jawny lease (POST /api/viewer, także `viewerId` w answer/permission), żeby pytanie sesji
      // bez okna w terminalu nie było zwalniane po WINDOW_EVIDENCE_MS („unattended”); `leaseMs` = czas jednego odnowienia.
      ...(hooks.mineView ? { widget: { mine: true, pin: !!hooks.setPin, answer: true, permission: true, focusTab: !!hooks.tabList,
        viewer: true, leaseMs: ctx.leaseMs,
        // R3 C1 (§3.8): skupienie, końce workflowów, karta powrotu i krótka tura (S7); brak klucza = UI rundy 2.
        ...(hooks.focusModeView && hooks.setFocusMode ? { r3: { focusMode: true, workflowEnds: !!hooks.workflowEnds, away: !!hooks.awayView,
          shortTurn: true, maxFocus: 3 } } : {}),
        // Sprzątanie (16.11): gesty „×” i „Clear finished”; brak klucza = stary demon.
        ...(hooks.dismissAgent && hooks.tidyAgents ? { tidy: { dismiss: true, clearFinished: true } } : {}),
        // WP-FOLLOW-CUSTOMIZE (§6.2): jeden zbiór śledzonych; brak klucza = UI rundy 3.
        ...(hooks.followFields && hooks.setFollow ? { follow: { v: 1, max: FOLLOW_MAX } } : {}),
        // WP-FOLLOW-CUSTOMIZE §3: kropki ze stacku i POST /api/focus-group; `filter` = `?filter=<projectId>` (C-3).
        ...(hooks.followFields && hooks.focusGroup ? { groups: { sources: [...DOTS_SOURCES], filter: true } } : {}) } } : {}) });
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/remote/sync") {
    // WP-REMOTE §5.3: dziennik zmian zdalnego dostępu dla aplikacji. Tylko nadzorca (peer guard, polityka
    // „tylko nadzorca”); odpowiedź podpisana MAC kluczem supKey, który zna tylko aplikacja i ta usługa (rura stdin).
    const remote = ctx.options.remote;
    if (!remote) return sendJson(res, 501, { ok: false, error: "remote-unavailable" });
    if (req.headers["x-mc-dock"] !== "1") { send(res, 403, "text/plain; charset=utf-8", "Forbidden"); return; }
    const check = await ctx.guard.check("/api/remote/sync", req, null);
    if (req.socket.destroyed) return;
    // Druga linia obrony: nawet wstrzyknięta polityka nie otworzy tej trasy nikomu poza nadzorcą.
    if (!check.allow || check.peer.kind !== "human" || check.peer.supervisor !== true) {
      return sendJson(res, 403, { ok: false, error: check.allow ? "peer-unknown" : check.error });
    }
    const nonce = req.headers["x-mo-sync-nonce"];
    if (typeof nonce !== "string" || !/^[A-Za-z0-9_-]{22}$/.test(nonce) || Buffer.from(nonce, "base64url").length !== 16) {
      return sendJson(res, 400, { ok: false, error: "bad-nonce" });
    }
    let out: { payload: string; mac: string } | null = null;
    try { out = remote.sync(nonce); } catch { out = null; }
    if (!out) return sendJson(res, 503, { ok: false, error: "no-supervisor" });
    return sendJson(res, 200, { ok: true, payload: out.payload, mac: out.mac });
  }
  if (req.method === "GET" && url.pathname === "/api/projects") {
    // Bez guardu i bez efektów ubocznych widza (K.4): te same wiersze co `projects` w /api/agents.
    if (!hooks.projectList) return sendJson(res, 501, { ok: false, error: "projects-unavailable" });
    hooks.listAgents();
    return sendJson(res, 200, { ok: true, rev: hooks.projectsRev?.() ?? 0, projects: hooks.projectList() });
  }
  if (req.method === "GET" && url.pathname === "/api/health") {
    viewer.prune();
    const state = hooks.sessions?.state;
    sendJson(res, 200, { ok: true, serverInstanceId: ctx.serverInstanceId, build: PAGE_BUILD,
      viewers: { legacyActive: viewer.legacyActive(), explicit: viewer.explicitCount() },
      pending: bridge.size, uptimeMs: Date.now() - ctx.startedAt,
      // Kopie zagnieżdżonych liczników kanałów (spec D5 v2 §9.3): odpowiedź nie dzieli obiektów z HookIntake.
      hooks: { ...intake.stats, shim: { ...intake.stats.shim }, http: { ...intake.stats.http } },
      // `live/hooked/cliOnly`: ile żywych sesji zna usługa i ile z nich mówi hookami.
      sessions: { count: state ? Object.keys(state.sessions).length : 0, rev: state?.rev ?? 0, ...sessionSources(state) },
      mode: ctx.options.mode ?? "embedded",
      // Liczby rutyn (R28, W12): licznik na ikonie paska menu i wiersz „Stan” — te same co znacznik w /api/agents.
      routines: routineHealthView(routineRoutes(hooks, ctx)),
      ...(hooks.storesHealth ? { stores: safeStoresHealth(hooks) } : {}),
      // Prace Glauki w toku, które przerwie zatrzymanie usługi (pytanie przy Quit w aplikacji).
      ...(hooks.commander ? { working: safeActiveWork(hooks) } : {}),
      ...(hooks.inputInfo ? { input: safeInputInfo(hooks)?.stats ?? null } : {}),
      ...(ctx.options.health ? await healthExtras(req, url, ctx.options.health) : {}) });
    return;
  }
  if (req.method === "GET" && url.pathname.startsWith("/api/input/")) {
    // Bez efektów ubocznych: bez lease, bez osascript, bez odświeżania ProcTable.
    let id: string;
    try { id = decodeURIComponent(url.pathname.slice("/api/input/".length)); }
    catch { return sendJson(res, 400, { ok: false, error: "bad id" }); }
    if (!INPUT_ID_RE.test(id) && !UUID_RE.test(id)) return sendJson(res, 400, { ok: false, error: "bad id" });
    if (!hooks.inputStatus) return sendJson(res, 501, { ok: false, error: "input unavailable" });
    const status = hooks.inputStatus(id);
    if (!status) return sendJson(res, 404, { ok: false, error: "unknown target" });
    return sendJson(res, 200, status);
  }
  if (req.method === "GET" && url.pathname === "/api/settings") {
    // Bez efektów ubocznych (nie dotyka lease): ustawienia tablicy i nadzorcy dla UI hosta.
    sendJson(res, 200, { ok: true, master: hooks.master(), settings: hooks.settings?.() ?? DOCK_SETTINGS_DEFAULTS,
      // WP-GLAUKA-ROZMOWA §5.6: sekcja `glauka` settings.json (obok `settings`, bo `settings.glauka` to dawny włącznik komentarzy).
      ...(hooks.glaukaJournal ? { glauka: safeGlaukaSettings(hooks) } : {}) });
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/config") {
    // Jak POST: nagłówek (strona z innego źródła go nie wyśle bez preflightu), potem peer guard
    // fail-closed (K0-14) — agent nie czyta imienia ani zgód. Bez efektów ubocznych (lease, lsof
    // tylko dla tego żądania).
    if (req.headers["x-mc-dock"] !== "1") { send(res, 403, "text/plain; charset=utf-8", "Forbidden"); return; }
    if (!hooks.getConfig) return sendJson(res, 501, { ok: false, error: "config unavailable" });
    const check = await ctx.guard.check("/api/config", req, null);
    if (req.socket.destroyed) return;
    if (!check.allow) return sendJson(res, 403, { ok: false, error: check.error });
    return sendJson(res, 200, await hooks.getConfig());
  }
  if (req.method === "GET" && url.pathname === "/api/sessions") {
    // Bez efektów ubocznych (nie dotyka lease). Rekord sesji nie niesie treści — idzie cały.
    const state = hooks.sessions?.state;
    sendJson(res, 200, { rev: state?.rev ?? 0, sessions: state ? Object.values(state.sessions) : [] });
    return;
  }
  if (req.method === "POST" && url.pathname === ASK_TYPED_ROUTE) {
    // Etap 4: `PreSkillShellCommand` from Claude Code (http hook). Answers `{}` to every request: it never blocks a
    // command, it only records the service's consent for one `/ask` the person typed (`TypedAsks.grant`).
    if (origin !== undefined || req.headers["x-mc-dock"] !== "1" || req.headers["x-mc-ask"] !== "1"
      || !/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) {
      send(res, 403, "text/plain; charset=utf-8", "Forbidden");
      return;
    }
    const body = await readHookBody(req, 64 * 1024);
    const typed = ctx.agent.typed;
    let o: Record<string, unknown> | null = null;
    try { o = body === null ? null : JSON.parse(body) as Record<string, unknown>; } catch { o = null; }
    if (typed && o && typeof o === "object" && o.hook_event_name === "PreSkillShellCommand" && typeof o.session_id === "string" && o.command_name === "ask") {
      const sid = o.session_id;
      const peer = await ctx.agent.identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown", reason: "lsof-error" }));
      const own = await promptFromSessionHook(peer, sid, ctx.agent);
      const vouched = own && !ctx.agent.turns.isForeign(sid) && ctx.agent.inputBusy?.(sid) !== true;
      const input = o.tool_input && typeof o.tool_input === "object" ? o.tool_input as Record<string, unknown> : {};
      const why = typed.grant({ sid, promptId: typeof o.prompt_id === "string" ? o.prompt_id : null, toolName: o.tool_name, command: input.command,
        invokedBy: o.invoked_by, commandName: o.command_name, commandSource: o.command_source }, vouched);
      ctx.agent.log?.("agent.ask.typed", { consent: why === null, why: why ?? "granted" });
    }
    sendJson(res, 200, {});
    return;
  }
  if (req.method === "POST" && HOOK_ROUTES.has(url.pathname)) {
    // Hooki agentów: tylko klient lokalny (bez Origin), nagłówek X-MC-Dock i JSON jak każdy POST.
    if (origin !== undefined || req.headers["x-mc-dock"] !== "1"
      || !/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) {
      intake.reject();
      send(res, 403, "text/plain; charset=utf-8", "Forbidden");
      return;
    }
    // Znacznik z początku żądania: duże ciało nie może zmienić kolejności zdarzeń.
    const receivedAt = Date.now();
    const body = await readHookBody(req, HOOK_MAX_BODY);
    // Za duże ciało: 413 bez treści — dla Claude'a to fail-open.
    if (body === null) { intake.reject(); send(res, 413, "text/plain; charset=utf-8", ""); return; }
    const terminal = terminalFromHeaders(req.headers);
    if (url.pathname !== "/hook/decide") {
      // UserPromptSubmit sesji ze znacznikiem obcej tury: zanim klient dostanie odpowiedź (lsof widzi go tylko póki
      // czeka), usługa sprawdza, czy zdarzenie przyszło od procesu hooka tej sesji i poza wywołaniem narzędzia. Tylko
      // wtedy prompt zdejmie znacznik; samo zdarzenie i tak trafia do stanu sesji jak dotąd.
      // Poręczenie idzie razem z tym zdarzeniem do hook-intake (nie przez chwilę zdarzenia).
      const sid = url.pathname === "/hook/observe" ? markedPromptSid(body, ctx.agent.turns) : null;
      let vouchSid: string | null = null;
      // Etap 4: a prompt that starts with `/ask` is kept (with whether the service vouches for it) for the skill's
      // command; any other prompt of the session drops what was kept.
      const typed = url.pathname === "/hook/observe" && ctx.agent.typed ? promptOf(body) : null;
      const isAsk = !!typed && TypedAsks.args(typed.prompt) !== null;
      let peer: PeerInfo | null = null;
      if (sid || isAsk) peer = await ctx.agent.identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown", reason: "lsof-error" }));
      const fromHook = peer && (sid || isAsk) ? await promptFromSessionHook(peer, (sid ?? typed!.sid), ctx.agent) : false;
      if (sid && fromHook) vouchSid = sid;
      if (typed) {
        let ok = false;
        if (isAsk) {
          const own = typed.sid === (sid ?? typed.sid) ? fromHook : peer ? await promptFromSessionHook(peer, typed.sid, ctx.agent) : false;
          ok = own && !ctx.agent.turns.promptFromOutside(typed.sid, receivedAt) && ctx.agent.inputBusy?.(typed.sid) !== true;
        }
        try { ctx.agent.typed!.noteSubmit(typed.sid, typed.promptId, typed.prompt, ok); } catch { /* /ask is an extra */ }
      }
      // Odpowiedź przed jakąkolwiek pracą: zawieszony listener kosztowałby agenta pełny timeout.
      sendJson(res, 200, {});
      try { intake.observe(body, terminal, url.pathname === "/hook/observe-lite", receivedAt, vouchSid); }
      catch { /* stan jest pomocniczy — błąd reduktora nie dotyka agenta */ }
      return;
    }
    let o: unknown;
    try { o = JSON.parse(body); } catch { intake.reject(); throw new BridgeError(400, "invalid JSON"); }
    return decideRoute(res, o, terminal, ctx);
  }
  if (req.method === "POST" && url.pathname.startsWith("/api/")) {
    // CSRF guard: a cross-origin page cannot send this header without a
    // preflight, and the server never answers preflights.
    if (req.headers["x-mc-dock"] !== "1" || !/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) {
      send(res, 403, "text/plain; charset=utf-8", "Forbidden");
      return;
    }
    // Peer guard: lsof póki połączenie trwa — startuje równolegle z czytaniem ciała.
    const guarded = GUARDED_ROUTES.has(url.pathname) ? url.pathname as GuardedRoute : null;
    const peerP = guarded ? ctx.guard.identify(req) : null;
    peerP?.catch(() => undefined);
    const body = await readBody(req, url.pathname === "/api/commander/transcribe" ? COMMANDER_AUDIO_BODY_LIMIT : MAX_BODY);
    let o: any;
    try { o = JSON.parse(body); } catch { throw new BridgeError(400, "invalid JSON"); }
    if (!o || typeof o !== "object" || Array.isArray(o)) throw new BridgeError(400, "invalid request");
    let peer: PeerInfo | null = null;
    /** Werdykt guardu; false = odpowiedź 403 już poszła albo klient się rozłączył (nic nie wykonujemy). */
    const guard = async (route: GuardedRoute, caller: InputCaller | null): Promise<boolean> => {
      const check = await ctx.guard.check(route, req, o, peerP ?? undefined);
      peer = check.peer;
      if (req.socket.destroyed) return false;
      if (check.allow) return true;
      if (caller) { try { hooks.auditInputRefusal?.(caller, check.peer, check.error); } catch {} }
      sendJson(res, 403, { ok: false, error: check.error });
      return false;
    };
    if (["/api/commander/plan", "/api/commander/send", "/api/commander/transcribe"].includes(url.pathname)) {
      const commander = hooks.commander?.();
      if (!commander) throw new CommanderError(503, "The assistant is not available in this session.");
      if (url.pathname.endsWith("/transcribe")) {
        const controller = new AbortController();
        const cancel = () => { if (!res.writableEnded) controller.abort(); };
        res.once("close", cancel);
        if (res.destroyed) controller.abort();
        try { return sendJson(res, 200, { ok: true, text: await commander.transcribe(o, controller.signal) }); }
        finally { res.off("close", cancel); }
      }
      if (url.pathname.endsWith("/plan")) {
        // Glauka niesie skrót dnia z promptami wszystkich sesji (§5.4): agent nie czyta go przez curl.
        if (o.persona === "glauka" && !(await guard("/api/commander/plan", null))) return;
        // „+” we wcięciu (`spawnFor`): prompt nowego agenta niesie streszczenie pracy innych sesji — ta sama straż co plan
        // z akcjami (agent-klient z innej sesji = 403), zanim zapytamy model.
        if (o.spawnFor !== undefined && !(await guard("/api/commander/plan", "commander"))) return;
        // Glauka widzi pytania agentów (decyzje mostka) tak jak widget. Klient, który rozłączył się przed odpowiedzią,
        // przerywa wywołanie modelu (wynik nie trafi do wątku, którego nikt nie zobaczy).
        const left = new AbortController();
        const gone = () => { if (!res.writableEnded) left.abort(); };
        res.once("close", gone);
        if (res.destroyed) left.abort();
        let plan: Awaited<ReturnType<typeof commander.plan>>;
        // Pliki z wiadomości Glauka czyta tylko dla pewnego człowieka na tym Macu (guard wyżej ustalił klienta).
        const human = o.persona === "glauka" && (peer as PeerInfo | null)?.kind === "human" && !(peer as PeerInfo | null)?.remote;
        try { plan = await commander.plan(o, { decorate: (rows) => bridge.decorate(rows), signal: left.signal, human }); }
        finally { res.off("close", gone); }
        const actions: CommanderAction[] = Array.isArray((plan as { actions?: unknown })?.actions) ? (plan as { actions: CommanderAction[] }).actions : [];
        if (!actions.length) return sendJson(res, 200, { ok: true, plan });
        // Akcje (K0-58) wykonujemy od razu — więc plan z akcjami jest trasą strzeżoną (agent-caller = 403).
        if (!hooks.commanderActions) return sendJson(res, 200, { ok: true, plan, undo: null,
          actionResults: actions.map((a) => ({ kind: a.kind, id: a.kind === "watch" ? a.id : a.ids.join(","), ok: false, error: "unavailable" })) });
        if (!(await guard("/api/commander/plan", "commander"))) return;
        const out = await hooks.commanderActions(actions, peer);
        return sendJson(res, 200, { ok: true, plan, undo: out.undo, actionResults: out.results, ...(out.watched ? { watched: out.watched } : {}) });
      }
      if (!(await guard("/api/commander/send", "commander"))) return;
      return sendJson(res, 200, await commander.send(o, { peer }));
    }
    if (url.pathname === "/api/glauka/did") {
      // WP-GLAUKA-ROZMOWA §5.3: klient wykonał akcję z rozmowy → wpis `glauka` w dzienniku i notka w wątku.
      const commander = hooks.commander?.();
      if (!commander || !hooks.commander?.()?.capabilities().glauka) return sendJson(res, 501, { ok: false, error: "glauka-unavailable" });
      if (!(await guard("/api/glauka/did", null))) return;
      // Odbiór 2 #13: jak reszta tras Glauki (Z5) — tylko pewny człowiek; nieustalony klient przy lsof-error/timeout = 403.
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      return sendJson(res, 200, commander.did(o));
    }
    if (url.pathname === "/api/glauka/advisors" || url.pathname === "/api/glauka/advisors/context" || url.pathname === "/api/glauka/advisor/ask") {
      // Agent Gallery 1B (kontrakt §2): doradcy, kontekst, opinia — logika w glauka-routes.ts (przez Commander); tylko pewny człowiek.
      const commander = hooks.commander?.();
      if (!commander?.glaukaFiles()) return sendJson(res, 501, { ok: false, error: "glauka-gallery-unavailable" });
      if (!(await guard(url.pathname as GuardedRoute, null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const r = await commander.glaukaGallery(url.pathname, o);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/glauka/prompts" || url.pathname === "/api/glauka/recent" || url.pathname === "/api/glauka/vault" || url.pathname === "/api/glauka/work") {
      // Agent Gallery 2B (kontrakt §3–§4): zbiór promptów, Recent, vault — logika w glauka-routes.ts (przez Commander); tylko pewny człowiek.
      const commander = hooks.commander?.();
      if (!commander?.glaukaFiles()) return sendJson(res, 501, { ok: false, error: "glauka-prompts-unavailable" });
      if (!(await guard(url.pathname as GuardedRoute, null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const r = await commander.glaukaPrompts(url.pathname, o);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/glauka/models") {
      // Model i wysiłek Glauki: zmiana podnosi koszt na koncie człowieka, więc tylko pewny człowiek (odczyt też).
      if (!hooks.glaukaModels) return sendJson(res, 501, { ok: false, error: "models-unavailable" });
      if (!(await guard("/api/glauka/models", null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const r = await hooks.glaukaModels(o);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/glauka/read") {
      // Zgoda na odczyt pliku spoza projektów i notatek (karta „Read …?”): tylko pewny człowiek na tym Macu.
      const commander = hooks.commander?.();
      if (!commander?.glaukaFiles()) return sendJson(res, 501, { ok: false, error: "glauka-read-unavailable" });
      if (!(await guard("/api/glauka/read", null))) return;
      const p = peer as PeerInfo | null;
      if (p?.kind !== "human" || p.remote) return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const left = new AbortController();
      const gone = () => { if (!res.writableEnded) left.abort(); };
      res.once("close", gone);
      try {
        const r = await commander.glaukaRead(o, { decorate: (rows) => bridge.decorate(rows), signal: left.signal });
        return sendJson(res, r.status, r.body);
      } finally { res.off("close", gone); }
    }
    if (url.pathname === "/api/glauka/card") {
      // Karta agenta: co Glauka wie o sesji (streszczenie transkryptu, maska przed zapisem); tylko pewny człowiek.
      if (!hooks.agentCard) return sendJson(res, 501, { ok: false, error: "cards-unavailable" });
      if (!(await guard("/api/glauka/card", null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const op = o.op === undefined ? "get" : o.op;
      if ((op !== "get" && op !== "refresh") || typeof o.id !== "string" || o.id.length > 200) return sendJson(res, 400, { ok: false, error: "bad-request" });
      const r = await hooks.agentCard(o.id, op);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/onboarding") {
      // Onboarding 2 (plan §1): krok Learn okna Set Up — logika w onboarding-learn.ts (przez Commander); tylko pewny człowiek.
      const commander = hooks.commander?.();
      if (!commander?.onboardingAvailable?.()) return sendJson(res, 501, { ok: false, error: "onboarding-unavailable" });
      if (!(await guard("/api/onboarding", null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" });
      const r = await commander.onboardingRoute(o);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/glauka/prompt" || url.pathname === "/api/glauka/sent" || url.pathname.startsWith("/api/glauka/draft")) {
      // GLAUKA-AUTOPILOT §13: prompt w plikach, szkic, wysyłka i dziennik wysłanych — cała logika w glauka-routes.ts (przez Commander).
      const commander = hooks.commander?.();
      if (!commander?.glaukaFiles()) return sendJson(res, 501, { ok: false, error: url.pathname === "/api/glauka/prompt" ? "glauka-prompt-unavailable" : "glauka-draft-unavailable" });
      if (!GUARDED_ROUTES.has(url.pathname)) return sendJson(res, 404, { ok: false, error: "not-found" });
      if (!(await guard(url.pathname as GuardedRoute, null))) return;
      if ((peer as PeerInfo | null)?.kind !== "human") return sendJson(res, 403, { ok: false, error: "peer-unknown" }); // Z5: tylko pewny człowiek
      const r = url.pathname === "/api/glauka/prompt" ? await commander.glaukaPrompt(o) : await commander.glaukaRoute(url.pathname, o);
      return sendJson(res, r.status, r.body);
    }
    if (url.pathname === "/api/hooks/request") {
      // Only the local command client may register a hook. UI decisions use
      // the separate respond endpoint and carry an unguessable request id.
      // Stara trasa (klient v1) — ta sama logika co /hook/decide.
      if (origin !== undefined) throw new BridgeError(403, "hook endpoint is not a browser endpoint");
      return decideRoute(res, o, terminalFromHeaders(req.headers), ctx);
    }
    if (url.pathname === "/api/viewer") {
      if (typeof o.viewerId !== "string" || !VIEWER_ID_RE.test(o.viewerId)) throw new BridgeError(400, "invalid viewerId");
      if (typeof o.ready !== "boolean") throw new BridgeError(400, "invalid ready");
      viewer.lease(o.viewerId, o.ready);
      return sendJson(res, 200, { ok: true, leaseMs: ctx.leaseMs });
    }
    if (url.pathname === "/api/terminal/send") {
      const tid = typeof o.id === "string" && (ID_RE.test(o.id) || UUID_RE.test(o.id)) ? o.id as string : null;
      const mode = o.mode === undefined ? "line" : o.mode;
      if (!tid) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (typeof o.text !== "string" || !o.text || o.text.length > 8000) return sendJson(res, 400, { ok: false, error: "bad text" });
      if (mode !== "line" && mode !== "commander") return sendJson(res, 400, { ok: false, error: "bad mode" });
      if (o.rev !== undefined && (typeof o.rev !== "string" || !/^[0-9-]{1,64}$/.test(o.rev))) return sendJson(res, 400, { ok: false, error: "bad rev" });
      if (!hooks.terminalSend) return sendJson(res, 501, { ok: false, error: "terminal send unavailable" });
      if (!(await guard("/api/terminal/send", "api"))) return;
      const r = await hooks.terminalSend({ id: tid, text: o.text, mode, ...(o.rev !== undefined ? { rev: o.rev } : {}) }, peer);
      if (r.outcome === "refused" && r.reason === "unknown-target") return sendJson(res, 404, { ok: false, outcome: r.outcome, reason: r.reason, requestId: r.requestId });
      return sendJson(res, 200, { ok: r.outcome === "sent", ...r });
    }
    const id = typeof o?.id === "string" && ID_RE.test(o.id) ? (o.id as string) : null;
    if (url.pathname === "/api/respond") {
      if (!id) throw new BridgeError(400, "bad id");
      // Ta sama reguła zgody Codexa co na /api/permission (hak zniknął, polecenie nie w całości).
      const codexRefusal = typeof o.requestId === "string"
        ? codexPermissionRefusal(bridge, bridge.decorate(hooks.listAgents()).find((a) => a.id === id), o.requestId, o.action === "allow")
        : null;
      if (codexRefusal) return sendJson(res, codexRefusal.status, { ok: false, error: codexRefusal.error });
      // Tylko człowiek (peer guard), ale bez wymogu aktywnego widza: kliknięcie po powrocie działa.
      if (!(await guard("/api/respond", null))) return;
      return sendJson(res, 200, bridge.respond(o, hooks.listAgents()));
    }
    if (url.pathname === "/api/retry") {
      if (!Array.isArray(o.ids) || o.ids.length < 1 || o.ids.length > 64
        || o.ids.some((v: unknown) => typeof v !== "string" || !ID_RE.test(v))) throw new BridgeError(400, "bad ids");
      if (!hooks.retryAgents) throw new BridgeError(501, "retry unavailable");
      if (!(await guard("/api/retry", "retry"))) return;
      const ids = [...new Set<string>(o.ids)];
      const agents = bridge.decorate(hooks.listAgents());
      const ready: string[] = [];
      const results: { id: string; ok: boolean; error?: string }[] = [];
      for (const id of ids) {
        const row = agents.find((a) => a.id === id);
        if (!row) results.push({ id, ok: false, error: "agent unavailable" });
        else if (row.request || (row.sessionId && bridge.hasPending(row.sessionId))) results.push({ id, ok: false, error: "pending decision" });
        else if (!row.canRetry) results.push({ id, ok: false, error: "retry unavailable" });
        else ready.push(id);
      }
      if (ready.length) results.push(...(await hooks.retryAgents(ready, peer)).results);
      return sendJson(res, 200, { ok: results.length > 0 && results.every((r) => r.ok), results });
    }
    if (url.pathname === "/api/focus") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      // Peer guard leniwie: lsof tylko wtedy, gdy fokus ma otworzyć nowe okno Terminala.
      const mayOpen = async (): Promise<boolean> => {
        const check = await ctx.guard.check("/api/focus", req, o);
        peer = check.peer;
        return check.allow && !req.socket.destroyed;
      };
      let app: string | null = null;
      let reason: string | null = null;
      const result = await hooks.focusAgent(id, { mayOpen, open: o?.open !== false, resume: o?.resume === true,
        onApp: (a) => { app = a; }, onReason: (r) => { reason = r; } });
      return sendJson(res, result === "gone" ? 404 : 200, { ok: result !== "gone", result, ...(app ? { app } : {}), ...(reason ? { reason } : {}) });
    }
    if (url.pathname === "/api/nudge") {
      if (!id || (o.action !== "cancel" && o.action !== "now")) return sendJson(res, 400, { ok: false, error: "bad request" });
      const row = bridge.decorate(hooks.listAgents()).find((a) => a.id === id);
      if (o.action === "now" && row?.request) throw new BridgeError(409, "pending decision");
      // „now" wpisuje tekst nadzorcy z Enterem — tylko człowiek; „cancel" bez guardu.
      if (o.action === "now" && !(await guard("/api/nudge", "nudge"))) return;
      return sendJson(res, 200, { ok: await hooks.nudgeAction(id, o.action, o.action === "now" ? peer : null) });
    }
    if (url.pathname === "/api/master") {
      const patch: Partial<DockMasterSettings> = {};
      if (typeof o?.judge === "boolean") patch.judge = o.judge;
      if (typeof o?.nudges === "boolean") patch.nudges = o.nudges;
      // Włączenie nudge = zgoda na automatyczne wpisywanie odpowiedzi nadzorcy — tylko człowiek.
      if (patch.nudges === true && !(await guard("/api/master", null))) return;
      sendJson(res, 200, { ok: true, master: await hooks.setMaster(patch) });
      return;
    }
    if (url.pathname === "/api/archive") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (!hooks.archiveAgent) throw new BridgeError(501, "archive unavailable");
      if (!(await guard("/api/archive", null))) return;
      // An open decision is never hidden: the hook is waiting on it.
      const row = bridge.decorate(hooks.listAgents()).find((a) => a.id === id);
      if (row?.request) throw new BridgeError(409, "pending decision");
      const ok = await hooks.archiveAgent(id);
      return sendJson(res, ok ? 200 : 404, { ok });
    }
    if (url.pathname === "/api/unarchive") {
      // {id} brings one row back (the toast's Undo); {} brings every archived row back (Settings > Archived > Show).
      if (o?.id !== undefined && !id) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (!hooks.unarchiveAgents) throw new BridgeError(501, "archive unavailable");
      if (!(await guard("/api/unarchive", null))) return;
      return sendJson(res, 200, { ok: true, restored: await hooks.unarchiveAgents(id ?? undefined) });
    }
    if (url.pathname === "/api/preview") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      const row = bridge.decorate(hooks.listAgents()).find((a) => a.id === id);
      if (!row) return sendJson(res, 404, { ok: false, error: "agent unavailable" });
      return sendJson(res, 200, { ok: true, feed: Array.isArray(row.feed) ? row.feed : [], truncated: row.activityTruncated === true });
    }
    if (url.pathname === "/api/resume") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (!hooks.resumeAgent) throw new BridgeError(501, "resume unavailable");
      // Nowe okno z `claude -r` (Terminal.app albo host): odmowa tylko dla rozpoznanego agenta.
      if (!(await guard("/api/resume", null))) return;
      let result: DockResumeResult;
      try { result = await hooks.resumeAgent(id); }
      catch (error) {
        // Our own failure text (no tool input or transcript content reaches it).
        return sendJson(res, 500, { ok: false, error: error instanceof Error && error.message ? error.message.slice(0, 200) : "resume failed" });
      }
      if (result.ok) return sendJson(res, 200, { ok: true, ...(result.terminal !== undefined ? { terminal: result.terminal } : {}), ...(result.id ? { id: result.id } : {}) });
      return sendJson(res, result.status, { ok: false, error: result.error });
    }
    if (url.pathname === "/api/close") {
      if (!Array.isArray(o.ids) || o.ids.length < 1 || o.ids.length > CLOSE_MAX_IDS
        || o.ids.some((v: unknown) => typeof v !== "string" || !ID_RE.test(v))) return sendJson(res, 400, { ok: false, error: "bad ids" });
      if (o.confirm !== undefined && typeof o.confirm !== "boolean") return sendJson(res, 400, { ok: false, error: "bad confirm" });
      if (!hooks.closeAgents) return sendJson(res, 501, { ok: false, error: "close unavailable" });
      if (!(await guard("/api/close", null))) return;
      try {
        const c = await hooks.closeAgents([...new Set<string>(o.ids)], o.confirm === true, peer);
        return sendJson(res, 200, { ok: true, closeId: c.closeId, ids: c.ids, at: c.at });
      } catch (e) {
        if (e instanceof FocusError) return sendJson(res, e.status, { ok: false, ...e.body });
        throw e;
      }
    }
    if (url.pathname === "/api/close/undo") {
      if (typeof o.closeId !== "string" || !CLOSE_ID_RE.test(o.closeId)) return sendJson(res, 400, { ok: false, error: "bad closeId" });
      if (!hooks.undoClose) return sendJson(res, 501, { ok: false, error: "close unavailable" });
      if (!(await guard("/api/close/undo", null))) return;
      return hooks.undoClose(o.closeId) ? sendJson(res, 200, { ok: true, undone: true }) : sendJson(res, 410, { ok: false, error: "too-late" });
    }
    if (url.pathname === "/api/watch") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (typeof o.on !== "boolean") return sendJson(res, 400, { ok: false, error: "bad on" });
      if (!hooks.watchAgent) return sendJson(res, 501, { ok: false, error: "watch unavailable" });
      if (!(await guard("/api/watch", null))) return;
      try { return sendJson(res, 200, { ok: true, watched: await hooks.watchAgent(id, o.on) }); }
      catch (e) {
        if (e instanceof FocusError) return sendJson(res, e.status, { ok: false, ...e.body });
        throw e;
      }
    }
    if (url.pathname === "/api/agents/mute") {
      // „Hide” przy wcięciu: bez dźwięku alarmu i bez banera tej sesji. Tylko proces aplikacji; nic nie idzie do agenta,
      // prośba o zgodę i pytanie czekają dalej.
      const mutes = hooks.r3?.mutes;
      if (!mutes) return sendJson(res, 501, { ok: false, error: "mute unavailable" });
      const sid = o.sessionId;
      if (typeof sid !== "string" || !MUTE_SID_RE.test(sid)) return sendJson(res, 400, { ok: false, error: "bad sessionId" });
      if (typeof o.on !== "boolean") return sendJson(res, 400, { ok: false, error: "bad on" });
      if (!(await guard("/api/agents/mute", null))) return;
      if (o.on && !hooks.listAgents().some((a) => a.sessionId === sid && !a.closed)) return sendJson(res, 404, { ok: false, error: "unknown" });
      if (!mutes.set(sid, o.on)) return sendJson(res, 409, { ok: false, error: "limit" });
      return sendJson(res, 200, { ok: true, sessionId: sid, muted: o.on });
    }
    if (url.pathname === "/api/alarm/ack") {
      if (!id) return sendJson(res, 400, { ok: false, error: "bad id" });
      if (!hooks.ackAlarm) return sendJson(res, 501, { ok: false, error: "alarm unavailable" });
      if (!(await guard("/api/alarm/ack", null))) return;
      hooks.ackAlarm(id);
      return sendJson(res, 200, { ok: true });
    }
    if (WIDGET_ROUTE_SET.has(url.pathname)) {
      return widgetRoute(url.pathname, o, id, (status, body) => sendJson(res, status, body), hooks, ctx, guard, () => peer);
    }
    if (R3_C1_ROUTE_SET.has(url.pathname)) {
      return r3C1Route(url.pathname, o, hooks, (status, body) => sendJson(res, status, body), (route) => guard(route, null), () => peer);
    }
    if (FOLLOW_ROUTE_SET.has(url.pathname)) {
      return followRoute(url.pathname, o, hooks, (status, body) => sendJson(res, status, body), (route) => guard(route, null), () => peer);
    }
    if (TIDY_ROUTE_SET.has(url.pathname)) {
      return tidyRoute(url.pathname, o, hooks, (status, body) => sendJson(res, status, body), (route) => guard(route, null), () => peer);
    }
    if (PROJECT_ROUTE_SET.has(url.pathname)) {
      return projectRoute(url.pathname as ProjectGuardedRoute, o, res, hooks, guard, () => peer);
    }
    if (url.pathname.startsWith("/api/routines/")) {
      const op = url.pathname.slice("/api/routines/".length);
      if (!ROUTINE_OP_SET.has(op)) { send(res, 404, "text/plain; charset=utf-8", "Not found"); return; }
      return routineRoute(op as DockRoutineOp, o, res, hooks, ctx, guard);
    }
    if (url.pathname === "/api/config") {
      if (!hooks.setConfig) return sendJson(res, 501, { ok: false, error: "config unavailable" });
      // bins/nodePath/tasks i nieznane klucze → 400 (sekcja CLI, K0-13a); komunikat = klucz i reguła,
      // nigdy wartość (imię nie trafia do odpowiedzi błędu ani logu).
      let patch: ProfilePatch;
      try { patch = parseProfilePatch(o); }
      catch (e) {
        if (!(e instanceof SettingsValidationError)) throw e;
        return sendJson(res, 400, { ok: false, error: e.code === "cli-only" ? CONFIG_CLI_ONLY : e.message, key: e.key, code: e.code });
      }
      if (!(await guard("/api/config", null))) return;
      try { return sendJson(res, 200, await hooks.setConfig(patch, peer)); }
      catch (e) {
        if (e instanceof SettingsValidationError) return sendJson(res, 400, { ok: false, error: e.message, key: e.key, code: e.code });
        throw e;
      }
    }
    if (url.pathname === "/api/settings") {
      // Agent zmienia aplikację wyłącznie poleceniem `modularos` (wykonawcą jest aplikacja): wołający z agentem w łańcuchu
      // dostaje 403 przy każdym kluczu. Nieustalony wołający jak dotąd (odmowa tylko przy włączeniu kanału Terminal.app
      // i wyłączeniu dziennika Glauki).
      if (peerP) {
        const who = await peerP.catch((): PeerInfo => ({ pid: null, kind: "unknown", reason: "lsof-error" }));
        if (req.socket.destroyed) return;
        if (who.kind === "agent") { sendJson(res, 403, { ok: false, error: "agent-caller" }); return; }
      }
      // WP-GLAUKA-ROZMOWA §5.6: `glauka` jako obiekt = sekcja dziennika ({journal}); boolean = dawny włącznik komentarzy (bez zmian).
      if (isGlaukaSection(o.glauka)) {
        if (!hooks.glaukaJournal) return sendJson(res, 501, { ok: false, error: "glauka-unavailable" });
        const g = parseGlaukaSection(o.glauka);
        // Wyłączenie dziennika tylko przez człowieka — agent nie schowa swojej pracy przed właścicielem.
        if (g.journal === false && !(await guard("/api/settings", null))) return;
        const rest: Record<string, unknown> = { ...o };
        delete rest.glauka;
        // Reszta ciała walidowana przed zapisem sekcji: zły klucz = 400 i nic nie zapisane.
        const patch2 = Object.keys(rest).length ? (() => { if (!hooks.setSettings) throw new BridgeError(501, "settings unavailable"); return parseDockSettingsPatch(rest); })() : null;
        if (patch2?.terminalAppSend === true && !(await guard("/api/settings", null))) return;
        const glauka = await hooks.glaukaJournal.setSettings(g);
        if (!patch2 || !hooks.setSettings) return sendJson(res, 200, { ok: true, glauka });
        return sendJson(res, 200, { ok: true, settings: await hooks.setSettings(withBannersDecision(patch2, hooks.settings?.())), glauka });
      }
      if (!hooks.setSettings) throw new BridgeError(501, "settings unavailable");
      const patch = parseDockSettingsPatch(o);
      // Włączenie kanału Terminal.app tylko przez człowieka — inaczej agent sam otworzyłby sobie kanał.
      if (patch.terminalAppSend === true && !(await guard("/api/settings", null))) return;
      return sendJson(res, 200, { ok: true, settings: await hooks.setSettings(withBannersDecision(patch, hooks.settings?.())) });
    }
    send(res, 404, "text/plain; charset=utf-8", "Not found");
    return;
  }
  send(res, 404, "text/plain; charset=utf-8", "Not found");
}

// ── Runda nocna: projekty, spawn, interrupt (WP-NOC K.3–K.5) ────────────────────────────────────────

const PROJECT_ROUTE_SET: ReadonlySet<string> = new Set<string>(PROJECT_GUARDED_ROUTES);

function safeSpawnCaps(hooks: DockServerHooks): SpawnCaps | null {
  try { return hooks.spawnCaps?.() ?? null; } catch { return null; }
}

/** `projects` i `spawn` w GET /api/agents — tylko przy hakach (stary demon: brak kluczy). */
function projectFields(hooks: DockServerHooks): { projects?: ProjectRow[]; spawn?: SpawnCaps | null } {
  const out: { projects?: ProjectRow[]; spawn?: SpawnCaps | null } = {};
  if (hooks.projectList) { try { out.projects = hooks.projectList(); } catch { out.projects = []; } }
  if (hooks.spawnCaps) out.spawn = safeSpawnCaps(hooks);
  return out;
}

/** POST tras projektów (K.4, K.5): 501 bez haka → walidacja wejścia (spawn: 400 bad-request/needs-confirm;
 *  interrupt i assign: 400 bad-id) → peer guard fail-closed (403) → operacja; ProjectError → status i ciało. */
async function projectRoute(route: ProjectGuardedRoute, o: Record<string, unknown>, res: ServerResponse, hooks: DockServerHooks,
  guard: (route: GuardedRoute, caller: InputCaller | null) => Promise<boolean>, peer: () => PeerInfo | null): Promise<void> {
  const unavailable = (error: string) => sendJson(res, 501, { ok: false, error });
  try {
    switch (route) {
      case "/api/spawn": {
        if (!hooks.spawnAgent) return unavailable("spawn-unavailable");
        const p = parseSpawnRequest(o);
        if (!p.ok) return sendJson(res, p.status, { ok: false, ...p.body });
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, await hooks.spawnAgent(p.req, peer()));
      }
      case "/api/interrupt": {
        if (!hooks.interruptAgent) return unavailable("interrupt-unavailable");
        if (typeof o.id !== "string" || !ID_RE.test(o.id)) return sendJson(res, 400, { ok: false, error: "bad-id" });
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, await hooks.interruptAgent(o.id, peer()));
      }
      case "/api/projects/add": {
        if (!hooks.addProject) return unavailable("projects-unavailable");
        if (!(await guard(route, null))) return;
        const r = await hooks.addProject(o, peer());
        return sendJson(res, 200, { ok: true, existed: r.existed, project: r.project });
      }
      case "/api/projects/remove": {
        if (!hooks.removeProject) return unavailable("projects-unavailable");
        if (!(await guard(route, null))) return;
        await hooks.removeProject(o, peer());
        return sendJson(res, 200, { ok: true });
      }
      case "/api/projects/rename": {
        if (!hooks.renameProject) return unavailable("projects-unavailable");
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, { ok: true, project: await hooks.renameProject(o, peer()) });
      }
      case "/api/projects/group": {
        if (!hooks.groupProject) return unavailable("projects-unavailable");
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, { ok: true, project: await hooks.groupProject(o, peer()) });
      }
      case "/api/projects/group/update": {
        if (!hooks.updateGroupProject) return unavailable("projects-unavailable");
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, { ok: true, project: await hooks.updateGroupProject(o, peer()) });
      }
      case "/api/projects/assign": {
        if (!hooks.assignProject) return unavailable("projects-unavailable");
        if (typeof o.id !== "string" || !ID_RE.test(o.id)) return sendJson(res, 400, { ok: false, error: "bad-id" });
        if (!(await guard(route, null))) return;
        return sendJson(res, 200, { ok: true, project: await hooks.assignProject(o, peer()) });
      }
    }
  } catch (e) {
    if (e instanceof ProjectError) return sendJson(res, e.status, { ok: false, ...e.body });
    throw e;
  }
}

/** Liczba prac, które zatrzymanie usługi przerwie (pole `working` w /api/health); błąd haka = 0. */
function safeActiveWork(hooks: DockServerHooks): number {
  try { return hooks.commander?.()?.activeWork() ?? 0; } catch { return 0; }
}

/** Stan zapisu magazynów do /api/health; błąd haka = null (pole pomocnicze). */
function safeStoresHealth(hooks: DockServerHooks): Record<string, unknown> | null {
  try { return hooks.storesHealth?.() ?? null; } catch { return null; }
}

/** R3 C1: `focusMode`, `workflowEnds`, `away` w GET /api/agents; błąd haka = brak pola (pola są pomocnicze). */
function r3c1Fields(hooks: DockServerHooks, rows: DockAgent[], tabs: DockTab[] | null): { focusMode?: FocusModeView; workflowEnds?: WorkflowEnd[]; away?: AwayView } {
  const out: { focusMode?: FocusModeView; workflowEnds?: WorkflowEnd[]; away?: AwayView } = {};
  try { const f = hooks.focusModeView?.(rows, tabs); if (f) out.focusMode = f; } catch { /* brak pola */ }
  try { const w = hooks.workflowEnds?.(); if (w) out.workflowEnds = w; } catch { /* brak pola */ }
  try { const a = hooks.awayView?.(); if (a) out.away = a; } catch { /* brak pola */ }
  return out;
}

/** WP-FOLLOW-CUSTOMIZE: `follow` i flagi wierszy; błąd haka = brak pola (pola są pomocnicze). */
function followFieldsOf(hooks: DockServerHooks, rows: DockAgent[], tabs: DockTab[] | null, mine: MineView | null, filter: string | null) {
  try { return hooks.followFields?.(rows, tabs, mine, filter) ?? null; } catch { return null; }
}

/** Taby pluginu w GET /api/agents; błąd haka = brak pola (taby są pomocnicze). */
function tabFields(hooks: DockServerHooks, rows: DockAgent[]): DockTabsView | null {
  try { return hooks.tabList?.(rows) ?? null; } catch { return null; }
}

// ── Runda 2 widgetu: pin, answer, permission, focus-tab (D2–D6, D9) ─────────────────────────

const WIDGET_ROUTE_SET: ReadonlySet<string> = new Set(["/api/pin", "/api/answer", "/api/permission", "/api/focus-tab"]);
/** tabId z `tabs[].id` w GET /api/agents (`main` | `t_` + 8 [0-9a-z], opcjonalnie `@<widok>`). */
const TAB_ID_RE = /^(?:main|t_[0-9a-z]{8})(?:@\d{1,4})?$/;
const REQUEST_ID_RE = /^[A-Za-z0-9-]{8,160}$/;

/** `mine` w GET /api/agents — tylko przy haku (stary demon i tryb bez rundy 2: brak klucza). */
function mineFields(hooks: DockServerHooks, rows: DockAgent[]): MineView | null {
  if (!hooks.mineView) return null;
  try { return hooks.mineView(rows); } catch { return null; }
}

type WidgetGuard = (route: GuardedRoute, caller: InputCaller | null) => Promise<boolean>;
type WidgetReply = (status: number, body: Record<string, unknown>) => void;

/** Trasy widgetu (odpowiedź przez `reply`, jak r3C1Route / followRoute). Każda akcja trafia do wiersza z tej samej migawki co `agents[]`; nieaktualna akcja (inny
 *  `requestId`, agent już nie czeka) NIE jest wysyłana — 409 z jednym kodem („nothing was pressed”). */
async function widgetRoute(path: string, o: any, id: string | null, reply: WidgetReply,
  hooks: DockServerHooks, ctx: DockContext, guard: WidgetGuard, peer: () => PeerInfo | null, local = false): Promise<void> {
  const { bridge } = ctx;
  if (path === "/api/focus-tab") {
    const tabId = typeof o.tabId === "string" && TAB_ID_RE.test(o.tabId) ? o.tabId as string : null;
    if (!tabId) return reply(400, { ok: false, error: "bad tabId" });
    const rows = bridge.decorate(hooks.listAgents());
    const view = tabFields(hooks, rows);
    if (!view) return reply(404, { ok: false, error: "no-tabs" });
    const pick = pickTabRow(rows.filter((a) => view.rowTab.get(a.id) === tabId), Date.now());
    if (!pick) return reply(404, { ok: false, error: "unknown-tab" });
    let app: string | null = null;
    // Bez nowych okien (`open: false`, jak klik w widgecie): tylko istniejący terminal; plugin przełącza tab w switchTo.
    const result = await hooks.focusAgent(pick.id, { open: false, onApp: (a) => { app = a; } });
    return reply(result === "gone" ? 404 : 200, { ok: result !== "gone", result, id: pick.id, ...(app ? { app } : {}) });
  }
  if (!id) return reply(400, { ok: false, error: "bad id" });
  if (path === "/api/pin") {
    if ((o.pinned !== undefined && typeof o.pinned !== "boolean") || (o.bell !== undefined && typeof o.bell !== "boolean")
      || (o.pinned === undefined && o.bell === undefined)) return reply(400, { ok: false, error: "bad request" });
    if (!hooks.setPin) return reply(501, { ok: false, error: "pin unavailable" });
    if (!(await guard("/api/pin", null))) return;
    try {
      const r = await hooks.setPin(id, { ...(o.pinned !== undefined ? { pinned: o.pinned } : {}), ...(o.bell !== undefined ? { bell: o.bell } : {}) });
      return reply(200, { ok: true, ...r });
    } catch (e) {
      if (e instanceof PinError) return reply(e.status, { ok: false, error: e.code });
      throw e;
    }
  }
  if (o.requestId !== undefined && (typeof o.requestId !== "string" || !REQUEST_ID_RE.test(o.requestId))) {
    return reply(400, { ok: false, error: "bad requestId" });
  }
  const want: string | null = typeof o.requestId === "string" ? o.requestId : null;
  // Kontrakt (rejestracja widza): `viewerId` widgetu odnawia jego jawny lease jak POST /api/viewer {ready:true} — karta,
  // z której właśnie odpowiedziano, ma widza także dla następnego pytania tej samej tury. Odnowienie przed walidacją
  // stanu: nawet odrzucona (409) akcja dowodzi, że ktoś patrzy na kartę.
  if (o.viewerId !== undefined) {
    if (typeof o.viewerId !== "string" || !VIEWER_ID_RE.test(o.viewerId)) return reply(400, { ok: false, error: "bad viewerId" });
    ctx.viewer.lease(o.viewerId, true);
  }
  if (path === "/api/permission") {
    if (typeof o.allow !== "boolean") return reply(400, { ok: false, error: "bad allow" });
    const row = bridge.decorate(hooks.listAgents()).find((a) => a.id === id);
    if (!row) return reply(404, { ok: false, error: "unknown" });
    const r = row.request;
    if (r?.type === "plan") return reply(409, { ok: false, error: "plan-in-terminal" });
    const codexRefusal = codexPermissionRefusal(bridge, row, want ?? r?.id ?? null, o.allow);
    if (codexRefusal?.error === "gone") return reply(410, { ok: false, error: "gone" });
    if (!r || r.type !== "permission") return reply(409, { ok: false, error: want ? "changed" : "not-waiting" });
    if (want && want !== r.id) return reply(409, { ok: false, error: "changed" });
    if (codexRefusal) return reply(codexRefusal.status, { ok: false, error: codexRefusal.error });
    if (!(await guard("/api/permission", null))) return;
    bridge.respond({ id, requestId: r.id, action: o.allow ? "allow" : "deny" }, hooks.listAgents());
    return reply(200, { ok: true, via: "decision", allow: o.allow });
  }
  // /api/answer: dokładnie jedno z option | text | answers.
  const given = ["option", "text", "answers"].filter((k) => o[k] !== undefined);
  if (given.length !== 1) return reply(400, { ok: false, error: "bad request" });
  if (o.text !== undefined && (typeof o.text !== "string" || !o.text.trim() || o.text.length > 8000)) return reply(400, { ok: false, error: "bad text" });
  const row = bridge.decorate(hooks.listAgents()).find((a) => a.id === id);
  if (!row) return reply(404, { ok: false, error: "unknown" });
  const r = row.request;
  if (r?.type === "question") {
    if (want && want !== r.id) return reply(409, { ok: false, error: "changed" });
    const built = buildAnswers(r, o);
    if (!built.ok) return reply(built.error === "multi-part" ? 409 : 400, { ok: false, error: built.error });
    if (!(await guard("/api/answer", null))) return;
    bridge.respond({ id, requestId: r.id, action: "answer", answers: built.answers }, hooks.listAgents());
    try {
      const opts = r.questions?.[0]?.options ?? [];
      const label = typeof o.option === "number" && opts[o.option] ? String((opts[o.option] as { label?: string }).label ?? "") || null : null;
      const by = o.by === "widget" || o.by === "module" || o.by === "glauka" ? o.by : "owner";
      hooks.glaukaJournal?.onAnswer(row, label, by);
    } catch { /* dziennik jest dodatkiem */ }
    return reply(200, { ok: true, via: "decision" });
  }
  if (want) return reply(409, { ok: false, error: "changed" });
  if (r) return reply(409, { ok: false, error: r.type === "plan" ? "plan-in-terminal" : "not-a-question" });
  if (o.text === undefined) return reply(409, { ok: false, error: "not-waiting" });
  // WP-REMOTE (`local.widget`): wariant w procesie nigdy nie pisze do terminala — tekst bez pytania to „nie czeka”.
  if (local) return reply(409, { ok: false, error: "not-waiting" });
  // Bez oczekującego pytania tekst (dyktowanie) idzie do agenta jak POST /api/terminal/send: InputService, bramki
  // pustego promptu i szkicu, audyt bez treści.
  if (!hooks.terminalSend) return reply(501, { ok: false, error: "terminal send unavailable" });
  if (!(await guard("/api/terminal/send", "api"))) return;
  const sent = await hooks.terminalSend({ id, text: o.text.trim(), mode: "line" }, peer());
  if (sent.outcome === "refused" && sent.reason === "unknown-target") return reply(404, { ok: false, via: "terminal", ...sent });
  return reply(200, { ok: sent.outcome === "sent", via: "terminal", ...sent });
}

/** Pola rundy focus w GET /api/agents; bez hooka (tryb bez focus) puste listy — strona działa jak dziś. */
function focusFields(hooks: DockServerHooks): FocusState {
  try {
    const s = hooks.focusState?.();
    if (s) return { watched: s.watched, alarms: s.alarms, closing: s.closing };
  } catch { /* stan focus jest pomocniczy */ }
  return { watched: [], alarms: [], closing: [] };
}

// ── Rutyny (spec D2 v2 §6, §7.1; R15–R17, R20; K0-17a, K0-25a, K0-26d; WP1-E11) ─────────────────

/** Operacje tras `POST /api/routines/<op>` (spec D2 v2 §6.2). */
export const ROUTINE_OPS = ["list", "detect", "approve", "create", "dismiss", "update", "delete", "run", "snooze", "import", "forget", "exclude"] as const;
export type DockRoutineOp = typeof ROUTINE_OPS[number];
const ROUTINE_OP_SET: ReadonlySet<string> = new Set(ROUTINE_OPS);
/** Peer guard fail-closed (spec D2 §6.4): lista tras i polityka w peer-guard.ts. */
const ROUTINE_GUARDED: ReadonlySet<string> = new Set<string>(ROUTINE_GUARDED_ROUTES);
/** Operacje na rutynie (`id` = `rt_` + 12 hex, K0-17c) i na propozycji (`rp_` + 12 hex): zły format → 400 `bad-id`
 *  przed fasadą (fasada odpowiedziałaby 404 dla każdego nieznanego napisu). */
const ROUTINE_ID_OPS: ReadonlySet<string> = new Set(["update", "delete", "run", "snooze"]);
const PROPOSAL_ID_OPS: ReadonlySet<string> = new Set(["approve", "dismiss"]);
/** Wersja kontraktu tras rutyn w `GET /api/capabilities` (spec D2 v2 §6.2). */
export const ROUTINES_API_VERSION = 1;

/** Usługa rutyn z kompletem operacji tras, wyłącznie w trybie demona (R20); inaczej `null` (trasy → 501,
 *  `routines: null` w `/api/agents` i `/api/health`, `available: false` w `/api/capabilities`). */
function routineRoutes(hooks: DockServerHooks, ctx: DockContext): (DockRoutines & DockRoutineOps) | null {
  if ((ctx.options.mode ?? "embedded") !== "daemon") return null;
  const r = hooks.routines;
  if (!r) return null;
  for (const op of [...ROUTINE_OPS, "badge", "health"] as const) if (typeof r[op] !== "function") return null;
  return r as DockRoutines & DockRoutineOps;
}

function routineBadge(svc: DockRoutineOps | null): ReturnType<DockRoutineOps["badge"]> | null {
  if (!svc) return null;
  try { return svc.badge(); } catch { return null; }
}

function routineHealthView(svc: DockRoutineOps | null): ReturnType<DockRoutineOps["health"]> | null {
  if (!svc) return null;
  try { return svc.health(); } catch { return null; }
}

function routineCapabilities(svc: DockRoutines | null): { available: boolean; version: typeof ROUTINES_API_VERSION; import: boolean } {
  let imp = false;
  try { imp = !!svc && svc.importAvailable?.() === true; } catch { imp = false; }
  return { available: !!svc, version: ROUTINES_API_VERSION, import: imp };
}

/** Kody `tasks.start` D1 znaczące „zadania niedostępne” (spec D1 v2 §7.4: `503 no-claude`, `503 not-logged-in`,
 *  `503 cli-protocol`; `cli-too-old` z listy K0-25a). */
export const TASKS_UNAVAILABLE_REASONS: readonly string[] = ["no-claude", "not-logged-in", "cli-too-old", "cli-protocol"];
const TASKS_UNAVAILABLE_SET: ReadonlySet<string> = new Set(TASKS_UNAVAILABLE_REASONS);

/** Błąd `POST /api/routines/run` (K0-25a): kod D1 „zadania niedostępne” → `503 tasks-unavailable` z `reason` = kod D1;
 *  `tasks-unavailable` D1 (501: brak `hooks.tasks`) i brak zadań przed WP1-E12 (fasada: 503) → `503 tasks-unavailable`
 *  — 501 z `run` nie występuje. Pozostałe kody (`409 routine-running`, `429 limit-*`, `404 unknown-project`,
 *  `project-missing`, `503 not-loaded`…) przechodzą bez zmian (spec D2 §6.2). */
export function routineRunError(e: RoutineError): RoutineError {
  if (e.code === "tasks-unavailable") {
    const r = e.extra.reason;
    const keep = e.status === 503 && (r === undefined || (typeof r === "string" && TASKS_UNAVAILABLE_SET.has(r)));
    if (keep) return e;
    return new RoutineError(503, "tasks-unavailable", typeof r === "string" && TASKS_UNAVAILABLE_SET.has(r) ? { reason: r } : {});
  }
  if (e.status === 503 && TASKS_UNAVAILABLE_SET.has(e.code)) return new RoutineError(503, "tasks-unavailable", { reason: e.code });
  return e;
}

/** Odpowiedź błędu trasy rutyn (§6.1): `{ok:false, error: <kod>, …extra}` — `extra` niesie wyłącznie pola z
 *  `RoutineError` (`name`, `reason`, `retryAt`, `root`, `label`), nigdy treść polecenia ani szablonu. */
function routineErrorBody(e: RoutineError): Record<string, unknown> {
  const extra: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(e.extra)) if (k !== "ok" && k !== "error") extra[k] = v;
  return { ok: false, error: e.code, ...extra };
}

/** Ciało `run` dla fasady: tylko `{id, values, clientId}` (§6.2). Źródło i rutynę zadania ustawia wyłącznie
 *  `RoutineService.run` (`source:"routine"`, `routineId` = ta rutyna, K0-17a) — pola `source`/`routineId`
 *  z HTTP nie docierają do `tasks.start`. */
function routineRunInput(o: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const k of ["id", "values", "clientId"]) if (Object.prototype.hasOwnProperty.call(o, k)) out[k] = o[k];
  return out;
}

function callRoutineOp(svc: DockRoutineOps, op: DockRoutineOp, o: Record<string, unknown>): unknown {
  switch (op) {
    case "list": return svc.list();
    case "detect": return svc.detect();
    case "approve": return svc.approve(o);
    case "create": return svc.create(o);
    case "dismiss": return svc.dismiss(o);
    case "update": return svc.update(o);
    case "delete": return svc.delete(o);
    case "run": return svc.run(routineRunInput(o));
    case "snooze": return svc.snooze(o);
    case "import": return svc.import();
    case "forget": return svc.forget(o);
    case "exclude": return svc.exclude(o);
  }
}

/** `POST /api/routines/<op>` (CSRF, `MAX_BODY` i obiekt JSON sprawdzone wyżej): 501 bez usługi (R20) → peer guard
 *  fail-closed na trasach strzeżonych (`exclude` tylko bez `excluded: true`) → format `id` → operacja fasady.
 *  Wynik `{ok:true, …}`; `RoutineError` (i każdy inny wyjątek jako 500 `internal`) → status + `{ok:false, error, …}`. */
async function routineRoute(op: DockRoutineOp, o: Record<string, unknown>, res: ServerResponse, hooks: DockServerHooks, ctx: DockContext,
  guard: (route: GuardedRoute, caller: InputCaller | null) => Promise<boolean>): Promise<void> {
  const svc = routineRoutes(hooks, ctx);
  if (!svc) return sendJson(res, 501, { ok: false, error: "routines-unavailable" });
  const route = `/api/routines/${op}`;
  if (ROUTINE_GUARDED.has(route) && (op !== "exclude" || o.excluded !== true) && !(await guard(route as GuardedRoute, null))) return;
  const id = o.id;
  if ((ROUTINE_ID_OPS.has(op) && !(typeof id === "string" && ROUTINE_ID_RE.test(id)))
    || (PROPOSAL_ID_OPS.has(op) && !(typeof id === "string" && PROPOSAL_ID_RE.test(id)))) {
    return sendJson(res, 400, { ok: false, error: "bad-id" });
  }
  let out: unknown;
  try {
    out = await callRoutineOp(svc, op, o);
  } catch (e) {
    const err = op === "run" ? routineRunError(RoutineError.from(e)) : RoutineError.from(e);
    return sendJson(res, err.status, routineErrorBody(err));
  }
  return sendJson(res, 200, { ok: true, ...(out && typeof out === "object" ? out : {}) });
}

/** Źródła zadania przyjmowane z HTTP (K0-17a, K1 §3 pkt 4, spec D1 v2 §5.2 pkt 3): `board` | `voice`.
 *  `source:"routine"` i `routineId` ustawia wyłącznie wewnętrzne `tasks.start` wołane przez `POST /api/routines/run`. */
export const HTTP_TASK_SOURCES = ["board", "voice"] as const;
export type HttpTaskSource = typeof HTTP_TASK_SOURCES[number];

/** Sprawdzenie pól `source`/`routineId` ciała `POST /api/tasks` dla trasy zadań (WP1-D7), w kolejności spec D1 v2 §5.2:
 *  `source` spoza `board|voice` (także `routine` i brak pola) → 400 `bad-source`; potem obecność `routineId`
 *  (dowolna wartość, także `null`) → 400 `bad-routine`. */
export function httpTaskSource(o: Record<string, unknown>):
  { ok: true; source: HttpTaskSource } | { ok: false; status: 400; error: "bad-source" | "bad-routine" } {
  const source = o.source;
  if (source !== "board" && source !== "voice") return { ok: false, status: 400, error: "bad-source" };
  if (Object.prototype.hasOwnProperty.call(o, "routineId")) return { ok: false, status: 400, error: "bad-routine" };
  return { ok: true, source };
}

/** info() demona zawsze; probe() tylko dla klienta lokalnego (bez Origin) z X-MC-Dock: 1 i ?probe=1. */
async function healthExtras(req: IncomingMessage, url: URL, health: NonNullable<DockServerOptions["health"]>): Promise<object> {
  let info: object = {};
  try { info = health.info(); } catch {}
  const wantsProbe = url.searchParams.get("probe") === "1" && req.headers["x-mc-dock"] === "1" && req.headers.origin === undefined;
  if (!wantsProbe) return info;
  let probe: object;
  try { probe = await health.probe(url.searchParams.get("deep") === "1"); }
  catch { probe = { error: "probe failed" }; }
  return { ...info, probe };
}

/** Reguła zgody Codexa wspólna dla każdej trasy odpowiedzi z karty (widget: /api/permission, tablica: /api/respond).
 *  Hak zniknął (shim zerwał połączenie /hook/decide, bo Codex go zabił) = 410 `gone`: decyzja do nikogo nie dotrze.
 *  Allow dla polecenia, którego karta nie pokazuje w całości (`truncated`) = 409 `truncated`; Deny przechodzi.
 *  null = reguła nie dotyczy (inny dostawca, inne pytanie) albo przepuszcza. */
export function codexPermissionRefusal(bridge: ControlBridge, row: DockAgent | undefined, requestId: string | null,
  allow: boolean): { status: 409 | 410; error: "gone" | "truncated" } | null {
  if (!row || row.provider !== "codex" || !requestId) return null;
  if (bridge.settledHow(requestId) === "disconnect") return { status: 410, error: "gone" };
  const r = row.request;
  if (allow && r?.type === "permission" && r.id === requestId && rowPermission(r)?.truncated) return { status: 409, error: "truncated" };
  return null;
}

/** Wspólna obsługa decyzji (/hook/decide, /api/hooks/request): rejestracja albo dołączenie
 *  w mostku; zamknięte połączenie odpina tego czekającego. */
function decideRoute(res: ServerResponse, o: unknown, terminal: ReturnType<typeof terminalFromHeaders>, ctx: DockContext): void {
  const detach = ctx.intake.decide(o, terminal, (output) => sendJson(res, 200, output));
  if (!detach) return;
  res.once("close", detach);
  res.once("finish", () => res.off("close", detach));
}

/** Ciało trasy /hook/*. Ponad limit: dalej czyta (i wyrzuca) do końca żądania, żeby klient
 *  dostał czytelne 413 zamiast zerwanego połączenia; wtedy zwraca null. */
function readHookBody(req: IncomingMessage, limit: number): Promise<string | null> {
  return new Promise((resolve, reject) => {
    let size = 0;
    let over = false;
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > limit) { over = true; chunks.length = 0; return; }
      if (!over) chunks.push(chunk);
    });
    req.on("end", () => resolve(over ? null : Buffer.concat(chunks).toString("utf8")));
    req.once("aborted", () => reject(new BridgeError(400, "request aborted")));
    req.once("error", () => reject(new BridgeError(400, "request failed")));
  });
}

function readBody(req: IncomingMessage, limit = MAX_BODY): Promise<string> {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    let aborted = false;
    req.on("data", (chunk: Buffer) => {
      if (aborted) return;
      size += chunk.length;
      if (size > limit) {
        aborted = true;
        reject(new BridgeError(413, "body too large"));
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (!aborted) resolve(Buffer.concat(chunks).toString("utf8"));
    });
    req.once("aborted", () => reject(new BridgeError(400, "request aborted")));
    req.once("error", () => reject(new BridgeError(400, "request failed")));
  });
}

function headers(type: string, cache: string): Record<string, string> {
  return {
    "Content-Type": type,
    "Cache-Control": cache,
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": "default-src 'self'; script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  };
}

function send(res: ServerResponse, status: number, type: string, body: string | Buffer, cache = "no-store") {
  if (res.destroyed || res.writableEnded) return;
  res.writeHead(status, headers(type, cache));
  res.end(body);
}

/** Streams a file the caller already validated (pet sprite sheets). */
function sendFile(res: ServerResponse, file: string, type: string, size: number, cache: string) {
  if (res.destroyed || res.writableEnded) return;
  const fs = require("fs") as typeof import("fs");
  const stream = fs.createReadStream(file);
  stream.once("open", () => {
    res.writeHead(200, { ...headers(type, cache), "Content-Length": String(size) });
    stream.pipe(res);
  });
  stream.once("error", () => {
    if (!res.headersSent) send(res, 404, "text/plain; charset=utf-8", "Not found");
    else res.destroy();
  });
  res.once("close", () => stream.destroy());
}

function sendJson(res: ServerResponse, status: number, data: unknown) {
  send(res, status, "application/json; charset=utf-8", JSON.stringify(data));
}

// ── WP-GLAUKA-ROZMOWA §5.6: sekcja `glauka` w POST/GET /api/settings ─────────────────────────────

const isGlaukaSection = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
/** `{journal?: boolean}`; nieznane klucze = 400 (jak reszta ustawień: zły kształt nie zapisuje nic). */
export function parseGlaukaSection(v: Record<string, unknown>): { journal?: boolean } {
  const out: { journal?: boolean } = {};
  for (const k of Object.keys(v)) if (k !== "journal") throw new BridgeError(400, `bad glauka.${k}`);
  if ("journal" in v) {
    if (typeof v.journal !== "boolean") throw new BridgeError(400, "bad glauka.journal");
    out.journal = v.journal;
  }
  return out;
}
/** Wersja i numer budowy aplikacji z `MC_APP_VERSION` (`<wersja>+<build>`, ustawia aplikacja przy starcie usługi). */
export function appVersion(raw: string | undefined): { version: string; build: string } {
  const m = typeof raw === "string" ? /^([0-9A-Za-z.\-]{1,40})(?:\+([0-9A-Za-z.\-]{1,20}))?$/.exec(raw.trim()) : null;
  return m ? { version: m[1], build: m[2] ?? "" } : { version: "", build: "" };
}

function safeGlaukaSettings(hooks: DockServerHooks): { journal: boolean } {
  try { return hooks.glaukaJournal?.settings() ?? { journal: true }; } catch { return { journal: true }; }
}
