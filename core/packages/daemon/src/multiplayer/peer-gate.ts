/** Multiplayer: the network entrance — a THIRD `http.Server`, only on 127.0.0.1:<peerPort>, published by the person
 *  with `tailscale serve --bg --https=8443 http://127.0.0.1:<peerPort>`. It shares nothing with the board server or
 *  the phone gate (no routes, sessions, devices or permissions from them).
 *
 *  Filters, in this order, each refusing without reading further and without content:
 *  1) method+path allow-list (404 `{}`, OPTIONS 403); 2) Host = host of our own address (403 wrong-host);
 *  3) non-empty `Tailscale-User-Login`, no `Origin` / `Sec-Fetch-Site` (403 not-tailnet / browser);
 *  4) body: content type (415), size ≤ 480 KB (413 + close), read with a byte and time limit;
 *  5) rate valves 600/min overall and 120/min per login (429);
 *  6) signature (RFC 9421) with the key pinned for that login (401, no body; a signature that is right except for its
 *     time gets 401 `{error:"clock-skew"}` so the sender can tell a wrong clock); unknown or unsealed pair → 403 with an
 *     empty body, or a signed 403 `not-paired` for a sender that said protocol 2 or higher (an older sender reads only
 *     the empty one as "not paired");
 *  7) pair state (key-changed / paused / not-confirmed) and the manual switch `acceptRequests` (not-accepting; it never
 *     blocks the answer to an invite sent from this Mac, reads or cancels);
 *  8) A2A-Version 1.0 and both required extensions (A2A errors); in the beta a person may only ask a question answered
 *     by the person (one text part, no chain, no reference) and may not subscribe to a task: anything else gets a
 *     signed 403 `not-in-beta`; at most
 *     OPEN_PER_PAIR_MAX requests per pair wait for the person here (signed 429 `too-many-open`);
 *  then the route. Stage 1c (role `own`): an own-prompt (third extension own-control) and `GET own/agents` replace
 *  step 7's switch with their own conditions — pair role `own`, login header = pair login = this Mac's login,
 *  `ownControl` on, `sentAt` at most 10 min old, 30 per minute per pair — refused with a signed 403 `own-off`;
 *  `POST own/revoke` only lowers trust and is taken from any pair. Live view (stage 1b): `GET tasks/{id}:subscribe[?after=N&epoch=E]` and `POST message:stream` answer
 *  with an SSE stream whose every event is signed (`live-hub.ts`); without a hub they answer UnsupportedOperation
 *  as in stage 1. Every answer after a verified signature is signed with our key and bound to the request nonce.
 *  A request, an invite, an answer to our invite and a cancel are confirmed (200/202) only once their record is on disk;
 *  a failed write answers an unsigned 503 `not-saved`, and the sender retries with the same message id or invite.
 *  Every answer, refusals included, carries this build's protocol number (`modularos-protocol`, `-min`; unsigned).
 *  Etap 1, pair lifecycle: `POST pair/bye` (body `{ v: 1 }`) takes step 6 like any request, in every state of the pair,
 *  and marks the pair `gone`; a `pair` request with the unsigned header `modularos-pair-intent: repair` from a key a
 *  person here removed gets a signed 403 `removed` (without the header it is an ordinary invite); a `pair/accept` that
 *  echoes the invite of a repair exchange completes it with the pinned key only.
 *  Etap 5: `GET key` (no body) answers after steps 1–5 and a signature that is well formed and in time (its key is not
 *  known here: only its nonce is used) with this Mac's public key and address, signed and bound to that nonce: the proof
 *  that whoever answers at this Tailscale name holds this key (30 per minute per login). A `pair` request that spends a
 *  link made for exactly its login is accepted here at once (`acceptByLink`); a new key offered by a `pair` request
 *  keeps that request's invite id, so confirming the key answers it. */
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AgentCard } from "@a2a-js/sdk";
import { ListTasksResponse, Task, TaskState } from "@a2a-js/sdk";
import {
  ContentTypeNotSupportedError, ExtendedAgentCardNotConfiguredError, ExtensionSupportRequiredError, PushNotificationNotSupportedError, RequestMalformedError,
  restStatusFor, TaskNotFoundError, toRestErrorBody, UnsupportedOperationError, VersionNotSupportedError,
} from "@a2a-js/sdk/errors";
import { ServerCallContext, validateVersion } from "@a2a-js/sdk/server";
import { KeyedWindows, SlidingWindow } from "../remote/limits";
import {
  A2A_BASE_PATH, ATTACHMENT_MEDIA_TYPES, BETA_PERSON_KINDS, BETA_PERSON_KINDS_NO_AGENT, BODY_READ_TIMEOUT_MS, CARD_PATH, EXT_MP, EXT_OWN, EXT_SIG, GATE_REQUESTS_PER_MIN, INVITES_PER_HOUR_PER_LOGIN, LINK_BAD_REQUEST, LIST_PAGE_MAX,
  KEY_PATH, KEYS_PER_MIN_PER_LOGIN,
  OPEN_PER_PAIR_MAX,
  MP_PROTOCOL, MP_PROTOCOL_MIN, OWN_AGENTS_PATH, OWN_PER_MIN, OWN_REVOKE_PATH, OWN_SENT_SKEW_MS, OWN_TTL_MS, PAIR_ACCEPT_PATH, PAIR_BYE_PATH, PAIR_INTENT_HEADER,
  PAIR_INTENT_REPAIR, PAIR_PATH, PEER_BODY_MAX, PEER_REQUESTS_PER_MIN, PROTOCOL_HEADER, PROTOCOL_MIN_HEADER,
} from "./constants";
import type { NonceCache } from "./nonce-cache";
import { CTX_INPUT, CTX_PEER, type MultiplayerRequestHandler } from "./request-handler";
import { isObj, parsePairBody, parseSendMessage, protocolFromHeader, protocolMinFromHeader, sameLogin as sameAccount, sanitizeLogin, SchemaError, type PairBody } from "./schema";
import { parseSignatureHeaders, precheckRequest, signResponse, verifyRequest, type RequestParts } from "./signature";
import type { Signer } from "./signer";
import { TrustError, type TrustStore } from "./trust-store";
import { PersistError } from "./fsx";
import { StoreError } from "./store";
import type { JwkP256 } from "./types";
import type { LiveHub } from "./live-hub";
import { EPOCH_RE } from "./sse";
import { INBOUND_TERMINAL, type MpConfig, type PeerRecord } from "./types";
import { jwkThumbprint } from "./signature";

export type PeerGateStatus = "off" | "listening" | "port-busy" | "no-port" | "no-address";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface PeerGateDeps {
  port: number | null;
  signer: Signer;
  trust: TrustStore;
  nonces: NonceCache;
  handler: MultiplayerRequestHandler;
  card: () => AgentCard;
  config: () => MpConfig;
  /** Sandbox (custom MC_DOCK_DIR): peer addresses may be http://127.0.0.1:<47960-47999>. */
  sandbox: boolean;
  now: () => number;
  log?: LogFn;
  /** A pairing event the person must see (new invite, key change, accepted). */
  onPeerEvent?: (ev: "invited-in" | "key-changed" | "key-candidate-dropped" | "accepted" | "own-revoked" | "bye-received" | "repaired" | "rejoined", peer: PeerRecord) => void;
  /** Stage 1c: the Tailscale login of this Mac (null = no role `own` is possible). */
  selfLogin?: () => string | null;
  /** The role `own` may exist at all (`core.ownReady`); absent = never. */
  ownReady?: () => boolean;
  /** The pair's role `own` is valid (sealed when seals apply); absent = `role === "own"`. */
  ownRole?: (p: PeerRecord) => boolean;
  /** The switch `ownControl` is on (sealed when seals apply); absent = the stored value. */
  ownControl?: () => boolean;
  /** Stage 1c: agents of this Mac for `GET own/agents` (rows without content). */
  ownAgents?: () => unknown[];
  /** Live view streams (stage 1b); absent = streaming is answered with UnsupportedOperation (stage 1). */
  live?: LiveHub | null;
  /** The beta scope between people (`core.beta`); absent = the whole protocol. */
  beta?: () => boolean;
  /** Requests to an agent in the beta (`core.agentRequests`); absent or false = refused `not-in-beta`. */
  agentRequests?: () => boolean;
  /** Durable pairing records (the core): on disk before the answer; absent = the in-memory trust store calls. */
  recordInvite?: (input: { login: string; displayName: string; address: string; key: JwkP256; inviteId: string; version: string | null; viaLink?: boolean }) => Promise<PeerRecord>;
  completeInvite?: (peerId: string, login: string, key: JwkP256, inviteId: string, version: string | null) => Promise<PeerRecord>;
  /** Etap 1, pair lifecycle (the core). `onBye`: the other Mac removed the pair (`gone`, its open requests closed; on
   *  disk before the answer, PersistError otherwise); absent = the route answers 404 as in an older build.
   *  `removedFor`: a person here removed the pair of this login and key (an automatic repair gets `removed`).
   *  `repairOf` / `finishRepair`: an answer to a repair exchange of a pair that keeps its key. */
  onBye?: (peer: PeerRecord) => Promise<PeerRecord | null>;
  removedFor?: (login: string, keyId: string) => boolean;
  repairOf?: (invite: string, keyId: string, login: string, address: string) => { peer: PeerRecord; match: "same" | "new-key" } | null;
  finishRepair?: (peer: PeerRecord) => Promise<PeerRecord | null>;
  /** `rejoin`: an invite without the repair header from the pinned key of a pair marked `gone` here (its person
   *  invited this Mac again): the pair takes the invite and owes its answer; on disk before the 202 (PersistError
   *  otherwise). null = the pair cannot take it (the request goes on as before). */
  rejoin?: (peer: PeerRecord, inviteId: string) => Promise<PeerRecord | null>;
  /** Etap 5: the invite in just recorded spent a link made for exactly this login: accept it without a second click
   *  (the core: on disk, then `pair/accept` in the background). Absent = the person here clicks Connect as before. */
  acceptByLink?: (peer: PeerRecord, forLogin: string) => Promise<void>;
}

const NOT_SAVED = "{\"error\":\"not-saved\"}";

type Route =
  | { r: "card" } | { r: "send" } | { r: "get"; id: string } | { r: "list" } | { r: "cancel"; id: string }
  | { r: "pair" } | { r: "pair-accept" }
  /** Etap 1: the other Mac removed the pair (signed with the pinned key, any pair state). */
  | { r: "pair-bye" }
  /** Etap 5: this Mac's key at its address (signed, bound to the request nonce). */
  | { r: "key" }
  /** Stage 1c: role `own`. */
  | { r: "own-agents" } | { r: "own-revoke" }
  /** Live view (answered as `unsupported` when the gate has no hub). */
  | { r: "subscribe"; id: string } | { r: "send-stream" }
  /** Operations of the binding that are not declared (answered with the matching A2A error after authentication). */
  | { r: "unsupported"; why: "push" | "stream" | "extended-card" };

const TASK_ID_SEG = /^[A-Za-z0-9_-]{1,64}$/;
/** Resume point of a subscription (`@query` is part of the signature). */
const SUBSCRIBE_QUERY = /^\?after=(\d{1,9})(?:&epoch=([A-Za-z0-9_-]{8,32}))?$/;

export function matchRoute(method: string | undefined, path: string): Route | null {
  if (method === "GET" && path === CARD_PATH) return { r: "card" };
  if (method === "GET" && path === KEY_PATH) return { r: "key" };
  if (method === "POST" && path === `${A2A_BASE_PATH}/message:send`) return { r: "send" };
  if (method === "GET" && path === `${A2A_BASE_PATH}/tasks`) return { r: "list" };
  if (method === "POST" && path === PAIR_PATH) return { r: "pair" };
  if (method === "POST" && path === PAIR_ACCEPT_PATH) return { r: "pair-accept" };
  if (method === "POST" && path === PAIR_BYE_PATH) return { r: "pair-bye" };
  if (method === "GET" && path === OWN_AGENTS_PATH) return { r: "own-agents" };
  if (method === "POST" && path === OWN_REVOKE_PATH) return { r: "own-revoke" };
  if (method === "POST" && path === `${A2A_BASE_PATH}/message:stream`) return { r: "send-stream" };
  if (method === "GET" && path === `${A2A_BASE_PATH}/extendedAgentCard`) return { r: "unsupported", why: "extended-card" };
  const pre = `${A2A_BASE_PATH}/tasks/`;
  if (path.startsWith(pre)) {
    const rest = path.slice(pre.length);
    if (method === "GET" && TASK_ID_SEG.test(rest)) return { r: "get", id: rest };
    if (method === "POST" && rest.endsWith(":cancel") && TASK_ID_SEG.test(rest.slice(0, -7))) return { r: "cancel", id: rest.slice(0, -7) };
    if (method === "GET" && rest.endsWith(":subscribe") && TASK_ID_SEG.test(rest.slice(0, -10))) return { r: "subscribe", id: rest.slice(0, -10) };
    if (method === "POST" && rest.endsWith(":subscribe") && TASK_ID_SEG.test(rest.slice(0, -10))) return { r: "unsupported", why: "stream" };
    const segs = rest.split("/");
    if (segs[1] === "pushNotificationConfigs" && TASK_ID_SEG.test(segs[0]) && (segs.length === 2 ? method === "GET" || method === "POST"
      : segs.length === 3 && TASK_ID_SEG.test(segs[2]) && (method === "GET" || method === "DELETE"))) return { r: "unsupported", why: "push" };
  }
  return null;
}

/** A part of a media type we do not take (data/url parts, a first part other than text/plain, an attachment type
 *  outside the list) → ContentTypeNotSupported instead of a generic invalid request. */
function unsupportedMedia(json: unknown): boolean {
  const parts = (json as { message?: { parts?: unknown } } | null)?.message?.parts;
  if (!Array.isArray(parts)) return false;
  return parts.some((p, i) => {
    if (!p || typeof p !== "object") return false;
    const o = p as Record<string, unknown>;
    if ("data" in o || "url" in o) return true;
    if (typeof o.mediaType !== "string") return i > 0 || "raw" in o;
    return i === 0 ? o.mediaType !== "text/plain" : !ATTACHMENT_MEDIA_TYPES.has(o.mediaType);
  });
}

class Refuse extends Error {
  constructor(readonly status: number, readonly body: string, readonly close = false) { super("refuse"); }
}

export class PeerGate {
  private server: Server | null = null;
  private _status: PeerGateStatus = "off";
  private selfAddress: string | null = null;
  private readonly overall = new SlidingWindow(GATE_REQUESTS_PER_MIN, 60_000);
  private readonly perLogin = new KeyedWindows(PEER_REQUESTS_PER_MIN, 60_000);
  private readonly invites = new KeyedWindows(INVITES_PER_HOUR_PER_LOGIN, 3_600_000);
  /** Stage 1c: own-prompts per pair. */
  private readonly ownPrompts = new KeyedWindows(OWN_PER_MIN, 60_000);
  /** Etap 5: answers of the key route per login. */
  private readonly keyProofs = new KeyedWindows(KEYS_PER_MIN_PER_LOGIN, 60_000);
  private readonly log: LogFn;

  constructor(private readonly d: PeerGateDeps) { this.log = d.log ?? (() => undefined); }

  get status(): PeerGateStatus { return this._status; }
  get address(): string | null { return this.selfAddress; }
  /** The bound port while listening (differs from the configured one only when that is 0, as in tests). */
  get port(): number | null {
    const a = this.server?.address();
    return a && typeof a === "object" ? a.port : this.d.port;
  }

  /** Opens the socket for `address`; a second call with another address re-binds the Host check only. */
  async open(address: string | null): Promise<PeerGateStatus> {
    this.selfAddress = address;
    if (!address) { await this.close(); this._status = "no-address"; return this._status; }
    if (this.d.port === null) { this._status = "no-port"; return this._status; }
    if (this.server) return this._status;
    const server = createServer({ requestTimeout: BODY_READ_TIMEOUT_MS * 2, headersTimeout: BODY_READ_TIMEOUT_MS }, (req, res) => {
      this.handle(req, res).catch(() => { if (!res.headersSent) { res.statusCode = 500; res.end(); } else res.destroy(); });
    });
    server.keepAliveTimeout = 5_000;
    const ok = await new Promise<boolean>((resolve) => {
      server.once("error", () => resolve(false));
      server.listen(this.d.port!, "127.0.0.1", () => resolve(true));
    });
    if (!ok) { this._status = "port-busy"; server.close(); return this._status; }
    this.server = server;
    this._status = "listening";
    this.log("mp.gate.open", { port: this.port });
    return this._status;
  }

  async close(): Promise<void> {
    const s = this.server;
    this.server = null;
    this._status = "off";
    if (!s) return;
    s.closeAllConnections?.();
    await new Promise<void>((r) => s.close(() => r()));
    this.log("mp.gate.closed");
  }

  private selfAuthority(): string | null {
    if (!this.selfAddress) return null;
    try { return new URL(this.selfAddress).host.toLowerCase(); } catch { return null; }
  }

  async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    // Every answer says this build's protocol (unsigned; an older sender ignores both headers).
    res.setHeader(PROTOCOL_HEADER, String(MP_PROTOCOL));
    res.setHeader(PROTOCOL_MIN_HEADER, String(MP_PROTOCOL_MIN));
    try {
      await this.handleInner(req, res);
    } catch (e) {
      if (e instanceof Refuse) {
        if (res.headersSent) { res.destroy(); return; }
        const body = Buffer.from(e.body, "utf8");
        res.writeHead(e.status, { "content-type": "application/json", "content-length": body.length, "cache-control": "no-store",
          ...(e.close ? { connection: "close" } : {}) });
        res.end(body);
        if (e.close) req.socket.destroy();
        return;
      }
      throw e;
    }
  }

  private async handleInner(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const rawUrl = req.url ?? "/";
    const qi = rawUrl.indexOf("?");
    const path = qi === -1 ? rawUrl : rawUrl.slice(0, qi);
    const query = qi === -1 ? "" : rawUrl.slice(qi);
    // 1) allow-list
    if (req.method === "OPTIONS") throw new Refuse(403, "{}");
    const route = matchRoute(req.method, path);
    if (!route) throw new Refuse(404, "{}");
    // 2) Host
    const authority = this.selfAuthority();
    if (!authority || String(req.headers.host ?? "").toLowerCase() !== authority) throw new Refuse(403, "{\"error\":\"wrong-host\"}");
    // 3) tailnet identity header, no browser
    if (req.headers.origin !== undefined || req.headers["sec-fetch-site"] !== undefined) throw new Refuse(403, "{\"error\":\"browser\"}");
    const loginHeader = req.headers["tailscale-user-login"];
    const login = sanitizeLogin(Array.isArray(loginHeader) ? null : loginHeader);
    if (!login) throw new Refuse(403, "{\"error\":\"not-tailnet\"}");
    // 4) body
    const body = await this.readBody(req);
    // 5) valves
    const now = this.d.now();
    if (!this.overall.take(now) || !this.perLogin.get(login).take(now)) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
    if (route.r === "card") return this.sendPlain(res, 200, this.d.card());
    if (route.r === "list" && query && !/^\?[A-Za-z0-9_=&.-]{0,200}$/.test(query)) throw new Refuse(400, "{}");
    if (route.r === "subscribe" && query && !SUBSCRIBE_QUERY.test(query)) throw new Refuse(400, "{}");
    if (route.r !== "list" && route.r !== "subscribe" && query) throw new Refuse(400, "{}");
    const parts: RequestParts = { method: req.method!, authority, path, query: query || "?", body, a2aVersion: headerStr(req, "a2a-version"),
      extensions: headerStr(req, "a2a-extensions") };
    const parsed = parseSignatureHeaders(req.headers["signature-input"], req.headers["signature"]);
    if (route.r === "pair" || route.r === "pair-accept") return this.pairRoute(route.r, req, res, login, parts, parsed, body);
    if (route.r === "key") {
      // Etap 5: the key of this Mac, to anyone on the network who reaches the entrance (its id is in every signed answer
      // anyway). The request's key is unknown here, so its signature is only checked for form and time; its nonce binds
      // the answer, which makes the answer fresh for the asker. Nothing is remembered.
      const pre = precheckRequest(parsed, now);
      if (!pre.ok || !parsed || typeof parsed.params.nonce !== "string" || !parsed.params.nonce) throw new Refuse(401, "");
      if (!this.keyProofs.get(login).take(now)) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
      const pub = this.d.signer.publicJwk();
      return this.sendSigned(res, 200, { v: 1, keyId: this.d.signer.keyId(), key: { kty: pub.kty, crv: pub.crv, x: pub.x, y: pub.y }, address: this.selfAddress },
        parsed.params.nonce);
    }
    // 6) signature with the pinned key
    const pre = precheckRequest(parsed, now);
    if (!pre.ok && pre.why !== "clock") throw new Refuse(401, "");
    // The protocol the sender says (unsigned): it may change the form of a refusal, never trust.
    const protocol = protocolFromHeader(req.headers[PROTOCOL_HEADER]);
    let peer = this.d.trust.byKeyId(parsed!.params.keyid);
    if (!peer || peer.login !== login || peer.untrusted) {
      if (!peer && this.d.trust.allByLogin(login).some((p) => p.key && !p.untrusted)) throw new Refuse(403, "{\"error\":\"key-changed\"}");
      return this.notPaired(res, protocol, parsed!.params.nonce);
    }
    if (!pre.ok) throw new Refuse(401, this.onlyClock(parsed!, parts, req, peer.key!) ? "{\"error\":\"clock-skew\"}" : "");
    const v = verifyRequest(parsed, parts, { contentDigest: req.headers["content-digest"] }, peer.key!, now);
    if (!v.ok) throw new Refuse(401, "");
    if (!(await this.d.nonces.accept(peer.keyId!, v.nonce, v.expires))) throw new Refuse(401, "");
    // A verified request: what it said about its protocol is remembered for the pair (memory, written in the background).
    this.d.trust.noteProtocol(peer.peerId, protocol, protocolMinFromHeader(req.headers[PROTOCOL_MIN_HEADER]));
    const reply = (status: number, json: unknown) => this.sendSigned(res, status, json, v.nonce);
    // Etap 1: the other Mac removed the pair. A lowering, taken in every state of the pair (a key change waiting here
    // included); in effect at once and confirmed only once it is on disk (an unsigned 503 otherwise; the sender tries
    // again). Body `{ v: 1 }` and nothing else.
    if (route.r === "pair-bye") {
      if (!this.d.onBye) throw new Refuse(404, "{}");
      let json: unknown;
      try { json = JSON.parse(body.toString("utf8")); } catch { json = null; }
      if (!isObj(json) || Object.keys(json).length !== 1 || json.v !== 1) return reply(400, { error: "bad-request" });
      let p: PeerRecord | null;
      try { p = await this.d.onBye(peer); } catch (e) { if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED); throw e; }
      this.log("mp.peer.bye-received");
      if (p) this.d.onPeerEvent?.("bye-received", p);
      return reply(200, { state: "gone" });
    }
    // Stage 1c: dropping the role `own` only lowers trust; taken from the pair in any state. It holds at once and is
    // confirmed only once it is on disk (an unsigned 503 otherwise; a retry only saves again).
    if (route.r === "own-revoke") {
      const p = this.d.trust.dropOwn(peer.peerId);
      if (p) { this.log("mp.peer.own-revoked"); this.d.onPeerEvent?.("own-revoked", p); }
      try { await this.d.trust.persist(); } catch (e) { if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED); throw e; }
      return reply(200, { role: "person" });
    }
    // 7) pair state, manual switch. A request signed with the PINNED key while a new key waits for confirmation
    // proves that the pinned key is still in use, so the waiting candidate was not a real key change (any local
    // process can send `pair` with a forged login header): drop it and restore the previous state.
    // The restored state counts only once it is on disk: a failed write answers an unsigned 503 and the sender retries.
    if (peer.state === "key-changed") {
      let restored: PeerRecord | null;
      try { restored = await this.d.trust.dropKeyCandidate(peer.peerId); } catch (e) {
        if (e instanceof PersistError || (e instanceof TrustError && e.code === "in-progress")) throw new Refuse(503, NOT_SAVED);
        restored = null;
      }
      if (restored) { this.log("mp.peer.key-candidate-dropped"); this.d.onPeerEvent?.("key-candidate-dropped", restored); peer = restored; }
    }
    if (peer.state === "key-changed") return reply(403, { error: "key-changed" });
    if (peer.state === "paused") return reply(403, { error: "paused" });
    if (peer.state === "unconfirmed") return reply(403, { error: "not-confirmed" });
    if (peer.state !== "active") return this.notPaired(res, protocol, v.nonce);
    // Stage 1c: an own-prompt (third extension) and the agent list answer to the role `own`, not to `acceptRequests`.
    const ownExt = splitExt(parts.extensions).includes(EXT_OWN);
    const ownCall = route.r === "own-agents" || ((route.r === "send" || route.r === "send-stream") && ownExt);
    if (ownCall) {
      if (!this.ownAllowed(peer, login)) { this.log("mp.own.refused"); return reply(403, { error: "own-off" }); }
      if (route.r !== "own-agents" && !this.ownPrompts.get(peer.peerId).take(now)) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
    } else if ((route.r === "send" || route.r === "send-stream") && !this.d.config().acceptRequests) return reply(403, { error: "not-accepting" });
    // 8) A2A version and extensions
    const ctx = new ServerCallContext({ requestedVersion: parts.a2aVersion, requestedExtensions: splitExt(parts.extensions) });
    ctx.state.set(CTX_PEER, peer);
    try {
      validateVersion(parts.a2aVersion, this.d.card(), "HTTP+JSON");
      const ext = splitExt(parts.extensions);
      if (!ext.includes(EXT_MP) || !ext.includes(EXT_SIG)) throw new ExtensionSupportRequiredError({ message: "Required extensions missing" });
      for (const e of [EXT_MP, EXT_SIG]) ctx.addActivatedExtension(e);
      if (ownExt) ctx.addActivatedExtension(EXT_OWN);
      const h = this.d.handler;
      if (route.r === "own-agents") return reply(200, { agents: this.d.ownAgents?.() ?? [] });
      if (route.r === "send-stream" && ownExt) throw new UnsupportedOperationError({ message: "An own-prompt is sent with message:send" });
      if (route.r === "unsupported") {
        if (route.why === "push") throw new PushNotificationNotSupportedError();
        if (route.why === "extended-card") throw new ExtendedAgentCardNotConfiguredError();
        throw new UnsupportedOperationError({ message: "Streaming is not supported" });
      }
      if ((route.r === "subscribe" || route.r === "send-stream") && !this.d.live) throw new UnsupportedOperationError({ message: "Streaming is not supported" });
      if (route.r === "subscribe") {
        const task = h.ownedTask(peer, route.id);
        // The beta has no live view between people (only a prompt from another Mac of ours streams).
        if (this.d.beta?.() === true && task.kind !== "own-prompt") { this.log("mp.in.not-in-beta"); return reply(403, { error: "not-in-beta" }); }
        if (INBOUND_TERMINAL.has(task.state)) throw new UnsupportedOperationError({ message: "The task is in a terminal state" });
        const m = SUBSCRIBE_QUERY.exec(query);
        const epoch = m?.[2] && EPOCH_RE.test(m[2]) ? m[2] : null;
        if (!this.d.live!.admit(task.id, peer.peerId)) return reply(429, { error: "too-many-streams" });
        this.d.live!.serve(res, { peer, task, after: m ? Number(m[1]) : 0, epoch, nonce: v.nonce });
        return;
      }
      if (route.r === "send" || route.r === "send-stream") {
        let json: unknown;
        try { json = JSON.parse(body.toString("utf8")); } catch { throw new RequestMalformedError({ message: "invalid JSON" }); }
        let input;
        try { input = parseSendMessage(json); } catch (e) {
          const field = e instanceof SchemaError ? e.field : "";
          if (field === "message.taskId") {
            // Continuing a task is not supported in stage 1; an unknown task id is still TaskNotFound.
            const tid = (json as { message?: { taskId?: unknown } }).message?.taskId;
            const own = typeof tid === "string" ? this.d.handler.ownsTask(peer, tid) : false;
            throw own ? new UnsupportedOperationError({ message: "Follow-up messages in a task are not supported" }) : new TaskNotFoundError();
          }
          if (/mediaType$/.test(field) || unsupportedMedia(json)) throw new ContentTypeNotSupportedError({ message: "Only text/plain and one text attachment are supported" });
          throw new RequestMalformedError({ message: field ? `invalid field: ${field}` : "invalid request" });
        }
        if ((input.meta.kind === "own-prompt") !== ownExt) throw new RequestMalformedError({ message: "invalid field: message.extensions" });
        // The beta: a person asks the person, in one text part, without a chain (nothing is created otherwise).
        if (!ownExt && this.d.beta?.() === true && (route.r === "send-stream" || !(this.d.agentRequests?.() === true ? BETA_PERSON_KINDS : BETA_PERSON_KINDS_NO_AGENT).includes(input.meta.kind) || input.attachment
          || input.meta.chain !== null || input.referenceTaskIds.length > 0)) {
          this.log("mp.in.not-in-beta");
          return reply(403, { error: "not-in-beta" });
        }
        if (input.meta.kind === "own-prompt" && (now - input.meta.sentAt > OWN_TTL_MS || input.meta.sentAt - now > OWN_SENT_SKEW_MS)) {
          this.log("mp.own.stale");
          return reply(403, { error: "own-off" });
        }
        ctx.state.set(CTX_INPUT, input);
        // Checked again in the write queue of inbox.json: the pair and the switches may change while the request
        // waits there (a removal, a pause, a new key, the switch off), and a request must never outlive that change.
        const pinned = peer;
        const still = (): string | null => {
          const cur = this.d.trust.byId(pinned.peerId);
          if (!cur || cur.untrusted || cur.keyId !== pinned.keyId) return "gone";
          if (cur.state !== "active") return cur.state;
          if (ownExt) return this.ownAllowed(cur, login) ? null : "own-off";
          return this.d.config().acceptRequests ? null : "not-accepting";
        };
        let task;
        try { task = await h.acceptDurable(peer, input, ownExt ? null : OPEN_PER_PAIR_MAX, still); } catch (e) {
          if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
          if (e instanceof StoreError && e.code === "too-many-open") return reply(429, { error: "too-many-open" });
          if (e instanceof StoreError && e.code === "refused") {
            // The same answer the request would get a moment later; a removed pair is an unknown key (empty 403).
            const error = ({ "key-changed": "key-changed", paused: "paused", unconfirmed: "not-confirmed", "not-accepting": "not-accepting",
              "own-off": "own-off" } as Record<string, string>)[e.detail ?? ""];
            if (!error) return this.notPaired(res, protocol, v.nonce);
            return reply(403, { error });
          }
          throw e;
        }
        this.log("mp.in.received", { kind: task.kind });
        if (route.r === "send-stream") {
          if (INBOUND_TERMINAL.has(task.state) || !this.d.live!.admit(task.id, peer.peerId)) {
            return reply(200, { task: Task.toJSON(await h.getTask({ tenant: "", id: task.id }, ctx)) });
          }
          this.d.live!.serve(res, { peer, task, after: 0, epoch: null, nonce: v.nonce });
          return;
        }
        return reply(200, { task: Task.toJSON(await h.getTask({ tenant: "", id: task.id }, ctx)) });
      }
      if (route.r === "get") return reply(200, Task.toJSON(await h.getTask({ tenant: "", id: route.id }, ctx)));
      if (route.r === "cancel") {
        try { return reply(200, Task.toJSON(await h.cancelTask({ tenant: "", id: route.id, metadata: undefined }, ctx))); } catch (e) {
          // Not on disk yet (a write failed, or another change of this task is being written): the sender asks again.
          if (e instanceof PersistError || (e instanceof StoreError && e.code === "in-progress")) throw new Refuse(503, NOT_SAVED);
          throw e;
        }
      }
      const q = new URLSearchParams(query.slice(1));
      const statusName = q.get("status");
      const status = statusName && statusName in TaskState ? TaskState[statusName as keyof typeof TaskState] as TaskState : TaskState.TASK_STATE_UNSPECIFIED;
      const pageSize = q.get("pageSize") ? Number(q.get("pageSize")) : LIST_PAGE_MAX;
      const r = await h.listTasks({ tenant: "", contextId: "", status, pageSize, pageToken: q.get("pageToken") ?? "", statusTimestampAfter: undefined }, ctx);
      return reply(200, ListTasksResponse.toJSON(r));
    } catch (e) {
      // Our own refusals (a write that failed: unsigned 503) are not A2A errors.
      if (e instanceof Refuse) throw e;
      const status = restStatusFor(e);
      const errBody = toRestErrorBody(e, status) as { error?: { details?: unknown } };
      // A2A defines no ErrorInfo reason for malformed parameters; send the plain 400 without a made-up reason.
      if (e instanceof RequestMalformedError && errBody.error) delete errBody.error.details;
      return this.sendSigned(res, status, errBody, v.nonce, "application/a2a+json");
    }
  }

  /** This Mac does not know the sender's pair (unknown key, another login, a record without its seal, a pair not made
   *  yet). A sender that said protocol 2 or higher gets a signed 403 `not-paired` bound to its nonce (it reads "repair
   *  needed" instead of guessing); every other sender gets exactly the empty 403 of protocol 1, which an older build
   *  reads as "not paired" (it would retry an unknown refusal forever). */
  private notPaired(res: ServerResponse, protocol: number, nonce: string | undefined): Promise<void> {
    if (protocol >= 2 && typeof nonce === "string" && nonce.length > 0) return this.sendSigned(res, 403, { error: "not-paired" }, nonce);
    throw new Refuse(403, "");
  }

  /** Stage 1c: every condition of a prompt from another Mac of ours, checked on each request (never cached). */
  private ownAllowed(peer: PeerRecord, login: string): boolean {
    const self = this.d.selfLogin?.() ?? null;
    // The role and the switch live in plain files; they count only when the installation key came from the app and
    // they carry its seal (the same rule as `own-needs-stage-2` on `peers/own`).
    if (this.d.ownReady?.() !== true) return false;
    const role = this.d.ownRole ? this.d.ownRole(peer) : peer.role === "own";
    const control = this.d.ownControl ? this.d.ownControl() : this.d.config().ownControl === true;
    return role && control && !!self && login === self && peer.login === self && peer.state === "active";
  }

  /** A signature refused only for its time: right components and a valid signature at its own `created`. */
  private onlyClock(parsed: NonNullable<ReturnType<typeof parseSignatureHeaders>>, parts: RequestParts, req: IncomingMessage, key: JwkP256): boolean {
    return verifyRequest(parsed, parts, { contentDigest: req.headers["content-digest"] }, key, parsed.params.created * 1000).ok;
  }

  private async pairRoute(r: "pair" | "pair-accept", req: IncomingMessage, res: ServerResponse, login: string, parts: RequestParts,
    parsed: ReturnType<typeof parseSignatureHeaders>, body: Buffer): Promise<void> {
    const now = this.d.now();
    // The switch refuses new invites; the answer to an invite sent from this Mac is never blocked by it.
    if (r === "pair" && !this.d.config().acceptRequests) throw new Refuse(403, "{\"error\":\"not-accepting\"}");
    const pre = precheckRequest(parsed, now);
    if (!pre.ok && pre.why !== "clock") throw new Refuse(401, "");
    let pair: PairBody;
    let raw: unknown;
    try { raw = JSON.parse(body.toString("utf8")); } catch { throw new Refuse(400, "{\"error\":\"bad-request\"}"); }
    try { pair = parsePairBody(raw, { sandbox: this.d.sandbox, link: r === "pair" }); } catch {
      // A request with a link that this version could not read says so apart from the plain refusal, which an older
      // version gives to the field it does not know (the joining side tells "needs an update" from "refused").
      const withLink = r === "pair" && !!raw && typeof raw === "object" && !Array.isArray(raw) && Object.prototype.hasOwnProperty.call(raw, "link");
      throw new Refuse(400, withLink ? `{"error":"${LINK_BAD_REQUEST}"}` : "{\"error\":\"bad-request\"}");
    }
    // Proof of possession: the request is signed by the key it carries.
    const keyId = jwkThumbprint(pair.key);
    if (parsed!.params.keyid !== keyId) throw new Refuse(401, "");
    if (!pre.ok) throw new Refuse(401, this.onlyClock(parsed!, parts, req, pair.key) ? "{\"error\":\"clock-skew\"}" : "");
    const v = verifyRequest(parsed, parts, { contentDigest: req.headers["content-digest"] }, pair.key, now);
    if (!v.ok) throw new Refuse(401, "");
    // An answer to an invite is checked against the invite before its nonce is remembered: a key nobody here invited
    // leaves nothing in memory or in `nonces.json`. The nonce is still remembered before anything changes.
    if (r === "pair-accept" && !this.acceptKnown(pair, keyId, login)) throw new Refuse(403, "");
    if (!(await this.d.nonces.accept(keyId, v.nonce, v.expires))) throw new Refuse(401, "");
    const reply = (status: number, json: unknown) => this.sendSigned(res, status, json, v.nonce);
    // A pair request signed by the key it carries: what it says about its protocol is noted for the pair it makes or
    // finds (a hint only, never trust; outside the seal).
    const protocol = protocolFromHeader(req.headers[PROTOCOL_HEADER]);
    const protocolMin = protocolMinFromHeader(req.headers[PROTOCOL_MIN_HEADER]);
    const heard = (peerId: string) => this.d.trust.noteProtocol(peerId, protocol, protocolMin);
    if (r === "pair") {
      // The identity of a pair is its key (several Macs of one person share a login). A known login with a new key is
      // a key change only from the address of that pair; from another address it is a new Mac (a new invite).
      const sameLogin = this.d.trust.allByLogin(login);
      const sameKey = sameLogin.find((p) => p.keyId === keyId);
      // One budget per request: a request with a link pays it before the link is looked at (guessing costs the same
      // as inviting), and never twice.
      let paid = false;
      const budget = (): boolean => { if (paid) return true; paid = true; return this.invites.get(login).take(now); };
      /** Etap 5: the account the spent link was made for (null = for anyone). */
      let linkFor: string | null = null;
      if (pair.link !== undefined) {
        // An invite link made here: spent by this request at once, on disk before any answer, whatever happens next.
        // The secret is never logged or kept; refusals name only their class.
        if (!budget()) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
        let use;
        try {
          if (this.d.trust.useLinkFor) {
            const u = await this.d.trust.useLinkFor(pair.link, keyId);
            use = u.use;
            linkFor = u.forLogin;
          } else use = await this.d.trust.useLink(pair.link, keyId);
        } catch (e) {
          if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
          throw e;
        }
        // The same key again is a retry of the request that spent it, answered as before only while its invite exists.
        if (use === "again" && !sameKey) use = "used";
        if (use !== "ok" && use !== "again") {
          this.log("mp.peer.link-refused", { why: use });
          return reply(403, { error: `link-${use}` });
        }
      }
      // The other Mac said goodbye (`gone`) and now its person invites this Mac again with the same pinned key (no
      // repair header): the pair here takes their invite and answers it by itself (`pair/accept` owed), so their
      // invite does not wait for nothing and our requests go again once their person compares the code.
      if (sameKey?.gone && this.d.rejoin && headerStr(req, PAIR_INTENT_HEADER) !== PAIR_INTENT_REPAIR) {
        if (!budget()) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
        let p: PeerRecord | null;
        try { p = await this.d.rejoin(sameKey, pair.invite); } catch (e) {
          if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
          if (e instanceof TrustError) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
          throw e;
        }
        if (p) {
          heard(p.peerId);
          this.log("mp.peer.rejoined");
          this.d.onPeerEvent?.("rejoined", p);
          return reply(202, { state: "invited" });
        }
      }
      if (sameKey) { heard(sameKey.peerId); return reply(sameKey.state === "invited-in" ? 202 : 200, { state: sameKey.state === "invited-in" ? "invited" : sameKey.state }); }
      // Etap 1: an automatic repair (unsigned header) of a pair a person here removed on purpose is refused; without the
      // header (a person's Reconnect or invite) the request goes on as an ordinary invite, so the person sees a card.
      if (headerStr(req, PAIR_INTENT_HEADER) === PAIR_INTENT_REPAIR && this.d.removedFor?.(login, keyId)) {
        this.log("mp.peer.repair-refused");
        return reply(403, { error: "removed" });
      }
      const known = sameLogin.find((p) => p.address === pair.address && p.key);
      if (known) {
        // Same budget as first contact: a flood of key offers cannot keep the pair in key-changed.
        if (!budget()) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
        const p = this.d.trust.markKeyChanged(known.peerId, pair.key, pair.invite);
        if (p) { this.log("mp.peer.key-changed"); this.d.onPeerEvent?.("key-changed", p); }
        return reply(403, { error: "key-changed" });
      }
      if (!budget()) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
      try {
        const input = { login, displayName: pair.displayName, address: pair.address, key: pair.key, inviteId: pair.invite, version: pair.version,
          ...(pair.link !== undefined ? { viaLink: true } : {}) };
        const p = this.d.recordInvite ? await this.d.recordInvite(input) : this.d.trust.recordIncomingInvite(input);
        heard(p.peerId);
        this.log("mp.peer.invited-in");
        // Etap 5: a link made for exactly this login: the person here already chose this account, no second click.
        // Its outcome never changes this answer (a failure leaves the ordinary card).
        if (pair.link !== undefined && linkFor && this.d.acceptByLink && sameAccount(linkFor, login)) {
          await this.d.acceptByLink(p, linkFor).catch(() => undefined);
          this.log("mp.peer.accepted-by-link");
        }
        this.d.onPeerEvent?.("invited-in", this.d.trust.byId(p.peerId) ?? p);
      } catch (e) {
        if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
        if (e instanceof TrustError) throw new Refuse(429, "{\"error\":\"rate-limited\"}");
        throw e;
      }
      return reply(202, { state: "invited" });
    }
    const rec = this.waitingInvite(pair);
    // Etap 1: the answer to a repair exchange of a pair that keeps its key. The pinned key completes it (nothing about
    // the key or trust changes); the other key a pasted link named starts today's key change (the person compares the
    // code). Any other key never reaches this point (`acceptKnown`).
    const rep = rec ? null : this.d.repairOf?.(pair.invite, keyId, login, pair.address) ?? null;
    if (rep?.match === "same" && this.d.finishRepair) {
      let done: PeerRecord | null;
      try { done = await this.d.finishRepair(rep.peer); } catch (e) {
        if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
        throw e;
      }
      if (!done) throw new Refuse(403, "");
      heard(done.peerId);
      this.log("mp.peer.repaired");
      this.d.onPeerEvent?.("repaired", done);
      return reply(200, { state: done.state === "paused" ? "paused" : "active" });
    }
    if (rep?.match === "new-key") {
      const p = this.d.trust.markKeyChanged(rep.peer.peerId, pair.key);
      if (p) { this.log("mp.peer.key-changed"); this.d.onPeerEvent?.("key-changed", p); }
      return reply(403, { error: "key-changed" });
    }
    if (!rec) {
      // A retry of an answer already recorded (our 200 was lost): the same key at the same address.
      const done = this.recordedAnswer(pair, keyId, login);
      if (done) { heard(done.peerId); return reply(200, { state: done.state === "unconfirmed" ? "active" : done.state }); }
      throw new Refuse(403, "");
    }
    try {
      const p = this.d.completeInvite ? await this.d.completeInvite(rec.peerId, login, pair.key, pair.invite, pair.version)
        : this.d.trust.completeOutgoing(rec.peerId, login, pair.key, pair.invite, { version: pair.version });
      heard(p.peerId);
      this.log("mp.peer.accepted");
      this.d.onPeerEvent?.("accepted", p);
    } catch (e) {
      if (e instanceof PersistError) throw new Refuse(503, NOT_SAVED);
      throw new Refuse(403, "");
    }
    return reply(200, { state: "active" });
  }

  /** Our invite this answer is for (still waiting for its answer). */
  private waitingInvite(pair: PairBody): PeerRecord | undefined {
    return this.d.trust.list().find((p) => p.state === "invited-out" && p.address === pair.address && p.inviteId === pair.invite);
  }
  /** An answer already recorded from this key at this address (a retry after our 200 was lost). */
  private recordedAnswer(pair: PairBody, keyId: string, login: string): PeerRecord | null {
    const done = this.d.trust.byKeyId(keyId);
    return done && done.address === pair.address && done.login === login && !done.untrusted ? done : null;
  }
  private acceptKnown(pair: PairBody, keyId: string, login: string): boolean {
    return !!this.waitingInvite(pair) || !!this.recordedAnswer(pair, keyId, login) || !!this.d.repairOf?.(pair.invite, keyId, login, pair.address);
  }

  private async readBody(req: IncomingMessage): Promise<Buffer> {
    if (req.method === "POST") {
      const ct = String(req.headers["content-type"] ?? "");
      if (!/^application\/(?:a2a\+)?json(?:\s*;|$)/i.test(ct)) throw new Refuse(415, "{}");
    }
    const len = req.headers["content-length"];
    if (len !== undefined && (!/^\d{1,9}$/.test(String(len)) || Number(len) > PEER_BODY_MAX)) throw new Refuse(413, "{}", true);
    if (req.method === "GET" && (len === undefined || Number(len) === 0) && req.headers["transfer-encoding"] === undefined) return Buffer.alloc(0);
    return new Promise<Buffer>((resolve, reject) => {
      const chunks: Buffer[] = [];
      let size = 0;
      const timer = setTimeout(() => reject(new Refuse(408, "{}", true)), BODY_READ_TIMEOUT_MS);
      req.on("data", (c: Buffer) => {
        size += c.length;
        if (size > PEER_BODY_MAX) { clearTimeout(timer); req.removeAllListeners("data"); reject(new Refuse(413, "{}", true)); return; }
        chunks.push(c);
      });
      req.on("end", () => { clearTimeout(timer); resolve(Buffer.concat(chunks)); });
      req.on("error", () => { clearTimeout(timer); reject(new Refuse(400, "{}", true)); });
    }).then((b) => {
      if (req.method === "GET" && b.length) throw new Refuse(400, "{}");
      return b;
    });
  }

  private sendPlain(res: ServerResponse, status: number, json: unknown): void {
    const body = Buffer.from(JSON.stringify(json), "utf8");
    res.writeHead(status, { "content-type": "application/json", "content-length": body.length, "cache-control": "no-store" });
    res.end(body);
  }

  private async sendSigned(res: ServerResponse, status: number, json: unknown, reqNonce: string, contentType = "application/a2a+json"): Promise<void> {
    const body = Buffer.from(JSON.stringify(json), "utf8");
    const sig = await signResponse(this.d.signer, status, body, reqNonce, this.d.now());
    res.writeHead(status, { "content-type": contentType, "content-length": body.length, "cache-control": "no-store", ...sig });
    res.end(body);
  }
}

function headerStr(req: IncomingMessage, name: string): string {
  const v = req.headers[name];
  return typeof v === "string" ? v : "";
}
const splitExt = (v: string): string[] => v.split(",").map((s) => s.trim()).filter(Boolean);
