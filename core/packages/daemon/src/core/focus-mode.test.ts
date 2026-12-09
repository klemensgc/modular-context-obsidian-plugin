/** R3 C1 (S1): skupienie tabów — limit 3 z zastąpieniem najstarszego, trwałość (`dockFocusMode`), dopasowanie `@widok`,
 *  zdejmowanie po 24 h nieobecności, widok `focusMode` i dzwonek skupienia w regule D6 (tura ≥ 60 s przerywa, krótsza nie). */
import test from "node:test";
import assert from "node:assert/strict";
import { FocusModeError, FocusModeStore, focusModeView, sanitizeFocusMode, FOCUS_MODE_GONE_MS } from "./focus-mode";
import type { DockTab } from "./dock-tabs";
import type { DockAgent, DockGroup } from "./dock-server";
import { MAIN, NOW, r3Rig, rowId, SID, TAB_A, TAB_B, TAB_C, TAB_D, wfRun } from "../testing/r3-c1-rig";
import { FollowError } from "./follow";

const tab = (id: string, name = id, state: DockTab["state"] = "idle"): DockTab => ({ id, name, order: 0, state, open: 1 });
function row(id: string, group: DockGroup, tabId: string, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: `aaaaaaaa-1111-4222-8333-${id.replace(/\D/g, "").padStart(12, "0")}`, name: id, glyphSvg: "", group,
    kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: true,
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, tabId,
    lastActive: NOW - 1_000, ...over } as DockAgent;
}

test("FocusModeStore: 1–3 taby, czwarty zastępuje najdłużej trzymany; ponowne włączenie zostawia `at`; off idempotentne", () => {
  const s = new FocusModeStore();
  const tabs = ["t_aaaaaaa1", "t_aaaaaaa2", "t_aaaaaaa3", "t_aaaaaaa4"].map((id) => tab(id));
  assert.deepEqual(s.set("t_aaaaaaa1", true, 1, tabs), { changed: true, replaced: null });
  assert.deepEqual(s.set("t_aaaaaaa2", true, 2, tabs), { changed: true, replaced: null });
  assert.deepEqual(s.set("t_aaaaaaa1", true, 5, tabs), { changed: false, replaced: null }, "ponowne włączenie bez zmiany");
  assert.deepEqual(s.set("t_aaaaaaa3", true, 3, tabs), { changed: true, replaced: null });
  assert.deepEqual(s.set("t_aaaaaaa4", true, 4, tabs), { changed: true, replaced: "t_aaaaaaa1" }, "najstarszy at wypada");
  assert.deepEqual(s.entries(), [{ tabId: "t_aaaaaaa2", at: 2 }, { tabId: "t_aaaaaaa3", at: 3 }, { tabId: "t_aaaaaaa4", at: 4 }]);
  assert.deepEqual(s.set("t_aaaaaaa1", false, 6, tabs), { changed: false, replaced: null }, "off spoza skupienia = bez zmian");
  assert.deepEqual(s.set("t_aaaaaaa3", false, 6, tabs), { changed: true, replaced: null });
  assert.equal(s.size, 2);
  assert.throws(() => s.set("t_aaaaaaa9", true, 7, tabs), (e: unknown) => e instanceof FocusModeError && e.status === 404 && e.code === "unknown-tab");
  assert.throws(() => s.set("t_aaaaaaa1", true, 7, null), (e: unknown) => e instanceof FocusModeError && e.code === "no-tabs");
  assert.throws(() => s.set("zły", true, 7, tabs), (e: unknown) => e instanceof FocusModeError && e.status === 400);
});

test("FocusModeStore: trwałość toData → load; sanitizacja ręcznie edytowanego pliku (≤ 3 najświeższe, bez powtórek i śmieci)", () => {
  const s = new FocusModeStore();
  s.set("main", true, 10, [tab("main")]);
  s.set("t_aaaaaaa1", true, 20, [tab("main"), tab("t_aaaaaaa1")]);
  const copy = new FocusModeStore();
  copy.load(JSON.parse(JSON.stringify(s.toData())));
  assert.deepEqual(copy.entries(), s.entries());
  assert.deepEqual(sanitizeFocusMode([{ tabId: "t_aaaaaaa1", at: 5 }, { tabId: "t_aaaaaaa1", at: 9 }, { tabId: "x" }, null, "main",
    { tabId: "main@1", at: 1 }, { tabId: "t_aaaaaaa2", at: 3 }, { tabId: "t_aaaaaaa3", at: 7 }]),
  [{ tabId: "t_aaaaaaa2", at: 3 }, { tabId: "t_aaaaaaa3", at: 7 }, { tabId: "t_aaaaaaa1", at: 9 }]);
  assert.deepEqual(sanitizeFocusMode("nie lista"), []);
});

test("FocusModeStore.reconcile: inny sufiks `@widok` przy jednoznacznej bazie → przepisanie; nieobecny > 24 h przy hoście z tabami → zdjęty", () => {
  const s = new FocusModeStore();
  s.set("main", true, 1, [tab("main")]);
  s.set("t_aaaaaaa1", true, 2, [tab("main"), tab("t_aaaaaaa1")]);
  // Drugi widok: „main” ma teraz sufiks; baza jednoznaczna tylko dla t_aaaaaaa1@0.
  const r1 = s.reconcile([tab("main@0"), tab("main@1"), tab("t_aaaaaaa1@0")], 100);
  assert.equal(r1.changed, true);
  assert.deepEqual(s.entries().map((e) => e.tabId), ["main", "t_aaaaaaa1@0"], "niejednoznaczna baza main zostaje bez zmian");
  // Host bez tabów (rozłączony): nic nie znika, nawet po dobie.
  assert.deepEqual(s.reconcile(null, 100 + 2 * FOCUS_MODE_GONE_MS), { changed: false, dropped: [] });
  // Host z tabami, „main” nieobecny od pierwszego uzgodnienia (t = 100, baza niejednoznaczna); po 24 h zdjęty.
  const tabs = [tab("t_aaaaaaa1@0"), tab("main@1"), tab("main@2")];
  assert.equal(s.reconcile(tabs, 1_000).changed, false);
  assert.equal(s.reconcile(tabs, 100 + FOCUS_MODE_GONE_MS).changed, false, "dokładnie 24 h — jeszcze zostaje");
  assert.deepEqual(s.reconcile(tabs, 101 + FOCUS_MODE_GONE_MS), { changed: true, dropped: ["main"] });
  assert.deepEqual(s.entries().map((e) => e.tabId), ["t_aaaaaaa1@0"]);
});

test("focusModeView: kolejność włączenia, linia z fazą workflowu (2/4), sama kropka bez workflowu, nieobecny tab = idle bez agentów", () => {
  const s = new FocusModeStore();
  const tabs = [tab("t_aaaaaaa1", "Backlog", "working"), tab("t_aaaaaaa2", "Widget", "needs"), tab("t_aaaaaaa3", "Gone")];
  s.set("t_aaaaaaa1", true, 1, tabs);
  s.set("t_aaaaaaa2", true, 2, tabs);
  s.set("t_aaaaaaa3", true, 3, tabs);
  const rows = [
    row("p:0:3", "working", "t_aaaaaaa1", { workflows: [wfRun("wf_cd34ef56")] }),
    row("p:0:4", "idle", "t_aaaaaaa1"),
    row("p:0:5", "needs", "t_aaaaaaa2", { ageMs: 60_000 }),
    row("p:0:6", "done", "t_aaaaaaa2"),
    row("p:0:9", "terminal", "t_aaaaaaa2", { kind: "terminal", sessionId: null }),
  ];
  const v = focusModeView(rows, tabs.slice(0, 2), s, NOW);
  assert.equal(v.max, 3);
  assert.deepEqual(v.tabs.map((x) => x.tabId), ["t_aaaaaaa1", "t_aaaaaaa2", "t_aaaaaaa3"]);
  assert.deepEqual(v.tabs[0], { tabId: "t_aaaaaaa1", name: "Backlog", at: 1, present: true, state: "working", urgentId: "p:0:3",
    agents: ["p:0:3", "p:0:4"], workflow: { id: "wf_cd34ef56", name: "Wave 11", phase: 2, phases: 4, fraction: 0.455 } });
  assert.deepEqual([v.tabs[1].urgentId, v.tabs[1].agents, v.tabs[1].workflow], ["p:0:5", ["p:0:5", "p:0:6"], null], "bez workflowu: sama kropka");
  assert.deepEqual(v.tabs[2], { tabId: "t_aaaaaaa3", name: "", at: 3, present: false, state: "idle", urgentId: null, agents: [], workflow: null });
});

// ── DockCore ────────────────────────────────────────────────────────────────────────────────────

test("DockCore Follow taba (alias /api/focus-mode): wiersze śledzonego taba przerywają (autoBell, pins puste) — tura ≥ 60 s przerywa, krótsza nie; tab nieśledzony nie; follow agenta = pins", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }]);
  r.rows();
  const out = await r.core.setFocusMode(TAB_A.id, true);
  assert.deepEqual(out, { tabs: [{ tabId: TAB_A.id, at: NOW }], replaced: null });
  assert.deepEqual(r.stored.dockFollow, { v: 1, items: [{ key: `tab:${TAB_A.id}`, at: NOW }] }, "trwałe w ustawieniach demona (dockFollow)");
  assert.equal(r.stored.dockFocusMode, undefined, "dockFocusMode nie jest pisane");
  const mine = r.core.mineView(r.rows());
  assert.deepEqual(new Set(mine.autoBell), new Set([rowId(1), rowId(2)]));
  assert.deepEqual(mine.pins, {}, "śledzeni przez grupę nie są w pins");
  // Długa tura w śledzonym tabie: alarm głośny i dźwięk.
  r.work(1, NOW + 1_000);
  r.work(3, NOW + 1_000);
  r.rows();
  r.finish(1, NOW + 70_000);
  r.finish(3, NOW + 70_000);
  r.rows();
  assert.deepEqual(r.core.focusState().alarms.map((a) => [a.id, a.kind, a.quiet]), [[rowId(1), "done", false]], "tab nieśledzony nie przerywa");
  assert.equal(r.sounds, 1);
  r.core.ackAlarm(rowId(1));
  // Krótka tura w śledzonym tabie: ani wpisu, ani dźwięku (D6 + S7).
  r.work(2, NOW + 80_000);
  r.rows();
  r.finish(2, NOW + 85_000);
  r.rows();
  assert.deepEqual(r.core.focusState().alarms, []);
  assert.equal(r.sounds, 1);
  // Agent śledzony wprost: pins, nie autoBell.
  await r.core.setPin(rowId(2), { bell: true });
  const m2 = r.core.mineView(r.rows());
  assert.deepEqual([m2.autoBell, Object.keys(m2.pins), m2.followed], [[rowId(1)], [rowId(2)], [rowId(2)]]);
  // Unfollow taba: dzwonek grupy znika.
  await r.core.setFocusMode(TAB_A.id, false);
  assert.deepEqual(r.core.mineView(r.rows()).autoBell, []);
  assert.deepEqual((r.stored.dockFollow as { items: { key: string }[] }).items.map((x) => x.key), [`agent:${SID(2)}`]);
  assert.equal(r.logs.filter(([e]) => e === "follow.set").length, 3);
});

test("DockCore Follow tabów: szósta żywa pozycja → 409 limit (bez zastępowania); trwałość po restarcie (dockFollow); focusMode = pierwsze 3 śledzone taby", async (t) => {
  const sessions = [{ n: 1, tab: MAIN }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }, { n: 4, tab: TAB_C }, { n: 5, tab: TAB_D }];
  const r = await r3Rig(t, sessions);
  r.rows();
  for (const [i, id] of [MAIN.id, TAB_A.id, TAB_B.id, TAB_C.id].entries()) { r.setNow(NOW + i * 1_000); await r.core.setFocusMode(id, true); }
  r.setNow(NOW + 5_000);
  await r.core.setPin(rowId(5), { pinned: true });
  await assert.rejects(r.core.setFocusMode(TAB_D.id, true), (e: unknown) => e instanceof FollowError && e.status === 409 && e.code === "limit");
  const rows = r.rows();
  const tabs = r.core.tabList(rows)!.tabs;
  const withTab = rows.map((a) => ({ ...a, tabId: r.core.tabList(rows)!.rowTab.get(a.id) }));
  const v = r.core.focusModeView(withTab as DockAgent[], tabs);
  assert.deepEqual(v.tabs.map((x) => [x.tabId, x.name, x.present, x.agents]), [
    [MAIN.id, MAIN.name, true, [rowId(1)]], [TAB_A.id, "Backlog", true, [rowId(2)]], [TAB_B.id, "Widget", true, [rowId(3)]]]);
  // Restart demona (nowa instancja na tych samych ustawieniach).
  r.core.stop();
  const again = await r3Rig(t, sessions, { stored: { ...r.stored } });
  again.rows();
  assert.deepEqual(again.core.focusModeView([], null).tabs.map((x) => x.tabId), [MAIN.id, TAB_A.id, TAB_B.id]);
  const m = again.core.mineView(again.rows());
  assert.deepEqual(new Set(m.autoBell), new Set([rowId(1), rowId(2), rowId(3), rowId(4)]));
  assert.deepEqual(m.followed, [rowId(5)]);
});
