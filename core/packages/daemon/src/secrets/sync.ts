/** Sejf: stan dla aplikacji (`GET /api/secrets/sync`, kontrakt sejfu §3).
 *
 *  `seq` rośnie przy każdej zmianie stanu; zdarzenia (`cancels`, `revokes`, `events`) mają kursor i czekają na `ack`.
 *  Długie odpytywanie: obietnica z timerem `unref`, budzona przez `bump()`. Odpowiedź podpisana HMAC-SHA256 kluczem
 *  z ramki `vault.hello` — zna go tylko aplikacja i ta usługa. */
import { createHmac } from "node:crypto";
import { LIMITS } from "./wire";

export type SyncEvent =
  | { kind: "cancel"; requestId: string }
  | { kind: "revoke"; grantId: string }
  | { kind: "event"; at: number; event: "refused"; why: string };

export function vaultMac(key: Buffer, payload: string): string {
  return createHmac("sha256", key).update(Buffer.from(payload, "utf8")).digest("base64url");
}

export class SyncLog {
  seq = 0;
  private cursor = 0;
  private events: { c: number; e: SyncEvent }[] = [];
  private waiters = new Set<() => void>();

  bump(): void {
    this.seq++;
    for (const fn of [...this.waiters]) fn();
  }

  push(e: SyncEvent): void {
    this.events.push({ c: ++this.cursor, e });
    if (this.events.length > LIMITS.eventsMax) this.events.splice(0, this.events.length - LIMITS.eventsMax);
    this.bump();
  }

  ack(c: number): void { this.events = this.events.filter((x) => x.c > c); }

  pendingEvents(): { cursor: number; list: SyncEvent[] } { return { cursor: this.cursor, list: this.events.map((x) => x.e) }; }

  /** Czeka, aż `seq` przekroczy `since` albo minie `ms`. */
  wait(since: number, ms: number): Promise<void> {
    if (this.seq > since || ms <= 0) return Promise.resolve();
    return new Promise((resolve) => {
      const done = () => { clearTimeout(timer); this.waiters.delete(done); resolve(); };
      const timer = setTimeout(done, ms);
      timer.unref?.();
      this.waiters.add(done);
    });
  }

  clear(): void {
    this.events = [];
    for (const fn of [...this.waiters]) fn();
    this.seq++;
  }
}
