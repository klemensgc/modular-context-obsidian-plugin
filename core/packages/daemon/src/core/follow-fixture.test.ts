/** Plik wzorcowy `fixtures/api-follow.json` (WP-FOLLOW-CUSTOMIZE §6, kontrakt core ↔ widget dla toru W). C-0: kształt i
 *  spójność wewnętrzna czterech migawek (follow, groups, filter, pola wierszy, widoki zgodności wstecz). C-1…C-3: te same
 *  pola liczone funkcjami demona z zapisanych wierszy (followView, …) muszą dać zawartość pliku. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { followView, followedViaOf } from "./follow";
import { buildGroups, mainEligibleFor } from "./groups";
import { computeMine } from "./mine";
import { effectiveTidyRules } from "./tidy";
import type { DockAgent } from "./dock-server";

const STATES = ["needs", "stuck", "working", "done", "idle"];
const SOURCES = ["obsidian-tabs", "projects", "agents"];
const SETTINGS = ["auto", ...SOURCES];
const CLIENTS = ["obsidian", "claude-app", "codex-app", "terminal", "background", "other"];
const KEY_RE = /^(?:agent:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}|tab:(?:main|t_[0-9a-z]{8})(?:@\d{1,4})?|proj:(?:p_[0-9a-f]{8}|g_[0-9a-f]{8}))$/;
const GROUP_RE = /^(?:agent:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}|tab:(?:main|t_[0-9a-z]{8})(?:@\d{1,4})?|proj:(?:p_[0-9a-f]{8}|g_[0-9a-f]{8}|other)|rest)$/;

function loadFollowFixture(t: { skip(m: string): void }): any | null {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) { t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)"); return null; }
  return JSON.parse(readFileSync(join(root, "src/core/fixtures/api-follow.json"), "utf8"));
}

test("api-follow.json: capabilities.widget.follow i groups", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  assert.deepEqual(file.capabilities.widget.follow, { v: 1, max: 5 });
  assert.deepEqual(file.capabilities.widget.groups, { sources: SOURCES, filter: true });
  assert.deepEqual(file.snapshots.map((s: any) => s.name), ["obsidian-tabs", "projects", "agents", "obsidian-tabs-filtered"]);
});

test("api-follow.json: follow — ≤ 5 żywych pozycji w kolejności at, klucze, postęp, spójność z wierszami", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  for (const s of file.snapshots) {
    const b = s.body, what = s.name;
    const ids = new Set(b.agents.map((a: any) => a.id));
    assert.equal(b.follow.max, 5, what);
    assert.ok(b.follow.items.length <= 5, what);
    const ats = b.follow.items.map((x: any) => x.at);
    assert.deepEqual(ats, [...ats].sort((x: number, y: number) => x - y), `${what}: kolejność at`);
    for (const x of b.follow.items) {
      assert.deepEqual(Object.keys(x).sort(), ["agents", "at", "id", "key", "kind", "name", "present", "progress", "state", "urgentId"], what);
      assert.match(x.key, KEY_RE, what);
      assert.ok(STATES.includes(x.state), what);
      for (const id of x.agents) assert.ok(ids.has(id), `${what}: ${id}`);
      if (x.urgentId !== null) assert.ok(x.agents.includes(x.urgentId), what);
      if (x.kind === "agent") {
        const row = b.agents.find((a: any) => a.id === x.id);
        assert.ok(row, `${what}: wiersz agenta ${x.id}`);
        assert.equal(x.key, `agent:${row.sessionId}`, what);
        assert.equal(row.followed, true, what);
        assert.deepEqual(x.agents, [x.id]);
      } else {
        assert.equal(x.kind, "group", what);
        assert.equal(x.id, x.key, what);
        assert.ok(!x.key.startsWith("agent:"), what);
      }
      if (x.progress !== null) {
        assert.ok(["workflow", "tasks"].includes(x.progress.kind), what);
        assert.ok(x.progress.fraction >= 0 && x.progress.fraction <= 1, what);
        assert.ok(x.progress.label === null || /^\d+\/\d+$/.test(x.progress.label), what);
      }
    }
    // Wiersze: followed wprost ⇔ pozycja agenta; followedVia = klucz śledzonej grupy; zgodność wstecz.
    const agentItems = b.follow.items.filter((x: any) => x.kind === "agent").map((x: any) => x.id);
    const groupKeys = new Set(b.follow.items.filter((x: any) => x.kind === "group").map((x: any) => x.key));
    for (const a of b.agents) {
      assert.equal(a.followed === true, agentItems.includes(a.id), `${what}: ${a.id} followed`);
      if (a.followedVia !== undefined) {
        assert.ok(groupKeys.has(a.followedVia), `${what}: ${a.id} followedVia`);
        assert.notEqual(a.followed, true, `${what}: followedVia tylko bez śledzenia wprost`);
      }
      assert.ok(CLIENTS.includes(a.client), `${what}: ${a.id} client`);
      assert.equal(a.watched, agentItems.includes(a.id), `${what}: ${a.id} watched`);
    }
    assert.deepEqual([...b.watched].sort(), [...agentItems].sort(), `${what}: watched[] = śledzeni agenci`);
    assert.deepEqual(b.mine.pinned, b.mine.followed, `${what}: mine.pinned = mine.followed`);
    assert.deepEqual([...b.mine.followed].sort(), [...agentItems].sort(), what);
    assert.deepEqual(Object.keys(b.mine.pins).sort(), [...agentItems].sort(), `${what}: pins tylko wprost`);
    for (const v of Object.values(b.mine.pins)) assert.deepEqual(v, { pinned: true, bell: true });
    const via = b.agents.filter((a: any) => a.followedVia).map((a: any) => a.id);
    assert.deepEqual([...b.mine.autoBell].sort(), [...via].sort(), `${what}: autoBell = śledzeni przez grupę`);
    const tabsFollowed = b.follow.items.filter((x: any) => x.key.startsWith("tab:")).map((x: any) => x.key.slice(4));
    assert.deepEqual(b.focusMode.tabs.map((x: any) => x.tabId), tabsFollowed.slice(0, 3), `${what}: focusMode = śledzone taby`);
  }
});

test("api-follow.json: groups — źródło, limit 6, kolejność, „reszta” ostatnia, groupId wierszy", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  for (const s of file.snapshots) {
    const b = s.body, g = b.groups, what = s.name;
    const ids = new Set(b.agents.map((a: any) => a.id));
    assert.ok(SOURCES.includes(g.source), what);
    assert.ok(SETTINGS.includes(g.setting), what);
    assert.equal(g.setting, b.settings.dotsSource, what);
    if (g.setting !== "auto" && g.setting !== g.source) assert.equal(g.fallback, true, `${what}: fallback przy niedostępnym źródle`);
    assert.ok(g.available.includes(g.source), what);
    assert.equal(g.max, 6, what);
    assert.ok(g.items.length <= 6, what);
    assert.equal(g.filtered === true, "filter" in b, `${what}: filtered ⇔ filter`);
    g.items.forEach((x: any, i: number) => {
      assert.deepEqual(Object.keys(x).sort(), ["agents", "followed", "id", "kind", "name", "open", "order", "state", "urgentId"], what);
      assert.equal(x.order, i, what);
      assert.match(x.id, GROUP_RE, what);
      assert.ok(STATES.includes(x.state), what);
      for (const id of x.agents) assert.ok(ids.has(id), `${what}: ${id}`);
      if (x.urgentId !== null) assert.ok(x.agents.includes(x.urgentId), what);
      const kind = x.id === "rest" ? "rest" : x.id.startsWith("tab:") ? "tab" : x.id.startsWith("proj:") ? "project" : "agent";
      assert.equal(x.kind, kind, what);
      if (x.kind === "rest") {
        assert.equal(i, g.items.length - 1, `${what}: reszta ostatnia`);
        assert.equal(x.followed, false, what);
        assert.ok(["Outside Obsidian", "Other projects", "More"].includes(x.name), what);
      } else {
        assert.equal(x.kind === "tab" ? "obsidian-tabs" : x.kind === "project" ? "projects" : "agents",
          g.filtered && g.source === "projects" ? "agents" : g.source, `${what}: rodzaj kropki = źródło`);
      }
      if (x.kind !== "rest") assert.equal(x.followed, b.follow.items.some((f: any) => f.key === x.id), `${what}: ${x.id} followed`);
    });
    for (const a of b.agents) if (a.groupId !== undefined) assert.match(a.groupId, GROUP_RE, `${what}: ${a.id}`);
    for (const x of g.items) if (x.kind !== "rest") for (const id of x.agents) {
      assert.equal(b.agents.find((a: any) => a.id === id).groupId, x.id, `${what}: ${id} groupId`);
    }
  }
});

test("api-follow.json: filter — wiersze projektu, mine niefiltrowane, outsideWaiting", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  const plain = file.snapshots.find((s: any) => s.name === "obsidian-tabs").body;
  const s = file.snapshots.find((x: any) => x.name === "obsidian-tabs-filtered");
  const b = s.body, f = b.filter;
  assert.equal(s.query, `?monitor=1&filter=${f.projectId}`);
  assert.deepEqual(Object.keys(f).sort(), ["label", "others", "outsideWaiting", "present", "projectId", "tidyable", "visible"]);
  const proj = (id: string) => b.agents.find((a: any) => a.id === id).project?.id ?? "other";
  for (const id of [...f.visible, ...f.others]) assert.equal(proj(id), f.projectId, id);
  for (const id of f.visible) assert.ok(b.mine.visible.includes(id), id);
  assert.deepEqual(b.mine, plain.mine, "mine nigdy nie jest filtrowane");
  assert.deepEqual(b.follow, plain.follow, "follow nigdy nie jest filtrowane");
  const waitingOutside = [...b.mine.visible, ...b.mine.othersWaiting]
    .filter((id: string) => proj(id) !== f.projectId && b.agents.find((a: any) => a.id === id).group === "needs");
  assert.equal(f.outsideWaiting, waitingOutside.length);
  for (const x of b.groups.items) if (x.kind === "tab") assert.ok(x.agents.some((id: string) => proj(id) === f.projectId), x.id);
});

test("api-follow.json: follow = followView demona z wierszy, tabów, członków mine i projektów każdej migawki (C-1)", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  for (const s of file.snapshots) {
    const b = s.body;
    const stale = new Set(b.mine.stale ?? []);
    const members = [...b.mine.visible, ...b.mine.others].filter((id: string) => !stale.has(id));
    const active = b.follow.items.map((x: any) => ({ key: x.key, at: x.at }));
    const v = followView(active, { rows: b.agents as DockAgent[], tabs: b.tabs ?? null, members,
      projects: new Map(b.projects.map((p: any) => [p.id, p.label])), now: b.now });
    assert.deepEqual(v, b.follow, `${s.name}: odśwież api-follow.json i powiadom tor W, jeśli zmieniła się reguła`);
    // Flagi wierszy: followedVia = pierwsza po at śledzona grupa wiersza.
    for (const a of b.agents) if (!a.followed) assert.equal(followedViaOf(a, active) ?? undefined, a.followedVia, `${s.name}: ${a.id}`);
  }
});

/** Flagi `computeMine` z pól wzorca (jak `DockCore.followFlags`): wprost = pinned/bell z `at`, przez grupę = focusBell. */
function fixtureFlags(b: any) {
  const at = new Map(b.follow.items.filter((x: any) => x.kind === "agent").map((x: any) => [x.id, x.at]));
  return (a: DockAgent) => (at.has(a.id) ? { pinned: true, bell: true, pinnedAt: at.get(a.id) as number }
    : (a as any).followedVia ? { pinned: false, bell: false, focusBell: true } : { pinned: false, bell: false });
}

test("api-follow.json: mine = computeMine z listą główną wg źródła (§3.5), groups i groupId = buildGroups (C-2)", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  for (const s of file.snapshots) {
    const b = s.body;
    if (b.filter) continue; // filtr: C-3
    const rows = b.agents as DockAgent[];
    const mine = computeMine(rows, { now: b.now, rules: effectiveTidyRules({}), flags: fixtureFlags(b), mainEligible: mainEligibleFor(b.groups.source) });
    assert.deepEqual({ ...mine, followed: [...mine.pinned] }, b.mine, `${s.name}: mine`);
    const order = new Map(rows.map((a, i) => [a.sessionId!, i]));
    const followedRows = new Set(rows.filter((a: any) => a.followed || a.followedVia).map((a) => a.id));
    const g = buildGroups({ source: b.groups.source, setting: b.groups.setting, fallback: b.groups.fallback === true, rows, tabs: b.tabs ?? null,
      tabsPresent: !!b.tabs, mine: b.mine, followKeys: new Set(b.follow.items.map((x: any) => x.key)), followedRows,
      firstSeen: (sid) => order.get(sid) ?? 99, filter: null, now: b.now });
    assert.deepEqual(g.view, b.groups, `${s.name}: groups — odśwież api-follow.json i powiadom tor W, jeśli zmieniła się reguła`);
    for (const a of rows) assert.equal(g.rowGroup.get(a.id), (a as any).groupId, `${s.name}: ${a.id} groupId`);
  }
});

test("api-follow.json: migawka z filtrem — groups = buildGroups z filtrem, filter = computeMine wierszy projektu + outsideWaiting (C-3)", (t) => {
  const file = loadFollowFixture(t);
  if (!file) return;
  const s = file.snapshots.find((x: any) => x.name === "obsidian-tabs-filtered");
  const b = s.body, f = b.filter;
  const rows = b.agents as DockAgent[];
  const inProject = (a: DockAgent) => (a.project?.id ?? "other") === f.projectId;
  const order = new Map(rows.map((a, i) => [a.sessionId!, i]));
  const g = buildGroups({ source: b.groups.source, setting: b.groups.setting, fallback: false, rows, tabs: b.tabs, tabsPresent: true, mine: b.mine,
    followKeys: new Set(b.follow.items.map((x: any) => x.key)), followedRows: new Set(rows.filter((a: any) => a.followed || a.followedVia).map((a) => a.id)),
    firstSeen: (sid) => order.get(sid) ?? 99, filter: f.projectId, now: b.now });
  assert.deepEqual(g.view, b.groups);
  const m = computeMine(rows.filter(inProject), { now: b.now, rules: effectiveTidyRules({}), flags: fixtureFlags(b), mainEligible: mainEligibleFor(b.groups.source) });
  const byId = new Map(rows.map((a) => [a.id, a]));
  const outside = [...new Set([...b.mine.visible, ...b.mine.othersWaiting])].filter((id) => !inProject(byId.get(id)!) && byId.get(id)!.group === "needs").length;
  assert.deepEqual({ projectId: f.projectId, label: f.label, present: true, visible: m.visible, others: m.others, tidyable: m.tidyable, outsideWaiting: outside }, f);
});
