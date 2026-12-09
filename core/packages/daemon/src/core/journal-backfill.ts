/** Odczyt wsteczny (backfill) luk pokrycia dziennika (WP-GLAUKA-ROZMOWA §2.4).
 *
 *  Dziennik zapisuje tylko wtedy, gdy demon żyje i dziennik jest włączony. Dla dnia z luką (dzień instalacji od 05:00,
 *  przerwa po restarcie albo awarii demona) dokleja materiał **tylko do odczytu**: sesje ze stanu, werdykty sędziego,
 *  prompty człowieka i linki z ogona transkryptu Claude, prompty i końce tur z rolloutu Codexa, końce workflowów.
 *  Wynik ma `src:"backfill"`, nie trafia na dysk, cache 5 min (unieważniany nowym wpisem). Limit 1,5 s → `partial`. */
import { basename } from "node:path";
import { clip, normalizeEntry, type Journal, type JournalEntry, type JournalInput, type CoverageInterval } from "./journal";
import { isHumanPromptRecord, parseLines, recordAt, userPromptText } from "./journal-results";

export const BACKFILL_DEADLINE_MS = 1_500;
export const BACKFILL_TAIL_BYTES = 4 * 1024 * 1024;
export const BACKFILL_MAX_SESSIONS = 30;
const CACHE_MS = 5 * 60_000;
const DUP_MS = 5_000;

export type JournalDayState = "ok" | "empty" | "backfill" | "partial" | "off";

export interface BackfillSession {
  sid: string; agent: "claude" | "codex"; cwd: string | null; title: string | null;
  startedAt: number; lastEventAt: number; transcriptPath: string | null;
}
export interface BackfillSources {
  sessions(): BackfillSession[];
  /** Nazwa i projekt sesji (wiersz albo tytuł/basename cwd); null = sesja spoza dziennika (sędzia, planer). */
  label(s: BackfillSession): { name: string; project: string | null } | null;
  judge?(): Record<string, { topic?: string; now?: string; at?: number }>;
  workflowEnds?(): { sessionId: string; rowId?: string; name: string; outcome: string; startedAt: number; endedAt: number;
    phases: { done: number; total: number }; agents: { done: number; total: number } }[];
  readTail(path: string, maxBytes: number): Promise<string | null>;
  now?: () => number;
}

const inGaps = (at: number, gaps: CoverageInterval[]) => gaps.some((g) => at >= g.from && at < g.to);

/** Materiał z luk jednego dnia. `deadlineAt` = chwila, po której zwraca to, co zdążył przeczytać (`partial`). */
export async function backfillGaps(gaps: CoverageInterval[], src: BackfillSources, deadlineAt: number): Promise<{ entries: JournalEntry[]; partial: boolean }> {
  const now = src.now ?? Date.now;
  const out: JournalEntry[] = [];
  const push = (e: JournalInput) => { const n = normalizeEntry(e, "backfill"); if (n) out.push(n); };
  if (!gaps.length) return { entries: out, partial: false };
  const from = Math.min(...gaps.map((g) => g.from)), to = Math.max(...gaps.map((g) => g.to));
  let sessions: BackfillSession[] = [];
  try { sessions = src.sessions(); } catch { sessions = []; }
  sessions = sessions.filter((s) => s.lastEventAt >= from && s.startedAt < to)
    .sort((a, b) => b.lastEventAt - a.lastEventAt).slice(0, BACKFILL_MAX_SESSIONS);
  let judge: Record<string, { topic?: string; now?: string; at?: number }> = {};
  try { judge = src.judge?.() ?? {}; } catch { judge = {}; }
  let partial = false;
  for (const s of sessions) {
    if (now() >= deadlineAt) { partial = true; break; }
    let label: { name: string; project: string | null } | null = null;
    try { label = src.label(s); } catch { label = null; }
    if (!label) continue;
    const base = { sid: s.sid, agent: label.name, project: label.project, cwd: s.cwd };
    let tail: string | null = null;
    if (s.transcriptPath) { try { tail = await src.readTail(s.transcriptPath, BACKFILL_TAIL_BYTES); } catch { tail = null; } }
    if (now() >= deadlineAt) partial = true;
    let found = 0;
    if (tail) {
      const recs = parseLines(tail);
      if (s.agent === "claude") {
        let links: JournalInput["links"] = [];
        for (const r of recs) {
          const at = recordAt(r);
          if (at === null || !inGaps(at, gaps)) continue;
          const text = userPromptText(r);
          if (text !== null) {
            if (isHumanPromptRecord(r) && text.trim()) { push({ ...base, at, kind: "prompt", by: "owner", text: clip(text, 300) }); found++; }
            continue;
          }
          if (r.type === "pr-link" && typeof r.prUrl === "string") links!.push({ kind: "pr", title: typeof r.prNumber === "number" ? `#${r.prNumber}` : "PR", url: r.prUrl });
          else if (r.type === "frame-link" && typeof r.frameUrl === "string") links!.push({ kind: "artifact", title: typeof r.title === "string" && r.title ? r.title : "Artifact", url: r.frameUrl });
          else if (r.type === "system" && r.subtype === "turn_duration" && r.isSidechain !== true) {
            push({ ...base, at, kind: "turn", text: "", outcome: "done", ...(typeof r.durationMs === "number" ? { durMs: r.durationMs } : {}), links });
            links = []; found++;
          } else if (r.type === "system" && r.subtype === "away_summary" && typeof r.content === "string") {
            push({ ...base, at, kind: "turn", text: clip(r.content, 160), outcome: "summary" }); found++;
          }
        }
        if (links!.length) push({ ...base, at: Math.min(s.lastEventAt, to - 1), kind: "turn", text: "", outcome: "done", links });
      } else {
        for (const r of recs) {
          const at = recordAt(r);
          if (at === null || !inGaps(at, gaps)) continue;
          const p = r.payload as Record<string, any> | undefined;
          if (!p || typeof p !== "object") continue;
          if (r.type === "response_item" && p.type === "message" && p.role === "user" && Array.isArray(p.content)) {
            const text = p.content.filter((c: any) => c && c.type === "input_text" && typeof c.text === "string").map((c: any) => c.text).join("\n").trim();
            if (text && !text.startsWith("<")) { push({ ...base, at, kind: "prompt", by: "owner", text: clip(text, 300) }); found++; }
          } else if (r.type === "event_msg" && p.type === "task_complete") {
            push({ ...base, at, kind: "turn", text: typeof p.last_agent_message === "string" ? clip(p.last_agent_message, 160) : "", outcome: "done",
              ...(typeof p.duration_ms === "number" ? { durMs: p.duration_ms } : {}) });
            found++;
          }
        }
      }
    }
    // Bez transkryptu (albo bez rekordów w luce): jedna linia sesji z werdyktem sędziego.
    const v = judge[s.sid];
    if (!found && inGaps(s.lastEventAt, gaps)) {
      const text = v && typeof v.now === "string" && v.now ? v.now : v && typeof v.topic === "string" ? v.topic : "Session active.";
      push({ ...base, at: s.lastEventAt, kind: "turn", text: clip(text, 160), outcome: "seen",
        ...(s.lastEventAt > s.startedAt ? { durMs: s.lastEventAt - Math.max(s.startedAt, from) } : {}) });
    } else if (found && v && typeof v.now === "string" && v.now && typeof v.at === "number" && inGaps(v.at, gaps)) {
      // Werdykt sędziego jako zdanie ostatniej tury bez tekstu.
      const last = [...out].reverse().find((e) => e.sid === s.sid && e.kind === "turn" && !e.text);
      if (last) last.text = clip(v.now, 160);
    }
  }
  try {
    for (const w of src.workflowEnds?.() ?? []) {
      if (!inGaps(w.endedAt, gaps)) continue;
      push({ at: w.endedAt, kind: "workflow", sid: w.sessionId || null, agent: "Workflow", project: null,
        text: `"${clip(w.name, 80)}" ${w.outcome}, phases ${w.phases.done}/${w.phases.total}, agents ${w.agents.done}/${w.agents.total}`,
        outcome: w.outcome, durMs: Math.max(0, w.endedAt - w.startedAt) });
    }
  } catch { /* księga końców jest dodatkiem */ }
  return { entries: out, partial };
}

/** Scalanie: duplikat = ten sam `sid`, `kind` i `at` ± 5 s (wygrywa wpis z pliku). */
export function mergeEntries(file: JournalEntry[], extra: JournalEntry[]): JournalEntry[] {
  const out = [...file];
  for (const e of extra) {
    if (file.some((f) => f.sid === e.sid && f.kind === e.kind && Math.abs(f.at - e.at) <= DUP_MS)) continue;
    out.push(e);
  }
  return out.sort((a, b) => a.at - b.at);
}

/** Odczyt dnia dla Glauki: plik + backfill luk, stan dnia, cache 5 min. */
export class JournalReader {
  private cache = new Map<string, { at: number; entries: JournalEntry[]; partial: boolean; added: number }>();
  private readonly off: () => void;
  constructor(private readonly journal: Journal, private readonly sources: BackfillSources | null,
    private readonly now: () => number = Date.now, private readonly deadlineMs = BACKFILL_DEADLINE_MS) {
    this.off = journal.onEntry(() => this.cache.clear());
  }
  close(): void { this.off(); }

  async readDay(day: string): Promise<{ entries: JournalEntry[]; state: JournalDayState }> {
    const file = await this.journal.day(day);
    if (!this.journal.enabled()) return { entries: file, state: "off" };
    const gaps = this.journal.gaps(day);
    if (!gaps.length || !this.sources) return { entries: file, state: file.length ? "ok" : "empty" };
    const now = this.now();
    let c = this.cache.get(day);
    if (!c || now - c.at > CACHE_MS) {
      const r = await backfillGaps(gaps, this.sources, now + this.deadlineMs);
      c = { at: now, entries: r.entries, partial: r.partial, added: 0 };
      this.cache.set(day, c);
    }
    const merged = mergeEntries(file, c.entries);
    const added = merged.length - file.length;
    if (!merged.length) return { entries: merged, state: c.partial ? "partial" : "empty" };
    return { entries: merged, state: c.partial ? "partial" : added > 0 ? "backfill" : "ok" };
  }
}

/** Etykieta sesji z luki bez wiersza: tytuł albo basename cwd. */
export function fallbackLabel(s: BackfillSession): { name: string; project: string | null } {
  const project = s.cwd ? basename(s.cwd) || null : null;
  return { name: clip(s.title || project || "agent", 80), project };
}
