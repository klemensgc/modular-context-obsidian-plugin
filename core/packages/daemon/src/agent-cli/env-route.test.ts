// Środowisko pracy, Multiplayer i superagent przez polecenie: `modularos list this-mac`, `get mac.* multiplayer.*`,
// `status` z problemami, `set plus.add-context=on|off`, `show tailscale`, `show add-folder` → atrapa odnajdywania (lock
// w katalogu tymczasowym, `/api/health`) → prawdziwy serwer tablicy z trasami `/api/agent/*` i werdyktem → atrapa
// aplikacji, która odpowiada na ramki `app.*`. Atrapa podaje w odpowiedziach nazwy, ścieżki i wersje: wyjście polecenia
// ich nie niesie. Stara aplikacja (odrzuca ramki z nowszymi kluczami) i stara usługa (lista bez nowszych kluczy) nie
// psują reszty polecenia. Porty losowe na 127.0.0.1, nigdy 47823-47825.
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
import { OPS } from "../agent-ops/ops";
import { isLateKey, LATE_SCREENS, type AgentOpsList } from "../agent-ops/wire";
import type { HostCmdArgs } from "@mc/shared";

const OWNER_PORTS = new Set([47823, 47824, 47825]);
const PKG = "/Applications/modularOS.app";
const NODE = `${PKG}/Contents/Helpers/node`;
const CLI = `${PKG}/Contents/Resources/daemon/modularos.cjs`;
const SID = "c0ffee00-2222-4333-8444-555566667777";
const SELF = 900;
const AGENT_CLIENT = 202;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ttys001  S    00:01 /bin/zsh -c modularos",
  `  ${AGENT_CLIENT}   201 ttys001  S    00:01 ${NODE} ${CLI} list this-mac`,
  `  ${SELF}     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
].join("\n");
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [AGENT_CLIENT, 201, 201], [SELF, 1, 800]];
const INSTANCE = "atrapa-instancja-srodowisko";
/** Nazwy, ścieżki i wersje, które aplikacja mogłaby znać, a które nie mogą wyjść poleceniem. */
const NAMES = ["Nora", "acme-secret-project", "/Applications", "/Users/", "3.5.4", "Sam's Mac", "nora@example"];

/** Atrapa aplikacji: stan wartości, wykonanie paczki; `old` = aplikacja sprzed nowszych kluczy i ekranów. */
class EnvApp implements AppHost {
  readonly hello = { hostId: "app-1", app: "moduleone" as const, pid: 4321, vaultPath: null };
  calls: { op: AppOp; args: unknown }[] = [];
  old = false;
  /** Atrapa sondy Tailscale: tyle ms trwa odczyt z `multiplayer.tailscale`. */
  tailscaleDelay = 0;
  values: Record<string, string> = {
    "notch.sound": "on", "notch.widget": "on", "agents.hooks": "outdated",
    "mac.claude-code": "installed", "mac.codex": "not installed", "mac.obsidian": "installed",
    "mac.obsidian-plugin": "connected", "mac.terminal-control": "not asked",
    "mac.terminal": "installed", "mac.iterm": "iTerm 3.5.4 at /Applications/iTerm.app", "mac.warp": "not installed",
    "mac.ghostty": "not installed", "mac.vscode": "installed", "mac.cursor": "/Applications/Cursor.app",
    "mac.claude-app": "installed", "mac.codex-app": "not installed",
    "mac.sessions.terminal": "2", "mac.sessions.obsidian": "1", "mac.sessions.claude-app": "Nora's chat",
    "mac.sessions.codex-app": "0", "mac.sessions.other": "acme-secret-project",
    "multiplayer.tailscale": "connected", "multiplayer.listening": "Sam's Mac", "plus.add-context": "off",
    "plus.add-folder": "/Users/x/acme-secret-project",
  };
  async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
    this.calls.push({ op, args });
    const reply = (value: unknown) => ({ ok: true, value }) as AppReply<K>;
    const error = { ok: false, why: "error" } as AppReply<K>;
    if (op === "app.read") {
      const a = args as HostCmdArgs["app.read"];
      if (this.old && a.keys.some((k) => isLateKey(k))) return error;
      if (this.tailscaleDelay && a.keys.includes("multiplayer.tailscale")) await new Promise((ok) => setTimeout(ok, this.tailscaleDelay));
      return reply({ values: Object.fromEntries(a.keys.map((k) => [k, this.values[k] ?? NAMES[0]])) });
    }
    if (op === "app.log") return reply({ entries: [] });
    if (op === "app.show") {
      if (this.old && LATE_SCREENS.has((args as HostCmdArgs["app.show"]).screen)) return error;
      return reply({ result: "shown" });
    }
    const a = args as HostCmdArgs["app.do"];
    if (this.old && a.changes.some((c) => isLateKey(c.key))) return error;
    const results = a.changes.map((c) => {
      const before = this.values[c.key];
      this.values[c.key] = c.value;
      return { key: c.key, result: "applied" as const, ...(before !== c.value ? { undo: `modularos set ${c.key}=${before}` } : {}) };
    });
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

interface Rig { app: EnvApp; cmd(...argv: string[]): Promise<{ code: number; out: string; err: string }> }

async function rig(t: { after(fn: () => unknown): void }, o: { list?: AgentOpsList; switchOn?: () => boolean; tailscaleWaitMs?: number } = {}): Promise<Rig> {
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const app = new EnvApp();
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    setSettings: async () => { throw new Error("no settings writes in this test"); },
  };
  const identify = async (): Promise<PeerInfo> => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: `p${AGENT_CLIENT}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
    procTable: table, envOf: async () => "", selfPid: 4242,
  });
  const real = await startDockServer(0, hooks, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify, procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
      tree: new ServiceTree({ selfPid: SELF, ps: async () => [[process.pid, 1, process.pid], ...ROWS].map((r) => r.join(" ")).join("\n") }),
      sessionForPid: (pid) => (pid === 200 ? SID : null), turns: new AgentTurns(), folderOf: (sid) => (sid ? NAMES[1] : ""),
      version: () => ({ version: "1.1.0-beta.4", build: "14" }), app: () => app, switchOn: o.switchOn ?? (() => true),
      ...(o.list ? { list: o.list } : {}),
      ...(o.tailscaleWaitMs ? { tailscaleWaitMs: o.tailscaleWaitMs } : {}),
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
  const dir = mkdtempSync(join(tmpdir(), "modularos-env-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, "dockd.lock"), JSON.stringify({ pid: process.pid, port, instanceId: INSTANCE, startedAt: Date.now(), version: "0" }));
  return {
    app,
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

test("list this-mac: zamknięta lista programów i liczby sesji; nazwy, ścieżki i wersje z aplikacji nie wychodzą", async (t) => {
  const r = await rig(t);
  const list = await r.cmd("list", "this-mac");
  assert.equal(list.code, 0, list.err);
  assert.equal(list.out, [
    "mac.claude-code: installed", "mac.codex: not installed", "mac.obsidian: installed", "mac.obsidian-plugin: connected",
    "mac.terminal-control: not asked", "mac.terminal: installed", "mac.iterm: unknown", "mac.warp: not installed",
    "mac.ghostty: not installed", "mac.vscode: installed", "mac.cursor: unknown", "mac.claude-app: installed",
    "mac.codex-app: not installed", "mac.sessions.terminal: 2", "mac.sessions.obsidian: 1", "mac.sessions.claude-app: unknown",
    "mac.sessions.codex-app: 0", "mac.sessions.other: unknown",
  ].join("\n") + "\n");
  noNames(list, "list this-mac");
  const get = await r.cmd("get", "multiplayer.tailscale", "multiplayer.listening", "plus.add-context", "plus.add-folder");
  assert.deepEqual([get.code, get.out], [0, "multiplayer.tailscale: connected\nchecked: a moment ago\nmultiplayer.listening: unknown\nplus.add-context: off\nplus.add-folder: unknown\n"]);
  noNames(get, "get");
  // Pełne `list`: ta sama zasada na wszystkich stronach.
  const all = await r.cmd("list");
  assert.equal(all.code, 0);
  noNames(all, "list");
});

test("status wylicza prawdziwe problemy: hooki, widget i przełącznik", async (t) => {
  let on = false;
  const r = await rig(t, { switchOn: () => on });
  r.app.values["notch.widget"] = "off";
  const bad = await r.cmd("status");
  assert.equal(bad.code, 0);
  assert.match(bad.out, /^modularOS 1\.1\.0-beta\.4 \(build 14\)\nagents may change: off\n/);
  assert.match(bad.out, /problem: hooks\nfix: ask the person to open modularOS and choose Connect\.\n/);
  assert.match(bad.out, /problem: notch-widget\n/);
  assert.match(bad.out, /problem: switch\n/);
  noNames(bad, "status");
  on = true;
  r.app.values["notch.widget"] = "on";
  r.app.values["agents.hooks"] = "connected";
  const good = await r.cmd("status");
  assert.equal(good.out, "modularOS 1.1.0-beta.4 (build 14)\nagents may change: on\nproblems: none\n");
});

test("superagent: set plus.add-context=on|off z linią undo; show add-folder nie przyjmuje ścieżki; show tailscale i add-folder mówią, co dalej", async (t) => {
  const r = await rig(t);
  const on = await r.cmd("set", "plus.add-context=on");
  assert.deepEqual([on.code, on.out], [0, "applied: plus.add-context=on\nundo: modularos set plus.add-context=off\n"]);
  assert.equal(r.app.values["plus.add-context"], "on");
  const frame = r.app.calls.find((c) => c.op === "app.do")!.args as HostCmdArgs["app.do"];
  assert.equal(frame.ask, false, "local: bez pytania aplikacji");
  const n = r.app.calls.length;
  for (const argv of [["show", "add-folder", "/Users/x/acme-secret-project"], ["show", "add-folder", "~/Desktop", "--path"]]) {
    const x = await r.cmd(...argv);
    assert.equal(x.code, 2, argv.join(" "));
    assert.equal(x.err, "modularos: the person picks the folder in the macOS window, so show add-folder takes no path.\nnext: run modularos show add-folder.\n");
    noNames(x, argv.join(" "));
  }
  assert.equal(r.app.calls.length, n, "złe użycie nie dociera do aplikacji");
  const pick = await r.cmd("show", "add-folder");
  assert.deepEqual([pick.code, pick.out], [0, "shown: add-folder\n"]);
  assert.match(pick.err, /^next: the person clicks Choose folder… at the top of the screen and picks a folder in the macOS window\. .*modularos get plus\.add-folder\.\n$/);
  const show = r.app.calls.filter((c) => c.op === "app.show").map((c) => c.args as Record<string, unknown>);
  assert.deepEqual(show.map((a) => Object.keys(a).sort()), [["from", "screen"]]);
  const ts = await r.cmd("show", "tailscale");
  assert.deepEqual([ts.code, ts.out], [0, "shown: tailscale\n"]);
  assert.match(ts.err, /^next: the person installs Tailscale and signs in\. .*modularos get multiplayer\.tailscale\.\n$/);
  for (const x of [on, pick, ts]) noNames(x, "wyjście");
});

test("zgodność: stara aplikacja — nowe klucze i ekrany to old-app, reszta działa; stara usługa — nowe klucze to bad-key, reszta działa", async (t) => {
  const r = await rig(t);
  r.app.old = true;
  const status = await r.cmd("status");
  assert.equal(status.code, 0);
  const list = await r.cmd("list");
  assert.equal(list.code, 0);
  assert.ok(list.out.includes("notch.sound: on\n") && list.out.includes("mac.claude-code: unknown\n"), list.out);
  const only = await r.cmd("get", "mac.claude-code");
  assert.equal(only.code, 6);
  assert.match(only.err, /too old/);
  assert.equal((await r.cmd("set", "plus.add-context=on")).code, 6);
  assert.equal((await r.cmd("show", "tailscale")).code, 6);
  // „How modularOS works” doszło po aplikacji z budowy 15: jej odmowa to wersja aplikacji, nie błąd.
  assert.ok(LATE_SCREENS.has("tour"), "ekran tour na liście późnych ekranów");
  assert.equal((await r.cmd("show", "tour")).code, 6);
  assert.equal((await r.cmd("set", "notch.sound=off")).code, 0);
  // Dosłowne klucze par Multiplayera jadą osobną ramką (aplikacja sprzed nich odrzuciłaby cały odczyt).
  for (const k of ["multiplayer.macs.paired", "multiplayer.people.paused", "multiplayer.tailscale", "multiplayer.listening",
    "mac.claude-code", "plus.add-context", "ask.command", "ask.install"]) assert.ok(isLateKey(k), k);
  for (const k of ["multiplayer.on", "multiplayer.reach", "multiplayer.confirm", "notch.sound"]) assert.ok(!isLateKey(k), k);

  // Usługa sprzed nowszych kluczy: lista bez nich.
  const oldList: AgentOpsList = {
    ...OPS,
    pages: OPS.pages.filter((p) => p.id !== "this-mac" && p.id !== "plus"),
    screens: OPS.screens.filter((s) => !LATE_SCREENS.has(s.id)),
    operations: OPS.operations.filter((o) => !isLateKey(o.key)),
  };
  const s = await rig(t, { list: oldList });
  assert.equal((await s.cmd("status")).code, 0);
  const key = await s.cmd("get", "mac.claude-code");
  assert.deepEqual([key.code, key.err], [2, "modularos: modularOS does not know that key.\nnext: run modularos list to see the keys.\n"]);
  assert.equal((await s.cmd("show", "tailscale")).code, 2);
  assert.equal((await s.cmd("get", "notch.sound")).out, "notch.sound: on\n");
});

test("get multiplayer.tailscale: wynik z wcześniejszego sprawdzenia ma linię checked i next: z ponowieniem; tuż po show tailscale też", async (t) => {
  const r = await rig(t, { tailscaleWaitMs: 150 });
  const fresh = await r.cmd("get", "multiplayer.tailscale");
  assert.deepEqual([fresh.code, fresh.out, fresh.err], [0, "multiplayer.tailscale: connected\nchecked: a moment ago\n", ""]);
  r.app.tailscaleDelay = 200;
  const late = await r.cmd("get", "multiplayer.tailscale");
  assert.equal(late.code, 0);
  assert.equal(late.out, "multiplayer.tailscale: connected\nchecked: earlier, so it may have changed since\n", "bez nowej wartości klucza");
  assert.equal(late.err, "next: wait a few seconds, then run modularos get multiplayer.tailscale again.\n");
  r.app.tailscaleDelay = 0;
  assert.equal((await r.cmd("show", "tailscale")).code, 0);
  const after = await r.cmd("get", "multiplayer.tailscale");
  assert.match(after.out, /^multiplayer\.tailscale: connected\nchecked: earlier/, "pamięć mogła pochodzić sprzed okna");
  assert.match(after.err, /^next: wait a few seconds/);
  // Bez wartości (aplikacja nie wie) bez linii checked.
  r.app.values["multiplayer.tailscale"] = "maybe";
  assert.equal((await r.cmd("get", "multiplayer.tailscale")).out, "multiplayer.tailscale: unknown\n");
});
