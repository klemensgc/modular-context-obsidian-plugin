/** InputService (krok 11): bramki, kolejność odmów, limity, mutex, rev, confirmed, audyt i liczniki.
 *  Atrapy: FakeHost (terminale hosta), ProcTable z danych ps, TerminalAppLike, sztuczny zegar. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readdir, readFile, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { InputAudit, InputService, type InputRequest, type InputServiceDeps, type ResolvedTarget, type SessionView } from "./input-service";
import { ProcTable } from "./proc-table";
import { SessionStore } from "./session-store";
import { snapshotForStorage } from "./state";
import { FakeHost } from "./testing/fake-host";
import { TERMINAL_APP_PHASE2_MAX_ENTERS } from "./terminal-app";
import type { ClaudeAgentInfo, TranscriptInfo } from "./core/claude-agents";
import type { ClaudeFeed } from "./dock-core";
import type { TerminalAppLike, ReadTabResult, SendTabResult, TccState } from "./terminal-app";

const NOW = 1_800_000_000_000;
const T1 = "11111111-1111-4111-8111-111111111111"; // Terminal.app, pierwszy plan
const T2 = "22222222-2222-4222-8222-222222222222"; // Terminal.app, w tle
const I1 = "33333333-3333-4333-8333-333333333333"; // iTerm
const H1 = "44444444-4444-4444-8444-444444444444"; // terminal hosta (Obsidian)
const X1 = "55555555-5555-4555-8555-555555555555"; // codex
const C1 = "66666666-6666-4666-8666-666666666666"; // tylko CLI (bez hooków), w hoście
const X2 = "77777777-7777-4777-8777-777777777777"; // codex w Terminal.app, pierwszy plan
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  500     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  510   500 ttys010  Ss   10:00 login -pf x",
  "  511   510 ttys010  S    10:00 -zsh",
  `  512   511 ttys010  S+   09:00 claude --session-id ${T1}`,
  "  520   500 ttys011  Ss   10:00 login -pf x",
  "  523   520 ttys011  S    10:00 -zsh",
  "  521   523 ttys011  S+   10:00 sleep 600",
  `  522   523 ttys011  S    09:00 claude --session-id ${T2}`,
  "  600     1 ??       S    10:00 /Applications/iTerm.app/Contents/MacOS/iTerm2",
  `  610   600 ttys020  S+   09:00 claude --session-id ${I1}`,
  "  700     1 ??       S    10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  701   700 ??       S    10:00 python3 pty-helper.py",
  `  702   701 ttys030  S+   09:00 claude --session-id ${H1}`,
  "  711   700 ??       S    10:00 python3 pty-helper.py",
  `  712   711 ttys031  S+   09:00 codex resume ${X1}`,
  "  721   700 ??       S    10:00 python3 pty-helper.py",
  `  722   721 ttys032  S+   09:00 claude --session-id ${C1}`,
  "  530   500 ttys012  Ss   10:00 login -pf x",
  "  531   530 ttys012  S    10:00 -zsh",
  `  532   531 ttys012  S+   09:00 codex resume ${X2}`,
].join("\n");
const EMPTY_SCREEN = ["──────────", "❯ ", "──────────", "  ? for shortcuts"];
const pidOf: Record<string, number> = { [T1]: 512, [T2]: 522, [I1]: 610, [H1]: 702, [X1]: 712, [C1]: 722, [X2]: 532 };

class FakeTA implements TerminalAppLike {
  lastTcc: TccState = "not-checked";
  screen: string[] = EMPTY_SCREEN;
  read: ReadTabResult["ok"] | "tcc" | "notfound" = true;
  sendResult: SendTabResult = "sent";
  /** Wynik kolejnych wysyłek (pierwsza z listy; pusta = sendResult). */
  sendResults: SendTabResult[] = [];
  /** Okno karty w odczytach (przypięcie wysyłki); `windowAfter` — okno w odczytach PO wysyłce. */
  windowId: number | undefined = 7;
  windowAfter: number | undefined = undefined;
  sends: { tty: string; text: string; expected: string; windowId?: number }[] = [];
  /** Ekrany zwracane przez kolejne odczyty PO wysyłce (pusta lista = `screen`). */
  after: string[][] = [];
  private armed = false;
  reads = 0;
  hold: Promise<void> | null = null;
  async listTabs() { return { ok: true as const, tabs: [] }; }
  async readTab(_tty: string): Promise<ReadTabResult> {
    this.reads++;
    if (this.read === "tcc") return { ok: false, error: "tcc" };
    if (this.read === "notfound") return { ok: false, error: "notfound" };
    if (this.armed && !this.after.length) this.armed = false;
    const armed = this.armed;
    const screen = armed ? this.after.shift()! : this.screen;
    if (!this.after.length) this.armed = false;
    const windowId = this.sends.length && this.windowAfter !== undefined ? this.windowAfter : this.windowId;
    return { ok: true, raw: screen.join("\n"), lines: [...screen], nonEmpty: screen.filter((l) => l.trim()), ...(windowId !== undefined ? { windowId } : {}) };
  }
  async focusTab() { return "focused" as const; }
  async sendToTab(tty: string, text: string, expected: string, windowId?: number): Promise<SendTabResult> {
    if (this.hold) await this.hold;
    this.sends.push({ tty, text, expected, ...(windowId !== undefined ? { windowId } : {}) });
    const result = this.sendResults.shift() ?? this.sendResult;
    this.armed = result === "sent";
    return result;
  }
  async openInNewWindow() { return { ok: true as const, tty: null }; }
  async probeTcc(): Promise<TccState> { return "ok"; }
}

interface H {
  svc: InputService;
  store: SessionStore;
  host: FakeHost;
  ta: FakeTA;
  table: ProcTable;
  clock: { now: number };
  flags: { terminalApp: boolean; pending: Set<string>; legacy: boolean; gen: number };
  feed: { list: ClaudeAgentInfo[]; ok: boolean; lastSuccessAt: number; snapshotAt?: number; transcripts: Record<string, TranscriptInfo> };
  hook(kind: "session.start" | "prompt" | "stop", sid: string, at?: number, agent?: "claude" | "codex"): void;
  send(r: Partial<InputRequest> & { target: string }): ReturnType<InputService["send"]>;
  auditDir: string;
  audit: InputAudit;
}

async function harness(over: Partial<InputServiceDeps> = {}): Promise<H> {
  const clock = { now: NOW };
  const table = new ProcTable({ run: async () => PS, now: () => clock.now });
  await table.refresh();
  const store = new SessionStore({ now: () => clock.now });
  const host = new FakeHost([{ viewNo: 1, active: 1, sessions: [
    { id: 1, pid: 701, cwd: "/p", name: "h1", editorEmpty: true, claudeSessionId: H1 },
    { id: 2, pid: 711, cwd: "/p", name: "codex", editorEmpty: true, claudeSessionId: X1 },
    { id: 3, pid: 721, cwd: "/p", name: "c1", editorEmpty: true, claudeSessionId: C1 },
    { id: 4, pid: 731, cwd: "/p", name: "zsh" },
  ] }]);
  const ta = new FakeTA();
  const flags = { terminalApp: true, pending: new Set<string>(), legacy: true, gen: 0 };
  const feed: H["feed"] = { list: [] as ClaudeAgentInfo[], ok: true, lastSuccessAt: NOW, transcripts: {} as Record<string, TranscriptInfo> };
  const feedObj: ClaudeFeed = {
    list: () => feed.list, transcript: (a) => feed.transcripts[a.sessionId] ?? null, start: () => undefined, stop: () => undefined,
    get ok() { return feed.ok; }, get lastSuccessAt() { return feed.lastSuccessAt; },
  };
  const auditDir = join(await mkdtemp(join(tmpdir(), "mc-input-")), "audit");
  const audit = new InputAudit(auditDir);
  const bound = (termId: string) => host.terminal(termId)?.boundSessionId ?? null;
  const resolve = (target: string): ResolvedTarget | null => {
    const m = /^p:(\d+):(\d+)$/.exec(target);
    if (m) {
      const fact = host.terminals().find((f) => f.view.index === Number(m[1]) && f.slot.termNo === Number(m[2]));
      return fact ? { row: target, sid: bound(fact.termId), fact } : null;
    }
    const sid = target.startsWith("c:") ? target.slice(2) : target;
    const fact = host.terminals().find((f) => f.boundSessionId === sid) ?? null;
    if (fact) return { row: `p:${fact.view.index}:${fact.slot.termNo}`, sid, fact };
    if (!pidOf[sid] && !store.state.sessions[sid]) return null;
    return { row: `c:${sid}`, sid, fact: null };
  };
  const view = (sid: string): SessionView => {
    const pid = table.pidOf(sid);
    const raw = store.state.sessions[sid] ?? null;
    const ca = feed.list.find((a) => a.sessionId === sid);
    return { rec: pid && raw && raw.phase !== "ended" ? raw : null, pid, ca, feedFresh: feed.ok && clock.now - feed.lastSuccessAt < 10_000, tr: feed.transcripts[sid] ?? null,
      ...(feed.snapshotAt !== undefined ? { feedSnapshotAt: feed.snapshotAt } : {}) };
  };
  const svc = new InputService({
    now: () => clock.now, host, feed: () => feedObj, procTable: () => table, refreshProcs: () => table.refresh(), sleep: async () => undefined,
    hasPending: (sid) => flags.pending.has(sid), legacyReady: () => flags.legacy,
    isLiveDescendant: (pid, anc) => table.isDescendant(pid, anc), resolve, view, generation: () => flags.gen,
    terminalApp: ta, terminalAppSend: () => flags.terminalApp, audit, ...over,
  });
  svc.attach(store);
  const hook = (kind: "session.start" | "prompt" | "stop", sid: string, at = clock.now, agent: "claude" | "codex" = "claude") => {
    if (kind === "session.start") store.dispatch({ kind, sid, agent, at, cwd: "/p", source: "startup" });
    else store.dispatch({ kind, sid, agent, at });
  };
  const send = (r: Partial<InputRequest> & { target: string }) => svc.send({ text: "Odpowiedz jednym słowem: ok", mode: "line", caller: "api", ...r });
  return { svc, store, host, ta, table, clock, flags, feed, hook, send, auditDir, audit };
}

/** Sesje T1, T2, I1, H1 i X1 z hooków: start, potem cisza ≥ 2 s. */
async function ready(over: Partial<InputServiceDeps> = {}): Promise<H> {
  const h = await harness(over);
  for (const sid of [T1, T2, I1, H1]) h.hook("session.start", sid, NOW - 5000);
  h.hook("session.start", X1, NOW - 5000, "codex");
  return h;
}

test("kolejność odmów (api): disabled → unknown-target → no-session → unsupported → unsupported-terminal → bad-text → multiline → flaga", async () => {
  const h = await ready();
  h.svc.detach();
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "disabled");
  h.svc.attach(h.store);
  assert.equal((await h.send({ target: "c:99999999-9999-4999-8999-999999999999" })).reason, "unknown-target");
  assert.equal((await h.send({ target: "p:0:4" })).reason, "no-session", "terminal bez sesji");
  assert.equal((await h.send({ target: X1 })).reason, "unsupported", "Codex");
  assert.equal((await h.send({ target: `c:${I1}` })).reason, "unsupported-terminal", "iTerm");
  assert.equal((await h.send({ target: `c:${T1}`, text: "/exit" })).reason, "bad-text");
  assert.equal((await h.send({ target: `c:${T1}`, text: " spacja" })).reason, "bad-text");
  assert.equal((await h.send({ target: `c:${T1}`, text: "a\tb" })).reason, "bad-text");
  assert.equal((await h.send({ target: `c:${T1}`, text: "x".repeat(1001) })).reason, "bad-text");
  assert.equal((await h.send({ target: `c:${T1}`, text: "a\nb" })).reason, "multiline-unsupported");
  assert.equal((await h.send({ target: `c:${T1}`, text: "a\nb", mode: "commander" })).reason, "multiline-unsupported", "commander do Terminal.app");
  assert.equal((await h.send({ target: `c:${T1}`, text: "Bez flagi", mode: "nudge" })).reason, "bad-text", "api nie ma trybów wewnętrznych");
  h.flags.terminalApp = false;
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "terminal-app-disabled");
  assert.equal(h.ta.reads + h.ta.sends.length, 0, "żaden osascript przy odmowach bramek 1–8");
});

test("Terminal.app: pusty prompt → sent (do script z tekstem i surowym ekranem); szkic → draft; tło → not-foreground; brak karty, tcc, changed", async () => {
  const h = await ready();
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, r.target], ["sent", "terminal-app"]);
  assert.deepEqual(h.ta.sends, [{ tty: "/dev/ttys010", text: "Odpowiedz jednym słowem: ok", expected: EMPTY_SCREEN.join("\n"), windowId: 7 }]);
  h.clock.now += 10_000;
  h.ta.screen = ["──────────", "❯ szkic roboczy", "──────────"];
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "draft");
  h.ta.screen = EMPTY_SCREEN;
  assert.equal((await h.send({ target: `c:${T2}` })).reason, "not-foreground");
  h.ta.read = "notfound";
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "no-tab");
  h.ta.read = "tcc";
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "tcc");
  h.ta.read = true;
  h.ta.sendResult = "changed";
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "changed");
  h.ta.sendResult = "timeout";
  const t = await h.send({ target: `c:${T1}` });
  assert.deepEqual([t.outcome, t.reason, t.uncertain], ["refused", "osascript-timeout", true]);
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.awaiting, true, "timeout = mogło dojść, czekamy na confirmed");
});

test("stan z hooków: working → not-idle; pending (rekord i mostek); stabilność 2 s na sztucznym zegarze; restored", async () => {
  const h = await ready();
  h.hook("prompt", T1, NOW - 2000);
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "not-idle");
  h.hook("stop", T1, NOW - 1500);
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "unstable");
  h.clock.now = NOW + 600;
  h.flags.pending.add(T1);
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "pending", "mostek");
  h.flags.pending.clear();
  h.store.dispatch({ kind: "decision.requested", sid: T1, agent: "claude", at: NOW + 600, requestId: "req-1", toolName: "Bash" });
  h.clock.now = NOW + 3000;
  const p = await h.send({ target: `c:${T1}` });
  assert.ok(p.reason === "pending" || p.reason === "not-idle", String(p.reason));
  h.store.dispatch({ kind: "decision.answered", sid: T1, agent: "claude", at: NOW + 3000, requestId: "req-1" });
  h.hook("stop", T1, NOW + 3000);
  h.clock.now = NOW + 5001;
  assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent");
  // Rekord odtworzony z dysku (bez hooków od restartu) → restored.
  const h2 = await harness();
  h2.store.dispatch({ kind: "restore", at: NOW, snapshot: snapshotForStorage(h.store.state) });
  assert.equal(h2.store.state.sessions[T1]?.phaseSrc, "restored");
  assert.equal((await h2.send({ target: `c:${T1}` })).reason, "restored");
});

test("polecenie w tle: Stop z background_tasks[running] kończy turę — prompt wychodzi (sent) jak po każdej turze", async () => {
  const h = await ready();
  h.hook("prompt", T1, NOW - 4000);
  h.store.dispatch({ kind: "stop", sid: T1, agent: "claude", at: NOW - 3000, messageHead: "started", background: 1 });
  const r = await h.send({ target: `c:${T1}` });
  assert.equal(r.outcome, "sent", String(r.reason));
  assert.equal(h.ta.sends.length, 1);
});

test("sesja bez hooków (CLI): stale-cli, not-idle, unstable po mtime, potem sent przez host (dwufazowo, jako wklejka)", async () => {
  const h = await ready();
  assert.equal((await h.send({ target: `c:${C1}` })).reason, "stale-cli", "brak wiersza CLI");
  h.feed.list = [{ sessionId: C1, shortId: null, name: "", kind: "interactive", state: "working", status: "busy", waitingFor: null, cwd: "/p", pid: 722, startedAt: NOW }];
  h.feed.transcripts[C1] = { mtime: NOW - 500, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: null };
  assert.equal((await h.send({ target: `c:${C1}` })).reason, "not-idle");
  h.feed.list[0] = { ...h.feed.list[0], state: null, status: "idle" };
  assert.equal((await h.send({ target: `c:${C1}` })).reason, "unstable");
  h.clock.now = NOW + 2000;
  h.feed.lastSuccessAt = NOW + 2000;
  h.feed.ok = false;
  assert.equal((await h.send({ target: `c:${C1}` })).reason, "stale-cli");
  h.feed.ok = true;
  const r = await h.send({ target: "p:0:3" });
  assert.deepEqual([r.outcome, r.target], ["sent", "obsidian"]);
  assert.deepEqual(h.host.ops("type").map((c) => [c.termId, c.mode]), [["obsidian:1:3", "commander"]]);
  assert.equal(h.host.ops("submit").length, 1);
});

test("host: szkic → draft; klawisz między fazami → typed-not-submitted z release; odmowa hosta → host-<powód>", async () => {
  const h = await ready();
  h.host.views[0].sessions[0].editorEmpty = false;
  assert.equal((await h.send({ target: `c:${H1}` })).reason, "draft");
  h.host.views[0].sessions[0].editorEmpty = true;
  h.host.onTyped = () => { h.host.views[0].sessions[0].inputRev = 7; };
  const r = await h.send({ target: `c:${H1}` });
  assert.equal(r.outcome, "typed-not-submitted");
  assert.equal(h.host.ops("release").length, 1);
  assert.equal(h.host.ops("submit").length, 0);
  h.host.onTyped = null;
  h.clock.now += 10_000;
  h.host.views[0].sessions[0].draft = "";
  h.host.views[0].sessions[0].editorEmpty = true;
  h.host.views[0].sessions[0].stdinWritable = true;
  h.host.views[0].sessions[0].tracker = null;
  const fx = h.host.views[0].sessions[0];
  fx.inputRev = 7;
  h.host.typeText = async () => ({ ok: false, reason: "not-ready" });
  assert.equal((await h.send({ target: `c:${H1}` })).reason, "host-not-ready");
});

test("rev: z GET (status) przechodzi, po nowym hooku → rev-mismatch; klawisz użytkownika unieważnia", async () => {
  const h = await ready();
  const st = h.svc.status(`c:${H1}`)!;
  assert.equal(st.ready, true, JSON.stringify(st));
  assert.match(st.rev!, /^\d+-\d+-\d+$/);
  h.hook("stop", H1, NOW - 3000);
  assert.equal((await h.send({ target: `c:${H1}`, rev: st.rev! })).reason, "rev-mismatch");
  const st2 = h.svc.status(`c:${H1}`)!;
  h.host.views[0].sessions[0].inputRev = 3;
  assert.equal((await h.send({ target: `c:${H1}`, rev: st2.rev! })).reason, "rev-mismatch");
  assert.equal((await h.send({ target: `c:${H1}`, rev: h.svc.status(`c:${H1}`)!.rev! })).outcome, "sent");
});

test("mutex: dwie równoległe wysyłki do tej samej sesji → druga busy", async () => {
  const h = await ready();
  let release!: () => void;
  h.ta.hold = new Promise((r) => { release = r; });
  const first = h.send({ target: `c:${T1}` });
  await new Promise((r) => setImmediate(r));
  const second = await h.send({ target: T1 });
  assert.equal(second.reason, "busy");
  release();
  assert.equal((await first).outcome, "sent");
});

test("limity: api 1/10 s (także po wysyłce innego callera) i 12/h; nudge 12/h; retry i commander zwolnione", async () => {
  const h = await ready();
  assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent");
  h.clock.now += 5000;
  const rl = await h.send({ target: `c:${T1}` });
  assert.equal(rl.reason, "rate-limited");
  assert.equal(rl.retryAfterMs, 5000);
  assert.equal(h.ta.sends.length, 1);
  for (let i = 0; i < 11; i++) {
    h.clock.now += 10_000;
    h.hook("stop", T1, h.clock.now - 3000);
    assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent", `wysyłka ${i + 2}`);
  }
  h.clock.now += 10_000;
  const hr = await h.send({ target: `c:${T1}` });
  assert.equal(hr.reason, "rate-limited", "13. w godzinie");
  assert.ok(hr.retryAfterMs! > 0 && hr.retryAfterMs! <= 3_600_000);

  // Wewnętrzne: nudge liczy się do 12/h; retry i commander nie mają limitów.
  const h2 = await ready();
  h2.feed.list = [{ sessionId: H1, shortId: null, name: "", kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/p", pid: 702, startedAt: NOW }];
  h2.feed.transcripts[H1] = { mtime: NOW - 60_000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: null };
  const pinned = (caller: "nudge" | "retry" | "commander", text: string) =>
    h2.svc.send({ target: `c:${H1}`, text, mode: caller, caller, pin: { termId: "obsidian:1:1", state: String(NOW - 60_000) } });
  for (let i = 0; i < 14; i++) assert.equal((await pinned("commander", "Zrób przegląd.")).outcome, "sent", `commander ${i}`);
  for (let i = 0; i < 14; i++) assert.equal((await pinned("retry", "kontynuuj")).outcome, "sent", `retry ${i}`);
  for (let i = 0; i < 12; i++) assert.equal((await pinned("nudge", "tak")).outcome, "sent", `nudge ${i}`);
  assert.equal((await pinned("nudge", "tak")).reason, "rate-limited");
  // api po wewnętrznej wysyłce w tej samej chwili: 10 s od wysyłki dowolnego callera.
  h2.hook("stop", H1, NOW - 3000);
  assert.equal((await h2.send({ target: `c:${H1}` })).reason, "rate-limited");
});

test("wewnętrzne (pin): bramka legacyReady bez zmian; generacja (stop) w trakcie → brak Entera", async () => {
  const h = await ready();
  h.feed.list = [{ sessionId: H1, shortId: null, name: "", kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/p", pid: 702, startedAt: NOW }];
  h.feed.transcripts[H1] = { mtime: NOW - 60_000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: null };
  const pin = { termId: "obsidian:1:1", state: String(NOW - 60_000) };
  h.flags.legacy = false;
  assert.equal((await h.svc.send({ target: `c:${H1}`, text: "tak", mode: "nudge", caller: "nudge", pin })).reason, "not-ready");
  h.flags.legacy = true;
  assert.equal((await h.svc.send({ target: `c:${H1}`, text: "x".repeat(41), mode: "nudge", caller: "nudge", pin })).reason, "bad-text");
  h.host.manualEcho = true;
  const p = h.svc.send({ target: `c:${H1}`, text: "tak", mode: "nudge", caller: "nudge", pin });
  while (h.host.pendingEchoes === 0) await new Promise((r) => setImmediate(r));
  assert.equal(h.svc.busyTerm("obsidian:1:1"), true);
  h.flags.gen++;
  h.host.flushEcho();
  const r = await p;
  assert.equal(r.outcome, "typed-not-submitted");
  assert.equal(h.host.ops("submit").length, 0);
  assert.equal(h.svc.busyTerm("obsidian:1:1"), false);
});

test("confirmed: true przy UserPromptSubmit ≤ 5 s; false bez niego (sesja z hookami); null bez hooków", async () => {
  const h = await ready();
  const r = await h.send({ target: `c:${T1}` });
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.confirmed, null);
  h.hook("prompt", T1, h.clock.now + 400);
  const last = h.svc.status(`c:${T1}`)!.lastSend!;
  assert.deepEqual([last.requestId, last.confirmed, last.awaiting], [r.requestId, true, false]);
  // Bez promptu w oknie: realny zegar timera 5 s — skracamy przez stary prompt poza oknem i ręczne rozstrzygnięcie.
  const svc = h.svc as unknown as { confirms: Map<string, { timer: NodeJS.Timeout }>; settleConfirm(rid: string, v: boolean | null): void };
  h.clock.now += 10_000;
  h.hook("stop", T1, h.clock.now - 3000);
  const r2 = await h.send({ target: `c:${T1}` });
  h.hook("prompt", T1, h.clock.now + 6000); // poza oknem: nie potwierdza
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.awaiting, true);
  const c = svc.confirms.get(r2.requestId)!;
  assert.ok(c, "uzbrojone");
  svc.settleConfirm(r2.requestId, (c as unknown as { hook: boolean }).hook ? false : null);
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.confirmed, false);
  // Sesja bez hooków (CLI) → null.
  h.feed.list = [{ sessionId: C1, shortId: null, name: "", kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/p", pid: 722, startedAt: NOW }];
  h.feed.transcripts[C1] = { mtime: NOW - 60_000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: null };
  h.feed.lastSuccessAt = h.clock.now;
  const r3 = await h.send({ target: `c:${C1}` });
  assert.equal(r3.outcome, "sent");
  assert.equal((svc.confirms.get(r3.requestId) as unknown as { hook: boolean }).hook, false);
  const stats = h.svc.stats() as { confirmed: number; unconfirmed: number };
  assert.deepEqual([stats.confirmed, stats.unconfirmed], [1, 1]);
  h.svc.close();
});

test("confirmed: UserPromptSubmit, który przyszedł ZANIM osascript zwrócił wynik, też potwierdza", async () => {
  const h = await ready();
  let release!: () => void;
  h.ta.hold = new Promise<void>((r) => { release = r; });
  const p = h.send({ target: `c:${T1}` });
  while (h.ta.reads === 0) await new Promise((r) => setImmediate(r));
  await new Promise((r) => setImmediate(r));
  // TUI dostało linię i hook dotarł, a osascript jeszcze nie oddał „sent".
  h.clock.now += 300;
  h.hook("prompt", T1, h.clock.now);
  h.clock.now += 200;
  release();
  const r = await p;
  assert.equal(r.outcome, "sent");
  const last = h.svc.status(`c:${T1}`)!.lastSend!;
  assert.deepEqual([last.requestId, last.confirmed, last.awaiting], [r.requestId, true, false]);
  // Stary prompt (sprzed wysyłki) nie potwierdza następnej.
  h.clock.now += 10_000;
  h.hook("stop", T1, h.clock.now - 3000);
  const r2 = await h.send({ target: `c:${T1}` });
  assert.equal(r2.outcome, "sent");
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.awaiting, true);
  h.svc.close();
});

test("confirmed: timer 5 s naprawdę rozstrzyga (sesja z hookami → false)", async () => {
  const h = await ready();
  const r = await h.send({ target: `c:${T1}` });
  assert.equal(r.outcome, "sent");
  await new Promise((res) => setTimeout(res, 5100));
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.confirmed, false);
});

test("audyt: 0700/0600, nazwa miesiąca UTC, brak treści, peer bez szczegółów łańcucha; błąd zapisu nie blokuje", async () => {
  const h = await ready();
  const secret = "Tajny tekst ZXQ-123 do terminala";
  await h.send({ target: `c:${T1}`, text: secret, peer: { pid: 4321, kind: "human", chain: [4321, 1] } });
  h.svc.auditRefusal("api", { pid: 514, kind: "agent", agent: "claude", agentSid: T2 }, "agent-caller");
  h.hook("prompt", T1, h.clock.now + 100);
  await h.audit.flush();
  const files = await readdir(h.auditDir);
  assert.deepEqual(files, ["input-2027-01.jsonl"]);
  assert.equal(InputAudit.fileFor("/a", Date.UTC(2026, 9, 31, 23, 59)), "/a/input-2026-10.jsonl");
  assert.equal((await stat(h.auditDir)).mode & 0o777, 0o700);
  const file = join(h.auditDir, files[0]);
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  const text = await readFile(file, "utf8");
  assert.ok(!text.includes("Tajny") && !text.includes("ZXQ"), "treść nigdy w audycie");
  const lines = text.trim().split("\n").map((l) => JSON.parse(l));
  assert.deepEqual(lines.map((l) => l.kind), ["send", "send", "confirm"]);
  assert.deepEqual(
    { ...lines[0], ts: 0, rid: "" },
    { v: 1, ts: 0, kind: "send", rid: "", caller: "api", peer: { kind: "human", pid: 4321, agentSid: null }, sid: T1, row: `c:${T1}`,
      target: "terminal-app", mode: "line", len: secret.length, outcome: "sent", reason: null },
  );
  assert.deepEqual([lines[1].outcome, lines[1].reason, lines[1].peer.kind, lines[1].sid], ["refused", "agent-caller", "agent", null]);
  assert.equal(lines[2].confirmed, true);
  // Katalog audytu jako symlink / plik → błąd zapisu, wysyłka idzie dalej, licznik rośnie.
  const base = await mkdtemp(join(tmpdir(), "mc-input-bad-"));
  await writeFile(join(base, "target"), "x");
  await symlink(join(base, "target"), join(base, "audit"));
  const logs: string[] = [];
  const bad = new InputAudit(join(base, "audit"), { log: (e) => logs.push(e) });
  const h2 = await ready({ audit: bad });
  assert.equal((await h2.send({ target: `c:${T1}` })).outcome, "sent");
  await bad.flush();
  assert.equal(bad.errors, 1);
  assert.deepEqual(logs, ["audit.write-failed"]);
  assert.equal((h2.svc.stats() as { auditErrors: number }).auditErrors, 1);
});

test("health/capabilities: liczniki per caller; sekcja capabilities z flagą", async () => {
  const h = await ready();
  await h.send({ target: `c:${T1}` });
  await h.send({ target: `c:${T2}` });
  const s = h.svc.stats() as any;
  assert.deepEqual([s.sent, s.refused, s.typedNotSubmitted], [1, 1, 0]);
  assert.deepEqual(s.byCaller.api, { sent: 1, refused: 1, typedNotSubmitted: 0 });
  assert.equal(s.lastAt, NOW);
  assert.deepEqual(s.tcc, { terminal: "not-checked" });
  const caps = h.svc.capabilities() as any;
  assert.deepEqual(caps, { protocol: 1, terminalSend: true, modes: ["line", "commander"], maxLineChars: 1000, maxCommanderChars: 4000,
    terminalApp: true, terminalAppMaxChars: 200, codex: "unsupported", limits: { minIntervalMs: 10_000, perHour: 12 }, confirmWindowMs: 5000, peerGuard: true });
  h.flags.terminalApp = false;
  assert.equal((h.svc.capabilities() as any).terminalApp, false);
});

test("status (GET /api/input): na sucho — bez osascript; Terminal.app screen unchecked, host verified; nieznany cel null", async () => {
  const h = await ready();
  const t = h.svc.status(`c:${T1}`)!;
  assert.deepEqual([t.ready, t.target, t.screen, t.agent, t.phase, t.phaseSrc], [true, "terminal-app", "unchecked", "claude", "idle", "hook"]);
  const bg = h.svc.status(`c:${T2}`)!;
  assert.deepEqual([bg.ready, bg.reason], [false, "not-foreground"]);
  const host = h.svc.status("p:0:1")!;
  assert.deepEqual([host.ready, host.target, host.screen, host.sid], [true, "obsidian", "verified", H1]);
  assert.equal(h.svc.status("p:0:4")!.reason, "no-session");
  assert.equal(h.svc.status("c:99999999-9999-4999-8999-999999999999"), null);
  assert.equal(h.ta.reads + h.ta.sends.length, 0);
});

// ── Review kroku 11 ───────────────────────────────────────────────────────────

test("review: Terminal.app po wysyłce — szkic w edytorze → typed-not-submitted (uncertain, czeka na confirmed); pusty po chwili → sent; ekran nieczytelny → sent", async () => {
  const h = await ready();
  const DRAFT = ["──────────", "❯ Odpowiedz jednym słowem: ok", "──────────"];
  h.ta.after = [DRAFT, DRAFT, DRAFT, DRAFT];
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, r.reason, r.uncertain], ["typed-not-submitted", "not-submitted", true]);
  assert.equal(h.ta.sends.length, 1);
  const last = h.svc.status(`c:${T1}`)!.lastSend!;
  assert.deepEqual([last.outcome, last.awaiting], ["typed-not-submitted", true], "TUI mógł przyjąć tekst później — confirmed rozstrzygnie");
  // Wklejka zamieniła Enter na nową linię: edytor dwuwierszowy też jest szkicem.
  h.clock.now += 10_000;
  h.ta.after = [["──────────", "❯ tekst", "", "──────────"], ["──────────", "❯ tekst", "", "──────────"], ["──────────", "❯ tekst", "", "──────────"], ["──────────", "❯ tekst", "", "──────────"]];
  const r2 = await h.send({ target: `c:${T1}` });
  assert.equal(r2.outcome, "typed-not-submitted", r2.reason);
  // Pierwszy odczyt jeszcze szkic, drugi pusty edytor → sent.
  h.clock.now += 10_000;
  h.ta.after = [DRAFT, EMPTY_SCREEN];
  assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent");
  // Bez ramki edytora (np. dialog) nie wiemy — sent, confirmed rozstrzygnie.
  h.clock.now += 10_000;
  h.ta.after = [["coś innego"], ["coś innego"], ["coś innego"], ["coś innego"]];
  assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent");
});

test("review: Terminal.app — limit długości 200 (każdy tryb) i znaki niewidoczne/sterujące → odmowa przed osascript; ostatnia bramka sendToTab", async () => {
  const h = await ready();
  assert.equal((await h.send({ target: `c:${T1}`, text: "x".repeat(201) })).reason, "too-long");
  assert.equal((await h.send({ target: `c:${T1}`, text: "x".repeat(201), mode: "commander" })).reason, "too-long");
  for (const bad of ["a\u009bb", "a\u2028b", "a\u2029b", "a\u202eb", "a\u2066b", "a\u200fb", "a\u0085b"]) {
    assert.equal((await h.send({ target: `c:${T1}`, text: bad })).reason, "bad-text", JSON.stringify(bad));
    assert.equal((await h.send({ target: `c:${T1}`, text: bad, mode: "commander" })).reason, "bad-text", `commander ${JSON.stringify(bad)}`);
  }
  assert.equal((await h.send({ target: `c:${T1}`, text: "a\tb", mode: "commander" })).reason, "bad-text");
  assert.equal(h.ta.reads + h.ta.sends.length, 0);
  // Host (Obsidian): commander bez limitu Terminal.app — długi prompt przechodzi bramkę tekstu.
  const host = await h.send({ target: "p:0:1", text: "x".repeat(500), mode: "commander" });
  assert.notEqual(host.reason, "too-long");
  // sendToTab odmówił (ostatnia bramka) → refused bad-text.
  h.ta.sendResult = "bad-text";
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, r.reason], ["refused", "bad-text"]);
});

test("review: pierwszy plan tylko na świeżej, udanej migawce ProcTable i dla pidu, który niesie ten sid", async () => {
  // Bez odświeżania przy wysyłce: migawka starzeje się razem ze sztucznym zegarem.
  const h = await ready({ refreshProcs: async () => undefined });
  h.table.ok = false;
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "not-foreground", "ps zawiódł → stara migawka");
  assert.equal(h.svc.status(`c:${T1}`)!.reason, "not-foreground");
  h.table.ok = true;
  h.clock.now += 3_001;
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "not-foreground", "migawka starsza niż 3 s");
  await h.table.refresh();
  assert.equal((await h.send({ target: `c:${T1}` })).outcome, "sent");
  assert.equal(h.ta.sends.length, 1);
});

test("review: pid sesji nie niesie sid (ani argv, ani proc.sync, ani CLI) → not-foreground", async () => {
  const h = await ready();
  // view z pidem procesu, który nie jest tą sesją (np. pid z rekordu sprzed ponownego użycia).
  const svc = new InputService({
    now: () => h.clock.now, host: h.host, feed: () => null, procTable: () => h.table, refreshProcs: () => h.table.refresh(), sleep: async () => undefined,
    hasPending: () => false, legacyReady: () => true, isLiveDescendant: () => true,
    resolve: (t) => ({ row: t, sid: T1, fact: null }),
    view: () => ({ rec: { ...h.store.state.sessions[T1]!, pid: 999 }, pid: 521, ca: undefined, feedFresh: false, tr: null }),
    generation: () => 0, terminalApp: h.ta, terminalAppSend: () => true, audit: null,
  });
  svc.attach(h.store);
  // pid 521 („sleep 600", pierwszy plan ttys011) nie ma --session-id T1.
  const r = await svc.send({ target: `c:${T1}`, text: "ok", mode: "line", caller: "api" });
  assert.equal(r.reason, "not-foreground");
  assert.equal(h.ta.sends.length, 0);
});

test("review: sesja bez hooków — migawka CLI sprzed ostatniego zapisu transkryptu → unstable, nowsza → przechodzi", async () => {
  const h = await ready();
  h.feed.list = [{ sessionId: C1, shortId: null, name: "", kind: "interactive", state: null, status: "idle", waitingFor: null, cwd: "/p", pid: 722, startedAt: NOW }];
  h.feed.transcripts[C1] = { mtime: NOW - 3000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: null };
  // CLI pytany przed zapisem promptu człowieka (status „idle" sprzed wysyłki), transkrypt cichy ≥ 2 s.
  h.feed.snapshotAt = NOW - 3100;
  assert.equal((await h.send({ target: "p:0:3" })).reason, "unstable");
  assert.equal(h.svc.status("p:0:3")!.reason, "unstable");
  h.feed.snapshotAt = NOW - 3000 + 100;
  assert.equal((await h.send({ target: "p:0:3" })).reason, "unstable", "w marginesie 250 ms");
  h.feed.snapshotAt = NOW - 1000;
  assert.equal((await h.send({ target: "p:0:3" })).outcome, "sent");
});

// ── Druga faza Entera i podpowiedź świeżej sesji (E2E 19.10, Claude Code 2.1.303) ───────────────

const FRAME = "─".repeat(60);
const FOOTER = "  ⏵⏵ auto mode on (shift+tab to cycle)";
/** 181 znaków jak w E2E: Claude Code wziął kawałek za wklejkę, tekst został w edytorze (2 wiersze). */
const LONG = "Przeczytaj plik README.md i odpowiedz jednym zdaniem, o czym jest ten projekt, a potem wypisz trzy najważniejsze ryzyka wdrożenia, każde w jednym krótkim punkcie, bez podsumowania!!";
const LONG_CUT = LONG.lastIndexOf(" ", 100);
const LONG_DRAFT = [FRAME, "❯ " + LONG.slice(0, LONG_CUT), "  " + LONG.slice(LONG_CUT + 1), FRAME, FOOTER];
const repeat = <T>(x: T, n: number): T[] => Array.from({ length: n }, () => x);

async function auditLines(h: H): Promise<Record<string, unknown>[]> {
  await h.audit.flush();
  const files = await readdir(h.auditDir);
  return (await readFile(join(h.auditDir, files[0]), "utf8")).trim().split("\n").map((l) => JSON.parse(l));
}

test("faza 2: krótki tekst wysłany od razu — bez drugiego Entera", async () => {
  const h = await ready();
  h.ta.after = [EMPTY_SCREEN];
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, r.phase2], ["sent", undefined]);
  assert.equal(h.ta.sends.length, 1);
  assert.equal((h.svc.stats() as any).phase2, 0);
});

test("faza 2: długi tekst zostaje w edytorze → `do script \" \"` do tej samej karty → pusty edytor → sent (phase2, confirmed, audyt bez treści)", async () => {
  const sleeps: number[] = [];
  const h = await ready({ sleep: async (ms) => { sleeps.push(ms); } });
  assert.equal(LONG.length, 181);
  // 4 odczyty fazy 1 (szkic), świeży odczyt przed fazą 2 (szkic), potem pusty edytor.
  h.ta.after = [...repeat(LONG_DRAFT, 5), EMPTY_SCREEN];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason, r.phase2, r.uncertain], ["sent", undefined, true, undefined]);
  assert.equal(h.ta.sends.length, 2);
  assert.deepEqual(h.ta.sends[1], { tty: "/dev/ttys010", text: "", expected: LONG_DRAFT.join("\n"), windowId: 7 }, "ta sama karta (okno + tty), ekran z odczytu tuż przed");
  assert.deepEqual(sleeps, [200, 300, 500, 700, 300, 200], "odstęp przed fazą 2 = 300 ms, potem odczyt po fazie 2");
  assert.equal((h.svc.stats() as any).phase2, 1);
  // UserPromptSubmit po fazie 2 potwierdza wysyłkę.
  h.hook("prompt", T1, h.clock.now + 100);
  const last = h.svc.status(`c:${T1}`)!.lastSend!;
  assert.deepEqual([last.outcome, last.confirmed, last.awaiting], ["sent", true, false]);
  const lines = await auditLines(h);
  assert.deepEqual([lines[0].kind, lines[0].outcome, lines[0].phase2, lines[0].len], ["send", "sent", true, 181]);
  assert.ok(!JSON.stringify(lines).includes("README"), "treść nigdy w audycie");
});

test("faza 2: połknięty Enter jako pusty wiersz na końcu edytora (prawdziwy Claude Code 2.1.303) → drugi Enter → sent", async () => {
  const h = await ready({ sleep: async () => {} });
  // Ekran z E2E 19.10: nasz tekst zawinięty + pusty wiersz z kursorem (Enter wklejki = nowa linia).
  const withNewline = [FRAME, "❯ " + LONG.slice(0, LONG_CUT), "  " + LONG.slice(LONG_CUT + 1), "  ", FRAME, FOOTER];
  h.ta.after = [...repeat(withNewline, 5), EMPTY_SCREEN];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.phase2], ["sent", true]);
  assert.equal(h.ta.sends.length, 2);
  assert.equal(h.ta.sends[1].text, "");
});

test("faza 2: pierwszy osobny Enter ginie (pusty wiersz się zeruje), drugi wysyła → sent, phase2, 2 Entery (E2E 19.10)", async () => {
  const h = await ready({ sleep: async () => {} });
  const withNewline = [FRAME, "❯ " + LONG.slice(0, LONG_CUT), "  " + LONG.slice(LONG_CUT + 1), "  ", FRAME, FOOTER];
  const afterFirst = [FRAME, "❯ " + LONG.slice(0, LONG_CUT), "  " + LONG.slice(LONG_CUT + 1), "", FRAME, FOOTER];
  h.ta.after = [...repeat(withNewline, 5), ...repeat(afterFirst, 5), EMPTY_SCREEN];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.phase2], ["sent", true]);
  assert.equal(h.ta.sends.length, 3);
  assert.deepEqual(h.ta.sends.slice(1).map((x) => x.text), ["", ""]);
});

test("faza 2: odstęp parametryzowany (terminalAppPhase2GapMs)", async () => {
  const sleeps: number[] = [];
  const h = await ready({ sleep: async (ms) => { sleeps.push(ms); }, terminalAppPhase2GapMs: 50 });
  h.ta.after = [...repeat(LONG_DRAFT, 5), EMPTY_SCREEN];
  assert.equal((await h.send({ target: `c:${T1}`, text: LONG })).outcome, "sent");
  assert.equal(sleeps[4], 50);
});

test("faza 2: żaden z osobnych Enterów nie pomógł (tekst dalej w edytorze) → typed-not-submitted, phase2, najwyżej 3 Entery", async () => {
  const h = await ready();
  // Faza 1: 4 odczyty; potem na każdy Enter: odczyt przed (nasz tekst) + 4 odczyty po (dalej nasz tekst).
  h.ta.after = [...repeat(LONG_DRAFT, 4), ...repeat(LONG_DRAFT, 5 * TERMINAL_APP_PHASE2_MAX_ENTERS)];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason, r.uncertain, r.phase2], ["typed-not-submitted", "not-submitted", true, true]);
  assert.equal(h.ta.sends.length, 1 + TERMINAL_APP_PHASE2_MAX_ENTERS, "najwyżej 3 osobne Entery");
  assert.ok(h.ta.sends.slice(1).every((x) => x.text === ""), "druga faza = sam Enter");
  assert.equal((h.svc.stats() as any).phase2, 1, "licznik phase2 raz na wysyłkę");
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.awaiting, true, "czekamy na UserPromptSubmit");
  const lines = await auditLines(h);
  assert.deepEqual([lines[0].outcome, lines[0].phase2], ["typed-not-submitted", true]);
});

test("faza 2: w edytorze cudzy tekst (albo nasz + coś) → typed-not-submitted bez drugiego Entera", async () => {
  const h = await ready();
  const other = [FRAME, "❯ zupełnie inny szkic człowieka", FRAME, FOOTER];
  h.ta.after = repeat(other, 4);
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason, r.phase2], ["typed-not-submitted", "not-submitted", undefined]);
  assert.equal(h.ta.sends.length, 1);
  // Nasz tekst + dopisek człowieka w chwili między odczytami (świeży odczyt przed fazą 2).
  h.clock.now += 10_000;
  h.ta.after = [...repeat(LONG_DRAFT, 4), [FRAME, "❯ " + LONG.slice(0, LONG_CUT), "  " + LONG.slice(LONG_CUT + 1) + " i jeszcze", FRAME]];
  const r2 = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r2.outcome, r2.reason, r2.phase2], ["typed-not-submitted", "not-submitted", undefined]);
  assert.equal(h.ta.sends.length, 2, "tylko faza 1 drugiej wysyłki");
  // Pusty wiersz W ŚRODKU edytora (nowa linia, nie nasz Enter) — też bez drugiego Entera.
  h.clock.now += 10_000;
  h.ta.after = repeat([FRAME, "❯ " + LONG.slice(0, LONG_CUT), "", "  " + LONG.slice(LONG_CUT + 1), FRAME], 4);
  assert.equal((await h.send({ target: `c:${T1}`, text: LONG })).outcome, "typed-not-submitted");
  assert.equal(h.ta.sends.length, 3);
});

test("faza 2: UserPromptSubmit przyszedł między fazami → bez drugiego Entera, sent bez phase2 (confirmed: true)", async () => {
  // Hook w trakcie odczytów fazy 1 (przed odstępem), w odstępie i tuż przed drugim `do script`
  // (przy odświeżeniu ProcTable) — za każdym razem prompt zszedł w fazie 1: sent, nie typed-not-submitted.
  for (const when of ["phase1-reads", "gap", "before-send"] as const) {
    let h!: H;
    let sleeps = 0;
    let fired = false;
    const fire = () => { if (!fired) { fired = true; h.hook("prompt", T1, h.clock.now); } };
    h = await ready({
      sleep: async () => { sleeps++; if ((when === "phase1-reads" && sleeps === 1) || (when === "gap" && sleeps === 5)) fire(); },
      refreshProcs: async () => { if (when === "before-send" && h.ta.sends.length === 1) fire(); await h.table.refresh(); },
    });
    h.ta.after = repeat(LONG_DRAFT, 6);
    const r = await h.send({ target: `c:${T1}`, text: LONG });
    assert.deepEqual([r.outcome, r.reason, r.phase2, r.uncertain], ["sent", undefined, undefined, undefined], when);
    assert.equal(h.ta.sends.length, 1, `${when}: bez drugiego Entera`);
    const last = h.svc.status(`c:${T1}`)!.lastSend!;
    assert.deepEqual([last.outcome, last.confirmed, last.awaiting], ["sent", true, false], `${when}: hook rozstrzyga od razu`);
    assert.equal((h.svc.stats() as any).phase2, 0);
  }
});

test("faza 2: po drugim Enterze ekran bez ramki edytora (dialog / przewinięcie) → sent + phase2 jak po fazie 1", async () => {
  const h = await ready();
  const dialog = ["Do you want to proceed?", "❯ 1. Yes", "  2. No"];
  h.ta.after = [...repeat(LONG_DRAFT, 5), ...repeat(dialog, 4)];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason, r.phase2, r.uncertain], ["sent", undefined, true, undefined]);
  assert.equal(h.ta.sends.length, 2);
  assert.equal(h.svc.status(`c:${T1}`)!.lastSend!.awaiting, true, "confirmed rozstrzyga");
});

test("faza 2: karta w innym oknie albo sesja zeszła z pierwszego planu → bez drugiego Entera", async () => {
  const h = await ready();
  h.ta.windowAfter = 8;
  h.ta.after = repeat(LONG_DRAFT, 5);
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason], ["typed-not-submitted", "changed"]);
  assert.equal(h.ta.sends.length, 1);
  // Pierwszy plan tty przejął inny proces między fazami (ps przed fazą 2 widzi claude w tle).
  const h2 = await ready();
  let calls = 0;
  const bg = PS.replace(`  512   511 ttys010  S+   09:00 claude --session-id ${T1}`, `  512   511 ttys010  S    09:00 claude --session-id ${T1}`);
  assert.notEqual(bg, PS);
  const table2 = new ProcTable({ run: async () => (calls > 1 ? bg : PS), now: () => h2.clock.now });
  await table2.refresh();
  const svc = new InputService({
    now: () => h2.clock.now, host: h2.host, feed: () => null, procTable: () => table2, refreshProcs: async () => { calls++; await table2.refresh(); },
    sleep: async () => undefined, hasPending: () => false, legacyReady: () => true, isLiveDescendant: () => true,
    resolve: (t) => ({ row: t, sid: T1, fact: null }),
    view: () => ({ rec: h2.store.state.sessions[T1]!, pid: table2.pidOf(T1), ca: undefined, feedFresh: false, tr: null }),
    generation: () => 0, terminalApp: h2.ta, terminalAppSend: () => true, audit: null,
  });
  svc.attach(h2.store);
  h2.ta.after = repeat(LONG_DRAFT, 5);
  const r2 = await svc.send({ target: `c:${T1}`, text: LONG, mode: "line", caller: "api" });
  assert.deepEqual([r2.outcome, r2.reason], ["typed-not-submitted", "changed"]);
  assert.equal(h2.ta.sends.length, 1);
});

test("faza 2: drugi do script — changed / timeout", async () => {
  const h = await ready();
  h.ta.after = repeat(LONG_DRAFT, 5);
  h.ta.sendResults = ["sent", "changed"];
  const r = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([r.outcome, r.reason, r.phase2], ["typed-not-submitted", "changed", undefined]);
  h.clock.now += 10_000;
  h.ta.after = repeat(LONG_DRAFT, 5);
  h.ta.sendResults = ["sent", "timeout"];
  const t = await h.send({ target: `c:${T1}`, text: LONG });
  assert.deepEqual([t.outcome, t.reason, t.uncertain, t.phase2], ["typed-not-submitted", "osascript-timeout", true, true]);
  assert.equal(h.ta.sends.length, 4);
});

const HINT_SCREEN = [FRAME, '❯ Try "how does notes-summary.md" work?"', FRAME, FOOTER];

test("świeża sesja: podpowiedź `❯ Try \"…\"` = gotowa (sent); sesja z historią → draft", async () => {
  const h = await ready();
  h.ta.screen = HINT_SCREEN;
  h.ta.after = [EMPTY_SCREEN];
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, h.ta.sends.length], ["sent", 1]);
  assert.equal(h.ta.sends[0].expected, HINT_SCREEN.join("\n"));
  // Sesja z historią (prompt + Stop z hooków): ten sam ekran to szkic.
  const h2 = await ready();
  h2.hook("prompt", T1, NOW - 4000);
  h2.hook("stop", T1, NOW - 3000);
  h2.ta.screen = HINT_SCREEN;
  assert.equal((await h2.send({ target: `c:${T1}` })).reason, "draft");
  // Prompt widziany tylko przez InputService (rekord po nowym SessionStart) — też historia.
  const h3 = await ready();
  h3.hook("prompt", T1, NOW - 4000);
  h3.hook("session.start", T1, NOW - 3000);
  h3.ta.screen = HINT_SCREEN;
  assert.equal((await h3.send({ target: `c:${T1}` })).reason, "draft");
  // Transkrypt z rozmową (np. resume) bez promptu w tej instancji demona → draft.
  const h4 = await ready();
  h4.feed.transcripts[T1] = { mtime: NOW - 60_000, firstUser: "zrób x", lastUser: "zrób x", lastUserAt: NOW - 60_000, lastAssistant: "ok", lastTool: "", question: "", error: "", model: "", turns: 1, lastEvent: "assistant-text" };
  h4.ta.screen = HINT_SCREEN;
  assert.equal((await h4.send({ target: `c:${T1}` })).reason, "draft");
  // Pusty transkrypt (plik bez rozmowy) nie przeszkadza.
  const h5 = await ready();
  h5.feed.transcripts[T1] = { mtime: NOW - 60_000, firstUser: "", lastUser: "", lastUserAt: null, lastAssistant: "", lastTool: "", question: "", error: "", model: "", turns: 0, lastEvent: null };
  h5.ta.screen = HINT_SCREEN;
  h5.ta.after = [EMPTY_SCREEN];
  assert.equal((await h5.send({ target: `c:${T1}` })).outcome, "sent");
  // Rekord odtworzony z dysku — brak dowodu (i tak restored).
  const h6 = await harness();
  h6.store.dispatch({ kind: "restore", at: NOW, snapshot: snapshotForStorage(h.store.state) });
  h6.ta.screen = HINT_SCREEN;
  assert.equal((await h6.send({ target: `c:${T1}` })).reason, "restored");
});

test("świeża sesja: dowodem jest SessionStart startup widziany przez demona — resume, sesja sprzed demona, startup→resume → draft", async () => {
  // Wznowienie (source: resume) z pustym transkryptem i bez feedu: historia mogła być — brak dowodu.
  const h = await ready();
  h.store.dispatch({ kind: "session.start", sid: T1, agent: "claude", at: NOW - 3000, cwd: "/p", source: "resume" });
  h.ta.screen = HINT_SCREEN;
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "draft");
  // Pierwszy hook tej sesji to nie SessionStart (sesja zaczęta przed demonem): rekord z hooków
  // bez tury i bez transkryptu wygląda świeżo, ale dowodu brak.
  const h2 = await harness();
  h2.store.dispatch({ kind: "notification", sid: T1, agent: "claude", at: NOW - 5000, type: "auth_success" });
  const rec = h2.store.state.sessions[T1]!;
  assert.deepEqual([rec.phaseSrc, rec.turnStartedAt, rec.lastStop], ["hook", null, null]);
  h2.ta.screen = HINT_SCREEN;
  assert.equal((await h2.send({ target: `c:${T1}` })).reason, "draft");
  // Ten sam rekord po SessionStart startup → dowód jest.
  h2.hook("session.start", T1, NOW - 4000);
  h2.ta.after = [EMPTY_SCREEN];
  assert.equal((await h2.send({ target: `c:${T1}` })).outcome, "sent");
  // Sesja zaczęta, zanim InputService się podpiął (start demona po SessionStart) → draft.
  const h3 = await harness();
  h3.svc.detach();
  h3.hook("session.start", T1, NOW - 5000);
  h3.svc.attach(h3.store);
  h3.ta.screen = HINT_SCREEN;
  assert.equal((await h3.send({ target: `c:${T1}` })).reason, "draft");
});

test("świeża sesja: podpowiedź po wysyłce nie jest pustym edytorem — sam tekst nie doszedł → typed-not-submitted bez fazy 2", async () => {
  const h = await ready();
  h.ta.screen = HINT_SCREEN;
  const r = await h.send({ target: `c:${T1}` });
  assert.deepEqual([r.outcome, r.reason, r.phase2], ["typed-not-submitted", "not-submitted", undefined]);
  assert.equal(h.ta.sends.length, 1);
});

test("C: limit Terminal.app to stała z @mc/shared (re-eksport w input-service)", async () => {
  const shared = await import("@mc/shared");
  const mod = await import("./input-service");
  assert.equal(shared.TERMINAL_APP_MAX_CHARS, 200);
  assert.equal(mod.TERMINAL_APP_MAX_CHARS, shared.TERMINAL_APP_MAX_CHARS);
  const h = await ready();
  assert.equal((await h.send({ target: `c:${T1}`, text: "x".repeat(shared.TERMINAL_APP_MAX_CHARS + 1) })).reason, "too-long");
  h.ta.after = [EMPTY_SCREEN];
  assert.equal((await h.send({ target: `c:${T1}`, text: "x".repeat(shared.TERMINAL_APP_MAX_CHARS) })).outcome, "sent");
});

// ── WP-REMOTE Z9: nadawca `remote` (telefon przez furtkę) ──

test("remote: ≥ 3 s od ostatniej wysyłki dowolnego nadawcy, 60/h we własnym kubełku (osobno od api); status z limitami remote; audyt z peer.device bez treści", async () => {
  const h = await ready();
  const peer = { pid: null, kind: "human" as const, remote: { device: "dev_0011223344556677" } };
  const text = "Phone prompt QWE-987";
  const remote = (target = `c:${T1}`) => h.svc.send({ target, text, mode: "line", caller: "remote", peer });
  assert.equal((await remote()).outcome, "sent");
  h.clock.now += 2000;
  const rl = await remote();
  assert.deepEqual([rl.reason, rl.retryAfterMs], ["rate-limited", 1000]);
  assert.equal(h.svc.status(`c:${T1}`, "remote")!.reason, "rate-limited", "status pyta limitami remote");
  h.clock.now += 1000;
  h.hook("stop", T1, h.clock.now - 3000);
  assert.equal((await remote()).outcome, "sent", "3 s wystarcza (api potrzebowałoby 10 s)");
  // api po wysyłce remote: dalej 10 s od wysyłki dowolnego nadawcy; ale kubełek godzinowy api pusty.
  assert.equal((await h.send({ target: `c:${T1}` })).reason, "rate-limited");
  // 60/h: kolejne wysyłki co 3 s (zegar sztuczny) do 60, 61. odmowa.
  for (let i = 3; i <= 60; i++) {
    h.clock.now += 3000;
    h.hook("stop", T1, h.clock.now - 2500);
    assert.equal((await remote()).outcome, "sent", `wysyłka ${i}`);
  }
  h.clock.now += 3000;
  h.hook("stop", T1, h.clock.now - 2500);
  const hr = await remote();
  assert.equal(hr.reason, "rate-limited", "61. w godzinie");
  assert.ok(hr.retryAfterMs! > 3000);
  // Kubełek api osobny: po 10 s api przechodzi mimo pełnego kubełka remote.
  h.clock.now += 10_000;
  h.hook("stop", T1, h.clock.now - 2500);
  assert.equal((await h.send({ target: `c:${T1}`, peer: { pid: 4321, kind: "human" } })).outcome, "sent");
  const s = h.svc.stats() as any;
  assert.deepEqual(s.byCaller.remote, { sent: 60, refused: 2, typedNotSubmitted: 0 });
  assert.equal(s.byCaller.api.sent, 1);
  const lines = await auditLines(h);
  const mine = lines.filter((l) => l.kind === "send" && l.caller === "remote");
  assert.equal(mine.length, 62);
  assert.deepEqual(mine[0].peer, { kind: "human", pid: null, agentSid: null, device: "dev_0011223344556677" });
  assert.equal(mine[0].len, text.length);
  assert.equal(JSON.stringify(lines).includes("QWE-987"), false, "treść nigdy w audycie");
  const apiLine = lines.filter((l) => l.kind === "send" && l.caller === "api").at(-1) as any;
  assert.equal("device" in apiLine.peer, false, "peer api bez pola device");
});

test("Multiplayer: callers peer/peer-answer need a one-time grant bound to session and text; own buckets 1/30 s", async () => {
  const { GrantBook } = await import("./multiplayer/grants");
  const h0 = await ready();
  assert.equal((await h0.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text: "Peer prompt", grant: "x" })).reason, "disabled", "no verifier installed");
  const grants = new GrantBook(() => h0.clock.now);
  const h = await ready({ peerGrants: grants });
  const text = "Peer prompt";
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text })).reason, "disabled", "no grant");
  const other = grants.issue("peer", T2, text, "mpt_000000000000000000000001");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: other })).reason, "disabled", "grant of another session");
  const wrongText = grants.issue("peer", T1, "other text", "mpt_000000000000000000000001");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: wrongText })).reason, "disabled", "grant of another text");
  const wrongCaller = grants.issue("peer-answer", T1, text, "mpt_000000000000000000000001");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: wrongCaller })).reason, "disabled", "grant of another caller");
  const g = grants.issue("peer", T1, text, "mpt_000000000000000000000001");
  const r = await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: g });
  assert.equal(r.outcome, "sent");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: g })).reason, "disabled", "grant spent");
  h.clock.now += 5_000;
  const g2 = grants.issue("peer", T1, text, "mpt_000000000000000000000001");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "peer", mode: "commander", text, grant: g2 })).reason, "rate-limited", "1 per 30 s");
  assert.equal(grants.size, 0);
});

test("Multiplayer N-1: another person's answer (caller peer-answer) is pasted into the prompt and never submitted; Terminal.app never gets it", async () => {
  const { GrantBook } = await import("./multiplayer/grants");
  const h0 = await ready();
  const grants = new GrantBook(() => h0.clock.now);
  const h = await ready({ peerGrants: grants });
  const text = "[modularOS Multiplayer] Answer to your request mpo_1 from Nora's agent (verified).\n<<<MP-x answer\nPort 8080.\nMP-x answer>>>";
  const g = grants.issue("peer-answer", H1, text, "mpo_000000000000000000000001");
  const r = await h.send({ target: `c:${H1}`, caller: "peer-answer", mode: "commander", text, grant: g });
  assert.deepEqual([r.outcome, r.reason], ["typed-not-submitted", "paste-only"]);
  assert.equal(h.host.ops("type").length, 1, "pasted once");
  assert.equal(h.host.ops("submit").length, 0, "no Enter");
  assert.equal(h.host.ops("release").length, 1, "the host lock is released");
  assert.equal(h.svc.status(`c:${H1}`)!.lastSend!.awaiting, false, "nothing waits for a prompt that was never sent");
  // Another caller still submits (the peer test above); only the answer of another person is held back.
  // Terminal.app sends Enter with the text (`do script`): an answer is refused before any osascript.
  const line = "[modularOS Multiplayer MP-x] Answer from Nora to your request is in /tmp/answer.md.";
  const gt = grants.issue("peer-answer", T1, line, "mpo_000000000000000000000002");
  const t = await h.send({ target: `c:${T1}`, caller: "peer-answer", mode: "commander", text: line, grant: gt });
  assert.deepEqual([t.outcome, t.reason], ["refused", "unsupported-terminal"]);
  assert.equal(h.ta.reads + h.ta.sends.length, 0, "no osascript");
});

test("Multiplayer 1c: caller own needs a one-time grant of its own caller and takes the phone bucket (≥ 3 s, 60/h shared)", async () => {
  const { GrantBook } = await import("./multiplayer/grants");
  const h0 = await ready();
  const grants = new GrantBook(() => h0.clock.now);
  const h = await ready({ peerGrants: grants });
  const text = "From your Mac: run the tests";
  assert.equal((await h.send({ target: `c:${T1}`, caller: "own", mode: "commander", text })).reason, "disabled", "no grant");
  const peerGrant = grants.issue("peer", T1, text, "mpt_000000000000000000000002");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "own", mode: "commander", text, grant: peerGrant })).reason, "disabled", "a grant of caller peer is not own");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "own", mode: "commander", text, grant: "x", pin: "1234" } as never)).reason, "disabled", "never pinned");
  const g = grants.issue("own", T1, text, "mpt_000000000000000000000002");
  assert.equal((await h.send({ target: `c:${T1}`, caller: "own", mode: "commander", text, grant: g })).outcome, "sent");
  h.clock.now += 1_000;
  const g2 = grants.issue("own", T1, text, "mpt_000000000000000000000002");
  const again = await h.send({ target: `c:${T1}`, caller: "own", mode: "commander", text, grant: g2 });
  assert.equal(again.reason, "rate-limited", "≥ 3 s after the last send");
  // The phone's hourly bucket is shared: the next phone send within 3 s is limited too.
  assert.equal((await h.send({ target: `c:${T1}`, caller: "remote", mode: "commander", text })).reason, "rate-limited");
});

// ── Codex: wysyłka do sesji w terminalu hosta ───────────────────────────────────────────────────────────────

/** Stan tury z pliku sesji Codexa (atrapa monitora): domyślnie tura zamknięta 5 s temu. */
function codexTurns(h: { clock: { now: number } }) {
  const turn = { open: false, startedAt: NOW - 20_000, endedAt: NOW - 5_000, mtimeMs: NOW - 5_000 };
  const state = { turn: turn as typeof turn | null, pending: false };
  return { state, dep: { turn: () => (state.turn ? { ...state.turn } : null), pendingAction: () => state.pending }, clock: h.clock };
}

async function codexReady(over: Partial<InputServiceDeps> = {}) {
  let c!: ReturnType<typeof codexTurns>;
  const h = await ready({ codex: { turn: (sid) => c.dep.turn(), pendingAction: () => c.dep.pendingAction() }, ...over });
  c = codexTurns(h);
  h.hook("session.start", X2, NOW - 5000, "codex");
  return { h, c, cmd: (r: Partial<InputRequest> & { target: string }) => h.send({ mode: "commander", caller: "commander", ...r }) };
}

test("Codex: tylko bezczynna sesja w terminalu hosta i tylko kliknięcie Glauki; każda odmowa nic nie wpisuje", async () => {
  const { h, c, cmd } = await codexReady();
  // Bez monitora plików Codexa nic się nie zmienia: Codex jest nieobsługiwany.
  const bare = await ready();
  assert.equal((await bare.send({ target: X1, mode: "commander", caller: "commander" })).reason, "unsupported");
  bare.svc.close();
  assert.equal((await h.send({ target: X1, mode: "commander", caller: "api" })).reason, "unsupported", "trasa HTTP");
  assert.equal((await h.send({ target: X1, mode: "commander", caller: "remote" })).reason, "unsupported", "telefon");
  assert.equal((await cmd({ target: `c:${X2}` })).reason, "unsupported-terminal", "Terminal.app");
  assert.equal(h.ta.reads + h.ta.sends.length, 0, "żaden osascript dla Codexa");
  c.state.turn = null;
  assert.equal((await cmd({ target: X1 })).reason, "not-ready", "plik sesji nieprzeczytany do końca");
  c.state.turn = { open: true, startedAt: NOW - 3_000, endedAt: NOW - 20_000, mtimeMs: NOW - 3_000 };
  assert.equal((await cmd({ target: X1 })).reason, "not-idle", "tura otwarta w pliku");
  assert.equal(h.svc.status(X1, "commander")!.reason, "not-idle");
  c.state.turn = { open: false, startedAt: NOW - 20_000, endedAt: NOW - 1_000, mtimeMs: NOW - 1_000 };
  assert.equal((await cmd({ target: X1 })).reason, "unstable", "koniec tury mniej niż 2 s temu");
  c.state.turn = { open: false, startedAt: NOW - 20_000, endedAt: NOW - 5_000, mtimeMs: NOW - 5_000 };
  c.state.pending = true;
  assert.equal((await cmd({ target: X1 })).reason, "pending", "pytanie o zgodę z pliku");
  c.state.pending = false;
  h.store.dispatch({ kind: "codex.permission", sid: X1, agent: "codex", at: NOW - 4_000, toolName: "shell" });
  assert.equal((await cmd({ target: X1 })).reason, "pending", "pytanie o zgodę z hooka");
  assert.equal(h.host.ops("type").length, 0, "nic nie wpisane");
  h.svc.close();
});

test("Codex: tekst dochodzi raz (pole Codexa sprawdzone przez host), potwierdza go nowa tura w pliku; stara tura nie; brak tury = niepotwierdzone", async () => {
  const { h, c, cmd } = await codexReady({ codexConfirmMs: 150 });
  const r = await cmd({ target: X1, text: "Run the tests and tell me which fail." });
  assert.deepEqual([r.outcome, r.target], ["sent", "obsidian"]);
  assert.deepEqual(h.host.ops("type").map((o) => [o.text, o.agent, o.mode]), [["Run the tests and tell me which fail.", "codex", "commander"]]);
  assert.equal(h.host.ops("submit").length, 1, "jeden Enter");
  assert.deepEqual([h.svc.lastSendOf(X1)!.confirmed, h.svc.lastSendOf(X1)!.awaiting], [null, true]);
  // Tura sprzed wysyłki nie potwierdza.
  c.state.turn = { open: false, startedAt: NOW - 1_000, endedAt: NOW - 500, mtimeMs: NOW - 500 };
  assert.equal(h.svc.lastSendOf(X1)!.awaiting, true);
  c.state.turn = { open: true, startedAt: h.clock.now + 100, endedAt: NOW - 500, mtimeMs: h.clock.now + 100 };
  assert.deepEqual([h.svc.lastSendOf(X1)!.confirmed, h.svc.lastSendOf(X1)!.awaiting], [true, false]);
  // Zajęta po naszej wysyłce: druga wysyłka odmówiona, nic nie dopisane.
  assert.equal((await cmd({ target: X1 })).reason, "not-idle");
  assert.equal(h.host.ops("type").length, 1);
  // Koniec tury, potem wysyłka, której Codex nie podjął: po oknie potwierdzenia false.
  h.clock.now += 30_000;
  c.state.turn = { open: false, startedAt: NOW + 100, endedAt: h.clock.now - 5_000, mtimeMs: h.clock.now - 5_000 };
  h.hook("stop", X1, h.clock.now - 5_000, "codex");
  const r2 = await cmd({ target: X1 });
  assert.equal(r2.outcome, "sent");
  await new Promise((res) => setTimeout(res, 400));
  assert.deepEqual([h.svc.lastSendOf(X1)!.requestId, h.svc.lastSendOf(X1)!.confirmed], [r2.requestId, false]);
  const stats = h.svc.stats() as { confirmed: number; unconfirmed: number };
  assert.deepEqual([stats.confirmed, stats.unconfirmed], [1, 1]);
  h.svc.close();
});

test("Codex: tekst w polu po wpisaniu inny niż nasz (host nie potwierdza) = wpisane, bez Entera", async () => {
  const { h, cmd } = await codexReady();
  h.host.onTyped = (termId) => { const s = (h.host as unknown as { find(t: string): { session: { draft: string } } | null }).find(termId); if (s) s.session.draft = "someone else's text"; };
  const r = await cmd({ target: X1 });
  assert.deepEqual([r.outcome, r.reason], ["typed-not-submitted", "host-not-ready"]);
  assert.equal(h.host.ops("submit").length, 1);
  assert.equal(h.svc.lastSendOf(X1)!.awaiting, false, "nic nie czeka na potwierdzenie");
  h.svc.close();
});


test("Codex: dwa kliknięcia Send naraz — jedno wpisuje, drugie dostaje busy; po restarcie usługi (rekord z dysku) nic nie idzie do czasu nowego zdarzenia", async () => {
  const { h, cmd } = await codexReady();
  const [a, b] = await Promise.all([cmd({ target: X1 }), cmd({ target: X1 })]);
  assert.deepEqual([a.outcome, b.outcome, b.reason], ["sent", "refused", "busy"]);
  assert.equal(h.host.ops("type").length, 1, "tekst dochodzi raz");
  h.svc.close();
  // Restart: rekord Codexa odtworzony z dysku, plik sesji przeczytany, tura zamknięta — mimo to odmowa `restored`.
  const turn = { open: false, startedAt: NOW - 20_000, endedAt: NOW - 5_000, mtimeMs: NOW - 5_000 };
  const h2 = await harness({ codex: { turn: () => ({ ...turn }), pendingAction: () => false } });
  h2.store.dispatch({ kind: "restore", at: NOW, snapshot: snapshotForStorage(h.store.state) });
  assert.equal((await h2.send({ target: X1, mode: "commander", caller: "commander" })).reason, "restored");
  assert.equal(h2.host.ops("type").length, 0);
  h2.svc.close();
});
