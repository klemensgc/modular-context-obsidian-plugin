/** Pytanie agenta z prawdziwego Claude Code: zarejestrowane zdarzenia hooków (`fixtures/claude-2.1.329-pytanie.json`,
 *  Claude Code 2.1.329 w trybie auto, hooki z instalatora usługi) odtworzone na PRAWDZIWEJ drodze: DockCore + serwer
 *  tablicy + mostek, ciała hooków wysłane na /hook/observe, /hook/observe-lite i trzymany /hook/decide. Lista sesji CLI
 *  ma kształt `claude agents --json --all` tej wersji (interaktywna: `status` busy | idle, bez `state` i `waitingFor`).
 *
 *  Sprawdza to, czego widget potrzebuje, żeby pokazać pytanie pod wcięciem od razu: wiersz `needs` z `question` (treść,
 *  opcje, liczba pytań) i wpis w `asks` także dla agenta, którego nikt nie śledzi i którego tura trwa 2 s (alarmów
 *  wtedy nie ma); po odpowiedzi w terminalu oba znikają, hook dostaje `{}` (nigdy zgody). Koniec tej krótkiej tury
 *  zostawia wiersz `done` (zielona kropka) z folderem i czasem ostatniej aktywności. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import type { DockCoreDeps } from "../dock-core";
import { agent, baseFixture, coreFromFixture, transcript } from "../testing/fixtures";
import FIXTURE from "./fixtures/claude-2.1.329-pytanie.json";
import CARD from "./fixtures/claude-2.1.329-widget-odpowiedz.json";

interface Recorded { t: number; route: string; body: Record<string, unknown> }
interface Run { sessionId: string; cwd: string; events: Recorded[] }
const RUNS = FIXTURE.runs as unknown as Record<"one-question" | "two-questions" | "manual-bash-then-question" | "auto-background-command", Run>;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function until(check: () => Promise<boolean>, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}
const HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1", "X-MC-Term-Program": "Apple_Terminal" };

async function rig(t: { after(fn: () => void): void }, run: Run, title: string, opts: { windowEvidenceMs?: number } = {}) {
  const base = Date.now();
  // Wiersz z `claude agents --json --all` (2.1.329): tytuł sesji w `name`, stan tylko w `status`.
  const f = baseFixture("pytanie-prawdziwe", {
    now: base,
    claude: [agent({ sessionId: run.sessionId, name: title, kind: "interactive", state: null, status: "idle", cwd: run.cwd,
      pid: 4100, startedAt: base - 1_000 })],
    transcripts: { [run.sessionId]: transcript({ mtime: base - 1_000, turns: 0 }) },
  });
  let port = 0;
  const startServer = (async (_p, hooks, options) => {
    const s = await startDockServer(0, hooks, { ...options, peerGuard: PeerGuard.fixed("human"), ...opts });
    port = s.port;
    return s;
  }) as DockCoreDeps["startServer"];
  const { core } = await coreFromFixture(f, { startServer, claudeBin: null });
  t.after(() => core.stop());
  const url = (p: string) => `http://127.0.0.1:${port}${p}`;
  const held: Promise<unknown>[] = [];
  const agents = async () => (await fetch(url("/api/agents?monitor=1"))).json() as Promise<any>;
  let sent = 0;
  let promptAt: number | null = null;
  /** Zdarzenia z `t ≤ untilMs` w nagranej kolejności; zegar DockCore idzie za czasem nagrania. */
  const replay = async (untilMs: number, skip: (e: Recorded) => boolean = () => false) => {
    while (sent < run.events.length && run.events[sent].t <= untilMs) {
      const e = run.events[sent++];
      if (skip(e)) continue;
      f.now = base + e.t;
      const ev = e.body.hook_event_name;
      // Lista sesji CLI jak w 2.1.329: busy od polecenia do końca tury. Transkrypt pisze Claude Code tuż przed hookiem,
      // więc jego czas idzie z zegarem hooków (czas odbioru w usłudze), nie z zegarem nagrania.
      if (ev === "UserPromptSubmit" || ev === "Stop") {
        f.claude = f.claude.map((a) => (a.sessionId === run.sessionId ? { ...a, status: ev === "Stop" ? "idle" : "busy" } : a));
      }
      // Czytnik transkryptu nie liczy <task-notification> jako promptu człowieka (`lastUserAt` się nie przesuwa).
      if (ev === "UserPromptSubmit" && !String(e.body.prompt ?? "").startsWith("<task-notification>")) promptAt = Date.now();
      if (ev === "UserPromptSubmit" || ev === "PermissionRequest" || ev === "Stop") {
        f.transcripts[run.sessionId] = transcript({ mtime: Date.now(), turns: 1, lastUserAt: promptAt,
          lastEvent: ev === "Stop" ? "assistant-text" : ev === "PermissionRequest" ? "tool" : "user",
          lastTool: ev === "PermissionRequest" ? String(e.body.tool_name) : "", lastAssistant: ev === "Stop" ? "Got it." : "" });
      }
      const r = fetch(url(e.route), { method: "POST", headers: HEADERS, body: JSON.stringify(e.body) }).then((x) => x.json());
      if (e.route !== "/hook/decide") { await r; continue; }
      // Claude Code trzyma połączenie decyzji; po zamknięciu usługi w sprzątaniu testu zostaje zerwane.
      held.push(r.catch(() => "closed"));
      await until(async () => (await agents()).agents.some((a: any) => a.sessionId === run.sessionId && a.group === "needs"));
    }
    f.now = base + untilMs;
  };

  const row = async () => {
    const b = await agents();
    return { body: b, row: b.agents.find((a: any) => a.sessionId === run.sessionId) };
  };
  return { f, core, replay, agents, row, held, base, url };
}

test("prawdziwe zdarzenia 2.1.329: jedno pytanie z trzema opcjami — `question` i `asks` od razu (agent nieśledzony, tura 2 s), znikają po odpowiedzi w terminalu; koniec tury zostaje `done` z folderem i czasem", async (t) => {
  const run = RUNS["one-question"];
  const r = await rig(t, run, "Pick a test runner for the API package");
  await r.replay(4_800);
  assert.equal((await r.row()).row.group, "working");
  // PermissionRequest (bez tool_use_id) i ~6 s później Notification permission_prompt — tak wysyła 2.1.329 w trybie auto.
  await r.replay(12_400);
  const { body, row } = await r.row();
  assert.equal(row.group, "needs");
  assert.equal(row.question.text, "Which test runner should I use for the API package?");
  assert.deepEqual(row.question.options.map((o: any) => o.label), ["Jest", "Vitest", "Mocha"]);
  assert.equal(row.question.steps, 1);
  assert.equal(typeof row.question.requestId, "string");
  // Bez śledzenia i przy turze 2 s alarmów nie ma — dlatego widget dostaje osobną listę okon czekających na człowieka.
  assert.deepEqual(body.alarms, []);
  assert.deepEqual(body.asks.map((a: any) => [a.id, a.kind]), [[row.id, "question"]]);
  assert.match(body.asks[0].key, /^k[0-9a-f]{20}$/);
  assert.equal(JSON.stringify(body.asks).includes(row.question.requestId), false, "klucz nie zdradza requestId");
  const key = body.asks[0].key;
  assert.equal((await r.row()).body.asks[0].key, key, "ten sam klucz przy każdym odczycie");
  // Odpowiedź w terminalu: PostToolUse AskUserQuestion → hook dostaje `{}` (nigdy zgoda), pytanie i wpis znikają.
  await r.replay(29_646);
  assert.deepEqual(await r.held[0], {});
  const after = await r.row();
  assert.equal("question" in after.row, false);
  assert.equal("terminalQuestion" in after.row, false);
  assert.deepEqual(after.body.asks, []);
  // Koniec tury po ~25 s (krótka tura): wiersz zostaje `done`, nie szarzeje do `idle`.
  await r.replay(30_490);
  const done = (await r.row()).row;
  assert.equal(done.group, "done", "kropka agenta, który skończył, zostaje zielona");
  assert.equal(done.shortTurn, true, "krótka tura nadal bez alarmu i dźwięku");
  assert.deepEqual((await r.agents()).alarms, []);
  assert.equal(done.cwd, "/private/tmp/proba/a", "folder do etykiety wiersza");
  assert.equal(typeof done.lastActive, "number", "czas w rogu wiersza");
  // SubagentStop bez SubagentStart i idle_prompt po minucie nie zmieniają skończonego wiersza.
  await r.replay(90_523);
  assert.equal((await r.row()).row.group, "done");
});

test("prawdziwe zdarzenia 2.1.329: dwa pytania w jednym wywołaniu — `question` z `steps: 2` i `asks`; bez dowodu okna (`claude -p`) to samo okno zostaje pod tym samym kluczem jako `terminalQuestion`", async (t) => {
  const run = RUNS["two-questions"];
  const r = await rig(t, run, "Choose runner and package manager");
  await r.replay(11_198);
  const { body, row } = await r.row();
  assert.equal(row.group, "needs");
  assert.equal(row.question.steps, 2);
  assert.equal(row.question.text, "Which test runner should I use?");
  assert.deepEqual(body.asks.map((a: any) => [a.id, a.kind]), [[row.id, "question"]]);
  await r.replay(33_151);
  assert.deepEqual(await r.held[0], {});
  const after = await r.row();
  assert.deepEqual(after.body.asks, []);
  assert.equal(after.row.group, "done");

  // To samo nagrane pytanie bez Notification permission_prompt: usługa oddaje hook po okresie próbnym, okno stoi
  // w terminalu — wpis w `asks` nie zmienia klucza (widget nie pokazuje go drugi raz).
  const r2 = await rig(t, run, "Choose runner and package manager", { windowEvidenceMs: 150 });
  await r2.replay(5_183, (e) => e.body.hook_event_name === "Notification");
  const first = (await r2.row()).body.asks;
  assert.equal(first.length, 1);
  assert.deepEqual(await r2.held[0], {}, "oddany bez odpowiedzi");
  const later = await r2.row();
  assert.equal("question" in later.row, false);
  assert.equal(later.row.terminalQuestion.steps, 2);
  assert.deepEqual(later.body.asks, first, "to samo okno, ten sam klucz");
});

test("prawdziwe zdarzenia 2.1.329 (tryb manual): zgoda na Bash, potem pytanie — każde okno ma własny wpis w `asks`, karta zgody niesie polecenie i opis; po odpowiedziach w terminalu nic nie zostaje", async (t) => {
  const run = RUNS["manual-bash-then-question"];
  const r = await rig(t, run, "Create a file and ask about it");
  await r.replay(11_573);
  const bash = await r.row();
  assert.equal(bash.row.group, "needs");
  assert.equal(bash.row.permission.tool, "Bash");
  assert.equal(bash.row.permission.command, "touch sonda.txt && ls -1");
  assert.equal(bash.row.permission.description, "Create sonda.txt and list directory contents");
  assert.deepEqual(bash.body.asks.map((a: any) => [a.id, a.kind]), [[bash.row.id, "permission"]]);
  await r.replay(25_893);
  assert.deepEqual(await r.held[0], {}, "zgoda dana w terminalu: hook bez decyzji z usługi");
  assert.deepEqual((await r.row()).body.asks, []);
  await r.replay(33_109);
  const ask = await r.row();
  assert.equal(ask.row.question.steps, 1);
  assert.deepEqual(ask.body.asks.map((a: any) => [a.id, a.kind]), [[ask.row.id, "question"]]);
  assert.notEqual(ask.body.asks[0].key, bash.body.asks[0].key, "nowe okno, nowy klucz");
  await r.replay(48_836);
  assert.deepEqual(await r.held[1], {});
  const end = await r.row();
  assert.deepEqual(end.body.asks, []);
  assert.equal(end.row.group, "done");
});

test("prawdziwe zdarzenia 2.1.329 (tryb auto): polecenie w tle — Stop z background_tasks[running] to zwykły koniec tury (`done` z dopiskiem, także po idle_prompt), po turze <task-notification> dopisek znika, wiersz zostaje `done`", async (t) => {
  const run = RUNS["auto-background-command"];
  const r = await rig(t, run, "Run sleep in the background");
  await r.replay(4_790);
  assert.equal((await r.row()).row.group, "working");
  await r.replay(6_618);
  const first = await r.row();
  assert.equal(first.row.group, "done", "Stop z background_tasks[running]: tura skończona, zielona kropka");
  assert.equal(first.row.detail.text, "Background command running");
  await r.replay(7_458);
  assert.deepEqual([(await r.row()).row.group, (await r.row()).row.detail.text], ["done", "Background command running"], "SubagentStop");
  // Nagrane idle_prompt tej sesji w czasie polecenia w tle niczego nie zmienia.
  const idle = run.events.find((e) => e.body.hook_event_name === "Notification" && e.body.notification_type === "idle_prompt")!;
  await fetch(r.url(idle.route), { method: "POST", headers: HEADERS, body: JSON.stringify(idle.body) });
  const afterIdle = await r.row();
  assert.deepEqual([afterIdle.row.group, afterIdle.row.detail.text], ["done", "Background command running"], "idle_prompt");
  // Do wiersza i odczytu nie trafia polecenie ani opis z background_tasks (tylko licznik w rekordzie).
  const task = (run.events.find((e) => e.body.hook_event_name === "Stop")!.body.background_tasks as { command: string; description: string }[])[0];
  for (const secret of [task.command, task.description]) assert.equal(JSON.stringify(afterIdle.body).includes(secret), false, secret);
  await r.replay(26_176);
  assert.equal((await r.row()).row.group, "working", "tura z <task-notification>");
  await r.replay(27_175);
  const done = (await r.row()).row;
  assert.equal(done.group, "done", "kropka agenta, który skończył, zostaje zielona");
  assert.equal(done.detail.text, "Got it.", "dopisek znika po Stopie tury <task-notification>");
  assert.equal(done.shortTurn, true);
  assert.ok(done.turnMs < 60_000, `turnMs ${done.turnMs}`);
  assert.equal(done.cwd, "/private/tmp/proba/d");
  await r.replay(87_213);
  assert.equal((await r.row()).row.group, "done", "idle_prompt po minucie nie szarzy wiersza");
  assert.deepEqual((await r.agents()).asks, []);
});

test("prawdziwe zdarzenia 2.1.329 (tryb auto): długa tura (10 min) zakończona poleceniem w tle — tura <task-notification> nie skraca jej: wiersz bez `shortTurn`, przed pracującym, w oknie skończonego dłużej niż idleMs", async (t) => {
  const base = RUNS["auto-background-command"];
  const SHIFT = 10 * 60_000;
  const run: Run = { ...base, events: base.events.map((e) => (e.t > 4_790 ? { ...e, t: e.t + SHIFT } : e)) };
  const r = await rig(t, run, "Run sleep in the background");
  // Druga sesja pracuje przez cały czas (inny folder, bez haków): wiersz po długiej turze ma stać przed nią.
  const other = "5a9c2e10-0000-4000-8000-0000000000aa";
  const busy = () => {
    r.f.claude = [...r.f.claude.filter((a) => a.sessionId !== other), agent({ sessionId: other, name: "Refactor the parser", kind: "interactive",
      state: null, status: "busy", cwd: "/private/tmp/proba/e", pid: 4101, startedAt: r.base - 1_000 })];
    r.f.transcripts[other] = transcript({ mtime: r.f.now, turns: 1, lastUserAt: r.base, lastEvent: "user" });
  };
  await r.replay(4_790);
  busy();
  assert.equal((await r.row()).row.group, "working");
  await r.replay(6_618 + SHIFT);
  busy();
  const first = (await r.row()).row;
  assert.deepEqual([first.group, first.detail.text, first.shortTurn], ["done", "Background command running", undefined]);
  await r.replay(26_176 + SHIFT);
  busy();
  assert.equal((await r.row()).row.group, "working", "tura z <task-notification>");
  await r.replay(28_205 + SHIFT);
  busy();
  const { body, row } = await r.row();
  const peer = body.agents.find((a: any) => a.sessionId === other);
  assert.equal(peer.group, "working");
  assert.equal(row.group, "done");
  assert.equal(row.shortTurn, undefined, "tura samego polecenia w tle nie nadpisuje długości tury");
  assert.ok(row.turnMs >= SHIFT, `turnMs ${row.turnMs}`);
  assert.deepEqual(body.mine.visible, [row.id, peer.id], "skończony po długiej turze przed pracującym");
  assert.ok(body.mine.unseen.includes(row.id), "zielona kropka");
  // Po 31 min ciszy wiersz nadal na liście głównej: okno skończonego `unseenDoneMs`, nie `idleMs` krótkiej tury.
  r.f.now += 31 * 60_000;
  busy();
  assert.ok((await r.agents()).mine.visible.includes(row.id));
});

test("prawdziwe zdarzenia 2.1.329 (tryb auto): krótka tura z poleceniem w tle, potem 10 min pracy w turze <task-notification> — wiersz po niej bez `shortTurn`, z długością tej tury, przed pracującym", async (t) => {
  const base = RUNS["auto-background-command"];
  const SHIFT = 10 * 60_000;
  const run: Run = { ...base, events: base.events.map((e) => (e.t > 26_176 ? { ...e, t: e.t + SHIFT } : e)) };
  const r = await rig(t, run, "Run sleep in the background");
  const other = "5a9c2e10-0000-4000-8000-0000000000ab";
  const busy = () => {
    r.f.claude = [...r.f.claude.filter((a) => a.sessionId !== other), agent({ sessionId: other, name: "Refactor the parser", kind: "interactive",
      state: null, status: "busy", cwd: "/private/tmp/proba/e", pid: 4102, startedAt: r.base - 1_000 })];
    r.f.transcripts[other] = transcript({ mtime: r.f.now, turns: 1, lastUserAt: r.base, lastEvent: "user" });
  };
  await r.replay(4_790);
  busy();
  assert.equal((await r.row()).row.group, "working");
  await r.replay(6_618);
  busy();
  const first = (await r.row()).row;
  assert.deepEqual([first.group, first.shortTurn], ["done", true], "pierwsza tura jest krótka");
  await r.replay(26_176);
  busy();
  assert.equal((await r.row()).row.group, "working", "tura z <task-notification>");
  await r.replay(27_175 + SHIFT);
  busy();
  const { body, row } = await r.row();
  const peer = body.agents.find((a: any) => a.sessionId === other);
  assert.equal(peer.group, "working");
  assert.equal(row.group, "done");
  assert.equal(row.shortTurn, undefined, "długa tura <task-notification> zastępuje krótszą długość");
  assert.ok(row.turnMs >= SHIFT, `turnMs ${row.turnMs}`);
  assert.deepEqual(body.mine.visible, [row.id, peer.id], "skończony po długiej pracy przed pracującym");
});

test("sonda 2.1.329: odpowiedzi z karty widgetu (Allow, opcja pytania, Deny) dają trzymanemu hakowi dokładnie to, co prawdziwy Claude Code przyjął (PostToolUse bez klawisza w terminalu)", async (t) => {
  const run = (CARD.runs as unknown as Record<string, Run & { steps: { step: string; acceptedWithoutKey?: boolean }[] }>)["manual-card-answers"];
  assert.ok(run.steps.filter((s) => s.acceptedWithoutKey !== undefined).every((s) => s.acceptedWithoutKey), "nagranie: każda odpowiedź przyjęta");
  const decides = run.events.filter((e) => e.route === "/hook/decide") as (Recorded & { reply: unknown })[];
  const r = await rig(t, run, "Create a file and pick a label");
  const card = async (path: "/api/permission" | "/api/answer", payload: Record<string, unknown>) => {
    const row = (await r.row()).row;
    const requestId = (row.permission ?? row.question).requestId;
    const res = await fetch(r.url(path), { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ id: row.id, requestId, ...payload }) });
    assert.equal(res.status, 200, JSON.stringify(await res.clone().json()));
  };
  // Zgoda na Bash z karty: Allow.
  await r.replay(63_335);
  assert.equal((await r.row()).row.permission.tool, "Bash");
  await card("/api/permission", { allow: true });
  assert.deepEqual(await r.held[0], decides[0].reply);
  await r.replay(65_065);
  // Pytanie z trzema opcjami: druga opcja z karty.
  await r.replay(66_118);
  assert.equal((await r.row()).row.question.steps, 1);
  await card("/api/answer", { option: 1 });
  assert.deepEqual(await r.held[1], decides[1].reply);
  await r.replay(68_319);
  assert.equal((await r.row()).row.group, "done");
  // Drugie polecenie: Deny z karty.
  await r.replay(71_721);
  await card("/api/permission", { allow: false });
  assert.deepEqual(await r.held[2], decides[2].reply);
  await r.replay(74_481);
  const end = await r.row();
  assert.equal(end.row.group, "done");
  assert.deepEqual(end.body.asks, []);
});
