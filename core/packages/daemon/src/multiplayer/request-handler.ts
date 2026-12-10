/** Multiplayer: the four A2A operations over our own task store (`A2ARequestHandler` from the SDK).
 *
 *  SendMessage returns at once with a SUBMITTED task (the person decides later, up to 24 hours); the SDK's
 *  DefaultRequestHandler and its event bus are not used. Streaming (live view, stage 1b) is served by the entrance and
 *  `live-hub.ts` straight on the HTTP response, so the SDK stream methods below stay unused; push notifications and
 *  the extended card are not declared and throw the matching SDK errors. Tasks are visible only to the pair (key) that created them, never to another Mac of the same login. */
import { createHash, randomBytes } from "node:crypto";
import {
  ListTasksResponse, SendMessageRequest, Task, type AgentCard, type CancelTaskRequest, type GetExtendedAgentCardRequest, type GetTaskRequest,
  type ListTaskPushNotificationConfigsResponse, type ListTasksRequest, type Message, type StreamResponse, type TaskPushNotificationConfig,
} from "@a2a-js/sdk";
import {
  ExtendedAgentCardNotConfiguredError, PushNotificationNotSupportedError, RequestMalformedError, TaskNotCancelableError, TaskNotFoundError,
  UnsupportedOperationError,
} from "@a2a-js/sdk/errors";
import type { A2ARequestHandler, ServerCallContext } from "@a2a-js/sdk/server";
import { fromTaskState, toA2ATask as toTask, type Shareable } from "./a2a-map";
import { DECIDE_MS, LIST_PAGE_MAX } from "./constants";
import type { MpJournal } from "./journal";
import { parseSendMessage, SchemaError, type ValidSendMessage } from "./schema";
import type { MultiplayerStore } from "./store";
import { INBOUND_TERMINAL, inboundA2AState, type InboundTask, type PeerRecord } from "./types";

export const CTX_PEER = "mp.peer";
export const CTX_INPUT = "mp.input";

export interface RequestHandlerDeps {
  store: MultiplayerStore;
  journal: MpJournal;
  card: () => AgentCard;
  now: () => number;
  onInbound?: (t: InboundTask) => void;
  /** Stage 1c: an own-prompt was created already approved (the flow hands it to the session at once). */
  onOwnPrompt?: (t: InboundTask) => void;
  /** A task was canceled by its sender (the flow drops grants; an own-prompt that works is interrupted). */
  onCanceled?: (before: InboundTask, after: InboundTask) => void;
  /** Whether an answer / decline reason may be handed out (false for content read from disk without its seal). */
  share?: (t: InboundTask) => Shareable;
  /** The task as the other side may read it: a lowering held in this process but not yet on disk is not shown. */
  shown?: (t: InboundTask) => InboundTask;
}

const newTaskId = (): string => `mpt_${randomBytes(12).toString("hex")}`;
const newContextId = (): string => `mpc_${randomBytes(12).toString("hex")}`;

export class MultiplayerRequestHandler implements A2ARequestHandler {
  /** Requests being written (per pair and message id): a retry while the first write runs waits for it. */
  private readonly writing = new Map<string, Promise<InboundTask>>();
  constructor(private readonly d: RequestHandlerDeps) {}

  private view(raw: InboundTask): Task {
    const t = this.shown(raw);
    return toTask(t, this.d.share ? this.d.share(t) : { answer: true, decline: true });
  }
  private shown(t: InboundTask): InboundTask { return this.d.shown ? this.d.shown(t) : t; }

  async getAgentCard(): Promise<AgentCard> { return this.d.card(); }
  async getAuthenticatedExtendedAgentCard(_p: GetExtendedAgentCardRequest, _c: ServerCallContext): Promise<AgentCard> {
    throw new ExtendedAgentCardNotConfiguredError();
  }

  private peerOf(ctx: ServerCallContext): PeerRecord {
    const p = ctx.state.get(CTX_PEER) as PeerRecord | undefined;
    if (!p || !p.login) throw new TaskNotFoundError();
    return p;
  }

  async sendMessage(params: SendMessageRequest, ctx: ServerCallContext): Promise<Message | Task> {
    const peer = this.peerOf(ctx);
    let input = ctx.state.get(CTX_INPUT) as ValidSendMessage | undefined;
    if (!input) {
      try { input = parseSendMessage(SendMessageRequest.toJSON(params)); } catch (e) {
        throw new RequestMalformedError({ message: e instanceof SchemaError ? `invalid field: ${e.field}` : "invalid request" });
      }
    }
    return this.view(this.accept(peer, input));
  }

  /** Creates the inbound task (idempotent per messageId, so a sender retry never makes a second request). A probe only
   *  returns the task its messageId made and creates nothing (TaskNotFound when there is none). */
  accept(peer: PeerRecord, input: ValidSendMessage): InboundTask {
    const dup = this.d.store.findInboundByMessage(peer.peerId, input.messageId);
    if (dup) return this.expireIfDue(dup);
    if (input.meta.probe) throw new TaskNotFoundError();
    return this.announce(this.d.store.createInbound(this.build(peer, input)), peer);
  }

  /** The entrance: like `accept`, but the task exists (for this side and the sender) only once it is on disk; a failed
   *  write throws PersistError. `openMax` (person requests): past that many waiting requests of the pair → StoreError
   *  "too-many-open" and nothing is created. The limit is checked in the write queue, so requests of the pair still
   *  being written count too. `guard` runs there as well (StoreError "refused" with its reason): a pair removed,
   *  paused or re-keyed while the request waited for the disk never gets a request. */
  async acceptDurable(peer: PeerRecord, input: ValidSendMessage, openMax: number | null, guard?: () => string | null): Promise<InboundTask> {
    const key = `${peer.peerId} ${input.messageId}`;
    const running = this.writing.get(key);
    if (running) return running;
    const dup = this.d.store.findInboundByMessage(peer.peerId, input.messageId);
    if (dup) return this.expireIfDue(dup);
    if (input.meta.probe) throw new TaskNotFoundError();
    const p = this.d.store.createInboundDurable(this.build(peer, input), { openMax, ...(guard ? { guard } : {}) }).then((t) => this.announce(t, peer));
    this.writing.set(key, p);
    try { return await p; } finally { this.writing.delete(key); }
  }

  private build(peer: PeerRecord, input: ValidSendMessage): InboundTask {
    const login = peer.login!;
    const now = this.d.now();
    // Stage 1c: the gate let an own-prompt through only for a pair with the role `own` (and every other condition), so
    // there is no card: the task starts approved, bound to the session the controlling Mac named.
    const own = input.meta.kind === "own-prompt" && input.meta.own ? input.meta.own : null;
    const t: InboundTask = {
      id: newTaskId(), owner: login, peerId: peer.peerId, senderTaskId: input.meta.senderTaskId, contextId: newContextId(), messageId: input.messageId,
      kind: input.meta.kind, quote: input.quote, attachment: input.attachment,
      contentHash: contentHashOf(input), depth: input.meta.chain?.depth ?? 0, parentLogin: input.meta.chain?.parentLogin ?? null,
      referenceTaskIds: input.referenceTaskIds, hasReturnTo: input.meta.returnContext.hasReturnTo,
      // Etap 2: "Always allow" (`alwaysOpenQuestions`) no longer opens a question for the person's answer: a request of
      // such a pair is handed to this Mac's agent that answers by the flow, right after it is on disk (`onInbound`).
      state: own ? "allowed" : "received",
      reason: null, declineText: null, decideBy: now + DECIDE_MS, deliveredAt: now, seenAt: null, allowedAt: own ? now : null, workingAt: null,
      answeredAt: null, updatedAt: now, agentSid: own ? own.sid : null, promptMarker: null, answer: null, ...(own ? { live: "ready" as const } : {}),
      // Protocol 2: the sender's marker (`update` = a request to update modularOS); display only.
      ...(input.meta.note === "update" ? { note: "update" as const } : {}),
    };
    return t;
  }

  private announce(created: InboundTask, peer: PeerRecord): InboundTask {
    const t = created;
    const login = peer.login!;
    const own = t.kind === "own-prompt";
    void this.d.journal.append({ ev: own ? "in.own.received" : "in.received", side: "in", taskId: t.id, peer: { login, displayName: peer.displayName }, kind: t.kind,
      hashes: { content: t.contentHash, ...(t.attachment ? { attachment: t.attachment.sha256 } : {}) },
      content: { quote: t.quote, ...(t.attachment ? { attachment: t.attachment.text } : {}) } });
    try { this.d.onInbound?.(created); } catch { /* listener errors never fail the request */ }
    if (own) { try { this.d.onOwnPrompt?.(created); } catch { /* the hand-off reports its own failure */ } }
    return created;
  }

  /** The task exists and belongs to this peer (used to tell "not supported" from "not found"). */
  ownsTask(peer: PeerRecord, id: string): boolean {
    const t = this.d.store.getInbound(id);
    return !!t && t.peerId === peer.peerId;
  }

  /** The task of this peer (TaskNotFound otherwise), after the expiry check (live view subscription). */
  ownedTask(peer: PeerRecord, id: string): InboundTask {
    const t = this.d.store.getInbound(id);
    if (!t || t.peerId !== peer.peerId) throw new TaskNotFoundError();
    return this.expireIfDue(t);
  }

  /** A task waiting for the person past `decideBy` becomes REJECTED/expired (checked on every read and by a timer). */
  expireIfDue(t: InboundTask): InboundTask {
    if ((t.state === "received" || t.state === "answering") && this.d.now() > t.decideBy) {
      const u = this.d.store.updateInbound(t.id, { state: "expired", reason: "expired" }, { expectState: ["received", "answering"] });
      void this.d.journal.append({ ev: "in.expired", side: "in", taskId: t.id, peer: { login: t.owner, displayName: "" }, kind: t.kind });
      return u;
    }
    return t;
  }

  async *sendMessageStream(_p: SendMessageRequest, _c: ServerCallContext): AsyncGenerator<StreamResponse, void, undefined> {
    throw new UnsupportedOperationError({ message: "Streaming is not supported" });
  }

  private own(id: string, ctx: ServerCallContext): InboundTask {
    const peer = this.peerOf(ctx);
    const t = typeof id === "string" ? this.d.store.getInbound(id) : null;
    if (!t || t.peerId !== peer.peerId) throw new TaskNotFoundError();
    return this.expireIfDue(t);
  }

  async getTask(params: GetTaskRequest, ctx: ServerCallContext): Promise<Task> {
    const t = this.own(params.id, ctx);
    const view = this.view(t);
    // The sender has the answer once a read handed it out (a later key change no longer withholds it). The mark counts
    // (the screen here says "delivered") only once it is on disk; a failed write leaves it for the next read.
    if (view.artifacts.length && !t.answerReadAt) { try { await this.d.store.commitInbound(t.id, { answerReadAt: this.d.now() }); } catch { /* next read */ } }
    return view;
  }

  async listTasks(params: ListTasksRequest, ctx: ServerCallContext): Promise<ListTasksResponse> {
    const peer = this.peerOf(ctx);
    const size = Math.min(Math.max(1, params.pageSize ?? LIST_PAGE_MAX), LIST_PAGE_MAX);
    const offset = params.pageToken ? Number(params.pageToken) : 0;
    if (!Number.isSafeInteger(offset) || offset < 0) throw new RequestMalformedError({ message: "invalid pageToken" });
    const want = params.status ? fromTaskState(params.status) : null;
    const mine = this.d.store.listInbound().filter((t) => t.peerId === peer.peerId).map((t) => this.expireIfDue(t))
      .filter((t) => !want || inboundA2AState(this.shown(t)) === want)
      .sort((a, b) => b.deliveredAt - a.deliveredAt);
    const page = mine.slice(offset, offset + size);
    const next = offset + size < mine.length ? String(offset + size) : "";
    return { tasks: page.map((t) => this.view(t)), nextPageToken: next, pageSize: size, totalSize: mine.length };
  }

  async cancelTask(params: CancelTaskRequest, ctx: ServerCallContext): Promise<Task> {
    const t = this.own(params.id, ctx);
    if (INBOUND_TERMINAL.has(t.state)) throw new TaskNotCancelableError();
    // On disk before the sender is told: a failed write throws PersistError (503), the sender asks again.
    // A prompt already handed to the session (working, or still waiting for its confirmation) may be running there:
    // the cancel asks for an interrupt, so the sender never reads "nothing was typed" for it.
    const reached = t.state === "working" || (t.state === "allowed" && !!t.handedOffAt && t.executor?.kind !== "codex-task");
    const u = await this.d.store.commitInbound(t.id, { state: "canceled", reason: "canceled", interrupt: reached ? "requested" : null }, { expectState: t.state });
    void this.d.journal.append({ ev: "in.canceled", side: "in", taskId: t.id, peer: { login: t.owner, displayName: "" }, kind: t.kind });
    try { this.d.onCanceled?.(t, u); } catch { /* listener */ }
    return this.view(u);
  }

  async createTaskPushNotificationConfig(_p: TaskPushNotificationConfig, _c: ServerCallContext): Promise<TaskPushNotificationConfig> { throw new PushNotificationNotSupportedError(); }
  async getTaskPushNotificationConfig(): Promise<TaskPushNotificationConfig> { throw new PushNotificationNotSupportedError(); }
  async listTaskPushNotificationConfigs(): Promise<ListTaskPushNotificationConfigsResponse> { throw new PushNotificationNotSupportedError(); }
  async deleteTaskPushNotificationConfig(): Promise<void> { throw new PushNotificationNotSupportedError(); }
  async *resubscribe(): AsyncGenerator<StreamResponse, void, undefined> { throw new UnsupportedOperationError({ message: "Streaming is not supported" }); }
}

/** Canonical content hash (plan §4.3): sorted keys, computed from the bytes received. */
export function contentHashOf(input: Pick<ValidSendMessage, "quote" | "attachment"> & { meta: { kind: string; chain: { depth: number; parentLogin: string | null } | null } }): string {
  const obj = {
    attachment: input.attachment ? { filename: input.attachment.filename, mediaType: input.attachment.mediaType, sha256: input.attachment.sha256 } : null,
    chain: input.meta.chain ? { depth: input.meta.chain.depth, parentLogin: input.meta.chain.parentLogin } : null,
    kind: input.meta.kind, quote: input.quote,
  };
  return canonicalHash(obj);
}

export function canonicalJson(v: unknown): string {
  if (v === null || typeof v !== "object") return JSON.stringify(v);
  if (Array.isArray(v)) return `[${v.map(canonicalJson).join(",")}]`;
  const o = v as Record<string, unknown>;
  return `{${Object.keys(o).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(o[k])}`).join(",")}}`;
}

export const canonicalHash = (v: unknown): string => createHash("sha256").update(canonicalJson(v)).digest("base64url");

export { ListTasksResponse, Task };
