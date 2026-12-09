/** WP-REMOTE fala 3: kod porównania `words` (plan §6) — wektor, lista, zależność od klucza. */
import test from "node:test";
import assert from "node:assert/strict";
import { pendingWords, WORDS } from "./words";

const X = Buffer.alloc(32, 1).toString("base64url");
const Y = Buffer.alloc(32, 2).toString("base64url");

test("lista: 256 różnych słów, małe litery a–z", () => {
  assert.equal(WORDS.length, 256);
  assert.equal(new Set(WORDS).size, 256);
  for (const w of WORDS) assert.match(w, /^[a-z]{2,8}$/);
});

test("wektor: pend_0011223344556677, x = 32×01, y = 32×02 → słowa 141 i 202, cyfry 67", () => {
  const w = pendingWords("pend_0011223344556677", { x: X, y: Y });
  assert.equal(w, `${WORDS[141]} · ${WORDS[202]} · 67`);
});

test("inny klucz albo inny pendingId → inny kod", () => {
  const a = pendingWords("pend_0011223344556677", { x: X, y: Y });
  assert.notEqual(pendingWords("pend_0011223344556677", { x: Buffer.alloc(32, 3).toString("base64url"), y: Y }), a);
  assert.notEqual(pendingWords("pend_0011223344556678", { x: X, y: Y }), a);
});
