/** Atrapa `AgentProjects` dla testów WP-FOLLOW-CUSTOMIZE: dekoracja projektu wiersza po sessionId i lista projektów —
 *  tylko to, czego używają Follow, kropki `groups` i filtr (bez dysku i resolvera). */
import type { AgentProjects } from "../core/agent-projects";
import type { DockAgent } from "../core/dock-server";

export function projectsStub(bySid: Record<string, { id: string; label: string } | null>): AgentProjects {
  const list = () => {
    const m = new Map<string, string>();
    for (const p of Object.values(bySid)) if (p) m.set(p.id, p.label);
    return [...m].map(([id, label]) => ({ id, label, name: null, kind: "folder", cwd: `/w/${label}`, branch: null, pinned: false, state: "idle",
      counts: { needs: 0, stuck: 0, working: 0, done: 0, idle: 0, open: 0 }, lastActive: null, canSpawn: true, lastUsedAt: 0, mode: "default", trusted: null }));
  };
  return {
    rev: 1,
    info: (id: string) => (list().some((p) => p.id === id) ? { id, cwd: "/w", kind: "folder" } : null),
    decorate: (rows: DockAgent[]) => {
      const all = list();
      return { rows: rows.map((a) => ({ ...a, project: (a.sessionId && bySid[a.sessionId]) || null, branch: null })), projects: all, all,
        labels: new Map(all.map((p) => [p.id, p.label])) };
    },
  } as unknown as AgentProjects;
}

