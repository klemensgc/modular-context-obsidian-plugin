/** The service's own composition for a draft of an answer, for tests and the two-instance trial: a DockCore with the
 *  real board server on 127.0.0.1 (stand-in terminals and Claude Code feed from the fixtures), Glauka's prompt routes
 *  answered by a stand-in commander, and `boardFlowHost` forwarding `draft()` from `DockCore.multiplayerHost`, as the
 *  daemon wires it. The executor is whatever stand-in `bin` names (never a real `claude`). */
import type { Commander } from "../../core/commander";
import { startDockServer } from "../../core/dock-server";
import { shortSid } from "../../core/glauka-prompts-sources";
import type { DockCore } from "../../dock-core";
import { agent, baseFixture, coreFromFixture, NOW, transcript, VAULT } from "../../testing/fixtures";
import { boardFlowHost } from "../board-host";
import type { DraftSource } from "../host";

export const DOCK_SID_A = "aaaaaaaa-1111-4222-8333-0000000000a1";
export const DOCK_SID_B = "bbbbbbbb-1111-4222-8333-0000000000b2";

/** What the stand-in commander was asked (the Recent route with its window) and whether the person consented. */
export interface PromptsLab { consent: boolean; calls: Record<string, unknown>[] }

function commander(lab: PromptsLab) {
  return () => ({
    cwd: null, close: () => undefined,
    capabilities: () => ({ name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, maxMessageChars: 4000, maxTargets: 8 }),
    glaukaPrompts: async (path: string, o: Record<string, unknown>) => {
      lab.calls.push({ path, ...o });
      if (!lab.consent) return { status: 403, body: { ok: false, error: "no-consent" } };
      const entries = o.n === 0 ? [] : [
        { at: 2, sid: shortSid(DOCK_SID_A), kind: "prompt", text: "PROMPT-A2 wire the exporter" },
        { at: 1, sid: shortSid(DOCK_SID_A), kind: "prompt", text: "PROMPT-A1 add the export button" },
        { at: 3, sid: shortSid(DOCK_SID_B), kind: "prompt", text: "PROMPT-B1 fix the landing copy" },
      ];
      return { status: 200, body: { ok: true, window: { n: o.n, entries } } };
    },
  } as unknown as Commander);
}

/** Two Claude Code agents in two terminals of the board, each with a screen. */
function twoAgents() {
  const tr = transcript({ mtime: NOW - 30_000, firstUser: "Plan", lastAssistant: "Done.", turns: 2, lastEvent: "assistant-text" });
  return baseFixture("draft-dock", {
    claude: [agent({ sessionId: DOCK_SID_A, pid: 1001, status: "idle", cwd: VAULT }), agent({ sessionId: DOCK_SID_B, pid: 1002, status: "idle", cwd: "/Users/x/projects/site" })],
    transcripts: { [DOCK_SID_A]: tr, [DOCK_SID_B]: tr },
    hosts: { 1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 1000, 101, 50] }, 1002: { app: "Obsidian", appPath: null, tty: null, chain: [1002, 1000, 102, 50] } },
    descendants: { "1001>101": true, "1002>102": true },
    views: [{ viewNo: 1, active: 1, sessions: [
      { id: 1, pid: 101, cwd: VAULT, name: "zsh 1", editorEmpty: true, recent: ["SCREEN-A all tests green", "❯"] },
      { id: 2, pid: 102, cwd: "/Users/x/projects/site", name: "zsh 2", editorEmpty: true, recent: ["SCREEN-B build done", "❯"] },
    ] }],
  });
}

export interface DraftDock { core: DockCore; lab: PromptsLab; draft: () => DraftSource | null; stop(): void }

/** Starts the composition on `port` (127.0.0.1). `agents: false` = an empty board; `bin: null` = no Claude Code. */
export async function startDraftDock(o: { port: number; bin: string | null; agents?: boolean; sessionsRoot: string; consent?: boolean }): Promise<DraftDock> {
  const lab: PromptsLab = { consent: o.consent === true, calls: [] };
  const fx = o.agents === false ? baseFixture("draft-dock-empty") : twoAgents();
  const { core } = await coreFromFixture(fx, { startServer: startDockServer, serverOptions: { syncIntervalMs: 20 }, claudeBin: o.bin, commanderFactory: commander(lab) },
    { start: false });
  if (!(await core.start(o.port))) throw new Error("the board did not start");
  const host = boardFlowHost({ host: () => core.multiplayerHost(o.sessionsRoot), servingSince: () => 0, codexBin: async () => null });
  return { core, lab, draft: () => host.draft?.() ?? null, stop: () => core.stop() };
}
