// Typy polecenia `modularos` i tras `/api/agent/*` (kontrakt N17, core/packages/shared/agent/CONTRACT.md §4–§5):
// kształt listy operacji, ciała tras, klasy odmów i kody wyjścia polecenia. Bez logiki poza mapą odmowa → kod.

/** Rodzaj operacji: `set` zmienia wartość, `do` wykonuje akcję, `status` tylko odczyt. */
export type AgentOpKind = "set" | "do" | "status";
export type AgentOpType = "enum" | "int" | "text";
/** `local` od razu; `exposes` po kliknięciu pytania aplikacji; `secret` tylko „set / not set”; `person-only` tylko
 *  odczyt i ekran do otwarcia (`show`). */
export type AgentOpClass = "local" | "exposes" | "secret" | "person-only";
/** Jak wartość wychodzi na zewnątrz: `personal` tylko przez jawne `get KEY`, `secret` nigdy. */
export type AgentOpValue = "plain" | "personal" | "secret";

export interface AgentOp {
  key: string;
  kind: AgentOpKind;
  type?: AgentOpType;
  values?: string[];
  min?: number;
  max?: number;
  /** Wyrażenie regularne (Unicode) dla `text`. */
  pattern?: string;
  page: string;
  label: string;
  what: string;
  class: AgentOpClass;
  /** Wartości, które wymagają pytania aplikacji; brak = każda. */
  exposesWhen?: string[];
  /** Wartości dozwolone dla wołającego z agentem; brak = wszystkie z `values`. */
  agentValues?: string[];
  card?: string;
  button?: string;
  value?: AgentOpValue;
  /** Ekran, który agent może otworzyć (`person-only`). */
  show?: string;
  /** Wiersze aplikacji obsługiwane przez operację (test pokrycia w T/AppTests). */
  rows?: string[];
  /** Warunki, bez których okno nie rysuje wiersza operacji (`SHOWN_WHEN`); warunki strony dochodzą osobno. */
  shownWhen?: ShownWhen[];
  /** Okno Ustawień nie ma wiersza tej operacji: zdanie z prawdziwą drogą (test zgodności w T/AppTests). */
  noRow?: string;
}

/** Zamknięta lista warunków widoczności wiersza: id → zdanie po „shown when” (wydruk `guide` i drogi w zdaniach
 *  polecenia). Każdy warunek ma w teście zgodności (T/AppTests/AgentOpsWindowTests.swift) zmianę stanu okna. */
export const SHOWN_WHEN = Object.freeze({
  "plugin:glauka": "the Glauka plugin is on",
  "plugin:voice": "the Voice plugin is on",
  "plugin:phone": "the Phone plugin is on",
  "plugin:multiplayer": "the Multiplayer plugin is on",
  "device": "modularOS runs with the moduleONE device",
  "device-connected": "moduleONE is connected",
  "restart-needed": "the mode was just changed",
  "source-build": "modularOS updates itself from source",
  "not-set-up": "the modularos command is not set up yet",
  "install-id": "an installation ID exists",
  "elevenlabs-key": "ElevenLabs is the voice and its key is saved",
  "remote-on": "remote access is on",
  "sign-in-locked": "sign-in is locked after wrong passwords",
} as const);
export type ShownWhen = keyof typeof SHOWN_WHEN;

/** „shown when A and B”; pusta lista = "". */
export function shownWhenText(c: readonly string[] | undefined): string {
  const parts = (c ?? []).map((x) => (SHOWN_WHEN as Record<string, string>)[x]).filter(Boolean);
  return parts.length ? `shown when ${parts.join(" and ")}` : "";
}

export interface AgentPage {
  id: string;
  path: string[];
  /** Warunki, bez których okno nie pokazuje strony (np. dodatek wyłączony). */
  shownWhen?: ShownWhen[];
  /** Strona spoza paska bocznego: otwiera ją tylko `modularos show <ekran>`; `path` to wtedy tytuł strony. */
  opens?: string;
}
export interface AgentScreen { id: string; what: string }
export interface AgentNotOperation { row: string; why: string }

export interface AgentOpsList {
  schema: 1;
  pages: AgentPage[];
  screens: AgentScreen[];
  operations: AgentOp[];
  notOperations: AgentNotOperation[];
}

/** Trasy usługi (127.0.0.1, nagłówek `X-MC-Dock: 1`). */
export const AGENT_ROUTES = {
  state: "/api/agent/state",
  change: "/api/agent/change",
  show: "/api/agent/show",
  log: "/api/agent/log",
  report: "/api/agent/report",
  mark: "/api/agent/mark",
} as const;

export interface AgentProblem { id: string; fix: string }

/** `GET /api/agent/state?keys=` */
export interface AgentStateResponse {
  schema: number;
  version: string;
  build: string;
  /** Przełącznik „Let agents change modularOS” razem z instalacją gestem. */
  switch: boolean;
  values: Record<string, string>;
  problems: AgentProblem[];
  /** Kiedy aplikacja sprawdziła wartość (dziś tylko `multiplayer.tailscale`, gdy ma wartość): `TAILSCALE_CHECKED`. */
  checked?: Record<string, TailscaleChecked>;
}

/** Odczyt Tailscale w aplikacji: wynik z pamięci świeży przez `TAILSCALE_APP_FRESH_MS`, starszy odświeżany w tle
 *  z czekaniem najwyżej `TAILSCALE_APP_WAIT_MS`, potem ostatni znany. Te same liczby co `TailscaleStatusCache.freshFor`
 *  i `AppOpsExecutor.tailscaleWaitMs` (test pilnuje równości). */
export const TAILSCALE_APP_WAIT_MS = 1_500;
export const TAILSCALE_APP_FRESH_MS = 20_000;
/** `now` = sprawdzone przed chwilą (najwyżej `TAILSCALE_APP_FRESH_MS` temu); `earlier` = odczyt czekał do limitu
 *  aplikacji (wartość z wcześniejszego sprawdzenia, nowe jeszcze trwa) albo przyszedł z pamięci w czasie, gdy mogła
 *  ona pochodzić sprzed ostatniego `show tailscale`. */
export const TAILSCALE_CHECKED = ["now", "earlier"] as const;
export type TailscaleChecked = typeof TAILSCALE_CHECKED[number];

export interface AgentChangePair { key: string; value: string }

/** `POST /api/agent/change` */
export interface AgentChangeRequest { changes: AgentChangePair[] }
export type AgentChangeResult = "applied" | "declined" | "timeout" | "busy" | "no-notch" | "failed";
/** Zamknięta lista przyczyn wyniku `failed` (aplikacja: `AppOpsCause`). Same id: zdanie dla agenta składa polecenie
 *  (`CAUSES` w agent-cli/messages.ts), dla człowieka aplikacja. Żadna przyczyna nie niesie nazw, ścieżek ani wartości. */
export const AGENT_CAUSES = [
  "not-confirmed", "apply-error", "keychain-waiting", "keychain-denied", "service-refused", "plugin-off", "not-available",
  "no-reading", "deadline", "no-link", "not-ready",
] as const;
export type AgentCause = typeof AGENT_CAUSES[number];
const CAUSE_SET: ReadonlySet<string> = new Set(AGENT_CAUSES);
/** Przyczyna z zamkniętej listy; cokolwiek innego = brak. */
export function knownCause(v: unknown): AgentCause | undefined {
  return typeof v === "string" && CAUSE_SET.has(v) ? v as AgentCause : undefined;
}
export interface AgentChangeResponse {
  id: string;
  result: AgentChangeResult;
  results: { key: string; result: AgentChangeResult; undo?: string }[];
  /** Tylko przy `failed`. */
  cause?: AgentCause;
}

/** `POST /api/agent/show` */
export interface AgentShowRequest { screen: string }
export interface AgentShowResponse { result: "shown" | "declined" | "failed" }

/** Wpis dziennika zmian aplikacji (`GET /api/agent/log`). Wartość `personal` i `secret` nie wychodzi. */
export interface AgentLogEntry {
  /** ISO 8601. */
  at: string;
  agent: "claude" | "codex" | "terminal";
  key: string;
  value: string;
  result: AgentChangeResult;
  /** Tylko przy `failed`, z zamkniętej listy. */
  cause?: AgentCause;
}
export interface AgentLogResponse { entries: AgentLogEntry[] }

/** Klasy odmów (kolejność jak w kontrakcie). */
export const AGENT_REFUSALS = [
  "remote", "unknown-caller", "use-command", "service-spawned", "foreign-turn", "switch-off", "agent-value", "bad-key",
  "bad-value", "one-exposes", "cooling-down", "busy", "no-notch", "no-app", "old-app", "no-session", "pin-limit",
  "reports-off", "reports-inactive", "reports-not-ready", "report-limit",
] as const;

/** `POST /api/agent/report` `{kind, text}`: zgłoszenie do twórców, które agent wysyła po „tak” człowieka w rozmowie.
 *  Rodzaj z zamkniętej listy, tekst najwyżej `REPORT_TEXT_MAX` znaków; odpowiedź nigdy nie powtarza tekstu. */
export const REPORT_KINDS = ["problem", "idea", "setup-note"] as const;
export type ReportKind = typeof REPORT_KINDS[number];
export const REPORT_TEXT_MAX = 2000;
/** Najwięcej zgłoszeń agentów na tym Macu: na godzinę i na dobę (okna przesuwne, zapisane na dysku). */
export const AGENT_REPORTS_PER_HOUR = 3;
export const AGENT_REPORTS_PER_DAY = 10;
export interface AgentReportRequest { kind: ReportKind; text: string }
/** `sent` = wyszło; `queued` = zapisane, wyjdzie przy najbliższej próbie nadawcy. `masked` = zamaskowane miejsca. */
export interface AgentReportResponse { result: "sent" | "queued"; code: string; masked: number }
/** Numer zgłoszenia (ten sam wzór co formularz aplikacji). */
export const REPORT_CODE_PATTERN = /^MO-[2-9A-HJ-NP-Z]{6}$/;

/** `POST /api/agent/mark` `{step}`: znacznik kroku przewodnika z zamkniętej listy (bez tekstu). */
export const GUIDE_STEPS = [
  "first-setup-started", "scan-asked", "scan-yes", "scan-no", "context-on", "where-found", "multiplayer-asked",
  "multiplayer-yes", "multiplayer-no", "invite-made", "setup-done", "report-offered", "report-sent", "report-declined",
  "menu-started", "menu-setup", "menu-setting", "menu-people", "menu-report",
  "check-ok", "check-fixed", "check-failed", "options-shown", "path-superagent", "path-multiplayer",
] as const;
export type GuideStep = typeof GUIDE_STEPS[number];
/** Kroki dodane po pierwszej usłudze z `mark` (pierwsza rozmowa, która tylko sprawdza, że modularOS działa, i ścieżki
 *  na życzenie). Usługa sprzed nich odpowiada na taki znacznik `bad-value`; znacznik niczego nie zmienia, więc
 *  przewodnik idzie dalej bez niego. Kroki sprzed nich zostają ważne. */
export const LATE_GUIDE_STEPS: ReadonlySet<GuideStep> = new Set(["check-ok", "check-fixed", "check-failed", "options-shown",
  "path-superagent", "path-multiplayer"]);
/** Kto woła (zdarzenia o przebiegu): sesja w folderze przewodnika, inny Claude, Codex, ktoś inny. */
export type AgentEventCaller = "guide" | "claude" | "codex" | "other";
/** Tryb startu przewodnika z jego znaczników: pierwsza konfiguracja, rozmowa z menu, brak znacznika. */
export type GuideMode = "setup" | "menu" | "none";

/** Klucze, które działają wyłącznie na sesji wołającego (strona `session`): cel bierze usługa z werdyktu, nigdy
 *  z ciała żądania. Zbiorcze `list.*` nie mają celu i tego przedrostka nie mają. */
export const SESSION_KEY_PREFIX = "session.";
export function isSessionKey(key: unknown): boolean {
  return typeof key === "string" && key.startsWith(SESSION_KEY_PREFIX);
}

/** Klucze dodane po pierwszej aplikacji z ramkami `app.*`: środowisko pracy (`mac.*`), pole „+” (`plus.*`), stan
 *  Tailscale i nasłuchu Multiplayera, liczby par Multiplayera (`multiplayer.macs.*`, `multiplayer.people.*`) oraz `/ask`
 *  (`ask.*`, etap 4).
 *  Aplikacja sprzed nich odrzuca całą ramkę z takim kluczem, więc usługa czyta je osobną ramką, a resztę polecenia
 *  obsługuje jak dotąd. */
export const LATE_KEY_PREFIXES = ["mac.", "plus.", "multiplayer.macs.", "multiplayer.people.", "ask."] as const;
export const LATE_KEYS: ReadonlySet<string> = new Set(["multiplayer.tailscale", "multiplayer.listening"]);
export function isLateKey(key: unknown): boolean {
  return typeof key === "string" && (LATE_KEYS.has(key) || LATE_KEY_PREFIXES.some((p) => key.startsWith(p)));
}
/** Ekrany dodane po pierwszej aplikacji z `app.show` (aplikacja sprzed nich odrzuca ramkę). */
export const LATE_SCREENS: ReadonlySet<string> = new Set(["tailscale", "add-folder", "tour"]);

/** Zamknięta lista problemów `status` (id; zdanie naprawy ma polecenie). */
export const AGENT_PROBLEMS = ["hooks", "notch-widget", "switch"] as const;

/** Problemy z odczytanych wartości i przełącznika: hooki nieaktualne albo brak, widget wyłączony, przełącznik
 *  wyłączony. Wartość nieodczytana nie jest problemem (nie zgadujemy). Usługa wysyła same id. */
export function stateProblems(values: Record<string, string>, switchOn: boolean): AgentProblem[] {
  const out: AgentProblem[] = [];
  const hooks = values["agents.hooks"];
  if (hooks === "outdated" || hooks === "not installed") out.push({ id: "hooks", fix: "" });
  if (values["notch.widget"] === "off") out.push({ id: "notch-widget", fix: "" });
  if (!switchOn) out.push({ id: "switch", fix: "" });
  return out;
}
export type AgentRefusal = typeof AGENT_REFUSALS[number];

/** Odmowa usługi. */
export interface AgentRefusalBody { ok: false; error: AgentRefusal; sentence: string; next: string }

/** Kody wyjścia polecenia. */
export const AGENT_EXIT = {
  done: 0, other: 1, usage: 2, refused: 3, noAnswer: 4, declined: 5, unavailable: 6, noApp: 69,
} as const;

/** Kod wyjścia polecenia dla odmowy usługi: złe użycie 2 (także wartość spoza `agentValues`), aplikacja
 *  niedostępna 6, reszta 3. Jedyna mapa; polecenie korzysta wyłącznie z niej. */
export function exitForRefusal(r: AgentRefusal): number {
  switch (r) {
    case "bad-key":
    case "bad-value":
    case "one-exposes":
    case "agent-value":
      return AGENT_EXIT.usage;
    case "no-app":
    case "old-app":
      return AGENT_EXIT.unavailable;
    default:
      return AGENT_EXIT.refused;
  }
}

/** Kod wyjścia dla wyniku zmiany. */
export function exitForResult(r: AgentChangeResult): number {
  switch (r) {
    case "applied": return AGENT_EXIT.done;
    case "timeout": return AGENT_EXIT.noAnswer;
    case "declined": return AGENT_EXIT.declined;
    case "busy":
    case "no-notch": return AGENT_EXIT.refused;
    default: return AGENT_EXIT.other;
  }
}
