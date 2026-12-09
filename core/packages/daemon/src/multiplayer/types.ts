/** Multiplayer: records kept on disk and the state machines of both sides (as data, enforced by the store). */
import type { ContentSeal, OwnControlSeal, OwnGrant, PairSeal } from "./own-seal";
import type { JwkP256 } from "../remote/state-schema";

export type { JwkP256 };

/** `own-prompt` (stage 1c) is not a request between people: it is a prompt from another Mac of the same person with the
 *  role `own`, created only by the human routes `own/*` and never by a draft (`REQUEST_KINDS` lists the person kinds). */
export type RequestKind = "ask-person" | "ask-agent" | "review-attachment" | "own-prompt";
export const REQUEST_KINDS: readonly RequestKind[] = Object.freeze(["ask-person", "ask-agent", "review-attachment"]);
export const ALL_KINDS: readonly RequestKind[] = Object.freeze([...REQUEST_KINDS, "own-prompt"]);

/** `unconfirmed`: the other person accepted our invite (key and login known) but nobody on this Mac compared the code
 *  yet; nothing is taken from it and nothing goes to it until the app confirms its key. */
export type PeerState = "invited-out" | "invited-in" | "unconfirmed" | "active" | "paused" | "key-changed";

export interface PeerRecord {
  peerId: string;
  /** Tailscale login; null only for an outgoing invite that was not accepted yet. */
  login: string | null;
  displayName: string;
  address: string;
  key: JwkP256 | null;
  keyId: string | null;
  /** A new key offered by a known login (state key-changed); trusted only after a human confirms it. */
  candidateKey?: JwkP256 | null;
  candidateKeyId?: string | null;
  /** State before `key-changed` (restored when the pinned key proves it is still in use, or after confirm-key). */
  keyChangedFrom?: "active" | "paused" | null;
  state: PeerState;
  /** Why the pause was not a human gesture (display only, never trust): `update` = the pair came from a version that did
   *  not seal its state yet; `check` = its state on disk did not match its seal. Gone once a human resumes or pauses. */
  pausedBy?: PauseReason | null;
  alwaysOpenQuestions: boolean;
  /** Random id binding an invite to its acceptance (sent in `pair`, echoed in `pair/accept`). */
  inviteId: string | null;
  createdAt: number;
  updatedAt: number;
  createdVia: "human" | "invite";
  /** Stage 1c. `own` on this Mac for this pair = this Mac takes prompts from that Mac (another Mac of the same login).
   *  Set only by a human on this Mac (`peers/own`); dropped by a key change, a key confirmation or a revoke. Absent = person. */
  role?: PeerRole;
  /** Seal of the role made by the installation key (`own-seal.ts`); with `keyPolicy: "supervisor-only"` the role counts
   *  only with a seal valid for the current pinned key of the pair and the current installation key. */
  ownGrant?: OwnGrant | null;
  /** Seal of the pair made by the installation key over {peerId, keyId, login, address} (`own-seal.ts`); with
   *  `keyPolicy: "supervisor-only"` a pair counts as active, paused or key-changed only with a valid one. */
  pairSeal?: PairSeal | null;
  /** Read from disk without a valid seal: shown, never trusted (the gate answers its requests with an empty 403). */
  untrusted?: boolean;
  /** Why the pair waits for the code comparison (display only): `update` = a pair with the role `own` from a version
   *  before pair seals (its address was never sealed); `check` = the pair on disk did not match its seal. */
  untrustedBy?: PauseReason | null;
  /** Version of the other side's service, as it said at pairing (data only). */
  peerVersion?: string | null;
  /** A pairing message we still owe the other Mac, retried until this time (survives a restart). */
  owedAcceptUntil?: number | null;
  owedInviteUntil?: number | null;
  /** The pair started from an invite link (display only, never trust): here the link was made and spent by the
   *  other Mac's request, or this Mac joined with a link of the other one. */
  viaLink?: boolean;
  /** Joined by a link, but the other Mac answered with another key than the link named: the pair waits for the code
   *  comparison (display only). */
  linkKeyMismatch?: boolean;
}

export type PeerRole = "person" | "own";
export type PauseReason = "update" | "check";

/** `ownControl`: this Mac takes prompts from pairs with the role `own` (stage 1c; off by default, separate from `acceptRequests`). */
export interface MpConfig { v: 1; acceptRequests: boolean; reviewAnswers: boolean; ownControl: boolean;
  /** Seal of `ownControl:true` made by the installation key (only the state "on" is sealed; see `own-seal.ts`). */
  ownControlSeal?: OwnControlSeal | null }
export const DEFAULT_CONFIG: MpConfig = Object.freeze({ v: 1, acceptRequests: true, reviewAnswers: false, ownControl: false }) as MpConfig;

export interface AttachmentRecord { filename: string; mediaType: string; bytes: number; sha256: string; text: string }

// ── Recipient side ──
export type InboundState = "received" | "answering" | "allowed" | "working" | "answer-ready"
  | "answered" | "declined" | "expired" | "failed" | "canceled";
export type A2AStateName = "SUBMITTED" | "WORKING" | "COMPLETED" | "FAILED" | "CANCELED" | "REJECTED";
export type InboundReason = "declined" | "expired" | "key-changed" | "recipient-restarted" | "agent-unavailable"
  | "codex-unsupported" | "canceled" | "stopped" | "stop-unconfirmed" | "error" | "pair-removed" | "unsealed"
  | "no-codex" | "bad-project" | "timeout" | "too-much-output" | "codex-error" | "bypass-session" | "permissions-unknown"
  /** The prompt went to the terminal, but neither the session's hook nor one later read of its transcript showed it:
   *  it may have reached the agent (never sent again). `agent-unavailable` is used only when nothing went out. */
  | "not-confirmed";

/** What a Claude Code session does about permission questions, as the card says it: it asks, or its mode is not known
 *  (a session that skips them is never an executor of another person's request). */
export type SessionPermissions = "asks" | "unknown";

/** Sandbox of a new Codex task: read-only unless the person picked writing on the card. No other value exists. */
export type CodexMode = "read-only" | "workspace-write";
export const CODEX_MODES: readonly CodexMode[] = Object.freeze(["read-only", "workspace-write"]);

/** Who answers an approved request, as the person chose it on the card. A Claude Code session keeps its id in
 *  `agentSid`; a new Codex task records the real path of the project, the name the card showed for it (`projectName`:
 *  its folder name, or the end of its shown path when two projects share that name) and the sandbox. */
export type ExecutorRecord = { kind: "claude-session"; permissions?: SessionPermissions } | { kind: "codex-task"; project: string; projectName: string; mode: CodexMode };

/** The process of a Codex task, written before the task counts as working (a restart ends it only when `ps` still
 *  shows the same process: same id, same start time, same command). `ended` = this service saw it exit. */
export interface CodexProc { pid: number; started: string; bin: string; ended?: boolean }

/** Live view, recipient side: off = the person turned it off at approval; ready = offered, work not started; on = the
 *  tap runs; stopped = "Stop sharing" (survives a restart); limit = the per-task limit was reached; ended = turn over. */
export type LiveIn = "off" | "ready" | "on" | "stopped" | "limit" | "ended";
/** Live view, sender side (memory only, except the last value kept in the outbox for the board). */
export type LiveOut = "unavailable" | "connecting" | "on" | "reconnecting" | "stopped" | "limit" | "ended";
export type LiveKind = "say" | "tool" | "tool-end" | "state";
export type LiveStateName = "working" | "sharing-stopped" | "limit" | "ended";
/** One event of the live view as it travels (text already masked and cut on the recipient). */
export interface LiveEvent { seq: number; kind: LiveKind; text: string; elapsedMs: number; ok?: boolean; cut?: boolean }

export interface InboundTask {
  id: string;
  /** Tailscale login of the sender (data only; tasks are visible only to the pair `peerId`). */
  owner: string;
  peerId: string;
  senderTaskId: string;
  contextId: string;
  messageId: string;
  kind: RequestKind;
  quote: string;
  attachment: AttachmentRecord | null;
  contentHash: string;
  depth: number;
  parentLogin: string | null;
  referenceTaskIds: string[];
  hasReturnTo: boolean;
  state: InboundState;
  reason: InboundReason | null;
  declineText: string | null;
  decideBy: number;
  deliveredAt: number;
  seenAt: number | null;
  allowedAt: number | null;
  workingAt: number | null;
  answeredAt: number | null;
  updatedAt: number;
  agentSid: string | null;
  promptMarker: string | null;
  /** `viaAgent`: the person sent it while a ready draft by the agent of this Mac existed (`draft.ts`); absent = no. */
  answer: { text: string; truncated: boolean; masked: number; viaAgent?: boolean } | null;
  /** Set once the hand-off to the agent was attempted with an executed outcome (never sent twice). */
  handedOffAt?: number | null;
  /** Live view (stage 1b); absent on tasks from stage 1 = "off". */
  live?: LiveIn;
  /** Cancel by the sender or stop by the person here: the session's turn (Esc) or the Codex task's processes asked to
   *  end (`requested`), ended (`confirmed`: the host took Esc, or no process of the task is left) or not known to have
   *  ended (`unconfirmed`, e.g. the host is gone or a process outlived the stop). Absent/null = nothing was running. */
  interrupt?: InterruptState | null;
  /** Seal of the answer text / of the decline reason made at the human's gesture (sealed cores only). */
  answerSeal?: ContentSeal | null;
  declineSeal?: ContentSeal | null;
  /** An answered task whose answer is no longer handed out (the pair's key was replaced before the sender read it). */
  withheld?: "key-changed" | null;
  /** The sender read the answer (a GetTask that returned it). */
  answerReadAt?: number | null;
  /** Who answers (set at approval; absent on older tasks = a Claude Code session in `agentSid`). */
  executor?: ExecutorRecord | null;
  /** A Codex task's process (see `CodexProc`). */
  codex?: CodexProc | null;
}

export type InterruptState = "requested" | "confirmed" | "unconfirmed";

export const INBOUND_TERMINAL: ReadonlySet<InboundState> = new Set(["answered", "declined", "expired", "failed", "canceled"]);

/** Recipient transitions (plan §6.2). Terminal states have no exits. */
export const INBOUND_TRANSITIONS: Readonly<Record<InboundState, readonly InboundState[]>> = Object.freeze({
  received: ["answering", "declined", "expired", "answered", "allowed", "canceled", "failed"],
  answering: ["declined", "expired", "answered", "canceled", "failed"],
  allowed: ["working", "failed", "canceled", "declined"],
  working: ["answer-ready", "answered", "declined", "failed", "canceled"],
  "answer-ready": ["answered", "declined", "canceled", "failed"],
  answered: [], declined: [], expired: [], failed: [], canceled: [],
});

export function inboundA2AState(t: Pick<InboundTask, "state">): A2AStateName {
  switch (t.state) {
    case "received": case "answering": case "allowed": return "SUBMITTED";
    case "working": case "answer-ready": return "WORKING";
    case "answered": return "COMPLETED";
    case "declined": case "expired": return "REJECTED";
    case "failed": return "FAILED";
    case "canceled": return "CANCELED";
  }
}

// ── Sender side ──
export type OutboundState = "queued" | "waiting-for-peer" | "held" | "delivered" | "seen" | "allowed" | "working"
  | "canceling" | "answered" | "declined" | "expired" | "failed" | "canceled";
export type OutboundStatusLabel = "Sent" | "Waiting for his Mac" | "Delivered" | "Seen" | "Allowed" | "Working" | "Answer"
  | "Declined" | "Expired" | "Failed" | "Canceled";

export interface OutboundTask {
  id: string;
  peerId: string;
  kind: RequestKind;
  quote: string;
  attachment: AttachmentRecord | null;
  contentHash: string;
  /** Session that needed the answer (never leaves this Mac); null = card only. */
  returnTo: string | null;
  depth: number;
  chainParent: string | null;
  /** Chain: login of the person who asked us (sent as `chain.parentLogin`). */
  parentLogin?: string | null;
  referenceTaskIds: string[];
  state: OutboundState;
  heldReason: string | null;
  failReason: string | null;
  declineText: string | null;
  remoteTaskId: string | null;
  /** messageId of the SendMessage; reused on every retry so the recipient can drop duplicates. */
  messageId: string;
  /** When the last send ended whose outcome said nothing (connected, then the answer was lost or unreadable): the
   *  recipient may hold the task although `remoteTaskId` is null, so a cancel asks there first. Null/absent = every
   *  send so far was refused or never connected. */
  mayHaveReachedAt?: number | null;
  attempts: number;
  nextAttemptAt: number;
  pollDelayMs: number;
  createdAt: number;
  lastContactAt: number | null;
  statusAt: Partial<Record<"sent" | "delivered" | "seen" | "allowed" | "working" | "answer" | "declined" | "expired" | "failed" | "canceled", number>>;
  /** `viaAgent`: the other Mac said the answer was sent from a ready draft by its agent; absent = no (or an older Mac). */
  answer: { text: string; truncated: boolean; masked: number; viaAgent?: boolean } | null;
  delivery: "delivered-to-agent" | "card-only" | "pending" | null;
  /** Why the answer went where it went (see `DeliveryNote`); null/absent = nothing to say (no `returnTo`, older task). */
  deliveryNote?: DeliveryNote | null;
  /** When the answer was pasted into `returnTo`. */
  deliveryAt?: number | null;
  /** On disk before every attempt to paste the answer: a restart that finds it cannot tell whether the text reached the
   *  session, so the answer stays a card and is never pasted twice. Cleared after a clean refusal. */
  deliveryTryAt?: number | null;
  /** Name of the `returnTo` session when the request was previewed (display only, never leaves this Mac). */
  returnName?: string | null;
  /** Who works on the request on the other Mac (kind only, from the recipient's task; never a name or a project). */
  executorKind?: "codex-task" | "claude-session" | null;
  /** Live view state last seen (stage 1b; the events themselves stay in memory only). */
  live?: LiveOut | null;
  /** own-prompt (stage 1c): the session on the target Mac. */
  ownSid?: string | null;
  /** What "Stop" achieved (null = not canceled), see `StopState`. */
  stop?: StopState | null;
  /** Seal of the outgoing content made at the human's gesture (sealed cores only). */
  seal?: ContentSeal | null;
}

/** Where an answer to a request with `returnTo` ended: `pasted` (in that session's prompt, never submitted), `gone` (the
 *  session is closed), `codex` (a Codex session takes no answer yet), `permissions` (the session skips permission
 *  questions or its mode is not known), `never-free` (busy for 30 minutes), `pair` (the pair is no longer active),
 *  `not-accepting` (requests are off here), `terminal-app` (Terminal.app would send Enter with the text), `refused`
 *  (another refusal), `unsure` (a restart came between an attempt and its outcome), `not-saved` (the attempt could not be
 *  recorded on disk first). */
export type DeliveryNote = "pasted" | "gone" | "codex" | "permissions" | "never-free" | "pair" | "not-accepting" | "terminal-app"
  | "refused" | "unsure" | "not-saved";

/** Stop of an outgoing task, kept apart from the task state: `cancel-requested` (asked, the recipient has not answered),
 *  `queue-canceled` (it never started working there), `interrupt-requested` (it was working; Esc asked, not confirmed
 *  yet), `interrupt-confirmed` (the recipient's host took Esc for the session of this turn), `interrupt-unconfirmed`
 *  (no confirmation: host gone, recipient unreachable or too old to tell), `cancel-unconfirmed` (a send whose answer
 *  was lost may have reached the recipient, and it could not be asked within the time its copy waits there). Ending
 *  a task never closes the session. */
export type StopState = "cancel-requested" | "queue-canceled" | "interrupt-requested" | "interrupt-confirmed" | "interrupt-unconfirmed"
  | "cancel-unconfirmed";

export const OUTBOUND_TERMINAL: ReadonlySet<OutboundState> = new Set(["answered", "declined", "expired", "failed", "canceled"]);

/** Sender transitions (plan §6.1). Terminal states have no exits. An open task also takes `canceled` straight from
 *  the recipient's answer (a cancel that reached it while this side never wrote its own `canceling`), so it never
 *  stays open after the other side ended it. */
export const OUTBOUND_TRANSITIONS: Readonly<Record<OutboundState, readonly OutboundState[]>> = Object.freeze({
  queued: ["waiting-for-peer", "held", "delivered", "seen", "allowed", "working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  "waiting-for-peer": ["queued", "held", "delivered", "seen", "allowed", "working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  held: ["queued", "waiting-for-peer", "delivered", "seen", "allowed", "working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  delivered: ["seen", "allowed", "working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  seen: ["allowed", "working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  allowed: ["working", "answered", "declined", "expired", "failed", "canceling", "canceled"],
  working: ["answered", "declined", "expired", "failed", "canceling", "canceled"],
  canceling: ["canceled", "answered", "declined", "expired", "failed"],
  answered: [], declined: [], expired: [], failed: [], canceled: [],
});

export function outboundLabel(t: Pick<OutboundTask, "state">): OutboundStatusLabel {
  switch (t.state) {
    case "queued": return "Sent";
    case "waiting-for-peer": case "held": return "Waiting for his Mac";
    case "delivered": return "Delivered";
    case "seen": return "Seen";
    case "allowed": return "Allowed";
    case "working": return "Working";
    case "answered": return "Answer";
    case "declined": return "Declined";
    case "expired": return "Expired";
    case "failed": return "Failed";
    case "canceling": case "canceled": return "Canceled";
  }
}

/** Journal record (A13): full content after secret masking. Kept apart from the service log and the audit. */
export interface JournalEvent {
  ev: string;
  side: "in" | "out" | "peer";
  taskId?: string | null;
  peer?: { login: string | null; displayName: string } | null;
  kind?: RequestKind | null;
  hashes?: { content?: string; attachment?: string } | null;
  content?: { quote?: string; attachment?: string; answer?: string; reason?: string; live?: string } | null;
  /** Counters without content (sender-side live view records). */
  counts?: Record<string, number> | null;
  /** Who made a trust change or was refused: the app process or another local human caller. */
  caller?: "app" | "human" | "agent" | "unknown" | null;
  /** Local refusals: the route and the guard verdict (never the body). */
  route?: string | null;
  verdict?: string | null;
  /** An agent's work on a request: who, the sandbox, the project folder name (never a path), the outcome class and
   *  its code. Never output, commands or events of the agent. */
  exec?: { executor: "claude-session" | "codex-task"; mode?: CodexMode | null; project?: string | null; outcome?: string | null; code?: string | null } | null;
}
