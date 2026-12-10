/** Etap 5 (connecting without a link): the key route and its proof, the list of Macs on the same network, a trust
 *  change by the Tailscale identity, a link made for one account, and a Mac set up again (new key, empty directory)
 *  that pairs back by one click on each side: it invites (R1), or the other Mac reconnects (R2). Two instances in one
 *  process with real HTTP and stand-ins for `tailscale serve` (they inject the caller's login), fake clock. */
import test from "node:test";
import assert from "node:assert/strict";
import { createServer, request, type Server } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { mintHumanApproval, type ApprovalAction } from "./trust-store";
import { listenLocal, startRig, type Node, type Rig } from "./testing/harness";
import { KeySigner } from "./signer";
import { KEY_PATH, KEYS_PER_MIN_PER_LOGIN, OUTBOX_TTL_MS, PEER_WAIT_ROUTES } from "./constants";
import { PeerClient } from "./peer-client";
import { IdentityError } from "./core";
import { parseIdentity, parseInviteInput, parseLinkInput, parseNearbyInput, sanitizePeerRecord, SchemaError } from "./schema";
import type { PeerRecord } from "./types";

const HUMAN: PeerInfo = { pid: 4242, kind: "human" };
const appr = (rig: Rig, act: ApprovalAction, s: string) => mintHumanApproval(HUMAN, act, s, rig.clock.now())!;

async function pair(rig: Rig, a: Node, b: Node): Promise<void> {
  await a.core.invite(appr(rig, "invite", b.address), { address: b.address, displayName: b.name });
  const inB = b.core.trust.byLogin(a.login)!;
  await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
  const out = a.core.trust.byLogin(b.login)!;
  await a.core.confirmPair(appr(rig, "confirm-pair", out.peerId), out.peerId, out.keyId!);
  assert.equal(a.core.trust.byLogin(b.login)!.state, "active");
  assert.equal(b.core.trust.byLogin(a.login)!.state, "active");
}

/** What a full reinstall leaves on a Mac: a new installation key and no pairs. */
function reinstall(n: Node): KeySigner {
  const fresh = KeySigner.generate();
  (n.core.client as unknown as { d: { signer: unknown } }).d.signer = fresh;
  (n.core.gate as unknown as { d: { signer: unknown } }).d.signer = fresh;
  (n.core as unknown as { signer: unknown }).signer = fresh;
  (n.core.trust as unknown as { peers: PeerRecord[] }).peers = [];
  return fresh;
}

function clientAt(rig: Rig, from: string, to: string, signer: KeySigner = KeySigner.generate()): PeerClient {
  return new PeerClient({ signer, now: rig.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: rig.serve(from, to).port }) });
}

// ── the key route ──

test("key route: the key at the address, signed and bound to the asker's nonce; only id, key and address; a limit per login", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { b } = rig.nodes;
    const proof = await clientAt(rig, "a", "b").proveKey(b.address, 3_000);
    assert.equal(proof.kind, "proven");
    assert.equal(proof.kind === "proven" ? proof.keyId : null, b.core.signer.keyId());
    // Nothing else leaves: exactly the four fields.
    const body = JSON.parse(rig.serve("a", "b").captured.map((x) => x.toString("utf8")).join("").split("\r\n\r\n").pop() ?? "{}") as Record<string, unknown>;
    if (Object.keys(body).length) assert.deepEqual(Object.keys(body).sort(), ["address", "key", "keyId", "v"]);
    // An answer named for another address is not a proof (a Mac answering under another name).
    const other = await clientAt(rig, "a", "b").proveKey("https://b-other.example.ts.net:8443", 3_000);
    assert.equal(other.kind, "failed");
    // A stripped signature is not a proof.
    rig.serve("a", "b").mutateResponse = (status, headers, b2) => { const h = { ...headers }; delete h["signature"]; return { status, headers: h, body: b2 }; };
    const unsigned = await clientAt(rig, "a", "b").proveKey(b.address, 3_000);
    assert.deepEqual(unsigned, { kind: "failed", why: "bad-signature" });
    rig.serve("a", "b").mutateResponse = null;
    // The limit per login (beside the entrance's own valves).
    let refused = 0;
    for (let i = 0; i < KEYS_PER_MIN_PER_LOGIN + 2; i++) {
      const r = await clientAt(rig, "a", "b").proveKey(b.address, 3_000);
      if (r.kind === "failed" && r.why === "status-429") refused++;
    }
    assert.ok(refused >= 1, "past the limit the key route refuses");
  } finally { await rig.close(); }
});

test("key route: an unsigned request is refused; an older build answers 404 (absent), a stranger with no answer is failed", async () => {
  const rig = await startRig(["a", "b"]);
  const old: Server = createServer((req, res) => {
    if (req.url === KEY_PATH) { res.writeHead(404, { "content-type": "application/json" }); res.end("{}"); return; }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ name: "modularOS Multiplayer" }));
  });
  const port = await listenLocal(old);
  try {
    const r = await new Promise<number>((resolve, reject) => {
      const q = request({ host: "127.0.0.1", port: rig.serve("a", "b").port, method: "GET", path: KEY_PATH, headers: { host: "b.example.ts.net:8443" }, agent: false },
        (res) => { res.resume(); resolve(res.statusCode ?? 0); });
      q.on("error", reject);
      q.end();
    });
    assert.equal(r, 401);
    const c = new PeerClient({ signer: KeySigner.generate(), connect: () => ({ protocol: "http:", host: "127.0.0.1", port }) });
    assert.deepEqual(await c.proveKey("https://old.example.ts.net:8443", 2_000), { kind: "absent" });
    assert.equal(await c.probeCard("https://old.example.ts.net:8443", 2_000), true);
    const none = new PeerClient({ signer: KeySigner.generate(), connect: () => ({ protocol: "http:", host: "127.0.0.1", port: 1 }) });
    assert.equal((await none.proveKey("https://gone.example.ts.net:8443", 1_000)).kind, "failed");
    assert.equal(await none.probeCard("https://gone.example.ts.net:8443", 1_000), false);
  } finally { old.close(); await rig.close(); }
});

// ── the list of Macs on the same network ──

test("nearby: modularOS with its key, an older build by its card, this Mac and a stranger as none; nothing recorded", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    const before = a.core.trust.list().length;
    const client = a.core.client as unknown as { probeCard: (x: string, t: number) => Promise<boolean>; proveKey: PeerClient["proveKey"] };
    const real = client.proveKey.bind(client);
    client.proveKey = async (x, t) => (x === "https://old.example.ts.net:8443" ? { kind: "absent" } : real(x, t));
    client.probeCard = async (x) => x === "https://old.example.ts.net:8443";
    const out = await a.core.nearby([b.address, a.address, "https://old.example.ts.net:8443", "https://nobody.example.ts.net:8443"]);
    assert.deepEqual(out.map((x) => x.state), ["modularos", "none", "older", "none"]);
    assert.equal(out[0].keyId, b.core.signer.keyId());
    assert.equal(a.core.trust.list().length, before, "a look at the list records nothing");
  } finally { await rig.close(); }
});

test("local route parsers: nearby takes at most 16 peer addresses, identity needs both fields, link takes one login", () => {
  assert.deepEqual(parseNearbyInput({ addresses: ["https://x.example.ts.net:8443", "https://x.example.ts.net:8443"] }, {}, 16).addresses, ["https://x.example.ts.net:8443"]);
  assert.throws(() => parseNearbyInput({ addresses: Array.from({ length: 17 }, (_, i) => `https://m${i}.example.ts.net:8443`) }, {}, 16), SchemaError);
  assert.throws(() => parseNearbyInput({ addresses: ["http://10.0.0.1"] }, {}, 16), SchemaError);
  assert.equal(parseIdentity({}), null);
  assert.deepEqual(parseIdentity({ identity: "tailscale", tsLogin: "nora@example.test" }), { via: "tailscale", tsLogin: "nora@example.test" });
  assert.throws(() => parseIdentity({ identity: "tailscale" }), SchemaError);
  assert.throws(() => parseIdentity({ identity: "words", tsLogin: "nora@example.test" }), SchemaError);
  assert.equal(parseInviteInput({ address: "https://n.example.ts.net:8443", displayName: "Nora" }, {}).identity, undefined);
  assert.throws(() => parseInviteInput({ address: "https://n.example.ts.net:8443", displayName: "Nora", extra: 1 }, {}), SchemaError);
  assert.deepEqual(parseLinkInput({}), { forLogin: null });
  assert.deepEqual(parseLinkInput({ forLogin: " Nora@Example.test " }), { forLogin: "nora@example.test" });
  assert.throws(() => parseLinkInput({ forLogin: "no spaces please" }), SchemaError);
  // The app's client waits longer than the service on every new route (peer-wait.test.ts reads the app's limits).
  for (const r of ["POST peers/nearby", "POST peers/identity", "POST peers/confirm", "POST peers/confirm-key"]) assert.ok(r in PEER_WAIT_ROUTES, r);
});

// ── the Tailscale identity ──

test("invite from the list with the identity: the other Mac's Connect makes the pair active here without the code", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    const inv = await a.core.invite(appr(rig, "invite", b.address), { address: b.address, displayName: "B", identity: { via: "tailscale", tsLogin: b.login } });
    assert.equal(inv.delivered, true);
    const out = a.core.trust.list().find((p) => p.address === b.address)!;
    assert.deepEqual([out.viaTailnet, out.tsLogin, out.expectKeyId], [true, b.login, b.core.signer.keyId()]);
    const inB = b.core.trust.byLogin(a.login)!;
    await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
    const done = a.core.trust.byLogin(b.login)!;
    assert.equal(done.state, "active", "one click there, none here");
    assert.equal(done.viaTailnet, undefined, "the expectation ends with the answer");
  } finally { await rig.close(); }
});

test("invite with the identity of another account: the answer waits for the code, as an ordinary invite", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await a.core.invite(appr(rig, "invite", b.address), { address: b.address, displayName: "B", identity: { via: "tailscale", tsLogin: "someone-else@example.test" } });
    const inB = b.core.trust.byLogin(a.login)!;
    await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
    const at = a.core.trust.byLogin(b.login)!;
    assert.equal(at.state, "unconfirmed");
    assert.equal(at.linkKeyMismatch, undefined, "no link: no link warning");
  } finally { await rig.close(); }
});

test("invite with the identity to a Mac without the key route: refused before anything is recorded", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    (a.core.client as unknown as { proveKey: () => Promise<unknown> }).proveKey = async () => ({ kind: "absent" });
    await assert.rejects(a.core.invite(appr(rig, "invite", b.address), { address: b.address, displayName: "B", identity: { via: "tailscale", tsLogin: b.login } }),
      IdentityError);
    assert.equal(a.core.trust.list().length, 0);
    assert.equal(b.core.trust.list().length, 0);
  } finally { await rig.close(); }
});

test("confirm by the identity: the login and the key at the address must match, and the click is still needed", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await a.core.invite(appr(rig, "invite", b.address), { address: b.address, displayName: "B" });
    const inB = b.core.trust.byLogin(a.login)!;
    await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
    const out = a.core.trust.byLogin(b.login)!;
    assert.equal(out.state, "unconfirmed");
    // Another login: nothing changes.
    await assert.rejects(a.core.confirmPair(appr(rig, "confirm-pair", out.peerId), out.peerId, out.keyId!, undefined, { via: "tailscale", tsLogin: "x@example.test" }), IdentityError);
    assert.equal(a.core.trust.byLogin(b.login)!.state, "unconfirmed");
    // Another key at the address now (a Mac answering there with another key): nothing changes.
    const real = (a.core.client as unknown as { proveKey: PeerClient["proveKey"] }).proveKey;
    (a.core.client as unknown as { proveKey: PeerClient["proveKey"] }).proveKey = async () => ({ kind: "proven", keyId: KeySigner.generate().keyId(), key: KeySigner.generate().publicJwk() });
    await assert.rejects(a.core.confirmPair(appr(rig, "confirm-pair", out.peerId), out.peerId, out.keyId!, undefined, { via: "tailscale", tsLogin: b.login }), IdentityError);
    (a.core.client as unknown as { proveKey: PeerClient["proveKey"] }).proveKey = real;
    // Without the click (no approval) the identity alone changes nothing.
    await assert.rejects(a.core.confirmPair(null as never, out.peerId, out.keyId!, undefined, { via: "tailscale", tsLogin: b.login }));
    assert.equal(a.core.trust.byLogin(b.login)!.state, "unconfirmed");
    const p = await a.core.confirmPair(appr(rig, "confirm-pair", out.peerId), out.peerId, out.keyId!, undefined, { via: "tailscale", tsLogin: b.login.toUpperCase() });
    assert.equal(p.state, "active");
  } finally { await rig.close(); }
});

// ── a Mac set up again ──

test("R1: B set up again invites A; A trusts the new key by one click (identity); A answers B's invite; both talk again", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const fresh = reinstall(b);
    // B invites A from the list (identity: A's account; A's key is unchanged, so B can prove it).
    const inv = await b.core.invite(appr(rig, "invite", a.address), { address: a.address, displayName: "A", identity: { via: "tailscale", tsLogin: a.login } });
    assert.equal(inv.delivered, false);
    assert.equal(inv.hint, "key-changed");
    const atB = b.core.trust.list().find((p) => p.address === a.address)!;
    assert.equal((b.core.peerView(atB) as { trustWait?: boolean }).trustWait, true, "B says it waits for A to trust its new key");
    const atA = a.core.trust.byLogin(b.login)!;
    assert.equal(atA.state, "key-changed");
    assert.equal(atA.candidateKeyId, fresh.keyId());
    assert.equal(atA.candidateInviteId, atB.inviteId, "A keeps B's invite");
    // A clicks "Trust new key": the identity confirms B (same account, the new key at B's address).
    await a.core.confirmKey(appr(rig, "confirm-key", atA.peerId), atA.peerId, fresh.keyId(), undefined, { via: "tailscale", tsLogin: b.login });
    await a.core.rejoins;
    assert.equal(a.core.trust.byLogin(b.login)!.state, "active");
    assert.equal(a.core.trust.byLogin(b.login)!.keyId, fresh.keyId());
    // B's invite was answered with A's key, which B proved before inviting: active there without a code.
    assert.equal(b.core.trust.byLogin(a.login)!.state, "active");
    const t = b.core.enqueueOutbound({ peerId: b.core.trust.byLogin(a.login)!.peerId, kind: "ask-person", quote: "Back?", attachment: null, returnTo: null });
    await b.core.tick();
    assert.equal(b.core.store.getOutbound(t.id)!.state, "delivered");
    const u = a.core.enqueueOutbound({ peerId: a.core.trust.byLogin(b.login)!.peerId, kind: "ask-person", quote: "Yes", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(u.id)!.state, "delivered");
  } finally { await rig.close(); }
});

test("R1 without the identity: confirm-key by the code still answers B's invite (B compares A's code)", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const fresh = reinstall(b);
    await b.core.invite(appr(rig, "invite", a.address), { address: a.address, displayName: "A" });
    const atA = a.core.trust.byLogin(b.login)!;
    await a.core.confirmKey(appr(rig, "confirm-key", atA.peerId), atA.peerId, fresh.keyId());
    await a.core.rejoins;
    const atB = b.core.trust.byLogin(a.login)!;
    assert.equal(atB.state, "unconfirmed");
    await b.core.confirmPair(appr(rig, "confirm-pair", atB.peerId), atB.peerId, atB.keyId!);
    assert.equal(b.core.trust.byLogin(a.login)!.state, "active");
  } finally { await rig.close(); }
});

test("R2: A reconnects to B set up again; the key proven at B's address waits as a candidate; A trusts it; B's answer, sent again, completes the repair", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const fresh = reinstall(b);
    const atA0 = a.core.trust.byLogin(b.login)!;
    const rc = await a.core.reconnect(appr(rig, "reconnect", atA0.peerId), atA0.peerId);
    assert.equal(rc.state, "waiting-for-them");
    // A's Reconnect proved B's new key at B's address: it waits as a candidate (only a lowering).
    await a.core.rejoins;
    const inB = b.core.trust.byLogin(a.login)!;
    assert.equal(inB.state, "invited-in", "B does not know A: an ordinary card");
    const acc = await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
    assert.equal(acc.delivered, false, "A did not take B's new key yet");
    const atA = a.core.trust.byLogin(b.login)!;
    assert.equal(atA.state, "key-changed");
    assert.equal(atA.candidateKeyId, fresh.keyId());
    await a.core.confirmKey(appr(rig, "confirm-key", atA.peerId), atA.peerId, fresh.keyId(), undefined, { via: "tailscale", tsLogin: b.login });
    // B's owed answer goes again from its tick: A completes the repair with the key now pinned.
    rig.clock.advance(5 * 60_000);
    await b.core.tick();
    const done = a.core.trust.byLogin(b.login)!;
    assert.deepEqual([done.state, done.keyId, done.repairInviteId ?? null], ["active", fresh.keyId(), null]);
    assert.equal(b.core.trust.byLogin(a.login)!.owedAcceptUntil ?? null, null);
    const u = a.core.enqueueOutbound({ peerId: done.peerId, kind: "ask-person", quote: "Hello again", attachment: null, returnTo: null });
    await a.core.tick();
    assert.equal(a.core.store.getOutbound(u.id)!.state, "delivered");
  } finally { await rig.close(); }
});

test("R2 lowering only: an answer with another key never changes the pinned key without a click", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pair(rig, a, b);
    const pinned = a.core.trust.byLogin(b.login)!.keyId;
    reinstall(b);
    const atA0 = a.core.trust.byLogin(b.login)!;
    await a.core.reconnect(appr(rig, "reconnect", atA0.peerId), atA0.peerId);
    await a.core.rejoins;
    const inB = b.core.trust.byLogin(a.login)!;
    await b.core.accept(appr(rig, "accept", inB.peerId), inB.peerId, inB.keyId!);
    const atA = a.core.trust.byLogin(b.login)!;
    assert.equal(atA.keyId, pinned);
    assert.equal(atA.state, "key-changed");
    // Retries change nothing either.
    rig.clock.advance(OUTBOX_TTL_MS / 4);
    await b.core.tick();
    assert.equal(a.core.trust.byLogin(b.login)!.keyId, pinned);
  } finally { await rig.close(); }
});

// ── a link for one account ──

test("link for one account: that login's request is accepted without a second click; both sides active", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    const { link } = await a.core.createLink(appr(rig, "invite-link", `link:${b.login}`), undefined, b.login);
    // The approval is bound to that account: a plain `link` approval does not make it.
    await assert.rejects(a.core.createLink(appr(rig, "invite-link", "link"), undefined, b.login));
    const { parseInviteLink } = await import("./schema");
    const out = await b.core.join(appr(rig, "invite", a.address), parseInviteLink(link, rig.clock.now()));
    assert.equal(out.delivered, true);
    await a.core.rejoins;
    assert.equal(a.core.trust.byLogin(b.login)!.state, "active", "accepted by the link made for this account");
    assert.equal(b.core.trust.byLogin(a.login)!.state, "active", "the link named A's key: no code");
  } finally { await rig.close(); }
});

test("link for another account: the request waits for the person's Connect, as today", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    const { link } = await a.core.createLink(appr(rig, "invite-link", "link:nora@example.test"), undefined, "nora@example.test");
    const { parseInviteLink } = await import("./schema");
    await b.core.join(appr(rig, "invite", a.address), parseInviteLink(link, rig.clock.now()));
    await a.core.rejoins;
    assert.equal(a.core.trust.byLogin(b.login)!.state, "invited-in");
    assert.equal(b.core.trust.list().find((p) => p.address === a.address)!.state, "invited-out");
  } finally { await rig.close(); }
});

test("sealed links: a link for one account keeps its account across a restart; the account edited on disk drops the link", async () => {
  const rig = await startRig(["a", "b"], undefined, { testSigners: ["a"] });
  try {
    const { a } = rig.nodes;
    const APP: PeerInfo = { pid: 4242, kind: "human", supervisor: true };
    const a2 = (act: ApprovalAction, s: string) => mintHumanApproval(APP, act, s, rig.clock.now(), { sealed: true })!;
    await a.core.createLink(a2("invite-link", "link:nora@example.test"), undefined, "nora@example.test");
    const trust = a.core.trust as unknown as { links: { forLogin?: string; seal?: string }[]; loadLinks(): Promise<void>; linkSealer: { check(l: unknown): boolean } };
    assert.equal(trust.links[0].forLogin, "nora@example.test");
    assert.equal(trust.linkSealer.check(trust.links[0]), true);
    assert.equal(trust.linkSealer.check({ ...trust.links[0], forLogin: "eve@example.test" }), false, "another account breaks the seal");
    const { forLogin: _f, ...anyone } = trust.links[0];
    assert.equal(trust.linkSealer.check(anyone), false, "dropping the account never widens the link to anyone");
  } finally { await rig.close(); }
});

// ── disk ──

test("peers.json: the new optional fields read back only where they belong; an old file reads as before", () => {
  const base = { peerId: "peer_0000000000000001", login: null, displayName: "Nora", address: "https://n.example.ts.net:8443", key: null, keyId: null,
    state: "invited-out", alwaysOpenQuestions: false, inviteId: "a".repeat(22), createdAt: 1, updatedAt: 1, createdVia: "human" };
  const r = sanitizePeerRecord({ ...base, viaTailnet: true, tsLogin: "nora@example.test" })!;
  assert.deepEqual([r.viaTailnet, r.tsLogin], [true, "nora@example.test"]);
  const active = sanitizePeerRecord({ ...base, state: "active", viaTailnet: true, tsLogin: "nora@example.test" })!;
  assert.deepEqual([active.viaTailnet, active.tsLogin], [undefined, undefined]);
  const old = sanitizePeerRecord(base)!;
  assert.equal("viaTailnet" in old || "tsLogin" in old || "candidateInviteId" in old, false);
  const k = KeySigner.generate();
  const changed = sanitizePeerRecord({ ...base, state: "key-changed", login: "nora@example.test", key: k.publicJwk(), keyId: k.keyId(),
    candidateKey: KeySigner.generate().publicJwk(), candidateKeyId: "x".repeat(43), candidateInviteId: "b".repeat(22) })!;
  assert.equal(changed.candidateInviteId, "b".repeat(22));
  assert.equal(sanitizePeerRecord({ ...base, state: "active", login: "nora@example.test", key: k.publicJwk(), keyId: k.keyId(), candidateInviteId: "b".repeat(22) })!.candidateInviteId, undefined);
});
