/** Zgoda Codexa rozstrzygnięta przez samego Codexa (automatyczny recenzent zgód, `approvals_reviewer = "auto_review"`):
 *  bez karty, bez stanu „czeka na Ciebie”, bez dźwięku i banera. Prawdziwe pytanie nadal dostaje kartę, najpóźniej po
 *  karencji; Claude Code bez karencji. Droga jak w `codex-zgoda.test.ts`: polecenie wpisu z instalatora w powłoce,
 *  launcher i zbudowany shim `dock-hook.cjs`, payload z nagrania Codexa 0.171.0 (`fixtures/codex-0.171.0-zgoda.json`),
 *  DockCore z serwerem tablicy i mostkiem, aplikacja z widgetem jako odczyt listy agentów co sekundę, plik sesji Codexa
 *  w katalogu tymczasowym (`turn_context` z polem `approvals_reviewer`, jak w zapisie sesji Codexa). Dźwięk i baner
 *  wyzwala wyłącznie wejście sesji w stan „czeka” (karta albo dialog), więc test liczy każde takie przejście w magazynie
 *  sesji. Prawdziwy codex nie startuje. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { LAUNCHER_MODE, launcherScript } from "../hooks/launcher";
import { CODEX_WAIT_TIMEOUT, codexGroups } from "../hooks/table";
import { SessionStore } from "../session-store";
import type { DockCoreDeps } from "../dock-core";
import { baseFixture, coreFromFixture } from "../testing/fixtures";
import FIXTURE from "./fixtures/codex-0.171.0-zgoda.json";

type Stdin = Record<string, any> & { session_id: string; tool_input: { command: string } };
const HOOK = Object.fromEntries(FIXTURE.hooks.map((h) => [h.decision, h.stdin])) as unknown as Record<"deny" | "allow" | "none", Stdin>;
const OUT = FIXTURE.hookOutputs;
const SID = HOOK.allow.session_id;
const ROW = `c:${SID}`;
const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const SHIM = BUNDLE ? join(dirname(BUNDLE), "dock-hook.cjs") : null;
const NO_SHIM = !SHIM || !existsSync(SHIM) ? "brak dock-hook.cjs obok MC_DOCKD_BUNDLE (uruchom przez scripts/test.mjs)" : false;
const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
type T = { after(fn: () => unknown): void };

async function until<V>(get: () => Promise<V | null | undefined | false> | V | null | undefined | false, ms = 5000): Promise<V> {
  const end = Date.now() + ms;
  while (Date.now() < end) { const v = await get(); if (v) return v; await sleep(10); }
  return assert.fail("warunek nie spełniony w czasie");
}

interface Shim { stdout: string; stderr: string; code: number | null; ms: number }
function runShim(command: string, payload: unknown): Promise<Shim> {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const child = spawn("/bin/sh", ["-c", command], { env: { ...process.env }, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "", stderr = "";
    child.stdout.on("data", (c: Buffer) => { stdout += c; });
    child.stderr.on("data", (c: Buffer) => { stderr += c; });
    const timer = setTimeout(() => child.kill("SIGKILL"), CODEX_WAIT_TIMEOUT * 1000);
    child.on("error", reject);
    child.on("close", (code) => { clearTimeout(timer); resolve({ stdout, stderr, code, ms: Date.now() - started }); });
    child.stdin.end(JSON.stringify(payload));
  });
}

/** Wejście w „czeka” (karta albo dialog) w magazynie sesji: to wyzwala kartę, dźwięk widgetu i baner. */
interface Waits { blocked: number; waiting: number; pending: number }

async function rig(t: T, opts: { codexGraceMs?: number; codexHoldMs?: number; reviewer?: string | null } = {}) {
  const dir = await mkdtemp(join(tmpdir(), "mc-cx-auto-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  // Plik sesji Codexa: `turn_context` niesie `approvals_reviewer` (null = pole nieobecne, jak w starszych zapisach).
  const day = join(dir, "sessions", "2026", "11", "21");
  await mkdir(day, { recursive: true });
  const transcript = join(day, `rollout-2026-11-21T08-45-56-${SID}.jsonl`);
  const ctx: Record<string, unknown> = { turn_id: HOOK.allow.turn_id, cwd: HOOK.allow.cwd, approval_policy: "on-request", model: "gpt-5.1-codex" };
  if (opts.reviewer !== null) ctx.approvals_reviewer = opts.reviewer ?? "user";
  await writeFile(transcript, [
    { timestamp: new Date().toISOString(), type: "session_meta", payload: { id: SID, cwd: HOOK.allow.cwd } },
    { timestamp: new Date().toISOString(), type: "turn_context", payload: ctx },
  ].map((l) => JSON.stringify(l)).join("\n") + "\n");
  const f = baseFixture("codex-zgoda-auto", { now: Date.now() });
  let port = 0;
  const startServer = (async (_p, hooks, options) => {
    const server = await startDockServer(0, hooks, { ...options, peerGuard: PeerGuard.fixed("human"),
      ...(opts.codexGraceMs !== undefined ? { codexGraceMs: opts.codexGraceMs } : {}),
      ...(opts.codexHoldMs !== undefined ? { codexHoldMs: opts.codexHoldMs } : {}) });
    port = server.port;
    return server;
  }) as DockCoreDeps["startServer"];
  const sessions = new SessionStore();
  const waits: Waits = { blocked: 0, waiting: 0, pending: 0 };
  let last = { phase: "", pending: 0 };
  sessions.onChange((state) => {
    const rec = state.sessions[SID];
    if (!rec) return;
    if (rec.phase !== last.phase && rec.phase === "blocked") waits.blocked++;
    if (rec.phase !== last.phase && rec.phase === "waiting") waits.waiting++;
    if (rec.pending.length > last.pending) waits.pending++;
    last = { phase: rec.phase, pending: rec.pending.length };
  });
  const { core } = await coreFromFixture(f, { startServer, claudeBin: null, sessions, codexDir: dir });
  t.after(() => core.stop());
  const url = (p: string) => `http://127.0.0.1:${port}${p}`;
  const post = async (p: string, body: unknown) => {
    const r = await fetch(url(p), { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  const row = async () => ((await (await fetch(url("/api/agents?monitor=1"))).json()) as any).agents.find((a: any) => a.id === ROW) ?? null;
  let cards = 0;
  const widget = async () => {
    // Aplikacja z widgetem: odczyt listy jak `AgentsPoller`; każda widziana karta zgody się liczy.
    const read = () => fetch(url("/api/agents?monitor=1")).then((r) => r.json()).then((j: any) => {
      if (j.agents.some((a: any) => a.id === ROW && a.permission)) cards++;
    }).catch(() => undefined);
    await read();
    const timer = setInterval(read, 50);
    t.after(() => clearInterval(timer));
  };
  const dir0 = await mkdtemp(join(tmpdir(), "mc-cx-auto-l-"));
  t.after(() => rm(dir0, { recursive: true, force: true }));
  const launcher = join(dir0, "dock-hook.sh");
  await writeFile(launcher, launcherScript(process.execPath, SHIM!), { mode: LAUNCHER_MODE });
  const command = () => (codexGroups(port, launcher).find(([event]) => event === "PermissionRequest")![1].hooks[0] as { command: string }).command;
  /** Zdarzenie sesji Codexa przez trasę obserwacji (jak shim `--observe --agent codex`). */
  const observe = (body: Record<string, unknown>) =>
    post("/hook/observe", { session_id: SID, cwd: HOOK.allow.cwd, transcript_path: transcript, mc_agent: "codex", ...body });
  /** Sesja znana usłudze (SessionStart z haka) i plik sesji przeczytany przez monitor. */
  const start = async () => {
    assert.equal((await observe({ hook_event_name: "SessionStart", source: "startup" })).status, 200);
    await until(() => sessions.state.sessions[SID]?.codexReviewer !== undefined || opts.reviewer === null, 4000);
    if (opts.reviewer === null) await sleep(1200);
  };
  return { core, port: () => port, post, row, widget, observe, start, command, sessions, waits, cards: () => cards };
}

test("Codex z automatycznym recenzentem (plik sesji: approvals_reviewer auto_review): żadnej karty, stanu „czeka”, dźwięku ani banera; hak dostaje od razu brak decyzji", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t, { reviewer: "auto_review", codexGraceMs: 3000 });
  await r.widget();
  await r.start();
  assert.equal(r.sessions.state.sessions[SID]?.codexReviewer, "auto");
  for (const hook of [HOOK.allow, HOOK.deny, HOOK.none]) {
    const out = await runShim(r.command(), hook);
    assert.equal(out.stdout, "", "modularOS niczego nie zatwierdza: Codex prowadzi swoją drogę (recenzent)");
    assert.equal(out.code, 0);
    assert.ok(out.ms < 2500, `hak bez czekania na kartę: ${out.ms} ms (karencja 3000 ms)`);
  }
  await sleep(3300);
  assert.deepEqual(r.waits, { blocked: 0, waiting: 0, pending: 0 });
  assert.equal(r.cards(), 0);
  const row = await r.row();
  assert.equal(row?.permission, undefined);
  assert.notEqual(row?.group, "needs");
});

test("prośba Codexa bez znaku recenzenta, w karencji wykonanie narzędzia albo koniec tury: zero kart i stanu „czeka”; kilka próśb pod rząd nie zostawia wiszącej karty", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t, { reviewer: null, codexGraceMs: 1500 });
  await r.widget();
  await r.start();
  assert.equal(r.sessions.state.sessions[SID]?.codexReviewer ?? null, null);
  // Jedna prośba: w karencji Codex wykonuje TO wywołanie (PostToolUse z tym samym tool_use_id). Codex 0.171.0 nie daje
  // id w PermissionRequest (wzorzec); prośba z id to przypadek, w którym da — bez id zamyka ją tylko koniec tury.
  for (const [hook, end] of [
    [{ ...HOOK.allow, tool_use_id: "call_1" }, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "call_1" }],
    [{ ...HOOK.deny, tool_use_id: "call_2" }, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "call_2" }],
    [HOOK.none, { hook_event_name: "Stop" }],
    [{ ...HOOK.allow, tool_input: { command: "touch cx3-again.txt" } }, { hook_event_name: "Interrupt" }],
  ] as [Stdin, Record<string, unknown>][]) {
    const hook$ = runShim(r.command(), hook);
    await sleep(400);
    assert.equal((await r.observe(end)).status, 200);
    const out = await hook$;
    assert.equal(out.stdout, "", "brak decyzji: nic za człowieka");
    assert.ok(out.ms < 1500, `${out.ms} ms`);
  }
  // Kilka próśb naraz (różne polecenia), wszystkie rozstrzygnięte przez Codexa w karencji.
  const many = [1, 2, 3].map((i) => runShim(r.command(), { ...HOOK.allow, tool_input: { command: `touch many-${i}.txt` } }));
  await sleep(400);
  assert.equal((await r.observe({ hook_event_name: "Stop" })).status, 200);
  for (const out of await Promise.all(many)) assert.equal(out.stdout, "");
  await sleep(1800);
  assert.deepEqual(r.waits, { blocked: 0, waiting: 0, pending: 0 });
  assert.equal(r.cards(), 0);
  assert.equal((await r.row())?.permission, undefined);
});

test("równoległe wywołania Codexa: wykonanie innego Bash w karencji nie ukrywa karty czekającej prośby (id różne albo brak id po którejś stronie)", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t, { reviewer: null, codexGraceMs: 800 });
  await r.widget();
  await r.start();
  // [prośba A, PostToolUse innego wywołania B w karencji]: A dalej czeka na człowieka, więc karta po karencji.
  const cases: [Stdin, Record<string, unknown>][] = [
    [{ ...HOOK.allow, tool_use_id: "call_A" }, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "call_B" }],
    [{ ...HOOK.deny, tool_input: { command: "touch cx3-A2.txt" } }, { hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "call_B2" }],
    [{ ...HOOK.none, tool_use_id: "call_A3", tool_input: { command: "touch cx3-A3.txt" } }, { hook_event_name: "PostToolUse", tool_name: "Bash" }],
  ];
  let pending = 0;
  for (const [hook, other] of cases) {
    const sent = Date.now();
    const hook$ = runShim(r.command(), hook);
    await sleep(300);
    assert.equal((await r.observe(other)).status, 200);
    const card = await until(async () => { const a = await r.row(); return a?.permission?.command === hook.tool_input.command ? a : null; });
    assert.ok(Date.now() - sent >= 700, "karta po karencji, nie wcześniej");
    assert.equal(r.waits.pending, ++pending, "prośba A w stanie „czeka”");
    await r.post("/api/permission", { id: ROW, allow: false, requestId: card.permission.requestId });
    assert.equal(JSON.parse((await hook$).stdout).hookSpecificOutput.decision.behavior, "deny", "odpowiedź z karty, nie `{}` z karencji");
  }
});

test("prawdziwe pytanie Codexa (recenzent: człowiek albo nieznany): karta i stan „czeka” dopiero po karencji, Allow i Deny z widgetu jak dotąd", { skip: NO_SHIM }, async (t) => {
  for (const reviewer of ["user", null] as const) {
    const r = await rig(t, { reviewer, codexGraceMs: 800 });
    await r.widget();
    await r.start();
    const sent = Date.now();
    const hook$ = runShim(r.command(), HOOK.allow);
    const card = await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
    const shownAfter = Date.now() - sent;
    assert.ok(shownAfter >= 700, `karta nie przed karencją: ${shownAfter} ms`);
    assert.ok(shownAfter < 3000, `karta najpóźniej po karencji: ${shownAfter} ms`);
    assert.equal(card.permission.command, HOOK.allow.tool_input.command);
    assert.equal(r.waits.pending, 1);
    const clicked = await r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId });
    assert.deepEqual(clicked, { status: 200, body: { ok: true, via: "decision", allow: true } });
    assert.equal((await hook$).stdout, JSON.stringify(OUT.allow));
    // Deny tak samo.
    const deny$ = runShim(r.command(), HOOK.deny);
    const next = await until(async () => { const a = await r.row(); return a?.permission && a.permission.requestId !== card.permission.requestId ? a : null; });
    await r.post("/api/permission", { id: ROW, allow: false, requestId: next.permission.requestId });
    assert.equal(JSON.parse((await deny$).stdout).hookSpecificOutput.decision.behavior, "deny");
  }
});

test("prośba Codexa bez widza: stan „czeka w Codexie” dopiero po karencji, a z automatycznym recenzentem wcale", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t, { reviewer: null, codexGraceMs: 600 });
  await r.start();
  const out = await runShim(r.command(), HOOK.none);
  assert.equal(out.stdout, "");
  await sleep(200);
  assert.equal(r.waits.waiting, 0, "nie w karencji");
  await until(() => r.waits.waiting === 1, 3000);
  // Ta sama prośba w sesji z automatycznym recenzentem: stan „czeka” nie powstaje.
  const auto = await rig(t, { reviewer: "auto_review", codexGraceMs: 600 });
  await auto.start();
  assert.equal((await runShim(auto.command(), HOOK.none)).stdout, "");
  await sleep(1000);
  assert.deepEqual(auto.waits, { blocked: 0, waiting: 0, pending: 0 });
});

test("Claude Code: karta zgody od razu, bez karencji Codexa", async (t) => {
  const r = await rig(t, { codexGraceMs: 5000 });
  const claudeSid = "5b1d1a7e-0000-4000-8000-00000000c1a0";
  const ctl = new AbortController();
  t.after(() => ctl.abort());
  const sent = Date.now();
  void fetch(`http://127.0.0.1:${r.port()}/hook/decide`, { method: "POST", headers: JSON_HEADERS, signal: ctl.signal,
    body: JSON.stringify({ session_id: claudeSid, hook_event_name: "PermissionRequest", cwd: "/tmp/x", tool_name: "Bash",
      tool_input: { command: "npm test" }, permission_mode: "default" }) }).catch(() => undefined);
  await until(() => (r.sessions.state.sessions[claudeSid]?.pending.length ?? 0) > 0, 3000);
  assert.ok(Date.now() - sent < 1500, `${Date.now() - sent} ms`);
  assert.equal(r.sessions.state.sessions[claudeSid]?.phase, "blocked");
});
