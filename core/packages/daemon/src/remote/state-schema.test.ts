/** WP-REMOTE §5.1: ścisła walidacja RemoteState — poprawny stan przechodzi, każde odstępstwo = null. */
import test from "node:test";
import assert from "node:assert/strict";
import { sanitizeOrigin, sanitizeRemoteState, sanitizeJwkP256 } from "./state-schema";
import { deviceRecord, makeDeviceKeys, makeState } from "./testing/fixtures";

test("poprawny stan przechodzi i jest kopią z rozpoznanymi polami", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const s = makeState({ origin: "https://studio.example-tailnet.ts.net", macEcdh: mac.ecdhPub, devices: [deviceRecord("dev_0123456789abcdef", k)] });
  const raw = JSON.parse(JSON.stringify(s));
  raw.devices[0].signPub.ext = true; raw.devices[0].signPub.key_ops = ["verify"];
  raw.extraFutureField = 1;
  const out = sanitizeRemoteState(raw);
  assert.ok(out);
  assert.deepEqual(out, s);
  assert.equal("extraFutureField" in out!, false);
  assert.ok(sanitizeRemoteState(makeState({ origin: "http://localhost:47961", macEcdh: mac.ecdhPub })));
  assert.ok(sanitizeRemoteState({ ...makeState({ origin: null, enabled: false, macEcdh: mac.ecdhPub }), sessionKey: null }), "przed pierwszym włączeniem");
});

test("odrzucenia: origin, http poza localhost, za dużo urządzeń, zły JWK, brak pól, macKeys…", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const base = () => JSON.parse(JSON.stringify(makeState({ origin: "https://studio.example-tailnet.ts.net", macEcdh: mac.ecdhPub,
    devices: [deviceRecord("dev_0123456789abcdef", k)] })));
  const cases: Array<[string, (s: any) => void]> = [
    ["origin ze ścieżką", (s) => { s.origin = "https://studio.example-tailnet.ts.net/r/"; }],
    ["origin z zapytaniem", (s) => { s.origin = "https://studio.example-tailnet.ts.net?x=1"; }],
    ["origin z loginem", (s) => { s.origin = "https://a:b@studio.example-tailnet.ts.net"; }],
    ["http poza localhost", (s) => { s.origin = "http://studio.example-tailnet.ts.net"; }],
    ["http 127.0.0.1", (s) => { s.origin = "http://127.0.0.1:47961"; }],
    ["inny schemat", (s) => { s.origin = "ftp://localhost"; }],
    ["origin wielkie litery (niekanoniczny)", (s) => { s.origin = "https://Studio.example.ts.net"; }],
    ["9 aktywnych urządzeń", (s) => { s.devices = Array.from({ length: 9 }, (_, i) => ({ ...s.devices[0], id: `dev_${String(i).padStart(16, "0")}` })); }],
    ["powtórzone id urządzenia", (s) => { s.devices = [s.devices[0], s.devices[0]]; }],
    ["JWK z kluczem prywatnym d", (s) => { s.devices[0].signPub.d = s.devices[0].signPub.x; }],
    ["JWK zła krzywa", (s) => { s.devices[0].signPub.crv = "P-384"; }],
    ["JWK punkt spoza krzywej", (s) => { s.devices[0].ecdhPub.y = Buffer.alloc(32, 7).toString("base64url"); }],
    ["JWK x 31 B", (s) => { s.mac.ecdhPub.x = Buffer.alloc(31, 1).toString("base64url"); }],
    ["brak account", (s) => { delete s.account; }],
    ["brak devices", (s) => { delete s.devices; }],
    ["brak tailnetOnly", (s) => { delete s.tailnetOnly; }],
    ["macKeys w stanie", (s) => { s.macKeys = { ecdhPriv: {} }; }],
    ["v:2", (s) => { s.v = 2; }],
    ["sessionKey 31 B", (s) => { s.sessionKey = Buffer.alloc(31).toString("base64url"); }],
    ["sessionKey null przy enabled", (s) => { s.sessionKey = null; }],
    ["iter za mało", (s) => { s.account.password.iter = 1000; }],
    ["hash 16 B", (s) => { s.account.password.hash = Buffer.alloc(16).toString("base64url"); }],
    ["9 passkeyów", (s) => { s.account.passkeys = Array.from({ length: 9 }, () => ({})); }],
    ["subskrypcja http", (s) => { s.push.subs = [{ deviceId: "dev_0123456789abcdef", endpoint: "http://push.example/x", p256dh: Buffer.alloc(65).toString("base64url"), auth: Buffer.alloc(16).toString("base64url"), createdAt: 1 }]; }],
    ["nazwa ze znakiem sterującym", (s) => { s.devices[0].name = "a\u0007b"; }],
    ["zły rodzaj urządzenia", (s) => { s.devices[0].kind = "toaster"; }],
    ["ułamkowy rev", (s) => { s.rev = 1.5; }],
    ["nie-obiekt", () => undefined],
  ];
  for (const [what, mutate] of cases) {
    const s = base();
    mutate(s);
    assert.equal(sanitizeRemoteState(what === "nie-obiekt" ? [s] : s), null, what);
  }
  assert.ok(cases.length >= 12);
});

test("sanitizeOrigin i sanitizeJwkP256 osobno", async () => {
  assert.equal(sanitizeOrigin("https://studio.example-tailnet.ts.net"), "https://studio.example-tailnet.ts.net");
  assert.equal(sanitizeOrigin("https://studio.example-tailnet.ts.net:8443"), "https://studio.example-tailnet.ts.net:8443");
  assert.equal(sanitizeOrigin("http://localhost:47961"), "http://localhost:47961");
  assert.equal(sanitizeOrigin("http://localhost.evil:47961"), null);
  assert.equal(sanitizeOrigin(""), null);
  const k = await makeDeviceKeys();
  assert.deepEqual(sanitizeJwkP256({ ...k.signPub, alg: "ES256" }), k.signPub);
  assert.equal(sanitizeJwkP256({ ...k.signPub, kty: "RSA" }), null);
});
