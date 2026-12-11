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
 *  entry in the trail the app lists (`agent/asks` → `sent`). Requests themselves live in memory (lost on restart).
 *
 *  Etap 4, `/ask` from the terminal (`modularos ask`): the session is the one the `modularos` verdict found, the person
 *  is named by the first words of the question (a confirmed pair of another person, `resolvePerson`, `ask-match.ts`).
 *  A question the person typed and the service vouched for (`ask-typed.ts`) is sent at once (`sendTyped`, mode
 *  `typed`); any other is a request that waits for "Send" here with the limits above (mode `agent`). Such questions
 *  carry no `returnTo`:
 *  nothing is pasted, the answer is handed once to the command that waits in the asking session (`returnAnswer`,
 *  recorded on disk before the text leaves), and only to a session that asks permission questions. The trail keeps
 *  the session of every sent question, so a restart does not lose who waits for it. */
import { randomBytes } from "node:crypto";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import type { MultiplayerCore } from "./core";
import { AtomicJsonFile, PersistError, persistCause, readJsonFile } from "./fsx";
import type { FlowHost } from "./host";
import { OutboundError, parseDraft, type Outbound, type OutboundDraft, type Preview } from "./outbound";
import { isObj, needsUpdate, SchemaError } from "./schema";
import { outboundLabel, type OutboundTask, type PeerRecord } from "./types";
import { sessionTitle } from "../core/dock-model";
import { ASK_FINAL, askStage, safeAskName, type AskPosition } from "./ask-line";
import { matchAskPerson } from "./ask-match";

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
export const ASK_TTL_MS = 24 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
const TRAIL_MAX = 200;
const TRAIL_KEEP_MS = 30 * DAY_MS;
/** Finished requests kept in memory for `check_request`. */
const FINISHED_KEEP = 50;
const NAME_MAX = 64;

export type AskState = "waiting" | "sent" | "declined" | "expired" | "withdrawn";
/** `typed`: the person typed `/ask` and the service vouched for it (sent without a click); `agent`: everything else. */
export type AskMode = "agent" | "typed";
/** Longest question `modularos ask` takes (stdin or a typed `/ask`). */
export const ASK_COMMAND_TEXT_MAX = 4000;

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
  /** Etap 4: how the question came (absent = `agent`, the MCP path). */
  mode?: AskMode;
  /** Etap 4: asked through `modularos ask` (the answer goes to the waiting command, never pasted). */
  command?: boolean;
}

/** `mode`, `command`, `returned` (etap 4, optional: an older build skips them): how it was asked, through the command,
 *  and when its answer was handed to the waiting command (once). */
interface TrailEntry { outId: string; askId: string; sid: string; to: string; at: number; mode?: AskMode; command?: boolean; returned?: number }

/** Why a person named in `modularos ask` cannot be asked (codes; the command holds the sentences). */
export type PersonRefusal = "no-person" | "unknown-person" | "ambiguous-person" | "no-question" | "too-long" | "paused" | "update-needed" | "not-connected";

/** A person as `modularos people` shows them: a safe name and a state from a closed list. */
export type PersonState = "connected" | "asleep or offline" | "app closed" | "needs reconnect" | "update needed" | "paused" | "waiting to connect";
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

  /** Etap 4: people `modularos people` lists and `/ask` may name: pairs of other people (not this login), each with a
   *  safe name (`safeAskName`) and a state from the last contact (no network probe). */
  peopleView(): { name: string; state: PersonState }[] {
    const outs = this.core.store.listOutbound();
    return this.askablePairs()
      .map((p) => ({ name: safeAskName(p.displayName) || "Unnamed", state: this.personState(p, outs) }))
      .slice(0, 50);
  }

  /** Pairs `/ask` may name and `modularos people` lists: other people only. This login's own Macs (same login, or the
   *  "own" role) are not people to ask; an own Mac on another login is paired as a person and stays one. */
  private askablePairs(): PeerRecord[] {
    const self = this.core.selfLogin;
    return this.core.trust.list()
      .filter((p) => !!p.key && !(self && p.login === self) && !this.core.ownRoleValid(p) && p.state !== "invited-out" && p.state !== "invited-in");
  }

  /** Names a refusal may list: the people `modularos people` shows (at most 8). */
  askableNames(): string[] {
    return [...new Set(this.askablePairs().map((p) => safeAskName(p.displayName)).filter(Boolean))].slice(0, 8);
  }

  private personState(p: PeerRecord, outs: OutboundTask[]): PersonState {
    if (needsUpdate(p)) return "update needed";
    if (p.gone || p.repairInviteId) return "needs reconnect";
    if (p.untrusted || p.state === "unconfirmed" || p.state === "key-changed") return "waiting to connect";
    if (p.state === "paused") return "paused";
    if (p.state !== "active") return "waiting to connect";
    // The newest question still waiting for that Mac says what the last try found.
    const w = outs.filter((t) => t.peerId === p.peerId && (t.state === "queued" || t.state === "waiting-for-peer" || t.state === "held") && t.lastTry)
      .sort((a, b) => b.createdAt - a.createdAt)[0];
    const why = w?.lastTry?.why;
    return why === "offline" ? "asleep or offline" : why === "closed" ? "app closed" : why === "repair" ? "needs reconnect" : why === "update" ? "update needed" : "connected";
  }

  /** Etap 4: the person named at the start of a `/ask` text and the question after the name (`matchAskPerson`: the
   *  whole name or whole words of it, without case or diacritics, generic Mac words never alone; the longest wins). */
  resolvePerson(args: string): { peerId: string; name: string; question: string } | PersonRefusal {
    const r = this.resolve(args);
    return "refusal" in r ? r.refusal : r;
  }

  /** `resolvePerson` with the names a refusal may list (the candidates when ambiguous, everyone askable when unknown). */
  resolve(args: string): { peerId: string; name: string; question: string } | { refusal: PersonRefusal; names: string[] } {
    const text = args.replace(/\r\n?/g, "\n").trim();
    if (!text) return { refusal: "no-person", names: this.askableNames() };
    const m = matchAskPerson(text, this.askablePairs().map((p) => ({ peerId: p.peerId, name: safeAskName(p.displayName) })));
    if ("refusal" in m) return { refusal: m.refusal, names: m.refusal === "unknown-person" ? this.askableNames() : m.names.slice(0, 8) };
    if (!m.question) return { refusal: "no-question", names: [] };
    if ([...m.question].length > ASK_COMMAND_TEXT_MAX) return { refusal: "too-long", names: [] };
    const p = this.core.trust.byId(m.peerId)!;
    if (needsUpdate(p)) return { refusal: "update-needed", names: [] };
    if (p.state === "paused") return { refusal: "paused", names: [] };
    if (p.untrusted || p.state !== "active") return { refusal: "not-connected", names: [] };
    return m;
  }

  /** A refusal of `resolve` as the error the routes turn into a code (with the names, when there are any). */
  private refuse(r: { refusal: PersonRefusal; names: string[] }): OutboundError {
    return new OutboundError(409, r.refusal, r.names.length ? { names: r.names } : {});
  }

  /** Etap 4, `modularos ask PERSON` (question on stdin) or a typed `/ask` without the service's consent: a request that
   *  waits for "Send" here, under the same limits as every agent's request. Nothing is pasted back. */
  async proposeFromCommand(sid: string, args: string, mode: AskMode = "agent"): Promise<AgentAsk> {
    const who = this.resolve(args);
    if ("refusal" in who) throw this.refuse(who);
    return this.proposeFor(sid, { to: who.peerId, kind: "ask-person", quote: who.question, attachment: null, returnTo: null }, { command: true, mode });
  }

  /** Etap 4: a `/ask` the person typed, with the service's consent for this one send: previewed (a strong secret blocks,
   *  a masked part leaves masked) and sent at once, on disk before it is queued. */
  async sendTyped(sid: string, args: string): Promise<{ ask: AgentAsk; task: OutboundTask; masked: number }> {
    const who = this.resolve(args);
    if ("refusal" in who) throw this.refuse(who);
    const draft: OutboundDraft = { to: who.peerId, kind: "ask-person", quote: who.question, attachment: null, returnTo: null };
    const preview = await this.outbound.preview(draft, null, { fromAgentAsk: true });
    if (preview.blocked || !preview.previewToken) throw new OutboundError(422, "strong-secret");
    // The person typed this text and the service vouched for it: that is the consent to the masked text too.
    const t = await this.outbound.sendDurable(preview.previewToken, preview.confirm);
    const now = this.now();
    const a: AgentAsk = { id: `mpa_${randomBytes(12).toString("hex")}`, sid, createdAt: now, draft, preview, state: "sent", decidedAt: now,
      outboundId: t.id, mode: "typed", command: true };
    this.asks.set(a.id, a);
    this.prune();
    this.trail(a, t);
    const p = this.core.trust.byId(draft.to);
    void this.core.journal.append({ ev: "agent-ask.typed", side: "out", taskId: t.id, kind: "ask-person", caller: "agent",
      peer: p ? { login: p.login, displayName: p.displayName } : null, content: { quote: preview.exact.quote } });
    return { ask: a, task: t, masked: preview.masked.hits };
  }

  /** Etap 4: the newest question of a session asked through the command whose answer was not handed back yet, as the
   *  command sees it (code, minutes, safe name); null = none. A waiting request is in memory; a sent one is found in
   *  the trail on disk, so a restart does not lose it. */
  position(sid: string): { askId: string; outId: string | null; pos: AskPosition; name: string } | null {
    const now = this.now();
    this.expire(now);
    const k = sid.toLowerCase();
    const mem = [...this.asks.values()].filter((a) => a.command && a.sid.toLowerCase() === k).sort((a, b) => b.createdAt - a.createdAt)[0];
    const trail = [...this.saved.sent].filter((e) => e.command && e.sid.toLowerCase() === k).sort((a, b) => b.at - a.at)[0];
    const nameOf = (peerId: string) => safeAskName(this.core.trust.byId(peerId)?.displayName ?? "");
    if (mem && (!trail || mem.createdAt >= trail.at || mem.outboundId === trail.outId)) {
      if (mem.state !== "sent") {
        const stage = mem.state === "waiting" ? "needs-send" : mem.state === "expired" ? "expired" : mem.state === "declined" ? "declined" : "not-sent";
        return { askId: mem.id, outId: null, pos: { stage }, name: nameOf(mem.draft.to) };
      }
    }
    if (!trail || trail.returned) return null;
    const t = this.core.store.getOutbound(trail.outId);
    if (!t) return { askId: trail.askId, outId: trail.outId, pos: { stage: "failed" }, name: nameOf(trail.to) };
    const p = this.core.trust.byId(t.peerId);
    const byHand = typeof p?.peerProtocol === "number" && p.peerProtocol < 2;
    return { askId: trail.askId, outId: t.id, pos: askStage(t, now, { byHand }), name: nameOf(t.peerId) };
  }

  /** Etap 4: the answer of a sent question, handed once to the command that waits in the asking session. Recorded on
   *  disk first (`returned`, and on the task `delivered-to-agent` / `returned`); a failed write gives no text (the
   *  answer stays in the conversation). A session that skips permission questions, or whose mode is not known, gets
   *  no text from another person. */
  async returnAnswer(sid: string, outId: string): Promise<{ text: string; from: string; viaAgent: boolean } | "permissions" | "not-saved" | "returned" | null> {
    const k = sid.toLowerCase();
    const e = this.saved.sent.find((x) => x.outId === outId && x.command && x.sid.toLowerCase() === k);
    if (!e) return null;
    if (e.returned) return "returned";
    const t = this.core.store.getOutbound(outId);
    if (!t || t.state !== "answered" || !t.answer || typeof t.answer.text !== "string") return null;
    const s = this.host.sessions().find((x) => x.sid.toLowerCase() === k);
    if (!s || !s.permissionMode || s.permissionMode === "bypassPermissions") return "permissions";
    const now = this.now();
    try {
      await this.file.commit(() => {
        const sent = this.saved.sent.map((x) => x.outId === outId ? { ...x, returned: now } : x);
        return { ...this.saved, sent };
      }, () => { this.saved = { ...this.saved, sent: this.saved.sent.map((x) => x.outId === outId ? { ...x, returned: now } : x) }; });
      await this.core.store.commitOutbound(outId, { delivery: "delivered-to-agent", deliveryNote: "returned", deliveryAt: now }, { expectState: "answered" });
    } catch { return "not-saved"; }
    void this.core.journal.append({ ev: "out.delivery", side: "out", taskId: outId, kind: t.kind, content: { reason: "delivered-to-agent returned" } });
    const p = this.core.trust.byId(t.peerId);
    return { text: t.answer.text, from: safeAskName(p?.displayName ?? ""), viaAgent: t.answer.viaAgent === true || t.executorKind === "superagent" };
  }

  /** Etap 4: the command stopped waiting (Ctrl+C) before "Send": the request is withdrawn and the pill goes away. A
   *  sent question stays (its answer goes to the conversation). */
  withdraw(sid: string): "withdrawn" | "kept" | "none" {
    const k = sid.toLowerCase();
    const a = [...this.asks.values()].filter((x) => x.command && x.sid.toLowerCase() === k && x.state === "waiting").sort((x, y) => y.createdAt - x.createdAt)[0];
    if (a) { a.state = "withdrawn"; a.decidedAt = this.now(); return "withdrawn"; }
    return this.position(sid) ? "kept" : "none";
  }

  /** Etap 4: requests waiting for "Send" (the menu bar counter). */
  waitingCount(): number {
    this.expire(this.now());
    return [...this.asks.values()].filter((a) => a.state === "waiting").length;
  }

  /** Etap 4: the pairs that have a request waiting for "Send" (a dot at the person in the People column). */
  waitingPeers(): string[] {
    this.expire(this.now());
    return [...new Set([...this.asks.values()].filter((a) => a.state === "waiting").map((a) => a.draft.to))].sort();
  }

  /** Etap 4: requests waiting for "Send" to one pair, for its conversation (the app shows a "Send" pill). */
  waitingFor(peerId: string): AgentAsk[] {
    this.expire(this.now());
    return [...this.asks.values()].filter((a) => a.state === "waiting" && a.draft.to === peerId);
  }

  /** Etap 4: how an outgoing task was asked (`thread`): by an agent or `/ask` of a session of this Mac. */
  askOf(outId: string): { sid: string; mode: AskMode; command: boolean; returned: boolean } | null {
    const e = this.saved.sent.find((x) => x.outId === outId);
    return e ? { sid: e.sid, mode: e.mode ?? "agent", command: e.command === true, returned: !!e.returned } : null;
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
    return this.proposeFor(sid, { ...draft, returnTo: sid }, {});
  }

  /** A request of session `sid` (resolved by the service) with the limits; `draft.returnTo` is the session the answer
   *  is pasted into (the MCP path) or null (etap 4: the command waits for it). */
  private async proposeFor(sid: string, draft: OutboundDraft, o: { command?: boolean; mode?: AskMode }): Promise<AgentAsk> {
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
    const same = mine.find((a) => a.draft.to === draft.to && a.draft.quote === draft.quote && a.draft.returnTo === draft.returnTo);
    if (same) return same;
    if (mine.length >= ASK_PENDING_PER_SESSION) throw new OutboundError(409, "one-pending");
    if (waiting.length >= ASK_PENDING_PER_MAC) throw new OutboundError(409, "too-many-pending");
    const created = this.saved.created.filter((t) => now - t < DAY_MS);
    if (created.length >= ASK_DAY_MAX) throw new OutboundError(429, "daily-limit", { retryAfter: Math.ceil((created[0] + DAY_MS - now) / 1000) });
    const preview = await this.outbound.preview(draft, null, { fromAgentAsk: true });
    if (preview.blocked) throw new OutboundError(422, "strong-secret");
    // The count is on disk before the request exists (503 `not-saved` = no request).
    await this.persist((cur) => ({ created: [...cur.created.filter((t) => now - t < DAY_MS), now] }));
    // Another request of this session (or of this Mac) may have been recorded while the count was written.
    const now2 = [...this.asks.values()].filter((x) => x.state === "waiting");
    if (now2.some((x) => x.sid === sid)) throw new OutboundError(409, "one-pending");
    if (now2.length >= ASK_PENDING_PER_MAC) throw new OutboundError(409, "too-many-pending");
    const a: AgentAsk = { id: `mpa_${randomBytes(12).toString("hex")}`, sid, createdAt: now, draft, preview, state: "waiting", decidedAt: null, outboundId: null,
      ...(o.command ? { command: true, mode: o.mode ?? "agent" } : {}) };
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
    // The session's short title, without the project in front (`sessionTitle`, the rule of every Multiplayer list).
    const names = new Map(this.host.sessions().map((s) => [s.sid, sessionTitle(s.name, s.cwd).title]));
    const asks = [...this.asks.values()].sort((a, b) => b.createdAt - a.createdAt).map((a) => {
      const p = this.core.trust.byId(a.draft.to);
      return { id: a.id, state: a.state, session: { sid: a.sid, name: names.get(a.sid)?.slice(0, 80) ?? null },
        to: { peerId: a.draft.to, displayName: p?.displayName ?? null }, quote: a.preview.exact.quote, masked: a.preview.masked,
        confirm: a.preview.confirm, contentHash: a.preview.contentHash, createdAt: a.createdAt, decidedAt: a.decidedAt, outboundId: a.outboundId,
        ...(a.command ? { mode: a.mode ?? "agent", command: true } : {}) };
    });
    const sent = [...this.saved.sent].sort((a, b) => b.at - a.at).map((e) => ({ outboundId: e.outId, askId: e.askId, sid: e.sid, to: e.to, at: e.at,
      ...(e.mode ? { mode: e.mode } : {}), ...(e.command ? { command: true } : {}), ...(e.returned ? { returned: e.returned } : {}) }));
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
    this.trail(a, t);
    const p = this.core.trust.byId(a.draft.to);
    void this.core.journal.append({ ev: "agent-ask.sent", side: "out", taskId: t.id, kind: "ask-person", caller: "app",
      peer: p ? { login: p.login, displayName: p.displayName } : null, content: { quote: a.preview.exact.quote } });
    return t;
  }

  /** A sent request in the trail the app lists (and, etap 4, the session the waiting command finds after a restart).
   *  The task is already on disk and queued; a failed trail write is retried with the next change. */
  private trail(a: AgentAsk, t: OutboundTask): void {
    const at = a.decidedAt ?? this.now();
    const entry: TrailEntry = { outId: t.id, askId: a.id, sid: a.sid, to: a.draft.to, at, ...(a.mode ? { mode: a.mode } : {}), ...(a.command ? { command: true } : {}) };
    const keep = this.saved.sent.filter((e) => at - e.at < TRAIL_KEEP_MS).slice(-(TRAIL_MAX - 1));
    this.saved = { ...this.saved, sent: [...keep, entry] };
    void this.file.write(() => this.saved);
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
    && typeof e.sid === "string" && typeof e.to === "string" && typeof e.at === "number")
    .map((e) => ({ outId: e.outId, askId: e.askId, sid: e.sid, to: e.to, at: e.at,
      ...(e.mode === "typed" || e.mode === "agent" ? { mode: e.mode } : {}), ...(e.command === true ? { command: true } : {}),
      ...(typeof e.returned === "number" && Number.isFinite(e.returned) ? { returned: e.returned } : {}) }))
    .slice(-TRAIL_MAX) : [];
  return { v: 1, on: raw.on === true, created, sent };
}
