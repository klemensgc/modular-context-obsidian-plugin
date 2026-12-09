/** WP-REMOTE (fala 3): programowy autentykator WebAuthn do testów — authData i clientDataJSON składane ręcznie,
 *  klucz ES256 z `node:crypto`, minimalny koder CBOR. Każde pole da się zepsuć opcją (testy odrzuceń). */
import { createHash, generateKeyPairSync, randomBytes, sign as cryptoSign, type KeyObject } from "node:crypto";

type V = number | Buffer | string | boolean | null | V[] | Map<number | string, V>;

function head(major: number, n: number): Buffer {
  if (n < 24) return Buffer.from([(major << 5) | n]);
  if (n < 0x100) return Buffer.from([(major << 5) | 24, n]);
  if (n < 0x10000) { const b = Buffer.alloc(3); b[0] = (major << 5) | 25; b.writeUInt16BE(n, 1); return b; }
  const b = Buffer.alloc(5); b[0] = (major << 5) | 26; b.writeUInt32BE(n, 1); return b;
}

/** Minimalny koder CBOR (testy). */
export function cborEncode(v: V): Buffer {
  if (v === false) return Buffer.from([0xf4]);
  if (v === true) return Buffer.from([0xf5]);
  if (v === null) return Buffer.from([0xf6]);
  if (typeof v === "number") return v >= 0 ? head(0, v) : head(1, -1 - v);
  if (Buffer.isBuffer(v)) return Buffer.concat([head(2, v.length), v]);
  if (typeof v === "string") { const b = Buffer.from(v, "utf8"); return Buffer.concat([head(3, b.length), b]); }
  if (Array.isArray(v)) return Buffer.concat([head(4, v.length), ...v.map(cborEncode)]);
  const parts: Buffer[] = [head(5, v.size)];
  for (const [k, x] of v) parts.push(cborEncode(k), cborEncode(x));
  return Buffer.concat(parts);
}

export interface AuthOptions {
  type?: string;
  challenge?: string;
  origin?: string;
  rpId?: string;
  flags?: number;
  signCount?: number;
  alg?: number;
  fmt?: string;
  badSignature?: boolean;
  crossOrigin?: boolean;
}

export class SoftAuthenticator {
  readonly credId: Buffer;
  private readonly priv: KeyObject;
  readonly x: Buffer;
  readonly y: Buffer;
  signCount = 0;

  constructor(credId: Buffer = randomBytes(20)) {
    this.credId = credId;
    const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
    this.priv = privateKey;
    const jwk = publicKey.export({ format: "jwk" }) as { x: string; y: string };
    this.x = Buffer.from(jwk.x, "base64url");
    this.y = Buffer.from(jwk.y, "base64url");
  }

  get id(): string { return this.credId.toString("base64url"); }

  cose(alg = -7): Buffer {
    return cborEncode(new Map<number, V>([[1, 2], [3, alg], [-1, 1], [-2, this.x], [-3, this.y]]));
  }

  private authData(o: AuthOptions, rpId: string, withCred: boolean): Buffer {
    const flags = o.flags ?? (0x01 | 0x04 | (withCred ? 0x40 : 0));
    const cnt = Buffer.alloc(4);
    cnt.writeUInt32BE(o.signCount ?? this.signCount);
    const base = Buffer.concat([createHash("sha256").update(rpId).digest(), Buffer.from([flags]), cnt]);
    if (!withCred) return base;
    const len = Buffer.alloc(2);
    len.writeUInt16BE(this.credId.length);
    return Buffer.concat([base, Buffer.alloc(16), len, this.credId, this.cose(o.alg ?? -7)]);
  }

  private clientData(type: string, challenge: string, origin: string, crossOrigin?: boolean): Buffer {
    return Buffer.from(JSON.stringify({ type, challenge, origin, ...(crossOrigin ? { crossOrigin: true } : {}) }), "utf8");
  }

  /** Odpowiedź `navigator.credentials.create` (attestation "none"). */
  register(challenge: string, origin: string, o: AuthOptions = {}): { id: string; attestationObject: string; clientDataJSON: string } {
    const rpId = o.rpId ?? new URL(origin).hostname;
    const cd = this.clientData(o.type ?? "webauthn.create", o.challenge ?? challenge, o.origin ?? origin, o.crossOrigin);
    const att = cborEncode(new Map<string, V>([["fmt", o.fmt ?? "none"], ["attStmt", new Map()], ["authData", this.authData(o, rpId, true)]]));
    return { id: this.id, attestationObject: att.toString("base64url"), clientDataJSON: cd.toString("base64url") };
  }

  /** Odpowiedź `navigator.credentials.get`. */
  assert(challenge: string, origin: string, o: AuthOptions = {}): { id: string; authenticatorData: string; clientDataJSON: string; signature: string } {
    const rpId = o.rpId ?? new URL(origin).hostname;
    const cd = this.clientData(o.type ?? "webauthn.get", o.challenge ?? challenge, o.origin ?? origin, o.crossOrigin);
    const ad = this.authData(o, rpId, false);
    const data = Buffer.concat([ad, createHash("sha256").update(cd).digest()]);
    let sig = cryptoSign("sha256", data, this.priv); // DER
    if (o.badSignature) { sig = Buffer.from(sig); sig[sig.length - 1] ^= 1; }
    return { id: this.id, authenticatorData: ad.toString("base64url"), clientDataJSON: cd.toString("base64url"), signature: sig.toString("base64url") };
  }
}
