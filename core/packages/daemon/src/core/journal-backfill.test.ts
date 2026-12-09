/** WP-GLAUKA-ROZMOWA §2.3–§2.4: wyniki tury z ogona transkryptu, commity z atrapy gita, filtr człowieka, backfill luk
 *  (Claude i Codex), scalanie bez duplikatów, `partial` po limicie czasu. Dane demo. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { backfillGaps, mergeEntries, type BackfillSources } from "./journal-backfill";
import { codexLastPrompt, gitCommitsSince, isHumanPromptRecord, readTail, turnResults, userPromptText } from "./journal-results";
import { normalizeEntry, type JournalEntry } from "./journal";

const at = (iso: string) => Date.parse(iso);
const L = (rows: object[]) => rows.map((r) => JSON.stringify(r)).join("\n") + "\n";

test("turnResults: pliki Write/Edit (względne do cwd), pr-link, frame-link; bez wyjścia narzędzi", () => {
  const tail = L([
    { type: "assistant", timestamp: "2030-01-15T10:00:00Z", message: { content: [{ type: "tool_use", name: "Edit", input: { file_path: "/demo/billing/src/totals.ts", old_string: "SECRET-OLD", new_string: "SECRET-NEW" } }] } },
    { type: "user", timestamp: "2030-01-15T10:00:01Z", message: { content: [{ type: "tool_result", content: "TOOL-OUTPUT" }] } },
    { type: "assistant", timestamp: "2030-01-15T10:01:00Z", message: { content: [{ type: "tool_use", name: "Write", input: { file_path: "/demo/billing/src/totals.test.ts", content: "FILE-BODY" } }] } },
    { type: "assistant", timestamp: "2030-01-15T10:01:30Z", message: { content: [{ type: "tool_use", name: "Bash", input: { command: "npm test" } }] } },
    { type: "pr-link", timestamp: "2030-01-15T10:02:00Z", prNumber: 7, prUrl: "https://example.invalid/demo/pull/7", prRepository: "demo/invoices" },
    { type: "frame-link", timestamp: "2030-01-15T10:03:00Z", frameUrl: "https://example.invalid/artifact/1", title: "Wave 12 pitch" },
    { type: "assistant", timestamp: "2030-01-15T08:00:00Z", message: { content: [{ type: "tool_use", name: "Write", input: { file_path: "/demo/billing/old.ts" } }] } },
  ]);
  const r = turnResults(tail, at("2030-01-15T09:59:00Z"), "/demo/billing");
  assert.deepEqual(r.files, ["src/totals.ts", "src/totals.test.ts"]);
  assert.deepEqual(r.links, [{ kind: "pr", title: "#7", url: "https://example.invalid/demo/pull/7" }, { kind: "artifact", title: "Wave 12 pitch", url: "https://example.invalid/artifact/1" }]);
  assert.ok(!JSON.stringify(r).includes("SECRET") && !JSON.stringify(r).includes("TOOL-OUTPUT") && !JSON.stringify(r).includes("FILE-BODY"));
});

test("isHumanPromptRecord: human+typed/queued albo brak pól = tak; sdk, task-notification, auto-continuation, isMeta, compact = nie", () => {
  const rec = (o: object) => ({ type: "user", message: { content: "x" }, ...o });
  assert.equal(isHumanPromptRecord(rec({ origin: { kind: "human" }, promptSource: "typed" })), true);
  assert.equal(isHumanPromptRecord(rec({ origin: { kind: "human" }, promptSource: "queued" })), true);
  assert.equal(isHumanPromptRecord(rec({})), true, "starsze Claude Code bez pól");
  assert.equal(isHumanPromptRecord(rec({ origin: { kind: "human" }, promptSource: "sdk" })), false);
  assert.equal(isHumanPromptRecord(rec({ origin: { kind: "task-notification" }, promptSource: "system" })), false);
  assert.equal(isHumanPromptRecord(rec({ origin: { kind: "auto-continuation" }, promptSource: "system", isMeta: true })), false);
  assert.equal(isHumanPromptRecord(rec({ isCompactSummary: true })), false);
  assert.equal(userPromptText({ type: "user", message: { content: [{ type: "tool_result", content: "x" }] } }), null);
});

test("gitCommitsSince: format %h\\t%s z atrapy, limit 2 s, błąd = []", async () => {
  let args: string[] = [];
  const commits = await gitCommitsSince("/demo/billing", at("2030-01-15T10:05:00Z"), async (a, o) => { args = a; assert.equal(o.timeoutMs, 2000); return "a1b2c3d\tFix: VAT rounding\nzzz\tbad\n"; });
  assert.deepEqual(commits, [{ hash: "a1b2c3d", subject: "Fix: VAT rounding" }]);
  assert.ok(args.includes("-C") && args.includes("--no-optional-locks") && args.includes("-n") && args.some((x) => x.startsWith("--since=@")));
  assert.deepEqual(await gitCommitsSince("/demo", 0, async () => { throw new Error("not a repo"); }), []);
});

test("readTail: ostatnie bajty od pełnej linii; brak pliku = null", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mo-tail-"));
  const f = join(dir, "t.jsonl");
  writeFileSync(f, L([{ a: 1 }, { b: "x".repeat(50) }, { c: 3 }]));
  const t = await readTail(f, 20);
  assert.equal(t, '{"c":3}\n');
  assert.equal(await readTail(join(dir, "nope"), 10), null);
});

test("codexLastPrompt: ostatni role:user od since, bez bloków <…>", () => {
  const tail = L([
    { type: "response_item", timestamp: "2030-01-15T10:00:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "First." }] } },
    { type: "response_item", timestamp: "2030-01-15T10:05:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "Second." }] } },
    { type: "response_item", timestamp: "2030-01-15T10:06:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "<turn_aborted/>" }] } },
  ]);
  assert.deepEqual(codexLastPrompt(tail, at("2030-01-15T10:01:00Z")), { text: "Second.", at: at("2030-01-15T10:05:00Z") });
  assert.equal(codexLastPrompt(tail, at("2030-01-15T11:00:00Z")), null);
});

function sources(files: Record<string, string>, over: Partial<BackfillSources> = {}): BackfillSources {
  return {
    sessions: () => [
      { sid: "s-deck", agent: "claude", cwd: "/demo/pitch", title: "Deck", startedAt: at("2030-01-15T09:00:00Z"), lastEventAt: at("2030-01-15T09:40:00Z"), transcriptPath: "deck" },
      { sid: "s-forms", agent: "codex", cwd: "/demo/web", title: "Forms", startedAt: at("2030-01-15T09:30:00Z"), lastEventAt: at("2030-01-15T09:50:00Z"), transcriptPath: "forms" },
      { sid: "s-judge", agent: "claude", cwd: "/judge", title: null, startedAt: at("2030-01-15T09:00:00Z"), lastEventAt: at("2030-01-15T09:30:00Z"), transcriptPath: null },
      { sid: "s-old", agent: "claude", cwd: "/demo/x", title: "Old", startedAt: at("2030-01-14T09:00:00Z"), lastEventAt: at("2030-01-14T09:30:00Z"), transcriptPath: null },
    ],
    label: (s) => (s.cwd === "/judge" ? null : { name: s.title ?? "agent", project: null }),
    judge: () => ({}),
    workflowEnds: () => [{ sessionId: "s-deck", name: "Wave 12 checks", outcome: "completed", startedAt: at("2030-01-15T09:45:00Z"), endedAt: at("2030-01-15T09:55:00Z"),
      phases: { done: 4, total: 4 }, agents: { done: 6, total: 6 } }],
    readTail: async (p) => files[p] ?? null,
    ...over,
  };
}

test("backfill: prompty człowieka, tury, linki (Claude), prompt i task_complete (Codex), workflow; sesje neutralne i spoza luki pominięte", async () => {
  const files = {
    deck: L([
      { type: "user", timestamp: "2030-01-15T09:12:00Z", origin: { kind: "human" }, promptSource: "typed", message: { content: "Build a 3-slide pitch for Wave 12." } },
      { type: "user", timestamp: "2030-01-15T09:20:00Z", origin: { kind: "task-notification" }, promptSource: "system", message: { content: "Task done." } },
      { type: "frame-link", timestamp: "2030-01-15T09:39:00Z", frameUrl: "https://example.invalid/a", title: "Wave 12 pitch" },
      { type: "system", subtype: "turn_duration", timestamp: "2030-01-15T09:40:00Z", durationMs: 1_680_000 },
      { type: "user", timestamp: "2030-01-15T11:00:00Z", origin: { kind: "human" }, promptSource: "typed", message: { content: "Outside the gap." } },
    ]),
    forms: L([
      { type: "response_item", timestamp: "2030-01-15T09:31:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "Validate the email field." }] } },
      { type: "event_msg", timestamp: "2030-01-15T09:49:00Z", payload: { type: "task_complete", last_agent_message: "Email validation added.", duration_ms: 1_080_000 } },
    ]),
  };
  const gaps = [{ from: at("2030-01-15T04:00:00Z"), to: at("2030-01-15T10:30:00Z") }];
  const r = await backfillGaps(gaps, sources(files), Date.now() + 10_000);
  assert.equal(r.partial, false);
  const brief = r.entries.map((e) => `${e.agent}:${e.kind}:${e.text}`);
  assert.deepEqual(brief.sort(), [
    "Deck:prompt:Build a 3-slide pitch for Wave 12.",
    "Deck:turn:",
    "Forms:prompt:Validate the email field.",
    "Forms:turn:Email validation added.",
    "Workflow:workflow:\"Wave 12 checks\" completed, phases 4/4, agents 6/6",
  ].sort());
  assert.ok(r.entries.every((e) => e.src === "backfill"));
  assert.deepEqual(r.entries.find((e) => e.agent === "Deck" && e.kind === "turn")!.links, [{ kind: "artifact", title: "Wave 12 pitch", url: "https://example.invalid/a" }]);
});

test("backfill: limit czasu → partial z tym, co zdążył przeczytać", async () => {
  let t = 0;
  const r = await backfillGaps([{ from: at("2030-01-15T04:00:00Z"), to: at("2030-01-15T10:30:00Z") }],
    sources({}, { now: () => (t += 1_000) }), 1_500);
  assert.equal(r.partial, true);
});

test("mergeEntries: duplikat = ten sam sid, kind, at ± 5 s (wygrywa plik); wynik po at", () => {
  const mk = (iso: string, src: "live" | "backfill", text: string): JournalEntry =>
    normalizeEntry({ at: at(iso), kind: "prompt", sid: "s-deck", agent: "Deck", project: null, text }, src)!;
  const file = [mk("2030-01-15T09:12:03Z", "live", "file")];
  const extra = [mk("2030-01-15T09:12:00Z", "backfill", "dup"), mk("2030-01-15T08:00:00Z", "backfill", "older")];
  const m = mergeEntries(file, extra);
  assert.deepEqual(m.map((e) => e.text), ["older", "file"]);
});

test("isHumanPromptRecord (rewizja 17.11): wyjście komend i wstrzyknięte bloki bez origin = nie człowiek", () => {
  const u = (content: string) => ({ type: "user", timestamp: "2030-01-15T10:00:00+01:00", message: { content } });
  for (const t of ["<bash-input>ls</bash-input>", "<bash-stdout>DB_PASSWORD=Kot123!xyz</bash-stdout>", "<local-command-stdout>ok</local-command-stdout>",
    "<command-name>/clear</command-name>", "[Request interrupted by user]", "Caveat: The messages below were generated by the user while running local commands."]) {
    assert.equal(isHumanPromptRecord(u(t)), false, t);
  }
  assert.equal(isHumanPromptRecord(u("Fix VAT rounding in invoice totals.")), true);
  assert.equal(isHumanPromptRecord({ type: "user", message: { content: [{ type: "text", text: "<bash-stdout>x</bash-stdout>" }] } }), false, "bloki text");
});
