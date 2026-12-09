/** Werdykt tras `/api/agent/*` (agent-verdict.ts): kolejność reguł R1–R6, fakty o wołającym z prawdziwej identyfikacji
 *  (lsof i łańcuch z atrap `ps`), polecenie tego pakietu, drzewo procesów usługi (także osierocone zadanie Codexa),
 *  znacznik obcej tury z prawdziwego InputService i ramka przełącznika `agent.state`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AGENT_RULES, AgentTurns, agentVerdict, gatherCallerFacts, HOOK_CHAIN_MAX_AGE_SEC, hookLaunchChain, isOwnCommand, ownPackage, ServiceTree, TOOL_STALE_MS,
  type AgentRoute, type GatherDeps } from "./agent-verdict";
import { identifyPeer, type PeerInfo } from "./peer-guard";
import { ProcTable } from "../proc-table";
import { shellQuote } from "../hooks/shell";
import { AgentSwitchState, parseFrameLine, SupervisorLink } from "../remote/supervisor-frames";
import { FOREIGN_TURN_CALLERS, InputAudit, InputService, type InputCaller, type ResolvedTarget, type SessionView } from "../input-service";
import { SessionStore } from "../session-store";
import { FakeHost } from "../testing/fake-host";
import type { TerminalAppLike, ReadTabResult, SendTabResult, TccState } from "../terminal-app";
import type { ClaudeFeed } from "../dock-core";

const PKG = "/Applications/modularOS.app";
const NODE = `${PKG}/Contents/Helpers/node`;
const CLI = `${PKG}/Contents/Resources/daemon/modularos.cjs`;
const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const SELF = 900;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ttys001  S    00:01 /bin/zsh -c modularos",
  `  202   201 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  "  203   201 ttys001  S    00:01 curl -s -X POST http://127.0.0.1:47960/api/agent/change",
  `  204   201 ttys001  S    00:01 /tmp/other.app/Contents/Helpers/node /tmp/other.app/Contents/Resources/daemon/modularos.cjs status`,
  `  110   101 ttys001  S    00:01 ${NODE} ${CLI} status`,
  `  900     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
  "  910   900 ??       Ss   00:10 codex exec --sandbox workspace-write",
  "  911   910 ??       S    00:01 /bin/zsh -c modularos",
  `  912   911 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  `  920     1 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  // Zwykły `claude` bez sesji w argv i polecenie pod nim.
  "  205   101 ttys001  S+   09:00 claude",
  `  206   205 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  // Polecenie w tle po końcu powłoki narzędzia: rodzic 1, agent widać tylko w środowisku.
  `  930     1 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
].join("\n");

/** `ps -A -o pid=,ppid=,pgid=` usługi: zadanie Codexa 910 jest liderem własnej grupy; 920 to jego osierocony potomek. */
function psRows(rows: [number, number, number][]): () => Promise<string> {
  return async () => [[process.pid, 1, process.pid] as [number, number, number], ...rows].map((r) => r.join(" ")).join("\n");
}
const ALIVE: [number, number, number][] = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [202, 201, 201],
  [203, 201, 201], [110, 101, 110], [SELF, 1, 800], [910, SELF, 910], [911, 910, 910], [912, 911, 910], [920, 1, 910]];

interface World {
  table: ProcTable;
  turns: AgentTurns;
  tree: ServiceTree;
  on: { switch: boolean; ps: string | null };
  deps: GatherDeps;
  peer(pid: number | "lsof-fails" | "remote"): Promise<PeerInfo>;
  verdict(pid: number | "lsof-fails" | "remote", route: AgentRoute, disabled?: Set<string>): Promise<string | null>;
}

async function world(o: { roots?: number[]; rows?: [number, number, number][]; env?: Record<number, string> } = {}): Promise<World> {
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const clock = { now: 1_800_000_000_000 };
  const turns = new AgentTurns(() => clock.now);
  const on = { switch: true, ps: null as string | null };
  const rows = o.rows ?? ALIVE;
  const tree = new ServiceTree({ selfPid: SELF, ps: async () => { if (on.ps === "fail") throw new Error("ps"); return psRows(rows)(); }, roots: () => o.roots ?? [] });
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, tree,
    sessionForPid: (pid) => (pid === 200 ? SID : null), turns, switchOn: () => on.switch,
  };
  const peer = async (pid: number | "lsof-fails" | "remote"): Promise<PeerInfo> => {
    if (pid === "remote") return { pid: null, kind: "human", remote: { device: "dev_0011223344556677" } };
    return identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
      lsof: async () => (pid === "lsof-fails" ? { code: null, stdout: "", failed: "spawn" } : { code: 0, stdout: `p${pid}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
      procTable: table, envOf: async (p: number) => o.env?.[p] ?? "", selfPid: 4242,
    });
  };
  const verdict = async (pid: number | "lsof-fails" | "remote", route: AgentRoute, disabled = new Set<string>()) =>
    agentVerdict(await gatherCallerFacts(route, await peer(pid), deps), disabled);
  return { table, turns, tree, on, deps, peer, verdict };
}

test("reguły R1–R6 w kolejności kontraktu, każda nazwana", () => {
  assert.deepEqual(AGENT_RULES.map((r) => r.id), ["R1", "R2", "R3", "R4", "R5", "R6"]);
  assert.deepEqual(AGENT_RULES.map((r) => r.refusal), ["remote", "unknown-caller", "use-command", "service-spawned", "foreign-turn", "switch-off"]);
  assert.equal(new Set(AGENT_RULES.map((r) => r.name)).size, 6);
});

test("polecenie tego pakietu spod Claude Code i z Terminala człowieka przechodzi każdą trasę", async () => {
  const w = await world();
  for (const route of ["state", "log", "change", "show"] as const) {
    assert.equal(await w.verdict(202, route), null, `agent ${route}`);
    assert.equal(await w.verdict(110, route), null, `człowiek ${route}`);
  }
  const f = await gatherCallerFacts("change", await w.peer(202), w.deps);
  assert.deepEqual([f.agent, f.sid, f.ownCommand, f.serviceSpawned], ["claude", SID, true, false]);
  const h = await gatherCallerFacts("change", await w.peer(110), w.deps);
  assert.deepEqual([h.agent, h.sid], [null, null]);
});

test("odmowy dla zdalnego klienta, nieustalonego wołającego, curl spod agenta i zadania Codexa — także na odczytach", async () => {
  const w = await world();
  for (const route of ["state", "log", "change", "show"] as const) {
    assert.equal(await w.verdict("remote", route), "remote", route);
    assert.equal(await w.verdict("lsof-fails", route), "unknown-caller", `${route}: awaria lsof też odmawia`);
    assert.equal(await w.verdict(203, route), "use-command", `${route}: curl`);
    assert.equal(await w.verdict(204, route), "use-command", `${route}: polecenie z innego pakietu`);
    assert.equal(await w.verdict(912, route), "service-spawned", `${route}: zadanie Codexa z Multiplayera`);
    assert.equal(await w.verdict(920, route), "service-spawned", `${route}: osierocony potomek zadania`);
  }
});

test("osierocone zadanie Codexa: rozpoznane po zapisanej grupie, także gdy lider już nie żyje", async () => {
  // Lider 910 już nie żyje; potomek 920 ma rodzica 1 i grupę zadania. Zapis zadania podaje 910 jako korzeń.
  const gone: [number, number, number][] = ALIVE.filter((r) => r[0] !== 910 && r[0] !== 911 && r[0] !== 912);
  const w = await world({ rows: gone, roots: [910] });
  assert.equal(await w.verdict(920, "state"), "service-spawned");
  // Bez zapisu zadania i bez wcześniejszej obserwacji drzewa usługa go nie zna jako swojego; bez terminala sterującego
  // i bez aplikacji terminala nad sobą i tak nie przechodzi (R2).
  const blind = await world({ rows: gone });
  assert.equal(await blind.verdict(920, "state"), "unknown-caller");
  assert.equal(await blind.verdict(920, "state", new Set(["R2"])), null, "R4 bez zapisu zadania go nie zna");
  // Proces zaobserwowany pod usługą zostaje zapamiętany po osieroceniu.
  const rows = ALIVE.map((r) => (r[0] === 920 ? [920, 911, 910] : [...r]) as [number, number, number]);
  const seen = await world({ rows });
  await seen.tree.read();
  rows.splice(0, rows.length, ...gone.map((r) => (r[0] === 920 ? [920, 1, 920] as [number, number, number] : r)));
  assert.equal(await seen.verdict(920, "state"), "service-spawned", "zapamiętany pid");
});

test("drzewo usługi bez tabeli procesów = odmowa (fail-closed)", async () => {
  const w = await world();
  w.on.ps = "fail";
  assert.equal(await w.verdict(202, "state"), "service-spawned");
});

test("przełącznik dotyczy change i show; state i log działają przy wyłączonym", async () => {
  const w = await world();
  w.on.switch = false;
  assert.equal(await w.verdict(202, "change"), "switch-off");
  assert.equal(await w.verdict(202, "show"), "switch-off");
  assert.equal(await w.verdict(202, "state"), null);
  assert.equal(await w.verdict(202, "log"), null);
});

test("przed pierwszą ramką agent.state przełącznik jest wyłączony; ramka po hello, n rośnie ściśle", () => {
  const sw = new AgentSwitchState();
  assert.equal(sw.enabled, false);
  const ignored: string[] = [];
  const link = new SupervisorLink({ hello: () => undefined, state: () => undefined, deny: () => undefined }, (why) => ignored.push(why), sw);
  const frame = (line: string) => { const f = parseFrameLine(line); assert.equal(typeof f, "object", line); link.accept(f as Exclude<ReturnType<typeof parseFrameLine>, string>); };
  frame(JSON.stringify({ t: "agent.state", n: 1, enabled: true }));
  assert.deepEqual([sw.enabled, ignored], [false, ["before-hello"]]);
  frame(JSON.stringify({ t: "remote.hello", v: 1, supKey: Buffer.alloc(32, 7).toString("base64url") }));
  frame(JSON.stringify({ t: "agent.state", n: 2, enabled: true }));
  assert.equal(sw.enabled, true);
  frame(JSON.stringify({ t: "agent.state", n: 2, enabled: false }));
  assert.equal(sw.enabled, true, "powtórzone n pominięte");
  frame(JSON.stringify({ t: "agent.state", v: 1, n: 3, enabled: false }));
  assert.equal(sw.enabled, false);
  assert.equal(parseFrameLine(JSON.stringify({ t: "agent.state", n: 4, enabled: "yes" })), "bad-shape");
  assert.equal(parseFrameLine(JSON.stringify({ t: "agent.state", n: 4, enabled: true, key: "x" })), "bad-shape");
  assert.equal(parseFrameLine(JSON.stringify({ t: "agent.state", v: 2, n: 4, enabled: true })), "bad-shape");
});

test("polecenie tego pakietu: argv node + modularos.cjs po rozwinięciu dowiązań; inny pakiet, inny skrypt albo doklejony tekst = nie", async () => {
  const id = async (p: string) => p;
  assert.equal(await isOwnCommand(`${NODE} ${CLI} set a=b`, PKG, id), true);
  assert.equal(await isOwnCommand(`${NODE} ${CLI}`, PKG, id), true);
  assert.equal(await isOwnCommand(`${NODE} ${CLI}x set`, PKG, id), false);
  assert.equal(await isOwnCommand(`${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`, PKG, id), false);
  assert.equal(await isOwnCommand(`/usr/local/bin/node ${CLI} status`, PKG, id), false);
  assert.equal(await isOwnCommand(`${NODE} ${CLI} status`, null, id), false, "usługa spoza pakietu");
  assert.equal(await isOwnCommand(`${NODE} -e x ${CLI} status`, PKG, id), false, "opcja node przed skryptem");
  assert.equal(await isOwnCommand(`${NODE} /tmp/evil.js ${CLI} status`, PKG, async (p) => (p.endsWith("/modularos.cjs") ? CLI : p)), false, "inny skrypt sklejony ze ścieżką");
  const linked = async (p: string) => p.replace("/Users/x/Apps/link.app", PKG);
  assert.equal(await isOwnCommand(`/Users/x/Apps/link.app/Contents/Helpers/node /Users/x/Apps/link.app/Contents/Resources/daemon/modularos.cjs status`, PKG, linked), true, "dowiązanie do tego pakietu");
  assert.equal(await isOwnCommand(`${NODE} ${CLI} status`, PKG, async () => null), false, "plik nie istnieje");
  assert.equal(await ownPackage(`${PKG}/Contents/Resources/daemon/dockd.cjs`, id), PKG);
  assert.equal(await ownPackage("/tmp/dist/dockd.cjs", id), null);
});

test("obca tura: znacznik zostaje po Stop i schodzi dopiero po lokalnym UserPromptSubmit (polecenie w tle po Stop)", async () => {
  const w = await world();
  const t0 = 1_800_000_000_000;
  w.turns.markInput(SID, t0);
  w.turns.onPrompt(SID, t0 + 200); // prompt z telefonu
  assert.equal(await w.verdict(202, "state"), "foreign-turn");
  w.turns.onStop(SID);
  // Polecenie uruchomione w tle w obcej turze odpala się po jej końcu.
  assert.equal(await w.verdict(202, "change"), "foreign-turn", "Stop nie zdejmuje znacznika");
  assert.equal(await w.verdict(202, "log"), "foreign-turn");
  w.turns.onPrompt(SID, t0 + 30_000); // zdarzenie promptu bez poręczenia usługi (np. podrobione /hook/observe)
  assert.equal(await w.verdict(202, "change"), "foreign-turn", "prompt bez poręczenia nie zdejmuje znacznika");
  w.turns.vouch(SID, t0 + 60_000);
  w.turns.onPrompt(SID, t0 + 60_000); // człowiek pisze na tym Macu (hook sesji, poza narzędziem)
  assert.equal(await w.verdict(202, "change"), null);
  assert.equal(w.turns.turnsDone(SID), 1);
});

test("obca tura: Allow z telefonu stawia znacznik; prompt, który przyszedł przed wynikiem wpisu, nie zdejmuje go", async () => {
  const w = await world();
  w.turns.markAllow(SID);
  assert.equal(await w.verdict(202, "state"), "foreign-turn");
  w.turns.vouch(SID, 5_000);
  w.turns.onPrompt(SID, 5_000);
  assert.equal(await w.verdict(202, "state"), null);
  const t = new AgentTurns(() => 0);
  t.onPrompt(SID, 1_000); // UserPromptSubmit wpisu wyprzedził jego wynik
  t.markInput(SID, 900);
  assert.equal(t.isForeign(SID), true);
  t.vouch(SID, 2_000);
  t.onPrompt(SID, 2_000);
  assert.equal(t.isForeign(SID), false, "następny prompt jest lokalny");
});

test("poręczenie należy do jednego zdarzenia promptu: inne zdarzenie z tej samej chwili go nie przejmuje, w obu kolejnościach", () => {
  const t = new AgentTurns(() => 0);
  const ev = () => ({ kind: "prompt", sid: SID, agent: "claude", at: 5_000 });
  // Podrobiony przed prawdziwym.
  let real = ev(), forged = ev();
  t.markAllow(SID);
  t.vouchEvent(real);
  t.onEvent(forged);
  assert.equal(t.isForeign(SID), true, "podrobiony przed prawdziwym nie zdejmuje znacznika");
  t.onEvent(real);
  assert.equal(t.isForeign(SID), false, "prawdziwy zdejmuje");
  // Prawdziwy przed podrobionym: poręczenie zużyte, ani podrobiony, ani powtórzony prawdziwy go nie użyją.
  real = ev(); forged = ev();
  t.markAllow(SID);
  t.vouchEvent(real);
  t.onEvent(real);
  assert.equal(t.isForeign(SID), false);
  t.markAllow(SID);
  t.onEvent(forged);
  t.onEvent(real);
  assert.equal(t.isForeign(SID), true, "poręczenie zużywa się przy pierwszym dojściu");
  // Zdarzenie bez poręczenia z chwilą poręczenia bezpośredniego (`vouch`) też go nie używa.
  t.vouch(SID, 5_000);
  t.onEvent(ev());
  assert.equal(t.isForeign(SID), true, "zdarzenie nie czyta poręczeń po chwili");
});

// ── InputService: udany wpis z zewnątrz stawia znacznik ─────────────────────────────────────────────────

const T1 = "11111111-1111-4111-8111-111111111111"; // Terminal.app, pierwszy plan
const H1 = "44444444-4444-4444-8444-444444444444"; // terminal hosta (Obsidian)
const IPS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  500     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  510   500 ttys010  Ss   10:00 login -pf x",
  "  511   510 ttys010  S    10:00 -zsh",
  `  512   511 ttys010  S+   09:00 claude --session-id ${T1}`,
  "  700     1 ??       S    10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  701   700 ??       S    10:00 python3 pty-helper.py",
  `  702   701 ttys030  S+   09:00 claude --session-id ${H1}`,
].join("\n");
const EMPTY = ["──────────", "❯ ", "──────────", "  ? for shortcuts"];

class TA implements TerminalAppLike {
  lastTcc: TccState = "not-checked";
  async listTabs() { return { ok: true as const, tabs: [] }; }
  async readTab(): Promise<ReadTabResult> { return { ok: true, raw: EMPTY.join("\n"), lines: [...EMPTY], nonEmpty: EMPTY.filter((l) => l.trim()), windowId: 7 }; }
  async focusTab() { return "focused" as const; }
  async sendToTab(): Promise<SendTabResult> { return "sent"; }
  async openInNewWindow() { return { ok: true as const, tty: null }; }
  async probeTcc(): Promise<TccState> { return "ok"; }
}

async function inputHarness(turns: AgentTurns) {
  const { GrantBook } = await import("../multiplayer/grants");
  const clock = { now: 1_800_000_000_000 };
  const table = new ProcTable({ run: async () => IPS, now: () => clock.now });
  await table.refresh();
  const store = new SessionStore({ now: () => clock.now });
  const host = new FakeHost([{ viewNo: 1, active: 1, sessions: [{ id: 1, pid: 701, cwd: "/p", name: "h1", editorEmpty: true, claudeSessionId: H1 }] }]);
  const grants = new GrantBook(() => clock.now);
  const feedObj: ClaudeFeed = { list: () => [], transcript: () => null, start: () => undefined, stop: () => undefined, get ok() { return true; }, get lastSuccessAt() { return clock.now; } };
  const resolve = (target: string): ResolvedTarget | null => {
    const m = /^p:(\d+):(\d+)$/.exec(target);
    if (m) {
      const f = host.terminals().find((x) => x.view.index === Number(m[1]) && x.slot.termNo === Number(m[2]));
      return f ? { row: target, sid: f.boundSessionId ?? null, fact: f } : null;
    }
    const sid = target.replace(/^c:/, "");
    const fact = host.terminals().find((f) => f.boundSessionId === sid) ?? null;
    return fact ? { row: `p:${fact.view.index}:${fact.slot.termNo}`, sid, fact } : { row: `c:${sid}`, sid, fact: null };
  };
  const view = (sid: string): SessionView => {
    const raw = store.state.sessions[sid] ?? null;
    return { rec: raw && raw.phase !== "ended" ? raw : null, pid: table.pidOf(sid), ca: undefined, feedFresh: true, tr: null };
  };
  const svc = new InputService({
    now: () => clock.now, host, feed: () => feedObj, procTable: () => table, refreshProcs: () => table.refresh(), sleep: async () => undefined,
    hasPending: () => false, legacyReady: () => true, isLiveDescendant: (pid, anc) => table.isDescendant(pid, anc), resolve, view,
    generation: () => 0, terminalApp: new TA(), terminalAppSend: () => true, audit: new InputAudit(join(await mkdtemp(join(tmpdir(), "mc-agent-in-")), "audit")),
    peerGrants: grants, turns,
  });
  svc.attach(store);
  for (const sid of [T1, H1]) store.dispatch({ kind: "session.start", sid, agent: "claude", at: clock.now - 5000, cwd: "/p", source: "startup" });
  return { svc, store, clock, grants };
}

test("wpis z telefonu, od drugiej osoby i z innego Maca robi turę obcą; zwykły api nie; lokalny prompt zdejmuje", async () => {
  assert.deepEqual([...FOREIGN_TURN_CALLERS].sort(), ["own", "peer", "peer-answer", "remote"]);
  const text = "Prompt from far away";
  for (const caller of ["remote", "peer", "peer-answer", "own"] as InputCaller[]) {
    const turns = new AgentTurns(() => 0);
    const h = await inputHarness(turns);
    // Odpowiedź drugiej osoby trafia tylko do terminala hosta (wklejona bez Entera); reszta do Terminal.app.
    const sid = caller === "peer-answer" ? H1 : T1;
    const grant = caller === "remote" ? undefined : h.grants.issue(caller as "peer" | "peer-answer" | "own", sid, text, "mpt_000000000000000000000001");
    const peer = caller === "remote" ? { pid: null, kind: "human" as const, remote: { device: "dev_0011223344556677" } } : null;
    const r = await h.svc.send({ target: `c:${sid}`, text, mode: caller === "remote" ? "line" : "commander", caller, peer, ...(grant ? { grant } : {}) });
    assert.notEqual(r.outcome, "refused", `${caller}: ${r.reason}`);
    assert.equal(turns.isForeign(sid), true, caller);
    // UserPromptSubmit samego wpisu nie zdejmuje znacznika, Stop też nie.
    h.store.dispatch({ kind: "prompt", sid, agent: "claude", at: h.clock.now + 100 });
    h.store.dispatch({ kind: "stop", sid, agent: "claude", at: h.clock.now + 5000 });
    assert.equal(turns.isForeign(sid), true, `${caller} po Stop`);
    assert.equal(turns.turnsDone(sid), 1);
    const local = { kind: "prompt", sid, agent: "claude", at: h.clock.now + 120_000 } as const;
    turns.vouchEvent(local);
    h.store.dispatch(local);
    assert.equal(turns.isForeign(sid), false, `${caller}: lokalny prompt`);
    h.svc.detach();
  }
  const turns = new AgentTurns(() => 0);
  const h = await inputHarness(turns);
  const r = await h.svc.send({ target: `c:${T1}`, text, mode: "line", caller: "api", peer: null });
  assert.equal(r.outcome, "sent");
  assert.equal(turns.isForeign(T1), false, "wpis z tego Maca");
  h.svc.detach();
});

// ── Sesja wołającego: wszystkie źródła, fail-closed ─────────────────────────────────────────────────────

test("agent w łańcuchu bez znanej sesji = odmowa; zwykły claude z sesją z innego źródła niż argv przechodzi i dostaje znacznik", async () => {
  const w = await world();
  // `claude` bez `--session-id` i bez sesji z hooków, feedu czy terminala: obcej tury nie da się sprawdzić.
  for (const route of ["state", "log", "change", "show"] as const) assert.equal(await w.verdict(206, route), "unknown-caller", route);
  const NEW = "11112222-3333-4444-8555-666677778888";
  w.deps.sessionForPid = (pid) => (pid === 205 ? [NEW] : pid === 200 ? SID : null);
  assert.equal(await w.verdict(206, "change"), null);
  w.turns.markInput(NEW, 1_000);
  assert.equal(await w.verdict(206, "change"), "foreign-turn");
  assert.equal(await w.verdict(206, "state"), "foreign-turn");
});

test("po /clear argv niesie starą sesję: znacznik na sesji z hooków albo na tej z argv odmawia", async () => {
  const NEW = "11112222-3333-4444-8555-666677778888";
  for (const marked of [NEW, SID]) {
    const w = await world();
    w.deps.sessionForPid = (pid) => (pid === 200 ? [NEW] : null);
    const f = await gatherCallerFacts("change", await w.peer(202), w.deps);
    assert.deepEqual([f.sid, f.sids], [NEW, [NEW, SID]], "hooki przed argv");
    w.turns.markInput(marked, 1_000);
    assert.equal(await w.verdict(202, "change"), "foreign-turn", marked === NEW ? "nowa sesja" : "stara sesja z argv");
  }
});

test("polecenie osierocone po końcu powłoki narzędzia (env CLAUDECODE) po wpisie z telefonu = odmowa; zadanie Codexa po env = proces usługi", async () => {
  const w = await world({ env: { 930: "HOME=/x CLAUDECODE=1 PATH=/bin" } });
  w.turns.markInput(SID, 1_000);
  const p = await w.peer(930);
  assert.deepEqual([p.kind, p.agent, p.agentSid], ["agent", "claude", null]);
  for (const route of ["state", "log", "change", "show"] as const) assert.equal(await w.verdict(930, route), "unknown-caller", route);
  // Bez reguły R2 orphan przeszedłby (sesji nie ma, więc i znacznika): to ona go zatrzymuje.
  assert.equal(await w.verdict(930, "change", new Set(["R2"])), null);
  const entry = await world({ env: { 930: "CLAUDE_CODE_ENTRYPOINT=cli" } });
  assert.equal(await entry.verdict(930, "change"), "unknown-caller");
  const codex = await world({ env: { 930: "MC_MP_CODEX_TASK=1" } });
  const f = await gatherCallerFacts("state", await codex.peer(930), codex.deps);
  assert.deepEqual([f.agent, f.serviceSpawned], ["codex", true]);
  for (const route of ["state", "log", "change", "show"] as const) assert.equal(await codex.verdict(930, route), "service-spawned", route);
  // Bez znaczników agenta ten sam proces (rodzic launchd, sam tty) też nie przechodzi: nad nim nie ma ani aplikacji
  // terminala, ani powłoki logowania. Człowiek w Terminalu (110 pod `-zsh`) przechodzi.
  const human = await world();
  assert.equal(await human.verdict(930, "change"), "unknown-caller");
  assert.equal(await human.verdict(110, "change"), null);
});

test("prawdziwy DockCore: zwykły claude bez sesji w argv, wpis z telefonu przez InputService, potem polecenie = obca tura", async (t) => {
  const { AGENT_TURNS } = await import("./agent-verdict");
  const { agent, baseFixture, coreFromFixture, NOW, transcript, VAULT } = await import("../testing/fixtures");
  const A = "aaaaaaaa-1111-4222-8333-00000000a17c";
  const fx = baseFixture("modularos", {
    claude: [agent({ sessionId: A, pid: 1001, status: "idle" })],
    transcripts: { [A]: transcript({ mtime: NOW - 30_000, lastAssistant: "Done.", turns: 2, lastEvent: "assistant-text" }) },
    hosts: { 1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 1000, 101, 50] } },
    descendants: { "1001>101": true },
    views: [{ viewNo: 1, active: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1", editorEmpty: true, recent: ["❯"] }] }],
  });
  let ref: import("../dock-core").DockCore | null = null;
  const local = { agents: () => ({ now: NOW, agents: ref!.list() }) };
  const { core } = await coreFromFixture(fx, { startServer: async () => ({ port: 1, close: () => undefined, hasPending: () => false, local }) as never });
  ref = core;
  t.after(() => core.stop());
  core.list();
  // Proces polecenia: node → powłoka narzędzia → claude 1001 (bez `--session-id`) → … → PTY 101.
  const CPS = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "   50     1 ??       S    10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
    "  101    50 ttys001  Ss   10:00 -zsh",
    " 1000   101 ttys001  S    10:00 /bin/zsh",
    " 1001  1000 ttys001  S+   09:00 claude",
    " 3001  1001 ttys001  S    00:01 /bin/zsh -c modularos",
    ` 3002  3001 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  ].join("\n");
  const table = new ProcTable({ run: async () => CPS });
  await table.refresh();
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
    tree: { spawned: async () => false }, sessionForPid: (pid) => core.agentSessionsForPid(pid), turns: AGENT_TURNS, switchOn: () => true,
  };
  const peer = await identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: "p3002\nn127.0.0.1:50000->127.0.0.1:47960\n" }), procTable: table, envOf: async () => "", selfPid: 4242,
  });
  assert.deepEqual(core.agentSessionsForPid(1001), [A], "feed i terminal wskazują tę samą sesję");
  assert.equal(agentVerdict(await gatherCallerFacts("change", peer, deps)), null, "lokalna tura");
  // Feed nieświeży: sesja dalej znana (z feedu i z terminala).
  fx.lastSuccessAt = NOW - 60_000;
  assert.deepEqual(core.agentSessionsForPid(1001), [A]);
  fx.lastSuccessAt = NOW - 1_000;
  const api = core.remoteApi()!;
  const r = await api.send({ id: "p:0:1", text: "Prompt from the phone", mode: "line" }, { pid: null, kind: "human", remote: { device: "dev_0011223344556677" } });
  assert.notEqual(r.outcome, "refused", String(r.reason));
  assert.equal(AGENT_TURNS.isForeign(A), true, "InputService postawił znacznik na sesji wiersza");
  for (const route of ["state", "log", "change", "show"] as const) {
    assert.equal(agentVerdict(await gatherCallerFacts(route, peer, deps)), "foreign-turn", route);
  }
  AGENT_TURNS.vouch(A, Date.now() + 3_600_000);
  AGENT_TURNS.onPrompt(A, Date.now() + 3_600_000);
});

test("hook z shima zapisuje proces, który go uruchomił; najnowszy hook wygrywa (po /clear nowa sesja)", async () => {
  const { HookIntake } = await import("./hook-intake");
  const { ControlBridge } = await import("./control-bridge");
  const { HookPids } = await import("./agent-verdict");
  const pids = new HookPids();
  let now = 1_000;
  const intake = new HookIntake(new ControlBridge(), new SessionStore({ now: () => now }), () => now, { hookPids: pids });
  const NO_TERM = { mcTerminalId: null, termSessionId: null, termProgram: null };
  const OLD = "aaaaaaaa-0000-4000-8000-000000000001", NEW = "aaaaaaaa-0000-4000-8000-000000000002";
  const body = (sid: string, extra: Record<string, unknown> = {}) => JSON.stringify({
    hook_event_name: "SessionStart", session_id: sid, source: "startup", cwd: "/p", mc_agent: "claude", mc_pid: 7001, mc_ppid: 7000, ...extra,
  });
  intake.observe(body(OLD), NO_TERM, false);
  assert.equal(pids.sidOf(7000), OLD);
  now = 2_000;
  intake.observe(body(NEW, { source: "clear" }), NO_TERM, false);
  assert.equal(pids.sidOf(7000), NEW);
  // Ciało bez znacznika shima nie zapisuje niczego.
  intake.observe(JSON.stringify({ hook_event_name: "SessionStart", session_id: OLD, source: "startup", cwd: "/p", mc_ppid: 7100 }), NO_TERM, false);
  assert.equal(pids.sidOf(7100), null);
  intake.close();
});

// ── Zagnieżdżony agent: każdy agent w łańcuchu przodków ─────────────────────────────────────────────────

test("prawdziwy DockCore: zagnieżdżony claude -p i codex exec w obcej turze zewnętrznej sesji = odmowa na każdej trasie; bez znacznika przechodzą", async (t) => {
  const { AGENT_TURNS } = await import("./agent-verdict");
  const { agent, baseFixture, coreFromFixture, NOW, transcript } = await import("../testing/fixtures");
  const OUTER = "aaaaaaaa-2222-4222-8333-00000000a17c", INNER = "bbbbbbbb-2222-4222-8333-00000000a17c", CX = "cccccccc-2222-4222-8333-00000000a17c";
  const fx = baseFixture("modularos", {
    claude: [agent({ sessionId: OUTER, pid: 1001, status: "busy" })],
    transcripts: { [OUTER]: transcript({ mtime: NOW - 30_000, lastAssistant: "Working.", turns: 2, lastEvent: "assistant-text" }) },
  });
  // Sesje wewnętrznych agentów zna tylko ich własny hook (proces, który go uruchomił).
  const hookPids = { sidOf: (pid: number) => (pid === 1101 ? INNER : pid === 1201 ? CX : null) };
  const { core } = await coreFromFixture(fx, { hookPids, startServer: async () => ({ port: 1, close: () => undefined, hasPending: () => false }) as never });
  t.after(() => core.stop());
  core.list();
  // Terminal.app → zsh → claude 1001 (zewnętrzna sesja) → powłoka narzędzia → claude -p 1101 / codex exec 1201 → … → polecenie.
  const CPS = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    " 1001   101 ttys001  S+   09:00 claude",
    " 1002  1001 ??       Ss   00:02 /bin/zsh -c claude -p",
    " 1101  1002 ??       S    00:01 claude -p --allowedTools Bash(modularos:*) change the sound",
    " 1102  1101 ??       Ss   00:01 /bin/zsh -c modularos",
    ` 1103  1102 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
    " 1201  1002 ??       S    00:01 codex exec change the sound",
    " 1202  1201 ??       Ss   00:01 /bin/zsh -lc modularos",
    ` 1203  1202 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  ].join("\n");
  const table = new ProcTable({ run: async () => CPS });
  await table.refresh();
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
    tree: { spawned: async () => false }, sessionForPid: (pid) => core.agentSessionsForPid(pid), turns: AGENT_TURNS, switchOn: () => true,
  };
  const peerOf = (pid: number) => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: `p${pid}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
  });
  assert.deepEqual([core.agentSessionsForPid(1001), core.agentSessionsForPid(1101), core.agentSessionsForPid(1201)], [[OUTER], [INNER], [CX]]);
  for (const [pid, inner, kind] of [[1103, INNER, "claude"], [1203, CX, "codex"]] as const) {
    const f = await gatherCallerFacts("change", await peerOf(pid), deps);
    assert.deepEqual([f.agent, f.sid, f.sids, f.agentUnknown], [kind, inner, [inner, OUTER], false], `${kind}: sesje obu agentów`);
    assert.equal(agentVerdict(f), null, `${kind}: bez obcej tury przechodzi`);
  }
  AGENT_TURNS.markInput(OUTER, Date.now() - 60_000);
  try {
    for (const pid of [1103, 1203]) {
      for (const route of ["state", "log", "change", "show"] as const) {
        assert.equal(agentVerdict(await gatherCallerFacts(route, await peerOf(pid), deps)), "foreign-turn", `${pid} ${route}`);
      }
    }
  } finally {
    const at = Date.now() + 3_600_000;
    AGENT_TURNS.vouch(OUTER, at);
    AGENT_TURNS.onPrompt(OUTER, at);
  }
  assert.equal(AGENT_TURNS.isForeign(OUTER), false);
});

test("zagnieżdżony agent bez znanej sesji = odmowa; opakowanie tego samego agenta nad binarką nie jest osobnym agentem", async () => {
  const rows = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    "  300   101 ttys001  S+   09:00 node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js",
    "  301   300 ttys001  S+   09:00 /Users/x/.local/share/claude/versions/2.1.332/claude",
    "  302   301 ??       Ss   00:01 /bin/zsh -c modularos",
    `  303   302 ??       S    00:01 ${NODE} ${CLI} status`,
    "  304   302 ??       S    00:01 claude -p hello",
    "  305   304 ??       Ss   00:01 /bin/zsh -c modularos",
    `  306   305 ??       S    00:01 ${NODE} ${CLI} status`,
  ].join("\n");
  const table = new ProcTable({ run: async () => rows });
  await table.refresh();
  const W = "dddddddd-2222-4222-8333-00000000a17c";
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, tree: { spawned: async () => false },
    sessionForPid: (pid) => (pid === 301 || pid === 304 ? W : null), turns: new AgentTurns(), switchOn: () => true,
  };
  const peerOf = (pid: number) => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: `p${pid}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
  });
  const f = await gatherCallerFacts("state", await peerOf(303), deps);
  assert.deepEqual([f.agent, f.sids, f.agentUnknown], ["claude", [W], false], "node z paczką claude-code nad binarką = jedna sesja");
  assert.equal(agentVerdict(f), null);
  // Zewnętrzny agent bez żadnej sesji: obcej tury nie da się sprawdzić.
  deps.sessionForPid = (pid) => (pid === 304 ? W : null);
  const g = await gatherCallerFacts("state", await peerOf(306), deps);
  assert.equal(g.agentUnknown, true);
  assert.equal(agentVerdict(g), "unknown-caller");
});

// ── Wołający bez agenta: terminal sterujący albo aplikacja terminala ────────────────────────────────────

test("osierocony proces bez TTY i bez agenta = unknown-caller; człowiek z TTY przechodzi; agent z TTY (script) nadal podlega obcej turze", async () => {
  const rows = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    `  110   101 ttys001  S    00:01 ${NODE} ${CLI} status`,
    `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
    "  201   200 ??       Ss   00:01 /bin/zsh -c modularos",
    `  202   201 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
    "  260   201 ??       S    00:01 script -q /dev/null modularos set notch.sound=on",
    `  261   260 ttys009  Ss+  00:01 ${NODE} ${CLI} set notch.sound=on`,
    // `(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT nohup modularos set … &)`: rodzic 1, bez tty i bez śladów agenta.
    `  940     1 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
    // Człowiek przez ssh, w tmux i w terminalu edytora.
    "  400     1 ??       Ss   10:00 /usr/sbin/sshd -D",
    "  401   400 ??       Ss   10:00 sshd-session: x [priv]",
    "  402   401 ttys020  Ss   10:00 -zsh",
    `  403   402 ttys020  S+   00:01 ${NODE} ${CLI} status`,
    "  500     1 ??       Ss   10:00 tmux new -s work",
    "  501   500 ttys021  Ss   10:00 -zsh",
    `  502   501 ttys021  S+   00:01 ${NODE} ${CLI} status`,
    "  600     1 ??       S    10:00 /Applications/Visual Studio Code.app/Contents/MacOS/Electron",
    "  601   600 ??       S    10:00 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper",
    "  602   601 ttys022  Ss   10:00 /bin/zsh -il",
    `  603   602 ttys022  S+   00:01 ${NODE} ${CLI} status`,
    // Terminal bez tty w kolumnie (np. pomocnik aplikacji): rozpoznany po aplikacji w łańcuchu.
    `  604   601 ??       S    00:01 ${NODE} ${CLI} status`,
  ].join("\n");
  const table = new ProcTable({ run: async () => rows });
  await table.refresh();
  const turns = new AgentTurns();
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, tree: { spawned: async () => false },
    sessionForPid: (pid) => (pid === 200 ? SID : null), turns, switchOn: () => true,
  };
  const verdict = async (pid: number, route: AgentRoute = "change", disabled = new Set<string>()) => agentVerdict(await gatherCallerFacts(route,
    await identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
      lsof: async () => ({ code: 0, stdout: `p${pid}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
    }), deps), disabled);
  for (const route of ["state", "log", "change", "show"] as const) assert.equal(await verdict(940, route), "unknown-caller", `osierocony ${route}`);
  assert.equal(await verdict(940, "change", new Set(["R2"])), null, "bez R2 osierocony proces by przeszedł");
  for (const pid of [110, 403, 502, 603, 604]) assert.equal(await verdict(pid), null, `człowiek ${pid}`);
  // Zwykła droga: claude w terminalu → Bash (bez tty) → modularos.
  assert.equal(await verdict(202), null, "claude → Bash → modularos");
  assert.equal(await verdict(261), null, "agent z tty przez script, bez obcej tury");
  turns.markInput(SID, 1_000);
  assert.equal(await verdict(261), "foreign-turn", "tty nie zdejmuje reguły obcej tury");
  assert.equal(await verdict(202), "foreign-turn");
});

// ── UserPromptSubmit: tylko hook tej sesji, poza narzędziem, zdejmuje znacznik ──────────────────────────

/** Usługa z tablicą procesów: 200 = claude sesji SID, 203 = curl z powłoki narzędzia, 271 = shim pakietu pod agentem
 *  sesji, 281 = shim pod agentem innej sesji, 290 = skrypt spoza pakietu. Zdarzenia magazynu sesji idą do tur. */
async function promptRig(t: import("node:test").TestContext) {
  const { startDockServer } = await import("./dock-server");
  const { PeerGuard } = await import("./peer-guard");
  const OTHER = "eeeeeeee-2222-4222-8333-00000000a17c";
  const rows = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
    "  201   200 ??       Ss   00:01 /bin/zsh -c curl",
    "  203   201 ??       S    00:01 curl -s -X POST http://127.0.0.1:47960/hook/observe",
    // Shim hooków tego pakietu uruchomiony przez launcher pod agentem sesji (hook przez polecenie).
    "  270   200 ??       S    00:01 /bin/sh /Users/x/.modular-context/dock/dock-hook.sh --observe --agent claude --port 47960",
    `  271   270 ??       S    00:01 ${NODE} ${PKG}/Contents/Resources/daemon/dock-hook.cjs --observe --agent claude --port 47960`,
    // Ten sam shim, ale pod agentem innej sesji, i obcy skrypt pod agentem sesji.
    `  205   101 ttys001  S+   09:00 claude --session-id ${OTHER}`,
    "  280   205 ??       S    00:01 /bin/sh /Users/x/.modular-context/dock/dock-hook.sh --observe --agent claude --port 47960",
    `  281   280 ??       S    00:01 ${NODE} ${PKG}/Contents/Resources/daemon/dock-hook.cjs --observe --agent claude --port 47960`,
    `  290   201 ??       S    00:01 ${NODE} /tmp/fake/Contents/Resources/daemon/dock-hook.cjs --observe --agent claude --port 47960`,
  ].join("\n");
  const table = new ProcTable({ run: async () => rows });
  await table.refresh();
  const turns = new AgentTurns();
  const sessions = new SessionStore();
  // Jak InputService w rdzeniu: zdarzenia magazynu sesji idą do tur.
  const off = sessions.onChange((_s, info) => turns.onEvent(info.event as never));
  t.after(off);
  const on = { client: 203 };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions,
  }, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify: async () => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
        lsof: async () => ({ code: 0, stdout: `p${on.client}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
      }),
      procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, turns,
      sessionForPid: (pid) => (pid === 200 ? SID : pid === 205 ? OTHER : null),
    },
  });
  t.after(() => server.close());
  const hook = async (client: number, body: Record<string, unknown>, route = "/hook/observe") => {
    on.client = client;
    const r = await fetch(`http://127.0.0.1:${server.port}${route}`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ session_id: SID, cwd: "/p", ...body }) });
    assert.equal(r.status, 200);
    await r.text();
  };
  const prompt = (client: number) => hook(client, { hook_event_name: "UserPromptSubmit", prompt: "go on" });
  return { turns, sessions, hook, prompt };
}

test("podrobiony UserPromptSubmit przez POST /hook/observe nie zdejmuje znacznika; prawdziwy hook po Stop zdejmuje", async (t) => {
  const { turns, sessions, hook, prompt } = await promptRig(t);
  turns.markInput(SID, Date.now() - 60_000);
  // Zły klient: curl z powłoki narzędzia, shim pod agentem innej sesji, skrypt spoza pakietu.
  for (const client of [203, 281, 290]) {
    await prompt(client);
    assert.equal(turns.isForeign(SID), true, `klient ${client}`);
  }
  assert.ok(sessions.state.sessions[SID], "zdarzenie i tak trafia do stanu sesji");
  // Prawdziwy shim tej sesji, ale w trakcie wywołania narzędzia (prośba o zgodę na Bash bez PostToolUse).
  await hook(200, { hook_event_name: "PreToolUse", tool_name: "Bash", tool_use_id: "toolu_forge1", tool_input: { command: "x" } });
  assert.equal(turns.toolRunning(SID), true);
  await prompt(271);
  await prompt(200);
  assert.equal(turns.isForeign(SID), true, "prompt w trakcie narzędzia nie zdejmuje znacznika");
  await hook(200, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "toolu_forge1" }, "/hook/observe-lite");
  assert.equal(turns.toolRunning(SID), false);
  await hook(200, { hook_event_name: "PreToolUse", tool_name: "Bash", tool_use_id: "toolu_forge2", tool_input: { command: "x" } });
  await hook(200, { hook_event_name: "Stop", last_assistant_message: "Done." });
  assert.equal(turns.toolRunning(SID), false, "Stop kończy wywołania tury");
  assert.equal(turns.isForeign(SID), true, "Stop nie zdejmuje znacznika");
  // Shim pod Claude'em po Stop: Claude Code wysyła prompt wyłącznie hookiem http, więc shim nigdy go nie poręcza.
  await prompt(271);
  assert.equal(turns.isForeign(SID), true, "shim pod Claude'em");
  // Hook http: zdarzenie wysyła sam proces agenta sesji.
  turns.markInput(SID, Date.now() - 60_000);
  await prompt(203);
  assert.equal(turns.isForeign(SID), true);
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "hook http z procesu agenta");
});

test("podrobiony i prawdziwy UserPromptSubmit w tej samej milisekundzie: tylko prawdziwy zdejmuje znacznik, w obu kolejnościach", async (t) => {
  const { turns, sessions, hook, prompt } = await promptRig(t);
  // Zegar usługi stoi: każde żądanie dostaje tę samą chwilę, a magazyn sesji po pierwszym prompcie nie widzi zmiany.
  const T = Date.now();
  t.mock.method(Date, "now", () => T);
  await prompt(203);
  const rev = sessions.state.rev;
  // Podrobiony, potem prawdziwy.
  turns.markInput(SID, T - 60_000);
  await prompt(203);
  assert.equal(turns.isForeign(SID), true, "podrobiony pierwszy");
  await prompt(200);
  assert.equal(sessions.state.rev, rev, "prompty z tej samej chwili nie zmieniają stanu sesji");
  assert.equal(turns.isForeign(SID), false, "prawdziwy po podrobionym z tej samej milisekundy");
  // Prawdziwy, potem podrobiony.
  turns.markInput(SID, T - 60_000);
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "prawdziwy pierwszy");
  turns.markInput(SID, T - 60_000);
  await prompt(203);
  assert.equal(turns.isForeign(SID), true, "podrobiony po prawdziwym z tej samej milisekundy");
  // PostToolUse z tej samej chwili kończy wywołanie, choć stanu sesji nie zmienia.
  await hook(200, { hook_event_name: "PreToolUse", tool_name: "Bash", tool_use_id: "toolu_same1", tool_input: { command: "x" } });
  await hook(200, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "toolu_same1" }, "/hook/observe-lite");
  assert.equal(turns.toolRunning(SID), false, "koniec narzędzia z tej samej milisekundy");
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "prawdziwy po narzędziu z tej samej milisekundy");
});

// ── R4: zapisane pidy zadań Codexa jako korzenie drzewa usługi ──────────────────────────────────────────

test("osierocony potomek zadania Codexa, którego próbkowanie nie widziało: rozpoznany po pidzie zadania z magazynu Multiplayera", async (t) => {
  const { spawn } = await import("node:child_process");
  const { MultiplayerFlow } = await import("../multiplayer/flow");
  const { startDockServer } = await import("./dock-server");
  const { PeerGuard } = await import("./peer-guard");
  // Prawdziwe procesy: lider zadania zakłada własną grupę, zostawia potomka w tle i kończy się, zanim usługa go zobaczy.
  const leader = spawn("/bin/sh", ["-c", "sleep 30 >/dev/null 2>&1 & echo $!"], { detached: true, stdio: ["ignore", "pipe", "ignore"] });
  let out = "";
  leader.stdout!.on("data", (c: Buffer) => { out += c.toString(); });
  await new Promise<void>((resolve) => leader.once("close", () => resolve()));
  const lead = leader.pid!, orphan = Number(out.trim());
  assert.ok(Number.isSafeInteger(orphan) && orphan > 1, "pid potomka");
  t.after(() => { try { process.kill(orphan, "SIGKILL"); } catch { /* już nie żyje */ } });
  const tasks = [{ id: "t1", state: "working", codex: { pid: lead, started: "", bin: "codex" } },
    { id: "t2", state: "answered", codex: { pid: 999_999, started: "", bin: "codex", ended: true } }];
  const flow = new MultiplayerFlow({ events: {}, store: { listInbound: () => tasks } } as never, {} as never);
  assert.deepEqual(flow.codexTaskPids(), [lead], "tylko proces, o którym nie wiadomo, że się skończył");
  const serve = async (roots: boolean) => {
    const server = await startDockServer(0, {
      listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
      setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    }, {
      peerGuard: PeerGuard.fixed("human"),
      ...(roots ? { agentServiceRoots: () => flow.codexTaskPids() } : {}),
      agent: {
        identify: async () => ({ pid: orphan, kind: "human", chain: [orphan, 1] }), procs: () => undefined,
        ownPackage: async () => PKG, sessionForPid: () => null, switchOn: () => true, app: () => null,
        // Tylko R4: polecenie, tty i nieustalony łańcuch sprawdzają inne reguły.
        disabledRules: new Set(["R2", "R3"]),
      },
    });
    t.after(() => server.close());
    const r = await fetch(`http://127.0.0.1:${server.port}/api/agent/state`, { headers: { "X-MC-Dock": "1" } });
    return { status: r.status, error: ((await r.json()) as { error?: string }).error };
  };
  assert.deepEqual(await serve(true), { status: 403, error: "service-spawned" }, "korzeń z magazynu zadań");
  assert.deepEqual(await serve(false), { status: 503, error: "no-app" }, "bez korzenia usługa go nie zna");
});

test("korzenie drzewa usługi: tylko zadania trwające tego procesu; pid zakończonego zadania po ponownym użyciu nie daje service-spawned", async () => {
  const { MultiplayerFlow } = await import("../multiplayer/flow");
  const clock = { now: 1_800_000_000_000 };
  const tasks: Record<string, unknown>[] = [];
  const flow = new MultiplayerFlow({ events: {}, store: { listInbound: () => tasks } } as never, {} as never, { now: () => clock.now });
  const at = clock.now + 1_000;
  const codex = (pid: number, ended?: boolean) => ({ pid, started: "", bin: "codex", ...(ended === undefined ? {} : { ended }) });
  tasks.push(
    { id: "w", state: "working", workingAt: at, codex: codex(301) },
    { id: "a", state: "allowed", workingAt: null, codex: codex(302) },
    // Zakończone, nieudane i odpowiedziane bez zapisanego końca procesu (np. odczytane po restarcie).
    { id: "f", state: "failed", workingAt: at, codex: codex(303) },
    { id: "d", state: "answered", workingAt: at, codex: codex(304) },
    { id: "c", state: "canceled", workingAt: at, codex: codex(305) },
    // Trwające według zapisu, ale z poprzedniego procesu usługi; i trwające z zapisanym końcem procesu.
    { id: "o", state: "working", workingAt: clock.now - 60_000, codex: codex(306) },
    { id: "e", state: "working", workingAt: at, codex: codex(307, true) },
  );
  assert.deepEqual(flow.codexTaskPids(), [301, 302]);
  // Pid 303 (zadanie failed) dostał teraz zwykły proces człowieka w Terminalu: nie jest procesem usługi.
  const rows: [number, number, number][] = [[1, 0, 1], [100, 1, 100], [303, 100, 303], [301, SELF, 301], [SELF, 1, 800]];
  const tree = new ServiceTree({ selfPid: SELF, ps: psRows(rows), roots: () => flow.codexTaskPids() });
  assert.equal(await tree.spawned(303, [303, 100, 1]), false, "pid ponownie użyty");
  assert.equal(await tree.spawned(301, [301, SELF, 1]), true);
  // Bez zapisanego czasu startu `ps` nie potwierdzi procesu zadania sprzed restartu: dalej tylko 301 i 302.
  await flow.proofsSettled();
  assert.deepEqual(flow.codexTaskPids(), [301, 302]);
});

test("korzenie po restarcie usługi: żywy proces zadania sprzed restartu zostaje korzeniem, pid ponownie użyty nie", async (t) => {
  const { spawn } = await import("node:child_process");
  const { MultiplayerFlow } = await import("../multiplayer/flow");
  const live = () => {
    const c = spawn("/bin/sleep", ["30"], { stdio: "ignore" });
    t.after(() => { try { c.kill("SIGKILL"); } catch { /* już nie żyje */ } });
    return c.pid!;
  };
  const [same, reused, unconfirmed, failed] = [live(), live(), live(), live()];
  const STARTED = "Thu Nov 20 10:00:00 2026";
  // `ps -o lstart=,command=` widzi każdy z tych pidów jako proces Codexa uruchomiony w chwili STARTED.
  const ps = async () => `${STARTED} /usr/local/bin/codex exec --json --sandbox workspace-write\n`;
  const clock = { now: 1_800_000_000_000 };
  const before = clock.now - 60_000;
  const codex = (pid: number, started: string, ended?: boolean) => ({ pid, started, bin: "codex", ...(ended === undefined ? {} : { ended }) });
  const tasks = [
    // Trwające według zapisu, z poprzedniego procesu usługi; proces wciąż ten sam.
    { id: "r", state: "working", workingAt: before, codex: codex(same, STARTED) },
    // Trwające sprzed restartu, ale pid dostał inny proces (inny czas startu).
    { id: "u", state: "working", workingAt: before, codex: codex(reused, "Wed Nov 19 09:00:00 2026") },
    // Zatrzymanie po restarcie niepotwierdzone (`ended: false`), proces ten sam: nadal korzeń.
    { id: "n", state: "failed", workingAt: before, codex: codex(unconfirmed, STARTED, false) },
    // Nieudane bez zapisanego końca: nie jest korzeniem, nawet gdy `ps` widzi ten sam proces.
    { id: "f", state: "failed", workingAt: before, codex: codex(failed, STARTED) },
  ];
  const flow = new MultiplayerFlow({ events: {}, store: { listInbound: () => tasks } } as never, {} as never, { now: () => clock.now, ps });
  clock.now += 1_000;
  assert.deepEqual(flow.codexTaskPids(), [], "przed odpowiedzią `ps` nic sprzed restartu nie jest korzeniem");
  await flow.proofsSettled();
  assert.deepEqual(flow.codexTaskPids(), [same, unconfirmed]);
  const rows: [number, number, number][] = [[1, 0, 1], [same, 1, same], [reused, 1, reused], [unconfirmed, 1, unconfirmed], [failed, 1, failed],
    [7001, same, same], [7002, reused, reused], [7003, failed, failed], [SELF, 1, 800]];
  const tree = new ServiceTree({ selfPid: SELF, ps: psRows(rows), roots: () => flow.codexTaskPids() });
  assert.equal(await tree.spawned(7001, [7001, same, 1]), true, "potomek osieroconego zadania");
  assert.equal(await tree.spawned(7002, [7002, reused, 1]), false, "pid ponownie użyty");
  assert.equal(await tree.spawned(7003, [7003, failed, 1]), false, "zadanie nieudane");
});

// ── Poręczenie promptu: tylko launcher hooków tego pakietu wprost pod agentem ───────────────────────────────

const LAUNCHER = "/bin/sh /Users/x/.modular-context/dock/dock-hook.sh --observe --agent codex --port 47960";
const SHIM = `${NODE} ${PKG}/Contents/Resources/daemon/dock-hook.cjs --observe --agent codex --port 47960`;
const QDIR = "/Users/x/my work/it's here/dock";
const QLAUNCHER = `/bin/sh ${QDIR}/dock-hook.sh --observe --agent codex --port 47960`;
const QSHIM = SHIM;

test("łańcuch hooka: launcher pakietu i najwyżej jedna powłoka z dokładnie poleceniem hooka, wszystko świeże", () => {
  const p = (args: string, elapsedSec: number | null = 1) => ({ args, elapsedSec });
  const via = (shell: string, cmd = `MC_DOCK=2 ${LAUNCHER}`, age = 1) => [p(SHIM), p(LAUNCHER), p(`${shell} ${cmd}`, age)];
  const accepted: [string, ReturnType<typeof p>[]][] = [
    ["launcher wprost pod agentem", [p(SHIM), p(LAUNCHER)]],
    ["katalog ze spacją i apostrofem, polecenie powłoki w cudzysłowie", [p(QSHIM), p(QLAUNCHER), p(`/bin/zsh -c MC_DOCK=2 /bin/sh ${shellQuote(QDIR + "/dock-hook.sh")} --observe --agent codex --port 47960`)]],
    ...["/bin/sh -c", "sh -c", "/bin/bash -c", "bash -lc", "/bin/zsh -ic", "zsh -c", "/bin/dash -c", "/opt/homebrew/bin/bash -c",
      "/usr/local/bin/zsh -lc", "/usr/bin/env bash -c", "/usr/bin/env sh -lc"].map((sh): [string, ReturnType<typeof p>[]] => [sh, via(sh)]),
  ];
  for (const [what, chain] of accepted) {
    assert.equal(hookLaunchChain(chain), true, what);
    assert.equal(hookLaunchChain(chain, "codex"), true, `${what}: agent nad łańcuchem zgodny z --agent`);
    assert.equal(hookLaunchChain(chain, "claude"), false, `${what}: --agent codex pod Claude'em`);
  }
  const rejected: [string, ReturnType<typeof p>[]][] = [
    ["sam shim", [p(SHIM)]],
    ["powłoka narzędzia z innym poleceniem", via("/bin/zsh -c", `source /tmp/snap.sh && eval 'MC_DOCK=2 ${LAUNCHER}'`)],
    ["zadanie w tle", via("/bin/zsh -c", `MC_DOCK=2 ${LAUNCHER} &`)],
    ["polecenie bez MC_DOCK=2", via("/bin/sh -c", LAUNCHER)],
    ["inna powłoka niż sh, bash, zsh, dash", via("/opt/homebrew/bin/fish -c")],
    ["inne flagi powłoki", via("/bin/bash -xc")],
    ["powłoka starsza niż limit hooka", via("/bin/sh -c", `MC_DOCK=2 ${LAUNCHER}`, HOOK_CHAIN_MAX_AGE_SEC + 1)],
    ["dwie powłoki", [...via("/bin/sh -c"), p(`/bin/zsh -c MC_DOCK=2 ${LAUNCHER}`)]],
    ["launcher starszy niż limit hooka", [p(SHIM), p(LAUNCHER, 60)]],
    ["wiek nieznany", [p(SHIM, null), p(LAUNCHER)]],
    ["launcher spoza /bin/sh", [p(SHIM), p(LAUNCHER.replace("/bin/sh ", "/tmp/sh "))]],
    ["launcher innego portu niż shim", [p(SHIM), p(LAUNCHER.replace("47960", "47961"))]],
    ["inny skrypt niż dock-hook.sh", [p(SHIM), p(LAUNCHER.replace("dock-hook.sh", "other.sh"))]],
    ["powłoka zamiast launchera", [p(SHIM), p(`/bin/zsh -c ${LAUNCHER}`)]],
    ["katalog ze spacją bez cudzysłowu w poleceniu powłoki", [p(QSHIM), p(QLAUNCHER), p(`/bin/zsh -c MC_DOCK=2 ${QLAUNCHER}`)]],
    ["polecenie hooka i drugie polecenie", via("/bin/zsh -c", `MC_DOCK=2 ${LAUNCHER}; true`)],
  ];
  for (const [what, chain] of rejected) assert.equal(hookLaunchChain(chain), false, what);
});

/** Usługa z trasą hooków: klient żądania = `on.client` z atrapy `ps`; tury na zegarze `clock`. */
async function hookServer(t: { after(fn: () => void): void }, rows: string, sessionForPid: (pid: number) => string | null) {
  const { startDockServer } = await import("./dock-server");
  const { PeerGuard } = await import("./peer-guard");
  const table = new ProcTable({ run: async () => rows });
  await table.refresh();
  const clock = { now: Date.now() };
  const turns = new AgentTurns(() => clock.now);
  const sessions = new SessionStore();
  const off = sessions.onChange((_s, info) => turns.onEvent(info.event as never));
  t.after(off);
  const on = { client: 0 };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions,
  }, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify: async () => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
        lsof: async () => ({ code: 0, stdout: `p${on.client}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
      }),
      procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, turns, sessionForPid,
    },
  });
  t.after(() => server.close());
  const hook = async (client: number, body: Record<string, unknown>) => {
    // Zdarzenie z tej samej milisekundy co poprzednie magazyn sesji może uznać za brak zmiany: odstęp kilku ms.
    await new Promise((r) => setTimeout(r, 5));
    on.client = client;
    const r = await fetch(`http://127.0.0.1:${server.port}/hook/observe`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ session_id: SID, cwd: "/p", ...body }) });
    assert.equal(r.status, 200);
    await r.text();
  };
  let n = 0;
  const prompt = (client: number) => hook(client, { hook_event_name: "UserPromptSubmit", prompt: `go on ${++n}` });
  return { turns, clock, hook, prompt };
}

test("shim pod powłoką w tle pod agentem nie zdejmuje znacznika; prawdziwy launcher wprost pod agentem zdejmuje", async (t) => {
  const rows = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    `  200   101 ttys001  S+   09:00 codex resume ${SID}`,
    // Narzędzie agenta zostawiło w tle powłokę, która po chwili odpala launcher i shim tego pakietu.
    `  301   200 ??       S    00:03 /bin/zsh -c (sleep 2; MC_DOCK=2 ${LAUNCHER}) &`,
    `  302   301 ??       S    00:01 ${LAUNCHER}`,
    `  303   302 ??       S    00:01 ${SHIM}`,
    // Ta sama powłoka z dokładnie poleceniem hooka, ale uruchomiona dawno (zadanie w tle czeka na swoją chwilę).
    `  311   200 ??       S    02:00 /bin/zsh -c MC_DOCK=2 ${LAUNCHER}`,
    `  312   311 ??       S    00:01 ${LAUNCHER}`,
    `  313   312 ??       S    00:01 ${SHIM}`,
    // Powłoka narzędzia, a pod nią dopiero powłoka z poleceniem hooka.
    "  321   200 ??       Ss   00:02 /bin/zsh -c source /tmp/snap.sh && eval 'sh -c ...'",
    `  322   321 ??       S    00:01 /bin/sh -c MC_DOCK=2 ${LAUNCHER}`,
    `  323   322 ??       S    00:01 ${LAUNCHER}`,
    `  324   323 ??       S    00:01 ${SHIM}`,
    // Prawdziwe hooki: launcher wprost pod agentem i launcher pod jedną powłoką z poleceniem hooka.
    `  331   200 ??       S    00:01 ${LAUNCHER}`,
    `  332   331 ??       S    00:01 ${SHIM}`,
    `  341   200 ??       S    00:01 /usr/bin/env bash -lc MC_DOCK=2 ${LAUNCHER}`,
    `  342   341 ??       S    00:01 ${LAUNCHER}`,
    `  343   342 ??       S    00:01 ${SHIM}`,
  ].join("\n");
  const { turns, prompt } = await hookServer(t, rows, (pid) => (pid === 200 ? SID : null));
  turns.markInput(SID, Date.now() - 60_000);
  for (const client of [303, 313, 324]) {
    await prompt(client);
    assert.equal(turns.isForeign(SID), true, `shim ${client} nie poręcza promptu`);
  }
  await prompt(332);
  assert.equal(turns.isForeign(SID), false, "launcher wprost pod agentem");
  turns.markInput(SID, Date.now() - 60_000);
  await prompt(343);
  assert.equal(turns.isForeign(SID), false, "launcher pod jedną powłoką z poleceniem hooka");
});

test("shim pod claude nie zdejmuje znacznika (exec z narzędzia Bash); hook http Claude'a i prawdziwy launcher pod codex zdejmują", async (t) => {
  const CLAUDE_LAUNCHER = LAUNCHER.replace("--agent codex", "--agent claude");
  const CLAUDE_SHIM = SHIM.replace("--agent codex", "--agent claude");
  const CODEX_SID = "cccccccc-1111-4222-8333-00000000c0de";
  const rows = [
    "    1     0 ??       Ss   10:00 /sbin/launchd",
    "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    "  101   100 ttys001  Ss   10:00 -zsh",
    `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
    // Narzędzie Bash: `exec /bin/sh <dir>/dock-hook.sh --observe --agent claude --port N` z podrobionym zdarzeniem na
    // stdin. exec zostawia pid świeżej powłoki narzędzia, więc launcher stoi wprost pod Claude'em.
    `  401   200 ??       S    00:01 ${CLAUDE_LAUNCHER}`,
    `  402   401 ??       S    00:01 ${CLAUDE_SHIM}`,
    // To samo przez jedną powłokę z dokładnie poleceniem hooka.
    `  411   200 ??       S    00:01 /bin/zsh -c MC_DOCK=2 ${CLAUDE_LAUNCHER}`,
    `  412   411 ??       S    00:01 ${CLAUDE_LAUNCHER}`,
    `  413   412 ??       S    00:01 ${CLAUDE_SHIM}`,
    // Codex w drugiej karcie: launcher z --agent claude pod nim nie jest jego hookiem; prawdziwy launcher codex jest.
    "  102   100 ttys002  Ss   10:00 -zsh",
    `  500   102 ttys002  S+   09:00 codex resume ${CODEX_SID}`,
    `  501   500 ??       S    00:01 ${CLAUDE_LAUNCHER}`,
    `  502   501 ??       S    00:01 ${CLAUDE_SHIM}`,
    `  511   500 ??       S    00:01 ${LAUNCHER}`,
    `  512   511 ??       S    00:01 ${SHIM}`,
  ].join("\n");
  const { turns, prompt, hook } = await hookServer(t, rows, (pid) => (pid === 200 ? SID : pid === 500 ? CODEX_SID : null));
  turns.markInput(SID, Date.now() - 60_000);
  for (const client of [402, 413]) {
    await prompt(client);
    assert.equal(turns.isForeign(SID), true, `shim ${client} pod claude nie poręcza promptu`);
  }
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "hook http z procesu Claude'a");
  turns.markInput(CODEX_SID, Date.now() - 60_000);
  await hook(502, { session_id: CODEX_SID, hook_event_name: "UserPromptSubmit", prompt: "codex a" });
  assert.equal(turns.isForeign(CODEX_SID), true, "--agent launchera inny niż agent nad nim");
  await hook(512, { session_id: CODEX_SID, hook_event_name: "UserPromptSubmit", prompt: "codex b" });
  assert.equal(turns.isForeign(CODEX_SID), false, "prawdziwy launcher pod codex");
});

// ── Droga awaryjna znacznika: przerwane narzędzie nie blokuje promptu człowieka na zawsze ────────────────

const HOOK_ROWS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ??       Ss   00:01 /bin/zsh -c curl",
  "  203   201 ??       S    00:01 curl -s -X POST http://127.0.0.1:47960/hook/observe",
].join("\n");

test("Esc w trakcie narzędzia: następny prompt po Stop zdejmuje znacznik; po 30 s przerwane narzędzie przestaje blokować", async (t) => {
  // Hook http: zdarzenie wysyła sam proces agenta sesji (200).
  const { turns, clock, hook, prompt } = await hookServer(t, HOOK_ROWS, (pid) => (pid === 200 ? SID : null));
  turns.markInput(SID, Date.now() - 60_000);
  // Bash w obcej turze; człowiek przerywa go Esc: ani PostToolUse, ani Stop.
  await hook(200, { hook_event_name: "PreToolUse", tool_name: "Bash", tool_use_id: "toolu_esc1", tool_input: { command: "sleep 100" } });
  await prompt(200);
  assert.equal(turns.isForeign(SID), true, "zaraz po przerwaniu narzędzie nadal się liczy");
  // Tura tego promptu kończy się Stop; następny prompt człowieka zdejmuje znacznik.
  await hook(200, { hook_event_name: "Stop", last_assistant_message: "Done." });
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "prompt po Stop");
  // To samo bez Stop: po TOOL_STALE_MS przerwane narzędzie nie blokuje już poręczenia.
  turns.markInput(SID, Date.now() - 60_000);
  await hook(200, { hook_event_name: "PreToolUse", tool_name: "Bash", tool_use_id: "toolu_esc2", tool_input: { command: "sleep 100" } });
  clock.now += TOOL_STALE_MS - 1_000;
  await prompt(200);
  assert.equal(turns.isForeign(SID), true, "przed upływem limitu znacznik zostaje");
  clock.now += 2_000;
  await prompt(200);
  assert.equal(turns.isForeign(SID), false, "po upływie limitu prompt człowieka zdejmuje znacznik");
});

test("znacznik obcej tury nie wygasa sam z czasem; prompt bez poręczenia go nie zdejmuje nawet po długim czasie", async (t) => {
  const { turns, clock, prompt } = await hookServer(t, HOOK_ROWS, (pid) => (pid === 200 ? SID : null));
  turns.markInput(SID, Date.now() - 60_000);
  clock.now += 7 * 24 * 3600_000;
  assert.equal(turns.isForeign(SID), true, "tydzień później");
  await prompt(203);
  assert.equal(turns.isForeign(SID), true, "curl z powłoki narzędzia");
  await prompt(200);
  assert.equal(turns.isForeign(SID), false);
});

test("zgoda rozstrzygnięta po długim czekaniu: wiek wpisu narzędzia liczy się od rozstrzygnięcia, nie od prośby", () => {
  const clock = { now: 1_000 };
  const turns = new AgentTurns(() => clock.now);
  const asked = (id: string, requestId: string) => turns.onEvent({ kind: "decision.requested", sid: SID, toolUseId: id, toolName: "Bash", requestId });
  const stale = () => { turns.dropStaleTools(SID); return !turns.toolRunning(SID); };
  for (const how of [{ kind: "decision.answered" }, { kind: "decision.resolved", how: "terminal" }, { kind: "decision.passthrough" }]) {
    asked(`toolu_${how.kind}`, `req-${how.kind}`);
    clock.now += TOOL_STALE_MS + 10_000;
    turns.onEvent({ ...how, sid: SID, requestId: `req-${how.kind}` });
    clock.now += TOOL_STALE_MS - 1_000;
    assert.equal(stale(), false, `${how.kind}: zatwierdzone polecenie nadal trwa`);
    clock.now += 2_000;
    assert.equal(stale(), true, `${how.kind}: limit od rozstrzygnięcia`);
  }
  // Bez rozstrzygnięcia (albo z rozstrzygnięciem innej prośby) liczy się chwila prośby.
  asked("toolu_x", "req-x");
  clock.now += TOOL_STALE_MS + 10_000;
  turns.onEvent({ kind: "decision.answered", sid: SID, requestId: "req-other" });
  assert.equal(stale(), true);
});

test("prośba o zgodę bez tool_use_id: PostToolUse tego narzędzia zdejmuje jej wpis", () => {
  const turns = new AgentTurns(() => 1_000);
  turns.onEvent({ kind: "decision.requested", sid: SID, toolUseId: null, toolName: "Bash" });
  assert.equal(turns.toolRunning(SID), true);
  turns.onEvent({ kind: "tool.post", sid: SID, toolUseId: "toolu_perm1", toolName: "Bash" });
  assert.equal(turns.toolRunning(SID), false);
  turns.onEvent({ kind: "decision.requested", sid: SID, toolUseId: null, toolName: "Bash" });
  turns.onEvent({ kind: "tool.post", sid: SID, toolUseId: "toolu_perm2", toolName: "Edit" });
  assert.equal(turns.toolRunning(SID), true, "PostToolUse innego narzędzia nie zdejmuje wpisu");
});

// ── Wołający bez agenta: aplikacja terminala albo powłoka logowania, sam tty nie wystarcza ───────────────

test("człowiek w każdym znanym terminalu przechodzi; osierocony `script` z tty bez terminala w łańcuchu = unknown-caller", async () => {
  // Każdy wiersz tabeli: łańcuch od procesu pod launchd do polecenia (pidy nadawane po kolei). Powłoka w aplikacji
  // jest celowo bez logowania (`zsh -i`), żeby wiersz sprawdzał rozpoznanie samej aplikacji.
  type Link = string | { args: string; tty: boolean };
  const HUMANS: [string, Link[]][] = [
    ["Terminal", ["/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "login -pf nora", "-zsh"]],
    ["Terminal bez login", ["/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "/bin/zsh -i"]],
    ["iTerm2", ["/Applications/iTerm.app/Contents/MacOS/iTerm2", "/Applications/iTerm.app/Contents/MacOS/iTermServer-3.5.0 /x/iterm2-daemon-1.socket", "/bin/zsh -i"]],
    ["Ghostty", ["/Applications/Ghostty.app/Contents/MacOS/ghostty", "/bin/zsh -i"]],
    ["kitty", ["/Applications/kitty.app/Contents/MacOS/kitty", "/bin/zsh -i"]],
    ["Alacritty", ["/Applications/Alacritty.app/Contents/MacOS/alacritty", "/bin/zsh -i"]],
    ["WezTerm", ["/Applications/WezTerm.app/Contents/MacOS/wezterm-gui", "/bin/zsh -i"]],
    ["Warp", ["/Applications/Warp.app/Contents/MacOS/stable", "/bin/zsh -i"]],
    ["VS Code", ["/Applications/Visual Studio Code.app/Contents/MacOS/Electron",
      "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin) --type=utility", "/bin/zsh -i"]],
    ["Cursor", ["/Applications/Cursor.app/Contents/MacOS/Cursor",
      "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin) --type=utility", "/bin/zsh -i"]],
    ["tmux", ["tmux new -s work", "zsh"]],
    ["screen", ["SCREEN -S work", "screen -S work", "zsh"]],
    ["sshd", ["/usr/sbin/sshd -D", "sshd-session: nora [priv]", "/bin/zsh -i"]],
    ["login", ["login -pf nora", "/bin/zsh -i"]],
    ["powłoka logowania", ["-zsh"]],
    ...([["IntelliJ IDEA", "IntelliJ IDEA.app/Contents/MacOS/idea"], ["IntelliJ IDEA CE", "IntelliJ IDEA CE.app/Contents/MacOS/idea"],
      ["PyCharm", "PyCharm.app/Contents/MacOS/pycharm"], ["PyCharm CE", "PyCharm CE.app/Contents/MacOS/pycharm"],
      ["WebStorm", "WebStorm.app/Contents/MacOS/webstorm"], ["GoLand", "GoLand.app/Contents/MacOS/goland"],
      ["CLion", "CLion.app/Contents/MacOS/clion"], ["RubyMine", "RubyMine.app/Contents/MacOS/rubymine"],
      ["PhpStorm", "PhpStorm.app/Contents/MacOS/phpstorm"], ["Rider", "Rider.app/Contents/MacOS/rider"],
      ["DataGrip", "DataGrip.app/Contents/MacOS/datagrip"], ["Android Studio", "Android Studio.app/Contents/MacOS/studio"],
      ["Fleet", "Fleet.app/Contents/MacOS/Fleet"], ["Nova", "Nova.app/Contents/MacOS/Nova"],
      ["Emacs", "Emacs.app/Contents/MacOS/Emacs"]] as const).map(([name, exe]): [string, Link[]] => [name, [`/Applications/${exe}`, "/bin/zsh -i"]]),
    ["JetBrains Toolbox w katalogu domowym", ["/Users/x/Applications/PyCharm Professional Edition.app/Contents/MacOS/pycharm", "/bin/zsh -i"]],
    // Powłoka logowania z flagą pod terminalem spoza listy aplikacji: ma tty i rodzica innego niż launchd.
    ...["zsh -l", "/bin/zsh -l", "zsh --login", "/bin/zsh -l -i", "bash -l", "/opt/homebrew/bin/bash --login", "/bin/bash -il"]
      .map((sh): [string, Link[]] => [`powłoka logowania ${sh}`, ["/Applications/Kaku.app/Contents/MacOS/kaku", sh]]),
    ...([["IntelliJ IDEA Ultimate", "IntelliJ IDEA Ultimate.app/Contents/MacOS/idea"],
      ["Android Studio Preview", "Android Studio Preview.app/Contents/MacOS/studio"], ["GoLand z wersją", "GoLand 2024.3.app/Contents/MacOS/goland"],
      ["WebStorm EAP", "WebStorm EAP.app/Contents/MacOS/webstorm"]] as const)
      .map(([name, exe]): [string, Link[]] => [name, [`/Users/x/Applications/${exe}`, "/bin/zsh -i"]]),
    ["terminal w /nix/store", ["/nix/store/abc-kitty-0.35/Applications/kitty.app/Contents/MacOS/kitty", "/bin/zsh -i"]],
    ["terminal na dysku zewnętrznym", ["/Volumes/Dysk/Apps/Ghostty.app/Contents/MacOS/ghostty", "/bin/zsh -i"]],
  ];
  const STRANGERS: [string, Link[]][] = [
    ["osierocony script", ["script -q /dev/null /Users/x/.local/bin/modularos set notch.sound=on"]],
    ["script z powłoką z flagą -l", ["script -q /dev/null zsh -l -c modularos", "zsh -l -c modularos"]],
    ["interaktywna powłoka bez terminala", ["script -q /dev/null zsh -i", "/bin/zsh -i"]],
    ["powłoka logowania z poleceniem", ["script -q /dev/null bash -c x", "-zsh -c modularos"]],
    ["zsh --login z poleceniem", ["script -q /dev/null zsh --login -c modularos", "zsh --login -c modularos"]],
    ["bash -l ze skryptem", ["/bin/bash -l /tmp/run.sh"]],
    ["inna powłoka z -l", ["/opt/homebrew/bin/fish -l"]],
    ["aplikacja o podobnej nazwie", ["/Applications/Novak.app/Contents/MacOS/Novak", "/bin/zsh -i"]],
    // Powłoka logowania z flagą liczy się tylko z tty i pod rodzicem innym niż launchd (`printf … | zsh -l`).
    ["zsh -l bez tty pod launchd", [{ args: "zsh -l", tty: false }]],
    ["zsh -l z tty pod launchd", ["zsh -l"]],
    ["zsh -l bez tty pod innym procesem", ["/usr/local/bin/runner", { args: "/bin/zsh -l", tty: false }]],
    // Pakiet aplikacji terminala: postać `/<Nazwa>.app/Contents/`, poza katalogiem tymczasowym, znana nazwa.
    ["pakiet w /tmp bez Contents", ["/tmp/PyCharm.app/x", "/bin/zsh -i"]],
    ["pakiet bez Contents", ["/Users/x/PyCharm.app/x", "/bin/zsh -i"]],
    ["Terminal w /tmp", ["/tmp/Terminal.app/Contents/MacOS/Terminal", "/bin/zsh -i"]],
    ["Terminal w /private/var/folders", ["/private/var/folders/ab/T/Terminal.app/Contents/MacOS/Terminal", "/bin/zsh -i"]],
    ["Terminal przez człon ..", ["/Applications/../tmp/Terminal.app/Contents/MacOS/Terminal", "/bin/zsh -i"]],
    ["obca nazwa z przedrostkiem JetBrains", ["/Applications/RiderX.app/Contents/MacOS/x", "/bin/zsh -i"]],
    ["obca nazwa po spacji", ["/Applications/PyCharm Evil.app/Contents/MacOS/x", "/bin/zsh -i"]],
  ];
  const lines = ["    1     0 ??       Ss   10:00 /sbin/launchd"];
  const clients = new Map<string, number>();
  let pid = 1000;
  for (const [what, chain] of [...HUMANS, ...STRANGERS]) {
    let parent = 1;
    for (const link of [...chain, `${NODE} ${CLI} set notch.sound=on`]) {
      const { args, tty } = typeof link === "string" ? { args: link, tty: true } : link;
      pid += 1;
      lines.push(`${String(pid).padStart(5)} ${String(parent).padStart(5)} ${tty ? "ttys030" : "??     "}  S    00:01 ${args}`);
      parent = pid;
    }
    clients.set(what, pid);
    pid += 10;
  }
  const table = new ProcTable({ run: async () => lines.join("\n") });
  await table.refresh();
  const deps: GatherDeps = {
    procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
    tree: new ServiceTree({ selfPid: SELF, ps: psRows([[1, 0, 1], [SELF, 1, 800]]) }),
    sessionForPid: () => null, turns: new AgentTurns(), switchOn: () => true,
  };
  const verdict = async (client: number, disabled = new Set<string>()) => agentVerdict(await gatherCallerFacts("change",
    await identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
      lsof: async () => ({ code: 0, stdout: `p${client}\nn127.0.0.1:50000->127.0.0.1:47960\n` }), procTable: table, envOf: async () => "", selfPid: 4242,
    }), deps), disabled);
  for (const [what] of HUMANS) assert.equal(await verdict(clients.get(what)!), null, what);
  for (const [what] of STRANGERS) {
    assert.equal(await verdict(clients.get(what)!), "unknown-caller", what);
    assert.equal(await verdict(clients.get(what)!, new Set(["R2"])), null, `${what}: zatrzymuje go R2`);
  }
});
