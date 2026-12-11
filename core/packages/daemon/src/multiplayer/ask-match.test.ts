/** `/ask`: who the first words name (`matchAskPerson`), the same for the typed `/ask` and `modularos ask PERSON`.
 *  Reported on 2.7.2: `/ask nora …` to a pair shown as "MacBook Pro Nora" answered "nobody paired with this Mac has
 *  that name". */
import test from "node:test";
import assert from "node:assert/strict";
import { askFold, matchAskPerson, type AskCandidate } from "./ask-match";

const NORA: AskCandidate = { peerId: "p-nora", name: "MacBook Pro Nora" };
const OWN_AIR: AskCandidate = { peerId: "p-air", name: "MacBook Air modular" };

test("a whole word of a Mac's name finds the pair, in any case", () => {
  for (const who of ["Nora", "nora", "NORA"]) {
    assert.deepEqual(matchAskPerson(`${who} whats his vibe today`, [NORA, OWN_AIR]),
      { peerId: "p-nora", name: "MacBook Pro Nora", question: "whats his vibe today" }, who);
  }
  // The whole name and a run with the person's word still work; the longest match takes the name off the question.
  assert.deepEqual(matchAskPerson("macbook pro nora, how is it going?", [NORA]), { peerId: "p-nora", name: "MacBook Pro Nora", question: "how is it going?" });
  assert.deepEqual(matchAskPerson("Pro Nora: hi", [NORA]), { peerId: "p-nora", name: "MacBook Pro Nora", question: "hi" });
  // Only a whole word: "noras" or "nor" is not "Nora".
  assert.equal("refusal" in matchAskPerson("noras plan?", [NORA]), true);
  assert.equal("refusal" in matchAskPerson("nor plan?", [NORA]), true);
});

test("generic Mac words never name a pair on their own", () => {
  for (const t of ["macbook what's up", "MacBook Pro what's up", "pro what's up", "air hi", "mini hi"]) {
    const r = matchAskPerson(t, [NORA, OWN_AIR]);
    assert.ok("refusal" in r, t);
  }
  // Two pairs, the generic words of both: nobody (not ambiguous between them).
  assert.deepEqual(matchAskPerson("macbook hi", [NORA, OWN_AIR]), { refusal: "unknown-person", names: ["MacBook Pro Nora", "MacBook Air modular"] });
  // A name made only of generic words still matches when written whole.
  assert.deepEqual(matchAskPerson("Mac mini hi", [{ peerId: "p-mini", name: "Mac mini" }]), { peerId: "p-mini", name: "Mac mini", question: "hi" });
});

test("two pairs with the same word: ambiguous, with both names", () => {
  const a: AskCandidate = { peerId: "p-1", name: "MacBook Pro Nora" };
  const b: AskCandidate = { peerId: "p-2", name: "Nora Kowal" };
  assert.deepEqual(matchAskPerson("nora hi", [a, b]), { refusal: "ambiguous-person", names: ["MacBook Pro Nora", "Nora Kowal"] });
  // More of the name decides.
  assert.deepEqual(matchAskPerson("nora kowal hi", [a, b]), { peerId: "p-2", name: "Nora Kowal", question: "hi" });
  assert.deepEqual(matchAskPerson("pro nora hi", [a, b]), { peerId: "p-1", name: "MacBook Pro Nora", question: "hi" });
});

test("diacritics do not matter, both ways", () => {
  const lucja: AskCandidate = { peerId: "p-l", name: "Łucja Żółć" };
  assert.deepEqual(matchAskPerson("lucja co tam?", [lucja]), { peerId: "p-l", name: "Łucja Żółć", question: "co tam?" });
  assert.deepEqual(matchAskPerson("ŁUCJA co tam?", [lucja]), { peerId: "p-l", name: "Łucja Żółć", question: "co tam?" });
  assert.deepEqual(matchAskPerson("zolc co tam?", [lucja]), { peerId: "p-l", name: "Łucja Żółć", question: "co tam?" });
  assert.deepEqual(matchAskPerson("Łucja co tam?", [{ peerId: "p-x", name: "Lucja" }]), { peerId: "p-x", name: "Lucja", question: "co tam?" });
  // A decomposed "Ł"-less letter (e + combining acute) keeps the question intact after the name.
  assert.deepEqual(matchAskPerson("René hi", [{ peerId: "p-r", name: "René" }]), { peerId: "p-r", name: "René", question: "hi" });
  assert.equal(askFold("Żółć ŁĄKA"), "zolc laka");
});

test("possessive Mac names and the old cases", () => {
  assert.deepEqual(matchAskPerson("nora hi", [{ peerId: "p-k", name: "Nora's MacBook Pro" }]), { peerId: "p-k", name: "Nora's MacBook Pro", question: "hi" });
  // The whole name, the first word, the longest wins; no question = an empty question.
  assert.deepEqual(matchAskPerson("Sam Lee\nWhich port?", [{ peerId: "p-s", name: "Sam Lee" }, { peerId: "p-t", name: "Sam" }]), { peerId: "p-s", name: "Sam Lee", question: "Which port?" });
  assert.deepEqual(matchAskPerson("sam", [{ peerId: "p-s", name: "Sam Lee" }]), { peerId: "p-s", name: "Sam Lee", question: "" });
  assert.deepEqual(matchAskPerson("bob hi", []), { refusal: "unknown-person", names: [] });
});
