/** HOST-IDLE (14.11): keepalive host.sock i karencja rejestru po zerwaniu hosta.
 *  Obserwacja: host.reject code=idle co ~29 s, bo timery wtyczki Obsidiana w tle
 *  są duszone (heartbeat faktów co 5 s nie dochodzi). Tu: prawdziwe gniazdo uniksowe, ale zegar
 *  demona i rejestru fałszywy, a timery klienta stoją (przyduszony renderer) — pong idzie z obsługi
 *  danych gniazda. Kontrole zgodności wstecz: stary host bez keepalive dalej ma limit 15 s i zero pingów. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { createConnection, createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostTerminalFact } from "@mc/shared";
import { HostSocketServer } from "./host-socket";
import { HostRegistry } from "./hosts";
import { HOST_TIMING, encodeFrame, NdjsonDecoder, parseDaemonFrame, parseHostFrame } from "./host-wire";
import { DockHostClient, type ClientHost, type ClientTimers } from "./host-client";
import { ProcTable } from "./proc-table";
import { rmTemp } from "./testing/rm-temp";

const TOKEN = "a".repeat(64);
const PS = `    1     0 ??  Ss  10:00 /sbin/launchd\n${String(process.pid).padStart(5)}     1 ??  S   00:10 /opt/homebrew/bin/node test-host\n`;
const HOST_ID = `obsidian:${process.pid}:abc12345`;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function until<T>(check: () => T, ms = 3000, what = "warunek"): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = check();
    if (v) return v;
    if (Date.now() > end) assert.fail(`${what}: nie spełniony w ${ms} ms`);
    await sleep(2);
  }
}

/** Fałszywy zegar demona i rejestru: setTimeout/clearTimeout/now, odpalanie sterowane z testu. */
class FakeClock {
  t = 1_000_000;
  private seq = 0;
  private items = new Map<number, { at: number; fn: () => void; ms: number }>();
  /** Liczba zaplanowanych timerów per długość (ms) — ślad touch() i pingów. */
  planned = new Map<number, number>();
  setTimeout = (fn: () => void, ms: number): unknown => {
    const id = ++this.seq;
    this.items.set(id, { at: this.t + ms, fn, ms });
    this.planned.set(ms, (this.planned.get(ms) ?? 0) + 1);
    return id;
  };
  clearTimeout = (id: unknown): void => { this.items.delete(id as number); };
  now = (): number => this.t;
  count(ms: number): number { return this.planned.get(ms) ?? 0; }
  advance(ms: number): void {
    const end = this.t + ms;
    for (;;) {
      let due: [number, { at: number; fn: () => void }] | null = null;
      for (const e of this.items) if (e[1].at <= end && (!due || e[1].at < due[1].at)) due = e;
      if (!due) break;
      this.items.delete(due[0]);
      this.t = Math.max(this.t, due[1].at);
      due[1].fn();
    }
    this.t = end;
  }
}

/** Timery klienta, które nigdy same nie odpalają (Obsidian w tle). `tick()` odpala interwał ręcznie. */
class FrozenTimers implements ClientTimers {
  intervals: Array<() => void> = [];
  constructor(private readonly clock: () => number) {}
  setTimeout() { return 0; }
  clearTimeout() {}
  setInterval(fn: () => void) { this.intervals.push(fn); return this.intervals.length; }
  clearInterval(id: unknown) { this.intervals[(id as number) - 1] = () => undefined; }
  now() { return this.clock(); }
  tick() { for (const fn of [...this.intervals]) fn(); }
}

const fact = (id: number, over: Partial<HostTerminalFact> = {}): HostTerminalFact => ({
  termId: `obsidian:abc12345:1:${id}`, view: { index: 0, count: 1 }, slot: { termNo: id, index: 1, count: 1 }, ptyPid: 900 + id,
  stdinWritable: true, cwd: "/v", name: `t${id}`, nameLocked: false, skill: null, glyphSvg: "<svg/>", active: false, lastStdoutAt: 0,
  lastLine: "", tracker: null, boundSessionId: null, inputRev: 0, editorEmpty: true, sending: false, provider: "claude", ...over,
});

class StubHost implements ClientHost {
  readonly instanceId = "abc12345";
  readonly hello = { hostId: HOST_ID, app: "obsidian" as const, pid: process.pid, vaultPath: "/v", instanceId: "abc12345" };
  facts: HostTerminalFact[] = [fact(1), fact(2)];
  terminals() { return this.facts; }
  terminal(id: string) { return this.facts.find((f) => f.termId === id) ?? null; }
  async readRecentLines() { return []; }
  async typeText() { return { ok: false as const, reason: "gone" as const }; }
  async submit() { return { ok: false }; }
  release() {}
  cancelPending() {}
  async focus() { return "gone" as const; }
  async openResume() { return { ok: false as const, status: 404 as const, error: "x" }; }
  async openAttach() { return { ok: false as const, status: 404 as const, error: "x" }; }
  resetSendState() {}
}

interface Rig { srv: HostSocketServer; registry: HostRegistry; clock: FakeClock; dir: string; path: string; tokenPath: string; log: string[]; hellos: number; close(): Promise<void> }

async function rig(o: { graceMs?: number } = {}): Promise<Rig> {
  const dir = mkdtempSync(join(tmpdir(), "mc-ka-"));
  const path = join(dir, "h.sock");
  const tokenPath = join(dir, "host.token");
  writeFileSync(tokenPath, TOKEN + "\n", { mode: 0o600 });
  const clock = new FakeClock();
  const log: string[] = [];
  const logFn = (e: string, f?: Record<string, unknown>) => { log.push(`${e} ${JSON.stringify(f ?? {})}`); };
  const registry = new HostRegistry({ now: clock.now, log: logFn, graceMs: o.graceMs ?? 0, timers: clock });
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const r: Rig = {
    srv: null as unknown as HostSocketServer, registry, clock, dir, path, tokenPath, log, hellos: 0,
    close: async () => { await r.srv.close(); rmTemp(dir); },
  };
  r.srv = new HostSocketServer({
    path, token: Buffer.from(TOKEN), procTable: table, registry, daemonInstanceId: "d1", httpPort: () => 4321,
    log: logFn, onHello: () => { r.hellos++; }, timers: clock,
  });
  await r.srv.listen();
  return r;
}

/** Surowy host po gnieździe (bez DockHostClient): stary plugin albo host, który przestał odpowiadać. */
class Peer {
  socket: Socket;
  frames: any[] = [];
  closed = false;
  seq = 0;
  constructor(path: string, private readonly pong = false) {
    this.socket = createConnection(path);
    const d = new NdjsonDecoder((l) => {
      const f = JSON.parse(l);
      this.frames.push(f);
      if (this.pong && f.t === "ping") this.send({ t: "pong", n: f.n });
    }, () => undefined);
    this.socket.on("data", (c: Buffer) => d.push(c));
    this.socket.on("close", () => { this.closed = true; });
    this.socket.on("error", () => undefined);
  }
  send(f: unknown) { if (!this.socket.destroyed) this.socket.write(encodeFrame(f as never)); }
  hello(over: Record<string, unknown> = {}) {
    this.send({ t: "hello", protocol: 1, token: TOKEN, hostId: HOST_ID, app: "obsidian", pid: process.pid, vaultPath: "/v", instanceId: "abc12345", ...over });
  }
  facts(list: HostTerminalFact[]) { this.send({ t: "facts", seq: ++this.seq, terminals: list }); }
  welcome() { return until(() => this.frames.find((f) => f.t === "welcome"), 3000, "welcome"); }
  end() { this.socket.destroy(); }
}

const rowIds = (reg: HostRegistry) => reg.terminals().map((f) => `p:${f.view.index}:${f.slot.termNo}`);

test("ramki: ping (demon → host) i pong (host → demon) parsowane; zły kształt odpada", () => {
  assert.deepEqual(parseDaemonFrame('{"t":"ping","n":7}'), { t: "ping", n: 7 });
  assert.equal(parseDaemonFrame('{"t":"ping"}'), null);
  assert.deepEqual(parseHostFrame('{"t":"pong","n":7,"x":1}'), { t: "pong", n: 7 });
  assert.equal(parseHostFrame('{"t":"pong","n":"7"}'), null);
  assert.ok(HOST_TIMING.keepaliveIdleMs >= 2 * HOST_TIMING.idleMs && HOST_TIMING.pingMs * 5 < HOST_TIMING.keepaliveIdleMs, "zapas: ≥ 5 pingów na limit ciszy");
});

test("keepalive: nowy klient, timery pluginu stoją, 2 h fałszywego zegara demona → zero zerwań, jedno hello", { timeout: 60_000 }, async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  const host = new StubHost();
  const timers = new FrozenTimers(r.clock.now);
  const client = new DockHostClient({ host, paths: { socket: r.path, token: r.tokenPath }, timers });
  try {
    client.start();
    await until(() => client.connected, 3000, "ready");
    // Jedyna migawka faktów to ta wymuszona po welcome — potem timery klienta stoją.
    await until(() => r.registry.terminals().length === 2, 3000, "fakty po welcome");
    const touches = () => r.clock.count(HOST_TIMING.keepaliveIdleMs);
    const steps = (2 * 3600_000) / HOST_TIMING.pingMs;
    for (let i = 0; i < steps; i++) {
      const before = touches();
      r.clock.advance(HOST_TIMING.pingMs);
      await until(() => touches() > before, 2000, `pong ${i + 1}`);
    }
    assert.equal(r.log.filter((l) => l.startsWith("host.reject")).length, 0, "zero odrzuceń");
    assert.equal(r.log.filter((l) => l.startsWith("host.remove") || l.startsWith("host.linger")).length, 0);
    assert.equal(r.hellos, 1, "jedno połączenie przez 2 h");
    assert.equal(client.state, "ready");
    assert.deepEqual(r.registry.hosts().map((h) => [h.hostId, h.reconnecting ?? false]), [[HOST_ID, false]]);
    assert.deepEqual(rowIds(r.registry), ["p:0:1", "p:0:2"]);
    assert.ok(r.log.some((l) => l.startsWith("host.hello") && l.includes('"keepalive":1')), "hello z keepalive w logu");
  } finally { client.stop(); await r.close(); }
});

test("keepalive: ping napędza fakty — timery klienta stoją, zmiany lastLine i sending dochodzą przy następnym pingu, bez reconnectu", async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  const host = new StubHost();
  const timers = new FrozenTimers(r.clock.now);
  const client = new DockHostClient({ host, paths: { socket: r.path, token: r.tokenPath }, timers });
  try {
    client.start();
    await until(() => client.connected, 3000, "ready");
    await until(() => r.registry.terminals().length === 2, 3000, "fakty po welcome");
    host.facts = [fact(1, { lastLine: "świeże" }), fact(2)];
    r.clock.advance(HOST_TIMING.pingMs);
    await until(() => r.registry.terminals().find((f) => f.slot.termNo === 1)?.lastLine === "świeże", 2000, "zmiana faktów po pingu");
    host.facts = [fact(1, { lastLine: "jeszcze świeższe" }), fact(2, { sending: true })];
    r.clock.advance(HOST_TIMING.pingMs);
    await until(() => {
      const t = r.registry.terminals();
      return t.find((f) => f.slot.termNo === 1)?.lastLine === "jeszcze świeższe" && t.find((f) => f.slot.termNo === 2)?.sending === true;
    }, 2000, "druga zmiana po kolejnym pingu");
    assert.equal(r.hellos, 1, "bez reconnectu");
  } finally { client.stop(); await r.close(); }
});

test("keepalive: host przestał odpowiadać → error{idle} po 30 s (nie po 15 s), w logu keepalive=1", async () => {
  const r = await rig();
  try {
    const p = new Peer(r.path);
    p.hello({ keepalive: 1 });
    const w = await p.welcome();
    assert.equal(w.keepalive, 1);
    r.clock.advance(HOST_TIMING.keepaliveIdleMs - 1);
    await sleep(30);
    assert.equal(p.frames.some((f) => f.t === "error"), false, "przed 30 s bez rozłączenia");
    assert.ok(p.frames.filter((f) => f.t === "ping").length >= 5, "pingi co 5 s");
    r.clock.advance(1);
    await until(() => p.frames.find((f) => f.t === "error"), 2000, "error");
    assert.deepEqual(p.frames.find((f) => f.t === "error"), { t: "error", code: "idle" });
    assert.ok(r.log.some((l) => l.startsWith("host.reject") && l.includes('"code":"idle"') && l.includes('"keepalive":1')));
    p.end();
  } finally { await r.close(); }
});

test("zgodność wstecz: stary host bez keepalive — welcome bez pola, zero pingów, cisza → error{idle} dokładnie po 15 s", async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  try {
    const p = new Peer(r.path);
    p.hello();
    const w = await p.welcome();
    assert.deepEqual(w, { t: "welcome", protocol: 1, daemonInstanceId: "d1", httpPort: 4321 });
    r.clock.advance(HOST_TIMING.idleMs - 1);
    await sleep(30);
    assert.equal(p.frames.some((f) => f.t === "error" || f.t === "ping"), false, "przed 15 s: ani pingu, ani rozłączenia");
    r.clock.advance(1);
    await until(() => p.frames.find((f) => f.t === "error"), 2000, "error");
    assert.deepEqual(p.frames.find((f) => f.t === "error"), { t: "error", code: "idle" });
    p.end();
  } finally { await r.close(); }
});

test("zgodność wstecz: stary host z heartbeatem faktów co 5 s żyje 10 min fałszywego zegara", { timeout: 30_000 }, async () => {
  const r = await rig();
  try {
    const p = new Peer(r.path);
    p.hello();
    await p.welcome();
    for (let i = 0; i < 120; i++) {
      const before = r.clock.count(HOST_TIMING.idleMs);
      r.clock.advance(HOST_TIMING.heartbeatMs);
      p.facts([fact(1)]);
      await until(() => r.clock.count(HOST_TIMING.idleMs) > before, 2000, `heartbeat ${i + 1}`);
    }
    assert.equal(p.frames.some((f) => f.t === "error" || f.t === "ping"), false);
    assert.equal(r.hellos, 1);
    p.end();
  } finally { await r.close(); }
});

test("karencja: zerwanie + hello w 3 s → te same wiersze przez cały czas, `reconnecting` w przerwie, bez host.remove", async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  try {
    const a = new Peer(r.path, true);
    a.hello({ keepalive: 1 });
    await a.welcome();
    a.facts([fact(1), fact(2)]);
    await until(() => r.registry.terminals().length === 2, 2000, "fakty A");
    let changes = 0;
    const blinks: string[] = [];
    // Rejestr połyka wyjątki słuchaczy, więc złe migawki zbieramy i sprawdzamy na końcu.
    r.registry.onChange(() => { changes++; const ids = rowIds(r.registry).join(); if (ids !== "p:0:1,p:0:2") blinks.push(ids); });
    a.end();
    await until(() => r.registry.hosts()[0]?.reconnecting === true, 2000, "karencja");
    assert.deepEqual(rowIds(r.registry), ["p:0:1", "p:0:2"]);
    assert.ok(r.registry.terminals().every((f) => f.reconnecting === true));
    // Operacja na terminalu w karencji: nic nie zrobiono, nigdy fałszywy sukces.
    assert.deepEqual(await r.registry.typeText({ termId: fact(1).termId, text: "x", mode: "nudge", inputRev: 0, ptyPid: 901 }), { ok: false, reason: "gone" });
    r.clock.advance(3000);
    const b = new Peer(r.path, true);
    b.hello({ keepalive: 1 });
    await b.welcome();
    // Przed pierwszą ramką facts nowego połączenia: dalej migawka, ten sam slot.
    assert.deepEqual(rowIds(r.registry), ["p:0:1", "p:0:2"]);
    b.facts([fact(1), fact(2)]);
    await until(() => r.registry.terminals().every((f) => !f.reconnecting), 2000, "świeże fakty B");
    assert.deepEqual(rowIds(r.registry), ["p:0:1", "p:0:2"]);
    r.clock.advance(20_000);
    await sleep(20);
    assert.deepEqual(rowIds(r.registry), ["p:0:1", "p:0:2"], "po końcu karencji B dalej żyje");
    assert.equal(r.registry.hosts()[0].reconnecting, undefined);
    assert.equal(r.log.filter((l) => l.startsWith("host.remove")).length, 0, "bez host.remove");
    assert.ok(r.log.some((l) => l.startsWith("host.linger")));
    assert.ok(r.log.some((l) => l.startsWith("host.add") && l.includes('"resumed":1')));
    assert.ok(changes >= 2);
    assert.deepEqual(blinks, [], "żadna zmiana rejestru nie pokazała innych wierszy");
    b.end();
  } finally { await r.close(); }
});

test("karencja: zerwanie na 15 s → wiersze znikają po 10 s (host.remove), potem hello wraca na ten sam slot", async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  try {
    const a = new Peer(r.path, true);
    a.hello({ keepalive: 1 });
    await a.welcome();
    a.facts([fact(1)]);
    await until(() => r.registry.terminals().length === 1, 2000, "fakty A");
    a.end();
    await until(() => r.registry.hosts()[0]?.reconnecting === true, 2000, "karencja");
    r.clock.advance(HOST_TIMING.graceMs - 1);
    assert.deepEqual(rowIds(r.registry), ["p:0:1"], "tuż przed końcem karencji");
    r.clock.advance(1);
    assert.deepEqual(r.registry.terminals(), []);
    assert.equal(r.registry.size, 0);
    assert.equal(r.log.filter((l) => l.startsWith("host.remove")).length, 1);
    r.clock.advance(5000);
    const b = new Peer(r.path, true);
    b.hello({ keepalive: 1 });
    await b.welcome();
    assert.deepEqual(r.registry.terminals(), [], "po karencji nowe połączenie nie ma starych faktów");
    b.facts([fact(1)]);
    await until(() => r.registry.terminals().length === 1, 2000, "fakty B");
    assert.deepEqual(rowIds(r.registry), ["p:0:1"], "rezerwacja slotu: ten sam wiersz");
    b.end();
  } finally { await r.close(); }
});

test("karencja: przeładowanie pluginu (nowy hostId, ten sam pid) przejmuje slot od razu, bez starych faktów", async () => {
  const r = await rig({ graceMs: HOST_TIMING.graceMs });
  try {
    const a = new Peer(r.path, true);
    a.hello({ keepalive: 1 });
    await a.welcome();
    a.facts([fact(1)]);
    await until(() => r.registry.terminals().length === 1, 2000, "fakty A");
    a.end();
    await until(() => r.registry.hosts()[0]?.reconnecting === true, 2000, "karencja");
    const b = new Peer(r.path, true);
    b.hello({ keepalive: 1, hostId: `obsidian:${process.pid}:zzz99999`, instanceId: "zzz99999" });
    await b.welcome();
    assert.deepEqual(r.registry.hosts().map((h) => [h.hostId, h.slot, h.reconnecting ?? false]), [[`obsidian:${process.pid}:zzz99999`, 0, false]]);
    assert.deepEqual(r.registry.terminals(), []);
    b.end();
  } finally { await r.close(); }
});

/** Atrapa demona po stronie klienta: welcome (z keepalive albo bez), bez pingów. */
class SilentDaemon {
  server: Server;
  conns: Socket[] = [];
  constructor(readonly path: string, keepalive: boolean) {
    this.server = createServer((s) => {
      this.conns.push(s);
      const d = new NdjsonDecoder((l) => {
        const f = JSON.parse(l);
        if (f.t === "hello") s.write(encodeFrame({ t: "welcome", protocol: 1, daemonInstanceId: "dd", httpPort: 47999, ...(keepalive ? { keepalive: 1 } : {}) } as never));
      }, () => undefined);
      s.on("data", (c: Buffer) => d.push(c));
      s.on("error", () => undefined);
    });
  }
  listen() { return new Promise<void>((r) => this.server.listen(this.path, () => r())); }
  close() { for (const c of this.conns) c.destroy(); return new Promise<void>((r) => this.server.close(() => r())); }
}

test("klient: demon zapowiedział pingi i zamilkł → reconnect po 30 s regularnych ticków; spóźniony tick nie zrywa; stary demon nigdy", async () => {
  for (const keepalive of [true, false]) {
    const dir = mkdtempSync(join(tmpdir(), "mc-kc-"));
    const paths = { socket: join(dir, "h.sock"), token: join(dir, "host.token") };
    writeFileSync(paths.token, TOKEN + "\n", { mode: 0o600 });
    const d = new SilentDaemon(paths.socket, keepalive);
    await d.listen();
    let now = 0;
    const timers = new FrozenTimers(() => now);
    const client = new DockHostClient({ host: new StubHost(), paths, timers });
    try {
      client.start();
      await until(() => client.connected, 3000, "ready");
      // Renderer przyduszony: jeden tick po 40 s ciszy — nie zrywa (pingi mogły czekać w kolejce).
      now += 40_000;
      timers.tick();
      assert.equal(client.state, "ready", `${keepalive}: spóźniony tick nie zrywa`);
      // Regularne ticki co 1 s: cisza demona > 30 s → zamknięcie (tylko gdy demon zapowiedział pingi).
      for (let i = 0; i < 120 && client.state === "ready"; i++) { now += 1000; timers.tick(); }
      if (keepalive) assert.equal(client.state, "backoff", "reconnect po ciszy demona");
      else assert.equal(client.state, "ready", "stary demon (bez keepalive w welcome): jak dotąd");
    } finally { client.stop(); await d.close(); rmTemp(dir); }
  }
});
