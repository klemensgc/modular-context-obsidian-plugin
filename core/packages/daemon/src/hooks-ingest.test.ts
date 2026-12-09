import { test } from "node:test";
import assert from "node:assert/strict";
import { normalizeHook, type HookMeta } from "./hooks-ingest";
import { emptyState, reduce } from "./state";

const SID = "11111111-2222-3333-4444-555555555555";
const AT = 1_700_000_000_000;
const meta = (extra: Partial<HookMeta> = {}): HookMeta => ({ receivedAt: AT, agent: "claude", ...extra });
const base = (hook_event_name: string, extra: Record<string, unknown> = {}) => ({
  session_id: SID, transcript_path: "/p/t.jsonl", cwd: "/w", hook_event_name, permission_mode: "default", ...extra,
});

test("SessionStart: źródło, tytuł, model (string lub obiekt), terminal z nagłówków", () => {
  const e = normalizeHook(base("SessionStart", { source: "resume", session_title: "Mój\ntytuł", model: { id: "claude-opus-5" } }),
    meta({ terminal: { mcTerminalId: "mc-7", termSessionId: "w0t0p0:ABC", termProgram: "Apple_Terminal" } }));
  assert.deepEqual(e, { sid: SID, agent: "claude", at: AT, cwd: "/w", transcriptPath: "/p/t.jsonl",
    terminal: { mcTerminalId: "mc-7", termSessionId: "w0t0p0:ABC", termProgram: "Apple_Terminal" }, permissionMode: "default",
    kind: "session.start", source: "resume", title: "Mój tytuł", model: "claude-opus-5" });
  const odd = normalizeHook(base("SessionStart", { source: "nowe-zrodlo", model: "sonnet" }), meta());
  assert.equal(odd?.kind === "session.start" && odd.source, "startup");
  assert.equal(odd?.kind === "session.start" && odd.model, "sonnet");
  assert.equal(odd && "terminal" in odd, false, "brak nagłówków = brak terminala");
});

test("treści poufne nie przechodzą: prompt, tool_input, tool_response, message notyfikacji", () => {
  const secret = "TAJNE-hasło-123";
  const events = [
    normalizeHook(base("UserPromptSubmit", { prompt: secret }), meta()),
    normalizeHook(base("PreToolUse", { tool_name: "Bash", tool_input: { command: secret }, tool_use_id: "tu1" }), meta()),
    normalizeHook(base("PostToolUse", { tool_name: "Bash", tool_input: { command: secret }, tool_response: { stdout: secret } }), meta()),
    normalizeHook(base("Notification", { notification_type: "permission_prompt", message: secret, title: secret }), meta()),
    normalizeHook(base("StopFailure", { error: "rate_limit", error_details: secret }), meta()),
    // Polecenie w tle ze Stop (kształt 2.1.329): zostaje sam licznik biegnących, bez polecenia i opisu.
    normalizeHook(base("Stop", { last_assistant_message: "started", background_tasks: [
      { id: "bbc8r0kkk", type: "shell", status: "running", description: secret, command: secret },
      { id: "bbc8r0kkl", type: "shell", status: "completed", description: secret, command: secret }] }), meta()),
  ];
  const bg = events.at(-1);
  assert.equal(bg?.kind === "stop" && bg.background, 1, "biegnące polecenie w tle liczone, zakończone nie");
  for (const e of events) {
    assert.ok(e);
    assert.ok(!JSON.stringify(e).includes(secret), JSON.stringify(e));
  }
  let s = emptyState();
  for (const e of events) s = reduce(s, e!);
  assert.ok(!JSON.stringify(s).includes(secret));
});

test("PreToolUse / PermissionRequest: decyzja przez mostek wymaga requestId", () => {
  const p = base("PermissionRequest", { tool_name: "Bash", tool_input: {}, tool_use_id: "tu1", bridge_request_id: "nonce-abcdefghijklmnop" });
  assert.deepEqual(
    (({ kind, requestId, toolName, toolUseId }: any) => ({ kind, requestId, toolName, toolUseId }))(normalizeHook(p, meta({ decision: true, requestId: "req-1" }))),
    { kind: "decision.requested", requestId: "req-1", toolName: "Bash", toolUseId: "tu1" });
  const fallback = normalizeHook(p, meta({ decision: true }));
  assert.equal(fallback?.kind === "decision.requested" && fallback.requestId, "nonce-abcdefghijklmnop");
  assert.equal(normalizeHook(base("PreToolUse", { tool_name: "AskUserQuestion" }), meta({ decision: true })), null);
  // Bez mostka: PreToolUse = sygnał narzędzia, PermissionRequest = dialog w terminalu.
  assert.equal(normalizeHook(base("PreToolUse", { tool_name: "Read" }), meta())?.kind, "tool.pre");
  assert.equal(normalizeHook(base("PermissionRequest", { tool_name: "Bash" }), meta())?.kind, "permission.shown");
  assert.equal(normalizeHook(base("PermissionRequest", { tool_name: "shell" }), meta({ agent: "codex" }))?.kind, "codex.permission");
  assert.equal(normalizeHook(base("PreToolUse", {}), meta()), null, "bez nazwy narzędzia");
});

test("PostToolUse / PostToolUseFailure; brak tool_use_id w starszych buildach", () => {
  const ok = normalizeHook(base("PostToolUse", { tool_name: "Edit" }), meta());
  assert.deepEqual(ok && ok.kind === "tool.post" && { toolName: ok.toolName, toolUseId: ok.toolUseId, failed: ok.failed },
    { toolName: "Edit", toolUseId: null, failed: false });
  const bad = normalizeHook(base("PostToolUseFailure", { tool_name: "Edit", tool_use_id: "tu9" }), meta());
  assert.equal(bad?.kind === "tool.post" && bad.failed, true);
});

test("Stop: messageHead ≤160 znaków; Codex → codex.stop; StopFailure → klasa błędu", () => {
  const long = "a".repeat(500);
  const e = normalizeHook(base("Stop", { last_assistant_message: long, stop_hook_active: false }), meta());
  assert.equal(e?.kind, "stop");
  assert.ok(e?.kind === "stop" && e.messageHead && e.messageHead.length <= 160);
  assert.equal(normalizeHook(base("Stop", { session_id: "thr_abc", turn_id: "t1" }), meta({ agent: "codex" }))?.kind, "codex.stop");
  const f = normalizeHook(base("StopFailure", { error: { type: "overloaded_error", message: "x" } }), meta());
  assert.equal(f?.kind === "stop.failure" && f.error, "overloaded_error");
  const g = normalizeHook(base("StopFailure", {}), meta());
  assert.equal(g?.kind === "stop.failure" && g.error, "unknown");
});

test("Subagent*, *Compact, SessionEnd, Interrupt (tylko Codex), Notification", () => {
  assert.equal(normalizeHook(base("SubagentStart", { agent_id: "ag1", agent_type: "Explore" }), meta())?.kind, "subagent.start");
  assert.equal(normalizeHook(base("SubagentStop", { agent_id: "ag1" }), meta())?.kind, "subagent.stop");
  assert.equal(normalizeHook(base("SubagentStop", {}), meta()), null);
  assert.equal(normalizeHook(base("PreCompact", { trigger: "auto" }), meta())?.kind, "compact.pre");
  assert.equal(normalizeHook(base("PostCompact", { trigger: "manual" }), meta())?.kind, "compact.post");
  const end = normalizeHook(base("SessionEnd", { reason: "prompt_input_exit" }), meta());
  assert.equal(end?.kind === "session.end" && end.reason, "prompt_input_exit");
  assert.equal(normalizeHook(base("Interrupt", { session_id: "thr_abc" }), meta({ agent: "codex" }))?.kind, "codex.interrupt");
  assert.equal(normalizeHook(base("Interrupt"), meta()), null);
  const n = normalizeHook(base("Notification", { notification_type: "idle_prompt" }), meta());
  assert.equal(n?.kind === "notification" && n.type, "idle_prompt");
  assert.equal(normalizeHook(base("Notification", {}), meta()), null);
});

test("tolerancja: nieznane zdarzenia, zły payload, zły sid, brak czasu → null; nieznane pola ignorowane", () => {
  assert.equal(normalizeHook(base("CosNowego"), meta()), null);
  assert.equal(normalizeHook(null, meta()), null);
  assert.equal(normalizeHook([], meta()), null);
  assert.equal(normalizeHook(base("Stop", { session_id: "" }), meta()), null);
  assert.equal(normalizeHook(base("Stop", { session_id: "../../etc" }), meta()), null);
  assert.equal(normalizeHook(base("Stop"), { ...meta(), receivedAt: Number.NaN }), null);
  const e = normalizeHook(base("UserPromptSubmit", { foo: { bar: 1 }, cwd: 42, transcript_path: null }), meta());
  assert.deepEqual(e, { sid: SID, agent: "claude", at: AT, cwd: null, transcriptPath: null, permissionMode: "default", kind: "prompt" });
});

test("Codex: rollout może być null, sid 'thr_…', przebieg przez reduktor", () => {
  const m = meta({ agent: "codex" });
  const sid = "thr_0123456789";
  const evs = [
    normalizeHook({ session_id: sid, turn_id: "t0", transcript_path: null, cwd: "/w", model: "gpt-5", hook_event_name: "SessionStart" }, m),
    normalizeHook({ session_id: sid, turn_id: "t1", cwd: "/w", hook_event_name: "UserPromptSubmit", prompt: "x" }, { ...m, receivedAt: AT + 1 }),
    normalizeHook({ session_id: sid, turn_id: "t1", cwd: "/w", hook_event_name: "PermissionRequest", tool_name: "shell" }, { ...m, receivedAt: AT + 2 }),
  ];
  let s = emptyState();
  for (const e of evs) { assert.ok(e); s = reduce(s, e); }
  assert.equal(s.sessions[sid].agent, "codex");
  assert.equal(s.sessions[sid].model, "gpt-5");
  assert.equal(s.sessions[sid].phase, "waiting");
  assert.equal(s.sessions[sid].transcriptPath, null);
});

test("Stop z shima v2: last_assistant_head zamiast last_assistant_message", () => {
  const e = normalizeHook(base("Stop", { last_assistant_head: "Skończyłem testy.", prompt_chars: 42 }), meta({ agent: "codex" }));
  assert.equal(e?.kind, "codex.stop");
  assert.equal(e?.kind === "codex.stop" && e.messageHead, "Skończyłem testy.");
  // Pełna wiadomość ma pierwszeństwo przed początkiem.
  const both = normalizeHook(base("Stop", { last_assistant_message: "Pełna", last_assistant_head: "Początek" }), meta());
  assert.equal(both?.kind === "stop" && both.messageHead, "Pełna");
});

test("WP-GLAUKA-ROZMOWA §5.7: permission_mode = sama nazwa trybu (enum), inne → null, brak pola = brak klucza; reduktor zapisuje tryb", () => {
  const bypass = normalizeHook(base("UserPromptSubmit", { permission_mode: "bypassPermissions" }), meta());
  assert.equal(bypass && "permissionMode" in bypass && bypass.permissionMode, "bypassPermissions");
  const odd = normalizeHook(base("UserPromptSubmit", { permission_mode: "rm -rf /" }), meta());
  assert.equal(odd && "permissionMode" in odd ? odd.permissionMode : "brak", null);
  const { permission_mode: _p, ...noMode } = base("Stop");
  const none = normalizeHook(noMode, meta());
  assert.equal(none && "permissionMode" in none, false);
  const s1 = reduce(emptyState(), bypass!);
  assert.equal(s1.sessions[SID].permissionMode, "bypassPermissions");
  const s2 = reduce(s1, normalizeHook(base("Stop"), meta({ receivedAt: AT + 1000 }))!);
  assert.equal(s2.sessions[SID].permissionMode, "default");
});
