/** Multiplayer, live view, sender side: the subscription to the recipient's stream and the in-memory view of it.
 *
 *  - The runner keeps sending through `message:send` (24 h queue, idempotency); the watcher subscribes with a signed
 *    `GET tasks/{id}:subscribe?after=<seq>&epoch=<id>` from Delivered until a terminal state.
 *  - Every event must carry a valid signature of the pinned key in an unbroken chain bound to our request nonce
 *    (`sse.ts`); anything else drops the connection like a network error (then reconnect with `after`).
 *  - The stream changes no state here: a status event only wakes the runner (`poke`), which reads state and answer
 *    with a signed GetTask as before.
 *  - Events live in memory only (never in `files/`, never in the agent's prompt, never in the journal: the sender's
 *    journal gets counters only, because the sender's agents may read it). A restart starts from zero.
 *  - A stage-1 recipient answers UnsupportedOperation: `live = unavailable`, polling as before. */
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";
import { A2A_BASE_PATH, EXT_MP, LIVE_EVENTS_MAX, LIVE_KEEP_MS, LIVE_RECONNECT_MS, LIVE_SAY_MAX, LIVE_SILENCE_MS, PEER_BODY_MAX } from "./constants";
import type { MpJournal } from "./journal";
import type { PeerClient, PeerResult } from "./peer-client";
import type { JwkP256 } from "../remote/state-schema";
import { SseParser, StreamVerifier } from "./sse";
import type { MultiplayerStore } from "./store";
import type { TrustStore } from "./trust-store";
import { OUTBOUND_TERMINAL, type LiveEvent, type LiveKind, type LiveOut, type OutboundTask } from "./types";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export type SubscribeEnd =
  | { kind: "closed" }
  | { kind: "unsupported" }
  | { kind: "refused"; status: number }
  | { kind: "network"; why: string };

export interface StreamHandlers { onEvent(json: unknown, epoch: string): void; signal?: AbortSignal; silenceMs?: number }

/** One subscription: resolves when the stream ends (normally or not). */
export async function subscribe(client: PeerClient, address: string, key: JwkP256, remoteId: string, after: number, epoch: string | null,
  h: StreamHandlers): Promise<SubscribeEnd> {
  const query = after > 0 || epoch ? `after=${after}${epoch ? `&epoch=${epoch}` : ""}` : "";
  const p = await client.prepare(address, "GET", `${A2A_BASE_PATH}/tasks/${encodeURIComponent(remoteId)}:subscribe`, query, undefined,
    "text/event-stream, application/a2a+json");
  return new Promise<SubscribeEnd>((resolve) => {
    let done = false;
    let silence: ReturnType<typeof setTimeout> | null = null;
    const finish = (v: SubscribeEnd) => {
      if (done) return;
      done = true;
      if (silence) clearTimeout(silence);
      h.signal?.removeEventListener("abort", onAbort);
      try { req.destroy(); } catch { /* closed */ }
      resolve(v);
    };
    const onAbort = () => finish({ kind: "network", why: "aborted" });
    const arm = () => {
      if (silence) clearTimeout(silence);
      silence = setTimeout(() => finish({ kind: "network", why: "silence" }), h.silenceMs ?? LIVE_SILENCE_MS);
      silence.unref?.();
    };
    const fn = p.target.protocol === "https:" ? httpsRequest : httpRequest;
    const req = fn({ host: p.target.host, port: p.target.port, method: "GET", path: p.path, headers: p.headers, agent: false }, (res) => {
      const ct = String(res.headers["content-type"] ?? "");
      if (res.statusCode === 200 && /^text\/event-stream/i.test(ct)) {
        const parser = new SseParser();
        const verifier = new StreamVerifier(key, p.nonce);
        arm();
        res.on("data", (c: Buffer) => {
          if (done) return;
          arm();
          const evs = parser.feed(c);
          if (evs === "too-large") { finish({ kind: "network", why: "too-large" }); return; }
          for (const ev of evs) {
            const r = verifier.check(ev);
            if (!r.ok) { finish({ kind: "network", why: r.why }); return; }
            try { h.onEvent(r.json, r.epoch); } catch { /* listener */ }
            if (done) return;
          }
        });
        res.on("end", () => finish({ kind: "closed" }));
        res.on("error", () => finish({ kind: "network", why: "connect" }));
        return;
      }
      const chunks: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => {
        size += c.length;
        if (size > PEER_BODY_MAX) { finish({ kind: "network", why: "too-large" }); return; }
        chunks.push(c);
      });
      res.on("end", () => {
        const hd: Record<string, string | undefined> = {};
        for (const [k, v] of Object.entries(res.headers)) hd[k] = Array.isArray(v) ? v.join(", ") : v;
        const r: PeerResult = client.judge(key, p.nonce, { status: res.statusCode ?? 0, headers: hd, body: Buffer.concat(chunks) });
        // A signed A2A error (UnsupportedOperation from a stage-1 node, TaskNotFound, a terminal task) ends the live view;
        // our own signed refusals (`{error: "paused"}`, key-changed, too many streams) are retried later.
        const own = r.kind === "error" && isObj(r.json) && typeof r.json.error === "string";
        if (r.kind === "error") finish(own || r.status === 429 ? { kind: "refused", status: r.status } : { kind: "unsupported" });
        else if (r.kind === "refused") finish({ kind: "refused", status: r.status });
        else if (r.kind === "network") finish({ kind: "network", why: r.why });
        else finish({ kind: "network", why: "not-a-stream" });
      });
      res.on("error", () => finish({ kind: "network", why: "connect" }));
    });
    req.on("error", () => finish({ kind: "network", why: "connect" }));
    h.signal?.addEventListener("abort", onAbort);
    req.end();
  });
}

// ── what one event says (validated field by field: it comes from the other Mac) ──

// eslint-disable-next-line no-control-regex
const UNSAFE = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069\ufeff]/g;
const KINDS: readonly LiveKind[] = ["say", "tool", "tool-end", "state"];
const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

export type Parsed =
  | { t: "task"; live: string | null; epoch: string | null }
  | { t: "live"; ev: LiveEvent }
  | { t: "status"; live: string | null }
  | { t: "artifact" }
  | { t: "other" };

export function parseStreamJson(json: unknown): Parsed {
  if (!isObj(json)) return { t: "other" };
  if (isObj(json.task)) {
    const m = isObj(json.task.metadata) && isObj(json.task.metadata[EXT_MP]) ? json.task.metadata[EXT_MP] as Record<string, unknown> : {};
    return { t: "task", live: typeof m.live === "string" ? m.live : null, epoch: typeof m.epoch === "string" ? m.epoch : null };
  }
  if (isObj(json.artifactUpdate)) return { t: "artifact" };
  if (!isObj(json.statusUpdate)) return { t: "other" };
  const su = json.statusUpdate;
  const meta = isObj(su.metadata) && isObj(su.metadata[EXT_MP]) ? su.metadata[EXT_MP] as Record<string, unknown> : null;
  const live = meta && isObj(meta.live) ? meta.live : null;
  if (!live) return { t: "status", live: meta && typeof meta.live === "string" ? meta.live : null };
  const seq = live.seq, kind = live.kind, elapsed = live.elapsedMs;
  if (typeof seq !== "number" || !Number.isSafeInteger(seq) || seq < 1 || seq > LIVE_EVENTS_MAX + 1) return { t: "other" };
  if (typeof kind !== "string" || !(KINDS as readonly string[]).includes(kind)) return { t: "other" };
  const status = isObj(su.status) ? su.status : {};
  const msg = isObj(status.message) ? status.message : null;
  const part = msg && Array.isArray(msg.parts) && isObj(msg.parts[0]) ? msg.parts[0] : null;
  const raw = part && typeof part.text === "string" ? part.text : "";
  const ev: LiveEvent = { seq, kind: kind as LiveKind, text: raw.slice(0, LIVE_SAY_MAX).replace(UNSAFE, "�"),
    elapsedMs: typeof elapsed === "number" && Number.isSafeInteger(elapsed) && elapsed >= 0 ? elapsed : 0,
    ...(typeof live.ok === "boolean" ? { ok: live.ok } : {}), ...(live.cut === true ? { cut: true } : {}) };
  if (ev.kind === "state" && !["working", "sharing-stopped", "limit", "ended"].includes(ev.text)) return { t: "other" };
  return { t: "live", ev };
}

// ── the sender's watcher ──

export interface LiveView { events: LiveEvent[]; lastSeq: number; live: LiveOut; steps: number; lastContactAt: number | null }

interface Watch {
  id: string;
  events: LiveEvent[];
  epoch: string | null;
  live: LiveOut;
  steps: number;
  lastContactAt: number | null;
  ctrl: AbortController | null;
  retryAt: number;
  opens: number;
  waiters: Set<() => void>;
  /** When the task reached a terminal state (the view stays readable for `LIVE_KEEP_MS`, then it is freed). */
  endedAt: number | null;
}

export interface LiveWatcherDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  client: PeerClient;
  journal: MpJournal;
  now: () => number;
  poke: (id: string) => void;
  log?: LogFn;
  silenceMs?: number;
  reconnectMs?: number;
}

const WATCH_STATES: ReadonlySet<OutboundTask["state"]> = new Set(["delivered", "seen", "allowed", "working"]);
const FINAL_LIVE: ReadonlySet<LiveOut> = new Set(["unavailable", "stopped", "limit", "ended"]);

export class LiveWatcher {
  private readonly w = new Map<string, Watch>();
  private stopped = false;
  private readonly log: LogFn;
  constructor(private readonly d: LiveWatcherDeps) { this.log = d.log ?? (() => undefined); }

  /** Starts, keeps or ends subscriptions to match the outbox (runner updates and ticks call it). */
  sync(): void {
    if (this.stopped) return;
    const now = this.d.now();
    const seen = new Set<string>();
    for (const t of this.d.store.listOutbound()) {
      seen.add(t.id);
      const w = this.w.get(t.id);
      if (OUTBOUND_TERMINAL.has(t.state) || t.state === "canceling") {
        if (w) {
          w.ctrl?.abort(); w.ctrl = null; if (!FINAL_LIVE.has(w.live)) this.set(w, "ended");
          if (OUTBOUND_TERMINAL.has(t.state)) {
            w.endedAt ??= now;
            // Events live in memory only: freed a while after the end, so the person can still read the last view.
            if (now - w.endedAt >= LIVE_KEEP_MS) { this.wake(w); this.w.delete(t.id); }
          }
        }
        continue;
      }
      if (!WATCH_STATES.has(t.state) || !t.remoteTaskId || t.kind === "ask-person") continue;
      const watch = w ?? this.create(t.id);
      if (watch.ctrl || FINAL_LIVE.has(watch.live) || Date.now() < watch.retryAt) continue;
      const peer = this.d.trust.byId(t.peerId);
      if (!peer || peer.state !== "active" || !peer.key || peer.untrusted) continue;
      void this.run(watch, t.remoteTaskId, peer.address, peer.key);
    }
    for (const [id, w] of this.w) if (!seen.has(id)) { w.ctrl?.abort(); this.wake(w); this.w.delete(id); }
  }

  get watching(): number { return this.w.size; }

  private create(id: string): Watch {
    const w: Watch = { id, events: [], epoch: null, live: "connecting", steps: 0, lastContactAt: null, ctrl: null, retryAt: 0, opens: 0, waiters: new Set(), endedAt: null };
    this.w.set(id, w);
    return w;
  }

  private async run(w: Watch, remoteId: string, address: string, key: JwkP256): Promise<void> {
    const ctrl = new AbortController();
    w.ctrl = ctrl;
    w.opens++;
    const before = w.events.length;
    void this.d.journal.append({ ev: "out.live.open", side: "out", taskId: w.id, counts: { after: this.lastSeq(w), opens: w.opens } });
    let gap = false;
    const end = await subscribe(this.d.client, address, key, remoteId, this.lastSeq(w), w.epoch, {
      signal: ctrl.signal, silenceMs: this.d.silenceMs,
      onEvent: (json, epoch) => {
        if (gap) return;
        w.lastContactAt = this.d.now();
        if (w.epoch !== null && epoch !== w.epoch) { w.events = []; w.steps = 0; }
        w.epoch = epoch;
        const p = parseStreamJson(json);
        if (p.t === "task" || (p.t === "status" && p.live)) {
          if (p.t === "status") this.d.poke(w.id);
          if (p.live === "stopped") this.set(w, "stopped");
          else if (p.live === "off") this.set(w, "unavailable");
          else if (p.live === "limit") this.set(w, "limit");
          else if (p.live === "ended") { if (!FINAL_LIVE.has(w.live)) this.set(w, "ended"); }
          else if (!FINAL_LIVE.has(w.live)) this.set(w, "on");
        } else if (p.t === "live") {
          const last = this.lastSeq(w);
          if (p.ev.seq <= last) return;
          if (p.ev.seq !== last + 1) { gap = true; ctrl.abort(); return; }
          w.events.push(p.ev);
          if (p.ev.kind === "tool") w.steps++;
          if (p.ev.kind === "state") {
            if (p.ev.text === "sharing-stopped") this.set(w, "stopped");
            else if (p.ev.text === "limit") this.set(w, "limit");
            else if (p.ev.text === "ended") this.set(w, "ended");
          }
          this.wake(w);
        } else if (p.t === "status" || p.t === "artifact") {
          this.d.poke(w.id);
        }
      },
    });
    w.ctrl = null;
    void this.d.journal.append({ ev: "out.live.close", side: "out", taskId: w.id, counts: { events: w.events.length - before, steps: w.steps, total: w.events.length } });
    if (end.kind === "unsupported") { if (!FINAL_LIVE.has(w.live)) this.set(w, "unavailable"); this.wake(w); this.d.poke(w.id); return; }
    if (this.stopped) return;
    if (!FINAL_LIVE.has(w.live)) {
      this.set(w, "reconnecting");
      const delay = end.kind === "refused" ? 30_000 : gap ? 0 : this.d.reconnectMs ?? LIVE_RECONNECT_MS;
      w.retryAt = Date.now() + delay;
      const t = setTimeout(() => this.sync(), delay + 1);
      t.unref?.();
    }
    this.wake(w);
    this.d.poke(w.id);
    this.log("mp.live.closed", { why: end.kind === "network" ? end.why : end.kind });
  }

  private lastSeq(w: Watch): number { return w.events.length ? w.events[w.events.length - 1].seq : 0; }

  private set(w: Watch, live: LiveOut): void {
    if (w.live === live) return;
    w.live = live;
    try { this.d.store.updateOutbound(w.id, { live }); } catch { /* gone */ }
  }

  private wake(w: Watch): void { for (const f of [...w.waiters]) f(); }

  view(id: string, after = 0): LiveView | null {
    const w = this.w.get(id);
    const t = this.d.store.getOutbound(id);
    if (!t) return null;
    if (!w) return { events: [], lastSeq: 0, live: t.live ?? (t.kind === "ask-person" ? "unavailable" : "connecting"), steps: 0, lastContactAt: null };
    return { events: w.events.filter((e) => e.seq > after), lastSeq: this.lastSeq(w), live: w.live, steps: w.steps, lastContactAt: w.lastContactAt };
  }

  /** Long poll: resolves when an event after `after` arrives, the live state changes or `ms` pass. */
  async wait(id: string, after: number, ms: number): Promise<void> {
    const w = this.w.get(id);
    if (!w || ms <= 0 || this.lastSeq(w) > after) return;
    await new Promise<void>((resolve) => {
      const done = () => { clearTimeout(t); w.waiters.delete(done); resolve(); };
      const t = setTimeout(done, ms);
      t.unref?.();
      w.waiters.add(done);
    });
  }

  stopAll(): void {
    this.stopped = true;
    for (const w of this.w.values()) { w.ctrl?.abort(); for (const f of [...w.waiters]) f(); }
  }
  resume(): void { this.stopped = false; }
}
