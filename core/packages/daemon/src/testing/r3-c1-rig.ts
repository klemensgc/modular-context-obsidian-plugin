/** R3 C1: wspólna uprząż testów DockCore (skupienie, S7, księga końców, powrót) — terminale pluginu z tabami,
 *  sesje claude związane po `claudeSessionId`, przejścia tur sterowane zegarem fixture'a. Bez procesów, sieci i HOME. */
import type { WorkflowRun } from "../core/workflows";
import type { DockAgent } from "../core/dock-server";
import type { DockCoreDeps } from "../dock-core";
import { agent, baseFixture, coreFromFixture, NOW, transcript, VAULT } from "./fixtures";
import type { DockFixture } from "./legacy-collect";
import type { FakeHost, FakeSession } from "./fake-host";

export const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;
export const TAB_A = { id: "t_aaaaaaa1", name: "Backlog", order: 1 };
export const TAB_B = { id: "t_aaaaaaa2", name: "Widget", order: 2 };
export const TAB_C = { id: "t_aaaaaaa3", name: "Deck", order: 3 };
export const TAB_D = { id: "t_aaaaaaa4", name: "Docs", order: 4 };
export const MAIN = { id: "main", name: "Main", order: 0 };

export interface RigSession { n: number; tab?: { id: string; name: string; order: number }; working?: boolean }

export interface Rig {
  core: Awaited<ReturnType<typeof coreFromFixture>>["core"];
  host: FakeHost;
  f: DockFixture;
  stored: Record<string, unknown>;
  sounds: number;
  logs: [string, Record<string, unknown> | undefined][];
  rows(): DockAgent[];
  row(n: number): DockAgent | undefined;
  /** Sesja n zaczyna pracę o `at` (prompt 500 ms wcześniej). */
  work(n: number, at: number): void;
  /** Sesja n kończy turę o `at` (zegar fixture'a = at + 500). */
  finish(n: number, at: number, opts?: { ask?: boolean }): void;
  setNow(at: number): void;
  runs(n: number, runs: WorkflowRun[]): void;
}

export const rowId = (n: number) => `p:0:${n}`;

export async function r3Rig(t: { after(fn: () => void): void }, sessions: RigSession[],
  over: Partial<DockCoreDeps> & { stored?: Record<string, unknown> } = {}): Promise<Rig> {
  const { stored: initial, ...deps } = over;
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false, dockAlarmSound: true, ...(initial ?? {}) };
  const fakes: FakeSession[] = sessions.map((s) => ({
    id: s.n, pid: 100 + s.n, cwd: VAULT, name: `agent ${s.n}`, claudeSessionId: SID(s.n), ...(s.tab ? { tab: s.tab } : {}),
  }));
  const f = baseFixture("r3-c1", {
    claude: sessions.map((s) => agent({ sessionId: SID(s.n), cwd: VAULT, status: s.working ? "busy" : "idle", state: s.working ? "working" : "done" })),
    transcripts: Object.fromEntries(sessions.map((s) => [SID(s.n), s.working
      ? transcript({ mtime: NOW - 1_000, firstUser: "Go", lastTool: "Edit a.ts", lastUserAt: NOW - 1_500, turns: 2, lastEvent: "tool" })
      : transcript({ mtime: NOW - 120_000, firstUser: "Go", lastAssistant: "Done.", turns: 2, lastEvent: "assistant-text" })])),
    views: [{ viewNo: 1, active: null, sessions: fakes }],
    master: { judge: false, nudges: false },
  });
  const rig = { sounds: 0, logs: [] as Rig["logs"] };
  const { core, host } = await coreFromFixture(f, {
    persistence: { load: async () => ({ ...stored }), save: async (fields) => { Object.assign(stored, JSON.parse(JSON.stringify(fields))); } },
    alarmSound: () => { rig.sounds++; },
    focusTickMs: 0,
    log: (event, fields) => { rig.logs.push([event, fields as Record<string, unknown> | undefined]); },
    ...deps,
  });
  t.after(() => core.stop());
  const setAgent = (n: number, working: boolean) => {
    f.claude = f.claude.map((a) => (a.sessionId === SID(n) ? { ...a, status: working ? "busy" : "idle", state: working ? "working" : "done" } : a));
  };
  return {
    core, host, f, stored, logs: rig.logs,
    get sounds() { return rig.sounds; },
    rows: () => core.listAgents(),
    row: (n) => core.listAgents().find((a) => a.sessionId === SID(n)),
    work: (n, at) => {
      setAgent(n, true);
      f.transcripts[SID(n)] = transcript({ mtime: at, firstUser: "Go", lastTool: "Edit a.ts", lastUserAt: at - 500, turns: 3, lastEvent: "tool" });
      f.now = at;
    },
    finish: (n, at, opts = {}) => {
      setAgent(n, false);
      if (opts.ask) f.claude = f.claude.map((a) => (a.sessionId === SID(n) ? { ...a, status: "waiting", state: "blocked", waitingFor: "input" } : a));
      f.transcripts[SID(n)] = opts.ask
        ? transcript({ mtime: at, firstUser: "Go", lastAssistant: "Which port?", question: "Which port?", turns: 3, lastEvent: "assistant-text" })
        : transcript({ mtime: at, firstUser: "Go", lastAssistant: "Done again.", turns: 3, lastEvent: "assistant-text" });
      f.now = at + 500;
    },
    setNow: (at) => { f.now = at; },
    runs: (n, runs) => { f.runs[SID(n)] = runs; },
  } as Rig;
}

export function wfRun(id: string, over: Partial<WorkflowRun> = {}): WorkflowRun {
  return { id, name: "Wave 11", state: "running", startedAt: NOW - 600_000, updatedAt: NOW, total: 11, done: 5,
    phases: [{ title: "Scout", total: 3, done: 3, running: 0 }, { title: "Build", total: 4, done: 2, running: 2 },
      { title: "Verify", total: 3, done: 0, running: 0 }, { title: "Report", total: 1, done: 0, running: 0 }],
    running: [], ...over };
}

export { NOW };
