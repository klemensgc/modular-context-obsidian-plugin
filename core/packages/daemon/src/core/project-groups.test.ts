/** WP-FOLLOW-CUSTOMIZE C-3 (§4): grupy własne z wieloma folderami (krok 1a rozstrzygania: najdłuższy prefiks, potem starsza
 *  grupa; przypisanie ręczne wygrywa; grupa sprzed 16.11 bez `paths` niczego nie łapie), `POST /api/projects/group/update`,
 *  filtr `?filter=` (lista, „Recent” w obrębie projektu, kropki, `outsideWaiting`, bez wpływu na `mine` i `alarms`) i
 *  „Clear finished” z `projectId`. Prawdziwy fs w tymczasowym `$HOME` (/private/tmp), bez procesu git. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { AgentProjects, ProjectError, sanitizeGroupPaths } from "./agent-projects";
import { ProjectRegistry } from "./projects";
import { startDockServer, type DockAgent } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { NOW, r3Rig, rowId, SID, TAB_A, TAB_B } from "../testing/r3-c1-rig";
import { projectsStub } from "../testing/projects-stub";

function sandbox(t: { after(fn: () => void): void }) {
  const H = mkdtempSync("/private/tmp/mo-follow-c3-");
  t.after(() => rmSync(H, { recursive: true, force: true }));
  for (const p of ["Desktop/telemetry/a", "Desktop/work/audio/x/y", "Desktop/work/other", "Desktop/repo/src", "dock"]) mkdirSync(join(H, p), { recursive: true });
  writeFileSync(join(H, "Desktop/repo/.git"), "gitdir: nowhere\n");
  const registry = new ProjectRegistry(join(H, "dock/projects.json"), { home: H, exclude: [join(H, "dock")] });
  const p = new AgentProjects({ file: join(H, "dock/agent-projects.json"), home: H, exclude: [join(H, "dock")], registry });
  return { H, p };
}
let n = 0;
function row(cwd: string, over: Partial<DockAgent> = {}): DockAgent {
  n++;
  const sid = `bbbbbbbb-1111-4222-8333-${String(n).padStart(12, "0")}`;
  return { id: `c:${sid}`, sessionId: sid, name: `r${n}`, glyphSvg: "", group: "idle", kind: "interactive", detail: { kind: "doing", text: "" },
    meta: "", certainty: null, ageMs: 0, elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "test", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, cwd, lastActive: 1000, closed: false, ...over } as DockAgent;
}

test("sanitizeGroupPaths: 1–16 absolutnych ścieżek bez powtórek; inaczej null", () => {
  assert.deepEqual(sanitizeGroupPaths(["/a", "/b", "/a"]), ["/a", "/b"]);
  for (const bad of [[], ["rel"], ["/a\u0007"], "x", Array.from({ length: 17 }, (_, i) => `/p${i}`)]) assert.equal(sanitizeGroupPaths(bad), null, JSON.stringify(bad));
});

test("grupa z dwoma folderami łapie wiersze spod obu; najdłuższy prefiks wygrywa, przy remisie starsza grupa; ręczne przypisanie wygrywa; grupa bez paths nie łapie", async (t) => {
  const { H, p } = sandbox(t);
  await p.load();
  const voice = await p.group({ name: "Telemetry", paths: [join(H, "Desktop/telemetry"), join(H, "Desktop/work/audio")] }, () => []);
  assert.deepEqual([voice.kind, voice.cwd, voice.paths], ["group", join(H, "Desktop/telemetry"), [join(H, "Desktop/telemetry"), join(H, "Desktop/work/audio")]]);
  const clients = await p.group({ name: "Work", paths: [join(H, "Desktop/work")] }, () => []);
  const deep = await p.group({ name: "Deep", paths: [join(H, "Desktop/work/audio/x")] }, () => []);
  const twin = await p.group({ name: "Twin", paths: [join(H, "Desktop/work/audio/x")] }, () => []);
  const legacy = await p.group({ name: "Legacy", cwd: join(H, "Desktop/repo") }, () => []);
  assert.equal(legacy.paths, undefined, "grupa sprzed 16.11: sam folder startowy");
  const rows = [row(join(H, "Desktop/telemetry/a")), row(join(H, "Desktop/work/audio")), row(join(H, "Desktop/work/other")),
    row(join(H, "Desktop/work/audio/x/y")), row(join(H, "Desktop/repo/src")), row(join(H, "Desktop/telemetry"))];
  let v = await p.view(rows);
  assert.deepEqual(v.rows.map((a) => a.project?.id), [voice.id, voice.id, clients.id, deep.id, v.rows[4].project?.id, voice.id]);
  assert.notEqual(v.rows[4].project?.id, legacy.id, "Legacy (bez paths) nie łapie wiersza spod swojego folderu");
  assert.ok(deep.id !== twin.id && v.rows[3].project?.id === deep.id, "remis prefiksu → starsza grupa");
  await p.store.setAssign(rows[5].sessionId!, clients.id);
  v = await p.view(rows);
  assert.equal(v.rows[5].project?.id, clients.id, "ręczne przypisanie wygrywa z folderem grupy");
  assert.deepEqual(v.all.find((x) => x.id === voice.id)?.paths, [join(H, "Desktop/telemetry"), join(H, "Desktop/work/audio")]);
  // Trwałość: paths w agent-projects.json, wersja pliku bez zmian.
  await p.store.flush();
  const disk = JSON.parse(readFileSync(join(H, "dock/agent-projects.json"), "utf8"));
  assert.equal(disk.version, 1);
  assert.deepEqual(disk.groups.find((g: any) => g.id === voice.id).paths, [join(H, "Desktop/telemetry"), join(H, "Desktop/work/audio")]);
  const again = new AgentProjects({ file: join(H, "dock/agent-projects.json"), home: H, exclude: [join(H, "dock")], registry: null });
  await again.load();
  assert.deepEqual(again.store.group(voice.id)?.paths, disk.groups.find((g: any) => g.id === voice.id).paths);
});

test("POST /api/projects/group z paths: 400 bad-path z reason i bad[] per folder (bez ścieżek), 400 bez folderów; group/update: nazwa i foldery, 404 unknown-project", async (t) => {
  const { H, p } = sandbox(t);
  await p.load();
  const err = async (f: () => Promise<unknown>) => { try { await f(); } catch (e) { if (e instanceof ProjectError) return [e.status, e.body]; throw e; } return null; };
  assert.deepEqual(await err(() => p.group({ name: "V", paths: [join(H, "Desktop/telemetry"), join(H, "nope"), "rel"] }, () => [])),
    [400, { error: "bad-path", reason: "not-dir", bad: [{ index: 1, reason: "not-dir" }, { index: 2, reason: "not-absolute" }] }]);
  assert.deepEqual((await err(() => p.group({ name: "V", paths: [] }, () => [])))?.[0], 400);
  assert.deepEqual(await err(() => p.group({ name: "V", paths: [H] }, () => [])), [400, { error: "bad-path", reason: "home-root", bad: [{ index: 0, reason: "home-root" }] }]);
  const g = await p.group({ name: "V", paths: [join(H, "Desktop/telemetry")] }, () => []);
  const u = await p.updateGroup({ id: g.id, name: "Voice", paths: [join(H, "Desktop/work/audio"), join(H, "Desktop/telemetry")] }, () => []);
  assert.deepEqual([u.name, u.label, u.cwd, u.paths], ["Voice", "Voice", join(H, "Desktop/work/audio"), [join(H, "Desktop/work/audio"), join(H, "Desktop/telemetry")]]);
  assert.deepEqual(await err(() => p.updateGroup({ id: "g_00000000", name: "X" }, () => [])), [404, { error: "unknown-project" }]);
  assert.deepEqual(await err(() => p.updateGroup({ id: g.id }, () => [])), [400, { error: "bad-request" }]);
  assert.deepEqual(await err(() => p.updateGroup({ id: "p_00000000", name: "X" }, () => [])), [400, { error: "bad-id" }]);
  assert.deepEqual((await err(() => p.updateGroup({ id: g.id, paths: [join(H, "nope")] }, () => [])))?.[1], { error: "bad-path", reason: "not-dir", bad: [{ index: 0, reason: "not-dir" }] });
});

test("HTTP: /api/projects/group/update za guardem (agent 403), 200 z wierszem projektu", async (t) => {
  const { H, p } = sandbox(t);
  await p.load();
  const g = await p.group({ name: "V", paths: [join(H, "Desktop/telemetry")] }, () => []);
  const r = await r3Rig(t, [{ n: 1 }], { projects: p });
  const human = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  const agent = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("agent") });
  t.after(() => { human.close(); agent.close(); });
  const post = async (port: number, body: unknown) => {
    const res = await fetch(`http://127.0.0.1:${port}/api/projects/group/update`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as any };
  };
  assert.equal((await post(agent.port, { id: g.id, name: "X" })).status, 403);
  const ok = await post(human.port, { id: g.id, name: "Voice", paths: [join(H, "Desktop/telemetry"), join(H, "Desktop/work/audio")] });
  assert.deepEqual([ok.status, ok.body.project.name, ok.body.project.paths.length], [200, "Voice", 2]);
});

test("filtr ?filter=: lista i „Recent” w obrębie projektu, kropki zawężone, outsideWaiting; mine, alarms i follow bez zmian; zły format = bez filtra", async (t) => {
  const repo = { id: "p_00000001", label: "repo" }, docs = { id: "p_00000002", label: "docs" };
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }, { n: 4, tab: TAB_B }],
    { projects: projectsStub({ [SID(1)]: repo, [SID(2)]: docs, [SID(3)]: repo, [SID(4)]: null }), stored: { dockDotsSource: "obsidian-tabs" } });
  r.finish(2, NOW + 1_000, { ask: true });
  r.finish(4, NOW + 1_000, { ask: true });
  const server = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const get = async (q = "") => (await (await fetch(`http://127.0.0.1:${server.port}/api/agents?monitor=1${q}`)).json()) as any;
  await r.core.setFollow(rowId(1), true);
  const plain = await get();
  const f = await get(`&filter=${repo.id}`);
  assert.equal(plain.filter, undefined);
  assert.deepEqual(f.mine, plain.mine, "mine nigdy nie jest filtrowane");
  assert.deepEqual(f.alarms, plain.alarms);
  assert.deepEqual(f.follow, plain.follow);
  assert.deepEqual(f.filter, { projectId: repo.id, label: "repo", present: true, visible: plain.mine.visible.filter((id: string) => [rowId(1), rowId(3)].includes(id)),
    others: [], tidyable: 1, outsideWaiting: 2 });
  assert.equal(f.groups.filtered, true);
  assert.deepEqual(f.groups.items.map((x: any) => x.id), [`tab:${TAB_A.id}`, `tab:${TAB_B.id}`], "oba taby mają agenta projektu");
  const other = await get("&filter=other");
  assert.deepEqual([other.filter.label, other.filter.present, other.filter.visible, other.filter.outsideWaiting], ["Other", true, [rowId(4)], 1]);
  assert.deepEqual(other.groups.items.map((x: any) => [x.id, x.name]), [[`tab:${TAB_B.id}`, "Widget"], ["rest", "Other projects"]]);
  assert.equal((await get("&filter=../../etc")).filter, undefined, "zły format filtra = bez filtra");
  const d = await get(`&filter=${docs.id}`);
  assert.deepEqual([d.filter.visible, d.filter.outsideWaiting], [[rowId(2)], 1]);
});

test("POST /api/tidy {projectId}: chowa tylko skończonych z projektu; nieznany projekt 404; zły format 400", async (t) => {
  const repo = { id: "p_00000001", label: "repo" };
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }, { n: 3 }], { projects: projectsStub({ [SID(1)]: repo, [SID(2)]: repo, [SID(3)]: null }) });
  const server = await startDockServer(0, r.core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const post = async (body: unknown) => {
    const res = await fetch(`http://127.0.0.1:${server.port}/api/tidy`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as any };
  };
  r.rows();
  assert.deepEqual(await post({ scope: "finished", projectId: "zły" }), { status: 400, body: { ok: false, error: "bad projectId" } });
  assert.deepEqual(await post({ scope: "finished", projectId: "p_0c0d0e0f" }), { status: 404, body: { ok: false, error: "unknown-project" } });
  const ok = await post({ scope: "finished", projectId: repo.id });
  assert.deepEqual([ok.status, [...ok.body.ids].sort()], [200, [rowId(1), rowId(2)]]);
  const mine = r.core.mineView(r.rows());
  assert.deepEqual([...mine.visible, ...mine.others], [rowId(3)], "wiersz spoza projektu zostaje");
});
