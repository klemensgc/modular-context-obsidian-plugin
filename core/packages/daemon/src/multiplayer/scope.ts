/** Multiplayer: the scope lines of an approval card, computed by code from the request (never by a model). */
import { PLAN_NOTE, PLAN_NOTE_CODEX } from "./constants";
import type { InboundTask } from "./types";

export function computeScope(t: Pick<InboundTask, "kind" | "attachment" | "depth">, opts: { reviewAnswers: boolean; fromName: string; liveView?: string | null }): string[] {
  const out: string[] = [];
  if (t.kind === "ask-person") {
    // The agent of this Mac may write a draft here (locally, without tools); nothing leaves before the person sends.
    out.push("You reply yourself, or your agent drafts a reply for you.", "The reply leaves only when you send it.");
  } else {
    out.push("One prompt goes to the Claude Code session you choose.");
    out.push("The agent works with its usual permissions and asks you as usual.");
    out.push(opts.reviewAnswers ? `You review its reply before it goes back to ${opts.fromName}.` : `Its reply in that turn goes back to ${opts.fromName} automatically.`);
    if (opts.liveView) out.push(opts.liveView);
    out.push(`${PLAN_NOTE}.`);
  }
  if (t.attachment) out.push(`Attachment: ${t.attachment.filename}, ${t.attachment.bytes} bytes, given to the agent as data.`);
  if (t.depth > 0) out.push(`Part of a chain of requests (step ${t.depth}).`);
  return out;
}

/** The executor the person is about to approve, as the card names it: session names and project names (a folder name, or
 *  the end of the shown path when two projects share one; never the home folder). */
export type ScopeExecutor = { kind: "claude-session"; session: string; project: string | null; permissions: "asks" | "unknown" }
  | { kind: "codex-task"; project: string; mode: "read-only" | "workspace-write"; minutes: number };

/** Scope lines of an agent request once the person picked who answers: who and where, what the agent may do, that the
 *  reply goes back without the person reading it, that what the agent reads can be in that reply, which plan pays. A
 *  session whose permission mode is not known is never promised to ask: its line says it may not. */
export const PERMISSIONS_UNKNOWN_LINE = "This session's permission mode isn't known: it may run commands without asking.";

export function executorScope(e: ScopeExecutor, fromName: string): string[] {
  if (e.kind === "codex-task") {
    return [
      `A new Codex task in ${e.project} answers this.`,
      e.mode === "workspace-write"
        ? `Codex can change files in ${e.project} and read every file your account can read. No network.`
        : `Codex can read every file your account can read, not only ${e.project}. It can't change files or use the network.`,
      `Its reply goes back to ${fromName} automatically. You don't read it first.`,
      "What it reads can be in its reply. Masking hides known secret shapes only.",
      `${PLAN_NOTE_CODEX} · stops after ${e.minutes} min.`,
    ];
  }
  return [
    e.project ? `One prompt goes to ${e.session} in ${e.project}.` : `One prompt goes to ${e.session}.`,
    e.permissions === "asks" ? "The agent works with that session's permissions and asks you as usual." : PERMISSIONS_UNKNOWN_LINE,
    `Its reply in that turn goes back to ${fromName} automatically. You don't read it first.`,
    "What it reads can be in its reply. Masking hides known secret shapes only.",
    `${PLAN_NOTE}.`,
  ];
}

/** Scope lines of an agent request before the person picked who answers (the beta card). */
export function agentRequestScope(fromName: string): string[] {
  return [
    "A Claude Code session or a new Codex task you choose answers this.",
    `Its reply goes back to ${fromName} automatically. You don't read it first.`,
    "What it reads can be in its reply. Masking hides known secret shapes only.",
  ];
}

/** Etap 2: scope lines of the agent that answers (Superagent): the projects it reads (folder names), that it only
 *  reads, where its answer goes, and the plan and time limit. The same lines go into the hash of the approval. */
export function superagentScope(e: { projects: string[]; hold: boolean; minutes: number }, fromName: string): string[] {
  return [
    `Reads: ${e.projects.join(", ")}.`,
    "Only reads: no commands, no changes, no files with keys. Includes what you wrote to agents there.",
    e.hold ? `You read the answer before it goes to ${fromName}.` : `The answer goes back to ${fromName} automatically. You don't read it first.`,
    "What it reads can be in its answer. Masking hides known secret shapes only.",
    `${PLAN_NOTE} · stops after ${e.minutes} min.`,
  ];
}
