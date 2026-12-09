/** Próg uwagi (UX1 P4): dźwięk i powiadomienia dopiero po turze ≥ 60 s (jak wygaszacz). Dźwięk alarmu obserwowanego, baner macOS i auto-rozwinięcie widgetu po „skończył / czeka” tylko
 *  wtedy, gdy tura agenta trwała co najmniej tyle. Krótka tura (`/effort`, szybka odpowiedź) nie budzi niczego —
 *  kropka zmienia kolor jak dotąd, wpis alarmu zostaje (z `quiet: true`).
 *
 *  Jedno miejsce progu: stała `ATTENTION_MIN_TURN_MS` jest wartością domyślną ustawienia tablicy `attentionMinTurnMs`
 *  (`POST /api/settings`, w settings.json `dock.dockAttentionMinTurnMs`). Czyta je `FocusController` (alarm, dźwięk,
 *  pole `quiet` dla widgetu) i `NoticeController` (banery). Widget nie liczy progu sam — bierze `quiet` z alarmu.
 *
 *  Miejsce na wariant z bezczynnością właściciela (do wywiadu UX1): `attentionWorthy` przyjmuje już
 *  `ownerIdleMs`, ale dziś go nie używa. */
export const ATTENTION_MIN_TURN_MS = 60_000;
/** Górna granica ustawienia (30 min); 0 = każda tura budzi (jak przed UX1). */
export const ATTENTION_MIN_TURN_MAX_MS = 30 * 60_000;

/** Ustawienie z pliku / żądania → poprawny próg (zła wartość = domyślny). */
export function sanitizeAttentionMinTurnMs(v: unknown): number {
  return typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= ATTENTION_MIN_TURN_MAX_MS ? v : ATTENTION_MIN_TURN_MS;
}

/** Czy przejście po turze długości `turnMs` zasługuje na dźwięk / baner / rozwinięcie.
 *  `turnMs` null = długość nieznana (np. przejście bez zaobserwowanej pracy) → nie budzi.
 *  `ownerIdleMs` — miejsce na wariant z bezczynnością właściciela (UX1, wywiad); dziś bez wpływu. */
export function attentionWorthy(turnMs: number | null, minTurnMs: number, _ownerIdleMs: number | null = null): boolean {
  if (minTurnMs <= 0) return true;
  return turnMs !== null && Number.isFinite(turnMs) && turnMs >= minTurnMs;
}

// ── Runda 2 widgetu (D6): kto może przerwać ────────────────────────────────────────────────
// Przerywać (karta/dźwięk/rozwinięcie) może agent z WŁĄCZONYM DZWONKIEM albo workflow, i tylko po turze ≥ 60 s;
// bez warunku „wygaszacza”. Jedna reguła dla alarmu (`FocusController`: `quiet`, dźwięk, rozwinięcie widgetu)
// i banerów macOS (`NoticeController`). Od WP-FOLLOW-CUSTOMIZE (16.11) dzwonkiem jest Follow (`core/follow.ts`,
// `POST /api/follow`), a sam workflow nie przerywa (§9 P1 → B).

/** Ile po końcu przebiegu workflow sesja nadal „jest workflowem” (koniec przebiegu i tura podsumowania). */
export const WORKFLOW_INTERRUPT_WINDOW_MS = 5 * 60_000;

/** Tura zaczęta najpóźniej tyle ms po końcu przebiegu to jeszcze tura podsumowania tego przebiegu (agent dostaje
 *  wynik workflowu i od razu go streszcza). Tura zaczęta później jest nową pracą — przebieg jej nie „przedłuża”. */
export const WORKFLOW_FOLLOWUP_MS = 60_000;

/** Minimalny kształt przebiegu (WorkflowRun z `workflows.ts`) potrzebny regule; `endedAt` dokłada gałąź FOCUS-WF. */
export interface WorkflowLike { state: string; startedAt: number; updatedAt: number; endedAt?: number | null }

/** Długość przebiegu workflow, który teraz „przerywa”: biegnący albo zakończony ≤ 5 min temu (najdłuższy z nich);
 *  null = sesja nie ma takiego przebiegu. Dla workflowu turą jest cały przebieg, nie krótka tura podsumowania.
 *  `turnStartedAt` (początek bieżącej tury, gdy znany): zakończony przebieg liczy się tylko dla tury, która zaczęła
 *  się przed jego końcem albo najpóźniej WORKFLOW_FOLLOWUP_MS po nim — krótka, niezwiązana tura w oknie 5 min nie
 *  przerywa. Nieznany początek tury = samo okno 5 min (jak dotąd). */
export function workflowTurnMs(runs: readonly WorkflowLike[] | null | undefined, now: number, turnStartedAt: number | null = null): number | null {
  if (!Array.isArray(runs)) return null;
  let best: number | null = null;
  for (const r of runs) {
    if (!r || typeof r.startedAt !== "number" || typeof r.updatedAt !== "number") continue;
    const running = r.state === "running";
    const end = typeof r.endedAt === "number" && Number.isFinite(r.endedAt) ? r.endedAt : r.updatedAt;
    if (!running && now - end > WORKFLOW_INTERRUPT_WINDOW_MS) continue;
    if (!running && typeof turnStartedAt === "number" && Number.isFinite(turnStartedAt) && turnStartedAt > end + WORKFLOW_FOLLOWUP_MS) continue;
    const ms = Math.max(0, (running ? now : end) - r.startedAt);
    if (best === null || ms > best) best = ms;
  }
  return best;
}

/** Źródło prawa do przerwania: dzwonek (pin) i ewentualny workflow (długość przebiegu). */
export interface InterruptSource { bell: boolean; workflowMs: number | null }

/** D6 w jednym miejscu, po WP-FOLLOW-CUSTOMIZE (§9 P1 → B: workflow agenta nieśledzonego tylko zmienia kolor kropki;
 *  nie staje po stronie śledzonych i nie przerywa): przerywa wyłącznie ŚLEDZONY (`bell` = agent śledzony
 *  wprost albo przez grupę) i tylko po turze ≥ próg (`attentionWorthy`). Workflow nie daje już prawa do przerwania sam —
 *  wydłuża tylko turę śledzonego: liczy się dłuższa z (tura, przebieg). `turnMs` null = nieznana tura (bez workflowu →
 *  nie przerywa). */
export function mayInterrupt(src: InterruptSource, turnMs: number | null, minTurnMs: number): boolean {
  const wf = src.workflowMs !== null && Number.isFinite(src.workflowMs);
  if (!src.bell) return false;
  const t = wf ? Math.max(turnMs ?? 0, src.workflowMs as number) : turnMs;
  return attentionWorthy(t, minTurnMs);
}

// ── R3 (S7: krótka tura, np. po zmianie effort, nie przerywa) ──────
/** Krótka tura (S7) w jednym miejscu: tura o ZNANEJ długości krótszej niż próg uwagi. Koniec krótkiej tury nie daje
 *  alarmu `done`, dźwięku ani karty TO REVIEW; wiersz zostaje `done` (z `shortTurn`). `minTurnMs` 0 = reguła wyłączona; nieznana
 *  długość (`null`) = nie krótka (zachowanie jak dotąd). Ten sam próg co D6 (`attentionMinTurnMs`, domyślnie 60 s). */
export function isShortTurn(turnMs: number | null | undefined, minTurnMs: number): boolean {
  if (!(minTurnMs > 0)) return false;
  return typeof turnMs === "number" && Number.isFinite(turnMs) && turnMs >= 0 && turnMs < minTurnMs;
}

/** S7 dla wiersza w jednym miejscu (weryfikacja C1: `DockCore.observeR3` i `FocusController` liczyły wyłączenie
 *  workflowu inaczej i potrafiły zostawić wiersz `done` bez alarmu). Krótka tura (`isShortTurn`) podlega regule, chyba
 *  że sesja ma BIEGNĄCY przebieg albo przebieg tej tury (`workflowTurnMs` z `turnStartedAt`) trwał co najmniej próg —
 *  wtedy turą jest przebieg. `turnStartedAt` null = nieznany początek (samo okno 5 min, jak `workflowTurnMs`). */
export function shortTurnApplies(turnMs: number | null | undefined, runs: readonly WorkflowLike[] | null | undefined, now: number,
  turnStartedAt: number | null, minTurnMs: number): boolean {
  if (!isShortTurn(turnMs, minTurnMs)) return false;
  if (Array.isArray(runs) && runs.some((r) => r && r.state === "running")) return false;
  const wf = workflowTurnMs(runs, now, turnStartedAt);
  return !(wf !== null && wf >= minTurnMs);
}
