/** Multiplayer: the installation key (P-256, compatible with the Secure Enclave) behind the `Signer` interface.
 *
 *  The real service (`dockd`) gets the key from the app: it lives in the app's keychain and arrives in memory with the
 *  supervisor frame `multiplayer.key` (`signerFromJwk`); it is never written to disk. The file `identity.json`
 *  (`loadFileSigner`) is left only for cores built directly in tests (`keyPolicy: "file-ok"`); an old file found by
 *  the real service is removed, never imported (`retireIdentityFile`). */
import { createPrivateKey, generateKeyPairSync, sign as cryptoSign, type KeyObject } from "node:crypto";
import { lstat, unlink } from "node:fs/promises";
import { join } from "node:path";
import { b64urlBytes, sanitizeJwkP256, type JwkP256 } from "../remote/state-schema";
import { pendingWords } from "../remote/words";
import { FILES } from "./constants";
import { ensurePrivateDir, readJsonFile, writeJsonAtomic } from "./fsx";
import { jwkThumbprint } from "./signature";

export interface Signer {
  /** Public part only. */
  publicJwk(): JwkP256;
  /** RFC 7638 thumbprint. */
  keyId(): string;
  /** ECDSA P-256 / SHA-256, IEEE P1363 (r||s, 64 bytes). */
  sign(data: Uint8Array): Promise<Uint8Array>;
}

/** Comparison code shown to both people for a key (same word list as the phone pairing). */
export function keyWords(jwk: Pick<JwkP256, "x" | "y">): string {
  return pendingWords(`mp:${jwkThumbprint(jwk)}`, jwk);
}

export class KeySigner implements Signer {
  private readonly pub: JwkP256;
  private readonly id: string;
  constructor(private readonly priv: KeyObject) {
    const j = priv.export({ format: "jwk" }) as { x: string; y: string };
    this.pub = { kty: "EC", crv: "P-256", x: j.x, y: j.y };
    this.id = jwkThumbprint(this.pub);
  }
  static generate(): KeySigner {
    return new KeySigner(generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey);
  }
  publicJwk(): JwkP256 { return { ...this.pub }; }
  keyId(): string { return this.id; }
  async sign(data: Uint8Array): Promise<Uint8Array> {
    return cryptoSign("sha256", data, { key: this.priv, dsaEncoding: "ieee-p1363" });
  }
  /** Private JWK (only the file implementation persists it). */
  exportPrivate(): Record<string, string> { return this.priv.export({ format: "jwk" }) as Record<string, string>; }
}

/** Loads `identity.json` or creates it on first use. */
export async function loadFileSigner(dir: string, now: () => number = Date.now): Promise<KeySigner> {
  await ensurePrivateDir(dir);
  const path = join(dir, FILES.identity);
  const raw = await readJsonFile(path, now) as { v?: number; jwk?: Record<string, unknown> } | null;
  if (raw && raw.v === 1 && raw.jwk && typeof raw.jwk.d === "string" && sanitizeJwkP256({ kty: raw.jwk.kty, crv: raw.jwk.crv, x: raw.jwk.x, y: raw.jwk.y })) {
    try { return new KeySigner(createPrivateKey({ key: { ...raw.jwk } as never, format: "jwk" })); } catch { /* fall through: new key */ }
  }
  const s = KeySigner.generate();
  await writeJsonAtomic(path, { v: 1, jwk: s.exportPrivate(), createdAt: now() });
  return s;
}

/** A private P-256 JWK from the app → signer, or null. Exactly `{kty:"EC", crv:"P-256", x, y, d}`, each coordinate
 *  32 bytes of base64url, and `x`/`y` must be the public part of `d`. The value is never logged or stored. */
export function signerFromJwk(v: unknown): KeySigner | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const j = v as Record<string, unknown>;
  const keys = Object.keys(j);
  if (keys.length !== 5 || !["kty", "crv", "x", "y", "d"].every((k) => keys.includes(k))) return null;
  if (j.kty !== "EC" || j.crv !== "P-256") return null;
  if (!b64urlBytes(j.x, 32) || !b64urlBytes(j.y, 32) || !b64urlBytes(j.d, 32)) return null;
  let s: KeySigner;
  try { s = new KeySigner(createPrivateKey({ key: { kty: "EC", crv: "P-256", x: j.x, y: j.y, d: j.d } as never, format: "jwk" })); } catch { return null; }
  const pub = s.publicJwk();
  return pub.x === j.x && pub.y === j.y ? s : null;
}

export type RetireOutcome = "none" | "file" | "symlink" | "kept" | "failed";

/** Removes an old `identity.json` without following links: a plain file is removed, a symbolic link is removed as a
 *  link (its target stays untouched), anything else stays (`kept`). A failed removal is reported, never thrown. */
export async function retireIdentityFile(dir: string): Promise<RetireOutcome> {
  const path = join(dir, FILES.identity);
  let st;
  try { st = await lstat(path); } catch (e) { return (e as NodeJS.ErrnoException).code === "ENOENT" ? "none" : "failed"; }
  const kind: RetireOutcome = st.isSymbolicLink() ? "symlink" : st.isFile() ? "file" : "kept";
  if (kind === "kept") return kind;
  try { await unlink(path); return kind; } catch { return "failed"; }
}
