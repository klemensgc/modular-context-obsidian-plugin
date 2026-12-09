// `modularos do ACTION` przez prawdziwą trasę usługi: polecenie (run z main.ts) → atrapa odnajdywania (lock w katalogu
// tymczasowym, `/api/health`) → prawdziwy serwer tablicy z trasami `/api/agent/*` (parseDo / parseAgentChange) →
// atrapa aplikacji. Postać wysyłana przez polecenie (`{key: ACTION, value: DO_VALUE}`) musi przejść walidację usługi
// i dojść do aplikacji jako jedna ramka `app.do`. Porty losowe na 127.0.0.1, nigdy 47823-47825.
import test from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DO_VALUE, run } from "./main";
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
const SELF = 900;
const CLIENT = 110;
// Człowiek w Terminalu (z terminalem sterującym) uruchamia polecenie z pakietu.
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  ${CLIENT}   101 ttys001  S    00:01 ${NODE} ${CLI} do update.check`,
  `  ${SELF}     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
].join("\n");
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [CLIENT, 101, CLIENT], [SELF, 1, 800]];
const INSTANCE = "atrapa-instancja-do";

class FakeApp implements AppHost {
  readonly hello = { hostId: "app-1", app: "moduleone" as const, pid: 4321, vaultPath: null };
  calls: { op: AppOp; args: unknown }[] = [];
  async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
    this.calls.push({ op, args });
    const a = args as HostCmdArgs["app.do"];
    return { ok: true, value: { result: "applied", results: a.changes.map((c) => ({ key: c.key, result: "applied" })) } } as AppReply<K>;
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

// Polecenie wysyła `do ACTION` jako value "run"; trasa usługi (D/core/agent-routes.ts) przyjmuje tę postać.
test("do ACTION: postać polecenia przechodzi prawdziwą trasę usługi i dochodzi do aplikacji jako jedna ramka app.do", async (t) => {
  assert.equal(DO_VALUE, "run");
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const app = new FakeApp();
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    setSettings: async () => { throw new Error("no settings writes in this test"); },
  };
  const identify = async (): Promise<PeerInfo> => identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
    lsof: async () => ({ code: 0, stdout: `p${CLIENT}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
    procTable: table, envOf: async () => "", selfPid: 4242,
  });
  const real = await startDockServer(0, hooks, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify, procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
      tree: new ServiceTree({ selfPid: SELF, ps: async () => [[process.pid, 1, process.pid], ...ROWS].map((r) => r.join(" ")).join("\n") }),
      sessionForPid: () => null, turns: new AgentTurns(), folderOf: () => "",
      version: () => ({ version: "1.1.0-beta.4", build: "412" }), app: () => app, switchOn: () => true,
    },
  });
  t.after(() => real.close());

  // Odnajdywanie: atrapa odpowiada na `/api/health`, resztę przekazuje bez zmian do prawdziwego serwera.
  const forwarded: { url: string; body: unknown }[] = [];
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
      forwarded.push({ url: req.url ?? "", body: text ? JSON.parse(text) : undefined });
      const headers: Record<string, string> = { "X-MC-Dock": "1" };
      if (text) headers["Content-Type"] = "application/json";
      const r = await fetch(`http://127.0.0.1:${real.port}${req.url}`, { method: req.method, headers, body: text || undefined });
      res.writeHead(r.status, { "Content-Type": "application/json" });
      res.end(await r.text());
    });
  });
  const port = await listen(front);
  t.after(() => new Promise<void>((ok) => { front.closeAllConnections(); front.close(() => ok()); }));

  const dir = mkdtempSync(join(tmpdir(), "modularos-do-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, "dockd.lock"), JSON.stringify({ pid: process.pid, port, instanceId: INSTANCE, startedAt: Date.now(), version: "0" }));
  let out = "", err = "";
  const code = await run(["do", "update.check"], {
    out: (s) => { out += s; }, err: (s) => { err += s; }, env: { MC_DOCK_DIR: dir }, home: dir,
  });

  assert.deepEqual(forwarded, [{ url: "/api/agent/change", body: { changes: [{ key: "update.check", value: DO_VALUE }] } }]);
  assert.equal(err, "", err);
  assert.equal(code, 0);
  assert.equal(out, "applied: update.check\n");
  assert.equal(app.calls.length, 1);
  assert.equal(app.calls[0].op, "app.do");
  assert.deepEqual((app.calls[0].args as HostCmdArgs["app.do"]).changes.map((c) => c.key), ["update.check"]);
});
