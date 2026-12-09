/** Projekt prywatny: sędzia woła model z samym stanem wiersza — rozmowa, ekran i poprzednia karta nie trafiają do
 *  wejścia modelu (jak karta na żądanie, która dla projektu prywatnego odmawia). Silnik podstawiony atrapą. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AgentJudge } from "./judge";

const user = (text: string) => JSON.stringify({ type: "user", uuid: "u1", timestamp: "2030-01-15T10:00:00.000Z", message: { role: "user", content: text } }) + "\n";
const agent = (text: string) => JSON.stringify({ type: "assistant", uuid: "a1", timestamp: "2030-01-15T10:01:00.000Z",
  message: { role: "assistant", model: "claude-sonnet-5-5", content: [{ type: "text", text }] } }) + "\n";

async function judged(isPrivate: boolean): Promise<string> {
  const dir = mkdtempSync(join(tmpdir(), "mo-judge-private-"));
  const file = join(dir, "s.jsonl");
  writeFileSync(file, user("PRIVATE-PLAN-MARKER: draft the contract for client X") + agent("Working on PRIVATE-PLAN-MARKER now."));
  const inputs: string[] = [];
  const engine = { stop: () => {}, run: async (o: { input: string }) => { inputs.push(o.input); return { kind: "working", topic: "t", now: "n", wants: "", nudge: "", goal: "", done: "", files: [] }; } };
  const judge = new AgentJudge(null, join(dir, "cache.json"), 60, 2, {
    dir, isPrivate: () => isPrivate, transcriptFile: () => file, token: () => "tok",
    codexBin: () => "/nonexistent/codex", codexEngine: engine as never,
  });
  try {
    judge.want({ sid: "0b5e7a1c-0000-4000-8000-00000000c0de", sig: "1", cwd: "/work/notes", facts: "STATE-MARKER waiting",
      screen: () => "SCREEN-MARKER-42", priority: 0 });
    const end = Date.now() + 10_000;
    while (!inputs.length && Date.now() < end) await new Promise((r) => setTimeout(r, 10));
    assert.equal(inputs.length, 1, "the judge called the model once");
    return inputs[0];
  } finally { judge.stop(); }
}

test("private project: the model input has the row state only, no conversation and no screen", async () => {
  const p = await judged(true);
  assert.ok(!p.includes("PRIVATE-PLAN-MARKER"), "conversation reached the model");
  assert.ok(!p.includes("SCREEN-MARKER-42"), "screen reached the model");
  assert.ok(p.includes("STATE-MARKER"), "the verdict is made from the row state");
});

test("regular project: the model still gets the conversation and the screen", async () => {
  const p = await judged(false);
  assert.ok(p.includes("PRIVATE-PLAN-MARKER"));
  assert.ok(p.includes("SCREEN-MARKER-42"));
});
