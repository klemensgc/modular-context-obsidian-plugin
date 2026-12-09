/** Codex po restarcie usługi: wiersz tablicy przed następnym zdarzeniem. Ostatnim zdarzeniem przed restartem był hook
 *  (nowszy niż linie cyklu tury w pliku rozmowy), więc odczyt pliku po restarcie nie przestawia już fazy. Zmyślony
 *  katalog Codexa w katalogu tymczasowym, bez uruchamiania agenta. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFile, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CodexSessionMonitor } from "./codex-session-monitor";
import { SessionStore } from "./session-store";
import { snapshotForStorage, type AgentEvent } from "./state";
import { buildCodexDockAgent } from "./core/dock-model";

const SID = "019a0000-2222-7333-8444-555566667777";
const NOW = Date.parse("2026-11-15T17:00:00Z");
const lifecycle = (type: string, at: number) => JSON.stringify({ timestamp: new Date(at).toISOString(), type: "event_msg", payload: { type } }) + "\n";

async function restartAfterHook(t: { after(fn: () => void | Promise<void>): void }, lines: string, hook: AgentEvent, at: number) {
  const dir = await mkdtemp(join(tmpdir(), "codex-restart-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const day = join(dir, "sessions", "2026", "11", "15");
  await mkdir(day, { recursive: true });
  const file = join(day, `rollout-test-${SID}.jsonl`);
  await writeFile(file, "");
  const before = new SessionStore();
  before.dispatch({ kind: "session.start", sid: SID, agent: "codex", at: NOW, cwd: "/project", transcriptPath: file, source: "startup" });
  const first = new CodexSessionMonitor({ sessions: before, codexDir: dir });
  t.after(() => first.stop());
  await appendFile(file, lines);
  await first.pollOnce();
  before.dispatch(hook);

  const after = new SessionStore();
  after.dispatch({ kind: "restore", at, snapshot: JSON.parse(snapshotForStorage(before.state)) });
  const monitor = new CodexSessionMonitor({ sessions: after, codexDir: dir });
  t.after(() => monitor.stop());
  await monitor.pollOnce();
  return buildCodexDockAgent(at, after.state.sessions[SID], 0, monitor.lastActivity(SID), monitor.pendingAction(SID, at))!;
}

test("Codex: po restarcie usługi pracująca sesja nadal wygląda na pracującą, zanim przyjdzie kolejne zdarzenie", async t => {
  const row = await restartAfterHook(t, lifecycle("task_started", NOW + 1000) + lifecycle("token_count", NOW + 2500),
    { kind: "tool.post", sid: SID, agent: "codex", at: NOW + 2000, toolName: "shell", failed: false }, NOW + 3000);
  assert.equal(row.group, "working");
  assert.notEqual(row.detail.text, "Waiting for session activity");
});

test("Codex: po restarcie usługi tura bez śladu w pliku rozmowy nie udaje pracy", async t => {
  const row = await restartAfterHook(t, lifecycle("task_started", NOW + 1000) + lifecycle("task_complete", NOW + 1500),
    { kind: "prompt", sid: SID, agent: "codex", at: NOW + 2000 }, NOW + 3000);
  assert.notEqual(row.group, "working");
});

test("Codex: po restarcie usługi skończona tura (Stop z hooka) nadal wygląda na skończoną", async t => {
  const row = await restartAfterHook(t, lifecycle("task_started", NOW + 1000) + lifecycle("task_complete", NOW + 2000),
    { kind: "codex.stop", sid: SID, agent: "codex", at: NOW + 2100, messageHead: "gotowe" }, NOW + 3000);
  assert.equal(row.group, "done");
});

test("Codex: po restarcie usługi zapisane pytanie o zgodę nie wraca jako pewne „needs”", async t => {
  const row = await restartAfterHook(t, lifecycle("task_started", NOW + 1000),
    { kind: "codex.permission", sid: SID, agent: "codex", at: NOW + 2000, toolName: "shell" }, NOW + 3000);
  assert.notEqual(row.group, "needs", "okno zgody mogło zostać zamknięte, gdy usługa nie działała");
});
