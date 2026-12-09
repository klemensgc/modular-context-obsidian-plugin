/** Multiplayer: HTTP Message Signatures (RFC 9421) with a P-256 key (ecdsa-p256-sha256, r||s), pure functions.
 *
 *  Request: one label `mo`, components exactly `REQUEST_COMPONENTS`, parameters created, expires (≤ created + 300),
 *  nonce, keyid (RFC 7638 thumbprint), alg, tag. Response: `@status` + content-digest, tag for responses and
 *  `req-nonce` = nonce of the request it answers. Only the subset of the RFC that this protocol uses is parsed;
 *  anything else is rejected. */
import { createHash } from "node:crypto";
import { verifyP256 } from "../remote/envelope";
import type { JwkP256 } from "../remote/state-schema";
import {
  CLOCK_SKEW_S, REQUEST_COMPONENTS, RESPONSE_COMPONENTS, SIG_ALG, SIG_LABEL, SIG_MAX_LIFETIME_S, SIG_TAG_REQUEST, SIG_TAG_RESPONSE,
} from "./constants";

export const sha256 = (b: Buffer | string): Buffer => createHash("sha256").update(b).digest();
export const sha256hex = (b: Buffer | string): string => createHash("sha256").update(b).digest("hex");
export const b64url = (b: Buffer): string => b.toString("base64url");

/** `sha-256=:<base64>:` (RFC 9530). */
export function contentDigest(body: Buffer | string): string {
  return `sha-256=:${sha256(typeof body === "string" ? Buffer.from(body, "utf8") : body).toString("base64")}:`;
}

/** RFC 7638 thumbprint of a P-256 public key. */
export function jwkThumbprint(jwk: Pick<JwkP256, "x" | "y">): string {
  return b64url(sha256(`{"crv":"P-256","kty":"EC","x":"${jwk.x}","y":"${jwk.y}"}`));
}

export interface SigParams {
  created: number;
  expires?: number;
  nonce?: string;
  keyid: string;
  alg: string;
  tag: string;
  reqNonce?: string;
}

const NONCE_RE = /^[A-Za-z0-9_-]{16,64}$/;
const KEYID_RE = /^[A-Za-z0-9_-]{43}$/;

export function serializeParams(components: readonly string[], p: SigParams): string {
  let s = `(${components.map((c) => `"${c}"`).join(" ")});created=${p.created}`;
  if (p.expires !== undefined) s += `;expires=${p.expires}`;
  if (p.nonce !== undefined) s += `;nonce="${p.nonce}"`;
  s += `;keyid="${p.keyid}";alg="${p.alg}";tag="${p.tag}"`;
  if (p.reqNonce !== undefined) s += `;req-nonce="${p.reqNonce}"`;
  return s;
}

/** Signature base (RFC 9421 §2.5): one line per component, then `"@signature-params"`. */
export function signatureBase(components: readonly string[], values: Readonly<Record<string, string>>, paramsStr: string): string {
  const lines = components.map((c) => {
    const v = values[c];
    if (typeof v !== "string" || /[\r\n]/.test(v)) throw new Error("bad component");
    return `"${c}": ${v}`;
  });
  lines.push(`"@signature-params": ${paramsStr}`);
  return lines.join("\n");
}

export interface ParsedSignature { components: string[]; params: SigParams; paramsStr: string; signature: Buffer }

/** Parses `Signature-Input` and `Signature` with exactly one label `mo`; null = malformed. */
export function parseSignatureHeaders(input: unknown, sig: unknown): ParsedSignature | null {
  if (typeof input !== "string" || typeof sig !== "string" || input.length > 1024 || sig.length > 256) return null;
  const pre = `${SIG_LABEL}=`;
  if (!input.startsWith(pre) || !sig.startsWith(pre)) return null;
  const paramsStr = input.slice(pre.length);
  const m = /^\(((?:"[a-z0-9@-]{1,32}"(?: "[a-z0-9@-]{1,32}")*)?)\)((?:;[a-z-]{1,16}=(?:"[A-Za-z0-9_.-]{0,64}"|\d{1,12}))*)$/.exec(paramsStr);
  if (!m) return null;
  const components = m[1] ? m[1].split(" ").map((c) => c.slice(1, -1)) : [];
  const params: Record<string, string | number> = {};
  for (const part of m[2].split(";").slice(1)) {
    const eq = part.indexOf("=");
    const k = part.slice(0, eq);
    const raw = part.slice(eq + 1);
    if (k in params) return null;
    params[k] = raw.startsWith("\"") ? raw.slice(1, -1) : Number(raw);
  }
  const allowed = new Set(["created", "expires", "nonce", "keyid", "alg", "tag", "req-nonce"]);
  for (const k of Object.keys(params)) if (!allowed.has(k)) return null;
  if (typeof params.created !== "number" || typeof params.keyid !== "string" || typeof params.alg !== "string" || typeof params.tag !== "string") return null;
  if (params.expires !== undefined && typeof params.expires !== "number") return null;
  if (params.nonce !== undefined && typeof params.nonce !== "string") return null;
  if (params["req-nonce"] !== undefined && typeof params["req-nonce"] !== "string") return null;
  const sm = /^:([A-Za-z0-9+/]{86}==):$/.exec(sig.slice(pre.length));
  if (!sm) return null;
  const signature = Buffer.from(sm[1], "base64");
  if (signature.length !== 64) return null;
  return {
    components, paramsStr, signature,
    params: {
      created: params.created, keyid: params.keyid, alg: params.alg, tag: params.tag,
      ...(params.expires !== undefined ? { expires: params.expires as number } : {}),
      ...(params.nonce !== undefined ? { nonce: params.nonce as string } : {}),
      ...(params["req-nonce"] !== undefined ? { reqNonce: params["req-nonce"] as string } : {}),
    },
  };
}

export interface RequestParts {
  method: string;
  /** Host and port of the recipient address (binds the signature to that Mac). */
  authority: string;
  path: string;
  /** `?a=b` or `?` when empty (RFC 9421 §2.2.7). */
  query: string;
  body: Buffer;
  a2aVersion: string;
  extensions: string;
}

export function requestValues(r: RequestParts): Record<string, string> {
  return {
    "@method": r.method.toUpperCase(), "@authority": r.authority.toLowerCase(), "@path": r.path, "@query": r.query || "?",
    "content-digest": contentDigest(r.body), "a2a-version": r.a2aVersion, "a2a-extensions": r.extensions,
  };
}

export interface SignerLike { keyId(): string; sign(data: Uint8Array): Promise<Uint8Array> }

/** Headers for a signed request. */
export async function signRequest(signer: SignerLike, r: RequestParts, opts: { now: number; nonce: string; lifetimeS?: number }): Promise<Record<string, string>> {
  const created = Math.floor(opts.now / 1000);
  const params: SigParams = { created, expires: created + Math.min(opts.lifetimeS ?? SIG_MAX_LIFETIME_S, SIG_MAX_LIFETIME_S), nonce: opts.nonce, keyid: signer.keyId(), alg: SIG_ALG, tag: SIG_TAG_REQUEST };
  const paramsStr = serializeParams(REQUEST_COMPONENTS, params);
  const values = requestValues(r);
  const base = signatureBase(REQUEST_COMPONENTS, values, paramsStr);
  const sig = Buffer.from(await signer.sign(Buffer.from(base, "utf8")));
  return {
    "content-digest": values["content-digest"],
    "a2a-version": r.a2aVersion,
    "a2a-extensions": r.extensions,
    "signature-input": `${SIG_LABEL}=${paramsStr}`,
    "signature": `${SIG_LABEL}=:${sig.toString("base64")}:`,
  };
}

export type VerifyFailure = "malformed" | "components" | "alg" | "lifetime" | "clock" | "digest" | "signature" | "replay";

/** Checks everything that does not need the key: shape, components, alg and tag, lifetime, clock. */
export function precheckRequest(p: ParsedSignature | null, nowMs: number): { ok: true } | { ok: false; why: VerifyFailure } {
  if (!p) return { ok: false, why: "malformed" };
  if (p.components.length !== REQUEST_COMPONENTS.length || p.components.some((c, i) => c !== REQUEST_COMPONENTS[i])) return { ok: false, why: "components" };
  if (p.params.alg !== SIG_ALG || p.params.tag !== SIG_TAG_REQUEST || p.params.reqNonce !== undefined) return { ok: false, why: "alg" };
  if (!KEYID_RE.test(p.params.keyid) || !p.params.nonce || !NONCE_RE.test(p.params.nonce)) return { ok: false, why: "malformed" };
  const { created, expires } = p.params;
  if (expires === undefined || expires < created || expires - created > SIG_MAX_LIFETIME_S) return { ok: false, why: "lifetime" };
  const now = nowMs / 1000;
  if (Math.abs(now - created) > CLOCK_SKEW_S || now > expires + CLOCK_SKEW_S) return { ok: false, why: "clock" };
  return { ok: true };
}

/** Full request check with the pinned key; the nonce check is the caller's (it needs storage). */
export function verifyRequest(p: ParsedSignature | null, r: RequestParts, headers: { contentDigest: unknown }, key: JwkP256, nowMs: number):
  { ok: true; nonce: string; expires: number } | { ok: false; why: VerifyFailure } {
  const pre = precheckRequest(p, nowMs);
  if (!pre.ok) return pre;
  const parsed = p!;
  const values = requestValues(r);
  if (headers.contentDigest !== values["content-digest"]) return { ok: false, why: "digest" };
  let base: string;
  try { base = signatureBase(REQUEST_COMPONENTS, values, parsed.paramsStr); } catch { return { ok: false, why: "malformed" }; }
  if (!verifyP256(key, base, b64url(parsed.signature))) return { ok: false, why: "signature" };
  return { ok: true, nonce: parsed.params.nonce!, expires: parsed.params.expires! };
}

/** Response headers signed by the recipient key and bound to the request nonce. */
export async function signResponse(signer: SignerLike, status: number, body: Buffer, reqNonce: string, now: number): Promise<Record<string, string>> {
  const params: SigParams = { created: Math.floor(now / 1000), keyid: signer.keyId(), alg: SIG_ALG, tag: SIG_TAG_RESPONSE, reqNonce };
  const paramsStr = serializeParams(RESPONSE_COMPONENTS, params);
  const values = { "@status": String(status), "content-digest": contentDigest(body) };
  const base = signatureBase(RESPONSE_COMPONENTS, values, paramsStr);
  const sig = Buffer.from(await signer.sign(Buffer.from(base, "utf8")));
  return { "content-digest": values["content-digest"], "signature-input": `${SIG_LABEL}=${paramsStr}`, "signature": `${SIG_LABEL}=:${sig.toString("base64")}:` };
}

/** Response check: pinned key, own nonce, digest of the bytes actually received, clock. */
export function verifyResponse(headers: { signatureInput: unknown; signature: unknown; contentDigest: unknown }, status: number, body: Buffer,
  key: JwkP256, reqNonce: string, nowMs: number): boolean {
  const p = parseSignatureHeaders(headers.signatureInput, headers.signature);
  if (!p) return false;
  if (p.components.length !== RESPONSE_COMPONENTS.length || p.components.some((c, i) => c !== RESPONSE_COMPONENTS[i])) return false;
  if (p.params.alg !== SIG_ALG || p.params.tag !== SIG_TAG_RESPONSE || p.params.reqNonce !== reqNonce) return false;
  if (p.params.keyid !== jwkThumbprint(key)) return false;
  if (Math.abs(nowMs / 1000 - p.params.created) > CLOCK_SKEW_S + SIG_MAX_LIFETIME_S) return false;
  const digest = contentDigest(body);
  if (headers.contentDigest !== digest) return false;
  let base: string;
  try { base = signatureBase(RESPONSE_COMPONENTS, { "@status": String(status), "content-digest": digest }, p.paramsStr); } catch { return false; }
  return verifyP256(key, base, b64url(p.signature));
}
