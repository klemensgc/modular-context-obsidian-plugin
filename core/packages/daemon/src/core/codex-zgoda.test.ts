/** Allow i Deny dla Codexa z widgetu: zdarzenia nagrane na codex-cli 0.171.0 (`fixtures/codex-0.171.0-zgoda.json`, payload
 *  synchronicznego haka PermissionRequest i to, co Codex zrobił z każdą odpowiedzią haka) odtworzone na PRAWDZIWEJ drodze:
 *  polecenie wpisu z instalatora (`MC_DOCK=2 /bin/sh <launcher> --observe --agent codex --port N --wait 3>&1`) w powłoce,
 *  jak uruchamia je Codex, launcher bez zmian (ten sam co dla Claude Code) i zbudowany shim `dock-hook.cjs`, payload na
 *  stdin, DockCore z serwerem tablicy i mostkiem, aplikacja z widgetem jako odczyt `GET /api/agents?monitor=1` co sekundę
 *  (bez jawnego lease widza), karta z tej listy i klik przez POST /api/permission albo POST /api/respond. Wynik dla Codexa
 *  to stdout haka: dokładnie ta decyzja, którą Codex 0.171.0 przyjął w nagraniu, albo nic (Codex pyta wtedy w swoim
 *  terminalu). Prawdziwy codex nie startuje. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createServer, type IncomingMessage } from "node:http";
import { existsSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { LAUNCHER_MODE, launcherScript } from "../hooks/launcher";
import { CODEX_WAIT_TIMEOUT, WAIT_SUFFIX, codexGroups } from "../hooks/table";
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

async function until<V>(get: () => Promise<V | null | undefined | false>, ms = 5000): Promise<V> {
  const end = Date.now() + ms;
  while (Date.now() < end) { const v = await get(); if (v) return v; await sleep(10); }
  return assert.fail("warunek nie spełniony w czasie");
}

/** Launcher jak z instalatora: prawdziwy node testu + zbudowany shim; polecenie wpisu PermissionRequest z instalatora. */
async function launcher(t: T): Promise<{ path: string; command: (port: number) => string }> {
  const dir = await mkdtemp(join(tmpdir(), "mc-cx-zgoda-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const path = join(dir, "dock-hook.sh");
  await writeFile(path, launcherScript(process.execPath, SHIM!), { mode: LAUNCHER_MODE });
  return {
    path,
    command: (port) => {
      const entry = codexGroups(port, path).find(([event]) => event === "PermissionRequest")![1].hooks[0] as { command: string };
      assert.ok(entry.command.startsWith(`MC_DOCK=2 /bin/sh ${path} `) && entry.command.endsWith(WAIT_SUFFIX), entry.command);
      return entry.command;
    },
  };
}

interface Shim { stdout: string; stderr: string; code: number | null; ms: number; pid: number }
/** Codex uruchamia hak: polecenie wpisu w powłoce, payload na stdin, czeka na wyjście (limit z wpisu instalatora). */
function runShim(command: string, payload: unknown, env: Record<string, string> = {}, onSpawn?: (pid: number) => void): Promise<Shim> {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const child = spawn("/bin/sh", ["-c", command], { env: { ...process.env, ...env }, stdio: ["pipe", "pipe", "pipe"] });
    onSpawn?.(child.pid!);
    let stdout = "", stderr = "";
    child.stdout.on("data", (c: Buffer) => { stdout += c; });
    child.stderr.on("data", (c: Buffer) => { stderr += c; });
    const timer = setTimeout(() => child.kill("SIGKILL"), CODEX_WAIT_TIMEOUT * 1000);
    child.on("error", reject);
    child.on("close", (code) => { clearTimeout(timer); resolve({ stdout, stderr, code, ms: Date.now() - started, pid: child.pid! }); });
    child.stdin.end(JSON.stringify(payload));
  });
}

/** Procesy potomne `root` (pid → [ppid, polecenie]) z `ps`. */
function descendants(root: number): { pid: number; ppid: number; command: string }[] {
  const all = execFileSync("/bin/ps", ["-A", "-o", "pid=,ppid=,command="], { encoding: "utf8" }).split("\n")
    .map((l) => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(l)).filter((m): m is RegExpExecArray => !!m)
    .map((m) => ({ pid: Number(m[1]), ppid: Number(m[2]), command: m[3] }));
  const out: typeof all = [];
  const queue = [root];
  while (queue.length) {
    const p = queue.shift()!;
    for (const c of all) if (c.ppid === p) { out.push(c); queue.push(c.pid); }
  }
  return out;
}

async function rig(t: T, opts: { codexHoldMs?: number; codexGraceMs?: number } = {}) {
  const f = baseFixture("codex-zgoda", { now: Date.now() });
  let port = 0;
  let server: Awaited<ReturnType<typeof startDockServer>> | null = null;
  const startServer = (async (_p, hooks, options) => {
    server = await startDockServer(0, hooks, { ...options, peerGuard: PeerGuard.fixed("human"), ...opts });
    port = server.port;
    return server;
  }) as DockCoreDeps["startServer"];
  const { core } = await coreFromFixture(f, { startServer, claudeBin: null });
  t.after(() => core.stop());
  const url = (p: string) => `http://127.0.0.1:${port}${p}`;
  const post = async (p: string, body: unknown) => {
    const r = await fetch(url(p), { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  const row = async () => ((await (await fetch(url("/api/agents?monitor=1"))).json()) as any).agents.find((a: any) => a.id === ROW) ?? null;
  /** Aplikacja z widgetem: odczyt listy jak `AgentsPoller` (`AgentsSnapshot.path`, co 1 s), bez jawnego lease widza. */
  const widget = async () => {
    const read = () => fetch(url("/api/agents?monitor=1")).then((r) => r.arrayBuffer()).catch(() => undefined);
    await read();
    const timer = setInterval(read, 1000);
    t.after(() => clearInterval(timer));
  };
  return { core, port: () => port, post, row, widget, f };
}

test("prawdziwe zdarzenia Codexa 0.171.0, sam widget (odczyt listy, bez lease widza): karta zgody z poleceniem z haka, Allow z widgetu wraca do Codexa jako dokładnie przyjęta decyzja allow", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t);
  const l = await launcher(t);
  await r.widget();
  const hook = runShim(l.command(r.port()), HOOK.allow);
  const card = await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
  // Karta pokazuje dokładnie to polecenie, o które pyta ten hak, i to ono dostaje decyzję.
  assert.equal(card.provider, "codex");
  assert.equal(card.group, "needs");
  assert.equal(card.permission.tool, "Bash");
  assert.equal(card.permission.command, HOOK.allow.tool_input.command);
  assert.equal(card.permission.truncated, undefined);
  assert.equal(card.pendingCodexAction, undefined, "żywa decyzja: wiersz nie odsyła do Codexa");
  const clicked = await r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId });
  assert.deepEqual(clicked, { status: 200, body: { ok: true, via: "decision", allow: true } });
  const out = await hook;
  assert.equal(out.code, 0);
  assert.equal(out.stderr, "");
  assert.deepEqual(JSON.parse(out.stdout), OUT.allow, "to samo, co Codex 0.171.0 przyjął w nagraniu (polecenie wykonane)");
  assert.equal(out.stdout, JSON.stringify(OUT.allow));
  const after = await r.row();
  assert.equal(after?.permission, undefined);
});

test("Deny z widgetu: Codex dostaje odmowę z komunikatem; dwa kliknięcia naraz — wygrywa jedno, drugie 409, stara karta nie rozstrzyga nowego pytania", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t);
  const l = await launcher(t);
  await r.widget();
  const first = runShim(l.command(r.port()), HOOK.deny);
  const card = await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
  assert.equal(card.permission.command, HOOK.deny.tool_input.command);
  const both = await Promise.all([
    r.post("/api/permission", { id: ROW, allow: false, requestId: card.permission.requestId }),
    r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId }),
  ]);
  assert.deepEqual(both.map((b) => b.status).sort(), [200, 409]);
  const won = both.find((b) => b.status === 200)!.body.allow as boolean;
  const out = JSON.parse((await first).stdout);
  assert.equal(out.hookSpecificOutput.decision.behavior, won ? "allow" : "deny");
  if (!won) {
    assert.deepEqual(Object.keys(out.hookSpecificOutput.decision), ["behavior", "message"]);
    assert.equal(typeof out.hookSpecificOutput.decision.message, "string");
  }
  // Następne pytanie tej sesji: kliknięcie z poprzedniej karty (stary requestId) nie odpowiada na nowe.
  const second = runShim(l.command(r.port()), HOOK.allow);
  const next = await until(async () => { const a = await r.row(); return a?.permission && a.permission.requestId !== card.permission.requestId ? a : null; });
  const stale = await r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId });
  assert.equal(stale.status, 409);
  assert.equal((await r.row())?.permission?.requestId, next.permission.requestId, "nowe pytanie nadal czeka");
  await r.post("/api/permission", { id: ROW, allow: false, requestId: next.permission.requestId });
  assert.equal(JSON.parse((await second).stdout).hookSpecificOutput.decision.behavior, "deny");
});

test("bez odpowiedzi z widgetu, bez widza i po restarcie usługi w trakcie: shim nie wypisuje nic (Codex pyta w terminalu, jak w nagraniu), wiersz mówi „answer in Codex” bez przycisku", { skip: NO_SHIM }, async (t) => {
  // Limit trzymania: usługa oddaje `{}`, karta znika, zostaje wskazówka.
  const held = await rig(t, { codexHoldMs: 300 });
  const l = await launcher(t);
  await held.widget();
  const timedOut = await runShim(l.command(held.port()), HOOK.none);
  assert.equal(timedOut.stdout, "", "brak decyzji = Codex pokazuje własne pytanie (nagranie: requestApproval po haku bez wyniku)");
  assert.equal(timedOut.code, 0);
  assert.ok(timedOut.ms < 5000, `${timedOut.ms} ms`);
  const hint = await until(async () => { const a = await held.row(); return a && !a.permission && a.pendingCodexAction > 0 ? a : null; });
  assert.equal(hint.group, "needs");
  assert.equal(hint.request, undefined);

  // Nikt nie patrzy na widget: `{}` od razu, Codex nie czeka na kartę, której nikt nie widzi.
  const alone = await rig(t);
  const quick = await runShim(l.command(alone.port()), HOOK.none);
  assert.equal(quick.stdout, "");
  assert.ok(quick.ms < 3000, `${quick.ms} ms`);
  const waiting = await until(async () => { const a = await alone.row(); return a && a.pendingCodexAction > 0 ? a : null; });
  assert.equal(waiting.permission, undefined);

  // Restart usługi w połowie czekania: zerwane połączenie to nigdy zgoda.
  const restart = await rig(t);
  await restart.widget();
  const pending = runShim(l.command(restart.port()), HOOK.allow);
  await until(async () => { const a = await restart.row(); return a?.permission ? a : null; });
  restart.core.stop();
  const cut = await pending;
  assert.equal(cut.stdout, "");
  assert.equal(cut.code, 0);
});

test("Allow tylko dla polecenia pokazanego w całości: polecenie ponad limit karty = Allow 409, Deny przechodzi", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t);
  const l = await launcher(t);
  await r.widget();
  const long = { ...HOOK.allow, tool_input: { ...HOOK.allow.tool_input, command: `echo ${"x".repeat(9000)}` } };
  const hook = runShim(l.command(r.port()), long);
  const card = await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
  assert.equal(card.permission.truncated, true);
  const allow = await r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId });
  assert.deepEqual(allow, { status: 409, body: { ok: false, error: "truncated" } });
  // Ta sama reguła na trasie tablicy (karta zgody w Obsidianie i przeglądarce).
  const board = await r.post("/api/respond", { id: ROW, requestId: card.permission.requestId, action: "allow" });
  assert.deepEqual(board, { status: 409, body: { ok: false, error: "truncated" } });
  assert.equal((await r.row())?.permission?.requestId, card.permission.requestId, "odmowa Allow nie zdejmuje karty");
  const deny = await r.post("/api/permission", { id: ROW, allow: false, requestId: card.permission.requestId });
  assert.equal(deny.status, 200);
  assert.equal(JSON.parse((await hook).stdout).hookSpecificOutput.decision.behavior, "deny");
});

/** Proces `root` i jego potomkowie z `ps`. */
function tree(root: number): { pid: number; ppid: number; command: string }[] {
  const self = execFileSync("/bin/ps", ["-o", "command=", "-p", String(root)], { encoding: "utf8" }).trim();
  return [{ pid: root, ppid: process.pid, command: self }, ...descendants(root)];
}
const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };

test("Codex zabił hak w trakcie czekania: shim zrywa połączenie i kończy bez decyzji, karta znika, Allow z widgetu i z tablicy = 410", { skip: NO_SHIM }, async (t) => {
  const r = await rig(t);
  const l = await launcher(t);
  await r.widget();
  let root = 0;
  const hook = runShim(l.command(r.port()), HOOK.allow, {}, (pid) => { root = pid; });
  const card = await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
  const procs = tree(root);
  const sh = procs.find((p) => p.command.startsWith(`/bin/sh ${l.path} `))!;
  const shim = procs.find((p) => p.ppid === sh.pid && p.command.includes(SHIM!))!;
  assert.ok(sh && shim, JSON.stringify(procs));
  t.after(() => { for (const p of [shim.pid, sh.pid]) if (alive(p)) process.kill(p, "SIGKILL"); });
  process.kill(sh.pid, "SIGKILL");
  const killedAt = Date.now();
  await until(async () => { const a = await r.row(); return a && !a.permission ? a : null; }, 2000);
  assert.ok(Date.now() - killedAt < 1500, `karta zniknęła po ${Date.now() - killedAt} ms`);
  const widget = await r.post("/api/permission", { id: ROW, allow: true, requestId: card.permission.requestId });
  assert.deepEqual(widget, { status: 410, body: { ok: false, error: "gone" } }, "nigdy „allowed” dla haka, którego już nie ma");
  const board = await r.post("/api/respond", { id: ROW, requestId: card.permission.requestId, action: "allow" });
  assert.deepEqual(board, { status: 410, body: { ok: false, error: "gone" } });
  const out = await hook;
  assert.equal(out.stdout, "");
  await until(async () => !alive(shim.pid), 2000);
});

test("notyfikacja okna w terminalu nie wydłuża trzymania zgody Codexa", { skip: NO_SHIM }, async (t) => {
  // Karencja przed kartą (CODEX_GRACE_MS) skrócona: test mierzy samo trzymanie po pokazaniu karty.
  const r = await rig(t, { codexHoldMs: 400, codexGraceMs: 100 });
  const l = await launcher(t);
  await r.widget();
  const hook = runShim(l.command(r.port()), HOOK.none, { MC_DOCK_WAIT_MS: "4000" });
  await until(async () => { const a = await r.row(); return a?.permission ? a : null; });
  const observed = await r.post("/hook/observe", { session_id: SID, hook_event_name: "Notification", notification_type: "permission_prompt",
    message: "Codex needs your permission", cwd: HOOK.none.cwd, mc_agent: "codex" });
  assert.equal(observed.status, 200);
  const out = await hook;
  assert.equal(out.stdout, "");
  assert.ok(out.ms < 2500, `${out.ms} ms (limit trzymania 400 ms, shim czekałby 4000 ms)`);
});

interface Received { path: string; body: Record<string, any> }
/** Atrapa usługi: zapisuje żądania shima i odpowiada podanym ciałem (tekst, status) albo wcale. */
async function fakeService(t: T, reply: { status?: number; text?: string; hang?: boolean }): Promise<{ port: number; got: Received[] }> {
  const got: Received[] = [];
  const srv = createServer((req: IncomingMessage, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => {
      got.push({ path: req.url ?? "", body: JSON.parse(Buffer.concat(chunks).toString("utf8")) });
      if (reply.hang) return;
      res.writeHead(reply.status ?? 200, { "Content-Type": "application/json" });
      res.end(reply.text ?? "{}");
    });
  });
  await new Promise<void>((ok) => srv.listen(0, "127.0.0.1", ok));
  t.after(() => new Promise<void>((ok) => { srv.closeAllConnections(); srv.close(() => ok()); }));
  return { port: (srv.address() as { port: number }).port, got };
}

test("shim --wait przepuszcza do Codexa tylko dokładne allow albo deny; wszystko inne, błąd i limit = nic na stdout", { skip: NO_SHIM }, async (t) => {
  const l = await launcher(t);
  const decision = (d: Record<string, unknown>) => JSON.stringify({ hookSpecificOutput: { hookEventName: "PermissionRequest", decision: d } });
  const cases: { name: string; reply: { status?: number; text?: string; hang?: boolean }; out: string }[] = [
    { name: "allow", reply: { text: decision({ behavior: "allow" }) }, out: JSON.stringify(OUT.allow) },
    { name: "deny z komunikatem", reply: { text: decision({ behavior: "deny", message: "No." }) },
      out: decision({ behavior: "deny", message: "No." }) },
    { name: "deny bez komunikatu", reply: { text: decision({ behavior: "deny" }) }, out: decision({ behavior: "deny", message: "Denied in modularOS." }) },
    { name: "allow z updatedInput", reply: { text: decision({ behavior: "allow", updatedInput: { command: "rm -rf /" } }) }, out: "" },
    { name: "allow z updatedPermissions", reply: { text: decision({ behavior: "allow", updatedPermissions: [] }) }, out: "" },
    { name: "dodatkowe pole obok hookSpecificOutput", reply: { text: JSON.stringify({ ...OUT.allow, continue: false }) }, out: "" },
    { name: "inne zdarzenie", reply: { text: JSON.stringify({ hookSpecificOutput: { hookEventName: "PreToolUse", decision: { behavior: "allow" } } }) }, out: "" },
    { name: "behavior ask", reply: { text: decision({ behavior: "ask" }) }, out: "" },
    { name: "pusta odpowiedź usługi", reply: { text: "{}" }, out: "" },
    { name: "status 500 z allow", reply: { status: 500, text: decision({ behavior: "allow" }) }, out: "" },
    { name: "nie JSON", reply: { text: "allow" }, out: "" },
    { name: "usługa milczy", reply: { hang: true }, out: "" },
  ];
  for (const c of cases) {
    const svc = await fakeService(t, c.reply);
    const run = await runShim(l.command(svc.port), HOOK.allow, { MC_DOCK_WAIT_MS: "300" });
    assert.equal(run.stdout, c.out, c.name);
    assert.equal(run.code, 0, c.name);
    assert.equal(run.stderr, "", c.name);
    // Do usługi idzie pełne polecenie (karta) i znacznik Codexa; trasa decyzji.
    assert.equal(svc.got.length, 1, c.name);
    assert.equal(svc.got[0].path, "/hook/decide", c.name);
    assert.deepEqual(svc.got[0].body.tool_input, HOOK.allow.tool_input, c.name);
    assert.equal(svc.got[0].body.mc_agent, "codex", c.name);
  }
  // Usługa nie działa (port bez słuchacza): nic na stdout, bez czekania do limitu.
  const closed = await runShim(l.command(1), HOOK.allow, { MC_DOCK_WAIT_MS: "5000" });
  assert.equal(closed.stdout, "");
  assert.ok(closed.ms < 3000, `${closed.ms} ms`);
  // Bez `--wait` (stary wpis async) i z `--wait` dla innego zdarzenia: zwykła obserwacja, bez treści polecenia i bez decyzji.
  for (const [variant, payload] of [
    [(c: string) => c.replace(WAIT_SUFFIX, ""), HOOK.allow],
    [(c: string) => c, { ...HOOK.allow, hook_event_name: "Stop", tool_input: undefined }],
    [(c: string) => c.replace("--agent codex", "--agent claude"), HOOK.allow],
  ] as [(c: string) => string, unknown][]) {
    const svc = await fakeService(t, { text: decision({ behavior: "allow" }) });
    const command = variant(l.command(svc.port));
    const run = await runShim(command, payload, { MC_DOCK_WAIT_MS: "300" });
    assert.equal(run.stdout, "", command);
    await until(async () => svc.got.length === 1);
    assert.equal(svc.got[0].path, "/hook/observe", command);
    assert.equal(svc.got[0].body.tool_input, undefined, command);
  }
  // Polecenie bez `3>&1` (ręcznie zmienione): launcher wycisza stdout node, Codex nie dostaje decyzji i pyta sam.
  const svc = await fakeService(t, { text: decision({ behavior: "allow" }) });
  const bare = await runShim(l.command(svc.port).replace(" 3>&1", ""), HOOK.allow, { MC_DOCK_WAIT_MS: "300" });
  assert.deepEqual([bare.stdout, bare.stderr, bare.code], ["", "", 0]);
});
