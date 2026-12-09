/** WP1-B3 (spec D5 §8.4, K0-14, K0-13a, K0-08a): GET/POST /api/config za peer guardem fail-closed,
 *  `deps.profile()` i `deps.config` z daemon.ts, widok binarek, `dockdSHA256` w /api/health.
 *  Atrapy guarda (PeerGuard.fixed) — żadnego prawdziwego lsof poza testem na bundlu (trasa bez guarda). */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startDockServer, type DockConfigView, type DockServerHooks } from "./dock-server";
import { PeerGuard, type PeerInfo } from "./peer-guard";
import { VOICE_DEFAULT_FFMPEG, VOICE_DEFAULT_WHISPER } from "./commander-voice";
import { DockSessionRegistry } from "./dock-sessions";
import { DockCore, type DockCoreDeps } from "../dock-core";
import { buildDaemonCoreDeps, configBins, dockdBundleSha256 } from "../daemon";
import { HostRegistry } from "../hosts";
import { resolveDockPaths } from "../paths";
import { ProcTable } from "../proc-table";
import { SessionStore } from "../session-store";
import { defaultDockProfile, SettingsStore, SettingsValidationError, type ProfilePatch } from "../settings-store";
import { FakeHost } from "../testing/fake-host";

const VIEW: DockConfigView = {
  owner: { name: "Tadeusz" },
  language: "pl",
  voice: { backend: "auto", appleServerConsent: false, daemonTranscription: false },
  routines: { enabled: false },
  bins: {
    claude: { path: null, ok: false, source: "settings" },
    codex: { path: null, ok: false, source: "default" },
    whisper: { path: VOICE_DEFAULT_WHISPER, ok: false, source: "default" },
    ffmpeg: { path: VOICE_DEFAULT_FFMPEG, ok: false, source: "default" },
  },
  nodePath: null,
};

function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra,
  };
}

type Call = (method: "GET" | "POST", body?: unknown, headers?: Record<string, string>) => Promise<Response>;

async function serve(t: { after(fn: () => void): void }, h: DockServerHooks, guard: PeerGuard): Promise<Call> {
  const server = await startDockServer(0, h, { peerGuard: guard });
  t.after(() => server.close());
  return (method, body, headers = { "X-MC-Dock": "1" }) => fetch(`http://127.0.0.1:${server.port}/api/config`, {
    method,
    headers: { ...(body !== undefined ? { "Content-Type": "application/json" } : {}), ...headers },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  });
}

/** Guard, który liczy identyfikacje (czy trasa w ogóle pyta o klienta). */
function countingGuard(peer: PeerInfo): { guard: PeerGuard; calls: () => number } {
  let n = 0;
  return { guard: new PeerGuard({ identify: async () => { n++; return { ...peer }; } }), calls: () => n };
}

const AGENT: PeerInfo = { pid: 514, kind: "agent", agent: "claude", agentSid: null };
const HUMAN: PeerInfo = { pid: 4242, kind: "human" };

test("/api/config: bez X-MC-Dock → 403 (GET i POST); tryb embedded (bez getConfig/setConfig) → 501", async (t) => {
  const { guard, calls } = countingGuard(HUMAN);
  const call = await serve(t, hooks(), guard);
  assert.equal((await call("GET", undefined, {})).status, 403);
  assert.equal((await call("POST", { language: "en" }, {})).status, 403);
  assert.equal(calls(), 0, "bez nagłówka nikt nie pyta lsof");
  const g = await call("GET");
  assert.equal(g.status, 501);
  assert.deepEqual(await g.json(), { ok: false, error: "config unavailable" });
  assert.equal(calls(), 0, "GET w embedded: 501 przed guardem");
  const p = await call("POST", { language: "en" });
  assert.equal(p.status, 501);
  assert.deepEqual(await p.json(), { ok: false, error: "config unavailable" });
});

test("GET /api/config: człowiek → widok (voice.appleServerConsent, bins tylko do odczytu); agent i unknown → 403", async (t) => {
  const human = await serve(t, hooks({ getConfig: () => VIEW }), PeerGuard.fixed(HUMAN));
  const r = await human("GET");
  assert.equal(r.status, 200);
  const body = await r.json();
  assert.deepEqual(body, VIEW);
  assert.equal(body.voice.appleServerConsent, false);
  assert.equal(body.voice.daemonTranscription, false);
  assert.deepEqual(Object.keys(body.bins).sort(), ["claude", "codex", "ffmpeg", "whisper"]);

  let reads = 0;
  const agent = await serve(t, hooks({ getConfig: () => { reads++; return VIEW; } }), PeerGuard.fixed(AGENT));
  const a = await agent("GET");
  assert.equal(a.status, 403);
  assert.deepEqual(await a.json(), { ok: false, error: "agent-caller" });
  // Fail-closed także przy awarii lsof (inaczej niż /api/respond).
  for (const reason of ["lsof-error", "timeout", "no-chain"] as const) {
    const unknown = await serve(t, hooks({ getConfig: () => { reads++; return VIEW; } }), PeerGuard.fixed({ pid: null, kind: "unknown", reason }));
    const u = await unknown("GET");
    assert.equal(u.status, 403, reason);
    assert.deepEqual(await u.json(), { ok: false, error: "peer-unknown" });
  }
  assert.equal(reads, 0, "odmowa = brak odczytu profilu");
});

test("POST /api/config: bins, nodePath, tasks i nieznane klucze → 400 bez zapisu; zła wartość → 400 z regułą, bez wartości", async (t) => {
  const seen: ProfilePatch[] = [];
  const call = await serve(t, hooks({ getConfig: () => VIEW, setConfig: async (p) => { seen.push(p); return VIEW; } }), PeerGuard.fixed(HUMAN));
  for (const [body, key] of [
    [{ bins: { claude: "/bin/sh" } }, "bins"],
    [{ nodePath: "/opt/node" }, "nodePath"],
    [{ tasks: { maxConcurrent: 3 } }, "tasks"],
    [{ language: "en", bins: {} }, "bins"],
  ] as const) {
    const r = await call("POST", body);
    assert.equal(r.status, 400, JSON.stringify(body));
    const j = await r.json();
    assert.deepEqual([j.ok, j.code, j.key], [false, "cli-only", key]);
    assert.match(j.error, /dockd config set przy zatrzymanym demonie/);
  }
  const secret = "Tajne-Imie-" + "x".repeat(45);
  for (const [body, key, code] of [
    [{ hacker: 1 }, "hacker", "unknown-key"],
    [{ owner: { name: secret } }, "owner.name", "invalid"],
    [{ owner: { name: "Mie\nczys" } }, "owner.name", "invalid"],
    [{ owner: {} }, "owner.name", "invalid"],
    [{ owner: { name: "Tadeusz", nick: "o" } }, "owner.nick", "unknown-key"],
    [{ language: "de" }, "language", "invalid"],
    [{ voice: { backend: "siri" } }, "voice.backend", "invalid"],
    [{ voice: { appleServerConsent: "yes" } }, "voice.appleServerConsent", "invalid"],
    [{ voice: { model: "large" } }, "voice.model", "unknown-key"],
    [{ routines: { enabled: 1 } }, "routines.enabled", "invalid"],
    [{ routines: true }, "routines", "invalid"],
  ] as const) {
    const r = await call("POST", body);
    assert.equal(r.status, 400, JSON.stringify(body));
    const text = await r.text();
    assert.ok(!text.includes("Tajne-Imie") && !text.includes("Mie\\nczys"), "odpowiedź podaje regułę, nie wartość");
    const j = JSON.parse(text);
    assert.deepEqual([j.ok, j.key, j.code], [false, key, code], JSON.stringify(body));
  }
  assert.equal((await call("POST", [1, 2])).status, 400, "tablica zamiast obiektu");
  assert.deepEqual(seen, [], "żadna zła łatka nie dotarła do zapisu");
});

test("POST /api/config: agent → 403 agent-caller, unknown (także lsof-error) → 403 peer-unknown; nic nie zapisane", async (t) => {
  let writes = 0;
  const h = () => hooks({ getConfig: () => VIEW, setConfig: async () => { writes++; return VIEW; } });
  const agent = await serve(t, h(), PeerGuard.fixed(AGENT));
  const a = await agent("POST", { owner: { name: "Agent" } });
  assert.equal(a.status, 403);
  assert.deepEqual(await a.json(), { ok: false, error: "agent-caller" });
  for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) {
    const unknown = await serve(t, h(), PeerGuard.fixed({ pid: null, kind: "unknown", reason }));
    const u = await unknown("POST", { language: "en" });
    assert.equal(u.status, 403, reason);
    assert.deepEqual(await u.json(), { ok: false, error: "peer-unknown" });
  }
  assert.equal(writes, 0);
});

test("POST /api/config: człowiek → setConfig dostaje znormalizowaną łatkę i peer; 200 z widokiem; błąd walidacji zapisu → 400", async (t) => {
  const seen: [ProfilePatch, PeerInfo | null][] = [];
  let fail = false;
  const call = await serve(t, hooks({
    getConfig: () => VIEW,
    setConfig: async (p, peer) => {
      if (fail) throw new SettingsValidationError("owner.name", "invalid", "reguła");
      seen.push([p, peer]);
      return { ...VIEW, language: "en" };
    },
  }), PeerGuard.fixed(HUMAN));
  const r = await call("POST", { owner: { name: "  Tadeusz  " }, language: "en", voice: { backend: "whisper", appleServerConsent: true }, routines: { enabled: true } });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).language, "en");
  assert.deepEqual(seen, [[
    { owner: { name: "Tadeusz" }, language: "en", voice: { backend: "whisper", appleServerConsent: true }, routines: { enabled: true } },
    HUMAN,
  ]]);
  assert.equal((await call("POST", {})).status, 200, "pusta łatka = odczyt");
  fail = true;
  const bad = await call("POST", { owner: { name: null } });
  assert.equal(bad.status, 400);
  assert.deepEqual(await bad.json(), { ok: false, error: "owner.name: reguła", key: "owner.name", code: "invalid" });
});

// ── DockCore + deps demona ─────────────────────────────────────────────────────

/** Wolny port: listen(0), nigdy port właściciela 47823 (K0-37a). DockCore.start() zamienia 0 na
 *  DOCK_DEFAULT_PORT, więc rdzeń zawsze dostaje jawny port. */
async function freePort(): Promise<number> {
  for (;;) {
    const s = createServer();
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", () => r()));
    const port = (s.address() as { port: number }).port;
    await new Promise<void>((r) => s.close(() => r()));
    if (port !== 47823) return port;
  }
}

const fakeFeed = () => ({ list: () => [], transcript: () => null, start: () => undefined, stop: () => undefined, ok: false, lastSuccessAt: 0 });
const fakeConnection = () => ({ start: () => undefined, stop: () => undefined, snapshot: () => ({ online: null, target: "", checkedAt: 0, outages: [], stalled: [] }) });

/** Rdzeń bez efektów ubocznych (bez osascript, banerów, `claude`, sieci, odczytu ~/.claude). */
function quietDeps(port: number, extra: Partial<DockCoreDeps>): DockCoreDeps {
  return {
    host: new FakeHost([]), persistence: { load: async () => ({}), save: async () => undefined }, judgeCacheFile: null,
    port, startServer: startDockServer, serverOptions: { peerGuard: PeerGuard.fixed(HUMAN), syncIntervalMs: 60_000 },
    claudeAgents: fakeFeed(), procTable: new ProcTable({ run: async () => "" }), sessions: new SessionStore(),
    workflows: { runsFor: () => [] }, connection: fakeConnection(), claudeBin: null, commanderFactory: () => null,
    ownerIdle: async () => null, notifier: null, terminalApp: null, auditDir: null,
    ...extra,
  };
}

test("DockCore w trybie embedded: profile() = domyślny, /api/config → 501", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-embedded-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const core = new DockCore(quietDeps(await freePort(), { registry: new DockSessionRegistry({ file: join(dir, "sessions.json") }) }));
  assert.deepEqual(core.profile(), defaultDockProfile());
  assert.equal(core.getConfig, undefined);
  assert.equal(core.setConfig, undefined);
  assert.equal(await core.start(), true);
  t.after(() => core.stop());
  const url = `http://127.0.0.1:${core.port}/api/config`;
  assert.equal((await fetch(url, { headers: { "X-MC-Dock": "1" } })).status, 501);
  assert.equal((await fetch(url, { method: "POST", headers: { "X-MC-Dock": "1", "Content-Type": "application/json" }, body: "{}" })).status, 501);
});

test("demon: buildDaemonCoreDeps → profile() i config; POST /api/config zmienia profil na żywo i plik, sekcje CLI zostają", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-config-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const file = join(dir, "settings.json");
  await writeFile(file, JSON.stringify({
    version: 1, seeded: true, dock: { dockTheme: "light" }, owner: { name: "Tadeusz" },
    bins: { claude: null, whisper: "/nonexistent/whisper-cli" }, nodePath: "/opt/node/bin/node",
    tasks: { version: 1, maxConcurrent: 2 }, future: { kept: true },
  }));
  const logs: string[] = [];
  const log = (event: string, fields?: Record<string, unknown>) => { logs.push(`${event} ${JSON.stringify(fields ?? {})}`); };
  const paths = resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47902" }, home: dir });
  const store = new SettingsStore(paths.settings, { log });
  await store.init();
  const prevNotify = process.env.MC_DOCK_NOTIFY;
  process.env.MC_DOCK_NOTIFY = "0";
  const d = buildDaemonCoreDeps({ paths, store, table: new ProcTable({ run: async () => "" }), registry: new HostRegistry(), log });
  if (prevNotify === undefined) delete process.env.MC_DOCK_NOTIFY; else process.env.MC_DOCK_NOTIFY = prevNotify;
  t.after(() => d.registry?.stop());

  assert.deepEqual(d.profile(), { ownerName: "Tadeusz", language: "en", voice: { backend: "auto", appleServerConsent: false } });
  const state = await d.config.get();
  assert.deepEqual(state.bins.claude, { path: null, ok: false, source: "settings" }, "bins.claude:null = jawnie wyłączony");
  assert.deepEqual(state.bins.whisper, { path: "/nonexistent/whisper-cli", ok: false, source: "settings" });
  assert.deepEqual([state.bins.ffmpeg.path, state.bins.ffmpeg.source], [VOICE_DEFAULT_FFMPEG, "default"]);
  assert.equal(state.bins.codex.source, "default");
  assert.equal(state.nodePath, "/opt/node/bin/node");

  const core = new DockCore(quietDeps(await freePort(), { registry: d.registry, profile: d.profile, config: d.config, log }));
  assert.equal(typeof core.getConfig, "function");
  assert.equal(await core.start(), true);
  t.after(() => core.stop());
  const url = `http://127.0.0.1:${core.port}/api/config`;
  const post = (body: unknown) => fetch(url, { method: "POST", headers: { "X-MC-Dock": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });

  const r = await post({ owner: { name: "  Tadeusz  " }, language: "pl", voice: { appleServerConsent: true }, routines: { enabled: true } });
  assert.equal(r.status, 200);
  const view = await r.json();
  assert.equal(view.owner.name, "Tadeusz");
  assert.equal(view.language, "pl");
  assert.deepEqual(view.voice, { backend: "auto", appleServerConsent: true, daemonTranscription: false });
  assert.deepEqual(view.routines, { enabled: true });
  assert.deepEqual(view.bins.claude, { path: null, ok: false, source: "settings" });
  // Na żywo: ten sam getter dla commandera, zadań i rutyn — bez restartu.
  const live = { ownerName: "Tadeusz", language: "pl", voice: { backend: "auto", appleServerConsent: true } };
  assert.deepEqual(core.profile(), live);
  assert.deepEqual(d.profile(), live);
  const g = await fetch(url, { headers: { "X-MC-Dock": "1" } });
  assert.equal(g.status, 200);
  assert.deepEqual(await g.json(), view);

  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.deepEqual(disk.owner, { name: "Tadeusz" });
  assert.equal(disk.language, "pl");
  assert.deepEqual(disk.voice, { appleServerConsent: true });
  assert.deepEqual(disk.routines, { enabled: true });
  assert.deepEqual(disk.bins, { claude: null, whisper: "/nonexistent/whisper-cli" }, "sekcja CLI bez zmian");
  assert.equal(disk.nodePath, "/opt/node/bin/node");
  assert.deepEqual(disk.tasks, { version: 1, maxConcurrent: 2 });
  assert.deepEqual(disk.future, { kept: true }, "nieznany klucz najwyższego poziomu zostaje");
  assert.deepEqual(disk.dock, { dockTheme: "light" });

  const before = await readFile(file, "utf8");
  const empty = await post({});
  assert.equal(empty.status, 200, "pusta łatka = odczyt");
  assert.deepEqual(await empty.json(), view);
  assert.equal(await readFile(file, "utf8"), before, "pusta łatka nie zapisuje pliku");
  assert.equal((await post({ bins: { claude: "/bin/sh" } })).status, 400);
  assert.deepEqual(JSON.parse(await readFile(file, "utf8")).bins, { claude: null, whisper: "/nonexistent/whisper-cli" });
  const cleared = await post({ owner: { name: null } });
  assert.equal(cleared.status, 200);
  assert.equal((await cleared.json()).owner.name, null);
  assert.equal(core.profile().ownerName, null);
  assert.equal(JSON.parse(await readFile(file, "utf8")).owner, undefined, "null = klucz usunięty");

  const sets = logs.filter((l) => l.startsWith("config.set "));
  assert.deepEqual(sets, ['config.set {"keys":"language,owner,routines,voice","peer":"human"}', 'config.set {"keys":"owner","peer":"human"}']);
  assert.ok(!logs.some((l) => l.includes("Tadeusz")), "imię nie trafia do logu");
});

test("configBins: źródła settings/default, null claude = wyłączony, codex z PATH plista, bez spawnu", async (t) => {
  const home = await mkdtemp(join(tmpdir(), "mc-bins-"));
  t.after(() => rm(home, { recursive: true, force: true }));
  await mkdir(join(home, ".local", "bin"), { recursive: true });
  const exe = async (p: string) => { await writeFile(p, "#!/bin/sh\nexit 0\n"); await chmod(p, 0o755); return p; };
  const codex = await exe(join(home, ".local", "bin", "codex"));
  const claude = await exe(join(home, "claude"));
  const plain = join(home, "not-exec");
  await writeFile(plain, "x");
  const a = await configBins({}, claude, home);
  assert.deepEqual(a.claude, { path: claude, ok: true, source: "default" });
  assert.deepEqual(a.codex, { path: codex, ok: true, source: "default" }, "pierwszy katalog PATH plista: ~/.local/bin");
  assert.deepEqual([a.whisper.path, a.whisper.source], [VOICE_DEFAULT_WHISPER, "default"]);
  const b = await configBins({ claude: plain, codex: claude, whisper: null, ffmpeg: claude }, null, home);
  assert.deepEqual(b.claude, { path: plain, ok: false, source: "settings" }, "plik bez prawa wykonania");
  assert.deepEqual(b.codex, { path: claude, ok: true, source: "settings" });
  assert.deepEqual([b.whisper.path, b.whisper.source], [VOICE_DEFAULT_WHISPER, "default"], "null whisper = ścieżka domyślna (jak CommanderVoice)");
  assert.deepEqual(b.ffmpeg, { path: claude, ok: true, source: "settings" });
  assert.deepEqual((await configBins({ claude: null }, "/should/not/matter", home)).claude, { path: null, ok: false, source: "settings" });
  assert.deepEqual((await configBins({}, null, home)).claude, { path: null, ok: false, source: "default" });
});

test("dockdBundleSha256: tylko plik dockd.cjs; brak pliku albo inna nazwa → null", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-sha-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await writeFile(join(dir, "dockd.cjs"), "abc");
  await writeFile(join(dir, "other.cjs"), "abc");
  assert.equal(await dockdBundleSha256(join(dir, "dockd.cjs")), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  assert.equal(await dockdBundleSha256(join(dir, "other.cjs")), null);
  assert.equal(await dockdBundleSha256(join(dir, "missing", "dockd.cjs")), null);
  assert.equal(await dockdBundleSha256(undefined), null);
});

// ── bundel: /api/health.daemon (K0-08a) ───────────────────────────────────────

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;

test("bundel: /api/health.daemon niesie version i dockdSHA256 = SHA-256 pliku; /api/config bez nagłówka → 403", { skip: noBundle, timeout: 30_000 }, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-dockd-config-"));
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
  for (let i = 0; i < 200 && !health; i++) {
    try { const r = await fetch(`http://127.0.0.1:${port}/api/health`); if (r.ok) health = await r.json(); } catch {}
    if (!health) await new Promise((r) => setTimeout(r, 25));
  }
  assert.ok(health, "demon odpowiada na /api/health");
  const sha = createHash("sha256").update(await readFile(BUNDLE!)).digest("hex");
  assert.equal(health.mode, "daemon");
  assert.equal(health.daemon.dockdSHA256, sha);
  assert.match(health.daemon.version, /^\d+\.\d+\.\d+/);
  assert.equal((await fetch(`http://127.0.0.1:${port}/api/config`)).status, 403, "GET bez X-MC-Dock");
  child.kill("SIGTERM");
  assert.equal(await exited, 0);
});
