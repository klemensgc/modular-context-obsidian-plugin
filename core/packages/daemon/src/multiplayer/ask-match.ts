/** Etap 4, `/ask`: who the first words of a question name. One function for the typed `/ask` (the hook path) and for
 *  `modularos ask PERSON`, so both find the same person.
 *
 *  A pair matches by its whole name or by a run of whole words of it ("Nora" finds "MacBook Pro Nora", when the
 *  other side gave only its Mac's name). Case and diacritics do not matter ("lucja" finds "Łucja"). A run made only of
 *  generic Mac words ("MacBook", "Pro", "Air", "mini"…) never matches on its own; the whole name always does. The
 *  longest match wins; two pairs with the same longest match = ambiguous, with the names of both. */

/** Words of a Mac's name that say nothing about the person (folded, see `askFold`). */
export const GENERIC_NAME_WORDS: ReadonlySet<string> = new Set([
  "mac", "macs", "macbook", "macbooks", "imac", "mini", "studio", "pro", "air", "ultra",
  "laptop", "desktop", "computer", "komputer", "modularos", "moduleone",
]);

/** Most words a name can have for runs (names are at most 32 characters after `safeAskName`). */
const WORDS_MAX = 8;

const foldChar = (c: string): string => c.normalize("NFD").replace(/\p{M}/gu, "")
  .replace(/[łŁ]/g, "l").replace(/[øØ]/g, "o").replace(/ß/g, "ss").replace(/[đĐ]/g, "d").toLocaleLowerCase("en");

/** Lower case without diacritics; `ends[i]` = the index in `s` right after the character that gave folded index `i`. */
function foldMap(s: string): { f: string; ends: number[] } {
  let f = "";
  const ends: number[] = [];
  let i = 0;
  for (const ch of s) {
    i += ch.length;
    const x = foldChar(ch);
    f += x;
    for (let k = 0; k < x.length; k++) ends.push(i);
  }
  return { f, ends };
}

/** Lower case without diacritics (Polish `ł` too). */
export const askFold = (s: string): string => foldMap(s.normalize("NFC")).f;

export interface AskCandidate { peerId: string; name: string }
export type AskMatch =
  | { peerId: string; name: string; question: string }
  | { refusal: "unknown-person"; names: string[] }
  | { refusal: "ambiguous-person"; names: string[] };

/** The texts a pair can be named by: the whole name, and every run of its words that holds a non-generic word. */
function namesOf(name: string): string[] {
  const words = name.split(" ").filter(Boolean).slice(0, WORDS_MAX);
  const out = new Set<string>([askFold(name)]);
  for (let a = 0; a < words.length; a++) {
    for (let b = a + 1; b <= words.length; b++) {
      const run = words.slice(a, b);
      if (run.every((w) => GENERIC_NAME_WORDS.has(askFold(w)))) continue;
      out.add(askFold(run.join(" ")));
      // "Nora's MacBook": "Nora" names it too.
      if (b - a === 1 && /'s?$/i.test(run[0])) out.add(askFold(run[0].replace(/'s?$/i, "")));
    }
  }
  return [...out].filter(Boolean);
}

const uniq = (xs: string[]): string[] => [...new Set(xs)];

/** The pair named at the start of `text` and the question after the name. `people` carry safe names (`safeAskName`). */
export function matchAskPerson(text: string, people: AskCandidate[]): AskMatch {
  const src = text.normalize("NFC");
  const { f, ends } = foldMap(src);
  const all = uniq(people.map((p) => p.name).filter(Boolean));
  const hits: { peerId: string; name: string; len: number }[] = [];
  for (const p of people) {
    if (!p.name) continue;
    let best = 0;
    for (const c of namesOf(p.name)) {
      if (c.length <= best || !f.startsWith(c)) continue;
      if (f.length > c.length && !/[\s,:;!?]/.test(f[c.length])) continue;
      best = c.length;
    }
    if (best) hits.push({ peerId: p.peerId, name: p.name, len: best });
  }
  if (!hits.length) return { refusal: "unknown-person", names: all };
  const top = Math.max(...hits.map((h) => h.len));
  const won = hits.filter((h) => h.len === top);
  if (new Set(won.map((h) => h.peerId)).size > 1) return { refusal: "ambiguous-person", names: uniq(won.map((h) => h.name)) };
  const h = won[0];
  const question = src.slice(ends[h.len - 1]).replace(/^[\s,:;]+/, "").trim();
  return { peerId: h.peerId, name: h.name, question };
}
