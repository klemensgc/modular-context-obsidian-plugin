/** Multiplayer, recipient side: a new Codex task (`codex exec`) answers a request the person approved.
 *
 *  - The process starts without a shell: the binary, a fixed list of arguments and one project path after `-C`; the
 *    request goes only to stdin (never an argument, never the environment). The project is the one the person picked
 *    on the card, checked again (real path, a directory, not a forbidden place) right before the start.
 *  - Read-only unless the person picked writing on the card (then with the network off); the user's Codex
 *    configuration, rules, hooks, memories, plugins, apps, the image viewer, browser and computer use, the shared
 *    app server, the login shell, web search and the update check stay out.
 *  - The environment is built from nothing out of a short list (no keys, tokens, secrets or loader variables), plus
 *    a marker the peer guard reads as an agent. Commands of the model do not carry it (Codex builds their environment
 *    under `inherit="core"`): the guard sees them as agents through the process chain only, not once orphaned.
 *  - `handedOffAt` is on disk before the start, the process (id, start time, binary) before the task counts as working:
 *    a task never starts twice, and a restart ends only the process it recorded.
 *  - The JSONL stream is read line by line under limits (one line, the whole stream); only the last agent message is
 *    kept. Success needs `thread.started` and `turn.completed`; `turn.failed`, an unknown stream or an end without
 *    either is a failure, whatever the exit code says (it is 0 after a stop).
 *  - The answer goes through the unsafe-character list, masking and the 16 000-character cut, is sealed and written
 *    before the other side can read it.
 *  - Stop, timeout, too much output and a task that ended elsewhere (canceled, pair removed, key replaced) stop the
 *    whole process tree (`proc-tree.ts`). A stop is confirmed only by that check; a process that cannot be told apart
 *    from a stranger's, a table `ps` could not give and a process that ended where nothing saw it are never confirmed.
 *  - Nothing is spawned unless the task is still `allowed` at that very moment (a stop or cancel just before the start
 *    leaves nothing to stop).
 *  - The journal gets one line per approval, start and end without content; nothing of the stream is logged. */
import { spawn, type ChildProcess } from "node:child_process";
import { realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, sep } from "node:path";
import {
  CODEX_LINE_MAX, CODEX_OUTPUT_MAX, CODEX_PER_MAC_MAX, CODEX_PER_PAIR_MAX, CODEX_STOP_GRACE_MS, CODEX_STOP_VERIFY_MS,
  CODEX_TASK_ENV, CODEX_TASK_MAX_MS, DECLINE_TEXT_MAX, EXEC_RETRY_MS,
} from "./constants";
import { buildAnswer, type Answer } from "./answer-reader";
import { PersistError } from "./fsx";
import type { MpJournal } from "./journal";
import { maskForPeer } from "./mask";
import type { ContentSeal } from "./own-seal";
import { sameProcess, startTimeOf, stopTree, type PsRun } from "./proc-tree";
import { codexPrompt, newMarker } from "./prompt-templates";
import { StoreError, type MultiplayerStore } from "./store";
import type { TrustStore } from "./trust-store";
import type { CodexMode, InboundReason, InboundTask } from "./types";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

/** Codex features turned off in every task: the same tools, side channels and background jobs Glauka's engine turns
 *  off, except the shell tools, which a task needs to read the project. */
export const CODEX_TASK_OFF: readonly string[] = Object.freeze([
  "hooks", "memories", "plugins", "apps", "daemon_auto_start", "shell_snapshot", "view_image",
  "browser_use", "computer_use", "in_app_updates", "skill_search", "tool_suggest",
]);

/** The arguments of every task, in order; `<project>` follows `-C` as its own element and the prompt is stdin (`-`). */
export function codexArgs(project: string, mode: CodexMode): string[] {
  return [
    "exec", "--json", "-s", mode, "-C", project, "--skip-git-repo-check", "--ephemeral",
    "--ignore-user-config", "--ignore-rules",
    ...CODEX_TASK_OFF.flatMap((f) => ["--disable", f]),
    "-c", "check_for_update_on_startup=false", "-c", "approval_policy=\"never\"", "-c", "allow_login_shell=false",
    "-c", "shell_environment_policy.inherit=\"core\"", "-c", "web_search=\"disabled\"",
    ...(mode === "workspace-write" ? ["-c", "sandbox_workspace_write.network_access=false"] : []),
    "--color", "never", "-",
  ];
}

/** Variables a task may inherit (by name); `LC_*` by prefix. Everything else is left out. */
export const CODEX_ENV_KEEP: readonly string[] = Object.freeze(["HOME", "LANG", "USER", "LOGNAME", "TMPDIR", "SHELL",
  "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"]);
const FIXED_PATH = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"];

/** The environment of a task, built from nothing: the short list above, `LC_*`, a fixed PATH with the binary's
 *  directory first, and the task marker. */
export function codexEnv(src: NodeJS.ProcessEnv, bin: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(src)) {
    if (typeof v !== "string") continue;
    if (CODEX_ENV_KEEP.includes(k) || /^LC_[A-Z]+$/.test(k)) out[k] = v;
  }
  out.PATH = [...new Set([dirname(bin), ...FIXED_PATH])].join(":");
  out[CODEX_TASK_ENV] = "1";
  return out;
}

/** Places a task never runs in, whatever list it came from: the root, the home folder and every folder above it, the
 *  service's own folder (inside or above), and private folders of the account. `fold`: the volume ignores letter case
 *  (the default on macOS), so paths are compared without it. */
export function forbiddenProject(real: string, o: { home: string; dockDir: string; fold?: boolean }): boolean {
  const f = (p: string) => (o.fold ? p.normalize("NFC").toLowerCase() : p);
  const inside = (p: string, root: string) => { const a = f(p), b = f(root); return a === b || a.startsWith(b.endsWith(sep) ? b : b + sep); };
  if (real === "/" || !real.startsWith("/")) return true;
  if (inside(o.home, real)) return true;
  if (inside(real, o.dockDir) || inside(o.dockDir, real)) return true;
  for (const d of [".ssh", ".codex", ".claude", ".aws", ".gnupg", ".config", "Library"]) if (inside(real, join(o.home, d))) return true;
  return false;
}

/** A path as the volume stores it: every existing part in its stored letter case (the input when it cannot be read). */
export function storedPath(p: string): string {
  try { return realpathSync.native(p); } catch { return p; }
}

/** The volume holding `dir` ignores letter case: the same folder answers to the name with every letter swapped. */
export function caseBlind(dir: string): boolean {
  const swapped = [...dir].map((c) => (c === c.toLowerCase() ? c.toUpperCase() : c.toLowerCase())).join("");
  if (swapped === dir) return false;
  try {
    const a = statSync(dir), b = statSync(swapped);
    return a.dev === b.dev && a.ino === b.ino;
  } catch { return false; }
}

/** A path as a project: its real path (as the volume stores it) when it is an existing directory and not forbidden,
 *  null otherwise. */
export function projectReal(path: string, o: { home: string; dockDir: string }): string | null {
  try {
    const real = realpathSync.native(path);
    if (!statSync(real).isDirectory()) return null;
    const home = storedPath(o.home);
    return forbiddenProject(real, { home, dockDir: storedPath(o.dockDir), fold: caseBlind(home) }) ? null : real;
  } catch { return null; }
}

/** What a stream said, as far as the service cares (never kept: commands, their output, ids). */
export interface StreamResult { threadStarted: boolean; end: "completed" | "failed" | null; lastMessage: string | null; overflow: boolean; junk: number }

/** Reads the JSONL event stream of `codex exec --json` under limits. Junk (a broken line, not an object, an unknown
 *  type) is counted and skipped; a line over `lineMax` or a stream over `outputMax` sets `overflow` and stops reading. */
export class CodexStream {
  private parts: Buffer[] = [];
  private partBytes = 0;
  private total = 0;
  readonly r: StreamResult = { threadStarted: false, end: null, lastMessage: null, overflow: false, junk: 0 };
  constructor(private readonly lineMax: number, private readonly outputMax: number) {}

  /** false = a limit was crossed (the caller stops the process). */
  feed(chunk: Buffer): boolean {
    if (this.r.overflow) return false;
    this.total += chunk.length;
    if (this.total > this.outputMax) { this.over(); return false; }
    let start = 0;
    for (;;) {
      const nl = chunk.indexOf(10, start);
      const piece = chunk.subarray(start, nl === -1 ? chunk.length : nl);
      if (this.partBytes + piece.length > this.lineMax) { this.over(); return false; }
      if (piece.length) { this.parts.push(piece); this.partBytes += piece.length; }
      if (nl === -1) return true;
      this.line(Buffer.concat(this.parts).toString("utf8"));
      this.parts = [];
      this.partBytes = 0;
      start = nl + 1;
    }
  }

  /** End of the stream: a last line without a newline still counts. */
  close(): StreamResult {
    if (!this.r.overflow && this.partBytes) this.line(Buffer.concat(this.parts).toString("utf8"));
    this.parts = [];
    this.partBytes = 0;
    return this.r;
  }

  private over(): void { this.r.overflow = true; this.parts = []; this.partBytes = 0; this.r.lastMessage = null; }

  private line(text: string): void {
    if (!text.trim() || this.r.end) return;
    let o: unknown;
    try { o = JSON.parse(text); } catch { this.r.junk++; return; }
    if (!o || typeof o !== "object" || Array.isArray(o)) { this.r.junk++; return; }
    const ev = o as { type?: unknown; item?: { type?: unknown; text?: unknown } };
    switch (ev.type) {
      case "thread.started": this.r.threadStarted = true; return;
      case "item.completed":
        if (ev.item && ev.item.type === "agent_message" && typeof ev.item.text === "string") this.r.lastMessage = ev.item.text;
        return;
      case "turn.completed": this.r.end = "completed"; return;
      case "turn.failed": this.r.end = "failed"; return;
      case "turn.started": case "item.started": case "item.updated": case "error": return;
      default: this.r.junk++;
    }
  }
}

export interface CodexLimits {
  maxMs: number; lineMax: number; outputMax: number; graceMs: number; verifyMs: number; retryMs: number; retries: number;
  perPair: number; perMac: number;
}

export interface CodexRunnerDeps {
  store: MultiplayerStore;
  trust: TrustStore;
  journal: MpJournal;
  now: () => number;
  codexBin: () => Promise<string | null>;
  seal?: (taskId: string, peerId: string, text: string) => Promise<ContentSeal | null>;
  log?: LogFn;
  /** Where the environment is taken from (the service's own by default). */
  env?: NodeJS.ProcessEnv;
  /** The person's name on this Mac and the seal of a decline line: a stop asked before a restart and confirmed after
   *  it reads "Stopped by <name>" like one confirmed at once. */
  displayName?: () => string;
  sealDecline?: (taskId: string, peerId: string, text: string) => Promise<ContentSeal | null>;
}

interface Running { child: ChildProcess; pid: number; stopping: Promise<boolean> | null; reason: InboundReason | null; timer: ReturnType<typeof setTimeout> | null;
  watch: ReturnType<typeof setInterval> | null }

export class CodexRunner {
  readonly limits: CodexLimits = { maxMs: CODEX_TASK_MAX_MS, lineMax: CODEX_LINE_MAX, outputMax: CODEX_OUTPUT_MAX, graceMs: CODEX_STOP_GRACE_MS,
    verifyMs: CODEX_STOP_VERIFY_MS, retryMs: EXEC_RETRY_MS, retries: 30, perPair: CODEX_PER_PAIR_MAX, perMac: CODEX_PER_MAC_MAX };
  /** Where projects may not be (see `forbiddenProject`). */
  home = storedPath(homedir());
  private readonly running = new Map<string, Running>();
  private readonly pending = new Set<string>();
  private readonly log: LogFn;
  /** Set by tests: the environment the next tasks start from. */
  env: NodeJS.ProcessEnv;
  /** Processes this runner started, counted at `spawn` (tests count starts without relying on the stand-in). */
  spawned = 0;
  /** Tests: the `ps` every check of this runner uses (absent = `/bin/ps`). */
  ps: PsRun | undefined = undefined;

  constructor(private readonly d: CodexRunnerDeps) {
    this.log = d.log ?? (() => undefined);
    this.env = d.env ?? process.env;
  }

  get dockDir(): string { return storedPath(dirname(this.d.store.dir)); }

  /** Starts and answers being taken (tests wait for them). */
  get busy(): boolean { return this.pending.size > 0; }

  /** Codex tasks approved and not ended, of one pair and in total (the valve at approval). */
  load(peerId: string): { pair: number; mac: number } {
    const open = this.d.store.listInbound().filter((t) => t.executor?.kind === "codex-task" && (t.state === "allowed" || t.state === "working"));
    return { pair: open.filter((t) => t.peerId === peerId).length, mac: open.length };
  }

  private nameOf(t: InboundTask): string { return this.d.trust.byId(t.peerId)?.displayName ?? t.owner; }

  private journalExec(ev: string, t: InboundTask, outcome: string | null, code: string | null): void {
    const ex = t.executor?.kind === "codex-task" ? t.executor : null;
    void this.d.journal.append({ ev, side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.nameOf(t) },
      exec: { executor: "codex-task", mode: ex?.mode ?? null, project: ex ? projectName(ex.project) : null, outcome, code } });
    this.log(`mp.${ev}`, { outcome, code });
  }

  /** Ends a task as failed: on disk first when it can be; a failed write still ends it here (a restart fails it too). */
  private async fail(id: string, reason: InboundReason, expect: InboundTask["state"] | InboundTask["state"][]): Promise<void> {
    const t = this.d.store.getInbound(id);
    if (!t) return;
    try {
      await this.d.store.commitInbound(id, { state: "failed", reason }, { expectState: expect });
    } catch (e) {
      if (e instanceof StoreError && e.code !== "in-progress") return;
      try { this.d.store.updateInbound(id, { state: "failed", reason }, { expectState: expect }); } catch { return; }
    }
    this.journalExec("in.exec.end", t, "failed", reason);
  }

  /** After `allow`: starts the task in the background (returns at once). A start that throws ends a task still
   *  approved as `error` (a process it may have started stops: the watch sees the task end). */
  start(taskId: string): void {
    if (this.pending.has(taskId) || this.running.has(taskId)) return;
    this.pending.add(taskId);
    void this.run(taskId).catch(async () => {
      this.log("mp.exec.error");
      if (this.d.store.getInbound(taskId)?.state === "allowed") await this.fail(taskId, "error", "allowed");
    }).catch(() => undefined).finally(() => this.pending.delete(taskId));
  }

  private async run(id: string): Promise<void> {
    const t = this.d.store.getInbound(id);
    if (!t || t.state !== "allowed" || t.handedOffAt || t.executor?.kind !== "codex-task") return;
    const ex = t.executor;
    const bin = await this.d.codexBin();
    if (!bin) { await this.fail(id, "no-codex", "allowed"); return; }
    // The project is checked again right before the start: a folder replaced by a link after the approval fails.
    const real = projectReal(ex.project, { home: this.home, dockDir: this.dockDir });
    if (real !== ex.project) { await this.fail(id, "bad-project", "allowed"); return; }
    try {
      await this.d.store.commitInbound(id, { handedOffAt: this.d.now() }, { expectState: "allowed" });
    } catch {
      // Not on disk: nothing starts; the task ends here (and a restart fails it as well).
      try { this.d.store.updateInbound(id, { state: "failed", reason: "error" }, { expectState: "allowed" }); } catch { /* moved */ }
      return;
    }
    const prompt = codexPrompt({ taskId: t.id, marker: newMarker(), fromName: this.nameOf(t), fromLogin: t.owner, quote: maskForPeer(t.quote).text });
    // The last look before the start, with nothing awaited between it and `spawn`: a task stopped, canceled or closed
    // meanwhile starts nothing.
    if (this.d.store.getInbound(id)?.state !== "allowed") return;
    let child: ChildProcess;
    try {
      this.spawned++;
      child = spawn(bin, codexArgs(real, ex.mode), { cwd: real, env: codexEnv(this.env, bin), stdio: ["pipe", "pipe", "ignore"], detached: true, shell: false });
    } catch { await this.fail(id, "no-codex", "allowed"); return; }
    const spawnErr = new Promise<NodeJS.ErrnoException>((res) => child.once("error", (e) => res(e as NodeJS.ErrnoException)));
    const pid = child.pid;
    if (!pid) {
      const e = await spawnErr;
      await this.fail(id, e.code === "ENOENT" || e.code === "EACCES" ? "no-codex" : "error", "allowed");
      return;
    }
    const run: Running = { child, pid, stopping: null, reason: null, timer: null, watch: null };
    this.running.set(id, run);
    child.stdin?.on("error", () => undefined);
    child.stdin?.end(prompt);
    const stream = new CodexStream(this.limits.lineMax, this.limits.outputMax);
    child.stdout?.on("data", (c: Buffer) => { if (!stream.feed(c)) { child.stdout?.removeAllListeners("data"); child.stdout?.resume(); void this.stopFor(id, "too-much-output"); } });
    const closed = new Promise<void>((res) => child.once("close", () => res()));
    run.timer = setTimeout(() => { void this.stopFor(id, "timeout"); }, this.limits.maxMs);
    run.timer.unref?.();
    run.watch = setInterval(() => {
      const cur = this.d.store.getInbound(id);
      if (!cur || (cur.state !== "allowed" && cur.state !== "working")) void this.stopFor(id, null);
    }, 250);
    run.watch.unref?.();
    // The process is on disk before the task counts as working.
    const started = (await startTimeOf(pid, this.ps)) ?? "";
    let working = false;
    try {
      await this.d.store.commitInbound(id, { state: "working", workingAt: this.d.now(), codex: { pid, started, bin } }, { expectState: "allowed" });
      working = true;
      this.journalExec("in.exec.start", t, null, null);
    } catch { /* below */ }
    if (!working) {
      await this.stopFor(id, null);
      const cur = this.d.store.getInbound(id);
      if (cur?.state === "allowed") await this.fail(id, "error", "allowed");
    }
    await closed;
    if (run.timer) clearTimeout(run.timer);
    if (run.watch) clearInterval(run.watch);
    const ok = run.stopping ? await run.stopping : true;
    this.running.delete(id);
    try { this.d.store.updateInbound(id, { codex: { pid, started, bin, ended: ok } }); } catch { /* gone */ }
    if (!working || run.reason || run.stopping) return;
    const cur = this.d.store.getInbound(id);
    if (!cur || cur.state !== "working") return;
    const r = stream.close();
    if (r.end === "completed" && r.threadStarted && !r.overflow) await this.answer(cur, buildAnswer(r.lastMessage ?? ""));
    else await this.fail(id, "codex-error", "working");
  }

  /** The answer counts once it is on disk; a failed write keeps the task working and is tried again. Once the tries
   *  run out the task fails `error`, so it no longer holds the pair's place. */
  private async answer(t: InboundTask, a: Answer, tries = 0): Promise<void> {
    try {
      const seal = this.d.seal ? await this.d.seal(t.id, t.peerId, a.text) : null;
      await this.d.store.commitInbound(t.id, { state: "answered", answer: a, answeredAt: this.d.now(), ...(seal ? { answerSeal: seal } : {}) }, { expectState: "working" });
    } catch (e) {
      if (e instanceof StoreError && e.code !== "in-progress") return;
      if (!(e instanceof PersistError) && !(e instanceof StoreError)) throw e;
      this.log("mp.exec.answer-not-saved");
      if (tries >= this.limits.retries) { await this.fail(t.id, "error", "working"); return; }
      await new Promise<void>((r) => { const x = setTimeout(r, this.limits.retryMs); x.unref?.(); });
      const again = this.d.store.getInbound(t.id);
      if (again?.state === "working") await this.answer(again, a, tries + 1);
      return;
    }
    void this.d.journal.append({ ev: "in.answer", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.nameOf(t) }, content: { answer: a.text } });
    this.journalExec("in.exec.end", t, "answered", null);
  }

  /** Stops the task's process tree; with a reason the task fails with it (if still open). true = nothing is left. */
  private stopFor(id: string, reason: InboundReason | null): Promise<boolean> {
    const run = this.running.get(id);
    if (!run) return Promise.resolve(true);
    if (run.stopping) return run.stopping;
    run.reason = reason;
    run.stopping = (async () => {
      const ok = await stopTree(run.pid, { graceMs: this.limits.graceMs, verifyMs: this.limits.verifyMs, ps: this.ps });
      if (reason) await this.fail(id, reason, ["allowed", "working"]);
      else {
        const t = this.d.store.getInbound(id);
        if (t) this.journalExec("in.exec.end", t, "stopped", ok ? "confirmed" : "unconfirmed");
      }
      return ok;
    })();
    return run.stopping;
  }

  /** Stop from the person, a cancel from the sender, or the end of the pair: true = every process of the task is gone.
   *  A task not spawned yet has nothing to stop: its start spawns only while the task is `allowed` (checked with
   *  nothing awaited before `spawn`), and the caller changed that state first. */
  async stop(id: string): Promise<boolean> {
    if (this.running.has(id)) return this.stopFor(id, null);
    const t = this.d.store.getInbound(id);
    if (!t?.codex) return true;
    // A process was recorded and is not running here: confirmed only when it ended where this service saw it, or when
    // the stop of that exact process confirms it.
    return this.stopRecorded(t.codex);
  }

  /** The recorded process of a task: true = it ended where this service saw it, or it is that exact process and its
   *  stop is confirmed. Gone unseen, a reused id or a process that cannot be told apart: false. */
  private async stopRecorded(rec: NonNullable<InboundTask["codex"]>): Promise<boolean> {
    if (rec.ended === true) return true;
    if (await sameProcess(rec.pid, rec.started, rec.bin, this.ps) !== "same") return false;
    return stopTree(rec.pid, { graceMs: this.limits.graceMs, verifyMs: this.limits.verifyMs, ps: this.ps });
  }

  /** Restart: a Codex task started before never runs again; a recorded process that `ps` still shows exactly is
   *  stopped (a reused id is left alone), and the task fails `recipient-restarted`. A stop or cancel asked before the
   *  restart gets its outcome now: confirmed only by that stop (or by an end seen before), otherwise unconfirmed. */
  async recover(): Promise<void> {
    for (const t of this.d.store.listInbound()) {
      if (t.executor?.kind !== "codex-task") continue;
      let ok: boolean;
      if (t.codex) {
        const rec = t.codex;
        const who = rec.ended === true ? "gone" : await sameProcess(rec.pid, rec.started, rec.bin, this.ps);
        ok = rec.ended === true || (who === "same" && await stopTree(rec.pid, { graceMs: this.limits.graceMs, verifyMs: this.limits.verifyMs, ps: this.ps }));
        if (who === "same") { try { this.d.store.updateInbound(t.id, { codex: { ...rec, ended: ok } }); } catch { /* gone */ } }
      } else {
        // No process recorded: nothing started unless the hand-off was written (then its process is not known).
        ok = !t.handedOffAt;
      }
      if (t.state === "allowed" || t.state === "working") await this.fail(t.id, "recipient-restarted", t.state);
      else if (t.interrupt === "requested" && (t.state === "declined" || t.state === "canceled")) await this.settleStop(t, ok);
    }
  }

  /** The outcome of a stop asked before a restart: Sam's stop reads "Stopped by <name>" once confirmed (sealed like at
   *  once), a cancel from the sender only records it; not confirmed stays "Stop not confirmed". */
  private async settleStop(t: InboundTask, ok: boolean): Promise<void> {
    try {
      if (ok && t.state === "declined" && this.d.displayName) {
        const text = `Stopped by ${this.d.displayName()}`.slice(0, DECLINE_TEXT_MAX);
        const seal = this.d.sealDecline ? await this.d.sealDecline(t.id, t.peerId, text) : null;
        this.d.store.updateInbound(t.id, { reason: "stopped", declineText: text, ...(seal ? { declineSeal: seal } : {}), interrupt: "confirmed" },
          { expectState: "declined" });
      } else {
        this.d.store.updateInbound(t.id, { interrupt: ok ? "confirmed" : "unconfirmed" }, { expectState: t.state });
      }
    } catch { /* moved */ }
    this.journalExec("in.exec.end", t, "stopped", ok ? "confirmed" : "unconfirmed");
  }

  /** Tasks with a live process (tests). */
  get live(): number { return this.running.size; }

  /** Tests of a restart: this runner stops touching the store and its timers, as if its process had died; the
   *  processes it started are left running (the next service finds them). */
  abandon(): void {
    for (const r of this.running.values()) { if (r.timer) clearTimeout(r.timer); if (r.watch) clearInterval(r.watch); r.child.removeAllListeners(); r.child.stdout?.removeAllListeners(); }
    this.running.clear();
    this.pending.clear();
  }
}

/** The folder name shown for a project (never the path). */
export const projectName = (real: string): string => basename(real) || real;
