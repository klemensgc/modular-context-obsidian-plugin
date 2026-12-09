/** Multiplayer: trust changes need a one-time human approval; without it the service can only lower trust. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { ensurePrivateDir, PersistError } from "./fsx";
import { jwkThumbprint } from "./signature";
import { pairSealCheck, sealPair } from "./own-seal";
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
  const join_ = (addr: string, expect: string | null, viaLink = true) => {
    const ch = f.store.planInvite(mintHumanApproval(HUMAN, "invite", addr, f.now())!, { address: addr, displayName: "A" });
    if (viaLink) ch.next.viaLink = true;
    const p = f.store.apply(ch);
    if (expect) f.store.expectKey(p.peerId, expect);
    return p;
  };
  try {
    const kA = KeySigner.generate(), kX = KeySigner.generate();
    const ok = join_("https://a.example.ts.net:8443", kA.keyId());
    const r1 = f.store.completeOutgoing(ok.peerId, "a@example.test", kA.publicJwk(), ok.inviteId!);
    assert.equal(r1.state, "active");
    assert.equal(r1.linkKeyMismatch, undefined);
    const bad = join_("https://x.example.ts.net:8443", kA.keyId());
    const r2 = f.store.completeOutgoing(bad.peerId, "x@example.test", kX.publicJwk(), bad.inviteId!);
    assert.equal(r2.state, "unconfirmed", "another key than the link named waits for the code");
    assert.equal(r2.linkKeyMismatch, true);
    // The comparison of the code clears the mark.
    const c = f.store.apply(f.store.planConfirmPair(mintHumanApproval(HUMAN, "confirm-pair", bad.peerId, f.now())!, bad.peerId, kX.keyId()));
    assert.equal(c.state, "active");
    assert.equal(c.linkKeyMismatch, undefined);
    // An expectation without the link mark (an ordinary invite) changes nothing.
    const kY = KeySigner.generate();
    const plain = join_("https://y.example.ts.net:8443", kY.keyId(), false);
    assert.equal(f.store.completeOutgoing(plain.peerId, "y@example.test", kY.publicJwk(), plain.inviteId!).state, "unconfirmed");
    // The expectation lives in memory only: after a restart the pair waits for the code comparison.
    const kZ = KeySigner.generate();
    const z = join_("https://z.example.ts.net:8443", kZ.keyId());
    await f.store.persist();
    assert.ok(!readFileSync(join(f.dir, "peers.json"), "utf8").includes("expect"), "no expected key on disk");
    const again = new FileTrustStore(f.dir, f.now);
    await again.load();
    const rz = again.completeOutgoing(z.peerId, "z@example.test", kZ.publicJwk(), z.inviteId!);
    assert.equal(rz.state, "unconfirmed");
    assert.equal(rz.viaLink, true);
  } finally { f.cleanup(); }
});
