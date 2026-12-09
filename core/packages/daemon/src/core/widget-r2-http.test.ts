/** Runda 2 widgetu: trasy HTTP kontraktu core ↔ widget na prawdziwym serwerze tablicy —
 *  GET /api/agents (`mine`, `question`, `permission`), POST /api/pin, /api/answer, /api/permission, /api/focus-tab,
 *  `widget` w /api/capabilities, peer guard (agent = 403) i zgodność wstecz (bez haków: brak pól, 501).
 *  Decyzje idą przez prawdziwy mostek (/hook/decide), więc odpowiedź z widgetu = ta sama ścieżka co tablica.
 *  Druga część: DockCore (atrapy źródeł) — pinezka i dzwonek trwałe po sessionId mimo zmiany id wiersza,
 *  focus-tab otwiera terminal najpilniejszego agenta taba. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { computeMine, PinError } from "./mine";
import { SessionStore } from "../session-store";
import type { InputResult } from "../input-service";
import { agent, baseFixture, coreFromFixture, transcript, VAULT, NOW } from "../testing/fixtures";
import type { DockTabsView } from "./dock-tabs";

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
const SID2 = "fedcba98-3456-7890-abcd-ef1234567890";
const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function pollUntil(check: () => boolean | Promise<boolean>, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

function row(id: string, group: DockAgent["group"], over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: id.startsWith("c:") ? id.slice(2) : null, name: id, glyphSvg: "", group, kind: "interactive",
    detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"),
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}

function baseHooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra };
}

async function setup(t: { after(fn: () => void): void }, extra: Partial<DockServerHooks> = {}, guard = PeerGuard.fixed("human"),
  opts: { windowEvidenceMs?: number } = {}) {
  const sessions = new SessionStore();
  const server = await startDockServer(0, baseHooks({ sessions, ...extra }), { peerGuard: guard, ...opts });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = (path: string, body: unknown) => fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
  const decide = (body: unknown) => post("/hook/decide", body).then((r) => r.json() as Promise<any>);
  return { server, base, get, post, decide };
}

const permission = (tool_input: Record<string, unknown>, tool_name = "Bash", sid = SID, tool_use_id?: string) =>
  ({ session_id: sid, hook_event_name: "PermissionRequest", cwd: "/w", permission_mode: "default", tool_name, tool_input,
    transcript_path: "/t.jsonl", ...(tool_use_id ? { tool_use_id } : {}) });
const QUESTION = { question: "Which variant?", header: "Variant", options: [{ label: "A (Recommended)", description: "Fast" }, { label: "B" }, { label: "C" }] };

// ── Pytanie (D2) ──────────────────────────────────────────────────────────────────────────────────

test("pytanie: GET niesie `question` (opcje pod sobą, requestId); POST /api/answer option → odpowiedź w hooku; nieaktualny requestId → 409 changed", async (t) => {
  const { server, get, post, decide } = await setup(t);
  const done = decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID, "toolu_q1"));
  await pollUntil(() => server.hasPending(SID));
  const a = (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`);
  assert.equal(a.group, "needs");
  assert.deepEqual(a.question, { requestId: a.request.id, text: "Which variant?", header: "Variant",
    options: [{ label: "A (Recommended)", description: "Fast" }, { label: "B" }, { label: "C" }], multi: false, steps: 1 });
  assert.equal("permission" in a, false);
  // Nieaktualna akcja nie jest wysyłana („Question changed … so nothing was pressed”).
  const stale = await post("/api/answer", { id: `c:${SID}`, option: 1, requestId: "00000000-0000-4000-8000-000000000000" });
  assert.equal(stale.status, 409);
  assert.deepEqual(await stale.json(), { ok: false, error: "changed" });
  assert.equal(server.hasPending(SID), true, "nic nie wysłano");
  for (const [body, status, error] of [
    [{ id: `c:${SID}`, option: 7 }, 400, "bad-option"],
    [{ id: `c:${SID}`, option: [0, 1] }, 400, "not-multi"],
    [{ id: `c:${SID}`, option: 1, text: "x" }, 400, "bad request"],
    [{ id: `c:${SID}` }, 400, "bad request"],
    [{ id: `c:${SID}`, text: "   " }, 400, "bad text"],
    [{ id: "zły", option: 1 }, 400, "bad id"],
    [{ id: `c:${SID}`, option: 1, requestId: "x" }, 400, "bad requestId"],
    [{ id: `c:${SID2}`, option: 1 }, 404, "unknown"],
  ] as const) {
    const r = await post("/api/answer", body);
    assert.equal(r.status, status, JSON.stringify(body));
    assert.deepEqual(await r.json(), { ok: false, error }, JSON.stringify(body));
  }
  const ok = await post("/api/answer", { id: `c:${SID}`, option: 1, requestId: a.question.requestId });
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { ok: true, via: "decision" });
  const out = await done;
  assert.deepEqual(out.hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "B" });
  assert.equal(out.hookSpecificOutput.decision.behavior, "allow");
  // Po odpowiedzi: brak pytania, kolejna odpowiedź opcją → 409 not-waiting (a z requestId → changed).
  const again = await post("/api/answer", { id: `c:${SID}`, option: 1 });
  assert.equal(again.status, 404, "wiersz syntetyczny mostka zniknął razem z decyzją");
});

test("pytanie: tekst z dyktowania jako odpowiedź własna; wieloczęściowe tylko z answers[] (option → 409 multi-part)", async (t) => {
  const { server, get, post, decide } = await setup(t);
  const done = decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID, "toolu_q2"));
  await pollUntil(() => server.hasPending(SID));
  assert.equal((await post("/api/answer", { id: `c:${SID}`, text: "  the second, but faster  " })).status, 200);
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "the second, but faster" });
  const two = decide(permission({ questions: [QUESTION, { question: "Ship?", options: [{ label: "Yes" }, { label: "No" }] }] }, "AskUserQuestion", SID, "toolu_q3"));
  await pollUntil(() => server.hasPending(SID));
  const q = (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`).question;
  assert.equal(q.steps, 2);
  const multi = await post("/api/answer", { id: `c:${SID}`, option: 0 });
  assert.equal(multi.status, 409);
  assert.deepEqual(await multi.json(), { ok: false, error: "multi-part" });
  assert.equal((await post("/api/answer", { id: `c:${SID}`, answers: [2, 1] })).status, 200);
  assert.deepEqual((await two).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "C", "Ship?": "No" });
});

// ── Zgoda (D9) ────────────────────────────────────────────────────────────────────────────────────

test("zgoda: GET niesie `permission` z pełnym poleceniem; Allow i Deny z widgetu; plan → 409 plan-in-terminal i bez karty", async (t) => {
  const { server, get, post, decide } = await setup(t);
  const cmd = "rm -rf build && npm run build -- --verbose";
  const allow = decide(permission({ command: cmd, description: "Rebuild" }));
  await pollUntil(() => server.hasPending(SID));
  const a = (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`);
  // WIDGET-R4: opis słowami z wywołania narzędzia (`tool_input.description`) idzie do widgetu obok pełnego polecenia.
  assert.deepEqual(a.permission, { requestId: a.request.id, tool: "Bash", command: cmd, description: "Rebuild" });
  assert.equal("question" in a, false);
  for (const [body, status, error] of [
    [{ id: `c:${SID}` }, 400, "bad allow"],
    [{ id: `c:${SID}`, allow: "yes" }, 400, "bad allow"],
    [{ id: `c:${SID}`, allow: true, requestId: "00000000-0000-4000-8000-000000000000" }, 409, "changed"],
    [{ id: `c:${SID2}`, allow: true }, 404, "unknown"],
  ] as const) {
    const r = await post("/api/permission", body);
    assert.equal(r.status, status, JSON.stringify(body));
    assert.deepEqual(await r.json(), { ok: false, error });
  }
  const r = await post("/api/permission", { id: `c:${SID}`, allow: true, requestId: a.permission.requestId });
  assert.deepEqual(await r.json(), { ok: true, via: "decision", allow: true });
  assert.deepEqual((await allow).hookSpecificOutput.decision, { behavior: "allow" });
  const deny = decide(permission({ command: "git push" }, "Bash", SID, "toolu_b2"));
  await pollUntil(() => server.hasPending(SID));
  assert.equal((await post("/api/permission", { id: `c:${SID}`, allow: false })).status, 200);
  assert.equal((await deny).hookSpecificOutput.decision.behavior, "deny");
  // Odpowiedź na pytanie w miejscu zgody: 409 not-a-question (zgoda idzie przez /api/permission).
  const plan = decide(permission({ plan: "# Plan\n1. step", planFilePath: "/p.md" }, "ExitPlanMode", SID2));
  await pollUntil(() => server.hasPending(SID2));
  const pr = (await get("/api/agents?monitor=1")).agents.find((x: any) => x.id === `c:${SID2}`);
  assert.equal("permission" in pr, false, "plan zawsze w terminalu (D9)");
  assert.equal("question" in pr, false);
  const pp = await post("/api/permission", { id: `c:${SID2}`, allow: true });
  assert.equal(pp.status, 409);
  assert.deepEqual(await pp.json(), { ok: false, error: "plan-in-terminal" });
  const pa = await post("/api/answer", { id: `c:${SID2}`, text: "ok" });
  assert.deepEqual(await pa.json(), { ok: false, error: "plan-in-terminal" });
  assert.equal(server.hasPending(SID2), true);
  void post("/api/respond", { id: `c:${SID2}`, requestId: pr.request.id, action: "deny" });
  await plan;
});

// ── Tekst bez pytania, pin, focus-tab, guard, zgodność wstecz ──────────────────────────────────────

test("answer bez pytania: tekst → InputService (line, jak /api/terminal/send); opcja → 409 not-waiting; brak InputService → 501", async (t) => {
  const sends: { body: unknown; peer: any }[] = [];
  let next: InputResult = { outcome: "sent", requestId: "r1", target: "obsidian" };
  const rows = [row("p:0:3", "done", { sessionId: SID })];
  const { post } = await setup(t, { listAgents: () => rows, terminalSend: async (body, peer) => { sends.push({ body, peer }); return next; } });
  const r = await post("/api/answer", { id: "p:0:3", text: " run the tests again " });
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { ok: true, via: "terminal", outcome: "sent", requestId: "r1", target: "obsidian" });
  assert.deepEqual(sends[0].body, { id: "p:0:3", text: "run the tests again", mode: "line" });
  assert.equal(sends[0].peer.kind, "human");
  next = { outcome: "refused", reason: "draft", requestId: "r2" };
  assert.deepEqual(await (await post("/api/answer", { id: "p:0:3", text: "x" })).json(), { ok: false, via: "terminal", outcome: "refused", reason: "draft", requestId: "r2" });
  const opt = await post("/api/answer", { id: "p:0:3", option: 0 });
  assert.equal(opt.status, 409);
  assert.deepEqual(await opt.json(), { ok: false, error: "not-waiting" });
  const stale = await post("/api/answer", { id: "p:0:3", text: "x", requestId: "00000000-0000-4000-8000-000000000000" });
  assert.deepEqual(await stale.json(), { ok: false, error: "changed" }, "pytanie, na które celował widget, już zniknęło");
  assert.equal(sends.length, 2);
  const { post: bare } = await setup(t, { listAgents: () => rows });
  assert.equal((await bare("/api/answer", { id: "p:0:3", text: "x" })).status, 501);
});

test("POST /api/pin: walidacja, wynik haka, PinError → status; bez haka 501", async (t) => {
  const calls: unknown[] = [];
  const { post } = await setup(t, {
    setPin: async (id, patch) => {
      calls.push([id, patch]);
      if (id === "p:0:9") throw new PinError(409, "limit");
      if (id === "p:0:8") throw new PinError(404, "unknown");
      return { id, sessionId: SID, pinned: patch.pinned ?? false, bell: patch.bell ?? false };
    },
  });
  for (const body of [{ id: "p:0:1" }, { id: "p:0:1", pinned: "yes" }, { id: "p:0:1", bell: 1 }, { pinned: true }]) {
    assert.equal((await post("/api/pin", body)).status, 400, JSON.stringify(body));
  }
  assert.equal(calls.length, 0);
  assert.deepEqual(await (await post("/api/pin", { id: "p:0:1", pinned: true })).json(), { ok: true, id: "p:0:1", sessionId: SID, pinned: true, bell: false });
  assert.deepEqual(calls[0], ["p:0:1", { pinned: true }]);
  assert.deepEqual(calls.length, 1);
  const lim = await post("/api/pin", { id: "p:0:9", pinned: true });
  assert.equal(lim.status, 409);
  assert.deepEqual(await lim.json(), { ok: false, error: "limit" });
  assert.equal((await post("/api/pin", { id: "p:0:8", bell: true })).status, 404);
  const { post: bare } = await setup(t);
  assert.equal((await bare("/api/pin", { id: "p:0:1", bell: true })).status, 501);
});

test("POST /api/focus-tab: najpilniejszy agent taba (czeka > skończył > pracuje), fokus bez nowych okien; zły/nieznany tab", async (t) => {
  const rows = [row("p:0:1", "working"), row("p:0:2", "done"), row("p:0:3", "needs"), row("p:0:4", "terminal", { kind: "terminal" })];
  const tabs: DockTabsView = { tabs: [], rowTab: new Map([["p:0:1", "main"], ["p:0:2", "t_aaaaaaa1"], ["p:0:3", "t_aaaaaaa1"], ["p:0:4", "t_aaaaaaa2"]]) };
  const focused: { id: string; open: unknown }[] = [];
  const { post } = await setup(t, { listAgents: () => rows, tabList: () => tabs,
    focusAgent: (id, o) => { focused.push({ id, open: o?.open }); o?.onApp?.("obsidian"); return "focused"; } });
  assert.deepEqual(await (await post("/api/focus-tab", { tabId: "t_aaaaaaa1" })).json(), { ok: true, result: "focused", id: "p:0:3", app: "obsidian" });
  assert.deepEqual(await (await post("/api/focus-tab", { tabId: "t_aaaaaaa2" })).json(), { ok: true, result: "focused", id: "p:0:4", app: "obsidian" }, "tab z samą powłoką");
  assert.deepEqual(focused, [{ id: "p:0:3", open: false }, { id: "p:0:4", open: false }]);
  for (const tabId of ["", "T_AAAAAAA1", "t_aaaa", 5, "main@x"]) assert.equal((await post("/api/focus-tab", { tabId })).status, 400, String(tabId));
  const unknown = await post("/api/focus-tab", { tabId: "t_bbbbbbb1" });
  assert.equal(unknown.status, 404);
  assert.deepEqual(await unknown.json(), { ok: false, error: "unknown-tab" });
  const { post: noTabs } = await setup(t, { listAgents: () => rows });
  assert.deepEqual(await (await noTabs("/api/focus-tab", { tabId: "main" })).json(), { ok: false, error: "no-tabs" });
});

test("peer guard: agent nie przypina, nie odpowiada i nie zgadza się (403); focus-tab bez guardu", async (t) => {
  const rows = [row("p:0:1", "done", { sessionId: SID })];
  let pins = 0, sends = 0;
  const { post, decide, server } = await setup(t, {
    listAgents: () => rows, setPin: async (id) => { pins++; return { id, sessionId: SID, pinned: true, bell: false }; },
    terminalSend: async () => { sends++; return { outcome: "sent", requestId: "r" }; },
    tabList: () => ({ tabs: [], rowTab: new Map([["p:0:1", "main"]]) }), focusAgent: () => "focused",
  }, PeerGuard.fixed("agent"));
  assert.equal((await post("/api/pin", { id: "p:0:1", pinned: true })).status, 403);
  assert.equal((await post("/api/answer", { id: "p:0:1", text: "hej" })).status, 403);
  const pending = decide(permission({ command: "ls" }, "Bash", SID2));
  await pollUntil(() => server.hasPending(SID2));
  assert.equal((await post("/api/permission", { id: `c:${SID2}`, allow: true })).status, 403);
  assert.equal(server.hasPending(SID2), true, "agent nie zatwierdził sobie narzędzia");
  assert.equal(pins + sends, 0);
  assert.equal((await post("/api/focus-tab", { tabId: "main" })).status, 200);
  server.close();
  await pending.catch(() => undefined);
});

test("GET /api/agents i /api/capabilities: `mine` i `widget` tylko z hakiem; stary demon bez pól", async (t) => {
  const rows = [row("p:0:1", "working"), row("c:" + SID, "done", { inPlugin: false, kind: "background" })];
  const { get } = await setup(t, { listAgents: () => rows,
    mineView: (r) => computeMine(r, { now: Date.now(), hideAfterMs: 0, flags: () => ({ pinned: false, bell: false }) }),
    setPin: async (id) => ({ id, sessionId: SID, pinned: false, bell: false }), tabList: () => null });
  const a = await get("/api/agents?monitor=1");
  assert.deepEqual(a.mine, { visible: ["p:0:1"], others: [`c:${SID}`], pinned: [], pins: {}, hideAfterMs: 0, othersWaiting: [], autoBell: [] });
  assert.deepEqual((await get("/api/capabilities")).widget, { mine: true, pin: true, answer: true, permission: true, focusTab: true,
    viewer: true, leaseMs: 20_000 });
  const { get: old, post: oldPost } = await setup(t, { listAgents: () => rows });
  assert.equal("mine" in (await old("/api/agents?monitor=1")), false);
  assert.equal("widget" in (await old("/api/capabilities")), false);
  assert.equal((await oldPost("/api/pin", { id: "p:0:1", bell: true })).status, 501);
});

test("zgoda na Edit (D9): karta niesie angielski nagłówek i cały diff z mostka, nie samą ścieżkę", async (t) => {
  const { server, get, post, decide } = await setup(t);
  const done = decide(permission({ file_path: "/w/a.ts", old_string: "const a = 1;", new_string: "const a = 2;\nconst b = 3;" }, "Edit", SID, "toolu_e1"));
  await pollUntil(() => server.hasPending(SID));
  const a = (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`);
  assert.deepEqual(a.permission, { requestId: a.request.id, tool: "Edit",
    command: "Edit: /w/a.ts · one occurrence\n-const a = 1;\n+const a = 2;\n+const b = 3;", diff: { file: "/w/a.ts", added: 2, removed: 1 } });
  assert.equal((await post("/api/permission", { id: `c:${SID}`, allow: true, requestId: a.permission.requestId })).status, 200);
  assert.equal((await done).hookSpecificOutput.decision.behavior, "allow");
});

// ── Widz widgetu (kontrakt: „rejestracja widza, żeby pytanie nie było zwalniane”) ───────────────────

const WIDGET_VIEWER = "widget-notch-0123456789abcdef";
const EVIDENCE = 120;

test("widz widgetu: bez lease pytanie sesji bez okna wraca do agenta po WINDOW_EVIDENCE_MS („unattended”) — z lease czeka na kartę", async (t) => {
  // Kontrola: nikt nie patrzy, terminal nie potwierdził okna (claude -p / sesja w tle) → `{}` po EVIDENCE.
  const bare = await setup(t, {}, PeerGuard.fixed("human"), { windowEvidenceMs: EVIDENCE });
  const gone = bare.decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID, "toolu_v0"));
  await pollUntil(() => bare.server.hasPending(SID));
  assert.deepEqual(await gone, {}, "bez widza decyzja zwolniona");
  assert.equal(bare.server.hasPending(SID), false);
  // Widget trzyma jawny lease (POST /api/viewer, jak okno Maca i moduł): decyzja przeżywa EVIDENCE i odpowiedź z karty dochodzi.
  const { server, get, post, decide } = await setup(t, {}, PeerGuard.fixed("human"), { windowEvidenceMs: EVIDENCE });
  assert.equal((await post("/api/viewer", { viewerId: WIDGET_VIEWER, ready: true })).status, 200);
  const held = decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID, "toolu_v1"));
  await pollUntil(() => server.hasPending(SID));
  await sleep(EVIDENCE * 3);
  assert.equal(server.hasPending(SID), true, "z widzem widgetu pytanie czeka");
  const q = (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`).question;
  const ok = await post("/api/answer", { id: `c:${SID}`, option: 0, requestId: q.requestId, viewerId: WIDGET_VIEWER });
  assert.deepEqual(await ok.json(), { ok: true, via: "decision" });
  assert.deepEqual((await held).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "A (Recommended)" });
});

test("pytanie oddane bez widza: `terminalQuestion` do przeczytania (bez requestId, nic nie da się wysłać) aż do odpowiedzi w terminalu, końca tury albo nowej decyzji", async (t) => {
  let group: DockAgent["group"] = "needs";
  const { server, get, post, decide } = await setup(t, { listAgents: () => [row(`c:${SID}`, group)] }, PeerGuard.fixed("human"),
    { windowEvidenceMs: EVIDENCE });
  const two = [QUESTION, { question: "Ship?", options: [{ label: "Yes" }, { label: "No" }] }];
  const rowOf = async () => (await get("/api/agents?monitor=1")).agents.find((r: any) => r.id === `c:${SID}`);
  // Hak bez tool_use_id (tak przychodzi PermissionRequest z Claude Code); nikt nie patrzy, terminal nie potwierdza okna.
  const released = decide(permission({ questions: two }, "AskUserQuestion", SID));
  assert.deepEqual(await released, {}, "hook oddany bez odpowiedzi (nigdy zgoda)");
  const a = await rowOf();
  assert.equal("question" in a, false);
  assert.deepEqual(a.terminalQuestion, { text: "Which variant?", header: "Variant",
    options: [{ label: "A (Recommended)", description: "Fast" }, { label: "B" }, { label: "C" }], multi: false, steps: 2 });
  // Odpowiedź z karty nie ma dokąd trafić: usługa jej nie przyjmuje i nic nie otwiera się na nowo.
  const refused = await post("/api/answer", { id: `c:${SID}`, option: 0 });
  assert.equal(refused.status, 409);
  assert.equal(server.hasPending(SID), false);
  // PostToolUse innego (sub)agenta nie zamyka cudzego okna; ten sam — zamyka.
  await post("/hook/observe-lite", { session_id: SID, hook_event_name: "PostToolUse", tool_name: "AskUserQuestion", agent_id: "sub-1" });
  assert.ok((await rowOf()).terminalQuestion, "PostToolUse subagenta nie zdejmuje pytania sesji");
  await post("/hook/observe-lite", { session_id: SID, hook_event_name: "PostToolUse", tool_name: "AskUserQuestion" });
  assert.equal("terminalQuestion" in (await rowOf()), false, "odpowiedź w terminalu zdejmuje pytanie");
  // Koniec tury (Stop) zdejmuje drugie oddane pytanie; wiersz, który już nie czeka, nie dostaje go nigdy.
  const again = decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID));
  assert.deepEqual(await again, {});
  group = "working";
  assert.equal("terminalQuestion" in (await rowOf()), false, "tylko przy wierszu, który czeka");
  group = "needs";
  assert.ok((await rowOf()).terminalQuestion);
  await post("/hook/observe", { session_id: SID, hook_event_name: "Stop", cwd: "/w", transcript_path: "/t.jsonl" });
  assert.equal("terminalQuestion" in (await rowOf()), false, "Stop zdejmuje pytanie");
  // Nowa decyzja tej sesji zastępuje oddane pytanie: karta pokazuje to, na co usługa naprawdę czeka.
  const color = { question: "Which color?", options: [{ label: "Red" }, { label: "Blue" }] };
  assert.deepEqual(await decide(permission({ questions: [color] }, "AskUserQuestion", SID)), {});
  assert.equal((await rowOf()).terminalQuestion.text, "Which color?");
  const bash = decide(permission({ command: "npm test" }, "Bash", SID));
  await pollUntil(() => server.hasPending(SID));
  const b = await rowOf();
  assert.equal("terminalQuestion" in b, false);
  assert.equal(b.permission.command, "npm test");
  assert.equal((await post("/api/permission", { id: `c:${SID}`, allow: false, requestId: b.permission.requestId })).status, 200);
  assert.equal((await bash).hookSpecificOutput.decision.behavior, "deny");
  // Odpowiedź z karty (usługa trzymała hook, bo ktoś patrzył): okna w terminalu już nie ma, karta nie wraca.
  assert.equal((await post("/api/viewer", { viewerId: WIDGET_VIEWER, ready: true })).status, 200);
  const held = decide(permission({ questions: [{ question: "Which size?", options: [{ label: "S" }, { label: "M" }] }] },
    "AskUserQuestion", SID));
  await pollUntil(() => server.hasPending(SID));
  const hq = (await rowOf()).question;
  assert.equal((await post("/api/answer", { id: `c:${SID}`, option: 1, requestId: hq.requestId })).status, 200);
  assert.deepEqual((await held).hookSpecificOutput.decision.updatedInput.answers, { "Which size?": "M" });
  const after = await rowOf();
  assert.equal("terminalQuestion" in after, false, "odpowiedziane z karty nie wraca jako pytanie w terminalu");
  assert.equal("question" in after, false);
});

test("widz widgetu: `viewerId` w /api/answer i /api/permission odnawia lease (także przy odrzuconej akcji); zły → 400", async (t) => {
  const { server, get, post, decide } = await setup(t, {}, PeerGuard.fixed("human"), { windowEvidenceMs: EVIDENCE });
  const health = async () => (await get("/api/health")).viewers;
  assert.equal((await health()).explicit, 0);
  const bad = await post("/api/answer", { id: `c:${SID}`, option: 0, viewerId: "krótki" });
  assert.equal(bad.status, 400);
  assert.deepEqual(await bad.json(), { ok: false, error: "bad viewerId" });
  assert.equal((await health()).explicit, 0, "zły viewerId niczego nie rejestruje");
  // Akcja odrzucona (wiersza nie ma) i tak dowodzi, że ktoś patrzy na kartę.
  assert.equal((await post("/api/permission", { id: `c:${SID}`, allow: true, viewerId: WIDGET_VIEWER })).status, 404);
  assert.equal((await health()).explicit, 1);
  // Następna decyzja (np. druga zgoda w tej samej turze) czeka na kartę mimo braku okna w terminalu.
  const next = decide(permission({ command: "npm test" }, "Bash", SID, "toolu_v2"));
  await pollUntil(() => server.hasPending(SID));
  await sleep(EVIDENCE * 3);
  assert.equal(server.hasPending(SID), true);
  assert.equal((await post("/api/permission", { id: `c:${SID}`, allow: false, viewerId: WIDGET_VIEWER })).status, 200);
  assert.equal((await next).hookSpecificOutput.decision.behavior, "deny");
});

// ── DockCore: trwałość po sessionId, zbiór „moich”, focus-tab ─────────────────────────────────────

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const B = "aaaaaaaa-1111-4222-8333-000000000002";
const C = "aaaaaaaa-1111-4222-8333-000000000003";

function coreFixture(termNoA = 1) {
  const working = { status: "working" as const, reason: null, lastActivityAt: NOW - 1_000, stateChangedAt: NOW - 1_000 };
  return baseFixture("widget-r2", {
    claude: [agent({ sessionId: C, kind: "background", status: "idle", state: "done", cwd: VAULT })],
    transcripts: {
      [A]: transcript({ mtime: NOW - 2_000, lastTool: "Edit a.ts", turns: 2, lastEvent: "tool", lastUserAt: NOW - 60_000 }),
      [B]: transcript({ mtime: NOW - 120_000, lastAssistant: "Gotowe.", turns: 2, lastEvent: "assistant-text" }),
      [C]: transcript({ mtime: NOW - 120_000, lastAssistant: "Gotowe.", turns: 2, lastEvent: "assistant-text" }),
    },
    views: [{ viewNo: 1, active: termNoA, sessions: [
      { id: termNoA, pid: 100 + termNoA, cwd: VAULT, name: "agent A", tracker: working, claudeSessionId: A, tab: { id: "main", name: "Main", order: 0 } },
      { id: 7, pid: 107, cwd: VAULT, name: "agent B", claudeSessionId: B, tab: { id: "t_aaaaaaa1", name: "Widget", order: 1 } },
      { id: 8, pid: 108, cwd: VAULT, name: "zsh", tab: { id: "t_aaaaaaa1", name: "Widget", order: 1 } },
    ] }],
  });
}

test("DockCore: mine z żywych terminali i tła; pin (alias Follow) trwały po sessionId (dockFollow) — po przeładowaniu pluginu nowe id wiersza", async (t) => {
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false };
  const persistence = { load: async () => ({ ...stored }), save: async (f: Record<string, unknown>) => { Object.assign(stored, JSON.parse(JSON.stringify(f))); } };
  const { core } = await coreFromFixture(coreFixture(1), { persistence });
  t.after(() => core.stop());
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async () => (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const post = (path: string, body: unknown) => fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
  const a0 = await get();
  const idA = a0.agents.find((r: any) => r.sessionId === A).id;
  const idB = a0.agents.find((r: any) => r.sessionId === B).id;
  assert.deepEqual(new Set(a0.mine.visible), new Set([idA, idB]));
  assert.deepEqual(a0.mine.others, [`c:${C}`], "sesja w tle w szufladzie Others");
  // Sprzątanie (16.11): próg ciszy listy = `mine.rules.idleMs` (30 min); `settings.mineHideAfterMs` zostaje dla zgodności.
  assert.equal(a0.mine.hideAfterMs, 30 * 60_000);
  assert.equal(a0.mine.rules.idleMs, 30 * 60_000);
  assert.equal(a0.settings.mineHideAfterMs, 4 * 3_600_000);
  const r = await post("/api/pin", { id: idA, pinned: true, bell: true });
  assert.deepEqual(await r.json(), { ok: true, id: idA, sessionId: A, pinned: true, bell: true });
  assert.deepEqual((stored.dockFollow as { items: { key: string }[] }).items.map((x) => x.key), [`agent:${A}`], "klucz = sessionId, nie id wiersza");
  assert.equal(stored.dockPins, undefined, "dockPins nie jest pisane");
  const a1 = await get();
  assert.deepEqual(a1.mine.pinned, [idA]);
  assert.deepEqual(a1.mine.pins, { [idA]: { pinned: true, bell: true } });
  // Sesja bez sessionId (powłoka) → 409 no-session; nieznany wiersz → 404.
  const shell = a1.agents.find((x: any) => x.group === "terminal").id;
  assert.deepEqual(await (await post("/api/pin", { id: shell, pinned: true })).json(), { ok: false, error: "no-session" });
  assert.equal((await post("/api/pin", { id: "p:9:99", pinned: true })).status, 404);
  core.stop();
  // Przeładowanie pluginu: terminal A ma nowy numer (p:0:5), śledzenie wraca z dockFollow.
  const { core: core2 } = await coreFromFixture(coreFixture(5), { persistence });
  t.after(() => core2.stop());
  const server2 = await startDockServer(0, core2, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server2.close());
  const a2 = (await (await fetch(`http://127.0.0.1:${server2.port}/api/agents?monitor=1`)).json()) as any;
  const idA2 = a2.agents.find((x: any) => x.sessionId === A).id;
  assert.notEqual(idA2, idA);
  assert.deepEqual(a2.mine.pins, { [idA2]: { pinned: true, bell: true } });
  assert.deepEqual(a2.mine.pinned, [idA2]);
});

test("DockCore: pięć pinezek zamkniętych sesji w dockPins (migracja §2.4) nie blokuje śledzenia żywych (limit = żywe); zdjęcie i restart bez strat", async (t) => {
  const closedPins: Record<string, unknown> = {};
  for (let n = 1; n <= 5; n++) closedPins[`dddddddd-1111-4222-8333-00000000000${n}`] = { pinned: true, bell: false, at: n };
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false, dockPins: closedPins };
  const persistence = { load: async () => ({ ...stored }), save: async (f: Record<string, unknown>) => { Object.assign(stored, JSON.parse(JSON.stringify(f))); } };
  const { core } = await coreFromFixture(coreFixture(1), { persistence });
  t.after(() => core.stop());
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async () => (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const post = (path: string, body: unknown) => fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
  const a0 = await get();
  assert.deepEqual(a0.mine.pinned, [], "pinezki zamkniętych nie pokazują się w widgecie");
  const idA = a0.agents.find((r: any) => r.sessionId === A).id;
  const idB = a0.agents.find((r: any) => r.sessionId === B).id;
  for (const id of [idA, idB, `c:${C}`]) {
    const r = await post("/api/pin", { id, pinned: true });
    assert.equal(r.status, 200, `pin ${id}`);
  }
  assert.deepEqual(new Set((await get()).mine.pinned), new Set([idA, idB, `c:${C}`]));
  assert.equal((stored.dockFollow as { items: unknown[] }).items.length, 8, "pamięć zamkniętych zostaje");
  assert.deepEqual(stored.dockPins, closedPins, "stary klucz nietknięty");
  assert.equal((await post("/api/pin", { id: idB, pinned: false })).status, 200);
  core.stop();
  const { core: core2 } = await coreFromFixture(coreFixture(1), { persistence });
  t.after(() => core2.stop());
  const server2 = await startDockServer(0, core2, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server2.close());
  const a2 = (await (await fetch(`http://127.0.0.1:${server2.port}/api/agents?monitor=1`)).json()) as any;
  assert.deepEqual(new Set(a2.mine.pinned), new Set([idA, `c:${C}`]), "restart (dockFollow) nie zdejmuje śledzenia żywych");
});

test("DockCore: POST /api/focus-tab → fokus terminala najpilniejszego agenta taba (skończył B przed powłoką)", async (t) => {
  const { core, host } = await coreFromFixture(coreFixture(1));
  t.after(() => core.stop());
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const a = (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const rowB = a.agents.find((r: any) => r.sessionId === B);
  assert.equal(rowB.tabId, "t_aaaaaaa1");
  const r = await fetch(`${base}/api/focus-tab`, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify({ tabId: "t_aaaaaaa1" }) });
  const body = await r.json() as any;
  assert.equal(body.ok, true);
  assert.equal(body.id, rowB.id);
  assert.equal(host.ops("focus").length, 1);
});

// ── WP-REMOTE: `DockServerHandle.local` (furtka telefonu, w procesie) ──────────────────────────────────

test("local.agents() = ciało GET /api/agents?monitor=1 (bez now/serverInstanceId różnic); local.widget odpowiada jak trasa, bez peer guard i NIGDY nie pisze do terminala", async (t) => {
  const sent: unknown[] = [];
  const terminalSend = async (b: unknown): Promise<InputResult> => { sent.push(b); return { outcome: "sent", requestId: "r1" } as InputResult; };
  const rows = [row("p:1:1", "idle", { sessionId: SID2 })];
  // Peer guard odmawia (agent): wariant lokalny go nie pyta, trasa HTTP — tak.
  const { server, get, post, decide } = await setup(t, { listAgents: () => rows, terminalSend }, PeerGuard.fixed("agent"));
  const done = decide(permission({ questions: [QUESTION] }, "AskUserQuestion", SID, "toolu_l1"));
  await pollUntil(() => server.hasPending(SID));
  const http = await get("/api/agents?monitor=1");
  const local = server.local!.agents();
  const strip = (b: any) => ({ ...b, now: 0, agents: b.agents.map((a: any) => ({ ...a, ageMs: 0 })) });
  assert.deepEqual(strip(JSON.parse(JSON.stringify(local))), strip(http));
  assert.equal(local.monitorOnly, true);
  // Trasa HTTP z guardem agenta: 403; lokalnie ta sama akcja przechodzi.
  const q = local.agents.find((a) => a.id === `c:${SID}`)!;
  assert.equal((await post("/api/answer", { id: q.id, option: 1, requestId: q.question!.requestId })).status, 403);
  const stale = await server.local!.widget("/api/answer", { id: q.id, option: 1, requestId: "00000000-0000-4000-8000-000000000000" }, { pid: null, kind: "human", remote: { device: "dev_1" } });
  assert.deepEqual(stale, { status: 409, body: { ok: false, error: "changed" } });
  const ok = await server.local!.widget("/api/answer", { id: q.id, option: 1, requestId: q.question!.requestId }, { pid: null, kind: "human", remote: { device: "dev_1" } });
  assert.deepEqual(ok, { status: 200, body: { ok: true, via: "decision" } });
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "B" });
  // Tekst bez oczekującego pytania: trasa poszłaby do terminala (tu 403 od guardu), lokalnie zawsze 409 not-waiting.
  const text = await server.local!.widget("/api/answer", { id: "p:1:1", text: "hello there" }, { pid: null, kind: "human" });
  assert.deepEqual(text, { status: 409, body: { ok: false, error: "not-waiting" } });
  assert.deepEqual(sent, [], "local.widget nie woła terminalSend");
  assert.deepEqual(await server.local!.widget("/api/permission", { id: "p:1:1", allow: true }, { pid: null, kind: "human" }),
    { status: 409, body: { ok: false, error: "not-waiting" } });
  // Lease widza z furtki: zły viewerId = wyjątek; dobry liczy się jak POST /api/viewer.
  assert.throws(() => server.local!.viewerLease("x", true));
  server.local!.viewerLease("r-dev_0011223344556677", true);
  assert.equal(server.viewerActive?.(), true);
  server.local!.viewerLease("r-dev_0011223344556677", false);
  assert.equal(server.viewerActive?.(), false);
});
