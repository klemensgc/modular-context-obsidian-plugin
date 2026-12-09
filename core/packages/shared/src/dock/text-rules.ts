/** Reguły tekstu tablicy agentów: co nadzorca może wpisać sam (nudge) i jaki
 *  prompt Glauki (commander) wolno wkleić do terminala. Czyste stałe i funkcje,
 *  bez importów node:* — używa ich plugin, daemon i (w przyszłości) renderer. */

/** Odliczanie przed automatyczną odpowiedzią nadzorcy (nudge), w ms. */
export const NUDGE_DELAY_MS = 15_000;

/** Maksymalna długość tekstu nudge; dłuższy nigdy nie jest wpisywany. */
export const NUDGE_MAX_CHARS = 40;

/** Nigdy nie wpisywane za nadzorcę, cokolwiek powie: kroki wychodzące na zewnątrz albo nieodwracalne. */
export const NUDGE_DENY =
  /push|release|deploy|publi|merge|send|wyśl|wysył|mail|whatsapp|sms|delete|usuń|usun|remove|rm -|drop |force|--hard|reset|przelew|płat|platn|pay|invoice|faktur|token|hasł|password|secret|prod/i;

/** Maksymalna długość wiadomości / promptu Glauki (commander), w znakach. */
export const COMMANDER_MAX_MESSAGE = 4000;

/** Prompt Glauki: niepusty, ≤ COMMANDER_MAX_MESSAGE, bez białych znaków na brzegach,
 *  bez znaków sterujących (poza \t i \n) i bez komend `/` lub `!` na początku. */
export function validCommanderPrompt(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= COMMANDER_MAX_MESSAGE
    && value === value.trim() && !/[\x00-\x08\x0b-\x1f\x7f]/.test(value)
    && !/^[!/]/.test(value);
}

/** Kanał „wpisz do terminala" (POST /api/terminal/send, krok 11): tryb `line` — jedna linia. */
export const TERMINAL_LINE_MAX_CHARS = 1000;

/** Kanał „wpisz do terminala" do Terminal.app: maks. długość tekstu (każdy tryb). `do script`
 *  dostarcza tekst+CR bez bracketed paste; E2E 19.10 (Claude Code 2.1.303): ~28 znaków wysłane od
 *  razu, 181 znaków — TUI wziął kawałek za wklejkę i połknął Enter (stąd druga faza Entera w
 *  InputService). Podniesienie limitu dopiero po nowym E2E na sprzęcie — zmiana wyłącznie tutaj. */
export const TERMINAL_APP_MAX_CHARS = 200;

/** Znaki, których kanał „wpisz do terminala" nie przepuszcza w żadnym trybie: wszystkie znaki
 *  sterujące C0/C1 i DEL (\p{Cc}: m.in. \t, \n, ESC, U+009B = 8-bitowy CSI), separatory linii
 *  i akapitu (U+2028/U+2029) oraz znaki kierunku tekstu (LRM/RLM, ALM, LRE…RLO, LRI…PDI) — te
 *  ostatnie zmieniają to, co człowiek widzi w edytorze, względem tego, co dostaje agent.
 *  `do script` w Terminal.app dostarcza je do TUI bez zmian (review kroku 11). */
export const TERMINAL_UNSAFE_CHARS = /[\p{Cc}\u2028\u2029\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/u;

/** Tekst trybu `line`: reguły promptu Glauki (bez komend `/` i `!`), ale wyłącznie jedna linia
 *  ≤ TERMINAL_LINE_MAX_CHARS i bez TERMINAL_UNSAFE_CHARS (w tym tabulatora — w Terminal.app
 *  `do script` wpisałby go do TUI jako dopełnianie). */
export function validTerminalLine(value: unknown): value is string {
  return validCommanderPrompt(value) && value.length <= TERMINAL_LINE_MAX_CHARS && !TERMINAL_UNSAFE_CHARS.test(value);
}

// ── Zadania `POST /api/tasks` (spec D1 v2 §4.2, §5.2–5.3, §7.4; K0-17, K0-21a) ──
// Identyfikatory i tytuł zadania: wspólne dla demona (trasy, TaskRunner, zrzuty), strony tablicy
// i hosta moduleONE.app (regex zrzutu powtarza `MOCore/Capture/CaptureLogic.swift`).

/** Maksymalna długość tytułu zadania (`--name`, przypięta nazwa wiersza tablicy), w punktach kodowych. */
export const TASK_TITLE_MAX = 48;

/** `clientId` ciała `POST /api/tasks` (K0-17): wymagany klucz idempotencji (duplikat ≤60 s), 16–64 znaki. */
export const CLIENT_ID_RE = /^[A-Za-z0-9_-]{16,64}$/;

/** Identyfikator projektu z rejestru (`projectId`, spec D1 v2 §5.2): `p_` + 8 znaków hex. */
export const PROJECT_ID_RE = /^p_[0-9a-f]{8}$/;

/** Identyfikator zadania (`TaskRec.id`, spec D1 v2 §7.4; nazwa podkatalogu `captures/<taskId>/`): `t_` + 8 znaków hex. */
export const TASK_ID_RE = /^t_[0-9a-f]{8}$/;

/** Identyfikator sesji Claude Code (`--session-id`, `resume`): UUID, jak `UUID_RE` w `dock-server.ts`. */
export const SID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Nazwa zrzutu ekranu **bez rozszerzenia** (K0-21a; plik to `captures/<name>.png`): `YYYYMMDD-HHMMSS-xxxxxx`
 *  — czas lokalny i 6 znaków `[a-z0-9]` z generatora losowego hosta. Do demona idzie sama nazwa, ścieżkę
 *  składa demon (spec D1 v2 D1-10), więc regex jest jedyną bramką przeciw ścieżkom spoza katalogu. */
export const CAPTURE_NAME_RE = /^\d{8}-\d{6}-[a-z0-9]{6}$/;

/** Końcówka obcinana przed „…”, żeby nie zostawić „sprawdź,…”. */
const TITLE_TAIL = /[\s,;:–—-]+$/u;
/** Granice linii: CRLF, CR, LF, NEL oraz separatory linii i akapitu Unicode. */
const TITLE_LINE_BREAK = /\r\n|[\r\n\x85\p{Zl}\p{Zp}]/u;
/** Znak sterujący C0/C1 (w tym \t) — w tytule zamieniany na spację. */
const TITLE_CONTROL_CHAR = /\p{Cc}/u;

/** Tytuł zadania liczony przez demona z polecenia (spec D1 v2 §5.3: „tytuł z pierwszej linii, ≤48 znaków”).
 *  Pierwsza linia z widoczną treścią; znaki sterujące → spacja, pozostałe TERMINAL_UNSAFE_CHARS (znaki
 *  kierunku tekstu) usunięte, białe znaki zwinięte do jednej spacji. Dłuższa niż TASK_TITLE_MAX → cięcie na
 *  ostatniej spacji (gdy nie zjada więcej niż połowy okna) albo w środku słowa, plus „…”; wynik ma
 *  ≤ TASK_TITLE_MAX punktów kodowych i nie rozcina par zastępczych. Pusty wynik tylko dla tekstu bez znaków
 *  widocznych — wołający podstawia wtedy własną etykietę (np. projektu). Tytuł idzie do argv jako osobny
 *  element, bez powłoki. */
export function taskTitleOf(prompt: string): string {
  for (const raw of String(prompt).split(TITLE_LINE_BREAK)) {
    let clean = "";
    for (const ch of raw) clean += !TERMINAL_UNSAFE_CHARS.test(ch) ? ch : TITLE_CONTROL_CHAR.test(ch) ? " " : "";
    const line = clean.replace(/\s+/g, " ").trim();
    if (line) return clipTitle(line);
  }
  return "";
}

function clipTitle(line: string): string {
  const cps = Array.from(line);
  if (cps.length <= TASK_TITLE_MAX) return line;
  const room = TASK_TITLE_MAX - 1;
  let head = cps.slice(0, room);
  if (cps[room] !== " ") {
    const space = head.lastIndexOf(" ");
    if (space >= Math.floor(room / 2)) head = head.slice(0, space);
  }
  const text = head.join("").replace(TITLE_TAIL, "");
  return (text || cps.slice(0, room).join("")) + "…";
}
