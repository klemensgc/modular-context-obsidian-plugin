/** Dziennik pracy Glauki (WP-GLAUKA-ROZMOWA §2): lokalne pliki tekstowe per dzień roboczy, maskowane przed zapisem.
 *
 *  Katalog `<journal>/` (0700): `README.md` (raz), `RRRR-MM-DD.jsonl` (źródło prawdy, jedna linia = `JournalEntry`),
 *  `RRRR-MM-DD.md` (wersja do czytania, dopisywana razem z jsonl) i `coverage.json` (przedziały pracy zapisu per dzień
 *  roboczy, §2.4). Pliki 0600. Bez gita, bez sieci.
 *
 *  Dzień roboczy w strefie czasowej Maca: od 05:00 do 05:00 następnego dnia (`DAY_CUTOFF_HOUR`). Wpis z 01:33 17.11
 *  trafia do pliku 16.11 — „dzisiaj” po północy to wciąż ten sam dzień pracy.
 *
 *  `Journal` = zapis (kolejka w RAM ≤ 500, flush co 2 s i w `shutdown()`), odczyt dnia i agenta, pokrycie, retencja
 *  30 dni i 100 MB, wyłącznik (`enabled()` czytany przy każdym wpisie). `JournalRecorder` = bufor promptów i tur:
 *  prompt Claude czeka do końca tury (filtr człowieka z ogona transkryptu, §2.3), tura czeka ≤ 90 s na werdykt sędziego.
 *  Błąd zapisu = log klasy `journal.write-failed`, demon działa dalej. Logi wyłącznie klasami, bez treści. */
import { appendFile, chmod, mkdir, readdir, readFile, rename, stat, unlink, writeFile } from "node:fs/promises";
import { isAbsolute, join, relative } from "node:path";
import { maskText } from "./journal-mask";
import { findOp, OPS } from "../agent-ops/ops";
import { personRowPath } from "../agent-ops/render";

export const DAY_CUTOFF_HOUR = 5;
export const JOURNAL_RETENTION_DAYS = 30;
export const JOURNAL_MAX_BYTES = 100 * 1024 * 1024;
export const JOURNAL_QUEUE_MAX = 500;
export const JOURNAL_FLUSH_MS = 2_000;
/** Tura czeka na werdykt sędziego najwyżej tyle (albo do następnego promptu tej sesji). */
export const TURN_VERDICT_WAIT_MS = 90_000;
/** `by` promptu: wysyłka `InputService` do tej sesji najwyżej tyle przed promptem. */
export const PROMPT_BY_WINDOW_MS = 5_000;
const COVERAGE_MAX_PER_DAY = 50;
const COVERAGE_SAVE_MS = 30_000;
const PROMPT_MAX = 4000;
const TEXT_MAX = 600;

export type JournalKind = "prompt" | "turn" | "question" | "answer" | "workflow" | "glauka";
export type JournalBy = "owner" | "glauka" | "widget" | "module" | "superagent" | "other";
export interface JournalCommit { hash: string; subject: string }
export interface JournalLink { kind: "pr" | "artifact" | "url"; title: string; url: string }
export interface JournalEntry {
  v: 1; id: string; at: number; kind: JournalKind;
  sid: string | null; agent: string; project: string | null;
  by?: JournalBy;
  text: string;
  files?: string[];
  commits?: JournalCommit[];
  links?: JournalLink[];
  options?: string[];
  durMs?: number; outcome?: string; src?: "live" | "backfill";
}
/** Wejście `add()`: bez `v`/`id` (nadaje dziennik); `cwd` tylko do względnych ścieżek plików, nie trafia do wpisu. */
export type JournalInput = Omit<JournalEntry, "v" | "id"> & { cwd?: string | null };
export interface CoverageInterval { from: number; to: number }
export type JournalLog = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

// ── czas: dzień roboczy w strefie Maca (albo jawnej `timeZone` — testy) ──────────────────────────────

const fmtCache = new Map<string, Intl.DateTimeFormat>();
function fmt(tz: string | undefined): Intl.DateTimeFormat {
  const key = tz ?? "";
  let f = fmtCache.get(key);
  if (!f) {
    f = new Intl.DateTimeFormat("en-CA", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", weekday: "short" });
    fmtCache.set(key, f);
  }
  return f;
}
const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
export interface LocalParts { y: number; m: number; d: number; hh: number; mm: number; wd: number }
export function localParts(at: number, tz?: string): LocalParts {
  const p: Record<string, string> = {};
  for (const x of fmt(tz).formatToParts(new Date(at))) p[x.type] = x.value;
  return { y: Number(p.year), m: Number(p.month), d: Number(p.day), hh: Number(p.hour) % 24, mm: Number(p.minute), wd: WEEKDAYS.indexOf(p.weekday) };
}
const pad = (n: number) => String(n).padStart(2, "0");
const dayKey = (y: number, m: number, d: number) => { const t = new Date(Date.UTC(y, m - 1, d)); return `${t.getUTCFullYear()}-${pad(t.getUTCMonth() + 1)}-${pad(t.getUTCDate())}`; };
export const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
/** Dzień roboczy chwili `at`: przed 05:00 = poprzedni dzień kalendarzowy. */
export function workDay(at: number, tz?: string): string {
  const p = localParts(at, tz);
  return p.hh < DAY_CUTOFF_HOUR ? dayKey(p.y, p.m, p.d - 1) : dayKey(p.y, p.m, p.d);
}
export function shiftDay(day: string, n: number): string {
  const [y, m, d] = day.split("-").map(Number);
  return dayKey(y, m, d + n);
}
/** Dzień tygodnia dnia roboczego (0 = niedziela). */
export function weekdayOf(day: string): number {
  const [y, m, d] = day.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay();
}
/** Chwila 05:00 lokalnie w dniu `day` (dwa przybliżenia przesunięcia strefy — poprawne także w dniu zmiany czasu). */
export function dayStartMs(day: string, tz?: string): number {
  const [y, m, d] = day.split("-").map(Number);
  const want = Date.UTC(y, m - 1, d, DAY_CUTOFF_HOUR, 0);
  let t = want;
  for (let i = 0; i < 2; i++) {
    const p = localParts(t, tz);
    const asUtc = Date.UTC(p.y, p.m - 1, p.d, p.hh, p.mm);
    t = t - (asUtc - want);
  }
  return t;
}
export function dayEndMs(day: string, tz?: string): number { return dayStartMs(shiftDay(day, 1), tz); }
export function hhmm(at: number, tz?: string): string { const p = localParts(at, tz); return `${pad(p.hh)}:${pad(p.mm)}`; }

// ── normalizacja wpisu ───────────────────────────────────────────────────────────────────────────

function oneLine(s: string): string {
  // eslint-disable-next-line no-control-regex
  return s.replace(/[\u0000-\u0008\u000b-\u001f\u007f]+/g, " ");
}
export function clip(s: string, max: number): string {
  const t = s.trim();
  return t.length > max ? t.slice(0, max - 1).trimEnd() + "…" : t;
}
function maskedClip(s: unknown, max: number): string { return clip(oneLine(maskText(typeof s === "string" ? s : "")), max); }

/** Ścieżka pliku względna do cwd; poza cwd albo nieabsolutna z `..` = pomijana (dziennik nie niesie cudzych ścieżek). */
export function relFile(file: string, cwd: string | null | undefined): string | null {
  if (typeof file !== "string" || !file || file.length > 1024) return null;
  if (!isAbsolute(file)) return file.split("/").includes("..") ? null : file;
  if (!cwd || !isAbsolute(cwd)) return null;
  const r = relative(cwd, file);
  return !r || r.startsWith("..") || isAbsolute(r) ? null : r;
}

/** Tekst wstrzyknięty przez Claude Code albo wyjście komendy, nie prompt człowieka: `<bash-input>`, `<bash-stdout>`,
 *  `<local-command-stdout>`, `<command-name>`, `<task-notification>`, `<system-reminder>`, „[Request interrupted by user]”,
 *  „Caveat: The messages below…”. Takie rekordy nie mają `origin` ani `promptSource`, więc sam brak pól ich nie odróżnia. */
export function isInjectedPromptText(text: string): boolean {
  const t = text.trimStart();
  return /^<(?:bash-|local-command-|command-|task-notification|system-reminder|user-memory-input|tool_use_error|persisted-output)/i.test(t)
    || /^\[Request interrupted/i.test(t) || /^Caveat: The messages below/i.test(t);
}

let idSeq = 0;
function newId(at: number): string {
  idSeq = (idSeq + 1) % 0xfffff;
  return "j_" + (at.toString(16).slice(-7) + idSeq.toString(16).padStart(5, "0")).padStart(12, "0").slice(-12);
}

export function normalizeEntry(input: JournalInput, src: "live" | "backfill" = "live"): JournalEntry | null {
  if (!input || typeof input.at !== "number" || !Number.isFinite(input.at)) return null;
  const e: JournalEntry = {
    v: 1, id: newId(input.at), at: Math.round(input.at), kind: input.kind,
    sid: typeof input.sid === "string" && input.sid ? input.sid.slice(0, 128) : null,
    agent: maskedClip(input.agent || "agent", 80) || "agent",
    project: typeof input.project === "string" && input.project ? maskedClip(input.project, 80) : null,
    text: maskedClip(input.text ?? "", input.kind === "prompt" ? PROMPT_MAX : TEXT_MAX),
  };
  if (input.by) e.by = input.by;
  const files = (input.files ?? []).map((f) => relFile(f, input.cwd)).filter((f): f is string => !!f);
  if (files.length) e.files = [...new Set(files.map((f) => maskedClip(f, 200)))].slice(0, 20);
  const commits = (input.commits ?? []).filter((c) => c && /^[0-9a-f]{7,40}$/i.test(c.hash)).slice(0, 10)
    .map((c) => ({ hash: c.hash.slice(0, 7), subject: maskedClip(c.subject, 100) }));
  if (commits.length) e.commits = commits;
  const links = (input.links ?? []).filter((l) => l && ["pr", "artifact", "url"].includes(l.kind) && typeof l.url === "string").slice(0, 10)
    .map((l) => ({ kind: l.kind, title: maskedClip(l.title || l.url, 120), url: maskedClip(l.url, 400) }));
  if (links.length) e.links = links;
  const options = (input.options ?? []).filter((o) => typeof o === "string" && o.trim()).slice(0, 6).map((o) => maskedClip(o, 80));
  if (options.length) e.options = options;
  if (typeof input.durMs === "number" && Number.isFinite(input.durMs) && input.durMs >= 0) e.durMs = Math.round(input.durMs);
  if (typeof input.outcome === "string" && input.outcome) e.outcome = maskedClip(input.outcome, 40);
  e.src = input.src ?? src;
  return e;
}

/** Czas trwania słowami do `.md` i skrótu dnia: „26 min”, „<1 min”, „1 h 05 min”. */
export function durWords(ms: number | undefined): string {
  if (typeof ms !== "number" || !Number.isFinite(ms)) return "";
  const min = Math.round(ms / 60_000);
  if (min < 1) return "<1 min";
  if (min < 60) return `${min} min`;
  return `${Math.floor(min / 60)} h ${pad(min % 60)} min`;
}

/** Wpis w `.md` (wzór §2.2). */
export function entryMarkdown(e: JournalEntry, tz?: string): string {
  const head = [hhmm(e.at, tz), e.agent];
  if (e.kind === "turn") head.push(`turn${e.durMs !== undefined ? " " + durWords(e.durMs) : ""}`);
  else head.push(e.kind);
  if (e.outcome) head.push(e.outcome);
  if (e.by && (e.kind === "prompt" || e.kind === "answer" || e.kind === "glauka")) head.push(`by ${e.by}`);
  const lines = [`## ${head.join(" · ")}`];
  if (e.text) lines.push(e.text.replace(/\n{3,}/g, "\n\n"));
  if (e.options?.length) lines.push(`Options: ${e.options.join(" / ")}`);
  const tail: string[] = [];
  if (e.files?.length) tail.push(`Changed: ${e.files.join(", ")}`);
  if (e.commits?.length) tail.push(`Commits: ${e.commits.map((c) => `${c.hash} ${c.subject}`).join("; ")}`);
  for (const l of e.links ?? []) tail.push(l.kind === "pr" ? `PR: ${l.title}` : l.kind === "artifact" ? `Artifact: ${l.title}` : `Link: ${l.title}`);
  if (tail.length) lines.push(tail.join(" · "));
  return lines.join("\n") + "\n\n";
}

const README = `# Work journal

modularOS keeps a short log of your work with coding agents here: the prompts you typed, one sentence per finished turn,
what came out (files, commits, pull requests, artifacts), questions the agents asked and workflow results.
Glauka reads it to answer "what did we do today?".

- Local text files only. Nothing in this folder leaves your Mac and nothing is synced.
- Secrets that look like keys or passwords are masked before anything is written.
- One file per work day (05:00 to 05:00): \`YYYY-MM-DD.jsonl\` (data) and \`YYYY-MM-DD.md\` (readable).
- Days older than 30 days are deleted automatically.
- Turn it off in ${personRowPath(OPS, findOp("voice.journal")!)}. Existing files stay until you delete them.
`;

// ── Journal ──────────────────────────────────────────────────────────────────────────────────────

export interface JournalOptions {
  dir: string;
  now?: () => number;
  /** Strefa czasowa dnia roboczego; brak = strefa procesu (Maca). Testy: "Europe/Warsaw". */
  timeZone?: string;
  /** Wyłącznik `glauka.journal` (czytany przy każdym wpisie i ticku). Brak = zawsze włączony. */
  enabled?: () => boolean;
  log?: JournalLog;
  retentionDays?: number;
  maxBytes?: number;
  flushMs?: number;
  /** false = bez zegara flush (testy wołają `flush()`). */
  timer?: boolean;
}

export class Journal {
  readonly dir: string;
  readonly timeZone: string | undefined;
  private readonly now: () => number;
  private readonly enabledFn: () => boolean;
  private readonly log: JournalLog;
  private readonly retentionDays: number;
  private readonly maxBytes: number;
  private readonly flushMs: number;
  private readonly useTimer: boolean;
  private queue: JournalEntry[] = [];
  private coverage: Record<string, CoverageInterval[]> = {};
  /** Początek bieżącego przedziału pokrycia (null = dziennik wyłączony albo przed `init()`). */
  private runFrom: number | null = null;
  private lastCoverageSave = 0;
  private lastDay: string | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private writing: Promise<void> = Promise.resolve();
  private ready = false;
  private closed = false;
  private listeners = new Set<(e: JournalEntry) => void>();
  private tickHooks = new Set<(now: number) => void>();
  private pendingFn: (() => JournalInput[]) | null = null;
  private dirty = false;

  constructor(opts: JournalOptions) {
    this.dir = opts.dir;
    this.now = opts.now ?? Date.now;
    this.timeZone = opts.timeZone;
    this.enabledFn = opts.enabled ?? (() => true);
    this.log = opts.log ?? (() => undefined);
    this.retentionDays = opts.retentionDays ?? JOURNAL_RETENTION_DAYS;
    this.maxBytes = opts.maxBytes ?? JOURNAL_MAX_BYTES;
    this.flushMs = opts.flushMs ?? JOURNAL_FLUSH_MS;
    this.useTimer = opts.timer !== false;
  }

  enabled(): boolean { try { return this.enabledFn() !== false; } catch { return true; } }
  get state(): "on" | "off" { return this.enabled() ? "on" : "off"; }
  workDay(at: number = this.now()): string { return workDay(at, this.timeZone); }

  /** Katalog, README, pokrycie z dysku, retencja; początek przedziału pokrycia. Błąd = dziennik działa w RAM. */
  async init(): Promise<void> {
    try {
      await mkdir(this.dir, { recursive: true, mode: 0o700 });
      await chmod(this.dir, 0o700).catch(() => undefined);
      const readme = join(this.dir, "README.md");
      await stat(readme).catch(async () => { await writeFile(readme, README, { mode: 0o600 }); });
      this.coverage = await this.readCoverage();
      this.ready = true;
    } catch (e) {
      this.log("journal.init-failed", { code: errClass(e) });
    }
    if (this.enabled()) this.runFrom = this.now();
    this.lastDay = this.workDay();
    await this.sweep().catch(() => undefined);
    if (this.useTimer && !this.timer) {
      this.timer = setInterval(() => { void this.tick(); }, this.flushMs);
      this.timer.unref?.();
    }
  }

  onEntry(cb: (e: JournalEntry) => void): () => void { this.listeners.add(cb); return () => { this.listeners.delete(cb); }; }
  /** Wpisy jeszcze w buforze rekordera (prompt pracującego agenta, tura czekająca na werdykt sędziego): odczyt dnia je
   *  widzi, choć nie są jeszcze w pliku. */
  setPending(fn: (() => JournalInput[]) | null): void { this.pendingFn = fn; }
  private pendingEntries(): JournalEntry[] {
    if (!this.pendingFn || !this.enabled()) return [];
    try { return this.pendingFn().map((e) => normalizeEntry(e, "live")).filter((e): e is JournalEntry => !!e); } catch { return []; }
  }

  /** Hak ticku (bufor tur rekordera). */
  onTick(cb: (now: number) => void): () => void { this.tickHooks.add(cb); return () => { this.tickHooks.delete(cb); }; }

  /** Wpis do kolejki (maskowany, przycięty). Wyłączony dziennik albo zły wpis = null. */
  add(input: JournalInput): JournalEntry | null {
    if (this.closed || !this.enabled()) return null;
    const e = normalizeEntry(input, "live");
    if (!e) return null;
    if (this.queue.length >= JOURNAL_QUEUE_MAX) { this.queue.shift(); this.log("journal.queue-full"); }
    this.queue.push(e);
    for (const cb of [...this.listeners]) { try { cb(e); } catch { /* słuchacz nie psuje zapisu */ } }
    return e;
  }

  /** Jeden obrót zegara: haki (bufor tur), włącznik, zmiana dnia, flush. */
  async tick(): Promise<void> {
    const now = this.now();
    for (const cb of [...this.tickHooks]) { try { cb(now); } catch { /* dodatek */ } }
    const on = this.enabled();
    if (on && this.runFrom === null) this.runFrom = now;
    if (!on && this.runFrom !== null) { this.extendCoverage(now); this.runFrom = null; this.dirty = true; }
    const day = this.workDay(now);
    if (day !== this.lastDay) { this.lastDay = day; await this.sweep().catch(() => undefined); }
    await this.flush();
  }

  /** Zapis kolejki (`.jsonl` + `.md` per dzień) i pokrycia. Serializowany. */
  flush(): Promise<void> {
    const run = async () => {
      const batch = this.queue;
      this.queue = [];
      const now = this.now();
      if (this.runFrom !== null) { this.extendCoverage(now); }
      if (batch.length && this.ready) {
        const byDay = new Map<string, JournalEntry[]>();
        for (const e of batch) { const d = this.workDay(e.at); byDay.set(d, [...(byDay.get(d) ?? []), e]); }
        for (const [day, list] of byDay) {
          try {
            await this.append(join(this.dir, `${day}.jsonl`), list.map((e) => JSON.stringify(e)).join("\n") + "\n");
            await this.append(join(this.dir, `${day}.md`), list.map((e) => entryMarkdown(e, this.timeZone)).join(""), `# ${day}\n\n`);
          } catch (e) {
            this.log("journal.write-failed", { code: errClass(e) });
          }
        }
        this.dirty = true;
      }
      if (this.ready && (this.dirty && (batch.length || now - this.lastCoverageSave >= COVERAGE_SAVE_MS) || this.closed)) {
        await this.saveCoverage().catch((e) => this.log("journal.write-failed", { code: errClass(e) }));
        this.lastCoverageSave = now;
        this.dirty = false;
      }
    };
    const p = this.writing.then(run, run);
    this.writing = p.catch(() => undefined);
    return p;
  }

  async shutdown(): Promise<void> {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    for (const cb of [...this.tickHooks]) { try { cb(Infinity); } catch { /* bufor */ } }
    this.closed = true;
    await this.flush();
  }

  private async append(file: string, text: string, header?: string): Promise<void> {
    let exists = true;
    await stat(file).catch(() => { exists = false; });
    await appendFile(file, (!exists && header ? header : "") + text, { mode: 0o600 });
    if (!exists) await chmod(file, 0o600).catch(() => undefined);
  }

  // ── odczyt ──

  /** Wpisy dnia roboczego z pliku, z kolejki (jeszcze nie zapisane) i z bufora rekordera, po `at`. Nie rzuca. */
  async day(day: string): Promise<JournalEntry[]> {
    if (!DAY_RE.test(day)) return [];
    const out: JournalEntry[] = [];
    try {
      const text = await readFile(join(this.dir, `${day}.jsonl`), "utf8");
      for (const line of text.split("\n")) {
        if (!line.trim()) continue;
        try { const e = JSON.parse(line); if (e && e.v === 1 && typeof e.at === "number" && typeof e.kind === "string") out.push(e); } catch { /* zła linia */ }
      }
    } catch { /* brak pliku = pusty dzień */ }
    for (const e of this.queue) if (this.workDay(e.at) === day) out.push(e);
    for (const e of this.pendingEntries()) if (this.workDay(e.at) === day) out.push(e);
    return out.sort((a, b) => a.at - b.at);
  }

  /** Wpisy sesji `sid` z ostatnich `hours` godzin (dni robocze, które obejmuje okno). */
  async forAgent(sid: string, hours = 48): Promise<JournalEntry[]> {
    const now = this.now();
    const from = now - hours * 3_600_000;
    const days: string[] = [];
    for (let d = this.workDay(from); ; d = shiftDay(d, 1)) { days.push(d); if (d >= this.workDay(now) || days.length > 10) break; }
    const out: JournalEntry[] = [];
    for (const d of days) for (const e of await this.day(d)) if (e.sid === sid && e.at >= from) out.push(e);
    return out;
  }

  /** Przedziały pokrycia dnia (z bieżącym przedziałem przyciętym do teraz). */
  coverageOf(day: string): CoverageInterval[] {
    const list = (this.coverage[day] ?? []).map((c) => ({ ...c }));
    if (this.runFrom !== null) {
      const now = this.now();
      const s = Math.max(this.runFrom, dayStartMs(day, this.timeZone)), e = Math.min(now, dayEndMs(day, this.timeZone));
      if (e > s && !list.some((c) => c.from === s)) list.push({ from: s, to: e });
      else for (const c of list) if (c.from === s) c.to = Math.max(c.to, e);
    }
    return list.sort((a, b) => a.from - b.from);
  }

  /** Luki dnia: części [05:00, min(teraz, koniec dnia)] poza przedziałami pokrycia (§2.4). */
  gaps(day: string): CoverageInterval[] {
    const start = dayStartMs(day, this.timeZone);
    const end = Math.min(this.now(), dayEndMs(day, this.timeZone));
    if (end <= start) return [];
    return subtractIntervals({ from: start, to: end }, this.coverageOf(day));
  }

  // ── pokrycie ──

  /** Bieżący przedział [runFrom, now] rozcięty na dni robocze i wpisany do `coverage`. */
  private extendCoverage(now: number): void {
    if (this.runFrom === null) return;
    this.dirty = true;
    for (let d = this.workDay(this.runFrom); ; d = shiftDay(d, 1)) {
      const s = Math.max(this.runFrom, dayStartMs(d, this.timeZone)), e = Math.min(now, dayEndMs(d, this.timeZone));
      if (e > s) {
        const list = this.coverage[d] ?? (this.coverage[d] = []);
        const cur = list.find((c) => c.from === s);
        if (cur) cur.to = Math.max(cur.to, e); else list.push({ from: s, to: e });
        list.sort((a, b) => a.from - b.from);
        // ≤ 50 przedziałów: łączenie dwóch najbliższych sąsiadów (luka między nimi znika — bezpieczniej dla backfillu niż utrata).
        while (list.length > COVERAGE_MAX_PER_DAY) {
          let best = 0;
          for (let i = 1; i < list.length - 1; i++) if (list[i + 1].from - list[i].to < list[best + 1].from - list[best].to) best = i;
          list.splice(best, 2, { from: list[best].from, to: Math.max(list[best].to, list[best + 1].to) });
        }
      }
      if (d >= this.workDay(now) || d > "9999") break;
    }
  }

  private async readCoverage(): Promise<Record<string, CoverageInterval[]>> {
    try {
      const raw = JSON.parse(await readFile(join(this.dir, "coverage.json"), "utf8"));
      const days = raw && typeof raw === "object" && raw.days && typeof raw.days === "object" ? raw.days : {};
      const out: Record<string, CoverageInterval[]> = {};
      for (const [d, list] of Object.entries(days)) {
        if (!DAY_RE.test(d) || !Array.isArray(list)) continue;
        out[d] = (list as unknown[]).filter((c): c is CoverageInterval => !!c && typeof (c as CoverageInterval).from === "number" && typeof (c as CoverageInterval).to === "number")
          .slice(0, COVERAGE_MAX_PER_DAY);
      }
      return out;
    } catch { return {}; }
  }

  private async saveCoverage(): Promise<void> {
    const file = join(this.dir, "coverage.json");
    const tmp = `${file}.${process.pid}.tmp`;
    await writeFile(tmp, JSON.stringify({ v: 1, days: this.coverage }) + "\n", { mode: 0o600 });
    await rename(tmp, file);
  }

  // ── retencja i rozmiar ──

  /** Dni starsze niż retencja; potem najstarsze dni, dopóki katalog > `maxBytes`. */
  async sweep(): Promise<void> {
    if (!this.ready) return;
    const names = await readdir(this.dir).catch(() => [] as string[]);
    const files = names.filter((n) => /^\d{4}-\d{2}-\d{2}\.(jsonl|md)$/.test(n));
    const cutoff = shiftDay(this.workDay(), -this.retentionDays);
    let removed = 0;
    for (const n of files) if (n.slice(0, 10) < cutoff) { await unlink(join(this.dir, n)).catch(() => undefined); removed++; }
    for (const d of Object.keys(this.coverage)) if (d < cutoff) delete this.coverage[d];
    const left = files.filter((n) => n.slice(0, 10) >= cutoff).sort();
    const sizes = new Map<string, number>();
    let total = 0;
    for (const n of left) { const s = await stat(join(this.dir, n)).then((x) => x.size, () => 0); sizes.set(n, s); total += s; }
    const today = this.workDay();
    while (total > this.maxBytes && left.length) {
      const day = left[0].slice(0, 10);
      if (day >= today) break;
      for (const n of left.filter((x) => x.startsWith(day))) { await unlink(join(this.dir, n)).catch(() => undefined); total -= sizes.get(n) ?? 0; removed++; }
      while (left.length && left[0].startsWith(day)) left.shift();
    }
    if (removed) { this.log("journal.sweep", { files: removed }); this.dirty = true; }
  }
}

/** [range] minus przedziały (posortowane lub nie). */
export function subtractIntervals(range: CoverageInterval, cover: CoverageInterval[]): CoverageInterval[] {
  const out: CoverageInterval[] = [];
  let cur = range.from;
  for (const c of [...cover].sort((a, b) => a.from - b.from)) {
    if (c.to <= cur) continue;
    if (c.from >= range.to) break;
    if (c.from > cur) out.push({ from: cur, to: Math.min(c.from, range.to) });
    cur = Math.max(cur, c.to);
    if (cur >= range.to) break;
  }
  if (cur < range.to) out.push({ from: cur, to: range.to });
  return out.filter((g) => g.to - g.from >= 1_000);
}

function errClass(e: unknown): string {
  const c = (e as { code?: unknown })?.code;
  return typeof c === "string" ? c : e instanceof Error ? e.name : "error";
}

// ── JournalRecorder: bufor promptów i tur (§2.3) ─────────────────────────────────────────────────

/** Wiersz sesji z `/api/agents` (tylko takie sesje trafiają do dziennika). */
export interface RecorderRow { name: string; project: string | null; cwd: string | null }
export interface RecorderSession { agent: "claude" | "codex"; cwd: string | null; transcriptPath: string | null; turnStartedAt: number | null }
export interface RecorderDeps {
  journal: Journal;
  now?: () => number;
  /** Wiersz sesji (null = sesja nie jest wierszem `/api/agents` albo jest w katalogu sędziego/planera). */
  row(sid: string): RecorderRow | null;
  session(sid: string): RecorderSession | null;
  /** Kto wysłał prompt: ostatnia wysyłka `InputService` do sesji w ≤ 5 s przed `at`. */
  byOf?(sid: string, at: number): JournalBy;
  /** Werdykt sędziego sesji (`now`, chwila). */
  verdict?(sid: string): { now: string; at: number } | null;
  /** Ogon pliku (≤ maxBytes) albo null. */
  readTail(path: string, maxBytes: number): Promise<string | null>;
  /** Commity od `since` (limit 2 s); null/[] przy błędzie. */
  git?(cwd: string, since: number): Promise<JournalCommit[]>;
  /** Prompt z transkryptu Claude: decyzja filtra człowieka; brak = przyjmij. */
  humanPrompt?(tail: string, promptAt: number): "human" | "not-human" | "unknown";
  results?(tail: string, since: number, cwd: string | null): { files: string[]; links: JournalLink[] };
  codexPrompt?(tail: string, since: number): { text: string; at: number } | null;
  log?: JournalLog;
}

interface PendingPrompt { sid: string; at: number; text: string; by: JournalBy; agent: "claude" | "codex" }
/** Prompt czeka na koniec tury najwyżej tyle; potem trafia do pliku od razu (z filtrem człowieka z ogona transkryptu), żeby
 *  awaria demona w długiej turze go nie zgubiła. */
export const PROMPT_HOLD_MS = 120_000;
interface PendingTurn { sid: string; at: number; startedAt: number | null; head: string | null; failed: boolean; base: JournalInput; deadline: number }

const TAIL_BYTES = 1024 * 1024;

export class JournalRecorder {
  private prompts = new Map<string, PendingPrompt>();
  private turns = new Map<string, PendingTurn>();
  private seenQuestions = new Set<string>();
  private lastEnds = new Map<string, number>();
  /** Prompt zapisany przed końcem tury (PROMPT_HOLD_MS): sid → chwila promptu (początek tury). */
  private early = new Map<string, number>();
  private readonly now: () => number;
  private readonly offTick: () => void;

  constructor(private readonly d: RecorderDeps) {
    this.now = d.now ?? Date.now;
    this.offTick = d.journal.onTick((now) => this.tick(now));
    d.journal.setPending(() => this.pendingInputs());
  }

  close(): void { this.offTick(); this.d.journal.setPending(null); }

  /** Bufor jako wpisy do odczytu (§2.3, rewizja 17.11): prompt agenta, który jeszcze pracuje, i tura czekająca na werdykt. */
  private pendingInputs(): JournalInput[] {
    const out: JournalInput[] = [];
    for (const p of this.prompts.values()) {
      if (isInjectedPromptText(p.text)) continue;
      const row = this.d.row(p.sid);
      if (row) out.push({ at: p.at, kind: "prompt", sid: p.sid, agent: row.name, project: row.project, by: p.by, text: p.text });
    }
    for (const t of this.turns.values()) out.push({ ...t.base, text: clip(t.head ?? (t.failed ? "Turn failed." : ""), 160) });
    return out;
  }

  /** UserPromptSubmit (Claude; Codex gdy payload niesie tekst). Prompt czeka do końca tury. */
  onPrompt(p: { sid: string; at: number; text: string; agent?: "claude" | "codex" }): void {
    if (!this.d.journal.enabled() || typeof p.text !== "string" || !p.text.trim() || isInjectedPromptText(p.text)) return;
    this.early.delete(p.sid);
    // Nowy prompt kończy oczekiwanie poprzedniej tury tej sesji na werdykt.
    const t = this.turns.get(p.sid);
    if (t) this.finishTurn(t, null);
    const prev = this.prompts.get(p.sid);
    if (prev) void this.writePrompt(prev, null);
    const by = (() => { try { return this.d.byOf?.(p.sid, p.at) ?? "owner"; } catch { return "owner" as JournalBy; } })();
    this.prompts.set(p.sid, { sid: p.sid, at: p.at, text: p.text, by, agent: p.agent ?? "claude" });
  }

  /** Koniec tury (Stop, StopFailure, codex.stop). */
  async onTurnEnd(ev: { sid: string; at: number; messageHead?: string | null; failed?: boolean; agent?: "claude" | "codex" }): Promise<void> {
    if (!this.d.journal.enabled()) { this.prompts.delete(ev.sid); return; }
    // Ten sam koniec tury dwa razy (shim + hook http, Stop po StopFailure): jeden wpis.
    const lastEnd = this.lastEnds.get(ev.sid);
    if (lastEnd !== undefined && Math.abs(lastEnd - ev.at) <= 5_000) return;
    this.lastEnds.set(ev.sid, ev.at);
    if (this.lastEnds.size > 500) this.lastEnds.delete(this.lastEnds.keys().next().value!);
    const row = this.d.row(ev.sid);
    const rec = this.d.session(ev.sid);
    const prompt = this.prompts.get(ev.sid) ?? null;
    this.prompts.delete(ev.sid);
    const early = this.early.get(ev.sid) ?? null;
    this.early.delete(ev.sid);
    if (!row) return;
    const agent = ev.agent ?? rec?.agent ?? prompt?.agent ?? "claude";
    const startedAt = prompt?.at ?? early ?? rec?.turnStartedAt ?? null;
    const path = rec?.transcriptPath ?? null;
    let tail: string | null = null;
    if (path) { try { tail = await this.d.readTail(path, TAIL_BYTES); } catch { tail = null; } }
    // Prompt: Claude z filtrem człowieka; Codex bez tekstu w hooku → ostatni `role:user` z rolloutu.
    if (prompt) await this.writePrompt(prompt, tail);
    else if (early === null && agent === "codex" && tail && this.d.codexPrompt) {
      const cp = this.d.codexPrompt(tail, startedAt ?? ev.at - 6 * 3_600_000);
      if (cp) this.d.journal.add({ at: cp.at, kind: "prompt", sid: ev.sid, agent: row.name, project: row.project, by: "owner", text: cp.text });
    }
    const since = startedAt ?? ev.at - 3_600_000;
    const res = tail && this.d.results ? this.d.results(tail, since, row.cwd ?? rec?.cwd ?? null) : { files: [], links: [] };
    let commits: JournalCommit[] = [];
    const cwd = row.cwd ?? rec?.cwd ?? null;
    if (cwd && this.d.git) { try { commits = (await this.d.git(cwd, since)) ?? []; } catch { commits = []; } }
    const base: JournalInput = { at: ev.at, kind: "turn", sid: ev.sid, agent: row.name, project: row.project, cwd,
      text: "", outcome: ev.failed ? "failed" : "done",
      ...(startedAt !== null && ev.at >= startedAt ? { durMs: ev.at - startedAt } : {}),
      files: res.files, commits, links: res.links };
    const pending: PendingTurn = { sid: ev.sid, at: ev.at, startedAt, head: ev.messageHead ?? null, failed: !!ev.failed, base,
      deadline: ev.at + TURN_VERDICT_WAIT_MS };
    const old = this.turns.get(ev.sid);
    if (old) this.finishTurn(old, null);
    this.turns.set(ev.sid, pending);
    this.tryVerdict(pending, this.now());
  }

  /** Pierwsze zobaczenie pytania (`request.type === "question"`). */
  onQuestion(q: { sid: string | null; requestId: string; agent: string; project: string | null; text: string; options: string[]; at?: number }): void {
    if (!q.requestId || this.seenQuestions.has(q.requestId)) return;
    this.seenQuestions.add(q.requestId);
    if (this.seenQuestions.size > 500) this.seenQuestions.delete(this.seenQuestions.values().next().value!);
    this.d.journal.add({ at: q.at ?? this.now(), kind: "question", sid: q.sid, agent: q.agent, project: q.project, text: clip(q.text, 300), options: q.options });
  }

  private tick(now: number): void {
    for (const t of [...this.turns.values()]) {
      if (now === Infinity) { this.finishTurn(t, null); continue; }
      this.tryVerdict(t, now);
    }
    if (now === Infinity) { for (const p of [...this.prompts.values()]) { this.prompts.delete(p.sid); void this.writePrompt(p, null); } return; }
    for (const p of [...this.prompts.values()]) if (now - p.at >= PROMPT_HOLD_MS) void this.writeEarly(p);
  }

  /** Prompt długiej tury do pliku przed jej końcem (z filtrem człowieka, gdy jest transkrypt). */
  private async writeEarly(p: PendingPrompt): Promise<void> {
    if (this.prompts.get(p.sid) !== p) return;
    this.prompts.delete(p.sid);
    this.early.set(p.sid, p.at);
    let tail: string | null = null;
    const path = this.d.session(p.sid)?.transcriptPath ?? null;
    if (path && p.agent === "claude") { try { tail = await this.d.readTail(path, TAIL_BYTES); } catch { tail = null; } }
    await this.writePrompt(p, tail);
  }

  private tryVerdict(t: PendingTurn, now: number): void {
    let v: { now: string; at: number } | null = null;
    try { v = this.d.verdict?.(t.sid) ?? null; } catch { v = null; }
    if (v && typeof v.now === "string" && v.now.trim() && v.at >= t.at - 1_000 && v.at <= t.at + TURN_VERDICT_WAIT_MS) return this.finishTurn(t, v.now);
    if (now >= t.deadline) this.finishTurn(t, null);
  }

  private finishTurn(t: PendingTurn, verdictNow: string | null): void {
    if (this.turns.get(t.sid) !== t) return;
    this.turns.delete(t.sid);
    this.d.journal.add({ ...t.base, text: clip(verdictNow ?? t.head ?? (t.failed ? "Turn failed." : ""), 160) });
  }

  private async writePrompt(p: PendingPrompt, tail: string | null): Promise<void> {
    if (this.prompts.get(p.sid) === p) this.prompts.delete(p.sid);
    const row = this.d.row(p.sid);
    if (!row) return;
    if (p.agent === "claude" && tail && this.d.humanPrompt) {
      let verdict: "human" | "not-human" | "unknown" = "unknown";
      try { verdict = this.d.humanPrompt(tail, p.at); } catch { verdict = "unknown"; }
      if (verdict === "not-human") { this.d.log?.("journal.prompt-skipped", { reason: "not-human" }); return; }
    }
    this.d.journal.add({ at: p.at, kind: "prompt", sid: p.sid, agent: row.name, project: row.project, by: p.by, text: p.text });
  }
}
