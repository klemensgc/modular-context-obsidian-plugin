/** Multiplayer: an agent of this Mac asks a paired person a question, and nothing leaves until the person here decides.
 *
 *  The agent records a request (`agent/ask`); the service previews it (masking, strong secret blocks) and keeps it in
 *  memory as `waiting`. Only the app process sends it (`agent/ask/{id}/send`) or declines it; the send previews the same
 *  draft again and goes only when the content hash is unchanged. The session that asked is never taken from the
 *  request body: it comes from the caller's identity (the session id in the agent's argv) or from the process chain of
 *  the caller (`FlowHost.sessionOfChain`), and an answer goes back only to that session, pasted without Enter.
 *
 *  Off by default (`agentAsks` in `agent-asks.json` next to the other Multiplayer files): while off the three agent
 *  routes answer 404, waiting requests are dropped and no answer is pasted into a session. Turning it on is written
 *  before it counts and only the app process may do it; turning it off is open to any human and holds at once.
 *
 *  Limits: one waiting request per session, five per Mac, a quiet period for a session after a decline, and a daily
 *  cap of requests per Mac (kept on disk, so a restart does not reset it). Every send leaves a journal line and an
 *  entry in the trail the app lists (`agent/asks` → `sent`). Requests themselves live in memory (lost on restart). */
import { randomBytes } from "node:crypto";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import type { MultiplayerCore } from "./core";
import { AtomicJsonFile, PersistError, persistCause, readJsonFile } from "./fsx";
import type { FlowHost } from "./host";
import { OutboundError, parseDraft, type Outbound, type OutboundDraft, type Preview } from "./outbound";
import { isObj, SchemaError } from "./schema";
import { outboundLabel, type OutboundTask } from "./types";

export const AGENT_ASKS_FILE = "agent-asks.json";
/** Waiting requests one session may have. */
export const ASK_PENDING_PER_SESSION = 1;
/** Waiting requests of all sessions of this Mac. */
export const ASK_PENDING_PER_MAC = 5;
/** After a decline the same session may not ask again for this long. */
export const ASK_QUIET_MS = 10 * 60 * 1000;
/** Requests agents of this Mac may record in 24 hours. */
export const ASK_DAY_MAX = 20;
/** A request nobody decided on expires after this long. */
export const ASK_TTL_MS = 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
const TRAIL_MAX = 200;
const TRAIL_KEEP_MS = 30 * DAY_MS;
/** Finished requests kept in memory for `check_request`. */
const FINISHED_KEEP = 50;
const NAME_MAX = 64;

export type AskState = "waiting" | "sent" | "declined" | "expired" | "withdrawn";

export interface AgentAsk {
  id: string;
  /** The session that asked (resolved by the service, never from the body). */
  sid: string;
  createdAt: number;
  draft: OutboundDraft;
  preview: Preview;
  state: AskState;
  decidedAt: number | null;
  outboundId: string | null;
}

interface TrailEntry { outId: string; askId: string; sid: string; to: string; at: number }
interface Saved { v: 1; on: boolean; created: number[]; sent: TrailEntry[] }

const ID_RE = /^mpa_[0-9a-f]{24}$/;

/** Characters that never reach an agent in a name chosen by another person. */
const cleanName = (s: string): string => s.replace(/[\u0000-\u001f\u007f-\u009f​-‏‪-‮⁦-⁩؜﻿]/g, " ").trim().slice(0, NAME_MAX);

export class AgentAsks {
  private readonly asks = new Map<string, AgentAsk>();
  private readonly quietUntil = new Map<string, number>();
  private saved: Saved = { v: 1, on: false, created: [], sent: [] };
  private readonly file: AtomicJsonFile;
  private loaded = false;

  constructor(private readonly core: MultiplayerCore, private readonly outbound: Outbound, private readonly host: FlowHost,
    private readonly now: () => number) {
    this.file = new AtomicJsonFile(join(core.store.dir, AGENT_ASKS_FILE));
  }

  async load(): Promise<void> {
    const raw = await readJsonFile(join(this.core.store.dir, AGENT_ASKS_FILE), this.now);
    this.saved = parseSaved(raw);
    this.loaded = true;
  }

  /** The service setting; false until loaded. */
  get on(): boolean { return this.loaded && this.saved.on; }

  /** Turning on counts only once it is on disk (PersistError = nothing changed). Turning off holds at once and drops
   *  every waiting request; a failed write is reported and the setting stays off in this process. */
  async setOn(on: boolean): Promise<void> {
    if (on) { await this.persist({ on: true }); return; }
    this.saved = { ...this.saved, on: false };
    const now = this.now();
    for (const a of this.asks.values()) if (a.state === "waiting") { a.state = "withdrawn"; a.decidedAt = now; }
    await this.persist({ on: false });
  }

  /** An outgoing task that came from an agent's request this Mac sent (its answer may be pasted into that session). */
  sentFromAsk(outId: string): boolean {
    return this.on && this.saved.sent.some((e) => e.outId === outId);
  }

  /** The session of the caller: the session id in the agent's argv, or the board row whose process is in the caller's
   *  chain. Both known and different, or neither on the board: null. */
  sessionOf(peer: PeerInfo): string | null {
    if (peer.remote) return null;
    const rows = new Set(this.host.sessions().map((s) => s.sid));
    const found = new Set<string>();
    if (peer.agentSid && rows.has(peer.agentSid)) found.add(peer.agentSid);
    const chain = peer.chain?.length ? peer.chain : peer.pid ? [peer.pid] : [];
    const byChain = chain.length && this.host.sessionOfChain ? this.host.sessionOfChain(chain) : null;
    if (byChain && rows.has(byChain)) found.add(byChain);
    return found.size === 1 ? [...found][0] : null;
  }

  /** People an agent may ask: confirmed pairs of other people, name and pair state only. */
  people(): { id: string; name: string; state: string }[] {
    const self = this.core.selfLogin;
    return this.core.trust.list()
      .filter((p) => !p.untrusted && !!p.key && (p.state === "active" || p.state === "paused") && !(self && p.login === self))
      .map((p) => ({ id: p.peerId, name: cleanName(p.displayName) || "Unnamed", state: p.state }));
  }

  /** An agent records a request. Nothing is queued: it waits for the person here. */
  async propose(body: unknown, peer: PeerInfo): Promise<AgentAsk> {
    if (!isObj(body) || Object.keys(body).some((k) => k !== "to" && k !== "quote")) throw new SchemaError("body");
    const draft = parseDraft({ to: body.to, kind: "ask-person", quote: body.quote }, { allowReturnTo: false });
    const sid = this.sessionOf(peer);
    if (!sid) throw new OutboundError(409, "no-session");
    const now = this.now();
    this.expire(now);
    const quiet = this.quietUntil.get(sid) ?? 0;
    if (now < quiet) throw new OutboundError(409, "declined-recently", { retryAfter: Math.ceil((quiet - now) / 1000) });
    const p = this.core.trust.byId(draft.to);
    const self = this.core.selfLogin;
    if (p && self && p.login === self) throw new OutboundError(409, "own-mac");
    const waiting = [...this.asks.values()].filter((a) => a.state === "waiting");
    const mine = waiting.filter((a) => a.sid === sid);
    // The same question again (an agent retrying) is the request already waiting, not a new one.
    const same = mine.find((a) => a.draft.to === draft.to && a.draft.quote === draft.quote);
    if (same) return same;
    if (mine.length >= ASK_PENDING_PER_SESSION) throw new OutboundError(409, "one-pending");
    if (waiting.length >= ASK_PENDING_PER_MAC) throw new OutboundError(409, "too-many-pending");
    const created = this.saved.created.filter((t) => now - t < DAY_MS);
    if (created.length >= ASK_DAY_MAX) throw new OutboundError(429, "daily-limit", { retryAfter: Math.ceil((created[0] + DAY_MS - now) / 1000) });
    const withReturn: OutboundDraft = { ...draft, returnTo: sid };
    const preview = await this.outbound.preview(withReturn, null, { fromAgentAsk: true });
    if (preview.blocked) throw new OutboundError(422, "strong-secret");
    // The count is on disk before the request exists (503 `not-saved` = no request).
    await this.persist((cur) => ({ created: [...cur.created.filter((t) => now - t < DAY_MS), now] }));
    // Another request of this session (or of this Mac) may have been recorded while the count was written.
    const now2 = [...this.asks.values()].filter((x) => x.state === "waiting");
    if (now2.some((x) => x.sid === sid)) throw new OutboundError(409, "one-pending");
    if (now2.length >= ASK_PENDING_PER_MAC) throw new OutboundError(409, "too-many-pending");
    const a: AgentAsk = { id: `mpa_${randomBytes(12).toString("hex")}`, sid, createdAt: now, draft: withReturn, preview, state: "waiting", decidedAt: null, outboundId: null };
    this.asks.set(a.id, a);
    this.prune();
    void this.core.journal.append({ ev: "agent-ask.proposed", side: "out", kind: "ask-person", caller: "agent",
      peer: p ? { login: p.login, displayName: p.displayName } : null, content: { quote: preview.exact.quote } });
    return a;
  }

  /** The caller's own request; another session's request is not found. */
  ownAsk(id: string, peer: PeerInfo): AgentAsk {
    const sid = this.sessionOf(peer);
    if (!sid) throw new OutboundError(409, "no-session");
    this.expire(this.now());
    const a = ID_RE.test(id) ? this.asks.get(id) : undefined;
    if (!a || a.sid !== sid) throw new OutboundError(404, "unknown-request");
    return a;
  }

  /** What an agent may read about its request: states only, never the text of anyone. */
  agentView(a: AgentAsk): object {
    const p = this.core.trust.byId(a.draft.to);
    const t: OutboundTask | null = a.outboundId ? this.core.store.getOutbound(a.outboundId) : null;
    return { id: a.id, state: a.state, to: p ? cleanName(p.displayName) : null, createdAt: a.createdAt,
      request: t ? outboundLabel(t) : null,
      answer: t?.state === "answered" ? (t.delivery === "delivered-to-agent" ? "pasted" : t.delivery === "pending" ? "pending" : "card") : null };
  }

  /** The app's list: every request with its exact text and the session name from the board, plus the trail of sends. */
  list(): { enabled: boolean; asks: object[]; sent: object[] } {
    this.expire(this.now());
    const names = new Map(this.host.sessions().map((s) => [s.sid, s.name]));
    const asks = [...this.asks.values()].sort((a, b) => b.createdAt - a.createdAt).map((a) => {
      const p = this.core.trust.byId(a.draft.to);
      return { id: a.id, state: a.state, session: { sid: a.sid, name: names.get(a.sid)?.slice(0, 80) ?? null },
        to: { peerId: a.draft.to, displayName: p?.displayName ?? null }, quote: a.preview.exact.quote, masked: a.preview.masked,
        confirm: a.preview.confirm, contentHash: a.preview.contentHash, createdAt: a.createdAt, decidedAt: a.decidedAt, outboundId: a.outboundId };
    });
    const sent = [...this.saved.sent].sort((a, b) => b.at - a.at).map((e) => ({ outboundId: e.outId, askId: e.askId, sid: e.sid, to: e.to, at: e.at }));
    return { enabled: this.on, asks, sent };
  }

  /** The person here sends the request: the same draft is previewed again and goes only with the same content hash. */
  async send(id: string, confirm: unknown): Promise<OutboundTask> {
    this.expire(this.now());
    const a = ID_RE.test(id) ? this.asks.get(id) : undefined;
    if (!a) throw new OutboundError(404, "unknown-request");
    if (a.state !== "waiting") throw new OutboundError(409, "bad-state");
    const fresh = await this.outbound.preview(a.draft, null, { fromAgentAsk: true });
    if (fresh.blocked || !fresh.previewToken) throw new OutboundError(409, "strong-secret");
    if (fresh.contentHash !== a.preview.contentHash) throw new OutboundError(409, "content-changed");
    const t = await this.outbound.sendDurable(fresh.previewToken, confirm);
    a.state = "sent";
    a.decidedAt = this.now();
    a.outboundId = t.id;
    const entry: TrailEntry = { outId: t.id, askId: a.id, sid: a.sid, to: a.draft.to, at: a.decidedAt };
    const keep = this.saved.sent.filter((e) => a.decidedAt! - e.at < TRAIL_KEEP_MS).slice(-(TRAIL_MAX - 1));
    this.saved = { ...this.saved, sent: [...keep, entry] };
    // The task is already on disk and queued; a failed trail write is retried with the next change.
    void this.file.write(() => this.saved);
    const p = this.core.trust.byId(a.draft.to);
    void this.core.journal.append({ ev: "agent-ask.sent", side: "out", taskId: t.id, kind: "ask-person", caller: "app",
      peer: p ? { login: p.login, displayName: p.displayName } : null, content: { quote: a.preview.exact.quote } });
    return t;
  }

  /** The person here declines: the session stays quiet for a while. */
  decline(id: string): AgentAsk {
    this.expire(this.now());
    const a = ID_RE.test(id) ? this.asks.get(id) : undefined;
    if (!a) throw new OutboundError(404, "unknown-request");
    if (a.state !== "waiting") throw new OutboundError(409, "bad-state");
    a.state = "declined";
    a.decidedAt = this.now();
    this.quietUntil.set(a.sid, a.decidedAt + ASK_QUIET_MS);
    void this.core.journal.append({ ev: "agent-ask.declined", side: "out", kind: "ask-person", caller: "app" });
    return a;
  }

  private expire(now: number): void {
    for (const a of this.asks.values()) if (a.state === "waiting" && now - a.createdAt >= ASK_TTL_MS) { a.state = "expired"; a.decidedAt = now; }
  }

  private prune(): void {
    const done = [...this.asks.values()].filter((a) => a.state !== "waiting").sort((a, b) => a.createdAt - b.createdAt);
    for (const a of done.slice(0, Math.max(0, done.length - FINISHED_KEEP))) this.asks.delete(a.id);
  }

  /** Writes the current state with `patch` and applies the patch in memory once it is on disk (PersistError = not
   *  applied). The snapshot is taken when the write runs, so a change saved in between is never overwritten. */
  private async persist(patch: Partial<Saved> | ((cur: Saved) => Partial<Saved>)): Promise<void> {
    let next: Saved = this.saved;
    try {
      await this.file.commit(() => (next = { ...this.saved, ...(typeof patch === "function" ? patch(this.saved) : patch) }), () => { this.saved = next; });
    } catch (e) { throw new PersistError(persistCause(e)); }
  }
}

function parseSaved(raw: unknown): Saved {
  if (!isObj(raw) || raw.v !== 1) return { v: 1, on: false, created: [], sent: [] };
  const created = Array.isArray(raw.created) ? raw.created.filter((t): t is number => typeof t === "number" && Number.isFinite(t)).slice(-ASK_DAY_MAX * 2) : [];
  const sent = Array.isArray(raw.sent) ? raw.sent.filter((e): e is TrailEntry => isObj(e) && typeof e.outId === "string" && typeof e.askId === "string"
    && typeof e.sid === "string" && typeof e.to === "string" && typeof e.at === "number").slice(-TRAIL_MAX) : [];
  return { v: 1, on: raw.on === true, created, sent };
}
