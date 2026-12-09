/** Telefon, krok 1 (kontrakt §1.1, §2, §4, §9): nowe pola widoku (`strip`, `history.count` w `rev`), maskowanie każdego
 *  pola tekstowego, `permission.masked`, historia (kolejność, kursor, filtr). Dane zmyślone. */
import test from "node:test";
import assert from "node:assert/strict";
import type { DockAgent } from "../core/dock-server";
import { historyPage, historyRows } from "./history";
import { buildAgentDetail, buildSlimState } from "./slim";

const KEY = "s" + "k-ant-api03-FAKEfakeFAKE0000abcdefghijklmnopqrstuvwxyz0123";
const GH = "gh" + "p_FAKEfake0000abcdefghijklmnopqrstuvwx";

function row(id: string, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: id.slice(2), name: "Docs", glyphSvg: "", group: "working", kind: "interactive", detail: { kind: "doing", text: "Working" },
    meta: "", certainty: null, ageMs: 1000, elapsedMs: 5000, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: 1_000, ...over } as DockAgent;
}
const A = "c:aaaaaaaa-1111-4222-8333-444444444444";
const B = "c:bbbbbbbb-1111-4222-8333-444444444444";
const C = "c:cccccccc-1111-4222-8333-444444444444";
const inp = (agents: DockAgent[], mine?: unknown, historyCount?: number) => ({
  body: { now: 10_000, agents, ...(mine ? { mine } : {}) }, mac: { id: "mac_1", name: "Studio Mac" }, queue: [], deviceId: "d1",
  inputStatus: () => null, historyCount,
});

test("slim K1: strip z mine.visible / mine.others; brak mine = null; history.count wchodzi do rev", () => {
  const rows = [row(A), row(B), row(C)];
  const s = buildSlimState(inp(rows, { visible: [A], others: [B] }, 3));
  const by = new Map(s.agents.map((a) => [a.id, a.strip]));
  assert.deepEqual([by.get(A), by.get(B), by.get(C)], ["main", "recent", null]);
  assert.deepEqual(s.history, { count: 3 });
  const s0 = buildSlimState(inp(rows, undefined, 3));
  assert.ok(s0.agents.every((a) => a.strip === null));
  const s4 = buildSlimState(inp(rows, { visible: [A], others: [B] }, 4));
  assert.notEqual(s.rev, s4.rev);
  assert.equal(buildSlimState(inp(rows, { visible: "x" })).agents.every((a) => a.strip === null), true);
});

test("slim K1: maskowanie name, line, where, project, mac.name, queue.preview, feed i pytania", () => {
  const r = row(A, { name: `Run ${KEY}`, where: `Host ${GH}`, project: { id: "p", label: `Proj ${KEY}` } as never, detail: { kind: "doing", text: `use ${GH}` },
    feed: [{ at: 1, text: `token ${KEY}` }] as never,
    request: { id: "req-00000001", type: "question", tool: "AskUserQuestion", summary: "", questions: [{ question: `Paste ${KEY}?`, header: GH, multiSelect: false,
      options: [{ label: `A ${GH}`, description: `desc ${KEY}` }] }] } as never, group: "needs" });
  const s = buildSlimState({ ...inp([r]), mac: { id: "m", name: `Mac ${GH}` },
    queue: [{ id: "q_000000000001", agentId: A, preview: `send ${KEY}`, chars: 10, createdAt: 1, state: "queued", reason: null, deviceId: "d1" }] });
  const d = buildAgentDetail(r, 10_000, null, s.queue);
  const all = JSON.stringify([s, d]);
  assert.ok(!all.includes(KEY) && !all.includes(GH), all.slice(0, 300));
  assert.ok(all.includes("[redacted:anthropic-key]") && all.includes("[redacted:github-token]"));
});

test("slim K1: permission — polecenie tylko regułami silnymi, trafienie = masked; skrót commita widoczny", () => {
  const sha = "0123456789abcdef0123456789abcdef01234567";
  const mk = (command: string) => row(A, { group: "needs",
    request: { id: "req-00000002", type: "permission", tool: "Bash", summary: command, input: { command }, permission: { command } } as never });
  const clean = buildAgentDetail(mk(`git checkout ${sha}`), 10_000, null, []);
  assert.ok(clean.permission); {
    assert.equal(clean.permission!.masked, undefined);
    assert.ok(clean.permission!.command.includes(sha));
  }
  const dirty = buildAgentDetail(mk(`curl -H "x: ${KEY}" && git checkout ${sha}`), 10_000, null, []);
  assert.ok(dirty.permission); {
    assert.equal(dirty.permission!.masked, true);
    assert.ok(!dirty.permission!.command.includes(KEY) && dirty.permission!.command.includes(sha));
  }
  assert.ok(!JSON.stringify(dirty).includes(KEY));
});

test("history: tylko interactive, claude, zakończone, nie archived; kolejność endedAt malejąco, remis po id; kursor przeżywa zniknięcie wiersza", () => {
  const c = (sid: string, closedAt: number, over: Partial<DockAgent> = {}) => row(`c:${sid}`, { closed: true, closedAt, group: "idle", resumable: true, ...over } as Partial<DockAgent>);
  const rows = [c("aaaaaaaa-0000-4000-8000-000000000001", 100), c("aaaaaaaa-0000-4000-8000-000000000002", 300), c("aaaaaaaa-0000-4000-8000-000000000003", 300),
    c("aaaaaaaa-0000-4000-8000-000000000004", 200, { kind: "background" }), c("aaaaaaaa-0000-4000-8000-000000000005", 250, { archived: true } as never),
    c("aaaaaaaa-0000-4000-8000-000000000006", 250, { provider: "codex" }), row("c:aaaaaaaa-0000-4000-8000-000000000007"),
    c("aaaaaaaa-0000-4000-8000-000000000008", 150, { report: { topic: "t", now: `Shipped ${KEY}`, question: "" }, name: `N ${GH}` } as never)];
  assert.equal(historyRows(rows).length, 4);
  const p = historyPage(rows, { limit: 2 });
  assert.deepEqual(p.sessions.map((s) => s.id.slice(-1)), ["2", "3"]);
  assert.equal(p.total, 4);
  const p2 = historyPage(rows, { limit: 2, before: p.next });
  assert.deepEqual(p2.sessions.map((s) => s.id.slice(-1)), ["8", "1"]);
  assert.equal(p2.next, null);
  assert.ok(!JSON.stringify(p2).includes(KEY) && !JSON.stringify(p2).includes(GH));
  // Wiersz kursora zniknął: dalej od starszych niż jego czas.
  const gone = historyPage(rows.filter((r) => !r.id.endsWith("3")), { limit: 5, before: p.next });
  assert.deepEqual(gone.sessions.map((s) => s.id.slice(-1)), ["8", "1"]);
  assert.throws(() => historyPage(rows, { limit: 0 }));
  assert.throws(() => historyPage(rows, { before: "h1.1.zz" }));
});
