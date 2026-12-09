/** The board's memory of agent sessions (R6). Every Claude session the board has shown is kept in
 *  ~/.claude/mc-dock-sessions.json; when it disappears from the live list (terminal
 *  closed, process gone) it stays on the board as a closed row for 7 days, with what
 *  was last known about it — name, topic, last report, folder — and can be resumed
 *  while its transcript exists. Keyed by Claude session id, not by board row id: the
 *  same session can move between a terminal row (p:…) and a CLI row (c:…).
 *
 *  Runs in Electron's Node (fs/path/os via require, like judge.ts). Never throws on a
 *  broken file: it starts empty.
 *
 *  Koniec sesji (`closedAt`) zgłasza się słuchaczom `onClose` (archiwum pracy): raz na zamknięcie, także po wznowieniu
 *  i ponownym końcu. Sesja zamknięta już przy wczytaniu pliku nie zgłasza się drugi raz. */
import type { DockAgent } from "./dock-server";
import { transcriptPath } from "./claude-agents";
import { boardSafeName } from "./dock-model";

export const DOCK_SESSIONS_TTL_MS = 7 * 24 * 3600_000;
export const DOCK_SESSIONS_MAX = 500;
const SAVE_DELAY_MS = 5_000;
const EXISTS_CACHE_MS = 30_000;
const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;

export interface DockSessionRecord {
  sid: string;
  /** Last board row id it had while live (p:… or c:…). */
  id: string;
  name: string;
  cwd: string;
  kind: "interactive" | "background";
  /** Supervisor topic / report from the last verdict while live. */
  topic: string | null;
  report: { topic: string; now: string; question: string } | null;
  where: string;
  model: string;
  glyphSvg: string;
  lastActive: number | null;
  firstSeen: number;
  lastSeen: number;
  /** First time the live list missed it; null while live. */
  closedAt: number | null;
  /** Swiped away on the board while closed (Undo / "Archived · Show" bring it back). */
  archived?: boolean;
}

export interface DockSessionRegistryOptions {
  /** Defaults to ~/.claude/mc-dock-sessions.json (resolved at construction). */
  file?: string;
  saveDelayMs?: number;
  /** Transcript check, overridable in tests; defaults to ~/.claude/projects/<munged cwd>/<sid>.jsonl. */
  transcriptExists?: (cwd: string, sid: string) => boolean;
}

export function defaultDockSessionsFile(): string {
  const path = require("path") as typeof import("path");
  const os = require("os") as typeof import("os");
  return path.join(os.homedir(), ".claude", "mc-dock-sessions.json");
}

const str = (v: unknown, max = 400): string => (typeof v === "string" ? v.slice(0, max) : "");
const numOrNull = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

function parseRecord(sid: string, r: any): DockSessionRecord | null {
  if (!SID_RE.test(sid) || !r || typeof r !== "object") return null;
  const firstSeen = numOrNull(r.firstSeen);
  const lastSeen = numOrNull(r.lastSeen);
  if (firstSeen === null || lastSeen === null || typeof r.cwd !== "string" || !r.cwd) return null;
  const rep = r.report && typeof r.report === "object"
    ? { topic: str(r.report.topic), now: str(r.report.now), question: str(r.report.question) } : null;
  return {
    sid,
    id: str(r.id, 200) || `c:${sid}`,
    name: str(r.name, 200) || "New session",
    cwd: r.cwd,
    kind: r.kind === "background" ? "background" : "interactive",
    topic: typeof r.topic === "string" && r.topic ? str(r.topic, 200) : null,
    report: rep,
    where: str(r.where, 200),
    model: str(r.model, 80),
    glyphSvg: str(r.glyphSvg, 8000),
    lastActive: numOrNull(r.lastActive),
    firstSeen,
    lastSeen,
    closedAt: numOrNull(r.closedAt),
    ...(r.archived === true ? { archived: true } : {}),
  };
}

export class DockSessionRegistry {
  readonly file: string;
  private records = new Map<string, DockSessionRecord>();
  private saveTimer: ReturnType<typeof setTimeout> | null = null;
  private saveDelayMs: number;
  private exists: (cwd: string, sid: string) => boolean;
  private existsCache = new Map<string, { at: number; ok: boolean }>();
  private closeListeners: Array<(rec: DockSessionRecord) => void> = [];

  constructor(opts: DockSessionRegistryOptions = {}) {
    this.file = opts.file ?? defaultDockSessionsFile();
    this.saveDelayMs = opts.saveDelayMs ?? SAVE_DELAY_MS;
    this.exists = opts.transcriptExists ?? ((cwd, sid) => {
      try { return (require("fs") as typeof import("fs")).existsSync(transcriptPath(cwd, sid)); } catch { return false; }
    });
    try {
      const fs = require("fs") as typeof import("fs");
      const raw = JSON.parse(fs.readFileSync(this.file, "utf8"));
      const list = raw && typeof raw === "object" && raw.sessions && typeof raw.sessions === "object" ? raw.sessions : {};
      for (const [sid, r] of Object.entries(list)) {
        const rec = parseRecord(sid, r);
        if (rec) this.records.set(sid, rec);
      }
    } catch {}
  }

  get size(): number { return this.records.size; }

  /** Słuchacz końca sesji (kopia rekordu z `closedAt`). Zwraca wyrejestrowanie. Błąd słuchacza nie psuje tablicy. */
  onClose(cb: (rec: DockSessionRecord) => void): () => void {
    this.closeListeners.push(cb);
    return () => { this.closeListeners = this.closeListeners.filter((x) => x !== cb); };
  }

  get(sid: string): DockSessionRecord | null {
    return this.records.get(sid) ?? null;
  }

  /** Feed one live snapshot (before archive filtering). Live Claude sessions are recorded or
   *  refreshed; a recorded session missing from it becomes closed — only when `complete`
   *  (the CLI feed is fresh), so a failing `claude agents` never closes everything at once. */
  observe(live: DockAgent[], now: number, complete = true): void {
    let changed = false;
    const liveSids = new Set<string>();
    for (const a of live) {
      const sid = a.sessionId;
      if (!sid || !SID_RE.test(sid) || a.closed) continue;
      liveSids.add(sid);
      if (a.empty || a.kind === "terminal" || !a.cwd) {
        // Still live (an untouched session, a shell): clear a stale closed mark, record nothing new.
        const rec = this.records.get(sid);
        if (rec && rec.closedAt !== null) { rec.closedAt = null; rec.archived = undefined; rec.lastSeen = now; changed = true; }
        continue;
      }
      const prev = this.records.get(sid);
      const next: DockSessionRecord = {
        sid,
        id: a.id,
        name: a.name,
        cwd: a.cwd,
        kind: a.kind === "background" ? "background" : "interactive",
        topic: a.report?.topic || prev?.topic || null,
        report: a.report ?? prev?.report ?? null,
        where: a.where,
        model: a.model || prev?.model || "",
        glyphSvg: a.glyphSvg || prev?.glyphSvg || "",
        lastActive: a.lastActive ?? prev?.lastActive ?? null,
        firstSeen: prev?.firstSeen ?? now,
        // lastSeen moves on every poll; it only matters once the session closes,
        // so a change of it alone does not schedule a write.
        lastSeen: now,
        closedAt: null,
      };
      if (!prev || recordChanged(prev, next)) changed = true;
      this.records.set(sid, next);
    }
    const closed: DockSessionRecord[] = [];
    if (complete) {
      for (const rec of this.records.values()) {
        if (liveSids.has(rec.sid) || rec.closedAt !== null) continue;
        rec.closedAt = now;
        closed.push({ ...rec, report: rec.report ? { ...rec.report } : null });
        changed = true;
      }
    }
    if (this.prune(now)) changed = true;
    if (changed) this.scheduleSave();
    for (const rec of closed) for (const cb of [...this.closeListeners]) { try { cb(rec); } catch { /* archiwum jest dodatkiem */ } }
  }

  /** Closed rows for the board (newest activity first), archived ones left out. */
  closedRows(now: number, liveSids: Set<string> = new Set()): DockAgent[] {
    const rows: DockAgent[] = [];
    for (const rec of this.records.values()) {
      if (rec.closedAt === null || rec.archived || liveSids.has(rec.sid)) continue;
      if (now - rec.closedAt > DOCK_SESSIONS_TTL_MS) continue;
      rows.push(this.toRow(rec, now));
    }
    return rows.sort((x, y) => (y.lastActive ?? 0) - (x.lastActive ?? 0));
  }

  /** What the board lists: the live rows (already observed), plus the closed sessions when `showClosed`. */
  listWith(live: DockAgent[], now: number, showClosed: boolean): DockAgent[] {
    if (!showClosed) return live;
    const sids = new Set(live.map((a) => a.sessionId).filter((s): s is string => !!s));
    return live.concat(this.closedRows(now, sids));
  }

  /** Whether the transcript still exists (cached 30 s per session). */
  resumable(rec: DockSessionRecord, now = Date.now()): boolean {
    const hit = this.existsCache.get(rec.sid);
    if (hit && now - hit.at < EXISTS_CACHE_MS) return hit.ok;
    let ok = false;
    try { ok = this.exists(rec.cwd, rec.sid); } catch {}
    this.existsCache.set(rec.sid, { at: now, ok });
    return ok;
  }

  /** A resume was started: the session counts as live again until the next snapshot says otherwise. */
  markResumed(sid: string, now: number): void {
    const rec = this.records.get(sid);
    if (!rec) return;
    rec.closedAt = null;
    rec.archived = undefined;
    rec.lastSeen = now;
    this.existsCache.delete(sid);
    this.scheduleSave();
  }

  /** Swipe-away of a closed row. False when it is not a closed session. */
  archive(sid: string): boolean {
    const rec = this.records.get(sid);
    if (!rec || rec.closedAt === null) return false;
    rec.archived = true;
    this.scheduleSave();
    return true;
  }

  /** Bring one archived closed row back, or all of them; returns how many. */
  unarchive(sid?: string): number {
    let n = 0;
    for (const rec of this.records.values()) {
      if (!rec.archived || (sid !== undefined && rec.sid !== sid)) continue;
      rec.archived = undefined;
      n++;
    }
    if (n) this.scheduleSave();
    return n;
  }

  archivedCount(): number {
    let n = 0;
    for (const rec of this.records.values()) if (rec.archived && rec.closedAt !== null) n++;
    return n;
  }

  /** Write now (plugin unload). */
  flush(): void {
    if (this.saveTimer) { clearTimeout(this.saveTimer); this.saveTimer = null; }
    this.save();
  }

  stop(): void {
    this.flush();
  }

  private toRow(rec: DockSessionRecord, now: number): DockAgent {
    const cwdBase = rec.cwd.split("/").filter(Boolean).pop() ?? "";
    return {
      id: `c:${rec.sid}`,
      sessionId: rec.sid,
      // a name recorded before the 14.11 fix can be a path or a temporary folder's: the row gets the topic or the fallback
      name: boardSafeName(rec.name, rec.cwd, rec.kind, rec.topic),
      glyphSvg: rec.glyphSvg,
      group: "idle",
      kind: rec.kind,
      detail: { kind: "done", text: "closed" },
      meta: [rec.where, rec.model, cwdBase].filter(Boolean).join(" · "),
      certainty: null,
      ageMs: rec.lastActive !== null ? Math.max(0, now - rec.lastActive) : null,
      elapsedMs: null,
      inPlugin: false,
      active: false,
      workflows: [],
      where: rec.where,
      verdict: null,
      verdictAt: null,
      report: rec.report,
      judging: false,
      empty: false,
      nudge: null,
      lastNudge: null,
      activity: [],
      errors: [],
      feed: [],
      activityTruncated: false,
      networkError: false,
      canRetry: false,
      canPrompt: false,
      cwd: rec.cwd,
      model: rec.model,
      lastActive: rec.lastActive,
      closed: true,
      closedAt: rec.closedAt,
      resumable: this.resumable(rec, now),
    };
  }

  /** TTL (7 days after closing) and the 500-record cap (oldest closed first, then oldest seen). */
  private prune(now: number): boolean {
    let changed = false;
    for (const [sid, rec] of this.records) {
      if (rec.closedAt !== null && now - rec.closedAt > DOCK_SESSIONS_TTL_MS) {
        this.records.delete(sid);
        this.existsCache.delete(sid);
        changed = true;
      }
    }
    if (this.records.size > DOCK_SESSIONS_MAX) {
      const order = [...this.records.values()].sort((a, b) =>
        (a.closedAt === null ? 1 : 0) - (b.closedAt === null ? 1 : 0)
        || (a.lastActive ?? a.lastSeen) - (b.lastActive ?? b.lastSeen));
      for (const rec of order.slice(0, this.records.size - DOCK_SESSIONS_MAX)) {
        this.records.delete(rec.sid);
        this.existsCache.delete(rec.sid);
      }
      changed = true;
    }
    return changed;
  }

  private scheduleSave() {
    if (this.saveTimer) return;
    this.saveTimer = setTimeout(() => {
      this.saveTimer = null;
      this.save();
    }, this.saveDelayMs);
    (this.saveTimer as any)?.unref?.();
  }

  private save() {
    try {
      const fs = require("fs") as typeof import("fs");
      const path = require("path") as typeof import("path");
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      const sessions: Record<string, DockSessionRecord> = {};
      for (const [sid, rec] of this.records) sessions[sid] = rec;
      const tmp = `${this.file}.${process.pid}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify({ version: 1, sessions }));
      fs.renameSync(tmp, this.file);
    } catch {}
  }
}

function recordChanged(a: DockSessionRecord, b: DockSessionRecord): boolean {
  return a.id !== b.id || a.name !== b.name || a.cwd !== b.cwd || a.kind !== b.kind || a.topic !== b.topic
    || a.where !== b.where || a.model !== b.model || a.closedAt !== b.closedAt
    // A working session advances lastActive on every poll: only a minute's drift is worth a write.
    || (a.lastActive === null) !== (b.lastActive === null) || Math.abs((a.lastActive ?? 0) - (b.lastActive ?? 0)) > 60_000
    || a.glyphSvg !== b.glyphSvg || JSON.stringify(a.report) !== JSON.stringify(b.report);
}
