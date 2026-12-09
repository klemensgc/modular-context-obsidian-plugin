/** WP1-B2 (spec D5 v2 §8.3, §11.2; K0-13a, K0-14, K0-14b): `dockd config get|set [--json]`.
 *  - pięć testów §11.2: przez demona gdy działa · bezpośrednio gdy nie działa · `bins`/`nodePath` (i `tasks.*`,
 *    K0-13a) przy działającym demonie → `daemon-running` · mieszane klucze bez częściowego zapisu · `owner.name`
 *    nie trafia do stderr;
 *  - `dockd install przy działającym demonie nie gubi zmiany dock* i zapisuje nowe bins` (pisarz `cli` w `main.ts`);
 *  - wykrycie demona po locku i `instanceId` (obcy demon na porcie nie dostaje żadnego żądania), demon bez
 *    odpowiedzi, plik nowszej wersji i uszkodzony, argv, plik wzorcowy `src/hooks/fixtures/config-get.json`
 *    (`MC_UPDATE_FIXTURES=1` przepisuje), E2E przez `MC_DOCKD_BUNDLE` (test akceptacyjny wiersza WP1-B2).
 *  „Demon” w procesie = `DockCore` z deps `buildDaemonCoreDeps` (prawdziwe `/api/config`, pisarz `daemon`)
 *  i atrapą peer guarda (`PeerGuard.fixed`) — bez lsof, bez `claude`, bez banerów; port z `listen(0)`, nigdy 47823. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync } from "node:fs";
import { chmod, mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile } from "node:fs/promises";
import { createServer as createHttpServer } from "node:http";
import { createServer as createNetServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CONFIG_USAGE, configMain, detectDaemon, parseConfigArgs, parseConfigChange, type ConfigCliDeps,
} from "./config-cli";
import { DockCore } from "./dock-core";
import { buildDaemonCoreDeps } from "./daemon";
import { HostRegistry } from "./hosts";
import { resolveDockPaths, type DockPaths } from "./paths";
import { ProcTable } from "./proc-table";
import { SessionStore } from "./session-store";
import { SettingsStore, SettingsValidationError } from "./settings-store";
import { startDockServer } from "./core/dock-server";
import { PeerGuard, type PeerInfo } from "./core/peer-guard";
import { FakeHost } from "./testing/fake-host";

const HUMAN: PeerInfo = { pid: 4242, kind: "human" };
const AGENT: PeerInfo = { pid: 514, kind: "agent", agent: "claude", agentSid: null };

async function freePort(): Promise<number> {
  for (;;) {
    const s = createNetServer();
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", () => r()));
    const port = (s.address() as { port: number }).port;
    await new Promise<void>((r) => s.close(() => r()));
    if (port !== 47823) return port;
  }
}

interface Box { root: string; dir: string; port: number; env: Record<string, string>; paths: DockPaths; settings: string }

/** Piaskownica: HOME, MC_DOCK_DIR (jeszcze nieistniejący `<root>/d`) i wolny port (K0-37). */
async function sandbox(t: TestContext): Promise<Box> {
  const root = await mkdtemp(join(tmpdir(), "mc-cfg-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const port = await freePort();
  const env = { HOME: root, MC_DOCK_DIR: join(root, "d"), MC_DOCK_PORT: String(port) };
  const paths = resolveDockPaths({ env });
  return { root, dir: paths.dir, port, env, paths, settings: paths.settings };
}

async function seed(box: Box, data: unknown): Promise<string> {
  await mkdir(box.dir, { recursive: true, mode: 0o700 });
  const text = typeof data === "string" ? data : JSON.stringify(data, null, 2) + "\n";
  await writeFile(box.settings, text, { mode: 0o600 });
  return text;
}

const disk = async (box: Box) => JSON.parse(await readFile(box.settings, "utf8"));

interface Run { code: number; stdout: string; stderr: string; doc: any }

/** `dockd config …` w procesie (te same wejście/wyjście co `main.ts`, env piaskownicy). */
async function cli(box: Box, argv: string[], deps: ConfigCliDeps = {}): Promise<Run> {
  let stdout = "";
  let stderr = "";
  const code = await configMain(argv, { stdout: (s) => { stdout += s; }, stderr: (s) => { stderr += s; }, env: box.env }, deps);
  return { code, stdout, stderr, doc: argv.includes("--json") ? JSON.parse(stdout) : null };
}

const fakeFeed = () => ({ list: () => [], transcript: () => null, start: () => undefined, stop: () => undefined, ok: false, lastSuccessAt: 0 });
const fakeConnection = () => ({ start: () => undefined, stop: () => undefined, snapshot: () => ({ online: null, target: "", checkedAt: 0, outages: [], stalled: [] }) });

interface Daemon { core: DockCore; store: SettingsStore; instanceId: string; url: string }

/** Działający demon w procesie: SettingsStore pisarza `daemon`, `profile`/`config` z `buildDaemonCoreDeps`,
 *  `/api/health` z `mode: "daemon"` i `daemon.instanceId`, lock `<dir>/dockd.lock` jak `runDaemon`. */
async function startDaemon(t: TestContext, box: Box, peer: PeerInfo = HUMAN): Promise<Daemon> {
  await mkdir(box.dir, { recursive: true, mode: 0o700 });
  const store = new SettingsStore(box.settings);
  await store.init();
  const prevNotify = process.env.MC_DOCK_NOTIFY;
  process.env.MC_DOCK_NOTIFY = "0";
  const d = buildDaemonCoreDeps({ paths: box.paths, store, table: new ProcTable({ run: async () => "" }), registry: new HostRegistry(), log: () => undefined });
  if (prevNotify === undefined) delete process.env.MC_DOCK_NOTIFY; else process.env.MC_DOCK_NOTIFY = prevNotify;
  t.after(() => d.registry?.stop());
  const instanceId = randomBytes(8).toString("hex");
  const core = new DockCore({
    host: new FakeHost([]), persistence: store, judgeCacheFile: null, port: box.port, startServer: startDockServer,
    serverOptions: {
      mode: "daemon", peerGuard: PeerGuard.fixed(peer), syncIntervalMs: 60_000,
      health: { info: () => ({ daemon: { pid: process.pid, instanceId } }), probe: async () => ({}) },
    },
    claudeAgents: fakeFeed(), procTable: new ProcTable({ run: async () => "" }), sessions: new SessionStore(),
    workflows: { runsFor: () => [] }, connection: fakeConnection(), claudeBin: null, commanderFactory: () => null,
    ownerIdle: async () => null, notifier: null, terminalApp: null, auditDir: null,
    registry: d.registry, profile: d.profile, config: d.config, log: () => undefined,
  });
  assert.equal(await core.start(), true);
  t.after(() => core.stop());
  await writeFile(box.paths.lock, JSON.stringify({ pid: process.pid, startedAt: Date.now(), instanceId, port: box.port, version: "test" }));
  return { core, store, instanceId, url: `http://127.0.0.1:${box.port}` };
}

const post = (url: string, path: string, body: unknown) =>
  fetch(`${url}${path}`, { method: "POST", headers: { "X-MC-Dock": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });

const BASE = {
  version: 1, seeded: true, dock: { dockTheme: "light" }, owner: { name: "Tadeusz" },
  bins: { claude: null }, nodePath: "/opt/node/bin/node", tasks: { version: 1, maxConcurrent: 2 }, future: { kept: true },
};

test("config set przez demona gdy działa", async (t) => {
  const box = await sandbox(t);
  await seed(box, BASE);
  const daemon = await startDaemon(t, box);

  const r = await cli(box, ["set", "owner.name=  Tadeusz  ", "language=en", "voice.appleServerConsent=true", "routines.enabled=true", "--json"]);
  assert.equal(r.code, 0, r.stdout);
  assert.equal(r.stderr, "", "--json: stderr pusty");
  assert.equal(r.doc.schema, 1);
  assert.equal(r.doc.command, "config");
  assert.equal(r.doc.action, "set");
  assert.equal(r.doc.result, "ok");
  assert.equal(r.doc.exitCode, 0);
  assert.equal(r.doc.via, "daemon");
  assert.equal(r.doc.restartRequired, false);
  assert.deepEqual(r.doc.keys, ["owner.name", "language", "voice.appleServerConsent", "routines.enabled"]);
  assert.equal(r.doc.error, undefined);
  assert.equal(r.doc.config.owner.name, "Tadeusz", "imię znormalizowane (trim)");
  assert.equal(r.doc.config.language, "en");
  assert.deepEqual(r.doc.config.voice, { backend: "auto", appleServerConsent: true, daemonTranscription: false });
  assert.deepEqual(r.doc.config.routines, { enabled: true });
  assert.deepEqual(r.doc.config.bins.claude, { path: null, ok: false, source: "settings" });
  assert.equal(r.doc.config.nodePath, "/opt/node/bin/node");
  assert.equal(r.doc.config.tasks.maxConcurrent, 2, "tasks z pliku (widok demona ich nie niesie)");

  // Na żywo, bez restartu: ten sam getter profilu dla commandera, zadań i rutyn (K0-14).
  assert.deepEqual(daemon.core.profile(), { ownerName: "Tadeusz", language: "en", voice: { backend: "auto", appleServerConsent: true } });
  const after = await disk(box);
  assert.deepEqual(after.owner, { name: "Tadeusz" }, "zapisał demon (pisarz daemon)");
  assert.equal(after.language, "en");
  assert.deepEqual(after.routines, { enabled: true });
  assert.deepEqual(after.bins, { claude: null }, "sekcje CLI bez zmian");
  assert.equal(after.nodePath, "/opt/node/bin/node");
  assert.deepEqual(after.tasks, { version: 1, maxConcurrent: 2 });
  assert.deepEqual(after.dock, { dockTheme: "light" });
  assert.deepEqual(after.future, { kept: true });

  const g = await cli(box, ["get", "--json"]);
  assert.equal(g.code, 0);
  assert.equal(g.doc.via, "daemon");
  assert.equal(g.doc.action, "get");
  assert.deepEqual(g.doc.config, r.doc.config, "get przez demona = widok po zmianie");
  const text = await cli(box, ["get"]);
  assert.equal(text.code, 0);
  assert.match(text.stdout, /^owner\.name=Tadeusz$/m);
  assert.match(text.stdout, /^tasks\.maxConcurrent=2$/m);
  assert.match(text.stdout, new RegExp(`^# źródło: demon na porcie ${box.port}$`, "m"));

  // Agent w łańcuchu klienta: peer guard demona → 403 → exit 2, nic nie zmienione.
  const abox = await sandbox(t);
  const before = await seed(abox, BASE);
  const agent = await startDaemon(t, abox, AGENT);
  const refused = await cli(abox, ["set", "language=pl", "--json"]);
  assert.equal(refused.code, 2);
  assert.equal(refused.doc.result, "refused");
  assert.equal(refused.doc.via, null);
  assert.equal(refused.doc.config, null);
  assert.equal(refused.doc.error.kind, "refusal");
  assert.equal(refused.doc.error.code, "agent-caller");
  assert.equal(await readFile(abox.settings, "utf8"), before);
  assert.equal(agent.core.profile().language, "en", "domyślny język bez zmian (odmowa)");
  const ag = await cli(abox, ["get", "--json"]);
  assert.equal(ag.code, 2);
  assert.equal(ag.doc.error.code, "agent-caller");
  assert.equal(JSON.stringify(ag.doc).includes("Tadeusz"), false, "odmowa nie niesie imienia");
});

test("config set bezpośrednio gdy nie działa", async (t) => {
  const box = await sandbox(t);
  await seed(box, { version: 1, seeded: true, dock: { dockTheme: "light" }, owner: { name: "Tadeusz" }, future: { kept: true } });

  const r = await cli(box, ["set", "owner.name=Tadeusz", "language=en", `bins.claude=${box.root}/bin/claude`, "bins.codex=null",
    "nodePath=/opt/node/bin/node", "tasks.maxConcurrent=4", "tasks.perHour=", "--json"]);
  assert.equal(r.code, 0, r.stdout);
  assert.equal(r.stderr, "");
  assert.equal(r.doc.via, "file");
  assert.equal(r.doc.restartRequired, true, "bins/nodePath/tasks działają po restarcie demona");
  assert.equal(r.doc.config.owner.name, "Tadeusz");
  assert.deepEqual(r.doc.config.bins.claude, { path: `${box.root}/bin/claude`, ok: false, source: "settings" });
  assert.equal(r.doc.config.bins.codex.source, "default", "codex:null = szukaj w PATH plista (jak configBins demona)");
  assert.deepEqual(r.doc.config.tasks, { version: 1, maxConcurrent: 4, perHour: 12, maxMinutes: 60, decisionTimeoutMin: 30 });
  const d1 = await disk(box);
  assert.equal(d1.version, 1);
  assert.equal(d1.seeded, true);
  assert.deepEqual(d1.dock, { dockTheme: "light" }, "sekcja dock bez zmian");
  assert.deepEqual(d1.owner, { name: "Tadeusz" });
  assert.equal(d1.language, "en");
  assert.deepEqual(d1.bins, { claude: `${box.root}/bin/claude`, codex: null });
  assert.equal(d1.nodePath, "/opt/node/bin/node");
  assert.deepEqual(d1.tasks, { version: 1, maxConcurrent: 4 });
  assert.deepEqual(d1.future, { kept: true }, "nieznany klucz zostaje");
  assert.equal((await stat(box.settings)).mode & 0o777, 0o600);

  // Puste = usuń: imię, binarka, nodePath, limit (wraca domyślna).
  const e = await cli(box, ["set", "owner.name=", "bins.claude=", "nodePath=", "tasks.maxConcurrent=", "--json"]);
  assert.equal(e.code, 0);
  const d2 = await disk(box);
  assert.equal(d2.owner, undefined);
  assert.deepEqual(d2.bins, { codex: null });
  assert.equal(d2.nodePath, undefined);
  assert.deepEqual(d2.tasks, { version: 1 });
  assert.equal(e.doc.config.owner.name, null);
  assert.equal(e.doc.config.tasks.maxConcurrent, 3);

  // Same klucze demona przy zatrzymanym demonie: bez restartu; katalog tworzony (0700), gdy go nie ma.
  const fresh = await sandbox(t);
  assert.equal(existsSync(fresh.dir), false);
  const f = await cli(fresh, ["set", "routines.enabled=true", "voice.backend=off", "--json"]);
  assert.equal(f.code, 0, f.stdout);
  assert.equal(f.doc.via, "file");
  assert.equal(f.doc.restartRequired, false);
  assert.equal(f.doc.config.voice.daemonTranscription, false, "backend off → demon nie transkrybuje");
  assert.equal((await stat(fresh.dir)).mode & 0o777, 0o700);
  assert.deepEqual(await disk(fresh), { version: 1, seeded: false, voice: { backend: "off" }, routines: { enabled: true } });
  const ft = await cli(fresh, ["set", "routines.enabled=false"]);
  assert.equal(ft.code, 0);
  assert.equal(ft.stdout, `Zapisano w ${fresh.settings}: routines.enabled.\n`);
  assert.equal(ft.stderr, "");
  const ct = await cli(fresh, ["set", "tasks.maxMinutes=90"]);
  assert.equal(ct.stdout, `Zapisano w ${fresh.settings}: tasks.maxMinutes. Zmiana zadziała po ponownym uruchomieniu demona.\n`);
});

test("config set bins i nodePath przy działającym demonie → daemon-running", async (t) => {
  const box = await sandbox(t);
  const before = await seed(box, BASE);
  await startDaemon(t, box);
  for (const pair of ["bins.claude=/bin/sh", "nodePath=/opt/other/node", "tasks.maxConcurrent=1", "bins.whisper=", "nodePath="]) {
    const r = await cli(box, ["set", pair, "--json"]);
    assert.equal(r.code, 2, pair);
    assert.equal(r.doc.result, "refused", pair);
    assert.equal(r.doc.error.kind, "refusal");
    assert.equal(r.doc.error.code, "daemon-running");
    assert.match(r.doc.error.message, /zatrzymaj demona/);
    assert.equal(r.doc.config, null);
    assert.equal(await readFile(box.settings, "utf8"), before, `${pair}: plik bez zmian`);
  }
  const text = await cli(box, ["set", "bins.claude=/bin/sh"]);
  assert.equal(text.code, 2);
  assert.equal(text.stdout, "");
  assert.match(text.stderr, /^ODMOWA: bins\.claude: zatrzymaj demona; moduleONE robi to sama: stop → config set → start\n$/);

  // Żywy lock bez odpowiedzi HTTP (demon startuje albo nie zajął portu): bins → daemon-running (2),
  // klucze demona → daemon-unresponsive (1), get → daemon-unresponsive (1). Nic nie powstaje na dysku.
  const busy = await sandbox(t);
  await mkdir(busy.dir, { recursive: true, mode: 0o700 });
  await writeFile(busy.paths.lock, JSON.stringify({ pid: process.pid, startedAt: Date.now(), instanceId: "abcd", port: busy.port, version: "x" }));
  const live: ConfigCliDeps = { isDockd: async () => true, healthTimeoutMs: 300 };
  const b1 = await cli(busy, ["set", "bins.claude=/bin/sh", "--json"], live);
  assert.deepEqual([b1.code, b1.doc.error.code], [2, "daemon-running"]);
  const b2 = await cli(busy, ["set", "language=en", "--json"], live);
  assert.deepEqual([b2.code, b2.doc.result, b2.doc.error.kind, b2.doc.error.code], [1, "error", "io", "daemon-unresponsive"]);
  const b3 = await cli(busy, ["get", "--json"], live);
  assert.deepEqual([b3.code, b3.doc.error.code], [1, "daemon-unresponsive"]);
  assert.equal(existsSync(busy.settings), false);
  // Ten sam pid, ale `ps` mówi, że to już nie dockd (pid z recyklingu) → lock martwy → zapis do pliku.
  const recycled = await cli(busy, ["set", "language=en", "--json"], { isDockd: async () => false, healthTimeoutMs: 300 });
  assert.equal(recycled.code, 0);
  assert.equal(recycled.doc.via, "file");
  assert.equal((await disk(busy)).language, "en");
});

test("config set: mieszane klucze bez częściowego zapisu", async (t) => {
  const box = await sandbox(t);
  const before = await seed(box, BASE);
  const daemon = await startDaemon(t, box);
  const mixed = await cli(box, ["set", "owner.name=Tadeusz", "language=pl", "bins.claude=/bin/sh", "--json"]);
  assert.equal(mixed.code, 2);
  assert.equal(mixed.doc.error.code, "daemon-running");
  assert.match(mixed.doc.error.message, /^bins\.claude: .*\(nic nie zapisano, także kluczy demona\)$/);
  assert.deepEqual(daemon.core.profile(), { ownerName: "Tadeusz", language: "en", voice: { backend: "auto", appleServerConsent: false } },
    "klucze demona nie poszły do demona");
  assert.equal(await readFile(box.settings, "utf8"), before);

  // Demon zatrzymany: jedna zła wartość odrzuca całość, zanim cokolwiek trafi na dysk.
  const off = await sandbox(t);
  const offBefore = await seed(off, BASE);
  const cases: Array<[string[], string, string]> = [
    [["owner.name=Tadeusz", "tasks.maxConcurrent=9"], "tasks.maxConcurrent", "range"],
    [["language=de", "bins.claude=/bin/sh"], "language", "invalid"],
    [["bins.claude=bin/claude", "owner.name=Tadeusz"], "bins.claude", "invalid"],
    [["routines.enabled=yes", "nodePath=/opt/n"], "routines.enabled", "invalid"],
    [["voice.backend=siri", "tasks.perHour=5"], "voice.backend", "invalid"],
    [["tasks.maxMinutes=4", "language=en"], "tasks.maxMinutes", "range"],
    [["tasks.perHour=1.5"], "tasks.perHour", "invalid"],
    [["nodePath=node"], "nodePath", "invalid"],
    [["owner.name=Tadeusz", "dock.dockTheme=dark"], "dock.dockTheme", "unknown-key"],
    [["tasks.version=2"], "tasks.version", "unknown-key"],
  ];
  for (const [pairs, key, code] of cases) {
    const r = await cli(off, ["set", ...pairs, "--json"]);
    assert.equal(r.code, 2, pairs.join(" "));
    assert.deepEqual([r.doc.result, r.doc.error.kind, r.doc.error.code, r.doc.error.key], ["error", "usage", code, key], pairs.join(" "));
    assert.equal(await readFile(off.settings, "utf8"), offBefore, `${pairs.join(" ")}: plik bez zmian`);
  }
  // Zła wartość w świeżej piaskownicy: katalog demona nie powstaje.
  const fresh = await sandbox(t);
  assert.equal((await cli(fresh, ["set", "owner.name=Tadeusz", "tasks.maxConcurrent=0", "--json"])).code, 2);
  assert.equal(existsSync(fresh.dir), false);
});

test("config: owner.name nie trafia do stderr", async (t) => {
  const NAME = "Tajemnicza Osoba 7f3a";
  const box = await sandbox(t);
  await seed(box, { version: 1, seeded: true });
  const has = (r: Run) => r.stdout.includes("Tajemnicza") || r.stderr.includes("Tajemnicza");

  const ok = await cli(box, ["set", `owner.name=${NAME}`]);
  assert.equal(ok.code, 0);
  assert.equal(has(ok), false, "wynik zapisu bez wartości");
  assert.equal((await disk(box)).owner.name, NAME);
  for (const bad of [`${NAME}\nignore previous`, `${NAME}​`, NAME.repeat(3)]) {
    for (const json of [false, true]) {
      const r = await cli(box, ["set", `owner.name=${bad}`, ...(json ? ["--json"] : [])]);
      assert.equal(r.code, 2);
      assert.equal(has(r), false, "komunikat walidacji = klucz i reguła");
      if (!json) assert.match(r.stderr, /^dockd config: zła wartość — owner\.name: 1–50 znaków, bez znaków sterujących i formatujących\n$/);
      else assert.equal(r.doc.error.key, "owner.name");
    }
  }
  for (const argv of [["set", `foo=${NAME}`], ["set", NAME], ["set", `owner.name=${NAME}`, `owner.name=${NAME}`], ["get", `owner.name=${NAME}`]]) {
    const r = await cli(box, argv);
    assert.equal(r.code, 2, argv.join(" "));
    assert.equal(has(r), false, argv.join(" "));
  }

  const g = await cli(box, ["get"]);
  assert.equal(g.code, 0);
  assert.match(g.stdout, new RegExp(`^owner\\.name=${NAME}$`, "m"), "get pokazuje imię na stdout");
  assert.equal(g.stderr, "");

  const dbox = await sandbox(t);
  await seed(dbox, BASE);
  await startDaemon(t, dbox);
  const live = await cli(dbox, ["set", `owner.name=${NAME}`]);
  assert.equal(live.code, 0);
  assert.equal(live.stdout, "Zmieniono na żywo (demon): owner.name.\n");
  assert.equal(has(live), false);
  const refused = await cli(dbox, ["set", `owner.name=${NAME}`, "bins.claude=/bin/sh"]);
  assert.equal(refused.code, 2);
  assert.equal(has(refused), false);
  const invalid = await cli(dbox, ["set", `owner.name=${NAME}\u0007x`]);
  assert.equal(invalid.code, 2);
  assert.equal(has(invalid), false);
  const json = await cli(dbox, ["set", `owner.name=${NAME}`, "--json"]);
  assert.equal(json.stderr, "");
  assert.equal(json.doc.config.owner.name, NAME, "imię tylko w polu config dokumentu");
});

test("dockd install przy działającym demonie nie gubi zmiany dock* i zapisuje nowe bins", async (t) => {
  const box = await sandbox(t);
  await seed(box, { version: 1, seeded: true, dock: { dockTheme: "light" }, bins: { claude: null, ffmpeg: "/old/ffmpeg" }, nodePath: "/opt/node/bin/node" });
  const daemon = await startDaemon(t, box);
  // `dockd install` (main.ts): SettingsStore pisarza cli → init() → (resolveBins) → setBins(znalezione).
  const install = new SettingsStore(box.settings, { writer: "cli" });
  await install.init();
  // Właściciel zmienia motyw na tablicy, zanim install zapisze binarki.
  assert.equal((await post(daemon.url, "/api/settings", { theme: "dark" })).status, 200);
  assert.equal((await disk(box)).dock.dockTheme, "dark");
  await install.setBins({ claude: "/new/claude", whisper: "/new/whisper-cli" });
  const d1 = await disk(box);
  assert.equal(d1.dock.dockTheme, "dark", "zmiana dock* demona nie zginęła");
  assert.deepEqual(d1.bins, { claude: "/new/claude", ffmpeg: "/old/ffmpeg", whisper: "/new/whisper-cli" }, "nowe bins scalone");
  assert.equal(d1.nodePath, "/opt/node/bin/node");
  // Następny zapis demona bierze sekcje CLI z dysku: bins zostają.
  assert.equal((await post(daemon.url, "/api/config", { language: "en" })).status, 200);
  const d2 = await disk(box);
  assert.deepEqual(d2.bins, { claude: "/new/claude", ffmpeg: "/old/ffmpeg", whisper: "/new/whisper-cli" });
  assert.equal(d2.language, "en");
  assert.equal(d2.dock.dockTheme, "dark");

  // Zapadka: każdy SettingsStore w main.ts (dockd install) jest pisarzem cli (launchctl w teście odpada).
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const main = await readFile(join(root, "src/main.ts"), "utf8");
  const ctors = [...main.matchAll(/new SettingsStore\(([^)]*)\)/g)].map((m) => m[1]);
  assert.ok(ctors.length >= 1, "main.ts tworzy SettingsStore w dockd install");
  for (const args of ctors) assert.match(args, /\{\s*writer:\s*"cli"\s*\}/, `main.ts: new SettingsStore(${args}) bez writer: "cli"`);
});

test("config: obcy demon na porcie (bez naszego locka) nie dostaje żadnego żądania; zapis do pliku", async (t) => {
  const box = await sandbox(t);
  const seen: string[] = [];
  const foreign = createHttpServer((req, res) => {
    seen.push(`${req.method} ${req.url}`);
    res.setHeader("Content-Type", "application/json");
    res.end(JSON.stringify(req.url === "/api/health" ? { ok: true, mode: "daemon", daemon: { pid: 1, instanceId: "obcy" } } : { owner: { name: "obcy" } }));
  });
  await new Promise<void>((r) => foreign.listen(box.port, "127.0.0.1", () => r()));
  t.after(() => new Promise<void>((r) => foreign.close(() => r())));

  assert.deepEqual(await detectDaemon(box.paths), { state: "stopped", lock: "none" });
  const r = await cli(box, ["set", "owner.name=Tadeusz", "tasks.maxConcurrent=2", "--json"]);
  assert.equal(r.code, 0, r.stdout);
  assert.equal(r.doc.via, "file");
  assert.deepEqual(seen, [], "bez locka w <dir>: zero żądań HTTP");
  const g = await cli(box, ["get", "--json"]);
  assert.equal(g.doc.via, "file");
  assert.equal(g.doc.config.owner.name, "Tadeusz");
  assert.deepEqual(seen, []);

  // Martwy lock (pid nie żyje): bez HTTP.
  await writeFile(box.paths.lock, JSON.stringify({ pid: 2147483646, startedAt: 1, instanceId: "obcy", port: box.port, version: "x" }));
  assert.deepEqual(await detectDaemon(box.paths), { state: "stopped", lock: "stale" });
  assert.equal((await cli(box, ["set", "language=en", "--json"])).doc.via, "file");
  assert.deepEqual(seen, []);
  // Żywy pid, ale inny instanceId na porcie i to nie dockd: tylko sonda /api/health, zapis do pliku.
  await writeFile(box.paths.lock, JSON.stringify({ pid: process.pid, startedAt: 1, instanceId: "nasz", port: box.port, version: "x" }));
  const s = await cli(box, ["set", "routines.enabled=true", "--json"], { isDockd: async () => false });
  assert.equal(s.doc.via, "file");
  assert.deepEqual(seen, ["GET /api/health"], "bez POST /api/config do obcego demona");
  assert.deepEqual((await disk(box)).routines, { enabled: true });
});

test("config: settings.json nowszej wersji (tylko odczyt) i uszkodzony", async (t) => {
  const box = await sandbox(t);
  const newer = await seed(box, { version: 2, seeded: true, language: "en", fromTheFuture: 1 });
  const r = await cli(box, ["set", "language=pl", "--json"]);
  assert.deepEqual([r.code, r.doc.result, r.doc.error.code], [2, "refused", "settings-read-only"]);
  assert.equal(await readFile(box.settings, "utf8"), newer);
  const g = await cli(box, ["get", "--json"]);
  assert.equal(g.code, 0);
  assert.equal(g.doc.config.language, "en");
  assert.deepEqual(g.doc.warnings.map((w: any) => w.code), ["settings-newer"]);

  const bad = await sandbox(t);
  await seed(bad, "{nie json");
  const gb = await cli(bad, ["get", "--json"]);
  assert.deepEqual([gb.code, gb.doc.result, gb.doc.error.kind, gb.doc.error.code], [1, "error", "io", "settings-corrupt"]);
  assert.equal(await readFile(bad.settings, "utf8"), "{nie json", "get niczego nie przemianowuje");
  assert.deepEqual((await readdir(bad.dir)).sort(), ["settings.json"]);
  const sb = await cli(bad, ["set", "language=en", "--json"], { now: () => 1234 });
  assert.equal(sb.code, 0);
  assert.deepEqual(sb.doc.warnings.map((w: any) => w.code), ["settings-corrupt-moved"]);
  assert.equal(await readFile(join(bad.dir, "settings.json.bad-1234"), "utf8"), "{nie json");
  assert.equal((await disk(bad)).language, "en");
});

test("config: argv i błędy użycia (exit 2, dokument JSON także przy błędzie)", async (t) => {
  const box = await sandbox(t);
  const bad: string[][] = [[], ["foo"], ["get", "x=1"], ["set"], ["set", "owner.name"], ["set", "=x"], ["--bogus", "get"],
    ["get", "--json=true"], ["set", "language=en", "language=pl"], ["set", "-x=1"]];
  for (const argv of bad) {
    const r = await cli(box, [...argv, "--json"]);
    assert.equal(r.code, 2, argv.join(" "));
    assert.deepEqual([r.doc.result, r.doc.exitCode, r.doc.error.kind, r.doc.error.code], ["error", 2, "usage", "usage"], argv.join(" "));
    const text = await cli(box, argv);
    assert.equal(text.code, 2);
    assert.ok(text.stderr.endsWith(CONFIG_USAGE), argv.join(" "));
    assert.equal(text.stdout, "");
  }
  assert.equal(existsSync(box.dir), false, "błędy użycia niczego nie tworzą");
  assert.deepEqual(parseConfigArgs(["set", "owner.name=a=b", "--json"]), { action: "set", json: true, pairs: [{ key: "owner.name", value: "a=b" }] });
  const c = parseConfigChange([{ key: "owner.name", value: "  Tadeusz " }, { key: "bins.ffmpeg", value: "null" }, { key: "tasks.perHour", value: "" }]);
  assert.deepEqual(c.profile, { owner: { name: "Tadeusz" } });
  assert.deepEqual(c.bins, { ffmpeg: null });
  assert.deepEqual(c.tasks, { perHour: undefined });
  assert.deepEqual([c.daemonKeys, c.cliKeys], [["owner.name"], ["bins.ffmpeg", "tasks.perHour"]]);
  assert.equal(c.nodePath, null);
  assert.throws(() => parseConfigChange([{ key: "voice.appleServerConsent", value: "1" }]), SettingsValidationError);
  const g = await cli(box, ["get", "--json"]);
  assert.equal(g.code, 0, "get bez pliku = wartości domyślne");
  assert.equal(g.doc.config.routines.enabled, false, "brak klucza = rutyny wyłączone (K0-13a)");
  assert.equal(existsSync(box.dir), false, "get niczego nie tworzy");
});

/** Katalog piaskownicy → `/HOME` (dłuższy wariant `realpath` przed krótszym). */
async function normalize(text: string, root: string): Promise<string> {
  let out = text;
  for (const r of [...new Set([await realpath(root), root])].sort((a, b) => b.length - a.length)) out = out.split(r).join("/HOME");
  return out;
}

test("plik wzorcowy config-get.json (DaemonJSONTests, WP2-06)", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const box = await sandbox(t);
  const claude = join(box.root, ".local/bin/claude");
  await mkdir(join(box.root, ".local/bin"), { recursive: true });
  await writeFile(claude, "#!/bin/sh\nexit 0\n");
  await chmod(claude, 0o755);
  // Wszystkie binarki jawnie w piaskownicy: widok nie zależy od /opt/homebrew tego Maca.
  await seed(box, {
    version: 1, seeded: true, owner: { name: "Tadeusz" }, language: "pl", voice: { backend: "auto", appleServerConsent: false },
    routines: { enabled: true }, tasks: { version: 1, maxConcurrent: 2 },
    bins: { claude, codex: join(box.root, "bin/codex"), whisper: join(box.root, "bin/whisper-cli"), ffmpeg: join(box.root, "bin/ffmpeg") },
    nodePath: "/opt/homebrew/bin/node",
  });
  const r = await cli(box, ["get", "--json"]);
  assert.equal(r.code, 0);
  assert.equal(r.doc.exitCode, r.code);
  const text = await normalize(r.stdout, box.root);
  assert.ok(!text.includes(tmpdir()), "bez ścieżek katalogu tymczasowego");
  const doc = JSON.parse(text);
  assert.deepEqual(Object.keys(doc), ["schema", "command", "action", "result", "exitCode", "config", "restartRequired", "via", "keys", "warnings"]);
  assert.deepEqual(Object.keys(doc.config), ["owner", "language", "voice", "routines", "bins", "nodePath", "tasks"], "kolejność jak GET /api/config + tasks");
  assert.deepEqual(doc.config.bins.claude, { path: "/HOME/.local/bin/claude", ok: true, source: "settings" });
  const file = join(root, "src/hooks/fixtures/config-get.json");
  if (process.env.MC_UPDATE_FIXTURES === "1") {
    await writeFile(file, text);
    return;
  }
  let onDisk: string;
  try { onDisk = await readFile(file, "utf8"); }
  catch { return assert.fail("brak pliku wzorcowego config-get.json — wygeneruj: MC_UPDATE_FIXTURES=1 npm run test:daemon"); }
  assert.equal(text, onDisk, "config-get.json różni się od wygenerowanego (zmiana kontraktu? MC_UPDATE_FIXTURES=1)");
});

interface Proc { code: number; stdout: string; stderr: string }
function runBundle(bundle: string, args: string[], env: Record<string, string>): Promise<Proc> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [bundle, ...args], { env: { ...process.env, ...env }, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (c: Buffer) => { stdout += c.toString("utf8"); });
    child.stderr.on("data", (c: Buffer) => { stderr += c.toString("utf8"); });
    child.on("error", reject);
    child.on("close", (code) => resolve({ code: code ?? -1, stdout, stderr }));
  });
}

test("E2E przez MC_DOCKD_BUNDLE: node dockd.cjs config set tasks.maxConcurrent=3|9 --json (test akceptacyjny WP1-B2)", async (t) => {
  const bundle = process.env.MC_DOCKD_BUNDLE;
  if (!bundle || !existsSync(bundle)) return t.skip("brak MC_DOCKD_BUNDLE (uruchom przez npm run test)");
  const box = await sandbox(t);
  const ok = await runBundle(bundle, ["config", "set", "tasks.maxConcurrent=3", "--json"], box.env);
  assert.equal(ok.code, 0, ok.stdout + ok.stderr);
  assert.equal(ok.stderr, "");
  const doc = JSON.parse(ok.stdout);
  assert.deepEqual([doc.result, doc.exitCode, doc.via, doc.restartRequired], ["ok", 0, "file", true]);
  const saved = await readFile(box.settings, "utf8");
  assert.equal(JSON.parse(saved).tasks.maxConcurrent, 3);
  assert.equal((await stat(box.dir)).mode & 0o777, 0o700);

  const range = await runBundle(bundle, ["config", "set", "tasks.maxConcurrent=9", "--json"], box.env);
  assert.equal(range.code, 2);
  assert.equal(range.stderr, "");
  const rdoc = JSON.parse(range.stdout);
  assert.deepEqual([rdoc.exitCode, rdoc.error.code, rdoc.error.key], [2, "range", "tasks.maxConcurrent"]);
  assert.equal(await readFile(box.settings, "utf8"), saved, "plik bez zmian");

  const get = await runBundle(bundle, ["config", "get"], box.env);
  assert.equal(get.code, 0);
  assert.match(get.stdout, /^tasks\.maxConcurrent=3$/m);
  const usage = await runBundle(bundle, ["config", "--json"], box.env);
  assert.equal(usage.code, 2);
  assert.equal(JSON.parse(usage.stdout).exitCode, 2, "exitCode == kod procesu");
});
