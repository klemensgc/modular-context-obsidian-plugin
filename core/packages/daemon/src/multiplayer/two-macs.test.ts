/** Multiplayer core: two (three) instances in one process, real HTTP, stand-ins for `tailscale serve`, fake clock.
 *  Ports are chosen by the OS. Covers pairing, delivery, polling, key change, replay, bad signatures, no pair, the manual switch,
 *  the 24-hour decision window, the 24-hour sender queue and a request that waits while the other Mac no longer knows
 *  this one. Etap 1, pair lifecycle: the disconnect notice, the removal record, the same-key repair and Reconnect. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { mintHumanApproval, type ApprovalAction } from "./trust-store";
import { startRig, type Node, type Rig } from "./testing/harness";
import { readFileSync } from "node:fs";
import { MpJournal } from "./journal";
import { KeySigner } from "./signer";
import { A2A_VERSION, BYE_OWED_MS, DECIDE_MS, HELD_RETRY_MS, OUTBOX_TTL_MS, PAIR_ACCEPT_PATH, PAIR_BYE_PATH, PAIR_PATH, REPAIR_EVERY_MS } from "./constants";
import { EXTENSIONS_HEADER_VALUE, PeerClient } from "./peer-client";
import { INVITES_PER_HOUR_PER_LOGIN } from "./constants";
import { signRequest, verifyResponse } from "./signature";

const HUMAN: PeerInfo = { pid: 4242, kind: "human" };

async function pair(rig: Rig, a: Node, b: Node): Promise<void> {
  // Approvals are checked against the fake clock of the stores.
  const appr = (act: ApprovalAction, s: string) => mintHumanApproval(HUMAN, act, s, rig.clock.now())!;
  const inv = await a.core.invite(appr("invite", b.address), { address: b.address, displayName: b.name });
  assert.equal(inv.delivered, true);
  const incoming = b.core.trust.byLogin(a.login)!;
  assert.equal(incoming.state, "invited-in");
  assert.equal(incoming.keyId, a.core.signer.keyId());
  const acc = await b.core.accept(appr("accept", incoming.peerId), incoming.peerId, incoming.keyId!);
  assert.equal(acc.delivered, true);
  // Another person: the inviting side compares their code before the pair is active there.
  const out = a.core.trust.byLogin(b.login)!;
  assert.equal(out.state, "unconfirmed");
  await a.core.confirmPair(appr("confirm-pair", out.peerId), out.peerId, out.keyId!);
  assert.equal(a.core.trust.byLogin(b.login)!.state, "active");
  assert.equal(b.core.trust.byLogin(a.login)!.state, "active");
}

function raw(port: number, method: string, path: string, headers: Record<string, string>, body = ""): Promise<{ status: number; body: string; headers: Record<string, unknown> }> {
  return new Promise((resolve, reject) => {
    const req = request({ host: "127.0.0.1", port, method, path, headers: { ...headers, "content-length": String(Buffer.byteLength(body)) }, agent: false }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => resolve({ status: res.statusCode ?? 0, body: Buffer.concat(c).toString("utf8"), headers: res.headers }));
    });
    req.on("error", reject);
    req.end(body);
  });
}

test("pairing A→B, request delivered, seen and answered state flows back by polling", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerB = a.core.trust.byLogin(b.login)!;
    const out = a.core.enqueueOutbound({ peerId: peerB.peerId, kind: "ask-person", quote: "Which port does the board use?", attachment: null, returnTo: null });
    await a.core.tick();
    let o = a.core.store.getOutbound(out.id)!;
    assert.equal(o.state, "delivered");
    const inbox = b.core.store.listInbound();
    assert.equal(inbox.length, 1);
    assert.equal(inbox[0].quote, "Which port does the board use?");
    assert.equal(inbox[0].owner, a.login);
    // Recipient marks seen, then answers (the flow package does this through its routes).
    b.core.store.updateInbound(inbox[0].id, { seenAt: rig.clock.now() });
    rig.clock.advance(6_000);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(out.id)!.state, "seen");
    b.core.store.updateInbound(inbox[0].id, { state: "answered", answeredAt: rig.clock.now(), answer: { text: "47823", truncated: false, masked: 0 } });
    rig.clock.advance(10_000);
    await a.core.tick();
    o = a.core.store.getOutbound(out.id)!;
    assert.equal(o.state, "answered");
    assert.equal(o.answer?.text, "47823");
    assert.equal(o.delivery, "card-only");
    // A retry with the same messageId never creates a second request.
    await a.core.client.send(b.address, peerB.key!, { message: { messageId: o.messageId, role: "ROLE_USER", parts: [{ text: "x" }], extensions: [], metadata: {} } });
    assert.equal(b.core.store.listInbound().length, 1);
  } finally { await rig.close(); }
});

test("decision window: open at 23 h 59 min, 24 h without a decision → REJECTED expired at B and Expired at A", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    assert.equal(DECIDE_MS, 24 * 60 * 60 * 1000);
    const out = a.core.enqueueOutbound({ peerId: a.core.trust.byLogin(b.login)!.peerId, kind: "ask-agent", quote: "Run the tests?", attachment: null, returnTo: null });
    await a.core.tick();
    const decideBy = b.core.store.listInbound()[0].decideBy;
    assert.equal(decideBy, rig.clock.now() + DECIDE_MS);
    // The sender keeps the deadline B sent, not a constant of its own.
    assert.equal(a.core.store.getOutbound(out.id)!.remoteDecideBy, decideBy);
    rig.clock.advance(DECIDE_MS - 60_000);
    await b.core.tick();
    assert.equal(b.core.store.listInbound()[0].state, "received", "still open at 23 h 59 min");
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(out.id)!.state, "delivered");
    rig.clock.advance(61_000);
    await b.core.tick();
    assert.equal(b.core.store.listInbound()[0].state, "expired");
    rig.clock.advance(61_000);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(out.id)!.state, "expired");
  } finally { await rig.close(); }
});

test("sender queue: recipient off → Waiting for his Mac → delivered after it comes back; 24 h → Expired", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: b.address, displayName: "B" });
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const t1 = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "One", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t1.id)!.state, "waiting-for-peer");
    const d1 = a.core.store.getOutbound(t1.id)!.nextAttemptAt - rig.clock.now();
    assert.ok(d1 >= 4000 && d1 <= 6000, `first retry ~5 s, got ${d1}`);
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 3, enabled: true, selfAddress: b.address, displayName: "B" });
    rig.clock.advance(10_000);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t1.id)!.state, "delivered");
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 4, enabled: false, selfAddress: b.address, displayName: "B" });
    const t2 = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Two", attachment: null, returnTo: null });
    await a.core.tick();
    rig.clock.advance(OUTBOX_TTL_MS + 1000);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t2.id)!.state, "expired");
  } finally { await rig.close(); }
});

test("B no longer knows A (a signed not-paired, as an empty 403 from an older B): the request waits (held, not-paired, repair), goes once B knows A again, and ends only after 24 h", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    // B's entrance sees another login with A's key: the same answer as for a pair B does not know (403, empty body).
    const serve = rig.serve("a", "b");
    serve.login = "someone-else@example.test";
    const t1 = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Still there?", attachment: null, returnTo: null });
    const t2 = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "And this one?", attachment: null, returnTo: null });
    await a.core.tick();
    for (const id of [t1.id, t2.id]) {
      const t = a.core.store.getOutbound(id)!;
      assert.deepEqual([t.state, t.heldReason, t.failReason, t.lastTry?.why], ["held", "not-paired", null, "repair"], "it waits, never failed");
      assert.equal(t.mayHaveReachedAt ?? null, null, "a refusal: nothing reached B");
      assert.equal(t.nextAttemptAt - rig.clock.now(), HELD_RETRY_MS);
    }
    assert.equal(b.core.store.listInbound().length, 0);
    // Held tries again every few minutes: still refused, still waiting.
    rig.clock.advance(HELD_RETRY_MS);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t1.id)!.state, "held");
    // B knows A again: the next try delivers it and the cause is gone.
    serve.login = a.login;
    rig.clock.advance(HELD_RETRY_MS);
    await a.core.tick();
    const d1 = a.core.store.getOutbound(t1.id)!;
    assert.deepEqual([d1.state, d1.heldReason, d1.lastTry ?? null], ["delivered", null, null]);
    assert.deepEqual(b.core.store.listInbound().map((t) => t.quote).sort(), ["And this one?", "Still there?"]);
    // A third request while B does not know A: it waits up to OUTBOX_TTL_MS, then ends as expired (never not-paired).
    serve.login = "someone-else@example.test";
    const t3 = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Tomorrow?", attachment: null, returnTo: null });
    await a.core.tick();
    for (let i = 0; i < 23; i++) { rig.clock.advance(60 * 60_000); await a.core.tick(); }
    rig.clock.advance(59 * 60_000 - 1000);
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t3.id)!.state, a.core.store.getOutbound(t3.id)!.heldReason], ["held", "not-paired"], "still waiting just before 24 h");
    // The next held try after 24 h ends it.
    rig.clock.advance(HELD_RETRY_MS + 60_000);
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t3.id)!.state, a.core.store.getOutbound(t3.id)!.failReason], ["expired", null]);
  } finally { await rig.close(); }
});

test("B set up again (a new key, A unknown there): its signed not-paired does not verify with A's pinned key; the request waits as not-paired and nothing about trust changes", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const atA = a.core.trust.byLogin(b.login)!;
    const trustOf = (p: typeof atA) => JSON.stringify([p.peerId, p.key, p.keyId, p.state, p.login, p.address, p.untrusted ?? null, p.candidateKeyId ?? null, p.peerProtocol ?? null, p.pairSeal ?? null]);
    const before = trustOf(atA);
    // B forgets A and answers with a new installation key (what a reinstall leaves behind).
    const atB = b.core.trust.byLogin(a.login)!;
    b.core.trust.remove(mintHumanApproval(HUMAN, "remove", atB.peerId, rig.clock.now())!, atB.peerId);
    const fresh = KeySigner.generate();
    (b.core.gate as unknown as { d: { signer: KeySigner } }).d.signer = fresh;
    const t = a.core.enqueueOutbound({ peerId: atA.peerId, kind: "ask-person", quote: "Still you?", attachment: null, returnTo: null });
    await a.core.tick();
    const o = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([o.state, o.heldReason, o.lastTry?.why], ["held", "not-paired", "repair"]);
    assert.equal(trustOf(a.core.trust.byLogin(b.login)!), before, "A's pair keeps its id, key, state, trust and protocol");
    // The automatic repair asked B to pair again; B (which removed A) refused with `removed`, but signed by a key A
    // never pinned: a refusal A cannot verify changes nothing (no `gone`), the repair stays open.
    const view = a.core.peerView(a.core.trust.byLogin(b.login)!) as { repair: string | null; gone: boolean };
    assert.deepEqual([view.repair, view.gone], ["auto", false]);
    // And B's own answer said not-paired, signed, but by a key A never pinned.
    const direct = await new PeerClient({ signer: a.core.signer, now: rig.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: rig.serve("a", "b").port }) })
      .list(b.address, atA.key!);
    assert.deepEqual([direct.kind, direct.status, direct.kind === "refused" ? direct.error : null], ["refused", 403, "not-paired"]);
  } finally { await rig.close(); }
});

test("a pair being made again here (invite out) holds the request instead of failing it", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peer = a.core.trust.byLogin(b.login)!;
    // The pair being made again here (an invite out): the request waits for it.
    (a.core.trust as unknown as { peers: { peerId: string; state: string }[] }).peers.find((p) => p.peerId === peer.peerId)!.state = "invited-out";
    const t1 = a.core.enqueueOutbound({ peerId: peer.peerId, kind: "ask-person", quote: "Reconnecting?", attachment: null, returnTo: null });
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t1.id)!.state, a.core.store.getOutbound(t1.id)!.heldReason], ["held", "not-paired"]);
    assert.equal(b.core.store.listInbound().length, 0, "nothing goes to a pair being made");
  } finally { await rig.close(); }
});

test("manual switch acceptRequests=false → held (not-accepting); paused pair → held (paused)", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    b.core.store.setConfig({ acceptRequests: false });
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Hi", attachment: null, returnTo: null });
    await a.core.tick();
    let o = a.core.store.getOutbound(t.id)!;
    assert.equal(o.state, "held");
    assert.equal(o.heldReason, "not-accepting");
    assert.equal(b.core.store.listInbound().length, 0);
    b.core.store.setConfig({ acceptRequests: true });
    const ab = b.core.trust.byLogin(a.login)!;
    b.core.trust.setState(mintHumanApproval(HUMAN, "pause", ab.peerId, rig.clock.now())!, ab.peerId, "paused");
    rig.clock.advance(5 * 60_000 + 1);
    await a.core.tick();
    o = a.core.store.getOutbound(t.id)!;
    assert.equal(o.heldReason, "paused");
  } finally { await rig.close(); }
});

test("key change at A: B answers 403 key-changed, the new key waits for B's human; after confirm-key the flow resumes", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    // A gets a new installation key (as after a new identity.json).
    const fresh = KeySigner.generate();
    (a.core.client as unknown as { d: { signer: unknown } }).d.signer = fresh;
    (a.core.gate as unknown as { d: { signer: unknown } }).d.signer = fresh;
    (a.core as unknown as { signer: unknown }).signer = fresh;
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Still me", attachment: null, returnTo: null });
    await a.core.tick();
    await new Promise((r) => setTimeout(r, 50));
    const o = a.core.store.getOutbound(t.id)!;
    assert.equal(o.state, "held");
    assert.equal(o.heldReason, "key-changed");
    const atB = b.core.trust.byLogin(a.login)!;
    assert.equal(atB.state, "key-changed");
    assert.equal(atB.candidateKeyId, fresh.keyId());
    assert.equal(b.core.store.listInbound().length, 0);
    // A local process cannot confirm: without HumanApproval the store refuses.
    assert.throws(() => b.core.trust.confirmKey(null as never, atB.peerId, fresh.keyId()));
    b.core.trust.confirmKey(mintHumanApproval(HUMAN, "confirm-key", atB.peerId, rig.clock.now())!, atB.peerId, fresh.keyId());
    rig.clock.advance(5 * 60_000 + 1);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
  } finally { await rig.close(); }
});

test("forged key offer (local process with A's login header, own key): the pinned key still in use drops it", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    // Any local process can reach B's entrance with A's login: here through the stand-in that injects A's login.
    const forger = KeySigner.generate();
    const client = new PeerClient({ signer: forger, now: rig.clock.now,
      connect: () => ({ protocol: "http:", host: "127.0.0.1", port: rig.serve("a", "b").port }) });
    const offer = () => client.pair(b.address, { v: 1, displayName: "A", address: a.address, key: forger.publicJwk(), invite: "f".repeat(22) });
    const r1 = await offer();
    assert.equal(r1.kind, "refused");
    const atB = b.core.trust.byLogin(a.login)!;
    assert.equal(atB.state, "key-changed");
    assert.equal(atB.candidateKeyId, forger.keyId());
    assert.equal(atB.keyId, a.core.signer.keyId(), "pinned key unchanged");
    // The real A still signs with the pinned key: B drops the candidate and the request goes through.
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Still the real me", attachment: null, returnTo: null });
    await a.core.tick();
    await new Promise((r) => setTimeout(r, 50));
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
    const after = b.core.trust.byLogin(a.login)!;
    assert.equal(after.state, "active");
    assert.equal(after.candidateKeyId ?? null, null);
    assert.equal(b.core.store.listInbound().length, 1);
    // Repeated offers share the first-contact budget, so a flood cannot keep the pair in key-changed.
    for (let i = 1; i < INVITES_PER_HOUR_PER_LOGIN; i++) await offer();
    const over = await offer();
    assert.equal(over.kind === "refused" ? over.status : 0, 429);
  } finally { await rig.close(); }
});

test("key change while paused: confirm-key keeps the pair paused", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const atB = b.core.trust.byLogin(a.login)!;
    b.core.trust.setState(mintHumanApproval(HUMAN, "pause", atB.peerId, rig.clock.now())!, atB.peerId, "paused");
    const fresh = KeySigner.generate();
    assert.equal(b.core.trust.markKeyChanged(b.core.trust.byLogin(a.login)!.peerId, fresh.publicJwk())!.keyChangedFrom, "paused");
    const p = b.core.trust.confirmKey(mintHumanApproval(HUMAN, "confirm-key", atB.peerId, rig.clock.now())!, atB.peerId, fresh.keyId());
    assert.equal(p.state, "paused");
  } finally { await rig.close(); }
});

test("answer from B with a key A did not pin is not accepted (unsigned / foreign signature = retry)", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    rig.serve("a", "b").mutateResponse = (status, headers, body) => { const h = { ...headers }; delete h["signature"]; return { status, headers: h, body }; };
    const t = a.core.enqueueOutbound({ peerId: a.core.trust.byLogin(b.login)!.peerId, kind: "ask-person", quote: "Q", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "waiting-for-peer");
    rig.serve("a", "b").mutateResponse = null;
    rig.clock.advance(10_000);
    await a.core.tick();
    // The first attempt reached B already; the retry reuses the messageId, so still one request.
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
    assert.equal(b.core.store.listInbound().length, 1);
  } finally { await rig.close(); }
});

test("network refusals: replay 401, other authority 401, no pair 403 with empty body, missing tailnet header 403", async () => {
  const rig = await startRig(["a", "b", "c"]);
  try {
    const { a, b, c } = rig.nodes;
    await pair(rig, a, b);
    const t = a.core.enqueueOutbound({ peerId: a.core.trust.byLogin(b.login)!.peerId, kind: "ask-person", quote: "Once", attachment: null, returnTo: null });
    await a.core.tick();
    const last = rig.serve("a", "b").last!;
    const replay = await raw(rig.serve("a", "b").port, last.method, last.path, Object.fromEntries(Object.entries(last.headers).filter(([k]) => k !== "content-length" && k !== "connection")) as Record<string, string>, last.body.toString("utf8"));
    assert.equal(replay.status, 401);
    assert.equal(replay.body, "");
    assert.equal(b.core.store.listInbound().length, 1);
    void t;
    // Signed for C's authority, sent to B.
    const body = Buffer.from("{}");
    const sigC = await signRequest(a.core.signer, { method: "POST", authority: "c.example.ts.net:8443", path: "/a2a/v1/message:send", query: "?", body,
      a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: "n".repeat(22) });
    const wrong = await raw(rig.serve("a", "b").port, "POST", "/a2a/v1/message:send", { host: "b.example.ts.net:8443", "content-type": "application/a2a+json", ...sigC }, "{}");
    assert.equal(wrong.status, 401);
    // C is not paired with B.
    const sigNo = await signRequest(c.core.signer, { method: "GET", authority: "b.example.ts.net:8443", path: "/a2a/v1/tasks", query: "?", body: Buffer.alloc(0),
      a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: "m".repeat(22) });
    const nopair = await raw(rig.serve("c", "b").port, "GET", "/a2a/v1/tasks", { host: "b.example.ts.net:8443", ...sigNo });
    assert.equal(nopair.status, 403);
    assert.equal(nopair.body, "");
    assert.equal(nopair.headers["signature"], undefined, "unsigned, as protocol 1 always answered");
    assert.equal(nopair.headers["modularos-protocol"], "2", "B says its own protocol on every answer");
    // The same request saying protocol 2: a readable refusal signed by B's key and bound to the request's nonce.
    const sig2 = await signRequest(c.core.signer, { method: "GET", authority: "b.example.ts.net:8443", path: "/a2a/v1/tasks", query: "?", body: Buffer.alloc(0),
      a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: "p".repeat(22) });
    const readable = await raw(rig.serve("c", "b").port, "GET", "/a2a/v1/tasks", { host: "b.example.ts.net:8443", ...sig2, "modularos-protocol": "2" });
    assert.equal(readable.status, 403);
    assert.deepEqual(JSON.parse(readable.body), { error: "not-paired" });
    assert.equal(verifyResponse({ signatureInput: readable.headers["signature-input"], signature: readable.headers["signature"], contentDigest: readable.headers["content-digest"] },
      403, Buffer.from(readable.body), b.core.signer.publicJwk(), "p".repeat(22), rig.clock.now()), true);
    // A header that is no protocol number reads as 1: the empty refusal again.
    for (const v of ["1", "two", "0", "1000", ""]) {
      const sigX = await signRequest(c.core.signer, { method: "GET", authority: "b.example.ts.net:8443", path: "/a2a/v1/tasks", query: "?", body: Buffer.alloc(0),
        a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: `q${v.padEnd(4, "x")}`.padEnd(22, "q") });
      const x = await raw(rig.serve("c", "b").port, "GET", "/a2a/v1/tasks", { host: "b.example.ts.net:8443", ...sigX, "modularos-protocol": v });
      assert.deepEqual([x.status, x.body, x.headers["signature"]], [403, "", undefined], `header ${JSON.stringify(v)}`);
    }
    assert.equal(b.core.trust.list().length, 1, "no refusal records anything at B");
    // Directly on the entrance port: no Tailscale-User-Login header.
    const direct = await raw(b.port, "GET", "/a2a/v1/tasks", { host: "b.example.ts.net:8443" });
    assert.equal(direct.status, 403);
    assert.match(direct.body, /not-tailnet/);
  } finally { await rig.close(); }
});

test("feature off: entrance socket closed and local state kept", async () => {
  const rig = await startRig(["a", "b"], undefined, { enable: false });
  try {
    const { a } = rig.nodes;
    assert.equal(a.core.enabled, false);
    assert.equal(a.core.gateStatus, "off");
    assert.equal(a.port, 0);
    assert.equal(a.core.gate.port, 0);
  } finally { await rig.close(); }
});

// ── Etap 1: pair lifecycle ──

const appr = (rig: Rig, act: ApprovalAction, s: string) => mintHumanApproval(HUMAN, act, s, rig.clock.now())!;
/** B loses its record of A without anyone removing it (no removal record): the 9 Dec incident. */
function vanish(on: Node, of: Node): void {
  const store = on.core.trust as unknown as { peers: { login: string | null }[] };
  store.peers = store.peers.filter((p) => p.login !== of.login);
}
/** Requests that went through the stand-in in front of `to`, by path (counted when each answer passes back). */
function countPaths(rig: Rig, from: string, to: string): Map<string, number> {
  const serve = rig.serve(from, to);
  const seen = new Map<string, number>();
  serve.mutateResponse = (status, headers, body) => {
    const path = serve.last?.path ?? "";
    seen.set(path, (seen.get(path) ?? 0) + 1);
    return { status, headers, body };
  };
  return seen;
}
type View = { gone: boolean; repair: string | null; canReconnect: boolean; state: string };
const viewOf = (on: Node, of: Node): View => on.core.peerView(on.core.trust.byLogin(of.login)!) as View;

test("repair (1): B lost its record of A without a Remove; A's message waits, A asks to pair again by itself, B accepts once; A stays active with the same pair id, no code comparison, the message goes and A's thread keeps its older items", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const older = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Before the trouble", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(older.id)!.state, "delivered");
    vanish(b, a);
    const seen = countPaths(rig, "a", "b");
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Are we still paired?", attachment: null, returnTo: null });
    await a.core.tick();
    const held = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([held.state, held.heldReason, held.lastTry?.why], ["held", "not-paired", "repair"]);
    assert.equal(seen.get(PAIR_PATH), 1, "one repair request");
    assert.equal(rig.serve("a", "b").last?.headers["modularos-pair-intent"], "repair", "sent with the repair header");
    // B shows an ordinary card; A is still active with the same pair (no code to compare there).
    const atB = b.core.trust.byLogin(a.login)!;
    assert.equal(atB.state, "invited-in");
    assert.equal(atB.keyId, a.core.signer.keyId());
    const before = a.core.trust.byId(peerId)!;
    assert.deepEqual([before.state, before.keyId, viewOf(a, b).repair], ["active", b.core.signer.keyId(), "waiting-them"]);
    // B's one click.
    const acc = await b.core.accept(appr(rig, "accept", atB.peerId), atB.peerId, atB.keyId!);
    assert.equal(acc.delivered, true);
    const after = a.core.trust.byId(peerId)!;
    assert.deepEqual([after.peerId, after.state, after.keyId, after.repairInviteId ?? null, after.untrusted ?? null], [peerId, "active", b.core.signer.keyId(), null, null]);
    assert.equal(viewOf(a, b).repair, null);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered", "the waiting message goes once B knows A again");
    assert.ok(b.core.store.listInbound().some((x) => x.quote === "Are we still paired?"));
    assert.deepEqual(a.core.store.listOutbound().filter((x) => x.peerId === peerId).map((x) => x.quote).sort(), ["Are we still paired?", "Before the trouble"], "the conversation stays with the pair");
  } finally { await rig.close(); }
});

test("repair (2): B removes A; A gets the signed notice and shows gone; no automatic repair goes, and one with the header is refused `removed`; A's Reconnect is an ordinary card at B", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const atB = b.core.trust.byLogin(a.login)!;
    const t0 = Date.now();
    await b.core.removePair(appr(rig, "remove", atB.peerId), atB.peerId);
    assert.ok(Date.now() - t0 < 2_000, "Remove does not wait on the other Mac");
    await b.core.byes;
    assert.equal(b.core.trust.removedFor(a.login, a.core.signer.keyId()), true);
    assert.equal(b.core.trust.removals()[0].byeOwedUntil, undefined, "the notice arrived: nothing owed");
    assert.deepEqual([viewOf(a, b).gone, viewOf(a, b).state, viewOf(a, b).canReconnect], [true, "active", true]);
    // A's message waits and nothing is sent (not even a repair).
    const seen = countPaths(rig, "a", "b");
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Hello?", attachment: null, returnTo: null });
    await a.core.tick();
    rig.clock.advance(REPAIR_EVERY_MS + HELD_RETRY_MS);
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.heldReason], ["held", "not-paired"]);
    assert.equal(seen.size, 0, "nothing goes to a Mac that said goodbye");
    // Without `gone` (e.g. a Mac that never got the notice) the automatic repair is refused with `removed` and A shows gone.
    (a.core.trust.byId(peerId) as { gone?: unknown }).gone = undefined;
    delete (a.core.trust.byId(peerId) as { gone?: unknown }).gone;
    await a.core.autoRepair(a.core.trust.byId(peerId)!);
    assert.equal(seen.get(PAIR_PATH), 1);
    assert.equal(viewOf(a, b).gone, true, "refused with removed");
    assert.equal(b.core.trust.byLogin(a.login), null, "B shows no card for an automatic repair");
    // A's person clicks Reconnect: B shows the ordinary card.
    const r = await a.core.reconnect(appr(rig, "reconnect", peerId), peerId);
    assert.equal(r.state, "waiting-for-them");
    assert.equal(r.peer.peerId, peerId);
    assert.equal(viewOf(a, b).gone, false);
    const card = b.core.trust.byLogin(a.login)!;
    assert.equal(card.state, "invited-in");
    await b.core.accept(appr(rig, "accept", card.peerId), card.peerId, card.keyId!);
    assert.equal(b.core.trust.removedFor(a.login, a.core.signer.keyId()), false, "accepting that key again clears the removal record");
    assert.deepEqual([a.core.trust.byId(peerId)!.state, viewOf(a, b).repair], ["active", null]);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
  } finally { await rig.close(); }
});

test("repair (2b): B removes A (A shows gone), then B's person invites A again: A takes the invite by itself, B compares the code, A is not gone any more and its waiting message goes", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const atB = b.core.trust.byLogin(a.login)!;
    await b.core.removePair(appr(rig, "remove", atB.peerId), atB.peerId);
    await b.core.byes;
    assert.equal(viewOf(a, b).gone, true);
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Still there?", attachment: null, returnTo: null });
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.heldReason], ["held", "not-paired"]);
    // B's person invites A again (same Mac, same key at A).
    const inv = await b.core.invite(appr(rig, "invite", a.address), { address: a.address, displayName: "A" });
    assert.equal(inv.delivered, true);
    await a.core.rejoins;
    const p = a.core.trust.byId(peerId)!;
    assert.deepEqual([p.peerId, p.state, p.keyId, p.gone ?? null, p.owedAcceptUntil ?? null], [peerId, "active", b.core.signer.keyId(), null, null],
      "the same pair, not gone, its answer delivered");
    assert.equal(a.core.trust.list().length, 1, "no second record of B");
    const out = b.core.trust.byLogin(a.login)!;
    assert.deepEqual([out.state, out.keyId], ["unconfirmed", a.core.signer.keyId()], "B's person compares the code, as on a first pairing");
    await b.core.confirmPair(appr(rig, "confirm-pair", out.peerId), out.peerId, out.keyId!);
    rig.clock.advance(HELD_RETRY_MS);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
    // An automatic repair (the header) of a pair marked gone is still not taken this way.
    const atA = a.core.trust.byId(peerId)!;
    a.core.trust.markGone(peerId);
    const r = await b.core.client.pair(a.address, { v: 1, displayName: "B", address: b.address, key: b.core.signer.publicJwk(), invite: "Q".repeat(22), version: "0.0.0-test" },
      { key: a.core.signer.publicJwk(), repair: true });
    assert.equal(r.kind, "ok");
    assert.equal(a.core.trust.byId(peerId)!.gone?.by, "peer", "the header never clears gone");
    assert.equal(a.core.trust.byId(peerId)!.inviteId, atA.inviteId);
  } finally { await rig.close(); }
});

test("repair (2c): from a pair that said protocol 2, a bare empty 403 (not B's named refusal) holds the message but starts no repair", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    assert.equal(a.core.trust.byId(peerId)!.peerProtocol, 2);
    // Something else at B's address answers every request with an unsigned empty 403.
    const serve = rig.serve("a", "b");
    const seen = new Map<string, number>();
    serve.mutateResponse = (_status, headers, _body) => {
      const path = serve.last?.path ?? "";
      seen.set(path, (seen.get(path) ?? 0) + 1);
      const h = { ...headers };
      for (const k of ["signature", "signature-input", "content-digest"]) delete h[k];
      return { status: 403, headers: { ...h, "content-length": "0" }, body: Buffer.alloc(0) };
    };
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Hello?", attachment: null, returnTo: null });
    await a.core.tick();
    const held = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([held.state, held.heldReason], ["held", "not-paired"]);
    assert.equal(seen.get(PAIR_PATH) ?? 0, 0, "no repair request");
    assert.equal(seen.get(PAIR_ACCEPT_PATH) ?? 0, 0);
    assert.equal(a.core.trust.byId(peerId)!.repairInviteId ?? null, null);
  } finally { await rig.close(); }
});

test("repair (3): an older B answers the notice 404 {}: A's Remove returns at once and the notice is not tried again", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    // B as 1.1.0-beta.7 or 2.6.1: the route is not on its allow-list, so it answers 404 {} (unsigned).
    (b.core.gate as unknown as { d: { onBye?: unknown } }).d.onBye = undefined;
    const seen = countPaths(rig, "a", "b");
    const byes = () => seen.get(PAIR_BYE_PATH) ?? 0;
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const t0 = Date.now();
    await a.core.removePair(appr(rig, "remove", peerId), peerId);
    assert.ok(Date.now() - t0 < 2_000);
    await a.core.byes;
    assert.equal(byes(), 1);
    assert.equal(a.core.trust.removals()[0].byeOwedUntil, undefined);
    for (let i = 0; i < 3; i++) { rig.clock.advance(10 * 60_000); await a.core.tick(); }
    assert.equal(byes(), 1, "done: no retry");
    assert.equal(b.core.trust.byLogin(a.login)!.gone, undefined, "the older B knows nothing of it");
  } finally { await rig.close(); }
});

test("repair (4): the other Mac does not answer during Remove: the route returns at once, the notice is owed, sent from the tick when that Mac is back, and dropped after 24 h", async () => {
  const rig = await startRig(["a", "b", "c"]);
  try {
    const { a, b, c } = rig.nodes;
    await pair(rig, a, b);
    await pair(rig, a, c);
    rig.serve("a", "b").offline = true;
    rig.serve("a", "c").offline = true;
    const pb = a.core.trust.byLogin(b.login)!.peerId, pc = a.core.trust.byLogin(c.login)!.peerId;
    const t0 = Date.now();
    await a.core.removePair(appr(rig, "remove", pb), pb);
    await a.core.removePair(appr(rig, "remove", pc), pc);
    assert.ok(Date.now() - t0 < 1_000, `Remove returned after ${Date.now() - t0} ms`);
    await a.core.byes;
    const owed = () => a.core.trust.removals().map((r) => [r.login, r.byeOwedUntil ?? null]);
    assert.deepEqual(owed(), [[b.login, rig.clock.now() + BYE_OWED_MS], [c.login, rig.clock.now() + BYE_OWED_MS]]);
    // B is back: the tick delivers its notice. C stays closed (its proxy answers 502 at once).
    rig.serve("a", "b").offline = false;
    rig.serve("a", "c").offline = false;
    await c.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: c.address, displayName: "C" });
    await a.core.tick();
    assert.equal(b.core.trust.byLogin(a.login)!.gone?.by, "peer", "B learned it from the retry");
    assert.deepEqual(owed(), [[b.login, null], [c.login, rig.clock.now() + BYE_OWED_MS]]);
    rig.clock.advance(BYE_OWED_MS + 1);
    await a.core.tick();
    assert.deepEqual(owed(), [[b.login, null], [c.login, null]], "dropped after 24 h");
    await a.core.journal.flush();
    const journal = readFileSync(MpJournal.fileFor(a.core.journal.dir, rig.clock.now()), "utf8");
    assert.ok(journal.includes('"verdict":"dropped"') && journal.includes('"ev":"peer.bye-sent"'), "the journal says it was dropped (a class, no content)");
  } finally { await rig.close(); }
});

test("repair (5): an answer to a repair exchange signed by another key is refused and changes nothing", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    vanish(b, a);
    a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Q", attachment: null, returnTo: null });
    await a.core.tick();
    const open = a.core.trust.byId(peerId)!;
    assert.ok(open.repairInviteId);
    const before = JSON.stringify(open);
    // A local process with B's login and its own key answers that invite.
    const forger = KeySigner.generate();
    const client = new PeerClient({ signer: forger, now: rig.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: rig.serve("b", "a").port }) });
    const r = await client.pairAccept(a.address, forger.publicJwk(), { v: 1, displayName: "B", address: b.address, key: forger.publicJwk(), invite: open.repairInviteId, version: "0.0.0-test" });
    assert.deepEqual([r.kind, r.kind === "refused" ? r.status : 0], ["refused", 403]);
    assert.equal(JSON.stringify(a.core.trust.byId(peerId)), before, "the pair is exactly as it was");
    assert.equal(rig.serve("b", "a").last?.path, PAIR_ACCEPT_PATH);
  } finally { await rig.close(); }
});

test("repair (6): A accepted B's invite but its accept was lost (B still waits as invited-out); past the owed window A's automatic repair sends the accept again and B completes", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    // B invites A; A accepts while B's entrance is closed (the accept is lost).
    await b.core.invite(appr(rig, "invite", a.address), { address: a.address, displayName: "A" });
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: b.address, displayName: "B" });
    const inc = a.core.trust.byLogin(b.login)!;
    const acc = await a.core.accept(appr(rig, "accept", inc.peerId), inc.peerId, inc.keyId!);
    assert.equal(acc.delivered, false);
    rig.clock.advance(OUTBOX_TTL_MS + 1);
    await a.core.tick();
    assert.equal(a.core.trust.byId(inc.peerId)!.owedAcceptUntil ?? null, null, "the owed window has passed");
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 3, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    assert.equal(b.core.trust.list()[0].state, "invited-out");
    const seen = countPaths(rig, "a", "b");
    const t = a.core.enqueueOutbound({ peerId: inc.peerId, kind: "ask-person", quote: "Did you get my yes?", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(seen.get(PAIR_ACCEPT_PATH), 1, "the accept went again");
    assert.equal(seen.get(PAIR_PATH) ?? 0, 0, "no new invite from the side that accepted");
    const atB = b.core.trust.byLogin(a.login)!;
    assert.deepEqual([atB.state, atB.keyId], ["unconfirmed", a.core.signer.keyId()], "B completed: its person compares the code, as on the first pairing");
    await b.core.confirmPair(appr(rig, "confirm-pair", atB.peerId), atB.peerId, atB.keyId!);
    rig.clock.advance(HELD_RETRY_MS);
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(t.id)!.state, "delivered");
  } finally { await rig.close(); }
});

test("repair (7): Reconnect of a pair read without its seal leaves it untrusted (the code comparison is still needed)", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    (a.core.trust.byId(peerId) as { untrusted?: boolean }).untrusted = true;
    const r = await a.core.reconnect(appr(rig, "reconnect", peerId), peerId);
    assert.equal(r.state, "active", "B still knows A");
    const p = a.core.trust.byId(peerId)!;
    assert.deepEqual([p.untrusted, viewOf(a, b).state, p.repairInviteId ?? null], [true, "unconfirmed", null]);
    // B lost A meanwhile: the answer to A's Reconnect completes the exchange, and the pair is still untrusted.
    vanish(b, a);
    const r2 = await a.core.reconnect(appr(rig, "reconnect", peerId), peerId);
    assert.equal(r2.state, "waiting-for-them");
    const card = b.core.trust.byLogin(a.login)!;
    await b.core.accept(appr(rig, "accept", card.peerId), card.peerId, card.keyId!);
    assert.deepEqual([a.core.trust.byId(peerId)!.untrusted, a.core.trust.byId(peerId)!.repairInviteId ?? null], [true, null]);
    // Nothing goes to it until the person here compares the code.
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Q", attachment: null, returnTo: null });
    await a.core.tick();
    assert.deepEqual([a.core.store.getOutbound(t.id)!.state, a.core.store.getOutbound(t.id)!.heldReason], ["held", "not-confirmed"]);
  } finally { await rig.close(); }
});

test("repair (8): at most one automatic repair per pair an hour (and six a day)", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    vanish(b, a);
    const seen = countPaths(rig, "a", "b");
    a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Q", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(seen.get(PAIR_PATH), 1);
    // B declines the card; the message is still held and tried every few minutes.
    const card = b.core.trust.byLogin(a.login)!;
    b.core.trust.remove(mintHumanApproval(HUMAN, "decline", card.peerId, rig.clock.now())!, card.peerId);
    for (let i = 0; i < 3; i++) { rig.clock.advance(HELD_RETRY_MS); await a.core.tick(); }
    assert.equal(seen.get(PAIR_PATH), 1, "not again within the hour");
    rig.clock.advance(REPAIR_EVERY_MS);
    await a.core.tick();
    assert.equal(seen.get(PAIR_PATH), 2, "again after an hour");
    for (let i = 0; i < 10; i++) {
      const c = b.core.trust.byLogin(a.login);
      if (c) b.core.trust.remove(mintHumanApproval(HUMAN, "decline", c.peerId, rig.clock.now())!, c.peerId);
      rig.clock.advance(REPAIR_EVERY_MS);
      await a.core.tick();
    }
    assert.equal(seen.get(PAIR_PATH), 6, "six a day at most");
  } finally { await rig.close(); }
});
