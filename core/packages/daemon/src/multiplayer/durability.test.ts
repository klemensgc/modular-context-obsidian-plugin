/** Multiplayer service: lowering trust is durable before it is reported as saved, state frames apply in order (the last
 *  intent wins), a stop request is reported apart from its confirmation for the turn, and a request that waited past its
 *  decision window expires and never runs later. In-process instances with real HTTP, a fake clock and a stand-in host. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { DECIDE_MS, OUTBOX_TTL_MS } from "./constants";
import { PersistError } from "./fsx";
import { MultiplayerCore } from "./core";
import { LocalRoutes } from "./local-routes";
import { MultiplayerStore } from "./store";
import { FileTrustStore, mintHumanApproval } from "./trust-store";
import { KeySigner } from "./signer";
import { PeerClient } from "./peer-client";
import { FakeClock, listenLocal } from "./testing/harness";
import { delivered, HUMAN, pairNodes, pump, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { appJwk, blockFile, localApi, restartCore, startPeopleRig, type Api as PeopleApi, type PeopleRig } from "./testing/people";
import { rmTemp } from "../testing/rm-temp";

const LOGINS = { d: "a@example.test" };
const SID_D = "dddddddd-4444-4444-8444-444444444444";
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

/** a and d are two Macs of one person (role own on d for a, switch on); b is another person paired with d. */
async function ownRig(): Promise<FlowRig> {
  const r = await startFlowRig(["a", "d", "b"], undefined, { logins: LOGINS });
  const { a, d, b } = r.n;
  await pairNodes(r, a, d);
  await pairNodes(r, b, d);
  const pa = peerAt(d, a);
  await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
  d.core.store.setConfig({ ownControl: true });
  d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
  await Promise.all([d.core.trust.flush(), d.core.store.flush()]);
  return r;
}

test("lowering trust: a failed disk write is never reported as saved, the refusal holds at once, a retry saves and a restart keeps it", async () => {
  const r = await ownRig();
  const { a, d, b } = r.n;
  const api = await routesOf(r, d);
  try {
    const pa = peerAt(d, a), pb = peerAt(d, b);
    chmodSync(d.dir, 0o500);
    const own = await api.call("POST", "peers/own", { peerId: pa.peerId, on: false });
    const cfg = await api.call("POST", "settings", { ownControl: false, acceptRequests: false });
    const rm = await api.call("POST", "peers/remove", { peerId: pb.peerId });
    for (const [name, res] of [["peers/own", own], ["settings", cfg], ["peers/remove", rm]] as const) {
      assert.notEqual(res.status, 200, `${name} must not report a save that did not happen`);
      assert.equal(res.json?.error, "not-saved", `${name}: concrete error class`);
      assert.equal(typeof res.json?.cause, "string", `${name}: cause class`);
    }
    // The refusal already holds in the running process.
    assert.equal(d.core.ownRoleValid(d.core.trust.byId(pa.peerId)!), false);
    assert.equal(d.core.ownControlOn, false);
    assert.equal(d.core.store.config().acceptRequests, false);
    assert.equal(d.core.trust.byId(pb.peerId), null);

    chmodSync(d.dir, 0o700);
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, on: false })).status, 200);
    assert.equal((await api.call("POST", "settings", { ownControl: false, acceptRequests: false })).status, 200);
    assert.equal((await api.call("POST", "peers/remove", { peerId: pb.peerId })).status, 200, "a retry of a removal that is already in memory saves it");

    // Restart: what was reported as saved is what the node reads back.
    const trust = new FileTrustStore(d.dir, r.clock.now);
    await trust.load();
    const store = new MultiplayerStore(d.dir, r.clock.now);
    await store.load();
    assert.equal(trust.byId(pa.peerId)?.role ?? "person", "person");
    assert.equal(trust.byId(pb.peerId), null);
    assert.equal(store.config().ownControl, false);
    assert.equal(store.config().acceptRequests, false);
  } finally { chmodSync(d.dir, 0o700); await api.close(); await r.close(); }
});

test("pausing a pair: a failed disk write answers not-saved, the pause holds at once, a retry saves and a restart keeps it paused", async () => {
  const r = await ownRig();
  const { d, b } = r.n;
  const api = await routesOf(r, d);
  try {
    const pb = peerAt(d, b);
    chmodSync(d.dir, 0o500);
    const res = await api.call("POST", "peers/pause", { peerId: pb.peerId });
    assert.equal(res.status, 503);
    assert.equal(res.json?.error, "not-saved");
    assert.equal(d.core.trust.byId(pb.peerId)?.state, "paused", "the pause holds in the running process");
    chmodSync(d.dir, 0o700);
    assert.equal((await api.call("POST", "peers/pause", { peerId: pb.peerId })).status, 200, "a retry saves the pause");
    const trust = new FileTrustStore(d.dir, r.clock.now);
    await trust.load();
    assert.equal(trust.byId(pb.peerId)?.state, "paused");
  } finally { chmodSync(d.dir, 0o700); await api.close(); await r.close(); }
});

test("state frames apply in order: a fast on → off while the entrance is slow to open ends off, closed and stopped", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-order-"));
  const clock = new FakeClock();
  const core = new MultiplayerCore({ dir: join(root, "multiplayer"), peerPort: 0, sandbox: true, version: "0.0.0-test", now: clock.now, tickMs: 3_600_000 });
  try {
    await core.init();
    const open = core.gate.open.bind(core.gate);
    core.gate.open = async (addr) => { await new Promise((res) => setTimeout(res, 60)); return open(addr); };
    let enabledEvents = 0;
    core.events.onEnabled = () => { enabledEvents++; };
    const frame = (n: number, enabled: boolean) => ({ t: "multiplayer.state", v: 1, n, enabled, selfAddress: "https://x.example.ts.net:8443", displayName: "X" });
    const on = core.acceptFrame(frame(1, true));
    const off = core.acceptFrame(frame(2, false));
    await Promise.all([on, off]);
    await new Promise((res) => setTimeout(res, 100));
    assert.equal(core.enabled, false, "status off");
    assert.notEqual(core.gateStatus, "listening", "entrance closed");
    assert.equal(core.runner.running, false, "sender queue stopped");
    assert.equal(enabledEvents <= 1, true);
  } finally { await core.close(); rmTemp(root); }
});

test("stop: cancel in the queue, interrupt requested, confirmed for the turn, or not confirmed when the host is lost; the session stays", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  try {
    const pd = peerAt(a, d);
    const sendOwn = async (text: string) => {
      const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: SID_D },
        mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
      await delivered(a, t.id);
      await settle(a, d);
      return t.id;
    };
    const stopOf = async (id: string) => (await api.call("GET", `outbox/${id}`)).json.task.stop;
    const finish = async (id: string) => {
      for (let i = 0; i < 10; i++) { r.clock.advance(15_000); await a.core.tick(); await settle(a, d); }
      return stopOf(id);
    };

    // 1. A working turn, interrupt confirmed by the host for that session.
    const t1 = await sendOwn("long job");
    const in1 = d.core.store.listInbound().find((x) => x.senderTaskId === t1)!;
    assert.equal(in1.state, "working");
    r.clock.advance(15_000); await a.core.tick();
    assert.equal(a.core.store.getOutbound(t1)!.state, "working");
    const c1 = await api.call("POST", `outbox/${t1}/cancel`, {});
    assert.equal(c1.status, 200);
    assert.equal(c1.json.task.stop, "interrupt-requested", "asked, not confirmed yet");
    assert.equal(await finish(t1), "interrupt-confirmed");
    assert.deepEqual(d.host.interrupts, [SID_D]);
    assert.ok(d.host.sessions().some((s) => s.sid === SID_D), "ending the task does not close the session");

    // 2. The host cannot interrupt (lost): canceled, but no confirmation.
    d.host.interrupt = async () => false;
    const t2 = await sendOwn("second long job");
    assert.equal(d.core.store.listInbound().find((x) => x.senderTaskId === t2)!.state, "working");
    await api.call("POST", `outbox/${t2}/cancel`, {});
    assert.equal(await finish(t2), "interrupt-unconfirmed");
    assert.equal(a.core.store.getOutbound(t2)!.state, "canceled");

    // 3. Still in the queue (the other Mac is off): canceled in the queue, nothing to interrupt.
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 50, enabled: false, selfAddress: d.address, displayName: "D", selfLogin: "a@example.test" });
    const t3 = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "queued", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await a.core.tick();
    const c3 = await api.call("POST", `outbox/${t3.id}/cancel`, {});
    assert.equal(c3.json.task.stop, "queue-canceled");
  } finally { await api.close(); await r.close(); }
});

test("expiry on a fake clock: a request created and not taken for 10 minutes expires on both sides and never runs later", async () => {
  const r = await startFlowRig(["a", "b"]);
  try {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    b.host.addSession({ sid: SID_D });
    const peer = peerAt(a, b);
    const pv = await a.flow.outbound.preview({ to: peer.peerId, kind: "ask-agent", quote: "Run the migration", attachment: null, returnTo: null } as never);
    const t = a.flow.outbound.send(pv.previewToken!);
    await delivered(a, t.id);
    await settle(a, b);
    const inbound = b.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    assert.equal(inbound.state, "received");
    r.clock.advance(DECIDE_MS + 1);
    await b.core.tick();
    assert.equal(b.core.store.getInbound(inbound.id)!.state, "expired");
    await pump(r, a, 61_000);
    assert.equal(a.core.store.getOutbound(t.id)!.state, "expired");
    // A late approval is refused and nothing reaches the agent, however long the nodes keep running.
    assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: b.flow.consent.consentHash(b.core.store.getInbound(inbound.id)!), agent: SID_D }));
    for (let i = 0; i < 3; i++) { await pump(r, a, 61_000); await b.core.tick(); }
    assert.equal(b.host.sends.length, 0, "never executed");
    assert.equal(b.core.store.getInbound(inbound.id)!.state, "expired");
  } finally { await r.close(); }
});

// Parts that come after the beta (cores built without it): an approval, questions opened without a card and an
// approved chain count only once on disk.
test("after the beta: allowing an agent request, opening questions without a card and approving a chain count only once on disk", async () => {
  const r = await startFlowRig(["a", "b", "c"]);
  try {
    const { a, b, c } = r.n;
    await pairNodes(r, a, b);
    await pairNodes(r, b, c);
    b.host.addSession({ sid: SID_D });
    const ask = async (kind: string, quote: string) => {
      const pv = await a.flow.outbound.preview({ to: peerAt(a, b).peerId, kind, quote, attachment: null, returnTo: null } as never);
      const t = a.flow.outbound.send(pv.previewToken!);
      await delivered(a, t.id);
      await settle(a, b);
      return b.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    };
    // Allow: the agent gets nothing while inbox.json cannot be written.
    const inbound = await ask("ask-agent", "Run the migration");
    const hash = b.flow.consent.consentHash(b.core.store.getInbound(inbound.id)!);
    const held = blockFile(b, "inbox.json");
    await assert.rejects(b.flow.consent.allow(inbound.id, { contentHash: hash, agent: SID_D }), (e: unknown) => e instanceof PersistError);
    await settle(b);
    assert.equal(b.core.store.getInbound(inbound.id)!.state, "received", "not allowed in the process");
    assert.equal(b.host.sends.length, 0, "the agent got nothing");
    held.unblock();
    assert.equal((await b.flow.consent.allow(inbound.id, { contentHash: hash, agent: SID_D }) as { state: string }).state, "allowed");
    await settle(b);
    assert.equal(b.host.sends.length, 1, "a retry hands it over");

    // Questions without a card: on counts only once peers.json holds it.
    const api = await routesOf(r, b);
    try {
      const pa = peerAt(b, a);
      const heldP = blockFile(b, "peers.json");
      const on = await api.call("POST", "peers/always-open", { peerId: pa.peerId, on: true });
      assert.deepEqual([on.status, on.json?.error], [503, "not-saved"]);
      assert.equal(b.core.trust.byId(pa.peerId)!.alwaysOpenQuestions, false, "not on in the process");
      assert.equal((await ask("ask-person", "Lunch?")).state, "received", "a question still waits on a card");
      heldP.unblock();
      assert.equal((await api.call("POST", "peers/always-open", { peerId: pa.peerId, on: true })).status, 200);
      assert.equal(b.core.trust.byId(pa.peerId)!.alwaysOpenQuestions, true, "on once saved");
      // Etap 2: the flag hands questions to this Mac's agent that answers; without one here a question stays a card.
      assert.equal((await ask("ask-person", "Dinner?")).state, "received");
    } finally { await api.close(); }

    // A chain: nothing leaves and nothing is queued while outbox.json cannot be written.
    const parent = b.core.store.getInbound(inbound.id)!;
    const toC = peerAt(b, c);
    const p = await b.flow.chains.propose({ parentTaskId: parent.id, to: toC.peerId, kind: "ask-person", quote: "Numbers?" }, { kind: "human", agentSid: null });
    const heldO = blockFile(b, "outbox.json");
    await assert.rejects(b.flow.chains.approve(p.id), (e: unknown) => e instanceof PersistError);
    assert.equal(b.core.store.listOutbound().length, 0, "nothing queued");
    assert.equal(b.flow.chains.get(p.id)!.state, "pending-human", "the proposal waits for a retry");
    heldO.unblock();
    const out = await b.flow.chains.approve(p.id);
    await delivered(b, out.id);
    assert.equal(c.core.store.listInbound().filter((x) => x.senderTaskId === out.id).length, 1);
  } finally { await r.close(); }
});

// ── two people: nothing is shown or confirmed as saved before it is on disk ──

async function people(): Promise<{ r: PeopleRig; n: FlowNode; s: FlowNode; apiN: PeopleApi; apiS: PeopleApi; done(): Promise<void> }> {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  await pairNodes(r, n, s);
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  return { r, n, s, apiN, apiS, done: async () => { await apiN.close(); await apiS.close(); await r.close(); } };
}
const hits = (r: PeopleRig, from: string, to: string) => r.rig.serve(from, to).captured.length;
const previewTo = async (api: PeopleApi, from: FlowNode, to: FlowNode, quote: string) =>
  (await api.call("POST", "outbox/preview", { to: peerAt(from, to).peerId, kind: "ask-person", quote })).json.preview;

test("send, answer and a decline with a reason answer 200 only once on disk; on a write error 503 not-saved, nothing reaches the other side, a retry saves", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    // Send: Sam's outbox.json cannot be written.
    const pv = await previewTo(apiS, s, n, "When is the demo?");
    const before = hits(r, "s", "n");
    const held = blockFile(s, "outbox.json");
    const res = await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken });
    assert.deepEqual([res.status, res.json.error], [503, "not-saved"]);
    await s.core.tick();
    assert.equal(hits(r, "s", "n"), before, "nothing reached Nora");
    assert.equal(s.core.store.listOutbound().length, 0, "nothing in the queue of this process either");
    held.unblock();
    assert.equal(new MultiplayerStore(s.dir).listOutbound().length, 0);
    const again = await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken });
    assert.equal(again.status, 200, "the token was kept for the retry");
    const out = again.json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    // Answer: Nora's inbox.json cannot be written.
    const heldIn = blockFile(n, "inbox.json");
    const ans = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Friday at 10." });
    assert.deepEqual([ans.status, ans.json.error], [503, "not-saved"]);
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "received", "the state in the process went back");
    await pump(r, s);
    assert.notEqual(s.core.store.getOutbound(out)!.state, "answered", "Sam still sees SUBMITTED");
    // Decline with a reason under the same block.
    const dec = await apiN.call("POST", `inbox/${inbound.id}/decline`, { reason: "Not this week" });
    assert.deepEqual([dec.status, dec.json.error], [503, "not-saved"]);
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "received");
    heldIn.unblock();
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Friday at 10." })).status, 200);
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.getInbound(inbound.id)!.answer!.text, "Friday at 10.", "after a restart the answer is there");
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "answered");
  } finally { await x.done(); }
});

test("a reasoned decline reads the same after a restart: the card carries the reason this Mac wrote and when it ended", async () => {
  const x = await people();
  const { n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Coffee at 3?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/decline`, { reason: "Busy until Friday" })).status, 200);
    const card = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card;
    assert.deepEqual([card.state, card.declineText, typeof card.decidedAt], ["declined", "Busy until Friday", "number"]);
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    const back = disk.getInbound(inbound.id)!;
    assert.deepEqual([back.state, back.declineText, back.updatedAt], ["declined", "Busy until Friday", card.decidedAt]);
  } finally { await x.done(); }
});

test("canceling a queued request waits for the disk: 503 not-saved holds the cancel in the process (nothing leaves), a retry saves, a restart never sends it", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: false, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const pv = await previewTo(apiS, s, n, "Are you there?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "waiting-for-peer");
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: true, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const held = blockFile(s, "outbox.json");
    const c1 = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c1.status, c1.json.error], [503, "not-saved"]);
    r.clock.advance(10 * 60_000);
    await s.core.tick();
    assert.equal(n.core.store.listInbound().length, 0, "the held cancel keeps it from leaving");
    // Every read says the cancel is not on disk, so no screen calls it canceled (a list read after leaving the screen
    // included).
    const row = () => apiS.call("GET", "outbox").then((o) => o.json.outbox.find((t: { id: string }) => t.id === id));
    assert.deepEqual([(await row()).state, (await row()).cancelSaved], ["canceled", false]);
    assert.equal((await apiS.call("GET", `outbox/${id}`)).json.task.cancelSaved, false);
    held.unblock();
    const c2 = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.equal(c2.status, 200, "a retry saves");
    assert.equal("cancelSaved" in c2.json.task, false);
    assert.equal("cancelSaved" in (await row()), false, "saved: the field is gone");
    x.s.flow.stop();
    await s.core.close();
    const back = await restartCore(r, s);
    try {
      r.clock.advance(10 * 60_000);
      await back.tick();
      assert.equal(back.store.getOutbound(id)!.state, "canceled");
      assert.equal(n.core.store.listInbound().length, 0, "never sent after the restart");
    } finally { await back.close(); }
  } finally { await x.done(); }
});

test("canceling a delivered question waits for the disk: on a write error 503, nothing reaches Nora and it stays open on both sides; a retry is 200 and it ends canceled on both", async () => {
  const x = await people();
  const { r, s, n, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Did the build pass?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, id);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    const before = hits(r, "s", "n");
    const held = blockFile(s, "outbox.json");
    const c1 = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c1.status, c1.json.error], [503, "not-saved"]);
    // The queue takes a due task on its next pass (the service ticks on a timer; the rig ticks by hand).
    await s.core.tick();
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(hits(r, "s", "n") - before, 0, "nothing left Sam's Mac");
    assert.equal((await apiN.call("GET", `inbox/${inbound.id}`)).json.card.state, "received", "Nora's question is still open");
    const row = (await apiS.call("GET", "outbox")).json.outbox.find((t: { id: string }) => t.id === id);
    assert.deepEqual([row.state, "cancelSaved" in row], ["delivered", false], "Sam's row says what is on disk: still open");
    held.unblock();
    const c2 = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c2.status, c2.json.task.state, "cancelSaved" in c2.json.task], [200, "canceling", false], "a retry saves the cancel");
    for (let i = 0; i < 5 && s.core.store.getOutbound(id)!.state !== "canceled"; i++) await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "canceled");
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled", "canceled at Nora too");
    await s.core.store.flush();
    const disk = new MultiplayerStore(s.dir);
    await disk.load();
    assert.equal(disk.getOutbound(id)!.state, "canceled");
  } finally { await x.done(); }
});

test("a cancel of a delivered question that failed to save never reaches Nora: after a restart of Sam's service both sides read it open, and it ends like any unanswered question", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Can we move the call?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    // "delivered" is on disk before the file is blocked (its save runs in the background).
    await s.core.store.flush();
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const before = hits(r, "s", "n");
    const held = blockFile(s, "outbox.json");
    const c = await apiS.call("POST", `outbox/${out}/cancel`, {});
    assert.deepEqual([c.status, c.json.error], [503, "not-saved"]);
    await s.core.tick();
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(hits(r, "s", "n") - before, 0, "the cancel did not leave Sam's Mac");
    const ndisk = new MultiplayerStore(n.dir);
    await ndisk.load();
    assert.equal(ndisk.getInbound(inbound.id)!.state, "received", "Nora's question is open on her disk");
    held.unblock();
    await apiS.close(); s.flow.stop(); await s.core.close();
    const back = await restartCore(r, s);
    try {
      assert.equal(back.store.getOutbound(out)!.state, "delivered", "after a restart: the state shown before the gesture");
      for (let i = 0; i < 30; i++) { r.clock.advance(DECIDE_MS / 25); await back.tick(); await new Promise((res) => setTimeout(res, 5)); }
      assert.equal(back.store.getOutbound(out)!.state, "expired", "it ends, never stays open for good");
      assert.equal(n.core.store.getInbound(inbound.id)!.state, "expired", "Nora never got a cancel");
    } finally { await back.close(); }
  } finally { await x.done(); }
});

test("a cancel during the send of the same question waits for the disk too: on a write error 503, Nora keeps it open and Sam reads delivered", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let reached!: () => void, release!: () => void;
    const atNora = new Promise<void>((res) => { reached = res; });
    const back = new Promise<void>((res) => { release = res; });
    client.send = async (...args: Parameters<typeof real>) => { const res = await real(...args); reached(); await back; return res; };
    const pv = await previewTo(apiS, s, n, "Still on for six?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await atNora;
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    const held = blockFile(s, "outbox.json");
    const c = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c.status, c.json.error], [503, "not-saved"]);
    release();
    client.send = real;
    held.unblock();
    const before = hits(r, "s", "n");
    for (let i = 0; i < 3; i++) await s.core.tick();
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(hits(r, "s", "n") - before, 0, "no cancel went out");
    assert.equal(s.core.store.getOutbound(id)!.state, "delivered");
    assert.equal((await apiN.call("GET", `inbox/${inbound.id}`)).json.card.state, "received");
  } finally { client.send = real; await x.done(); }
});

test("a cancel that is being written while the question moves on (a poll reads Seen) is decided again on the new state: 200, never a 409 for the person", async () => {
  const x = await people();
  const { n, s, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Is the demo at three?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, id);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    const file = (s.core.store as unknown as { outboxFile: { commit(snap: () => unknown, w?: () => void): Promise<void> } }).outboxFile;
    const real = file.commit.bind(file);
    let first = true;
    file.commit = (snap, w) => {
      if (!first) return real(snap, w);
      first = false;
      return real(() => { const data = snap(); s.core.store.updateOutbound(id, { state: "seen" }); return data; }, w);
    };
    const c = await apiS.call("POST", `outbox/${id}/cancel`, {});
    file.commit = real;
    assert.deepEqual([c.status, c.json.task?.state, c.json.task?.stop], [200, "canceling", "cancel-requested"]);
    for (let i = 0; i < 5 && s.core.store.getOutbound(id)!.state !== "canceled"; i++) await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "canceled");
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled");
  } finally { await x.done(); }
});

test("a cancel the other side reports for a question Sam still has open ends it canceled at Sam (it never stays open)", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Are we still on?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const remote = s.core.store.getOutbound(out)!.remoteTaskId!;
    // A cancel that reached Nora while Sam's own record of it was lost (an older service, a restart mid-way).
    const res = await s.core.client.cancel(n.address, n.core.signer.publicJwk(), remote);
    assert.equal(res.kind, "ok", JSON.stringify(res));
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled");
    assert.equal(s.core.store.getOutbound(out)!.state, "delivered");
    await pump(r, s);
    const t = s.core.store.getOutbound(out)!;
    assert.deepEqual([t.state, t.stop], ["canceled", "queue-canceled"]);
  } finally { await x.done(); }
});

test("a cancel the other side reports for a question Sam reads as seen ends it canceled at Sam too", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Are we still on for the review?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    // Nora opened the card before the cancel reached her.
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/seen`, {})).status, 200);
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "seen");
    const res = await s.core.client.cancel(n.address, n.core.signer.publicJwk(), s.core.store.getOutbound(out)!.remoteTaskId!);
    assert.equal(res.kind, "ok", JSON.stringify(res));
    assert.equal(s.core.store.getOutbound(out)!.state, "seen");
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "canceled");
  } finally { await x.done(); }
});

test("turning acceptRequests on counts only once on disk: 503 not-saved leaves it off in the process and after a restart, Sam is still refused, a retry is 200", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    assert.equal((await apiN.call("POST", "settings", { acceptRequests: false })).status, 200);
    const held = blockFile(n, "config.json");
    const on = await apiN.call("POST", "settings", { acceptRequests: true });
    assert.deepEqual([on.status, on.json.error], [503, "not-saved"]);
    assert.equal(n.core.store.config().acceptRequests, false, "nothing raised in the process");
    assert.equal((await apiN.call("GET", "status")).json.acceptRequests, false);
    // Sam's question is still refused by the gate.
    const pv = await previewTo(apiS, s, n, "Coffee?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    const t = s.core.store.getOutbound(id)!;
    assert.deepEqual([t.state, t.heldReason], ["held", "not-accepting"]);
    assert.equal(n.core.store.listInbound().length, 0);
    held.unblock();
    await n.core.store.flush();
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.config().acceptRequests, false, "after a restart: still off");
    const again = await apiN.call("POST", "settings", { acceptRequests: true });
    assert.equal(again.status, 200);
    assert.equal(again.json.settings.acceptRequests, true);
    assert.equal(n.core.store.config().acceptRequests, true);
    const disk2 = new MultiplayerStore(n.dir);
    await disk2.load();
    assert.equal(disk2.config().acceptRequests, true);
  } finally { await x.done(); }
});

test("turning ownControl on and giving the role own count only once on disk: 503 not-saved raises nothing in the process or after a restart", async () => {
  const r = await startPeopleRig(["a", "d"], { logins: { d: "a@example.test" } });
  const { a, d } = r.n;
  const api = await localApi(r, d);
  try {
    await pairNodes(r, a, d);
    const pa = peerAt(d, a);
    const cfgHeld = blockFile(d, "config.json");
    const sw = await api.call("POST", "settings", { ownControl: true });
    assert.deepEqual([sw.status, sw.json.error], [503, "not-saved"]);
    assert.equal(d.core.ownControlOn, false, "the switch is not on in the process");
    assert.equal(d.core.store.config().ownControl, false);
    const peersHeld = blockFile(d, "peers.json");
    const own = await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    assert.deepEqual([own.status, own.json.error], [503, "not-saved"]);
    assert.equal(d.core.ownRoleValid(d.core.trust.byId(pa.peerId)!), false, "no role in the process");
    cfgHeld.unblock();
    peersHeld.unblock();
    await Promise.all([d.core.store.flush(), d.core.trust.flush()]);
    const store = new MultiplayerStore(d.dir);
    await store.load();
    assert.equal(store.config().ownControl, false, "after a restart: off");
    const trust = new FileTrustStore(d.dir, r.clock.now);
    await trust.load();
    assert.equal(trust.byId(pa.peerId)!.role, "person", "after a restart: a person");
    assert.equal((await api.call("POST", "settings", { ownControl: true })).status, 200);
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).status, 200);
    assert.equal(d.core.ownControlOn, true);
    assert.equal(d.core.ownRoleValid(d.core.trust.byId(pa.peerId)!), true);
  } finally { await api.close(); await r.close(); }
});

test("a lowering while turning a switch on is written keeps the lowering: the raise answers 409 and the file holds the lowering", async () => {
  const x = await people();
  const { n, apiN } = x;
  try {
    assert.equal((await apiN.call("POST", "settings", { acceptRequests: false })).status, 200);
    const file = (n.core.store as unknown as { configFile: { commit(s: () => unknown, w?: () => void): Promise<void> } }).configFile;
    const real = file.commit.bind(file);
    // The person turns it off again right after the raise took its snapshot, before that file is on disk.
    let first = true;
    file.commit = (snap, w) => {
      if (!first) return real(snap, w);
      first = false;
      return real(() => { const data = snap(); n.core.store.setConfig({ acceptRequests: false }); return data; }, w);
    };
    const res = await apiN.call("POST", "settings", { acceptRequests: true });
    file.commit = real;
    assert.equal(res.status, 409);
    assert.equal(n.core.store.config().acceptRequests, false);
    await n.core.store.flush();
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.config().acceptRequests, false);
  } finally { await x.done(); }
});

test("a cancel while the send is on the way cancels the request at Nora too: Sam keeps her task id and Nora's card ends canceled", async () => {
  const x = await people();
  const { n, s, apiS } = x;
  try {
    const client = s.core.client;
    const real = client.send.bind(client);
    let reached!: () => void, release!: () => void;
    const atNora = new Promise<void>((res) => { reached = res; });
    const back = new Promise<void>((res) => { release = res; });
    // Nora's entrance answers, but the answer reaches Sam only after he pressed cancel.
    client.send = async (...args: Parameters<typeof real>) => { const res = await real(...args); reached(); await back; return res; };
    const pv = await previewTo(apiS, s, n, "Still on for six?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await atNora;
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    assert.equal(inbound.state, "received", "Nora already has the question");
    const c = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.equal(c.status, 200);
    release();
    client.send = real;
    for (let i = 0; i < 5 && s.core.store.getOutbound(id)!.state !== "canceled"; i++) await s.core.tick();
    const out = s.core.store.getOutbound(id)!;
    assert.equal(out.remoteTaskId, inbound.id, "Sam keeps Nora's task id");
    assert.equal(out.state, "canceled");
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled", "Nora's card is canceled, not left waiting");
  } finally { await x.done(); }
});

test("the send reached Nora but its answer was lost, and Sam cancels before the retry: the cancel reaches Nora, her answer after it is refused", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      const res = await real(...args);
      if (!lose) return res;
      lose = false;
      return { kind: "network", why: "timeout" };
    };
    const pv = await previewTo(apiS, s, n, "Lunch at noon?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    for (let i = 0; i < 3; i++) { await s.core.tick(); await new Promise((res) => setTimeout(res, 10)); }
    const o = s.core.store.getOutbound(out)!;
    assert.deepEqual([o.state, o.remoteTaskId], ["waiting-for-peer", null], "Sam does not know Nora's task");
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    assert.equal(inbound.state, "received", "Nora stored it");
    const c = await apiS.call("POST", `outbox/${out}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceling"], "it may be at Nora, so it is canceled there too");
    for (let i = 0; i < 3; i++) { r.clock.advance(20_000); await s.core.tick(); await new Promise((res) => setTimeout(res, 5)); }
    const after = s.core.store.getOutbound(out)!;
    assert.deepEqual([after.state, after.remoteTaskId], ["canceled", inbound.id]);
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled", "Nora's question is closed too");
    assert.equal(n.core.store.listInbound().filter((t) => t.senderTaskId === out).length, 1, "no second question at Nora");
    const card = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card;
    const ans = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: card.contentHash, text: "Yes, noon works" });
    assert.equal(ans.status, 409, "an answer after the cancel is refused");
  } finally { client.send = real; await x.done(); }
});

test("a cancel while the send is on the way, and that send then times out although Nora stored it: Nora's question ends canceled, her answer is refused", async () => {
  const x = await people();
  const { n, s, apiN, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let reached!: () => void, release!: () => void;
    const atNora = new Promise<void>((res) => { reached = res; });
    const back = new Promise<void>((res) => { release = res; });
    client.send = async (...args: Parameters<typeof real>) => { await real(...args); reached(); await back; return { kind: "network", why: "timeout" }; };
    const pv = await previewTo(apiS, s, n, "Still on for six?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await atNora;
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    const c = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceling"]);
    release();
    client.send = real;
    for (let i = 0; i < 5 && s.core.store.getOutbound(id)!.state !== "canceled"; i++) { await s.core.tick(); await new Promise((res) => setTimeout(res, 10)); }
    const out = s.core.store.getOutbound(id)!;
    assert.deepEqual([out.state, out.remoteTaskId], ["canceled", inbound.id], "Sam found Nora's task and canceled it there");
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "canceled");
    const card = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card;
    const ans = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: card.contentHash, text: "Yes, six." });
    assert.equal(ans.status, 409);
  } finally { client.send = real; await x.done(); }
});

test("a send whose answer was lost but which never reached Nora, then a cancel: Sam asks first, Nora's Mac has nothing and creates nothing", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let told = 0;
    const events = (n.core as unknown as { events: { onInbound: ((t: unknown) => void) | null } }).events;
    const prev = events.onInbound;
    events.onInbound = (t) => { told++; prev?.(t); };
    // Connected, then nothing came back, and nothing was stored there either.
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      if (!lose) return real(...args);
      lose = false;
      return { kind: "network", why: "timeout" };
    };
    const pv = await previewTo(apiS, s, n, "Dinner on Friday?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(out)!.state, "waiting-for-peer");
    const before = hits(r, "s", "n");
    const c = await apiS.call("POST", `outbox/${out}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceling"]);
    for (let i = 0; i < 3 && s.core.store.getOutbound(out)!.state !== "canceled"; i++) await s.core.tick();
    const t = s.core.store.getOutbound(out)!;
    assert.deepEqual([t.state, t.stop, t.remoteTaskId], ["canceled", "queue-canceled", null], "nothing reached Nora: removed before it got there");
    assert.equal(hits(r, "s", "n") - before, 1, "one question to Nora's Mac");
    assert.equal(n.core.store.listInbound().length, 0, "the question asked for its task and created none");
    assert.equal(told, 0, "Nora was never told about it");
  } finally { client.send = real; await x.done(); }
});

test("a cancel after a lost answer, while Nora's Mac does not answer: it asks again and ends canceled, unconfirmed, once her copy has run out", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      const res = await real(...args);
      if (!lose) return res;
      lose = false;
      return { kind: "network", why: "dropped" };
    };
    const pv = await previewTo(apiS, s, n, "Did you get the keys?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    let asked = 0;
    client.send = async () => { asked++; return { kind: "network", why: "connect" }; };
    assert.equal((await apiS.call("POST", `outbox/${out}/cancel`, {})).json.task.state, "canceling");
    for (let i = 0; i < 5; i++) { r.clock.advance(60_000); await s.core.tick(); }
    assert.equal(s.core.store.getOutbound(out)!.state, "canceling", "still asking while her copy may be open");
    // Her copy waits 24 h for her: still asked just before that.
    r.clock.advance(DECIDE_MS - 7 * 60_000);
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(out)!.state, "canceling", "still asking at 23 h 58 min");
    for (let i = 0; i < 8; i++) { r.clock.advance(60_000); await s.core.tick(); }
    const t = s.core.store.getOutbound(out)!;
    assert.deepEqual([t.state, t.stop], ["canceled", "cancel-unconfirmed"]);
    assert.ok(asked >= 2, `asked again (${asked})`);
    assert.equal((await apiS.call("GET", `outbox/${out}`)).json.task.stop, "cancel-unconfirmed");
    assert.equal(n.core.handler.expireIfDue(n.core.store.getInbound(inbound.id)!).state, "expired", "Nora's copy ran out meanwhile");
  } finally { client.send = real; await x.done(); }
});

test("the send reached Nora but its answer was lost, Nora answered, Sam's Mac slept a day: when it wakes and Nora's Mac is back, Sam reads her answer, never \"expired\"", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      const res = await real(...args);
      if (!lose) return res;
      lose = false;
      return { kind: "network", why: "timeout" };
    };
    const pv = await previewTo(apiS, s, n, "Are the slides ready?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.deepEqual([s.core.store.getOutbound(out)!.state, s.core.store.getOutbound(out)!.remoteTaskId], ["waiting-for-peer", null]);
    // From here on Sam's Mac connects nowhere (the lid is closed).
    client.send = async () => ({ kind: "network", why: "connect" });
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    const ans = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Yes, in the shared folder." });
    assert.deepEqual([ans.status, n.core.store.getInbound(inbound.id)!.state], [200, "answered"], "Nora answered");
    r.clock.advance(OUTBOX_TTL_MS + 60_000);
    client.send = real;
    await s.core.tick();
    const t = s.core.store.getOutbound(out)!;
    assert.deepEqual([t.state, t.remoteTaskId, t.answer?.text], ["answered", inbound.id, "Yes, in the shared folder."], "Sam asked Nora's Mac before ending it");
    assert.equal(n.core.store.listInbound().filter((x) => x.senderTaskId === out).length, 1, "no second question at Nora");
  } finally { client.send = real; await x.done(); }
});

test("a send whose answer was lost, then a day without contact: it expires as \"may have reached\"; one Nora's Mac never got expires as never reached", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  const client = s.core.client;
  const real = client.send.bind(client);
  try {
    const REACHED = "Is the gate code still the same?", NEVER = "Did the parcel come?";
    const quote = (args: Parameters<typeof real>) => (args[2] as { message: { parts: { text?: string }[] } }).message.parts[0]!.text;
    // Both sends connect and their answers are lost; only the first one was stored at Nora.
    client.send = async (...args: Parameters<typeof real>) => {
      if (quote(args) === REACHED) await real(...args);
      return { kind: "network", why: "timeout" };
    };
    const ask = async (q: string) =>
      (await apiS.call("POST", "outbox/send", { previewToken: (await previewTo(apiS, s, n, q)).previewToken })).json.task.id as string;
    const reachedId = await ask(REACHED);
    const neverId = await ask(NEVER);
    await s.core.tick();
    assert.deepEqual(n.core.store.listInbound().map((t) => t.senderTaskId), [reachedId]);
    assert.ok(s.core.store.getOutbound(reachedId)!.mayHaveReachedAt && s.core.store.getOutbound(neverId)!.mayHaveReachedAt);
    // A day later: Nora's Mac does not answer for the first one, and answers (nothing here) for the second.
    const probed: string[] = [];
    client.send = async (...args: Parameters<typeof real>) => {
      probed.push(quote(args)!);
      return quote(args) === NEVER ? real(...args) : { kind: "network", why: "connect" };
    };
    r.clock.advance(OUTBOX_TTL_MS + 60_000);
    await s.core.tick();
    assert.deepEqual(probed.sort(), [REACHED, NEVER].sort(), "each one asked Nora's Mac once before it ended");
    const reached = (await apiS.call("GET", `outbox/${reachedId}`)).json.task;
    assert.deepEqual([reached.state, reached.side], ["expired", { label: "Expired", reason: "may-have-reached" }]);
    const never = (await apiS.call("GET", `outbox/${neverId}`)).json.task;
    assert.deepEqual([never.state, never.side], ["expired", { label: "Expired", reason: null }], "Nora's Mac has nothing: never reached");
    assert.equal(n.core.store.listInbound().length, 1, "the question created nothing at Nora");
  } finally { client.send = real; await x.done(); }
});

test("own Macs: a prompt whose answer was lost, then a cancel: the same prompt is found on the other Mac and interrupted there, never sent twice", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const client = a.core.client;
  const real = client.send.bind(client);
  try {
    const pd = peerAt(a, d);
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      const res = await real(...args);
      if (!lose) return res;
      lose = false;
      return { kind: "network", why: "timeout" };
    };
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "run the migration", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await a.core.tick();
    await settle(a, d);
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.remoteTaskId], ["waiting-for-peer", null]);
    const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    assert.equal(inbound.state, "working", "it runs on the other Mac");
    const c = await api.call("POST", `outbox/${t.id}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceling"]);
    for (let i = 0; i < 6; i++) { r.clock.advance(15_000); await a.core.tick(); await settle(a, d); }
    const o = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([o.state, o.remoteTaskId, o.stop], ["canceled", inbound.id, "interrupt-confirmed"]);
    assert.equal(d.core.store.getInbound(inbound.id)!.state, "canceled");
    assert.deepEqual(d.host.interrupts, [SID_D], "the turn was interrupted there");
    assert.equal(d.core.store.listInbound().filter((x) => x.senderTaskId === t.id).length, 1, "one prompt on the other Mac");
    assert.equal(d.host.sends.length, 1, "typed once");
  } finally { client.send = real; await api.close(); await r.close(); }
});

test("own Macs: a prompt whose answer was lost and which never reached the other Mac, then a cancel: nothing is typed there", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const client = a.core.client;
  const real = client.send.bind(client);
  try {
    const pd = peerAt(a, d);
    let lose = true;
    client.send = async (...args: Parameters<typeof real>) => {
      if (!lose) return real(...args);
      lose = false;
      return { kind: "network", why: "server" };
    };
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "delete the build folder", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await a.core.tick();
    const c = await api.call("POST", `outbox/${t.id}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceling"]);
    for (let i = 0; i < 3 && a.core.store.getOutbound(t.id)!.state !== "canceled"; i++) { await a.core.tick(); await settle(a, d); }
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.stop], ["canceled", "queue-canceled"]);
    assert.equal(d.core.store.listInbound().length, 0, "no prompt on the other Mac");
    assert.equal(d.host.sends.length, 0, "nothing typed in its session");
  } finally { client.send = real; await api.close(); await r.close(); }
});

test("own Macs: a prompt whose answer was lost, and the other Mac silent since: it fails as lost contact, a cancel of it ends unconfirmed, never \"offline\"", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, a);
  const client = a.core.client;
  const real = client.send.bind(client);
  try {
    const pd = peerAt(a, d);
    client.send = async () => ({ kind: "network", why: "timeout" });
    const send = (text: string) => a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now())).id;
    const left = send("rebuild the index");
    const canceled = send("rotate the logs");
    await a.core.tick();
    assert.equal((await api.call("POST", `outbox/${canceled}/cancel`, {})).json.task.state, "canceling");
    for (let i = 0; i < 20; i++) { r.clock.advance(60_000); await a.core.tick(); }
    const l = a.core.store.getOutbound(left)!, c = a.core.store.getOutbound(canceled)!;
    assert.deepEqual([l.state, l.failReason], ["failed", "lost-contact"], "it may have run there: not \"unreachable\"");
    assert.deepEqual([c.state, c.stop], ["canceled", "cancel-unconfirmed"]);
  } finally { client.send = real; await api.close(); await r.close(); }
});

test("\"seen\" reaches Sam only once on disk: 503 not-saved leaves the request unseen on both sides, a retry is 200 and Sam reads Seen", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Lunch on Friday?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const held = blockFile(n, "inbox.json");
    const res = await apiN.call("POST", `inbox/${inbound.id}/seen`, {});
    assert.deepEqual([res.status, res.json.error], [503, "not-saved"]);
    assert.equal(n.core.store.getInbound(inbound.id)!.seenAt, null, "not marked in the process");
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "delivered", "Sam does not read Seen");
    held.unblock();
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/seen`, {})).status, 200);
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "seen");
  } finally { await x.done(); }
});

test("the mark that Sam read the answer counts only once on disk: with inbox.json blocked Nora's task stays without it, in the process and after a restart", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Which floor?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Third." })).status, 200);
    const held = blockFile(n, "inbox.json");
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "answered");
    assert.equal(n.core.store.getInbound(inbound.id)!.answerReadAt ?? null, null, "Nora's screen does not say delivered");
    assert.equal((await apiN.call("GET", `inbox/${inbound.id}`)).json.card.answerReadAt, null);
    held.unblock();
    await n.core.store.flush();
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.getInbound(inbound.id)!.answerReadAt ?? null, null);
    // The next read records it once the disk takes it.
    const again = await s.core.client.get(n.address, n.core.signer.publicJwk(), s.core.store.getOutbound(out)!.remoteTaskId!);
    assert.equal(again.kind, "ok");
    assert.equal(typeof n.core.store.getInbound(inbound.id)!.answerReadAt, "number");
    const disk2 = new MultiplayerStore(n.dir);
    await disk2.load();
    assert.equal(typeof disk2.getInbound(inbound.id)!.answerReadAt, "number");
  } finally { await x.done(); }
});

test("a pinned key that proves alive restores the pair only once on disk: with peers.json blocked the request gets 503, nothing is created, the pair stays key-changed", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    const ps = peerAt(n, s);
    n.core.trust.markKeyChanged(ps.peerId, KeySigner.generate().publicJwk());
    await n.core.trust.flush();
    const held = blockFile(n, "peers.json");
    const pv = await previewTo(apiS, s, n, "Are we still paired?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "waiting-for-peer", "503 is a network error for Sam: retry");
    assert.equal(n.core.trust.byId(ps.peerId)!.state, "key-changed", "not restored in the process");
    assert.equal(n.core.store.listInbound().length, 0);
    held.unblock();
    r.clock.advance(60_000);
    await delivered(s, id);
    assert.equal(s.core.store.getOutbound(id)!.state, "delivered");
    assert.equal(n.core.trust.byId(ps.peerId)!.state, "active");
    const disk = new FileTrustStore(n.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.byId(ps.peerId)!.state, "active");
  } finally { await x.done(); }
});

test("own Macs: the agent's answer reaches the other Mac only once on disk; stop and stop-sharing answer 200 only once on disk", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, d);
  try {
    const pd = peerAt(a, d);
    const sendOwn = async (text: string) => {
      const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: SID_D },
        mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
      await delivered(a, t.id);
      await settle(a, d);
      return { out: t.id, inbound: d.core.store.listInbound().find((x) => x.senderTaskId === t.id)! };
    };
    // 1. The answer: the turn ends while inbox.json cannot be written.
    const t1 = await sendOwn("run the tests");
    assert.equal(t1.inbound.state, "working");
    const held = blockFile(d, "inbox.json");
    d.host.reply(SID_D, "All green.");
    d.host.stop(SID_D);
    await settle(a, d);
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(d.core.store.getInbound(t1.inbound.id)!.state, "working", "not answered in the process");
    await pump(r, a, 15_000);
    assert.notEqual(a.core.store.getOutbound(t1.out)!.state, "answered", "the other Mac does not read the answer");
    held.unblock();
    await d.flow.exec.onTurnEnd(SID_D, false);
    assert.equal(d.core.store.getInbound(t1.inbound.id)!.state, "answered");
    const disk = new MultiplayerStore(d.dir);
    await disk.load();
    assert.equal(disk.getInbound(t1.inbound.id)!.answer!.text, "All green.");

    // 2. Stop sharing, then stop: the change holds at once, 200 only once on disk.
    const t2 = await sendOwn("long job");
    assert.equal(d.core.store.getInbound(t2.inbound.id)!.state, "working");
    const held2 = blockFile(d, "inbox.json");
    const sh = await api.call("POST", `inbox/${t2.inbound.id}/stop-sharing`, {});
    assert.deepEqual([sh.status, sh.json?.error], [503, "not-saved"]);
    assert.equal(d.core.store.getInbound(t2.inbound.id)!.live, "stopped", "the stop holds in the process");
    const st = await api.call("POST", `inbox/${t2.inbound.id}/stop`, {});
    assert.deepEqual([st.status, st.json?.error], [503, "not-saved"]);
    assert.equal(d.core.store.getInbound(t2.inbound.id)!.state, "declined", "the stop holds in the process");
    held2.unblock();
    assert.equal((await api.call("POST", `inbox/${t2.inbound.id}/stop-sharing`, {})).status, 409, "finished: nothing more to stop");
    assert.equal((await api.call("POST", `inbox/${t2.inbound.id}/stop`, {})).status, 200, "a retry saves");
    const disk2 = new MultiplayerStore(d.dir);
    await disk2.load();
    assert.deepEqual([disk2.getInbound(t2.inbound.id)!.state, disk2.getInbound(t2.inbound.id)!.live], ["declined", "stopped"]);
  } finally { await api.close(); await r.close(); }
});

test("own Macs: giving up the role is confirmed to the other Mac only once on disk; it holds at once, a retry saves and a restart reads person", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  try {
    const pa = peerAt(d, a);
    assert.equal(pa.role, "own");
    const held = blockFile(d, "peers.json");
    const rv = await a.core.client.ownRevoke(d.address, peerAt(a, d).key!);
    assert.notEqual(rv.kind, "ok", "not confirmed while peers.json cannot be written");
    assert.equal(d.core.trust.byId(pa.peerId)!.role, "person", "the lowering holds in the process");
    held.unblock();
    const before = new FileTrustStore(d.dir, r.clock.now);
    await before.load();
    assert.equal(before.byId(pa.peerId)!.role, "own", "the disk still holds the role: the other Mac was not told it is gone");
    const again = await a.core.client.ownRevoke(d.address, peerAt(a, d).key!);
    assert.equal(again.kind, "ok");
    const disk = new FileTrustStore(d.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.byId(pa.peerId)!.role, "person");
  } finally { await r.close(); }
});

test("the entrance confirms a request and an answer to our invite only once on disk (503 otherwise); the sender's retry makes exactly one", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    const held = blockFile(n, "inbox.json");
    const pv = await previewTo(apiS, s, n, "Lunch?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "waiting-for-peer", "503 is a network error for Sam: retry");
    assert.equal(n.core.store.listInbound().length, 0);
    held.unblock();
    assert.equal(new MultiplayerStore(n.dir).listInbound().length, 0);
    r.clock.advance(60_000);
    await delivered(s, id);
    assert.equal(s.core.store.getOutbound(id)!.state, "delivered");
    assert.equal(n.core.store.listInbound().filter((t) => t.senderTaskId === id).length, 1, "one task for the same message id");
  } finally { await x.done(); }
});

test("the answer to our invite is confirmed only once on disk; the owed acceptance is retried until it lands", async () => {
  // Nora invited Sam; Nora's peers.json cannot be written when Sam's acceptance arrives.
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    const held = blockFile(n, "peers.json");
    const inc = peerAt(s, n);
    const acc = await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId });
    assert.equal(acc.status, 200);
    assert.equal(acc.json.delivered, false, "Nora answered 503: Sam owes the acceptance");
    assert.equal(peerAt(n, s).state, "invited-out", "nothing changed at Nora");
    held.unblock();
    r.clock.advance(5_000);
    await s.core.tick();
    assert.equal(peerAt(n, s).state, "unconfirmed", "Sam's retry arrived once Nora could write");
    const disk = new FileTrustStore(n.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.list()[0].state, "unconfirmed");
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("raising trust counts only once on disk: accept with a failed write is 503, the gate still refuses the pair, nothing is sent, a restart reads invited-in", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    const inc = peerAt(s, n);
    const before = hits(r, "s", "n");
    const held = blockFile(s, "peers.json");
    const acc = await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId });
    assert.deepEqual([acc.status, acc.json.error], [503, "not-saved"]);
    assert.equal(peerAt(s, n).state, "invited-in");
    assert.equal(hits(r, "s", "n"), before, "no pair/accept was sent");
    // A request signed with Nora's key: Sam's gate still treats the pair as an invite.
    const res = await n.core.client.send(s.address, s.core.signer.publicJwk(), { message: {} });
    // (a sender of protocol 2 gets the signed `not-paired`; an older one the empty 403)
    assert.equal(res.kind === "error" && res.status === 403 && (res.json as { error?: string }).error === "not-paired", true, JSON.stringify(res));
    held.unblock();
    const disk = new FileTrustStore(s.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.list()[0].state, "invited-in");
    // The same for confirm, confirm-key, resume and invite.
    const blocked = blockFile(n, "peers.json");
    const inv = await apiN.call("POST", "peers/invite", { address: "https://other.example.ts.net:8443", displayName: "Other" });
    assert.deepEqual([inv.status, inv.json.error], [503, "not-saved"]);
    assert.equal(n.core.trust.list().length, 1, "no invite in memory");
    blocked.unblock();
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("confirm-key and resume count only once on disk: 503 not-saved, the gate keeps refusing, a restart reads the state before the gesture", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const ps = peerAt(n, s);
    // Resume: the pair is paused at Nora; peers.json cannot be written.
    assert.equal((await apiN.call("POST", "peers/pause", { peerId: ps.peerId })).status, 200);
    const held = blockFile(n, "peers.json");
    const res = await apiN.call("POST", "peers/resume", { peerId: ps.peerId });
    assert.deepEqual([res.status, res.json.error], [503, "not-saved"]);
    assert.equal(n.core.trust.byId(ps.peerId)!.state, "paused", "not resumed in the process");
    const pv = await previewTo(apiS, s, n, "Back?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.deepEqual([s.core.store.getOutbound(id)!.state, s.core.store.getOutbound(id)!.heldReason], ["held", "paused"]);
    held.unblock();
    const disk = new FileTrustStore(n.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.byId(ps.peerId)!.state, "paused");
    assert.equal((await apiN.call("POST", "peers/resume", { peerId: ps.peerId })).status, 200);
    // Confirm-key: Sam offers a new key; peers.json cannot be written when Nora confirms it.
    const fresh = KeySigner.generate();
    n.core.trust.markKeyChanged(ps.peerId, fresh.publicJwk());
    await n.core.trust.flush();
    const held2 = blockFile(n, "peers.json");
    const ck = await apiN.call("POST", "peers/confirm-key", { peerId: ps.peerId, keyId: fresh.keyId() });
    assert.deepEqual([ck.status, ck.json.error], [503, "not-saved"]);
    const now = n.core.trust.byId(ps.peerId)!;
    assert.deepEqual([now.state, now.keyId], ["key-changed", ps.keyId], "the new key is not pinned in the process");
    // A request signed with the new key is still refused.
    const withNew = new PeerClient({ signer: fresh, now: r.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: r.rig.serve("s", "n").port }) });
    const byNew = await withNew.send(n.address, n.core.signer.publicJwk(), { message: {} });
    assert.equal(byNew.kind === "refused" && byNew.status === 403, true, JSON.stringify(byNew));
    held2.unblock();
    const disk2 = new FileTrustStore(n.dir, r.clock.now);
    await disk2.load();
    assert.equal(disk2.byId(ps.peerId)!.keyId, ps.keyId, "after a restart: the old key");
  } finally { await x.done(); }
});

test("comparing the code at the inviting side counts only once on disk: 503 not-saved keeps the pair unconfirmed, Sam's question stays held, a retry is 200 and it arrives", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    const inc = peerAt(s, n);
    assert.equal((await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId })).status, 200);
    const out = peerAt(n, s);
    assert.equal(out.state, "unconfirmed");
    const pv = await previewTo(apiS, s, n, "Coffee at ten?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.deepEqual([s.core.store.getOutbound(id)!.state, s.core.store.getOutbound(id)!.heldReason], ["held", "not-confirmed"]);
    // Nothing goes from Nora to Sam yet, and a key other than the one she compared is refused.
    const pvN = await apiN.call("POST", "outbox/preview", { to: out.peerId, kind: "ask-person", quote: "Hello?" });
    assert.deepEqual([pvN.status, pvN.json.error], [409, "not-confirmed"]);
    const wrong = await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: n.core.signer.keyId() });
    assert.deepEqual([wrong.status, wrong.json.error], [409, "key-mismatch"]);
    assert.equal(peerAt(n, s).state, "unconfirmed");
    // Nora compares the code while her peers.json cannot be written.
    const held = blockFile(n, "peers.json");
    const conf = await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: out.keyId });
    assert.deepEqual([conf.status, conf.json.error], [503, "not-saved"]);
    assert.equal(peerAt(n, s).state, "unconfirmed", "not active in the process");
    // Sam retries: the gate still treats the pair as unconfirmed.
    r.clock.advance(60_000);
    await s.core.tick();
    assert.deepEqual([s.core.store.getOutbound(id)!.state, s.core.store.getOutbound(id)!.heldReason], ["held", "not-confirmed"]);
    assert.equal(n.core.store.listInbound().length, 0, "Nora's inbox stays empty");
    held.unblock();
    const disk = new FileTrustStore(n.dir, r.clock.now);
    await disk.load();
    assert.equal(disk.byId(out.peerId)!.state, "unconfirmed", "after a restart: still unconfirmed");
    const again = await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: out.keyId });
    assert.deepEqual([again.status, again.json.peer.state], [200, "active"]);
    r.clock.advance(5 * 60_000);
    await delivered(s, id);
    assert.equal(n.core.store.listInbound().filter((t) => t.senderTaskId === id).length, 1, "the held question arrives once confirmed");
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("a removal whose inbox.json write failed still closes the pair's requests after a restart (pair-removed)", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  let back: MultiplayerCore | null = null;
  try {
    const pv = await previewTo(apiS, s, n, "Still on for Friday?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, id);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === id)!;
    const held = blockFile(n, "inbox.json");
    const rm = await apiN.call("POST", "peers/remove", { peerId: peerAt(n, s).peerId });
    assert.deepEqual([rm.status, rm.json.error], [503, "not-saved"]);
    held.unblock();
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.getInbound(inbound.id)!.state, "received", "inbox.json still holds the open request");
    await apiN.close();
    n.flow.stop();
    await n.core.close();
    back = await restartCore(r, n);
    assert.deepEqual([back.store.getInbound(inbound.id)!.state, back.store.getInbound(inbound.id)!.reason], ["declined", "pair-removed"]);
  } finally { await back?.close(); await apiS.close(); await r.close(); }
});

test("an answer is shown to the sender only once outbox.json holds it; on a write error the task stays and is read again; a restart keeps the text", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Which room?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Room 4." })).status, 200);
    const updates: string[] = [];
    const prev = s.core.events.onOutboundUpdate;
    s.core.events.onOutboundUpdate = (t) => { if (t.answer) updates.push(t.answer.text); prev?.(t); };
    const held = blockFile(s, "outbox.json");
    await pump(r, s);
    assert.notEqual(s.core.store.getOutbound(out)!.state, "answered", "not shown as answered");
    assert.equal(updates.length, 0, "no update with the answer");
    held.unblock();
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "answered");
    assert.deepEqual(updates, ["Room 4."]);
    const disk = new MultiplayerStore(s.dir);
    await disk.load();
    assert.equal(disk.getOutbound(out)!.answer!.text, "Room 4.");
  } finally { await x.done(); }
});

test("two quick answers to one request: one is saved and reported 200, the other is refused before any write; a restart reads exactly the 200 text", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Which day?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    // The two commits may write; every write after them fails (a background repair would never land).
    const file = (n.core.store as unknown as { inboxFile: { commit(s: () => unknown, w?: () => void): Promise<void> } }).inboxFile;
    const real = file.commit.bind(file);
    let left = 2;
    file.commit = (snap, w) => (left-- > 0 ? real(snap, w) : Promise.reject(Object.assign(new Error("blocked"), { code: "EACCES" })));
    const texts = ["Monday.", "Tuesday."];
    const res = await Promise.all(texts.map((text) => apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text })));
    await new Promise((d) => setTimeout(d, 30));
    file.commit = real;
    const ok = res.findIndex((x2) => x2.status === 200);
    assert.ok(ok >= 0, JSON.stringify(res.map((x2) => [x2.status, x2.json?.error])));
    const other = res[1 - ok];
    assert.equal(other.status, 409);
    assert.ok(["in-progress", "state-changed"].includes(other.json.error), other.json.error);
    assert.equal(n.core.store.getInbound(inbound.id)!.answer!.text, texts[ok]);
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.getInbound(inbound.id)!.answer!.text, texts[ok], "after a restart: the text reported as saved, never the refused one");
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.answer!.text, texts[ok], "Sam reads the text Nora was told was saved");
  } finally { await x.done(); }
});

test("a cancel from the sender is confirmed only once on disk: 503 not-saved (unsigned) leaves the request received after a restart; a retry is 200 CANCELED and stays", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Can we move the call?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const remote = s.core.store.getOutbound(out)!.remoteTaskId!;
    // What Nora's entrance answered, as it crossed the network.
    const seen: { status: number; signed: boolean; body: string }[] = [];
    const serve = r.rig.serve("s", "n");
    serve.mutateResponse = (status, headers, body) => { seen.push({ status, signed: !!headers["signature"], body: body.toString("utf8") }); return { status, headers, body }; };
    const held = blockFile(n, "inbox.json");
    const res = await s.core.client.cancel(n.address, n.core.signer.publicJwk(), remote);
    assert.equal(res.kind === "ok", false, JSON.stringify(res));
    assert.deepEqual(seen.at(-1), { status: 503, signed: false, body: "{\"error\":\"not-saved\"}" });
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "received", "the process did not take the cancel either");
    held.unblock();
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.getInbound(inbound.id)!.state, "received", "after a restart: still received");
    const again = await s.core.client.cancel(n.address, n.core.signer.publicJwk(), remote);
    serve.mutateResponse = null;
    assert.equal(again.kind, "ok", JSON.stringify(again));
    assert.equal((again as { json: { status: { state: string } } }).json.status.state, "TASK_STATE_CANCELED");
    const disk2 = new MultiplayerStore(n.dir);
    await disk2.load();
    assert.equal(disk2.getInbound(inbound.id)!.state, "canceled", "after a restart: canceled");
  } finally { await x.done(); }
});

// ── the queue pass reads every task again; a decline without a reason, a stop; answers sealed where they are written ──

test("a question canceled while the queue pass waits on the network for an earlier one never reaches the other person", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  const client = s.core.client as unknown as { send: (...a: unknown[]) => Promise<unknown> };
  const orig = client.send;
  try {
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: false, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const p1 = await previewTo(apiS, s, n, "First question");
    const id1 = (await apiS.call("POST", "outbox/send", { previewToken: p1.previewToken })).json.task.id as string;
    const p2 = await previewTo(apiS, s, n, "Second question, to be canceled");
    const id2 = (await apiS.call("POST", "outbox/send", { previewToken: p2.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.deepEqual([s.core.store.getOutbound(id1)!.state, s.core.store.getOutbound(id2)!.state], ["waiting-for-peer", "waiting-for-peer"]);
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: true, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    // The first send of the pass is slow; the second task waits behind it in the same pass.
    let release!: () => void;
    const gate = new Promise<void>((res) => { release = res; });
    let first = true;
    client.send = async (...a: unknown[]) => { if (first) { first = false; await gate; } return orig.apply(s.core.client, a); };
    r.clock.advance(10 * 60_000);
    const pass = s.core.tick();
    await new Promise((res) => setTimeout(res, 20));
    const c = await apiS.call("POST", `outbox/${id2}/cancel`, {});
    assert.deepEqual([c.status, c.json.task.state], [200, "canceled"]);
    release();
    await pass;
    assert.deepEqual(n.core.store.listInbound().map((t) => t.quote), ["First question"], "a canceled question never reaches Nora");
    assert.deepEqual([s.core.store.getOutbound(id2)!.state, s.core.store.getOutbound(id2)!.remoteTaskId], ["canceled", null]);
  } finally { client.send = orig; await x.done(); }
});

test("a decline without a reason on a write error: 503, the card stays open, Sam never reads Declined, a retry saves and a restart keeps it", async () => {
  const x = await people();
  const { r, n, s, apiN, apiS } = x;
  try {
    const pv = await previewTo(apiS, s, n, "Lunch at noon?");
    const out = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await delivered(s, out);
    const inbound = n.core.store.listInbound().find((t) => t.senderTaskId === out)!;
    const held = blockFile(n, "inbox.json");
    const d = await apiN.call("POST", `inbox/${inbound.id}/decline`, {});
    assert.deepEqual([d.status, d.json.error], [503, "not-saved"]);
    assert.equal((await apiN.call("GET", `inbox/${inbound.id}`)).json.card.state, "received", "the card says what is on disk");
    r.clock.advance(61_000);
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(out)!.state, "delivered", "Sam does not read a decline that is not saved");
    held.unblock();
    const again = await apiN.call("POST", `inbox/${inbound.id}/decline`, {});
    assert.deepEqual([again.status, again.json.state], [200, "declined"]);
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(out)!.state, "declined");
    await apiN.close();
    n.flow.stop();
    await n.core.close();
    const back = await restartCore(r, n);
    try { assert.equal(back.store.getInbound(inbound.id)!.state, "declined", "after a restart: the decline that was shown as saved"); }
    finally { await back.close(); }
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("own Macs: a stop on a write error holds at once, but the other Mac keeps reading Working and the card says not saved until a retry saves", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, d);
  try {
    const pd = peerAt(a, d);
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "long job", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await delivered(a, t.id);
    await settle(a, d);
    const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    await pump(r, a, 15_000);
    assert.equal(a.core.store.getOutbound(t.id)!.state, "working");
    const held = blockFile(d, "inbox.json");
    const st = await api.call("POST", `inbox/${inbound.id}/stop`, {});
    assert.deepEqual([st.status, st.json?.error], [503, "not-saved"]);
    assert.equal(d.core.store.getInbound(inbound.id)!.state, "declined", "the stop holds in the process");
    const card = (await api.call("GET", `inbox/${inbound.id}`)).json.card;
    assert.deepEqual([card.state, card.declineSaved], ["declined", false], "the card says the stop is not saved");
    await pump(r, a, 15_000);
    assert.equal(a.core.store.getOutbound(t.id)!.state, "working", "the other Mac does not read a stop that is not saved");
    held.unblock();
    assert.equal((await api.call("POST", `inbox/${inbound.id}/stop`, {})).status, 200, "a retry saves");
    assert.equal("declineSaved" in (await api.call("GET", `inbox/${inbound.id}`)).json.card, false, "saved: the field is gone");
    await pump(r, a, 15_000);
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.declineText], ["declined", "Stopped by D"]);
  } finally { await api.close(); await r.close(); }
});

test("own Macs with the key from the app: the agent's answer and a stop are sealed where they are written; after a restart of the target the other Mac reads both", async () => {
  const key = appJwk();
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS, appKeys: { d: key } });
  const { a, d } = r.n;
  let d2: MultiplayerCore | null = null;
  try {
    await pairNodes(r, a, d);
    const pa = peerAt(d, a);
    await d.core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!);
    await d.core.setConfig({ ownControl: true });
    const SID_E = "eeeeeeee-5555-4555-8555-555555555555";
    d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    d.host.addSession({ sid: SID_E, name: "web", cwd: "/Users/nobody/work/northwind-web" });
    const pd = peerAt(a, d);
    const sendOwn = async (text: string, sid: string) => {
      const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: sid },
        mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
      await delivered(a, t.id);
      await settle(a, d);
      return { out: t.id, inbound: d.core.store.listInbound().find((x) => x.senderTaskId === t.id)! };
    };
    const t1 = await sendOwn("run the tests", SID_D);
    const t2 = await sendOwn("long job", SID_E);
    assert.deepEqual([d.core.store.getInbound(t1.inbound.id)!.state, d.core.store.getInbound(t2.inbound.id)!.state], ["working", "working"]);
    d.host.reply(SID_D, "All green.");
    d.host.stop(SID_D);
    await settle(a, d);
    assert.equal(d.core.store.getInbound(t1.inbound.id)!.state, "answered");
    const api = await routesOf(r, d);
    try { assert.equal((await api.call("POST", `inbox/${t2.inbound.id}/stop`, {})).status, 200); } finally { await api.close(); }
    assert.deepEqual([a.core.store.getOutbound(t1.out)!.state, a.core.store.getOutbound(t2.out)!.state].includes("answered"), false);
    // The target restarts (an update in the background) before the other Mac read either outcome.
    d.flow.stop();
    await d.core.close();
    d2 = new MultiplayerCore({ dir: d.dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0.0.0-test", now: r.clock.now, tickMs: 0 });
    await d2.acceptKey({ t: "multiplayer.key", v: 1, jwk: key });
    await d2.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: d.address, displayName: "D", selfLogin: d.login });
    (d as { core: MultiplayerCore }).core = d2;
    r.clock.advance(15_000);
    await a.core.tick();
    const o1 = a.core.store.getOutbound(t1.out)!, o2 = a.core.store.getOutbound(t2.out)!;
    assert.deepEqual([o1.state, o1.answer?.text ?? null], ["answered", "All green."], "the answer survives a restart of the target");
    assert.deepEqual([o2.state, o2.declineText], ["declined", "Stopped by D"], "the stop line survives a restart of the target");
  } finally { await r.close(); }
});

test("after the beta, with the key from the app: an agent's answer shortened in review is sealed where it is written; after a restart of the recipient the sender reads the shortened text", async () => {
  const key = appJwk();
  const r = await startFlowRig(["a", "b"], undefined, { appKeys: { b: key } });
  const { a, b } = r.n;
  let b2: MultiplayerCore | null = null;
  try {
    await pairNodes(r, a, b);
    await b.core.setConfig({ reviewAnswers: true });
    b.host.addSession({ sid: SID_D });
    const pv = await a.flow.outbound.preview({ to: peerAt(a, b).peerId, kind: "ask-agent", quote: "Run the migration", attachment: null, returnTo: null } as never);
    const t = a.flow.outbound.send(pv.previewToken!);
    await delivered(a, t.id);
    await settle(a, b);
    const inbound = b.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    const hash = b.flow.consent.consentHash(b.core.store.getInbound(inbound.id)!);
    await b.flow.consent.allow(inbound.id, { contentHash: hash, agent: SID_D });
    await settle(b);
    b.host.reply(SID_D, "Migration done.");
    b.host.stop(SID_D);
    await settle(a, b);
    assert.equal(b.core.store.getInbound(inbound.id)!.state, "answer-ready", "the person reviews it first");
    assert.equal((await b.flow.consent.send(inbound.id, { text: "Done." }) as { state: string }).state, "answered");
    // The recipient restarts (an update in the background) before the sender read the answer.
    b.flow.stop();
    await b.core.close();
    b2 = new MultiplayerCore({ dir: b.dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0.0.0-test", now: r.clock.now, tickMs: 0 });
    await b2.acceptKey({ t: "multiplayer.key", v: 1, jwk: key });
    await b2.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    (b as { core: MultiplayerCore }).core = b2;
    await pump(r, a);
    const o = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([o.state, o.answer?.text ?? null], ["answered", "Done."], "the reviewed answer survives a restart of the recipient");
  } finally { await r.close(); }
});

test("own Macs: a stop that failed to save and then reached the disk with a later write is read as saved: the other Mac reads the stop, the card drops declineSaved", async () => {
  const r = await ownRig();
  const { a, d } = r.n;
  const api = await routesOf(r, d);
  try {
    const pd = peerAt(a, d);
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "long job", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await delivered(a, t.id);
    await settle(a, d);
    const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    await pump(r, a, 15_000);
    assert.equal(a.core.store.getOutbound(t.id)!.state, "working");
    const held = blockFile(d, "inbox.json");
    const st = await api.call("POST", `inbox/${inbound.id}/stop`, {});
    assert.deepEqual([st.status, st.json?.error], [503, "not-saved"]);
    held.unblock();
    // Any later write of the inbox (another request, an answer, an expiry) writes the whole inbox from memory.
    const t2 = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "next job", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await delivered(a, t2.id);
    await d.core.store.flush();
    const disk = (JSON.parse(readFileSync(join(d.dir, "inbox.json"), "utf8")) as { tasks: { id: string; state: string; reason: string }[] }).tasks.find((x) => x.id === inbound.id)!;
    assert.deepEqual([disk.state, disk.reason], ["declined", "stopped"], "the stop is on disk");
    const card = (await api.call("GET", `inbox/${inbound.id}`)).json.card;
    assert.deepEqual([card.state, "declineSaved" in card], ["declined", false], "the card says saved");
    await pump(r, a, 15_000);
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.declineText], ["declined", "Stopped by D"], "the other Mac reads the stop");
    assert.equal((await api.call("POST", `inbox/${inbound.id}/stop`, {})).status, 200, "a retry still answers 200");
  } finally { await api.close(); await r.close(); }
});

test("a queued cancel that failed to save and then reached the disk with a later write of outbox.json is no longer shown as not saved", async () => {
  const x = await people();
  const { n, s, apiS } = x;
  try {
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: false, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const pv = await previewTo(apiS, s, n, "Are you there?");
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.previewToken })).json.task.id as string;
    await s.core.tick();
    assert.equal(s.core.store.getOutbound(id)!.state, "waiting-for-peer");
    const held = blockFile(s, "outbox.json");
    const c1 = await apiS.call("POST", `outbox/${id}/cancel`, {});
    assert.deepEqual([c1.status, c1.json.error], [503, "not-saved"]);
    held.unblock();
    // Another question is written to outbox.json, with the whole outbox from memory.
    const pv2 = await previewTo(apiS, s, n, "Or tomorrow?");
    assert.equal((await apiS.call("POST", "outbox/send", { previewToken: pv2.previewToken })).status, 200);
    await s.core.store.flush();
    const disk = new MultiplayerStore(s.dir);
    await disk.load();
    assert.equal(disk.getOutbound(id)!.state, "canceled", "the cancel is on disk");
    const row = (await apiS.call("GET", "outbox")).json.outbox.find((t: { id: string }) => t.id === id);
    assert.deepEqual([row.state, "cancelSaved" in row], ["canceled", false], "the row says saved");
    assert.equal((await apiS.call("GET", `outbox/${id}`)).json.task.cancelSaved, undefined);
    assert.equal((await apiS.call("POST", `outbox/${id}/cancel`, {})).status, 200, "a retry still answers 200");
  } finally { await x.done(); }
});

test("Multiplayer switched off while the queue's first send is on the way: no other transfer starts until it is on again, then the queue goes on", async () => {
  const r = await startFlowRig(["a", "b"]);
  try {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    const peer = a.core.trust.list().find((p) => p.address === b.address)!;
    const ids = ["first", "second", "third"].map((q) => a.core.enqueueOutbound({ peerId: peer.peerId, kind: "ask-person", quote: q, attachment: null, returnTo: null }).id);
    // Every transfer the queue could start is counted; the first send waits until it is released.
    const started: string[] = [];
    let release!: () => void;
    const gate = new Promise<void>((res) => { release = res; });
    let firstOn!: () => void;
    const firstStarted = new Promise<void>((res) => { firstOn = res; });
    const client = a.core.client as unknown as Record<string, (...x: unknown[]) => Promise<unknown>>;
    for (const m of ["send", "get", "cancel", "pair", "pairAccept"]) {
      const real = client[m].bind(a.core.client);
      client[m] = async (...x: unknown[]) => {
        started.push(m);
        if (started.length === 1) { firstOn(); await gate; }
        return real(...x);
      };
    }
    const pass = a.core.tick();
    await firstStarted;
    await a.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 50, enabled: false, selfAddress: a.address, displayName: "A", selfLogin: a.login });
    assert.equal(a.core.enabled, false);
    release();
    await pass;
    // Woken from every side while off: a poke, a tick, a pair confirmation wake-up, time passing.
    a.core.runner.poke(ids[1]);
    a.core.runner.wakePeer(peer.peerId);
    r.clock.advance(60_000);
    await a.core.tick();
    await a.core.runner.tick();
    await new Promise((x) => setTimeout(x, 30));
    assert.deepEqual(started, ["send"], "only the send already on the way");
    // On again: the queue goes on.
    await a.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 51, enabled: true, selfAddress: a.address, displayName: "A", selfLogin: a.login });
    await a.core.tick();
    for (const id of ids.slice(1)) await delivered(a, id);
    assert.ok(started.filter((m) => m === "send").length >= 3);
  } finally { await r.close(); }
});

test("Multiplayer switched off while an owed pairing message is on the way: the message owed to the next pair does not start", async () => {
  const r = await startFlowRig(["a", "b", "c"]);
  try {
    const { a, b, c } = r.n;
    await pairNodes(r, a, b);
    await pairNodes(r, a, c);
    // Both pairs are owed an answer to their invite (as after a restart while it was not delivered yet).
    for (const p of a.core.trust.list()) {
      a.core.trust.byId(p.peerId)!.inviteId = "R".repeat(22);
      a.core.trust.setOwed(p.peerId, { owedAcceptUntil: r.clock.now() + 60_000 });
    }
    const started: string[] = [];
    let release!: () => void;
    const gate = new Promise<void>((res) => { release = res; });
    let firstOn!: () => void;
    const firstStarted = new Promise<void>((res) => { firstOn = res; });
    (a.core.client as unknown as { pairAccept: (...x: unknown[]) => Promise<unknown> }).pairAccept = async (address: unknown) => {
      started.push(String(address));
      if (started.length === 1) { firstOn(); await gate; }
      return { kind: "network", why: "connect" };
    };
    const tick = a.core.tick();
    await firstStarted;
    await a.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 60, enabled: false, selfAddress: a.address, displayName: "A", selfLogin: a.login });
    release();
    await tick;
    assert.equal(started.length, 1, `only the message already on the way: ${started.join(", ")}`);
  } finally { await r.close(); }
});

test("etap 1 fields on disk: a valid lastTry, remote wait, remote deadline and exec wait are read back; anything else is dropped; an older file without them reads as before", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mp-etap1-"));
  try {
    const out = (id: string, extra: Record<string, unknown>) => ({ id, peerId: "peer_0000000000000001", kind: "ask-person", quote: "q", attachment: null, contentHash: "h",
      returnTo: null, depth: 0, chainParent: null, referenceTaskIds: [], state: "held", heldReason: "not-paired", failReason: null, declineText: null,
      remoteTaskId: null, messageId: `m${id}`, attempts: 1, nextAttemptAt: 0, pollDelayMs: 0, createdAt: 1, lastContactAt: null, statusAt: {}, answer: null,
      delivery: null, ...extra });
    writeFileSync(join(dir, "outbox.json"), JSON.stringify({ v: 1, tasks: [
      out("o1", { lastTry: { at: 5, why: "repair" }, remoteWait: "busy", remoteDecideBy: 600_000 }),
      out("o2", { lastTry: { at: 5, why: "asleep" }, remoteWait: "<script>", remoteDecideBy: -1 }),
      out("o3", { lastTry: "offline", remoteWait: 7, remoteDecideBy: "soon" }),
      out("o4", {}),
    ] }));
    const inn = (id: string, extra: Record<string, unknown>) => ({ id, owner: "sam@example.test", peerId: "peer_0000000000000001", senderTaskId: `s${id}`, contextId: "c",
      messageId: `m${id}`, kind: "ask-agent", quote: "q", attachment: null, contentHash: "h", depth: 0, parentLogin: null, referenceTaskIds: [], hasReturnTo: false,
      state: "allowed", reason: null, declineText: null, decideBy: 9, deliveredAt: 1, seenAt: null, allowedAt: 2, workingAt: null, answeredAt: null, updatedAt: 2,
      agentSid: null, promptMarker: null, answer: null, ...extra });
    writeFileSync(join(dir, "inbox.json"), JSON.stringify({ v: 1, tasks: [
      inn("i1", { execWait: { reason: "draft", since: 3, tries: 4 } }),
      inn("i2", { execWait: { reason: "Draft!", since: 3, tries: 4 } }),
      inn("i3", { execWait: [1, 2] }),
      inn("i4", {}),
    ] }));
    const store = new MultiplayerStore(dir);
    await store.load();
    const o = (id: string) => store.getOutbound(id)!;
    assert.deepEqual([o("o1").lastTry, o("o1").remoteWait, o("o1").remoteDecideBy], [{ at: 5, why: "repair" }, "busy", 600_000]);
    for (const id of ["o2", "o3"]) assert.deepEqual([o(id).lastTry, o(id).remoteWait, o(id).remoteDecideBy], [null, null, null], id);
    assert.deepEqual(["lastTry" in o("o4"), "remoteWait" in o("o4"), "remoteDecideBy" in o("o4")], [false, false, false], "an older file stays as it was");
    const i = (id: string) => store.getInbound(id)!;
    assert.deepEqual(i("i1").execWait, { reason: "draft", since: 3, tries: 4 });
    assert.equal(i("i2").execWait, null);
    assert.equal(i("i3").execWait, null);
    assert.equal("execWait" in i("i4"), false);
  } finally { rmTemp(dir); }
});

// ── Etap 1: pair lifecycle across a restart (sealed cores, as the real service) ──

test("Remove answers at once; the removal record and the owed notice are on disk and survive a restart, which sends the notice once the other Mac is back", async () => {
  const x = await people();
  const { r, n, s, apiS } = x;
  try {
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: false, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const t0 = Date.now();
    const res = await apiS.call("POST", "peers/remove", { peerId: peerAt(s, n).peerId });
    assert.equal(res.status, 200);
    assert.ok(Date.now() - t0 < 2_000, "Remove never waits on the other Mac");
    await s.core.byes;
    await s.core.trust.flush();
    const raw = JSON.parse(readFileSync(join(s.dir, "peers.json"), "utf8"));
    assert.deepEqual(raw.removed.map((m: { login: string; byeOwedUntil?: number }) => [m.login, typeof m.byeOwedUntil]), [[n.login, "number"]]);
    x.s.flow.stop();
    await s.core.close();
    const back = await restartCore(r, s);
    try {
      assert.equal(back.trust.removedFor(n.login, n.core.signer.keyId()), true);
      await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: true, selfAddress: n.address, displayName: "N", selfLogin: n.login });
      await back.tick();
      assert.equal(peerAt(n, s).gone?.by, "peer", "the notice arrived after the restart");
      assert.equal(back.trust.removals()[0].byeOwedUntil, undefined);
    } finally { await back.close(); }
  } finally { await x.done(); }
});

test("a repair exchange is sealed and survives a restart: the other Mac's one click completes it on the same pair, which stays sealed and active", async () => {
  const x = await people();
  const { r, n, s } = x;
  try {
    const ps = peerAt(s, n).peerId;
    // N lost its record of S (no Remove): S's question waits and S asks to pair again by itself.
    const store = n.core.trust as unknown as { peers: { address: string }[] };
    store.peers = store.peers.filter((p) => p.address !== s.address);
    await s.core.createOutbound({ peerId: ps, kind: "ask-person", quote: "Still there?", attachment: null, returnTo: null });
    await s.core.tick();
    const open = s.core.trust.byId(ps)!;
    assert.ok(open.repairInviteId && open.expectSeal, "the exchange and its sealed expected key");
    await s.core.trust.flush();
    x.s.flow.stop();
    await s.core.close();
    const back = await restartCore(r, s);
    // The stand-ins in front of S now reach the restarted service.
    (s as { core: MultiplayerCore }).core = back;
    try {
      assert.equal(back.trust.byId(ps)!.repairInviteId, open.repairInviteId, "kept across the restart");
      const card = peerAt(n, s);
      assert.equal(card.state, "invited-in");
      await n.core.accept(mintHumanApproval({ pid: 1, kind: "human", supervisor: true }, "accept", card.peerId, r.clock.now(), { sealed: true })!, card.peerId, card.keyId!);
      const p = back.trust.byId(ps)!;
      assert.deepEqual([p.state, p.untrusted ?? null, p.repairInviteId ?? null, p.keyId], ["active", null, null, open.keyId]);
      await back.trust.flush();
      // Read once more from disk: the seal of the pair still proves it.
      const disk = new FileTrustStore(s.dir, r.clock.now);
      await disk.load();
      assert.equal(disk.byId(ps)!.state, "active");
      await back.tick();
      assert.ok(n.core.store.listInbound().some((t) => t.quote === "Still there?"), "the question went");
    } finally { await back.close(); }
  } finally { await x.done(); }
});
