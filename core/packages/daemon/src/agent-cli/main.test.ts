// Polecenie `modularos` na atrapie usługi (losowy port na 127.0.0.1, nigdy 47823-47825; lock w katalogu
// tymczasowym przez MC_DOCK_DIR): złote wyjścia przykładów kontraktu i każdego kodu wyjścia, maskowanie po stronie
// polecenia (test mutacji z wyłączonym maskowaniem), sprawdzenie przed wysłaniem, odnajdywanie usługi.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type IncomingMessage, type Server } from "node:http";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cleanLog, cleanProblems, cleanUndo, cleanValue, run, type Io } from "./main";
import { AFTER_DONE, AFTER_WAITING, M, MP_PAGE, PROBLEMS, where } from "./messages";
import { findOp, OPS } from "../agent-ops/ops";
import { AGENT_CAUSES, AGENT_EXIT, AGENT_REFUSALS, exitForRefusal } from "../agent-ops/wire";

const OWNER_PORTS = new Set([47823, 47824, 47825]);
/** Linia `status` na stderr, gdy usługa jest szukana poza domyślnym miejscem (każdy test ustawia MC_DOCK_DIR). */
const NOTE = "note: using a non-default modularOS service location.\n";
const INSTANCE = "atrapa-instancja-1";

interface Seen { method: string; url: string; body: unknown }
type Handler = (req: Seen) => { status?: number; body: unknown; delayMs?: number };

interface Svc { port: number; seen: Seen[]; close: () => Promise<void> }

async function listen(server: Server): Promise<number> {
  for (;;) {
    await new Promise<void>((ok) => server.listen(0, "127.0.0.1", ok));
    const p = (server.address() as { port: number }).port;
    if (!OWNER_PORTS.has(p)) return p;
    await new Promise<void>((ok) => server.close(() => ok()));
  }
}

/** Atrapa usługi: `/api/health` z podanym `instanceId`, reszta tras przez `handler`. */
async function service(handler: Handler, instanceId = INSTANCE): Promise<Svc> {
  const seen: Seen[] = [];
  const server = createServer((req: IncomingMessage, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => {
      const text = Buffer.concat(chunks).toString("utf8");
      const s: Seen = { method: req.method ?? "", url: req.url ?? "", body: text ? JSON.parse(text) : undefined };
      seen.push(s);
      assert.equal(req.headers["x-mc-dock"], "1");
      const r = s.url === "/api/health" ? { status: 200, body: { mode: "daemon", daemon: { instanceId } } } : handler(s);
      const send = () => { res.writeHead(r.status ?? 200, { "Content-Type": "application/json" }); res.end(JSON.stringify(r.body)); };
      if (r.delayMs) setTimeout(send, r.delayMs); else send();
    });
  });
  const port = await listen(server);
  return { port, seen, close: () => new Promise((ok) => { server.closeAllConnections(); server.close(() => ok()); }) };
}

function dockDir(lock: Record<string, unknown> | null): string {
  const dir = mkdtempSync(join(tmpdir(), "modularos-cli-"));
  if (lock) writeFileSync(join(dir, "dockd.lock"), JSON.stringify({ startedAt: Date.now(), version: "0", ...lock }));
  return dir;
}

interface Ran { code: number; out: string; err: string }

async function cli(argv: string[], lock: Record<string, unknown> | null, extra: Partial<Io> = {}): Promise<Ran> {
  const dir = dockDir(lock);
  let out = "", err = "";
  try {
    const code = await run(argv, {
      home: dir, ...extra,
      out: (s) => { out += s; }, err: (s) => { err += s; },
      env: { MC_DOCK_DIR: dir, ...(extra.env ?? {}) },
    });
    return { code, out, err };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** Polecenie przeciw atrapie. */
async function withService(handler: Handler, argv: string[], extra: Partial<Io> = {}, instanceId?: string): Promise<Ran & { seen: Seen[] }> {
  const svc = await service(handler, instanceId);
  try {
    const r = await cli(argv, { pid: process.pid, port: svc.port, instanceId: INSTANCE }, extra);
    return { ...r, seen: svc.seen };
  } finally {
    await svc.close();
  }
}

const agentCalls = (seen: Seen[]) => seen.filter((s) => s.url.startsWith("/api/agent/"));

const applied = (results: { key: string; undo?: string }[]) => () => ({
  body: { id: "c1", result: "applied", results: results.map((r) => ({ ...r, result: "applied" })) },
});

// ── Przykłady z rozdziału 4 kontraktu ──

test("set dwóch par: applied i jedna linia undo z poprzednimi wartościami, kod 0", async () => {
  const r = await withService(applied([{ key: "notch.sound", undo: "off" }, { key: "notch.dots", undo: "auto" }]),
    ["set", "notch.sound=on", "notch.dots=projects"]);
  assert.equal(r.code, 0);
  assert.equal(r.out, "applied: notch.sound=on\napplied: notch.dots=projects\nundo: modularos set notch.sound=off notch.dots=auto\n");
  assert.equal(r.err, "");
  const calls = agentCalls(r.seen);
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0], { method: "POST", url: "/api/agent/change", body: { changes: [{ key: "notch.sound", value: "on" }, { key: "notch.dots", value: "projects" }] } });
});

const ASKED = "asked: modularOS shows a question at the top of the screen. Waiting up to 120 s.\n";

test("set remote.access=on: linia asked: w trakcie czekania na pytanie, potem applied i krok dla człowieka", async () => {
  let outAtRequest: string | null = null;
  let out = "";
  const svc = await service(() => { outAtRequest = out; return { ...applied([{ key: "remote.access" }])(), delayMs: 400 }; });
  const dir = dockDir({ pid: process.pid, port: svc.port, instanceId: INSTANCE });
  let err = "";
  let outBeforeReply = "";
  try {
    const p = run(["set", "remote.access=on"], { out: (s) => { out += s; }, err: (s) => { err += s; }, env: { MC_DOCK_DIR: dir }, home: dir, askedDelayMs: 50 });
    await new Promise((ok) => setTimeout(ok, 250));
    outBeforeReply = out;
    assert.equal(await p, 0);
  } finally { await svc.close(); rmSync(dir, { recursive: true, force: true }); }
  assert.equal(outAtRequest, "", "asked: only after the service was found and the request went out");
  assert.equal(outBeforeReply, ASKED, "asked: while the question waits");
  assert.equal(out, ASKED + "applied: remote.access=on\n");
  assert.equal(err, "next: the person sets a password in Settings… > Plugins > Phone.\n");
});

test("asked: nie pojawia się, gdy usługa nie działa, jest cudza, odmawia albo aplikacja nie pyta", async () => {
  const down = await cli(["set", "remote.access=on"], null, { askedDelayMs: 0 });
  assert.equal(down.code, 6);
  assert.equal(down.out, "");
  const foreign = await withService(() => { throw new Error("no agent request expected"); }, ["do", "remote.unlock"], { askedDelayMs: 0 }, "inna-instancja");
  assert.equal(foreign.code, 6);
  assert.equal(foreign.out, "");
  for (const error of ["switch-off", "cooling-down", "foreign-turn", "unknown-caller"]) {
    const r = await withService(() => ({ status: 403, body: { ok: false, error, sentence: "", next: "" } }), ["set", "remote.access=on"], { askedDelayMs: 200 });
    assert.equal(r.code, 3, error);
    assert.equal(r.out, "", `${error}: no question was shown`);
  }
  for (const result of ["busy", "no-notch"]) {
    const r = await withService(() => ({ body: { id: "c1", result, results: [] } }), ["do", "multiplayer.invite"], { askedDelayMs: 200 });
    assert.equal(r.code, 3, result);
    assert.equal(r.out, "", `${result}: no question was shown`);
  }
});

test("przełącznik wyłączony: zdanie i krok z kontraktu, kod 3", async () => {
  const r = await withService(() => ({ status: 403, body: { ok: false, error: "switch-off", sentence: "x", next: "y" } }), ["set", "notch.sound=off"]);
  assert.equal(r.code, 3);
  assert.equal(r.out, "");
  assert.equal(r.err, "modularos: agents may not change modularOS on this Mac right now.\n"
    + "next: the person can turn it on in Settings… > Agents > \"Let agents change modularOS\".\n");
});

// ── Każdy kod wyjścia ──

test("kod 2: zły klucz, zła wartość, wartość spoza agentValues, para exposes z drugą parą — bez żądania do usługi", async () => {
  const cases: [string[], RegExp][] = [
    [["set", "notch.nope=on"], /^modularos: there is no setting named notch\.nope\.\nnext: run modularos list to see the keys\.\n$/],
    [["set", "notch.sound=loud"], /^modularos: notch\.sound cannot be set to that value\.\nnext: use one of: on, off\.\n$/],
    [["set", "agents.may-change=on"], /^modularos: an agent may only set agents\.may-change to off\.\nnext: the person changes it in Settings… > Agents > "Let agents change modularOS"\.\n$/],
    [["set", "remote.access=on", "notch.sound=on"], /^modularos: remote\.access needs the person's click in modularOS, so it goes alone\.\nnext: run modularos set remote\.access=on by itself, then set the rest\.\n$/],
    [["set", "notch.sound"], /^modularos: set takes KEY=VALUE pairs\.\n/],
    [["set", "a.b=1", "a.c=1", "a.d=1", "a.e=1", "a.f=1", "a.g=1"], /^modularos: set takes one to 5 KEY=VALUE pairs/],
    [["set", "voice.key=x"], /^modularos: voice\.key is secret, so the command only says whether it is set\.\n/],
    [["get"], /^modularos: name at least one key\.\n/],
    [["get", "nope.key"], /^modularos: there is no setting named nope\.key\.\n/],
    [["list", "nope"], /^modularos: there is no page named nope\.\n/],
    [["show", "nope"], /^modularos: there is no screen named nope\.\n/],
    [["do", "notch.sound"], /^modularos: notch\.sound is a setting, not an action\.\n/],
    [["frobnicate"], /^modularos: there is no command named frobnicate\.\nnext: run modularos guide\.\n$/],
    [[], /^modularos: this is not a modularos command\.\n/],
  ];
  for (const [argv, want] of cases) {
    const r = await withService(() => { throw new Error("no request expected"); }, argv);
    assert.equal(r.code, 2, argv.join(" "));
    assert.match(r.err, want, argv.join(" "));
    assert.equal(r.out, "", argv.join(" "));
    assert.equal(r.seen.length, 0, `${argv.join(" ")}: the command must not talk to the service`);
  }
});

test("kod 3, 2 i 6 dla każdej klasy odmowy usługi", async () => {
  const want: Record<string, number> = {
    "remote": 3, "unknown-caller": 3, "use-command": 3, "service-spawned": 3, "foreign-turn": 3, "switch-off": 3, "cooling-down": 3,
    "busy": 3, "no-notch": 3, "agent-value": 2, "bad-key": 2, "bad-value": 2, "one-exposes": 2, "no-app": 6, "old-app": 6,
    "no-session": 3, "pin-limit": 3, "reports-off": 3, "reports-inactive": 3, "reports-not-ready": 3, "report-limit": 3,
  };
  assert.deepEqual(Object.keys(want).sort(), [...AGENT_REFUSALS].sort());
  for (const error of AGENT_REFUSALS) {
    const r = await withService(() => ({ status: 403, body: { ok: false, error, sentence: "service text", next: "service step" } }), ["status"]);
    assert.equal(r.code, want[error], error);
    assert.equal(exitForRefusal(error), want[error], `${error}: one map for the command and wire.ts`);
    assert.ok(r.err.startsWith(NOTE), error);
    assert.match(r.err.slice(NOTE.length), /^modularos: [^\n]+\nnext: [^\n]+\n$/, error);
    assert.ok(!r.err.includes("service text") && !r.err.includes("service step"), `${error}: the command writes its own sentences`);
  }
  const old = await withService(() => ({ status: 409, body: { ok: false, error: "old-app", sentence: "", next: "" } }), ["get", "notch.sound"]);
  assert.match(old.err, /update modularOS/);
});

test("kod 4: nikt nie kliknął, zdanie zakazuje ponawiania", async () => {
  const r = await withService(() => ({ body: { id: "c1", result: "timeout", results: [] }, delayMs: 150 }), ["set", "remote.access=on"], { askedDelayMs: 10 });
  assert.equal(r.code, 4);
  assert.match(r.out, /^asked: /);
  assert.ok(r.err.includes("Nothing changed. Ask the person before trying again."), r.err);
  assert.match(r.err, /^modularos: [^\n]+\nnext: [^\n]+\n$/);
});

test("kod 4: usługa nie odpowiedziała w limicie polecenia", async () => {
  const r = await withService(() => ({ body: { id: "c1", result: "applied", results: [] }, delayMs: 2000 }), ["set", "notch.sound=on"], { changeTimeoutMs: 300 });
  assert.equal(r.code, 4);
  assert.match(r.err, /ask the person before trying again/);
});

test("kod 5: człowiek kliknął Not now, zdanie zakazuje pytania przez 10 minut", async () => {
  const r = await withService(() => ({ body: { id: "c1", result: "declined", results: [] } }), ["set", "remote.access=on"]);
  assert.equal(r.code, 5);
  assert.ok(r.err.includes("Do not ask again for 10 minutes."), r.err);
});

test("kod 3: busy i no-notch jako wynik zmiany", async () => {
  const busy = await withService(() => ({ body: { id: "c1", result: "busy", results: [] } }), ["set", "notch.sound=on"]);
  assert.equal(busy.code, 3);
  const nn = await withService(() => ({ body: { id: "c1", result: "no-notch", results: [] } }), ["set", "remote.access=on"]);
  assert.equal(nn.code, 3);
  assert.match(nn.err, /Settings… > Notch > "widget in the notch"/);
});

test("kod 6: brak usługi, martwy pid, cudza usługa, usługa bez odpowiedzi", async () => {
  const none = await cli(["status"], null);
  assert.equal(none.code, 6);
  assert.equal(none.err, NOTE + "modularos: modularOS is not running.\nnext: ask the person to open modularOS from Applications.\n");

  const svc = await service(() => ({ body: {} }));
  try {
    const dead = await cli(["set", "notch.sound=on"], { pid: 4_000_000, port: svc.port, instanceId: INSTANCE });
    assert.equal(dead.code, 6);
    assert.match(dead.err, /open modularOS from Applications/);
    assert.equal(svc.seen.length, 0, "a dead pid means no request at all");
  } finally { await svc.close(); }

  const foreign = await withService(() => { throw new Error("no agent request expected"); }, ["set", "notch.sound=on"], {}, "inna-instancja");
  assert.equal(foreign.code, 6);
  assert.match(foreign.err, /^modularos: the modularOS service on this Mac does not belong to this modularOS\.\nnext: ask the person to click Quit in the modularOS menu, then open modularOS from Applications\.\n$/);
  assert.equal(agentCalls(foreign.seen).length, 0);

  const closed = createServer();
  const port = await listen(closed);
  await new Promise<void>((ok) => closed.close(() => ok()));
  const starting = await cli(["status"], { pid: process.pid, port, instanceId: INSTANCE });
  assert.equal(starting.code, 6);
  assert.match(starting.err, /^note: [^\n]+\nmodularos: modularOS is starting or does not answer\.\n/);

  const codex = await cli(["status"], { pid: process.pid, port, instanceId: INSTANCE }, { env: { CODEX_SANDBOX: "seatbelt" } });
  assert.equal(codex.code, 6);
  assert.equal(codex.err, NOTE + "modularos: Codex's sandbox blocked the connection to modularOS.\n"
    + "next: ask the person to approve running modularos outside the sandbox, then run the same command again.\n");
});

test("kod 1: odpowiedź, której polecenie nie rozumie", async () => {
  const r = await withService(() => ({ status: 500, body: { what: "?" } }), ["status"]);
  assert.equal(r.code, 1);
  assert.equal(r.err, NOTE + "modularos: modularOS gave an answer this command does not understand.\nnext: tell the person what you tried.\n");
  const odd = await withService(() => ({ body: { id: "c1", result: "maybe" } }), ["set", "notch.sound=on"]);
  assert.equal(odd.code, 1);
});

test("kod 6: usługa bez tras /api/agent/* (404 not-found) albo z odmową spoza listy klas — zdanie o restarcie", async () => {
  const RESTART = "modularos: modularOS needs a restart or an update for the modularos command.\n"
    + "next: ask the person to click Quit in the modularOS menu, then open modularOS from Applications.\n";
  const old = (status: number, body: unknown) => () => ({ status, body });
  for (const argv of [["status"], ["set", "remote.access=on"], ["set", "notch.sound=on"], ["get", "notch.sound"], ["list"], ["log"], ["do", "update.check"], ["show", "connect"]]) {
    const r = await withService(old(404, { ok: false, error: "not-found" }), argv);
    assert.equal(r.code, 6, argv.join(" "));
    assert.equal(r.err.replace(NOTE, ""), RESTART, argv.join(" "));
    assert.equal(r.out, "", argv.join(" "));
  }
  const bare404 = await withService(old(404, {}), ["get", "notch.sound"]);
  assert.equal(bare404.code, 6);
  assert.equal(bare404.err, RESTART);
  const otherError = await withService(old(403, { ok: false, error: "brand-new-class" }), ["set", "notch.sound=on"]);
  assert.equal(otherError.code, 6);
  assert.equal(otherError.err, RESTART);
});

test("żadne zdanie next: nie odsyła do modularos status po błędzie, który status powtórzy", async () => {
  const cases: [Handler, string[]][] = [
    [() => ({ status: 404, body: { ok: false, error: "not-found" } }), ["status"]],
    [() => ({ status: 500, body: {} }), ["status"]],
    [() => ({ body: { id: "c1", result: "failed", results: [] } }), ["set", "notch.sound=on"]],
    [() => ({ body: { result: "maybe" } }), ["show", "connect"]],
  ];
  for (const [h, argv] of cases) {
    const r = await withService(h, argv);
    assert.notEqual(r.code, 0, argv.join(" "));
    assert.doesNotMatch(r.err, /^next: .*modularos status/m, `${argv.join(" ")}: ${r.err}`);
  }
});

test("not-available przy kluczach multiplayer.*: krok mówi, gdzie człowiek to włącza, nie „carry on”", () => {
  for (const key of ["multiplayer.invite", "multiplayer.on", "multiplayer.reach"]) {
    const op = findOp(key);
    assert.ok(op, key);
    const s = M.failedBecause("not-available", OPS, op);
    assert.doesNotMatch(s.next, /carry on/, key);
    assert.match(s.next, /^run modularos show multiplayer so the person can turn on what this needs in Settings… > Plugins > Multiplayer /, key);
    assert.match(s.next, /"Turn on Multiplayer"/, key);
    assert.match(s.next, /then run modularos get multiplayer\.on\.$/, key);
  }
  // Inne klucze bez zmian.
  const other = M.failedBecause("not-available", OPS, findOp("notch.sound"));
  assert.match(other.next, /^carry on without it/);
});

test("failed z przyczyną: jedno zdanie na przyczynę, krok z istniejącą drogą; bez przyczyny dawne zdanie; log pokazuje przyczynę", async () => {
  const seen = new Set<string>();
  for (const cause of AGENT_CAUSES) {
    const r = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause } }), ["set", "multiplayer.on=on"]);
    assert.equal(r.code, AGENT_EXIT.other, cause);
    const lines = r.err.trimEnd().split("\n");
    assert.equal(lines.length, 2, cause);
    assert.match(lines[0], /^modularos: \S/, cause);
    assert.match(lines[1], /^next: \S/, cause);
    assert.doesNotMatch(r.err, /could not make the change/, cause);
    // Krok `next:` wskazuje tylko ekran z listy albo polecenie modularos.
    for (const m of r.err.matchAll(/modularos show ([a-z-]+)/g)) assert.ok(OPS.screens.some((x) => x.id === m[1]), `${cause}: ${m[1]}`);
    seen.add(lines[0]);
  }
  assert.equal(seen.size, AGENT_CAUSES.length, "każda przyczyna ma własne zdanie");
  const wait = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "keychain-waiting" } }), ["set", "multiplayer.on=on"]);
  assert.match(wait.err, /nothing was undone/);
  assert.match(wait.err, /modularos get multiplayer\.on/);
  // Bez jednej operacji (paczka kilku zmian): krok podaje prawdziwy klucz do odczytu, nie znacznik.
  const many = M.failedBecause("keychain-waiting", OPS, undefined);
  assert.match(many.next, /then run modularos get multiplayer\.on\.$/);
  assert.ok(findOp("multiplayer.on"), "klucz z kroku jest na liście");
  assert.doesNotMatch(many.next, /\bKEY\b/);
  // Pęk nie dał odczytu: przełącznik zostaje, więc zdanie nie mówi, że nic się nie zmieniło.
  const denied = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "keychain-denied" } }), ["set", "multiplayer.on=on"]);
  assert.match(denied.err, /not on yet; it turns on once modularOS can read it/);
  assert.doesNotMatch(denied.err, /nothing changed/);
  const mp = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "not-confirmed" } }), ["set", "multiplayer.on=on"]);
  assert.match(mp.err, /next: run modularos show multiplayer so the person can change "/);
  // Przyczyna spoza listy = dawne zdanie, bez tekstu od usługi.
  const odd = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "Nora's Mac" } }), ["set", "notch.sound=on"]);
  assert.equal(odd.err, "modularos: modularOS could not make the change.\nnext: tell the person what you tried.\n");
  const log = await withService(() => ({ body: { entries: [
    { at: "2026-11-28T10:00:00Z", agent: "claude", key: "multiplayer.on", value: "on", result: "failed", cause: "keychain-waiting" },
    { at: "2026-11-28T10:01:00Z", agent: "claude", key: "notch.sound", value: "on", result: "failed" },
  ] } }), ["log"]);
  assert.equal(log.code, 0);
  assert.match(log.out, /multiplayer\.on=on failed \(waiting for the person's answer in the macOS keychain window\)/);
  assert.match(log.out, /notch\.sound=on failed \(no reason recorded\)/);
  assert.doesNotMatch(log.out, /didn.t work/);
});

test("unknown-caller: zdanie i krok polecenia", async () => {
  const r = await withService(() => ({ status: 403, body: { ok: false, error: "unknown-caller", sentence: "", next: "" } }), ["get", "notch.sound"]);
  assert.equal(r.code, 3);
  assert.equal(r.err, "modularos: modularOS could not tell who is asking.\nnext: open the Terminal app and run it there, or ask your agent to run it.\n");
});

test("note: status mówi o podstawionym miejscu usługi (bez ścieżki), inne polecenia i domyślne miejsce milczą", async () => {
  const h: Handler = () => ({ body: { schema: 1, version: "1.1.0-beta.4", build: "7", switch: true, problems: [], values: {} } });
  const st = await withService(h, ["status"]);
  assert.equal(st.err, NOTE);
  const dir = dockDir(null);
  try {
    assert.ok(!NOTE.includes(dir));
    let err = "";
    const code = await run(["status"], { out: () => {}, err: (s) => { err += s; }, env: { MC_DOCK_PORT: "47961" }, home: dir });
    assert.equal(code, 6);
    assert.ok(err.startsWith(NOTE), "MC_DOCK_PORT alone is a non-default location too");
    err = "";
    // Domyślne miejsce w katalogu tymczasowym podanym jako katalog domowy (bez locka: nic nie odpowiada).
    const plain = await run(["status"], { out: () => {}, err: (s) => { err += s; }, env: {}, home: dir });
    assert.equal(plain, 6);
    assert.equal(err, "modularos: modularOS is not running.\nnext: ask the person to open modularOS from Applications.\n");
  } finally { rmSync(dir, { recursive: true, force: true }); }
  const get = await withService(() => ({ body: { values: { "notch.sound": "on" } } }), ["get", "notch.sound"]);
  assert.equal(get.err, "");
});

// ── Odczyty, akcje, ekrany ──

test("status, list, get, log, do i show: złote wyjścia", async () => {
  const handler: Handler = (s) => {
    if (s.url.startsWith("/api/agent/state")) {
      return { body: { schema: 1, version: "1.1.0-beta.4", build: "7", switch: true, problems: [], values: { "notch.sound": "on", "notch.dots": "auto", "owner.name": "Nora" } } };
    }
    if (s.url === "/api/agent/log") return { body: { entries: [{ at: "2026-01-02T03:04:05Z", agent: "claude", key: "notch.sound", value: "off", result: "applied" }] } };
    if (s.url === "/api/agent/show") return { body: { result: "shown" } };
    return { body: { id: "c1", result: "applied", results: [{ key: "update.check", result: "applied" }] } };
  };
  const st = await withService(handler, ["status"]);
  assert.equal(st.out, "modularOS 1.1.0-beta.4 (build 7)\nagents may change: on\nproblems: none\n");
  assert.equal(agentCalls(st.seen)[0].url, "/api/agent/state?keys=");
  const get = await withService(handler, ["get", "notch.sound", "owner.name"]);
  assert.equal(get.out, "notch.sound: on\nowner.name: Nora\n");
  assert.equal(agentCalls(get.seen)[0].url, "/api/agent/state?keys=notch.sound%2Cowner.name");
  const list = await withService(handler, ["list", "notch"]);
  assert.match(list.out, /^notch\.sound: on$/m);
  assert.match(list.out, /^notch\.dots: auto$/m);
  const log = await withService(handler, ["log"]);
  assert.equal(log.out, "2026-01-02T03:04:05Z: claude notch.sound=off applied\n");
  const d = await withService(handler, ["do", "update.check"]);
  assert.equal(d.code, 0);
  assert.equal(d.out, "applied: update.check\n");
  assert.deepEqual(agentCalls(d.seen)[0].body, { changes: [{ key: "update.check", value: "run" }] });
  const sh = await withService(handler, ["show", "connect"]);
  assert.equal(sh.out, "shown: connect\n");
  assert.deepEqual(agentCalls(sh.seen)[0].body, { screen: "connect" });
  assert.equal(st.err, NOTE);
  for (const r of [get, list, log, d, sh]) { assert.equal(r.code, 0); assert.equal(r.err, ""); }
  assert.equal(st.code, 0);
});

test("show past-prompts: linia next: każe czekać na człowieka i przeczytać wynik; po „Not now” powód decyzji, nie błąd", async () => {
  const shown = await withService(() => ({ body: { result: "shown" } }), ["show", "past-prompts"]);
  assert.equal(shown.code, 0);
  assert.equal(shown.out, "shown: past-prompts\n");
  assert.equal(shown.err, "next: the person looks at the modularOS window. Ask them to tell you when they are done, then run modularos get agents.past-prompts.\n");
  assert.ok(!/decid/.test(shown.err), "przy pustej historii nie ma decyzji: linia next: o niej nie mówi");
  assert.match(shown.err, /^next: .*tell you when they are done.*modularos get agents\.past-prompts\.$/m);
  const no = await withService(() => ({ body: { result: "declined" } }), ["show", "past-prompts"]);
  assert.equal(no.code, AGENT_EXIT.declined, "Not now człowieka = kod 5, nie odmowa ani błąd");
  assert.equal(no.out, "");
  assert.equal(no.err, "modularos: the person chose Not now; do not bring it up again.\nnext: carry on without past prompts.\n");
  // Inny ekran odmówiony (wyłącznie z tej samej odpowiedzi usługi): dawne zdanie, kod 3.
  const other = await withService(() => ({ body: { result: "declined" } }), ["show", "connect"]);
  assert.equal(other.code, AGENT_EXIT.refused);
  assert.match(other.err, /^modularos: modularOS did not open the screen\./);
  // Limit 10 minut (`cooling-down` z aplikacji) zostaje odmową z własnym zdaniem, bez zdania o decyzji.
  const cool = await withService(() => ({ status: 409, body: { ok: false, error: "cooling-down", sentence: "x", next: "y" } }), ["show", "past-prompts"]);
  assert.equal(cool.code, AGENT_EXIT.refused);
  assert.ok(!cool.err.includes("chose Not now"), cool.err);
  assert.equal(cool.err, "modularos: modularOS opened this window a few minutes ago; the person may still be deciding.\n"
    + "next: wait for the person, then run modularos get agents.past-prompts.\n");
  assert.ok(!/clicked|Not now/.test(cool.err), "nikt niczego nie kliknął");
  // Limit usługi (trzy ekrany na minutę) na każdym ekranie: własne zdanie, bez okna i bez decyzji człowieka.
  for (const screen of ["past-prompts", "connect"]) {
    const lim = await withService(() => ({ status: 409, body: { ok: false, error: "cooling-down", limit: "per-minute", sentence: "x", next: "y" } }), ["show", screen]);
    assert.equal(lim.code, AGENT_EXIT.refused);
    assert.equal(lim.err, "modularos: agents asked modularOS to open three screens in the last minute, so it did not open another one.\n"
      + "next: wait a minute, then run the command once more.\n", screen);
  }
  // Zmiana po „Not now” człowieka na karcie: dawne zdanie (tam ktoś naprawdę kliknął).
  const set = await withService(() => ({ status: 409, body: { ok: false, error: "cooling-down", sentence: "x", next: "y" } }), ["set", "notch.sound=off"]);
  assert.match(set.err, /^modularos: the person clicked Not now a few minutes ago\./);
});

// ── Maskowanie po stronie polecenia (test mutacji) ──

const NAME = "Nora";
const KEY = "sk_" + "f00dfeed1234" + "beefcafe5678";
const LINK = "modularos://invite/" + "0123abcd4567";

/** Atrapa, która odsyła sekret i imię w każdej odpowiedzi i w każdym polu. */
const leaky: Handler = (s) => {
  if (s.url.startsWith("/api/agent/state")) {
    return {
      body: {
        schema: 1, version: KEY, build: NAME, switch: true,
        problems: [{ id: "hooks", fix: `Ask ${NAME} for ${KEY}` }, { id: NAME, fix: "Open Connect." }],
        values: {
          "owner.name": NAME, "voice.key": KEY, "multiplayer.invite-link": LINK, "remote.password": KEY,
          "notch.sound": KEY, "notch.dots": NAME, "remote.address": "https://" + NAME + ".example",
        },
      },
    };
  }
  if (s.url === "/api/agent/log") {
    return {
      body: {
        entries: [
          { at: "2026-01-02T03:04:05Z", agent: "claude", key: "owner.name", value: NAME, result: "applied" },
          { at: "2026-01-02T03:04:06Z", agent: "codex", key: "notch.sound", value: KEY, result: "applied" },
          { at: NAME, agent: "claude", key: "notch.sound", value: "on", result: "applied" },
          { at: "2026-01-02T03:04:07Z", agent: NAME, key: "notch.sound", value: "on", result: "applied" },
          { at: "2026-01-02T03:04:08Z", agent: "claude", key: KEY, value: "on", result: "applied" },
        ],
      },
    };
  }
  return {
    body: {
      id: KEY, result: "applied",
      results: [{ key: "notch.sound", result: "applied", undo: KEY }, { key: "owner.name", result: "applied", undo: NAME }, { key: "notch.dots", result: "applied", undo: "auto" }],
    },
  };
};

const leaks = (text: string) => [NAME, KEY, LINK].filter((v) => text.includes(v));

async function leakRun(mask: boolean): Promise<Record<string, string>> {
  const out: Record<string, string> = {};
  for (const argv of [["status"], ["list"], ["list", "notch"], ["log"], ["set", "notch.sound=on", "owner.name=Sam", "notch.dots=projects"]]) {
    const r = await withService(leaky, argv, { mask });
    assert.equal(r.code, 0, `${argv.join(" ")}: ${r.err}`);
    out[argv.join(" ")] = r.out + r.err;
  }
  return out;
}

test("status, list, log, set i undo: nie drukują sekretu ani imienia, które odsyła usługa", async () => {
  const outs = await leakRun(true);
  for (const [cmd, text] of Object.entries(outs)) assert.deepEqual(leaks(text), [], `${cmd}:\n${text}`);
  assert.match(outs["status"], /^modularOS unknown \(build unknown\)\n/);
  assert.match(outs["list"], /^owner\.name: set$/m);
  assert.match(outs["list"], /^voice\.key: set$/m);
  assert.match(outs["list"], /^notch\.sound: unknown$/m);
  assert.match(outs["log"], /claude owner\.name=set applied/);
  assert.equal(outs["log"].trim().split("\n").length, 2);
  assert.equal(outs["set notch.sound=on owner.name=Sam notch.dots=projects"],
    "applied: notch.sound=on\napplied: owner.name\napplied: notch.dots=projects\nundo: modularos set notch.dots=auto\n");
  assert.ok(!outs["set notch.sound=on owner.name=Sam notch.dots=projects"].includes("Sam"));
  const get = await withService(leaky, ["get", "owner.name", "voice.key", "multiplayer.invite-link", "notch.sound"]);
  assert.equal(get.out, `owner.name: ${NAME}\nvoice.key: set\nmultiplayer.invite-link: set\nnotch.sound: unknown\n`);
});

test("mutacja: bez maskowania po stronie polecenia ta sama atrapa przecieka do wydruku", async () => {
  const outs = await leakRun(false);
  for (const cmd of ["status", "list", "log", "set notch.sound=on owner.name=Sam notch.dots=projects"]) {
    assert.notDeepEqual(leaks(outs[cmd]), [], `${cmd}: the leak test would not notice masking turned off`);
  }
});

test("log: wartość personal wychodzi tylko jako set / not set, nigdy jako tekst od usługi", async () => {
  const svc: Handler = () => ({ body: { entries: [
    { at: "2026-01-02T03:04:05Z", agent: "claude", key: "owner.name", value: "Nora", result: "applied" },
    { at: "2026-01-02T03:04:06Z", agent: "terminal", key: "owner.name", value: "", result: "applied" },
  ] } });
  const r = await withService(svc, ["log"]);
  assert.equal(r.code, 0, r.err);
  assert.ok(!r.out.includes("Nora") && !r.err.includes("Nora"), r.out);
  assert.match(r.out, /claude owner\.name=set applied/);
  // Warstwa polecenia sama, bez renderera: wartość osobista nie przechodzi przez cleanLog.
  const clean = cleanLog(OPS, [{ at: "2026-01-02T03:04:05Z", agent: "claude", key: "owner.name", value: "Nora", result: "applied" },
    { at: "2026-01-02T03:04:06Z", agent: "codex", key: "voice.key", value: "abc123", result: "applied" }]);
  assert.deepEqual(clean.map((e) => e.value), ["set", "set"]);
  assert.ok(!JSON.stringify(clean).includes("Nora"));
});

test("status: pierwsza linia niesie tylko wersję w postaci wydania, inny tekst od usługi = unknown", async () => {
  const first = async (version: unknown) => {
    const r = await withService(() => ({ body: { schema: 1, version, build: "7", switch: true, values: {}, problems: [] } }), ["status"]);
    assert.equal(r.code, 0, r.err);
    return r.out.split("\n")[0];
  };
  for (const v of ["1.1.0-beta.4", "1.1.0", "2.0.1-rc.1", "1.2"]) assert.equal(await first(v), `modularOS ${v} (build 7)`);
  for (const v of ["1.1.0-Nora", "1.1.0+Sam", "1.1.0-beta.4-see-notes", "1Nora", "1.1.0-beta.4.", "v1.1.0", 7]) {
    assert.equal(await first(v), "modularOS unknown (build 7)", String(v));
  }
});

// ── Zamknięta lista problemów `status` ──

const PATH_FIX = "Open /Users/x/Projects/Nora-secret-plan in Finder";
const problemsSvc: Handler = () => ({
  body: {
    schema: 1, version: "1.1.0-beta.4", build: "7", switch: true, values: {},
    problems: [
      { id: "hooks", fix: PATH_FIX }, { id: "projekt-sam", fix: "Ask Nora." }, { id: "notch-widget", fix: "run rm -rf ~" },
      { id: "hooks", fix: "again" }, { id: 7, fix: "x" }, { id: "Nora", fix: "y" },
    ],
  },
});

test("status: drukuje tylko id z listy polecenia i własne zdania, nigdy fix ani id od usługi", async () => {
  const r = await withService(problemsSvc, ["status"]);
  assert.equal(r.code, 0);
  assert.equal(r.out, "modularOS 1.1.0-beta.4 (build 7)\nagents may change: on\n"
    + `problem: hooks\nfix: ${PROBLEMS.hooks}\n`
    + `problem: notch-widget\nfix: ${PROBLEMS["notch-widget"]}\n`
    + "problem: other\nfix: ask the person to open modularOS and look at this.\n");
  for (const bad of ["/Users", "sam", "Nora", "Finder", "rm -rf", "projekt", "again"]) assert.ok(!r.out.includes(bad), `${bad} in:\n${r.out}`);
  assert.deepEqual(cleanProblems([{ id: "__proto__", fix: "x" }, { id: "constructor" }]), [{ id: "other", fix: "ask the person to open modularOS and look at this." }]);
  assert.deepEqual(cleanProblems("hooks"), []);
  assert.deepEqual(cleanProblems([]), []);
});

test("mutacja: status bez zamkniętej listy drukuje fix i id od usługi (test wyżej by to zauważył)", async () => {
  const r = await withService(problemsSvc, ["status"], { mask: false });
  assert.ok(r.out.includes(PATH_FIX) && r.out.includes("projekt-sam"), r.out);
});

test("zdania listy problemów wskazują prawdziwe wiersze Settings", () => {
  assert.equal(PROBLEMS["notch-widget"], `the person turns on ${where(OPS, findOp("notch.widget")!)}.`);
  assert.equal(PROBLEMS.switch, `the person can turn it on in ${where(OPS, findOp("agents.may-change")!)}.`);
});

// ── Maskowanie po stronie polecenia bez renderera (każda linia ma własny test) ──

test("cleanValue: secret zawsze set / not set, także w get", () => {
  const op = findOp("voice.key")!;
  assert.equal(op.value, "secret");
  assert.equal(cleanValue(op, KEY, false), "set");
  assert.equal(cleanValue(op, KEY, true), "set");
  assert.equal(cleanValue(op, "", true), "not set");
  assert.equal(cleanValue(op, "not set", false), "not set");
});

test("cleanValue: personal poza get jako set / not set, w get jawnie", () => {
  const op = findOp("owner.name")!;
  assert.equal(op.value, "personal");
  assert.equal(cleanValue(op, NAME, false), "set");
  assert.equal(cleanValue(op, "", false), "not set");
  assert.equal(cleanValue(op, NAME, true), NAME);
  assert.equal(cleanValue(op, "", true), "not set");
});

test("cleanValue: wartość spoza listy jako unknown, brak operacji jako unknown, akcja bez wartości", () => {
  assert.equal(cleanValue(findOp("notch.sound"), KEY, false), "unknown");
  assert.equal(cleanValue(findOp("notch.sound"), "on", false), "on");
  assert.equal(cleanValue(undefined, "on", false), "unknown");
  assert.equal(cleanValue(findOp("notch.sound"), 1, false), "unknown");
  assert.equal(cleanValue(findOp("update.check"), "run", false), undefined);
});

test("cleanUndo: tylko plain, tylko dozwolone, tylko wysłane klucze; personal i secret puste", () => {
  const personal = cleanUndo(OPS, [{ key: "owner.name", value: "Sam" }], [{ key: "owner.name", result: "applied", undo: NAME }]);
  assert.deepEqual(personal, {});
  const plain = cleanUndo(OPS, [{ key: "notch.sound", value: "on" }, { key: "notch.dots", value: "projects" }],
    [{ key: "notch.sound", undo: KEY }, { key: "notch.dots", undo: "auto" }, { key: "notch.unsent", undo: "off" }]);
  assert.deepEqual(plain, { "notch.dots": "auto" });
  assert.deepEqual(cleanUndo(OPS, [{ key: "notch.sound", value: "on" }], "x"), {});
});

test("cleanUndo: pełne polecenie aplikacji dla tego samego klucza daje poprzednią wartość", () => {
  const sent = [{ key: "notch.sound", value: "on" }, { key: "notch.dots", value: "projects" }];
  assert.deepEqual(cleanUndo(OPS, sent, [
    { key: "notch.sound", result: "applied", undo: "modularos set notch.sound=off" },
    { key: "notch.dots", result: "applied", undo: "auto" },
  ]), { "notch.sound": "off", "notch.dots": "auto" });
});

test("cleanUndo: pełne polecenie z innym kluczem, drugim argumentem, dopiskiem albo wartością spoza listy odrzucone", () => {
  const sent = [{ key: "notch.sound", value: "on" }];
  const bad = [
    "modularos set notch.dots=auto",
    "modularos set notch.sound=off notch.dots=auto",
    "modularos set notch.sound=off notch.sound=on",
    "modularos set notch.sound=off; rm x",
    "modularos set notch.sound=off;",
    "modularos set notch.sound=off | sh",
    "modularos set notch.sound=off|sh",
    "modularos set notch.sound=off && echo",
    "modularos set notch.sound=$(off)",
    "modularos set notch.sound=`off`",
    "modularos set notch.sound=off\n",
    "modularos set notch.sound=off\u0007",
    "modularos set notch.sound=loud",
    "modularos set notch.sound=",
    "modularos set notch.sound",
    "modularos set  notch.sound=off",
    "modularos do notch.sound=off",
    "modularos set notch.sound==off",
  ];
  for (const undo of bad) {
    assert.deepEqual(cleanUndo(OPS, sent, [{ key: "notch.sound", result: "applied", undo }]), {}, JSON.stringify(undo));
  }
  assert.deepEqual(cleanUndo(OPS, [{ key: "owner.name", value: "Sam" }],
    [{ key: "owner.name", result: "applied", undo: "modularos set owner.name=Nora" }]), {});
});

test("set: pełne polecenie undo z aplikacji drukuje linię undo:, a odrzucone nie drukuje żadnej", async () => {
  const ok = await withService(applied([{ key: "notch.sound", undo: "modularos set notch.sound=off" },
    { key: "notch.dots", undo: "modularos set notch.dots=auto" }]), ["set", "notch.sound=on", "notch.dots=projects"]);
  assert.equal(ok.code, 0);
  assert.equal(ok.out, "applied: notch.sound=on\napplied: notch.dots=projects\nundo: modularos set notch.sound=off notch.dots=auto\n");
  const bad = await withService(applied([{ key: "notch.sound", undo: "modularos set notch.dots=auto" }]), ["set", "notch.sound=on"]);
  assert.equal(bad.code, 0);
  assert.equal(bad.out, "applied: notch.sound=on\n");
});

// ── `report` i `mark` ──

const REPORT_TEXT = "I tried ZNACZNIK-TEKST twice. It said failed.";

test("report: tekst jako argument idzie do usługi, wyjście to numer i liczba masek, nigdy tekst", async () => {
  const r = await withService(() => ({ body: { result: "sent", code: "MO-ABC234", masked: 2 } }), ["report", "--kind", "problem", REPORT_TEXT]);
  assert.equal(r.code, 0);
  assert.equal(r.out, "sent: MO-ABC234\nmasked: 2\n");
  assert.ok(!r.out.includes("ZNACZNIK") && !r.err.includes("ZNACZNIK"), "tekst nie wraca na wyjście");
  const calls = agentCalls(r.seen);
  assert.deepEqual(calls, [{ method: "POST", url: "/api/agent/report", body: { kind: "problem", text: REPORT_TEXT } }]);
});

test("report: tekst ze stdin, rodzaj setup-note; zapisane w kolejce = saved", async () => {
  const r = await withService(() => ({ body: { result: "queued", code: "MO-ABC234", masked: 0 } }), ["report", "--kind=setup-note"],
    { stdin: async () => "Setup went fine.\nMultiplayer step was unclear.\n" });
  assert.equal(r.code, 0);
  assert.equal(r.out, "saved: MO-ABC234\nmasked: 0\n");
  assert.equal((agentCalls(r.seen)[0].body as { kind?: string }).kind, "setup-note");
});

test("report: zły rodzaj, pusty tekst i tekst ponad limit = kod 2 bez połączenia", async () => {
  for (const argv of [["report", "--kind", "bug", "x"], ["report", "--kind", "problem", "a", "b"]]) {
    const r = await withService(() => ({ body: {} }), argv);
    assert.equal(r.code, 2, argv.join(" "));
    assert.equal(agentCalls(r.seen).length, 0);
  }
  const empty = await withService(() => ({ body: {} }), ["report"], { stdin: async () => "  \n" });
  assert.equal(empty.code, 2);
  const long = await withService(() => ({ body: {} }), ["report", "x".repeat(2001)]);
  assert.equal(long.code, 2);
  assert.equal(agentCalls(long.seen).length, 0);
});

test("report: odpowiedź bez numeru albo z numerem spoza wzoru = nie wysłano (kod 1), nic z odpowiedzi na wyjściu", async () => {
  for (const body of [{ result: "sent", code: "MO-ZNACZNIK" }, { result: "failed" }, { result: "sent", code: "MO-abc234" }]) {
    const r = await withService(() => ({ body }), ["report", REPORT_TEXT]);
    assert.equal(r.code, 1, JSON.stringify(body));
    assert.equal(r.out, "");
    assert.ok(!r.err.includes("ZNACZNIK"));
  }
});

test("report: odmowy reports-off i report-limit mówią, że człowiek może wysłać sam (kod 3)", async () => {
  for (const error of ["reports-off", "report-limit"]) {
    const r = await withService(() => ({ status: 403, body: { ok: false, error, sentence: "s", next: "n" } }), ["report", REPORT_TEXT]);
    assert.equal(r.code, 3);
    assert.match(r.err, /Report a problem…/);
  }
});

test("report: trzy przyczyny odmowy mają trzy różne zdania (wyłączone przez człowieka / budowa bez wysyłki / jeszcze nie gotowe)", async () => {
  const say = async (error: string) => {
    const r = await withService(() => ({ status: 403, body: { ok: false, error, sentence: "s", next: "n" } }), ["report", REPORT_TEXT]);
    assert.equal(r.code, 3, error);
    return r.err;
  };
  const off = await say("reports-off");
  assert.match(off, /usage reports are off on this Mac/);
  assert.match(off, /Report a problem…/);
  const inactive = await say("reports-inactive");
  assert.match(inactive, /this build of modularOS sends nothing/);
  assert.doesNotMatch(inactive, /reports are off/, "budowa bez wysyłki to nie wyłączenie przez człowieka");
  assert.match(inactive, /only copies the text/, "Report a problem… w tej budowie też nie wysyła: zdanie mówi prawdę");
  const pending = await say("reports-not-ready");
  assert.match(pending, /try again in a moment/);
  assert.doesNotMatch(pending, /\boff\b/, "jeszcze nie gotowe: bez twierdzenia, że raporty są wyłączone");
  assert.doesNotMatch(pending, /sends nothing/);
  assert.equal(new Set([off, inactive, pending]).size, 3);
});

test("mark: krok z listy idzie do usługi; nieznany krok = kod 2 bez połączenia", async () => {
  const ok = await withService(() => ({ body: { result: "marked" } }), ["mark", "scan-asked"]);
  assert.equal(ok.code, 0);
  assert.equal(ok.out, "marked: scan-asked\n");
  assert.deepEqual(agentCalls(ok.seen), [{ method: "POST", url: "/api/agent/mark", body: { step: "scan-asked" } }]);
  for (const argv of [["mark", "ZNACZNIK-krok"], ["mark"], ["mark", "scan-yes", "scan-no"]]) {
    const r = await withService(() => ({ body: { result: "marked" } }), argv);
    assert.equal(r.code, 2, argv.join(" "));
    assert.equal(agentCalls(r.seen).length, 0);
    assert.ok(!r.err.includes("ZNACZNIK"));
  }
});

test("log: wpis zgłoszenia agenta pokazuje sam numer; wartość spoza wzoru nie wychodzi", async () => {
  const r = await withService(() => ({ body: { entries: [
    { at: "2026-11-30T12:00:00.000Z", agent: "claude", key: "about.report", value: "MO-ABC234", result: "applied" },
    { at: "2026-11-30T12:01:00.000Z", agent: "claude", key: "about.report", value: "ZNACZNIK tekst", result: "applied" },
  ] } }), ["log"]);
  assert.equal(r.code, 0);
  assert.match(r.out, /claude sent report MO-ABC234 applied/);
  assert.ok(!r.out.includes("ZNACZNIK"));
});

// ── Multiplayer: liczby par i krok dla człowieka ──

const PAIR_KEYS = OPS.operations.filter((o) => /^multiplayer\.(macs|people)\./.test(o.key)).map((o) => o.key);

test("liczby par Multiplayera: same liczby; imię, login, adres albo kod od usługi nie wychodzą", async () => {
  assert.equal(PAIR_KEYS.length, 11);
  for (const k of PAIR_KEYS) {
    const op = findOp(k)!;
    assert.equal(op.kind, "status", k);
    assert.equal(op.type, "int", k);
    assert.equal(op.class, "local", k);
    assert.equal(op.value, "plain", k);
  }
  const leak = ["Nora's MacBook", "sam@example.com", "nora-mac.tail1234.ts.net:8443", "valley · salmon · 67"];
  const values: Record<string, string> = {};
  PAIR_KEYS.forEach((k, i) => { values[k] = i < 4 ? leak[i] : String(i); });
  const r = await withService(() => ({ body: { schema: 1, version: "0", build: "0", switch: true, values, problems: [] } }), ["list", "multiplayer"]);
  assert.equal(r.code, 0);
  for (const s of leak) assert.ok(!r.out.includes(s) && !r.err.includes(s), s);
  assert.match(r.out, new RegExp(`${PAIR_KEYS[4].replace(/\./g, "\\.")}: 4`));
  for (const k of PAIR_KEYS.slice(0, 4)) assert.match(r.out, new RegExp(`${k.replace(/\./g, "\\.")}: unknown`));
});

test("do multiplayer.invite: po applied linia next: mówi o schowku, bez linku; dalej liczby par", async () => {
  const r = await withService(applied([{ key: "multiplayer.invite" }]), ["do", "multiplayer.invite"], { askedDelayMs: 200 });
  assert.equal(r.code, 0);
  assert.equal(r.out, "applied: multiplayer.invite\n");
  assert.match(r.err, /^next: the invite link is on the person's clipboard, and you never see it\. [^\n]*\n$/);
  assert.ok(!/modularos:\/\/|join#/.test(r.out + r.err), "the command never prints a link");
  // Każdy klucz i ekran w zdaniu istnieje na liście; droga drugiego Maca to `do multiplayer.join`.
  for (const m of r.err.matchAll(/modularos show ([a-z-]+)/g)) assert.ok(OPS.screens.some((x) => x.id === m[1]), m[0]);
  for (const m of r.err.matchAll(/modularos (?:get|do)((?: [a-z-]+\.[a-z.-]*[a-z])+)/g)) {
    for (const k of m[1].trim().split(" ")) assert.ok(!!findOp(k), `${m[0]}: ${k}`);
  }
  assert.ok(r.err.includes("modularos do multiplayer.join"));
});

test("do multiplayer.join: applied = czeka na ich Connect (waiting-for-them); no-link, not-ready i odmowa jako klasy", async () => {
  const ok = await withService(applied([{ key: "multiplayer.join" }]), ["do", "multiplayer.join"], { askedDelayMs: 200 });
  assert.equal(ok.code, 0);
  assert.equal(ok.out.split("\n").filter((l) => !l.startsWith("asked:")).join("\n"), "applied: multiplayer.join\n");
  assert.ok(ok.err.includes("waiting-for-them") && ok.err.includes("paired above 0 means connected"), ok.err);
  assert.ok(ok.err.includes("can't be reached yet, modularOS keeps trying while it's open"), "the #325 sentence for a Mac that is off");
  const none = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "no-link" } }), ["do", "multiplayer.join"]);
  assert.equal(none.code, 1);
  assert.match(none.err, /^modularos: there was no invite link modularOS could use on the clipboard, so nothing was sent\.\nnext: /);
  const notReady = await withService(() => ({ body: { id: "c1", result: "failed", results: [], cause: "not-ready" } }), ["do", "multiplayer.join"]);
  assert.equal(notReady.code, 1);
  assert.match(notReady.err, /^modularos: Multiplayer is not ready on this Mac yet, so nothing was sent\./);
  const no = await withService(() => ({ body: { id: "c1", result: "declined", results: [] } }), ["do", "multiplayer.join"]);
  assert.equal(no.code, 5);
  for (const r of [ok, none, notReady, no]) assert.ok(!/modularos:\/\/|join#|\.ts\.net/.test(r.out + r.err), "no link, host or name");
});

test("get przy waiting: linia next: dla człowieka; przy none bez niej", async () => {
  for (const k of ["multiplayer.pair", "multiplayer.confirm", "multiplayer.new-key", "multiplayer.trust-new-key"]) {
    const w = await withService(() => ({ body: { schema: 1, version: "0", build: "0", switch: true, values: { [k]: "waiting" }, problems: [] } }), ["get", k]);
    assert.equal(w.code, 0, k);
    assert.equal(w.out, `${k}: waiting\n`, k);
    assert.match(w.err, /^next: [^\n]+\n$/, k);
    assert.match(w.err, /Settings… > Plugins > Multiplayer/, k);
    // Część strony, w której człowiek znajdzie parę: prośba do decyzji i nowy klucz (etap 5) pod „Waiting for you”,
    // para czekająca na drugą stronę pod „People”.
    if (k === "multiplayer.pair") {
      assert.ok(w.err.includes(`under "${MP_PAGE.connected}"`) && w.err.includes(`"${MP_PAGE.pending}"`), k);
      assert.ok(!w.err.includes(MP_PAGE.waiting), k);
    } else {
      assert.ok(w.err.includes(`under "${MP_PAGE.waiting}" at the top of Settings… > Plugins > Multiplayer`), k);
    }
    for (const m of w.err.matchAll(/modularos (show|get) ([a-z-]+(?:\.[a-z-]+)*)/g)) {
      assert.ok(m[1] === "show" ? OPS.screens.some((x) => x.id === m[2]) : !!findOp(m[2]), `${k}: ${m[0]}`);
    }
    const n = await withService(() => ({ body: { schema: 1, version: "0", build: "0", switch: true, values: { [k]: "none" }, problems: [] } }), ["get", k]);
    assert.equal(n.out, `${k}: none\n`, k);
    assert.equal(n.err, "", k);
  }
});

test("nazwy części strony Multiplayera w linii next: są tymi z widoku", () => {
  const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
  const swift = readFileSync(join(root, "../../../apps/macos/Sources/MOCore/Multiplayer/MultiplayerSettingsClassic.swift"), "utf8");
  // Tytuły części strony biorą się z tych stałych (grupy `.waiting` i `.connected`).
  assert.ok(swift.includes(`public static let waiting = "${MP_PAGE.waiting}"`), MP_PAGE.waiting);
  assert.ok(swift.includes(`public static let connected = "${MP_PAGE.connected}"`), MP_PAGE.connected);
  assert.ok(swift.includes("MPClassicGroup(part: .waiting, title: Copy.waiting)"));
  assert.ok(swift.includes("MPClassicGroup(part: .connected, title: Copy.connected)"));
  // Stan pary z linku czekającej na drugą stronę: „…” w zdaniu agenta stoi w miejscu nazwy Maca albo osoby.
  assert.ok(swift.includes(`e.state = hint == nil ? "${MP_PAGE.pending.replace("…", "\\(n)")}"`), MP_PAGE.pending);
  assert.ok(AFTER_WAITING["multiplayer.confirm"].includes(`"${MP_PAGE.waiting}"`));
  assert.ok(AFTER_DONE["multiplayer.invite"].includes(`"${MP_PAGE.waiting}"`));
  assert.ok(AFTER_WAITING["multiplayer.pair"].includes(`"${MP_PAGE.connected}"`));
});
