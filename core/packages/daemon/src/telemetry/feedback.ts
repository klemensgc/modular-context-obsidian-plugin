/** Zgłoszenie „report a problem”: paczka diagnostyczna, podgląd, numer i odpowiedź o naprawionych numerach.
 *
 *  Podgląd = wysyłka. Usługa składa właściwości zdarzenia `feedback_submitted` raz, w podglądzie, i zwraca je razem
 *  ze skrótem (`propsDigest`). Wysyłka przyjmuje wyłącznie skrót podglądu, który usługa sama złożyła, i pieczęć
 *  aplikacji nad dokładnie tymi właściwościami; nic z ciała wysyłki nie zmienia treści.
 *
 *  Paczka (gdy człowiek zostawi `attach diagnostics`): wersje, stan usługi, wiersze Stanu jako para identyfikator +
 *  poziom, przełączniki funkcji, do 20 ostatnich błędów z lokalnego pierścienia i ostatnie 200 linii dziennika usługi
 *  po filtrze linii (`filterLogTail`: wartość spoza literałów ze źródeł staje się `<hidden>`) i czyścicielu.
 *  Każda linia jest jeszcze sprawdzana walidatorem schematu z osobna; linia, która nie przechodzi, wypada.
 *
 *  Przy zamkniętej bramce (wyłączony przełącznik, informacja niepokazana, pusty token) paczka nie niesie commita,
 *  czas błędów jest co do doby, a powiązania z identyfikatorem instalacji nie ma (`linked_install: false`).
 *  Gdy bramka zamknie się między podglądem a wysyłką, nadawca zdejmuje to samo z kopii do wysłania
 *  (`closedGateView`): może tylko ująć, nigdy dodać.
 *
 *  Tekst człowieka przechodzi wszystkie kroki czyściciela (sekrety, dane osobowe, ścieżki, adresy, nazwy z magazynów
 *  usługi); liczba zamaskowanych miejsc wraca do formularza, który pokazuje tekst po czyszczeniu do akceptacji. */
import resolvedJson from "../../../../../telemetry/resolved-reports.json";
import { EVENTS, SCHEMA, errorClassesFor, narrowPattern } from "./schema";
import { filterLogTail, maskNameStems, normalizeAgentText, scrubString, type FilteredLogLine, type ScrubContext } from "./scrub";
import { validateEvent, type PoisonContext } from "./validate";
import { propsDigest } from "./seal";
import type { SnapshotDiagnostics } from "./snapshot";

export const FEEDBACK_EVENT = "feedback_submitted";
/** Numer zgłoszenia: `MO-` i sześć znaków z alfabetu bez mylących liter. */
export const REPORT_CODE_RE = /^MO-[2-9A-HJ-NP-Z]{6}$/;
export const MESSAGE_MAX = 4000;
export const LOG_TAIL_LINES = 200;
export const ERROR_RING_MAX = 20;
/** Podgląd ważny tyle czasu; starszy trzeba pobrać jeszcze raz. */
export const PREVIEW_TTL_MS = 15 * 60 * 1000;
export const PREVIEW_MAX = 8;
export const REPORTS_PER_HOUR = 5;
export const REPORTS_PER_DAY = 20;
/** Największa paczka diagnostyczna (bajty JSON). */
export const DIAGNOSTICS_MAX_BYTES = 64 * 1024;

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const PLACEHOLDER_ID = "00000000-0000-4000-8000-000000000000";
const FINGERPRINT = /^[0-9a-f]{16}$/;
const VERSION = narrowPattern("version")!;
const SHORT_SHA = narrowPattern("short_sha")!;
const ORIGINS: readonly string[] = SCHEMA.types.exception_value.values ?? [];
const STATUS_IDS: readonly string[] = SCHEMA.types.status_row_set.values ?? [];
const ENTRIES: readonly string[] = (EVENTS.get(FEEDBACK_EVENT)!.properties.entry as { values: string[] }).values;
const KINDS: readonly string[] = (EVENTS.get(FEEDBACK_EVENT)!.properties.kind as { values: string[] }).values;
/** Wejścia zgłoszeń pisanych przez agenta (`modularos report`); tylko trasa agenta je podaje. */
export const AGENT_ENTRIES: readonly string[] = ["guide", "agent"];
const DIAG = (SCHEMA.structs.diagnostics as { fields: Record<string, unknown> }).fields;
const FEATURES: readonly string[] = (DIAG.features as { values: string[] }).values;
const CHANNELS: readonly string[] = ((DIAG.versions as Record<string, { values?: string[] }>).channel.values) ?? [];
/** Pole `update` diagnostyki: klucz → zamknięta lista wartości ze schematu. */
const UPDATE_FIELDS: Readonly<Record<string, readonly string[]>> = Object.freeze(Object.fromEntries(
  Object.entries(DIAG.update as Record<string, { values?: string[] }>).map(([k, v]) => [k, v.values ?? []])));

// ── Pierścienie w pamięci procesu ────────────────────────────────────────────

/** Ostatnie linie dziennika usługi (tekst linii jak w pliku dziennika). Tylko pamięć: nic nie trafia na dysk. */
export class LogRing {
  private buf: string[] = [];
  constructor(readonly max = LOG_TAIL_LINES) {}

  push(line: string): void {
    this.buf.push(line.replace(/\n+$/, ""));
    if (this.buf.length > this.max) this.buf.splice(0, this.buf.length - this.max);
  }

  lines(): string[] { return [...this.buf]; }
}

/** Dziennik usługi do paczki zgłoszenia: wypełnia go opakowanie dziennika w `daemon.ts`. */
export const serviceLogRing = new LogRing();

export interface RingError { fingerprint: string; error_class: string; origin: string; version: string | null; at: number }

/** Ostatnie błędy (odcisk, klasa, pochodzenie, wersja, czas). Działa także przy wyłączonych raportach: to lokalna
 *  pamięć, z której wychodzi coś wyłącznie w zgłoszeniu, po podglądzie i geście człowieka. */
export class ErrorRing {
  private buf: RingError[] = [];
  constructor(readonly max = ERROR_RING_MAX) {}

  /** Z właściwości `$exception` (po budowie w errors.ts albo od aplikacji). Pola spoza wzorców wypadają. */
  record(props: Record<string, unknown>, at: number, version: string | null): void {
    const fp = props.$exception_fingerprint;
    const origin = props.origin;
    if (typeof fp !== "string" || !FINGERPRINT.test(fp) || typeof origin !== "string" || !ORIGINS.includes(origin)) return;
    // Paczka jest zdarzeniem usługi: klasa spoza listy usługi (także klasa z aplikacji) staje się `other`.
    const cls = typeof props.error_class === "string" && errorClassesFor("service").has(props.error_class) ? props.error_class : "other";
    this.buf.push({ fingerprint: fp, error_class: cls, origin, version: version && VERSION.test(version) && version.length <= 24 ? version : null, at });
    if (this.buf.length > this.max) this.buf.splice(0, this.buf.length - this.max);
  }

  list(): RingError[] { return this.buf.map((e) => ({ ...e })); }
}

// ── Wejście podglądu ───────────────────────────────────────────────────────

export interface AppVersions {
  app_version?: string;
  build?: number;
  os_version?: string;
  commit?: string;
  claude_cli_version?: string;
  codex_cli_version?: string;
}

export interface PreviewInput {
  kind: "problem" | "idea" | "setup_note";
  message: string;
  code: string;
  entry: string;
  attach: boolean;
  /** Prośba o powiązanie z identyfikatorem instalacji; liczy się tylko przy otwartej bramce. */
  linked: boolean;
  /** Odcisk błędu, z którego linii otwarto formularz. */
  fingerprint: string | null;
  app: AppVersions;
  status: { id: string; level: "ok" | "warn" | "fail" }[];
  /** Stan aktualizatora z aplikacji: tylko słowa z list schematu (`diagnostics.update`); brak = bez pola. */
  update?: UpdateState;
}

/** Stan aktualizatora: źródło, wynik ostatniego sprawdzenia, klasa błędu (wyłącznie przy `error`). */
export interface UpdateState { source: string; last_check: string; error_class?: string }

const INPUT_KEYS = new Set(["kind", "message", "code", "entry", "attach", "linked", "fingerprint", "app", "status", "update"]);

/** Pole `update` podglądu → stan albo null (klucz spoza listy, wartość spoza listy schematu, klasa bez błędu). */
export function parseUpdateState(u: unknown): UpdateState | null {
  if (!isObj(u) || Object.keys(u).some((k) => !(k in UPDATE_FIELDS))) return null;
  for (const [k, v] of Object.entries(u)) if (typeof v !== "string" || !UPDATE_FIELDS[k].includes(v)) return null;
  if (typeof u.source !== "string" || typeof u.last_check !== "string") return null;
  if ((u.error_class !== undefined) !== (u.last_check === "error")) return null;
  return { source: u.source, last_check: u.last_check, ...(typeof u.error_class === "string" ? { error_class: u.error_class } : {}) };
}
const APP_KEYS = new Set(["app_version", "build", "os_version", "commit", "claude_cli_version", "codex_cli_version"]);
const versionOk = (v: unknown): v is string => typeof v === "string" && v.length <= 24 && VERSION.test(v);

/** Ciało `POST /api/feedback/preview` → wejście albo null. Każde pole spoza listy, zły typ albo wartość spoza
 *  wzorca = null (żądanie odrzucone w całości). */
export function parsePreviewInput(b: Record<string, unknown>): PreviewInput | null {
  if (Object.keys(b).some((k) => !INPUT_KEYS.has(k))) return null;
  // Rodzaj `setup_note` i wejścia agenta podaje wyłącznie trasa agenta (`agentPreviewInput`); formularz ich nie ma.
  if (b.kind !== "problem" && b.kind !== "idea") return null;
  // Pusty tekst jest dozwolony w podglądzie (formularz pyta o stan i paczkę, zanim człowiek coś napisze); wysyłka
  // pustego tekstu jest odrzucana w usłudze.
  if (typeof b.message !== "string" || [...b.message].length > MESSAGE_MAX) return null;
  if (typeof b.code !== "string" || !REPORT_CODE_RE.test(b.code)) return null;
  if (typeof b.entry !== "string" || !ENTRIES.includes(b.entry) || AGENT_ENTRIES.includes(b.entry)) return null;
  if (typeof b.attach !== "boolean" || (b.linked !== undefined && typeof b.linked !== "boolean")) return null;
  if (b.fingerprint !== undefined && b.fingerprint !== null && !(typeof b.fingerprint === "string" && FINGERPRINT.test(b.fingerprint))) return null;
  const app: AppVersions = {};
  if (b.app !== undefined) {
    if (!isObj(b.app) || Object.keys(b.app).some((k) => !APP_KEYS.has(k))) return null;
    const a = b.app;
    for (const k of ["app_version", "os_version", "claude_cli_version", "codex_cli_version"] as const) {
      if (a[k] === undefined) continue;
      if (!versionOk(a[k])) return null;
      app[k] = a[k] as string;
    }
    if (a.build !== undefined) {
      if (typeof a.build !== "number" || !Number.isInteger(a.build) || a.build < 0 || a.build > 999_999) return null;
      app.build = a.build;
    }
    if (a.commit !== undefined) {
      if (typeof a.commit !== "string" || !SHORT_SHA.test(a.commit)) return null;
      app.commit = a.commit;
    }
  }
  const status: PreviewInput["status"] = [];
  if (b.status !== undefined) {
    if (!Array.isArray(b.status) || b.status.length > 40) return null;
    const seen = new Set<string>();
    for (const r of b.status) {
      if (!isObj(r) || Object.keys(r).some((k) => k !== "id" && k !== "level")) return null;
      if (typeof r.id !== "string" || !STATUS_IDS.includes(r.id) || seen.has(r.id)) return null;
      if (r.level !== "ok" && r.level !== "warn" && r.level !== "fail") return null;
      seen.add(r.id);
      status.push({ id: r.id, level: r.level });
    }
  }
  let update: UpdateState | null = null;
  if (b.update !== undefined && !(update = parseUpdateState(b.update))) return null;
  return {
    kind: b.kind, message: b.message, code: b.code, entry: b.entry, attach: b.attach, linked: b.linked === true,
    fingerprint: typeof b.fingerprint === "string" ? b.fingerprint : null, app, status, ...(update ? { update } : {}),
  };
}

/** Wejście zgłoszenia agenta: rodzaj z listy schematu, wejście `guide` albo `agent`, paczka zawsze dołączona, bez
 *  powiązania z instalacją i bez odcisku. Wersje aplikacji zna usługa (zmienna z budowy). */
export function agentPreviewInput(i: { kind: string; text: string; code: string; entry: string; app: AppVersions }): PreviewInput | null {
  const kind = i.kind === "setup-note" ? "setup_note" : i.kind;
  if (!KINDS.includes(kind) || !AGENT_ENTRIES.includes(i.entry) || !ENTRIES.includes(i.entry) || !REPORT_CODE_RE.test(i.code)) return null;
  if (typeof i.text !== "string" || [...i.text].length > MESSAGE_MAX) return null;
  const app: AppVersions = {};
  if (versionOk(i.app.app_version)) app.app_version = i.app.app_version;
  if (typeof i.app.build === "number" && Number.isInteger(i.app.build) && i.app.build >= 0 && i.app.build <= 999_999) app.build = i.app.build;
  return { kind: kind as PreviewInput["kind"], message: i.text, code: i.code, entry: i.entry, attach: true, linked: false, fingerprint: null, app, status: [] };
}

// ── Składanie właściwości ────────────────────────────────────────────────

export interface FeedbackContext {
  /** Czy bramka wysyłki automatycznej jest teraz otwarta (którykolwiek strumień). */
  gateOpen: boolean;
  scrub: ScrubContext;
  poison?: PoisonContext;
  serviceVersion: string | null;
  arch: "arm64" | "x86_64" | null;
  channel: string;
  uptimeMs: number;
  features: string[];
  errors: RingError[];
  log: string[];
  durationBucket: (ms: number) => string;
  /** Migawka stanu (snapshot.ts): już tylko wartości z list schematu. */
  snapshot?: SnapshotDiagnostics;
}

/** Czas co do godziny (bramka otwarta) albo co do doby (zamknięta), w postaci znacznika ze schematu. */
export function coarseTime(ms: number, open: boolean): string {
  const iso = new Date(ms).toISOString();
  return open ? `${iso.slice(0, 13)}:00:00.000Z` : `${iso.slice(0, 10)}T00:00:00.000Z`;
}

/** Ten sam znacznik czasu przycięty do doby (napis spoza wzorca = sam początek ery, nigdy oryginał). */
export function dayOf(ts: unknown): string {
  return typeof ts === "string" && /^\d{4}-\d{2}-\d{2}T/.test(ts) ? `${ts.slice(0, 10)}T00:00:00.000Z` : "1970-01-01T00:00:00.000Z";
}

/** Miejsca zamaskowane przez czyściciel (sekrety, dane osobowe, ścieżki, adresy, nazwy). */
const MASK_TOKEN = /\[redacted:[a-z0-9-]{1,40}\]|\[(?:email|phone|id|account|card)\]|<(?:path|url|user|ip|host|tailnet-host|name)>/g;
export function maskedCount(before: string, after: string): number {
  return Math.max(0, (after.match(MASK_TOKEN)?.length ?? 0) - (before.match(MASK_TOKEN)?.length ?? 0));
}

const lineOk = (line: FilteredLogLine, poison?: PoisonContext) =>
  validateEvent({ event: FEEDBACK_EVENT, distinct_id: PLACEHOLDER_ID, properties: { diagnostics: { log: [line] } } }, { ctx: poison, src: "service" }).ok;

export interface BuiltFeedback {
  properties: Record<string, unknown>;
  /** Tekst po czyszczeniu (to samo co `properties.message`). */
  message: string;
  masked: number;
  /** Linie dziennika, które wypadły w walidacji albo przez limit paczki. */
  droppedLines: number;
}

export type BuildResult = ({ ok: true } & BuiltFeedback) | { ok: false; rule: string };

/** Właściwości `feedback_submitted` z wejścia podglądu. Ostatnie słowo ma walidator schematu całego zdarzenia. */
export function buildFeedback(i: PreviewInput, c: FeedbackContext): BuildResult {
  // Tekst agenta: najpierw postać znormalizowana i odmiany nazw ze słownika, potem wszystkie kroki czyściciela.
  const agentText = AGENT_ENTRIES.includes(i.entry);
  const source = agentText ? maskNameStems(normalizeAgentText(i.message), c.scrub.names) : i.message;
  const message = scrubString(source, { ...c.scrub, maxLength: MESSAGE_MAX });
  const props: Record<string, unknown> = {
    kind: i.kind,
    message,
    has_diagnostics: i.attach,
    feedback_code: i.code,
    entry: i.entry,
    linked_install: i.linked && c.gateOpen,
  };
  if (i.fingerprint) props.linked_fingerprints = [i.fingerprint];
  let droppedLines = 0;
  if (i.attach) {
    const versions: Record<string, unknown> = {};
    if (i.app.app_version) versions.app_version = i.app.app_version;
    if (i.app.build !== undefined) versions.build = i.app.build;
    if (c.serviceVersion && versionOk(c.serviceVersion)) versions.service_version = c.serviceVersion;
    if (c.gateOpen && i.app.commit) versions.commit = i.app.commit;
    if (i.app.claude_cli_version) versions.claude_cli_version = i.app.claude_cli_version;
    if (i.app.codex_cli_version) versions.codex_cli_version = i.app.codex_cli_version;
    if (i.app.os_version) versions.os_version = i.app.os_version;
    if (c.arch) versions.arch = c.arch;
    if (CHANNELS.includes(c.channel)) versions.channel = c.channel;
    const errors = c.errors.slice(-ERROR_RING_MAX).reverse().map((e) => ({
      fingerprint: e.fingerprint, error_class: e.error_class, origin: e.origin, ...(e.version ? { version: e.version } : {}),
      at: coarseTime(e.at, c.gateOpen),
    }));
    const features = [...new Set([...c.features, ...(c.snapshot?.features ?? [])].filter((f) => FEATURES.includes(f)))].sort();
    const filtered = filterLogTail(c.log, c.scrub, undefined, LOG_TAIL_LINES);
    // Przy zamkniętej bramce linie dziennika niosą czas co do doby, jak zdarzenie i błędy (inaczej z linii widać
    // rytm pracy i chwilę zgłoszenia).
    const log = filtered.filter((l) => lineOk(l, c.poison)).map((l) => (c.gateOpen ? l : { ...l, at: dayOf(l.at) }));
    droppedLines = filtered.length - log.length;
    const diagnostics: Record<string, unknown> = {
      versions,
      service: { running: true, uptime: c.durationBucket(c.uptimeMs) },
      status: i.status.map((s) => ({ ...s })),
      features,
      errors,
      ...(i.fingerprint ? { fingerprint: i.fingerprint } : {}),
      ...(c.snapshot ? { agent_changes: c.snapshot.agent_changes, app_state: c.snapshot.app_state, multiplayer: c.snapshot.multiplayer } : {}),
      ...(i.update ? { update: { ...i.update } } : {}),
      log,
    };
    // Limit paczki: najpierw wypadają najstarsze linie dziennika.
    while (log.length && Buffer.byteLength(JSON.stringify(diagnostics)) > DIAGNOSTICS_MAX_BYTES) { log.shift(); droppedLines++; }
    props.diagnostics = diagnostics;
  }
  const v = validateEvent({ event: FEEDBACK_EVENT, distinct_id: PLACEHOLDER_ID, timestamp: new Date(0).toISOString(), properties: props }, { ctx: c.poison, src: "service" });
  if (!v.ok) return { ok: false, rule: v.rule };
  return { ok: true, properties: props, message, masked: maskedCount(i.message, message), droppedLines };
}

/** Kopia do wysłania przy zamkniętej bramce: bez commita, czas błędów i linii dziennika co do doby, bez powiązania
 *  z instalacją.
 *  Tylko ujmuje; wejście nie jest zmieniane. */
export function closedGateView(props: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = { ...props };
  delete out.commit;
  if (out.linked_install === true) out.linked_install = false;
  if (isObj(out.diagnostics)) {
    const d: Record<string, unknown> = { ...out.diagnostics };
    if (isObj(d.versions)) { const v = { ...d.versions }; delete v.commit; d.versions = v; }
    if (Array.isArray(d.errors)) d.errors = d.errors.map((e) => (isObj(e) ? { ...e, at: dayOf(e.at) } : e));
    if (Array.isArray(d.log)) d.log = d.log.map((l) => (isObj(l) ? { ...l, at: dayOf(l.at) } : l));
    if (Array.isArray(d.agent_changes)) d.agent_changes = d.agent_changes.map((e) => (isObj(e) ? { ...e, at: dayOf(e.at) } : e));
    out.diagnostics = d;
  }
  return out;
}

// ── Podglądy czekające na wysyłkę ─────────────────────────────────────────

export interface PendingPreview { properties: Record<string, unknown>; code: string; at: number }

/** Podglądy złożone przez usługę, po skrócie treści. Wysyłka bierze treść stąd, nigdy z ciała żądania. */
export class PreviewBook {
  private book = new Map<string, PendingPreview>();
  constructor(private readonly now: () => number) {}

  put(properties: Record<string, unknown>): string {
    const digest = propsDigest(properties);
    this.prune();
    this.book.delete(digest);
    this.book.set(digest, { properties, code: String(properties.feedback_code), at: this.now() });
    while (this.book.size > PREVIEW_MAX) this.book.delete(this.book.keys().next().value as string);
    return digest;
  }

  get(digest: unknown): PendingPreview | null {
    this.prune();
    return typeof digest === "string" && /^[0-9a-f]{64}$/.test(digest) ? this.book.get(digest) ?? null : null;
  }

  /** Usunięcie po trwałym zapisie zgłoszenia (wszystkie podglądy z tym numerem). */
  settle(code: string): void {
    for (const [k, v] of this.book) if (v.code === code) this.book.delete(k);
  }

  private prune(): void {
    const t = this.now();
    for (const [k, v] of this.book) if (t - v.at > PREVIEW_TTL_MS || v.at > t + 60_000) this.book.delete(k);
  }
}

/** Limit zgłoszeń: 5 na godzinę i 20 na dobę (okna przesuwne). Liczy tylko zgłoszenia zapisane w kolejce. */
export class ReportQuota {
  private hits: number[] = [];
  constructor(private readonly now: () => number) {}

  /** null = wolno; inaczej chwila, od której znów wolno. */
  blockedUntil(): number | null {
    const t = this.now();
    this.hits = this.hits.filter((h) => t - h < 24 * 60 * 60 * 1000);
    const hour = this.hits.filter((h) => t - h < 60 * 60 * 1000);
    if (hour.length >= REPORTS_PER_HOUR) return hour[0] + 60 * 60 * 1000;
    if (this.hits.length >= REPORTS_PER_DAY) return this.hits[0] + 24 * 60 * 60 * 1000;
    return null;
  }

  note(): void { this.hits.push(this.now()); }
}

// ── Naprawione numery ───────────────────────────────────────────────────────

/** `telemetry/resolved-reports.json` (numer → wersja z poprawką), dokładnie `{version: 1, reports}`. Zły kształt
 *  albo wpis spoza wzorca = pusta lista (plik jest publiczny i niezaufany). */
export function parseResolved(raw: unknown): Record<string, string> {
  if (!isObj(raw) || raw.version !== 1 || !isObj(raw.reports) || Object.keys(raw).some((k) => k !== "version" && k !== "reports")) return {};
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(raw.reports)) {
    if (!REPORT_CODE_RE.test(k) || !versionOk(v)) return {};
    out[k] = v;
  }
  return out;
}

export const RESOLVED_REPORTS: Readonly<Record<string, string>> = Object.freeze(parseResolved(resolvedJson));
