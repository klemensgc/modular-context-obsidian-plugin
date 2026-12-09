import assert from "node:assert/strict";
import test from "node:test";
import { parseTranscriptTail } from "./claude-agents";
import { buildDockAgent } from "./dock-model";

const NOW = Date.parse("2026-10-17T12:00:00.000Z");
const timestamp = (ago = 0) => new Date(NOW - ago).toISOString();
const assistant = (content: unknown[], ago = 0, extra = {}) => ({
  type: "assistant", timestamp: timestamp(ago), message: { content }, ...extra,
});
const tool = (id: string, name = "Read", input: unknown = { file_path: "/tmp/example.ts" }) => ({ type: "tool_use", id, name, input });
const result = (id: string, ago = 0, isError = false) => ({
  type: "user", timestamp: timestamp(ago),
  message: { content: [{ type: "tool_result", tool_use_id: id, is_error: isError, content: "private output" }] },
});
const parse = (records: unknown[], truncated = false) => parseTranscriptTail(
  records.map((r) => JSON.stringify(r)).join("\n"), NOW, { now: NOW, truncated },
);

test("pulse retains each tool call at its real timestamp and does not duplicate repeated records/tools", () => {
  const first = assistant([tool("read-1"), tool("read-2")], 1000, { uuid: "record-1" });
  const records = [first, first, assistant([tool("read-1")], 500), result("read-1")];
  const info = parse(records);
  assert.deepEqual(info.activity, [NOW - 1000, NOW - 1000, NOW]);
  assert.deepEqual(parse(records).activity, info.activity, "another poll must not append sparks");
  assert.equal(info.feed?.length, 3);
});

test("pulse ignores missing, invalid, future, and out-of-window timestamps", () => {
  const info = parse([
    assistant([tool("old")], 31 * 60_000),
    assistant([tool("valid")], 30 * 60_000),
    assistant([tool("future")], -1000),
    assistant([tool("invalid")], 0, { timestamp: "invalid" }),
    assistant([tool("absent")], 0, { timestamp: undefined }),
  ]);
  assert.deepEqual(info.activity, [NOW - 30 * 60_000]);
  assert.deepEqual(info.feed, [{ at: NOW - 30 * 60_000, text: "Read example.ts" }]);
});

test("feed contains short event labels, not prompt, reply or tool output copies", () => {
  const info = parse([
    { type: "user", timestamp: timestamp(1000), message: { content: "private task text" } },
    assistant([{ type: "text", text: "private assistant reply" }], 500),
    result("failed", 0, true),
  ]);
  assert.deepEqual(info.errors, [NOW]);
  assert.deepEqual(info.feed?.map((entry) => entry.text), ["Wiadomość użytkownika", "Odpowiedź agenta", "Błąd narzędzia"]);
  assert.ok(!JSON.stringify(info.feed).includes("private"));
});

test("history is bounded and reports when the available tail is incomplete", () => {
  assert.equal(parse([assistant([tool("recent")])], true).activityTruncated, true);
  assert.equal(parse([assistant([tool("older")], 31 * 60_000), assistant([tool("recent")])], true).activityTruncated, false);
  const info = parse([assistant(Array.from({ length: 4001 }, (_, i) => tool(`tool-${i}`)))]);
  assert.equal(info.activity?.length, 4000);
  assert.equal(info.feed?.length, 20);
  assert.equal(info.activityTruncated, true);
});

test("only an unresolved AskUserQuestion survives a later tool_result", () => {
  const ask = assistant([tool("ask-1", "AskUserQuestion", { questions: [{ question: "Który wariant?" }] })], 1000);
  assert.equal(parse([ask]).question, "Który wariant?");
  assert.equal(parse([ask, result("ask-1")]).question, "");
  assert.equal(parse([ask, result("unrelated")]).question, "Który wariant?");
  assert.equal(parse([ask, {
    type: "user", timestamp: timestamp(), message: { content: "Wybieram wariant A" },
  }]).question, "");
});

test("connection flag is explicit, latest, and distinct from API limits and timeouts", () => {
  const apiError = (text: string) => assistant([{ type: "text", text }], 1000, { isApiErrorMessage: true });
  assert.equal(parse([apiError("API Error: Connection error (ENOTFOUND)")]).networkError, true);
  for (const text of ["API Error: request timed out", "API Error: 429 rate limit", "API Error: 529 overloaded"]) {
    assert.equal(parse([apiError(text)]).networkError, false, text);
  }
  assert.equal(parse([apiError("API Error: ECONNRESET"), result("successful")]).networkError, false);
  assert.equal(parse([apiError("API Error: ECONNRESET"), assistant([{ type: "text", text: "Recovered" }])]).networkError, false);
  assert.equal(parse([assistant([{ type: "text", text: "The documentation says connection error" }])]).networkError, false);
  assert.deepEqual(parse([apiError("API Error: ENOTFOUND")]).errors, [NOW - 1000]);
});

test("parser tolerates truncated JSON, non-object records and null content blocks", () => {
  const tail = 'broken partial line\nnull\n42\n' + JSON.stringify(assistant([null, tool("valid")])) + '\n{"unfinished":';
  assert.deepEqual(parseTranscriptTail(tail, NOW, { now: NOW }).activity, [NOW]);
});

test("the model exposes session identity and expires cached activity without polling sparks", () => {
  const info = parse([assistant([tool("real")], 60_000)]);
  const facts = { id: "c:example", sid: "example", tr: info, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "terminal" };
  const current = buildDockAgent(NOW, facts);
  assert.equal(current.sessionId, "example");
  assert.deepEqual(current.activity, [NOW - 60_000]);
  const later = buildDockAgent(NOW + 30 * 60_000, facts);
  assert.deepEqual(later.activity, []);
  assert.deepEqual(later.feed, []);
  assert.deepEqual(buildDockAgent(NOW, { ...facts, tr: null, sid: null }).activity, []);
});
