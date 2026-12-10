/** Multiplayer: trust changes need a one-time human approval; without it the service can only lower trust. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { OUTBOX_TTL_MS } from "./constants";
import { ensurePrivateDir, PersistError } from "./fsx";
import { jwkThumbprint } from "./signature";
import { expectSealValid, pairSealCheck, sealExpect, sealPair, type ExpectSeal, type ExpectSubject } from "./own-seal";
import { protocolFromHeader, protocolMinFromHeader } from "./schema";
import { KeySigner } from "./signer";
import { FileTrustStore, HumanApproval, mintHumanApproval, TrustError, type LinkRecord } from "./trust-store";

const HUMAN: PeerInfo = { pid: 1, kind: "human" };

async function fresh() {
  const dir = join(mkdtempSync(join(tmpdir(), "mp-trust-")), "multiplayer");
  await ensurePrivateDir(dir);
  let t = 1_000_000;
  const now = () => t;
  const store = new FileTrustStore(dir, now);
  await store.load();
  return { dir, store, advance: (ms: number) => { t += ms; }, now, cleanup: () => rmSync(join(dir, ".."), { recursive: true, force: true }) };
}

test("approvals: only a human verdict mints one; agents, unknown callers and remote devices get none; not constructible", () => {
  assert.ok(mintHumanApproval(HUMAN, "invite", "x", 0) instanceof HumanApproval);
  assert.equal(mintHumanApproval({ pid: 1, kind: "agent", agent: "claude" }, "invite", "x", 0), null);
  assert.equal(mintHumanApproval({ pid: null, kind: "unknown", reason: "no-match" }, "invite", "x", 0), null);
  assert.equal(mintHumanApproval({ pid: null, kind: "human", remote: { device: "d" } }, "invite", "x", 0), null);
  assert.throws(() => new HumanApproval(Symbol("mint-human-approval"), "invite", "x", Infinity));
});

test("mutations that add or restore trust throw without a valid approval; approval is one-time and expires after 30 s", async () => {
  const f = await fresh();
  try {
    const addr = "https://b.example.ts.net:8443";
    assert.throws(() => f.store.invite(null as never, { address: addr, displayName: "B" }), TrustError);
    const wrong = mintHumanApproval(HUMAN, "accept", addr, f.now())!;
    assert.throws(() => f.store.invite(wrong, { address: addr, displayName: "B" }), TrustError);
    const a = mintHumanApproval(HUMAN, "invite", addr, f.now())!;
    const rec = f.store.invite(a, { address: addr, displayName: "B" });
    assert.equal(rec.state, "invited-out");
    assert.throws(() => f.store.invite(a, { address: "https://c.example.ts.net:8443", displayName: "C" }), TrustError);
    const late = mintHumanApproval(HUMAN, "invite", "https://c.example.ts.net:8443", f.now())!;
    f.advance(30_001);
    assert.throws(() => f.store.invite(late, { address: "https://c.example.ts.net:8443", displayName: "C" }), TrustError);
  } finally { f.cleanup(); }
});

test("incoming invite is not trust; accept needs the key the human saw; key change lowers trust until confirmed", async () => {
  const f = await fresh();
  try {
    const k1 = KeySigner.generate();
    const inv = f.store.recordIncomingInvite({ login: "a@example.test", displayName: "A", address: "https://a.example.ts.net:8443", key: k1.publicJwk(), inviteId: "I".repeat(22) });
    assert.equal(inv.state, "invited-in");
    assert.throws(() => f.store.recordIncomingInvite({ login: "a@example.test", displayName: "A", address: "https://a.example.ts.net:8443", key: k1.publicJwk(), inviteId: "J".repeat(22) }), TrustError);
    assert.throws(() => f.store.accept(mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!, inv.peerId, KeySigner.generate().keyId()), /key-mismatch/);
    const act = f.store.accept(mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!, inv.peerId, k1.keyId());
    assert.equal(act.state, "active");
    const k2 = KeySigner.generate();
    const kc = f.store.markKeyChanged(inv.peerId, k2.publicJwk())!;
    assert.equal(kc.state, "key-changed");
    assert.equal(kc.keyId, k1.keyId());
    assert.equal(f.store.byKeyId(k2.keyId()), null);
    assert.throws(() => f.store.confirmKey(mintHumanApproval(HUMAN, "confirm-key", inv.peerId, f.now())!, inv.peerId, KeySigner.generate().keyId()), /key-mismatch/);
    const ok = f.store.confirmKey(mintHumanApproval(HUMAN, "confirm-key", inv.peerId, f.now())!, inv.peerId, k2.keyId());
    assert.equal(ok.keyId, k2.keyId());
    assert.equal(ok.state, "active");
  } finally { f.cleanup(); }
});

test("a waiting key candidate is never replaced by another key: the key whose words were shown is the only one a confirmation pins", async () => {
  const f = await fresh();
  try {
    const k1 = KeySigner.generate(), k2 = KeySigner.generate(), k3 = KeySigner.generate();
    const inv = f.store.recordIncomingInvite({ login: "a@example.test", displayName: "A", address: "https://a.example.ts.net:8443", key: k1.publicJwk(), inviteId: "I".repeat(22) });
    f.store.accept(mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!, inv.peerId, k1.keyId());
    assert.equal(f.store.markKeyChanged(inv.peerId, k2.publicJwk())!.candidateKeyId, k2.keyId());
    // Another offer (any local process can send `pair` with a forged login) while the human compares k2's words.
    assert.equal(f.store.markKeyChanged(inv.peerId, k3.publicJwk()), null, "the second key is refused");
    assert.equal(f.store.byId(inv.peerId)!.candidateKeyId, k2.keyId(), "the candidate shown stays");
    assert.equal(f.store.markKeyChanged(inv.peerId, k2.publicJwk())!.candidateKeyId, k2.keyId(), "the same key again is fine");
    assert.throws(() => f.store.confirmKey(mintHumanApproval(HUMAN, "confirm-key", inv.peerId, f.now())!, inv.peerId, k3.keyId()), /key-mismatch/);
    assert.equal(f.store.confirmKey(mintHumanApproval(HUMAN, "confirm-key", inv.peerId, f.now())!, inv.peerId, k2.keyId()).keyId, k2.keyId());
  } finally { f.cleanup(); }
});

test("completeOutgoing only for a human-created invite with the same invite id; peers.json is 0600 and reloads", async () => {
  const f = await fresh();
  try {
    const addr = "https://b.example.ts.net:8443";
    const rec = f.store.invite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "B" });
    const kb = KeySigner.generate();
    assert.throws(() => f.store.completeOutgoing(rec.peerId, "b@example.test", kb.publicJwk(), "X".repeat(22)), TrustError);
    const done = f.store.completeOutgoing(rec.peerId, "b@example.test", kb.publicJwk(), rec.inviteId!);
    assert.equal(done.state, "unconfirmed", "another person waits for the code comparison on the inviting side");
    assert.throws(() => f.store.completeOutgoing(rec.peerId, "b@example.test", kb.publicJwk(), rec.inviteId!), TrustError);
    await f.store.flush();
    const file = join(f.dir, "peers.json");
    assert.equal(statSync(file).mode & 0o777, 0o600);
    assert.equal(statSync(f.dir).mode & 0o777, 0o700);
    assert.match(readFileSync(file, "utf8"), /b@example\.test/);
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    assert.equal(again.byLogin("b@example.test")!.keyId, kb.keyId());
  } finally { f.cleanup(); }
});

test("the answer to our invite never becomes active without the code comparison when seals apply, even with this Mac's own login", async () => {
  const f = await fresh();
  try {
    const APP: PeerInfo = { pid: 1, kind: "human", supervisor: true };
    const own = "nora@example.test";
    const plain = f.store.invite(mintHumanApproval(APP, "invite", "https://mini.example.ts.net:8443", f.now())!, { address: "https://mini.example.ts.net:8443", displayName: "MINI" });
    assert.equal(f.store.completeOutgoing(plain.peerId, own, KeySigner.generate().publicJwk(), plain.inviteId!, { selfLogin: own }).state, "active",
      "without seals (tests built with file-ok) another Mac of this login is active at once");
    f.store.appOnly = true;
    const addr = "https://sam.example.ts.net:8443";
    const rec = f.store.invite(mintHumanApproval(APP, "invite", addr, f.now(), { sealed: true })!, { address: addr, displayName: "Sam" });
    const done = f.store.completeOutgoing(rec.peerId, own, KeySigner.generate().publicJwk(), rec.inviteId!, { selfLogin: own });
    assert.equal(done.state, "unconfirmed", "the login is a header a local process can forge: it never replaces the comparison");
  } finally { f.cleanup(); }
});

test("one durable commit of a pair at a time; a lowering that lands during the write is never undone", async () => {
  const f = await fresh();
  try {
    const addr = "https://sam.example.ts.net:8443";
    const rec = f.store.invite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "Sam" });
    const ks = KeySigner.generate();
    f.store.completeOutgoing(rec.peerId, "sam@example.test", ks.publicJwk(), rec.inviteId!);
    const plan = () => f.store.planConfirmPair(mintHumanApproval(HUMAN, "confirm-pair", rec.peerId, f.now())!, rec.peerId, ks.keyId());
    const [one, two] = [plan(), plan()];
    const both = await Promise.allSettled([f.store.commit(one), f.store.commit(two)]);
    assert.equal(both[0].status, "fulfilled");
    assert.equal(both[1].status === "rejected" && (both[1].reason as TrustError).code, "in-progress", "the second gesture is refused before any write");
    // A key offer (a lowering) arrives while a resume is being written: the pair stays key-changed, in memory and on disk.
    f.store.setState(mintHumanApproval(HUMAN, "pause", rec.peerId, f.now())!, rec.peerId, "paused");
    const resume = f.store.commit(f.store.planSetState(mintHumanApproval(HUMAN, "resume", rec.peerId, f.now())!, rec.peerId, "active"));
    f.store.markKeyChanged(rec.peerId, KeySigner.generate().publicJwk());
    await assert.rejects(resume, (e: unknown) => (e as TrustError).code === "bad-state");
    assert.equal(f.store.byId(rec.peerId)!.state, "key-changed");
    await f.store.flush();
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    assert.equal(again.byId(rec.peerId)!.state, "key-changed", "the file holds the lowering, not the resume");
  } finally { f.cleanup(); }
});

test("approvals raising trust come only from the app process when seals apply; the store refuses them even if a route forgot its guard", async () => {
  const f = await fresh();
  try {
    const APP: PeerInfo = { pid: 1, kind: "human", supervisor: true };
    for (const action of ["accept", "invite", "confirm-key", "resume", "confirm-pair", "accept-requests"] as const) {
      assert.equal(mintHumanApproval(HUMAN, action, "x", f.now(), { sealed: true }), null, `${action}: a human outside the app gets no approval`);
      assert.ok(mintHumanApproval(APP, action, "x", f.now(), { sealed: true }) instanceof HumanApproval, `${action}: the app process does`);
    }
    // Lowering stays open to any human.
    for (const action of ["pause", "remove", "decline", "settings"] as const) {
      assert.ok(mintHumanApproval(HUMAN, action, "x", f.now(), { sealed: true }) instanceof HumanApproval, `${action}: lowering`);
    }
    // A store of a sealed core refuses an approval that was not minted for the app, whatever minted it.
    f.store.appOnly = true;
    const k1 = KeySigner.generate();
    const inv = f.store.recordIncomingInvite({ login: "nora@example.test", displayName: "Nora", address: "https://nora.example.ts.net:8443", key: k1.publicJwk(), inviteId: "I".repeat(22) });
    const loose = mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!;
    assert.throws(() => f.store.accept(loose, inv.peerId, k1.keyId()), /no-approval/);
    assert.throws(() => f.store.accept(null as never, inv.peerId, k1.keyId()), /no-approval/);
    assert.equal(f.store.byId(inv.peerId)!.state, "invited-in");
    const ok = f.store.accept(mintHumanApproval(APP, "accept", inv.peerId, f.now(), { sealed: true })!, inv.peerId, k1.keyId());
    assert.equal(ok.state, "active");
  } finally { f.cleanup(); }
});

test("incoming invites: 20 may wait; one older than 24 h is dropped, so the next invite passes and the old one has no row", async () => {
  const f = await fresh();
  try {
    const invite = (i: number) => f.store.recordIncomingInvite({ login: `p${i}@example.test`, displayName: `P${i}`, address: `https://p${i}.example.ts.net:8443`,
      key: KeySigner.generate().publicJwk(), inviteId: String(i).padStart(22, "I") });
    for (let i = 0; i < 20; i++) invite(i);
    assert.throws(() => invite(20), /too-many/);
    f.advance(24 * 60 * 60 * 1000 + 1);
    const fresh21 = invite(21);
    assert.equal(fresh21.state, "invited-in");
    const rows = f.store.list();
    assert.equal(rows.length, 1, "the 20 old invites are gone");
    assert.equal(rows[0].peerId, fresh21.peerId);
  } finally { f.cleanup(); }
});

test("incoming invites: one login holds at most 2 waiting invites, so it cannot take the pool from another person", async () => {
  const f = await fresh();
  try {
    const invite = (login: string, i: number) => f.store.recordIncomingInvite({ login, displayName: `P${i}`, address: `https://p${i}.example.ts.net:8443`,
      key: KeySigner.generate().publicJwk(), inviteId: String(i).padStart(22, "I") });
    invite("flood@example.test", 1);
    invite("flood@example.test", 2);
    assert.throws(() => invite("flood@example.test", 3), /too-many/, "a third waiting invite of one login");
    assert.equal(invite("nora@example.test", 4).state, "invited-in", "another person can still invite");
    // Committed through the write queue, the limit is counted there too.
    await assert.rejects(f.store.commit(f.store.planIncomingInvite({ login: "nora@example.test", displayName: "N2", address: "https://p5.example.ts.net:8443",
      key: KeySigner.generate().publicJwk(), inviteId: "5".padStart(22, "I") })).then(() => f.store.commit(f.store.planIncomingInvite({ login: "nora@example.test",
      displayName: "N3", address: "https://p6.example.ts.net:8443", key: KeySigner.generate().publicJwk(), inviteId: "6".padStart(22, "I") }))), /too-many/);
    assert.equal(f.store.list().filter((p) => p.login === "flood@example.test").length, 2);
  } finally { f.cleanup(); }
});

test("waiting invites and duplicate keys are checked in the write queue: 25 invites written at once leave exactly 20, and one key never makes two pairs", async () => {
  const f = await fresh();
  try {
    // Another write of peers.json is under way: every commit waits for it.
    const file = (f.store as unknown as { file: { queue: Promise<void> } }).file;
    let release!: () => void;
    file.queue = file.queue.then(() => new Promise<void>((r) => { release = r; }));
    const plan = (i: number, key = KeySigner.generate().publicJwk()) => f.store.planIncomingInvite({ login: `p${i}@example.test`, displayName: `P${i}`,
      address: `https://p${i}.example.ts.net:8443`, key, inviteId: String(i).padStart(22, "I") });
    const outcome = (p: Promise<unknown>) => p.then(() => "ok", (e: unknown) => (e instanceof TrustError ? e.code : String(e)));
    const shared = KeySigner.generate().publicJwk();
    const dups = [outcome(f.store.commit(plan(100, shared))), outcome(f.store.commit(plan(101, shared)))];
    const many = Array.from({ length: 25 }, (_, i) => outcome(f.store.commit(plan(i))));
    await new Promise((r) => setTimeout(r, 0));
    release();
    assert.deepEqual((await Promise.all(dups)).sort(), ["duplicate", "ok"], "one key, one pair");
    const res = await Promise.all(many);
    assert.equal(res.filter((x) => x === "ok").length, 19, "with the pair of the shared key, 20 invites wait");
    assert.ok(res.filter((x) => x !== "ok").every((x) => x === "too-many"));
    assert.equal(f.store.list().filter((p) => p.state === "invited-in").length, 20);
    await f.store.flush();
    const disk = new FileTrustStore(f.dir, f.now);
    await disk.load();
    assert.equal(disk.list().length, 20, "the same 20 on disk");
  } finally { f.cleanup(); }
});

test("the answer to our invite and an incoming invite carrying the same key, written at once: the one written second is refused as a duplicate", async () => {
  const f = await fresh();
  try {
    const addr = "https://b.example.ts.net:8443";
    const out = f.store.invite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "B" });
    await f.store.flush();
    const file = (f.store as unknown as { file: { queue: Promise<void> } }).file;
    let release!: () => void;
    file.queue = file.queue.then(() => new Promise<void>((r) => { release = r; }));
    const key = KeySigner.generate().publicJwk();
    const outcome = (p: Promise<unknown>) => p.then(() => "ok", (e: unknown) => (e instanceof TrustError ? e.code : String(e)));
    const incoming = outcome(f.store.commit(f.store.planIncomingInvite({ login: "c@example.test", displayName: "C", address: "https://c.example.ts.net:8443",
      key, inviteId: "J".repeat(22) })));
    const answer = outcome(f.store.commit(f.store.planCompleteOutgoing(out.peerId, "b@example.test", key, out.inviteId!)));
    await new Promise((r) => setTimeout(r, 0));
    release();
    assert.deepEqual([await incoming, await answer], ["ok", "duplicate"]);
    assert.equal(f.store.list().filter((p) => p.keyId === jwkThumbprint(key)).length, 1, "one pair holds the key");
    assert.equal(f.store.byId(out.peerId)?.state, "invited-out");
  } finally { f.cleanup(); }
});

test("a lowering never seals a pair whose pair seal is missing: no seal appears over fields nothing proved", async () => {
  const dir = join(mkdtempSync(join(tmpdir(), "mp-trust-")), "multiplayer");
  await ensurePrivateDir(dir);
  try {
    const self = KeySigner.generate(), pair = KeySigner.generate();
    const t = 1_000_000;
    const rec = { peerId: "peer_0123456789abcdef", login: "nora@example.test", displayName: "Studio", address: "https://studio.example.ts.net:8443",
      key: pair.publicJwk(), keyId: pair.keyId(), state: "active", alwaysOpenQuestions: false, inviteId: null, createdAt: 1, updatedAt: 1,
      createdVia: "human", role: "person" };
    writeFileSync(join(dir, "peers.json"), JSON.stringify({ v: 1, peers: [rec] }), { mode: 0o600 });
    // Read before seals apply (trusted as read), then seals start: the pair is trusted in memory and has no pair seal.
    const store = new FileTrustStore(dir, () => t);
    await store.load();
    store.sealer = { seal: (p) => sealPair(self, p, t), check: (p) => pairSealCheck(self, p) };
    const p = store.byId(rec.peerId)!;
    assert.deepEqual([p.untrusted ?? false, pairSealCheck(self, p)], [false, "none"]);

    store.setState(mintHumanApproval(HUMAN, "pause", rec.peerId, t)!, rec.peerId, "paused");
    await new Promise((r) => setTimeout(r, 20));
    await store.flush();
    assert.equal(pairSealCheck(self, store.byId(rec.peerId)!), "none", "no seal in memory after the pause");
    const disk = (JSON.parse(readFileSync(join(dir, "peers.json"), "utf8")) as { peers: Array<{ pairSeal?: unknown; state: string }> }).peers[0];
    assert.deepEqual([disk.state, disk.pairSeal ?? null], ["paused", null], "no seal on disk after the pause");
  } finally { rmSync(join(dir, ".."), { recursive: true, force: true }); }
});

// ── invite links ──

const LINKS = (dir: string) => join(dir, "links.json");
/** Makes writes of links.json fail (a directory takes its name) until the returned function puts it back. */
function blockLinks(dir: string): () => void {
  const p = LINKS(dir);
  const kept = `${p}.kept`;
  const had = (() => { try { statSync(p); return true; } catch { return false; } })();
  if (had) renameSync(p, kept);
  mkdirSync(join(p, "held"), { recursive: true });
  return () => { rmSync(p, { recursive: true, force: true }); if (had) renameSync(kept, p); };
}

test("links: made only with the approval invite-link (the app only when sealed); only the hash is on disk, before the secret is returned", async () => {
  const f = await fresh();
  try {
    await assert.rejects(f.store.createLink(null as never), /no-approval/);
    await assert.rejects(f.store.createLink(mintHumanApproval(HUMAN, "invite", "link", f.now())!), /no-approval/);
    assert.equal(mintHumanApproval(HUMAN, "invite-link", "link", f.now(), { sealed: true }), null, "a human outside the app gets no approval when sealed");
    const { secret, expiresAt } = await f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!);
    assert.match(secret, /^[A-Za-z0-9_-]{43}$/);
    assert.equal(expiresAt, f.now() + 24 * 60 * 60 * 1000);
    const file = readFileSync(LINKS(f.dir), "utf8");
    assert.ok(!file.includes(secret), "the secret is never on disk");
    assert.ok(file.includes(createHash("sha256").update(secret).digest("hex")), "its hash is, already when createLink resolves");
    assert.equal(statSync(LINKS(f.dir)).mode & 0o777, 0o600);
  } finally { f.cleanup(); }
});

test("links: one use; the same key again is a retry; a wrong secret, another key, expiry and revoking refuse", async () => {
  const f = await fresh();
  const mk = async () => (await f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!)).secret;
  try {
    const k = KeySigner.generate().keyId(), other = KeySigner.generate().keyId();
    const s1 = await mk();
    assert.equal(await f.store.useLink(s1.slice(0, -1) + (s1.endsWith("A") ? "B" : "A"), k), "invalid");
    assert.equal(await f.store.useLink(s1, k), "ok");
    assert.equal(await f.store.useLink(s1, other), "used");
    assert.equal(await f.store.useLink(s1, k), "again");
    const spent = JSON.parse(readFileSync(LINKS(f.dir), "utf8")).links[0];
    assert.equal(spent.usedBy, k, "the use is on disk when useLink resolves");
    assert.equal(typeof spent.usedAt, "number");
    // After a restart the link stays spent.
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    assert.equal(await again.useLink(s1, other), "used");
    const s2 = await mk();
    f.advance(24 * 60 * 60 * 1000);
    assert.equal(await f.store.useLink(s2, k), "expired");
    const s3 = await mk();
    assert.equal(await f.store.revokeLinks(null as never).catch((e) => String(e)), "Error: no-approval");
    assert.equal(await f.store.revokeLinks(mintHumanApproval(HUMAN, "revoke-links", "link", f.now(), { sealed: true })!), 1, "revoking is lowering: any human");
    assert.equal(await f.store.useLink(s3, k), "invalid");
    assert.deepEqual(f.store.openLinks(), []);
  } finally { f.cleanup(); }
});

test("links: at most 5 open; a sixth stops the oldest open one", async () => {
  const f = await fresh();
  try {
    const made: string[] = [];
    for (let i = 0; i < 6; i++) {
      made.push((await f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!)).secret);
      f.advance(1000);
    }
    assert.equal(f.store.openLinks().length, 5);
    const k = KeySigner.generate().keyId();
    assert.equal(await f.store.useLink(made[0], k), "invalid", "the oldest is gone");
    for (const s of made.slice(1)) assert.equal(await f.store.useLink(s, KeySigner.generate().keyId()), "ok");
  } finally { f.cleanup(); }
});

test("links: a use that cannot be written fails (PersistError) and the link stays spent; a link that cannot be written does not exist", async () => {
  const f = await fresh();
  try {
    const { secret } = await f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!);
    const unblock = blockLinks(f.dir);
    const k = KeySigner.generate().keyId();
    await assert.rejects(f.store.useLink(secret, k), PersistError);
    assert.equal(await f.store.useLink(secret, KeySigner.generate().keyId()), "used", "spent in memory although the write failed");
    await assert.rejects(f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!), PersistError);
    assert.equal(f.store.openLinks().length, 0, "the link that was not written does not exist");
    unblock();
  } finally { f.cleanup(); }
});

test("links: a sealed store reads only links with a valid seal (a hash written by hand is dropped)", async () => {
  const f = await fresh();
  try {
    const sealer = { seal: async (l: LinkRecord) => `ok:${l.id}:${l.hash}`, check: (l: LinkRecord) => l.seal === `ok:${l.id}:${l.hash}` };
    f.store.linkSealer = sealer;
    const { secret } = await f.store.createLink(mintHumanApproval(HUMAN, "invite-link", "link", f.now())!);
    const forged = "F".repeat(43);
    const raw = JSON.parse(readFileSync(LINKS(f.dir), "utf8"));
    raw.links.push({ ...raw.links[0], id: "lnk_00000000000000ff", hash: createHash("sha256").update(forged).digest("hex") });
    writeFileSync(LINKS(f.dir), JSON.stringify(raw), { mode: 0o600 });
    const again = new FileTrustStore(f.dir, f.now);
    again.linkSealer = sealer;
    await again.load();
    assert.equal(await again.useLink(forged, KeySigner.generate().keyId()), "invalid");
    assert.equal(await again.useLink(secret, KeySigner.generate().keyId()), "ok");
  } finally { f.cleanup(); }
});

test("joined by a link: active without the code comparison only when the answer carries the key the link named", async () => {
  const f = await fresh();
  const join_ = async (addr: string, expect: string | null, viaLink = true) => {
    const ch = f.store.planInvite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "A" });
    if (viaLink) ch.next.viaLink = true;
    const p = f.store.apply(ch);
    if (expect) await f.store.expectKey(p.peerId, expect);
    return p;
  };
  try {
    const kA = KeySigner.generate(), kX = KeySigner.generate();
    const ok = await join_("https://a.example.ts.net:8443", kA.keyId());
    const r1 = f.store.completeOutgoing(ok.peerId, "a@example.test", kA.publicJwk(), ok.inviteId!);
    assert.equal(r1.state, "active");
    assert.equal(r1.linkKeyMismatch, undefined);
    assert.equal(r1.expectKeyId, undefined, "the expectation ends with the answer");
    assert.equal(f.store.expectedKey(ok.peerId), null);
    const bad = await join_("https://x.example.ts.net:8443", kA.keyId());
    const r2 = f.store.completeOutgoing(bad.peerId, "x@example.test", kX.publicJwk(), bad.inviteId!);
    assert.equal(r2.state, "unconfirmed", "another key than the link named waits for the code");
    assert.equal(r2.linkKeyMismatch, true);
    // The comparison of the code clears the mark.
    const c = f.store.apply(f.store.planConfirmPair(mintHumanApproval(HUMAN, "confirm-pair", bad.peerId, f.now())!, bad.peerId, kX.keyId()));
    assert.equal(c.state, "active");
    assert.equal(c.linkKeyMismatch, undefined);
    // An ordinary invite (no link) takes no expectation at all.
    const kY = KeySigner.generate();
    const plain = await join_("https://y.example.ts.net:8443", null, false);
    await assert.rejects(f.store.expectKey(plain.peerId, kY.keyId()), /bad-state/);
    assert.equal(f.store.completeOutgoing(plain.peerId, "y@example.test", kY.publicJwk(), plain.inviteId!).state, "unconfirmed");
  } finally { await f.store.flush(); f.cleanup(); }
});

/** The expectation sealer as the core builds it, over one installation key. */
function expectSealerOf(signer: KeySigner) {
  return { seal: (e: ExpectSubject) => sealExpect(signer, e, 1), check: (e: ExpectSubject, s: ExpectSeal | null | undefined) => expectSealValid(signer, e, s) };
}

test("joined by a link: the expected key is on disk under the installation key's seal and survives a restart; a file edit is dropped", async () => {
  const f = await fresh();
  const install = KeySigner.generate();
  f.store.expectSealer = expectSealerOf(install);
  const join_ = async (addr: string, keyId: string) => {
    const ch = f.store.planInvite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "A" });
    ch.next.viaLink = true;
    const p = await f.store.commit(ch);
    await f.store.expectKey(p.peerId, keyId);
    return p;
  };
  const reload = async (signer: KeySigner = install) => {
    const again = new FileTrustStore(f.dir, f.now);
    again.expectSealer = expectSealerOf(signer);
    await again.load();
    return again;
  };
  const edit = (fn: (rec: Record<string, unknown>) => void) => {
    const raw = JSON.parse(readFileSync(join(f.dir, "peers.json"), "utf8")) as { peers: Record<string, unknown>[] };
    for (const rec of raw.peers) fn(rec);
    writeFileSync(join(f.dir, "peers.json"), JSON.stringify(raw), { mode: 0o600 });
  };
  try {
    const kZ = KeySigner.generate(), kW = KeySigner.generate();
    const z = await join_("https://z.example.ts.net:8443", kZ.keyId());
    const onDisk = JSON.parse(readFileSync(join(f.dir, "peers.json"), "utf8")).peers.find((p: { peerId: string }) => p.peerId === z.peerId);
    assert.equal(onDisk.expectKeyId, kZ.keyId(), "on disk before expectKey resolves");
    assert.equal(onDisk.expectSeal.v, 1);
    // The service restarts before the accept arrives: the pair still becomes active with the key the link named.
    const again = await reload();
    assert.equal(again.expectedKey(z.peerId), kZ.keyId());
    const rz = again.completeOutgoing(z.peerId, "z@example.test", kZ.publicJwk(), z.inviteId!);
    assert.equal(rz.state, "active", "not unconfirmed after a restart");
    assert.equal(rz.expectKeyId, undefined);
    assert.equal(rz.expectSeal, undefined);
    await again.persist();
    // A key id edited into the file (the seal no longer matches): the expectation is dropped, the pair waits.
    const w = await join_("https://w.example.ts.net:8443", kZ.keyId());
    edit((rec) => { if (rec.peerId === w.peerId) rec.expectKeyId = kW.keyId(); });
    const edited = await reload();
    assert.equal(edited.expectedKey(w.peerId), null);
    assert.equal(edited.byId(w.peerId)!.expectKeyId, undefined, "both fields leave the record");
    const rw = edited.completeOutgoing(w.peerId, "w@example.test", kW.publicJwk(), w.inviteId!);
    assert.equal(rw.state, "unconfirmed");
    assert.equal(rw.linkKeyMismatch, undefined, "no expectation, no mismatch mark: the ordinary code comparison");
    // A seal edited (or copied from another pair), and a seal made by another installation key: dropped too.
    const v = await join_("https://v.example.ts.net:8443", kZ.keyId());
    edit((rec) => { if (rec.peerId === v.peerId) (rec.expectSeal as { sig: string }).sig = `${"A".repeat(85)}B`; });
    assert.equal((await reload()).expectedKey(v.peerId), null, "tampered seal");
    const u = await join_("https://u.example.ts.net:8443", kZ.keyId());
    const other = await reload(KeySigner.generate());
    assert.equal(other.expectedKey(u.peerId), null, "another installation key");
    assert.equal(other.completeOutgoing(u.peerId, "u@example.test", kZ.publicJwk(), u.inviteId!).state, "unconfirmed");
    // The field on a pair that is no invite out is never read back, even with its own genuine seal.
    const q = await join_("https://q.example.ts.net:8443", kZ.keyId());
    const qSeal = f.store.byId(q.peerId)!.expectSeal;
    assert.equal(f.store.completeOutgoing(q.peerId, "q@example.test", kZ.publicJwk(), q.inviteId!).state, "active");
    await f.store.persist();
    edit((rec) => { if (rec.peerId === q.peerId) { rec.expectKeyId = kZ.keyId(); rec.expectSeal = qSeal; } });
    assert.equal((await reload()).byId(q.peerId)!.expectKeyId, undefined);
  } finally { await f.store.flush(); f.cleanup(); }
});

test("protocol of a pair: noted in memory and written in the background, outside the seal; any value of the unsigned header never changes trust", async () => {
  const f = await fresh();
  try {
    const k = KeySigner.generate();
    const inv = f.store.recordIncomingInvite({ login: "a@example.test", displayName: "A", address: "https://a.example.ts.net:8443", key: k.publicJwk(), inviteId: "I".repeat(22) });
    const act = f.store.accept(mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!, inv.peerId, k.keyId());
    const before = { ...f.store.byId(act.peerId)! };
    let changes = 0;
    f.store.onChange = () => { changes++; };
    for (const header of [undefined, "", "0", "1", "2", "3", "999", "1000", "-1", "2.5", "abc", "02", " 2", "2 ", "9".repeat(20)]) {
      const n = protocolFromHeader(header);
      assert.ok(Number.isSafeInteger(n) && n >= 1 && n <= 999, `header ${JSON.stringify(header)} reads as 1..999`);
      f.store.noteProtocol(act.peerId, n, protocolMinFromHeader(header));
      const now = f.store.byId(act.peerId)!;
      assert.equal(now.peerProtocol, n);
      for (const k2 of ["state", "key", "keyId", "login", "address", "alwaysOpenQuestions", "role", "pairSeal", "untrusted", "updatedAt"] as const) {
        assert.deepEqual(now[k2], before[k2], `${k2} unchanged by header ${JSON.stringify(header)}`);
      }
    }
    assert.equal(changes, 0, "no change event: nothing about trust changed");
    f.store.noteProtocol(act.peerId, 2, 1);
    await f.store.persist();
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    assert.equal(again.byId(act.peerId)!.peerProtocol, 2);
    assert.equal(again.byId(act.peerId)!.peerProtocolMin, 1);
    assert.equal(again.byId(act.peerId)!.state, "active");
    // A min above the protocol said with it is not kept (a hint that contradicts itself).
    again.noteProtocol(act.peerId, 2, 5);
    assert.equal(again.byId(act.peerId)!.peerProtocolMin, undefined);
  } finally { await f.store.flush(); f.cleanup(); }
});

// ── Etap 1: pair lifecycle (removal records, gone, repair exchange) ──

/** An active pair of `login` with a fresh key (an invite accepted by a human). */
function activePair(f: Awaited<ReturnType<typeof fresh>>, login = "a@example.test", address = "https://a.example.ts.net:8443") {
  const k = KeySigner.generate();
  const inv = f.store.recordIncomingInvite({ login, displayName: "A", address, key: k.publicJwk(), inviteId: "I".repeat(22) });
  return { key: k, peer: f.store.accept(mintHumanApproval(HUMAN, "accept", inv.peerId, f.now())!, inv.peerId, k.keyId()) };
}

test("removal record: only a person's Remove of a pair with a key leaves one (not a decline, not a cancelled invite); it survives a reload next to the pairs and an older reader of peers.json still reads the pairs", async () => {
  const f = await fresh();
  try {
    const { key, peer } = activePair(f);
    f.store.remove(mintHumanApproval(HUMAN, "remove", peer.peerId, f.now())!, peer.peerId);
    assert.deepEqual(f.store.removals().map((r) => [r.login, r.keyId, r.address]), [["a@example.test", key.keyId(), "https://a.example.ts.net:8443"]]);
    assert.equal(f.store.removedFor("a@example.test", key.keyId()), true);
    assert.equal(f.store.removedFor("a@example.test", KeySigner.generate().keyId()), false, "another key of that login is not removed");
    // A declined invite and a cancelled invite out leave nothing.
    const k2 = KeySigner.generate();
    const inv = f.store.recordIncomingInvite({ login: "c@example.test", displayName: "C", address: "https://c.example.ts.net:8443", key: k2.publicJwk(), inviteId: "J".repeat(22) });
    f.store.remove(mintHumanApproval(HUMAN, "decline", inv.peerId, f.now())!, inv.peerId);
    const out = f.store.invite(mintHumanApproval(HUMAN, "invite", "https://d.example.ts.net:8443", f.now())!, { address: "https://d.example.ts.net:8443", displayName: "D" });
    f.store.remove(mintHumanApproval(HUMAN, "remove", out.peerId, f.now())!, out.peerId);
    assert.equal(f.store.removals().length, 1);
    await f.store.persist();
    const raw = JSON.parse(readFileSync(join(f.dir, "peers.json"), "utf8"));
    assert.deepEqual(Object.keys(raw).sort(), ["peers", "removed", "v"]);
    assert.ok(raw.v === 1 && Array.isArray(raw.peers), "an older build reads `v` and `peers` only, as before");
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    assert.equal(again.removedFor("a@example.test", key.keyId()), true, "kept across a restart");
    // A removal record read with a bad shape is dropped, the pairs still load.
    raw.removed.push({ login: "x", keyId: "short", address: "http://evil", at: -1 }, "junk");
    writeFileSync(join(f.dir, "peers.json"), JSON.stringify(raw), { mode: 0o600 });
    const third = new FileTrustStore(f.dir, f.now);
    await third.load();
    assert.equal(third.removals().length, 1);
  } finally { f.cleanup(); }
});

test("removal records: cleared when the person here invites that address or accepts that key again; aged out after 90 days; at most 200", async () => {
  const f = await fresh();
  try {
    const { key, peer } = activePair(f);
    f.store.remove(mintHumanApproval(HUMAN, "remove", peer.peerId, f.now())!, peer.peerId);
    f.store.forgetRemoval({ login: "a@example.test", keyId: key.keyId() });
    assert.equal(f.store.removals().length, 0);
    const p2 = activePair(f);
    f.store.remove(mintHumanApproval(HUMAN, "remove", p2.peer.peerId, f.now())!, p2.peer.peerId);
    f.store.forgetRemoval({ address: "https://a.example.ts.net:8443" });
    assert.equal(f.store.removals().length, 0);
    const p3 = activePair(f);
    f.store.remove(mintHumanApproval(HUMAN, "remove", p3.peer.peerId, f.now())!, p3.peer.peerId);
    f.advance(90 * 24 * 60 * 60 * 1000 + 1);
    assert.equal(f.store.removedFor("a@example.test", p3.key.keyId()), false, "aged out");
    for (let i = 0; i < 205; i++) {
      const p = activePair(f, `u${i}@example.test`, `https://u${i}.example.ts.net:8443`);
      f.store.remove(mintHumanApproval(HUMAN, "remove", p.peer.peerId, f.now())!, p.peer.peerId);
      f.advance(1);
    }
    const all = f.store.removals();
    assert.equal(all.length, 200);
    assert.equal(all[0].login, "u5@example.test", "the oldest go first");
  } finally { f.cleanup(); }
});

test("repair exchange: same pair id, key and state; the expected key is sealed and survives a reload only with a valid seal; `gone` is a lowering without approval and Reconnect needs one", async () => {
  const f = await fresh();
  try {
    const signer = KeySigner.generate();
    f.store.expectSealer = { seal: (e) => sealExpect(signer, e, f.now()), check: (e, s) => expectSealValid(signer, e, s) };
    const { key, peer } = activePair(f);
    const gone = f.store.markGone(peer.peerId)!;
    assert.deepEqual([gone.state, gone.gone?.by, gone.keyId], ["active", "peer", key.keyId()]);
    // Reconnect without the approval of a person: refused, nothing changes.
    await assert.rejects(() => f.store.planRepair(peer.peerId, { approval: { a: null as never, action: "reconnect", subject: peer.peerId } }), /no-approval/);
    const ch = await f.store.planRepair(peer.peerId, { approval: { a: mintHumanApproval(HUMAN, "reconnect", peer.peerId, f.now())!, action: "reconnect", subject: peer.peerId } });
    const r = await f.store.commitRepair(ch);
    assert.deepEqual([r.peerId, r.keyId, r.state, r.gone ?? null, r.expectKeyId], [peer.peerId, key.keyId(), "active", null, key.keyId()]);
    assert.ok(r.repairInviteId && r.expectSeal);
    assert.equal(f.store.repairOf(r.repairInviteId!, key.keyId(), "a@example.test", "https://a.example.ts.net:8443")?.match, "same");
    assert.equal(f.store.repairOf(r.repairInviteId!, KeySigner.generate().keyId(), "a@example.test", "https://a.example.ts.net:8443"), null, "another key: refused");
    assert.equal(f.store.repairOf(r.repairInviteId!, key.keyId(), "a@example.test", "https://x.example.ts.net:8443"), null, "another address: refused");
    // An automatic repair keeps the open exchange (the other Mac's card answers that invite).
    const again = await f.store.commitRepair(await f.store.planRepair(peer.peerId));
    assert.equal(again.repairInviteId, r.repairInviteId);
    await f.store.persist();
    const reload = new FileTrustStore(f.dir, f.now);
    reload.expectSealer = f.store.expectSealer;
    await reload.load();
    assert.equal(reload.repairOf(r.repairInviteId!, key.keyId(), "a@example.test", "https://a.example.ts.net:8443")?.match, "same", "kept across a restart");
    // Another installation key: the seal does not verify, the exchange is dropped at read.
    const other = new FileTrustStore(f.dir, f.now);
    const signer2 = KeySigner.generate();
    other.expectSealer = { seal: (e) => sealExpect(signer2, e, f.now()), check: (e, s) => expectSealValid(signer2, e, s) };
    await other.load();
    const p = other.byId(peer.peerId)!;
    assert.deepEqual([p.repairInviteId ?? null, p.expectKeyId ?? null, p.state], [null, null, "active"]);
    // Completion clears the exchange and `gone`, nothing else.
    const done = (await reload.finishRepair(peer.peerId))!;
    assert.deepEqual([done.repairInviteId ?? null, done.gone ?? null, done.keyId, done.state], [null, null, key.keyId(), "active"]);
  } finally { f.cleanup(); }
});

test("repair exchange: a retry of the same invite keeps 'the other person sees a card'; past 24 h after it reached the other Mac it is no longer answered and the next repair starts afresh; rejoin takes their invite and clears gone", async () => {
  const f = await fresh();
  try {
    const { key, peer } = activePair(f);
    const addr = "https://a.example.ts.net:8443";
    const r = await f.store.commitRepair(await f.store.planRepair(peer.peerId));
    f.store.noteRepairSent(peer.peerId, f.now());
    const sentAt = f.now();
    f.advance(60_000);
    f.store.noteRepairSent(peer.peerId, f.now());
    assert.equal(f.store.byId(peer.peerId)!.repairSentAt, sentAt, "the first delivery counts");
    const again = await f.store.commitRepair(await f.store.planRepair(peer.peerId));
    assert.deepEqual([again.repairInviteId, again.repairSentAt], [r.repairInviteId, sentAt], "same exchange, still waiting for them");
    f.advance(OUTBOX_TTL_MS);
    assert.equal(f.store.repairOf(r.repairInviteId!, key.keyId(), "a@example.test", addr), null, "too late: not answered");
    const p = f.store.byId(peer.peerId)!;
    assert.deepEqual([p.repairInviteId ?? null, p.repairSentAt ?? null, p.expectKeyId ?? null, p.state], [null, null, null, "active"]);
    const next = await f.store.commitRepair(await f.store.planRepair(peer.peerId));
    assert.ok(next.repairInviteId && next.repairInviteId !== r.repairInviteId && next.repairSentAt === undefined);
    // Rejoin: only a pair marked gone; it keeps key and state, takes their invite id and owes the answer.
    assert.equal(await f.store.rejoin(peer.peerId, "I".repeat(22), f.now() + 1), null, "not gone: nothing");
    f.store.markGone(peer.peerId);
    const j = (await f.store.rejoin(peer.peerId, "I".repeat(22), f.now() + 1))!;
    assert.deepEqual([j.state, j.keyId, j.gone ?? null, j.inviteId, j.owedAcceptUntil, j.repairInviteId ?? null], ["active", key.keyId(), null, "I".repeat(22), f.now() + 1, null]);
  } finally { f.cleanup(); }
});
