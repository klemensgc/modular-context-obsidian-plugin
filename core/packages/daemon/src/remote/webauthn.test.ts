/** WP-REMOTE fala 3: WebAuthn bez bibliotek (plan §6) — rejestracja i logowanie na kluczach z testu,
 *  odrzucenia: type, challenge, origin, rpIdHash, UP, UV, podpis, licznik, alg. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { verifyAssertion, verifyRegistration, type AssertionInput } from "./webauthn";
import { SoftAuthenticator } from "./testing/authenticator";

const ORIGIN = "https://studio-mac.example-tailnet.ts.net";
const ch = () => randomBytes(32);

function registered() {
  const a = new SoftAuthenticator();
  const c = ch();
  const r = verifyRegistration({ ...a.register(c.toString("base64url"), ORIGIN), challenge: c, origin: ORIGIN });
  assert.ok(r.ok, JSON.stringify(r));
  return { a, pub: (r as { publicKey: string }).publicKey };
}

test("rejestracja: attestation none, klucz COSE ES256 → id i klucz", () => {
  const a = new SoftAuthenticator();
  const c = ch();
  const r = verifyRegistration({ ...a.register(c.toString("base64url"), ORIGIN), challenge: c, origin: ORIGIN });
  assert.ok(r.ok);
  if (!r.ok) return;
  assert.equal(r.credentialId, a.id);
  assert.equal(r.publicKey, a.cose().toString("base64url"));
  assert.equal(r.signCount, 0);
});

test("rejestracja: odrzucenia", () => {
  const a = new SoftAuthenticator();
  const c = ch();
  const s = c.toString("base64url");
  const bad = (o: Parameters<SoftAuthenticator["register"]>[2], want: string, extra: Partial<Parameters<typeof verifyRegistration>[0]> = {}) => {
    const r = verifyRegistration({ ...a.register(s, ORIGIN, o), challenge: c, origin: ORIGIN, ...extra });
    assert.deepEqual(r, { ok: false, error: want }, JSON.stringify(o));
  };
  bad({ type: "webauthn.get" }, "bad-type");
  bad({ challenge: ch().toString("base64url") }, "bad-challenge");
  bad({ origin: "https://evil.example" }, "bad-origin");
  bad({ crossOrigin: true }, "cross-origin");
  bad({ rpId: "evil.example" }, "bad-rp");
  bad({ flags: 0x04 | 0x40 }, "no-up");
  bad({ flags: 0x01 | 0x40 }, "no-uv");
  bad({ flags: 0x05 }, "bad-auth-data"); // brak AT, a bajty klucza są → nadmiar
  bad({ alg: -257 }, "bad-alg");
  bad({ fmt: "packed" }, "bad-fmt");
  bad({}, "id-mismatch", { id: randomBytes(20).toString("base64url") });
  assert.deepEqual(verifyRegistration({ id: a.id, attestationObject: "AAAA", clientDataJSON: "e30", challenge: c, origin: ORIGIN }).ok, false);
  assert.deepEqual(verifyRegistration({ id: a.id, attestationObject: 5, clientDataJSON: "e30", challenge: c, origin: ORIGIN }), { ok: false, error: "bad-encoding" });
});

test("logowanie: poprawne, licznik 0→0 dozwolony, licznik rosnący", () => {
  const { a, pub } = registered();
  const c = ch();
  const base = (o = {}, prev = 0): AssertionInput => ({ ...a.assert(c.toString("base64url"), ORIGIN, o), challenge: c, origin: ORIGIN, publicKey: pub, prevSignCount: prev });
  assert.deepEqual(verifyAssertion(base()), { ok: true, signCount: 0 });
  assert.deepEqual(verifyAssertion(base({ signCount: 5 }, 4)), { ok: true, signCount: 5 });
});

test("logowanie: odrzucenia — type, challenge, origin, rpIdHash, UP, UV, podpis, cofnięty licznik, alg", () => {
  const { a, pub } = registered();
  const c = ch();
  const s = c.toString("base64url");
  const bad = (o: Parameters<SoftAuthenticator["assert"]>[2], want: string, prev = 0, key = pub) => {
    const r = verifyAssertion({ ...a.assert(s, ORIGIN, o), challenge: c, origin: ORIGIN, publicKey: key, prevSignCount: prev });
    assert.deepEqual(r, { ok: false, error: want }, JSON.stringify(o));
  };
  bad({ type: "webauthn.create" }, "bad-type");
  bad({ challenge: ch().toString("base64url") }, "bad-challenge");
  bad({ origin: "https://studio-mac.example-tailnet.ts.net:8443" }, "bad-origin");
  bad({ rpId: "example-tailnet.ts.net" }, "bad-rp");
  bad({ flags: 0x04 }, "no-up");
  bad({ flags: 0x01 }, "no-uv");
  bad({ badSignature: true }, "bad-signature");
  bad({ signCount: 3 }, "counter", 3);
  bad({ signCount: 0 }, "counter", 7);
  bad({}, "bad-alg", 0, a.cose(-8).toString("base64url"));
  // Podpis innym kluczem (cudzy passkey).
  bad({}, "bad-signature", 0, new SoftAuthenticator().cose().toString("base64url"));
});
