/** WP-REMOTE (plan §6): WebAuthn bez bibliotek — rejestracja (attestation "none") i logowanie passkeyem.
 *
 *  Rejestracja: `attestationObject` (CBOR {fmt:"none", attStmt:{}, authData}) → authData z flagą AT → klucz COSE
 *  EC2 / ES256 (alg −7, crv P-256) → klucz `node:crypto`. Logowanie: `clientDataJSON.type`, `challenge`,
 *  `origin === state.origin`, `rpIdHash === SHA-256(host z origin)`, flagi UP i UV, podpis DER nad
 *  `authData ‖ SHA-256(clientDataJSON)`, `signCount` rosnący, gdy różny od zera.
 *
 *  Funkcje zwracają `{ok:false, error}` z kodem klasy (do logu i testów), nigdy nie rzucają. */
import { createHash, createPublicKey, timingSafeEqual, verify as cryptoVerify, type KeyObject } from "node:crypto";
import { decodeCbor, decodeFirst, type CborValue } from "./cbor";

export const FLAG_UP = 0x01;
export const FLAG_UV = 0x04;
export const FLAG_AT = 0x40;
export const FLAG_ED = 0x80;
export const COSE_ALG_ES256 = -7;

export type WebAuthnError =
  | "bad-encoding" | "bad-client-data" | "bad-type" | "bad-challenge" | "bad-origin" | "cross-origin"
  | "bad-auth-data" | "bad-rp" | "no-up" | "no-uv" | "no-credential-data" | "bad-fmt" | "bad-key" | "bad-alg"
  | "id-mismatch" | "bad-signature" | "counter";

export interface AuthData {
  rpIdHash: Buffer;
  flags: number;
  signCount: number;
  credentialId: Buffer | null;
  coseKey: Buffer | null;
}

const sha256 = (b: Buffer | string) => createHash("sha256").update(b).digest();

/** Napis b64url (bez dopełnienia, kanoniczny) → bajty, z limitem. */
export function fromB64url(v: unknown, max = 64 * 1024): Buffer | null {
  if (typeof v !== "string" || !v || v.length > Math.ceil(max * 4 / 3) + 4 || !/^[A-Za-z0-9_-]+$/.test(v)) return null;
  const b = Buffer.from(v, "base64url");
  return b.toString("base64url") === v ? b : null;
}

export function rpIdOf(origin: string): string {
  return new URL(origin).hostname;
}

export function parseAuthData(buf: Buffer): AuthData | null {
  if (buf.length < 37) return null;
  const rpIdHash = Buffer.from(buf.subarray(0, 32));
  const flags = buf[32];
  const signCount = buf.readUInt32BE(33);
  let credentialId: Buffer | null = null, coseKey: Buffer | null = null;
  let pos = 37;
  if (flags & FLAG_AT) {
    if (buf.length < pos + 18) return null;
    pos += 16; // aaguid
    const len = buf.readUInt16BE(pos); pos += 2;
    if (len < 16 || len > 1023 || buf.length < pos + len) return null;
    credentialId = Buffer.from(buf.subarray(pos, pos + len)); pos += len;
    try {
      const r = decodeFirst(buf.subarray(pos), { maxDepth: 4, maxItems: 64, maxLength: 1024 });
      coseKey = Buffer.from(buf.subarray(pos, pos + r.end));
      pos += r.end;
    } catch { return null; }
  }
  if (flags & FLAG_ED) {
    try { pos += decodeFirst(buf.subarray(pos), { maxDepth: 6, maxItems: 128, maxLength: 4096 }).end; } catch { return null; }
  }
  if (pos !== buf.length) return null;
  return { rpIdHash, flags, signCount, credentialId, coseKey };
}

/** Klucz COSE EC2 / ES256 / P-256 → KeyObject; inny algorytm albo krzywa = błąd. */
export function coseToKey(cose: Buffer): { ok: true; key: KeyObject } | { ok: false; error: "bad-key" | "bad-alg" } {
  let m: CborValue;
  try { m = decodeCbor(cose, { maxDepth: 2, maxItems: 32, maxLength: 256 }); } catch { return { ok: false, error: "bad-key" }; }
  if (!(m instanceof Map)) return { ok: false, error: "bad-key" };
  if (m.get(3) !== COSE_ALG_ES256) return { ok: false, error: "bad-alg" };
  const x = m.get(-2), y = m.get(-3);
  if (m.get(1) !== 2 || m.get(-1) !== 1 || !Buffer.isBuffer(x) || !Buffer.isBuffer(y) || x.length !== 32 || y.length !== 32) {
    return { ok: false, error: "bad-key" };
  }
  try {
    const key = createPublicKey({ key: { kty: "EC", crv: "P-256", x: x.toString("base64url"), y: y.toString("base64url") }, format: "jwk" });
    return { ok: true, key };
  } catch { return { ok: false, error: "bad-key" }; }
}

function checkClientData(raw: Buffer, type: string, challenge: Buffer, origin: string): WebAuthnError | null {
  let c: Record<string, unknown>;
  try {
    const o = JSON.parse(raw.toString("utf8"));
    if (!o || typeof o !== "object" || Array.isArray(o)) return "bad-client-data";
    c = o;
  } catch { return "bad-client-data"; }
  if (c.type !== type) return "bad-type";
  const got = fromB64url(c.challenge, 256);
  if (!got || got.length !== challenge.length || !timingSafeEqual(got, challenge)) return "bad-challenge";
  if (c.origin !== origin) return "bad-origin";
  if (c.crossOrigin === true) return "cross-origin";
  return null;
}

function checkFlags(ad: AuthData, origin: string): WebAuthnError | null {
  if (!timingSafeEqual(ad.rpIdHash, sha256(rpIdOf(origin)))) return "bad-rp";
  if (!(ad.flags & FLAG_UP)) return "no-up";
  if (!(ad.flags & FLAG_UV)) return "no-uv";
  return null;
}

export interface RegistrationInput {
  id: unknown;
  attestationObject: unknown;
  clientDataJSON: unknown;
  challenge: Buffer;
  origin: string;
}
export type RegistrationResult =
  | { ok: true; credentialId: string; publicKey: string; signCount: number }
  | { ok: false; error: WebAuthnError };

export function verifyRegistration(i: RegistrationInput): RegistrationResult {
  const att = fromB64url(i.attestationObject, 16 * 1024), cd = fromB64url(i.clientDataJSON, 8 * 1024), id = fromB64url(i.id, 1023);
  if (!att || !cd || !id) return { ok: false, error: "bad-encoding" };
  const e1 = checkClientData(cd, "webauthn.create", i.challenge, i.origin);
  if (e1) return { ok: false, error: e1 };
  let obj: CborValue;
  try { obj = decodeCbor(att, { maxDepth: 6, maxItems: 128, maxLength: 8 * 1024 }); } catch { return { ok: false, error: "bad-auth-data" }; }
  if (!(obj instanceof Map)) return { ok: false, error: "bad-auth-data" };
  const fmt = obj.get("fmt"), stmt = obj.get("attStmt"), authData = obj.get("authData");
  if (fmt !== "none" || !(stmt instanceof Map) || stmt.size !== 0) return { ok: false, error: "bad-fmt" };
  if (!Buffer.isBuffer(authData)) return { ok: false, error: "bad-auth-data" };
  const ad = parseAuthData(authData);
  if (!ad) return { ok: false, error: "bad-auth-data" };
  const e2 = checkFlags(ad, i.origin);
  if (e2) return { ok: false, error: e2 };
  if (!(ad.flags & FLAG_AT) || !ad.credentialId || !ad.coseKey) return { ok: false, error: "no-credential-data" };
  if (!ad.credentialId.equals(id)) return { ok: false, error: "id-mismatch" };
  const k = coseToKey(ad.coseKey);
  if (!k.ok) return { ok: false, error: k.error };
  return { ok: true, credentialId: ad.credentialId.toString("base64url"), publicKey: ad.coseKey.toString("base64url"), signCount: ad.signCount };
}

export interface AssertionInput {
  authenticatorData: unknown;
  clientDataJSON: unknown;
  signature: unknown;
  challenge: Buffer;
  origin: string;
  /** Zapisany klucz COSE (b64url, jak `passkeys[].pub`). */
  publicKey: string;
  prevSignCount: number;
}
export type AssertionResult = { ok: true; signCount: number } | { ok: false; error: WebAuthnError };

export function verifyAssertion(i: AssertionInput): AssertionResult {
  const adBuf = fromB64url(i.authenticatorData, 4096), cd = fromB64url(i.clientDataJSON, 8 * 1024), sig = fromB64url(i.signature, 256);
  if (!adBuf || !cd || !sig) return { ok: false, error: "bad-encoding" };
  const e1 = checkClientData(cd, "webauthn.get", i.challenge, i.origin);
  if (e1) return { ok: false, error: e1 };
  const ad = parseAuthData(adBuf);
  if (!ad) return { ok: false, error: "bad-auth-data" };
  const e2 = checkFlags(ad, i.origin);
  if (e2) return { ok: false, error: e2 };
  const cose = fromB64url(i.publicKey, 512);
  if (!cose) return { ok: false, error: "bad-key" };
  const k = coseToKey(cose);
  if (!k.ok) return { ok: false, error: k.error };
  let good = false;
  try { good = cryptoVerify("sha256", Buffer.concat([adBuf, sha256(cd)]), { key: k.key, dsaEncoding: "der" }, sig); } catch { good = false; }
  if (!good) return { ok: false, error: "bad-signature" };
  // Licznik: 0 i 0 = autentykator bez licznika (passkeye Apple); inaczej musi rosnąć (klon klucza).
  if ((ad.signCount !== 0 || i.prevSignCount !== 0) && ad.signCount <= i.prevSignCount) return { ok: false, error: "counter" };
  return { ok: true, signCount: ad.signCount };
}
