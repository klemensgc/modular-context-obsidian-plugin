/** Pieczęć wartości w drodze aplikacja → `mo` (kontrakt.md §6): X25519 → HKDF-SHA256 → AES-256-GCM,
 *  dane dodatkowe = useId. `mo` tylko otwiera; `sealForTest` istnieje dla atrapy usługi i wektorów
 *  zgodności (strona Swift w aplikacji robi to samo przez CryptoKit). */
import { createCipheriv, createDecipheriv, createPrivateKey, createPublicKey, diffieHellman,
  generateKeyPairSync, hkdfSync, KeyObject, randomBytes } from "node:crypto";

export const INFO = "modularos/secrets/use/v1";

export class SealError extends Error {}

export function b64u(buf: Uint8Array): string {
  return Buffer.from(buf).toString("base64url");
}

export function fromB64u(s: string): Buffer {
  if (typeof s !== "string" || !/^[A-Za-z0-9_-]*$/.test(s)) throw new SealError("bad base64url");
  return Buffer.from(s, "base64url");
}

export interface KeyPair { privateKey: KeyObject; pub: Buffer }

function rawPublic(key: KeyObject): Buffer {
  const jwk = key.export({ format: "jwk" }) as { x?: string };
  if (!jwk.x) throw new SealError("no public key");
  return fromB64u(jwk.x);
}

export function newKeyPair(): KeyPair {
  const { privateKey, publicKey } = generateKeyPairSync("x25519");
  return { privateKey, pub: rawPublic(publicKey) };
}

/** Para z ustalonego klucza prywatnego (tylko wektory testowe). */
export function keyPairFromPrivate(d: Buffer): KeyPair {
  if (d.length !== 32) throw new SealError("private key must be 32 bytes");
  const pkcs8 = Buffer.concat([Buffer.from("302e020100300506032b656e04220420", "hex"), d]);
  const privateKey = createPrivateKey({ key: pkcs8, format: "der", type: "pkcs8" });
  return { privateKey, pub: rawPublic(createPublicKey(privateKey)) };
}

function publicKeyObject(raw: Buffer): KeyObject {
  if (raw.length !== 32) throw new SealError("public key must be 32 bytes");
  return createPublicKey({ key: { kty: "OKP", crv: "X25519", x: b64u(raw) }, format: "jwk" });
}

function deriveKey(priv: KeyObject, peerPub: Buffer, salt: Buffer): Buffer {
  const shared = diffieHellman({ privateKey: priv, publicKey: publicKeyObject(peerPub) });
  if (shared.every((b) => b === 0)) throw new SealError("all-zero shared secret");
  return Buffer.from(hkdfSync("sha256", shared, salt, Buffer.from(INFO, "utf8"), 32));
}

export interface Sealed { epk: string; nonce: string; box: string }

/** Otwiera pieczęć: zwraca tablicę wartości w kolejności `items`. Każdy błąd = SealError. */
export function openSeal(own: KeyPair, sealed: Sealed, useId: string): string[] {
  let plain: Buffer | null = null;
  try {
    const epk = fromB64u(sealed.epk);
    const nonce = fromB64u(sealed.nonce);
    const box = fromB64u(sealed.box);
    if (nonce.length !== 12 || box.length < 16) throw new SealError("bad sizes");
    const key = deriveKey(own.privateKey, epk, Buffer.concat([own.pub, epk]));
    const d = createDecipheriv("aes-256-gcm", key, nonce);
    d.setAAD(Buffer.from(useId, "utf8"));
    d.setAuthTag(box.subarray(box.length - 16));
    plain = Buffer.concat([d.update(box.subarray(0, box.length - 16)), d.final()]);
    key.fill(0);
    const parsed = JSON.parse(plain.toString("utf8")) as { v?: number; values?: unknown };
    if (parsed.v !== 1 || !Array.isArray(parsed.values) || !parsed.values.every((v) => typeof v === "string")) {
      throw new SealError("bad plaintext");
    }
    return parsed.values as string[];
  } catch (error) {
    throw error instanceof SealError ? error : new SealError("open failed");
  } finally {
    plain?.fill(0);
  }
}

/** Strona aplikacji — wyłącznie testy i wektory. `ephemeral`/`nonce` podane = wynik deterministyczny. */
export function sealForTest(recipientPub: Buffer, values: string[], useId: string,
  opts: { ephemeral?: KeyPair; nonce?: Buffer } = {}): Sealed {
  const eph = opts.ephemeral ?? newKeyPair();
  const nonce = opts.nonce ?? randomBytes(12);
  const key = deriveKey(eph.privateKey, recipientPub, Buffer.concat([recipientPub, eph.pub]));
  const c = createCipheriv("aes-256-gcm", key, nonce);
  c.setAAD(Buffer.from(useId, "utf8"));
  const body = Buffer.concat([c.update(Buffer.from(JSON.stringify({ v: 1, values }), "utf8")), c.final(), c.getAuthTag()]);
  return { epk: b64u(eph.pub), nonce: b64u(nonce), box: b64u(body) };
}
