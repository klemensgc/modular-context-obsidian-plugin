/** Karta agenta w usłudze: `DockCore.agentCard` (stany czytania: świeża, nieaktualna, czyta, brak danych, limit, sekret,
 *  Codex; odświeżenie na żądanie) i trasa `POST /api/glauka/card` (tylko pewny człowiek, zły kształt = 400, brak = 501).
 *  Atrapy źródeł z fixture'ów, karty w katalogu tymczasowym, zero `claude -p` i zero odczytu ~/.claude. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, chmodSync, existsSync, mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CardStore, cardId, emptyCard } from "./core/agent-card";
import type { JudgeRefresh } from "./core/judge";
import { startDockServer, type DockServerHooks } from "./core/dock-server";
import { PeerGuard } from "./core/peer-guard";
import { coreFromFixture, scenarios } from "./testing/fixtures";
import { rmTempWhenQuiet } from "./testing/rm-temp";
import type { DockCoreDeps } from "./dock-core";

function stubJudge(cards: CardStore) {
  const st = { reading: new Set<string>(), limit: null as null | { until: number; scope: "hour" | "day" | "session" }, refreshed: [] as JudgeRefresh[] };
  const judge = {
    dir: "/nonexistent/judge", cards,
    get: () => null, want: () => undefined, stop: () => undefined,
    stats: () => ({ queued: 0, running: 0, callsLastHour: 0, capPerHour: 60, lastAt: null }),
    isJudging: (sid: string) => st.reading.has(sid),
    readInfo: (sid: string) => ({ reading: st.reading.has(sid), limitUntil: st.limit?.until ?? null, limit: st.limit?.scope ?? null }),
    refresh: (r: JudgeRefresh) => { st.refreshed.push(r); st.reading.add(r.sid); return true; },
  };
  return { judge, st };
}

/** Ścieżki projektu w fixturze podmienione (np. na projekt prywatny). */
function withCwd<T>(x: T, from: string, to: string): T {
  if (typeof x === "string") return (x === from ? to : x) as T;
  if (Array.isArray(x)) return x.map((v) => withCwd(v, from, to)) as T;
  if (x && typeof x === "object" && Object.getPrototypeOf(x) === Object.prototype) {
    return Object.fromEntries(Object.entries(x).map(([k, v]) => [k, withCwd(v, from, to)])) as T;
  }
  return x;
}

async function setup(t: { after(fn: () => void): void }, cwd?: string) {
  const dir = mkdtempSync(join(tmpdir(), "mc-core-card-"));
  const fx = cwd ? withCwd(scenarios()[0], "/Users/x/projects/app", cwd) : scenarios()[0];
  const cards = new CardStore(join(dir, "cards"));
  const { judge, st } = stubJudge(cards);
  const file = join(dir, "session.jsonl");
  writeFileSync(file, "");
  const { core, registry } = await coreFromFixture(fx, { judgeFactory: () => judge, transcriptFile: () => file });
  t.after(async () => { core.stop(); registry.stop(); await rmTempWhenQuiet(dir); });
  // Wiersz „done” z pierwszego scenariusza: terminal 3, sesja C.
  const row = core.listAgents().find((a) => a.group === "done" && a.sessionId)!;
  const sid = row.sessionId!;
  const sig = String(Math.round(fx.transcripts[sid]!.mtime));
  return { core, cards, st, row, sid, sig, file };
}

test("agentCard: brak karty, świeża, nieaktualna z liczbą tur, czyta, limit z godziną, sekret; nieznany wiersz = 404", async (t) => {
  const s = await setup(t);
  const get = async () => (await s.core.agentCard(s.row.id, "get")).body.card as Record<string, any>;
  assert.equal((await s.core.agentCard("p:9:9", "get")).status, 404);
  assert.equal((await get()).state, "none");
  const c = { ...emptyCard(cardId("claude", s.sid)), rev: 1, sig: s.sig, at: 1, topic: "Dock tests", now: "Tests pass.", nudge: "yes",
    cursor: { ino: 1, offset: 0 } };
  await s.cards.put(c);
  let v = await get();
  assert.equal(v.state, "fresh");
  assert.equal(v.card.topic, "Dock tests");
  assert.equal(v.card.cursor, undefined, "kursor zostaje w usłudze");
  assert.equal(v.card.nudge, undefined, "odpowiedź za człowieka nie trafia do widoku");
  await s.cards.put({ ...c, sig: "older" });
  v = await get();
  assert.equal(v.state, "stale");
  assert.equal(v.behind, 1);
  s.st.reading.add(s.sid);
  assert.equal((await get()).state, "reading");
  s.st.reading.clear();
  s.st.limit = { until: 1_900_000_000_000, scope: "hour" };
  v = await get();
  assert.equal(v.state, "limit"); assert.equal(v.resumesAt, 1_900_000_000_000); assert.equal(v.limit, "hour");
  await s.cards.put({ ...c, facts: "secret", topic: "x" });
  v = await get();
  assert.equal(v.state, "secret");
  assert.equal(v.card.topic, "", "karta z samych faktów bez pól modelu");
});

test("agentCard: projekt prywatny przed pierwszą kartą = „private” z samych faktów; czytanie na żądanie 403 bez sędziego", async (t) => {
  const s = await setup(t, "/Users/x/finance/budget");
  assert.equal(s.row.cwd, "/Users/x/finance/budget");
  const get = async () => (await s.core.agentCard(s.row.id, "get")).body.card as Record<string, any>;
  let v = await get();
  assert.equal(v.state, "private", "nie „none” z `read now`");
  assert.equal(v.card.facts, "private");
  assert.equal(v.card.project, "budget");
  assert.equal(v.card.topic, "");
  const r = await s.core.agentCard(s.row.id, "refresh");
  assert.equal(r.status, 403);
  assert.equal(r.body.error, "private-project");
  assert.equal(s.st.refreshed.length, 0, "sędzia nie dostaje prośby");
  // Karta zapisana bez znacznika faktów (np. sprzed rozpoznania projektu): widok i tak bez pól modelu.
  await s.cards.put({ ...emptyCard(cardId("claude", s.sid)), rev: 1, sig: s.sig, at: 1, topic: "Budget for March", now: "Summing rows", project: "budget" });
  v = await get();
  assert.equal(v.state, "private");
  assert.equal(v.card.topic, "");
  assert.equal(v.card.now, "");
  s.st.reading.add(s.sid);
  assert.equal((await get()).state, "private", "czytanie w toku nie zdejmuje stanu prywatnego");
});

test("agentCard refresh: czytanie na żądanie z flagą onDemand i stan „reading”", async (t) => {
  const s = await setup(t);
  const r = await s.core.agentCard(s.row.id, "refresh");
  assert.equal(r.status, 200);
  assert.equal((r.body.card as any).state, "reading");
  assert.equal(s.st.refreshed.length, 1);
  assert.equal(s.st.refreshed[0].onDemand, true);
  assert.equal(s.st.refreshed[0].sid, s.sid);
  assert.equal(s.st.refreshed[0].sig, s.sig);
});

test("agentCard: „reading” z liczbą nowych tur; liczenie tur z pamięcią — niezmieniony plik nie jest czytany ponownie", async (t) => {
  const s = await setup(t);
  const line = (uuid: string, text: string) => JSON.stringify({ type: "user", uuid, timestamp: "2030-01-15T10:00:00.000Z", message: { role: "user", content: text } }) + "\n";
  writeFileSync(s.file, line("u1", "Run the dock tests"));
  const cursor = { ino: Number(statSync(s.file).ino), offset: statSync(s.file).size };
  appendFileSync(s.file, line("u2", "Now the parity test") + line("u3", "And the card test"));
  const c = { ...emptyCard(cardId("claude", s.sid)), rev: 1, sig: "older", at: 1, topic: "Dock tests", cursor };
  await s.cards.put(c);
  const get = async () => (await s.core.agentCard(s.row.id, "get")).body.card as Record<string, any>;
  const cache = (s.core as unknown as { behindCache: { reads: number } }).behindCache;
  let v = await get();
  assert.equal(v.state, "stale");
  assert.equal(v.behind, 2);
  const reads = cache.reads;
  for (let i = 0; i < 5; i++) assert.equal((await get()).behind, 2);
  assert.equal(cache.reads, reads, "plik bez zmian: bez ponownego czytania");
  s.st.reading.add(s.sid);
  v = await get();
  assert.equal(v.state, "reading");
  assert.equal(v.behind, 2, "reading 2 new turns…");
  assert.equal(cache.reads, reads);
  appendFileSync(s.file, line("u4", "One more"));
  assert.equal((await get()).behind, 3);
  assert.equal(cache.reads, reads + 1, "zmieniony plik: jedno czytanie");
  // Czytanie bez nowych tur: samo „reading…”.
  await s.cards.put({ ...c, cursor: { ino: cursor.ino, offset: statSync(s.file).size } });
  assert.equal((await get()).behind, 0);
});

test("POST /api/glauka/card: człowiek 200; agent 403 agent-caller; nieustalony 403; zły op 400; bez kart 501", async () => {
  const calls: [string, string][] = [];
  const hooks = (card: boolean): DockServerHooks => ({ listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    ...(card ? { agentCard: async (id: string, op: "get" | "refresh") => { calls.push([id, op]); return { status: 200, body: { ok: true, card: { id: "w_00000000", state: "none" } } }; } } : {}) });
  for (const [guard, status, err] of [
    [PeerGuard.fixed("human"), 200, null],
    [PeerGuard.fixed("agent"), 403, "agent-caller"],
    [PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" } as never), 403, "peer-unknown"],
  ] as const) {
    const server = await startDockServer(0, hooks(true), { peerGuard: guard });
    try {
      const base = `http://127.0.0.1:${server.port}`;
      const post = async (body: unknown) => { const r = await fetch(base + "/api/glauka/card", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
      const r = await post({ id: "p:0:1", op: "get" });
      assert.equal(r.status, status, String(err));
      if (err) assert.equal(r.j.error, err);
      if (status === 200) {
        assert.equal((await post({ id: "p:0:1", op: "delete" })).status, 400);
        assert.equal((await post({ op: "get" })).status, 400);
        const caps = await (await fetch(base + "/api/capabilities")).json() as any;
        assert.equal(caps.agentCard, 1);
      }
    } finally { server.close(); }
  }
  assert.deepEqual(calls, [["p:0:1", "get"]], "agent i nieustalony klient nie dochodzą do karty");
  const server = await startDockServer(0, hooks(false), { peerGuard: PeerGuard.fixed("human") });
  try {
    const r = await fetch(`http://127.0.0.1:${server.port}/api/glauka/card`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: "x" }) });
    assert.equal(r.status, 501);
    const caps = await (await fetch(`http://127.0.0.1:${server.port}/api/capabilities`)).json() as any;
    assert.equal(caps.agentCard, undefined);
  } finally { server.close(); }
});

test("czytanie agentów w usłudze idzie przez wspólny licznik Glauki: po jednym czytaniu calls.json ma kategorię card", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mc-core-card-calls-"));
  // Atrapa CLI: zapisuje, że ją wywołano, i oddaje nagrany wynik; prawdziwy claude nie startuje.
  const bin = join(dir, "claude");
  writeFileSync(bin, ["#!/bin/sh", 'cat > /dev/null', `echo x >> "${join(dir, "runs.txt")}"`, `cat "${join(dir, "out.json")}"`, ""].join("\n"));
  chmodSync(bin, 0o755);
  writeFileSync(join(dir, "out.json"), JSON.stringify({ structured_output: { kind: "done_claimed", topic: "Dock tests", goal: "Run the dock tests",
    done: ["Tests ran"], now: "Says the tests pass.", wants: "", nudge: "" } }));
  const file = join(dir, "session.jsonl");
  writeFileSync(file, JSON.stringify({ type: "user", uuid: "u1", timestamp: "2030-01-15T10:00:00.000Z", message: { role: "user", content: "Run the dock tests" } }) + "\n");
  const fx = scenarios()[0];
  const over: Partial<DockCoreDeps> = {
    commanderFactory: undefined, judgeFactory: undefined, claudeBin: bin, judgeCacheFile: join(dir, "dock-judge.json"),
    journalDir: join(dir, "journal"), judgeDir: join(dir, "judge"), transcriptFile: () => file,
  };
  const { core, registry } = await coreFromFixture(fx, over);
  t.after(async () => { core.stop(); registry.stop(); await rmTempWhenQuiet(dir); });
  assert.ok(core.commander()?.glaukaFiles?.(), "prawdziwy Commander z plikami Glauki");
  const row = core.listAgents().find((a) => a.group === "done" && a.sessionId)!;
  const r = await core.agentCard(row.id, "refresh");
  assert.equal(r.status, 200);
  const callsFile = join(dir, "autopilot", "calls.json");
  const end = Date.now() + 20_000;
  let card = 0;
  while (Date.now() < end) {
    try {
      const j = JSON.parse(readFileSync(callsFile, "utf8"));
      card = Object.values(j.hours ?? {}).reduce((n: number, b: any) => n + (b?.card ?? 0), 0);
    } catch { /* jeszcze nie ma */ }
    if (card >= 1 && existsSync(join(dir, "runs.txt"))) break;
    await new Promise((res) => setTimeout(res, 20));
  }
  assert.ok(card >= 1, "czytanie zapisane we wspólnym liczniku (kategoria card)");
  assert.ok(existsSync(join(dir, "runs.txt")), "atrapa wywołana");
  const runs = readFileSync(join(dir, "runs.txt"), "utf8").trim().split("\n").length;
  const j = JSON.parse(readFileSync(callsFile, "utf8"));
  const counted = Object.values(j.hours ?? {}).reduce((n: number, b: any) => n + (b?.card ?? 0) + (b?.light ?? 0), 0);
  assert.ok(counted >= runs, "każde wywołanie atrapy policzone");
});
