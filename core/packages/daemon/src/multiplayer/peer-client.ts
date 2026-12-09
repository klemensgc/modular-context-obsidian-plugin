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
import { A2A_BASE_PATH, A2A_VERSION, CLIENT_TIMEOUT_MS, EXT_MP, EXT_OWN, EXT_SIG, OWN_AGENTS_PATH, OWN_PEER_TIMEOUT_MS, OWN_REVOKE_PATH, PAIR_ACCEPT_PATH, PAIR_PATH, PEER_BODY_MAX } from "./constants";
import { authorityOf } from "./schema";
import { signRequest, verifyResponse } from "./signature";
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

export type PeerResult =
  | { kind: "ok"; status: number; json: unknown }
  /** Answer with a valid signature but an error status (A2A error body or our `{error}`). */
  | { kind: "error"; status: number; json: unknown; verified: true }
  /** Refusal before the recipient could verify us (401/403/404/413/415/429): unsigned, a hint only. */
  | { kind: "refused"; status: number; error: string | null }
  /** `connect`: no connection was made (refused, unknown host, or no connection within the time limit), so nothing
   *  reached the other side; `bad-gateway`: an unsigned 502 from the proxy in front of the other service, which could
   *  not reach it. Every other reason may follow a request the other side already took (see `mayHaveReached`). */
  | { kind: "network"; why: "connect" | "bad-gateway" | "timeout" | "dropped" | "unsigned" | "bad-signature" | "too-large" | "bad-json" | "server" };

/** A result that does not say whether the other side took the request: the connection was made, but the answer was
 *  lost, cut, unsigned or unreadable. A request sent that way may exist there without this side knowing its id. */
export function mayHaveReached(r: PeerResult): boolean {
  return r.kind === "network" && r.why !== "connect" && r.why !== "bad-gateway";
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
  list(address: string, key: JwkP256, query = ""): Promise<PeerResult> {
    return this.call(address, key, "GET", `${A2A_BASE_PATH}/tasks`, query, undefined);
  }
  cancel(address: string, key: JwkP256, remoteId: string): Promise<PeerResult> {
    return this.call(address, key, "POST", `${A2A_BASE_PATH}/tasks/${encodeURIComponent(remoteId)}:cancel`, "", {});
  }
  /** Invite: the recipient key is not known yet, so the answer cannot be verified (it changes no state here). */
  pair(address: string, body: unknown): Promise<PeerResult> {
    return this.call(address, null, "POST", PAIR_PATH, "", body);
  }
  pairAccept(address: string, key: JwkP256, body: unknown): Promise<PeerResult> {
    return this.call(address, key, "POST", PAIR_ACCEPT_PATH, "", body);
  }

  /** A signed request ready to send (also used by the live view client, which reads the answer as a stream). */
  async prepare(address: string, method: "GET" | "POST", path: string, query: string, body: unknown, accept = "application/a2a+json",
    extensions = EXTENSIONS_HEADER_VALUE): Promise<PreparedRequest> {
    const authority = authorityOf(address);
    const bytes = body === undefined ? Buffer.alloc(0) : Buffer.from(JSON.stringify(body), "utf8");
    const nonce = randomBytes(16).toString("base64url");
    const sig = await signRequest(this.d.signer, { method, authority, path, query: query ? `?${query}` : "?", body: bytes, a2aVersion: A2A_VERSION,
      extensions }, { now: this.now(), nonce });
    const target = this.d.connect ? this.d.connect(address) : defaultTarget(address);
    const headers: Record<string, string | number> = { host: authority, accept, ...sig, "content-length": bytes.length };
    if (method === "POST") headers["content-type"] = "application/a2a+json";
    return { target, method, path: path + (query ? `?${query}` : ""), headers, bytes, nonce };
  }

  /** Reads a buffered (non-stream) answer to a prepared request: signature check as for every call. */
  judge(key: JwkP256 | null, nonce: string, res: RawResponse): PeerResult {
    const verified = key !== null && verifyResponse({ signatureInput: res.headers["signature-input"], signature: res.headers["signature"],
      contentDigest: res.headers["content-digest"] }, res.status, res.body, key, nonce, this.now());
    let json: unknown = null;
    if (res.body.length) { try { json = JSON.parse(res.body.toString("utf8")); } catch { json = undefined; } }
    if (res.status >= 200 && res.status < 300) {
      if (key !== null && !verified) return { kind: "network", why: res.headers["signature"] ? "bad-signature" : "unsigned" };
      if (json === undefined) return { kind: "network", why: "bad-json" };
      return { kind: "ok", status: res.status, json };
    }
    if (verified) return { kind: "error", status: res.status, json, verified: true };
    if (res.status === 502) return { kind: "network", why: "bad-gateway" };
    if (res.status >= 500) return { kind: "network", why: "server" };
    const err = json && typeof json === "object" && typeof (json as { error?: unknown }).error === "string" ? (json as { error: string }).error : null;
    return { kind: "refused", status: res.status, error: err };
  }

  async call(address: string, key: JwkP256 | null, method: "GET" | "POST", path: string, query: string, body: unknown,
    extensions = EXTENSIONS_HEADER_VALUE, timeoutMs = this.d.timeoutMs ?? CLIENT_TIMEOUT_MS): Promise<PeerResult> {
    const p = await this.prepare(address, method, path, query, body, "application/a2a+json", extensions);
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

type RawFailure = { why: "connect" | "timeout" | "dropped" | "too-large" };

/** A failure before the connection was made is `connect` (nothing left this Mac); once connected, the request may have
 *  reached the other side, so a time-out is `timeout` and a broken connection `dropped`. */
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
    const timer = setTimeout(() => { req.destroy(); finish({ why: connected ? "timeout" : "connect" }); }, timeoutMs);
    req.on("error", () => finish({ why: connected ? "dropped" : "connect" }));
    req.end(body);
  });
}
