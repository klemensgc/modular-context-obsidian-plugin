/** settings.json demona: klucze dock* (te same, które w trybie embedded żyją w data.json pluginu),
 *  profil właściciela (K0-13: `owner`, `language`, `voice`, `routines`), limity zadań (`tasks`,
 *  spec D1-49), absolutne ścieżki binarek (`bins`) i `nodePath`.
 *
 *  Plik (`SettingsFile`, `version: 1`): {version, seeded, dock?, owner?, language?, voice?, routines?,
 *  tasks?, bins?, nodePath?, …klucze nieznane tej wersji}.
 *
 *  `seeded:false` = demon niezasiany: sędzia i nudge WYŁĄCZONE (load() podkłada dockJudge:false,
 *  dockNudges:false pod jawnie zapisane klucze), dopóki pierwszy host Obsidiana nie przyśle swoich
 *  ustawień (seed). Zmiana z tablicy przed seedem NIE zasiewa: zapisuje tylko swoje klucze, a seed
 *  dopisuje potem wszystko, czego nikt jawnie nie ustawił (w tym dockJudge/dockNudges). Plik bez
 *  pola `seeded` (sprzed poprawki) z sekcją dock = zasiany.
 *
 *  Dwóch pisarzy (K0-14, K0-13a, spec D5 §8.2). Demon (`writer: "daemon"`, domyślnie) jest właścicielem
 *  sekcji `seeded`, `dock`, `owner`, `language`, `voice`, `routines`; CLI (`writer: "cli"`: `dockd
 *  install`, `dockd config set` przy zatrzymanym demonie) — `bins`, `nodePath`, `tasks`. persist()
 *  czyta plik tuż przed zapisem: sekcje własne bierze z pamięci, sekcje drugiego pisarza i nieznane
 *  klucze najwyższego poziomu z dysku i nakłada na nie wyłącznie klucze jawnie zmienione w tym
 *  procesie (`setDaemonKeys` pisarza cli; `setBins` pisarza daemon — `dockd install` do WP1-B2).
 *  Błąd odczytu albo parsowania pliku przed zapisem → wszystko z pamięci. Okno wyścigu (odczyt →
 *  rename) zostaje: zapisy CLI są rzadkie i ręczne.
 *
 *  Walidacja: zła wartość znanego klucza w pliku → klucz pomijany (wartość domyślna) i log
 *  `settings.invalid {key}` bez wartości; w pliku zostaje, dopóki ktoś jej jawnie nie zmieni. Nieznane
 *  pola wewnątrz sekcji (poza `dock`, który ma białą listę) też zostają. Settery walidują i przy złej
 *  wartości rzucają `SettingsValidationError` bez zapisu (komunikat podaje regułę, nigdy wartość).
 *  Plik z `version` > 1 (nowsza aplikacja) → tylko odczyt: zapisy są pomijane z logiem.
 *  Zapisy serializowane, atomowe (tmp + rename), 0600. */
import { chmod, constants, copyFile, lstat, readFile, realpath, rename, stat, writeFile } from "node:fs/promises";
import { isAbsolute, join } from "node:path";
import type { DockSettingsPersistence } from "./dock-core";
import { DEFAULT_MODEL_SETTINGS, MODEL_GROUPS, isGlaukaEffort, isGlaukaModel, type GlaukaModelPatch, type GlaukaModelSettings } from "./core/glauka-model";

/** Klucze tablicy i nadzorcy (readDockSettings, readDockMaster, dockSettingsToData). */
export const DOCK_SETTING_KEYS = [
  "dockAmbientAfterMs", "dockFluxAmbient", "dockTheme", "dockAccent", "dockTone", "dockWatermark",
  "dockCompanion", "dockPet", "dockList", "dockLaneWindow", "dockClock", "dockJudge", "dockNudges", "dockNotify", "dockTerminalAppSend",
  // Runda focus (WP-FOCUS F1): dźwięk alarmu i lista obserwowanych (do 5 identyfikatorów wierszy).
  "dockAlarmSound", "dockWatched",
  // WP-DESKTOP DT-12: komentarze Glauki na alarmach obserwowanych (domyślnie włączone).
  "dockGlauka",
  // UX1 P4: próg uwagi (ms) dla dźwięku, banerów i rozwinięcia widgetu (attention.ts).
  "dockAttentionMinTurnMs",
  // Runda 2 widgetu (14.11): pinezki i dzwonki po sessionId oraz próg chowania do „Others” (core/mine.ts).
  "dockPins", "dockMineHideAfterMs",
  "dockFocusMode", "dockAwayAfterMs", // R3 C1
  // Sprzątanie listy (16.11, core/tidy.ts): nadpisania progów (puste = domyślne).
  "dockTidy",
  // WP-FOLLOW-CUSTOMIZE (16.11, core/follow.ts): jeden zbiór śledzonych; dockPins/dockFocusMode/dockWatched już nieczytane.
  "dockFollow", "dockDotsSource",
] as const;
const KEYS = new Set<string>(DOCK_SETTING_KEYS);
const SEED_MAX_BYTES = 16 * 1024;
const JUDGE_IMPORT_MAX_BYTES = 1024 * 1024;

/** Wersja formatu pliku (spec D5 §8.1: zostaje 1). Plik z wyższą = nowsza aplikacja → tylko odczyt. */
export const SETTINGS_VERSION = 1;

export type SettingsWriter = "daemon" | "cli";

export const LANGUAGES = ["pl", "en"] as const;
export type Language = (typeof LANGUAGES)[number];

export const VOICE_BACKENDS = ["auto", "speech-device", "speech-server", "whisper", "off"] as const;
export type VoiceBackend = (typeof VOICE_BACKENDS)[number];

export const BIN_KEYS = ["claude", "codex", "whisper", "ffmpeg"] as const;
export type BinKey = (typeof BIN_KEYS)[number];
/** Ścieżka absolutna albo `null` (= jawnie wyłączone, np. `bins.claude: null`); brak klucza = szukaj. */
export type DockBins = { claude?: string | null; codex?: string | null; whisper?: string | null; ffmpeg?: string | null };

export interface OwnerSettings { name: string | null }
export interface VoiceSettings { backend: VoiceBackend; appleServerConsent: boolean }
export interface RoutinesSettings { enabled: boolean }
/** WP-GLAUKA-ROZMOWA §5.6: sekcja `glauka` (pisarz: demon). `journal` = dziennik pracy w ~/.modular-context/journal. */
export interface GlaukaSettings { journal: boolean }

/** Limity zadań (spec D1-49, D1-14): naraz, startów na kroczącą godzinę, minut na uruchomienie,
 *  minut na decyzję. Sekcja CLI (K0-13a): zmiana tylko `dockd config set` przy zatrzymanym demonie. */
export const TASK_LIMIT_KEYS = ["maxConcurrent", "perHour", "maxMinutes", "decisionTimeoutMin"] as const;
export type TaskLimitKey = (typeof TASK_LIMIT_KEYS)[number];
export interface TaskLimits { version: number; maxConcurrent: number; perHour: number; maxMinutes: number; decisionTimeoutMin: number }
export const TASKS_VERSION = 1;
export const TASK_LIMIT_DEFAULTS: Readonly<TaskLimits> = Object.freeze({
  version: TASKS_VERSION, maxConcurrent: 3, perHour: 12, maxMinutes: 60, decisionTimeoutMin: 30,
});
/** Zakresy domknięte (spec D1 §10, `settings-store.ts`): wartość spoza zakresu jest odrzucana. */
export const TASK_LIMIT_RANGES: Readonly<Record<TaskLimitKey, readonly [number, number]>> = Object.freeze({
  maxConcurrent: [1, 5], perHour: [1, 60], maxMinutes: [5, 240], decisionTimeoutMin: [1, 120],
});
export const TASKS_SECTION_MAX_BYTES = 4 * 1024;
export const OWNER_NAME_MAX = 50;

/** Jeden getter profilu dla commandera, zadań i rutyn (K0-14, spec D5 §8.4: `deps.profile()`). */
export interface DockProfile { ownerName: string | null; language: Language; voice: VoiceSettings }
/** Profil bez settings.json (tryb embedded, spec D5 §8.4). */
export function defaultDockProfile(): DockProfile {
  return { ownerName: null, language: "en", voice: { backend: "auto", appleServerConsent: false } };
}

/** Kształt pliku na dysku. Wszystko poza `version`/`seeded` opcjonalne; brak klucza = domyślna
 *  wartość gettera. Klucze spoza tej listy (nowsza wersja) są przechowywane bez zmian. */
export interface SettingsFile {
  version: typeof SETTINGS_VERSION;
  seeded: boolean;
  dock?: Record<string, unknown>;
  owner?: { name?: string | null };
  language?: Language;
  voice?: Partial<VoiceSettings>;
  routines?: Partial<RoutinesSettings>;
  glauka?: Partial<GlaukaSettings>;
  tasks?: { version: number } & Partial<Record<TaskLimitKey, number>>;
  bins?: DockBins;
  nodePath?: string;
  [key: string]: unknown;
}

/** Sekcje (klucze najwyższego poziomu) i ich pisarze (K0-14, K0-13a). */
export const DAEMON_SECTIONS = ["seeded", "dock", "owner", "language", "voice", "routines", "glauka"] as const;
export const CLI_SECTIONS = ["tasks", "bins", "nodePath"] as const;
export type SettingsSection = (typeof DAEMON_SECTIONS)[number] | (typeof CLI_SECTIONS)[number];
const SECTION_ORDER: readonly SettingsSection[] = [...DAEMON_SECTIONS, ...CLI_SECTIONS];
const DAEMON_SET = new Set<string>(DAEMON_SECTIONS);
const CLI_SET = new Set<string>(CLI_SECTIONS);
const KNOWN_TOP = new Set<string>(["version", ...SECTION_ORDER]);

/** Pisarz sekcji klucza (`owner.name` → daemon, `tasks.maxConcurrent` → cli); `null` = klucz nieznany. */
export function settingsKeyWriter(key: string): SettingsWriter | null {
  const top = key.split(".")[0];
  return DAEMON_SET.has(top) ? "daemon" : CLI_SET.has(top) ? "cli" : null;
}

/** Wynik ogranicza się do zmian, które da się wpisać przez setProfile/setDaemonKeys (POST /api/config). */
export interface ProfilePatch {
  owner?: { name: string | null };
  language?: Language;
  voice?: Partial<VoiceSettings>;
  routines?: Partial<RoutinesSettings>;
}
/** `undefined` przy kluczu = usuń (wraca wartość domyślna). */
export type TasksPatch = { [K in TaskLimitKey]?: number | undefined };
export type BinsPatch = { [K in BinKey]?: string | null | undefined };

export type SettingsErrorCode = "invalid" | "range" | "unknown-key" | "cli-only";
/** Zła wartość albo klucz w setterze. `message` = `<klucz>: <reguła>`, nigdy wartość (imię nie trafia
 *  do logów ani stderr, spec D5 §8.3). */
/** settings.json istnieje, ale nie da się go przeczytać: zapis odmówiony, żeby nie nadpisać pliku. */
export class SettingsUnreadableError extends Error {
  constructor(readonly code: string) {
    super(`settings.json unreadable: ${code}`);
    this.name = "SettingsUnreadableError";
  }
}

/** settings.json ma nowszą wersję schematu (nowsza aplikacja): zapis odmówiony, zmiana cofnięta w pamięci. */
export class SettingsReadOnlyError extends Error {
  constructor(readonly version: number) {
    super(`settings.json is newer: ${version}`);
    this.name = "SettingsReadOnlyError";
  }
}

export class SettingsValidationError extends Error {
  constructor(readonly key: string, readonly code: SettingsErrorCode, readonly rule: string) {
    super(`${key}: ${rule}`);
    this.name = "SettingsValidationError";
  }
}

/** Tryb niezasiany: nic, co kosztuje (claude -p), dopóki właściciel tego nie ustawi. */
const UNSEEDED_DEFAULTS = { dockJudge: false, dockNudges: false } as const;

export interface SettingsStoreOptions {
  /** Kto pisze (K0-14): `daemon` (domyślnie; proces demona) albo `cli` (`dockd install`, `dockd config set`). */
  writer?: SettingsWriter;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
  now?: () => number;
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const has = (o: object, k: string) => Object.prototype.hasOwnProperty.call(o, k);
const clone = <T>(v: T): T => (v === undefined ? v : structuredClone(v));
const bytes = (v: unknown) => { try { return Buffer.byteLength(JSON.stringify(v) ?? ""); } catch { return Infinity; } };

function pick(raw: Obj): Obj {
  const out: Obj = {};
  for (const [k, v] of Object.entries(raw)) if (KEYS.has(k) && v !== undefined) out[k] = v;
  return out;
}

// ── walidatory (czyste; także dla dockd config i POST /api/config) ─────────────────────────────────

const CONTROL = /\p{C}/u;
const OWNER_RULE = `1–${OWNER_NAME_MAX} znaków, bez znaków sterujących i formatujących`;

/** NFC, `trim`, 1–50 punktów kodowych, bez `\p{C}`. `null` albo pusty po `trim` = brak imienia. */
export function normalizeOwnerName(v: unknown): { ok: true; value: string | null } | { ok: false } {
  if (v === null) return { ok: true, value: null };
  if (typeof v !== "string") return { ok: false };
  const s = v.normalize("NFC").trim();
  if (!s) return { ok: true, value: null };
  if ([...s].length > OWNER_NAME_MAX || CONTROL.test(s)) return { ok: false };
  return { ok: true, value: s };
}
export const isLanguage = (v: unknown): v is Language => (LANGUAGES as readonly unknown[]).includes(v);
export const isVoiceBackend = (v: unknown): v is VoiceBackend => (VOICE_BACKENDS as readonly unknown[]).includes(v);
const isAbsPath = (v: unknown): v is string => typeof v === "string" && v.length > 0 && isAbsolute(v);
const isBinValue = (v: unknown): v is string | null => v === null || isAbsPath(v);
const isTasksVersion = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v >= 1;
const isNewerVersion = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v > SETTINGS_VERSION;

/** Wartość limitu zadań: liczba całkowita w zakresie `TASK_LIMIT_RANGES` (granice włącznie). */
export function checkTaskLimit(key: TaskLimitKey, v: unknown): "ok" | "invalid" | "range" {
  if (typeof v !== "number" || !Number.isInteger(v)) return "invalid";
  const [min, max] = TASK_LIMIT_RANGES[key];
  return v >= min && v <= max ? "ok" : "range";
}

function sub(body: Obj, section: string, allowed: readonly string[]): Obj {
  const v = body[section];
  if (!isObj(v)) throw new SettingsValidationError(section, "invalid", "obiekt");
  for (const k of Object.keys(v)) if (!allowed.includes(k)) throw new SettingsValidationError(`${section}.${k}`, "unknown-key", "nieznany klucz");
  return v;
}

/** Ciało POST /api/config i argument setProfile/setDaemonKeys (spec D5 §8.4) → znormalizowana łatka.
 *  `bins`, `nodePath`, `tasks` → `cli-only`; inny klucz → `unknown-key`; zła wartość → `invalid`. */
export function parseProfilePatch(body: unknown): ProfilePatch {
  if (!isObj(body)) throw new SettingsValidationError("config", "invalid", "obiekt");
  const out: ProfilePatch = {};
  for (const k of Object.keys(body)) {
    if (CLI_SET.has(k)) throw new SettingsValidationError(k, "cli-only", "zmienia tylko dockd config set przy zatrzymanym demonie");
    if (!["owner", "language", "voice", "routines"].includes(k)) throw new SettingsValidationError(k, "unknown-key", "nieznany klucz");
  }
  if (has(body, "owner")) {
    const o = sub(body, "owner", ["name"]);
    if (!has(o, "name")) throw new SettingsValidationError("owner.name", "invalid", "wymagane (napis albo null)");
    const n = normalizeOwnerName(o.name);
    if (!n.ok) throw new SettingsValidationError("owner.name", "invalid", OWNER_RULE);
    out.owner = { name: n.value };
  }
  if (has(body, "language")) {
    if (!isLanguage(body.language)) throw new SettingsValidationError("language", "invalid", LANGUAGES.join("|"));
    out.language = body.language;
  }
  if (has(body, "voice")) {
    const v = sub(body, "voice", ["backend", "appleServerConsent"]);
    const voice: Partial<VoiceSettings> = {};
    if (has(v, "backend")) {
      if (!isVoiceBackend(v.backend)) throw new SettingsValidationError("voice.backend", "invalid", VOICE_BACKENDS.join("|"));
      voice.backend = v.backend;
    }
    if (has(v, "appleServerConsent")) {
      if (typeof v.appleServerConsent !== "boolean") throw new SettingsValidationError("voice.appleServerConsent", "invalid", "true|false");
      voice.appleServerConsent = v.appleServerConsent;
    }
    out.voice = voice;
  }
  if (has(body, "routines")) {
    const r = sub(body, "routines", ["enabled"]);
    const routines: Partial<RoutinesSettings> = {};
    if (has(r, "enabled")) {
      if (typeof r.enabled !== "boolean") throw new SettingsValidationError("routines.enabled", "invalid", "true|false");
      routines.enabled = r.enabled;
    }
    out.routines = routines;
  }
  return out;
}

// ── odczyt (widok typowany z surowej treści pliku) ─────────────────────────────────────────────────

interface View {
  owner: OwnerSettings;
  language: Language;
  voice: VoiceSettings;
  routines: RoutinesSettings;
  glauka: GlaukaSettings;
  /** `glauka.models`: model i wysiłek rozmowy i czytania agentów. */
  models: GlaukaModelSettings;
  tasks: TaskLimits;
  bins: DockBins;
  nodePath: string | null;
}

/** Widok kluczy K0-13 z surowej treści; każdy zły klucz → domyślna wartość i `invalid(key)`. */
function readView(raw: Obj, invalid: (key: string) => void): View {
  const section = (k: string): Obj | undefined => {
    const v = raw[k];
    if (v === undefined) return undefined;
    if (isObj(v)) return v;
    invalid(k);
    return undefined;
  };

  let name: string | null = null;
  const owner = section("owner");
  if (owner && owner.name !== undefined) {
    const n = normalizeOwnerName(owner.name);
    if (n.ok) name = n.value; else invalid("owner.name");
  }

  let language: Language = "en";
  if (raw.language !== undefined) { if (isLanguage(raw.language)) language = raw.language; else invalid("language"); }

  const voice: VoiceSettings = { backend: "auto", appleServerConsent: false };
  const v = section("voice");
  if (v && v.backend !== undefined) { if (isVoiceBackend(v.backend)) voice.backend = v.backend; else invalid("voice.backend"); }
  if (v && v.appleServerConsent !== undefined) {
    if (typeof v.appleServerConsent === "boolean") voice.appleServerConsent = v.appleServerConsent; else invalid("voice.appleServerConsent");
  }

  // Brak klucza = wyłączone (K0-13a): brak zapisanej zgody z kreatora.
  const routines: RoutinesSettings = { enabled: false };
  const r = section("routines");
  if (r && r.enabled !== undefined) { if (typeof r.enabled === "boolean") routines.enabled = r.enabled; else invalid("routines.enabled"); }

  // WP-GLAUKA-ROZMOWA G2: dziennik włączony od razu (brak klucza = true).
  const glauka: GlaukaSettings = { journal: true };
  const gl = section("glauka");
  if (gl && gl.journal !== undefined) { if (typeof gl.journal === "boolean") glauka.journal = gl.journal; else invalid("glauka.journal"); }
  // Model i wysiłek: wartość spoza zamkniętej listy = domyślna grupy (do argv nie trafia nic innego).
  const models: GlaukaModelSettings = { conversation: { ...DEFAULT_MODEL_SETTINGS.conversation }, reading: { ...DEFAULT_MODEL_SETTINGS.reading } };
  const gm = gl?.models;
  if (gm !== undefined && !isObj(gm)) invalid("glauka.models");
  else if (gm) {
    for (const g of MODEL_GROUPS) {
      const c = gm[g];
      if (c === undefined) continue;
      if (!isObj(c)) { invalid(`glauka.models.${g}`); continue; }
      if (c.model !== undefined) { if (isGlaukaModel(c.model)) models[g].model = c.model; else invalid(`glauka.models.${g}.model`); }
      if (c.effort !== undefined) { if (isGlaukaEffort(c.effort)) models[g].effort = c.effort; else invalid(`glauka.models.${g}.effort`); }
    }
  }

  const tasks: TaskLimits = { ...TASK_LIMIT_DEFAULTS };
  const t = section("tasks");
  if (t) {
    if (bytes(t) > TASKS_SECTION_MAX_BYTES) invalid("tasks");
    else if (!isTasksVersion(t.version)) invalid("tasks.version");
    else {
      tasks.version = t.version;
      for (const k of TASK_LIMIT_KEYS) {
        if (t[k] === undefined) continue;
        if (checkTaskLimit(k, t[k]) === "ok") tasks[k] = t[k] as number; else invalid(`tasks.${k}`);
      }
    }
  }

  const bins: DockBins = {};
  const b = section("bins");
  if (b) {
    for (const k of BIN_KEYS) {
      if (b[k] === undefined) continue;
      if (isBinValue(b[k])) bins[k] = b[k] as string | null; else invalid(`bins.${k}`);
    }
  }

  let nodePath: string | null = null;
  if (raw.nodePath !== undefined) { if (isAbsPath(raw.nodePath)) nodePath = raw.nodePath; else invalid("nodePath"); }

  return { owner: { name }, language, voice, routines, glauka, models, tasks, bins, nodePath };
}

// ── zmiany sekcji (czyste funkcje: ta sama zmiana trafia do pamięci i na treść z dysku) ────────────

type Apply = (current: unknown) => unknown; // wynik undefined = usuń klucz najwyższego poziomu
type Override = { section: SettingsSection; apply: Apply };
type Mutate = (section: SettingsSection, apply: Apply) => void;
/** Jedna zmiana settera: ciąg mutacji sekcji, który da się ponownie nałożyć na inny stan. */
type Change = (mutate: Mutate) => void;
type State = { raw: Obj; overrides: Override[] };

/** Ustawia (albo przy `undefined` usuwa) pola obiektu sekcji, zachowując pozostałe; pusta → usunięta. */
function assignLeaves(patch: Obj): Apply {
  const p = clone(patch);
  return (cur) => {
    const o: Obj = isObj(cur) ? { ...cur } : {};
    for (const k of Object.keys(p)) {
      if (p[k] === undefined) delete o[k];
      else o[k] = clone(p[k]);
    }
    return Object.keys(o).length ? o : undefined;
  };
}

/** Łatka `tasks`: sekcja zła w całości (nie obiekt, > 4 KB) zaczyna się od nowa, brak poprawnej
 *  `version` → `TASKS_VERSION`; nieznane pola zostają (gdy wynik mieści się w 4 KB). */
function mergeTasks(patch: TasksPatch): Apply {
  const p = clone(patch) as Obj;
  return (cur) => {
    const base: Obj = isObj(cur) && bytes(cur) <= TASKS_SECTION_MAX_BYTES ? { ...cur } : {};
    if (!isTasksVersion(base.version)) base.version = TASKS_VERSION;
    for (const k of Object.keys(p)) {
      if (p[k] === undefined) delete base[k];
      else base[k] = p[k];
    }
    if (bytes(base) <= TASKS_SECTION_MAX_BYTES) return base;
    const known: Obj = { version: base.version };
    for (const k of TASK_LIMIT_KEYS) if (base[k] !== undefined) known[k] = base[k];
    return known;
  };
}

/** Treść pliku przy zapisie: brak albo uszkodzony = null (wszystko z pamięci); inny błąd odczytu
 *  (np. brak uprawnień) = SettingsUnreadableError, bo zapis z samej pamięci skasowałby resztę pliku. */
async function readDisk(file: string): Promise<Obj | null> {
  let text: string;
  try { text = await readFile(file, "utf8"); }
  catch (e) {
    const code = errCode(e);
    if (code === "ENOENT") return null;
    throw new SettingsUnreadableError(code);
  }
  try {
    const parsed: unknown = JSON.parse(text);
    return isObj(parsed) ? parsed : null;
  } catch { return null; }
}

function errCode(e: unknown): string {
  const c = (e as { code?: unknown } | null)?.code;
  return typeof c === "string" && /^[A-Z0-9_]{1,32}$/.test(c) ? c : "unknown";
}

export class SettingsStore implements DockSettingsPersistence {
  readonly writer: SettingsWriter;
  /** Treść pliku z init() (dock po białej liście, seeded znormalizowane) + zmiany z setterów. */
  private raw: Obj = { seeded: false };
  private view: View = readView(this.raw, () => undefined);
  /** Jawne zmiany sekcji drugiego pisarza: przy zapisie nakładane na treść z dysku. */
  private overrides: Override[] = [];
  /** Stan po zmianach, których zapis się udał (albo z init()); `raw`/`overrides` = ten stan + `pending`. */
  private committed: State = { raw: { seeded: false }, overrides: [] };
  /** Zmiany już widoczne w pamięci, których zapis jeszcze trwa (w kolejności wywołań). */
  private pending: Change[] = [];
  private newerVersion: number | null = null;
  /** Kod błędu odczytu z init(), gdy plik istnieje, ale nie da się go przeczytać: zapisy odmawiane. */
  private unreadable: string | null = null;
  private readOnlyLogged = false;
  private queue: Promise<void> = Promise.resolve();
  private readonly log: NonNullable<SettingsStoreOptions["log"]>;
  private readonly now: () => number;

  constructor(readonly file: string, opts: SettingsStoreOptions = {}) {
    this.writer = opts.writer ?? "daemon";
    this.log = opts.log ?? (() => undefined);
    this.now = opts.now ?? Date.now;
  }

  /** Odczyt z dysku. Brak pliku = pusto; uszkodzony = zmiana nazwy na .bad-<ts> i pusto. Plik, którego
   *  nie da się przeczytać (np. brak uprawnień): log, wartości domyślne z wyłączonym dziennikiem Glauki
   *  i zapisy odmawiane (`unreadableCode`), żeby pierwszy zapis nie skasował ustawień. */
  async init(): Promise<void> {
    this.overrides = [];
    this.newerVersion = null;
    this.unreadable = null;
    this.readOnlyLogged = false;
    let text: string;
    try { text = await readFile(this.file, "utf8"); }
    catch (e) {
      const code = errCode(e);
      if (code === "ENOENT") { this.reset({ seeded: false }, false); return; }
      this.unreadable = code;
      this.log("settings.read-error", { code });
      this.reset({ seeded: false, glauka: { journal: false } }, false);
      return;
    }
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
      if (!isObj(parsed)) throw new Error("not an object");
    } catch {
      const bad = `${this.file}.bad-${this.now()}`;
      await rename(this.file, bad).catch(() => undefined);
      this.log("settings.corrupt");
      this.reset({ seeded: false }, false);
      return;
    }
    const raw: Obj = { ...parsed };
    delete raw.version;
    const dock = isObj(parsed.dock) ? pick(parsed.dock) : undefined;
    if (dock) raw.dock = dock; else delete raw.dock;
    // Plik sprzed pola `seeded`: sekcja dock oznaczała zasianie (seed albo zmiana z tablicy).
    raw.seeded = typeof parsed.seeded === "boolean" ? parsed.seeded : dock !== undefined;
    // Migracja wersji: brak = 1 (pliki sprzed typów); zła = 1 z logiem; wyższa = tylko odczyt.
    if (isNewerVersion(parsed.version)) {
      this.newerVersion = parsed.version;
      this.log("settings.newer-version", { version: parsed.version });
    } else if (parsed.version !== undefined && parsed.version !== SETTINGS_VERSION) {
      this.log("settings.invalid", { key: "version" });
    }
    this.reset(raw, true);
  }

  private reset(raw: Obj, logInvalid: boolean): void {
    this.raw = raw;
    this.committed = { raw: clone(raw), overrides: [] };
    this.pending = [];
    this.view = readView(raw, logInvalid ? (key) => this.log("settings.invalid", { key }) : () => undefined);
  }

  /** Pisarz `writer` jest właścicielem sekcji (bierze ją z pamięci przy zapisie). */
  private owns(section: SettingsSection): boolean {
    return (this.writer === "daemon" ? DAEMON_SET : CLI_SET).has(section);
  }

  /** Nakłada zmianę na stan: sekcja w `raw`; sekcja drugiego pisarza → także jawna zmiana do nałożenia na dysk. */
  private apply(state: State, change: Change): void {
    change((section, apply) => {
      const next = apply(clone(state.raw[section]));
      if (next === undefined) delete state.raw[section];
      else state.raw[section] = next;
      if (!this.owns(section)) state.overrides.push({ section, apply });
    });
  }

  /** Stan zatwierdzony + zmiany w toku (do `upTo` włącznie albo wszystkie). */
  private withPending(upTo?: Change): State {
    const state: State = { raw: clone(this.committed.raw), overrides: this.committed.overrides.slice() };
    for (const c of this.pending) {
      this.apply(state, c);
      if (c === upTo) break;
    }
    return state;
  }

  /** Pamięć zmienia się od razu w chwili wywołania (kolejny odczyt widzi zmianę), zapis idzie w kolejce.
   *  Zapis zmiany zawiera stan zatwierdzony + tę zmianę. Gdy się nie uda, z pamięci znika wyłącznie ta
   *  zmiana: stan = zatwierdzony + pozostałe zmiany w toku, więc odrzucona zmiana (np. zgoda) nie działa
   *  i nie trafi na dysk przy następnym zapisie, a zmiana, która przyszła w trakcie, zostaje. */
  private tx(change: Change): Promise<void> {
    this.pending.push(change);
    this.apply({ raw: this.raw, overrides: this.overrides }, change);
    this.view = readView(this.raw, () => undefined);
    const job = async () => {
      const done = () => { const i = this.pending.indexOf(change); if (i >= 0) this.pending.splice(i, 1); };
      try { await this.persist(this.withPending(change)); }
      catch (e) {
        done();
        const state = this.withPending();
        this.raw = state.raw;
        this.overrides = state.overrides;
        this.view = readView(this.raw, () => undefined);
        throw e;
      }
      done();
      this.apply(this.committed, change);
    };
    const p = this.queue.then(job, job);
    this.queue = p.catch(() => undefined);
    return p;
  }

  /** Czy demon dostał już ustawienia z hosta Obsidiana (seed). */
  get seeded(): boolean { return this.raw.seeded === true; }
  /** Plik ma `version` nowszą niż ta (nowsza aplikacja): zapisy rzucają SettingsReadOnlyError i nic nie zmieniają. */
  get readOnly(): boolean { return this.newerVersion !== null; }
  /** Kod błędu, gdy plik istnieje, ale init() nie mógł go przeczytać; zapisy rzucają SettingsUnreadableError. */
  get unreadableCode(): string | null { return this.unreadable; }
  get bins(): DockBins { return { ...this.view.bins }; }
  get nodePath(): string | null { return this.view.nodePath; }
  get owner(): OwnerSettings { return { ...this.view.owner }; }
  get language(): Language { return this.view.language; }
  get voice(): VoiceSettings { return { ...this.view.voice }; }
  get routines(): RoutinesSettings { return { ...this.view.routines }; }
  /** `false` przy braku klucza (K0-13a: brak zapisanej zgody = wyłączone). */
  get routinesEnabled(): boolean { return this.view.routines.enabled; }
  get tasks(): TaskLimits { return { ...this.view.tasks }; }
  get glauka(): GlaukaSettings { return { ...this.view.glauka }; }
  /** `glauka.journal` (§5.6): `true` przy braku klucza. */
  get glaukaJournal(): boolean { return this.view.glauka.journal; }
  /** Sekcja `glauka` (pisarz demon, POST /api/settings {glauka:{journal}}). Zła wartość = SettingsValidationError, nic nie zmienione. */
  async setGlauka(patch: unknown): Promise<void> {
    if (!isObj(patch)) throw new SettingsValidationError("glauka", "invalid", "obiekt");
    for (const k of Object.keys(patch)) if (k !== "journal") throw new SettingsValidationError(`glauka.${k}`, "unknown-key", "nieznany klucz");
    if (patch.journal !== undefined && typeof patch.journal !== "boolean") throw new SettingsValidationError("glauka.journal", "invalid", "true|false");
    if (patch.journal === undefined) return;
    const journal = patch.journal;
    return this.tx((m) => m("glauka", assignLeaves({ journal })));
  }
  /** `glauka.models` (domyślnie rozmowa sonnet/medium, czytanie sonnet/low). */
  get glaukaModels(): GlaukaModelSettings {
    return { conversation: { ...this.view.models.conversation }, reading: { ...this.view.models.reading } };
  }
  /** Zmiana modelu albo wysiłku grupy (`POST /api/glauka/models`). Wartość spoza listy albo nieznany klucz =
   *  SettingsValidationError i nic nie zmienione. Gdy zapis na dysk się nie uda, pamięć wraca do stanu sprzed zmiany,
   *  więc usługa nie używa modelu, którego nie ma w pliku. */
  async setGlaukaModels(patch: GlaukaModelPatch | Record<string, unknown>): Promise<void> {
    if (!isObj(patch)) throw new SettingsValidationError("glauka.models", "invalid", "obiekt");
    const leaves: Obj = {};
    for (const [g, c] of Object.entries(patch)) {
      if (!(MODEL_GROUPS as readonly string[]).includes(g)) throw new SettingsValidationError(`glauka.models.${g}`, "unknown-key", "nieznany klucz");
      if (!isObj(c)) throw new SettingsValidationError(`glauka.models.${g}`, "invalid", "obiekt");
      for (const [k, v] of Object.entries(c)) {
        if (k === "model") { if (!isGlaukaModel(v)) throw new SettingsValidationError(`glauka.models.${g}.model`, "invalid", "haiku|sonnet|opus"); }
        else if (k === "effort") { if (!isGlaukaEffort(v)) throw new SettingsValidationError(`glauka.models.${g}.effort`, "invalid", "low|medium|high"); }
        else throw new SettingsValidationError(`glauka.models.${g}.${k}`, "unknown-key", "nieznany klucz");
      }
      if (Object.keys(c).length) leaves[g] = c;
    }
    if (!Object.keys(leaves).length) return;
    return this.tx((m) => m("glauka", (cur) => {
      const o: Obj = isObj(cur) ? { ...cur } : {};
      const m: Obj = isObj(o.models) ? { ...o.models } : {};
      for (const [g, c] of Object.entries(leaves)) m[g] = { ...(isObj(m[g]) ? m[g] as Obj : {}), ...(c as Obj) };
      o.models = m;
      return o;
    }));
  }
  profile(): DockProfile {
    return { ownerName: this.view.owner.name, language: this.view.language, voice: { ...this.view.voice } };
  }

  async load(): Promise<Record<string, unknown>> {
    const dock = structuredClone(isObj(this.raw.dock) ? this.raw.dock : {});
    return this.seeded ? dock : { ...UNSEEDED_DEFAULTS, ...dock };
  }

  /** Scala podane klucze dock* (jawne ustawienia właściciela; nie zasiewa — seed dopisze resztę). */
  save(fields: Record<string, unknown>): Promise<void> {
    const patch = structuredClone(pick(fields));
    return this.tx((m) => m("dock", (cur) => ({ ...(isObj(cur) ? cur : {}), ...structuredClone(patch) })));
  }

  /** Jednorazowe zasianie z hello hosta: tylko raz; biała lista, ≤16 KB. Klucze zapisane jawnie
   *  przed seedem (zmiana z tablicy) wygrywają, seed dopisuje pozostałe. */
  async seed(raw: unknown): Promise<boolean> {
    if (this.unreadable !== null || this.newerVersion !== null) return false;
    if (this.seeded || !raw || typeof raw !== "object" || Array.isArray(raw)) return false;
    let size = 0;
    try { size = Buffer.byteLength(JSON.stringify(raw)); } catch { return false; }
    if (size > SEED_MAX_BYTES) return false;
    const fields = pick(raw as Record<string, unknown>);
    if (fields.dockList !== undefined && !isObj(fields.dockList)) delete fields.dockList;
    const seeded = structuredClone(fields);
    await this.tx((m) => {
      m("dock", (cur) => ({ ...structuredClone(seeded), ...(isObj(cur) ? cur : {}) }));
      m("seeded", () => true);
    });
    this.log("settings.seeded", { keys: Object.keys(fields).length });
    return true;
  }

  /** Profil właściciela (pisarz `daemon`, POST /api/config): `owner`/`language`/`voice`/`routines`
   *  w jednej operacji i jednym zapisie. Zła łatka → odrzucenie `SettingsValidationError`, nic nie
   *  zmienione. Pamięć zmienia się synchronicznie w chwili wywołania (jak save), zapis w kolejce;
   *  nieudany zapis cofa w pamięci tylko tę zmianę. */
  async setProfile(patch: unknown): Promise<void> {
    const p = parseProfilePatch(patch);
    return this.tx((m) => {
      if (p.owner) m("owner", assignLeaves({ name: p.owner.name ?? undefined }));
      if (p.language) { const language = p.language; m("language", () => language); }
      if (p.voice && Object.keys(p.voice).length) m("voice", assignLeaves(p.voice));
      if (p.routines && Object.keys(p.routines).length) m("routines", assignLeaves(p.routines));
    });
  }

  /** Klucze demona zapisane przez pisarza `cli` (`dockd config set` przy zatrzymanym demonie, spec
   *  D5 §8.2 pkt 4): te klucze idą z pamięci, reszta sekcji demona z dysku. Walidacja jak setProfile. */
  async setDaemonKeys(patch: unknown): Promise<void> {
    return this.setProfile(patch);
  }

  /** Scala binarki (spec D5 §8.2 pkt 5): klucze z łatki wygrywają, pozostałe i `nodePath` zostają;
   *  `undefined` przy kluczu = usuń (wraca wyszukiwanie). */
  async setBins(patch: BinsPatch): Promise<void> {
    for (const k of Object.keys(patch)) {
      if (!(BIN_KEYS as readonly string[]).includes(k)) throw new SettingsValidationError(`bins.${k}`, "unknown-key", "nieznany klucz");
      const v = (patch as Obj)[k];
      if (v !== undefined && !isBinValue(v)) throw new SettingsValidationError(`bins.${k}`, "invalid", "ścieżka absolutna albo null");
    }
    const apply = assignLeaves(patch as Obj);
    return this.tx((m) => m("bins", apply));
  }

  /** `nodePath` (ścieżka absolutna; `null` = usuń, wraca `stableNodePath(process.execPath)`). */
  async setNodePath(path: string | null): Promise<void> {
    if (path !== null && !isAbsPath(path)) throw new SettingsValidationError("nodePath", "invalid", "ścieżka absolutna albo null");
    return this.tx((m) => m("nodePath", () => path ?? undefined));
  }

  /** Limity zadań (sekcja CLI, K0-13a): każda wartość w `TASK_LIMIT_RANGES`, inaczej odmowa całości. */
  async setTasks(patch: TasksPatch): Promise<void> {
    for (const k of Object.keys(patch)) {
      if (!(TASK_LIMIT_KEYS as readonly string[]).includes(k)) throw new SettingsValidationError(`tasks.${k}`, "unknown-key", "nieznany klucz");
      const key = k as TaskLimitKey;
      const v = patch[key];
      if (v === undefined) continue;
      const check = checkTaskLimit(key, v);
      if (check === "invalid") throw new SettingsValidationError(`tasks.${key}`, "invalid", "liczba całkowita");
      if (check === "range") {
        const [min, max] = TASK_LIMIT_RANGES[key];
        throw new SettingsValidationError(`tasks.${key}`, "range", `${min}–${max}`);
      }
    }
    const apply = mergeTasks(patch);
    return this.tx((m) => m("tasks", apply));
  }

  /** Zapis stanu (wołany z kolejki tx); scalenie z dyskiem w chwili zapisu. Plik nowszej wersji (od startu albo zapisany
   *  w międzyczasie) = SettingsReadOnlyError: tx cofa zmianę w pamięci, wywołujący dostaje błąd zamiast potwierdzenia. */
  private async persist(state: State): Promise<void> {
    if (this.newerVersion !== null) { this.logReadOnly(); throw new SettingsReadOnlyError(this.newerVersion); }
    if (this.unreadable !== null) throw new SettingsUnreadableError(this.unreadable);
    const disk = await readDisk(this.file);
    if (disk && isNewerVersion(disk.version)) {
      this.newerVersion = disk.version;
      this.logReadOnly();
      throw new SettingsReadOnlyError(disk.version);
    }
    const out = this.compose(state.raw, disk, state.overrides);
    const snapshot = JSON.stringify(out, null, 2) + "\n";
    const tmp = `${this.file}.${process.pid}.tmp`;
    await writeFile(tmp, snapshot, { mode: 0o600 });
    await chmod(tmp, 0o600).catch(() => undefined);
    await rename(tmp, this.file);
  }


  private logReadOnly(): void {
    if (this.readOnlyLogged) return;
    this.readOnlyLogged = true;
    this.log("settings.read-only", { version: this.newerVersion });
  }

  /** Plik do zapisu: sekcje własne z pamięci; cudze i nieznane klucze z dysku + jawne zmiany;
   *  dysk nieczytelny → wszystko z pamięci. */
  private compose(memory: Obj, disk: Obj | null, overrides: ReadonlyArray<Override>): Obj {
    const out: Obj = { version: SETTINGS_VERSION };
    for (const k of SECTION_ORDER) {
      let v: unknown;
      if (this.owns(k) || !disk) v = memory[k];
      else {
        v = clone(disk[k]);
        for (const o of overrides) if (o.section === k) v = o.apply(v);
      }
      if (v !== undefined) out[k] = v;
    }
    // `seeded` z dysku pliku sprzed tego pola: ta sama reguła co w init().
    if (typeof out.seeded !== "boolean") out.seeded = isObj(out.dock);
    for (const [k, v] of Object.entries(disk ?? memory)) if (!KNOWN_TOP.has(k) && v !== undefined) out[k] = v;
    return out;
  }
}

/** Jednorazowy import cache sędziego z pluginu: tylko gdy celu nie ma, pluginDir absolutny bez
 *  „..", a realpath(<pluginDir>/dock-judge.json) to zwykły plik ≤1 MB. true = skopiowano. */
export async function importJudgeCache(pluginDir: unknown, target: string): Promise<boolean> {
  if (typeof pluginDir !== "string" || !isAbsolute(pluginDir) || pluginDir.split(/[\\/]/).includes("..")) return false;
  try { await lstat(target); return false; } catch {}
  let src: string;
  try {
    src = await realpath(join(pluginDir, "dock-judge.json"));
    const st = await stat(src);
    if (!st.isFile() || st.size > JUDGE_IMPORT_MAX_BYTES) return false;
  } catch { return false; }
  try {
    await copyFile(src, target, constants.COPYFILE_EXCL);
    await chmod(target, 0o600);
    return true;
  } catch { return false; }
}
