/** Multiplayer: the address of a pair is proven only by the seal of the pair. A process that can write `peers.json`
 *  changes the address of another Mac of ours (keeps its key, login, role and both seals): after a restart the pair
 *  waits for the code comparison, nothing goes to the new address (a prompt, a pairing message, a status read), a
 *  resume is refused, and no seal of this installation key ever covers that address. A pair with the role `own` from a
 *  version before pair seals waits the same way (its address was never sealed) and says why. Local test addresses are
 *  read from the file only in a test service. Cores are built like the real service (`supervisor-only`, the key as the
 *  app's frame); every connection goes through `connect`, so the test counts what would leave this Mac. */
import test from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { createServer as createHttp } from "node:http";
import { createServer as createTcp, type AddressInfo, type Server } from "node:net";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { MultiplayerCore } from "./core";
import { ownGrantValid, pairSealCheck, sealOwnGrant, sealPair } from "./own-seal";
import { KeySigner, signerFromJwk } from "./signer";
import { mintHumanApproval, TrustError } from "./trust-store";
import type { PeerRecord } from "./types";

type Jwk = { kty: string; crv: string; x: string; y: string; d: string };
const SELF = "nora@example.test";
const PEER_ID = "peer_0123456789abcdef";
const REAL = "https://studio.example.ts.net:8443";
const FORGED = "https://elsewhere.example.ts.net:8443";
const APP: PeerInfo = { pid: 4242, kind: "human", supervisor: true };
const HUMAN: PeerInfo = { pid: 4243, kind: "human" };
const T0 = 1_800_000_000_000;

function appJwk(): Jwk {
  const j = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }) as Jwk;
  return { kty: j.kty, crv: j.crv, x: j.x, y: j.y, d: j.d };
}

function listen(s: Server): Promise<number> {
  return new Promise((r, j) => { s.once("error", j); s.listen(0, "127.0.0.1", () => r((s.address() as AddressInfo).port)); });
}

/** Where connections go: the genuine Mac (an http stand-in answering 500) and a listener counting every byte. */
interface Net { real: number; forged: number; forgedBytes: () => number; connects: string[]; close(): Promise<void> }
async function nets(): Promise<Net> {
  const http = createHttp((req, res) => { req.resume(); req.on("end", () => { res.statusCode = 500; res.end(); }); });
  let bytes = 0;
  const tcp: Server = createTcp((s) => { s.on("data", (c) => { bytes += c.length; }); s.on("error", () => undefined); });
  const real = await listen(http), forged = await listen(tcp);
  return { real, forged, forgedBytes: () => bytes, connects: [],
    close: async () => { await new Promise<void>((r) => http.close(() => r())); await new Promise<void>((r) => tcp.close(() => r())); } };
}

async function startCore(dir: string, jwk: Jwk, n: Net, opts: { sandbox?: boolean; trueAddress?: string } = {}): Promise<MultiplayerCore> {
  const trueAddress = opts.trueAddress ?? REAL;
  const core = new MultiplayerCore({ dir, peerPort: null, sandbox: opts.sandbox === true, keyPolicy: "supervisor-only", version: "0", tickMs: 0, now: () => T0,
    connect: (a) => { n.connects.push(a); return { protocol: "http:", host: "127.0.0.1", port: a === trueAddress ? n.real : n.forged }; } });
  assert.equal(await core.acceptKey({ t: "multiplayer.key", v: 1, jwk }), "ok");
  await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: "https://mini.example.ts.net:8443", displayName: "MINI", selfLogin: SELF });
  return core;
}

function ownRecord(pair: KeySigner, address: string, extra: Partial<PeerRecord> = {}): PeerRecord {
  return { peerId: PEER_ID, login: SELF, displayName: "Studio", address, key: pair.publicJwk(), keyId: pair.keyId(), state: "active",
    alwaysOpenQuestions: false, inviteId: null, createdAt: 1, updatedAt: 1, createdVia: "human", role: "own", ...extra };
}

const writePeers = (dir: string, peers: unknown[]) => writeFileSync(join(dir, "peers.json"), JSON.stringify({ v: 1, peers }), { mode: 0o600 });
const diskPeer = (dir: string) => (JSON.parse(readFileSync(join(dir, "peers.json"), "utf8")) as { peers: PeerRecord[] }).peers[0];

/** Every way something could leave for the pair: an own-prompt queued and woken, a prompt working there (its status
 *  read and its live view), a cancel waiting for its outcome there, the queue and the owed messages ticked a few times. */
async function tryToReach(core: MultiplayerCore): Promise<void> {
  const mint = () => mintHumanApproval(HUMAN, "own-send", PEER_ID, T0, { sealed: true });
  assert.ok(mint(), "own-send is a human gesture (any human caller)");
  const own = () => core.createOutbound({ peerId: PEER_ID, kind: "own-prompt", quote: "PROMPT-TEXT", attachment: null, returnTo: null, ownSid: "sess_abcdefgh" }, mint());
  try {
    const t = await own();
    core.runner.poke(t.id);
    const working = await own();
    core.store.updateOutbound(working.id, { state: "working", remoteTaskId: "rt_working", nextAttemptAt: T0, statusAt: { ...working.statusAt, delivered: T0 } });
    const canceled = await own();
    core.store.updateOutbound(canceled.id, { state: "canceled", stop: "interrupt-requested", remoteTaskId: "rt_canceled", nextAttemptAt: T0,
      statusAt: { ...canceled.statusAt, canceled: T0 } });
    core.watcher?.sync();
  } catch { /* refused: nothing queued */ }
  for (let i = 0; i < 3; i++) await core.tick();
  await new Promise((r) => setTimeout(r, 50));
}

test("an own pair whose address was changed in peers.json waits for the code comparison; nothing goes to the new address, also after a resume", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-own-addr-")), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate(), self = signerFromJwk(k)!;
  const n = await nets();
  try {
    await (await startCore(dir, k, n)).close();
    // State the service wrote after a human paired and gave the role (both seals valid for the genuine address).
    for (const state of ["active", "paused"] as const) {
      const rec = ownRecord(pair, REAL, { state, inviteId: "abcdefghijklmnopqrstuv", owedAcceptUntil: T0 + 60_000 });
      writePeers(dir, [{ ...rec, ownGrant: await sealOwnGrant(self, rec, 1), pairSeal: await sealPair(self, rec, 1) }]);

      // Control: the genuine record is trusted and a prompt reaches the genuine address.
      let core = await startCore(dir, k, n);
      assert.notEqual(core.trust.byId(PEER_ID)!.untrusted, true, `${state}: control, genuine record`);
      if (state === "paused") await core.resume(mintHumanApproval(APP, "resume", PEER_ID, T0, { sealed: true })!, PEER_ID);
      await tryToReach(core);
      assert.ok(n.connects.includes(REAL), `${state}: control, something went to the genuine address`);
      await core.close();
      writePeers(dir, [{ ...rec, ownGrant: await sealOwnGrant(self, rec, 1), pairSeal: await sealPair(self, rec, 1) }]);

      // Another process of this account edits ONLY the address.
      const raw = JSON.parse(readFileSync(join(dir, "peers.json"), "utf8"));
      raw.peers[0].address = FORGED;
      writeFileSync(join(dir, "peers.json"), JSON.stringify(raw), { mode: 0o600 });
      n.connects.length = 0;

      core = await startCore(dir, k, n);
      const p = core.trust.byId(PEER_ID)!;
      assert.deepEqual([p.address, p.untrusted, p.untrustedBy, p.role], [FORGED, true, "check", "person"], `${state}: read as untrusted`);
      const view = core.peerView(p) as { state: string; untrustedBy: string | null; role: string };
      assert.deepEqual([view.state, view.untrustedBy, view.role], ["unconfirmed", "check", "person"], `${state}: the app shows why`);
      assert.equal(pairSealCheck(self, p), "none", `${state}: no seal of this key over the new address`);
      // A key offer (the repair after a key-changed answer) is the pairing message most likely to be forced: it is
      // refused for an untrusted pair too, whoever calls it.
      await (core as unknown as { offerKey(p: PeerRecord): Promise<void> }).offerKey(core.trust.byId(PEER_ID)!);
      assert.deepEqual(n.connects.filter((a) => a === FORGED), [], `${state}: no key offer to the new address`);

      await tryToReach(core);
      // A resume is refused: an untrusted pair goes back only through the code comparison.
      const resume = mintHumanApproval(APP, "resume", PEER_ID, T0, { sealed: true })!;
      await assert.rejects(core.resume(resume, PEER_ID), (e: unknown) => e instanceof TrustError && e.code === "bad-state", `${state}: resume refused`);
      await tryToReach(core);
      await core.close();
      assert.equal(pairSealCheck(self, diskPeer(dir)), "none", `${state}: the file holds no seal over the new address`);

      // A restart reads it the same way.
      core = await startCore(dir, k, n);
      assert.equal(core.trust.byId(PEER_ID)!.untrusted, true, `${state}: untrusted after a restart`);
      await tryToReach(core);
      await core.close();

      assert.deepEqual(n.connects.filter((a) => a === FORGED), [], `${state}: nothing connected to the new address`);
      assert.equal(n.forgedBytes(), 0, `${state}: zero bytes reached the new address`);
    }
  } finally {
    await n.close();
    rmSync(root, { recursive: true, force: true });
  }
});

test("an own pair from a version before pair seals waits for the code comparison, says why, and comes back sealed (its role given again)", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-own-addr-")), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate(), self = signerFromJwk(k)!;
  const n = await nets();
  try {
    await (await startCore(dir, k, n)).close();
    const rec = ownRecord(pair, REAL);
    // A valid role seal, no pair seal at all.
    writePeers(dir, [{ ...rec, ownGrant: await sealOwnGrant(self, rec, 1) }]);
    let core = await startCore(dir, k, n);
    let p = core.trust.byId(PEER_ID)!;
    assert.deepEqual([p.untrusted, p.untrustedBy, p.role, p.state], [true, "update", "person", "active"]);
    assert.equal((core.peerView(p) as { untrustedBy: string | null }).untrustedBy, "update");
    await tryToReach(core);
    assert.deepEqual(n.connects, [], "nothing goes out before the comparison");
    // The reason survives a restart once the record was written.
    await core.trust.persist();
    await core.close();
    core = await startCore(dir, k, n);
    assert.equal(core.trust.byId(PEER_ID)!.untrustedBy, "update");

    // Only the app process may confirm; the human compares the code and confirms.
    assert.equal(mintHumanApproval(HUMAN, "confirm-pair", PEER_ID, T0, { sealed: true }), null);
    await core.confirmPair(mintHumanApproval(APP, "confirm-pair", PEER_ID, T0, { sealed: true })!, PEER_ID, pair.keyId());
    p = core.trust.byId(PEER_ID)!;
    assert.deepEqual([p.untrusted ?? false, p.untrustedBy ?? null, p.state, p.role, pairSealCheck(self, p)], [false, null, "active", "person", "state"]);
    assert.equal(ownGrantValid(self, p), false, "the role is given again by a human");
    await tryToReach(core);
    assert.ok(n.connects.some((a) => a === REAL), "after the comparison the genuine address is reached");
    await core.close();
    core = await startCore(dir, k, n);
    assert.equal(core.trust.byId(PEER_ID)!.untrusted ?? false, false, "trusted after a restart");
    await core.close();
  } finally {
    await n.close();
    rmSync(root, { recursive: true, force: true });
  }
});

test("a pair without a pair seal reads as from an older version whatever its role; a pair seal that does not match reads as changed outside", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-own-addr-")), dir = join(root, "multiplayer");
  const k = appJwk(), self = signerFromJwk(k)!;
  const n = await nets();
  try {
    await (await startCore(dir, k, n)).close();
    const person = ownRecord(KeySigner.generate(), REAL, { role: "person" });
    const ownNoSeals = ownRecord(KeySigner.generate(), "https://third.example.ts.net:8443", { peerId: "peer_1123456789abcdef" });
    const sealed = ownRecord(KeySigner.generate(), "https://fourth.example.ts.net:8443", { peerId: "peer_2123456789abcdef", role: "person" });
    const changed = { ...sealed, pairSeal: await sealPair(self, sealed, 1), address: FORGED };
    writePeers(dir, [person, { ...ownNoSeals, ownGrant: await sealOwnGrant(self, ownNoSeals, 1) }, changed]);
    const core = await startCore(dir, k, n);
    const why = (id: string) => { const p = core.trust.byId(id)!; return [p.untrusted, p.untrustedBy, p.role]; };
    assert.deepEqual(why(person.peerId), [true, "update", "person"], "a person from an earlier version: update");
    assert.deepEqual(why(ownNoSeals.peerId), [true, "update", "person"], "an own Mac from an earlier version: update");
    assert.deepEqual(why(changed.peerId), [true, "check", "person"], "a seal that does not match: check");
    await core.close();
  } finally {
    await n.close();
    rmSync(root, { recursive: true, force: true });
  }
});

test("a local test address in peers.json is read only by a test service; a changed one is untrusted there too", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-own-addr-"));
  const k = appJwk(), pair = KeySigner.generate(), self = signerFromJwk(k)!;
  const n = await nets();
  try {
    // The real service: a pair at a local address cannot come from a pairing, so it is not read at all.
    const dir = join(root, "real", "multiplayer");
    await (await startCore(dir, k, n)).close();
    const loop = ownRecord(pair, "http://127.0.0.1:47971");
    writePeers(dir, [{ ...loop, ownGrant: await sealOwnGrant(self, loop, 1), pairSeal: await sealPair(self, loop, 1) }]);
    let core = await startCore(dir, k, n);
    assert.equal(core.trust.byId(PEER_ID), null, "not read outside a sandbox");
    await tryToReach(core);
    await core.close();
    assert.deepEqual(n.connects, []);

    // A test service reads it; a genuine local record is trusted, the same record moved to another port is not.
    const sdir = join(root, "sandbox", "multiplayer");
    const genuine = "http://127.0.0.1:47961";
    await (await startCore(sdir, k, n, { sandbox: true, trueAddress: genuine })).close();
    const rec = ownRecord(pair, genuine);
    writePeers(sdir, [{ ...rec, ownGrant: await sealOwnGrant(self, rec, 1), pairSeal: await sealPair(self, rec, 1) }]);
    core = await startCore(sdir, k, n, { sandbox: true, trueAddress: genuine });
    assert.notEqual(core.trust.byId(PEER_ID)!.untrusted, true, "control: the genuine local record");
    await core.close();
    const raw = JSON.parse(readFileSync(join(sdir, "peers.json"), "utf8"));
    raw.peers[0].address = "http://127.0.0.1:47962";
    writeFileSync(join(sdir, "peers.json"), JSON.stringify(raw), { mode: 0o600 });
    n.connects.length = 0;
    core = await startCore(sdir, k, n, { sandbox: true, trueAddress: genuine });
    assert.equal(core.trust.byId(PEER_ID)!.untrusted, true);
    await tryToReach(core);
    await core.close();
    assert.deepEqual(n.connects, []);
    assert.equal(n.forgedBytes(), 0);
  } finally {
    await n.close();
    rmSync(root, { recursive: true, force: true });
  }
});
