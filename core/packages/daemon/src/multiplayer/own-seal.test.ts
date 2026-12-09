/** Multiplayer: seals of the role `own` and of the switch `ownControl` (installation key from the app). A role or a
 *  switch written into the files by hand, sealed by another installation key, sealed for another key of the pair, or
 *  with one seal standing in for the other never counts; a new installation key makes old seals dead, also when the
 *  old files are put back. Cores are built like the real service (`supervisor-only`, key as the app's frame). */
import test from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { MultiplayerCore } from "./core";
import { sealPair, canonicalJson, controlPayload, grantPayload, ownControlSealValid, ownGrantValid, pairPayload, pairSealCheck, sealOwnControl, sealOwnGrant } from "./own-seal";
import { KeySigner, signerFromJwk } from "./signer";
import { mintHumanApproval } from "./trust-store";
import type { PeerRecord } from "./types";

type Jwk = { kty: string; crv: string; x: string; y: string; d: string };
const HUMAN: PeerInfo = { pid: 4242, kind: "human" };
const LOGIN = "a@example.test";
const PEER_ID = "peer_0123456789abcdef";

function appJwk(): Jwk {
  const j = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }) as Jwk;
  return { kty: j.kty, crv: j.crv, x: j.x, y: j.y, d: j.d };
}

async function startCore(dir: string, jwk: Jwk, t = 1_700_000_000_000): Promise<MultiplayerCore> {
  const core = new MultiplayerCore({ dir, peerPort: null, sandbox: false, keyPolicy: "supervisor-only", version: "0", tickMs: 0, now: () => t });
  assert.equal(await core.acceptKey({ t: "multiplayer.key", v: 1, jwk }), "ok");
  await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: "https://mini.example.ts.net:8443", displayName: "MINI", selfLogin: LOGIN });
  return core;
}

function peerRecord(pairKey: KeySigner, extra: Partial<PeerRecord> = {}): PeerRecord {
  return { peerId: PEER_ID, login: LOGIN, displayName: "A", address: "https://a.example.ts.net:8443", key: pairKey.publicJwk(), keyId: pairKey.keyId(),
    state: "active", alwaysOpenQuestions: false, inviteId: null, createdAt: 1, updatedAt: 1, createdVia: "human", role: "own", ...extra };
}

const writePeers = (dir: string, peers: unknown[]) => writeFileSync(join(dir, "peers.json"), JSON.stringify({ v: 1, peers }), { mode: 0o600 });
const writeConfig = (dir: string, cfg: Record<string, unknown>) =>
  writeFileSync(join(dir, "config.json"), JSON.stringify({ v: 1, acceptRequests: true, reviewAnswers: false, ...cfg }), { mode: 0o600 });

/** The entrance's decision for an own-prompt from the pair (every condition, as on each request). */
function allowed(core: MultiplayerCore): boolean {
  const p = core.trust.byId(PEER_ID);
  return !!p && (core.gate as unknown as { ownAllowed(p: PeerRecord, login: string): boolean }).ownAllowed(p, LOGIN);
}

function tmp(): string { return mkdtempSync(join(tmpdir(), "mp-seal-")); }

test("canonical payloads: sorted keys, a domain tag per seal, the pair key and both installation keys bound", () => {
  assert.equal(canonicalJson({ b: 1, a: { d: 2, c: [3, { f: 4, e: 5 }] } }), "{\"a\":{\"c\":[3,{\"e\":5,\"f\":4}],\"d\":2},\"b\":1}");
  const g = JSON.parse(grantPayload("SELF", { peerId: PEER_ID, keyId: "PK", login: LOGIN }, 7));
  assert.deepEqual(g, { d: "mp.own-grant.v1", selfKeyId: "SELF", peerId: PEER_ID, peerKeyId: "PK", login: LOGIN, grantedAt: 7 });
  assert.deepEqual(JSON.parse(controlPayload("SELF", 7)), { d: "mp.own-control.v1", selfKeyId: "SELF", value: true, sealedAt: 7 });
});

test("seal functions: valid for its own subject only; one seal never stands in for the other", async () => {
  const self = KeySigner.generate(), other = KeySigner.generate(), pair = KeySigner.generate();
  const p = peerRecord(pair);
  const grant = await sealOwnGrant(self, p, 7);
  const ctl = await sealOwnControl(self, 7);
  assert.equal(ownGrantValid(self, { ...p, ownGrant: grant }), true);
  assert.equal(ownControlSealValid(self, ctl), true);
  assert.equal(ownGrantValid(other, { ...p, ownGrant: grant }), false, "another installation key");
  assert.equal(ownGrantValid(self, { ...p, keyId: KeySigner.generate().keyId(), ownGrant: grant }), false, "another key of the pair");
  assert.equal(ownGrantValid(self, { ...p, login: "b@example.test", ownGrant: grant }), false, "another login");
  assert.equal(ownGrantValid(self, { ...p, peerId: "peer_fedcba9876543210", ownGrant: grant }), false, "another pair");
  assert.equal(ownControlSealValid(self, { v: 1, sealedAt: grant.grantedAt, sig: grant.sig }), false, "a role seal as the switch seal");
  assert.equal(ownGrantValid(self, { ...p, ownGrant: { v: 1, grantedAt: ctl.sealedAt, sig: ctl.sig } }), false, "a switch seal as the role seal");
  assert.equal(ownGrantValid(self, { ...p, ownGrant: { ...grant, grantedAt: 8 } }), false, "another time");
  assert.equal(ownGrantValid(self, { ...p, ownGrant: null }), false);
});

test("role and switch given by the core are sealed and survive a restart with the same app key", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate();
  try {
    let core = await startCore(dir, k);
    await core.close();
    // A pair trusted earlier by a human here carries the seal of this installation key.
    writePeers(dir, [{ ...peerRecord(pair), role: "person", pairSeal: await sealPair(signerFromJwk(k)!, peerRecord(pair), 1) }]);
    core = await startCore(dir, k);
    assert.equal(allowed(core), false);
    await core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", PEER_ID, Date.now())!, PEER_ID, pair.keyId());
    await core.setConfig({ ownControl: true });
    assert.equal(allowed(core), true);
    await core.close();
    core = await startCore(dir, k);
    assert.equal(allowed(core), true, "sealed state read back from the files");
    assert.equal((core.peerView(core.trust.byId(PEER_ID)!) as { role: string }).role, "own");
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("role or switch written by hand: no seal, a seal of another installation key, a seal for another pair key, swapped seals = off", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate();
  const self = signerFromJwk(k)!, stranger = KeySigner.generate();
  const goodCtl = await sealOwnControl(self, 5);
  const goodGrant = await sealOwnGrant(self, peerRecord(pair), 5);
  try {
    await (await startCore(dir, k)).close();
    const cases: [string, unknown, Record<string, unknown>][] = [
      ["role without a seal", peerRecord(pair), { ownControl: true, ownControlSeal: goodCtl }],
      ["role sealed by another installation key", { ...peerRecord(pair), ownGrant: await sealOwnGrant(stranger, peerRecord(pair), 5) }, { ownControl: true, ownControlSeal: goodCtl }],
      ["role sealed for another key of the pair", { ...peerRecord(pair), ownGrant: await sealOwnGrant(self, peerRecord(KeySigner.generate(), { peerId: PEER_ID }), 5) },
        { ownControl: true, ownControlSeal: goodCtl }],
      ["switch seal standing in for the role seal", { ...peerRecord(pair), ownGrant: { v: 1, grantedAt: goodCtl.sealedAt, sig: goodCtl.sig } }, { ownControl: true, ownControlSeal: goodCtl }],
      ["switch without a seal", { ...peerRecord(pair), ownGrant: goodGrant }, { ownControl: true }],
      ["switch sealed by another installation key", { ...peerRecord(pair), ownGrant: goodGrant }, { ownControl: true, ownControlSeal: await sealOwnControl(stranger, 5) }],
      ["role seal standing in for the switch seal", { ...peerRecord(pair), ownGrant: goodGrant }, { ownControl: true, ownControlSeal: { v: 1, sealedAt: goodGrant.grantedAt, sig: goodGrant.sig } }],
    ];
    for (const [label, peer, cfg] of cases) {
      writePeers(dir, [peer]);
      writeConfig(dir, cfg);
      const core = await startCore(dir, k);
      assert.equal(allowed(core), false, label);
      await core.close();
    }
    // The role seal proves the key and login, never the address: without a pair seal the pair waits for the code
    // comparison (untrusted, no role), never paused under a seal made now.
    writePeers(dir, [{ ...peerRecord(pair), ownGrant: goodGrant }]);
    writeConfig(dir, { ownControl: true, ownControlSeal: goodCtl });
    const waiting = await startCore(dir, k);
    const w = waiting.trust.byId(PEER_ID)!;
    assert.deepEqual([w.untrusted, w.role, w.pairSeal ?? null, allowed(waiting)], [true, "person", null, false], "role seal alone");
    await waiting.close();
    // Control: the genuine seals together pass.
    writePeers(dir, [{ ...peerRecord(pair), ownGrant: goodGrant, pairSeal: await sealPair(self, peerRecord(pair), 5) }]);
    writeConfig(dir, { ownControl: true, ownControlSeal: goodCtl });
    const core = await startCore(dir, k);
    assert.equal(allowed(core), true, "genuine seals");
    // The switch written straight into the running store (no seal) is off.
    core.store.setConfig({ ownControl: false });
    core.store.setConfig({ ownControl: true });
    assert.equal(core.ownControlOn, false);
    assert.equal((core.status() as { ownControl: boolean }).ownControl, false);
    assert.equal(allowed(core), false);
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("a new installation key makes old seals dead, also after the old files are put back", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k1 = appJwk(), k2 = appJwk(), pair = KeySigner.generate();
  try {
    await (await startCore(dir, k1)).close();
    // A pair trusted earlier by a human here carries the seal of this installation key.
    writePeers(dir, [{ ...peerRecord(pair), role: "person", pairSeal: await sealPair(signerFromJwk(k1)!, peerRecord(pair), 1) }]);
    let core = await startCore(dir, k1);
    await core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", PEER_ID, Date.now())!, PEER_ID, pair.keyId());
    await core.setConfig({ ownControl: true });
    assert.equal(allowed(core), true);
    await core.close();
    const peers = readFileSync(join(dir, "peers.json")), cfg = readFileSync(join(dir, "config.json"));
    core = await startCore(dir, k2);
    assert.equal(allowed(core), false, "new key");
    assert.equal(core.trust.byId(PEER_ID)!.role, "person");
    await core.close();
    writeFileSync(join(dir, "peers.json"), peers);
    writeFileSync(join(dir, "config.json"), cfg);
    core = await startCore(dir, k2);
    assert.equal(allowed(core), false, "old files put back");
    assert.equal(core.ownControlOn, false);
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("a key change of the pair drops the role and its seal", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate();
  try {
    await (await startCore(dir, k)).close();
    // A pair trusted earlier by a human here carries the seal of this installation key.
    writePeers(dir, [{ ...peerRecord(pair), role: "person", pairSeal: await sealPair(signerFromJwk(k)!, peerRecord(pair), 1) }]);
    const core = await startCore(dir, k);
    await core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", PEER_ID, Date.now())!, PEER_ID, pair.keyId());
    await core.setConfig({ ownControl: true });
    core.trust.markKeyChanged(PEER_ID, KeySigner.generate().publicJwk());
    const p = core.trust.byId(PEER_ID)!;
    assert.deepEqual([p.role, p.ownGrant ?? null], ["person", null]);
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

/** The pair as written in peers.json now. */
const filePeer = (dir: string) => (JSON.parse(readFileSync(join(dir, "peers.json"), "utf8")) as { peers: PeerRecord[] }).peers[0];
const APP: PeerInfo = { ...HUMAN, supervisor: true };

test("a paused pair edited to active (questions opened) in peers.json reads back paused, questions closed, after a restart", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate();
  try {
    await (await startCore(dir, k)).close();
    const rec = peerRecord(pair, { state: "paused", role: "person" });
    writePeers(dir, [{ ...rec, pairSeal: await sealPair(signerFromJwk(k)!, rec, 1) }]);
    let core = await startCore(dir, k);
    assert.equal(core.trust.byId(PEER_ID)!.state, "paused", "the human's pause, as written by the service");
    assert.notEqual(core.trust.byId(PEER_ID)!.untrusted, true);
    assert.equal(core.trust.byId(PEER_ID)!.pausedBy, undefined, "a human's pause carries no other reason");
    await core.close();
    // Another process of this account edits the file: paused → active, questions open straight for an answer.
    const raw = JSON.parse(readFileSync(join(dir, "peers.json"), "utf8"));
    raw.peers[0].state = "active";
    raw.peers[0].alwaysOpenQuestions = true;
    writeFileSync(join(dir, "peers.json"), JSON.stringify(raw), { mode: 0o600 });
    core = await startCore(dir, k);
    const p = core.trust.byId(PEER_ID)!;
    assert.deepEqual([p.state, p.alwaysOpenQuestions, p.untrusted ?? false, p.keyId], ["paused", false, false, pair.keyId()],
      "the edit undid nothing: the pair stays known and paused");
    assert.equal(p.pausedBy, "check", "the panel can tell this pause from a human's");
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("a pause, questions closed and a key change made in the service are sealed with the pair: a restart keeps them; a resume stays active", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate();
  const self = signerFromJwk(k)!;
  try {
    await (await startCore(dir, k)).close();
    const rec = peerRecord(pair, { role: "person", alwaysOpenQuestions: true });
    writePeers(dir, [{ ...rec, pairSeal: await sealPair(self, rec, 1) }]);
    let core = await startCore(dir, k);
    assert.deepEqual([core.trust.byId(PEER_ID)!.state, core.trust.byId(PEER_ID)!.alwaysOpenQuestions], ["active", true]);
    core.trust.setAlwaysOpen(mintHumanApproval(HUMAN, "always-open", PEER_ID, Date.now())!, PEER_ID, false);
    core.trust.setState(mintHumanApproval(HUMAN, "pause", PEER_ID, Date.now())!, PEER_ID, "paused");
    await core.close();
    assert.equal(pairSealCheck(self, filePeer(dir)), "state", "the file carries a seal over the pause");
    core = await startCore(dir, k);
    assert.deepEqual([core.trust.byId(PEER_ID)!.state, core.trust.byId(PEER_ID)!.alwaysOpenQuestions], ["paused", false]);
    await core.resume(mintHumanApproval(APP, "resume", PEER_ID, Date.now())!, PEER_ID);
    core.trust.markKeyChanged(PEER_ID, KeySigner.generate().publicJwk());
    await core.close();
    core = await startCore(dir, k);
    const p = core.trust.byId(PEER_ID)!;
    assert.deepEqual([p.state, p.keyChangedFrom, p.untrusted ?? false], ["key-changed", "active", false], "a resumed pair with a waiting key change");
    await core.trust.dropKeyCandidate(PEER_ID);
    await core.close();
    core = await startCore(dir, k);
    assert.equal(core.trust.byId(PEER_ID)!.state, "active");
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("pairs sealed before states were sealed keep their key and the role seal, come back paused once and are sealed again", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate(), other = KeySigner.generate();
  const self = signerFromJwk(k)!;
  const oldSeal = async (r: PeerRecord) =>
    ({ v: 1, sealedAt: 1, sig: Buffer.from(await self.sign(Buffer.from(pairPayload(self.keyId(), r, 1), "utf8"))).toString("base64url") });
  try {
    await (await startCore(dir, k)).close();
    const own = peerRecord(pair);
    const person = peerRecord(other, { peerId: "peer_00000000000000aa", login: "b@example.test", address: "https://b.example.ts.net:8443", role: "person" });
    writePeers(dir, [
      { ...own, pairSeal: await oldSeal(own), ownGrant: await sealOwnGrant(self, own, 1) },
      { ...person, pairSeal: await oldSeal(person) },
    ]);
    let core = await startCore(dir, k);
    const a = core.trust.byId(PEER_ID)!, b = core.trust.byId(person.peerId)!;
    assert.equal(core.trust.list().length, 2, "no pair lost");
    assert.deepEqual([a.state, a.untrusted ?? false, a.keyId, a.role], ["paused", false, pair.keyId(), "own"], "the own pair keeps its key and role");
    assert.deepEqual([b.state, b.untrusted ?? false, b.keyId], ["paused", false, other.keyId()]);
    assert.deepEqual([a.pausedBy, b.pausedBy], ["update", "update"], "paused by the update, not by a human");
    assert.equal((core.peerView(a) as { pausedBy: unknown }).pausedBy, "update", "the app gets the reason");
    await core.close();
    for (const p of (JSON.parse(readFileSync(join(dir, "peers.json"), "utf8")) as { peers: PeerRecord[] }).peers) {
      assert.equal(p.pairSeal?.v, 2);
      assert.equal(pairSealCheck(self, p), "state", "sealed again as paused");
      assert.equal(p.pausedBy, "update", "the reason survives a restart");
    }
    core = await startCore(dir, k);
    await core.resume(mintHumanApproval(APP, "resume", PEER_ID, Date.now())!, PEER_ID);
    assert.equal(core.trust.byId(PEER_ID)!.pausedBy, undefined, "a resume clears the reason");
    assert.equal((core.peerView(core.trust.byId(PEER_ID)!) as { pausedBy: unknown }).pausedBy, null);
    await core.close();
    core = await startCore(dir, k);
    assert.deepEqual([core.trust.byId(PEER_ID)!.state, core.trust.byId(person.peerId)!.state], ["active", "paused"], "one resume each");
    assert.deepEqual([core.trust.byId(PEER_ID)!.pausedBy, core.trust.byId(person.peerId)!.pausedBy], [undefined, "update"]);
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("the reason of a pause never raises trust: on an active pair it is dropped, a pair already paused under the old seal gets none", async () => {
  const root = tmp(), dir = join(root, "multiplayer");
  const k = appJwk(), pair = KeySigner.generate(), other = KeySigner.generate();
  const self = signerFromJwk(k)!;
  const oldSeal = async (r: PeerRecord) =>
    ({ v: 1, sealedAt: 1, sig: Buffer.from(await self.sign(Buffer.from(pairPayload(self.keyId(), r, 1), "utf8"))).toString("base64url") });
  try {
    await (await startCore(dir, k)).close();
    const active = peerRecord(pair, { role: "person" });
    const paused = peerRecord(other, { peerId: "peer_00000000000000aa", login: "b@example.test", address: "https://b.example.ts.net:8443",
      role: "person", state: "paused" });
    writePeers(dir, [
      { ...active, pausedBy: "update", pairSeal: await sealPair(self, active, 1) },
      { ...paused, pairSeal: await oldSeal(paused) },
    ]);
    const core = await startCore(dir, k);
    const a = core.trust.byId(PEER_ID)!, b = core.trust.byId(paused.peerId)!;
    assert.deepEqual([a.state, a.pausedBy], ["active", undefined], "a reason written on an active pair is not kept");
    assert.equal(pairSealCheck(self, a), "state", "the reason is not part of the seal");
    assert.deepEqual([b.state, b.pausedBy], ["paused", undefined], "the human's pause from before stays the human's");
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});
