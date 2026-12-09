/** Sejf: `SecretsService` — usługa-kurier (kontrakt sejfu §1–§9).
 *
 *  Nie zna jawnych wartości. Trzyma w pamięci: klucz HMAC odpowiedzi `sync`, lustro spisu (bez wartości), lustro
 *  dzierżaw, oczekujące prośby, użycia w locie (szyfrogram tylko do chwili oddania odpowiedzi) i liczniki.
 *  Nic nie zapisuje na dysk. Koniec rury z aplikacją, `close()` albo brak nadzorcy = wszystko gaśnie.
 *
 *  Log: wyłącznie klasy (`secrets.*`), nigdy nazwy rekordów, pidy, ścieżki, `reason`, `cmd`, klucze, szyfrogramy. */
import { randomBytes } from "node:crypto";
import type { Readable } from "node:stream";
import { VaultFrameDecoder } from "./frames";
import { WindowCounter } from "./limits";
import { Mirror, systemClock, type Clock, type ResolvedItem } from "./mirror";
import { PendingBook, type SecretRequest } from "./pending";
import { SyncLog, vaultMac } from "./sync";
import { CwdCache, resolveSubject, type Subject } from "./subject";
import { b64urlExact, cleanText, ERROR_STATUS, isInt, LIMITS, type Grant, type SecretsError, type VaultFrame } from "./wire";

export type SecretsLog = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface Reply { status: number; body: Record<string, unknown> }

export const fail = (error: SecretsError, extra: Record<string, unknown> = {}): Reply => ({ status: ERROR_STATUS[error], body: { ok: false, error, ...extra } });
const ok = (body: Record<string, unknown>, status = 200): Reply => ({ status, body: { ok: true, ...body } });

interface InFlightUse {
  useId: string;
  at: number;
  grantIds: string[];
  items: ResolvedItem[];
  pub: string;
  mode: "env" | "stdin" | "print";
  cmd: string | null;
  subjectPid: number;
  callerPid: number;
  done: (r: VaultFrame & { t: "vault.sealed" } | null) => void;
}

export interface SecretsServiceOptions {
  /** Usługa pod aplikacją (`MC_DOCK_SUPERVISOR=stdin`). Bez tego wszystkie trasy dają 503. */
  supervised: boolean;
  clock?: Clock;
  log?: SecretsLog;
  /** Czekanie na pieczęć (ms), domyślnie 5000; nadpisywane w testach. */
  sealWaitMs?: number;
}

export class SecretsService {
  private key: Buffer | null = null;
  private closed = false;
  readonly mirror: Mirror;
  private readonly pending: PendingBook;
  private readonly syncLog = new SyncLog();
  private readonly inflight = new Map<string, InFlightUse>();
  private readonly clock: Clock;
  private readonly log: SecretsLog;
  private readonly reqSubject: WindowCounter;
  private readonly reqTotal: WindowCounter;
  private readonly usePerGrant: WindowCounter;
  private readonly reads: WindowCounter;
  private readonly refusals: WindowCounter;
  private readonly decoder: VaultFrameDecoder;
  private detach: (() => void) | null = null;

  constructor(private readonly opts: SecretsServiceOptions) {
    this.clock = opts.clock ?? systemClock;
    this.log = opts.log ?? (() => undefined);
    this.mirror = new Mirror(this.clock);
    const mono = () => this.clock.monoMs();
    this.pending = new PendingBook(() => this.clock.wallSec(), mono, () => this.syncLog.bump());
    this.reqSubject = new WindowCounter(LIMITS.newRequestsPerSubjectPerMin, 60_000, mono);
    this.reqTotal = new WindowCounter(LIMITS.newRequestsTotalPerMin, 60_000, mono);
    this.usePerGrant = new WindowCounter(LIMITS.usesPerGrantPerMin, 60_000, mono);
    this.reads = new WindowCounter(LIMITS.readsPerSubjectPerMin, 60_000, mono);
    this.refusals = new WindowCounter(30, 60_000, mono);
    this.decoder = new VaultFrameDecoder((f) => this.accept(f), (why) => this.log("secrets.frame.skipped", { why }));
  }

  get supervised(): boolean { return this.opts.supervised && !this.closed; }
  get hasHello(): boolean { return this.key !== null; }
  /** Usługa może obsłużyć `mo`: nadzorca, `hello` i spis. */
  get available(): boolean { return this.supervised && this.key !== null && this.mirror.haveCatalog; }

  /** Własny słuchacz stdin (kontrakt §2). Koniec strumienia = wszystko gaśnie. */
  attachStdin(stdin: Readable): void {
    if (!this.opts.supervised || this.detach) return;
    const onData = (chunk: Buffer) => { try { this.decoder.push(chunk); } catch { this.log("secrets.frame.skipped", { why: "decoder" }); } };
    const onEnd = () => this.close("pipe");
    stdin.on("data", onData);
    stdin.on("end", onEnd);
    stdin.on("close", onEnd);
    stdin.on("error", onEnd);
    this.detach = () => { stdin.off("data", onData); stdin.off("end", onEnd); stdin.off("close", onEnd); stdin.off("error", onEnd); };
  }

  /** Ramka aplikacji. Jedyne miejsce, które dodaje dzierżawy i rozstrzyga prośby. */
  accept(f: VaultFrame): void {
    if (this.closed || !this.opts.supervised) return;
    if (f.t === "vault.hello") {
      if (this.key) { f.key.fill(0); return; }
      this.key = f.key;
      this.log("secrets.hello");
      this.syncLog.bump();
      return;
    }
    if (!this.key) return;
    switch (f.t) {
      case "vault.catalog":
        if (this.mirror.applyCatalog(f.n, f.items, f.truncated)) this.syncLog.bump();
        return;
      case "vault.grants": {
        const r = this.mirror.applyGrants(f.n, f.state, f.grants);
        for (const why of [...f.rejected, ...r.rejected]) this.log("secrets.grant.rejected", { why });
        if (r.applied) this.syncLog.bump();
        return;
      }
      case "vault.decision":
        this.pending.decide(f.requestId, f.decision, f.grantId);
        return;
      case "vault.sealed": {
        const u = this.inflight.get(f.useId);
        if (u) u.done(f);
        return;
      }
    }
  }

  // ── trasy dla `mo` ──────────────────────────────────────────────────────────

  private gate(): Reply | null {
    if (!this.available) return fail("vault-unavailable");
    return null;
  }

  private readGate(s: Subject): Reply | null {
    const wait = this.reads.take(`${s.kind}:${s.pid}`);
    return wait ? fail("rate-limited", { retryAfter: wait }) : null;
  }

  /** Odmowa przed podmiotem (nieustalony wołający) — zdarzenie dla Activity, z limitem. */
  noteRefused(why: string): void {
    this.log("secrets.refused", { why });
    if (!this.key || this.refusals.take("all")) return;
    this.syncLog.push({ kind: "event", at: this.clock.wallSec(), event: "refused", why });
  }

  whoami(s: Subject): Reply {
    const g = this.gate() ?? this.readGate(s);
    if (g) return g;
    return ok({ caller: { kind: s.kind, agent: s.agent, label: s.label, subjectPid: s.pid } });
  }

  private ownGrants(s: Subject): Grant[] {
    return this.mirror.grants().filter((g) => g.records.some((r) => this.mirror.matching(s, r, g.reveal).some((m) => m.id === g.id)));
  }

  private grantView(g: Grant) {
    return { id: g.id, names: g.records.map((r) => this.mirror.item(r)?.name).filter(Boolean), scope: g.scope, reveal: g.reveal,
      expiresAt: this.mirror.expiresAt(g), usesLeft: this.mirror.usesLeft(g) };
  }

  list(s: Subject): Reply {
    const g = this.gate() ?? this.readGate(s);
    if (g) return g;
    const { items, truncated } = this.mirror.listItems();
    return ok({ truncated, items: items.map((it) => {
      const best = this.mirror.matching(s, it.id, false).sort((a, b) => this.mirror.expiresAt(b) - this.mirror.expiresAt(a))[0];
      return { name: it.name, kind: it.kind, fields: it.fields, labels: it.labels, reveal: it.reveal,
        access: best ? { expiresAt: this.mirror.expiresAt(best), usesLeft: this.mirror.usesLeft(best) } : null };
    }) });
  }

  status(s: Subject): Reply {
    const g = this.gate() ?? this.readGate(s);
    if (g) return g;
    const mine = this.pending.pending().filter((r) => r.subject.pid === s.pid && r.subject.kind === s.kind && Math.abs(r.subject.startedAtEst - s.startedAtEst) <= LIMITS.startSkewSec);
    return ok({ state: this.mirror.state, grants: this.ownGrants(s).map((x) => this.grantView(x)),
      pending: mine.map((r) => ({ id: r.id, names: r.names, expiresAt: r.expiresAt })) });
  }

  private coveringGrants(s: Subject, records: string[], print: boolean): Grant[] | null {
    const out = new Map<string, Grant>();
    for (const rec of records) {
      const m = this.mirror.matching(s, rec, print).sort((a, b) => this.mirror.expiresAt(b) - this.mirror.expiresAt(a))[0];
      if (!m) return null;
      out.set(m.id, m);
    }
    return [...out.values()];
  }

  /** Wspólna część `request` i `use` z `ask:true`. */
  private openRequest(s: Subject, items: ResolvedItem[], records: string[], reveal: boolean, uses: number | null, reason: string | null, cmd: string | null): Reply {
    const cool = this.pending.cooldownFor(s, records);
    if (cool > 0) { this.log("secrets.request", { state: "cooldown", n: records.length, kind: s.kind }); return fail("denied-cooldown", { retryAfter: cool }); }
    const names = [...new Set(items.map((i) => i.name))];
    const existing = this.pending.find(s, records, reveal, uses);
    if (existing) return ok({ state: "pending", request: { id: existing.id, names: existing.names, expiresAt: existing.expiresAt } }, 202);
    if (this.pending.countFor(s) >= LIMITS.pendingPerSubject || this.pending.pending().length >= LIMITS.pendingTotal) {
      this.log("secrets.request", { state: "too-many-pending", n: records.length, kind: s.kind });
      return fail("too-many-pending", { retryAfter: 60 });
    }
    const k = `${s.kind}:${s.pid}`;
    const wait = Math.max(this.reqSubject.peek(k), this.reqTotal.peek("all"));
    if (wait) { this.log("secrets.request", { state: "rate-limited", n: records.length, kind: s.kind }); return fail("rate-limited", { retryAfter: wait }); }
    this.reqSubject.take(k); this.reqTotal.take("all");
    const distinct = this.pending.noteBurst(s, records);
    const r = this.pending.create({ subject: s, records, names, reveal, uses, reason, cmd, burst: distinct >= LIMITS.burstDistinct ? distinct : 0 });
    this.log("secrets.request", { state: "pending", n: records.length, kind: s.kind });
    return ok({ state: "pending", request: { id: r.id, names: r.names, expiresAt: r.expiresAt } }, 202);
  }

  private parseUses(v: unknown): number | null | false {
    if (v === undefined || v === null) return null;
    return isInt(v) && v >= 1 && v <= 1000 ? v : false;
  }

  request(s: Subject, body: Record<string, unknown>): Reply {
    const g = this.gate();
    if (g) return g;
    const res = this.mirror.resolve(body.refs);
    if (!res.ok) return fail(res.error);
    const reveal = body.reveal === true;
    const uses = reveal ? 1 : this.parseUses(body.uses);
    if (uses === false) return fail("bad-request", { what: "uses" });
    if (reveal && res.records.some((r) => this.mirror.item(r)?.reveal === "never")) return fail("reveal-never");
    const have = this.coveringGrants(s, res.records, reveal);
    if (have) return ok({ state: "granted", grants: have.map((x) => this.grantView(x)) });
    return this.openRequest(s, res.items, res.records, reveal, uses, cleanText(body.reason, LIMITS.reasonMax), cleanText(body.cmd, LIMITS.cmdMax));
  }

  async getRequest(s: Subject, id: string | null, waitSec: number): Promise<Reply> {
    const g = this.gate();
    if (g) return g;
    const own = (r: SecretRequest | undefined) => r && r.subject.kind === s.kind && r.subject.pid === s.pid && Math.abs(r.subject.startedAtEst - s.startedAtEst) <= LIMITS.startSkewSec;
    if (!id || !own(this.pending.get(id))) return fail("unknown-request");
    await this.pending.wait(id, Math.min(Math.max(0, waitSec), LIMITS.longPollMaxSec) * 1000);
    if (!this.available) return fail("vault-unavailable");
    const r = this.pending.get(id);
    if (!r) return fail("unknown-request");
    if (r.state === "granted") {
      const have = this.coveringGrants(s, r.records, r.reveal);
      return ok({ state: "granted", grants: (have ?? []).map((x) => this.grantView(x)) });
    }
    return ok({ state: r.state });
  }

  cancel(s: Subject, id: unknown): Reply {
    const g = this.gate();
    if (g) return g;
    if (typeof id !== "string") return fail("bad-request", { what: "id" });
    if (this.pending.cancel(id, s)) this.syncLog.push({ kind: "cancel", requestId: id });
    return ok({});
  }

  async use(s: Subject, body: Record<string, unknown>): Promise<Reply> {
    const g = this.gate();
    if (g) return g;
    const mode = body.mode;
    if (mode !== "env" && mode !== "stdin" && mode !== "print") return fail("bad-request", { what: "mode" });
    if (!b64urlExact(body.pub, 32)) return fail("bad-request", { what: "pub" });
    const res = this.mirror.resolve(body.refs);
    if (!res.ok) return fail(res.error);
    const print = mode === "print";
    if (print && res.records.some((r) => this.mirror.item(r)?.reveal === "never")) return fail("reveal-never");
    if (this.mirror.state === "paused") { this.log("secrets.use", { ok: false, why: "paused" }); return fail("vault-paused"); }
    const grants = this.coveringGrants(s, res.records, print);
    const reason = cleanText(body.reason, LIMITS.reasonMax), cmd = cleanText(body.cmd, LIMITS.cmdMax);
    if (!grants) {
      this.log("secrets.use", { ok: false, why: "no-grant" });
      if (body.ask === true) {
        const uses = print ? 1 : this.parseUses(body.uses);
        if (uses === false) return fail("bad-request", { what: "uses" });
        return this.openRequest(s, res.items, res.records, print, uses, reason, cmd);
      }
      return fail("no-grant");
    }
    for (const gr of grants) {
      const wait = this.usePerGrant.peek(gr.id);
      if (wait) { this.log("secrets.use", { ok: false, why: "rate-limited" }); return fail("rate-limited", { retryAfter: wait }); }
    }
    if (this.inflight.size >= LIMITS.usesInFlightMax) return fail("vault-busy");
    for (const gr of grants) this.usePerGrant.take(gr.id);
    const useId = `use_${randomBytes(8).toString("hex")}`;
    const sealed = await new Promise<(VaultFrame & { t: "vault.sealed" }) | null>((resolve) => {
      const timer = setTimeout(() => entry.done(null), this.opts.sealWaitMs ?? LIMITS.sealWaitMs);
      timer.unref?.();
      const entry: InFlightUse = { useId, at: this.clock.wallSec(), grantIds: grants.map((x) => x.id), items: res.items, pub: body.pub as string,
        mode, cmd, subjectPid: s.pid, callerPid: s.callerPid,
        done: (r) => { clearTimeout(timer); if (this.inflight.delete(useId)) { this.syncLog.bump(); resolve(r); } } };
      this.inflight.set(useId, entry);
      this.syncLog.bump();
    });
    if (!sealed) { this.log("secrets.use", { ok: false, why: this.available ? "busy" : "unavailable" }); return fail(this.available ? "vault-busy" : "vault-unavailable"); }
    if (!sealed.ok) {
      this.log("secrets.use", { ok: false, why: sealed.error });
      if (sealed.error === "paused") return fail("vault-paused");
      if (sealed.error === "record-gone") return fail("not-available");
      if (sealed.error === "read-failed") return fail("vault-busy");
      return fail("grant-gone");
    }
    for (const id of grants.map((x) => x.id)) this.mirror.countUse(id);
    this.log("secrets.use", { ok: true, why: mode });
    const expiresAt = Math.min(...grants.map((x) => this.mirror.expiresAt(x)));
    const lefts = grants.map((x) => sealed.usesLeft[x.id] ?? this.mirror.usesLeft(x)).filter((v): v is number => v !== null);
    // Szyfrogram tylko w tej odpowiedzi; usługa go nie zachowuje.
    return ok({ useId, items: res.items.map((i) => ({ ref: i.ref, name: i.name, field: i.field })),
      epk: sealed.epk, nonce: sealed.nonce, box: sealed.box, expiresAt, usesLeft: lefts.length ? Math.min(...lefts) : null });
  }

  /** Tylko człowiek (sprawdza trasa). Zabiera, nigdy nie dodaje. */
  revoke(body: Record<string, unknown>): Reply {
    if (!this.supervised || !this.key) return fail("vault-unavailable");
    let ids: string[];
    if (body.all === true) ids = this.mirror.revoke("all");
    else if (typeof body.grantId === "string" && /^gr_[0-9a-f]{16}$/.test(body.grantId)) ids = this.mirror.revoke(body.grantId);
    else return fail("bad-request", { what: "grantId" });
    for (const id of ids) this.syncLog.push({ kind: "revoke", grantId: id });
    return ok({ revoked: ids.length });
  }

  // ── nadzorca ───────────────────────────────────────────────────────────────

  /** `GET /api/secrets/sync`; wołający już sprawdzony jako nadzorca. */
  async sync(nonce: string, since: number, ack: number | null, waitSec: number): Promise<Reply> {
    if (!this.supervised) return fail("vault-unavailable");
    if (!this.key) return { status: 409, body: { ok: false, error: "no-hello" } };
    if (ack !== null) this.syncLog.ack(ack);
    const { list } = this.syncLog.pendingEvents();
    if (!list.length && this.syncLog.seq <= since) await this.syncLog.wait(since, Math.min(Math.max(0, waitSec), LIMITS.longPollMaxSec) * 1000);
    if (!this.key) return fail("vault-unavailable");
    const ev = this.syncLog.pendingEvents();
    const need = [...(this.mirror.haveCatalog ? [] : ["catalog"]), ...(this.mirror.haveGrants ? [] : ["grants"])];
    const requests = this.pending.pending().map((r) => ({ id: r.id, createdAt: r.createdAt, expiresAt: r.expiresAt,
      subject: { kind: r.subject.kind, agent: r.subject.agent, pid: r.subject.pid, startedAtEst: r.subject.startedAtEst, label: r.subject.label, cwd: r.subject.cwd },
      records: r.records, names: r.names, reveal: r.reveal, uses: r.uses, reason: r.reason, cmd: r.cmd, burst: r.burst }));
    const uses = [...this.inflight.values()].map((u) => ({ useId: u.useId, at: u.at, grantIds: u.grantIds,
      items: u.items.map((i) => ({ record: i.record, field: i.field })), pub: u.pub, mode: u.mode, cmd: u.cmd, subjectPid: u.subjectPid, callerPid: u.callerPid }));
    const payload = JSON.stringify({ v: 1, nonce, at: this.clock.wallSec(), seq: this.syncLog.seq, cursor: ev.cursor, need, requests, uses,
      cancels: ev.list.filter((e) => e.kind === "cancel").map((e) => (e as { requestId: string }).requestId),
      revokes: ev.list.filter((e) => e.kind === "revoke").map((e) => ({ grantId: (e as { grantId: string }).grantId })),
      events: ev.list.filter((e) => e.kind === "event").map((e) => { const x = e as { at: number; event: string; why: string }; return { at: x.at, kind: x.event, why: x.why }; }) });
    if (requests.length || uses.length) this.log("secrets.sync", { requests: requests.length, uses: uses.length });
    return { status: 200, body: { ok: true, payload, mac: vaultMac(this.key, payload) } };
  }

  /** Wszystko gaśnie: lustro, prośby, użycia w locie, klucz (zerowany). Nieodwracalne dla tej instancji. */
  close(why: "pipe" | "close" | "disabled" = "close"): void {
    if (this.closed) return;
    this.closed = true;
    this.detach?.();
    this.detach = null;
    this.decoder.reset();
    for (const u of [...this.inflight.values()]) u.done(null);
    this.inflight.clear();
    this.mirror.clear();
    this.pending.clear();
    this.syncLog.clear();
    this.key?.fill(0);
    this.key = null;
    for (const c of [this.reqSubject, this.reqTotal, this.usePerGrant, this.reads, this.refusals]) c.clear();
    this.log("secrets.closed", { why });
  }
}

// ── wpięcie w serwer tablicy ─────────────────────────────────────────────────

export interface InstallSecretsOptions {
  /** `MC_DOCK_SUPERVISOR=stdin`: tylko wtedy słuchacz stdin i działające trasy. */
  supervised: boolean;
  stdin?: Readable;
  /** Identyfikacja strażnikiem (ta sama instancja co reszta serwera). */
  identify(req: import("node:http").IncomingMessage): Promise<import("../core/peer-guard").PeerInfo>;
  /** Tabela procesów (getter — serwer ustawia ją leniwie). */
  procs(): import("./subject").SubjectProcs | undefined;
  log?: SecretsLog;
  clock?: Clock;
  cwdOf?: import("./subject").CwdReader;
}

export interface InstalledSecrets {
  service: SecretsService;
  route: import("./routes").SecretsRouteContext;
  close(): void;
}

export function installSecrets(o: InstallSecretsOptions): InstalledSecrets {
  const clock = o.clock ?? systemClock;
  const service = new SecretsService({ supervised: o.supervised, clock, ...(o.log ? { log: o.log } : {}) });
  if (o.supervised && o.stdin) service.attachStdin(o.stdin);
  const cwd = new CwdCache(o.cwdOf);
  const empty: import("./subject").SubjectProcs = { get: () => undefined };
  return {
    service,
    route: { service, identify: o.identify, subject: (peer) => resolveSubject(peer, o.procs() ?? empty, clock.wallSec(), cwd) },
    close: () => { service.close("close"); cwd.clear(); },
  };
}
