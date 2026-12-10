/** Multiplayer, recipient side: hand an approved request to the session the person chose and collect the answer.
 *
 *  - One prompt, built by code from a template, sent through InputService as caller `peer` with a one-time grant.
 *    The grant is minted only while the task is `allowed` and nothing was handed off yet; a send whose text may
 *    have reached the terminal is never repeated.
 *  - Busy session: retry every 2 s up to 10 minutes, then FAILED `agent-unavailable` (nothing was typed). Meanwhile the
 *    task keeps the input guard that refuses it (`execWait`, shown on the card and to the sender as `wait`), and the
 *    journal names each new guard once (`in.exec-wait`, `exec.code`) and the last one on the failure. Codex: FAILED
 *    `codex-unsupported` without any send.
 *  - Nothing is sent once the pair no longer allows it (paused, removed, untrusted; for a prompt from another Mac of
 *    ours also the role `own` and the switch `ownControl`), checked right before every try: FAILED, nothing typed.
 *  - Another person's request is sent only while the session's permission mode is as the person approved it, checked
 *    before every try: a session that skips permission questions fails `bypass-session`, and one approved as asking
 *    whose mode is no longer known fails `permissions-unknown`, both without any send.
 *  - A send that throws may have reached the terminal: it counts as handed off (never sent again), not confirmed.
 *  - A send the session did not confirm in the input window is read once more after EXEC_CONFIRM_GRACE_MS: the marked
 *    prompt in the transcript = typed (WORKING; a turn that already ended is finished at once), otherwise FAILED
 *    `not-confirmed` (it may be in the terminal). Three truths for the sender: typed, nothing typed, not confirmed.
 *  - Working ends on Stop of that session: answer = assistant text after the marked prompt (masked, ≤ 16 000
 *    characters) → `answered` (or `answer-ready` when the person reviews answers first). StopFailure → FAILED.
 *  - Restart: a `working` task is finished from the transcript when the session is idle again, waits for Stop when
 *    it is not, and fails with `recipient-restarted` when the marked prompt is missing or the session is gone. A
 *    session not on the board yet (the board has not read its sessions) is waited for, up to EXEC_WAIT_MS.
 *  - An answer that still cannot be written after a few tries, spread over FINISH_GIVE_UP_MS, ends the task FAILED
 *    `error`. */
import { EXEC_CONFIRM_GRACE_MS, EXEC_RETRY_MS, EXEC_WAIT_MS } from "./constants";
import { buildAnswer } from "./answer-reader";
import { maskForPeer } from "./mask";
import type { GrantBook } from "./grants";
import { BUSY_REASONS, type FlowHost } from "./host";
import type { MpJournal } from "./journal";
import { newMarker, ownPrompt, recipientPrompt } from "./prompt-templates";
import { StoreError, type MultiplayerStore } from "./store";
import { PersistError } from "./fsx";
import { safeFileName, type TaskFiles } from "./task-files";
import type { TrustStore } from "./trust-store";
import type { ContentSeal } from "./own-seal";
import type { InboundReason, InboundTask } from "./types";

/** Attempts to save an answer read from a finished turn. The task fails once they are used up and the writes kept
 *  failing for FINISH_GIVE_UP_MS; before that it stays working and a later Stop or a restart reads the turn again. */
const FINISH_TRIES = 5;
const FINISH_GIVE_UP_MS = FINISH_TRIES * EXEC_RETRY_MS;
/** An InputService refusal reason as it may be written to the journal (a short code). */
const GUARD_RE = /^[a-z][a-z0-9-]{0,39}$/;

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface ExecutorDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  journal: MpJournal;
  grants: GrantBook;
  host: FlowHost;
  files: TaskFiles;
  now: () => number;
  reviewAnswers: () => boolean;
  log?: LogFn;
  /** Live view: the task started working (also after a restart) / is about to finish (last read of the tap). */
  onWorking?: (t: InboundTask) => void;
  beforeFinish?: (t: InboundTask) => Promise<void>;
  /** Seals an answer this service writes (sealed cores; null otherwise), so a restart still hands it out. */
  seal?: (taskId: string, peerId: string, text: string) => Promise<ContentSeal | null>;
  /** The task may still go to its session (its pair and, for an own-prompt, the role and the switch still allow it). */
  permitted?: (t: InboundTask) => boolean;
  /** A session missing from the host's list is really gone (`boardSettled`); absent = always. */
  settled?: () => boolean;
}

export class Executor {
  private readonly running = new Set<string>();
  private readonly sleep: (ms: number) => Promise<void>;
  private readonly log: LogFn;
  private off: (() => void) | null = null;
  private stopped = false;

  constructor(private readonly d: ExecutorDeps) {
    this.sleep = (ms) => (d.host.sleep ? d.host.sleep(ms) : new Promise((r) => { const t = setTimeout(r, ms); t.unref?.(); }));
    this.log = d.log ?? (() => undefined);
  }

  attach(): void {
    this.off ??= this.d.host.onTurnEnd((sid, failed) => {
      this.ends.set(sid, { at: this.d.now(), failed });
      if (this.ends.size > 256) this.ends.delete(this.ends.keys().next().value!);
      void this.onTurnEnd(sid, failed);
    });
  }

  /** Last Stop / StopFailure per session: a prompt confirmed late (from the transcript) may have finished already. */
  private readonly ends = new Map<string, { at: number; failed: boolean }>();
  detach(): void { this.off?.(); this.off = null; this.stopped = true; }

  /** `guard`: the input guard that refused the prompt last (journal `exec.code`, a class only). */
  private fail(t: InboundTask, reason: InboundReason, expect: InboundTask["state"], guard?: string | null): void {
    try {
      this.d.store.updateInbound(t.id, { state: "failed", reason }, { expectState: expect });
      this.d.grants.revokeTask(t.id);
      void this.d.journal.append({ ev: "in.failed", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.nameOf(t) },
        content: { reason }, ...(guard ? { exec: { executor: "claude-session" as const, outcome: reason, code: guard } } : {}) });
    } catch (e) { if (!(e instanceof StoreError)) throw e; }
  }

  /** An input guard refused the prompt of an approved task (it will be tried again): the task keeps the guard, since
   *  when and the number of tries. A new guard is written to disk and named once in the journal and the service log
   *  (a class only, never the text); the same guard again only counts the try in memory. */
  private noteWait(t: InboundTask, reason: string): void {
    const now = this.d.now();
    const prev = t.execWait ?? null;
    try {
      if (prev && prev.reason === reason) {
        this.d.store.noteInbound(t.id, { execWait: { ...prev, tries: prev.tries + 1 } }, { expectState: "allowed" });
        return;
      }
      this.d.store.updateInbound(t.id, { execWait: { reason, since: now, tries: 1 } }, { expectState: "allowed" });
    } catch (e) { if (!(e instanceof StoreError)) throw e; return; }
    this.log("mp.exec.wait", { reason });
    void this.d.journal.append({ ev: "in.exec-wait", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.nameOf(t) },
      exec: { executor: "claude-session", outcome: "waiting", code: reason } });
  }

  private unpermittedReason(t: InboundTask): InboundReason {
    const p = this.d.trust.byId(t.peerId);
    if (!p || p.untrusted) return "pair-removed";
    return p.state === "key-changed" ? "key-changed" : "agent-unavailable";
  }

  private nameOf(t: InboundTask): string { return this.d.trust.byId(t.peerId)?.displayName ?? t.owner; }

  /** After `allow`: runs the hand-off in the background (returns at once). A hand-off that throws (a file it could not
   *  write, a session list it could not read) ends the request: `error` when nothing went to the terminal,
   *  `not-confirmed` once the prompt may be there. It never stays approved with nothing running. */
  start(taskId: string): void {
    if (this.running.has(taskId)) return;
    this.running.add(taskId);
    void this.run(taskId).catch(() => {
      this.log("mp.exec.error");
      const t = this.d.store.getInbound(taskId);
      if (t?.state === "allowed") this.fail(t, t.handedOffAt ? "not-confirmed" : "error", "allowed");
    }).catch(() => undefined).finally(() => this.running.delete(taskId));
  }

  /** Sends to a session in flight, by task: a stop waits for one before it decides whether the turn needs Esc. */
  private readonly sending = new Map<string, Promise<{ outcome: string; uncertain?: boolean }>>();

  /** Whether the prompt of this task may have reached its session: a send in flight is awaited first (one that throws
   *  may have reached it); an approved task whose prompt never went (the session was busy, or the task ended before
   *  the send) has nothing to interrupt. */
  async handedOff(id: string): Promise<boolean> {
    const s = this.sending.get(id);
    if (s) {
      const r = await s.catch(() => "threw" as const);
      if (r === "threw" || r.outcome !== "refused" || r.uncertain === true) return true;
    }
    return !!this.d.store.getInbound(id)?.handedOffAt;
  }

  /** Why another person's request may not go to this session now (null = it may): its permission mode is checked
   *  against the one approved on the card. */
  private static permissionBar(t: InboundTask, s: { permissionMode?: string | null }): InboundReason | null {
    if (t.kind === "own-prompt") return null;
    if (s.permissionMode === "bypassPermissions") return "bypass-session";
    if (t.executor?.kind === "claude-session" && t.executor.permissions === "asks" && !s.permissionMode) return "permissions-unknown";
    return null;
  }

  /** Hand-offs and answers being taken (tests wait for them). */
  get busy(): boolean { return this.running.size > 0 || this.finishing > 0; }
  private finishing = 0;

  private async run(taskId: string): Promise<void> {
    let t = this.d.store.getInbound(taskId);
    if (!t || t.state !== "allowed" || !t.agentSid || t.executor?.kind === "codex-task") return;
    let sid = t.agentSid;
    const session = this.d.host.sessions().find((s) => s.sid === sid);
    if (!session) { this.fail(t, "agent-unavailable", "allowed"); return; }
    if (session.agent === "codex") { this.fail(t, "codex-unsupported", "allowed"); return; }
    const marker = newMarker();
    const name = this.nameOf(t);
    // The agent gets the request exactly as the person saw it on the card (masked); a prompt from another Mac of ours
    // is the owner's own text.
    const quote = t.kind === "own-prompt" ? t.quote : maskForPeer(t.quote).text;
    const requestFile = await this.d.files.write(t.id, "request.md", quote);
    const att = t.attachment
      ? { file: await this.d.files.write(t.id, `attachment-${safeFileName(t.attachment.filename)}`, t.attachment.text), bytes: t.attachment.bytes, sha256: t.attachment.sha256 }
      : null;
    t = this.d.store.updateInbound(t.id, { promptMarker: marker }, { expectState: "allowed" });
    const deadline = this.d.now() + EXEC_WAIT_MS;
    for (;;) {
      t = this.d.store.getInbound(taskId);
      if (!t || t.state !== "allowed" || t.handedOffAt) return;
      // Etap 2 ("Start a new agent instead"): the person moved the request from a busy session to a new one; the same
      // prompt goes there (the session is read again before every try).
      if (t.agentSid && t.agentSid !== sid) sid = t.agentSid;
      const s = this.d.host.sessions().find((x) => x.sid === sid);
      if (!s) { this.fail(t, "agent-unavailable", "allowed"); return; }
      const bar = Executor.permissionBar(t, s);
      if (bar) { this.fail(t, bar, "allowed"); return; }
      // Trust is read again right before the send: one taken back while the task waited never lets the text go. The
      // reason names the lost trust where the protocol has one (pair gone, key replaced); a pause, a dropped role or
      // `ownControl` off has none of its own and ends as `agent-unavailable` (nothing was typed).
      if (this.d.permitted && !this.d.permitted(t)) { this.fail(t, this.unpermittedReason(t), "allowed"); return; }
      // Stage 1c: a prompt from another Mac of ours goes as the owner's instruction, as caller `own`.
      const own = t.kind === "own-prompt";
      const text = own
        ? ownPrompt({ marker, fromName: name, text: quote, requestFile, terminalApp: s.terminalApp })
        : recipientPrompt({ taskId: t.id, marker, fromName: name, fromLogin: t.owner, kind: t.kind, quote, requestFile,
          attachment: att, terminalApp: s.terminalApp });
      const caller = own ? "own" as const : "peer" as const;
      const grant = this.d.grants.issue(caller, sid, text, t.id);
      const sending = this.d.host.send({ sid, text, caller, grant });
      this.sending.set(taskId, sending);
      let r: Awaited<typeof sending>;
      // A send that throws may have typed the text: it counts as executed and is never repeated.
      try { r = await sending; } catch { r = { outcome: "refused", reason: "error", requestId: "", uncertain: true }; } finally { this.sending.delete(taskId); }
      const executed = r.outcome !== "refused" || r.uncertain === true;
      if (executed) {
        // Stopped while the send was on its way: the stop reads the outcome of this send (`handedOff`).
        if (this.d.store.getInbound(taskId)?.state !== "allowed") return;
        t = this.d.store.updateInbound(t.id, { handedOffAt: this.d.now() }, { expectState: "allowed" });
        const handedAt = t.handedOffAt ?? this.d.now();
        const ok = r.requestId && (r.outcome === "sent" || r.uncertain === true) ? await this.d.host.confirmed(r.requestId, sid) : false;
        let cur = this.d.store.getInbound(taskId);
        if (!cur || cur.state !== "allowed") return;
        let typed = ok === true;
        if (!typed) {
          // The terminal may take the text later than the input window (a busy Mac, a sleeping display, a slow hook):
          // one read of the transcript after a pause. Never a second send: that could type the prompt twice.
          await this.sleep(EXEC_CONFIRM_GRACE_MS);
          if (this.d.store.getInbound(taskId)?.state !== "allowed") return;
          typed = await this.d.host.readTurn(sid, marker).then((x) => x.found, () => false);
          cur = this.d.store.getInbound(taskId);
          if (!cur || cur.state !== "allowed") return;
        }
        if (typed) {
          const w = this.d.store.updateInbound(t.id, { state: "working", workingAt: this.d.now(), execWait: null }, { expectState: "allowed" });
          void this.d.journal.append({ ev: "in.working", side: "in", taskId: w.id, kind: w.kind, peer: { login: w.owner, displayName: name } });
          try { this.d.onWorking?.(w); } catch { /* live view never fails the hand-off */ }
          // Confirmed late: the turn may have ended while it waited (its Stop found no working task then).
          const end = this.ends.get(sid);
          if (ok !== true && end && end.at >= handedAt) await this.onTurnEnd(sid, end.failed);
        } else {
          // Not confirmed: it may be in the terminal; the end of the turn cannot be observed, and sending again could
          // duplicate the request.
          this.fail(cur, "not-confirmed", "allowed");
        }
        return;
      }
      const busy = !!r.reason && BUSY_REASONS.has(r.reason);
      if (!busy || this.d.now() >= deadline) {
        const cur = this.d.store.getInbound(taskId);
        // The guard that refused last is named in the journal (a short class from InputService, never text).
        const guard = r.reason && GUARD_RE.test(r.reason) ? r.reason : null;
        if (cur && cur.state === "allowed") this.fail(cur, r.reason === "unsupported" ? "codex-unsupported" : "agent-unavailable", "allowed", guard);
        return;
      }
      this.noteWait(t, r.reason!);
      await this.sleep(EXEC_RETRY_MS);
    }
  }

  /** Stop / StopFailure of a session. */
  async onTurnEnd(sid: string, failed: boolean): Promise<void> {
    const t = this.d.store.listInbound().find((x) => x.state === "working" && x.agentSid === sid);
    if (!t) return;
    if (failed) { this.fail(t, "error", "working"); return; }
    this.finishing++;
    try { await this.finish(t); } finally { this.finishing--; }
  }

  private async finish(t: InboundTask, tries = 0, since?: number): Promise<void> {
    if (!t.agentSid || !t.promptMarker) { this.fail(t, "error", "working"); return; }
    if (this.d.beforeFinish) { try { await this.d.beforeFinish(t); } catch { /* live view */ } }
    const read = await this.d.host.readTurn(t.agentSid, t.promptMarker);
    const cur = this.d.store.getInbound(t.id);
    if (!cur || cur.state !== "working") return; // canceled meanwhile: the answer is dropped
    if (!read.found) { this.fail(cur, "error", "working"); return; }
    const answer = buildAnswer(read.text);
    // "Review answers" is about replies to other people; a prompt from another Mac of ours answers straight away.
    const review = cur.kind !== "own-prompt" && this.d.reviewAnswers();
    const now = this.d.now();
    // The other side reads the answer only once it is on disk. A failed write keeps the task working; the same turn is
    // read again a little later (a few times) and after a restart (`recover`).
    let u: InboundTask;
    try {
      const seal = this.d.seal ? await this.d.seal(cur.id, cur.peerId, answer.text) : null;
      const sealed = seal ? { answerSeal: seal } : {};
      u = await this.d.store.commitInbound(cur.id, review ? { state: "answer-ready", answer, ...sealed } : { state: "answered", answer, answeredAt: now, ...sealed },
        { expectState: "working" });
    } catch (e) {
      if (e instanceof StoreError && e.code !== "in-progress") return;
      if (!(e instanceof PersistError) && !(e instanceof StoreError)) throw e;
      this.log("mp.exec.answer-not-saved");
      const first = since ?? now;
      if (tries < FINISH_TRIES) {
        void this.sleep(EXEC_RETRY_MS).then(() => {
          const again = this.d.store.getInbound(cur.id);
          if (again && again.state === "working") return this.finish(again, tries + 1, first);
        }).catch(() => this.log("mp.exec.error"));
      } else if (this.d.now() - first >= FINISH_GIVE_UP_MS) {
        // Never left working for good: the pair is free again and the sender reads an error.
        const again = this.d.store.getInbound(cur.id);
        if (again?.state === "working") this.fail(again, "error", "working");
      }
      return;
    }
    void this.d.journal.append({ ev: review ? "in.answer-ready" : "in.answer", side: "in", taskId: u.id, kind: u.kind,
      peer: { login: u.owner, displayName: this.nameOf(u) }, content: { answer: answer.text } });
  }

  /** Restart rules for `working` (plan §6.3). Called once after the flow starts. A task whose session the board has
   *  not read yet waits in the background (checked every EXEC_RETRY_MS, decided for good after EXEC_WAIT_MS). */
  async recover(): Promise<void> {
    const deadline = this.d.now() + EXEC_WAIT_MS;
    const waiting = new Set<string>();
    for (const t of this.d.store.listInbound()) {
      // A Codex task has no session to read; its restart rule is in `codex-exec.ts`.
      if (t.state !== "working" || t.executor?.kind === "codex-task") continue;
      if (await this.recoverOne(t, false)) waiting.add(t.id);
    }
    if (waiting.size) void this.recoverLater(waiting, deadline).catch(() => this.log("mp.exec.error"));
  }

  /** true = the session is not on the board and the board may not have read it yet (`last` = decide anyway). */
  private async recoverOne(t: InboundTask, last: boolean): Promise<boolean> {
    const s = t.agentSid ? this.d.host.sessions().find((x) => x.sid === t.agentSid) : undefined;
    if (!s && t.agentSid && t.promptMarker && !last && this.d.settled?.() === false) return true;
    if (!s || !t.promptMarker) { this.fail(t, "recipient-restarted", "working"); return false; }
    const read = await this.d.host.readTurn(s.sid, t.promptMarker);
    if (!read.found) { this.fail(t, "recipient-restarted", "working"); return false; }
    try { this.d.onWorking?.(t); } catch { /* live view */ }
    if (s.idle) await this.finish(t);
    // else: the turn still runs; Stop finishes it.
    return false;
  }

  private async recoverLater(ids: Set<string>, deadline: number): Promise<void> {
    while (ids.size && !this.stopped) {
      await this.sleep(EXEC_RETRY_MS);
      if (this.stopped) return;
      const last = this.d.now() >= deadline;
      for (const id of [...ids]) {
        const t = this.d.store.getInbound(id);
        // A Stop of the session may have finished it meanwhile.
        if (!t || t.state !== "working" || !(await this.recoverOne(t, last))) ids.delete(id);
      }
    }
  }
}
