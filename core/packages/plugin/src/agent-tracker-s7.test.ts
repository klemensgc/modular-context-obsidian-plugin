/** R3 C1 (S7, kontrakt R3 §6.1): panel TO REVIEW pluginu — agent NIE wraca do TO REVIEW po turze krótszej
 *  niż próg (60 s, ten sam co D6 i alarm), np. po /effort. Krótka tura → `dismissed` (powód zachowany), długa →
 *  `to-review`, wyjście procesu po krótkiej → `to-review`, `waiting` bez zmian; próg czytany przy każdym przejściu. */
import test from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { AgentTracker, EXT_IDLE_MIN_AGE_MS, EXT_WAITING_MIN_AGE_MS, MIN_DWELL_MS, type TrackableSession } from "@mc/shared";

function session(id: number, lines: string[] = []): TrackableSession & { process: EventEmitter & { stdout: EventEmitter } } {
  const proc = Object.assign(new EventEmitter(), { stdout: new EventEmitter() });
  return {
    id, name: `s${id}`, _lastStdoutAt: 0, claudeSessionId: null, process: proc,
    terminal: { buffer: { active: { length: lines.length, getLine: (i: number) => ({ translateToString: () => lines[i] ?? "" }) } } },
  };
}
/** Udaje, że tura zaczęła się `ms` temu (zegar trackera to Date.now). */
function age(tr: AgentTracker, id: number, ms: number) {
  const t = tr.getTracked(id)!;
  t.workingSince = Date.now() - ms;
  t.stateChangedAt = Date.now() - Math.max(ms, MIN_DWELL_MS + 1);
  t.lastActivityAt = Date.now() - Math.max(ms, 10_000);
}

test("S7: krótka tura (hook/rejestr idle) → dismissed z powodem; długa → to-review; domyślny próg 60 s", () => {
  const tr = new AgentTracker(() => undefined);
  const a = session(1), b = session(2);
  tr.track(a, "x");
  tr.track(b, "x");
  age(tr, 1, 4_000);
  age(tr, 2, 61_000);
  tr.applyExternalStatus(a, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  tr.applyExternalStatus(b, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  assert.deepEqual([tr.getStatus(1), tr.getTracked(1)!.reason], ["dismissed", "cli-idle"]);
  assert.deepEqual([tr.getStatus(2), tr.getTracked(2)!.reason], ["to-review", "cli-idle"]);
  assert.deepEqual(tr.getToReview().map((t) => t.sessionId), [2], "w TO REVIEW tylko długa tura");
});

test("S7: wyjście procesu po krótkiej turze → to-review; waiting bez zmian (także idle z waiting → to-review)", () => {
  const tr = new AgentTracker(() => undefined);
  const a = session(1), b = session(2);
  tr.track(a, "x");
  age(tr, 1, 3_000);
  a.process.emit("exit");
  assert.deepEqual([tr.getStatus(1), tr.getTracked(1)!.reason], ["to-review", "process-exit"]);
  tr.track(b, "x");
  age(tr, 2, 2_000);
  tr.applyExternalStatus(b, "waiting", EXT_WAITING_MIN_AGE_MS, "hook");
  assert.equal(tr.getStatus(2), "waiting", "pytanie po krótkiej pracy nadal czeka");
  tr.applyExternalStatus(b, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  assert.equal(tr.getStatus(2), "to-review", "waiting → idle jak dotąd");
});

test("S7: ścieżka bufora (✻ Done) i ożywienie: nowa tura liczy się od ożywienia; próg z opcji czytany przy każdym przejściu (0 = wyłączone)", () => {
  let min = 60_000;
  const tr = new AgentTracker(() => undefined, { minTurnMs: () => min });
  const s = session(1, ["✻ Cooked for 3s"]);
  tr.track(s, "x");
  age(tr, 1, 6_000);
  tr.pollWithSessions([s]);
  assert.deepEqual([tr.getStatus(1), tr.getTracked(1)!.reason], ["dismissed", "claude-done"]);
  // Rejestr: znów pracuje (ożywienie z dismissed) — początek tury = teraz.
  tr.applyExternalStatus(s, "busy", 0, "hook");
  assert.equal(tr.getStatus(1), "working");
  assert.ok(Date.now() - tr.getTracked(1)!.workingSince! < 1_000);
  min = 0;
  tr.applyExternalStatus(s, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  assert.equal(tr.getStatus(1), "to-review", "próg 0 = reguła wyłączona");
  // Nieznany początek tury (wpis sprzed S7) → jak dotąd.
  min = 60_000;
  tr.applyExternalStatus(s, "busy", 0, "hook");
  delete tr.getTracked(1)!.workingSince;
  tr.applyExternalStatus(s, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  assert.equal(tr.getStatus(1), "to-review");
});

test("S7: pierwsze zobaczenie sesji, która już pracuje (rejestr busy, auto-detekcja) = początek tury nieznany → to-review jak dotąd", () => {
  const tr = new AgentTracker(() => undefined);
  // Rejestr: sesja pracuje, tracker jej nie znał (np. przeładowanie pluginu w trakcie długiej tury).
  const a = session(1);
  tr.applyExternalStatus(a, "busy", 0, "hook");
  assert.equal(tr.getStatus(1), "working");
  assert.equal(tr.getTracked(1)!.workingSince, undefined, "nieznany początek tury");
  const t = tr.getTracked(1)!;
  t.stateChangedAt = Date.now() - (MIN_DWELL_MS + 1);
  tr.applyExternalStatus(a, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
  assert.equal(tr.getStatus(1), "to-review", "koniec przed upływem 60 s nie daje dismissed");
  // Auto-detekcja z bufora (TUI Claude'a + świeże wyjście).
  const b = Object.assign(session(2, ["╭─ Claude Code", "✻ Thinking… (esc to interrupt)"]), { _lastStdoutAt: Date.now() });
  tr.pollWithSessions([b]);
  const tb = tr.getTracked(2);
  if (tb) assert.equal(tb.workingSince, undefined, "auto-detekcja: nieznany początek tury");
  // Następna tura po ożywieniu ma już znany początek.
  tr.applyExternalStatus(a, "busy", 0, "hook");
  assert.ok(typeof tr.getTracked(1)!.workingSince === "number");
});
