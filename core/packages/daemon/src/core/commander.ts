import { execFile, spawn, type ChildProcess, type ExecFileException } from "node:child_process";
import { randomUUID } from "node:crypto";
import { rmSync } from "node:fs";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { DockAgent } from "./dock-server";
import type { MineView } from "./mine";
import { CommanderVoice } from "./commander-voice";
import { commanderLanguage, commanderSpawnForSystemPrompt, commanderSystemPrompt } from "./commander-prompt";
import { ANY_PROJECT_ID_RE, COMMANDER_MAX_MESSAGE, SPAWN_PROMPT_MAX, normalizeSpawnPrompt, validCommanderPrompt, type SpawnProvider } from "@mc/shared";
import { DISABLE_ALL_HOOKS } from "./judge";
import type { PeerInfo } from "./peer-guard";
import { defaultDockProfile, isVoiceBackend, type DockProfile, type Language, type VoiceBackend } from "../settings-store";
import { asksToStartAgent, classifyAsk, detectLang, namedRows, type GlaukaIntent, type GlaukaLang } from "./glauka-intent";
import { buildGlaukaInput, rowQuestionOf, suggestRow, type GlaukaJournalDay, type GlaukaPlannerInput, type GlaukaRowSource } from "./glauka-context";
import { glaukaBriefSchema, glaukaBriefSystemPrompt, glaukaRulesText, glaukaSchema, glaukaSystemPrompt } from "./glauka-prompt";
import { setupTopicsFor } from "./glauka-setup";
import { GlaukaFiles, GlaukaFilesError, autopilotDirFor, type CallCategory } from "./glauka-files";
import { glaukaDraftRoute, glaukaPromptRoute, isGlaukaDraftPath, type GlaukaRouteResult } from "./glauka-routes";
import { DRAFT_MAX_VERSIONS, GlaukaDraftError, GlaukaDrafts, type Draft, type DraftInputStatus, type DraftModelRequest } from "./glauka-draft";
import { GLAUKA_LOOK_MODE, capturesDirFor } from "./glauka-look";
import { AdvisorStore } from "./glauka-advisors";
import { AdvisorAsk, type AdvisorModelRequest } from "./glauka-advisor-ask";
import { glaukaGalleryRoute, isGlaukaGalleryPath, glaukaPromptsRoute, isGlaukaPromptsPath } from "./glauka-routes";
import { PromptCollection } from "./glauka-prompts";
import { RecentPrompts, nowBlock, type RecentN, type RecentWindow, type LivePrompt } from "./glauka-recent";
import { Vault } from "./glauka-vault";
import { OnboardingLearn } from "./onboarding-learn";
import { onboardingRoute, type OnboardingRouteResult } from "./onboarding-routes";
import { dummyVaultModel, type VaultModelRequest } from "./glauka-vault-model";
import { homedir } from "node:os";
import { GlaukaSent } from "./glauka-sent";
import { cleanPoints, dropSendPromises, neverAlone, sanitizeSay, validateSuggestions, type GlaukaSuggestion } from "./glauka-policy";
import { CONVERSATION_ID_RE, DEFAULT_CONVERSATION, GlaukaThreads } from "./glauka-thread";
import { clip, weekdayOf, workDay, type JournalEntry } from "./journal";
import type { JournalDayState } from "./journal-backfill";
import { maskText } from "./journal-mask";
import { readSuperagentFile, superagentFilePath } from "./superagent-file";
import { GlaukaModels, MODEL_MS_BASE, applyOverride, modelArgs, modelTimeoutMs, overrideLabel, aliasOf, childEnv, runWithModel, type ClaudeRun, type ModelChoice, type ModelGroup, type ModelOverride } from "./glauka-model";
import { historyRange, splitModelAsk, type ModelAsk } from "./glauka-intent";
import { READ_CHARS, READ_FILES_MAX, ReadRequests, asksForAgentFile, classifyPath, copiesVerbatim, dayOf, entryText, fenceToken, fenced, linkOf, namedProjects,
  pathsInMessage, pickEntries, projectIndexText, readChecked, refuseWords, sourceSentence, workIndexText,
  type GlaukaAllLink, type GlaukaLink, type ReadAskWhy, type ReadRequest, type ReadRoots, type RefuseWhy } from "./glauka-read";
import { workArchiveFor, type WorkEntry } from "./work-archive";
import { CodexEngine, CodexEngineError } from "./codex-engine";

// Reguły tekstu żyją w @mc/shared; re-eksport utrzymuje dotychczasowe importy z "./commander".
export { COMMANDER_MAX_MESSAGE, validCommanderPrompt };
const MAX_TARGETS = 8;
const PLAN_TTL = 5 * 60_000;
/** Limit czasu briefu telefonu (model rozmowy, jedno wywołanie). */
const BRIEF_MODEL_MS = 20_000;
const MAX_PLANS = 32;
/** Akcje planu (K0-58): najwyżej tyle akcji i tyle identyfikatorów w jednym zamknięciu. */
const MAX_ACTIONS = 8;
/** Komunikat wyłączenia na ścieżce Glauki (bez nazwy planera). */
const GLAUKA_OFF = "Glauka is turned off.";
const MAX_CLOSE_IDS = 64;
/** Limit jednego wywołania modelu Glauki (rozmowa, szkic, opinia doradcy) przy wysiłku low i medium. Zmierzone wywołanie z
 *  pełnym wejściem trwa 5–11 s także pod dużym obciążeniem; limit daje ponad czterokrotny zapas. Wysiłek high: 90 s
 *  (`modelTimeoutMs`). */
export const GLAUKA_MODEL_MS = MODEL_MS_BASE;
/** Ile plan, szkic i opinia czekają na okno Recent (blok „NOW”). Dłuższy odczyt = odpowiedź bez tego bloku.
 *  Najdłuższa droga planu w usłudze: peer guard (do 3 s), dziennik, okno Recent (8 s) i model (45 s) — poniżej 60 s,
 *  a przy wysiłku high (model 90 s) poniżej 105 s; aplikacja czeka 110 s (`CommanderRoute.plan.timeoutMs`), więc odpowiedź
 *  usługi zawsze do niej dochodzi. */
export const GLAUKA_RECENT_BUDGET_MS = 8_000;

/** Akcja superagenta wykonywana od razu po planie (K0-58): zamknięcie sesji (wiele id) albo obserwacja (id, on/off).
 *  Wysyłka tekstu do agentów (deliveries) zostaje osobnym krokiem z kliknięciem. */
export type CommanderAction = { kind: "close"; ids: string[] } | { kind: "watch"; id: string; on: boolean };

/** Propozycja uruchomienia agenta (WP-NOC K.7, K0-62): serwer NIGDY jej nie wykonuje; strona otwiera kartę
 *  uruchomienia z tymi polami, a dopiero „Start” woła `POST /api/spawn` (z potwierdzeniem i limitem). */
export interface CommanderSpawn { project: string; projectLabel: string; prompt: string; provider: SpawnProvider }

/** Pole `glauka` planu (WP-GLAUKA-ROZMOWA §5.1): tylko przy `persona:"glauka"`. Stary klient je pomija. */
export interface GlaukaPlanView {
  v: 1; conversationId: string; intent: GlaukaIntent; lang: GlaukaLang; say: string; points: string[];
  suggestions: GlaukaSuggestion[]; refs: { id: string; name: string }[]; journal: JournalDayState;
  /** Model rozmowy: zamówiony model i wysiłek, model z `result.modelUsage` (`used`) i plakietka (`label`), gdy wątek ma
   *  własny model albo wysiłek. Stary klient pole pomija. */
  model?: GlaukaPlanModel;
  /** Potwierdzenie zmiany modelu wątku złożone przez kod („opus · high for this chat”); aplikacja rysuje je jako wiersz
   *  ze znakiem ✓. Sama prośba o model ma to samo zdanie w `say` (bez wywołania modelu). */
  modelNote?: string;
  /** Widżet: prompt z odpowiedzi jako szkic pod wcięciem (ta sama karta co Look i „Draft this with Glauka”). */
  draft?: Draft;
  /** Odnośniki pod odpowiedzią (najwyżej 3) do wpisów historii pracy, z których korzystała odpowiedź, albo jeden do całej
   *  historii, gdy nic nie pasuje. Składa je kod z identyfikatorów wpisów, nigdy z tekstu odpowiedzi. */
  links?: (GlaukaLink | GlaukaAllLink)[];
  /** Zdanie o źródle złożone przez kod („from 2 work entries and the storefront index”, „read notes/plan.md”). */
  source?: string;
  /** Pliki z wiadomości: prośba o zgodę (`ask`, karta „Read …?”) albo odmowa z powodem (`refused`). */
  reads?: GlaukaReadView[];
  /** Widżet: prompt, który czeka w kolejce szkiców za widocznym szkicem (`behind` = jego adresat, `draftId` i `rev` =
   *  szkic w kolejce, `waiting` = ile czeka). Zostaje też w rozmowie jako tekst do skopiowania; nie ma do niego wysyłki
   *  ani sugestii `send`. */
  heldPrompt?: { agentId: string; agentName: string; prompt: string; behind: string | null; draftId?: string; rev?: number; waiting?: number };
  /** Telefon: prośba wymaga Maca (odczyt pliku, start agenta); odpowiedź złożył kod bez modelu. */
  macOnly?: "read" | "start";
}
export type GlaukaReadView = { state: "ask"; id: string; path: string; why: ReadAskWhy } | { state: "refused"; path: string; why: RefuseWhy; note: string };
export interface GlaukaPlanModel { model: string; effort: string; used: string | null; label: string | null }

export interface CommanderPlan {
  id: string;
  source: "model" | "direct";
  reply: string;
  deliveries: { agentId: string; agentName: string; prompt: string }[];
  /** Akcje close/watch (tylko tryb modelu); serwer wykonuje je od razu i zwraca uchwyt cofnięcia. */
  actions: CommanderAction[];
  /** Propozycja uruchomienia (tylko tryb modelu, nigdy razem z deliveries ani actions); null = brak. */
  spawn: CommanderSpawn | null;
  expiresAt: number;
  /** Glauka (persona `glauka`): krótka odpowiedź, punkty, sugestie akcji; brak = planer. */
  glauka?: GlaukaPlanView;
}

/** Projekt widziany przez planera (K.7): najwyżej 20, kolejność `projects[]` demona. */
export interface CommanderProject { id: string; label: string; state: string; open: number }
/** Projekt z listy demona (wejście `listProjects`): `canSpawn` decyduje, czy propozycja jest ważna. */
export type CommanderProjectSource = CommanderProject & { canSpawn: boolean };
const MAX_PROJECTS = 20;
export interface CommanderResult { agentId: string; agentName: string; ok: boolean; message: string }
export interface CommanderCapabilities {
  name: "Glauka";
  plannerAvailable: boolean;
  directAvailable: boolean;
  /** Demon sam transkrybuje nagranie strony (ffmpeg + whisper-cli + model; `voice.backend` auto|whisper). */
  transcription: boolean;
  /** Wystarczy WAV PCM 16 kHz mono 16 bit z aplikacji: whisper-cli + model, bez ffmpeg (spec D1 v2 §3.5, §7.1). */
  transcriptionWav: boolean;
  maxMessageChars: number;
  maxTargets: number;
  /** Profil głosu z `deps.profile()` (spec D5 v2 §8.5b, K0-13): `voice.backend` (kolejność silników wybiera
   *  aplikacja, K0-22) i język (`-l` whispera, język planera). Czytany przy każdym wywołaniu. */
  voice: { backend: VoiceBackend; language: Language };
  /** Glauka (WP-GLAUKA-ROZMOWA §5.5): dziennik, wątki, sugestie, `POST /api/glauka/did`. Brak = stary demon. */
  /** Silnik modelu Glauki: Claude Code (`claude -p`) albo, bez niego, Codex (`codex exec`); brak pola = żaden. */
  engine?: "claude" | "codex";
  glauka?: { v: 1; journal: "on" | "off"; thread: true; suggestions: true; did: true; prompt?: 1; draft?: 1; look?: "image" | "text"; gallery?: 1; advisors?: 1; prompts?: 1; recent?: 1; vault?: 1 };
}
/** Zdolności, gdy planera nie ma (tryb embedded bez commandera); typowany odpowiednik domyślnych z dock-server.ts
 *  (`voice.backend: "off"` — bez planera nikt nie transkrybuje; spec D5 v2 §8.5b). */
export function defaultCommanderCapabilities(): CommanderCapabilities {
  return { name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, transcriptionWav: false, maxMessageChars: COMMANDER_MAX_MESSAGE, maxTargets: MAX_TARGETS,
    voice: { backend: "off", language: "pl" } };
}
export class CommanderError extends Error {
  /** `reason` = krótki kod przyczyny dla aplikacji (np. `no-claude`); trasa oddaje go obok zdania w `error`.
   *  `limitS` = limit w sekundach przy `model-timeout` (aplikacja mówi, ile czekała). */
  constructor(public readonly status: number, message: string, public readonly reason?: string, public readonly limitS?: number) { super(message); }
}
/** Brak Claude Code i Codexa na tym Macu: jedno zdanie dla każdej trasy Glauki i przyczyna, po której aplikacja pokazuje stan. */
export const NO_CLAUDE_TEXT = "Glauka needs Claude Code or Codex. Nothing was sent.";
/** To samo na drodze „+” (nowy agent z kontekstem z innych agentów): ta droga działa bez dodatku Glauka i o nim nie mówi. */
export const NO_CLAUDE_SUPERAGENT_TEXT = "The superagent needs Claude Code or Codex. Nothing was started.";
/** Z6: twardy limit wywołań modelu (429). `message` = zdanie dla właściciela (trasa planu oddaje je w `error`). */
export class CommanderLimitError extends CommanderError {
  readonly code = "calls-limit";
  constructor(message: string, readonly text: string, readonly until: number) { super(429, message); }
}
/** Wiersz kontekstu planera. Pola `list`, `age`, `unseen` tylko przy zbiorze „moich” (`CommanderOptions.mine`). */
export interface CommanderPlannerAgent {
  id: string; name: string; group: string; detail: string;
  /** The supervisor's own sentence about what the agent does now (≤ 120 chars), present only after a judge verdict (main list only). */
  report?: string;
  canPrompt: boolean;
  /** `main` = lista główna widgetu (`mine.visible`), `recent` = „Recent” (`mine.others` bez `stale`). */
  list?: "main" | "recent";
  /** Czas w obecnym stanie: pracuje od (tura), czeka od, skończył / bezczynny od — „12 min”, „3 h”, „2 d”. */
  age?: string;
  /** Koniec tury, którego właściciel jeszcze nie obejrzał (`mine.unseen`). */
  unseen?: true;
}
export interface CommanderPlannerInput {
  message: string;
  agents: CommanderPlannerAgent[];
  history: { message: string; reply: string }[];
  /** Runda nocna (K.7): projekty do propozycji `spawn`; brak pola = demon bez projektów. */
  projects?: CommanderProject[];
  /** Przygotowanie nowego agenta („+” we wcięciu): id jedynego projektu w `projects`; model przepisuje zadanie z
   *  uwzględnieniem pracy innych sesji. Brak pola = zwykły planer. */
  spawnFor?: string;
  /** Tylko przy `spawnFor`: treść pliku „What your superagent knows” (notatki człowieka o tym, jak pracuje), już
   *  zamaskowana i przycięta (`superagent-file.ts`). Dane, nie polecenia. Brak pola = bez pliku albo pusty szablon. */
  userNotes?: string;
}
export interface CommanderSendContext { peer?: PeerInfo | null }
/** Kontekst planu z serwera: dekoracja wierszy decyzjami mostka (`request`), żeby Glauka widziała pytania agentów. */
export interface CommanderPlanContext {
  decorate?(rows: DockAgent[]): DockAgent[];
  /** Klient zamknął połączenie: wywołanie modelu jest przerywane, a odpowiedź nie trafia do wątku ani do dziennika. */
  signal?: AbortSignal;
  /** Pytanie przyszło od pewnego człowieka na tym Macu (peer guard). Tylko wtedy Glauka czyta pliki wskazane w wiadomości. */
  human?: boolean;
  /** Pytanie przyszło z telefonu (furtka, podpisane urządzenie): plików nie czyta, szkic z odpowiedzi staje w tej samej
   *  kolejce szkiców co na Macu, a prośba o odczyt pliku albo start agenta dostaje jedno zdanie bez wywołania modelu. */
  phone?: boolean;
}
/** Dziennik pracy dla Glauki (demon; brak = Glauka bez dziennika: każdy dzień `off`). */
export interface CommanderGlaukaDeps {
  readDay(day: string): Promise<{ entries: JournalEntry[]; state: JournalDayState }>;
  agentLog(sid: string, hours: number): Promise<JournalEntry[]>;
  journalOn(): boolean;
  /** Wpis `glauka` do dziennika (wymiana rozmowy albo wykonana akcja). */
  record?(e: { at: number; text: string; by: "glauka" | "widget" | "module" | "owner"; sid?: string | null; agent?: string; project?: string | null }): void;
  /** Strefa dnia roboczego (testy); brak = strefa Maca. */
  timeZone?: string;
  /** `capabilities.widget.follow` (sugestia follow). */
  canFollow?(): boolean;
  /** `capabilities.interrupt` (sugestia stop). */
  canInterrupt?(): boolean;
  /** Log klas (`glauka.plan ms=… in=… intent=…`). */
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
  /** GLAUKA-AUTOPILOT §7: katalog dziennika; obok niego `autopilot/` (prompt w plikach, licznik wywołań).
   *  Brak = prompt z kodu, bez licznika i bez `POST /api/glauka/prompt` (501). */
  journalDir?: string;
  /** GLAUKA-AUTOPILOT F2 (§13 `look.shot`): katalog zrzutów demona (`paths.captures`); brak = wyliczony z `journalDir`. */
  capturesDir?: string;
}
/** Wejście `POST /api/glauka/did` po walidacji. */
export interface GlaukaDid { conversationId: string; suggestionId: string; kind: string; agentId: string | null; ok: boolean }
interface StoredPlan { plan: CommanderPlan; sessions: Map<string, string | null> }
export interface CommanderOptions {
  bin: string | null;
  listAgents(): DockAgent[];
  /** ctx.peer: klient HTTP /api/commander/send z peer guard (krok 11) — do audytu wysyłki. */
  deliver(agentId: string, sessionId: string, prompt: string, ctx?: CommanderSendContext): Promise<{ ok: boolean; message: string }>;
  /** Runda nocna (K.7): projekty demona (kolejność K.1); brak = planer bez `spawn`. */
  listProjects?(): CommanderProjectSource[];
  /** Zbiór „moich” (model sprzątania, `computeMine` demona) z tej samej migawki co `listAgents()`. Gdy jest, planer
   *  (bez jawnych `agentIds`) widzi i może celować wyłącznie w `mine.visible` + „Recent” bez `stale` — jak widget.
   *  Brak albo wyjątek = dawny kontekst (wszystkie wiersze, najwyżej 64). */
  mine?(rows: readonly DockAgent[]): MineView | null;
  /** Synthetic tests inject a planner and never start Claude or real terminals. Bez `glaukaPlanner` ta sama atrapa
   *  dostaje też wejście Glauki (`persona: "glauka"`, `GlaukaPlannerInput`) — jedna atrapa wystarcza piaskownicy. */
  planner?: (input: CommanderPlannerInput) => Promise<unknown>;
  /** Atrapa modelu Glauki (testy A1); pierwszeństwo przed `planner`. */
  glaukaPlanner?: (input: GlaukaPlannerInput) => Promise<unknown>;
  /** Dziennik pracy i zdolności dla Glauki (WP-GLAUKA-ROZMOWA). */
  glauka?: CommanderGlaukaDeps;
  now?: () => number;
  voice?: CommanderVoice;
  /** Profil właściciela (`deps.profile()` demona, K0-14): imię i język promptu planera, `capabilities.voice`.
   *  Wołany przy każdym `plan()` w trybie modelu i przy każdym `capabilities()` — zmiana z ustawień działa
   *  bez restartu. Brak (tryb embedded) = `defaultDockProfile()`: bez imienia, `pl`, `auto`. */
  profile?: () => DockProfile;
  /** GLAUKA-AUTOPILOT F2: atrapa modelu szkicu (testy); pierwszeństwo przed `bin`. */
  glaukaDrafter?: (req: DraftModelRequest) => Promise<unknown>;
  /** Agent Gallery 1B: atrapa modelu opinii doradcy (testy, piaskownica); pierwszeństwo przed `bin`. */
  glaukaAdvisor?: (req: AdvisorModelRequest) => Promise<unknown>;
  /** Agent Gallery 1B: katalog domowy dla reguł kontekstu doradcy (testy); brak = `os.homedir()`. */
  galleryHome?: string;
  /** Agent Gallery 2B: katalogi źródeł promptów (testy, piaskownica); brak = `<home>/.claude` i `$CODEX_HOME` albo `<home>/.codex`. */
  promptSources?: { claudeDir: string; codexDir: string };
  /** Agent Gallery 2B: model budowy vaultu (atrapa w testach; `"dummy"` = wbudowana atrapa bez sieci); pierwszeństwo przed `bin`. */
  glaukaVaultModel?: ((req: VaultModelRequest) => Promise<unknown>) | "dummy";
  /** GLAUKA-AUTOPILOT F2 (`rows[].reach`): suche sprawdzenie InputService (`status(id)` → reason, target; bez osascript).
   *  Brak = osiągalność z pól wiersza (`canPrompt`, `client`, `provider`). */
  inputStatus?(agentId: string): DraftInputStatus | null;
  /** Kanał Terminal.app włączony (`terminalAppSend`); brak = wyłączony. */
  terminalAppSend?(): boolean;
  /** Śledzeni wprost (`follow`), najpilniejszy pierwszy; brak = pole `followed` wiersza. */
  followedIds?(): string[];
  /** Model i wysiłek rozmowy i czytania (ustawienia); brak = wartości domyślne w pamięci procesu. */
  models?: GlaukaModels;
  /** Katalogi projektów z rejestru: pliki z nich Glauka czyta bez pytania. Brak = tylko notatki. */
  readRoots?(): string[];
  /** Pliki z karty agenta (względne, wewnątrz katalogu projektu); tylko podpowiedź do karty prośby o odczyt. */
  cardFiles?(agentId: string): Promise<{ cwd: string; files: string[] } | null>;
  /** Binarka Codexa (getter; usługa rozwiązuje ją w tle). Bez Claude Code (`bin`) model Glauki idzie przez `codex exec`. */
  codexBin?(): string | null;
  /** Silnik `codex exec` (testy: katalog, `ps`, limity); brak = domyślny. */
  codexEngine?: CodexEngine;
  /** Plik „What your superagent knows” czytany przy przygotowaniu nowego agenta (`spawnFor`); null = bez pliku.
   *  Brak = `<galleryHome albo katalog domowy>/modularOS-guide/superagent.md`. */
  superagentFile?: string | null;
}

/** argv `claude -p` planera planera: tylko lokalne ustawienia i zero hooków (krok 10 instaluje
 *  hooki http na każde zdarzenie — planer nie może ich wyzwalać). */
export function commanderArgs(schema: string, system: string, model: string[] = modelArgs(null)): string[] {
  return ["-p", ...model, "--safe-mode", "--no-session-persistence", "--tools", "", "--disable-slash-commands",
    "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}', "--setting-sources", "local", "--settings", DISABLE_ALL_HOOKS,
    "--output-format", "json", "--json-schema", schema, "--system-prompt", system];
}

/** argv szkicu z obrazem (GLAUKA-AUTOPILOT F2, sonda S1): jak `commanderArgs`, ale wejście i wyjście stream-json (`--verbose`
 *  wymagane przez stream-json). Obraz idzie w treści wiadomości — model nadal bez narzędzi. */
export function commanderImageArgs(schema: string, system: string, model: string[] = modelArgs(null)): string[] {
  const a = commanderArgs(schema, system, model);
  const i = a.indexOf("--output-format");
  return [...a.slice(0, i), "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", ...a.slice(i + 2)];
}

function object(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

/** Schemat odpowiedzi planera (`--json-schema`): reply, deliveries i — od rundy focus — opcjonalne actions
 *  (close: ids, watch: id + on). Identyfikatory ograniczone do agentów z wejścia. */
export function commanderSchema(agentIds: string[], projectIds?: string[]): object {
  const idSchema = { type: "string", ...(agentIds.length ? { enum: agentIds } : {}) };
  // Runda nocna (K.7): propozycja uruchomienia — tylko gdy demon podał projekty.
  const spawn = projectIds ? { spawn: { anyOf: [{ type: "null" }, { type: "object", additionalProperties: false,
    properties: { project: { type: "string", ...(projectIds.length ? { enum: projectIds } : {}) }, prompt: { type: "string", maxLength: SPAWN_PROMPT_MAX },
      provider: { type: "string", enum: ["claude", "codex"] } }, required: ["project", "prompt"] }] } } : {};
  return { type: "object", additionalProperties: false,
    properties: {
      ...spawn,
      reply: { type: "string", maxLength: 600 },
      deliveries: { type: "array", maxItems: MAX_TARGETS, items: { type: "object", additionalProperties: false,
        properties: { agentId: idSchema, prompt: { type: "string", maxLength: COMMANDER_MAX_MESSAGE } }, required: ["agentId", "prompt"] } },
      actions: { type: "array", maxItems: MAX_ACTIONS, items: { type: "object", additionalProperties: false,
        properties: { kind: { type: "string", enum: ["close", "watch"] }, ids: { type: "array", maxItems: MAX_CLOSE_IDS, items: idSchema }, id: idSchema, on: { type: "boolean" } },
        required: ["kind"] } },
    }, required: ["reply", "deliveries"] };
}

/** Schemat trybu przygotowania nowego agenta (`spawnFor`): tylko krótki tytuł (`reply`) i `spawn` w jednym projekcie.
 *  Bez `deliveries` i `actions` — model nie ma jak ich zaproponować (usługa i tak je zeruje). */
export function commanderSpawnForSchema(projectId: string): object {
  return { type: "object", additionalProperties: false,
    properties: {
      reply: { type: "string", maxLength: 60 },
      spawn: { type: "object", additionalProperties: false,
        properties: { project: { type: "string", enum: [projectId] }, prompt: { type: "string", maxLength: SPAWN_PROMPT_MAX } },
        required: ["project", "prompt"] },
    }, required: ["reply", "spawn"] };
}

/** Prompt przygotowany w trybie `spawnFor`: walidacja jak `parseCommanderSpawn` w jednym projekcie, a do tego niepusty
 *  i bez znaczników „knows:” (wiedza o innych sesjach ma być w zwykłych zdaniach). Cokolwiek złego → null: aplikacja
 *  pokazuje wtedy tekst człowieka bez zmian. */
export function parseSpawnForPrompt(raw: unknown, project: CommanderProjectSource): CommanderSpawn | null {
  const s = parseCommanderSpawn(raw, [project]);
  if (!s || !s.prompt || /\bknows\s*:/i.test(s.prompt)) return null;
  return { ...s, provider: "claude" };
}

/** Walidacja akcji z odpowiedzi modelu: brak = []; każda akcja tylko do znanych agentów z wejścia; zła = 502 (nic nie wykonano). */
export function parseCommanderActions(raw: unknown, known: string[]): CommanderAction[] {
  if (raw === undefined || raw === null) return [];
  const bad = () => new CommanderError(502, "The assistant proposed an invalid action. Nothing was done.");
  if (!Array.isArray(raw) || raw.length > MAX_ACTIONS) throw bad();
  const out: CommanderAction[] = [];
  for (const a of raw) {
    if (!object(a)) throw bad();
    if (a.kind === "close") {
      if (!Array.isArray(a.ids) || !a.ids.length || a.ids.length > MAX_CLOSE_IDS || a.ids.some((id) => typeof id !== "string" || !known.includes(id))) throw bad();
      out.push({ kind: "close", ids: [...new Set(a.ids as string[])] });
    } else if (a.kind === "watch") {
      if (typeof a.id !== "string" || !known.includes(a.id) || typeof a.on !== "boolean") throw bad();
      out.push({ kind: "watch", id: a.id, on: a.on });
    } else throw bad();
  }
  return out;
}

/** Walidacja propozycji `spawn` z odpowiedzi modelu (K.7): projekt z listy z `canSpawn`, prompt wg reguł K.5
 *  (`normalizeSpawnPrompt`; pusty dopuszczalny — kartę uzupełnia człowiek), provider claude|codex (domyślnie claude).
 *  Cokolwiek złego → null (bez błędu: plan z odpowiedzią zostaje, tylko bez karty). */
export function parseCommanderSpawn(raw: unknown, projects: readonly CommanderProjectSource[]): CommanderSpawn | null {
  if (!object(raw)) return null;
  const p = typeof raw.project === "string" ? projects.find((x) => x.id === raw.project) : undefined;
  if (!p || !p.canSpawn) return null;
  const prompt = normalizeSpawnPrompt(raw.prompt ?? "");
  if (!prompt.ok) return null;
  const provider = raw.provider === undefined || raw.provider === null ? "claude" : raw.provider;
  if (provider !== "claude" && provider !== "codex") return null;
  return { project: p.id, projectLabel: p.label, prompt: prompt.value ?? "", provider };
}

/** Najwięcej wierszy w kontekście planera (dawny limit `all.slice(0, 64)`). */
const MAX_INPUT_AGENTS = 64;

/** Wiersz zbioru „moich” dla planera: z której listy i czy koniec nieobejrzany. */
export interface CommanderScoped { agent: DockAgent; list?: "main" | "recent"; unseen?: boolean }

/** Wiek do kontekstu: „<1 min”, „12 min”, „3 h” (do 48 h), „2 d”. */
export function commanderAge(ms: number | null | undefined): string | null {
  if (typeof ms !== "number" || !Number.isFinite(ms) || ms < 0) return null;
  const min = Math.floor(ms / 60_000);
  if (min < 1) return "<1 min";
  if (min < 60) return `${min} min`;
  const h = Math.floor(min / 60);
  return h < 48 ? `${h} h` : `${Math.floor(h / 24)} d`;
}

/** Czas w obecnym stanie: pracujący — od początku tury (`elapsedMs`), reszta — od ostatniego znaku życia (`ageMs`,
 *  dla czekającego to czas czekania). */
function stateAgeMs(a: DockAgent, now: number): number | null {
  if (a.group === "working" && typeof a.elapsedMs === "number") return a.elapsedMs;
  if (typeof a.ageMs === "number") return a.ageMs;
  return typeof a.lastActive === "number" ? now - a.lastActive : null;
}

/** Kolejność przeglądu „co teraz”: pracuje, czeka na właściciela, skończył i nieobejrzany, reszta listy głównej. */
function nowRank(a: DockAgent, unseen: boolean): number {
  if (a.group === "working") return 0;
  if (a.group === "needs") return 1;
  if (a.group === "done" && unseen) return 2;
  return 3;
}

/** Kontekst superagenta = ten sam model co widget (stare sesje nie zasłaniają bieżących):
 *  najpierw `mine.visible` (pracujący, czekający, skończeni nieobejrzani, reszta listy głównej), potem czekający z
 *  „Recent”, potem reszta „Recent”. Wiersze `stale` (stare pytanie w sesji bez żywego terminala), schowane gestem,
 *  zamknięte, puste terminale i sesje spoza „Recent” nie trafiają w ogóle — widget też ich nie liczy jako czekających
 *  ani aktywnych. `null` = brak widoku (dawny kontekst). */
export function commanderScope(rows: readonly DockAgent[], view: MineView | null): CommanderScoped[] | null {
  if (!view || !Array.isArray(view.visible) || !Array.isArray(view.others)) return null;
  const byId = new Map(rows.map((a) => [a.id, a]));
  const stale = new Set(view.stale ?? []);
  const unseen = new Set(view.unseen ?? []);
  const pick = (ids: readonly string[], list: "main" | "recent") => ids.flatMap((id, i) => {
    const a = byId.get(id);
    return a && !a.closed && !a.empty && !stale.has(id) ? [{ s: { agent: a, list, unseen: unseen.has(id) } as CommanderScoped, i }] : [];
  });
  const rank = (x: { s: CommanderScoped; i: number }) => nowRank(x.s.agent, x.s.unseen === true);
  const main = pick(view.visible, "main").sort((x, y) => rank(x) - rank(y) || x.i - y.i);
  const recent = pick(view.others, "recent");
  const waiting = recent.filter((x) => x.s.agent.group === "needs");
  const rest = recent.filter((x) => x.s.agent.group !== "needs");
  return [...main, ...waiting, ...rest].slice(0, MAX_INPUT_AGENTS).map((x) => x.s);
}

/** Wiersz wejścia planera. Bez `list` (dawny kontekst) kształt jak przed modelem sprzątania; „Recent” zwięźle:
 *  `detail` ≤ 80 znaków, bez zdania nadzorcy. */
function plannerRow(s: CommanderScoped, now: number): CommanderPlannerAgent {
  const a = s.agent;
  const brief = s.list === "recent";
  const report = !brief && a.report?.now?.trim() ? a.report.now.trim().slice(0, 120) : null;
  const age = s.list ? commanderAge(stateAgeMs(a, now)) : null;
  return { id: a.id, name: a.name.slice(0, 120), group: a.group, detail: a.detail.text.slice(0, brief ? 80 : 300),
    ...(report ? { report } : {}), canPrompt: a.canPrompt === true,
    ...(s.list ? { list: s.list } : {}), ...(age ? { age } : {}), ...(s.list && s.unseen ? { unseen: true as const } : {}) };
}

/** planer proposes only. Sending is a separate, one-use user action, and every
 * destination is checked again by both this service and the terminal adapter. */
export class Commander {
  private plans = new Map<string, StoredPlan>();
  private planning = false;
  /** Trwający brief telefonu (osobno od `planning`: brief nie blokuje rozmowy na Macu, a plan go przerywa). */
  private briefing: AbortController | null = null;
  private stopped = false;
  private child: ChildProcess | null = null;
  /** Wywołania `codex exec` (silnik bez Claude Code); `close()` kończy całe drzewo każdego. */
  private readonly codex: CodexEngine;
  private history: { message: string; reply: string }[] = [];
  /** Wątki Glauki (RAM, §4); osobne od `history` planera. */
  private readonly threads: GlaukaThreads;
  private tempDir: string | null = null;
  private readonly now: () => number;
  private readonly voice: CommanderVoice;
  /** Model i wysiłek grup (ustawienia + znacznik poziomu nieprzyjętego). */
  readonly models: GlaukaModels;

  /** Folder autopilota (GLAUKA-AUTOPILOT §7); null = bez plików. Katalog powstaje przy pierwszym użyciu. */
  private readonly files: GlaukaFiles | null;
  /** Szkice Glauki (F2, §13); null bez folderu autopilota (stara usługa / tryb embedded). */
  private readonly drafts: GlaukaDrafts | null;
  /** Agent Gallery 1B: doradcy w plikach i opinia; null bez folderu autopilota. */
  private readonly advisors: AdvisorStore | null;
  private readonly advisorAsk: AdvisorAsk | null;
  /** Agent Gallery 2B: zbiór promptów, okno Recent, vault; null bez folderu autopilota. */
  private readonly prompts: PromptCollection | null;
  private readonly recent: RecentPrompts | null;
  private readonly vault: Vault | null;
  /** Onboarding 2 (plan §1, §3): krok Learn okna Set Up nad zbiorem i vaultem galerii; null bez folderu autopilota. */
  private readonly onboarding: OnboardingLearn | null;
  /** Prośby o odczyt pliku spoza projektów i notatek (karta „Read …?”): jednorazowe, 10 min. */
  private readonly reads: ReadRequests;

  constructor(private readonly options: CommanderOptions) {
    this.reads = new ReadRequests(() => (options.now ?? Date.now)());
    this.now = options.now ?? Date.now; this.voice = options.voice ?? new CommanderVoice();
    this.codex = options.codexEngine ?? new CodexEngine();
    this.threads = new GlaukaThreads(() => this.now());
    this.models = options.models ?? new GlaukaModels();
    const jd = options.glauka?.journalDir;
    this.files = jd ? new GlaukaFiles({ dir: autopilotDirFor(jd), rules: glaukaRulesText, now: () => this.now() }) : null;
    this.advisors = this.files ? new AdvisorStore({ dir: this.files.dir, now: () => this.now(), ...(options.galleryHome ? { home: options.galleryHome } : {}) }) : null;
    if (this.files && this.advisors) {
      const home = options.galleryHome ?? homedir();
      const src = options.promptSources ?? { claudeDir: join(home, ".claude"), codexDir: process.env.CODEX_HOME || join(home, ".codex") };
      const store = this.advisors;
      const log = options.glauka?.log;
      this.prompts = new PromptCollection({ autopilotDir: this.files.dir, ...src, now: () => this.now(), ...(log ? { log } : {}),
        // Domyślne po zgodzie: Glauka z oknem 50; usunięcie zbioru = Off.
        onConsent: async (on) => { await store.list(); if (!on || (await store.readGallery()).recent === 0) await store.setRecent(on ? 50 : 0); } });
      this.recent = new RecentPrompts({ collection: this.prompts, ...src, size: async () => (await store.readGallery()).recent as RecentN,
        setSize: async (n) => { await store.setRecent(n); },
        agentName: (sid) => { try { return this.options.listAgents().find((a) => a.sessionId === sid)?.name ?? null; } catch { return null; } },
        live: () => this.livePrompts(), now: () => this.now(), ...(log ? { log } : {}) });
      this.vault = new Vault({ autopilotDir: this.files.dir, collection: this.prompts, model: (req) => this.runVaultModel(req), now: () => this.now(), ...(log ? { log } : {}) });
    } else { this.prompts = null; this.recent = null; this.vault = null; }
    const files = this.files, advisors = this.advisors;
    this.onboarding = files && advisors && this.prompts && this.vault ? new OnboardingLearn({ autopilotDir: files.dir, prompts: this.prompts, vault: this.vault,
      advisors: async () => { const l = (await advisors.list()).advisors.filter((a) => a.id !== "glauka"); return { enabled: l.filter((a) => a.enabled).length, total: l.length }; },
      claudeAvailable: () => !this.stopped && !!(options.glaukaVaultModel || options.bin),
      engine: () => this.stopped ? null : options.glaukaVaultModel ? "claude" : this.engine(),
      notesPaths: () => ({ vault: this.vault!.dir, prompts: this.prompts!.dir }),
      now: () => this.now(), ...(options.glauka?.log ? { log: options.glauka.log } : {}) }) : null;
    // Po starcie usługi: niedokończony odczyt albo budowa z onboardingu rusza dalej (bez zamiaru = nic).
    if (this.onboarding) { const ob = this.onboarding; void Promise.resolve().then(() => this.stopped ? "none" : ob.resume()).catch(() => "none"); }
    this.drafts = jd && this.files ? this.makeDrafts(jd, this.files) : null;
    this.advisorAsk = jd && this.advisors && this.files ? this.makeAdvisorAsk(jd, this.advisors, this.files.dir) : null;
  }
  private makeAdvisorAsk(jd: string, store: AdvisorStore, dir: string): AdvisorAsk {
    const o = this.options;
    return new AdvisorAsk({
      store,
      // Atrapa też idzie przez licznik wywołań, żeby limit 429 był ten sam na każdej drodze.
      model: async (req) => {
        if (!o.glaukaAdvisor) return this.runAdvisorModel(req);
        try { await this.reserveCall(true, "advisor"); } catch (e) { throw e instanceof CommanderLimitError ? { status: 429, text: e.text } : e; }
        return o.glaukaAdvisor(req);
      },
      available: () => !this.stopped && !!(o.glaukaAdvisor || this.engine()),
      busy: () => this.planning,
      // Agent Gallery 2B: vault (START + 5 plików, 12 000 znaków) i okno Recent (blok „NOW”, 6 000).
      vault: async (q) => this.vault ? { files: await this.vault.pick(q, 5, 12_000) } : null,
      recent: async () => { const w = await this.recentWindow(); return w ? { n: w.n, lines: nowBlock(w, this.now()) } : null; },
      draft: () => { const d = this.drafts?.get(); return d ? { id: d.id, prompt: d.prompt } : null; },
      thread: (id) => (this.threads.get(id)?.exchanges ?? []).map((x) => ({ you: x.you, say: x.say })),
      capturesDir: o.glauka?.capturesDir ?? capturesDirFor(jd),
      lookMode: GLAUKA_LOOK_MODE,
      defaultLang: () => commanderLanguage(this.profile().language) === "en" ? "en" : "pl",
      autopilotDir: dir,
      ...(o.galleryHome ? { home: o.galleryHome } : {}),
      now: () => this.now(),
      ...(o.glauka?.log ? { log: o.glauka.log } : {}),
    });
  }
  /** Model opinii doradcy: jak szkic (bez obrazu `runClaudeJson`, z obrazem stream-json), limit `GLAUKA_MODEL_MS`, wspólny licznik. */
  private runAdvisorModel(req: AdvisorModelRequest): Promise<unknown> {
    const fail = "The advisor did not finish (model error).";
    const choice = this.models.choice("conversation");
    const ms = modelTimeoutMs(choice.effort);
    const run = !req.image ? this.runClaudeJson(JSON.stringify(req.schema), req.system, req.input, ms, fail, "glauka", "advisor", undefined, choice)
      : this.runClaudeImage(JSON.stringify(req.schema), req.system, req.input, req.image, ms, fail, "advisor", choice);
    return run.catch((e) => { throw e instanceof CommanderLimitError ? { status: 429, text: e.text } : e; });
  }
  /** Agent Gallery 1B: `/api/glauka/advisors`, `/advisors/context`, `/advisor/ask` po peer guardzie serwera. */
  async glaukaGallery(path: string, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
    if (!isGlaukaGalleryPath(path)) return { status: 404, body: { ok: false, error: "not-found" } };
    if (!this.advisors || !this.advisorAsk || !this.files) return { status: 501, body: { ok: false, error: "glauka-gallery-unavailable" } };
    const files = this.files;
    return glaukaGalleryRoute(this.advisors, this.advisorAsk, path, o, async () => { const c = await files.calls(); return { hour: c.hour, limit: c.limit, day: c.day, dayLimit: c.dayLimit }; });
  }
  /** Agent Gallery 2B: `/api/glauka/prompts`, `/recent`, `/vault` po peer guardzie serwera. */
  async glaukaPrompts(path: string, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
    if (!isGlaukaPromptsPath(path)) return { status: 404, body: { ok: false, error: "not-found" } };
    if (!this.prompts || !this.recent || !this.vault) return { status: 501, body: { ok: false, error: "glauka-prompts-unavailable" } };
    return glaukaPromptsRoute(this.prompts, this.recent, this.vault, path, o);
  }
  /** Onboarding 2: czy usługa obsługuje `POST /api/onboarding` (pole `onboarding: 1` w /api/capabilities). */
  onboardingAvailable(): boolean { return !!this.onboarding; }
  /** Onboarding 2: `POST /api/onboarding` po peer guardzie serwera (plan §1). */
  async onboardingRoute(o: Record<string, unknown>): Promise<OnboardingRouteResult> {
    if (!this.onboarding) return { status: 501, body: { ok: false, error: "onboarding-unavailable" } };
    return onboardingRoute(this.onboarding, o);
  }
  /** Okno Recent Glauki (rozmiar z `gallery.json`); brak zgody, Off albo odczyt dłuższy niż `GLAUKA_RECENT_BUDGET_MS` = null. */
  private async recentWindow(): Promise<RecentWindow | null> {
    if (!this.recent) return null;
    try { const w = await this.recent.get({}, { deadline: Date.now() + GLAUKA_RECENT_BUDGET_MS }); return w.n ? w : null; } catch { return null; }
  }
  /** Prompty z żywego dziennika (dziś i wczoraj) z nazwami agentów — dla okna Recent. */
  private async livePrompts(): Promise<LivePrompt[]> {
    const g = this.options.glauka;
    if (!g) return [];
    const now = this.now();
    const out: LivePrompt[] = [];
    for (const at of [now, now - 24 * 3600_000]) {
      try {
        const day = await g.readDay(workDay(at, g.timeZone));
        for (const e of day.entries) if (e.kind === "prompt" && e.sid && now - e.at <= 24 * 3600_000) out.push({ at: e.at, sid: e.sid, agent: e.agent, project: e.project, text: e.text });
      } catch { /* dziennik jest dodatkiem */ }
    }
    return out;
  }
  /** Model budowy vaultu: atrapa albo `claude -p` (limit 90 s) na wspólnym liczniku; limit = `{status:429}` (pauza budowy). */
  private async runVaultModel(req: VaultModelRequest): Promise<unknown> {
    const m = this.options.glaukaVaultModel;
    if (m) {
      try { await this.reserveCall(true, "vault"); } catch (e) { throw e instanceof CommanderLimitError ? { status: 429, text: e.text } : e; }
      return m === "dummy" ? dummyVaultModel(req) : m(req);
    }
    return this.runClaudeJson(JSON.stringify(req.schema), req.system, req.input, 90_000, "The vault batch did not finish.", "glauka", "vault")
      .catch((e) => { throw e instanceof CommanderLimitError ? { status: 429, text: e.text } : e; });
  }
  /** Opinia z pamięci (≤ 30 min) dla szkicu z `advice`. */
  advisorOpinion(id: unknown) { return this.advisorAsk?.opinion(id) ?? null; }
  private makeDrafts(jd: string, files: GlaukaFiles): GlaukaDrafts {
    const o = this.options;
    return new GlaukaDrafts({
      listAgents: () => o.listAgents(),
      sources: (rows) => { const s = commanderScope(rows, this.mineOf(rows)); return s ? s.map((x) => ({ agent: x.agent, unseen: x.unseen === true })) : rows.slice(0, MAX_INPUT_AGENTS).map((agent) => ({ agent })); },
      deliver: (id, sid, prompt) => o.deliver(id, sid, prompt),
      model: (req) => o.glaukaDrafter ? o.glaukaDrafter(req) : this.runDraftModel(req),
      busy: () => this.planning || !!this.advisorAsk?.isBusy(),
      available: () => !this.stopped && !!(o.glaukaDrafter || this.engine()),
      advice: (id) => this.advisorAsk?.opinion(id) ?? null,
      // Agent Gallery 2B: blok „NOW” i „OWNER VAULT” w szkicu, linia „Close to what you sent …”.
      recent: () => this.recentWindow(),
      vault: async (q) => this.vault ? this.vault.pick(q, 3, 8_000) : [],
      layers: async () => { const l = await files.promptLayers(); return { character: l.character, style: l.style, changedOutside: l.changedOutside.character || l.changedOutside.style }; },
      ...(o.inputStatus ? { inputStatus: (id: string) => o.inputStatus!(id) } : {}),
      ...(o.terminalAppSend ? { terminalAppSend: () => o.terminalAppSend!() } : {}),
      ...(o.followedIds ? { followedIds: () => o.followedIds!() } : {}),
      thread: (id) => (this.threads.get(id)?.exchanges ?? []).map((x) => ({ you: x.you, say: x.say })),
      sent: new GlaukaSent({ dir: join(files.dir, "log"), ...(o.glauka?.timeZone ? { tz: o.glauka.timeZone } : {}) }),
      capturesDir: o.glauka?.capturesDir ?? capturesDirFor(jd),
      lookMode: GLAUKA_LOOK_MODE,
      defaultLang: () => commanderLanguage(this.profile().language) === "en" ? "en" : "pl",
      now: () => this.now(),
      ...(o.glauka?.timeZone ? { tz: o.glauka.timeZone } : {}),
      ...(o.glauka?.log ? { log: o.glauka.log } : {}),
    });
  }
  /** Trasy szkicu (§13) po peer guardzie serwera; bez folderu autopilota = 501. */
  async glaukaRoute(path: string, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
    if (!isGlaukaDraftPath(path)) return { status: 404, body: { ok: false, error: "not-found" } };
    return this.drafts ? glaukaDraftRoute(this.drafts, path, o) : { status: 501, body: { ok: false, error: "glauka-draft-unavailable" } };
  }
  /** Model szkicu: bez obrazu = `runClaudeJson`; z obrazem = wejście stream-json [image, text] (sonda S1). Limit `GLAUKA_MODEL_MS`. */
  private runDraftModel(req: DraftModelRequest): Promise<unknown> {
    const fail = "Glauka did not finish the draft (model error). Nothing was sent.";
    // Szkic powstaje modelem rozmowy, z prośbą wątku, z którego wyszedł („use opus” obowiązuje też w szkicu).
    const conv = typeof req.conversationId === "string" ? req.conversationId : null;
    const choice = this.models.choice("conversation", conv ? this.threads.get(conv)?.model : null);
    const ms = modelTimeoutMs(choice.effort);
    const run = !req.image ? this.runClaudeJson(JSON.stringify(req.schema), req.system, req.input, ms, fail, "glauka", "draft", undefined, choice)
      : this.runClaudeImage(JSON.stringify(req.schema), req.system, req.input, req.image, ms, fail, "draft", choice);
    // Z6: limit wywołań = 429 `calls-limit` z polem `text` (szkic przekazuje GlaukaDraftError bez zmian).
    return run.catch((e) => { throw e instanceof CommanderLimitError ? new GlaukaDraftError(429, "calls-limit", { text: e.text }) : e; });
  }
  /** Folder autopilota albo null (stara usługa / tryb embedded). */
  glaukaFiles(): GlaukaFiles | null { return this.files; }

  // ── Telefon (furtka): rozmowa, szkic i brief ────────────────────────────────────────────────────────────

  /** Glauka może odpowiadać na telefonie: jest silnik modelu i kolejka szkiców. */
  phoneReady(): boolean { return !this.stopped && !!this.drafts && this.capabilities().plannerAvailable; }
  /** Widoczny szkic (ten sam, który stoi pod wcięciem na Macu) albo null. */
  phoneDraft(): Draft | null { try { return this.drafts?.get() ?? null; } catch { return null; } }
  /** Odcisk widocznego szkicu (do stanu telefonu) albo null. */
  phoneDraftMark(): { id: string; rev: number; sig: string } | null { try { return this.drafts?.visibleMark() ?? null; } catch { return null; } }
  /** Wpisy archiwum pracy (te same, które czyta rozmowa o historii na Macu). */
  async workEntries(): Promise<WorkEntry[]> {
    if (!this.files) return [];
    return workArchiveFor(join(this.files.dir, "vault")).entries().catch(() => []);
  }
  /** Język Glauki z profilu (brief nie ma wiadomości, z której dałoby się go poznać). */
  defaultLang(): GlaukaLang { return commanderLanguage(this.profile().language) === "en" ? "en" : "pl"; }
  /** Brief po otwarciu strony telefonu: jedno wywołanie modelu rozmowy w kategorii `brief` (ten sam licznik i silnik), bez
   *  narzędzi; wejście to karty i wpisy archiwum między ogranicznikami. Zajęta Glauka albo drugi brief = 409, bez silnika
   *  = 503. Brief nie zajmuje `planning`: plan (Mac albo telefon) przychodzący w trakcie przerywa go (`preemptBrief`, proces
   *  silnika kończy się całym drzewem), a brief kończy się 503 `preempted` — furtka składa wtedy brief z kart. */
  async glaukaBrief(input: unknown, lang: GlaukaLang, signal?: AbortSignal): Promise<string> {
    if (this.stopped) throw new CommanderError(503, GLAUKA_OFF);
    if (!this.engine()) throw new CommanderError(503, NO_CLAUDE_TEXT, "no-claude");
    if (this.briefing || this.planning || this.drafts?.busy || this.advisorAsk?.isBusy()) throw new CommanderError(409, "Glauka is still answering.");
    const ac = new AbortController();
    const relay = () => ac.abort();
    signal?.addEventListener("abort", relay, { once: true });
    if (signal?.aborted) ac.abort();
    this.briefing = ac;
    try {
      const out = await this.runClaudeJson(JSON.stringify(glaukaBriefSchema()), glaukaBriefSystemPrompt(lang), input, BRIEF_MODEL_MS,
        "Glauka could not write the brief.", "glauka", "brief", ac.signal, this.models.choice("conversation"));
      if (!object(out) || typeof out.text !== "string" || !out.text.trim()) throw new CommanderError(502, "Glauka could not write the brief.");
      return out.text;
    } catch (e) {
      if (ac.signal.aborted && !signal?.aborted && !this.stopped) throw new CommanderError(503, "The brief gave way to a question.", "preempted");
      throw e;
    } finally {
      signal?.removeEventListener("abort", relay);
      if (this.briefing === ac) this.briefing = null;
    }
  }
  /** Plan ma pierwszeństwo przed briefem telefonu: trwający brief zostaje przerwany (wspólny licznik wywołań bez zmian). */
  private preemptBrief(): void { this.briefing?.abort(); }
  /** `POST /api/glauka/prompt` (§13) po peer guardzie serwera; bez folderu = 501. */
  async glaukaPrompt(o: Record<string, unknown>): Promise<GlaukaRouteResult> {
    return this.files ? glaukaPromptRoute(this.files, o) : { status: 501, body: { ok: false, error: "glauka-prompt-unavailable" } };
  }
  get cwd(): string | null { return this.tempDir; }
  capabilities(): CommanderCapabilities {
    const profile = this.profile();
    const engine = this.stopped ? null : this.engine();
    return { name: "Glauka", plannerAvailable: !this.stopped && !!(engine || this.options.planner || this.options.glaukaPlanner),
      ...(engine ? { engine } : {}),
      directAvailable: !this.stopped, transcription: this.voice.available(), transcriptionWav: this.voice.availableWav(),
      maxMessageChars: COMMANDER_MAX_MESSAGE, maxTargets: MAX_TARGETS,
      voice: { backend: isVoiceBackend(profile.voice?.backend) ? profile.voice.backend : "auto", language: commanderLanguage(profile.language) },
      ...(this.options.glauka ? { glauka: { v: 1 as const, journal: this.glaukaJournalOn() ? "on" as const : "off" as const, thread: true as const, suggestions: true as const, did: true as const, ...(this.files ? { prompt: 1 as const } : {}),
        ...(this.drafts ? { draft: 1 as const, look: GLAUKA_LOOK_MODE } : {}),
        ...(this.advisorAsk ? { gallery: 1 as const, advisors: 1 as const } : {}),
        ...(this.prompts ? { prompts: 1 as const, recent: 1 as const, vault: 1 as const } : {}) } } : {}) };
  }
  private glaukaJournalOn(): boolean { try { return this.options.glauka?.journalOn() === true; } catch { return false; } }
  /** Zbiór „moich” z gettera; wyjątek albo brak = null (dawny kontekst — plan nie pada przez model sprzątania). */
  private mineOf(rows: readonly DockAgent[]): MineView | null {
    if (!this.options.mine) return null;
    try { return this.options.mine(rows) ?? null; } catch { return null; }
  }
  /** Profil z gettera (wyjątek gettera albo brak = domyślny: `/api/agents` i plan nie padają przez ustawienia). */
  private profile(): DockProfile {
    try { return this.options.profile?.() ?? defaultDockProfile(); } catch { return defaultDockProfile(); }
  }
  transcribe(raw: unknown, signal?: AbortSignal): Promise<string> { return this.voice.transcribe(raw, signal); }
  /** Prace, które zatrzymanie usługi przerwie: odpowiedź albo szkic Glauki, opinia doradcy, brief telefonu, transkrypcja. */
  activeWork(): number {
    if (this.stopped) return 0;
    return (this.planning || this.drafts?.busy ? 1 : 0) + (this.advisorAsk?.isBusy() ? 1 : 0) + (this.briefing ? 1 : 0) + (this.voice.busy ? 1 : 0);
  }
  close() {
    this.stopped = true;
    this.voice.close();
    this.plans.clear();
    this.history = [];
    this.threads.clear();
    this.drafts?.clear();
    this.advisorAsk?.clear();
    this.reads.clear();
    this.briefing?.abort();
    this.child?.kill("SIGKILL");
    this.child = null;
    void this.codex.stop();
    if (this.tempDir) { try { rmSync(this.tempDir, { recursive: true, force: true }); } catch {} }
    this.tempDir = null;
  }

  async plan(raw: unknown, ctx: CommanderPlanContext = {}): Promise<CommanderPlan> {
    const toGlauka = object(raw) && raw.persona === "glauka";
    if (this.stopped) throw new CommanderError(503, toGlauka ? GLAUKA_OFF : "The assistant is off.");
    if (!object(raw) || typeof raw.message !== "string") throw new CommanderError(400, toGlauka ? "Type a message for Glauka." : "Type a message for the assistant.");
    // „+” we wcięciu: osobna droga bez persony, zanim zapyta Glauka (pole `spawnFor` w jej ciele = 400).
    if (raw.spawnFor !== undefined) return this.planSpawnFor(raw, ctx);
    if (raw.persona === "glauka" && (raw.mode === undefined || raw.mode === "model")) return this.planGlauka(raw, ctx);
    const message = raw.message.trim().replace(/\r\n?/g, "\n");
    if (!validCommanderPrompt(message)) throw new CommanderError(400, "Wiadomość może mieć do 4000 znaków; wpisz zwykły tekst, bez komend / lub ! na początku.");
    const mode = raw.mode ?? "model";
    if (mode !== "model" && mode !== "direct") throw new CommanderError(400, "Unknown assistant mode.");
    const all = this.options.listAgents();
    let ids: string[] | undefined;
    if (raw.agentIds !== undefined) {
      if (!Array.isArray(raw.agentIds) || raw.agentIds.length > MAX_TARGETS
        || raw.agentIds.some((id) => typeof id !== "string" || !all.some((a) => a.id === id))) throw new CommanderError(400, "Wybierz dostępnych agentów (maksymalnie 8).");
      ids = [...new Set(raw.agentIds as string[])];
    }
    // Bez jawnych odbiorców planer widzi tylko „moich” (widget), nie ogon historii: stare pytania, schowane, puste
    // terminale i sesje spoza „Recent” nie trafiają ani do kontekstu, ani do schematu (deliveries, actions).
    const scoped = ids?.length ? null : commanderScope(all, this.mineOf(all));
    const agents = ids?.length ? all.filter((a) => ids!.includes(a.id)) : scoped ? scoped.map((s) => s.agent) : all.slice(0, MAX_INPUT_AGENTS);
    let reply: string;
    let proposed: unknown;
    let proposedActions: unknown = undefined;
    let proposedSpawn: unknown = undefined;
    let projects: CommanderProjectSource[] = [];
    if (mode === "direct") {
      if (!ids?.length) throw new CommanderError(400, "Tryb bezpośredni wymaga wskazania agentów.");
      reply = "Przygotowano Twój tekst bez zmian. To tryb bezpośredni, bez odpowiedzi modelu. Sprawdź odbiorców i wyślij.";
      proposed = ids.map((agentId) => ({ agentId, prompt: message }));
    } else {
      if (!this.capabilities().plannerAvailable) throw new CommanderError(503, NO_CLAUDE_TEXT, "no-claude");
      if (this.planning) throw new CommanderError(409, "A reply is already being prepared. Wait for it to finish.");
      this.planning = true;
      this.preemptBrief();
      try {
        if (this.options.listProjects) {
          try { projects = this.options.listProjects().slice(0, MAX_PROJECTS); } catch { projects = []; }
        }
        const input: CommanderPlannerInput = { message,
          agents: scoped ? scoped.map((s) => plannerRow(s, this.now())) : agents.map((a) => plannerRow({ agent: a }, this.now())),
          history: this.history.slice(-4),
          ...(this.options.listProjects ? { projects: projects.map((p) => ({ id: p.id, label: p.label.slice(0, 120), state: p.state, open: p.open })) } : {}),
        };
        const output = await (this.options.planner ? this.options.planner(input) : this.runPlanner(input));
        if (!object(output) || typeof output.reply !== "string" || !output.reply.trim() || output.reply.length > 2000) throw new CommanderError(502, "The model returned an invalid reply. Nothing was sent.");
        reply = output.reply.trim();
        proposed = output.deliveries;
        proposedActions = output.actions;
        proposedSpawn = output.spawn;
      } catch (error) {
        if (error instanceof CommanderError) throw error;
        throw new CommanderError(503, "The model did not answer. Nothing was sent. You can use direct mode.");
      } finally { this.planning = false; }
    }
    if (this.stopped) throw new CommanderError(503, "The assistant was turned off. Nothing was sent.");
    if (!Array.isArray(proposed) || proposed.length > MAX_TARGETS) throw new CommanderError(502, "Nieprawidłowa lista odbiorców. Nic nie wysłano.");
    const seen = new Set<string>();
    const deliveries = proposed.map((d) => {
      if (!object(d) || typeof d.agentId !== "string" || seen.has(d.agentId) || !validCommanderPrompt(d.prompt)) throw new CommanderError(502, "Nieprawidłowy prompt lub odbiorca. Nic nie wysłano.");
      const agent = agents.find((a) => a.id === d.agentId);
      if (!agent) throw new CommanderError(502, "The reply named an unknown agent. Nothing was sent.");
      seen.add(d.agentId);
      return { agentId: agent.id, agentName: agent.name, prompt: d.prompt };
    });
    const actions = parseCommanderActions(proposedActions, agents.map((a) => a.id));
    // K.7: spawn nigdy razem z deliveries ani actions (wtedy odrzucony), tylko projekt z listy z canSpawn.
    const spawn = deliveries.length || actions.length ? null : parseCommanderSpawn(proposedSpawn, projects);
    const plan: CommanderPlan = { id: randomUUID(), source: mode, reply, deliveries, actions, spawn, expiresAt: this.now() + PLAN_TTL };
    for (const [id, p] of this.plans) if (p.plan.expiresAt <= this.now()) this.plans.delete(id);
    while (this.plans.size >= MAX_PLANS) this.plans.delete(this.plans.keys().next().value!);
    this.plans.set(plan.id, { plan, sessions: new Map(deliveries.map((d) => [d.agentId, all.find((a) => a.id === d.agentId)?.sessionId ?? null])) });
    if (mode === "model") this.history = [...this.history, { message, reply }].slice(-4);
    return structuredClone(plan);
  }

  /** Przygotowanie nowego agenta („+” we wcięciu, pole `spawnFor`): superagent bez persony przepisuje zadanie człowieka
   *  na pierwszy prompt z tym, co robią teraz inne sesje. Zawężenie do jednego projektu (z `canSpawn`), bez historii
   *  rozmowy, bez wpisu do niej i bez przechowanego planu. `deliveries` i `actions` są ZAWSZE puste, cokolwiek zwróci
   *  model: trasa planu wykonuje akcje od razu, więc w tym trybie nic nie może się wykonać. Niczego nie uruchamia:
   *  `spawn` to tylko propozycja do karty, start woła człowiek przyciskiem Start (`POST /api/spawn`). */
  private async planSpawnFor(raw: Record<string, unknown>, ctx: CommanderPlanContext): Promise<CommanderPlan> {
    if (raw.persona !== undefined || (raw.mode !== undefined && raw.mode !== "model") || raw.agentIds !== undefined
      || typeof raw.spawnFor !== "string" || !ANY_PROJECT_ID_RE.test(raw.spawnFor)) throw new CommanderError(400, "bad-request");
    const message = (raw.message as string).trim().replace(/\r\n?/g, "\n");
    if (!validCommanderPrompt(message)) throw new CommanderError(400, "Type what the new agent should do, in plain text.");
    let project: CommanderProjectSource | undefined;
    try { project = this.options.listProjects?.().find((p) => p.id === raw.spawnFor); } catch { project = undefined; }
    if (!project || !project.canSpawn) throw new CommanderError(404, "unknown-project");
    if (!this.capabilities().plannerAvailable) throw new CommanderError(503, NO_CLAUDE_SUPERAGENT_TEXT, "no-claude");
    if (this.planning || this.drafts?.busy) throw new CommanderError(409, "The superagent is busy. Try again in a moment.");
    this.planning = true;
    this.preemptBrief();
    let output: unknown;
    try {
      const all = this.options.listAgents();
      const scoped = commanderScope(all, this.mineOf(all));
      const agents = scoped ? scoped.map((s) => plannerRow(s, this.now()))
        : all.slice(0, MAX_INPUT_AGENTS).map((a) => plannerRow({ agent: a }, this.now()));
      // Plik człowieka czytany dopiero tu: ta droga istnieje tylko przy zaznaczonym „Add context from my other agents”.
      const notes = await this.superagentNotes();
      const input: CommanderPlannerInput = { message, agents, history: [],
        projects: [{ id: project.id, label: project.label.slice(0, 120), state: project.state, open: project.open }], spawnFor: project.id,
        ...(notes ? { userNotes: notes } : {}) };
      output = await (this.options.planner ? this.options.planner(input) : this.runPlanner(input, ctx.signal));
    } catch (error) {
      if (error instanceof CommanderError) throw error;
      throw new CommanderError(503, "The model did not answer. Nothing was started.");
    } finally { this.planning = false; }
    if (this.stopped) throw new CommanderError(503, "The assistant was turned off. Nothing was started.");
    const out = object(output) ? output : {};
    const title = typeof out.reply === "string" ? out.reply.replace(/\s+/g, " ").trim().slice(0, 40) : "";
    const spawn = parseSpawnForPrompt(out.spawn, project);
    return { id: randomUUID(), source: "model", reply: title || "New agent", deliveries: [], actions: [], spawn, expiresAt: this.now() + PLAN_TTL };
  }

  /** Treść pliku „What your superagent knows” do planu przygotowania (zamaskowana, z limitem); null = brak pliku,
   *  pusty szablon, plik pominięty albo wyłączony w opcjach. */
  private async superagentNotes(): Promise<string | null> {
    const file = this.options.superagentFile === undefined ? superagentFilePath(this.options.galleryHome ?? homedir()) : this.options.superagentFile;
    if (!file) return null;
    const r = await readSuperagentFile(file);
    return r.state === "notes" && r.text ? r.text : null;
  }

  async send(raw: unknown, ctx?: CommanderSendContext): Promise<{ ok: boolean; results: CommanderResult[] }> {
    if (!object(raw) || typeof raw.planId !== "string") throw new CommanderError(400, "Brak identyfikatora planu.");
    const stored = this.plans.get(raw.planId);
    if (this.stopped || !stored || stored.plan.expiresAt <= this.now()) throw new CommanderError(409, "Plan wygasł albo został już wysłany. Przygotuj nowy.");
    // Optional agentId sends one delivery of the plan; the rest stays in the plan for a later send.
    const only = typeof raw.agentId === "string" ? raw.agentId : null;
    const picked = only === null ? stored.plan.deliveries : stored.plan.deliveries.filter((d) => d.agentId === only);
    if (only !== null && picked.length === 0) throw new CommanderError(409, "Ten szkic został już wysłany albo nie należy do planu.");
    // Consume before awaiting: double-taps and concurrent requests cannot resend.
    const rest = stored.plan.deliveries.filter((d) => !picked.includes(d));
    if (rest.length) stored.plan = { ...stored.plan, deliveries: rest };
    else this.plans.delete(raw.planId);
    const results: CommanderResult[] = [];
    for (const d of picked) {
      const agent = this.options.listAgents().find((a) => a.id === d.agentId);
      const sid = stored.sessions.get(d.agentId);
      let result: { ok: boolean; message: string };
      if (this.stopped) result = { ok: false, message: "The assistant was turned off." };
      else if (!agent || !sid || agent.sessionId !== sid) result = { ok: false, message: "Sesja zmieniła się albo nie jest połączona. Otwórz terminal." };
      else if (agent.request || !agent.canPrompt) result = { ok: false, message: "Agent pracuje, czeka na decyzję lub ma szkic. Otwórz terminal." };
      else {
        try { result = await this.options.deliver(d.agentId, sid, d.prompt, ctx); }
        catch { result = { ok: false, message: "Wysyłka nie powiodła się. Sprawdź terminal przed ponowieniem." }; }
      }
      results.push({ agentId: d.agentId, agentName: d.agentName, ...result });
    }
    return { ok: results.length > 0 && results.every((r) => r.ok), results };
  }

  private async runPlanner(input: CommanderPlannerInput, signal?: AbortSignal): Promise<unknown> {
    if (input.spawnFor) {
      return this.runClaudeJson(JSON.stringify(commanderSpawnForSchema(input.spawnFor)), commanderSpawnForSystemPrompt({ notes: !!input.userNotes }), input, 60_000,
        "The model did not prepare the prompt. Nothing was started.", "planner", "talk", signal);
    }
    const schema = commanderSchema(input.agents.map((a) => a.id), input.projects?.map((p) => p.id));
    // Profil czytany przy każdym planie (K0-14): imię jako dana JSON, język pl/en (spec D5 v2 §8.5a).
    const profile = this.profile();
    const mine = input.agents.some((a) => a.list !== undefined);
    const system = commanderSystemPrompt({ ownerName: profile.ownerName, language: profile.language, ...(mine ? { mine: true } : {}) });
    return this.runClaudeJson(JSON.stringify(schema), system, input, 60_000,
      "Claude nie przygotował odpowiedzi (błąd lub limit 60 s). Nic nie wysłano. Możesz wybrać tryb bezpośredni.");
  }

  /** Neutralny katalog `mc-dock-mars-*` (jeden na instancję). */
  private async ensureTempDir(glauka = false): Promise<string> {
    if (!this.tempDir) {
      const dir = await mkdtemp(join(tmpdir(), "mc-dock-mars-"));
      // close() w trakcie: nie zostawiaj katalogu i nie startuj planera.
      if (this.stopped) { try { rmSync(dir, { recursive: true, force: true }); } catch {} throw new CommanderError(503, glauka ? GLAUKA_OFF : "The assistant was turned off."); }
      if (!this.tempDir) this.tempDir = dir;
      else { try { rmSync(dir, { recursive: true, force: true }); } catch {} }
    }
    return this.tempDir!;
  }

  /** Z6: twardy limit wywołań. Odmowa = `CommanderLimitError(429)` z gotowym zdaniem; każdy inny błąd licznika jest pomijany. */
  private async reserveCall(glauka: boolean, category: CallCategory = "talk"): Promise<void> {
    // Przegląd po szlifie (17.11) #6: bez plików Glauki nie ma licznika, więc wywołanie Glauki odmawia zamiast iść bez limitu.
    if (!this.files) {
      if (glauka) throw new CommanderError(503, "Glauka cannot count her model calls right now. Nothing was sent.");
      return;
    }
    try { await this.files.reserveCall({ category }); }
    catch (e) {
      if (e instanceof GlaukaFilesError && e.status === 429) {
        throw new CommanderLimitError(glauka ? e.text ?? "Glauka reached her model call limit." : "The model call limit was reached. Try again later.", e.text ?? "", e.until ?? 0);
      }
    }
  }

  /** Jedno wywołanie `claude -p` z `--json-schema` (argv `commanderArgs`: model i wysiłek grupy rozmowy, zero narzędzi,
   *  zero hooków) w katalogu `mc-dock-mars-*`; wejście JSON na stdin, wynik = `structured_output`. Wspólne dla planera i Glauki. */
  private async runClaudeJson(schema: string, system: string, input: unknown, timeoutMs: number, failMessage: string, who: "planner" | "glauka" = "planner", category: CallCategory = "talk", signal?: AbortSignal, choice?: ModelChoice): Promise<unknown> {
    return (await this.runModelJson(schema, system, input, timeoutMs, failMessage, who, category, signal, choice)).value;
  }

  /** Jak `runClaudeJson`, z modelem, który naprawdę odpowiedział (`result.modelUsage`). */
  private async runModelJson(schema: string, system: string, input: unknown, timeoutMs: number, failMessage: string, who: "planner" | "glauka", category: CallCategory, signal: AbortSignal | undefined, choice?: ModelChoice): Promise<{ value: unknown; used: string | null }> {
    const glauka = who === "glauka";
    if (!this.options.bin) {
      const cx = this.codexBinNow();
      if (cx) return { value: await this.runCodexJson(cx, schema, system, input, null, timeoutMs, failMessage, glauka, category, signal), used: null };
    }
    // Dawny planer (bez persony Glauki) zostaje przy sonnet bez wysiłku; Glauka bierze model rozmowy z ustawień.
    const r = await this.runModel((flags) => commanderArgs(schema, system, flags), JSON.stringify(input), timeoutMs, 512 * 1024, failMessage, glauka, category, signal,
      choice ?? (glauka ? this.models.choice("conversation") : null), "conversation");
    if (!r.result || !("structured_output" in r.result)) throw new CommanderError(502, glauka ? "Glauka could not read the model's answer. Nothing was sent." : "The model's answer could not be read. Nothing was sent.");
    return { value: r.result.structured_output, used: r.used };
  }

  /** Silnik modelu Glauki: Claude Code, gdy jest; inaczej Codex; inaczej żaden. */
  private engine(): "claude" | "codex" | null {
    return this.options.bin ? "claude" : this.codexBinNow() ? "codex" : null;
  }
  private codexBinNow(): string | null {
    try { return this.options.codexBin?.() ?? null; } catch { return null; }
  }

  /** Jedno wywołanie `codex exec` w miejsce `claude -p` (`codex-engine.ts`): ten sam licznik i kategoria, ten sam limit
   *  czasu, przerwanie po rozłączeniu klienta i po `close()` (całe drzewo procesów), te same kody błędów co droga Claude. */
  private async runCodexJson(bin: string, schema: string, system: string, input: unknown, image: { mediaType: string; data: string } | null,
    timeoutMs: number, failMessage: string, glauka: boolean, category: CallCategory, signal?: AbortSignal): Promise<unknown> {
    await this.reserveCall(glauka, category);
    const off = () => new CommanderError(503, glauka ? GLAUKA_OFF : "The assistant was turned off.");
    if (this.stopped) throw off();
    if (signal?.aborted) throw new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
    try {
      return await this.codex.run({ bin, schema: JSON.parse(schema) as object, system, input: JSON.stringify(input), timeoutMs, signal, image });
    } catch (e) {
      if (this.stopped) throw off();
      const cls = e instanceof CodexEngineError ? e.cls : "codex-error";
      if (cls === "client-gone") throw new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
      if (cls === "stopped") throw off();
      if (cls === "timeout" && glauka) {
        const s = Math.round(timeoutMs / 1000);
        throw new CommanderError(504, `Glauka got no answer from the model in ${s} s. Nothing was sent.`, "model-timeout", s);
      }
      if (cls === "bad-output") throw new CommanderError(502, glauka ? "Glauka could not read the model's answer. Nothing was sent." : "The model's answer could not be read. Nothing was sent.");
      throw new CommanderError(503, failMessage);
    }
  }

  /** Jedno wywołanie `claude -p` z obrazem: stdin = jedna wiadomość użytkownika [image base64, text = wejście JSON];
   *  wynik = `structured_output` z linii `type:"result"`. Licznik wywołań jak w `runClaudeJson`. */
  private async runClaudeImage(schema: string, system: string, input: unknown, image: { mediaType: string; data: string }, timeoutMs: number, failMessage: string, category: CallCategory = "talk", choice?: ModelChoice): Promise<unknown> {
    if (!this.options.bin) {
      const cx = this.codexBinNow();
      if (cx) return this.runCodexJson(cx, schema, system, input, image, timeoutMs, failMessage, true, category);
    }
    const msg = { type: "user", message: { role: "user", content: [
      { type: "image", source: { type: "base64", media_type: image.mediaType, data: image.data } },
      { type: "text", text: JSON.stringify(input) }] } };
    const r = await this.runModel((flags) => commanderImageArgs(schema, system, flags), JSON.stringify(msg) + "\n", timeoutMs, 2 * 1024 * 1024, failMessage, true, category, undefined, choice ?? this.models.choice("conversation"), "conversation");
    if (!r.result || r.result.structured_output === undefined) throw new CommanderError(502, "Glauka could not read the model's answer. Nothing was sent.");
    return r.result.structured_output;
  }

  /** Wspólna droga procesu `claude`: rezerwacja w liczniku przed startem (limit = 429, proces nie startuje), model i
   *  wysiłek z zamkniętej listy, środowisko bez zmiennych wysiłku sesji nadrzędnej, najwyżej jedno ponowienie bez flagi,
   *  której CLI nie przyjął (bez drugiej rezerwacji: odrzucone wywołanie nie zużyło odpowiedzi). */
  private async runModel(build: (flags: string[]) => string[], stdin: string, timeoutMs: number, maxBuffer: number, failMessage: string, glauka: boolean,
    category: CallCategory, signal: AbortSignal | undefined, choice: ModelChoice | null, group: ModelGroup) {
    if (!this.options.bin) throw new CommanderError(503, glauka ? NO_CLAUDE_TEXT : "Claude Code was not found.", "no-claude");
    // GLAUKA-AUTOPILOT §1.7 + Z6: rezerwacja w liczniku (planer i Glauka) przed startem procesu; limit = 429, `claude` nie startuje.
    await this.reserveCall(glauka, category);
    const cwd = await this.ensureTempDir(glauka);
    if (signal?.aborted) throw new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
    const off = () => new CommanderError(503, glauka ? GLAUKA_OFF : "The assistant was turned off.");
    const gone = () => new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
    // Brief telefonu ustępuje planowi: własna grupa procesów, żeby przerwanie zakończyło całe drzewo silnika.
    const tree = category === "brief";
    const exec = (args: string[]) => new Promise<ClaudeRun>((resolve, reject) => {
      if (this.stopped) return reject(off());
      if (signal?.aborted) return reject(gone());
      const done = (error: ExecFileException | null, stdout: string | Buffer, stderr: string | Buffer) => {
        signal?.removeEventListener("abort", stop);
        if (this.child === child) this.child = null;
        if (this.stopped) return reject(off());
        if (signal?.aborted) return reject(gone());
        resolve({ error, stdout: String(stdout ?? ""), stderr: String(stderr ?? "") });
      };
      const opts = { cwd, timeout: timeoutMs, maxBuffer, env: childEnv() };
      const child = tree ? execFileGroup(this.options.bin!, args, opts, done) : execFile(this.options.bin!, args, { ...opts, killSignal: "SIGKILL" }, done);
      const stop = () => { try { if (tree) killGroup(child); else child.kill("SIGKILL"); } catch { /* już zakończony */ } };
      signal?.addEventListener("abort", stop, { once: true });
      this.child = child;
      child.stdin?.on("error", () => {});
      child.stdin?.end(stdin);
    });
    const log = this.options.glauka?.log;
    const r = await runWithModel(choice ?? {}, build, exec, log ? (e, f) => log(e, f) : undefined);
    if (choice) this.models.noteResult(group, choice, r.effortRejected);
    if (r.error) throw modelError(r.error, timeoutMs, failMessage, glauka);
    if (r.result?.is_error === true) throw new CommanderError(503, failMessage);
    return r;
  }

  // ── Glauka (WP-GLAUKA-ROZMOWA §3–§5) ────────────────────────────────────────────────────────────

  /** Plan Glauki: rozpoznanie pytania → kontekst (dziennik, teraz, log agenta, wątek, historia pracy, pliki z wiadomości)
   *  → model → polityka → plan z `glauka`. `approved` = prośba o odczyt zatwierdzona stuknięciem (tylko `glaukaRead`). */
  private async planGlauka(raw: Record<string, unknown>, ctx: CommanderPlanContext, approved?: ReadRequest): Promise<CommanderPlan> {
    const started = Date.now();
    let message = String(raw.message).trim().replace(/\r\n?/g, "\n");
    if (!validCommanderPrompt(message)) throw new CommanderError(400, "A message can have up to 4000 characters of plain text, not starting with / or !.");
    if (raw.conversationId !== undefined && (typeof raw.conversationId !== "string" || !CONVERSATION_ID_RE.test(raw.conversationId))) throw new CommanderError(400, "bad conversationId");
    if (raw.surface !== undefined && raw.surface !== "widget" && raw.surface !== "module") throw new CommanderError(400, "bad surface");
    if (raw.aboutId !== undefined && (typeof raw.aboutId !== "string" || raw.aboutId.length > 200)) throw new CommanderError(400, "bad aboutId");
    const conversationId = typeof raw.conversationId === "string" ? raw.conversationId : DEFAULT_CONVERSATION;
    const surface = raw.surface === "widget" || raw.surface === "module" ? raw.surface : null;
    // GLAUKA-AUTOPILOT §4 w. 8: ścieżka Glauki nigdy nie mówi głosem ani nazwą planera.
    if (!this.capabilities().plannerAvailable) throw new CommanderError(503, NO_CLAUDE_TEXT, "no-claude");
    if (this.planning || this.drafts?.busy) throw new CommanderError(409, "Glauka is still answering. Wait for her answer.");
    // „use opus”, „think hard”, „back to the usual model”: kod zmienia model wątku i sam składa potwierdzenie. Z dalszą
    // treścią po dwukropku („use opus and think hard: draft…”) model wątku zmienia się przed odpowiedzią na resztę.
    // Nazwa agenta z listy nie jest prośbą o model („switch to codex” otwiera agenta).
    let agentNames: string[] = [];
    try { agentNames = this.options.listAgents().map((a) => a.name); } catch { /* bez listy: same nazwy modeli */ }
    const split = splitModelAsk(message, agentNames);
    if (split && split.rest === null) return this.answerModelAsk(split.ask, message, conversationId);
    // Reszta po dwukropku podlega tej samej regule wejścia co cała wiadomość, zanim model wątku się zmieni.
    if (split?.rest && !validCommanderPrompt(split.rest)) throw new CommanderError(400, "A message can have up to 4000 characters of plain text, not starting with / or !.");
    let modelNote: string | null = null;
    if (split?.rest) { modelNote = this.applyModelAsk(split.ask, conversationId).say; message = split.rest; }
    this.planning = true;
    this.preemptBrief();
    const g = this.options.glauka;
    const tz = g?.timeZone;
    const now = this.now();
    try {
      let all = this.options.listAgents();
      if (ctx.decorate) { try { all = ctx.decorate(all); } catch { /* bez dekoracji: bez pytań */ } }
      const scoped = commanderScope(all, this.mineOf(all));
      const sources: GlaukaRowSource[] = scoped ? scoped.map((s) => ({ agent: s.agent, unseen: s.unseen === true })) : all.slice(0, MAX_INPUT_AGENTS).map((a) => ({ agent: a }));
      const aboutRow = typeof raw.aboutId === "string" ? all.find((a) => a.id === raw.aboutId) ?? null : null;
      if (aboutRow && !sources.some((s) => s.agent.id === aboutRow.id)) sources.push({ agent: aboutRow });
      const thread = this.threads.get(conversationId);
      // Historia pracy: wpisy archiwum (bez `START.md` i bez przeglądu notatek); nazwany projekt archiwum wskazuje historię.
      const work = this.files ? workArchiveFor(join(this.files.dir, "vault")) : null;
      const workEntries: WorkEntry[] | null = work ? await work.entries().catch(() => []) : null;
      const archiveNamed = workEntries ? namedProjects(message, workEntries) : [];
      const ask = classifyAsk(message, thread ? { exchanges: thread.exchanges } : null, sources.map((s) => ({ id: s.agent.id, name: s.agent.name })), now, tz,
        workEntries ? archiveNamed : undefined);
      const pointed = [...new Set([...ask.agentIds, ...(aboutRow ? [aboutRow.id] : []), ...(thread?.exchanges.at(-1)?.refs ?? [])])]
        .filter((id) => sources.some((s) => s.agent.id === id));
      const lang = detectLang(message, commanderLanguage(this.profile().language) === "en" ? "en" : "pl");
      // Telefon: odczyt pliku i start agenta robi się na Macu (bez nowej drogi zgody i bez wywołania modelu).
      const phone = ctx.phone === true;
      if (phone) {
        const mac = await this.macOnly(message, ask.agentIds);
        if (mac) return this.answerMacOnly(mac, message, conversationId, lang, ask.intent, ask.days, now);
      }
      // Pliki z wiadomości człowieka (nigdy z odpowiedzi modelu ani z karty): tylko od pewnego człowieka.
      const read = ctx.human === true && !phone && this.files ? await this.readFiles(message, ask.agentIds, conversationId, surface, approved) : null;
      if (read?.asks.length) return this.answerReadAsk(read, message, conversationId, lang, ask.intent, ask.days, now);
      // Dziennik: dni z rozpoznania (done, chat, agent; waiting tylko dziś).
      const today = workDay(now, tz);
      const journalDays = ask.intent === "waiting" ? [today] : ask.days;
      const includeJournal = ["done", "chat", "waiting", "agent"].includes(ask.intent);
      const days: GlaukaJournalDay[] = [];
      for (const day of (includeJournal ? journalDays : ask.days).slice(0, 2)) {
        if (!g) { days.push({ day, state: "off", entries: [] }); continue; }
        try { const r = await g.readDay(day); days.push({ day, state: r.state, entries: r.entries }); }
        catch { days.push({ day, state: "partial", entries: [] }); }
      }
      // Log agenta: intencja agent albo polecenie z jednym odbiorcą, albo `aboutId`.
      const logIds = ask.intent === "agent" ? ask.agentIds.slice(0, 2) : ask.intent === "command" && ask.agentIds.length === 1 ? ask.agentIds : [];
      if (aboutRow && !logIds.includes(aboutRow.id)) logIds.push(aboutRow.id);
      const agentLogs: { agentId: string; name: string; entries: JournalEntry[] }[] = [];
      for (const id of logIds.slice(0, 2)) {
        const a = all.find((x) => x.id === id);
        if (!a?.sessionId || !g) continue;
        try { agentLogs.push({ agentId: a.id, name: a.name, entries: await g.agentLog(a.sessionId, 48) }); } catch { /* bez logu */ }
      }
      // Historia pracy dla intencji `history`: do 3 wpisów i dwa indeksy między ogranicznikami (dane, nie instrukcje).
      const hist = workEntries && ask.intent === "history"
        ? this.historyBlock(workEntries, message, ask.history ?? { projects: archiveNamed, range: historyRange(message, now, tz) }) : null;
      const readChars = (hist?.text.length ?? 0) + (read?.chars ?? 0);
      const input = buildGlaukaInput({ message, lang, hint: ask, nowMs: now, tz, today, weekday: weekdayOf(today), rows: sources, pointed,
        days, includeJournal: includeJournal && days.length > 0, agentLogs, thread, ...(readChars ? { budget: Math.max(4_000, 12_000 - readChars) } : {}) });
      if (hist) input.history = { ids: hist.picked.map((e) => e.id), more: hist.more, oldest: hist.oldest, total: hist.total, text: hist.text };
      if (read?.items.length) input.files = read.items;
      // Agent Gallery (szlif 11): blok „NOW” z okna Recent także w rozmowie Talk (okno > 0, budżet jak w szkicu).
      const recentW = await this.recentWindow();
      const nowLines = recentW ? nowBlock(recentW, now) : [];
      if (recentW && nowLines.length) input.recent = { block: "NOW", n: recentW.n as 10 | 50 | 100, lines: nowLines };
      if (surface === "widget" && this.drafts) input.surface = "widget";
      else if (phone && this.drafts) input.surface = "phone";
      const ids = input.now.map((r) => r.id);
      let output: unknown;
      // GLAUKA-AUTOPILOT §7: warstwy 2 i 3 czytane przy każdym wywołaniu (błąd = zapas, nigdy wyjątek).
      const layers0 = this.files && !(this.options.glaukaPlanner ?? this.options.planner) ? await this.files.promptLayers() : undefined;
      const layers1 = input.recent ? { ...(layers0 ?? {}), recent: true } : layers0;
      const layers2 = hist || input.files ? { ...(layers1 ?? {}), ...(hist ? { history: true } : {}), ...(input.files ? { files: true } : {}) } : layers1;
      // Pytanie o instalację albo konfigurację aplikacji: sekcje przewodnika z kodu (karta produktu jest w regułach zawsze).
      const setupTopics = setupTopicsFor(message, { namesTarget: ask.agentIds.length > 0 || archiveNamed.length > 0 || aboutRow !== null });
      const layers = setupTopics.length ? { ...(layers2 ?? {}), setup: setupTopics } : layers2;
      // Model rozmowy: ustawienia z prośbą wątku na wierzchu; wyższy wysiłek = dłuższy limit czasu.
      const baseModel = this.models.settings().conversation;
      const choice = applyOverride(baseModel, thread?.model);
      let used: string | null = null;
      try {
        const fake = this.options.glaukaPlanner ?? (this.options.planner as ((i: GlaukaPlannerInput) => Promise<unknown>) | undefined);
        const call = async (schemaHistory?: { ids: string[]; more: string[] }) => {
          if (fake) return fake(input);
          const r = await this.runModelJson(JSON.stringify(glaukaSchema(ids, schemaHistory)), glaukaSystemPrompt(lang, layers), input, modelTimeoutMs(choice.effort),
            "Glauka got an error from the model. Nothing was sent.", "glauka", "talk", ctx.signal, choice);
          used = r.used;
          return r.value;
        };
        output = await call(hist ? { ids: hist.picked.map((e) => e.id), more: hist.more } : undefined);
        // Druga i ostatnia tura historii: model prosi o 1–3 wpisy z indeksów po identyfikatorze; reszta prośby przepada.
        const more = hist && object(output) && Array.isArray(output.more)
          ? [...new Set(output.more.filter((x): x is string => typeof x === "string" && hist.more.includes(x)))].slice(0, 3) : [];
        if (hist && more.length && workEntries) {
          if (this.stopped) throw new CommanderError(503, GLAUKA_OFF + " Nothing was sent.");
          if (ctx.signal?.aborted) throw new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
          hist.picked = [...hist.picked, ...workEntries.filter((e) => more.includes(e.id))];
          hist.text = this.historyText(hist, workEntries);
          hist.more = [];
          input.history = { ids: hist.picked.map((e) => e.id), more: [], oldest: hist.oldest, total: hist.total, text: hist.text };
          output = await call({ ids: hist.picked.map((e) => e.id), more: [] });
        }
        // Onboarding 2: krok „Meet Glauka” ma stan „Done” po pierwszym zdaniu (znacznik w onboarding.json, bez treści).
        void this.onboarding?.markGlaukaUsed().catch(() => undefined);
      } catch (error) {
        if (error instanceof CommanderError) throw error;
        throw new CommanderError(503, "Glauka got no answer from the model. Nothing was sent.");
      }
      if (this.stopped) throw new CommanderError(503, GLAUKA_OFF + " Nothing was sent.");
      // Klient już nie czeka: odpowiedź, której nikt nie zobaczy, nie wchodzi do wątku, planów ani dziennika.
      if (ctx.signal?.aborted) throw new CommanderError(499, "The client left. Nothing was sent.", "client-gone");
      if (!object(output) || typeof output.say !== "string") throw new CommanderError(502, "Glauka zwróciła nieprawidłową odpowiedź. Nic nie wysłano.");
      const out = output;
      const outLang: GlaukaLang = out.lang === "pl" || out.lang === "en" ? out.lang : lang;
      const intent: GlaukaIntent = typeof out.intent === "string" && ["done", "now", "agent", "waiting", "command", "chat", ...(hist ? ["history"] : [])].includes(out.intent) ? out.intent as GlaukaIntent : ask.intent;
      const rowsById = new Map(sources.map((s) => [s.agent.id, s.agent]));
      const known = new Set(ids);
      // Polityka „nigdy sam” (§6.3) i bypass (§5.7): prośba właściciela i każde polecenie modelu.
      const commandish = ask.intent === "command" || intent === "command";
      const askGroup = commandish ? neverAlone(message) : null;
      const blocked = new Set<string>();
      if (commandish) for (const id of ask.agentIds) { const a = rowsById.get(id); if (a && (askGroup || a.bypass)) blocked.add(id); }
      let attempted = false;
      // Prompt dla agenta nie niesie dosłownie tekstu z historii pracy ani z przeczytanych plików (treść niezaufana).
      const readTexts = [...(hist ? hist.picked.map(entryText) : []), ...(read?.texts ?? [])];
      let copied = false;
      const seen = new Set<string>();
      const deliveries: CommanderPlan["deliveries"] = [];
      for (const d of Array.isArray(out.deliveries) ? out.deliveries.slice(0, MAX_TARGETS) : []) {
        if (!object(d) || typeof d.agentId !== "string" || !known.has(d.agentId) || seen.has(d.agentId)) continue;
        const a = rowsById.get(d.agentId);
        if (!a) continue;
        seen.add(d.agentId);
        const prompt = typeof d.prompt === "string" ? d.prompt.trim() : "";
        if (!validCommanderPrompt(prompt)) continue;
        if (askGroup || neverAlone(prompt) || a.bypass || blocked.has(a.id)) { blocked.add(a.id); attempted = true; continue; }
        if (readTexts.length && copiesVerbatim(prompt, readTexts)) { blocked.add(a.id); attempted = true; copied = true; continue; }
        deliveries.push({ agentId: a.id, agentName: a.name, prompt });
      }
      const points = cleanPoints(out.points);
      let say = sanitizeSay(out.say, points);
      const blockedRows = [...blocked].map((id) => rowsById.get(id)).filter((a): a is DockAgent => !!a);
      if (blockedRows.length && (attempted || !say)) say = blockedSay(blockedRows[0], outLang, !!askGroup && !blockedRows[0].bypass);
      if (copied && !askGroup && !blockedRows[0]?.bypass) say = outLang === "pl" ? "Nie wstawię do promptu tekstu z Twoich plików ani z historii pracy." : "I won't put text from your files or work history into a prompt.";
      if (!say) say = outLang === "pl" ? "Nie mam na to odpowiedzi." : "I don't have an answer to that.";
      const planId = randomUUID();
      const rawSuggestions = Array.isArray(out.suggestions) ? out.suggestions.map((x) => {
        // `delivery` (indeks) → agentId odbiorcy.
        if (object(x) && x.kind === "send" && typeof x.agentId !== "string" && typeof x.delivery === "number") {
          const d = Array.isArray(out.deliveries) ? out.deliveries[x.delivery] : undefined;
          return object(d) ? { ...x, agentId: d.agentId } : x;
        }
        return x;
      }) : [];
      const refIds = (Array.isArray(out.refs) ? out.refs.filter((r): r is string => typeof r === "string" && known.has(r)) : []);
      for (const id of [...ask.agentIds, ...(aboutRow ? [aboutRow.id] : [])]) if (!refIds.includes(id) && known.has(id)) refIds.push(id);
      let suggestions = validateSuggestions(rawSuggestions, {
        rows: sources.map((s) => suggestRow(s.agent, this.glaukaCan("interrupt"))), intent, message, deliveries,
        planId: deliveries.length ? planId : null, canFollow: this.glaukaCan("follow"), blocked: [...blocked],
        answerText: [say, ...points].join("\n"), refs: refIds,
      });
      suggestions = suggestions.filter((x) => !(x.agentId && blocked.has(x.agentId) && x.kind !== "open" && x.kind !== "follow"));
      // Widżet: prompt dla agenta staje się kartą szkicu pod wcięciem, a jedyną wysyłką jest gest na tej karcie. Rozmowa nie
      // dostaje wtedy sugestii `send` (nie ma czego zatwierdzać słowem), a plan nie trafia do `plans` (`/api/commander/send`
      // nic z niego nie wyśle). Tylko w odpowiedzi z promptem wypadają zdania-polecenia obiecujące przycisk wysyłki.
      const drafting = (surface === "widget" || phone) && this.drafts !== null;
      let draft: Draft | null = null;
      let heldPrompt: GlaukaPlanView["heldPrompt"] | null = null;
      if (drafting) {
        suggestions = suggestions.filter((x) => x.kind !== "send");
        const first = deliveries[0];
        if (first) {
          say = dropSendPromises(say);
          const named = namedRows(message, [{ id: first.agentId, name: first.agentName }]).length > 0;
          const r = this.drafts!.adopt({ agentId: first.agentId, prompt: first.prompt, say, lang: outLang, conversationId, named });
          const pl = outLang === "pl";
          if ("draft" in r) {
            draft = r.draft;
            if (!say) say = phone ? (pl ? `Oto szkic dla ${first.agentName}.` : `Here is a draft for ${first.agentName}.`)
              : pl ? `Szkic dla ${first.agentName} jest pod wcięciem.` : `The draft for ${first.agentName} is under the notch.`;
          } else if ("queued" in r) {
            // Szkic czeka w kolejce za widocznym; w rozmowie zostaje też jako tekst do skopiowania (bez wysyłki).
            heldPrompt = { agentId: first.agentId, agentName: first.agentName, prompt: first.prompt, behind: r.behind,
              draftId: r.queued.id, rev: r.queued.rev, waiting: r.waiting };
            const who = r.behind ?? (pl ? "innego agenta" : "another agent");
            say = phone ? (pl ? `Najpierw czeka szkic dla ${who}. Szkic dla ${first.agentName} pojawi się po nim.`
              : `A draft for ${who} is waiting first. The draft for ${first.agentName} comes up after it.`)
              : pl ? `Pod wcięciem stoi szkic dla ${who}. Szkic dla ${first.agentName} czeka w kolejce i pojawi się po nim.`
              : `A draft for ${who} is under the notch. The draft for ${first.agentName} waits in line and comes up after it.`;
          } else if (r.refused === "invalid") {
            // Ukośnik, wykrzyknik i za długi prompt odpada już w `deliveries`; tu zostaje adresat, który zniknął z listy
            // (zamknięty albo nigdy nie ruszył). Ponowienie nic nie zmieni, więc zdanie o nie nie prosi.
            say = pl ? `Nie zrobię karty szkicu dla ${first.agentName}: tej sesji nie ma już na liście agentów.`
              : `I can't make a draft card for ${first.agentName}: that session is no longer on the agent list.`;
          } else if (r.refused === "max-versions") {
            say = pl ? `Ten szkic ma już ${DRAFT_MAX_VERSIONS} wersji. Wyślij go albo zamknij, potem poproś mnie jeszcze raz.`
              : `This draft already has ${DRAFT_MAX_VERSIONS} versions. Send or close it, then ask me again.`;
          } else {
            say = pl ? `Nie mogę teraz otworzyć szkicu dla ${first.agentName}. Poproś mnie za chwilę.`
              : `I couldn't open a draft for ${first.agentName} right now. Ask me again in a moment.`;
          }
          for (const d of deliveries.slice(1)) if (points.length < 5) points.push(pl ? `Dla ${d.agentName}: poproś mnie po tym szkicu.` : `For ${d.agentName}: ask me after this draft.`);
        }
        if (!say) say = outLang === "pl" ? "Nie mam na to odpowiedzi." : "I don't have an answer to that.";
      }
      const refs = refIds.slice(0, 3).map((id) => ({ id, name: rowsById.get(id)?.name ?? id }));
      const dayState: JournalDayState = days[0]?.state ?? (g ? (this.glaukaJournalOn() ? "ok" : "off") : "off");
      const reply = clip([say, ...points].join(" ").replace(/\s+/g, " "), 600);
      // Odnośniki i zdanie o źródle składa kod: wpisy wskazane przez model (tylko z podanych), inaczej podane wpisy.
      const given = hist?.picked ?? [];
      const usedIds = hist && Array.isArray(out.entries) ? out.entries.filter((x): x is string => typeof x === "string" && given.some((e) => e.id === x)) : [];
      const linked = (usedIds.length ? given.filter((e) => usedIds.includes(e.id)) : given).slice(0, 3);
      const links: (GlaukaLink | GlaukaAllLink)[] = linked.length ? linked.map(linkOf) : hist && hist.total > 0 ? [{ kind: "all", count: hist.total }] : [];
      const source = sourceSentence({ entries: linked.length, projectIndex: hist?.projectSlug ?? null, workIndex: !!hist, files: read?.labels ?? [] });
      const readsView: GlaukaReadView[] = (read?.refused ?? []).map((r) => ({ state: "refused", path: r.label, why: r.why, note: refuseWords(r.why) }));
      const plan: CommanderPlan = { id: planId, source: "model", reply, deliveries, actions: [], spawn: null, expiresAt: now + PLAN_TTL,
        glauka: { v: 1, conversationId, intent, lang: outLang, say, points, suggestions, refs, journal: dayState, ...(draft ? { draft } : {}),
          model: { model: choice.model, effort: choice.effort, used, label: badgeLabel(baseModel, thread?.model, used) }, ...(modelNote ? { modelNote } : {}),
          ...(links.length ? { links } : {}), ...(source ? { source } : {}), ...(readsView.length ? { reads: readsView } : {}),
          ...(heldPrompt ? { heldPrompt } : {}) } };
      for (const [id, p] of this.plans) if (p.plan.expiresAt <= this.now()) this.plans.delete(id);
      while (this.plans.size >= MAX_PLANS) this.plans.delete(this.plans.keys().next().value!);
      if (deliveries.length && !drafting) this.plans.set(plan.id, { plan, sessions: new Map(deliveries.map((d) => [d.agentId, all.find((a) => a.id === d.agentId)?.sessionId ?? null])) });
      this.threads.append(conversationId, { at: now, you: message, say, intent, days: ask.days, refs: refs.map((r) => r.id),
        suggestions: suggestions.map((x) => ({ id: x.id, kind: x.kind, ...(x.agentId ? { agentId: x.agentId } : {}) })) });
      try { g?.record?.({ at: now, by: surface ?? "owner", text: `Q: ${clip(maskText(message), 300)} — ${say}` }); } catch { /* dziennik jest dodatkiem */ }
      try { g?.log?.("glauka.plan", { ms: Date.now() - started, in: JSON.stringify(input).length, intent: ask.intent }); } catch { /* log */ }
      return structuredClone(plan);
    } finally { this.planning = false; }
  }

  /** Korzenie czytania bez pytania: katalogi projektów z rejestru i notatki Glauki. */
  private readRoots(): ReadRoots {
    let projects: string[] = [];
    try { projects = (this.options.readRoots?.() ?? []).filter((p) => typeof p === "string"); } catch { projects = []; }
    return { home: this.options.galleryHome ?? homedir(), projects, notes: this.files ? join(this.files.dir, "vault") : null };
  }

  /** Pliki z wiadomości człowieka: z projektów i notatek od razu, z reszty domu po stuknięciu (prośba), z folderów
   *  prywatnych nigdy. Plik z karty agenta jest zawsze prośbą. Po zatwierdzeniu czytany jest dokładnie zatwierdzony plik
   *  (ta sama ścieżka rzeczywista i ten sam i-węzeł); inne pliki spoza korzeni nie dostają wtedy nowej prośby. */
  private async readFiles(message: string, agentIds: string[], conversationId: string, surface: "widget" | "module" | null, approved?: ReadRequest) {
    const roots = this.readRoots();
    const out = { items: [] as { path: string; text?: string; clipped?: true; note?: string }[], texts: [] as string[], labels: [] as string[],
      refused: [] as { label: string; why: RefuseWhy }[], asks: [] as ReadRequest[], chars: 0 };
    const tok = fenceToken();
    let room = READ_CHARS;
    const take = async (c: Awaited<ReturnType<typeof classifyPath>>, why: "outside" | "card") => {
      if (c.kind === "refuse") { out.refused.push({ label: c.label, why: c.why }); out.items.push({ path: c.label, note: refuseWords(c.why) }); return; }
      const free = c.kind === "free" && why !== "card";
      const ok = free || (!!approved && approved.real === c.real && approved.dev === c.dev && approved.ino === c.ino);
      if (!ok) {
        if (approved) { out.items.push({ path: c.label, note: "not read: needs the owner's OK" }); return; }
        out.asks.push(this.reads.add({ conversationId, message, surface, real: c.real, label: c.label, dev: c.dev, ino: c.ino, why: why === "outside" && c.hardLinks ? "link" : why }));
        return;
      }
      const r = await readChecked(c.real, c.dev, c.ino, room, free);
      if (!r.ok) { out.refused.push({ label: c.label, why: r.why }); out.items.push({ path: c.label, note: refuseWords(r.why) }); return; }
      room -= r.text.length;
      out.texts.push(r.text);
      out.labels.push(c.label);
      const text = fenced("FILE", tok, r.text);
      out.chars += text.length;
      out.items.push({ path: c.label, text, ...(r.clipped ? { clipped: true as const } : {}) });
    };
    let taken = 0;
    for (const a of pathsInMessage(message)) {
      if (taken >= READ_FILES_MAX) break;
      const c = await classifyPath(a, roots);
      // Sama nazwa pliku albo słowo z ukośnikiem bez rozszerzenia („client/server”), którego nie ma w żadnym projekcie,
      // to zwykłe słowo, nie prośba o plik: bez wiersza odmowy i bez miejsca w limicie.
      if (c.kind === "refuse" && c.why === "missing" && !a.explicit) continue;
      taken++;
      await take(c, "outside");
    }
    // „Plik, który napisał Landing”: pliki z karty agenta są tylko podpowiedzią do karty prośby, nigdy odczytem bez stuknięcia.
    if (!taken && agentIds.length === 1 && asksForAgentFile(message) && this.options.cardFiles) {
      const cf = await this.options.cardFiles(agentIds[0]!).catch(() => null);
      for (const f of (cf?.files ?? []).slice(0, 3)) {
        if (typeof f !== "string" || !cf?.cwd || f.startsWith("/") || f.split("/").includes("..")) continue;
        await take(await classifyPath({ text: join(cf.cwd, f), explicit: true }, roots), "card");
      }
    }
    return out;
  }

  /** Odpowiedź złożona przez kod, gdy plik wymaga stuknięcia: bez wywołania modelu i bez licznika. */
  private answerReadAsk(read: { asks: ReadRequest[]; refused: { label: string; why: RefuseWhy }[] }, message: string, conversationId: string, lang: GlaukaLang,
    intent: GlaukaIntent, days: string[], now: number): CommanderPlan {
    const names = read.asks.map((r) => r.label.split("/").pop() ?? r.label).join(", ");
    const say = lang === "pl" ? `Potrzebuję Twojej zgody, żeby przeczytać ${names}.` : `I need your OK to read ${names}.`;
    this.threads.append(conversationId, { at: now, you: message, say, intent, days, refs: [], suggestions: [] });
    const journal: JournalDayState = this.options.glauka ? (this.glaukaJournalOn() ? "ok" : "off") : "off";
    const reads: GlaukaReadView[] = [...read.asks.map((r) => ({ state: "ask" as const, id: r.id, path: r.label, why: r.why })),
      ...read.refused.map((r) => ({ state: "refused" as const, path: r.label, why: r.why, note: refuseWords(r.why) }))];
    const base = this.models.settings().conversation;
    const choice = applyOverride(base, this.threads.get(conversationId)?.model);
    return structuredClone({ id: randomUUID(), source: "model", reply: say, deliveries: [], actions: [], spawn: null, expiresAt: now + PLAN_TTL,
      glauka: { v: 1, conversationId, intent, lang, say, points: [], suggestions: [], refs: [], journal,
        model: { model: choice.model, effort: choice.effort, used: null, label: overrideLabel(base, this.threads.get(conversationId)?.model) }, reads } } satisfies CommanderPlan);
  }

  /** Telefon: prośba, która wymaga Maca. `start` = uruchomienie agenta; `read` = plik z wiadomości (podany wprost albo
   *  istniejący w projekcie lub notatkach) albo plik z karty agenta. Ta sama rozpoznawalność ścieżek co przy odczycie na Macu. */
  private async macOnly(message: string, agentIds: string[]): Promise<"read" | "start" | null> {
    if (asksToStartAgent(message)) return "start";
    const roots = this.readRoots();
    for (const a of pathsInMessage(message)) {
      if (a.explicit) return "read";
      const c = await classifyPath(a, roots).catch(() => null);
      if (c && !(c.kind === "refuse" && c.why === "missing")) return "read";
    }
    if (agentIds.length === 1 && asksForAgentFile(message) && this.options.cardFiles) {
      const cf = await this.options.cardFiles(agentIds[0]!).catch(() => null);
      if (cf?.files?.length) return "read";
    }
    return null;
  }

  /** Odpowiedź telefonu złożona przez kod: odczyt pliku albo start agenta robi się na Macu. Bez modelu i bez licznika. */
  private answerMacOnly(why: "read" | "start", message: string, conversationId: string, lang: GlaukaLang, intent: GlaukaIntent, days: string[], now: number): CommanderPlan {
    const pl = lang === "pl";
    const say = why === "read"
      ? (pl ? "Pliki czytam tylko na prośbę z Maca. Zapytaj mnie tam." : "I read files only when you ask on your Mac. Ask me there.")
      : (pl ? "Nowego agenta uruchamiasz na Macu." : "Starting a new agent happens on your Mac.");
    this.threads.append(conversationId, { at: now, you: message, say, intent, days, refs: [], suggestions: [] });
    const journal: JournalDayState = this.options.glauka ? (this.glaukaJournalOn() ? "ok" : "off") : "off";
    const base = this.models.settings().conversation;
    const choice = applyOverride(base, this.threads.get(conversationId)?.model);
    return structuredClone({ id: randomUUID(), source: "model", reply: say, deliveries: [], actions: [], spawn: null, expiresAt: now + PLAN_TTL,
      glauka: { v: 1, conversationId, intent, lang, say, points: [], suggestions: [], refs: [], journal, macOnly: why,
        model: { model: choice.model, effort: choice.effort, used: null, label: overrideLabel(base, this.threads.get(conversationId)?.model) } } } satisfies CommanderPlan);
  }

  /** Historia pracy dla modelu: wybrane wpisy, indeks całości i indeks projektu (nazwanego albo pierwszego wpisu). */
  private historyBlock(entries: WorkEntry[], message: string, h: { projects: string[]; range: { from: number; to: number } | null }) {
    const picked = pickEntries(entries, message, { projects: h.projects, range: h.range });
    const projectSlug = h.projects[0] ?? picked[0]?.projectSlug ?? null;
    const inIndex = [...entries.slice(0, 5), ...(projectSlug ? entries.filter((e) => e.projectSlug === projectSlug).slice(0, 40) : [])];
    const more = [...new Set(inIndex.map((e) => e.id))].filter((id) => !picked.some((e) => e.id === id));
    const b = { picked, projectSlug, more, oldest: entries.length ? dayOf(entries[entries.length - 1]!.ended) : null, total: entries.length, tok: fenceToken(), text: "" };
    b.text = this.historyText(b, entries);
    return b;
  }

  private historyText(b: { picked: WorkEntry[]; projectSlug: string | null; tok: string }, entries: WorkEntry[]): string {
    const proj = b.projectSlug ? projectIndexText(entries, b.projectSlug) : "";
    return fenced("WORK", b.tok, ["ENTRIES:", ...(b.picked.length ? b.picked.map(entryText) : ["(no matching entry)"]), "", "WORK INDEX:", workIndexText(entries) || "(empty)",
      ...(proj ? ["", `PROJECT INDEX ${b.projectSlug}:`, proj] : [])].join("\n\n"));
  }

  /** `POST /api/glauka/read` (tylko pewny człowiek): `read` = stuknięcie w kartę prośby, czyli plan tej samej wiadomości
   *  z zatwierdzonym plikiem; `deny` = prośba przepada. Prośba jest jednorazowa, ważna 10 min i tylko w swojej rozmowie. */
  async glaukaRead(o: Record<string, unknown>, ctx: CommanderPlanContext = {}): Promise<GlaukaRouteResult> {
    const cid = typeof o.conversationId === "string" && CONVERSATION_ID_RE.test(o.conversationId) ? o.conversationId
      : o.conversationId === undefined ? DEFAULT_CONVERSATION : null;
    if (!cid || typeof o.id !== "string" || o.id.length > 64) return { status: 400, body: { ok: false, error: "bad-request" } };
    if (o.op === "deny") { this.reads.take(o.id, cid); return { status: 200, body: { ok: true } }; }
    if (o.op !== "read") return { status: 400, body: { ok: false, error: "bad-op" } };
    if (this.stopped) return { status: 503, body: { ok: false, error: GLAUKA_OFF } };
    if (this.planning || this.drafts?.busy) return { status: 409, body: { ok: false, error: "Glauka is still answering. Wait for her answer." } };
    const r = this.reads.take(o.id, cid);
    if (!r) return { status: 409, body: { ok: false, error: "read-expired" } };
    try {
      const plan = await this.planGlauka({ message: r.message, persona: "glauka", conversationId: cid, ...(r.surface ? { surface: r.surface } : {}) }, { ...ctx, human: true }, r);
      return { status: 200, body: { ok: true, plan } };
    } catch (e) {
      if (e instanceof CommanderError) return { status: e.status, body: { ok: false, error: e.message, ...(e.reason ? { reason: e.reason } : {}) } };
      throw e;
    }
  }

  /** Prośba o model albo wysiłek na ten wątek: zapis w wątku i potwierdzenie złożone przez kod (bez wywołania modelu,
   *  bez licznika). Prośba spoza listy niczego nie zmienia. */
  private answerModelAsk(ask: ModelAsk, message: string, conversationId: string): CommanderPlan {
    const now = this.now();
    const { say, next } = this.applyModelAsk(ask, conversationId);
    this.threads.append(conversationId, { at: now, you: message, say, intent: "chat", days: [], refs: [], suggestions: [] });
    const base = this.models.settings().conversation;
    const c = applyOverride(base, next);
    const lang = detectLang(message, commanderLanguage(this.profile().language) === "en" ? "en" : "pl");
    const journal: JournalDayState = this.options.glauka ? (this.glaukaJournalOn() ? "ok" : "off") : "off";
    const plan: CommanderPlan = { id: randomUUID(), source: "model", reply: say, deliveries: [], actions: [], spawn: null, expiresAt: now + PLAN_TTL,
      glauka: { v: 1, conversationId, intent: "chat", lang, say, points: [], suggestions: [], refs: [], journal,
        model: { model: c.model, effort: c.effort, used: null, label: overrideLabel(base, next) }, ...(ask.kind !== "invalid" ? { modelNote: say } : {}) } };
    return structuredClone(plan);
  }

  /** Zmiana modelu wątku według prośby i zdanie potwierdzenia. Prośba spoza listy niczego nie zmienia. */
  private applyModelAsk(ask: ModelAsk, conversationId: string): { say: string; next: ModelOverride | null } {
    const base = this.models.settings().conversation;
    const prev = this.threads.get(conversationId)?.model ?? null;
    if (ask.kind === "invalid") return { say: "I can use haiku, sonnet or opus, with low, medium or high effort. Nothing changed.", next: prev };
    if (ask.kind === "reset") { this.threads.setModel(conversationId, null); return { say: `back to ${base.model} · ${base.effort}`, next: null }; }
    const next: ModelOverride = { ...(prev ?? {}), ...(ask.model ? { model: ask.model } : {}), ...(ask.effort ? { effort: ask.effort } : {}) };
    this.threads.setModel(conversationId, next);
    const c = applyOverride(base, next);
    return { say: ask.model && ask.effort ? `${c.model} · ${c.effort} for this chat` : ask.model ? `${c.model} for this chat · effort stays ${c.effort}` : `${c.effort} effort for this chat`, next };
  }

  private glaukaCan(what: "follow" | "interrupt"): boolean {
    try { return what === "follow" ? this.options.glauka?.canFollow?.() === true : this.options.glauka?.canInterrupt?.() === true; } catch { return false; }
  }

  /** `POST /api/glauka/did`: wpis `glauka` do dziennika i notka w wątku („Sent to Invoices.”). */
  did(raw: unknown): { ok: true } {
    if (!object(raw)) throw new CommanderError(400, "invalid request");
    const conversationId = typeof raw.conversationId === "string" && CONVERSATION_ID_RE.test(raw.conversationId) ? raw.conversationId
      : raw.conversationId === undefined ? DEFAULT_CONVERSATION : null;
    if (!conversationId) throw new CommanderError(400, "bad conversationId");
    const kind = raw.kind;
    if (typeof kind !== "string" || !["open", "follow", "answer", "send", "stop", "ask"].includes(kind)) throw new CommanderError(400, "bad kind");
    if (raw.suggestionId !== undefined && (typeof raw.suggestionId !== "string" || !/^s[1-3]$/.test(raw.suggestionId))) throw new CommanderError(400, "bad suggestionId");
    if (raw.agentId !== undefined && raw.agentId !== null && (typeof raw.agentId !== "string" || raw.agentId.length > 200)) throw new CommanderError(400, "bad agentId");
    if (typeof raw.ok !== "boolean") throw new CommanderError(400, "bad ok");
    if (raw.label !== undefined && (typeof raw.label !== "string" || raw.label.length > 80)) throw new CommanderError(400, "bad label");
    const agent = typeof raw.agentId === "string" ? this.options.listAgents().find((a) => a.id === raw.agentId) ?? null : null;
    const name = agent?.name ?? (typeof raw.agentId === "string" ? "agent" : "");
    const label = typeof raw.label === "string" ? maskText(raw.label).trim() : "";
    const verb: Record<string, [string, string]> = {
      open: ["Opened", "Couldn't open"], follow: ["Followed", "Couldn't follow"], send: ["Sent to", "Couldn't send to"],
      answer: ["Answered", "Couldn't answer"], stop: ["Stopped", "Couldn't stop"], ask: ["Asked", "Couldn't ask"],
    };
    const [yes, no] = verb[kind];
    const text = kind === "ask" ? (raw.ok ? "Asked a follow-up." : "Couldn't ask a follow-up.")
      : `${raw.ok ? yes : no} ${name}${kind === "answer" && label && raw.ok ? `: ${label}` : ""}.`;
    this.threads.note(conversationId, text);
    try { this.options.glauka?.record?.({ at: this.now(), by: "glauka", text, sid: agent?.sessionId ?? null, agent: agent?.name, project: agent?.project?.label ?? null }); } catch { /* dodatek */ }
    return { ok: true };
  }
}

/** Błąd procesu `claude`. Glauka: proces zabity po limicie czasu = 504 `model-timeout` z limitem w sekundach (aplikacja
 *  mówi, ile czekała, i zostawia prośbę w polu); reszta = 503 ze zdaniem wołającego. Planer bez zmian: 503. */
/** Zabija całą grupę procesów dziecka uruchomionego z `detached` (lider = dziecko); bez grupy = samo dziecko. */
function killGroup(child: ChildProcess): void {
  try { if (child.pid) process.kill(-child.pid, "SIGKILL"); else child.kill("SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch { /* już zakończony */ } }
}

/** `execFile` we własnej grupie procesów (brief telefonu; `execFile` nie przekazuje `detached`): limit czasu, nadmiar
 *  wyjścia i koniec lidera zabijają całe drzewo. Błąd ma kształt błędu `execFile` (`killed`, `signal`, `code`). */
function execFileGroup(bin: string, args: string[], o: { cwd: string; timeout: number; maxBuffer: number; env: NodeJS.ProcessEnv },
  done: (error: ExecFileException | null, stdout: string, stderr: string) => void): ChildProcess {
  const child = spawn(bin, args, { cwd: o.cwd, env: o.env, detached: true, stdio: ["pipe", "pipe", "pipe"] });
  const out: Buffer[] = [], err: Buffer[] = [];
  let size = 0, killed = false, finished = false;
  const kill = () => { killed = true; killGroup(child); };
  const timer = setTimeout(kill, o.timeout);
  const take = (bucket: Buffer[]) => (c: Buffer) => { size += c.length; if (size > o.maxBuffer) kill(); else bucket.push(c); };
  child.stdout?.on("data", take(out));
  child.stderr?.on("data", take(err));
  const finish = (code: number | null, sig: NodeJS.Signals | null, e?: Error) => {
    if (finished) return;
    finished = true; clearTimeout(timer); killGroup(child);
    const error = e ?? (code === 0 && !killed ? null : Object.assign(new Error(`Command failed: ${bin}`), { code: code ?? undefined, killed, signal: sig ?? undefined, cmd: bin }));
    done(error as ExecFileException | null, Buffer.concat(out).toString("utf8"), Buffer.concat(err).toString("utf8"));
  };
  child.on("error", (e) => finish(null, null, e));
  child.on("close", (code, sig) => finish(code, sig));
  return child;
}

function modelError(error: ExecFileException, timeoutMs: number, failMessage: string, glauka: boolean): CommanderError {
  if (glauka && error.killed && error.signal === "SIGKILL") {
    const s = Math.round(timeoutMs / 1000);
    return new CommanderError(504, `Glauka got no answer from the model in ${s} s. Nothing was sent.`, "model-timeout", s);
  }
  return new CommanderError(503, failMessage);
}

/** Plakietka rozmowy z modelem, który naprawdę odpowiedział: prośba o `opus`, a odpowiedział inny model = jego alias. */
function badgeLabel(base: ModelChoice, override: ModelOverride | null | undefined, used: string | null): string | null {
  const label = overrideLabel(base, override);
  if (!label) return null;
  const want = applyOverride(base, override).model;
  const got = aliasOf(used);
  return got && got !== want ? label.replace(want, got) : label;
}

/** `say` przy blokadzie polityki (gdy model próbował wysłać albo nic nie powiedział). */
function blockedSay(a: DockAgent, lang: GlaukaLang, never: boolean): string {
  if (a.bypass) return lang === "pl" ? `${a.name} działa bez pytań o zgodę, więc to polecenie wpisz sam w terminalu. Mogę go otworzyć.`
    : `${a.name} runs without permission prompts, so type that in its terminal yourself. I can open it.`;
  if (never) return lang === "pl" ? `To robisz Ty, w terminalu ${a.name}. Mogę go otworzyć.` : `You do that yourself in the ${a.name} terminal. I can open it.`;
  return lang === "pl" ? `Tego nie wyślę sama. Mogę otworzyć ${a.name}.` : `I won't send that myself. I can open ${a.name}.`;
}

/** Pytanie wiersza dla Glauki (re-eksport do testów). */
export { rowQuestionOf };
