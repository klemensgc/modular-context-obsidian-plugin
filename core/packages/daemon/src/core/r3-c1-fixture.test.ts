/** Plik wzorcowy `fixtures/api-r3-c1.json` (kontrakt R3 §10.1, kontrakt core ↔ widget rundy 3) dla aplikacji macOS:
 *  plik jest dosłowną kopią z kontraktu (W1 trzyma tę samą kopię — porównanie bajtowe przy integracji), a test pilnuje,
 *  że te same funkcje demona co w GET /api/agents dają z zapisanych wierszy te same pola: `focusMode`
 *  (focusModeView), `workflowEnds` (WorkflowEndLedger), `mine.othersWaiting` / `mine.autoBell` (computeMine), oraz
 *  że `away`, `alarms[]` i `settings` mają kształt typów demona. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { computeMine } from "./mine";
import { FocusModeStore, focusModeView } from "./focus-mode";
import { WorkflowEndLedger } from "./workflow-ends";
import { AwayTracker, AWAY_ID_RE } from "./away";
import { DOCK_SETTINGS_DEFAULTS, type DockAgent } from "./dock-server";
import { isShortTurn } from "./attention";
import type { DockTab } from "./dock-tabs";

function load(t: { skip(m: string): void }): any | null {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) { t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)"); return null; }
  return JSON.parse(readFileSync(join(root, "src/core/fixtures/api-r3-c1.json"), "utf8"));
}

test("api-r3-c1.json: focusMode = focusModeView, workflowEnds = księga końców, othersWaiting/autoBell = computeMine z zapisanych wierszy", (t) => {
  const file = load(t);
  if (!file) return;
  const rows = file.agents as DockAgent[];
  const tabs = file.tabs as DockTab[];
  const store = new FocusModeStore();
  store.load(file.focusMode.tabs.map((x: { tabId: string; at: number }) => ({ tabId: x.tabId, at: x.at })));
  assert.deepEqual(focusModeView(rows, tabs, store, file.now), file.focusMode);
  // Księga: start przed końcem przebiegu (koniec po starcie = karta), obserwacja w chwili `now`.
  const ledger = new WorkflowEndLedger({ file: null, now: () => file.now - 3_600_000 });
  const rowTab = new Map(rows.filter((a) => a.tabId).map((a) => [a.id, a.tabId!]));
  ledger.observe(rows, file.now, file.settings.attentionMinTurnMs, rowTab);
  assert.deepEqual(ledger.view(), file.workflowEnds);
  // Dzwonek skupienia: wiersze tabów z focusMode; bez chowania (fragment nie niesie lastActive każdego wiersza).
  const focused = new Set(file.focusMode.tabs.map((x: { tabId: string }) => x.tabId));
  const mine = computeMine(rows, { now: file.now, hideAfterMs: 0,
    flags: (a) => ({ pinned: false, bell: false, ...(a.tabId && focused.has(a.tabId) ? { focusBell: true } : {}) }) });
  const { hideAfterMs: _h, ...rest } = mine;
  const { hideAfterMs: _f, ...fileRest } = file.mine;
  assert.deepEqual(rest, fileRest, "odśwież plik w kontrakcie (§10.1) i u W1, jeśli zmieniła się reguła");
});

test("api-r3-c1.json: away, alarms[], settings i wiersze S7 w kształcie typów demona", (t) => {
  const file = load(t);
  if (!file) return;
  const live = new AwayTracker({ awayAfterMs: () => file.settings.awayAfterMs }).view()!;
  assert.deepEqual(Object.keys(file.away).sort(), Object.keys(live).sort());
  assert.match(file.away.id, AWAY_ID_RE);
  assert.ok(["present", "away", "returned"].includes(file.away.state));
  for (const k of ["finished", "waiting", "failed", "workflows"]) assert.ok(Array.isArray(file.away[k]), k);
  for (const id of file.away.workflows) assert.ok(file.workflowEnds.some((e: { id: string }) => e.id === id), id);
  for (const a of file.alarms) {
    for (const k of Object.keys(a)) assert.ok(["id", "kind", "at", "turnMs", "quiet", "remark", "source", "reason"].includes(k), k);
  }
  for (const [k, v] of Object.entries(file.settings)) {
    assert.ok(k in DOCK_SETTINGS_DEFAULTS, k);
    assert.equal(typeof v, typeof (DOCK_SETTINGS_DEFAULTS as unknown as Record<string, unknown>)[k], k);
  }
  for (const a of file.agents as DockAgent[]) {
    if (a.shortTurn) assert.deepEqual([a.group, isShortTurn(a.turnMs, file.settings.attentionMinTurnMs)], ["done", true], a.id);
    if (a.group === "working") assert.equal("turnMs" in a, false, `${a.id}: na pracującym brak turnMs`);
  }
});
