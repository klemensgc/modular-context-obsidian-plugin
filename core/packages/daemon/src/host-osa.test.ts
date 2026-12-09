/** WP1-C9 (spec D5 v2 §9.2, K0-04): wykonawca osascript przez host moduleONE i wybór wykonawcy demona.
 *  Atrapy rejestru i RemoteHost — żaden prawdziwy osascript, Terminal ani aplikacja. Ostatni test:
 *  prawdziwy bundel (MC_DOCKD_BUNDLE) pod `MC_DOCK_SUPERVISOR=stdin` z atrapą hosta moduleONE na
 *  host.sock (izolacja K0-37: HOME i MC_DOCK_DIR w os.tmpdir(), bins.claude:null, wolny port). */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { createConnection, createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostCmdValue } from "@mc/shared";
import { daemonOsaRunner, hostOsaRunner, packOsaArgs } from "./host-osa";
import { HostRegistry, RemoteHost } from "./hosts";
import { encodeFrame, NdjsonDecoder, osaArgsProblem } from "./host-wire";
import { defaultOsaRunner, osaArgs, OSA_LIMIT, OSA_NO_HOST, SCRIPTS, TerminalApp } from "./terminal-app";
import { buildDaemonCoreDeps } from "./daemon";
import { ProcTable } from "./proc-table";
import { SettingsStore } from "./settings-store";
import { resolveDockPaths } from "./paths";

const NO_HOST = { stdout: "", stderr: "", code: null, killed: false, spawnError: OSA_NO_HOST };
const LIMIT = { stdout: "", stderr: "", code: null, killed: false, spawnError: OSA_LIMIT };

function source(reply: () => Promise<HostCmdValue["osa"] | null>) {
  const calls: { argv: string[]; timeoutMs: number }[] = [];
  let present = true;
  return {
    calls,
    set present(v: boolean) { present = v; },
    osaHost: () => (present ? { osa: (argv: string[], timeoutMs: number) => { calls.push({ argv, timeoutMs }); return reply(); } } : null),
  };
}

test("packOsaArgs: pary -e → jeden -e (linie złączone \\n), dane po -- bez zmian; bez -e kopia", () => {
  assert.deepEqual(packOsaArgs(["-e", "a", "-e", "b", "--", "-e", "x"]), ["-e", "a\nb", "--", "-e", "x"]);
  assert.deepEqual(packOsaArgs(osaArgs(SCRIPTS.probe)), ["-e", SCRIPTS.probe.join("\n")]);
  assert.deepEqual(packOsaArgs(["x", "-e", "a"]), ["x", "-e", "a"]);
  assert.deepEqual(packOsaArgs([]), []);
  const input = ["-e", "a"];
  assert.notEqual(packOsaArgs(input), input, "nowa tablica");
  // Każdy skrypt demona po spakowaniu: dokładnie 2 elementy skryptu + `--` + dane.
  for (const [name, script] of Object.entries(SCRIPTS)) {
    const packed = packOsaArgs(osaArgs(script, ["/dev/ttys004", "t", "e", ""]));
    assert.deepEqual(packed, ["-e", script.join("\n"), "--", "/dev/ttys004", "t", "e", ""], name);
    assert.equal(osaArgsProblem(packed, 5000), null, name);
  }
});

test("hostOsaRunner: host → wynik ramki (tylko pola OsaResult); brak hosta, null, wyjątek, wyjątek rejestru → NO_HOST", async () => {
  let reply: () => Promise<HostCmdValue["osa"] | null> = async () => ({ stdout: "ok\n", stderr: "", code: 0, killed: false });
  const src = source(() => reply());
  const run = hostOsaRunner(src);
  assert.deepEqual(await run(osaArgs(SCRIPTS.probe), 3000), { stdout: "ok\n", stderr: "", code: 0, killed: false });
  assert.deepEqual(src.calls, [{ argv: ["-e", SCRIPTS.probe.join("\n")], timeoutMs: 3000 }]);
  reply = async () => ({ stdout: "", stderr: "x (-1743)", code: 1, killed: false });
  assert.deepEqual(await run(["-e", "x"], 1000), { stdout: "", stderr: "x (-1743)", code: 1, killed: false });
  reply = async () => ({ stdout: "", stderr: "", code: null, killed: true });
  assert.deepEqual(await run(["-e", "x"], 1000), { stdout: "", stderr: "", code: null, killed: true }, "SIGKILL w aplikacji = killed (timeout), nie NO_HOST");
  reply = async () => null;
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST);
  reply = () => Promise.reject(new Error("gone"));
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST);
  reply = () => { throw new Error("sync"); };
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST);
  src.present = false;
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST);
  assert.deepEqual(await hostOsaRunner({ osaHost: () => { throw new Error("rejestr"); } })(["-e", "x"], 1000), NO_HOST);
});

test("hostOsaRunner: limity przed wysłaniem — poza nimi OSA_LIMIT bez wywołania hosta; host wybierany przy każdym wywołaniu", async () => {
  const src = source(async () => ({ stdout: "", stderr: "", code: 0, killed: false }));
  const run = hostOsaRunner(src);
  for (const [args, ms] of [
    [["-e", "x"], 10_001], [["-e", "x"], 0], [["-e", "ż".repeat(32768)], 1000], [["-e", "x", "--", ...Array.from({ length: 62 }, () => "d")], 1000],
    [["/tmp/skrypt.scpt"], 1000], [[], 1000], [["-e", "a\u0000"], 1000],
  ] as [string[], number][]) assert.deepEqual(await run(args, ms), LIMIT, JSON.stringify([args.length, ms]));
  assert.equal(src.calls.length, 0);
  assert.equal((await run(["-e", "x", "--", ...Array.from({ length: 61 }, () => "d")], 10_000)).spawnError, undefined, "64 elementy i 10 s — w limicie");
  // Aplikacja łączy się po starcie demona: ten sam runner widzi hosta od następnego wywołania.
  src.present = false;
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST);
  src.present = true;
  assert.equal((await run(["-e", "x"], 1000)).code, 0);
});

test("hostOsaRunner nad HostRegistry: RemoteHost moduleone dostaje ramkę osa; host Obsidiana nie", async () => {
  const sent: any[] = [];
  const reg = new HostRegistry();
  const obs = new RemoteHost({ hello: { hostId: "obsidian:1:a", app: "obsidian", pid: 1, vaultPath: "/v", instanceId: "a" }, send: (f) => { sent.push(["obs", f]); return true; } });
  reg.add(obs);
  const run = hostOsaRunner(reg);
  assert.deepEqual(await run(["-e", "x"], 1000), NO_HOST, "tylko host Obsidiana → NO_HOST");
  const app = new RemoteHost({
    hello: { hostId: "moduleone-a", app: "moduleone", pid: 2, vaultPath: null, instanceId: "a" },
    send: (f) => { sent.push(["app", f]); queueMicrotask(() => app.handleResult({ t: "result", reqId: f.reqId, ok: true, value: { stdout: "ok\n", stderr: "", code: 0, killed: false } })); return true; },
  });
  reg.add(app);
  assert.deepEqual(await run(osaArgs(SCRIPTS.probe), 3000), { stdout: "ok\n", stderr: "", code: 0, killed: false });
  assert.deepEqual(sent.map(([who, f]) => [who, f.t, f.op, f.args.timeoutMs]), [["app", "cmd", "osa", 3000]]);
  assert.deepEqual(sent[0][1].args.argv, ["-e", SCRIPTS.probe.join("\n")]);
  app.disconnect();
  obs.disconnect();
});

test("daemonOsaRunner: nadzorca stdin → runner hosta; brak nadzorcy → undefined (defaultOsaRunner jak dziś)", async () => {
  const src = source(async () => ({ stdout: "z\n", stderr: "", code: 0, killed: false }));
  assert.equal(daemonOsaRunner(null, src), undefined);
  const run = daemonOsaRunner("stdin", src)!;
  assert.equal(typeof run, "function");
  assert.equal((await run(["-e", "x"], 1000)).stdout, "z\n");
  assert.equal(src.calls.length, 1);
});

test("buildDaemonCoreDeps: supervisor stdin → TerminalApp demona woła host moduleONE (sonda TCC też); bez nadzorcy defaultOsaRunner", async (t) => {
  if (process.platform !== "darwin") return t.skip("TerminalApp demona tylko na macOS");
  const dir = await mkdtemp(join(tmpdir(), "mc-osa-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  const paths = resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47902" }, home: dir });
  const store = new SettingsStore(paths.settings);
  await store.init();
  const table = new ProcTable({ run: async () => "" });
  const prevNotify = process.env.MC_DOCK_NOTIFY;
  process.env.MC_DOCK_NOTIFY = "0";
  const registry = new HostRegistry();
  const under = buildDaemonCoreDeps({ paths, store, table, registry, log: () => undefined, supervisor: "stdin" });
  const plain = buildDaemonCoreDeps({ paths, store, table, registry: new HostRegistry(), log: () => undefined });
  if (prevNotify === undefined) delete process.env.MC_DOCK_NOTIFY; else process.env.MC_DOCK_NOTIFY = prevNotify;
  t.after(() => { under.registry?.stop(); plain.registry?.stop(); });
  assert.ok(under.terminalApp && plain.terminalApp);
  assert.equal((plain.terminalApp as any).run, defaultOsaRunner, "bez nadzorcy: lokalny osascript jak dziś (nie wołany w teście)");
  assert.notEqual((under.terminalApp as any).run, defaultOsaRunner);
  // Pod aplikacją bez podłączonego hosta: NO_HOST → sonda TCC „error”, nic lokalnie.
  assert.equal(await under.terminalApp.probeTcc(), "error");
  const frames: any[] = [];
  const app = new RemoteHost({
    hello: { hostId: "moduleone-a", app: "moduleone", pid: 2, vaultPath: null, instanceId: "a" },
    send: (f) => { frames.push(f); queueMicrotask(() => app.handleResult({ t: "result", reqId: f.reqId, ok: true, value: { stdout: "ok2\n", stderr: "", code: 0, killed: false } })); return true; },
  });
  registry.add(app);
  assert.equal(await under.terminalApp.probeTcc(), "ok");
  assert.equal(under.terminalApp.lastTcc, "ok");
  assert.deepEqual(frames.map((f) => [f.op, f.args.argv, f.args.timeoutMs]), [["osa", ["-e", SCRIPTS.probe.join("\n")], 3000]]);
  app.disconnect();
});

// ── Bundel pod nadzorcą: sonda TCC doctora idzie ramką osa do atrapy aplikacji ─────────────────────

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const OWNER_PORT = 47823;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function until<T>(check: () => T | Promise<T>, ms = 8000, what = "warunek"): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await check();
    if (v) return v;
    if (Date.now() > end) assert.fail(`${what}: nie spełniony w ${ms} ms`);
    await sleep(25);
  }
}

/** Wolny port (K0-37a): listen(0), potem lsof; nigdy port właściciela. */
async function freePort(): Promise<number> {
  for (let attempt = 0; attempt < 20; attempt++) {
    const srv = createServer();
    await new Promise<void>((r) => srv.listen(0, "127.0.0.1", () => r()));
    const port = (srv.address() as { port: number }).port;
    await new Promise<void>((r) => srv.close(() => r()));
    const busy = await new Promise<boolean>((resolve) =>
      execFile("lsof", ["-nP", "-t", `-iTCP:${port}`], { timeout: 5000 }, (err, out) => resolve(!err && String(out).trim() !== "")));
    if (port !== OWNER_PORT && !busy) return port;
  }
  return assert.fail("brak wolnego portu");
}

/** Pułapka na lokalny osascript w procesie demona (`node --require`), jak zapadka sync-spawn: bundel cjs
 *  rozwiązuje `execFile` w chwili wywołania, więc podmiana działa. Wywołanie `/usr/bin/osascript` NIE
 *  uruchamia niczego — dopisuje ślad do pliku i oddaje błąd. Regresja okablowania (lokalny osascript
 *  pod nadzorcą) kończy się więc czerwonym testem, a nie prawdziwym Apple Event do Terminala. */
const OSA_TRIPWIRE = String.raw`
const cp = require("node:child_process");
const fs = require("node:fs");
const orig = cp.execFile;
cp.execFile = function (file, ...rest) {
  if (file === "/usr/bin/osascript") {
    fs.appendFileSync(process.env.MC_TEST_OSA_TRIPWIRE, "osascript\n");
    const cb = rest.find((a) => typeof a === "function");
    const err = Object.assign(new Error("osascript forbidden in test"), { code: "ETRIPWIRE" });
    if (cb) process.nextTick(() => cb(err, "", ""));
    return { on() { return this; }, once() { return this; }, kill() { return false; } };
  }
  return orig.call(this, file, ...rest);
};
`;

test("dockd run pod MC_DOCK_SUPERVISOR=stdin: bez aplikacji tcc=error (NO_HOST), z hostem moduleone ramka osa → ok; EOF kończy demona", { skip: !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE" : false }, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-c9-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  const tripwire = join(dir, "osa-tripwire.cjs");
  const trace = join(dir, "osa-trace.txt");
  await writeFile(tripwire, OSA_TRIPWIRE);
  const port = await freePort();
  const child = spawn(process.execPath, ["--require", tripwire, BUNDLE!, "run"], {
    stdio: ["pipe", "pipe", "pipe"],
    env: {
      PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MC_DOCK_PORT: String(port), MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8",
      MC_DOCK_SUPERVISOR: "stdin", MC_TEST_OSA_TRIPWIRE: trace,
    },
  });
  let code: number | null | undefined;
  const exited = new Promise<number | null>((r) => child.on("exit", (c) => { code = c; r(c); }));
  t.after(() => { if (code === undefined) child.kill("SIGKILL"); });
  const health = async (q = ""): Promise<any> => (await fetch(`http://127.0.0.1:${port}/api/health${q}`, { headers: { "X-MC-Dock": "1" } })).json();
  await until(async () => { try { return (await health()).mode === "daemon"; } catch { return false; } }, 10_000, "demon wstał");
  const before = await health("?probe=1&deep=1");
  assert.equal(before.probe.tcc.terminal, "error", "bez aplikacji: NO_HOST, żadnego lokalnego osascript");
  assert.equal(before.hosts, 0);

  // Atrapa moduleONE.app: hello bez terminali, pusta lista faktów, odpowiedź na osa bez osascript.
  const sock = createConnection(join(dir, "host.sock"));
  t.after(() => sock.destroy());
  const frames: any[] = [];
  const cmds: any[] = [];
  const send = (f: unknown) => sock.write(encodeFrame(f as never));
  const decoder = new NdjsonDecoder((line) => {
    const f = JSON.parse(line);
    frames.push(f);
    if (f.t !== "cmd") return;
    cmds.push(f);
    if (f.op === "osa") send({ t: "result", reqId: f.reqId, ok: true, value: { stdout: "ok2\n", stderr: "", code: 0, killed: false } });
  }, () => undefined);
  sock.on("data", (c: Buffer) => decoder.push(c));
  sock.on("error", () => undefined);
  await new Promise<void>((r) => sock.once("connect", () => r()));
  send({ t: "hello", protocol: 1, token: readFileSync(join(dir, "host.token"), "utf8"), hostId: "moduleone-c9test", app: "moduleone", pid: process.pid, vaultPath: null, instanceId: "c9test" });
  await until(() => frames.some((f) => f.t === "welcome"), 5000, "welcome");
  send({ t: "facts", seq: 1, terminals: [] });
  const after = await health("?probe=1&deep=1");
  assert.equal(after.probe.tcc.terminal, "ok", "sonda TCC przez aplikację");
  assert.equal(after.hosts, 1);
  assert.deepEqual(after.hostList, [{ hostId: "moduleone-c9test", app: "moduleone", pid: process.pid, slot: 0, terminals: 0, caps: [] }]);
  assert.deepEqual(cmds.map((f) => [f.op, f.args.argv.length, f.args.argv[0], f.args.timeoutMs]), [["osa", 2, "-e", 3000]], "jedna ramka osa (sonda), żadnych operacji terminali");
  assert.match(cmds[0].args.argv[1], /tell application "Terminal" to set winCount to count of windows\nreturn "ok" & winCount/);

  child.stdin!.end();
  assert.equal(await Promise.race([exited, sleep(3000).then(() => "timeout" as const)]), 0, "EOF → wyjście 0");
  const log = readFileSync(join(dir, "dockd.log"), "utf8");
  assert.ok(!log.includes("sync-spawn"));
  assert.match(log, /terminal-app\.failure[^\n]*host=none/, "log klas: NO_HOST przed podłączeniem aplikacji");
  assert.equal(existsSync(trace), false, "demon pod nadzorcą ani razu nie wołał /usr/bin/osascript");
});
