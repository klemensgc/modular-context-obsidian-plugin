/** Telemetria wpięta w usługę: bezpieczniki budowy, trasy lokalne, podsłuch dziennika, dzienne zdarzenie i test
 *  kanarkowy wszystkich dróg usługi (także kolejki dopisanej przez inny proces).
 *
 *  Wyłącznie atrapa serwera na `127.0.0.1` z portem 0; token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startDockServer, type DockServerHooks } from "../core/dock-server";
import { BridgeError } from "../core/control-bridge";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { installFatalHandlers } from "../fatal";
import { noteCount, noteSwallowed, peekCounters, takeCounters } from "./counters";
import { mapLogLine, TAP_EVENTS } from "./tap";
import { telemetryServerHooks } from "./routes";
import { countBucket, durationBucket, serviceTelemetry, SERVICE_CHANNEL, TelemetryService } from "./service";
import { buildTelemetryConfig } from "./config";
import { senderAllowed } from "./sender";
import { LISTS, SCHEMA, EVENTS } from "./schema";
import { readFileState, telemetryFiles, type TelemetryFiles } from "./state";
import { sealWith } from "./seal";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");

function stateFrame(n: number, enabled: boolean, noticeShown = true) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown, noticeVersion: SCHEMA.notice_version };
}

interface Rig { svc: TelemetryService; fake: FakeCollector; files: TelemetryFiles; key: Buffer }

type Ctx = { after(fn: () => unknown): void };

/** Usługa z atrapą serwera; sprzątanie przez `t.after`, także gdy test padnie w połowie. */
async function rig(t: Ctx, o: { on?: boolean | null; notice?: boolean; transport?: "batch" | "single"; perMinute?: number; features?: () => string[]; onLog?: (event: string) => void } = {}): Promise<Rig> {
  const fake = await new FakeCollector().listen();
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel45-")) });
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX, random: () => 0,
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: o.transport ?? "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
    routeEventsPerMinute: o.perMinute, features: o.features, log: o.onLog ? (event) => o.onLog!(event) : undefined,
  });
  const key = randomBytes(32);
  t.after(() => done({ svc, fake, files, key }));
  if (o.on !== null) svc.acceptStateFrame(stateFrame(1, o.on !== false, o.notice !== false));
  svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: key.toString("base64url") });
  return { svc, fake, files, key };
}

async function done(r: Rig): Promise<void> {
  try { await r.svc.shutdown(); } finally { await r.fake.close(); }
}

const outbox = (f: TelemetryFiles) => (existsSync(join(f.dir, "outbox.jsonl")) ? readFileSync(join(f.dir, "outbox.jsonl"), "utf8") : "");
const rows = (f: TelemetryFiles) => outbox(f).split("\n").filter(Boolean).map((l) => JSON.parse(l));
const dirText = (f: TelemetryFiles) => (existsSync(f.dir) ? readdirSync(f.dir).map((n) => { try { return readFileSync(join(f.dir, n), "utf8"); } catch { return ""; } }).join("\n") : "");

// ── Bezpieczniki budowy ──────────────────────────────────────────────────────

test("PUSTY TOKEN i budowa z repo prywatnego (token z konfiguracji, kanał budowy): brak kolejki i nadawcy; emit, podsłuch, błąd i dzienne zdarzenie niczego nie zapisują ani nie łączą", async () => {
  const origConnect = Socket.prototype.connect;
  const origFetch = globalThis.fetch;
  let connects = 0, fetches = 0;
  Socket.prototype.connect = function (this: Socket, ...a: unknown[]) { connects++; return (origConnect as (...x: unknown[]) => Socket).apply(this, a); } as typeof Socket.prototype.connect;
  globalThis.fetch = (async (...a: Parameters<typeof fetch>) => { fetches++; return origFetch(...a); }) as typeof fetch;
  const build = buildTelemetryConfig();
  // Konfiguracja budowy niesie token projektu. Kanały podane jawnie, więc wynik nie zależy od origin klonu, w którym
  // biegną testy (w klonie repo publicznego albo bet kanał budowy to stable albo candidate).
  const variants: Array<[string, Parameters<typeof serviceTelemetry>[0]["config"], Parameters<typeof serviceTelemetry>[0]["channel"], string]> = [
    ["pusty token przy kanale stable", { ...build, token: "" }, "stable", "token-empty"],
    ["konfiguracja budowy przy kanale dev (repo prywatne)", build, "dev", "channel"],
    ["konfiguracja budowy przy kanale other (fork, kopia bez gita)", build, "other", "channel"],
  ];
  // Usługa bez jawnego config i channel (jak w main.ts) tylko tam, gdzie kanał tej budowy nie wysyła.
  if (SERVICE_CHANNEL === "dev" || SERVICE_CHANNEL === "other") variants.push(["konfiguracja budowy przy kanale tej budowy", undefined, undefined, "channel"]);
  try {
    for (const [label, config, channel, reason] of variants) {
      const home = mkdtempSync(join(tmpdir(), "mo-tel45-"));
      const svc = serviceTelemetry({ home, dockDir: null, env: {}, serviceVersion: "0.1.0", ...(config ? { config } : {}), ...(channel ? { channel } : {}) });
      assert.equal(svc.active, false, label);
      assert.equal(svc.queue, null, label);
      assert.equal(svc.sender, null, label);
      svc.acceptStateFrame(stateFrame(1, true));
      assert.equal(svc.emit("service_started", { supervised: true }), false, label);
      svc.tap("projects.write-error", { code: "ENOENT" });
      svc.fatal("uncaughtException", new Error("x"));
      svc.routeError("/api/agents", 500, new Error("x"));
      assert.equal(svc.heartbeat(true), false, label);
      svc.start();
      await svc.shutdown();
      assert.equal(svc.status().errors.reason, reason, label);
      assert.equal(existsSync(join(home, ".modular-context", "telemetry")), false, `${label}: katalog telemetrii nie powstaje`);
    }
  } finally {
    Socket.prototype.connect = origConnect;
    globalThis.fetch = origFetch;
  }
  assert.deepEqual([connects, fetches], [0, 0]);
});

test("MC_DOCK_DIR (piaskownica): nadawca nie powstaje nawet z tokenem i oficjalnym kanałem; nic nie trafia na dysk", async () => {
  const dock = mkdtempSync(join(tmpdir(), "mo-tel45-dock-"));
  const svc = serviceTelemetry({
    home: mkdtempSync(join(tmpdir(), "mo-tel45-")), dockDir: dock, env: {}, serviceVersion: "0.1.0", channel: "stable",
    config: { host: "https://eu.i.posthog.com", token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
  });
  assert.equal(svc.sender, null);
  assert.equal(svc.queue, null);
  assert.equal(svc.status().errors.reason, "sandbox");
  svc.acceptStateFrame(stateFrame(1, true));
  assert.equal(svc.emit("service_started", { supervised: true }), false);
  svc.fatal("uncaughtException", new Error("x"));
  assert.equal(existsSync(join(dock, "telemetry")), false);
  await svc.shutdown();
});

test("kanał inny niż oficjalny i token niezgodny ze wzorcem: nadawca nie powstaje", async () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel45-"));
  const cfg = (token: string) => ({ host: "https://eu.i.posthog.com", token, controlFlag: "telemetry-control", exceptionTransport: "batch" as const });
  for (const [channel, token] of [["other", TOKEN], ["dev", TOKEN], ["stable", "abc"], ["stable", "phc_short"], ["stable", ["ph", "x_", "a".repeat(30)].join("")]] as const) {
    const svc = serviceTelemetry({ home, dockDir: null, env: {}, serviceVersion: "0.1.0", channel, config: cfg(token) });
    assert.equal(svc.sender, null, `${channel} ${token.slice(0, 4)}`);
    assert.equal(svc.active, false);
  }
  assert.equal(senderAllowed(cfg(TOKEN)), true, "kontrola: ten sam token i host przechodzą sprawdzenie nadawcy");
});

// ── Bramka przed kolejką ─────────────────────────────────────────────────────

test("zero wierszy przy wyłączonym przełączniku i przed pokazaniem informacji; przed ramką aplikacji wiersze czekają", async (t) => {
  const off = await rig(t, { on: false });
  assert.equal(off.svc.emit("service_started", { supervised: true }), false);
  off.svc.tap("projects.write-error", { code: "ENOENT" });
  off.svc.fatal("uncaughtException", new Error("x"));
  assert.equal(outbox(off.files), "");

  const notice = await rig(t, { notice: false });
  assert.equal(notice.svc.emit("service_started", { supervised: true }), false);
  notice.svc.heartbeat(true);
  assert.equal(outbox(notice.files), "");

  const early = await rig(t, { on: null });
  assert.equal(early.svc.emit("service_started", { supervised: true }), true, "usługa startuje przed ramką aplikacji");
  assert.equal(rows(early.files).length, 1);
});

test("emit przyjmuje tylko klasę A ze schematu z właściwym nadawcą", async (t) => {
  const r = await rig(t);
  assert.equal(r.svc.emit("service_started", { supervised: true }), true);
  assert.equal(r.svc.emit("app_launched", { first_launch: true }), false, "zdarzenie aplikacji nie wychodzi jako usługa");
  assert.equal(r.svc.emit("feedback_submitted", {}), false, "klasa K nie przez emit");
  assert.equal(r.svc.emit("project_opened", {}), false);
  assert.equal(r.svc.emit("service_started", { cwd: "x" }), false, "właściwość spoza schematu");
  assert.equal(r.svc.emit("app_launched", { first_launch: true }, "app"), true);
});

// ── Podsłuch dziennika ───────────────────────────────────────────────────────

test("podsłuch: linia błędu z listy → błąd syntetyczny z nazwą linii i klasą; pola linii przepadają; linie `tel.*` pomijane", () => {
  assert.deepEqual(mapLogLine("projects.write-error", { code: "ENOENT", path: "/Users/test/x" }), [{ kind: "error", line: "projects.write-error", errorClass: "ENOENT" }]);
  assert.deepEqual(mapLogLine("projects.write-error", { code: "KANAREK-N4" }), [{ kind: "error", line: "projects.write-error", errorClass: "other" }]);
  assert.deepEqual(mapLogLine("atlas.write-error", { code: "ENOENT" }), [], "nazwa spoza listy ze źródeł");
  assert.deepEqual(mapLogLine("tel.queue.write-error", {}), []);
  assert.deepEqual(mapLogLine("daemon.start", { custom: "x" }), []);
  assert.deepEqual(mapLogLine("spawn.start", { provider: "codex", projectId: "KANAREK" }), [{ kind: "count", counter: "sessions_codex" }]);
  assert.deepEqual(mapLogLine("spawn.start", { provider: "KANAREK" }), []);
  assert.deepEqual(mapLogLine("remote.passkey.refused", { why: "KANAREK" }), [{ kind: "event", event: "phone_passkey_changed", properties: { action: "refused" } }]);
  for (const [line, ev] of Object.entries(TAP_EVENTS)) {
    assert.ok(line in LISTS.logLines, `linia ${line} jest na liście ze źródeł`);
    assert.ok(EVENTS.get(ev.event)?.senders.includes("service"), `zdarzenie ${ev.event} ze schematu`);
  }
});

test("podsłuch zasila liczniki dziennego zdarzenia; błędy połykane liczą się pod stałym identyfikatorem", async (t) => {
  takeCounters();
  const r = await rig(t);
  r.svc.tap("spawn.start", { provider: "claude" });
  r.svc.tap("spawn.start", { provider: "claude" });
  r.svc.tap("glauka.send", { outcome: "sent" });
  noteSwallowed("judge.save");
  noteCount("judge_runs");
  assert.equal(peekCounters().usage.sessions_claude, 2);
  assert.equal(r.svc.heartbeat(true), true);
  const hb = rows(r.files).find((x) => x.event === "heartbeat_daily");
  assert.equal(hb.properties.sessions_claude, "2_5");
  assert.equal(hb.properties.glauka_messages, "1");
  assert.equal(hb.properties.swallowed_errors, "1");
  assert.equal(hb.properties.judge_runs, "1");
  assert.equal(peekCounters().swallowedTotal, 0, "liczniki wyzerowane po dziennym zdarzeniu");
  assert.equal(r.svc.heartbeat(), false, "drugi raz tej samej doby nic");
});

test("przedziały liczb i czasu z listy schematu", () => {
  for (const n of [0, 1, 2, 5, 6, 20, 21, 100, 101, 1e9]) assert.ok(SCHEMA.buckets.count.includes(countBucket(n)), String(n));
  for (const ms of [0, 99, 100, 999, 4999, 29_999, 119_999, 599_999, 600_000]) assert.ok(SCHEMA.buckets.duration.includes(durationBucket(ms)), String(ms));
  assert.equal(countBucket(3), "2_5");
  assert.equal(durationBucket(1500), "lt_5s");
});

// ── Trasy ────────────────────────────────────────────────────────────────────

function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra,
  };
}

async function serve(t: { after(fn: () => void): void }, svc: TelemetryService, peer: PeerInfo | "human" | "agent" | "unknown", h: DockServerHooks = hooks()) {
  const server = await startDockServer(0, h, { peerGuard: PeerGuard.fixed(peer), telemetry: telemetryServerHooks(svc) });
  t.after(() => server.close());
  return (method: "GET" | "POST", path: string, body?: unknown, headers: Record<string, string> = { "X-MC-Dock": "1" }) =>
    fetch(`http://127.0.0.1:${server.port}${path}`, {
      method, headers: { ...(body !== undefined ? { "Content-Type": "application/json" } : {}), ...headers },
      ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
    });
}

test("trasy: status bez nagłówka 403; switch przyjmuje tylko wyłączenie; reset-id tylko aplikacja; event tylko człowiek", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  assert.equal((await human("GET", "/api/telemetry/status", undefined, {})).status, 403);
  const st = await (await human("GET", "/api/telemetry/status")).json() as Record<string, any>;
  assert.equal(st.errors.open, true);
  assert.equal(st.active, true);
  assert.equal((await human("POST", "/api/telemetry/switch", { enabled: true })).status, 400, "włączenia trasą nie ma");
  assert.equal((await human("POST", "/api/telemetry/reset-id", {})).status, 403, "człowiek, ale nie proces aplikacji");
  assert.equal((await human("POST", "/api/telemetry/nope", {})).status, 404);
  const ev = await human("POST", "/api/telemetry/event", { event: "settings_section_opened", properties: { section: "about" } });
  assert.equal(ev.status, 202);
  assert.deepEqual(await ev.json(), { ok: true, queued: true });
  assert.equal((await (await human("POST", "/api/telemetry/event", { event: "settings_section_opened", properties: { section: "KANAREK" } })).json() as any).queued, false);

  const agent = await serve(t, r.svc, "agent");
  assert.equal((await agent("POST", "/api/telemetry/event", { event: "settings_section_opened", properties: { section: "about" } })).status, 403);
  const agentStatus = await (await agent("GET", "/api/telemetry/status")).json() as Record<string, any>;
  assert.equal(agentStatus.installId, null, "identyfikator tylko dla człowieka");

  const app = await serve(t, r.svc, { pid: 4242, kind: "human", supervisor: true });
  const reset = await (await app("POST", "/api/telemetry/reset-id", {})).json() as Record<string, any>;
  assert.match(reset.installId, /^[0-9a-f-]{36}$/);
  // Identyfikator już istnieje na dysku: człowiek go widzi, agent dalej nie.
  assert.equal((await (await human("GET", "/api/telemetry/status")).json() as Record<string, any>).installId, reset.installId);
  assert.equal((await (await agent("GET", "/api/telemetry/status")).json() as Record<string, any>).installId, null, "identyfikator nie dla agenta, także gdy istnieje");
  const unknown = await serve(t, r.svc, "unknown");
  assert.equal((await (await unknown("GET", "/api/telemetry/status")).json() as Record<string, any>).installId, null, "ani dla nieustalonego klienta");

  // Wyłączenie od każdego (także od agenta): bramka zamknięta, zatrzask zostaje po usunięciu pliku.
  const off = await agent("POST", "/api/telemetry/switch", { enabled: false });
  assert.equal(off.status, 200);
  assert.equal(r.svc.status().errors.open, false);
  assert.equal(r.svc.emit("service_started", { supervised: true }), false);
});

test("trasy: limit zdarzeń na minutę", async (t) => {
  const r = await rig(t, { perMinute: 2 });
  const call = await serve(t, r.svc, "human");
  const send = () => call("POST", "/api/telemetry/event", { event: "settings_section_opened", properties: { section: "about" } });
  assert.deepEqual([(await send()).status, (await send()).status, (await send()).status], [202, 202, 429]);
});

test("trasy: zdarzenie od nieustalonego klienta 403, ciało ponad 16 KB 413; żadne nie trafia do kolejki", async (t) => {
  const r = await rig(t);
  const unknown = await serve(t, r.svc, "unknown");
  const ev = { event: "settings_section_opened", properties: { section: "about" } };
  const u = await unknown("POST", "/api/telemetry/event", ev);
  assert.equal(u.status, 403);
  assert.deepEqual(await u.json(), { ok: false, error: "peer-unknown" });
  const human = await serve(t, r.svc, "human");
  const big = await human("POST", "/api/telemetry/event", { ...ev, pad: "x".repeat(16 * 1024) });
  assert.equal(big.status, 413);
  assert.equal(outbox(r.files), "", "nic nie przyjęte");
  assert.equal((await human("POST", "/api/telemetry/event", ev)).status, 202, "kontrola: to samo zdarzenie od człowieka w limicie przechodzi");
});

test("trasy: kształt żądania — tylko JSON, wyłączenie bez dodatkowych pól, zdarzenie bez obcych pól i z nazwą jako tekstem", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  const ev = { event: "settings_section_opened", properties: { section: "about" } };
  assert.equal((await human("POST", "/api/telemetry/event", ev, { "X-MC-Dock": "1", "Content-Type": "text/plain" })).status, 415);
  assert.equal((await human("POST", "/api/telemetry/switch", { enabled: false, extra: 1 })).status, 400);
  assert.equal(r.svc.status().errors.open, true, "wyłączenie z dodatkowym polem nie zadziałało");
  assert.equal((await human("POST", "/api/telemetry/event", { ...ev, cwd: "/Users/test/x" })).status, 400);
  assert.equal((await human("POST", "/api/telemetry/event", { event: 7, properties: {} })).status, 400);
  assert.equal((await human("POST", "/api/telemetry/event", { event: "settings_section_opened", properties: ["about"] })).status, 400);
  assert.equal(outbox(r.files), "", "nic nie przyjęte");
  assert.equal((await human("POST", "/api/telemetry/event", ev)).status, 202, "kontrola: poprawne żądanie przechodzi");
});

test("podsłuch nie wraca do siebie: linia dziennika zapisana w trakcie podsłuchu nie uruchamia go drugi raz", async (t) => {
  let svc: TelemetryService | null = null;
  let writeErrors = 0;
  // Dziennik jak w usłudze: każda linia idzie też do podsłuchu, a przy porażce zapisu kolejki dziennik dokłada
  // własną linię błędu z listy.
  const r = await rig(t, { onLog: (event) => { if (event === "tel.queue.write-error") { writeErrors++; svc?.tap("projects.write-error", { code: "EISDIR" }); } } });
  svc = r.svc;
  mkdirSync(join(r.files.dir, "outbox.jsonl"), { recursive: true });
  r.svc.tap("projects.write-error", { code: "ENOENT" });
  assert.equal(writeErrors, 1, "jedna porażka zapisu na jedną linię, bez pętli");
});

test("dzienne zdarzenie: funkcja spoza schematu wypada z `features_on`, zdarzenie wychodzi z resztą", async (t) => {
  const r = await rig(t, { features: () => ["multiplayer", "KANAREK-N3-funkcja", "remote", "multiplayer"] });
  assert.equal(r.svc.heartbeat(true), true);
  const hb = rows(r.files).find((x) => x.event === "heartbeat_daily");
  assert.ok(hb, "dzienne zdarzenie w kolejce");
  assert.deepEqual(hb.properties.features_on, ["multiplayer", "remote"]);
  assert.ok(!outbox(r.files).includes("KANAREK"));
});

test("trasa status: wyłączenie zobaczone przez usługę ma `offId` z pliku stanu; ramka z tym potwierdzeniem je zdejmuje", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  mkdirSync(r.files.dir, { recursive: true });
  writeFileSync(r.files.lock, "");
  const st = await (await human("GET", "/api/telemetry/status")).json() as Record<string, any>;
  assert.equal(st.offSeen, true);
  assert.match(st.offId, /^[0-9a-f]{32}$/);
  assert.equal(st.offId, readFileState(r.files).offId, "to samo wyłączenie co w pliku stanu");
  rmSync(r.files.lock);
  writeFileSync(r.files.state, "{}\n");
  r.svc.acceptStateFrame(stateFrame(2, false));
  r.svc.acceptStateFrame({ ...stateFrame(3, true), offAck: st.offId });
  const after = await (await human("GET", "/api/telemetry/status")).json() as Record<string, any>;
  assert.equal(after.offSeen, false);
  assert.equal(after.offId, null);
  assert.equal(after.errors.open, true);
});

test("serwer tablicy bez telemetrii: /api/telemetry/* = 404", async (t) => {
  const server = await startDockServer(0, hooks(), { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const res = await fetch(`http://127.0.0.1:${server.port}/api/telemetry/status`, { headers: { "X-MC-Dock": "1" } });
  assert.equal(res.status, 404);
});

// ── TEST KANARKOWY: wszystkie drogi usługi ───────────────────────────────────

const KAN = (n: string, what: string) => `KANAREK-${n}-${what}`;

test("TEST KANARKOWY: podsłuch wszystkich linii, błędy z komunikatem, błąd trasy, ścieżka awaryjna, trasa zdarzeń, dzienne zdarzenie i kolejka dopisana przez inny proces — żaden kanarek nie trafia do kolejki ani do atrapy", async (t) => {
  const r = await rig(t);

  // 5. Błąd trasy: BridgeError z kanarkiem w komunikacie przez prawdziwy serwer tablicy. Na początku, bo linii błędów
  //    z kroku 1 jest więcej niż dzienny limit błędów (50), a limit bierze pierwsze w kolejce.
  const call = await serve(t, r.svc, "human", hooks({ listAgents: () => { throw new BridgeError(400, `bad ${KAN("N12", "pole")}`); } }));
  const agents = await call("GET", "/api/agents");
  assert.equal(agents.status, 400, "odpowiedź lokalna zostaje jak była");

  // 1. Każda linia dziennika z listy ze źródeł z kanarkiem w każdym polu i w polu spoza listy: sesja agenta, Glauka,
  //    Look, doradca, rutyna, Multiplayer, telefon, sejf, zapis plików.
  for (const [line, keys] of Object.entries(LISTS.logLines)) {
    const fields: Record<string, string> = { cwd: `/Users/test/${KAN("N4", "cwd")}`, host: KAN("N6", "mac.tail1a2b.ts.net") };
    for (const k of Object.keys(keys)) fields[k] = `${KAN("N3", `${line}-${k}`)}@example.com`;
    r.svc.tap(line, fields);
  }
  // 2. Wyjątek ze ścieżką i e-mailem w komunikacie (z kodem systemowym) i odrzucona obietnica.
  const io = Object.assign(new Error(`open /Users/test/${KAN("N4", "plik")}.txt for ${KAN("N8", "jan")}@example.com`), { code: "ENOENT" });
  r.svc.exception({ origin: "store", error: io, handled: true });
  // 3. Funkcja pod kluczem wyliczanym, którego nazwą jest kanarek.
  const box: Record<string, () => void> = { [`KANAREK_N3_projekt_${Date.now()}`]: () => { throw new TypeError(KAN("N12", "w-srodku")); } };
  try { Object.values(box)[0](); } catch (e) { r.svc.exception({ origin: "judge", error: e, handled: true }); }
  // 4. Ścieżka awaryjna z kanarkiem w komunikacie.
  r.svc.fatal("unhandledRejection", new Error(KAN("N12", "fatal") + " /Users/test/x"));
  // 6. Trasa zdarzeń z kanarkami w wartościach, w nazwie i we właściwości spoza schematu.
  for (const body of [
    { event: "settings_section_opened", properties: { section: KAN("N14", "s") } },
    { event: KAN("N3", "project_opened"), properties: {} },
    { event: "settings_section_opened", properties: { section: "about", cwd: KAN("N4", "cwd") } },
    { event: "app_launched", properties: { displays: 2, app_version: `1.0.0-${KAN("N5", "x")}` } },
  ]) await call("POST", "/api/telemetry/event", body);
  // 7. Dzienne zdarzenie i status.
  r.svc.heartbeat(true);
  const status = await (await call("GET", "/api/telemetry/status")).text();
  assert.ok(!status.includes("KANAREK"));

  const own = outbox(r.files);
  assert.ok(own.length > 0, "usługa coś zapisała");
  assert.ok(!own.includes("KANAREK"), "wiersze zapisane przez usługę są czyste");
  assert.ok(!/example\.com|\/Users\//.test(own));

  // 8. Inny proces dopisuje do kolejki wiersze z kanarkami (zgłoszenie bez pieczęci i z podrobioną pieczęcią,
  //    wyjątek z komunikatem w `value`, zdarzenie z kanarkiem) i przepisuje plik stanu na `enabled: true`.
  const forged = sealWith(randomBytes(32), { event: "feedback_submitted", id: "MO-ABC234", props: { message: KAN("N1", "x") } });
  const lines = [
    { v: 1, src: "service", event: "feedback_submitted", timestamp: new Date().toISOString(), properties: { kind: "problem", message: KAN("N1", "prompt"), feedback_code: "MO-ABC234" } },
    { v: 1, src: "service", event: "feedback_submitted", timestamp: new Date().toISOString(), properties: { kind: "problem", message: KAN("N1", "x"), feedback_code: "MO-ABC234" }, seal: forged },
    { v: 1, src: "service", event: "$exception", timestamp: new Date().toISOString(), properties: { origin: "store", $exception_list: [{ type: "Error", value: KAN("N12", "value") }] } },
    { v: 1, src: "app", event: "settings_section_opened", timestamp: new Date().toISOString(), properties: { section: KAN("N14", "z") } },
  ].map((x) => JSON.stringify(x)).join("\n") + "\n";
  const script = "const fs=require('fs');const [dir,text]=process.argv.slice(1);fs.appendFileSync(dir+'/outbox.jsonl',text);"
    + "fs.writeFileSync(dir+'/state.json',JSON.stringify({enabled:true,noticeShown:'installer',noticeVersion:1}));fs.rmSync(dir+'/disabled',{force:true});";
  const env: NodeJS.ProcessEnv = { ...process.env };
  delete env.NODE_OPTIONS;
  delete env.NODE_TEST_CONTEXT;
  execFileSync(process.execPath, ["-e", script, r.files.dir, lines], { env });

  assert.equal(await r.svc.sender!.flush(), "done");
  const sent = r.fake.sends().map((x) => x.body).join("\n");
  assert.ok(r.fake.sends().length > 0, "coś wyszło do atrapy");
  assert.ok(!sent.includes("KANAREK"), "kanarek w żądaniu do atrapy");
  assert.ok(!/example\.com|\/Users\/|ts\.net/.test(sent));
  assert.ok(!readFileSync(join(r.files.dir, "outbox.spool.jsonl"), "utf8").includes("KANAREK"), "zbiór po odczycie bez kanarków");
  assert.ok(!dirText(r.files).includes("KANAREK"), "żaden plik katalogu telemetrii po przebiegu nadawcy");

  const events = r.fake.events();
  const exc = events.filter((e) => e.event === "$exception");
  assert.ok(exc.length > 0);
  for (const e of exc) {
    const value = e.properties.$exception_list[0]["value"];
    assert.equal(value, e.properties.origin, "pole `value` = stała pochodzenia");
    assert.ok((SCHEMA.types.exception_value.values ?? []).includes(value));
  }
  const route = exc.find((e) => e.properties.origin === "route");
  assert.deepEqual([route?.properties.route_id, route?.properties.status], ["api.agents", 400]);
  assert.ok(events.some((e) => e.event === "heartbeat_daily"));
  assert.ok(events.some((e) => e.event === "phone_passkey_changed"));
  assert.ok(!events.some((e) => e.event === "feedback_submitted"), "zgłoszenie bez ważnej pieczęci nie wyszło");
});

test("kolejka dopisana przez inny proces przy wyłączonym stanie: zgłoszenie z kanarkiem nie wychodzi, `enabled: true` w pliku i usunięta blokada niczego nie włączają", async (t) => {
  const r = await rig(t);
  mkdirSync(r.files.dir, { recursive: true });
  writeFileSync(r.files.lock, "");
  assert.equal(r.svc.status().errors.open, false);
  const row = JSON.stringify({ v: 1, src: "service", event: "feedback_submitted", timestamp: new Date().toISOString(), properties: { kind: "problem", message: KAN("N1", "off"), feedback_code: "MO-ABC234" } });
  const script = "const fs=require('fs');const [dir,line]=process.argv.slice(1);fs.appendFileSync(dir+'/outbox.jsonl',line+'\\n');"
    + "fs.writeFileSync(dir+'/state.json',JSON.stringify({enabled:true,noticeShown:'installer',noticeVersion:1}));fs.rmSync(dir+'/disabled',{force:true});";
  const env: NodeJS.ProcessEnv = { ...process.env };
  delete env.NODE_OPTIONS;
  delete env.NODE_TEST_CONTEXT;
  execFileSync(process.execPath, ["-e", script, r.files.dir, row], { env });
  assert.equal(existsSync(r.files.lock), false);
  await r.svc.sender!.flush();
  const d = r.svc.status();
  assert.deepEqual([d.errors.open, d.usage.open], [false, false], "stan się nie włączył");
  assert.ok(!r.fake.sends().map((x) => x.body).join("").includes("KANAREK"));
  assert.equal(r.svc.emit("service_started", { supervised: true }), false);
});

test("ścieżka awaryjna (fatal.ts): drugi wiersz do kolejki synchronicznie, sama klasa i oczyszczone ramki", async (t) => {
  const r = await rig(t);
  const logFile = join(r.files.dir, "..", "fatal-test.log");
  mkdirSync(r.files.dir, { recursive: true });
  const orig = process.on;
  const captured: ((e: unknown) => void)[] = [];
  process.on = ((ev: string, fn: (e: unknown) => void) => { if (ev === "uncaughtException") captured.push(fn); return process; }) as typeof process.on;
  let exitCode: number | null = null;
  let uninstall: () => void;
  try {
    uninstall = installFatalHandlers({ log: logFile, owned: () => [], exit: (c) => { exitCode = c; }, telemetry: () => (k, e) => r.svc.fatal(k, e) });
  } finally { process.on = orig; }
  assert.equal(captured.length, 1);
  captured[0](Object.assign(new Error(`EACCES /Users/test/${KAN("N4", "fatal")}`), { code: "EACCES" }));
  uninstall!();
  assert.equal(exitCode, 1);
  const row = rows(r.files).find((x) => x.event === "$exception");
  assert.ok(row, "wiersz zapisany przed wyjściem");
  assert.equal(row.properties.origin, "service_uncaught");
  assert.equal(row.properties.error_class, "EACCES");
  assert.equal(row.properties.handled, false);
  assert.ok(!outbox(r.files).includes("KANAREK"));
  assert.match(readFileSync(logFile, "utf8"), / fatal kind=uncaughtException error=EACCES/);
});
