/** Historia poleceń rutyn — `<dir>/history.jsonl` (spec D2 v2 §3.2–§3.4, R1, R5, R6, R14, R18;
 *  K0-25, K0-25a, K0-25b; pakiet WP1-E2 = R-a2).
 *
 *  `RoutineHistory` przyjmuje polecenie już po bramce sesji (R22, `routine-gate.ts`, WP1-E3) albo
 *  wprost z zadania D1 (`src:"task"`) i z importu (`src:"import"`), stosuje filtry §3.2 pkt 1 i 4–10
 *  (pkt 2–3 — `task-owned` i bramka — są w `RoutineGate`) i dopisuje jeden wiersz JSON do pliku
 *  (append-only, 0600). Historia żyje w RAM (≤3000 wpisów), więc detektor i filtry nie czytają dysku.
 *
 *  Kolejność filtrów (pierwszy pasujący odrzuca, licznik klasy w `stats().skipped[cls]`):
 *  `off` (pkt 1) → `store-newer` (magazyn z nowszej wersji, §5.2: rutyny wyłączone, zero zapisów) →
 *  `neutral` (pkt 4) → `not-a-project` / `excluded` (pkt 5) → `not-first` (pkt 6, R1) → `trivial`
 *  (pkt 7) → `shell` / `builtin` (pkt 8) → `secret` (pkt 9, `looksSecret` z WP1-E1 — heurystyka K0-25b
 *  ze znanymi fałszywymi negatywami, test w `routine-history.test.ts`) → `flood` (pkt 10). Po filtrach
 *  tekst przechodzi `historyText` (znaki sterujące poza `\n` → spacja, ≤1000 znaków z „…”).
 *
 *  Wszystkie operacje na pliku i na stanie (load, record, compact, purgeProject, forget) idą jedną
 *  kolejką w kolejności wywołań, więc wpis nie zginie przy kompakcji (rename), a dwa polecenia tej
 *  samej sesji nie przejdą obu jako „pierwsze”. Do końca `load()` polecenia czekają w buforze
 *  startowym (≤200, nadmiar → `flood`), żeby mapa `sid → at` istniała przed regułą R1 (K0-25).
 *
 *  Kompakcja (przy starcie i co 24 h — `compactIfDue()` z tiku usługi): wpisy starsze niż 45 dni,
 *  z wykluczonych projektów i nadmiar ponad 3000 (najstarsze po `at`) odpadają; wiersze o nieznanej
 *  (nowszej) wersji `v` przechodzą do nowego pliku **bajt w bajt** i liczą się tylko do limitu 3 MB
 *  (K0-25). Zapis atomowy tmp + rename 0600. Plik pisze tylko ten proces (blokada dockd).
 *
 *  Poufność (§3.5): nic tu nie loguje tekstu, `sid`, `cwd`, `root` ani ścieżki pliku — logi niosą
 *  klasy błędów i liczby. Pliki otwierane z `O_NOFOLLOW` (dowiązanie w miejscu `history.jsonl` nie
 *  jest śledzone). Żadnych wywołań `*Sync` (zapadka `sync-spawn.test.ts`, spec §3.4). */
import { constants as fsConstants } from "node:fs";
import { mkdir, open, realpath as fsRealpath, rename, unlink, type FileHandle } from "node:fs/promises";
import { dirname, isAbsolute, resolve, sep } from "node:path";
import { PROJECT_ID_RE } from "@mc/shared/src/dock/text-rules";
import { errorClass, type LogFields } from "../logger";
import { HISTORY_TEXT_MAX_CHARS, commandKind, fingerprint, historyText, isTrivial, looksSecret } from "./routine-text";
import { systemClock, type LocalClock } from "./routine-schedule";

// ── Stałe (spec D2 §3.2 pkt 10, §3.3, §3.4, R5) ──────────────────────────────────────────────

const DAY_MS = 86_400_000;
/** Wersja wiersza `history.jsonl` (§3.3). */
export const HISTORY_LINE_VERSION = 1;
/** Retencja 45 dni (R5). */
export const HISTORY_RETENTION_MS = 45 * DAY_MS;
/** Najwięcej znanych wpisów po kompakcji (R5); wiersze nieznanej wersji się nie liczą. */
export const HISTORY_MAX_ENTRIES = 3000;
/** Limit pliku „3 MB” (R5) = 3 MiB: `load()` czyta najwyżej tyle z ogona, kompakcja zostawia najwyżej tyle. */
export const HISTORY_MAX_BYTES = 3 * 1024 * 1024;
/** Najwięcej zapisów na dobę lokalną (§3.2 pkt 10). */
export const HISTORY_DAILY_MAX = 200;
/** Bufor startowy do końca `load()` (§3.4) i zarazem limit poleceń czekających w kolejce. */
export const HISTORY_PENDING_MAX = 200;
/** Odstęp kompakcji okresowej (§3.4). */
export const HISTORY_COMPACT_INTERVAL_MS = DAY_MS;
/** Rozstrzygnięcie projektu dłuższe niż to = `neutral` (kolejka nie może stanąć na zawieszonym `stat`). */
export const HISTORY_RESOLVE_TIMEOUT_MS = 5_000;

/** `sid` przyjmowany do mapy R1; inny (pusty, z białymi znakami, >128 znaków) → `null`. */
const SID_RE = /^[A-Za-z0-9._:-]{1,128}$/;
const FP_RE = /^[0-9a-f]{12}$/;
const ROOT_MAX_CHARS = 4096;
const NL = 0x0a;
const NL_BUF = Buffer.from("\n");

// ── Typy ────────────────────────────────────────────────────────────────────────────────────

export type HistorySrc = "hook" | "task" | "import";
export const HISTORY_SRCS: readonly HistorySrc[] = Object.freeze(["hook", "task", "import"] as HistorySrc[]);

/** Wiersz `history.jsonl` w wersji 1 (§3.3); kolejność pól = kolejność w pliku. */
export interface HistoryEntry {
  readonly v: 1;
  /** Rosnący licznik, stabilny przy kompakcji i po „Zapomnij historię” (identyfikator w dowodach). */
  readonly n: number;
  /** Czas odbioru przez demona (ms); dla importu — czas wiadomości z transkryptu. */
  readonly at: number;
  readonly src: HistorySrc;
  /** Tylko do R1/R18; nigdy nie idzie do modelu. */
  readonly sid: string | null;
  /** Korzeń projektu z §3.7 (realpath); nigdy nie idzie do modelu. */
  readonly root: string;
  readonly projectId: string;
  /** Treść po filtrach, ≤1000 znaków. */
  readonly text: string;
  /** `fingerprint(text, projectId)` (§3.3). */
  readonly fp: string;
  /** Polecenie było komendą skilla (`/nazwa …`, R12). */
  readonly cmd: boolean;
}

/** Klasy odrzuceń (§3.2 pkt 1, 4–10) + `store-newer` (§5.2). */
export type HistorySkip =
  | "off" | "store-newer" | "neutral" | "not-a-project" | "excluded" | "not-first"
  | "trivial" | "shell" | "builtin" | "secret" | "flood";

/** Wynik rozstrzygnięcia projektu (§3.7, implementacja: `RoutineGate.projectOf`, WP1-E3):
 *  `real` = `realpath(cwd)`, `root` = korzeń projektu (rejestr D1 → korzeń git → `real`) po walidacji
 *  rejestru D1 (K0-24), `projectId` = id z rejestru albo `projectIdFor(root)` (D1). Odmowa walidacji →
 *  `not-a-project`, błąd `realpath` → `neutral`. */
export type ProjectResolution =
  | { readonly ok: true; readonly real: string; readonly root: string; readonly projectId: string }
  | { readonly ok: false; readonly cls: "neutral" | "not-a-project" };

export type ProjectResolver = (cwd: string) => Promise<ProjectResolution>;

export interface RecordInput {
  readonly src: HistorySrc;
  readonly sid: string | null;
  /** Surowy `cwd` polecenia (nie jest zapisywany — w pliku zostaje tylko `root`). */
  readonly cwd: string;
  /** Surowy tekst polecenia (z hooka: `raw.prompt`; z D1: prompt bez dopisku o zrzucie). */
  readonly text: string;
  /** Czas (ms); brak albo zła wartość → `now()`. Import podaje czas wiadomości z transkryptu. */
  readonly at?: number;
}

export type RecordOutcome =
  | { readonly ok: true; readonly entry: HistoryEntry }
  | { readonly ok: false; readonly cls: HistorySkip | "write-failed" };

export interface CompactResult {
  /** Plik przepisany (tmp + rename). */
  readonly written: boolean;
  /** Usunięte znane wpisy (wiek, wykluczenie, limit 3000, limit bajtów). */
  readonly removed: number;
  /** Usunięte wiersze nieznanej wersji (wyłącznie przez limit bajtów). */
  readonly removedUnknown: number;
  /** Powód pominięcia albo klasa błędu zapisu. */
  readonly reason?: "not-loaded" | "load-failed" | "store-newer" | "unchanged" | string;
}

export interface HistoryStats {
  /** Znane wpisy w pamięci (`historyCount` w `/api/health`). */
  readonly entries: number;
  /** Wiersze nieznanej wersji `v` (przenoszone bajt w bajt). */
  readonly unknownLines: number;
  /** Linie pominięte przy `load()` (nie-JSON, bez wymaganych pól, ucięta końcówka). */
  readonly corruptLines: number;
  /** `load()` przeczytał tylko ogon 3 MB. */
  readonly truncated: boolean;
  /** Najwyższy nadany `n` (`detector.historyMark`); 0 = żadnego. */
  readonly lastN: number;
  readonly written: number;
  readonly writeErrors: number;
  readonly skipped: Readonly<Partial<Record<HistorySkip, number>>>;
  readonly loaded: boolean;
  readonly lastCompactAt: number | null;
}

export interface RoutineHistoryOptions {
  /** `paths.history`. */
  file: string;
  /** `routines.enabled === true` (K0-13; czytany przy każdym poleceniu, wyjątek = wyłączone). */
  enabled: () => boolean;
  /** §3.7 — w demonie `RoutineGate.projectOf` (WP1-E3). */
  resolveProject: ProjectResolver;
  /** `projectId` na liście `excluded` magazynu (§3.2 pkt 5); wyjątek = wykluczony. */
  isExcluded?: (projectId: string) => boolean;
  /** Katalogi neutralne (§3.2 pkt 4): `paths.judgeCwd`, `commander.cwd`, katalog detektora. */
  neutralDirs?: () => readonly (string | null | undefined)[];
  /** Magazyn w trybie `store-newer` (§5.2): zero zapisów, także kompakcji; wyjątek = tylko odczyt. */
  readOnly?: () => boolean;
  /** Dolna granica następnego `n` po restarcie (np. `detector.historyMark + 1`): po „Zapomnij historię”
   *  plik znika, a numery w `dismissed.ns` i `routine.from.evidence` zostają — nowe wpisy nie mogą
   *  dostać tych samych numerów. */
  minNextN?: () => number;
  now?: () => number;
  /** Doba lokalna limitu 200/dobę (domyślnie strefa procesu). */
  clock?: LocalClock;
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy. */
  resolveTimeoutMs?: number;
}

interface Line {
  /** Bajty wiersza bez `\n` — przepisywane przy kompakcji dosłownie. */
  readonly raw: Buffer;
  /** `null` = wiersz nieznanej (nowszej) wersji. */
  readonly entry: HistoryEntry | null;
}

interface Job {
  readonly input: RecordInput;
  readonly at: number;
}

interface Buffered {
  readonly job: Job;
  readonly done: (o: RecordOutcome) => void;
}

// ── Pomocnicze ──────────────────────────────────────────────────────────────────────────────

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function normSid(sid: unknown): string | null {
  return typeof sid === "string" && SID_RE.test(sid) ? sid : null;
}

function validAt(at: unknown): at is number {
  return typeof at === "number" && Number.isFinite(at) && at > 0;
}

function codeOf(e: unknown): string {
  const c = errorClass(e);
  return /^[A-Za-z0-9_]{1,40}$/.test(c) ? c : "Error";
}

function isInside(p: string, dir: string): boolean {
  if (p === dir) return true;
  const base = dir.endsWith(sep) ? dir : dir + sep;
  return p.startsWith(base);
}

/** Wiersz v1 z pliku → wpis, albo `null`, gdy brakuje wymaganego pola albo ma zły typ. */
export function parseHistoryEntry(obj: unknown): HistoryEntry | null {
  if (!isRecord(obj) || obj.v !== HISTORY_LINE_VERSION) return null;
  const { n, at, src, sid, root, projectId, text, fp, cmd } = obj;
  if (typeof n !== "number" || !Number.isSafeInteger(n) || n < 1) return null;
  if (!validAt(at)) return null;
  if (typeof src !== "string" || !(HISTORY_SRCS as readonly string[]).includes(src)) return null;
  if (sid !== null && normSid(sid) === null) return null;
  if (typeof root !== "string" || !isAbsolute(root) || root.length > ROOT_MAX_CHARS) return null;
  if (typeof projectId !== "string" || !PROJECT_ID_RE.test(projectId)) return null;
  if (typeof text !== "string" || text.length === 0 || Array.from(text).length > HISTORY_TEXT_MAX_CHARS) return null;
  if (typeof fp !== "string" || !FP_RE.test(fp)) return null;
  if (typeof cmd !== "boolean") return null;
  return Object.freeze({ v: HISTORY_LINE_VERSION, n, at, src: src as HistorySrc, sid: sid as string | null, root, projectId, text, fp, cmd });
}

/** Wiersz nieznanej (nowszej) wersji: obiekt JSON z całkowitym `v` > 1. Taki wiersz jest pomijany
 *  przy odczycie i przenoszony bez zmian; inne nie-v1 (bez `v`, `v` ≤ 0, `v` niecałkowite) = uszkodzone. */
function isNewerLine(obj: unknown): obj is Record<string, unknown> {
  return isRecord(obj) && typeof obj.v === "number" && Number.isSafeInteger(obj.v) && obj.v > HISTORY_LINE_VERSION;
}

function withTimeout<T>(p: Promise<T>, ms: number, fallback: T): Promise<T> {
  return new Promise<T>((done) => {
    const timer = setTimeout(() => done(fallback), ms);
    timer.unref?.();
    p.then((v) => { clearTimeout(timer); done(v); }, () => { clearTimeout(timer); done(fallback); });
  });
}

const NEUTRAL: ProjectResolution = Object.freeze({ ok: false, cls: "neutral" }) as ProjectResolution;

// ── RoutineHistory ──────────────────────────────────────────────────────────────────────────

export class RoutineHistory {
  readonly file: string;
  private readonly opts: RoutineHistoryOptions;
  private readonly now: () => number;
  private readonly clock: LocalClock;
  private readonly log: (event: string, fields?: LogFields) => void;

  /** Zawartość pliku w kolejności wierszy (znane wpisy i wiersze nowszej wersji). */
  private lines: Line[] = [];
  /** R1: `sid` każdego zachowanego wpisu → `at` (nadzbiór „ostatnich 48 h” ze spec — wpisy z 48 h
   *  zawsze są zachowane, bo retencja to 45 dni, a limit dobowy trzyma liczbę poniżej 3000). */
  private readonly sids = new Map<string, number>();
  /** Doba lokalna `YYYY-MM-DD` → liczba wpisów (pkt 10). */
  private readonly perDay = new Map<string, number>();
  private nextN = 1;

  private queue: Promise<void> = Promise.resolve();
  private loading: Promise<void> | null = null;
  private loaded = false;
  private closed = false;
  /** Pokolenie: `forget()`/`discardPending()` unieważniają polecenia przyjęte wcześniej. */
  private gen = 0;
  private startBuffer: Buffered[] = [];
  private pending = 0;

  /** Pamięć ≠ plik (uszkodzone linie, ucięty ogon, nieudany zapis) — kompakcja przepisze plik. */
  private dirty = false;
  /** Plik nie kończy się `\n` (ucięty ostatni zapis) — następny dopisek zaczyna od nowej linii. */
  private needsNewline = false;
  /** Odczyt pliku nie powiódł się inaczej niż ENOENT — plik nigdy nie jest przepisywany. */
  private loadFailed = false;
  private chmodDone = false;
  private dirReady: Promise<void> | null = null;
  private readonly realDirs = new Map<string, string>();

  private corruptLines = 0;
  private truncated = false;
  private written = 0;
  private writeErrors = 0;
  private readonly skipped: Partial<Record<HistorySkip, number>> = {};
  private lastCompactAt: number | null = null;

  constructor(opts: RoutineHistoryOptions) {
    this.opts = opts;
    this.file = opts.file;
    this.now = opts.now ?? Date.now;
    this.clock = opts.clock ?? systemClock;
    this.log = opts.log ?? (() => undefined);
  }

  // ── Odczyt stanu (bez dysku) ──────────────────────────────────────────────────────────────

  /** Znane wpisy z `at ≥ sinceMs`, w kolejności pliku (rosnące `n`). */
  window(sinceMs: number): HistoryEntry[] {
    const out: HistoryEntry[] = [];
    for (const l of this.lines) if (l.entry && l.entry.at >= sinceMs) out.push(l.entry);
    return out;
  }

  /** Wszystkie znane wpisy w pamięci. */
  entries(): HistoryEntry[] {
    return this.window(Number.NEGATIVE_INFINITY);
  }

  /** Czy sesja ma już wpis (R1) — bramka może przestać buforować kolejne polecenia tej sesji. */
  hasSid(sid: string): boolean {
    return this.sids.has(sid);
  }

  get isLoaded(): boolean {
    return this.loaded;
  }

  stats(): HistoryStats {
    let entries = 0;
    for (const l of this.lines) if (l.entry) entries++;
    return {
      entries,
      unknownLines: this.lines.length - entries,
      corruptLines: this.corruptLines,
      truncated: this.truncated,
      lastN: this.nextN - 1,
      written: this.written,
      writeErrors: this.writeErrors,
      skipped: { ...this.skipped },
      loaded: this.loaded,
      lastCompactAt: this.lastCompactAt,
    };
  }

  // ── Cykl życia ────────────────────────────────────────────────────────────────────────────

  /** Wczytuje plik (ogon 3 MB), odbudowuje mapę `sid`, liczniki dobowe i `n`, potem przetwarza
   *  w kolejności polecenia z bufora startowego. Wywołanie wielokrotne zwraca to samo. */
  load(): Promise<void> {
    this.loading ??= this.run(async () => {
      if (!this.closed) await this.readFile();
      this.loaded = true;
      const buffered = this.startBuffer;
      this.startBuffer = [];
      // Wewnątrz zadania kolejki: run() dołącza za bieżącym zadaniem, więc bufor idzie przed
      // każdym poleceniem przyjętym po `loaded = true`.
      for (const b of buffered) this.enqueue(b.job).then(b.done);
    });
    return this.loading;
  }

  /** Czeka na wszystkie przyjęte dotąd operacje (zapis, kompakcja). */
  flush(): Promise<void> {
    return this.queue;
  }

  /** Kolejne polecenia → `off`; polecenia z bufora startowego (przed `load()`) przepadają; przyjęte
   *  do kolejki są dopisywane — `close()` czeka na nie (§3.4, `await routines.close()` w `shutdown()`). */
  async close(): Promise<void> {
    this.closed = true;
    this.dropBuffered();
    await this.queue;
  }

  /** Unieważnia polecenia czekające (bufor startowy i kolejka) — `setEnabled(false)` usługi:
   *  tekst nie zostaje w pamięci do końca kolejki. Zapisanych wpisów nie rusza. */
  discardPending(): void {
    this.gen++;
    this.dropBuffered();
  }

  // ── Zapis polecenia ───────────────────────────────────────────────────────────────────────

  /** Filtry §3.2 pkt 1 i 4–10, potem dopisek do pliku. Nigdy nie odrzuca obietnicy. */
  record(input: RecordInput): Promise<RecordOutcome> {
    if (this.closed || !this.enabledNow()) return Promise.resolve(this.skip("off"));
    const job: Job = { input, at: validAt(input.at) ? input.at : this.now() };
    if (!this.loaded) {
      if (this.startBuffer.length >= HISTORY_PENDING_MAX) return Promise.resolve(this.skip("flood"));
      return new Promise<RecordOutcome>((done) => { this.startBuffer.push({ job, done }); });
    }
    if (this.pending >= HISTORY_PENDING_MAX) return Promise.resolve(this.skip("flood"));
    return this.enqueue(job);
  }

  // ── Kompakcja, wykluczenie, zapomnienie ───────────────────────────────────────────────────

  /** Kompakcja teraz (§3.4). Bez zmian w pamięci względem pliku → bez zapisu (`unchanged`). */
  compact(): Promise<CompactResult> {
    return this.run(() => this.doCompact());
  }

  /** Kompakcja, gdy w tym procesie jeszcze jej nie było albo minęło ≥24 h (tik 30 min usługi). */
  compactIfDue(): Promise<CompactResult | null> {
    return this.run(async () => {
      const last = this.lastCompactAt;
      if (last !== null && this.now() - last < HISTORY_COMPACT_INTERVAL_MS) return null;
      return this.doCompact();
    });
  }

  /** Usuwa wpisy projektu (po „Wyklucz projekt”) i przepisuje plik. Zwraca liczbę usuniętych.
   *  W trybie `store-newer` plik zostaje nietknięty (usunięcie tylko w pamięci, kompakcja po wyjściu
   *  z trybu dokończy je na dysku). */
  purgeProject(projectId: string): Promise<number> {
    return this.run(async () => {
      const before = this.lines.length;
      this.lines = this.lines.filter((l) => !l.entry || l.entry.projectId !== projectId);
      const removed = before - this.lines.length;
      if (removed === 0) return 0;
      this.rebuildIndexes();
      this.dirty = true;
      if (this.loaded && !this.loadFailed && !this.readOnlyNow()) await this.rewrite();
      return removed;
    });
  }

  /** „Zapomnij historię” (§3.4): `unlink(history.jsonl)`, pusta pamięć, mapa `sid`, liczniki dobowe,
   *  bufor startowy i polecenia w kolejce. `n` rośnie dalej (dowody w magazynie zostają). Działa
   *  także w trybie `store-newer` — to jawna prośba człowieka. Błąd `unlink` inny niż ENOENT → odrzucenie. */
  forget(): Promise<void> {
    this.discardPending();
    return this.run(async () => {
      this.lines = [];
      this.rebuildIndexes();
      this.dirty = false;
      this.needsNewline = false;
      this.chmodDone = false;
      try {
        await unlink(this.file);
      } catch (e) {
        if ((e as { code?: string })?.code !== "ENOENT") {
          this.writeErrors++;
          this.log("routines.history-forget-failed", { code: codeOf(e) });
          throw e;
        }
      }
      this.loadFailed = false;
      this.log("routines.history-forget", {});
    });
  }

  // ── Wnętrze: kolejka ──────────────────────────────────────────────────────────────────────

  private run<T>(fn: () => Promise<T>): Promise<T> {
    const p = this.queue.then(fn);
    this.queue = p.then(() => undefined, () => undefined);
    return p;
  }

  private enqueue(job: Job): Promise<RecordOutcome> {
    const gen = this.gen;
    this.pending++;
    return this.run(async () => {
      try {
        return await this.process(job, gen);
      } catch (e) {
        // process() łapie własne błędy; to tylko zabezpieczenie kolejki.
        this.writeErrors++;
        this.log("routines.history-write-failed", { code: codeOf(e) });
        return { ok: false, cls: "write-failed" } as RecordOutcome;
      } finally {
        this.pending--;
      }
    });
  }

  private dropBuffered(): void {
    const buffered = this.startBuffer;
    this.startBuffer = [];
    for (const b of buffered) b.done(this.skip("off"));
  }

  private skip(cls: HistorySkip): RecordOutcome {
    this.skipped[cls] = (this.skipped[cls] ?? 0) + 1;
    return { ok: false, cls };
  }

  private enabledNow(): boolean {
    try { return this.opts.enabled() === true; } catch { return false; }
  }

  private readOnlyNow(): boolean {
    try { return this.opts.readOnly?.() === true; } catch { return true; }
  }

  private excludedNow(projectId: string): boolean {
    try { return this.opts.isExcluded?.(projectId) === true; } catch { return true; }
  }

  private dayKey(at: number): string {
    const d = this.clock.dateOf(at);
    return `${d.y}-${String(d.m).padStart(2, "0")}-${String(d.d).padStart(2, "0")}`;
  }

  // ── Wnętrze: filtry i dopisek ─────────────────────────────────────────────────────────────

  private async process(job: Job, gen: number): Promise<RecordOutcome> {
    // `close()` nie unieważnia przyjętych poleceń — czeka na ich zapis (§3.4); robią to tylko
    // `forget()` i `discardPending()`.
    const stale = () => gen !== this.gen;
    if (stale() || !this.enabledNow()) return this.skip("off");
    if (this.readOnlyNow()) return this.skip("store-newer");
    const { input, at } = job;
    const raw = typeof input.text === "string" ? input.text : "";
    const cwd = typeof input.cwd === "string" ? input.cwd : "";

    // pkt 4: pusty albo względny `cwd`, katalog sędziego/Glauki/detektora (także po realpath i korzeniu)
    if (!cwd || !isAbsolute(cwd)) return this.skip("neutral");
    const res = await this.resolveProject(cwd);
    if (stale() || !this.enabledNow()) return this.skip("off");
    if (!res.ok) return this.skip(res.cls === "not-a-project" ? "not-a-project" : "neutral");
    if (typeof res.real !== "string" || !isAbsolute(res.real) || typeof res.root !== "string" || !isAbsolute(res.root)
      || res.root.length > ROOT_MAX_CHARS || typeof res.projectId !== "string" || !PROJECT_ID_RE.test(res.projectId)) {
      return this.skip("not-a-project");
    }
    const neutral = await this.neutralSet();
    if (stale() || !this.enabledNow()) return this.skip("off");
    if (neutral.some((d) => isInside(res.real, d) || isInside(res.root, d))) return this.skip("neutral");
    // pkt 5
    if (this.excludedNow(res.projectId)) return this.skip("excluded");
    // pkt 6 (R1): pierwsze kwalifikujące się polecenie sesji
    const sid = normSid(input.sid);
    if (sid !== null && this.sids.has(sid)) return this.skip("not-first");
    // pkt 7: tekst trywialny — surowy albo po oczyszczeniu (same znaki sterujące → pusty)
    const text = historyText(raw);
    if (isTrivial(raw) || isTrivial(text)) return this.skip("trivial");
    // pkt 8
    const kind = commandKind(raw).kind;
    if (kind === "shell") return this.skip("shell");
    if (kind === "builtin") return this.skip("builtin");
    // pkt 9 (R6, K0-25b): sprawdzany cały surowy tekst, nie tylko zapisywane 1000 znaków
    if (looksSecret(raw)) return this.skip("secret");
    // pkt 10: doba lokalna wpisu (dla `hook`/`task` = dziś; import liczy doby swoich wiadomości)
    const day = this.dayKey(at);
    if ((this.perDay.get(day) ?? 0) >= HISTORY_DAILY_MAX) return this.skip("flood");

    const src: HistorySrc = (HISTORY_SRCS as readonly string[]).includes(input.src) ? input.src : "hook";
    const entry: HistoryEntry = Object.freeze({
      v: HISTORY_LINE_VERSION, n: this.nextN++, at, src, sid,
      root: res.root, projectId: res.projectId, text, fp: fingerprint(text, res.projectId), cmd: kind === "cmd",
    });
    const rawLine = Buffer.from(JSON.stringify(entry), "utf8");
    try {
      await this.append(rawLine);
    } catch (e) {
      this.writeErrors++;
      this.log("routines.history-write-failed", { code: codeOf(e) });
      return { ok: false, cls: "write-failed" };
    }
    this.lines.push({ raw: rawLine, entry });
    if (sid !== null) this.sids.set(sid, at);
    this.perDay.set(day, (this.perDay.get(day) ?? 0) + 1);
    this.written++;
    return { ok: true, entry };
  }

  private resolveProject(cwd: string): Promise<ProjectResolution> {
    let p: Promise<ProjectResolution>;
    try { p = this.opts.resolveProject(cwd); } catch { return Promise.resolve(NEUTRAL); }
    if (!p || typeof (p as Promise<ProjectResolution>).then !== "function") return Promise.resolve(NEUTRAL);
    return withTimeout(p, this.opts.resolveTimeoutMs ?? HISTORY_RESOLVE_TIMEOUT_MS, NEUTRAL)
      .then((r) => (isRecord(r) && (r.ok === true || r.ok === false) ? r : NEUTRAL));
  }

  /** Katalogi neutralne (pkt 4) w postaci podanej i po `realpath` (pamięć tylko udanych odczytów —
   *  katalog sędziego powstaje leniwie). */
  private async neutralSet(): Promise<string[]> {
    let dirs: readonly (string | null | undefined)[] = [];
    try { dirs = this.opts.neutralDirs?.() ?? []; } catch { dirs = []; }
    const out = new Set<string>();
    for (const d of dirs) {
      if (typeof d !== "string" || !isAbsolute(d)) continue;
      const abs = resolve(d);
      out.add(abs);
      let real = this.realDirs.get(abs);
      if (real === undefined) {
        try {
          real = await fsRealpath(abs);
          if (this.realDirs.size >= 32) this.realDirs.clear();
          this.realDirs.set(abs, real);
        } catch { real = undefined; }
      }
      if (real) out.add(real);
    }
    return [...out];
  }

  private ensureDir(): Promise<void> {
    this.dirReady ??= mkdir(dirname(this.file), { recursive: true, mode: 0o700 }).then(() => undefined)
      .catch((e) => { this.dirReady = null; throw e; });
    return this.dirReady;
  }

  private async append(rawLine: Buffer): Promise<void> {
    await this.ensureDir();
    const fh = await open(this.file, fsConstants.O_WRONLY | fsConstants.O_APPEND | fsConstants.O_CREAT | fsConstants.O_NOFOLLOW, 0o600);
    try {
      if (!this.chmodDone) { await fh.chmod(0o600); this.chmodDone = true; }
      const data = this.needsNewline ? Buffer.concat([NL_BUF, rawLine, NL_BUF]) : Buffer.concat([rawLine, NL_BUF]);
      await fh.writeFile(data);
      this.needsNewline = false;
    } finally {
      await fh.close();
    }
  }

  // ── Wnętrze: odczyt ───────────────────────────────────────────────────────────────────────

  private async readFile(): Promise<void> {
    let fh: FileHandle;
    try {
      fh = await open(this.file, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW);
    } catch (e) {
      if ((e as { code?: string })?.code !== "ENOENT") {
        this.loadFailed = true;
        this.log("routines.history-load-failed", { code: codeOf(e) });
      }
      this.applyFloor(0);
      return;
    }
    let buf: Buffer;
    try {
      const st = await fh.stat();
      if (!st.isFile()) throw Object.assign(new Error("not a file"), { code: "ENOTFILE" });
      if (st.size > HISTORY_MAX_BYTES) {
        // Ostatnie 3 MB + bajt przed nimi: jeśli to `\n`, pierwsza linia ogona jest cała.
        const want = HISTORY_MAX_BYTES + 1;
        const tail = Buffer.alloc(want);
        const { bytesRead } = await fh.read(tail, 0, want, st.size - want);
        const got = tail.subarray(0, bytesRead);
        const nl = got.indexOf(NL);
        buf = nl < 0 ? Buffer.alloc(0) : got.subarray(nl + 1);
        this.truncated = true;
        this.dirty = true;
      } else {
        buf = await fh.readFile();
      }
    } catch (e) {
      this.loadFailed = true;
      this.log("routines.history-load-failed", { code: codeOf(e) });
      this.applyFloor(0);
      return;
    } finally {
      await fh.close().catch(() => undefined);
    }

    let maxN = 0;
    let start = 0;
    const lines: Line[] = [];
    while (start < buf.length) {
      let end = buf.indexOf(NL, start);
      const last = end < 0;
      if (last) end = buf.length;
      const slice = buf.subarray(start, end);
      start = end + 1;
      if (slice.length === 0) { this.dirty = true; continue; }
      if (last) this.needsNewline = true; // plik bez `\n` na końcu: ostatni zapis ucięty albo cudzy
      let obj: unknown;
      try { obj = JSON.parse(slice.toString("utf8")); } catch { this.corrupt(); continue; }
      if (isNewerLine(obj)) {
        lines.push({ raw: Buffer.from(slice), entry: null });
        if (typeof obj.n === "number" && Number.isSafeInteger(obj.n) && obj.n > maxN) maxN = obj.n;
        if (last) this.dirty = true;
        continue;
      }
      const entry = parseHistoryEntry(obj);
      if (!entry) { this.corrupt(); continue; }
      lines.push({ raw: Buffer.from(slice), entry });
      if (entry.n > maxN) maxN = entry.n;
      if (last) this.dirty = true;
    }
    this.lines = lines;
    this.rebuildIndexes();
    this.applyFloor(maxN);
    const s = this.stats();
    this.log("routines.history-load", { entries: s.entries, unknown: s.unknownLines, corrupt: this.corruptLines, truncated: this.truncated });
  }

  private corrupt(): void {
    this.corruptLines++;
    this.dirty = true;
  }

  private applyFloor(maxN: number): void {
    let floor = 1;
    try {
      const m = this.opts.minNextN?.();
      if (typeof m === "number" && Number.isSafeInteger(m) && m > floor) floor = m;
    } catch { /* bez dolnej granicy */ }
    this.nextN = Math.max(this.nextN, maxN + 1, floor);
  }

  private rebuildIndexes(): void {
    this.sids.clear();
    this.perDay.clear();
    for (const l of this.lines) {
      const e = l.entry;
      if (!e) continue;
      if (e.sid !== null) this.sids.set(e.sid, Math.max(this.sids.get(e.sid) ?? 0, e.at));
      const day = this.dayKey(e.at);
      this.perDay.set(day, (this.perDay.get(day) ?? 0) + 1);
    }
  }

  // ── Wnętrze: kompakcja i przepisanie ──────────────────────────────────────────────────────

  private async doCompact(): Promise<CompactResult> {
    if (!this.loaded) return { written: false, removed: 0, removedUnknown: 0, reason: "not-loaded" };
    if (this.loadFailed) return { written: false, removed: 0, removedUnknown: 0, reason: "load-failed" };
    if (this.readOnlyNow()) return { written: false, removed: 0, removedUnknown: 0, reason: "store-newer" };
    const now = this.now();
    this.lastCompactAt = now;
    const cutoff = now - HISTORY_RETENTION_MS;

    // Wiek i wykluczenie.
    const drop = new Set<Line>();
    const known: Line[] = [];
    for (const l of this.lines) {
      if (!l.entry) continue;
      if (l.entry.at < cutoff || this.excludedNow(l.entry.projectId)) drop.add(l);
      else known.push(l);
    }
    // Limit 3000: najstarsze po `at` (przy remisie niższe `n`).
    if (known.length > HISTORY_MAX_ENTRIES) {
      const byAge = [...known].sort((a, b) => (a.entry!.at - b.entry!.at) || (a.entry!.n - b.entry!.n));
      for (const l of byAge.slice(0, known.length - HISTORY_MAX_ENTRIES)) drop.add(l);
    }
    let kept = this.lines.filter((l) => !drop.has(l));
    // Limit bajtów (wiersze nowszej wersji też się liczą): od najstarszych w kolejności pliku.
    let bytes = kept.reduce((s, l) => s + l.raw.length + 1, 0);
    let cut = 0;
    while (bytes > HISTORY_MAX_BYTES && cut < kept.length) { bytes -= kept[cut].raw.length + 1; cut++; }
    let removedUnknown = 0;
    for (const l of kept.slice(0, cut)) { if (!l.entry) removedUnknown++; }
    kept = kept.slice(cut);
    const removed = this.lines.length - kept.length - removedUnknown;

    if (removed === 0 && removedUnknown === 0 && !this.dirty && !this.needsNewline) {
      return { written: false, removed: 0, removedUnknown: 0, reason: "unchanged" };
    }
    this.lines = kept;
    this.rebuildIndexes();
    this.dirty = true; // zostaje, dopóki zapis się nie uda
    const err = await this.rewrite();
    this.log("routines.history-compact", { kept: kept.length, removed, removedUnknown, ok: err === null });
    return err === null ? { written: true, removed, removedUnknown } : { written: false, removed, removedUnknown, reason: err };
  }

  /** Plik z pamięci: tmp (0600, `O_NOFOLLOW`) + rename. `null` = sukces, inaczej klasa błędu. */
  private async rewrite(): Promise<string | null> {
    const tmp = `${this.file}.${process.pid}.tmp`;
    try {
      await this.ensureDir();
      const parts: Buffer[] = [];
      for (const l of this.lines) { parts.push(l.raw, NL_BUF); }
      const fh = await open(tmp, fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_TRUNC | fsConstants.O_NOFOLLOW, 0o600);
      try {
        await fh.chmod(0o600);
        await fh.writeFile(Buffer.concat(parts));
        await fh.datasync();
      } finally {
        await fh.close();
      }
      await rename(tmp, this.file);
      this.dirty = false;
      this.needsNewline = false;
      this.chmodDone = true;
      return null;
    } catch (e) {
      await unlink(tmp).catch(() => undefined);
      this.writeErrors++;
      const code = codeOf(e);
      this.log("routines.history-compact-failed", { code });
      return code;
    }
  }
}
