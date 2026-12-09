import test from "node:test";
import assert from "node:assert/strict";
import { appendFile, mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CodexSessionMonitor } from "./codex-session-monitor";
import { SessionStore } from "./session-store";
import { snapshotForStorage } from "./state";
import { buildCodexDockAgent } from "./core/dock-model";
import { computeMine } from "./core/mine";

const SID = "019a0000-1111-7222-8333-444455556666";
const NOW = Date.parse("2026-11-15T17:00:00Z");
const lifecycle = (type: string, at: number) => JSON.stringify({ timestamp: new Date(at).toISOString(), type: "event_msg", payload: { type } }) + "\n";

async function rig(t: { after(fn: () => void | Promise<void>): void }) {
  const dir = await mkdtemp(join(tmpdir(), "codex-monitor-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const day = join(dir, "sessions", "2026", "11", "15");
  await mkdir(day, { recursive: true });
  const file = join(day, `rollout-test-${SID}.jsonl`);
  await writeFile(file, "");
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: SID, agent: "codex", at: NOW, cwd: "/project", transcriptPath: file, source: "startup" });
  const monitor = new CodexSessionMonitor({ sessions, codexDir: dir });
  t.after(() => monitor.stop());
  return { dir, file, sessions, monitor };
}

test("Codex: odtworzona otwarta rozmowa dostaje nazwę, model i stan z rzeczywistych zdarzeń", async t => {
  const r = await rig(t);
  await writeFile(join(r.dir, "session_index.jsonl"), JSON.stringify({ id: SID, thread_name: "Przegląd widgetu" }) + "\n");
  const restored = new SessionStore();
  restored.dispatch({ kind: "restore", at: NOW + 100, snapshot: JSON.parse(snapshotForStorage(r.sessions.state)) });
  const monitor = new CodexSessionMonitor({ sessions: restored, codexDir: r.dir });
  t.after(() => monitor.stop());
  await appendFile(r.file, lifecycle("task_started", NOW + 1000));
  await appendFile(r.file, JSON.stringify({ timestamp: new Date(NOW + 1100).toISOString(), type: "turn_context", payload: { model: "gpt-6.1-sol" } }) + "\n");
  await monitor.pollOnce();
  const rec = restored.state.sessions[SID];
  assert.equal(rec.title, "Przegląd widgetu");
  assert.equal(rec.model, "gpt-6.1-sol");
  assert.equal(rec.phase, "working");
  assert.equal(rec.phaseSrc, "rollout");
  assert.equal(rec.lastHookAt, NOW, "odczyt pliku nie udaje otrzymanego hooka");
  const a = buildCodexDockAgent(NOW + 2000, rec)!;
  assert.equal(a.group, "working");
  assert.equal(a.name, "Przegląd widgetu");
  assert.equal(a.provider, "codex");
  const mine = computeMine([a], { now: NOW + 2000, hideAfterMs: 4 * 3600_000, flags: () => ({ pinned: false, bell: false }) });
  assert.deepEqual(mine.visible, [a.id], "własna aktywna sesja Codexa nie znika w Others");
  await appendFile(r.file, lifecycle("task_complete", NOW + 70_000));
  await monitor.pollOnce();
  assert.equal(buildCodexDockAgent(NOW + 71_000, restored.state.sessions[SID])!.group, "done");
  await appendFile(r.file, lifecycle("task_started", NOW + 80_000));
  await appendFile(r.file, lifecycle("turn_aborted", NOW + 81_000));
  await monitor.pollOnce();
  assert.equal(buildCodexDockAgent(NOW + 82_000, restored.state.sessions[SID])!.group, "idle", "przerwanie nie jest ukończonym zadaniem");
  const old = buildCodexDockAgent(NOW + 5 * 3600_000, restored.state.sessions[SID])!;
  const quiet = computeMine([old], { now: NOW + 5 * 3600_000, hideAfterMs: 4 * 3600_000, flags: () => ({ pinned: false, bell: false }) });
  assert.deepEqual(quiet.visible, [], "cicha sesja Codexa nadal podlega zwykłemu ukrywaniu");
});

test("Codex: stary plik nie wypiera nowej zgody, a nieznany format nie udaje pracy", async t => {
  const r = await rig(t);
  r.sessions.dispatch({ kind: "codex.permission", sid: SID, agent: "codex", at: NOW + 5000, toolName: "shell" });
  await appendFile(r.file, lifecycle("task_started", NOW + 1000));
  await appendFile(r.file, lifecycle("unknown_new_format", NOW + 9000));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].phase, "waiting");
  assert.equal(r.sessions.state.sessions[SID].phaseSrc, "hook");
  await appendFile(r.file, lifecycle("task_complete", NOW + 10_000));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].phase, "idle");
});

test("Codex: przyrostowy odczyt obsługuje niepełną linię i pomija duży payload narzędzia", async t => {
  const r = await rig(t);
  const line = lifecycle("task_started", NOW + 1000);
  await appendFile(r.file, line.slice(0, 40));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].phase, "idle");
  await appendFile(r.file, line.slice(40));
  await appendFile(r.file, JSON.stringify({ type: "response_item", payload: "x".repeat(300_000) }) + "\n");
  await appendFile(r.file, lifecycle("task_complete", NOW + 9000));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].lastStop?.at, NOW + 9000);
});

test("Codex: brak transcript_path odnajduje tylko plik znanej sesji z dnia jej utworzenia", async t => {
  const r = await rig(t);
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: SID, agent: "codex", at: NOW, cwd: "/project", source: "startup" });
  const monitor = new CodexSessionMonitor({ sessions, codexDir: r.dir });
  t.after(() => monitor.stop());
  await appendFile(r.file, lifecycle("task_started", NOW + 1000));
  await monitor.pollOnce();
  assert.equal(sessions.state.sessions[SID].phase, "working");
});

test("Codex: ścieżka i symlink poza sessions nie są odczytywane", async t => {
  const r = await rig(t);
  const outside = join(r.dir, `rollout-outside-${SID}.jsonl`);
  await writeFile(outside, lifecycle("task_started", NOW + 1000));
  await rm(r.file);
  await symlink(outside, r.file);
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].phase, "idle");
});

test("Codex: stop podczas odczytu nazwy blokuje późniejsze zdarzenie pracy", async t => {
  const r = await rig(t);
  await writeFile(join(r.dir, "session_index.jsonl"), JSON.stringify({ id: SID, thread_name: "Nazwa" }) + "\n");
  await appendFile(r.file, lifecycle("task_started", NOW + 1000));
  const off = r.sessions.onChange(() => r.monitor.stop());
  t.after(off);
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].title, "Nazwa");
  assert.equal(r.sessions.state.sessions[SID].phase, "idle");
});

test("Codex: osierocona tura cichnie, nowe zdarzenie przywraca pracę bez przesuwania początku", async t => {
  const r = await rig(t);
  await appendFile(r.file, lifecycle("task_started", NOW + 1));
  await r.monitor.pollOnce();
  const now = NOW + 4 * 3600_000;
  const row = () => buildCodexDockAgent(now, r.sessions.state.sessions[SID], 0, r.monitor.lastActivity(SID))!;
  assert.equal(row().group, "idle");
  assert.equal(row().elapsedMs, null);
  await appendFile(r.file, lifecycle("item_completed", now - 1000));
  await r.monitor.pollOnce();
  assert.equal(row().group, "working");
  assert.equal(row().lastActive, now - 1000);
  assert.equal(row().elapsedMs, now - NOW - 1);
  await appendFile(r.file, lifecycle("task_complete", now));
  await r.monitor.pollOnce();
  const restored = new SessionStore();
  restored.dispatch({ kind: "restore", at: now + 1, snapshot: JSON.parse(snapshotForStorage(r.sessions.state)) });
  const monitor = new CodexSessionMonitor({ sessions: restored, codexDir: r.dir });
  t.after(() => monitor.stop());
  await monitor.pollOnce();
  assert.equal(buildCodexDockAgent(now + 1, restored.state.sessions[SID])!.group, "done");
});

const response = (payload: object, at: number) => JSON.stringify({ timestamp: new Date(at).toISOString(), type: "response_item", payload }) + "\n";
const download = { type: "function_call", namespace: "mcp__cua_repl", name: "js", call_id: "download_1",
  arguments: JSON.stringify({ code: "await page.waitForEvent('download')" }) };
const result = (id: string, output = "ok") => ({ type: "function_call_output", call_id: id, output });

test("Codex: po restarcie duży rollout pokazuje nierozstrzygnięte pobranie aż do jego własnego wyniku", async t => {
  const r = await rig(t);
  await appendFile(r.file, "x".repeat(5 * 1024 * 1024) + "\n" + lifecycle("task_started", NOW + 1)
    + response(download, NOW + 2) + response(result("other"), NOW + 3));
  await r.monitor.pollOnce();
  const row = (now: number) => buildCodexDockAgent(now, r.sessions.state.sessions[SID], 0, r.monitor.lastActivity(SID), r.monitor.pendingAction(SID, now))!;
  assert.equal(row(NOW + 10_000).group, "working");
  const later = NOW + 4 * 3600_000;
  const waiting = row(later);
  assert.equal(waiting.group, "needs");
  assert.equal(waiting.certainty, "probable");
  assert.equal(waiting.detail.text, "check in Codex · pending download");
  assert.equal(waiting.elapsedMs, null);
  assert.equal(waiting.pendingCodexAction, NOW + 2);
  const mine = computeMine([waiting], { now: later, hideAfterMs: 1000, flags: () => ({ pinned: false, bell: false }) });
  assert.deepEqual(mine.visible, [waiting.id]);
  await appendFile(r.file, response(result("download_1", "x".repeat(350_000)), later));
  for (let i = 0; i < 5; i++) {
    await r.monitor.pollOnce();
    assert.equal(row(later).group, "idle", "nadrabianie historii nie wskrzesza karty");
  }
});

test("Codex: pytanie asynchroniczne czeka na właściwą odpowiedź, nie na wynik dostarczenia", async t => {
  const r = await rig(t);
  const id = "call_1";
  const ask = { type: "function_call", name: "request_user_input_async", call_id: id, arguments: JSON.stringify({ questions: [{ title: "Pierwsze?" }, { title: "Drugie?" }] }) };
  const reply = (call: string, index: number) => ({ type: "message", role: "user", content: [{ type: "input_text",
    text: "<send_user_message_question_reply>\n" + JSON.stringify([{ questionItemId: JSON.stringify(["request_user_input_async", call, index]), answer: "ok" }]) + "\n</send_user_message_question_reply>" }] });
  await appendFile(r.file, lifecycle("task_started", NOW) + response(ask, NOW + 1) + response(result(id), NOW + 2)
    + response(reply("other", 0), NOW + 3));
  await r.monitor.pollOnce();
  const now = NOW + 6 * 3600_000;
  const row = () => buildCodexDockAgent(now, r.sessions.state.sessions[SID], 0, r.monitor.lastActivity(SID), r.monitor.pendingAction(SID, now))!;
  assert.equal(row().detail.text, "Pierwsze?");
  assert.equal(row().certainty, "certain");
  await appendFile(r.file, response(reply(id, 0), now));
  await r.monitor.pollOnce();
  assert.equal(row().detail.text, "Drugie?");
  await appendFile(r.file, response(reply(id, 1), now + 1));
  await r.monitor.pollOnce();
  assert.equal(row().group, "idle");
  await appendFile(r.file, response({ ...ask, name: "request_user_input" }, now) + lifecycle("turn_aborted", now + 1));
  await r.monitor.pollOnce();
  assert.equal(row().pendingCodexAction, undefined);
});

test("Codex: pytanie bez treści mówi „answer in Codex” (Codex nie przyjmuje odpowiedzi z widgetu)", async t => {
  const r = await rig(t);
  const ask = { type: "function_call", name: "request_user_input", call_id: "call_blank", arguments: JSON.stringify({ questions: [{ title: "   " }] }) };
  await appendFile(r.file, lifecycle("task_started", NOW) + response(ask, NOW + 1));
  await r.monitor.pollOnce();
  const now = NOW + 6 * 3600_000;
  const row = buildCodexDockAgent(now, r.sessions.state.sessions[SID], 0, r.monitor.lastActivity(SID), r.monitor.pendingAction(SID, now))!;
  assert.equal(row.detail.text, "answer in Codex");
  assert.ok((row.pendingCodexAction ?? 0) > 0);
});

test("Codex (WP-GLAUKA-ROZMOWA §5.7, rewizja 17.11): approval_policy never (tryb bez pytań) = bypass; zwykła zgoda = default", async t => {
  const r = await rig(t);
  const ctxLine = (at: number, approval_policy: string) => JSON.stringify({ timestamp: new Date(at).toISOString(), type: "turn_context", payload: { model: "gpt-6.1-sol", approval_policy } }) + "\n";
  await appendFile(r.file, ctxLine(NOW + 1000, "never"));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].permissionMode, "bypassPermissions");
  await appendFile(r.file, ctxLine(NOW + 2000, "on-request"));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].permissionMode, "default");
});

test("Codex 0.165: zbyt długi wynik narzędzia z polem ordinal w nagłówku zamyka pytanie", async t => {
  const r = await rig(t);
  const line = (ordinal: number, at: number, type: string, payload: object) =>
    JSON.stringify({ timestamp: new Date(at).toISOString(), ordinal, type, payload }) + "\n";
  const ask = { type: "function_call", name: "request_user_input", call_id: "call_long", arguments: JSON.stringify({ questions: [{ title: "Which port?" }] }) };
  await appendFile(r.file, line(0, NOW, "event_msg", { type: "task_started" }) + line(1, NOW + 1, "response_item", ask));
  await r.monitor.pollOnce();
  const now = NOW + 6 * 3600_000;
  const row = () => buildCodexDockAgent(now, r.sessions.state.sessions[SID], 0, r.monitor.lastActivity(SID), r.monitor.pendingAction(SID, now))!;
  assert.equal(row().detail.text, "Which port?");
  await appendFile(r.file, line(2, NOW + 2, "response_item", result("call_long", "x".repeat(300_000))));
  await r.monitor.pollOnce();
  assert.equal(row().pendingCodexAction, undefined, "nagłówek z ordinal rozpoznany mimo pominiętej linii");
});

test("Codex: recenzent zgód z pliku sesji (approvals_reviewer w turn_context i thread_settings_applied): user, auto_review, inna wartość = nieznany", async t => {
  const r = await rig(t);
  const ctx = (at: number, payload: Record<string, unknown>) => JSON.stringify({ timestamp: new Date(at).toISOString(), type: "turn_context", payload }) + "\n";
  await appendFile(r.file, ctx(NOW + 100, { model: "gpt-6.1-sol", approval_policy: "on-request", approvals_reviewer: "user" }));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].codexReviewer, "user");
  await appendFile(r.file, JSON.stringify({ timestamp: new Date(NOW + 200).toISOString(), type: "event_msg",
    payload: { type: "thread_settings_applied", thread_settings: { approval_policy: "on-request", approvals_reviewer: "auto_review" } } }) + "\n");
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].codexReviewer, "auto");
  // Wpis bez pola nie zmienia ustalenia; nieznana wartość = nieznany recenzent (karta po karencji, nie cisza).
  await appendFile(r.file, ctx(NOW + 300, { model: "gpt-6.1-sol" }));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].codexReviewer, "auto");
  await appendFile(r.file, ctx(NOW + 400, { model: "gpt-6.1-sol", approvals_reviewer: "someone_else" }));
  await r.monitor.pollOnce();
  assert.equal(r.sessions.state.sessions[SID].codexReviewer, null);
  // Nie trafia na dysk: po odtworzeniu nieznany, dopóki monitor nie przeczyta pliku.
  assert.equal(JSON.parse(snapshotForStorage(r.sessions.state)).sessions?.[SID]?.codexReviewer, undefined);
});
