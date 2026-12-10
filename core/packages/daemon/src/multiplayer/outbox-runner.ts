/** Multiplayer: the sender queue. A request waits here up to 24 h while the other Mac is asleep (retry from 5 s,
 *  doubling, at most 5 min, ±20% jitter), then polls the recipient with signed GetTask (from 5 s, ×1.5, at most 60 s;
 *  10 s while working) until a terminal state. The recipient never connects back (push is not declared).
 *  An unsigned or badly signed answer is a network error, never a state. A refusal that only says the other side
 *  cannot take the request yet (key changed, paused, not accepting, not confirmed, too many open, our clock) holds the
 *  task and tries again; it never ends it. So does an empty 403 (the other Mac no longer knows this one): the request
 *  waits for a repair up to 24 h (`held`, `not-paired`); so do a signed `not-paired` (protocol 2) and a 403 signed by
 *  another key than the pinned one (that Mac was set up again). A pair that needs an update first (`needsUpdate`) gets
 *  nothing but a request to update (`note: "update"`); the rest waits (`held`, `update-needed`). Every failed delivery
 *  records what it says about the other Mac (`lastTry`: offline, closed, repair, update). Every verified answer tells
 *  the pair's protocol (unsigned header, a hint only). The answer counts (state and event) only once it is written to
 *  disk. Etap 1: a `not-paired` refusal of a pair that is active here, keeps its pinned key and is neither `gone` nor
 *  untrusted starts the automatic repair (`autoRepair`) beside the pass, at most once per hour and six times a day per
 *  pair (from a pair that said protocol 2 or higher only the named refusal, not a bare 403); a pair the other Mac said
 *  it removed (`gone`) holds its requests without sending (`not-paired`, `repair`) until a person reconnects or the
 *  other person invites this Mac again. */
import { randomBytes } from "node:crypto";
import { readRemoteTask, type RemoteTaskView } from "./a2a-map";
import {
  DECIDE_MS, EXT_MP, EXT_OWN, EXT_SIG, HELD_RETRY_MS, LOST_CONTACT_MS, OUTBOX_TTL_MS, OWN_PEER_TIMEOUT_MS, OWN_TTL_MS, POLL_FACTOR, POLL_FIRST_MS, POLL_MAX_MS, POLL_WORKING_MS, REPAIR_EVERY_MS,
  REPAIR_PER_DAY, RETRY_FIRST_MS, RETRY_JITTER, RETRY_MAX_MS, STOP_CONFIRM_MS, STOP_POLL_MS,
} from "./constants";
import type { MpJournal } from "./journal";
import { maskForPeer } from "./mask";
import { mayHaveReached, type PeerClient, type PeerResult } from "./peer-client";
import { StoreError, type MultiplayerStore } from "./store";
import { PersistError } from "./fsx";
import { needsUpdate, scrubRemote } from "./schema";
import type { TrustStore } from "./trust-store";
import { HELD_REASONS, OUTBOUND_TERMINAL, type LastTryWhy, type OutboundState, type OutboundTask, type PeerRecord, type StopState } from "./types";

/** A task canceled here, or stopped by the recipient, whose end of what ran there was asked but is not known yet is
 *  still read from the recipient. */
const awaitingStop = (t: OutboundTask): boolean => (t.state === "canceled" || t.state === "declined") && t.stop === "interrupt-requested";

/** Stop outcome from the recipient's interrupt field (null/absent: it was not working there, or an older recipient). */
function stopAfterCancel(interrupt: unknown, t: OutboundTask): StopState {
  if (interrupt === "requested") return "interrupt-requested";
  if (interrupt === "confirmed") return "interrupt-confirmed";
  if (interrupt === "unconfirmed") return "interrupt-unconfirmed";
  return t.stop === "interrupt-requested" ? "interrupt-unconfirmed" : "queue-canceled";
}

/** Fields from the other Mac's task metadata: a failure reason is a short code, a decline text one plain line. */
const REMOTE_REASON = /^[a-z][a-z0-9-]{0,39}$/;
function remoteLine(v: unknown, max: number): string | null {
  return typeof v === "string" ? scrubRemote(v.slice(0, max), { singleLine: true }) : null;
}

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface OutboxRunnerDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  client: PeerClient;
  journal: MpJournal;
  now: () => number;
  random?: () => number;
  log?: LogFn;
  onUpdate?: (t: OutboundTask) => void;
  /** Offer our current key again after the recipient answered key-changed (needs their human to confirm). */
  repair?: (peer: PeerRecord) => Promise<void>;
  /** Etap 1: the other Mac does not know this one while the pair here keeps its pinned key: repair it (`core.autoRepair`). */
  autoRepair?: (peer: PeerRecord) => Promise<void>;
  /** The feature is on. Read before every step: once it is off, no transfer starts until it is on again. */
  active?: () => boolean;
}

const RANK: Record<OutboundState, number> = {
  queued: 0, "waiting-for-peer": 0, held: 0, delivered: 1, seen: 2, allowed: 3, working: 4, canceling: 5,
  answered: 9, declined: 9, expired: 9, failed: 9, canceled: 9,
};

/** `probe`: the same message, asking only for the task it already made there (see `cancelUnknown`). `peerProtocol`:
 *  what the pair last said; a key that protocol 1 does not know (`note`) is sent only to a pair that said 2 or more
 *  (an older entrance refuses the whole request for one unknown key). */
export function buildSendBody(t: OutboundTask, now: number, opts: { probe?: boolean; peerProtocol?: number | null } = {}): unknown {
  const probe = opts.probe ? { probe: true } : {};
  const note = t.note === "update" && t.kind === "ask-person" && (opts.peerProtocol ?? 1) >= 2 ? { note: "update" } : {};
  if (t.kind === "own-prompt") {
    // Stage 1c: one text part, the third extension, the target session, no chain and no reference to another task.
    return {
      message: {
        messageId: t.messageId, role: "ROLE_USER", parts: [{ text: t.quote, mediaType: "text/plain" }], extensions: [EXT_MP, EXT_SIG, EXT_OWN],
        metadata: { [EXT_MP]: { kind: t.kind, senderTaskId: t.id, ttlSeconds: OWN_TTL_MS / 1000, returnContext: { hasReturnTo: false },
          sentAt: now, own: { sid: t.ownSid }, ...probe } },
      },
      configuration: { returnImmediately: true },
    };
  }
  const parts: unknown[] = [{ text: t.quote, mediaType: "text/plain" }];
  if (t.attachment) {
    parts.push(t.attachment.mediaType === "text/x-diff"
      ? { text: t.attachment.text, mediaType: "text/x-diff", filename: t.attachment.filename }
      : { raw: Buffer.from(t.attachment.text, "utf8").toString("base64"), filename: t.attachment.filename, mediaType: t.attachment.mediaType });
  }
  return {
    message: {
      messageId: t.messageId, role: "ROLE_USER", parts, extensions: [EXT_MP, EXT_SIG],
      ...(t.referenceTaskIds.length ? { referenceTaskIds: t.referenceTaskIds } : {}),
      metadata: { [EXT_MP]: { kind: t.kind, senderTaskId: t.id, ttlSeconds: 86400, returnContext: { hasReturnTo: t.returnTo !== null },
        ...(t.depth > 0 ? { chain: { depth: t.depth, parentLogin: t.parentLogin ?? null } } : {}), sentAt: now, ...probe, ...note } },
    },
    configuration: { returnImmediately: true },
  };
}

export const newMessageId = (): string => `mpm_${randomBytes(12).toString("hex")}`;

export class OutboxRunner {
  private timer: ReturnType<typeof setInterval> | null = null;
  private busy = false;
  private readonly random: () => number;
  private readonly log: LogFn;
  private readonly lastRepair = new Map<string, number>();
  /** Automatic repairs tried per pair (memory only): their times within the last day. */
  private readonly repairs = new Map<string, number[]>();
  /** When the protocol of a pair was last asked for (`learnProtocol`), by pair. */
  private readonly lastAsk = new Map<string, number>();

  constructor(private readonly d: OutboxRunnerDeps) {
    this.random = d.random ?? Math.random;
    this.log = d.log ?? (() => undefined);
  }

  start(tickMs: number): void {
    if (this.timer) return;
    this.timer = setInterval(() => { void this.tick(); }, tickMs);
    this.timer.unref?.();
    void this.tick();
  }
  /** Stops the timer and ends the pass under way before its next step (a send already on the wire finishes). */
  stop(): void { if (this.timer) clearInterval(this.timer); this.timer = null; this.epoch++; }
  /** Bumped by `stop()`: a pass started before it takes no further step. */
  private epoch = 0;
  private live(epoch: number): boolean { return epoch === this.epoch && (this.d.active ? this.d.active() : true); }
  get running(): boolean { return this.timer !== null; }

  /** Retry delay: 5 s · 2^(n-1), at most 5 min, ±20%. */
  retryDelay(attempts: number): number {
    const base = Math.min(RETRY_MAX_MS, RETRY_FIRST_MS * 2 ** Math.max(0, attempts - 1));
    return Math.round(base * (1 + (this.random() * 2 - 1) * RETRY_JITTER));
  }

  /** One pass over the queue. A call during a running pass waits for it and for one more pass (a poke from the live
   *  view stream may start a pass at any moment; a caller that ticks must still see its own pass). */
  tick(): Promise<void> {
    if (this.current) { this.rerun = true; return this.current; }
    this.busy = true;
    const pass = async (): Promise<void> => {
      do {
        this.rerun = false;
        const epoch = this.epoch;
        if (!this.live(epoch)) return;
        // Each task is read again right before its step: an earlier step may wait on the network while the person
        // cancels a later task, and a copy taken at the start of the pass would still send it. The feature is read
        // again too: switched off while an earlier step waited, the pass ends here.
        for (const { id } of this.d.store.listOutbound()) {
          if (!this.live(epoch)) return;
          const t = this.d.store.getOutbound(id);
          if (!t || (OUTBOUND_TERMINAL.has(t.state) && !awaitingStop(t)) || t.nextAttemptAt > this.d.now()) continue;
          try { await this.step(t); } catch (e) { if (!(e instanceof StoreError)) this.log("mp.out.step-error"); }
        }
      } while (this.rerun);
    };
    // `.finally` runs after this assignment even when the pass finishes synchronously.
    this.current = pass().finally(() => { this.busy = false; this.current = null; });
    return this.current;
  }
  private current: Promise<void> | null = null;
  private rerun = false;

  /** Wake a task now (new request, Mac woke up). */
  poke(id: string): void {
    try { this.d.store.updateOutbound(id, { nextAttemptAt: this.d.now() }); } catch { /* gone */ }
    void this.tick();
  }

  /** Wake every waiting task of a pair (its person just confirmed it here). */
  wakePeer(peerId: string): void {
    for (const t of this.d.store.listOutbound()) {
      if (t.peerId !== peerId || OUTBOUND_TERMINAL.has(t.state)) continue;
      try { this.d.store.updateOutbound(t.id, { nextAttemptAt: this.d.now() }); } catch { /* gone */ }
    }
    if (this.running) void this.tick();
  }

  /** Mark a task due without starting a pass (the live view stream: with timers the next tick takes it, without
   *  timers — tests on a fake clock — the caller's own tick does). */
  wake(id: string): void {
    if (this.running) { this.poke(id); return; }
    try { this.d.store.updateOutbound(id, { nextAttemptAt: this.d.now() }); } catch { /* gone */ }
  }

  private update(t: OutboundTask, patch: Partial<OutboundTask>, expect: OutboundState): OutboundTask {
    const u = this.d.store.updateOutbound(t.id, patch, { expectState: expect });
    if (patch.state && patch.state !== t.state) {
      void this.d.journal.append({ ev: patch.state === "answered" ? "out.answer" : "out.status", side: "out", taskId: t.id, kind: t.kind,
        content: patch.state === "answered" && u.answer ? { answer: u.answer.text } : (u.declineText ? { reason: u.declineText } : null) });
    }
    try { this.d.onUpdate?.(u); } catch { /* listener */ }
    return u;
  }

  private async step(t: OutboundTask): Promise<void> {
    if (t.state === "canceled" || t.state === "declined") return this.confirmStop(t);
    const now = this.d.now();
    const pending = t.state === "queued" || t.state === "waiting-for-peer" || t.state === "held";
    // Stage 1c: an own-prompt lives 10 minutes; unsent or silent past that it fails as unreachable. A cancel that still
    // asks whether a send reached the other Mac ends by its own rule (`cancelUnknown`).
    if (t.kind === "own-prompt" && !(t.state === "canceling" && !t.remoteTaskId && t.mayHaveReachedAt)) {
      const last = pending ? t.createdAt : (t.lastContactAt ?? t.statusAt.delivered ?? t.createdAt);
      if (now > last + OWN_TTL_MS) {
        // A send whose answer was lost may have started it there: contact was lost, it is not "never reached".
        const failReason = !t.remoteTaskId && t.mayHaveReachedAt ? "lost-contact" : "unreachable";
        this.update(t, { state: "failed", failReason, statusAt: { ...t.statusAt, failed: now } }, t.state);
        return;
      }
    }
    if (pending && now > t.createdAt + OUTBOX_TTL_MS) {
      // A send whose answer was lost may have left it there, answered by now: that Mac is asked once before it ends.
      const p = this.d.trust.byId(t.peerId);
      if (!t.remoteTaskId && t.mayHaveReachedAt && p && usable(p)) return this.probeBeforeExpiry(t, p);
      this.update(t, { state: "expired", statusAt: { ...t.statusAt, expired: now } }, t.state);
      return;
    }
    const peer = this.d.trust.byId(t.peerId);
    // The pair is being made again here (an invite out or in): the request waits for it, as for any other repair.
    if (peer && (peer.state === "invited-out" || peer.state === "invited-in")) {
      this.update(t, pending ? { state: "held", heldReason: "not-paired", nextAttemptAt: now + HELD_RETRY_MS } : { nextAttemptAt: now + HELD_RETRY_MS }, t.state);
      return;
    }
    // Removed here: nothing can go there any more.
    if (!peer || !peer.key) {
      this.update(t, { state: "failed", failReason: "not-paired", statusAt: { ...t.statusAt, failed: now } }, t.state);
      return;
    }
    if (peer.state === "key-changed") {
      this.update(t, pending ? { state: "held", heldReason: "key-changed", nextAttemptAt: now + HELD_RETRY_MS } : { nextAttemptAt: now + HELD_RETRY_MS }, t.state);
      return;
    }
    // The other Mac said it removed this pair: nothing goes there until a person reconnects (it waits up to 24 h).
    if (peer.gone && pending) {
      this.update(t, { state: "held", heldReason: "not-paired", lastTry: { at: now, why: "repair" }, nextAttemptAt: now + HELD_RETRY_MS }, t.state);
      return;
    }
    // Nobody here compared the code of that person yet (or the pair was read without its seal): nothing goes there.
    if (peer.state === "unconfirmed" || peer.untrusted) {
      this.update(t, pending ? { state: "held", heldReason: "not-confirmed", nextAttemptAt: now + HELD_RETRY_MS } : { nextAttemptAt: now + HELD_RETRY_MS }, t.state);
      return;
    }
    if (pending) {
      // One of the two Macs must update first: only the request to update goes there; everything else waits for it.
      const { upd, probe } = await this.updateNeeded(peer, t);
      if (upd) {
        const at = this.d.now();
        // Only the version kept since pairing says "too old" and the read that would tell its protocol did not reach
        // that Mac: the last try says why (asleep, closed), not "update" (it may have updated meanwhile).
        const net = probe && probe.kind === "network" ? lastTryWhy(probe) : null;
        this.update(t, { state: "held", heldReason: "update-needed", lastTry: { at, why: net ?? "update" }, nextAttemptAt: at + HELD_RETRY_MS }, t.state);
        return;
      }
      const fresh = this.d.trust.byId(t.peerId) ?? peer;
      return this.deliver(t, fresh.key ? fresh : peer, now);
    }
    if (t.state === "canceling") return this.cancel(t, peer, now);
    return this.poll(t, peer, now);
  }

  /** Which side must update before this task may go (`needsUpdate`); null = it may go. A request to update goes to a
   *  Mac that needs one. When only the version kept since pairing says "too old" (its protocol was never said), the Mac
   *  is asked once per HELD_RETRY_MS for its protocol with a read that carries no content (`GET tasks`): a Mac updated
   *  since pairing answers it, and its protocol then decides. */
  private async updateNeeded(peer: PeerRecord, t: OutboundTask): Promise<{ upd: "they" | "you" | null; probe: PeerResult | null }> {
    let upd = needsUpdate(peer);
    if (upd === "they" && t.note === "update" && t.kind === "ask-person") return { upd: null, probe: null };
    if (upd === "they" && peer.peerProtocol === undefined && (this.lastAsk.get(peer.peerId) ?? -Infinity) <= this.d.now() - HELD_RETRY_MS) {
      this.lastAsk.set(peer.peerId, this.d.now());
      // A short limit: the pass waits on this read before every other task (a Mac that is off answers nothing).
      const r = await this.d.client.list(peer.address, peer.key!, "pageSize=1", { timeoutMs: OWN_PEER_TIMEOUT_MS });
      this.heard(peer, r);
      const now = this.d.trust.byId(peer.peerId);
      upd = now ? needsUpdate(now) : upd;
      return { upd, probe: r };
    }
    return { upd, probe: null };
  }

  /** A verified answer (ok, or a signed error) tells what protocol the pair speaks (unsigned header; a hint only). */
  private heard(peer: PeerRecord, r: PeerResult): void {
    if ((r.kind === "ok" || r.kind === "error") && typeof r.protocol === "number") {
      try { this.d.trust.noteProtocol?.(peer.peerId, r.protocol, r.protocolMin ?? null); } catch { /* a hint only */ }
    }
  }

  /** A send of this task is on the way: its outcome (and the recipient's task id) is not known yet. */
  inFlight(id: string): boolean { return this.sending.has(id); }
  private readonly sending = new Set<string>();

  private async deliver(t: OutboundTask, peer: PeerRecord, now: number): Promise<void> {
    this.sending.add(t.id);
    try { await this.deliverOnce(t, peer, now); } finally { this.sending.delete(t.id); }
  }

  private async deliverOnce(t: OutboundTask, peer: PeerRecord, now: number): Promise<void> {
    const r = await this.d.client.send(peer.address, peer.key!, buildSendBody(t, now, { peerProtocol: peer.peerProtocol }), { own: t.kind === "own-prompt" });
    this.heard(peer, r);
    const after = this.d.now();
    const attempts = t.attempts + 1;
    const view = r.kind === "ok" ? readRemoteTask((r.json as { task?: unknown } | null)?.task) : null;
    // An outcome that says nothing (connected, then the answer was lost, cut or unreadable): the other side may hold
    // the task now, so it is never treated as "did not arrive" (a cancel asks there first, see `cancelUnknown`).
    const reached: Partial<OutboundTask> = !view && (r.kind === "ok" || mayHaveReached(r)) ? { mayHaveReachedAt: after } : {};
    if (this.d.store.getOutbound(t.id)?.state === "canceling") {
      // Canceled while the send was on the way: with a task, keep its id and cancel it there; without one, the cancel
      // decides on what the outcome says (`reached` makes it ask the other side).
      this.update(t, view ? { remoteTaskId: view.id, attempts, lastContactAt: after, nextAttemptAt: after, statusAt: { ...t.statusAt, delivered: after } }
        : { attempts, nextAttemptAt: after, ...reached }, "canceling");
      void this.tick();
      return;
    }
    // What the failed attempt says about the other Mac (null: nothing the person can act on, or a held reason says it).
    const why = lastTryWhy(r);
    const lastTry: Partial<OutboundTask> = view ? {} : { lastTry: why ? { at: after, why } : null };
    if (r.kind === "ok") {
      if (!view) { this.update(t, { state: "waiting-for-peer", attempts, nextAttemptAt: after + this.retryDelay(attempts), ...reached, ...lastTry }, t.state); return; }
      const u = this.update(t, { state: "delivered", remoteTaskId: view.id, attempts, lastContactAt: after, heldReason: null, lastTry: null, pollDelayMs: POLL_FIRST_MS,
        nextAttemptAt: after + POLL_FIRST_MS, statusAt: { ...t.statusAt, delivered: after } }, t.state);
      await this.apply(u, view, after);
      return;
    }
    const held = heldReason(r);
    if (held) {
      if (held === "key-changed") void this.offerKey(peer);
      // Our clock: try again soon (the person may fix it); the other reasons wait longer. `not-paired` (the other Mac
      // does not know this one) waits for a repair like the rest, until OUTBOX_TTL_MS ends it.
      this.update(t, { state: "held", heldReason: held, attempts, nextAttemptAt: after + (held === "clock-skew" ? this.retryDelay(attempts) : HELD_RETRY_MS), ...lastTry }, t.state);
      // The repair goes beside the pass (up to two requests to that Mac): the other tasks do not wait for it, and a
      // repair that ends at once wakes this task again (`wakePeer`) after its held state is written.
      if (held === "not-paired") { this.log("mp.out.held-not-paired"); if (repairCue(r, peer)) this.aside(this.tryRepair(peer.peerId)); }
      return;
    }
    if (r.kind === "error") {
      const code = (r.json as { error?: unknown } | null)?.error;
      const failReason = typeof code === "string" && (code === "own-off" || code === "not-in-beta") ? code : "rejected-by-peer";
      this.update(t, { state: "failed", failReason, attempts, statusAt: { ...t.statusAt, failed: after }, ...lastTry }, t.state);
      return;
    }
    this.update(t, { state: "waiting-for-peer", attempts, nextAttemptAt: after + this.retryDelay(attempts), ...reached, ...lastTry }, t.state);
  }

  /** A pending task past OUTBOX_TTL_MS whose earlier send may have reached the other side: the same message goes once
   *  as a probe. Found: its id is kept and the task takes the state reported there (an answer, a decline or its own
   *  expiry). Not there (TaskNotFound): it never reached that Mac. No answer: it expires, still marked as possibly
   *  delivered (`mayHaveReachedAt`), never as "never reached". */
  private async probeBeforeExpiry(t: OutboundTask, peer: PeerRecord): Promise<void> {
    this.sending.add(t.id);
    try {
      const r = await this.d.client.send(peer.address, peer.key!, buildSendBody(t, this.d.now(), { probe: true, peerProtocol: peer.peerProtocol }), { own: t.kind === "own-prompt" });
      this.heard(peer, r);
      const after = this.d.now();
      const attempts = t.attempts + 1;
      const view = r.kind === "ok" ? readRemoteTask((r.json as { task?: unknown } | null)?.task) : null;
      if (this.d.store.getOutbound(t.id)?.state === "canceling") {
        // Canceled meanwhile: the cancel goes on with what was learned (the id, or another probe of its own).
        if (view) this.update(t, { remoteTaskId: view.id, attempts, lastContactAt: after, nextAttemptAt: after, statusAt: { ...t.statusAt, delivered: t.statusAt.delivered ?? after } }, "canceling");
        void this.tick();
        return;
      }
      if (view) {
        const u = this.update(t, { state: "delivered", remoteTaskId: view.id, attempts, lastContactAt: after, heldReason: null, pollDelayMs: POLL_FIRST_MS,
          nextAttemptAt: after + POLL_FIRST_MS, statusAt: { ...t.statusAt, delivered: t.statusAt.delivered ?? after } }, t.state);
        await this.apply(u, view, after);
        return;
      }
      const notThere = r.kind === "error" && r.status === 404;
      if (!notThere) this.log("mp.out.expired-unconfirmed");
      this.update(t, { state: "expired", attempts, ...(notThere ? { mayHaveReachedAt: null } : {}), statusAt: { ...t.statusAt, expired: after } }, t.state);
    } finally { this.sending.delete(t.id); }
  }

  private async poll(t: OutboundTask, peer: PeerRecord, now: number): Promise<void> {
    if (!t.remoteTaskId) return;
    const r = await this.d.client.get(peer.address, peer.key!, t.remoteTaskId);
    this.heard(peer, r);
    const after = this.d.now();
    if (r.kind === "ok") {
      const view = readRemoteTask(r.json);
      if (view && view.id === t.remoteTaskId) {
        const delay = Math.min(POLL_MAX_MS, Math.round((t.pollDelayMs || POLL_FIRST_MS) * POLL_FACTOR));
        const u = this.update(t, { lastContactAt: after, pollDelayMs: delay, nextAttemptAt: after + delay }, t.state);
        await this.apply(u, view, after);
        return;
      }
    }
    if (r.kind === "error" && r.status === 404) {
      this.update(t, { state: "failed", failReason: "lost-task", statusAt: { ...t.statusAt, failed: after } }, t.state);
      return;
    }
    const last = t.lastContactAt ?? t.statusAt.delivered ?? t.createdAt;
    if (after - last > LOST_CONTACT_MS) {
      this.update(t, { state: "failed", failReason: "lost-contact", statusAt: { ...t.statusAt, failed: after } }, t.state);
      return;
    }
    const attempts = t.attempts + 1;
    this.update(t, { attempts, nextAttemptAt: after + this.retryDelay(Math.min(attempts, 7)) }, t.state);
    void now;
  }

  private async cancel(t: OutboundTask, peer: PeerRecord, _now: number): Promise<void> {
    if (!t.remoteTaskId && t.mayHaveReachedAt) return this.cancelUnknown(t, peer);
    if (!t.remoteTaskId) { this.update(t, { state: "canceled", stop: "queue-canceled", statusAt: { ...t.statusAt, canceled: this.d.now() } }, t.state); return; }
    const r = await this.d.client.cancel(peer.address, peer.key!, t.remoteTaskId);
    this.heard(peer, r);
    const after = this.d.now();
    if (r.kind === "ok") {
      const view = readRemoteTask(r.json);
      if (view) { await this.apply(t, view, after); return; }
    }
    if (r.kind === "error") {
      // Not cancelable: the task already ended; read its final state.
      const g = await this.d.client.get(peer.address, peer.key!, t.remoteTaskId);
      const view = g.kind === "ok" ? readRemoteTask(g.json) : null;
      if (view) { await this.apply(t, view, after); return; }
    }
    this.update(t, { attempts: t.attempts + 1, nextAttemptAt: after + this.retryDelay(t.attempts + 1) }, t.state);
  }

  /** A cancel of a task an earlier send may have left at the recipient without its id: the same message (same
   *  messageId) goes again as a probe, which returns the task it made there and creates nothing. Found: its id is kept
   *  and it is canceled there. Not there (TaskNotFound): nothing reached the other side. No answer: asked again until
   *  DECIDE_MS after that send (OWN_TTL_MS for an own-prompt), when a copy waiting there for its person has expired;
   *  then it ends unconfirmed. */
  private async cancelUnknown(t: OutboundTask, peer: PeerRecord): Promise<void> {
    const r = await this.d.client.send(peer.address, peer.key!, buildSendBody(t, this.d.now(), { probe: true, peerProtocol: peer.peerProtocol }), { own: t.kind === "own-prompt" });
    this.heard(peer, r);
    const after = this.d.now();
    const attempts = t.attempts + 1;
    const view = r.kind === "ok" ? readRemoteTask((r.json as { task?: unknown } | null)?.task) : null;
    if (view) {
      const u = this.update(t, { remoteTaskId: view.id, attempts, lastContactAt: after, nextAttemptAt: after,
        statusAt: { ...t.statusAt, delivered: t.statusAt.delivered ?? after } }, "canceling");
      return this.cancel(u, peer, after);
    }
    if (r.kind === "error" && r.status === 404) {
      this.log("mp.out.cancel-not-there");
      this.update(t, { state: "canceled", stop: "queue-canceled", attempts, statusAt: { ...t.statusAt, canceled: after } }, "canceling");
      return;
    }
    // A request waits there for its person DECIDE_MS (an own-prompt is never waited on: it lives OWN_TTL_MS).
    const deadline = (t.mayHaveReachedAt ?? 0) + (t.kind === "own-prompt" ? OWN_TTL_MS : DECIDE_MS);
    if (after > deadline) {
      this.log("mp.out.cancel-unconfirmed");
      this.update(t, { state: "canceled", stop: "cancel-unconfirmed", attempts, statusAt: { ...t.statusAt, canceled: after } }, "canceling");
      return;
    }
    // The last try comes right after the deadline, never a whole retry delay later.
    this.update(t, { attempts, nextAttemptAt: Math.min(after + this.retryDelay(attempts), deadline + 1) }, "canceling");
  }

  /** Moves the task forward to what the recipient reports (never backwards). */
  private async apply(t: OutboundTask, v: RemoteTaskView, at: number): Promise<void> {
    const m = v.meta;
    let to: OutboundState | null = null;
    const patch: Partial<OutboundTask> = {};
    const s = { ...t.statusAt };
    // Steps the recipient passed between two polls still appear on the sender's ladder.
    if (m.seenAt) s.seen ??= at;
    if (m.allowedAt) s.allowed ??= at;
    if (m.workingAt) s.working ??= at;
    // The kind of executor the recipient chose (a kind, never a name); kept once known.
    if (m.executor && (t.kind === "ask-agent" || m.executor === "superagent") && t.executorKind !== m.executor) patch.executorKind = m.executor;
    // Etap 2: where the other Mac's agent that answers is with the request (only while it is approved there).
    const agent = v.state === "SUBMITTED" && m.agent ? m.agent : null;
    if (JSON.stringify(t.remoteAgent ?? null) !== JSON.stringify(agent)) patch.remoteAgent = agent;
    // What holds an approved request back there (its session's input guard), and its person's deadline as that Mac
    // counts it (an older Mac: 10 minutes). Both only from the other side's own answer; absent = null.
    const wait = m.wait ?? null;
    if ((t.remoteWait ?? null) !== wait) patch.remoteWait = wait;
    if (typeof m.decideBy === "number" && t.remoteDecideBy !== m.decideBy) patch.remoteDecideBy = m.decideBy;
    switch (v.state) {
      case "SUBMITTED":
        if (m.allowedAt) { to = "allowed"; s.allowed ??= at; }
        else if (m.seenAt) { to = "seen"; s.seen ??= at; }
        if (m.seenAt) s.seen ??= at;
        break;
      case "WORKING": to = "working"; s.working ??= at; patch.pollDelayMs = POLL_WORKING_MS; patch.nextAttemptAt = at + POLL_WORKING_MS; break;
      case "COMPLETED": {
        to = "answered"; s.answer = at;
        const a = v.answer ? maskForPeer(v.answer.text) : null;
        patch.answer = a && v.answer ? { text: a.text, truncated: v.answer.truncated, masked: v.answer.masked + a.hits, ...(v.answer.viaAgent === true ? { viaAgent: true } : {}) }
          : { text: "", truncated: false, masked: 0 };
        patch.delivery = t.returnTo ? "pending" : "card-only";
        break;
      }
      case "REJECTED":
        if (m.reason === "expired") { to = "expired"; s.expired = at; }
        else {
          to = "declined"; s.declined ??= at; patch.declineText = remoteLine(m.declineText, 80);
          // Stopped by the recipient while something ran there: whether it ended, as for a cancel from here.
          if (m.interrupt === "requested" || m.interrupt === "confirmed" || m.interrupt === "unconfirmed") {
            patch.stop = stopAfterCancel(m.interrupt, t);
            if (patch.stop === "interrupt-requested") patch.nextAttemptAt = at + STOP_POLL_MS;
          }
        }
        break;
      case "FAILED": to = "failed"; s.failed = at; patch.failReason = typeof m.reason === "string" && REMOTE_REASON.test(m.reason) ? m.reason : "error"; break;
      case "CANCELED":
        to = "canceled"; s.canceled ??= at;
        patch.stop = stopAfterCancel(m.interrupt, t);
        if (patch.stop === "interrupt-requested") patch.nextAttemptAt = at + STOP_POLL_MS;
        break;
      default: break;
    }
    if (!to || RANK[to] < RANK[t.state] || to === t.state) {
      if (Object.keys(patch).length || JSON.stringify(s) !== JSON.stringify(t.statusAt)) {
        try { this.update(t, { ...patch, statusAt: s }, t.state); } catch { /* raced */ }
      }
      return;
    }
    if (t.state === "canceling" && to !== "canceled" && RANK[to] < 9) return;
    if (to === "answered") {
      // The answer is shown (and announced) only once outbox.json holds it; otherwise the task stays and is read again.
      try {
        const u = await this.d.store.commitOutbound(t.id, { ...patch, state: to, statusAt: s }, { expectState: t.state });
        void this.d.journal.append({ ev: "out.answer", side: "out", taskId: t.id, kind: t.kind, content: u.answer ? { answer: u.answer.text } : null });
        try { this.d.onUpdate?.(u); } catch { /* listener */ }
      } catch (e) {
        if (!(e instanceof PersistError)) throw e;
        this.log("mp.out.answer-not-saved");
        try { this.d.store.updateOutbound(t.id, { nextAttemptAt: at + POLL_FIRST_MS }); } catch { /* gone */ }
      }
      return;
    }
    this.update(t, { ...patch, state: to, statusAt: s }, t.state);
  }

  /** Reads the interrupt outcome of a task canceled while working, or stopped by the recipient, until it is known or
   *  STOP_CONFIRM_MS passed. */
  private async confirmStop(t: OutboundTask): Promise<void> {
    const peer = this.d.trust.byId(t.peerId);
    const since = (t.state === "declined" ? t.statusAt.declined : t.statusAt.canceled) ?? t.createdAt;
    if (!peer || !peer.key || !t.remoteTaskId || this.d.now() > since + STOP_CONFIRM_MS) {
      this.update(t, { stop: "interrupt-unconfirmed" }, t.state);
      return;
    }
    // A pair read without its seal: its address is not proven, so nothing is asked there (read again later).
    if (peer.untrusted) { this.update(t, { nextAttemptAt: this.d.now() + STOP_POLL_MS }, t.state); return; }
    const g = await this.d.client.get(peer.address, peer.key, t.remoteTaskId);
    const view = g.kind === "ok" ? readRemoteTask(g.json) : null;
    if (view && view.state === (t.state === "declined" ? "REJECTED" : "CANCELED")) { await this.apply(t, view, this.d.now()); return; }
    this.update(t, { nextAttemptAt: this.d.now() + STOP_POLL_MS }, t.state);
  }

  /** Work started beside the pass (automatic repairs); `settled` resolves once all of it has ended (tests). */
  private beside: Promise<unknown> = Promise.resolve();
  private aside(p: Promise<unknown>): void { this.beside = Promise.all([this.beside, p.catch(() => undefined)]); }
  settled(): Promise<unknown> { return this.beside; }

  /** Etap 1: one automatic repair of a pair the other Mac does not know, when it may be tried now (the pair is active
   *  here — a pause here means silence, it is repaired when a person resumes or reconnects it —, keeps a pinned key, is
   *  neither `gone` nor untrusted; once per REPAIR_EVERY_MS, REPAIR_PER_DAY a day). The count lives in memory: a
   *  restart of the service starts it again (best effort; the other Mac shows one card per key whatever the count). */
  private async tryRepair(peerId: string): Promise<void> {
    const p = this.d.trust.byId(peerId);
    if (!this.d.autoRepair || !p || !p.key || p.gone || p.untrusted || p.state !== "active") return;
    const now = this.d.now();
    const tries = (this.repairs.get(peerId) ?? []).filter((at) => at > now - 24 * 60 * 60 * 1000);
    if (tries.length >= REPAIR_PER_DAY || (tries.length && tries[tries.length - 1] > now - REPAIR_EVERY_MS)) { this.repairs.set(peerId, tries); return; }
    tries.push(now);
    this.repairs.set(peerId, tries);
    try { await this.d.autoRepair({ ...p }); } catch { this.log("mp.peer.repair-error"); }
  }

  private async offerKey(peer: PeerRecord): Promise<void> {
    const now = this.d.now();
    if (!this.d.repair || (this.lastRepair.get(peer.peerId) ?? 0) > now - 3_600_000) return;
    this.lastRepair.set(peer.peerId, now);
    try { await this.d.repair(peer); } catch { /* best effort */ }
  }
}

/** A pair this Mac may send to now (paired, key known and confirmed, not changed). */
function usable(p: PeerRecord): boolean {
  return !!p.key && !p.untrusted && p.state !== "invited-out" && p.state !== "invited-in" && p.state !== "key-changed" && p.state !== "unconfirmed";
}

/** A refusal that holds the task (`HELD_REASONS`). An empty 403 is the other Mac not knowing this one (`not-paired`):
 *  the pair may be repaired there, so the request waits instead of ending. A signed `not-paired` (protocol 2) and a
 *  `not-paired` whose signature is not of the pinned key (that Mac was set up again, `refused`) say the same. None of
 *  them changes anything about trust here. */
function heldReason(r: PeerResult): string | null {
  if (r.kind === "refused" && r.status === 403 && r.error === null) return "not-paired";
  const err = r.kind === "error" ? (r.json as { error?: unknown } | null)?.error : r.kind === "refused" ? r.error : null;
  return typeof err === "string" && HELD_REASONS.includes(err) ? err : null;
}

/** Whether a `not-paired` refusal may start an automatic repair. A Mac that said protocol 2 or higher names the
 *  refusal (`{"error":"not-paired"}`, signed); the bare empty 403 of protocol 1 from such a pair comes from something
 *  else at that address (a proxy, another service), so it holds the request without poking anyone. */
function repairCue(r: PeerResult, peer: PeerRecord): boolean {
  if (typeof peer.peerProtocol === "number" && peer.peerProtocol >= 2) {
    const err = r.kind === "error" ? (r.json as { error?: unknown } | null)?.error : r.kind === "refused" ? r.error : null;
    return err === "not-paired";
  }
  return true;
}

/** What a failed delivery says about the other Mac (see `LastTryWhy`); null = nothing the person can act on. */
export function lastTryWhy(r: PeerResult): LastTryWhy | null {
  if (r.kind === "network") {
    if (r.why === "unreachable") return "offline";
    if (r.why === "connect" || r.why === "bad-gateway") return "closed";
    return null;
  }
  const err = r.kind === "error" ? (r.json as { error?: unknown } | null)?.error : r.kind === "refused" ? r.error : null;
  if ((r.kind === "refused" && r.status === 403 && r.error === null) || err === "not-paired") return "repair";
  // An older version refuses a request it cannot read: unsigned `bad-request` from its entrance, or a signed 400.
  if (r.status === 400 && (r.kind === "error" || err === "bad-request")) return "update";
  return null;
}
