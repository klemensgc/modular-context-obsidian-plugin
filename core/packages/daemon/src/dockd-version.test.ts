/** WP1-A2 (K0-14b, K0-08, K0-08a): jedno źródło wersji demona = `version` z `packages/daemon/package.json`.
 *  `DOCKD_VERSION` pochodzi z importu JSON (esbuild wstawia do bundla samo pole `version`), więc prawdziwy bundel
 *  `dist/dockd.cjs` (tu: `MC_DOCKD_BUNDLE` z `scripts/test.mjs`) pokazuje ją w `/api/health.daemon.version` i w
 *  `dockd.lock` bez czytania `package.json` w czasie działania. Schemat `X.Y.Z` (albo `X.Y.Z-beta.N`, K0-08);
 *  numer budowy dokłada `make-app.sh` (WP3). Demon w piaskownicy: `HOME`/`MC_DOCK_DIR` w katalogu tymczasowym,
 *  wolny port (nigdy 47823), `bins.claude: null`, `MC_DOCK_NOTIFY=0`. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DOCKD_VERSION } from "./daemon";

/** Runner demona podaje MC_DAEMON_ROOT; runner pluginu (test:dock) startuje z packages/plugin. */
function daemonRoot(): string {
  const dir = [process.env.MC_DAEMON_ROOT, process.cwd(), join(process.cwd(), "../daemon")]
    .filter((d): d is string => !!d).find((d) => existsSync(join(d, "src/daemon.ts")) && existsSync(join(d, "package.json")));
  assert.ok(dir, "nie znaleziono katalogu packages/daemon");
  return dir;
}

const pkg = () => JSON.parse(readFileSync(join(daemonRoot(), "package.json"), "utf8")) as { name: string; version: unknown; description?: unknown };

/** K0-08: `X.Y.Z` albo `X.Y.Z-beta.N`, bez zer wiodących. */
const VERSION_RE = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-beta\.[1-9]\d*)?$/;

test("wersja: DOCKD_VERSION = version z package.json (@mc/daemon), schemat X.Y.Z; bez literału wersji w daemon.ts", () => {
  const p = pkg();
  assert.equal(p.name, "@mc/daemon");
  assert.equal(typeof p.version, "string");
  assert.match(p.version as string, VERSION_RE);
  assert.equal(DOCKD_VERSION, p.version);
  const source = readFileSync(join(daemonRoot(), "src/daemon.ts"), "utf8");
  assert.doesNotMatch(source, /DOCKD_VERSION(?:\s*:\s*string)?\s*=\s*["'`\d]/, "wersja nie jest drugi raz wpisana ręcznie");
  assert.match(source, /import \{ version as PACKAGE_VERSION \} from "\.\.\/package\.json";/);
});

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;
/** Domyślny port demona właściciela — testy nigdy go nie biorą (K1 P-6). */
const OWNER_PORT = 47823;

function portBusy(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    execFile("lsof", ["-nP", "-t", `-iTCP:${port}`], { timeout: 5000 }, (err, stdout) => resolve(!err && String(stdout).trim() !== ""));
  });
}

/** Wolny port (K0-37a): `listen(0)`, potem kontrola `lsof`; nigdy OWNER_PORT. */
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

test("bundel: /api/health.daemon.version i dockd.lock = version z package.json; reszta package.json nie trafia do bundla", { skip: noBundle, timeout: 30_000 }, async (t) => {
  const { version, description } = pkg();
  const text = readFileSync(BUNDLE!, "utf8");
  assert.ok(text.includes(`var version = ${JSON.stringify(version)};`), "wersja wstawiona do bundla przy budowie");
  assert.equal(typeof description, "string");
  assert.equal(text.includes(description as string), false, "nazwany import JSON: tylko pole version, bez opisu i skryptów");

  const dir = await mkdtemp(join(tmpdir(), "mc-dockd-version-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  const port = await freePort();
  const child = spawn(process.execPath, [BUNDLE!, "run"], {
    env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MC_DOCK_PORT: String(port), MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8" },
    stdio: ["ignore", "ignore", "ignore"],
  });
  const exited = new Promise<number | null>((r) => child.on("exit", (code) => r(code)));
  t.after(() => { if (child.exitCode === null) child.kill("SIGKILL"); });
  let health: any = null;
  for (let i = 0; i < 300 && !health; i++) {
    try { const r = await fetch(`http://127.0.0.1:${port}/api/health`); if (r.ok) health = await r.json(); } catch {}
    if (!health) await new Promise((r) => setTimeout(r, 25));
  }
  assert.ok(health, "demon odpowiada na /api/health");
  assert.equal(health.mode, "daemon");
  assert.equal(health.daemon.version, version, "/api/health.daemon.version (K0-08a)");
  const lock = JSON.parse(await readFile(join(dir, "dockd.lock"), "utf8"));
  assert.deepEqual([lock.version, lock.pid, lock.port], [version, child.pid, port], "dockd.lock");
  child.kill("SIGTERM");
  assert.equal(await exited, 0);
  const started = (await readFile(join(dir, "dockd.log"), "utf8")).split("\n").find((l) => l.includes("daemon.start"));
  assert.ok(started?.includes(`version=${version}`), `log daemon.start z wersją: ${started}`);
});
