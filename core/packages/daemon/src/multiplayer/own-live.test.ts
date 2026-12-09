/** Multiplayer stage 1c, the controlling Mac's view of one own-prompt: what Stop does to it on both sides, and the
 *  recorded run of `outbox/{id}` and `outbox/{id}/live` that the app's live view model is built from
 *  (`testing/recordings/own-live.json`, replayed by `OwnLiveTests` in the app). In-process instances with real HTTP,
 *  a fake clock and a stand-in host; the routes are the local routes of the app (`own/*`, `outbox/*`).
 *
 *  Regenerate the recording after a deliberate change of the routes: `MP_RECORD=1` and this file alone. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { LocalRoutes } from "./local-routes";
import { MultiplayerCore } from "./core";
import { MultiplayerFlow } from "./flow";
import { MultiplayerStore } from "./store";
import { listenLocal } from "./testing/harness";
import { delivered, HUMAN, pairNodes, pump, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { blockFile } from "./testing/people";
import { mintHumanApproval } from "./trust-store";
import { EXEC_CONFIRM_GRACE_MS } from "./constants";

const LOGINS = { d: "a@example.test" };
const SID_D = "dddddddd-4444-4444-8444-444444444444";
const TIMINGS = { hbMs: 200, silenceMs: 3000, reconnectMs: 30 };
const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;

interface Api { call(method: string, path: string, body?: unknown): Promise<{ status: number; json: any }>; close(): Promise<void> }

async function routesOf(r: FlowRig, node: FlowNode): Promise<Api> {
  const routes = new LocalRoutes(node.core, r.clock.now);
  node.flow.install(routes);
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...HUMAN } as PeerInfo)); });
  const port = await listenLocal(srv);
  const call = (method: string, path: string, body?: unknown) => new Promise<{ status: number; json: any }>((resolve, reject) => {
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path: `/api/multiplayer/${path}`, agent: false,
      headers: { "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}) } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { let json: any = null; try { json = JSON.parse(Buffer.concat(c).toString("utf8")); } catch { /* none */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
  return { call, close: () => new Promise((res) => { srv.closeAllConnections?.(); srv.close(() => res()); }) };
}

/** a and d are two Macs of one person: role own on d for a, switch on, one Claude Code session on d. */
async function ownRig(): Promise<FlowRig> {
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS, liveTimings: TIMINGS });
  const { a, d } = r.n;
  await pairNodes(r, a, d);
  await grantOwn(r, d, a);
  d.core.store.setConfig({ ownControl: true });
  d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
  await Promise.all([d.core.trust.flush(), d.core.store.flush()]);
  return r;
}

async function grantOwn(r: FlowRig, d: FlowNode, a: FlowNode): Promise<void> {
  const pa = peerAt(d, a);
  await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
}

async function until<T>(fn: () => T | null | undefined | false | Promise<T | null | undefined | false>, label: string, ms = 4000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) assert.fail(`timeout: ${label}`);
    await new Promise((res) => setTimeout(res, 10));
  }
}

/** The app's way: one `own/preview`, then `own/send` with its token; the task once d's agent works on it. */
async function sendOwn(r: FlowRig, api: Api, text: string, opts: { known?: boolean } = {}): Promise<{ id: string; inId: string }> {
  const { a, d } = r.n;
  const pd = peerAt(a, d);
  const pv = await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text });
  assert.equal(pv.status, 200, JSON.stringify(pv.json));
  const sent = await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken });
  assert.equal(sent.status, 200, JSON.stringify(sent.json));
  const id = sent.json.task.id as string;
  await delivered(a, id);
  await settle(a, d);
  const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === id)!;
  assert.equal(inbound.kind, "own-prompt");
  assert.equal(inbound.state, "working");
  if (opts.known !== false) {
    // The sender learns "working" from its next read of the task there.
    r.clock.advance(15_000);
    await a.core.tick();
    await settle(a, d);
    assert.equal(a.core.store.getOutbound(id)!.state, "working");
  }
  return { id, inId: inbound.id };
}

/** An own-prompt accepted on d while its terminal is busy: the first hand-off is refused as busy and the next try
 *  waits for `release` (the terminal frees up). */
async function acceptBusy(r: FlowRig, api: Api, text: string): Promise<{ id: string; inId: string; release(): void }> {
  const { a, d } = r.n;
  let release: () => void = () => {};
  const gate = new Promise<void>((res) => { release = res; });
  const sleep = Object.getPrototypeOf(d.host).sleep.bind(d.host) as () => Promise<void>;
  d.host.sleep = async () => { await gate; await sleep(); };
  d.host.refuse = ["busy"];
  const pv = await api.call("POST", "own/preview", { to: peerAt(a, d).peerId, sid: SID_D, text });
  assert.equal(pv.status, 200, JSON.stringify(pv.json));
  const sent = await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken });
  assert.equal(sent.status, 200, JSON.stringify(sent.json));
  await delivered(a, sent.json.task.id);
  const t = await until(() => d.core.store.listInbound().find((x) => x.senderTaskId === sent.json.task.id && x.state === "allowed"), "allowed at d");
  await until(() => d.host.sends.some((x) => x.result.outcome === "refused" && x.text.includes(text)), "first hand-off refused as busy");
  return { id: sent.json.task.id, inId: t.id, release };
}

/** How many times this text went into the session (a refused send typed nothing). */
const typedIn = (d: FlowNode, text: string) => d.host.sends.filter((x) => x.result.outcome !== "refused" && x.text.includes(text)).length;

/** The node's service started again on its directory (a restart): the same host stands for its sessions. */
async function restartNode(r: FlowRig, node: FlowNode): Promise<void> {
  const names = Object.keys(r.n);
  const core = new MultiplayerCore({ dir: node.dir, peerPort: 0, sandbox: true, version: "0.0.0-test", now: r.clock.now, tickMs: 0,
    liveView: true, liveTimings: TIMINGS, beta: false, agentRequests: false, connect: (addr) => {
      const to = names.find((x) => r.n[x].address === addr);
      return { protocol: "http:", host: "127.0.0.1", port: to ? r.rig.serve(node.name, to).port : 1 };
    } });
  await core.init();
  await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: node.address, displayName: node.name.toUpperCase(), selfLogin: node.login });
  const flow = new MultiplayerFlow(core, node.host, { now: r.clock.now, tapMs: 0 });
  node.host.grants = flow.grants;
  await flow.start();
  Object.assign(node, { core, flow });
}

/** Sender and recipient ticks until the sender's task carries a final stop outcome (or a terminal state). */
async function settleStop(r: FlowRig, api: Api, id: string): Promise<{ state: string; stop: string | null; side: any }> {
  const { a, d } = r.n;
  for (let i = 0; i < 12; i++) {
    const t = (await api.call("GET", `outbox/${id}`)).json.task;
    if (t.stop !== "interrupt-requested" && t.stop !== "cancel-requested" && t.state !== "canceling" && t.state !== "working") return t;
    r.clock.advance(15_000);
    await a.core.tick();
    await settle(a, d);
  }
  return (await api.call("GET", `outbox/${id}`)).json.task;
}

test("stop covers an own-prompt from another Mac of ours: the sender's cancel interrupts the turn there; the role or the switch going off mid-turn interrupts it there at once and the sender reads it as declined; the target's Stop interrupts it and reaches the sender as declined", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const apiD = await routesOf(r, d);
  try {
    const pd = peerAt(a, d), pa = peerAt(d, a);

    // 1. The sender's cancel of a working own-prompt: asked first, "stopped" only once d confirmed the interrupt.
    const t1 = await sendOwn(r, api, "long job one");
    const c1 = await api.call("POST", `outbox/${t1.id}/cancel`, {});
    assert.equal(c1.status, 200);
    assert.equal(c1.json.task.stop, "interrupt-requested");
    const e1 = await settleStop(r, api, t1.id);
    assert.deepEqual([e1.state, e1.stop], ["canceled", "interrupt-confirmed"]);
    assert.deepEqual(d.host.interrupts, [SID_D], "Esc to that session");
    assert.equal(d.core.store.getInbound(t1.inId)!.state, "canceled");

    // 1b. The same cancel before the sender has read "working" (it still says delivered): asked as a cancel, and the
    //     turn there is interrupted all the same; the outcome is the interrupt's.
    const t1b = await sendOwn(r, api, "long job one b", { known: false });
    const c1b = await api.call("POST", `outbox/${t1b.id}/cancel`, {});
    assert.equal(c1b.status, 200);
    assert.equal(c1b.json.task.stop, "cancel-requested");
    const e1b = await settleStop(r, api, t1b.id);
    assert.deepEqual(d.host.interrupts, [SID_D, SID_D], "Esc to that session");
    assert.deepEqual([e1b.state, e1b.stop], ["canceled", "interrupt-confirmed"]);

    // 2. The role goes off on d while the turn runs: the agent list says own-off at once and the turn there is
    //    interrupted (Esc); the sender reads it as declined "Stopped by D", and a cancel after that is late.
    const t2 = await sendOwn(r, api, "long job two");
    assert.equal((await apiD.call("POST", "peers/own", { peerId: pa.peerId, on: false })).status, 200);
    const list = await api.call("GET", `own/${pd.peerId}/agents`);
    assert.deepEqual([list.status, list.json.error], [403, "own-off"]);
    await d.core.lowering;
    assert.equal(d.core.store.getInbound(t2.inId)!.state, "declined", "dropping the role stops the turn");
    assert.equal(d.host.interrupts.length, 3, "Esc to that session");
    await pump(r, a);
    const e2 = (await api.call("GET", `outbox/${t2.id}`)).json.task;
    assert.deepEqual([e2.state, e2.stop, e2.side?.reason], ["declined", "interrupt-confirmed", "Stopped by D"]);
    assert.equal((await api.call("POST", `outbox/${t2.id}/cancel`, {})).status, 409, "a cancel after the end is late");

    // 3. The switch goes off on d while the turn runs: the same.
    await grantOwn(r, d, a);
    const t3 = await sendOwn(r, api, "long job three");
    assert.equal((await apiD.call("POST", "settings", { ownControl: false })).status, 200);
    assert.equal((await api.call("GET", `own/${pd.peerId}/agents`)).json.error, "own-off");
    await d.core.lowering;
    assert.equal(d.core.store.getInbound(t3.inId)!.state, "declined", "turning the switch off stops the turn");
    assert.equal(d.host.interrupts.length, 4);
    await pump(r, a);
    const e3 = (await api.call("GET", `outbox/${t3.id}`)).json.task;
    assert.deepEqual([e3.state, e3.stop], ["declined", "interrupt-confirmed"], "the switch stops the turn");

    // 4. The role off mid-turn, then the agent still replies: nothing of that reply reaches the sender.
    d.core.store.setConfig({ ownControl: true });
    const t4 = await sendOwn(r, api, "long job four");
    assert.equal((await apiD.call("POST", "peers/own", { peerId: pa.peerId, on: false })).status, 200);
    await d.core.lowering;
    d.host.reply(SID_D, "Done with four.");
    d.host.stop(SID_D);
    await settle(d);
    await pump(r, a);
    const e4 = (await api.call("GET", `outbox/${t4.id}`)).json.task;
    assert.deepEqual([e4.state, e4.answer?.text ?? null], ["declined", null], "the reply after the role went off is not taken");
    assert.equal(d.host.interrupts.length, 5);

    // 5. Stop on d (its human, `inbox/{id}/stop`): the turn is interrupted there and the sender reads the task as
    //    declined with the reason "Stopped by <d>", never as canceled; the stop it reads is the confirmed interrupt.
    await grantOwn(r, d, a);
    const t5 = await sendOwn(r, api, "long job five");
    const s5 = await apiD.call("POST", `inbox/${t5.inId}/stop`, {});
    assert.equal(s5.status, 200);
    assert.deepEqual([s5.json.state, s5.json.interrupted], ["declined", true]);
    assert.equal(d.host.interrupts.length, 6);
    await pump(r, a);
    const e5 = (await api.call("GET", `outbox/${t5.id}`)).json.task;
    assert.deepEqual([e5.state, e5.stop, e5.side?.label, e5.side?.reason], ["declined", "interrupt-confirmed", "Declined", "Stopped by D"]);
    // Once ended, a cancel from the sender is 409 finished.
    assert.deepEqual([(await api.call("POST", `outbox/${t5.id}/cancel`, {})).status], [409]);
  } finally { await api.close(); await apiD.close(); await r.close(); }
});

test("target Mac: inbox/{id}/stop covers an own-prompt, also one accepted and not typed in yet (never typed in after it, also once the terminal is free and after a restart); the switch going off interrupts the running turn and drops an accepted prompt; the trail follows the turn", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const apiD = await routesOf(r, d);
  try {
    // 1. A running own-prompt carries the trail; its card on d names the kind and the controlling Mac.
    const t1 = await sendOwn(r, api, "long job one");
    const trail = d.flow.controlOf(SID_D);
    assert.deepEqual([trail?.byName, trail?.taskId], ["A", t1.inId], "trail while the turn runs");
    const card = (await apiD.call("GET", `inbox/${t1.inId}`)).json.card;
    assert.deepEqual([card.kind, card.state, card.peerId, card.quote], ["own-prompt", "working", peerAt(d, a).peerId, "long job one"]);

    // 2. The switch off mid-turn, no stop: the turn is interrupted (Esc), the trail ends, the late reply is not taken.
    assert.equal((await apiD.call("POST", "settings", { ownControl: false })).status, 200);
    await d.core.lowering;
    assert.equal(d.core.store.getInbound(t1.inId)!.state, "declined", "the switch stops the turn");
    assert.deepEqual(d.host.interrupts, [SID_D], "Esc from the switch");
    assert.equal(d.flow.controlOf(SID_D), null, "the trail ends with the stop");
    d.host.reply(SID_D, "Done with one.");
    d.host.stop(SID_D);
    await settle(d);
    assert.equal(d.core.store.getInbound(t1.inId)!.state, "declined");
    await pump(r, a);
    assert.equal((await api.call("GET", `outbox/${t1.id}`)).json.task.answer?.text ?? null, null, "no answer after the switch went off");

    // 3. inbox/{id}/stop on a working own-prompt: interrupted there, declined "Stopped by D", the trail ends.
    d.core.store.setConfig({ ownControl: true });
    const t2 = await sendOwn(r, api, "long job two");
    const s2 = await apiD.call("POST", `inbox/${t2.inId}/stop`, {});
    assert.equal(s2.status, 200);
    assert.deepEqual([s2.json.state, s2.json.interrupted, s2.json.reached], ["declined", true, true]);
    assert.deepEqual(d.host.interrupts, [SID_D, SID_D]);
    assert.equal(d.flow.controlOf(SID_D), null, "the trail ends with the stop");
    assert.equal((await apiD.call("POST", `inbox/${t2.inId}/stop`, {})).status, 409, "a stop after the end is late");

    // 4. Accepted, not typed in yet (its terminal is busy): the trail is there, and the switch going off drops the
    //    prompt: it is never typed in once free, nothing reached the session so no Esc, and a stop after it is late.
    const t3 = await acceptBusy(r, api, "long job three");
    assert.equal(d.flow.controlOf(SID_D)?.taskId, t3.inId, "the trail shows from the accepted prompt on");
    assert.equal((await apiD.call("POST", "settings", { ownControl: false })).status, 200);
    await d.core.lowering;
    t3.release();
    await settle(d);
    assert.equal(d.core.store.getInbound(t3.inId)!.state, "declined", "the switch drops an accepted prompt");
    assert.equal(typedIn(d, "long job three"), 0);
    assert.equal(d.host.interrupts.length, 2, "no Esc: nothing reached the session");
    const s3b = await apiD.call("POST", `inbox/${t3.inId}/stop`, {});
    assert.equal(s3b.status, 409, "a stop after the end is late");
    d.core.store.setConfig({ ownControl: true });

    // 5. Accepted, not typed in yet: the stop covers it. Nothing reached the session, so it is confirmed at once and
    //    without Esc; the trail ends; the prompt is never typed in once the terminal is free; the controlling Mac
    //    reads Declined "Stopped by D" with the confirmed interrupt.
    const t5 = await acceptBusy(r, api, "long job five");
    const s5 = await apiD.call("POST", `inbox/${t5.inId}/stop`, {});
    assert.deepEqual([s5.status, s5.json.state, s5.json.interrupted, s5.json.reached], [200, "declined", true, false]);
    assert.equal(d.host.interrupts.length, 2, "no Esc: nothing reached the session");
    assert.equal(d.flow.controlOf(SID_D), null, "the trail ends with the stop");
    const c5 = (await apiD.call("GET", `inbox/${t5.inId}`)).json.card;
    assert.deepEqual([c5.state, c5.reason, c5.stop, c5.declineText], ["declined", "stopped", "confirmed", "Stopped by D"]);
    t5.release();
    await settle(d);
    assert.equal(typedIn(d, "long job five"), 0, "the terminal is free again: the stopped prompt is not typed in");
    await pump(r, a);
    const e5 = (await api.call("GET", `outbox/${t5.id}`)).json.task;
    assert.deepEqual([e5.state, e5.stop, e5.side?.reason], ["declined", "interrupt-confirmed", "Stopped by D"]);

    // 6. Two stops at once of one accepted prompt: one outcome, no Esc, never typed in.
    const t6 = await acceptBusy(r, api, "long job six");
    const both = await Promise.all([apiD.call("POST", `inbox/${t6.inId}/stop`, {}), apiD.call("POST", `inbox/${t6.inId}/stop`, {})]);
    assert.ok(both.some((x) => x.status === 200), JSON.stringify(both.map((x) => x.json)));
    for (const x of both) {
      if (x.status === 200) assert.deepEqual([x.json.state, x.json.interrupted], ["declined", true]);
      else assert.deepEqual([x.status, x.json.error], [409, "state-changed"], "the second arrived after the end");
    }
    t6.release();
    await settle(d);
    assert.equal(typedIn(d, "long job six"), 0);
    assert.equal(d.host.interrupts.length, 2);
    assert.deepEqual([d.core.store.getInbound(t6.inId)!.reason, d.core.store.getInbound(t6.inId)!.declineText], ["stopped", "Stopped by D"]);

    // 7. The stop of an accepted prompt cannot be written (503 not-saved): it holds at once, so the free terminal
    //    gets nothing; the controlling Mac never reads "Stopped" for it. The service then ends before a retry saved
    //    it: after the restart the prompt is failed (it was accepted on disk) and still never typed in, while the
    //    stop saved before the restart (5) stays as it was.
    const t7 = await acceptBusy(r, api, "long job seven");
    await d.core.store.flush();
    const held = blockFile(d, "inbox.json");
    const s7 = await apiD.call("POST", `inbox/${t7.inId}/stop`, {});
    assert.deepEqual([s7.status, s7.json.error], [503, "not-saved"]);
    assert.equal(d.core.store.getInbound(t7.inId)!.state, "declined", "the stop holds in the process");
    t7.release();
    await settle(d);
    assert.equal(typedIn(d, "long job seven"), 0, "a stop not saved yet still holds the prompt back");
    await pump(r, a);
    assert.notEqual((await api.call("GET", `outbox/${t7.id}`)).json.task.side?.reason, "Stopped by D", "not on disk: not read as stopped");
    d.flow.stop();
    await d.core.close().catch(() => undefined);
    held.unblock();
    const disk = new MultiplayerStore(d.dir);
    await disk.load();
    assert.equal(disk.getInbound(t7.inId)!.state, "allowed", "the stop never reached the disk");
    const sendsBefore = d.host.sends.length;
    await restartNode(r, d);
    await settle(d);
    assert.deepEqual([d.core.store.getInbound(t7.inId)!.state, d.core.store.getInbound(t7.inId)!.reason], ["failed", "recipient-restarted"]);
    assert.deepEqual([d.core.store.getInbound(t5.inId)!.state, d.core.store.getInbound(t5.inId)!.declineText], ["declined", "Stopped by D"]);
    assert.equal(d.host.sends.length, sendsBefore, "nothing is typed in after the restart");
    assert.equal(typedIn(d, "long job five") + typedIn(d, "long job seven"), 0);
    assert.equal(d.flow.controlOf(SID_D), null);
  } finally { await api.close(); await apiD.close(); await r.close(); }
});

// ── the recording ──

function recordingPath(): string {
  const root = process.env.MC_DAEMON_ROOT;
  assert.ok(root, "MC_DAEMON_ROOT missing (run through npm run test:daemon)");
  return join(root, "src/multiplayer/testing/recordings/own-live.json");
}

/** Fields that differ between runs (random ids, the pair id) are replaced by stable stand-ins. */
function stable(v: unknown, ids: Map<string, string>): unknown {
  if (typeof v === "string") {
    return v.replace(/\b(mpo|mpt|peer)_[A-Za-z0-9_-]+/g, (m) => {
      if (!ids.has(m)) ids.set(m, `${m.split("_")[0]}_${String(ids.size + 1).padStart(24, "0")}`);
      return ids.get(m)!;
    });
  }
  if (Array.isArray(v)) return v.map((x) => stable(x, ids));
  if (v && typeof v === "object") return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, stable(x, ids)]));
  return v;
}

/** `own/preview` + `own/send`, delivered to d (no assumption about what d does with it). */
async function sendRaw(r: FlowRig, api: Api, text: string): Promise<string> {
  const { a, d } = r.n;
  const pv = await api.call("POST", "own/preview", { to: peerAt(a, d).peerId, sid: SID_D, text });
  assert.equal(pv.status, 200, JSON.stringify(pv.json));
  const sent = await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken });
  assert.equal(sent.status, 200, JSON.stringify(sent.json));
  await delivered(a, sent.json.task.id);
  return sent.json.task.id as string;
}

test("target Mac, a send its hook does not confirm in time: a turn that ended while the executor waited for its second look is answered at once; a failure lost by the disk before a restart still reads not-confirmed and is never typed again", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const sleep = Object.getPrototypeOf(d.host).sleep.bind(d.host) as () => Promise<void>;
  try {
    // 1. The hook stays silent; the prompt is in the transcript, the agent answers and its turn ends before the look.
    d.host.confirm = false;
    d.host.sleep = async (ms?: number) => {
      if ((ms ?? 0) >= EXEC_CONFIRM_GRACE_MS) { d.host.reply(SID_D, "Done, typed late."); d.host.stop(SID_D); }
      await sleep();
    };
    const id1 = await sendRaw(r, api, "late hook one");
    await settle(a, d);
    const t1 = await until(() => d.core.store.listInbound().find((x) => x.senderTaskId === id1 && x.state === "answered"), "answered at d");
    assert.equal(t1.answer?.text, "Done, typed late.");
    assert.equal(typedIn(d, "late hook one"), 1);
    await pump(r, a);
    assert.deepEqual([a.core.store.getOutbound(id1)!.state, a.core.store.getOutbound(id1)!.answer?.text], ["answered", "Done, typed late."]);

    // 2. Never confirmed and never in the transcript; the write of `failed` is lost; the service restarts.
    let release: () => void = () => {};
    const gate = new Promise<void>((res) => { release = res; });
    d.host.typing = "never";
    d.host.sleep = async (ms?: number) => { if ((ms ?? 0) >= EXEC_CONFIRM_GRACE_MS) await gate; await sleep(); };
    const id2 = await sendRaw(r, api, "never typed two");
    const t2 = await until(() => d.core.store.listInbound().find((x) => x.senderTaskId === id2 && x.state === "allowed" && x.handedOffAt), "handed off at d");
    await d.core.store.flush();
    const held = blockFile(d, "inbox.json");
    release();
    await settle(d);
    assert.deepEqual([d.core.store.getInbound(t2.id)!.state, d.core.store.getInbound(t2.id)!.reason], ["failed", "not-confirmed"]);
    d.flow.stop();
    await d.core.close().catch(() => undefined);
    held.unblock();
    const disk = new MultiplayerStore(d.dir);
    await disk.load();
    assert.equal(disk.getInbound(t2.id)!.state, "allowed", "the failure never reached the disk");
    const sendsBefore = d.host.sends.length;
    await restartNode(r, d);
    await settle(d);
    assert.deepEqual([d.core.store.getInbound(t2.id)!.state, d.core.store.getInbound(t2.id)!.reason], ["failed", "not-confirmed"]);
    assert.equal(d.host.sends.length, sendsBefore, "nothing is typed in after the restart");
    assert.equal(typedIn(d, "never typed two"), 1);
    await pump(r, a);
    assert.deepEqual([a.core.store.getOutbound(id2)!.state, a.core.store.getOutbound(id2)!.failReason], ["failed", "not-confirmed"]);
  } finally { await api.close(); await r.close(); }
});

test("recording: one own-prompt watched live on the controlling Mac (steps, a failed step, agent text, a long step, the answer) through outbox/{id} and outbox/{id}/live", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const frames: { at: number; task: unknown; live: unknown }[] = [];
  let after = 0;
  const t0 = r.clock.now();
  /** One frame as the app reads it: the task, then the live events after the last seen one. */
  const frame = async () => {
    const task = (await api.call("GET", `outbox/${id}`)).json;
    const live = (await api.call("GET", `outbox/${id}/live?after=${after}`)).json;
    after = live.lastSeq ?? after;
    frames.push({ at: r.clock.now() - t0, task, live });
  };
  let id = "";
  try {
    const pd = peerAt(a, d);
    const pv = await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text: "Deploy the staging branch and tell me the URL" });
    const sent = await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken });
    id = sent.json.task.id;
    await frame();
    await delivered(a, id);
    await settle(a, d);
    await until(() => d.core.hub!.openStreams === 1, "a subscribed");
    const seq = async (n: number) => until(() => (a.core.watcher!.view(id)?.lastSeq ?? 0) >= n, `seq ${n}`);
    await seq(1);
    await frame();
    d.host.tool(SID_D, "Read", { file_path: "/Users/nobody/work/northwind-api/deploy.yaml" }, { text: "spec" });
    d.host.tool(SID_D, "Bash", { command: "npm run build" }, { text: "ok" });
    r.clock.advance(1000);
    await d.flow.liveTick();
    await seq(5);
    await frame();
    d.host.tool(SID_D, "Bash", { command: "git push origin staging" }, { text: "rejected", error: true });
    d.host.reply(SID_D, "The push was rejected; I will rebase on the remote branch first.");
    r.clock.advance(1000);
    await d.flow.liveTick();
    await seq(8);
    await frame();
    d.host.tool(SID_D, "Bash", { command: "npx wrangler deploy --env staging --var RELEASE_CHANNEL:staging-preview-2026" }, { text: "ok" });
    r.clock.advance(1000);
    await d.flow.liveTick();
    await seq(10);
    await frame();
    d.host.reply(SID_D, "Deployed. Staging is at https://staging.example.test");
    r.clock.advance(1000);
    await d.flow.liveTick();
    d.host.stop(SID_D);
    await settle(d);
    await until(() => a.core.watcher!.view(id)!.live === "ended", "ended at a");
    // Both ends of the stream are closed before the clock moves on, so the last contact stays the last event's.
    await until(() => d.core.hub!.openStreams === 0, "stream closed at d");
    await until(() => (a.core.watcher as unknown as { w: Map<string, { ctrl: unknown }> }).w.get(id)?.ctrl === null, "stream closed at a");
    await pump(r, a);
    await frame();
    assert.equal(frames.at(-1)!.task && (frames.at(-1)!.task as any).task.state, "answered");
  } finally { await api.close(); await r.close(); }

  const rec = stable({ note: "Recorded by own-live.test.ts from the real local routes; regenerate with MP_RECORD=1.", frames }, new Map());
  const text = JSON.stringify(rec, null, 2) + "\n";
  if (process.env.MP_RECORD === "1") writeFileSync(recordingPath(), text);
  assert.equal(text, readFileSync(recordingPath(), "utf8"), "the routes answer differently from testing/recordings/own-live.json");
});
