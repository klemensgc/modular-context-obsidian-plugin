/** Multiplayer: InboundTask ↔ A2A Task (protojson through the SDK's `Task.toJSON/fromJSON`). The extension metadata
 *  carries what the sender's status line needs; the answer is one Artifact named `answer`. */
import { Task, TaskState, type Artifact } from "@a2a-js/sdk";
import { ANSWER_MAX, CHAIN_DEPTH_MAX, EXT_MP } from "./constants";
import { BUSY_REASONS } from "./host";
import { scrubRemote } from "./schema";
import { AGENT_STAGES, ALL_KINDS, inboundA2AState, type AgentStage, type A2AStateName, type InboundTask, type InterruptState, type LiveIn } from "./types";

const STATE: Record<A2AStateName, TaskState> = {
  SUBMITTED: TaskState.TASK_STATE_SUBMITTED, WORKING: TaskState.TASK_STATE_WORKING, COMPLETED: TaskState.TASK_STATE_COMPLETED,
  FAILED: TaskState.TASK_STATE_FAILED, CANCELED: TaskState.TASK_STATE_CANCELED, REJECTED: TaskState.TASK_STATE_REJECTED,
};
const NAME = new Map<TaskState, A2AStateName>(Object.entries(STATE).map(([k, v]) => [v, k as A2AStateName]));

export const toTaskState = (s: A2AStateName): TaskState => STATE[s];
export const fromTaskState = (s: TaskState): A2AStateName | null => NAME.get(s) ?? null;

export interface MpTaskMeta {
  kind: InboundTask["kind"];
  awaiting: "recipient-approval" | null;
  deliveredAt: number;
  seenAt: number | null;
  allowedAt: number | null;
  workingAt: number | null;
  answeredAt: number | null;
  decideBy: number;
  reason: InboundTask["reason"];
  declineText: string | null;
  depth: number;
  /** Live view state of the task (stage 1b); absent from a stage-1 recipient. */
  live?: LiveIn;
  /** Cancel of a working task: interrupt asked, confirmed or not (absent from an older recipient). */
  interrupt?: InterruptState | null;
  /** After approval of a request to the agent: the kind of executor only (never a session name or a project). */
  executor?: "codex-task" | "claude-session" | "superagent" | null;
  /** Etap 2: where the agent that answers is with the request (`queued`, `working`, `needs-person`, `asks-owner`) and
   *  since when. A new field: an older reader takes the fields it knows one by one and never sees it; it reads the
   *  request as "allowed" until the answer. */
  agent?: { stage: AgentStage; since: number };
  /** Approved, not typed yet: the input guard of the chosen session that holds the prompt back (a `BUSY_REASONS`
   *  name). Present only while that is so; an older reader ignores it. */
  wait?: string | null;
}

// "superagent" is dropped by an older reader (its own list has the two other kinds only).
const EXECUTOR: readonly string[] = ["codex-task", "claude-session", "superagent"];

const INTERRUPT: readonly string[] = ["requested", "confirmed", "unconfirmed"];
const LIVE_IN: readonly string[] = ["off", "ready", "on", "stopped", "limit", "ended"];

export function taskMeta(t: InboundTask): MpTaskMeta {
  return {
    kind: t.kind, awaiting: t.state === "received" || t.state === "answering" ? "recipient-approval" : null,
    deliveredAt: t.deliveredAt, seenAt: t.seenAt, allowedAt: t.allowedAt, workingAt: t.workingAt, answeredAt: t.answeredAt,
    decideBy: t.decideBy, reason: t.reason, declineText: t.declineText, depth: t.depth, live: t.live ?? (t.kind === "ask-person" ? "off" : "ready"),
    interrupt: t.interrupt ?? null,
    executor: t.allowedAt && t.executor?.kind === "superagent" ? "superagent"
      : t.kind === "ask-agent" && t.allowedAt ? (t.executor?.kind ?? (t.agentSid ? "claude-session" : null)) : null,
    ...(t.state === "allowed" && t.execWait ? { wait: t.execWait.reason } : {}),
    ...(t.state === "allowed" && t.executor?.kind === "superagent" && t.agentStage ? { agent: { stage: t.agentStage.stage, since: t.agentStage.since } } : {}),
  };
}

/** What may be handed to the other side: an answer or a decline reason read from disk without its seal is not. */
export interface Shareable { answer: boolean; decline: boolean }

export function toA2ATask(raw: InboundTask, share: Shareable = { answer: true, decline: true }): Task {
  // An answer withheld after the pair's key was replaced reads as rejected, without the answer; an answer read from disk
  // without the seal of its gesture never leaves (the task reads as failed).
  const t: InboundTask = raw.withheld ? { ...raw, state: "declined", reason: raw.withheld, declineText: null }
    : raw.state === "answered" && !share.answer ? { ...raw, state: "failed", reason: "unsealed" } : raw;
  const meta = taskMeta(t);
  if (!share.decline) meta.declineText = null;
  const artifacts: Artifact[] = t.state === "answered" && t.answer && share.answer ? [{
    artifactId: `${t.id}-answer`, name: "answer", description: "", extensions: [],
    parts: [{ content: { $case: "text", value: t.answer.text }, mediaType: "text/plain", filename: "", metadata: undefined }],
    // `viaAgent` only when true: an older reader takes the fields it knows from this object and ignores the rest.
    metadata: { [EXT_MP]: { truncated: t.answer.truncated, masked: t.answer.masked, ...(t.answer.viaAgent === true ? { viaAgent: true } : {}) } },
  }] : [];
  return {
    id: t.id, contextId: t.contextId, history: [], artifacts,
    status: { state: toTaskState(inboundA2AState(t)), message: undefined, timestamp: new Date(t.updatedAt).toISOString() },
    metadata: { [EXT_MP]: meta },
  };
}

export const taskJson = (t: InboundTask): unknown => Task.toJSON(toA2ATask(t));

/** Sender side: what we read back from GetTask (already parsed by the SDK). */
export interface RemoteTaskView {
  id: string;
  state: A2AStateName | null;
  meta: Partial<MpTaskMeta>;
  answer: { text: string; truncated: boolean; masked: number; viaAgent?: boolean } | null;
}

export function readRemoteTask(json: unknown): RemoteTaskView | null {
  let t: Task;
  try { t = Task.fromJSON(json as never); } catch { return null; }
  if (!t.id || !t.status) return null;
  const meta = remoteMeta(t.metadata?.[EXT_MP]);
  const art = t.artifacts.find((a) => a.name === "answer");
  const part = art?.parts[0]?.content;
  const am = (art?.metadata?.[EXT_MP] ?? {}) as { truncated?: unknown; masked?: unknown; viaAgent?: unknown };
  return {
    id: t.id, state: fromTaskState(t.status.state), meta,
    answer: part && part.$case === "text" && typeof part.value === "string" ? remoteAnswer(part.value, am) : null,
  };
}

const STAMP_FIELDS = ["deliveredAt", "seenAt", "allowedAt", "workingAt", "answeredAt", "decideBy"] as const;
const REASON_RE = /^[a-z][a-z0-9-]{0,39}$/;

/** Extension metadata from the other Mac, field by field: timestamps only as non-negative safe integers, the reason
 *  only as a short code, the decline text only as a string up to 80 characters (cleaned again where it is stored),
 *  depth only up to the chain limit. Anything else is dropped, so a malformed peer can never put objects or huge strings here. */
export function remoteMeta(raw: unknown): Partial<MpTaskMeta> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const o = raw as Record<string, unknown>;
  const out: Partial<MpTaskMeta> = {};
  for (const k of STAMP_FIELDS) {
    const v = o[k];
    if (typeof v === "number" && Number.isSafeInteger(v) && v >= 0) (out as Record<string, number>)[k] = v;
  }
  if (o.awaiting === "recipient-approval") out.awaiting = "recipient-approval";
  if (typeof o.kind === "string" && (ALL_KINDS as readonly string[]).includes(o.kind)) out.kind = o.kind as MpTaskMeta["kind"];
  if (typeof o.reason === "string" && REASON_RE.test(o.reason)) out.reason = o.reason as MpTaskMeta["reason"];
  if (typeof o.declineText === "string" && o.declineText.length <= 80) out.declineText = o.declineText;
  if (typeof o.depth === "number" && Number.isInteger(o.depth) && o.depth >= 0 && o.depth <= CHAIN_DEPTH_MAX) out.depth = o.depth;
  if (typeof o.live === "string" && LIVE_IN.includes(o.live)) out.live = o.live as LiveIn;
  if (typeof o.interrupt === "string" && INTERRUPT.includes(o.interrupt)) out.interrupt = o.interrupt as InterruptState;
  if (typeof o.executor === "string" && EXECUTOR.includes(o.executor)) out.executor = o.executor as MpTaskMeta["executor"];
  const ag = o.agent;
  if (ag && typeof ag === "object" && !Array.isArray(ag)) {
    const a = ag as Record<string, unknown>;
    if (typeof a.stage === "string" && (AGENT_STAGES as readonly string[]).includes(a.stage) && typeof a.since === "number" && Number.isSafeInteger(a.since) && a.since >= 0) {
      out.agent = { stage: a.stage as AgentStage, since: a.since };
    }
  }
  // A guard name this build knows, or `busy` for any other text (never the other side's own string).
  if (typeof o.wait === "string") out.wait = BUSY_REASONS.has(o.wait) ? o.wait : "busy";
  return out;
}

/** The answer comes from the other person's Mac: it is held to the same limit the recipient applies (ANSWER_MAX) and
 *  every character of the one unsafe list (`schema.ts`) becomes U+FFFD before it is stored, shown or typed into a
 *  local agent's terminal. */
function remoteAnswer(text: string, am: { truncated?: unknown; masked?: unknown; viaAgent?: unknown }): { text: string; truncated: boolean; masked: number; viaAgent?: boolean } {
  const cut = text.length > ANSWER_MAX;
  return {
    text: scrubRemote(cut ? text.slice(0, ANSWER_MAX) : text),
    truncated: cut || am.truncated === true,
    masked: typeof am.masked === "number" && Number.isSafeInteger(am.masked) && am.masked >= 0 ? am.masked : 0,
    // Written from a ready draft by the other person's agent (only a literal true counts).
    ...(am.viaAgent === true ? { viaAgent: true } : {}),
  };
}
