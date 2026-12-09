/** Rutyny (spec D2 v2, pakiet R-a1 = WP1-E1): czyste funkcje tekstu — bez I/O, bez zegara i bez
 *  stanu. Używają ich historia (`routine-history.ts`: filtry §3.2 pkt 7–9, przycięcie wpisu),
 *  detektor (`routine-detector.ts`: odcisk do zwijania §4.2, redakcja §3.5, weryfikacja R9 §4.6),
 *  magazyn (`routine-store.ts`: `templateRev`, odcisk tytułu) i usługa (`routines.ts`: `fill` przy
 *  uruchomieniu, §6.3 / §7.1).
 *
 *  Poufność: nic tu nie loguje. Wynik `fill` przy błędzie niesie wyłącznie kod i nazwę
 *  placeholdera (nazwa pochodzi z szablonu, nigdy z wartości wpisanej przez człowieka).
 *
 *  Filtr sekretów (K0-25: lista bez zmian wobec v1) ma znany, przyjęty koszt: pełne SHA commitów
 *  (40 hex) i długie identyfikatory w URL-ach też dają `true` — polecenie z nimi nie trafia do
 *  historii wcale (R6). Testy korpusu dokumentują ten koszt zamiast go usuwać. */
import { createHash } from "node:crypto";
import { TERMINAL_UNSAFE_CHARS } from "@mc/shared";

// ── Stałe (spec D2 §3.2, §3.3, §3.5, §4.5, §6.3) ─────────────────────────────────────────────

/** Długość odcisku (`fp`) i `templateRev` w znakach hex. */
export const FP_LENGTH = 12;
/** Tytuł rutyny/propozycji: `line(title, 60)` (§4.6 pkt 3, §6.3). */
export const TITLE_MAX_CHARS = 60;
/** Szablon: ≤2000 znaków (§4.5, §6.3). */
export const TEMPLATE_MAX_CHARS = 2000;
/** Placeholdery: najwyżej 4 na szablon (R11). */
export const MAX_PLACEHOLDERS = 4;
/** Wartość placeholdera przy uruchomieniu: 1–200 znaków, jedna linia (§6.3). */
export const PLACEHOLDER_VALUE_MAX_CHARS = 200;
/** Tekst wpisu w payloadzie detektora po redakcji (§3.5, §4.2 pkt 4). */
export const MODEL_TEXT_MAX_CHARS = 400;
/** Tekst wpisu w `history.jsonl` (R5, §3.2 akapit końcowy). */
export const HISTORY_TEXT_MAX_CHARS = 1000;
/** Polecenie krótsze (po `trim`) jest trywialne (§3.2 pkt 7). */
export const TRIVIAL_MIN_CHARS = 12;

/** Nazwa placeholdera `{{nazwa}}` (R11, §4.6 pkt 4). */
export const PLACEHOLDER_NAME_RE = /^[a-z][a-z0-9_]{0,23}$/;

/** Stoplista „trywialnych” poleceń (§3.2 pkt 7): cały tekst bez interpunkcji, bez względu na
 *  wielkość liter (i — tu jawnie — bez względu na polskie znaki: „jedz” = „jedź”). */
export const TRIVIAL_STOPLIST: readonly string[] = Object.freeze([
  "tak", "ok", "dalej", "kontynuuj", "continue", "yes", "go", "jedź", "popraw", "zrób to",
]);

/** Wbudowane komendy Claude Code (§3.2 pkt 8): polecenie zaczynające się od jednej z nich nie
 *  trafia do historii (`builtin`). Komenda spoza listy (skill, komenda użytkownika) jest dowodem
 *  z `cmd: true` (R12). Lista dosłownie ze spec D2 v2. */
export const BUILTIN_COMMANDS: readonly string[] = Object.freeze([
  "/model", "/clear", "/compact", "/config", "/login", "/logout", "/resume", "/cost", "/help", "/exit",
  "/status", "/permissions", "/hooks", "/mcp", "/memory", "/init", "/doctor", "/effort", "/agents",
  "/bashes", "/rewind", "/add-dir", "/ide", "/vim", "/theme", "/terminal-setup", "/upgrade", "/usage",
  "/context", "/export", "/review", "/security-review", "/statusline",
]);

const BUILTIN_SET: ReadonlySet<string> = new Set(BUILTIN_COMMANDS);

// ── Skróty ───────────────────────────────────────────────────────────────────────────────────

/** SHA-1 tekstu (UTF-8) jako 40 znaków hex — także klucz blokady `(routineId, sha1(prompt))`
 *  (K0-26, `activeByRoutine(id, promptSha1)` w K0-28a). */
export function sha1Hex(text: string): string {
  return createHash("sha1").update(text, "utf8").digest("hex");
}

/** Wersja szablonu: `sha1(template).slice(0, 12)` (§5.1); `approve` porównuje ją z `expect` (R25). */
export function templateRev(template: string): string {
  return sha1Hex(template).slice(0, FP_LENGTH);
}

/** Przycięcie do `max` znaków (punktów kodowych — nigdy nie rozcina pary surogatów); dłuższy
 *  tekst kończy się „…” i razem z nim ma dokładnie `max` znaków. */
export function clip(text: string, max: number): string {
  if (text.length <= max) return text; // jednostki UTF-16 ≥ punkty kodowe
  const cps = Array.from(text);
  if (cps.length <= max) return text;
  return max <= 0 ? "" : cps.slice(0, max - 1).join("") + "…";
}

/** Znaki, których kanał terminala nie przepuszcza (C0/C1, DEL, U+2028/2029, znaki kierunku
 *  tekstu) — wersja globalna wspólnej reguły z `@mc/shared`. */
const UNSAFE_GLOBAL = new RegExp(TERMINAL_UNSAFE_CHARS.source, "gu");

/** Jedna linia: znaki sterujące i kierunku tekstu → spacja, białe znaki scalone, brzegi obcięte,
 *  przycięcie do `max` (tytuły `line(title, 60)`, etykiety, próbki). */
export function line(text: string, max: number): string {
  return clip(text.replace(UNSAFE_GLOBAL, " ").replace(/\s+/g, " ").trim(), max);
}

/** Tekst wpisu historii (§3.2, akapit po liście): znaki sterujące poza `\n` (oraz znaki kierunku
 *  tekstu) → spacja, `trim`, przycięcie do 1000 znaków z „…”. */
export function historyText(text: string): string {
  return clip(text.replace(UNSAFE_GLOBAL, (c) => (c === "\n" ? "\n" : " ")).trim(), HISTORY_TEXT_MAX_CHARS);
}

/** Zdejmuje znaki diakrytyczne (NFD bez znaków łączących) i „ł/Ł”, które w Unicode się nie
 *  rozkładają; wynik w NFC. */
function foldDiacritics(text: string): string {
  return text.normalize("NFD").replace(/\p{M}+/gu, "").replace(/ł/g, "l").replace(/Ł/g, "L").normalize("NFC");
}

// ── Normalizacja i odcisk (§4.2 pkt 2, §3.3) ────────────────────────────────────────────────

/** URL: schemat ≤32 znaków (ogranicznik trzyma czas liniowy przy ciągach `a.a.a…`) albo `www.`. */
const URL_RE = /\b(?:[a-z][a-z0-9+.-]{0,31}:\/\/|www\.)[^\s<>"'`)\]}]+/g;

/** Miesiące po zdjęciu znaków diakrytycznych i małymi literami: polskie we wszystkich używanych
 *  przypadkach, angielskie pełne nazwy (skrótów nie ma — „jan” to też imię). Z opcjonalnym dniem
 *  przed i rokiem po: „3 listopada 2026” → jedno `<d>`. */
const MONTHS = [
  "stycz(?:en|nia|niu|niem)", "lut(?:y|ego|ym)", "mar(?:zec|ca|cu|cem)", "kwie(?:cien|tnia|tniu|tniem)",
  "maj(?:a|u|em)?", "czerw(?:iec|ca|cu|cem)", "lip(?:iec|ca|cu|cem)", "sierp(?:ien|nia|niu|niem)",
  "wrze(?:sien|snia|sniu|sniem)", "pazdziernik(?:a|u|iem)?", "listopad(?:a|zie|em)?", "grud(?:zien|nia|niu|niem)",
  "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
  "november", "december",
].join("|");
const MONTH_RE = new RegExp(`(?:(?<![\\w.])\\d{1,2}\\.?\\s+)?\\b(?:${MONTHS})\\b(?:\\s+\\d{4}(?!\\d))?`, "g");
/** Daty liczbowe wg spec: `\d{1,4}[./-]\d{1,2}([./-]\d{2,4})?` (tu z granicami cyfr). */
const DATE_RE = /(?<!\d)\d{1,4}[./-]\d{1,2}(?:[./-]\d{2,4})?(?!\d)/g;
const NUMBER_RE = /\d+(?:[.,]\d+)*/g;
/** Interpunkcja obcinana na brzegach całego tekstu (bez `#`, `/`, `<`, `>` — to znaczniki
 *  normalizacji i komend). Wszystkie znaki z BMP, więc wystarcza porównanie jednostek UTF-16. */
const EDGE_CHARS: ReadonlySet<string> = new Set(Array.from(" .,;:!?…\"'`„”“‚‘’«»()[]{}*_~|–—-"));
/** Interpunkcja otwierająca i zamykająca wokół słowa (ścieżka w nawiasie, na końcu zdania). */
const OPEN_CHARS: ReadonlySet<string> = new Set(Array.from("(\"'`„“«‚‘[{"));
const CLOSE_CHARS: ReadonlySet<string> = new Set(Array.from(")\"'`”»’]},;:!?.…"));

/** Obcina znaki z `set` na obu brzegach — pętlą, bez wyrażenia z nawrotami (wejście bywa długie). */
function trimSet(text: string, set: ReadonlySet<string>): string {
  let a = 0;
  let b = text.length;
  while (a < b && set.has(text[a])) a++;
  while (b > a && set.has(text[b - 1])) b--;
  return text.slice(a, b);
}

/** Czy rdzeń słowa (już małymi literami) jest ścieżką: `~`, `~/…`, `./…`, `../…`, absolutna
 *  z co najmniej dwoma segmentami (`/a/b`; samo `/standup` to komenda, nie ścieżka) albo względna
 *  z literą i (≥2 ukośnikami albo rozszerzeniem: `src/core/x.ts`, `a/b/c`; „i/lub” zostaje). */
function isPathCore(core: string): boolean {
  if (core === "~" || core.startsWith("~/")) return true;
  if (/^\.{1,2}\/./.test(core)) return true;
  if (core.startsWith("/")) return /^\/[^/\s]+\//.test(core);
  if (!/^[^/\s]+(?:\/[^/\s]*)+$/.test(core) || !/\p{L}/u.test(core)) return false;
  return (core.match(/\//g)?.length ?? 0) >= 2 || /\.[a-z0-9]{1,8}$/.test(core);
}

/** Słowo (bez spacji) → `<p>`, gdy jego rdzeń bez interpunkcji otwierającej/zamykającej jest
 *  ścieżką; interpunkcja wokół zostaje. */
function pathToken(tok: string): string {
  let a = 0;
  let b = tok.length;
  while (a < b && OPEN_CHARS.has(tok[a])) a++;
  while (b > a && CLOSE_CHARS.has(tok[b - 1])) b--;
  const core = tok.slice(a, b);
  return core && isPathCore(core) ? tok.slice(0, a) + "<p>" + tok.slice(b) : tok;
}

/** Normalizacja do odcisku (§4.2 pkt 2): NFKC, małe litery, bez znaków diakrytycznych
 *  („zrob” = „zrób”), URL-e → `<u>`, ścieżki → `<p>`, daty (liczbowe i z nazwą miesiąca) → `<d>`,
 *  liczby → `#`, scalone białe znaki, obcięta interpunkcja na brzegach. Komenda na początku
 *  (`/daily-review`) zostaje słowem — różne skille dają różne odciski. Czas liniowy względem
 *  długości wejścia (białe znaki scalane na starcie, brzegi i słowa obcinane pętlą). */
export function normalize(text: string): string {
  let s = foldDiacritics(text.normalize("NFKC").toLowerCase()).replace(/\s+/g, " ");
  s = s.replace(URL_RE, "<u>");
  s = s.split(" ").map(pathToken).join(" ");
  s = s.replace(MONTH_RE, "<d>");
  s = s.replace(DATE_RE, "<d>");
  s = s.replace(NUMBER_RE, "#");
  return trimSet(s.replace(/\s+/g, " "), EDGE_CHARS);
}

/** Odcisk polecenia (i tytułu, §4.6 pkt 7a): `sha1(normalize(text) + "\0" + projectId)`,
 *  pierwsze 12 znaków hex (§3.3). */
export function fingerprint(text: string, projectId: string): string {
  return sha1Hex(normalize(text) + "\u0000" + projectId).slice(0, FP_LENGTH);
}

// ── Sekrety (§3.2 pkt 9, R6, K0-25) ─────────────────────────────────────────────────────────

/** Wzorce wprost z listy spec (z granicą słowa przed prefiksami, żeby „task-…”/„desk-…” nie
 *  udawały `sk-…`). JWT (`eyJ[A-Za-z0-9_-]{20,}\.`) sprawdza osobno `hasJwt`. */
const SECRET_PATTERNS: readonly RegExp[] = [
  /\bsk-ant-/,
  /\bsk-[A-Za-z0-9]{20,}/,
  /\b(?:ghp|gho)_/,
  /\bgithub_pat_/,
  /\bxox[abp]-/,
  /AKIA[0-9A-Z]{16}/,
  /-----BEGIN [A-Z ]*PRIVATE KEY-----/,
  /(?:password|hasło|haslo|token|secret|api[_-]?key)\s*[:=]\s*\S{6,}/iu,
];

const JWT_RUN_RE = /[A-Za-z0-9_-]+/g;

/** `eyJ[A-Za-z0-9_-]{20,}\.` w czasie liniowym: maksymalny ciąg znaków tej klasy, po którym stoi
 *  kropka i w którym po pierwszym „eyJ” zostaje ≥20 znaków (wyrażenie wprost ma kwadratowe nawroty
 *  przy wielu „eyJ” bez kropki). */
function hasJwt(text: string): boolean {
  for (const m of text.matchAll(JWT_RUN_RE)) {
    const run = m[0];
    if (text[(m.index ?? 0) + run.length] !== ".") continue;
    const i = run.indexOf("eyJ");
    if (i >= 0 && run.length - i - 3 >= 20) return true;
  }
  return false;
}

/** Ciąg hex ≥40 znaków (pełne SHA-1/SHA-256, klucze hex) — koszt przyjęty w K0-25. */
const HEX_RUN_RE = /(?<![0-9A-Za-z])[0-9a-fA-F]{40,}(?![0-9A-Za-z])/;
/** Kandydat na ciąg base64/base64url ≥40 znaków bez spacji. */
const B64_RUN_RE = /[A-Za-z0-9+/=_-]{40,}/g;

/** Czy ciąg ≥40 znaków alfabetu base64 wygląda jak losowy token, a nie jak ścieżka albo
 *  identyfikator ze słów: ma cyfrę, małą literę i co najmniej 25% wielkich liter wśród liter.
 *  Losowe base64 ma ok. 50% wielkich liter (26 z 52 liter alfabetu), ścieżki `/Users/…`,
 *  kebab-case i camelCase 0–16% (pomiar w dzienniku WP1-E1). Badany jest cały ciąg oraz każdy
 *  jego segment między `/` o długości ≥40 (identyfikator w URL-u z długą ścieżką przed nim). */
function randomLooking(run: string): boolean {
  const letters = run.replace(/[^A-Za-z]/g, "");
  const upper = run.replace(/[^A-Z]/g, "").length;
  return /\d/.test(run) && /[a-z]/.test(run) && letters.length > 0 && upper / letters.length >= 0.25;
}

/** Znamiona sekretu (§3.2 pkt 9): lista wzorców spec + ciąg base64/hex ≥40 znaków bez spacji.
 *  `true` = polecenie nie trafia do historii wcale (R6, bez redakcji). */
export function looksSecret(text: string): boolean {
  if (SECRET_PATTERNS.some((re) => re.test(text))) return true;
  if (hasJwt(text) || HEX_RUN_RE.test(text)) return true;
  for (const m of text.matchAll(B64_RUN_RE)) {
    const run = m[0];
    if (randomLooking(run)) return true;
    if (run.includes("/") && run.split("/").some((seg) => seg.length >= 40 && randomLooking(seg))) return true;
  }
  return false;
}

// ── Polecenia trywialne i komendy (§3.2 pkt 7–8) ────────────────────────────────────────────

function stopKey(text: string): string {
  return foldDiacritics(text.normalize("NFKC").toLowerCase()).replace(/[\p{P}\p{S}]+/gu, " ").replace(/\s+/g, " ").trim();
}

const STOP_KEYS: ReadonlySet<string> = new Set(TRIVIAL_STOPLIST.map(stopKey));

/** Trywialne (§3.2 pkt 7): po `trim` krótsze niż 12 znaków albo — bez interpunkcji i symboli,
 *  bez względu na wielkość liter i polskie znaki — równe pozycji stoplisty („Kontynuuj!!!!!!”). */
export function isTrivial(text: string): boolean {
  const t = text.trim();
  if (Array.from(t).length < TRIVIAL_MIN_CHARS) return true;
  return STOP_KEYS.has(stopKey(t));
}

export type CommandKind = "shell" | "builtin" | "cmd" | "text";

export interface CommandInfo {
  kind: CommandKind;
  /** `/nazwa` małymi literami dla `builtin` i `cmd`; `null` dla `shell` i `text`. */
  name: string | null;
}

/** `/nazwa` na początku, zakończona spacją albo końcem tekstu; nazwa bez `/`, więc ścieżka
 *  `/Users/x/plik.md` nie jest komendą. Skille wtyczek mają `:` (`/cloudflare:wrangler`). */
const COMMAND_RE = /^\/([A-Za-z0-9][\w:.-]*)(?=\s|$)/;

/** Klasa polecenia (§3.2 pkt 8): `!…` → `shell`; `/nazwa` z listy `BUILTIN_COMMANDS` →
 *  `builtin` (bez względu na wielkość liter); inna `/nazwa` → `cmd` (zapis z `cmd: true`, R12);
 *  reszta → `text`. */
export function commandKind(text: string): CommandInfo {
  const t = text.trimStart();
  if (t.startsWith("!")) return { kind: "shell", name: null };
  const m = COMMAND_RE.exec(t);
  if (!m) return { kind: "text", name: null };
  const name = "/" + m[1].toLowerCase();
  return { kind: BUILTIN_SET.has(name) ? "builtin" : "cmd", name };
}

// ── Redakcja przed modelem (§3.5, §4.2 pkt 4) ───────────────────────────────────────────────

export interface RedactOptions {
  /** Katalog domowy (np. `os.homedir()`); zamieniany na `~`. Funkcja go nie odczytuje sama. */
  home?: string | null;
  /** Domyślnie 400 (`MODEL_TEXT_MAX_CHARS`). */
  max?: number;
}

function escapeRe(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/** `/Users/<x>` i `/home/<x>` na początku ścieżki (nie w środku URL-a ani ścieżki po `~`). */
const GENERIC_HOME_RE = /(?<![\w.~-])\/(?:Users|home)\/[^/\s"'`)\]}>]+/g;
const EMAIL_RE = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/g;
const LONG_DIGITS_RE = /\d{6,}/g;

/** Tekst wpisu dla detektora (§3.5): katalog domowy → `~` (podany i każdy `/Users/<x>`,
 *  `/home/<x>`), adresy e-mail → `<email>`, ciągi ≥6 cyfr → `<liczba>`, przycięcie do 400 znaków.
 *  Wejście dłuższe niż 8 × `max` jest najpierw przycinane (wynik i tak ma ≤`max` znaków, a
 *  wyrażenie e-maila nie dostaje setek KB). */
export function redactForModel(text: string, options: RedactOptions = {}): string {
  const max = options.max ?? MODEL_TEXT_MAX_CHARS;
  let s = clip(text, Math.max(max, 1) * 8);
  const home = options.home ? options.home.replace(/\/+$/, "") : "";
  if (home.length > 1) s = s.replace(new RegExp(escapeRe(home) + "(?![\\w.-])", "g"), "~");
  s = s.replace(GENERIC_HOME_RE, "~");
  s = s.replace(EMAIL_RE, "<email>");
  s = s.replace(LONG_DIGITS_RE, "<liczba>");
  return clip(s, max);
}

// ── Placeholdery i wypełnianie szablonu (R11, §4.6 pkt 4–5, §6.3) ─────────────────────────────

/** `{{nazwa}}`: zawartość bez klamer i bez nowej linii (wyrażenie bez nakładających się
 *  kwantyfikatorów — czas liniowy). Spacje i tabulatory przy nazwie są dozwolone i obcinane
 *  w kodzie: `{{ klient }}` = `{{klient}}`. */
const PLACEHOLDER_RE = /\{\{([^{}\r\n]*)\}\}/g;
const SPACE_TAB: ReadonlySet<string> = new Set([" ", "\t"]);

function placeholderKey(raw: string): string {
  return trimSet(raw, SPACE_TAB);
}

export function validPlaceholderName(name: unknown): name is string {
  return typeof name === "string" && PLACEHOLDER_NAME_RE.test(name);
}

export interface ParsedPlaceholders {
  /** Poprawne nazwy w kolejności pierwszego wystąpienia, bez powtórzeń. */
  names: string[];
  /** Zawartości `{{…}}`, które nie są poprawną nazwą (`{{Klient}}`, `{{a-b}}`, `{{}}`), bez powtórzeń. */
  invalid: string[];
}

export function parsePlaceholders(template: string): ParsedPlaceholders {
  const names: string[] = [];
  const invalid: string[] = [];
  for (const m of template.matchAll(PLACEHOLDER_RE)) {
    const name = placeholderKey(m[1]);
    if (validPlaceholderName(name)) { if (!names.includes(name)) names.push(name); }
    else if (!invalid.includes(name)) invalid.push(name);
  }
  return { names, invalid };
}

export interface PlaceholderCheck {
  /** Poprawne nazwy użyte w szablonie (kolejność wystąpienia). */
  used: string[];
  /** Złe nazwy: w szablonie (`{{…}}`) albo na liście zadeklarowanych (niebędące napisem → `"?"`). */
  invalid: string[];
  /** Użyte w szablonie, niezadeklarowane → `bad-placeholder` (§4.6 pkt 4). */
  undeclared: string[];
  /** Zadeklarowane, nieużyte — wołający je usuwa (§4.6 pkt 4). */
  unused: string[];
  /** Zadeklarowane więcej niż raz. */
  duplicates: string[];
  /** Brak złych nazw, niezadeklarowanych i duplikatów, a użytych ≤ `MAX_PLACEHOLDERS`. */
  ok: boolean;
}

/** Zgodność zbioru `{{x}}` w szablonie z zadeklarowanymi nazwami (§4.6 pkt 4, §6.3). Limit 4
 *  liczony na użytych — po usunięciu nieużytych zadeklarowane = użyte. */
export function checkPlaceholders(template: string, declared: readonly unknown[]): PlaceholderCheck {
  const { names: used, invalid } = parsePlaceholders(template);
  const seen = new Set<string>();
  const duplicates: string[] = [];
  const declaredOk: string[] = [];
  for (const d of declared) {
    if (!validPlaceholderName(d)) {
      const raw = typeof d === "string" ? d : "?";
      if (!invalid.includes(raw)) invalid.push(raw);
      continue;
    }
    if (seen.has(d)) { if (!duplicates.includes(d)) duplicates.push(d); continue; }
    seen.add(d);
    declaredOk.push(d);
  }
  const undeclared = used.filter((n) => !seen.has(n));
  const unused = declaredOk.filter((n) => !used.includes(n));
  const ok = invalid.length === 0 && undeclared.length === 0 && duplicates.length === 0 && used.length <= MAX_PLACEHOLDERS;
  return { used, invalid, undeclared, unused, duplicates, ok };
}

/** Wartość placeholdera (§6.3): napis, po `trim` 1–200 znaków, bez znaków sterujących (także
 *  `\n` i `\t`) i bez znaków kierunku tekstu (`TERMINAL_UNSAFE_CHARS`). */
export function validPlaceholderValue(value: unknown): value is string {
  if (typeof value !== "string" || TERMINAL_UNSAFE_CHARS.test(value)) return false;
  const n = Array.from(value.trim()).length;
  return n >= 1 && n <= PLACEHOLDER_VALUE_MAX_CHARS;
}

export type FillError = "missing-value" | "bad-value" | "bad-placeholder";

export type FillResult =
  | { ok: true; text: string }
  | { ok: false; error: FillError; name: string };

/** Wypełnia szablon (§7.1 pkt 2, §4.6 pkt 5 z przykładami): każda użyta nazwa musi mieć własną
 *  wartość (`missing-value`) poprawną wg `validPlaceholderValue` (`bad-value`); zła nazwa w
 *  szablonie → `bad-placeholder` (nazwa przycięta do 24 znaków). Wartości nieużyte są pomijane.
 *  Podstawienie jednoprzebiegowe i dosłowne: wartość z `{{x}}` albo `$&` nie jest rozwijana.
 *  Wynik nie jest sprawdzany `validCommanderPrompt` — robi to wołający (§6.3, §7.1). */
export function fill(template: string, values: Readonly<Record<string, unknown>>): FillResult {
  const { names, invalid } = parsePlaceholders(template);
  if (invalid.length > 0) return { ok: false, error: "bad-placeholder", name: line(invalid[0], 24) };
  for (const name of names) {
    if (!Object.prototype.hasOwnProperty.call(values, name)) return { ok: false, error: "missing-value", name };
    if (!validPlaceholderValue(values[name])) return { ok: false, error: "bad-value", name };
  }
  const text = template.replace(PLACEHOLDER_RE, (_match, raw: string) => (values[placeholderKey(raw)] as string).trim());
  return { ok: true, text };
}
