/** R3 C1 (S7, kontrakt R3 §1, §6.2 pkt 2): zegar tur KAŻDEGO wiersza tablicy — długość ostatniej
 *  zakończonej tury, z której demon liczy regułę krótkiej tury (`attention.ts` → `isShortTurn`).
 *
 *  Początek tury = zaobserwowane wejście w `working`, tak samo jak `FocusController.trackTurn`:
 *  - wejście z innej grupy: max(now − elapsedMs, ostatni przegląd bez `working`) — `elapsedMs` liczy się od ostatniego
 *    PRAWDZIWEGO promptu (`/effort`, `/model` i task-notification go nie przesuwają), więc samo `now − elapsedMs`
 *    zawyżałoby krótką chwilę pracy po `/effort` do długiej tury;
 *  - bez wcześniejszej obserwacji (pierwszy przegląd po starcie): `now − elapsedMs`, a bez niego „teraz”.
 *  Koniec = pierwszy przegląd, w którym wiersz nie pracuje. Wiersz, którego wyjścia z `working` nie widzieliśmy
 *  (pierwszy przegląd zastaje go spoczywającego), ma długość nieznaną (`null`) — reguła S7 go nie dotyka.
 *
 *  Pauza w środku tury (weryfikacja C1, MAJOR 1): `working → needs` (zgoda, pytanie) zamyka odcinek, ale ZAPAMIĘTUJE
 *  początek tury. `needs → working` bez nowego promptu (`now − elapsedMs` nie później niż ostatni przegląd w pracy;
 *  nieznany prompt też) przywraca ten początek — 20 min pracy + zgoda + 30 s to tura 20,5 min, nie 30 s. Nowy prompt
 *  w czasie pauzy (odpowiedź na pytanie wpisana jako wiadomość) zaczyna nową turę jak dotąd. Wyjście z `needs` do
 *  innej grupy niż `working` zapomina pauzę.
 *
 *  Tura samego polecenia w tle: Claude Code po końcu polecenia uruchomionego w tle sam zaczyna krótką turę
 *  (`<task-notification>`). Gdy wiersz wchodzi do `working` bez nowego prawdziwego promptu, a sesja ma licznik poleceń w
 *  tle z poprzedniego Stopu (`background` w `observe`), ta tura nie zastępuje długości ostatniej tury krótszą: wiersz po
 *  długiej pracy nie dostaje przez nią `shortTurn`, a długa tura `<task-notification>` po krótkiej liczy się jak zwykła
 *  tura. Prawdziwy prompt w czasie polecenia w tle zaczyna zwykłą turę.
 *
 *  Czysta klasa (zegar wstrzykiwany przez argument), bez I/O; trzyma najwyżej `MAX_ROWS` wierszy. */
import type { DockAgent } from "./dock-server";

const MAX_ROWS = 512;

interface RowClock {
  /** Grupa z ostatniego przeglądu. */
  group: string;
  /** Chwila ostatniego przeglądu. */
  seenAt: number;
  /** Początek bieżącej tury (tylko gdy `working`). */
  since: number | null;
  /** Długość ostatniej zakończonej tury i chwila jej końca (null = nieznana / jeszcze żadnej). */
  lastMs: number | null;
  endedAt: number | null;
  /** Tura przerwana przez `needs`: jej początek i ostatni przegląd w pracy (granica „nowego promptu”). */
  paused: { since: number; lastWorkingAt: number; bgOnly: boolean } | null;
  /** Bieżąca tura to tura samego polecenia w tle (bez prawdziwego promptu): jej koniec zmienia `lastMs`/`endedAt` tylko
   *  wtedy, gdy była dłuższa od ostatniej tury (albo tamtej długości nie znamy). */
  bgOnly: boolean;
}

export class TurnClock {
  private rows = new Map<string, RowClock>();

  /** Przegląd migawki wierszy (DockCore.collect po finalizeDockAgents). Zamknięte wiersze są pomijane.
   *  `background(a)` = sesja wiersza ma licznik poleceń w tle z ostatniego Stopu (brak = nigdy). */
  observe(rows: readonly DockAgent[], now: number, background?: (a: DockAgent) => boolean): void {
    const live = new Set<string>();
    for (const a of rows) {
      if (a.closed) continue;
      live.add(a.id);
      const prev = this.rows.get(a.id);
      const working = a.group === "working";
      if (!prev) {
        this.rows.set(a.id, { group: a.group, seenAt: now, since: working ? fromPrompt(a, now) ?? now : null, lastMs: null, endedAt: null,
          paused: null, bgOnly: false });
        continue;
      }
      if (working) {
        if (prev.group !== "working" || prev.since === null) {
          const p = fromPrompt(a, now);
          const pause = prev.group === "needs" ? prev.paused : null;
          if (pause && (p === null || p <= pause.lastWorkingAt)) {
            prev.since = Math.min(now, pause.since);
            prev.bgOnly = pause.bgOnly;
          } else {
            const seen = Math.min(prev.seenAt, now);
            prev.since = p === null ? now : Math.min(now, Math.max(p, seen));
            prev.bgOnly = (p === null || p <= seen) && safeBackground(background, a);
          }
        }
        prev.paused = null;
      } else if (prev.group === "working" && prev.since !== null) {
        // Tura samego polecenia w tle może zostawić długość poprzedniej tury, ale nie zastępuje jej krótszą: długa praca
        // w turze <task-notification> (np. poprawki po padniętych testach) liczy się jak zwykła tura.
        const ms = Math.max(0, now - prev.since);
        if (!prev.bgOnly || prev.lastMs === null || ms > prev.lastMs) {
          prev.lastMs = ms;
          prev.endedAt = now;
        }
        prev.paused = a.group === "needs" ? { since: prev.since, lastWorkingAt: prev.seenAt, bgOnly: prev.bgOnly } : null;
        prev.since = null;
        prev.bgOnly = false;
      } else if (a.group !== "needs") {
        prev.paused = null;
      }
      prev.group = a.group;
      prev.seenAt = now;
    }
    // Wiersze, które zniknęły z listy, zapominamy dopiero przy przepełnieniu (krótka przerwa hosta nie gubi tury).
    if (this.rows.size > MAX_ROWS) {
      for (const id of [...this.rows.keys()]) {
        if (this.rows.size <= MAX_ROWS) break;
        if (!live.has(id)) this.rows.delete(id);
      }
    }
  }

  /** Długość ostatniej zakończonej tury wiersza (ms); null = nieznana albo wiersz teraz pracuje. */
  lastTurnMs(id: string): number | null {
    const r = this.rows.get(id);
    if (!r || r.group === "working") return null;
    return r.lastMs;
  }

  /** Chwila końca ostatniej zakończonej tury (ms epoch); null = nieznana. */
  lastTurnEndedAt(id: string): number | null {
    const r = this.rows.get(id);
    if (!r || r.group === "working") return null;
    return r.endedAt;
  }

  /** Początek bieżącej tury pracującego wiersza; null = nie pracuje albo nieznany. */
  workingSince(id: string): number | null {
    const r = this.rows.get(id);
    return r && r.group === "working" ? r.since : null;
  }
}

function safeBackground(background: ((a: DockAgent) => boolean) | undefined, a: DockAgent): boolean {
  try { return background?.(a) === true; } catch { return false; }
}

function fromPrompt(a: DockAgent, now: number): number | null {
  const e = a.elapsedMs;
  return typeof e === "number" && Number.isFinite(e) && e >= 0 ? now - e : null;
}
