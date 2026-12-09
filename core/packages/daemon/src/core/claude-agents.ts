/** Claude Code agent feed for the desk screen — the same data Claude Code's own
 *  agent view shows (`claude agents --json --all`): real session titles, kind,
 *  blocked/working/done state, busy/idle/waiting status and what a waiting
 *  agent waits for. Each session's transcript tail adds the line the agent view
 *  prints next to it: the question it asks, the tool it is running, the summary
 *  it ended with, or the API error that stopped it.
 *
 *  Everything is read-only and defensive: the CLI JSON and the transcript JSONL
 *  are internal formats, so a parse failure just drops that field. */
import { strongSecretKinds } from "./journal-mask";

export interface ClaudeAgentInfo {
  sessionId: string;
  /** Short id used by `claude attach <id>` (background sessions). */
  shortId: string | null;
  name: string;
  kind: "interactive" | "background" | string;
  state: "blocked" | "working" | "done" | null;
  status: "busy" | "idle" | "waiting" | null;
  waitingFor: string | null;
  cwd: string;
  pid: number | null;
  startedAt: number | null;
}

export interface TranscriptInfo {
  /** Last write to the transcript — the agent's last sign of life. */
  mtime: number;
  firstUser: string;
  lastUser: string;
  /** Timestamp (ms) of the last user prompt — "working for …" counts from here. */
  lastUserAt: number | null;
  lastAssistant: string;
  /** "Edit main.ts", "Bash npm run build"… — the last tool call. */
  lastTool: string;
  /** Question from AskUserQuestion or a trailing "?" sentence, if the agent asked. */
  question: string;
  /** Last API / rate-limit error, if it is the most recent event. */
  error: string;
  model: string;
  turns: number;
  /** Which event came last in the tail. */
  lastEvent: "user" | "assistant-text" | "tool" | "error" | null;
  /** Real JSONL timestamps, one per action (including separate tools in one message). */
  activity?: number[];
  errors?: number[];
  /** Small labels only; never a second copy of the conversation. Oldest first. */
  feed?: { at: number; text: string }[];
  /** The bounded tail/event limit did not cover the entire activity window. */
  activityTruncated?: boolean;
  /** Latest event is an explicit API connection error; timeouts/limits do not qualify. */
  networkError?: boolean;
  /** Agent's own task list (TodoWrite, or TaskCreate/TaskUpdate) when it has ≥ 2 items; null otherwise (K0-57). */
  tasks?: TranscriptTasks | null;
}

/** Progress of the agent's task list: completed items, all items, the item in progress ("" when none). */
export interface TranscriptTasks { done: number; total: number; current: string }

const TAIL_BYTES = 128 * 1024;
const MAX_TAIL_BYTES = 1024 * 1024;
const HEAD_BYTES = 256 * 1024;
const ACTIVITY_WINDOW_MS = 30 * 60_000;
const MAX_ACTIVITY = 4000;

export interface ClaudeAgentsSourceOptions {
  /** Ścieżka CLI; null = polling wyłączony (np. smoke bez claude); brak = resolveClaudeBin(). */
  bin?: string | null;
}

export class ClaudeAgentsSource {
  private agents: ClaudeAgentInfo[] = [];
  private timer: ReturnType<typeof setInterval> | null = null;
  private running = false;
  private bin: string | null = null;
  private cache = new Map<string, { size: number; mtime: number; info: TranscriptInfo }>();
  private headCache = new Map<string, string>();
  ok = false;
  /** Last successful CLI snapshot, so actions can reject a paused/stale feed. */
  lastSuccessAt = 0;
  /** START udanego przebiegu CLI: migawka nie wie nic o zdarzeniach po tej chwili (krok 11 —
   *  bramka „nie pracuje" bez hooków porównuje ją z ostatnim zapisem transkryptu). */
  lastSnapshotAt = 0;

  constructor(private readonly opts: ClaudeAgentsSourceOptions = {}) {}

  start(intervalMs = 2000) {
    if (this.timer) return;
    this.bin = this.opts.bin !== undefined ? this.opts.bin : resolveClaudeBin();
    this.poll();
    this.timer = setInterval(() => this.poll(), intervalMs);
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    this.cache.clear();
    this.headCache.clear();
  }

  list(): ClaudeAgentInfo[] {
    return this.agents;
  }

  private poll() {
    if (this.running || !this.bin) return;
    this.running = true;
    const startedAt = Date.now();
    const { execFile } = require("child_process");
    const os = require("os");
    execFile(
      this.bin,
      ["agents", "--json", "--all"],
      { timeout: 5000, maxBuffer: 4 * 1024 * 1024, cwd: os.homedir() },
      (err: any, stdout: string) => {
        this.running = false;
        if (err) {
          this.ok = false;
          return;
        }
        try {
          const raw = JSON.parse(stdout);
          if (!Array.isArray(raw)) throw new Error("not an array");
          this.agents = raw.map(parseAgent).filter((a): a is ClaudeAgentInfo => !!a);
          this.ok = true;
          this.lastSuccessAt = Date.now();
          this.lastSnapshotAt = startedAt;
        } catch {
          this.ok = false;
        }
      },
    );
  }

  /** Transcript summary for an agent, cached on (size, mtime). */
  transcript(a: Pick<ClaudeAgentInfo, "sessionId" | "cwd">): TranscriptInfo | null {
    const fs = require("fs");
    const file = transcriptPath(a.cwd, a.sessionId);
    let st: any;
    try {
      st = fs.statSync(file);
    } catch {
      return null;
    }
    const hit = this.cache.get(file);
    if (hit && hit.size === st.size && hit.mtime === st.mtimeMs) return hit.info;
    const info = readTranscript(file, st.size, st.mtimeMs, this.headCache);
    this.cache.set(file, { size: st.size, mtime: st.mtimeMs, info });
    return info;
  }
}

/** Ścieżka CLI claude. `preferred` (np. bins.claude z settings.json demona) wygrywa, gdy istnieje
 *  i jest wykonywalny; inaczej znane miejsca instalacji. Synchroniczne fs — tylko przy starcie. */
export function resolveClaudeBin(preferred?: string | null): string | null {
  const fs = require("fs");
  const path = require("path");
  const os = require("os");
  if (preferred) {
    try {
      fs.accessSync(preferred, fs.constants.X_OK);
      if (fs.statSync(preferred).isFile()) return preferred;
    } catch {}
  }
  const candidates = [
    path.join(os.homedir(), ".local", "bin", "claude"),
    path.join(os.homedir(), ".claude", "local", "claude"),
    "/opt/homebrew/bin/claude",
    "/usr/local/bin/claude",
  ];
  for (const c of candidates) {
    try {
      if (fs.existsSync(c)) return c;
    } catch {}
  }
  return null;
}

function num(v: unknown): number | null {
  const n = typeof v === "string" ? Number(v) : typeof v === "number" ? v : NaN;
  return Number.isFinite(n) ? n : null;
}

function parseAgent(r: any): ClaudeAgentInfo | null {
  if (!r || typeof r.sessionId !== "string") return null;
  return {
    sessionId: r.sessionId,
    shortId: typeof r.id === "string" ? r.id : null,
    name: typeof r.name === "string" ? r.name : "",
    kind: typeof r.kind === "string" ? r.kind : "interactive",
    state: r.state === "blocked" || r.state === "working" || r.state === "done" ? r.state : null,
    status: r.status === "busy" || r.status === "idle" || r.status === "waiting" ? r.status : null,
    waitingFor: typeof r.waitingFor === "string" ? r.waitingFor : null,
    cwd: typeof r.cwd === "string" ? r.cwd : "",
    pid: num(r.pid),
    startedAt: num(r.startedAt),
  };
}

/** ~/.claude/projects/<cwd with non-alphanumerics → "-">/<sessionId>.jsonl */
export function transcriptPath(cwd: string, sessionId: string): string {
  const path = require("path");
  const os = require("os");
  return path.join(os.homedir(), ".claude", "projects", cwd.replace(/[^a-zA-Z0-9]/g, "-"), `${sessionId}.jsonl`);
}

function readSlice(file: string, start: number, len: number): string {
  const fs = require("fs");
  const fd = fs.openSync(file, "r");
  try {
    const buf = Buffer.alloc(len);
    const n = fs.readSync(fd, buf, 0, len, start);
    return buf.subarray(0, n).toString("utf8");
  } finally {
    fs.closeSync(fd);
  }
}

/** Jak readSlice, ale przez fs.promises (ścieżka sędziego — do 600 KB, nie blokuje pętli). */
async function readSliceAsync(file: string, start: number, len: number): Promise<string> {
  const fsp = require("fs/promises") as typeof import("fs/promises");
  const fh = await fsp.open(file, "r");
  try {
    const buf = Buffer.alloc(len);
    const { bytesRead } = await fh.read(buf, 0, len, start);
    return buf.subarray(0, bytesRead).toString("utf8");
  } finally {
    await fh.close();
  }
}

function oneLine(s: string, max = 160): string {
  const t = s.replace(/\s+/g, " ").trim();
  return t.length > max ? t.slice(0, max - 1) + "…" : t;
}

/** A user turn's visible prompt; "" for tool results, reminders and caveats. */
function userPrompt(content: unknown, max = 160): string {
  let text = "";
  if (typeof content === "string") text = content;
  else if (Array.isArray(content)) {
    if (content.some((b: any) => b?.type === "tool_result")) return "";
    text = content.filter((b: any) => b?.type === "text").map((b: any) => b.text ?? "").join(" ");
  }
  const cmd = /<command-name>([^<]+)<\/command-name>[\s\S]*?(?:<command-args>([^<]*)<\/command-args>)?/.exec(text);
  // A bare command (/model, /effort, /clear…) is settings, not a task.
  if (cmd) return cmd[2]?.trim() ? oneLine(`${cmd[1].trim()} ${cmd[2].trim()}`, max) : "";
  if (/^\s*<(local-command|system-reminder|command-message|task-notification)/.test(text)) return "";
  if (/^\s*(Caveat:|Base directory for this skill:)/.test(text)) return "";
  // Dropped files and pasted images are paths, not words — keep only what was typed around them.
  const typed = text.replace(/<[^>]+>/g, " ").replace(/\[Image #\d+\]/g, " ").replace(/(^|\s)(~|\/)[^\s]*\/[^\s]+/g, " ");
  return oneLine(typed, max);
}

function toolLabel(name: string, input: any): string {
  const base = (p: unknown) => (typeof p === "string" ? p.split("/").pop() ?? p : "");
  const i = input ?? {};
  switch (name) {
    case "Bash": return oneLine(`$ ${i.description || i.command || ""}`, 90);
    case "Read": case "Edit": case "Write": case "NotebookEdit": return `${name} ${base(i.file_path || i.notebook_path)}`;
    case "Grep": return oneLine(`Grep ${i.pattern ?? ""}`, 90);
    case "Glob": return oneLine(`Glob ${i.pattern ?? ""}`, 90);
    case "WebFetch": return oneLine(`Fetch ${i.url ?? ""}`, 90);
    case "WebSearch": return oneLine(`Search ${i.query ?? ""}`, 90);
    case "Agent": case "Task": return oneLine(`Agent ${i.description ?? ""}`, 90);
    case "Skill": return oneLine(`/${i.skill ?? i.name ?? "skill"}`, 90);
    case "AskUserQuestion": return "Question for you";
    default: return oneLine(name.replace(/^mcp__([^_]+)__/, "$1 · "), 90);
  }
}

function readTranscript(file: string, size: number, mtime: number, headCache: Map<string, string>): TranscriptInfo {
  const now = Date.now();
  let info = parseTranscriptTail("", mtime, { now });
  try {
    // Grow only when the first slice cannot cover the 30-minute pulse. Work and
    // memory stay bounded even for a huge result or an exceptionally busy agent.
    let bytes = TAIL_BYTES;
    for (;;) {
      const start = Math.max(0, size - bytes);
      let tail = readSlice(file, start, size - start);
      if (start > 0) {
        const boundary = tail.indexOf("\n");
        tail = boundary < 0 ? "" : tail.slice(boundary + 1);
      }
      info = parseTranscriptTail(tail, mtime, { now, truncated: start > 0 });
      if (!info.activityTruncated || start === 0 || bytes >= MAX_TAIL_BYTES) break;
      bytes = Math.min(bytes * 2, MAX_TAIL_BYTES);
    }
  } catch {
    info.activityTruncated = true;
  }
  // First prompt (session topic) from the head, cached per file.
  const cached = headCache.get(file);
  if (cached !== undefined) info.firstUser = cached;
  else {
    let first = "";
    try {
      for (const line of readSlice(file, 0, Math.min(HEAD_BYTES, size)).split("\n")) {
        let o: any;
        try { o = JSON.parse(line); } catch { continue; }
        if (o?.type === "user" && o.message) {
          first = userPrompt(o.message.content);
          if (first) break;
        }
      }
    } catch {}
    // An empty file can later gain its first prompt; do not cache that absence.
    if (first) headCache.set(file, first);
    info.firstUser = first;
  }
  return info;
}

/** Pure bounded-tail parser, also used by fixtures/tests without reading private data. */
export function parseTranscriptTail(
  tail: string,
  mtime: number,
  options: { now?: number; truncated?: boolean; taskTools?: boolean } = {},
): TranscriptInfo {
  const now = options.now ?? Date.now();
  const cutoff = now - ACTIVITY_WINDOW_MS;
  const info: TranscriptInfo = {
    mtime, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "",
    model: "", turns: 0, lastEvent: null, activity: [], errors: [], feed: [], activityTruncated: false, networkError: false,
  };
  const records: any[] = [];
  const seenRecords = new Set<string>();
  let earliest = Infinity;
  for (const line of tail.split("\n")) {
    let o: any;
    try { o = JSON.parse(line); } catch { continue; }
    if (!o || typeof o !== "object") continue;
    if (typeof o.uuid === "string") {
      if (seenRecords.has(o.uuid)) continue;
      seenRecords.add(o.uuid);
    }
    const at = typeof o.timestamp === "string" ? Date.parse(o.timestamp) : NaN;
    if (Number.isFinite(at)) earliest = Math.min(earliest, at);
    records.push(o);
  }
  info.activityTruncated = !!options.truncated && earliest > cutoff;
  const seenTools = new Set<string>();
  const add = (at: number, text: string, error = false) => {
    if (!Number.isFinite(at) || at < cutoff || at > now) return;
    info.activity!.push(at);
    if (error) info.errors!.push(at);
    info.feed!.push({ at, text: oneLine(text, 90) });
  };
  for (const o of records) {
    const msg = o.message;
    if (!msg) continue;
    const at = typeof o.timestamp === "string" ? Date.parse(o.timestamp) : NaN;
    const blocks = Array.isArray(msg.content) ? msg.content : [];
    if (o.type === "assistant") {
      const text = blocks.filter((b: any) => b?.type === "text" && typeof b.text === "string").map((b: any) => b.text).join(" ").trim();
      const isErr = isApiError(o, text);
      if (isErr) add(at, "Błąd API", true);
      else if (text && !/^No response requested\.?$/i.test(text)) add(at, "Odpowiedź agenta");
      for (const b of blocks) {
        if (b?.type !== "tool_use") continue;
        if (typeof b.id === "string") {
          if (seenTools.has(b.id)) continue;
          seenTools.add(b.id);
        }
        add(at, toolLabel(String(b.name ?? "Tool"), b.input));
      }
    } else if (o.type === "user") {
      if (userPrompt(msg.content)) add(at, "Wiadomość użytkownika");
      for (const b of blocks) {
        if (b?.type !== "tool_result") continue;
        const id = typeof b.tool_use_id === "string" ? `result:${b.tool_use_id}` : null;
        if (id && seenTools.has(id)) continue;
        if (id) seenTools.add(id);
        add(at, b.is_error ? "Błąd narzędzia" : "Wynik narzędzia", !!b.is_error);
      }
    }
  }
  info.activity!.sort((a, b) => a - b);
  info.errors!.sort((a, b) => a - b);
  info.feed!.sort((a, b) => a.at - b.at);
  if (info.activity!.length > MAX_ACTIVITY) info.activityTruncated = true;
  info.activity = info.activity!.slice(-MAX_ACTIVITY);
  info.errors = info.errors!.slice(-MAX_ACTIVITY);
  info.feed = info.feed!.slice(-20);

  const resolvedTools = new Set<string>();
  let laterUserPrompt = false;
  let questionAt = -1, textAt = -1;
  for (let idx = records.length - 1; idx >= 0; idx--) {
    const o = records[idx];
    const msg = o.message;
    if (o.type === "assistant" && msg) {
      if (!info.model && typeof msg.model === "string" && msg.model !== "<synthetic>") info.model = msg.model;
      const blocks = Array.isArray(msg.content) ? msg.content : [];
      let text = blocks.filter((b: any) => b?.type === "text").map((b: any) => b.text ?? "").join(" ").trim();
      if (/^No response requested\.?$/i.test(text)) text = "";
      const isErr = isApiError(o, text);
      if (isErr && !info.error) {
        info.error = oneLine(text || "API error", 120);
        if (!info.lastEvent) {
          info.lastEvent = "error";
          info.networkError = isConnectionError(text);
        }
        continue;
      }
      for (let b = blocks.length - 1; b >= 0; b--) {
        const blk = blocks[b];
        if (blk?.type === "tool_use") {
          if (!info.lastTool) info.lastTool = toolLabel(String(blk.name ?? ""), blk.input);
          if (!info.lastEvent) info.lastEvent = "tool";
          if (blk.name === "AskUserQuestion" && questionAt < 0 && !laterUserPrompt
            && typeof blk.id === "string" && !resolvedTools.has(blk.id)) {
            const q = blk.input?.questions?.[0]?.question;
            if (typeof q === "string") { info.question = oneLine(q); questionAt = idx; }
          }
        }
      }
      if (text && !info.lastAssistant) {
        info.lastAssistant = oneLine(text.split(/\n/).find((l: string) => l.trim()) ?? text, 200);
        textAt = idx;
        if (!info.lastEvent) info.lastEvent = "assistant-text";
      }
    } else if (o.type === "user" && msg) {
      const blocks = Array.isArray(msg.content) ? msg.content : [];
      for (const b of blocks) {
        if (b?.type !== "tool_result") continue;
        if (typeof b.tool_use_id === "string") resolvedTools.add(b.tool_use_id);
        // A newer result means an older API error no longer describes the state.
        if (!info.lastEvent) info.lastEvent = "tool";
      }
      const p = userPrompt(msg.content);
      if (p) {
        laterUserPrompt = true;
        info.firstUser = p;
        info.turns++;
        if (!info.lastUser) {
          info.lastUser = p;
          const ts = Date.parse(o.timestamp ?? "");
          info.lastUserAt = Number.isFinite(ts) ? ts : null;
        }
        if (!info.lastEvent) info.lastEvent = "user";
      }
    }
  }
  // A trailing question in the final answer counts as "asked you".
  if (!info.question && textAt >= 0 && /\?\s*$/.test(info.lastAssistant) && info.lastEvent === "assistant-text") {
    info.question = info.lastAssistant;
  }
  info.tasks = parseTaskList(records, options.taskTools !== false);
  return info;
}

const TASK_STATUSES = new Set(["pending", "in_progress", "completed"]);

/** The agent's task list from the transcript tail (K0-57; hooks do not carry tool input, so the tail is the source).
 *  TodoWrite carries the whole list in every call: the newest call wins. TaskCreate/TaskUpdate (newer Claude Code)
 *  build the list call by call: a create adds an item (id from its result "Task #N created", else the next number),
 *  an update changes its status ("deleted" removes it). An update for an item the tail never created means the list
 *  started before the tail — then nothing is shown rather than a wrong count. Fewer than 2 items = null. */
export function parseTaskList(records: any[], taskTools = true): TranscriptTasks | null {
  let todoAt = -1;
  let todos: any[] | null = null;
  for (let i = records.length - 1; i >= 0 && todoAt < 0; i--) {
    const o = records[i];
    if (o?.type !== "assistant" || !Array.isArray(o.message?.content)) continue;
    for (let b = o.message.content.length - 1; b >= 0; b--) {
      const blk = o.message.content[b];
      if (blk?.type === "tool_use" && blk.name === "TodoWrite" && Array.isArray(blk.input?.todos)) { todoAt = i; todos = blk.input.todos; break; }
    }
  }
  type Item = { status: string; label: string };
  let items: Item[] | null = null;
  let taskAt = -1;
  if (taskTools) {
    const created = new Map<string, Item>();
    const order: string[] = [];
    const resultIds = new Map<string, string>();
    for (const o of records) {
      if (o?.type !== "user" || !Array.isArray(o.message?.content)) continue;
      for (const b of o.message.content) {
        if (b?.type !== "tool_result" || typeof b.tool_use_id !== "string") continue;
        const text = typeof b.content === "string" ? b.content
          : Array.isArray(b.content) ? b.content.map((x: any) => (typeof x?.text === "string" ? x.text : "")).join(" ") : "";
        const m = /Task #(\d+)\b/.exec(text);
        if (m) resultIds.set(b.tool_use_id, m[1]);
      }
    }
    let next = 1;
    let broken = false;
    records.forEach((o, i) => {
      if (broken || o?.type !== "assistant" || !Array.isArray(o.message?.content)) return;
      for (const blk of o.message.content) {
        if (blk?.type !== "tool_use" || !blk.input || typeof blk.input !== "object") continue;
        if (blk.name === "TaskCreate") {
          const id = (typeof blk.id === "string" && resultIds.get(blk.id)) || String(next);
          next = Math.max(next, Number(id) + 1 || next + 1);
          const label = [blk.input.activeForm, blk.input.subject, blk.input.content, blk.input.title].find((v) => typeof v === "string" && v.trim()) ?? "";
          if (!created.has(id)) order.push(id);
          created.set(id, { status: "pending", label: String(label) });
          taskAt = i;
        } else if (blk.name === "TaskUpdate") {
          const id = blk.input.taskId ?? blk.input.id;
          const key = typeof id === "number" ? String(id) : typeof id === "string" ? id.replace(/^#/, "") : null;
          const item = key ? created.get(key) : undefined;
          if (!key || !item) { broken = true; return; }
          if (blk.input.status === "deleted") { created.delete(key); order.splice(order.indexOf(key), 1); }
          else if (TASK_STATUSES.has(blk.input.status)) item.status = blk.input.status;
          if (typeof blk.input.activeForm === "string" && blk.input.activeForm.trim()) item.label = blk.input.activeForm;
          taskAt = i;
        }
      }
    });
    if (!broken && order.length) items = order.map((id) => created.get(id)!);
    else if (broken) { items = null; taskAt = -1; }
  }
  // Whichever list was written last describes the agent now.
  if (todos && todoAt >= taskAt) {
    items = todos.filter((t) => t && typeof t === "object" && TASK_STATUSES.has(t.status))
      .map((t) => ({ status: t.status as string, label: String([t.activeForm, t.content].find((v) => typeof v === "string" && v.trim()) ?? "") }));
  }
  if (!items || items.length < 2) return null;
  const current = items.find((t) => t.status === "in_progress");
  return { done: items.filter((t) => t.status === "completed").length, total: items.length, current: current ? oneLine(current.label, 80) : "" };
}

function isApiError(record: any, text: string): boolean {
  return record.isApiErrorMessage === true || /^(?:API Error|rate.?limit|usage limit|overloaded)/i.test(text);
}

function isConnectionError(text: string): boolean {
  if (/rate.?limit|usage limit|\b429\b/i.test(text)) return false;
  // A timeout alone says nothing about internet reachability. Keep this label
  // specific to explicit transport/DNS failures, never an inactivity guess.
  return /\b(?:ECONNRESET|ECONNREFUSED|ENOTFOUND|EAI_AGAIN|ENETUNREACH|EHOSTUNREACH|ENETDOWN)\b|\b(?:network(?: connection)? (?:error|unreachable|unavailable|failed)|connection (?:error|refused|reset|failed|closed)|internet (?:connection )?(?:lost|unavailable)|dns (?:lookup )?(?:failed|failure|error)|unable to connect|could not connect|failed to connect)\b/i.test(text);
}

/** The conversation the way the supervisor reads it: the first prompt, then the
 *  newest prompts, replies, tool calls (runs of the same tool folded) and tool
 *  errors that fit in maxChars. Timestamps are HH:MM UTC from the transcript. */
export async function condenseTranscript(cwd: string, sessionId: string, maxChars = 14000): Promise<string> {
  const fsp = require("fs/promises") as typeof import("fs/promises");
  const file = transcriptPath(cwd, sessionId);
  let size = 0;
  try { size = (await fsp.stat(file)).size; } catch { return ""; }
  const start = Math.max(0, size - 600 * 1024);
  let text = "";
  try { text = await readSliceAsync(file, start, size - start); } catch { return ""; }
  if (start > 0) text = text.slice(text.indexOf("\n") + 1);
  const out: string[] = [];
  let fold: { verb: string; n: number; idx: number } | null = null;
  const push = (line: string) => { out.push(line); fold = null; };
  for (const line of text.split("\n")) {
    if (!line) continue;
    let o: any;
    try { o = JSON.parse(line); } catch { continue; }
    const msg = o.message;
    if (!msg) continue;
    const ts = typeof o.timestamp === "string" ? o.timestamp.slice(11, 16) + " " : "";
    const blocks = Array.isArray(msg.content) ? msg.content : [];
    if (o.type === "user") {
      for (const b of blocks) {
        if (b?.type !== "tool_result" || !b.is_error) continue;
        const c = typeof b.content === "string" ? b.content
          : Array.isArray(b.content) ? b.content.map((x: any) => x?.text ?? "").join(" ") : "";
        push(`${ts}TOOL ERROR: ${oneLine(c, 240)}`);
      }
      const p = userPrompt(msg.content, 700);
      if (p) push(`${ts}USER: ${p}`);
    } else if (o.type === "assistant") {
      for (const b of blocks) {
        if (b?.type === "text" && String(b.text ?? "").trim()) {
          const t = String(b.text);
          if (/^No response requested\.?$/i.test(t.trim())) continue;
          push(`${ts}${o.isApiErrorMessage ? "API ERROR" : "AGENT"}: ${oneLine(t, 600)}`);
        } else if (b?.type === "tool_use") {
          const label = toolLabel(String(b.name ?? ""), b.input);
          const verb = String(b.name ?? "");
          const f = fold as { verb: string; n: number; idx: number } | null;
          if (f && f.verb === verb) {
            f.n++;
            out[f.idx] = `${ts}TOOL ×${f.n}: ${label}`;
          } else {
            out.push(`${ts}TOOL: ${label}`);
            fold = { verb, n: 1, idx: out.length - 1 };
          }
        }
      }
    }
  }
  let first = "";
  try {
    for (const line of (await readSliceAsync(file, 0, Math.min(HEAD_BYTES, size))).split("\n")) {
      let o: any;
      try { o = JSON.parse(line); } catch { continue; }
      if (o.type === "user" && o.message) {
        first = userPrompt(o.message.content, 500);
        if (first) break;
      }
    }
  } catch {}
  const kept: string[] = [];
  let used = first.length + 40;
  for (let i = out.length - 1; i >= 0; i--) {
    used += out[i].length + 1;
    if (used > maxChars) break;
    kept.push(out[i]);
  }
  kept.reverse();
  const skipped = out.length - kept.length;
  return [
    first ? `FIRST PROMPT: ${first}` : "",
    skipped > 0 ? `… ${skipped} earlier events omitted …` : "",
    ...kept,
  ].filter(Boolean).join("\n");
}

/** Miejsce, do którego czytanie przyrostowe doszło: i-węzeł pliku sesji i bajt za ostatnią pełną linią. */
export interface TranscriptCursor { ino: number; offset: number }

/** Przyrost rozmowy od kursora, w formie, w jakiej czyta go Glauka (karta agenta), plus fakty wyczytane kodem. */
export interface TranscriptIncrement {
  /** Skrócona rozmowa od kursora (najnowsze zdarzenia w `maxChars`); wyniki narzędzi tylko jako błędy ≤ 240 znaków. */
  text: string;
  /** Długość `text` bez linii nagłówka (do progu lekkiego wywołania). */
  chars: number;
  /** Przeczytany zakres bajtów `[from, to)`; `to` = bajt za ostatnią pełną linią. */
  from: number;
  to: number;
  ino: number;
  /** Czytanie od ogona: pierwsze, plik ucięty, inny i-węzeł albo przyrost dłuższy niż okno. */
  reset: boolean;
  /** Pierwszy prompt sesji (tylko przy `reset`). */
  firstPrompt: string;
  /** Prompty człowieka w przyroście. */
  prompts: number;
  /** Ścieżki z Edit/Write/NotebookEdit (bezwzględne, jak w transkrypcie), od najnowszej. */
  files: string[];
  /** Skróty commitów z wyników `git commit` (`[gałąź abc1234] …`), od najnowszego. */
  commits: string[];
  /** Adresy http(s) z odpowiedzi agenta, bez zapytania i fragmentu, od najnowszego. */
  links: string[];
  /** Model z ostatniej odpowiedzi agenta. */
  model: string;
  /** Teksty promptów człowieka (do rozpoznania języka rozmowy). */
  userText: string;
  /** Silny sekret w pełnej treści przyrostu (prompty, odpowiedzi, błędy i wejścia narzędzi, pierwszy prompt) przed
   *  skróceniem: także w zdarzeniu, które nie zmieściło się w `text`, albo w części uciętej. */
  secret: boolean;
}

/** Okno czytania przyrostu: dłuższy przyrost czytamy od ogona tego okna (jak dawny skracacz). */
export const INCREMENT_WINDOW_BYTES = 600 * 1024;

/** Kursor nie pasuje do pliku (inny i-węzeł albo plik krótszy niż kursor) → czytanie od ogona. */
export function cursorValid(c: TranscriptCursor | null | undefined, st: { ino: number; size: number }): c is TranscriptCursor {
  return !!c && Number.isSafeInteger(c.offset) && c.offset >= 0 && c.ino === st.ino && c.offset <= st.size;
}

/** Czytanie przyrostowe pliku sesji Claude Code od `cursor` (karta agenta). Tylko pełne linie: niedokończona ostatnia
 *  linia zostaje na następny raz. Pierwsze czytanie, plik ucięty, inny i-węzeł albo przyrost dłuższy niż okno = od ogona
 *  okna (`reset`). Nie ładuje więcej niż `INCREMENT_WINDOW_BYTES`. null = pliku nie da się przeczytać. */
export async function readTranscriptIncrement(file: string, cursor: TranscriptCursor | null, maxChars = 8000,
  opts: { secrets?: boolean } = {}): Promise<TranscriptIncrement | null> {
  const scanSecrets = opts.secrets !== false;
  const fsp = require("fs/promises") as typeof import("fs/promises");
  let fh: import("fs/promises").FileHandle;
  try { fh = await fsp.open(file, "r"); } catch { return null; }
  try {
    const st = await fh.stat();
    if (!st.isFile()) return null;
    const size = st.size;
    const ino = Number(st.ino);
    let reset = !cursorValid(cursor, { ino, size });
    let from = reset ? Math.max(0, size - INCREMENT_WINDOW_BYTES) : cursor!.offset;
    if (!reset && size - from > INCREMENT_WINDOW_BYTES) { reset = true; from = size - INCREMENT_WINDOW_BYTES; }
    const len = size - from;
    const buf = Buffer.alloc(len);
    let got = 0;
    while (got < len) {
      const { bytesRead } = await fh.read(buf, got, len - got, from + got);
      if (bytesRead <= 0) break;
      got += bytesRead;
    }
    let body = buf.subarray(0, got);
    // Od środka pliku: pierwsza (ucięta) linia odpada.
    let skip = 0;
    if (reset && from > 0) { const nl = body.indexOf(0x0a); skip = nl < 0 ? body.length : nl + 1; }
    const lastNl = body.lastIndexOf(0x0a);
    const end = lastNl < skip ? skip : lastNl + 1;
    const to = from + end;
    body = body.subarray(skip, end);
    const inc = condenseLines(body.toString("utf8"), maxChars, scanSecrets);
    let firstPrompt = "";
    if (reset) {
      try {
        const head = Buffer.alloc(Math.min(HEAD_BYTES, size));
        const { bytesRead } = await fh.read(head, 0, head.length, 0);
        for (const line of head.subarray(0, bytesRead).toString("utf8").split("\n")) {
          let o: any;
          try { o = JSON.parse(line); } catch { continue; }
          if (o?.type === "user" && o.message) {
            firstPrompt = userPrompt(o.message.content, 500);
            if (firstPrompt) { if (scanSecrets && hasStrongSecret(rawUserText(o.message.content))) inc.secret = true; break; }
          }
        }
      } catch { /* bez pierwszego promptu */ }
    }
    return { ...inc, from: reset && from > 0 ? from + skip : from, to, ino, reset, firstPrompt };
  } catch { return null; }
  finally { await fh.close().catch(() => undefined); }
}

const COMMIT_RE = /^\[[^\]\s]+(?: \([^)]*\))? ([0-9a-f]{7,12})\]/m;
const URL_RE = /\bhttps?:\/\/[^\s<>"'`)\]]+/g;

function hasStrongSecret(text: string): boolean { return !!text && strongSecretKinds(text).length > 0; }

/** Cały tekst wiadomości człowieka (bez skracania), do szukania sekretów. */
function rawUserText(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content.filter((b: any) => b?.type === "text").map((b: any) => String(b.text ?? "")).join("\n");
}

/** Pola wejścia narzędzia, z których powstaje etykieta narzędzia w skrócie (pełne, bez skracania). */
function toolInputText(input: any): string {
  if (!input || typeof input !== "object") return "";
  return ["command", "description", "pattern", "url", "query", "skill", "name"]
    .map((k) => (typeof input[k] === "string" ? input[k] : "")).filter(Boolean).join("\n");
}

/** Linie JSONL → skrót jak `condenseTranscript` (bez pierwszego promptu) + fakty z kodu. Silny sekret szukany w
 *  pełnych tekstach przed skróceniem (`scanSecrets`). */
function condenseLines(text: string, maxChars: number, scanSecrets = true): Omit<TranscriptIncrement, "from" | "to" | "ino" | "reset" | "firstPrompt"> {
  let secret = false;
  const scan = (t: string) => { if (scanSecrets && !secret && hasStrongSecret(t)) secret = true; };
  const out: string[] = [];
  const files: string[] = [], commits: string[] = [], links: string[] = [], users: string[] = [];
  let prompts = 0, model = "";
  let fold: { verb: string; n: number; idx: number } | null = null;
  const push = (line: string) => { out.push(line); fold = null; };
  const addUniq = (arr: string[], v: string, max: number) => { const i = arr.indexOf(v); if (i >= 0) arr.splice(i, 1); arr.unshift(v); if (arr.length > max) arr.length = max; };
  const seen = new Set<string>();
  for (const line of text.split("\n")) {
    if (!line) continue;
    let o: any;
    try { o = JSON.parse(line); } catch { continue; }
    if (!o || typeof o !== "object") continue;
    if (typeof o.uuid === "string") { if (seen.has(o.uuid)) continue; seen.add(o.uuid); }
    // Podagenci (sidechain) liczą się jako ta sama sesja, ale ich rozmowa nie jest rozmową człowieka z agentem.
    if (o.isSidechain === true) continue;
    const msg = o.message;
    if (!msg) continue;
    const ts = typeof o.timestamp === "string" ? o.timestamp.slice(11, 16) + " " : "";
    const blocks = Array.isArray(msg.content) ? msg.content : [];
    if (o.type === "user") {
      for (const b of blocks) {
        if (b?.type !== "tool_result") continue;
        const c = typeof b.content === "string" ? b.content
          : Array.isArray(b.content) ? b.content.map((x: any) => (typeof x?.text === "string" ? x.text : "")).join(" ") : "";
        if (b.is_error) { scan(c); push(`${ts}TOOL ERROR: ${oneLine(c, 240)}`); continue; }
        const m = COMMIT_RE.exec(c.slice(0, 400));
        if (m) addUniq(commits, m[1], 8);
      }
      const p = userPrompt(msg.content, 700);
      if (p) { scan(rawUserText(msg.content)); push(`${ts}USER: ${p}`); prompts++; users.push(p); }
    } else if (o.type === "assistant") {
      if (typeof msg.model === "string" && msg.model !== "<synthetic>") model = msg.model;
      for (const b of blocks) {
        if (b?.type === "text" && String(b.text ?? "").trim()) {
          const t = String(b.text);
          if (/^No response requested\.?$/i.test(t.trim())) continue;
          scan(t);
          push(`${ts}${o.isApiErrorMessage ? "API ERROR" : "AGENT"}: ${oneLine(t, 600)}`);
          for (const u of t.match(URL_RE) ?? []) addUniq(links, u.replace(/[?#].*$/, "").replace(/[.,;:]+$/, "").slice(0, 200), 5);
        } else if (b?.type === "tool_use") {
          const name = String(b.name ?? "");
          if ((name === "Edit" || name === "Write" || name === "NotebookEdit" || name === "MultiEdit") && b.input) {
            const fp = b.input.file_path ?? b.input.notebook_path;
            if (typeof fp === "string" && fp) addUniq(files, fp, 40);
          }
          scan(toolInputText(b.input));
          const label = toolLabel(name, b.input);
          const f = fold as { verb: string; n: number; idx: number } | null;
          if (f && f.verb === name) { f.n++; out[f.idx] = `${ts}TOOL ×${f.n}: ${label}`; }
          else { out.push(`${ts}TOOL: ${label}`); fold = { verb: name, n: 1, idx: out.length - 1 }; }
        }
      }
    }
  }
  const kept: string[] = [];
  let used = 0;
  for (let i = out.length - 1; i >= 0; i--) {
    if (used + out[i].length + 1 > maxChars) break;
    used += out[i].length + 1;
    kept.push(out[i]);
  }
  kept.reverse();
  const skipped = out.length - kept.length;
  const body = kept.join("\n");
  return {
    text: (skipped > 0 ? `… ${skipped} earlier events omitted …\n` : "") + body,
    chars: body.length, prompts, files, commits, links, model, userText: users.join("\n").slice(-2000), secret,
  };
}

/** Prompty człowieka zapisane po `offset` (stan „N turns behind” karty). Najwyżej okno ogona; null = brak pliku. */
export async function promptsSince(file: string, cursor: TranscriptCursor | null): Promise<number | null> {
  const inc = await readTranscriptIncrement(file, cursor, 0, { secrets: false });
  return inc ? inc.prompts : null;
}

/** `promptsSince` z pamięcią według pliku sesji (i-węzeł, rozmiar, czas zmiany) i kursora karty: widok karty pyta co
 *  kilka sekund, a niezmieniony plik nie jest czytany ponownie. `reads` = odczyty pliku (testy). */
export class PromptsSinceCache {
  private memo = new Map<string, { key: string; n: number | null }>();
  reads = 0;
  /** `count`: liczenie tur w pliku innego rodzaju (sesja Codexa); domyślnie `promptsSince` dla Claude Code. */
  constructor(private readonly max = 64,
    private readonly count: (file: string, cursor: TranscriptCursor | null) => Promise<number | null> = promptsSince) {}

  async get(file: string, cursor: TranscriptCursor | null): Promise<number | null> {
    const fsp = require("fs/promises") as typeof import("fs/promises");
    let st: import("fs").Stats;
    try { st = await fsp.stat(file); } catch { this.memo.delete(file); return null; }
    const key = `${st.ino}:${st.size}:${st.mtimeMs}:${cursor ? `${cursor.ino}:${cursor.offset}` : "-"}`;
    const hit = this.memo.get(file);
    if (hit && hit.key === key) return hit.n;
    this.reads++;
    const n = await this.count(file, cursor);
    this.memo.delete(file);
    this.memo.set(file, { key, n });
    if (this.memo.size > this.max) { const oldest = this.memo.keys().next().value; if (oldest !== undefined) this.memo.delete(oldest); }
    return n;
  }
}
