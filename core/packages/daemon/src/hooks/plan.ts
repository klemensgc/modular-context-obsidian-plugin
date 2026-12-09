/** Czysta logika planu instalatora hooków (D5 v2 §4.1–4.2, P2): rozpoznawanie naszych wpisów, plan jednego
 *  pliku ustawień, serializacja, rekordy `install-state.json`, streszczenie zmian dla aplikacji (`files[].changes`,
 *  §2.5) i suma całego planu (`expect`, §2.7, K0-15a). Bez dysku, bez sieci, bez spawnów — I/O robi
 *  `install.ts` (WP1-C5). Port 1:1 z `hooks/install-dock-hooks.py` (IH): `is_legacy` IH:88, `is_ours` IH:93,
 *  `walk_hooks` IH:109, `count_legacy` IH:123, `count_ours_current` IH:127, `plan_file` IH:183-235,
 *  `serialize` IH:238, `same_content` IH:281-285, rekordy z `plan_target` IH:353-364, `merge_record` IH:367-382.
 *
 *  Zasady przeniesienia (od nich zależą bajty cudzych plików ustawień):
 *    - „obiekt” = `dict` Pythona: zwykły obiekt JSON, nie tablica, nie `null`; pola czytane wyłącznie jako
 *      własne (`dict.get`), nigdy przez łańcuch prototypów;
 *    - klucze z pliku zapisywane przez `Object.defineProperty` — przypisanie `o["__proto__"] = …` zmieniłoby
 *      prototyp zamiast dodać klucz, a Python traktuje `"__proto__"` jak każdy inny klucz;
 *    - kolejność kluczy = kolejność wstawienia (nadpisanie istniejącego klucza zostawia go na miejscu, nowy
 *      idzie na koniec), jak w `dict`; klucze-indeksy, które JS przestawia, wykrywa `json-read.ts` (O-5);
 *    - `sorted()` Pythona = porządek punktów kodowych (nie jednostek UTF-16, jak domyślny `sort` w JS);
 *    - `copy.deepcopy` = `structuredClone` (dane z `JSON.parse`, same obiekty, tablice i prymitywy).
 *  Znana różnica bez znaczenia praktycznego: `\d` w `HTTP_URL_RE` Pythona (wzorzec `str`) dopuszcza cyfry
 *  Unicode (kategoria Nd), `HTTP_URL_PREFIX_RE` z `table.ts` — tylko ASCII (adresów z takimi cyframi nikt nie
 *  zapisuje; nasz instalator ich nie tworzy). */
import { createHash } from "node:crypto";
import type { JsonReadError } from "./json-read";
import { HTTP_URL_PREFIX_RE, INSTALL_HEADER, INSTALL_VERSION, LEGACY_MARKER, MARKER, type HookAgent, type InstallGroup } from "./table";

export type JsonObject = Record<string, unknown>;

/** `dict` Pythona po `json.loads`: zwykły obiekt, nie tablica, nie `null`. */
export function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

const hasOwn = (o: object, key: string): boolean => Object.prototype.hasOwnProperty.call(o, key);
/** `dict.get(key)`: tylko własne pole. */
const own = (o: JsonObject, key: string): unknown => (hasOwn(o, key) ? o[key] : undefined);
/** `d[key] = value` bez pułapki `__proto__`; istniejący klucz zostaje na swoim miejscu. */
function setOwn(o: JsonObject, key: string, value: unknown): void {
  Object.defineProperty(o, key, { value, writable: true, enumerable: true, configurable: true });
}

// ── Błędy ─────────────────────────────────────────────────────────────────────────────────

/** Odpowiednik `ValueError` instalatora (exit 3, §2.2): `bad-structure` (zła struktura pliku, `planFile`)
 *  albo `bad-json` (nieczytelny plik; `code` z `json-read.ts`). Komunikat bez treści pliku poza nazwą
 *  zdarzenia, jak w Pythonie. */
export class HooksStructureError extends Error {
  readonly kind: "bad-json" | "bad-structure";
  readonly code: JsonReadError["code"] | null;
  constructor(message: string, kind: "bad-json" | "bad-structure" = "bad-structure", code: JsonReadError["code"] | null = null) {
    super(message);
    this.name = "HooksStructureError";
    this.kind = kind;
    this.code = code;
  }
}

/** `read_json` IH:277-278: `uszkodzony JSON w <ścieżka>: <SyntaxError|utf8|BOM>` (O-4, D5-15). */
export function badJsonError(path: string, error: JsonReadError): HooksStructureError {
  return new HooksStructureError(`uszkodzony JSON w ${path}: ${error.label}`, "bad-json", error.code);
}

// ── Rozpoznawanie wpisów ──────────────────────────────────────────────────────────────────

/** Stary wpis tablicy: command zaczynający się od `MC_DESK_BOARD=1 ` (IH `is_legacy`). */
export function isLegacy(hook: unknown): boolean {
  if (!isObject(hook) || own(hook, "type") !== "command") return false;
  const command = own(hook, "command");
  return typeof command === "string" && command.startsWith(LEGACY_MARKER);
}

/** Nasz wpis (IH `is_ours`): stary command `MC_DESK_BOARD=1 `, command `MC_DOCK=2 ` (prefiks, nie podciąg)
 *  albo http na `http://127.0.0.1:<port>/hook/…` (nie `localhost`) z nagłówkiem `X-MC-Dock-Install: "2"`
 *  (napis). Port dowolny — zmiana portu sprząta poprzedni zestaw. */
export function isOurs(hook: unknown): boolean {
  if (!isObject(hook)) return false;
  const type = own(hook, "type");
  if (type === "command") {
    const command = own(hook, "command");
    return typeof command === "string" && (command.startsWith(LEGACY_MARKER) || command.startsWith(MARKER));
  }
  if (type === "http") {
    const url = own(hook, "url");
    const headers = own(hook, "headers");
    return typeof url === "string" && HTTP_URL_PREFIX_RE.test(url) && isObject(headers)
      && own(headers, INSTALL_HEADER) === INSTALL_VERSION;
  }
  return false;
}

/** Każdy element list `hooks` grup w `data.hooks`, tolerancyjnie (do liczenia, nie do zapisu; IH `walk_hooks`). */
export function* walkHooks(data: unknown): Generator<unknown, void, undefined> {
  const hooks = isObject(data) ? own(data, "hooks") : undefined;
  if (!isObject(hooks)) return;
  for (const groups of Object.values(hooks)) {
    if (!Array.isArray(groups)) continue;
    for (const group of groups) {
      if (!isObject(group)) continue;
      const list = own(group, "hooks");
      if (Array.isArray(list)) yield* list;
    }
  }
}

export function countLegacy(data: unknown): number {
  let n = 0;
  for (const hook of walkHooks(data)) if (isLegacy(hook)) n += 1;
  return n;
}

/** Wpisy bieżącej instalacji (nasze bez starych `MC_DESK_BOARD`). */
export function countOursCurrent(data: unknown): number {
  let n = 0;
  for (const hook of walkHooks(data)) if (isOurs(hook) && !isLegacy(hook)) n += 1;
  return n;
}

// ── Plan pliku ────────────────────────────────────────────────────────────────────────────

/** `data` (sparsowany plik albo `{}`) → nowe dane (IH `plan_file`). `installGroups === null` = odinstalowanie.
 *
 *  Usuwa nasze wpisy ze WSZYSTKICH zdarzeń; grupa opróżniona przez nas znika (pusta od początku zostaje),
 *  pozostałe klucze grupy zostają na miejscach. Zdarzenie opróżnione przez nas znika tylko, gdy utworzył je
 *  instalator: `createdEvents` (z `install-state.json`) albo — bez rekordu (`null`/`undefined`) — gdy to my je
 *  opróżniliśmy. Klucz `hooks` opróżniony przy odinstalowaniu znika na tej samej zasadzie (`createdHooksKey`).
 *  Przy instalacji zdarzenie z tabeli zostaje na swoim miejscu (zaraz je wypełnimy), nasze grupy idą na koniec
 *  list, nowe zdarzenia na koniec obiektu w kolejności tabeli. Wejście nie jest modyfikowane.
 *  Zła struktura → `HooksStructureError` z tekstami IH. */
export function planFile(
  data: unknown,
  installGroups: ReadonlyArray<InstallGroup> | null,
  createdEvents?: Iterable<string> | null,
  createdHooksKey?: boolean | null,
): JsonObject {
  if (!isObject(data)) throw new HooksStructureError("korzeń pliku nie jest obiektem JSON");
  const out = structuredClone(data);
  const hooks = hasOwn(out, "hooks") ? out.hooks : {};
  if (!isObject(hooks)) throw new HooksStructureError("klucz hooks nie jest obiektem");
  const created = createdEvents == null ? null : new Set(createdEvents);
  const refill = new Set(installGroups ? installGroups.map(([event]) => event) : []);
  const cleaned: JsonObject = {};
  let removedAny = false;
  for (const [event, groups] of Object.entries(hooks)) {
    if (!Array.isArray(groups)) throw new HooksStructureError(`zdarzenie ${event} nie jest listą`);
    const kept: unknown[] = [];
    let touched = false;
    for (const group of groups) {
      const list = isObject(group) ? own(group, "hooks") : undefined;
      if (!isObject(group) || !Array.isArray(list)) throw new HooksStructureError(`zła grupa hooków w zdarzeniu ${event}`);
      const rest = list.filter((hook) => !isOurs(hook));
      if (rest.length === list.length) {
        kept.push(group);
        continue;
      }
      touched = true;
      if (rest.length > 0) kept.push({ ...group, hooks: rest });
    }
    removedAny = removedAny || touched;
    const oursEvent = created === null || created.has(event);
    if (kept.length > 0 || !touched || !oursEvent || refill.has(event)) setOwn(cleaned, event, kept);
  }
  if (installGroups !== null) {
    for (const [event, group] of installGroups) {
      if (!hasOwn(cleaned, event)) setOwn(cleaned, event, []);
      (cleaned[event] as unknown[]).push(structuredClone(group));
    }
    out.hooks = cleaned;
  } else if (hasOwn(out, "hooks")) {
    const oursKey = createdHooksKey ?? true;
    if (Object.keys(cleaned).length > 0 || !removedAny || !oursKey) out.hooks = cleaned;
    else delete out.hooks; // odinstalowanie opróżniło `hooks` utworzone przez instalator — klucz znika
  }
  return out;
}

/** Bajty zapisu (IH `serialize`: `json.dumps(indent=2, ensure_ascii=False) + "\n"`, UTF-8). */
export function serialize(data: unknown): Buffer {
  return Buffer.from(`${JSON.stringify(data, null, 2)}\n`, "utf8");
}

/** IH `same_content`: plik bez zmian, gdy istniał i dane są równe z zachowaniem kolejności kluczy
 *  (samo przeformatowanie nie jest zmianą). */
export function sameContent(originalData: unknown, newData: unknown, originalBytes: Uint8Array | null): boolean {
  if (originalBytes === null) return false;
  return JSON.stringify(originalData) === JSON.stringify(newData);
}

// ── Rekordy install-state.json ────────────────────────────────────────────────────────────

/** Wpis `install-state.json` jednego pliku (klucze i ich kolejność jak w Pythonie: wspólny plik stanu). */
export interface InstallRecord {
  file: boolean;
  dir: boolean;
  hooks_key: boolean;
  events: string[];
}

/** Co utworzy instalacja (IH `plan_target` IH:353-364): `created` liczony na pliku bez wpisów tablicy (także
 *  starych) — pierwsza instalacja; `createdRaw` na surowym pliku — dokładka przy reinstalacji (`mergeRecord`). */
export interface CreatedRecords {
  readonly created: InstallRecord;
  readonly createdRaw: InstallRecord;
}

/** `sorted()` Pythona na napisach: porządek punktów kodowych. */
function compareCodePoints(a: string, b: string): number {
  let i = 0;
  let j = 0;
  while (i < a.length && j < b.length) {
    const x = a.codePointAt(i) as number;
    const y = b.codePointAt(j) as number;
    if (x !== y) return x < y ? -1 : 1;
    i += x > 0xffff ? 2 : 1;
    j += y > 0xffff ? 2 : 1;
  }
  return (i < a.length ? 1 : 0) - (j < b.length ? 1 : 0);
}

export function sortedUnique(values: Iterable<string>): string[] {
  return [...new Set(values)].sort(compareCodePoints);
}

/** Rekordy „utworzone przez instalator” dla instalacji (`installGroups` z tabeli). `fileExisted` = plik był na
 *  dysku (`original_bytes is not None`), `dirExisted` = katalog pliku istniał (`path.parent.exists()`). */
export function createdRecords(
  data: unknown,
  installGroups: ReadonlyArray<InstallGroup>,
  where: { readonly fileExisted: boolean; readonly dirExisted: boolean },
): CreatedRecords {
  const stripped = planFile(data, null);
  const rawHooks = isObject(data) ? own(data, "hooks") : undefined;
  const hooks = own(stripped, "hooks");
  const events = installGroups.map(([event]) => event);
  const existing = new Set(isObject(hooks) ? Object.keys(hooks) : []);
  const present = new Set(isObject(rawHooks) ? Object.keys(rawHooks) : []);
  const file = !where.fileExisted;
  const dir = !where.dirExisted;
  return {
    created: { file, dir, hooks_key: !isObject(hooks), events: sortedUnique(events.filter((e) => !existing.has(e))) },
    createdRaw: { file, dir, hooks_key: !isObject(rawHooks), events: sortedUnique(events.filter((e) => !present.has(e))) },
  };
}

/** Wpis `install-state.json` po instalacji (IH `merge_record`): co utworzyliśmy wcześniej, zostaje naszym.
 *  `tableEvents` = zdarzenia bieżącej tabeli; zdarzenie, które z niej wypadło (np. `PreToolUse` po S0),
 *  znika z rekordu. Bez poprzedniego wpisu → `created` (kopia). */
export function mergeRecord(
  previous: InstallRecord | null | undefined,
  plan: CreatedRecords,
  tableEvents?: Iterable<string> | null,
): InstallRecord {
  if (!previous) return { ...plan.created, events: [...plan.created.events] };
  const raw = plan.createdRaw;
  let events = new Set([...(previous.events ?? []), ...raw.events]);
  if (tableEvents != null) {
    const table = new Set(tableEvents);
    events = new Set([...events].filter((e) => table.has(e)));
  }
  // `bool(previous.get(…))` IH:379-381 — prawdziwość, nie `=== true` (rekord z `read_state` i tak ma same bool).
  return {
    file: Boolean(previous.file) || raw.file,
    dir: Boolean(previous.dir) || raw.dir,
    hooks_key: Boolean(previous.hooks_key) || raw.hooks_key,
    events: sortedUnique(events),
  };
}

// ── Streszczenie zmian (files[].changes, §2.5) ────────────────────────────────────────────

export interface PlanChanges {
  /** Zdarzenia z naszym wpisem po zapisie, bez naszego przed (kolejność jak w pliku po zapisie). */
  readonly added: string[];
  /** Zdarzenia z naszym wpisem przed, bez naszego po (np. `PreToolUse` przy migracji S0; kolejność pliku przed). */
  readonly removed: string[];
  /** Zdarzenia z naszymi wpisami przed i po, ale innymi (port, polecenie, timeout, matcher grupy, liczba);
   *  kolejność jak w pliku po zapisie. */
  readonly replaced: string[];
  /** Liczba usuniętych starych wpisów `MC_DESK_BOARD`. */
  readonly legacyRemoved: number;
  /** Liczba cudzych hooków (nie `isOurs`) w pliku po zapisie. */
  readonly foreignKept: number;
}

/** Nasze bieżące wpisy (bez starych) per zdarzenie: `[matcher grupy | null, obiekt hooka]` w kolejności pliku. */
function oursByEvent(data: unknown): Map<string, string> {
  const out = new Map<string, string>();
  const hooks = isObject(data) ? own(data, "hooks") : undefined;
  if (!isObject(hooks)) return out;
  for (const [event, groups] of Object.entries(hooks)) {
    if (!Array.isArray(groups)) continue;
    const entries: unknown[] = [];
    for (const group of groups) {
      if (!isObject(group)) continue;
      const list = own(group, "hooks");
      if (!Array.isArray(list)) continue;
      const matcher = hasOwn(group, "matcher") ? group.matcher : null;
      for (const hook of list) if (isOurs(hook) && !isLegacy(hook)) entries.push([matcher, hook]);
    }
    if (entries.length > 0) out.set(event, JSON.stringify(entries));
  }
  return out;
}

/** Co zmieni zapis jednego pliku, w liczbach i nazwach zdarzeń (bez treści pliku): aplikacja buduje z tego
 *  zdanie we własnym języku. `before`/`after` = dane przed i po planie (brak pliku albo usunięcie = `{}`).
 *  Plik `change` może mieć puste listy (np. tylko przestawienie naszych grup na koniec list albo sprzątnięcie
 *  starych wpisów — wtedy `legacyRemoved > 0`). */
export function summarizePlan(before: unknown, after: unknown): PlanChanges {
  const prev = oursByEvent(before);
  const next = oursByEvent(after);
  const added: string[] = [];
  const replaced: string[] = [];
  for (const [event, sig] of next) {
    const old = prev.get(event);
    if (old === undefined) added.push(event);
    else if (old !== sig) replaced.push(event);
  }
  const removed = [...prev.keys()].filter((event) => !next.has(event));
  let foreignKept = 0;
  for (const hook of walkHooks(after)) if (!isOurs(hook)) foreignKept += 1;
  return { added, removed, replaced, legacyRemoved: Math.max(0, countLegacy(before) - countLegacy(after)), foreignKept };
}

// ── Suma planu (expect, §2.7, K0-15a) ─────────────────────────────────────────────────────

/** Wartość `--expect` i pola `expect`: 64 znaki hex. */
export const EXPECT_RE = /^[0-9a-f]{64}$/;
/** Znacznik braku pliku w wierszu sumy (nie-hex, więc nie zderzy się z sumą). */
export const ABSENT = "absent";

export function sha256Hex(data: Uint8Array | string): string {
  return createHash("sha256").update(data).digest("hex");
}

/** Plik planu w sumie: pola o nazwach z `files[]` JSON (§2.5); `sha256: null` = brak pliku przed / po. */
export interface ExpectFile {
  readonly target: HookAgent;
  readonly path: string;
  readonly before: { readonly sha256: string | null };
  readonly after: { readonly sha256: string | null };
}

/** Launcher `<dir>/dock-hook.sh` w sumie — zawsze obecny (K0-15a: suma CAŁEGO planu): suma bieżącego pliku
 *  (`null` = brak) i suma treści po poleceniu (`null` = brak pliku po). Polecenie, które launchera nie zmienia
 *  (odinstalowanie: „launcher zostaje”), podaje stan bieżący po obu stronach — wtedy `--expect` pilnuje także
 *  tego, że launcher nie zmienił się od podglądu. */
export interface ExpectLauncher {
  readonly path: string;
  readonly beforeSha256: string | null;
  readonly afterSha256: string | null;
}

/** Wiersze sumy: `[target, path, before|absent, after|absent]` dla każdego pliku w kolejności planu (IH: Codex,
 *  potem Claude), na końcu `["launcher", path, bieżący|absent, po|absent]`. */
export function expectRows(files: ReadonlyArray<ExpectFile>, launcher: ExpectLauncher): string[][] {
  const rows = files.map((f) => [f.target, f.path, f.before.sha256 ?? ABSENT, f.after.sha256 ?? ABSENT]);
  rows.push(["launcher", launcher.path, launcher.beforeSha256 ?? ABSENT, launcher.afterSha256 ?? ABSENT]);
  return rows;
}

/** `expect` = sha256 (hex) kanonicznego JSON wierszy sumy całego planu (Claude + Codex + launcher, K0-15a):
 *  liczone identycznie w podglądzie, w `status` i w zapisie z `--expect` (zgodność = zapisze się dokładnie plan,
 *  który użytkownik widział). Tablica tablic napisów nie ma kluczy, więc `JSON.stringify` jest kanoniczny. */
export function planExpect(files: ReadonlyArray<ExpectFile>, launcher: ExpectLauncher): string {
  return sha256Hex(JSON.stringify(expectRows(files, launcher)));
}
