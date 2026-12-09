/** Metadane lokalnych, znanych już sesji Codexa. Bez uruchamiania agenta, API i kopiowania treści rozmów.
 *  Czyta indeks nazw, zdarzenia tury oraz cykl życia lokalnych pytań i pobrań.
 *  Odczyt przyrostowy: 2 MiB na plik i 8 MiB na przebieg; nadmiarowa linia jest pomijana.
 *  Brak rozpoznanego zdarzenia nie jest dowodem pracy. Hook nowszy od zdarzenia ma pierwszeństwo. */
import { constants } from "node:fs";
import { open, realpath, readdir, stat } from "node:fs/promises";
import type { FileHandle } from "node:fs/promises";
import { CodexActionTracker } from "./codex-action-attention";
import { basename, isAbsolute, join, relative, resolve } from "node:path";
import type { SessionStore } from "./session-store";
import type { CodexReviewer, SessionRec } from "./state";

const CHUNK = 64 * 1024;
const FILE_BUDGET = 2 * 1024 * 1024;
const TICK_BUDGET = 8 * 1024 * 1024;
const LINE_MAX = 256 * 1024;
const INDEX_MAX = 1024 * 1024;
interface Stream {
  offset: number;
  partial: Buffer;
  dropping: boolean;
  actions: CodexActionTracker;
  /** Last turn seen in this stream: `task_started` opens it, `task_complete` or `turn_aborted` closes it (file clock, ms). */
  turn: { open: boolean; startedAt: number; endedAt: number };
}
interface Cursor { path: string; ino: number; size: number; mtimeMs: number; history: Stream; tail?: Stream; ready: boolean }
/** Kto rozstrzyga prośby o zgodę (`approvals_reviewer` z `turn_context` albo `thread_settings`): `user` = człowiek,
 *  `auto_review` = automatyczny recenzent Codexa; inna wartość = nieznane (null); brak pola = bez zmiany (undefined). */
export function codexReviewerOf(settings: unknown): CodexReviewer | null | undefined {
  if (!settings || typeof settings !== "object" || !("approvals_reviewer" in settings)) return undefined;
  const v = (settings as { approvals_reviewer?: unknown }).approvals_reviewer;
  return v === "user" ? "user" : v === "auto_review" ? "auto" : null;
}
const stream = (offset: number): Stream => ({ offset, partial: Buffer.alloc(0), dropping: offset > 0, actions: new CodexActionTracker(),
  turn: { open: false, startedAt: 0, endedAt: 0 } });
/** Turn state of a session file read to its end: whether a turn is open and when the last one started and ended. */
export interface CodexTurnState { open: boolean; startedAt: number; endedAt: number; mtimeMs: number }
export interface CodexMonitorOptions { sessions: SessionStore; codexDir: string; intervalMs?: number }

export class CodexSessionMonitor {
  private timer: ReturnType<typeof setInterval> | null = null;
  private generation = 0;
  private stopped = false;
  private busy = false;
  private cursors = new Map<string, Cursor>();
  // Czas zdarzenia zapisany przez klienta (samo dotknięcie lub skopiowanie pliku nie oznacza pracy).
  private activity = new Map<string, number>();
  lastActivity(sid: string): number { return this.activity.get(sid) ?? 0; }

  pendingAction(sid: string, now: number) {
    const c = this.cursors.get(sid);
    if (c?.ready) return (c.tail ?? c.history).actions.pending(now);
  }

  /** Plik sesji ostatnio przeczytany do końca: ścieżka po sprawdzeniu (pod `sessions/`, nazwa z identyfikatorem),
   *  rozmiar i czas zmiany. Karta agenta czyta z niego przyrost; `mtimeMs` jest stanem, dla którego powstaje karta. */
  rollout(sid: string): { path: string; size: number; mtimeMs: number } | null {
    const c = this.cursors.get(sid);
    return c?.ready ? { path: c.path, size: c.size, mtimeMs: c.mtimeMs } : null;
  }

  /** Turn state for sending text into the session: only for a file read from its start to its end. While a long history
   *  is still caught up from its tail, the start of the current turn may lie before the tail: null (not known). */
  turnState(sid: string): CodexTurnState | null {
    const c = this.cursors.get(sid);
    if (!c?.ready || c.tail) return null;
    const t = c.history.turn;
    return { open: t.open, startedAt: t.startedAt, endedAt: t.endedAt, mtimeMs: c.mtimeMs };
  }

  private titles = new Map<string, string>();
  private indexStamp = "";

  constructor(private readonly o: CodexMonitorOptions) {}

  start(): void {
    if (this.timer) return;
    this.stopped = false;
    void this.pollOnce();
    this.timer = setInterval(() => { void this.pollOnce(); }, this.o.intervalMs ?? 1000);
    this.timer.unref?.();
  }

  stop(): void {
    this.stopped = true;
    this.generation++;
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  async pollOnce(): Promise<void> {
    if (this.busy || this.stopped) return;
    this.busy = true;
    const generation = this.generation;
    const active = () => !this.stopped && generation === this.generation;
    try {
      const records = Object.values(this.o.sessions.state.sessions).filter(s => s.agent === "codex")
        .sort((a, b) => b.lastEventAt - a.lastEventAt).slice(0, 100);

      const keep = new Set(records.map(s => s.sid));
      for (const sid of this.activity.keys()) if (!keep.has(sid)) this.activity.delete(sid);
      for (const sid of this.cursors.keys()) if (!keep.has(sid)) this.cursors.delete(sid);
      if (!records.length) return;
      await this.readTitles();
      if (!active()) return;
      let budget = TICK_BUDGET;
      for (const record of records) {
        if (!active() || budget <= 0) break;
        const title = this.titles.get(record.sid);
        if (title && title !== record.title) this.o.sessions.dispatch({ kind: "codex.metadata", sid: record.sid, at: record.lastEventAt, title });
        if (!active()) break;
        budget -= await this.readSession(record, Math.min(FILE_BUDGET, budget), active);
      }
    } catch { /* Brak pliku, zablokowany dostęp lub zmiana formatu nie zatrzymują tablicy. */ }
    finally { this.busy = false; }
  }

  private async readTitles(): Promise<void> {
    const path = join(this.o.codexDir, "session_index.jsonl");
    try {
      const info = await stat(path);
      const stamp = `${info.ino}:${info.size}:${info.mtimeMs}`;
      if (stamp === this.indexStamp) return;
      const file = await open(path, "r");
      try {
        const start = Math.max(0, info.size - INDEX_MAX);
        const buffer = Buffer.alloc(Math.min(INDEX_MAX, info.size));
        const { bytesRead } = await file.read(buffer, 0, buffer.length, start);
        const lines = buffer.subarray(0, bytesRead).toString("utf8").split("\n");
        if (start > 0) lines.shift();
        const titles = new Map<string, string>();
        for (const line of lines) {
          if (!line || line.length > 4096) continue;
          try {
            const v = JSON.parse(line);
            if (typeof v.id === "string" && typeof v.thread_name === "string" && v.thread_name.trim()
                && !/[\x00-\x1f\x7f]/.test(v.thread_name)) titles.set(v.id, v.thread_name.trim().slice(0, 240));
          } catch { /* ucięty lub nieznany wiersz */ }
        }
        this.titles = titles;
        this.indexStamp = stamp;
      } finally { await file.close(); }
    } catch { /* Indeks jest opcjonalny; nazwa z hooka pozostaje. */ }
  }

  private async sessionPath(rec: SessionRec): Promise<string | null> {
    if (!/^[a-zA-Z0-9_-]{8,128}$/.test(rec.sid)) return null;
    const root = await realpath(join(this.o.codexDir, "sessions"));
    let path = this.cursors.get(rec.sid)?.path ?? rec.transcriptPath;
    if (!path) {
      // Znana sesja sprzed instalacji hooków: tylko jej dzień utworzenia, bez skanowania archiwum.
      const date = new Date(rec.startedAt);
      if (!Number.isFinite(date.getTime())) return null;
      const day = join(root, String(date.getUTCFullYear()), String(date.getUTCMonth() + 1).padStart(2, "0"), String(date.getUTCDate()).padStart(2, "0"));
      const names = await readdir(day);
      const name = names.slice(0, 2000).find(n => n.endsWith(`-${rec.sid}.jsonl`));
      if (!name) return null;
      path = join(day, name);
    }
    const actual = await realpath(resolve(path));
    const rel = relative(root, actual);
    if (!rel || rel.startsWith("..") || isAbsolute(rel)) return null;
    const name = basename(actual);
    if (!name.endsWith(`-${rec.sid}.jsonl`) && name !== `${rec.sid}.jsonl`) return null;
    return actual;
  }

  private async readSession(rec: SessionRec, budget: number, active: () => boolean): Promise<number> {
    let bytes = 0;
    try {
      const path = await this.sessionPath(rec);
      if (!path || !active()) return 0;
      const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
      try {
        const info = await file.stat();
        if (!info.isFile()) return 0;
        let cursor = this.cursors.get(rec.sid);
        if (!cursor || cursor.path !== path || cursor.ino !== info.ino || cursor.size > info.size) {
          this.activity.delete(rec.sid);
          cursor = { path, ino: info.ino, size: info.size, mtimeMs: info.mtimeMs, history: stream(0), ready: false };
          // Wielogigabajtowa historia: najpierw bieżący ogon, równolegle nadrabiany pełny zapis.
          if (info.size > FILE_BUDGET) cursor.tail = stream(info.size - LINE_MAX);
          this.cursors.set(rec.sid, cursor);
        }
        cursor.size = info.size;
        cursor.mtimeMs = info.mtimeMs;
        cursor.ready = false;
        if (cursor.tail) {
          bytes += await this.scan(file, cursor.tail, rec.sid, info.size, Math.ceil(budget / 2), active);
        }
        bytes += await this.scan(file, cursor.history, rec.sid, info.size, budget - bytes, active);
        if (cursor.history.offset === info.size) cursor.tail = undefined;
        cursor.ready = active() && (cursor.tail ?? cursor.history).offset === info.size;
      } finally { await file.close(); }
    } catch { this.cursors.delete(rec.sid); /* Nie pokazuj starego pytania po utracie źródła. */ }
    return bytes;
  }

  private async scan(file: FileHandle, c: Stream, sid: string, size: number, budget: number, active: () => boolean): Promise<number> {
    let bytes = 0;
    if (c.offset >= size || budget <= 0) return bytes;
    const buffer = Buffer.alloc(CHUNK);
    while (active() && c.offset < size && bytes < budget) {
      const want = Math.min(CHUNK, size - c.offset, budget - bytes);
      const { bytesRead } = await file.read(buffer, 0, want, c.offset);
      if (!bytesRead || !active()) break;
      c.offset += bytesRead;
      bytes += bytesRead;
      const chunk = buffer.subarray(0, bytesRead);
      let start = 0;
      while (start < bytesRead && active()) {
        const nl = chunk.indexOf(10, start);
        const part = chunk.subarray(start, nl < 0 ? bytesRead : nl);
        if (!c.dropping) {
          const line = Buffer.concat([c.partial, part]);
          if (line.length > LINE_MAX) {
            // Nawet bardzo duży wynik zamyka wywołanie. Czytamy wyłącznie identyfikator z nagłówka.
            const header = line.toString("utf8", 0, 512);
            const output = /^\{\s*"timestamp"\s*:\s*"[^"]+",\s*(?:"ordinal"\s*:\s*\d{1,15}\s*,\s*)?"type"\s*:\s*"response_item",\s*"payload"\s*:\s*\{\s*"type"\s*:\s*"function_call_output",\s*"call_id"\s*:\s*"([\w.-]{1,256})"/.exec(header);
            if (output) c.actions.result(output[1]);
            c.dropping = true;
          } else if (nl >= 0) this.consume(line.toString("utf8"), sid, c, active);
          else c.partial = line;
        }
        if (nl < 0) break;
        c.partial = Buffer.alloc(0);
        c.dropping = false;
        start = nl + 1;
      }
    }
    return bytes;
  }

  private consume(line: string, sid: string, c: Stream, active: () => boolean): void {
    const actions = c.actions;
    if (!line || !active()) return;
    if (!/"type"\s*:\s*"(?:event_msg|turn_context|response_item)"/.test(line.slice(0, 180))) return;
    try {
      const v = JSON.parse(line);
      const at = Date.parse(v.timestamp);
      if (!Number.isFinite(at) || !v.payload || typeof v.payload !== "object") return;
      actions.read(v.type, v.payload, at);
      if (v.type === "turn_context") {
        const model = v.payload.model;
        // WP-GLAUKA-ROZMOWA §5.7: Codex bez pytań o zgodę (approval_policy "never", np. --yolo) = tryb bypass.
        const policy = v.payload.approval_policy;
        const permissionMode = policy === "never" ? "bypassPermissions" as const : typeof policy === "string" ? "default" as const : undefined;
        const okModel = typeof model === "string" && /^[\w.:-]{1,100}$/.test(model);
        const reviewer = codexReviewerOf(v.payload);
        if (okModel || permissionMode || reviewer !== undefined) this.o.sessions.dispatch({ kind: "codex.metadata", sid, at,
          ...(okModel ? { model } : {}), ...(permissionMode ? { permissionMode } : {}), ...(reviewer !== undefined ? { reviewer } : {}) });
        return;
      }
      if (v.type !== "event_msg") return;
      const event = v.payload.type;
      if (event === "thread_settings_applied") {
        const reviewer = codexReviewerOf(v.payload.thread_settings);
        if (reviewer !== undefined) this.o.sessions.dispatch({ kind: "codex.metadata", sid, at, reviewer });
        return;
      }
      if (event === "item_completed" || event === "token_count" || event === "task_started") {
        this.activity.set(sid, Math.max(this.lastActivity(sid), at));
      }
      if (event === "task_started") c.turn = { open: true, startedAt: at, endedAt: c.turn.endedAt };
      else if (event === "task_complete" || event === "turn_aborted") c.turn = { open: false, startedAt: c.turn.startedAt, endedAt: at };
      if (event === "task_started" || event === "task_complete" || event === "turn_aborted") {
        this.o.sessions.dispatch({ kind: "codex.rollout", sid, at,
          phase: event === "task_started" ? "working" : "idle", completed: event === "task_complete" });
      }
    } catch { /* Nieznany format nie jest dowodem aktywności. */ }
  }
}
