/** Multiplayer, live view, recipient side: the per-task buffer of live events and the open SSE streams.
 *
 *  - Buffer: the whole stream of a task in memory (it is small by construction: ≤ 400 events, ≤ 256 KB of text).
 *    `epoch` is random per process, so after a restart the sender sees a new epoch and gets the full replay that the
 *    tap rebuilds from the transcript.
 *  - Limits: 4 events per second (adjacent agent text is merged while over the rate), 400 events and 256 KB per task;
 *    past a limit the stream says `limit` once and carries no more events; the work and the answer go on.
 *  - Connections: 2 per task, 8 per pair, 32 overall; a heartbeat comment every 15 s; one connection lives at most
 *    15 minutes. Pausing or removing the pair and a key change close its streams at once (`revalidate`).
 *  - Every event is signed on its own (`sse.ts`). The journal keeps the full masked text of every sent event. */
import { randomBytes } from "node:crypto";
import type { ServerResponse } from "node:http";
import { toA2ATask, taskMeta } from "./a2a-map";
import {
  EXT_MP, LIVE_BYTES_MAX, LIVE_CONN_MAX_MS, LIVE_CONN_PER_PEER, LIVE_CONN_PER_TASK, LIVE_CONN_TOTAL, LIVE_EVENTS_MAX, LIVE_HB_MS,
  LIVE_RATE_PER_S, LIVE_SAY_MAX,
} from "./constants";
import type { MpJournal } from "./journal";
import type { LiveRaw } from "./live-tap";
import { StreamSigner } from "./sse";
import type { SignerLike } from "./signature";
import type { MultiplayerStore } from "./store";
import type { TrustStore } from "./trust-store";
import { INBOUND_TERMINAL, inboundA2AState, type InboundTask, type LiveEvent, type LiveIn, type LiveStateName, type PeerRecord } from "./types";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface LiveHubDeps {
  signer: SignerLike;
  store: MultiplayerStore;
  trust: TrustStore;
  journal: MpJournal;
  now: () => number;
  log?: LogFn;
  /** Tests: shorter heartbeat and connection lifetime. */
  hbMs?: number;
  connMaxMs?: number;
}

interface Buf {
  taskId: string;
  peerId: string;
  events: LiveEvent[];
  bytes: number;
  startedAt: number;
  pending: LiveRaw[];
  sentAt: number[];
  /** No more events (limit reached, sharing stopped or the turn ended). */
  closed: boolean;
}

interface Conn {
  res: ServerResponse;
  taskId: string;
  peerId: string;
  keyId: string;
  sig: StreamSigner;
  queue: Promise<void>;
  lastSeq: number;
  done: boolean;
  timers: ReturnType<typeof setTimeout>[];
  lastState: string;
}

const STATE_JSON: Record<string, string> = {
  SUBMITTED: "TASK_STATE_SUBMITTED", WORKING: "TASK_STATE_WORKING", COMPLETED: "TASK_STATE_COMPLETED", FAILED: "TASK_STATE_FAILED",
  CANCELED: "TASK_STATE_CANCELED", REJECTED: "TASK_STATE_REJECTED",
};

export class LiveHub {
  readonly epoch = randomBytes(12).toString("base64url");
  private readonly bufs = new Map<string, Buf>();
  private readonly conns = new Set<Conn>();
  private readonly log: LogFn;

  constructor(private readonly d: LiveHubDeps) { this.log = d.log ?? (() => undefined); }

  // ── buffer ──

  /** The tap starts (state `working`): a fresh buffer with the first state event. */
  begin(t: InboundTask): void {
    if (this.bufs.has(t.id)) return;
    this.bufs.set(t.id, { taskId: t.id, peerId: t.peerId, events: [], bytes: 0, startedAt: this.d.now(), pending: [], sentAt: [], closed: false });
    this.setLive(t.id, "on");
    this.emitNow(t.id, { kind: "state", text: "working" });
  }

  has(taskId: string): boolean { return this.bufs.has(taskId); }
  isClosed(taskId: string): boolean { return this.bufs.get(taskId)?.closed ?? true; }

  /** One event from the tap: emitted at once while under the rate, otherwise queued (agent text merged). */
  push(taskId: string, raw: LiveRaw): void {
    const b = this.bufs.get(taskId);
    if (!b || b.closed) return;
    const last = b.pending[b.pending.length - 1];
    if (b.pending.length && raw.kind === "say" && last.kind === "say") {
      const merged = `${last.text}\n\n${raw.text}`;
      last.text = merged.length > LIVE_SAY_MAX ? merged.slice(0, LIVE_SAY_MAX) : merged;
      if (merged.length > LIVE_SAY_MAX || raw.cut) last.cut = true;
      return;
    }
    b.pending.push({ ...raw });
    if (b.pending.length > LIVE_EVENTS_MAX) { this.limit(b); return; }
    this.flush(taskId);
  }

  /** Sends queued events the rate allows (`all` = before a terminal state: everything, ignoring the rate). */
  flush(taskId: string, all = false): void {
    const b = this.bufs.get(taskId);
    if (!b) return;
    while (b.pending.length && !b.closed) {
      const now = this.d.now();
      b.sentAt = b.sentAt.filter((x) => now - x < 1000);
      if (!all && b.sentAt.length >= LIVE_RATE_PER_S) {
        // While over the rate, adjacent agent text in the queue becomes one event.
        for (let i = b.pending.length - 1; i > 0; i--) {
          const p = b.pending[i - 1], q = b.pending[i];
          if (p.kind === "say" && q.kind === "say") {
            const merged = `${p.text}\n\n${q.text}`;
            p.text = merged.slice(0, LIVE_SAY_MAX);
            if (merged.length > LIVE_SAY_MAX || q.cut) p.cut = true;
            b.pending.splice(i, 1);
          }
        }
        return;
      }
      this.emitNow(taskId, b.pending.shift()!);
    }
  }

  flushAll(): void { for (const id of this.bufs.keys()) this.flush(id); }

  /** The turn is over (Stop, another prompt, a terminal state): queued events, then `ended`. */
  end(taskId: string): void {
    const b = this.bufs.get(taskId);
    if (!b || b.closed) return;
    this.flush(taskId, true);
    if (b.closed) return;
    this.emitNow(taskId, { kind: "state", text: "ended" });
    b.closed = true;
    this.setLive(taskId, "ended", ["on"]);
  }

  /** "Stop sharing" by the recipient: one `sharing-stopped` event, then every stream of the task closes. */
  stopSharing(taskId: string): void {
    const b = this.bufs.get(taskId);
    if (b && !b.closed) {
      b.pending = [];
      this.emitNow(taskId, { kind: "state", text: "sharing-stopped" });
      b.closed = true;
    }
    // Nothing shared before the stop is served again (a reconnect gets the task and `sharing-stopped` only).
    if (b) b.events = b.events.filter((e) => e.kind === "state" && e.text === "sharing-stopped");
    for (const c of this.conns) if (c.taskId === taskId) this.finish(c);
  }

  events(taskId: string, after = 0): LiveEvent[] {
    return (this.bufs.get(taskId)?.events ?? []).filter((e) => e.seq > after);
  }

  private limit(b: Buf): void {
    b.pending = [];
    this.emitNow(b.taskId, { kind: "state", text: "limit" }, true);
    b.closed = true;
    this.setLive(b.taskId, "limit", ["on"]);
    void this.d.journal.append({ ev: "in.live.limit", side: "in", taskId: b.taskId, counts: { events: b.events.length, bytes: b.bytes } });
  }

  private emitNow(taskId: string, raw: LiveRaw, force = false): void {
    const b = this.bufs.get(taskId);
    if (!b || (b.closed && !force)) return;
    const size = Buffer.byteLength(raw.text);
    if (!force && raw.kind !== "state" && (b.events.length >= LIVE_EVENTS_MAX - 1 || b.bytes + size > LIVE_BYTES_MAX)) { this.limit(b); return; }
    const now = this.d.now();
    const ev: LiveEvent = { seq: b.events.length + 1, kind: raw.kind, text: raw.text, elapsedMs: Math.max(0, now - b.startedAt),
      ...(raw.ok !== undefined ? { ok: raw.ok } : {}), ...(raw.cut ? { cut: true } : {}) };
    b.events.push(ev);
    b.bytes += size;
    b.sentAt.push(now);
    const t = this.d.store.getInbound(taskId);
    void this.d.journal.append({ ev: "in.live", side: "in", taskId, kind: t?.kind ?? null,
      content: { live: `${ev.seq} ${ev.kind}${ev.ok === undefined ? "" : ev.ok ? " ok" : " error"}${ev.text ? `: ${ev.text}` : ""}` } });
    for (const c of this.conns) if (c.taskId === taskId && !c.done) this.sendLive(c, ev);
  }

  private setLive(taskId: string, live: LiveIn, from?: LiveIn[]): void {
    const t = this.d.store.getInbound(taskId);
    if (!t || (from && !from.includes(t.live ?? "off"))) return;
    try { this.d.store.updateInbound(taskId, { live }); } catch { /* gone */ }
  }

  // ── streams ──

  /** Room for one more stream of this task and pair (2 / 8 / 32). */
  admit(taskId: string, peerId: string): boolean {
    let task = 0, peer = 0;
    for (const c of this.conns) { if (c.done) continue; if (c.taskId === taskId) task++; if (c.peerId === peerId) peer++; }
    return this.conns.size < LIVE_CONN_TOTAL && task < LIVE_CONN_PER_TASK && peer < LIVE_CONN_PER_PEER;
  }

  /** Serves one SSE stream: the task, the buffered events after `after` (all of them when `epoch` is another one),
   *  then live events and state changes until a terminal state, Stop sharing, a pair change or the lifetime cap. */
  serve(res: ServerResponse, o: { peer: PeerRecord; task: InboundTask; after: number; epoch: string | null; nonce: string }): void {
    const c: Conn = { res, taskId: o.task.id, peerId: o.peer.peerId, keyId: o.peer.keyId ?? "", sig: new StreamSigner(this.d.signer, o.nonce, this.epoch),
      queue: Promise.resolve(), lastSeq: o.epoch === this.epoch ? o.after : 0, done: false, timers: [], lastState: "" };
    this.conns.add(c);
    res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-store", "x-accel-buffering": "no", connection: "keep-alive" });
    res.flushHeaders?.();
    res.on("close", () => this.drop(c));
    const hb = setInterval(() => { if (!c.done) this.write(c, async () => ": hb\n\n"); }, this.d.hbMs ?? LIVE_HB_MS);
    hb.unref?.();
    const cap = setTimeout(() => this.finish(c), this.d.connMaxMs ?? LIVE_CONN_MAX_MS);
    cap.unref?.();
    c.timers.push(hb, cap);
    const t = o.task;
    c.lastState = inboundA2AState(t);
    this.write(c, () => c.sig.event({ task: { ...taskJsonWithEpoch(t, this.epoch) } }));
    if (t.live === "stopped") {
      // Stop sharing holds across reconnects and restarts: no replay, one `sharing-stopped`, then the end.
      // Numbered right after what this sender has seen, so its gap check accepts it.
      const seq = c.lastSeq + 1;
      this.sendLive(c, { seq, kind: "state", text: "sharing-stopped", elapsedMs: 0 });
      this.finish(c);
    } else {
      for (const e of this.events(t.id, c.lastSeq)) this.sendLive(c, e);
    }
    void this.d.journal.append({ ev: "in.live.open", side: "in", taskId: t.id, kind: t.kind, counts: { after: c.lastSeq, replay: c.lastSeq ? 0 : 1 } });
    this.log("mp.live.open");
  }

  /** A task changed (store listener): a status update; on a terminal state the answer, the final status and the end. */
  onTaskChange(t: InboundTask): void {
    const mine = [...this.conns].filter((c) => c.taskId === t.id && !c.done);
    const terminal = INBOUND_TERMINAL.has(t.state);
    if (terminal) this.end(t.id);
    if (t.live === "stopped") { this.stopSharing(t.id); this.sweep(); return; }
    for (const c of mine) {
      if (c.done) continue;
      const state = inboundA2AState(t);
      if (!terminal && state === c.lastState) continue;
      c.lastState = state;
      if (terminal && t.state === "answered") {
        const art = toA2ATask(t).artifacts[0];
        if (art) this.write(c, () => c.sig.event({ artifactUpdate: { taskId: t.id, contextId: t.contextId, artifact: artifactJson(art), append: false, lastChunk: true } }));
      }
      this.write(c, () => c.sig.event({ statusUpdate: { taskId: t.id, contextId: t.contextId,
        status: { state: STATE_JSON[state], timestamp: new Date(t.updatedAt).toISOString() }, metadata: { [EXT_MP]: { ...taskMeta(t), epoch: this.epoch } } } }));
      if (terminal) this.finish(c);
    }
    this.sweep();
  }

  /** Frees the buffers of tasks that are over (terminal or gone): a terminal task takes no new streams, and the
   *  journal keeps what was sent. Without this every task with a live view stayed in memory until a restart. */
  sweep(): void {
    for (const id of [...this.bufs.keys()]) {
      const t = this.d.store.getInbound(id);
      if (!t || INBOUND_TERMINAL.has(t.state)) this.bufs.delete(id);
    }
  }

  get buffered(): number { return this.bufs.size; }

  /** Pair paused, removed or its key changed: its streams close at once. */
  revalidate(): void {
    for (const c of this.conns) {
      const p = this.d.trust.byId(c.peerId);
      if (!p || p.state !== "active" || p.keyId !== c.keyId) this.finish(c);
    }
  }

  closeAll(): void { for (const c of [...this.conns]) this.finish(c); }

  get openStreams(): number { return [...this.conns].filter((c) => !c.done).length; }

  private sendLive(c: Conn, e: LiveEvent): void {
    if (e.seq <= c.lastSeq) return;
    c.lastSeq = e.seq;
    const t = this.d.store.getInbound(c.taskId);
    const message = e.kind === "say" || e.kind === "tool" || e.kind === "state"
      ? { messageId: `${c.taskId}-live-${e.seq}`, contextId: t?.contextId ?? "", taskId: c.taskId, role: "ROLE_AGENT", parts: [{ text: e.text, mediaType: "text/plain" }] }
      : undefined;
    const live = { seq: e.seq, kind: e.kind, elapsedMs: e.elapsedMs, ...(e.ok !== undefined ? { ok: e.ok } : {}), ...(e.cut ? { cut: true } : {}) };
    this.write(c, () => c.sig.event({ statusUpdate: { taskId: c.taskId, contextId: t?.contextId ?? "",
      status: { state: "TASK_STATE_WORKING", ...(message ? { message } : {}), timestamp: new Date(this.d.now()).toISOString() },
      metadata: { [EXT_MP]: { live, epoch: this.epoch } } } }));
    if (e.kind === "state" && (e.text === "sharing-stopped" || e.text === "limit" || e.text === "ended")) {
      // `ended` keeps the stream for the answer and the final status; the other two close it.
      if (e.text !== "ended") this.finish(c);
    }
  }

  private write(c: Conn, make: () => Promise<string>): void {
    c.queue = c.queue.then(async () => {
      if (c.done && !c.res.writable) return;
      const s = await make();
      if (c.res.writable) c.res.write(s);
    }).catch(() => undefined);
  }

  private finish(c: Conn): void {
    if (c.done) return;
    c.done = true;
    for (const t of c.timers) clearTimeout(t as ReturnType<typeof setTimeout>);
    for (const t of c.timers) clearInterval(t as ReturnType<typeof setInterval>);
    c.queue = c.queue.then(() => { try { c.res.end(); } catch { /* closed */ } });
  }

  private drop(c: Conn): void {
    if (!this.conns.has(c)) return;
    this.conns.delete(c);
    if (!c.done) { c.done = true; for (const t of c.timers) { clearTimeout(t as ReturnType<typeof setTimeout>); clearInterval(t as ReturnType<typeof setInterval>); } }
    void this.d.journal.append({ ev: "in.live.close", side: "in", taskId: c.taskId, counts: { lastSeq: c.lastSeq } });
  }
}

function artifactJson(a: { artifactId: string; name: string; parts: { content?: { $case: string; value: unknown } }[]; metadata?: unknown }): object {
  const part = a.parts[0]?.content;
  return { artifactId: a.artifactId, name: a.name, parts: part && part.$case === "text" ? [{ text: part.value, mediaType: "text/plain" }] : [], metadata: a.metadata };
}

function taskJsonWithEpoch(t: InboundTask, epoch: string): object {
  const a = toA2ATask(t);
  return { id: a.id, contextId: a.contextId, status: { state: STATE_JSON[inboundA2AState(t)], timestamp: a.status?.timestamp },
    metadata: { [EXT_MP]: { ...taskMeta(t), epoch } } };
}
