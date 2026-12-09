/** WP-REMOTE (plan §6 „Limity prób”, §4 krok 5): liczniki furtki, wyłącznie w pamięci.
 *
 *  | Hasło, porażki          | 5 w 15 min (okno przesuwne, na furtkę) | 429 rate-limited + retryAfterMs |
 *  | Hasło, porażki z rzędu  | 20 (zeruje sukces)                     | operacja auth.lock, 423 locked  |
 *  | Sprawdzanie hasła       | jedno naraz, ≥ 400 ms przy porażce     | 429 busy                        |
 *  | Zły podpis / powtórka   | 20 na minutę na urządzenie             | 429 rate-limited                |
 *  | Żądania furtki          | 1200 na minutę                          | 429 rate-limited                |  */

export const PASSWORD_WINDOW_MS = 15 * 60 * 1000;
export const PASSWORD_WINDOW_MAX = 5;
export const PASSWORD_LOCK_AFTER = 20;
export const PASSWORD_FAIL_DELAY_MS = 400;
export const BAD_ENVELOPE_PER_MIN = 20;
export const GATE_REQUESTS_PER_MIN = 1200;

/** Okno przesuwne: najwyżej `max` zdarzeń w `windowMs`. */
export class SlidingWindow {
  private events: number[] = [];
  constructor(readonly max: number, readonly windowMs: number) {}
  private prune(now: number): void {
    const from = now - this.windowMs;
    let i = 0;
    while (i < this.events.length && this.events[i] <= from) i++;
    if (i) this.events.splice(0, i);
  }
  /** Ile ms do zwolnienia miejsca; 0 = jest miejsce. */
  retryAfter(now: number): number {
    this.prune(now);
    return this.events.length < this.max ? 0 : Math.max(1, this.events[0] + this.windowMs - now);
  }
  add(now: number): void { this.prune(now); this.events.push(now); }
  /** add, gdy jest miejsce; false = limit. */
  take(now: number): boolean {
    if (this.retryAfter(now) > 0) return false;
    this.events.push(now);
    return true;
  }
  clear(): void { this.events = []; }
  get size(): number { return this.events.length; }
}

export class PasswordLimiter {
  readonly window = new SlidingWindow(PASSWORD_WINDOW_MAX, PASSWORD_WINDOW_MS);
  consecutive = 0;
  busy = false;
  /** Porażka; true = właśnie osiągnięto próg blokady (wołający dopisuje auth.lock). */
  fail(now: number): boolean {
    this.window.add(now);
    this.consecutive++;
    return this.consecutive >= PASSWORD_LOCK_AFTER;
  }
  success(): void { this.consecutive = 0; }
  reset(): void { this.window.clear(); this.consecutive = 0; this.busy = false; }
}

/** Liczniki per klucz (urządzenie) z górnym limitem kluczy. */
export class KeyedWindows {
  private readonly map = new Map<string, SlidingWindow>();
  constructor(readonly max: number, readonly windowMs: number, private readonly maxKeys = 256) {}
  get(key: string): SlidingWindow {
    let w = this.map.get(key);
    if (!w) {
      if (this.map.size >= this.maxKeys) this.map.delete(this.map.keys().next().value!);
      w = new SlidingWindow(this.max, this.windowMs);
      this.map.set(key, w);
    }
    return w;
  }
  clear(): void { this.map.clear(); }
}

/** Telefon K1 (kontrakt §3.8 p. 5–6): czytanie transkryptu — 60 wywołań `transcript.*` na minutę na urządzenie,
 *  jedno czytanie naraz na urządzenie i dwa na całą furtkę; kolejne dostaje 429 busy z `retryAfterMs`. */
export const TRANSCRIPT_PER_MIN = 60;
export const TRANSCRIPT_CONCURRENT_DEVICE = 1;
export const TRANSCRIPT_CONCURRENT_GATE = 2;
export const TRANSCRIPT_BUSY_RETRY_MS = 500;
/** Wynik „czy plik sesji istnieje” w `agent.get` pamiętany tyle ms. */
export const TRANSCRIPT_EXISTS_CACHE_MS = 30_000;

/** Telefon, etap I (kontrakt §9): `hide`, `close`, `close.done` razem 30 na minutę na urządzenie; `unhide` i
 *  `close.undo` mają osobne, luźne okno (120 na minutę), więc cofnięcie przechodzi zawsze w normalnym użyciu. „Close all done” zamyka najwyżej 64 wiersze naraz. */
export const CLOSE_ACTIONS_PER_MIN = 30;
export const CLOSE_DONE_MAX = 64;
export const UNDO_ACTIONS_PER_MIN = 120;

/** Glauka na telefonie (W11, II-6 „brief i rozmowa”), na urządzenie: `brief.get` 6 na minutę, `glauka.ask` 10 na minutę
 *  i jedno pytanie naraz, `glauka.draft` 60 na minutę, `glauka.send` i `glauka.discard` razem 20 na minutę. */
export const BRIEF_PER_MIN = 6;
export const GLAUKA_ASK_PER_MIN = 10;
export const GLAUKA_DRAFT_PER_MIN = 60;
export const GLAUKA_SEND_PER_MIN = 20;
/** Brief z modelu najwyżej raz na tyle ms dla całej furtki; między nimi pamięć podręczna albo brief złożony z kart. */
export const BRIEF_MODEL_EVERY_MS = 5 * 60_000;
/** Brief opisuje najwyżej ostatnią dobę. */
export const BRIEF_SINCE_MAX_MS = 24 * 60 * 60_000;
