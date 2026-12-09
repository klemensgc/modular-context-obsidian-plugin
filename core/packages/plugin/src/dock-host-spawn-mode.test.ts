/** Zgodność wtyczki z polem `permissionMode` w poleceniu `spawn` (host-protocol): wtyczka, która pola nie zna,
 *  uruchamia sesję jak dotąd, w trybie zwykłym, bez błędu i bez pomijania uprawnień. */
import test from "node:test";
import assert from "node:assert/strict";
import { PluginDockHost, type HostSessionLike, type HostTrackerLike, type HostViewLike } from "./dock-host";
import { buildSpawnCommand, type SpawnCommandOptions } from "./projects-model";

const SID = "8c1e0000-1111-4222-8333-000000000001";

class Session implements HostSessionLike {
  name: string;
  destroyed = false;
  cwd: string | null = "/v";
  skillName: string | null = null;
  glyph = "circle";
  _lastStdoutAt = 5;
  _dockInputRevision = 0;
  claudeSessionId: string | null = null;
  _claudeLaunchAt: number | null = null;
  projectId?: string | null;
  writes: string[] = [];
  draft = "";
  process: { pid?: number; stdin: { writable: boolean; write(d: string, cb?: (e?: Error | null) => void): boolean } | null };
  terminal = { buffer: { active: {
    baseY: 0, cursorY: 2,
    getLine: (i: number) => {
      const text = ["output", "─────", `❯${this.draft ? " " + this.draft : ""}`, "─────"][i];
      return text === undefined ? undefined : { isWrapped: false, translateToString: () => text };
    },
  } } };
  constructor(public id: number) {
    this.name = `zsh ${id}`;
    const self = this;
    this.process = { pid: 100 + id, stdin: { writable: true, write(d: string, cb?: (e?: Error | null) => void) {
      self.writes.push(d);
      if (d !== "\r") self.draft = d.replace(/^\x1b\[200~|\x1b\[201~$/g, "");
      cb?.(null);
      return true;
    } } };
  }
}

class View implements HostViewLike<Session> {
  sessions: Session[] = [];
  activeSession: Session | null = null;
  aiProvider: "claude" | "codex" = "claude";
  tracker = { track: () => undefined };
  spawnOpts: SpawnCommandOptions[] = [];
  constructor(public viewNo: number) {}
  createSession(name?: string) { const s = new Session(50 + this.sessions.length); if (name) s.name = name; this.sessions.push(s); return s; }
  buildAgentCmd(sid?: string) { return `claude -r ${sid}`; }
  buildSpawnCmd(o: SpawnCommandOptions) { this.spawnOpts.push(o); return buildSpawnCommand(o); }
  switchTo(s: Session) { this.activeSession = s; }
}

test("openSpawn z permissionMode: auto (pole spoza wtyczki) = sesja w trybie zwykłym, bez błędu", async () => {
  const v = new View(1);
  const tracker: HostTrackerLike<Session> = { getTracked: () => undefined, getStatus: () => undefined, dismiss: () => undefined, readRecentLines: () => [] };
  const host = new PluginDockHost<Session, View, string>({
    vaultPath: "/v", leaves: () => [{ leaf: "leaf0", view: v }], ensureLeaf: async () => undefined, revealLeaf: () => undefined,
    tracker: () => tracker, glyph: () => "", bringAppToFront: () => undefined, echoMs: 5, resumeDelayMs: 5, attachDelayMs: 5,
    spawnDelayMs: 5, pid: 42, instanceId: "i1", now: () => 1,
  });
  const req = { spawnId: "s_0123abcd", cwd: "/Users/u/modularOS-guide", provider: "claude" as const, sessionId: SID,
    prompt: "/modularos-guide Hi! Help me set up modularOS.", name: "Guide", projectId: "p_1a2b3c4d", permissionMode: "auto" };
  const r = await host.openSpawn(req as never);
  assert.equal(r.ok, true);
  await new Promise((done) => setTimeout(done, 20));
  const cmd = v.sessions[0]!.writes[0]!;
  assert.equal(cmd, `claude --session-id ${SID} -n 'Guide' '/modularos-guide Hi! Help me set up modularOS.'\r`);
  assert.doesNotMatch(cmd, /--permission-mode|--dangerously-skip-permissions/);
});
