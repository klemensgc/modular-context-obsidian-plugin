/** Test stand-in for the flow host: sessions, InputService (checks and spends the grant like the real one) and a
 *  transcript per session (records in Claude Code's JSONL shape). Never touches a terminal or a real transcript. */
import type { PeerGrantVerifier } from "../../input-service";
import { turnAfterMarker } from "../answer-reader";
import type { DraftSource, FlowHost, FlowProject, FlowSendResult, FlowSession, TurnRead } from "../host";

export interface FakeSend { sid: string; text: string; caller: "peer" | "peer-answer" | "own"; result: FlowSendResult }

export class FakeFlowHost implements FlowHost {
  sessionList: FlowSession[] = [];
  /** Set by a test of a restart: since when the board serves (null = not yet). Unset = the list is always complete. */
  readySince?: () => number | null;
  sends: FakeSend[] = [];
  /** Reasons returned (in order) before sends are accepted. */
  refuse: string[] = [];
  confirm: boolean | null = true;
  /** A terminal that takes the text late (a busy Mac, a sleeping display): null = the prompt is in the transcript at
   *  once; a number = it lands there that many ms after the send; "never" = it never does (the text may sit in the
   *  editor). The hook's answer is `confirm`. */
  typing: number | "never" | null = null;
  /** Called when a late prompt lands (the trial node saves its transcripts then). */
  onTyped: (() => void) | null = null;
  transcripts = new Map<string, unknown[]>();
  grants: PeerGrantVerifier | null = null;
  /** The `codex` binary for a new Codex task: a stand-in written by the test (never a real Codex); null = none. */
  codexPath: string | null = null;
  projectList: FlowProject[] = [];
  /** Etap 2: Claude Code for the agent that answers (a stand-in written by the test); unset = none on this host. */
  draft?: () => DraftSource | null;
  /** Etap 2 ("Start an agent"): what a new session start gives (a test sets it; unset = the host cannot start one). */
  spawn?: (cwd: string) => Promise<string | null>;
  private listeners = new Set<(sid: string, failed: boolean) => void>();
  private seq = 0;

  addSession(s: Partial<FlowSession> & { sid: string }): FlowSession {
    // A session that reported its permission mode (it asks); `permissionMode: null` is one that has not reported it yet.
    const row: FlowSession = { name: s.sid.slice(0, 8), cwd: null, agent: "claude", idle: true, terminalApp: false, permissionMode: "default", ...s };
    this.sessionList = [...this.sessionList.filter((x) => x.sid !== s.sid), row];
    return row;
  }
  removeSession(sid: string): void { this.sessionList = this.sessionList.filter((x) => x.sid !== sid); }

  sessions(): FlowSession[] { return this.sessionList.map((s) => ({ ...s })); }
  /** Called with the number of each `codexBin()` call (tests change the disk between the approval and the start, or
   *  hold the start by returning a promise). */
  onCodexBin: ((n: number) => void | Promise<void>) | null = null;
  codexCalls = 0;
  async codexBin(): Promise<string | null> { await this.onCodexBin?.(++this.codexCalls); return this.codexPath; }
  projects(): FlowProject[] { return this.projectList.map((p) => ({ ...p })); }

  async send(r: { sid: string; text: string; caller: "peer" | "peer-answer" | "own"; grant: string }): Promise<FlowSendResult> {
    const requestId = `rq-${++this.seq}`;
    let result: FlowSendResult;
    if (!this.grants || !this.grants.consume(r.grant, r.caller, r.sid, r.text)) result = { outcome: "refused", reason: "disabled", requestId };
    else if (this.refuse.length) result = { outcome: "refused", reason: this.refuse.shift()!, requestId };
    // Like InputService: another person's answer is pasted and never submitted.
    else if (r.caller === "peer-answer") result = { outcome: "typed-not-submitted", reason: "paste-only", requestId };
    else {
      result = { outcome: "sent", requestId };
      const land = () => {
        const list = this.transcripts.get(r.sid) ?? [];
        list.push({ type: "user", message: { role: "user", content: r.text } });
        this.transcripts.set(r.sid, list);
      };
      if (this.typing === null) land();
      else if (this.typing !== "never") { const t = setTimeout(() => { land(); this.onTyped?.(); }, this.typing); t.unref?.(); }
    }
    this.sends.push({ sid: r.sid, text: r.text, caller: r.caller, result });
    return result;
  }

  async confirmed(): Promise<boolean | null> { return this.confirm; }

  async readTurn(sid: string, marker: string): Promise<TurnRead> {
    return turnAfterMarker(this.transcripts.get(sid) ?? [], marker);
  }

  /** Live view: forward read by record index (the first call finds the marked prompt). */
  async readLive(sid: string, marker: string, cursor: number | null): Promise<{ found: boolean; records: unknown[]; cursor: number }> {
    const list = this.transcripts.get(sid) ?? [];
    let from = cursor;
    if (from === null) {
      const tag = `MP-${marker}`;
      const i = list.findIndex((o) => JSON.stringify(o).includes(tag) && (o as { type?: string }).type === "user");
      if (i === -1) return { found: false, records: [], cursor: 0 };
      from = i;
    }
    return { found: true, records: list.slice(from), cursor: list.length };
  }

  interrupts: string[] = [];
  /** What the host says about Esc (false = it could not confirm the turn stopped). */
  interruptResult = true;
  async interrupt(sid: string): Promise<boolean> { this.interrupts.push(sid); return this.interruptResult; }

  /** A tool step of the agent: the call and (optionally) its result, as Claude Code writes them. */
  tool(sid: string, name: string, input: Record<string, unknown>, result?: { text: string; error?: boolean }): void {
    const list = this.transcripts.get(sid) ?? [];
    const id = `toolu_${++this.seq}`;
    list.push({ type: "assistant", message: { id: `msg_t${this.seq}`, content: [{ type: "tool_use", id, name, input }] } });
    if (result) list.push({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: result.text, is_error: result.error === true }] } });
    this.transcripts.set(sid, list);
  }

  /** Raw records (thinking, sub-agents, injected instructions …). */
  push(sid: string, ...records: unknown[]): void {
    const list = this.transcripts.get(sid) ?? [];
    list.push(...records);
    this.transcripts.set(sid, list);
  }

  onTurnEnd(cb: (sid: string, failed: boolean) => void): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  async sleep(_ms?: number): Promise<void> { await new Promise((r) => setImmediate(r)); }

  /** The agent writes assistant text (and optionally sub-agent / tool noise) to its transcript. */
  reply(sid: string, text: string, opts: { noise?: boolean } = {}): void {
    const list = this.transcripts.get(sid) ?? [];
    if (opts.noise) {
      list.push({ type: "assistant", isSidechain: true, message: { content: [{ type: "text", text: "sub-agent chatter" }] } });
      list.push({ type: "assistant", message: { content: [{ type: "thinking", thinking: "hmm" }, { type: "tool_use", id: "toolu_1", name: "Read", input: {} }] } });
    }
    list.push({ type: "assistant", message: { id: `msg_${this.seq}`, content: [{ type: "text", text }] } });
    this.transcripts.set(sid, list);
  }

  /** A human prompt typed in the same session. */
  humanPrompt(sid: string, text: string): void {
    const list = this.transcripts.get(sid) ?? [];
    list.push({ type: "user", message: { role: "user", content: text } });
    this.transcripts.set(sid, list);
  }

  stop(sid: string, failed = false): void { for (const l of this.listeners) l(sid, failed); }
}
