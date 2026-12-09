/** Kropki i lista przy wcięciu = karty wtyczki Obsidiana z agentem (tryb kart). Prawdziwa trasa GET /api/agents na
 *  DockCore z atrapą hosta (FakeHost): pięć kart w dwóch tabach (jedna sama powłoka, jedna bezczynna od 3 godzin) i dwóch
 *  agentów spoza wtyczki (Terminal z pytaniem, sesja w tle). Kolejność kart, nazwy kart, „Others” z czekającym, karencja
 *  hosta przy ponownym połączeniu, zamknięcie karty i zachowanie bez wtyczki. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockAgent } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { awayWatched, computeMine, isCardAgent } from "./mine";
import { CARD_GROUPS_MAX, GROUPS_MAX, mainEligibleFor } from "./groups";
import { effectiveTidyRules } from "./tidy";
import { cardTabName } from "./dock-model";
import { agent, coreFromFixture, NOW, transcript } from "../testing/fixtures";
import { r3Rig, rowId, SID, type Rig } from "../testing/r3-c1-rig";
import { A, B, C, D, E, F, cardsFixture as fixture, MANY_STATES, manyCardsFixture } from "../testing/kropki-karty-fixture";
import type { HostTerminalFact } from "@mc/shared";

const HOUR = 3_600_000;

async function serve(t: { after(fn: () => void): void }, fx = fixture()) {
  const { core, host } = await coreFromFixture(fx);
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { server.close(); core.stop(); });
  const get = async () => (await (await fetch(`http://127.0.0.1:${server.port}/api/agents?monitor=1`)).json()) as any;
  return { core, host, fx, get };
}

test("cardTabName: nazwa karty, także nieblokowana; pusta przy nazwie, która nic nie mówi", () => {
  for (const s of ["Deck review", "Release notes", "process-transcripts 3"]) assert.equal(cardTabName(s), s);
  for (const s of ["", "   ", "zsh 469", "zsh", "bash 2", "claude", "Codex 2", "0a1b2c3d", 'Try "fix lint errors"', "/Users/x/a.png"]) {
    assert.equal(cardTabName(s), "", s);
  }
});

test("tryb kart: lista główna i kropki = karty z agentem w kolejności kart, z nazwami kart; powłoka bez kropki; bezczynna od 3 h zostaje; spoza wtyczki w Others, czekający widoczny", async (t) => {
  const { get } = await serve(t);
  const a = await get();
  const id = (s: string) => a.agents.find((x: any) => x.sessionId === s)?.id;
  const shell = a.agents.find((x: any) => x.id === "p:0:1");
  assert.equal(shell.group, "terminal", "atrapa: karta z samą powłoką");
  // Kolejność kart: tab Main (pozycje 1 i 5), potem tab Docs (pozycje 3 i 4) — nie numery terminali, nie pilność.
  const cards = ["p:0:3", "p:0:9", "p:0:7", "p:0:4"];
  assert.deepEqual([id(A), id(E), id(B), id(C)], cards);
  assert.deepEqual(a.mine.cards, cards);
  assert.deepEqual(a.mine.visible, cards, "lista główna = karty z agentem, bez powłoki");
  assert.ok(["idle", "done"].includes(a.agents.find((x: any) => x.id === "p:0:7").group), "atrapa: karta bez ruchu od 3 h");
  // Nazwy kart: nazwa terminala (także nieblokowana); „zsh 12” nic nie mówi — wiersz zostaje przy swojej nazwie.
  assert.equal(a.mine.cardNames["p:0:3"], "Deck review");
  assert.equal(a.mine.cardNames["p:0:7"], "Release notes");
  assert.equal("p:0:4" in a.mine.cardNames, false);
  assert.equal(a.agents.find((x: any) => x.id === "p:0:3").name, "Review the deck", "agents[].name bez zmian (tablica, telefon)");
  // Kropki: karta = kropka, w kolejności kart; czekający spoza wtyczki w kropce „reszty”.
  assert.deepEqual([a.groups.source, a.groups.setting], ["agents", "agents"]);
  const items = a.groups.items.map((x: any) => [x.id, x.name]);
  const cardName = (rowId: string) => a.mine.cardNames[rowId] ?? a.agents.find((x: any) => x.id === rowId).name;
  assert.deepEqual(items, [[`agent:${A}`, "Deck review"], [`agent:${E}`, "Site copy"], [`agent:${B}`, "Release notes"], [`agent:${C}`, cardName("p:0:4")],
    ["rest", "Outside Obsidian"]]);
  assert.deepEqual(a.groups.items.at(-1).agents, [`c:${D}`]);
  assert.equal(a.agents.find((x: any) => x.id === "p:0:3").groupId, `agent:${A}`);
  // Spoza wtyczki: w Others; pytanie z Terminala dalej w `othersWaiting` (wcięcie bierze je do listy i karty).
  assert.deepEqual(new Set(a.mine.others), new Set([`c:${D}`, `c:${F}`]));
  assert.deepEqual(a.mine.othersWaiting, [`c:${D}`], "pytanie agenta spoza wtyczki widoczne");
  assert.equal(a.agents.find((x: any) => x.id === `c:${D}`).group, "needs");
  // Bez trybu kart te same wiersze: bezczynna od 3 h karta schodzi z listy głównej (dzisiejsze reguły).
  const plain = computeMine(a.agents as DockAgent[], { now: NOW, rules: a.mine.rules, flags: () => ({ pinned: false, bell: false }) });
  assert.equal(plain.visible.includes("p:0:7"), false);
  assert.equal(plain.cards, undefined);
});

test("tryb kart: zamknięcie karty usuwa kropkę; karencja hosta (reconnecting) nie przestawia listy; po karencji — reguły bez wtyczki", async (t) => {
  const { host, fx, get } = await serve(t);
  const before = await get();
  // Ponowne połączenie hosta: rejestr trzyma ostatnią migawkę faktów z `reconnecting` (HOST_TIMING.graceMs).
  const live = host.terminals.bind(host);
  let mode: "live" | "grace" | "gone" = "grace";
  host.terminals = (): HostTerminalFact[] => mode === "gone" ? [] : live().map((f) => mode === "grace" ? { ...f, reconnecting: true } : f);
  const grace = await get();
  assert.deepEqual([grace.mine.visible, grace.mine.cards], [before.mine.visible, before.mine.cards], "lista bez przetasowania");
  assert.deepEqual(grace.groups.items.map((x: any) => x.id), before.groups.items.map((x: any) => x.id), "kropki bez przetasowania");
  mode = "live";
  // Zamknięta karta (terminal zniszczony): jej kropka i wiersz znikają.
  fx.views[0].sessions = fx.views[0].sessions.map((s) => (s.id === 9 ? { ...s, destroyed: true } : s));
  const closed = await get();
  assert.deepEqual(closed.mine.cards, ["p:0:3", "p:0:7", "p:0:4"]);
  assert.equal(closed.groups.items.some((x: any) => x.id === `agent:${E}`), false);
  // Host zniknął po karencji: bez kart (zachowanie bez wtyczki).
  mode = "gone";
  const gone = await get();
  assert.equal(gone.mine.cards, undefined);
  assert.equal(gone.mine.cardNames, undefined);
  assert.equal(gone.agents.some((x: any) => x.id.startsWith("p:")), false);
});

test("bez hosta wtyczki: computeMine z pustą listą kart = bez kart (zero zmian dla osoby bez Obsidiana); wiersze `c:` nigdy nie są kartą", () => {
  const row = (id: string, group: DockAgent["group"], over: Partial<DockAgent> = {}): DockAgent => ({ id, sessionId: id.slice(2), name: id, glyphSvg: "",
    group, kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: false,
    active: false, workflows: [], where: "Terminal · ttys001", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
    lastActive: NOW - 1_000, ...over } as DockAgent);
  const rows = [row(`c:${A}`, "working"), row(`c:${B}`, "needs"), row(`c:${C}`, "idle", { lastActive: NOW - 3 * HOUR })];
  const flags = () => ({ pinned: false, bell: false });
  const base = computeMine(rows, { now: NOW, hideAfterMs: HOUR, flags });
  assert.deepEqual(computeMine(rows, { now: NOW, hideAfterMs: HOUR, flags, cards: [] }), base);
  assert.deepEqual(computeMine(rows, { now: NOW, hideAfterMs: HOUR, flags, cards: rows.map((a) => a.id) }), base, "id spoza kart wtyczki nie włącza trybu kart");
  assert.equal(rows.some(isCardAgent), false);
});

test("tryb kart: śledzony agent spoza wtyczki zostaje na liście głównej za kartami", async (t) => {
  const { core, get } = await serve(t);
  await core.setFollow(`c:${D}`, true);
  const a = await get();
  assert.deepEqual(a.mine.visible, ["p:0:3", "p:0:9", "p:0:7", "p:0:4", `c:${D}`]);
  assert.deepEqual(a.mine.followed, [`c:${D}`]);
  assert.deepEqual(a.mine.cards, ["p:0:3", "p:0:9", "p:0:7", "p:0:4"]);
});

/** Agent spoza wtyczki (Terminal) w atrapie `r3Rig`: praca od `at` i koniec tury (`ask` = pytanie). */
function outside(r: Rig, sid: string, pid: number, opts: { kind?: "interactive" | "background" } = {}) {
  r.f.hosts[pid] = { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: `/dev/ttys0${pid % 100}`, chain: [pid, 2000, 1999] };
  const set = (status: "busy" | "idle" | "waiting", state: "working" | "done" | "blocked", tr: Parameters<typeof transcript>[0]) => {
    r.f.claude = [...r.f.claude.filter((a) => a.sessionId !== sid),
      agent({ sessionId: sid, pid, status, state, waitingFor: status === "waiting" ? "input" : null, cwd: "/Users/x/projects/api", kind: opts.kind ?? "interactive" })];
    r.f.transcripts[sid] = transcript(tr);
  };
  return {
    work: (at: number) => { set("busy", "working", { mtime: at, firstUser: "Add pagination", lastTool: "Edit api.ts", lastUserAt: at - 500, turns: 3, lastEvent: "tool" }); r.f.now = at; },
    finish: (at: number, ask = false) => {
      set(ask ? "waiting" : "idle", ask ? "blocked" : "done", ask
        ? { mtime: at, firstUser: "Add pagination", lastAssistant: "Page size 20 or 50?", question: "Page size 20 or 50?", turns: 3, lastEvent: "assistant-text" }
        : { mtime: at, firstUser: "Add pagination", lastAssistant: "Done.", turns: 3, lastEvent: "assistant-text" });
      r.f.now = at + 500;
    },
  };
}

/** Nieobecność i powrót na DockCore (`ownerIdle`): agent spoza wtyczki X kończy długą turę, Y zadaje pytanie,
 *  sesja w tle Z kończy turę. Zwraca kartę powrotu i migawkę `mine`. */
async function awayScenario(t: { after(fn: () => void): void }, plugin: boolean) {
  let idle: number | null = 1_000;
  const r = await r3Rig(t, [{ n: 1 }], { ownerIdle: async () => idle });
  if (!plugin) r.host.terminals = () => [];
  const sampler = (r.core as unknown as { idle: { settle(): Promise<void> } }).idle;
  const read = async () => { r.rows(); await sampler.settle(); r.rows(); return r.core.awayView()!; };
  const [x, y, z] = [outside(r, SID(21), 2101), outside(r, SID(22), 2102), outside(r, SID(23), 2103, { kind: "background" })];
  x.work(NOW + 1_000); y.work(NOW + 1_000); z.work(NOW + 1_000);
  assert.equal((await read()).state, "present");
  idle = 400_000;
  r.setNow(NOW + 10_000);
  assert.equal((await read()).state, "away");
  x.finish(NOW + 120_000);
  y.finish(NOW + 121_000, true);
  z.finish(NOW + 122_000);
  r.rows();
  r.setNow(NOW + 130_000);
  r.rows();
  idle = 500;
  r.setNow(NOW + 140_000);
  const back = await read();
  const a = r.core.listAgents();
  const mine = (r.core as unknown as { mineView(rows: DockAgent[]): ReturnType<typeof computeMine> }).mineView(a);
  return { back, mine, id: (sid: string) => a.find((row) => row.sessionId === sid)?.id };
}

test("karta powrotu w trybie kart: koniec tury i pytanie agenta spoza wtyczki (z „Others”) są w podsumowaniu; sesja w tle nie", async (t) => {
  const { back, mine, id } = await awayScenario(t, true);
  assert.deepEqual(mine.cards, [rowId(1)], "atrapa: tryb kart");
  assert.equal(mine.visible.includes(id(SID(21))!), false, "atrapa: agent spoza wtyczki w „Others”");
  assert.equal(back.state, "returned");
  assert.deepEqual(back.finished, [id(SID(21))]);
  assert.deepEqual(back.waiting, [id(SID(22))]);
  assert.equal(back.finished.includes(id(SID(23))!), false, "sesja w tle poza kartą powrotu");
});

test("karta powrotu bez wtyczki: wynik jak dotąd (lista główna); awayWatched bez kart = mine.visible", async (t) => {
  const { back, mine, id } = await awayScenario(t, false);
  assert.equal(mine.cards, undefined);
  assert.deepEqual(back.finished, [id(SID(21))]);
  assert.deepEqual(back.waiting, [id(SID(22))]);
  const rows = [{ id: "c:x", kind: "interactive" } as DockAgent];
  const view = { visible: ["a"], others: ["c:x"], pinned: [], pins: {}, hideAfterMs: 0, othersWaiting: [], autoBell: [] };
  assert.equal(awayWatched(rows, view), view.visible);
});

test("tryb kart: stare pytanie natywnego Codexa zostaje w „Others” wg pierwotnej kwalifikacji; stare pytanie z Terminala (źródło tabów) wypada", () => {
  const row = (id: string, group: DockAgent["group"], over: Partial<DockAgent> = {}): DockAgent => ({ id, sessionId: id.slice(2), name: id, glyphSvg: "",
    group, kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"),
    active: false, workflows: [], where: "Terminal · ttys001", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
    lastActive: NOW - 1_000, ...over } as DockAgent);
  const old = 30 * HOUR;
  const card = row("p:0:1", "working");
  const codex = row(`x:${A}`, "needs", { provider: "codex", ageMs: old, lastActive: NOW - old });
  const term = row(`c:${B}`, "needs", { ageMs: old, lastActive: NOW - old });
  const rules = effectiveTidyRules(undefined);
  const flags = () => ({ pinned: false, bell: false });
  const m = computeMine([card, codex, term], { now: NOW, rules, flags, mainEligible: mainEligibleFor("obsidian-tabs"), cards: [card.id] });
  assert.deepEqual(m.cards, [card.id], "atrapa: tryb kart");
  assert.equal(m.others.includes(codex.id), true, "pytanie Codexa nie wypada z wieku");
  assert.equal((m.stale ?? []).includes(codex.id), false);
  assert.deepEqual(m.othersWaiting, [codex.id]);
  assert.equal(m.others.includes(term.id), false, "pytanie spoza listy głównej: reguła wieku jak dotąd");
  // Bez kart ta sama kwalifikacja: Codex na liście głównej, Terminal poza.
  const plain = computeMine([codex, term], { now: NOW, rules, flags, mainEligible: mainEligibleFor("obsidian-tabs") });
  assert.deepEqual([plain.visible, plain.others], [[codex.id], []]);
});

test("POST /api/focus-group: kropka karty bez sesji (id p:<widok>:<terminal>) skacze do tej karty", async (t) => {
  const { core } = await coreFromFixture(fixture());
  const list = core.listAgents.bind(core);
  // Wiersz karty bez sesji (np. agent rozpoznany tylko z ekranu terminala): kropka ma id wiersza.
  core.listAgents = () => list().map((a) => (a.id === "p:0:7" ? { ...a, sessionId: null } : a));
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { server.close(); core.stop(); });
  const a = await (await fetch(`http://127.0.0.1:${server.port}/api/agents?monitor=1`)).json() as any;
  assert.ok(a.groups.items.some((g: any) => g.id === "p:0:7"), JSON.stringify(a.groups.items.map((g: any) => g.id)));
  const res = await fetch(`http://127.0.0.1:${server.port}/api/focus-group`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: "p:0:7" }) });
  const body = await res.json() as any;
  assert.deepEqual([res.status, body.ok, body.id, body.result], [200, true, "p:0:7", "focused"]);
  const miss = await fetch(`http://127.0.0.1:${server.port}/api/focus-group`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: "p:0:99" }) });
  assert.equal(miss.status, 404);
});

test("12 kart z agentem: kropek do CARD_GROUPS_MAX w kolejności kart, czekający spoza wtyczki w kropce reszty; bez wtyczki i przy jawnych projektach dawny limit", async (t) => {
  const { core, host, get } = await serve(t, manyCardsFixture(12));
  const a = await get();
  assert.equal(a.mine.cards.length, 12);
  assert.equal(a.groups.max, CARD_GROUPS_MAX);
  const items = a.groups.items as any[];
  assert.equal(items.length, CARD_GROUPS_MAX);
  assert.deepEqual(items.at(-1).id, "rest");
  assert.equal(items.at(-1).agents.includes(`c:${D}`), true, "pytanie spoza wtyczki w kropce reszty");
  // Kropki w kolejności kart (podciąg `mine.cards`); wypada jedna karta — bezczynna, od końca.
  const rowOf = (g: any) => g.agents[0];
  const shown = items.slice(0, -1).map(rowOf);
  assert.deepEqual(shown, a.mine.cards.filter((id: string) => shown.includes(id)));
  const dropped = a.mine.cards.filter((id: string) => !shown.includes(id));
  assert.deepEqual(dropped, [a.mine.cards[11]], "ostatnia karta bez czekania i pracy");
  assert.equal(["needs", "working"].includes(MANY_STATES[11]), false);
  // Jawne projekty: kropki projektów, dawny limit.
  await core.setSettings({ dotsSource: "projects" });
  const proj = await get();
  assert.deepEqual([proj.groups.source, proj.groups.max], ["projects", GROUPS_MAX]);
  await core.setSettings({ dotsSource: "agents" });
  // Bez wtyczki (ten sam stan bez hosta): kropki agentów, dawny limit.
  host.terminals = () => [];
  const plain = await get();
  assert.equal(plain.mine.cards, undefined);
  assert.deepEqual([plain.groups.source, plain.groups.max], ["agents", GROUPS_MAX]);
  assert.ok(plain.groups.items.length <= GROUPS_MAX);
});

test("więcej kart niż kropek: zostają czekające i pracujące, potem najwcześniejsze pozostałe; kolejność kart zachowana", async (t) => {
  const { get } = await serve(t, manyCardsFixture(14));
  const a = await get();
  const items = a.groups.items as any[];
  assert.equal(a.mine.cards.length, 14);
  assert.equal(items.length, CARD_GROUPS_MAX);
  assert.equal(items.at(-1).id, "rest");
  const shown: string[] = items.slice(0, -1).map((g) => g.agents[0]);
  const group = (id: string) => a.agents.find((x: any) => x.id === id).group;
  // Czekające i pracujące zawsze mają kropkę; resztę miejsc biorą pozostałe karty od początku kolejności kart.
  const urgent = a.mine.cards.filter((id: string) => ["needs", "working"].includes(group(id)));
  for (const id of urgent) assert.ok(shown.includes(id), `${id} (${group(id)}) ma kropkę`);
  const calm = a.mine.cards.filter((id: string) => !urgent.includes(id));
  assert.deepEqual(shown.filter((id) => !urgent.includes(id)), calm.slice(0, CARD_GROUPS_MAX - 1 - urgent.length));
  assert.deepEqual(shown, a.mine.cards.filter((id: string) => shown.includes(id)), "kolejność kart");
});
