/** WP-GLAUKA-ROZMOWA §2, §5.7 w DockCore: prompt z hooka i koniec tury trafiają do dziennika (z commitami z atrapy
 *  gita), koniec workflowu i pytanie agenta też; tryb bypass z hooka na wierszu; flush w `shutdown()`. Bez procesów
 *  i sieci (uprząż r3-c1, katalog dziennika w katalogu tymczasowym). */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { NOW, r3Rig, SID } from "../testing/r3-c1-rig";
import { workDay } from "./journal";

test("DockCore + dziennik: prompt → tura z commitem, workflow, bypass na wierszu, zapis przy shutdown", async (t) => {
  const dir = join(mkdtempSync(join(tmpdir(), "mo-glauka-core-")), "journal");
  const gitCalls: string[][] = [];
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }], {
    journalDir: dir, journalTimeZone: "UTC",
    journalGit: async (args) => { gitCalls.push(args); return "a1b2c3d\tFix: VAT rounding\n"; },
  });
  r.setNow(NOW);
  r.rows();
  const store = r.core.sessions!;
  assert.ok(r.core.glaukaJournal, "dziennik podpięty");
  r.core.glaukaJournal!.onPrompt({ sid: SID(1), at: NOW, cwd: null, text: "Fix VAT rounding in invoice totals." });
  store.dispatch({ kind: "prompt", sid: SID(1), agent: "claude", at: NOW });
  store.dispatch({ kind: "stop", sid: SID(1), agent: "claude", at: NOW + 60_000, messageHead: "VAT rounding fixed, tests green." });
  // Tryb bypass sesji 2 z hooka.
  store.dispatch({ kind: "prompt", sid: SID(2), agent: "claude", at: NOW + 1_000, permissionMode: "bypassPermissions" });
  r.setNow(NOW + 61_000);
  assert.equal(r.rows().find((a) => a.sessionId === SID(2))?.bypass, true);
  assert.equal(r.rows().find((a) => a.sessionId === SID(1))?.bypass, undefined);
  r.core.r3.emitWorkflowEnd({ id: "wf_demo0001", rowId: "p:0:1", sessionId: SID(1), name: "Wave 12 checks", outcome: "completed",
    startedAt: NOW, endedAt: NOW + 30_000, phases: { done: 4, total: 4 }, agents: { done: 6, total: 6 } });
  await new Promise((res) => setTimeout(res, 20));
  await r.core.shutdown();
  const lines = readFileSync(join(dir, `${workDay(NOW, "UTC")}.jsonl`), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  const brief = lines.map((e) => [e.kind, e.text]);
  assert.deepEqual(brief, [
    ["prompt", "Fix VAT rounding in invoice totals."],
    ["workflow", "\"Wave 12 checks\" completed, phases 4/4, agents 6/6"],
    ["turn", "VAT rounding fixed, tests green."],
  ]);
  const turn = lines.find((e) => e.kind === "turn");
  assert.deepEqual(turn.commits, [{ hash: "a1b2c3d", subject: "Fix: VAT rounding" }]);
  assert.equal(turn.durMs, 60_000);
  assert.equal(turn.by, undefined);
  assert.equal(lines[0].by, "owner");
  assert.ok(gitCalls[0].includes("log"));
  assert.ok(readFileSync(join(dir, `${workDay(NOW, "UTC")}.md`), "utf8").includes("· prompt · by owner"));
});
