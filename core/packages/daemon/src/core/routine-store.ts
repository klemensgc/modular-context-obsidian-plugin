/** Rutyny (spec D2 v2 §5, pakiet R-b1 = WP1-E4): magazyn `<dir>/routines.json` — rutyny,
 *  otwarte propozycje, odrzucone (z `textFps`, K0-26), wykluczone projekty i stan detektora,
 *  z `version` i trwałym, monotonicznym `rev` (każda mutacja `rev++`, także po restarcie).
 *
 *  Wersjonowanie (§5.2): `SUPPORTED_VERSION = 1`. Brak pliku → pusty v1. Zły JSON, nie-obiekt,
 *  `version` brak / < 1 / nie liczba całkowita, plik > 4 MiB → `rename` na `routines.json.bad-<ts>`
 *  i pusty v1 (log `routines.corrupt`). Starsza wersja → łańcuch `MIGRATIONS` przy `load()`, potem
 *  natychmiastowy zapis. **Nowsza wersja (plik z nowszej aplikacji po cofnięciu Sparkle) → tryb
 *  tylko-do-odczytu: zero zapisów, plik nietknięty**, widoki puste (treści nowszego formatu nie
 *  interpretujemy), każda mutacja → `RoutineStoreError(409, "store-newer")`; konsumenci pokazują
 *  stan `store-newer` (detektor §4.1, kompakcja historii §3.4 wyłączona). Ten sam tryb (kod
 *  `store-read-only`) chroni dane, gdy migracja się nie uda albo pliku nie da się odczytać ani
 *  odłożyć — wtedy także nic nie nadpisujemy.
 *
 *  Sanityzacja (§5.2 ostatni punkt): każdy element czytany z białej listy pól, z typami i długościami
 *  jak w `validateDraft` (§6.3); element z błędem w treści (identyfikator, tytuł, projekt, szablon,
 *  placeholdery, `mode`, `trigger`/`reminder`, `from`, `evidence`, znaczniki czasu) jest pomijany
 *  (`dropped`), reszta działa. Błędne pola pomocnicze (`runs`, `snooze`, `notified`,
 *  `placeholders[].last`, `runId`, nadmiar list) są zerowane albo przycinane (`repaired`). Pola
 *  pochodne nie są brane z pliku: `templateRev = sha1(template)[:12]`, `fp = fingerprint(title,
 *  projectId)` (odcisk tytułu, §4.6 pkt 7a), `expiresAt = createdAt + 14 dni`; propozycja ma zawsze
 *  `mode: "default"` (R26). Nieznane klucze najwyższego poziomu i elementów nie przeżywają zapisu —
 *  każda zmiana schematu podbija `version`.
 *
 *  Zapis (§5.3): mutacje zmieniają pamięć synchronicznie, zapis idzie kolejką z odroczeniem 300 ms,
 *  atomowo (tmp + rename, 0600; wzorzec `settings-store.ts`), `flush()` zapisuje od razu (dla
 *  `RoutineService.close()`). Przed każdym zapisem sprawdzana jest wersja pliku na dysku: nowsza →
 *  tryb tylko-do-odczytu bez zapisu (pamięć zostaje do odczytu, mutacje odmawiają). Mutacja przed
 *  `load()` → `RoutineStoreError(503, "not-loaded")` (pusty magazyn nie może nadpisać prawdziwego
 *  pliku). Wszystko asynchronicznie, bez `*Sync`.
 *
 *  Granica z usługą (WP1-E10/E11): magazyn nie zna rejestru projektów D1 — `validateDraft` sprawdza
 *  kształt (`bad-<pole>`), a `projects.resolve(projectId)` (409 `project-not-registered`), peer guard
 *  i `RoutineError` są po stronie `routines.ts`; korzeń i etykietę projektu usługa podaje jako
 *  `ProjectRef`. Limity (`limit`), `stale`, `unknown-*`, `not-a-reminder` rzuca magazyn jako
 *  `RoutineStoreError(status, code)` — kody i statusy jak w tabeli tras spec D2 §6.2.
 *
 *  Poufność (§3.5, K0-32): logi niosą wyłącznie nazwy zdarzeń, liczby i kody błędów (`errno`),
 *  nigdy tytułów, szablonów, wartości placeholderów ani ścieżek. Wartość placeholdera wyglądająca
 *  na sekret (`looksSecret`) nie jest zapamiętywana jako `last` (podpowiedź leży w pliku jawnym
 *  tekstem). */
import { randomBytes } from "node:crypto";
import { chmod, mkdir, readFile, rename, stat, unlink, writeFile } from "node:fs/promises";
import { basename, dirname, isAbsolute } from "node:path";
import { PROJECT_ID_RE, TASK_ID_RE, validCommanderPrompt } from "@mc/shared/src/dock/text-rules";
import {
  FP_LENGTH, TEMPLATE_MAX_CHARS, TITLE_MAX_CHARS, checkPlaceholders, fill, fingerprint, line, looksSecret,
  templateRev, validPlaceholderValue,
} from "./routine-text";
import { REMINDER_TIME_RE, type Cadence } from "./routine-schedule";

// ── Stałe (spec D2 §5.1–5.3, §6.3) ──────────────────────────────────────────────────────────

/** Wersja formatu `routines.json`, którą ta aplikacja czyta i pisze (§5.2). */
export const SUPPORTED_VERSION = 1;

/** Migracja `raw` wersji `n` → wersja `n + 1` (wynik musi mieć `version: n + 1`). */
export type Migration = (raw: Record<string, unknown>) => Record<string, unknown>;
/** Łańcuch migracji: klucz = wersja źródłowa. W v1 pusty; mechanizm sprawdza test z migracją wstrzykniętą. */
export const MIGRATIONS: Readonly<Record<number, Migration>> = Object.freeze({});

const DAY_MS = 86_400_000;
/** Limity §5.3. */
export const MAX_ROUTINES = 50;
export const MAX_OPEN_PROPOSALS = 10;
export const MAX_DISMISSED = 200;
export const MAX_EXCLUDED = 50;
/** `evidence.ns`, `from.evidence`, `textFps`, `dismissed.ns`: ≤40 pozycji. */
export const MAX_EVIDENCE = 40;
export const MAX_SAMPLES = 3;
export const SAMPLE_MAX_CHARS = 120;
/** Propozycja żyje 14 dni, potem znika bez blokady (R19). */
export const PROPOSAL_TTL_MS = 14 * DAY_MS;
/** Odrzucenie blokuje identyczne polecenia przez 90 dni (R19). */
export const DISMISSED_TTL_MS = 90 * DAY_MS;
/** Odroczenie zapisu (§5.3). */
export const SAVE_DELAY_MS = 300;
/** Najdłuższa przerwa między ponowieniami nieudanego zapisu (ms). */
export const SAVE_RETRY_MAX_MS = 60_000;
/** Plik większy jest traktowany jak uszkodzony (w praktyce <200 KB, §5.3). */
export const STORE_MAX_BYTES = 4 * 1024 * 1024;
export const TITLE_MIN_CHARS = 3;
export const PLACEHOLDER_LABEL_MAX_CHARS = 40;
export const PLACEHOLDER_EXAMPLE_MAX_CHARS = 80;
export const PROJECT_LABEL_MAX_CHARS = 60;
export const REASON_MAX_CHARS = 200;
export const ROOT_MAX_CHARS = 4096;
/** Zadeklarowanych placeholderów (przed usunięciem nieużytych) najwyżej tyle — ochrona przed śmieciami. */
const MAX_DECLARED_PLACEHOLDERS = 16;
const MAX_DETECTOR_RUNS = 50;
const MAX_REJECTED_CLASSES = 32;
const MAX_LAST_ADDED = 1000;

export const ROUTINE_ID_RE = /^rt_[0-9a-f]{12}$/;
export const PROPOSAL_ID_RE = /^rp_[0-9a-f]{12}$/;
/** Identyfikator przebiegu detektora (`d_<ms>`, §5.1). */
export const RUN_ID_RE = /^d_\d{1,16}$/;
/** Data lokalna slotu (`YYYY-MM-DD`, `routine-schedule.ts` `dayKey`). */
export const SLOT_RE = /^\d{4}-\d{2}-\d{2}$/;
const FP_RE = new RegExp(`^[0-9a-f]{${FP_LENGTH}}$`);
/** Klasa błędu / pominięcia / odrzucenia detektora (`timeout`, `bad-output`, `weak`…). */
const CLASS_RE = /^[a-z][a-z0-9-]{0,39}$/;
/** Podpis wejścia detektora (sha1 hex, §4.1). */
const SIG_RE = /^[0-9a-f]{1,64}$/;
const CONTROL_RE = /\p{Cc}/u;

export const PERMISSION_MODES = ["default", "acceptEdits", "plan"] as const;
export const TRIGGERS = ["manual", "reminder"] as const;
export const CADENCES: readonly Cadence[] = ["daily", "weekdays", "weekly"];

// ── Typy (§5.1) ──────────────────────────────────────────────────────────────────────────────

/** Tryb uprawnień zadania (K0-17, R26) — wyłącznie to znaczenie słowa `mode` (R31). */
export type PermissionMode = (typeof PERMISSION_MODES)[number];
/** Harmonogram rutyny (R13, R31; w v1 projektu nazywał się `mode`). */
export type Trigger = (typeof TRIGGERS)[number];

export interface Reminder {
  cadence: Cadence;
  /** 1–7 (poniedziałek = 1), tylko dla `weekly`. */
  weekday?: number;
  /** `HH:MM`. */
  time: string;
}

export interface Placeholder {
  name: string;
  label: string;
  /** Przykład z najnowszego wystąpienia (może być pusty przy rutynie z edytora). */
  example: string;
}

export interface RoutinePlaceholder extends Placeholder {
  /** Ostatnio użyta wartość (podpowiedź przy uruchomieniu, R11). */
  last?: string;
}

export type RoutineFrom =
  | { kind: "proposal"; proposalId?: string; evidence: number[]; textFps: string[] }
  | { kind: "manual"; evidence: number[]; textFps: string[] };

export interface RoutineRuns {
  count: number;
  lastAt?: number;
  lastTaskId?: string;
}

export interface Routine {
  id: string;
  title: string;
  projectId: string;
  root: string;
  projectLabel: string;
  template: string;
  templateRev: string;
  placeholders: RoutinePlaceholder[];
  mode: PermissionMode;
  trigger: Trigger;
  reminder: Reminder | null;
  enabled: boolean;
  /** Odcisk tytułu `fingerprint(title, projectId)` (§4.6 pkt 7a). */
  fp: string;
  createdAt: number;
  updatedAt: number;
  from: RoutineFrom;
  runs: RoutineRuns;
  snooze?: { slot: string; until: number };
  notified?: { slot: string };
}

export interface ProposalEvidence {
  count: number;
  days: number;
  first: number;
  last: number;
  /** Numery `n` wpisów historii (≤40). */
  ns: number[];
  /** Odciski `fp` grup dowodów (≤40, K0-26). */
  textFps: string[];
  /** ≤3 próbki po ≤120 znaków. */
  samples: string[];
}

export interface Proposal {
  id: string;
  title: string;
  projectId: string;
  root: string;
  projectLabel: string;
  template: string;
  templateRev: string;
  placeholders: Placeholder[];
  /** Propozycja zawsze `default` (R26: model trybu nie proponuje). */
  mode: "default";
  trigger: Trigger;
  reminder: Reminder | null;
  evidence: ProposalEvidence;
  reason: string;
  fp: string;
  createdAt: number;
  expiresAt: number;
  runId?: string;
}

export interface Dismissed {
  fp: string;
  title: string;
  projectId: string;
  ns: number[];
  textFps: string[];
  at: number;
}

export interface Excluded {
  projectId: string;
  root: string;
  at: number;
}

export interface DetectorState {
  runs: number[];
  manualRuns: number[];
  lastRunAt: number | null;
  lastOkAt: number | null;
  lastSig: string | null;
  lastError: string | null;
  lastSkip: string | null;
  lastAdded: number;
  lastRejected: Record<string, number>;
  lastUsage: { input: number; output: number } | null;
  historyMark: number;
  importedAt: number | null;
  importStats: { files: number; entries: number } | null;
}

/** Szkic rutyny po walidacji (§6.2 `Draft`; `mode` domyślnie `default`, `reminder: null` przy `manual`). */
export interface Draft {
  title: string;
  projectId: string;
  template: string;
  placeholders: Placeholder[];
  mode: PermissionMode;
  trigger: Trigger;
  reminder: Reminder | null;
}

/** Korzeń i etykieta projektu z rejestru D1 (podaje usługa; magazyn nie zna rejestru). */
export interface ProjectRef {
  root: string;
  label?: string | null;
}

/** Propozycja z weryfikacji detektora (§4.6) do `addProposals`; `mode` ignorowany (zawsze `default`). */
export interface ProposalInput {
  title: string;
  projectId: string;
  root: string;
  projectLabel?: string;
  template: string;
  placeholders?: { name: string; label?: string; example?: string }[];
  trigger: Trigger;
  reminder?: { cadence: string; weekday?: number | null; time: string } | null;
  evidence: ProposalEvidence;
  reason?: string;
}

/** Zawartość pliku `routines.json` v1. */
export interface RoutinesFileV1 {
  version: typeof SUPPORTED_VERSION;
  rev: number;
  routines: Routine[];
  proposals: Proposal[];
  dismissed: Dismissed[];
  excluded: Excluded[];
  detector: DetectorState;
}

export type ReadOnlyReason = "newer" | "migrate-failed" | "unreadable";

// ── Błędy ────────────────────────────────────────────────────────────────────────────────────

export type DraftError =
  | "bad-draft" | "bad-title" | "bad-project" | "bad-template" | "bad-placeholder" | "bad-mode" | "bad-trigger" | "bad-reminder";

export type RoutineStoreErrorCode =
  | DraftError
  | "not-loaded" | "store-newer" | "store-read-only" | "limit" | "unknown-routine" | "unknown-proposal" | "stale"
  | "not-a-reminder" | "bad-root" | "bad-enabled" | "bad-task-id" | "bad-snooze" | "bad-slot" | "bad-detector";

/** Odmowa mutacji. `status` jak w tabeli tras spec D2 §6.2 (usługa mapuje 1:1 na `RoutineError`);
 *  `message` = kod; `extra` tylko nazwy (pole, placeholder, klasa) — nigdy treść. */
export class RoutineStoreError extends Error {
  constructor(readonly status: number, readonly code: RoutineStoreErrorCode, readonly extra: Record<string, string> = {}) {
    super(code);
    this.name = "RoutineStoreError";
  }
}

// ── Pomocnicze ───────────────────────────────────────────────────────────────────────────────

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const has = (o: object, k: string) => Object.prototype.hasOwnProperty.call(o, k);
const clone = <T>(v: T): T => structuredClone(v);
const cps = (s: string) => Array.from(s).length;
const isNonNegInt = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
/** Znacznik czasu: dodatnia, bezpieczna liczba całkowita ms od epoki. */
const isMs = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v > 0;
const isMode = (v: unknown): v is PermissionMode => (PERMISSION_MODES as readonly unknown[]).includes(v);
const isCadence = (v: unknown): v is Cadence => (CADENCES as readonly unknown[]).includes(v);
const errCode = (e: unknown): string => {
  const c = (e as { code?: unknown } | null)?.code;
  return typeof c === "string" && /^[A-Z0-9_]{1,24}$/.test(c) ? c : "unknown";
};

/** Korzeń projektu: ścieżka absolutna ≤4096 znaków bez znaków sterujących (realpath robi wołający). */
export function validRoot(v: unknown): v is string {
  return typeof v === "string" && v.length <= ROOT_MAX_CHARS && isAbsolute(v) && !CONTROL_RE.test(v);
}

function projectLabelOf(label: unknown, root: string): string {
  const l = typeof label === "string" ? line(label, PROJECT_LABEL_MAX_CHARS) : "";
  return l || line(basename(root), PROJECT_LABEL_MAX_CHARS) || root.slice(0, PROJECT_LABEL_MAX_CHARS);
}

/** Lista unikalnych odcisków 12 hex, ≤40 (`changed` = coś odpadło). */
function fpList(v: unknown): { list: string[]; changed: boolean } {
  if (!Array.isArray(v)) return { list: [], changed: v !== undefined };
  const out: string[] = [];
  for (const x of v) if (typeof x === "string" && FP_RE.test(x) && !out.includes(x)) out.push(x);
  const list = out.slice(0, MAX_EVIDENCE);
  return { list, changed: list.length !== v.length };
}

/** Lista unikalnych numerów wpisów historii (liczby całkowite ≥0), ≤40. */
function nsList(v: unknown): { list: number[]; changed: boolean } {
  if (!Array.isArray(v)) return { list: [], changed: v !== undefined };
  const seen = new Set<number>();
  const out: number[] = [];
  for (const x of v) if (isNonNegInt(x) && !seen.has(x)) { seen.add(x); out.push(x); }
  const list = out.slice(0, MAX_EVIDENCE);
  return { list, changed: list.length !== v.length };
}

function sampleList(v: unknown): { list: string[]; changed: boolean } {
  if (!Array.isArray(v)) return { list: [], changed: v !== undefined };
  const out: string[] = [];
  for (const x of v) {
    const s = typeof x === "string" ? line(x, SAMPLE_MAX_CHARS) : "";
    if (s) out.push(s);
  }
  const list = out.slice(0, MAX_SAMPLES);
  return { list, changed: list.length !== v.length };
}

// ── Walidacja szkicu (§6.3; jedna funkcja dla approve, create, update, wyniku modelu i odczytu) ──

export type DraftResult =
  | { ok: true; draft: Draft }
  | { ok: false; error: DraftError; reason?: "secret" | "prompt" | "too-long" | "empty"; name?: string };

function badDraft(error: DraftError, more: { reason?: "secret" | "prompt" | "too-long" | "empty"; name?: string } = {}): DraftResult {
  return { ok: false, error, ...more };
}

function parseReminder(v: unknown): Reminder | null {
  if (!isObj(v) || !isCadence(v.cadence) || typeof v.time !== "string" || !REMINDER_TIME_RE.test(v.time)) return null;
  if (v.cadence !== "weekly") return { cadence: v.cadence, time: v.time };
  const wd = v.weekday;
  if (typeof wd !== "number" || !Number.isInteger(wd) || wd < 1 || wd > 7) return null;
  return { cadence: "weekly", weekday: wd, time: v.time };
}

/** Walidacja i normalizacja szkicu rutyny (spec D2 §6.3, §4.6 pkt 3–6) — **bez** rejestru D1
 *  (`project-not-registered` sprawdza usługa). Normalizuje: tytuł `line(…, 60)` (≥3 znaki),
 *  szablon `\r\n` → `\n` i `trim`, etykieta pusta → nazwa placeholdera, przykład `line(…, 80)`,
 *  zadeklarowane nieużyte placeholdery usuwane (kolejność = pierwsze użycie w szablonie), `mode`
 *  brak/`null` → `default`, `weekday` tylko dla `weekly`. Odrzuca (`bad-<pole>`): szablon pusty,
 *  >2000 znaków, ze znamionami sekretu (`reason: "secret"`), którego wypełnienie przykładami nie
 *  przechodzi `validCommanderPrompt` (`reason: "prompt"`; przykład pusty → nazwa placeholdera jako
 *  wartość próbna); placeholder zły, niezadeklarowany, zduplikowany, >4 użytych albo z przykładem
 *  wyglądającym na sekret (`name`); `mode` spoza `default|acceptEdits|plan` (także
 *  `bypassPermissions`); `trigger` spoza `manual|reminder`; `reminder` przy `manual` albo zły /
 *  brak przy `reminder`. */
export function validateDraft(raw: unknown): DraftResult {
  if (!isObj(raw)) return badDraft("bad-draft");
  const title = typeof raw.title === "string" ? line(raw.title, TITLE_MAX_CHARS) : "";
  if (cps(title) < TITLE_MIN_CHARS) return badDraft("bad-title");
  if (typeof raw.projectId !== "string" || !PROJECT_ID_RE.test(raw.projectId)) return badDraft("bad-project");
  if (typeof raw.template !== "string") return badDraft("bad-template");
  const template = raw.template.replace(/\r\n?/g, "\n").trim();
  if (!template) return badDraft("bad-template", { reason: "empty" });
  if (template.length > TEMPLATE_MAX_CHARS) return badDraft("bad-template", { reason: "too-long" });
  if (looksSecret(template)) return badDraft("bad-template", { reason: "secret" });

  const declaredRaw = raw.placeholders === undefined || raw.placeholders === null ? [] : raw.placeholders;
  if (!Array.isArray(declaredRaw) || declaredRaw.length > MAX_DECLARED_PLACEHOLDERS) return badDraft("bad-placeholder");
  const declared: Obj[] = [];
  for (const p of declaredRaw) {
    if (!isObj(p)) return badDraft("bad-placeholder");
    if ((p.label !== undefined && typeof p.label !== "string") || (p.example !== undefined && typeof p.example !== "string")) {
      return badDraft("bad-placeholder", { name: typeof p.name === "string" ? line(p.name, 24) : "?" });
    }
    declared.push(p);
  }
  const check = checkPlaceholders(template, declared.map((p) => p.name));
  if (!check.ok) {
    const name = check.invalid[0] ?? check.undeclared[0] ?? check.duplicates[0] ?? check.used[4] ?? "?";
    return badDraft("bad-placeholder", { name: line(name, 24) });
  }
  const placeholders: Placeholder[] = [];
  for (const name of check.used) {
    const p = declared.find((d) => d.name === name) as Obj;
    const label = typeof p.label === "string" ? line(p.label, PLACEHOLDER_LABEL_MAX_CHARS) : "";
    const example = typeof p.example === "string" ? line(p.example, PLACEHOLDER_EXAMPLE_MAX_CHARS) : "";
    if (example && looksSecret(example)) return badDraft("bad-placeholder", { reason: "secret", name });
    placeholders.push({ name, label: label || name, example });
  }
  const values: Record<string, string> = {};
  for (const p of placeholders) values[p.name] = validPlaceholderValue(p.example) ? p.example : p.name;
  const filled = fill(template, values);
  if (!filled.ok || !validCommanderPrompt(filled.text)) return badDraft("bad-template", { reason: "prompt" });

  let mode: PermissionMode = "default";
  if (raw.mode !== undefined && raw.mode !== null) {
    if (!isMode(raw.mode)) return badDraft("bad-mode");
    mode = raw.mode;
  }
  if (raw.trigger !== "manual" && raw.trigger !== "reminder") return badDraft("bad-trigger");
  let reminder: Reminder | null = null;
  if (raw.trigger === "manual") {
    if (raw.reminder !== undefined && raw.reminder !== null) return badDraft("bad-reminder");
  } else {
    reminder = parseReminder(raw.reminder);
    if (!reminder) return badDraft("bad-reminder");
  }
  return { ok: true, draft: { title, projectId: raw.projectId, template, placeholders, mode, trigger: raw.trigger, reminder } };
}

function mustDraft(raw: unknown): Draft {
  const r = validateDraft(raw);
  if (r.ok) return r.draft;
  const extra: Record<string, string> = {};
  if (r.reason) extra.reason = r.reason;
  if (r.name) extra.name = r.name;
  throw new RoutineStoreError(400, r.error, extra);
}

function mustProject(p: unknown): { root: string; label: string } {
  if (!isObj(p) || !validRoot(p.root)) throw new RoutineStoreError(400, "bad-root");
  return { root: p.root, label: projectLabelOf(p.label, p.root) };
}

function draftOf(x: Routine | Proposal): Draft {
  return {
    title: x.title, projectId: x.projectId, template: x.template,
    placeholders: x.placeholders.map((p) => ({ name: p.name, label: p.label, example: p.example })),
    mode: x.mode, trigger: x.trigger, reminder: x.reminder ? { ...x.reminder } : null,
  };
}

/** Siła propozycji przy limicie 10 (§4.6 pkt 8): `count`, potem `days`; przy remisie starsza zostaje. */
function strongerFirst(a: Proposal, b: Proposal): number {
  return b.evidence.count - a.evidence.count || b.evidence.days - a.evidence.days || a.createdAt - b.createdAt;
}

// ── Sanityzacja odczytu (§5.2) ───────────────────────────────────────────────────────────────

interface Tally { dropped: number; repaired: number }

function sanitizeRunsField(v: unknown, t: Tally): RoutineRuns {
  if (v === undefined) return { count: 0 };
  if (!isObj(v)) { t.repaired++; return { count: 0 }; }
  const runs: RoutineRuns = { count: 0 };
  if (isNonNegInt(v.count)) runs.count = v.count; else t.repaired++;
  if (v.lastAt !== undefined) { if (isMs(v.lastAt)) runs.lastAt = v.lastAt; else t.repaired++; }
  if (v.lastTaskId !== undefined) {
    if (typeof v.lastTaskId === "string" && TASK_ID_RE.test(v.lastTaskId)) runs.lastTaskId = v.lastTaskId; else t.repaired++;
  }
  return runs;
}

function sanitizeFrom(v: unknown, t: Tally): RoutineFrom | null {
  if (!isObj(v) || (v.kind !== "proposal" && v.kind !== "manual")) return null;
  if (v.kind === "manual") {
    if ((Array.isArray(v.evidence) && v.evidence.length) || (Array.isArray(v.textFps) && v.textFps.length)) t.repaired++;
    return { kind: "manual", evidence: [], textFps: [] };
  }
  const ns = nsList(v.evidence);
  const fps = fpList(v.textFps);
  if (ns.changed || fps.changed) t.repaired++;
  const from: RoutineFrom = { kind: "proposal", evidence: ns.list, textFps: fps.list };
  if (v.proposalId !== undefined) {
    if (typeof v.proposalId === "string" && PROPOSAL_ID_RE.test(v.proposalId)) from.proposalId = v.proposalId; else t.repaired++;
  }
  return from;
}

function sanitizeSlotted(v: unknown, t: Tally, withUntil: boolean): { slot: string; until?: number } | undefined {
  if (v === undefined) return undefined;
  if (!isObj(v) || typeof v.slot !== "string" || !SLOT_RE.test(v.slot) || (withUntil && !isMs(v.until))) { t.repaired++; return undefined; }
  return withUntil ? { slot: v.slot, until: v.until as number } : { slot: v.slot };
}

function sanitizeRoutine(v: unknown, t: Tally): Routine | null {
  if (!isObj(v) || typeof v.id !== "string" || !ROUTINE_ID_RE.test(v.id)) return null;
  const d = validateDraft(v);
  if (!d.ok || !validRoot(v.root) || !isMs(v.createdAt)) return null;
  const enabled = v.enabled === undefined ? true : v.enabled;
  if (typeof enabled !== "boolean") return null;
  const from = sanitizeFrom(v.from, t);
  if (!from) return null;
  const draft = d.draft;
  const createdAt = v.createdAt;
  let updatedAt = createdAt;
  if (isMs(v.updatedAt) && v.updatedAt >= createdAt) updatedAt = v.updatedAt; else t.repaired++;
  if (typeof v.projectLabel !== "string" || !line(v.projectLabel, PROJECT_LABEL_MAX_CHARS)) t.repaired++;
  const stored = Array.isArray(v.placeholders) ? v.placeholders.filter(isObj) : [];
  const placeholders: RoutinePlaceholder[] = draft.placeholders.map((p) => {
    const out: RoutinePlaceholder = { ...p };
    const last = stored.find((s) => s.name === p.name)?.last;
    if (last !== undefined) {
      if (validPlaceholderValue(last) && !looksSecret(last)) out.last = last.trim(); else t.repaired++;
    }
    return out;
  });
  const r: Routine = {
    id: v.id, title: draft.title, projectId: draft.projectId, root: v.root,
    projectLabel: projectLabelOf(v.projectLabel, v.root),
    template: draft.template, templateRev: templateRev(draft.template), placeholders,
    mode: draft.mode, trigger: draft.trigger, reminder: draft.reminder, enabled,
    fp: fingerprint(draft.title, draft.projectId), createdAt, updatedAt, from,
    runs: sanitizeRunsField(v.runs, t),
  };
  const snooze = sanitizeSlotted(v.snooze, t, true);
  if (snooze) r.snooze = snooze as { slot: string; until: number };
  const notified = sanitizeSlotted(v.notified, t, false);
  if (notified) r.notified = { slot: notified.slot };
  return r;
}

/** Dowody propozycji: liczby ≥1, `first ≤ last`; listy przycinane do limitów. */
function sanitizeEvidence(v: unknown, t: Tally | null): ProposalEvidence | null {
  if (!isObj(v) || !isNonNegInt(v.count) || v.count < 1 || !isNonNegInt(v.days) || v.days < 1) return null;
  if (!isMs(v.first) || !isMs(v.last) || v.last < v.first) return null;
  const ns = nsList(v.ns);
  const fps = fpList(v.textFps);
  const samples = sampleList(v.samples);
  if (t && (ns.changed || fps.changed || samples.changed)) t.repaired++;
  return { count: v.count, days: v.days, first: v.first, last: v.last, ns: ns.list, textFps: fps.list, samples: samples.list };
}

/** Propozycja z pliku albo z detektora (`t === null`: wejście `addProposals`, bez liczenia napraw). */
function buildProposal(v: unknown, t: Tally | null, idAndTimes: { id: string; createdAt: number } | null): Proposal | null {
  if (!isObj(v)) return null;
  let id: string;
  let createdAt: number;
  if (idAndTimes) ({ id, createdAt } = idAndTimes);
  else {
    if (typeof v.id !== "string" || !PROPOSAL_ID_RE.test(v.id) || !isMs(v.createdAt)) return null;
    id = v.id;
    createdAt = v.createdAt;
  }
  // R26: propozycja ma zawsze `default` — inny zapis w pliku to naprawa, nie odrzucenie.
  if (t && v.mode !== undefined && v.mode !== "default") t.repaired++;
  const d = validateDraft({ ...v, mode: undefined });
  if (!d.ok || !validRoot(v.root)) return null;
  const evidence = sanitizeEvidence(v.evidence, t);
  if (!evidence) return null;
  const draft = d.draft;
  const p: Proposal = {
    id, title: draft.title, projectId: draft.projectId, root: v.root, projectLabel: projectLabelOf(v.projectLabel, v.root),
    template: draft.template, templateRev: templateRev(draft.template), placeholders: draft.placeholders,
    mode: "default", trigger: draft.trigger, reminder: draft.reminder, evidence,
    reason: typeof v.reason === "string" ? line(v.reason, REASON_MAX_CHARS) : "",
    fp: fingerprint(draft.title, draft.projectId), createdAt, expiresAt: createdAt + PROPOSAL_TTL_MS,
  };
  if (t && v.reason !== undefined && typeof v.reason !== "string") t.repaired++;
  if (v.runId !== undefined) {
    if (typeof v.runId === "string" && RUN_ID_RE.test(v.runId)) p.runId = v.runId; else if (t) t.repaired++;
  }
  return p;
}

function sanitizeDismissed(v: unknown, t: Tally): Dismissed | null {
  if (!isObj(v) || typeof v.title !== "string" || typeof v.projectId !== "string" || !PROJECT_ID_RE.test(v.projectId) || !isMs(v.at)) return null;
  const title = line(v.title, TITLE_MAX_CHARS);
  if (cps(title) < TITLE_MIN_CHARS) return null;
  const ns = nsList(v.ns);
  const fps = fpList(v.textFps);
  if (ns.changed || fps.changed) t.repaired++;
  return { fp: fingerprint(title, v.projectId), title, projectId: v.projectId, ns: ns.list, textFps: fps.list, at: v.at };
}

function sanitizeExcluded(v: unknown): Excluded | null {
  if (!isObj(v) || typeof v.projectId !== "string" || !PROJECT_ID_RE.test(v.projectId) || !validRoot(v.root) || !isMs(v.at)) return null;
  return { projectId: v.projectId, root: v.root, at: v.at };
}

// Pola stanu detektora: każde z własnym walidatorem (odczyt: zły → domyślny; `updateDetector`: zły → odmowa).
type DetectorCheck = { [K in keyof DetectorState]: (v: unknown) => DetectorState[K] | undefined };

const msOrNull = (v: unknown): number | null | undefined => (v === null ? null : isMs(v) ? v : undefined);
const classOrNull = (v: unknown): string | null | undefined => (v === null ? null : typeof v === "string" && CLASS_RE.test(v) ? v : undefined);
const msListCheck = (v: unknown): number[] | undefined => {
  if (!Array.isArray(v) || !v.every(isMs)) return undefined;
  return (v as number[]).slice().sort((a, b) => a - b).slice(-MAX_DETECTOR_RUNS);
};

const DETECTOR_CHECK: DetectorCheck = {
  runs: msListCheck,
  manualRuns: msListCheck,
  lastRunAt: msOrNull,
  lastOkAt: msOrNull,
  lastSig: (v) => (v === null ? null : typeof v === "string" && SIG_RE.test(v) ? v : undefined),
  lastError: classOrNull,
  lastSkip: classOrNull,
  lastAdded: (v) => (isNonNegInt(v) && v <= MAX_LAST_ADDED ? v : undefined),
  lastRejected: (v) => {
    if (!isObj(v)) return undefined;
    const keys = Object.keys(v);
    if (keys.length > MAX_REJECTED_CLASSES || !keys.every((k) => CLASS_RE.test(k) && isNonNegInt(v[k]))) return undefined;
    const out: Record<string, number> = {};
    for (const k of keys) out[k] = v[k] as number;
    return out;
  },
  lastUsage: (v) => (v === null ? null : isObj(v) && isNonNegInt(v.input) && isNonNegInt(v.output) ? { input: v.input, output: v.output } : undefined),
  historyMark: (v) => (isNonNegInt(v) ? v : undefined),
  importedAt: msOrNull,
  importStats: (v) => (v === null ? null : isObj(v) && isNonNegInt(v.files) && isNonNegInt(v.entries) ? { files: v.files, entries: v.entries } : undefined),
};
const DETECTOR_KEYS = Object.keys(DETECTOR_CHECK) as (keyof DetectorState)[];

/** Stan detektora pustego magazynu (także po „Zapomnij wszystko”, łącznie z `importedAt`). */
export function emptyDetector(): DetectorState {
  return {
    runs: [], manualRuns: [], lastRunAt: null, lastOkAt: null, lastSig: null, lastError: null, lastSkip: null,
    lastAdded: 0, lastRejected: {}, lastUsage: null, historyMark: 0, importedAt: null, importStats: null,
  };
}

function sanitizeDetector(v: unknown, t: Tally): DetectorState {
  const out = emptyDetector();
  if (v === undefined) return out;
  if (!isObj(v)) { t.repaired++; return out; }
  for (const k of DETECTOR_KEYS) {
    if (v[k] === undefined) continue;
    const val = DETECTOR_CHECK[k](v[k]);
    if (val === undefined) { t.repaired++; continue; }
    (out as unknown as Obj)[k] = val;
  }
  return out;
}

function emptyFile(rev: number): RoutinesFileV1 {
  return { version: SUPPORTED_VERSION, rev, routines: [], proposals: [], dismissed: [], excluded: [], detector: emptyDetector() };
}

function listOf(v: unknown, t: Tally): unknown[] {
  if (Array.isArray(v)) return v;
  if (v !== undefined) t.repaired++;
  return [];
}

/** Treść pliku (po migracjach) → magazyn v1; elementy ze złą treścią pomijane, limity egzekwowane. */
export function sanitizeFile(raw: Obj): { data: RoutinesFileV1; dropped: number; repaired: number } {
  const t: Tally = { dropped: 0, repaired: 0 };
  let rev = 0;
  if (isNonNegInt(raw.rev)) rev = raw.rev; else if (raw.rev !== undefined) t.repaired++;

  const routines: Routine[] = [];
  for (const x of listOf(raw.routines, t)) {
    const r = sanitizeRoutine(x, t);
    if (!r || routines.some((o) => o.id === r.id) || routines.length >= MAX_ROUTINES) { t.dropped++; continue; }
    routines.push(r);
  }

  const proposals: Proposal[] = [];
  for (const x of listOf(raw.proposals, t)) {
    const p = buildProposal(x, t, null);
    if (!p || proposals.some((o) => o.id === p.id)) { t.dropped++; continue; }
    proposals.push(p);
  }
  if (proposals.length > MAX_OPEN_PROPOSALS) {
    const keep = new Set(proposals.slice().sort(strongerFirst).slice(0, MAX_OPEN_PROPOSALS));
    t.dropped += proposals.length - keep.size;
    proposals.splice(0, proposals.length, ...proposals.filter((p) => keep.has(p)));
  }

  let dismissed: Dismissed[] = [];
  for (const x of listOf(raw.dismissed, t)) {
    const d = sanitizeDismissed(x, t);
    if (!d) { t.dropped++; continue; }
    dismissed.push(d);
  }
  if (dismissed.length > MAX_DISMISSED) {
    t.dropped += dismissed.length - MAX_DISMISSED;
    dismissed = dismissed.slice().sort((a, b) => a.at - b.at).slice(-MAX_DISMISSED);
  }

  const excluded: Excluded[] = [];
  for (const x of listOf(raw.excluded, t)) {
    const e = sanitizeExcluded(x);
    if (!e || excluded.some((o) => o.projectId === e.projectId) || excluded.length >= MAX_EXCLUDED) { t.dropped++; continue; }
    excluded.push(e);
  }

  const detector = sanitizeDetector(raw.detector, t);
  return { data: { version: SUPPORTED_VERSION, rev, routines, proposals, dismissed, excluded, detector }, ...t };
}

function migrate(raw: Obj, from: number, to: number, migrations: Readonly<Record<number, Migration>>): Obj {
  let cur = raw;
  for (let v = from; v < to; v++) {
    const m = migrations[v];
    if (!m) throw new Error(`no migration ${v}`);
    const next = m(structuredClone(cur));
    if (!isObj(next) || next.version !== v + 1) throw new Error(`bad migration ${v}`);
    cur = next;
  }
  return cur;
}

async function diskVersion(file: string): Promise<number | null> {
  try {
    const parsed: unknown = JSON.parse(await readFile(file, "utf8"));
    return isObj(parsed) && typeof parsed.version === "number" && Number.isInteger(parsed.version) ? parsed.version : null;
  } catch { return null; }
}

// ── Magazyn ──────────────────────────────────────────────────────────────────────────────────

export interface RoutineStoreOptions {
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
  now?: () => number;
  /** Odroczenie zapisu (domyślnie 300 ms). */
  saveDelayMs?: number;
  /** Wersja, którą magazyn czyta i pisze (domyślnie `SUPPORTED_VERSION`) — tylko testy mechanizmu migracji. */
  schemaVersion?: number;
  /** Łańcuch migracji (domyślnie `MIGRATIONS`) — tylko testy mechanizmu migracji. */
  migrations?: Readonly<Record<number, Migration>>;
}

export interface StoreStats {
  /** Elementy pominięte przy ostatnim `load()`. */
  dropped: number;
  /** Pola pomocnicze wyzerowane / listy przycięte przy ostatnim `load()`. */
  repaired: number;
  /** Nieudane zapisy od `load()` (klasa w logu `routines.save-failed`). */
  saveErrors: number;
}

export class RoutineStore {
  private data: RoutinesFileV1 = emptyFile(0);
  private loaded = false;
  private roReason: ReadOnlyReason | null = null;
  private fileVer: number | null = null;
  private gen = 0;
  private savedGen = 0;
  private timer: ReturnType<typeof setTimeout> | null = null;
  /** Kolejne nieudane zapisy z rzędu: ponowienie po saveDelayMs · 2^n (najwyżej SAVE_RETRY_MAX_MS). */
  private failStreak = 0;
  private queue: Promise<void> = Promise.resolve();
  private counters: StoreStats = { dropped: 0, repaired: 0, saveErrors: 0 };
  private readonly log: NonNullable<RoutineStoreOptions["log"]>;
  private readonly now: () => number;
  private readonly saveDelayMs: number;
  private readonly target: number;
  private readonly migrations: Readonly<Record<number, Migration>>;

  constructor(readonly file: string, opts: RoutineStoreOptions = {}) {
    this.log = opts.log ?? (() => undefined);
    this.now = opts.now ?? Date.now;
    this.saveDelayMs = opts.saveDelayMs ?? SAVE_DELAY_MS;
    this.target = opts.schemaVersion ?? SUPPORTED_VERSION;
    this.migrations = opts.migrations ?? MIGRATIONS;
  }

  // ── odczyt ──

  /** Odczyt z dysku. Ponowny `load()` najpierw zapisuje zaległe zmiany (`flush`), potem czyta plik od nowa. */
  async load(): Promise<void> {
    await this.flush();
    this.loaded = false;
    this.roReason = null;
    this.fileVer = null;
    this.data = emptyFile(0);
    this.gen = 0;
    this.savedGen = 0;
    this.counters = { dropped: 0, repaired: 0, saveErrors: 0 };
    this.failStreak = 0;

    let text: string;
    try {
      const st = await stat(this.file);
      if (!st.isFile() || st.size > STORE_MAX_BYTES) { await this.setAside(); return; }
      text = await readFile(this.file, "utf8");
    } catch (e) {
      if (errCode(e) === "ENOENT") { this.loaded = true; return; }
      this.enterReadOnly("unreadable", { code: errCode(e) });
      this.loaded = true;
      return;
    }
    let parsed: unknown;
    try { parsed = JSON.parse(text); } catch { parsed = undefined; }
    if (!isObj(parsed) || typeof parsed.version !== "number" || !Number.isInteger(parsed.version) || parsed.version < 1) {
      await this.setAside();
      return;
    }
    const version = parsed.version;
    this.fileVer = version;
    if (version > this.target) {
      this.log("routines.newer-version", { version });
      this.enterReadOnly("newer", { version });
      this.loaded = true;
      return;
    }
    let raw: Obj = parsed;
    const migrated = version < this.target;
    if (migrated) {
      try { raw = migrate(parsed, version, this.target, this.migrations); }
      catch {
        this.log("routines.migrate-failed", { from: version, to: this.target });
        this.enterReadOnly("migrate-failed", { version });
        this.loaded = true;
        return;
      }
    }
    const { data, dropped, repaired } = sanitizeFile(raw);
    this.data = data;
    this.counters.dropped = dropped;
    this.counters.repaired = repaired;
    if (dropped || repaired) this.log("routines.sanitized", { dropped, repaired });
    this.loaded = true;
    if (this.pruneData(this.now())) { this.data.rev++; this.gen++; }
    if (migrated) {
      this.log("routines.migrated", { from: version, to: this.target });
      this.gen++;
      await this.flush();
    } else if (this.gen !== this.savedGen) this.schedule();
  }

  /** Uszkodzony plik → `routines.json.bad-<ts>` i pusty v1; nieudane odłożenie → tylko odczyt (nie nadpisujemy). */
  private async setAside(): Promise<void> {
    try {
      await rename(this.file, `${this.file}.bad-${this.now()}`);
      this.log("routines.corrupt");
    } catch (e) {
      this.enterReadOnly("unreadable", { code: errCode(e) });
    }
    this.loaded = true;
  }

  private enterReadOnly(reason: ReadOnlyReason, fields: Record<string, string | number> = {}): void {
    if (this.roReason) return;
    this.roReason = reason;
    this.cancelTimer();
    this.log("routines.read-only", { reason, ...fields });
  }

  /** `load()` zakończone. */
  get isLoaded(): boolean { return this.loaded; }
  /** Tryb tylko-do-odczytu (zero zapisów); `readOnlyReason` mówi dlaczego. */
  get readOnly(): boolean { return this.roReason !== null; }
  get readOnlyReason(): ReadOnlyReason | null { return this.roReason; }
  /** `version` z pliku przy ostatnim `load()` (`null` = brak pliku albo uszkodzony). */
  get fileVersion(): number | null { return this.fileVer; }
  /** Trwały, monotoniczny licznik zmian (strona przeładowuje listę przy zmianie, R15). */
  get rev(): number { return this.data.rev; }
  get stats(): StoreStats { return { ...this.counters }; }
  /** Zmiany w pamięci, których jeszcze nie ma na dysku (zapis odroczony albo nieudany). */
  get unsaved(): boolean { return this.gen !== this.savedGen; }

  routines(): Routine[] { return clone(this.data.routines); }
  routine(id: string): Routine | null {
    const r = this.data.routines.find((x) => x.id === id);
    return r ? clone(r) : null;
  }
  /** Otwarte propozycje (wygasłe pomijane także przed `prune()`). */
  proposals(): Proposal[] {
    const now = this.now();
    return clone(this.data.proposals.filter((p) => p.expiresAt > now));
  }
  proposal(id: string): Proposal | null {
    const now = this.now();
    const p = this.data.proposals.find((x) => x.id === id && x.expiresAt > now);
    return p ? clone(p) : null;
  }
  /** Odrzucone w ciągu ostatnich 90 dni (R19). */
  dismissed(): Dismissed[] {
    const now = this.now();
    return clone(this.data.dismissed.filter((d) => d.at + DISMISSED_TTL_MS > now));
  }
  excluded(): Excluded[] { return clone(this.data.excluded); }
  isExcluded(projectId: string): boolean { return this.data.excluded.some((e) => e.projectId === projectId); }
  detector(): DetectorState { return clone(this.data.detector); }

  // ── mutacje (pamięć synchronicznie, zapis odroczony) ──

  /** Rutyna utworzona ręcznie (`POST /api/routines/create`): `from.kind = "manual"`, puste dowody. */
  createRoutine(draftRaw: unknown, project: ProjectRef): Routine {
    const d = this.begin();
    const draft = mustDraft(draftRaw);
    const proj = mustProject(project);
    if (d.routines.length >= MAX_ROUTINES) throw new RoutineStoreError(409, "limit");
    const r = this.buildRoutine(draft, proj, { kind: "manual", evidence: [], textFps: [] });
    d.routines.push(r);
    this.commit();
    return clone(r);
  }

  /** Zatwierdzenie propozycji (R25): `expect` musi równać się `templateRev` pokazanego podglądu.
   *  `edits` (pełny `Draft`) zastępuje treść; zmiana projektu wymaga `project` z rejestru. Rutyna
   *  dziedziczy `evidence.ns` i `evidence.textFps` w `from` (K0-26); propozycja znika. */
  approveProposal(id: string, opts: { expect: unknown; edits?: unknown; project?: ProjectRef }): Routine {
    const d = this.begin();
    const i = d.proposals.findIndex((p) => p.id === id);
    if (i < 0) throw new RoutineStoreError(404, "unknown-proposal");
    const p = d.proposals[i];
    if (opts.expect !== p.templateRev) throw new RoutineStoreError(409, "stale");
    const draft = opts.edits === undefined ? draftOf(p) : mustDraft(opts.edits);
    let proj = { root: p.root, label: p.projectLabel };
    if (opts.project !== undefined) proj = mustProject(opts.project);
    else if (draft.projectId !== p.projectId) throw new RoutineStoreError(400, "bad-project");
    if (d.routines.length >= MAX_ROUTINES) throw new RoutineStoreError(409, "limit");
    const r = this.buildRoutine(draft, proj, {
      kind: "proposal", proposalId: p.id, evidence: p.evidence.ns.slice(0, MAX_EVIDENCE), textFps: p.evidence.textFps.slice(0, MAX_EVIDENCE),
    });
    d.proposals.splice(i, 1);
    d.routines.push(r);
    this.commit();
    return clone(r);
  }

  /** Odrzucenie (R19): propozycja → `dismissed` z `fp`, ≤40 `ns` i ≤40 `textFps`; nadmiar ponad 200 od najstarszych. */
  dismissProposal(id: string): Dismissed {
    const d = this.begin();
    const i = d.proposals.findIndex((p) => p.id === id);
    if (i < 0) throw new RoutineStoreError(404, "unknown-proposal");
    const p = d.proposals[i];
    const entry: Dismissed = {
      fp: p.fp, title: p.title, projectId: p.projectId, ns: p.evidence.ns.slice(0, MAX_EVIDENCE),
      textFps: p.evidence.textFps.slice(0, MAX_EVIDENCE), at: this.now(),
    };
    d.proposals.splice(i, 1);
    d.dismissed.push(entry);
    if (d.dismissed.length > MAX_DISMISSED) {
      d.dismissed.sort((a, b) => a.at - b.at);
      d.dismissed.splice(0, d.dismissed.length - MAX_DISMISSED);
    }
    this.commit();
    return clone(entry);
  }

  /** Zmiana rutyny (`POST /api/routines/update`; jedyna droga zmiany `mode`, K0-26). `patch` =
   *  `Partial<Draft> & {enabled?}` (inne klucze pomijane); całość po scaleniu przechodzi
   *  `validateDraft`. `ifUpdatedAt` ≠ `updatedAt` → 409 `stale`. `trigger: "manual"` bez `reminder`
   *  czyści przypomnienie (i drzemkę). Placeholder bez `label`/`example` w łatce bierze je z rutyny;
   *  wartości `last` zostają dla placeholderów o tych samych nazwach.
   *  `updatedAt` rośnie ściśle (dwie zmiany w tej samej ms dają różne znaczniki). */
  updateRoutine(id: string, patch: unknown, opts: { ifUpdatedAt?: number; project?: ProjectRef } = {}): Routine {
    const d = this.begin();
    const i = d.routines.findIndex((r) => r.id === id);
    if (i < 0) throw new RoutineStoreError(404, "unknown-routine");
    const cur = d.routines[i];
    if (opts.ifUpdatedAt !== undefined && opts.ifUpdatedAt !== cur.updatedAt) throw new RoutineStoreError(409, "stale");
    if (!isObj(patch)) throw new RoutineStoreError(400, "bad-draft");
    const merged: Obj = { ...draftOf(cur) };
    for (const k of ["title", "projectId", "template", "placeholders", "mode", "trigger", "reminder"]) if (has(patch, k)) merged[k] = patch[k];
    // Edytor (§8.2) wysyła przy placeholderach same etykiety: brakujące `label`/`example` zostają z rutyny.
    if (Array.isArray(patch.placeholders)) {
      merged.placeholders = patch.placeholders.map((p: unknown) => {
        const old = isObj(p) ? cur.placeholders.find((o) => o.name === p.name) : undefined;
        if (!isObj(p) || !old) return p;
        return { ...p, label: p.label === undefined ? old.label : p.label, example: p.example === undefined ? old.example : p.example };
      });
    }
    if (patch.trigger === "manual" && !has(patch, "reminder")) merged.reminder = null;
    const draft = mustDraft(merged);
    let enabled = cur.enabled;
    if (has(patch, "enabled")) {
      if (typeof patch.enabled !== "boolean") throw new RoutineStoreError(400, "bad-enabled");
      enabled = patch.enabled;
    }
    let proj = { root: cur.root, label: cur.projectLabel };
    if (opts.project !== undefined) proj = mustProject(opts.project);
    else if (draft.projectId !== cur.projectId) throw new RoutineStoreError(400, "bad-project");
    const next: Routine = {
      ...cur,
      title: draft.title, projectId: draft.projectId, root: proj.root, projectLabel: proj.label,
      template: draft.template, templateRev: templateRev(draft.template),
      placeholders: draft.placeholders.map((p) => {
        const last = cur.placeholders.find((o) => o.name === p.name)?.last;
        return last === undefined ? { ...p } : { ...p, last };
      }),
      mode: draft.mode, trigger: draft.trigger, reminder: draft.reminder, enabled,
      fp: fingerprint(draft.title, draft.projectId),
      updatedAt: Math.max(this.now(), cur.updatedAt + 1),
    };
    if (next.trigger === "manual") { delete next.snooze; delete next.notified; }
    d.routines[i] = next;
    this.commit();
    return clone(next);
  }

  deleteRoutine(id: string): void {
    const d = this.begin();
    const i = d.routines.findIndex((r) => r.id === id);
    if (i < 0) throw new RoutineStoreError(404, "unknown-routine");
    d.routines.splice(i, 1);
    this.commit();
  }

  /** Udane uruchomienie (`duplicate:false`, §7.1 pkt 5): `runs.count++`, `lastAt`, `lastTaskId`,
   *  `placeholders[].last` z wartości (pomijane: złe i wyglądające na sekret), drzemka slotu `slot`
   *  (dzisiejsza data lokalna) wyczyszczona. Przy `duplicate:true` usługa tego nie woła (K0-28). */
  recordRun(id: string, run: { taskId: string; values?: Readonly<Record<string, unknown>>; slot?: string }): Routine {
    const d = this.begin();
    const r = d.routines.find((x) => x.id === id);
    if (!r) throw new RoutineStoreError(404, "unknown-routine");
    if (typeof run.taskId !== "string" || !TASK_ID_RE.test(run.taskId)) throw new RoutineStoreError(400, "bad-task-id");
    r.runs = { count: r.runs.count + 1, lastAt: this.now(), lastTaskId: run.taskId };
    for (const p of r.placeholders) {
      const v = run.values && Object.prototype.hasOwnProperty.call(run.values, p.name) ? run.values[p.name] : undefined;
      if (validPlaceholderValue(v) && !looksSecret(v)) p.last = v.trim();
    }
    if (run.slot !== undefined && r.snooze?.slot === run.slot) delete r.snooze;
    this.commit();
    return clone(r);
  }

  /** Drzemka z karty „Pora na rutynę” — wartość liczy `snoozeFor` (`routine-schedule.ts`). */
  snooze(id: string, value: { slot: string; until: number }): Routine {
    const d = this.begin();
    const r = d.routines.find((x) => x.id === id);
    if (!r) throw new RoutineStoreError(404, "unknown-routine");
    if (r.trigger !== "reminder") throw new RoutineStoreError(400, "not-a-reminder");
    if (!isObj(value) || typeof value.slot !== "string" || !SLOT_RE.test(value.slot) || !isMs(value.until)) {
      throw new RoutineStoreError(400, "bad-snooze");
    }
    r.snooze = { slot: value.slot, until: value.until };
    this.commit();
    return clone(r);
  }

  /** Baner dla slotu poszedł albo został świadomie pominięty (R28); `false` = już oznaczony. */
  markNotified(id: string, slot: string): boolean {
    const d = this.begin();
    const r = d.routines.find((x) => x.id === id);
    if (!r) throw new RoutineStoreError(404, "unknown-routine");
    if (typeof slot !== "string" || !SLOT_RE.test(slot)) throw new RoutineStoreError(400, "bad-slot");
    if (r.notified?.slot === slot) return false;
    r.notified = { slot };
    this.commit();
    return true;
  }

  /** Propozycje z weryfikacji detektora (§4.6): każda przechodzi `validateDraft` i sanityzację
   *  dowodów (zła → `invalid`), dostaje `rp_…`, `mode: "default"`, `templateRev`, `fp`, `expiresAt`
   *  = teraz + 14 dni i `runId`. Limit 10 otwartych liczony na całości: nadmiar odpada od najsłabszej
   *  (`count`, potem `days`; przy remisie zostaje starsza). Duplikaty (R9 pkt 7) odsiewa detektor. */
  addProposals(items: readonly unknown[], opts: { runId?: string } = {}): { added: Proposal[]; evicted: number; invalid: number } {
    const d = this.begin();
    const now = this.now();
    const fresh: Proposal[] = [];
    let invalid = 0;
    for (const item of items) {
      const p = buildProposal(item, null, { id: this.newId("rp_", fresh), createdAt: now });
      if (!p) { invalid++; continue; }
      if (typeof opts.runId === "string" && RUN_ID_RE.test(opts.runId)) p.runId = opts.runId;
      fresh.push(p);
    }
    if (!fresh.length) return { added: [], evicted: 0, invalid };
    const all = [...d.proposals, ...fresh];
    const keep = new Set(all.slice().sort(strongerFirst).slice(0, MAX_OPEN_PROPOSALS));
    d.proposals = all.filter((p) => keep.has(p));
    this.commit();
    return { added: clone(fresh.filter((p) => keep.has(p))), evicted: all.length - keep.size, invalid };
  }

  /** „Zapomnij historię” (§3.4): otwarte propozycje znikają (ich dowody przestały istnieć). */
  clearProposals(): number {
    const d = this.begin();
    const n = d.proposals.length;
    if (!n) return 0;
    d.proposals = [];
    this.commit();
    return n;
  }

  /** „Wyklucz projekt” / „zapisuj polecenia” (§8.3 pkt 7). `true` = zmiana; ≥50 wykluczonych → 409 `limit`. */
  setExcluded(projectId: string, excluded: boolean, root?: string): boolean {
    const d = this.begin();
    if (typeof projectId !== "string" || !PROJECT_ID_RE.test(projectId)) throw new RoutineStoreError(400, "bad-project");
    const i = d.excluded.findIndex((e) => e.projectId === projectId);
    if (excluded) {
      if (i >= 0) return false;
      if (!validRoot(root)) throw new RoutineStoreError(400, "bad-root");
      if (d.excluded.length >= MAX_EXCLUDED) throw new RoutineStoreError(409, "limit");
      d.excluded.push({ projectId, root, at: this.now() });
    } else {
      if (i < 0) return false;
      d.excluded.splice(i, 1);
    }
    this.commit();
    return true;
  }

  /** Zmiana stanu detektora (liczniki budżetu przeżywają restart, §4.1). Nieznane pole albo zła
   *  wartość → 400 `bad-detector` (`extra.field`), nic nie zmienione. */
  updateDetector(patch: Partial<DetectorState>): DetectorState {
    const d = this.begin();
    if (!isObj(patch)) throw new RoutineStoreError(400, "bad-detector");
    const next = clone(d.detector) as unknown as Obj;
    const checks = DETECTOR_CHECK as unknown as Record<string, (v: unknown) => unknown>;
    for (const k of Object.keys(patch)) {
      // Najpierw własny klucz tabeli: `toString`/`constructor` z prototypu nie są walidatorami.
      const val = has(checks, k) ? checks[k]((patch as Obj)[k]) : undefined;
      if (val === undefined) throw new RoutineStoreError(400, "bad-detector", { field: k.slice(0, 40) });
      next[k] = val;
    }
    d.detector = next as unknown as DetectorState;
    this.commit();
    return clone(d.detector);
  }

  /** „Zapomnij wszystko” (§3.4): pusty v1 (rutyny, propozycje, odrzucone, wykluczone, detektor z
   *  `importedAt`), `rev` dalej rośnie. */
  reset(): void {
    const d = this.begin();
    this.data = emptyFile(d.rev);
    this.commit();
  }

  /** Usuwa wygasłe propozycje (14 dni) i odrzucone po 90 dniach (`rev++` przy zmianie). Tik usługi;
   *  w trybie tylko-do-odczytu i przed `load()` nic nie robi. */
  prune(): boolean {
    if (!this.loaded || this.roReason) return false;
    if (!this.pruneData(this.now())) return false;
    this.commit();
    return true;
  }

  // ── zapis ──

  /** Zapisuje od razu zaległe zmiany (anuluje odroczenie) i czeka na zapisy w toku. Nigdy nie
   *  odrzuca — błąd zapisu idzie do logu (`routines.save-failed {code}`) i `stats.saveErrors`,
   *  zmiany zostają do następnej próby. */
  flush(): Promise<void> {
    this.cancelTimer();
    if (!this.loaded || this.roReason || this.gen === this.savedGen) return this.queue;
    return this.enqueueSave();
  }

  private begin(): RoutinesFileV1 {
    if (!this.loaded) throw new RoutineStoreError(503, "not-loaded");
    if (this.roReason) throw new RoutineStoreError(409, this.roReason === "newer" ? "store-newer" : "store-read-only");
    if (this.pruneData(this.now())) this.commit();
    return this.data;
  }

  private commit(): void {
    this.data.rev++;
    this.gen++;
    this.schedule();
  }

  private pruneData(now: number): boolean {
    const d = this.data;
    const p = d.proposals.filter((x) => x.expiresAt > now);
    const x = d.dismissed.filter((y) => y.at + DISMISSED_TTL_MS > now);
    if (p.length === d.proposals.length && x.length === d.dismissed.length) return false;
    d.proposals = p;
    d.dismissed = x;
    return true;
  }

  private buildRoutine(draft: Draft, proj: { root: string; label: string }, from: RoutineFrom): Routine {
    const now = this.now();
    return {
      id: this.newId("rt_"), title: draft.title, projectId: draft.projectId, root: proj.root, projectLabel: proj.label,
      template: draft.template, templateRev: templateRev(draft.template), placeholders: draft.placeholders.map((p) => ({ ...p })),
      mode: draft.mode, trigger: draft.trigger, reminder: draft.reminder, enabled: true,
      fp: fingerprint(draft.title, draft.projectId), createdAt: now, updatedAt: now, from, runs: { count: 0 },
    };
  }

  /** `rt_`/`rp_` + 12 hex z `randomBytes(6)` (§5.3), unikalny w magazynie (i w `pending`). */
  private newId(prefix: "rt_" | "rp_", pending: readonly { id: string }[] = []): string {
    for (;;) {
      const id = prefix + randomBytes(6).toString("hex");
      if (!this.data.routines.some((r) => r.id === id) && !this.data.proposals.some((p) => p.id === id) && !pending.some((p) => p.id === id)) return id;
    }
  }

  private schedule(delayMs = this.saveDelayMs): void {
    if (this.timer || !this.loaded || this.roReason) return;
    this.timer = setTimeout(() => { this.timer = null; void this.enqueueSave(); }, delayMs);
    this.timer.unref?.();
  }

  private cancelTimer(): void {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
  }

  private enqueueSave(): Promise<void> {
    const run = () => this.save();
    const p = this.queue.then(run, run);
    this.queue = p.catch(() => undefined);
    return p;
  }

  private async save(): Promise<void> {
    if (this.roReason || this.gen === this.savedGen) return;
    try {
      const onDisk = await diskVersion(this.file);
      if (onDisk !== null && onDisk > this.target) {
        this.fileVer = onDisk;
        this.log("routines.newer-version", { version: onDisk });
        this.enterReadOnly("newer", { version: onDisk });
        return;
      }
      const gen = this.gen;
      const body = JSON.stringify({ ...this.data, version: this.target }, null, 2) + "\n";
      await mkdir(dirname(this.file), { recursive: true, mode: 0o700 });
      const tmp = `${this.file}.${process.pid}.tmp`;
      try {
        await writeFile(tmp, body, { mode: 0o600 });
        await chmod(tmp, 0o600);
        await rename(tmp, this.file);
      } catch (e) {
        await unlink(tmp).catch(() => undefined);
        throw e;
      }
      this.savedGen = Math.max(this.savedGen, gen);
      this.fileVer = this.target;
      this.failStreak = 0;
    } catch (e) {
      this.counters.saveErrors++;
      this.failStreak++;
      this.log("routines.save-failed", { code: errCode(e) });
      // Zmiana potwierdzona wywołującemu czeka w pamięci: ponowienie bez czekania na następną zmianę.
      this.schedule(Math.min(this.saveDelayMs * 2 ** this.failStreak, SAVE_RETRY_MAX_MS));
    }
  }
}
