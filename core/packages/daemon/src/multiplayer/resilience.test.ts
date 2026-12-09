/** Multiplayer keeps working through ordinary trouble: a restart before the board has read its sessions, an answer
 *  that cannot be written, a start that failed once, and owed pairing messages the other Mac does not take. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AnswerDelivery } from "./answer-delivery";
import { boardFlowHost } from "./board-host";
import { CodexRunner } from "./codex-exec";
import { ANSWER_DELIVERY_WAIT_MS, BOARD_GRACE_MS, EXEC_WAIT_MS, OUTBOX_TTL_MS } from "./constants";
import { MultiplayerCore } from "./core";
import { Executor } from "./executor";
import { MultiplayerFlow } from "./flow";
import { PersistError } from "./fsx";
import { GrantBook } from "./grants";
import { boardSettled, type FlowHost } from "./host";
import { StoreError } from "./store";
import { FakeFlowHost } from "./testing/fake-flow-host";
import { delivered, pairNodes, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { localApi, peerAt, startPeopleRig } from "./testing/people";
import type { InboundTask, OutboundTask } from "./types";

const owedPauses = (core: MultiplayerCore) => (core as unknown as { owedNext: Map<string, unknown> }).owedNext.size;
const SID = "bbbbbbbb-2222-4222-8222-222222222222";
const turn = () => new Promise((r) => setImmediate(r));

async function until(cond: () => boolean, rounds = 2000): Promise<void> {
  for (let i = 0; i < rounds && !cond(); i++) await turn();
}

async function send(r: FlowRig, from: FlowNode, to: FlowNode, quote: string): Promise<InboundTask> {
  const peer = from.core.trust.byLogin(to.login)!;
  const pv = await from.flow.outbound.preview({ to: peer.peerId, kind: "ask-agent", quote, attachment: null, returnTo: null } as never);
  const t = from.flow.outbound.send(pv.previewToken!);
  await delivered(from, t.id);
  await settle(...Object.values(r.n));
  return to.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
}

/** A working request on b whose session answered while the service was down; b's flow is stopped. */
async function workingThenDown(r: FlowRig): Promise<string> {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID });
  const inb = await send(r, a, b, "long job");
  const t = b.core.store.getInbound(inb.id)!;
  await b.flow.consent.allow(inb.id, { contentHash: b.flow.consent.consentHash(t), agent: SID });
  await settle(b);
  assert.equal(b.core.store.getInbound(inb.id)!.state, "working");
  b.host.reply(SID, "Done while the service was down.");
  b.flow.stop();
  return inb.id;
}

/** The same request with a restarted executor whose board serves since `readySince()`. */
async function restartedWorking(r: FlowRig, readySince: () => number | null): Promise<{ ex: Executor; host: FakeFlowHost; id: string }> {
  const { b } = r.n;
  const id = await workingThenDown(r);
  const host = new FakeFlowHost();
  host.transcripts = b.host.transcripts;
  host.readySince = readySince;
  const ex = new Executor({ store: b.core.store, trust: b.core.trust, journal: b.core.journal, grants: b.flow.grants, host,
    files: b.flow.files, now: r.clock.now, reviewAnswers: () => false, settled: boardSettled(host, r.clock.now, BOARD_GRACE_MS) });
  ex.attach();
  return { ex, host, id };
}

test("restart before the board has read its sessions: a working request waits and is finished from the transcript", async () => {
  const r = await startFlowRig(["a", "b"]);
  let since: number | null = null;
  const { ex, host, id } = await restartedWorking(r, () => since);
  try {
    await ex.recover();
    assert.equal(r.n.b.core.store.getInbound(id)!.state, "working", "an empty list before the board is up is not a lost session");
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(r.n.b.core.store.getInbound(id)!.state, "working");
    host.addSession({ sid: SID });
    since = r.clock.now();
    await until(() => r.n.b.core.store.getInbound(id)!.state !== "working");
    const after = r.n.b.core.store.getInbound(id)!;
    assert.equal(after.state, "answered");
    assert.equal(after.answer?.text, "Done while the service was down.");
  } finally { ex.detach(); await r.close(); }
});

test("restart: once the board is up and the grace has passed, a session that never came back fails recipient-restarted", async () => {
  const r = await startFlowRig(["a", "b"]);
  let since: number | null = null;
  const { ex, id } = await restartedWorking(r, () => since);
  since = r.clock.now();
  try {
    await ex.recover();
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(r.n.b.core.store.getInbound(id)!.state, "working", "terminals still have the grace to come back");
    r.clock.advance(BOARD_GRACE_MS);
    await until(() => r.n.b.core.store.getInbound(id)!.state !== "working");
    const after = r.n.b.core.store.getInbound(id)!;
    assert.deepEqual([after.state, after.reason], ["failed", "recipient-restarted"]);
  } finally { ex.detach(); await r.close(); }
});

test("restart: a board that never comes up ends the wait after EXEC_WAIT_MS", async () => {
  const r = await startFlowRig(["a", "b"]);
  const { ex, id } = await restartedWorking(r, () => null);
  try {
    await ex.recover();
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(r.n.b.core.store.getInbound(id)!.state, "working");
    r.clock.advance(EXEC_WAIT_MS);
    await until(() => r.n.b.core.store.getInbound(id)!.state !== "working");
    const after = r.n.b.core.store.getInbound(id)!;
    assert.deepEqual([after.state, after.reason], ["failed", "recipient-restarted"]);
  } finally { ex.detach(); await r.close(); }
});

test("restart: the grace runs from the board's start, so a board that served long before decides at once", async () => {
  const r = await startFlowRig(["a", "b"]);
  let since: number | null = null;
  const { ex, id } = await restartedWorking(r, () => since);
  since = r.clock.now() - BOARD_GRACE_MS;
  try {
    await ex.recover();
    await until(() => r.n.b.core.store.getInbound(id)!.state !== "working");
    const after = r.n.b.core.store.getInbound(id)!;
    assert.deepEqual([after.state, after.reason], ["failed", "recipient-restarted"]);
  } finally { ex.detach(); await r.close(); }
});

/** The service's own host (`boardFlowHost`, as `daemon.ts` builds it) over a board core that appears later. */
function serviceHost(r: FlowRig) {
  const box: { board: FakeFlowHost | null; since: number | null } = { board: null, since: null };
  const host = boardFlowHost({ host: () => box.board, servingSince: () => box.since, codexBin: async () => null, attachRetryMs: 1 });
  // The fake clock does not move by itself: the executor's pauses only yield.
  (host as FlowHost & { sleep(): Promise<void> }).sleep = async () => { await turn(); };
  const serve = (withSession: boolean) => {
    const b = new FakeFlowHost();
    b.transcripts = r.n.b.host.transcripts;
    if (withSession) b.addSession({ sid: SID });
    box.board = b;
    box.since = r.clock.now();
  };
  return { host, serve };
}

test("service wiring: before the board serves a working request waits, then a session that never came back fails after the grace", async () => {
  const r = await startFlowRig(["a", "b"]);
  const id = await workingThenDown(r);
  const { host, serve } = serviceHost(r);
  const flow = new MultiplayerFlow(r.n.b.core, host, { now: r.clock.now, tapMs: 0 });
  const state = () => r.n.b.core.store.getInbound(id)!;
  try {
    await flow.start();
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(state().state, "working", "no board yet: the empty list is not a lost session");
    r.clock.advance(BOARD_GRACE_MS * 2);
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(state().state, "working", "time without a board does not count as the grace");
    serve(false);
    r.clock.advance(BOARD_GRACE_MS - 1_000);
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(state().state, "working", "the terminals still have the grace to come back");
    r.clock.advance(1_000);
    await until(() => state().state !== "working");
    assert.deepEqual([state().state, state().reason], ["failed", "recipient-restarted"]);
  } finally { flow.stop(); await r.close(); }
});

test("service wiring: a session that is back once the board serves gets its request finished from the transcript", async () => {
  const r = await startFlowRig(["a", "b"]);
  const id = await workingThenDown(r);
  const { host, serve } = serviceHost(r);
  const flow = new MultiplayerFlow(r.n.b.core, host, { now: r.clock.now, tapMs: 0 });
  const state = () => r.n.b.core.store.getInbound(id)!;
  try {
    await flow.start();
    for (let i = 0; i < 20; i++) await turn();
    assert.equal(state().state, "working");
    serve(true);
    await until(() => state().state !== "working");
    assert.equal(state().state, "answered");
    assert.equal(state().answer?.text, "Done while the service was down.");
  } finally { flow.stop(); await r.close(); }
});

function memStore<I extends { id: string; state: string }>(list: I[]) {
  return (id: string, patch: Partial<I>, o: { expectState?: string | string[] } = {}) => {
    const t = list.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    const ex = o.expectState === undefined ? null : Array.isArray(o.expectState) ? o.expectState : [o.expectState];
    if (ex && !ex.includes(t.state)) throw new StoreError("state-changed");
    Object.assign(t, patch);
    return { ...t };
  };
}

const BOOT = 1_000_000;

function deliveryRig(readySince: (() => number | null) | undefined) {
  let now = BOOT;
  const clock = () => now;
  const session = { sid: SID, name: "s", cwd: "/x", agent: "claude", idle: true, terminalApp: false, permissionMode: "default" };
  let listed = false;
  const sends: string[] = [];
  const host = { sessions: () => (listed ? [session] : []), send: async (x: { sid: string }) => { sends.push(x.sid); return { outcome: "typed-not-submitted", requestId: "r" }; },
    confirmed: async () => true, readTurn: async () => ({ found: false, text: "" }), onTurnEnd: () => () => undefined,
    sleep: async () => { await turn(); }, ...(readySince ? { readySince } : {}) } as unknown as FlowHost;
  const outbox = [{ id: "mpo_0123456789abcdef01234567", peerId: "p1", kind: "ask-agent", state: "answered", delivery: "pending",
    returnTo: SID, answer: { text: "odp", truncated: false, masked: 0 } } as unknown as OutboundTask];
  const upd = memStore(outbox);
  const store = {
    getOutbound: (id: string) => { const t = outbox.find((x) => x.id === id); return t ? { ...t } : null; },
    listOutbound: () => outbox.map((t) => ({ ...t })), updateOutbound: upd,
    commitOutbound: async (id: string, p: Partial<OutboundTask>) => upd(id, p),
  };
  const del = new AnswerDelivery({ store: store as never, trust: { byId: () => ({ peerId: "p1", state: "active", displayName: "Nora", untrusted: false }) } as never,
    journal: { append: async () => undefined } as never, grants: new GrantBook(), host, files: { write: async () => "/tmp/x" } as never, now: clock,
    beta: () => true, config: () => ({ acceptRequests: true }) as never, settled: boardSettled(host, clock, BOARD_GRACE_MS) });
  return { del, store, sends, show: () => { listed = true; }, advance: (ms: number) => { now += ms; }, id: outbox[0].id };
}

test("restart, sender side: an answer for a session the board has not read yet waits and is pasted once it shows", async () => {
  let since: number | null = null;
  const d = deliveryRig(() => since);
  d.del.consider(d.store.listOutbound()[0]);
  for (let i = 0; i < 20; i++) await turn();
  assert.equal(d.store.getOutbound(d.id)!.delivery, "pending", "not a card for good while the board is not up");
  since = BOOT;
  d.show();
  await until(() => !d.del.busy);
  const o = d.store.getOutbound(d.id)! as OutboundTask & { deliveryNote?: string };
  assert.deepEqual([o.delivery, o.deliveryNote], ["delivered-to-agent", "pasted"]);
  assert.deepEqual(d.sends, [SID]);
});

test("sender side: with the board up and the grace over, a session that is gone leaves the answer a card at once", async () => {
  const d = deliveryRig(() => BOOT);
  // The grace runs from the board's start; past it the missing session is gone.
  d.del.consider(d.store.listOutbound()[0]);
  for (let i = 0; i < 5; i++) await turn();
  d.advance(BOARD_GRACE_MS);
  await until(() => !d.del.busy);
  const o = d.store.getOutbound(d.id)! as OutboundTask & { deliveryNote?: string };
  assert.deepEqual([o.delivery, o.deliveryNote], ["card-only", "gone"]);
  assert.deepEqual(d.sends, []);
});

test("sender side: a board that served long before decides at once (the grace runs from its start)", async () => {
  const d = deliveryRig(() => BOOT - BOARD_GRACE_MS);
  d.del.consider(d.store.listOutbound()[0]);
  await until(() => !d.del.busy);
  const o = d.store.getOutbound(d.id)! as OutboundTask & { deliveryNote?: string };
  // A wait that would still run ends here (its deadline passes), so a failure does not hold the run.
  if (d.del.busy) { d.advance(ANSWER_DELIVERY_WAIT_MS); await until(() => !d.del.busy); }
  assert.deepEqual([o.delivery, o.deliveryNote], ["card-only", "gone"]);
});

test("sender side: a host without a board signal keeps the old rule (a missing session is gone at once)", async () => {
  const d = deliveryRig(undefined);
  d.del.consider(d.store.listOutbound()[0]);
  await until(() => !d.del.busy);
  const o = d.store.getOutbound(d.id)! as OutboundTask & { deliveryNote?: string };
  assert.deepEqual([o.delivery, o.deliveryNote], ["card-only", "gone"]);
});

function failingStore(tasks: InboundTask[], commits: { n: number }) {
  const upd = memStore(tasks);
  return {
    getInbound: (id: string) => { const t = tasks.find((x) => x.id === id); return t ? { ...t } : null; },
    listInbound: () => tasks.map((t) => ({ ...t })),
    updateInbound: upd,
    // Every write of the answer fails (a full disk).
    commitInbound: async () => { commits.n++; throw new PersistError("ENOSPC"); },
  };
}

test("Codex: an answer that cannot be written after every try ends the task failed and frees the pair", async () => {
  const commits = { n: 0 };
  const t = { id: "mpi_0123456789abcdef01234567", owner: "nora@x", peerId: "p1", kind: "ask-agent", state: "working",
    executor: { kind: "codex-task", project: "/x", projectName: "x", mode: "read-only" }, codex: { pid: 1, started: "", bin: "/x", ended: true } } as unknown as InboundTask;
  const store = failingStore([t], commits);
  const r = new CodexRunner({ store: store as never, trust: { byId: () => null } as never, journal: { append: async () => undefined } as never,
    now: Date.now, codexBin: async () => null });
  r.limits.retries = 3; r.limits.retryMs = 1;
  await (r as unknown as { answer(t: InboundTask, a: unknown): Promise<void> }).answer(store.getInbound(t.id)!, { text: "odp", truncated: false, masked: 0 });
  const after = store.getInbound(t.id)!;
  assert.ok(commits.n >= 4, `tries: ${commits.n}`);
  assert.deepEqual([after.state, after.reason], ["failed", "error"]);
  assert.equal(r.load("p1").pair, 0, "the pair may start another Codex task");
});

test("session: an answer that cannot be written after every try ends the task failed", async () => {
  const commits = { n: 0 };
  const t = { id: "mpi_1123456789abcdef01234567", owner: "nora@x", peerId: "p1", kind: "ask-agent", state: "working",
    agentSid: SID, promptMarker: "m1" } as unknown as InboundTask;
  const store = failingStore([t], commits);
  // Each pause between tries takes its time on this clock, as it does in the service.
  let clock = 1_000_000;
  const ex = new Executor({ store: store as never, trust: { byId: () => null } as never, journal: { append: async () => undefined } as never,
    grants: new GrantBook(), now: () => clock, reviewAnswers: () => false, files: {} as never,
    host: { sessions: () => [], send: async () => ({ outcome: "sent", requestId: "" }), confirmed: async () => true,
      readTurn: async () => ({ found: true, text: "odpowiedź" }), onTurnEnd: () => () => undefined,
      sleep: async (ms: number) => { clock += ms; } } as never });
  await ex.onTurnEnd(SID, false);
  await until(() => store.getInbound(t.id)!.state !== "working");
  const after = store.getInbound(t.id)!;
  assert.equal(commits.n, 6);
  assert.deepEqual([after.state, after.reason], ["failed", "error"]);
});

test("a start that failed once is not remembered: once the cause is gone the core and the flow start without a restart", async () => {
  const base = mkdtempSync(join(tmpdir(), "mp-init-"));
  const dir = join(base, "multiplayer");
  try {
    // A plain file where the directory should be: the start fails.
    writeFileSync(dir, "x");
    const core = new MultiplayerCore({ dir, peerPort: null, sandbox: true, keyPolicy: "file-ok", version: "0", tickMs: 0 });
    const flow = new MultiplayerFlow(core, new FakeFlowHost(), { tapMs: 0 });
    await assert.rejects(core.init());
    await assert.rejects(flow.start());
    rmSync(dir);
    await core.init();
    await flow.start();
    assert.ok(core.store.listInbound(), "the core is built");
    assert.ok(flow.exec, "the flow is built");
    flow.stop();
  } finally { rmSync(base, { recursive: true, force: true }); }
});

test("owed pairing messages: passes never overlap and a refused message waits longer after each failure", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n);
  try {
    let reached = 0;
    r.rig.serve("n", "s").mutateResponse = () => { reached++; return { status: 401, headers: { "content-type": "application/json" }, body: Buffer.from("{\"error\":\"clock-skew\"}") }; };
    const inv = await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    assert.equal(inv.status, 200);
    assert.equal(typeof peerAt(n, s).owedInviteUntil, "number");
    const tickExtras = () => (n.core as unknown as { tickExtras(): Promise<void> }).tickExtras();
    // Five timer ticks while one pass waits on the network: one send.
    reached = 0;
    await Promise.all([tickExtras(), tickExtras(), tickExtras(), tickExtras(), tickExtras()]);
    assert.equal(reached, 1, "overlapping passes join the one on the way");
    // Ten seconds of ticks: the pause doubles after each refusal (2 s, then 4 s).
    reached = 0;
    for (let i = 0; i < 10; i++) { r.clock.advance(1_000); await tickExtras(); }
    assert.equal(reached, 2, `sends in 10 s: ${reached}`);
    // Still owed, and it lands once the other Mac takes it.
    assert.equal(typeof peerAt(n, s).owedInviteUntil, "number");
    r.rig.serve("n", "s").mutateResponse = null;
    r.clock.advance(10_000);
    await tickExtras();
    assert.equal(peerAt(n, s).owedInviteUntil ?? null, null);
    assert.equal(owedPauses(n.core), 0, "a message that landed keeps no pause");
    // Sam's side remembered far fewer nonces than one per second.
    const file = JSON.parse(readFileSync(join(s.dir, "nonces.json"), "utf8")) as { byKey: Record<string, unknown[]> };
    assert.ok(Object.values(file.byKey).reduce((x, l) => x + l.length, 0) <= 6);
  } finally { await apiN.close(); await r.close(); }
});

test("owed pairing messages: a debt that expires keeps no pause behind", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n);
  try {
    r.rig.serve("n", "s").mutateResponse = () => ({ status: 401, headers: { "content-type": "application/json" }, body: Buffer.from("{\"error\":\"clock-skew\"}") });
    const inv = await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    assert.equal(inv.status, 200);
    const tickExtras = () => (n.core as unknown as { tickExtras(): Promise<void> }).tickExtras();
    r.clock.advance(1_000);
    await tickExtras();
    assert.equal(owedPauses(n.core), 1, "a refused message waits");
    r.clock.advance(OUTBOX_TTL_MS + 1_000);
    await tickExtras();
    assert.equal(peerAt(n, s).owedInviteUntil ?? null, null);
    assert.equal(owedPauses(n.core), 0);
  } finally { await apiN.close(); await r.close(); }
});
