/** Agent state machine — Working → To Review → Dismissed transitions.
 *
 *  Zero Obsidian dependencies. Session type is loose (`TrackableSession`) to avoid
 *  pulling xterm.js or child_process types into shared. The plugin's TerminalSession
 *  and the app's TerminalSession both satisfy this shape via structural typing. */

export const MIN_DWELL_MS = 5000;        // minimum time in any state before transition
export const IDLE_PROMPT_MS = 8000;      // idle + prompt visible → to-review
export const IDLE_SAFETY_MS = 30000;     // idle safety net → to-review regardless
export const REVIVE_BYTES = 200;         // bytes needed to revive from to-review
export const REVIVE_WINDOW_MS = 5000;    // window for revive byte counting
export const AUTO_DETECT_WINDOW_MS = 8000; // window for auto-detect
export const EXT_WAITING_MIN_AGE_MS = 2000; // registry "waiting" must persist before surfacing
export const EXT_IDLE_MIN_AGE_MS = 8000;    // registry "idle" must persist before → to-review
/** R3 S7: a short turn (e.g. after changing effort) must not come back to TO REVIEW:
 *  a turn shorter than this ends as `dismissed`, not `to-review`. Same threshold as the daemon's attentionMinTurnMs. */
export const SHORT_TURN_MS = 60_000;
/** Tidy model: an unseen TO REVIEW card stays at most this long, then the panel shows it in STANDBY.
 *  View only — the tracker status stays `to-review` (the daemon must not read the expiry as "seen"). Same default as the
 *  daemon's `tidy.unseenDoneMs`. */
export const REVIEW_MAX_MS = 2 * 3_600_000;

/** A TO REVIEW card older than `maxMs` (0 = never expires) — the panel moves it to STANDBY. */
export function reviewExpired(t: Pick<TrackedSession, "status" | "stateChangedAt">, now: number, maxMs: number = REVIEW_MAX_MS): boolean {
  return t.status === "to-review" && maxMs > 0 && now - t.stateChangedAt >= maxMs;
}

/** Why a session left "working" — lets hosts tell a confirmed finish from a
 *  silence-based guess. Certain: claude-done, claude-prompt, cli-idle,
 *  process-exit. Probable: shell-prompt. Guess: idle-safety. */
export type TransitionReason =
  | "claude-done"    // ✻ completion marker in the buffer
  | "claude-prompt"  // idle at Claude Code's ❯ input prompt
  | "shell-prompt"   // idle at a bare shell prompt
  | "idle-safety"    // no output for IDLE_SAFETY_MS, nothing else matched
  | "process-exit"   // the PTY process exited
  | "cli-idle"       // Claude CLI registry / hook reported a finished turn
  | "cli-waiting";   // Claude CLI registry / hook reported it is blocked on the user

export interface TrackedSession {
  sessionId: number;
  skillName: string;
  startedAt: number;
  lastActivityAt: number;
  status: "working" | "to-review" | "dismissed" | "waiting";
  stateChangedAt: number;
  recentOutputBytes: number;
  outputWindowStart: number;
  /** Reason of the last transition into to-review / waiting; null while working. */
  reason?: TransitionReason | null;
  /** R3 S7: when the session last entered `working` (ms epoch); absent = unknown (no short-turn rule). */
  workingSince?: number;
}

export interface AgentTrackerOptions {
  /** R3 S7: minimum turn length for a TO REVIEW card (ms, read on every transition; 0 = rule off). Default 60 000. */
  minTurnMs?: () => number;
  /** Tidy model (16.11): how long an unseen TO REVIEW card stays before the panel shows it in STANDBY (ms; 0 = never). Default REVIEW_MAX_MS. */
  reviewMaxMs?: () => number;
}

/** Minimal session shape needed by the tracker. Structural typing matches any
 *  TerminalSession implementation that exposes these fields. */
export interface TrackableSession {
  id: number;
  name: string;
  _lastStdoutAt: number;
  terminal: any;  // xterm.js Terminal
  process: any;   // Node ChildProcess
  /** Claude Code session UUID, when bound — lets hosts match registry entries. */
  claudeSessionId?: string | null;
}

export class AgentTracker {
  tracked: TrackedSession[] = [];
  private listeners: Map<number, (data: Buffer) => void> = new Map();
  private exitListeners: Map<number, () => void> = new Map();
  /** Per-session timestamp of the last hook-driven transition — used to drop
   *  registry statuses that predate it (the registry file lags hook events). */
  private hookStatusAt: Map<number, number> = new Map();
  private onChange: () => void;
  private readonly minTurnMs: () => number;
  private readonly reviewMaxMs: () => number;

  constructor(onChange: () => void, opts: AgentTrackerOptions = {}) {
    this.onChange = onChange;
    this.minTurnMs = opts.minTurnMs ?? (() => SHORT_TURN_MS);
    this.reviewMaxMs = opts.reviewMaxMs ?? (() => REVIEW_MAX_MS);
  }

  /** R3 S7: a working session finished its turn. A known turn shorter than `minTurnMs()` ends as `dismissed`
   *  (reason kept) — a short `/effort` turn does not put the agent back into TO REVIEW. `process-exit` always
   *  lands in to-review; an unknown turn start behaves as before. */
  private endTurn(t: TrackedSession, reason: TransitionReason, now: number): void {
    t.status = reason !== "process-exit" && this.isShort(t, now) ? "dismissed" : "to-review";
    t.stateChangedAt = now;
    t.reason = reason;
    t.recentOutputBytes = 0;
  }

  private isShort(t: TrackedSession, now: number): boolean {
    if (typeof t.workingSince !== "number") return false;
    let min: number;
    try { min = this.minTurnMs(); } catch { min = SHORT_TURN_MS; }
    if (!(typeof min === "number" && Number.isFinite(min) && min > 0)) return false;
    return now - t.workingSince < min;
  }

  stop() {
    this.listeners.clear();
    this.exitListeners.clear();
  }

  track(session: TrackableSession, skillName: string) {
    this.untrack(session);

    const now = Date.now();
    const entry: TrackedSession = {
      sessionId: session.id,
      skillName,
      startedAt: now,
      lastActivityAt: now,
      status: "working",
      stateChangedAt: now,
      recentOutputBytes: 0,
      outputWindowStart: now,
      workingSince: now,
    };
    this.tracked.push(entry);
    this.attachListeners(session, entry);
    this.onChange();
  }

  private attachListeners(session: TrackableSession, entry: TrackedSession) {
    const stdoutListener = (data: Buffer) => {
      const t = this.tracked.find((tr) => tr.sessionId === entry.sessionId);
      if (!t) return;
      t.lastActivityAt = Date.now();
      t.recentOutputBytes += data.length;
    };
    session.process.stdout?.on("data", stdoutListener);
    this.listeners.set(session.id, stdoutListener);

    const exitListener = () => {
      const t = this.tracked.find((tr) => tr.sessionId === entry.sessionId);
      if (t && (t.status === "working" || t.status === "waiting")) {
        this.endTurn(t, "process-exit", Date.now());
        this.onChange();
      }
    };
    session.process.on("exit", exitListener);
    this.exitListeners.set(session.id, exitListener);
  }

  untrack(sessionOrId: TrackableSession | number) {
    const sessionId = typeof sessionOrId === "number" ? sessionOrId : sessionOrId.id;
    const session = typeof sessionOrId === "number" ? null : sessionOrId;

    const stdoutListener = this.listeners.get(sessionId);
    const exitListener = this.exitListeners.get(sessionId);
    if (session) {
      try {
        if (stdoutListener) session.process.stdout?.removeListener("data", stdoutListener);
      } catch {}
      try {
        if (exitListener) session.process.removeListener("exit", exitListener);
      } catch {}
    }

    this.tracked = this.tracked.filter((t) => t.sessionId !== sessionId);
    this.listeners.delete(sessionId);
    this.exitListeners.delete(sessionId);
    this.hookStatusAt.delete(sessionId);
    this.onChange();
  }

  dismiss(sessionId: number) {
    const t = this.tracked.find((t) => t.sessionId === sessionId);
    if (t) {
      t.status = "dismissed";
      t.stateChangedAt = Date.now();
      this.onChange();
    }
  }

  getWorking(): TrackedSession[] {
    return this.tracked.filter((t) => t.status === "working");
  }

  /** Tidy model (16.11): this TO REVIEW card waited unseen past `reviewMaxMs()` — the panel shows it in STANDBY (view only). */
  isReviewExpired(t: Pick<TrackedSession, "status" | "stateChangedAt">, now: number = Date.now()): boolean {
    let max: number;
    try { max = this.reviewMaxMs(); } catch { max = REVIEW_MAX_MS; }
    return reviewExpired(t, now, max);
  }

  getToReview(): TrackedSession[] {
    return this.tracked.filter((t) => t.status === "to-review");
  }

  getWaiting(): TrackedSession[] {
    return this.tracked.filter((t) => t.status === "waiting");
  }

  /** Read status for a given session id, or undefined if not tracked */
  getStatus(sessionId: number): TrackedSession["status"] | undefined {
    return this.tracked.find((t) => t.sessionId === sessionId)?.status;
  }

  /** Read the TrackedSession entry for a given session id (exposes skillName, lastActivityAt) */
  getTracked(sessionId: number): TrackedSession | undefined {
    return this.tracked.find((t) => t.sessionId === sessionId);
  }

  /** Start tracking a session with an externally-determined status (registry-driven). */
  private trackExternal(session: TrackableSession, status: TrackedSession["status"]): TrackedSession {
    const now = Date.now();
    const entry: TrackedSession = {
      sessionId: session.id,
      skillName: session.name,
      startedAt: now,
      lastActivityAt: now,
      status,
      stateChangedAt: now,
      recentOutputBytes: 0,
      outputWindowStart: now,
      // R3 S7: first sighting of a session that is already working — its turn start is unknown (e.g. plugin reload
      // mid-turn), so no `workingSince` and no short-turn rule for this turn (contract: unknown length → as before).
    };
    this.tracked.push(entry);
    this.attachListeners(session, entry);
    return entry;
  }

  /** Authoritative status from the Claude CLI registry (~/.claude/sessions/).
   *  Called by the host when a live registry entry exists for the session's
   *  claudeSessionId — the CLI's own reporting wins over buffer heuristics,
   *  bypassing MIN_DWELL (the age thresholds provide the hysteresis instead).
   *  statusAgeMs = now - statusUpdatedAt of the registry entry.
   *  source "hook" marks deep-integration hook events (instant, fresher than
   *  the registry file) — a registry "busy" written BEFORE the last hook
   *  transition is stale and must not revive the session the hook just moved. */
  applyExternalStatus(
    session: TrackableSession,
    ext: "busy" | "idle" | "waiting",
    statusAgeMs: number,
    source: "registry" | "hook" = "registry",
  ) {
    const now = Date.now();
    const t = this.tracked.find((tr) => tr.sessionId === session.id);
    if (source === "hook") {
      this.hookStatusAt.set(session.id, now);
    } else if (ext === "busy") {
      const hookAt = this.hookStatusAt.get(session.id);
      if (hookAt !== undefined && now - statusAgeMs <= hookAt) return; // stale pre-hook busy
    }

    if (ext === "busy") {
      if (!t) {
        // Auto-track: the CLI says it's busy even if buffer heuristics never fired.
        this.trackExternal(session, "working");
        this.onChange();
      } else if (t.status !== "working") {
        // Revive from to-review / dismissed / waiting.
        if (t.status !== "waiting" || typeof t.workingSince !== "number") t.workingSince = now;
        t.status = "working";
        t.stateChangedAt = now;
        t.reason = null;
        t.recentOutputBytes = 0;
        this.onChange();
      }
      return;
    }

    if (ext === "waiting") {
      if (statusAgeMs < EXT_WAITING_MIN_AGE_MS) return; // ignore momentary flicker
      if (!t) {
        // Claude is blocked on the user — surface it even if the busy phase was missed.
        this.trackExternal(session, "waiting").reason = "cli-waiting";
        this.onChange();
      } else if (t.status !== "waiting" && t.status !== "dismissed") {
        t.status = "waiting";
        t.stateChangedAt = now;
        t.reason = "cli-waiting";
        t.recentOutputBytes = 0;
        this.onChange();
      }
      return;
    }

    // ext === "idle" — a finished turn. Untracked/never-busy session → no card
    // (a freshly opened prompt shouldn't create review noise).
    if (statusAgeMs < EXT_IDLE_MIN_AGE_MS) return;
    if (!t) return;
    if (t.status === "working") {
      this.endTurn(t, "cli-idle", now);
      this.onChange();
    } else if (t.status === "waiting") {
      t.status = "to-review";
      t.stateChangedAt = now;
      t.reason = "cli-idle";
      t.recentOutputBytes = 0;
      this.onChange();
    }
  }

  /** Read recent non-empty lines from terminal buffer (public helper used by snapshot capture) */
  readRecentLines(session: TrackableSession, count: number): string[] {
    return this.getRecentLines(session, count);
  }

  /** Read recent non-empty lines from terminal buffer */
  private getRecentLines(session: TrackableSession, count: number): string[] {
    const buf = session.terminal.buffer.active;
    const lines: string[] = [];
    for (let i = buf.length - 1; i >= Math.max(0, buf.length - 50) && lines.length < count; i--) {
      const line = buf.getLine(i)?.translateToString(true)?.trim();
      if (line) lines.push(line);
    }
    return lines;
  }

  /** Check if the terminal shows a bare shell prompt (NOT Claude Code's prompt) */
  private isShellPrompt(session: TrackableSession): boolean {
    const lines = this.getRecentLines(session, 5);
    if (lines.length === 0) return false;
    const last = lines[0];

    if (this.hasClaudeTuiMarkers(lines)) return false;

    if (/[$%#]\s*$/.test(last)) return true;
    if (/^➜\s/.test(last)) return true;
    if (/^\S+@\S+[^╭╰]*[$%#]\s*$/.test(last)) return true;

    return false;
  }

  /** Check if Claude Code output contains a completion marker */
  private hasClaudeCompletionMarker(lines: string[]): boolean {
    for (const line of lines) {
      if (/✻\s*(Cooked for|Done|Completed)/.test(line)) return true;
      if (/^✻\s/.test(line)) return true;
    }
    return false;
  }

  /** Check if Claude Code TUI markers are present in buffer lines */
  private hasClaudeTuiMarkers(lines: string[]): boolean {
    for (const line of lines) {
      if (/^[╭╰│]/.test(line)) return true;
      if (/Allow\?\s*\[/.test(line)) return true;
      if (/Welcome to Claude/.test(line)) return true;
      if (/^❯\s/.test(line)) return true;
    }
    return false;
  }

  /** Check if the terminal is idle at Claude Code's input prompt (❯).
   *  This means Claude finished its task and is waiting for the next user message. */
  private isAtClaudePrompt(session: TrackableSession): boolean {
    const lines = this.getRecentLines(session, 5);
    if (lines.length === 0) return false;
    const last = lines[0];
    if (/^❯\s*$/.test(last)) return true;
    if (/^❯/.test(last) && last.length < 10) return true;
    return false;
  }

  /** Check if Claude Code appears active in the terminal buffer */
  private isClaudeCodeActive(session: TrackableSession): boolean {
    return this.hasClaudeTuiMarkers(this.getRecentLines(session, 30));
  }

  /** Single unified poll — called from host view every 5s */
  pollWithSessions(sessions: TrackableSession[]) {
    let changed = false;
    const now = Date.now();
    const trackedIds = new Set(this.tracked.map((t) => t.sessionId));

    // --- Auto-detect: untracked sessions with Claude TUI visible + recent output ---
    for (const session of sessions) {
      if (trackedIds.has(session.id)) continue;
      if (session._lastStdoutAt === 0 || now - session._lastStdoutAt > AUTO_DETECT_WINDOW_MS) continue;
      if (!this.isClaudeCodeActive(session)) continue;

      const entry: TrackedSession = {
        sessionId: session.id,
        skillName: session.name,
        startedAt: now,
        lastActivityAt: now,
        status: "working",
        stateChangedAt: now,
        recentOutputBytes: 0,
        outputWindowStart: now,
        // R3 S7: auto-detected mid-turn — turn start unknown, no `workingSince` (no short-turn rule for this turn).
      };
      this.tracked.push(entry);
      trackedIds.add(session.id);
      this.attachListeners(session, entry);
      changed = true;
    }

    // --- State transitions for tracked sessions ---
    for (const t of this.tracked) {
      const dwellMs = now - t.stateChangedAt;

      if (now - t.outputWindowStart > REVIVE_WINDOW_MS) {
        t.recentOutputBytes = 0;
        t.outputWindowStart = now;
      }

      if (t.status === "working") {
        if (dwellMs < MIN_DWELL_MS) continue;
        const idleMs = now - t.lastActivityAt;
        const session = sessions.find((s) => s.id === t.sessionId);
        if (!session) continue;

        if (idleMs > 2000) {
          const tailLines = this.getRecentLines(session, 15);
          if (this.hasClaudeCompletionMarker(tailLines)) {
            this.endTurn(t, "claude-done", now);
            changed = true;
            continue;
          }
        }

        if (idleMs > IDLE_PROMPT_MS && this.isAtClaudePrompt(session)) {
          this.endTurn(t, "claude-prompt", now);
          changed = true;
        }
        else if (idleMs > IDLE_PROMPT_MS && this.isShellPrompt(session)) {
          this.endTurn(t, "shell-prompt", now);
          changed = true;
        }
        else if (idleMs > IDLE_SAFETY_MS) {
          this.endTurn(t, "idle-safety", now);
          changed = true;
        }
      }
      else if (t.status === "to-review") {
        if (dwellMs < MIN_DWELL_MS) continue;
        const session = sessions.find((s) => s.id === t.sessionId);
        if (!session) continue;

        if (t.recentOutputBytes > REVIVE_BYTES && this.isClaudeCodeActive(session)) {
          t.status = "working";
          t.stateChangedAt = now;
          t.workingSince = now;
          t.reason = null;
          t.recentOutputBytes = 0;
          changed = true;
        }
      }
      else if (t.status === "dismissed") {
        if (dwellMs < MIN_DWELL_MS) continue;
        const session = sessions.find((s) => s.id === t.sessionId);
        if (!session) continue;

        const recentlyActive = session._lastStdoutAt > 0 && now - session._lastStdoutAt < AUTO_DETECT_WINDOW_MS;
        if (recentlyActive && this.isClaudeCodeActive(session)) {
          t.status = "working";
          t.stateChangedAt = now;
          t.workingSince = now;
          t.reason = null;
          t.recentOutputBytes = 0;
          changed = true;
        }
      }
      else if (t.status === "waiting") {
        // Fallback only — waiting is normally registry-driven; this branch is
        // reached when the registry entry vanished mid-wait (process exit is
        // handled by the exit listener). Revive on output, decay on shell prompt.
        if (dwellMs < MIN_DWELL_MS) continue;
        const session = sessions.find((s) => s.id === t.sessionId);
        if (!session) continue;

        if (t.recentOutputBytes > REVIVE_BYTES && this.isClaudeCodeActive(session)) {
          t.status = "working";
          t.stateChangedAt = now;
          t.reason = null;
          t.recentOutputBytes = 0;
          changed = true;
        }
        else if (this.isShellPrompt(session)) {
          t.status = "to-review";
          t.stateChangedAt = now;
          t.reason = "shell-prompt";
          t.recentOutputBytes = 0;
          changed = true;
        }
      }
    }

    if (changed) this.onChange();
  }
}
