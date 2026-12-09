/** Telemetria wpięta w usługę: bramka, kolejka, nadawca, podsłuch dziennika, błędy, dzienne zdarzenie.
 *
 *  Bezpieczniki budowy działają przed czymkolwiek: przy pustym tokenie, tokenie niezgodnym ze wzorcem, obcym kanale
 *  albo w piaskownicy (`MC_DOCK_DIR`) nie powstaje ani kolejka, ani nadawca. Wtedy `emit`, podsłuch i ścieżka
 *  awaryjna nie dotykają dysku i nie otwierają połączeń; trasy odpowiadają, ale niczego nie przyjmują.
 *
 *  Wiersz trafia do kolejki tylko wtedy, gdy jego strumień (`errors` albo `usage`) jest otwarty albo czeka wyłącznie
 *  na pierwszą ramkę aplikacji (usługa startuje chwilę przed nią). Wyłączony przełącznik, wyłącznik z pliku albo
 *  zmiennej i niepokazana informacja = zero wierszy. O samej wysyłce decyduje jeszcze raz nadawca, w chwili wysyłki.
 *
 *  Nazwy zdarzeń i właściwości pochodzą wyłącznie ze schematu; każdy wiersz przechodzi czyściciel i walidator przy
 *  przyjęciu i przy odczycie kolejki (queue.ts).
 *
 *  Zgłoszenie (feedback.ts): podgląd składa usługa, wysyłka przyjmuje tylko skrót tego podglądu z ważną pieczęcią
 *  aplikacji. Zgłoszenie wychodzi także przy wyłączonym przełączniku (gest człowieka), ale nigdy przy zamkniętym
 *  bezpieczniku budowy: bez kolejki nie ma czego zapisać. Pierścień ostatnich błędów działa zawsze, bo jest tylko
 *  w pamięci; wychodzi z niego coś wyłącznie w zgłoszeniu, po podglądzie. Pamięć numerów, limit i zdjęcie podglądu
 *  zmieniają się dopiero po trwałym zapisie wiersza w kolejce. */
import { chmodSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { buildTelemetryConfig, type TelemetryConfig } from "./config";
import { TelemetryControl, type TelemetryStatus } from "./control";
import { noteCount, noteSwallowed, takeCounters } from "./counters";
import { buildExceptionProperties, type ExceptionInput } from "./errors";
import { agentPreviewInput, buildFeedback, ErrorRing, FEEDBACK_EVENT, parsePreviewInput, PreviewBook, ReportQuota, RESOLVED_REPORTS, serviceLogRing, type AppVersions, type FeedbackContext, type LogRing, type PreviewInput } from "./feedback";
import { AgentReportBook, GuideModes, newReportCode, type AgentReportRecord } from "./agent-report";
import { snapshotDiagnostics, type RawSnapshot } from "./snapshot";
import type { Channel, GateReason, Stream } from "./gate";
import { defaultScrubContext, TelemetryQueue, type QueueSource } from "./queue";
import { EVENTS, SCHEMA } from "./schema";
import { FUSE_REASONS, senderAllowed, TelemetrySender, type FetchFn, type SenderStats, type SenderTuning } from "./sender";
import { readRegularFile, writeFileAtomic } from "./safe-io";
import { telemetryFiles, writeOff, type TelemetryFiles } from "./state";
import { propsDigest } from "./seal";
import { mapLogLine, type TapFields } from "./tap";
import type { Frame, ScrubContext } from "./scrub";
import type { PoisonContext } from "./validate";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

/** Stała wpisywana przez esbuild (`define` w esbuild.config.mjs) z reguły `scripts/telemetry-channel.mjs`. */
declare const MO_TELEMETRY_BUILD_CHANNEL: string | undefined;
const CHANNEL_VALUES: readonly Channel[] = ["stable", "candidate", "dev", "other"];

/** Napis z budowy → kanał; brak stałej albo wartość spoza listy = `other` (nic nie wychodzi, nawet z tokenem). */
export function channelFromBuild(v: unknown): Channel {
  return typeof v === "string" && (CHANNEL_VALUES as readonly string[]).includes(v) ? v as Channel : "other";
}

/** Kanał budowy usługi: z adresu `origin` klonu, z którego ją zbudowano (oficjalne repo publiczne = stable,
 *  oficjalne repo bet = candidate, repo prywatne = dev, reszta = other). Kod uruchomiony bez bundla = `other`. */
export const SERVICE_CHANNEL: Channel = channelFromBuild(typeof MO_TELEMETRY_BUILD_CHANNEL === "string" ? MO_TELEMETRY_BUILD_CHANNEL : undefined);

export interface TelemetryServiceOptions {
  files: TelemetryFiles;
  env: Record<string, string | undefined>;
  config: TelemetryConfig;
  channel: Channel;
  devToken?: boolean;
  sandbox: boolean;
  serviceVersion?: string | null;
  /** Właściwości wspólne dokładane przez nadawcę (wersje, kanał, architektura). */
  common?: () => Record<string, unknown>;
  /** Włączone funkcje (wartości spoza schematu są pomijane). */
  features?: () => string[];
  log?: LogFn;
  /** Limit zdarzeń z trasy lokalnej na minutę i źródło. */
  routeEventsPerMinute?: number;
  /** Tylko testy: atrapa serwera `http://127.0.0.1:<port>`. */
  allowLoopback?: boolean;
  fetch?: FetchFn;
  now?: () => number;
  random?: () => number;
  tuning?: Partial<SenderTuning>;
  scrub?: ScrubContext;
  poison?: PoisonContext;
  /** Znane nazwy z magazynów usługi (projekty, grupy, imię z ustawień): czyściciel tekstu zgłoszenia zamienia je
   *  na `<name>`. */
  names?: () => string[];
  /** Dziennik usługi do paczki zgłoszenia (domyślnie pierścień wypełniany przez `daemon.ts`). */
  logRing?: LogRing;
  /** Czas pracy procesu (ms) do paczki zgłoszenia. */
  uptimeMs?: () => number;
  /** Wersja CLI Claude znana usłudze (sonda wersji); do paczki idzie tylko część zgodna z typem `version`. */
  claudeCliVersion?: () => string | null;
  /** Ile ms wysyłka zgłoszenia czeka na pierwszą próbę nadawcy, zanim odpowie „zapisane”. */
  submitWaitMs?: number;
  /** Surowa migawka stanu do paczki zgłoszenia (dziennik zmian i odczyt aplikacji, Multiplayer); snapshot.ts czyści. */
  snapshot?: () => Promise<RawSnapshot>;
}

export type FeedbackPreviewResult =
  | { ok: true; active: boolean; gateOpen: boolean; properties: Record<string, unknown>; digest: string; message: string; masked: number }
  | { ok: false; error: "bad-request" | "invalid"; rule?: string };

export type FeedbackSubmitResult =
  | { ok: true; outcome: "sent" | "queued"; code: string }
  | { ok: false; error: "bad-request" | "inactive" | "preview-unknown" | "duplicate" | "seal-key-missing" | "seal-required" | "not-saved" }
  | { ok: false; error: "rate-limited"; retryAt: number };

/** Zgłoszenie agenta złożone i sprawdzone, czekające na zgodę aplikacji (ramka `app.do` z kluczem `about.report`). */
export interface AgentReportTicket { code: string; properties: Record<string, unknown>; message: string; masked: number; kind: string; entry: string }

export type AgentReportPrepared =
  | { ok: true; ticket: AgentReportTicket }
  | { ok: false; error: AgentReportClosed | "invalid" | "no-key" }
  | { ok: false; error: "limit"; retryAt: number };

export type AgentReportCommitted =
  | { ok: true; outcome: "sent" | "queued"; code: string; masked: number }
  | { ok: false; error: AgentReportClosed | "no-key" | "not-saved" };

/** Przyczyna zamkniętej bramki zgłoszeń agenta. `off` = wyłączone na tym Macu (plik blokady, zmienna, zapis
 *  w pliku stanu, wyłączenie zobaczone przez usługę, ramka aplikacji „wyłączone” po pokazaniu informacji); `pending` =
 *  aplikacja jeszcze nie przysłała stanu, pęk jeszcze nieodczytany albo informacja jeszcze nie stanęła na ekranie
 *  (nikt niczego nie wyłączył); `inactive` = ta budowa nic nie wysyła. */
export type AgentReportClosed = "off" | "pending" | "inactive";

/** Powody bramki, przy których budowa nic nie wysyła (bez tokenu, obcy kanał, piaskownica). */
const GATE_INACTIVE: ReadonlySet<GateReason> = new Set<GateReason>(["token-empty", "channel", "sandbox"]);
/** Powody bramki, przy których stan jeszcze nie przyszedł albo informacji jeszcze nie pokazano. */
const GATE_PENDING: ReadonlySet<GateReason> = new Set<GateReason>(["no-app-frame", "notice-not-shown"]);

/** Bramka zgłoszeń agenta z decyzji strumienia użycia i ramki aplikacji. Ramka „wyłączone” bez żadnego zapisanego
 *  źródła (plik stanu, blokada, zmienna widziana przez usługę) i bez informacji pokazanej to ramka sprzed odczytu pęku
 *  kluczy: każde wyłączenie człowieka w aplikacji idzie z identyfikatorem i trafia do pliku stanu, więc usługa widzi je
 *  jako `file-off` albo `off-seen`. Czysta funkcja (testy). */
export function agentReportGateOf(usage: { open: boolean; reason: GateReason }, app: { noticeShown: boolean } | null): "open" | AgentReportClosed {
  if (usage.open) return "open";
  if (GATE_INACTIVE.has(usage.reason)) return "inactive";
  if (GATE_PENDING.has(usage.reason)) return "pending";
  if (usage.reason === "app-off" && app?.noticeShown !== true) return "pending";
  return "off";
}

export const COUNT_BUCKETS = SCHEMA.buckets.count;

/** Pliki strony tablicy, które strona może podać w zgłoszeniu błędu (reszta = `other`). */
export const BOARD_FILES: readonly string[] = ["board.html", "board.js"];

/** Liczba → przedział z `buckets.count`. */
export function countBucket(n: number): string {
  if (!(n > 0)) return "0";
  if (n === 1) return "1";
  if (n <= 5) return "2_5";
  if (n <= 20) return "6_20";
  if (n <= 100) return "21_100";
  return "gt_100";
}

/** Czas → przedział z `buckets.duration`. */
export function durationBucket(ms: number): string {
  if (!(ms >= 0)) return "lt_100ms";
  if (ms < 100) return "lt_100ms";
  if (ms < 1000) return "lt_1s";
  if (ms < 5000) return "lt_5s";
  if (ms < 30_000) return "lt_30s";
  if (ms < 120_000) return "lt_2m";
  if (ms < 600_000) return "lt_10m";
  return "gte_10m";
}

const HOUR = 60 * 60 * 1000;

export class TelemetryService {
  readonly control: TelemetryControl;
  readonly queue: TelemetryQueue | null;
  readonly sender: TelemetrySender | null;
  private readonly log: LogFn;
  private readonly now: () => number;
  private readonly heartbeatFile: string;
  private inTap = false;
  private otherClasses = 0;
  private lastStats: Pick<SenderStats, "errorsSuppressed" | "eventsDropped" | "schemaRejected"> = { errorsSuppressed: 0, eventsDropped: 0, schemaRejected: 0 };
  private readonly routeHits = new Map<string, number[]>();
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;
  private stopped = false;
  /** Ostatnie błędy (pamięć procesu), do paczki zgłoszenia. */
  readonly errorRing = new ErrorRing();
  private readonly previews: PreviewBook;
  private readonly quota: ReportQuota;
  /** Numery zgłoszeń zapisanych w kolejce w tym życiu procesu. */
  private readonly acceptedCodes = new Set<string>();
  /** Limit i ostatnie zgłoszenia agentów (plik w katalogu telemetrii). */
  readonly agentReports: AgentReportBook;
  /** Tryb startu przewodnika per sesja (ze znaczników). */
  readonly guideModes = new GuideModes();
  /** Ostatnia surowa migawka (`refreshSnapshot`). */
  private lastSnapshot: RawSnapshot | null = null;

  constructor(private readonly opts: TelemetryServiceOptions) {
    this.log = opts.log ?? (() => undefined);
    this.now = opts.now ?? Date.now;
    this.previews = new PreviewBook(this.now);
    this.quota = new ReportQuota(this.now);
    this.agentReports = new AgentReportBook(opts.files.dir, this.now);
    this.heartbeatFile = join(opts.files.dir, "heartbeat.json");
    this.control = new TelemetryControl({
      files: opts.files, env: opts.env, token: opts.config.token, channel: opts.channel, devToken: opts.devToken, sandbox: opts.sandbox, log: opts.log,
    });
    const d = this.control.decision();
    const fused = FUSE_REASONS.has(d.errors.reason) || FUSE_REASONS.has(d.usage.reason) || !senderAllowed(opts.config, opts.allowLoopback);
    if (fused) {
      this.queue = null;
      this.sender = null;
      return;
    }
    this.queue = new TelemetryQueue({ dir: opts.files.dir, seal: this.control.seal, now: opts.now, scrub: opts.scrub, poison: opts.poison, log: opts.log });
    this.sender = TelemetrySender.create({
      config: opts.config, control: this.control, queue: this.queue, dir: opts.files.dir, common: opts.common,
      serviceVersion: opts.serviceVersion ?? null, fetch: opts.fetch, now: opts.now, random: opts.random, tuning: opts.tuning,
      allowLoopback: opts.allowLoopback, poison: opts.poison, log: opts.log,
    });
  }

  /** Czy ta budowa w ogóle zbiera (kolejka istnieje). Pusty token, obcy kanał, piaskownica = false. */
  get active(): boolean { return this.queue !== null; }

  // ── Ramki aplikacji ──────────────────────────────────────────────────────

  acceptStateFrame(raw: Record<string, unknown>): boolean {
    const ok = this.control.acceptStateFrame(raw);
    if (ok) void this.sender?.flush();
    return ok;
  }

  acceptKeyFrame(raw: Record<string, unknown>): boolean {
    return this.control.acceptKeyFrame(raw);
  }

  // ── Zdarzenia ───────────────────────────────────────────────────────────

  /** Czy strumień przyjmuje teraz wiersze: otwarty albo czekający tylko na pierwszą ramkę aplikacji. */
  accepting(stream: Stream): boolean {
    if (!this.queue || this.stopped) return false;
    const s = this.control.decision()[stream];
    return s.open || s.reason === "no-app-frame";
  }

  /** Zdarzenie klasy A ze schematu od nadawcy `src`. Zwraca, czy wiersz trafił do kolejki. Nie rzuca.
   *  Błąd (`$exception`) trafia najpierw do lokalnego pierścienia, niezależnie od bramki. */
  emit(event: string, properties: Record<string, unknown> = {}, src: QueueSource = "service"): boolean {
    try {
      const def = EVENTS.get(event);
      if (!def || def.class !== "A" || def.deprecated || !def.senders.includes(src)) return false;
      if (event === "$exception" && src !== "service") {
        this.errorRing.record(properties, this.now(), typeof properties.app_version === "string" ? properties.app_version : null);
      }
      return this.enqueue(event, properties, src);
    } catch {
      return false;
    }
  }

  private enqueue(event: string, properties: Record<string, unknown>, src: QueueSource): boolean {
    try {
      if (!this.accepting(event === "$exception" ? "errors" : "usage")) return false;
      const r = this.queue!.append({ src, event, properties });
      if (!r.ok) return false;
      if (event === "$exception" && properties.error_class === "other") this.otherClasses++;
      this.sender?.nudge();
      return true;
    } catch {
      return false;
    }
  }

  /** Błąd usługi jako `$exception` (errors.ts: sama klasa, pochodzenie i oczyszczone ramki). Pierścień ostatnich
   *  błędów dostaje go zawsze; kolejka tylko przy otwartym strumieniu błędów. */
  exception(input: ExceptionInput): boolean {
    let props: Record<string, unknown>;
    try { props = buildExceptionProperties(input); } catch { return false; }
    this.errorRing.record(props, this.now(), this.opts.serviceVersion ?? null);
    if (!this.accepting("errors")) return false;
    return this.enqueue("$exception", props, "service");
  }

  /** Wspólny punkt błędów tras: wyłącznie identyfikator trasy, status i klasa błędu. */
  routeError(pathname: string, status: number, error: unknown): void {
    this.exception({ origin: "route", error, handled: status < 500, routePath: pathname, status });
  }

  /** Błąd strony tablicy (`window.onerror`, `unhandledrejection`): klasa, plik z zamkniętej listy, linia i kolumna.
   *  Komunikat i adres pliku nie przychodzą wcale (strona mapuje plik u siebie); tu i tak przechodzą przez listy:
   *  plik spoza plików strony = `other`, klasa przez listę klas usługi, linia i kolumna przez reguły ramek
   *  czyściciela (liczba całkowita w zakresie, inaczej pole wypada). */
  boardError(i: { errorClass: unknown; file: unknown; line: unknown; col: unknown }): boolean {
    const file = typeof i.file === "string" && BOARD_FILES.includes(i.file) ? i.file : "other";
    const frame: Frame = { function: "<fn>", filename: file, lineno: i.line, colno: i.col };
    return this.exception({ origin: "board_page", errorClass: typeof i.errorClass === "string" ? i.errorClass : "other", handled: false, frames: [frame] });
  }

  /** Ścieżka awaryjna (wyjątek albo odrzucona obietnica bez obsługi): synchronicznie, bez sieci; wysyłka po
   *  restarcie. Przy kłopocie z odczytem błędu zostaje sama klasa; nie rzuca. */
  fatal(kind: string, error: unknown): void {
    const origin = kind === "unhandledRejection" ? "service_rejection" : "service_uncaught";
    try {
      if (this.exception({ origin, error, handled: false })) return;
    } catch {}
    try { this.exception({ origin, errorClass: "other", handled: false, synthetic: true }); } catch {}
  }

  /** Podsłuch `DockLogger.log` (tap.ts). Nie rzuca; własne linie telemetrii i wywołania zwrotne są pomijane. */
  tap(name: string, fields?: TapFields): void {
    if (this.inTap) return;
    this.inTap = true;
    try {
      for (const a of mapLogLine(name, fields)) {
        // Błąd idzie do pierścienia także w budowie bez kolejki; reszta tylko przy kolejce.
        if (a.kind === "error") this.exception({ origin: "log", errorClass: a.errorClass, handled: true, synthetic: true, logLine: a.line });
        else if (!this.queue) continue;
        else if (a.kind === "event") this.emit(a.event, a.properties);
        else noteCount(a.counter);
      }
    } catch {
      // Podsłuch jest dodatkiem: błąd w nim nie może dotknąć dziennika.
    } finally {
      this.inTap = false;
    }
  }

  // ── Dzienne zdarzenie ───────────────────────────────────────────────────

  private today(): string { return new Date(this.now()).toISOString().slice(0, 10); }

  private lastHeartbeatDay(): string | null {
    const text = readRegularFile(this.heartbeatFile, 4096);
    if (text === null) return null;
    try {
      const o = JSON.parse(text) as { day?: unknown };
      return typeof o.day === "string" && /^\d{4}-\d{2}-\d{2}$/.test(o.day) ? o.day : null;
    } catch { return null; }
  }

  /** `heartbeat_daily` raz na dobę (UTC): liczniki od poprzedniego, jako przedziały. Liczniki są zerowane także wtedy,
   *  gdy strumień nie przyjmuje wierszy: nic zebranego przy wyłączonym stanie nie wyjdzie później. */
  heartbeat(force = false): boolean {
    if (!this.queue) return false;
    const day = this.today();
    if (!force && this.lastHeartbeatDay() === day) return false;
    const c = takeCounters();
    const s = this.sender?.stats() ?? { errorsSuppressed: 0, eventsDropped: 0, schemaRejected: 0 };
    const delta = (k: "errorsSuppressed" | "eventsDropped" | "schemaRejected") => Math.max(0, s[k] - this.lastStats[k]);
    const props: Record<string, unknown> = {
      sessions_claude: countBucket(c.usage.sessions_claude),
      sessions_codex: countBucket(c.usage.sessions_codex),
      glauka_messages: countBucket(c.usage.glauka_messages),
      judge_runs: countBucket(c.usage.judge_runs),
      judge_failures: countBucket(c.usage.judge_failures),
      swallowed_errors: countBucket(c.swallowedTotal),
      errors_suppressed: countBucket(delta("errorsSuppressed")),
      events_dropped: countBucket(delta("eventsDropped")),
      schema_rejected: countBucket(delta("schemaRejected")),
      error_class_other: countBucket(this.otherClasses),
    };
    const allowed = new Set((EVENTS.get("heartbeat_daily")!.properties.features_on as { values: string[] }).values);
    let features: string[] = [];
    try { features = [...new Set((this.opts.features?.() ?? []).filter((f) => allowed.has(f)))].sort(); } catch { noteSwallowed("telemetry.heartbeat"); }
    props.features_on = features;
    this.lastStats = { errorsSuppressed: s.errorsSuppressed, eventsDropped: s.eventsDropped, schemaRejected: s.schemaRejected };
    this.otherClasses = 0;
    const sent = this.emit("heartbeat_daily", props);
    try {
      mkdirSync(this.opts.files.dir, { recursive: true, mode: 0o700 });
      try { chmodSync(this.opts.files.dir, 0o700); } catch {}
      writeFileAtomic(this.heartbeatFile, JSON.stringify({ day }) + "\n");
    } catch { this.log("tel.heartbeat.write-error"); }
    return sent;
  }

  // ── Trasy ───────────────────────────────────────────────────────────────

  /** Limit zdarzeń z trasy lokalnej: `routeEventsPerMinute` na źródło w oknie 60 s. */
  routeAllowance(source: string): boolean {
    const limit = this.opts.routeEventsPerMinute ?? 60;
    const t = this.now();
    const hits = (this.routeHits.get(source) ?? []).filter((x) => t - x < 60_000);
    if (hits.length >= limit) { this.routeHits.set(source, hits); return false; }
    hits.push(t);
    this.routeHits.set(source, hits);
    return true;
  }

  status(): TelemetryStatus & { active: boolean } {
    return { ...this.control.status(), active: this.active };
  }

  /** Wyłączenie (od każdego): zapis w pliku stanu i zatrzask w pamięci; kolejka oczekujących zdarzeń automatycznych
   *  jest czyszczona przy najbliższym przebiegu nadawcy. */
  switchOff(): void {
    writeOff(this.opts.files);
    this.control.decision();
    void this.sender?.flush();
  }

  resetInstallId(): string | null {
    return this.control.resetInstallId();
  }

  // ── Zgłoszenia ──────────────────────────────────────────────────────────

  private gateOpen(): boolean {
    const d = this.control.decision();
    return d.errors.open || d.usage.open;
  }

  /** Świeża migawka przed składaniem paczki (najwyżej `waitMs`; brak odpowiedzi = migawka pusta, nie stara). */
  async refreshSnapshot(waitMs = 2500): Promise<void> {
    this.lastSnapshot = null;
    if (!this.opts.snapshot) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      this.lastSnapshot = await Promise.race([
        this.opts.snapshot(),
        new Promise<null>((r) => { timer = setTimeout(() => r(null), waitMs); timer.unref?.(); }),
      ]);
    } catch { this.lastSnapshot = null; }
    if (timer) clearTimeout(timer);
  }

  /** Kontekst paczki zgłoszenia: słownik czyściciela z nazwami z magazynów usługi, funkcje, błędy, dziennik. */
  private feedbackContext(input: PreviewInput, gateOpen: boolean): FeedbackContext {
    const version = this.opts.serviceVersion ?? null;
    const arch = process.arch === "arm64" ? "arm64" : process.arch === "x64" ? "x86_64" : null;
    let names: string[] = [];
    try { names = (this.opts.names?.() ?? []).filter((n) => typeof n === "string" && n.trim().length >= 3); } catch {}
    let features: string[] = [];
    try { features = this.opts.features?.() ?? []; } catch {}
    if (!input.app.claude_cli_version) {
      let raw: string | null = null;
      try { raw = this.opts.claudeCliVersion?.() ?? null; } catch {}
      const m = typeof raw === "string" ? /^\d+\.\d+(?:\.\d+)?/.exec(raw) : null;
      if (m && m[0].length <= 24) input.app.claude_cli_version = m[0];
    }
    const base = this.opts.scrub ?? defaultScrubContext();
    return {
      gateOpen, scrub: { ...base, names: [...(base.names ?? []), ...names] }, poison: this.opts.poison,
      serviceVersion: version, arch, channel: this.opts.channel, uptimeMs: this.opts.uptimeMs?.() ?? process.uptime() * 1000,
      features, errors: this.errorRing.list(), log: (this.opts.logRing ?? serviceLogRing).lines(), durationBucket,
      ...(this.lastSnapshot ? { snapshot: snapshotDiagnostics(this.lastSnapshot, gateOpen) } : {}),
    };
  }

  // ── Zgłoszenia agenta (`modularos report`) ───────────────────────────────

  /** Czy agent może teraz wysłać zgłoszenie: `open` = raporty użycia włączone (domyślnie od pierwszego uruchomienia,
   *  od chwili pokazania informacji; ramka aplikacji niesie ten stan); `off` = ktoś je wyłączył; `pending` =
   *  informacji jeszcze nie pokazano albo aplikacja jeszcze nie przysłała stanu; `inactive` = ta budowa nic nie wysyła. */
  agentReportGate(): "open" | AgentReportClosed {
    if (!this.queue || this.stopped) return "inactive";
    return agentReportGateOf(this.control.decision().usage, this.control.appFrame());
  }

  /** Składa zgłoszenie agenta: bramka, limit, tekst przez czyściciel z poszerzonym słownikiem, paczka diagnostyczna.
   *  Nic jeszcze nie wychodzi i nic nie jest zapisywane: to robi `agentReportCommit` po zgodzie aplikacji. */
  agentReportPrepare(i: { kind: string; text: string; entry: string; app: AppVersions }): AgentReportPrepared {
    const gate = this.agentReportGate();
    if (gate !== "open") return { ok: false, error: gate };
    if (!this.control.seal.hasKey) return { ok: false, error: "no-key" };
    const until = this.agentReports.blockedUntil();
    if (until !== null) return { ok: false, error: "limit", retryAt: until };
    const code = newReportCode();
    const input = agentPreviewInput({ kind: i.kind, text: i.text, code, entry: i.entry, app: { ...i.app } });
    if (!input || input.message.trim() === "") return { ok: false, error: "invalid" };
    const built = buildFeedback(input, this.feedbackContext(input, true));
    if (!built.ok) { this.log("tel.agent-report.invalid", { rule: built.rule }); return { ok: false, error: "invalid" }; }
    return { ok: true, ticket: { code, properties: built.properties, message: built.message, masked: built.masked, kind: input.kind, entry: input.entry } };
  }

  /** Wysyłka zgłoszenia agenta, które aplikacja przyjęła: bramka jeszcze raz, pieczęć kluczem aplikacji, zapis
   *  w kolejce, limit i tekst po masce w pliku zgłoszeń agentów, jedna próba nadawcy. */
  async agentReportCommit(t: AgentReportTicket): Promise<AgentReportCommitted> {
    const gate = this.agentReportGate();
    if (gate !== "open") return { ok: false, error: gate };
    const seal = this.control.seal.sign({ event: FEEDBACK_EVENT, id: t.code, props: t.properties });
    if (!seal) return { ok: false, error: "no-key" };
    const r = this.queue!.append({ src: "service", event: FEEDBACK_EVENT, properties: t.properties, seal });
    if (!r.ok) { this.log("tel.agent-report.not-saved", { reason: r.reason }); return { ok: false, error: "not-saved" }; }
    this.acceptedCodes.add(t.code);
    const rec: AgentReportRecord = { code: t.code, at: this.now(), kind: t.kind, entry: t.entry, message: t.message };
    if (!this.agentReports.note(rec)) this.log("tel.agent-report.book-error");
    const sent = await this.trySend(t.code);
    this.log("tel.agent-report.saved", { sent, masked: t.masked });
    return { ok: true, outcome: sent ? "sent" : "queued", code: t.code, masked: t.masked };
  }

  /** Zdarzenie o przebiegu konfiguracji (`agent_op_finished`, `guide_step_marked`): wyłącznie przy otwartym strumieniu
   *  użycia (raporty włączone, informacja pokazana); wartości tylko z zamkniętych list schematu. */
  emitFlow(event: "agent_op_finished" | "guide_step_marked", properties: Record<string, string>): boolean {
    try {
      if (!this.queue || this.stopped || !this.control.decision().usage.open) return false;
    } catch { return false; }
    return this.emit(event, properties);
  }

  /** Podgląd zgłoszenia: właściwości dokładnie takie, jakie wyjdą, i ich skrót. Działa także w budowie, która nie
   *  zbiera (formularz pokazuje wtedy `copy`), ale wtedy podgląd nie jest zapamiętywany i nie da się go wysłać. */
  feedbackPreview(raw: Record<string, unknown>): FeedbackPreviewResult {
    const input = parsePreviewInput(raw);
    if (!input) return { ok: false, error: "bad-request" };
    const gateOpen = this.gateOpen();
    const built = buildFeedback(input, this.feedbackContext(input, gateOpen));
    if (!built.ok) { this.log("tel.feedback.invalid", { rule: built.rule }); return { ok: false, error: "invalid", rule: built.rule }; }
    const digest = this.queue && !this.stopped ? this.previews.put(built.properties) : propsDigest(built.properties);
    this.log("tel.feedback.preview", { active: this.active, open: gateOpen, masked: built.masked, dropped: built.droppedLines });
    return { ok: true, active: this.active, gateOpen, properties: built.properties, digest, message: built.message, masked: built.masked };
  }

  /** Wysyłka zgłoszenia: skrót podglądu złożonego przez usługę i pieczęć aplikacji nad tymi właściwościami. Treść
   *  bierze się wyłącznie z podglądu. Pamięć numerów, limit i zdjęcie podglądu zmieniają się dopiero po trwałym
   *  zapisie wiersza w kolejce; porażka zapisu zostawia wszystko jak było (można spróbować jeszcze raz). */
  async feedbackSubmit(raw: Record<string, unknown>): Promise<FeedbackSubmitResult> {
    const keys = Object.keys(raw);
    if (keys.length !== 2 || !keys.includes("digest") || !keys.includes("seal") || typeof raw.seal !== "string") return { ok: false, error: "bad-request" };
    if (!this.queue || this.stopped) return { ok: false, error: "inactive" };
    const p = this.previews.get(raw.digest);
    if (!p) return { ok: false, error: "preview-unknown" };
    if (typeof p.properties.message !== "string" || p.properties.message.trim() === "") return { ok: false, error: "bad-request" };
    if (this.acceptedCodes.has(p.code) || this.sender?.wasSent(p.code)) return { ok: false, error: "duplicate" };
    if (!this.control.seal.hasKey) return { ok: false, error: "seal-key-missing" };
    if (!this.control.seal.verify({ event: FEEDBACK_EVENT, id: p.code, props: p.properties }, raw.seal)) {
      this.log("tel.feedback.seal-rejected");
      return { ok: false, error: "seal-required" };
    }
    const until = this.quota.blockedUntil();
    if (until !== null) return { ok: false, error: "rate-limited", retryAt: until };
    const r = this.queue.append({ src: "service", event: FEEDBACK_EVENT, properties: p.properties, seal: raw.seal });
    if (!r.ok) { this.log("tel.feedback.not-saved", { reason: r.reason }); return { ok: false, error: "not-saved" }; }
    this.acceptedCodes.add(p.code);
    this.quota.note();
    this.previews.settle(p.code);
    const sent = await this.trySend(p.code);
    this.log("tel.feedback.saved", { sent });
    return { ok: true, outcome: sent ? "sent" : "queued", code: p.code };
  }

  /** Jedna próba nadawcy z limitem czasu; czy numer już wyszedł. */
  private async trySend(code: string): Promise<boolean> {
    if (!this.sender) return false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      // Przebieg nadawcy, który trwał już przed zapisem, mógł nie widzieć nowego wiersza: najwyżej dwa przebiegi.
      const sender = this.sender;
      const twice = (async () => { for (let i = 0; i < 2 && !sender.wasSent(code); i++) await sender.flush(); })();
      await Promise.race([twice, new Promise<void>((r) => { timer = setTimeout(r, this.opts.submitWaitMs ?? 3000); timer.unref?.(); })]);
    } catch {}
    if (timer) clearTimeout(timer);
    return this.sender.wasSent(code);
  }

  /** Numery naprawione w wydaniach (`telemetry/resolved-reports.json` z budowy). */
  resolvedReports(): Record<string, string> { return { ...RESOLVED_REPORTS }; }

  // ── Cykl życia ──────────────────────────────────────────────────────────

  start(): void {
    if (!this.queue || this.stopped) return;
    this.sender?.start();
    if (!this.heartbeatTimer) {
      this.heartbeatTimer = setInterval(() => { this.heartbeat(); }, HOUR);
      this.heartbeatTimer.unref?.();
    }
  }

  async shutdown(): Promise<void> {
    if (this.heartbeatTimer) { clearInterval(this.heartbeatTimer); this.heartbeatTimer = null; }
    try { await this.sender?.shutdown(); } catch {}
    this.stopped = true;
    this.control.close();
  }
}

export interface ServiceTelemetryInput {
  home: string;
  /** Znane nazwy z magazynów usługi (czyściciel tekstu zgłoszenia). */
  names?: () => string[];
  claudeCliVersion?: () => string | null;
  /** Katalog z `MC_DOCK_DIR` (piaskownica) albo null. W piaskownicy nadawca nie powstaje. */
  dockDir: string | null;
  env: Record<string, string | undefined>;
  serviceVersion: string;
  log?: LogFn;
  features?: () => string[];
  /** Konfiguracja budowy; domyślnie `telemetry/config.json` z bundla. */
  config?: TelemetryConfig;
  channel?: Channel;
  snapshot?: () => Promise<RawSnapshot>;
}

/** Telemetria usługi z konfiguracji budowy. Piaskownica (`dockDir`) zawsze zamyka bezpiecznik. */
export function serviceTelemetry(i: ServiceTelemetryInput): TelemetryService {
  const config = i.config ?? buildTelemetryConfig();
  const channel = i.channel ?? SERVICE_CHANNEL;
  const version = /^\d+\.\d+(\.\d+)?(-[a-z]+\.\d+)?$/.test(i.serviceVersion) ? i.serviceVersion : null;
  const arch = process.arch === "arm64" ? "arm64" : process.arch === "x64" ? "x86_64" : null;
  return new TelemetryService({
    files: telemetryFiles({ home: i.home, dockDir: i.dockDir }),
    env: i.env, config, channel, sandbox: i.dockDir !== null, serviceVersion: version, log: i.log, features: i.features, names: i.names,
    claudeCliVersion: i.claudeCliVersion, snapshot: i.snapshot,
    common: () => ({ ...(version ? { service_version: version } : {}), ...(arch ? { arch } : {}), channel }),
  });
}
