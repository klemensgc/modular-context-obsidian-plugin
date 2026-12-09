/** WP-REMOTE (plan §8.3, B9): widok odchudzony telefonu na migawce 502 wierszy (14 żywych, 8 w tle) z generatora
 *  `testing/make-agents-fixture.mjs` — rozmiar, wybór wierszy, kolejność, `rev`, czyszczenie `line`, szczegół agenta. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { DockAgent } from "../core/dock-server";
import type { InputStatus } from "../input-service";
import { buildAgentDetail, buildSlimState, cleanLine, revOf, type SlimState } from "./slim";

const ROOT = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const FIXTURE = JSON.parse(readFileSync(join(ROOT, "src/remote/testing/agents-502.json"), "utf8")) as { now: number; agents: DockAgent[] };
const MAC = { id: "mac_00112233445566ff", name: "Studio Mac" };

const status = (over: Partial<InputStatus> = {}): InputStatus => ({ ok: true, id: "x", sid: null, agent: "claude", phase: null, phaseSrc: null,
  ready: false, reason: "not-idle", target: "obsidian", rev: null, screen: "verified", ...over });

function build(body = FIXTURE, get: (id: string) => InputStatus | null = () => status()): SlimState {
  return buildSlimState({ body, mac: MAC, queue: [], deviceId: "dev_0011223344556677", inputStatus: get });
}

test("migawka 502 wierszy: ≤ 16 KB, tylko żywi, agent w tle z pytaniem widoczny, reszta w tle w counts.hidden", () => {
  assert.equal(FIXTURE.agents.length, 502);
  assert.equal(FIXTURE.agents.filter((a) => !a.closed).length, 14);
  const s = build();
  const size = Buffer.byteLength(JSON.stringify(s));
  assert.ok(size <= 16 * 1024, `widok ${size} B`);
  // 14 żywych: 6 interaktywnych + 1 w tle z pytaniem widoczne; 7 w tle ukrytych.
  assert.equal(s.agents.length, 7);
  assert.equal(s.counts.hidden, 7);
  assert.ok(s.agents.every((a) => FIXTURE.agents.find((r) => r.id === a.id)!.closed !== true));
  const bg = s.agents.find((a) => a.name === "Survey")!;
  assert.equal(bg.group, "needs");
  assert.equal(bg.ask, "question");
  assert.deepEqual(s.counts, { needs: 3, working: 2, done: 1, idle: 1, hidden: 7 });
  console.log(`[slim] 502 wierszy (${Buffer.byteLength(JSON.stringify(FIXTURE))} B) → widok ${size} B, ${s.agents.length} agentów`);
});

test("14 żywych bez zamkniętych: ≤ 6 KB", () => {
  const live = { now: FIXTURE.now, agents: FIXTURE.agents.filter((a) => !a.closed) };
  const size = Buffer.byteLength(JSON.stringify(build(live)));
  assert.ok(size <= 6 * 1024, `widok ${size} B`);
});

test("kolejność: needs (najdłużej czeka) → working (najświeższy) → done → idle", () => {
  const s = build();
  assert.deepEqual(s.agents.map((a) => a.group), ["needs", "needs", "needs", "working", "working", "done", "idle"]);
  assert.deepEqual(s.agents.slice(0, 3).map((a) => a.name), ["Docs", "Survey", "Landing"], "najdłużej czekający pierwszy");
  assert.deepEqual(s.agents.slice(3, 5).map((a) => a.name), ["Deck", "Atlas"], "najświeższy pracujący pierwszy");
  const docs = s.agents[0];
  assert.equal(docs.ask, "question");
  assert.equal(docs.prompt, "no");
  assert.equal(docs.requestId, FIXTURE.agents[0].request!.id);
  assert.equal(s.agents[2].ask, "permission");
  assert.equal(s.agents[2].line, "Rebuild the site");
  const deck = s.agents[3];
  assert.deepEqual(deck.progress, { done: 2, total: 4 });
  assert.equal(deck.canInterrupt, true);
  assert.equal(deck.elapsedMs, 300_000);
  assert.equal(s.agents.find((a) => a.name === "Notes")!.provider, "codex");
});

test("rev: stabilny przy zmianie samego now i elapsedMs; zmienia się przy zmianie stanu", () => {
  const a = build();
  const later = { now: FIXTURE.now + 400, agents: FIXTURE.agents.map((r) => (r.group === "working" && typeof r.elapsedMs === "number" ? { ...r, elapsedMs: r.elapsedMs + 400 } : r)) };
  const b = build(later);
  assert.match(a.rev, /^[0-9a-f]{12}$/);
  assert.equal(b.rev, a.rev);
  assert.notEqual(b.now, a.now);
  const changed = { now: FIXTURE.now, agents: FIXTURE.agents.map((r) => (r.name === "Harbor" ? { ...r, group: "idle" as const } : r)) };
  assert.notEqual(build(changed).rev, a.rev);
  const { rev: _r, ...rest } = a;
  assert.equal(revOf(rest as never), a.rev);
});

test("line: bez znaków sterujących i bez ścieżek katalogów, ≤ 200 znaków", () => {
  const s = build();
  for (const a of s.agents) {
    // eslint-disable-next-line no-control-regex
    assert.equal(/[\u0000-\u001f\u007f]/.test(a.line), false, a.line);
    assert.equal(/\/Users\/|\/private\/|~\//.test(a.line), false, a.line);
    assert.ok([...a.line].length <= 200);
  }
  assert.equal(s.agents.find((a) => a.name === "Deck")!.line, "Exporting slides from final.pdf now");
  assert.equal(cleanLine("see ~/work/notes/today.md and /opt/tools/bin/run\nnext"), "see today.md and run next");
  assert.equal([...cleanLine("x".repeat(500))].length, 200);
  assert.equal(JSON.stringify(s).includes("/Users/nobody"), false, "żadnej ścieżki w całym widoku");
});

test("prompt/promptReason z bramek InputService: gotowy → now; przejściowy → queue; trwały → no", () => {
  const s = build(FIXTURE, (id) => (id === "p:2:1" ? status({ ready: true, reason: null }) : id === "p:2:2" ? status({ reason: "unsupported" }) : status({ reason: "draft" })));
  const by = (n: string) => s.agents.find((a) => a.name === n)!;
  assert.deepEqual([by("Harbor").prompt, by("Harbor").promptReason], ["now", null]);
  assert.deepEqual([by("Notes").prompt, by("Notes").promptReason], ["no", "unsupported"]);
  assert.deepEqual([by("Deck").prompt, by("Deck").promptReason], ["queue", "draft"]);
});

test("agent.get: feed ≤ 12 × ≤ 400, question.parts ze wszystkich pytań, input Terminal.app 200 bez wielu linii", () => {
  const row = { ...FIXTURE.agents[0], feed: Array.from({ length: 20 }, (_, i) => ({ at: i, text: "y".repeat(900) })) } as DockAgent;
  row.request = { ...row.request!, questions: [row.request!.questions![0], { question: "Ship it?", options: [{ label: "Yes" }, { label: "No" }], multiSelect: true }] };
  const d = buildAgentDetail(row, FIXTURE.now, status({ target: "terminal-app", reason: "pending" }), []);
  assert.equal(d.feed.length, 12);
  assert.ok(d.feed.every((f) => [...f.text].length <= 400));
  assert.equal(d.question!.parts.length, 2);
  assert.equal(d.question!.parts[1].multi, true);
  assert.equal(d.question!.requestId, row.request.id);
  assert.deepEqual(d.input, { ready: false, reason: "pending", maxChars: 200, multiline: false });
  const perm = buildAgentDetail(FIXTURE.agents[1], FIXTURE.now, status(), []);
  assert.equal(perm.permission!.command, "npm run build -- --verbose");
  assert.equal(perm.permission!.tool, "Bash");
  assert.equal(perm.question, null);
});

test("line (szlif 15): pracujący bez tasks.current nie pokazuje raportu końca poprzedniej tury ani opisu „done” → „Working…”", () => {
  const base = FIXTURE.agents.find((a) => a.name === "Deck")!;
  const mk = (patch: Partial<DockAgent>): DockAgent => ({ ...base, ...patch } as DockAgent);
  const body = (a: DockAgent) => ({ ...FIXTURE, agents: [a] });
  const lineFor = (a: DockAgent) => build(body(a)).agents.find((x) => x.name === "Deck")?.line;
  const stale = { kind: "done", text: "Finished: 12 slides exported" } as DockAgent["detail"];
  const report = { topic: "Deck", now: "Finished: 12 slides exported", question: "" };
  assert.equal(lineFor(mk({ group: "working", tasks: undefined, detail: stale, report })), "Working…");
  assert.equal(lineFor(mk({ group: "working", tasks: undefined, detail: { kind: "doing", text: "" } as DockAgent["detail"], report })), "Working…");
  assert.equal(lineFor(mk({ group: "working", tasks: undefined, detail: { kind: "doing", text: "Exporting slides" } as DockAgent["detail"], report })), "Exporting slides");
  assert.equal(lineFor(mk({ group: "done", tasks: undefined, detail: stale, report })), "Finished: 12 slides exported", "skończony nadal pokazuje raport");
});
