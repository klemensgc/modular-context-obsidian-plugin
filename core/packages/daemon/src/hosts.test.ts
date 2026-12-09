/** Krok 9: RemoteHost za prawdziwym gniazdem (HostSocketServer) i HostRegistry (stride slotów,
 *  routing, parzystość z trybem embedded). Gniazda w os.tmpdir() — limit sun_path 104 B. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createConnection, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostHello, HostOpenResult, HostTerminalFact } from "@mc/shared";
import { HostSocketServer } from "./host-socket";
import { HostRegistry, RemoteHost, VIEW_STRIDE, SLOT_RESERVE_MS } from "./hosts";
import { encodeFrame, NdjsonDecoder, parseDaemonFrame } from "./host-wire";
import { DockHostClient } from "./host-client";
import { hostOsaRunner, packOsaArgs } from "./host-osa";
import { OSA_TIMEOUT_MS, osaArgs, SCRIPTS, TerminalApp } from "./terminal-app";
import { ProcTable } from "./proc-table";
import { FakeHost } from "./testing/fake-host";
import { coreFromFixture, matrix, scenarios } from "./testing/fixtures";
import { rmTemp } from "./testing/rm-temp";

const TOKEN = "a".repeat(64);
const PS = `    1     0 ??  Ss  10:00 /sbin/launchd\n${String(process.pid).padStart(5)}     1 ??  S   00:10 /opt/homebrew/bin/node test-host\n`;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function until(check: () => boolean, ms = 3000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

interface Rig { srv: HostSocketServer; registry: HostRegistry; path: string; log: string[]; hellos: number; close(): Promise<void> }

async function rig(o: { helloMs?: number; idleMs?: number; rpc?: Record<string, number> } = {}): Promise<Rig> {
  const dir = mkdtempSync(join(tmpdir(), "mc-h-"));
  const path = join(dir, "h.sock");
  const registry = new HostRegistry();
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const log: string[] = [];
  const r: Rig = {
    srv: null as unknown as HostSocketServer, registry, path, log, hellos: 0,
    close: async () => { await r.srv.close(); rmTemp(dir); },
  };
  r.srv = new HostSocketServer({
    path, token: Buffer.from(TOKEN), procTable: table, registry, daemonInstanceId: "d1", httpPort: () => 4321,
    log: (e, f) => log.push(`${e} ${JSON.stringify(f ?? {})}`), onHello: () => { r.hellos++; },
    timing: { helloMs: o.helloMs ?? 1000, idleMs: o.idleMs ?? 5000 }, rpcTimeouts: o.rpc as never,
  });
  await r.srv.listen();
  return r;
}

class Peer {
  socket: Socket;
  frames: any[] = [];
  closed = false;
  constructor(path: string) {
    this.socket = createConnection(path);
    const d = new NdjsonDecoder((l) => this.frames.push(JSON.parse(l)), () => undefined);
    this.socket.on("data", (c: Buffer) => d.push(c));
    this.socket.on("close", () => { this.closed = true; });
    this.socket.on("error", () => undefined);
  }
  send(f: unknown) { this.socket.write(encodeFrame(f as never)); }
  hello(over: Record<string, unknown> = {}) {
    this.send({ t: "hello", protocol: 1, token: TOKEN, hostId: "obsidian:1:abc12345", app: "obsidian", pid: process.pid, vaultPath: "/v", instanceId: "abc12345", ...over });
  }
  async next(pred: (f: any) => boolean, ms = 3000): Promise<any> {
    let hit: any;
    await until(() => (hit = this.frames.find(pred)) !== undefined, ms);
    this.frames.splice(this.frames.indexOf(hit), 1);
    return hit;
  }
  end() { this.socket.destroy(); }
}

const fact = (id: number, over: Partial<HostTerminalFact> = {}): HostTerminalFact => ({
  termId: `obsidian:abc12345:1:${id}`, view: { index: 0, count: 1 }, slot: { termNo: id, index: 1, count: 1 }, ptyPid: 900 + id,
  stdinWritable: true, cwd: "/v", name: `t${id}`, nameLocked: false, skill: null, glyphSvg: "<svg/>", active: false, lastStdoutAt: 0,
  lastLine: "", tracker: null, boundSessionId: null, inputRev: 0, editorEmpty: true, sending: false, provider: "claude", ...over,
});

async function ready(r: Rig, over: Record<string, unknown> = {}): Promise<{ peer: Peer; remote: RemoteHost }> {
  const hostId = (over.hostId as string | undefined) ?? "obsidian:1:abc12345";
  const peer = new Peer(r.path);
  peer.hello(over);
  await peer.next((f) => f.t === "welcome");
  await until(() => r.registry.hosts().some((h) => h.hostId === hostId));
  // Obie pule rejestru: sloty widoku i hosty bez terminali (`moduleone`, K0-04c).
  const entries = [...(r.registry as any).slots, ...(r.registry as any).appSlots].filter(Boolean);
  return { peer, remote: entries.find((e: any) => e.host.hello.hostId === hostId).host as RemoteHost };
}

test("handshake: welcome z protokołem, instancją demona i portem; fakty trafiają do rejestru", async () => {
  const r = await rig();
  try {
    const peer = new Peer(r.path);
    peer.hello();
    const w = await peer.next((f) => f.t === "welcome");
    assert.deepEqual(w, { t: "welcome", protocol: 1, daemonInstanceId: "d1", httpPort: 4321 });
    assert.equal(r.hellos, 1);
    peer.send({ t: "facts", seq: 1, terminals: [fact(1), { termId: "obsidian:obcy:1:1" }] });
    await until(() => r.registry.terminals().length === 1);
    const f = r.registry.terminals()[0];
    assert.equal(f.view.index, 0);
    assert.equal(f.wherePrefix, "Obsidian");
    // seq nie nowszy → ignorowany
    peer.send({ t: "facts", seq: 1, terminals: [] });
    await sleep(50);
    assert.equal(r.registry.terminals().length, 1);
    assert.ok(r.log.some((l) => l.startsWith("host.hello") && l.includes("/opt/homebrew/bin/node")), "exe peera w logu");
    peer.end();
    await until(() => r.registry.size === 0);
    assert.deepEqual(r.registry.terminals(), []);
  } finally { await r.close(); }
});

test("odrzucenia: zły token, protokół, pid spoza tabeli, zły kształt → ramka error i zamknięcie", async () => {
  const r = await rig();
  try {
    for (const [over, code] of [[{ token: "b".repeat(64) }, "token"], [{ protocol: 2 }, "protocol"], [{ pid: 2_000_000_000 }, "pid"],
      [{ instanceId: "ABC!" }, "hello"], [{ token: "short" }, "token"]] as const) {
      const peer = new Peer(r.path);
      peer.hello(over);
      assert.deepEqual(await peer.next((f) => f.t === "error"), { t: "error", code }, JSON.stringify(over));
      await until(() => peer.closed);
    }
    assert.equal(r.registry.size, 0);
  } finally { await r.close(); }
});

test("czas: brak hello → error{hello}; cisza ponad idle → error{idle}", async () => {
  const r = await rig({ helloMs: 80, idleMs: 200 });
  try {
    const silent = new Peer(r.path);
    assert.deepEqual(await silent.next((f) => f.t === "error"), { t: "error", code: "hello" });
    await until(() => silent.closed);
    const { peer } = await ready(r);
    assert.deepEqual(await peer.next((f) => f.t === "error", 2000), { t: "error", code: "idle" });
    await until(() => peer.closed && r.registry.size === 0);
  } finally { await r.close(); }
});

test("RPC: lines działa; timeout, ok:false i zły kształt → wartości awaryjne", async () => {
  const r = await rig({ rpc: { lines: 80, type: 80, submit: 80, focus: 80, resume: 80, attach: 80 } });
  try {
    const { peer, remote } = await ready(r);
    const p = remote.readRecentLines("obsidian:abc12345:1:1", 5);
    const cmd = await peer.next((f) => f.t === "cmd" && f.op === "lines");
    assert.deepEqual(cmd.args, { termId: "obsidian:abc12345:1:1", n: 5 });
    peer.send({ t: "result", reqId: cmd.reqId, ok: true, value: ["a", "b"] });
    assert.deepEqual(await p, ["a", "b"]);
    // timeouty (peer nie odpowiada)
    assert.deepEqual(await remote.readRecentLines("x", 1), []);
    assert.deepEqual(await remote.typeText({ termId: "x", text: "t", mode: "nudge", inputRev: 0, ptyPid: 1 }), { ok: false, reason: "cancelled" });
    assert.deepEqual(await remote.submit("x", "tok"), { ok: false, reason: "cancelled" });
    assert.equal(await remote.focus("x"), "gone");
    assert.deepEqual(await remote.openResume({ sessionId: "s", cwd: "/" }), { ok: false, status: 500, error: "Host terminali nie odpowiedział." });
    assert.deepEqual(await remote.openAttach({ sessionId: "s", shortId: "ab", name: "n" }), { ok: false, status: 500, error: "Host terminali nie odpowiedział." });
    // ok:false (wyjątek hosta) i zły kształt
    peer.frames.length = 0;
    const f1 = remote.focus("x");
    const c1 = await peer.next((f) => f.t === "cmd" && f.op === "focus");
    peer.send({ t: "result", reqId: c1.reqId, ok: false, error: "TypeError" });
    assert.equal(await f1, "gone");
    const s1 = remote.submit("x", "tok");
    const c2 = await peer.next((f) => f.t === "cmd" && f.op === "submit");
    peer.send({ t: "result", reqId: c2.reqId, ok: true, value: "yes" });
    assert.deepEqual(await s1, { ok: false, reason: "cancelled" });
    const t1 = remote.typeText({ termId: "x", text: "t", mode: "nudge", inputRev: 0, ptyPid: 1 });
    const c3 = await peer.next((f) => f.t === "cmd" && f.op === "type");
    peer.send({ t: "result", reqId: c3.reqId, ok: true, value: { ok: false, reason: "busy" } });
    assert.deepEqual(await t1, { ok: false, reason: "busy" }, "odmowa hosta jedzie w value");
    peer.end();
  } finally { await r.close(); }
});

test("rozłączenie w trakcie typeText → gone; fakty hosta znikają; RPC po rozłączeniu → gone od razu", async () => {
  const r = await rig();
  try {
    const { peer, remote } = await ready(r);
    peer.send({ t: "facts", seq: 1, terminals: [fact(1)] });
    await until(() => remote.terminals().length === 1);
    const t = remote.typeText({ termId: "obsidian:abc12345:1:1", text: "kontynuuj", mode: "nudge", inputRev: 0, ptyPid: 901 });
    await peer.next((f) => f.t === "cmd" && f.op === "type");
    peer.end();
    assert.deepEqual(await t, { ok: false, reason: "gone" });
    assert.deepEqual(remote.terminals(), []);
    assert.equal(remote.alive, false);
    assert.deepEqual(await remote.submit("obsidian:abc12345:1:1", "tok"), { ok: false, reason: "gone" });
  } finally { await r.close(); }
});

test("spóźniony sukces type po timeoucie → natychmiastowy release z tym tokenem", async () => {
  const r = await rig({ rpc: { type: 60 } });
  try {
    const { peer, remote } = await ready(r);
    const t = remote.typeText({ termId: "obsidian:abc12345:1:1", text: "x", mode: "nudge", inputRev: 0, ptyPid: 901 });
    const cmd = await peer.next((f) => f.t === "cmd" && f.op === "type");
    assert.deepEqual(await t, { ok: false, reason: "cancelled" });
    peer.send({ t: "result", reqId: cmd.reqId, ok: true, value: { ok: true, token: "late-1" } });
    const rel = await peer.next((f) => f.t === "cmd" && f.op === "release");
    assert.deepEqual(rel.args, { termId: "obsidian:abc12345:1:1", token: "late-1" });
    peer.end();
  } finally { await r.close(); }
});

test("regresja review: type/submit niosą termin = zegar demona + limit RPC (lines/focus bez terminu)", async () => {
  const sent: any[] = [];
  const remote = new RemoteHost({
    hello: { hostId: "obsidian:1:abc12345", app: "obsidian", pid: 1, vaultPath: "/v", instanceId: "abc12345" },
    send: (f) => { sent.push(f); return true; }, now: () => 50_000, timeouts: { type: 30, submit: 20, lines: 10, focus: 10 },
  });
  await remote.typeText({ termId: "obsidian:abc12345:1:1", text: "x", mode: "nudge", inputRev: 0, ptyPid: 901 });
  await remote.submit("obsidian:abc12345:1:1", "tok");
  await remote.readRecentLines("obsidian:abc12345:1:1", 3);
  await remote.focus("obsidian:abc12345:1:1");
  assert.deepEqual(sent.map((f) => [f.op, f.args.deadline]), [["type", 50_030], ["submit", 50_020], ["lines", undefined], ["focus", undefined]]);
  remote.disconnect();
});

test("cancelPending → ramka cancel i oczekujące type kończą się cancelled", async () => {
  const r = await rig();
  try {
    const { peer, remote } = await ready(r);
    const t = remote.typeText({ termId: "obsidian:abc12345:1:1", text: "x", mode: "nudge", inputRev: 0, ptyPid: 901 });
    await peer.next((f) => f.t === "cmd" && f.op === "type");
    remote.cancelPending();
    assert.deepEqual(await t, { ok: false, reason: "cancelled" });
    assert.deepEqual((await peer.next((f) => f.t === "cmd" && f.op === "cancel")).args, {});
    peer.end();
  } finally { await r.close(); }
});

test("ten sam hostId drugi raz → stare połączenie dostaje error{replaced}, nowe zostaje w tym samym slocie", async () => {
  const r = await rig();
  try {
    const a = await ready(r);
    const b = new Peer(r.path);
    b.hello();
    await b.next((f) => f.t === "welcome");
    assert.deepEqual(await a.peer.next((f) => f.t === "error"), { t: "error", code: "replaced" });
    await until(() => a.peer.closed);
    await sleep(30);
    assert.equal(r.registry.size, 1);
    assert.equal(r.registry.hosts()[0].slot, 0);
    b.end();
  } finally { await r.close(); }
});

// ── HostRegistry ────────────────────────────────────────────────────────────

function named(host: FakeHost, hostId: string, app: HostHello["app"] = "obsidian", pid?: number): FakeHost {
  // Domyślnie pid z hostId (obsidian:<pid>:<instancja>) — różne procesy, jak w rzeczywistości.
  (host as any).hello = { ...host.hello, hostId, app, pid: pid ?? (Number(hostId.split(":")[1]) || 1) };
  return host;
}

test("HostRegistry: parzystość z embedded — DockCore(registry(FakeHost)) == DockCore(FakeHost)", async () => {
  const fixtures = [...scenarios(), ...Array.from({ length: 60 }, (_, i) => matrix(i + 1))];
  for (const fx of fixtures) {
    const plain = await coreFromFixture(fx);
    const reg = new HostRegistry();
    reg.add(new FakeHost(fx.views, fx.vaultPath));
    const wrapped = await coreFromFixture(fx, { host: reg });
    try {
      assert.deepStrictEqual(wrapped.core.listAgents(), plain.core.listAgents(), fx.name);
      assert.deepStrictEqual(wrapped.core.listAgents(), plain.core.listAgents(), `${fx.name}: drugi odczyt`);
    } finally {
      plain.core.stop(); wrapped.core.stop(); plain.registry.stop(); wrapped.registry.stop();
    }
  }
});

test("HostRegistry: dwa hosty → p:0:x i p:100:x, where z #slot; odłączenie A nie zmienia id B; reconnect w 30 s wraca na slot 0", async () => {
  let now = 1000;
  const reg = new HostRegistry({ now: () => now });
  const A = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 1, pid: 11, cwd: "/a", name: "a" }] }]), "obsidian:1:aaa");
  const B = named(new FakeHost([{ viewNo: 2, sessions: [{ id: 1, pid: 21, cwd: "/b", name: "b" }] }, { viewNo: 3, sessions: [{ id: 5, pid: 22, cwd: "/b", name: "c" }] }]), "obsidian:2:bbb");
  let changes = 0;
  reg.onChange(() => changes++);
  assert.equal(reg.add(A), 0);
  assert.equal(reg.add(B), 1);
  const ids = () => reg.terminals().map((f) => `p:${f.view.index}:${f.slot.termNo}|${f.wherePrefix}`);
  assert.deepEqual(ids(), ["p:0:1|Obsidian #1", "p:100:1|Obsidian #2 1", "p:101:5|Obsidian #2 2"]);
  reg.remove(A);
  assert.deepEqual(ids(), ["p:100:1|Obsidian 1", "p:101:5|Obsidian 2"], "B bez przesunięcia, bez #");
  now += SLOT_RESERVE_MS - 1;
  const A2 = named(new FakeHost(A.views), "obsidian:1:aaa");
  assert.equal(reg.add(A2), 0, "szybki reconnect na ten sam slot");
  const C = named(new FakeHost([]), "obsidian:3:ccc");
  reg.remove(A2);
  assert.equal(reg.add(C), 2, "zarezerwowany slot 0 nie jest oddawany obcemu");
  now += SLOT_RESERVE_MS + 1;
  const D = named(new FakeHost([]), "obsidian:4:ddd");
  assert.equal(reg.add(D), 0, "po wygaśnięciu rezerwacji slot wolny");
  assert.ok(changes >= 6);
  assert.equal(VIEW_STRIDE, 100);
});

test("regresja review: przeładowanie pluginu (ten sam proces, nowy hostId) w 30 s wraca na slot 0 — id jak w embedded", () => {
  let now = 1000;
  const reg = new HostRegistry({ now: () => now });
  const views = [{ viewNo: 1, sessions: [{ id: 7, pid: 11, cwd: "/a", name: "a" }] }];
  const A = named(new FakeHost(views), "obsidian:500:inst-old");
  assert.equal(reg.add(A), 0);
  reg.remove(A);
  now += 5000;
  // Nowa TERMINAL_INSTANCE po przeładowaniu = nowy hostId, ale ten sam pid Obsidiana.
  const A2 = named(new FakeHost(views), "obsidian:500:inst-new");
  assert.equal(reg.add(A2), 0);
  assert.deepEqual(reg.terminals().map((f) => `p:${f.view.index}:${f.slot.termNo}`), ["p:0:7"]);
  // Stary hostId nie trzyma już rezerwacji: jego powrót dostaje wolny slot, nie zabiera slotu 0.
  const back = named(new FakeHost([]), "obsidian:500:inst-old");
  assert.equal(reg.add(back), 1);
  // Inny proces tej samej aplikacji nie przejmuje cudzej rezerwacji.
  reg.remove(A2);
  const other = named(new FakeHost([]), "obsidian:600:x");
  assert.equal(reg.add(other), 2);
});

test("HostRegistry: routing po termId, duplikat termId u drugiego hosta odpada, nieznany termId → gone", async () => {
  const reg = new HostRegistry();
  const A = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 1, pid: 11, cwd: "/a", name: "a", editorEmpty: true }] }]), "h:a");
  const B = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 1, pid: 99, cwd: "/b", name: "dup" }, { id: 2, pid: 12, cwd: "/b", name: "b", editorEmpty: true }] }]), "h:b");
  reg.add(A); reg.add(B);
  assert.deepEqual(reg.terminals().map((f) => [f.termId, f.ptyPid]), [["obsidian:1:1", 11], ["obsidian:1:2", 12]]);
  assert.equal(await reg.focus("obsidian:1:2"), "focused");
  assert.deepEqual(B.ops("focus").map((c) => c.termId), ["obsidian:1:2"]);
  assert.equal(A.ops("focus").length, 0);
  const typed = await reg.typeText({ termId: "obsidian:1:1", text: "kontynuuj", mode: "nudge", inputRev: 0, ptyPid: 11 });
  assert.equal(typed.ok, true);
  assert.equal(A.ops("type").length, 1);
  assert.equal(await reg.focus("obsidian:9:9"), "gone");
  assert.deepEqual(await reg.typeText({ termId: "nope", text: "x", mode: "nudge", inputRev: 0, ptyPid: 1 }), { ok: false, reason: "gone" });
  assert.deepEqual(await reg.submit("nope", "t"), { ok: false, reason: "gone" });
  assert.deepEqual(await reg.readRecentLines("nope", 3), []);
  reg.cancelPending();
  assert.equal(A.ops("cancel").length + B.ops("cancel").length, 2);
});

test("HostRegistry: resume/attach do pierwszego hosta Obsidiana z przesunięciem view.index; bez hostów 404", async () => {
  const reg = new HostRegistry();
  assert.deepEqual(await reg.openResume({ sessionId: "s", cwd: "/" }), { ok: false, status: 404, error: "Brak hosta terminali." });
  assert.deepEqual(await reg.openAttach({ sessionId: "s", shortId: "ab", name: "n" }), { ok: false, status: 404, error: "Brak hosta terminali." });
  const app = named(new FakeHost([]), "app:1:x", "app");
  const filler = named(new FakeHost([]), "obsidian:0:f", "obsidian", 77);
  const obs = named(new FakeHost([]), "obsidian:1:o");
  reg.add(app); reg.add(filler); reg.remove(filler);
  reg.add(obs);
  const r = await reg.openResume({ sessionId: "s", cwd: "/" }) as Extract<HostOpenResult, { ok: true }>;
  assert.equal(obs.ops("resume").length, 1, "Obsidian ma pierwszeństwo przed apką");
  assert.equal(r.view.index, 2 * VIEW_STRIDE);
  assert.equal(reg.hello.vaultPath, "/Users/x/vault");
  assert.equal(reg.hello.app, "app");
});

// ── WP1-C9: host moduleONE (bez terminali) i polecenie `osa` (spec D5 v2 §9.2, K0-04a) ────────────

const MODULEONE = { app: "moduleone", hostId: "moduleone-abc12345", vaultPath: null } as const;
const RS = "\x1e";
const US = "\x1f";
const osaOk = (stdout: string) => ({ stdout: stdout + "\n", stderr: "", code: 0, killed: false });

test("moduleone: hello przyjęty (vaultPath null), fakty odpadają, w hosts() z 0 terminali; operacje terminali do niego nie idą", async () => {
  const r = await rig();
  try {
    const { peer, remote } = await ready(r, MODULEONE);
    assert.equal(remote.hello.app, "moduleone");
    assert.ok(r.log.some((l) => l.startsWith("host.hello") && l.includes('"app":"moduleone"')));
    peer.send({ t: "facts", seq: 1, terminals: [] });
    peer.send({ t: "facts", seq: 2, terminals: [fact(1), { ...fact(2), termId: "moduleone:abc12345:2" }] });
    await sleep(50);
    assert.deepEqual(remote.terminals(), [], "fakty hosta moduleone zawsze odpadają");
    assert.deepEqual(r.registry.terminals(), []);
    assert.deepEqual(r.registry.hosts(), [{ hostId: "moduleone-abc12345", app: "moduleone", pid: process.pid, slot: 0, terminals: 0, caps: [] }]);
    assert.equal(r.registry.size, 1, "/api/health.hosts liczy aplikację");
    assert.equal(r.registry.osaHost(), remote);
    assert.equal(r.registry.hello.app, "obsidian", "hello rejestru bez hostów terminali — domyślne");
    peer.frames.length = 0;
    assert.equal(await r.registry.focus("obsidian:abc12345:1:1"), "gone");
    assert.deepEqual(await r.registry.readRecentLines("obsidian:abc12345:1:1", 3), []);
    assert.deepEqual(await r.registry.typeText({ termId: "obsidian:abc12345:1:1", text: "x", mode: "nudge", inputRev: 0, ptyPid: 901 }), { ok: false, reason: "gone" });
    assert.deepEqual(await r.registry.openResume({ sessionId: "s", cwd: "/" }), { ok: false, status: 404, error: "Brak hosta terminali." });
    assert.deepEqual(await r.registry.openAttach({ sessionId: "s", shortId: "ab", name: "n" }), { ok: false, status: 404, error: "Brak hosta terminali." });
    r.registry.cancelPending();
    await sleep(50);
    assert.deepEqual(peer.frames.filter((f) => f.t === "cmd"), [], "ani lines/type/focus/resume/attach, ani cancel");
    peer.end();
    await until(() => r.registry.size === 0);
    assert.equal(r.registry.osaHost(), null);
  } finally { await r.close(); }
});

test("odrzucenia hello: nieznany rodzaj hosta → error{hello}", async () => {
  const r = await rig();
  try {
    for (const app of ["moduleONE", "terminal", "", null]) {
      const peer = new Peer(r.path);
      peer.hello({ app });
      assert.deepEqual(await peer.next((f) => f.t === "error"), { t: "error", code: "hello" }, String(app));
      await until(() => peer.closed);
    }
    assert.equal(r.registry.size, 0);
  } finally { await r.close(); }
});

test("osa przez gniazdo: ramka {t:cmd, reqId, op:osa, args:{argv, timeoutMs}}; wynik przechodzi; ok:false, zły kształt, cisza, rozłączenie → null", async () => {
  const r = await rig({ rpc: { osa: 80 } });
  try {
    const { peer, remote } = await ready(r, MODULEONE);
    const argv = osaArgs(SCRIPTS.probe);
    const p = remote.osa(argv, 3000);
    const cmd = await peer.next((f) => f.t === "cmd" && f.op === "osa");
    assert.deepEqual(Object.keys(cmd).sort(), ["args", "op", "reqId", "t"]);
    assert.deepEqual(cmd.args, { argv, timeoutMs: 3000 }, "bez terminu (deadline) — limit czasu niesie timeoutMs");
    assert.ok(parseDaemonFrame(JSON.stringify(cmd)), "ramka przechodzi walidację strony hosta");
    peer.send({ t: "result", reqId: cmd.reqId, ok: true, value: { ...osaOk("ok3"), extra: "x" } });
    assert.deepEqual(await p, osaOk("ok3"), "tylko pola OsaResult");
    const p0 = remote.osa(argv, 3000);
    const c0 = await peer.next((f) => f.t === "cmd" && f.op === "osa");
    peer.send({ t: "result", reqId: c0.reqId, ok: true, value: { stdout: "", stderr: "", code: null, killed: true } });
    assert.deepEqual(await p0, { stdout: "", stderr: "", code: null, killed: true }, "SIGKILL po limicie w aplikacji");
    // wyjątek hosta i złe kształty wyniku
    for (const value of [undefined, { ...osaOk("a"), stdout: 1 }, { ...osaOk("a"), code: 1.5 }, { ...osaOk("a"), code: "0" }, { stdout: "", stderr: "", code: 0 }, "ok", null, [osaOk("a")]]) {
      const q = remote.osa(argv, 3000);
      const c = await peer.next((f) => f.t === "cmd" && f.op === "osa");
      peer.send(value === undefined ? { t: "result", reqId: c.reqId, ok: false, error: "Error" } : { t: "result", reqId: c.reqId, ok: true, value });
      assert.equal(await q, null, JSON.stringify(value) ?? "ok:false");
    }
    // cisza hosta → limit RPC (tu 80 ms)
    const t0 = Date.now();
    assert.equal(await remote.osa(argv, 3000), null);
    assert.ok(Date.now() - t0 >= 70);
    // poza limitami → null bez ramki
    peer.frames.length = 0;
    assert.equal(await remote.osa(argv, 10_001), null);
    assert.equal(await remote.osa([...argv, "--", ...Array.from({ length: 64 }, () => "d")], 3000), null);
    assert.equal(await remote.osa(["/tmp/x.scpt"], 3000), null);
    await sleep(30);
    assert.deepEqual(peer.frames.filter((f) => f.t === "cmd"), []);
    // rozłączenie w trakcie
    const p3 = remote.osa(argv, 3000);
    await peer.next((f) => f.t === "cmd" && f.op === "osa");
    peer.end();
    assert.equal(await p3, null);
    await until(() => r.registry.size === 0);
    assert.equal(r.registry.osaHost(), null);
    assert.equal(await remote.osa(argv, 3000), null, "po rozłączeniu od razu");
  } finally { await r.close(); }
});

test("osa: limit RPC = limit hosta (6 s) + nadwyżka timeoutMs ponad 5 s; host inny niż moduleone → null bez ramki", async () => {
  const sent: any[] = [];
  const hello = (app: HostHello["app"], hostId: string) => ({ hostId, app, pid: 1, vaultPath: null, instanceId: "abc12345" });
  const m = new RemoteHost({ hello: hello("moduleone", "moduleone-a"), send: (f) => { sent.push(f); return true; }, timeouts: { osa: 20 } });
  let t0 = Date.now();
  assert.equal(await m.osa(["-e", "x"], 5000), null);
  const base = Date.now() - t0;
  t0 = Date.now();
  assert.equal(await m.osa(["-e", "x"], 5060), null);
  const longer = Date.now() - t0;
  assert.ok(longer >= 70, `5060 ms → czekanie 20 + 60 ms (było ${longer} ms)`);
  assert.ok(base < longer);
  assert.deepEqual(sent.map((f) => [f.op, f.args.timeoutMs]), [["osa", 5000], ["osa", 5060]]);
  m.disconnect();
  for (const app of ["obsidian", "app"] as const) {
    const other = new RemoteHost({ hello: hello(app, `${app}:1:a`), send: (f) => { sent.push(f); return true; } });
    assert.equal(await other.osa(["-e", "x"], 1000), null);
    other.disconnect();
  }
  assert.equal(sent.length, 2, "do hosta terminali nie wychodzi ramka osa");
});

test("HostRegistry.osaHost: pierwszy żywy host moduleone w kolejności slotów; fakty, trasowanie i cancel pomijają moduleone", async () => {
  const reg = new HostRegistry();
  const mk = (app: HostHello["app"], hostId: string) => new RemoteHost({ hello: { hostId, app, pid: 1, vaultPath: null, instanceId: "abc12345" }, send: () => true });
  const obs = mk("obsidian", "obsidian:1:abc12345");
  reg.add(obs);
  assert.equal(reg.osaHost(), null, "host terminali nie wykonuje osa");
  const m1 = mk("moduleone", "moduleone-a");
  const m2 = mk("moduleone", "moduleone-b");
  reg.add(m1); reg.add(m2);
  assert.equal(reg.osaHost(), m1);
  m1.disconnect();
  assert.equal(reg.osaHost(), m2, "martwy host (przed remove) pominięty");
  reg.remove(m2);
  assert.equal(reg.osaHost(), null);
  // FakeHost podany jako moduleone z widokami: rejestr i tak nie bierze jego faktów ani nie trasuje do niego.
  const reg2 = new HostRegistry();
  const fake = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 1, pid: 11, cwd: "/a", name: "a", editorEmpty: true }] }]), "moduleone-x", "moduleone");
  reg2.add(fake);
  assert.deepEqual(reg2.terminals(), []);
  assert.equal(await reg2.focus("obsidian:1:1"), "gone");
  reg2.cancelPending();
  assert.equal(fake.ops("cancel").length + fake.ops("focus").length, 0);
  assert.equal(reg2.osaHost(), null, "FakeHost bez osa() nie jest wykonawcą");
  const real = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 2, pid: 12, cwd: "/b", name: "b" }] }]), "obsidian:2:o");
  reg2.add(real);
  assert.deepEqual(reg2.terminals().map((f) => [f.termId, f.view.index, f.wherePrefix]), [["obsidian:1:2", 0, "Obsidian"]],
    "slot 0 (K0-04c: moduleone nie zajmuje slotu widoku), bez #numeru (jedyny host terminali)");
  assert.equal(reg2.hello.app, "obsidian");
  assert.equal(reg2.hello.vaultPath, "/Users/x/vault");
  assert.deepEqual(reg2.hosts().map((h) => [h.app, h.slot]), [["obsidian", 0], ["moduleone", 0]], "osobne pule slotów");
});

test("K0-04c: host moduleone połączony przed Obsidianem nie zajmuje slotu widoku — wiersze Obsidiana od 0, jak w embedded", async () => {
  // Prawdziwe gniazdo: aplikacja (host.sock, WP1-B3/B4) łączy się pierwsza, Obsidian po niej.
  const r = await rig();
  try {
    const app = await ready(r, MODULEONE);
    const obs = await ready(r);
    obs.peer.send({ t: "facts", seq: 1, terminals: [fact(1), fact(2, { view: { index: 1, count: 2 } })] });
    await until(() => r.registry.terminals().length === 2);
    assert.deepEqual(r.registry.terminals().map((f) => [f.termId, f.view.index]), [["obsidian:abc12345:1:1", 0], ["obsidian:abc12345:1:2", 1]],
      "view.index Obsidiana bez przesunięcia o VIEW_STRIDE");
    assert.deepEqual(r.registry.hosts().map((h) => [h.app, h.slot]), [["obsidian", 0], ["moduleone", 0]]);
    assert.equal(r.registry.osaHost(), app.remote);
    // Rozłączenie i ponowne połączenie aplikacji nie rusza wierszy Obsidiana.
    app.peer.end();
    await until(() => r.registry.size === 1);
    assert.deepEqual(r.registry.terminals().map((f) => f.view.index), [0, 1]);
    const again = await ready(r, MODULEONE);
    assert.equal(r.registry.osaHost(), again.remote);
    assert.deepEqual(r.registry.terminals().map((f) => f.view.index), [0, 1]);
    again.peer.end();
    obs.peer.end();
  } finally { await r.close(); }
});

test("K0-04c: pule slotów rozdzielone — rezerwacje i kolejne hosty moduleone nie przesuwają slotów widoku, resume bez przesunięcia", async () => {
  let now = 1000;
  const reg = new HostRegistry({ now: () => now });
  const mk = (app: HostHello["app"], hostId: string, pid: number) =>
    new RemoteHost({ hello: { hostId, app, pid, vaultPath: null, instanceId: "abc12345" }, send: () => true });
  const m1 = mk("moduleone", "moduleone-a", 50);
  const m2 = mk("moduleone", "moduleone-b", 51);
  assert.equal(reg.add(m1), 0);
  assert.equal(reg.add(m2), 1, "drugi host moduleone — następny numer w jego puli");
  const A = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 1, pid: 11, cwd: "/a", name: "a" }] }]), "obsidian:1:aaa");
  const B = named(new FakeHost([{ viewNo: 1, sessions: [{ id: 2, pid: 21, cwd: "/b", name: "b" }] }]), "obsidian:2:bbb");
  assert.equal(reg.add(A), 0, "Obsidian po dwóch hostach moduleone: slot widoku 0");
  assert.equal(reg.add(B), 1);
  const ids = () => reg.terminals().map((f) => `p:${f.view.index}:${f.slot.termNo}|${f.wherePrefix}`);
  assert.deepEqual(ids(), ["p:0:1|Obsidian #1", "p:100:2|Obsidian #2"], "jak dwa Obsidiany bez aplikacji");
  // Rezerwacja slotu moduleone (rozłączenie) nie blokuje slotu widoku i odwrotnie.
  reg.remove(m1);
  reg.remove(A);
  const C = named(new FakeHost([]), "obsidian:3:ccc");
  assert.equal(reg.add(C), 2, "zarezerwowany slot widoku 0 nie jest oddawany obcemu");
  const m3 = mk("moduleone", "moduleone-c", 52);
  assert.equal(reg.add(m3), 2, "zarezerwowany slot 0 puli moduleone nie jest oddawany obcemu; sloty widoku bez znaczenia");
  assert.equal(reg.add(m1), 0, "szybki reconnect aplikacji wraca na swój numer");
  const A2 = named(new FakeHost(A.views), "obsidian:1:aaa");
  assert.equal(reg.add(A2), 0, "szybki reconnect Obsidiana wraca na slot widoku 0");
  assert.deepEqual(ids(), ["p:0:1|Obsidian #1", "p:100:2|Obsidian #2"]);
  // resume/attach: przesunięcie tylko o slot widoku Obsidiana (0), nie o hosty moduleone.
  const res = await reg.openResume({ sessionId: "s", cwd: "/" }) as Extract<HostOpenResult, { ok: true }>;
  assert.equal(A2.ops("resume").length, 1);
  assert.ok(res.ok && res.view.index < VIEW_STRIDE, `view.index ${res.view.index} bez przesunięcia`);
  assert.equal(reg.osaHost(), m1, "pierwszy żywy host moduleone w kolejności jego puli");
  // Rezerwacja slotu widoku nie zabiera numeru hostowi moduleone (i odwrotnie): każda pula liczy swoje.
  const reg2 = new HostRegistry({ now: () => now });
  const O = named(new FakeHost([]), "obsidian:7:ooo");
  assert.equal(reg2.add(O), 0);
  reg2.remove(O);
  assert.equal(reg2.add(mk("moduleone", "moduleone-d", 53)), 0, "rezerwacja slotu widoku 0 nie dotyczy puli moduleone");
  assert.equal(reg2.add(named(new FakeHost([]), "obsidian:7:ooo")), 0, "Obsidian wraca na zarezerwowany slot widoku 0");
});

test("E2E na atrapie gniazda: TerminalApp(hostOsaRunner) — bez aplikacji NO_HOST, z aplikacją ramka osa (spakowany skrypt), -1743 → tcc", async () => {
  const r = await rig({ rpc: { osa: 300 } });
  try {
    const logs: Record<string, unknown>[] = [];
    const ta = new TerminalApp({ run: hostOsaRunner(r.registry), log: (event, f) => logs.push({ event, ...f }) });
    assert.deepEqual(await ta.listTabs(), { ok: false, error: "error" }, "aplikacja niepodłączona");
    assert.deepEqual(logs[logs.length - 1], { event: "terminal-app.failure", op: "list", error: "error", osa: null, host: "none" });
    const { peer } = await ready(r, MODULEONE);
    const p = ta.listTabs();
    const cmd = await peer.next((f) => f.t === "cmd" && f.op === "osa");
    assert.deepEqual(cmd.args, { argv: packOsaArgs(osaArgs(SCRIPTS.list)), timeoutMs: OSA_TIMEOUT_MS.list });
    assert.deepEqual(cmd.args.argv, ["-e", SCRIPTS.list.join("\n")]);
    peer.send({ t: "result", reqId: cmd.reqId, ok: true, value: osaOk("ok" + RS + ["35885", "1", "/dev/ttys001", "true", "1"].join(US) + RS) });
    assert.deepEqual(await p, { ok: true, tabs: [{ windowId: 35885, tab: 1, tty: "/dev/ttys001", selected: true, windowIndex: 1 }] });
    assert.equal(ta.lastTcc, "ok");
    // Wysyłka: skrypt `send` (67 elementów bez pakowania) mieści się w ramce; dane bez zmian po `--`.
    const s1 = ta.sendToTab("/dev/ttys001", "kontynuuj", "ekran", 35885);
    const c1 = await peer.next((f) => f.t === "cmd" && f.op === "osa");
    assert.deepEqual(c1.args.argv, ["-e", SCRIPTS.send.join("\n"), "--", "/dev/ttys001", "kontynuuj", "ekran", "35885"]);
    assert.equal(c1.args.timeoutMs, OSA_TIMEOUT_MS.send);
    peer.send({ t: "result", reqId: c1.reqId, ok: true, value: osaOk("sent") });
    assert.equal(await s1, "sent");
    const f1 = ta.focusTab("/dev/ttys001");
    const c2 = await peer.next((f) => f.t === "cmd" && f.op === "osa");
    peer.send({ t: "result", reqId: c2.reqId, ok: true, value: { stdout: "", stderr: "123:456: execution error: Not authorized to send Apple events to Terminal. (-1743)\n", code: 1, killed: false } });
    assert.equal(await f1, "tcc");
    assert.equal(ta.lastTcc, "denied");
    peer.end();
    await until(() => r.registry.size === 0);
    assert.equal(await ta.probeTcc(), "error", "po rozłączeniu NO_HOST, bez lokalnego osascript");
    assert.deepEqual(logs[logs.length - 1], { event: "terminal-app.failure", op: "probe", error: "error", osa: null, host: "none" });
    assert.equal(ta.lastTcc, "denied", "NO_HOST nie zmienia znanego stanu zgody");
  } finally { await r.close(); }
});

// ── Runda nocna (WP-NOC K.6, K0-67): caps, projectId, spawn i keys ─────────────────────────────────

test("caps w hello: znane wartości bez powtórzeń, śmieci ignorowane, brak = []; /api/health hostList pokazuje caps", async () => {
  const r = await rig();
  try {
    const a = await ready(r, { caps: ["spawn", "keys", "bogus", "spawn", 7] });
    assert.deepEqual(r.registry.hosts()[0].caps, ["spawn", "keys"]);
    assert.deepEqual(a.remote.caps, ["spawn", "keys"]);
    const b = await ready(r, { hostId: "obsidian:1:bbb22222", instanceId: "bbb22222", caps: "spawn" });
    assert.equal(b.remote.caps, undefined, "nie tablica = stary host");
    const c = await ready(r, { hostId: "obsidian:1:ccc33333", instanceId: "ccc33333" });
    assert.deepEqual(r.registry.hosts().map((h) => h.caps), [["spawn", "keys"], [], []]);
    const m = await ready(r, { hostId: "moduleone-x1", app: "moduleone", instanceId: "x1", vaultPath: null, caps: ["spawn"] });
    assert.deepEqual(r.registry.hosts().find((h) => h.app === "moduleone")!.caps, [], "moduleone nigdy nie ma caps terminali");
    assert.deepEqual(r.registry.spawnHosts().map((h) => h.hostId), ["obsidian:1:abc12345"]);
    for (const p of [a, b, c, m]) p.peer.end();
  } finally { await r.close(); }
});

test("projectId w fakcie przez gniazdo: p_/g_ + 8 hex przechodzi, inny znika", async () => {
  const r = await rig();
  try {
    const { peer } = await ready(r);
    peer.send({ t: "facts", seq: 1, terminals: [{ ...fact(1), projectId: "g_0123abcd" }, { ...fact(2), projectId: "../../etc" }, { ...fact(3), projectId: "P_0123ABCD" }] });
    await until(() => r.registry.terminals().length === 3);
    assert.deepEqual(r.registry.terminals().map((f) => f.projectId), ["g_0123abcd", undefined, undefined]);
    peer.end();
  } finally { await r.close(); }
});

test("RPC spawn i keys: ramka cmd z argumentami, wynik, timeout → wartość awaryjna; host bez caps → odmowa bez ramki", async () => {
  const r = await rig({ rpc: { spawn: 80, keys: 80 } });
  try {
    const { peer, remote } = await ready(r, { caps: ["spawn", "keys"] });
    const args = { spawnId: "s_0123abcd", cwd: "/v/p", provider: "claude" as const, sessionId: "8c1e0000-1111-4222-8333-000000000001", prompt: "go", name: "N", projectId: "g_0123abcd" };
    const p = remote.openSpawn(args);
    const cmd = await peer.next((f) => f.t === "cmd" && f.op === "spawn");
    assert.deepEqual(cmd.args, args);
    peer.send({ t: "result", reqId: cmd.reqId, ok: true, value: { ok: true, termId: "obsidian:abc12345:1:7", view: { index: 0 }, slot: { termNo: 7, index: 2 } } });
    assert.deepEqual(await p, { ok: true, termId: "obsidian:abc12345:1:7", view: { index: 0 }, slot: { termNo: 7, index: 2 } });
    assert.deepEqual(await remote.openSpawn(args), { ok: false, status: 500, error: "Host terminali nie odpowiedział." }, "timeout");
    const k = remote.sendKey({ termId: "obsidian:abc12345:1:7", key: "esc" });
    const kc = await peer.next((f) => f.t === "cmd" && f.op === "keys");
    assert.deepEqual(kc.args, { termId: "obsidian:abc12345:1:7", key: "esc" });
    peer.send({ t: "result", reqId: kc.reqId, ok: true, value: { ok: false, reason: "busy" } });
    assert.deepEqual(await k, { ok: false, reason: "busy" });
    const k2 = remote.sendKey({ termId: "x", key: "esc" });
    const kc2 = await peer.next((f) => f.t === "cmd" && f.op === "keys");
    peer.send({ t: "result", reqId: kc2.reqId, ok: true, value: "yes" });
    assert.deepEqual(await k2, { ok: false, reason: "cancelled" }, "zły kształt");
    assert.deepEqual(await remote.sendKey({ termId: "x", key: "esc" }), { ok: false, reason: "cancelled" }, "timeout");
    peer.end();
    const old = await ready(r, { hostId: "obsidian:1:old11111", instanceId: "old11111" });
    old.peer.frames.length = 0;
    assert.deepEqual(await old.remote.openSpawn(args), { ok: false, status: 500, error: "spawn unsupported" });
    assert.deepEqual(await old.remote.sendKey({ termId: "x", key: "esc" }), { ok: false, reason: "write-failed" });
    await sleep(30);
    assert.equal(old.peer.frames.filter((f) => f.t === "cmd").length, 0, "stary host nie dostaje nowych operacji");
    old.peer.end();
  } finally { await r.close(); }
});

test("DockHostClient ↔ demon: caps z hello hosta, spawn i keys trafiają do metod hosta; brak metody = odmowa", async () => {
  const r = await rig();
  const dir = mkdtempSync(join(tmpdir(), "mc-hc-"));
  const tokenFile = join(dir, "t");
  writeFileSync(tokenFile, TOKEN);
  const calls: unknown[] = [];
  const mkHost = (hostId: string, instanceId: string, withMethods: boolean): any => ({
    hello: { hostId, app: "obsidian", pid: process.pid, vaultPath: "/v", caps: ["spawn", "keys"] },
    instanceId,
    terminals: () => [fact(1, { termId: `obsidian:${instanceId}:1:1` })],
    terminal: () => null, readRecentLines: async () => [], typeText: async () => ({ ok: false, reason: "gone" }),
    submit: async () => ({ ok: false }), release: () => undefined, cancelPending: () => undefined, focus: async () => "gone",
    openResume: async () => ({ ok: false, status: 404, error: "x" }), openAttach: async () => ({ ok: false, status: 404, error: "x" }),
    resetSendState: () => undefined,
    ...(withMethods ? {
      openSpawn: async (req: unknown) => { calls.push(["spawn", req]); return { ok: true, termId: `obsidian:${instanceId}:1:4`, view: { index: 1 }, slot: { termNo: 4, index: 2 } }; },
      sendKey: async (req: unknown) => { calls.push(["keys", req]); return { ok: true }; },
    } : {}),
  });
  const clients = [
    new DockHostClient({ host: mkHost("obsidian:1:aaa11111", "aaa11111", true), paths: { socket: r.path, token: tokenFile } }),
    new DockHostClient({ host: mkHost("obsidian:1:bbb22222", "bbb22222", false), paths: { socket: r.path, token: tokenFile } }),
  ];
  try {
    clients[0].start();
    await until(() => r.registry.hosts().length === 1 && r.registry.terminals().length === 1);
    clients[1].start();
    await until(() => r.registry.hosts().length === 2 && r.registry.terminals().length === 2);
    assert.deepEqual(r.registry.hosts().map((h) => h.caps), [["spawn", "keys"], ["spawn", "keys"]]);
    const args = { spawnId: "s_00000001", cwd: "/v", provider: "codex" as const, sessionId: null, prompt: null, name: "", projectId: "p_00000001" };
    assert.deepEqual(await r.registry.spawnOn("obsidian:1:aaa11111", args), { ok: true, termId: "obsidian:aaa11111:1:4", view: { index: 1 }, slot: { termNo: 4, index: 2 } });
    assert.deepEqual(calls[0], ["spawn", args]);
    assert.deepEqual(await r.registry.spawnOn("obsidian:1:bbb22222", args), { ok: false, status: 500, error: "spawn unsupported" });
    assert.deepEqual(await r.registry.spawnOn("obsidian:1:nope", args), null);
    assert.deepEqual(await r.registry.sendKey({ termId: "obsidian:aaa11111:1:1", key: "esc" }), { ok: true });
    assert.deepEqual(calls[1], ["keys", { termId: "obsidian:aaa11111:1:1", key: "esc" }]);
    assert.deepEqual(await r.registry.sendKey({ termId: "obsidian:bbb22222:1:1", key: "esc" }), { ok: false, reason: "write-failed" });
    assert.deepEqual(r.registry.capsFor("obsidian:bbb22222:1:1"), ["spawn", "keys"]);
    assert.deepEqual(r.registry.capsFor("obsidian:zzz:1:1"), []);
  } finally {
    for (const c of clients) c.stop();
    await r.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
