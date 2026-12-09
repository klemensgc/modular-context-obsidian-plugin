/** R3 C1 — nieobecność właściciela i karta powrotu (S6; kontrakt R3 §1, §3.5, §6.2 pkt 5): po powrocie
 *  jedna zbiorcza karta przy pierwszym ruchu myszą („2 finished, 1 waiting”).
 *
 *  - **Nieobecność**: bezczynność HID ≥ `awayAfterMs` (ustawienie, domyślnie 5 min; 0 = wyłączone) albo przerwa zegara
 *    demona > 60 s (uśpienie Maca — timery stoją). `since` = now − idleMs albo ostatni tik przed przerwą.
 *  - **Powrót**: bezczynność < 3 s po nieobecności → `returned` (trwa do `ack(id)` albo 10 min). Pusta suma (nic się
 *    nie skończyło, nikt nie czeka, nic nie padło) → od razu `present`, bez karty.
 *  - **Zdarzenia**: `finished` = wiersze `mine.visible`, które w czasie nieobecności weszły w `done` po turze ≥ próg
 *    (krótkie się nie liczą) i nadal nie są obejrzane (wciąż `done`); `waiting` = wiersze `needs` teraz (bez utknięć);
 *    `failed` = `needs` z błędem/utknięciem teraz albo wiersz, którego przebieg skończył się `failed`/`killed` w czasie
 *    nieobecności; `workflows` = id końców z księgi z tego okna.
 *  - Brak danych o bezczynności (`null`) = nic się nie zaczyna ani nie kończy (poza przerwą zegara).
 *  Czysta klasa: zegar i dane przez argumenty, bez I/O. Log: klasy zdarzeń i liczby. */
import { randomBytes } from "node:crypto";
import type { DockAgent } from "./dock-server";
import { rowTabState } from "./dock-tabs";

export const AWAY_AFTER_DEFAULT_MS = 5 * 60_000;
export const AWAY_AFTER_MIN_MS = 60_000;
export const AWAY_AFTER_MAX_MS = 3_600_000;
/** Przerwa zegara demona dłuższa niż tyle = uśpienie Maca. */
export const AWAY_CLOCK_GAP_MS = 60_000;
/** Bezczynność krótsza niż tyle po nieobecności = powrót. */
export const AWAY_RETURN_IDLE_MS = 3_000;
/** Karta powrotu bez potwierdzenia znika po tylu ms. */
export const AWAY_RETURNED_TTL_MS = 10 * 60_000;

export type AwayState = "present" | "away" | "returned";
export interface AwayView {
  id: string;
  state: AwayState;
  since: number | null;
  returnedAt: number | null;
  finished: string[];
  waiting: string[];
  failed: string[];
  workflows: string[];
}

/** Ustawienie z pliku / żądania → poprawny próg (0 = wyłączone, 60 000–3 600 000; inna wartość = domyślny). */
export function sanitizeAwayAfterMs(v: unknown): number {
  if (v === 0) return 0;
  return typeof v === "number" && Number.isInteger(v) && v >= AWAY_AFTER_MIN_MS && v <= AWAY_AFTER_MAX_MS ? v : AWAY_AFTER_DEFAULT_MS;
}
export function validAwayAfterMs(v: unknown): v is number {
  return v === 0 || (typeof v === "number" && Number.isInteger(v) && v >= AWAY_AFTER_MIN_MS && v <= AWAY_AFTER_MAX_MS);
}

const newId = () => "aw_" + randomBytes(6).toString("hex");
export const AWAY_ID_RE = /^aw_[0-9a-f]{12}$/;

interface RowSnap { group: string; failed: boolean }

export interface AwayTrackerOptions {
  awayAfterMs: () => number;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export class AwayTracker {
  private id = newId();
  private st: AwayState = "present";
  private since: number | null = null;
  private returnedAt: number | null = null;
  private lastTick: number | null = null;
  private finishedIds = new Set<string>();
  private failedIds = new Set<string>();
  private workflowIds = new Set<string>();
  /** Ostatnia migawka wierszy `mine.visible` (grupa, błąd) — dla `waiting`/`failed` i sumy przy powrocie. */
  private rows = new Map<string, RowSnap>();
  private visible: string[] = [];
  private prevGroup = new Map<string, string>();

  constructor(private readonly o: AwayTrackerOptions) {}

  private afterMs(): number {
    try { return sanitizeAwayAfterMs(this.o.awayAfterMs()); } catch { return AWAY_AFTER_DEFAULT_MS; }
  }

  get state(): AwayState { return this.st; }
  get currentId(): string { return this.id; }
  /** Okno nieobecności (od `since` do powrotu albo teraz); null = nie było. */
  window(now: number): { from: number; to: number } | null {
    if (this.st === "present" || this.since === null) return null;
    return { from: this.since, to: this.returnedAt ?? now };
  }

  /** Tik zegara (zegar focus 1,5 s i każdy GET /api/agents). */
  tick(now: number, idleMs: number | null): void {
    const after = this.afterMs();
    const last = this.lastTick;
    this.lastTick = now;
    if (after <= 0) { if (this.st !== "present") this.reset(); return; }
    if (this.st === "returned" && this.returnedAt !== null && now - this.returnedAt > AWAY_RETURNED_TTL_MS) this.reset();
    if (last !== null && now - last > AWAY_CLOCK_GAP_MS && this.st !== "away") this.begin(last, "sleep");
    const idle = typeof idleMs === "number" && Number.isFinite(idleMs) && idleMs >= 0 ? idleMs : null;
    if (idle === null) return;
    if (this.st !== "away" && idle >= after) { this.begin(now - idle, "idle"); return; }
    if (this.st === "away" && idle < AWAY_RETURN_IDLE_MS) this.comeBack(now);
  }

  private begin(since: number, cause: "idle" | "sleep"): void {
    this.id = newId();
    this.st = "away";
    this.since = since;
    this.returnedAt = null;
    this.finishedIds.clear();
    this.failedIds.clear();
    this.workflowIds.clear();
    this.o.log?.("away.start", { cause });
  }

  private comeBack(now: number): void {
    this.returnedAt = now;
    const v = this.view();
    const n = v ? v.finished.length + v.waiting.length + v.failed.length + v.workflows.length : 0;
    this.o.log?.("away.return", { n });
    if (n === 0) { this.reset(); return; }
    this.st = "returned";
  }

  private reset(): void {
    this.st = "present";
    this.since = null;
    this.returnedAt = null;
    this.finishedIds.clear();
    this.failedIds.clear();
    this.workflowIds.clear();
  }

  /** Przegląd wierszy (DockCore.collect): `visible` = `mine.visible`; `turnMs(id)` = długość ostatniej tury
   *  (TurnClock), `minTurnMs` = próg; `ends` = końce z księgi z okna nieobecności. */
  observe(rows: readonly DockAgent[], visible: readonly string[], turnMs: (id: string) => number | null, minTurnMs: number,
    ends: readonly { id: string; rowId: string; sessionId: string; outcome: string }[]): void {
    const vis = new Set(visible);
    this.visible = [...visible];
    const snap = new Map<string, RowSnap>();
    for (const a of rows) {
      if (!vis.has(a.id)) continue;
      snap.set(a.id, { group: a.group, failed: rowTabState(a) === "stuck" });
      const prev = this.prevGroup.get(a.id);
      this.prevGroup.set(a.id, a.group);
      if (this.st !== "away" || prev === undefined || prev === a.group || a.group !== "done") continue;
      const t = turnMs(a.id);
      if (t !== null && t >= minTurnMs) this.finishedIds.add(a.id);
    }
    for (const id of [...this.prevGroup.keys()]) if (!snap.has(id)) this.prevGroup.delete(id);
    this.rows = snap;
    if (this.st === "away") {
      for (const e of ends) {
        this.workflowIds.add(e.id);
        if (e.outcome !== "completed") {
          const row = rows.find((a) => a.id === e.rowId) ?? rows.find((a) => a.sessionId === e.sessionId);
          if (row && vis.has(row.id)) this.failedIds.add(row.id);
        }
      }
    }
  }

  /** POST /api/away/ack: true = to bieżąca karta (zdjęta); false = inne `id` (409 `changed`). */
  ack(id: string): boolean {
    if (id !== this.id) return false;
    if (this.st !== "present") { this.reset(); this.o.log?.("away.ack", {}); }
    return true;
  }

  /** Pole `away` (§3.5); null = funkcja wyłączona (`awayAfterMs = 0`). */
  view(): AwayView | null {
    if (this.afterMs() <= 0) return null;
    const order = (ids: Iterable<string>) => { const s = new Set(ids); return this.visible.filter((id) => s.has(id)); };
    if (this.st === "present") return { id: this.id, state: "present", since: null, returnedAt: null, finished: [], waiting: [], failed: [], workflows: [] };
    const failedNow = [...this.rows].filter(([, r]) => r.group === "needs" && r.failed).map(([id]) => id);
    const failed = order([...failedNow, ...[...this.failedIds].filter((id) => this.rows.has(id))]);
    const failedSet = new Set(failed);
    const waiting = order([...this.rows].filter(([id, r]) => r.group === "needs" && !failedSet.has(id)).map(([id]) => id));
    const finished = order([...this.finishedIds].filter((id) => this.rows.get(id)?.group === "done" && !failedSet.has(id)));
    return { id: this.id, state: this.st, since: this.since, returnedAt: this.returnedAt, finished, waiting, failed, workflows: [...this.workflowIds] };
  }
}
