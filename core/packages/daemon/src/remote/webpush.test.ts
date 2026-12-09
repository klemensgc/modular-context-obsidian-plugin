/** WP-REMOTE fala 3 (plan §10): Web Push — VAPID (RFC 8292), treść RFC 8291 aes128gcm, wysyłka na lokalną atrapę,
 *  zasady końcówek. Bez sieci. */
import test from "node:test";
import assert from "node:assert/strict";
import { encryptPayload, endpointAllowed, generateVapid, sendPush, VAPID_EXP_S, vapidAuthorization } from "./webpush";
import { checkVapid, makeSubscription, startPushMock } from "./testing/push-mock";

const NOW = 1_795_000_000_000;

test("RFC 8291 dodatek A: ten sam szyfrogram z kluczy i soli z dokumentu; odszyfrowanie kluczem odbiorcy", () => {
  const out = encryptPayload(Buffer.from("When I grow up, I want to be a watermelon"),
    "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4", "BTBZMqHH6r4Tts7J_aSIgg",
    { asPrivate: Buffer.from("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw", "base64url"), salt: Buffer.from("DGv6ra1nlYgDCS1FRnbzlw", "base64url") });
  assert.equal(out.toString("base64url"),
    "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN");
  const sub = makeSubscription(Buffer.from("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94", "base64url"), Buffer.from("BTBZMqHH6r4Tts7J_aSIgg", "base64url"));
  assert.equal(sub.decrypt(out).toString(), "When I grow up, I want to be a watermelon");
});

test("szyfrowanie z dopełnieniem i losowym kluczem nadawcy: odszyfrowuje się; inna subskrypcja nie", () => {
  const sub = makeSubscription();
  const body = encryptPayload(Buffer.from('{"v":1}'), sub.p256dh, sub.auth, { pad: 37 });
  assert.equal(sub.decrypt(body).toString(), '{"v":1}');
  assert.throws(() => makeSubscription().decrypt(body));
  assert.throws(() => encryptPayload(Buffer.alloc(5000), sub.p256dh, sub.auth), /payload-too-large/);
  assert.throws(() => encryptPayload(Buffer.from("x"), "AAAA", sub.auth), /bad-subscription-keys/);
});

test("VAPID: JWT ES256 weryfikuje się kluczem publicznym; aud = origin końcówki, exp ≤ 12 h, sub = adres strony", () => {
  const v = generateVapid();
  assert.equal(Buffer.from(v.pub, "base64url").length, 65);
  assert.equal(Buffer.from(v.priv, "base64url").length, 32);
  const h = vapidAuthorization("https://push.example.net/wpush/abc?x=1", v, "https://studio-mac.example-tailnet.ts.net", NOW);
  const c = checkVapid(h)!;
  assert.ok(c, "podpis poprawny");
  assert.equal(c.aud, "https://push.example.net");
  assert.equal(c.sub, "https://studio-mac.example-tailnet.ts.net");
  assert.equal(c.k, v.pub);
  assert.ok(c.exp > NOW / 1000 && c.exp <= NOW / 1000 + VAPID_EXP_S);
  // Podmieniony klucz k → podpis się nie zgadza.
  assert.equal(checkVapid(h.replace(/k=.*/, `k=${generateVapid().pub}`)), null);
});

test("końcówki: https tak; http tylko 127.0.0.1 przy origin localhost; obcy http, login w adresie, śmieci — nie", () => {
  assert.ok(endpointAllowed("https://push.example.net/x", "https://mac.example.ts.net"));
  assert.ok(endpointAllowed("http://127.0.0.1:9/x", "http://localhost:4000"));
  assert.ok(!endpointAllowed("http://127.0.0.1:9/x", "https://mac.example.ts.net"));
  assert.ok(!endpointAllowed("http://obcy-host/x", "http://localhost:4000"));
  assert.ok(!endpointAllowed("https://u:p@push.example.net/x", "https://mac.example.ts.net"));
  assert.ok(!endpointAllowed("javascript:alert(1)", "http://localhost:4000"));
  assert.ok(!endpointAllowed(42, "http://localhost:4000"));
});

test("wysyłka na atrapę: nagłówki TTL 600, Urgency high, aes128gcm, VAPID; treść odszyfrowuje się; 410 → gone", async (t) => {
  const mock = await startPushMock();
  t.after(() => mock.close());
  const v = generateVapid();
  const sub = makeSubscription();
  const target = { endpoint: `${mock.url}/push/sub-1`, p256dh: sub.p256dh, auth: sub.auth };
  const r = await sendPush(target, Buffer.from('{"v":1,"kind":"question"}'), { vapid: v, origin: "http://localhost:4000", now: NOW });
  assert.deepEqual(r, { ok: true, status: 201, error: null, gone: false });
  const q = mock.requests[0];
  assert.equal(q.path, "/push/sub-1");
  assert.equal(q.headers.ttl, "600");
  assert.equal(q.headers.urgency, "high");
  assert.equal(q.headers["content-encoding"], "aes128gcm");
  const c = checkVapid(q.headers.authorization as string)!;
  assert.equal(c.aud, mock.url);
  assert.equal(c.sub, "http://localhost:4000");
  assert.equal(sub.decrypt(q.body).toString(), '{"v":1,"kind":"question"}');
  mock.status = 410;
  assert.deepEqual(await sendPush(target, Buffer.from("{}"), { vapid: v, origin: "http://localhost:4000", now: NOW }), { ok: false, status: 410, error: "http", gone: true });
  mock.status = 404;
  assert.equal((await sendPush(target, Buffer.from("{}"), { vapid: v, origin: "http://localhost:4000", now: NOW })).gone, true);
  mock.status = 500;
  assert.equal((await sendPush(target, Buffer.from("{}"), { vapid: v, origin: "http://localhost:4000", now: NOW })).gone, false);
  // Obca końcówka http: bez połączenia.
  const n = mock.requests.length;
  assert.equal((await sendPush({ ...target, endpoint: "http://obcy-host/x" }, Buffer.from("{}"), { vapid: v, origin: "http://localhost:4000", now: NOW })).error, "bad-endpoint");
  assert.equal(mock.requests.length, n);
});

test("limit czasu 10 s: wisząca końcówka → timeout, nie wyjątek", async () => {
  const v = generateVapid();
  const sub = makeSubscription();
  const hang = (_u: string, init: { signal: AbortSignal }) => new Promise<{ status: number }>((_r, rej) => init.signal.addEventListener("abort", () => rej(new Error("aborted"))));
  const r = await sendPush({ endpoint: "https://push.example.net/x", p256dh: sub.p256dh, auth: sub.auth }, Buffer.from("{}"),
    { vapid: v, origin: "https://mac.example.ts.net", now: NOW, fetch: hang, timeoutMs: 20 });
  assert.deepEqual(r, { ok: false, status: null, error: "timeout", gone: false });
});
