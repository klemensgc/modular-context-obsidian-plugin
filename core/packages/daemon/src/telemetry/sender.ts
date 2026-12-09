/** Nadawca telemetrii: jedyny kod usługi, który łączy się z PostHogiem.
 *
 *  Nie powstaje (`TelemetrySender.create` zwraca null), gdy token jest pusty albo host nie jest hostem chmury
 *  europejskiej; wtedy nie ma obiektu, który mógłby otworzyć połączenie. Każde żądanie sprawdza oba warunki
 *  jeszcze raz tuż przed `fetch`.
 *
 *  Przebieg (`flush`): bramka → zdalna konfiguracja (tylko przy otwartej bramce, bo samo pobranie to połączenie)
 *  → odczyt kolejki (każdy wiersz sprawdzany od zera, patrz queue.ts) → plan: bramka per strumień, blokady
 *  zdalne, limity dzienne, próbkowanie → koperta i ostatnia walidacja → paczki do 50 zdarzeń i 256 KB.
 *  Wyjątki w trybie `single` idą pojedynczo na `/i/v0/e/`, reszta paczką na `/batch/`.
 *
 *  Odpowiedzi: 2xx = wiersze usunięte; brak sieci, 5xx, 429 = wycofywanie wykładnicze od 1 min do 6 h z losowym
 *  rozrzutem, kolejka czeka; 401/403 trzy razy z rzędu = sen na dobę; inne 4xx = paczka odrzucona, liczona,
 *  bez ponawiania.
 *
 *  Klasa K (zgłoszenie, odpowiedź na pytanie) wychodzi także przy wyłączonym przełączniku, ale nigdy przy
 *  pustym tokenie, obcym kanale, w piaskownicy ani przy zdalnym wyłączeniu wszystkiego; dostaje jednorazowy
 *  identyfikator (chyba że człowiek zaznaczył powiązanie i bramka jest otwarta), a przy zamkniętej bramce
 *  nie niesie commita, czas zdarzenia i czas błędów w paczce są co do doby, a powiązania nie ma (`closedGateView`). */
import { randomUUID } from "node:crypto";
import { BATCH_PATH, EU_HOST, FLAGS_PATH, SINGLE_PATH, tokenUsable, type ExceptionTransport, type TelemetryConfig } from "./config";
import type { TelemetryControl } from "./control";
import { DailyLimits, SentReports, DEFAULT_DAILY_CAPS, type DailyCaps, type Quota } from "./daily";
import { closedGateView, dayOf } from "./feedback";
import type { GateDecision, GateReason } from "./gate";
import { K_ID_FIELD, type QueueItem, type TelemetryQueue } from "./queue";
import { combine, NO_REMOTE, parseFlagsResponse, type RemoteControl } from "./remote-config";
import { SCHEMA } from "./schema";
import { validateEvent, type PoisonContext } from "./validate";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

/** Powody zamknięcia, przy których wiersze klasy A czekające w kolejce są usuwane (wyłączenie czyści kolejkę). */
export const PURGE_REASONS: ReadonlySet<GateReason> = new Set<GateReason>(["lock-file", "env", "file-off", "off-seen", "remote-off", "app-off", "usage-not-asked"]);
/** Bezpieczniki budowy: przy nich nie wychodzi nawet klasa K. */
export const FUSE_REASONS: ReadonlySet<GateReason> = new Set<GateReason>(["token-empty", "channel", "sandbox"]);

export interface SenderTuning {
  batchMax: number;
  batchBytes: number;
  flushMs: number;
  /** Tyle dopisanych wierszy uruchamia wysyłkę przed terminem. */
  flushAfter: number;
  backoffMinMs: number;
  backoffMaxMs: number;
  flagsMs: number;
  requestTimeoutMs: number;
  shutdownMs: number;
  authFailLimit: number;
  authSleepMs: number;
}

const H = 60 * 60 * 1000;
export const DEFAULT_TUNING: SenderTuning = {
  batchMax: 50, batchBytes: 256 * 1024, flushMs: 60_000, flushAfter: 20, backoffMinMs: 60_000, backoffMaxMs: 6 * H,
  flagsMs: H, requestTimeoutMs: 10_000, shutdownMs: 2_000, authFailLimit: 3, authSleepMs: 24 * H,
};

export interface FetchResponse { status: number; headers: { get(name: string): string | null }; json(): Promise<unknown> }
/** `redirect: "manual"`: przekierowanie nie jest śledzone. Odpowiedź 3xx wraca do nadawcy jako zwykły status. */
export type FetchFn = (url: string, init: { method: "POST"; headers: Record<string, string>; body: string; signal: AbortSignal; redirect: "manual" }) => Promise<FetchResponse>;

export interface SenderOptions {
  config: TelemetryConfig;
  control: TelemetryControl;
  queue: TelemetryQueue;
  /** Katalog telemetrii (limity dzienne, pamięć wysłanych zgłoszeń). */
  dir: string;
  /** Właściwości wspólne (wersje, kanał, system), dokładane do każdego zdarzenia. */
  common?: () => Record<string, unknown>;
  serviceVersion?: string | null;
  /** Ograniczenia lokalne (z konfiguracji budowy); zdalne mogą je tylko zaostrzyć. */
  local?: Partial<RemoteControl>;
  caps?: Partial<DailyCaps>;
  fetch?: FetchFn;
  now?: () => number;
  random?: () => number;
  tuning?: Partial<SenderTuning>;
  /** Tylko testy: dopuszcza atrapę serwera `http://127.0.0.1:<port>`. */
  allowLoopback?: boolean;
  poison?: PoisonContext;
  log?: LogFn;
}

export interface SenderStats {
  sent: number;
  /** Koperty odrzucone przez ostatnią walidację + wiersze odrzucone przy odczycie kolejki. */
  schemaRejected: number;
  /** Limity dzienne, limity kolejki, blokady zdalne, paczki odrzucone 4xx. */
  eventsDropped: number;
  /** Ten sam odcisk błędu ponad limit doby. */
  errorsSuppressed: number;
  sampledOut: number;
  purged: number;
  replays: number;
  rejected4xx: number;
  lastFailure: string | null;
  sleepUntil: number;
}

export type FlushStatus = "inactive" | "waiting" | "done" | "backoff" | "asleep";

const LOOPBACK = /^http:\/\/127\.0\.0\.1:\d{1,5}$/;

/** Czy wolno w ogóle utworzyć nadawcę: token zgodny ze wzorcem tokenu projektu i host chmury europejskiej
 *  (atrapa tylko w testach). Klucz osobisty, napis z odstępem albo dowolny inny niepusty tekst nie wystarcza. */
export function senderAllowed(config: TelemetryConfig, allowLoopback = false): boolean {
  return tokenUsable(config.token) && (config.host === EU_HOST || (allowLoopback && LOOPBACK.test(config.host)));
}

interface Planned { item: QueueItem; quota: Quota; fp: string | null; kid: string | null; env: Envelope }
interface Envelope { event: string; distinct_id: string; timestamp: string; properties: Record<string, unknown> }
type PostResult = { kind: "ok" } | { kind: "auth"; status: number } | { kind: "retry"; cls: string; retryAfterMs: number } | { kind: "reject"; status: number };

export class TelemetrySender {
  private readonly t: SenderTuning;
  private readonly now: () => number;
  private readonly random: () => number;
  private readonly fetchFn: FetchFn;
  private readonly log: LogFn;
  private readonly daily: DailyLimits;
  private readonly sentIds: SentReports;
  private readonly local: RemoteControl;
  private remote: RemoteControl = { ...NO_REMOTE };
  private nextFlagsAt = 0;
  private backoffN = 0;
  private authFails = 0;
  private sleepUntil = 0;
  private timeoutMs: number;
  private timer: ReturnType<typeof setInterval> | null = null;
  private appended = 0;
  private running: Promise<FlushStatus> | null = null;
  private closed = false;
  private readonly st: Omit<SenderStats, "sleepUntil" | "schemaRejected" | "eventsDropped"> & { finalRejected: number; dropped: number } = {
    sent: 0, finalRejected: 0, dropped: 0, errorsSuppressed: 0, sampledOut: 0, purged: 0, replays: 0, rejected4xx: 0, lastFailure: null,
  };

  /** Nadawca albo null (pusty token, obcy host). Null znaczy: w tym procesie nie ma kodu, który by wysłał. */
  static create(opts: SenderOptions): TelemetrySender | null {
    return senderAllowed(opts.config, opts.allowLoopback) ? new TelemetrySender(opts) : null;
  }

  private constructor(private readonly opts: SenderOptions) {
    this.t = { ...DEFAULT_TUNING, ...opts.tuning };
    this.now = opts.now ?? Date.now;
    this.random = opts.random ?? Math.random;
    this.fetchFn = opts.fetch ?? ((url, init) => fetch(url, init));
    this.log = opts.log ?? (() => undefined);
    this.daily = new DailyLimits(opts.dir, { ...DEFAULT_DAILY_CAPS, ...opts.caps }, this.now);
    this.sentIds = new SentReports(opts.dir, this.now);
    this.local = { ...NO_REMOTE, ...opts.local };
    this.timeoutMs = this.t.requestTimeoutMs;
    this.applyLimits();
  }

  /** Ograniczenia w użyciu: lokalne złożone ze zdalnymi (zawsze ostrzejsze). */
  effective(): RemoteControl {
    return combine(this.local, this.remote, this.opts.serviceVersion ?? null);
  }

  private applyLimits(): void {
    const e = this.effective();
    this.opts.control.setRemoteLimits({ disableAll: e.disableAll, disableErrors: e.disableErrors, disableUsage: e.disableUsage });
  }

  /** Wysyłka co `flushMs` (zegar nie trzyma procesu przy życiu). */
  start(): void {
    if (this.timer || this.closed) return;
    this.timer = setInterval(() => { void this.flush(); }, this.t.flushMs);
    this.timer.unref?.();
  }

  /** Sygnał „dopisano wiersz”: po `flushAfter` wierszach wysyłka rusza przed terminem. */
  nudge(): void {
    if (this.closed || ++this.appended < this.t.flushAfter) return;
    this.appended = 0;
    void this.flush();
  }

  /** Zamykanie: jedna próba z limitem `shutdownMs`, potem koniec. */
  async shutdown(): Promise<void> {
    if (this.timer) { clearInterval(this.timer); this.timer = null; }
    if (this.closed) return;
    this.timeoutMs = this.t.shutdownMs;
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([this.flush(), new Promise<void>((r) => { timer = setTimeout(r, this.t.shutdownMs); timer.unref?.(); })]);
    if (timer) clearTimeout(timer);
    this.closed = true;
  }

  flush(): Promise<FlushStatus> {
    if (this.closed) return Promise.resolve("inactive");
    if (!this.running) this.running = this.run().catch((e: unknown) => {
      this.st.lastFailure = e instanceof Error ? e.name : "other";
      this.log("tel.send.error", { class: this.st.lastFailure });
      return "done" as FlushStatus;
    }).finally(() => { this.running = null; });
    return this.running;
  }

  /** Czy wiersz klasy K o tym identyfikatorze już wyszedł (pamięć wysłanych z pliku i z tego życia procesu). */
  wasSent(id: string): boolean {
    this.sentIds.load();
    return this.sentIds.has(id);
  }

  stats(): SenderStats {
    const q = this.opts.queue.stats();
    return {
      sent: this.st.sent, schemaRejected: this.st.finalRejected + q.rejected, eventsDropped: this.st.dropped + q.dropped,
      errorsSuppressed: this.st.errorsSuppressed, sampledOut: this.st.sampledOut, purged: this.st.purged, replays: this.st.replays,
      rejected4xx: this.st.rejected4xx, lastFailure: this.st.lastFailure, sleepUntil: this.sleepUntil,
    };
  }

  private async run(): Promise<FlushStatus> {
    if (!senderAllowed(this.opts.config, this.opts.allowLoopback)) return "inactive";
    if (this.now() < this.sleepUntil) return this.authFails >= this.t.authFailLimit ? "asleep" : "waiting";
    let d = this.opts.control.decision();
    if (this.opts.config.controlFlag !== "" && (d.errors.open || d.usage.open) && this.now() >= this.nextFlagsAt) {
      await this.refreshRemote();
      d = this.opts.control.decision();
    }
    const rc = this.effective();
    const items = this.opts.queue.load();
    this.daily.load();
    this.sentIds.load();

    const drop = new Set<string>();
    const plan: Planned[] = [];
    const pending = { usage: 0, errors: 0, reports: 0, fp: new Map<string, number>() };
    const plannedIds = new Set<string>();
    const fuse = FUSE_REASONS.has(d.errors.reason) || FUSE_REASONS.has(d.usage.reason);
    let installId: string | null | undefined;
    const getInstallId = () => (installId === undefined ? (installId = this.opts.control.installId()) : installId);

    for (const item of items) {
      const name = item.clean.event;
      if (item.cls === "K") {
        if (fuse || rc.disableAll) continue;
        const kid = item.clean.properties[K_ID_FIELD[name]] as string;
        if (this.sentIds.has(kid) || plannedIds.has(kid)) { drop.add(item.key); this.st.replays++; continue; }
        if (rc.blockedEvents.includes(name) || this.daily.check("reports", null, pending) !== "ok") { drop.add(item.key); this.st.dropped++; continue; }
        const env = this.envelope(item, d, 1, null);
        if (!env) { drop.add(item.key); continue; }
        pending.reports++;
        plannedIds.add(kid);
        plan.push({ item, quota: "reports", fp: null, kid, env });
        continue;
      }
      const s = name === "$exception" ? d.errors : d.usage;
      if (!s.open) {
        if (PURGE_REASONS.has(s.reason)) { drop.add(item.key); this.st.purged++; }
        continue;
      }
      if (rc.blockedEvents.includes(name)) { drop.add(item.key); this.st.dropped++; continue; }
      const quota: Quota = name === "$exception" ? "errors" : "usage";
      const fpRaw = item.clean.properties.$exception_fingerprint;
      const fp = typeof fpRaw === "string" ? fpRaw : null;
      const verdict = this.daily.check(quota, fp, pending);
      if (verdict === "fingerprint") { drop.add(item.key); this.st.errorsSuppressed++; continue; }
      if (verdict === "cap") { drop.add(item.key); this.st.dropped++; continue; }
      const rate = Math.min(1, Math.max(0, item.def.sample)) * rc.sampleMultiplier;
      if (!(this.random() < rate)) { drop.add(item.key); this.st.sampledOut++; continue; }
      const id = getInstallId();
      if (!id) continue;
      const env = this.envelope(item, d, rate, id);
      if (!env) { drop.add(item.key); continue; }
      pending[quota]++;
      if (fp) pending.fp.set(fp, (pending.fp.get(fp) ?? 0) + 1);
      plan.push({ item, quota, fp, kid: null, env });
    }

    const transport: ExceptionTransport = rc.exceptionTransport ?? this.opts.config.exceptionTransport;
    const singles = plan.filter((p) => transport === "single" && p.env.event === "$exception");
    const batched = plan.filter((p) => !singles.includes(p));
    let status: FlushStatus = "done";
    const sent = new Set<string>();

    const settle = (r: PostResult, group: Planned[]): boolean => {
      if (r.kind === "ok") {
        for (const p of group) {
          sent.add(p.item.key);
          this.daily.commit(p.quota, p.fp);
          if (p.kid) this.sentIds.add(p.kid);
        }
        this.st.sent += group.length;
        this.backoffN = 0;
        this.authFails = 0;
        return true;
      }
      if (r.kind === "reject") {
        for (const p of group) drop.add(p.item.key);
        this.st.rejected4xx += group.length;
        this.st.dropped += group.length;
        this.st.lastFailure = `http_${r.status}`;
        this.log("tel.send.rejected", { status: r.status, events: group.length });
        return true;
      }
      if (r.kind === "auth") {
        this.st.lastFailure = `http_${r.status}`;
        if (++this.authFails >= this.t.authFailLimit) {
          this.sleepUntil = this.now() + this.t.authSleepMs;
          status = "asleep";
          this.log("tel.send.asleep", { status: r.status });
          return false;
        }
        this.backoff(0);
        status = "backoff";
        return false;
      }
      this.st.lastFailure = r.cls;
      this.backoff(r.retryAfterMs);
      status = "backoff";
      this.log("tel.send.backoff", { class: r.cls, step: this.backoffN });
      return false;
    };

    for (const planned of this.chunk(batched)) {
      const group = this.stillAllowed(planned, d, drop);
      if (!group.length) continue;
      const r = await this.post(BATCH_PATH, { api_key: this.opts.config.token, batch: group.map((p) => p.env) });
      if (!settle(r, group)) break;
    }
    if (status === "done") {
      for (const planned of singles) {
        const [p] = this.stillAllowed([planned], d, drop);
        if (!p) continue;
        const { distinct_id, ...rest } = p.env;
        const r = await this.post(SINGLE_PATH, { token: this.opts.config.token, event: rest.event, timestamp: rest.timestamp, properties: { ...rest.properties, distinct_id } });
        if (!settle(r, [p])) break;
      }
    }

    this.opts.queue.remove([...drop, ...sent]);
    try { this.daily.save(); this.sentIds.save(); } catch { this.log("tel.send.state-error"); }
    return status;
  }

  /** Bramka sprawdzana od nowa tuż przed każdą wysyłką: wyłączenie przyjęte w trakcie opróżniania kolejki zatrzymuje
   *  wszystko, co jeszcze nie wyszło. Zamknięty strumień automatyczny wypada albo czeka tak jak przy planowaniu;
   *  zgłoszenie czeka przy bezpieczniku i zdalnym wyłączeniu wszystkiego, a po zamknięciu bramki dostaje kopertę
   *  zamkniętej bramki (bez powiązania z instalacją). */
  private stillAllowed(group: Planned[], planned: GateDecision, drop: Set<string>): Planned[] {
    const d = this.opts.control.decision();
    const rc = this.effective();
    const fuse = FUSE_REASONS.has(d.errors.reason) || FUSE_REASONS.has(d.usage.reason);
    const wasOpen = planned.errors.open || planned.usage.open;
    const isOpen = d.errors.open || d.usage.open;
    const out: Planned[] = [];
    for (const p of group) {
      if (p.item.cls === "K") {
        if (fuse || rc.disableAll) continue;
        if (wasOpen && !isOpen) {
          const env = this.envelope(p.item, d, 1, null);
          if (!env) { drop.add(p.item.key); continue; }
          out.push({ ...p, env });
          continue;
        }
        out.push(p);
        continue;
      }
      const s = p.item.clean.event === "$exception" ? d.errors : d.usage;
      if (!s.open) {
        if (PURGE_REASONS.has(s.reason)) { drop.add(p.item.key); this.st.purged++; }
        continue;
      }
      out.push(p);
    }
    return out;
  }

  /** Koperta do wysłania z kopii po czyszczeniu; ostatnia walidacja całości. Null = odrzucona. */
  private envelope(item: QueueItem, d: GateDecision, rate: number, installId: string | null): Envelope | null {
    const isK = item.cls === "K";
    const open = d.errors.open || d.usage.open;
    let props: Record<string, unknown> = {
      ...(this.opts.common?.() ?? {}),
      ...item.clean.properties,
      schema_version: SCHEMA.schema_version,
      component: item.clean.src,
      sample_rate: rate,
      $process_person_profile: false,
      $geoip_disable: true,
    };
    let distinct = installId;
    let timestamp = item.clean.timestamp;
    if (isK) {
      // Przy zamkniętej bramce identyfikator instalacji nie jest ani czytany, ani tworzony.
      distinct = item.clean.properties.linked_install === true && open ? this.opts.control.installId() ?? randomUUID() : randomUUID();
      if (!open) {
        props = closedGateView(props);
        timestamp = dayOf(timestamp);
      }
    }
    if (!distinct) return null;
    const env: Envelope = { event: item.clean.event, distinct_id: distinct, timestamp, properties: props };
    const res = validateEvent(env, { ctx: this.opts.poison, src: item.clean.src });
    if (!res.ok) {
      this.st.finalRejected++;
      this.log("tel.send.schema-rejected", { rule: res.rule });
      return null;
    }
    return env;
  }

  /** Paczki do `batchMax` zdarzeń i `batchBytes` bajtów. Pojedyncze zdarzenie większe od limitu idzie samo. */
  private chunk(plan: Planned[]): Planned[][] {
    const out: Planned[][] = [];
    let cur: Planned[] = [];
    let bytes = 0;
    for (const p of plan) {
      const b = Buffer.byteLength(JSON.stringify(p.env)) + 1;
      if (cur.length && (cur.length >= this.t.batchMax || bytes + b > this.t.batchBytes)) { out.push(cur); cur = []; bytes = 0; }
      cur.push(p);
      bytes += b;
    }
    if (cur.length) out.push(cur);
    return out;
  }

  private backoff(retryAfterMs: number): void {
    const base = Math.min(this.t.backoffMaxMs, this.t.backoffMinMs * 2 ** this.backoffN);
    this.backoffN = Math.min(this.backoffN + 1, 30);
    const jittered = base * (0.5 + this.random() * 0.5);
    this.sleepUntil = this.now() + Math.min(this.t.backoffMaxMs, Math.max(jittered, retryAfterMs));
  }

  /** Zdalna konfiguracja: pobierana tylko przy otwartej bramce. Porażka = poprzednie ograniczenia zostają. */
  private async refreshRemote(): Promise<void> {
    this.nextFlagsAt = this.now() + this.t.flagsMs;
    const r = await this.request(FLAGS_PATH, { api_key: this.opts.config.token, distinct_id: randomUUID() });
    if (!r || r.status < 200 || r.status >= 300) return;
    let body: unknown;
    try { body = await r.json(); } catch { return; }
    this.remote = parseFlagsResponse(body, this.opts.config.controlFlag);
    this.applyLimits();
    this.log("tel.remote", { disableAll: !!this.effective().disableAll });
  }

  private async post(path: string, body: unknown): Promise<PostResult> {
    const r = await this.request(path, body);
    if (!r) return { kind: "retry", cls: "network", retryAfterMs: 0 };
    const s = r.status;
    if (s >= 200 && s < 300) return { kind: "ok" };
    if (s === 401 || s === 403) return { kind: "auth", status: s };
    if (s === 429 || s >= 500) {
      const ra = Number(r.headers.get("retry-after"));
      return { kind: "retry", cls: s === 429 ? "http_429" : "http_5xx", retryAfterMs: Number.isFinite(ra) && ra > 0 ? ra * 1000 : 0 };
    }
    if (s >= 400) return { kind: "reject", status: s };
    // Przekierowanie nigdy nie jest sukcesem i nigdy nie jest śledzone: wiersze czekają pod stałym hostem.
    if (s >= 300 && s < 400) return { kind: "retry", cls: "http_redirect", retryAfterMs: 0 };
    return { kind: "retry", cls: "http_other", retryAfterMs: 0 };
  }

  /** Jedyne miejsce z `fetch`. Warunki nadawcy sprawdzane jeszcze raz tuż przed połączeniem. Przekierowania nie są
   *  śledzone (`redirect: "manual"`): domyślny `fetch` przy 307/308 wysłałby to samo ciało, z tokenem, pod adres
   *  z nagłówka `Location`, czyli poza `EU_HOST`. */
  private async request(path: string, body: unknown): Promise<FetchResponse | null> {
    const { host, token } = this.opts.config;
    if (!tokenUsable(token) || !senderAllowed(this.opts.config, this.opts.allowLoopback)) return null;
    try {
      return await this.fetchFn(`${host}${path}`, {
        method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(this.timeoutMs),
        redirect: "manual",
      });
    } catch {
      return null;
    }
  }
}
