/** Multiplayer stage 1c ("Your Macs"): several Macs of one person share a Tailscale login. The identity of a pair is its
 *  key, tasks belong to the pair, and the role `own` lets one of them send prompts to agents of another. In-process
 *  instances with real HTTP, stand-ins for `tailscale serve`, a fake clock and a stand-in host. Ports are chosen by the OS. */
import test from "node:test";
import assert from "node:assert/strict";
import { KeySigner } from "./signer";
import { PeerClient } from "./peer-client";
import { mintHumanApproval } from "./trust-store";
import { delivered, HUMAN, pairNodes, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";

/** a and d are two Macs of one person (one login); b is another person. */
const LOGINS = { d: "a@example.test" };

const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;

async function askPerson(r: FlowRig, from: FlowNode, to: FlowNode, quote: string) {
  const t = from.core.enqueueOutbound({ peerId: peerAt(from, to).peerId, kind: "ask-person", quote, attachment: null, returnTo: null });
  await delivered(from, t.id);
  await settle(...Object.values(r.n));
  return from.core.store.getOutbound(t.id)!;
}

test("two Macs of one login: the second is a new pair (no key-changed) and neither sees the other's tasks", async () => {
  const r = await startFlowRig(["a", "d", "b"], undefined, { logins: LOGINS });
  try {
    const { a, d, b } = r.n;
    await pairNodes(r, a, b);
    await pairNodes(r, d, b);
    const atB = b.core.trust.list();
    assert.equal(atB.length, 2, "two pairs with one login");
    assert.ok(atB.every((p) => p.state === "active"), "no key-changed for the second Mac");
    assert.notEqual(peerAt(b, a).keyId, peerAt(b, d).keyId);
    const out = await askPerson(r, a, b, "Only for A");
    assert.equal(out.state, "delivered");
    const keyB = peerAt(d, b).key!;
    const list = await d.core.client.list(b.address, keyB);
    assert.equal(list.kind, "ok");
    assert.equal(((list as { json: { tasks?: unknown[] } }).json.tasks ?? []).length, 0, "D does not list A's tasks");
    const get = await d.core.client.get(b.address, keyB, out.remoteTaskId!);
    assert.equal(get.kind === "error" ? get.status : 0, 404, "D cannot read A's task");
    const own = await a.core.client.get(b.address, peerAt(a, b).key!, out.remoteTaskId!);
    assert.equal(own.kind, "ok", "A still reads it");
    // The same message id from the other Mac is a separate request, not a duplicate of A's.
    assert.equal(b.core.store.findInboundByMessage(peerAt(b, d).peerId, out.messageId), null);
  } finally { await r.close(); }
});

test("a known login with a new key: key change only from the address of that pair, a new invite from another address", async () => {
  const r = await startFlowRig(["a", "d", "b"], undefined, { logins: LOGINS });
  try {
    const { a, d, b } = r.n;
    await pairNodes(r, a, b);
    // Same login, same address, other key → key-changed (stage 1 behaviour kept).
    const forged = KeySigner.generate();
    const body = { v: 1, displayName: "A", address: a.address, key: forged.publicJwk(), invite: "K".repeat(22) };
    const client = new PeerClient({ signer: forged, now: r.clock.now,
      connect: () => ({ protocol: "http:", host: "127.0.0.1", port: r.rig.serve("a", "b").port }) });
    const res = await client.pair(b.address, body);
    assert.equal(res.kind === "refused" || res.kind === "error" ? res.status : 0, 403);
    assert.equal(peerAt(b, a).state, "key-changed");
    // The pinned key still works: the candidate is dropped.
    await askPerson(r, a, b, "still me");
    assert.equal(peerAt(b, a).state, "active");
    // Same login from D's address → a new pair, A's pair untouched.
    const inv = await d.core.invite(mintHumanApproval(HUMAN, "invite", b.address, r.clock.now())!, { address: b.address, displayName: "B" });
    assert.equal(inv.delivered, true);
    assert.equal(peerAt(b, d).state, "invited-in");
    assert.equal(peerAt(b, a).state, "active");
  } finally { await r.close(); }
});

// ── role `own`: given only by a human on the target Mac, same login, pinned key ──

import { createServer, request, type Server } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { LocalRoutes } from "./local-routes";
import { listenLocal } from "./testing/harness";
import { TrustError } from "./trust-store";

const AGENT: PeerInfo = { pid: 9, kind: "agent", agent: "claude", agentSid: "aaaaaaaa-9999-4999-8999-999999999999" } as PeerInfo;

interface Api { call(method: string, path: string, body?: unknown): Promise<{ status: number; json: any }>; who: { peer: PeerInfo }; close(): Promise<void> }

async function routesOf(r: FlowRig, node: FlowNode): Promise<Api> {
  const routes = new LocalRoutes(node.core, r.clock.now);
  node.flow.install(routes);
  const who = { peer: HUMAN as PeerInfo };
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...who.peer })); });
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
  return { call, who, close: () => new Promise((res) => { srv.closeAllConnections?.(); srv.close(() => res()); }) };
}

test("role own: only a human on the target Mac, only an active pair of the same login, only with the pinned key", async () => {
  const r = await startFlowRig(["a", "d", "b"], undefined, { logins: LOGINS });
  const api = await routesOf(r, r.n.d);
  try {
    const { a, d, b } = r.n;
    await pairNodes(r, a, d);
    await pairNodes(r, b, d);
    const pa = peerAt(d, a), pb = peerAt(d, b);
    api.who.peer = AGENT;
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).status, 403, "an agent cannot give the role");
    api.who.peer = { pid: 7, kind: "unknown" } as PeerInfo;
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).status, 403, "unidentified caller");
    api.who.peer = HUMAN;
    const other = await api.call("POST", "peers/own", { peerId: pb.peerId, keyId: pb.keyId, on: true });
    assert.deepEqual([other.status, other.json.error], [409, "not-own-login"], "another person's pair can never be own");
    const wrongKey = await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: KeySigner.generate().keyId(), on: true });
    assert.deepEqual([wrongKey.status, wrongKey.json.error], [409, "key-mismatch"], "the key the human compared must be the pinned one");
    assert.equal(d.core.trust.byId(pa.peerId)!.role ?? "person", "person");
    // Without the login of this Mac in the frame the role is impossible.
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: true, selfAddress: d.address, displayName: "D" });
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).json.error, "not-own-login");
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: true, selfAddress: d.address, displayName: "D", selfLogin: "a@example.test" });
    // Paused pair: no role.
    d.core.trust.setState(mintHumanApproval(HUMAN, "pause", pa.peerId, r.clock.now())!, pa.peerId, "paused");
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).json.error, "bad-state");
    d.core.trust.setState(mintHumanApproval(HUMAN, "resume", pa.peerId, r.clock.now())!, pa.peerId, "active");
    const ok = await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.peer.role, "own");
    assert.equal(ok.json.peer.sameLogin, true);
    // The store itself refuses without a human approval.
    assert.throws(() => d.core.trust.grantOwn(null as never, pa.peerId, pa.keyId!, "a@example.test"), TrustError);
    assert.throws(() => d.core.trust.grantOwn(mintHumanApproval(AGENT, "own", pa.peerId, r.clock.now()) as never, pa.peerId, pa.keyId!, "a@example.test"), TrustError);
    // Without an installation key from the app the role is refused (a key file could be read by an agent).
    const ready = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(d.core), "ownReady")!;
    Object.defineProperty(d.core, "ownReady", { get: () => false, configurable: true });
    assert.equal((await api.call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).json.error, "own-needs-stage-2");
    Object.defineProperty(d.core, "ownReady", ready);
    // Off: lowering trust.
    const off = await api.call("POST", "peers/own", { peerId: pa.peerId, on: false });
    assert.equal(off.json.peer.role, "person");
    // The switch is separate and off by default.
    assert.equal((await api.call("GET", "status")).json.ownControl, false);
    api.who.peer = AGENT;
    assert.equal((await api.call("POST", "settings", { ownControl: true })).status, 403);
    api.who.peer = HUMAN;
    assert.equal((await api.call("POST", "settings", { ownControl: true })).json.settings.ownControl, true);
    assert.equal(d.core.store.config().acceptRequests, true, "separate from acceptRequests");
  } finally { await api.close(); await r.close(); }
});

test("role own is dropped by a key change and stays dropped after the new key is confirmed", async () => {
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS });
  try {
    const { a, d } = r.n;
    await pairNodes(r, a, d);
    const pa = peerAt(d, a);
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
    assert.equal(d.core.trust.byId(pa.peerId)!.role, "own");
    const fresh = KeySigner.generate();
    assert.equal(d.core.trust.markKeyChanged(pa.peerId, fresh.publicJwk())!.role, "person", "key change drops the role");
    const c = d.core.trust.confirmKey(mintHumanApproval(HUMAN, "confirm-key", pa.peerId, r.clock.now())!, pa.peerId, fresh.keyId());
    assert.equal(c.role, "person", "a confirmed new key does not bring the role back");
    // And a dropped candidate (the pinned key proved alive) does not restore it either.
    const again = d.core.trust.byId(pa.peerId)!;
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, again.keyId!, d.core.selfLogin);
    d.core.trust.markKeyChanged(pa.peerId, KeySigner.generate().publicJwk());
    assert.equal((await d.core.trust.dropKeyCandidate(pa.peerId))!.role, "person");
    await d.core.trust.flush();
  } finally { await r.close(); }
});

// ── own-prompt: no card, guarded at the gate, limited, interruptible ──

import { readFileSync, readdirSync } from "node:fs";
import { buildSendBody } from "./outbox-runner";
import { parseSendMessage } from "./schema";
import { EXT_MP, EXT_OWN, EXT_SIG, OWN_PER_MIN, OWN_TTL_MS } from "./constants";
import type { OutboundTask } from "./types";

const SID_D = "dddddddd-4444-4444-8444-444444444444";

/** a controls d (role own on d for a, switch on); b is another person paired with d. */
async function ownRig(names = ["a", "d", "b"]): Promise<FlowRig> {
  const r = await startFlowRig(names, undefined, { logins: LOGINS });
  const { a, d } = r.n;
  await pairNodes(r, a, d);
  if (r.n.b) await pairNodes(r, r.n.b, d);
  const pa = peerAt(d, a);
  await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
  d.core.store.setConfig({ ownControl: true });
  d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
  return r;
}

function ownSend(r: FlowRig, from: FlowNode, to: FlowNode, text: string, sid = SID_D): OutboundTask {
  const peerId = peerAt(from, to).peerId;
  return from.core.enqueueOutbound({ peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: sid },
    mintHumanApproval(HUMAN, "own-send", peerId, r.clock.now()));
}

async function ownDelivered(r: FlowRig, from: FlowNode, text: string, to = r.n.d) {
  const t = ownSend(r, from, to, text);
  await delivered(from, t.id);
  await settle(...Object.values(r.n));
  return { out: from.core.store.getOutbound(t.id)!, inbound: to.core.store.listInbound().find((x) => x.senderTaskId === t.id) ?? null };
}

const journal = (n: FlowNode): string => readdirSync(n.dir).filter((f) => f.startsWith("log-")).map((f) => readFileSync(`${n.dir}/${f}`, "utf8")).join("");

test("own-prompt: runs without a card through caller own, live view on, answer back; trail and journal on both sides", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const { out, inbound } = await ownDelivered(r, a, "Run the unit tests and tell me the count.");
    assert.equal(out.state === "delivered" || out.state === "working" || out.state === "allowed", true, out.state);
    assert.ok(inbound, "task created at D");
    assert.equal(inbound!.kind, "own-prompt");
    const now = d.core.store.getInbound(inbound!.id)!;
    assert.equal(now.state, "working", "no card: approved by the role, handed off at once");
    const send = d.host.sends.at(-1)!;
    assert.equal(send.caller, "own");
    assert.match(send.text, /^\[modularOS\] From your Mac A \(MP-[a-z2-7]{12}\)\nRun the unit tests/);
    assert.equal(now.live, "on", "live view runs (the tap started)");
    assert.deepEqual(d.flow.controlOf(SID_D)?.byName, "A", "trail: controlled by A");
    assert.equal(d.flow.originOf(SID_D), null, "not shown as another person's request");
    d.host.reply(SID_D, "412 tests passed.");
    d.host.stop(SID_D);
    await settle(d);
    assert.equal(d.core.store.getInbound(inbound!.id)!.state, "answered", "no review step for own");
    for (let i = 0; i < 5 && a.core.store.getOutbound(out.id)!.state !== "answered"; i++) { r.clock.advance(15_000); await a.core.tick(); }
    assert.equal(a.core.store.getOutbound(out.id)!.answer?.text, "412 tests passed.");
    assert.equal(d.flow.controlOf(SID_D), null, "trail ends with the turn");
    await Promise.all([a.core.journal.flush(), d.core.journal.flush()]);
    assert.match(journal(d), /"ev":"in\.own\.received".*Run the unit tests/);
    assert.match(journal(d), /"ev":"in\.own\.control"/);
    assert.match(journal(d), /"ev":"in\.answer".*412 tests passed/);
    assert.match(journal(a), /"ev":"out\.created".*"kind":"own-prompt".*Run the unit tests/);
  } finally { await r.close(); }
});

test("own-prompt is refused (signed own-off, no task) without the role, with the switch off, without selfLogin, after a key change and after revoke", async () => {
  const r = await ownRig(["a", "d"]);
  try {
    const { a, d } = r.n;
    const pa = () => peerAt(d, a);
    const refused = async (label: string) => {
      const before = d.core.store.listInbound().length;
      const { out } = await ownDelivered(r, a, `try ${label}`);
      assert.deepEqual([out.state, out.failReason], ["failed", "own-off"], label);
      assert.equal(d.core.store.listInbound().length, before, `${label}: nothing created`);
    };
    d.core.store.setConfig({ ownControl: false });
    await refused("switch off");
    d.core.store.setConfig({ ownControl: true });
    d.core.trust.dropOwn(pa().peerId);
    await refused("no role");
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa().peerId, r.clock.now())!, pa().peerId, pa().keyId!, d.core.selfLogin);
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 9, enabled: true, selfAddress: d.address, displayName: "D" });
    await refused("no selfLogin on the target");
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 10, enabled: true, selfAddress: d.address, displayName: "D", selfLogin: "a@example.test" });
    // The pair is still own: the next prompt works.
    const ok = await ownDelivered(r, a, "works again");
    assert.ok(ok.inbound, "accepted with every condition met");
    // Revoke from the controlling Mac lowers trust on the target.
    const rv = await a.core.client.ownRevoke(d.address, peerAt(a, d).key!);
    assert.equal(rv.kind, "ok");
    assert.equal(pa().role, "person");
    await refused("after revoke");
    // Key change then confirmation: the role is gone.
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa().peerId, r.clock.now())!, pa().peerId, pa().keyId!, d.core.selfLogin);
    const fresh = KeySigner.generate();
    d.core.trust.markKeyChanged(pa().peerId, fresh.publicJwk());
    d.core.trust.confirmKey(mintHumanApproval(HUMAN, "confirm-key", pa().peerId, r.clock.now())!, pa().peerId, fresh.keyId());
    assert.equal(pa().role, "person");
  } finally { await r.close(); }
});

test("own-prompt from another person is refused even if a record were marked own (login must equal selfLogin)", async () => {
  const r = await ownRig();
  try {
    const { b, d } = r.n;
    const pb = peerAt(d, b);
    // Defense in depth: plant the role on another person's pair directly in memory.
    (d.core.trust as unknown as { peers: { peerId: string; role?: string }[] }).peers.find((p) => p.peerId === pb.peerId)!.role = "own";
    const t: OutboundTask = { ...ownSend(r, r.n.a, d, "template"), messageId: "mpm_000000000000000000000c01" };
    const res = await b.core.client.send(d.address, peerAt(b, d).key!, buildSendBody(t, r.clock.now()), { own: true });
    assert.equal(res.kind === "error" ? (res.json as { error?: string }).error : res.kind, "own-off");
    // And B's own route to enqueue it is closed: B's pair to D is not B's own login.
    assert.throws(() => b.core.enqueueOutbound({ peerId: peerAt(b, d).peerId, kind: "own-prompt", quote: "x", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", peerAt(b, d).peerId, r.clock.now())), /not-own-mac/);
    assert.equal(d.core.store.listInbound().filter((x) => x.kind === "own-prompt").length, 0);
  } finally { await r.close(); }
});

test("own-prompt: stale sentAt refused; 30 per minute per pair; enqueue needs a human own-send approval and no chain", async () => {
  const r = await ownRig(["a", "d"]);
  try {
    const { a, d } = r.n;
    const keyD = peerAt(a, d).key!;
    const t = ownSend(r, a, d, "template");
    a.core.runner.stop();
    const body = (sentAt: number, i: number) => buildSendBody({ ...t, messageId: `mpm_${String(i).padStart(24, "0")}` }, sentAt);
    const stale = await a.core.client.send(d.address, keyD, body(r.clock.now() - OWN_TTL_MS - 1000, 1), { own: true });
    assert.equal(stale.kind === "error" ? (stale.json as { error?: string }).error : stale.kind, "own-off", "sentAt older than 10 min");
    const ahead = await a.core.client.send(d.address, keyD, body(r.clock.now() + 5 * 60_000, 2), { own: true });
    assert.equal(ahead.kind === "error" ? (ahead.json as { error?: string }).error : ahead.kind, "own-off", "sentAt from the future");
    // Without the extension header the own-prompt body is malformed; the extension without own-prompt too.
    const noExt = await a.core.client.send(d.address, keyD, body(r.clock.now(), 3));
    assert.equal(noExt.kind === "error" ? noExt.status : 0, 400);
    let okCount = 0, limited = 0;
    for (let i = 0; i < OWN_PER_MIN + 3; i++) {
      const res = await a.core.client.send(d.address, keyD, body(r.clock.now(), 100 + i), { own: true });
      if (res.kind === "ok") okCount++;
      else if (res.kind === "refused" && res.status === 429) limited++;
    }
    assert.equal(okCount, OWN_PER_MIN - 2, "the two stale ones counted against the minute as well");
    assert.ok(limited >= 3, "over the limit = 429");
    r.clock.advance(61_000);
    assert.equal((await a.core.client.send(d.address, keyD, body(r.clock.now(), 900), { own: true })).kind, "ok", "next minute");
    // Enqueue guards (confused deputy): no approval, wrong action, a chain or a reference never make an own-prompt.
    const peerId = peerAt(a, d).peerId;
    const base = { peerId, kind: "own-prompt" as const, quote: "x", attachment: null, returnTo: null, ownSid: SID_D };
    assert.throws(() => a.core.enqueueOutbound(base), /no-approval/);
    assert.throws(() => a.core.enqueueOutbound(base, mintHumanApproval(HUMAN, "settings", peerId, r.clock.now())), /no-approval/);
    assert.throws(() => a.core.enqueueOutbound(base, mintHumanApproval(AGENT, "own-send", peerId, r.clock.now())), /no-approval/);
    assert.throws(() => a.core.enqueueOutbound({ ...base, depth: 1, chainParent: "mpt_x", referenceTaskIds: ["mpt_x"] }, mintHumanApproval(HUMAN, "own-send", peerId, r.clock.now())), /own-no-chain/);
    assert.throws(() => a.core.enqueueOutbound({ ...base, kind: "ask-agent" }, mintHumanApproval(HUMAN, "own-send", peerId, r.clock.now())), /own-sid/);
    // The wire format: an own-prompt never carries a chain, a reference or a file.
    const msg = body(r.clock.now(), 5) as { message: Record<string, unknown> };
    assert.deepEqual(parseSendMessage(msg).meta.own, { sid: SID_D });
    assert.throws(() => parseSendMessage({ ...msg, message: { ...msg.message, referenceTaskIds: ["mpt_1"] } }));
    assert.throws(() => parseSendMessage({ ...msg, message: { ...msg.message, extensions: [EXT_MP, EXT_SIG] } }), /metadata/);
    const asked = buildSendBody({ ...t, kind: "ask-agent" }, r.clock.now()) as { message: Record<string, unknown> };
    assert.throws(() => parseSendMessage({ ...asked, message: { ...asked.message, extensions: [EXT_MP, EXT_SIG, EXT_OWN] } }), /metadata/);
  } finally { await r.close(); }
});

test("own-prompt: cancel from the controlling Mac interrupts the turn (Esc); agents listed without content; 10 min silent = unreachable", async () => {
  const r = await ownRig(["a", "d"]);
  try {
    const { a, d } = r.n;
    const { out, inbound } = await ownDelivered(r, a, "long job");
    assert.equal(d.core.store.getInbound(inbound!.id)!.state, "working");
    a.core.store.updateOutbound(out.id, { state: "canceling", nextAttemptAt: r.clock.now() });
    await a.core.tick();
    await settle(d);
    assert.equal(d.core.store.getInbound(inbound!.id)!.state, "canceled");
    assert.deepEqual(d.host.interrupts, [SID_D], "Esc to the session");
    assert.equal(a.core.store.getOutbound(out.id)!.state, "canceled");
    // Agent list: names, folder, state; no transcript, no paths.
    d.host.addSession({ sid: "eeeeeeee-5555-4555-8555-555555555555", name: "codex", agent: "codex", idle: false, pending: true });
    const list = await a.core.client.ownAgents(d.address, peerAt(a, d).key!);
    assert.equal(list.kind, "ok");
    const rows = (list as { json: { agents: Record<string, unknown>[] } }).json.agents;
    assert.deepEqual(Object.keys(rows[0]).sort(), ["agent", "canTake", "name", "pending", "project", "sid", "state"]);
    assert.equal(rows[0].project, "northwind-api", "folder name, never a path");
    assert.equal(JSON.stringify(rows).includes("/Users/"), false);
    assert.equal(rows[1].canTake, false);
    d.core.store.setConfig({ ownControl: false });
    const off = await a.core.client.ownAgents(d.address, peerAt(a, d).key!);
    assert.equal(off.kind === "error" ? (off.json as { error?: string }).error : off.kind, "own-off");
    // A Mac that never answers: the own-prompt fails as unreachable after 10 minutes, not 24 h.
    await d.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 20, enabled: false, selfAddress: d.address, displayName: "D", selfLogin: "a@example.test" });
    const t = ownSend(r, a, d, "anyone there?");
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "waiting-for-peer");
    r.clock.advance(OWN_TTL_MS + 1000);
    a.core.store.updateOutbound(t.id, { nextAttemptAt: r.clock.now() });
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.failReason], ["failed", "unreachable"]);
  } finally { await r.close(); }
});

// ── controlling side: human-only routes; no third person reaches our Macs through us ──

const SID_A = "aaaaaaaa-1111-4111-8111-111111111111";

test("controller routes own/*: human only; list, agents, preview, send, revoke; a strong secret blocks", async () => {
  const r = await ownRig(["a", "d", "b"]);
  const api = await routesOf(r, r.n.a);
  try {
    const { a, d, b } = r.n;
    await pairNodes(r, a, b);
    const toD = peerAt(a, d).peerId;
    api.who.peer = AGENT;
    for (const [m, p, body] of [["GET", "own"], ["GET", `own/${toD}/agents`], ["POST", "own/preview", { to: toD, sid: SID_D, text: "x" }],
      ["POST", "own/send", { previewToken: `mpw_${"0".repeat(36)}` }], ["POST", `own/${toD}/revoke`, {}]] as const) {
      assert.equal((await api.call(m, p, body)).status, 403, `agent: ${m} ${p}`);
    }
    api.who.peer = HUMAN;
    const macs = (await api.call("GET", "own")).json.macs;
    assert.deepEqual(macs.map((x: { peerId: string }) => x.peerId), [toD], "only Macs of this login, never another person");
    const agents = await api.call("GET", `own/${toD}/agents`);
    assert.equal(agents.json.agents[0].project, "northwind-api");
    assert.equal((await api.call("POST", "own/preview", { to: peerAt(a, b).peerId, sid: SID_D, text: "x" })).json.error, "not-own-mac");
    const secret = ["ghp_", "A1b2C3d4E5f6G7h8I9j0", "K1l2M3n4O5p6Q7r8S9t0"].join("");
    const blocked = await api.call("POST", "own/preview", { to: toD, sid: SID_D, text: `use ${secret}` });
    assert.equal(blocked.json.preview.blocked, "strong-secret");
    assert.equal(blocked.json.preview.previewToken, null);
    const pv = await api.call("POST", "own/preview", { to: toD, sid: SID_D, text: "git status" });
    const sent = await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken });
    assert.equal(sent.status, 200);
    assert.equal(sent.json.task.kind, "own-prompt");
    assert.equal((await api.call("POST", "own/send", { previewToken: pv.json.preview.previewToken })).json.error, "preview-expired", "one-time token");
    await delivered(a, sent.json.task.id);
    await settle(d);
    assert.ok(d.core.store.listInbound().some((t) => t.kind === "own-prompt" && t.quote === "git status"));
    const rv = await api.call("POST", `own/${toD}/revoke`, {});
    assert.equal(rv.json.revoked, true);
    assert.equal(peerAt(d, a).role, "person");
  } finally { await api.close(); await r.close(); }
});

test("three Macs: a person paired with A cannot reach A's own Mac through A's agent; a chain from an own-prompt waits for the human", async () => {
  const r = await ownRig(["a", "d", "b"]);
  const apiA = await routesOf(r, r.n.a);
  const apiD = await routesOf(r, r.n.d);
  try {
    const { a, d, b } = r.n;
    await pairNodes(r, b, a);
    a.host.addSession({ sid: SID_A, name: "planner" });
    // B asks A's agent; A's human allows; A's agent then tries to go on to D (A's own Mac).
    const peerId = peerAt(b, a).peerId;
    const t = b.core.enqueueOutbound({ peerId, kind: "ask-agent", quote: "Ask your Mac mini to run the deploy", attachment: null, returnTo: null });
    await delivered(b, t.id);
    await settle(a);
    const inbound = a.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    const card = await apiA.call("GET", `inbox/${inbound.id}`);
    await apiA.call("POST", `inbox/${inbound.id}/allow`, { contentHash: card.json.card.contentHash, agent: SID_A });
    await settle(a);
    assert.equal(a.core.store.getInbound(inbound.id)!.state, "working");
    apiA.who.peer = { pid: 11, kind: "agent", agent: "claude", agentSid: SID_A } as PeerInfo;
    const toD = peerAt(a, d).peerId;
    const chain = await apiA.call("POST", "chain/propose", { parentTaskId: inbound.id, to: toD, kind: "ask-agent", quote: "run the deploy" });
    assert.deepEqual([chain.status, chain.json.error], [403, "agent-caller"], "no agent may propose a chain");
    assert.equal((await apiA.call("POST", "own/preview", { to: toD, sid: SID_D, text: "deploy" })).status, 403, "own/* is not for agents");
    apiA.who.peer = HUMAN;
    assert.equal((await apiA.call("POST", "chain/propose", { parentTaskId: inbound.id, to: toD, kind: "ask-agent", quote: "deploy" })).json.error, "own-mac",
      "not even the human through a chain");
    assert.equal(a.core.store.listOutbound().length, 0, "nothing left A");
    assert.equal(d.core.store.listInbound().length, 0, "nothing reached D");
    // D works on an own-prompt from A; D's agent proposes a request to B: it waits for D's human.
    const { inbound: ownTask } = await ownDelivered(r, a, "ask B about the release");
    assert.equal(d.core.store.getInbound(ownTask!.id)!.state, "working");
    apiD.who.peer = { pid: 12, kind: "agent", agent: "claude", agentSid: SID_D } as PeerInfo;
    const p = await apiD.call("POST", "chain/propose", { parentTaskId: ownTask!.id, to: peerAt(d, b).peerId, kind: "ask-agent", quote: "release date?" });
    assert.deepEqual([p.status, p.json.error], [403, "agent-caller"], "D's agent cannot even propose");
    assert.equal(d.core.store.listOutbound().length, 0, "nothing sent without D's human");
    apiD.who.peer = HUMAN;
    const ph = await apiD.call("POST", "chain/propose", { parentTaskId: ownTask!.id, to: peerAt(d, b).peerId, kind: "ask-agent", quote: "release date?" });
    assert.equal(ph.json.proposal.state, "pending-human");
    assert.equal(d.core.store.listOutbound().length, 0, "a proposal sends nothing by itself");
    apiD.who.peer = { pid: 12, kind: "agent", agent: "claude", agentSid: SID_D } as PeerInfo;
    assert.equal((await apiD.call("POST", `chain/${ph.json.proposal.id}/approve`, {})).status, 403, "the agent cannot approve");
  } finally { await apiA.close(); await apiD.close(); await r.close(); }
});

test("a role planted in the files does not count without an installation key from the app: own-prompt refused, nothing created", async () => {
  const r = await ownRig(["a", "d"]);
  try {
    const { a, d } = r.n;
    assert.ok((await ownDelivered(r, a, "in the sandbox")).inbound, "sandbox: accepted");
    // Same pair record (role own) and switch on, as an agent could write them into peers/config: the gate says no.
    (d.core.gate as unknown as { d: { ownReady: () => boolean } }).d.ownReady = () => false;
    const before = d.core.store.listInbound().length;
    const { out } = await ownDelivered(r, a, "outside the sandbox");
    assert.equal(peerAt(d, a).role, "own");
    assert.deepEqual([out.state, out.failReason], ["failed", "own-off"]);
    assert.equal(d.core.store.listInbound().length, before, "nothing created");
  } finally { await r.close(); }
});
