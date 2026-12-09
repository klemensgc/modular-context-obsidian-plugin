/** Sejf: oczekujące prośby (kontrakt sejfu §5 „Prośba”, §7).
 *
 *  Te same rekordy od tego samego podmiotu z tymi samymi flagami → ta sama prośba. Prośba żyje 30 min (zegar
 *  monotoniczny). Po odmowie para podmiot + rekord ma 10 min ciszy. Czekanie (`wait`) nigdy nie blokuje pętli
 *  zdarzeń: obietnica z timerem `unref`. */
import { randomBytes } from "node:crypto";
import { LIMITS } from "./wire";
import type { Subject } from "./subject";

/** `unverified` = aplikacja nie potwierdziła wołającego (proces zniknął, inny czas startu, sekret usunięty);
 *  właściciel karty nie widział, więc bez ciszy po odmowie. */
export type RequestState = "pending" | "granted" | "denied" | "unverified" | "expired" | "cancelled";

export interface SecretRequest {
  id: string;
  subject: Subject;
  records: string[];
  names: string[];
  reveal: boolean;
  uses: number | null;
  reason: string | null;
  cmd: string | null;
  burst: number;
  createdAt: number;
  expiresAt: number;
  expiresMono: number;
  state: RequestState;
  grantId: string | null;
  settledMono: number | null;
}

export function sameSubject(a: Pick<Subject, "pid" | "startedAtEst" | "kind">, b: Pick<Subject, "pid" | "startedAtEst" | "kind">): boolean {
  return a.kind === b.kind && a.pid === b.pid && Math.abs(a.startedAtEst - b.startedAtEst) <= LIMITS.startSkewSec;
}

const KEEP_SETTLED_MS = 10 * 60_000;

export class PendingBook {
  private readonly list = new Map<string, SecretRequest>();
  private readonly cooldown = new Map<string, { startedAtEst: number; untilMono: number }>();
  private readonly seen = new Map<number, { startedAtEst: number; hits: { record: string; mono: number }[] }>();
  private readonly waiters = new Map<string, Set<() => void>>();

  constructor(private readonly wallSec: () => number, private readonly monoMs: () => number, private readonly onChange: () => void = () => undefined) {}

  private prune(): void {
    const mono = this.monoMs();
    let changed = false;
    for (const [id, r] of this.list) {
      if (r.state === "pending" && mono >= r.expiresMono) { r.state = "expired"; r.settledMono = mono; this.wake(id); changed = true; }
      if (r.state !== "pending" && r.settledMono !== null && mono - r.settledMono > KEEP_SETTLED_MS) this.list.delete(id);
    }
    for (const [k, c] of this.cooldown) if (mono >= c.untilMono) this.cooldown.delete(k);
    if (changed) this.onChange();
  }

  pending(): SecretRequest[] { this.prune(); return [...this.list.values()].filter((r) => r.state === "pending"); }

  get(id: string): SecretRequest | undefined { this.prune(); return this.list.get(id); }

  countFor(s: Subject): number { return this.pending().filter((r) => sameSubject(r.subject, s)).length; }

  find(s: Subject, records: string[], reveal: boolean, uses: number | null): SecretRequest | undefined {
    const key = [...records].sort().join(",");
    return this.pending().find((r) => sameSubject(r.subject, s) && r.reveal === reveal && r.uses === uses && [...r.records].sort().join(",") === key);
  }

  /** Sekundy ciszy po odmowie dla któregokolwiek z rekordów (0 = brak). */
  cooldownFor(s: Subject, records: string[]): number {
    this.prune();
    const mono = this.monoMs();
    let wait = 0;
    for (const rec of records) {
      const c = this.cooldown.get(`${s.kind}:${s.pid}:${rec}`);
      if (c && Math.abs(c.startedAtEst - s.startedAtEst) <= LIMITS.startSkewSec) wait = Math.max(wait, Math.ceil((c.untilMono - mono) / 1000));
    }
    return wait;
  }

  /** Liczba różnych rekordów od podmiotu w oknie serii, po dopisaniu tych. */
  noteBurst(s: Subject, records: string[]): number {
    const mono = this.monoMs();
    let e = this.seen.get(s.pid);
    if (!e || Math.abs(e.startedAtEst - s.startedAtEst) > LIMITS.startSkewSec) { e = { startedAtEst: s.startedAtEst, hits: [] }; this.seen.set(s.pid, e); }
    e.hits = e.hits.filter((h) => mono - h.mono < LIMITS.burstWindowSec * 1000);
    for (const r of records) e.hits.push({ record: r, mono });
    e.hits = e.hits.slice(-64);
    while (this.seen.size > 512) this.seen.delete(this.seen.keys().next().value!);
    return new Set(e.hits.map((h) => h.record)).size;
  }

  create(input: Omit<SecretRequest, "id" | "createdAt" | "expiresAt" | "expiresMono" | "state" | "grantId" | "settledMono">): SecretRequest {
    const wall = this.wallSec(), mono = this.monoMs();
    const r: SecretRequest = { ...input, id: `req_${randomBytes(8).toString("hex")}`, createdAt: wall, expiresAt: wall + LIMITS.requestLifeSec,
      expiresMono: mono + LIMITS.requestLifeSec * 1000, state: "pending", grantId: null, settledMono: null };
    this.list.set(r.id, r);
    this.onChange();
    return r;
  }

  /** Decyzja aplikacji (ramka stdin). Jedyna droga do `granted`/`denied`. */
  decide(id: string, decision: "granted" | "denied" | "unverified", grantId: string | null): boolean {
    this.prune();
    const r = this.list.get(id);
    if (!r || r.state !== "pending") return false;
    r.state = decision;
    r.grantId = grantId;
    r.settledMono = this.monoMs();
    if (decision === "denied") {
      for (const rec of r.records) {
        this.cooldown.set(`${r.subject.kind}:${r.subject.pid}:${rec}`, { startedAtEst: r.subject.startedAtEst, untilMono: this.monoMs() + LIMITS.deniedCooldownSec * 1000 });
      }
    }
    this.wake(id);
    this.onChange();
    return true;
  }

  cancel(id: string, s: Subject): boolean {
    const r = this.get(id);
    if (!r || r.state !== "pending" || !sameSubject(r.subject, s)) return false;
    r.state = "cancelled";
    r.settledMono = this.monoMs();
    this.wake(id);
    this.onChange();
    return true;
  }

  /** Czekanie na zmianę stanu prośby, najwyżej `ms`. */
  wait(id: string, ms: number): Promise<void> {
    const r = this.get(id);
    if (!r || r.state !== "pending" || ms <= 0) return Promise.resolve();
    return new Promise((resolve) => {
      const set = this.waiters.get(id) ?? new Set();
      const done = () => { clearTimeout(timer); set.delete(done); if (!set.size) this.waiters.delete(id); resolve(); };
      const timer = setTimeout(done, Math.min(ms, Math.max(0, r.expiresMono - this.monoMs()) + 5));
      timer.unref?.();
      set.add(done);
      this.waiters.set(id, set);
    });
  }

  private wake(id: string): void { for (const fn of [...(this.waiters.get(id) ?? [])]) fn(); }

  /** Koniec usługi albo rury: wszystkie prośby anulowane, czekający obudzeni, liczniki wyczyszczone. */
  clear(): void {
    const mono = this.monoMs();
    for (const r of this.list.values()) if (r.state === "pending") { r.state = "cancelled"; r.settledMono = mono; }
    for (const id of [...this.waiters.keys()]) this.wake(id);
    this.list.clear(); this.cooldown.clear(); this.seen.clear();
  }
}
