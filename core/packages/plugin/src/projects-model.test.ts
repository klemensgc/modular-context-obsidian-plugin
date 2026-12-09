/** Uruchomienie agenta z tablicy (WP-NOC tor C, po wycięciu panelu projektów 14.11):
 *  pierwsza wiadomość, nazwa i polecenie startu. Bez Obsidiana, bez sieci. */
import test from "node:test";
import assert from "node:assert/strict";
import { buildSpawnCommand, normalizeName, normalizeSpawnPrompt, posixQuote } from "./projects-model";

test("pierwsza wiadomość: nowe linie → spacje, trim, limit 2000 punktów kodowych, sterujące i „-” odrzucone", () => {
  assert.deepEqual(normalizeSpawnPrompt("  Fix\r\nthe\nREADME\t "), { ok: true, prompt: "Fix the README" });
  assert.deepEqual(normalizeSpawnPrompt("   "), { ok: true, prompt: null });
  assert.deepEqual(normalizeSpawnPrompt("🦉".repeat(2000)), { ok: true, prompt: "🦉".repeat(2000) });
  assert.deepEqual(normalizeSpawnPrompt("🦉".repeat(2001)), { ok: false, error: "too-long" });
  assert.deepEqual(normalizeSpawnPrompt("a\x1b[31mb"), { ok: false, error: "control" });
  assert.deepEqual(normalizeSpawnPrompt("--dangerously-skip-permissions"), { ok: false, error: "dash" });
  assert.deepEqual(normalizeName(" Quarterly "), { ok: true, name: "Quarterly" });
  assert.deepEqual(normalizeName("x".repeat(49)), { ok: false, error: "too-long" });
  assert.deepEqual(normalizeName("a\u0007"), { ok: false, error: "control" });
});

test("polecenie startu: auto tylko na życzenie, cytowanie, codex bez nazwy i id", () => {
  const sid = "8c1e2f30-1111-4222-8333-944455556666";
  assert.equal(buildSpawnCommand({ provider: "claude", sessionId: sid, prompt: "It's done", name: "A b", auto: false }),
    `claude --session-id ${sid} -n 'A b' 'It'\\''s done'`);
  assert.equal(buildSpawnCommand({ provider: "claude", sessionId: sid, prompt: null, name: null, auto: true }),
    `claude --dangerously-skip-permissions --session-id ${sid}`);
  assert.equal(buildSpawnCommand({ provider: "codex", sessionId: sid, prompt: "go", name: "n", auto: true }), "codex --full-auto 'go'");
  assert.equal(buildSpawnCommand({ provider: "claude", sessionId: "not-a-uuid; rm", prompt: null, name: null, auto: false }), "claude");
  assert.equal(posixQuote("a'b"), "'a'\\''b'");
});
