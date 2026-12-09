import test from "node:test";
import assert from "node:assert/strict";
import { hasSingleLineClaudeInput, isLiveProcessDescendant, sendAtVerifiedPrompt } from "./terminal-input";

const buffer = (lines: string[], cursorY = 1) => ({
  baseY: 0, cursorY, getLine: (i: number) => lines[i] === undefined ? undefined : { translateToString: () => lines[i], isWrapped: false },
});

test("only the complete one-line Claude editor between two separators is accepted", () => {
  assert.equal(hasSingleLineClaudeInput(buffer(["──────", "❯ ", "──────"])), true);
  assert.equal(hasSingleLineClaudeInput(buffer(["──────", "❯ kontynuuj", "──────"]), "kontynuuj"), true);
  for (const lines of [
    ["──────", "❯", "  existing multiline draft", "──────"],
    ["shell context", "❯", ""],
    ["──────", "❯ existing draft", "──────"],
    ["──────", "❯"],
    ["──────", "❯", "── footer ──"],
  ]) assert.equal(hasSingleLineClaudeInput(buffer(lines)), false, JSON.stringify(lines));
});

test("a cursor inside a multiline or wrapped editor is rejected", () => {
  assert.equal(hasSingleLineClaudeInput(buffer(["──────", "❯ first line", "❯", "──────"], 2)), false);
  const wrapped = buffer(["──────", "❯", "──────"]);
  const original = wrapped.getLine;
  wrapped.getLine = (i: number) => { const line = original(i); return line ? { ...line, isWrapped: i === 1 } : undefined; };
  assert.equal(hasSingleLineClaudeInput(wrapped), false);
});

test("live ancestry rejects dead, reused, unrelated and cyclic process records", () => {
  const parents: Record<number, number> = { 50: 40, 40: 30, 30: 1 };
  assert.equal(isLiveProcessDescendant(50, 30, (pid) => parents[pid]), true);
  assert.equal(isLiveProcessDescendant(50, 99, (pid) => parents[pid]), false);
  assert.equal(isLiveProcessDescendant(50, 30, () => { throw new Error("gone"); }), false);
  assert.equal(isLiveProcessDescendant(50, 30, () => 50), false);
  assert.equal(isLiveProcessDescendant(30, 30, () => 30), false);
});

test("the verified send checks again after echo and only then submits Enter", async () => {
  const writes: string[] = [], checks: string[] = [];
  const ok = await sendAtVerifiedPrompt({ text: "kontynuuj", ready: (expected) => { checks.push(expected); return true; }, write: async (text) => { writes.push(text); }, wait: async () => true });
  assert.equal(ok, true);
  assert.deepEqual(checks, ["", "kontynuuj"]);
  assert.deepEqual(writes, ["kontynuuj", "\r"]);
});

test("changed revision, generation, transcript or prompt prevents Enter", async () => {
  for (const changed of ["revision", "generation", "transcript", "prompt", "pid", "status"]) {
    const writes: string[] = [];
    let unchanged = true;
    const ok = await sendAtVerifiedPrompt({ text: "kontynuuj", ready: () => unchanged, write: async (text) => { writes.push(text); }, wait: async () => { unchanged = false; return true; } });
    assert.equal(ok, false, changed);
    assert.deepEqual(writes, ["kontynuuj"]);
  }
});

test("stop cancellation and failed writes do not leave an Enter queued", async () => {
  const writes: string[] = [];
  assert.equal(await sendAtVerifiedPrompt({ text: "kontynuuj", ready: () => true, write: async (text) => { writes.push(text); }, wait: async () => false }), false);
  assert.deepEqual(writes, ["kontynuuj"]);
  assert.equal(await sendAtVerifiedPrompt({ text: "kontynuuj", ready: () => true, write: async () => { throw new Error("closed"); }, wait: async () => true }), false);
  assert.equal(await sendAtVerifiedPrompt({ text: "kontynuuj\r", ready: () => true, write: async () => { assert.fail("must not write"); }, wait: async () => true }), false);
});
