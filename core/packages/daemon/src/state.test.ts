import { test } from "node:test";
import assert from "node:assert/strict";
import {
  BACKGROUND_NOTE_MAX_MS, ROLLOUT_MARGIN_MS, backgroundRunning, emptyState, reduce, restoreFromStorage, sessionSources, snapshotForStorage,
  type AgentEvent, type SessionRec, type State,
} from "./state";

const SID = "11111111-2222-3333-4444-555555555555";
const T0 = 1_000_000;

type Hook = Extract<AgentEvent, { sid: string; agent: string }>;
type Dist<U> = U extends unknown ? Omit<U, "sid" | "agent"> & Partial<Pick<Hook, "sid" | "agent">> : never;
function ev(e: Dist<Hook>): AgentEvent {
  return { sid: SID, agent: "claude", ...e } as AgentEvent;
}
function run(events: AgentEvent[], state: State = emptyState()): State {
  return events.reduce(reduce, state);
}
function rec(s: State, sid = SID): SessionRec {
  const r = s.sessions[sid];
  assert.ok(r, `brak sesji ${sid}`);
  return r;
}
const start = (at = T0, extra: Partial<Extract<Hook, { kind: "session.start" }>> = {}) =>
  ev({ kind: "session.start", at, cwd: "/w", source: "startup", ...extra });
const prompt = (at: number) => ev({ kind: "prompt", at });
const requested = (at: number, requestId = "r1", toolName = "Bash", toolUseId: string | null = "tu1") =>
  ev({ kind: "decision.requested", at, requestId, toolName, toolUseId });
const post = (at: number, toolName = "Bash", toolUseId: string | null = "tu1") =>
  ev({ kind: "tool.post", at, toolName, toolUseId, failed: false });
/** Sesja w trakcie tury od T0+10. */
const working = () => run([start(), prompt(T0 + 10)]);

// ───────── session.start ─────────

test("session.start startup: upsert, idle/hook/certain, metadane i terminal z eventu", () => {
  const s = run([start(T0, { title: "Tytuł", model: "claude-opus", transcriptPath: "/t.jsonl",
    terminal: { mcTerminalId: "mc1", termSessionId: "ts1", termProgram: "iTerm.app" } })]);
  const r = rec(s);
  assert.equal(r.phase, "idle");
  assert.equal(r.phaseSrc, "hook");
  assert.equal(r.certainty, "certain");
  assert.equal(r.endedAt, null);
  assert.deepEqual(r.subagents, []);
  assert.equal(r.hookError, null);
  assert.equal(r.title, "Tytuł");
  assert.equal(r.cwd, "/w");
  assert.equal(r.model, "claude-opus");
  assert.equal(r.transcriptPath, "/t.jsonl");
  assert.deepEqual(r.terminal, { mcTerminalId: "mc1", termSessionId: "ts1", termProgram: "iTerm.app", tty: null });
  assert.equal(r.startedAt, T0);
  assert.equal(s.rev, 1);
  assert.equal(r.rev, 1);
});

test("session.start resume/fork: zeruje koniec, subagentów i błąd; terminal zostaje, gdy nie podany", () => {
  for (const source of ["resume", "fork"] as const) {
    let s = run([start(T0, { terminal: { mcTerminalId: "mc1" } }), prompt(T0 + 1),
      ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }),
      ev({ kind: "stop.failure", at: T0 + 3, error: "rate_limit" }),
      ev({ kind: "session.end", at: T0 + 4, reason: "exit" })]);
    assert.equal(rec(s).phase, "ended");
    s = reduce(s, start(T0 + 10, { source }));
    const r = rec(s);
    assert.equal(r.phase, "idle");
    assert.equal(r.endedAt, null);
    assert.equal(r.hookError, null);
    assert.deepEqual(r.subagents, []);
    assert.equal(r.terminal.mcTerminalId, "mc1");
    assert.equal(r.startedAt, T0 + 10);
  }
});

test("session.start clear: jak startup + lastStop=null; startup zachowuje lastStop", () => {
  const stopped = run([start(), prompt(T0 + 1), ev({ kind: "stop", at: T0 + 2, messageHead: "gotowe" })]);
  assert.ok(rec(stopped).lastStop);
  assert.ok(rec(reduce(stopped, start(T0 + 3, { source: "resume" }))).lastStop);
  assert.equal(rec(reduce(stopped, start(T0 + 3, { source: "clear" }))).lastStop, null);
});

test("session.start compact: nie zmienia fazy", () => {
  const s = run([...[start(), prompt(T0 + 1)], start(T0 + 5, { source: "compact", title: "Nowy" })]);
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).turnStartedAt, T0 + 1);
  assert.equal(rec(s).title, "Nowy");
});

test("session.start nowego procesu wypiera otwarte decyzje", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1"), start(T0 + 3, { source: "resume" })]);
  assert.deepEqual(rec(s).pending, []);
  assert.deepEqual(s.lastSuperseded, ["r1"]);
});

// ───────── prompt ─────────

test("prompt: working, turnStartedAt, czyści waitTool/hookError/subagentów i wypiera pending", () => {
  let s = run([start(), prompt(T0 + 1), ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }),
    requested(T0 + 3, "r1"), requested(T0 + 4, "r2", "Edit", "tu2")]);
  assert.deepEqual(rec(s).pending, ["r1", "r2"]);
  s = reduce(s, prompt(T0 + 5));
  const r = rec(s);
  assert.equal(r.phase, "working");
  assert.equal(r.turnStartedAt, T0 + 5);
  assert.equal(r.waitTool, null);
  assert.equal(r.hookError, null);
  assert.deepEqual(r.subagents, []);
  assert.deepEqual(r.pending, []);
  assert.deepEqual(s.lastSuperseded, ["r1", "r2"]);
  // Kolejne zdarzenie już nic nie wypiera.
  assert.deepEqual(reduce(s, post(T0 + 6, "Read", "x")).lastSuperseded, []);
});

test("prompt dla nieznanej sesji tworzy rekord (demon wstał w trakcie)", () => {
  const s = reduce(emptyState(), ev({ kind: "prompt", at: T0, cwd: "/w" }));
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).cwd, "/w");
  assert.equal(rec(s).rev, 1);
});

// ───────── decyzje ─────────

test("decision.requested: blocked, pending += id, waitTool, detail = narzędzie", () => {
  const r = rec(run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1")]));
  assert.equal(r.phase, "blocked");
  assert.deepEqual(r.pending, ["r1"]);
  assert.deepEqual(r.waitTool, { toolUseId: "tu1", toolName: "Bash" });
  assert.equal(r.detail, "Bash");
});

test("decision.answered: pending −= id; working dopiero przy pustym pending", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1"), requested(T0 + 3, "r2", "Edit", "tu2")]);
  s = reduce(s, ev({ kind: "decision.answered", at: T0 + 4, requestId: "r1" }));
  assert.equal(rec(s).phase, "blocked");
  assert.deepEqual(rec(s).pending, ["r2"]);
  s = reduce(s, ev({ kind: "decision.answered", at: T0 + 5, requestId: "r2" }));
  assert.equal(rec(s).phase, "working");
  assert.deepEqual(rec(s).pending, []);
  // Odpowiedź na nieznaną decyzję nic nie zmienia.
  assert.equal(reduce(s, ev({ kind: "decision.answered", at: T0 + 6, requestId: "zz" })), s);
});

test("decision.passthrough: pending −= id; przy pustym → waiting 'dialog w terminalu'", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1"), requested(T0 + 3, "r2", "Edit", "tu2")]);
  s = reduce(s, ev({ kind: "decision.passthrough", at: T0 + 4, requestId: "r1" }));
  assert.equal(rec(s).phase, "blocked");
  s = reduce(s, ev({ kind: "decision.passthrough", at: T0 + 5, requestId: "r2" }));
  assert.equal(rec(s).phase, "waiting");
  assert.equal(rec(s).detail, "dialog w terminalu");
});

test("S0 decision.resolved: disconnect bez tool.post → idle 'przerwane w terminalu'; po tool.post i dla terminal tylko pending", () => {
  // Esc w oknie zgody: Claude zrywa hook, narzędzie się nie wykonało — sesja stoi na prompcie.
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", null)]);
  s = reduce(s, ev({ kind: "decision.resolved", at: T0 + 3, requestId: "r1", how: "disconnect" }));
  assert.deepEqual([rec(s).phase, rec(s).certainty, rec(s).detail, rec(s).pending, rec(s).waitTool], ["idle", "probable", "przerwane w terminalu", [], null]);
  // „Yes” w terminalu: tool.post przestawia na working, resolved tylko zdejmuje pending.
  s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", null), post(T0 + 3, "Bash", "toolu_x"),
    ev({ kind: "decision.resolved", at: T0 + 4, requestId: "r1", how: "terminal" })]);
  assert.deepEqual([rec(s).phase, rec(s).pending], ["working", []]);
  // Druga otwarta decyzja zostaje: faza blocked bez zmian.
  s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1"), requested(T0 + 3, "r2", "Edit", "tu2"),
    ev({ kind: "decision.resolved", at: T0 + 4, requestId: "r1", how: "disconnect" })]);
  assert.deepEqual([rec(s).phase, rec(s).pending], ["blocked", ["r2"]]);
  // Nieznany requestId: ten sam stan (referencja).
  const same = reduce(s, ev({ kind: "decision.resolved", at: T0 + 5, requestId: "nie-ma", how: "terminal" }));
  assert.equal(same, s);
});

test("S0 poprawka: prompt/Stop/StopFailure sesji głównej nie wypierają decyzji subagenta; SubagentStop tego agenta — tak", () => {
  const sub = (at: number, requestId: string, agentId: string) =>
    ev({ kind: "decision.requested", at, requestId, toolName: "Bash", toolUseId: null, agentId });
  for (const end of [ev({ kind: "stop", at: T0 + 5 }), ev({ kind: "stop.failure", at: T0 + 5, error: "rate_limit" }), prompt(T0 + 5)]) {
    const s = run([start(), prompt(T0 + 1), sub(T0 + 2, "rs", "agent-1"), requested(T0 + 3, "rm", "Write", null), end]);
    assert.deepEqual(s.lastSuperseded, ["rm"], end.kind);
    assert.deepEqual(rec(s).pending, ["rs"], end.kind);
    assert.deepEqual(rec(s).subPending, [{ requestId: "rs", agentId: "agent-1" }], end.kind);
  }
  // Po Stopie odpowiedź na decyzję subagenta nie budzi sesji głównej.
  let s = run([start(), prompt(T0 + 1), sub(T0 + 2, "rs", "agent-1"), ev({ kind: "stop", at: T0 + 3 }),
    ev({ kind: "decision.answered", at: T0 + 4, requestId: "rs" })]);
  assert.deepEqual([rec(s).phase, rec(s).pending, rec(s).subPending], ["idle", [], []]);
  // SubagentStop innego agenta: bez zmian; tego agenta: wyparcie jego decyzji.
  s = run([start(), prompt(T0 + 1), sub(T0 + 2, "rs", "agent-1"), sub(T0 + 3, "rt", "agent-2"),
    ev({ kind: "subagent.stop", at: T0 + 4, agentId: "agent-9" })]);
  assert.deepEqual([s.lastSuperseded, rec(s).pending], [[], ["rs", "rt"]]);
  s = reduce(s, ev({ kind: "subagent.stop", at: T0 + 5, agentId: "agent-1" }));
  assert.deepEqual([s.lastSuperseded, rec(s).pending, rec(s).subPending.map((x) => x.agentId)], [["rs"], ["rt"], ["agent-2"]]);
  // Koniec sesji wypiera wszystko, a zapis na dysk nie niesie subPending.
  s = reduce(s, ev({ kind: "session.end", at: T0 + 6, reason: "exit" }));
  assert.deepEqual([s.lastSuperseded, rec(s).pending, rec(s).subPending], [["rt"], [], []]);
  assert.equal(snapshotForStorage(run([start(), sub(T0 + 1, "rs", "agent-1")])).includes("subPending"), false);
});

// ───────── tool.post ─────────

test("tool.post zgodny po toolUseId zdejmuje waiting/blocked", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1"),
    ev({ kind: "decision.passthrough", at: T0 + 3, requestId: "r1" })]);
  const r = rec(reduce(s, post(T0 + 4, "Bash", "tu1")));
  assert.equal(r.phase, "working");
  assert.equal(r.waitTool, null);
  const blocked = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1")]);
  assert.equal(rec(reduce(blocked, post(T0 + 3, "Bash", "tu1"))).phase, "working");
});

test("tool.post bez id po obu stronach: dopasowanie po nazwie narzędzia", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", null),
    ev({ kind: "decision.passthrough", at: T0 + 3, requestId: "r1" })]);
  assert.equal(rec(reduce(s, post(T0 + 4, "Edit", null))).phase, "waiting");
  assert.equal(rec(reduce(s, post(T0 + 4, "Bash", null))).phase, "working");
});

test("tool.post z id dopasowany po nazwie, gdy czekanie nie zna id (PermissionRequest)", () => {
  // permission.shown z PermissionRequest: waitTool.toolUseId === null.
  const shown = run([start(), prompt(T0 + 1), ev({ kind: "permission.shown", at: T0 + 2, toolName: "Bash", toolUseId: null })]);
  assert.equal(rec(shown).phase, "waiting");
  assert.equal(rec(reduce(shown, post(T0 + 3, "Edit", "toolu_1"))).phase, "waiting", "inna nazwa — bez zmiany");
  const r = rec(reduce(shown, post(T0 + 3, "Bash", "toolu_1")));
  assert.equal(r.phase, "working");
  assert.equal(r.waitTool, null);
  // To samo dla decyzji z mostka bez id (blocked i po passthrough).
  const blocked = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", null)]);
  assert.equal(rec(reduce(blocked, post(T0 + 3, "Bash", "toolu_1"))).phase, "working");
  const passed = reduce(blocked, ev({ kind: "decision.passthrough", at: T0 + 3, requestId: "r1" }));
  assert.equal(rec(passed).phase, "waiting");
  assert.equal(rec(reduce(passed, post(T0 + 4, "Bash", "toolu_1"))).phase, "working");
});

test("tool.post niezgodny: tylko lastHookAt", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1"),
    ev({ kind: "decision.passthrough", at: T0 + 3, requestId: "r1" })]);
  const before = rec(s);
  const after = rec(reduce(s, post(T0 + 9, "Bash", "inny")));
  assert.equal(after.phase, "waiting");
  assert.deepEqual(after.waitTool, before.waitTool);
  assert.equal(after.lastHookAt, T0 + 9);
  assert.equal(after.rev, before.rev + 1);
  // Jedno id po jednej stronie — brak dopasowania po nazwie.
  assert.equal(rec(reduce(s, post(T0 + 9, "Bash", null))).phase, "waiting");
});

test("tool.post w trakcie tury nie zmienia fazy ani opisu", () => {
  const s = working();
  const r = rec(reduce(s, post(T0 + 20, "Read", "x")));
  assert.equal(r.phase, "working");
  assert.equal(r.lastHookAt, T0 + 20);
});

// ───────── notification ─────────

test("notification permission_prompt / agent_needs_input: waiting tylko przy pustym pending", () => {
  const a = rec(reduce(working(), ev({ kind: "notification", at: T0 + 20, type: "permission_prompt" })));
  assert.equal(a.phase, "waiting");
  assert.equal(a.detail, "dialog w terminalu");
  const b = rec(reduce(working(), ev({ kind: "notification", at: T0 + 20, type: "agent_needs_input" })));
  assert.equal(b.phase, "waiting");
  assert.equal(b.detail, "czeka na odpowiedź");
  const blocked = run([start(), prompt(T0 + 1), requested(T0 + 2)]);
  assert.equal(rec(reduce(blocked, ev({ kind: "notification", at: T0 + 3, type: "permission_prompt" }))).phase, "blocked");
});

test("notification idle_prompt: working → idle probable tylko po starcie tury i bez pending", () => {
  const r = rec(reduce(working(), ev({ kind: "notification", at: T0 + 70_000, type: "idle_prompt" })));
  assert.equal(r.phase, "idle");
  assert.equal(r.certainty, "probable");
  assert.equal(r.detail, "bez Stop (idle_prompt)");
  // Starszy niż start tury — ignorowany co do fazy.
  assert.equal(rec(reduce(working(), ev({ kind: "notification", at: T0 + 5, type: "idle_prompt" }))).phase, "working");
  const blocked = run([start(), prompt(T0 + 1), requested(T0 + 2)]);
  assert.equal(rec(reduce(blocked, ev({ kind: "notification", at: T0 + 9, type: "idle_prompt" }))).phase, "blocked");
});

test("notification agent_completed / nieznana: tylko lastHookAt", () => {
  for (const type of ["agent_completed", "cos_nowego"]) {
    const s = working();
    const r = rec(reduce(s, ev({ kind: "notification", at: T0 + 30, type })));
    assert.equal(r.phase, "working");
    assert.equal(r.lastHookAt, T0 + 30);
  }
});

// ───────── stop ─────────

test("stop: idle certain, lastStop, czyści subagentów i waitTool", () => {
  const s = run([start(), prompt(T0 + 1), ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }),
    ev({ kind: "stop", at: T0 + 3, messageHead: "Zrobione." })]);
  const r = rec(s);
  assert.equal(r.phase, "idle");
  assert.equal(r.certainty, "certain");
  assert.deepEqual(r.lastStop, { at: T0 + 3, messageHead: "Zrobione." });
  assert.deepEqual(r.subagents, []);
  assert.equal(r.waitTool, null);
});

test("permutacja stop/prompt: stop starszy niż prompt jest ignorowany (ta sama referencja)", () => {
  const s = run([start(), prompt(T0 + 10)]);
  const after = reduce(s, ev({ kind: "stop", at: T0 + 5 }));
  assert.equal(after, s);
  assert.equal(rec(after).phase, "working");
  // I odwrotnie: prompt starszy niż już przyjęty Stop nie wznawia tury.
  const stopped = run([start(), prompt(T0 + 1), ev({ kind: "stop", at: T0 + 10 })]);
  assert.equal(reduce(stopped, prompt(T0 + 5)), stopped);
});

test("stop wypiera otwarte decyzje: requested → tool.post → stop → answered = idle", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1"), post(T0 + 3, "Bash", "tu1")]);
  assert.equal(rec(s).phase, "working");
  assert.deepEqual(rec(s).pending, ["r1"], "timeout hooka po stronie agenta — pending wisi");
  s = reduce(s, ev({ kind: "stop", at: T0 + 4 }));
  assert.equal(rec(s).phase, "idle");
  assert.deepEqual(rec(s).pending, []);
  assert.deepEqual(s.lastSuperseded, ["r1"]);
  const late = reduce(s, ev({ kind: "decision.answered", at: T0 + 5, requestId: "r1" }));
  assert.equal(rec(late), rec(s), "spóźniona odpowiedź mostka nie rusza sesji");
  assert.equal(rec(late).phase, "idle");
  // Po Stopie notyfikacje znów działają.
  assert.equal(rec(reduce(s, ev({ kind: "notification", at: T0 + 6, type: "permission_prompt" }))).phase, "waiting");
  // Pozostałe końce tury też wypierają.
  for (const end of [ev({ kind: "stop.failure", at: T0 + 4, error: "x" }), ev({ kind: "codex.stop", at: T0 + 4 }),
    ev({ kind: "codex.interrupt", at: T0 + 4 })]) {
    const e = reduce(run([start(), prompt(T0 + 1), requested(T0 + 2, "r2")]), end);
    assert.deepEqual(rec(e).pending, []);
    assert.deepEqual(e.lastSuperseded, ["r2"]);
  }
});

test("stop.failure: idle + hookError", () => {
  const r = rec(reduce(working(), ev({ kind: "stop.failure", at: T0 + 20, error: "rate_limit" })));
  assert.equal(r.phase, "idle");
  assert.equal(r.hookError, "rate_limit");
  assert.equal(rec(reduce(reduce(working(), ev({ kind: "stop.failure", at: T0 + 20, error: "x" })), prompt(T0 + 30))).hookError, null);
});

// ───────── subagenci ─────────

test("subagent.start: += id; idle → working", () => {
  const s = run([start(), ev({ kind: "subagent.start", at: T0 + 1, agentId: "a1" }),
    ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" })]);
  assert.deepEqual(rec(s).subagents, ["a1"]);
  assert.equal(rec(s).phase, "working");
});

test("subagent.stop: −= id, faza bez zmian", () => {
  const s = run([start(), prompt(T0 + 1), ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }),
    ev({ kind: "subagent.start", at: T0 + 3, agentId: "a2" }), ev({ kind: "subagent.stop", at: T0 + 4, agentId: "a1" })]);
  assert.deepEqual(rec(s).subagents, ["a2"]);
  assert.equal(rec(s).phase, "working");
});

test("permutacja: zgubiony subagent.stop nie zostawia subagenta po Stopie ani po prompcie", () => {
  const s = run([start(), prompt(T0 + 1), ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }),
    ev({ kind: "stop", at: T0 + 3 })]);
  assert.deepEqual(rec(s).subagents, []);
  const s2 = run([start(), prompt(T0 + 1), ev({ kind: "subagent.start", at: T0 + 2, agentId: "a1" }), prompt(T0 + 3)]);
  assert.deepEqual(rec(s2).subagents, []);
});

// ───────── compact ─────────

test("compact.pre: working 'compacting'; compact.post: faza bez zmian, detail ''", () => {
  let s = run([start(), ev({ kind: "compact.pre", at: T0 + 1 })]);
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).detail, "compacting");
  s = reduce(s, ev({ kind: "compact.post", at: T0 + 2 }));
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).detail, "");
});

// ───────── session.end ─────────

test("session.end: ended + endedAt; wypiera pending; późniejsze hooki go nie wskrzeszają", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r9"), ev({ kind: "session.end", at: T0 + 3, reason: "exit" })]);
  assert.equal(rec(s).phase, "ended");
  assert.equal(rec(s).endedAt, T0 + 3);
  assert.deepEqual(s.lastSuperseded, ["r9"]);
  const late = reduce(s, ev({ kind: "stop", at: T0 + 4 }));
  assert.equal(rec(late).phase, "ended");
  s = reduce(emptyState(), ev({ kind: "session.end", at: T0, reason: "exit" }));
  assert.deepEqual(s.sessions, {}, "koniec nieznanej sesji niczego nie tworzy");
});

test("permutacja session.end/session.start: koniec sprzed startu ignorowany, start sprzed końca też", () => {
  const s = run([start(T0), start(T0 + 100, { source: "resume" })]);
  const afterEnd = reduce(s, ev({ kind: "session.end", at: T0 + 50, reason: "exit" }));
  assert.equal(afterEnd, s);
  assert.equal(rec(afterEnd).phase, "idle");
  const ended = run([start(T0), ev({ kind: "session.end", at: T0 + 100, reason: "exit" })]);
  assert.equal(reduce(ended, start(T0 + 50, { source: "resume" })), ended);
  assert.equal(rec(reduce(ended, start(T0 + 150, { source: "resume" }))).phase, "idle");
});

// ───────── Codex ─────────

test("codex.permission: waiting 'dialog w terminalu (Codex)'; rollout.touch nowszy → working", () => {
  const cx = (e: Dist<Hook>) => ev({ ...e, agent: "codex", sid: "thr_abc123" } as Dist<Hook>);
  let s = run([cx({ kind: "session.start", at: T0, cwd: "/w", source: "startup" }), cx({ kind: "prompt", at: T0 + 1 }),
    cx({ kind: "codex.permission", at: T0 + 2, toolName: "shell" })]);
  assert.equal(rec(s, "thr_abc123").phase, "waiting");
  assert.equal(rec(s, "thr_abc123").detail, "dialog w terminalu (Codex)");
  assert.equal(reduce(s, { kind: "rollout.touch", sid: "thr_abc123", at: T0 + 3, mtime: T0 + 1 }), s, "starszy mtime nic nie zmienia");
  // Zapis rolloutu tuż po hooku PermissionRequest (w marginesie) to jeszcze ten sam dialog.
  assert.equal(reduce(s, { kind: "rollout.touch", sid: "thr_abc123", at: T0 + 900, mtime: T0 + 800 }), s, "touch w marginesie");
  s = reduce(s, { kind: "rollout.touch", sid: "thr_abc123", at: T0 + 3000, mtime: T0 + 2900 });
  assert.equal(rec(s, "thr_abc123").phase, "working");
  assert.equal(rec(s, "thr_abc123").lastEventAt, T0 + 2900);
});

test("rollout.touch: granica ROLLOUT_MARGIN_MS (mtime ≤ lastEventAt + margines = ten sam dialog)", () => {
  assert.equal(ROLLOUT_MARGIN_MS, 1_500);
  const cx = (e: Dist<Hook>) => ev({ ...e, agent: "codex", sid: "thr_abc123" } as Dist<Hook>);
  const s = run([cx({ kind: "session.start", at: T0, cwd: "/w", source: "startup" }), cx({ kind: "prompt", at: T0 + 1 }),
    cx({ kind: "codex.permission", at: T0 + 2, toolName: "shell" })]);
  const last = rec(s, "thr_abc123").lastEventAt;
  assert.equal(reduce(s, { kind: "rollout.touch", sid: "thr_abc123", at: last + 5_000, mtime: last + ROLLOUT_MARGIN_MS }), s);
  const after = reduce(s, { kind: "rollout.touch", sid: "thr_abc123", at: last + 5_000, mtime: last + ROLLOUT_MARGIN_MS + 1 });
  assert.equal(rec(after, "thr_abc123").phase, "working");
  assert.equal(rec(after, "thr_abc123").certainty, "probable");
});

test("rollout.touch poza waiting nic nie zmienia (idle, working, ended)", () => {
  const cx = (e: Dist<Hook>) => ev({ ...e, agent: "codex", sid: "thr_abc123" } as Dist<Hook>);
  const touch = (at: number): AgentEvent => ({ kind: "rollout.touch", sid: "thr_abc123", at, mtime: at });
  const idle = run([cx({ kind: "session.start", at: T0, cwd: "/w", source: "startup" })]);
  const busy = reduce(idle, cx({ kind: "prompt", at: T0 + 1 }));
  const ended = reduce(idle, cx({ kind: "session.end", at: T0 + 1, reason: "exit" }));
  for (const s of [idle, busy, ended]) {
    const before = rec(s, "thr_abc123");
    assert.equal(reduce(s, touch(T0 + 60_000)), s, before.phase);
  }
});

test("codex.stop i codex.interrupt → idle", () => {
  const cx = (e: Dist<Hook>) => ev({ ...e, agent: "codex", sid: "thr_abc123" } as Dist<Hook>);
  const base = run([cx({ kind: "session.start", at: T0, cwd: "/w", source: "startup" }), cx({ kind: "prompt", at: T0 + 1 })]);
  assert.equal(rec(reduce(base, cx({ kind: "codex.stop", at: T0 + 5 })), "thr_abc123").phase, "idle");
  assert.equal(rec(reduce(base, cx({ kind: "codex.interrupt", at: T0 + 5 })), "thr_abc123").phase, "idle");
});

// ───────── cli.sync ─────────

const cli = (at: number, state: string | null, extra: Record<string, unknown> = {}): AgentEvent =>
  ({ kind: "cli.sync", at, sessions: [{ sid: SID, state, name: "Nazwa z CLI", cwd: "/cli", kind: "interactive", startedAt: T0 - 5, ...extra }] });

test("cli.sync: nieznana sesja → rekord cli z mapą stanów, name → title", () => {
  const cases: [string | null, string, string][] = [
    ["running", "working", "probable"], ["working", "working", "probable"], ["waiting", "waiting", "probable"],
    ["needs_input", "waiting", "probable"], ["blocked", "waiting", "probable"], ["idle", "idle", "probable"],
    ["done", "idle", "probable"], ["dziwny", "idle", "guess"], [null, "idle", "guess"],
  ];
  for (const [state, phase, certainty] of cases) {
    const r = rec(reduce(emptyState(), cli(T0, state)));
    assert.equal(r.phase, phase, String(state));
    assert.equal(r.certainty, certainty, String(state));
    assert.equal(r.phaseSrc, "cli");
    assert.equal(r.title, "Nazwa z CLI");
    assert.equal(r.cwd, "/cli");
    assert.equal(r.kind, "interactive");
    assert.equal(r.startedAt, T0 - 5);
  }
});

test("cli.sync nie nadpisuje świeżego hooka (tylko metadane)", () => {
  let s = working(); // lastHookAt = T0+10
  s = reduce(s, cli(T0 + 1000, "done"));
  s = reduce(s, cli(T0 + 3000, "done"));
  s = reduce(s, cli(T0 + 5000, "done"));
  const r = rec(s);
  assert.equal(r.phase, "working");
  assert.equal(r.phaseSrc, "hook");
  assert.equal(r.title, "Nazwa z CLI");
  assert.equal(r.cwd, "/w", "cwd z hooka zostaje");
  // Identyczny sync bez zmian → ta sama referencja.
  assert.equal(reduce(s, cli(T0 + 6000, "done")), s);
});

test("cli.sync nadpisuje fazę hooka dopiero przy 2. niezgodności z rzędu i starym hooku", () => {
  // Pierwszy sync przy świeżym hooku wnosi tylko metadane (tytuł) — to zmiana widoczna.
  let s = reduce(working(), cli(T0 + 1000, "done"));
  const before = s;
  s = reduce(s, cli(T0 + 30_000, "done"));
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).cliDisagree, 1);
  assert.equal(rec(s).rev, rec(before).rev, "licznik techniczny nie podbija rev sesji");
  assert.equal(s.rev, before.rev, "ani rev stanu");
  // Zgodny sync zeruje licznik.
  const agreed = reduce(s, cli(T0 + 31_000, "working"));
  assert.equal(rec(agreed).cliDisagree, 0);
  s = reduce(s, cli(T0 + 32_000, "done"));
  assert.equal(rec(s).phase, "idle");
  assert.equal(rec(s).certainty, "probable");
  assert.equal(rec(s).phaseSrc, "cli");
  // Hook po nadpisaniu przywraca władzę hooków.
  s = reduce(s, prompt(T0 + 40_000));
  assert.equal(rec(s).phaseSrc, "hook");
  assert.equal(rec(s).phase, "working");
});

test("Stop z poleceniem w tle: zwykły koniec tury (idle), licznik daje tylko dopisek do Stopu tury <task-notification> albo granicy; restart go nie przywraca", () => {
  const stop = (at: number, background?: number) => ev({ kind: "stop", at, messageHead: "started", ...(background ? { background } : {}) });
  let s = run([start(), prompt(T0 + 10), stop(T0 + 1_000, 1)]);
  assert.deepEqual([rec(s).phase, rec(s).background, rec(s).lastStop?.at], ["idle", 1, T0 + 1_000]);
  assert.equal(backgroundRunning(rec(s), T0 + 5_000), true);
  assert.equal(backgroundRunning(rec(s), T0 + 1_000 + BACKGROUND_NOTE_MAX_MS), false, "granica dopisku");
  // Lista CLI mówi idle: zgodna z fazą, nic do nadpisania.
  s = reduce(s, cli(T0 + 30_000, "idle"));
  s = reduce(s, cli(T0 + 32_000, "idle"));
  assert.deepEqual([rec(s).phase, rec(s).phaseSrc], ["idle", "hook"]);
  // Tura z <task-notification>: praca jak zwykle, licznik z poprzedniego Stopu trwa do jej Stopu (bez dopisku w pracy).
  s = reduce(s, prompt(T0 + 40_000));
  assert.deepEqual([rec(s).phase, rec(s).background, backgroundRunning(rec(s), T0 + 40_500)], ["working", 1, false]);
  s = reduce(s, stop(T0 + 41_000));
  assert.deepEqual([rec(s).phase, rec(s).background, backgroundRunning(rec(s), T0 + 41_500)], ["idle", 0, false]);
  // Restart usługi w połowie polecenia: zapis nie niesie licznika, rekord odtworzony nie ma dopisku.
  const saved = snapshotForStorage(run([start(), prompt(T0 + 10), stop(T0 + 1_000, 1)]));
  assert.equal(saved.includes('"background"'), false, "zapis bez licznika poleceń w tle");
  const restored = restoreFromStorage(saved, T0 + 5_000);
  assert.equal("background" in rec(restored), false);
  assert.equal(backgroundRunning(rec(restored), T0 + 5_000), false);
});

test("cli.sync: hook ze świeżym zdarzeniem między syncami zeruje licznik; pending blokuje nadpisanie", () => {
  let s = working();
  s = reduce(s, cli(T0 + 30_000, "done"));
  s = reduce(s, post(T0 + 30_500, "Read", "x"));
  s = reduce(s, cli(T0 + 51_000, "done"));
  assert.equal(rec(s).phase, "working");
  const blocked = run([start(), prompt(T0 + 1), requested(T0 + 2)]);
  const b = run([cli(T0 + 60_000, "done"), cli(T0 + 70_000, "done")], blocked);
  assert.equal(rec(b).phase, "blocked");
});

test("cli.sync nie wskrzesza zakończonej sesji", () => {
  const s = run([start(), ev({ kind: "session.end", at: T0 + 1, reason: "exit" }),
    cli(T0 + 60_000, "working"), cli(T0 + 70_000, "working")]);
  assert.equal(rec(s).phase, "ended");
});

// ───────── proc.sync ─────────

const proc = (at: number, sessions: { sid: string; pid: number | null; tty: string | null }[]): AgentEvent =>
  ({ kind: "proc.sync", at, sessions });

test("proc.sync: tty dla znanych sid, nieznane pomijane", () => {
  const s = run([start(), proc(T0 + 1, [{ sid: SID, pid: 42, tty: "ttys004" }, { sid: "obca-sesja-123", pid: 7, tty: "ttys001" }])]);
  assert.equal(rec(s).terminal.tty, "ttys004");
  assert.equal(rec(s).pid, 42);
  assert.equal(s.sessions["obca-sesja-123"], undefined);
});

test("proc.sync kończy sesję hookową, której pid zniknął (>5 s od hooka)", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1"), proc(T0 + 3, [{ sid: SID, pid: 42, tty: "ttys004" }])]);
  // Za wcześnie od ostatniego hooka — czeka.
  const early = reduce(s, proc(T0 + 4000, []));
  assert.equal(rec(early).phase, "blocked");
  // Pierwszy brak po ciszy to jeszcze histereza: licznik techniczny, bez rev.
  s = reduce(early, proc(T0 + 6000, []));
  assert.equal(rec(s).phase, "blocked");
  assert.equal(rec(s).procMissing, 1);
  assert.equal(rec(s).rev, rec(early).rev);
  assert.equal(s.rev, early.rev);
  s = reduce(s, proc(T0 + 8000, []));
  assert.equal(rec(s).phase, "ended");
  assert.equal(rec(s).endedAt, T0 + 8000);
  assert.equal(rec(s).endedBy, "proc");
  assert.deepEqual(s.lastSuperseded, ["r1"]);
  // Sesja, której nigdy nie było na liście, nie jest kończona.
  const never = run([start(), proc(T0 + 60_000, []), proc(T0 + 70_000, [])]);
  assert.equal(rec(never).phase, "idle");
});

test("proc.sync: obecność na liście liczy się także bez pid", () => {
  const s = run([start(), proc(T0 + 1, [{ sid: SID, pid: null, tty: null }]),
    proc(T0 + 60_000, []), proc(T0 + 70_000, [])]);
  assert.equal(rec(s).phase, "ended");
  assert.equal(rec(s).endedBy, "proc");
});

test("proc.sync: pojedyncze potknięcie listy procesów nie kończy sesji", () => {
  let s = run([start(), proc(T0 + 1, [{ sid: SID, pid: 42, tty: "ttys004" }])]);
  s = reduce(s, proc(T0 + 60_000, []));
  s = reduce(s, proc(T0 + 62_000, [{ sid: SID, pid: 42, tty: "ttys004" }]));
  assert.equal(rec(s).procMissing, 0);
  s = reduce(s, proc(T0 + 64_000, []));
  assert.equal(rec(s).phase, "idle", "licznik wyzerowany przez obecność na liście");
});

test("koniec z proc.sync jest miękki: nowszy hook przywraca sesję; SessionEnd zostaje twardy", () => {
  let s = run([start(), proc(T0 + 1, [{ sid: SID, pid: 42, tty: "ttys004" }]),
    proc(T0 + 60_000, []), proc(T0 + 62_000, [])]);
  assert.equal(rec(s).phase, "ended");
  // Hook sprzed końca (przestawiony) nic nie zmienia.
  assert.equal(reduce(s, prompt(T0 + 61_000)), s);
  s = reduce(s, prompt(T0 + 63_000));
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).phaseSrc, "hook");
  assert.equal(rec(s).endedAt, null);
  assert.equal(rec(s).endedBy, null);
  // Stop po wskrzeszeniu też działa.
  const st = run([start(), proc(T0 + 1, [{ sid: SID, pid: 42, tty: null }]), proc(T0 + 60_000, []),
    proc(T0 + 62_000, []), ev({ kind: "stop", at: T0 + 63_000 })]);
  assert.equal(rec(st).phase, "idle");
  // SessionEnd: późniejszy prompt nie wskrzesza.
  const hard = run([start(), ev({ kind: "session.end", at: T0 + 1, reason: "exit" })]);
  assert.equal(rec(hard).endedBy, "hook");
  assert.equal(reduce(hard, prompt(T0 + 100)), hard);
});

// ───────── zapis / odtworzenie ─────────

test("restore bez pending: phaseSrc restored, certainty guess, blocked → waiting", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1")]);
  const json = snapshotForStorage(s);
  assert.ok(!json.includes("r1"), "requestId nie trafia na dysk");
  const r = rec(restoreFromStorage(json, T0 + 10));
  assert.deepEqual(r.pending, []);
  assert.equal(r.phaseSrc, "restored");
  assert.equal(r.certainty, "guess");
  assert.equal(r.phase, "waiting");
  assert.equal(r.cwd, "/w");
});

test("restore pomija sesje zakończone >7 dni temu; uszkodzony zapis = pusty stan", () => {
  const s = run([start(), ev({ kind: "session.end", at: T0 + 1, reason: "exit" })]);
  const json = snapshotForStorage(s);
  assert.ok(restoreFromStorage(json, T0 + 6 * 86_400_000).sessions[SID]);
  assert.equal(restoreFromStorage(json, T0 + 8 * 86_400_000).sessions[SID], undefined);
  assert.deepEqual(restoreFromStorage("{nie json", T0).sessions, {});
  assert.deepEqual(restoreFromStorage({ sessions: [null, 5, { sid: "" }] }, T0).sessions, {});
});

test("zdarzenie restore dokłada tylko nieznane sesje; hook przejmuje odtworzoną", () => {
  const saved = snapshotForStorage(run([start(), prompt(T0 + 1)]));
  let s = reduce(emptyState(), { kind: "restore", at: T0 + 100, snapshot: saved });
  assert.equal(rec(s).phaseSrc, "restored");
  const live = run([start(T0 + 200)]);
  assert.equal(reduce(live, { kind: "restore", at: T0 + 300, snapshot: saved }), live);
  s = reduce(s, ev({ kind: "stop", at: T0 + 400 }));
  assert.equal(rec(s).phaseSrc, "hook");
  assert.equal(rec(s).certainty, "certain");
  // CLI nadpisuje odtworzoną (zgadniętą) fazę od razu.
  const r2 = reduce(emptyState(), { kind: "restore", at: T0 + 100, snapshot: saved });
  assert.equal(rec(reduce(r2, cli(T0 + 200, "done"))).phase, "idle");
});

// ───────── permutacje i własności ─────────

test("permutacja: zgubiony Stop + idle_prompt kończy turę jako probable", () => {
  const s = run([start(), prompt(T0 + 1), post(T0 + 2, "Read", "x"),
    ev({ kind: "notification", at: T0 + 61_000, type: "idle_prompt" })]);
  assert.equal(rec(s).phase, "idle");
  assert.equal(rec(s).certainty, "probable");
  // Spóźniony prawdziwy Stop podnosi pewność.
  assert.equal(rec(reduce(s, ev({ kind: "stop", at: T0 + 61_500 }))).certainty, "certain");
});

test("permutacja: odpowiedź po passthrough + tool.post", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1"),
    ev({ kind: "decision.passthrough", at: T0 + 3, requestId: "r1" })]);
  assert.equal(rec(s).phase, "waiting");
  // Spóźniona odpowiedź mostka na już wypuszczoną decyzję — bez efektu.
  assert.equal(reduce(s, ev({ kind: "decision.answered", at: T0 + 4, requestId: "r1" })), s);
  // Użytkownik zatwierdził w terminalu: narzędzie się wykonało.
  s = reduce(s, post(T0 + 5, "Bash", "tu1"));
  assert.equal(rec(s).phase, "working");
  assert.equal(rec(s).waitTool, null);
});

test("permutacja: tool.post przed passthrough — passthrough nie cofa do waiting", () => {
  let s = run([start(), prompt(T0 + 1), requested(T0 + 2, "r1", "Bash", "tu1"), post(T0 + 3, "Bash", "tu1")]);
  assert.equal(rec(s).phase, "working");
  s = reduce(s, ev({ kind: "decision.passthrough", at: T0 + 4, requestId: "r1" }));
  assert.equal(rec(s).phase, "working");
  assert.deepEqual(rec(s).pending, []);
});

test("rozszerzenie: narzędzie po Stopie bez promptu (zgubiony prompt) → working probable", () => {
  const stopped = run([start(), prompt(T0 + 1), ev({ kind: "stop", at: T0 + 2 })]);
  const r = rec(reduce(stopped, ev({ kind: "tool.pre", at: T0 + 9, toolName: "Grep" })));
  assert.equal(r.phase, "working");
  assert.equal(r.certainty, "probable");
  assert.equal(r.detail, "Grep");
  // Narzędzie sprzed Stopu (przestawione) nic nie wznawia.
  assert.equal(rec(reduce(stopped, post(T0 + 1, "Read", "x"))).phase, "idle");
});

test("rev rośnie tylko przy zmianie; brak zmiany = identyczna referencja", () => {
  const s = working();
  const r0 = rec(s);
  const same = reduce(s, ev({ kind: "subagent.stop", at: T0 + 10, agentId: "nie-ma" }));
  assert.equal(same, s, "lastHookAt i reszta bez zmian");
  const changed = reduce(s, ev({ kind: "subagent.stop", at: T0 + 11, agentId: "nie-ma" }));
  assert.notEqual(changed, s);
  assert.equal(changed.rev, s.rev + 1);
  assert.equal(rec(changed).rev, r0.rev + 1);
  // Inne sesje zachowują referencje.
  const two = reduce(changed, ev({ kind: "prompt", sid: "inna-sesja-1234", at: T0 + 12 }));
  assert.equal(rec(two), rec(changed));
  assert.equal(reduce(two, proc(T0 + 13, [])), two);
});

test("reduktor nie mutuje wejścia", () => {
  const s = run([start(), prompt(T0 + 1), requested(T0 + 2)]);
  const frozen = JSON.stringify(s);
  run([post(T0 + 3), ev({ kind: "stop", at: T0 + 4 }), cli(T0 + 50_000, "done"), proc(T0 + 60_000, [])], s);
  assert.equal(JSON.stringify(s), frozen);
});

// ───────── sessionSources ─────────

test("sessionSources: sesja tylko z cli.sync = cliOnly; pierwszy hook przenosi ją do hooked; zakończona nie liczy się", () => {
  assert.deepEqual(sessionSources(null), { live: 0, hooked: 0, cliOnly: 0 });
  let s = reduce(emptyState(), cli(T0, "running"));
  assert.deepEqual(sessionSources(s), { live: 1, hooked: 0, cliOnly: 1 }, "sesja sprzed hooków: wiersz bez zdarzeń na żywo");
  s = reduce(s, prompt(T0 + 10));
  assert.deepEqual(sessionSources(s), { live: 1, hooked: 1, cliOnly: 0 });
  s = reduce(s, ev({ kind: "session.end", at: T0 + 20, reason: "exit" }));
  assert.deepEqual(sessionSources(s), { live: 0, hooked: 0, cliOnly: 0 });
});
