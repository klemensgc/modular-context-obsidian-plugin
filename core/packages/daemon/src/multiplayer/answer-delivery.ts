/** Multiplayer, sender side: an answer goes to the session that needed it (`returnTo`), as data in a template with a
 *  header naming who answered, through InputService as caller `peer-answer` with a one-time grant minted here only for
 *  that task and that recorded session. InputService only pastes it into the prompt and never presses Enter: the answer
 *  is text from another Mac, so it reaches the agent only when the person here sends it. Busy session: retry up to 30
 *  minutes. Gone or never idle: the answer stays a card (`card-only`); a session not on the board yet (right after a
 *  restart, before the board has read its sessions) is waited for like a busy one. A Codex session gets the answer pasted the same way
 *  (only in a terminal of the host, where InputService checks the Codex composer); anywhere else it stays a card. The full answer is always kept in the
 *  outbox and in the journal.
 *
 *  Between people an answer is pasted into the session only when every condition holds at that moment: an agent's answer
 *  (`ask-agent`; an answer typed by a person always stays a card), the session recorded with the sealed request is a
 *  Claude Code or Codex session of this Mac known to ask permission questions (one that skips them or whose mode is not known
 *  keeps the card), the pair is still active and requests are still
 *  accepted here. Anything else: `card-only`. In the beta files for review have no screen, so only `ask-agent` goes.
 *  One exception for a person's answer (`ask-person`): the question was asked by an agent of this Mac and sent by the
 *  person here (`agentAsked`, kept by AgentAsks while that setting is on); the same conditions apply.
 *
 *  Every attempt is on disk (`deliveryTryAt`) before the text is handed to InputService; a restart that finds an attempt
 *  without its outcome leaves the answer a card (`unsure`), so an answer is never pasted twice. */
import { ANSWER_DELIVERY_WAIT_MS, EXEC_RETRY_MS } from "./constants";
import type { GrantBook } from "./grants";
import { BUSY_REASONS, type FlowHost, type FlowSendResult, type FlowSession } from "./host";
import type { MpJournal } from "./journal";
import { answerPrompt, newMarker } from "./prompt-templates";
import { StoreError, type MultiplayerStore } from "./store";
import type { TaskFiles } from "./task-files";
import type { TrustStore } from "./trust-store";
import type { DeliveryNote, MpConfig, OutboundTask } from "./types";

export interface AnswerDeliveryDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  journal: MpJournal;
  grants: GrantBook;
  host: FlowHost;
  files: TaskFiles;
  now: () => number;
  /** The beta scope between people (the core's `beta`). */
  beta?: () => boolean;
  /** Settings of this Mac (`acceptRequests`). */
  config?: () => MpConfig;
  /** A session missing from the host's list is really gone (`boardSettled`); absent = always. */
  settled?: () => boolean;
  /** The outgoing task is a question an agent of this Mac asked (AgentAsks); absent = never. */
  agentAsked?: (outId: string) => boolean;
}

export class AnswerDelivery {
  private readonly running = new Set<string>();
  private readonly sleep: (ms: number) => Promise<void>;
  constructor(private readonly d: AnswerDeliveryDeps) {
    this.sleep = (ms) => (d.host.sleep ? d.host.sleep(ms) : new Promise((r) => { const t = setTimeout(r, ms); t.unref?.(); }));
  }

  get busy(): boolean { return this.running.size > 0; }

  /** Outbound update hook: picks up answered tasks with a pending delivery. */
  consider(t: OutboundTask): void {
    if (t.state !== "answered" || t.delivery !== "pending" || this.running.has(t.id)) return;
    // An attempt whose outcome is not known (a restart came in between): the text may already stand in that prompt.
    if (t.deliveryTryAt) { this.settle(t.id, "card-only", "unsure"); return; }
    const no = this.refusal(t);
    if (no) { this.settle(t.id, "card-only", no); return; }
    this.running.add(t.id);
    // An error after the mark is on disk may come after the paste: the card says the answer may also be there.
    void this.run(t.id).catch(() => this.settle(t.id, "card-only", this.tried(t.id) ? "unsure" : "refused")).finally(() => this.running.delete(t.id));
  }

  /** The conditions that do not depend on the session (checked again before each attempt); null = all hold. */
  private refusal(t: OutboundTask): DeliveryNote | null {
    if (t.kind === "own-prompt") return null;
    const asked = t.kind === "ask-person" && this.d.agentAsked?.(t.id) === true;
    if (t.kind !== "ask-agent" && !asked && (this.d.beta?.() === true || t.kind !== "review-attachment")) return "refused";
    const p = this.d.trust.byId(t.peerId);
    if (!p || p.untrusted || p.state !== "active") return "pair";
    if (this.d.config && this.d.config().acceptRequests !== true) return "not-accepting";
    return null;
  }

  /** An attempt is marked on disk and its outcome is not known yet. */
  private tried(id: string): boolean {
    try { return !!this.d.store.getOutbound(id)?.deliveryTryAt; } catch { return true; }
  }

  private settle(id: string, delivery: "delivered-to-agent" | "card-only", note: DeliveryNote): void {
    try {
      const u = this.d.store.updateOutbound(id, { delivery, deliveryNote: note, deliveryTryAt: null,
        ...(delivery === "delivered-to-agent" ? { deliveryAt: this.d.now() } : {}) });
      void this.d.journal.append({ ev: "out.delivery", side: "out", taskId: id, kind: u.kind, content: { reason: `${delivery} ${note}` } });
    } catch (e) { if (!(e instanceof StoreError)) throw e; }
  }

  /** One paste of an answer into a session of this Mac: the answer as data between markers under a header naming who
   *  answered, a one-time `peer-answer` grant for exactly that text, session and task, and InputService, which only
   *  pastes for this caller and never presses Enter. Used by the delivery to `returnTo` and by the person's own
   *  "give to a session" (`outbox/{id}/give`). */
  async paste(t: OutboundTask, s: FlowSession, fromName: string, marker: string, answerFile: string): Promise<FlowSendResult> {
    const text = answerPrompt({ outId: t.id, marker, fromName, fromAgent: t.kind === "ask-agent", answer: t.answer?.text ?? "", answerFile, terminalApp: s.terminalApp });
    const grant = this.d.grants.issue("peer-answer", s.sid, text, t.id);
    return this.d.host.send({ sid: s.sid, text, caller: "peer-answer", grant });
  }

  private async run(id: string): Promise<void> {
    const t0 = this.d.store.getOutbound(id);
    if (!t0 || !t0.returnTo || !t0.answer) { this.settle(id, "card-only", "refused"); return; }
    const sid = t0.returnTo;
    const peer = this.d.trust.byId(t0.peerId);
    const fromName = peer?.displayName ?? "the other person";
    const answerFile = await this.d.files.write(t0.id, "answer.md", t0.answer.text);
    const marker = newMarker();
    const deadline = this.d.now() + ANSWER_DELIVERY_WAIT_MS;
    for (;;) {
      const t = this.d.store.getOutbound(id);
      if (!t || t.delivery !== "pending" || !t.answer) return;
      const s = this.d.host.sessions().find((x) => x.sid === sid);
      if (!s && this.d.settled?.() === false && this.d.now() < deadline) { await this.sleep(EXEC_RETRY_MS); continue; }
      // A session that skips permission questions would act on the answer without asking, and one whose mode is not known
      // may: another person's answer gets a card there.
      const asks = !!s?.permissionMode && s.permissionMode !== "bypassPermissions";
      const no = !s ? "gone"
        : s.permissionMode === "bypassPermissions" || (t.kind !== "own-prompt" && !asks) ? "permissions" : this.refusal(t);
      if (no) { this.settle(id, "card-only", no); return; }
      // The attempt is on disk before anything is typed: a restart never pastes the same answer again.
      try {
        await this.d.store.commitOutbound(id, { deliveryTryAt: this.d.now() }, { expectState: "answered" });
      } catch {
        this.settle(id, "card-only", "not-saved");
        return;
      }
      const r = await this.paste(t, s!, fromName, marker, answerFile);
      // `pasted` only when InputService says the text stands in the prompt and was not submitted.
      if (r.outcome === "typed-not-submitted") { this.settle(id, "delivered-to-agent", "pasted"); return; }
      // Anything that may have typed without saying so (an outcome not known, an error inside the send, or a submit that
      // must never happen for this caller): the answer stays a card and the line says it may also be in that session.
      if (r.outcome !== "refused" || r.uncertain || r.reason === "error") { this.settle(id, "card-only", "unsure"); return; }
      if (r.reason === "unsupported-terminal") { this.settle(id, "card-only", "terminal-app"); return; }
      if (r.reason === "unsupported") { this.settle(id, "card-only", "codex"); return; }
      if (!r.reason || !BUSY_REASONS.has(r.reason)) { this.settle(id, "card-only", "refused"); return; }
      if (this.d.now() >= deadline) { this.settle(id, "card-only", "never-free"); return; }
      // A clean refusal typed nothing: the next attempt writes its own mark.
      try { this.d.store.updateOutbound(id, { deliveryTryAt: null }); } catch (e) { if (!(e instanceof StoreError)) throw e; }
      await this.sleep(EXEC_RETRY_MS);
    }
  }
}
