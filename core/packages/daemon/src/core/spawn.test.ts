/** Runda nocna (WP-NOC K.5, K.6; K0-62, K0-67): POST /api/spawn w DockCore — walidacja wejścia, limit 3/min i
 *  20/h, trasowanie (hostId → pierwszy host z caps spawn → Terminal.app → 409 no-host), stary host bez caps,
 *  dostawcy, sessionId i przypisanie, polecenie Terminal.app bez trybu auto, cytowanie, audyt bez treści.
 *  Wyłącznie atrapy: FakeHost z caps, atrapa Terminal.app, ścieżki binarek nieuruchamiane. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, rmSync } from "node:fs";
import { join } from "node:path";
import { ProjectError } from "./agent-projects";
import { parseSpawnRequest, SpawnRateLimiter } from "./spawn";
import { spawnCommand, shq } from "../terminal-app";
import { HostRegistry } from "../hosts";
import { CapsHost, spawnRig } from "../testing/caps-host";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

test("parseSpawnRequest: pola → 400 bad-request+field, potem needs-confirm; normalizacja promptu", () => {
  const ok = { project: "g_0123abcd", confirm: true };
  const field = (o: Record<string, unknown>) => { const r = parseSpawnRequest(o); return r.ok ? null : "field" in r.body ? r.body.field : r.body.error; };
  assert.equal(field({ ...ok, project: "x" }), "project");
  assert.equal(field({ ...ok, prompt: "a\u0007b" }), "prompt", "znak sterujący");
  assert.equal(field({ ...ok, prompt: "a\tb" }), "prompt", "tabulator w środku");
  assert.equal(field({ ...ok, prompt: "a\u202eb" }), "prompt", "znak kierunku");
  assert.equal(field({ ...ok, prompt: "  -rf" }), "prompt", "„-” na początku po trim");
  assert.equal(field({ ...ok, prompt: "x".repeat(2001) }), "prompt");
  assert.equal(field({ ...ok, prompt: 5 }), "prompt");
  assert.equal(field({ ...ok, provider: "gpt" }), "provider");
  assert.equal(field({ ...ok, name: "x".repeat(49) }), "name");
  assert.equal(field({ ...ok, target: "iterm" }), "target");
  assert.equal(field({ ...ok, hostId: "a b" }), "hostId");
  assert.equal(field({ project: "g_0123abcd" }), "needs-confirm");
  assert.equal(field({ project: "g_0123abcd", confirm: "yes" }), "needs-confirm");
  const r = parseSpawnRequest({ ...ok, prompt: " line1\r\nline2\nline3 ", name: " N " });
  assert.ok(r.ok);
  if (r.ok) assert.deepEqual(r.req, { project: "g_0123abcd", prompt: "line1 line2 line3", provider: "claude", name: "N", target: "auto", hostId: null });
  const long = parseSpawnRequest({ ...ok, prompt: "ą".repeat(2000) + "\n" });
  assert.ok(long.ok, "limit liczony w punktach kodowych po normalizacji");
  const empty = parseSpawnRequest({ ...ok, prompt: "  \n " });
  assert.ok(empty.ok && empty.req.prompt === null);
});

test("limit przesuwny: 3/min i 20/h z retryAfterMs; remaining = min z dwóch okien", () => {
  let now = 0;
  const lim = new SpawnRateLimiter(() => now);
  assert.equal(lim.remaining(), 3);
  for (let i = 0; i < 3; i++) { assert.equal(lim.retryAfterMs(), 0); lim.take(); now += 1000; }
  assert.equal(lim.remaining(), 0);
  assert.equal(lim.retryAfterMs(), 57_000, "pierwsze uruchomienie wypada z minuty po 60 s");
  now = 61_000;
  assert.equal(lim.remaining(), 2, "dwa pierwsze wypadły z okna minuty");
  for (let i = 0; i < 17; i++) { now += 61_000; while (lim.retryAfterMs() > 0) now += 1000; lim.take(); }
  assert.equal(lim.remaining(), 0, "20 w godzinie");
  const wait = lim.retryAfterMs();
  assert.ok(wait > 60_000 && wait <= 3600_000, `czeka na okno godzinowe (${wait})`);
});

test("spawnCommand: claude --session-id [-n] 'prompt', codex 'prompt'; cytowanie; nigdy tryb auto; null dla złych wejść", () => {
  const sid = "8c1e0000-1111-4222-8333-000000000001";
  const hostile = "it's $HOME `id`; rm -rf ~ & zażółć";
  const cmd = spawnCommand("/Users/u/My Proj's", "/opt/c/claude", "claude", sid, hostile, "Nazwa ł");
  assert.equal(cmd, `cd '/Users/u/My Proj'\\''s' && '/opt/c/claude' --session-id ${sid} -n 'Nazwa ł' ${shq(hostile)}`);
  assert.equal(spawnCommand("/u/p", "/opt/c/codex", "codex", null, "go", null), "cd '/u/p' && '/opt/c/codex' 'go'");
  assert.equal(spawnCommand("/u/p", "/opt/c/claude", "claude", sid, null, null), `cd '/u/p' && '/opt/c/claude' --session-id ${sid}`);
  for (const c of [cmd!, spawnCommand("/u/p", "/opt/c/codex", "codex", null, "go", null)!]) {
    assert.doesNotMatch(c, /dangerously-skip-permissions|--full-auto|--yolo/);
  }
  assert.equal(spawnCommand("rel", "/b", "claude", sid, null, null), null);
  assert.equal(spawnCommand("/u", "/b", "claude", "nie-uuid", null, null), null);
  assert.equal(spawnCommand("/u", "/b", "claude", sid, "a\nb", null), null);
  assert.equal(spawnCommand("/u", "/b", "claude", sid, "-x", null), null);
  assert.equal(spawnCommand("/u", "/b", "claude", sid, null, "-n"), null);
});

test("spawn: host z caps spawn → target obsidian, id wiersza, sessionId = UUID, przypisanie sesji do projektu, pola hosta", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn", "keys"]);
  const r = await spawnRig(t, { host });
  const out = await r.spawn({ name: "Docs" });
  assert.equal(out.target, "obsidian");
  assert.equal(out.id, "p:0:9");
  assert.match(out.sessionId!, UUID);
  assert.match(out.spawnId, /^s_[0-9a-f]{8}$/);
  assert.deepEqual(out.project, { id: r.group.id, label: "G" });
  assert.equal(host.spawns.length, 1);
  assert.deepEqual(host.spawns[0], { spawnId: out.spawnId, cwd: join(r.H, "proj/x"), provider: "claude", sessionId: out.sessionId, prompt: "Fix the README", name: "Docs", projectId: r.group.id });
  assert.equal(r.projects.store.assignment(out.sessionId)?.project, r.group.id, "sesja claude od razu w projekcie");
  assert.deepEqual(r.core.spawnCaps!().hosts, [{ hostId: "obsidian:1:aaa", label: "Obsidian" }]);
});

test("spawn: nieudany zapis przypisania po otwarciu terminala — spawn kończy się sukcesem, wpis spawn.assign-failed", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await spawnRig(t, { host });
  const dock = join(r.H, "dock");
  chmodSync(dock, 0o500);
  let out: Awaited<ReturnType<typeof r.spawn>>;
  try { out = await r.spawn(); } finally { chmodSync(dock, 0o700); }
  assert.equal(out.ok, true);
  assert.equal(out.target, "obsidian");
  assert.equal(host.spawns.length, 1, "jeden terminal");
  const e = r.logs.find(([ev]) => ev === "spawn.assign-failed");
  assert.ok(e, "błąd przypisania w logu");
  assert.deepEqual(Object.keys(e![1]!).sort(), ["projectId", "spawnId"]);
  assert.ok(r.logs.some(([ev]) => ev === "spawn.start"));
});

test("spawn: audyt spawn.start bez treści promptu i bez ścieżek", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await spawnRig(t, { host });
  await r.spawn({ prompt: "TAJNE zadanie" });
  const e = r.logs.find(([ev]) => ev === "spawn.start");
  assert.ok(e);
  assert.deepEqual(Object.keys(e![1]!).sort(), ["peer", "projectId", "promptLen", "provider", "spawnId", "target"]);
  assert.equal(e![1]!.promptLen, 13);
  const all = JSON.stringify(r.logs);
  assert.doesNotMatch(all, /TAJNE/);
  assert.ok(!all.includes(r.H), "bez ścieżek");
});

test("spawn: walidacja projektu — nieznany 404; katalog znika → 400 bad-path; codex niedostępny → 409 provider-unavailable", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await spawnRig(t, { host });
  await r.fail(r.spawn({ project: "g_ffffffff" }), 404, "unknown-project");
  await r.fail(r.spawn({ provider: "codex" }), 409, "provider-unavailable");
  rmSync(join(r.H, "proj/x"), { recursive: true });
  await r.fail(r.spawn(), 400, "bad-path");
  assert.equal(host.spawns.length, 0);
});

test("spawn: trasowanie hostId → pierwszy host z caps (kolejność slotów) → Terminal.app → 409 no-host; stary host bez caps pomijany", async (t) => {
  const reg = new HostRegistry();
  const old = new CapsHost("obsidian:1:old", undefined);
  const a = new CapsHost("obsidian:2:aaa", ["spawn"]);
  const b = new CapsHost("obsidian:3:bbb", ["spawn", "keys"]);
  reg.add(old); reg.add(a); reg.add(b);
  const r = await spawnRig(t, { host: reg, terminal: true });
  assert.deepEqual(r.core.spawnCaps!().hosts, [{ hostId: "obsidian:2:aaa", label: "Obsidian #2" }, { hostId: "obsidian:3:bbb", label: "Obsidian #3" }]);
  const first = await r.spawn();
  assert.equal(a.spawns.length, 1, "pierwszy host z caps spawn");
  assert.equal(first.id, `p:${100}:9`, "view.index przesunięty o slot");
  r.tick(61_000);
  await r.spawn({ hostId: "obsidian:3:bbb" });
  assert.equal(b.spawns.length, 1, "preferowany hostId");
  r.tick(61_000);
  await r.spawn({ hostId: "obsidian:1:old" });
  assert.equal(old.spawns.length, 0, "stary host bez caps nie dostaje spawn");
  assert.equal(a.spawns.length, 2);
  r.tick(61_000);
  const viaTerm = await r.spawn({ target: "terminal", prompt: "it's done", name: "N" });
  assert.equal(viaTerm.target, "terminal");
  assert.equal(viaTerm.id, `c:${viaTerm.sessionId}`);
  assert.equal(r.term.opened.length, 1);
  assert.equal(r.term.opened[0], `cd '${join(r.H, "proj/x")}' && '/opt/fake/claude' --session-id ${viaTerm.sessionId} -n 'N' 'it'\\''s done'`);
  assert.doesNotMatch(r.term.opened[0], /dangerously-skip-permissions|--full-auto/);
});

test("spawn: bez hostów — Terminal.app (codex bez sessionId), bez Terminal.app → 409 no-host; target obsidian bez hosta → 409", async (t) => {
  const r = await spawnRig(t, { terminal: true, codex: true });
  const c = await r.spawn({ provider: "codex" });
  assert.deepEqual([c.target, c.sessionId, c.id], ["terminal", null, null]);
  assert.equal(r.term.opened[0], `cd '${join(r.H, "proj/x")}' && '/opt/fake/codex' 'Fix the README'`);
  await r.fail(r.spawn({ target: "obsidian" }), 409, "no-host");
  r.term.result = { ok: false, error: "tcc" };
  r.tick(61_000);
  await r.fail(r.spawn(), 502, "host-error");
  const none = await spawnRig(t, {});
  await none.fail(none.spawn(), 409, "no-host");
  assert.equal(none.core.spawnCaps!().available, false);
});

test("spawn: odmowa hosta 409 → 409 limit; wyjątek hosta → 502 host-error z naszym tekstem; limit 3/min → 429 z retryAfterMs", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await spawnRig(t, { host });
  host.spawnResult = { ok: false, status: 409, error: "Too many sessions" };
  await r.fail(r.spawn(), 409, "limit");
  host.spawnResult = { ok: false, status: 500, error: "no view /secret" };
  await assert.rejects(r.spawn(), (e: unknown) => e instanceof ProjectError && e.status === 502 && !String(e.body.message).includes("secret"));
  host.throwOnSpawn = true;
  r.tick(61_000);
  await assert.rejects(r.spawn(), (e: unknown) => e instanceof ProjectError && e.status === 502 && e.body.error === "host-error"
    && typeof e.body.message === "string" && e.body.message.length <= 200 && !e.body.message.includes("secret"));
  host.throwOnSpawn = false;
  host.spawnResult = { ok: true, termId: "obsidian:1:9", view: { index: 0 }, slot: { termNo: 9, index: 1 } };
  r.tick(61_000);
  await r.spawn(); await r.spawn(); await r.spawn();
  assert.equal(r.core.spawnCaps!().rate.remaining, 0);
  await assert.rejects(r.spawn(), (e: unknown) => e instanceof ProjectError && e.status === 429 && e.body.error === "rate-limit"
    && typeof e.body.retryAfterMs === "number" && e.body.retryAfterMs > 0 && e.body.retryAfterMs <= 60_000);
});

test("spawnCaps: dostawcy z binarek, cele z hostów i Terminal.app, maxPromptChars, rate", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await spawnRig(t, { host, terminal: true, codex: true });
  assert.deepEqual(r.core.spawnCaps!(), { available: true, providers: ["claude", "codex"], targets: ["obsidian", "terminal"],
    hosts: [{ hostId: "obsidian:1:aaa", label: "Obsidian" }], maxPromptChars: 2000, rate: { perMinute: 3, perHour: 20, remaining: 3 } });
  const bare = await spawnRig(t, { claude: false, host: new CapsHost("obsidian:1:bbb", ["keys"]) });
  assert.deepEqual(bare.core.spawnCaps!().providers, []);
  assert.deepEqual(bare.core.spawnCaps!().targets, []);
  assert.equal(bare.core.spawnCaps!().available, false);
});
