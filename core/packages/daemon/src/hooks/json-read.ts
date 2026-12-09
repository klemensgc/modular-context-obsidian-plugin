/** Ścisły odczyt plików ustawień dla `dockd hooks` (D5 v2 §4.1, D5-14, D5-15, K0-15). Czyste funkcje, bez I/O.
 *
 *  Python (`read_json`, IH:270-278) dekoduje bajty `raw.decode("utf-8")` i woła `json.loads`; zły UTF-8,
 *  BOM i błąd składni kończą się kodem 3. Tu to samo, z jawnymi kodami (`error.code` w JSON, §2.2):
 *    - `bom`    — plik zaczyna się od `EF BB BF`. Sprawdzane na bajtach PRZED dekodowaniem, a dekoder ma
 *                 `ignoreBOM: true`, bo `TextDecoder` bez tej opcji po cichu zdejmuje BOM i plik zostałby
 *                 zapisany bez niego (D5-15);
 *    - `utf8`   — `TextDecoder("utf-8", {fatal: true})` odrzuca sekwencję (zamiast podstawiać U+FFFD);
 *    - `syntax` — `JSON.parse` odrzuca tekst (w tym literały `NaN`/`Infinity`, które Python przyjmuje — O-15).
 *  Komunikat błędu to sama etykieta (`BOM` / `utf8` / `SyntaxError`, O-4) — nigdy tekst V8, bo ten cytuje
 *  fragment pliku, a JSON dla aplikacji i logi nie mogą nieść treści cudzych ustawień.
 *
 *  `parseLossless` mówi, czy przejście pliku przez `JSON.parse`/`JSON.stringify` zmieniłoby jego treść
 *  (D5-14 → odmowa `lossy-json` w instalatorze, tylko gdy plik byłby zapisany — O-5):
 *    - liczba, której tekst źródłowy ≠ `JSON.stringify(wartość)` (`1.0`, `1e3`, `-0`, liczby > 2^53, które
 *      tracą precyzję) — źródło z trzeciego argumentu revivera (`context.source`, Node ≥ 22, K0-15);
 *    - klucz obiektu będący indeksem tablicy (`/^(0|[1-9]\d*)$/` i ≤ 2^32−2): JS przestawia takie klucze na
 *      początek obiektu w porządku rosnącym, Python zachowuje kolejność z pliku. Kolejności źródłowej reviver
 *      nie widzi, więc każdy taki klucz w obiekcie (nie w tablicy) daje `lossy` — świadomie zachowawczo;
 *    - liczba bez `context.source` (Node bez tej funkcji) — `no-source`, też `lossy` (fail-closed; CLI i tak
 *      odmawia wcześniej kodem `node-too-old`, §2.1).
 *  Czego reviver nie widzi i co Python robi tak samo (bez odmowy): zdublowane klucze (wygrywa ostatnia wartość
 *  na miejscu pierwszego klucza w obu językach), inne zapisy ucieczek w napisach (wartość ta sama). */

export type JsonReadCode = "bom" | "utf8" | "syntax";

const LABELS: Readonly<Record<JsonReadCode, string>> = Object.freeze({ bom: "BOM", utf8: "utf8", syntax: "SyntaxError" });

/** Błąd odczytu pliku ustawień: `code` dla `error.code` (JSON), `label` dla komunikatu
 *  `uszkodzony JSON w <ścieżka>: <label>` (D5 v2 §4.2). Bez `cause` i bez tekstu V8 (treść pliku). */
export class JsonReadError extends Error {
  readonly code: JsonReadCode;
  readonly label: string;
  constructor(code: JsonReadCode) {
    super(LABELS[code]);
    this.name = "JsonReadError";
    this.code = code;
    this.label = LABELS[code];
  }
}

/** Trzy bajty BOM UTF-8. */
export const UTF8_BOM: ReadonlyArray<number> = Object.freeze([0xef, 0xbb, 0xbf]);

export function hasUtf8Bom(bytes: Uint8Array): boolean {
  return bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf;
}

/** Bajty → tekst: BOM → `JsonReadError("bom")`, zły UTF-8 → `JsonReadError("utf8")`. Bez zdejmowania BOM. */
export function decodeStrict(bytes: Uint8Array): string {
  if (hasUtf8Bom(bytes)) throw new JsonReadError("bom");
  try {
    return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
  } catch {
    throw new JsonReadError("utf8");
  }
}

/** Powód „stratności” (bez wartości i bez ścieżek — do logu i JSON wolno tylko kod). */
export type LossyReason = "number" | "index-key" | "no-source";

export interface LosslessParse {
  readonly data: unknown;
  /** `true` = `JSON.stringify(data)` nie odtworzy treści pliku (D5-14). */
  readonly lossy: boolean;
  /** Unikalne powody w kolejności pierwszego wystąpienia; pusta tablica, gdy `lossy === false`. */
  readonly reasons: ReadonlyArray<LossyReason>;
}

/** Trzeci argument revivera (propozycja „JSON.parse source text access”, Node ≥ 22): `source` tylko dla prymitywów. */
interface ReviverContext { readonly source?: string }

const INDEX_KEY_RE = /^(0|[1-9]\d*)$/;
const MAX_ARRAY_INDEX = 2 ** 32 - 2;

/** Klucz, który JS traktuje jak indeks tablicy (kanoniczna liczba całkowita 0 … 2^32−2) i przestawia na początek obiektu. */
export function isIndexKey(key: string): boolean {
  return INDEX_KEY_RE.test(key) && Number(key) <= MAX_ARRAY_INDEX;
}

/** `JSON.parse` z wykrywaniem stratności (opis na górze pliku). Błąd składni → `JsonReadError("syntax")`. */
export function parseLossless(text: string): LosslessParse {
  const reasons = new Set<LossyReason>();
  let data: unknown;
  try {
    data = JSON.parse(text, function (this: unknown, key: string, value: unknown, context?: ReviverContext): unknown {
      // `this` = obiekt-rodzic; w tablicy klucze "0", "1", … to zwykłe indeksy. Korzeń ma klucz "".
      if (!Array.isArray(this) && isIndexKey(key)) reasons.add("index-key");
      if (typeof value === "number") {
        const source = context?.source;
        if (typeof source !== "string") reasons.add("no-source");
        else if (source !== JSON.stringify(value)) reasons.add("number");
      }
      return value;
    });
  } catch {
    throw new JsonReadError("syntax");
  }
  return { data, lossy: reasons.size > 0, reasons: [...reasons] };
}

/** Pełny ścisły odczyt bajtów pliku: `decodeStrict` + `parseLossless`. */
export function parseStrict(bytes: Uint8Array): LosslessParse {
  return parseLossless(decodeStrict(bytes));
}

let reviverSource: boolean | undefined;

/** Czy ten Node podaje `context.source` w reviverze (H-13; `dockd hooks` bez tego odmawia: `node-too-old`). */
export function hasReviverSource(): boolean {
  if (reviverSource === undefined) {
    try {
      reviverSource = JSON.parse("1.0", (_key: string, _value: unknown, context?: ReviverContext) => context?.source) === "1.0";
    } catch {
      reviverSource = false;
    }
  }
  return reviverSource;
}
