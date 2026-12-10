/** Multiplayer, etap 2: the list "What my agent may read for others" (Settings → Multiplayer).
 *
 *  - Kept in config.json (`agentProjects`, real paths) with a seal of the installation key when seals apply
 *    (`agentProjectsSeal`, domain `mp.agent-projects.v1`): a list edited by hand reads nothing.
 *  - Candidates = projects of the board and folders of open sessions, each as its real path, never a forbidden place
 *    (`forbiddenProject`: the root, the home folder and above, `~/.ssh` and similar, the service's own folder).
 *  - Ticking (`on`) lets the agent read more: the app process only (the route checks), and only once on disk.
 *    Unticking lowers: any human, at once; runs that read the project stop and their requests fail with `no-agent`
 *    when no project is left, otherwise they run again without it. */
import { projectName, projectReal } from "./codex-exec";
import { projectLabels, shownPath } from "./consent";
import { AGENT_PROJECTS_MAX } from "./constants";
import type { MultiplayerCore } from "./core";
import type { FlowHost } from "./host";
import { SchemaError } from "./schema";

export interface AgentProjectRow { path: string; name: string; label: string; shown: string; on: boolean; known: boolean }

export class AgentProjects {
  constructor(private readonly core: MultiplayerCore, private readonly host: FlowHost, private readonly where: () => { home: string; dockDir: string }) {}

  /** The ticked projects as the service trusts them (sealed list). */
  list(): string[] { return this.core.agentProjectList(); }

  private real(p: string): string | null { return projectReal(p, this.where()); }

  /** Projects this Mac knows: the board's list and folders of open sessions (real paths, no duplicates). */
  candidates(): string[] {
    const out = new Set<string>();
    let projects: { cwd: string }[] = [];
    try { projects = this.host.projects?.() ?? []; } catch { projects = []; }
    for (const p of projects) { const r = p.cwd ? this.real(p.cwd) : null; if (r) out.add(r); }
    let sessions: { cwd: string | null }[] = [];
    try { sessions = this.host.sessions(); } catch { sessions = []; }
    for (const s of sessions) { const r = s.cwd ? this.real(s.cwd) : null; if (r) out.add(r); }
    return [...out];
  }

  /** Rows of the settings screen: every candidate and every ticked project (a ticked one no longer on the board shows
   *  as `known: false` so it can still be unticked). Names only on screen; the path is the key. */
  view(): { projects: AgentProjectRow[]; ticked: number } {
    const on = new Set(this.list());
    const known = new Set(this.candidates());
    const all = [...new Set([...known, ...on])].sort((a, b) => projectName(a).localeCompare(projectName(b)) || a.localeCompare(b));
    const home = this.where().home;
    const rows = projectLabels(all.map((path) => ({ path, name: projectName(path), label: "", shown: shownPath(path, home), on: on.has(path), known: known.has(path) })));
    return { projects: rows, ticked: on.size };
  }

  /** Ticks or unticks one project (by its path as the screen got it). */
  async set(project: string, on: boolean): Promise<{ projects: AgentProjectRow[]; ticked: number }> {
    const cur = this.list();
    if (on) {
      const real = this.real(project);
      if (!real || !this.candidates().includes(real)) throw new SchemaError("project");
      if (!cur.includes(real)) {
        if (cur.length >= AGENT_PROJECTS_MAX) throw new SchemaError("project");
        await this.core.setAgentProjects([...cur, real], true);
      }
    } else {
      const next = cur.filter((p) => p !== project);
      if (next.length !== cur.length) await this.core.setAgentProjects(next, false);
    }
    return this.view();
  }
}
