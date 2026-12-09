import test from "node:test";
import assert from "node:assert/strict";
import { hasCommanderInput, sendCommanderAtVerifiedPrompt } from "./commander-input";

const buffer = (lines: string[], cursorY: number) => ({ baseY: 0, cursorY,
  getLine: (i: number) => lines[i] === undefined ? undefined : { translateToString: () => lines[i] },
});
test("commander requires an empty editor before writing and exact visible content afterwards", () => {
  assert.equal(hasCommanderInput(buffer(["────", "❯", "────"], 1), ""), true);
  assert.equal(hasCommanderInput(buffer(["────", "❯", "existing draft", "────"], 1), ""), false);
  assert.equal(hasCommanderInput(buffer(["────", "❯ Sprawdź aktu", "  alne testy", "────"], 2), "Sprawdź aktualne testy"), true);
  assert.equal(hasCommanderInput(buffer(["────", "❯ Sprawdź testy", "  i usuń pliki", "────"], 2), "Sprawdź testy"), false);
  assert.equal(hasCommanderInput(buffer(["────", "❯ [Pasted text #1]", "────"], 1), "Sprawdź testy"), false);
});
test("commander uses bracketed paste and sends Enter only after an unchanged verified echo", async () => {
  const text = "Sprawdź testy.\nPotem opisz wynik.";
  const writes: string[] = [];
  assert.equal(await sendCommanderAtVerifiedPrompt({ text, ready: () => true, write: async (value) => { writes.push(value); }, wait: async () => true }), true);
  assert.deepEqual(writes, [`\x1b[200~${text}\x1b[201~`, "\r"]);
  writes.length = 0;
  assert.equal(await sendCommanderAtVerifiedPrompt({ text, ready: (expected) => expected === "", write: async (value) => { writes.push(value); }, wait: async () => true }), false);
  assert.equal(writes.length, 1);
  assert.ok(!writes.includes("\r"));
});
