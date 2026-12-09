/** WP-FOLLOW-CUSTOMIZE C-1: jeden zbiór „śledzonych” — magazyn i limit 5 żywych, migracja §2.4 z każdego starego klucza
 *  osobno i razem (także `p:` rozwiązane i nierozwiązane), grupy nieobecne 24 h, widok `follow`, dzwonek dla agenta, taba
 *  i projektu, aliasy `/api/pin`, `/api/focus-mode`, `/api/watch` dające ten sam stan co `/api/follow`, widoki zgodności
 *  wstecz (`mine.pins`, `focusMode`, `watched`), reguła 8 sprzątania i guard 403 agenta. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  activeFollow, FollowError, FollowStore, followView, followedViaOf, FOLLOW_GROUP_GONE_MS, FOLLOW_MAX, FOLLOW_STORE_MAX,
  migrateFollow, parseFollowKey, parseFollowTarget, sanitizeFollow,
} from "./follow";
import type { DockTab } from "./dock-tabs";
import type { DockAgent, DockGroup } from "./dock-server";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { NOW, r3Rig, rowId, SID, TAB_A, TAB_B, wfRun } from "../testing/r3-c1-rig";
import { projectsStub } from "../testing/projects-stub";
import { SettingsReadOnlyError } from "../settings-store";

const S = (n: number) => `dddddddd-1111-4222-8333-${String(n).padStart(12, "0")}`;
const tab = (id: string, name = id, state: DockTab["state"] = "idle"): DockTab => ({ id, name, order: 0, state, open: 1 });
function row(id: string, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: S(Number(id.replace(/\D/g, "").slice(-3))), name: id, glyphSvg: "", group, kind: "interactive",
    detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"),
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
    lastActive: NOW - 1_000, ...over } as DockAgent;
}
const keys = (s: FollowStore) => s.entries().map((e) => e.key);

// ── Czyste funkcje ──────────────────────────────────────────────────────────────────────────────

test("parseFollowKey / parseFollowTarget: agent, tab (z sufiksem widoku), projekt; reszta i Other nie do śledzenia; śmieci = null", () => {
  assert.deepEqual(parseFollowKey(`agent:${S(1)}`), { kind: "agent", sid: S(1) });
  assert.deepEqual(parseFollowKey("tab:main@1"), { kind: "tab", tabId: "main@1" });
  assert.deepEqual(parseFollowKey("proj:g_9e8d7c6b"), { kind: "proj", projectId: "g_9e8d7c6b" });
  for (const bad of ["proj:other", "rest", "tab:x", "agent:", "p:0:1", 7, null]) assert.equal(parseFollowKey(bad), null, String(bad));
  assert.deepEqual(parseFollowTarget("p:0:1"), { kind: "row", rowId: "p:0:1" });
  assert.deepEqual(parseFollowTarget(`c:${S(1)}`), { kind: "row", rowId: `c:${S(1)}` });
  assert.deepEqual(parseFollowTarget("rest"), { kind: "not-followable" });
  assert.deepEqual(parseFollowTarget("proj:other"), { kind: "not-followable" });
  assert.equal(parseFollowTarget("tab:zły"), null);
});

test("sanitizeFollow: brak/zły kształt = null (migracja); powtórki → świeższy; ≤ 64 najświeższe w kolejności at", () => {
  assert.equal(sanitizeFollow(undefined), null);
  assert.equal(sanitizeFollow([]), null);
  assert.equal(sanitizeFollow({ v: 1 }), null);
  assert.deepEqual(sanitizeFollow({ v: 1, items: [] }), []);
  assert.deepEqual(sanitizeFollow({ v: 1, items: [{ key: "tab:main", at: 5 }, { key: "tab:main", at: 9 }, { key: "x" }, null, { key: `agent:${S(1)}` }] }),
    [{ key: `agent:${S(1)}`, at: 0 }, { key: "tab:main", at: 9 }]);
  const many = Array.from({ length: 70 }, (_, i) => ({ key: `agent:${S(i + 1)}`, at: i }));
  const out = sanitizeFollow({ v: 1, items: many })!;
  assert.equal(out.length, FOLLOW_STORE_MAX);
  assert.equal(out[0].at, 70 - FOLLOW_STORE_MAX);
});

test("migrateFollow §2.4: każdy stary klucz osobno i razem; pinezka LUB dzwonek → agent; skupienie → tab; Watch c: → agent (at = migracja), p: → kolejka", () => {
  const pins = { [S(1)]: { pinned: true, bell: false, at: 10 }, [S(2)]: { pinned: false, bell: true, at: 20 }, [S(3)]: { pinned: false, bell: false, at: 30 } };
  const a = migrateFollow({ dockPins: pins }, 1_000);
  assert.deepEqual(a.entries, [{ key: `agent:${S(1)}`, at: 10 }, { key: `agent:${S(2)}`, at: 20 }]);
  assert.deepEqual(a.counts, { pins: 2, tabs: 0, watched: 0, pending: 0 });
  const b = migrateFollow({ dockFocusMode: [{ tabId: "main", at: 5 }, { tabId: "t_aaaaaaa1", at: 6 }] }, 1_000);
  assert.deepEqual(b.entries, [{ key: "tab:main", at: 5 }, { key: "tab:t_aaaaaaa1", at: 6 }]);
  const c = migrateFollow({ dockWatched: [`c:${S(4)}`, "p:0:7", "zły"] }, 1_000);
  assert.deepEqual(c.entries, [{ key: `agent:${S(4)}`, at: 1_000 }]);
  assert.deepEqual(c.pendingRows, [{ rowId: "p:0:7", at: 1_000 }]);
  // Razem: powtórka (pinezka i Watch tej samej sesji) zostaje raz, ze starszym `at`.
  const all = migrateFollow({ dockPins: pins, dockFocusMode: [{ tabId: "main", at: 5 }], dockWatched: [`c:${S(1)}`, "p:0:7"] }, 1_000);
  assert.deepEqual(all.entries.map((e) => [e.key, e.at]), [["tab:main", 5], [`agent:${S(1)}`, 10], [`agent:${S(2)}`, 20]]);
  assert.deepEqual(all.counts, { pins: 2, tabs: 1, watched: 1, pending: 1 });
  assert.deepEqual(migrateFollow({}, 1).entries, []);
});

test("FollowStore: limit 5 żywych (martwe wpisy nie liczą się), szósta → 409 limit bez zmian; ponowne włączenie zostawia at; off idempotentne", () => {
  const s = new FollowStore();
  const live = new Set([S(1), S(2), S(3), S(4), S(5), S(6)]);
  const isLive = (sid: string) => live.has(sid);
  // Dwa martwe wpisy (zamknięte sesje) — pamięć, nie zajmują limitu.
  s.add(`agent:${S(90)}`, 1);
  s.add(`agent:${S(91)}`, 2);
  for (let n = 1; n <= 4; n++) assert.deepEqual(s.set(`agent:${S(n)}`, true, 10 + n, isLive), { changed: true });
  assert.deepEqual(s.set("tab:main", true, 20, isLive), { changed: true }, "grupa liczy się do limitu");
  assert.throws(() => s.set(`agent:${S(6)}`, true, 30, isLive), (e: unknown) => e instanceof FollowError && e.status === 409 && e.code === "limit");
  assert.equal(s.has(`agent:${S(6)}`), false);
  assert.deepEqual(s.set(`agent:${S(1)}`, true, 40, isLive), { changed: false });
  assert.equal(s.entries().find((e) => e.key === `agent:${S(1)}`)!.at, 11);
  assert.deepEqual(s.set(`agent:${S(77)}`, false, 50, isLive), { changed: false });
  // Sesja 4 zamknięta: jej wpis zostaje pamięcią, a miejsce się zwalnia.
  live.delete(S(4));
  assert.deepEqual(s.set(`agent:${S(6)}`, true, 60, isLive), { changed: true });
  assert.ok(s.has(`agent:${S(4)}`));
  assert.deepEqual(activeFollow(s.entries(), isLive).map((e) => e.key), [`agent:${S(1)}`, `agent:${S(2)}`, `agent:${S(3)}`, "tab:main", `agent:${S(6)}`]);
  // Wznowiona sesja 4: 6 żywych po `at` → widoczne 5 najstarszych, reszta czeka.
  live.add(S(4));
  assert.equal(activeFollow(s.entries(), isLive).length, FOLLOW_MAX);
  assert.ok(!activeFollow(s.entries(), isLive).some((e) => e.key === `agent:${S(6)}`));
  assert.equal(s.clear(), 8);
  assert.deepEqual(s.toData(), { v: 1, items: [] });
  assert.throws(() => s.set("x", true, 1, isLive), (e: unknown) => e instanceof FollowError && e.status === 400);
});

test("FollowStore: przepełnienie magazynu wyrzuca najpierw najstarsze martwe wpisy agentów", () => {
  const s = new FollowStore();
  s.add("tab:main", 0);
  for (let n = 1; n < FOLLOW_STORE_MAX; n++) s.add(`agent:${S(n)}`, n);
  assert.equal(s.size, FOLLOW_STORE_MAX);
  s.set(`agent:${S(500)}`, true, 1_000, (sid) => sid === S(500));
  assert.equal(s.size, FOLLOW_STORE_MAX);
  assert.ok(s.has("tab:main"), "grupa zostaje");
  assert.ok(!s.has(`agent:${S(1)}`), "najstarszy martwy agent wypada");
});

test("FollowStore.reconcile: sufiks `@widok` przepisany przy jednoznacznej bazie; tab nieobecny > 24 h przy hoście z tabami wypada, bez hosta nic; projekt tak samo", () => {
  const s = new FollowStore();
  s.add("tab:t_aaaaaaa1", 1);
  s.add("tab:main", 2);
  s.add("proj:p_1a2b3c4d", 3);
  s.add(`agent:${S(1)}`, 4);
  const r1 = s.reconcile([tab("t_aaaaaaa1@0"), tab("main@0"), tab("main@1")], new Set(["p_1a2b3c4d"]), 100);
  assert.equal(r1.changed, true);
  assert.deepEqual(keys(s), ["tab:t_aaaaaaa1@0", "tab:main", "proj:p_1a2b3c4d", `agent:${S(1)}`], "niejednoznaczna baza main zostaje");
  assert.deepEqual(s.reconcile(null, null, 100 + 2 * FOLLOW_GROUP_GONE_MS), { changed: false, dropped: [] }, "bez danych nic nie znika");
  const tabs = [tab("t_aaaaaaa1@0"), tab("main@1"), tab("main@2")];
  assert.equal(s.reconcile(tabs, new Set(), 200).changed, false);
  assert.equal(s.reconcile(tabs, new Set(), 100 + FOLLOW_GROUP_GONE_MS).changed, false, "dokładnie 24 h — jeszcze zostaje (tab)");
  const r2 = s.reconcile(tabs, new Set(), 201 + FOLLOW_GROUP_GONE_MS);
  assert.deepEqual(r2.dropped.map((e) => e.key), ["tab:main", "proj:p_1a2b3c4d"]);
  assert.deepEqual(keys(s), ["tab:t_aaaaaaa1@0", `agent:${S(1)}`], "agent nie podlega regule 24 h");
  // Powrót przed upływem doby zeruje zegar.
  s.add("proj:g_9e8d7c6b", 5);
  s.reconcile(tabs, new Set(), 1_000);
  s.reconcile(tabs, new Set(["g_9e8d7c6b"]), 2_000);
  assert.equal(s.reconcile(tabs, new Set(), 2_001 + FOLLOW_GROUP_GONE_MS - 1).dropped.length, 0);
});

test("followView: agent z workflowem (fazy 2/4) i z listą zadań (3/5, tylko w pracy); tab ze stanem taba; projekt z członków mine; nieobecny tab przygaszony", () => {
  const rows = [
    row("p:0:1", "working", { tabId: "t_aaaaaaa1", workflows: [wfRun("wf_cd34ef56")] }),
    row("p:0:2", "needs", { tabId: "t_aaaaaaa1", ageMs: 60_000, project: { id: "p_1a2b3c4d", label: "repo" } }),
    row("c:003", "working", { tasks: { done: 3, total: 5, current: "x" }, project: { id: "p_1a2b3c4d", label: "repo" } }),
    row("c:004", "idle", { tasks: { done: 2, total: 4, current: "" } }),
  ];
  const active = [
    { key: `agent:${rows[0].sessionId}`, at: 1 }, { key: "tab:t_aaaaaaa1", at: 2 }, { key: "proj:p_1a2b3c4d", at: 3 },
    { key: `agent:${rows[2].sessionId}`, at: 4 }, { key: "tab:t_aaaaaaa9", at: 5 },
  ];
  const v = followView(active, { rows, tabs: [tab("t_aaaaaaa1", "Backlog", "needs")], members: rows.map((a) => a.id),
    projects: new Map([["p_1a2b3c4d", "repo"]]), now: NOW });
  assert.equal(v.max, FOLLOW_MAX);
  assert.deepEqual(v.items[0], { key: active[0].key, kind: "agent", id: "p:0:1", name: "p:0:1", at: 1, present: true, state: "working",
    urgentId: "p:0:1", agents: ["p:0:1"], progress: { kind: "workflow", id: "wf_cd34ef56", label: "2/4", fraction: 0.455 } });
  assert.deepEqual(v.items[1], { key: "tab:t_aaaaaaa1", kind: "group", id: "tab:t_aaaaaaa1", name: "Backlog", at: 2, present: true, state: "needs",
    urgentId: "p:0:2", agents: ["p:0:2", "p:0:1"], progress: { kind: "workflow", id: "wf_cd34ef56", label: "2/4", fraction: 0.455 } });
  assert.deepEqual([v.items[2].name, v.items[2].state, v.items[2].agents, v.items[2].urgentId, v.items[2].present],
    ["repo", "needs", ["p:0:2", "c:003"], "p:0:2", true]);
  assert.deepEqual(v.items[3].progress, { kind: "tasks", label: "3/5", fraction: 0.6 });
  assert.deepEqual(v.items[4], { key: "tab:t_aaaaaaa9", kind: "group", id: "tab:t_aaaaaaa9", name: "", at: 5, present: false, state: "idle",
    urgentId: null, agents: [], progress: null });
  // Agent bez żywego wiersza (zamknięty) nie trafia do widoku; bezczynny z listą zadań — sama kropka.
  const v2 = followView([{ key: `agent:${rows[3].sessionId}`, at: 1 }, { key: `agent:${S(999)}`, at: 2 }],
    { rows, tabs: null, members: [], projects: null, now: NOW });
  assert.deepEqual(v2.items.map((x) => [x.id, x.progress]), [["c:004", null]]);
});

test("followedViaOf: pierwsza po at śledzona grupa wiersza (tab albo projekt); brak = null", () => {
  const r = row("p:0:1", "idle", { tabId: "t_aaaaaaa1", project: { id: "p_1a2b3c4d", label: "repo" } });
  assert.equal(followedViaOf(r, [{ key: "proj:p_1a2b3c4d", at: 1 }, { key: "tab:t_aaaaaaa1", at: 2 }]), "proj:p_1a2b3c4d");
  assert.equal(followedViaOf(r, [{ key: "tab:t_aaaaaaa1", at: 1 }]), "tab:t_aaaaaaa1");
  assert.equal(followedViaOf(r, [{ key: "tab:main", at: 1 }]), null);
});

// ── DockCore ────────────────────────────────────────────────────────────────────────────────────

test("DockCore migracja §2.4: dockPins + dockFocusMode + dockWatched (c:, p: rozwiązane i nierozwiązane) → dockFollow; stare klucze nietknięte; log klas bez id", async (t) => {
  const old = {
    dockPins: { [SID(1)]: { pinned: true, bell: false, at: 100 }, [SID(9)]: { pinned: false, bell: true, at: 50 } },
    dockFocusMode: [{ tabId: TAB_B.id, at: 200 }],
    dockWatched: [`c:${SID(2)}`, rowId(3), "p:7:77"],
  };
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }], { stored: { ...old } });
  r.rows();
  const items = (r.stored.dockFollow as { v: number; items: { key: string; at: number }[] });
  assert.equal(items.v, 1);
  assert.deepEqual(items.items.map((e) => e.key), [`agent:${SID(9)}`, `agent:${SID(1)}`, `tab:${TAB_B.id}`, `agent:${SID(2)}`, `agent:${SID(3)}`]);
  for (const k of Object.keys(old)) assert.deepEqual(r.stored[k], (old as Record<string, unknown>)[k], `${k} nietknięte`);
  const mig = r.logs.find(([e]) => e === "follow.migrate")![1]!;
  assert.deepEqual(mig, { pins: 2, tabs: 1, watched: 1, pending: 2, entries: 4 });
  assert.deepEqual(r.logs.find(([e]) => e === "follow.migrate.drop")![1], { n: 1 }, "p:7:77 nie istnieje w pierwszej pełnej migawce");
  assert.ok(!JSON.stringify(r.logs.filter(([e]) => e.startsWith("follow."))).includes(SID(1).slice(0, 8)), "bez id w dzienniku");
  // Żywe pozycje: zamknięta sesja 9 to pamięć (bez limitu); tarcza modułu = śledzeni agenci.
  assert.deepEqual(r.core.focusState().watched, [rowId(1), rowId(2), rowId(3)]);
  // Drugi start na zapisanym dockFollow: bez ponownej migracji.
  r.core.stop();
  const again = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }], { stored: { ...r.stored } });
  again.rows();
  assert.equal(again.logs.filter(([e]) => e === "follow.migrate").length, 0);
  assert.deepEqual(again.core.mineView(again.rows()).followed?.length, 3);
});

test("DockCore dzwonek z jednego źródła: agent wprost, wiersz śledzonego taba i śledzonego projektu przerywają; reszta (także z workflowem) nie", async (t) => {
  const proj = { id: "p_1a2b3c4d", label: "repo" };
  const r = await r3Rig(t, [{ n: 1 }, { n: 2, tab: TAB_A }, { n: 3 }, { n: 4 }],
    { projects: projectsStub({ [SID(3)]: proj, [SID(4)]: null }) });
  r.rows();
  await r.core.setFollow(rowId(1), true);
  await r.core.setFollow(`tab:${TAB_A.id}`, true);
  await r.core.setFollow(`proj:${proj.id}`, true);
  for (const n of [1, 2, 3, 4]) r.work(n, NOW + 1_000);
  r.runs(4, [wfRun("wf_ab12cd34")]);
  r.rows();
  for (const n of [1, 2, 3, 4]) r.finish(n, NOW + 90_000);
  // Workflow sesji 4 skończony tuż przed końcem tury (dawniej przerywał sam, §9 P1 → B: już nie).
  r.runs(4, [wfRun("wf_ab12cd34", { state: "done", updatedAt: NOW + 89_000, endedAt: NOW + 89_000, done: 11 })]);
  r.rows();
  const alarms = r.core.focusState().alarms.filter((a) => !a.quiet).map((a) => a.id).sort();
  assert.deepEqual(alarms, [rowId(1), rowId(2), rowId(3)].sort());
  const mine = r.core.mineView(r.rows());
  assert.deepEqual(mine.followed, [rowId(1)]);
  assert.deepEqual(new Set(mine.autoBell), new Set([rowId(2), rowId(3)]));
  assert.deepEqual(mine.pins, { [rowId(1)]: { pinned: true, bell: true } });
});

test("DockCore aliasy: /api/pin, /api/focus-mode i /api/watch dają ten sam stan co /api/follow; stary kształt mine.pins, focusMode, watched; reguła 8 tylko dla śledzonych wprost", async (t) => {
  const run = async (via: "follow" | "alias") => {
    // kropki z tabów (jawny wybór zapisany; domyślnie są agenci, a Auto z kartami wtyczki daje karty)
    const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }], { stored: { dockDotsSource: "obsidian-tabs" } });
    r.rows();
    if (via === "follow") {
      await r.core.setFollow(rowId(1), true);
      await r.core.setFollow(`tab:${TAB_B.id}`, true);
      await r.core.setFollow(rowId(2), true);
      await r.core.setFollow(rowId(2), false);
    } else {
      await r.core.setPin(rowId(1), { pinned: true, bell: false });
      await r.core.setFocusMode(TAB_B.id, true);
      await r.core.watchAgent(rowId(2), true);
      await r.core.setPin(rowId(2), { bell: false });
    }
    return r;
  };
  const a = await run("follow"), b = await run("alias");
  assert.deepEqual(a.stored.dockFollow, b.stored.dockFollow);
  for (const r of [a, b]) {
    const rows = r.rows();
    const tabs = r.core.tabList(rows)!;
    const withTab = rows.map((x) => ({ ...x, tabId: tabs.rowTab.get(x.id) })) as DockAgent[];
    const mine = r.core.mineView(withTab);
    assert.deepEqual([mine.pinned, mine.followed, mine.pins, mine.autoBell], [[rowId(1)], [rowId(1)], { [rowId(1)]: { pinned: true, bell: true } }, [rowId(3)]]);
    assert.deepEqual(r.core.focusModeView(withTab, tabs.tabs).tabs.map((x) => x.tabId), [TAB_B.id]);
    assert.deepEqual(r.core.focusState().watched, [rowId(1)]);
    const f = r.core.followFields(withTab, tabs.tabs, mine);
    assert.deepEqual(f.follow.items.map((x) => x.key), [`agent:${SID(1)}`, `tab:${TAB_B.id}`]);
    const fl = [...f.rows].map(([id, v]) => [id, { ...(v.followed ? { followed: v.followed } : {}), ...(v.followedVia ? { followedVia: v.followedVia } : {}) }])
      .filter(([, v]) => Object.keys(v as object).length);
    assert.deepEqual(fl, [[rowId(1), { followed: true }], [rowId(3), { followedVia: `tab:${TAB_B.id}` }]]);
    assert.deepEqual([...f.rows].map(([id, v]) => [id, v.groupId]).sort(), [[rowId(1), `tab:${TAB_A.id}`], [rowId(2), `tab:${TAB_A.id}`], [rowId(3), `tab:${TAB_B.id}`]]);
    // Reguła 8: śledzonego wprost nic nie sprząta; śledzony przez grupę podlega zwykłym regułom.
    await assert.rejects(r.core.dismissAgent(rowId(1)), (e: unknown) => (e as { code?: string }).code === "pinned");
    assert.equal((await r.core.dismissAgent(rowId(3))).id, rowId(3));
  }
});

test("HTTP /api/follow: 400 bad id/bad on, 404 unknown, 409 not-followable/no-session/limit, 200 z żywymi pozycjami; /api/follow/clear; guard 403 dla agenta; GET niesie follow i flagi wierszy", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }, { n: 4 }, { n: 5 }, { n: 6 }]);
  r.rows();
  const server = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const agentSrv = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("agent") });
  t.after(() => agentSrv.close());
  const post = async (port: number, path: string, body: unknown) => {
    const res = await fetch(`http://127.0.0.1:${port}${path}`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as any };
  };
  const p = server.port;
  assert.deepEqual(await post(p, "/api/follow", { id: "zły", on: true }), { status: 400, body: { ok: false, error: "bad id" } });
  assert.deepEqual(await post(p, "/api/follow", { id: rowId(1), on: "tak" }), { status: 400, body: { ok: false, error: "bad on" } });
  assert.deepEqual(await post(p, "/api/follow", { id: "p:9:99", on: true }), { status: 404, body: { ok: false, error: "unknown" } });
  assert.deepEqual(await post(p, "/api/follow", { id: "tab:t_zzzzzzz9", on: true }), { status: 404, body: { ok: false, error: "unknown" } });
  assert.deepEqual(await post(p, "/api/follow", { id: "proj:p_0c0d0e0f", on: true }), { status: 404, body: { ok: false, error: "unknown" } });
  assert.deepEqual(await post(p, "/api/follow", { id: "rest", on: true }), { status: 409, body: { ok: false, error: "not-followable" } });
  assert.deepEqual(await post(p, "/api/follow", { id: "proj:other", on: true }), { status: 409, body: { ok: false, error: "not-followable" } });
  assert.equal((await post(agentSrv.port, "/api/follow", { id: rowId(1), on: true })).status, 403, "agent nie śledzi za właściciela");
  assert.equal((await post(agentSrv.port, "/api/follow/clear", {})).status, 403);
  r.setNow(NOW + 1);
  const ok = await post(p, "/api/follow", { id: rowId(1), on: true });
  assert.deepEqual(ok, { status: 200, body: { ok: true, key: `agent:${SID(1)}`, on: true, items: [{ key: `agent:${SID(1)}`, at: NOW + 1 }] } });
  for (const [i, id] of [`tab:${TAB_B.id}`, rowId(4), rowId(5), rowId(6)].entries()) {
    r.setNow(NOW + 2 + i);
    assert.equal((await post(p, "/api/follow", { id, on: true })).status, 200, id);
  }
  assert.deepEqual(await post(p, "/api/follow", { id: rowId(2), on: true }), { status: 409, body: { ok: false, error: "limit" } });
  assert.deepEqual(await post(p, "/api/follow", { id: rowId(2), on: false }), { status: 200,
    body: { ok: true, key: `agent:${SID(2)}`, on: false, items: (r.stored.dockFollow as { items: unknown[] }).items } }, "off nieśledzonego = 200 bez zmian");
  const g = await (await fetch(`http://127.0.0.1:${p}/api/agents?monitor=1`)).json() as any;
  assert.deepEqual(g.follow.items.map((x: any) => x.key), [`agent:${SID(1)}`, `tab:${TAB_B.id}`, `agent:${SID(4)}`, `agent:${SID(5)}`, `agent:${SID(6)}`]);
  assert.equal(g.follow.max, 5);
  assert.equal(g.agents.find((a: any) => a.id === rowId(1)).followed, true);
  assert.equal(g.agents.find((a: any) => a.id === rowId(3)).followedVia, `tab:${TAB_B.id}`);
  assert.equal(g.agents.find((a: any) => a.id === rowId(2)).followed, undefined);
  assert.deepEqual(g.mine.followed.length, 4);
  assert.deepEqual(g.watched.length, 4);
  const caps = await (await fetch(`http://127.0.0.1:${p}/api/capabilities`)).json() as any;
  assert.deepEqual(caps.widget.follow, { v: 1, max: 5 });
  assert.deepEqual(await post(p, "/api/follow/clear", {}), { status: 200, body: { ok: true, cleared: 5 } });
  assert.deepEqual(r.stored.dockFollow, { v: 1, items: [] });
  assert.ok(r.logs.some(([e, f]) => e === "follow.clear" && f?.n === 5));
});

test("DockCore: follow przeżywa zmianę id wiersza (klucz = sessionId); /api/watch zwraca nowe id", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }]);
  r.rows();
  assert.deepEqual(await r.core.watchAgent(rowId(1), true), [rowId(1)]);
  // Przeładowanie wtyczki: ten sam terminal dostaje nowy numer (atrapa: przenumerowanie sesji widoku).
  const v = r.f.views![0];
  v.sessions = v.sessions.map((s) => ({ ...s, id: 9 }));
  const rows = r.rows();
  const id = rows.find((a) => a.sessionId === SID(1))!.id;
  assert.equal(id, "p:0:9");
  assert.deepEqual(r.core.focusState().watched, [id]);
  assert.deepEqual(r.core.mineView(rows).followed, [id]);
});

test("DockCore: nieudany zapis Follow jest ponawiany w tle i widoczny w storesHealth; nieudany zapis włączników cofa zmianę", async (t) => {
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false, dockAlarmSound: true };
  let fail = false;
  const persistence = {
    load: async () => ({ ...stored }),
    save: async (fields: Record<string, unknown>) => { if (fail) throw Object.assign(new Error("x"), { code: "EACCES" }); Object.assign(stored, JSON.parse(JSON.stringify(fields))); },
  };
  const r = await r3Rig(t, [{ n: 1 }], { persistence });
  r.rows();
  fail = true;
  const res = await r.core.setFollow(rowId(1), true);
  assert.equal(res.on, true, "gest działa w pamięci");
  assert.deepEqual(r.core.storesHealth().follow, { saveErrors: 1, pending: true });
  assert.ok(r.logs.some(([e]) => e === "follow.save-failed"));
  await assert.rejects(r.core.setMaster({ judge: true }));
  assert.equal(r.core.master().judge, false, "włącznik wraca do stanu z pliku");
  fail = false;
  await new Promise((res2) => setTimeout(res2, 1_300)); // pierwsze ponowienie po 1 s
  assert.equal(r.core.storesHealth().follow.pending, false);
  const saved = stored.dockFollow as { items: { key: string }[] };
  assert.deepEqual(saved.items.map((e) => e.key), [`agent:${SID(1)}`]);
});

test("DockCore: plik ustawień nowszej wersji — zapis Follow to trwała odmowa: jeden wpis w logu, bez ponowień i bez licznika", async (t) => {
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false, dockAlarmSound: true };
  let saves = 0;
  const persistence = {
    load: async () => ({ ...stored }),
    save: async () => { saves++; throw new SettingsReadOnlyError(99); },
  };
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }], { persistence });
  r.rows();
  assert.equal((await r.core.setFollow(rowId(1), true)).on, true, "gest działa w pamięci");
  await new Promise((res) => setTimeout(res, 1_300)); // dłużej niż pierwsze ponowienie
  assert.equal(saves, 1, "bez ponowień");
  assert.deepEqual(r.core.storesHealth().follow, { saveErrors: 0, pending: false });
  assert.equal((await r.core.setFollow(rowId(2), true)).on, true);
  assert.equal(r.logs.filter(([e]) => e === "follow.save-failed").length, 1, "jeden wpis w logu");
  assert.equal(r.core.storesHealth().follow.saveErrors, 0);
  assert.deepEqual(Object.keys(r.core.storesHealth()).sort(), ["follow", "sessions", "tidy", "workflowEnds"], "migawka sesji w /api/health");
});
