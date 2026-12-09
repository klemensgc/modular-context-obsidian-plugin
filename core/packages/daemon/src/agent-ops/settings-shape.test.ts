/** Wzorzec `fixtures/api-settings.json`: odpowiedź `GET /api/settings` prawdziwego serwera tablicy, którą czyta
 *  aplikacja (`DockSettingsRead.parse` w MOCore; test `DockSettingsReadTests` czyta ten sam plik). Test pilnuje, że
 *  każde pole czytane przez aplikację stoi w odpowiedzi serwera dokładnie tam, gdzie we wzorcu. Przeniesienie pola po
 *  stronie usługi wywraca ten test, po stronie aplikacji test Swift. Nowy wzorzec: `MC_WRITE_SETTINGS_FIXTURE=1`. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DOCK_SETTINGS_DEFAULTS, startDockServer, type DockBoardSettings, type GlaukaJournalHooks } from "../core/dock-server";
import { PeerGuard } from "../core/peer-guard";

/** Ścieżki pól, które czyta aplikacja (wykonawca polecenia `modularos` i okno ustawień). */
export const APP_READS: readonly (readonly string[])[] = [
  ["settings", "terminalAppSend"],
  ["settings", "dotsSource"],
  ["settings", "attentionMinTurnMs"],
  ["settings", "notify"],
  ["settings", "awayAfterMs"],
  ["settings", "glauka"],
  ["glauka", "journal"],
];

function at(o: unknown, path: readonly string[]): unknown {
  let cur: unknown = o;
  for (const k of path) {
    if (!cur || typeof cur !== "object" || !Object.prototype.hasOwnProperty.call(cur, k)) return undefined;
    cur = (cur as Record<string, unknown>)[k];
  }
  return cur;
}

async function liveGet(): Promise<Record<string, unknown>> {
  // Wartości różne od domyślnych, żeby odczyt z niewłaściwego poziomu nie trafił przypadkiem.
  let s: DockBoardSettings = { ...DOCK_SETTINGS_DEFAULTS, terminalAppSend: true, dotsSource: "agents", attentionMinTurnMs: 45_000, notify: false, awayAfterMs: 600_000, glauka: true } as DockBoardSettings;
  let journal = false;
  const glaukaJournal: GlaukaJournalHooks = {
    onPrompt: () => {}, onRows: () => {}, onAnswer: () => {},
    settings: () => ({ journal }),
    setSettings: async (p) => { if (typeof p.journal === "boolean") journal = p.journal; return { journal }; },
  };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, glaukaJournal,
    settings: () => s, setSettings: async (patch) => { s = { ...s, ...patch } as DockBoardSettings; return s; },
  }, { peerGuard: PeerGuard.fixed("human") } as never);
  try {
    const r = await fetch(`http://127.0.0.1:${server.port}/api/settings`);
    assert.equal(r.status, 200);
    return await r.json() as Record<string, unknown>;
  } finally { server.close(); }
}

test("GET /api/settings: pola czytane przez aplikację stoją tam, gdzie we wzorcu api-settings.json", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) { t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)"); return; }
  const file = join(root, "src/agent-ops/fixtures/api-settings.json");
  const live = await liveGet();
  if (process.env.MC_WRITE_SETTINGS_FIXTURE === "1") writeFileSync(file, JSON.stringify(live, null, 2) + "\n");
  const fixture = JSON.parse(readFileSync(file, "utf8")) as Record<string, unknown>;
  for (const path of APP_READS) {
    const want = at(fixture, path);
    assert.notEqual(want, undefined, `wzorzec ma pole ${path.join(".")}`);
    assert.deepEqual(at(live, path), want, `serwer daje ${path.join(".")} tam, gdzie wzorzec`);
  }
  // Na wierzchu odpowiedzi nie ma pól tablicy (dawny błąd odczytu aplikacji).
  assert.equal(live.terminalAppSend, undefined);
  assert.equal(live.dotsSource, undefined);
  assert.equal(fixture.terminalAppSend, undefined);
});
