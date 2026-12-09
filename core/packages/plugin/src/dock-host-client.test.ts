/** Krok 9: DockHostClient przeciw sztucznemu demonowi na gnieździe uniksowym (os.tmpdir()).
 *  Sprawdza hello (token, seed, pluginDir), push faktów (zmiana, heartbeat), polecenia, reset wysyłki
 *  przy rozłączeniu, backoff z jednym Notice — i gwarancję: stary token po reconnect nie da Entera. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { NdjsonDecoder, encodeFrame } from "@mc/daemon";
import type { HostTerminalFact } from "@mc/shared";
import { DockHostClient, MSG_NO_BOARD, startAndAwaitDaemon, type ClientHost, type ClientTimers } from "./dock-host-client";
import { PluginDockHost, type HostSessionLike, type HostTrackerLike, type HostViewLike } from "./dock-host";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function until<T>(check: () => T, ms = 3000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = check();
    if (v) return v;
    if (Date.now() > end) assert.fail("warunek nie spełniony w czasie");
    await sleep(5);
  }
}

/** Ręczne zegary klienta: czas i odpalanie timerów sterowane z testu. */
class ManualTimers implements ClientTimers {
  t = 0;
  private seq = 0;
  private items = new Map<number, { at: number; fn: () => void; every: number | null; ms: number }>();
  delays: number[] = [];
  setTimeout(fn: () => void, ms: number) { const id = ++this.seq; this.items.set(id, { at: this.t + ms, fn, every: null, ms }); this.delays.push(ms); return id; }
  clearTimeout(id: unknown) { this.items.delete(id as number); }
  setInterval(fn: () => void, ms: number) { const id = ++this.seq; this.items.set(id, { at: this.t + ms, fn, every: ms, ms }); return id; }
  clearInterval(id: unknown) { this.items.delete(id as number); }
  now() { return this.t; }
  advance(ms: number) {
    const end = this.t + ms;
    for (;;) {
      const due = [...this.items.entries()].filter(([, x]) => x.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      const [id, x] = due;
      this.t = Math.max(this.t, x.at);
      if (x.every) x.at += x.every; else this.items.delete(id);
      x.fn();
    }
    this.t = end;
  }
}

class Daemon {
  server: Server;
  conns: Socket[] = [];
  frames: any[] = [];
  constructor(readonly path: string) {
    this.server = createServer((s) => {
      this.conns.push(s);
      const d = new NdjsonDecoder((l) => {
        const f = JSON.parse(l);
        this.frames.push(f);
        if (f.t === "hello") s.write(encodeFrame({ t: "welcome", protocol: 1, daemonInstanceId: "dd", httpPort: 47999 }));
      }, () => undefined);
      s.on("data", (c: Buffer) => d.push(c));
      s.on("error", () => undefined);
    });
  }
  listen() { return new Promise<void>((r) => this.server.listen(this.path, () => r())); }
  close() { for (const c of this.conns) c.destroy(); return new Promise<void>((r) => this.server.close(() => r())); }
  cmd(conn: number, frame: Record<string, unknown>) { this.conns[conn].write(encodeFrame({ t: "cmd", ...frame } as never)); }
  async next(pred: (f: any) => boolean): Promise<any> {
    const f = await until(() => this.frames.find(pred));
    this.frames.splice(this.frames.indexOf(f), 1);
    return f;
  }
}

function paths() {
  const dir = mkdtempSync(join(tmpdir(), "mc-cl-"));
  writeFileSync(join(dir, "host.token"), "t".repeat(64) + "\n", { mode: 0o600 });
  return { dir, socket: join(dir, "h.sock"), token: join(dir, "host.token") };
}

/** Minimalny host z kontrolowanymi faktami. */
class StubHost implements ClientHost {
  readonly instanceId = "abc12345";
  readonly hello = { hostId: "obsidian:42:abc12345", app: "obsidian" as const, pid: 42, vaultPath: "/v", instanceId: "abc12345" };
  facts: HostTerminalFact[] = [];
  resets = 0;
  calls: string[] = [];
  terminals() { return this.facts; }
  terminal(id: string) { return this.facts.find((f) => f.termId === id) ?? null; }
  async readRecentLines() { return ["l1", "l2"]; }
  async typeText(req: { termId: string }) { this.calls.push(`type:${req.termId}`); return { ok: true as const, token: "tok-1" }; }
  async submit(termId: string, token: string) { this.calls.push(`submit:${termId}:${token}`); return { ok: true }; }
  release(termId: string, token: string) { this.calls.push(`release:${termId}:${token}`); }
  cancelPending() { this.calls.push("cancel"); }
  async focus() { return "focused" as const; }
  async openResume() { return { ok: false as const, status: 404 as const, error: "x" }; }
  async openAttach() { return { ok: false as const, status: 404 as const, error: "x" }; }
  resetSendState() { this.resets++; }
}

const fact = (n: number, over: Partial<HostTerminalFact> = {}): HostTerminalFact => ({
  termId: `obsidian:abc12345:1:${n}`, view: { index: 0, count: 1 }, slot: { termNo: n, index: 1, count: 1 }, ptyPid: 100 + n,
  stdinWritable: true, cwd: "/v", name: `t${n}`, nameLocked: false, skill: null, glyphSvg: "<svg/>", active: false,
  lastStdoutAt: 0, lastLine: "", tracker: null, boundSessionId: null, inputRev: 0, editorEmpty: true, sending: false, provider: "claude", ...over,
});

test("hello niesie token, seed i pluginDir; welcome → ready i httpPort", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  const client = new DockHostClient({ host, paths: p, pluginDir: "/v/.obsidian/plugins/mc", seed: () => ({ dockJudge: true }) });
  try {
    client.start();
    const h = await d.next((f) => f.t === "hello");
    assert.deepEqual(h, {
      t: "hello", protocol: 1, token: "t".repeat(64), hostId: "obsidian:42:abc12345", app: "obsidian", pid: 42, vaultPath: "/v",
      instanceId: "abc12345", keepalive: 1, pluginDir: "/v/.obsidian/plugins/mc", settingsSeed: { dockJudge: true },
    });
    await until(() => client.connected);
    assert.equal(client.httpPort, 47999);
    assert.deepEqual((await d.next((f) => f.t === "facts")).terminals, [], "natychmiastowa migawka po welcome");
  } finally { client.stop(); await d.close(); }
});

test("fakty: push przy zmianie (≥250 ms odstępu), heartbeat co 5 s bez zmian, wymuszony po poleceniu", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  const timers = new ManualTimers();
  const client = new DockHostClient({ host, paths: p, timers });
  try {
    client.start();
    await until(() => client.connected);
    const f0 = await d.next((f) => f.t === "facts");
    timers.advance(1000);
    await sleep(30);
    assert.equal(d.frames.filter((f) => f.t === "facts").length, 0, "bez zmian, przed heartbeatem — cisza");
    host.facts = [fact(1)];
    timers.advance(1000);
    const f1 = await d.next((f) => f.t === "facts");
    assert.equal(f1.seq, f0.seq + 1);
    assert.equal(f1.terminals[0].termId, "obsidian:abc12345:1:1");
    timers.advance(5000);
    const hb = await d.next((f) => f.t === "facts");
    assert.equal(hb.seq, f1.seq + 1, "heartbeat");
    // polecenie (nie lines) → wymuszony push, ale z odstępem 250 ms
    d.cmd(0, { reqId: "9", op: "focus", args: { termId: "obsidian:abc12345:1:1" } });
    await d.next((f) => f.t === "result" && f.reqId === "9");
    await sleep(30);
    timers.advance(250);
    const forced = await d.next((f) => f.t === "facts");
    assert.equal(forced.seq, hb.seq + 1);
  } finally { client.stop(); await d.close(); }
});

test("HOST-IDLE: ping demona → pong z tym samym n od razu, bez timerów klienta (stoją jak w Obsidianie w tle)", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  const timers = new ManualTimers();
  const client = new DockHostClient({ host, paths: p, timers });
  try {
    client.start();
    await until(() => client.connected);
    await d.next((f) => f.t === "facts");
    for (const n of [1, 2, 3]) {
      d.conns[0].write(encodeFrame({ t: "ping", n } as never));
      assert.deepEqual(await d.next((f) => f.t === "pong"), { t: "pong", n });
    }
    assert.equal(d.frames.filter((f) => f.t === "facts").length, 0, "bez zmiany faktów i przed heartbeatMs pong nie wysyła migawki");
    assert.equal(timers.t, 0, "zegar klienta nie ruszył");
  } finally { client.stop(); await d.close(); }
});

test("cmd: type/lines/focus → result; release i cancel bez odpowiedzi", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  const client = new DockHostClient({ host, paths: p });
  try {
    client.start();
    await until(() => client.connected);
    d.cmd(0, { reqId: "1", op: "type", args: { termId: "obsidian:abc12345:1:1", text: "x", mode: "nudge", inputRev: 0, ptyPid: 101 } });
    assert.deepEqual(await d.next((f) => f.t === "result" && f.reqId === "1"), { t: "result", reqId: "1", ok: true, value: { ok: true, token: "tok-1" } });
    d.cmd(0, { reqId: "2", op: "lines", args: { termId: "obsidian:abc12345:1:1", n: 3 } });
    assert.deepEqual((await d.next((f) => f.reqId === "2")).value, ["l1", "l2"]);
    d.cmd(0, { reqId: "3", op: "release", args: { termId: "obsidian:abc12345:1:1", token: "tok-1" } });
    d.cmd(0, { reqId: "4", op: "cancel", args: {} });
    d.cmd(0, { reqId: "5", op: "focus", args: { termId: "obsidian:abc12345:1:1" } });
    assert.equal((await d.next((f) => f.reqId === "5")).value, "focused");
    assert.equal(d.frames.some((f) => f.reqId === "3" || f.reqId === "4"), false);
    assert.deepEqual(host.calls, ["type:obsidian:abc12345:1:1", "release:obsidian:abc12345:1:1:tok-1", "cancel"]);
  } finally { client.stop(); await d.close(); }
});

test("regresja review: type/submit po terminie demona → cancelled bez wpisywania; przed terminem wykonane", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  let wall = 10_000;
  const client = new DockHostClient({ host, paths: p, wallNow: () => wall });
  try {
    client.start();
    await until(() => client.connected);
    const T = "obsidian:abc12345:1:1";
    // Renderer przycięty: komenda dociera, gdy do terminu zostało < 100 ms (margines).
    d.cmd(0, { reqId: "1", op: "type", args: { termId: T, text: "x", mode: "nudge", inputRev: 0, ptyPid: 101, deadline: wall + 50 } });
    assert.deepEqual((await d.next((f) => f.reqId === "1")).value, { ok: false, reason: "cancelled" });
    d.cmd(0, { reqId: "2", op: "submit", args: { termId: T, token: "tok-1", deadline: wall - 1 } });
    assert.deepEqual((await d.next((f) => f.reqId === "2")).value, { ok: false, reason: "cancelled" });
    assert.deepEqual(host.calls, [], "nic nie wpisane, zero Entera");
    wall = 20_000;
    d.cmd(0, { reqId: "3", op: "type", args: { termId: T, text: "x", mode: "nudge", inputRev: 0, ptyPid: 101, deadline: wall + 3000 } });
    assert.deepEqual((await d.next((f) => f.reqId === "3")).value, { ok: true, token: "tok-1" });
    d.cmd(0, { reqId: "4", op: "submit", args: { termId: T, token: "tok-1", deadline: wall + 2000 } });
    assert.deepEqual((await d.next((f) => f.reqId === "4")).value, { ok: true });
    assert.deepEqual(host.calls, [`type:${T}`, `submit:${T}:tok-1`]);
  } finally { client.stop(); await d.close(); }
});

test("zamknięcie przez demona → resetSendState, potem ponowne połączenie (backoff 1 s)", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const host = new StubHost();
  const timers = new ManualTimers();
  const client = new DockHostClient({ host, paths: p, timers });
  try {
    client.start();
    await until(() => client.connected);
    d.conns[0].destroy();
    await until(() => client.state === "backoff");
    assert.equal(host.resets, 1);
    assert.equal(timers.delays.at(-1), 1000);
    timers.advance(1000);
    await until(() => client.connected && d.conns.length === 2);
  } finally { client.stop(); await d.close(); }
});

test("backoff 1→2→4→8→16→30→30 s bez demona; Notice dokładnie raz na start()", async () => {
  const p = paths();
  const host = new StubHost();
  const timers = new ManualTimers();
  const notices: string[] = [];
  const client = new DockHostClient({ host, paths: { ...p, socket: join(p.dir, "brak.sock") }, timers, notice: (m) => notices.push(m) });
  client.start();
  const waits: number[] = [];
  for (let i = 0; i < 7; i++) {
    await until(() => client.state === "backoff");
    waits.push(timers.delays.at(-1)!);
    timers.advance(waits.at(-1)!);
  }
  client.stop();
  assert.deepEqual(waits, [1000, 2000, 4000, 8000, 16000, 30000, 30000]);
  assert.equal(notices.length, 1);
  // brak tokenu → też jeden Notice na kolejny start()
  const noToken = new DockHostClient({ host, paths: { socket: p.socket, token: join(p.dir, "nie-ma") }, timers, notice: (m) => notices.push(m) });
  noToken.start();
  await until(() => noToken.state === "backoff");
  timers.advance(1000);
  await until(() => noToken.state === "backoff");
  noToken.stop();
  assert.equal(notices.length, 2);
});

test("regresja review: nieudany health z UI nie zatrzymuje klienta — dołącza sam, gdy demon wstanie; stopOnFail zatrzymuje", async () => {
  const p = paths();
  const host = new StubHost();
  const timers = new ManualTimers();
  const notices: string[] = [];
  const client = new DockHostClient({ host, paths: p, timers, notice: (m) => notices.push(m) });
  let clock = 0;
  const opts = {
    health: async () => false, port: () => 47999, now: () => clock, sleep: async (ms: number) => { clock += ms; await sleep(5); },
    notice: (m: string) => notices.push(m),
  };
  assert.equal(await startAndAwaitDaemon(client, opts), false);
  await until(() => client.state === "backoff");
  assert.equal(notices.length, 1, "jeden Notice (klienta o braku demona), bez drugiego o tablicy");
  // Demon wstaje (np. launchd po ThrottleInterval): klient łączy się sam po backoffie.
  const d = new Daemon(p.socket);
  await d.listen();
  timers.advance(1000);
  await until(() => client.state === "ready");
  await d.next((f) => f.t === "hello");
  client.stop();
  await d.close();
  // Ścieżka przełącznika w ustawieniach (zapisuje dockServer=false): klient zatrzymany.
  const p2 = paths();
  const c2 = new DockHostClient({ host, paths: { ...p2, token: join(p2.dir, "nie-ma") }, timers: new ManualTimers(), notice: () => undefined });
  const shown: string[] = [];
  clock = 0;
  assert.equal(await startAndAwaitDaemon(c2, { ...opts, stopOnFail: true, notice: (m) => shown.push(m) }), false);
  assert.equal(c2.state, "idle");
  assert.deepEqual(shown, [], "klient już pokazał swój Notice");
  // Demon odpowiada na sockecie, ale nie na HTTP (port zajęty): Notice o tablicy.
  const p3 = paths();
  const d3 = new Daemon(p3.socket);
  await d3.listen();
  const c3 = new DockHostClient({ host, paths: p3, timers: new ManualTimers() });
  clock = 0;
  const shown3: string[] = [];
  assert.equal(await startAndAwaitDaemon(c3, { ...opts, notice: (m) => shown3.push(m) }), false);
  assert.deepEqual(shown3, [MSG_NO_BOARD]);
  assert.notEqual(c3.state, "idle");
  c3.stop();
  await d3.close();
});

// ── Gwarancja: stary token po reconnect nie daje Entera ─────────────────────

class Session implements HostSessionLike {
  name = "zsh"; destroyed = false; cwd = "/v"; skillName = null; glyph = "circle"; _lastStdoutAt = 0; _dockInputRevision = 0;
  claudeSessionId = null; _claudeLaunchAt = null; draft = ""; writes: string[] = [];
  process: { pid: number; stdin: { writable: boolean; write(d: string, cb?: (e?: Error | null) => void): boolean } };
  terminal = { buffer: { active: {
    baseY: 0, cursorY: 2,
    getLine: (i: number) => {
      const rows = ["output", "─────", `❯${this.draft ? " " + this.draft : ""}`, "─────"];
      return rows[i] === undefined ? undefined : { isWrapped: false, translateToString: () => rows[i] };
    },
  } } };
  constructor(public id: number) {
    const self = this;
    this.process = { pid: 700 + id, stdin: { writable: true, write(d, cb) { self.writes.push(d); if (d !== "\r") self.draft = d; cb?.(null); return true; } } };
  }
}

test("PluginDockHost: type na połączeniu A, zamknięcie A, połączenie B, submit starym tokenem → zero \\r", async () => {
  const p = paths();
  const d = new Daemon(p.socket);
  await d.listen();
  const s = new Session(1);
  const view: HostViewLike<Session> = {
    viewNo: 1, sessions: [s], activeSession: s, aiProvider: "claude", tracker: null,
    createSession: () => null, buildAgentCmd: () => "", switchTo: () => undefined,
  };
  const tracker: HostTrackerLike<Session> = { getTracked: () => undefined, getStatus: () => undefined, dismiss: () => undefined, readRecentLines: () => [] };
  const host = new PluginDockHost<Session, HostViewLike<Session>, string>({
    vaultPath: "/v", leaves: () => [{ leaf: "l", view }], ensureLeaf: async () => undefined, revealLeaf: () => undefined,
    tracker: () => tracker, glyph: () => "<svg/>", bringAppToFront: () => undefined, echoMs: 5, pid: 42, instanceId: "abc12345",
  });
  const client = new DockHostClient({ host, paths: p, backoffMs: [20] });
  try {
    client.start();
    await until(() => client.connected);
    const termId = "obsidian:abc12345:1:1";
    d.cmd(0, { reqId: "1", op: "type", args: { termId, text: "kontynuuj", mode: "nudge", inputRev: 0, ptyPid: 701 } });
    const typed = await d.next((f) => f.t === "result" && f.reqId === "1");
    assert.equal(typed.value.ok, true);
    const token = typed.value.token as string;
    assert.deepEqual(s.writes, ["kontynuuj"]);
    d.conns[0].destroy();
    await until(() => client.state !== "ready");
    await until(() => client.connected && d.conns.length === 2);
    d.cmd(1, { reqId: "2", op: "submit", args: { termId, token } });
    const sub = await d.next((f) => f.t === "result" && f.reqId === "2");
    assert.deepEqual(sub.value, { ok: false, reason: "changed" });
    assert.equal(s.writes.filter((w) => w === "\r").length, 0, "żaden Enter po rozłączeniu");
    assert.equal(s.draft, "kontynuuj", "tekst zostaje w edytorze");
  } finally { client.stop(); host.dispose(); await d.close(); }
});
