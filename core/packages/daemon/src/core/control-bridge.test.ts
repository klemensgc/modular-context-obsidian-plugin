import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { request as httpRequest } from "node:http";
import { ControlBridge, BridgeError, HOOK_TIMEOUT_MS, REQUEST_TIMEOUT_MAX_MS, REQUEST_TIMEOUT_MIN_MS,
  type EnqueueOptions, type SettleHow } from "./control-bridge";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";

const SID = "12345678-abcd-1234-abcd-123456789abc";
const question = { question: "Which framework?", header: "Framework", multiSelect: false,
  options: [{ label: "React", description: "Library" }, { label: "Vue", description: "Framework" }] };
// S0: każda decyzja (zgoda, pytanie, plan) przychodzi jako PermissionRequest.
function input(tool = "Bash", extra: Record<string, unknown> = {}) {
  return { bridge_request_id: randomUUID(), bridge_sent_at: Date.now(), hook_event_name: "PermissionRequest",
    session_id: SID, tool_name: tool, tool_use_id: randomUUID(), tool_input: { command: "npm test" }, ...extra };
}
function enqueue(bridge: ControlBridge, payload = input()) {
  let output: any;
  const pending = bridge.enqueue(payload, (value) => { output = value; });
  return { ...pending, get output() { return output; } };
}
function respond(bridge: ControlBridge, requestId: string, action: string, extra: Record<string, unknown> = {}, agents: DockAgent[] = []) {
  return bridge.respond({ id: `c:${SID}`, requestId, action, ...extra }, agents);
}
function error(status: number) {
  return (e: unknown) => e instanceof BridgeError && e.status === status;
}

test("permission allow/deny affect exactly one request and cannot be replayed", () => {
  const bridge = new ControlBridge();
  const first = enqueue(bridge);
  assert.equal(bridge.hasPending(SID), true);
  assert.equal(bridge.decorate([])[0].request?.id, first.requestId);
  respond(bridge, first.requestId, "allow");
  assert.deepEqual(first.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } });
  assert.equal(bridge.hasPending(SID), false);
  assert.throws(() => respond(bridge, first.requestId, "allow"), error(409));
  const second = enqueue(bridge);
  respond(bridge, second.requestId, "deny", { feedback: "No deployment yet" });
  assert.deepEqual(second.output.hookSpecificOutput.decision, { behavior: "deny", message: "No deployment yet" });
  bridge.close();
});

test("AskUserQuestion preserves original input and requires every answer", () => {
  const bridge = new ControlBridge();
  const payload = input("AskUserQuestion", { tool_input: { questions: [question], metadata: { source: "original" } } });
  const pending = enqueue(bridge, payload);
  assert.throws(() => respond(bridge, pending.requestId, "allow"), error(400));
  assert.throws(() => respond(bridge, pending.requestId, "answer", { answers: {} }), error(400));
  respond(bridge, pending.requestId, "answer", { answers: { "Which framework?": "React" } });
  assert.deepEqual(JSON.parse(JSON.stringify(pending.output.hookSpecificOutput)), { hookEventName: "PermissionRequest",
    decision: { behavior: "allow", updatedInput: { ...payload.tool_input, answers: { "Which framework?": "React" } } } });
  // Odmowa pytania = deny z komunikatem (Claude dostaje powód i nie pyta w kółko).
  const denied = enqueue(bridge, input("AskUserQuestion", { tool_input: { questions: [question] } }));
  respond(bridge, denied.requestId, "deny");
  assert.equal(denied.output.hookSpecificOutput.decision.behavior, "deny");
  assert.equal(typeof denied.output.hookSpecificOutput.decision.message, "string");
  bridge.close();
});

test("multiple questions and multi-select retain comma-separated answer labels", () => {
  const bridge = new ControlBridge();
  const qs = [{ ...question, multiSelect: true }, { ...question, question: "Deployment?" }];
  const pending = enqueue(bridge, input("AskUserQuestion", { tool_input: { questions: qs } }));
  respond(bridge, pending.requestId, "answer", { answers: { "Which framework?": "React, Vue", "Deployment?": "Other free text" } });
  assert.equal(pending.output.hookSpecificOutput.decision.updatedInput.answers["Which framework?"], "React, Vue");
  assert.deepEqual(pending.output.hookSpecificOutput.decision.updatedInput.questions, qs);
  bridge.close();
});

test("plan approval echoes full injected plan without modifying permission mode", () => {
  const bridge = new ControlBridge();
  const tool_input = { plan: "# Plan\nImplement it", planFilePath: "/tmp/plan.md", allowedPrompts: [] };
  const pending = enqueue(bridge, input("ExitPlanMode", { tool_input }));
  respond(bridge, pending.requestId, "allow");
  assert.deepEqual(pending.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow", updatedInput: tool_input } } });
  assert.equal(JSON.stringify(pending.output).includes("bypass"), false);
  const next = enqueue(bridge, input("ExitPlanMode", { tool_input }));
  assert.throws(() => respond(bridge, next.requestId, "feedback", { feedback: " " }), error(400));
  respond(bridge, next.requestId, "feedback", { feedback: "Add a rollback step" });
  // „Keep planning” z notatką: deny + message (bez interrupt) — Claude planuje dalej z tą uwagą.
  assert.deepEqual(next.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: "Add a rollback step" } } });
  assert.throws(() => enqueue(bridge, input("ExitPlanMode", { tool_input: {} })), error(400));
  bridge.close();
});

test("request ids are bound to the visible agent and queue order", () => {
  const bridge = new ControlBridge();
  const first = enqueue(bridge);
  const second = enqueue(bridge);
  assert.throws(() => bridge.respond({ id: "c:87654321", requestId: first.requestId, action: "allow" }, []), error(409));
  assert.throws(() => respond(bridge, second.requestId, "allow"), error(409));
  const base = bridge.decorate([])[0];
  const pluginRow = { ...base, id: "p:1:2", request: undefined };
  assert.throws(() => respond(bridge, first.requestId, "allow", {}, [pluginRow]), error(409));
  bridge.respond({ id: "p:1:2", requestId: first.requestId, action: "deny" }, [pluginRow]);
  assert.equal(bridge.decorate([])[0].request?.id, second.requestId);
  bridge.close();
});

test("timeout, disconnect cancellation, and shutdown never approve", async () => {
  const bridge = new ControlBridge(15);
  const timeout = enqueue(bridge);
  await new Promise((resolve) => setTimeout(resolve, 30));
  assert.deepEqual(timeout.output, {});
  assert.equal(bridge.size, 0);
  assert.throws(() => respond(bridge, timeout.requestId, "allow"), error(409));
  const cancelled = enqueue(bridge);
  cancelled.cancel();
  assert.deepEqual(cancelled.output, {});
  const closed = enqueue(bridge);
  bridge.close();
  assert.deepEqual(closed.output, {});
  assert.throws(() => enqueue(bridge), error(503));
});

test("replayed hooks, stale timestamps, malformed questions, and invalid session ids fail closed", () => {
  const bridge = new ControlBridge();
  const original = input();
  enqueue(bridge, original);
  assert.throws(() => enqueue(bridge, original), error(409));
  assert.throws(() => enqueue(bridge, { ...original, bridge_request_id: randomUUID() }), error(409));
  assert.throws(() => enqueue(bridge, input("Bash", { bridge_sent_at: Date.now() - 60_000 })), error(400));
  assert.throws(() => enqueue(bridge, input("Bash", { session_id: "../../bad" })), error(400));
  assert.throws(() => enqueue(bridge, input("AskUserQuestion", { tool_input: { questions: [] } })), error(400));
  // S0: PreToolUse nie trafia do mostka (trzymany ukrywał pytanie w terminalu).
  assert.throws(() => enqueue(bridge, input("AskUserQuestion", { hook_event_name: "PreToolUse", tool_input: { questions: [question] } })), error(400));
  bridge.close();
});

test("S0: settle zapamiętuje sposób zamknięcia, woła onSettled i daje 409 „answered in terminal”", () => {
  let now = 1_000_000;
  const bridge = new ControlBridge(60_000, () => now);
  const seen: unknown[] = [];
  const off = bridge.onSettled((info) => seen.push(info));
  const bad = bridge.onSettled(() => { throw new Error("słuchacz"); });
  const a = enqueue(bridge, input("Bash", { bridge_sent_at: now }));
  bridge.settle(a.requestId, {}, "terminal");
  bridge.settle(a.requestId, { hookSpecificOutput: {} }, "board"); // idempotentne: drugi settle nic nie zmienia
  assert.deepEqual(a.output, {});
  assert.deepEqual(seen, [{ requestId: a.requestId, sessionId: SID, type: "permission", tool: "Bash", how: "terminal", at: now }]);
  assert.equal(bridge.settledHow(a.requestId), "terminal");
  assert.throws(() => respond(bridge, a.requestId, "allow"), (e: unknown) => e instanceof BridgeError && e.status === 409 && e.message === "answered in terminal");
  assert.deepEqual(bridge.recentTerminal(), [{ requestId: a.requestId, sessionId: SID, at: now, how: "terminal" }]);
  // Odpowiedź z tablicy: how=board, zwykłe 409 przy powtórce.
  const b = enqueue(bridge, input("Bash", { bridge_sent_at: now }));
  respond(bridge, b.requestId, "allow");
  assert.equal(bridge.settledHow(b.requestId), "board");
  assert.throws(() => respond(bridge, b.requestId, "allow"), (e: unknown) => e instanceof BridgeError && e.message === "request expired or already answered");
  // Rozłączenie, limit i zamknięcie mają własne etykiety.
  const c = enqueue(bridge, input("Bash", { bridge_sent_at: now }));
  c.cancel();
  assert.equal(bridge.settledHow(c.requestId), "disconnect");
  // Zerwany hook = zwykle Esc w terminalu, ale też zabity proces: „closed in terminal”, nie „answered”.
  assert.throws(() => respond(bridge, c.requestId, "allow"), (e: unknown) => e instanceof BridgeError && e.message === "closed in terminal");
  assert.deepEqual(bridge.recentTerminal().map((x) => [x.requestId, x.how]), [[a.requestId, "terminal"], [c.requestId, "disconnect"]]);
  // Zgłoszenia „terminal” starsze niż 30 s nie wracają do strony; sposób pamiętany do 10 min.
  now += 31_000;
  assert.deepEqual(bridge.recentTerminal(), []);
  assert.equal(bridge.settledHow(a.requestId), "terminal");
  off(); bad();
  const d = enqueue(bridge, input("Bash", { bridge_sent_at: now }));
  bridge.close();
  assert.equal(bridge.settledHow(d.requestId), "closed");
  assert.equal(seen.length, 3, "po odpięciu słuchacz nie dostaje zdarzeń");
});

test("S0: openFor zwraca otwarte decyzje sesji z narzędziem, subagentem i tool_use_id", () => {
  const bridge = new ControlBridge();
  const before = Date.now();
  const a = enqueue(bridge, input("Bash", { tool_use_id: "toolu_a", agent_id: "sub-1" }));
  enqueue(bridge, input("Bash", { session_id: "87654321-abcd-1234-abcd-123456789abc" }));
  const open = bridge.openFor(SID);
  assert.ok(open.length === 1 && open[0]!.createdAt >= before && open[0]!.createdAt <= Date.now(), "createdAt = chwila przyjęcia");
  assert.deepEqual(open, [{ requestId: a.requestId, tool: "Bash", agentId: "sub-1", toolUseId: "toolu_a", toolInput: { command: "npm test" }, hosted: false,
    createdAt: open[0]!.createdAt }]);
  bridge.close();
  assert.deepEqual(bridge.openFor(SID), []);
});

test("Edit preview is derived from the exact requested replacement", () => {
  const bridge = new ControlBridge();
  enqueue(bridge, input("Edit", { tool_input: { file_path: "/tmp/example.ts", old_string: "before", new_string: "after\nsecond", replace_all: true } }));
  assert.match(bridge.decorate([])[0].request!.summary, /wszystkie wystąpienia/);
  assert.deepEqual(bridge.decorate([])[0].request?.diff, { file: "/tmp/example.ts", preview: "-before\n+after\n+second", added: 2, removed: 1 });
  bridge.close();
});

const hooks: DockServerHooks = {
  listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
  setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
};
async function pollUntil(check: () => Promise<boolean>) {
  for (let i = 0; i < 100; i++) {
    if (await check()) return;
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  assert.fail("condition timed out");
}

test("HTTP bridge holds hook, merges synthetic agent, responds once, and cleans up on disconnect", async (t) => {
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1" };
  await fetch(`${base}/api/agents`);
  const hookResponse = fetch(`${base}/api/hooks/request`, { method: "POST", headers, body: JSON.stringify(input()) });
  let pendingId = "";
  await pollUntil(async () => {
    const data: any = await (await fetch(`${base}/api/agents`)).json();
    pendingId = data.agents[0]?.request?.id;
    return !!pendingId;
  });
  assert.equal(server.hasPending(SID), true);
  const decision = await fetch(`${base}/api/respond`, { method: "POST", headers,
    body: JSON.stringify({ id: `c:${SID}`, requestId: pendingId, action: "allow" }) });
  assert.equal(decision.status, 200);
  const result: any = await (await hookResponse).json();
  assert.equal(result.hookSpecificOutput.decision.behavior, "allow");
  assert.equal(server.hasPending(SID), false);
  const replay = await fetch(`${base}/api/respond`, { method: "POST", headers,
    body: JSON.stringify({ id: `c:${SID}`, requestId: pendingId, action: "deny" }) });
  assert.equal(replay.status, 409);
  const controller = new AbortController();
  const second = fetch(`${base}/api/hooks/request`, { method: "POST", headers, body: JSON.stringify(input()), signal: controller.signal }).catch(() => undefined);
  await pollUntil(async () => server.hasPending(SID));
  controller.abort();
  await second;
  await pollUntil(async () => !server.hasPending(SID));
});

test("HTTP rejects cross-origin, opaque Origin, wrong Host/port, missing header and oversized JSON", async (t) => {
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  for (const origin of ["https://evil.example", "null", "http://127.0.0.1:1"]) {
    assert.equal((await fetch(`${base}/api/agents`, { headers: { Origin: origin } })).status, 403);
  }
  assert.equal((await fetch(`${base}/api/master`, { method: "POST", body: "{}" })).status, 403);
  assert.equal((await fetch(`${base}/api/hooks/request`, { method: "POST", headers: {
    "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base }, body: JSON.stringify(input()) })).status, 403);
  const hostStatus = await new Promise<number>((resolve, reject) => {
    const req = httpRequest(`${base}/api/agents`, { headers: { Host: "evil.example" } }, (res) => { res.resume(); resolve(res.statusCode!); });
    req.on("error", reject); req.end();
  });
  assert.equal(hostStatus, 403);
  const oversized = await fetch(`${base}/api/respond`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: "x".repeat(524289) });
  assert.equal(oversized.status, 413);
});

test("HTTP retry refuses pending decisions, reports partial failures, and awaits nudge completion", async (t) => {
  const seed = new ControlBridge();
  const seedRequest = enqueue(seed);
  const row = { ...seed.decorate([])[0], request: undefined, canRetry: true };
  seedRequest.cancel();
  seed.close();
  let nudged = false;
  const retried: string[] = [];
  const server = await startDockServer(0, { ...hooks, listAgents: () => [row],
    nudgeAction: async () => { await new Promise((resolve) => setTimeout(resolve, 10)); nudged = true; return true; },
    retryAgents: async (ids) => { retried.push(...ids); return { results: ids.map((id) => ({ id, ok: true })) }; },
  }, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1" };
  const post = async (path: string, body: unknown) => fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) });
  const badId = await post("/api/respond", { id: "../../bad", requestId: "none", action: "allow" });
  assert.equal(badId.status, 400);
  const nudge = await post("/api/nudge", { id: row.id, action: "now" });
  assert.equal(nudge.status, 200);
  assert.equal(nudged, true);
  assert.deepEqual(await nudge.json(), { ok: true });
  const partial: any = await (await post("/api/retry", { ids: [row.id, "c:unknown123"] })).json();
  assert.equal(partial.ok, false);
  assert.equal(partial.results.length, 2);
  assert.deepEqual(retried, [row.id]);
  await fetch(`${base}/api/agents`);
  const pendingResponse = post("/api/hooks/request", input());
  await pollUntil(async () => server.hasPending(SID));
  const blocked: any = await (await post("/api/retry", { ids: [row.id] })).json();
  assert.equal(blocked.ok, false);
  assert.equal(blocked.results[0].error, "pending decision");
  assert.equal((await post("/api/nudge", { id: row.id, action: "now" })).status, 409);
  assert.deepEqual(retried, [row.id]);
  server.close();
  assert.deepEqual(await (await pendingResponse).json(), {});
});

test("S0: hooks are held without any viewer; respond works without a lease; no heartbeat release", async (t) => {
  const server = await startDockServer(0, hooks, { viewerTimeoutMs: 60, peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1" };
  const postHook = () => fetch(`${base}/api/hooks/request`, { method: "POST", headers, body: JSON.stringify(input()) });
  let done = false;
  const awaiting = postHook().then(async (r) => { done = true; return r.json(); });
  await pollUntil(async () => server.hasPending(SID));
  // Kilka okresów „lease” bez żadnego widza: hook nadal czeka (terminal pokazuje okno równolegle).
  await new Promise((resolve) => setTimeout(resolve, 300));
  assert.equal(server.hasPending(SID), true);
  assert.equal(done, false);
  const data: any = await (await fetch(`${base}/api/agents?monitor=1`)).json();
  const requestId = data.agents[0].request.id;
  const decision = await fetch(`${base}/api/respond`, { method: "POST", headers,
    body: JSON.stringify({ id: `c:${SID}`, requestId, action: "allow" }) });
  assert.equal(decision.status, 200);
  assert.equal(((await awaiting) as any).hookSpecificOutput.decision.behavior, "allow");
});

// ───────── WP1-D4: limit per żądanie (Pending.timeoutMs) i decyzje hostowane (spec D1 §5.5, K0-18) ─────────

const MIN = 60_000;
const OTHER_SID = "87654321-abcd-1234-abcd-123456789abc";
/** Mostek ze wspólnym sztucznym zegarem (createdAt, respond) i atrapą timerów (node:test mock.timers). */
function clocked(t: { mock: { timers: { enable(o: { apis: "setTimeout"[] }): void; tick(ms: number): void } } }) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const clock = { now: 1_000_000 };
  const bridge = new ControlBridge(HOOK_TIMEOUT_MS, () => clock.now);
  /** Przesuwa zegar mostka; `timers: false` = bez odpalania timerów (sprawdza samo respond()). */
  const advance = (ms: number, timers = true) => { clock.now += ms; if (timers) t.mock.timers.tick(ms); };
  const add = (payload: Record<string, unknown>, opts?: EnqueueOptions) => {
    const seen: { output?: any; how?: SettleHow } = {};
    const pending = bridge.enqueue({ ...payload, bridge_sent_at: clock.now }, (output, how) => { seen.output = output; seen.how = how; }, opts);
    return { ...pending, seen };
  };
  return { bridge, clock, advance, add };
}

test("D4 · odpowiedź w 11. minucie → allow: respond() używa limitu żądania (30 min), nie instancji (10 min)", (t) => {
  const { bridge, advance, add } = clocked(t);
  const task = add(input(), { timeoutMs: 30 * MIN, hosted: true });
  advance(11 * MIN, false); // sam zegar: timer nie strzela, rozstrzyga porównanie w respond()
  respond(bridge, task.requestId, "allow");
  assert.equal(task.seen.how, "board");
  assert.deepEqual(task.seen.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } });
  // Ten sam wiek przy limicie instancji (bez opts): 10 min minęło → 409 „request expired” i zamknięcie „timeout”.
  const hook = add(input());
  advance(11 * MIN, false);
  assert.throws(() => respond(bridge, hook.requestId, "allow"), (e: unknown) => e instanceof BridgeError && e.status === 409 && e.message === "request expired");
  assert.equal(hook.seen.how, "timeout");
  assert.deepEqual(hook.seen.output, {});
  bridge.close();
});

test("D4 · w 31. minucie → 409 i „timeout”: limit żądania obowiązuje też w respond()", (t) => {
  const { bridge, advance, add } = clocked(t);
  const task = add(input(), { timeoutMs: 30 * MIN, hosted: true });
  advance(31 * MIN, false);
  assert.throws(() => respond(bridge, task.requestId, "allow"), (e: unknown) => e instanceof BridgeError && e.status === 409 && e.message === "request expired");
  assert.equal(task.seen.how, "timeout");
  assert.deepEqual(task.seen.output, {}, "limit nigdy nie jest zgodą");
  bridge.close();
});

test("D4 · timer używa limitu żądania: 30 min decyzji zadania przeżywa 10 min hooka; strzela w 30. minucie", (t) => {
  const { bridge, advance, add } = clocked(t);
  const task = add(input(), { timeoutMs: 30 * MIN, hosted: true });
  const hook = add(input("Bash", { session_id: OTHER_SID }));
  advance(10 * MIN);
  assert.equal(hook.seen.how, "timeout", "domyślny limit instancji bez zmian");
  assert.equal(task.seen.how, undefined);
  advance(20 * MIN - 1);
  assert.equal(task.seen.how, undefined);
  assert.equal(bridge.hasPending(SID), true);
  advance(1);
  assert.equal(task.seen.how, "timeout");
  assert.deepEqual(task.seen.output, {});
  assert.equal(bridge.size, 0);
  assert.throws(() => respond(bridge, task.requestId, "allow"), error(409));
  bridge.close();
});

test("D4 · limit z opts przycięty do [60 s, 2 h]; zły albo brak → limit instancji", (t) => {
  const { bridge, advance, add } = clocked(t);
  assert.equal(REQUEST_TIMEOUT_MIN_MS, MIN);
  assert.equal(REQUEST_TIMEOUT_MAX_MS, 120 * MIN);
  const short = add(input("Bash", { session_id: "aaaaaaaa-0000-0000-0000-000000000001" }), { timeoutMs: 1_000 });
  const long = add(input("Bash", { session_id: "aaaaaaaa-0000-0000-0000-000000000002" }), { timeoutMs: 5 * 60 * MIN, hosted: true });
  const nan = add(input("Bash", { session_id: "aaaaaaaa-0000-0000-0000-000000000003" }), { timeoutMs: Number.NaN });
  advance(MIN - 1);
  assert.equal(short.seen.how, undefined, "1 s → 60 s");
  advance(1);
  assert.equal(short.seen.how, "timeout");
  advance(9 * MIN);
  assert.equal(nan.seen.how, "timeout", "NaN → limit instancji (10 min)");
  advance(110 * MIN - 1);
  assert.equal(long.seen.how, undefined, "5 h → 2 h");
  advance(1);
  assert.equal(long.seen.how, "timeout");
  bridge.close();
});

test("D4 · hosted: pętla narzędzi-dialogów pomija hostowane i nie działa dla nowej hostowanej; openFor() zwraca hosted", (t) => {
  const { bridge, add } = clocked(t);
  const plan = (extra: Record<string, unknown> = {}) => input("ExitPlanMode", { tool_input: { plan: "# Plan" }, ...extra });
  const hosted = add(plan(), { timeoutMs: 30 * MIN, hosted: true });
  // Nowe okno planu z hooka tej sesji nie zamyka hostowanej karty (zadanie nie ma terminala).
  const fromHook = add(plan());
  assert.equal(hosted.seen.how, undefined);
  assert.deepEqual(bridge.openFor(SID).map((o) => [o.requestId, o.hosted]), [[hosted.requestId, true], [fromHook.requestId, false]]);
  // Nowa hostowana nie zamyka niczego — ani hostowanej, ani z hooka.
  const hosted2 = add(plan(), { hosted: true });
  assert.equal(hosted.seen.how, undefined);
  assert.equal(fromHook.seen.how, undefined);
  // Kolejne okno z hooka nadal zamyka poprzednie okno z hooka jako „terminal” (bez zmian), hostowanych nie.
  add(plan());
  assert.equal(fromHook.seen.how, "terminal");
  assert.equal(hosted.seen.how, undefined);
  assert.equal(hosted2.seen.how, undefined);
  assert.equal(bridge.size, 3);
  bridge.close();
  assert.equal(hosted.seen.how, "closed");
  assert.equal(hosted2.seen.how, "closed");
});

test("D4 · BridgeError.code: plan bez treści → plan-missing (klasa D1-32), pozostałe błędy bez kodu", () => {
  const bridge = new ControlBridge();
  assert.throws(() => bridge.enqueue(input("ExitPlanMode", { tool_input: {} }), () => undefined, { hosted: true }),
    (e: unknown) => e instanceof BridgeError && e.status === 400 && e.code === "plan-missing");
  assert.throws(() => bridge.enqueue(input("AskUserQuestion", { tool_input: { questions: [] } }), () => undefined, { hosted: true }),
    (e: unknown) => e instanceof BridgeError && e.status === 400 && e.code === undefined);
  assert.equal(bridge.size, 0);
  bridge.close();
});
