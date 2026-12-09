/** Błędy usługi jako `$exception` (errors.ts) i domknięcia części usługowej: kontrakt na zapisanym przykładzie dla
 *  paczki i pojedynczego adresu, pole `value` czytane po nazwie, ramki pod kluczem wyliczanym, odcisk niezależny od
 *  wersji i numerów linii, końcowa walidacja koperty, limit rozmiaru pliku kolejki, identyfikator przy zamkniętej
 *  bramce. Wyłącznie atrapa serwera na `127.0.0.1` z portem 0. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, truncateSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import example from "./testdata/posthog-exception-example.json";
import { BridgeError } from "../core/control-bridge";
import { buildExceptionProperties, exceptionFingerprint, stackFrames } from "./errors";
import { TelemetryControl } from "./control";
import { TelemetryQueue } from "./queue";
import { TelemetrySender } from "./sender";
import { TelemetryService } from "./service";
import { TelemetrySeal } from "./seal";
import { LISTS, SCHEMA } from "./schema";
import { telemetryFiles, type TelemetryFiles } from "./state";
import { validateEvent } from "./validate";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");
const KNOWN = LISTS.functionNames.filter((n) => n.length >= 6).slice(0, 4);
const UUID = "0f8e2a4c-1b3d-4e5f-8a9b-0c1d2e3f4a5b";

function stateFrame(n: number, enabled: boolean) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown: true, noticeVersion: SCHEMA.notice_version };
}

/** Usługa z atrapą serwera; sprzątanie przez `t.after`, także gdy test padnie w połowie. */
async function rig(t: { after(fn: () => unknown): void }, transport: "batch" | "single" = "batch", common?: () => Record<string, unknown>) {
  const fake = await new FakeCollector().listen();
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel5-")) });
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX, random: () => 0,
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: transport },
    common: common ?? (() => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" })),
  });
  t.after(async () => { try { await svc.shutdown(); } finally { await fake.close(); } });
  svc.acceptStateFrame(stateFrame(1, true));
  svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: randomBytes(32).toString("base64url") });
  return { svc, fake, files };
}

const outboxText = (f: TelemetryFiles) => (existsSync(join(f.dir, "outbox.jsonl")) ? readFileSync(join(f.dir, "outbox.jsonl"), "utf8") : "");

/** Ten sam kształt co w przykładzie: każdy klucz naszego obiektu istnieje w przykładzie z tym samym typem JS,
 *  a klucze wymagane są obecne. */
function sameShape(ours: any, ex: any, path: string, required: string[] = []): void {
  assert.equal(typeof ours, typeof ex, `${path}: typ`);
  assert.equal(Array.isArray(ours), Array.isArray(ex), `${path}: lista`);
  for (const k of required) assert.ok(k in ours, `${path}: brak wymaganego ${k}`);
  if (ours && typeof ours === "object" && !Array.isArray(ours)) {
    for (const [k, v] of Object.entries(ours)) {
      assert.ok(k in ex, `${path}.${k}: pole nieznane w przykładzie`);
      if (v && typeof v === "object" && !Array.isArray(v)) sameShape(v, ex[k], `${path}.${k}`);
      else assert.equal(typeof v, typeof ex[k], `${path}.${k}: typ`);
    }
  }
}

function checkExceptionContract(props: any, exProps: any): void {
  const item = props.$exception_list[0];
  const exItem = exProps.$exception_list[0];
  sameShape(item.mechanism, exItem.mechanism, "mechanism");
  for (const k of example.required.exception) assert.ok(k in item, `wyjątek: brak ${k}`);
  for (const [k, v] of Object.entries(item)) {
    assert.ok(k in exItem, `wyjątek: pole ${k} spoza przykładu`);
    assert.equal(typeof v, typeof exItem[k], `wyjątek: typ ${k}`);
  }
  assert.equal(item.value, props.origin, "`value` = stała pochodzenia, nigdy komunikat");
  if (item.stacktrace) {
    assert.equal(item.stacktrace.type, exItem.stacktrace.type);
    for (const f of item.stacktrace.frames) {
      for (const k of example.required.frame) assert.ok(k in f, `ramka: brak ${k}`);
      for (const [k, v] of Object.entries(f)) {
        assert.ok(k in exItem.stacktrace.frames[0], `ramka: pole ${k} spoza przykładu`);
        assert.equal(typeof v, typeof exItem.stacktrace.frames[0][k], `ramka: typ ${k}`);
      }
      assert.equal(f.platform, "custom");
    }
  }
  assert.equal(typeof props.$exception_fingerprint, typeof exProps.$exception_fingerprint);
}

test("kontrakt `$exception` na zapisanym przykładzie: paczka (`/batch/`)", async (t) => {
  const r = await rig(t, "batch");
  const err = Object.assign(new Error("open /Users/test/a"), { code: "ENOENT" });
  assert.ok(r.svc.exception({ origin: "store", error: err, handled: true }));
  assert.equal(await r.svc.sender!.flush(), "done");
  const req = r.fake.sends().find((x) => x.url === "/batch/")!;
  assert.ok(req, "paczka wyszła");
  const keys = Object.keys(req.json).sort();
  assert.deepEqual(keys, Object.keys(example.batch).sort());
  const ev = req.json.batch.find((e: any) => e.event === "$exception");
  for (const k of Object.keys(example.batch.batch[0])) assert.ok(k in ev, `zdarzenie w paczce: brak ${k}`);
  assert.equal(typeof ev.distinct_id, "string");
  checkExceptionContract(ev.properties, example.batch.batch[0].properties);
});

test("kontrakt `$exception` na zapisanym przykładzie: pojedynczy adres (`/i/v0/e/`)", async (t) => {
  const r = await rig(t, "single");
  const err = Object.assign(new Error("open /Users/test/a"), { code: "ENOENT" });
  assert.ok(r.svc.exception({ origin: "store", error: err, handled: true }));
  assert.equal(await r.svc.sender!.flush(), "done");
  const req = r.fake.sends().find((x) => x.url === "/i/v0/e/")!;
  assert.ok(req, "wyjątek poszedł pojedynczo");
  for (const k of Object.keys(example.single)) assert.ok(k in req.json, `ciało: brak ${k}`);
  assert.equal(req.json.event, "$exception");
  assert.equal(typeof req.json.properties.distinct_id, "string", "distinct_id we właściwościach");
  checkExceptionContract(req.json.properties, example.single.properties);
});

test("wyjątek ze ścieżką i e-mailem w komunikacie: w kolejce tylko klasa i oczyszczone ramki; `value` sprawdzone po nazwie pola", async (t) => {
  const r = await rig(t);
  const msg = "EACCES: permission denied, open '/Users/test/KANAREK-N4-raport.md' for KANAREK-N8-jan@example.com";
  const err = Object.assign(new Error(msg), { code: "EACCES" });
  assert.ok(r.svc.exception({ origin: "store", error: err, handled: true }));
  const text = outboxText(r.files);
  assert.ok(!text.includes("KANAREK") && !text.includes("example.com") && !text.includes("/Users/"), text.slice(0, 200));
  const row = JSON.parse(text.trim().split("\n").pop()!);
  const item = row.properties.$exception_list[0];
  assert.equal(item["value"], "store");
  assert.equal(item["type"], "Error");
  assert.equal(row.properties.error_class, "EACCES");
  assert.ok(item.stacktrace.frames.length > 0);
  for (const f of item.stacktrace.frames) {
    assert.ok(f.function === "<fn>" || f.function === "<anonymous>" || f.function.split(".").every((p: string) => p === "<anonymous>" || LISTS.functionNames.includes(p)), f.function);
    assert.ok((SCHEMA.types.frame_file.values ?? []).includes(f.filename), f.filename);
  }
});

test("komunikat udający ramki stosu nie przenosi nazw ani ścieżek", () => {
  const e = new Error("x");
  e.stack = "Error: KANAREK-N12\n    at KANAREK_N3_fn (/Users/test/KANAREK-N4/dockd.cjs:1:2)\n    at /Users/test/x.js:3:4";
  const props = buildExceptionProperties({ origin: "store", error: e, handled: true });
  const s = JSON.stringify(props);
  assert.ok(!s.includes("KANAREK") && !s.includes("/Users/"), s);
  assert.equal((props.$exception_list as any)[0].stacktrace.frames[0].filename, "dockd.cjs");
});

test("BridgeError z kanarkiem w komunikacie: zdarzenie trasy niesie tylko identyfikator trasy, status i klasę", async (t) => {
  const r = await rig(t);
  r.svc.routeError("/api/agents", 400, new BridgeError(400, "bad KANAREK-N12-pole"));
  r.svc.routeError("/api/KANAREK-N3-projekt", 500, new BridgeError(500, "KANAREK"));
  const rows = outboxText(r.files).trim().split("\n").map((l) => JSON.parse(l));
  assert.ok(!JSON.stringify(rows).includes("KANAREK"));
  assert.deepEqual(rows.map((x) => [x.properties.origin, x.properties.route_id, x.properties.status, x.properties.handled]),
    [["route", "api.agents", 400, true], ["route", "other", 500, false]]);
});

test("trasa i linia dziennika o poprawnym kształcie, ale spoza listy ze źródeł → `other`; wiersz trafia do kolejki, podsłuch nic nie daje", async (t) => {
  // Kanarki małymi literami: przechodzą sprawdzenie kształtu, więc zatrzymać je może wyłącznie lista.
  const props = buildExceptionProperties({ origin: "route", error: new Error("x"), handled: true, routePath: "/api/agents/kanarek", logLine: "kanarek.error", status: 404 });
  assert.equal(props.route_id, "other");
  assert.equal(props.log_line, "other");
  assert.ok(!JSON.stringify(props).includes("kanarek"));
  const r = await rig(t);
  assert.equal(r.svc.exception({ origin: "route", error: new Error("x"), handled: true, routePath: "/api/sessions/kanarek", logLine: "kanarek.write-error", status: 404 }), true,
    "wiersz z `other` przechodzi walidator");
  const before = outboxText(r.files);
  const row = JSON.parse(before.trim().split("\n").pop()!);
  assert.deepEqual([row.properties.route_id, row.properties.log_line], ["other", "other"]);
  r.svc.tap("kanarek.write-error", { code: "ENOENT" });
  r.svc.tap("projects.kanarek-failed", { code: "ENOENT" });
  assert.equal(outboxText(r.files), before, "linia spoza listy nie daje wiersza");
  assert.ok(!outboxText(r.files).includes("kanarek"));
});

test("funkcja pod kluczem wyliczanym, którego nazwą jest kanarek → `<fn>`", () => {
  const name = `KANAREK_N3_${Date.now()}`;
  const box: Record<string, () => never> = { [name]: () => { throw new Error("x"); } };
  let caught: unknown;
  try { box[name](); } catch (e) { caught = e; }
  assert.ok(String((caught as Error).stack).includes(name), "kontrola: V8 nadał funkcji nazwę z klucza");
  const props = buildExceptionProperties({ origin: "judge", error: caught, handled: true });
  const frames = (props.$exception_list as any)[0].stacktrace.frames;
  assert.ok(!JSON.stringify(props).includes("KANAREK"));
  assert.equal(frames[0].function, "<fn>");
});

test("ten sam błąd w dwóch wersjach i w innych liniach = ten sam odcisk; inna trasa albo klasa = inny", () => {
  const at = (line: number) => { const e = new TypeError("x"); e.stack = `TypeError: x\n    at ${KNOWN[0]} (/a/b/dockd.cjs:${line}:5)\n    at ${KNOWN[1]} (/a/b/dockd.cjs:${line + 7}:1)`; return e; };
  const a = buildExceptionProperties({ origin: "route", error: at(10), handled: false, routePath: "/api/agents" });
  const b = buildExceptionProperties({ origin: "route", error: at(990), handled: false, routePath: "/api/agents" });
  assert.equal(a.$exception_fingerprint, b.$exception_fingerprint);
  const c = buildExceptionProperties({ origin: "route", error: at(10), handled: false, routePath: "/api/settings" });
  assert.notEqual(a.$exception_fingerprint, c.$exception_fingerprint);
  const d = buildExceptionProperties({ origin: "route", error: Object.assign(at(10), { code: "ENOENT" }), handled: false, routePath: "/api/agents" });
  assert.notEqual(a.$exception_fingerprint, d.$exception_fingerprint);
  assert.match(String(a.$exception_fingerprint), /^[0-9a-f]{16}$/);
  // Wersje są właściwościami wspólnymi dokładanymi przez nadawcę, poza odciskiem.
  assert.equal(exceptionFingerprint("route", "TypeError", "TypeError", [], "x"), exceptionFingerprint("route", "TypeError", "TypeError", [], "x"));
  for (const v of ["1.0.0-beta.4", "1.0.0-beta.5"]) {
    const ev = { event: "$exception", distinct_id: UUID, properties: { ...a, app_version: v } };
    assert.deepEqual(validateEvent(ev, { ctx: CTX }), { ok: true });
  }
});

test("budowa wyjątku nie rzuca przy dziwnych wartościach; zostaje sama klasa", () => {
  const hostile = new Proxy({}, { get() { throw new Error("KANAREK"); } });
  for (const e of [null, undefined, "KANAREK string", 42, hostile, { name: "KANAREK_N12", stack: 5 }]) {
    const p = buildExceptionProperties({ origin: "service_uncaught", error: e, handled: false });
    assert.ok(!JSON.stringify(p).includes("KANAREK"));
    assert.deepEqual(validateEvent({ event: "$exception", distinct_id: UUID, properties: p }, { ctx: CTX }), { ok: true });
  }
  assert.deepEqual(stackFrames({ stack: 1 }), []);
});

// ── Domknięcia części usługowej ──────────────────────────────────────────────

test("końcowa walidacja koperty: wartość wspólna z trucizną odrzuca zdarzenie przed wysyłką", async (t) => {
  const r = await rig(t, "batch", () => ({ service_version: "0.1.0", os_version: "KANAREK/x", channel: "stable" }));
  assert.ok(r.svc.emit("service_started", { supervised: true }));
  assert.equal(await r.svc.sender!.flush(), "done");
  assert.ok(!r.fake.sends().map((x) => x.body).join("").includes("KANAREK"), "koperta z trucizną nie wyszła");
  assert.ok(r.svc.sender!.stats().schemaRejected >= 1);
});

test("identyfikator przy zamkniętej bramce: dawny plik na dysku nie trafia do nadawcy", () => {
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel5-")) });
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.installId, `${UUID}\n`);
  const c = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false });
  c.acceptStateFrame(stateFrame(1, false));
  assert.equal(c.installId(), null, "zamknięta bramka = brak identyfikatora dla nadawcy");
  assert.notEqual(c.status().installId, null, "Ustawienia nadal go pokazują");
  c.acceptStateFrame(stateFrame(2, true));
  assert.equal(c.installId(), c.status().installId);
});

test("plik kolejki ponad limit nie jest wczytywany: wypada w całości i liczy się jako odrzucony", () => {
  const dir = mkdtempSync(join(tmpdir(), "mo-tel5-q-"));
  const q = new TelemetryQueue({ dir, seal: new TelemetrySeal(), scrub: SCRUB_CTX, poison: CTX, limits: { maxFileBytes: 4096 } });
  assert.deepEqual(q.append({ src: "service", event: "service_started", properties: { supervised: true } }), { ok: true });
  const path = join(dir, "outbox.jsonl");
  truncateSync(path, 10_000);
  const before = q.stats().dropped;
  assert.equal(q.load().length, 0);
  assert.equal(q.stats().dropped, before + 1);
  assert.equal(existsSync(path), false, "skrzynka przejęta i usunięta");
  assert.deepEqual(q.append({ src: "service", event: "service_started", properties: { supervised: true } }), { ok: true });
  assert.equal(q.load().length, 1, "następne wiersze działają normalnie");
});

test("nadawca: senderAllowed wymaga wzorca tokenu projektu", () => {
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel5-")) });
  const control = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false });
  const queue = new TelemetryQueue({ dir: files.dir, seal: control.seal });
  for (const token of ["x", " ", "phc_", "phc_" + "a".repeat(10), TOKEN + " ", ["ph", "x_", "a".repeat(30)].join("")]) {
    assert.equal(TelemetrySender.create({ config: { host: "https://eu.i.posthog.com", token, controlFlag: "f", exceptionTransport: "batch" }, control, queue, dir: files.dir }), null, JSON.stringify(token.slice(0, 5)));
  }
});
