/** R3 C1 (kontrakt R3 §3, §4.1, §6.2): trasy i pola GET na prawdziwym serwerze tablicy — każdy kod błędu
 *  /api/focus-mode, /api/workflow-ends/seen, /api/away/ack, guard agenta (403), zgodność wstecz (bez haków: brak pól,
 *  brak `widget.r3`, 501), DockCore za serwerem (`focusMode`, `workflowEnds`, `away`, `mine.othersWaiting/autoBell`,
 *  `turnMs`/`shortTurn`, `settings.awayAfterMs`), alarm superagenta przez `R3Bridge` i lease widza. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { computeMine } from "./mine";
import { FocusModeError } from "./focus-mode";
import { SessionStore } from "../session-store";
import { NOW, r3Rig, rowId, SID, TAB_A, TAB_B, wfRun } from "../testing/r3-c1-rig";

const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const QSID = "abcdef12-3456-7890-abcd-ef1234567890";
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function pollUntil(check: () => boolean | Promise<boolean>, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

function baseHooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra };
}

async function serve(t: { after(fn: () => void): void }, hooks: DockServerHooks, guard = PeerGuard.fixed("human"), opts: { windowEvidenceMs?: number; viewerTimeoutMs?: number } = {}) {
  const server = await startDockServer(0, hooks, { peerGuard: guard, ...opts });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  return { server, base, get, post };
}

function unitHooks() {
  const calls: unknown[][] = [];
  const hooks: Partial<DockServerHooks> = {
    mineView: (rows) => computeMine(rows, { now: Date.now(), hideAfterMs: 0, flags: () => ({ pinned: false, bell: false }) }),
    focusModeView: () => ({ max: 3, tabs: [] }),
    setFocusMode: async (tabId, on) => {
      calls.push(["focus-mode", tabId, on]);
      if (tabId === "t_zzzzzzz9") throw new FocusModeError(404, "unknown-tab");
      if (tabId === "t_nnnnnnn0") throw new FocusModeError(404, "no-tabs");
      return { tabs: [{ tabId: "t_aaaaaaa1", at: 1 }, { tabId, at: 2 }], replaced: null };
    },
    workflowEnds: () => [],
    markWorkflowSeen: (id, via) => { calls.push(["seen", id, via]); return id === "wf_cd34ef56" ? { id, seenAt: 1763215201000 } : null; },
    awayView: () => ({ id: "aw_0123456789ab", state: "returned", since: 1, returnedAt: 2, finished: [], waiting: [], failed: [], workflows: [] }),
    ackAway: (id) => { calls.push(["ack", id]); return id === "aw_0123456789ab"; },
  };
  return { hooks, calls };
}

test("POST /api/focus-mode: 400 bad tabId / bad on, 404 unknown-tab / no-tabs, 200 { tabs, replaced }; 501 bez haka", async (t) => {
  const { hooks, calls } = unitHooks();
  const { post } = await serve(t, baseHooks(hooks));
  for (const [body, status, error] of [
    [{ tabId: "zły", on: true }, 400, "bad tabId"],
    [{ on: true }, 400, "bad tabId"],
    [{ tabId: "t_aaaaaaa2", on: "yes" }, 400, "bad on"],
    [{ tabId: "t_zzzzzzz9", on: true }, 404, "unknown-tab"],
    [{ tabId: "t_nnnnnnn0", on: true }, 404, "no-tabs"],
  ] as const) {
    const r = await post("/api/focus-mode", body);
    assert.deepEqual([r.status, r.body], [status, { ok: false, error }], JSON.stringify(body));
  }
  const ok = await post("/api/focus-mode", { tabId: "t_aaaaaaa2", on: true });
  assert.deepEqual([ok.status, ok.body], [200, { ok: true, tabs: [{ tabId: "t_aaaaaaa1", at: 1 }, { tabId: "t_aaaaaaa2", at: 2 }], replaced: null }]);
  assert.equal(calls.filter((c) => c[0] === "focus-mode").length, 3, "400 nie dociera do haka");
  const { post: old } = await serve(t, baseHooks());
  assert.deepEqual((await old("/api/focus-mode", { tabId: "t_aaaaaaa2", on: true })).body, { ok: false, error: "focus-mode unavailable" });
  assert.equal((await old("/api/focus-mode", { tabId: "zły", on: true })).status, 400, "kształt przed dostępnością");
});

test("POST /api/workflow-ends/seen i /api/away/ack: wszystkie kody; ack bez guardu (agent dopuszczony), seen i focus-mode → 403 dla agenta", async (t) => {
  const { hooks, calls } = unitHooks();
  const { post } = await serve(t, baseHooks(hooks));
  for (const [path, body, status, error] of [
    ["/api/workflow-ends/seen", { id: "x", via: "ok" }, 400, "bad id"],
    ["/api/workflow-ends/seen", { id: "wf_cd34ef56", via: "focus" }, 400, "bad via"],
    ["/api/workflow-ends/seen", { id: "wf_00000000", via: "ok" }, 404, "unknown"],
    ["/api/away/ack", { id: "aw_zz" }, 400, "bad id"],
    ["/api/away/ack", { id: "aw_000000000000" }, 409, "changed"],
  ] as const) {
    const r = await post(path, body);
    assert.deepEqual([r.status, r.body], [status, { ok: false, error }], `${path} ${JSON.stringify(body)}`);
  }
  assert.deepEqual((await post("/api/workflow-ends/seen", { id: "wf_cd34ef56", via: "ok" })).body, { ok: true, id: "wf_cd34ef56", seenAt: 1763215201000 });
  assert.deepEqual((await post("/api/away/ack", { id: "aw_0123456789ab" })).body, { ok: true });
  // Agent po drugiej stronie: zmiana skupienia i obejrzenie → 403; ack karty powrotu (stan widoku) przechodzi.
  const agent = await serve(t, baseHooks(hooks), PeerGuard.fixed("agent"));
  assert.deepEqual((await agent.post("/api/focus-mode", { tabId: "t_aaaaaaa2", on: true })).body, { ok: false, error: "agent-caller" });
  assert.deepEqual((await agent.post("/api/workflow-ends/seen", { id: "wf_cd34ef56", via: "open" })).body, { ok: false, error: "agent-caller" });
  assert.deepEqual((await agent.post("/api/away/ack", { id: "aw_0123456789ab" })).status, 200);
  assert.equal(calls.filter((c) => c[0] === "seen" && c[2] === "open").length, 0, "odrzucone niczego nie zmienia");
  // Nieustalony klient (no-match) = 403 peer-unknown; awaria lsof = dopuszczony (jak /api/pin).
  const unknown = await serve(t, baseHooks(hooks), PeerGuard.fixed({ pid: null, kind: "unknown", reason: "no-match" }));
  assert.deepEqual((await unknown.post("/api/focus-mode", { tabId: "t_aaaaaaa2", on: true })).body, { ok: false, error: "peer-unknown" });
  const lsofDown = await serve(t, baseHooks(hooks), PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" }));
  assert.equal((await lsofDown.post("/api/focus-mode", { tabId: "t_aaaaaaa2", on: true })).status, 200);
  // Bez haków: 501.
  const { post: old } = await serve(t, baseHooks());
  assert.deepEqual((await old("/api/workflow-ends/seen", { id: "wf_cd34ef56", via: "ok" })).body, { ok: false, error: "workflow-ends unavailable" });
  assert.deepEqual((await old("/api/away/ack", { id: "aw_0123456789ab" })).body, { ok: false, error: "away unavailable" });
});

test("zgodność wstecz: bez haków R3 brak focusMode/workflowEnds/away i widget.r3; z hakami pola i widget.r3 obok kluczy rundy 2", async (t) => {
  const rows: DockAgent[] = [];
  const { hooks } = unitHooks();
  const r2only = await serve(t, baseHooks({ listAgents: () => rows, mineView: hooks.mineView }));
  const a = await r2only.get("/api/agents?monitor=1");
  for (const k of ["focusMode", "workflowEnds", "away"]) assert.equal(k in a, false, k);
  const caps = await r2only.get("/api/capabilities");
  assert.equal("r3" in caps.widget, false);
  const full = await serve(t, baseHooks({ listAgents: () => rows, ...hooks }));
  const b = await full.get("/api/agents?monitor=1");
  assert.deepEqual([b.focusMode, b.workflowEnds, b.away.state], [{ max: 3, tabs: [] }, [], "returned"]);
  assert.deepEqual((await full.get("/api/capabilities")).widget.r3, { focusMode: true, workflowEnds: true, away: true, shortTurn: true, maxFocus: 3 });
  assert.equal(b.settings.awayAfterMs, 300_000, "domyślne ustawienie w settings");
});

// ── DockCore za serwerem ────────────────────────────────────────────────────────────────────────

test("DockCore + serwer: focus-mode z tabów hosta (unknown-tab, replaced), workflowEnds, turnMs/shortTurn, mine.autoBell, settings awayAfterMs", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }, { n: 3, tab: TAB_B }]);
  const { get, post } = await serve(t, r.core);
  await get("/api/agents?monitor=1");
  assert.deepEqual((await post("/api/focus-mode", { tabId: "t_aaaaaaa9", on: true })).body, { ok: false, error: "unknown-tab" });
  assert.deepEqual((await post("/api/focus-mode", { tabId: TAB_A.id, on: true })).body, { ok: true, tabs: [{ tabId: TAB_A.id, at: NOW }], replaced: null });
  assert.deepEqual((await post("/api/focus-mode", { tabId: TAB_B.id, on: false })).body, { ok: true, tabs: [{ tabId: TAB_A.id, at: NOW }], replaced: null }, "off spoza skupienia = 200 bez zmian");
  // Krótka tura agenta 2 i koniec workflowu agenta 1.
  r.runs(1, [wfRun("wf_cd34ef56", { startedAt: NOW - 1_260_000 })]);
  r.work(2, NOW + 1_000);
  await get("/api/agents?monitor=1");
  r.finish(2, NOW + 5_000);
  r.runs(1, [wfRun("wf_cd34ef56", { state: "done", outcome: "completed", startedAt: NOW - 1_260_000, updatedAt: NOW + 5_000, endedAt: NOW + 5_000, done: 11,
    phases: [{ title: "Scout", total: 3, done: 3, running: 0 }, { title: "Build", total: 4, done: 4, running: 0 }, { title: "Verify", total: 3, done: 3, running: 0 }, { title: "Report", total: 1, done: 1, running: 0 }] })]);
  const a = await get("/api/agents?monitor=1");
  const two = a.agents.find((x: any) => x.id === rowId(2));
  assert.deepEqual([two.group, two.shortTurn, two.turnMs], ["done", true, 5_000]);
  assert.deepEqual(a.focusMode.tabs.map((x: any) => [x.tabId, x.name, x.present, x.agents.length]), [[TAB_A.id, "Backlog", true, 2]]);
  assert.deepEqual(new Set(a.mine.autoBell), new Set([rowId(1), rowId(2)]));
  assert.deepEqual(a.mine.othersWaiting, []);
  assert.deepEqual(a.workflowEnds.map((e: any) => [e.id, e.rowId, e.tabId, e.phases, e.agents, e.seenAt]),
    [["wf_cd34ef56", rowId(1), TAB_A.id, { done: 4, total: 4 }, { done: 11, total: 11 }, null]]);
  assert.equal(a.settings.awayAfterMs, 300_000);
  assert.equal(a.away.state, "present");
  const seen = await post("/api/workflow-ends/seen", { id: "wf_cd34ef56", via: "open" });
  assert.deepEqual(seen.body, { ok: true, id: "wf_cd34ef56", seenAt: NOW + 5_500 });
  assert.equal((await get("/api/agents?monitor=1")).workflowEnds[0].seenVia, "open");
  // Ustawienie awayAfterMs: walidacja łatki i zapis w data (dockAwayAfterMs).
  assert.equal((await post("/api/settings", { awayAfterMs: 30_000 })).status, 400);
  assert.equal((await post("/api/settings", { awayAfterMs: 600_000 })).body.settings.awayAfterMs, 600_000);
  assert.equal(r.stored.dockAwayAfterMs, 600_000);
  assert.equal((await post("/api/settings", { awayAfterMs: 0 })).body.settings.awayAfterMs, 0);
  assert.equal("away" in (await get("/api/agents?monitor=1")), false, "awayAfterMs = 0 → brak pola away");
});

test("DockCore + serwer: /effort (tura 4 s) obok pracującego w tym samym tabie — wiersz `done` + `shortTurn` i nieobejrzany (zielona kropka), ale za pracującym w `mine.visible`, w `urgentId` skupienia; po 31 min ciszy schodzi z listy głównej (idleMs, nie unseenDoneMs), a karta wtyczki zostaje", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A, working: true }, { n: 2, tab: TAB_A }]);
  const { get, post } = await serve(t, r.core);
  await get("/api/agents?monitor=1");
  assert.equal((await post("/api/focus-mode", { tabId: TAB_A.id, on: true })).status, 200);
  r.work(2, NOW + 1_000);
  await get("/api/agents?monitor=1");
  r.finish(2, NOW + 5_000);
  r.work(1, NOW + 5_500);
  const a = await get("/api/agents?monitor=1");
  const one = a.agents.find((x: any) => x.id === rowId(1)), two = a.agents.find((x: any) => x.id === rowId(2));
  assert.deepEqual([one.group, two.group, two.shortTurn], ["working", "done", true]);
  assert.ok(a.mine.unseen.includes(rowId(2)), "nieobejrzany: kropka agenta, który skończył, zostaje zielona");
  assert.deepEqual(a.mine.visible, [rowId(1), rowId(2)], "pracujący przed skończonym po krótkiej turze");
  assert.equal(a.focusMode.tabs[0].urgentId, rowId(1), "klik w tab otwiera pracującego, nie /effort");
  assert.deepEqual(a.focusMode.tabs[0].agents, [rowId(1), rowId(2)]);
  // 31 min później (agent 1 dalej pracuje): krótka tura nie trzyma wiersza 2 h jak skończona praca.
  r.work(1, NOW + 5_500 + 31 * 60_000);
  const b = await get("/api/agents?monitor=1");
  assert.equal(b.agents.find((x: any) => x.id === rowId(2)).group, "done");
  // Karta wtyczki z agentem nie schodzi z listy z wieku ani ciszy (tryb kart, kolejność kart).
  assert.deepEqual([b.mine.visible, b.mine.cards], [[rowId(1), rowId(2)], [rowId(1), rowId(2)]], "karta zostaje na liście");
  // Bez kart (ten sam wiersz poza trybem kart): po idleMs wiersz /effort schodzi z listy głównej.
  const later = NOW + 5_500 + 31 * 60_000;
  const plain = computeMine(b.agents as DockAgent[], { now: later, rules: b.mine.rules, flags: () => ({ pinned: false, bell: false }) });
  assert.deepEqual(plain.visible, [rowId(1)], "po idleMs wiersz /effort schodzi z listy głównej");
});

test("R3Bridge: raiseAlarm → głośny alarm source superagent + reason (bez progu tury, dźwięk); nieznany wiersz → false; autoQuiet wycisza koniec tury", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }]);
  const { get } = await serve(t, r.core);
  await get("/api/agents?monitor=1");
  assert.equal(r.core.r3.raiseAlarm("p:9:99", "needs", "never:push"), false);
  assert.equal(r.core.r3.raiseAlarm(rowId(1), "needs", "never:push"), true);
  const a = await get("/api/agents?monitor=1");
  assert.deepEqual(a.alarms.map((x: any) => [x.id, x.kind, x.quiet, x.source, x.reason, x.turnMs]), [[rowId(1), "needs", false, "superagent", "never:push", null]]);
  assert.equal(r.sounds, 1);
  // Sesja prowadzona przez superagenta: długa tura śledzonego kończy się bez przerwania (Follow = obserwacja: wpis cichy).
  r.core.r3.autoQuiet = (sid) => sid === SID(2);
  await r.core.setPin(rowId(2), { bell: true });
  r.work(2, NOW + 1_000);
  await get("/api/agents?monitor=1");
  r.finish(2, NOW + 90_000);
  await get("/api/agents?monitor=1");
  assert.deepEqual((await get("/api/agents?monitor=1")).alarms.filter((x: any) => !x.quiet).map((x: any) => x.id), [rowId(1)]);
  assert.equal(r.sounds, 1);
  r.core.r3.autoQuiet = () => false;
  r.work(2, NOW + 100_000);
  await get("/api/agents?monitor=1");
  r.finish(2, NOW + 190_000);
  await get("/api/agents?monitor=1");
  assert.equal(r.sounds, 2, "bez auto ta sama tura dzwoni");
});

test("Others: wiersz c: z Terminal.app czekający → mine.othersWaiting (najdłużej czekający pierwszy), nie w visible", () => {
  const row = (id: string, group: DockAgent["group"], ageMs: number) => ({ id, sessionId: id.slice(2), name: id, glyphSvg: "", group,
    kind: "interactive", detail: { kind: "asked", text: "" }, meta: "", certainty: null, ageMs, elapsedMs: null, inPlugin: false, active: false,
    workflows: [], where: "Terminal · ttys004", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null }) as DockAgent;
  const m = computeMine([row(`c:${SID(7)}`, "needs", 60_000), row(`c:${SID(8)}`, "needs", 600_000), row(`c:${SID(9)}`, "done", 1_000)],
    { now: NOW, hideAfterMs: 0, flags: () => ({ pinned: false, bell: false }) });
  assert.deepEqual(m.visible, []);
  assert.deepEqual(m.othersWaiting, [`c:${SID(8)}`, `c:${SID(7)}`]);
});

test("lease widza (S6, bez zmian w core): odnawianie co 8 s (tu co LEASE/3) trzyma pytanie sesji bez okna dłużej niż lease i okno dowodu; ready:false zwalnia lease", async (t) => {
  const LEASE = 600, EVIDENCE = 150;
  const sessions = new SessionStore();
  const { server, post, get } = await serve(t, baseHooks({ sessions }), PeerGuard.fixed("human"), { windowEvidenceMs: EVIDENCE, viewerTimeoutMs: LEASE });
  const viewerId = "widget-r3c1-" + "a".repeat(16);
  assert.equal((await post("/api/viewer", { viewerId, ready: true })).status, 200);
  let renew = true;
  const renewals = (async () => { while (renew) { await sleep(LEASE / 3); if (renew) await post("/api/viewer", { viewerId, ready: true }); } })();
  const question = { session_id: QSID, hook_event_name: "PermissionRequest", cwd: "/w", permission_mode: "default", tool_name: "AskUserQuestion",
    tool_use_id: "toolu_r3c1", transcript_path: "/t.jsonl",
    tool_input: { questions: [{ question: "Which port?", header: "Port", options: [{ label: "3000" }, { label: "8080" }] }] } };
  const done = fetch(`http://127.0.0.1:${server.port}/hook/decide`, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(question) }).then((r) => r.json());
  await pollUntil(() => server.hasPending(QSID));
  await sleep(LEASE * 2);
  assert.equal(server.hasPending(QSID), true, "pytanie czeka na kartę (lease odnawiany)");
  assert.equal((await get("/api/health")).viewers.explicit, 1);
  renew = false;
  await renewals;
  assert.equal((await post("/api/viewer", { viewerId, ready: false })).status, 200);
  assert.equal((await get("/api/health")).viewers.explicit, 0, "ready:false zwalnia lease od razu");
  // Odpowiedź z karty po zwolnieniu lease nadal dochodzi (S0: utrata widza niczego nie zwalnia).
  const q = (await get("/api/agents?monitor=1")).agents.find((x: any) => x.id === `c:${QSID}`).question;
  assert.equal((await post("/api/answer", { id: `c:${QSID}`, option: 1, requestId: q.requestId, viewerId })).status, 200);
  assert.deepEqual(((await done) as any).hookSpecificOutput.decision.updatedInput.answers, { "Which port?": "8080" });
});
