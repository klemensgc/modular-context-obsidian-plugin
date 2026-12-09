/** WP-REMOTE (plan §8.5, decyzja 10): kolejka promptów z telefonu na atrapie rdzenia — wysyłka od razu, kolejka
 *  i wysyłka po przejściu w gotowość bez nowego żądania, Cancel, FIFO, limity 5/20, powody trwałe, draft, wygaśnięcie,
 *  clientId, „gone”, odwołanie i wyłączenie. Treść promptu tylko w atrapie wysyłki — audyt dostaje długość. */
import test from "node:test";
import assert from "node:assert/strict";
import type { DockAgent } from "../core/dock-server";
import type { PeerInfo } from "../core/peer-guard";
import type { InputReason, InputResult, InputStatus } from "../input-service";
import { RemoteCallError } from "./gate";
import { QUEUE_EXPIRE_MS, RemoteQueue, type QueueCore } from "./queue";

const PEER: PeerInfo = { pid: null, kind: "human", remote: { device: "dev_a" } };
const SID = "11111111-2222-4333-8444-555555555555";

function row(id: string, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: SID, name: "Docs", glyphSvg: "", group: "working", kind: "interactive", detail: { kind: "doing", text: "" }, meta: "",
    certainty: null, ageMs: 0, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "", verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null, ...over } as DockAgent;
}

class FakeCore implements QueueCore {
  rows: DockAgent[] = [row("p:1:1")];
  ready = new Map<string, InputReason | null>();
  target: InputStatus["target"] = "obsidian";
  sent: { id: string; text: string; mode: string }[] = [];
  sendResult: (id: string) => Partial<InputResult> = () => ({ outcome: "sent" });
  private listeners = new Set<() => void>();
  agents() { return { agents: this.rows }; }
  inputStatus(id: string): InputStatus | null {
    const r = this.rows.find((a) => a.id === id);
    if (!r) return null;
    const reason = this.ready.has(id) ? this.ready.get(id)! : "not-idle";
    return { ok: true, id, sid: r.sessionId ?? null, agent: "claude", phase: null, phaseSrc: null, ready: reason === null, reason, target: this.target, rev: null, screen: "verified" };
  }
  async send(req: { id: string; text: string; mode: "line" | "commander" }): Promise<InputResult> {
    this.sent.push(req);
    return { requestId: `rq-${this.sent.length}`, outcome: "sent", ...this.sendResult(req.id) } as InputResult;
  }
  onSessionChange(cb: () => void) { this.listeners.add(cb); return () => { this.listeners.delete(cb); }; }
  fire() { for (const cb of this.listeners) cb(); }
  get subscribers() { return this.listeners.size; }
}

function setup(over: { now?: () => number } = {}) {
  const core = new FakeCore();
  const audit: Record<string, unknown>[] = [];
  const q = new RemoteQueue({ core: () => core, tickMs: 60_000, audit: (r) => audit.push(r), ...over });
  return { core, q, audit };
}

let n = 0;
const cid = () => `client-${String(++n).padStart(4, "0")}`;
const code = (status: number, c: string) => (e: unknown) => e instanceof RemoteCallError && e.status === status && e.code === c;

test("gotowy agent: wysyłka od razu (jedna linia → line, wiele → commander); audyt bez treści", async () => {
  const { core, q, audit } = setup();
  core.ready.set("p:1:1", null);
  { const r = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "  check the build  ", clientId: cid(), peer: PEER });
    assert.equal(r.result, "sent"); assert.equal((r as { requestId: string }).requestId, "rq-1");
    assert.ok(q.items().some((e) => e.id === (r as { queueId: string }).queueId && e.state === "sent")); }
  assert.deepEqual(core.sent[0], { id: "p:1:1", text: "check the build", mode: "line" });
  await new Promise((r) => setTimeout(r, 3)); // limit 3 s jest w InputService, nie tutaj
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "line one\nline two", clientId: cid(), peer: PEER });
  assert.equal(core.sent[1].mode, "commander");
  assert.equal(JSON.stringify(audit).includes("check the build"), false);
  assert.deepEqual(audit.map((a) => [a.ev, a.outcome, a.len]), [["prompt", "sent", 15], ["prompt", "sent", 17]]);
});

test("pracujący agent: queued, potem sent po przejściu w gotowość bez nowego żądania (zmiana sesji)", async () => {
  const { core, q } = setup();
  const r = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "next step", clientId: cid(), peer: PEER });
  assert.equal(r.result, "queued");
  assert.ok(r.result === "queued" && r.position === 1 && r.waitingFor === "not-idle" && /^q_[0-9a-f]{12}$/.test(r.queueId));
  assert.equal(core.sent.length, 0);
  assert.equal(core.subscribers, 1, "kolejka słucha zmian sesji tylko, gdy coś czeka");
  core.ready.set("p:1:1", null);
  core.fire();
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(core.sent.length, 1);
  assert.equal(q.items()[0].state, "sent");
  assert.equal(core.subscribers, 0);
  q.close();
});

test("Cancel przed wysyłką: nic nie wychodzi; po wysyłce: 409 already-sent; nieznany: 404", async () => {
  const { core, q } = setup();
  const r = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "do it", clientId: cid(), peer: PEER });
  assert.ok(r.result === "queued");
  assert.deepEqual(q.cancel(r.queueId), { canceled: true });
  core.ready.set("p:1:1", null);
  await q.dispatch();
  assert.equal(core.sent.length, 0);
  assert.equal(q.items()[0].state, "canceled");
  const s = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "later", clientId: cid(), peer: PEER });
  assert.equal(s.result, "sent");
  const sentId = q.items().find((i) => i.state === "sent")!.id;
  assert.throws(() => q.cancel(sentId), code(409, "already-sent"));
  assert.throws(() => q.cancel("q_000000000000"), code(404, "unknown"));
});

test("FIFO: drugi prompt czeka za pierwszym, wysyłki w kolejności; nowy prompt nie wyprzedza kolejki", async () => {
  const { core, q } = setup();
  const a = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "first", clientId: cid(), peer: PEER });
  const b = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "second", clientId: cid(), peer: PEER });
  assert.ok(a.result === "queued" && b.result === "queued" && b.position === 2);
  core.ready.set("p:1:1", null);
  const c = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "third", clientId: cid(), peer: PEER });
  assert.ok(c.result === "queued" && c.position === 3, "gotowy agent, ale kolejka niepusta → za nią");
  await q.dispatch(); await q.dispatch(); await q.dispatch();
  assert.deepEqual(core.sent.map((s) => s.text), ["first", "second", "third"]);
  q.close();
});

test("limity: 5 na agenta, 20 łącznie → 429 queue-full", async () => {
  const { core, q } = setup();
  for (let i = 0; i < 5; i++) await q.submit({ deviceId: "dev_a", id: "p:1:1", text: `t${i}`, clientId: cid(), peer: PEER });
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "t5", clientId: cid(), peer: PEER }), code(429, "queue-full"));
  for (let k = 2; k <= 4; k++) {
    core.rows.push(row(`p:1:${k}`, { sessionId: `11111111-2222-4333-8444-55555555555${k}` }));
    for (let i = 0; i < 5; i++) await q.submit({ deviceId: "dev_a", id: `p:1:${k}`, text: `t${i}`, clientId: cid(), peer: PEER });
  }
  assert.equal(q.size, 20);
  core.rows.push(row("p:1:9", { sessionId: "11111111-2222-4333-8444-555555555559" }));
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:9", text: "x", clientId: cid(), peer: PEER }), code(429, "queue-full"));
  q.close();
});

test("powód trwały → 409 cant-reach {reason} bez kolejki; draft zostaje w kolejce; Terminal.app: too-long / multiline", async () => {
  const { core, q } = setup();
  for (const reason of ["unsupported", "unsupported-terminal", "terminal-app-disabled", "no-session"] as const) {
    core.ready.set("p:1:1", reason);
    await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "hi", clientId: cid(), peer: PEER }),
      (e: unknown) => e instanceof RemoteCallError && e.status === 409 && e.code === "cant-reach" && e.extra.reason === reason);
  }
  assert.equal(q.size, 0);
  core.ready.set("p:1:1", "draft");
  const d = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "hi", clientId: cid(), peer: PEER });
  assert.ok(d.result === "queued" && d.waitingFor === "draft");
  await q.dispatch();
  assert.equal(q.items()[0].state, "queued");
  q.clear();
  core.target = "terminal-app";
  core.ready.set("p:1:1", null);
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "z".repeat(201), clientId: cid(), peer: PEER }),
    (e: unknown) => e instanceof RemoteCallError && e.status === 400 && e.code === "too-long" && e.extra.max === 200);
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "a\nb", clientId: cid(), peer: PEER }), code(400, "multiline-unsupported"));
  assert.equal(core.sent.length, 0);
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "   ", clientId: cid(), peer: PEER }), code(400, "bad-text"));
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "w".repeat(4001), clientId: cid(), peer: PEER }), code(400, "too-long"));
  core.rows[0] = row("p:1:1", { group: "needs", request: { id: "req-00000001", type: "question", via: "hook", tool: "AskUserQuestion", summary: "?" } });
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "hi", clientId: cid(), peer: PEER }), code(409, "pending-question"));
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:9:9", text: "hi", clientId: cid(), peer: PEER }), code(404, "unknown"));
});

test("wygaśnięcie po 12 h (zegar wstrzykiwany); clientId nie dubluje; agent zniknął → failed gone", async () => {
  let now = 1_000_000;
  const { core, q } = setup({ now: () => now });
  const id = cid();
  const a = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "one", clientId: id, peer: PEER });
  const again = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "one", clientId: id, peer: PEER });
  assert.deepEqual(again, a, "ponowienie z tym samym clientId = ten sam wynik");
  assert.equal(q.size, 1);
  now += QUEUE_EXPIRE_MS;
  await q.dispatch();
  assert.deepEqual([q.items()[0].state, q.items()[0].reason], ["expired", "expired"]);
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "two", clientId: cid(), peer: PEER });
  core.rows = [];
  await q.dispatch();
  const gone = q.items().find((i) => i.state === "failed")!;
  assert.equal(gone.reason, "gone");
  assert.equal(core.sent.length, 0);
});

test("wpis wiązany z sessionId: nowe id wiersza po przeładowaniu wtyczki nie gubi kolejki", async () => {
  const { core, q } = setup();
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "keep", clientId: cid(), peer: PEER });
  core.rows = [row("p:2:7")];
  core.ready.set("p:2:7", null);
  await q.dispatch();
  assert.deepEqual(core.sent, [{ id: "p:2:7", text: "keep", mode: "line" }]);
});

test("odwołanie urządzenia kasuje jego wpisy; wyłączenie kasuje wszystko", async () => {
  const { core, q } = setup();
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "a", clientId: cid(), peer: PEER });
  await q.submit({ deviceId: "dev_b", id: "p:1:1", text: "b", clientId: cid(), peer: { ...PEER, remote: { device: "dev_b" } } });
  q.dropDevice("dev_a");
  assert.deepEqual(q.items().map((i) => i.deviceId), ["dev_b"]);
  q.clear();
  assert.equal(q.items().length, 0);
  core.ready.set("p:1:1", null);
  await q.dispatch();
  assert.equal(core.sent.length, 0);
});

test("ten sam gest dwa razy naraz (pierwsza wysyłka jeszcze trwa) → jedna dostawa i ten sam wynik; nowy gest z tą samą treścią → druga dostawa", async () => {
  const { core, q } = setup();
  core.ready.set("p:1:1", null);
  let release!: () => void;
  const held = new Promise<void>((r) => { release = r; });
  const send = core.send.bind(core);
  core.send = async (req) => { await held; return send(req); };
  const gesture = cid();
  const first = q.submit({ deviceId: "dev_a", id: "p:1:1", text: "run the migration", clientId: gesture, peer: PEER });
  const retry = q.submit({ deviceId: "dev_a", id: "p:1:1", text: "run the migration", clientId: gesture, peer: PEER });
  release();
  const [a, b] = await Promise.all([first, retry]);
  assert.deepEqual(b, a);
  assert.equal(core.sent.length, 1, "ponowienie tego samego gestu nie dostarcza drugi raz");
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "run the migration", clientId: cid(), peer: PEER });
  assert.equal(core.sent.length, 2, "świadomie napisane drugie polecenie przechodzi");
});

test("odmowa sprzed próby wysyłki nie wiąże gestu: po 503 ten sam clientId przechodzi; gest wysłany później z kolejki → ponowienie dostaje sent", async () => {
  const core = new FakeCore();
  let up = false;
  const q = new RemoteQueue({ core: () => (up ? core : null), tickMs: 60_000 });
  const gesture = cid();
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "x", clientId: gesture, peer: PEER }), code(503, "unavailable"));
  up = true;
  const r = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "x", clientId: gesture, peer: PEER });
  assert.equal(r.result, "queued");
  core.ready.set("p:1:1", null);
  await q.dispatch();
  assert.equal(core.sent.length, 1);
  const again = await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "x", clientId: gesture, peer: PEER });
  assert.deepEqual(again, { result: "sent", requestId: "rq-1", queueId: (r as { queueId: string }).queueId });
  assert.equal(core.sent.length, 1);
});

test("odmowa PO próbie wysyłki zostaje związana z gestem: typed-not-submitted → 409 cant-reach, ponowienie tym samym clientId dostaje to samo bez drugiej dostawy", async () => {
  const { core, q } = setup();
  core.ready.set("p:1:1", null);
  core.sendResult = () => ({ outcome: "typed-not-submitted" });
  const gesture = cid();
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "deploy now", clientId: gesture, peer: PEER }), code(409, "cant-reach"));
  assert.equal(core.sent.length, 1);
  core.sendResult = () => ({ outcome: "sent" });
  await assert.rejects(q.submit({ deviceId: "dev_a", id: "p:1:1", text: "deploy now", clientId: gesture, peer: PEER }), code(409, "cant-reach"));
  assert.equal(core.sent.length, 1, "tekst już wpisany do terminala nie trafia tam drugi raz");
  await q.submit({ deviceId: "dev_a", id: "p:1:1", text: "deploy now", clientId: cid(), peer: PEER });
  assert.equal(core.sent.length, 2, "nowy gest przechodzi");
});
