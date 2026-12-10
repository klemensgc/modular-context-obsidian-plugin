/** Turns what is known about one agent — Claude's own record, its transcript
 *  tail, workflow runs and (when it lives in a plugin terminal) the terminal's
 *  tracker state — into one desk-board row, grouped and worded the way Claude
 *  Code's agent view does it: Needs input / Working / Completed. Pure function,
 *  no Obsidian or fs access. */
import type { ClaudeAgentInfo, TranscriptInfo } from "./claude-agents";
import type { DockAgent, DockCertainty } from "./dock-server";
import type { JudgeVerdict } from "./judge";
import type { WorkflowRun } from "./workflows";
import type { CodexAction } from "../codex-action-attention";
import { backgroundRunning, type SessionRec } from "../state";

/** To, co rdzeń wie o sesji z hooków agenta (magazyn stanu, state.ts). */
export type DockSessionFacts = Pick<SessionRec, "phase" | "phaseSrc" | "certainty" | "lastHookAt" | "lastStop" | "waitTool" | "endedAt">
  & Partial<Pick<SessionRec, "background">>;

/** Dopisek skończonego wiersza, gdy polecenie w tle z ostatniego Stop jeszcze biegnie (bez treści polecenia). */
export const BACKGROUND_NOTE = "Background command running";

export interface DockTerminalFacts {
  name: string;
  /** Name the user typed — never replaced by a derived title. */
  nameLocked: boolean;
  /** Skill the terminal was launched with, if any. */
  skill: string | null;
  glyphSvg: string;
  active: boolean;
  lastStdoutAt: number;
  lastLine: string;
  tracker: {
    status: "working" | "to-review" | "dismissed" | "waiting";
    reason: string | null;
    lastActivityAt: number;
    stateChangedAt: number;
  } | null;
}

export interface DockFacts {
  id: string;
  sid: string | null;
  ca?: ClaudeAgentInfo;
  tr: TranscriptInfo | null;
  workflows: WorkflowRun[];
  cwd: string;
  vaultPath: string;
  terminal?: DockTerminalFacts;
  /** Last time this row was tapped on the board (0 = never). */
  seenAt: number;
  /** Where the session lives ("Obsidian · terminal 3/8", "Terminal · ttys004", "background · 1a2b3c4d"). */
  where: string;
  /** 1-based position of the plugin terminal in its view (the N of "terminal N/M"), for the fallback name. */
  terminalIndex?: number | null;
  verdict?: JudgeVerdict | null;
  /** The verdict was made for the agent's current state, not an older one. */
  verdictFresh?: boolean;
  judging?: boolean;
  nudge?: { text: string; fireAt: number } | null;
  lastNudge?: { text: string; at: number } | null;
  /** Rekord sesji z hooków (krok 8); brak = wynik jak przed hookami. */
  session?: DockSessionFacts | null;
}

/** Grupa z faktu hooka: tylko pewny (phaseSrc "hook", certainty "certain") i nie starszy
 *  niż 2 s od ostatniego zapisu transkryptu. null = hook nic nie rozstrzyga (stara logika). */
export function hookBucket(rec: DockSessionFacts | null | undefined, trMtime: number | null): "needs" | "working" | "done" | null {
  if (!rec || rec.phaseSrc !== "hook" || rec.certainty !== "certain" || rec.lastHookAt === null) return null;
  if (rec.lastHookAt < (trMtime ?? 0) - 2000) return null;
  if (rec.phase === "blocked" || rec.phase === "waiting") return "needs";
  if (rec.phase === "working") return "working";
  if (rec.phase === "idle" && rec.lastStop) return "done";
  return null; // ended, idle bez Stop → dzisiejsza logika
}

const HOUR = 3600_000;
const DONE_FOR_MS = 12 * HOUR;   // completed rows older than this drop to Idle
const STALE_MS = 48 * HOUR;      // anything untouched this long is Idle

/** Claude Code shows a dimmed suggestion in an empty prompt ('Try "fix typecheck errors"',
 *  'Try "refactor <file>"', …). It is CLI chrome that leaks into terminal names and
 *  session titles, never a title: any "Try" followed by an opening quote, straight or typographic. */
const CLI_PLACEHOLDER_RE = /^\s*(?:❯\s*)?Try\s+["'\u201C\u201D\u201E\u2018\u2019\u201A\u00AB\u00BB`]/i;
export function isCliPlaceholder(s: string | null | undefined): boolean {
  return typeof s === "string" && CLI_PLACEHOLDER_RE.test(s);
}

/** The name a session gets when nothing better is known: "<folder> · terminal N",
 *  "<folder> · background", "<folder> · terminal" (outside the plugin); without a folder worth naming (none, or a temporary
 *  one — see isTempDir) "Terminal N", "Background session" or "New session". */
export function fallbackDockName(cwdBase: string, where: number | "background" | null): string {
  if (!cwdBase) return where === "background" ? "Background session" : typeof where === "number" && where > 0 ? `Terminal ${where}` : "New session";
  if (where === "background") return `${cwdBase} · background`;
  return typeof where === "number" && where > 0 ? `${cwdBase} · terminal ${where}` : `${cwdBase} · terminal`;
}

/** A name fallbackDockName() made, i.e. not a real title (a resumed terminal must not lock it). */
export function isFallbackDockName(s: string | null | undefined): boolean {
  return !s || s === "New session" || s === "Background session" || /^Terminal \d+$/.test(s)
    || / · (?:terminal(?: \d+)?|background)$/.test(s) || /^New session · /.test(s);
}

/** A temporary folder (macOS /var/folders/…/T, /tmp, /private/tmp, /var/tmp): its name says nothing about the work
 *  (a row called "var/folders/…/<screenshot>.png" or "mc-dock-mars-ab12cd-89"). */
const TEMP_DIR_RE = /^\/?(?:private\/)?(?:var\/folders\/|var\/tmp\/|tmp\/)/;
export function isTempDir(p: string | null | undefined): boolean {
  return typeof p === "string" && TEMP_DIR_RE.test(p.trim());
}

/** How Multiplayer lists name a session (who answers, where an answer goes back, the request card): a short task title,
 *  with the project as a separate label. A leading "<folder> · " is dropped when <folder> is the last segment of the
 *  session's folder (any case); the fallback tails become titles of their own ("terminal 2" → "Terminal 2", "terminal"
 *  → "New session", "background" → "Background session"); Claude's "<folder>-<hex>" title names nothing ("New
 *  session"). Every other name stays as it is. `project` = the folder's last segment, null without a folder or for a
 *  temporary one (see isTempDir). Only a label: the board's names and the stored names do not change
 *  (fallbackDockName / isFallbackDockName stay as they are). */
export function sessionTitle(name: string | null | undefined, cwd: string | null | undefined): { title: string; project: string | null } {
  const dir = typeof cwd === "string" ? cwd.trim() : "";
  const base = dir.split("/").filter(Boolean).pop() ?? "";
  const project = base && !isTempDir(dir) ? base : null;
  const raw = typeof name === "string" ? name.trim() : "";
  const low = raw.toLowerCase();
  const lowBase = base.toLowerCase();
  if (!raw) return { title: "New session", project };
  if (lowBase && low.startsWith(lowBase + "-") && /^[0-9a-f]{2,4}$/.test(low.slice(lowBase.length + 1))) return { title: "New session", project };
  if (!lowBase || !low.startsWith(lowBase + " · ")) return { title: raw, project };
  const tail = raw.slice(base.length + 3).trim();
  const t = tail.toLowerCase();
  const n = /^terminal (\d+)$/.exec(t);
  if (n && Number(n[1]) > 0) return { title: `Terminal ${n[1]}`, project };
  if (!tail || t === "terminal" || n) return { title: "New session", project };
  if (t === "background") return { title: "Background session", project };
  return { title: tail, project };
}

/** One path-like token, quoted or not: "/var/folders/…/x.png", "var/folders/…", "~/Desktop/a.md", "./x", "'/Users/x/x y.png'".
 *  An absolute path needs two segments, so a slash command ("/review", "/process-transcripts") is never one. */
const PATH_TOKEN = String.raw`(?:'(?:~|\.{1,2})?\/[^']*\/[^']*'|"(?:~|\.{1,2})?\/[^"]*\/[^"]*"|(?:~|\.{1,2})\/\S+|\/[^\s/]+\/\S+|(?:private\/)?(?:var\/folders|var\/tmp|tmp)\/\S*)`;
const PATH_ONLY_RE = new RegExp(`^\\s*${PATH_TOKEN}\\s*$`);
const LEADING_PATHS_RE = new RegExp(`^\\s*(?:${PATH_TOKEN}\\s*(?:[-–—:·,]\\s*)?)+`);
/** A file path is never a title: a screenshot dragged into the prompt, or a terminal named after it. */
export function isPathName(s: string | null | undefined): boolean {
  return typeof s === "string" && PATH_ONLY_RE.test(s);
}
/** The words after the paths a prompt starts with ("/var/folders/…/x.png - connect this" → "connect this"); a prompt
 *  that is nothing but paths comes back empty. Text without a leading path comes back as it was. */
export function stripLeadingPaths(s: string | null | undefined): string {
  if (typeof s !== "string") return "";
  const m = LEADING_PATHS_RE.exec(s);
  return m ? s.slice(m[0].length).trim() : s;
}

/** The name a plugin card shows, as the row name of that card in the widget: the terminal's name, also when the user
 *  did not lock it. Empty when it names nothing — empty, a shell's "zsh N", the CLI placeholder, a short id, the agent's
 *  bare binary name or a path — and then the row keeps its own name. */
export function cardTabName(raw: string | null | undefined): string {
  const s = stripLeadingPaths(raw ?? "").replace(/[\u0000-\u001f\u007f-\u009f]/g, " ").replace(/\s+/g, " ").trim();
  if (!s || /^(?:-?zsh|bash|fish|sh|login|terminal)(?: \d+)?$/i.test(s) || /^(?:claude|codex)(?: \d+)?$/i.test(s)
    || /^[0-9a-f]{8}$/.test(s) || isCliPlaceholder(s) || isPathName(s)) return "";
  return s;
}

/** A name recorded earlier (the closed-session memory) checked again: a path, or a name made from a temporary folder,
 *  gives way to the supervisor's topic, else to the fallback. */
export function boardSafeName(name: string, cwd: string, kind: "interactive" | "background" | "terminal", topic?: string | null): string {
  const base = cwd.split("/").filter(Boolean).pop() ?? "";
  const tempBase = isTempDir(cwd) && !!base && name.toLowerCase().startsWith(base.toLowerCase());
  if (name && !isPathName(name) && !tempBase) return name;
  const t = stripLeadingPaths(topic ?? "");
  return t || fallbackDockName(isTempDir(cwd) ? "" : base, kind === "background" ? "background" : null);
}

const REASON_CERTAINTY: Record<string, DockCertainty> = {
  "claude-done": "certain", "claude-prompt": "certain", "cli-idle": "certain", "cli-waiting": "certain",
  "process-exit": "certain", "shell-prompt": "probable", "idle-safety": "guess",
};

export function buildDockAgent(now: number, f: DockFacts): DockAgent {
  const { ca, tr, terminal: term, workflows } = f;
  const t = term?.tracker ?? null;
  const kind: DockAgent["kind"] = ca ? (ca.kind === "background" ? "background" : "interactive") : f.sid ? "interactive" : "terminal";
  const lastActive = Math.max(tr?.mtime ?? 0, t?.lastActivityAt ?? 0, term?.lastStdoutAt ?? 0) || ca?.startedAt || null;
  const rawBase = f.cwd.split("/").filter(Boolean).pop() ?? "";
  // a temporary folder names nothing: the fallback is "Terminal N", not "mc-dock-mars-Ab12Cd · terminal"
  const cwdBase = isTempDir(f.cwd) ? "" : rawBase;

  // Name (owner's order, R6): a name the user gave the terminal → the supervisor's
  // topic → Claude's session title (claude -n) → the first prompt → the terminal's
  // auto name (also taken from the first prompt) → the skill → "<folder> · terminal N"
  // ("<folder> · background"; "New session" without a folder). A plain shell keeps
  // its terminal name. The CLI's empty-prompt placeholder is never a title.
  // Generic = not a title: empty, "zsh N", the CLI placeholder, a short id, "claude", the folder's own name or Claude's
  // "<folder>-<hex>" made from it (any case: Claude lowercases it), and a file path (a screenshot dragged
  // into the first prompt named the row "var/folders/…").
  const lowBase = rawBase.toLowerCase();
  const generic = (s: string | null | undefined) => {
    if (!s || !s.trim() || /^zsh \d+$/.test(s) || isCliPlaceholder(s) || /^[0-9a-f]{8}$/.test(s) || /^claude$/i.test(s) || isPathName(s)) return true;
    const low = s.toLowerCase();
    return !!lowBase && (low === lowBase || (low.startsWith(lowBase + "-") && /^[0-9a-f]{2,4}$/.test(low.slice(lowBase.length + 1))));
  };
  const topic = f.verdict && f.verdict.kind !== "empty" ? f.verdict.topic : "";
  const fallback = kind === "terminal" && term && !isCliPlaceholder(term.name) && !isPathName(term.name) ? term.name
    : fallbackDockName(cwdBase, kind === "background" ? "background" : f.terminalIndex ?? null);
  // a prompt that starts with a dragged path is named by the words after it
  const name = (term?.nameLocked && !generic(term.name) ? term.name
    : [topic, ca?.name, tr?.firstUser, term?.name, term?.skill].map((s) => stripLeadingPaths(s)).find((s) => !generic(s))) || fallback;

  let group: DockAgent["group"];
  let detail: DockAgent["detail"];
  // Faza z hooków (krok 8): pewny fakt z hooka rozstrzyga grupę przed heurystyką CLI.
  const hb = hookBucket(f.session, tr?.mtime ?? null);
  let certainty: DockCertainty | null = ca || hb !== null ? "certain" : null;
  const doneText = () => tr?.lastAssistant || "finished";
  // The tail can be all tool traffic — any prompt or reply anywhere means it has started.
  const started = !!tr && (tr.turns > 0 || !!tr.firstUser || !!tr.lastAssistant || !!tr.lastTool);
  const needs = (): DockAgent["detail"] => {
    const waitTool = hb === "needs" ? f.session?.waitTool?.toolName : null;
    if (waitTool) return { kind: "confirm", text: `allow ${waitTool}?` };
    if (ca?.waitingFor === "dialog open") return { kind: "confirm", text: tr?.lastTool ? `allow ${tr.lastTool}?` : "permission dialog open" };
    if (tr?.question) return { kind: "answer", text: tr.question };
    if (!started) return { kind: "start", text: "waiting for the first prompt" };
    return { kind: "asked", text: tr.lastAssistant || ca?.waitingFor || "needs your input" };
  };
  const bucket = hb ?? (ca?.state === "blocked" || ca?.status === "waiting" ? "needs"
    : ca?.state === "working" || ca?.status === "busy" ? "working"
    : ca?.state === "done" ? "done"
    : ca ? "idle" : null);

  if (bucket === "working") {
    group = "working";
    detail = { kind: "doing", text: tr?.lastTool || "thinking…" };
  } else if (tr?.error && tr.lastEvent === "error") {
    group = "needs";
    detail = { kind: "error", text: tr.error };
  } else if (bucket === "needs") {
    group = "needs";
    detail = needs();
  } else if (bucket === "done") {
    group = "done";
    detail = { kind: "done", text: doneText() };
  } else if (bucket === "idle") {
    if (!tr || !started) { group = "idle"; detail = { kind: "start", text: "send a prompt to start" }; }
    else if (tr.question) { group = "needs"; detail = { kind: "answer", text: tr.question }; certainty = "probable"; }
    else { group = "done"; detail = { kind: "done", text: doneText() }; }
  } else if (t && t.status !== "dismissed") {
    // No CLI record (Codex, or Claude not registered yet) — the terminal tracker decides.
    certainty = t.reason ? (REASON_CERTAINTY[t.reason] ?? null) : null;
    const line = term?.lastLine ?? "";
    // Claude (or Codex) exited and the shell prompt is back: a plain terminal again.
    const shellAgain = !f.sid && (t.reason === "shell-prompt" || t.reason === "process-exit") && t.status !== "working";
    if (shellAgain) { group = "terminal"; detail = { kind: "shell", text: line }; certainty = null; }
    else if (t.status === "working") { group = "working"; detail = { kind: "doing", text: line || "working…" }; }
    else if (t.status === "waiting") { group = "needs"; detail = tr ? needs() : { kind: "asked", text: line || "needs your input" }; }
    else { group = "done"; detail = { kind: "done", text: tr?.lastAssistant || line || "finished" }; }
  } else if (kind === "terminal") {
    group = "terminal";
    detail = { kind: "shell", text: term?.lastLine ?? "" };
  } else {
    group = "idle";
    detail = tr?.lastAssistant ? { kind: "done", text: tr.lastAssistant } : { kind: "start", text: "send a prompt to start" };
  }

  // The supervisor read the whole conversation — its verdict on the current
  // state beats the heuristics above (a live turn stays Working regardless).
  const v = f.verdictFresh ? f.verdict : null;
  // Fakt z hooka nowszy niż werdykt jest chroniony jak żywa tura: werdykt nie zmienia grupy.
  const hookNewer = hb !== null && !!v && (f.session?.lastHookAt ?? 0) > v.at;
  if (v && group !== "terminal" && !hookNewer) {
    const ask = v.question || v.now;
    switch (v.kind) {
      case "done_verified":
        if (group !== "working") { group = "done"; detail = { kind: "done", text: v.now }; certainty = "certain"; }
        break;
      case "done_claimed":
        if (group !== "working") { group = "done"; detail = { kind: "claimed", text: v.now }; certainty = "probable"; }
        break;
      case "needs_decision": group = "needs"; detail = { kind: "decide", text: ask }; certainty = "certain"; break;
      case "needs_permission": group = "needs"; detail = { kind: "confirm", text: ask }; certainty = "certain"; break;
      case "needs_input": group = "needs"; detail = { kind: "answer", text: ask }; certainty = "certain"; break;
      case "stuck": group = "needs"; detail = { kind: "stuck", text: v.now }; certainty = "certain"; break;
      case "error": group = "needs"; detail = { kind: "error", text: v.now }; certainty = "certain"; break;
      case "empty": if (group !== "working") group = "idle"; break;
    }
  }

  // Turn ended by a Stop that reported a background command still running: an ordinary finished row with a note
  // instead of the last reply, until the next Stop (the <task-notification> turn) or the time limit.
  if (hb === "done" && (group === "done" || group === "idle") && f.session && backgroundRunning(f.session, now)) {
    detail = { kind: "done", text: BACKGROUND_NOTE };
  }

  // Completed and already looked at (tapped on the board, dismissed in the
  // sidebar) → Idle; completed long ago → Idle; anything stale → Idle.
  const age = lastActive ? now - lastActive : null;
  if (group === "done" && ((lastActive && f.seenAt > lastActive) || t?.status === "dismissed")) group = "idle";
  if (group === "done" && age !== null && age > DONE_FOR_MS) group = "idle";
  if (group === "needs" && age !== null && age > STALE_MS) group = "idle";

  const model = (tr?.model ?? "").replace(/^claude-/, "").replace(/-(\d+)-(\d+)(-\d{8})?$/, " $1.$2").replace(/-\d{8}$/, "");
  const meta = [f.where, term?.skill ? `/${term.skill}` : "", model, f.cwd !== f.vaultPath ? cwdBase : ""].filter(Boolean).join(" · ");

  return {
    id: f.id,
    sessionId: f.sid,
    name,
    glyphSvg: term?.glyphSvg ?? "",
    group,
    kind,
    detail,
    meta,
    certainty: group === "done" || group === "needs" ? certainty : null,
    ageMs: age,
    elapsedMs: group === "working" ? now - (tr?.lastUserAt ?? t?.stateChangedAt ?? lastActive ?? now) : null,
    inPlugin: !!term,
    active: !!term?.active,
    workflows,
    where: f.where,
    verdict: v?.kind ?? null,
    verdictAt: v?.at ?? null,
    // The supervisor's own words, for the master tab's report bubbles. Same
    // freshness rule as `verdict`: a verdict on an older state says nothing
    // about what the agent needs now, and an "empty" verdict has no words.
    report: v && v.kind !== "empty" ? { topic: v.topic, now: v.now, question: v.question } : null,
    judging: !!f.judging,
    empty: !term && group !== "working" && (!started || v?.kind === "empty"),
    nudge: f.nudge ?? null,
    lastNudge: f.lastNudge ?? null,
    // Cached transcripts do not advance on a quiet session. Age the timeline at
    // response time, so old sparks disappear without inventing polling activity.
    activity: (tr?.activity ?? []).filter((at) => at >= now - 30 * 60_000 && at <= now),
    errors: (tr?.errors ?? []).filter((at) => at >= now - 30 * 60_000 && at <= now),
    feed: (tr?.feed ?? []).filter((event) => event.at >= now - 30 * 60_000 && event.at <= now),
    activityTruncated: !!tr?.activityTruncated,
    networkError: !!tr?.networkError && tr?.lastEvent === "error",
    // Lista zadań agenta (K0-57): tylko ≥ 2 pozycje (parser zwraca null poniżej), kopia — wiersz nie dzieli obiektu z cache transkryptu.
    tasks: tr?.tasks ? { ...tr.tasks } : null,
    cwd: f.cwd,
    model,
    lastActive,
    // Live rows; closed ones come from the board's memory (dock-sessions.ts).
    closed: false,
    closedAt: null,
    resumable: false,
  };
}

/** Wiersz Codexa pochodzi z hooków, niezależnie od listy `claude agents`.
 *  Zapisany stan po restarcie nie jest dowodem trwającej pracy.
 *  `verdict`: werdykt Glauki dla bieżącego stanu pliku sesji (wołający sprawdza sygnaturę); daje temat i stan wiersza
 *  według tych samych reguł co dla Claude Code, ale nie wypiera pytania z hooka ani z pliku sesji. */
export function buildCodexDockAgent(now: number, rec: SessionRec, seenAt = 0, rolloutActivity = 0, action?: CodexAction,
  verdict?: JudgeVerdict | null): DockAgent | null {
  // Nowszy start, Stop lub przerwanie unieważnia odczyt poprzedniej tury.
  if (action && (action.at < (rec.turnStartedAt ?? 0) || action.at <= (rec.lastStop?.at ?? 0)
      || (rec.phase === "idle" && rec.phaseSrc !== "restored" && action.at < rec.lastEventAt))) action = undefined;
  const activityAt = Math.max(rec.lastHookAt ?? 0, rec.lastEventAt, rolloutActivity, action?.at ?? 0);
  if (rec.agent !== "codex" || rec.phase === "ended" || activityAt <= 0 || (!action && now - activityAt > STALE_MS)) return null;
  // Po restarcie usługi zapisany koniec tury obowiązuje do następnego zdarzenia, a zapisana praca tylko wtedy, gdy plik
  // rozmowy pokazuje aktywność w tej turze. Zapisane okno zgody nie: mogło zostać zamknięte, gdy usługa nie działała.
  const restored = rec.phaseSrc === "restored" && (rec.phase === "working"
    ? rec.turnStartedAt !== null && rolloutActivity >= rec.turnStartedAt
    : rec.phase === "idle" && rec.lastStop !== null);
  const hooked = rec.phaseSrc === "hook" || rec.phaseSrc === "rollout" || restored;
  // Brak końca tury po zamknięciu klienta nie dowodzi dalszej pracy.
  const quiet = rec.phase === "working" && now - activityAt >= 30 * 60_000;
  const needs = hooked && (rec.phase === "waiting" || rec.phase === "blocked");
  const working = hooked && rec.phase === "working" && !quiet;
  const done = hooked && rec.phase === "idle" && rec.lastStop !== null
    && (rec.turnStartedAt === null || rec.lastStop.at >= rec.turnStartedAt);
  const ca: ClaudeAgentInfo = {
    sessionId: rec.sid, shortId: null, name: rec.title || "Codex", kind: "interactive",
    state: working ? "working" : needs ? "blocked" : done ? "done" : null,
    status: working ? "busy" : needs ? "waiting" : "idle", waitingFor: rec.detail || null,
    cwd: rec.cwd || "", pid: rec.pid, startedAt: activityAt,
  };
  const a = buildDockAgent(now, { id: `c:${rec.sid}`, sid: rec.sid, ca, tr: null,
    workflows: [], cwd: ca.cwd, vaultPath: "", seenAt, where: "Codex", session: hooked && (working || needs || done) ? rec : null });
  const topic = verdict && verdict.kind !== "empty" ? verdict.topic.trim() : "";
  a.name = boardSafeName(topic || rec.title || "Codex", ca.cwd, "interactive");
  a.provider = "codex";
  a.model = rec.model || "";
  a.meta = ["Codex", a.model].filter(Boolean).join(" · ");
  a.lastActive = activityAt;
  a.ageMs = Math.max(0, now - activityAt);
  a.elapsedMs = working && rec.turnStartedAt !== null ? Math.max(0, now - rec.turnStartedAt) : null;
  a.empty = hooked && rec.phase === "idle" && rec.turnStartedAt === null && rec.lastStop === null;
  a.certainty = needs || done ? rec.certainty : null;
  if (needs) a.detail = { kind: "confirm", text: rec.waitTool?.toolName ? `allow ${rec.waitTool.toolName}?` : "needs your input" };
  if (done) a.detail = { kind: "done", text: rec.lastStop?.messageHead || "finished" };
  if (quiet) a.detail = { kind: "start", text: "No recent session activity" };
  else if (!hooked) a.detail = { kind: "start", text: "Waiting for session activity" };
  if (needs || action) {
    a.group = "needs";
    a.pendingCodexAction = needs ? rec.lastEventAt : action!.at;
    a.elapsedMs = null;
    a.empty = false;
    if (action && !needs) {
      a.detail = { kind: action.kind === "question" ? "answer" : "asked", text: action.text };
      a.certainty = action.kind === "question" ? "certain" : "probable";
    }
  }
  // Fakt z hooka nowszy niż werdykt i pytanie czekające na człowieka wygrywają z werdyktem (jak dla Claude Code).
  if (verdict && !needs && !action && (rec.lastHookAt ?? 0) <= verdict.at) {
    a.verdict = verdict.kind;
    a.verdictAt = verdict.at;
    a.report = verdict.kind !== "empty" ? { topic: verdict.topic, now: verdict.now, question: verdict.question } : null;
    applyVerdict(a, verdict);
  }
  a.canPrompt = false;
  a.canRetry = false;
  return a;
}

/** Grupa, opis i pewność wiersza z werdyktu Glauki (te same reguły co w `buildDockAgent`; żywa tura zostaje Working).
 *  Werdykt „skończone” nie podnosi wiersza, który już jest Idle (obejrzany albo dawno skończony). */
function applyVerdict(a: DockAgent, v: JudgeVerdict): void {
  const ask = v.question || v.now;
  switch (v.kind) {
    case "done_verified":
      if (a.group === "done") { a.detail = { kind: "done", text: v.now }; a.certainty = "certain"; }
      break;
    case "done_claimed":
      if (a.group === "done") { a.detail = { kind: "claimed", text: v.now }; a.certainty = "probable"; }
      break;
    case "needs_decision": a.group = "needs"; a.detail = { kind: "decide", text: ask }; a.certainty = "certain"; break;
    case "needs_permission": a.group = "needs"; a.detail = { kind: "confirm", text: ask }; a.certainty = "certain"; break;
    case "needs_input": a.group = "needs"; a.detail = { kind: "answer", text: ask }; a.certainty = "certain"; break;
    case "stuck": a.group = "needs"; a.detail = { kind: "stuck", text: v.now }; a.certainty = "certain"; break;
    case "error": a.group = "needs"; a.detail = { kind: "error", text: v.now }; a.certainty = "certain"; break;
    case "empty": if (a.group !== "working") a.group = "idle"; break;
  }
  if (a.group === "needs" || a.group === "idle") a.elapsedMs = null;
}

/** One row per Claude session id: a live process beats a stale record, busy beats idle. */
export function dedupeClaudeAgents(list: ClaudeAgentInfo[]): Map<string, ClaudeAgentInfo> {
  const rank = (a: ClaudeAgentInfo) =>
    (a.pid ? 4 : 0) + (a.status === "busy" ? 2 : a.status === "waiting" ? 1 : 0) + (a.startedAt ?? 0) / 1e14;
  const out = new Map<string, ClaudeAgentInfo>();
  for (const a of list) {
    const prev = out.get(a.sessionId);
    if (!prev || rank(a) > rank(prev)) out.set(a.sessionId, a);
  }
  return out;
}

/** After a run's record says it ended, the session that launched it gets the result as a task notification and starts a turn of
 *  its own within seconds. Until its transcript moves past the end (at most this long) the row stays Working, so a watched agent
 *  does not raise "done" in that gap and then again after its summary turn (FOCUS-WF 14.11). */
export const WORKFLOW_SETTLE_MS = 30_000;

/** The session's own turn ended, but a workflow it launched still runs, or ended less than WORKFLOW_SETTLE_MS ago (its result is on
 *  the way to the session): the row is not Done yet (finalizeDockAgents) and the supervisor does not judge that pause (DockCore.consider). */
export function workflowHolds(runs: WorkflowRun[], now: number): boolean {
  return runs.some((r) => r.state === "running" || (typeof r.endedAt === "number" && r.endedAt <= now && now - r.endedAt < WORKFLOW_SETTLE_MS));
}

/** Final pass over all rows: a workflow run shows once (a session and its
 *  forks/resumes can both see it — freshest row keeps it), and a session whose
 *  workflow is still running stays on the Working list even when its own turn ended —
 *  also for WORKFLOW_SETTLE_MS after the run's end while the session has not moved since. */
export function finalizeDockAgents(agents: DockAgent[], now: number = Date.now()): DockAgent[] {
  const seen = new Set<string>();
  const sorted = agents.slice().sort((x, y) => (x.ageMs ?? 1e15) - (y.ageMs ?? 1e15));
  for (const a of sorted) {
    a.workflows = a.workflows.filter((r) => !seen.has(r.id) && !!seen.add(r.id));
    if (a.group === "working" || a.group === "needs") continue;
    const live = a.workflows.find((r) => r.state === "running");
    const ending = live ? null : a.workflows.find((r) => typeof r.endedAt === "number" && r.endedAt <= now
      && now - r.endedAt < WORKFLOW_SETTLE_MS && (a.lastActive ?? 0) <= r.endedAt);
    const run = live ?? ending;
    if (run) {
      a.group = "working";
      a.detail = { kind: "doing", text: live ? `workflow ${run.name} · ${run.done}/${run.total}` : `workflow ${run.name} · finishing` };
      a.elapsedMs = now - run.startedAt;
      a.certainty = null;
    }
  }
  return agents;
}
