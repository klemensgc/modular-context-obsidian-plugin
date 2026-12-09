/** Runda nocna (WP-NOC K.3–K.5): trasy HTTP projektów, spawn i interrupt na prawdziwym serwerze tablicy z DockCore
 *  (atrapy hosta i Terminal.app, tymczasowy $HOME), kody 200/400/404/409/501, peer guard fail-closed (403
 *  agent-caller, 403 peer-unknown także przy awarii lsof), pola /api/agents i /api/capabilities, stary hook. */
import test from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { mkdirSync } from "node:fs";
import { startDockServer, parseDockSettingsPatch, type DockServerHooks } from "./dock-server";
import { PeerGuard, defaultPeerPolicy, GUARDED_ROUTES, PROJECT_GUARDED_ROUTES, type PeerInfo } from "./peer-guard";
import { CapsHost, spawnRig } from "../testing/caps-host";
import { VAULT } from "../testing/fixtures";

const working = { status: "working" as const, reason: null, lastActivityAt: 1, stateChangedAt: 1 };
const views = () => [{ viewNo: 1, sessions: [
  { id: 1, pid: 101, cwd: VAULT, name: "busy", tracker: working },
  { id: 2, pid: 102, cwd: VAULT, name: "shell" },
] }];

async function serve(t: { after(fn: () => void): void }, hooks: DockServerHooks, peer: PeerInfo | "human" | "agent" = "human") {
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(peer) });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base }, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json().catch(() => null) as any };
  };
  const get = async (path: string) => { const r = await fetch(base + path); return { status: r.status, body: await r.json().catch(() => null) as any }; };
  return { post, get };
}

async function rig(t: { after(fn: () => void): void }, peer: PeerInfo | "human" | "agent" = "human") {
  const host = new CapsHost("obsidian:1:aaa", ["spawn", "keys"], views());
  const r = await spawnRig(t, { host });
  return { ...r, host, ...(await serve(t, r.core, peer)) };
}

test("GET /api/agents i /api/capabilities: projects, spawn, project/branch/canInterrupt na wierszach (K.3)", async (t) => {
  const r = await rig(t);
  const a = (await r.get("/api/agents")).body;
  assert.ok(Array.isArray(a.projects));
  assert.ok(a.projects.some((p: any) => p.id === r.group.id && p.label === "G" && p.kind === "group" && p.pinned === true && p.state === "empty"));
  for (const k of ["id", "label", "name", "kind", "cwd", "branch", "pinned", "state", "counts", "lastActive", "canSpawn", "lastUsedAt", "mode", "trusted"]) assert.ok(k in a.projects[0], k);
  assert.deepEqual(Object.keys(a.spawn).sort(), ["available", "hosts", "maxPromptChars", "providers", "rate", "targets"]);
  for (const row of a.agents) {
    assert.ok("project" in row && "branch" in row && typeof row.canInterrupt === "boolean", row.id);
  }
  assert.equal(a.agents.find((x: any) => x.id === "p:0:1").canInterrupt, true);
  assert.equal(a.agents.find((x: any) => x.id === "p:0:1").project, null, "vault spoza $HOME piaskownicy = Other");
  const c = (await r.get("/api/capabilities")).body;
  assert.deepEqual(c.projects, { available: true });
  assert.equal(c.interrupt, true);
  assert.equal(c.spawn.available, true);
  const p = await r.get("/api/projects");
  assert.equal(p.status, 200);
  assert.equal(p.body.ok, true);
  assert.equal(typeof p.body.rev, "number");
  assert.deepEqual(p.body.projects.map((x: any) => x.id), a.projects.map((x: any) => x.id));
  assert.equal(parseDockSettingsPatch({ list: { sort: "project" } }).list?.sort, "project");
});

test("stary hook (bez projektów): brak pól w /api/agents i /api/capabilities, wszystkie trasy 501", async (t) => {
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false };
  const s = await serve(t, hooks);
  const a = (await s.get("/api/agents")).body;
  assert.equal("projects" in a, false);
  assert.equal("spawn" in a, false);
  const c = (await s.get("/api/capabilities")).body;
  for (const k of ["projects", "spawn", "interrupt"]) assert.equal(k in c, false, k);
  assert.equal((await s.get("/api/projects")).status, 501);
  for (const route of PROJECT_GUARDED_ROUTES) assert.equal((await s.post(route, { id: "p:0:1", project: "g_00000000", confirm: true, name: "x", cwd: "/x" })).status, 501, route);
});

test("POST /api/projects/add, remove, rename, group: kody 200/400/404/409", async (t) => {
  const r = await rig(t);
  mkdirSync(join(r.H, "Desktop/Big/a"), { recursive: true });
  const big = join(r.H, "Desktop/Big");
  const add = await r.post("/api/projects/add", { cwd: big, name: "Big one" });
  assert.equal(add.status, 200);
  assert.deepEqual([add.body.ok, add.body.existed, add.body.project.label, add.body.project.pinned], [true, false, "Big one", true]);
  assert.equal((await r.post("/api/projects/add", { cwd: big })).body.existed, true);
  assert.deepEqual((await r.post("/api/projects/add", { cwd: join(r.H, "Library/y") })).body, { ok: false, error: "bad-path", reason: "sensitive" });
  assert.equal((await r.post("/api/projects/add", { cwd: "rel" })).body.reason, "not-absolute");
  assert.deepEqual((await r.post("/api/projects/add", { cwd: big, name: 7 })), { status: 400, body: { ok: false, error: "bad-name" } });
  const id = add.body.project.id;
  const ren = await r.post("/api/projects/rename", { id, name: "Kampania" });
  assert.deepEqual([ren.status, ren.body.project.label, ren.body.project.name], [200, "Kampania", "Kampania"]);
  assert.equal((await r.post("/api/projects/rename", { id, name: null })).body.project.label, "Big");
  assert.equal((await r.post("/api/projects/rename", { id: "zz", name: "a" })).status, 400);
  assert.deepEqual((await r.post("/api/projects/rename", { id, name: "a\nb" })).body, { ok: false, error: "bad-name" });
  assert.deepEqual((await r.post("/api/projects/rename", { id: "p_ffffffff", name: "a" })), { status: 404, body: { ok: false, error: "unknown-project" } });
  const grp = await r.post("/api/projects/group", { name: "Quarterly", cwd: big });
  assert.deepEqual([grp.status, grp.body.project.kind, grp.body.project.label], [200, "group", "Quarterly"]);
  assert.deepEqual((await r.post("/api/projects/group", { name: "", cwd: big })).body, { ok: false, error: "bad-name" });
  assert.equal((await r.post("/api/projects/group", { name: "X", cwd: "/private/tmp" })).body.reason, "outside-home");
  for (let i = r.projects.store.groups().length; i < 32; i++) await r.projects.store.addGroup(`G${i}`, big);
  assert.deepEqual((await r.post("/api/projects/group", { name: "Over", cwd: big })).status, 409);
  assert.equal((await r.post("/api/projects/group", { name: "Over", cwd: big })).body.error, "limit");
  assert.deepEqual(await r.post("/api/projects/remove", { id }), { status: 200, body: { ok: true } });
  assert.deepEqual(await r.post("/api/projects/remove", { id }), { status: 404, body: { ok: false, error: "unknown-project" } });
  assert.deepEqual(await r.post("/api/projects/remove", { id: "nope" }), { status: 400, body: { ok: false, error: "bad-id" } });
});

test("POST /api/projects/assign: 200 z AgentProjectRef, 400 bad-id, 404 unknown-agent/unknown-project, 409 no-session", async (t) => {
  const r = await rig(t);
  const sid = "eeeeeeee-1111-4222-8333-000000000005";
  r.host.views[0].sessions.push({ id: 3, pid: 103, cwd: VAULT, name: "claude", claudeSessionId: sid });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "bad id", project: null }), { status: 400, body: { ok: false, error: "bad-id" } });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:0:3", project: "x" }), { status: 400, body: { ok: false, error: "bad-id" } });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:9:9", project: r.group.id }), { status: 404, body: { ok: false, error: "unknown-agent" } });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:0:2", project: r.group.id }), { status: 409, body: { ok: false, error: "no-session" } });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:0:3", project: "g_ffffffff" }), { status: 404, body: { ok: false, error: "unknown-project" } });
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:0:3", project: r.group.id }), { status: 200, body: { ok: true, project: { id: r.group.id, label: "G" } } });
  const a = (await r.get("/api/agents")).body;
  assert.deepEqual(a.agents.find((x: any) => x.id === "p:0:3").project, { id: r.group.id, label: "G" });
  assert.equal(a.projects.find((p: any) => p.id === r.group.id).counts.open, 1);
  assert.deepEqual(await r.post("/api/projects/assign", { id: "p:0:3", project: null }), { status: 200, body: { ok: true, project: null } });
});

test("POST /api/spawn: 400 bad-request/needs-confirm, 404, 200 z polami K.5", async (t) => {
  const r = await rig(t);
  assert.deepEqual(await r.post("/api/spawn", { project: "x", confirm: true }), { status: 400, body: { ok: false, error: "bad-request", field: "project" } });
  assert.deepEqual(await r.post("/api/spawn", { project: r.group.id, prompt: "-rf", confirm: true }), { status: 400, body: { ok: false, error: "bad-request", field: "prompt" } });
  assert.deepEqual(await r.post("/api/spawn", { project: r.group.id }), { status: 400, body: { ok: false, error: "needs-confirm" } });
  assert.deepEqual(await r.post("/api/spawn", { project: "g_ffffffff", confirm: true }), { status: 404, body: { ok: false, error: "unknown-project" } });
  const ok = await r.post("/api/spawn", { project: r.group.id, prompt: "Write tests", confirm: true });
  assert.equal(ok.status, 200);
  assert.deepEqual(Object.keys(ok.body).sort(), ["id", "ok", "project", "provider", "sessionId", "spawnId", "target"]);
  assert.deepEqual([ok.body.target, ok.body.provider, ok.body.project], ["obsidian", "claude", { id: r.group.id, label: "G" }]);
  assert.equal(r.host.spawns[0].prompt, "Write tests");
});

test("POST /api/interrupt: 400 bad-id, 404, 409 not-working, 200 {ok, key:esc}", async (t) => {
  const r = await rig(t);
  assert.deepEqual(await r.post("/api/interrupt", { id: "zzz" }), { status: 400, body: { ok: false, error: "bad-id" } });
  assert.deepEqual(await r.post("/api/interrupt", { id: "p:7:7" }), { status: 404, body: { ok: false, error: "unknown-agent" } });
  assert.deepEqual(await r.post("/api/interrupt", { id: "p:0:2" }), { status: 409, body: { ok: false, error: "not-working" } });
  assert.deepEqual(await r.post("/api/interrupt", { id: "p:0:1" }), { status: 200, body: { ok: true, key: "esc" } });
  assert.deepEqual(r.host.keys, [{ termId: "obsidian:1:1", key: "esc" }]);
});

test("peer guard: każda trasa zapisu projektów, spawn i interrupt — agent 403 agent-caller, awaria lsof 403 peer-unknown; nic nie wykonano", async (t) => {
  for (const r of PROJECT_GUARDED_ROUTES) assert.equal(GUARDED_ROUTES.has(r), true, `${r}: identyfikacja od accept`);
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  for (const route of PROJECT_GUARDED_ROUTES) {
    assert.equal(defaultPeerPolicy(route, P("agent"), {}), "agent-caller");
    assert.equal(defaultPeerPolicy(route, P("human"), {}), "allow");
    for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) assert.equal(defaultPeerPolicy(route, P("unknown", reason), {}), "peer-unknown", `${route} ${reason}`);
  }
  const bodies: Record<string, unknown> = {
    "/api/projects/add": { cwd: "/x" }, "/api/projects/remove": { id: "g_00000000" }, "/api/projects/rename": { id: "g_00000000", name: "a" },
    "/api/projects/group": { name: "a", cwd: "/x" }, "/api/projects/assign": { id: "p:0:1", project: null },
    "/api/projects/group/update": { id: "g_00000000", name: "b" },
    "/api/spawn": { project: "g_00000000", confirm: true }, "/api/interrupt": { id: "p:0:1" },
  };
  for (const [peer, error] of [["agent", "agent-caller"], [{ pid: null, kind: "unknown", reason: "lsof-error" }, "peer-unknown"]] as const) {
    const r = await rig(t, peer as PeerInfo | "agent");
    for (const route of PROJECT_GUARDED_ROUTES) {
      const res = await r.post(route, route === "/api/spawn" ? { ...(bodies[route] as object), project: r.group.id } : bodies[route]);
      assert.deepEqual(res, { status: 403, body: { ok: false, error } }, `${route} ${error}`);
    }
    assert.deepEqual(r.host.spawns, []);
    assert.deepEqual(r.host.keys, []);
    assert.equal(r.projects.store.groups().length, 1);
  }
});

test("wzorce torów B i C (src/core/fixtures/api-projects.json, api-spawn.json): klucze = odpowiedzi demona", { skip: !process.env.MC_DAEMON_ROOT && "brak MC_DAEMON_ROOT" }, async (t) => {
  const { readFileSync } = await import("node:fs");
  const dir = join(process.env.MC_DAEMON_ROOT!, "src/core/fixtures");
  const projects = JSON.parse(readFileSync(join(dir, "api-projects.json"), "utf8"));
  const spawn = JSON.parse(readFileSync(join(dir, "api-spawn.json"), "utf8"));
  const r = await rig(t);
  const live = (await r.get("/api/projects")).body;
  assert.deepEqual(Object.keys(projects).filter((k) => k !== "_comment").sort(), Object.keys(live).sort());
  for (const p of projects.projects) assert.deepEqual(Object.keys(p).sort(), Object.keys(live.projects[0]).sort());
  const ok = await r.post("/api/spawn", { ...spawn.request, project: r.group.id });
  assert.deepEqual(Object.keys(spawn.ok.body).sort(), Object.keys(ok.body).sort());
  assert.deepEqual(Object.keys(spawn.okTerminal.body).sort(), Object.keys(ok.body).sort());
});
