/** Multiplayer, etap 2, recipient side: the agent that answers other people (Superagent).
 *
 *  A question from a connected person never goes to a session someone works in. For each approved question (a card's
 *  Allow, or "Always allow" for that person) a fresh, quiet `claude -p` starts in the background:
 *  - Read only. `--restricted` removes every tool that runs commands or code and WebFetch and keeps the file tools to
 *    the working folder and the `--add-dir` folders; `--tools "Read,Glob,Grep"` leaves no tool that writes; files with
 *    passwords and keys are denied by rules (`SECRET_FILE_PATTERNS`); no MCP server, hook, plugin, skill, CLAUDE.md or
 *    slash command (`--safe-mode`, `--strict-mcp-config`, `disableAllHooks`); nothing is kept as a session
 *    (`--no-session-persistence`); whatever would ask for a permission is denied (`--permission-mode dontAsk`,
 *    `--permission-prompts none`). Checked against `claude --help` of Claude Code 2.1.341 on 2026-12-10.
 *  - It reads only the projects ticked on "What my agent may read for others", each checked again right before the
 *    start (real path, a directory, never a forbidden place), plus a data file of past sessions in those projects
 *    (`superagent-context.ts`). Its working folder is a new empty temporary folder (0700), removed after the run.
 *  - The question reaches it only on stdin, between markers with a random tag, as data; the system prompt and the
 *    arguments are the same bytes whatever the question says.
 *  - Its answer goes through the unsafe-character list, masking and the 16 000-character cut; one that holds a strong
 *    secret (a private key, a token of a known shape) never leaves: the request fails `secret-blocked`.
 *  - Valves (not usage limits): AGENT_RUNNING_PER_PAIR runs per pair and AGENT_RUNNING_MAX per Mac; more wait in a
 *    queue (first approved, first run), nothing is refused. A wall-clock limit (AGENT_RUN_MAX_MS) and an output limit
 *    end the process group. Stop (the person here, the sender's cancel, a lowering of trust) ends it as well.
 *  - The request stays `allowed` while the agent works (`agentStage`): the other side reads "allowed" until the answer.
 *    Verdicts: `answer` → answered (or held for the person here); `needs-work` → a card "Start an agent" here, nothing
 *    runs until a person clicks; `ask-owner` (once) → a question for the person here, then one more run with the reply.
 *  - Restart: a recorded process that `ps` still shows exactly is ended and the request runs once more (it only reads
 *    and nothing left); after AGENT_TRIES_MAX runs it fails `recipient-restarted`.
 *  - The journal gets one line per start and end without content (outcome class, counters). */
import { spawn, type ChildProcess } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { childEnv, runWithModel, type ClaudeRun } from "../core/glauka-model";
import {
  AGENT_PROPOSAL_MAX, AGENT_RUN_MAX_MS, AGENT_RUNNING_MAX, AGENT_RUNNING_PER_PAIR, AGENT_STDOUT_MAX, AGENT_TASK_ENV, AGENT_TRIES_MAX,
  CODEX_STOP_GRACE_MS, CODEX_STOP_VERIFY_MS, DECIDE_MS,
} from "./constants";
import { buildAnswer } from "./answer-reader";
import { projectName, projectReal, storedPath, caseBlind } from "./codex-exec";
import type { MpJournal } from "./journal";
import { maskForPeer } from "./mask";
import type { ContentSeal } from "./own-seal";
import { sameProcess, startTimeOf, stopTree, type PsRun } from "./proc-tree";
import { newMarker, SUPERAGENT_SCHEMA, SUPERAGENT_SYSTEM_PROMPT, superagentInput } from "./prompt-templates";
import { StoreError, type MultiplayerStore } from "./store";
import { pastSessions } from "./superagent-context";
import type { TrustStore } from "./trust-store";
import type { AgentStage, InboundReason, InboundTask } from "./types";
import type { ExecFileException } from "node:child_process";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

/** The only tools of the agent: reading files and folders. */
export const SUPERAGENT_TOOLS = ["Read", "Glob", "Grep"] as const;

/** Files with passwords and keys: denied to every reading tool, in every folder the agent may read. */
export const SECRET_FILE_PATTERNS: readonly string[] = Object.freeze([
  "**/.env", "**/.env.*", "**/*.pem", "**/*.key", "**/*.p12", "**/*.pfx", "**/id_rsa*", "**/id_ed25519*", "**/id_ecdsa*",
  "**/.ssh/**", "**/.aws/**", "**/.gnupg/**", "**/.netrc", "**/.npmrc", "**/.pypirc", "**/credentials*", "**/secrets*",
  "**/*.keychain*", "**/.git/config", "**/.modular-context/**",
  // Etap 2 review notes: local tokens of Cloudflare, direnv, MCP servers, Terraform, service accounts, git, kube, docker.
  "**/.dev.vars", "**/.dev.vars.*", "**/.envrc", "**/.mcp.json", "**/*.tfvars", "**/*.tfvars.json", "**/*.tfstate*",
  "**/service-account*.json", "**/.git-credentials", "**/.kube/config", "**/.docker/config.json",
]);

/** `--settings` of every run: no hooks, and reading of secret files denied (as relative patterns and under each
 *  project by its absolute path, `//<path>/…`). Deny rules on `Read` cover Grep and Glob too. */
export function superagentSettings(projects: readonly string[]): string {
  const deny: string[] = [];
  for (const p of SECRET_FILE_PATTERNS) deny.push(`Read(${p})`);
  for (const dir of projects) for (const p of SECRET_FILE_PATTERNS) deny.push(`Read(/${dir}/${p})`);
  return JSON.stringify({ disableAllHooks: true, permissions: { deny, defaultMode: "dontAsk" } });
}

/** The arguments of every run (Claude Code 2.1.341, checked with `claude --help` on 2026-12-10):
 *  - `-p` print mode, `--output-format json` + `--json-schema` for one structured result;
 *  - `--safe-mode`: no CLAUDE.md, skills, plugins, hooks, MCP servers, custom commands or agents;
 *  - `--restricted`: removes Bash, PowerShell, the other code-running tools and WebFetch, ignores user, project and
 *    local settings files, refuses bypassPermissions and keeps the file tools inside the working folders;
 *  - `--tools "Read,Glob,Grep"`: the only built-in tools (no Write, Edit, NotebookEdit, WebSearch, Task…), and the same
 *    three pre-approved (`--allowedTools`), so nothing ever waits for a permission;
 *  - `--permission-mode dontAsk` and `--permission-prompts none`: anything that would ask is denied, nobody answers;
 *  - `--strict-mcp-config` with an empty `--mcp-config`: no MCP server at all;
 *  - `--no-session-persistence`: the run leaves no session to resume (and no transcript other runs could read);
 *  - `--add-dir` once per ticked project (real paths); the working folder is an empty temporary folder.
 *  `--bare` is not used: it reads only an API key and would not run on the person's Claude subscription. There is no
 *  turn limit flag in this version; the wall-clock limit of the runner ends a run. */
export function superagentArgs(model: string[], projects: readonly string[], o: { schema?: string; system?: string } = {}): string[] {
  return ["-p", ...model, "--safe-mode", "--restricted", "--no-session-persistence",
    "--tools", SUPERAGENT_TOOLS.join(","), "--allowedTools", ...SUPERAGENT_TOOLS,
    "--permission-mode", "dontAsk", "--permission-prompts", "none", "--disable-slash-commands",
    "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}', "--setting-sources", "local",
    "--settings", superagentSettings(projects),
    ...projects.flatMap((p) => ["--add-dir", p]),
    "--output-format", "json", "--json-schema", o.schema ?? SUPERAGENT_SCHEMA, "--system-prompt", o.system ?? SUPERAGENT_SYSTEM_PROMPT];
}

/** The environment of a run: the service's (keys of the model's own login stay, e.g. for an API-key setup), without
 *  the variables that change the child's model or effort, plus the marker the peer guard reads as an agent. */
export function superagentEnv(base: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  return { ...childEnv(base), [AGENT_TASK_ENV]: "1" };
}

/** What a run answered (the structured output), or null when it is not one of the three verdicts. */
export function superagentVerdict(result: Record<string, unknown> | null): { verdict: "answer" | "needs-work" | "ask-owner"; text: string; project: string | null } | null {
  const out = result && typeof result === "object" ? result.structured_output : null;
  if (!out || typeof out !== "object" || Array.isArray(out)) return null;
  const o = out as Record<string, unknown>;
  if (o.verdict !== "answer" && o.verdict !== "needs-work" && o.verdict !== "ask-owner") return null;
  if (typeof o.text !== "string") return null;
  return { verdict: o.verdict, text: o.text, project: typeof o.project === "string" ? o.project : null };
}

export interface SuperagentLimits { maxMs: number; stdoutMax: number; perPair: number; perMac: number; tries: number; sweepMs: number; decideMs: number }

export interface SuperagentDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  journal: MpJournal;
  now: () => number;
  log?: LogFn;
  /** Claude Code for the agent (the same binary Glauka runs) and the model of the conversation; null = none. */
  claude: () => Promise<{ bin: string; model?: { model?: unknown; effort?: unknown } | null } | null>;
  /** Real paths of the ticked projects (the list as the service trusts it: sealed when seals apply). */
  projects: () => string[];
  /** `~/.claude/projects` (past sessions). */
  sessionsRoot: string;
  /** Seals an answer the service writes (sealed cores; null otherwise). */
  seal?: (taskId: string, peerId: string, text: string) => Promise<ContentSeal | null>;
  /** The request may still run: the pair is trusted and active, and requests are accepted here. */
  permitted: (t: InboundTask) => boolean;
  /** The person here reviews this pair's answers first ("Hold answers for review"). */
  hold: (peerId: string) => boolean;
  /** A request ended or changed here (the board's row and the person's screens follow). */
  changed?: () => void;
}

interface Running {
  child: ChildProcess | null;
  /** Ended to run again (a project it read was unticked). */
  requeue?: boolean;
  pid: number | null;
  stop: boolean;
  timedOut: boolean;
  tooLong: boolean;
  closed: Promise<void>;
  kill: () => void;
}

const clip = (s: string, n: number) => (s.length <= n ? s : `${s.slice(0, n - 1)}…`);
const oneLine = (s: string) => s.replace(/\s+/g, " ").trim();

export class SuperagentRunner {
  readonly limits: SuperagentLimits = { maxMs: AGENT_RUN_MAX_MS, stdoutMax: AGENT_STDOUT_MAX, perPair: AGENT_RUNNING_PER_PAIR, perMac: AGENT_RUNNING_MAX,
    tries: AGENT_TRIES_MAX, sweepMs: 5_000, decideMs: DECIDE_MS };
  /** Where projects may not be (see `forbiddenProject`). */
  home = storedPath(homedir());
  /** `~/.claude/projects` (tests: a folder of their own). */
  sessionsRoot: string;
  /** Tests: the environment of the next runs and the `ps` of every check. */
  env: NodeJS.ProcessEnv = process.env;
  ps: PsRun | undefined = undefined;
  /** Processes started, counted at `spawn` (tests). */
  spawned = 0;
  /** The last answer of `available()` (status screens read it without waiting). */
  lastAvailable: boolean | null = null;
  private readonly running = new Map<string, Running>();
  private readonly starting = new Map<string, string>();
  private readonly log: LogFn;
  private sweepTimer: ReturnType<typeof setInterval> | null = null;
  private pumping = false;
  private again = false;

  constructor(private readonly d: SuperagentDeps) { this.log = d.log ?? (() => undefined); this.sessionsRoot = d.sessionsRoot; }

  get dockDir(): string { return storedPath(dirname(this.d.store.dir)); }

  /** Runs and starts under way (tests wait for them). */
  get busy(): boolean { return this.running.size > 0 || this.starting.size > 0; }
  get live(): number { return this.running.size; }

  /** Pids of runs of this process (the service tree of the `modularos` verdict takes them as roots). */
  pids(): number[] { return [...this.running.values()].map((r) => r.pid).filter((p): p is number => typeof p === "number" && p > 1); }

  /** Claude Code is there for the agent (a slow or failing answer counts as no). */
  async available(): Promise<boolean> {
    let ok = false;
    try { ok = !!(await this.d.claude()); } catch { ok = false; }
    this.lastAvailable = ok;
    return ok;
  }

  /** The ticked projects that still are projects (real path, a directory, not forbidden). */
  readable(list: readonly string[] = this.d.projects()): string[] {
    const current = new Set(this.d.projects());
    return list.filter((p) => current.has(p) && projectReal(p, { home: this.home, dockDir: this.dockDir }) === p);
  }

  /** Requests of the agent approved and not ended: in the queue or reading, of one pair and in total. */
  load(peerId: string): { pair: number; mac: number } {
    const runs = [...new Set([...this.running.keys(), ...this.starting.keys()])];
    const peers = runs.map((id) => this.d.store.getInbound(id)?.peerId ?? this.starting.get(id) ?? null);
    return { pair: peers.filter((p) => p === peerId).length, mac: runs.length };
  }

  /** Starts the periodic sweep (stale proposals and questions to the person end after the decision window). */
  attach(): void {
    if (this.sweepTimer || this.limits.sweepMs <= 0) return;
    this.sweepTimer = setInterval(() => { void this.sweep(); }, this.limits.sweepMs);
    this.sweepTimer.unref?.();
  }
  detach(): void { if (this.sweepTimer) clearInterval(this.sweepTimer); this.sweepTimer = null; }

  private nameOf(t: InboundTask): string { return this.d.trust.byId(t.peerId)?.displayName ?? t.owner; }

  private journalExec(ev: string, t: InboundTask, outcome: string | null, code: string | null, counts?: Record<string, number>): void {
    void this.d.journal.append({ ev, side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.nameOf(t) },
      exec: { executor: "superagent", outcome, code }, ...(counts ? { counts } : {}) });
    this.log(`mp.${ev}`, { outcome, code });
  }

  private stage(stage: AgentStage): { stage: AgentStage; since: number } { return { stage, since: this.d.now() }; }

  /** Ends a request as failed: on disk first when it can be; a failed write still ends it here. */
  private async fail(id: string, reason: InboundReason): Promise<void> {
    const t = this.d.store.getInbound(id);
    if (!t || t.state !== "allowed") return;
    const patch: Partial<InboundTask> = { state: "failed", reason, agentStage: null };
    try { await this.d.store.commitInbound(id, patch, { expectState: "allowed" }); } catch (e) {
      if (e instanceof StoreError && e.code !== "in-progress") return;
      try { this.d.store.updateInbound(id, patch, { expectState: "allowed" }); } catch { return; }
    }
    this.journalExec("in.agent.end", t, "failed", reason);
    this.d.changed?.();
  }

  /** A request was approved for the agent (or put back in its queue): runs start in the order of approval. */
  enqueue(): void { void this.pump(); }

  /** Starts queued requests while the valves allow (first approved, first run). */
  async pump(): Promise<void> {
    if (this.pumping) { this.again = true; return; }
    this.pumping = true;
    try {
      do {
        this.again = false;
        const queued = this.d.store.listInbound()
          .filter((t) => t.state === "allowed" && t.executor?.kind === "superagent" && t.agentStage?.stage === "queued"
            && !this.running.has(t.id) && !this.starting.has(t.id))
          .sort((a, b) => (a.allowedAt ?? 0) - (b.allowedAt ?? 0) || (a.id < b.id ? -1 : 1));
        for (const t of queued) {
          const load = this.load(t.peerId);
          if (load.mac >= this.limits.perMac) break;
          if (load.pair >= this.limits.perPair) continue;
          if (!this.d.permitted(t)) continue;
          this.starting.set(t.id, t.peerId);
          void this.run(t.id).catch(async () => {
            this.log("mp.agent.error");
            await this.fail(t.id, "error");
          }).catch(() => undefined).finally(() => {
            this.starting.delete(t.id);
            void this.pump();
          });
        }
      } while (this.again);
    } finally { this.pumping = false; }
  }

  private async run(id: string): Promise<void> {
    let t = this.d.store.getInbound(id);
    if (!t || t.state !== "allowed" || t.executor?.kind !== "superagent" || t.agentStage?.stage !== "queued") return;
    const ex = t.executor;
    const claude = await this.d.claude().catch(() => null);
    this.lastAvailable = !!claude;
    if (!claude) { await this.fail(id, "no-agent"); return; }
    // The projects are checked again right before the start: one unticked since, replaced by a link or gone is left out.
    const projects = this.readable(ex.projects);
    if (!projects.length) { await this.fail(id, "no-agent"); return; }
    const tries = (t.agent?.tries ?? 0) + 1;
    if (tries > this.limits.tries) { await this.fail(id, "recipient-restarted"); return; }
    try {
      t = await this.d.store.commitInbound(id, { agentStage: this.stage("working"), agent: { pid: 0, started: "", bin: claude.bin, tries } }, { expectState: "allowed" });
    } catch { return; }
    this.d.changed?.();
    const run: Running = { child: null, pid: null, stop: false, timedOut: false, tooLong: false, closed: Promise.resolve(), kill: () => undefined };
    this.running.set(id, run);
    let dir: string | null = null;
    const watch = setInterval(() => {
      const cur = this.d.store.getInbound(id);
      if (!cur || cur.state !== "allowed" || cur.agentStage?.stage !== "working" || !this.d.permitted(cur)) { run.stop = true; run.kill(); return; }
      // A project unticked while the agent reads it: this run ends and the request runs again without it.
      const now = new Set(this.d.projects());
      if (projects.some((p) => !now.has(p))) { run.stop = true; run.requeue = true; run.kill(); }
    }, 250);
    watch.unref?.();
    try {
      dir = await mkdtemp(join(tmpdir(), "mc-dock-agent-"));
      const tag = `SA-${newMarker()}`;
      const past = await pastSessions({ root: this.sessionsRoot, projects, now: this.d.now(), fold: caseBlind(this.home) }, tag)
        .catch(() => ({ text: `<<<${tag} sessions\n(none)\n${tag} sessions>>>`, sessions: 0, messages: 0, skippedForeign: 0, droppedSecrets: 0 }));
      await writeFile(join(dir, "past-sessions.txt"), past.text, { mode: 0o600, flag: "wx" });
      const input = superagentInput({ marker: newMarker(), fromName: this.nameOf(t), fromLogin: t.owner, quote: maskForPeer(t.quote).text,
        projects: projects.map((p) => ({ name: projectName(p), path: p })),
        owner: t.ownerAsk?.reply ? { asked: t.ownerAsk.text, reply: t.ownerAsk.reply } : null });
      this.journalExec("in.agent.start", t, null, null, { projects: projects.length, sessions: past.sessions, messages: past.messages,
        foreign: past.skippedForeign, secrets: past.droppedSecrets, try: tries });
      // The last look before the start: a request stopped or canceled meanwhile starts nothing.
      if (run.stop || this.d.store.getInbound(id)?.state !== "allowed") return;
      const deadline = Date.now() + this.limits.maxMs;
      const workDir = dir;
      const r = await runWithModel(claude.model ?? {}, (flags) => superagentArgs(flags, projects), (args) => this.exec(id, run, claude.bin, args, input, deadline, workDir, tries));
      if (run.stop) {
        if (run.requeue) {
          try { this.d.store.updateInbound(id, { agentStage: this.stage("queued"), agent: { pid: 0, started: "", bin: claude.bin, tries: tries - 1, ended: true } }, { expectState: "allowed" }); } catch { /* moved */ }
        }
        return;
      }
      if (run.timedOut) { await this.fail(id, "timeout"); return; }
      if (run.tooLong) { await this.fail(id, "too-much-output"); return; }
      const v = r.error || r.result?.is_error === true ? null : superagentVerdict(r.result);
      if (!v) { await this.fail(id, "error"); return; }
      await this.finish(id, v);
    } finally {
      clearInterval(watch);
      this.running.delete(id);
      try { const cur = this.d.store.getInbound(id); if (cur?.agent) this.d.store.updateInbound(id, { agent: { ...cur.agent, ended: true } }); } catch { /* gone */ }
      if (dir) await rm(dir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  /** One process: its own group in the run's temporary folder, stdin = the input, stdout read up to a limit. The
   *  deadline, an output over the limit and a stop end the whole group by its pid. */
  private exec(id: string, run: Running, bin: string, args: string[], input: string, deadline: number, cwd: string, tries: number): Promise<ClaudeRun> {
    return new Promise<ClaudeRun>((resolve) => {
      const killedErr = (): ExecFileException => Object.assign(new Error("killed"), { killed: true, signal: "SIGKILL" as NodeJS.Signals });
      if (run.stop || run.timedOut) return resolve({ error: killedErr(), stdout: "", stderr: "" });
      let child: ChildProcess;
      try {
        this.spawned++;
        child = spawn(bin, args, { cwd, env: superagentEnv(this.env), stdio: ["pipe", "pipe", "pipe"], detached: true, shell: false });
      } catch (e) {
        return resolve({ error: Object.assign(new Error("spawn"), { code: (e as NodeJS.ErrnoException).code }) as ExecFileException, stdout: "", stderr: "" });
      }
      const pid = child.pid ?? null;
      run.child = child;
      run.pid = pid;
      let ended = false;
      let closedNow!: () => void;
      run.closed = new Promise<void>((r) => { closedNow = r; });
      run.kill = () => {
        if (ended) return;
        try { if (pid) process.kill(-pid, "SIGKILL"); else child.kill("SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch { /* gone */ } }
      };
      if (pid) {
        // The process is on disk while it runs: a restart ends exactly this one (same pid, start time and binary).
        void startTimeOf(pid, this.ps).then((started) => {
          if (ended) return;
          try { this.d.store.updateInbound(id, { agent: { pid, started: started ?? "", bin, tries } }, { expectState: "allowed" }); } catch { /* moved */ }
        });
      }
      const out: Buffer[] = [];
      let size = 0;
      let err = "";
      const timer = setTimeout(() => { run.timedOut = true; run.kill(); }, Math.max(0, deadline - Date.now()));
      timer.unref?.();
      child.stdout?.on("data", (b: Buffer) => {
        size += b.length;
        if (size > this.limits.stdoutMax) { if (!run.tooLong) { run.tooLong = true; run.kill(); } return; }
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
        // Whatever the group left behind ends with it.
        try { if (pid) process.kill(-pid, "SIGKILL"); } catch { /* none left */ }
        closedNow();
        const stopped = run.stop || run.timedOut || run.tooLong;
        const error = spawnErr ? spawnErr as ExecFileException
          : stopped || signal ? killedErr() : code !== 0 ? Object.assign(new Error(`exit ${code}`), { code: code ?? undefined }) as ExecFileException : null;
        resolve({ error, stdout: Buffer.concat(out).toString("utf8"), stderr: err });
      };
      child.on("error", (e) => done(null, null, e));
      child.on("close", (code, signal) => done(code, signal));
      child.stdin?.end(input);
    });
  }

  /** The verdict of a run, written before anything of it is shown or sent. */
  private async finish(id: string, v: { verdict: "answer" | "needs-work" | "ask-owner"; text: string; project: string | null }): Promise<void> {
    const t = this.d.store.getInbound(id);
    if (!t || t.state !== "allowed" || t.executor?.kind !== "superagent") return;
    const projects = t.executor.projects;
    let verdict = v.verdict;
    // The agent asks its person at most once; a second question becomes a proposal for the person here.
    if (verdict === "ask-owner" && t.ownerAsk) verdict = "needs-work";
    if (verdict === "answer") {
      // A strong secret blocks the answer whole (masking would still say what surrounded it).
      if (maskForPeer(v.text).strong > 0) { await this.fail(id, "secret-blocked"); return; }
      const a = { ...buildAnswer(v.text), viaAgent: true as const };
      const hold = this.d.hold(t.peerId);
      const seal = this.d.seal ? await this.d.seal(t.id, t.peerId, a.text) : null;
      const sealed = seal ? { answerSeal: seal } : {};
      try {
        await this.d.store.commitInbound(id, hold ? { state: "answer-ready", answer: a, agentStage: null, ...sealed }
          : { state: "answered", answer: a, answeredAt: this.d.now(), agentStage: null, ...sealed }, { expectState: "allowed" });
      } catch (e) {
        if (e instanceof StoreError && e.code !== "in-progress") return;
        await this.fail(id, "error");
        return;
      }
      void this.d.journal.append({ ev: hold ? "in.answer-ready" : "in.answer", side: "in", taskId: t.id, kind: t.kind,
        peer: { login: t.owner, displayName: this.nameOf(t) }, content: { answer: a.text } });
      this.journalExec("in.agent.end", t, hold ? "held" : "answered", null);
      this.d.changed?.();
      return;
    }
    const line = clip(oneLine(maskForPeer(v.text).text), AGENT_PROPOSAL_MAX);
    const patch: Partial<InboundTask> = verdict === "needs-work"
      ? { agentStage: this.stage("needs-person"), proposal: { summary: line || "This needs changes.", project: matchProject(v.project, projects), at: this.d.now() } }
      : { agentStage: this.stage("asks-owner"), ownerAsk: { text: line || "Can you tell me more?", askedAt: this.d.now() } };
    try { await this.d.store.commitInbound(id, patch, { expectState: "allowed" }); } catch {
      try { this.d.store.updateInbound(id, patch, { expectState: "allowed" }); } catch { return; }
    }
    this.journalExec("in.agent.end", t, verdict, null);
    this.d.changed?.();
  }

  /** The person here replied to the agent's question: one more run with the reply (on disk before it counts). */
  async ownerReply(id: string, reply: string): Promise<InboundTask> {
    const t = this.d.store.getInbound(id);
    if (!t || t.state !== "allowed" || t.agentStage?.stage !== "asks-owner" || !t.ownerAsk || t.ownerAsk.reply !== undefined) throw new StoreError("state-changed");
    const u = await this.d.store.commitInbound(id, { agentStage: this.stage("queued"),
      ownerAsk: { ...t.ownerAsk, reply, repliedAt: this.d.now() } }, { expectState: "allowed" });
    this.enqueue();
    return u;
  }

  /** Stop: the run's process group ends; true = nothing of it is left. A request not running has nothing to stop. */
  async stop(id: string): Promise<boolean> {
    const run = this.running.get(id);
    if (run) {
      run.stop = true;
      run.kill();
      const closed = await Promise.race([run.closed.then(() => true), new Promise<boolean>((r) => { const x = setTimeout(() => r(false), CODEX_STOP_VERIFY_MS); x.unref?.(); })]);
      return closed;
    }
    const t = this.d.store.getInbound(id);
    const rec = t?.agent;
    if (!rec || rec.ended === true || !rec.pid || !rec.started) return true;
    const who = await sameProcess(rec.pid, rec.started, rec.bin, this.ps);
    if (who === "same") return stopTree(rec.pid, { graceMs: CODEX_STOP_GRACE_MS, verifyMs: CODEX_STOP_VERIFY_MS, ps: this.ps });
    // Gone, or the pid belongs to another process now: nothing of the run is left; not known = not confirmed.
    return who !== "unknown";
  }

  /** Restart: a run of an earlier process is ended (only the exact recorded process) and the request goes back to the
   *  queue once; past AGENT_TRIES_MAX runs it fails `recipient-restarted`. Proposals and questions to the person stay. */
  async recover(): Promise<void> {
    for (const t of this.d.store.listInbound()) {
      if (t.state !== "allowed" || t.executor?.kind !== "superagent") continue;
      if (t.agentStage?.stage !== "working" && t.agentStage) continue;
      const rec = t.agent;
      if (rec && rec.ended !== true && rec.pid > 1 && rec.started) {
        if (await sameProcess(rec.pid, rec.started, rec.bin, this.ps) === "same") {
          await stopTree(rec.pid, { graceMs: CODEX_STOP_GRACE_MS, verifyMs: CODEX_STOP_VERIFY_MS, ps: this.ps });
        }
      }
      if ((rec?.tries ?? 0) >= this.limits.tries) { await this.fail(t.id, "recipient-restarted"); continue; }
      try {
        this.d.store.updateInbound(t.id, { agentStage: this.stage("queued"), ...(rec ? { agent: { ...rec, ended: true } } : {}) }, { expectState: "allowed" });
      } catch { /* moved */ }
    }
    this.enqueue();
  }

  /** Proposals and questions to the person end after the decision window; then the queue moves on. */
  async sweep(): Promise<void> {
    const now = this.d.now();
    for (const t of this.d.store.listInbound()) {
      if (t.state !== "allowed" || t.executor?.kind !== "superagent") continue;
      const st = t.agentStage;
      if ((st?.stage === "needs-person" || st?.stage === "asks-owner") && now - st.since > this.limits.decideMs) await this.fail(t.id, "expired");
    }
    // The card says "Agent unavailable" from this answer: keep it fresh (Claude Code installed or removed meanwhile).
    await this.available();
    await this.pump();
  }

  /** Tests of a restart: this runner stops touching the store, as if its process had died; its processes keep running. */
  abandon(): void {
    for (const r of this.running.values()) { r.child?.removeAllListeners(); r.child?.stdout?.removeAllListeners(); }
    this.running.clear();
    this.starting.clear();
    this.detach();
  }
}

/** The project the agent named for its proposal, as a folder name of the approved list (anything else = none). */
function matchProject(name: string | null, projects: readonly string[]): string | null {
  if (!name) return null;
  const n = name.trim().replace(/\/+$/, "");
  const hit = projects.find((p) => p === n || projectName(p) === n || projectName(p).toLowerCase() === n.toLowerCase());
  return hit ? projectName(hit) : null;
}
