// Zbudowany bundel `modularos.cjs` (MODULAROS_BUILD z esbuild.config.mjs) jako osobny proces: `guide` równy
// apps/macos/Resources/agent/AGENTS.md i bez żadnego połączenia, a przy cudzej albo martwej usłudze kod 6 bez
// uruchamiania czegokolwiek. Proces dostaje `--require` z czujnikiem, który zapisuje każde połączenie sieciowe
// i każde użycie node:child_process. Atrapa usługi stoi na losowym porcie 127.0.0.1, nigdy 47823-47825.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { createServer, type Server } from "node:http";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");
const INSTANCE = "atrapa-instancja-2";

let dir = "";
let bundle = "";
let probe = "";

before(() => {
  dir = mkdtempSync(join(tmpdir(), "modularos-bundle-"));
  bundle = join(dir, "modularos.cjs");
  const script = `import { build } from "esbuild"; import { MODULAROS_BUILD } from ${JSON.stringify(join(root, "esbuild.config.mjs"))};`
    + ` await build({ ...MODULAROS_BUILD, outfile: ${JSON.stringify(bundle)} });`;
  const b = spawnSync(process.execPath, ["--input-type=module", "-e", script], { cwd: root, encoding: "utf8", timeout: 60_000 });
  assert.equal(b.status, 0, b.stderr);
  probe = join(dir, "probe.cjs");
  writeFileSync(probe, [
    "const fs = require('fs'); const log = process.env.PROBE_LOG;",
    "const note = (s) => fs.appendFileSync(log, s + '\\n');",
    "const cp = require('child_process');",
    "for (const k of ['spawn', 'spawnSync', 'exec', 'execSync', 'execFile', 'execFileSync', 'fork']) {",
    "  const orig = cp[k]; cp[k] = function (...a) { note('child ' + k); return orig.apply(this, a); };",
    "}",
    "const net = require('net'); const conn = net.Socket.prototype.connect;",
    "net.Socket.prototype.connect = function (...a) { note('net'); return conn.apply(this, a); };",
    "",
  ].join("\n"));
});

after(() => { if (dir) rmSync(dir, { recursive: true, force: true }); });

interface Svc { port: number; connections: number; requests: string[]; server: Server }

async function service(instanceId: string): Promise<Svc> {
  const svc: Svc = { port: 0, connections: 0, requests: [], server: createServer((req, res) => {
    svc.requests.push(req.url ?? "");
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify(req.url === "/api/health" ? { mode: "daemon", daemon: { instanceId } } : { ok: false, error: "switch-off" }));
  }) };
  svc.server.on("connection", () => { svc.connections += 1; });
  for (;;) {
    await new Promise<void>((ok) => svc.server.listen(0, "127.0.0.1", ok));
    svc.port = (svc.server.address() as { port: number }).port;
    if (![47823, 47824, 47825].includes(svc.port)) return svc;
    await new Promise<void>((ok) => svc.server.close(() => ok()));
  }
}

const stopService = (svc: Svc) => new Promise<void>((ok) => { svc.server.closeAllConnections(); svc.server.close(() => ok()); });

interface Ran { code: number | null; out: string; err: string; probe: string[] }

/** Bundel w osobnym procesie (asynchronicznie, żeby atrapa w tym procesie mogła odpowiadać). */
function runBundle(argv: string[], lock: Record<string, unknown> | null): Promise<Ran> {
  const dock = mkdtempSync(join(dir, "dock-"));
  if (lock) writeFileSync(join(dock, "dockd.lock"), JSON.stringify({ startedAt: Date.now(), version: "0", ...lock }));
  const log = join(dock, "probe.log");
  writeFileSync(log, "");
  return new Promise((done) => {
    const child = spawn(process.execPath, ["--require", probe, bundle, ...argv], {
      env: { PATH: "/usr/bin:/bin", HOME: dock, MC_DOCK_DIR: dock, PROBE_LOG: log }, stdio: ["ignore", "pipe", "pipe"],
    });
    let out = "", err = "";
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { err += d; });
    const timer = setTimeout(() => child.kill("SIGKILL"), 30_000);
    child.on("close", (code) => {
      clearTimeout(timer);
      done({ code, out, err, probe: readFileSync(log, "utf8").split("\n").filter(Boolean) });
    });
  });
}

test("bundel nie ładuje node:child_process", () => {
  assert.ok(existsSync(bundle));
  assert.doesNotMatch(readFileSync(bundle, "utf8"), /child_process/);
});

test("guide = AGENTS.md bajt w bajt i bez żadnego połączenia, także przy działającej usłudze", async () => {
  const svc = await service(INSTANCE);
  try {
    const r = await runBundle(["guide"], { pid: process.pid, port: svc.port, instanceId: INSTANCE });
    assert.equal(r.code, 0, r.err);
    assert.equal(r.out, readFileSync(join(repo, "apps/macos/Resources/agent/AGENTS.md"), "utf8"));
    assert.equal(r.err, "");
    assert.deepEqual(r.probe, []);
    await new Promise((ok) => setTimeout(ok, 50));
    assert.equal(svc.connections, 0);
    // Kontrola czujnika: `status` przy tej samej usłudze łączy się i czujnik to widzi.
    const s = await runBundle(["status"], { pid: process.pid, port: svc.port, instanceId: INSTANCE });
    assert.ok(s.probe.includes("net"), s.probe.join(","));
    assert.ok(svc.connections > 0);
  } finally { await stopService(svc); }
});

test("cudza usługa i martwy pid: kod 6, zdanie z kliknięciem dla człowieka, żadnego procesu potomnego", async () => {
  const svc = await service("inna-instancja");
  try {
    const foreign = await runBundle(["set", "notch.sound=on"], { pid: process.pid, port: svc.port, instanceId: INSTANCE });
    assert.equal(foreign.code, 6);
    assert.match(foreign.err, /^modularos: [^\n]+\nnext: ask the person to click Quit in the modularOS menu, then open modularOS from Applications\.\n$/);
    assert.deepEqual(foreign.probe.filter((p) => p.startsWith("child")), []);
    assert.deepEqual(svc.requests, ["/api/health"]);
    const dead = await runBundle(["set", "notch.sound=on"], { pid: 4_000_000, port: svc.port, instanceId: INSTANCE });
    assert.equal(dead.code, 6);
    assert.equal(dead.err, "modularos: modularOS is not running.\nnext: ask the person to open modularOS from Applications.\n");
    assert.deepEqual(dead.probe, []);
    assert.deepEqual(svc.requests, ["/api/health"]);
  } finally { await stopService(svc); }
});

test("set z parą exposes i drugą parą: kod 2 bez żadnego połączenia", async () => {
  const svc = await service(INSTANCE);
  try {
    const r = await runBundle(["set", "remote.access=on", "notch.sound=on"], { pid: process.pid, port: svc.port, instanceId: INSTANCE });
    assert.equal(r.code, 2);
    assert.deepEqual(r.probe, []);
    assert.equal(svc.connections, 0);
  } finally { await stopService(svc); }
});
