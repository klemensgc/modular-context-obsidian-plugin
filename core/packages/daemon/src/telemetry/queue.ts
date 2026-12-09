/** Kolejka telemetrii na dysku. Pliki są niezaufane: dopisać do nich może każdy proces użytkownika.
 *
 *  - `outbox.jsonl` (plik 0600 w katalogu 0700): skrzynka wejściowa. Usługa, instalator, aktualizator, ścieżka
 *    awaryjna i aplikacja przy martwej usłudze dopisują pojedyncze wiersze (`O_APPEND`).
 *  - `outbox.spool.jsonl`: wiersze przejęte przez usługę, przepisywane atomowo (plik tymczasowy + zmiana nazwy).
 *
 *  Odczyt (`load`) przejmuje skrzynkę zmianą nazwy (nowe dopisania trafiają już do nowego pliku), łączy ją ze
 *  zbiorem przejętym wcześniej i sprawdza KAŻDY wiersz od zera: kształt, znane zdarzenie, klasa, nadawca zapisany
 *  w schemacie, wiek, pieczęć aplikacji (klasa K), czyściciel i walidator schematu. Wiersz, który nie przechodzi,
 *  wypada i jest liczony. Tak samo przy przyjęciu (`append`): walidator i czyściciel działają dwa razy.
 *
 *  Wiersz klasy K bez klucza pieczęci w pamięci (aplikacja jeszcze nie przysłała ramki) czeka nietknięty;
 *  z kluczem i złą pieczęcią wypada. Wiersz klasy S (strona produktu) nie ma tu wstępu. */
import { createHash } from "node:crypto";
import { chmodSync, lstatSync, mkdirSync, readdirSync, renameSync, unlinkSync } from "node:fs";
import { homedir, hostname, userInfo } from "node:os";
import { join } from "node:path";
import { EVENTS, type EventDef } from "./schema";
import { scrubFrames, scrubString, type CleanFrame, type ScrubContext } from "./scrub";
import { hostVariants, validateEvent, type PoisonContext } from "./validate";
import type { SealSubject, TelemetrySeal } from "./seal";
import { appendRegularFile, readRegularFile, writeFileAtomic } from "./safe-io";

/** Nadawcy, którzy piszą do kolejki. Wiersz zdarzenia, którego schemat nie wymienia nadawcy, wypada. */
export const QUEUE_SOURCES = ["service", "app", "installer", "updater"] as const;
export type QueueSource = typeof QUEUE_SOURCES[number];

/** Wiersz kolejki. `distinct_id` nie leży w pliku: nadaje go nadawca w chwili wysyłki. */
export interface QueueRow {
  v: 1;
  src: QueueSource;
  event: string;
  timestamp: string;
  properties: Record<string, unknown>;
  /** Pieczęć aplikacji, tylko klasa K. */
  seal?: string;
}

/** Pole właściwości, które jest identyfikatorem wiersza klasy K w pieczęci (i w pamięci powtórzeń). */
export const K_ID_FIELD: Readonly<Record<string, string>> = { feedback_submitted: "feedback_code", "survey sent": "$survey_submission_id" };

export interface QueueLimits {
  maxRows: number;
  maxBytes: number;
  /** Wiek wiersza klasy A. */
  maxAgeMs: number;
  /** Wiek wiersza klasy K (zgłoszenia mają dłuższy termin i pierwszeństwo). */
  maxAgeKMs: number;
  maxLineBytes: number;
  /** Tolerancja zegara dla znaczników z przyszłości. */
  futureMs: number;
  /** Największy plik kolejki, jaki usługa w ogóle wczytuje (skrzynka albo zbiór); większy wypada nieczytany. */
  maxFileBytes: number;
}

const DAY = 24 * 60 * 60 * 1000;
export const DEFAULT_QUEUE_LIMITS: QueueLimits = {
  maxRows: 2000, maxBytes: 2 * 1024 * 1024, maxAgeMs: 7 * DAY, maxAgeKMs: 30 * DAY, maxLineBytes: 128 * 1024, futureMs: DAY,
  maxFileBytes: 8 * 1024 * 1024,
};

/** Powody odrzucenia wiersza (liczone osobno; suma trafia do `schema_rejected`). */
export const ROW_REJECTS = [
  "parse", "too-long", "shape", "event", "class", "sender", "timestamp", "future",
  "seal-missing", "seal-unexpected", "seal-invalid", "schema",
] as const;
export type RowReject = typeof ROW_REJECTS[number];

export type RowCheck =
  | { ok: true; row: QueueRow; clean: QueueRow; def: EventDef; cls: "A" | "K"; at: number }
  | { ok: false; reason: RowReject; rule?: string }
  | { ok: "expired" }
  | { ok: "seal-wait" };

export interface CheckContext {
  seal: TelemetrySeal;
  now: number;
  limits: QueueLimits;
  scrub: ScrubContext;
  poison?: PoisonContext;
}

const ROW_KEYS = new Set(["v", "src", "event", "timestamp", "properties", "seal"]);
const TIMESTAMP = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z$/;
/** `distinct_id` do walidacji wiersza (prawdziwy nadaje nadawca). */
const PLACEHOLDER_ID = "00000000-0000-4000-8000-000000000000";
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

/** Czyściciel właściwości: tekst użytkownika przez kroki maskowania, ramki stosu przez reguły ramek.
 *  Pozostałe napisy mają typy wąskie i rozstrzyga o nich walidator. */
export function scrubProperties(def: EventDef, props: Record<string, unknown>, ctx: ScrubContext): Record<string, unknown> {
  const out: Record<string, unknown> = { ...props };
  for (const [k, v] of Object.entries(out)) {
    if (def.properties[k]?.type === "user_text" && typeof v === "string") out[k] = scrubString(v, { ...ctx, maxLength: 4000 });
  }
  const list = out.$exception_list;
  if (Array.isArray(list)) {
    out.$exception_list = list.map((item) => {
      if (!isObj(item) || !isObj(item.stacktrace) || !Array.isArray(item.stacktrace.frames)) return item;
      const frames = item.stacktrace.frames as Record<string, unknown>[];
      const lang = (frames.find((f) => isObj(f))?.lang ?? "javascript") as CleanFrame["lang"];
      const clean = scrubFrames(frames, ["javascript", "swift", "shell"].includes(lang) ? lang : "javascript");
      return { ...item, stacktrace: { ...item.stacktrace, frames: clean } };
    });
  }
  return out;
}

/** Sprawdzenie jednego wiersza od zera. Dla klasy K pieczęć jest sprawdzana na właściwościach z pliku,
 *  przed czyszczeniem; czyszczenie zmienia tylko kopię do wysłania. */
export function checkRow(raw: unknown, c: CheckContext): RowCheck {
  if (!isObj(raw)) return { ok: false, reason: "shape" };
  for (const k of Object.keys(raw)) if (!ROW_KEYS.has(k)) return { ok: false, reason: "shape" };
  if (raw.v !== 1 || typeof raw.src !== "string" || !(QUEUE_SOURCES as readonly string[]).includes(raw.src)) return { ok: false, reason: "shape" };
  if (typeof raw.event !== "string" || !isObj(raw.properties)) return { ok: false, reason: "shape" };
  if (raw.seal !== undefined && typeof raw.seal !== "string") return { ok: false, reason: "shape" };
  const def = EVENTS.get(raw.event);
  if (!def || def.deprecated) return { ok: false, reason: "event" };
  if (def.class !== "A" && def.class !== "K") return { ok: false, reason: "class" };
  if (!def.senders.includes(raw.src)) return { ok: false, reason: "sender" };
  const at = typeof raw.timestamp === "string" && TIMESTAMP.test(raw.timestamp) ? Date.parse(raw.timestamp) : NaN;
  if (!Number.isFinite(at)) return { ok: false, reason: "timestamp" };
  if (at > c.now + c.limits.futureMs) return { ok: false, reason: "future" };
  if (c.now - at > (def.class === "K" ? c.limits.maxAgeKMs : c.limits.maxAgeMs)) return { ok: "expired" };
  const row: QueueRow = { v: 1, src: raw.src as QueueSource, event: raw.event, timestamp: raw.timestamp as string, properties: raw.properties };
  if (def.class === "K") {
    if (typeof raw.seal !== "string" || raw.seal === "") return { ok: false, reason: "seal-missing" };
    const subject = sealSubject(row);
    if (!subject) return { ok: false, reason: "seal-invalid" };
    if (!c.seal.hasKey) return { ok: "seal-wait" };
    if (!c.seal.verify(subject, raw.seal)) return { ok: false, reason: "seal-invalid" };
    row.seal = raw.seal;
  } else if (raw.seal !== undefined) {
    return { ok: false, reason: "seal-unexpected" };
  }
  const clean: QueueRow = { v: 1, src: row.src, event: row.event, timestamp: row.timestamp, properties: scrubProperties(def, row.properties, c.scrub) };
  const res = validateEvent({ event: clean.event, distinct_id: PLACEHOLDER_ID, timestamp: clean.timestamp, properties: clean.properties }, { ctx: c.poison, src: clean.src });
  if (!res.ok) return { ok: false, reason: "schema", rule: res.rule };
  return { ok: true, row, clean, def, cls: def.class, at };
}

/** Przedmiot pieczęci wiersza klasy K albo null (brak identyfikatora). */
export function sealSubject(row: Pick<QueueRow, "event" | "properties">): SealSubject | null {
  const field = K_ID_FIELD[row.event];
  const id = field ? row.properties[field] : undefined;
  return typeof id === "string" && id !== "" ? { event: row.event, id, props: row.properties } : null;
}

export interface QueueItem {
  /** Skrót wiersza (deduplikacja i usuwanie po wysyłce). */
  key: string;
  line: string;
  bytes: number;
  cls: "A" | "K";
  def: EventDef;
  /** Wiersz z pliku (z pieczęcią). */
  row: QueueRow;
  /** Kopia po czyszczeniu, bez pieczęci: to i tylko to może wyjść. */
  clean: QueueRow;
  at: number;
}

export interface QueueStats {
  /** Wiersze odrzucone przez sprawdzenie (suma do `schema_rejected`). */
  rejected: number;
  rejectedBy: Partial<Record<RowReject, number>>;
  /** Wiersze usunięte przez limity kolejki i wiek. */
  dropped: number;
  /** Wiersze klasy K czekające na klucz pieczęci. */
  sealWaiting: number;
}

export interface TelemetryQueueOptions {
  dir: string;
  seal: TelemetrySeal;
  now?: () => number;
  limits?: Partial<QueueLimits>;
  scrub?: ScrubContext;
  poison?: PoisonContext;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export function defaultScrubContext(): ScrubContext {
  let user = "";
  try { user = userInfo().username; } catch {}
  let host = "";
  try { host = hostname(); } catch {}
  return { home: homedir(), userNames: user ? [user] : [], hostNames: hostVariants(host) };
}

const sha = (s: string) => createHash("sha256").update(s).digest("hex");

export class TelemetryQueue {
  readonly outbox: string;
  readonly spool: string;
  private readonly limits: QueueLimits;
  private readonly now: () => number;
  private readonly scrub: ScrubContext;
  private readonly log: NonNullable<TelemetryQueueOptions["log"]>;
  /** Wiersze zachowane w zbiorze (gotowe i czekające na klucz), w kolejności przyjęcia. */
  private kept: { key: string; line: string }[] = [];
  private ready: QueueItem[] = [];
  private claimSeq = 0;
  private readonly counters: QueueStats = { rejected: 0, rejectedBy: {}, dropped: 0, sealWaiting: 0 };

  constructor(private readonly opts: TelemetryQueueOptions) {
    this.outbox = join(opts.dir, "outbox.jsonl");
    this.spool = join(opts.dir, "outbox.spool.jsonl");
    this.limits = { ...DEFAULT_QUEUE_LIMITS, ...opts.limits };
    this.now = opts.now ?? Date.now;
    this.scrub = opts.scrub ?? defaultScrubContext();
    this.log = opts.log ?? (() => undefined);
  }

  private ctx(): CheckContext {
    return { seal: this.opts.seal, now: this.now(), limits: this.limits, scrub: this.scrub, poison: this.opts.poison };
  }

  private ensureDir(): void {
    mkdirSync(this.opts.dir, { recursive: true, mode: 0o700 });
    try { chmodSync(this.opts.dir, 0o700); } catch {}
  }

  private reject(reason: RowReject): void {
    this.counters.rejected++;
    this.counters.rejectedBy[reason] = (this.counters.rejectedBy[reason] ?? 0) + 1;
  }

  /** Przyjęcie wiersza (pierwsze sprawdzenie). Klasa A jest zapisywana po czyszczeniu; klasa K bez zmian,
   *  bo pieczęć obejmuje właściwości w tej postaci, w jakiej aplikacja pokazała je w podglądzie. */
  append(input: { src: QueueSource; event: string; properties: Record<string, unknown>; timestamp?: string; seal?: string }): { ok: true } | { ok: false; reason: RowReject | "expired" | "io" } {
    const raw: Record<string, unknown> = { v: 1, src: input.src, event: input.event, timestamp: input.timestamp ?? new Date(this.now()).toISOString(), properties: input.properties };
    if (input.seal !== undefined) raw.seal = input.seal;
    const r = checkRow(raw, this.ctx());
    if (r.ok === false) { this.reject(r.reason); this.log("tel.queue.rejected", { reason: r.reason }); return { ok: false, reason: r.reason }; }
    if (r.ok === "expired") return { ok: false, reason: "expired" };
    const stored = r.ok === true && r.cls === "A" ? { ...r.clean } : raw;
    const line = JSON.stringify(stored);
    if (Buffer.byteLength(line) > this.limits.maxLineBytes) { this.reject("too-long"); return { ok: false, reason: "too-long" }; }
    try {
      this.ensureDir();
      // Dowiązanie, katalog albo potok podstawiony pod nazwą skrzynki: nic nie zapisane, bez czekania.
      appendRegularFile(this.outbox, line + "\n");
    } catch {
      this.log("tel.queue.write-error");
      return { ok: false, reason: "io" };
    }
    return { ok: true };
  }

  /** Przejęcie skrzynki: zmiana nazwy na plik `.claim`, który czyta już tylko usługa. */
  private claim(): string[] {
    try {
      if (lstatSync(this.outbox).size > 0) renameSync(this.outbox, join(this.opts.dir, `outbox.${process.pid}.${this.now()}.${this.claimSeq++}.claim`));
    } catch {}
    let names: string[] = [];
    try { names = readdirSync(this.opts.dir).filter((n) => /^outbox\.[\w.]+\.claim$/.test(n)).sort(); } catch {}
    return names.map((n) => join(this.opts.dir, n));
  }

  /** Tylko zwykły plik: dowiązanie, katalog albo potok podstawiony pod nazwą jest pomijany bez czekania.
   *  Plik większy niż `maxFileBytes` nie jest wczytywany wcale (rozmiar z deskryptora, przed odczytem):
   *  wypada w całości i liczy się jako jeden odrzucony zbiór. */
  private readLines(path: string): string[] {
    const text = readRegularFile(path, this.limits.maxFileBytes);
    if (text === null) {
      try {
        if (lstatSync(path).isFile()) { this.counters.dropped++; this.log("tel.queue.oversize"); }
      } catch {}
      return [];
    }
    return text.split("\n");
  }

  /** Odczyt kolejki: przejęcie skrzynki, sprawdzenie każdego wiersza, limity, zapis zbioru. Zwraca wiersze
   *  gotowe do wysyłki (najpierw klasa K, potem od najstarszych). */
  load(): QueueItem[] {
    this.ensureDir();
    const claims = this.claim();
    const ctx = this.ctx();
    const seen = new Set<string>();
    const kept: { key: string; line: string; item: QueueItem | null }[] = [];
    let waiting = 0;
    for (const path of [this.spool, ...claims]) {
      for (const line of this.readLines(path)) {
        if (line.trim() === "") continue;
        if (Buffer.byteLength(line) > this.limits.maxLineBytes) { this.reject("too-long"); continue; }
        const key = sha(line);
        if (seen.has(key)) continue;
        seen.add(key);
        let parsed: unknown;
        try { parsed = JSON.parse(line); } catch { this.reject("parse"); continue; }
        const r = checkRow(parsed, ctx);
        if (r.ok === false) { this.reject(r.reason); continue; }
        if (r.ok === "expired") { this.counters.dropped++; continue; }
        if (r.ok === "seal-wait") { waiting++; kept.push({ key, line, item: null }); continue; }
        kept.push({ key, line, item: { key, line, bytes: Buffer.byteLength(line) + 1, cls: r.cls, def: r.def, row: r.row, clean: r.clean, at: r.at } });
      }
    }
    // Limity: najpierw wypadają najstarsze wiersze klasy A, zgłoszenia na końcu.
    let rows = kept.length;
    let bytes = kept.reduce((s, k) => s + Buffer.byteLength(k.line) + 1, 0);
    if (rows > this.limits.maxRows || bytes > this.limits.maxBytes) {
      const order = kept.map((k, i) => ({ i, k: k.item?.cls === "A" ? 0 : 1, at: k.item?.at ?? 0 }))
        .sort((a, b) => a.k - b.k || a.at - b.at || a.i - b.i);
      const drop = new Set<number>();
      for (const o of order) {
        if (rows <= this.limits.maxRows && bytes <= this.limits.maxBytes) break;
        drop.add(o.i);
        rows--;
        bytes -= Buffer.byteLength(kept[o.i].line) + 1;
        this.counters.dropped++;
      }
      for (let i = kept.length - 1; i >= 0; i--) if (drop.has(i)) kept.splice(i, 1);
    }
    this.kept = kept.map(({ key, line }) => ({ key, line }));
    this.counters.sealWaiting = kept.filter((k) => !k.item).length;
    this.ready = kept.map((k) => k.item).filter((x): x is QueueItem => x !== null)
      .sort((a, b) => (a.cls === b.cls ? a.at - b.at : a.cls === "K" ? -1 : 1));
    this.persist();
    for (const c of claims) { try { unlinkSync(c); } catch {} }
    if (waiting) this.log("tel.queue.seal-wait", { rows: waiting });
    return [...this.ready];
  }

  /** Usunięcie wierszy po wysyłce albo odrzuceniu (po skrócie). */
  remove(keys: Iterable<string>): void {
    const drop = new Set(keys);
    if (!drop.size) return;
    this.kept = this.kept.filter((k) => !drop.has(k.key));
    this.ready = this.ready.filter((k) => !drop.has(k.key));
    this.persist();
  }

  private persist(): void {
    this.ensureDir();
    writeFileAtomic(this.spool, this.kept.map((k) => k.line + "\n").join(""));
  }

  /** Liczniki od początku życia procesu (do dziennego zdarzenia). */
  stats(): QueueStats {
    return { ...this.counters, rejectedBy: { ...this.counters.rejectedBy } };
  }

  /** Liczba wierszy w zbiorze po ostatnim odczycie. */
  get size(): number { return this.kept.length; }
}
