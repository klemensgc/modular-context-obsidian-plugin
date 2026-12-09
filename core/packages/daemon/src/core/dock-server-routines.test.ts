/** WP1-E11 (spec D2 v2 R-d2, §6, §7.1, §10.1 `dock-server-routines.test.ts`; K0-17a, K0-22d, K0-25a, K0-26d):
 *  trasy `POST /api/routines/*` na prawdziwej fasadzie `RoutineService` (WP1-E10) z atrapami `tasks` i rejestru
 *  projektów D1 — 501 bez usługi i poza trybem demona (R20), CSRF, walidacja 400, peer guard fail-closed (agent
 *  i każda klasa `unknown`, także `lsof-error`/`timeout`) z guardem tylko na trasach strzeżonych, `stale`,
 *  W9 (g) (dwa okna), `project-not-registered` z `root`, `run` na atrapie `tasks` (kody D1 v2 §7.4 z atrapy →
 *  odpowiedź wg K0-25a), `source`/`routineId` z HTTP bez wpływu na zadanie, `httpTaskSource` dla trasy zadań D7,
 *  `routines` w `/api/agents`, `/api/capabilities` i `/api/health` bez szablonów i tytułów, te same liczby (W12).
 *  Atrapy guarda (`PeerGuard` z `identify`) — żadnego lsof, żadnego `claude`, katalogi w tmp. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, realpath, rm } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  httpTaskSource, ROUTINE_OPS, routineRunError, startDockServer, TASKS_UNAVAILABLE_REASONS,
  type DockRoutines, type DockServerHooks,
} from "./dock-server";
import { defaultCommanderCapabilities } from "./commander";
import { GUARDED_ROUTES, PeerGuard, ROUTINE_GUARDED_ROUTES, type PeerInfo, type PeerUnknownReason } from "./peer-guard";
import { RoutineError, RoutineService, type RoutineServiceOptions, type RoutineTaskStart, type RoutineTasks } from "./routines";
import type { LocalClock } from "./routine-schedule";
import { baseFixture, coreFromFixture } from "../testing/fixtures";

/** 26.10.2026 08:00 UTC (zegar lokalny usługi = UTC). */
const T0 = Date.UTC(2026, 9, 26, 8, 0, 0);
const SID = "aaaaaaaa-1111-4222-8333-000000000001";
const PID = "p_0123abcd";
const TITLE = "Tajny tytuł rutyny Q7";
const TEMPLATE = "Zrób tajny szablon XK9 dla {{klient}}";
const P_TITLE = "Propozycja tytuł ZW4";
const P_TEMPLATE = "Zrób tajną propozycję szablonu PL8 w Acme";
const CID = "client_ABCDEFGH1234";

const UTC: LocalClock = {
  dateOf(ms) { const t = new Date(ms); return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }; },
  at(date, h, mi) { return Date.UTC(date.y, date.m - 1, date.d, h, mi, 0, 0); },
};

const HUMAN: PeerInfo = { pid: 4242, kind: "human" };
const AGENT: PeerInfo = { pid: 514, kind: "agent", agent: "claude", agentSid: null };
const unknown = (reason: PeerUnknownReason): PeerInfo => ({ pid: null, kind: "unknown", reason });
const UNKNOWN_REASONS: PeerUnknownReason[] = ["lsof-error", "timeout", "no-match", "no-chain", "closed"];

/** Atrapa `TaskRunner.start` D1 (K0-28a): zapisuje wywołania, wynik z `next`. */
class FakeTasks implements RoutineTasks {
  calls: RoutineTaskStart[] = [];
  next: (i: RoutineTaskStart) => Promise<{ duplicate: boolean; task: { id: string; sid: string | null } }> =
    async () => ({ duplicate: false, task: { id: "t_00001234", sid: SID } });
  active = new Set<string>();
  start(i: RoutineTaskStart) { this.calls.push(i); return this.next(i); }
  activeByRoutine(id: string) { return this.active.has(id); }
  owns() { return false; }
}

/** Błąd `tasks.start` w kształcie D1 (`status` + kod). */
const d1Error = (status: number, code: string, key: "code" | "error" = "code") => Object.assign(new Error(code), { status, [key]: code });

interface Env {
  dir: string;
  proj: string;
  svc: RoutineService;
  tasks: FakeTasks;
  clock: { now: number };
  state: { enabled: boolean; known: boolean; withTasks: boolean; claude: string | null };
}

async function makeEnv(t: test.TestContext, over: Partial<RoutineServiceOptions> = {}, opts: { start?: boolean } = {}): Promise<Env> {
  const dir = await realpath(await mkdtemp(join(tmpdir(), "mc-routes-")));
  const home = join(dir, "home");
  const proj = join(home, "proj");
  await mkdir(join(proj, ".git"), { recursive: true });
  const tasks = new FakeTasks();
  const clock = { now: T0 };
  const state = { enabled: true, known: true, withTasks: true, claude: null as string | null };
  const svc = new RoutineService({
    files: { history: join(dir, "dock", "history.jsonl"), store: join(dir, "dock", "routines.json") },
    enabled: () => state.enabled,
    profile: () => ({ ownerName: "Tadeusz", language: "pl" }),
    claude: { resolve: async () => state.claude, notLoggedIn: () => false },
    net: { snapshot: () => ({ online: true }) },
    notifier: null,
    detectorCwd: () => join(dir, "judge"),
    home,
    exclude: [join(dir, "dock")],
    now: () => clock.now,
    clock: UTC,
    tasks: () => (state.withTasks ? tasks : null),
    projects: () => ({
      idOf: (p: string) => (state.known && (p === proj || p.startsWith(proj + "/")) ? PID : null),
      resolve: (id: string) => (state.known && id === PID ? { cwd: proj, label: "proj" } : null),
      validate: async (cwd: string) => ({ ok: true as const, path: cwd }),
      labelOf: (id: string) => (state.known && id === PID ? "proj" : null),
    }),
    ...over,
  });
  // One cleanup step: the service first (it may still write history and the store), the folder after it. Two
  // separate hooks ran the removal before the close: under load the service wrote into the folder being removed
  // (ENOTEMPTY), the failed hook skipped the close, and the open service kept the test file running for minutes.
  t.after(async () => {
    try { await svc.close(); } finally { await rm(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }); }
  });
  if (opts.start !== false) await svc.start();
  return { dir, proj, svc, tasks, clock, state };
}

/** Rutyna z przypomnieniem codziennym 09:00 UTC i jednym placeholderem — wprost w magazynie. */
function seedRoutine(e: Env, over: Record<string, unknown> = {}) {
  return e.svc.store.createRoutine({
    title: TITLE, projectId: PID, template: TEMPLATE,
    placeholders: [{ name: "klient", label: "Klient", example: "Acme" }],
    trigger: "reminder", reminder: { cadence: "daily", time: "09:00" }, ...over,
  }, { root: e.proj, label: "proj" });
}

function seedProposal(e: Env) {
  const ev = { count: 4, days: 3, first: T0 - 3 * 86_400_000, last: T0, ns: [1, 2, 3, 4], textFps: ["a1b2c3d4e5f6"], samples: ["próbka"] };
  const { added } = e.svc.store.addProposals([{
    title: P_TITLE, projectId: PID, root: e.proj, projectLabel: "proj", template: P_TEMPLATE, trigger: "manual", evidence: ev,
  }]);
  assert.equal(added.length, 1);
  return added[0];
}

function baseHooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra,
  };
}

interface Reply { status: number; text: string; json: any }

interface Served {
  post(path: string, body?: unknown, headers?: Record<string, string>): Promise<Reply>;
  get(path: string): Promise<any>;
  /** Peer zwracany przez atrapę guarda (zmienny między żądaniami). */
  peer: { current: PeerInfo };
  /** Ile razy guard pytał o klienta. */
  identifies: () => number;
}

async function serve(t: test.TestContext, routines: DockRoutines | null, mode: "daemon" | "embedded" = "daemon"): Promise<Served> {
  const peer = { current: HUMAN };
  let identifies = 0;
  const guard = new PeerGuard({ identify: async () => { identifies++; return { ...peer.current }; } });
  const server = await startDockServer(0, baseHooks({ routines }), { mode, peerGuard: guard });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  return {
    peer,
    identifies: () => identifies,
    async post(path, body = {}, headers = { "Content-Type": "application/json", "X-MC-Dock": "1" }) {
      const r = await fetch(base + path, { method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body) });
      const text = await r.text();
      let json: any = null;
      try { json = JSON.parse(text); } catch { json = null; }
      return { status: r.status, text, json };
    },
    async get(path) { return (await fetch(base + path)).json(); },
  };
}

/** Minimalne poprawne ciało każdej operacji (identyfikatory w dobrym formacie). */
function bodyFor(op: string): Record<string, unknown> {
  switch (op) {
    case "approve": return { id: "rp_000000000000", expect: "x" };
    case "dismiss": return { id: "rp_000000000000" };
    case "update": return { id: "rt_000000000000", patch: { title: "Nowy tytuł" } };
    case "delete": return { id: "rt_000000000000" };
    case "run": return { id: "rt_000000000000", values: {}, clientId: CID };
    case "snooze": return { id: "rt_000000000000", action: "hour" };
    case "create": return { title: "Ręczna rutyna", projectId: PID, template: "Zrób coś ręcznie w projekcie", trigger: "manual" };
    case "forget": return { scope: "history" };
    case "exclude": return { projectId: PID, excluded: false };
    default: return {};
  }
}

const GUARDED_OPS = ["approve", "create", "update", "delete", "run", "import", "forget", "exclude"];

// ── dostępność (R20) ─────────────────────────────────────────────────────────────────────────

test("501 routines-unavailable dla każdej trasy: bez hooks.routines, w trybie embedded, przy atrapie z samymi wejściami hooków; zła operacja → 404", async (t) => {
  const e = await makeEnv(t);
  const intakeOnly: DockRoutines = { onHookPrompt: () => undefined, onHookSessionStart: () => undefined };
  for (const [label, served] of [
    ["bez usługi", await serve(t, null)],
    ["embedded", await serve(t, e.svc, "embedded")],
    ["same wejścia hooków", await serve(t, intakeOnly)],
  ] as const) {
    for (const op of ROUTINE_OPS) {
      const r = await served.post(`/api/routines/${op}`, bodyFor(op));
      assert.equal(r.status, 501, `${label} ${op}`);
      assert.deepEqual(r.json, { ok: false, error: "routines-unavailable" }, `${label} ${op}`);
    }
    // Identyfikacja klienta startuje przy accept na trasach z GUARDED_ROUTES (równolegle z ciałem), ale bez
    // usługi werdykt nie jest potrzebny: 501 zamiast 403 także dla agenta.
    served.peer.current = AGENT;
    assert.equal((await served.post("/api/routines/run", bodyFor("run"))).status, 501, `${label}: agent`);
    served.peer.current = HUMAN;
    const caps = await served.get("/api/capabilities");
    assert.deepEqual(caps.routines, { available: false, version: 1, import: false }, label);
    assert.equal((await served.get("/api/agents?monitor=1")).routines, null, label);
    assert.equal((await served.get("/api/health")).routines, null, label);
  }
  const live = await serve(t, e.svc);
  assert.equal((await live.post("/api/routines/nope", {})).status, 404);
  assert.equal((await live.post("/api/routines/", {})).status, 404);
  assert.equal((await live.post("/api/routines/list/x", {})).status, 404);
});

// ── CSRF (dziedziczone, §6.1) ────────────────────────────────────────────────────────────────

test("CSRF: brak X-MC-Dock, zły Content-Type, obcy Origin → 403 na każdej trasie; nic nie jest wykonane", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const s = await serve(t, e.svc);
  const bad: Record<string, string>[] = [
    { "Content-Type": "application/json" },
    { "Content-Type": "text/plain", "X-MC-Dock": "1" },
    { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: "http://evil.example" },
  ];
  for (const op of ROUTINE_OPS) {
    const body = op === "run" ? { id: r.id, values: { klient: "Acme" }, clientId: CID } : op === "delete" ? { id: r.id } : bodyFor(op);
    for (const headers of bad) assert.equal((await s.post(`/api/routines/${op}`, body, headers)).status, 403, `${op} ${JSON.stringify(headers)}`);
  }
  assert.equal(e.tasks.calls.length, 0);
  assert.equal(e.svc.store.routines().length, 1, "create/delete nie przeszły");
  assert.equal(s.identifies(), 0, "CSRF odrzuca przed guardem");
});

// ── peer guard (§6.4, R16) ───────────────────────────────────────────────────────────────────

test("guard: agent → 403 agent-caller na trasach strzeżonych (także przy złym ciele); nic nie jest wykonane", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const p = seedProposal(e);
  const s = await serve(t, e.svc);
  s.peer.current = AGENT;
  const bodies: Record<string, Record<string, unknown>> = {
    approve: { id: p.id, expect: p.templateRev },
    create: bodyFor("create"),
    update: { id: r.id, patch: { mode: "acceptEdits" } },
    delete: { id: r.id },
    run: { id: r.id, values: { klient: "Acme" }, clientId: CID },
    import: {},
    forget: { scope: "all" },
    exclude: { projectId: PID, excluded: false },
  };
  for (const op of GUARDED_OPS) {
    for (const body of [bodies[op], { id: "zły", bzdura: true }]) {
      const res = await s.post(`/api/routines/${op}`, body);
      assert.equal(res.status, 403, op);
      assert.deepEqual(res.json, { ok: false, error: "agent-caller" }, op);
    }
  }
  // exclude z `excluded` innym niż `true` (także zła wartość) idzie przez guard.
  assert.equal((await s.post("/api/routines/exclude", { projectId: PID, excluded: "nie" })).status, 403);
  assert.equal(e.tasks.calls.length, 0);
  assert.equal(e.svc.store.routines().length, 1);
  assert.equal(e.svc.store.routine(r.id)!.mode, "default");
  assert.equal(e.svc.store.proposals().length, 1);
});

test("guard fail-closed: każda klasa unknown (lsof-error, timeout, no-match, no-chain, closed) → 403 peer-unknown na trasach strzeżonych", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const s = await serve(t, e.svc);
  for (const reason of UNKNOWN_REASONS) {
    s.peer.current = unknown(reason);
    for (const op of GUARDED_OPS) {
      const body = op === "run" ? { id: r.id, values: { klient: "Acme" }, clientId: CID } : bodyFor(op);
      const res = await s.post(`/api/routines/${op}`, body);
      assert.equal(res.status, 403, `${reason} ${op}`);
      assert.deepEqual(res.json, { ok: false, error: "peer-unknown" }, `${reason} ${op}`);
    }
  }
  assert.equal(e.tasks.calls.length, 0, "lsof-error nie otwiera drogi do uruchomienia agenta");
});

test("bez guardu: list, detect, dismiss, snooze i exclude z excluded:true działają dla agenta i nie pytają o klienta", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const p = seedProposal(e);
  const s = await serve(t, e.svc);
  s.peer.current = AGENT;
  assert.equal((await s.post("/api/routines/list", {})).status, 200);
  assert.deepEqual((await s.post("/api/routines/detect", {})).json, { ok: false, error: "no-claude" }, "bez claude → 503 z fasady, nie 403");
  assert.deepEqual((await s.post("/api/routines/snooze", { id: r.id, action: "hour" })).json, { ok: true });
  assert.deepEqual((await s.post("/api/routines/dismiss", { id: p.id })).json, { ok: true });
  assert.equal(e.svc.store.proposals().length, 0);
  // exclude(true): projekt znany z rutyny → wykluczony bez dowodu człowieka (zawężanie).
  assert.deepEqual((await s.post("/api/routines/exclude", { projectId: PID, excluded: true })).json, { ok: true });
  assert.equal(e.svc.store.isExcluded(PID), true);
  assert.equal(s.identifies(), 0, "trasy niestrzeżone nie wołają lsof");
  // Ponowne włączenie zapisu (excluded:false) jest strzeżone.
  assert.equal((await s.post("/api/routines/exclude", { projectId: PID, excluded: false })).status, 403);
  assert.equal(s.identifies(), 1);
  assert.equal(e.svc.store.isExcluded(PID), true);
  s.peer.current = HUMAN;
  assert.deepEqual((await s.post("/api/routines/exclude", { projectId: PID, excluded: false })).json, { ok: true });
  assert.equal(e.svc.store.isExcluded(PID), false);
});

test("guard: GUARDED_ROUTES (lsof równolegle z czytaniem ciała) = strzeżone trasy rutyn bez exclude", () => {
  assert.deepEqual([...ROUTINE_GUARDED_ROUTES].map((r) => r.slice("/api/routines/".length)).sort(), [...GUARDED_OPS].sort());
  for (const route of ROUTINE_GUARDED_ROUTES) assert.equal(GUARDED_ROUTES.has(route), route !== "/api/routines/exclude", route);
  for (const op of ["list", "detect", "dismiss", "snooze"]) assert.equal(GUARDED_ROUTES.has(`/api/routines/${op}`), false, op);
});

// ── walidacja (§6.3) ─────────────────────────────────────────────────────────────────────────

test("walidacja 400: bad-id (format rt_/rp_), bad-client-id, bad-mode (bypassPermissions), bad-title, missing-value (+name), bad-action, bad-scope, bad-project, bad-excluded, ciało nie-obiekt", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const s = await serve(t, e.svc);
  const code = async (path: string, body: unknown) => { const x = await s.post(path, body); return `${x.status} ${x.json?.error}${x.json?.name ? ` ${x.json.name}` : ""}`; };
  for (const op of ["update", "delete", "run", "snooze"]) {
    for (const id of [undefined, 7, "x", "rt_00000000000", "rt_ABCDEF012345", "rp_000000000000"]) {
      assert.equal(await code(`/api/routines/${op}`, { ...bodyFor(op), id }), "400 bad-id", `${op} ${String(id)}`);
    }
  }
  for (const op of ["approve", "dismiss"]) {
    for (const id of [undefined, "rt_000000000000", "rp_zzzzzzzzzzzz"]) assert.equal(await code(`/api/routines/${op}`, { ...bodyFor(op), id }), "400 bad-id", op);
  }
  assert.equal(await code("/api/routines/run", { id: r.id, values: { klient: "A" }, clientId: "krótki" }), "400 bad-client-id");
  assert.equal(await code("/api/routines/run", { id: r.id, values: { klient: "A" } }), "400 bad-client-id");
  assert.equal(await code("/api/routines/run", { id: r.id, values: {}, clientId: CID }), "400 missing-value klient");
  assert.equal(await code("/api/routines/run", { id: r.id, values: { klient: "A\nB" }, clientId: CID }), "400 bad-value klient");
  assert.equal(await code("/api/routines/create", { ...bodyFor("create"), mode: "bypassPermissions" }), "400 bad-mode");
  assert.equal(await code("/api/routines/create", { ...bodyFor("create"), title: "x" }), "400 bad-title");
  assert.equal(await code("/api/routines/update", { id: r.id, patch: { mode: "bypassPermissions" } }), "400 bad-mode");
  assert.equal(await code("/api/routines/snooze", { id: r.id, action: "week" }), "400 bad-action");
  assert.equal(await code("/api/routines/forget", { scope: "x" }), "400 bad-scope");
  assert.equal(await code("/api/routines/exclude", { projectId: "zły", excluded: true }), "400 bad-project");
  assert.equal(await code("/api/routines/exclude", { projectId: PID, excluded: "nie" }), "400 bad-excluded");
  const arr = await s.post("/api/routines/list", []);
  assert.equal(arr.status, 400, "ciało musi być obiektem JSON");
  const broken = await s.post("/api/routines/list", "{nie-json");
  assert.equal(broken.status, 400);
  assert.equal(e.tasks.calls.length, 0);
  assert.equal(e.svc.store.routine(r.id)!.mode, "default");
});

// ── approve / update: stale, W9 (g), project-not-registered ───────────────────────────────────

test("approve: bez expect albo ze starym expect → 409 stale; project-not-registered niesie root i label; widok bez root/fp/textFps", async (t) => {
  const e = await makeEnv(t);
  e.state.known = false;
  const p = seedProposal(e);
  const s = await serve(t, e.svc);
  assert.deepEqual((await s.post("/api/routines/approve", { id: p.id })).json, { ok: false, error: "stale" });
  const stale = await s.post("/api/routines/approve", { id: p.id, expect: "nieaktualny" });
  assert.deepEqual([stale.status, stale.json], [409, { ok: false, error: "stale" }]);
  const nr = await s.post("/api/routines/approve", { id: p.id, expect: p.templateRev });
  assert.equal(nr.status, 409);
  assert.deepEqual(nr.json, { ok: false, error: "project-not-registered", root: e.proj, label: "proj" });
  const view = (await s.post("/api/routines/list", {})).json;
  assert.deepEqual(view.proposals[0].project, { id: PID, label: "proj", registered: false, root: e.proj }, "„Dodaj projekt” zna korzeń");
  e.state.known = true;
  const ok = await s.post("/api/routines/approve", { id: p.id, expect: p.templateRev });
  assert.equal(ok.status, 200);
  assert.equal(ok.json.ok, true);
  assert.equal(ok.json.routine.title, P_TITLE);
  assert.equal(ok.json.routine.mode, "default");
  assert.ok(!("root" in ok.json.routine) && !("fp" in ok.json.routine) && !("textFps" in ok.json.routine.from) && !("evidence" in ok.json.routine.from));
  assert.equal(e.svc.store.routines().length, 1);
});

test("W9 (g): dwa okna — A otwiera propozycję, B ją zatwierdza, approve z A → 404 unknown-proposal; update z nieaktualnym ifUpdatedAt → 409 stale", async (t) => {
  const e = await makeEnv(t);
  seedProposal(e);
  const s = await serve(t, e.svc);
  // Okno A i okno B czytają ten sam stan (podgląd „Pokaż i zatwierdź”).
  const a = (await s.post("/api/routines/list", {})).json.proposals[0];
  const b = (await s.post("/api/routines/list", {})).json.proposals[0];
  assert.equal(a.id, b.id);
  const byB = await s.post("/api/routines/approve", { id: b.id, expect: b.templateRev });
  assert.equal(byB.status, 200);
  const byA = await s.post("/api/routines/approve", { id: a.id, expect: a.templateRev });
  assert.deepEqual([byA.status, byA.json], [404, { ok: false, error: "unknown-proposal" }]);
  assert.equal(e.svc.store.routines().length, 1, "jedna rutyna, nie dwie");
  // update: A edytuje wersję sprzed zmiany B.
  const routine = byB.json.routine;
  const first = await s.post("/api/routines/update", { id: routine.id, patch: { mode: "plan" }, ifUpdatedAt: routine.updatedAt });
  assert.equal(first.status, 200);
  assert.equal(first.json.routine.mode, "plan", "zmiana mode wyłącznie przez update (K0-26)");
  e.clock.now += 1000;
  const second = await s.post("/api/routines/update", { id: routine.id, patch: { mode: "acceptEdits" }, ifUpdatedAt: routine.updatedAt - 1 });
  assert.deepEqual([second.status, second.json], [409, { ok: false, error: "stale" }]);
  assert.equal(e.svc.store.routine(routine.id)!.mode, "plan");
  assert.deepEqual((await s.post("/api/routines/update", { id: routine.id, patch: { projectId: "p_ffffffff" } })).json, { ok: false, error: "project-not-registered" });
  assert.deepEqual((await s.post("/api/routines/delete", { id: routine.id })).json, { ok: true });
  assert.deepEqual((await s.post("/api/routines/delete", { id: routine.id })).json, { ok: false, error: "unknown-routine" });
});

test("create przez HTTP (człowiek): {ok:true, routine} bez root/fp; projekt spoza rejestru → 409 project-not-registered", async (t) => {
  const e = await makeEnv(t);
  const s = await serve(t, e.svc);
  const res = await s.post("/api/routines/create", { ...bodyFor("create"), mode: "acceptEdits" });
  assert.equal(res.status, 200);
  assert.equal(res.json.routine.mode, "acceptEdits");
  assert.ok(!("root" in res.json.routine) && !("fp" in res.json.routine));
  e.state.known = false;
  assert.deepEqual((await s.post("/api/routines/create", bodyFor("create"))).json, { ok: false, error: "project-not-registered" });
});

// ── run na atrapie tasks (§7.1, K0-17a, K0-25a, K0-28) ────────────────────────────────────────

test("run: atrapa tasks.start dostaje szablon rutyny (source routine, routineId tej rutyny) — pola source/routineId/mode/projectId z HTTP nie mają wpływu; duplicate:true bez zmian rutyny", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e, { mode: "plan" });
  const s = await serve(t, e.svc);
  const res = await s.post("/api/routines/run", {
    id: r.id, values: { klient: "Acme" }, clientId: CID,
    source: "board", routineId: "rt_ffffffffffff", mode: "acceptEdits", projectId: "p_ffffffff", title: "Podmieniony", prompt: "Podmieniony prompt",
  });
  assert.equal(res.status, 200);
  assert.deepEqual(res.json, { ok: true, duplicate: false, task: { id: "t_00001234", sid: SID } });
  assert.deepEqual(e.tasks.calls, [{
    clientId: CID, projectId: PID, prompt: "Zrób tajny szablon XK9 dla Acme", title: TITLE, mode: "plan", source: "routine", routineId: r.id,
  }]);
  assert.equal(e.svc.store.routine(r.id)!.runs.count, 1);
  e.tasks.next = async () => ({ duplicate: true, task: { id: "t_00001234", sid: SID } });
  const dup = await s.post("/api/routines/run", { id: r.id, values: { klient: "Acme" }, clientId: CID });
  assert.deepEqual(dup.json, { ok: true, duplicate: true, task: { id: "t_00001234", sid: SID } });
  assert.equal(e.svc.store.routine(r.id)!.runs.count, 1, "duplicate:true bez inkrementacji runs (K0-28)");
});

test("run: kody D1 v2 §7.4 z atrapy tasks → odpowiedź K0-25a (503 tasks-unavailable z reason); 501 nie występuje; inne kody D1 przechodzą bez zmian", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const s = await serve(t, e.svc);
  const run = () => s.post("/api/routines/run", { id: r.id, values: { klient: "Acme" }, clientId: CID });
  const cases: [Error, number, Record<string, unknown>][] = [
    [d1Error(503, "no-claude"), 503, { ok: false, error: "tasks-unavailable", reason: "no-claude" }],
    [d1Error(503, "not-logged-in"), 503, { ok: false, error: "tasks-unavailable", reason: "not-logged-in" }],
    [d1Error(503, "cli-protocol", "error"), 503, { ok: false, error: "tasks-unavailable", reason: "cli-protocol" }],
    [d1Error(503, "cli-too-old"), 503, { ok: false, error: "tasks-unavailable", reason: "cli-too-old" }],
    [d1Error(501, "tasks-unavailable", "error"), 503, { ok: false, error: "tasks-unavailable" }],
    [d1Error(409, "routine-running"), 409, { ok: false, error: "routine-running" }],
    [d1Error(429, "limit-hour"), 429, { ok: false, error: "limit-hour" }],
    [d1Error(429, "limit-concurrent"), 429, { ok: false, error: "limit-concurrent" }],
    [d1Error(404, "unknown-project"), 404, { ok: false, error: "unknown-project" }],
    [d1Error(404, "project-missing"), 404, { ok: false, error: "project-missing" }],
    [new Error("ENOENT /Users/x/tajne"), 500, { ok: false, error: "task-start-failed" }],
  ];
  for (const [err, status, body] of cases) {
    e.tasks.next = async () => { throw err; };
    const res = await run();
    assert.equal(res.status, status, String(body.error) + String(body.reason ?? ""));
    assert.deepEqual(res.json, body);
    assert.ok(!res.text.includes("/Users/x/tajne") && !res.text.includes("XK9"), "bez treści wyjątku i polecenia");
  }
  assert.equal(e.svc.store.routine(r.id)!.runs.count, 0, "nieudany start nie liczy się jako uruchomienie");
  // Brak zadań D1 (przed WP1-E12): 503 tasks-unavailable bez reason, zanim cokolwiek trafi do tasks.start.
  e.state.withTasks = false;
  const before = e.tasks.calls.length;
  const none = await run();
  assert.deepEqual([none.status, none.json], [503, { ok: false, error: "tasks-unavailable" }]);
  assert.equal(e.tasks.calls.length, before);
  // Pozostałe odmowy fasady przechodzą bez zmian (status i pola).
  e.state.withTasks = true;
  e.state.known = false;
  const nr = await run();
  assert.deepEqual([nr.status, nr.json], [409, { ok: false, error: "project-not-registered", root: e.proj, label: "proj" }]);
  e.state.known = true;
  e.svc.update({ id: r.id, patch: { enabled: false } });
  assert.deepEqual((await run()).json, { ok: false, error: "disabled-routine" });
  assert.deepEqual((await s.post("/api/routines/run", { id: "rt_000000000000", values: {}, clientId: CID })).json, { ok: false, error: "unknown-routine" });
});

test("run przed wczytaniem magazynu → 503 not-loaded (bez opakowania w tasks-unavailable)", async (t) => {
  const e = await makeEnv(t, {}, { start: false });
  const s = await serve(t, e.svc);
  const res = await s.post("/api/routines/run", { id: "rt_000000000000", values: {}, clientId: CID });
  assert.deepEqual([res.status, res.json], [503, { ok: false, error: "not-loaded" }]);
  assert.deepEqual((await s.post("/api/routines/detect", {})).json, { ok: false, error: "not-loaded" });
});

test("routineRunError (K0-25a): mapowanie kodów D1; pozostałe bez zmian", () => {
  const m = (e: RoutineError) => { const x = routineRunError(e); return [x.status, x.code, { ...x.extra }]; };
  for (const code of TASKS_UNAVAILABLE_REASONS) assert.deepEqual(m(new RoutineError(503, code)), [503, "tasks-unavailable", { reason: code }], code);
  assert.deepEqual(m(new RoutineError(503, "tasks-unavailable")), [503, "tasks-unavailable", {}]);
  assert.deepEqual(m(new RoutineError(501, "tasks-unavailable")), [503, "tasks-unavailable", {}]);
  assert.deepEqual(m(new RoutineError(503, "tasks-unavailable", { reason: "no-claude" })), [503, "tasks-unavailable", { reason: "no-claude" }]);
  assert.deepEqual(m(new RoutineError(503, "tasks-unavailable", { reason: "obcy" })), [503, "tasks-unavailable", {}]);
  assert.deepEqual(m(new RoutineError(501, "tasks-unavailable", { reason: "not-logged-in" })), [503, "tasks-unavailable", { reason: "not-logged-in" }]);
  assert.deepEqual(m(new RoutineError(503, "not-loaded")), [503, "not-loaded", {}]);
  assert.deepEqual(m(new RoutineError(400, "no-claude")), [400, "no-claude", {}], "tylko 503 znaczy „zadania niedostępne”");
  assert.deepEqual(m(new RoutineError(409, "routine-running")), [409, "routine-running", {}]);
  assert.deepEqual(m(new RoutineError(409, "project-not-registered", { root: "/r", label: "l" })), [409, "project-not-registered", { root: "/r", label: "l" }]);
});

// ── source z HTTP (K0-17a, K1 §3 pkt 4) ───────────────────────────────────────────────────────

test("httpTaskSource (trasa zadań D7): z HTTP tylko board|voice; routine i brak → bad-source; routineId (każda wartość) → bad-routine; kolejność D1 §5.2", () => {
  assert.deepEqual(httpTaskSource({ source: "board" }), { ok: true, source: "board" });
  assert.deepEqual(httpTaskSource({ source: "voice", prompt: "x" }), { ok: true, source: "voice" });
  for (const source of ["routine", undefined, null, "", "Board", 1, ["board"]]) {
    assert.deepEqual(httpTaskSource({ source }), { ok: false, status: 400, error: "bad-source" }, String(source));
  }
  assert.deepEqual(httpTaskSource({}), { ok: false, status: 400, error: "bad-source" });
  for (const routineId of ["rt_0123456789ab", null, "", 0]) {
    assert.deepEqual(httpTaskSource({ source: "board", routineId }), { ok: false, status: 400, error: "bad-routine" }, String(routineId));
  }
  assert.deepEqual(httpTaskSource({ source: "routine", routineId: "rt_0123456789ab" }), { ok: false, status: 400, error: "bad-source" }, "source przed routineId");
});

// ── /api/agents, /api/capabilities, /api/health (R15, R28, W12) ───────────────────────────────

test("/api/agents, /api/health, /api/capabilities niosą routines bez szablonów i tytułów; te same liczby (W12)", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  e.svc.store.createRoutine({ title: "Druga rutyna ręczna", projectId: PID, template: "Zrób drugą rzecz w projekcie", trigger: "manual" },
    { root: e.proj, label: "proj" });
  seedProposal(e);
  e.clock.now = T0 + 2 * 3_600_000; // 10:00 UTC — przypomnienie 09:00 zaległe
  e.tasks.active.add(r.id);
  const s = await serve(t, e.svc);
  const agents = await s.get("/api/agents?monitor=1");
  const health = await s.get("/api/health");
  const caps = await s.get("/api/capabilities");
  assert.deepEqual(agents.routines, { rev: e.svc.store.rev, enabled: true, open: 1, due: [`${r.id}:2026-10-26`], running: [r.id] });
  assert.deepEqual(health.routines.due, agents.routines.due.length, "licznik ikony = liczba slotów w znaczniku");
  assert.equal(health.routines.open, agents.routines.open);
  assert.equal(health.routines.routines, 2);
  assert.equal(health.routines.enabled, agents.routines.enabled);
  assert.deepEqual(Object.keys(health.routines).sort(), ["detector", "due", "enabled", "history", "open", "routines", "saveErrors", "skipped"]);
  assert.deepEqual(caps.routines, { available: true, version: 1, import: false });
  for (const [name, doc] of [["agents", agents], ["health", health], ["capabilities", caps]] as const) {
    const json = JSON.stringify(doc);
    for (const secret of [TITLE, "XK9", P_TITLE, "PL8", "Druga rutyna", "template", e.proj]) {
      assert.ok(!json.includes(secret), `${name} nie niesie: ${secret}`);
    }
  }
  // Po zmianie (propozycja odrzucona, rutyna uruchomiona dziś) liczby zmieniają się razem.
  const p = e.svc.store.proposals()[0];
  await s.post("/api/routines/dismiss", { id: p.id });
  await s.post("/api/routines/run", { id: r.id, values: { klient: "Acme" }, clientId: CID });
  const a2 = await s.get("/api/agents?monitor=1");
  const h2 = await s.get("/api/health");
  assert.deepEqual([a2.routines.open, a2.routines.due.length], [0, 0]);
  assert.deepEqual([h2.routines.open, h2.routines.due], [0, 0]);
  assert.ok(a2.routines.rev > agents.routines.rev, "rev rośnie — strona pobiera list przy zmianie");
  // Wyłączone rutyny: znacznik i liczby mówią to samo (bez zaległych slotów).
  e.svc.setEnabled(false);
  const a3 = await s.get("/api/agents?monitor=1");
  const h3 = await s.get("/api/health");
  assert.deepEqual([a3.routines.enabled, h3.routines.enabled, a3.routines.due.length, h3.routines.due], [false, false, 0, 0]);
});

test("/api/capabilities: import z importAvailable (WP1-E8); commander bez Glauki = typowane domyślne (K0-22d)", async (t) => {
  const e = await makeEnv(t);
  const svc = e.svc;
  const withImport = new Proxy(svc, {
    get(target, key) {
      if (key === "importAvailable") return () => true;
      const v = Reflect.get(target, key, target);
      return typeof v === "function" ? v.bind(target) : v;
    },
  }) as unknown as DockRoutines;
  const s = await serve(t, withImport);
  const caps = await s.get("/api/capabilities");
  assert.deepEqual(caps.routines, { available: true, version: 1, import: true });
  assert.deepEqual(caps.commander, defaultCommanderCapabilities());
  assert.deepEqual(caps.commander.voice, { backend: "off", language: "pl" });
  assert.equal(caps.commander.transcriptionWav, false);
  assert.deepEqual((await s.get("/api/agents?monitor=1")).commander, defaultCommanderCapabilities());
  const throwing = new Proxy(svc, {
    get(target, key) {
      if (key === "importAvailable" || key === "badge" || key === "health") return () => { throw new Error("x"); };
      const v = Reflect.get(target, key, target);
      return typeof v === "function" ? v.bind(target) : v;
    },
  }) as unknown as DockRoutines;
  const s2 = await serve(t, throwing);
  assert.deepEqual((await s2.get("/api/capabilities")).routines, { available: true, version: 1, import: false });
  assert.equal((await s2.get("/api/agents?monitor=1")).routines, null, "wyjątek znacznika nie psuje /api/agents");
  assert.equal((await s2.get("/api/health")).routines, null);
});

// ── list, detect, import, snooze, forget przez HTTP ────────────────────────────────────────────

test("list: {ok:true, rev, enabled, now, routines, proposals, due, detector, excluded}; detect/import/forget/snooze — kody fasady przez HTTP", async (t) => {
  const e = await makeEnv(t);
  const r = seedRoutine(e);
  const s = await serve(t, e.svc);
  const list = (await s.post("/api/routines/list", {})).json;
  assert.equal(list.ok, true);
  assert.deepEqual(Object.keys(list).sort(), ["detector", "due", "enabled", "excluded", "now", "ok", "proposals", "rev", "routines"]);
  assert.equal(list.routines[0].id, r.id);
  assert.equal(list.routines[0].template, TEMPLATE, "treść tylko w list (POST)");
  assert.ok(!("root" in list.routines[0]));
  // detect: bez claude → 503 no-claude (bez opakowania — to nie run); z atrapą binarki i bez danych → waiting-data.
  const nc = await s.post("/api/routines/detect", {});
  assert.deepEqual([nc.status, nc.json], [503, { ok: false, error: "no-claude" }]);
  e.state.claude = "/atrapa/claude";
  const wd = await s.post("/api/routines/detect", {});
  assert.deepEqual([wd.status, wd.json], [200, { ok: true, queued: false, reason: "waiting-data" }]);
  // import: moduł WP1-E8 nie istnieje → 501 import-unavailable (K0-25d).
  const imp = await s.post("/api/routines/import", {});
  assert.deepEqual([imp.status, imp.json], [501, { ok: false, error: "import-unavailable" }]);
  // snooze: „Za godzinę” — wartość z fasady (snoozeFor).
  assert.deepEqual((await s.post("/api/routines/snooze", { id: r.id, action: "hour" })).json, { ok: true });
  assert.equal(e.svc.store.routine(r.id)!.snooze?.slot, "2026-10-26");
  assert.deepEqual((await s.post("/api/routines/snooze", { id: "rt_000000000000", action: "today" })).json, { ok: false, error: "unknown-routine" });
  // wyłączone rutyny: detect i import → 409 disabled.
  e.svc.setEnabled(false);
  assert.deepEqual((await s.post("/api/routines/detect", {})).json, { ok: false, error: "disabled" });
  assert.deepEqual((await s.post("/api/routines/import", {})).json, { ok: false, error: "disabled" });
  // forget all → magazyn pusty.
  assert.deepEqual((await s.post("/api/routines/forget", { scope: "all" })).json, { ok: true });
  assert.equal(e.svc.store.routines().length, 0);
});

test("wyjątek spoza RoutineError w operacji → 500 internal bez treści", async (t) => {
  const e = await makeEnv(t);
  const broken = new Proxy(e.svc, {
    get(target, key) {
      if (key === "list") return () => { throw new Error("/Users/x/sekret XK9"); };
      const v = Reflect.get(target, key, target);
      return typeof v === "function" ? v.bind(target) : v;
    },
  }) as unknown as DockRoutines;
  const s = await serve(t, broken);
  const res = await s.post("/api/routines/list", {});
  assert.deepEqual([res.status, res.json], [500, { ok: false, error: "internal" }]);
  assert.ok(!res.text.includes("sekret"));
});

// ── spięcie z DockCore (WP1-E10 wpięcie, R20) ──────────────────────────────────────────────────

/** Domyślny port demona właściciela — test nigdy go nie bierze (K0-37a). */
const OWNER_PORT = 47823;

async function freePort(): Promise<number> {
  for (let i = 0; i < 20; i++) {
    const srv = createServer();
    await new Promise<void>((r) => srv.listen(0, "127.0.0.1", () => r()));
    const port = (srv.address() as { port: number }).port;
    await new Promise<void>((r) => srv.close(() => r()));
    if (port !== OWNER_PORT && port > 1024) return port;
  }
  return assert.fail("brak wolnego portu");
}

test("DockCore w trybie daemon: RoutineService z deps.routines obsługuje /api/routines/* i pola routines; embedded → 501 i null", async (t) => {
  const dir = await realpath(await mkdtemp(join(tmpdir(), "mc-routes-core-")));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const files = { history: join(dir, "history.jsonl"), store: join(dir, "routines.json") };
  const routines = { files, enabled: () => true, home: join(dir, "home"), judgeCwd: join(dir, "judge") };
  for (const mode of ["daemon", "embedded"] as const) {
    const port = await freePort();
    const { core } = await coreFromFixture(baseFixture(`e11-${mode}`), {
      port, startServer: startDockServer, routines,
      serverOptions: { mode, peerGuard: PeerGuard.fixed("human"), syncIntervalMs: 60_000 },
    });
    t.after(() => core.stop());
    assert.equal(core.port, port);
    await core.routines?.start();
    const base = `http://127.0.0.1:${port}`;
    const post = (path: string, body: unknown) => fetch(base + path, {
      method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    const caps = await (await fetch(`${base}/api/capabilities`)).json() as any;
    const agents = await (await fetch(`${base}/api/agents?monitor=1`)).json() as any;
    const health = await (await fetch(`${base}/api/health`)).json() as any;
    const list = await post("/api/routines/list", {});
    if (mode === "daemon") {
      assert.deepEqual(caps.routines, { available: true, version: 1, import: false });
      assert.equal(agents.routines.enabled, true);
      assert.deepEqual([agents.routines.open, agents.routines.due, agents.routines.running], [0, [], []]);
      assert.deepEqual([health.routines.enabled, health.routines.due, health.routines.open, health.routines.routines], [true, 0, 0, 0]);
      assert.equal(list.status, 200);
      assert.equal(((await list.json()) as any).ok, true);
      // Bez rejestru projektów D1 (przed WP1-E12) utworzenie rutyny odmawia jak w fasadzie.
      const created = await post("/api/routines/create", { title: "Ręczna rutyna", projectId: PID, template: "Zrób coś ręcznie w projekcie", trigger: "manual" });
      assert.deepEqual([created.status, await created.json()], [409, { ok: false, error: "project-not-registered" }]);
    } else {
      assert.equal(core.routines, null);
      assert.deepEqual(caps.routines, { available: false, version: 1, import: false });
      assert.equal(agents.routines, null);
      assert.equal(health.routines, null);
      assert.deepEqual([list.status, await list.json()], [501, { ok: false, error: "routines-unavailable" }]);
    }
    core.stop();
  }
});
