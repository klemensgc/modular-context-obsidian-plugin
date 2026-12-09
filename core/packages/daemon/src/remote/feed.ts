/** WP-REMOTE (plan §8.4): długie odpytywanie `state.get {since, waitMs ≤ 25000}`.
 *
 *  - inny `rev` niż `since` (albo `waitMs = 0`) → `{state}` od razu;
 *  - inaczej żądanie czeka; widok liczony co 1 s TYLKO, gdy ktoś czeka (bez czekających nie ma timera ani pracy);
 *    pierwsza zmiana `rev` → `{state}`, po czasie → `{unchanged:true, rev}`;
 *  - zerwanie: rozłączenie klienta (`signal`), odwołanie urządzenia (`dropDevice` → 403 device-revoked), wyłączenie
 *    furtki (`closeAll`);
 *  - najwyżej 2 czekające żądania na urządzenie: trzecie kończy najstarsze odpowiedzią `unchanged`;
 *  - każde odpytanie (i co 10 s czekania) odnawia jawny lease widza `r-<deviceId>`, żeby pytanie sesji bez okna
 *    w terminalu czekało na telefon jak na widget (`dock-server.ts`, lease 20 s). */
import { RemoteCallError } from "./gate";
import type { SlimState } from "./slim";

export const WAIT_MAX_MS = 25_000;
export const FEED_TICK_MS = 1_000;
export const WAITERS_PER_DEVICE = 2;
export const LEASE_EVERY_MS = 10_000;

export type FeedResult = { state: SlimState } | { unchanged: true; rev: string };

interface Waiter {
  deviceId: string;
  since: string;
  deadline: number;
  done(r: FeedResult | Error): void;
}

export interface RemoteFeedOptions {
  /** Widok dla urządzenia (null = rdzeń niedostępny). */
  compute(deviceId: string): SlimState | null;
  /** Lease widza tablicy; null = rdzeń niedostępny. */
  lease(viewerId: string): void;
  now?: () => number;
  tickMs?: number;
}

export const viewerIdOf = (deviceId: string) => `r-${deviceId}`;

export class RemoteFeed {
  private waiters: Waiter[] = [];
  private timer: ReturnType<typeof setInterval> | null = null;
  private readonly leased = new Map<string, number>();
  private readonly now: () => number;
  /** Liczba przeliczeń widoku przez zegar czekania (testy: zero bez czekających). */
  recomputes = 0;

  constructor(private readonly opts: RemoteFeedOptions) {
    this.now = opts.now ?? Date.now;
  }

  get waiting(): number { return this.waiters.length; }
  get ticking(): boolean { return this.timer !== null; }

  /** Ciało `state.get` po walidacji. */
  wait(p: { deviceId: string; since: string | null; waitMs: number; signal?: AbortSignal }): Promise<FeedResult> {
    this.renewLease(p.deviceId, true);
    const state = this.opts.compute(p.deviceId);
    if (!state) throw new RemoteCallError(503, "unavailable");
    if (!p.since || p.since !== state.rev || p.waitMs <= 0) return Promise.resolve({ state });
    if (p.signal?.aborted) return Promise.resolve({ unchanged: true, rev: state.rev });
    return new Promise<FeedResult>((resolve, reject) => {
      const mine = this.waiters.filter((w) => w.deviceId === p.deviceId);
      // Najwyżej 2 na urządzenie: najstarsze kończy się „bez zmian” (strona i tak zaraz zapyta znowu).
      for (const old of mine.slice(0, Math.max(0, mine.length - WAITERS_PER_DEVICE + 1))) this.finish(old, { unchanged: true, rev: old.since });
      const w: Waiter = {
        deviceId: p.deviceId, since: p.since!, deadline: this.now() + Math.min(p.waitMs, WAIT_MAX_MS),
        done: (r) => {
          p.signal?.removeEventListener("abort", onAbort);
          if (r instanceof Error) reject(r); else resolve(r);
        },
      };
      const onAbort = () => this.finish(w, { unchanged: true, rev: w.since });
      p.signal?.addEventListener("abort", onAbort, { once: true });
      this.waiters.push(w);
      this.ensureTimer();
    });
  }

  /** Jeden przebieg zegara (też z testów). */
  tick(): void {
    if (!this.waiters.length) { this.stopTimer(); return; }
    const now = this.now();
    const byDevice = new Map<string, SlimState | null>();
    for (const w of [...this.waiters]) {
      if (!this.waiters.includes(w)) continue;
      if (!byDevice.has(w.deviceId)) {
        this.recomputes++;
        let s: SlimState | null = null;
        try { s = this.opts.compute(w.deviceId); } catch { s = null; }
        byDevice.set(w.deviceId, s);
        this.renewLease(w.deviceId, false);
      }
      const s = byDevice.get(w.deviceId);
      if (s && s.rev !== w.since) this.finish(w, { state: s });
      else if (now >= w.deadline) this.finish(w, { unchanged: true, rev: s?.rev ?? w.since });
    }
    if (!this.waiters.length) this.stopTimer();
  }

  /** Coś się zmieniło poza zegarem (kolejka): przelicz od razu, nie czekaj sekundy. */
  poke(): void {
    if (this.waiters.length) queueMicrotask(() => this.tick());
  }

  /** Odwołanie urządzenia (403 device-revoked) albo wylogowanie (401 no-session): jego odpytania się kończą, lease znika. */
  dropDevice(deviceId: string, why: "device-revoked" | "no-session" = "device-revoked"): void {
    for (const w of this.waiters.filter((x) => x.deviceId === deviceId)) this.finish(w, new RemoteCallError(why === "no-session" ? 401 : 403, why));
    this.leased.delete(deviceId);
    if (!this.waiters.length) this.stopTimer();
  }

  /** Wyłączenie furtki: każde odpytanie się kończy (gniazda i tak są zrywane). */
  closeAll(): void {
    for (const w of [...this.waiters]) this.finish(w, { unchanged: true, rev: w.since });
    this.leased.clear();
    this.stopTimer();
  }

  private finish(w: Waiter, r: FeedResult | Error): void {
    const i = this.waiters.indexOf(w);
    if (i < 0) return;
    this.waiters.splice(i, 1);
    w.done(r);
  }

  private renewLease(deviceId: string, force: boolean): void {
    const now = this.now();
    const last = this.leased.get(deviceId);
    if (!force && last !== undefined && now - last < LEASE_EVERY_MS) return;
    this.leased.set(deviceId, now);
    try { this.opts.lease(viewerIdOf(deviceId)); } catch { /* lease jest dodatkiem */ }
  }

  private ensureTimer(): void {
    if (this.timer) return;
    this.timer = setInterval(() => this.tick(), this.opts.tickMs ?? FEED_TICK_MS);
    this.timer.unref?.();
  }

  private stopTimer(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }
}
