/** Multiplayer: local routes on the board port under `/api/multiplayer/*` (human only).
 *
 *  Feature off → every route answers 404. Each POST needs `X-MC-Dock: 1` and JSON (as other board POSTs). The peer
 *  guard runs fail-closed: only a `human` caller passes; an agent and an unidentified caller get 403. A route may
 *  opt into `human-or-agent` (used later only for proposing a chained request, which sends nothing). Changes of
 *  trust get a one-time `HumanApproval` minted from that verdict. Core package routes: status, settings, peers*.
 *
 *  Raising the role `own` (`peers/own {on:true}`) and the switch (`settings {ownControl:true}`) with
 *  `keyPolicy: "supervisor-only"` additionally needs the caller to be the app process itself (`peer.supervisor`),
 *  403 `app-only` otherwise: the "human" verdict is a heuristic, and the seal would be issued to whoever passes it.
 *  Lowering (`on:false`, `ownControl:false`) stays open to any human.
 *
 *  Settings, the role and removing a pair answer 200 only after the change is on disk. Lowering takes effect in the
 *  process at once; when the write fails the answer is 503 `not-saved` with the errno class in `cause`, the refusal
 *  stays in effect and the same request can be retried. Raising (the role `own`, `ownControl:true`,
 *  `acceptRequests:true`) takes effect only once it is on disk: 503 `not-saved` = nothing raised.
 *
 *  Trust towards another person is raised only by the app process (sealed cores, 403 `app-only` otherwise, and the
 *  approval itself is not minted): `peers/invite`, `peers/accept`, `peers/confirm` (the inviting side compared the
 *  code), `peers/confirm-key`, `peers/resume`, `peers/reconnect` and `settings {acceptRequests:true}`. Raising is written before it
 *  counts (503 `not-saved` = nothing changed). Lowering (pause, remove, decline, switches off) stays open to any human.
 *
 *  Invite links: `peers/link` makes a one-time link for one person (app only, approval `invite-link`; its secret is in
 *  the answer once and never on disk), `peers/links/revoke` stops every open link (lowering), `peers/join` joins by a
 *  link of another Mac (app only, approval `invite` for the address it names; the link of a Mac our invite already
 *  waits for answers `already` with that same pair, never a second one). A link never accepts anything by
 *  itself: the Mac that made it still answers with the person's Allow (`peers/accept`). The link and its secret never
 *  appear in a journal line, an error or a pair's view.
 *  Every trust change and every refusal of a caller leaves one journal line without content (event, pair, caller).
 *
 *  Etap 5 (app only, nothing recorded): `peers/nearby {addresses}` says which Macs of the same network answer as
 *  modularOS; `peers/identity {peerId}` proves which key answers at a pair's address now. `peers/invite`,
 *  `peers/confirm` and `peers/confirm-key` take an optional `identity: "tailscale"` with `tsLogin` (the account the
 *  app's `tailscale whois` gave): the service proves the key at the address again and compares the login before the
 *  change (409 `identity-unconfirmed` otherwise, nothing changed). `peers/link {forLogin}` makes a link for one
 *  account (approval `invite-link` on `link:<login>`): its pair request is accepted there without a second click. */
import type { IncomingMessage, ServerResponse } from "node:http";
import { multiplayerPeerVerdict, type PeerInfo } from "../core/peer-guard";
import { SchemaError, parseIdentity, parseInviteInput, parseInviteLink, parseJoinInput, parseLinkInput, parseNearbyInput, parsePeerIdInput, parseSettingsInput } from "./schema";
import { NEARBY_MAX } from "./constants";
import { mintHumanApproval, TrustError, type ApprovalAction } from "./trust-store";
import { IdentityError, LinkJoinError, type MultiplayerCore } from "./core";
import { StoreError } from "./store";
import { PersistError } from "./fsx";

export const LOCAL_PREFIX = "/api/multiplayer/";
export const LOCAL_BODY_MAX = 400 * 1024;

export type LocalGuard = "human" | "human-or-agent";
export interface LocalCtx {
  body: Record<string, unknown>;
  params: string[];
  /** Query string of the request (GET routes with options, e.g. `outbox/{id}/live?after=N&wait=S`). */
  query: URLSearchParams;
  peer: PeerInfo;
  /** One-time approval for a trust change on `subject` (null when the caller is not a human). */
  approve(action: ApprovalAction, subject: string): ReturnType<typeof mintHumanApproval>;
}
export type LocalHandler = (ctx: LocalCtx) => Promise<{ status: number; body: unknown }> | { status: number; body: unknown };

interface Entry { method: "GET" | "POST"; path: string; pattern: RegExp; handler: LocalHandler; guard: LocalGuard }

export class LocalRouteError extends Error {
  /** `extra`: fields the client needs next to the code (never a secret, never another person's raw text). */
  constructor(readonly status: number, readonly code: string, readonly extra: Record<string, unknown> = {}) { super(code); }
}

/** Who called, for the journal: the app process, another human caller, an agent or an unidentified caller. */
export const callerOf = (peer: PeerInfo): "app" | "human" | "agent" | "unknown" =>
  peer.kind === "human" && !peer.remote ? (peer.supervisor === true ? "app" : "human") : peer.kind === "agent" ? "agent" : "unknown";

export class LocalRoutes {
  private readonly entries: Entry[] = [];
  /** Set by the flow package: origin of a session's question (widget data). */
  originOf: (sid: string | null | undefined) => { mpTaskId: string; fromDisplayName: string } | null = () => null;
  /** Set by the flow package (stage 1c): the session works on a prompt from another Mac of ours. */
  controlOf: (sid: string | null | undefined) => { byName: string; taskId: string; since: number } | null = () => null;
  /** Etap 2: the board's rows of the agent that answers other people (set by the flow); null = none. */
  runs: () => { taskId: string; name: string; state: string; since: number }[] | null = () => null;
  constructor(private readonly core: MultiplayerCore, private readonly now: () => number = Date.now) {
    installCoreRoutes(this, core);
  }

  /** `path` relative to `/api/multiplayer/`; `{id}` matches one segment `[A-Za-z0-9_-]{1,64}`. */
  register(method: "GET" | "POST", path: string, handler: LocalHandler, opts: { guard?: LocalGuard } = {}): void {
    const rx = new RegExp(`^${path.split("/").map((s) => (s === "{id}" ? "([A-Za-z0-9_-]{1,64})" : s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))).join("/")}$`);
    if (this.entries.some((e) => e.method === method && e.pattern.source === rx.source)) throw new Error(`route already registered: ${path}`);
    this.entries.push({ method, path, pattern: rx, handler, guard: opts.guard ?? "human" });
  }

  /** Every registered route (tests walk the whole registry). */
  routes(): { method: "GET" | "POST"; path: string; guard: LocalGuard }[] {
    return this.entries.map((e) => ({ method: e.method, path: e.path, guard: e.guard }));
  }

  async handle(req: IncomingMessage, res: ServerResponse, url: URL, identify: (req: IncomingMessage) => Promise<PeerInfo>): Promise<void> {
    const reply = (status: number, body: unknown) => {
      const b = Buffer.from(JSON.stringify(body), "utf8");
      res.writeHead(status, { "content-type": "application/json; charset=utf-8", "content-length": b.length, "cache-control": "no-store" });
      res.end(b);
    };
    if (!this.core.enabled) return reply(404, { ok: false, error: "not found" });
    const rel = url.pathname.slice(LOCAL_PREFIX.length);
    let hit: { e: Entry; params: string[] } | null = null;
    for (const e of this.entries) {
      if (e.method !== req.method) continue;
      const m = e.pattern.exec(rel);
      if (m) { hit = { e, params: m.slice(1) }; break; }
    }
    if (!hit) return reply(404, { ok: false, error: "not found" });
    let body: Record<string, unknown> = {};
    const peerP = identify(req);
    peerP.catch(() => undefined);
    if (req.method === "POST") {
      if (req.headers["x-mc-dock"] !== "1" || !/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) {
        res.writeHead(403, { "content-type": "text/plain; charset=utf-8" });
        res.end("Forbidden");
        return;
      }
      const raw = await readLimited(req, LOCAL_BODY_MAX);
      if (raw === null) return reply(413, { ok: false, error: "too-large" });
      try {
        const o = raw.length ? JSON.parse(raw) : {};
        if (!o || typeof o !== "object" || Array.isArray(o)) return reply(400, { ok: false, error: "bad-request" });
        body = o;
      } catch { return reply(400, { ok: false, error: "bad-request" }); }
    }
    const peer = await peerP;
    const verdict = multiplayerPeerVerdict(hit.e.guard, peer);
    const refused = (v: string) => this.core.journal?.append({ ev: "local.refused", side: "peer", caller: callerOf(peer), route: `${hit!.e.method} ${hit!.e.path}`, verdict: v });
    if (verdict !== "allow") { void refused(verdict); return reply(403, { ok: false, error: verdict }); }
    const ctx: LocalCtx = { body, params: hit.params, query: url.searchParams, peer,
      approve: (action, subject) => mintHumanApproval(peer, action, subject, this.now(), { sealed: this.core.sealed }) };
    try {
      const out = await hit.e.handler(ctx);
      return reply(out.status, out.body);
    } catch (e) {
      if (e instanceof SchemaError) return reply(400, { ok: false, error: "bad-request", field: e.field });
      if (e instanceof LocalRouteError) {
        if (e.code === "app-only" || e.code === "no-approval") void refused(e.code);
        return reply(e.status, { ...e.extra, ok: false, error: e.code });
      }
      if (e instanceof TrustError) return reply(e.code === "unknown-peer" ? 404 : e.code === "no-approval" ? 403 : 409, { ok: false, error: e.code });
      if (e instanceof StoreError) return reply(e.code === "not-found" ? 404 : 409, { ok: false, error: e.code });
      if (e instanceof PersistError) return reply(503, { ok: false, error: "not-saved", cause: e.why, retry: true });
      if (e instanceof IdentityError) return reply(409, { ok: false, error: e.code });
      throw e;
    }
  }
}

function readLimited(req: IncomingMessage, max: number): Promise<string | null> {
  return new Promise((resolve) => {
    const chunks: Buffer[] = [];
    let size = 0;
    let over = false;
    req.on("data", (c: Buffer) => { size += c.length; if (size > max) over = true; else chunks.push(c); });
    req.on("end", () => resolve(over ? null : Buffer.concat(chunks).toString("utf8")));
    req.on("error", () => resolve(null));
  });
}

/** Raising trust, or content another person will see: only the app process when seals apply. */
export function appOnly(core: MultiplayerCore, c: LocalCtx): void {
  if (core.sealed && !(c.peer.kind === "human" && c.peer.supervisor === true)) throw new LocalRouteError(403, "app-only");
}

function need<T>(v: T | null, code = "no-approval"): T {
  if (v === null) throw new LocalRouteError(403, code);
  return v;
}

/** Core package routes: status, settings and pairing. */
function installCoreRoutes(r: LocalRoutes, core: MultiplayerCore): void {
  r.register("GET", "status", () => ({ status: 200, body: { ok: true, ...core.status() } }));
  r.register("POST", "settings", async (c) => {
    const patch = parseSettingsInput(c.body);
    // Answer review has no screen in the beta: it cannot be turned on.
    if (patch.reviewAnswers === true && core.beta) throw new LocalRouteError(409, "not-in-beta");
    const raises = patch.ownControl === true || patch.acceptRequests === true;
    if (raises) appOnly(core, c);
    need(c.approve("settings", "config"));
    if (patch.acceptRequests === true) need(c.approve("accept-requests", "config"));
    const before = core.store.config().acceptRequests;
    const { ownControlSeal: _seal, ...settings } = await core.setConfig(patch);
    if (patch.acceptRequests !== undefined && patch.acceptRequests !== before) {
      void core.journal.append({ ev: "settings.accept-requests", side: "peer", caller: callerOf(c.peer), content: { reason: patch.acceptRequests ? "on" : "off" } });
    }
    await core.store.persistConfig();
    return { status: 200, body: { ok: true, settings } };
  });
  // `linkEnded` (only when there is one): link invites a later try found refused (why, name and address only; memory
  // of this process).
  r.register("GET", "peers", () => {
    const ended = core.linkEnded();
    return { status: 200, body: { ok: true, peers: core.trust.list().map((p) => core.peerView(p)), ...(ended.length ? { linkEnded: ended } : {}) } };
  });
  r.register("POST", "peers/invite", async (c) => {
    const input = parseInviteInput(c.body, { sandbox: core.sandbox });
    if (!core.selfAddress) throw new LocalRouteError(409, "no-address");
    appOnly(core, c);
    const out = await core.invite(need(c.approve("invite", input.address)), input, callerOf(c.peer));
    return { status: 200, body: { ok: true, peer: core.peerView(out.peer), delivered: out.delivered, ...(out.hint ? { hint: out.hint } : {}) } };
  });
  r.register("POST", "peers/link", async (c) => {
    const { forLogin } = parseLinkInput(c.body);
    if (!core.selfAddress) throw new LocalRouteError(409, "no-address");
    appOnly(core, c);
    const out = await core.createLink(need(c.approve("invite-link", forLogin ? `link:${forLogin}` : "link")), callerOf(c.peer), forLogin);
    return { status: 200, body: { ok: true, link: out.link, expiresAt: out.expiresAt } };
  });
  r.register("POST", "peers/links/revoke", async (c) => {
    if (c.body && Object.keys(c.body).length) throw new SchemaError("body");
    const n = await core.revokeLinks(need(c.approve("revoke-links", "link")), callerOf(c.peer));
    return { status: 200, body: { ok: true, revoked: n } };
  });
  r.register("POST", "peers/join", async (c) => {
    const { link: text } = parseJoinInput(c.body);
    let link;
    try { link = parseInviteLink(text, core.nowMs()); } catch (e) {
      // Only the class of the refusal: the link text is never echoed back.
      if (e instanceof SchemaError && e.field === "link.expired") throw new LocalRouteError(409, "link-expired");
      if (e instanceof SchemaError) throw new LocalRouteError(400, "bad-link");
      throw e;
    }
    if (!core.selfAddress) throw new LocalRouteError(409, "no-address");
    appOnly(core, c);
    try {
      const out = await core.join(need(c.approve("invite", link.address)), link, callerOf(c.peer));
      return { status: 200, body: { ok: true, peer: core.peerView(out.peer), delivered: out.delivered, ...(out.hint ? { hint: out.hint } : {}),
        ...(out.already ? { already: true } : {}) } };
    } catch (e) {
      if (e instanceof LinkJoinError) throw new LocalRouteError(409, e.code);
      throw e;
    }
  });
  r.register("POST", "peers/accept", async (c) => {
    const { peerId, keyId } = parsePeerIdInput(c.body, ["keyId"]);
    if (typeof keyId !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(keyId)) throw new SchemaError("keyId");
    appOnly(core, c);
    const out = await core.accept(need(c.approve("accept", peerId)), peerId, keyId, callerOf(c.peer));
    return { status: 200, body: { ok: true, peer: core.peerView(out.peer), delivered: out.delivered } };
  });
  // The inviting side: the other person accepted, the human here compares their code (the key they saw by words).
  r.register("POST", "peers/confirm", async (c) => {
    const { peerId, keyId } = parsePeerIdInput(c.body, ["keyId", "identity", "tsLogin"]);
    if (typeof keyId !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(keyId)) throw new SchemaError("keyId");
    const identity = parseIdentity(c.body);
    appOnly(core, c);
    const p = await core.confirmPair(need(c.approve("confirm-pair", peerId)), peerId, keyId, callerOf(c.peer), identity ?? undefined);
    return { status: 200, body: { ok: true, peer: core.peerView(p) } };
  });
  // Invitations declined by this process: a retry after a failed write finds the pair already gone and only saves again.
  const declined = new Set<string>();
  r.register("POST", "peers/decline", async (c) => {
    const { peerId } = parsePeerIdInput(c.body);
    const p = core.trust.byId(peerId);
    if (!p && declined.has(peerId)) { await core.trust.persist(); return { status: 200, body: { ok: true } }; }
    if (!p || p.state !== "invited-in") throw new LocalRouteError(p ? 409 : 404, p ? "bad-state" : "unknown-peer");
    declined.add(peerId);
    await core.removePair(need(c.approve("decline", peerId)), peerId, callerOf(c.peer));
    return { status: 200, body: { ok: true } };
  });
  // Pairs whose state this process set and has not yet saved: a retry after a failed write only saves again.
  const unsaved = new Map<string, "paused" | "active">();
  for (const [path, s] of [["peers/pause", "paused"], ["peers/resume", "active"]] as const) {
    r.register("POST", path, async (c) => {
      const { peerId } = parsePeerIdInput(c.body);
      const cur = core.trust.byId(peerId);
      if (cur && cur.state === s && unsaved.get(peerId) === s) {
        await core.trust.persist();
        unsaved.delete(peerId);
        return { status: 200, body: { ok: true, peer: core.peerView(cur) } };
      }
      if (s === "active") {
        // Raising: only the app process, and in effect only once it is on disk.
        appOnly(core, c);
        const p = await core.resume(need(c.approve("resume", peerId)), peerId, callerOf(c.peer));
        return { status: 200, body: { ok: true, peer: core.peerView(p) } };
      }
      const p = core.trust.setState(need(c.approve("pause", peerId)), peerId, s);
      core.journalPeer("peer.paused", p, callerOf(c.peer));
      unsaved.set(peerId, s);
      await core.trust.persist();
      unsaved.delete(peerId);
      return { status: 200, body: { ok: true, peer: core.peerView(p) } };
    });
  }
  r.register("POST", "peers/confirm-key", async (c) => {
    const { peerId, keyId } = parsePeerIdInput(c.body, ["keyId", "identity", "tsLogin"]);
    if (typeof keyId !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(keyId)) throw new SchemaError("keyId");
    const identity = parseIdentity(c.body);
    appOnly(core, c);
    const p = await core.confirmKey(need(c.approve("confirm-key", peerId)), peerId, keyId, callerOf(c.peer), identity ?? undefined);
    return { status: 200, body: { ok: true, peer: core.peerView(p) } };
  });
  // Stage 1c: the role `own` (this Mac takes prompts from that Mac). Only a human on THIS Mac (the app process when
  // seals apply), only for an active pair of the same login, only with the key the human compared by words. Without
  // an installation key from the app the role is refused (`own-needs-stage-2`): a key file could be read by an agent.
  r.register("POST", "peers/own", async (c) => {
    const { peerId, keyId, on } = parsePeerIdInput(c.body, ["keyId", "on"]);
    if (typeof on !== "boolean") throw new SchemaError("on");
    if (!on) {
      const p = core.trust.dropOwn(peerId);
      if (!p) throw new LocalRouteError(404, "unknown-peer");
      await core.trust.persist();
      void core.journal.append({ ev: "peer.own-dropped", side: "peer", peer: { login: p.login, displayName: p.displayName } });
      return { status: 200, body: { ok: true, peer: core.peerView(p) } };
    }
    if (typeof keyId !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(keyId)) throw new SchemaError("keyId");
    if (!core.ownReady) throw new LocalRouteError(409, "own-needs-stage-2");
    appOnly(core, c);
    const p = await core.grantOwn(need(c.approve("own", peerId)), peerId, keyId);
    void core.journal.append({ ev: "peer.own-granted", side: "peer", peer: { login: p.login, displayName: p.displayName } });
    return { status: 200, body: { ok: true, peer: core.peerView(p) } };
  });
  // Etap 1: Reconnect overwrites a pair in place (same pair id, key and conversation) and asks the other Mac to pair
  // again with an ordinary request (its person sees a card). Raising: only the app process (approval `reconnect`).
  // The answer waits on the other Mac at most OWN_PEER_TIMEOUT_MS (PEER_WAIT_ROUTES); not reached = tried again.
  r.register("POST", "peers/reconnect", async (c) => {
    const { peerId } = parsePeerIdInput(c.body);
    appOnly(core, c);
    const out = await core.reconnect(need(c.approve("reconnect", peerId)), peerId, callerOf(c.peer));
    return { status: 200, body: { ok: true, peer: core.peerView(out.peer), state: out.state } };
  });
  // Etap 5: which Macs of the same network answer as modularOS (the app reads the list from `tailscale status`). Only the
  // app process; nothing is recorded and nothing is sent but the two reads (key route, agent card).
  r.register("POST", "peers/nearby", async (c) => {
    const { addresses } = parseNearbyInput(c.body, { sandbox: core.sandbox }, NEARBY_MAX);
    appOnly(core, c);
    return { status: 200, body: { ok: true, nearby: await core.nearby(addresses) } };
  });
  // Etap 5: which key answers at a pair's address now (the app compares it with the key it is about to trust and with
  // its own `tailscale whois`). Only the app process; a read.
  r.register("POST", "peers/identity", async (c) => {
    const { peerId } = parsePeerIdInput(c.body);
    appOnly(core, c);
    const { peer, proof } = await core.proveAt(peerId);
    return { status: 200, body: { ok: true, peerId, address: peer.address,
      ...(proof.kind === "proven" ? { proven: true, keyId: proof.keyId } : { proven: false, why: proof.kind === "absent" ? "absent" : "no-proof" }) } };
  });
  // Pairs removed by this process: a retry after a failed write finds the pair already gone and only saves again.
  const removed = new Set<string>();
  r.register("POST", "peers/remove", async (c) => {
    const { peerId } = parsePeerIdInput(c.body);
    if (!core.trust.byId(peerId) && removed.has(peerId)) {
      await Promise.all([core.store.persistInbox(), core.trust.persist()]);
      return { status: 200, body: { ok: true } };
    }
    const a = need(c.approve("remove", peerId));
    if (!core.trust.byId(peerId)) throw new LocalRouteError(404, "unknown-peer");
    removed.add(peerId);
    await core.removePair(a, peerId, callerOf(c.peer));
    return { status: 200, body: { ok: true } };
  });
}
