/** Sejf: lustro spisu i dzierżaw w pamięci usługi (kontrakt sejfu §2, §5).
 *
 *  Jedyne wejście, które dodaje dzierżawę: `applyGrants` (ramka `vault.grants` ze stdin). Żadna trasa HTTP tego nie
 *  woła. HTTP może dzierżawę tylko zabrać (`revoke`), a zabrana zostaje na liście nagrobków, żeby spóźniona ramka
 *  aplikacji jej nie przywróciła.
 *
 *  Czas: dzierżawa pasuje, gdy jednocześnie zegar ścienny jest przed `expiresAt` i zegar monotoniczny przed terminem
 *  wyliczonym przy przyjęciu ramki (≤ 24 h od przyjęcia). Cofnięcie zegara ściennego nie przedłuża dostępu. */
import { LIMITS, type CatalogItem, type Grant, type GrantReject } from "./wire";
import { within, type Subject } from "./subject";

export interface Clock {
  /** Sekundy epoki (zegar ścienny). */
  wallSec(): number;
  /** Milisekundy zegara monotonicznego. */
  monoMs(): number;
}

export const systemClock: Clock = {
  wallSec: () => Math.floor(Date.now() / 1000),
  monoMs: () => Number(process.hrtime.bigint() / 1_000_000n),
};

interface Held { g: Grant; monoDeadline: number; localUses: number }

export interface ResolvedItem { ref: string; name: string; record: string; field: string }

export type ResolveResult = { ok: true; items: ResolvedItem[]; records: string[] } | { ok: false; error: "not-available" | "bad-request" };

const DEFAULT_FIELD: Record<CatalogItem["kind"], string> = { password: "value", "api-key": "value", token: "value", login: "password", note: "text" };

export class Mirror {
  private catalog = new Map<string, CatalogItem>();
  private byName = new Map<string, CatalogItem>();
  private truncated = false;
  private held = new Map<string, Held>();
  private tombstones = new Set<string>();
  private lastCatalogN = -1;
  private lastGrantsN = -1;
  state: "ready" | "paused" = "ready";
  haveCatalog = false;
  haveGrants = false;

  constructor(private readonly clock: Clock) {}

  /** Pełna podmiana spisu; `n` musi rosnąć. */
  applyCatalog(n: number, items: CatalogItem[], truncated: boolean): boolean {
    if (n <= this.lastCatalogN) return false;
    this.lastCatalogN = n;
    this.catalog = new Map(items.map((i) => [i.id, i]));
    this.byName = new Map(items.map((i) => [i.name, i]));
    this.truncated = truncated;
    this.haveCatalog = true;
    return true;
  }

  /** Pełna podmiana dzierżaw; `n` musi rosnąć. Zwraca klasy odrzuceń przy przyjęciu. */
  applyGrants(n: number, state: "ready" | "paused", grants: Grant[]): { applied: boolean; rejected: GrantReject[] } {
    if (n <= this.lastGrantsN) return { applied: false, rejected: [] };
    this.lastGrantsN = n;
    const wall = this.clock.wallSec(), mono = this.clock.monoMs();
    const next = new Map<string, Held>();
    const rejected: GrantReject[] = [];
    for (const g of grants) {
      if (this.tombstones.has(g.id)) continue;
      if (g.expiresAt - g.createdAt > LIMITS.maxGrantSec) { rejected.push("too-long"); continue; }
      const left = Math.min(g.expiresAt - wall, LIMITS.maxGrantSec);
      if (left <= 0) continue;
      const prev = this.held.get(g.id);
      // Ponowne przysłanie tej samej dzierżawy nigdy nie odsuwa terminu monotonicznego.
      const monoDeadline = Math.min(mono + left * 1000, prev?.monoDeadline ?? Infinity);
      next.set(g.id, { g, monoDeadline, localUses: prev ? Math.max(prev.localUses, g.uses) : g.uses });
    }
    this.held = next;
    this.state = state;
    this.haveGrants = true;
    return { applied: true, rejected };
  }

  /** Odwołanie z HTTP (tylko człowiek): zabiera, nigdy nie dodaje. */
  revoke(grantId: string | "all"): string[] {
    const ids = grantId === "all" ? [...this.held.keys()] : this.held.has(grantId) ? [grantId] : [];
    for (const id of ids) { this.held.delete(id); this.tombstones.add(id); }
    while (this.tombstones.size > 1024) this.tombstones.delete(this.tombstones.values().next().value!);
    return ids;
  }

  /** Zgasza wszystko (koniec rury, zamknięcie, wyłączenie). */
  clear(): void {
    this.catalog = new Map(); this.byName = new Map(); this.held = new Map();
    this.haveCatalog = false; this.haveGrants = false; this.truncated = false; this.state = "ready";
  }

  get grantCount(): number { this.prune(); return this.held.size; }

  /** Wygasłe usuwane przy każdym odczycie (bez timerów). */
  prune(): void {
    for (const [id, h] of this.held) if (!this.alive(h)) this.held.delete(id);
  }

  private alive(h: Held): boolean {
    if (this.clock.wallSec() >= h.g.expiresAt || this.clock.monoMs() >= h.monoDeadline) return false;
    if (h.g.maxUses !== null && h.localUses >= h.g.maxUses) return false;
    return true;
  }

  listItems(): { items: CatalogItem[]; truncated: boolean } { return { items: [...this.catalog.values()], truncated: this.truncated }; }

  item(id: string): CatalogItem | undefined { return this.catalog.get(id); }

  /** Odwołania → rekordy. Nieznane i niedostępne dla agentów dają ten sam błąd. */
  resolve(refs: unknown): ResolveResult {
    if (!Array.isArray(refs) || refs.length === 0 || refs.length > LIMITS.maxRecordsPerGrant * 4) return { ok: false, error: "bad-request" };
    const items: ResolvedItem[] = [];
    for (const ref of refs) {
      if (typeof ref !== "string" || ref.length > 600) return { ok: false, error: "bad-request" };
      const got = this.resolveOne(ref);
      if (!got) return { ok: false, error: "not-available" };
      for (const g of got) if (!items.some((i) => i.record === g.record && i.field === g.field)) items.push(g);
    }
    const records = [...new Set(items.map((i) => i.record))];
    if (records.length > LIMITS.maxRecordsPerGrant) return { ok: false, error: "bad-request" };
    return { ok: true, items, records };
  }

  private resolveOne(ref: string): ResolvedItem[] | null {
    const pick = (it: CatalogItem | undefined, field: string | null): ResolvedItem[] | null => {
      if (!it) return null;
      const f = field ?? DEFAULT_FIELD[it.kind];
      if (field !== null && !it.fields.includes(f)) return null;
      return [{ ref, name: it.name, record: it.id, field: f }];
    };
    if (ref.startsWith("op://")) {
      for (const it of this.catalog.values()) if (it.opRefs.includes(ref)) return pick(it, null);
      return null;
    }
    if (ref.startsWith("@")) {
      const label = ref.slice(1);
      if (!label) return null;
      const hits = [...this.catalog.values()].filter((i) => i.labels.includes(label));
      if (!hits.length || hits.length > LIMITS.maxRecordsPerGrant) return null;
      return hits.flatMap((i) => pick(i, null) ?? []);
    }
    const body = ref.startsWith("mo://") ? ref.slice(5) : ref;
    const slash = body.indexOf("/");
    const name = slash === -1 ? body : body.slice(0, slash);
    const field = slash === -1 ? null : body.slice(slash + 1);
    if (field !== null && !/^[A-Za-z0-9_.-]{1,64}$/.test(field)) return null;
    return pick(this.byName.get(name), field);
  }

  /** Dzierżawy wołającego pasujące do rekordu (kontrakt §5). Sprawdzane przy KAŻDYM użyciu. */
  matching(subject: Subject, record: string, print: boolean): Grant[] {
    this.prune();
    if (this.state !== "ready") return [];
    const out: Grant[] = [];
    const item = this.catalog.get(record);
    if (!item) return out;
    for (const h of this.held.values()) {
      const g = h.g;
      if (!g.records.includes(record) || g.reveal !== print) continue;
      if (g.expiresAt - g.createdAt > item.maxTtl) continue;
      if (print && item.reveal === "never") continue;
      if (g.scope === "agent") {
        const link = subject.chain.find((c) => c.pid === g.subject.pid);
        if (!link || link.startedAtEst === null || Math.abs(link.startedAtEst - g.subject.startedAt) > LIMITS.startSkewSec) continue;
      } else {
        if (subject.kind !== "agent" || !subject.cwd || !g.project || !within(subject.cwd, g.project)) continue;
      }
      out.push(g);
    }
    return out;
  }

  /** Lokalny licznik użyć (zanim aplikacja odeśle nowe lustro). */
  countUse(grantId: string): void { const h = this.held.get(grantId); if (h) h.localUses++; }

  usesLeft(g: Grant): number | null {
    const h = this.held.get(g.id);
    return g.maxUses === null ? null : Math.max(0, g.maxUses - (h?.localUses ?? g.uses));
  }

  /** Wszystkie żywe dzierżawy (status). */
  grants(): Grant[] { this.prune(); return [...this.held.values()].map((h) => h.g); }

  /** Termin dzierżawy w sekundach epoki, uwzględniający termin monotoniczny. */
  expiresAt(g: Grant): number {
    const h = this.held.get(g.id);
    if (!h) return g.expiresAt;
    const monoLeft = Math.floor((h.monoDeadline - this.clock.monoMs()) / 1000);
    return Math.min(g.expiresAt, this.clock.wallSec() + Math.max(0, monoLeft));
  }
}
