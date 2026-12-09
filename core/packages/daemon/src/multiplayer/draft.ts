/** Multiplayer, recipient side: a draft of an answer written by the owner's agent, locally (`inbox/{id}/draft*`).
 *
 *  The person clicks "Draft with agent" on a question or an agent request from another person (`ask-person`,
 *  `ask-agent`; a prompt from another Mac of ours has no draft). Only the app process starts, reads, stops and discards
 *  a draft, and a start carries the content hash of the card the person saw (as an approval does): no agent, no
 *  `modularos` command, no MCP tool and no other Mac can start one.
 *
 *  What it reads: what the service already has about the agents of this Mac (titles, project folder names, states,
 *  the sentence about what each does now), the bottom of each terminal screen as the agent card reads it, and the last
 *  prompts of each agent only while the person allows reading past prompts (`agents.past-prompts`); without that
 *  consent nothing of the prompts is read and the draft says `limited`. Each source has a time limit; every piece is
 *  masked (the same masking as answers) and cut to a size per agent and in total. A session that works for someone
 *  else (on another person's request, or controlled by another Mac of ours) is left out entirely: its title, project,
 *  prompts and screen never reach the executor and it is not counted in `agentsRead`.
 *
 *  Who writes: the executor of Glauka's conversation (`claude -p` without tools, hooks, MCP or slash commands, model
 *  and effort of the conversation from settings), started in an empty temporary folder with its own process group.
 *  The question and the agents' data reach it only on stdin, between markers with a random tag, as data. A time limit,
 *  the person's stop and an output over the limit end the whole process group by its pid.
 *
 *  What leaves: nothing. A draft changes nothing in the request (the other side keeps reading it as it was) and lives
 *  only in this process: it is gone once the answer is sent, the request is declined, expires or ends, and after a
 *  restart. Sending stays the answer route (`inbox/{id}/answer`, the person's text); for an agent request that route
 *  accepts a text only while a draft of it is ready. The journal gets one line per finished draft: its state or
 *  failure class and counters, never the question, the draft or names of agents. */
import { spawn, type ChildProcess } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { ExecFileException } from "node:child_process";
import { commanderArgs } from "../core/commander";
import { childEnv, DEFAULT_MODEL_SETTINGS, runWithModel, type ClaudeRun } from "../core/glauka-model";
import { ANSWER_MAX, DRAFT_AGENT_CHARS, DRAFT_AGENTS_MAX, DRAFT_PROMPTS_MAX, DRAFT_QUESTION_MAX, DRAFT_RUNNING_MAX, DRAFT_SOURCE_MS,
  DRAFT_STDOUT_MAX, DRAFT_TIMEOUT_MS, DRAFT_TOTAL_CHARS } from "./constants";
import type { MultiplayerCore } from "./core";
import type { DraftAgentRow, DraftSource, FlowHost } from "./host";
import { maskForPeer } from "./mask";
import { OutboundError } from "./outbound";
import { DRAFT_SCHEMA, DRAFT_SYSTEM_PROMPT, draftInput, newMarker, type DraftAgentData } from "./prompt-templates";
import { SchemaError } from "./schema";
import type { InboundTask } from "./types";

export type DraftState = "drafting" | "ready" | "failed" | "stopped";
/** Why a draft failed (closed list). */
export type DraftFail = "no-agents" | "runner-missing" | "timeout" | "too-long" | "other";
export const DRAFT_FAILS: readonly DraftFail[] = ["no-agents", "runner-missing", "timeout", "too-long", "other"];

/** What the app reads about a draft. */
export interface DraftView {
  taskId: string;
  state: DraftState;
  /** The draft after masking, cut to the answer limit; null until ready. */
  text: string | null;
  /** The executor wrote more than the answer limit: the text was cut. */
  truncated: boolean;
  /** Values masked in the draft. */
  masked: number;
  /** Written without past prompts: the person has not allowed reading them. */
  limited: boolean;
  /** Agents whose data the executor got. */
  agentsRead: number;
  error: DraftFail | null;
  startedAt: number;
  endedAt: number | null;
}

interface Draft extends DraftView {
  /** Ends the running process group (null when none runs). */
  kill: (() => void) | null;
  /** Pid of the last executor process (null before one started). */
  pid: number | null;
  stopRequested: boolean;
  timedOut: boolean;
  tooLong: boolean;
  done: Promise<void>;
}

const HASH_RE = /^[A-Za-z0-9_-]{43}$/;
const OPEN = new Set<InboundTask["state"]>(["received", "answering"]);

export interface DraftsDeps {
  core: MultiplayerCore;
  host: FlowHost;
  /** The hash the person approves on the card (`Consent.consentHash`). */
  consentHash: (t: InboundTask) => string;
  /** The session works for someone else: on another person's request (`originOf`) or controlled by another Mac of ours
   *  (`controlOf`). Such a session is never read for a draft: not its row, prompts or screen. */
  foreign: (sid: string) => boolean;
  now: () => number;
  /** Whole draft time limit (tests shorten it). */
  timeoutMs?: number;
  /** Time limit of one source of one agent (tests shorten it). */
  sourceMs?: number;
}

/** Text cut to `n` characters (the end kept when `tail`). */
function clip(s: string, n: number, tail = false): string {
  if (n <= 0) return "";
  if (s.length <= n) return s;
  return tail ? `…${s.slice(s.length - n + 1)}` : `${s.slice(0, n - 1)}…`;
}

/** A source answer within `ms`, or the fallback (a failing or slow source never holds a draft). */
function within<T>(p: () => Promise<T> | T, ms: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve) => {
    const t = setTimeout(() => resolve(fallback), ms);
    t.unref?.();
    Promise.resolve().then(p).then((v) => { clearTimeout(t); resolve(v); }, () => { clearTimeout(t); resolve(fallback); });
  });
}

const masked = (s: string): string => maskForPeer(String(s ?? "")).text;
const oneLine = (s: string): string => s.replace(/\s+/g, " ").trim();

export class Drafts {
  private readonly map = new Map<string, Draft>();
  private readonly timeoutMs: number;
  private readonly sourceMs: number;

  constructor(private readonly d: DraftsDeps) {
    this.timeoutMs = d.timeoutMs ?? DRAFT_TIMEOUT_MS;
    this.sourceMs = d.sourceMs ?? DRAFT_SOURCE_MS;
  }

  /** The request, if a draft may exist for it: a question or an agent request of a pair still here, still open. */
  private open(id: string): InboundTask | null {
    const t = this.d.core.store.getInbound(id);
    if (!t) return null;
    const cur = this.d.core.handler.expireIfDue(t);
    if (cur.kind !== "ask-person" && cur.kind !== "ask-agent") return null;
    if (!OPEN.has(cur.state) || !this.d.core.trust.byId(cur.peerId)) return null;
    return cur;
  }

  private view(x: Draft): DraftView {
    return { taskId: x.taskId, state: x.state, text: x.text, truncated: x.truncated, masked: x.masked, limited: x.limited, agentsRead: x.agentsRead,
      error: x.error, startedAt: x.startedAt, endedAt: x.endedAt };
  }

  /** The draft of a request still open; a draft of a request that ended is dropped here (404 `no-draft`). */
  read(id: string): DraftView {
    const x = this.map.get(id);
    if (!x) throw new OutboundError(404, "no-draft");
    if (!this.open(id)) { this.drop(id); throw new OutboundError(404, "no-draft"); }
    return this.view(x);
  }

  /** A ready draft exists for this request (the answer route then takes the person's text for an agent request). */
  ready(id: string): boolean {
    return this.map.get(id)?.state === "ready" && this.open(id) !== null;
  }

  /** Pid of the last executor process of a draft (diagnosis and tests); null when none started. */
  pidOf(id: string): number | null { return this.map.get(id)?.pid ?? null; }

  /** Starts (or starts again) a draft. Checks run first; nothing is read before they pass. */
  start(id: string, body: Record<string, unknown>): DraftView {
    if (Object.keys(body).some((k) => k !== "contentHash")) throw new SchemaError("body");
    if (typeof body.contentHash !== "string" || !HASH_RE.test(body.contentHash)) throw new SchemaError("contentHash");
    const c = this.d.core;
    if (!c.enabled || c.store.config().acceptRequests !== true) throw new OutboundError(409, "not-accepting");
    const raw = c.store.getInbound(id);
    if (!raw) throw new OutboundError(404, "unknown-task");
    const t = c.handler.expireIfDue(raw);
    if (!c.trust.byId(t.peerId)) throw new OutboundError(409, "not-paired");
    if (t.kind !== "ask-person" && t.kind !== "ask-agent") throw new OutboundError(409, "no-draft-for-kind");
    if (t.state === "expired") throw new OutboundError(409, "expired");
    if (!OPEN.has(t.state)) throw new OutboundError(409, "state-changed");
    if (body.contentHash !== this.d.consentHash(t)) throw new OutboundError(409, "content-changed");
    const prev = this.map.get(id);
    if (prev?.state === "drafting") throw new OutboundError(409, "drafting");
    if ([...this.map.values()].filter((x) => x.state === "drafting").length >= DRAFT_RUNNING_MAX) throw new OutboundError(409, "busy");
    let finished!: () => void;
    const x: Draft = { taskId: id, state: "drafting", text: null, truncated: false, masked: 0, limited: true, agentsRead: 0, error: null,
      startedAt: this.d.now(), endedAt: null, kill: null, pid: null, stopRequested: false, timedOut: false, tooLong: false,
      done: new Promise<void>((r) => { finished = r; }) };
    this.map.set(id, x);
    void this.run(x, t).catch(() => this.finish(x, { state: "failed", error: "other" })).finally(() => finished());
    return this.view(x);
  }

  /** The person's stop: the process group ends, the draft reads `stopped`. A draft that already ended stays as it is. */
  async stop(id: string): Promise<DraftView> {
    const x = this.map.get(id);
    if (!x) throw new OutboundError(404, "no-draft");
    if (x.state === "drafting") {
      x.stopRequested = true;
      x.kill?.();
      await x.done;
    }
    return this.view(x);
  }

  /** The person discards the draft (a running one is stopped first). */
  async discard(id: string): Promise<void> {
    const x = this.map.get(id);
    if (!x) throw new OutboundError(404, "no-draft");
    this.map.delete(id);
    if (x.state === "drafting") { x.stopRequested = true; x.kill?.(); await x.done; }
  }

  /** The request was answered, declined or ended: its draft is gone (a running one is stopped). */
  drop(id: string): void {
    const x = this.map.get(id);
    if (!x) return;
    this.map.delete(id);
    if (x.state === "drafting") { x.stopRequested = true; x.kill?.(); }
  }

  /** Service stop: every running draft ends. */
  stopAll(): void { for (const id of [...this.map.keys()]) this.drop(id); }

  private finish(x: Draft, patch: Partial<Draft>): void {
    if (x.state !== "drafting") return;
    if (x.stopRequested && patch.state !== "stopped") patch = { state: "stopped", text: null, error: null };
    Object.assign(x, patch, { endedAt: this.d.now(), kill: null });
    // One line without content: the outcome class and counters (never the question, the draft or agents' names).
    void this.d.core.journal.append({ ev: "in.draft", side: "in", taskId: x.taskId, kind: this.d.core.store.getInbound(x.taskId)?.kind ?? null,
      verdict: (x as DraftView).state === "failed" ? x.error : x.state,
      counts: { agents: x.agentsRead, limited: x.limited ? 1 : 0, masked: x.masked, chars: x.text?.length ?? 0, truncated: x.truncated ? 1 : 0 } });
    // A request that ended meanwhile takes its draft with it.
    if (this.map.get(x.taskId) === x && !this.open(x.taskId)) this.map.delete(x.taskId);
  }

  private async run(x: Draft, t: InboundTask): Promise<void> {
    const src = this.d.host.draft?.() ?? null;
    if (!src) return this.finish(x, { state: "failed", error: "runner-missing" });
    const rows = this.rows(src);
    if (!rows.length) return this.finish(x, { state: "failed", error: "no-agents" });
    const bin = await within(() => src.claudeBin(), this.sourceMs, null);
    if (!bin) return this.finish(x, { state: "failed", error: "runner-missing" });
    const allowed = (await within(() => src.pastPromptsAllowed(), this.sourceMs, false)) === true;
    x.limited = !allowed;
    const agents = await this.collect(src, rows, allowed);
    x.agentsRead = agents.length;
    if (x.stopRequested) return this.finish(x, { state: "stopped" });
    const input = draftInput({ marker: newMarker(), question: clip(masked(t.quote), DRAFT_QUESTION_MAX), agents, limited: x.limited });
    const deadline = Date.now() + this.timeoutMs;
    let choice: { model?: unknown; effort?: unknown } = DEFAULT_MODEL_SETTINGS.conversation;
    try { choice = src.model?.() ?? choice; } catch { /* default */ }
    const r = await runWithModel(choice, (flags) => commanderArgs(DRAFT_SCHEMA, DRAFT_SYSTEM_PROMPT, flags), (args) => this.exec(x, bin, args, input, deadline));
    if (x.stopRequested) return this.finish(x, { state: "stopped" });
    if (x.timedOut) return this.finish(x, { state: "failed", error: "timeout" });
    if (x.tooLong) return this.finish(x, { state: "failed", error: "too-long" });
    const out = r.result && typeof r.result === "object" ? (r.result as Record<string, unknown>).structured_output : null;
    const text = out && typeof out === "object" && typeof (out as Record<string, unknown>).text === "string" ? (out as { text: string }).text.trim() : "";
    if (r.error || r.result?.is_error === true || !text) return this.finish(x, { state: "failed", error: "other" });
    const m = maskForPeer(text);
    const cut = m.text.length > ANSWER_MAX;
    this.finish(x, { state: "ready", text: cut ? m.text.slice(0, ANSWER_MAX) : m.text, truncated: cut, masked: m.hits });
  }

  /** The agents of this Mac in the board's order (the session list of the flow host when the source has none), without
   *  the sessions that work for someone else. */
  private rows(src: DraftSource): DraftAgentRow[] {
    let rows: DraftAgentRow[] | null = null;
    try { rows = src.agents?.() ?? null; } catch { rows = null; }
    if (!rows) {
      rows = this.d.host.sessions().map((s) => ({ sid: s.sid, name: s.name, project: s.cwd ? s.cwd.split("/").filter(Boolean).pop() ?? null : null,
        state: s.pending ? "waiting for a decision" : s.idle ? "idle" : "working", now: null }));
    }
    // A session that works for someone else stays out of the draft entirely (the draft may be for another person).
    return rows.filter((r) => { try { return !this.d.foreign(r.sid); } catch { return false; } }).slice(0, DRAFT_AGENTS_MAX);
  }

  /** Each agent's data, masked and cut: header first, then prompts (with consent only), then the end of the screen. */
  private async collect(src: DraftSource, rows: DraftAgentRow[], allowed: boolean): Promise<DraftAgentData[]> {
    const out: DraftAgentData[] = [];
    let total = 0;
    for (const row of rows) {
      const [prompts, screen] = await Promise.all([
        allowed && src.recentPrompts ? within(() => src.recentPrompts!(row.sid), this.sourceMs, [] as string[]) : Promise.resolve([] as string[]),
        src.screenTail ? within(() => src.screenTail!(row.sid), this.sourceMs, "") : Promise.resolve(""),
      ]);
      const a: DraftAgentData = { name: clip(oneLine(masked(row.name)), 120), project: row.project ? clip(oneLine(masked(row.project)), 80) : null,
        state: clip(oneLine(masked(row.state)), 60), now: row.now ? clip(oneLine(masked(row.now)), 300) : null, prompts: [], screen: "" };
      let left = DRAFT_AGENT_CHARS - (a.name.length + (a.project?.length ?? 0) + a.state.length + (a.now?.length ?? 0) + 60);
      const recent = Array.isArray(prompts) ? prompts.filter((p) => typeof p === "string").slice(-DRAFT_PROMPTS_MAX) : [];
      for (const p of recent) {
        const line = clip(oneLine(masked(p)), Math.min(400, left));
        if (!line) break;
        a.prompts.push(line);
        left -= line.length + 4;
      }
      a.screen = left > 40 && typeof screen === "string" && screen.trim() ? clip(masked(screen).trimEnd(), left, true) : "";
      const size = a.name.length + (a.project?.length ?? 0) + a.state.length + (a.now?.length ?? 0) + a.prompts.reduce((s, p) => s + p.length + 4, 0) + a.screen.length + 60;
      if (total + size > DRAFT_TOTAL_CHARS) break;
      total += size;
      out.push(a);
    }
    return out;
  }

  /** One executor process: its own process group in an empty temporary folder, stdin = the input, stdout read up to a
   *  limit. The deadline, an output over the limit and the person's stop end the whole group by its pid. */
  private exec(x: Draft, bin: string, args: string[], input: string, deadline: number): Promise<ClaudeRun> {
    return new Promise<ClaudeRun>((resolve) => {
      const killedErr = (): ExecFileException => Object.assign(new Error("killed"), { killed: true, signal: "SIGKILL" as NodeJS.Signals });
      if (x.stopRequested || x.timedOut) return resolve({ error: killedErr(), stdout: "", stderr: "" });
      let dir: string | null = null;
      const cleanup = () => { if (dir) { try { rmSync(dir, { recursive: true, force: true }); } catch { /* temporary */ } dir = null; } };
      let child: ChildProcess;
      try {
        dir = mkdtempSync(join(tmpdir(), "mc-dock-draft-"));
        child = spawn(bin, args, { cwd: dir, env: childEnv(), stdio: ["pipe", "pipe", "pipe"], detached: true });
      } catch (e) {
        cleanup();
        return resolve({ error: Object.assign(new Error("spawn"), { code: (e as NodeJS.ErrnoException).code }) as ExecFileException, stdout: "", stderr: "" });
      }
      const pid = child.pid ?? null;
      x.pid = pid;
      let ended = false;
      const kill = () => {
        if (ended) return;
        try { if (pid) process.kill(-pid, "SIGKILL"); else child.kill("SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch { /* gone */ } }
      };
      x.kill = kill;
      const out: Buffer[] = [];
      let size = 0;
      let err = "";
      const timer = setTimeout(() => { x.timedOut = true; kill(); }, Math.max(0, deadline - Date.now()));
      timer.unref?.();
      child.stdout?.on("data", (b: Buffer) => {
        size += b.length;
        if (size > DRAFT_STDOUT_MAX) { if (!x.tooLong) { x.tooLong = true; kill(); } return; }
        out.push(b);
      });
      child.stderr?.on("data", (b: Buffer) => { if (err.length < 16_384) err += b.toString("utf8"); });
      child.stdin?.on("error", () => undefined);
      let settled = false;
      const done = (code: number | null, signal: NodeJS.Signals | null, spawnErr?: Error) => {
        if (settled) return;
        settled = true;
        ended = true;
        clearTimeout(timer);
        // Whatever the group left behind ends with it (a child of the executor that kept running).
        try { if (pid) process.kill(-pid, "SIGKILL"); } catch { /* none left */ }
        x.kill = null;
        cleanup();
        const stopped = x.stopRequested || x.timedOut || x.tooLong;
        const error = spawnErr ? Object.assign(spawnErr, {}) as ExecFileException
          : stopped || signal ? killedErr() : code !== 0 ? Object.assign(new Error(`exit ${code}`), { code: code ?? undefined }) as ExecFileException : null;
        resolve({ error, stdout: Buffer.concat(out).toString("utf8"), stderr: err });
      };
      child.on("error", (e) => done(null, null, e));
      child.on("close", (code, signal) => done(code, signal));
      child.stdin?.end(input);
    });
  }
}
