// Stan na żywo wołającej sesji przez polecenie: `modularos set session.pinned=on|off`, `get session.place`,
// `set session.hidden=off`, `do list.clear-finished`, `do list.show-hidden` → atrapa odnajdywania (lock w katalogu
// tymczasowym, `/api/health`) → prawdziwy serwer tablicy z trasami `/api/agent/*` i werdyktem → atrapa aplikacji, która
// trzyma stan list per sesja i odpowiada na ramki `app.*` tak jak wykonawca w aplikacji. Cel zmiany pochodzi z sesji
// rozpoznanej przez werdykt; człowiek w Terminalu dostaje `no-session`; wyjście nie niesie nazw sesji, projektów ani
// folderów. Porty losowe na 127.0.0.1, nigdy 47823-47825.
import test from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { run } from "./main";
import { startDockServer, type DockServerHooks } from "../core/dock-server";
import { AgentTurns, ServiceTree } from "../core/agent-verdict";
import { identifyPeer, PeerGuard, type PeerInfo } from "../core/peer-guard";
import { ProcTable } from "../proc-table";
import type { AppHost, AppOp, AppReply } from "../hosts";
import { SessionStore } from "../session-store";
import type { HostCmdArgs } from "@mc/shared";

const OWNER_PORTS = new Set([47823, 47824, 47825]);
const PKG = "/Applications/modularOS.app";
const NODE = `${PKG}/Contents/Helpers/node`;
const CLI = `${PKG}/Contents/Resources/daemon/modularos.cjs`;
const SID = "c0ffee00-1111-4222-8333-444455556666";
const SELF = 900;
const AGENT_CLIENT = 202;
const HUMAN_CLIENT = 110;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ttys001  S    00:01 /bin/zsh -c modularos",
  `  ${AGENT_CLIENT}   201 ttys001  S    00:01 ${NODE} ${CLI} get session.place`,
  `  ${HUMAN_CLIENT}   101 ttys001  S    00:01 ${NODE} ${CLI} get session.place`,
  `  ${SELF}     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
].join("\n");
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [AGENT_CLIENT, 201, 201],
  [HUMAN_CLIENT, 101, HUMAN_CLIENT], [SELF, 1, 800]];
const INSTANCE = "atrapa-instancja-sesja";
/** Nazwy, które aplikacja zna, a które nie mogą wyjść poleceniem (sesja, projekt, folder). */
const NAMES = ["Nora quarterly deck", "acme-secret-project", "Sam"];

/** Atrapa aplikacji: stan listy per sesja, wykonanie tylko dla sesji z ramki (`from.sid`), jak wykonawca. */
class ListApp implements AppHost {
  readonly hello = { hostId: "app-1", app: "moduleone" as const, pid: 4321, vaultPath: null };
  calls: { op: AppOp; args: unknown }[] = [];
  pinned = new Map<string, boolean>();
  hidden = new Map<string, boolean>([[SID, true]]);
  pinLimit = false;
  oldApp = false;
  cleared = 0;
  shown = 0;
  place(sid: string): string {
    if (this.hidden.get(sid)) return "under-others/hidden";
    return this.pinned.get(sid) ? "on-list" : "under-others/list-full";
  }
  value(sid: string, k: string): string | undefined {
    if (k === "session.pinned") return this.pinned.get(sid) ? "on" : "off";
    if (k === "session.hidden") return this.hidden.get(sid) ? "on" : "off";
    if (k === "session.place") return this.place(sid);
    // Odpowiedź aplikacji nie jest dowodem bezpieczeństwa: nazwy w odpowiedzi mają odpaść po drodze.
    if (k === "owner.name") return NAMES[2];
    return k === "notch.sound" ? "on" : NAMES[0];
  }
  async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
    this.calls.push({ op, args });
    const reply = (value: unknown) => ({ ok: true, value }) as AppReply<K>;
    if (op === "app.read") {
      const a = args as HostCmdArgs["app.read"];
      if (this.oldApp && a.keys.some((k) => k.startsWith("session."))) return { ok: false, why: "error" } as AppReply<K>;
      const sid = a.from?.sid ?? "";
      return reply({ values: Object.fromEntries(a.keys.map((k) => [k, this.value(sid, k)])) });
    }
    if (op === "app.log") return reply({ entries: [] });
    if (op === "app.show") return reply({ result: "shown" });
    const a = args as HostCmdArgs["app.do"];
    if (this.oldApp && a.changes.some((c) => c.key.startsWith("session."))) return { ok: false, why: "error" } as AppReply<K>;
    const sid = a.from.sid;
    const results: { key: string; result: "applied"; undo?: string }[] = [];
    for (const c of a.changes) {
      if (c.key.startsWith("session.") && !sid) return reply({ result: "failed", results: [], reason: "no-session" });
      if (c.key === "session.pinned") {
        if (c.value === "on" && this.pinLimit) return reply({ result: "failed", results: [], reason: "pin-limit" });
        const before = this.pinned.get(sid!) ? "on" : "off";
        this.pinned.set(sid!, c.value === "on");
        results.push({ key: c.key, result: "applied", ...(before !== c.value ? { undo: `modularos set session.pinned=${before}` } : {}) });
      } else if (c.key === "session.hidden") {
        this.hidden.set(sid!, c.value === "on");
        results.push({ key: c.key, result: "applied" });
      } else {
        if (c.key === "list.clear-finished") this.cleared++;
        if (c.key === "list.show-hidden") { this.shown++; this.hidden.clear(); }
        results.push({ key: c.key, result: "applied" });
      }
    }
    return reply({ result: "applied", results });
  }
}

async function listen(server: Server): Promise<number> {
  for (;;) {
    await new Promise<void>((ok) => server.listen(0, "127.0.0.1", ok));
    const p = (server.address() as { port: number }).port;
    if (!OWNER_PORTS.has(p)) return p;
    await new Promise<void>((ok) => server.close(() => ok()));
  }
}

interface Rig { app: ListApp; client: { pid: number }; cmd(...argv: string[]): Promise<{ code: number; out: string; err: string }> }

async function rig(t: { after(fn: () => unknown): void }): Promise<Rig> {
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const app = new ListApp();
  const client = { pid: AGENT_CLIENT };
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    setSettings: async () => { throw new Error("no settings writes in this test"); },
  };
  const identify = async (): Promise<PeerInfo> => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: `p${client.pid}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
    procTable: table, envOf: async () => "", selfPid: 4242,
  });
  const real = await startDockServer(0, hooks, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify, procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
      tree: new ServiceTree({ selfPid: SELF, ps: async () => [[process.pid, 1, process.pid], ...ROWS].map((r) => r.join(" ")).join("\n") }),
      sessionForPid: (pid) => (pid === 200 ? SID : null), turns: new AgentTurns(), folderOf: (sid) => (sid ? NAMES[1] : ""),
      version: () => ({ version: "1.1.0-beta.4", build: "14" }), app: () => app, switchOn: () => true,
    },
  });
  t.after(() => real.close());
  const front = createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", async () => {
      const text = Buffer.concat(chunks).toString("utf8");
      if (req.url === "/api/health") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ mode: "daemon", daemon: { instanceId: INSTANCE } }));
        return;
      }
      const headers: Record<string, string> = { "X-MC-Dock": "1" };
      if (text) headers["Content-Type"] = "application/json";
      const r = await fetch(`http://127.0.0.1:${real.port}${req.url}`, { method: req.method, headers, body: text || undefined });
      res.writeHead(r.status, { "Content-Type": "application/json" });
      res.end(await r.text());
    });
  });
  const port = await listen(front);
  t.after(() => new Promise<void>((ok) => { front.closeAllConnections(); front.close(() => ok()); }));
  const dir = mkdtempSync(join(tmpdir(), "modularos-session-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, "dockd.lock"), JSON.stringify({ pid: process.pid, port, instanceId: INSTANCE, startedAt: Date.now(), version: "0" }));
  return {
    app, client,
    cmd: async (...argv: string[]) => {
      let out = "", err = "";
      const code = await run(argv, { out: (s) => { out += s; }, err: (s) => { err += s; }, env: { MC_DOCK_DIR: dir }, home: dir });
      return { code, out, err };
    },
  };
}

function noNames(r: { out: string; err: string }, what: string): void {
  for (const n of NAMES) assert.ok(!r.out.includes(n) && !r.err.includes(n), `${what}: "${n}" w wyjściu`);
}

test("stan na żywo wołającej sesji: pin, place, hidden=off i akcje zbiorcze przez prawdziwą trasę usługi", async (t) => {
  const r = await rig(t);
  const place0 = await r.cmd("get", "session.place");
  assert.deepEqual([place0.code, place0.out, place0.err], [0, "session.place: under-others/hidden\n", ""]);
  const show = await r.cmd("set", "session.hidden=off");
  assert.deepEqual([show.code, show.out], [0, "applied: session.hidden=off\n"]);
  const pin = await r.cmd("set", "session.pinned=on");
  assert.deepEqual([pin.code, pin.out], [0, "applied: session.pinned=on\nundo: modularos set session.pinned=off\n"]);
  assert.equal(r.app.pinned.get(SID), true, "przypięta sesja wołającego");
  const got = await r.cmd("get", "session.place", "session.pinned", "session.hidden");
  assert.equal(got.out, "session.place: on-list\nsession.pinned: on\nsession.hidden: off\n");
  // Linia undo: wklejona jako polecenie cofa przypięcie.
  const undo = await r.cmd(...pin.out.split("\n")[1].replace("undo: modularos ", "").split(" "));
  assert.deepEqual([undo.code, undo.out], [0, "applied: session.pinned=off\nundo: modularos set session.pinned=on\n"]);
  assert.equal(r.app.pinned.get(SID), false);
  assert.deepEqual([(await r.cmd("do", "list.clear-finished")).out, (await r.cmd("do", "list.show-hidden")).out],
    ["applied: list.clear-finished\n", "applied: list.show-hidden\n"]);
  assert.deepEqual([r.app.cleared, r.app.shown], [1, 1]);
  // Każda ramka sesji niesie sesję z werdyktu; ramki akcji zbiorczych i zwykłe bez niej.
  for (const c of r.app.calls) {
    const keys = c.op === "app.read" ? (c.args as HostCmdArgs["app.read"]).keys : (c.args as HostCmdArgs["app.do"]).changes.map((x) => x.key);
    const from = (c.args as { from?: { sid?: string } }).from;
    assert.equal(from?.sid, keys.some((k) => k.startsWith("session.")) ? SID : undefined, JSON.stringify(c.args));
  }
  for (const x of [place0, show, pin, got, undo]) noNames(x, "wyjście");
});

test("agent nie ukrywa sesji; pełny limit przypięć i człowiek bez sesji dostają czytelną odmowę; wyjście bez nazw", async (t) => {
  const r = await rig(t);
  const hide = await r.cmd("set", "session.hidden=on");
  assert.equal(hide.code, 2);
  assert.match(hide.err, /^modularos: an agent may only set session\.hidden to off\.\nnext: the person changes it in Notch > "Hide"\.\n$/);
  r.app.pinLimit = true;
  const full = await r.cmd("set", "session.pinned=on");
  assert.equal(full.code, 3);
  assert.match(full.err, /^modularos: the pinned list is full, so this session was not pinned\.\n/);
  assert.equal(r.app.pinned.get(SID), undefined);
  r.client.pid = HUMAN_CLIENT;
  for (const argv of [["get", "session.place"], ["set", "session.pinned=on"], ["set", "session.hidden=off"]]) {
    const x = await r.cmd(...argv);
    assert.equal(x.code, 3, argv.join(" "));
    assert.match(x.err, /^modularos: session keys act only on the agent session that runs the command/, argv.join(" "));
    noNames(x, argv.join(" "));
  }
  // Akcje zbiorcze nie potrzebują sesji.
  assert.equal((await r.cmd("do", "list.clear-finished")).code, 0);
  // Strona sesji u człowieka: sama odmowa; pełne `list`: klucze sesji bez wartości, reszta bez nazw.
  assert.equal((await r.cmd("list", "session")).code, 3);
  const list = await r.cmd("list");
  assert.equal(list.code, 0);
  assert.ok(list.out.includes("session.pinned: unknown\nsession.hidden: unknown\nsession.place: unknown\nlist.clear-finished: action\n"), list.out);
  noNames(list, "list");
  for (const x of [hide, full]) noNames(x, "odmowa");
});

test("zgodność: aplikacja bez session.* — odczyt i zmiana sesji to old-app, reszta polecenia działa", async (t) => {
  const r = await rig(t);
  r.app.oldApp = true;
  const place = await r.cmd("get", "session.place");
  assert.equal(place.code, 6);
  assert.match(place.err, /too old/);
  assert.equal((await r.cmd("set", "session.pinned=on")).code, 6);
  const mixed = await r.cmd("get", "notch.sound", "session.place");
  assert.deepEqual([mixed.code, mixed.out], [0, "notch.sound: on\nsession.place: unknown\n"]);
  assert.equal((await r.cmd("set", "notch.sound=off")).code, 0);
  assert.equal((await r.cmd("do", "list.clear-finished")).code, 0);
  assert.equal((await r.cmd("status")).code, 0);
});
