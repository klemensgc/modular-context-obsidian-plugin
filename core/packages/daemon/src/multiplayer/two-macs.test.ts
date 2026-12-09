/** Multiplayer core: two (three) instances in one process, real HTTP, stand-ins for `tailscale serve`, fake clock.
 *  Ports are chosen by the OS. Covers pairing, delivery, polling, key change, replay, bad signatures, no pair, the manual switch,
 *  the 10-minute decision window and the 24-hour sender queue. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { mintHumanApproval, type ApprovalAction } from "./trust-store";
import { startRig, type Node, type Rig } from "./testing/harness";
import { KeySigner } from "./signer";
import { A2A_VERSION, DECIDE_MS, OUTBOX_TTL_MS } from "./constants";
import { EXTENSIONS_HEADER_VALUE, PeerClient } from "./peer-client";
import { INVITES_PER_HOUR_PER_LOGIN } from "./constants";
import { signRequest } from "./signature";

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

test("decision window: 10 minutes without a decision → REJECTED expired at B and Expired at A", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const out = a.core.enqueueOutbound({ peerId: a.core.trust.byLogin(b.login)!.peerId, kind: "ask-agent", quote: "Run the tests?", attachment: null, returnTo: null });
    await a.core.tick();
    rig.clock.advance(DECIDE_MS + 1000);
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
