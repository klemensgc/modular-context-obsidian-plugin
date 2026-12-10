/** Multiplayer: the conversation with one pair (`GET thread/{peerId}`), put together by the service from the inbox and
 *  the outbox, so the app reads one list instead of one card per request.
 *
 *  Items go from the oldest to the newest, at most `limit` of the newest ones (`more`: older ones exist). An outgoing
 *  item is dated by its creation, an incoming one by its delivery. Texts are the full ones, masked as the card and
 *  `outbox/{id}` mask them today. A pair that is gone keeps its rows (`displayName` null); a pair that never existed
 *  and has no rows is 404. The route is for the app only, like `inbox` and `outbox`: an agent, a remote caller and
 *  an unidentified one get 403, and neither the `modularos` command, MCP nor the other Mac's entrance has it. */
import { maskForPeer } from "./mask";
import { PEER_ID_RE } from "./schema";
import { OutboundError } from "./outbound";
import { SchemaError } from "./schema";
import { inboundWait, type InboundTask, type LastTryWhy, type OutboundTask } from "./types";

export const THREAD_LIMIT_DEFAULT = 40;
export const THREAD_LIMIT_MAX = 100;

export interface ThreadAnswer { text: string; truncated: boolean; masked: number; at: number | null; viaAgent: boolean }

export interface ThreadItem {
  id: string;
  dir: "out" | "in";
  kind: string;
  quote: string;
  at: number;
  state: string;
  /** Outgoing only: the status ladder as `GET outbox` gives it; null on an incoming item. */
  ladder: { label: string; at: number | null }[] | null;
  declineText: string | null;
  /** Incoming and still open: the time left to decide; null otherwise. */
  remainingMs: number | null;
  answer: ThreadAnswer | null;
  /** Why it waits, only while something holds it (`outWait` / `inWait`); absent otherwise. */
  wait?: ThreadWait;
  /** Outgoing, waiting for the other person: their Mac's deadline for the decision, as that Mac sent it (24 h from a
   *  current Mac, 10 minutes from an older one); absent until it says. */
  decideBy?: number;
  /** `update`: a request to update modularOS (sent from here, or received with the marker of protocol 2); absent = none. */
  note?: "update";
  /** Etap 2: the agent that answers people works on it (outgoing: the other person's agent, as their Mac says;
   *  incoming: this Mac's). `stage` only while it is approved; absent = no such agent on it. */
  agent?: { stage: string | null; since: number | null };
  /** Etap 3, outgoing: fragments the mask hid at the send ("1 item hidden"); absent = none. */
  hidden?: number;
  /** Etap 3: the named reason of an end (outgoing: `failReason`; incoming: `reason`); absent = none. */
  reason?: string;
  /** Etap 3: the gesture that waits here — incoming: `decide` (open card), `start` (the agent proposes work), `reply`
   *  (the agent asks its own person), `send` (an answer held for review; outgoing: a request of an agent of this Mac
   *  that waits for "Send", `state: "needs-send"`); absent = nothing waits. */
  needs?: ThreadNeeds;
  /** Etap 3, incoming: who answers here (`superagent` with the ticked projects' labels, a session by its name, a Codex
   *  task). Names only, local only; absent before approval. */
  executor?: { kind: string; session?: string; projects?: string[] };
  /** Etap 3: since when it is worked on (incoming: `workingAt`; outgoing: the other side's `working`); absent = not. */
  workingAt?: number;
  /** Etap 4: asked by an agent session of this Mac (`/ask` typed by the person, or the agent's own request). A request
   *  that waits for "Send" here is an item of its own (`state: "needs-send"`, id `mpa_…`, with `masked` and `confirm`
   *  for the send). Absent = asked in the app. */
  ask?: ThreadAsk;
}

export interface ThreadAsk {
  /** The agent of the session that asked. */
  by: "claude" | "codex" | "agent";
  /** The session's short title (null = the session is gone). */
  session: string | null;
  /** The person typed `/ask` (sent without a click). */
  typed: boolean;
  /** The answer was handed to the command that waited in that session. */
  returned: boolean;
  /** Only on a request waiting for "Send": how many parts were masked and the value `send` needs as `confirm`.
   *  (`masked` counts what the mask will cover at the send; `ThreadItem.hidden` counts what it covered on a sent one.) */
  masked?: number;
  confirm?: string | null;
}

export type ThreadNeeds = "decide" | "start" | "reply" | "send";

/** `why`: what the last failed delivery says about the other Mac (`LastTryWhy`), null when none did; `reason`: the held
 *  reason here, or the input guard that holds an approved request back on the Mac that runs it. */
export interface ThreadWait { why: LastTryWhy | null; reason: string | null }

const PENDING_OUT = new Set<OutboundTask["state"]>(["queued", "waiting-for-peer", "held"]);
const DECIDING_OUT = new Set<OutboundTask["state"]>(["delivered", "seen"]);

/** An outgoing request: not delivered yet (with what the last try said, or why it is held), or approved there and held
 *  back by the session's input guard; null otherwise. */
export function outWait(t: OutboundTask): ThreadWait | null {
  if (PENDING_OUT.has(t.state)) {
    const why = t.lastTry?.why ?? null;
    const reason = t.state === "held" ? t.heldReason ?? null : null;
    return why || reason ? { why, reason } : null;
  }
  if (t.state === "allowed" && t.remoteWait) return { why: null, reason: t.remoteWait };
  return null;
}

/** The other Mac's deadline for its person's decision, while the request waits for it there; null otherwise. */
export function outDecideBy(t: OutboundTask): number | null {
  return DECIDING_OUT.has(t.state) && typeof t.remoteDecideBy === "number" ? t.remoteDecideBy : null;
}

/** `agentBar`: why the agent that answers people cannot run here (`no-claude`, `no-projects`, `not-in-beta`), given
 *  when the person has Always allow on or an open request in the thread waits for a decision; absent otherwise. */
export interface ThreadView { peerId: string; displayName: string | null; items: ThreadItem[]; more: boolean; agentBar?: string }

export interface ThreadDeps {
  inbound: () => InboundTask[];
  outbound: () => OutboundTask[];
  /** The pair's name, null when the pair is gone. */
  displayName: (peerId: string) => string | null;
  /** The pair exists (a gone pair with rows still has a thread). */
  known: (peerId: string) => boolean;
  /** An incoming request as it reads now (an expired one is marked so first). */
  current: (t: InboundTask) => InboundTask;
  ladder: (t: OutboundTask) => { label: string; at: number | null }[];
  now: () => number;
  /** Etap 3 (optional): why the agent that answers cannot run here, null = it can. */
  agentBar?: () => string | null;
  /** Etap 3 (optional): the pair has Always allow on. */
  alwaysAllow?: (peerId: string) => boolean;
  /** Etap 3 (optional): the shown name of a session of this Mac, null when unknown. */
  sessionName?: (sid: string) => string | null;
  /** Etap 3 (optional): the shown labels of real project paths. */
  projectLabels?: (paths: string[]) => string[];
  /** Etap 4: how an outgoing task was asked from a session of this Mac (null = in the app). */
  askOf?: (outId: string) => Omit<ThreadAsk, "masked" | "confirm"> | null;
  /** Etap 4: requests of agents of this Mac to this pair that wait for "Send". */
  waiting?: (peerId: string) => { id: string; quote: string; at: number; ask: ThreadAsk }[];
}

/** `limit` from the query: 1…100, 40 when absent. */
export function threadLimit(v: string | null): number {
  if (v === null || v === "") return THREAD_LIMIT_DEFAULT;
  if (!/^\d{1,3}$/.test(v)) throw new SchemaError("limit");
  const n = Number(v);
  if (n < 1 || n > THREAD_LIMIT_MAX) throw new SchemaError("limit");
  return n;
}

const OPEN = new Set<InboundTask["state"]>(["received", "answering"]);

const isTime = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);

function answerOf(a: { text: string; truncated: boolean; masked: number; viaAgent?: boolean } | null | undefined, at: number | null): ThreadAnswer | null {
  if (!a) return null;
  if (typeof a.text !== "string") throw new Error("answer");
  return { text: a.text, truncated: a.truncated === true, masked: typeof a.masked === "number" ? a.masked : 0, at, viaAgent: a.viaAgent === true };
}

function outItem(d: ThreadDeps, t: OutboundTask): ThreadItem {
  if (typeof t.quote !== "string") throw new Error("quote");
  const wait = outWait(t), decideBy = outDecideBy(t);
  let ask: Omit<ThreadAsk, "masked" | "confirm"> | null = null;
  try { ask = d.askOf?.(t.id) ?? null; } catch { ask = null; }
  return { id: t.id, dir: "out", kind: t.kind, quote: t.quote, at: t.createdAt, state: t.state, ladder: d.ladder(t),
    declineText: t.declineText ?? null, remainingMs: null, answer: answerOf(t.answer, t.statusAt?.answer ?? null),
    ...(wait ? { wait } : {}), ...(decideBy !== null ? { decideBy } : {}), ...(t.note === "update" ? { note: "update" as const } : {}),
    ...(t.executorKind === "superagent" ? { agent: { stage: t.state === "allowed" ? t.remoteAgent?.stage ?? null : null, since: t.state === "allowed" ? t.remoteAgent?.since ?? null : null } } : {}),
    ...(typeof t.hidden === "number" && t.hidden > 0 ? { hidden: t.hidden } : {}),
    ...(typeof t.failReason === "string" && t.failReason ? { reason: t.failReason } : {}),
    ...(isTime(t.statusAt?.working) ? { workingAt: t.statusAt.working } : {}),
    ...(ask ? { ask } : {}) };
}

/** The gesture that waits here on an incoming request (see `ThreadItem.needs`). */
export function inNeeds(t: InboundTask): ThreadNeeds | null {
  if (OPEN.has(t.state)) return "decide";
  if (t.state === "answer-ready") return "send";
  if (t.state === "allowed" && t.executor?.kind === "superagent") {
    if (t.agentStage?.stage === "needs-person") return "start";
    if (t.agentStage?.stage === "asks-owner" && t.ownerAsk && t.ownerAsk.reply === undefined) return "reply";
  }
  return null;
}

function inExecutor(d: ThreadDeps, t: InboundTask): ThreadItem["executor"] | null {
  const ex = t.executor;
  if (ex?.kind === "superagent") {
    const labels = (() => { try { return d.projectLabels ? d.projectLabels(ex.projects) : []; } catch { return []; } })();
    return { kind: "superagent", projects: labels };
  }
  if (ex?.kind === "codex-task") return { kind: "codex-task" };
  if ((ex?.kind === "claude-session" || (!ex && t.agentSid)) && t.agentSid) {
    const name = (() => { try { return d.sessionName ? d.sessionName(t.agentSid) : null; } catch { return null; } })();
    return { kind: "claude-session", ...(name ? { session: name } : {}) };
  }
  return null;
}

function inItem(d: ThreadDeps, raw: InboundTask): ThreadItem {
  if (typeof raw.quote !== "string") throw new Error("quote");
  const t = d.current(raw);
  const w = inboundWait(t);
  return { id: t.id, dir: "in", kind: t.kind, quote: maskForPeer(t.quote).text, at: raw.deliveredAt, state: t.state, ladder: null,
    declineText: t.declineText ?? null, remainingMs: OPEN.has(t.state) ? Math.max(0, t.decideBy - d.now()) : null,
    answer: answerOf(t.answer, t.answeredAt ?? null), ...(w ? { wait: { why: null, reason: w.reason } } : {}),
    ...(t.note === "update" ? { note: "update" as const } : {}),
    ...(t.executor?.kind === "superagent" ? { agent: { stage: t.state === "allowed" ? t.agentStage?.stage ?? null : null, since: t.state === "allowed" ? t.agentStage?.since ?? null : null } } : {}),
    ...(() => { const n = inNeeds(t); return n ? { needs: n } : {}; })(),
    ...(() => { const e = inExecutor(d, t); return e ? { executor: e } : {}; })(),
    ...(typeof t.reason === "string" && t.reason ? { reason: t.reason } : {}),
    ...(isTime(t.workingAt) ? { workingAt: t.workingAt } : {}) };
}

/** Rows are sorted by their date first; only the newest ones are built (an incoming one is checked for expiry only
 *  then). A damaged row (no date, no text) is left out and the rest of the pair still shows. */
export function buildThread(d: ThreadDeps, peerId: string, limit: number): ThreadView {
  if (!PEER_ID_RE.test(peerId)) throw new SchemaError("peerId");
  const ins = d.inbound().filter((t) => t && t.peerId === peerId);
  const outs = d.outbound().filter((t) => t && t.peerId === peerId);
  if (!d.known(peerId) && !ins.length && !outs.length) throw new OutboundError(404, "unknown-peer");
  type Row = { at: number; id: string; build: () => ThreadItem };
  const rows: Row[] = [];
  for (const t of outs) if (isTime(t.createdAt) && typeof t.id === "string") rows.push({ at: t.createdAt, id: t.id, build: () => outItem(d, t) });
  for (const t of ins) if (isTime(t.deliveredAt) && typeof t.id === "string") rows.push({ at: t.deliveredAt, id: t.id, build: () => inItem(d, t) });
  let waiting: ReturnType<NonNullable<ThreadDeps["waiting"]>> = [];
  try { waiting = d.waiting?.(peerId) ?? []; } catch { waiting = []; }
  for (const w of waiting) {
    rows.push({ at: w.at, id: w.id, build: () => ({ id: w.id, dir: "out", kind: "ask-person", quote: w.quote, at: w.at, state: "needs-send", ladder: [],
      declineText: null, remainingMs: null, answer: null, needs: "send" as const, ask: w.ask }) });
  }
  rows.sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const items: ThreadItem[] = [];
  let i = rows.length - 1;
  for (; i >= 0 && items.length < limit; i--) {
    try { items.push(rows[i].build()); } catch { /* a damaged row is left out */ }
  }
  items.reverse();
  // Etap 3: the agent that answers cannot run here, said only where it matters (Always allow on, or a decision waits).
  const bar = (() => { try { return d.agentBar ? d.agentBar() : null; } catch { return null; } })();
  const matters = bar && ((d.alwaysAllow?.(peerId) ?? false) || items.some((x) => x.dir === "in" && x.needs === "decide"));
  return { peerId, displayName: d.displayName(peerId), items, more: i >= 0, ...(matters ? { agentBar: bar } : {}) };
}
