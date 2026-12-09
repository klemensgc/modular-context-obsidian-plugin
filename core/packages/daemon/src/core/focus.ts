/** Runda focus (K0-54, K0-55, K0-58; WP-FOCUS F1): obserwacja agentów z alarmem i zamykanie sesji
 *  agenta z karencją.
 *
 *  - **Obserwacja**: do `WATCH_MAX` (5) identyfikatorów wierszy, trwale w ustawieniach demona
 *    (`dockWatched`). Przejście obserwowanego wiersza do grupy `done` albo `needs` (wejście do grupy,
 *    nie każdy odczyt; pierwsza obserwacja po starcie albo po włączeniu to tylko punkt odniesienia)
 *    → wpis w `alarms` + jeden dźwięk (wstrzykiwany `play`; w demonie `/usr/bin/afplay` w tle).
 *    Alarm zdejmuje `ack(id)`, wyłączenie obserwacji albo wykonane zamknięcie.
 *  - **Zamykanie**: `close(ids, confirm)` sprawdza wiersze (nieznany / bez potwierdzonego PID → 404
 *    `no-process`, pracujący bez `confirm` → 409 `needs-confirm`), potwierdza PID procesu agenta
 *    (wstrzykiwany `confirm`) i planuje SIGTERM za `graceMs` (5 s). `undo(closeId)` w tym oknie
 *    anuluje. Tuż przed sygnałem PID jest potwierdzany ponownie (`recheck`: ten sam proces, nie
 *    ponownie użyty numer); po `killAfterMs` (5 s) bez wyjścia — SIGKILL po kolejnym `recheck`.
 *    Sygnał wysyła wyłącznie wstrzykiwany `kill`, więc testy nigdy nie zabijają prawdziwych procesów.
 *  - **Komentarz Glauki** (WP-DESKTOP DT-12, K0-79): opcjonalne `remark: {tone, text}` na wpisie alarmu, z szablonu
 *    (`glauka-remarks.ts`) w języku profilu; słowa sędziego dochodzą przy kolejnych przeglądach, jeśli werdykt
 *    przyjdzie w ciągu 8 s od alarmu. Zero wywołań modelu. Bez `deps.remarks` albo z wyłączonym `glauka` pola nie ma.
 *  - **Próg uwagi** (UX1 P4, `attention.ts`): wpis alarmu niesie `turnMs` (długość tury, która się skończyła; null =
 *    nieznana) i `quiet` (tura krótsza niż `minTurnMs()`, domyślnie 60 s). Cichy alarm nie dzwoni, a widget go nie
 *    rozwija — kropka i tak zmienia kolor. Początek tury = zaobserwowane wejście do `working`: nie wcześniej niż
 *    ostatni przegląd, w którym wiersz jeszcze nie pracował (`elapsedMs` liczy się od ostatniego PRAWDZIWEGO promptu —
 *    `/effort`, `/model` i task-notification go nie przesuwają, więc sam zawyżałby krótką chwilę pracy do długiej
 *    tury). Samo `now - elapsedMs` tylko bez wcześniejszej obserwacji (włączenie obserwacji, restart demona).
 *    Przejście bez zaobserwowanej pracy = długość nieznana = cicho.
 *  - **Kto przerywa** (runda 2 widgetu, D6; `attention.ts` → `mayInterrupt`): z `deps.interrupt` przegląd śledzi
 *    obserwowanych ORAZ wiersze z dzwonkiem albo z workflowem (biegnącym lub zakończonym ≤ 5 min temu). `quiet` =
 *    nie (dzwonek albo workflow) i tura ≥ próg; dla workflowu turą jest cały przebieg. Obserwowany dostaje wpis
 *    alarmu jak dotąd (cichy, gdy nie przerywa); wiersz spoza obserwowanych — tylko alarm, który przerywa. Bez
 *    `deps.interrupt` (tryb sprzed rundy 2, testy) obserwowany przerywa po samej turze ≥ próg, jak w UX1.
 *  - **Krótka tura** (R3 S7, `attention.ts` → `isShortTurn`): koniec tury o ZNANEJ długości krótszej niż próg (dla
 *    workflowu: dłuższa z tury i przebiegu) nie daje wpisu `done` w ogóle — także obserwowanemu (dotąd cichy wpis).
 *    `needs` po krótkiej turze bez zmian; nieznana długość jak dotąd. Wyłączenie workflowu = `shortTurnApplies`, ta sama
 *    funkcja co w `DockCore.observeR3`. Pauza `working → needs → working` bez nowego promptu to ta sama tura (początek
 *    przywracany jak w `TurnClock`). Wyjście wiersza z `needs` zdejmuje nieaktualny alarm `needs` (poza alarmem
 *    superagenta) — odpowiedź na pytanie w terminalu nie zostawia „Odpowiedz, żeby działał dalej” przy wierszu.
 *  - **Alarm superagenta** (R3, `raise`): głośny wpis bez progu tury (`source: "superagent"`, `reason` = kod blokady)
 *    — C2 woła go przez `R3Bridge.raiseAlarm` przy blokadzie auto, limicie 5 i zgodzie/planie w sesji auto.
 *  - **Wyciszenie auto** (R3, `interrupt.muted`): sesja prowadzona teraz przez superagenta nie przerywa końcem tury.
 *  - Audyt (`log`): klasy zdarzeń, liczby i pidy — bez nazw, treści i ścieżek. */
import { randomUUID } from "node:crypto";
import { execFile } from "node:child_process";
import type { DockAgent } from "./dock-server";
import type { Language } from "../settings-store";
import { glaukaRemark, REMARK_VERDICT_WINDOW_MS, type GlaukaRemark, type GlaukaRemarkSource } from "./glauka-remarks";
import { ATTENTION_MIN_TURN_MS, attentionWorthy, mayInterrupt, shortTurnApplies, workflowTurnMs } from "./attention";

export const WATCH_MAX = 5;
export const CLOSE_GRACE_MS = 5_000;
export const KILL_AFTER_MS = 5_000;
/** Maksymalna liczba identyfikatorów w jednym zamknięciu (jak /api/retry). */
export const CLOSE_MAX_IDS = 64;
/** Domyślny dźwięk alarmu (systemowy, jest na każdym macOS). */
export const ALARM_SOUND_FILE = "/System/Library/Sounds/Glass.aiff";
const ID_RE = /^(p:\d{1,4}:\d{1,7}|c:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127})$/;
export const CLOSE_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type FocusAlarmKind = "done" | "needs";
/** `remark` (DT-12): komentarz Glauki; brak = Glauka wyłączona albo stary demon (stara strona pole ignoruje).
 *  `turnMs` / `quiet` (UX1 P4): długość zakończonej tury (null = nieznana) i „krótka tura — bez dźwięku i rozwinięcia”. */
export interface FocusAlarm {
  id: string; kind: FocusAlarmKind; at: number; turnMs: number | null; quiet: boolean; remark?: GlaukaRemark;
  /** R3: alarm podniesiony przez `raise` (superagent woła właściciela); brak = zwykłe przejście wiersza. */
  source?: "superagent";
  /** R3: kod blokady superagenta (np. `never:push`, `limit`). */
  reason?: string;
}
export interface FocusClosing { closeId: string; ids: string[]; at: number }
export interface FocusState { watched: string[]; alarms: FocusAlarm[]; closing: FocusClosing[] }

/** Potwierdzony proces agenta pod zamknięcie: pid i chwila startu procesu (ochrona przed ponownym użyciem pidu). */
export interface CloseTarget { id: string; sid: string; pid: number; startedAt: number | null }

/** Błąd tras focus: status HTTP + ciało odpowiedzi (kontrakt WP-FOCUS). */
export class FocusError extends Error {
  constructor(readonly status: number, readonly body: { error: string; ids?: string[] }) { super(body.error); }
}

export interface FocusDeps {
  now?: () => number;
  /** Żywe wiersze tablicy (DockCore.collect). */
  rows(): DockAgent[];
  /** PID procesu agenta tej sesji po świeżym odczycie tabeli procesów; null = brak potwierdzenia. */
  confirm(row: DockAgent): Promise<CloseTarget | null>;
  /** Ten sam proces nadal żyje i nadal jest agentem tej sesji (świeży odczyt tuż przed sygnałem). */
  recheck(target: CloseTarget): Promise<boolean>;
  /** Wysłanie sygnału. Jedyne miejsce, które dotyka procesów — w testach atrapa. */
  kill(pid: number, signal: "SIGTERM" | "SIGKILL"): void;
  /** Jeden sygnał dźwiękowy w tle (bez czekania); null = bez dźwięku. */
  play: (() => void) | null;
  /** Ustawienie `alarmSound` (czytane przy każdym alarmie). */
  soundOn(): boolean;
  /** Próg uwagi w ms (ustawienie `attentionMinTurnMs`, czytane przy każdym alarmie); brak = `ATTENTION_MIN_TURN_MS`. */
  minTurnMs?: () => number;
  /** Zapis listy obserwowanych (ustawienia demona). */
  saveWatched(ids: string[]): Promise<void>;
  /** Runda 2 (D6): dzwonek wiersza (`watched` = czy wiersz jest obserwowany) i czy jakikolwiek dzwonek jest włączony
   *  (zegar demona przegląda wiersze także bez obserwowanych). Brak = reguła sprzed rundy 2. */
  interrupt?: { bell(row: DockAgent, watched: boolean): boolean; any(): boolean;
    /** R3 (`R3Bridge.autoQuiet`): sesja prowadzona teraz przez superagenta — koniec jej tury nie przerywa (wpis cichy). */
    muted?(row: DockAgent): boolean };
  /** WP-FOLLOW-CUSTOMIZE (§2.6): obserwowani wyliczani z jednego zbioru Follow — id wierszy śledzonych agentów (≤ 5) z tej
   *  samej migawki. Z tym hakiem lista nie jest czytana z ustawień ani zapisywana (`load`, `watch` i `saveWatched` są
   *  martwe), a przegląd zaczyna się od uzgodnienia listy. Brak = obserwacja sprzed Follow (testy, tryb embedded). */
  watchedFrom?(rows: DockAgent[]): string[];
  /** Komentarze Glauki (DT-12): `on` = ustawienie `glauka` (czytane przy każdym odczycie stanu), `language` = język
   *  profilu. Brak = alarmy bez pola `remark` (tryb embedded i testy sprzed DT-12). */
  remarks?: { on(): boolean; language(): Language };
  /** Sesja wiersza ma licznik poleceń w tle z ostatniego Stopu. Krótka tura, która zaczęła się bez prawdziwego promptu
   *  przy takim liczniku (tura `<task-notification>`), nie zdejmuje alarmu po poprzedniej turze. Brak = nigdy. */
  background?(row: DockAgent): boolean;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
  graceMs?: number;
  killAfterMs?: number;
}

interface PendingClose extends FocusClosing {
  targets: CloseTarget[]; timer: ReturnType<typeof setTimeout>;
  /** Zamknięcie bez `confirm`: w `execute` cel, który w karencji zaczął pracować albo czekać na właściciela, jest pomijany. */
  confirm: boolean;
  /** Wiersze, które w chwili planowania już pracowały albo czekały (świadomy wybór, bez ponownego sprawdzania). */
  busyAtStart: Set<string>;
}

const alarmKind = (group: string): FocusAlarmKind | null => group === "done" ? "done" : group === "needs" ? "needs" : null;

/** Lista obserwowanych z ustawień (ręcznie edytowalny plik): tylko poprawne identyfikatory, bez powtórek, najwyżej 5. */
export function sanitizeWatched(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const out: string[] = [];
  for (const v of raw) if (typeof v === "string" && ID_RE.test(v) && !out.includes(v) && out.length < WATCH_MAX) out.push(v);
  return out;
}

export class FocusController {
  private readonly now: () => number;
  private readonly graceMs: number;
  private readonly killAfterMs: number;
  private watchedIds: string[] = [];
  private alarmsById = new Map<string, FocusAlarm>();
  /** Źródło komentarza alarmu (czy słowa sędziego już doszły); znika razem z obiektem alarmu. */
  private remarkSource = new WeakMap<FocusAlarm, GlaukaRemarkSource>();
  /** Ostatnia znana grupa obserwowanego wiersza; brak wpisu = jeszcze bez punktu odniesienia. */
  private lastGroup = new Map<string, string>();
  /** Początek bieżącej tury obserwowanego (ms epoch), dopóki pracuje; znika po alarmie. */
  private workingSince = new Map<string, number>();
  /** Chwila ostatniego przeglądu wiersza (dolna granica początku tury przy zaobserwowanym wejściu do `working`). */
  private lastSeenAt = new Map<string, number>();
  /** Długość ostatniej zakończonej tury: zmiana grupy bez nowej pracy (np. werdykt `error` po `done`) to ta sama tura. */
  private lastTurnMs = new Map<string, number | null>();
  /** Tura przerwana przez `needs` (zgoda, pytanie): początek i ostatni przegląd w pracy — `needs → working` bez nowego
   *  promptu przywraca początek (weryfikacja C1, MAJOR 1). */
  private paused = new Map<string, { since: number; lastWorkingAt: number }>();
  /** Bieżąca tura zaczęła się bez prawdziwego promptu przy liczniku poleceń w tle (tura `<task-notification>`). */
  private bgTurn = new Set<string>();
  private pending = new Map<string, PendingClose>();
  /** Wiersze zarezerwowane przez trwające zamknięcie (od wyboru do odliczania albo odmowy): drugie równoczesne
   *  żądanie dla tej samej sesji ich nie widzi, więc nie powstaje drugie odliczanie, którego Undo z karty nie zatrzyma. */
  private reserved = new Set<string>();
  /** Runda 2 (D6): śledzone spoza obserwowanych (dzwonek albo workflow), z ostatniego przeglądu. */
  private extraIds = new Set<string>();
  /** Ostatni przegląd widział wiersz z workflowem, który przerywa (zegar demona ma dalej przeglądać). */
  private sawWorkflow = false;
  private killTimers = new Set<ReturnType<typeof setTimeout>>();
  private stopped = false;

  constructor(private readonly deps: FocusDeps) {
    this.now = deps.now ?? Date.now;
    this.graceMs = deps.graceMs ?? CLOSE_GRACE_MS;
    this.killAfterMs = deps.killAfterMs ?? KILL_AFTER_MS;
  }

  /** Lista z ustawień (start demona, ponowny odczyt). Punkty odniesienia znikają: po restarcie nie dzwonimy za stare stany. */
  load(ids: unknown): void {
    this.watchedIds = sanitizeWatched(ids);
    // Śledzeni z dzwonkiem albo workflowem (runda 2) zachowują punkt odniesienia i alarm.
    const keep = (id: string) => this.watchedIds.includes(id) || this.extraIds.has(id);
    for (const id of [...this.lastGroup.keys()]) if (!keep(id)) this.lastGroup.delete(id);
    for (const id of [...this.workingSince.keys()]) if (!keep(id)) this.workingSince.delete(id);
    for (const id of [...this.lastSeenAt.keys()]) if (!keep(id)) this.lastSeenAt.delete(id);
    for (const id of [...this.lastTurnMs.keys()]) if (!keep(id)) this.lastTurnMs.delete(id);
    for (const id of [...this.paused.keys()]) if (!keep(id)) this.paused.delete(id);
    for (const id of [...this.alarmsById.keys()]) if (!keep(id)) this.alarmsById.delete(id);
  }

  watched(): string[] { return [...this.watchedIds]; }
  /** Czy przegląd wierszy ma sens (zegar demona i GET /api/agents): obserwowani, dzwonek, workflow albo alarm spoza
   *  obserwowanych. */
  wants(): boolean {
    if (this.watchedIds.length || this.extraIds.size || this.sawWorkflow) return true;
    try { return this.deps.interrupt?.any() === true; } catch { return false; }
  }
  isWatched(id: string): boolean { return this.watchedIds.includes(id); }

  state(): FocusState {
    const remarksOn = this.remarksOn();
    return {
      watched: this.watched(),
      alarms: [...this.alarmsById.values()].sort((a, b) => a.at - b.at).map(({ remark, ...a }) =>
        (remarksOn && remark ? { ...a, remark: { ...remark } } : { ...a })),
      closing: [...this.pending.values()].map(({ closeId, ids, at }) => ({ closeId, ids: [...ids], at })),
    };
  }

  // ── Obserwacja i alarm ──────────────────────────────────────────────────────

  /** POST /api/watch. Włączenie: wiersz musi istnieć (404 `unknown`), szósty → 409 `limit`. */
  async watch(id: string, on: boolean): Promise<string[]> {
    if (on) {
      if (!this.watchedIds.includes(id)) {
        if (this.watchedIds.length >= WATCH_MAX) throw new FocusError(409, { error: "limit" });
        const row = this.deps.rows().find((r) => r.id === id && !r.closed);
        if (!row) throw new FocusError(404, { error: "unknown", ids: [id] });
        this.watchedIds = [...this.watchedIds, id];
        // Punkt odniesienia: obserwacja włączona na skończonym agencie nie dzwoni od razu.
        this.lastGroup.set(id, row.group);
        this.trackTurn(row, undefined);
        this.lastSeenAt.set(id, this.now());
        await this.persist();
        this.deps.log?.("focus.watch", { on: true, n: this.watchedIds.length });
      }
    } else if (this.watchedIds.includes(id)) {
      this.watchedIds = this.watchedIds.filter((w) => w !== id);
      this.lastGroup.delete(id);
      this.workingSince.delete(id);
      this.lastSeenAt.delete(id);
      this.lastTurnMs.delete(id);
      this.paused.delete(id);
      this.alarmsById.delete(id);
      await this.persist();
      this.deps.log?.("focus.watch", { on: false, n: this.watchedIds.length });
    }
    return this.watched();
  }

  /** POST /api/alarm/ack: zdejmuje alarm (idempotentnie). */
  ack(id: string): void {
    if (this.alarmsById.delete(id)) this.deps.log?.("focus.alarm.ack", {});
  }

  /** Przegląd wierszy (z listAgents i z zegara demona): wejście obserwowanego do `done`/`needs` → alarm; jeden dźwięk,
   *  jeśli któryś nowy alarm nie jest cichy (tura ≥ próg uwagi, UX1 P4). */
  observe(rows: DockAgent[]): void {
    if (this.stopped) return;
    if (this.deps.watchedFrom) this.syncWatched(rows);
    const interrupt = this.deps.interrupt;
    const extra = interrupt ? this.trackedExtra(rows, interrupt) : new Set<string>();
    if (!this.watchedIds.length && !extra.size) return;
    let rang = false;
    const minTurnMs = this.safeMinTurnMs();
    for (const id of [...this.watchedIds, ...extra]) {
      const watched = this.watchedIds.includes(id);
      const row = rows.find((r) => r.id === id);
      // Brak wiersza (zamknięty, zarchiwizowany, chwilowo niewidoczny): bez zmiany punktu odniesienia.
      if (!row || row.closed) continue;
      const prev = this.lastGroup.get(id);
      this.lastGroup.set(id, row.group);
      const started = this.workingSince.get(id) ?? null;
      const bgTurn = this.bgTurn.has(id);
      const prevSeen = this.lastSeenAt.get(id) ?? null;
      this.trackTurn(row, prev);
      // Tura samego polecenia w tle trzyma długość poprzedniej tury do swojego końca (krótka jej nie nadpisuje).
      if (row.group === "working" && !this.bgTurn.has(id)) this.lastTurnMs.delete(id);
      this.lastSeenAt.set(id, this.now());
      if (row.group !== "working" && row.group !== "needs") this.bgTurn.delete(id);
      if (prev === row.group) { this.refineRemark(row); continue; }
      if (prev === undefined) continue;
      if (row.group === "needs") {
        if (prev === "working" && started !== null) this.paused.set(id, { since: started, lastWorkingAt: prevSeen ?? this.now() });
      } else {
        if (row.group !== "working") this.paused.delete(id);
        if (prev === "needs") this.dropStaleNeeds(id);
      }
      const kind = alarmKind(row.group);
      if (!kind) continue;
      const at = this.now();
      // done → needs bez nowej pracy (werdykt sędziego `error` po końcu tury) = ta sama tura; inne przejścia bez
      // zaobserwowanej pracy (np. szybka odpowiedź po pytaniu) mają długość nieznaną.
      const turnMs = started !== null ? Math.max(0, at - started)
        : prev === "done" && kind === "needs" ? (this.lastTurnMs.get(id) ?? null) : null;
      // Zakończony workflow liczy się tylko dla tury, która go niosła albo podsumowała (WORKFLOW_FOLLOWUP_MS).
      const turnStartedAt = started ?? (turnMs !== null ? at - turnMs : null);
      const workflowMs = workflowTurnMs(row.workflows, at, turnStartedAt);
      const muted = !!interrupt && this.safeMuted(interrupt, row);
      const quiet = muted || (interrupt
        ? !mayInterrupt({ bell: this.safeBell(interrupt, row, watched), workflowMs }, turnMs, minTurnMs)
        : !attentionWorthy(turnMs, minTurnMs));
      this.workingSince.delete(id);
      // R3 S7: krótka tura (znana długość < próg) nie daje wpisu `done`. Sesja z workflowem (biegnącym albo zakończonym
      // ≤ 5 min temu) nie podlega regule — dla niej turą jest przebieg (tak samo jak w DockCore.collect).
      const short = kind === "done" && shortTurnApplies(turnMs, row.workflows, at, turnStartedAt, minTurnMs);
      // Krótka tura samego polecenia w tle zostawia długość poprzedniej tury (późniejsze `done → needs` bez pracy).
      if (!(short && bgTurn)) this.lastTurnMs.set(id, turnMs);
      if (short) {
        // Wiersz zostaje `done` (zielona kropka), ale bez wpisu. Alarm superagenta zdejmuje wyłącznie ack.
        // Zapis `turn.short` robi DockCore (raz na turę, dla każdego wiersza). Tura samego polecenia w tle zostawia
        // alarm po turze, która je uruchomiła.
        if (!bgTurn && this.alarmsById.get(id)?.source !== "superagent") this.alarmsById.delete(id);
        continue;
      }
      // Spoza obserwowanych: wpis tylko wtedy, gdy przerywa (cichy wpis zostaje wyłącznie dla tarczy obserwowanego).
      if (!watched && quiet) continue;
      const alarm: FocusAlarm = { id, kind, at, turnMs, quiet };
      this.alarmsById.set(id, alarm);
      this.deps.log?.("focus.alarm", { kind, quiet, watched });
      this.setRemark(alarm, row, true);
      if (!quiet) rang = true;
    }
    if (rang && this.deps.play && this.safeSoundOn()) {
      try { this.deps.play(); } catch { /* dźwięk jest dodatkiem */ }
    }
  }

  /** Follow (§2.6): lista obserwowanych = śledzeni agenci tej migawki. Wiersz, który przestał być śledzony, traci punkt
   *  odniesienia i alarm (jak dawne „Unwatch”), chyba że nadal przerywa przez śledzoną grupę (zostaje w `extraIds`). Nowo
   *  śledzony zaczyna od punktu odniesienia (pierwszy przegląd nie dzwoni). */
  private syncWatched(rows: DockAgent[]): void {
    let ids: string[];
    try { ids = sanitizeWatched(this.deps.watchedFrom!(rows)); } catch { return; }
    const interrupt = this.deps.interrupt;
    for (const id of this.watchedIds) {
      if (ids.includes(id)) continue;
      const row = rows.find((r) => r.id === id && !r.closed);
      if (row && interrupt && this.safeBell(interrupt, row, false)) { this.extraIds.add(id); continue; }
      this.lastGroup.delete(id);
      this.workingSince.delete(id);
      this.lastSeenAt.delete(id);
      this.lastTurnMs.delete(id);
      this.paused.delete(id);
      if (this.alarmsById.get(id)?.source !== "superagent") this.alarmsById.delete(id);
    }
    this.watchedIds = ids;
  }

  /** Runda 2 (D6): wiersze spoza obserwowanych, które mogą przerwać — dzwonek albo workflow — plus te, których wiersz
   *  chwilowo zniknął (przerwa hosta) albo mają niepotwierdzony alarm. Wypadające tracą punkt odniesienia. */
  private trackedExtra(rows: DockAgent[], interrupt: NonNullable<FocusDeps["interrupt"]>): Set<string> {
    const now = this.now();
    const next = new Set<string>();
    let wf = false;
    for (const r of rows) {
      if (r.closed || this.watchedIds.includes(r.id)) continue;
      const hasWf = workflowTurnMs(r.workflows, now) !== null;
      if (hasWf) wf = true;
      if (hasWf || this.safeBell(interrupt, r, false)) next.add(r.id);
    }
    for (const id of this.extraIds) {
      if (next.has(id) || this.watchedIds.includes(id)) continue;
      if (!rows.some((r) => r.id === id && !r.closed) || this.alarmsById.has(id)) { next.add(id); continue; }
      this.lastGroup.delete(id);
      this.workingSince.delete(id);
      this.lastSeenAt.delete(id);
      this.lastTurnMs.delete(id);
      this.paused.delete(id);
    }
    // Zamknięty wiersz spoza obserwowanych przestaje być śledzony.
    for (const id of [...next]) if (rows.some((r) => r.id === id && r.closed)) next.delete(id);
    while (next.size > 64) next.delete(next.values().next().value!);
    this.extraIds = next;
    this.sawWorkflow = wf;
    return next;
  }

  private safeBell(interrupt: NonNullable<FocusDeps["interrupt"]>, row: DockAgent, watched: boolean): boolean {
    try { return interrupt.bell(row, watched) === true; } catch { return false; }
  }

  private safeMuted(interrupt: NonNullable<FocusDeps["interrupt"]>, row: DockAgent): boolean {
    try { return interrupt.muted?.(row) === true; } catch { return false; }
  }

  /** Wiersz wyszedł z `needs` (odpowiedź w terminalu, zgoda, koniec): alarm `needs` jest nieaktualny. Alarm podniesiony
   *  przez superagenta (`raise`) zostaje do `ack` — superagent woła właściciela niezależnie od grupy wiersza. */
  private dropStaleNeeds(id: string): void {
    const al = this.alarmsById.get(id);
    if (!al || al.kind !== "needs" || al.source === "superagent") return;
    this.alarmsById.delete(id);
    this.deps.log?.("focus.alarm.stale", { kind: "needs" });
  }

  /** R3 (`R3Bridge.raiseAlarm`): głośny alarm wiersza bez progu tury — `quiet: false`, `source: "superagent"`, `reason`
   *  = kod blokady; dźwięk wg `soundOn()`. false = nieznany wiersz (albo kontroler zatrzymany). Wpis zdejmuje `ack`. */
  raise(id: string, kind: FocusAlarmKind, reason: string): boolean {
    if (this.stopped || (kind !== "done" && kind !== "needs")) return false;
    let row: DockAgent | undefined;
    try { row = this.deps.rows().find((r) => r.id === id && !r.closed); } catch { row = undefined; }
    if (!row) return false;
    const code = typeof reason === "string" ? reason.slice(0, 64) : "";
    const alarm: FocusAlarm = { id, kind, at: this.now(), turnMs: null, quiet: false, source: "superagent", ...(code ? { reason: code } : {}) };
    this.alarmsById.set(id, alarm);
    if (!this.watchedIds.includes(id)) this.extraIds.add(id);
    this.deps.log?.("focus.alarm", { kind, quiet: false, watched: this.watchedIds.includes(id), source: "superagent" });
    this.setRemark(alarm, row, true);
    if (this.deps.play && this.safeSoundOn()) {
      try { this.deps.play(); } catch { /* dźwięk jest dodatkiem */ }
    }
    return true;
  }

  // ── Komentarz Glauki (DT-12) ────────────────────────────────────────────────

  private remarksOn(): boolean {
    if (!this.deps.remarks) return false;
    try { return this.deps.remarks.on() !== false; } catch { return true; }
  }

  private remarkLanguage(): Language {
    try { return this.deps.remarks?.language() === "en" ? "en" : "pl"; } catch { return "pl"; }
  }

  /** Komentarz do alarmu: przy alarmie szablon (albo od razu ze słowami sędziego, gdy werdykt już jest),
   *  potem dopowiedzenie, dopóki alarm jest młodszy niż okno czekania na sędziego. */
  private setRemark(alarm: FocusAlarm, row: DockAgent, fresh: boolean): void {
    if (!this.deps.remarks) return;
    let r: ReturnType<typeof glaukaRemark> = null;
    try { r = glaukaRemark(row, this.remarkLanguage(), true); } catch { r = null; }
    if (!r) return;
    const before = alarm.remark;
    if (!fresh && before && before.tone === r.remark.tone && before.text === r.remark.text) return;
    alarm.remark = r.remark;
    this.remarkSource.set(alarm, r.source);
    if (this.remarksOn()) this.deps.log?.(fresh ? "focus.remark" : "focus.remark.update", { tone: r.remark.tone, source: r.source });
  }

  /** Ten sam stan co przy poprzednim przeglądzie: słowa sędziego mogły właśnie dojść (≤ 8 s od alarmu). */
  private refineRemark(row: DockAgent): void {
    const alarm = this.alarmsById.get(row.id);
    if (!alarm || !this.deps.remarks) return;
    // Słowa sędziego, które już doszły, nie wracają do szablonu, gdy werdykt zniknie (np. sędzia wyłączony).
    if (this.remarkSource.get(alarm) === "verdict" && !row.verdict) return;
    if (this.now() - alarm.at > REMARK_VERDICT_WINDOW_MS) return;
    this.setRemark(alarm, row, false);
  }

  /** Początek tury pracującego wiersza (UX1 P4). `prev` = grupa z poprzedniego przeglądu (undefined = bez obserwacji).
   *  - wejście do `working` z innej grupy: nowa tura, początek = max(now − elapsedMs, ostatni przegląd) — krótka praca
   *    bez nowego promptu (`/effort`, wybudzenie po task-notification) nie dziedziczy wieku starego promptu;
   *  - dalsza praca (`working` → `working`): początek bez zmian (pierwsza zaobserwowana chwila tej tury);
   *  - bez wcześniejszej obserwacji (włączenie obserwacji, restart): `now − elapsedMs`, inaczej teraz. */
  private trackTurn(row: DockAgent, prev: string | undefined): void {
    if (row.group !== "working") return;
    const now = this.now();
    const e = row.elapsedMs;
    const fromPrompt = typeof e === "number" && Number.isFinite(e) && e >= 0 ? now - e : null;
    if (prev === "working") {
      if (!this.workingSince.has(row.id)) this.workingSince.set(row.id, fromPrompt ?? now);
      return;
    }
    if (prev === undefined) { this.bgTurn.delete(row.id); this.workingSince.set(row.id, fromPrompt ?? now); return; }
    const pause = prev === "needs" ? this.paused.get(row.id) : undefined;
    this.paused.delete(row.id);
    // Pauza w środku tury bez nowego promptu (zgoda udzielona): ta sama tura, początek sprzed pauzy.
    if (pause && (fromPrompt === null || fromPrompt <= pause.lastWorkingAt)) { this.workingSince.set(row.id, Math.min(now, pause.since)); return; }
    const seen = Math.min(this.lastSeenAt.get(row.id) ?? now, now);
    this.workingSince.set(row.id, fromPrompt === null ? now : Math.min(now, Math.max(fromPrompt, seen)));
    if ((fromPrompt === null || fromPrompt <= seen) && this.safeBackground(row)) this.bgTurn.add(row.id);
    else this.bgTurn.delete(row.id);
  }

  private safeBackground(row: DockAgent): boolean {
    try { return this.deps.background?.(row) === true; } catch { return false; }
  }

  private safeMinTurnMs(): number {
    try {
      const v = this.deps.minTurnMs?.();
      return typeof v === "number" && Number.isFinite(v) && v >= 0 ? v : ATTENTION_MIN_TURN_MS;
    } catch { return ATTENTION_MIN_TURN_MS; }
  }

  private safeSoundOn(): boolean {
    try { return this.deps.soundOn() !== false; } catch { return true; }
  }

  private async persist(): Promise<void> {
    try { await this.deps.saveWatched(this.watched()); }
    catch { this.deps.log?.("focus.watch.save-failed", {}); }
  }

  // ── Zamykanie ───────────────────────────────────────────────────────────────

  /** POST /api/close. `partial` (komendant): pracujący bez `confirm` i bez potwierdzonego PID są
   *  pomijani zamiast odrzucać całość; wynik wtedy może być null (nic do zamknięcia). */
  async close(ids: string[], opts: { confirm?: boolean; partial?: boolean } = {}): Promise<{ closing: FocusClosing | null; skipped: { id: string; error: "needs-confirm" | "no-process" }[] }> {
    if (this.stopped) throw new FocusError(503, { error: "stopped" });
    const unique = [...new Set(ids)];
    const rows = this.deps.rows();
    const busy = new Set<string>();
    for (const p of this.pending.values()) for (const id of p.ids) busy.add(id);
    for (const id of this.reserved) busy.add(id);
    const skipped: { id: string; error: "needs-confirm" | "no-process" }[] = [];
    const missing: string[] = [];
    const working: string[] = [];
    const ready: DockAgent[] = [];
    for (const id of unique) {
      const row = rows.find((r) => r.id === id);
      if (!row || row.closed || !row.sessionId || busy.has(id)) { missing.push(id); continue; }
      if (row.group === "working" && !opts.confirm) { working.push(id); continue; }
      ready.push(row);
    }
    if (!opts.partial && missing.length) throw new FocusError(404, { error: "no-process", ids: missing });
    if (!opts.partial && working.length) throw new FocusError(409, { error: "needs-confirm", ids: working });
    for (const id of missing) skipped.push({ id, error: "no-process" });
    for (const id of working) skipped.push({ id, error: "needs-confirm" });
    // Rezerwacja przed pierwszym oczekiwaniem; zwalniana po rejestracji odliczania albo po odmowie.
    const mine = ready.map((r) => r.id);
    for (const id of mine) this.reserved.add(id);
    try {
      const targets: CloseTarget[] = [];
      const unconfirmed: string[] = [];
      for (const row of ready) {
        let t: CloseTarget | null = null;
        try { t = await this.deps.confirm(row); } catch { t = null; }
        if (t && Number.isInteger(t.pid) && t.pid > 1 && t.pid !== process.pid) targets.push({ ...t, id: row.id });
        else unconfirmed.push(row.id);
      }
      if (!opts.partial && unconfirmed.length) {
        this.deps.log?.("focus.close.refused", { reason: "no-process", n: unconfirmed.length });
        throw new FocusError(404, { error: "no-process", ids: unconfirmed });
      }
      for (const id of unconfirmed) skipped.push({ id, error: "no-process" });
      if (!targets.length) return { closing: null, skipped };
      if (this.stopped) throw new FocusError(503, { error: "stopped" });
      const closeId = randomUUID();
      const at = this.now() + this.graceMs;
      const entry: PendingClose = {
        closeId, ids: targets.map((t) => t.id), at, targets,
        confirm: opts.confirm === true,
        busyAtStart: new Set(ready.filter((r) => r.group === "working" || r.group === "needs").map((r) => r.id)),
        timer: setTimeout(() => { void this.execute(closeId); }, this.graceMs),
      };
      entry.timer.unref?.();
      this.pending.set(closeId, entry);
      this.deps.log?.("focus.close.scheduled", { n: targets.length, confirm: opts.confirm === true });
      return { closing: { closeId, ids: [...entry.ids], at }, skipped };
    } finally {
      for (const id of mine) this.reserved.delete(id);
    }
  }

  /** POST /api/close/undo: true = anulowane w oknie karencji; false = za późno (albo nieznany uchwyt). */
  undo(closeId: string): boolean {
    const p = this.pending.get(closeId);
    if (!p) return false;
    clearTimeout(p.timer);
    this.pending.delete(closeId);
    this.deps.log?.("focus.close.undo", { n: p.ids.length });
    return true;
  }

  private async execute(closeId: string): Promise<void> {
    const p = this.pending.get(closeId);
    if (!p) return;
    this.pending.delete(closeId);
    if (this.stopped) return;
    let nowRows: DockAgent[] | null = null;
    if (!p.confirm) { try { nowRows = this.deps.rows(); } catch { nowRows = null; } }
    for (const t of p.targets) {
      // Bez potwierdzenia: agent, który w karencji zaczął pracować albo zadał pytanie, nie dostaje sygnału.
      if (!p.confirm && !p.busyAtStart.has(t.id)) {
        const g = nowRows?.find((r) => r.id === t.id)?.group;
        if (g === "working" || g === "needs") { this.deps.log?.("focus.close.skip", { pid: t.pid, reason: "became-busy" }); continue; }
      }
      let ok = false;
      try { ok = await this.deps.recheck(t); } catch { ok = false; }
      if (!ok) { this.deps.log?.("focus.close.skip", { pid: t.pid, reason: "not-confirmed" }); continue; }
      try { this.deps.kill(t.pid, "SIGTERM"); this.deps.log?.("focus.close.term", { pid: t.pid }); }
      catch { this.deps.log?.("focus.close.skip", { pid: t.pid, reason: "signal-failed" }); continue; }
      // Zamknięta sesja nie jest już obserwowana; jej alarm znika.
      if (this.watchedIds.includes(t.id) || this.alarmsById.has(t.id)) {
        this.watchedIds = this.watchedIds.filter((w) => w !== t.id);
        this.lastGroup.delete(t.id);
        this.workingSince.delete(t.id);
        this.lastSeenAt.delete(t.id);
        this.lastTurnMs.delete(t.id);
        this.alarmsById.delete(t.id);
        void this.persist();
      }
      const timer = setTimeout(() => {
        this.killTimers.delete(timer);
        if (this.stopped) return;
        void (async () => {
          let alive = false;
          try { alive = await this.deps.recheck(t); } catch { alive = false; }
          if (!alive) return;
          try { this.deps.kill(t.pid, "SIGKILL"); this.deps.log?.("focus.close.kill", { pid: t.pid }); }
          catch { this.deps.log?.("focus.close.skip", { pid: t.pid, reason: "signal-failed" }); }
        })();
      }, this.killAfterMs);
      timer.unref?.();
      this.killTimers.add(timer);
    }
  }

  /** Koniec demona: zaplanowane zamknięcia przepadają (nic nie zostaje zabite po stop). */
  stop(): void {
    this.stopped = true;
    for (const p of this.pending.values()) clearTimeout(p.timer);
    this.pending.clear();
    for (const t of this.killTimers) clearTimeout(t);
    this.killTimers.clear();
  }
}

/** Domyślny dźwięk alarmu: `/usr/bin/afplay` w tle, bez czekania i bez wyjątków. Nigdy w procesie testów
 *  (`node --test` ustawia NODE_TEST_CONTEXT) ani poza macOS. */
export function defaultAlarmPlayer(file = ALARM_SOUND_FILE): (() => void) | null {
  if (process.platform !== "darwin" || process.env.NODE_TEST_CONTEXT) return null;
  return () => {
    try {
      const child = execFile("/usr/bin/afplay", [file], { timeout: 10_000, killSignal: "SIGKILL" }, () => undefined);
      child.unref?.();
    } catch { /* brak afplay = bez dźwięku */ }
  };
}

/** Domyślny sygnał do procesu (wyłącznie dla potwierdzonego pidu; patrz FocusDeps.kill). */
export function defaultKill(pid: number, signal: "SIGTERM" | "SIGKILL"): void {
  process.kill(pid, signal);
}
