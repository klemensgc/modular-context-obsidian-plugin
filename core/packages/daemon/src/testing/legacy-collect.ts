/** Wyrocznia parzystości kroku 8: kopia dawnego kleju tablicy z main.ts pluginu
 *  (collectDockAgents, listDockAgents, dockConsider, dockPlanNudge, dockInputReady,
 *  canRetryDockAgent — stan z HEAD 84c51ee) z akcesorami Obsidiana zamienionymi na dane
 *  fixture'a. Logika przepisana 1:1; każda zamiana opisana komentarzem „ZAMIANA".
 *  Tylko dla testów — nie importować w kodzie runtime.
 *
 *  Dawna ścieżka nie daje się uruchomić bez Obsidiana (TerminalView, getLeavesOfType,
 *  getIcon, bufor xterm), więc zamiast zrzutu z żywej wtyczki porównujemy DockCore z tą
 *  wyrocznią na tych samych danych (fixture'y scenariuszy + generowana macierz). */
import { NUDGE_DELAY_MS, NUDGE_DENY, NUDGE_MAX_CHARS } from "@mc/shared";
import type { ClaudeAgentInfo, TranscriptInfo } from "../core/claude-agents";
import type { DockAgent, DockGroup, DockMasterSettings } from "../core/dock-server";
import type { DockConnection } from "../core/connection";
import { buildDockAgent, dedupeClaudeAgents, finalizeDockAgents, workflowHolds, type DockTerminalFacts } from "../core/dock-model";
import type { DockSessionRegistry } from "../core/dock-sessions";
import type { HostApp } from "../core/host-app";
import type { JudgeRequest, JudgeVerdict } from "../core/judge";
import type { WorkflowRun } from "../core/workflows";
import type { FakeSession, FakeView } from "./fake-host";

/** Wszystko, co dawny klej czytał ze świata, w postaci danych. */
export interface DockFixture {
  name: string;
  now: number;
  vaultPath: string;
  /** Surowe `claude agents --json` w kolejności. */
  claude: ClaudeAgentInfo[];
  feedOk: boolean;
  lastSuccessAt: number;
  /** transcript() per sid (null = brak pliku). */
  transcripts: Record<string, TranscriptInfo | null>;
  runs: Record<string, WorkflowRun[]>;
  verdicts: Record<string, JudgeVerdict>;
  judging: string[];
  judgeDir: string;
  commanderCwd: string | null;
  seen: Record<string, number>;
  nudgeLog: Record<string, { text: string; at: number }>;
  archived: Record<string, DockGroup>;
  master: DockMasterSettings;
  showClosed: boolean;
  /** hostOf(pid) — łańcuch pidów, aplikacja, tty. */
  hosts: Record<number, HostApp>;
  connection: DockConnection;
  /** sid z otwartą decyzją (dockServer.hasPending). */
  pending: string[];
  /** Widoki terminali (getLeavesOfType) w kolejności liści. */
  views: FakeView[];
  /** isLiveProcessDescendant(pid, ancestor) — klucz `${pid}>${ancestor}`; brak = false. */
  descendants: Record<string, boolean>;
  /** Rekordy pamięci sesji (mc-dock-sessions.json → sessions) na start. */
  registry?: Record<string, unknown>;
}

export interface JudgeRecorder {
  dir: string;
  wants: JudgeRequest[];
  get(sid: string): JudgeVerdict | null;
  isJudging(sid: string): boolean;
  want(r: JudgeRequest): void;
  stats(): { queued: number; running: number; callsLastHour: number; capPerHour: number; lastAt: number | null };
  stop(): void;
}

export function fixtureJudge(fx: DockFixture): JudgeRecorder {
  const j: JudgeRecorder = {
    dir: fx.judgeDir,
    wants: [],
    get: (sid) => fx.verdicts[sid] ?? null,
    isJudging: (sid) => fx.judging.includes(sid),
    want: (r) => { j.wants.push(r); },
    stats: () => ({ queued: 0, running: 0, callsLastHour: 0, capPerHour: 60, lastAt: null }),
    stop: () => undefined,
  };
  return j;
}

export const hostOfFixture = (fx: DockFixture) => (pid: number): HostApp =>
  fx.hosts[pid] ?? { app: null, appPath: null, tty: null, chain: [pid] };

export const descendantOfFixture = (fx: DockFixture) => (pid: number, ancestor: number): boolean =>
  fx.descendants[`${pid}>${ancestor}`] === true;

/** Dawny klej, bez Obsidiana. Pola i metody nazwane jak w main.ts. */
export class LegacyDock {
  // ZAMIANA: pola pluginu → dane fixture'a.
  private dockSeen: Map<string, number>;
  private dockNudgeLog: Map<string, { text: string; at: number }>;
  private dockArchived: Map<string, DockGroup>;
  private dockNudges = new Map<string, { key: string; cwd: string; text: string; fireAt: number; timer: unknown }>();
  private dockNudgeDone = new Set<string>();
  private dockRetried = new Set<string>();
  private dockSending = new Set<FakeSession>();
  private dockMaster: DockMasterSettings;
  private hostOf: (pid: number) => HostApp;
  private isLiveProcessDescendant: (pid: number, ancestor: number) => boolean;

  constructor(
    private fx: DockFixture,
    readonly judge: JudgeRecorder,
    private dockSessions: DockSessionRegistry | null,
  ) {
    this.dockSeen = new Map(Object.entries(fx.seen));
    this.dockNudgeLog = new Map(Object.entries(fx.nudgeLog));
    this.dockArchived = new Map(Object.entries(fx.archived));
    this.dockMaster = { ...fx.master };
    this.hostOf = hostOfFixture(fx);
    this.isLiveProcessDescendant = descendantOfFixture(fx);
  }

  // ZAMIANA: this.claudeAgents → atrapa feedu z fixture'a.
  private get feed() {
    return { list: () => this.fx.claude, transcript: (a: { sessionId: string }) => this.fx.transcripts[a.sessionId] ?? null, ok: this.fx.feedOk, lastSuccessAt: this.fx.lastSuccessAt };
  }

  // ZAMIANA: dockServer.hasPending → fx.pending.
  private dockServer = { hasPending: (sid: string) => this.fx.pending.includes(sid) };
  // ZAMIANA: dockCommander?.cwd → fx.commanderCwd.
  private get dockCommander() { return { cwd: this.fx.commanderCwd }; }

  collectDockAgents(): DockAgent[] {
    const now = this.fx.now; // ZAMIANA: Date.now()
    const vaultPath = this.fx.vaultPath; // ZAMIANA: vault.adapter.basePath
    const judgeDir = this.judge?.dir;
    const feed = this.feed;
    const claude = dedupeClaudeAgents((feed.list() ?? []).filter((a) => a.cwd !== judgeDir && a.cwd !== this.dockCommander?.cwd));
    const used = new Set<string>();
    const out: DockAgent[] = [];
    // ZAMIANA: getLeavesOfType(VIEW_TYPE) → fx.views.
    const leaves = this.fx.views;
    const byPid = new Map<number, FakeSession>();
    for (const leaf of leaves) {
      for (const s of leaf.sessions ?? []) {
        const pid = s.pid; // ZAMIANA: (s.process as any)?.pid
        if (!s.destroyed && typeof pid === "number") byPid.set(pid, s);
      }
    }
    const pinned = new Map<FakeSession, string>();
    for (const [sid, ca] of claude) {
      if (ca.kind === "background" || !ca.pid) continue;
      const s = this.hostOf(ca.pid).chain.map((p) => byPid.get(p)).find(Boolean);
      if (s && !pinned.has(s)) pinned.set(s, sid);
    }
    const row = (
      id: string, sid: string | null, ca: ClaudeAgentInfo | undefined, cwd: string, where: string,
      terminal?: DockTerminalFacts, session?: FakeSession, terminalIndex?: number,
    ) => {
      const tr = sid ? feed.transcript({ sessionId: sid }) ?? null : null;
      const state = tr ? String(Math.round(tr.mtime)) : "";
      const verdict = sid && this.dockMaster.judge ? this.judge?.get(sid) ?? null : null;
      const a = buildDockAgent(now, {
        id, sid, ca, cwd, vaultPath, terminal, tr, where, terminalIndex: terminalIndex ?? null,
        workflows: sid ? this.fx.runs[sid] ?? [] : [], // ZAMIANA: workflowReader.runsFor(cwd, sid)
        seenAt: this.dockSeen.get(id) ?? 0,
        verdict,
        verdictFresh: !!verdict && verdict.sig === state,
        judging: !!sid && !!this.judge?.isJudging(sid),
        lastNudge: sid ? this.dockNudgeLog.get(sid) ?? null : null,
      });
      if (sid && tr) {
        this.dockConsider(a, sid, state, cwd, ca, tr, session, now);
        if (session && verdict && verdict.sig === state) a.nudge = this.dockPlanNudge(a, sid, state, cwd, verdict, tr);
        a.canRetry = !!session && this.canRetryDockAgent(sid, state, ca, tr, session);
        a.canPrompt = !!session && !this.dockSending.has(session) && this.dockInputReady(sid, state, ca, tr, session, "", "commander");
      }
      return a;
    };
    leaves.forEach((leaf, viewIdx) => {
      const view = leaf;
      const live = (view.sessions ?? []).filter((s) => !s.destroyed);
      live.forEach((session, i) => {
        // ZAMIANA: this.dockAttached.get(session) → session.attached
        const sid = pinned.get(session) ?? session.claudeSessionId ?? session.attached ?? null;
        const ca = sid ? claude.get(sid) : undefined;
        if (sid) used.add(sid);
        const t = session.tracker ?? undefined; // ZAMIANA: agentTracker.getTracked(session.id)
        const where = `Obsidian${leaves.length > 1 ? ` ${viewIdx + 1}` : ""} · terminal ${i + 1}/${live.length}`;
        out.push(row(`p:${viewIdx}:${session.id}`, sid, ca, ca?.cwd || session.cwd || vaultPath, where, {
          name: session.name,
          // A skill launch names the terminal after the skill — that is not the user's name.
          nameLocked: !!session.autoNameLocked
            && !(session.skillName && session.name.toLowerCase().startsWith(session.skillName.toLowerCase())),
          skill: session.skillName ?? null,
          glyphSvg: session.glyphSvg ?? "", // ZAMIANA: dockGlyph(view, session.glyph)
          active: session.id === view.active, // ZAMIANA: session === view.activeSession
          lastStdoutAt: session.lastStdoutAt ?? 0,
          lastLine: session.lastLine ?? "", // ZAMIANA: dockLastLine(session)
          tracker: t ? { status: t.status, reason: t.reason ?? null, lastActivityAt: t.lastActivityAt, stateChangedAt: t.stateChangedAt } : null,
        }, session, i + 1));
      });
    });
    for (const [sid, ca] of claude) {
      if (used.has(sid)) continue;
      let where = "background" + (ca.shortId ? ` · ${ca.shortId}` : "");
      if (ca.kind !== "background") {
        const h = ca.pid ? this.hostOf(ca.pid) : null;
        where = h?.app === "Obsidian" ? "Obsidian · closed terminal"
          : [h?.app ?? "terminal", h?.tty?.replace("/dev/", "") ?? ""].filter(Boolean).join(" · ");
      }
      out.push(row(`c:${sid}`, sid, ca, ca.cwd || vaultPath, where));
    }
    const live = finalizeDockAgents(out, now); // ZAMIANA: Date.now() w finalize → now
    const fresh = !!feed.ok && now - feed.lastSuccessAt < 10_000;
    this.dockSessions?.observe(live, now, fresh);
    return this.applyDockArchive(live);
  }

  listDockAgents(): DockAgent[] {
    const live = this.collectDockAgents();
    return this.dockSessions ? this.dockSessions.listWith(live, this.fx.now, this.fx.showClosed) : live;
  }

  private applyDockArchive(agents: DockAgent[]): DockAgent[] {
    if (!this.dockArchived.size) return agents;
    return agents.filter((a) => {
      const archivedGroup = this.dockArchived.get(a.id);
      if (archivedGroup === undefined) return true;
      if (archivedGroup === a.group) return false;
      this.dockArchived.delete(a.id);
      return true;
    });
  }

  private dockConsider(
    a: DockAgent, sid: string, state: string, cwd: string, ca: ClaudeAgentInfo | undefined,
    tr: TranscriptInfo, session: FakeSession | undefined, now: number,
  ) {
    if (!this.judge || !this.dockMaster.judge || a.empty) return;
    if (a.ageMs !== null && a.ageMs > 12 * 3600_000) return;
    const quietMs = now - tr.mtime;
    let priority: number;
    if (a.group === "needs") priority = 0;
    else if (a.group === "done" && quietMs > 20_000 && !workflowHolds(a.workflows, now)) priority = 1; // ZMIANA FOCUS-WF (14.11): jak DockCore.consider
    else if (a.group === "working" && quietMs > 4 * 60_000 && !a.workflows.some((r) => r.state === "running")) priority = 2;
    else return;
    const facts = [
      ca ? `Claude Code ${ca.kind} session, state=${ca.state ?? "-"}, status=${ca.status ?? "-"}${ca.waitingFor ? `, waiting for: ${ca.waitingFor}` : ""}` : "terminal session",
      `no transcript activity for ${Math.round(quietMs / 60_000)} min`,
      `board heuristic: ${a.group} — ${a.detail.kind}: ${a.detail.text}`,
    ].join("; ");
    // ZAMIANA: agentTracker.readRecentLines(session, 40) → session.recent (od najnowszej).
    const screen = session
      ? () => (session.recent ?? []).slice(0, 40).reverse().join("\n")
      : () => "";
    this.judge.want({ sid, sig: state, cwd, facts, screen, priority });
  }

  private dockPlanNudge(
    a: DockAgent, sid: string, state: string, cwd: string, v: JudgeVerdict, tr: TranscriptInfo,
  ): DockAgent["nudge"] {
    if (this.dockServer?.hasPending(sid)) return null;
    if (!this.dockMaster.nudges || !v.nudge || a.group !== "needs") return null;
    const key = `${sid}|${state}`;
    if (this.dockNudgeDone.has(key)) return null;
    const context = [v.nudge, v.question, v.now, tr.lastAssistant, tr.question].join(" ");
    if (v.nudge.length > NUDGE_MAX_CHARS || NUDGE_DENY.test(context)) {
      this.dockNudgeDone.add(key);
      return null;
    }
    let p = this.dockNudges.get(a.id);
    if (p && p.key !== key) {
      this.dockNudges.delete(a.id);
      p = undefined;
    }
    if (!p) {
      const delay = NUDGE_DELAY_MS;
      // ZAMIANA: setTimeout(…) — wyrocznia nie odpala nudge; Date.now() → fx.now.
      p = { key, cwd, text: v.nudge, fireAt: this.fx.now + delay, timer: null };
      this.dockNudges.set(a.id, p);
    }
    return { text: p.text, fireAt: p.fireAt };
  }

  private dockInputReady(
    sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo,
    session: FakeSession, expected: string, mode: "retry" | "nudge" | "commander",
  ): boolean {
    const feed = this.feed;
    const now = this.fx.now;
    // ZAMIANA: session.process.stdin?.writable → stdinWritable; bufor xterm → editorEmpty (expected "").
    if (!feed.ok || now - feed.lastSuccessAt > 10_000 || session.destroyed
      || session.stdinWritable === false || !ca || ca.sessionId !== sid || ca.kind !== "interactive"
      || ca.status !== "idle" || ca.state === "working" || ca.state === "blocked"
      || !ca.pid || !session.pid || this.dockServer.hasPending(sid)
      || String(Math.round(tr.mtime)) !== state || session.tracker?.status === "working"
      || !(expected === "" && session.editorEmpty === true)) return false;
    if (mode === "retry") {
      const connection = this.fx.connection;
      if (!tr.networkError || tr.lastEvent !== "error" || connection.online !== true
        || now - connection.checkedAt > 45_000 || connection.checkedAt > now) return false;
    } else if (mode === "nudge" && !this.dockMaster.nudges) return false;
    return this.isLiveProcessDescendant(ca.pid, session.pid);
  }

  private canRetryDockAgent(sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo, session: FakeSession): boolean {
    return !this.dockSending.has(session) && !this.dockRetried.has(`${sid}|${state}`)
      && this.dockInputReady(sid, state, ca, tr, session, "", "retry");
  }
}
