/** KLIK (16.11): klik w agenta = jego terminal. Skok z ponowieniem w karencji hosta,
 *  zamknięta sesja → wznowienie w Obsidianie, rozmowa Codexa → `codex://threads/<id>` (albo aplikacja i zdanie),
 *  powody odmowy (sesja w tle, zamknięty terminal, zgoda Automatyzacji), wpis `focus.jump` bez id i trasa
 *  `POST /api/focus` z `resume` i `reason`. Zero prawdziwego `open`, osascript i procesów: same atrapy. */
import test from "node:test";
import assert from "node:assert/strict";
import type { HostTerminalFact } from "@mc/shared";
import { agent, baseFixture, coreFromFixture, NOW, transcript, VAULT } from "../testing/fixtures";
import { FakeHost } from "../testing/fake-host";
import type { DockFixture } from "../testing/legacy-collect";
import { SessionStore } from "../session-store";
import { codexThreadUrl, isCodexDesktop, waitSteps, JUMP_REASONS, type JumpReason } from "./agent-jump";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const C = "cccccccc-1111-4222-8333-000000000003";
const O = "0a0a0a0a-1111-4222-8333-00000000000a";
const Z = "99999999-1111-4222-8333-000000000099";
const CX = "01a1e029-0000-7b01-8100-000000000c0d";

/** Host z karencją: `down` = fakty z flagą reconnecting, focus → gone, `hosts()` zgłasza karencję. */
class GraceHost extends FakeHost {
  down = false;
  override terminals(): HostTerminalFact[] {
    return super.terminals().map((f) => (this.down ? { ...f, reconnecting: true } : f));
  }
  override async focus(termId: string): Promise<"focused" | "gone"> {
    this.calls.push({ op: "focus", termId });
    return this.down ? "gone" : super.terminal(termId) ? "focused" : "gone";
  }
  hosts(): { app: string; reconnecting?: true }[] {
    return [{ app: "obsidian", ...(this.down ? { reconnecting: true as const } : {}) }];
  }
}

/** Atrapa zegara ponowień: po `upAfter` uśpieniach host wraca. */
function waiter(host: GraceHost, upAfter: number) {
  const st = { sleeps: 0 };
  return { st, jumpWait: { budgetMs: 1000, stepMs: 100, sleep: async () => { st.sleeps++; if (st.sleeps >= upAfter) host.down = false; } } };
}

function fx(): DockFixture {
  return baseFixture("klik", {
    claude: [
      agent({ sessionId: A, pid: 1001, status: "idle" }),
      // O: claude żyje pod Obsidianem, ale żaden terminal wtyczki go nie trzyma („Obsidian · closed terminal”).
      agent({ sessionId: O, pid: 7001, status: "idle" }),
    ],
    transcripts: { [A]: transcript(), [O]: transcript(), [Z]: transcript() },
    hosts: {
      1001: { app: "Obsidian", appPath: null, tty: null, chain: [1001, 1000, 101, 50] },
      7001: { app: "Obsidian", appPath: "/Applications/Obsidian.app", tty: null, chain: [7001, 7000, 700, 50] },
    },
    descendants: { "1001>101": true },
    views: [{ viewNo: 1, active: 1, sessions: [{ id: 1, pid: 101, cwd: VAULT, name: "zsh 1" }] }],
    registry: { [Z]: { id: `c:${Z}`, name: "Old refactor", cwd: "/Users/x/projects/old", kind: "interactive", topic: null, report: null,
      where: "Obsidian · closed terminal", model: "", glyphSvg: "", lastActive: NOW - 7_200_000, firstSeen: NOW - 9_000_000, lastSeen: NOW - 7_000_000, closedAt: NOW - 7_000_000 } },
  });
}
const fsOk = { exists: async (p: string) => p.endsWith(`${Z}.jsonl`), isDir: async (p: string) => p === "/Users/x/projects/old" };

async function jump(core: { focusAgent: (id: string, o?: any) => Promise<string> }, id: string, o: Record<string, unknown> = {}) {
  let app: string | null = null;
  let reason: JumpReason | null = null;
  const result = await core.focusAgent(id, { open: false, ...o, onApp: (a: string) => { app = a; }, onReason: (r: JumpReason) => { reason = r; } });
  return { result, app, reason };
}

test("KLIK pomocniki: link Codexa tylko dla uuid, rozpoznanie sesji aplikacji Codex, liczba ponowień", () => {
  assert.equal(codexThreadUrl(CX), `codex://threads/${CX}`);
  assert.equal(codexThreadUrl(CX.toUpperCase()), `codex://threads/${CX}`, "małe litery jak w aplikacji");
  assert.equal(codexThreadUrl("nie-uuid"), null);
  assert.equal(codexThreadUrl(`${CX}/../x`), null);
  const none = { mcTerminalId: null, termSessionId: null, termProgram: null, tty: null };
  assert.equal(isCodexDesktop({ agent: "codex", pid: null, terminal: none }), true);
  assert.equal(isCodexDesktop({ agent: "codex", pid: null, terminal: { ...none, termProgram: "Apple_Terminal" } }), false, "CLI w terminalu");
  assert.equal(isCodexDesktop({ agent: "codex", pid: null, terminal: { ...none, mcTerminalId: "obsidian:abc:0:3" } }), false, "CLI w wtyczce");
  assert.equal(isCodexDesktop({ agent: "codex", pid: 4242, terminal: none }), false);
  assert.equal(isCodexDesktop({ agent: "claude", pid: null, terminal: none }), false);
  assert.equal(waitSteps({ budgetMs: 3000, stepMs: 250, sleep: async () => undefined }), 12);
  assert.ok(JUMP_REASONS.includes("codex-thread") && JUMP_REASONS.includes("terminal-closed") && JUMP_REASONS.includes("agent-caller"));
});

test("KLIK: żywy terminal wtyczki → focused/obsidian; host w karencji → ponowienie, aż wróci (bez natychmiastowego gone)", async (t) => {
  const f = fx();
  const host = new GraceHost(f.views, f.vaultPath);
  host.down = true;
  const w = waiter(host, 3);
  const { core } = await coreFromFixture(f, { host, jumpWait: w.jumpWait });
  t.after(() => core.stop());
  const r = await jump(core, "p:0:1");
  assert.deepEqual(r, { result: "focused", app: "obsidian", reason: "terminal" });
  assert.equal(w.st.sleeps, 3, "trzy uśpienia, potem host wrócił");
  assert.equal(host.ops("focus").length, 4, "próba przy każdym kroku, ostatnia skuteczna");
  // c: przypięty do terminala wtyczki — ta sama droga.
  host.down = true;
  w.st.sleeps = 0;
  assert.deepEqual(await jump(core, `c:${A}`), { result: "focused", app: "obsidian", reason: "terminal" });
  assert.equal(w.st.sleeps, 3);
});

test("KLIK: host nie wraca w budżecie → reconnecting (gone, 404 jak dawniej, ale z powodem); zamknięty terminal p: bez czekania", async (t) => {
  const f = fx();
  const host = new GraceHost(f.views, f.vaultPath);
  host.down = true;
  const w = waiter(host, 99);
  const { core } = await coreFromFixture(f, { host, jumpWait: w.jumpWait });
  t.after(() => core.stop());
  assert.deepEqual(await jump(core, "p:0:1"), { result: "gone", app: null, reason: "reconnecting" });
  assert.equal(w.st.sleeps, 10, "budżet 1000 ms co 100 ms");
  host.down = false;
  w.st.sleeps = 0;
  assert.deepEqual(await jump(core, "p:0:9"), { result: "gone", app: null, reason: "no-terminal" });
  assert.equal(w.st.sleeps, 0, "połączony host bez tego terminala — od razu odpowiedź");
});

test("KLIK 3b: zamknięta sesja + resume → nowy terminal w Obsidianie (claude -r), bez okna Terminal.app; bez resume jak dawniej", async (t) => {
  const f = fx();
  const host = new GraceHost(f.views, f.vaultPath);
  const opened: string[] = [];
  const terminalApp = { lastTcc: "not-checked" as const, listTabs: async () => ({ ok: true as const, tabs: [] }), readTab: async () => ({ ok: false as const, error: "notfound" as const }),
    sendToTab: async () => "notfound" as const, probeTcc: async () => "ok" as const, focusTab: async () => "notfound" as const,
    openInNewWindow: async (cmd: string) => { opened.push(cmd); return { ok: true as const, tty: null }; } };
  const w = waiter(host, 2);
  const { core, registry } = await coreFromFixture(f, { host, fs: fsOk, terminalApp, claudeBin: "/Users/x/bin/claude", jumpWait: w.jumpWait });
  t.after(() => core.stop());
  assert.deepEqual(await jump(core, `c:${Z}`), { result: "gone", app: null, reason: "no-terminal" }, "stary widget (bez resume)");
  assert.equal(host.ops("resume").length, 0);
  // Host w karencji w chwili kliknięcia: czekamy, potem wznowienie.
  host.down = true;
  assert.deepEqual(await jump(core, `c:${Z}`, { resume: true, mayOpen: async () => true }), { result: "opened", app: "obsidian", reason: "resumed" });
  assert.equal(w.st.sleeps, 2);
  assert.deepEqual(host.ops("resume")[0], { op: "resume", sessionId: Z, cwd: "/Users/x/projects/old", title: "Old refactor" });
  assert.equal(registry.get(Z)?.closedAt, null, "markResumed");
  // Brak widoku terminali w Obsidianie (404): z widgetu (open:false) NIE otwieramy okna Terminal.app.
  registry.get(Z)!.closedAt = NOW - 1000;
  host.resumeResult = { ok: false, status: 404, error: "no view" };
  assert.deepEqual(await jump(core, `c:${Z}`, { resume: true }), { result: "gone", app: null, reason: "no-terminal" });
  assert.deepEqual(opened, []);
  // Agent jako wołający (peer guard) nie otwiera terminala.
  host.resumeResult = null;
  const before = host.ops("resume").length;
  assert.equal((await jump(core, `c:${Z}`, { resume: true, mayOpen: async () => false })).result, "elsewhere");
  assert.equal(host.ops("resume").length, before);
  // Transkrypt zniknął → jedno zdanie, nic nie powstaje.
  const { core: c2 } = await coreFromFixture(fx(), { fs: { exists: async () => false, isDir: async () => true } });
  t.after(() => c2.stop());
  assert.deepEqual(await jump(c2, `c:${Z}`, { resume: true }), { result: "gone", app: null, reason: "transcript-gone" });
});

test("KLIK 3c/3d: proces pod Obsidianem bez terminala → terminal-closed (bez wyciągania Obsidiana); w tle → background; Terminal.app bez zgody → automation", async (t) => {
  const f = fx();
  f.claude.push(agent({ sessionId: "bbbbbbbb-1111-4222-8333-000000000002", pid: 4001, kind: "background", shortId: "1a2b3c4d", name: "nightly" }));
  f.claude.push(agent({ sessionId: C, pid: 5001 }));
  f.hosts[5001] = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [5001, 5000] };
  let tcc = true;
  const terminalApp = { lastTcc: "not-checked" as const, listTabs: async () => ({ ok: true as const, tabs: [] }), readTab: async () => ({ ok: false as const, error: "notfound" as const }),
    sendToTab: async () => "notfound" as const, probeTcc: async () => "ok" as const,
    focusTab: async () => (tcc ? "tcc" as const : "focused" as const), openInNewWindow: async () => ({ ok: false as const, error: "error" as const }) };
  const fronts: unknown[] = [];
  const { core } = await coreFromFixture(f, { terminalApp, focusHost: (h) => { fronts.push(h); return true; } });
  t.after(() => core.stop());
  assert.deepEqual(await jump(core, `c:${O}`), { result: "elsewhere", app: null, reason: "terminal-closed" });
  assert.equal(fronts.length, 0, "Obsidian nie jest wyciągany, skoro terminala nie ma");
  assert.deepEqual(await jump(core, "c:bbbbbbbb-1111-4222-8333-000000000002"), { result: "elsewhere", app: null, reason: "background" });
  assert.deepEqual(await jump(core, `c:${C}`), { result: "elsewhere", app: null, reason: "automation" });
  tcc = false;
  assert.deepEqual(await jump(core, `c:${C}`), { result: "focused", app: "terminal", reason: "terminal" });
  assert.deepEqual(await jump(core, "c:nieznana-sesja"), { result: "gone", app: null, reason: "no-terminal" });
});

test("KLIK 4: rozmowa aplikacji Codex → codex://threads/<id>; link zawiódł → aplikacja na wierzch i zdanie; Codex z terminala bez linku", async (t) => {
  const f = baseFixture("klik-codex", { claude: [], views: [] });
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: CX, agent: "codex", at: NOW, cwd: VAULT, source: "startup", title: "Codex app" });
  sessions.dispatch({ kind: "prompt", sid: CX, agent: "codex", at: NOW });
  const urls: string[] = [];
  const bundles: string[] = [];
  let urlOk = true;
  const { core } = await coreFromFixture(f, { sessions, openUrl: async (u) => { urls.push(u); return urlOk; }, openBundle: async (b) => { bundles.push(b); return true; } });
  t.after(() => core.stop());
  assert.equal(core.collect().find((a) => a.sessionId === CX)?.provider, "codex");
  assert.deepEqual(await jump(core, `c:${CX}`), { result: "opened", app: "codex", reason: "codex-thread" });
  assert.deepEqual(urls, [`codex://threads/${CX}`]);
  urlOk = false;
  assert.deepEqual(await jump(core, `c:${CX}`), { result: "elsewhere", app: "codex", reason: "codex-app" });
  assert.deepEqual(bundles, ["com.openai.codex"]);
  // Peer guard: agent nie otwiera Codexa.
  assert.equal((await jump(core, `c:${CX}`, { mayOpen: async () => false })).result, "elsewhere");
  assert.equal(urls.length, 2);
  // Codex CLI w Terminal.app (TERM_PROGRAM w hooku) — zwykła droga terminala, żadnego linku.
  const CLI = "02b2f13a-0000-7b01-8100-000000000c11";
  sessions.dispatch({ kind: "session.start", sid: CLI, agent: "codex", at: NOW, cwd: VAULT, source: "startup", terminal: { termProgram: "Apple_Terminal", termSessionId: "w0t0p0:X" } });
  sessions.dispatch({ kind: "prompt", sid: CLI, agent: "codex", at: NOW });
  const r = await jump(core, `c:${CLI}`);
  assert.notEqual(r.reason, "codex-thread");
  assert.equal(urls.length, 2, "bez codex://");
});

test("C-7 (WP-FOLLOW-CUSTOMIZE): sesja aplikacji Claude → where „Claude”, client claude-app; skok = open -b com.anthropic.claudefordesktop, powód claude-app (bez open -a na binarce agenta)", async (t) => {
  const D = "dddddddd-1111-4222-8333-00000000000d";
  const f = baseFixture("klik-claude-app", {
    claude: [agent({ sessionId: D, pid: 3020, status: "idle" })],
    transcripts: { [D]: transcript() },
    hosts: { 3020: { app: "Claude", appPath: "/Applications/Claude.app", tty: null, chain: [3020, 3010] } },
    views: [],
  });
  const bundles: string[] = [];
  const fronts: unknown[] = [];
  const { core } = await coreFromFixture(f, { openBundle: async (b) => { bundles.push(b); return true; }, focusHost: (h) => { fronts.push(h); return true; } });
  t.after(() => core.stop());
  const row = core.collect().find((a) => a.sessionId === D)!;
  assert.deepEqual([row.where, row.client], ["Claude", "claude-app"]);
  assert.deepEqual(await jump(core, `c:${D}`), { result: "elsewhere", app: "claude", reason: "claude-app" });
  assert.deepEqual(bundles, ["com.anthropic.claudefordesktop"]);
  assert.equal(fronts.length, 0, "żadnego open -a");
  // Peer guard: agent nie wyciąga aplikacji.
  assert.equal((await jump(core, `c:${D}`, { mayOpen: async () => false })).reason, "agent-caller");
  assert.equal(bundles.length, 1);
  assert.ok(JUMP_REASONS.includes("claude-app"));
});

test("wiersz rozmowy Codexa w kształcie z żywej tablicy (rollout, bez pid i terminala, `where: Codex` w pamięci) → codex://threads; odmowa guardu → reason agent-caller", async (t) => {
  // Kształt rekordu z state.json i GET /api/agents: rekord hooków agent=codex, pid=null,
  // terminal bez śladów, phaseSrc=rollout, idle; w pamięci tablicy (mc-dock-sessions.json) where="Codex", model, bez agent/pid.
  const SX = "01a0ec58-0000-7d41-b569-000000000c0e";
  const f = baseFixture("odmowy-codex", { claude: [], views: [], registry: { [SX]: { id: `c:${SX}`, name: "Codex", cwd: VAULT, kind: "interactive",
    topic: null, report: null, where: "Codex", model: "gpt-x", glyphSvg: "", lastActive: NOW - 60_000, firstSeen: NOW - 600_000, lastSeen: NOW - 60_000, closedAt: null } } });
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: SX, agent: "codex", at: NOW - 120_000, cwd: VAULT, source: "startup", title: "Codex" });
  sessions.dispatch({ kind: "codex.rollout", sid: SX, at: NOW - 60_000, phase: "idle", completed: true });
  const rec = sessions.state.sessions[SX];
  assert.deepEqual([rec.agent, rec.pid, rec.phaseSrc, isCodexDesktop(rec)], ["codex", null, "rollout", true]);
  const urls: string[] = [];
  const lines: [string, Record<string, unknown> | undefined][] = [];
  const { core } = await coreFromFixture(f, { sessions, openUrl: async (u) => { urls.push(u); return true; }, openBundle: async () => true,
    log: (e, fields) => { lines.push([e, fields as Record<string, unknown> | undefined]); } });
  t.after(() => core.stop());
  const row = core.collect().find((a) => a.sessionId === SX);
  assert.deepEqual([row?.provider, row?.where, row?.closed, row?.inPlugin], ["codex", "Codex", false, false]);
  assert.deepEqual(await jump(core, `c:${SX}`, { resume: true, mayOpen: async () => true }), { result: "opened", app: "codex", reason: "codex-thread" });
  assert.deepEqual(urls, [`codex://threads/${SX}`]);
  // Klient wzięty za agenta (np. aplikacja otwarta z powłoki agenta): nic się nie otwiera, ale powód mówi prawdę.
  assert.deepEqual(await jump(core, `c:${SX}`, { resume: true, mayOpen: async () => false }), { result: "elsewhere", app: null, reason: "agent-caller" });
  assert.equal(urls.length, 1);
  const last = lines.filter(([e]) => e === "focus.jump").at(-1)?.[1];
  assert.deepEqual([last?.kind, last?.result, last?.reason], ["codex", "elsewhere", "agent-caller"]);
});

test("KLIK: dziennik focus.jump — jedna linia na skok, same klasy (bez id wiersza i nazw)", async (t) => {
  const f = fx();
  const lines: [string, Record<string, unknown> | undefined][] = [];
  const { core } = await coreFromFixture(f, { log: (e, fields) => { lines.push([e, fields as Record<string, unknown> | undefined]); } });
  t.after(() => core.stop());
  await core.focusAgent("p:0:1", { open: false });
  await core.focusAgent(`c:${O}`, { open: false });
  const jumps = lines.filter(([e]) => e === "focus.jump");
  assert.equal(jumps.length, 2);
  assert.deepEqual({ ...jumps[0][1], ms: 0 }, { kind: "p", result: "focused", reason: "terminal", app: "obsidian", waits: 0, ms: 0 });
  assert.deepEqual({ ...jumps[1][1], ms: 0 }, { kind: "c", result: "elsewhere", reason: "terminal-closed", app: "-", waits: 0, ms: 0 });
  const text = JSON.stringify(jumps);
  assert.ok(!text.includes(O) && !text.includes("p:0:1") && !text.includes(VAULT), "bez id i ścieżek");
});

test("KLIK: POST /api/focus przekazuje resume i oddaje reason; stary klient bez resume → resume false", async (t) => {
  const seen: { id: string; open?: boolean; resume?: boolean }[] = [];
  const hooks = {
    listAgents: () => [], master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    focusAgent: async (id: string, o: { open?: boolean; resume?: boolean; onApp?: (a: string) => void; onReason?: (r: string) => void } = {}) => {
      seen.push({ id, open: o.open, resume: o.resume });
      if (id === `c:${Z}`) { o.onApp?.("obsidian"); o.onReason?.("resumed"); return "opened" as const; }
      o.onReason?.("background");
      return "elsewhere" as const;
    },
  } as unknown as DockServerHooks;
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const post = async (body: unknown) => {
    const r = await fetch(base + "/api/focus", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base }, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as Record<string, unknown> };
  };
  assert.deepEqual(await post({ id: `c:${Z}`, open: false, resume: true }), { status: 200, body: { ok: true, result: "opened", app: "obsidian", reason: "resumed" } });
  assert.deepEqual(await post({ id: `c:${A}`, open: false }), { status: 200, body: { ok: true, result: "elsewhere", reason: "background" } });
  assert.deepEqual(seen, [{ id: `c:${Z}`, open: false, resume: true }, { id: `c:${A}`, open: false, resume: false }]);
});
