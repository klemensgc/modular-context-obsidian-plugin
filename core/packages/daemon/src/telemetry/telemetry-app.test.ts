/** Drogi aplikacji i strony tablicy do telemetrii usługi:
 *  - `$exception` zbudowany przez aplikację (wspólny wektor `app-exception-vector.json`) przechodzi trasę, kolejkę
 *    i walidator bez zmian, także jako wiersz dopisany do kolejki przez aplikację przy martwej usłudze;
 *  - błąd strony tablicy: skrypt strony wysyła wyłącznie klasę, plik z zamkniętej listy, linię i kolumnę; kanarek
 *    w komunikacie i w adresie pliku nie dochodzi ani do żądania, ani do kolejki; trasa przepuszcza pola przez listy;
 *  - stałe aplikacji (`TelemetrySchema.generated.swift`) są świeże względem schematu;
 *  - strażnik źródeł: pliki telemetrii aplikacji nie czytają opisu błędu.
 *
 *  Wyłącznie atrapa serwera na `127.0.0.1` z portem 0; token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import vm from "node:vm";
import { startDockServer, type DockServerHooks } from "../core/dock-server";
import { DOCK_PAGE_HTML } from "../core/dock-page";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { telemetryServerHooks } from "./routes";
import { TelemetryService } from "./service";
import { EVENTS, LISTS, SCHEMA, SWIFT_LISTS, narrowPattern } from "./schema";
import { scrubFrames } from "./scrub";
import { telemetryFiles, type TelemetryFiles } from "./state";
import { validateEvent } from "./validate";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");
const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");
const VECTOR = JSON.parse(readFileSync(join(root, "../shared/telemetry/app-exception-vector.json"), "utf8")) as {
  cases: { input: Record<string, unknown>; properties: Record<string, unknown> }[];
};

type Ctx = { after(fn: () => unknown): void };

async function rig(t: Ctx): Promise<{ svc: TelemetryService; files: TelemetryFiles; fake: FakeCollector }> {
  const fake = await new FakeCollector().listen();
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel6-")) });
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX, random: () => 0,
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
  });
  t.after(async () => { try { await svc.shutdown(); } finally { await fake.close(); } });
  svc.acceptStateFrame({ t: "telemetry.state", v: 1, n: 1, enabled: true, noticeShown: true, noticeVersion: SCHEMA.notice_version });
  svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: randomBytes(32).toString("base64url") });
  // Ramka stanu uruchamia przebieg nadawcy; po nim kolejka zostaje na dysku, dopóki test jej nie odczyta.
  await svc.sender!.flush();
  return { svc, files, fake };
}

function hooks(): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
  };
}

async function serve(t: Ctx, svc: TelemetryService, peer: PeerInfo | "human" | "agent" | "unknown") {
  const server = await startDockServer(0, hooks(), { peerGuard: PeerGuard.fixed(peer), telemetry: telemetryServerHooks(svc) });
  t.after(() => server.close());
  return (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body),
  });
}

const outboxText = (f: TelemetryFiles) => (existsSync(join(f.dir, "outbox.jsonl")) ? readFileSync(join(f.dir, "outbox.jsonl"), "utf8") : "");
const outboxRows = (f: TelemetryFiles) => outboxText(f).split("\n").filter(Boolean).map((l) => JSON.parse(l));

// ── `$exception` z aplikacji ────────────────────────────────────────────────

test("schemat: `$exception` ma nadawcę `app`, miejsca błędów i kod w zakresie", () => {
  const def = EVENTS.get("$exception")!;
  assert.deepEqual(def.senders, ["service", "app"]);
  assert.ok(((def.properties.site as { values: string[] }).values).includes("status_probe"));
  assert.equal(def.properties.error_code.type, "int");
});

test("wektor aplikacji: każde `$exception` przechodzi walidator bez zmian", () => {
  assert.ok(VECTOR.cases.length >= 3);
  for (const c of VECTOR.cases) {
    const r = validateEvent({ event: "$exception", distinct_id: "00000000-0000-4000-8000-000000000000", timestamp: "2026-01-01T00:00:00.000Z", properties: c.properties }, { ctx: CTX, src: "app" });
    assert.ok(r.ok, JSON.stringify(r));
  }
});

const ENV = (event: string, properties: Record<string, unknown>) =>
  ({ event, distinct_id: "00000000-0000-4000-8000-000000000000", timestamp: "2026-01-01T00:00:00.000Z", properties });

test("listy usługi i aplikacji osobno: nazwa funkcji z jednego języka nie przechodzi w ramce drugiego, klasa błędu aplikacji nie przechodzi u usługi i odwrotnie", () => {
  const swiftOnlyFn = SWIFT_LISTS.functionNames.find((n) => n.length >= 6 && !LISTS.functionNames.includes(n))!;
  const tsOnlyFn = LISTS.functionNames.find((n) => n.length >= 6 && !SWIFT_LISTS.functionNames.includes(n))!;
  assert.ok(swiftOnlyFn && tsOnlyFn);
  // Czyściciel ramek: nazwa spoza listy języka ramki = `<fn>`.
  assert.equal(scrubFrames([{ function: swiftOnlyFn, filename: "dockd.cjs" }], "javascript")[0].function, "<fn>");
  assert.equal(scrubFrames([{ function: tsOnlyFn, filename: "moduleONE" }], "swift")[0].function, "<fn>");
  assert.equal(scrubFrames([{ function: swiftOnlyFn, filename: "moduleONE" }], "swift")[0].function, swiftOnlyFn, "kontrola");
  assert.equal(scrubFrames([{ function: tsOnlyFn, filename: "dockd.cjs" }], "javascript")[0].function, tsOnlyFn, "kontrola");

  // Walidator: ramka aplikacji (lang swift) z nazwą usługi i ramka usługi (lang javascript) z nazwą aplikacji.
  const crash = VECTOR.cases[1].properties as Record<string, any>;
  const withFn = (lang: string, fn: string) => ({ ...crash, $exception_list: [{ ...crash.$exception_list[0],
    stacktrace: { type: "raw", frames: [{ platform: "custom", lang, function: fn, filename: lang === "swift" ? "moduleONE" : "dockd.cjs", in_app: true }] } }] });
  assert.ok(validateEvent(ENV("$exception", withFn("swift", swiftOnlyFn)), { ctx: CTX, src: "app" }).ok, "kontrola");
  assert.deepEqual(validateEvent(ENV("$exception", withFn("swift", tsOnlyFn)), { ctx: CTX, src: "app" }),
    { ok: false, rule: "type.generated_list", path: "properties.$exception_list[0].stacktrace.frames[0].function" });
  assert.equal((validateEvent(ENV("$exception", withFn("javascript", swiftOnlyFn)), { ctx: CTX, src: "app" }) as { rule?: string }).rule, "type.generated_list");

  // Klasy błędów: domena Apple tylko od aplikacji, kod błędu Node tylko od usługi.
  assert.ok(SWIFT_LISTS.errorClasses.includes("NSCocoaErrorDomain") && !LISTS.errorClasses.includes("NSCocoaErrorDomain"));
  assert.ok(LISTS.errorClasses.includes("EACCES") && !SWIFT_LISTS.errorClasses.includes("EACCES"));
  const handled = VECTOR.cases[0].properties as Record<string, any>;
  const withClass = (c: string) => ({ ...handled, error_class: c, $exception_list: [{ ...handled.$exception_list[0], type: c }] });
  assert.ok(validateEvent(ENV("$exception", withClass("NSCocoaErrorDomain")), { ctx: CTX, src: "app" }).ok, "kontrola");
  assert.ok(validateEvent(ENV("$exception", withClass("EACCES")), { ctx: CTX, src: "service" }).ok, "kontrola");
  assert.equal((validateEvent(ENV("$exception", withClass("EACCES")), { ctx: CTX, src: "app" }) as { rule?: string }).rule, "type.generated_list");
  assert.equal((validateEvent(ENV("$exception", withClass("NSCocoaErrorDomain")), { ctx: CTX, src: "service" }) as { rule?: string }).rule, "type.generated_list");
  // Bez podanego nadawcy liczy się `component` koperty, a bez niego usługa.
  assert.ok(validateEvent(ENV("$exception", { ...withClass("NSCocoaErrorDomain"), component: "app" }), { ctx: CTX }).ok);
  assert.equal((validateEvent(ENV("$exception", withClass("NSCocoaErrorDomain")), { ctx: CTX }) as { rule?: string }).rule, "type.generated_list");
});

test("listy przez kolejkę: wiersz aplikacji z klasą usługi i wiersz usługi z klasą aplikacji wypadają przy odczycie", async (t) => {
  const r = await rig(t);
  mkdirSync(r.files.dir, { recursive: true });
  const handled = VECTOR.cases[0].properties as Record<string, any>;
  const withClass = (c: string) => ({ ...handled, error_class: c, $exception_list: [{ ...handled.$exception_list[0], type: c }] });
  const row = (src: string, c: string) => JSON.stringify({ v: 1, src, event: "$exception", timestamp: new Date().toISOString(), properties: withClass(c) }) + "\n";
  appendFileSync(join(r.files.dir, "outbox.jsonl"), row("app", "EACCES") + row("service", "NSCocoaErrorDomain") + row("app", "NSCocoaErrorDomain"));
  const ready = r.svc.queue!.load();
  assert.equal(ready.length, 1);
  assert.equal(ready[0].clean.properties.error_class, "NSCocoaErrorDomain");
  assert.equal(r.svc.queue!.stats().rejectedBy.schema, 2);
});

test("wersja: liczby i wyłącznie alpha, beta, rc jako przedrostek wydania; dowolne słowo = odrzucenie", () => {
  const re = narrowPattern("version")!;
  for (const v of ["1.0.0", "1.0", "1.0.0-beta.5", "1.0.0-rc.2", "0.46.0-alpha.3"]) assert.ok(re.test(v), v);
  for (const v of ["1.0.0-user.1", "1.0.0-kanarek.1", "1.0.0-Beta.1", "1.0.0-beta", "v1.0.0"]) assert.ok(!re.test(v), v);
  assert.ok(validateEvent(ENV("app_launched", { first_launch: true, app_version: "1.0.0-beta.5" }), { ctx: CTX, src: "app" }).ok, "kontrola");
  assert.equal((validateEvent(ENV("app_launched", { first_launch: true, app_version: "1.0.0-user.1" }), { ctx: CTX, src: "app" }) as { ok: boolean }).ok, false);
});

test("wektor aplikacji: trasą `event` i jako wiersz kolejki od aplikacji trafia do kolejki bez zmian", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  for (const c of VECTOR.cases) {
    const res = await human("/api/telemetry/event", { event: "$exception", properties: c.properties });
    assert.equal(res.status, 202);
    assert.deepEqual(await res.json(), { ok: true, queued: true });
  }
  const viaRoute = outboxRows(r.files);
  assert.equal(viaRoute.length, VECTOR.cases.length);
  for (const [i, c] of VECTOR.cases.entries()) {
    assert.equal(viaRoute[i].src, "app");
    assert.deepEqual(viaRoute[i].properties, c.properties);
  }
  // Martwa usługa: aplikacja dopisuje wiersz sama; usługa po starcie przyjmuje go przy odczycie.
  appendFileSync(join(r.files.dir, "outbox.jsonl"), JSON.stringify({ v: 1, src: "app", event: "$exception", timestamp: new Date().toISOString(), properties: VECTOR.cases[1].properties }) + "\n");
  const ready = r.svc.queue!.load();
  assert.equal(ready.filter((x) => x.clean.event === "$exception" && x.clean.src === "app").length, VECTOR.cases.length + 1);
  assert.deepEqual(ready[ready.length - 1].clean.properties, VECTOR.cases[1].properties, "czyściciel i walidator przy odczycie nie zmieniają kontraktu");
  assert.equal(r.svc.queue!.stats().rejected, 0);
});

test("aplikacja: `$exception` z komunikatem albo ścieżką w którymkolwiek polu nie trafia do kolejki", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  const base = VECTOR.cases[0].properties as Record<string, any>;
  const bad: Record<string, unknown>[] = [
    { ...base, error_class: "KANAREK-N12 /Users/x" },
    { ...base, site: "KANAREK-N12" },
    { ...base, $exception_list: [{ ...base.$exception_list[0], value: "KANAREK-N12 failed at /Users/x" }] },
    { ...base, message: "KANAREK-N12" },
    { ...base, error_code: 2 ** 40 },
  ];
  for (const p of bad) {
    const res = await human("/api/telemetry/event", { event: "$exception", properties: p });
    assert.equal(((await res.json()) as { queued: boolean }).queued, false, JSON.stringify(p).slice(0, 80));
  }
  assert.ok(!outboxText(r.files).includes("KANAREK"));
});

// ── Strona tablicy ──────────────────────────────────────────────────────────

function pageScript(): string {
  const m = /<script id="tel-errors">([\s\S]*?)<\/script>/.exec(DOCK_PAGE_HTML);
  assert.ok(m, "skrypt błędów strony w tablicy");
  return m![1];
}

/** Skrypt strony w piaskownicy `vm` z atrapą okna; zwraca nadawcę zdarzeń i przechwycone żądania. */
function runPage(surface: boolean) {
  const listeners: Record<string, ((ev: unknown) => void)[]> = {};
  const calls: { url: string; init: { body: string; headers: Record<string, string> } }[] = [];
  const window: Record<string, unknown> = {
    addEventListener: (n: string, f: (ev: unknown) => void) => { (listeners[n] ??= []).push(f); },
  };
  const document = { documentElement: { getAttribute: (n: string) => (surface && n === "data-surface" ? "window" : null) } };
  const ctx = vm.createContext({
    window, document, URL, JSON, Object, Math, String,
    location: { href: "http://127.0.0.1:47823/?k=ABC", origin: "http://127.0.0.1:47823" },
    fetch: (url: string, init: { body: string; headers: Record<string, string> }) => { calls.push({ url, init }); return Promise.resolve({}); },
  });
  vm.runInContext(pageScript(), ctx);
  const fire = (name: string, ev: unknown) => { for (const f of listeners[name] ?? []) f(ev); };
  return { fire, calls };
}

test("strona tablicy: błąd z kanarkiem w komunikacie i w adresie pliku → żądanie tylko z klasą, plikiem z listy, linią i kolumną", () => {
  const p = runPage(true);
  const err = { name: "TypeError", message: "KANAREK-N12 cannot read /Users/x/KANAREK-N4/x", stack: "TypeError: KANAREK-N12\n    at f (http://127.0.0.1:47823/?k=KANAREK-N10:1:2)" };
  p.fire("error", { error: err, filename: "http://127.0.0.1:47823/?k=KANAREK-N10", lineno: 120, colno: 7, message: "KANAREK-N12" });
  p.fire("error", { error: { name: "KANAREK N3 name" }, filename: "http://127.0.0.1:47823/assets/KANAREK-N4.js", lineno: -1, colno: 1.5 });
  p.fire("error", { error: null, filename: "https://example.invalid/KANAREK-N13.js", lineno: 3, colno: 4 });
  p.fire("unhandledrejection", { reason: Object.assign(new Error("KANAREK-N12"), { name: "RangeError" }) });
  assert.equal(p.calls.length, 4);
  for (const c of p.calls) {
    assert.equal(c.url, "/api/telemetry/board-error");
    assert.equal(c.init.headers["X-MC-Dock"], "1");
    assert.ok(!c.init.body.includes("KANAREK"), c.init.body);
    assert.deepEqual(Object.keys(JSON.parse(c.init.body)).sort(), ["col", "error_class", "file", "line"]);
  }
  assert.deepEqual(p.calls.map((c) => JSON.parse(c.init.body)), [
    { error_class: "TypeError", file: "board.html", line: 120, col: 7 },
    { error_class: "other", file: "other", line: 0, col: 0 },
    { error_class: "other", file: "other", line: 3, col: 4 },
    { error_class: "RangeError", file: "other", line: 0, col: 0 },
  ]);
});

test("strona tablicy: poza powierzchnią aplikacji (bez `data-surface`) nic nie wychodzi; najwyżej 20 zgłoszeń na załadowanie", () => {
  const off = runPage(false);
  off.fire("error", { error: new Error("x"), filename: "http://127.0.0.1:47823/", lineno: 1, colno: 1 });
  assert.equal(off.calls.length, 0);
  const on = runPage(true);
  for (let i = 0; i < 30; i++) on.fire("error", { error: new Error("x"), filename: "http://127.0.0.1:47823/", lineno: i, colno: 1 });
  assert.equal(on.calls.length, 20);
});

test("strona tablicy: plik tylko z własnego źródła, klasa do 41 znaków, linia i kolumna w zakresie; getter, który rzuca, daje `other`", () => {
  const p = runPage(true);
  p.fire("error", { error: { name: "TypeError" }, filename: "https://example.invalid/", lineno: 1, colno: 1 });
  p.fire("error", { error: { name: "A".repeat(42) }, filename: "http://127.0.0.1:47823/", lineno: 1_000_001, colno: 100_001 });
  p.fire("error", { error: { name: "A".repeat(41) }, filename: "http://127.0.0.1:47823/", lineno: 1_000_000, colno: 100_000 });
  p.fire("error", { error: { get name() { throw new Error("KANAREK-N12"); } }, filename: "", lineno: 1, colno: 1 });
  assert.deepEqual(p.calls.map((c) => JSON.parse(c.init.body)), [
    { error_class: "TypeError", file: "other", line: 1, col: 1 },
    { error_class: "other", file: "board.html", line: 0, col: 0 },
    { error_class: "A".repeat(41), file: "board.html", line: 1_000_000, col: 100_000 },
    { error_class: "other", file: "other", line: 1, col: 1 },
  ]);
});

test("trasa `board-error`: plik spoza plików strony = `other`, liczby spoza zakresu wypadają, limit zgłoszeń na minutę", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  for (const b of [{ error_class: "TypeError", file: "dockd.cjs", line: 2_000_000, col: -1 }, { error_class: "TypeError", file: "board.html", line: 3.5, col: 100_001 }]) {
    assert.equal((await human("/api/telemetry/board-error", b)).status, 202);
  }
  const rows = outboxRows(r.files);
  assert.equal(rows.length, 2);
  assert.deepEqual(rows.map((x) => x.properties.$exception_list[0].stacktrace.frames[0]), [
    { platform: "custom", lang: "javascript", function: "<fn>", filename: "other", in_app: false },
    { platform: "custom", lang: "javascript", function: "<fn>", filename: "board.html", in_app: true },
  ]);
  let limited = 0;
  for (let i = 0; i < 70; i++) if ((await human("/api/telemetry/board-error", { error_class: "TypeError" })).status === 429) limited++;
  assert.equal(limited, 70 - (60 - 2));
});

test("trasa `board-error`: pola tylko przez listy, kanarek nie trafia do kolejki; agent i nieustalony klient = 403", async (t) => {
  const r = await rig(t);
  const human = await serve(t, r.svc, "human");
  const page = runPage(true);
  page.fire("error", { error: { name: "TypeError", message: "KANAREK-N12" }, filename: "http://127.0.0.1:47823/?k=KANAREK-N10", lineno: 5, colno: 9 });
  const fromPage = await human("/api/telemetry/board-error", JSON.parse(page.calls[0].init.body));
  assert.equal(fromPage.status, 202);
  assert.deepEqual(await fromPage.json(), { ok: true, queued: true });
  const hostile = await human("/api/telemetry/board-error", { error_class: "KANAREK-N12 /Users/x", file: "http://127.0.0.1/?k=KANAREK-N10", line: "KANAREK", col: 2 ** 40 });
  assert.equal(hostile.status, 202);
  assert.equal((await human("/api/telemetry/board-error", { error_class: "TypeError", message: "KANAREK-N12" })).status, 400, "pole spoza listy");
  const agent = await serve(t, r.svc, "agent");
  const fromAgent = await agent("/api/telemetry/board-error", { error_class: "TypeError" });
  assert.equal(fromAgent.status, 403);
  assert.deepEqual(await fromAgent.json(), { ok: false, error: "agent-caller" });
  const unknown = await serve(t, r.svc, "unknown");
  const fromUnknown = await unknown("/api/telemetry/board-error", { error_class: "TypeError" });
  assert.equal(fromUnknown.status, 403);
  assert.deepEqual(await fromUnknown.json(), { ok: false, error: "peer-unknown" });

  const text = outboxText(r.files);
  assert.ok(!text.includes("KANAREK"), text);
  const rows = outboxRows(r.files);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].properties.origin, "board_page");
  assert.equal(rows[0].properties.error_class, "TypeError");
  assert.deepEqual(rows[0].properties.$exception_list[0].stacktrace.frames[0], { platform: "custom", lang: "javascript", function: "<fn>", filename: "board.html", lineno: 5, colno: 9, in_app: true });
  assert.equal(rows[1].properties.error_class, "other");
  assert.equal(rows[1].properties.$exception_list[0].stacktrace.frames[0].filename, "other");
  assert.equal(rows[1].properties.$exception_list[0].value, "board_page");
});

// ── Stałe aplikacji i strażnik źródeł ────────────────────────────────────────

test("listy z kodu Swift (lists.swift.json): tylko nazwy bez spacji i ukośników, posortowane, bez duplikatów", () => {
  const sw = JSON.parse(readFileSync(join(root, "src/telemetry/lists.swift.json"), "utf8")) as { functionNames: string[]; errorClasses: string[] };
  assert.ok(sw.functionNames.length > 500 && sw.errorClasses.length > 10);
  for (const [name, xs, re] of [["functionNames", sw.functionNames, /^[\w$]{1,80}$/], ["errorClasses", sw.errorClasses, /^\w{1,40}$/]] as const) {
    assert.deepEqual(xs, [...new Set(xs)].sort(), `${name}: posortowane i bez duplikatów`);
    for (const x of xs) assert.match(x, re, `${name}: ${x}`);
  }
  assert.ok(sw.errorClasses.includes("DockPathsError") && sw.functionNames.includes("TelemetryClient"));
});


test("skaner kodu Swift: nazwy z komentarzy i napisów nie trafiają na listy; typ błędu tylko przy zgodności z `Error`", () => {
  const dir = mkdtempSync(join(tmpdir(), "mo-tel6-swift-"));
  writeFileSync(join(dir, "A.swift"), [
    "// func HiddenInLineComment() {}",
    "/* func HiddenInBlock() {} struct HiddenBlockError: Error {} */",
    'let s = "func HiddenInString() struct HiddenStringError: Error {"',
    'let m = """',
    "func HiddenInMultiline() {}",
    '"""',
    "func visibleFunction() {}",
    "struct VisibleError: Error {}",
    "enum VisibleCodeError: Int, LocalizedError { case a }",
    "final class NotAnError: NSObject {}",
  ].join("\n"));
  writeFileSync(join(dir, "B.generated.swift"), "func HiddenGenerated() {}\n");
  const script = `import(${JSON.stringify(join(root, "scripts/gen-telemetry-lists.mjs"))}).then((m) => { const r = m.scanSwift(${JSON.stringify(dir)}); console.log(JSON.stringify({ fns: [...r.fns], errors: [...r.errors] })); });`;
  const out = spawnSync(process.execPath, ["--input-type=module", "-e", script], { encoding: "utf8", timeout: 60_000, env: { ...process.env, MC_DAEMON_ROOT: root } });
  assert.equal(out.status, 0, out.stderr);
  const got = JSON.parse(out.stdout.trim().split("\n").pop()!) as { fns: string[]; errors: string[] };
  for (const n of ["visibleFunction", "VisibleError", "VisibleCodeError", "NotAnError"]) assert.ok(got.fns.includes(n), n);
  assert.deepEqual(got.errors.sort(), ["VisibleCodeError", "VisibleError"]);
  for (const n of [...got.fns, ...got.errors]) assert.ok(!n.startsWith("Hidden"), n);
});

test("stałe aplikacji są świeże (gen-telemetry-swift.mjs --check)", () => {
  const r = spawnSync(process.execPath, [join(root, "scripts/gen-telemetry-swift.mjs"), "--check"], { encoding: "utf8", env: { ...process.env, MC_DAEMON_ROOT: root } });
  assert.equal(r.status, 0, r.stderr);
});

test("generatory z --check niczego nie zapisują i wykrywają nieaktualny lists.swift.json", () => {
  // Kopia układu repo: core/packages/daemon (listy), core/packages/shared (schemat), apps/macos/Sources (kod aplikacji).
  const repo = mkdtempSync(join(tmpdir(), "mo-gen-check-"));
  const daemon = join(repo, "core/packages/daemon");
  const sources = join(repo, "apps/macos/Sources");
  mkdirSync(join(daemon, "src/telemetry"), { recursive: true });
  mkdirSync(join(repo, "core/packages/shared/telemetry"), { recursive: true });
  mkdirSync(join(sources, "MOCore/Telemetry"), { recursive: true });
  writeFileSync(join(repo, "core/packages/shared/telemetry/schema.json"), readFileSync(join(root, "../shared/telemetry/schema.json")));
  writeFileSync(join(sources, "A.swift"), "func firstName() {}\n");
  const env = { ...process.env, MC_DAEMON_ROOT: daemon };
  const run = (script: string, ...args: string[]) =>
    spawnSync(process.execPath, [join(root, "scripts", script), ...args], { encoding: "utf8", timeout: 60_000, env });
  const lists = join(daemon, "src/telemetry/lists.swift.json");
  const consts = join(sources, "MOCore/Telemetry/TelemetrySchema.generated.swift");
  // Brak pliku: --check kończy kodem 1 i pliku nie tworzy.
  assert.equal(run("gen-telemetry-lists.mjs", "--swift", "--check").status, 1);
  assert.ok(!existsSync(lists), "--swift --check nie może zapisać listy");
  assert.equal(run("gen-telemetry-lists.mjs", "--swift").status, 0);
  assert.equal(run("gen-telemetry-swift.mjs").status, 0);
  assert.equal(run("gen-telemetry-lists.mjs", "--swift", "--check").status, 0);
  assert.equal(run("gen-telemetry-swift.mjs", "--check").status, 0);
  // Nowa funkcja w aplikacji: oba --check widzą nieaktualną listę i żaden niczego nie zapisuje.
  writeFileSync(join(sources, "B.swift"), "func secondName() {}\n");
  const before = [readFileSync(lists, "utf8"), readFileSync(consts, "utf8")];
  const a = run("gen-telemetry-lists.mjs", "--swift", "--check");
  assert.equal(a.status, 1, a.stdout);
  const b = run("gen-telemetry-swift.mjs", "--check");
  assert.equal(b.status, 1, b.stdout);
  assert.match(b.stderr, /lists\.swift\.json is stale/);
  assert.deepEqual([readFileSync(lists, "utf8"), readFileSync(consts, "utf8")], before);
  rmSync(repo, { recursive: true, force: true });
});

function swiftFiles(dir: string, acc: string[] = []): string[] {
  let names: string[];
  try { names = readdirSync(dir); } catch { return acc; }
  for (const n of names) {
    const p = join(dir, n);
    if (statSync(p).isDirectory()) swiftFiles(p, acc);
    else if (n.endsWith(".swift")) acc.push(p);
  }
  return acc;
}

test("strażnik źródeł aplikacji: pliki telemetrii nie czytają opisu błędu; wywołania telemetrii nie składają napisów z błędu", (t) => {
  const tel = [join(repo, "apps/macos/Sources/MOCore/Telemetry"), join(repo, "apps/macos/Sources/moduleONE/Telemetry")];
  if (!existsSync(tel[0])) return t.skip("brak drzewa aplikacji obok pakietu");
  const forbidden = [/"\\\(\s*error\s*\)"/, /\blocalizedDescription\b/, /String\(\s*describing:\s*error\s*\)/, /String\(\s*reflecting:/, /\.debugDescription\b/];
  const files = tel.flatMap((d) => swiftFiles(d));
  assert.ok(files.length >= 6, files.map((f) => relative(repo, f)).join(","));
  for (const f of files) {
    const text = readFileSync(f, "utf8").split("\n").filter((l) => !/^\s*\/\//.test(l)).join("\n");
    for (const re of forbidden) assert.ok(!re.test(text), `${relative(repo, f)}: ${re}`);
  }
  const calls = swiftFiles(join(repo, "apps/macos/Sources")).flatMap((f) =>
    readFileSync(f, "utf8").split("\n").filter((l) => /\bTelemetry\.(emit|noteError)\(/.test(l)).map((l) => [relative(repo, f), l] as const));
  assert.ok(calls.length >= 5, `punkty emisji w aplikacji: ${calls.length}`);
  for (const [f, l] of calls) {
    for (const re of forbidden) assert.ok(!re.test(l), `${f}: ${l.trim()}`);
    assert.ok(!/"[^"]*\\\(/.test(l), `${f}: napis składany w wywołaniu telemetrii: ${l.trim()}`);
  }
});

test("katalog kolejki aplikacji: wiersz klasy A od aplikacji bez schematowego nadawcy wypada przy odczycie", async (t) => {
  const r = await rig(t);
  mkdirSync(r.files.dir, { recursive: true });
  appendFileSync(join(r.files.dir, "outbox.jsonl"), JSON.stringify({ v: 1, src: "app", event: "service_started", timestamp: new Date().toISOString(), properties: { supervised: true } }) + "\n");
  r.svc.queue!.load();
  assert.equal(r.svc.queue!.stats().rejectedBy.sender, 1);
});
