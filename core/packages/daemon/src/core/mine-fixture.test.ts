/** Plik wzorcowy `fixtures/api-mine.json` (kontrakt core ↔ widget, runda 2) dla aplikacji: `mine` i karty
 *  (`question`, `permission`) liczone z zapisanych wierszy tymi samymi funkcjami co GET /api/agents. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { computeMine, rowPermission, rowQuestion, MINE_HIDE_AFTER_MS } from "./mine";
import type { DockRequest } from "./control-bridge";
import type { DockAgent, DockGroup } from "./dock-server";

const NOW = 1_800_000_000_000;
const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;

function row(id: string, sid: number, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: SID(sid), name: id, glyphSvg: "", group, kind: id.startsWith("p:") ? "interactive" : "background",
    detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"),
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
    lastActive: NOW - 1_000, ...over } as DockAgent;
}

const ASK: DockRequest = { id: "11111111-2222-4333-8444-555555555555", type: "question", via: "hook", tool: "AskUserQuestion",
  summary: "Which layout should the card use?", questions: [{ question: "Which layout should the card use?", header: "Layout", multiSelect: false,
    options: [{ label: "Stacked rows (Recommended)", description: "Answers under each other, number badges" }, { label: "Two columns" }, { label: "Keep today's card" }] }] };
const BASH: DockRequest = { id: "22222222-2222-4333-8444-555555555555", type: "permission", via: "hook", tool: "Bash",
  summary: "rm -rf build && npm run build -- --verbose" };
const EDIT: DockRequest = { id: "33333333-2222-4333-8444-555555555555", type: "permission", via: "hook", tool: "Edit",
  summary: "Edit: /w/card.swift · jedno wystąpienie",
  diff: { file: "/w/card.swift", preview: "-let gap = 8\n+let gap = 6\n+let rowHeight = 28", added: 2, removed: 1 } };

test("fixtures/api-mine.json = computeMine + rowQuestion + rowPermission dla zapisanych wierszy", (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const file = JSON.parse(readFileSync(join(root, "src/core/fixtures/api-mine.json"), "utf8"));
  const rows = [
    row("p:0:1", 1, "needs", { ageMs: 12 * 60_000, request: ASK }),
    row("p:0:2", 2, "needs", { ageMs: 3 * 60_000, request: BASH }),
    row("p:0:3", 3, "done", { lastActive: NOW - 60_000 }),
    row("p:0:4", 4, "working", { lastActive: NOW - 2_000 }),
    row("p:0:5", 5, "idle", { lastActive: NOW - 5 * 3_600_000 }),
    row(`c:${SID(6)}`, 6, "done", { kind: "interactive", where: "Terminal · ttys004", lastActive: NOW - 30_000 }),
    row(`c:${SID(7)}`, 7, "working", { lastActive: NOW - 40_000 }),
    row(`c:${SID(8)}`, 8, "idle", { closed: true }),
    row("p:0:9", 9, "terminal", { kind: "terminal", sessionId: null }),
    row("p:0:10", 10, "needs", { ageMs: 60_000, request: EDIT }),
  ];
  const flags: Record<string, { pinned: boolean; bell: boolean }> = { "p:0:1": { pinned: true, bell: true }, "p:0:3": { pinned: false, bell: true } };
  const mine = computeMine(rows, { now: NOW, hideAfterMs: MINE_HIDE_AFTER_MS, flags: (a) => flags[a.id] ?? { pinned: false, bell: false } });
  assert.deepEqual(file.mine, mine, "odśwież plik z wyniku testu, jeśli zmieniła się reguła");
  const agents = rows.flatMap((a) => {
    const q = rowQuestion(a.request), p = rowPermission(a.request);
    return q || p ? [{ id: a.id, ...(q ? { question: q } : {}), ...(p ? { permission: p } : {}) }] : [];
  });
  assert.deepEqual(file.agents, agents);
  assert.deepEqual(Object.keys(file.routes).sort(), ["GET /api/capabilities", "POST /api/answer", "POST /api/focus", "POST /api/focus-tab", "POST /api/permission", "POST /api/pin", "POST /api/viewer"]);
});
