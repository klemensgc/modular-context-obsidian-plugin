/** Znaki, których człowiek nie widzi, a model lub terminal czyta: formatujące (`\p{Cf}`: zero-width, kierunek tekstu,
 *  tagi U+E0000–E007F, BOM, miękki dywiz), selektory wariantu (ukryty zapis bitów), wypełniacze Hangul, separatory
 *  linii U+2028/U+2029 i znaki sterujące C0/C1 poza `\n` i `\t`. Tekst, który człowiek zatwierdza na ekranie, ma być
 *  dokładnie tym, co dostaje agent.
 *
 *  Zostają, bo należą do widocznego tekstu: `\r` przed `\n`, BOM na samym początku, pojedynczy U+FE0F po znaku emoji
 *  (ostrzeżenie, cyfra w ramce), U+200D między emoji (emoji rodzinne, zawody), U+200C i U+200D między literami pism, które ich
 *  używają (arabskie z perskim, syryjskie, indyjskie), oraz tagi flagi regionu po U+1F3F4. Każdy inny przypadek tych
 *  znaków liczy się jako ukryty. */
// eslint-disable-next-line no-control-regex
const HIDDEN_SOURCE = "[\\p{Cf}\\u0000-\\u0008\\u000b-\\u001f\\u007f-\\u009f\\u2028\\u2029\\u034f\\u115f\\u1160\\u3164\\uffa0\\ufe00-\\ufe0f\\u{e0100}-\\u{e01ef}]";
const HIDDEN_ALL = new RegExp(HIDDEN_SOURCE, "gu");

const EMOJI = /\p{Emoji}/u;
const PICTO = /\p{Extended_Pictographic}/u;
const MODIFIER = /\p{Emoji_Modifier}/u;
/** Litery i znaki łączące pism, w których U+200C/U+200D zmieniają kształt liter. */
const JOINING = /[\p{Script=Arabic}\p{Script=Syriac}\p{Script=Nko}\p{Script=Mongolian}\p{Script=Devanagari}\p{Script=Bengali}\p{Script=Gurmukhi}\p{Script=Gujarati}\p{Script=Oriya}\p{Script=Tamil}\p{Script=Telugu}\p{Script=Kannada}\p{Script=Malayalam}\p{Script=Sinhala}]/u;
const LETTER = /[\p{L}\p{M}]/u;
/** Flaga regionu: U+1F3F4, tagi U+E0020–E007E i tag końca U+E007F. */
const FLAG_TAGS = /\u{1f3f4}([\u{e0020}-\u{e007e}]+\u{e007f})/gu;

/** Znak kończący się tuż przed indeksem `i` (jednostki UTF-16); "" na początku tekstu. */
function before(text: string, i: number): string {
  if (i <= 0) return "";
  const lo = text.charCodeAt(i - 1);
  const start = lo >= 0xdc00 && lo <= 0xdfff && i >= 2 ? i - 2 : i - 1;
  return String.fromCodePoint(text.codePointAt(start)!);
}
function after(text: string, i: number): string {
  const cp = text.codePointAt(i);
  return cp === undefined ? "" : String.fromCodePoint(cp);
}

function joinsLetters(text: string, i: number, len: number): boolean {
  const p = before(text, i), n = after(text, i + len);
  return !!p && !!n && LETTER.test(p) && LETTER.test(n) && JOINING.test(p) && JOINING.test(n);
}

/** Emoji przed ZWJ: piktogram, opcjonalnie z modyfikatorem skóry albo pojedynczym U+FE0F. */
function emojiEndsAt(text: string, i: number): boolean {
  let p = before(text, i);
  if (p === "\ufe0f" || MODIFIER.test(p)) { i -= p.length; p = before(text, i); }
  return !!p && PICTO.test(p);
}

/** Zakresy tagów, które tworzą flagę regionu (wolno je zostawić). */
function flagTagRanges(text: string): [number, number][] {
  const out: [number, number][] = [];
  for (const m of text.matchAll(FLAG_TAGS)) {
    const start = m.index! + 2;
    out.push([start, start + m[1].length]);
  }
  return out;
}

/** Czy znak `ch` pod indeksem `i` należy do widocznego tekstu mimo klasy ukrytych. */
function visibleHere(text: string, i: number, ch: string, flags: [number, number][]): boolean {
  switch (ch) {
    case "\r": return text[i + 1] === "\n";
    case "\ufeff": return i === 0;
    case "\ufe0f": {
      const p = before(text, i);
      return !!p && p !== "\ufe0f" && EMOJI.test(p);
    }
    case "\u200d": return (emojiEndsAt(text, i) && PICTO.test(after(text, i + 1))) || joinsLetters(text, i, 1);
    case "\u200c": return joinsLetters(text, i, 1);
  }
  const cp = ch.codePointAt(0)!;
  if (cp >= 0xe0020 && cp <= 0xe007f) return flags.some(([a, b]) => i >= a && i < b);
  return false;
}

/** Indeksy (początek, długość) znaków ukrytych w tekście. */
function hiddenSpans(text: string, firstOnly: boolean): [number, number][] {
  const out: [number, number][] = [];
  let flags: [number, number][] | null = null;
  for (const m of text.matchAll(HIDDEN_ALL)) {
    const ch = m[0], i = m.index!;
    const cp = ch.codePointAt(0)!;
    if (cp >= 0xe0020 && cp <= 0xe007f && !flags) flags = flagTagRanges(text);
    if (visibleHere(text, i, ch, flags ?? [])) continue;
    out.push([i, ch.length]);
    if (firstOnly) break;
  }
  return out;
}

/** Czy tekst zawiera choć jeden znak niewidoczny albo kierunkowy. */
export function hasHiddenChars(text: string): boolean {
  return hiddenSpans(text, true).length > 0;
}

/** Tekst bez znaków niewidocznych i kierunkowych; `\n` i `\t` zostają, U+2028/U+2029 stają się `\n`. */
export function stripHiddenChars(text: string): string {
  const t = text.replace(/[\u2028\u2029]/g, "\n");
  const spans = hiddenSpans(t, false);
  if (!spans.length) return t;
  let out = "", at = 0;
  for (const [i, len] of spans) { out += t.slice(at, i); at = i + len; }
  return out + t.slice(at);
}
