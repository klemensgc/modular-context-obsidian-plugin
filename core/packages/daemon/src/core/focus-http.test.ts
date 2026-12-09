/** Runda focus (WP-FOCUS F1): trasy HTTP /api/close, /api/close/undo, /api/watch, /api/alarm/ack, pola /api/agents,
 *  peer guard (agent-caller = 403), akcje planu komendanta (K0-58) i lista zadań z ogona transkryptu (K0-57).
 *  Sygnały i dźwięk to atrapy; żaden prawdziwy proces nie dostaje sygnału. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockAgent, type DockGroup, type DockServerHooks } from "./dock-server";
import { PeerGuard, defaultPeerPolicy, GUARDED_ROUTES, FOCUS_GUARDED_ROUTES, type PeerInfo } from "./peer-guard";
import { FocusController } from "./focus";
import { buildDockAgent } from "./dock-model";
import { Commander, CommanderError, commanderSchema, parseCommanderActions, type CommanderPlannerInput } from "./commander";
import { parseTaskList, parseTranscriptTail } from "./claude-agents";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;
const ID = (n: number) => `c:${SID(n)}`;

function row(n: number, group: DockGroup): DockAgent {
  return { ...buildDockAgent(Date.now(), { id: ID(n), sid: SID(n), tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" }), group };
}

/** Serwer z prawdziwym FocusController i atrapą procesów (pid = 5000 + n, „żyje” w alive). */
async function rig(t: { after(fn: () => void): void }, opts: { peer?: PeerInfo | "human"; commander?: Commander; extra?: Partial<DockServerHooks>; confirmMs?: number } = {}) {
  const st = { rows: [row(1, "done"), row(2, "working"), row(3, "idle")] as DockAgent[], kills: [] as [number, string][], sounds: 0, alive: new Set([5001, 5002, 5003]) };
  const focus = new FocusController({
    rows: () => st.rows,
    confirm: async (a) => { if (opts.confirmMs) await sleep(opts.confirmMs); const pid = 5000 + Number(a.sessionId!.slice(-12)); return st.alive.has(pid) ? { id: a.id, sid: a.sessionId!, pid, startedAt: 1 } : null; },
    recheck: async (x) => st.alive.has(x.pid),
    kill: (pid, sig) => { st.kills.push([pid, sig]); st.alive.delete(pid); },
    play: () => { st.sounds++; },
    soundOn: () => true,
    saveWatched: async () => undefined,
    minTurnMs: () => 0,                                  // bez progu uwagi (UX1 P4) — tury w teście trwają 0 ms
    graceMs: 60, killAfterMs: 40,
  });
  t.after(() => focus.stop());
  const hooks: DockServerHooks = {
    listAgents: () => { focus.observe(st.rows); return st.rows; },
    focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    focusState: () => focus.state(),
    closeAgents: async (ids, confirm) => { const r = await focus.close(ids, { confirm }); return r.closing!; },
    undoClose: (id) => focus.undo(id),
    watchAgent: (id, on) => focus.watch(id, on),
    ackAlarm: (id) => focus.ack(id),
    commanderActions: async (actions) => {
      const results: { kind: "close" | "watch"; id: string; ok: boolean; error?: string }[] = [];
      for (const a of actions) if (a.kind === "watch") { await focus.watch(a.id, a.on); results.push({ kind: "watch", id: a.id, ok: true }); }
      const ids = actions.flatMap((a) => (a.kind === "close" ? a.ids : []));
      const r = ids.length ? await focus.close(ids, { partial: true }) : { closing: null, skipped: [] };
      for (const id of ids) { const s = r.skipped.find((x) => x.id === id); results.push(s ? { kind: "close", id, ok: false, error: s.error } : { kind: "close", id, ok: true }); }
      return { undo: r.closing, results, watched: focus.watched() };
    },
    ...(opts.commander ? { commander: () => opts.commander! } : {}),
    ...opts.extra,
  };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(opts.peer ?? "human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base }, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json().catch(() => null) as any };
  };
  const agents = async () => (await fetch(base + "/api/agents")).json() as Promise<any>;
  return { st, focus, post, agents, base };
}

test("GET /api/agents: watched, alarms, closing na górze; watched (boolean) i tasks per wiersz", async (t) => {
  const { agents, post } = await rig(t);
  let a = await agents();
  assert.deepEqual([a.watched, a.alarms, a.closing], [[], [], []]);
  assert.equal(a.settings.alarmSound, false, "UX1 P3: domyślnie bez dzwonka");
  assert.equal(a.settings.attentionMinTurnMs, 60_000, "UX1 P4: próg uwagi = minuta");
  for (const r of a.agents) { assert.equal(r.watched, false); assert.equal(r.tasks, null); }
  await post("/api/watch", { id: ID(2), on: true });
  a = await agents();
  assert.deepEqual(a.watched, [ID(2)]);
  assert.equal(a.agents.find((r: DockAgent) => r.id === ID(2)).watched, true);
  assert.equal(a.agents.find((r: DockAgent) => r.id === ID(1)).watched, false);
});

test("stary hook bez focus: /api/agents niesie puste listy, nowe trasy → 501", async (t) => {
  const server = await startDockServer(0, { listAgents: () => [row(1, "done")], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false }, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const a = await (await fetch(base + "/api/agents")).json() as any;
  assert.deepEqual([a.watched, a.alarms, a.closing, a.agents[0].watched], [[], [], [], false]);
  for (const [path, body] of [["/api/close", { ids: [ID(1)] }], ["/api/close/undo", { closeId: "00000000-0000-4000-8000-000000000000" }], ["/api/watch", { id: ID(1), on: true }], ["/api/alarm/ack", { id: ID(1) }]] as const) {
    const r = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    assert.equal(r.status, 501, path);
  }
});

test("POST /api/close: 200 {closeId, ids, at}; pracujący bez confirm → 409 needs-confirm; z confirm → 200; nieznany → 404 no-process; walidacja 400", async (t) => {
  const { post, st, agents } = await rig(t);
  for (const bad of [{}, { ids: [] }, { ids: ["x"] }, { ids: [ID(1)], confirm: "yes" }, { ids: Array.from({ length: 65 }, (_, i) => ID(i + 10)) }]) {
    assert.equal((await post("/api/close", bad)).status, 400, JSON.stringify(bad).slice(0, 60));
  }
  const w = await post("/api/close", { ids: [ID(1), ID(2)] });
  assert.equal(w.status, 409);
  assert.deepEqual([w.body.error, w.body.ids], ["needs-confirm", [ID(2)]]);
  const u = await post("/api/close", { ids: [ID(9)] });
  assert.equal(u.status, 404);
  assert.deepEqual([u.body.error, u.body.ids], ["no-process", [ID(9)]]);
  st.alive.delete(5003);
  assert.equal((await post("/api/close", { ids: [ID(3)] })).body.error, "no-process", "bez potwierdzonego PID");
  const ok = await post("/api/close", { ids: [ID(1), ID(2)], confirm: true });
  assert.equal(ok.status, 200);
  assert.match(ok.body.closeId, /^[0-9a-f-]{36}$/);
  assert.deepEqual(ok.body.ids, [ID(1), ID(2)]);
  assert.equal(typeof ok.body.at, "number");
  assert.deepEqual((await agents()).closing, [{ closeId: ok.body.closeId, ids: [ID(1), ID(2)], at: ok.body.at }]);
  assert.deepEqual(st.kills, []);
  await sleep(90);
  assert.deepEqual(st.kills, [[5001, "SIGTERM"], [5002, "SIGTERM"]]);
  assert.deepEqual((await agents()).closing, []);
  const late = await post("/api/close/undo", { closeId: ok.body.closeId });
  assert.deepEqual([late.status, late.body.error], [410, "too-late"]);
});

test("POST /api/close/undo w oknie 5 s: 200 {undone:true}, żadnego sygnału; zły closeId → 400", async (t) => {
  const { post, st } = await rig(t);
  const c = await post("/api/close", { ids: [ID(1)] });
  assert.equal(c.status, 200);
  const u = await post("/api/close/undo", { closeId: c.body.closeId });
  assert.deepEqual([u.status, u.body.undone], [200, true]);
  assert.equal((await post("/api/close/undo", { closeId: "nie-uuid" })).status, 400);
  await sleep(120);
  assert.deepEqual(st.kills, []);
});

test("POST /api/close dwa razy naraz (podwójne kliknięcie): jedno odliczanie, drugie 404; Undo z karty = zero sygnałów", async (t) => {
  const { post, st, agents } = await rig(t, { confirmMs: 15 });
  const [a, b] = await Promise.all([post("/api/close", { ids: [ID(1)] }), post("/api/close", { ids: [ID(1)] })]);
  const ok = [a, b].filter((r) => r.status === 200);
  assert.equal(ok.length, 1, JSON.stringify([a, b]));
  const other = [a, b].find((r) => r !== ok[0])!;
  assert.deepEqual([other.status, other.body.error], [404, "no-process"]);
  assert.equal((await agents()).closing.length, 1, "jedna karta z odliczaniem");
  const u = await post("/api/close/undo", { closeId: ok[0]!.body.closeId });
  assert.deepEqual([u.status, u.body.undone], [200, true]);
  await sleep(150);
  assert.deepEqual(st.kills, []);
  // Po Undo sesję można zamknąć ponownie (rezerwacja zwolniona); odmowa też zwalnia.
  st.alive.delete(5001);
  assert.equal((await post("/api/close", { ids: [ID(1)] })).body.error, "no-process");
  st.alive.add(5001);
  const again = await post("/api/close", { ids: [ID(1)] });
  assert.equal(again.status, 200);
  assert.equal((await post("/api/close/undo", { closeId: again.body.closeId })).body.undone, true);
});

test("POST /api/watch: max 5 (409 limit), nieznany 404, walidacja 400; alarm raz na stan + jeden dźwięk; /api/alarm/ack zdejmuje", async (t) => {
  const { post, st, agents } = await rig(t);
  st.rows = [1, 2, 3, 4, 5, 6].map((n) => row(n, "working"));
  assert.equal((await post("/api/watch", { id: "x", on: true })).status, 400);
  assert.equal((await post("/api/watch", { id: ID(1) })).status, 400);
  assert.equal((await post("/api/watch", { id: ID(9), on: true })).status, 404);
  for (let n = 1; n <= 5; n++) assert.deepEqual((await post("/api/watch", { id: ID(n), on: true })).body.watched.length, n);
  const lim = await post("/api/watch", { id: ID(6), on: true });
  assert.deepEqual([lim.status, lim.body.error], [409, "limit"]);
  st.rows = [row(1, "done"), row(2, "needs"), row(3, "working"), row(4, "working"), row(5, "working"), row(6, "done")];
  let a = await agents();
  assert.deepEqual(a.alarms.map((x: any) => [x.id, x.kind]), [[ID(1), "done"], [ID(2), "needs"]]);
  assert.equal(st.sounds, 1, "dwa alarmy w jednym odczycie = jeden dźwięk");
  a = await agents();
  assert.equal(st.sounds, 1, "ten sam stan nie dzwoni drugi raz");
  assert.equal((await post("/api/alarm/ack", { id: "zły" })).status, 400);
  assert.deepEqual((await post("/api/alarm/ack", { id: ID(1) })).body, { ok: true });
  a = await agents();
  assert.deepEqual(a.alarms.map((x: any) => x.id), [ID(2)]);
  const off = await post("/api/watch", { id: ID(2), on: false });
  assert.equal(off.body.watched.includes(ID(2)), false);
  assert.deepEqual((await agents()).alarms, []);
});

test("peer guard: agent → 403 agent-caller na /api/close, /api/close/undo, /api/watch, /api/alarm/ack; nic nie wykonane", async (t) => {
  const { post, st, focus } = await rig(t, { peer: { pid: 514, kind: "agent", agent: "claude", agentSid: null } });
  for (const [path, body] of [["/api/close", { ids: [ID(1)] }], ["/api/close/undo", { closeId: "00000000-0000-4000-8000-000000000000" }],
    ["/api/watch", { id: ID(1), on: true }], ["/api/alarm/ack", { id: ID(1) }]] as const) {
    const r = await post(path, body);
    assert.deepEqual([r.status, r.body], [403, { ok: false, error: "agent-caller" }], path);
  }
  await sleep(90);
  assert.deepEqual(st.kills, []);
  assert.deepEqual(focus.watched(), []);
});

test("polityka: trasy focus jak decyzje; /api/close i plan z akcjami fail-closed także przy awarii lsof; identyfikacja od accept", () => {
  for (const r of FOCUS_GUARDED_ROUTES) assert.equal(GUARDED_ROUTES.has(r), true, r);
  assert.equal(GUARDED_ROUTES.has("/api/commander/plan"), false, "plan strzeżony leniwie (tylko z akcjami)");
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  for (const route of [...FOCUS_GUARDED_ROUTES, "/api/commander/plan"] as const) {
    assert.equal(defaultPeerPolicy(route, P("agent"), {}), "agent-caller", route);
    assert.equal(defaultPeerPolicy(route, P("human"), {}), "allow", route);
    assert.equal(defaultPeerPolicy(route, P("unknown", "no-match"), {}), "peer-unknown", route);
  }
  for (const reason of ["lsof-error", "timeout"] as const) {
    assert.equal(defaultPeerPolicy("/api/close", P("unknown", reason), {}), "peer-unknown");
    assert.equal(defaultPeerPolicy("/api/commander/plan", P("unknown", reason), {}), "peer-unknown");
    for (const r of ["/api/close/undo", "/api/watch", "/api/alarm/ack"] as const) assert.equal(defaultPeerPolicy(r, P("unknown", reason), {}), "allow", r);
  }
});

// ── Komendant (K0-58) ─────────────────────────────────────────────────────────

function commanderWith(rows: () => DockAgent[], output: unknown, seen: CommanderPlannerInput[] = []) {
  return new Commander({ bin: null, listAgents: rows, deliver: async () => ({ ok: true, message: "sent" }),
    planner: async (input) => { seen.push(input); return output; } });
}

test("komendant: akcje close/watch w planie walidowane (znani agenci, kształt); zła akcja = 502; tryb direct bez akcji", async () => {
  const rows = [row(1, "done"), row(2, "working")];
  assert.deepEqual(parseCommanderActions(undefined, [ID(1)]), []);
  assert.deepEqual(parseCommanderActions([{ kind: "close", ids: [ID(1), ID(1)] }, { kind: "watch", id: ID(2), on: false }], [ID(1), ID(2)]),
    [{ kind: "close", ids: [ID(1)] }, { kind: "watch", id: ID(2), on: false }]);
  for (const bad of [{}, [{ kind: "kill", ids: [ID(1)] }], [{ kind: "close", ids: [] }], [{ kind: "close", ids: [ID(9)] }], [{ kind: "watch", id: ID(1) }], [{ kind: "watch", id: ID(9), on: true }], Array(9).fill({ kind: "watch", id: ID(1), on: true })]) {
    assert.throws(() => parseCommanderActions(bad, [ID(1), ID(2)]), (e: unknown) => e instanceof CommanderError && e.status === 502, JSON.stringify(bad).slice(0, 60));
  }
  const seen: CommanderPlannerInput[] = [];
  const c = commanderWith(() => rows, { reply: "Zamykam skończonego.", deliveries: [], actions: [{ kind: "close", ids: [ID(1)] }] }, seen);
  t_after_close(c);
  const plan = await c.plan({ message: "zamknij skończone" });
  assert.deepEqual(plan.actions, [{ kind: "close", ids: [ID(1)] }]);
  assert.deepEqual(seen[0].agents.map((a) => [a.id, a.group]), [[ID(1), "done"], [ID(2), "working"]], "planer widzi grupy (rozpoznaje „skończone”)");
  const direct = await c.plan({ message: "test", mode: "direct", agentIds: [ID(1)] });
  assert.deepEqual(direct.actions, []);
  const bad = commanderWith(() => rows, { reply: "x", deliveries: [], actions: [{ kind: "close", ids: ["c:obcy-agent-1234"] }] });
  t_after_close(bad);
  await assert.rejects(bad.plan({ message: "zamknij" }), (e: unknown) => e instanceof CommanderError && e.status === 502);
  // Schemat modelu: actions opcjonalne, identyfikatory z wejścia.
  const schema = commanderSchema([ID(1)]) as any;
  assert.deepEqual(schema.required, ["reply", "deliveries"]);
  assert.deepEqual(schema.properties.actions.items.properties.kind.enum, ["close", "watch"]);
  assert.deepEqual(schema.properties.actions.items.properties.id.enum, [ID(1)]);
});
const closers: Commander[] = [];
function t_after_close(c: Commander) { closers.push(c); }
test.after(() => { for (const c of closers) c.close(); });

test("HTTP komendant: akcje wykonane od razu przy planie, odpowiedź niesie undo (closeId); cofnięcie w 5 s działa; wysyłka tekstu bez zmian", async (t) => {
  let rows = [row(1, "done"), row(2, "working"), row(3, "done")];
  const commander = commanderWith(() => rows, { reply: "Zamykam skończone i obserwuję drugiego.", deliveries: [],
    actions: [{ kind: "close", ids: [ID(1), ID(2), ID(3)] }, { kind: "watch", id: ID(2), on: true }] });
  t.after(() => commander.close());
  const { post, st, agents } = await rig(t, { commander });
  st.rows = rows;
  st.alive.delete(5003);
  const r = await post("/api/commander/plan", { message: "zamknij skończone i obserwuj dwójkę" });
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.plan.actions.length, 2);
  assert.match(r.body.undo.closeId, /^[0-9a-f-]{36}$/);
  assert.deepEqual(r.body.undo.ids, [ID(1)], "pracujący i bez PID pominięci");
  assert.deepEqual(r.body.actionResults, [
    { kind: "watch", id: ID(2), ok: true },
    { kind: "close", id: ID(1), ok: true },
    { kind: "close", id: ID(2), ok: false, error: "needs-confirm" },
    { kind: "close", id: ID(3), ok: false, error: "no-process" },
  ]);
  assert.deepEqual(r.body.watched, [ID(2)]);
  assert.deepEqual((await agents()).closing.map((c: any) => c.closeId), [r.body.undo.closeId]);
  assert.equal((await post("/api/close/undo", { closeId: r.body.undo.closeId })).status, 200);
  await sleep(120);
  assert.deepEqual(st.kills, []);
  rows = [row(1, "done")];
});

test("HTTP komendant: agent po drugiej stronie → plan z akcjami 403 i nic nie wykonane; plan bez akcji przechodzi jak dawniej", async (t) => {
  const rows = [row(1, "done")];
  const withActions = commanderWith(() => rows, { reply: "Zamykam.", deliveries: [], actions: [{ kind: "close", ids: [ID(1)] }] });
  t.after(() => withActions.close());
  const a = await rig(t, { commander: withActions, peer: { pid: 514, kind: "agent", agent: "claude", agentSid: null } });
  a.st.rows = rows;
  const r = await a.post("/api/commander/plan", { message: "zamknij skończone" });
  assert.deepEqual([r.status, r.body], [403, { ok: false, error: "agent-caller" }]);
  await sleep(90);
  assert.deepEqual(a.st.kills, []);
  const plain = commanderWith(() => rows, { reply: "Wszystko działa.", deliveries: [] });
  t.after(() => plain.close());
  const b = await rig(t, { commander: plain, peer: { pid: 514, kind: "agent", agent: "claude", agentSid: null } });
  const p = await b.post("/api/commander/plan", { message: "co się dzieje?" });
  assert.equal(p.status, 200);
  assert.deepEqual(p.body.plan.actions, []);
  assert.equal("undo" in p.body, false);
});

// ── Lista zadań (K0-57) ───────────────────────────────────────────────────────

const T0 = Date.parse("2026-11-13T10:00:00.000Z");
const at = (s: number) => new Date(T0 + s * 1000).toISOString();
const use = (s: number, id: string, name: string, input: unknown) => ({ type: "assistant", uuid: `u-${id}`, timestamp: at(s), message: { role: "assistant", content: [{ type: "tool_use", id, name, input }] } });
const result = (s: number, id: string, text: string) => ({ type: "user", uuid: `r-${id}`, timestamp: at(s), message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: text }] } });
const tail = (records: unknown[]) => records.map((r) => JSON.stringify(r)).join("\n");

test("tasks: TodoWrite — najnowsza lista wygrywa; done/total/current; < 2 pozycje = null; pusta = null", () => {
  const todos = (s: string[]) => s.map((st, i) => ({ content: `Krok ${i + 1}`, activeForm: `Robię krok ${i + 1}`, status: st }));
  const info = parseTranscriptTail(tail([
    use(1, "t1", "TodoWrite", { todos: todos(["pending", "pending", "pending"]) }),
    use(2, "t2", "TodoWrite", { todos: todos(["completed", "completed", "in_progress", "pending", "pending"]) }),
  ]), T0 + 3000, { now: T0 + 3000 });
  assert.deepEqual(info.tasks, { done: 2, total: 5, current: "Robię krok 3" });
  assert.equal(parseTranscriptTail(tail([use(1, "t1", "TodoWrite", { todos: todos(["in_progress"]) })]), T0, { now: T0 }).tasks, null);
  assert.equal(parseTranscriptTail(tail([use(1, "t1", "TodoWrite", { todos: todos(["pending", "pending"]) }), use(2, "t2", "TodoWrite", { todos: [] })]), T0, { now: T0 }).tasks, null);
  assert.equal(parseTranscriptTail(tail([use(1, "t1", "Bash", { command: "ls" })]), T0, { now: T0 }).tasks, null);
  assert.deepEqual(parseTranscriptTail(tail([use(1, "t1", "TodoWrite", { todos: todos(["completed", "completed"]) })]), T0, { now: T0 }).tasks, { done: 2, total: 2, current: "" });
});

test("tasks: TaskCreate/TaskUpdate — id z wyniku „Task #N”, statusy i deleted; update nieznanego zadania = lista sprzed ogona → null; flaga taskTools", () => {
  const records = [
    use(1, "c1", "TaskCreate", { subject: "Zbadaj kod", activeForm: "Badam kod" }), result(1, "c1", "Task #1 created successfully: Zbadaj kod"),
    use(2, "c2", "TaskCreate", { subject: "Napisz testy", activeForm: "Piszę testy" }), result(2, "c2", "Task #2 created successfully: Napisz testy"),
    use(3, "c3", "TaskCreate", { subject: "Zbuduj" }), result(3, "c3", "Task #3 created successfully: Zbuduj"),
    use(4, "u1", "TaskUpdate", { taskId: "1", status: "completed" }),
    use(5, "u2", "TaskUpdate", { taskId: "2", status: "in_progress" }),
  ];
  assert.deepEqual(parseTranscriptTail(tail(records), T0, { now: T0 + 9000 }).tasks, { done: 1, total: 3, current: "Piszę testy" });
  assert.equal(parseTranscriptTail(tail(records), T0, { now: T0 + 9000, taskTools: false }).tasks, null, "flaga wyłącza parser Task*");
  const deleted = [...records, use(6, "u3", "TaskUpdate", { taskId: "3", status: "deleted" })];
  assert.deepEqual(parseTranscriptTail(tail(deleted), T0, { now: T0 + 9000 }).tasks, { done: 1, total: 2, current: "Piszę testy" });
  const orphan = [...records, use(6, "u4", "TaskUpdate", { taskId: "7", status: "completed" })];
  assert.equal(parseTranscriptTail(tail(orphan), T0, { now: T0 + 9000 }).tasks, null, "lista zaczęta przed ogonem: nic zamiast złej liczby");
  // Bez wyników (ogon uciął) numeracja kolejna od 1.
  assert.deepEqual(parseTaskList([use(1, "a", "TaskCreate", { subject: "A" }), use(2, "b", "TaskCreate", { subject: "B" }), use(3, "c", "TaskUpdate", { taskId: "2", status: "completed" })]),
    { done: 1, total: 2, current: "" });
  // Nowsza lista TodoWrite wygrywa z wcześniejszymi Task*.
  const mixed = [...records, use(9, "t9", "TodoWrite", { todos: [{ content: "X", status: "completed" }, { content: "Y", status: "in_progress" }] })];
  assert.deepEqual(parseTranscriptTail(tail(mixed), T0, { now: T0 + 9000 }).tasks, { done: 1, total: 2, current: "Y" });
});

test("tasks trafiają do wiersza tablicy (buildDockAgent) jako kopia; brak listy = null", () => {
  const tr = parseTranscriptTail(tail([use(1, "t1", "TodoWrite", { todos: [{ content: "A", status: "completed" }, { content: "B", status: "pending" }, { content: "C", status: "pending" }] })]), T0, { now: T0 });
  const a = buildDockAgent(T0, { id: ID(1), sid: SID(1), tr, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  assert.deepEqual(a.tasks, { done: 1, total: 3, current: "" });
  assert.notEqual(a.tasks, tr.tasks);
  assert.equal(buildDockAgent(T0, { id: ID(2), sid: SID(2), tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" }).tasks, null);
});
