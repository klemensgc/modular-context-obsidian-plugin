/** „Hide” przy wcięciu (aplikacja): wyciszenie sesji ukrytego agenta. Trasa `POST /api/agents/mute {sessionId, on}`
 *  (tylko proces aplikacji, `peer-guard`). Wyciszona sesja nie gra dźwięku alarmu i nie dostaje banera: zbiór czyta
 *  `R3Bridge.autoQuiet`, a przez niego `FocusController` (`interrupt.muted` → wpis cichy, bez dźwięku) i baner
 *  (`interruptSourceFor` → bez dzwonka). Nic poza tym: prośba o zgodę i pytanie czekają jak dotąd, nikt nie odpowiada
 *  za człowieka, telefon bez zmian. Koniec wyciszenia: odciszenie („Show”), koniec sesji (wiersz zamknięty albo nieobecny
 *  w odczytach dłużej niż `MUTE_GRACE_MS`) albo restart usługi (zbiór żyje w pamięci; aplikacja wysyła go ponownie). */

/** Najwięcej wyciszonych sesji naraz. */
export const MUTE_MAX = 64;
/** Ile sesja może zniknąć z odczytów wierszy, zanim wyciszenie wygaśnie (chwilowa przerwa hosta). */
export const MUTE_GRACE_MS = 120_000;
/** Identyfikator sesji w ciele trasy (UUID Claude Code, identyfikator Codexa). */
export const MUTE_SID_RE = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;

export interface MuteRow { sessionId?: string | null; closed?: boolean }

export class SessionMutes {
  /** Sesja → ostatnia chwila, w której była żywa w odczycie wierszy. */
  private readonly seen = new Map<string, number>();

  constructor(private readonly now: () => number = Date.now) {}

  has(sessionId: string): boolean { return this.seen.has(sessionId); }
  list(): string[] { return [...this.seen.keys()].sort(); }

  /** Włączenie albo zdjęcie wyciszenia. false = limit `MUTE_MAX` (nowa sesja nie weszła). */
  set(sessionId: string, on: boolean): boolean {
    if (!on) { this.seen.delete(sessionId); return true; }
    if (!this.seen.has(sessionId) && this.seen.size >= MUTE_MAX) return false;
    this.seen.set(sessionId, this.now());
    return true;
  }

  /** Odczyt wierszy: sesja zamknięta kończy wyciszenie od razu, nieobecna — po `MUTE_GRACE_MS`. */
  observe(rows: readonly MuteRow[]): void {
    if (!this.seen.size) return;
    const now = this.now();
    const live = new Set<string>(), closed = new Set<string>();
    for (const r of rows) {
      if (!r.sessionId) continue;
      (r.closed ? closed : live).add(r.sessionId);
    }
    for (const [sid, at] of [...this.seen]) {
      if (live.has(sid)) this.seen.set(sid, now);
      else if (closed.has(sid) || now - at > MUTE_GRACE_MS) this.seen.delete(sid);
    }
  }
}
