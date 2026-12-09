/** WP-FOLLOW-CUSTOMIZE C-2: kropki ze stacku — trzy źródła, Auto z histerezą 60 s (atrapa zegara), limit 6 i „reszta”
 *  w trzech przyczynach, lista główna wg źródła (§3.5), klient sesji, `groupId`, `dotsSource` w ustawieniach i
 *  `POST /api/focus-group`. */
import test from "node:test";
import assert from "node:assert/strict";
import { buildGroups, DOTS_DOWN_MS, DotsSourcePicker, fitGroups, GROUPS_MAX, mainEligibleFor, memberProjectCount, sanitizeDotsSetting, type GroupsInput } from "./groups";
import { computeMine, type MineView } from "./mine";
import { hostClient } from "./host-app";
import { startDockServer, type DockAgent, type DockGroup } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import type { DockTabState } from "./dock-tabs";
import { NOW, r3Rig, rowId, SID, TAB_A, TAB_B } from "../testing/r3-c1-rig";
import { projectsStub } from "../testing/projects-stub";

const S = (n: number) => `eeeeeeee-1111-4222-8333-${String(n).padStart(12, "0")}`;
function row(n: number, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id: `c:${S(n)}`, sessionId: S(n), name: `a${n}`, glyphSvg: "", group, kind: "interactive", detail: { kind: "doing", text: "" },
    meta: "", certainty: null, ageMs: 1_000 * n, elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys001",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, lastActive: NOW - 1_000 * n, ...over } as DockAgent;
}
const mineOf = (visible: string[], others: string[] = [], over: Partial<MineView> = {}): MineView =>
  ({ visible, others, pinned: [], pins: {}, hideAfterMs: 0, othersWaiting: [], autoBell: [], unseen: [], stale: [], ...over });
function input(rows: DockAgent[], over: Partial<GroupsInput> = {}): GroupsInput {
  return { source: "agents", setting: "agents", fallback: false, rows, tabs: null, tabsPresent: false, mine: mineOf(rows.map((a) => a.id)),
    followKeys: new Set(), followedRows: new Set(), firstSeen: (sid) => Number(sid.slice(-3)), filter: null, now: NOW, ...over };
}

test("DotsSourcePicker Auto: taby od razu; po zniknięciu hosta 60 s na tabach, potem projekty (≥ 2) albo agenci; w górę od razu", () => {
  const p = new DotsSourcePicker();
  assert.deepEqual(p.pick("auto", true, 0, 0), { source: "obsidian-tabs", fallback: false });
  assert.deepEqual(p.pick("auto", false, 3, 1_000), { source: "obsidian-tabs", fallback: false }, "host zerwany na chwilę");
  assert.deepEqual(p.pick("auto", true, 3, 3_000), { source: "obsidian-tabs", fallback: false }, "wrócił po 2 s — bez zmiany");
  assert.equal(p.pick("auto", false, 3, 10_000).source, "obsidian-tabs");
  assert.equal(p.pick("auto", false, 3, 10_000 + DOTS_DOWN_MS - 1).source, "obsidian-tabs");
  assert.equal(p.pick("auto", false, 3, 10_000 + DOTS_DOWN_MS).source, "projects");
  // projekty → agenci też w dół z histerezą; agenci → projekty w górę od razu.
  assert.equal(p.pick("auto", false, 1, 200_000).source, "projects");
  assert.equal(p.pick("auto", false, 1, 200_000 + DOTS_DOWN_MS).source, "agents");
  assert.equal(p.pick("auto", false, 2, 300_000).source, "projects");
  assert.equal(p.pick("auto", true, 2, 300_001).source, "obsidian-tabs");
});

test("DotsSourcePicker: jawne źródło wyłącza regułę; jawne taby bez wtyczki = Auto z fallback; zmiana ustawienia zaczyna od nowa", () => {
  const p = new DotsSourcePicker();
  assert.deepEqual(p.pick("agents", true, 5, 0), { source: "agents", fallback: false });
  assert.deepEqual(p.pick("projects", false, 0, 1), { source: "projects", fallback: false });
  assert.deepEqual(p.pick("obsidian-tabs", false, 2, 2), { source: "projects", fallback: true }, "brak wtyczki");
  assert.deepEqual(p.pick("obsidian-tabs", true, 2, 3), { source: "obsidian-tabs", fallback: false });
  assert.deepEqual(p.pick("obsidian-tabs", false, 2, 4), { source: "obsidian-tabs", fallback: true }, "histereza także przy fallbacku");
  assert.deepEqual(p.pick("auto", false, 0, 5), { source: "agents", fallback: false }, "nowe ustawienie bez histerezy");
});

test("fitGroups: 7+ grup — najpierw bezczynne od końca, potem najpilniejsze w swojej kolejności; czekające zostają", () => {
  const g = (id: string, state: DockTabState) => ({ id, state });
  const list = [g("a", "idle"), g("b", "needs"), g("c", "done"), g("d", "idle"), g("e", "working"), g("f", "working"), g("h", "done"), g("i", "idle")];
  assert.deepEqual(fitGroups(list, 6).map((x) => x.id), ["a", "b", "c", "e", "f", "h"]);
  const busy = [g("a", "done"), g("b", "working"), g("c", "done"), g("d", "needs"), g("e", "working"), g("f", "done"), g("h", "needs")];
  assert.deepEqual(fitGroups(busy, 5).map((x) => x.id), ["a", "b", "d", "e", "h"]);
  assert.deepEqual(fitGroups(busy.slice(0, 3), 6).map((x) => x.id), ["a", "b", "c"]);
});

test("buildGroups agenci: od najstarszej sesji; 8 agentów → limit 6 z „resztą” More (nieobejrzany koniec i pracujący wypchnięci); śledzony = luka (followed)", () => {
  const rows = [row(1, "working"), row(2, "needs"), row(3, "idle"), row(4, "done"), row(5, "working"), row(6, "working"), row(7, "working"), row(8, "working")];
  // Bez nieobejrzanego końca: wypada bezczynny i skończony, nic nie zostaje bez kropki — bez „reszty”.
  const quiet = buildGroups(input(rows));
  assert.deepEqual(quiet.view.items.map((x) => x.id), [1, 2, 5, 6, 7, 8].map((n) => `agent:${S(n)}`));
  const mine = mineOf(rows.map((a) => a.id), [], { unseen: [`c:${S(4)}`] });
  const g = buildGroups(input(rows, { mine, followKeys: new Set([`agent:${S(5)}`]) }));
  assert.equal(g.view.items.length, GROUPS_MAX);
  assert.deepEqual(g.view.items.map((x) => x.id), [...[1, 2, 5, 6, 7].map((n) => `agent:${S(n)}`), "rest"]);
  const rest = g.view.items.at(-1)!;
  assert.deepEqual([rest.name, rest.state, rest.agents, rest.urgentId, rest.followed], ["More", "working", [`c:${S(4)}`, `c:${S(8)}`], `c:${S(4)}`, false]);
  assert.equal(g.view.items.find((x) => x.id === `agent:${S(5)}`)!.followed, true);
  assert.equal(g.rowGroup.get(`c:${S(3)}`), `agent:${S(3)}`, "groupId nie zależy od limitu");
  assert.deepEqual(g.view.items.map((x) => x.order), [0, 1, 2, 3, 4, 5]);
});

test("buildGroups projekty: alfabetycznie, Other ostatni; stan = najpilniejszy członek; bez członków brak grupy; ≥ 2 projekty do Auto", () => {
  const P = (id: string, label: string) => ({ project: { id, label } });
  const rows = [row(1, "idle", P("p_00000002", "zeta")), row(2, "needs", P("p_00000001", "Alpha")), row(3, "done"), row(4, "working", P("p_00000002", "zeta"))];
  const mine = mineOf(rows.map((a) => a.id), [], { stale: [`c:${S(3)}`] });
  const g = buildGroups(input(rows, { source: "projects", setting: "projects", mine }));
  assert.deepEqual(g.view.items.map((x) => [x.id, x.name, x.state, x.agents]), [
    ["proj:p_00000001", "Alpha", "needs", [`c:${S(2)}`]], ["proj:p_00000002", "zeta", "working", [`c:${S(4)}`, `c:${S(1)}`]]], "stale nie jest członkiem");
  assert.equal(memberProjectCount(rows, mine), 2);
  const g2 = buildGroups(input(rows, { source: "projects", setting: "projects" }));
  assert.deepEqual(g2.view.items.map((x) => x.id).at(-1), "proj:other");
  assert.equal(g2.view.items.at(-1)!.name, "Other");
});

test("buildGroups taby: kropki = tabs[]; agent spoza Obsidiana czeka → „reszta” Outside Obsidian; śledzony (wprost albo grupą) nie wymaga reszty", () => {
  const rows = [row(1, "working", { id: "p:0:1", tabId: "main" }), row(2, "needs"), row(3, "working")];
  const tabs = [{ id: "main", name: "Main", order: 0, state: "working" as const, open: 1 }];
  const base = { source: "obsidian-tabs" as const, setting: "auto" as const, tabs, tabsPresent: true };
  const mine = mineOf(["p:0:1", `c:${S(2)}`], [`c:${S(3)}`]);
  const g = buildGroups(input(rows, { ...base, mine }));
  assert.deepEqual(g.view.items.map((x) => [x.id, x.name, x.state]), [["tab:main", "Main", "working"], ["rest", "Outside Obsidian", "needs"]]);
  assert.deepEqual(g.view.items[1].agents, [`c:${S(2)}`], "pracujący w Recent (nie visible/othersWaiting) nie zapala reszty");
  assert.deepEqual(g.view.available, ["obsidian-tabs", "projects", "agents"]);
  const followed = buildGroups(input(rows, { ...base, mine, followedRows: new Set([`c:${S(2)}`]) }));
  assert.deepEqual(followed.view.items.map((x) => x.id), ["tab:main"]);
  assert.equal(g.rowGroup.get(`c:${S(2)}`), undefined);
  // Histereza bez hosta: ostatnie znane taby, stan z członków (tu brak → idle).
  const gone = buildGroups(input([], { ...base, tabsPresent: false, mine: mineOf([]) }));
  assert.deepEqual(gone.view.items.map((x) => [x.id, x.state, x.open]), [["tab:main", "idle", 0]]);
  assert.deepEqual(gone.view.available, ["projects", "agents"]);
});

test("buildGroups filtr: taby z agentem projektu; projekty/agenci → agenci projektu; czekający spoza filtra → „reszta” Other projects", () => {
  const P = { project: { id: "p_00000001", label: "repo" } };
  const rows = [row(1, "working", { id: "p:0:1", tabId: "main", ...P }), row(2, "needs", { id: "p:0:2", tabId: "t_aaaaaaa1" }), row(3, "idle", P)];
  const tabs = [{ id: "main", name: "Main", order: 0, state: "working" as const, open: 1 }, { id: "t_aaaaaaa1", name: "B", order: 1, state: "needs" as const, open: 1 }];
  const mine = mineOf(rows.map((a) => a.id));
  const t1 = buildGroups(input(rows, { source: "obsidian-tabs", setting: "auto", tabs, tabsPresent: true, mine, filter: "p_00000001" }));
  assert.equal(t1.view.filtered, true);
  assert.deepEqual(t1.view.items.map((x) => [x.id, x.name]), [["tab:main", "Main"], ["rest", "Other projects"]]);
  const t2 = buildGroups(input(rows, { source: "projects", setting: "projects", mine, filter: "p_00000001" }));
  assert.deepEqual(t2.view.items.map((x) => x.id), [`agent:${S(1)}`, `agent:${S(3)}`, "rest"]);
  assert.equal(t2.rowGroup.get("p:0:1"), "proj:p_00000001", "groupId ze źródła, nie z filtra");
});

test("lista główna wg źródła (§3.5): taby — terminal wtyczki i Codex; projekty/agenci — każda żywa sesja interaktywna, tła w Recent", () => {
  const rows = [row(1, "idle", { id: "p:0:1", inPlugin: true }), row(2, "idle"), row(3, "idle", { kind: "background", where: "background" }),
    row(4, "idle", { provider: "codex", where: "Codex" })];
  const flags = () => ({ pinned: false, bell: false });
  const tabs = computeMine(rows, { now: NOW, hideAfterMs: 0, flags, mainEligible: mainEligibleFor("obsidian-tabs") });
  assert.deepEqual([new Set(tabs.visible), tabs.others], [new Set(["p:0:1", `c:${S(4)}`]), [`c:${S(2)}`, `c:${S(3)}`]]);
  const all = computeMine(rows, { now: NOW, hideAfterMs: 0, flags, mainEligible: mainEligibleFor("agents") });
  assert.deepEqual([new Set(all.visible), all.others], [new Set(["p:0:1", `c:${S(2)}`, `c:${S(4)}`]), [`c:${S(3)}`]]);
});

test("hostClient: aplikacja Claude (także wewnętrzna binarka agenta), terminale, inne aplikacje", () => {
  assert.equal(hostClient({ app: "Claude", appPath: "/Applications/Claude.app", tty: null }), "claude-app");
  assert.equal(hostClient({ app: "claude", appPath: "/Users/x/Library/Application Support/Claude/claude-code/2.1.0/abc123/claude.app", tty: null }), "claude-app");
  assert.equal(hostClient({ app: "iTerm2", appPath: "/Applications/iTerm.app", tty: null }), "terminal");
  assert.equal(hostClient({ app: null, appPath: null, tty: "/dev/ttys004" }), "terminal");
  assert.equal(hostClient({ app: "Cursor", appPath: "/Applications/Cursor.app", tty: null }), "other");
  assert.equal(hostClient(null), "other");
});

test("sanitizeDotsSetting: brak wartości i wartość spoza listy = agents; zapisany wybór zostaje", () => {
  for (const v of [undefined, null, "", "everything", 3]) assert.equal(sanitizeDotsSetting(v), "agents");
  for (const v of ["auto", "obsidian-tabs", "projects", "agents"]) assert.equal(sanitizeDotsSetting(v), v);
});

test("DockCore: dotsSource w ustawieniach (bez klucza = agents; dockDotsSource, 400 przy złej wartości); GET niesie groups, groupId i client; Auto z kartami wtyczki = karty, jawne taby = taby", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }],
    { projects: projectsStub({ [SID(1)]: { id: "p_00000001", label: "repo" }, [SID(2)]: { id: "p_00000002", label: "docs" }, [SID(3)]: null }) });
  const server = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async () => (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const post = async (path: string, body: unknown) => {
    const res = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as any };
  };
  let a = await get();
  // data.json bez klucza dockDotsSource: kropki agentów (wybór nie jest przy tym zapisywany)
  assert.equal("dockDotsSource" in r.stored, false);
  assert.equal(a.settings.dotsSource, "agents");
  assert.deepEqual([a.groups.source, a.groups.setting], ["agents", "agents"]);
  const auto = await post("/api/settings", { dotsSource: "auto" });
  assert.deepEqual([auto.status, auto.body.settings.dotsSource, r.stored.dockDotsSource], [200, "auto", "auto"]);
  a = await get();
  // Auto z kartami wtyczki, w których działa agent: kropka = karta (kolejność kart, nazwa karty).
  assert.deepEqual([a.groups.source, a.groups.setting, a.groups.items.map((x: any) => [x.id, x.name])], ["agents", "auto",
    [[`agent:${SID(1)}`, "agent 1"], [`agent:${SID(2)}`, "agent 2"], [`agent:${SID(3)}`, "agent 3"]]]);
  assert.deepEqual(a.agents.map((x: any) => [x.id, x.client, x.groupId]), [[rowId(1), "obsidian", `agent:${SID(1)}`], [rowId(2), "obsidian", `agent:${SID(2)}`],
    [rowId(3), "obsidian", `agent:${SID(3)}`]]);
  // Jawny wybór tabów zostaje przy tabach.
  assert.equal((await post("/api/settings", { dotsSource: "obsidian-tabs" })).status, 200);
  a = await get();
  assert.deepEqual([a.groups.source, a.groups.setting, a.groups.items.map((x: any) => x.id)], ["obsidian-tabs", "obsidian-tabs", [`tab:${TAB_A.id}`, `tab:${TAB_B.id}`]]);
  assert.deepEqual(a.agents.map((x: any) => [x.id, x.client, x.groupId]), [[rowId(1), "obsidian", `tab:${TAB_A.id}`], [rowId(2), "obsidian", `tab:${TAB_A.id}`],
    [rowId(3), "obsidian", `tab:${TAB_B.id}`]]);
  assert.deepEqual((await post("/api/settings", { dotsSource: "everything" })).status, 400);
  const ok = await post("/api/settings", { dotsSource: "projects" });
  assert.deepEqual([ok.status, ok.body.settings.dotsSource, r.stored.dockDotsSource], [200, "projects", "projects"]);
  a = await get();
  assert.deepEqual(a.groups.items.map((x: any) => [x.id, x.name]), [["proj:p_00000002", "docs"], ["proj:p_00000001", "repo"], ["proj:other", "Other"]]);
  assert.equal(a.agents.find((x: any) => x.id === rowId(3)).groupId, "proj:other");
  assert.ok(r.logs.some(([e, f]) => e === "groups.source" && f?.source === "projects"));
  const caps = await (await fetch(`${base}/api/capabilities`)).json() as any;
  assert.deepEqual(caps.widget.groups.sources, ["obsidian-tabs", "projects", "agents"]);
});

test("POST /api/focus-group: tab, projekt, agent → skok do najpilniejszego agenta (focusAgent bez nowych okien); nieznana grupa 404; zły id 400", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }],
    { projects: projectsStub({ [SID(1)]: { id: "p_00000001", label: "repo" }, [SID(2)]: { id: "p_00000001", label: "repo" }, [SID(3)]: null }) });
  r.finish(2, NOW + 1_000, { ask: true });
  const server = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const post = async (body: unknown) => {
    const res = await fetch(`http://127.0.0.1:${server.port}/api/focus-group`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as any };
  };
  const tabJump = await post({ id: `tab:${TAB_A.id}` });
  assert.deepEqual([tabJump.status, tabJump.body.ok, tabJump.body.id, tabJump.body.result, tabJump.body.reason], [200, true, rowId(2), "focused", "terminal"]);
  assert.equal((await post({ id: "proj:p_00000001" })).body.id, rowId(2), "czekający pierwszy");
  assert.equal((await post({ id: "proj:other" })).body.id, rowId(3));
  assert.equal((await post({ id: `agent:${SID(1)}` })).body.id, rowId(1));
  assert.deepEqual(await post({ id: "proj:p_0c0d0e0f" }), { status: 404, body: { ok: false, error: "unknown-group" } });
  assert.deepEqual(await post({ id: "tab:t_zzzzzzz9" }), { status: 404, body: { ok: false, error: "unknown-group" } });
  assert.deepEqual(await post({ id: "nic" }), { status: 400, body: { ok: false, error: "bad id" } });
});
