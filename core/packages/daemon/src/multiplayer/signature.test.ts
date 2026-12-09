/** Multiplayer: RFC 9421 request and response signatures — round trip and every rejection class. */
import test from "node:test";
import assert from "node:assert/strict";
import { A2A_VERSION, REQUEST_COMPONENTS } from "./constants";
import {
  contentDigest, jwkThumbprint, parseSignatureHeaders, serializeParams, signatureBase, signRequest, signResponse, verifyRequest, verifyResponse,
  type RequestParts,
} from "./signature";
import { KeySigner } from "./signer";

const NOW = Date.UTC(2026, 10, 18, 12, 0, 0);
const NONCE = "abcdefghijklmnopqrstuv";
const parts = (over: Partial<RequestParts> = {}): RequestParts => ({
  method: "POST", authority: "b.example.ts.net:8443", path: "/a2a/v1/message:send", query: "?", body: Buffer.from("{\"x\":1}"),
  a2aVersion: A2A_VERSION, extensions: "urn:a, urn:b", ...over,
});

async function signed(s: KeySigner, p = parts(), now = NOW, lifetimeS?: number) {
  const h = await signRequest(s, p, { now, nonce: NONCE, ...(lifetimeS ? { lifetimeS } : {}) });
  return { h, parsed: parseSignatureHeaders(h["signature-input"], h["signature"]) };
}

test("content digest and thumbprint shapes", () => {
  assert.equal(contentDigest(""), "sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:");
  const s = KeySigner.generate();
  assert.match(jwkThumbprint(s.publicJwk()), /^[A-Za-z0-9_-]{43}$/);
  assert.equal(jwkThumbprint(s.publicJwk()), s.keyId());
});

test("signature base follows RFC 9421 §2.5 line layout", () => {
  const params = serializeParams(["@method", "@path"], { created: 1, expires: 2, nonce: NONCE, keyid: "k", alg: "ecdsa-p256-sha256", tag: "t" });
  assert.equal(signatureBase(["@method", "@path"], { "@method": "GET", "@path": "/x" }, params),
    `"@method": GET\n"@path": /x\n"@signature-params": ("@method" "@path");created=1;expires=2;nonce="${NONCE}";keyid="k";alg="ecdsa-p256-sha256";tag="t"`);
  assert.throws(() => signatureBase(["@path"], { "@path": "/x\n\"@method\": GET" }, params));
});

test("round trip: valid request verifies with the signer key", async () => {
  const s = KeySigner.generate();
  const { h, parsed } = await signed(s);
  assert.deepEqual(parsed!.components, [...REQUEST_COMPONENTS]);
  const v = verifyRequest(parsed, parts(), { contentDigest: h["content-digest"] }, s.publicJwk(), NOW);
  assert.deepEqual(v, { ok: true, nonce: NONCE, expires: Math.floor(NOW / 1000) + 300 });
});

test("rejections: digest, body, authority, other key, clock ±61 s, lifetime, components", async () => {
  const s = KeySigner.generate();
  const { h, parsed } = await signed(s);
  const v = (p: RequestParts, d = h["content-digest"], key = s.publicJwk(), now = NOW, ps = parsed) => verifyRequest(ps, p, { contentDigest: d }, key, now);
  assert.deepEqual(v(parts(), "sha-256=:AAAA:"), { ok: false, why: "digest" });
  assert.deepEqual(v(parts({ body: Buffer.from("{\"x\":2}") })), { ok: false, why: "digest" });
  assert.deepEqual(v(parts({ authority: "c.example.ts.net:8443" })), { ok: false, why: "signature" });
  assert.deepEqual(v(parts({ extensions: "urn:a" })), { ok: false, why: "signature" });
  assert.deepEqual(v(parts(), undefined, KeySigner.generate().publicJwk()), { ok: false, why: "signature" });
  assert.deepEqual(v(parts(), undefined, undefined, NOW + 61_000 + 1000), { ok: false, why: "clock" });
  assert.deepEqual(v(parts(), undefined, undefined, NOW - 62_000), { ok: false, why: "clock" });
  assert.equal(v(parts(), undefined, undefined, NOW + 59_000).ok, true);
  // Lifetime over 300 s cannot be produced by signRequest; forge the parameters.
  const longP = parseSignatureHeaders(h["signature-input"].replace(/expires=\d+/, `expires=${Math.floor(NOW / 1000) + 301}`), h["signature"]);
  assert.deepEqual(v(parts(), undefined, undefined, NOW, longP), { ok: false, why: "lifetime" });
  const missing = parseSignatureHeaders(h["signature-input"].replace(' "a2a-extensions"', ""), h["signature"]);
  assert.deepEqual(v(parts(), undefined, undefined, NOW, missing), { ok: false, why: "components" });
  const extra = parseSignatureHeaders(h["signature-input"].replace('"@method"', '"@method" "@target-uri"'), h["signature"]);
  assert.deepEqual(v(parts(), undefined, undefined, NOW, extra), { ok: false, why: "components" });
  assert.equal(parseSignatureHeaders(`other=${h["signature-input"].slice(3)}`, h["signature"]), null);
  assert.equal(parseSignatureHeaders(h["signature-input"] + ";foo=\"x\"", h["signature"]), null);
  assert.equal(parseSignatureHeaders(h["signature-input"], "mo=:AAAA:"), null);
  assert.deepEqual(verifyRequest(null, parts(), { contentDigest: h["content-digest"] }, s.publicJwk(), NOW), { ok: false, why: "malformed" });
});

test("response: pinned key, own nonce, digest of received bytes", async () => {
  const b = KeySigner.generate();
  const body = Buffer.from("{\"ok\":true}");
  const h = await signResponse(b, 200, body, NONCE, NOW);
  const hv = { signatureInput: h["signature-input"], signature: h["signature"], contentDigest: h["content-digest"] };
  assert.equal(verifyResponse(hv, 200, body, b.publicJwk(), NONCE, NOW), true);
  assert.equal(verifyResponse(hv, 200, body, b.publicJwk(), "zzzzzzzzzzzzzzzzzzzzzz", NOW), false);
  assert.equal(verifyResponse(hv, 201, body, b.publicJwk(), NONCE, NOW), false);
  assert.equal(verifyResponse(hv, 200, Buffer.from("{\"ok\":false}"), b.publicJwk(), NONCE, NOW), false);
  assert.equal(verifyResponse(hv, 200, body, KeySigner.generate().publicJwk(), NONCE, NOW), false);
  assert.equal(verifyResponse({ ...hv, signature: undefined }, 200, body, b.publicJwk(), NONCE, NOW), false);
});
