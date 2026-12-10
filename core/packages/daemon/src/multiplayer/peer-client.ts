/** Multiplayer: outgoing client. Every request is signed with the installation key (RFC 9421) and every 2xx answer
 *  must carry a valid signature of the recipient's pinned key bound to our nonce — otherwise it counts as a network
 *  error (retry), never as a state. Uses node:http(s) directly, so `Host` is always the peer address authority and
 *  tests can route the connection to a local stand-in for `tailscale serve`.
 *
 *  Own client instead of the SDK `RestTransport`: the request bytes must be exactly what is signed and the
 *  response bytes exactly what is verified; payloads still go through the SDK's protojson (`Task.fromJSON`). */
import { randomBytes } from "node:crypto";
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";
import type { JwkP256 } from "../remote/state-schema";
import {
  A2A_BASE_PATH, A2A_VERSION, BYE_TIMEOUT_MS, CARD_PATH, CLIENT_TIMEOUT_MS, EXT_MP, EXT_OWN, EXT_SIG, KEY_PATH, MP_PROTOCOL, MP_PROTOCOL_MIN, OWN_AGENTS_PATH, OWN_PEER_TIMEOUT_MS, OWN_REVOKE_PATH,
  PAIR_ACCEPT_PATH, PAIR_BYE_PATH, PAIR_INTENT_HEADER, PAIR_INTENT_REPAIR, PAIR_PATH, PEER_BODY_MAX, PROTOCOL_HEADER, PROTOCOL_MIN_HEADER,
} from "./constants";
import { authorityOf, protocolFromHeader, protocolMinFromHeader } from "./schema";
import { jwkThumbprint, signRequest, verifyResponse } from "./signature";
import { sanitizeJwkP256 } from "../remote/state-schema";
import type { Signer } from "./signer";

export const EXTENSIONS_HEADER_VALUE = `${EXT_MP}, ${EXT_SIG}`;
/** Stage 1c: an own-prompt activates the own-control extension too. */
export const OWN_EXTENSIONS_HEADER_VALUE = `${EXT_MP}, ${EXT_SIG}, ${EXT_OWN}`;

export interface ConnectTarget { protocol: "http:" | "https:"; host: string; port: number }

export interface PeerClientDeps {
  signer: Signer;
  now?: () => number;
  /** Where to connect for an address (tests: a local stand-in for `tailscale serve`). Default: the address itself. */
  connect?: (address: string) => ConnectTarget;
  timeoutMs?: number;
}

/** What an answer said about the other Mac's protocol (unsigned headers; a hint only): `protocol` 1 = no header (every
 *  build up to 2.6.1), `protocolMin` null = not said. Absent on results without an answer (no connection, time-out). */
export interface PeerProtocol { protocol?: number; protocolMin?: number | null }

export type PeerResult =
  | ({ kind: "ok"; status: number; json: unknown } & PeerProtocol)
  /** Answer with a valid signature but an error status (A2A error body or our `{error}`). */
  | ({ kind: "error"; status: number; json: unknown; verified: true } & PeerProtocol)
  /** Refusal before the recipient could verify us (401/403/404/413/415/429): unsigned, a hint only. */
  | ({ kind: "refused"; status: number; error: string | null } & PeerProtocol)
  /** No connection was made, so nothing reached the other side: `connect` = the connection was refused (the address
   *  answers, nothing takes the port: the app or its entrance is closed); `unreachable` = the address did not answer
   *  (asleep, off the network, unknown name, or no connection within the time limit). `bad-gateway`: an unsigned 502
   *  from the proxy in front of the other service, which could not reach it (the Mac is awake, the service does not
   *  listen). Every other reason may follow a request the other side already took (see `mayHaveReached`). */
  | ({ kind: "network"; why: NetworkWhy; /** The HTTP status when an answer came (unsigned, badly signed, unreadable, 5xx). */ status?: number } & PeerProtocol);

/** Etap 5: what `GET key` at an address said. `proven` = the answer is signed by the key it names, bound to our nonce,
 *  and names that same address; `absent` = 404 (a build before etap 5, or not modularOS); `failed` = no answer, a bad
 *  or unsigned answer, another address, or anything else (a class only, never the answer's content). */
export type KeyProof =
  | { kind: "proven"; keyId: string; key: JwkP256 }
  | { kind: "absent" }
  | { kind: "failed"; why: string };

export type NetworkWhy = "connect" | "unreachable" | "bad-gateway" | "timeout" | "dropped" | "unsigned" | "bad-signature" | "too-large" | "bad-json" | "server";

/** Reasons that say nothing left this Mac (no connection, or the proxy there could not reach the service). */
const NOT_REACHED: ReadonlySet<string> = new Set(["connect", "unreachable", "bad-gateway"]);

/** A result that does not say whether the other side took the request: the connection was made, but the answer was
 *  lost, cut, unsigned or unreadable. A request sent that way may exist there without this side knowing its id. */
export function mayHaveReached(r: PeerResult): boolean {
  return r.kind === "network" && !NOT_REACHED.has(r.why);
}

/** Error codes of a socket that never connected and that mean the connection was refused (the address answered). */
const REFUSED_CODES: ReadonlySet<string> = new Set(["ECONNREFUSED", "ECONNRESET", "EPIPE"]);

/** Why a request failed before its connection was made: refused (`connect`) or the address did not answer
 *  (`unreachable`: ETIMEDOUT, EHOSTUNREACH, ENETUNREACH, ENOTFOUND, EAI_AGAIN and anything else unknown). */
export function connectFailure(code: unknown): "connect" | "unreachable" {
  return typeof code === "string" && REFUSED_CODES.has(code) ? "connect" : "unreachable";
}

export class PeerClient {
  private readonly now: () => number;
  constructor(private readonly d: PeerClientDeps) { this.now = d.now ?? Date.now; }
  /** Limit of the calls a local route waits on (`ownAgents`, `ownRevoke`): never longer than OWN_PEER_TIMEOUT_MS. */
  private get ownTimeoutMs(): number { return Math.min(this.d.timeoutMs ?? CLIENT_TIMEOUT_MS, OWN_PEER_TIMEOUT_MS); }

  send(address: string, key: JwkP256, body: unknown, opts: { own?: boolean } = {}): Promise<PeerResult> {
    return this.call(address, key, "POST", `${A2A_BASE_PATH}/message:send`, "", body, opts.own ? OWN_EXTENSIONS_HEADER_VALUE : EXTENSIONS_HEADER_VALUE);
  }
  /** Stage 1c: agents of another Mac of ours (no content). A local route waits on it, so it has the short limit
   *  OWN_PEER_TIMEOUT_MS (see PEER_WAIT_ROUTES). */
  ownAgents(address: string, key: JwkP256): Promise<PeerResult> {
    return this.call(address, key, "GET", OWN_AGENTS_PATH, "", undefined, EXTENSIONS_HEADER_VALUE, this.ownTimeoutMs);
  }
  /** Stage 1c: ask the other Mac to drop the role `own` it gave us (lowering trust); the short limit as `ownAgents`. */
  ownRevoke(address: string, key: JwkP256): Promise<PeerResult> {
    return this.call(address, key, "POST", OWN_REVOKE_PATH, "", {}, EXTENSIONS_HEADER_VALUE, this.ownTimeoutMs);
  }
  get(address: string, key: JwkP256, remoteId: string): Promise<PeerResult> {
    return this.call(address, key, "GET", `${A2A_BASE_PATH}/tasks/${encodeURIComponent(remoteId)}`, "", undefined);
  }
  /** `timeoutMs` shortens the wait (never lengthens it past the client's own limit). */
  list(address: string, key: JwkP256, query = "", opts: { timeoutMs?: number } = {}): Promise<PeerResult> {
    return this.call(address, key, "GET", `${A2A_BASE_PATH}/tasks`, query, undefined, undefined, this.limit(opts.timeoutMs));
  }
  cancel(address: string, key: JwkP256, remoteId: string): Promise<PeerResult> {
    return this.call(address, key, "POST", `${A2A_BASE_PATH}/tasks/${encodeURIComponent(remoteId)}:cancel`, "", {});
  }
  /** Invite: the recipient key is not known yet, so the answer cannot be verified (it changes no state here).
   *  Etap 1: a pair that keeps its key asks again with the pinned `key` (its answer is verified with it); `repair`
   *  adds the unsigned header `modularos-pair-intent: repair` (an automatic repair; an older Mac ignores it), and
   *  `timeoutMs` shortens the wait (a local route waits on it). The body keeps exactly the keys of an invite. */
  pair(address: string, body: unknown, opts: { key?: JwkP256 | null; repair?: boolean; timeoutMs?: number } = {}): Promise<PeerResult> {
    return this.call(address, opts.key ?? null, "POST", PAIR_PATH, "", body, EXTENSIONS_HEADER_VALUE, opts.timeoutMs ?? this.d.timeoutMs ?? CLIENT_TIMEOUT_MS,
      opts.repair ? { [PAIR_INTENT_HEADER]: PAIR_INTENT_REPAIR } : undefined);
  }
  /** Etap 1: tells the other Mac this one removed the pair (`pair/bye`, body `{ v: 1 }`), with the short limit
   *  BYE_TIMEOUT_MS (Remove never waits on it). `key`: the pair's pinned key, which verifies a 200. */
  bye(address: string, key: JwkP256): Promise<PeerResult> {
    return this.call(address, key, "POST", PAIR_BYE_PATH, "", { v: 1 }, EXTENSIONS_HEADER_VALUE, Math.min(this.d.timeoutMs ?? CLIENT_TIMEOUT_MS, BYE_TIMEOUT_MS));
  }
  /** Etap 5: proof that whoever answers at `address` holds the key it shows (`KeyProof`). The answer is verified with
   *  the key from its own body, which must hash to the key id it names; the address in it must be this address. */
  async proveKey(address: string, timeoutMs: number): Promise<KeyProof> {
    const p = await this.prepare(address, "GET", KEY_PATH, "", undefined);
    const res = await rawRequest(p.target, "GET", p.path, p.headers, p.bytes, this.limit(timeoutMs));
    if ("why" in res) return { kind: "failed", why: res.why };
    if (res.status === 404) return { kind: "absent" };
    if (res.status !== 200) return { kind: "failed", why: `status-${res.status}` };
    let json: unknown;
    try { json = JSON.parse(res.body.toString("utf8")); } catch { return { kind: "failed", why: "bad-json" }; }
    const o = json && typeof json === "object" && !Array.isArray(json) ? json as Record<string, unknown> : null;
    const key = o ? sanitizeJwkP256(o.key) : null;
    if (!o || o.v !== 1 || !key || typeof o.keyId !== "string" || jwkThumbprint(key) !== o.keyId) return { kind: "failed", why: "bad-shape" };
    if (o.address !== address) return { kind: "failed", why: "other-address" };
    const ok = verifyResponse({ signatureInput: res.headers["signature-input"], signature: res.headers["signature"], contentDigest: res.headers["content-digest"] },
      res.status, res.body, key, p.nonce, this.now());
    return ok ? { kind: "proven", keyId: o.keyId, key } : { kind: "failed", why: "bad-signature" };
  }
  /** Etap 5: does the address answer as modularOS Multiplayer (its agent card, any build)? Unsigned; a hint for the
   *  list of Macs only ("needs an update"), never trust. */
  async probeCard(address: string, timeoutMs: number): Promise<boolean> {
    const p = await this.prepare(address, "GET", CARD_PATH, "", undefined);
    const res = await rawRequest(p.target, "GET", p.path, p.headers, p.bytes, this.limit(timeoutMs));
    if ("why" in res || res.status !== 200) return false;
    try {
      const card = JSON.parse(res.body.toString("utf8")) as { name?: unknown };
      return card?.name === "modularOS Multiplayer";
    } catch { return false; }
  }
  pairAccept(address: string, key: JwkP256, body: unknown, opts: { timeoutMs?: number } = {}): Promise<PeerResult> {
    return this.call(address, key, "POST", PAIR_ACCEPT_PATH, "", body, undefined, this.limit(opts.timeoutMs));
  }
  private limit(ms: number | undefined): number {
    const own = this.d.timeoutMs ?? CLIENT_TIMEOUT_MS;
    return ms === undefined ? own : Math.min(own, ms);
  }

  /** A signed request ready to send (also used by the live view client, which reads the answer as a stream). */
  async prepare(address: string, method: "GET" | "POST", path: string, query: string, body: unknown, accept = "application/a2a+json",
    extensions = EXTENSIONS_HEADER_VALUE, extra?: Record<string, string>): Promise<PreparedRequest> {
    const authority = authorityOf(address);
    const bytes = body === undefined ? Buffer.alloc(0) : Buffer.from(JSON.stringify(body), "utf8");
    const nonce = randomBytes(16).toString("base64url");
    const sig = await signRequest(this.d.signer, { method, authority, path, query: query ? `?${query}` : "?", body: bytes, a2aVersion: A2A_VERSION,
      extensions }, { now: this.now(), nonce });
    const target = this.d.connect ? this.d.connect(address) : defaultTarget(address);
    // The protocol headers are not signed (never in REQUEST_COMPONENTS): an older entrance ignores them and the
    // signature base of every request stays byte for byte what it was.
    const headers: Record<string, string | number> = { host: authority, accept, ...sig, "content-length": bytes.length,
      [PROTOCOL_HEADER]: String(MP_PROTOCOL), [PROTOCOL_MIN_HEADER]: String(MP_PROTOCOL_MIN), ...(extra ?? {}) };
    if (method === "POST") headers["content-type"] = "application/a2a+json";
    return { target, method, path: path + (query ? `?${query}` : ""), headers, bytes, nonce };
  }

  /** Reads a buffered (non-stream) answer to a prepared request: signature check as for every call. */
  judge(key: JwkP256 | null, nonce: string, res: RawResponse): PeerResult {
    const verified = key !== null && verifyResponse({ signatureInput: res.headers["signature-input"], signature: res.headers["signature"],
      contentDigest: res.headers["content-digest"] }, res.status, res.body, key, nonce, this.now());
    let json: unknown = null;
    if (res.body.length) { try { json = JSON.parse(res.body.toString("utf8")); } catch { json = undefined; } }
    const pr: Required<PeerProtocol> = { protocol: protocolFromHeader(res.headers[PROTOCOL_HEADER]), protocolMin: protocolMinFromHeader(res.headers[PROTOCOL_MIN_HEADER]) };
    const status = res.status;
    if (res.status >= 200 && res.status < 300) {
      if (key !== null && !verified) return { kind: "network", why: res.headers["signature"] ? "bad-signature" : "unsigned", status, ...pr };
      if (json === undefined) return { kind: "network", why: "bad-json", status, ...pr };
      return { kind: "ok", status: res.status, json, ...pr };
    }
    if (verified) return { kind: "error", status: res.status, json, verified: true, ...pr };
    if (res.status === 502) return { kind: "network", why: "bad-gateway", status, ...pr };
    if (res.status >= 500) return { kind: "network", why: "server", status, ...pr };
    const err = json && typeof json === "object" && typeof (json as { error?: unknown }).error === "string" ? (json as { error: string }).error : null;
    return { kind: "refused", status: res.status, error: err, ...pr };
  }

  async call(address: string, key: JwkP256 | null, method: "GET" | "POST", path: string, query: string, body: unknown,
    extensions = EXTENSIONS_HEADER_VALUE, timeoutMs = this.d.timeoutMs ?? CLIENT_TIMEOUT_MS, extra?: Record<string, string>): Promise<PeerResult> {
    const p = await this.prepare(address, method, path, query, body, "application/a2a+json", extensions, extra);
    const res = await rawRequest(p.target, method, p.path, p.headers, p.bytes, timeoutMs);
    if ("why" in res) return { kind: "network", why: res.why };
    return this.judge(key, p.nonce, res);
  }
}

export interface PreparedRequest {
  target: ConnectTarget; method: "GET" | "POST"; path: string; headers: Record<string, string | number>; bytes: Buffer; nonce: string;
}

export function defaultTarget(address: string): ConnectTarget {
  const u = new URL(address);
  return { protocol: u.protocol === "http:" ? "http:" : "https:", host: u.hostname, port: Number(u.port) || (u.protocol === "http:" ? 80 : 443) };
}

export interface RawResponse { status: number; headers: Record<string, string | undefined>; body: Buffer }

type RawFailure = { why: "connect" | "unreachable" | "timeout" | "dropped" | "too-large" };

/** A failure before the connection was made is `connect` (refused) or `unreachable` (no answer from the address, also
 *  the time limit while still connecting); nothing left this Mac. Once connected, the request may have reached the
 *  other side, so a time-out is `timeout` and a broken connection `dropped`. */
function rawRequest(t: ConnectTarget, method: string, path: string, headers: Record<string, string | number>, body: Buffer, timeoutMs: number):
  Promise<RawResponse | RawFailure> {
  return new Promise((resolve) => {
    let done = false;
    let connected = false;
    const finish = (v: RawResponse | RawFailure) => { if (!done) { done = true; clearTimeout(timer); resolve(v); } };
    const fn = t.protocol === "https:" ? httpsRequest : httpRequest;
    const req = fn({ host: t.host, port: t.port, method, path, headers, agent: false }, (res) => {
      const chunks: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => {
        size += c.length;
        if (size > PEER_BODY_MAX) { req.destroy(); finish({ why: "too-large" }); return; }
        chunks.push(c);
      });
      res.on("end", () => {
        const h: Record<string, string | undefined> = {};
        for (const [k, v] of Object.entries(res.headers)) h[k] = Array.isArray(v) ? v.join(", ") : v;
        finish({ status: res.statusCode ?? 0, headers: h, body: Buffer.concat(chunks) });
      });
      res.on("error", () => finish({ why: "dropped" }));
    });
    req.on("socket", (s) => {
      const up = () => { connected = true; };
      if (!s.connecting) up();
      s.once("connect", up);
      s.once("secureConnect", up);
    });
    const timer = setTimeout(() => { req.destroy(); finish({ why: connected ? "timeout" : "unreachable" }); }, timeoutMs);
    req.on("error", (e: NodeJS.ErrnoException) => finish({ why: connected ? "dropped" : connectFailure(e?.code) }));
    req.end(body);
  });
}
