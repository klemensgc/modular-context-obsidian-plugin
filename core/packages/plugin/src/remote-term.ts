/** External tab (Multiplayer "Your Macs"): an agent on another Mac of the same person, opened in the ordinary terminal
 *  view of the panel. No new UI: the terminal gets a stand-in process (`RemotePty`) whose "output" is the state of the
 *  remote agent and, after a prompt, the steps of that prompt (agent text and tool names, never tool results) and the
 *  answer. Everything goes through the existing local Multiplayer routes of the service (`/api/multiplayer/own*`,
 *  `outbox/*`), which are human-only; this file adds no route and no exception.
 *
 *  Kept free of `obsidian` imports so it can be tested with `node --test` and driven from the two-instance trial. */
import { EventEmitter } from "events";

export interface MpResult { status: number; json: any }
/** Local Multiplayer routes, paths relative to `/api/multiplayer/`. `null` = the service did not answer. */
export interface MpHttp {
  get(path: string, timeoutMs?: number): Promise<MpResult | null>;
  post(path: string, body: unknown): Promise<MpResult | null>;
}

export interface RemoteAgent {
  macId: string;
  macName: string;
  sid: string;
  name: string;
  project: string | null;
  agent: "claude" | "codex";
  state: "idle" | "working";
  pending: boolean;
  canTake: boolean;
  /** One sentence about the agent, when the other Mac sends it (optional field). */
  line: string | null;
}
/** `gone`: the pair is not active any more or the other Mac took the role back (open terminals of it get closed). */
export interface RemoteMac { peerId: string; name: string; agents: RemoteAgent[]; note: string | null; gone?: boolean }
export interface ExternalList { enabled: boolean; macs: RemoteMac[] }

const PREFIX = "/api/multiplayer/";

/** Adapter over the plugin's `dockHttp` (X-MC-Dock: 1, no Origin). */
export function mpHttpOver(dock: { get(port: number, path: string, timeoutMs?: number): Promise<MpResult | null>; post(port: number, path: string, body: unknown, timeoutMs?: number): Promise<MpResult | null> }, port: () => number): MpHttp {
  return {
    get: (path, timeoutMs = 3000) => dock.get(port(), PREFIX + path, timeoutMs),
    post: (path, body) => dock.post(port(), PREFIX + path, body, 8000),
  };
}

// ── text from the network → xterm ──

/** Control characters (C0 except tab/newline, DEL, C1, ESC) and bidi overrides are dropped; newlines become CRLF. */
export function cleanRemote(text: unknown, max = 20_000): string {
  if (typeof text !== "string") return "";
  return text.slice(0, max)
    .replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f‎‏‪-‮⁦-⁩]/g, "")
    .replace(/\n/g, "\r\n");
}
const oneLine = (t: unknown, max: number) => cleanRemote(t, max).replace(/\r\n/g, " ").trim();

const dim = (s: string) => `\x1b[2m${s}\x1b[22m`;
const NL = "\r\n";
export const PROMPT = `${dim("›")} `;

export function headerLine(a: RemoteAgent): string {
  const where = [a.macName, a.project ?? a.name, a.pending ? "needs approval" : a.state].map((x) => oneLine(x, 80)).filter(Boolean).join(" · ");
  const head = dim(where) + NL;
  return a.line ? head + oneLine(a.line, 120) + NL : head;
}

/** One live event (kinds of the service: say, tool, tool-end, state). */
export function formatEvent(ev: { kind?: unknown; text?: unknown; ok?: unknown }): string {
  if (ev.kind === "say") { const t = cleanRemote(ev.text).trimEnd(); return t ? t + NL : ""; }
  if (ev.kind === "tool") return (ev.ok === false ? `\x1b[2;31m  ↳ ${oneLine(ev.text, 80)}\x1b[22;39m` : dim(`  ↳ ${oneLine(ev.text, 80)}`)) + NL;
  if (ev.kind === "tool-end") return ev.ok === false ? `\x1b[2;31m  ✗ ${oneLine(ev.text, 80)}\x1b[22;39m${NL}` : "";
  if (ev.kind === "state") {
    const s = oneLine(ev.text, 40);
    if (s === "working" || s === "ended") return "";
    return dim(`· ${s === "sharing-stopped" ? "the other Mac stopped sharing the steps" : s === "limit" ? "step limit reached; the answer still comes" : s}`) + NL;
  }
  return "";
}

/** Status lines for refusals and errors of the local routes. */
export function errorLine(r: MpResult | null, mac: string): string {
  if (!r) return "the modularOS service is not answering";
  const code = String(r.json?.error ?? "");
  if (r.status === 404 && (code === "not found" || !code)) return "Multiplayer is off on this Mac";
  if (code === "agent-caller") return "this Obsidian was started from an agent shell; reopen it from the Dock";
  if (code === "peer-unknown") return "the service could not tell who is asking; reopen Obsidian from the Dock";
  if (r.status === 502 || code === "unreachable") return `${mac} is offline (asleep?)`;
  if (code === "own-off" || code === "not-own-mac" || r.status === 403) return `${mac} no longer takes prompts from here`;
  if (code === "not-active" || code === "unknown-peer") return `${mac} is not paired any more`;
  if (code === "preview-expired") return "the preview expired; press Enter again";
  return `refused (${oneLine(code || String(r.status), 40)})`;
}

/** Refusals after which a terminal of that Mac can never send again (role taken back, pair removed, key changed, off). */
export function isRevoked(r: MpResult | null): boolean {
  if (!r) return false;
  const code = String(r.json?.error ?? "");
  if (r.status === 404 && (code === "not found" || !code)) return true;
  return ["own-off", "not-own-mac", "not-active", "unknown-peer", "own-needs-stage-2"].includes(code);
}

/** Keys of open remote terminals that must be closed after a fresh list (Multiplayer off, Mac gone or revoked). */
export function staleRemoteKeys(list: ExternalList, keys: Iterable<string>): string[] {
  const live = new Map(list.macs.map((m) => [m.peerId, m]));
  return [...keys].filter((k) => {
    if (!list.enabled) return true;
    const m = live.get(k.slice(0, k.indexOf("/")));
    return !m || m.gone === true;
  });
}

// ── how the External tab shows the list (same sections and chip as a local tab) ──

/** Remote agents split like local cards: needs approval → Waiting, working → Working, the rest → Standby. */
export function externalBuckets(list: ExternalList): { standby: RemoteAgent[]; working: RemoteAgent[]; waiting: RemoteAgent[] } {
  const out = { standby: [] as RemoteAgent[], working: [] as RemoteAgent[], waiting: [] as RemoteAgent[] };
  if (!list.enabled) return out;
  for (const m of list.macs) for (const a of m.agents) {
    if (a.pending) out.waiting.push(a);
    else if (a.state === "working") out.working.push(a);
    else out.standby.push(a);
  }
  return out;
}

/** Dot on the External chip: some remote agent waits for approval (same rule as a local tab with a waiting session). */
export function externalHasWaiting(list: ExternalList): boolean {
  return externalBuckets(list).waiting.length > 0;
}

/** Card and terminal name: agent and its Mac (there are no per-Mac headers in the list). */
export function externalCardName(a: RemoteAgent): string {
  return `${a.name} · ${a.macName}`;
}

/** Reasons of Macs without cards (asleep, role taken back, no agents) for the External chip's tooltip; null = none. */
export function externalNote(list: ExternalList): string | null {
  if (!list.enabled) return null;
  const lines = list.macs.filter((m) => m.note && !m.agents.length)
    .map((m) => (m.note!.startsWith(m.name) ? m.note! : `${m.name}: ${m.note}`));
  return lines.length ? lines.join("\n") : null;
}

// ── list of remote agents (on opening External and on Refresh) ──

function agentOf(mac: { peerId: string; name: string }, v: any): RemoteAgent | null {
  if (!v || typeof v.sid !== "string") return null;
  return { macId: mac.peerId, macName: mac.name, sid: v.sid, name: oneLine(v.name, 80) || "agent", project: typeof v.project === "string" ? oneLine(v.project, 80) : null,
    agent: v.agent === "codex" ? "codex" : "claude", state: v.state === "working" ? "working" : "idle", pending: v.pending === true, canTake: v.canTake === true,
    line: typeof v.line === "string" && v.line.trim() ? oneLine(v.line, 120) : null };
}

/** `enabled: false` = no External entry at all (Multiplayer off, built-in board mode, no service, no own Mac). */
export async function loadExternal(http: MpHttp): Promise<ExternalList> {
  const st = await http.get("status");
  if (!st || st.status !== 200 || st.json?.enabled !== true) return { enabled: false, macs: [] };
  const own = await http.get("own");
  const rows: any[] = own?.status === 200 && Array.isArray(own.json?.macs) ? own.json.macs : [];
  if (!rows.length) return { enabled: false, macs: [] };
  const macs: RemoteMac[] = [];
  for (const m of rows.slice(0, 16)) {
    if (!m || typeof m.peerId !== "string") continue;
    const mac = { peerId: m.peerId, name: oneLine(m.displayName, 40) || "Mac" };
    if (m.state !== "active") { macs.push({ ...mac, agents: [], note: `${mac.name} is not paired any more`, gone: true }); continue; }
    const r = await http.get(`own/${encodeURIComponent(m.peerId)}/agents`, 8000);
    if (r?.status === 200 && Array.isArray(r.json?.agents)) {
      const agents = r.json.agents.map((v: unknown) => agentOf(mac, v)).filter((x: RemoteAgent | null): x is RemoteAgent => x !== null);
      macs.push({ ...mac, agents, note: agents.length ? null : "no agents" });
    } else macs.push({ ...mac, agents: [], note: errorLine(r, mac.name), gone: isRevoked(r) || (r?.status === 403 && !["agent-caller", "peer-unknown"].includes(String(r.json?.error ?? ""))) });
  }
  return { enabled: true, macs };
}

// ── line editing (xterm sends raw keys; there is no shell on this side) ──

export type EditAction = { t: "echo"; s: string } | { t: "submit"; text: string } | { t: "cancel" };

export class LineEditor {
  buf = "";
  constructor(private readonly max = 4000) {}

  feed(data: string): EditAction[] {
    const out: EditAction[] = [];
    if (data === "\x1b") return [{ t: "cancel" }]; // Esc key on its own = Stop turn
    let i = 0;
    const add = (s: string) => {
      const room = this.max - this.buf.length;
      if (room <= 0) return;
      const part = s.slice(0, room);
      this.buf += part;
      out.push({ t: "echo", s: part });
    };
    while (i < data.length) {
      if (data.startsWith("\x1b[200~", i)) { // bracketed paste
        const end = data.indexOf("\x1b[201~", i + 6);
        const body = data.slice(i + 6, end < 0 ? data.length : end);
        add(body.replace(/[\r\n]+/g, " ").replace(/[\u0000-\u001f\u007f-\u009f]/g, ""));
        i = end < 0 ? data.length : end + 6;
        continue;
      }
      const c = data[i];
      if (c === "\x1b") { // other sequences (arrows, focus, OSC resize): skipped
        const n = data[i + 1];
        if (n === "[") { let j = i + 2; while (j < data.length && !/[@-~]/.test(data[j])) j++; i = j + 1; }
        else if (n === "]") { const bel = data.indexOf("\x07", i); const st = data.indexOf("\x1b\\", i); const e = [bel, st].filter((x) => x >= 0); i = e.length ? Math.min(...e) + (Math.min(...e) === st ? 2 : 1) : data.length; }
        else if (n === "O") i += 3;
        else i += 2;
        continue;
      }
      if (c === "\r" || c === "\n") { out.push({ t: "submit", text: this.buf }); this.buf = ""; i++; continue; }
      if (c === "\x7f" || c === "\b") {
        if (this.buf) { const ch = Array.from(this.buf).pop()!; this.buf = this.buf.slice(0, -ch.length); out.push({ t: "echo", s: "\b \b" }); }
        i++; continue;
      }
      if (c === "\x03") { out.push({ t: "cancel" }); i++; continue; }
      if (c === "\x15") { if (this.buf) out.push({ t: "echo", s: "\b \b".repeat(Array.from(this.buf).length) }); this.buf = ""; i++; continue; }
      if (c < " ") { i++; continue; }
      add(c);
      i++;
    }
    return out;
  }
}

// ── one remote agent in a terminal ──

const OUT_TERMINAL = new Set(["answered", "declined", "expired", "failed", "canceled"]);
const LIVE_DONE = new Set(["ended", "limit", "stopped", "unavailable"]);

export interface DriverOpts { waitS?: number; gapMs?: number; textMax?: number }

export class RemoteDriver {
  readonly editor: LineEditor;
  taskId: string | null = null;
  private closed = false;
  private after = 0;
  private lastSide = "";
  private stopShown = false;
  /** Set on the first Enter, before any request: one prompt at a time even while preview and send are still on the way. */
  private reserved = false;
  /** Preview with masked values waiting for a second Enter (the person sees the masked text first); `hash` is the
   *  preview's `confirm`, which the service requires as the proof of that second consent. */
  private confirm: { token: string; hash: string | null } | null = null;
  private readonly waitS: number;
  private readonly gapMs: number;
  /** Resolves when the current prompt finished (tests). */
  done: Promise<void> = Promise.resolve();

  constructor(private readonly http: MpHttp, public agent: RemoteAgent, private readonly write: (s: string) => void, opts: DriverOpts = {}) {
    this.waitS = opts.waitS ?? 20;
    this.gapMs = opts.gapMs ?? 300;
    this.editor = new LineEditor(opts.textMax ?? 4000);
  }

  get busy(): boolean { return this.reserved || this.taskId !== null; }

  open(): void { this.write(headerLine(this.agent) + PROMPT); }

  private status(s: string): void { this.write(dim(s) + NL); }

  get isClosed(): boolean { return this.closed; }

  /** A refusal that can never pass again: last status line, input locked. */
  private refuse(r: MpResult | null): boolean {
    this.status(errorLine(r, this.agent.macName));
    if (!isRevoked(r)) return false;
    this.status("this terminal is closed; open the agent again from External");
    this.closed = true;
    this.confirm = null;
    return true;
  }
  private again(): void { if (!this.closed) this.write(PROMPT); }

  input(data: string): void {
    if (this.closed) return;
    for (const a of this.editor.feed(data)) {
      if (a.t === "echo") this.write(a.s);
      else if (a.t === "cancel") { void this.stop(); }
      else { this.write(NL); void this.submit(a.text); }
    }
  }

  async submit(text: string): Promise<void> {
    if (this.closed) return;
    const t = text.trim();
    if (!t && this.confirm && !this.busy) {
      const { token, hash } = this.confirm;
      this.confirm = null;
      this.reserved = true;
      try { return await this.send(token, hash); } finally { this.reserved = false; }
    }
    if (this.busy) {
      if (t) this.status(`busy · one prompt at a time; "${oneLine(t, 40)}" was not sent · Esc to stop`);
      return;
    }
    this.confirm = null;
    if (!t) { this.write(PROMPT); return; }
    this.reserved = true;
    try { return await this.prepare(t); } finally { this.reserved = false; }
  }

  private async prepare(t: string): Promise<void> {
    const mac = this.agent.macName;
    // The state shown may be old: ask the other Mac again before sending.
    const ag = await this.http.get(`own/${encodeURIComponent(this.agent.macId)}/agents`, 8000);
    if (ag?.status !== 200) { this.refuse(ag); this.again(); return; }
    const row = (Array.isArray(ag.json?.agents) ? ag.json.agents : []).map((v: unknown) => agentOf({ peerId: this.agent.macId, name: mac }, v))
      .find((x: RemoteAgent | null) => x?.sid === this.agent.sid) as RemoteAgent | undefined;
    if (!row) { this.status(`this agent is gone on ${mac}`); this.write(PROMPT); return; }
    this.agent = row;
    if (row.pending) { this.status(`needs approval · answer on ${mac} or on your phone`); this.write(PROMPT); return; }
    if (row.state === "working") { this.status(`working on ${mac} · try again when it is idle`); this.write(PROMPT); return; }
    if (!row.canTake) { this.status("this agent does not take prompts from another Mac"); this.write(PROMPT); return; }
    const pv = await this.http.post("own/preview", { to: this.agent.macId, sid: this.agent.sid, text: t });
    if (pv?.status !== 200) { this.refuse(pv); this.again(); return; }
    const p = pv.json.preview;
    if (!p?.previewToken) { this.status(oneLine(p?.explanation ?? "blocked; nothing was sent", 300)); this.write(PROMPT); return; }
    if (Number(p.masked?.hits) > 0) {
      // Masked values: show exactly what would go and wait for a second Enter (Esc or a new line drops it).
      this.status(`${Number(p.masked.hits)} value(s) will be masked; this is what goes:`);
      this.write(cleanRemote(p.exact?.text, 4000).trimEnd() + NL);
      this.status("Enter to send · Esc to drop");
      this.confirm = { token: String(p.previewToken), hash: typeof p.confirm === "string" ? p.confirm : null };
      this.write(PROMPT);
      return;
    }
    return this.send(String(p.previewToken));
  }

  private async send(token: string, confirm: string | null = null): Promise<void> {
    const sent = await this.http.post("own/send", { previewToken: token, ...(confirm ? { confirm } : {}) });
    const id = sent?.status === 200 ? sent.json?.task?.id : null;
    if (typeof id !== "string") { this.refuse(sent); this.again(); return; }
    this.taskId = id;
    this.after = 0;
    this.lastSide = "";
    this.stopShown = false;
    this.done = this.follow(id);
    await this.done;
  }

  /** Steps of the prompt as they come, then the answer. */
  private async follow(id: string): Promise<void> {
    const mac = this.agent.macName;
    try {
      while (!this.closed && this.taskId === id) {
        const lv = await this.http.get(`outbox/${encodeURIComponent(id)}/live?after=${this.after}&wait=${this.waitS}`, (this.waitS + 10) * 1000);
        if (this.closed) return;
        let liveState = "";
        if (lv?.status === 200) {
          for (const ev of Array.isArray(lv.json?.events) ? lv.json.events : []) {
            if (typeof ev?.seq === "number" && ev.seq <= this.after) continue;
            this.write(formatEvent(ev));
            if (typeof ev?.seq === "number") this.after = ev.seq;
          }
          liveState = String(lv.json?.live ?? "");
        }
        const tk = await this.http.get(`outbox/${encodeURIComponent(id)}`, 5000);
        if (this.closed) return;
        if (tk?.status !== 200) { this.refuse(tk); break; }
        const task = tk.json.task;
        const side = task?.state === "held" || task?.state === "waiting-for-peer" ? `waiting for ${mac}` : "";
        if (side && side !== this.lastSide) this.status(side);
        this.lastSide = side;
        const stopWait = task?.stop === "interrupt-requested" || task?.stop === "cancel-requested";
        if ((task?.state === "canceling" || task?.state === "canceled") && stopWait && !this.stopShown) {
          this.status(`stop requested · waiting for ${mac} to confirm`);
          this.stopShown = true;
        }
        if (OUT_TERMINAL.has(task?.state) && !(task.state === "canceled" && stopWait)) { this.finish(task); break; }
        // Long-poll waits by itself; without it (or once the live view is over) a short pause between rounds.
        if (this.waitS === 0 || lv?.status !== 200 || LIVE_DONE.has(liveState)) await sleep(this.gapMs);
      }
    } finally {
      if (this.taskId === id) { this.taskId = null; if (!this.closed) this.write(PROMPT); }
    }
  }

  private finish(task: any): void {
    const mac = this.agent.macName;
    if (task.state === "answered") {
      const a = task.answer;
      this.write(NL + (cleanRemote(a?.text).trimEnd() || dim("(empty answer)")) + NL);
      if (a?.truncated) this.status("answer cut by the service limit");
      return;
    }
    if (task.state === "canceled") {
      // "Stopped" only with the recipient's confirmation for this turn; anything else is a cancel without it.
      this.status(task.stop === "interrupt-confirmed" ? `stopped · the turn was interrupted on ${mac}`
        : task.stop === "queue-canceled" ? `canceled before it started on ${mac}`
        : task.stop === "cancel-unconfirmed" ? `canceled · may have reached ${mac} · not confirmed there`
        : `canceled · ${mac} did not confirm the turn stopped`);
      return;
    }
    const reason = String(task.side?.reason ?? task.state);
    this.status(reason === "unreachable" ? `${mac} is offline (asleep?)` : reason === "own-off" ? `${mac} no longer takes prompts from here` : `${task.state} · ${oneLine(reason, 80)}`);
  }

  /** Stop turn: Esc, Ctrl+C. Without a running prompt it only clears the line. */
  async stop(): Promise<void> {
    const id = this.taskId;
    if (!id && this.confirm) { this.confirm = null; this.status("dropped; nothing was sent"); this.write(PROMPT); return; }
    if (!id) {
      if (this.editor.buf) { this.editor.buf = ""; this.write(NL + PROMPT); }
      return;
    }
    this.status("stop requested…");
    const r = await this.http.post(`outbox/${encodeURIComponent(id)}/cancel`, {});
    if (r?.status !== 200 && r?.json?.error !== "finished") this.refuse(r);
  }

  /** Terminal closed: the reading loop ends; a running prompt is NOT canceled (it finishes on the other Mac). */
  close(): void { this.closed = true; }
}

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/** Stand-in for the PTY child process of `TerminalSession` (stdin/stdout/stderr/kill/exit). */
export class RemotePty extends EventEmitter {
  readonly stdout = new EventEmitter();
  readonly stderr = new EventEmitter();
  readonly stdin: { write: (d: string | Buffer) => boolean };
  readonly pid = undefined;
  readonly driver: RemoteDriver;
  private killed = false;

  constructor(http: MpHttp, agent: RemoteAgent, opts: DriverOpts = {}) {
    super();
    this.driver = new RemoteDriver(http, agent, (s) => { if (s && !this.killed) this.stdout.emit("data", Buffer.from(s, "utf8")); }, opts);
    this.stdin = { write: (d) => { this.driver.input(typeof d === "string" ? d : d.toString("utf8")); return true; } };
    setTimeout(() => this.driver.open(), 0);
  }

  kill(): boolean {
    if (this.killed) return false;
    this.killed = true;
    this.driver.close();
    return true;
  }
}

/** Key of a remote session (one terminal per agent). */
export const remoteKey = (a: { macId: string; sid: string }) => `${a.macId}/${a.sid}`;
