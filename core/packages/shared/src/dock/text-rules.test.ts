/** text-rules (review kroku 11): tryb `line` kanału „wpisz do terminala" odrzuca znaki sterujące
 *  C0/C1, separatory linii/akapitu i znaki kierunku tekstu; prompt Glauki (embedded) bez zmian. */
import test from "node:test";
import assert from "node:assert/strict";
import { TERMINAL_UNSAFE_CHARS, validCommanderPrompt, validTerminalLine } from "./text-rules";

test("validTerminalLine: C0/C1, DEL, U+2028/2029, bidi → false; zwykły tekst z polskimi znakami → true", () => {
  assert.equal(validTerminalLine("Odpowiedz jednym słowem: ok"), true);
  for (const bad of ["a\tb", "a\nb", "a\u0000b", "a\u007fb", "a\u0085b", "a\u009bb", "a b", "a b", "a‎b", "a‏b", "a؜b", "a‪b", "a‮b", "a⁦b", "a⁩b"]) {
    assert.equal(validTerminalLine(bad), false, JSON.stringify(bad));
    assert.equal(TERMINAL_UNSAFE_CHARS.test(bad), true, JSON.stringify(bad));
  }
  assert.equal(validTerminalLine("x".repeat(1001)), false);
  assert.equal(validTerminalLine("/exit"), false);
});

test("validCommanderPrompt (embedded, bez zmian): \\t i \\n dozwolone, C0 nie", () => {
  assert.equal(validCommanderPrompt("a\tb\nc"), true);
  assert.equal(validCommanderPrompt("a\u0007b"), false);
});
