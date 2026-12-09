/** Prośba o zgodę (i pytanie) znika z karty, gdy ten sam agent poszedł dalej bez odpowiedzi z tablicy
 *  (hook-intake: `movedOnEvidence`, how „moved-on”). Atrapy zdarzeń hooków — bez prawdziwego Claude Code.
 *  Linia zaufania: wygaszenie oddaje hookowi `{}` (żadnej zgody ani odmowy), a prawdziwa, nadal czekająca prośba
 *  nie znika od innej sesji, starszych zdarzeń, innego subagenta ani równoległych narzędzi tylko-do-odczytu. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { SessionStore } from "../session-store";
import { ControlBridge, HOOK_TIMEOUT_MS, type SettleHow } from "./control-bridge";
import { HookIntake, MOVED_ON_MARGIN_MS, exclusiveCall, hostedReply } from "./hook-intake";

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
const OTHER = "fedcba98-7654-3210-fedc-ba9876543210";
const NO_TERMINAL = { mcTerminalId: null, termSessionId: null, termProgram: null };
/** Polecenie jak na zgłoszonej karcie: przypisanie, mkdir, ls — wykonywane wyłącznie samo. */
const STUCK = { command: "S=/private/tmp/proba/scratchpad/gif; mkdir -p $S && ls -la $S", description: "Prepare folder" };

const permission = (tool_input: Record<string, unknown>, tool_name = "Bash", sid = SID) =>
  ({ session_id: sid, hook_event_name: "PermissionRequest", cwd: "/w", permission_mode: "auto",
    tool_name, tool_input, transcript_path: "/t.jsonl" });

/** Wspólny sztuczny zegar dla mostka, przyjmowania hooków i stanu; widz tablicy jest (prośba czeka do limitu). */
function rig(t: { after(fn: () => void): void }) {
  const clock = { now: 1_800_000_000_000 };
  const sessions = new SessionStore({ now: () => clock.now });
  const bridge = new ControlBridge(HOOK_TIMEOUT_MS, () => clock.now);
  const intake = new HookIntake(bridge, sessions, () => clock.now, { viewerActive: () => true });
  t.after(() => { bridge.close(); intake.close(); });
  const settled: [string, SettleHow][] = [];
  bridge.onSettled((info) => settled.push([info.requestId, info.how]));
  const advance = (ms: number) => { clock.now += ms; };
  const observe = (name: string, extra: Record<string, unknown> = {}, sid = SID, lite = false) =>
    intake.observe(JSON.stringify({ session_id: sid, hook_event_name: name, cwd: "/w", transcript_path: "/t.jsonl", ...extra }),
      NO_TERMINAL, lite, clock.now);
  /** Zakończone narzędzie (trasa lite, jak w tabeli hooków): `ranMs` = duration_ms; bez niego pole nie istnieje. */
  const post = (tool_name: string, tool_input: Record<string, unknown>, ranMs: number | null, extra: Record<string, unknown> = {}, sid = SID) =>
    observe("PostToolUse", { tool_name, tool_input, tool_use_id: `toolu_${Math.random().toString(36).slice(2)}`,
      tool_response: {}, ...(ranMs === null ? {} : { duration_ms: ranMs }), ...extra }, sid, true);
  const decide = (tool_input: Record<string, unknown>, tool_name = "Bash", extra: Record<string, unknown> = {}, sid = SID) => {
    const outs: object[] = [];
    intake.decide({ ...permission(tool_input, tool_name, sid), ...extra }, NO_TERMINAL, (o) => outs.push(o));
    const open = bridge.openFor(sid);
    return { outs, requestId: open[open.length - 1]!.requestId };
  };
  const card = (sid = SID) => bridge.decorate([]).find((a) => a.sessionId === sid)?.request ?? null;
  const rec = (sid = SID) => sessions.state.sessions[sid];
  return { clock, sessions, bridge, intake, settled, advance, observe, post, decide, card, rec };
}

test("zgłoszony przebieg: prośba o Bash, odmowa poza tablicą bez zerwania hooka, sesja pracuje dalej → karta znika sama, hook dostaje {}", (t) => {
  const r = rig(t);
  r.observe("SessionStart", { source: "startup" });
  r.observe("UserPromptSubmit", { prompt: "zrób gif" });
  const stuck = r.decide(STUCK);
  assert.equal(r.card()?.id, stuck.requestId, "karta zgody stoi");
  assert.equal(r.rec().phase, "blocked");
  // Agent dostał odmowę od Claude Code i po odpowiedzi modelu robi następne rzeczy: czyta plik, potem inne polecenie.
  r.advance(4_000);
  // Odczyt ruszył ~4 s po prośbie, a Bash z mkdir biegnie wyłącznie sam: czekający Bash już nie biegnie.
  r.post("Read", { file_path: "/w/a.md" }, 40);
  assert.equal(r.card(), null, "karta znika bez żadnej akcji człowieka");
  assert.deepEqual(stuck.outs, [{}], "hook dostaje pustą odpowiedź — żadnej zgody ani odmowy");
  assert.deepEqual(r.settled, [[stuck.requestId, "moved-on"]]);
  assert.equal(r.rec().phase, "working", "sesja pracuje, nie „dialog w terminalu”");
  assert.deepEqual(r.rec().pending, []);
  // Spóźnione kliknięcie na karcie nie trafia już do agenta.
  assert.throws(() => r.bridge.respond({ id: `c:${SID}`, requestId: stuck.requestId, action: "allow" }, []),
    (e: any) => e.status === 409 && e.message === "request expired or already answered");
});

test("dowód z narzędzia wyłącznego: czekające tylko-do-odczytu (WebFetch) zamyka dopiero późniejsze polecenie zmieniające stan", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const fetchReq = r.decide({ url: "https://example.org", prompt: "read" }, "WebFetch");
  r.advance(5_000);
  // Równoległe narzędzia tylko-do-odczytu tego agenta mogą biec obok czekającego WebFetch.
  r.post("Read", { file_path: "/w/b.md" }, 10);
  r.post("Grep", { pattern: "x" }, 10);
  r.post("Bash", { command: "ls -la /w 2>&1 | head -5" }, 10);
  r.post("Bash", { command: "echo \"a; rm -rf x\"" }, 10);
  assert.deepEqual(fetchReq.outs, [], "prośba czeka");
  assert.equal(r.card()?.id, fetchReq.requestId);
  r.post("Edit", { file_path: "/w/b.md", old_string: "a", new_string: "b" }, 30);
  assert.deepEqual(fetchReq.outs, [{}]);
  assert.equal(r.card(), null);
  assert.deepEqual(r.settled.at(-1), [fetchReq.requestId, "moved-on"]);
});

test("linia zaufania: czekająca prośba stoi mimo zdarzeń innej sesji, zdarzeń starszych niż prośba, innego subagenta i zdarzeń bez czasu startu", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  r.observe("UserPromptSubmit", {}, OTHER);
  const waiting = r.decide(STUCK);
  // 1) Inna sesja: wszystko, co w tej sesji zamknęłoby kartę.
  r.advance(10_000);
  r.post("Edit", { file_path: "/w/c.md", old_string: "a", new_string: "b" }, 5, {}, OTHER);
  r.observe("PreToolUse", { tool_name: "Write", tool_input: { file_path: "/w/d.md", content: "x" }, tool_use_id: "toolu_o1" }, OTHER);
  r.decide({ command: "rm -rf build" }, "Bash", {}, OTHER);
  r.observe("Stop", {}, OTHER);
  r.observe("UserPromptSubmit", {}, OTHER);
  r.observe("SessionEnd", { reason: "exit" }, OTHER);
  // 2) Ta sama sesja, ale narzędzie zaczęło się przed prośbą (albo w granicy zapasu): długi Edit z tej samej partii.
  r.post("Edit", { file_path: "/w/e.md", old_string: "a", new_string: "b" }, 10_000 - MOVED_ON_MARGIN_MS + 1);
  r.post("Write", { file_path: "/w/f.md", content: "x" }, 20_000);
  // 3) Bez duration_ms nie wiadomo, kiedy narzędzie ruszyło — to nie dowód.
  r.post("Edit", { file_path: "/w/g.md", old_string: "a", new_string: "b" }, null);
  r.observe("PostToolUseFailure", { tool_name: "Write", tool_input: { file_path: "/w/h.md", content: "x" }, tool_use_id: "toolu_f" }, SID, true);
  // 4) Inny subagent tej sesji ma własną kolejkę narzędzi.
  r.post("Edit", { file_path: "/w/i.md", old_string: "a", new_string: "b" }, 5, { agent_id: "agent-bg-1" });
  r.observe("PreToolUse", { tool_name: "Bash", tool_input: { command: "mkdir x" }, tool_use_id: "toolu_s1", agent_id: "agent-bg-1" });
  r.decide({ command: "touch /w/sub" }, "Bash", { agent_id: "agent-bg-1" });
  // 5) To samo wywołanie przysłane ponownie (ta sama nazwa i wejście) nie jest „innym wywołaniem”.
  r.decide(STUCK);
  assert.deepEqual(waiting.outs, [], "prośba nadal czeka na człowieka");
  assert.ok(r.bridge.openFor(SID).some((o) => o.requestId === waiting.requestId));
  assert.equal(r.card()?.id, waiting.requestId, "karta stoi");
  assert.ok(!r.settled.some(([id]) => id === waiting.requestId));
  // Prawdziwa odpowiedź z tablicy nadal dociera do agenta.
  r.bridge.respond({ id: `c:${SID}`, requestId: waiting.requestId, action: "deny" }, []);
  assert.equal((waiting.outs[0] as any).hookSpecificOutput.decision.behavior, "deny");
});

test("decyzja subagenta: zamyka ją dopiero późniejsze wywołanie TEGO subagenta; sesja główna jej nie rusza", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const sub = r.decide({ command: "npm run build && cp -r dist /w/out" }, "Bash", { agent_id: "agent-wf-2" });
  r.advance(6_000);
  r.post("Write", { file_path: "/w/main.md", content: "x" }, 5);
  r.observe("PreToolUse", { tool_name: "Edit", tool_input: { file_path: "/w/m.md" }, tool_use_id: "toolu_m" });
  assert.deepEqual(sub.outs, []);
  r.observe("PreToolUse", { tool_name: "Read", tool_input: { file_path: "/w/s.md" }, tool_use_id: "toolu_s", agent_id: "agent-wf-2" });
  assert.deepEqual(sub.outs, [{}], "polecenie z cp biegnie wyłącznie samo: każde późniejsze wywołanie tego subagenta dowodzi");
  assert.deepEqual(r.settled.at(-1), [sub.requestId, "moved-on"]);
});

test("nowa prośba tego samego agenta po zapasie wypiera starą: na karcie jest nowa, stara dostała {}", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const old = r.decide(STUCK);
  r.advance(1_000);
  // W granicy zapasu (np. dwie prośby z jednej partii): obie zostają, karta pokazuje pierwszą.
  const twin = r.decide({ command: "touch /w/twin" });
  assert.equal(r.bridge.openFor(SID).length, 2);
  assert.equal(r.card()?.id, old.requestId);
  r.advance(7_000);
  const fresh = r.decide({ command: "mkdir -p /w/second && touch /w/second/x" });
  assert.deepEqual(old.outs, [{}]);
  assert.deepEqual(twin.outs, [{}]);
  assert.equal(r.card()?.id, fresh.requestId, "widoczna jest prośba, na którą agent naprawdę czeka");
  assert.deepEqual(fresh.outs, []);
});

test("pytanie agenta (AskUserQuestion): karta i oddane do terminala pytanie znikają po późniejszym wywołaniu wyłącznym", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const q = { questions: [{ question: "Which format?", options: [{ label: "GIF" }, { label: "MP4" }] }] };
  const ask = r.decide(q, "AskUserQuestion");
  assert.equal(r.card()?.type, "question");
  r.advance(3_000);
  r.post("Read", { file_path: "/w/r.md" }, 5);
  assert.deepEqual(ask.outs, [], "czytanie może biec obok pytania");
  r.post("Bash", { command: "ffmpeg -i in.mov out.gif" }, 50);
  assert.deepEqual(ask.outs, [{}]);
  assert.equal(r.card(), null);
  // Pytanie oddane do terminala bez odpowiedzi (limit): czytanie go nie zdejmuje, późniejsze polecenie wyłączne tak.
  r.advance(1_000);
  const ask2 = r.decide({ questions: [{ question: "Where to save?", options: [{ label: "Here" }] }] }, "AskUserQuestion");
  r.bridge.settle(ask2.requestId, {}, "timeout");
  assert.ok(r.bridge.terminalAsk(SID));
  r.advance(3_000);
  r.post("Read", { file_path: "/w/r2.md" }, 5);
  r.post("Write", { file_path: "/w/early.md", content: "x" }, 5_000);
  assert.ok(r.bridge.terminalAsk(SID), "czytanie i narzędzie sprzed oddania nie zamykają okna pytania");
  r.post("Write", { file_path: "/w/later.md", content: "x" }, 5);
  assert.equal(r.bridge.terminalAsk(SID), null);
});

test("wygaszenie nigdy nie jest decyzją: hook dostaje dokładnie {}, zadanie hostowane nic na stdin, mostek nie zgłasza „Answered in terminal”", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const outs: { how?: SettleHow; output?: object } = {};
  const d = r.decide(STUCK);
  r.bridge.onSettled((info) => { outs.how = info.how; });
  r.advance(MOVED_ON_MARGIN_MS);
  r.observe("PreToolUse", { tool_name: "Write", tool_input: { file_path: "/w/x", content: "" }, tool_use_id: "toolu_w" });
  assert.equal(d.outs.length, 1);
  outs.output = d.outs[0];
  assert.deepEqual(outs.output, {}, "żadnego hookSpecificOutput — ani allow, ani deny");
  assert.equal(JSON.stringify(outs.output).includes("behavior"), false);
  assert.equal(outs.how, "moved-on");
  assert.deepEqual(r.bridge.recentTerminal(), [], "to nie jest odpowiedź człowieka w terminalu");
  assert.deepEqual(hostedReply({}, "moved-on", { input: {}, timeoutMs: 60_000 }), { response: null, stop: false, endClass: null });
});

test("karta hostowana (zadanie claude -p, kanał stdio) nie znika od późniejszych narzędzi", (t) => {
  const r = rig(t);
  r.observe("UserPromptSubmit");
  const seen: SettleHow[] = [];
  const h = r.intake.decideHosted({ hook_event_name: "PermissionRequest", session_id: SID, cwd: "/w", tool_name: "Bash",
    tool_input: { command: "mkdir out" }, tool_use_id: "toolu_hosted" }, (_o, how) => seen.push(how));
  r.advance(10_000);
  r.post("Edit", { file_path: "/w/a", old_string: "a", new_string: "b" }, 5);
  r.observe("PreToolUse", { tool_name: "Write", tool_input: { file_path: "/w/b" }, tool_use_id: "toolu_x" });
  assert.deepEqual(seen, []);
  assert.ok(r.bridge.openFor(SID).some((o) => o.requestId === h.requestId));
});

test("exclusiveCall: pewne tylko narzędzia zmieniające stan i polecenia z członem spoza listy tylko-do-odczytu", () => {
  const yes: [string, unknown][] = [
    ["Edit", {}], ["Write", {}], ["MultiEdit", {}], ["NotebookEdit", {}],
    ["Bash", STUCK], ["Bash", { command: "mkdir -p x" }], ["Bash", { command: "cd /w && rm -f a.txt" }],
    ["Bash", { command: "ls | xargs -n1 echo; touch done" }], ["Bash", { command: "A=1 B=2 ffmpeg -i a b" }],
    ["Bash", { command: "/bin/rm x" }],
  ];
  const no: [string, unknown][] = [
    ["Read", { file_path: "/a" }], ["WebFetch", {}], ["Grep", {}], ["Task", {}], ["mcp__x__y", {}], ["Bash", {}],
    ["Bash", { command: "ls -la 2>&1 | head" }], ["Bash", { command: "echo \"a; rm x\"" }], ["Bash", { command: "cat $(which rm)" }],
    ["Bash", { command: "echo `rm x`" }], ["Bash", { command: "cat <<EOF\nrm\nEOF" }], ["Bash", { command: "echo 'unterminated" }],
    ["Bash", { command: "git status && npm test" }], ["Bash", { command: "S=/x" }], ["Bash", { command: "rm\\ x" }],
    ["Bash", { command: "for f in *.md; do wc -l $f; done" }],
  ];
  for (const [tool, input] of yes) assert.equal(exclusiveCall(tool, input), true, `${tool} ${JSON.stringify(input)}`);
  for (const [tool, input] of no) assert.equal(exclusiveCall(tool, input), false, `${tool} ${JSON.stringify(input)}`);
});

// Prawdziwa trasa usługi: /hook/decide trzymany przez widza tablicy, /hook/observe-lite z PostToolUse, GET /api/agents.
test("trasa HTTP: karta zgody znika z /api/agents po późniejszym narzędziu tej sesji, hook dostaje {}", async (t) => {
  const sessions = new SessionStore();
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions };
  const server = await startDockServer(0, hooks, { viewerTimeoutMs: 60_000, peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1" };
  const post = (path: string, body: unknown) => fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) });
  await post("/api/viewer", { viewerId: "viewer-zgoda-" + "a".repeat(16), ready: true });
  await post("/hook/observe", { session_id: SID, hook_event_name: "UserPromptSubmit", cwd: "/w", transcript_path: "/t.jsonl" });
  const hook = post("/hook/decide", permission(STUCK)).then(async (res) => ({ status: res.status, body: await res.json() }));
  const end = Date.now() + 2_000;
  while (!server.hasPending(SID) && Date.now() < end) await new Promise((res) => setTimeout(res, 5));
  assert.equal(server.hasPending(SID), true);
  const agents = async () => (await (await fetch(base + "/api/agents")).json() as any).agents;
  assert.ok((await agents()).some((a: any) => a.request?.tool === "Bash"), "karta zgody na liście");
  // Narzędzie, które ruszyło po prośbie (czas trwania krótszy niż czas od prośby minus zapas).
  await new Promise((res) => setTimeout(res, MOVED_ON_MARGIN_MS + 150));
  await post("/hook/observe-lite", { session_id: SID, hook_event_name: "PostToolUse", cwd: "/w", tool_name: "Read",
    tool_input: { file_path: "/w/a.md" }, tool_use_id: "toolu_after", tool_response: {}, duration_ms: 20 });
  const answered = await hook;
  assert.deepEqual(answered, { status: 200, body: {} }, "hook dostaje {} — bez decyzji");
  assert.equal(server.hasPending(SID), false);
  assert.ok(!(await agents()).some((a: any) => a.request), "karta znika z listy agentów");
});
