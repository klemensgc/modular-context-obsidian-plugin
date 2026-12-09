/** Magazyn zadań `POST /api/tasks` — `<dir>/tasks.json` (spec D1 v2 §5.1, §5.7–5.8; K0-17, K0-17a, K0-17b,
 *  K0-28, K0-28a).
 *
 *  Plik (0600): `{version: 1, tasks: TaskRec[], …klucze nieznane tej wersji}`. Jeden pisarz — demon (lock
 *  `dockd.lock`). `TaskRunner` (WP1-D5/D6) zmienia rekordy wyłącznie metodami magazynu, które pilnują
 *  niezmienników cyklu życia (spec §5.7):
 *    - rekord aktywny (`starting|running|waiting`) ⇔ ostatni przebieg `runs[]` bez `endedAt` ⇔ rekord bez
 *      `endedAt`; stan końcowy (`done|failed|stopped|lost`) nadaje tylko `endRun()`, nowy przebieg
 *      („Kontynuuj”, `--resume <sid>`, K0-20) otwiera tylko `beginRun()`;
 *    - `id` pasuje do TASK_ID_RE (`t_` + 8 hex, K0-17b), `sid` do SID_RE, `clientId` do CLIENT_ID_RE,
 *      `projectId` do PROJECT_ID_RE, `shot.name` do CAPTURE_NAME_RE (bez `.png`, K0-21a);
 *      `source ∈ board|voice|routine`, a `routineId` (`rt_` + 12 hex, spec D2 v2 §5) jest obecny wtedy
 *      i tylko wtedy, gdy `source === "routine"` (K0-17a, K0-28);
 *    - po utworzeniu nie zmieniają się `id, clientId, sid, projectId, prompt, source, routineId, shot,
 *      createdAt` (polecenia „Kontynuuj” nie są zapisywane, spec §5.8);
 *    - `errorClass` i `hint` to klasy (TASK_CLASS_RE), nigdy tekst — raport diagnostyczny liczy klasy (K0-32).
 *
 *  Zapis: odroczony o TASK_STORE_PERSIST_DELAY_MS (zmiany w oknie dołączają do jednego zapisu), atomowy
 *  (plik tymczasowy obok → rename), 0600. Nieznane pola korzenia, rekordu, przebiegu i `shot` przechodzą
 *  przez odczyt i zapis bez zmian (nowsza aplikacja w tej samej wersji formatu nie traci danych); wołający
 *  ich nie widzi — typy `TaskRec`/`TaskRun` mają wyłącznie pola znane.
 *
 *  `load()` jest defensywny i nigdy nie rzuca:
 *    - brak pliku → pusto;
 *    - nieczytelny JSON, korzeń nie-obiekt, `version` inna niż liczba całkowita ≥ 1, `tasks` nie-tablica,
 *      nie-plik, plik > TASK_STORE_MAX_FILE_BYTES albo błąd odczytu → `tasks.json.bad-<ts>` i pusto (gdy
 *      nawet zmiana nazwy się nie uda → tylko odczyt `unreadable`, żeby nie nadpisać pliku);
 *    - `version` > 1 (nowsza aplikacja) → tylko odczyt `newer-version`: rekordy zgodne z v1 widoczne,
 *      zmiany wyłącznie w pamięci, plik nietknięty bajt w bajt;
 *    - rekord bez poprawnych pól wymaganych albo z powtórzonym `id` → pominięty; zła wartość pola
 *      opcjonalnego → pole pominięte; w obu przypadkach oryginał najpierw trafia w kopii do
 *      `tasks.json.bad-<ts>` (nic nie ginie po cichu), a plik jest zapisywany od nowa;
 *    - rekordy `starting|running|waiting` (demon padł albo został zabity) → `lost`; ich kopie oddaje
 *      `load()`, żeby runner sprawdził sieroty po `osPid` i `sid` (D1-23);
 *    - retencja: zakończone rekordy bez aktywności od TASK_STORE_TTL_MS (180 dni) znikają; ponad
 *      TASK_STORE_MAX_RECORDS (500) — najdawniej aktywne zakończone pierwsze; rekordy aktywne nigdy.
 *
 *  Poufność (spec §5.8, K0-32): plik niesie treść pierwszego polecenia, więc `list()` oddaje rekordy bez
 *  `prompt` (pełny rekord tylko `get()`/`active()`); logi niosą wyłącznie liczby i klasy błędów — nigdy
 *  treść, tytuł, etykietę, identyfikator ani ścieżkę. Tylko asynchroniczne fs (zapadka `sync-spawn.test.ts`). */
import { randomBytes } from "node:crypto";
import { chmod, copyFile, lstat, mkdir, readFile, rename, stat, unlink, writeFile } from "node:fs/promises";
import { constants as fsConstants } from "node:fs";
import { dirname, isAbsolute } from "node:path";
import {
  CAPTURE_NAME_RE, CLIENT_ID_RE, COMMANDER_MAX_MESSAGE, PROJECT_ID_RE, SID_RE, TASK_ID_RE,
} from "@mc/shared/src/dock/text-rules";
import { errorClass, type LogFields } from "../logger";

/** Wersja formatu `tasks.json` (D1-44). Plik z wyższą = nowsza aplikacja → tylko odczyt. */
export const TASKS_FILE_VERSION = 1;
/** Najwięcej rekordów w pliku (spec §5.1). */
export const TASK_STORE_MAX_RECORDS = 500;
/** Retencja rekordu zakończonego, liczona od ostatniej aktywności (spec §5.1: 180 dni). */
export const TASK_STORE_TTL_MS = 180 * 24 * 3_600_000;
/** Odroczenie zapisu po pierwszej zmianie (spec §5.1: 2 s). */
export const TASK_STORE_PERSIST_DELAY_MS = 2_000;
/** Plik większy niż to jest traktowany jako uszkodzony. 500 rekordów z poleceniem 4000 znaków po 4 B
 *  to ~8 MB, więc limit nie odcina pliku zapisanego przez tę wersję. */
export const TASK_STORE_MAX_FILE_BYTES = 16 * 1024 * 1024;
/** Najwięcej przebiegów na rekord; przy przekroczeniu znikają najstarsze (podsumowanie zostaje w rekordzie). */
export const TASK_RUNS_MAX = 100;
/** `resultHead` ≤ 160 znaków (spec §5.4), w punktach kodowych; dłuższy jest przycinany przez magazyn. */
export const TASK_RESULT_HEAD_MAX = 160;
/** Treść polecenia: te same granice co prompt Glauki (`validCommanderPrompt`, spec §5.2). */
export const TASK_PROMPT_MAX = COMMANDER_MAX_MESSAGE;
/** Tytuł w rekordzie (z `taskTitleOf` ≤ 48 albo tytuł rutyny); górna granica tylko przeciw śmieciom. */
export const TASK_TITLE_STORE_MAX = 200;
/** Etykieta projektu (nazwa katalogu albo `rodzic/nazwa`, spec §5.9). */
export const TASK_LABEL_MAX = 256;
/** Klasa błędu / wskazówki: `exit-1`, `signal-SIGTERM`, `no-answer`, `folder-denied`, `bridge-503`… */
export const TASK_CLASS_RE = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/;
/** Identyfikator rutyny (spec D2 v2 §5: `rt_` + 12 hex z `randomBytes(6)`). */
const ROUTINE_ID_RE = /^rt_[0-9a-f]{12}$/;
/** `system/init.claude_code_version`, np. `2.1.310`. */
const CLAUDE_VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z.+_-]{0,63}$/;
/** Nazwa modelu z `system/init` (drukowalne ASCII bez spacji). */
const MODEL_RE = /^[\x21-\x7e]{1,128}$/;
const PATH_MAX = 4096;
const OSPID_MAX = 0x7fffffff;

export const TASK_ACTIVE_STATUSES = ["starting", "running", "waiting"] as const;
export const TASK_END_STATUSES = ["done", "failed", "stopped", "lost"] as const;
export type TaskActiveStatus = (typeof TASK_ACTIVE_STATUSES)[number];
export type TaskEndStatus = (typeof TASK_END_STATUSES)[number];
export type TaskStatus = TaskActiveStatus | TaskEndStatus;
/** Cykl życia spec §5.7. */
export const TASK_STATUSES: readonly TaskStatus[] = [...TASK_ACTIVE_STATUSES, ...TASK_END_STATUSES];
/** `TaskRec.source` (K0-17, K0-28: trzecia wartość `routine`). */
export const TASK_SOURCES = ["board", "voice", "routine"] as const;
export type TaskSource = (typeof TASK_SOURCES)[number];
/** Tryb uprawnień zadania (D1-19; `bypassPermissions` niedostępny w v1). */
export const TASK_MODES = ["default", "acceptEdits", "plan"] as const;
export type TaskMode = (typeof TASK_MODES)[number];

export function isTaskActive(status: TaskStatus): status is TaskActiveStatus {
  return (TASK_ACTIVE_STATUSES as readonly string[]).includes(status);
}

/** Zrzut dołączony do pierwszego przebiegu (K0-21a: `name` bez rozszerzenia). */
export interface TaskShot { name: string; bytes: number }

/** Jedno uruchomienie procesu `claude -p` (start albo „Kontynuuj”), spec §5.8. */
export interface TaskRun {
  startedAt: number;
  endedAt?: number;
  /** `true` = „Kontynuuj” (`--resume <sid>`). */
  resume: boolean;
  status: TaskStatus;
  errorClass?: string;
  costUsd?: number;
  durationMs?: number;
  turns?: number;
}

/** Rekord zadania (spec D1 v2 §5.8). `model` z `system/init` (spec §5.4). */
export interface TaskRec {
  id: string;
  clientId: string;
  sid: string;
  projectId: string;
  projectLabel: string;
  title: string;
  /** Treść pierwszego polecenia (bez dopisku o zrzucie); poza `list()`, logami i audytem. */
  prompt: string;
  source: TaskSource;
  routineId?: string;
  mode: TaskMode;
  shot?: TaskShot;
  status: TaskStatus;
  /** Przyjęcie `POST /api/tasks` (ms od epoki). */
  createdAt: number;
  /** Pierwszy `system/init` (proces naprawdę ruszył). */
  startedAt?: number;
  /** Koniec ostatniego przebiegu; brak = zadanie aktywne. */
  endedAt?: number;
  runs: TaskRun[];
  resultHead?: string;
  errorClass?: string;
  /** Numer procesu ostatniego przebiegu (K0-28a: `osPid`, nie `pid`). */
  osPid?: number;
  cwdSeen?: string;
  claudeVersion?: string;
  model?: string;
  hint?: string;
}

/** Rekord bez treści polecenia (`POST /api/tasks/list`, spec §7.5). */
export type TaskSummary = Omit<TaskRec, "prompt">;

/** Wejście `create()`: pola ustalane przy przyjęciu zadania; `status`, `createdAt` i pierwszy przebieg
 *  nadaje magazyn. Brak `id` → `newId()`. */
export interface TaskCreateInput {
  id?: string;
  clientId: string;
  sid: string;
  projectId: string;
  projectLabel: string;
  title: string;
  prompt: string;
  source: TaskSource;
  routineId?: string;
  mode: TaskMode;
  shot?: TaskShot;
}

/** Zmiana w trakcie przebiegu. `status` tylko aktywny (stan końcowy: `endRun`); klucz obecny z wartością
 *  `undefined` usuwa pole opcjonalne. */
export interface TaskPatch {
  status?: TaskActiveStatus;
  startedAt?: number;
  projectLabel?: string;
  title?: string;
  mode?: TaskMode;
  resultHead?: string;
  osPid?: number;
  cwdSeen?: string;
  claudeVersion?: string;
  model?: string;
  hint?: string;
}

/** Zakończenie przebiegu: stan końcowy i dane z `result` (spec §5.4). Brak `errorClass` czyści klasę rekordu. */
export interface TaskEnd {
  status: TaskEndStatus;
  errorClass?: string;
  costUsd?: number;
  durationMs?: number;
  turns?: number;
  resultHead?: string;
}

export interface TaskListOptions {
  /** Domyślnie 50, najwyżej TASK_STORE_MAX_RECORDS. */
  limit?: number;
  /** Tylko rekordy z `createdAt` < `before` (stronicowanie). */
  before?: number;
  /** Najwyżej jeden rekord: najnowszy z tym `clientId` (D1-38, K0-17). */
  clientId?: string;
}

/** Powód trybu tylko do odczytu: plik z nowszej wersji albo plik, którego nie dało się ani przeczytać, ani odsunąć. */
export type TaskStoreReadOnly = "newer-version" | "unreadable";

export interface TaskStoreLoad {
  /** Kopie rekordów, które przy starcie były aktywne i dostały `lost` (do sprawdzenia sierot, D1-23). */
  lost: TaskRec[];
  /** Liczba rekordów po odczycie i retencji. */
  records: number;
  readOnly: TaskStoreReadOnly | null;
}

export interface TaskStoreOptions {
  now?: () => number;
  persistDelayMs?: number;
  /** Logger (`DockLogger.log`); dostaje wyłącznie liczby i klasy. */
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy: niższy limit rekordów. */
  maxRecords?: number;
  /** Tylko testy: inna retencja. */
  ttlMs?: number;
}

export type TaskStoreErrorCode =
  | "bad-record" | "duplicate-id" | "duplicate-sid" | "unknown-task" | "task-running" | "not-running" | "not-loaded";

/** Błąd wywołania magazynu. Komunikat niesie kod i nazwę pola, nigdy wartość. */
export class TaskStoreError extends Error {
  constructor(readonly code: TaskStoreErrorCode, readonly field: string | null = null) {
    super(field ? `${code} (${field})` : code);
    this.name = "TaskStoreError";
  }
}

// ── Walidacja ──

type Obj = Record<string, unknown>;
type Check = (v: unknown) => boolean;

const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const isTime: Check = (v) => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
const isClass: Check = (v) => typeof v === "string" && TASK_CLASS_RE.test(v);
const matches = (re: RegExp): Check => (v) => typeof v === "string" && re.test(v);
const isText = (max: number): Check => (v) => typeof v === "string" && v.length <= max && !v.includes("\0");
const oneOf = (list: readonly string[]): Check => (v) => typeof v === "string" && list.includes(v);

const RECORD_REQUIRED = new Map<string, Check>([
  ["id", matches(TASK_ID_RE)],
  ["clientId", matches(CLIENT_ID_RE)],
  ["sid", matches(SID_RE)],
  ["projectId", matches(PROJECT_ID_RE)],
  ["projectLabel", isText(TASK_LABEL_MAX)],
  ["title", isText(TASK_TITLE_STORE_MAX)],
  ["prompt", (v) => typeof v === "string" && v.length > 0 && v.length <= TASK_PROMPT_MAX],
  ["source", oneOf(TASK_SOURCES)],
  ["mode", oneOf(TASK_MODES)],
  ["status", oneOf(TASK_STATUSES)],
  ["createdAt", isTime],
]);
const RECORD_OPTIONAL = new Map<string, Check>([
  ["routineId", matches(ROUTINE_ID_RE)],
  ["startedAt", isTime],
  ["endedAt", isTime],
  ["resultHead", (v) => typeof v === "string"],
  ["errorClass", isClass],
  ["osPid", (v) => typeof v === "number" && Number.isSafeInteger(v) && v > 0 && v <= OSPID_MAX],
  ["cwdSeen", (v) => typeof v === "string" && v.length <= PATH_MAX && isAbsolute(v) && !v.includes("\0")],
  ["claudeVersion", matches(CLAUDE_VERSION_RE)],
  ["model", matches(MODEL_RE)],
  ["hint", isClass],
]);
const RUN_REQUIRED = new Map<string, Check>([
  ["startedAt", isTime],
  ["resume", (v) => typeof v === "boolean"],
  ["status", oneOf(TASK_STATUSES)],
]);
const RUN_OPTIONAL = new Map<string, Check>([
  ["endedAt", isTime],
  ["errorClass", isClass],
  ["costUsd", (v) => typeof v === "number" && Number.isFinite(v) && v >= 0],
  ["durationMs", isTime],
  ["turns", isTime],
]);
const SHOT_REQUIRED = new Map<string, Check>([
  ["name", matches(CAPTURE_NAME_RE)],
  ["bytes", isTime],
]);

/** Kolejność pól rekordu na dysku (spec §5.8), potem `model`; nieznane pola na końcu. */
const RECORD_KEY_ORDER = [
  "id", "clientId", "sid", "projectId", "projectLabel", "title", "prompt", "source", "routineId", "mode", "shot",
  "status", "createdAt", "startedAt", "endedAt", "runs", "resultHead", "errorClass", "osPid", "cwdSeen",
  "claudeVersion", "model", "hint",
] as const;
const RUN_KEY_ORDER = ["startedAt", "endedAt", "resume", "status", "errorClass", "costUsd", "durationMs", "turns"] as const;
const PATCH_KEYS = new Set<string>([
  "status", "startedAt", "projectLabel", "title", "mode", "resultHead", "osPid", "cwdSeen", "claudeVersion", "model", "hint",
]);

/** Rekord w pamięci: znane pola osobno, nieznane osobno (zapisywane z powrotem bez zmian). */
interface Entry {
  rec: TaskRec;
  extra: Obj;
  /** Nieznane pola przebiegów, indeks jak `rec.runs`. */
  runExtra: Obj[];
  shotExtra: Obj;
}

type Parsed<T> = { ok: true; value: T; extra: Obj; dropped: number } | { ok: false; field: string };

/** Obiekt o polach wymaganych/opcjonalnych. `strict` (wejście wywołującego): każde odstępstwo = błąd;
 *  bez `strict` (plik): zła wartość pola opcjonalnego → pominięte (`dropped`), nieznane pole → `extra`.
 *  `skip` to pola obsługiwane przez wołającego. Klucz `__proto__` z pliku jest zawsze pomijany. */
function parseObject(raw: unknown, required: Map<string, Check>, optional: Map<string, Check>, strict: boolean,
  skip: readonly string[] = []): Parsed<Obj> {
  if (!isObj(raw)) return { ok: false, field: "object" };
  const value: Obj = {};
  const extra: Obj = {};
  let dropped = 0;
  for (const [key, check] of required) {
    if (!check(raw[key])) return { ok: false, field: key };
    value[key] = raw[key];
  }
  for (const [key, v] of Object.entries(raw)) {
    if (required.has(key) || skip.includes(key) || v === undefined) continue;
    const check = optional.get(key);
    if (key === "__proto__") { if (strict) return { ok: false, field: key }; dropped++; continue; }
    if (!check) {
      if (strict) return { ok: false, field: key };
      extra[key] = v;
      continue;
    }
    if (check(v)) value[key] = v;
    else if (strict) return { ok: false, field: key };
    else dropped++;
  }
  return { ok: true, value, extra, dropped };
}

function clipHead(text: string): string {
  const cps = Array.from(text);
  return cps.length <= TASK_RESULT_HEAD_MAX ? text : cps.slice(0, TASK_RESULT_HEAD_MAX).join("");
}

function parseEntry(raw: unknown, strict: boolean): { ok: true; entry: Entry; dropped: number } | { ok: false; field: string } {
  const top = parseObject(raw, RECORD_REQUIRED, RECORD_OPTIONAL, strict, ["runs", "shot"]);
  if (!top.ok) return top;
  const value = top.value;
  let dropped = top.dropped;
  // routineId ⇔ source "routine" (K0-17a, K0-28).
  if (value.source === "routine") {
    if (value.routineId === undefined) return { ok: false, field: "routineId" };
  } else if (value.routineId !== undefined) {
    if (strict) return { ok: false, field: "routineId" };
    delete value.routineId;
    dropped++;
  }
  if (typeof value.resultHead === "string") value.resultHead = clipHead(value.resultHead);
  const src = raw as Obj;
  let shotExtra: Obj = {};
  if (src.shot !== undefined && src.shot !== null) {
    const shot = parseObject(src.shot, SHOT_REQUIRED, new Map(), strict);
    if (shot.ok) { value.shot = shot.value; shotExtra = shot.extra; dropped += shot.dropped; }
    else if (strict) return { ok: false, field: "shot" };
    else dropped++;
  } else if (src.shot === null && strict) return { ok: false, field: "shot" };
  else if (src.shot === null) dropped++;
  if (!Array.isArray(src.runs)) return { ok: false, field: "runs" };
  const runs: Obj[] = [];
  const runExtra: Obj[] = [];
  for (const r of src.runs) {
    const run = parseObject(r, RUN_REQUIRED, RUN_OPTIONAL, strict);
    if (!run.ok) {
      if (strict) return { ok: false, field: "runs" };
      dropped++;
      continue;
    }
    runs.push(run.value);
    runExtra.push(run.extra);
    dropped += run.dropped;
  }
  if (runs.length > TASK_RUNS_MAX) {
    if (strict) return { ok: false, field: "runs" };
    runs.splice(0, runs.length - TASK_RUNS_MAX);
    runExtra.splice(0, runExtra.length - TASK_RUNS_MAX);
  }
  value.runs = runs;
  return { ok: true, entry: { rec: value as unknown as TaskRec, extra: top.extra, runExtra, shotExtra }, dropped };
}

/** Pola znane w stałej kolejności, potem nieznane. Zbiory są rozłączne z konstrukcji (`parseObject` wkłada
 *  do `extra` tylko klucze spoza `order`), więc bez sprawdzania `in` — ono widzi też prototyp
 *  (`constructor`, `toString`) i zgubiłoby takie nieznane pole. */
function ordered(value: Obj, order: readonly string[], extra: Obj): Obj {
  const out: Obj = {};
  for (const key of order) if (value[key] !== undefined) out[key] = value[key];
  for (const [key, v] of Object.entries(extra)) out[key] = v;
  return out;
}

function toDisk(e: Entry): Obj {
  const rec = e.rec as unknown as Obj;
  const value: Obj = { ...rec };
  value.runs = e.rec.runs.map((run, i) => ordered(run as unknown as Obj, RUN_KEY_ORDER, e.runExtra[i] ?? {}));
  if (e.rec.shot) value.shot = ordered(e.rec.shot as unknown as Obj, ["name", "bytes"], e.shotExtra);
  return ordered(value, RECORD_KEY_ORDER, e.extra);
}

const copy = <T>(v: T): T => structuredClone(v);

function summaryOf(rec: TaskRec): TaskSummary {
  const { prompt: _prompt, ...rest } = copy(rec);
  return rest;
}

/** Ostatnia aktywność rekordu: retencja i limit liczą od niej (wznowione stare zadanie zostaje). */
function lastActivity(rec: TaskRec): number {
  let t = Math.max(rec.createdAt, rec.startedAt ?? 0, rec.endedAt ?? 0);
  for (const run of rec.runs) t = Math.max(t, run.startedAt, run.endedAt ?? 0);
  return t;
}

const lastRun = (rec: TaskRec): TaskRun | undefined => rec.runs[rec.runs.length - 1];

// ── Magazyn ──

export class TaskStore {
  private entries: Entry[] = [];
  private readonly byId = new Map<string, Entry>();
  private rootExtra: Obj = {};
  private ro: TaskStoreReadOnly | null = null;
  private roLogged = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private dirty = false;
  private writing: Promise<void> | null = null;
  private closed = false;
  /** `load()` zakończony: dopiero wtedy wolno zmieniać rekordy (inaczej zapis nadpisałby plik pustym stanem). */
  private loaded = false;
  private readonly now: () => number;
  private readonly persistDelayMs: number;
  private readonly log: (event: string, fields?: LogFields) => void;
  private readonly maxRecords: number;
  private readonly ttlMs: number;

  constructor(readonly file: string, opts: TaskStoreOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.persistDelayMs = Math.max(0, opts.persistDelayMs ?? TASK_STORE_PERSIST_DELAY_MS);
    this.log = opts.log ?? (() => undefined);
    this.maxRecords = Math.max(1, Math.floor(opts.maxRecords ?? TASK_STORE_MAX_RECORDS));
    this.ttlMs = Math.max(0, opts.ttlMs ?? TASK_STORE_TTL_MS);
  }

  /** Powód trybu tylko do odczytu (zapisy pomijane, zmiany tylko w pamięci); `null` = zwykły tryb. */
  get readOnly(): TaskStoreReadOnly | null { return this.ro; }
  get size(): number { return this.entries.length; }

  /** Odczyt z dysku (zastępuje stan w pamięci; wołać raz, przed pierwszą zmianą — zmiany przed nim
   *  rzucają `not-loaded`). Nigdy nie rzuca. */
  async load(): Promise<TaskStoreLoad> {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
    this.entries = [];
    this.byId.clear();
    this.rootExtra = {};
    this.ro = null;
    this.roLogged = false;
    this.dirty = false;
    const now = this.now();
    const text = await this.readDisk(now);
    const lost: TaskRec[] = [];
    if (text !== null) {
      const root = await this.parseRoot(text, now);
      if (root) await this.takeRecords(root, now);
      for (const e of this.entries) {
        if (!isTaskActive(e.rec.status)) continue;
        markLost(e.rec, now);
        lost.push(copy(e.rec));
      }
      if (lost.length) { this.dirty = true; this.log("tasks.lost", { count: lost.length }); }
      if (this.prune(now)) this.dirty = true;
    }
    this.loaded = true;
    if (this.dirty) { this.dirty = false; this.touch(); }
    return { lost, records: this.entries.length, readOnly: this.ro };
  }

  /** Nowy identyfikator `t_` + 8 hex (K0-17b), różny od identyfikatorów w magazynie. */
  newId(): string {
    for (;;) {
      const id = `t_${randomBytes(4).toString("hex")}`;
      if (!this.byId.has(id)) return id;
    }
  }

  /** Nowe zadanie: `status: "starting"`, `createdAt = now`, pierwszy przebieg `{resume:false}`. */
  create(input: TaskCreateInput): TaskRec {
    this.requireLoaded();
    const now = this.now();
    const raw: Obj = { ...(input as unknown as Obj) };
    for (const key of ["status", "createdAt", "runs", "startedAt", "endedAt"]) {
      if (raw[key] !== undefined) throw new TaskStoreError("bad-record", key);
    }
    raw.id = input.id ?? this.newId();
    raw.status = "starting";
    raw.createdAt = now;
    raw.runs = [{ startedAt: now, resume: false, status: "starting" }];
    const parsed = parseEntry(raw, true);
    if (!parsed.ok) throw new TaskStoreError("bad-record", parsed.field);
    const entry = parsed.entry;
    if (this.byId.has(entry.rec.id)) throw new TaskStoreError("duplicate-id");
    if (this.entries.some((e) => e.rec.sid === entry.rec.sid)) throw new TaskStoreError("duplicate-sid");
    this.entries.push(entry);
    this.byId.set(entry.rec.id, entry);
    this.prune(now);
    this.touch();
    return copy(entry.rec);
  }

  /** Zmiana pól przebiegu (`TaskPatch`); `status` zmienia też status otwartego przebiegu. */
  update(id: string, patch: TaskPatch): TaskRec {
    const e = this.entry(id);
    const next: Obj = { ...(e.rec as unknown as Obj) };
    for (const [key, v] of Object.entries(patch as Obj)) {
      if (!PATCH_KEYS.has(key)) throw new TaskStoreError("bad-record", key);
      if (v === undefined) {
        if (RECORD_REQUIRED.has(key)) throw new TaskStoreError("bad-record", key);
        delete next[key];
      } else next[key] = v;
    }
    if (patch.status !== undefined) {
      if (!(TASK_ACTIVE_STATUSES as readonly unknown[]).includes(patch.status)) throw new TaskStoreError("bad-record", "status");
      if (!isTaskActive(e.rec.status)) throw new TaskStoreError("not-running");
    }
    // Walidacja samych pól znanych (nieznane pola rekordu zostają w `e.extra` bez zmian).
    const parsed = parseEntry(toDisk({ rec: next as unknown as TaskRec, extra: {}, runExtra: [], shotExtra: {} }), true);
    if (!parsed.ok) throw new TaskStoreError("bad-record", parsed.field);
    const rec = parsed.entry.rec;
    const run = lastRun(rec);
    if (patch.status !== undefined && run && run.endedAt === undefined) run.status = patch.status;
    e.rec = rec;
    this.touch();
    return copy(rec);
  }

  /** „Kontynuuj” (`--resume <sid>`, K0-20): nowy przebieg `{resume:true}` na zakończonym rekordzie;
   *  rekord wraca do `starting`, traci `endedAt` i `errorClass`. Aktywny rekord → `task-running`. */
  beginRun(id: string): TaskRec {
    const e = this.entry(id);
    if (isTaskActive(e.rec.status)) throw new TaskStoreError("task-running");
    const now = this.now();
    const rec = e.rec;
    rec.status = "starting";
    delete rec.endedAt;
    delete rec.errorClass;
    rec.runs.push({ startedAt: now, resume: true, status: "starting" });
    e.runExtra.push({});
    if (rec.runs.length > TASK_RUNS_MAX) {
      rec.runs.splice(0, rec.runs.length - TASK_RUNS_MAX);
      e.runExtra.splice(0, e.runExtra.length - TASK_RUNS_MAX);
    }
    this.touch();
    return copy(rec);
  }

  /** Koniec przebiegu: stan końcowy rekordu i przebiegu, `endedAt = now`, dane z `result`. */
  endRun(id: string, end: TaskEnd): TaskRec {
    const e = this.entry(id);
    const check = parseObject(end, new Map([["status", oneOf(TASK_END_STATUSES)]]), new Map<string, Check>([
      ["errorClass", isClass], ["costUsd", RUN_OPTIONAL.get("costUsd")!], ["durationMs", isTime], ["turns", isTime],
      ["resultHead", (v) => typeof v === "string"],
    ]), true);
    if (!check.ok) throw new TaskStoreError("bad-record", check.field);
    if (!isTaskActive(e.rec.status)) throw new TaskStoreError("not-running");
    const now = this.now();
    const rec = e.rec;
    const run = lastRun(rec);
    if (run && run.endedAt === undefined) {
      run.endedAt = now;
      run.status = end.status;
      if (end.errorClass !== undefined) run.errorClass = end.errorClass;
      if (end.costUsd !== undefined) run.costUsd = end.costUsd;
      if (end.durationMs !== undefined) run.durationMs = end.durationMs;
      if (end.turns !== undefined) run.turns = end.turns;
    }
    rec.status = end.status;
    rec.endedAt = now;
    if (end.errorClass !== undefined) rec.errorClass = end.errorClass;
    else delete rec.errorClass;
    if (end.resultHead !== undefined) rec.resultHead = clipHead(end.resultHead);
    this.touch();
    return copy(rec);
  }

  /** Pełny rekord (z `prompt`) albo `null`. Kopia: zmiana wyniku nie zmienia magazynu. */
  get(id: string): TaskRec | null {
    const e = this.byId.get(id);
    return e ? copy(e.rec) : null;
  }

  /** Najnowszy rekord z tym `sid` (jeden rekord na sesję: „Kontynuuj” dokłada przebieg). */
  bySid(sid: string): TaskRec | null {
    const e = this.newest((x) => x.rec.sid === sid);
    return e ? copy(e.rec) : null;
  }

  /** Najnowszy rekord z tym `clientId` (wyszukanie po przekroczeniu czasu, D1-38). */
  byClientId(clientId: string): TaskRec | null {
    const e = this.newest((x) => x.rec.clientId === clientId);
    return e ? copy(e.rec) : null;
  }

  /** Rekordy bez `prompt`, od najnowszego (`createdAt` malejąco). */
  list(opts: TaskListOptions = {}): TaskSummary[] {
    if (opts.clientId !== undefined) {
      const rec = this.byClientId(opts.clientId);
      return rec && (opts.before === undefined || rec.createdAt < opts.before) ? [summaryOf(rec)] : [];
    }
    const limit = Math.min(this.maxRecords, Math.max(1, Math.floor(opts.limit ?? 50)));
    return this.sorted()
      .filter((e) => opts.before === undefined || e.rec.createdAt < opts.before)
      .slice(0, limit)
      .map((e) => summaryOf(e.rec));
  }

  /** Rekordy aktywne (`starting|running|waiting`), pełne, od najnowszego. */
  active(): TaskRec[] {
    return this.sorted().filter((e) => isTaskActive(e.rec.status)).map((e) => copy(e.rec));
  }

  /** Czasy startów przebiegów (także „Kontynuuj”) od `since` włącznie, rosnąco — limit 12/h (spec §5.8). */
  runStartsSince(since: number): number[] {
    const out: number[] = [];
    for (const e of this.entries) for (const run of e.rec.runs) if (run.startedAt >= since) out.push(run.startedAt);
    return out.sort((a, b) => a - b);
  }

  /** Zapis zaległej zmiany od razu (bez czekania na odroczenie). Nie rzuca. */
  flush(): Promise<void> {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
    return this.write();
  }

  /** Zapisuje zaległą zmianę i kończy planowanie zapisów; późniejsze zmiany zostają w pamięci. */
  async close(): Promise<void> {
    this.closed = true;
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
    await this.write();
  }

  // ── wnętrze ──

  private requireLoaded(): void {
    if (!this.loaded) throw new TaskStoreError("not-loaded");
  }

  /** Rekord do zmiany (po `load()`); brak → `unknown-task`. */
  private entry(id: string): Entry {
    this.requireLoaded();
    const e = this.byId.get(id);
    if (!e) throw new TaskStoreError("unknown-task");
    return e;
  }

  private sorted(): Entry[] {
    return this.entries.map((e, i) => ({ e, i }))
      .sort((a, b) => b.e.rec.createdAt - a.e.rec.createdAt || b.i - a.i)
      .map((x) => x.e);
  }

  private newest(pred: (e: Entry) => boolean): Entry | null {
    let best: Entry | null = null;
    for (const e of this.entries) if (pred(e) && (!best || e.rec.createdAt >= best.rec.createdAt)) best = e;
    return best;
  }

  /** Zmiana w pamięci → zapis odroczony (w trybie tylko do odczytu: jeden log, bez zapisu). */
  private touch(): void {
    if (this.ro) {
      if (!this.roLogged) { this.roLogged = true; this.log("tasks.read-only", { reason: this.ro }); }
      return;
    }
    this.dirty = true;
    if (this.closed || this.timer || this.writing) return;
    this.timer = setTimeout(() => { this.timer = null; void this.write(); }, this.persistDelayMs);
    this.timer.unref?.();
  }

  private async write(): Promise<void> {
    while (this.writing) await this.writing;
    if (!this.dirty || this.ro) return;
    this.dirty = false;
    this.prune(this.now());
    const data = this.serialize();
    let failed = false;
    const p = writeAtomic(this.file, data).catch((error) => {
      failed = true;
      this.dirty = true;
      this.log("tasks.write-error", { code: errorClass(error) });
    });
    this.writing = p;
    try { await p; }
    finally {
      this.writing = null;
      // Zmiany z czasu zapisu: następny zapis po zwykłym odroczeniu. Po błędzie — dopiero przy kolejnej zmianie.
      if (this.dirty && !failed && !this.closed) { this.dirty = false; this.touch(); }
    }
  }

  private serialize(): string {
    const root: Obj = { version: TASKS_FILE_VERSION, tasks: this.entries.map(toDisk) };
    for (const [key, v] of Object.entries(this.rootExtra)) root[key] = v;
    return JSON.stringify(root) + "\n";
  }

  /** Retencja (TTL od ostatniej aktywności) i limit liczby; rekordy aktywne zostają zawsze. */
  private prune(now: number): boolean {
    const cut = now - this.ttlMs;
    let keep = this.entries.filter((e) => isTaskActive(e.rec.status) || lastActivity(e.rec) >= cut);
    const ttl = this.entries.length - keep.length;
    let limit = 0;
    if (keep.length > this.maxRecords) {
      const ended = keep.filter((e) => !isTaskActive(e.rec.status)).sort((a, b) => lastActivity(a.rec) - lastActivity(b.rec));
      const drop = new Set(ended.slice(0, keep.length - this.maxRecords));
      limit = drop.size;
      keep = keep.filter((e) => !drop.has(e));
    }
    if (!ttl && !limit) return false;
    this.entries = keep;
    this.byId.clear();
    for (const e of keep) this.byId.set(e.rec.id, e);
    this.log("tasks.pruned", { ttl, limit });
    return true;
  }

  /** Treść pliku albo `null` (brak, odsunięty albo nieczytelny). */
  private async readDisk(now: number): Promise<string | null> {
    let size: number;
    try {
      const st = await stat(this.file);
      if (!st.isFile()) { await this.quarantine(now, "not-file"); return null; }
      size = st.size;
    } catch (error) {
      if (errorClass(error) === "ENOENT") return null;
      await this.quarantine(now, "stat", error);
      return null;
    }
    if (size > TASK_STORE_MAX_FILE_BYTES) { await this.quarantine(now, "too-big"); return null; }
    try {
      return await readFile(this.file, "utf8");
    } catch (error) {
      if (errorClass(error) === "ENOENT") return null;
      await this.quarantine(now, "read", error);
      return null;
    }
  }

  /** Korzeń pliku; `null` = plik odsunięty (uszkodzony) albo bez rekordów do wzięcia. */
  private async parseRoot(text: string, now: number): Promise<{ tasks: unknown[] } | null> {
    let parsed: unknown;
    try { parsed = JSON.parse(text); }
    catch { await this.quarantine(now, "json"); return null; }
    if (!isObj(parsed)) { await this.quarantine(now, "root"); return null; }
    const version = parsed.version;
    if (typeof version !== "number" || !Number.isSafeInteger(version) || version < 1) {
      await this.quarantine(now, "version");
      return null;
    }
    if (version > TASKS_FILE_VERSION) {
      this.ro = "newer-version";
      this.log("tasks.newer-version", { version });
      return Array.isArray(parsed.tasks) ? { tasks: parsed.tasks } : null;
    }
    if (!Array.isArray(parsed.tasks)) { await this.quarantine(now, "tasks"); return null; }
    for (const [key, v] of Object.entries(parsed)) {
      if (key !== "version" && key !== "tasks" && key !== "__proto__" && v !== undefined) this.rootExtra[key] = v;
    }
    return { tasks: parsed.tasks };
  }

  private async takeRecords(root: { tasks: unknown[] }, now: number): Promise<void> {
    let records = 0;
    let fields = 0;
    for (const raw of root.tasks) {
      const parsed = parseEntry(raw, false);
      if (!parsed.ok || this.byId.has(parsed.entry.rec.id)) { records++; continue; }
      fields += parsed.dropped;
      this.entries.push(parsed.entry);
      this.byId.set(parsed.entry.rec.id, parsed.entry);
    }
    if (!records && !fields) return;
    this.log("tasks.invalid", { records, fields });
    if (this.ro) return;
    // Nic nie ginie po cichu: oryginał w kopii obok, potem zapis bez odrzuconych części.
    const bad = await this.badPath(now);
    try {
      await copyFile(this.file, bad, fsConstants.COPYFILE_EXCL);
      await chmod(bad, 0o600).catch(() => undefined);
      this.dirty = true;
    } catch (error) {
      // Bez kopii nie wolno nadpisać oryginału: tylko odczyt.
      this.ro = "unreadable";
      this.log("tasks.backup-error", { code: errorClass(error) });
    }
  }

  /** Odsuwa plik na `.bad-<ts>`; gdy się nie da — tryb tylko do odczytu (bez nadpisania oryginału). */
  private async quarantine(now: number, reason: string, cause?: unknown): Promise<void> {
    const fields: LogFields = { reason };
    if (cause !== undefined) fields.code = errorClass(cause);
    try {
      await rename(this.file, await this.badPath(now));
      this.log("tasks.corrupt", fields);
    } catch (error) {
      this.ro = "unreadable";
      this.log("tasks.corrupt", { ...fields, moved: false, moveCode: errorClass(error) });
    }
  }

  /** `<file>.bad-<ts>` bez nadpisania wcześniejszej kopii z tej samej milisekundy. */
  private async badPath(now: number): Promise<string> {
    const base = `${this.file}.bad-${now}`;
    for (let i = 0; i < 100; i++) {
      const candidate = i ? `${base}-${i}` : base;
      try { await lstat(candidate); } catch { return candidate; }
    }
    return `${base}-${randomBytes(4).toString("hex")}`;
  }
}

function markLost(rec: TaskRec, now: number): void {
  rec.status = "lost";
  rec.endedAt = now;
  const run = lastRun(rec);
  if (run && run.endedAt === undefined) { run.endedAt = now; run.status = "lost"; }
}

async function writeAtomic(path: string, data: string): Promise<void> {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = `${path}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`;
  try {
    await writeFile(tmp, data, { encoding: "utf8", mode: 0o600, flag: "wx" });
    await chmod(tmp, 0o600);
    await rename(tmp, path);
  } catch (error) {
    await unlink(tmp).catch(() => undefined);
    throw error;
  }
}
