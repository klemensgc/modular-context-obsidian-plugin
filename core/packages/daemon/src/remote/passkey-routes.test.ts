/** WP-REMOTE fala 3 (plan §6, §8.1, §8.2): trasy passkey i oczekujących urządzeń przez prawdziwą furtkę w procesie
 *  (port z puli systemu, origin http://localhost:<port>). Autentykator programowy, klucze urządzeń z WebCrypto. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { RemoteAuthority } from "./authority";
import { RemoteGate, PASSKEY_FAIL_MAX } from "./gate";
import { pendingProofString } from "./pending";
import { pendingWords } from "./words";
import { SoftAuthenticator } from "./testing/authenticator";
import { deviceRecord, envelope, enrollProof, freePort, makeDeviceKeys, makeState, MAC_ID, TEST_PASSWORD, type DeviceKeys } from "./testing/fixtures";
import type { RemotePasskey, RemoteState } from "./state-schema";

interface Res { status: number; json: any }

function call(port: number, method: string, path: string, headers: Record<string, string>, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}

async function rig(t: { after(fn: () => unknown): void }, passkeys: RemotePasskey[] = []) {
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const clock = { now: 1_795_000_000_000 };
  const a = new RemoteAuthority({ now: () => clock.now });
  const gate = new RemoteGate({ authority: a, port, now: () => clock.now, failDelayMs: 0 });
  t.after(() => gate.close());
  a.hello(Buffer.alloc(32, 9));
  const mac = await makeDeviceKeys();
  const state: RemoteState = makeState({ origin, macEcdh: mac.ecdhPub });
  state.account.passkeys = passkeys;
  const set = async (s: RemoteState) => { a.setState(s); await gate.settled(); };
  await set(state);
  let seq = 0;
  const r = {
    port, origin, a, gate, clock, mac, state, set,
    get: (path: string) => call(port, "GET", path, {}),
    post: (path: string, body: unknown) => call(port, "POST", path, { Origin: origin, "Content-Type": "application/json" }, JSON.stringify(body)),
    async env(keys: DeviceKeys, dev: string, sess: string, kind: string, body: unknown = {}) {
      return r.post("/r/api/call", await envelope(keys, { dev, sess, seq: ++seq, ts: clock.now, kind, body }));
    },
    async password(keys: DeviceKeys) {
      const h = await r.get("/r/api/hello");
      const res = await r.post("/r/api/login/password", { nonce: h.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, h.json.nonce),
        device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
      assert.equal(res.status, 200);
      return { dev: res.json.device.id as string, sess: res.json.session.token as string };
    },
    async passkeyLogin(auth: SoftAuthenticator, keys: DeviceKeys, deviceId: string | null, o: Parameters<SoftAuthenticator["assert"]>[2] = {}) {
      const h = await r.get("/r/api/hello");
      const b = await r.post("/r/api/login/passkey/begin", { nonce: h.json.nonce });
      if (b.status !== 200) return b;
      return r.post("/r/api/login/passkey/finish", { nonce: h.json.nonce, credential: auth.assert(b.json.challenge, origin, o),
        proof: await enrollProof(keys, h.json.nonce), device: { id: deviceId, name: "Second Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
    },
  };
  return r;
}

const pk = (auth: SoftAuthenticator, over: Partial<RemotePasskey> = {}): RemotePasskey =>
  ({ id: auth.id, pub: auth.cose().toString("base64url"), alg: -7, signCount: 0, name: "iPhone", createdAt: 1, createdBy: "dev_0123456789abcdef", ...over });

test("hello.methods.passkey = false bez passkeyów; begin → 403 no-passkey", async (t) => {
  const r = await rig(t);
  const h = await r.get("/r/api/hello");
  assert.equal(h.json.methods.passkey, false);
  const b = await r.post("/r/api/login/passkey/begin", { nonce: h.json.nonce });
  assert.deepEqual([b.status, b.json.error], [403, "no-passkey"]);
});

test("rejestracja z sesji → passkey.add; potem hello.methods.passkey i logowanie znanego urządzenia → 200 + passkey.count", async (t) => {
  const r = await rig(t);
  const phone = await makeDeviceKeys();
  const { dev, sess } = await r.password(phone);
  const begin = await r.env(phone, dev, sess, "passkey.register.begin");
  assert.equal(begin.status, 200);
  const o = begin.json.body;
  assert.equal(o.rp.id, "localhost");
  assert.equal(o.authenticatorSelection.residentKey, "required");
  assert.equal(o.authenticatorSelection.userVerification, "required");
  assert.equal(Buffer.from(o.user.id, "base64url").toString(), r.state.account.id);
  assert.deepEqual(o.pubKeyCredParams, [{ type: "public-key", alg: -7 }]);
  const auth = new SoftAuthenticator();
  // Zły origin w rejestracji → 400 bad-credential i wyzwanie zużyte.
  const bad = await r.env(phone, dev, sess, "passkey.register.finish", { credential: auth.register(o.challenge, r.origin, { origin: "http://localhost:1" }), name: "iPhone" });
  assert.deepEqual([bad.status, bad.json.error], [400, "bad-credential"]);
  const begin2 = await r.env(phone, dev, sess, "passkey.register.begin");
  const fin = await r.env(phone, dev, sess, "passkey.register.finish", { credential: auth.register(begin2.json.body.challenge, r.origin), name: "iPhone" });
  assert.equal(fin.status, 200, JSON.stringify(fin.json));
  assert.equal(fin.json.body.id, auth.id);
  const op = r.a.pendingOps.find((x) => x.op === "passkey.add");
  assert.ok(op && op.op === "passkey.add" && op.passkey.createdBy === dev && op.passkey.alg === -7);
  assert.equal((await r.get("/r/api/hello")).json.methods.passkey, true);
  const me = await r.env(phone, dev, sess, "device.me");
  assert.equal(me.json.body.passkeys, 1);

  // Znane urządzenie (id + ten sam klucz) → 200 z sesją, bez czekania na Maca.
  const login = await r.passkeyLogin(auth, phone, dev);
  assert.equal(login.status, 200, JSON.stringify(login.json));
  assert.equal(login.json.device.id, dev);
  assert.match(login.json.session.token, /^mo1\./);
  assert.ok(r.a.pendingOps.some((x) => x.op === "passkey.count" && x.id === auth.id));
  const me2 = await r.env(phone, dev, login.json.session.token, "device.me");
  assert.equal(me2.status, 200);
});

test("nowe urządzenie → 202 pending; kod ten sam w sync; odpytanie wymaga dowodu; zgoda przez remote.state → sesja", async (t) => {
  const auth = new SoftAuthenticator();
  const r = await rig(t, [pk(auth)]);
  const second = await makeDeviceKeys();
  const res = await r.passkeyLogin(auth, second, null);
  assert.equal(res.status, 202, JSON.stringify(res.json));
  const p = res.json.pending;
  assert.match(p.id, /^pend_[0-9a-f]{16}$/);
  assert.equal(p.expiresAt, r.clock.now + 120_000);
  assert.equal(p.words, pendingWords(p.id, second.signPub));
  // Sync: ten sam napis i urządzenie bez prywatnych danych.
  const sync = JSON.parse(r.a.syncPayload("n", r.gate.syncStatus(), r.gate.pendingList())!.payload);
  assert.equal(sync.pending.length, 1);
  assert.equal(sync.pending[0].words, p.words);
  assert.equal(sync.pending[0].via, "passkey");
  assert.deepEqual(sync.pending[0].device.signPub, second.signPub);
  const devId = sync.pending[0].device.id;
  // Bez dowodu / z cudzym dowodem.
  assert.equal((await r.post("/r/api/login/pending", { pendingId: p.id })).status, 400);
  const other = await makeDeviceKeys();
  const forged = await r.post("/r/api/login/pending", { pendingId: p.id, proof: await other.sign(pendingProofString(MAC_ID, p.id)) });
  assert.deepEqual([forged.status, forged.json.error], [400, "bad-proof"]);
  const proof = await second.sign(pendingProofString(MAC_ID, p.id));
  const w = await r.post("/r/api/login/pending", { pendingId: p.id, proof });
  assert.deepEqual([w.status, w.json.state], [200, "pending"]);
  // Zgoda: aplikacja dopisuje urządzenie (approvedVia mac) i wysyła stan.
  const s2 = structuredClone(r.state);
  s2.rev = 2;
  s2.devices.push(deviceRecord(devId, second, { approvedVia: "mac" }));
  await r.set(s2);
  const ok = await r.post("/r/api/login/pending", { pendingId: p.id, proof });
  assert.equal(ok.json.state, "approved");
  assert.equal(ok.json.device.id, devId);
  const me = await r.env(second, devId, ok.json.session.token, "device.me");
  assert.equal(me.status, 200);
  assert.equal(r.gate.pendingList().length, 0);
});

test("odmowa ramką remote.deny → denied; wygaśnięcie po 120 s → expired; nieznany pendingId → expired", async (t) => {
  const auth = new SoftAuthenticator();
  const r = await rig(t, [pk(auth)]);
  const k1 = await makeDeviceKeys(), k2 = await makeDeviceKeys();
  const p1 = (await r.passkeyLogin(auth, k1, null)).json.pending;
  const p2 = (await r.passkeyLogin(auth, k2, null)).json.pending;
  assert.ok(r.gate.denyPending(p1.id));
  const d = await r.post("/r/api/login/pending", { pendingId: p1.id, proof: await k1.sign(pendingProofString(MAC_ID, p1.id)) });
  assert.equal(d.json.state, "denied");
  assert.equal(d.json.session, undefined);
  r.clock.now += 120_001;
  const e = await r.post("/r/api/login/pending", { pendingId: p2.id, proof: await k2.sign(pendingProofString(MAC_ID, p2.id)) });
  assert.equal(e.json.state, "expired");
  const u = await r.post("/r/api/login/pending", { pendingId: "pend_0000000000000000", proof: "x" });
  assert.equal(u.json.state, "expired");
});

test("limit porażek passkeya: 10 w 15 min → 429 rate-limited; złe origin/podpis/licznik liczą się jako porażki", async (t) => {
  const auth = new SoftAuthenticator();
  const r = await rig(t, [pk(auth, { signCount: 5 })]);
  const phone = await makeDeviceKeys();
  const kinds = [{ badSignature: true }, { signCount: 5 }, { origin: "http://localhost:1" }, { flags: 0x01 }];
  for (let i = 0; i < PASSKEY_FAIL_MAX; i++) {
    const res = await r.passkeyLogin(auth, phone, null, { signCount: 6, ...kinds[i % kinds.length] });
    assert.deepEqual([res.status, res.json.error], [401, "bad-credentials"], `próba ${i}`);
  }
  const lim = await r.passkeyLogin(auth, phone, null, { signCount: 6 });
  assert.equal(lim.status, 429);
  assert.equal(lim.json.error, "rate-limited");
  assert.ok(lim.json.retryAfterMs > 0);
  r.clock.now += 15 * 60_000 + 1;
  const ok = await r.passkeyLogin(auth, phone, null, { signCount: 6 });
  assert.equal(ok.status, 202, "po oknie poprawny passkey znowu działa");
});

test("rejestracja poza sesją → 401 no-session; limit 8 passkeyów → 409 too-many; odwołane urządzenie → 403", async (t) => {
  const many = Array.from({ length: 8 }, () => pk(new SoftAuthenticator()));
  const r = await rig(t, many);
  const phone = await makeDeviceKeys();
  const { dev, sess } = await r.password(phone);
  const forged = await r.env(phone, dev, sess.slice(0, -2) + "AA", "passkey.register.begin");
  assert.deepEqual([forged.status, forged.json.error], [401, "no-session"]);
  const full = await r.env(phone, dev, sess, "passkey.register.begin");
  assert.deepEqual([full.status, full.json.error], [409, "too-many"]);
  // Odwołane urządzenie nie wraca passkeyem.
  const auth = new SoftAuthenticator();
  const s2 = structuredClone(r.state);
  s2.account.passkeys = [pk(auth)];
  s2.devices = [deviceRecord(dev, phone, { revokedAt: 5 })];
  await r.set(s2);
  const rev = await r.passkeyLogin(auth, phone, dev);
  assert.deepEqual([rev.status, rev.json.error], [403, "device-revoked"]);
});
