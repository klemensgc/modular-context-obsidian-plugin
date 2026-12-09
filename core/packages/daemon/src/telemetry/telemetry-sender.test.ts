/** Kolejka i nadawca telemetrii na lokalnej atrapie serwera (`127.0.0.1`, port 0).
 *  Żaden test nie łączy się z prawdziwym hostem; token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { execFile, execFileSync } from "node:child_process";
import { Socket } from "node:net";
import { randomBytes } from "node:crypto";
import { closeSync, constants, existsSync, mkdtempSync, openSync, readFileSync, readSync, statSync, writeFileSync, appendFileSync, mkdirSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { TelemetryControl } from "./control";
import { DailyLimits, SentReports } from "./daily";
import { ensureInstallId, readFileState, readInstallId, telemetryFiles, writeOff, type TelemetryFiles } from "./state";
import { TelemetryQueue, checkRow, DEFAULT_QUEUE_LIMITS } from "./queue";
import { TelemetrySender, senderAllowed, PURGE_REASONS, type SenderOptions } from "./sender";
import { EU_HOST, buildTelemetryConfig, parseTelemetryConfig, type TelemetryConfig } from "./config";
import { combine, compareVersions, NO_REMOTE, parseFlagsResponse, parseRemotePayload } from "./remote-config";
import { sealWith, TelemetrySeal } from "./seal";
import { SCHEMA, LISTS } from "./schema";
import { CTX, SCRUB_CTX } from "./testing/suite";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const KNOWN_FN = LISTS.functionNames.find((n) => n.length >= 6)!;
const DAY = 24 * 60 * 60 * 1000;

// ── Proces potomny do prób z potokiem nazwanym ───────────────────────────────
// Ten sam plik uruchomiony bez `--test` ze zmienną MO_TEL_FIFO_CHILD wykonuje jedną operację na katalogu
// telemetrii i kończy się, zanim zarejestruje jakikolwiek test. Zawieszone otwarcie = proces zabity po limicie.

if (process.env.MO_TEL_FIFO_CHILD) {
  const { op, dir } = JSON.parse(process.env.MO_TEL_FIFO_CHILD) as { op: string; dir: string };
  const q = new TelemetryQueue({ dir, seal: new TelemetrySeal(), scrub: SCRUB_CTX, poison: CTX });
  // Plik tymczasowy zapisu atomowego nosi PID procesu, więc potok pod jego nazwą zakłada sam proces potomny.
  if (op.endsWith("+tmp")) {
    for (const base of ["outbox.spool.jsonl", "limits.json", "k-sent.json", "state.json", "install-id"]) execFileSync("mkfifo", ["-m", "600", join(dir, `${base}.${process.pid}.tmp`)]);
  }
  let out: unknown = null;
  if (op.startsWith("append")) out = q.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 1 } });
  else if (op.startsWith("load")) out = q.load().length;
  else if (op.startsWith("daily")) {
    const d = new DailyLimits(dir), k = new SentReports(dir);
    d.load(); k.load();
    let saved = true;
    try { d.save(); k.save(); } catch { saved = false; }
    out = { saved };
  } else if (op.startsWith("state")) {
    const files: TelemetryFiles = { dir, state: join(dir, "state.json"), lock: join(dir, "disabled"), installId: join(dir, "install-id") };
    const before = { off: readFileState(files).off, id: readInstallId(files) };
    let saved = true;
    try { writeOff(files); ensureInstallId(files, true); } catch { saved = false; }
    out = { before, saved, offAfter: readFileState(files).off, idAfter: UUID_V4.test(readInstallId(files) ?? "") };
  }
  process.stdout.write(JSON.stringify(out));
  process.exit(0);
}

function inChild(op: string, dir: string, limitMs = 5000): Promise<{ killed: boolean; out: unknown }> {
  const env: NodeJS.ProcessEnv = { ...process.env, MO_TEL_FIFO_CHILD: JSON.stringify({ op, dir }) };
  delete env.NODE_TEST_CONTEXT;
  delete env.NODE_OPTIONS;
  return new Promise((ok) => {
    execFile(process.execPath, [__filename], { env, timeout: limitMs, killSignal: "SIGKILL", encoding: "utf8" }, (err, stdout) => {
      const killed = !!err && (err as { killed?: boolean }).killed === true;
      let out: unknown = null;
      try { out = JSON.parse(stdout); } catch {}
      ok({ killed, out });
    });
  });
}

const mkfifo = (path: string) => new Promise<void>((ok, bad) => execFile("mkfifo", ["-m", "600", path], (e) => (e ? bad(e) : ok())));

// ── Atrapa serwera ───────────────────────────────────────────────────────────

interface Req { method: string; url: string; body: string; json: any }
type Handler = (r: Req, res: ServerResponse) => void;

class Fake {
  server: Server;
  reqs: Req[] = [];
  connections = 0;
  handler: Handler = (_r, res) => { res.writeHead(200, { "content-type": "application/json" }); res.end("{}"); };
  flags: unknown = { flags: {} };
  /** Własna odpowiedź na `/flags` (domyślnie 200 z `flags`). */
  flagsHandler: Handler | null = null;
  url = "";
  constructor() {
    this.server = createServer((req: IncomingMessage, res) => {
      let body = "";
      req.on("data", (c) => { body += c; });
      req.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(body); } catch {}
        const r = { method: req.method ?? "", url: req.url ?? "", body, json };
        this.reqs.push(r);
        if (r.url.startsWith("/flags") && this.flagsHandler) { this.flagsHandler(r, res); return; }
        if (r.url.startsWith("/flags")) { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify(this.flags)); return; }
        this.handler(r, res);
      });
    });
    this.server.on("connection", () => { this.connections++; });
  }
  async listen(): Promise<this> {
    await new Promise<void>((ok) => this.server.listen(0, "127.0.0.1", ok));
    const a = this.server.address();
    this.url = `http://127.0.0.1:${typeof a === "object" && a ? a.port : 0}`;
    return this;
  }
  sends(): Req[] { return this.reqs.filter((r) => !r.url.startsWith("/flags")); }
  events(): any[] {
    return this.sends().flatMap((r) => (r.url === "/batch/" ? r.json.batch : [r.json]));
  }
  async close(): Promise<void> {
    this.server.closeAllConnections();
    await new Promise<void>((ok) => this.server.close(() => ok()));
  }
}

// ── Otoczenie ────────────────────────────────────────────────────────────────

interface Env {
  files: TelemetryFiles;
  control: TelemetryControl;
  queue: TelemetryQueue;
  sender: TelemetrySender;
  key: Buffer;
  clock: { t: number };
  fake: Fake;
  opts: SenderOptions;
}

function stateFrame(n: number, enabled: boolean) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown: true, noticeVersion: SCHEMA.notice_version };
}

async function setup(o: { on?: boolean | null; key?: boolean; transport?: "batch" | "single"; sender?: Partial<SenderOptions>; home?: string } = {}): Promise<Env> {
  const fake = await new Fake().listen();
  const home = o.home ?? mkdtempSync(join(tmpdir(), "mo-tel3-"));
  const files = telemetryFiles({ home });
  const control = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false });
  if (o.on !== null) control.acceptStateFrame(stateFrame(1, o.on !== false));
  const key = randomBytes(32);
  if (o.key !== false) control.acceptKeyFrame({ t: "telemetry.key", v: 1, key: key.toString("base64url") });
  const clock = { t: Date.parse("2026-03-04T10:00:00.000Z") };
  const queue = new TelemetryQueue({ dir: files.dir, seal: control.seal, now: () => clock.t, scrub: SCRUB_CTX, poison: CTX });
  const config: TelemetryConfig = { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: o.transport ?? "batch" };
  const opts: SenderOptions = {
    config, control, queue, dir: files.dir, allowLoopback: true, poison: CTX, now: () => clock.t, random: () => 0,
    common: () => ({ service_version: "1.0.0", channel: "stable", commit: "abc1234" }), serviceVersion: "1.0.0", ...o.sender,
  };
  const sender = TelemetrySender.create(opts)!;
  assert.ok(sender, "nadawca powstaje z tokenem i atrapą");
  return { files, control, queue, sender, key, clock, fake, opts };
}

const iso = (t: number) => new Date(t).toISOString();

function usage(env: Env, n: number, at = env.clock.t) {
  for (let i = 0; i < n; i++) {
    const r = env.queue.append({ src: "service", event: "service_started", timestamp: iso(at - i), properties: { supervised: true, after_crash: false, restarts_24h: i % 50 } });
    assert.deepEqual(r, { ok: true });
  }
}

function exceptionProps(fp = "0123456789abcdef") {
  return {
    origin: "route", error_class: "ENOENT", $exception_fingerprint: fp, handled: true, status: 500,
    $exception_list: [{ type: "TypeError", value: "route", mechanism: { handled: true, synthetic: false },
      stacktrace: { type: "raw", frames: [{ platform: "custom", lang: "javascript", function: KNOWN_FN, filename: "dockd.cjs", lineno: 10, colno: 2, in_app: true }] } }],
  };
}

function feedbackProps(code: string, extra: Record<string, unknown> = {}) {
  return { kind: "problem", message: "It crashed when I opened the board", has_diagnostics: false, feedback_code: code, entry: "settings", linked_install: false, ...extra };
}

function kRow(key: Buffer, code: string, at: number, extra: Record<string, unknown> = {}) {
  const properties = feedbackProps(code, extra);
  return { v: 1, src: "service", event: "feedback_submitted", timestamp: iso(at), properties, seal: sealWith(key, { event: "feedback_submitted", id: code, props: properties }) };
}

function appendK(env: Env, code: string, extra: Record<string, unknown> = {}) {
  const row = kRow(env.key, code, env.clock.t, extra);
  const r = env.queue.append({ src: "service", event: row.event, timestamp: row.timestamp, properties: row.properties, seal: row.seal });
  assert.deepEqual(r, { ok: true });
}

async function done(env: Env) {
  await env.sender.shutdown();
  await env.fake.close();
}

// ── Konfiguracja ─────────────────────────────────────────────────────────────

test("konfiguracja: host to stała chmury europejskiej, plik konfiguracji w repo niesie token projektu i nie pyta o flagi", () => {
  assert.equal(EU_HOST, "https://eu.i.posthog.com");
  const file = JSON.parse(readFileSync(join(root, "../../../telemetry/config.json"), "utf8"));
  assert.equal(file.host, EU_HOST, "telemetry/config.json powtarza stałą");
  assert.match(file.projectToken, /^phc_[A-Za-z0-9]{20,80}$/, "token projektu (publiczny, tylko do wysyłki)");
  assert.equal(file.controlFlag, "", "projekt nie ma flagi zdalnej konfiguracji: nadawca o nią nie pyta");
  assert.equal(file.pulseSurveyId, "");
  const built = buildTelemetryConfig();
  assert.equal(built.host, EU_HOST);
  assert.equal(built.token, file.projectToken, "konfiguracja budowy przyjmuje plik w całości (zła konfiguracja dałaby pusty token)");
  assert.equal(built.controlFlag, "");
  assert.equal(senderAllowed(built), true);
  assert.equal(senderAllowed({ ...built, token: "" }), false);
});

test("konfiguracja: obcy host jest odrzucany, atrapa tylko jawnie w testach", () => {
  const ok = (host: string, allowLoopback = false) => parseTelemetryConfig({ host, projectToken: TOKEN }, { allowLoopback }).ok;
  assert.equal(ok(EU_HOST), true);
  assert.equal(ok(`${EU_HOST}/`), true);
  for (const h of ["https://us.i.posthog.com", "http://eu.i.posthog.com", "https://eu.i.posthog.com.example.org", "https://example.com", "", "http://127.0.0.1:8000"]) {
    assert.equal(ok(h), false, h);
  }
  assert.equal(ok("http://127.0.0.1:8000", true), true);
  assert.equal(ok("http://localhost:8000", true), false);
  assert.equal(parseTelemetryConfig({ host: EU_HOST, projectToken: "phx_" + "a".repeat(30) }).ok, false, "klucz osobisty nie jest tokenem projektu");
  assert.equal(parseTelemetryConfig({ host: EU_HOST, projectToken: TOKEN, exceptionTransport: "stream" }).ok, false);
  const p = parseTelemetryConfig({ host: EU_HOST, projectToken: "" });
  assert.ok(p.ok && p.config.token === "" && p.config.exceptionTransport === "batch");
  assert.equal(senderAllowed({ host: "https://us.i.posthog.com", token: TOKEN, controlFlag: "x", exceptionTransport: "batch" }), false);
});

// ── Pusty token = zero połączeń ──────────────────────────────────────────────

test("PUSTY TOKEN = ZERO POŁĄCZEŃ: nadawca nie powstaje, gniazdo nasłuchujące nie widzi żadnego połączenia", async () => {
  const fake = await new Fake().listen();
  const origConnect = Socket.prototype.connect;
  const origFetch = globalThis.fetch;
  let connects = 0, fetches = 0;
  (Socket.prototype as any).connect = function (this: Socket, ...args: unknown[]) { connects++; return (origConnect as any).apply(this, args); };
  globalThis.fetch = ((...args: Parameters<typeof fetch>) => { fetches++; return origFetch(...args); }) as typeof fetch;
  try {
    const home = mkdtempSync(join(tmpdir(), "mo-tel3-"));
    const files = telemetryFiles({ home });
    // Bramka z tokenem pustym i z tokenem (drugi wariant: pusty token tylko w konfiguracji nadawcy).
    for (const controlToken of ["", TOKEN]) {
      const control = new TelemetryControl({ files, env: {}, token: controlToken, channel: "stable", sandbox: false });
      control.acceptStateFrame(stateFrame(1, true));
      const key = randomBytes(32);
      control.acceptKeyFrame({ t: "telemetry.key", v: 1, key: key.toString("base64url") });
      const queue = new TelemetryQueue({ dir: files.dir, seal: control.seal, scrub: SCRUB_CTX, poison: CTX });
      queue.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 0 } });
      const k = kRow(key, "MO-ABC234", Date.now());
      queue.append({ src: "service", event: k.event, timestamp: k.timestamp, properties: k.properties, seal: k.seal });
      for (const host of [fake.url, EU_HOST]) {
        for (const config of [{ host, token: "", controlFlag: "telemetry-control", exceptionTransport: "batch" as const }, { ...buildTelemetryConfig(), host, token: "" }]) {
          const s = TelemetrySender.create({ config, control, queue, dir: files.dir, allowLoopback: true, poison: CTX });
          assert.equal(s, null, "przy pustym tokenie nie ma obiektu nadawcy");
        }
      }
    }
    // Token w konfiguracji nadawcy, ale bramka z pustym tokenem: nadawca istnieje, a i tak nie łączy się nigdzie
    // (bez flag, bez paczek, nawet zgłoszenie czeka).
    const control = new TelemetryControl({ files, env: {}, token: "", channel: "stable", sandbox: false });
    control.acceptStateFrame(stateFrame(1, true));
    const queue = new TelemetryQueue({ dir: files.dir, seal: control.seal, scrub: SCRUB_CTX, poison: CTX });
    const s = TelemetrySender.create({ config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" }, control, queue, dir: files.dir, allowLoopback: true, poison: CTX })!;
    s.start();
    for (let i = 0; i < 25; i++) s.nudge();
    assert.equal(await s.flush(), "done");
    await s.shutdown();
    await new Promise((r) => setTimeout(r, 100));
    assert.equal(fake.connections, 0, "atrapa nie dostała żadnego połączenia");
    assert.equal(fake.reqs.length, 0);
    assert.equal(connects, 0, "żadne gniazdo nie łączyło się dokądkolwiek");
    assert.equal(fetches, 0);
    assert.equal(existsSync(files.installId), false, "identyfikator nie powstał");
  } finally {
    (Socket.prototype as any).connect = origConnect;
    globalThis.fetch = origFetch;
    await fake.close();
  }
});

// ── Paczki ───────────────────────────────────────────────────────────────────

test("paczki: do 50 zdarzeń, koperta ze stałymi właściwościami, identyfikator instalacji, kolejka pusta po wysyłce", async () => {
  const env = await setup();
  try {
    usage(env, 120);
    assert.equal(await env.sender.flush(), "done");
    const batches = env.fake.sends();
    assert.deepEqual(batches.map((b) => b.json.batch.length), [50, 50, 20]);
    for (const b of batches) {
      assert.equal(b.method, "POST");
      assert.equal(b.url, "/batch/");
      assert.equal(b.json.api_key, TOKEN);
      assert.deepEqual(Object.keys(b.json).sort(), ["api_key", "batch"]);
    }
    const id = readFileSync(env.files.installId, "utf8").trim();
    assert.match(id, UUID_V4);
    for (const e of env.fake.events()) {
      assert.deepEqual(Object.keys(e).sort(), ["distinct_id", "event", "properties", "timestamp"]);
      assert.equal(e.distinct_id, id);
      assert.equal(e.properties.$process_person_profile, false);
      assert.equal(e.properties.$geoip_disable, true);
      assert.equal(e.properties.schema_version, SCHEMA.schema_version);
      assert.equal(e.properties.component, "service");
      assert.equal(e.properties.sample_rate, 1);
      assert.equal(e.properties.channel, "stable");
    }
    assert.equal(env.sender.stats().sent, 120);
    env.fake.reqs = [];
    assert.equal(await env.sender.flush(), "done");
    assert.equal(env.fake.sends().length, 0, "wysłane wiersze nie wracają");
    assert.equal(readFileSync(env.queue.spool, "utf8"), "");
  } finally { await done(env); }
});

test("paczki: limit bajtów dzieli paczkę", async () => {
  const env = await setup({ sender: { tuning: { batchBytes: 2000 } } });
  try {
    usage(env, 12);
    await env.sender.flush();
    const sizes = env.fake.sends().map((b) => b.json.batch.length);
    assert.ok(sizes.length > 1, `kilka paczek, nie jedna (${sizes})`);
    assert.equal(sizes.reduce((a, b) => a + b, 0), 12);
  } finally { await done(env); }
});

test("paczki: 20 dopisanych wierszy uruchamia wysyłkę przed terminem", async () => {
  const env = await setup();
  try {
    usage(env, 20);
    for (let i = 0; i < 19; i++) env.sender.nudge();
    await new Promise((r) => setTimeout(r, 50));
    assert.equal(env.fake.sends().length, 0);
    env.sender.nudge();
    for (let i = 0; i < 50 && env.fake.sends().length === 0; i++) await new Promise((r) => setTimeout(r, 20));
    await env.sender.flush();
    assert.equal(env.fake.events().length, 20);
  } finally { await done(env); }
});

// ── Offline, 429, 5xx, 4xx, 401/403 ──────────────────────────────────────────

test("offline: brak sieci = wycofywanie wykładnicze od 1 min do 6 h z rozrzutem, kolejka czeka", async () => {
  const env = await setup({ sender: { random: () => 0.999 } });
  try {
    env.fake.handler = (_r, res) => { res.socket?.destroy(); };
    usage(env, 3);
    const delays: number[] = [];
    for (let i = 0; i < 12; i++) {
      assert.equal(await env.sender.flush(), "backoff");
      const wait = env.sender.stats().sleepUntil - env.clock.t;
      delays.push(wait);
      assert.equal(await env.sender.flush(), "waiting", "w czasie wycofania nic nie wychodzi");
      env.clock.t += wait + 1;
    }
    // random 0.999 ⇒ prawie pełne opóźnienie: 1, 2, 4, … min, ucięte na 6 h.
    assert.ok(delays[0] >= 59_000 && delays[0] <= 60_000, `pierwsze ${delays[0]}`);
    assert.ok(delays[1] >= 119_000 && delays[1] <= 120_000, `drugie ${delays[1]}`);
    assert.ok(delays.every((d, i) => i === 0 || d >= delays[i - 1]), "nie maleje");
    assert.ok(Math.max(...delays) <= 6 * 60 * 60 * 1000, "najwyżej 6 h");
    assert.ok(delays.at(-1)! >= 6 * 60 * 60 * 1000 * 0.99, "dochodzi do 6 h");
    assert.equal(env.sender.stats().lastFailure, "network");
    // Sieć wraca: wszystko wychodzi, licznik wycofania się zeruje.
    assert.equal(env.queue.load().length, 3, "wiersze czekały przez wszystkie próby");
    env.fake.handler = (_r, res) => { res.writeHead(200); res.end("{}"); };
    env.fake.reqs = [];
    assert.equal(await env.sender.flush(), "done");
    assert.equal(env.fake.events().length, 3);
  } finally { await done(env); }
});

test("offline: rozrzut losowy skraca opóźnienie najwyżej o połowę", async () => {
  const env = await setup({ sender: { random: () => 0 } });
  try {
    env.fake.handler = (_r, res) => { res.socket?.destroy(); };
    usage(env, 1);
    await env.sender.flush();
    assert.equal(env.sender.stats().sleepUntil - env.clock.t, 30_000);
  } finally { await done(env); }
});

test("429 i 5xx: wiersze zostają, Retry-After wydłuża czekanie, potem wysyłka", async () => {
  for (const status of [429, 500, 503]) {
    const env = await setup();
    try {
      env.fake.handler = (_r, res) => { res.writeHead(status, { "retry-after": "600" }); res.end(); };
      usage(env, 4);
      assert.equal(await env.sender.flush(), "backoff", String(status));
      assert.ok(env.sender.stats().sleepUntil - env.clock.t >= 600_000, "Retry-After");
      assert.equal(env.sender.stats().lastFailure, status === 429 ? "http_429" : "http_5xx");
      assert.equal(env.queue.load().length, 4, "kolejka czeka");
      env.clock.t += 601_000;
      env.fake.handler = (_r, res) => { res.writeHead(200); res.end("{}"); };
      env.fake.reqs = [];
      assert.equal(await env.sender.flush(), "done");
      assert.equal(env.fake.events().length, 4);
    } finally { await done(env); }
  }
});

test("4xx inne niż 429: paczka odrzucona i policzona, bez ponawiania", async () => {
  for (const status of [400, 404, 413]) {
    const env = await setup();
    try {
      env.fake.handler = (_r, res) => { res.writeHead(status); res.end(); };
      usage(env, 5);
      assert.equal(await env.sender.flush(), "done");
      const st = env.sender.stats();
      assert.equal(st.rejected4xx, 5);
      assert.equal(st.lastFailure, `http_${status}`);
      assert.equal(st.sleepUntil, 0, "bez wycofania");
      env.fake.reqs = [];
      await env.sender.flush();
      assert.equal(env.fake.sends().length, 0, "odrzuconej paczki nie ponawiamy");
      assert.equal(env.queue.load().length, 0);
    } finally { await done(env); }
  }
});

test("przekierowanie 3xx nie jest śledzone: drugi serwer nie dostaje nic, wiersze czekają (paczki, pojedyncze, /flags)", async () => {
  for (const status of [301, 302, 303, 307, 308]) {
    for (const transport of ["batch", "single"] as const) {
      const env = await setup({ transport });
      const other = await new Fake().listen();
      try {
        other.flags = { flags: { "telemetry-control": { enabled: true, metadata: { payload: JSON.stringify({ disable_all: true }) } } } };
        const away = (r: Req, res: ServerResponse) => { res.writeHead(status, { location: `${other.url}${r.url}` }); res.end(); };
        env.fake.handler = away;
        env.fake.flagsHandler = away;
        usage(env, 3);
        env.queue.append({ src: "service", event: "$exception", timestamp: iso(env.clock.t), properties: exceptionProps() });
        const label = `${status} ${transport}`;
        assert.equal(await env.sender.flush(), "backoff", label);
        assert.equal(env.fake.reqs.filter((r) => r.url.startsWith("/flags")).length, 1, `${label}: /flags pytane raz`);
        assert.equal(env.fake.sends().length, 1, `${label}: jedna próba wysyłki, potem wycofanie`);
        assert.equal(other.connections, 0, `${label}: drugi serwer bez połączenia`);
        assert.equal(other.reqs.length, 0, `${label}: drugi serwer bez żądania`);
        const st = env.sender.stats();
        assert.equal(st.sent, 0, `${label}: nic nie uznane za wysłane`);
        assert.equal(st.rejected4xx, 0);
        assert.equal(st.lastFailure, "http_redirect");
        assert.ok(st.sleepUntil > env.clock.t, `${label}: wycofanie`);
        assert.equal(env.queue.load().length, 4, `${label}: wiersze czekają`);
        // Przekierowana odpowiedź /flags nie zmienia ograniczeń: po powrocie hosta wiersze wychodzą.
        env.clock.t += 7 * 60 * 60 * 1000;
        env.fake.handler = (_r, res) => { res.writeHead(200); res.end("{}"); };
        env.fake.flagsHandler = null;
        env.fake.reqs = [];
        assert.equal(await env.sender.flush(), "done", label);
        assert.equal(env.fake.events().length, 4, label);
        assert.equal(other.reqs.length, 0, label);
      } finally { await done(env); await other.close(); }
    }
  }
});

test("401/403 trzy razy z rzędu: nadawca śpi dobę, wiersze czekają", async () => {
  const env = await setup();
  try {
    env.fake.handler = (_r, res) => { res.writeHead(401); res.end(); };
    usage(env, 2);
    assert.equal(await env.sender.flush(), "backoff");
    env.clock.t = env.sender.stats().sleepUntil + 1;
    env.fake.handler = (_r, res) => { res.writeHead(403); res.end(); };
    assert.equal(await env.sender.flush(), "backoff");
    env.clock.t = env.sender.stats().sleepUntil + 1;
    assert.equal(await env.sender.flush(), "asleep");
    assert.ok(env.sender.stats().sleepUntil - env.clock.t >= DAY - 1000);
    const before = env.fake.reqs.length;
    env.clock.t += DAY / 2;
    assert.equal(await env.sender.flush(), "asleep");
    assert.equal(env.fake.reqs.length, before, "w czasie snu ani jednego żądania");
    assert.equal(env.queue.load().length, 2);
  } finally { await done(env); }
});

// ── Limity dzienne ───────────────────────────────────────────────────────────

test("limity dzienne: użycie, błędy, ten sam odcisk, zgłoszenia; nowa doba zeruje; stan przeżywa restart", async () => {
  const caps = { usage: 3, errors: 3, perFingerprint: 2, reports: 1 };
  const env = await setup({ sender: { caps } });
  try {
    usage(env, 5);
    for (let i = 0; i < 4; i++) env.queue.append({ src: "service", event: "$exception", timestamp: iso(env.clock.t - i), properties: exceptionProps("0123456789abcdef") });
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps("fedcba9876543210") });
    appendK(env, "MO-ABC234");
    appendK(env, "MO-DEF567");
    await env.sender.flush();
    const evs = env.fake.events();
    const by = (n: string) => evs.filter((e) => e.event === n);
    assert.equal(by("service_started").length, 3);
    assert.equal(by("$exception").length, 3, "limit błędów");
    assert.equal(by("$exception").filter((e) => e.properties.$exception_fingerprint === "0123456789abcdef").length, 2, "ten sam odcisk najwyżej 2");
    assert.equal(by("feedback_submitted").length, 1);
    const st = env.sender.stats();
    assert.equal(st.errorsSuppressed, 2);
    assert.ok(st.eventsDropped >= 3);
    const saved = JSON.parse(readFileSync(join(env.files.dir, "limits.json"), "utf8"));
    assert.equal(saved.usage, 3);

    // Restart tej samej doby: limit nadal wyczerpany.
    const s2 = TelemetrySender.create({ ...env.opts })!;
    usage(env, 2);
    env.fake.reqs = [];
    await s2.flush();
    assert.equal(env.fake.events().length, 0);

    // Nowa doba.
    env.clock.t += DAY;
    usage(env, 2);
    await s2.flush();
    assert.equal(env.fake.events().length, 2);
    await s2.shutdown();
  } finally { await done(env); }
});

test("limity dzienne: zły plik liczników nie otwiera niczego ponad limit", async () => {
  const env = await setup({ sender: { caps: { usage: 2 } } });
  try {
    mkdirSync(env.files.dir, { recursive: true });
    writeFileSync(join(env.files.dir, "limits.json"), JSON.stringify({ day: iso(env.clock.t).slice(0, 10), usage: -99, fp: { "../x": 1 } }));
    usage(env, 4);
    await env.sender.flush();
    assert.equal(env.fake.events().length, 2);
  } finally { await done(env); }
});

test("limity dzienne i pamięć wysłanych: plik ponad 1 MB nie jest wczytywany", () => {
  const dir = mkdtempSync(join(tmpdir(), "mo-tel3-"));
  try {
    const now = Date.UTC(2026, 0, 10, 12);
    const day = new Date(now).toISOString().slice(0, 10);
    const caps = { usage: 5, errors: 50, perFingerprint: 5, reports: 20 };
    const pending = { usage: 0, errors: 0, reports: 0, fp: new Map<string, number>() };
    const counters = { day, usage: 5, errors: 0, reports: 0, fp: {} };
    const sent = { ids: { "MO-ABC234": now - 1000 } };
    const load = () => {
      const d = new DailyLimits(dir, caps, () => now), k = new SentReports(dir, () => now);
      d.load(); k.load();
      return { usage: d.check("usage", null, pending), sent: k.has("MO-ABC234") };
    };
    writeFileSync(join(dir, "limits.json"), JSON.stringify(counters));
    writeFileSync(join(dir, "k-sent.json"), JSON.stringify(sent));
    assert.deepEqual(load(), { usage: "cap", sent: true }, "kontrola: pliki w limicie są wczytywane");
    const pad = "x".repeat(1024 * 1024);
    writeFileSync(join(dir, "limits.json"), JSON.stringify({ ...counters, pad }));
    writeFileSync(join(dir, "k-sent.json"), JSON.stringify({ ...sent, pad }));
    assert.deepEqual(load(), { usage: "ok", sent: false }, "większy plik = stan pusty");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// ── Próbkowanie i zdalna konfiguracja ────────────────────────────────────────

test("zdalna konfiguracja: ładunek umie tylko ograniczać", () => {
  const relaxed = parseRemotePayload({ disable_all: false, disable_errors: "yes", sample_multiplier: 5, blocked_events: ["nope", 7], min_version: "../1", exception_transport: "carrier", enable: true, sample: 1 });
  assert.deepEqual(relaxed, { ...NO_REMOTE });
  assert.deepEqual(parseRemotePayload("{not json"), { ...NO_REMOTE });
  assert.deepEqual(parseRemotePayload(null), { ...NO_REMOTE });
  const local = { ...NO_REMOTE, disableAll: true, sampleMultiplier: 0.25, blockedEvents: ["app_launched"], minVersion: "2.0.0" };
  const c = combine(local, { ...NO_REMOTE, disableAll: false, sampleMultiplier: 1, minVersion: "1.0.0" }, "3.0.0");
  assert.equal(c.disableAll, true, "zdalne false nie zdejmuje lokalnego wyłączenia");
  assert.equal(c.sampleMultiplier, 0.25, "zdalny mnożnik nie podnosi próbki");
  assert.deepEqual(c.blockedEvents, ["app_launched"], "zdalna lista nie odblokowuje");
  assert.equal(c.minVersion, "2.0.0", "zdalny próg nie obniża progu");
  assert.equal(combine(NO_REMOTE, { ...NO_REMOTE, minVersion: "1.0.0-beta.5" }, "1.0.0-beta.4").disableAll, true);
  assert.equal(combine(NO_REMOTE, { ...NO_REMOTE, minVersion: "1.0.0-beta.5" }, "1.0.0").disableAll, false);
  assert.equal(combine(NO_REMOTE, { ...NO_REMOTE, minVersion: "1.0.0" }, null).disableAll, true, "nieznana wersja przy progu = wyłączone");
  assert.equal(compareVersions("1.0.0-beta.4", "1.0.0-beta.10"), -1);
  assert.equal(compareVersions("1.2", "1.2.0"), 0);
  // Odpowiedź /flags: flaga wyłączona albo nieobecna = brak ograniczeń, a nie „włącz”.
  assert.deepEqual(parseFlagsResponse({ flags: { "telemetry-control": { enabled: false, metadata: { payload: '{"disable_all":true}' } } } }, "telemetry-control"), { ...NO_REMOTE });
  assert.equal(parseFlagsResponse({ flags: { "telemetry-control": { enabled: true, metadata: { payload: '{"disable_all":true}' } } } }, "telemetry-control").disableAll, true);
  assert.equal(parseFlagsResponse({ featureFlagPayloads: { "telemetry-control": { disable_usage: true } } }, "telemetry-control").disableUsage, true);
});

test("zdalna konfiguracja nie umie niczego włączyć: przy zamkniętej bramce nie ma nawet pobrania flag", async () => {
  for (const variant of ["no-frame", "app-off"] as const) {
    const env = await setup({ on: variant === "no-frame" ? null : false });
    try {
      env.fake.flags = { flags: { "telemetry-control": { enabled: true, metadata: { payload: JSON.stringify({ disable_all: false, enable: true, sample_multiplier: 10 }) } } } };
      usage(env, 3);
      await env.sender.flush();
      assert.equal(env.fake.reqs.length, 0, `${variant}: zero żądań, także do /flags`);
      assert.equal(existsSync(env.files.installId), false);
      // Ograniczenia ustawione ręcznie na „nic” też niczego nie otwierają.
      env.control.setRemoteLimits({ disableAll: false, disableErrors: false, disableUsage: false });
      await env.sender.flush();
      assert.equal(env.fake.reqs.length, 0);
      assert.equal(env.queue.load().length, variant === "no-frame" ? 3 : 0, variant === "no-frame" ? "bez ramki kolejka czeka" : "wyłączenie czyści kolejkę");
    } finally { await done(env); }
  }
});

test("bez flagi zdalnej konfiguracji (pusty klucz): nadawca nie pyta o /flags, a paczki wychodzą", async () => {
  const env = await setup();
  try {
    const s = TelemetrySender.create({ ...env.opts, config: { ...env.opts.config, controlFlag: "" } })!;
    assert.ok(s, "pusty klucz flagi to poprawna konfiguracja");
    usage(env, 3);
    assert.equal(await s.flush(), "done");
    assert.equal(env.fake.reqs.filter((r) => r.url.startsWith("/flags")).length, 0, "zero pytań o flagi");
    assert.equal(env.fake.events().length, 3);
    await s.shutdown();
  } finally { await done(env); }
  assert.ok(parseTelemetryConfig({ host: EU_HOST, projectToken: TOKEN, controlFlag: "" }).ok);
  assert.equal(parseTelemetryConfig({ host: EU_HOST, projectToken: TOKEN, controlFlag: "Zła Flaga" }).ok, false);
});

test("zdalna konfiguracja: wyłączenie wszystkiego, blokada zdarzenia, próg wersji, mnożnik próbki", async () => {
  const flags = (p: object) => ({ flags: { "telemetry-control": { enabled: true, metadata: { payload: JSON.stringify(p) } } } });
  {
    const env = await setup();
    try {
      env.fake.flags = flags({ disable_all: true });
      usage(env, 3);
      appendK(env, "MO-ABC234");
      await env.sender.flush();
      assert.equal(env.fake.reqs.filter((r) => r.url.startsWith("/flags")).length, 1);
      assert.equal(env.fake.sends().length, 0, "nic, także zgłoszenie");
      assert.equal(env.control.decision().errors.reason, "remote-off");
      assert.equal(env.sender.stats().purged, 3);
    } finally { await done(env); }
  }
  {
    const env = await setup();
    try {
      env.fake.flags = flags({ blocked_events: ["service_started"], sample_multiplier: 0 });
      usage(env, 2);
      env.queue.append({ src: "service", event: "service_stopped", properties: { reason: "stop", uptime: "lt_1s" } });
      appendK(env, "MO-ABC234");
      await env.sender.flush();
      const names = env.fake.events().map((e) => e.event);
      assert.deepEqual(names, ["feedback_submitted"], "blokada i mnożnik 0; zgłoszenia nie próbkujemy");
      assert.equal(env.sender.stats().sampledOut, 1);
    } finally { await done(env); }
  }
  {
    const env = await setup({ sender: { random: () => 0.4 } });
    try {
      env.fake.flags = flags({ sample_multiplier: 0.5 });
      usage(env, 2);
      await env.sender.flush();
      assert.ok(env.fake.events().every((e) => e.properties.sample_rate === 0.5), "zdarzenie niesie sample_rate");
      assert.equal(env.fake.events().length, 2);
    } finally { await done(env); }
  }
  {
    const env = await setup({ sender: { serviceVersion: "1.0.0-beta.4" } });
    try {
      env.fake.flags = flags({ min_version: "1.0.0-beta.5" });
      usage(env, 2);
      await env.sender.flush();
      assert.equal(env.fake.sends().length, 0, "wersja poniżej progu nie wysyła");
    } finally { await done(env); }
  }
});

// ── Wiersze z zewnątrz ───────────────────────────────────────────────────────

test("wiersze dopisane do kolejki z zewnątrz wypadają przy odczycie; kanarek nie wychodzi", async () => {
  const env = await setup();
  try {
    const C = "KANAREK-KOLEJKA-kolejka";
    const at = iso(env.clock.t);
    const foreign = randomBytes(32);
    const ok = { supervised: true, after_crash: false, restarts_24h: 0 };
    const lines: [string, string][] = [
      ["parse", `{"v":1,"src":"service","event":"service_started","properties":{"x":"${C}"`],
      ["parse", `${C}`],
      ["shape", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: at, properties: ok, note: C })],
      ["shape", JSON.stringify({ v: 2, src: "service", event: "service_started", timestamp: at, properties: ok })],
      ["shape", JSON.stringify({ v: 1, src: "agent", event: "service_started", timestamp: at, properties: ok })],
      ["shape", JSON.stringify([C])],
      ["event", JSON.stringify({ v: 1, src: "service", event: `project_${C}`, timestamp: at, properties: {} })],
      ["class", JSON.stringify({ v: 1, src: "service", event: "site_link_clicked", timestamp: at, properties: { target: "github" } })],
      ["sender", JSON.stringify({ v: 1, src: "installer", event: "service_started", timestamp: at, properties: ok })],
      ["timestamp", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: "yesterday", properties: ok })],
      ["future", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: iso(env.clock.t + 3 * DAY), properties: ok })],
      ["schema", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: at, properties: { ...ok, cwd: `/Users/test/${C}` } })],
      ["schema", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: at, properties: { ...ok, restarts_24h: C } })],
      ["schema", JSON.stringify({ v: 1, src: "service", event: "agent_started", timestamp: at, properties: { provider: "claude", source: "widget", result: "failed", error_class: `${C}/x` } })],
      ["seal-missing", JSON.stringify({ v: 1, src: "service", event: "feedback_submitted", timestamp: at, properties: feedbackProps("MO-ABC234", { message: C }) })],
      ["seal-invalid", JSON.stringify(kRow(foreign, "MO-DEF567", env.clock.t, { message: C }))],
      ["seal-invalid", JSON.stringify({ ...kRow(env.key, "MO-GHJ234", env.clock.t), properties: feedbackProps("MO-GHJ234", { message: C }) })],
      ["seal-unexpected", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: at, properties: ok, seal: "x" })],
      ["too-long", JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: at, properties: { ...ok, pad: C.repeat(20000) } })],
    ];
    mkdirSync(env.files.dir, { recursive: true });
    // Dobry wiersz instalatora (nadawca zapisany w schemacie) przechodzi.
    const good = JSON.stringify({ v: 1, src: "installer", event: "install_started", timestamp: at, properties: { phase: "bootstrap", engine_version: "1.0.0", resumed: false } });
    appendFileSync(join(env.files.dir, "outbox.jsonl"), [...lines.map(([, l]) => l), good].join("\n") + "\n");
    await env.sender.flush();
    const all = env.fake.reqs.map((r) => r.body).join("\n");
    assert.ok(!all.includes("KANAREK"), "kanarek nie wyszedł");
    assert.deepEqual(env.fake.events().map((e) => e.event), ["install_started"]);
    assert.equal(env.fake.events()[0].properties.component, "installer");
    const st = env.queue.stats();
    assert.equal(st.rejected, lines.length, JSON.stringify(st.rejectedBy));
    const expected: Record<string, number> = {};
    for (const [r] of lines) expected[r] = (expected[r] ?? 0) + 1;
    assert.deepEqual(st.rejectedBy, expected);
    assert.equal(env.sender.stats().schemaRejected, lines.length);
    assert.ok(!readFileSync(env.queue.spool, "utf8").includes("KANAREK"), "odrzucone wiersze znikają z dysku");
  } finally { await done(env); }
});

test("wiersze z zewnątrz: zbiór przepisany ręcznie też jest sprawdzany od zera", async () => {
  const env = await setup();
  try {
    usage(env, 1);
    env.queue.load();
    appendFileSync(env.queue.spool, JSON.stringify({ v: 1, src: "service", event: "feedback_submitted", timestamp: iso(env.clock.t), properties: feedbackProps("MO-XYZ234", { message: "KANAREK-KOLEJKA-spool" }) }) + "\n");
    await env.sender.flush();
    assert.ok(!env.fake.reqs.map((r) => r.body).join("").includes("KANAREK"));
    assert.equal(env.fake.events().length, 1);
  } finally { await done(env); }
});

test("klasa K: bez klucza pieczęci czeka nietknięta, po ramce z kluczem wychodzi; zła pieczęć wypada", async () => {
  const env = await setup({ key: false });
  try {
    const row = kRow(env.key, "MO-ABC234", env.clock.t);
    assert.deepEqual(env.queue.append({ src: "service", event: row.event, timestamp: row.timestamp, properties: row.properties, seal: row.seal }), { ok: true });
    await env.sender.flush();
    assert.equal(env.fake.sends().length, 0);
    assert.equal(env.queue.stats().sealWaiting, 1);
    assert.equal(env.queue.size, 1);
    env.control.acceptKeyFrame({ t: "telemetry.key", v: 1, key: env.key.toString("base64url") });
    await env.sender.flush();
    assert.deepEqual(env.fake.events().map((e) => e.event), ["feedback_submitted"]);
    const sent = env.fake.events()[0];
    assert.equal("seal" in sent, false);
    assert.equal(JSON.stringify(sent).includes(row.seal), false, "pieczęć nie wychodzi");
  } finally { await done(env); }
});

test("klasa K: przy przyjęciu z kluczem zła pieczęć = odrzucenie", async () => {
  const env = await setup();
  try {
    const row = kRow(randomBytes(32), "MO-ABC234", env.clock.t);
    assert.deepEqual(env.queue.append({ src: "service", event: row.event, timestamp: row.timestamp, properties: row.properties, seal: row.seal }), { ok: false, reason: "seal-invalid" });
    assert.deepEqual(env.queue.append({ src: "service", event: row.event, properties: row.properties }), { ok: false, reason: "seal-missing" });
  } finally { await done(env); }
});

test("klasa K: przy wyłączonym przełączniku wychodzi z jednorazowym identyfikatorem, bez commita i bez tworzenia identyfikatora; automatyczne wypadają", async () => {
  const env = await setup({ on: false });
  try {
    usage(env, 3);
    appendK(env, "MO-ABC234", { linked_install: true });
    appendK(env, "MO-DEF567", { commit: "abc1234" });
    await env.sender.flush();
    const evs = env.fake.events();
    assert.deepEqual(evs.map((e) => e.event), ["feedback_submitted", "feedback_submitted"]);
    for (const e of evs) {
      assert.match(e.distinct_id, UUID_V4);
      assert.equal("commit" in e.properties, false, "bez commita przy zamkniętej bramce");
    }
    assert.notEqual(evs[0].distinct_id, evs[1].distinct_id, "identyfikator jednorazowy");
    assert.equal(existsSync(env.files.installId), false, "zgłoszenie nie tworzy identyfikatora instalacji");
    assert.equal(env.sender.stats().purged, 3, "wyłączenie czyści automatyczne");
    assert.equal(env.fake.reqs.filter((r) => r.url.startsWith("/flags")).length, 0, "bez pobrania zdalnej konfiguracji");
  } finally { await done(env); }
});

test("klasa K: przy włączonym przełączniku powiązanie tylko po zaznaczeniu", async () => {
  const env = await setup();
  try {
    appendK(env, "MO-ABC234");
    appendK(env, "MO-DEF567", { linked_install: true });
    await env.sender.flush();
    const id = readFileSync(env.files.installId, "utf8").trim();
    const [a, b] = env.fake.events();
    assert.notEqual(a.distinct_id, id);
    assert.equal(b.distinct_id, id);
    assert.equal(a.properties.commit, "abc1234");
  } finally { await done(env); }
});

test("klasa K: skopiowany wiersz z prawdziwą pieczęcią nie wychodzi drugi raz (także po restarcie)", async () => {
  const env = await setup();
  try {
    appendK(env, "MO-ABC234");
    const copy = kRow(env.key, "MO-ABC234", env.clock.t - 5000);
    await env.sender.flush();
    appendFileSync(env.queue.outbox, JSON.stringify(copy) + "\n");
    await env.sender.flush();
    const s2 = TelemetrySender.create({ ...env.opts })!;
    appendFileSync(env.queue.outbox, JSON.stringify(kRow(env.key, "MO-ABC234", env.clock.t - 9000)) + "\n");
    await s2.flush();
    await s2.shutdown();
    assert.equal(env.fake.events().length, 1);
    assert.equal(env.sender.stats().replays, 1);
  } finally { await done(env); }
});

test("plik blokady i zmiana na wyłączone czyszczą wiersze automatyczne, zgłoszenie zostaje i wychodzi", async () => {
  const env = await setup();
  try {
    usage(env, 2);
    appendK(env, "MO-ABC234");
    mkdirSync(env.files.dir, { recursive: true });
    writeFileSync(env.files.lock, "");
    await env.sender.flush();
    assert.deepEqual(env.fake.events().map((e) => e.event), ["feedback_submitted"]);
    assert.equal(env.queue.load().length, 0);
    assert.ok(PURGE_REASONS.has("lock-file") && PURGE_REASONS.has("app-off") && !PURGE_REASONS.has("no-app-frame"));
  } finally { await done(env); }
});

test("wyłączenie w trakcie rozpoczętej wysyłki: po odpowiedzi na pierwszą paczkę nie wychodzi już żadne zdarzenie automatyczne", async () => {
  const env = await setup();
  try {
    usage(env, 51);
    env.fake.handler = (r, res) => {
      if (r.url === "/batch/" && env.fake.sends().length === 1) {
        assert.equal(env.control.acceptStateFrame(stateFrame(2, false)), true, "ramka OFF przyjęta w trakcie wysyłki");
      }
      res.writeHead(200, { "content-type": "application/json" }); res.end("{}");
    };
    await env.sender.flush();
    assert.deepEqual(env.fake.sends().map((r) => r.json.batch.length), [50], "po wyłączeniu żadna kolejna paczka");
    assert.equal(env.queue.load().length, 0, "wiersz po wyłączeniu wyczyszczony, nie czeka");
    assert.equal(env.sender.stats().purged, 1);
  } finally { await done(env); }
});

test("wyłączenie w trakcie rozpoczętej wysyłki: kolejne zgłoszenie wychodzi bez powiązania z instalacją", async () => {
  const env = await setup({ sender: { tuning: { batchMax: 1 } } });
  try {
    appendK(env, "MO-ABC234", { linked_install: true });
    appendK(env, "MO-DEF567", { linked_install: true });
    env.fake.handler = (r, res) => {
      if (r.url === "/batch/" && env.fake.sends().length === 1) env.control.acceptStateFrame(stateFrame(2, false));
      res.writeHead(200, { "content-type": "application/json" }); res.end("{}");
    };
    await env.sender.flush();
    const [a, b] = env.fake.events();
    assert.equal(env.fake.events().length, 2);
    const id = readFileSync(env.files.installId, "utf8").trim();
    assert.equal(a.distinct_id, id, "przed wyłączeniem powiązane, jak zaznaczono");
    assert.notEqual(b.distinct_id, id, "po wyłączeniu bez identyfikatora instalacji");
    assert.match(b.distinct_id, UUID_V4);
    assert.equal("commit" in b.properties, false, "koperta zamkniętej bramki");
  } finally { await done(env); }
});

test("wyłączenie w trakcie wysyłki pojedynczych wyjątków: po pierwszym nie wychodzi drugi", async () => {
  const env = await setup({ transport: "single" });
  try {
    for (const fp of ["0123456789abcdef", "fedcba9876543210"]) {
      env.queue.append({ src: "service", event: "$exception", timestamp: iso(env.clock.t), properties: exceptionProps(fp) });
    }
    env.fake.handler = (r, res) => {
      if (r.url !== "/batch/") env.control.acceptStateFrame(stateFrame(2, false));
      res.writeHead(200, { "content-type": "application/json" }); res.end("{}");
    };
    await env.sender.flush();
    assert.equal(env.fake.sends().length, 1, "jeden wyjątek przed wyłączeniem, żadnego po");
    assert.equal(env.queue.load().length, 0);
  } finally { await done(env); }
});

// ── Wyjątki w obu trybach ────────────────────────────────────────────────────

test("wyjątki w trybie batch: $exception w paczce na /batch/ razem z resztą", async () => {
  const env = await setup({ transport: "batch" });
  try {
    usage(env, 1);
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps() });
    await env.sender.flush();
    const sends = env.fake.sends();
    assert.deepEqual(sends.map((s) => s.url), ["/batch/"]);
    const ex = sends[0].json.batch.find((e: any) => e.event === "$exception");
    assert.ok(ex);
    assert.equal(ex.properties.$exception_list[0].value, "route", "value = stała z listy, nie komunikat");
    assert.equal(ex.properties.$exception_fingerprint, "0123456789abcdef");
  } finally { await done(env); }
});

test("wyjątki w trybie single: każdy osobno na /i/v0/e/ z tokenem na górze i distinct_id we właściwościach; reszta paczką", async () => {
  const env = await setup({ transport: "single" });
  try {
    usage(env, 2);
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps("0123456789abcdef") });
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps("fedcba9876543210") });
    await env.sender.flush();
    const sends = env.fake.sends();
    assert.deepEqual(sends.map((s) => s.url), ["/batch/", "/i/v0/e/", "/i/v0/e/"]);
    assert.ok(sends[0].json.batch.every((e: any) => e.event !== "$exception"));
    const id = readFileSync(env.files.installId, "utf8").trim();
    for (const s of sends.slice(1)) {
      assert.deepEqual(Object.keys(s.json).sort(), ["event", "properties", "timestamp", "token"]);
      assert.equal(s.json.token, TOKEN);
      assert.equal(s.json.event, "$exception");
      assert.equal(s.json.properties.distinct_id, id);
      assert.equal(s.json.properties.$exception_list[0].value, "route");
    }
  } finally { await done(env); }
});

test("wyjątki: zdalna konfiguracja przełącza tryb na single", async () => {
  const env = await setup({ transport: "batch" });
  try {
    env.fake.flags = { flags: { "telemetry-control": { enabled: true, metadata: { payload: JSON.stringify({ exception_transport: "single" }) } } } };
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps() });
    await env.sender.flush();
    assert.deepEqual(env.fake.sends().map((s) => s.url), ["/i/v0/e/"]);
  } finally { await done(env); }
});

test("wyjątki w trybie single: 429 zatrzymuje, wiersz czeka", async () => {
  const env = await setup({ transport: "single" });
  try {
    env.fake.handler = (_r, res) => { res.writeHead(429); res.end(); };
    env.queue.append({ src: "service", event: "$exception", properties: exceptionProps() });
    assert.equal(await env.sender.flush(), "backoff");
    assert.equal(env.queue.load().length, 1);
  } finally { await done(env); }
});

test("wyjątki: ramka spoza listy funkcji jest czyszczona przy odczycie do <fn>, plik do other", async () => {
  const env = await setup();
  try {
    mkdirSync(env.files.dir, { recursive: true });
    const p = exceptionProps();
    (p.$exception_list[0].stacktrace.frames as any[]).push({ platform: "custom", lang: "javascript", function: "KANAREK_KOLEJKA_fn", filename: "/Users/test/KANAREK/x.js", lineno: 1, colno: 1, in_app: true });
    appendFileSync(env.queue.outbox, JSON.stringify({ v: 1, src: "service", event: "$exception", timestamp: iso(env.clock.t), properties: p }) + "\n");
    await env.sender.flush();
    const body = env.fake.reqs.map((r) => r.body).join("");
    assert.ok(!body.includes("KANAREK"));
    const frames = env.fake.events()[0].properties.$exception_list[0].stacktrace.frames;
    assert.equal(frames[1].function, "<fn>");
    assert.equal(frames[1].filename, "other");
  } finally { await done(env); }
});

// ── Kolejka: limity, uprawnienia, zamykanie ──────────────────────────────────

test("kolejka: limit wierszy usuwa najpierw najstarsze automatyczne, zgłoszenia mają pierwszeństwo; wiek 7 i 30 dni", async () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel3-"));
  const files = telemetryFiles({ home });
  const seal = new TelemetrySeal();
  const key = randomBytes(32);
  seal.setKey(key);
  let now = Date.parse("2026-03-04T10:00:00.000Z");
  const q = new TelemetryQueue({ dir: files.dir, seal, now: () => now, limits: { maxRows: 5 }, scrub: SCRUB_CTX, poison: CTX });
  for (let i = 0; i < 6; i++) q.append({ src: "service", event: "service_started", timestamp: iso(now - (6 - i) * 1000), properties: { supervised: true, after_crash: false, restarts_24h: i } });
  for (const code of ["MO-ABC234", "MO-DEF567"]) {
    const r = kRow(key, code, now - 100_000);
    q.append({ src: "service", event: r.event, timestamp: r.timestamp, properties: r.properties, seal: r.seal });
  }
  const items = q.load();
  assert.equal(items.length, 5);
  assert.deepEqual(items.map((i) => i.cls), ["K", "K", "A", "A", "A"], "zgłoszenia pierwsze");
  assert.deepEqual(items.filter((i) => i.cls === "A").map((i) => i.clean.properties.restarts_24h), [3, 4, 5], "zostają najnowsze");
  assert.equal(q.stats().dropped, 3);
  now += 8 * DAY;
  assert.deepEqual(q.load().map((i) => i.cls), ["K", "K"], "po 7 dniach automatyczne wypadają");
  now += 23 * DAY;
  assert.equal(q.load().length, 0, "po 30 dniach także zgłoszenia");
  assert.equal(q.size, 0);
  rmSync(home, { recursive: true, force: true });
});

test("kolejka: limit bajtów", () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel3-"));
  const files = telemetryFiles({ home });
  const q = new TelemetryQueue({ dir: files.dir, seal: new TelemetrySeal(), limits: { maxBytes: 1000 }, scrub: SCRUB_CTX, poison: CTX });
  for (let i = 0; i < 20; i++) q.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: i } });
  q.load();
  assert.ok(statSync(q.spool).size <= 1000);
  assert.ok(q.stats().dropped > 0);
  rmSync(home, { recursive: true, force: true });
});

test("kolejka: katalog 0700, pliki 0600; przyjęcie czyści i sprawdza (ścieżka w tekście zgłoszenia zamaskowana)", async () => {
  const env = await setup();
  try {
    usage(env, 1);
    assert.equal(statSync(env.files.dir).mode & 0o777, 0o700);
    assert.equal(statSync(env.queue.outbox).mode & 0o777, 0o600);
    env.queue.load();
    assert.equal(statSync(env.queue.spool).mode & 0o777, 0o600);
    assert.deepEqual(env.queue.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 0, cwd: "/Users/test/x" } }), { ok: false, reason: "schema" });
    assert.deepEqual(env.queue.append({ src: "service", event: "nope", properties: {} }), { ok: false, reason: "event" });
    assert.deepEqual(env.queue.append({ src: "service", event: "app_launched", properties: {} }), { ok: false, reason: "sender" });
    appendK(env, "MO-ABC234", { message: "see /Users/test/Atlas Projekt/notes.md please" });
    await env.sender.flush();
    const fb = env.fake.events().find((e) => e.event === "feedback_submitted");
    assert.ok(fb);
    assert.ok(!fb.properties.message.includes("/Users/test"), fb.properties.message);
    assert.ok(!fb.properties.message.includes("Atlas Projekt"), fb.properties.message);
  } finally { await done(env); }
});

test("kolejka: dopisania w czasie odczytu nie giną (skrzynka przejmowana zmianą nazwy)", () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel3-"));
  const files = telemetryFiles({ home });
  const q = new TelemetryQueue({ dir: files.dir, seal: new TelemetrySeal(), scrub: SCRUB_CTX, poison: CTX });
  const add = (i: number) => q.append({ src: "service", event: "service_started", timestamp: iso(Date.now() - i), properties: { supervised: true, after_crash: false, restarts_24h: i } });
  add(1); add(2);
  assert.equal(q.load().length, 2);
  add(3);
  const items = q.load();
  assert.equal(items.length, 3);
  q.remove([items[0].key]);
  add(4);
  assert.equal(q.load().length, 3);
  // Pozostałość po przerwanym odczycie (plik .claim) jest dołączana, duplikaty pomijane.
  writeFileSync(join(files.dir, "outbox.1.2.3.claim"), readFileSync(q.spool, "utf8"));
  assert.equal(q.load().length, 3);
  assert.equal(existsSync(join(files.dir, "outbox.1.2.3.claim")), false);
  rmSync(home, { recursive: true, force: true });
});

test("kolejka: dowiązanie pod nazwą skrzynki nie przekierowuje ani zapisu, ani odczytu", async () => {
  const env = await setup();
  try {
    mkdirSync(env.files.dir, { recursive: true });
    const other = join(mkdtempSync(join(tmpdir(), "mo-tel3-obcy-")), "obcy.jsonl");
    const row = JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: iso(env.clock.t), properties: { supervised: true, after_crash: false, restarts_24h: 7 } });
    writeFileSync(other, row + "\n");
    symlinkSync(other, env.queue.outbox);
    assert.deepEqual(env.queue.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 1 } }), { ok: false, reason: "io" });
    assert.equal(readFileSync(other, "utf8"), row + "\n", "obcy plik nietknięty");
    await env.sender.flush();
    assert.equal(env.fake.sends().length, 0, "treść spod dowiązania nie wychodzi");
    assert.equal(existsSync(env.queue.outbox), false, "dowiązanie przejęte i usunięte");
    assert.equal(readFileSync(other, "utf8"), row + "\n");
  } finally { await done(env); }
});

test("kolejka: potok nazwany pod nazwą skrzynki, przejętego pliku, zbioru albo liczników nie zawiesza usługi", async () => {
  const fresh = () => {
    const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel3-")) });
    mkdirSync(files.dir, { recursive: true, mode: 0o700 });
    return files.dir;
  };
  // Zapis do skrzynki będącej potokiem: bez czekania, `io`, nic nie zapisane.
  const a = fresh();
  await mkfifo(join(a, "outbox.jsonl"));
  const ra = await inChild("append", a);
  assert.equal(ra.killed, false, "append nie zawisł");
  assert.deepEqual(ra.out, { ok: false, reason: "io" });
  assert.ok(statSync(join(a, "outbox.jsonl")).isFIFO());
  // Potok z czytelnikiem: otwarcie się udaje, ale to nie zwykły plik, więc nic nie trafia do potoku.
  const reader = openSync(join(a, "outbox.jsonl"), constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const q = new TelemetryQueue({ dir: a, seal: new TelemetrySeal(), scrub: SCRUB_CTX, poison: CTX });
    assert.deepEqual(q.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 4 } }), { ok: false, reason: "io" });
    const buf = Buffer.alloc(4096);
    let n = 0;
    try { n = readSync(reader, buf); } catch (e) { assert.equal((e as NodeJS.ErrnoException).code, "EAGAIN"); }
    assert.equal(n, 0, "do potoku nic nie zapisano");
  } finally { closeSync(reader); }
  // Odczyt: potok jako przejęty plik i jako zbiór; prawdziwy wiersz obok nadal przechodzi.
  for (const name of ["outbox.x1.claim", "outbox.spool.jsonl"]) {
    const d = fresh();
    await mkfifo(join(d, name));
    writeFileSync(join(d, "outbox.jsonl"), JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: new Date().toISOString(), properties: { supervised: true, after_crash: false, restarts_24h: 2 } }) + "\n");
    const r = await inChild("load", d);
    assert.equal(r.killed, false, `load nie zawisł (${name})`);
    assert.equal(r.out, 1, name);
    const again = await inChild("load", d);
    assert.equal(again.killed, false, `drugi start też nie wisi (${name})`);
  }
  // Plik tymczasowy zbioru podstawiony jako potok: zapis tworzy plik od nowa.
  const t = fresh();
  writeFileSync(join(t, "outbox.jsonl"), JSON.stringify({ v: 1, src: "service", event: "service_started", timestamp: new Date().toISOString(), properties: { supervised: true, after_crash: false, restarts_24h: 3 } }) + "\n");
  const rt = await inChild("load+tmp", t);
  assert.equal(rt.killed, false, "zapis zbioru nie zawisł");
  assert.equal(rt.out, 1);
  assert.ok(statSync(join(t, "outbox.spool.jsonl")).isFile());
  // Liczniki dzienne i pamięć zgłoszeń jako potoki, także ich pliki tymczasowe.
  for (const op of ["daily", "daily+tmp"]) {
    const l = fresh();
    await mkfifo(join(l, "limits.json"));
    await mkfifo(join(l, "k-sent.json"));
    const rl = await inChild(op, l);
    assert.equal(rl.killed, false, `liczniki nie zawisły (${op})`);
    assert.deepEqual(rl.out, { saved: true }, `zapis atomowy podmienia potok zwykłym plikiem (${op})`);
    assert.ok(statSync(join(l, "limits.json")).isFile());
    assert.ok(statSync(join(l, "k-sent.json")).isFile());
  }
});

test("plik stanu i identyfikator instalacji jako potoki nazwane nie zawieszają usługi; zapis podmienia je zwykłym plikiem", async () => {
  for (const op of ["state", "state+tmp"]) {
    const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel3-")) });
    mkdirSync(files.dir, { recursive: true, mode: 0o700 });
    await mkfifo(files.state);
    await mkfifo(files.installId);
    const r = await inChild(op, files.dir);
    assert.equal(r.killed, false, `odczyt i zapis nie zawisły (${op})`);
    assert.deepEqual(r.out, { before: { off: false, id: null }, saved: true, offAfter: true, idAfter: true }, op);
    assert.ok(statSync(files.state).isFile(), op);
    assert.ok(statSync(files.installId).isFile(), op);
  }
});

test("kolejka: checkRow jest czystą funkcją i nie przyjmuje pieczęci bez klucza jako ważnej", () => {
  const seal = new TelemetrySeal();
  const now = Date.parse("2026-03-04T10:00:00.000Z");
  const row = kRow(randomBytes(32), "MO-ABC234", now);
  const c = { seal, now, limits: DEFAULT_QUEUE_LIMITS, scrub: SCRUB_CTX, poison: CTX };
  assert.deepEqual(checkRow(row, c), { ok: "seal-wait" });
  seal.setKey(randomBytes(32));
  assert.deepEqual(checkRow(row, c), { ok: false, reason: "seal-invalid" });
  assert.deepEqual(checkRow({ ...row, properties: { ...row.properties, feedback_code: undefined } }, c).ok, false);
});

test("zamykanie: jedna próba z limitem czasu, zawieszony serwer nie wstrzymuje usługi", async () => {
  const env = await setup({ sender: { tuning: { shutdownMs: 200 } } });
  try {
    env.fake.handler = () => { /* bez odpowiedzi */ };
    usage(env, 2);
    const t0 = Date.now();
    await env.sender.shutdown();
    assert.ok(Date.now() - t0 < 1500, `zamknięcie trwało ${Date.now() - t0} ms`);
    assert.equal(await env.sender.flush(), "inactive", "po zamknięciu nic");
    assert.equal(env.queue.load().length, 2, "niewysłane czekają na następny start");
  } finally { await env.fake.close(); }
});

test("piaskownica i obcy kanał: nadawca nie łączy się nigdzie, nawet ze zgłoszeniem", async () => {
  for (const o of [{ sandbox: true, channel: "stable" as const }, { sandbox: false, channel: "other" as const }, { sandbox: false, channel: "dev" as const }]) {
    const fake = await new Fake().listen();
    const home = mkdtempSync(join(tmpdir(), "mo-tel3-"));
    const files = telemetryFiles({ home });
    const control = new TelemetryControl({ files, env: {}, token: TOKEN, channel: o.channel, sandbox: o.sandbox });
    control.acceptStateFrame(stateFrame(1, true));
    const key = randomBytes(32);
    control.acceptKeyFrame({ t: "telemetry.key", v: 1, key: key.toString("base64url") });
    const queue = new TelemetryQueue({ dir: files.dir, seal: control.seal, scrub: SCRUB_CTX, poison: CTX });
    const k = kRow(key, "MO-ABC234", Date.now());
    queue.append({ src: "service", event: k.event, timestamp: k.timestamp, properties: k.properties, seal: k.seal });
    queue.append({ src: "service", event: "service_started", properties: { supervised: true, after_crash: false, restarts_24h: 0 } });
    const s = TelemetrySender.create({ config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" }, control, queue, dir: files.dir, allowLoopback: true, poison: CTX })!;
    await s.flush();
    await s.shutdown();
    assert.equal(fake.connections, 0, JSON.stringify(o));
    assert.equal(queue.load().length, 2, "kolejka czeka (bezpiecznik, nie wyłączenie)");
    await fake.close();
  }
});
