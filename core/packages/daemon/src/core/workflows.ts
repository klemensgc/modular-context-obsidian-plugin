/** Multi-agent workflow runs for the desk screen. Claude Code keeps each run of
 *  the Workflow tool under
 *    ~/.claude/projects/<project>/<sessionId>/subagents/workflows/wf_<id>/
 *  with journal.jsonl (launched / started {agentId,label,phase} / result) and one
 *  agent-<id>.jsonl transcript per subagent; the script itself (with its
 *  `export const meta = { name, phases }`) sits in <sessionId>/workflows/scripts/.
 *  When a run ends Claude Code writes its record next to the scripts,
 *  <sessionId>/workflows/wf_<id>.json, with `status` completed | failed | killed — that record is the
 *  end of the run (FOCUS-WF 14.11): without it a run whose agents are quiet is still running (a
 *  subagent in one long Bash call or waiting on a background task writes nothing for many minutes),
 *  and only the old heuristics (no agent and no journal write for a while; agents silent for half an
 *  hour) end a run the CLI never closed (a killed session, a CLI from before the record).
 *  Internal formats — every read is defensive and cached on mtime. */
import { transcriptPath } from "./claude-agents";

export interface WorkflowPhase { title: string; total: number; done: number; running: number; }
export interface WorkflowAgent { label: string; phase: string; tool: string; }
/** How a run ended, from its record (absent while it runs, and for a run the CLI never closed). */
export type WorkflowOutcome = "completed" | "failed" | "killed";
export interface WorkflowRun {
  id: string;
  name: string;
  /** "done": completed (the record) or quiet for a while without one; "stopped": failed or killed (the record), or
   *  agents that never reported back and nothing has moved for half an hour (killed or interrupted). */
  state: "running" | "done" | "stopped";
  startedAt: number;
  updatedAt: number;
  total: number;
  done: number;
  phases: WorkflowPhase[];
  running: WorkflowAgent[];
  /** From the run's record (optional field, an older board ignores it). */
  outcome?: WorkflowOutcome;
  /** When the run ended (the record's timestamp), for the record only. */
  endedAt?: number;
}

const SHOW_DONE_FOR_MS = 30 * 60 * 1000;   // finished runs stay visible 30 min
const MAX_AGE_MS = 12 * 60 * 60 * 1000;    // ignore runs untouched for 12 h
// Without a record only (see the header): the record ends a run at once.
const IDLE_DONE_MS = 3 * 60 * 1000;        // no running agent and no journal write for 3 min → done
const STALL_MS = 30 * 60 * 1000;           // running agents silent for 30 min → stopped
/** A run without a record is read again at least this often even when its journal stands still (its agents' transcripts move). */
const RECHECK_MS = 15 * 1000;
const OUTCOMES: readonly string[] = ["completed", "failed", "killed"];

interface Cached { mtime: number; recMtime: number | null; at: number; run: WorkflowRun | null; }
interface RunRecord { mtime: number; outcome: WorkflowOutcome; at: number; }

export interface WorkflowReaderOptions {
  now?: () => number;
  /** Home folder of ~/.claude (tests); default: the user's home. */
  home?: string;
}

export class WorkflowReader {
  private cache = new Map<string, Cached>();
  private metaCache = new Map<string, { name: string; phases: string[] }>();
  private recCache = new Map<string, RunRecord>();
  private readonly now: () => number;

  constructor(private readonly opts: WorkflowReaderOptions = {}) {
    this.now = opts.now ?? Date.now;
  }

  /** Recent workflow runs started from a Claude session. */
  runsFor(cwd: string, sessionId: string): WorkflowRun[] {
    const fs = require("fs");
    const path = require("path");
    let projectDir = path.dirname(transcriptPath(cwd, sessionId));
    if (this.opts.home) projectDir = path.join(this.opts.home, ".claude", "projects", path.basename(projectDir));
    const root = path.join(projectDir, sessionId, "subagents", "workflows");
    const recDir = path.join(projectDir, sessionId, "workflows");
    let dirs: string[] = [];
    try { dirs = fs.readdirSync(root).filter((d: string) => d.startsWith("wf_")); } catch { return []; }
    const now = this.now();
    const out: WorkflowRun[] = [];
    for (const d of dirs) {
      // Forked/resumed sessions link to the run of the session that launched it — that one owns it.
      try {
        if (fs.lstatSync(path.join(root, d)).isSymbolicLink()) continue;
      } catch { continue; }
      const journal = path.join(root, d, "journal.jsonl");
      let st: any;
      try { st = fs.statSync(journal); } catch { continue; }
      if (now - st.mtimeMs > MAX_AGE_MS) continue;
      const rec = this.record(path.join(recDir, `${d}.json`));
      const hit = this.cache.get(journal);
      let run: WorkflowRun | null;
      // A run with its record is final: cached until the journal or the record changes. One without a record is read
      // again on every journal write and every RECHECK_MS (its agents' transcripts move while the journal stands still —
      // a stall read once must not stick, as it did before 14.11).
      const fresh = !!hit && hit.mtime === st.mtimeMs && hit.recMtime === (rec?.mtime ?? null)
        && (rec !== null || (hit.run?.state !== "running" && now - hit.at < RECHECK_MS));
      if (fresh) run = hit!.run;
      else {
        run = this.readRun(path.join(root, d), d, journal, st, path.join(recDir, "scripts"), rec);
        this.cache.set(journal, { mtime: st.mtimeMs, recMtime: rec?.mtime ?? null, at: now, run });
      }
      if (!run) continue;
      if (run.state !== "running" && now - run.updatedAt > SHOW_DONE_FOR_MS) continue;
      out.push(run);
    }
    return out.sort((a, b) => b.startedAt - a.startedAt);
  }

  private scriptMeta(scriptsDir: string, id: string): { name: string; phases: string[] } {
    const key = `${scriptsDir}::${id}`;
    const hit = this.metaCache.get(key);
    if (hit) return hit;
    const fs = require("fs");
    const path = require("path");
    let meta = { name: "", phases: [] as string[] };
    try {
      const file = fs.readdirSync(scriptsDir).find((f: string) => f.endsWith(`${id}.js`));
      if (file) {
        const src = String(fs.readFileSync(path.join(scriptsDir, file), "utf8")).slice(0, 8000);
        const block = /export\s+const\s+meta\s*=\s*\{([\s\S]*?)\n\}/.exec(src)?.[1] ?? "";
        const name = /\bname\s*:\s*(['"`])(.*?)\1/.exec(block)?.[2] ?? file.replace(new RegExp(`-?${id}\\.js$`), "");
        const phases: string[] = [];
        const re = /\btitle\s*:\s*(['"`])(.*?)\1/g;
        let m: RegExpExecArray | null;
        while ((m = re.exec(block))) phases.push(m[2]);
        meta = { name, phases };
      }
    } catch {}
    this.metaCache.set(key, meta);
    return meta;
  }

  /** The run's end record (<sessionId>/workflows/wf_<id>.json): its status and when it ended; null = none (yet), unreadable or an
   *  unknown status. Cached on mtime (the record is written once, tens of KB). */
  private record(file: string): RunRecord | null {
    const fs = require("fs");
    let st: any;
    try { st = fs.statSync(file); } catch { return null; }
    const hit = this.recCache.get(file);
    if (hit && hit.mtime === st.mtimeMs) return hit;
    let out: RunRecord | null = null;
    try {
      const o = JSON.parse(String(fs.readFileSync(file, "utf8")));
      const status = typeof o?.status === "string" ? o.status : "";
      if (OUTCOMES.includes(status)) {
        const ts = typeof o.timestamp === "string" ? Date.parse(o.timestamp) : NaN;
        out = { mtime: st.mtimeMs, outcome: status as WorkflowOutcome, at: Number.isFinite(ts) ? ts : st.mtimeMs };
      }
    } catch { out = null; }
    // an unreadable record (being written) is tried again on the next read
    if (out) this.recCache.set(file, out);
    return out;
  }

  private readRun(dir: string, id: string, journal: string, st: any, scriptsDir: string, rec: RunRecord | null): WorkflowRun | null {
    const fs = require("fs");
    const path = require("path");
    let text = "";
    try { text = String(fs.readFileSync(journal, "utf8")); } catch { return null; }
    const started = new Map<string, { label: string; phase: string }>();
    const finished = new Set<string>();
    for (const line of text.split("\n")) {
      if (!line) continue;
      let o: any;
      try { o = JSON.parse(line); } catch { continue; }
      if (o.type === "started" && typeof o.agentId === "string") {
        started.set(o.agentId, { label: String(o.label ?? ""), phase: String(o.phase ?? "") });
      } else if (o.type === "result" && typeof o.agentId === "string") {
        finished.add(o.agentId);
      }
    }
    const meta = this.scriptMeta(scriptsDir, id);
    const order = meta.phases.slice();
    for (const s of started.values()) if (s.phase && !order.includes(s.phase)) order.push(s.phase);
    const phases: WorkflowPhase[] = order.map((title) => ({ title, total: 0, done: 0, running: 0 }));
    const running: WorkflowAgent[] = [];
    let birth = st.birthtimeMs || st.mtimeMs;
    let lastMove = st.mtimeMs;
    for (const [agentId, s] of started) {
      const ph = phases.find((p) => p.title === s.phase);
      const isDone = finished.has(agentId);
      if (ph) { ph.total++; if (isDone) ph.done++; else ph.running++; }
      if (!isDone) {
        const file = path.join(dir, `agent-${agentId}.jsonl`);
        running.push({ label: s.label, phase: s.phase, tool: this.agentTool(file) });
        try { lastMove = Math.max(lastMove, fs.statSync(file).mtimeMs); } catch {}
      }
      try {
        const ms = fs.statSync(path.join(dir, `agent-${agentId}.meta.json`)).mtimeMs;
        if (ms < birth) birth = ms;
      } catch {}
    }
    const now = this.now();
    if (rec) {
      // Ended: nothing runs any more (a killed run leaves agents without a result — they are not running either).
      for (const p of phases) p.running = 0;
      return {
        id, name: meta.name || id, state: rec.outcome === "completed" ? "done" : "stopped", startedAt: birth,
        updatedAt: Math.max(lastMove, rec.at), total: started.size, done: finished.size, phases, running: [],
        outcome: rec.outcome, endedAt: rec.at,
      };
    }
    const state: WorkflowRun["state"] = running.length === 0
      ? (now - st.mtimeMs > IDLE_DONE_MS ? "done" : "running")
      : (now - lastMove > STALL_MS ? "stopped" : "running");
    return {
      id, name: meta.name || id, state, startedAt: birth, updatedAt: lastMove,
      total: started.size, done: finished.size, phases, running: running.slice(0, 6),
    };
  }

  /** Current tool of a running subagent from its transcript tail. */
  private agentTool(file: string): string {
    const fs = require("fs");
    try {
      const size = fs.statSync(file).size;
      const len = Math.min(size, 48 * 1024);
      const fd = fs.openSync(file, "r");
      const buf = Buffer.alloc(len);
      fs.readSync(fd, buf, 0, len, size - len);
      fs.closeSync(fd);
      const lines = buf.toString("utf8").split("\n");
      for (let i = lines.length - 1; i >= 0; i--) {
        let o: any;
        try { o = JSON.parse(lines[i]); } catch { continue; }
        const blocks = o?.type === "assistant" && Array.isArray(o.message?.content) ? o.message.content : [];
        for (let b = blocks.length - 1; b >= 0; b--) {
          const blk = blocks[b];
          if (blk?.type === "tool_use") {
            const i2 = blk.input ?? {};
            const target = i2.file_path?.split?.("/").pop() || i2.description || i2.pattern || i2.query || i2.url || i2.command || "";
            return `${blk.name}${target ? " " + String(target).slice(0, 60) : ""}`;
          }
          if (blk?.type === "text" && blk.text?.trim()) return "writing…";
        }
      }
    } catch {}
    return "starting…";
  }
}
