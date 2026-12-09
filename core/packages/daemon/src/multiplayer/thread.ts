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
import type { InboundTask, OutboundTask } from "./types";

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
}

export interface ThreadView { peerId: string; displayName: string | null; items: ThreadItem[]; more: boolean }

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
  return { id: t.id, dir: "out", kind: t.kind, quote: t.quote, at: t.createdAt, state: t.state, ladder: d.ladder(t),
    declineText: t.declineText ?? null, remainingMs: null, answer: answerOf(t.answer, t.statusAt?.answer ?? null) };
}

function inItem(d: ThreadDeps, raw: InboundTask): ThreadItem {
  if (typeof raw.quote !== "string") throw new Error("quote");
  const t = d.current(raw);
  return { id: t.id, dir: "in", kind: t.kind, quote: maskForPeer(t.quote).text, at: raw.deliveredAt, state: t.state, ladder: null,
    declineText: t.declineText ?? null, remainingMs: OPEN.has(t.state) ? Math.max(0, t.decideBy - d.now()) : null,
    answer: answerOf(t.answer, t.answeredAt ?? null) };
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
  rows.sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const items: ThreadItem[] = [];
  let i = rows.length - 1;
  for (; i >= 0 && items.length < limit; i--) {
    try { items.push(rows[i].build()); } catch { /* a damaged row is left out */ }
  }
  items.reverse();
  return { peerId, displayName: d.displayName(peerId), items, more: i >= 0 };
}
