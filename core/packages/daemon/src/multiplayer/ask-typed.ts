/** Etap 4, `/ask` typed by a person in Claude Code: the service tells a question the person typed from one an agent
 *  wants to send, and only the first goes out without a click in the app.
 *
 *  Three events of one turn, each from the Claude Code process of that session itself (never from a tool):
 *    T1 `UserPromptSubmit` on `/hook/observe` with a prompt that starts with `/ask`: the text is kept here for
 *       TYPED_HOLD_MS with `vouched` (the request came from the session's own Claude process, outside a tool call,
 *       in a turn that is not foreign, with no InputService send to this session under way). `noteSubmit`.
 *    T2 `PreSkillShellCommand` on `/ask/typed` (the hook `modularos /ask` installs): the skill `ask` from the user's
 *       settings, invoked by the person (`invoked_by: "user"`), about to run exactly the fixed command. With the same
 *       vouching and a matching kept text this records one consent, valid TYPED_GRANT_MS. `grant`.
 *    T3 `modularos ask --typed` (run by Claude Code while the skill loads, not by the model): the route takes the
 *       kept text of the caller's session (session from the verdict) and the consent, if any. `take`.
 *
 *  A consent is bound to the session, the prompt id (when both events carry one) and the kept text, and is spent by
 *  the first `take`. Without it the same text becomes a request that waits for "Send" in the app. Nothing here sends;
 *  the text never comes from the model and the person's name is not in any argument. */
export const ASK_SKILL_NAME = "ask";
/** The fixed command of the skill (the same bytes in `SKILL.md`, see `ask-link/texts.ts`). */
export const ASK_TYPED_COMMAND = "~/.local/bin/modularos ask --typed";
/** A prompt that is `/ask` typed by a person. */
export const ASK_PROMPT_RE = /^\/ask(?:[ \t\r\n]|$)/;
/** How long the text of a typed `/ask` waits for its skill command. */
export const TYPED_HOLD_MS = 20_000;
/** How long a consent waits for `modularos ask --typed`. */
export const TYPED_GRANT_MS = 15_000;
const MAX_SESSIONS = 256;
const TEXT_MAX = 8000;

interface Kept { promptId: string | null; text: string; at: number; vouched: boolean; grantAt: number | null }

/** What the skill hook said (only the fields that count). */
export interface SkillHook {
  sid: string;
  promptId: string | null;
  toolName: unknown;
  command: unknown;
  invokedBy: unknown;
  commandName: unknown;
  commandSource: unknown;
}

export type GrantRefusal = "no-text" | "not-vouched" | "not-user" | "not-our-skill" | "other-command" | "other-prompt" | "late";

export interface TakenAsk { text: string; consent: boolean }

export class TypedAsks {
  private readonly kept = new Map<string, Kept>();

  /** `home`: the service's home folder (a hook may give the command with `~` expanded). */
  constructor(private readonly now: () => number = Date.now, private readonly home: string | null = null) {}

  /** The arguments of a typed `/ask` (the text after the command name), or null when the prompt is not one. */
  static args(prompt: unknown): string | null {
    if (typeof prompt !== "string" || !ASK_PROMPT_RE.test(prompt)) return null;
    return prompt.slice(4).trim().slice(0, TEXT_MAX);
  }

  /** T1: UserPromptSubmit of a session. Any other prompt of the session drops what was kept (a newer turn). */
  noteSubmit(sid: string, promptId: unknown, prompt: unknown, vouched: boolean): void {
    if (typeof sid !== "string" || !sid) return;
    const k = sid.toLowerCase();
    const args = TypedAsks.args(prompt);
    this.kept.delete(k);
    if (args === null) return;
    this.kept.set(k, { promptId: typeof promptId === "string" && promptId ? promptId : null, text: args, at: this.now(), vouched, grantAt: null });
    while (this.kept.size > MAX_SESSIONS) this.kept.delete(this.kept.keys().next().value!);
  }

  /** T2: the skill hook. `vouched` = the request came from the session's own Claude process, outside a tool, in a
   *  turn that is not foreign, with no outside send to the session under way. Returns null on consent. */
  grant(h: SkillHook, vouched: boolean): GrantRefusal | null {
    const k = typeof h.sid === "string" ? h.sid.toLowerCase() : "";
    const e = k ? this.kept.get(k) : undefined;
    if (h.commandName !== ASK_SKILL_NAME || h.commandSource !== "userSettings") return "not-our-skill";
    if (h.toolName !== "Bash" || !this.isOurCommand(h.command)) return "other-command";
    if (h.invokedBy !== "user") { if (e) e.grantAt = null; return "not-user"; }
    if (!e) return "no-text";
    if (this.now() - e.at > TYPED_HOLD_MS) { this.kept.delete(k); return "late"; }
    if (e.promptId && h.promptId && e.promptId !== h.promptId) { e.grantAt = null; return "other-prompt"; }
    if (!vouched || !e.vouched) { e.grantAt = null; return "not-vouched"; }
    e.grantAt = this.now();
    return null;
  }

  /** T3: the kept text of the session and whether a fresh consent stands for it; both are spent. null = nothing kept
   *  (no typed `/ask`, too late, or already taken). */
  take(sid: string | null): TakenAsk | null {
    if (!sid) return null;
    const k = sid.toLowerCase();
    const e = this.kept.get(k);
    this.kept.delete(k);
    if (!e) return null;
    const now = this.now();
    if (now - e.at > TYPED_HOLD_MS) return null;
    return { text: e.text, consent: e.vouched && e.grantAt !== null && now - e.grantAt <= TYPED_GRANT_MS };
  }

  /** The command in the hook is the skill's fixed command (with `~`, or with the home folder written out). */
  isOurCommand(c: unknown): boolean {
    if (typeof c !== "string") return false;
    const t = c.trim();
    if (t === ASK_TYPED_COMMAND) return true;
    return !!this.home && t === `${this.home.replace(/\/+$/, "")}/.local/bin/modularos ask --typed`;
  }

  get size(): number { return this.kept.size; }
}
