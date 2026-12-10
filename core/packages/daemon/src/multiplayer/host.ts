/** Multiplayer: what the flow needs from the rest of the service. The daemon adapts DockCore and InputService to this
 *  interface; tests and the two-instance trial use stand-ins (no real terminal, no real transcript). */

export interface FlowSession {
  sid: string;
  name: string;
  /** Project directory of the session (attachments are read only from inside it). */
  cwd: string | null;
  agent: "claude" | "codex";
  /** At a prompt and ready to take one (best effort; InputService decides). */
  idle: boolean;
  /** Terminal.app takes one short line only. */
  terminalApp: boolean;
  /** A permission question or decision waits in this session (stage 1c: shown to the controlling Mac, never its text). */
  pending?: boolean;
  /** Permission mode known from the session's hooks; absent or null = not known. */
  permissionMode?: string | null;
}

/** A project this Mac knows (the board's project list and the folders of open sessions): real path and folder name. */
export interface FlowProject { cwd: string; name: string }

export interface FlowSendResult {
  outcome: "sent" | "refused" | "typed-not-submitted";
  reason?: string;
  requestId: string;
  uncertain?: boolean;
}

export interface TurnRead {
  /** The prompt with the task marker exists in the transcript. */
  found: boolean;
  /** Assistant text of the first turn after that prompt (before masking and cutting). */
  text: string;
}

export interface FlowHost {
  sessions(): FlowSession[];
  /** Since when the board serves (on the flow's clock); null = not yet. Right after a restart the session list is empty
   *  until the board serves and its terminals show their sessions again. Absent = the list is always complete. */
  readySince?(): number | null;
  /** One send through InputService with a one-time grant (callers `peer` / `peer-answer` / `own`). */
  send(r: { sid: string; text: string; caller: "peer" | "peer-answer" | "own"; grant: string }): Promise<FlowSendResult>;
  /** true = UserPromptSubmit of this send arrived; false = it did not; null = cannot be confirmed. */
  confirmed(requestId: string, sid: string): Promise<boolean | null>;
  readTurn(sid: string, marker: string): Promise<TurnRead>;
  /** Stop / StopFailure of a session. Returns an unsubscribe function. */
  onTurnEnd(cb: (sid: string, failed: boolean) => void): () => void;
  sleep?(ms: number): Promise<void>;
  /** Live view: forward read of the session transcript from the marked prompt (`cursor` null = find it first and
   *  return records from it). Absent = no live view on this host. */
  readLive?(sid: string, marker: string, cursor: number | null): Promise<{ found: boolean; records: unknown[]; cursor: number }>;
  /** Esc to the session's terminal (stop the turn); false = could not. Absent = not supported. */
  interrupt?(sid: string): Promise<boolean>;
  /** Path of the `codex` binary a new Codex task runs (never searched in PATH by the flow); null = not installed. */
  codexBin?(): Promise<string | null>;
  /** Projects a new Codex task may run in (the person picks one on the card). Absent = none. */
  projects?(): FlowProject[];
  /** The session whose live process is in this process chain (a caller and its ancestors); null when none or more
   *  than one is. Absent = a caller's session is known only from its identity. */
  sessionOfChain?(chain: number[]): string | null;
  /** What a draft of an answer may read about the agents of this Mac and how it is written (see `draft.ts`). Absent or
   *  null = no executor on this host: a draft fails `runner-missing`, nothing else is read. */
  draft?(): DraftSource | null;
  /** Etap 2 ("Start an agent"): a new Claude Code session in the project at this real path, without a first prompt;
   *  its session id, or null when the board could not start one (no such project, no terminal). Absent = never. */
  spawn?(cwd: string): Promise<string | null>;
}

/** One agent of this Mac as the board knows it: no text of the agent, only what the board shows on its row. */
export interface DraftAgentRow {
  sid: string;
  /** Title of the session as the board shows it. */
  name: string;
  /** Project folder name (never a path). */
  project: string | null;
  /** State in words as the board shows it ("working", "idle", "waiting for a decision"). */
  state: string;
  /** One sentence about what the agent does now, from the agent card (empty = none). */
  now?: string | null;
}

/** The sources of a draft: the same data the service already has for the board and for Glauka. */
export interface DraftSource {
  /** Agents of this Mac (absent = the session list of the flow host). */
  agents?(): DraftAgentRow[];
  /** The person allowed reading past prompts (`agents.past-prompts`) in the modularOS window (a slow or failing answer
   *  counts as no). */
  pastPromptsAllowed(): boolean | Promise<boolean>;
  /** The last prompts of one session, newest last; called only while `pastPromptsAllowed()` is true. */
  recentPrompts?(sid: string): Promise<string[]>;
  /** Bottom of the session's terminal screen, read the way the agent card reads it. */
  screenTail?(sid: string): Promise<string>;
  /** The Claude Code binary of the conversation (the same one Glauka runs); null = none. */
  claudeBin(): string | null | Promise<string | null>;
  /** Model and effort of the conversation from settings (absent = the default of the conversation). */
  model?(): { model?: unknown; effort?: unknown } | null;
}

/** Whether a session missing from the list is really gone: the board serves, and terminals that come back after a
 *  restart had `graceMs` since the board started serving to show up again. A host without `readySince` is complete at
 *  once. */
export function boardSettled(host: FlowHost, now: () => number, graceMs: number): () => boolean {
  return () => {
    if (!host.readySince) return true;
    const since = host.readySince();
    return since !== null && now() - since >= graceMs;
  };
}

/** Retryable InputService refusals while the chosen session is busy. */
export const BUSY_REASONS: ReadonlySet<string> = new Set([
  "busy", "not-idle", "pending", "unstable", "stale-cli", "not-ready", "draft", "rate-limited", "rev-mismatch",
]);
