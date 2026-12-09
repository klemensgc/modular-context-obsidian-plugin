/** Krok 9: prawdziwy bundel dist/dockd.cjs (MC_DOCKD_BUNDLE z scripts/test.mjs) uruchomiony jako
 *  osobny proces na izolowanym katalogu (MC_DOCK_DIR + HOME w os.tmpdir()), na wolnym porcie,
 *  z bins.claude:null (zero wywołań claude) i pułapką na synchroniczny spawn. Bez bundla: skip.
 *  WP1-B4: `dockd install` z bundla moduleONE.app → kod 2 (K0-03); profil z settings.json w
 *  `/api/capabilities` (`commander.voice`, `transcriptionWav` — K0-22b), w `?probe=1` i w `dockd doctor`
 *  (linia `profil` bez imienia, K0-32). */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile, spawn, type ChildProcess } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import { createConnection, createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { NdjsonDecoder, encodeFrame } from "./host-wire";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const skip = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;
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

/** Domyślny port demona właściciela — testy nigdy go nie biorą (K1 P-6). */
const OWNER_PORT = 47823;

/** `lsof -t -iTCP:<port>`: pid na wyjściu = ktoś trzyma port. Kod 1 (nikt), brak lsof albo
 *  przekroczony czas = brak dowodu zajętości (Linux bez lsof: zostaje samo listen(0)). */
function portBusy(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    execFile("lsof", ["-nP", "-t", `-iTCP:${port}`], { timeout: 5000 }, (err, stdout) => resolve(!err && String(stdout).trim() !== ""));
  });
}

/** Wolny port (K0-37a): listen(0) daje port od systemu, potem kontrola lsof; nigdy OWNER_PORT. */
async function freePort(): Promise<number> {
  for (let attempt = 0; attempt < 20; attempt++) {
    const s = createServer();
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", () => r()));
    const port = (s.address() as { port: number }).port;
    await new Promise<void>((r) => s.close(() => r()));
    if (port !== OWNER_PORT && !(await portBusy(port))) return port;
  }
  return assert.fail("brak wolnego portu po 20 próbach");
}

/** Port da się zająć od nowa (demon po wyjściu go zwolnił). */
async function portReleased(port: number): Promise<boolean> {
  const s = createServer();
  const bound = await new Promise<boolean>((resolve) => {
    s.once("error", () => resolve(false));
    s.listen(port, "127.0.0.1", () => resolve(true));
  });
  if (bound) await new Promise<void>((r) => s.close(() => r()));
  return bound && !(await portBusy(port));
}

interface Dockd { dir: string; port: number; child: ChildProcess; exited: Promise<number | null>; out: () => string }

function setupDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "mc-dockd-"));
  writeFileSync(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  return dir;
}

function envFor(dir: string, port: number): NodeJS.ProcessEnv {
  return { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MC_DOCK_PORT: String(port), MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8" };
}

interface SpawnOptions {
  /** `pipe` = rura trzymana przez test (jak DaemonSupervisor aplikacji); domyślnie `ignore` (/dev/null). */
  stdin?: "ignore" | "pipe";
  env?: Record<string, string>;
  /** Inny plik `dockd.cjs` (kopia bundla, np. w `…/X.app/Contents/Resources/daemon/`); domyślnie MC_DOCKD_BUNDLE. */
  script?: string;
}

function spawnDockd(dir: string, port: number, args = ["run"], o: SpawnOptions = {}): Dockd {
  const child = spawn(process.execPath, [o.script ?? BUNDLE!, ...args], { env: { ...envFor(dir, port), ...o.env }, stdio: [o.stdin ?? "ignore", "pipe", "pipe"] });
  let out = "";
  child.stdout!.on("data", (c) => { out += c; });
  child.stderr!.on("data", (c) => { out += c; });
  const exited = new Promise<number | null>((r) => child.on("exit", (code) => r(code)));
  return { dir, port, child, exited, out: () => out };
}

async function health(port: number): Promise<any | null> {
  try {
    const r = await fetch(`http://127.0.0.1:${port}/api/health`);
    return r.ok ? await r.json() : null;
  } catch { return null; }
}

const log = (dir: string) => { try { return readFileSync(join(dir, "dockd.log"), "utf8"); } catch { return ""; } };

class FakeHost {
  socket: Socket;
  frames: any[] = [];
  closed = false;
  seq = 0;
  constructor(dir: string, readonly instanceId: string, readonly hostId: string, readonly extra: Record<string, unknown> = {}) {
    this.socket = createConnection(join(dir, "host.sock"));
    const d = new NdjsonDecoder((l) => this.onFrame(JSON.parse(l)), () => undefined);
    this.socket.on("data", (c: Buffer) => d.push(c));
    this.socket.on("close", () => { this.closed = true; });
    this.socket.on("error", () => undefined);
    const token = readFileSync(join(dir, "host.token"), "utf8").trim();
    this.send({ t: "hello", protocol: 1, token, hostId, app: "obsidian", pid: process.pid, vaultPath: dir, instanceId, ...extra });
  }
  private onFrame(f: any) {
    this.frames.push(f);
    if (f.t === "cmd" && f.op === "focus") this.send({ t: "result", reqId: f.reqId, ok: true, value: "focused" });
    else if (f.t === "cmd" && f.op === "lines") this.send({ t: "result", reqId: f.reqId, ok: true, value: [] });
    else if (f.t === "ping" && this.extra.keepalive === 1) this.send({ t: "pong", n: f.n });
  }
  send(f: unknown) { if (!this.socket.destroyed) this.socket.write(encodeFrame(f as never)); }
  facts(termNo: number) {
    this.send({ t: "facts", seq: ++this.seq, terminals: [{
      termId: `obsidian:${this.instanceId}:1:${termNo}`, view: { index: 0, count: 1 }, slot: { termNo, index: 1, count: 1 },
      ptyPid: null, stdinWritable: true, cwd: "/tmp", name: `term ${termNo}`, nameLocked: false, skill: null, glyphSvg: "<svg/>",
      active: true, lastStdoutAt: 0, lastLine: "", tracker: null, boundSessionId: null, inputRev: 0, editorEmpty: false,
      sending: false, provider: "claude",
    }] });
  }
  welcome() { return until(() => this.frames.find((f) => f.t === "welcome"), 5000, "welcome"); }
  end() { this.socket.destroy(); }
}

const rows = async (port: number): Promise<string[]> => {
  const r = await fetch(`http://127.0.0.1:${port}/api/agents?monitor=1`);
  return ((await r.json()).agents as { id: string }[]).map((a) => a.id);
};

test("dockd run: health, hosty przez host.sock, focus, log bez treści, drugi run, doctor, SIGTERM", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const d = spawnDockd(dir, port);
  try {
    const h = await until(() => health(port).then((x) => x?.mode === "daemon" && x), 10_000, "health");
    assert.equal(h.daemon.pid, d.child.pid);
    assert.equal(h.hosts, 0);
    // 5. host A
    const a = new FakeHost(dir, "abc12345", "obsidian:1:abc12345");
    const w = await a.welcome();
    assert.equal(w.httpPort, port);
    a.facts(1);
    await until(async () => (await rows(port)).includes("p:0:1"), 5000, "wiersz p:0:1");
    // 6. focus przez gniazdo
    const fr = await fetch(`http://127.0.0.1:${port}/api/focus`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: "p:0:1" }) });
    assert.equal(fr.status, 200);
    assert.deepEqual(a.frames.find((f) => f.t === "cmd" && f.op === "focus")?.args, { termId: "obsidian:abc12345:1:1" });
    // 7. host B → p:100:1; rozłączenie → wiersz znika
    const b = new FakeHost(dir, "def67890", "obsidian:2:def67890");
    await b.welcome();
    b.facts(1);
    await until(async () => (await rows(port)).includes("p:100:1"), 5000, "wiersz p:100:1");
    b.end();
    // HOST-IDLE: wiersz rozłączonego hosta zostaje przez karencję (10 s), potem znika.
    await until(async () => !(await rows(port)).includes("p:100:1"), 15_000, "wiersz B znika");
    assert.ok((await rows(port)).includes("p:0:1"), "A bez zmian");
    // 8. treść hooka nie trafia do logu
    const hook = await fetch(`http://127.0.0.1:${port}/hook/observe`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ session_id: "11111111-2222-4333-8444-555555555555", hook_event_name: "UserPromptSubmit", cwd: "/w", prompt: "SECRET-MARKER", tool_input: { command: "SECRET-MARKER" } }) });
    assert.equal(hook.status, 200);
    // 9. drugi run na tym samym katalogu → exit 0 + lock.busy
    const second = spawnDockd(dir, port);
    assert.equal(await second.exited, 0);
    await until(() => log(dir).includes("lock.busy"), 3000, "lock.busy w logu");
    // 10. doctor → lock OK, exit 1 (brak claude)
    const doc = spawnDockd(dir, port, ["doctor"]);
    assert.equal(await doc.exited, 1);
    assert.match(doc.out(), /^OK\s+lock: pid \d+/m);
    assert.match(doc.out(), /^FAIL bin claude/m);
    assert.match(doc.out(), /^OK\s+host\.sock: tryb 0600/m);
    // 11. SIGTERM → exit 0 w ≤5 s, sprzątnięte pliki, bez sync-spawn
    a.end();
    const t0 = Date.now();
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
    assert.ok(Date.now() - t0 <= 5000, `stop trwał ${Date.now() - t0} ms`);
    assert.equal(existsSync(join(dir, "dockd.lock")), false);
    assert.equal(existsSync(join(dir, "host.sock")), false);
    assert.equal(existsSync(join(dir, "host.token")), false);
    const text = log(dir);
    assert.doesNotMatch(text, /SECRET-MARKER/);
    assert.doesNotMatch(text, /sync-spawn/);
    assert.match(text, /daemon\.exit code=0/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

/** Port piaskownicy HOST-IDLE: 47960–47999, wolny według listen i lsof; nigdy port właściciela. */
async function sandboxPort(): Promise<number> {
  for (let port = 47960; port <= 47999; port++) if (await portReleased(port)) return port;
  return assert.fail("brak wolnego portu 47960–47999");
}

const agents = async (port: number): Promise<{ id: string; reconnecting?: boolean }[]> => {
  const r = await fetch(`http://127.0.0.1:${port}/api/agents?monitor=1`);
  return (await r.json()).agents;
};

test("HOST-IDLE: keepalive (ping → pong), karencja w /api/agents: zerwanie + hello w 3 s → ten sam wiersz bez przerwy; zerwanie na 15 s → wiersz znika po ~10 s", { skip, timeout: 90_000 }, async () => {
  const dir = setupDir();
  const port = await sandboxPort();
  const d = spawnDockd(dir, port);
  try {
    await until(() => health(port).then((x) => x?.mode === "daemon" && x), 10_000, "health");
    const a = new FakeHost(dir, "abc12345", "obsidian:1:abc12345", { keepalive: 1 });
    assert.equal((await a.welcome()).keepalive, 1, "welcome zapowiada pingi");
    a.facts(1);
    await until(async () => (await rows(port)).includes("p:0:1"), 5000, "wiersz p:0:1");
    await until(() => a.frames.find((f) => f.t === "ping"), 8000, "ping demona");
    // Zerwanie i powrót po 3 s: wiersz p:0:1 w każdej próbce /api/agents, w przerwie z `reconnecting`.
    a.end();
    const samples: { has: boolean; reconnecting: boolean }[] = [];
    const sample = async () => {
      const row = (await agents(port)).find((x) => x.id === "p:0:1");
      samples.push({ has: !!row, reconnecting: row?.reconnecting === true });
    };
    const t0 = Date.now();
    while (Date.now() - t0 < 3000) { await sample(); await sleep(100); }
    const b = new FakeHost(dir, "abc12345", "obsidian:1:abc12345", { keepalive: 1 });
    await b.welcome();
    await sample();
    b.facts(1);
    await until(async () => (await agents(port)).find((x) => x.id === "p:0:1" && !x.reconnecting), 5000, "świeży wiersz po hello");
    for (let i = 0; i < 5; i++) { await sample(); await sleep(100); }
    assert.ok(samples.length > 20, `próbek ${samples.length}`);
    assert.equal(samples.filter((x) => !x.has).length, 0, "wiersz ani razu nie zniknął");
    assert.ok(samples.some((x) => x.reconnecting), "w przerwie wiersz ma reconnecting");
    let text = log(dir);
    assert.match(text, /host\.linger hostId=obsidian:1:abc12345/);
    assert.match(text, /host\.add hostId=obsidian:1:abc12345 app=obsidian slot=0 resumed=1/);
    assert.doesNotMatch(text, /host\.remove hostId=obsidian:1:abc12345/);
    // Zerwanie na dłużej niż karencja: wiersz trzyma się ~10 s, potem znika (host.remove).
    b.end();
    const t1 = Date.now();
    await until(async () => (await agents(port)).find((x) => x.id === "p:0:1")?.reconnecting === true, 3000, "karencja B");
    await until(async () => !(await rows(port)).includes("p:0:1"), 15_000, "wiersz znika po karencji");
    const gone = Date.now() - t1;
    assert.ok(gone >= 9000 && gone <= 13_000, `wiersz zniknął po ${gone} ms`);
    text = log(dir);
    assert.match(text, /host\.remove hostId=obsidian:1:abc12345 slot=0/);
    assert.doesNotMatch(text, /host\.reject code=idle/);
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

test("dockd run: port zajęty → demon żyje (EADDRINUSE w logu), po zwolnieniu nowe hello → health ≤1 s", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const squatter: Server = createServer();
  await new Promise<void>((r) => squatter.listen(port, "127.0.0.1", () => r()));
  const d = spawnDockd(dir, port);
  try {
    await until(() => log(dir).includes("EADDRINUSE"), 8000, "EADDRINUSE w logu");
    assert.equal(d.child.exitCode, null, "demon żyje");
    await until(() => existsSync(join(dir, "host.sock")), 5000, "gniazdo");
    await new Promise<void>((r) => squatter.close(() => r()));
    const host = new FakeHost(dir, "abc12345", "obsidian:1:abc12345");
    await host.welcome();
    const t0 = Date.now();
    await until(() => health(port).then((x) => x?.mode === "daemon"), 1000, "health po hello");
    assert.ok(Date.now() - t0 <= 1000);
    host.end();
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
    assert.doesNotMatch(log(dir), /sync-spawn/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
    squatter.close();
  }
});

test("dockd install --dry-run --label …test: plist na stdout, nic nie zapisane", { skip: skip || (process.platform !== "darwin" ? "tylko macOS" : false), timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const d = spawnDockd(dir, port, ["install", "--dry-run", "--label", "com.modular-context.dock.test"]);
  assert.equal(await d.exited, 0);
  assert.match(d.out(), /<key>Label<\/key><string>com\.modular-context\.dock\.test<\/string>/);
  assert.match(d.out(), /<key>MC_DOCK_DIR<\/key>/);
  assert.match(d.out(), /launchctl bootstrap gui\/\d+ /);
  assert.equal(existsSync(join(dir, "Library")), false);
  assert.equal(existsSync(join(dir, "daemon")), false);
  assert.equal(readFileSync(join(dir, "settings.json"), "utf8"), JSON.stringify({ version: 1, bins: { claude: null } }), "settings.json nietknięte");
});

const owned = (dir: string) => ["dockd.lock", "host.sock", "host.token"].filter((f) => existsSync(join(dir, f)));
/** Kod wyjścia albo "żyje" po `ms` — brak strażnika daje szybki, czytelny błąd zamiast limitu testu. */
const exitWithin = (d: Dockd, ms: number) => Promise.race([d.exited, sleep(ms).then(() => "żyje" as const)]);

test("supervisor stdin: EOF kończy demona ≤ 1 s (kod 0, lock i gniazdo usunięte, port wolny, decyzja dostaje {})", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const d = spawnDockd(dir, port, ["run"], { stdin: "pipe", env: { MC_DOCK_SUPERVISOR: "stdin" } });
  try {
    await until(() => health(port).then((x) => x?.mode === "daemon"), 10_000, "health");
    // Dane od nadzorcy są odrzucane — demon żyje dalej.
    d.child.stdin!.write("ping\n");
    // Decyzja bez widza czeka WINDOW_EVIDENCE_MS (15 s); stop nadzorcy oddaje jej {} od razu.
    const decision = fetch(`http://127.0.0.1:${port}/hook/decide`, {
      method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ session_id: "11111111-2222-4333-8444-555555555555", hook_event_name: "PermissionRequest", cwd: "/w",
        permission_mode: "default", tool_name: "Bash", tool_input: { command: "npm test" }, transcript_path: "/t.jsonl" }),
    }).then(async (r) => ({ status: r.status, body: await r.json() as unknown }), (e: unknown) => ({ status: 0, body: String(e) }));
    await until(() => health(port).then((x) => x?.pending === 1), 5000, "decyzja oczekuje");
    assert.equal(d.child.exitCode, null, "dane na stdin nie kończą demona");
    const t0 = Date.now();
    d.child.stdin!.end();
    assert.equal(await exitWithin(d, 3000), 0);
    const ms = Date.now() - t0;
    assert.ok(ms <= 1500, `stop po EOF trwał ${ms} ms`);
    assert.deepEqual(await decision, { status: 200, body: {} });
    assert.deepEqual(owned(dir), [], "lock, gniazdo i token usunięte");
    assert.ok(await portReleased(port), `port ${port} zwolniony`);
    const text = log(dir);
    assert.match(text, /daemon\.start .*supervisor=stdin/);
    assert.match(text, /supervisor\.gone why=end/);
    assert.match(text, /daemon\.stop signal=supervisor-gone/);
    assert.match(text, /daemon\.exit code=0/);
    assert.doesNotMatch(text, /daemon\.stop-timeout/);
    assert.doesNotMatch(text, /sync-spawn/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

test("supervisor stdin: SIGKILL nadzorcy (awaria aplikacji) → demon wychodzi ≤ 1 s, port i lock zwolnione", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  // Pośrednik w roli DaemonSupervisor: trzyma rurę na stdin demona i podaje jego pid.
  const script = 'const c = require("node:child_process").spawn(process.execPath, [process.argv[1], "run"], { stdio: ["pipe", "ignore", "ignore"] });'
    + ' process.stdout.write(c.pid + "\\n"); setInterval(() => undefined, 1000);';
  const sup = spawn(process.execPath, ["-e", script, BUNDLE!], { env: { ...envFor(dir, port), MC_DOCK_SUPERVISOR: "stdin" }, stdio: ["ignore", "pipe", "ignore"] });
  let pidLine = "";
  sup.stdout!.on("data", (c) => { pidLine += c; });
  const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; } };
  let pid = 0;
  try {
    pid = await until(() => Number(/^(\d+)\n/.exec(pidLine)?.[1] ?? 0), 5000, "pid demona");
    const h = await until(() => health(port).then((x) => x?.mode === "daemon" && x), 10_000, "health");
    assert.equal(h.daemon.pid, pid);
    const t0 = Date.now();
    sup.kill("SIGKILL");
    await until(() => !alive(pid), 3000, "demon po śmierci nadzorcy");
    const ms = Date.now() - t0;
    assert.ok(ms <= 1500, `wyjście po SIGKILL nadzorcy trwało ${ms} ms`);
    assert.deepEqual(owned(dir), [], "lock, gniazdo i token usunięte");
    assert.ok(await portReleased(port), `port ${port} zwolniony`);
    const text = log(dir);
    assert.match(text, /supervisor\.gone why=end/);
    assert.match(text, /daemon\.exit code=0/);
  } finally {
    if (sup.exitCode === null && sup.signalCode === null) sup.kill("SIGKILL");
    if (pid && alive(pid)) process.kill(pid, "SIGKILL");
  }
});

test("supervisor stdin: EOF przed startem serwera (aplikacja padła przy uruchamianiu) → wyjście bez bindu", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const d = spawnDockd(dir, port, ["run"], { stdin: "pipe", env: { MC_DOCK_SUPERVISOR: "stdin" } });
  try {
    d.child.stdin!.end();
    const t0 = Date.now();
    assert.equal(await exitWithin(d, 10_000), 0);
    assert.ok(Date.now() - t0 <= 5000, `wyjście trwało ${Date.now() - t0} ms`);
    assert.deepEqual(owned(dir), [], "lock, gniazdo i token usunięte");
    assert.ok(await portReleased(port), `port ${port} wolny`);
    const text = log(dir);
    assert.match(text, /daemon\.stop signal=supervisor-gone/);
    assert.doesNotMatch(text, /server\.listening/, "serwer nie wystartował");
    assert.match(text, /daemon\.exit code=0/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

test("supervisor stdin: bez zmiennej zamknięcie stdin nie kończy demona przez 2 s (jak dziś)", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const d = spawnDockd(dir, port, ["run"], { stdin: "pipe" });
  try {
    await until(() => health(port).then((x) => x?.mode === "daemon"), 10_000, "health");
    d.child.stdin!.end();
    await sleep(2000);
    assert.equal(d.child.exitCode, null, "demon żyje po zamknięciu stdin");
    assert.equal((await health(port))?.mode, "daemon");
    const text = log(dir);
    assert.match(text, /daemon\.start .*supervisor=-/);
    assert.doesNotMatch(text, /supervisor\.gone/);
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
    assert.match(log(dir), /daemon\.stop signal=SIGTERM/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

// ── WP1-B4 (spec D5 v2 §8.5c–d, P12; K0-03, K0-22b, K0-32) ─────────────────────────────────────────────

test("dockd install z bundla moduleONE (…/X.app/Contents/Resources/daemon/) → kod 2, bez plista, bez kopii, settings.json nietknięte", { skip, timeout: 60_000 }, async () => {
  const dir = setupDir();
  const port = await freePort();
  const daemonDir = join(dir, "X.app", "Contents", "Resources", "daemon");
  mkdirSync(daemonDir, { recursive: true });
  const script = join(daemonDir, "dockd.cjs");
  copyFileSync(BUNDLE!, script);
  const shim = join(dirname(BUNDLE!), "dock-hook.cjs");
  if (existsSync(shim)) copyFileSync(shim, join(daemonDir, "dock-hook.cjs"));
  // Dowiązanie do katalogu bundla: tryb bundla po realpath (jak `dockd hooks`, spec D5 v2 §2.1).
  symlinkSync(daemonDir, join(dir, "link"));
  const before = readFileSync(join(dir, "settings.json"), "utf8");
  const label = ["--label", "com.modular-context.dock.test"];
  // Kolejność bezpieczna: najpierw --dry-run (bez odmowy wypisałby tylko plan); instalacja właściwa dopiero,
  // gdy dry-run dał kod 2 — assert przerywa test wcześniej, więc launchctl nigdy nie startuje.
  const cases: { what: string; args: string[]; o: SpawnOptions }[] = [
    { what: "--dry-run", args: ["install", "--dry-run", ...label], o: { script } },
    { what: "--dry-run przez dowiązanie", args: ["install", "--dry-run", ...label], o: { script: join(dir, "link", "dockd.cjs") } },
    { what: "--dry-run z MC_DOCK_DEV=1 (bez zwolnienia)", args: ["install", "--dry-run", ...label], o: { script, env: { MC_DOCK_DEV: "1" } } },
    { what: "instalacja", args: ["install", ...label], o: { script } },
  ];
  for (const c of cases) {
    const d = spawnDockd(dir, port, c.args, c.o);
    assert.equal(await d.exited, 2, `${c.what}: ${d.out()}`);
    assert.equal(d.out(), "dockd install: w moduleONE demona uruchamia aplikacja; dockd install jest dla instalacji deweloperskich\n", c.what);
  }
  assert.equal(existsSync(join(dir, "Library")), false, "bez plista w ~/Library/LaunchAgents");
  assert.equal(existsSync(join(dir, "daemon")), false, "bez kopii bundla w <dir>/daemon");
  assert.equal(readFileSync(join(dir, "settings.json"), "utf8"), before, "settings.json nietknięte (bez resolveBins)");
  // Ten sam bundel poza .app (instalacja deweloperska) — dry-run działa jak dotąd.
  const dev = spawnDockd(dir, port, ["install", "--dry-run", ...label]);
  assert.equal(await dev.exited, 0, dev.out());
  assert.match(dev.out(), /<key>Label<\/key><string>com\.modular-context\.dock\.test<\/string>/);
});

test("profil z settings.json: /api/capabilities (commander.voice, transcriptionWav), ?probe=1 i dockd doctor (linia profil bez imienia)", { skip, timeout: 60_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-dockd-"));
  const port = await freePort();
  const NAME = "Zażółć Testowa";
  // Atrapa whisper-cli (nigdy nie uruchamiana: backend off, bez transkrypcji) + model pod HOME: transcriptionWav = fakt o plikach.
  mkdirSync(join(dir, "bin"));
  const whisper = join(dir, "bin", "whisper-cli");
  writeFileSync(whisper, "#!/bin/sh\nexit 99\n");
  chmodSync(whisper, 0o755);
  mkdirSync(join(dir, ".cache", "whisper"), { recursive: true });
  writeFileSync(join(dir, ".cache", "whisper", "ggml-large-v3-turbo.bin"), "synthetic model");
  writeFileSync(join(dir, "settings.json"), JSON.stringify({
    version: 1, seeded: true, owner: { name: NAME }, language: "en", voice: { backend: "off", appleServerConsent: false }, routines: { enabled: true },
    bins: { claude: null, whisper, ffmpeg: join(dir, "bin", "brak-ffmpeg") },
  }));
  const d = spawnDockd(dir, port);
  try {
    await until(() => health(port).then((x) => x?.mode === "daemon"), 10_000, "health");
    const caps = await (await fetch(`http://127.0.0.1:${port}/api/capabilities`)).json() as any;
    assert.deepEqual(caps.commander.voice, { backend: "off", language: "en" }, "commander.voice z profilu");
    assert.equal(caps.commander.transcriptionWav, true, "K0-22b: whisper-cli + model są — niezależnie od backendu");
    assert.equal(caps.commander.transcription, false, "voice.backend=off: demon nie transkrybuje (i bez ffmpeg)");
    assert.equal(caps.commander.plannerAvailable, false, "bins.claude=null");
    assert.equal(caps.mode, "daemon");
    const agents = await (await fetch(`http://127.0.0.1:${port}/api/agents?monitor=1`)).json() as any;
    assert.deepEqual(agents.commander, caps.commander, "/api/agents niesie te same zdolności");
    // Transkrypcja przy backend off: 503 bez procesu (atrapa whispera zakończyłaby się kodem 99).
    const tr = await fetch(`http://127.0.0.1:${port}/api/commander/transcribe`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify({ mimeType: "audio/wav", audio: Buffer.alloc(48).toString("base64") }) });
    assert.equal(tr.status, 503);
    const probe = await (await fetch(`http://127.0.0.1:${port}/api/health?probe=1`, { headers: { "X-MC-Dock": "1" } })).json() as any;
    assert.deepEqual(probe.probe.config, { ownerName: "set", language: "en", voiceBackend: "off", routinesEnabled: true });
    assert.equal(probe.probe.claude?.state, "missing", "fasada Claude Code podpięta (bins.claude=null → bez spawnu)");
    assert.equal("claudeFlags" in probe.probe, false, "bez binarki bez claude --help");
    const doc = spawnDockd(dir, port, ["doctor"]);
    assert.equal(await doc.exited, 1, "FAIL bin claude (bins.claude=null)");
    assert.match(doc.out(), /^INFO profil: imię właściciela: ustawione; język: en; voice\.backend: off; rutyny: włączone$/m);
    assert.match(doc.out(), /^INFO voice\.wav: nieużywany: voice\.backend=off/m);
    assert.doesNotMatch(doc.out(), /^\S+\s+claude\.(version|auth|flags):/m);
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
    for (const [what, text] of [["capabilities", JSON.stringify(caps)], ["agents", JSON.stringify(agents)], ["probe", JSON.stringify(probe)], ["doctor", doc.out()], ["dockd.log", log(dir)]]) {
      assert.equal(text.includes(NAME) || text.includes("Zażółć"), false, `imię nie trafia do: ${what}`);
    }
    assert.doesNotMatch(log(dir), /sync-spawn/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});

test("Claude Code w żywym demonie (atrapa claude w bins.claude): dockd doctor ma claude.version, claude.auth i claude.flags; --help raz na dwa doctory", { skip, timeout: 60_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-dockd-"));
  const port = await freePort();
  // Atrapa CLI (K0-37/K0-38: agenci nie uruchamiają prawdziwego claude): wersja, logowanie, pomoc z flagami zadań,
  // pusty feed `agents --json --all`; każde wywołanie dopisuje argv do calls.log obok skryptu (tylko wbudowane powłoki).
  mkdirSync(join(dir, "bin"));
  const claude = join(dir, "bin", "claude");
  writeFileSync(claude, [
    "#!/bin/sh",
    'echo "$*" >> "${0%/*}/calls.log"',
    'case "$1" in',
    '  --version) echo "2.1.310 (Claude Code)" ;;',
    '  --help) printf "%s\\n" "Usage: claude [options]" "Options:" "  --input-format <format>" "  --permission-prompt-tool <tool>" \\',
    '      "  --session-id <uuid>" "  -n, --name <name>" "  --append-system-prompt <prompt>" "  -h, --help  Display help" ;;',
    '  auth) echo \'{"loggedIn": true}\' ;;',
    '  agents) echo "[]" ;;',
    '  *) exit 1 ;;',
    "esac",
    "",
  ].join("\n"));
  chmodSync(claude, 0o755);
  // seeded:false = sędzia i nudge wyłączone (żadnego `claude -p`).
  writeFileSync(join(dir, "settings.json"), JSON.stringify({ version: 1, seeded: false, bins: { claude } }));
  const d = spawnDockd(dir, port);
  const calls = () => { try { return readFileSync(join(dir, "bin", "calls.log"), "utf8").trim().split("\n"); } catch { return []; } };
  try {
    await until(() => health(port).then((x) => x?.mode === "daemon" && x?.claude?.version === "2.1.310"), 15_000, "health.claude po sondzie startowej");
    for (let i = 0; i < 2; i++) {
      const doc = spawnDockd(dir, port, ["doctor"]);
      await doc.exited;
      assert.match(doc.out(), /^OK\s+bin claude: /m, doc.out());
      assert.match(doc.out(), /^OK\s+claude\.version: 2\.1\.310 \(≥ \d+\.\d+\.\d+\)$/m, doc.out());
      assert.match(doc.out(), /^OK\s+claude\.auth: zalogowany \(claude auth status\)$/m);
      assert.match(doc.out(), /^OK\s+claude\.flags: flagi zadań w claude --help: --session-id --input-format --permission-prompt-tool --name --append-system-prompt$/m);
      assert.match(doc.out(), /^INFO profil: imię właściciela: brak; język: en; voice\.backend: auto; rutyny: wyłączone$/m);
    }
    const c = calls();
    assert.equal(c.filter((l) => l === "--help").length, 1, `jedno --help na dwa doctory (pamięć): ${c.join(" | ")}`);
    assert.equal(c.filter((l) => l === "--version").length, 1, "jedno --version (sonda startowa, K0-15e)");
    assert.equal(c.filter((l) => l === "auth status").length, 1, "auth status z pamięci 10 min");
    assert.deepEqual(c.filter((l) => !["--help", "--version", "auth status", "agents --json --all"].includes(l)), [], "żadnych innych wywołań (bez claude -p)");
    d.child.kill("SIGTERM");
    assert.equal(await d.exited, 0);
    assert.doesNotMatch(log(dir), /sync-spawn/);
  } finally {
    if (d.child.exitCode === null) d.child.kill("SIGKILL");
  }
});
