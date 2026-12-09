/** WP-REMOTE §4, §6, §7: furtka w procesie (port z puli systemu, origin http://localhost:<port>). Cykl życia,
 *  filtr żądań, logowanie hasłem, koperta. Klient „zdalny” symulowany lokalnie nagłówkami Host/Origin. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { createServer } from "node:net";
import { RemoteAuthority } from "./authority";
import { RemoteGate } from "./gate";
import { makeSessionToken } from "./session-token";
import { deviceRecord, envelope, enrollProof, freePort, makeDeviceKeys, makeState, MAC_ID, TEST_PASSWORD, type DeviceKeys } from "./testing/fixtures";
import { MAX_DEVICES_KEPT, sanitizeRemoteState, type RemoteState } from "./state-schema";

interface Res { status: number; headers: Record<string, string | string[] | undefined>; text: string; json: any }

function call(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        const text = Buffer.concat(parts).toString("utf8");
        let json: any = null;
        try { json = JSON.parse(text); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, headers: res.headers, text, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}

const refused = (port: number) => call(port, "GET", "/r/").then(() => false, (e) => e.code === "ECONNREFUSED");

interface Rig {
  port: number;
  origin: string;
  a: RemoteAuthority;
  gate: RemoteGate;
  clock: { now: number };
  mac: DeviceKeys;
  state: RemoteState;
  set(s: RemoteState | null, bad?: boolean): Promise<void>;
  get(path: string, headers?: Record<string, string>): Promise<Res>;
  post(path: string, body: unknown, headers?: Record<string, string>): Promise<Res>;
}

async function rig(t: { after(fn: () => unknown): void }, o: { state?: Partial<Parameters<typeof makeState>[0]>; failDelayMs?: number; retryMs?: number; noState?: boolean } = {}): Promise<Rig> {
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const clock = { now: 1_795_000_000_000 };
  const a = new RemoteAuthority({ now: () => clock.now });
  const gate = new RemoteGate({ authority: a, port, now: () => clock.now, failDelayMs: o.failDelayMs ?? 0, retryMs: o.retryMs });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  a.hello(Buffer.alloc(32, 5));
  const state = makeState({ origin, macEcdh: mac.ecdhPub, ...o.state });
  const r: Rig = {
    port, origin, a, gate, clock, mac, state,
    set: async (s, bad) => { a.setState(s, bad); await gate.settled(); },
    get: (path, headers) => call(port, "GET", path, headers),
    post: (path, body, headers) => call(port, "POST", path, { Origin: origin, "Content-Type": "application/json", ...headers },
      typeof body === "string" ? body : JSON.stringify(body)),
  };
  if (!o.noState) await r.set(state);
  return r;
}

async function login(r: Rig, keys: DeviceKeys, extra: Record<string, unknown> = {}, password = TEST_PASSWORD): Promise<Res> {
  const h = await r.get("/r/api/hello");
  assert.equal(h.status, 200);
  return r.post("/r/api/login/password", { nonce: h.json.nonce, password, proof: await enrollProof(keys, h.json.nonce),
    device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub }, ...extra });
}

// ── Cykl życia ──

test("brak nasłuchu bez stanu i bez nadzorcy; nasłuch po enabled:true na 127.0.0.1; zamknięcie ≤ 1 s po enabled:false", async (t) => {
  const port = await freePort();
  const a = new RemoteAuthority();
  const gate = new RemoteGate({ authority: a, port });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  assert.equal(gate.status, "no-supervisor");
  assert.ok(await refused(port), "bez nadzorcy port zamknięty");
  // Stan przed hello nie istnieje dla autorytetu (pomija go SupervisorLink); sam hello = off.
  a.hello(Buffer.alloc(32, 1));
  await gate.settled();
  assert.equal(gate.status, "off");
  assert.ok(await refused(port));
  a.setState(makeState({ origin: `http://localhost:${port}`, macEcdh: mac.ecdhPub }));
  await gate.settled();
  assert.equal(gate.status, "listening");
  const r = await call(port, "GET", "/r/");
  assert.equal(r.status, 200);
  assert.match(r.text, /<html[^>]*>[\s\S]*modularOS/); // treść strony = pakiet 2B; tu tylko „jest strona”
  // Adres nasłuchu: wyłącznie pętla zwrotna (pod innym adresem tego Maca gniazda nie ma).
  assert.equal((gate as any).server.address().address, "127.0.0.1");
  const t0 = Date.now();
  a.setState(makeState({ origin: `http://localhost:${port}`, enabled: false, macEcdh: mac.ecdhPub }));
  await gate.settled();
  assert.ok(Date.now() - t0 <= 1000, "zamknięcie ≤ 1 s");
  assert.equal(gate.status, "off");
  assert.ok(await refused(port), "port zamknięty po wyłączeniu");
});

test("stany: no-origin, no-credential, no-port, bad-state", async (t) => {
  const mac = await makeDeviceKeys();
  const r = await rig(t, { state: { origin: null } });
  assert.equal(r.gate.status, "no-origin");
  await r.set(makeState({ origin: r.origin, password: false, macEcdh: r.mac.ecdhPub }));
  assert.equal(r.gate.status, "no-credential");
  await r.set(null, true);
  assert.equal(r.gate.status, "bad-state");
  assert.ok(await refused(r.port));
  const a = new RemoteAuthority();
  const g = new RemoteGate({ authority: a, port: null });
  t.after(() => g.close());
  a.hello(Buffer.alloc(32, 1));
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub }));
  await g.settled();
  assert.equal(g.status, "no-port");
  assert.deepEqual(g.capabilities(), { available: true, enabled: true, gate: "no-port", port: null });
});

test("zajęty port: port-busy bez przejmowania, ponowienie po zwolnieniu", async (t) => {
  const port = await freePort();
  const squatter = createServer();
  await new Promise<void>((res) => squatter.listen(port, "127.0.0.1", () => res()));
  const a = new RemoteAuthority();
  const gate = new RemoteGate({ authority: a, port, retryMs: 100 });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  a.hello(Buffer.alloc(32, 1));
  a.setState(makeState({ origin: `http://localhost:${port}`, macEcdh: mac.ecdhPub }));
  await gate.settled();
  assert.equal(gate.status, "port-busy");
  await new Promise<void>((res) => squatter.close(() => res()));
  for (let i = 0; i < 50 && (gate.status as string) !== "listening"; i++) await new Promise((res) => setTimeout(res, 20));
  await gate.settled();
  assert.equal(gate.status, "listening");
  assert.equal((await call(port, "GET", "/r/")).status, 200);
});

test("szybkie przełączanie enabled kończy się w stanie ostatniej ramki", async (t) => {
  const r = await rig(t);
  const off = makeState({ origin: r.origin, enabled: false, macEcdh: r.mac.ecdhPub });
  for (let i = 0; i < 10; i++) { r.a.setState(off); r.a.setState(r.state); }
  r.a.setState(off);
  await r.gate.settled();
  assert.equal(r.gate.status, "off");
  assert.ok(await refused(r.port));
  for (let i = 0; i < 10; i++) { r.a.setState(r.state); r.a.setState(off); }
  r.a.setState(r.state);
  await r.gate.settled();
  assert.equal(r.gate.status, "listening");
  assert.equal((await r.get("/r/")).status, 200);
});

test("żądanie w locie przy wyłączeniu: połączenie zerwane, logowanie nie dopisuje urządzenia", async (t) => {
  const r = await rig(t, { failDelayMs: 0 });
  const keys = await makeDeviceKeys();
  const h = await r.get("/r/api/hello");
  const pending = r.post("/r/api/login/password", { nonce: h.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, h.json.nonce),
    device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }).then(() => "answered", () => "dropped");
  await new Promise((res) => setTimeout(res, 5)); // PBKDF2 trwa
  await r.set(makeState({ origin: r.origin, enabled: false, macEcdh: r.mac.ecdhPub }));
  assert.equal(await pending, "dropped");
  assert.equal(r.a.pendingOps.length, 0);
});

// ── Filtr ──

test("biała lista: /api/agents, /api/respond, /hook/decide i reszta → 404; OPTIONS 403; GET / → 302 /r/", async (t) => {
  const r = await rig(t);
  for (const p of ["/api/agents", "/api/capabilities", "/hook/decide", "/r/api/agents", "/r/../api/agents", "/r/nope.js", "/favicon.ico"]) {
    assert.equal((await r.get(p)).status, 404, `GET ${p}`);
  }
  for (const p of ["/api/respond", "/hook/decide", "/api/terminal/send", "/r/api/hello", "/r/"]) {
    assert.equal((await r.post(p, {})).status, 404, `POST ${p}`);
  }
  assert.equal((await r.get("/r/api/login/password")).status, 404);
  assert.equal((await call(r.port, "OPTIONS", "/r/api/call", { Origin: r.origin })).status, 403);
  const root = await r.get("/");
  assert.equal(root.status, 302);
  assert.equal(root.headers.location, "/r/");
  const page = await r.get("/r/");
  assert.match(String(page.headers["content-security-policy"]), /default-src 'none'.*frame-ancestors 'none'/);
  assert.equal(page.headers["x-content-type-options"], "nosniff");
  assert.equal(page.headers["x-frame-options"], "DENY");
  assert.equal(page.headers["referrer-policy"], "no-referrer");
  assert.equal(page.headers["cache-control"], "no-cache");
  assert.equal((await r.get("/r/", { "If-None-Match": String(page.headers.etag) })).status, 304);
  assert.equal((await r.get("/r/api/hello")).headers["cache-control"], "no-store");
});

test("Host: wrong-host dla 127.0.0.1, obcego hosta i hosta bez portu; Origin: brak, obcy, cross-site → bad-origin; 415, 413", async (t) => {
  const r = await rig(t);
  for (const host of [`127.0.0.1:${r.port}`, `evil.example:${r.port}`, "localhost", `localhost:${r.port + 1}`]) {
    const x = await r.get("/r/api/hello", { Host: host });
    assert.equal(x.status, 403, host);
    assert.equal(x.json.error, "wrong-host", host);
  }
  const noOrigin = await call(r.port, "POST", "/r/api/call", { "Content-Type": "application/json" }, "{}");
  assert.deepEqual([noOrigin.status, noOrigin.json.error], [403, "bad-origin"]);
  assert.equal((await r.post("/r/api/call", {}, { Origin: "http://evil.example" })).json.error, "bad-origin");
  assert.equal((await r.post("/r/api/call", {}, { Origin: `http://127.0.0.1:${r.port}` })).json.error, "bad-origin");
  assert.equal((await r.post("/r/api/call", {}, { "Sec-Fetch-Site": "cross-site" })).json.error, "bad-origin");
  assert.equal((await r.post("/r/api/call", {}, { "Sec-Fetch-Site": "same-origin" })).json.error, "bad-envelope");
  assert.equal((await r.post("/r/api/call", "{}", { "Content-Type": "text/plain" })).status, 415);
  assert.equal((await r.post("/r/api/call", "x".repeat(70 * 1024))).status, 413);
});

test("https origin *.ts.net: Host z :443 i bez; tailnetOnly wymaga Tailscale-User-Login (not-tailnet)", async (t) => {
  const r = await rig(t, { noState: true });
  const origin = "https://studio.example-tailnet.ts.net";
  await r.set(makeState({ origin, macEcdh: r.mac.ecdhPub }));
  const h = { Host: "studio.example-tailnet.ts.net" };
  const x = await r.get("/r/api/hello", h);
  assert.deepEqual([x.status, x.json.error], [403, "not-tailnet"]);
  assert.equal((await r.get("/r/api/hello", { ...h, "Tailscale-User-Login": "  " })).json.error, "not-tailnet");
  assert.equal((await r.get("/r/api/hello", { ...h, "Tailscale-User-Login": "owner@example.com" })).status, 200);
  assert.equal((await r.get("/r/api/hello", { Host: "studio.example-tailnet.ts.net:443", "Tailscale-User-Login": "owner@example.com" })).status, 200);
  assert.equal((await r.get("/r/api/hello", { Host: "studio.example-tailnet.ts.net:8443", "Tailscale-User-Login": "owner@example.com" })).json.error, "wrong-host");
  // Wyłącznik tailnetOnly: bez nagłówka przechodzi.
  await r.set(makeState({ origin, tailnetOnly: false, macEcdh: r.mac.ecdhPub }));
  assert.equal((await r.get("/r/api/hello", h)).status, 200);
});

test("limit ogólny 1200 żądań/min → 429 rate-limited", async (t) => {
  const r = await rig(t);
  for (let i = 0; i < 1200; i++) (r.gate as any).requests.add(r.clock.now);
  const x = await r.get("/r/api/hello");
  assert.deepEqual([x.status, x.json.error], [429, "rate-limited"]);
  r.clock.now += 60_001;
  assert.equal((await r.get("/r/api/hello")).status, 200);
});

// ── Logowanie hasłem ──

test("hello: nonce, metody, emailCode needs-relay; nonce jednorazowy i ważny 120 s; 65. wypiera najstarszy", async (t) => {
  const r = await rig(t);
  const h = await r.get("/r/api/hello");
  assert.equal(h.json.ok, true);
  assert.deepEqual(h.json.mac, { id: MAC_ID, name: "Studio Mac" });
  assert.deepEqual(h.json.methods, { password: true, passkey: false, emailCode: { available: false, reason: "needs-relay" } });
  assert.equal(h.json.nonceTtlMs, 120_000);
  assert.match(h.json.nonce, /^[A-Za-z0-9_-]{22}$/);
  const keys = await makeDeviceKeys();
  const body = async (nonce: string) => ({ nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, nonce),
    device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
  assert.equal((await r.post("/r/api/login/password", await body(h.json.nonce))).status, 200);
  const again = await r.post("/r/api/login/password", await body(h.json.nonce));
  assert.deepEqual([again.status, again.json.error], [410, "nonce-expired"], "nonce użyty drugi raz");
  const old = (await r.get("/r/api/hello")).json.nonce;
  r.clock.now += 120_001;
  assert.equal((await r.post("/r/api/login/password", await body(old))).json.error, "nonce-expired", "po 120 s");
  const first = (await r.get("/r/api/hello")).json.nonce;
  for (let i = 0; i < 64; i++) await r.get("/r/api/hello");
  assert.equal((await r.post("/r/api/login/password", await body(first))).json.error, "nonce-expired", "65. nonce wyparł najstarszy");
});

test("sukces: dowód klucza (WebCrypto), device.add approvedVia:password, żeton; to samo urządzenie po id i kluczu, inny klucz = nowe id", async (t) => {
  const r = await rig(t);
  const keys = await makeDeviceKeys();
  const ok = await login(r, keys);
  assert.equal(ok.status, 200);
  assert.equal(ok.json.ok, true);
  assert.match(ok.json.device.id, /^dev_[0-9a-f]{16}$/);
  assert.equal(ok.json.device.name, "Test Phone");
  assert.match(ok.json.session.token, /^mo1\.dev_[0-9a-f]{16}\.\d+\.\d+\.[A-Za-z0-9_-]{16}\.[A-Za-z0-9_-]{43}$/);
  assert.equal(ok.json.session.exp, (Math.ceil(r.clock.now / 1000) + 30 * 86400) * 1000);
  assert.deepEqual(ok.json.mac, { id: MAC_ID, name: "Studio Mac" });
  const op = r.a.pendingOps[0] as any;
  assert.equal(op.op, "device.add");
  assert.equal(op.device.approvedVia, "password");
  assert.deepEqual(op.device.signPub, keys.signPub);
  const id = ok.json.device.id;
  const same = await login(r, keys, { device: { id, name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
  assert.equal(same.json.device.id, id, "znane id + ten sam klucz = to samo urządzenie");
  assert.equal(r.a.pendingOps.length, 1);
  const other = await makeDeviceKeys();
  const diff = await login(r, other, { device: { id, name: "Test Phone", kind: "iphone", signPub: other.signPub, ecdhPub: other.ecdhPub } });
  assert.notEqual(diff.json.device.id, id, "inny klucz = nowe id");
  assert.equal(r.a.state!.devices.length, 2);
});

test("błędy logowania: bad-request, bad-proof, bad-credentials (≥ 400 ms), no-password, locked i odblokowanie", async (t) => {
  const r = await rig(t, { failDelayMs: 400 });
  const keys = await makeDeviceKeys();
  assert.equal((await r.post("/r/api/login/password", { nonce: "x" })).json.error, "bad-request");
  assert.equal((await r.post("/r/api/login/password", "[]")).json.error, "bad-request");
  const h = await r.get("/r/api/hello");
  const other = await makeDeviceKeys();
  const badProof = await r.post("/r/api/login/password", { nonce: h.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(other, h.json.nonce),
    device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
  assert.deepEqual([badProof.status, badProof.json.error], [400, "bad-proof"]);
  const t0 = Date.now();
  const bad = await login(r, keys, {}, "wrong password here");
  assert.deepEqual([bad.status, bad.json.error], [401, "bad-credentials"]);
  assert.ok(Date.now() - t0 >= 400, "opóźnienie przy porażce ≥ 400 ms");
  // no-password: konto tylko z passkeyem (furtka słucha, bo jest poświadczenie).
  const withPasskey = makeState({ origin: r.origin, password: false, macEcdh: r.mac.ecdhPub });
  withPasskey.account.passkeys = [{ id: Buffer.alloc(16, 1).toString("base64url"), pub: Buffer.alloc(77, 2).toString("base64url"), alg: -7,
    signCount: 0, name: "Test Phone", createdAt: 1, createdBy: "dev_0123456789abcdef" }];
  await r.set(withPasskey);
  assert.equal(r.gate.status, "listening");
  const np = await login(r, keys);
  assert.deepEqual([np.status, np.json.error], [403, "no-password"]);
  // lock != null w stanie → 423; nowy stan bez lock → logowanie znowu działa.
  await r.set(makeState({ origin: r.origin, lock: { at: 1, reason: "too-many-failures" }, macEcdh: r.mac.ecdhPub }));
  const locked = await login(r, keys);
  assert.deepEqual([locked.status, locked.json.error], [423, "locked"]);
  await r.set(makeState({ origin: r.origin, macEcdh: r.mac.ecdhPub }));
  assert.equal((await login(r, keys)).status, 200);
});

test("5 porażek w 15 min → 429 z retryAfterMs; 20 z rzędu → 423 i auth.lock w syncPayload; busy przy równoległym", async (t) => {
  const r = await rig(t);
  const keys = await makeDeviceKeys();
  for (let i = 0; i < 5; i++) assert.equal((await login(r, keys, {}, "nope nope nope")).json.error, "bad-credentials");
  const limited = await login(r, keys, {}, "nope nope nope");
  assert.deepEqual([limited.status, limited.json.error], [429, "rate-limited"]);
  assert.ok(limited.json.retryAfterMs > 0 && limited.json.retryAfterMs <= 15 * 60_000);
  // Równoległe sprawdzanie: drugie dostaje busy.
  r.clock.now += 15 * 60_000 + 1;
  const [x, y] = await Promise.all([login(r, keys, {}, "nope nope nope"), (async () => {
    await new Promise((res) => setTimeout(res, 2));
    return login(r, keys, {}, "nope nope nope");
  })()]);
  assert.deepEqual([x.json.error, y.json.error].sort(), ["bad-credentials", "busy"]);
  let last: Res | null = null;
  for (let i = 6; i < 20; i++) {
    if (i % 5 === 0) r.clock.now += 15 * 60_000 + 1;
    last = await login(r, keys, {}, "nope nope nope");
  }
  assert.deepEqual([last!.status, last!.json.error], [423, "locked"]);
  const sync = JSON.parse(r.a.syncPayload("AAECAwQFBgcICQoLDA0ODw", r.gate.syncStatus())!.payload);
  assert.equal(sync.ops.filter((o: any) => o.op === "auth.lock").length, 1);
  assert.equal(sync.status.locked, true);
  r.clock.now += 15 * 60_000 + 1;
  assert.equal((await login(r, keys)).json.error, "locked", "poprawne hasło też — do Unlock na Macu");
});

test("odwołane urządzenie → 403 device-revoked; 9. urządzenie → 409 too-many-devices", async (t) => {
  const keys = await makeDeviceKeys();
  const others = await Promise.all(Array.from({ length: 8 }, () => makeDeviceKeys()));
  const r = await rig(t, { state: { devices: [deviceRecord("dev_aaaaaaaaaaaaaaaa", keys, { revokedAt: 5 })] } });
  const rev = await login(r, keys, { device: { id: "dev_aaaaaaaaaaaaaaaa", name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
  assert.deepEqual([rev.status, rev.json.error], [403, "device-revoked"]);
  assert.equal((await login(r, keys)).json.error, "device-revoked", "ten sam klucz bez id");
  await r.set(makeState({ origin: r.origin, macEcdh: r.mac.ecdhPub,
    devices: others.map((k, i) => deviceRecord(`dev_${String(i).padStart(16, "0")}`, k)) }));
  const fresh = await makeDeviceKeys();
  const full = await login(r, fresh);
  assert.deepEqual([full.status, full.json.error], [409, "too-many-devices"]);
  assert.equal((await login(r, others[0], { device: { id: "dev_0000000000000000", name: "Test Phone", kind: "iphone", signPub: others[0].signPub, ecdhPub: others[0].ecdhPub } })).status, 200,
    "znane urządzenie loguje się mimo kompletu");
});

test("70 odwołanych + 1 aktywne: aktywne działa, a najstarszy odwołany klucz dalej dostaje 403 device-revoked", async (t) => {
  const r = await rig(t);
  const keys = await Promise.all(Array.from({ length: 71 }, () => makeDeviceKeys()));
  const id = (i: number) => `dev_${i.toString(16).padStart(16, "0")}`;
  const revoked = keys.slice(0, 70).map((k, i) => deviceRecord(id(i), k, { revokedAt: 1000 + i }));
  const active = deviceRecord(id(70), keys[70]);
  const asDevice = (i: number) => ({ device: { id: id(i), name: "Test Phone", kind: "iphone", signPub: keys[i].signPub, ecdhPub: keys[i].ecdhPub } });
  const check = async (why: string) => {
    assert.equal((await login(r, keys[70], asDevice(70))).status, 200, `${why}: aktywny telefon wchodzi`);
    const oldest = await login(r, keys[0]);
    assert.deepEqual([oldest.status, oldest.json.error], [403, "device-revoked"], `${why}: najstarszy odwołany klucz jako nowe urządzenie`);
    assert.equal((await login(r, keys[0], asDevice(0))).json.error, "device-revoked", `${why}: najstarszy odwołany po id`);
  };
  // Stara aplikacja: pełna historia w `devices`, bez `revokedKeys`; usługa przycina i pamięta klucze przyciętych.
  const full = sanitizeRemoteState(JSON.parse(JSON.stringify(makeState({ origin: r.origin, macEcdh: r.mac.ecdhPub, devices: [...revoked, active] }))));
  assert.ok(full && full.devices.length === MAX_DEVICES_KEPT && !full.devices.some((d) => d.id === id(0)), "najstarszy wypadł z listy");
  await r.set(full);
  await check("pełna historia");
  // Nowa aplikacja: przycięta lista i klucze odwołań spoza niej.
  const kept = [...revoked.slice(70 - (MAX_DEVICES_KEPT - 1)), active];
  const sent = { ...makeState({ origin: r.origin, macEcdh: r.mac.ecdhPub, devices: kept }), revokedKeys: revoked.slice(0, 70 - (MAX_DEVICES_KEPT - 1)).map((d) => d.signPub.x) };
  const trimmed = sanitizeRemoteState(JSON.parse(JSON.stringify(sent)));
  assert.ok(trimmed && !trimmed.devices.some((d) => d.id === id(0)));
  await r.set(trimmed);
  await check("przycięta lista z revokedKeys");
  // Zły kształt pola = zły stan (jak każde inne pole).
  assert.equal(sanitizeRemoteState(JSON.parse(JSON.stringify({ ...sent, revokedKeys: ["nie-klucz"] }))), null);
});

// ── Koperta ──

async function loggedIn(t: { after(fn: () => unknown): void }) {
  const r = await rig(t);
  const keys = await makeDeviceKeys();
  const l = await login(r, keys);
  const dev = l.json.device.id as string;
  let seq = 0;
  const env = (kind: string, o: Partial<Parameters<typeof envelope>[1]> = {}) => envelope(keys, { dev, sess: l.json.session.token, seq: ++seq, ts: r.clock.now, kind, ...o });
  return { r, keys, dev, token: l.json.session.token as string, env, nextSeq: () => ++seq };
}

test("device.me OK; koperta bez żetonu odnowienia przed 24 h, z nowym żetonem po 24 h", async (t) => {
  const { r, env, dev } = await loggedIn(t);
  const me = await r.post("/r/api/call", await env("device.me"));
  assert.equal(me.status, 200);
  assert.equal(me.json.ok, true);
  assert.equal(me.json.v, 1);
  assert.equal(me.json.enc, "none");
  assert.deepEqual(me.json.body, { device: { id: dev, name: "Test Phone", kind: "iphone", createdAt: r.clock.now }, passkeys: 0, push: { enabled: false, subscribed: false } });
  assert.equal(me.json.session, undefined);
  r.clock.now += 24 * 3600_000 + 2000;
  const later = await r.post("/r/api/call", await env("device.me"));
  assert.equal(later.status, 200);
  assert.match(later.json.session.token, /^mo1\./);
  assert.ok(later.json.session.exp > r.clock.now + 29 * 86400_000);
  assert.ok(r.a.pendingOps.some((o) => o.op === "device.touch"), "ślad urządzenia (seq) do aplikacji");
});

test("koperta: bad-envelope, unsupported-enc, wrong-mac, unknown-device, bad-signature, clock-skew z now, replay, unknown-kind", async (t) => {
  const { r, env, keys, token, nextSeq } = await loggedIn(t);
  const expect = async (e: unknown, status: number, error: string) => {
    const x = await r.post("/r/api/call", e);
    assert.deepEqual([x.status, x.json.error], [status, error], error);
    return x;
  };
  await expect({ v: 1 }, 400, "bad-envelope");
  await expect(await env("device.me", { v: 2 }), 400, "bad-envelope");
  await expect(await env("device.me", { enc: "ecdh-p256-a256gcm" }), 400, "unsupported-enc");
  await expect(await env("device.me", { mac: "mac_ffffffffffffffff" }), 404, "wrong-mac");
  await expect(await env("device.me", { dev: "dev_ffffffffffffffff" }), 401, "unknown-device");
  const forged = await env("device.me");
  forged.kind = "session.signout"; // podpis nad innym rodzajem
  await expect(forged, 401, "bad-signature");
  const skew = await expect(await env("device.me", { ts: r.clock.now - 5 * 60_000 - 1 }), 400, "clock-skew");
  assert.equal(skew.json.now, r.clock.now);
  const once = await env("device.me");
  assert.equal((await r.post("/r/api/call", once)).status, 200);
  await expect(once, 409, "replay");
  // seq ≤ max − 128 też powtórka.
  const s = nextSeq() + 200;
  assert.equal((await r.post("/r/api/call", await env("device.me", { seq: s }))).status, 200);
  await expect(await env("device.me", { seq: s - 128 }), 409, "replay");
  await expect(await env("no.such.kind", { seq: s + 1 }), 404, "unknown-kind");
  void keys; void token;
});

test("no-session: żeton przerobiony, wygasły, sprzed validAfter, innego urządzenia, po zmianie sessionKey", async (t) => {
  const { r, env, dev, token } = await loggedIn(t);
  const key = Buffer.from(r.a.state!.sessionKey!, "base64url");
  const nowS = Math.ceil(r.clock.now / 1000);
  const expect = async (sess: string, what: string) => {
    const x = await r.post("/r/api/call", await env("device.me", { sess }));
    assert.deepEqual([x.status, x.json.error], [401, "no-session"], what);
  };
  await expect(token.slice(0, -2) + (token.endsWith("AA") ? "BB" : "AA"), "przerobiony MAC");
  await expect(makeSessionToken(key, dev, nowS - 31 * 86400, nowS - 1), "wygasły");
  await expect(makeSessionToken(key, "dev_0123456789abcdef", nowS, nowS + 100), "innego urządzenia");
  // Wylogowanie: validAfter = teraz → stary żeton nieważny.
  r.clock.now += 2000;
  assert.equal((await r.post("/r/api/call", await env("session.signout"))).status, 200);
  await expect(token, "sprzed validAfter (po session.signout)");
  // Nowy sessionKey (ponowne włączenie) unieważnia żetony.
  const st = structuredClone(r.a.state!) as RemoteState;
  const fresh = makeSessionToken(key, dev, Math.ceil(r.clock.now / 1000) + 1, nowS + 1000);
  r.clock.now += 2000;
  assert.equal((await r.post("/r/api/call", await env("device.me", { sess: fresh }))).status, 200, "świeży żeton działa");
  await r.set({ ...st, sessionKey: Buffer.alloc(32, 8).toString("base64url") });
  await expect(fresh, "po zmianie sessionKey");
});

test("20 złych kopert na minutę → 21. zła 429, ale poprawna w tej samej minucie 200 (limit odcina tylko złe); odwołanie → 403", async (t) => {
  const { r, env, dev } = await loggedIn(t);
  const bad = async () => { const e = await env("device.me"); e.kind = "session.signout"; return r.post("/r/api/call", e); };
  for (let i = 0; i < 20; i++) assert.equal((await bad()).json.error, "bad-signature");
  const x21 = await bad();
  assert.deepEqual([x21.status, x21.json.error], [429, "rate-limited"], "21. zła koperta");
  // Powtórka też liczy się jako zła: po limicie 429 zamiast 409.
  const good = await env("device.me");
  assert.equal((await r.post("/r/api/call", good)).status, 200, "poprawna koperta w tej samej minucie przechodzi");
  const again = await r.post("/r/api/call", good);
  assert.deepEqual([again.status, again.json.error], [429, "rate-limited"], "powtórka po limicie");
  assert.equal((await r.post("/r/api/call", await env("device.me"))).status, 200, "kolejna poprawna nadal 200");
  r.clock.now += 60_001;
  const rep = await r.post("/r/api/call", good);
  assert.deepEqual([rep.status, rep.json.error], [409, "replay"], "po minucie powtórka znów 409");
  assert.equal((await r.post("/r/api/call", await env("device.me"))).status, 200);
  const st = structuredClone(r.a.state!) as RemoteState;
  st.devices = st.devices.map((d) => (d.id === dev ? { ...d, revokedAt: r.clock.now } : d));
  await r.set(st);
  const x = await r.post("/r/api/call", await env("device.me"));
  assert.deepEqual([x.status, x.json.error], [403, "device-revoked"]);
});

test("registerKind: własny rodzaj dostaje urządzenie, ciało i syntetycznego peera; RemoteCallError → kod", async (t) => {
  const { r, env, dev } = await loggedIn(t);
  const { RemoteCallError } = await import("./gate");
  let seen: any = null;
  r.gate.registerKind("test.echo", (c) => { seen = c.peer; return { echo: c.body.x }; });
  r.gate.registerKind("test.fail", () => { throw new RemoteCallError(409, "not-waiting"); });
  assert.throws(() => r.gate.registerKind("test.echo", () => ({})));
  const x = await r.post("/r/api/call", await env("test.echo", { body: { x: 3 } }));
  assert.deepEqual(x.json.body, { echo: 3 });
  assert.deepEqual(seen, { pid: null, kind: "human", remote: { device: dev } });
  const y = await r.post("/r/api/call", await env("test.fail"));
  assert.deepEqual([y.status, y.json], [409, { ok: false, error: "not-waiting" }]);
});
