import test from "node:test";
import assert from "node:assert/strict";
import { cleanRemote, errorLine, externalBuckets, externalCardName, externalHasWaiting, externalNote, isRevoked, staleRemoteKeys, formatEvent, headerLine, LineEditor, loadExternal, RemoteDriver, RemotePty, type MpHttp, type MpResult, type RemoteAgent } from "./remote-term";

const AG: RemoteAgent = { macId: "peer-d", macName: "mini-1", sid: "dddddddd-4444-4444-8444-444444444444", name: "api", project: "northwind-api",
  agent: "claude", state: "idle", pending: false, canTake: true, line: null };
const row = (o: Partial<RemoteAgent> = {}) => ({ sid: AG.sid, name: "api", project: "northwind-api", agent: "claude", state: "idle", pending: false, canTake: true, ...o });
const ok = (json: object): MpResult => ({ status: 200, json: { ok: true, ...json } });
const strip = (s: string) => s.replace(/\x1b\[[0-9;]*m/g, "");

/** Fake service: handler per "METHOD path"; records calls. */
function fake(h: Record<string, (body?: any) => MpResult | null>): MpHttp & { calls: string[] } {
  const calls: string[] = [];
  const pick = (k: string) => { calls.push(k); const e = Object.entries(h).find(([p]) => k.startsWith(p)); return e ? e[1] : () => ({ status: 404, json: { ok: false, error: "not found" } }); };
  return { calls, get: async (p) => pick(`GET ${p}`)(), post: async (p, b) => pick(`POST ${p}`)(b) };
}

test("cleanRemote drops ANSI/C0/C1/bidi and turns newlines into CRLF", () => {
  assert.equal(cleanRemote("a\x1b[31mred\x1b]0;x\x07‮b\u0085\nc\r\nd"), "a[31mred]0;xb\r\nc\r\nd");
  assert.equal(cleanRemote(42), "");
});

test("formatEvent: tool steps indented and dim, agent text plain, working/ended quiet", () => {
  assert.equal(formatEvent({ kind: "say", text: "Running tests" }), "Running tests\r\n");
  assert.equal(formatEvent({ kind: "tool", text: "Bash" }), "\x1b[2m  ↳ Bash\x1b[22m\r\n");
  assert.match(formatEvent({ kind: "tool", text: "Bash", ok: false }), /\x1b\[2;31m/);
  assert.equal(formatEvent({ kind: "tool-end", text: "Bash", ok: true }), "");
  assert.equal(formatEvent({ kind: "state", text: "working" }), "");
  assert.match(strip(formatEvent({ kind: "state", text: "limit" })), /step limit/);
  assert.equal(formatEvent({ kind: "tool", text: "Bash\x1b[2J" }), "\x1b[2m  ↳ Bash[2J\x1b[22m\r\n", "no escape from the network reaches xterm");
});

test("header: Mac · project · state, and the optional one-line description", () => {
  assert.equal(strip(headerLine(AG)), "mini-1 · northwind-api · idle\r\n");
  assert.equal(strip(headerLine({ ...AG, pending: true, line: "Fixing\nthe login" })), "mini-1 · northwind-api · needs approval\r\nFixing the login\r\n");
});

test("LineEditor: echo, backspace, Enter, Esc, Ctrl+C, paste, resize and arrows ignored, length cap", () => {
  const e = new LineEditor(10);
  assert.deepEqual(e.feed("ab"), [{ t: "echo", s: "a" }, { t: "echo", s: "b" }]);
  assert.deepEqual(e.feed("\x7f"), [{ t: "echo", s: "\b \b" }]);
  assert.deepEqual(e.feed("\x1b]R;120;40\x07\x1b[A"), []);
  assert.deepEqual(e.feed("\x1b[200~x\ny\x1b[201~"), [{ t: "echo", s: "x y" }]);
  assert.deepEqual(e.feed("\r"), [{ t: "submit", text: "ax y" }]);
  assert.deepEqual(e.feed("\x1b"), [{ t: "cancel" }]);
  assert.deepEqual(e.feed("\x03"), [{ t: "cancel" }]);
  e.feed("0123456789XYZ");
  assert.equal(e.buf, "0123456789");
});

test("loadExternal: no entry when Multiplayer is off, the service is down or there is no own Mac", async () => {
  assert.equal((await loadExternal(fake({}))).enabled, false, "404 = off");
  assert.equal((await loadExternal(fake({ "GET status": () => null }))).enabled, false, "service down");
  assert.equal((await loadExternal(fake({ "GET status": () => ok({ enabled: true }), "GET own": () => ok({ macs: [] }) }))).enabled, false);
  const offButMacs = fake({ "GET status": () => ok({ enabled: false }), "GET own": () => ok({ macs: [{ peerId: "peer-d", displayName: "mini-1", state: "active" }] }),
    "GET own/peer-d/agents": () => ok({ agents: [row()] }) });
  const l = await loadExternal(offButMacs);
  assert.deepEqual(l, { enabled: false, macs: [] }, "status enabled:false wins even when own Macs answer");
  assert.deepEqual(offButMacs.calls, ["GET status"], "nothing else is asked when off");
});

test("staleRemoteKeys: off closes all, a revoked or missing Mac closes its terminals, offline keeps them", () => {
  const k = ["peer-d/s1", "peer-e/s2", "peer-f/s3", "peer-g/s4"];
  assert.deepEqual(staleRemoteKeys({ enabled: false, macs: [] }, k), k);
  const list = { enabled: true, macs: [
    { peerId: "peer-d", name: "mini-1", agents: [], note: null },
    { peerId: "peer-e", name: "mini-2", agents: [], note: "mini-2 is offline (asleep?)", gone: false },
    { peerId: "peer-f", name: "studio", agents: [], note: "studio no longer takes prompts from here", gone: true },
  ] };
  assert.deepEqual(staleRemoteKeys(list, k), ["peer-f/s3", "peer-g/s4"]);
  assert.equal(isRevoked({ status: 502, json: { error: "unreachable" } }), false);
  assert.equal(isRevoked({ status: 409, json: { error: "not-active" } }), true);
});

test("externalBuckets / externalHasWaiting: approval → Waiting, working → Working, rest → Standby; off = empty", () => {
  const a = (o: Partial<RemoteAgent>): RemoteAgent => ({ ...AG, ...o });
  const list = { enabled: true, macs: [
    { peerId: "peer-d", name: "mini-1", agents: [a({ sid: "s1" }), a({ sid: "s2", state: "working" }), a({ sid: "s3", state: "working", pending: true })], note: null },
    { peerId: "peer-e", name: "mini-2", agents: [a({ sid: "s4", macId: "peer-e", macName: "mini-2" })], note: null },
  ] };
  const b = externalBuckets(list);
  assert.deepEqual([b.standby.map((x) => x.sid), b.working.map((x) => x.sid), b.waiting.map((x) => x.sid)], [["s1", "s4"], ["s2"], ["s3"]]);
  assert.equal(externalHasWaiting(list), true);
  list.macs[0].agents[2].pending = false;
  assert.equal(externalHasWaiting(list), false);
  assert.deepEqual(externalBuckets({ enabled: false, macs: list.macs }), { standby: [], working: [], waiting: [] });
});

test("externalCardName: agent · Mac", () => {
  assert.equal(externalCardName(AG), "api · mini-1");
});

test("externalNote: asleep, role taken back, no agents; nothing when every Mac has cards", () => {
  const list = { enabled: true, macs: [
    { peerId: "peer-d", name: "mini-1", agents: [AG], note: null },
    { peerId: "peer-e", name: "mini-2", agents: [], note: "mini-2 is offline (asleep?)", gone: false },
    { peerId: "peer-f", name: "studio", agents: [], note: "studio no longer takes prompts from here", gone: true },
    { peerId: "peer-g", name: "air", agents: [], note: "no agents" },
  ] };
  assert.equal(externalNote(list), "mini-2 is offline (asleep?)\nstudio no longer takes prompts from here\nair: no agents");
  assert.equal(externalNote({ enabled: true, macs: [list.macs[0]] }), null);
  assert.equal(externalNote({ enabled: false, macs: list.macs }), null);
});

test("loadExternal: agents grouped by Mac; offline and refused Macs get a status line", async () => {
  const http = fake({
    "GET status": () => ok({ enabled: true }),
    "GET own/peer-d/agents": () => ok({ agents: [row(), row({ sid: "eeeeeeee-5555-4555-8555-555555555555", name: "web\x1b[31m", state: "working" })] }),
    "GET own/peer-e/agents": () => ({ status: 502, json: { ok: false, error: "unreachable" } }),
    "GET own/peer-f/agents": () => ({ status: 403, json: { ok: false, error: "own-off" } }),
    "GET own": () => ok({ macs: [{ peerId: "peer-d", displayName: "mini-1", state: "active" }, { peerId: "peer-e", displayName: "mini-2", state: "active" },
      { peerId: "peer-f", displayName: "studio", state: "active" }] }),
  });
  const l = await loadExternal(http);
  assert.equal(l.enabled, true);
  assert.deepEqual(l.macs.map((m) => [m.name, m.agents.length, m.note, m.gone === true]), [["mini-1", 2, null, false], ["mini-2", 0, "mini-2 is offline (asleep?)", false], ["studio", 0, "studio no longer takes prompts from here", true]]);
  assert.equal(l.macs[0].agents[1].name, "web[31m");
  assert.equal(l.macs[0].agents[1].state, "working");
});

test("errorLine: agent shell, unknown caller, service down, off", () => {
  assert.match(errorLine({ status: 403, json: { error: "agent-caller" } }, "mini-1"), /agent shell/);
  assert.match(errorLine(null, "mini-1"), /not answering/);
  assert.match(errorLine({ status: 404, json: { error: "not found" } }, "mini-1"), /Multiplayer is off/);
});

function drive(h: Record<string, (body?: any) => MpResult | null>, agent = AG) {
  const http = fake(h);
  let out = "";
  const d = new RemoteDriver(http, agent, (s) => { out += s; }, { waitS: 0, gapMs: 1 });
  return { http, d, out: () => strip(out) };
}

test("Enter sends preview → send, prints steps as they come, then the answer and a prompt", async () => {
  let n = 0;
  const live = [
    { events: [{ seq: 1, kind: "state", text: "working" }, { seq: 2, kind: "say", text: "Running the tests" }, { seq: 3, kind: "tool", text: "Bash" }], live: "on" },
    { events: [{ seq: 4, kind: "say", text: "Done." }], live: "ended" },
  ];
  const sent: any[] = [];
  const { d, out, http } = drive({
    "GET own/peer-d/agents": () => ok({ agents: [row()] }),
    "POST own/preview": (b) => { sent.push(b); return ok({ preview: { previewToken: "mpw_x", masked: { hits: 0 } } }); },
    "POST own/send": () => ok({ task: { id: "out_1" } }),
    "GET outbox/out_1/live": () => ok({ lastSeq: 4, ...(live[Math.min(n, 1)]) }),
    "GET outbox/out_1": () => ok({ task: n++ < 1 ? { state: "working" } : { state: "answered", answer: { text: "412 passed.", truncated: false } } }),
  });
  d.input("run tests\r");
  await new Promise((r) => setTimeout(r, 30));
  await d.done;
  assert.deepEqual(sent, [{ to: "peer-d", sid: AG.sid, text: "run tests" }]);
  assert.equal(out(), "run tests\r\nRunning the tests\r\n  ↳ Bash\r\nDone.\r\n\r\n412 passed.\r\n› ");
  assert.ok(http.calls.some((c) => c.startsWith("GET outbox/out_1/live?after=3")), "reads only new steps");
  assert.equal(d.busy, false);
});

test("needs approval, working, gone: one line, nothing sent", async () => {
  for (const [r, msg] of [[row({ pending: true }), "needs approval · answer on mini-1 or on your phone"], [row({ state: "working", canTake: false }), "working on mini-1"],
    [null, "this agent is gone on mini-1"]] as const) {
    const { d, out, http } = drive({ "GET own/peer-d/agents": () => ok({ agents: r ? [r] : [] }) });
    await d.submit("deploy");
    assert.ok(out().includes(msg), out());
    assert.ok(!http.calls.some((c) => c.startsWith("POST")), "nothing posted");
  }
});

test("a strong secret is blocked with the service's explanation; offline Mac is a status line", async () => {
  const a = drive({ "GET own/peer-d/agents": () => ok({ agents: [row()] }), "POST own/preview": () => ok({ preview: { previewToken: null, blocked: "strong-secret", explanation: "Looks like a secret; nothing was sent." } }) });
  await a.d.submit("use the key");
  assert.match(a.out(), /Looks like a secret; nothing was sent\.\r\n› $/);
  assert.ok(!a.http.calls.includes("POST own/send"));
  const b = drive({ "GET own/peer-d/agents": () => ({ status: 502, json: { ok: false, error: "unreachable" } }) });
  await b.d.submit("hello");
  assert.match(b.out(), /mini-1 is offline \(asleep\?\)/);
});

test("Esc while working = Stop turn (cancel), busy refuses a second prompt", async () => {
  let canceled = false;
  const { d, out, http } = drive({
    "GET own/peer-d/agents": () => ok({ agents: [row()] }),
    "POST own/preview": () => ok({ preview: { previewToken: "mpw_x" } }),
    "POST own/send": () => ok({ task: { id: "out_2" } }),
    "POST outbox/out_2/cancel": () => { canceled = true; return ok({ task: { id: "out_2", state: "canceling" } }); },
    "GET outbox/out_2/live": () => ok({ events: [], lastSeq: 0, live: "on" }),
    "GET outbox/out_2": () => ok({ task: canceled ? { state: "canceled", stop: "interrupt-confirmed" } : { state: "working" } }),
  });
  const p = d.submit("long job");
  const guard = setTimeout(() => assert.fail("Esc did not stop the turn"), 2000);
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(d.busy, true);
  await d.submit("again");
  d.input("\x1b");
  await p;
  clearTimeout(guard);
  assert.ok(http.calls.includes("POST outbox/out_2/cancel"));
  assert.match(out(), /busy · one prompt at a time; "again" was not sent · Esc to stop\r\nstop requested…\r\nstopped · the turn was interrupted on mini-1\r\n› $/);
});

test("RemotePty behaves like the PTY child for TerminalSession; kill ends reading without canceling", async () => {
  const http = fake({});
  const pty = new RemotePty(http, AG, { waitS: 0, gapMs: 1 });
  let out = "";
  pty.stdout.on("data", (b: Buffer) => { out += b.toString("utf8"); });
  await new Promise((r) => setTimeout(r, 5));
  assert.match(strip(out), /^mini-1 · northwind-api · idle\r\n› $/);
  pty.stdin.write("hi");
  assert.match(out, /hi$/);
  assert.equal(pty.kill(), true);
  pty.stdin.write("x");
  assert.ok(!out.endsWith("x"));
  assert.ok(!http.calls.some((c) => c.includes("cancel")));
});

test("revoked while open: the terminal prints a last line and stops taking input", async () => {
  const { d, out, http } = drive({ "GET own/peer-d/agents": () => ({ status: 403, json: { ok: false, error: "own-off" } }) });
  await d.submit("hello");
  assert.match(out(), /no longer takes prompts from here\r\nthis terminal is closed; open the agent again from External\r\n$/);
  assert.equal(d.isClosed, true);
  const before = http.calls.length;
  d.input("again\r");
  await d.submit("again");
  assert.equal(http.calls.length, before, "nothing asked after closing");
  const off = drive({ "GET own/peer-d/agents": () => ({ status: 502, json: { ok: false, error: "unreachable" } }) });
  await off.d.submit("hi");
  assert.equal(off.d.isClosed, false, "an asleep Mac is not a revocation");
});

test("masked values: the masked text is shown and a second Enter sends with the preview's confirm; Esc drops", async () => {
  const sends: any[] = [];
  const mk = () => drive({
    "GET own/peer-d/agents": () => ok({ agents: [row()] }),
    "POST own/preview": () => ok({ preview: { previewToken: "mpw_m", exact: { text: "call +48 *** *** ***\x1b[2J" }, masked: { hits: 1, strong: 0 }, confirm: "c".repeat(43) } }),
    "POST own/send": (b) => { sends.push(b); return ok({ task: { id: "out_m" } }); },
    "GET outbox/out_m/live": () => ok({ events: [], live: "ended" }),
    "GET outbox/out_m": () => ok({ task: { state: "answered", answer: { text: "ok" } } }),
  });
  const a = mk();
  await a.d.submit("call +48 600 000 000");
  assert.ok(!a.http.calls.includes("POST own/send"), "not sent on the first Enter");
  assert.match(a.out(), /1 value\(s\) will be masked; this is what goes:\r\ncall \+48 \*\*\* \*\*\* \*\*\*\[2J\r\nEnter to send · Esc to drop\r\n› $/);
  await a.d.submit("");
  await a.d.done;
  assert.ok(a.http.calls.includes("POST own/send"));
  assert.deepEqual(sends, [{ previewToken: "mpw_m", confirm: "c".repeat(43) }], "the second consent goes to the service, which checks it");
  assert.match(a.out(), /ok\r\n› $/);
  const b = mk();
  await b.d.submit("call +48 600 000 000");
  await b.d.stop();
  await b.d.submit("");
  assert.ok(!b.http.calls.includes("POST own/send"));
  assert.match(b.out(), /dropped; nothing was sent/);
});

const tick = (ms: number) => new Promise((r) => setTimeout(r, ms));

test("two quick Enters with a slow preview and send: one preview, one send, one task; the second gets a clear line", async () => {
  const calls: string[] = [];
  let n = 0;
  const slow: MpHttp = {
    get: async (p) => {
      calls.push(`GET ${p}`);
      if (p.startsWith("own/")) { await tick(15); return ok({ agents: [row()] }); }
      if (p.includes("/live")) return ok({ events: [], live: "ended" });
      return ok({ task: { state: "answered", answer: { text: "done" } } });
    },
    post: async (p) => {
      calls.push(`POST ${p}`);
      await tick(25);
      if (p === "own/preview") return ok({ preview: { previewToken: `mpw_${++n}`, masked: { hits: 0 } } });
      if (p === "own/send") return ok({ task: { id: `out_${n}` } });
      return null;
    },
  };
  let out = "";
  const d = new RemoteDriver(slow, AG, (s) => { out += s; }, { waitS: 0, gapMs: 1 });
  d.input("first\r");
  await tick(1);
  const reservedAtOnce = d.busy;
  d.input("second\r");
  await tick(120);
  await d.done;
  assert.equal(calls.filter((c) => c === "POST own/preview").length, 1, calls.join("\n"));
  assert.equal(calls.filter((c) => c === "POST own/send").length, 1, calls.join("\n"));
  assert.match(strip(out), /busy · one prompt at a time; "second" was not sent · Esc to stop/);
  assert.equal(reservedAtOnce, true, "reserved on the first Enter");
  assert.equal(d.busy, false);
});

test("a line typed during a running prompt does not lose the running task id", async () => {
  let canceled = false;
  const { d, http } = drive({
    "GET own/peer-d/agents": () => ok({ agents: [row()] }),
    "POST own/preview": () => ok({ preview: { previewToken: "mpw_x" } }),
    "POST own/send": () => ok({ task: { id: "out_k" } }),
    "POST outbox/out_k/cancel": () => { canceled = true; return ok({ task: { id: "out_k", state: "canceling", stop: "interrupt-requested" } }); },
    "GET outbox/out_k/live": () => ok({ events: [], live: "on" }),
    "GET outbox/out_k": () => ok({ task: canceled ? { state: "canceled", stop: "interrupt-confirmed" } : { state: "working" } }),
  });
  const p = d.submit("job");
  await tick(20);
  d.input("other\r");
  await tick(5);
  assert.equal(d.taskId, "out_k");
  d.input("\x1b");
  await p;
  assert.ok(http.calls.includes("POST outbox/out_k/cancel"));
  assert.equal(http.calls.filter((c) => c === "POST own/send").length, 1);
});

function stopRun(stops: (string | null)[]) {
  let canceled = false;
  let i = 0;
  const r = drive({
    "GET own/peer-d/agents": () => ok({ agents: [row()] }),
    "POST own/preview": () => ok({ preview: { previewToken: "mpw_x" } }),
    "POST own/send": () => ok({ task: { id: "out_s" } }),
    "POST outbox/out_s/cancel": () => { canceled = true; return ok({ task: { id: "out_s", state: "canceling", stop: "interrupt-requested" } }); },
    "GET outbox/out_s/live": () => ok({ events: [], live: "on" }),
    "GET outbox/out_s": () => ok({ task: !canceled ? { state: "working" } : { state: "canceled", stop: stops[Math.min(i++, stops.length - 1)] } }),
  });
  return r;
}

test("Stop: 'stopped' only after the recipient confirms the turn was interrupted", async () => {
  const { d, out } = stopRun(["interrupt-requested", "interrupt-requested", "interrupt-confirmed"]);
  const p = d.submit("long job");
  await tick(15);
  d.input("\x1b");
  await p;
  assert.match(out(), /stop requested…\r\nstop requested · waiting for mini-1 to confirm\r\nstopped · the turn was interrupted on mini-1\r\n› $/);
});

test("Stop: no confirmation (host lost) is never shown as stopped", async () => {
  for (const [stop, line] of [["interrupt-unconfirmed", "canceled · mini-1 did not confirm the turn stopped"], [null, "canceled · mini-1 did not confirm the turn stopped"],
    ["queue-canceled", "canceled before it started on mini-1"], ["cancel-unconfirmed", "canceled · may have reached mini-1 · not confirmed there"]] as const) {
    const { d, out } = stopRun([stop]);
    const p = d.submit("long job");
    await tick(15);
    d.input("\x1b");
    await p;
    assert.ok(out().endsWith(`${line}\r\n› `), out());
    assert.ok(!/\bstopped\b/.test(out().replace(/did not confirm the turn stopped/, "")), out());
  }
});

test("target already asleep: one line at once and zero POST calls", async () => {
  const { d, out, http } = drive({ "GET own/peer-d/agents": () => ({ status: 502, json: { ok: false, error: "unreachable" } }) });
  d.input("hello\r");
  await tick(5);
  assert.match(out(), /mini-1 is offline \(asleep\?\)\r\n› $/);
  assert.deepEqual(http.calls.filter((c) => c.startsWith("POST")), []);
  assert.equal(d.busy, false);
  assert.equal(d.taskId, null);
});
