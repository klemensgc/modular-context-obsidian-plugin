/** Czyściciel napisów, ramek stosu i linii dziennika przed wyjściem z Maca.
 *
 *  Pierwsza linia to reguła odwrotna: napis wychodzi, gdy jest na liście wygenerowanej ze źródeł (klasy błędów,
 *  nazwy funkcji, pliki modularOS, literały linii dziennika). Maskowanie poniżej jest drugą linią dla napisów,
 *  które muszą wyjść w całości (tekst zgłoszenia, pola paczki diagnostycznej).
 *
 *  Kroki, ramki i filtr linii są tablicami nazwanych reguł; uprząż mutacyjna wyłącza je po kolei (`disabled`). */
import { maskPii } from "../core/pii-mask";
import { maskText } from "../core/journal-mask";
import { ERROR_CLASSES, LISTS, SCHEMA, narrowPattern } from "./schema";
import { functionOnList } from "./validate";

export interface ScrubContext {
  /** Katalog domowy (→ `~`). */
  home?: string;
  /** Nazwy użytkownika (→ `<user>`). */
  userNames?: string[];
  /** Nazwa komputera we wszystkich wariantach (→ `<host>`). */
  hostNames?: string[];
  /** Znane nazwy z magazynów usługi: imię użytkownika, projekty, sesje, partnerzy, doradcy, etykiety Maców (→ `<name>`). */
  names?: string[];
  /** Limit długości napisu po czyszczeniu (domyślnie 8 KB). */
  maxLength?: number;
}

export interface StepRule { id: string; apply(s: string, ctx: ScrubContext): string }

const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
/** Odstęp w nazwie: dowolny biały znak (także twarda spacja), podkreślnik albo myślnik, w dowolnej liczbie. */
const NAME_GAP_RE = /[\s_‐-―-]+/u;
const NAME_GAP = "[\\s_\\u2010-\\u2015-]+";
/** Nazwa ze słownika jako wzorzec: przy granicy słowa odstępy w nazwie pasują do każdego odstępu w tekście
 *  („Acme Website” maskuje też „Acme-Website” i „Acme Website” z twardą spacją). */
const namePattern = (w: string, flexible: boolean): string =>
  flexible ? w.split(NAME_GAP_RE).filter((p) => p.length > 0).map(esc).join(NAME_GAP) || esc(w) : esc(w);
const replaceAll = (s: string, words: string[] | undefined, token: string, wordBoundary: boolean): string => {
  const list = (words ?? []).filter((w) => w.length >= 3).sort((a, b) => b.length - a.length);
  if (!list.length) return s;
  const body = list.map((w) => namePattern(w, wordBoundary)).join("|");
  const re = wordBoundary ? new RegExp(`(?<![\\p{L}\\p{N}_])(?:${body})(?![\\p{L}\\p{N}_])`, "giu") : new RegExp(body, "gi");
  return s.replace(re, token);
};

const URL_RE = /\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s"'<>]+/gi;
const PATH_RE = /(?<![\w<>.:/-])(?:~|\.{1,2})?\/[^\s"'<>:]+|(?<![\w])[A-Za-z]:\\[^\s"'<>]+/g;
const TAILNET_RE = /\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.ts\.net\b/gi;
const IPV4_RE = /(?<![\w.])\d{1,3}(?:\.\d{1,3}){3}(?![\w.])/g;
const IPV6_RE = /(?<![\w:])(?=[0-9a-f:]*(?:::|[a-f]))(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![\w:])/gi;

/** Kolejność ma znaczenie: sekrety i e-maile przed loginem (inaczej zostałaby domena), adres URL przed
 *  ścieżką, katalog domowy przed ścieżką (sam katalog domowy staje się `~`), nazwa komputera przed loginem
 *  (nazwa hosta często zawiera login; po zamianie loginu wariant nazwy hosta przestałby pasować i reszta nazwy
 *  maszyny zostałaby w tekście). */
export const SCRUB_STEPS: StepRule[] = [
  { id: "scrub.secrets", apply: (s) => maskText(s) },
  { id: "scrub.pii", apply: (s) => maskPii(s) },
  { id: "scrub.url", apply: (s) => s.replace(URL_RE, "<url>") },
  { id: "scrub.home", apply: (s, c) => (c.home && c.home.length > 1 ? s.split(c.home.replace(/\/+$/, "")).join("~") : s) },
  { id: "scrub.path", apply: (s) => s.replace(PATH_RE, "<path>") },
  { id: "scrub.host", apply: (s, c) => replaceAll(s, c.hostNames, "<host>", false) },
  { id: "scrub.user", apply: (s, c) => replaceAll(s, c.userNames, "<user>", true) },
  { id: "scrub.tailnet", apply: (s) => s.replace(TAILNET_RE, "<tailnet-host>") },
  { id: "scrub.ipv4", apply: (s) => s.replace(IPV4_RE, "<ip>") },
  { id: "scrub.ipv6", apply: (s) => s.replace(IPV6_RE, "<ip>") },
  { id: "scrub.names", apply: (s, c) => replaceAll(s, c.names, "<name>", true) },
  { id: "scrub.truncate", apply: (s, c) => { const max = c.maxLength ?? 8192; const cp = [...s]; return cp.length > max ? cp.slice(0, max).join("") : s; } },
];

/** Tekst pisany przez agenta przed czyszczeniem: postać NFKC (znaki szerokie i zgodności stają się zwykłymi), bez
 *  znaków niewidocznych, kierunku pisma i sterujących poza nową linią i tabulatorem, więc „N\u200Bora” nie omija
 *  słownika nazw. */
export function normalizeAgentText(s: string): string {
  return String(s).normalize("NFKC")
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g, "")
    .replace(/\p{Cf}/gu, "")
    .replace(/[\u2028\u2029]/g, "\n");
}

/** Odmiany nazw ze słownika w tekście agenta: nazwa od 5 liter bez ostatniej litery i do trzech dowolnych liter
 *  końcówki („Samanta” maskuje też „Samanty” i „Samantą”), granica słowa jak w kroku `scrub.names`. Maskuje szerzej niż
 *  trzeba; to cena za tekst, którego nikt nie przeczytał przed wysyłką. */
export function maskNameStems(s: string, names: readonly string[] | undefined): string {
  const stems = (names ?? []).flatMap((n) => n.split(NAME_GAP_RE)).filter((w) => [...w].length >= 5 && /^\p{L}+$/u.test(w))
    .map((w) => [...w].slice(0, -1).join("")).sort((a, b) => b.length - a.length);
  if (!stems.length) return s;
  const re = new RegExp(`(?<![\\p{L}\\p{N}_])(?:${[...new Set(stems)].map(esc).join("|")})\\p{L}{0,3}(?![\\p{L}\\p{N}_])`, "giu");
  return s.replace(re, "<name>");
}

/** Przepuszcza napis przez wszystkie kroki czyszczenia. */
export function scrubString(s: string, ctx: ScrubContext = {}, disabled?: ReadonlySet<string>): string {
  let out = String(s);
  for (const step of SCRUB_STEPS) if (!disabled?.has(step.id)) out = step.apply(out, ctx);
  return out;
}

// ---- Ramki stosu ----

export interface Frame { function?: unknown; filename?: unknown; lineno?: unknown; colno?: unknown; [k: string]: unknown }
export interface CleanFrame { platform: "custom"; lang: "javascript" | "swift" | "shell"; function: string; filename: string; lineno?: number; colno?: number; in_app: boolean }

export interface FrameRule { id: string; apply(frames: CleanFrame[], raw: Frame[]): CleanFrame[] }

const FRAME_FILES = new Set(SCHEMA.types.frame_file.values ?? []);
const FN_PATTERN = narrowPattern("frame_function")!;
const MAX_FRAMES = 30;

/** Ramka po kolei przez reguły: limit ramek, nazwa funkcji (wzór bez spacji do 80 znaków i lista ze źródeł),
 *  plik (zamknięta lista), liczby. */
export const FRAME_RULES: FrameRule[] = [
  { id: "frame.limit", apply: (f) => f.slice(0, MAX_FRAMES) },
  { id: "frame.function_pattern", apply: (f) => f.map((x) => (FN_PATTERN.test(x.function) ? x : { ...x, function: "<fn>" })) },
  { id: "frame.function_list", apply: (f) => f.map((x) => (functionOnList(x.function, x.lang) ? x : { ...x, function: "<fn>" })) },
  { id: "frame.file", apply: (f) => f.map((x) => {
      const base = x.filename.split(/[\\/]/).pop()!.split(/[?#]/)[0];
      return { ...x, filename: FRAME_FILES.has(base) ? base : "other" };
    }) },
  { id: "frame.numbers", apply: (f) => f.map((x) => {
      const n = (v: unknown, max: number) => (typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= max ? v : undefined);
      const out: CleanFrame = { platform: x.platform, lang: x.lang, function: x.function, filename: x.filename, in_app: x.filename !== "other" };
      const l = n(x.lineno, 1_000_000), c = n(x.colno, 100_000);
      if (l !== undefined) out.lineno = l;
      if (c !== undefined) out.colno = c;
      return out;
    }) },
];

/** Surowe ramki → ramki do wysłania. Funkcja spoza listy staje się `<fn>`, plik spoza listy `other`. */
export function scrubFrames(raw: Frame[], lang: CleanFrame["lang"] = "javascript", disabled?: ReadonlySet<string>): CleanFrame[] {
  let frames: CleanFrame[] = (Array.isArray(raw) ? raw : []).map((r) => ({
    platform: "custom", lang,
    function: typeof r?.function === "string" ? r.function.replace(/^(?:async|new)\s+/, "") : "<fn>",
    filename: typeof r?.filename === "string" ? r.filename : "other",
    lineno: r?.lineno as number, colno: r?.colno as number, in_app: false,
  }));
  for (const rule of FRAME_RULES) if (!disabled?.has(rule.id)) frames = rule.apply(frames, raw);
  return frames;
}

// ---- Filtr linii dziennika ----

export interface FilteredLogLine { at: string; name: string; fields: Record<string, string | number | boolean | null> }

interface LineCtx { name: string; key: string; raw: string; literals: string[] | undefined }
export interface LineRule {
  id: string;
  /** Zwraca wartość do zachowania albo `undefined`, gdy reguła nie rozstrzyga (następna próbuje). */
  keep(c: LineCtx): string | number | boolean | null | undefined;
}

const VERSION = narrowPattern("version")!;
const LITERAL_SHAPE = /^[\w.:<>-]{1,64}$/;
const LINE = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{3})?Z) ([a-z][\w.-]{0,60})((?: [A-Za-z][\w.-]{0,40}=\S*)*)\s*$/i;

/** Wartość pola zostaje, gdy rozstrzygnie ją któraś reguła; inaczej `<hidden>`. */
export const LOG_FILTER_RULES: LineRule[] = [
  { id: "log.null", keep: (c) => (c.raw === "-" ? null : undefined) },
  { id: "log.number", keep: (c) => (/^-?\d{1,15}(?:\.\d{1,6})?$/.test(c.raw) ? Number(c.raw) : undefined) },
  { id: "log.bool", keep: (c) => (c.raw === "true" ? true : c.raw === "false" ? false : undefined) },
  { id: "log.literal", keep: (c) => (c.literals?.includes(c.raw) && LITERAL_SHAPE.test(c.raw) ? c.raw : undefined) },
  { id: "log.version", keep: (c) => (c.raw.length <= 24 && VERSION.test(c.raw) ? c.raw : undefined) },
  { id: "log.error_class", keep: (c) => (ERROR_CLASSES.has(c.raw) ? c.raw : undefined) },
];

/** Linia z `DockLogger` → struktura `log_line_filtered`. Linia o nieznanej nazwie albo nieczytelna wypada (null),
 *  pole o nieznanym kluczu wypada, wartość nierozstrzygnięta przez reguły staje się `<hidden>`. */
export function filterLogLine(line: string, disabled?: ReadonlySet<string>): FilteredLogLine | null {
  const m = LINE.exec(line.replace(/\n$/, ""));
  if (!m) return null;
  const [, at, name, rest] = m;
  const known = LISTS.logLines[name];
  if (!known && !disabled?.has("log.known_line")) return null;
  const fields: FilteredLogLine["fields"] = {};
  for (const part of rest.trim() ? rest.trim().split(" ") : []) {
    const eq = part.indexOf("=");
    const key = part.slice(0, eq), raw = part.slice(eq + 1);
    if (known && !(key in known) && !disabled?.has("log.known_key")) continue;
    let value: string | number | boolean | null | undefined;
    for (const rule of LOG_FILTER_RULES) {
      if (disabled?.has(rule.id)) continue;
      value = rule.keep({ name, key, raw, literals: known?.[key] });
      if (value !== undefined) break;
    }
    fields[key] = value === undefined ? (disabled?.has("log.hide") ? raw : "<hidden>") : value;
  }
  return { at: at.length === 20 ? at.replace("Z", ".000Z") : at, name, fields };
}

/** Identyfikatory reguł filtra linii, które nie są wpisami `LOG_FILTER_RULES` (sprawdzane w filterLogLine). */
export const LOG_STRUCT_RULES = ["log.known_line", "log.known_key", "log.hide"] as const;

/** Ostatnie linie dziennika → lista do paczki diagnostycznej: filtr, potem czyściciel ze słownikiem (druga linia). */
export function filterLogTail(lines: string[], ctx: ScrubContext = {}, disabled?: ReadonlySet<string>, max = 200): FilteredLogLine[] {
  const out: FilteredLogLine[] = [];
  for (const line of lines.slice(-max)) {
    const f = filterLogLine(line, disabled);
    if (!f) continue;
    for (const [k, v] of Object.entries(f.fields)) {
      if (typeof v !== "string" || v === "<hidden>") continue;
      const clean = scrubString(v, ctx, disabled);
      f.fields[k] = clean === v ? v : "<hidden>";
    }
    out.push(f);
  }
  return out;
}
