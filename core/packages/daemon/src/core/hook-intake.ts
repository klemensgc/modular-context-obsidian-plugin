/** Przyjmowanie hooków agentów przez serwer tablicy: trasy /hook/observe,
 *  /hook/observe-lite i /hook/decide (oraz stara /api/hooks/request).
 *
 *  observe: payload → normalizeHook → SessionStore.dispatch. Nigdy nie czeka.
 *  decide:  PermissionRequest (każde narzędzie, także AskUserQuestion i ExitPlanMode) →
 *           rejestracja w ControlBridge. Trzymanie do limitu hooka wymaga dowodu, że ktoś może
 *           odpowiedzieć: widz tablicy ALBO okno w terminalu agenta (Notification permission_prompt
 *           tej sesji — Claude Code 2.1.303 wysyła ją ~6 s po pokazaniu okna). Bez żadnego z nich
 *           przez WINDOW_EVIDENCE_MS decyzja dostaje `{}` („unattended”): agent bez okna
 *           (`claude -p`, subagent w tle z shouldAvoidPermissionPrompts) czeka na hooku i nie ma
 *           komu odpowiedzieć — dostaje szybką odmowę jak przed S0, a nie 10 min ciszy.
 *           Idempotencja po kluczu hooka — ten sam hook przysłany dwa razy dołącza do otwartej
 *           decyzji i dostaje identyczną odpowiedź; po rozstrzygnięciu duplikat dostaje od razu `{}`.
 *           PreToolUse (stare instalacje: AskUserQuestion|ExitPlanMode → /hook/decide, shim
 *           MC_DESK_BOARD) = tylko obserwacja i natychmiastowe `{}` — trzymany ukrywał pytanie. Wyjątek: Bash
 *           z katalogu w folderze przewodnika (hook PreToolUse z reguł tego folderu) dostaje werdykt strażnika
 *           (guide-bash-guard.ts): odmowa albo `{}`; bez czekania na człowieka.
 *  terminal: człowiek odpowiedział w terminalu agenta — PostToolUse/PostToolUseFailure tego
 *           narzędzia (tool_use_id, a bez niego nazwa + skrót tool_input; PermissionRequest w
 *           Claude Code 2.1.303 nie niesie tool_use_id) → `{}` („terminal”). Prompt, Stop,
 *           StopFailure, SubagentStop, SessionEnd → `{}` („gone”: okna nie ma, ale nie wiadomo,
 *           kto je zamknął). Odmowa w terminalu (Esc) zrywa połączenie hooka („disconnect”).
 *  codex:   PermissionRequest Codexa (shim z `--wait`). Recenzent `auto` w pliku sesji (`codexReviewer`, monitor
 *           pliku sesji: `approvals_reviewer = "auto_review"`) → `{}` od razu, bez karty i stanu „czeka”: rozstrzyga
 *           automatyczny recenzent Codexa. Inaczej karencja CODEX_GRACE_MS bez karty; zamyka ją bez karty koniec tury,
 *           przerwanie, wykonanie narzędzia albo zerwany hak, a po niej powstaje zwykła karta (trzymanie CODEX_HOLD_MS).
 *           Odpowiedź dla Codexa to wyłącznie decyzja człowieka z karty albo `{}`; usługa niczego nie zatwierdza sama.
 *  dalej:   ten sam agent tej sesji zaczął później inne narzędzie, a jedno z dwóch (czekające albo nowe) Claude Code
 *           wykonuje wyłącznie samo (`exclusiveCall`) → `{}` („moved-on”, `movedOnEvidence`). Bez tego prośba
 *           zamknięta poza tablicą i terminalem (np. odmowa wbudowanej kontroli bezpieczeństwa Claude Code, gdy hook
 *           http nie zostaje zerwany) stała na karcie do limitu hooka, choć agent dawno pracował dalej.
 *
 *  hosted:  zadania `claude -p` z kanałem stdio (spec D1 §5.5, K0-18). Karta powstaje z
 *           `control_request can_use_tool` przez decideHosted (runner zadań), nie z hooka:
 *           PermissionRequest z hooka sesji z żywym hostem stdio (`hostedSession`) dostaje `{}` od
 *           razu (passthrough — jedna karta na pytanie). Decyzja hostowana nie ma odliczania
 *           „unattended” (widz ani dowód obrazu na module nie skracają limitu, K0-31), ma własny limit
 *           (domyślnie 30 min) i jest wyjęta spod heurystyk: wyparć reduktora (session.start, prompt,
 *           Stop, StopFailure, SubagentStop, koniec procesu z proc.sync) i zamknięcia „terminal” z
 *           PostToolUse. Zamykają ją wyłącznie: tablica (/api/respond), limit, runner (control_cancel_request,
 *           wyjście procesu — HostedDecision.settle) i zamknięcie mostka. Wywołanie zwrotne dostaje `how`;
 *           mapowanie na control_response: hostedReply(), wyjątek rejestracji: hostedErrorReply().
 *
 *  rutyny:  surowy UserPromptSubmit (`prompt`) i SessionStart z shima (`mc_env.CLAUDE_CODE_ENTRYPOINT`,
 *           `source`) z /hook/observe — tylko Claude, nigdy z trasy lite — idą do callbacków
 *           `onPrompt`/`onSessionStart` (bramka sesji rutyn, spec D2 §3.1, §3.6; WP1-E3) po normalizeHook,
 *           w try/catch: ich błąd nie zmienia odpowiedzi, stanu ani decyzji. `SessionRec` bez nowych pól.
 *
 *  liczniki: `stats.shim` / `stats.http` (`observed`, `lastAt`, przy http `unknownSids`) — sygnał życia shima
 *           dla `dockd hooks status` przez `/api/health` (spec D5 v2 §9.3, WP1-C8); kanał po znaczniku shima
 *           (jak bramka sesji, K0-25d), sesje tylko jako identyfikatory w zbiorze ≤ SEEN_SIDS_MAX.
 *
 *  Poufność: tool_input służy tylko do klucza (skrót sha1), do treści decyzji w mostku
 *  i do porównania w pamięci przy zamknięciu w terminalu (PostToolUse, także z trasy lite);
 *  do stanu i do liczników trafiają wyłącznie nazwy i identyfikatory. Jawny wyjątek (spec D2 §3.5):
 *  pierwsze polecenie interaktywnej sesji trafia do `history.jsonl` wyłącznie gdy
 *  `routines.enabled === true` — przez `onPrompt`; `SessionRec` i zdarzenia nadal bez treści. */
import { createHash, randomUUID } from "node:crypto";
import type { ControlBridge, SettleHow } from "./control-bridge";
import { autoReadAllowOutput, autoReadPrecheck, autoReadVerdict, type AutoReadEnv } from "./read-auto-approve";
import { guideBashCandidate, guideBashVerdict, guideDenyOutput, guidePreToolDenyOutput, type GuideGuardEnv } from "./guide-bash-guard";
import { AGENT_HOOK_PIDS, type AgentTurns, type HookPids } from "./agent-verdict";
import { BridgeError } from "./control-bridge";
import { normalizeHook, type HookMeta } from "../hooks-ingest";
import type { SessionStore } from "../session-store";
import type { AgentEvent, AgentKind } from "../state";

/** Okno, w którym duplikat rozstrzygniętej decyzji dostaje od razu `{}`. */
export const DECIDE_DEDUPE_MS = 60_000;
/** To samo dla klucza z treści (PermissionRequest bez tool_use_id): duplikat tej samej dostawy
 *  (shim + hook http) przychodzi w milisekundach, a to samo polecenie wywołane ponownie po chwili
 *  (np. `npm test` po poprawce) to NOWA decyzja i musi trafić na tablicę. */
export const HASH_DEDUPE_MS = 1_000;
/** Ile decyzja czeka bez widza tablicy na dowód okna w terminalu (Notification permission_prompt;
 *  sonda S0: przychodzi ~6 s po PermissionRequest). Potem `{}` („unattended”). */
export const WINDOW_EVIDENCE_MS = 15_000;
/** Ile usługa trzyma zgodę Codexa (synchroniczny PermissionRequest z `--wait`), zanim odda `{}`. Codex pokazuje
 *  własne pytanie w terminalu dopiero po wyniku haka, więc trzymamy krótko i tylko wtedy, gdy kartę ktoś może zobaczyć
 *  (`codexAudience`); shim czeka dłużej (`WAIT_MS` w dock-hook.ts), a limit haka w Codexie jest jeszcze dłuższy
 *  (`CODEX_WAIT_TIMEOUT`). */
export const CODEX_HOLD_MS = 15_000;
/** Karencja zgody Codexa, zanim powstanie karta i stan „czeka na Ciebie”. Codex z automatycznym recenzentem
 *  (`approvals_reviewer = "auto_review"`) też wywołuje hak PermissionRequest, choć człowieka nie zapyta; znak recenzenta
 *  czyta monitor pliku sesji (`codexReviewer`, odczyt co 1 s). Przez karencję: monitor zdąży przeczytać plik sesji po
 *  pełnym cyklu odczytu (1 s + odczyt), a koniec tury, przerwanie, wykonanie narzędzia albo zerwany hak zamykają prośbę
 *  bez karty. Prawdziwe pytanie traci 2 s z widoczności karty; trzymanie liczy się od pokazania karty, więc Codex czeka
 *  najwyżej CODEX_GRACE_MS + CODEX_HOLD_MS (mniej niż `WAIT_MS` shima i limit haka). Sesji Claude Code nie dotyczy. */
export const CODEX_GRACE_MS = 2_000;
/** Domyślny limit decyzji hostowanej (`tasks.decisionTimeoutMin` = 30, spec D1-14); mostek przycina
 *  podaną wartość do 60 s … 2 h. */
export const HOSTED_TIMEOUT_MS = 30 * 60_000;
/** Notyfikacje Claude Code, które dowodzą, że okno decyzji jest pokazane w terminalu. */
const WINDOW_NOTIFICATIONS = new Set(["permission_prompt"]);
const MAX_SETTLED_KEYS = 4096;
/** Narzędzia-dialogi: ich tool_input po odpowiedzi różni się od żądania (answers), a PostToolUse
 *  ExitPlanMode bywa bez tool_input — dopasowanie zamknięcia w terminalu po samej nazwie. */
const DIALOG_TOOLS = new Set(["AskUserQuestion", "ExitPlanMode"]);
/* Wyparcia z reduktora (prompt, Stop, StopFailure, SubagentStop, koniec sesji/procesu) zamykają
 * decyzję jako „gone”: okna nie ma, ale to nie dowód, że odpowiedział człowiek. Notification
 * idle_prompt celowo NIE zamyka: sonda S0 (Claude Code 2.1.303) — przy otwartym oknie zgody przez
 * 70 s przyszło tylko permission_prompt, a odmowę w terminalu (Esc) widać od razu jako zerwany hook.
 * Decyzji hostowanych (hostedIds) wyparcia nie dotyczą: zgadują odpowiedź w terminalu, a zadanie
 * `claude -p` terminala nie ma (D1-31). */
const LITE_FIELDS = ["session_id", "hook_event_name", "tool_name", "tool_use_id"] as const;
/** Zdarzenia sesji Codexa, po których prośba w karencji już na nikogo nie czeka (Codex poszedł dalej albo skończył). */
const CODEX_GRACE_ENDS = new Set<AgentEvent["kind"]>(["tool.post", "codex.stop", "stop", "stop.failure", "codex.interrupt",
  "session.end", "session.start", "prompt"]);
/** Zdarzenia, po których okno pytania oddanego bez odpowiedzi (`ControlBridge.terminalAsk`) na pewno już nie stoi:
 *  nowe polecenie, koniec tury, koniec albo nowy start sesji. */
const TERMINAL_ASK_ENDS = new Set(["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd", "SessionStart"]);
/** Zapas na dowód „agent poszedł dalej”: późniejsze narzędzie musi zacząć się co najmniej tyle po prośbie (opóźnienie
 *  dostawy hooka, narzędzia jednej partii startujące razem). Następne narzędzie po odmowie wymaga odpowiedzi modelu,
 *  czyli kilku sekund. */
export const MOVED_ON_MARGIN_MS = 2_000;
/** Narzędzia Claude Code, które zawsze zmieniają stan, więc nigdy nie biegną równolegle z innym narzędziem tego agenta. */
const EXCLUSIVE_TOOLS = new Set(["Edit", "Write", "MultiEdit", "NotebookEdit"]);
/** Pierwsze słowa poleceń Bash, które Claude Code MOŻE uznać za tylko-do-odczytu (wtedy biegną równolegle). Celowo
 *  nadzbiór: słowo spoza listy na pewno nie jest tylko-do-odczytu; wątpliwe (git, npm, gh…) są na liście, bo część ich
 *  podpoleceń bywa tylko-do-odczytu. Pomyłka w stronę listy kosztuje tylko utracony dowód, nigdy zamkniętą prośbę. */
const MAYBE_READ_ONLY = new Set([
  "ls", "cat", "head", "tail", "less", "more", "grep", "egrep", "fgrep", "rg", "ag", "find", "fd", "wc", "echo", "printf",
  "pwd", "which", "whereis", "type", "command", "file", "stat", "du", "df", "tree", "diff", "cmp", "comm", "sort", "uniq",
  "cut", "tr", "nl", "fold", "fmt", "paste", "join", "column", "expand", "unexpand", "rev", "tac", "seq", "date", "cal",
  "env", "printenv", "whoami", "id", "groups", "uname", "hostname", "uptime", "ps", "pgrep", "top", "lsof", "jq", "yq",
  "sed", "awk", "xargs", "basename", "dirname", "realpath", "readlink", "test", "[", "true", "false", "od", "xxd",
  "hexdump", "strings", "md5", "md5sum", "shasum", "sha1sum", "sha256sum", "cksum", "man", "help", "info", "history",
  "cd", "sleep", "time", "git", "gh", "npm", "npx", "yarn", "pnpm", "node", "bun", "deno", "python", "python3", "pip",
  "pip3", "uv", "cargo", "go", "swift", "docker", "kubectl", "brew", "curl", "wget", "mdfind", "mdls", "plutil",
  "defaults", "sw_vers", "system_profiler", "launchctl", "log", "otool", "nm", "codesign", "spctl", "security",
  // Słowa składni powłoki: same nie rozstrzygają.
  "!", "[[", "]]", ":", ".", "source", "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done",
  "case", "esac", "in", "select", "function",
]);

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

/** Wywołanie, którego Claude Code na pewno nie wykonuje równolegle z innym narzędziem tego samego agenta (narzędzie
 *  zmieniające stan albo polecenie Bash, którego co najmniej jeden człon zaczyna się słowem spoza `MAYBE_READ_ONLY`).
 *  Niepewne = false: cudzysłowy niedomknięte, podstawienia `$(…)`, odwrócone apostrofy, heredoc i ukośniki wsteczne. */
export function exclusiveCall(tool: unknown, input: unknown): boolean {
  if (typeof tool !== "string") return false;
  if (EXCLUSIVE_TOOLS.has(tool)) return true;
  if (tool !== "Bash" || !isObj(input) || typeof input.command !== "string") return false;
  const command = input.command;
  if (/[`\\]|\$\(|<</.test(command)) return false;
  // Treść w cudzysłowach nie dzieli poleceń; niedomknięty cudzysłów = niepewne.
  // Przekierowania deskryptorów (`2>&1`, `&>`) nie dzielą poleceń.
  const bare = command.replace(/'[^']*'|"[^"]*"/g, "Q").replace(/\d*>&\d*-?|&>>?/g, " > ");
  if (/['"]/.test(bare)) return false;
  for (const segment of bare.split(/&&|\|\||[;|&\n(){}]/)) {
    const words = segment.trim().split(/\s+/).filter(Boolean);
    // Przypisania przed poleceniem (`A=1 cmd`) i człon z samych przypisań nie rozstrzygają.
    while (words.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[0]!)) words.shift();
    const first = words[0];
    if (!first) continue;
    const name = first.slice(first.lastIndexOf("/") + 1);
    if (!MAYBE_READ_ONLY.has(name)) return true;
  }
  return false;
}

export interface HookTerminal {
  mcTerminalId: string | null;
  termSessionId: string | null;
  termProgram: string | null;
}

export interface HookStats {
  /** Zdarzenia observe przyjęte do stanu (normalizeHook ≠ null). */
  observed: number;
  /** Żądania decide obsłużone odpowiedzią 200 (decyzja, dołączenie albo `{}`). */
  decided: number;
  /** Ostatni odebrany hook (ms) — także odrzucony. */
  lastAt: number | null;
  /** Hooki odrzucone: zły JSON, nieznane zdarzenie, za duże ciało, brak nagłówka, błąd walidacji decide. */
  rejected: number;
  /** PermissionRequest z hooka sesji zadania z żywym hostem stdio → `{}` od razu (karta z kanału stdio). */
  passthrough: number;
  /** Decyzje hostowane przyjęte przez decideHosted (kanał stdio, nie hook — poza `decided` i `lastAt`). */
  hosted: number;
  /** Sygnał życia shima (spec D5 v2 D5-20, §9.3; K0-15): zdarzenia observe z ciałem od shima (`mc_agent` +
   *  `mc_pid`/`mc_tty`, ten sam znacznik co bramka sesji, K0-25d) przyjęte do stanu. Launcher kończy się
   *  zawsze kodem 0, więc martwy node w launcherze widać wyłącznie po tym, że tu nic nie przychodzi. */
  shim: HookChannelStats;
  /** Zdarzenia observe z hooków http (bez znacznika shima; także trasa lite) przyjęte do stanu. */
  http: HookChannelStats & {
    /** Sesje, które pierwszy raz od startu demona przyszły przez http, a demon ich nie znał (ani ze stanu
     *  odtworzonego z `state.json`, ani z wcześniejszego zdarzenia). Przy działającym shimie nowa sesja zaczyna
     *  się od `SessionStart` z shima, więc licznik > 0 przy `shim.observed === 0` = ostrzeżenie `shim-silent`. */
    unknownSids: number;
  };
}

/** Liczniki jednego kanału hooków (`HookStats.shim`, `HookStats.http`). */
export interface HookChannelStats {
  observed: number;
  /** Ostatnie przyjęte zdarzenie tego kanału (ms); `null` przed pierwszym. */
  lastAt: number | null;
}

/** Ile identyfikatorów sesji pamięta licznik `unknownSids` (najstarsze wypadają). */
export const SEEN_SIDS_MAX = 1000;

type Waiter = (output: object, how: SettleHow) => void;

interface OpenDecision {
  key: string;
  sid: string;
  agent: AgentKind;
  requestId: string;
  cancel: () => void;
  waiters: Set<Waiter>;
  /** Odliczanie WINDOW_EVIDENCE_MS do `{}`, gdy nikt nie patrzy, a terminal nie potwierdził okna; dla zgody Codexa
   *  odliczanie CODEX_HOLD_MS do `{}` (Codex zapyta wtedy w swoim terminalu). */
  probation: ReturnType<typeof setTimeout> | null;
  /** Decyzja hostowana (decideHosted): bez odliczania, poza wyparciami i zamknięciem „terminal”. */
  hosted: boolean;
}

/** Prośba o zgodę Codexa w karencji (`CODEX_GRACE_MS`): jeszcze bez karty, decyzji w mostku i stanu „czeka”.
 *  `card`: hak czeka na odpowiedź (karta po karencji); bez niej hak dostał już `{}` i po karencji powstaje tylko stan
 *  „czeka w Codexie”. */
interface CodexGrace {
  key: string;
  sid: string;
  /** `tool_use_id` prośby (≤256 znaków) albo `null`: tylko `PostToolUse` z tym samym id zamyka karencję. */
  toolUseId: string | null;
  waiters: Set<Waiter>;
  timer: ReturnType<typeof setTimeout> | null;
  card: boolean;
  show: () => void;
}

/** Surowy `UserPromptSubmit` dla bramki rutyn (spec D2 §3.1): `sid` po walidacji `normalizeHook`,
 *  `cwd` z ciała hooka (napis bez znaków sterujących, ≤8192, inaczej `null`), `text` = `raw.prompt`
 *  bez zmian. Jedyna droga, którą treść promptu opuszcza `HookIntake`. */
export interface HookPrompt {
  at: number;
  sid: string;
  cwd: string | null;
  text: string;
  /** Dostawca (WP-GLAUKA-ROZMOWA §2.3): `codex` tylko do dziennika Glauki — rutyny biorą wyłącznie Claude. Brak = claude. */
  agent?: AgentKind;
}

/** `SessionStart` przez shim (znacznik shima: `mc_agent` i `mc_pid`/`mc_tty`, K0-25a — hook http ich nie
 *  ma). `source` = surowe pole (≤32 znaki, bez domyślnego `startup` z `normalizeHook`), `entrypoint` =
 *  `mc_env.CLAUDE_CODE_ENTRYPOINT` (K0-15, ≤64 znaki) albo `null`, `transcriptPath` jak `cwd`. */
export interface HookSessionStart {
  at: number;
  sid: string;
  source: string | null;
  entrypoint: string | null;
  transcriptPath: string | null;
}

export interface HookIntakeOptions {
  /** Ktoś ma tablicę otwartą (lease widza). Brak = nikt (testy, demon bez strony). */
  viewerActive?: () => boolean;
  /** Nadpisanie WINDOW_EVIDENCE_MS (testy). */
  windowEvidenceMs?: number;
  /** Nadpisanie CODEX_HOLD_MS (testy). */
  codexHoldMs?: number;
  /** Nadpisanie CODEX_GRACE_MS (testy). */
  codexGraceMs?: number;
  /** Ktoś może zobaczyć kartę zgody Codexa: widz tablicy albo podłączona aplikacja z widgetem (odczyt listy agentów),
   *  także bez rozłożonej karty. Brak = `viewerActive`. */
  codexAudience?: () => boolean;
  /** Sesja zadania z żywym hostem stdio (`tasks.hostedLive(sid)`): jej PermissionRequest z hooka
   *  dostaje `{}` od razu, bo kartę daje kanał stdio. Brak = żadna sesja (dzisiejsze zachowanie). */
  hostedSession?: (sid: string) => boolean;
  /** Rutyny (spec D2 §3.1): `UserPromptSubmit` z /hook/observe (nie lite), tylko Claude, gdy `prompt`
   *  jest napisem. Wyjątek nie przerywa observe. */
  onPrompt?: (p: HookPrompt) => void;
  /** Rutyny: `SessionStart` Claude'a przez shim (bez znacznika shima — np. hook http — nic). */
  onSessionStart?: (s: HookSessionStart) => void;
  /** Przełącznik „Approve file reads automatically” (read-auto-approve.ts). Brak albo wyjątek = wyłączony. */
  autoApproveReads?: () => boolean;
  /** Dom i rozwijanie dowiązań dla reguły czytania (testy). Brak = prawdziwy dysk. */
  autoReadEnv?: Omit<AutoReadEnv, "enabled">;
  /** Dom i rozwijanie dowiązań dla strażnika folderu przewodnika (guide-bash-guard.ts; testy). Brak = prawdziwy dysk. */
  guideEnv?: GuideGuardEnv;
  /** Proces, który uruchomił hook → sesja (polecenie `modularos`, agent-verdict.ts). Brak = wspólne `AGENT_HOOK_PIDS`. */
  hookPids?: Pick<HookPids, "note">;
  /** Tury sesji polecenia `modularos` (agent-verdict.ts), subskrybujące magazyn sesji. Magazyn rozgłasza zdarzenie
   *  tylko przy zmianie stanu, więc zdarzenie, które stanu nie zmienia (np. drugie zdarzenie sesji w tej samej
   *  milisekundzie), idzie do tur stąd: każde dochodzi do nich raz. Tu też trafia poręczenie promptu. Brak = nic. */
  turns?: Pick<AgentTurns, "vouchEvent" | "onEvent">;
}

/** Uchwyt decyzji hostowanej dla runnera zadań. */
export interface HostedDecision {
  requestId: string;
  /** Zamknięcie bez odpowiedzi tablicy (control_cancel_request, wyjście procesu → "gone"); `finish`
   *  dostaje `{}` i podany `how`. Idempotentne: po rozstrzygnięciu nic nie robi. */
  settle(how?: SettleHow): void;
}

/** Odpowiedź dla CLI na `can_use_tool` (pole `response` w `control_response` typu success). */
export type HostedPermission =
  | { behavior: "allow"; updatedInput: Record<string, unknown> }
  | { behavior: "deny"; message: string; interrupt?: true };

/** Co runner robi po zamknięciu decyzji hostowanej (D1-15, K0-18). `response: null` = bez zapisu
 *  na stdin (CLI poszedł dalej albo czeka — rozstrzyga limit zadania); `stop` = potem zatrzymanie
 *  zadania; `endClass` = klasa zakończenia zadania, gdy to zamknięcie je kończy. Nigdy zgoda bez
 *  jawnego „allow” z tablicy. */
export interface HostedReply {
  response: HostedPermission | null;
  stop: boolean;
  endClass: "no-answer" | "daemon-exit" | null;
}

/** Klasa wyjątku decideHosted do audytu (D1-32): `plan-missing`, `bridge-<status>` albo `bridge-error`. */
export type HostedErrorClass = "plan-missing" | `bridge-${number}` | "bridge-error";

const HOSTED_DENY_DEFAULT = "Użytkownik odmówił na tablicy agentów.";
const HOSTED_CLOSED = "Tablica agentów została zamknięta przed odpowiedzią. Zakończ pracę i opisz, na co czekasz.";
const HOSTED_PLAN_MISSING = "Tablica nie może pokazać planu (brak treści planu). Zakończ pracę i wypisz plan w odpowiedzi; właściciel odpowie przez »Kontynuuj«.";
const HOSTED_REFUSED = "Tablica nie mogła przyjąć tego pytania. Zakończ pracę i opisz, na co czekasz.";

const minutes = (ms: number) => Math.max(1, Math.round(ms / 60_000));

/** Mapowanie zamknięcia decyzji hostowanej na odpowiedź dla CLI (spec D1 §5.5 pkt 5, D1-15):
 *  board → allow (`updatedInput` z tablicy albo wejście żądania) / deny z komunikatem;
 *  timeout → deny + interrupt, zadanie `no-answer`; closed/released → deny + interrupt, potem stop
 *  zadania (`daemon-exit`); gone/terminal/disconnect/unattended → bez zapisu na stdin. */
export function hostedReply(output: object, how: SettleHow, ctx: { input: Record<string, unknown>; timeoutMs: number }): HostedReply {
  switch (how) {
    case "board": {
      const hso = obj(output) && obj(output.hookSpecificOutput) ? output.hookSpecificOutput : null;
      const decision = hso && obj(hso.decision) ? hso.decision : null;
      if (decision?.behavior === "allow") {
        const updatedInput = obj(decision.updatedInput) ? decision.updatedInput : ctx.input;
        return { response: { behavior: "allow", updatedInput }, stop: false, endClass: null };
      }
      // Odmowa albo zniekształcona odpowiedź: zawsze odmowa (fail-closed).
      const message = typeof decision?.message === "string" && decision.message ? decision.message : HOSTED_DENY_DEFAULT;
      return { response: { behavior: "deny", message }, stop: false, endClass: null };
    }
    case "timeout":
      return { response: { behavior: "deny", interrupt: true,
        message: `Brak odpowiedzi na tablicy przez ${minutes(ctx.timeoutMs)} min. Zakończ pracę i opisz, na co czekasz.` },
      stop: false, endClass: "no-answer" };
    case "closed":
    case "released":
      return { response: { behavior: "deny", message: HOSTED_CLOSED, interrupt: true }, stop: true, endClass: "daemon-exit" };
    case "gone":
    case "moved-on":
    case "terminal":
    case "disconnect":
    case "unattended":
      return { response: null, stop: false, endClass: null };
  }
}

/** Wyjątek decideHosted → natychmiastowa odmowa dla CLI i klasa do audytu (D1-32). Komunikat dla
 *  agenta jest stały — treść błędu (może zawierać fragment wejścia) nie wychodzi poza demona. */
export function hostedErrorReply(error: unknown): { errorClass: HostedErrorClass; response: { behavior: "deny"; message: string } } {
  if (error instanceof BridgeError && error.code === "plan-missing") {
    return { errorClass: "plan-missing", response: { behavior: "deny", message: HOSTED_PLAN_MISSING } };
  }
  const errorClass: HostedErrorClass = error instanceof BridgeError ? `bridge-${error.status}` : "bridge-error";
  return { errorClass, response: { behavior: "deny", message: HOSTED_REFUSED } };
}

function obj(v: unknown): v is Record<string, unknown> {
  return !!v && typeof v === "object" && !Array.isArray(v);
}

/** JSON z posortowanymi kluczami (na każdym poziomie) — kanoniczna postać tool_input. */
export function canonicalJson(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonicalJson).join(",")}]`;
  if (obj(v)) return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(v[k])}`).join(",")}}`;
  return JSON.stringify(v) ?? "null";
}

/** Klucz idempotencji: tool_use_id (PreToolUse), a bez niego (PermissionRequest)
 *  sha1(session_id|agent_id|tool_name|kanoniczny tool_input). agent_id rozdziela
 *  subagenty tej samej sesji (spójnie z kluczem `recent` w mostku). */
export function decisionKey(raw: Record<string, unknown>): string | null {
  const sid = raw.session_id;
  const tool = raw.tool_name;
  if (typeof sid !== "string" || !sid || typeof tool !== "string" || !tool) return null;
  const agentId = typeof raw.agent_id === "string" ? raw.agent_id : "";
  if (typeof raw.tool_use_id === "string" && raw.tool_use_id) return `tu:${sid}:${agentId}:${raw.tool_use_id}`;
  return "h:" + createHash("sha1").update(`${sid}|${agentId}|${tool}|${canonicalJson(raw.tool_input)}`).digest("hex");
}

const headerValue = (v: unknown): string | null => {
  const s = Array.isArray(v) ? v[0] : v;
  return typeof s === "string" && s.trim() ? s.trim() : null;
};

/** Terminal z nagłówków X-MC-*; pusty nagłówek (nieustawiona zmienna w hooku http) = null. */
export function terminalFromHeaders(headers: Record<string, unknown>): HookTerminal {
  return {
    mcTerminalId: headerValue(headers["x-mc-terminal"]),
    termSessionId: headerValue(headers["x-mc-term-session"]),
    termProgram: headerValue(headers["x-mc-term-program"]),
  };
}

/** Nagłówki mają pierwszeństwo; brakujące pola uzupełnia mc_env z shima. */
function terminalOf(raw: Record<string, unknown>, headers: HookTerminal): HookTerminal {
  const env = obj(raw.mc_env) ? raw.mc_env : {};
  const pick = (h: string | null, v: unknown) => h ?? (typeof v === "string" && v.trim() ? v.trim() : null);
  return {
    mcTerminalId: pick(headers.mcTerminalId, env.MC_TERMINAL_ID),
    termSessionId: pick(headers.termSessionId, env.TERM_SESSION_ID),
    termProgram: pick(headers.termProgram, env.TERM_PROGRAM),
  };
}

const agentOf = (raw: Record<string, unknown>): AgentKind => (raw.mc_agent === "codex" ? "codex" : "claude");

/** Napis 1…max znaków bez znaków sterujących, bez przycinania (ucięta wartość byłaby fałszywa); inaczej null. */
function exactText(v: unknown, max: number): string | null {
  // eslint-disable-next-line no-control-regex
  return typeof v === "string" && v.length > 0 && v.length <= max && !/[\u0000-\u001f\u007f]/.test(v) ? v : null;
}

/** Ciało od shima (`dock-hook --observe`): `mc_agent` oraz `mc_pid` albo `mc_tty` (K0-25a). */
function fromShim(raw: Record<string, unknown>): boolean {
  return typeof raw.mc_agent === "string"
    && (Number.isSafeInteger(raw.mc_pid) || (typeof raw.mc_tty === "string" && raw.mc_tty !== ""));
}

export class HookIntake {
  readonly stats: HookStats = {
    observed: 0, decided: 0, lastAt: null, rejected: 0, passthrough: 0, hosted: 0,
    shim: { observed: 0, lastAt: null }, http: { observed: 0, lastAt: null, unknownSids: 0 },
  };
  /** Sesje widziane przez observe od startu (shim i http; ≤ SEEN_SIDS_MAX, kolejność wstawienia). */
  private readonly seenSids = new Set<string>();
  private readonly open = new Map<string, OpenDecision>();
  /** Prośby Codexa w karencji, po kluczu decyzji. */
  private readonly graced = new Map<string, CodexGrace>();
  private readonly settled = new Map<string, number>();
  /** requestId otwartych decyzji hostowanych — pomijane przez wyparcia reduktora. */
  private readonly hostedIds = new Set<string>();
  private readonly unsubscribe: (() => void) | null;
  private readonly viewerActive: () => boolean;
  private readonly hostedSession: (sid: string) => boolean;
  private readonly windowEvidenceMs: number;
  private readonly codexHoldMs: number;
  private readonly codexGraceMs: number;
  private readonly codexAudience: () => boolean;
  private readonly onPrompt: ((p: HookPrompt) => void) | null;
  private readonly onSessionStart: ((s: HookSessionStart) => void) | null;
  private readonly autoApproveReads: () => boolean;
  private readonly autoReadEnv: Omit<AutoReadEnv, "enabled">;
  private readonly guideEnv: GuideGuardEnv;
  private readonly hookPids: Pick<HookPids, "note">;
  private readonly turns: Pick<AgentTurns, "vouchEvent" | "onEvent"> | null;

  constructor(private readonly bridge: ControlBridge, private readonly sessions: SessionStore | null,
    private readonly now: () => number = Date.now, options: HookIntakeOptions = {}) {
    this.viewerActive = () => { try { return options.viewerActive?.() === true; } catch { return false; } };
    this.hostedSession = (sid) => { try { return options.hostedSession?.(sid) === true; } catch { return false; } };
    this.windowEvidenceMs = options.windowEvidenceMs ?? WINDOW_EVIDENCE_MS;
    this.codexHoldMs = options.codexHoldMs ?? CODEX_HOLD_MS;
    this.codexGraceMs = options.codexGraceMs ?? CODEX_GRACE_MS;
    this.codexAudience = () => {
      try { return options.codexAudience ? options.codexAudience() === true : this.viewerActive(); } catch { return false; }
    };
    this.onPrompt = options.onPrompt ?? null;
    this.onSessionStart = options.onSessionStart ?? null;
    this.autoApproveReads = () => { try { return options.autoApproveReads?.() === true; } catch { return false; } };
    this.autoReadEnv = options.autoReadEnv ?? {};
    this.guideEnv = options.guideEnv ?? {};
    this.hookPids = options.hookPids ?? AGENT_HOOK_PIDS;
    this.turns = options.turns ?? null;
    // Każde wyparcie z reduktora (prompt, Stop, koniec sesji/procesu — także z dispatchy
    // spoza serwera) rozstrzyga decyzję pustą odpowiedzią — poza hostowanymi.
    this.unsubscribe = sessions
      ? sessions.onChange((_state, info) => this.supersede(info.superseded))
      : null;
  }

  /** Wyparcia z reduktora → „gone”; decyzje hostowane zostają (D1-31). settle jest idempotentny. */
  private supersede(ids: readonly string[]): void {
    for (const id of ids) if (!this.hostedIds.has(id)) this.bridge.settle(id, {}, "gone");
  }

  close(): void {
    this.unsubscribe?.();
    for (const entry of this.open.values()) this.stopProbation(entry);
    for (const g of this.graced.values()) if (g.timer) clearTimeout(g.timer);
  }

  /** Liczy odrzucenie zanim ciało zostało przeczytane (nagłówki, rozmiar). */
  reject(): void {
    this.stats.lastAt = this.now();
    this.stats.rejected++;
  }

  /** Wynik: czy magazyn sesji zmienił stan (i rozgłosił zdarzenie subskrybentom). */
  dispatch(ev: AgentEvent): boolean {
    if (this.graced.size && CODEX_GRACE_ENDS.has(ev.kind)) this.endCodexGrace(ev);
    // Okno decyzji pokazane w terminalu: decyzje tej sesji czekają do limitu hooka.
    if (ev.kind === "notification" && WINDOW_NOTIFICATIONS.has(ev.type)) {
      // Zgoda Codexa ma własny limit trzymania (CODEX_HOLD_MS), którego notyfikacja nie wydłuża.
      for (const entry of this.open.values()) if (entry.sid === ev.sid && entry.agent !== "codex") this.stopProbation(entry);
    }
    const result = this.sessions?.dispatch(ev);
    // Zdarzenie bez zmiany stanu nie doszło do tur przez subskrypcję magazynu.
    if (!result?.changed && this.turns) { try { this.turns.onEvent(ev); } catch { /* tury są dodatkiem */ } }
    if (!result) return false;
    // onChange zwykle już je rozstrzygnął; settle jest idempotentny.
    this.supersede(result.superseded);
    return result.changed;
  }

  /** Kto rozstrzyga prośby tej sesji Codexa (monitor pliku sesji); null = nieznane. */
  private codexReviewer(sid: string): "user" | "auto" | null {
    try {
      const rec = this.sessions && Object.prototype.hasOwnProperty.call(this.sessions.state.sessions, sid) ? this.sessions.state.sessions[sid] : null;
      return rec?.agent === "codex" ? rec.codexReviewer ?? null : null;
    } catch { return null; }
  }

  /** Prośba Codexa rozstrzygnięta bez człowieka (wykonanie TEGO wywołania, koniec tury, przerwanie, nowa sesja albo
   *  polecenie): karencja kończy się bez karty i bez stanu „czeka”; czekający hak dostaje `{}`. Wykonanie narzędzia
   *  zamyka prośbę tylko przy równym `tool_use_id` po obu stronach: sama nazwa narzędzia nie odróżnia równoległych
   *  wywołań (inne `Bash` kończy się, a to czeka na człowieka), więc gdy któraś strona nie ma id, karta przychodzi
   *  po karencji. */
  private endCodexGrace(ev: AgentEvent): void {
    if (!("sid" in ev) || !("agent" in ev) || ev.agent !== "codex") return;
    for (const g of [...this.graced.values()]) {
      if (g.sid !== ev.sid) continue;
      if (ev.kind === "tool.post" && !(g.toolUseId && ev.toolUseId && ev.toolUseId === g.toolUseId)) continue;
      this.dropGrace(g, true);
    }
  }

  /** Koniec karencji bez karty i bez stanu „czeka”: `{}` dla czekających (z `answered`). */
  private dropGrace(g: CodexGrace, answered: boolean): void {
    if (this.graced.get(g.key) !== g) return;
    this.graced.delete(g.key);
    if (g.timer) clearTimeout(g.timer);
    g.timer = null;
    const waiters = [...g.waiters];
    g.waiters.clear();
    if (!answered) return;
    for (const w of waiters) { try { w({}, "gone"); } catch { /* czekający nie zmienia wyniku */ } }
  }

  /** Karencja zgody Codexa: po CODEX_GRACE_MS karta (albo sam stan), chyba że w międzyczasie prośbę rozstrzygnął Codex
   *  (recenzent `auto` w pliku sesji, zdarzenie z CODEX_GRACE_ENDS, zerwany hak). */
  private startGrace(key: string, raw: Record<string, unknown>, card: boolean, show: () => void, finish?: Waiter): CodexGrace {
    const id = raw.tool_use_id;
    const g: CodexGrace = { key, sid: String(raw.session_id), toolUseId: typeof id === "string" && id && id.length <= 256 ? id : null,
      waiters: new Set(finish ? [finish] : []), timer: null, card, show };
    this.graced.set(key, g);
    g.timer = setTimeout(() => {
      g.timer = null;
      if (this.graced.get(key) !== g) return;
      if (this.codexReviewer(g.sid) === "auto" || (card && !g.waiters.size)) { this.dropGrace(g, true); return; }
      this.graced.delete(key);
      g.show();
    }, this.codexGraceMs);
    g.timer.unref?.();
    return g;
  }

  private stopProbation(entry: OpenDecision): void {
    if (entry.probation) clearTimeout(entry.probation);
    entry.probation = null;
  }

  /** Koniec odliczania bez dowodu okna: widz tablicy teraz → trzymamy dalej (ktoś odpowie);
   *  nikt → `{}`, agent bez okna nie czeka 10 min. */
  private endProbation(entry: OpenDecision): void {
    entry.probation = null;
    if (this.open.get(entry.key) !== entry || this.viewerActive()) return;
    this.bridge.settle(entry.requestId, {}, "unattended");
  }

  /** Koniec trzymania zgody Codexa bez odpowiedzi z karty: `{}` (limit), Codex pokazuje pytanie w terminalu. */
  private endCodexHold(entry: OpenDecision): void {
    entry.probation = null;
    if (this.open.get(entry.key) !== entry) return;
    this.bridge.settle(entry.requestId, {}, "timeout");
  }

  /** PostToolUse/PostToolUseFailure z surowego payloadu (przed przycięciem do pól lite): narzędzie
   *  z otwartą decyzją wykonało się albo upadło, czyli człowiek odpowiedział w terminalu. Dopasowanie:
   *  ta sama sesja i subagent, ta sama nazwa; tool_use_id, gdy znają go obie strony; bez niego
   *  narzędzia-dialogi po nazwie, pozostałe po kanonicznym tool_input (równoległe wywołanie tego
   *  samego narzędzia z innym wejściem nie zamyka cudzej decyzji). */
  private settleAnsweredInTerminal(raw: Record<string, unknown>): void {
    const event = raw.hook_event_name;
    if (event !== "PostToolUse" && event !== "PostToolUseFailure") return;
    const sid = raw.session_id, tool = raw.tool_name;
    if (typeof sid !== "string" || typeof tool !== "string") return;
    const agentId = typeof raw.agent_id === "string" && raw.agent_id ? raw.agent_id : null;
    const toolUseId = typeof raw.tool_use_id === "string" && raw.tool_use_id ? raw.tool_use_id : null;
    let inputKey: string | null = null;
    for (const open of this.bridge.openFor(sid)) {
      // Decyzja hostowana nie ma okna w terminalu: PostToolUse tego narzędzia jej nie zamyka (D1-31).
      if (open.hosted) continue;
      if (open.tool !== tool || (open.agentId || null) !== agentId) continue;
      let hit: boolean;
      if (open.toolUseId && toolUseId) hit = open.toolUseId === toolUseId;
      else if (DIALOG_TOOLS.has(tool)) hit = true;
      else {
        inputKey ??= obj(raw.tool_input) ? canonicalJson(raw.tool_input) : "";
        hit = inputKey !== "" && inputKey === canonicalJson(open.toolInput);
      }
      if (hit) this.bridge.settle(open.requestId, {}, "terminal");
    }
  }

  /** Dowód, że agent przestał czekać na prośbę (zgodę albo pytanie): ten sam (sub)agent tej sesji ZACZĄŁ później
   *  inne wywołanie — PreToolUse (start = przyjęcie), PostToolUse/PostToolUseFailure (start = przyjęcie − `duration_ms`;
   *  bez `duration_ms` dowodu nie ma) albo nowy PermissionRequest (start = przyjęcie). Claude Code wykonuje narzędzie
   *  zmieniające stan wyłącznie samo: gdy czekające albo nowe wywołanie jest takie (`exclusiveCall`), a nowe zaczęło
   *  się ≥ MOVED_ON_MARGIN_MS po prośbie, czekające już nie biegnie, więc jego okna zgody nie ma.
   *  Nie dowodzą: inna sesja, inny subagent (osobna kolejka narzędzi), zdarzenie sprzed prośby, to samo wywołanie
   *  (tool_use_id albo ta sama nazwa i wejście — to zamknięcie „terminal”), dwa wywołania tylko-do-odczytu (biegną
   *  równolegle), Codex (bez zdarzeń narzędzi), decyzje hostowane. Odpowiedź dla hooka: `{}` — żadna decyzja. */
  private movedOnEvidence(raw: Record<string, unknown>, startedAt: number): void {
    if (raw.mc_agent === "codex") return;
    const sid = raw.session_id, tool = raw.tool_name;
    if (typeof sid !== "string" || typeof tool !== "string" || !Number.isFinite(startedAt)) return;
    const agentId = typeof raw.agent_id === "string" && raw.agent_id ? raw.agent_id : null;
    const toolUseId = typeof raw.tool_use_id === "string" && raw.tool_use_id ? raw.tool_use_id : null;
    const newExclusive = exclusiveCall(tool, raw.tool_input);
    let inputKey: string | null = null;
    for (const open of this.bridge.openFor(sid)) {
      if (open.hosted || (open.agentId || null) !== agentId) continue;
      if (startedAt < open.createdAt + MOVED_ON_MARGIN_MS) continue;
      if (open.toolUseId && toolUseId && open.toolUseId === toolUseId) continue;
      if (open.tool === tool) {
        inputKey ??= isObj(raw.tool_input) ? canonicalJson(raw.tool_input) : "";
        if (inputKey === "" || inputKey === canonicalJson(open.toolInput)) continue;
      }
      if (!newExclusive && !exclusiveCall(open.tool, open.toolInput)) continue;
      this.bridge.settle(open.requestId, {}, "moved-on");
    }
    // Pytanie oddane do terminala bez odpowiedzi: nowe wywołanie wyłączne tego agenta po oddaniu = okno zamknięte.
    const ask = this.bridge.terminalAsk(sid);
    if (ask && ask.agentId === agentId && newExclusive && startedAt >= ask.at + MOVED_ON_MARGIN_MS) {
      this.bridge.forgetTerminalAsk(sid, agentId);
    }
  }

  /** PreToolUse/PostToolUse/PostToolUseFailure z /hook/observe(-lite) jako dowód `movedOnEvidence`. */
  private settleMovedOn(raw: Record<string, unknown>, at: number): void {
    const event = raw.hook_event_name;
    if (event === "PreToolUse") this.movedOnEvidence(raw, at);
    else if (event === "PostToolUse" || event === "PostToolUseFailure") {
      const d = raw.duration_ms;
      if (typeof d === "number" && Number.isFinite(d) && d >= 0) this.movedOnEvidence(raw, at - d);
    }
  }

  /** Okno pytania oddanego bez odpowiedzi zamknięte: AskUserQuestion wykonane albo odrzucone w terminalu (ten sam
   *  (sub)agent), koniec subagenta, który pytał, albo zdarzenie z TERMINAL_ASK_ENDS. */
  private forgetTerminalAsk(raw: Record<string, unknown>): void {
    const sid = raw.session_id, event = raw.hook_event_name;
    if (typeof sid !== "string" || typeof event !== "string") return;
    const agentId = typeof raw.agent_id === "string" && raw.agent_id ? raw.agent_id : null;
    if ((event === "PostToolUse" || event === "PostToolUseFailure") && raw.tool_name === "AskUserQuestion") {
      this.bridge.forgetTerminalAsk(sid, agentId);
    } else if (event === "SubagentStop" && agentId) {
      this.bridge.forgetTerminalAsk(sid, agentId);
    } else if (TERMINAL_ASK_ENDS.has(event)) {
      this.bridge.forgetTerminalAsk(sid);
    }
  }

  /** Shim podaje proces, który uruchomił hook (`mc_ppid`): to proces agenta tej sesji (polecenie `modularos`). */
  private notePid(raw: Record<string, unknown>, at: number): void {
    if (!fromShim(raw)) return;
    try { this.hookPids.note(raw.mc_ppid, raw.session_id, at); } catch { /* mapowanie jest dodatkiem */ }
  }

  /** POST /hook/observe i /hook/observe-lite. Ciało jest już odczytane; odpowiedź poszła wcześniej. `vouchSid`:
   *  sesja, której UserPromptSubmit z tego ciała usługa poręczyła (dock-server: hook tej sesji, poza narzędziem);
   *  poręczenie dostaje ten jeden obiekt zdarzenia `prompt`, zanim trafi do magazynu sesji. */
  observe(body: string, headers: HookTerminal, lite: boolean, receivedAt?: number, vouchSid: string | null = null): void {
    const at = receivedAt ?? this.now();
    this.stats.lastAt = at;
    let raw: unknown;
    try { raw = JSON.parse(body); } catch { this.stats.rejected++; return; }
    if (!obj(raw)) { this.stats.rejected++; return; }
    let payload: Record<string, unknown> = raw;
    let terminal = headers;
    let agent: AgentKind = "claude";
    if (lite) {
      payload = {};
      for (const k of LITE_FIELDS) if (k in raw) payload[k] = raw[k];
    } else {
      terminal = terminalOf(raw, headers);
      agent = agentOf(raw);
    }
    const ev = normalizeHook(payload, { receivedAt: at, agent, terminal });
    if (!ev) { this.stats.rejected++; return; }
    this.stats.observed++;
    if (!lite) this.notePid(raw, at);
    // Przed dispatch: zdarzenie sesji, której stan jeszcze nie zna, za chwilę ją utworzy.
    this.countChannel(raw, lite, at);
    try {
      // Najpierw zdarzenie (tool.post zdejmuje czekanie w stanie), potem zamknięcie decyzji
      // (decision.resolved zdejmuje już tylko pending).
      if (vouchSid !== null && ev.kind === "prompt" && ev.sid.toLowerCase() === vouchSid.toLowerCase()) this.turns?.vouchEvent(ev);
      this.dispatch(ev);
      this.settleAnsweredInTerminal(raw);
      this.settleMovedOn(raw, at);
      this.forgetTerminalAsk(raw);
    } finally {
      // Rutyny po stanie i decyzjach; błąd reduktora nie gubi polecenia dla bramki.
      if (!lite) this.routineHooks(raw, at, agent);
    }
  }

  /** Liczniki kanałów (spec D5 v2 §9.3): ciało od shima (nie lite) → `shim`, reszta → `http`; przy http sesja
   *  nieznana stanowi (`SessionStore`, z odtworzeniem `state.json`) i niewidziana wcześniej → `unknownSids`.
   *  Tylko identyfikatory, nigdy treść. Nie rzuca. */
  private countChannel(raw: Record<string, unknown>, lite: boolean, at: number): void {
    try {
      const sid = typeof raw.session_id === "string" ? raw.session_id : null;
      if (!lite && fromShim(raw)) {
        this.stats.shim.observed++;
        this.stats.shim.lastAt = at;
      } else {
        this.stats.http.observed++;
        this.stats.http.lastAt = at;
        if (sid !== null && !this.seenSids.has(sid) && !(this.sessions && Object.prototype.hasOwnProperty.call(this.sessions.state.sessions, sid))) {
          this.stats.http.unknownSids++;
        }
      }
      if (sid !== null) this.rememberSid(sid);
    } catch { /* liczniki są diagnostyką: observe działa bez nich */ }
  }

  private rememberSid(sid: string): void {
    this.seenSids.delete(sid);
    this.seenSids.add(sid);
    while (this.seenSids.size > SEEN_SIDS_MAX) this.seenSids.delete(this.seenSids.values().next().value!);
  }

  /** Callbacki rutyn z surowego ciała /hook/observe (spec D2 §3.1); `session_id` przeszedł już walidację
   *  `normalizeHook`. Nigdy nie rzuca. */
  private routineHooks(raw: Record<string, unknown>, at: number, agent: AgentKind = "claude"): void {
    try {
      const sid = raw.session_id;
      if (typeof sid !== "string") return;
      const event = raw.hook_event_name;
      if (event === "UserPromptSubmit") {
        // Codex: tylko gdy payload niesie tekst promptu (WP-GLAUKA-ROZMOWA §2.3); odbiorca rozdziela rutyny i dziennik po `agent`.
        if (this.onPrompt && typeof raw.prompt === "string") {
          this.onPrompt({ at, sid, cwd: exactText(raw.cwd, 8192), text: raw.prompt, ...(agent === "codex" ? { agent } : {}) });
        }
      } else if (event === "SessionStart" && agent === "claude") {
        if (this.onSessionStart && fromShim(raw)) {
          const env = obj(raw.mc_env) ? raw.mc_env : {};
          this.onSessionStart({ at, sid, source: exactText(raw.source, 32),
            entrypoint: exactText(env.CLAUDE_CODE_ENTRYPOINT, 64), transcriptPath: exactText(raw.transcript_path, 8192) });
        }
      }
    } catch { /* rutyny są dodatkiem: observe, stan i decyzje działają bez nich */ }
  }

  /** POST /hook/decide (i /api/hooks/request). Decyzja czeka do limitu hooka, gdy jest widz albo
   *  terminal potwierdzi okno; bez obu po WINDOW_EVIDENCE_MS dostaje `{}` („unattended”);
   *  zwraca funkcję odpięcia tego oczekującego (zamknięte połączenie) albo null, gdy
   *  `finish` został już wywołany. Błąd walidacji → BridgeError. */
  decide(raw: unknown, headers: HookTerminal, finish: (output: object) => void): (() => void) | null {
    const at = this.now();
    this.stats.lastAt = at;
    try {
      return this.decideInner(raw, headers, finish, at);
    } catch (error) {
      this.stats.rejected++;
      throw error;
    }
  }

  private decideInner(raw: unknown, headers: HookTerminal, finish: (output: object) => void, at: number): (() => void) | null {
    if (!obj(raw)) throw new BridgeError(400, "invalid request");
    const event = raw.hook_event_name;
    const answer = (output: object) => { this.stats.decided++; finish(output); return null; };
    const terminal = terminalOf(raw, headers);
    const agent = agentOf(raw);
    this.notePid(raw, at);
    if (event === "PreToolUse") {
      // Stara instalacja (PreToolUse AskUserQuestion|ExitPlanMode → decide) albo shim MC_DESK_BOARD:
      // tylko obserwacja. Bez klucza idempotencji — PermissionRequest tego samego wywołania (ten sam
      // tool_use_id) musi dostać pełną decyzję, nie „duplikat rozstrzygniętej”.
      // Jedyny wyjątek: Bash w folderze przewodnika (hook z reguł tego folderu) przechodzi przez strażnika, bo w trybie
      // auto polecenie może się wykonać bez PermissionRequest. Reszta odpowiada od razu, jak dotąd.
      const observe = () => { const ev = normalizeHook(raw, { receivedAt: at, agent, terminal }); if (ev) this.dispatch(ev); };
      if (!guideBashCandidate(raw)) { observe(); return answer({}); }
      let gone = false;
      void guideBashVerdict(raw, this.guideEnv).then((v) => v, () => null).then((v) => {
        if (gone) return;
        if (v === "deny") { answer(guidePreToolDenyOutput()); return; }
        try { observe(); } catch { /* stan jest pomocniczy */ }
        answer({});
      });
      return () => { gone = true; };
    }
    if (event === "PermissionRequest" && this.hostedSession(String(raw.session_id))) {
      // Sesja zadania z żywym hostem stdio: po `{}` CLI pyta hosta (control_request can_use_tool)
      // i kartę daje decideHosted — bez tego byłyby dwie karty na jedno pytanie (spec D1 §5.5 pkt 1, 8).
      // Bez zdarzenia w stanie: „dialog w terminalu” byłby nieprawdą, fazę zadania prowadzi runner.
      this.stats.passthrough++;
      return answer({});
    }
    if (guideBashCandidate(raw)) {
      // Folder przewodnika (Claude Code i Codex): obcy Bash dostaje odmowę (strażnik tylko odmawia). Reszta idzie
      // zwykłą drogą do człowieka.
      let gone = false;
      let inner: (() => void) | null = null;
      void guideBashVerdict(raw, this.guideEnv).then((v) => v, () => null).then((v) => {
        if (gone) return;
        if (v === "deny") { this.guideDenied(raw, terminal, agent, at); answer(guideDenyOutput()); return; }
        try { inner = this.decideAfterGuide(raw, terminal, agent, finish, this.now()); }
        catch { this.stats.rejected++; finish({}); }
      });
      return () => { gone = true; inner?.(); };
    }
    return this.decideAfterGuide(raw, terminal, agent, finish, at);
  }

  /** Reszta decyzji po strażniku folderu przewodnika: zgoda Codexa bez widza, automatyczna zgoda na odczyt, mostek. */
  private decideAfterGuide(raw: Record<string, unknown>, terminal: HookTerminal, agent: AgentKind, finish: (output: object) => void, at: number): (() => void) | null {
    const event = raw.hook_event_name;
    const answer = (output: object) => { this.stats.decided++; finish(output); return null; };
    if (agent === "codex" && event === "PermissionRequest") {
      // Zgoda Codexa (shim z `--wait`): Codex czeka na wynik haka i dopiero potem pyta w terminalu. Gdy karty nikt nie
      // może zobaczyć (ani widz tablicy, ani aplikacja z widgetem), `{}` od razu, stan „czeka w Codexie”. Pytań
      // i planów Codex przez ten hak nie zadaje; gdyby przyszły, też dostają `{}` (odpowiedź w Codexie).
      // Recenzent Codexa (`auto_review`) rozstrzyga sam: bez karty, bez stanu „czeka”, `{}` od razu (to samo, co hak
      // dostaje dziś po limicie trzymania i bez widza — brak decyzji, Codex prowadzi swoją zwykłą drogę).
      if (this.codexReviewer(String(raw.session_id)) === "auto") return answer({});
      const tool = raw.tool_name;
      if (!this.codexAudience() || tool === "AskUserQuestion" || tool === "ExitPlanMode") {
        const ev = normalizeHook(raw, { receivedAt: at, agent, terminal });
        // Stan „czeka w Codexie” dopiero po karencji, gdy Codex nie rozstrzygnął prośby sam.
        const key = decisionKey(raw);
        if (ev && key && !this.graced.has(key)) this.startGrace(key, raw, false, () => { this.dispatch({ ...ev, at: this.now() }); });
        else if (ev && !key) this.dispatch(ev);
        return answer({});
      }
    }
    if (event === "PermissionRequest" && this.autoApproveReads() && autoReadPrecheck(raw, true) === null) {
      // Przełącznik „Approve file reads automatically”: samo czytanie pliku w projekcie dostaje zgodę bez karty.
      // Ścieżki sprawdza dysk (asynchronicznie); każda inna odpowiedź reguły = zwykła droga do człowieka.
      let gone = false;
      let inner: (() => void) | null = null;
      void autoReadVerdict(raw, { ...this.autoReadEnv, enabled: true }).then((v) => v.allow, () => false).then((allow) => {
        if (gone) return;
        if (allow) { this.autoApproved(raw, terminal, agent, at); answer(autoReadAllowOutput()); return; }
        try { inner = this.register(raw, terminal, agent, finish, this.now()); }
        catch { this.stats.rejected++; finish({}); }
      });
      return () => { gone = true; inner?.(); };
    }
    return this.register(raw, terminal, agent, finish, at);
  }

  /** Ślad odmowy strażnika folderu przewodnika: zgłoszona i od razu rozstrzygnięta, przedrostek `guide-deny:`. */
  private guideDenied(raw: Record<string, unknown>, terminal: HookTerminal, agent: AgentKind, at: number): void {
    const requestId = `guide-deny:${randomUUID()}`;
    try {
      const ev = normalizeHook(raw, { receivedAt: at, agent, terminal, decision: true, requestId });
      if (!ev) return;
      this.dispatch(ev);
      this.dispatch({ kind: "decision.answered", sid: String(raw.session_id), agent, at: this.now(), requestId });
    } catch { /* odmowa działa bez stanu */ }
  }

  /** Ślad automatycznej zgody w stanie sesji, jak przy każdej decyzji: zgłoszona i od razu rozstrzygnięta,
   *  identyfikator z przedrostkiem `auto-read:`. Stan jest lustrem: jego błąd nie cofa zgody. */
  private autoApproved(raw: Record<string, unknown>, terminal: HookTerminal, agent: AgentKind, at: number): void {
    const requestId = `auto-read:${randomUUID()}`;
    try {
      const ev = normalizeHook(raw, { receivedAt: at, agent, terminal, decision: true, requestId });
      if (!ev) return;
      this.dispatch(ev);
      this.dispatch({ kind: "decision.answered", sid: String(raw.session_id), agent, at: this.now(), requestId });
    } catch { /* zgoda działa bez stanu */ }
  }

  /** Rejestracja decyzji w mostku (albo dołączenie do otwartej, albo `{}` dla duplikatu rozstrzygniętej). */
  private register(raw: Record<string, unknown>, terminal: HookTerminal, agent: AgentKind, finish: (output: object) => void, at: number): (() => void) | null {
    const answer = (output: object) => { this.stats.decided++; finish(output); return null; };
    const key = decisionKey(raw);
    if (key) {
      for (const [k, t] of this.settled) { if (at - t <= DECIDE_DEDUPE_MS) break; this.settled.delete(k); }
      const open = this.open.get(key);
      if (open) {
        this.stats.decided++;
        open.waiters.add(finish);
        return () => this.detach(open, finish);
      }
      const graced = this.graced.get(key);
      if (graced?.card) {
        this.stats.decided++;
        graced.waiters.add(finish);
        return () => this.detachGrace(graced, finish);
      }
      const settledAt = this.settled.get(key);
      const window = key.startsWith("h:") ? HASH_DEDUPE_MS : DECIDE_DEDUPE_MS;
      if (settledAt !== undefined && at - settledAt <= window) {
        // Bez karty, ale stan sesji ma pokazać okno w terminalu (permission.shown), nie „working”.
        const ev = normalizeHook(raw, { receivedAt: at, agent, terminal });
        if (ev) this.dispatch(ev);
        return answer({});
      }
    }
    if (agent === "codex" && key) {
      // Zgoda Codexa: karta i stan „czeka” dopiero po karencji (CODEX_GRACE_MS), gdy Codex nie rozstrzygnął prośby sam.
      // Hak czeka przez karencję jak dotąd (żadnej decyzji za człowieka); po niej dostaje zwykłą kartę i trzymanie.
      this.stats.decided++;
      const g: CodexGrace = this.startGrace(key, raw, true, () => {
        const [first, ...rest] = g.waiters;
        g.waiters.clear();
        if (!first) return;
        try {
          const entry = this.enqueue(raw, terminal, agent, first, this.now(), key);
          for (const w of rest) entry.waiters.add(w);
        } catch { for (const w of [first, ...rest]) { try { w({}, "gone"); } catch { /* czekający nie zmienia wyniku */ } } }
      }, finish);
      return () => this.detachGrace(g, finish);
    }
    const entry = this.enqueue(raw, terminal, agent, finish, at, key);
    this.stats.decided++;
    return () => this.detach(entry, finish);
  }

  /** Hak rozłączony w karencji: bez czekających prośba znika bez karty i bez stanu; po pokazaniu karty — zwykłe
   *  odpięcie od decyzji w mostku. */
  private detachGrace(g: CodexGrace, finish: Waiter): void {
    if (this.graced.get(g.key) === g) {
      g.waiters.delete(finish);
      if (!g.waiters.size) this.dropGrace(g, false);
      return;
    }
    const entry = this.open.get(g.key);
    if (entry?.waiters.has(finish)) this.detach(entry, finish);
  }

  /** Wpis decyzji do mostka: karta, odliczanie i zdarzenie `decision.requested` w stanie. Wyjątek mostka = brak karty. */
  private enqueue(raw: Record<string, unknown>, terminal: HookTerminal, agent: AgentKind, finish: Waiter, at: number, key: string | null): OpenDecision {
    // Nowa prośba tego samego agenta po starej: stara nie czeka (gdy któraś jest wyłączna), a jedna karta na sesję
    // zasłaniałaby nową.
    this.movedOnEvidence(raw, at);
    const body: Record<string, unknown> = { ...raw };
    // Serwer nadaje nonce, gdy klient go nie przysłał (shim v2, hook http).
    if (body.bridge_request_id === undefined) body.bridge_request_id = randomUUID();
    if (body.bridge_sent_at === undefined) body.bridge_sent_at = at;
    const entry: OpenDecision = { key: key ?? `nonce:${String(body.bridge_request_id)}`, sid: String(raw.session_id),
      agent, requestId: "", cancel: () => undefined, waiters: new Set([finish]), probation: null, hosted: false };
    const pending = this.bridge.enqueue(body, (output, how) => this.settleEntry(entry, output, how));
    entry.requestId = pending.requestId;
    entry.cancel = pending.cancel;
    this.open.set(entry.key, entry);
    if (agent === "codex") {
      // Zgoda Codexa: trzymanie najwyżej CODEX_HOLD_MS (także gdy widz zniknie); potem `{}` i Codex pyta sam.
      entry.probation = setTimeout(() => this.endCodexHold(entry), this.codexHoldMs);
      entry.probation.unref?.();
    } else if (!this.viewerActive()) {
      // Nikt nie patrzy na tablicę: trzymamy, dopóki terminal nie potwierdzi okna (Notification).
      entry.probation = setTimeout(() => this.endProbation(entry), this.windowEvidenceMs);
      entry.probation.unref?.();
    }
    const meta: HookMeta = { receivedAt: at, agent, terminal, decision: true, requestId: pending.requestId };
    const ev = normalizeHook(raw, meta);
    if (ev) this.dispatch(ev);
    return entry;
  }

  /** Decyzja zadania `claude -p` z kanału stdio (`control_request can_use_tool`, spec D1 §5.5 pkt 2).
   *  Rejestracja jak w decide (klucz `tu:` — can_use_tool niesie tool_use_id), ale bez odliczania
   *  „unattended” (D1-14), bez łączenia z rozstrzygniętymi duplikatami (powtórkę odrzuca mostek: 409),
   *  z limitem `timeoutMs` (domyślnie HOSTED_TIMEOUT_MS; mostek przycina do 60 s … 2 h) i wyjęta spod
   *  wyparć oraz zamknięcia „terminal” (D1-31). Zdarzenie decision.requested idzie do stanu (banery).
   *  `finish(output, how)` — mapowanie na control_response: hostedReply(). Wyjątek (BridgeError albo
   *  inny) = karty nie ma i `finish` nie zostanie wywołany; runner od razu odmawia (hostedErrorReply).
   *  Liczniki hooków (`decided`, `rejected`, `lastAt`) zostają nietknięte — to nie jest hook. */
  decideHosted(raw: unknown, finish: (output: object, how: SettleHow) => void, opts: { timeoutMs?: number } = {}): HostedDecision {
    if (!obj(raw)) throw new BridgeError(400, "invalid request");
    if (raw.hook_event_name !== "PermissionRequest") throw new BridgeError(400, "invalid hosted request");
    const at = this.now();
    const agent = agentOf(raw);
    const body: Record<string, unknown> = { ...raw };
    if (body.bridge_request_id === undefined) body.bridge_request_id = randomUUID();
    if (body.bridge_sent_at === undefined) body.bridge_sent_at = at;
    const key = decisionKey(raw);
    const entry: OpenDecision = { key: key && !this.open.has(key) ? key : `nonce:${String(body.bridge_request_id)}`,
      sid: String(raw.session_id), agent, requestId: "", cancel: () => undefined, waiters: new Set([finish]),
      probation: null, hosted: true };
    // Zły limit (NaN, ±∞) = domyślne 30 min zadania, nie 10 min hooka z instancji mostka.
    const timeoutMs = typeof opts.timeoutMs === "number" && Number.isFinite(opts.timeoutMs) ? opts.timeoutMs : HOSTED_TIMEOUT_MS;
    const pending = this.bridge.enqueue(body, (output, how) => this.settleEntry(entry, output, how), { timeoutMs, hosted: true });
    const requestId = pending.requestId;
    entry.requestId = requestId;
    entry.cancel = pending.cancel;
    this.open.set(entry.key, entry);
    this.hostedIds.add(requestId);
    this.stats.hosted++;
    // Stan jest lustrem: jego błąd nie może cofnąć przyjętej karty ani wywołać drugiej odpowiedzi.
    try {
      const ev = normalizeHook(raw, { receivedAt: at, agent, decision: true, requestId });
      if (ev) this.dispatch(ev);
    } catch { /* karta i odpowiedź działają bez stanu */ }
    return { requestId, settle: (how: SettleHow = "gone") => this.bridge.settle(requestId, {}, how) };
  }

  private rememberSettled(key: string, at: number): void {
    this.settled.delete(key);
    this.settled.set(key, at);
    while (this.settled.size > MAX_SETTLED_KEYS) this.settled.delete(this.settled.keys().next().value!);
  }

  private detach(entry: OpenDecision, finish: Waiter): void {
    entry.waiters.delete(finish);
    // Ostatni czekający rozłączony: hook nie odbierze decyzji — zwalniamy bez zgody.
    if (!entry.waiters.size && this.open.get(entry.key) === entry) entry.cancel();
  }

  private settleEntry(entry: OpenDecision, output: object, how: SettleHow): void {
    this.stopProbation(entry);
    if (this.open.get(entry.key) === entry) this.open.delete(entry.key);
    if (entry.hosted) this.hostedIds.delete(entry.requestId);
    const at = this.now();
    this.rememberSettled(entry.key, at);
    const waiters = [...entry.waiters];
    entry.waiters.clear();
    // Wyjątek czekającego (np. zapis na stdin zadania) nie przerywa rozstrzygnięcia ani timera mostka.
    for (const w of waiters) { try { w(output, how); } catch { /* czekający nie zmienia wyniku */ } }
    const answered = obj(output) && "hookSpecificOutput" in output;
    const base = { sid: entry.sid, agent: entry.agent, at, requestId: entry.requestId };
    // Rozstrzygnięte w terminalu: okna już nie ma — nie „dialog w terminalu” (passthrough jest dla
    // limitu i zwolnienia, gdy okno w terminalu nadal czeka).
    if (answered) this.dispatch({ kind: "decision.answered", ...base });
    else if (how === "terminal" || how === "disconnect" || how === "moved-on") this.dispatch({ kind: "decision.resolved", how, ...base });
    else this.dispatch({ kind: "decision.passthrough", ...base });
  }
}
