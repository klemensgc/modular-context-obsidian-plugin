/** Kontrakt tabów widgetu (14.11): `dockTabs` (czysta funkcja), sanitizacja pól tabów w faktach hosta,
 *  GET /api/agents na prawdziwym serwerze z DockCore (pole `tabs`, `tabId` na wierszach, zgodność wstecz)
 *  i plik wzorcowy `fixtures/api-tabs.json` dla aplikacji (widget przy wcięciu). */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { HostTerminalFact } from "@mc/shared";
import { dockTabs, rowTabState } from "./dock-tabs";
import { startDockServer, type DockAgent } from "./dock-server";
import { sanitizeFact, termIdPattern, cleanFactTabName } from "../host-wire";
import { agent, baseFixture, coreFromFixture, transcript, VAULT, NOW } from "../testing/fixtures";

function fact(view: number, termNo: number, tab?: { id: string; name?: string; order?: number }, over: Partial<HostTerminalFact> = {}): HostTerminalFact {
  return {
    termId: `obsidian:i1:${view + 1}:${termNo}`, view: { index: view, count: 1 }, slot: { termNo, index: termNo, count: 9 },
    ptyPid: 100 + termNo, stdinWritable: true, cwd: "/v", name: `zsh ${termNo}`, nameLocked: false, skill: null, glyphSvg: "",
    active: false, lastStdoutAt: 0, lastLine: "", tracker: null, boundSessionId: null, inputRev: 0, editorEmpty: true,
    sending: false, provider: "claude",
    ...(tab ? { tabId: tab.id, tabName: tab.name ?? (tab.id === "main" ? "Main" : "Tab"), tabOrder: tab.order ?? 0 } : {}),
    ...over,
  };
}

function row(id: string, group: DockAgent["group"], over: Partial<DockAgent> = {}): DockAgent {
  return { id, name: id, glyphSvg: "", group, kind: id.startsWith("p:") ? "interactive" : "background", detail: { kind: "doing", text: "" },
    meta: "", certainty: null, ageMs: null, elapsedMs: null, inPlugin: id.startsWith("p:"), active: false, workflows: [], where: "",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}

const MAIN = { id: "main", name: "Main", order: 0 };
const T1 = { id: "t_aaaaaaa1", name: "Backlog", order: 1 };
const T2 = { id: "t_aaaaaaa2", name: "Widget", order: 2 };

// ── dockTabs ────────────────────────────────────────────────────────────────────────────────────

test("dockTabs: stan najpilniejszy (needs > stuck > working > done > idle), open = otwarte terminale agentów", () => {
  const facts = [fact(0, 1, MAIN), fact(0, 2, MAIN), fact(0, 3, T1), fact(0, 4, T1), fact(0, 5, T1), fact(0, 6, T2), fact(0, 7, T2)];
  const rows = [
    row("p:0:1", "working"), row("p:0:2", "done"),
    row("p:0:3", "needs", { detail: { kind: "error", text: "Build failed" } }), row("p:0:4", "working"), row("p:0:5", "needs", { detail: { kind: "answer", text: "?" } }),
    row("p:0:6", "needs", { detail: { kind: "doing", text: "" }, verdict: "stuck" }), row("p:0:7", "idle"),
  ];
  const v = dockTabs(facts, rows)!;
  assert.deepEqual(v.tabs, [
    { id: "main", name: "Main", order: 0, state: "working", open: 2 },
    { id: "t_aaaaaaa1", name: "Backlog", order: 1, state: "needs", open: 3 },
    { id: "t_aaaaaaa2", name: "Widget", order: 2, state: "stuck", open: 2 },
  ]);
  assert.equal(v.rowTab.get("p:0:3"), "t_aaaaaaa1");
});

test("dockTabs: sesje spoza terminali (c:), zamknięte, puste i zwykłe powłoki nie liczą się; tab z samymi powłokami = idle, open 0", () => {
  const facts = [fact(0, 1, MAIN), fact(0, 2, MAIN), fact(0, 3, T1)];
  const rows = [
    row("p:0:1", "terminal"), row("p:0:2", "done", { empty: true }), row("p:0:3", "done"),
    // Piętnaście sesji poza terminalami (tło, Terminal.app, zamknięty terminal Obsidiana) i z pamięci sesji.
    ...Array.from({ length: 10 }, (_, i) => row(`c:bg-${i}`, "done")),
    ...Array.from({ length: 5 }, (_, i) => row(`c:closed-${i}`, "needs", { closed: true })),
  ];
  const v = dockTabs(facts, rows)!;
  assert.deepEqual(v.tabs.map((t) => [t.id, t.state, t.open]), [["main", "idle", 0], ["t_aaaaaaa1", "done", 1]]);
  assert.equal(v.tabs.reduce((n, t) => n + t.open, 0), 1, "żadna sesja spoza terminali nie trafia do liczników");
  assert.equal([...v.rowTab.keys()].some((k) => k.startsWith("c:")), false);
});

test("dockTabs: wiersz zniknął (archiwum tablicy) → liczy się, gdy fakt ma sesję albo tracker, stan idle", () => {
  const tracker = { status: "to-review" as const, reason: null, lastActivityAt: 1, stateChangedAt: 1 };
  const facts = [fact(0, 1, MAIN, { boundSessionId: "sid-1" }), fact(0, 2, MAIN, { tracker }), fact(0, 3, MAIN)];
  assert.deepEqual(dockTabs(facts, [])!.tabs, [{ id: "main", name: "Main", order: 0, state: "idle", open: 2 }]);
});

test("dockTabs: kolejność widok → tabOrder → pierwsze wystąpienie; ten sam tabId w dwóch widokach → id z sufiksem widoku", () => {
  const facts = [fact(1, 1, MAIN), fact(0, 9, { ...T2, order: 2 }), fact(0, 8, { ...T1, order: 1 }), fact(0, 7, MAIN), fact(1, 2, { id: "t_bbbbbbb1", name: "Drugi" })];
  const rows = facts.map((f) => row(`p:${f.view.index}:${f.slot.termNo}`, "working"));
  const v = dockTabs(facts, rows)!;
  assert.deepEqual(v.tabs.map((t) => [t.id, t.name, t.order]), [
    ["main@0", "Main", 0], ["t_aaaaaaa1", "Backlog", 1], ["t_aaaaaaa2", "Widget", 2], ["main@1", "Main", 3], ["t_bbbbbbb1", "Drugi", 4],
  ]);
});

test("dockTabs: zgodność wstecz — żaden fakt bez tabId (stary plugin) albo brak hostów → null", () => {
  assert.equal(dockTabs([fact(0, 1), fact(0, 2)], [row("p:0:1", "working")]), null);
  assert.equal(dockTabs([], [row("c:x", "done")]), null);
});

test("rowTabState: needs ze stuck/error w detail albo werdykcie = stuck; idle i nieznane = idle; powłoka/zamknięty = null", () => {
  assert.equal(rowTabState(row("p:0:1", "needs", { detail: { kind: "stuck", text: "" } })), "stuck");
  assert.equal(rowTabState(row("p:0:1", "needs", { verdict: "error" })), "stuck");
  assert.equal(rowTabState(row("p:0:1", "needs", { detail: { kind: "confirm", text: "" } })), "needs");
  assert.equal(rowTabState(row("p:0:1", "idle")), "idle");
  assert.equal(rowTabState(row("p:0:1", "terminal")), null);
  assert.equal(rowTabState(row("p:0:1", "working", { closed: true })), null);
});

// ── sanitizeFact: pola tabów ────────────────────────────────────────────────────────────────────

test("sanitizeFact: tabId tylko main | t_ + 8 [0-9a-z]; nazwa bez sterujących ≤ 15 punktów kodowych; tabOrder całkowity ≥ 0", () => {
  const RE = termIdPattern("obsidian", "i1");
  const base = fact(0, 1);
  const ok = sanitizeFact({ ...base, tabId: "t_abc12345", tabName: "Bardzo długa nazwa taba z ogonem", tabOrder: 3 }, RE)!;
  assert.deepEqual([ok.tabId, ok.tabName, ok.tabOrder], ["t_abc12345", "Bardzo długa n…", 3]);
  assert.ok(Array.from(ok.tabName!).length <= 15);
  for (const bad of ["T_ABC12345", "t_abc1234", "main2", "../x", 7, null]) {
    const f = sanitizeFact({ ...base, tabId: bad, tabName: "x", tabOrder: 1 }, RE)!;
    assert.equal("tabId" in f || "tabName" in f || "tabOrder" in f, false, String(bad));
  }
  const ctrl = sanitizeFact({ ...base, tabId: "main", tabName: "A\u0000 B\n", tabOrder: -1 }, RE)!;
  assert.deepEqual([ctrl.tabName, "tabOrder" in ctrl], ["A B", false]);
  assert.equal(sanitizeFact({ ...base, tabId: "main" }, RE)!.tabName, "Main");
  assert.equal(cleanFactTabName("   ", "t_00000000"), "Tab");
  assert.equal(cleanFactTabName("😀".repeat(20), "main"), "😀".repeat(14) + "…");
  assert.equal("tabId" in sanitizeFact(base, RE)!, false, "stary plugin: fakt bez pól tabów");
});

// ── GET /api/agents na prawdziwym serwerze ──────────────────────────────────────────────────────

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const B = "bbbbbbbb-1111-4222-8333-000000000002";

async function serveCore(t: { after(fn: () => void): void }, withTabs: boolean) {
  const working = { status: "working" as const, reason: null, lastActivityAt: NOW - 1_000, stateChangedAt: NOW - 1_000 };
  const tab = (t: typeof MAIN) => (withTabs ? { tab: t } : {});
  const fx = baseFixture("tabs-http", {
    // B działa poza terminalami (tło) — nie może trafić do żadnego taba.
    claude: [agent({ sessionId: B, kind: "background", status: "idle", state: "done", cwd: VAULT })],
    transcripts: { [B]: transcript({ mtime: NOW - 120_000, lastAssistant: "Gotowe.", turns: 2, lastEvent: "assistant-text" }) },
    views: [{ viewNo: 1, active: 1, sessions: [
      { id: 1, pid: 101, cwd: VAULT, name: "agent 1", tracker: working, ...tab(MAIN) },
      { id: 2, pid: 102, cwd: VAULT, name: "zsh 2", ...tab(MAIN) },
      { id: 3, pid: 103, cwd: VAULT, name: "agent 3", tracker: working, claudeSessionId: A, ...tab(T1) },
    ] }],
  });
  const { core } = await coreFromFixture(fx);
  t.after(() => core.stop());
  const server = await startDockServer(0, core);
  t.after(() => server.close());
  const r = await fetch(`http://127.0.0.1:${server.port}/api/agents?monitor=1`);
  return (await r.json()) as any;
}

test("GET /api/agents: pole tabs z żywych terminali, tabId na wierszach p:, sesja w tle poza tabami", async (t) => {
  const a = await serveCore(t, true);
  assert.ok(Array.isArray(a.tabs));
  for (const tab of a.tabs) assert.deepEqual(Object.keys(tab).sort(), ["id", "name", "open", "order", "state"]);
  assert.deepEqual(a.tabs.map((x: any) => [x.id, x.name, x.order]), [["main", "Main", 0], ["t_aaaaaaa1", "Backlog", 1]]);
  const byId = new Map<string, any>(a.agents.map((r: any) => [r.id, r]));
  assert.equal(byId.get("p:0:1").tabId, "main");
  assert.equal(byId.get("p:0:3").tabId, "t_aaaaaaa1");
  assert.ok(byId.has(`c:${B}`), "sesja w tle jest wierszem tablicy");
  assert.equal("tabId" in byId.get(`c:${B}`), false);
  // open = terminale agentów (bez powłoki zsh 2, bez sesji w tle); stan zgodny z wierszami.
  const expectOpen = (tabId: string) => a.agents.filter((r: any) => r.tabId === tabId && r.group !== "terminal" && !r.empty && !r.closed).length;
  for (const tab of a.tabs) assert.equal(tab.open, expectOpen(tab.id), tab.id);
  assert.deepEqual(a.tabs, [
    { id: "main", name: "Main", order: 0, state: "working", open: 1 },
    { id: "t_aaaaaaa1", name: "Backlog", order: 1, state: "working", open: 1 },
  ]);
  assert.equal(byId.get(`c:${B}`).group, "done", "skończona sesja w tle: dziś kropka „+N” widgetu, w tabach — nic");
});

test("GET /api/agents: stary plugin (fakty bez tabId) → brak pola tabs i brak tabId na wierszach", async (t) => {
  const a = await serveCore(t, false);
  assert.equal("tabs" in a, false);
  assert.equal(a.agents.some((r: any) => "tabId" in r), false);
});

// ── Plik wzorcowy dla aplikacji ─────────────────────────────────────────────────────────────────

test("fixtures/api-tabs.json = wynik dockTabs dla zapisanych faktów i wierszy (kształt `tabs[]` w GET /api/agents)", (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const file = JSON.parse(readFileSync(join(root, "src/core/fixtures/api-tabs.json"), "utf8"));
  const facts = [fact(0, 1, MAIN), fact(0, 2, MAIN), fact(0, 3, T1), fact(0, 4, T1), fact(0, 5, T2), fact(0, 6, { id: "t_aaaaaaa3", name: "Shell", order: 3 })];
  const rows = [
    row("p:0:1", "working"), row("p:0:2", "done"),
    row("p:0:3", "needs", { detail: { kind: "answer", text: "Merge?" } }), row("p:0:4", "working"),
    row("p:0:5", "needs", { detail: { kind: "error", text: "Build failed" } }),
    row("p:0:6", "terminal"),
    row("c:background-1", "done"), row("c:closed-1", "needs", { closed: true }),
  ];
  assert.deepEqual(file.tabs, dockTabs(facts, rows)!.tabs, "odśwież plik z wyniku testu, jeśli zmieniła się reguła");
});
