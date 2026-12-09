/** Wylogowanie a żetony z tej samej sekundy: `iat` ma rozdzielczość sekundy, `validAfter` milisekundy.
 *  Żeton sprzed wylogowania pada także wtedy, gdy wydano go w tej samej sekundzie; nowy żeton po wylogowaniu działa.
 *  Zgoda na Macu (`validAfter` = chwila zgody) nie unieważnia żetonu z pierwszego odpytania strony w tej samej sekundzie,
 *  także wydanego po staremu, bez granicy. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { firstValidIat, issueSession, makeSessionToken, signoutValidAfter, verifySessionToken } from "./session-token";
import type { RemoteDevice, RemoteState } from "./state-schema";
import { makeRig, makeDeviceKeys, envelope } from "./testing/gate-rig";

const dev = (validAfter: number) => ({ id: "dev_0123456789abcdef", revokedAt: null, validAfter } as unknown as RemoteDevice);

test("a token issued earlier in the same second as sign-out does not survive it", () => {
  const key = randomBytes(32);
  const issuedAt = 1_795_000_000_200;
  const t = issueSession(key, dev(0).id, issuedAt);
  const signoutAt = 1_795_000_000_600;
  assert.equal(verifySessionToken(t.token, key, [dev(0)], signoutAt).ok, true, "valid before sign-out");
  assert.equal(verifySessionToken(t.token, key, [dev(signoutValidAfter(signoutAt))], signoutAt + 1000).ok, false);
});

test("a token issued exactly at the sign-out instant or on a second boundary does not survive it", () => {
  const key = randomBytes(32);
  for (const at of [1_795_000_000_000, 1_795_000_000_001, 1_795_000_000_999, 1_795_000_001_000]) {
    const t = issueSession(key, dev(0).id, at);
    assert.equal(verifySessionToken(t.token, key, [dev(signoutValidAfter(at))], at + 5000).ok, false, String(at));
  }
});

test("a token issued after sign-out, even in the same second, is valid", () => {
  const key = randomBytes(32);
  const signoutAt = 1_795_000_000_600;
  const va = signoutValidAfter(signoutAt);
  const t = issueSession(key, dev(0).id, signoutAt + 100, va);
  assert.equal(t.iat, firstValidIat(va));
  assert.equal(verifySessionToken(t.token, key, [dev(va)], signoutAt + 200).ok, true);
  const later = issueSession(key, dev(0).id, signoutAt + 10_000, va);
  assert.equal(verifySessionToken(later.token, key, [dev(va)], signoutAt + 10_000).ok, true);
});

test("approval on the Mac: the token of the first poll in the same second works, also one issued without the boundary", () => {
  const key = randomBytes(32);
  for (const approvedAt of [1_795_000_000_000, 1_795_000_000_001, 1_795_000_000_600, 1_795_000_000_999]) {
    for (const pollAt of [approvedAt, approvedAt + 1, Math.ceil(approvedAt / 1000) * 1000]) {
      const now = issueSession(key, dev(0).id, pollAt, approvedAt);
      assert.equal(verifySessionToken(now.token, key, [dev(approvedAt)], pollAt + 1).ok, true, `${approvedAt}/${pollAt}`);
      // Żeton wydany po staremu (iat = sekunda wydania w górę, bez granicy) dalej działa po aktualizacji.
      const iat = Math.ceil(pollAt / 1000);
      const old = makeSessionToken(key, dev(0).id, iat, iat + 3600);
      assert.equal(verifySessionToken(old, key, [dev(approvedAt)], pollAt + 1).ok, true, `old ${approvedAt}/${pollAt}`);
    }
  }
  // Żeton sprzed zgody (wcześniejsza sekunda) nie przechodzi.
  const before = makeSessionToken(key, dev(0).id, 1_794_999_999, 1_795_003_600);
  assert.equal(verifySessionToken(before, key, [dev(1_795_000_000_600)], 1_795_000_001_000).ok, false);
});

test("validAfter 0 places no limit", () => {
  const key = randomBytes(32);
  const t = issueSession(key, dev(0).id, 1_000);
  assert.equal(verifySessionToken(t.token, key, [dev(0)], 1_500).ok, true);
});

test("gate: approval on the Mac does not kill the token of the first poll; sign-out in the same second does", async (t) => {
  const clock = { now: 1_795_000_000_200 };
  const r = await makeRig(t, clock);
  const keys = await makeDeviceKeys();
  const l = await r.login(keys);
  assert.equal(l.status, 200);
  const devId = l.json.device.id as string;
  // Mac zatwierdza urządzenie w .600 tej sekundy (zapis `validAfter` = chwila zgody, jak RemoteVault).
  clock.now = 1_795_000_000_600;
  const st = structuredClone(r.authority.state!) as RemoteState;
  st.devices.find((d) => d.id === devId)!.validAfter = clock.now;
  st.ack = Math.max(st.ack, ...r.authority.pendingOps.map((o) => o.n));
  r.authority.setState(st);
  await r.gate.settled();
  const key = Buffer.from(st.sessionKey!, "base64url");
  // Strona odpytuje w tej samej sekundzie: żeton furtki i żeton wydany po staremu (beta sprzed tej reguły).
  clock.now += 100;
  const fresh = issueSession(key, devId, clock.now, clock.now - 100).token;
  const iat = Math.ceil(clock.now / 1000);
  const old = makeSessionToken(key, devId, iat, iat + 3600);
  let seq = 0;
  for (const [name, sess] of [["fresh", fresh], ["old", old]] as const) {
    const me = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess, seq: ++seq, ts: clock.now, kind: "device.me" }));
    assert.equal(me.status, 200, `${name}: ${JSON.stringify(me.json)}`);
  }
  // Wylogowanie w tej samej sekundzie: oba żetony padają.
  const out = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess: fresh, seq: ++seq, ts: clock.now, kind: "session.signout" }));
  assert.equal(out.status, 200, "signout ok");
  for (const sess of [fresh, old]) {
    const me = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess, seq: ++seq, ts: clock.now, kind: "device.me" }));
    assert.deepEqual([me.status, me.json?.error], [401, "no-session"]);
  }
});

test("gate: the old token is dead after session.signout in the same second, a new login works", async (t) => {
  const clock = { now: 1_795_000_000_200 };
  const r = await makeRig(t, clock);
  const keys = await makeDeviceKeys();
  const l = await r.login(keys);
  assert.equal(l.status, 200);
  const devId = l.json.device.id as string, sess = l.json.session.token as string;
  let seq = 0;
  clock.now += 400;
  const out = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess, seq: ++seq, ts: clock.now, kind: "session.signout" }));
  assert.equal(out.status, 200, "signout ok");
  clock.now += 5000;
  const me = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess, seq: ++seq, ts: clock.now, kind: "device.me" }));
  assert.deepEqual([me.status, me.json?.error], [401, "no-session"]);
  // Ponowne logowanie tego samego urządzenia w sekundzie wylogowania daje działający żeton.
  clock.now -= 5000 - 100;
  const again = await r.login(keys, devId);
  assert.equal(again.status, 200);
  assert.equal(again.json.device.id, devId, "same device");
  const sess2 = again.json.session.token as string;
  clock.now += 50;
  const me2 = await r.post("/r/api/call", await envelope(keys, { dev: devId, sess: sess2, seq: ++seq, ts: clock.now, kind: "device.me" }));
  assert.equal(me2.status, 200, JSON.stringify(me2.json));
});
