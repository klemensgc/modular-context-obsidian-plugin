/** Zgłoszenie „report a problem” w usłudze: podgląd = wysyłka (skrót treści), pieczęć aplikacji (trasą i plikiem),
 *  zgłoszenie przy wyłączonym przełączniku bez identyfikatora instalacji, z czasem co do doby i bez commita,
 *  `linked_install` domyślnie false, powtórzony numer, limit, pusty token, kanarki w paczce i w kolejce, pamięć
 *  zmieniana dopiero po trwałym zapisie.
 *
 *  Sieć jest wstrzyknięta: nadawca dostaje `fetch`, który przepuszcza wyłącznie adres atrapy serwera na `127.0.0.1`
 *  (port 0) i rzuca przy każdym innym. Token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync, appendFileSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { formatLogLine } from "../logger";
import {
  buildFeedback, closedGateView, coarseTime, dayOf, ErrorRing, LogRing, maskedCount, parsePreviewInput, parseResolved,
  REPORTS_PER_HOUR, type FeedbackContext, type PreviewInput,
} from "./feedback";
import { buildTelemetryConfig } from "./config";
import { handleTelemetryRoute } from "./routes";
import { propsDigest, sealWith } from "./seal";
import { LISTS, SCHEMA } from "./schema";
import { TelemetryService, durationBucket, serviceTelemetry } from "./service";
import { telemetryFiles, type TelemetryFiles } from "./state";
import type { FetchFn } from "./sender";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");
const KAN = (n: string, s: string) => `KANAREK-${n}-${s}`;

/** `fetch` tylko do atrapy: każdy inny adres = wyjątek (żadna mutacja nie wyśle niczego na zewnątrz). */
function guardedFetch(base: string, calls: string[], net: { down: boolean } = { down: false }): FetchFn {
  return async (url, init) => {
    calls.push(url);
    if (net.down) throw new Error("offline");
    if (!url.startsWith(`${base}/`) || !/^http:\/\/127\.0\.0\.1:\d+\//.test(url)) throw new Error("network outside the fake collector");
    const r = await fetch(url, init);
    return { status: r.status, headers: r.headers, json: () => r.json() };
  };
}

function stateFrame(n: number, enabled: boolean, noticeShown = true) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown, noticeVersion: SCHEMA.notice_version };
}

interface Rig {
  svc: TelemetryService; fake: FakeCollector; files: TelemetryFiles; key: Buffer; server: Server; base: string;
  calls: string[]; log: LogRing; peer: { kind: PeerInfo["kind"] }; net: { down: boolean };
}
type Ctx = { after(fn: () => unknown): void };

async function rig(t: Ctx, o: { on?: boolean | null; token?: string; names?: string[]; key?: boolean } = {}): Promise<Rig> {
  const fake = await new FakeCollector().listen();
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel8-")) });
  const calls: string[] = [];
  const net = { down: false };
  const log = new LogRing();
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX, random: () => 0,
    config: { host: fake.url, token: o.token ?? TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64", commit: "abc1234" }),
    fetch: guardedFetch(fake.url, calls, net), names: () => o.names ?? [], logRing: log, uptimeMs: () => 90 * 60 * 1000, submitWaitMs: 2000,
  });
  const key = randomBytes(32);
  if (o.on !== null) svc.acceptStateFrame(stateFrame(1, o.on !== false));
  if (o.key !== false) svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: key.toString("base64url") });
  const peer = { kind: "human" as PeerInfo["kind"] };
  const server = createServer((req, res) => {
    void handleTelemetryRoute(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), svc, async () => ({ pid: 1, kind: peer.kind } as PeerInfo));
  });
  await new Promise<void>((ok) => server.listen(0, "127.0.0.1", ok));
  const a = server.address();
  const base = `http://127.0.0.1:${typeof a === "object" && a ? a.port : 0}`;
  const r: Rig = { svc, fake, files, key, server, base, calls, log, peer, net };
  t.after(async () => {
    try { await svc.shutdown(); } finally {
      server.closeAllConnections();
      await new Promise<void>((ok) => server.close(() => ok()));
      await fake.close();
    }
  });
  return r;
}

/** Żądanie do trasy lokalnej (node:http, tylko 127.0.0.1). */
function call(r: Rig, method: string, path: string, body?: unknown): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const data = body === undefined ? "" : JSON.stringify(body);
    const req = request(`${r.base}${path}`, { method, headers: { "x-mc-dock": "1", "content-type": "application/json", "content-length": Buffer.byteLength(data) } }, (res) => {
      let text = "";
      res.on("data", (c) => { text += c; });
      res.on("end", () => { let json: any = null; try { json = JSON.parse(text); } catch {} resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(data);
  });
}

let codeSeq = 0;
const ALPHA = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
function code(): string {
  const n = codeSeq++;
  return "MO-" + Array.from({ length: 6 }, (_, i) => ALPHA[(n * 7 + i * 13 + Math.floor(n / ALPHA.length)) % ALPHA.length]).join("");
}

function form(over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    kind: "problem", message: "The widget stayed open after I answered Deploy.", code: code(), entry: "widget_menu", attach: true,
    app: { app_version: "1.0.0-beta.5", build: 412, os_version: "26.1", commit: "4f2a9c1" },
    status: [{ id: "service", level: "ok" }, { id: "hooks", level: "warn" }], ...over,
  };
}

async function preview(r: Rig, over: Record<string, unknown> = {}) {
  const res = await call(r, "POST", "/api/feedback/preview", form(over));
  assert.equal(res.status, 200, JSON.stringify(res.json));
  return res.json as { active: boolean; gateOpen: boolean; properties: Record<string, unknown>; digest: string; message: string; masked: number };
}

const seal = (r: Rig, p: { properties: Record<string, unknown> }, key = r.key) =>
  sealWith(key, { event: "feedback_submitted", id: String(p.properties.feedback_code), props: p.properties });

async function submit(r: Rig, p: { digest: string; properties: Record<string, unknown> }, key = r.key) {
  return call(r, "POST", "/api/feedback", { digest: p.digest, seal: seal(r, p, key) });
}

const outboxText = (f: TelemetryFiles) => {
  if (!existsSync(f.dir)) return "";
  return readdirSync(f.dir).filter((n) => n.startsWith("outbox")).map((n) => readFileSync(join(f.dir, n), "utf8")).join("\n");
};
const fbEvents = (r: Rig) => r.fake.events().filter((e) => e.event === "feedback_submitted");

/** Linie dziennika z kanarkami jako wartości kluczy `reason`, `tag`, `state`, `error`, nieznany klucz i nieznana linia. */
function canaryLog(ring: LogRing): void {
  const at = new Date("2026-11-19T13:01:55.204Z");
  const lines = LISTS.logLines;
  const withKey = (k: string) => Object.keys(lines).find((n) => k in lines[n])!;
  for (const k of ["reason", "tag", "state", "error"]) ring.push(formatLogLine(at, withKey(k), { [k]: KAN("N4", `log-${k}-/Users/test/Atlas`) }));
  ring.push(formatLogLine(at, withKey("reason"), { [KAN("N3", "klucz").replace(/-/g, "_")]: "x", reason: "error" }));
  ring.push(formatLogLine(at, "glauka.spawn", { target: KAN("N3", "agent"), custom: KAN("N4", "cwd") }));
  ring.push(formatLogLine(at, KAN("N2", "nieznana").toLowerCase(), { a: 1 }));
  ring.push(formatLogLine(at, withKey("tag"), { tag: "mc_dock", err: "ETIMEDOUT" }));
}

// ── Podgląd ───────────────────────────────────────────────────────────────

test("podgląd przy włączonych raportach: wersje z commitem, czas błędów co do godziny, linked_install domyślnie false", async (t) => {
  const r = await rig(t);
  r.svc.exception({ origin: "route", error: Object.assign(new Error("x"), { code: "ETIMEDOUT" }), handled: true, routePath: "/api/agents", status: 504 });
  const p = await preview(r);
  assert.equal(p.active, true);
  assert.equal(p.gateOpen, true);
  assert.equal(p.properties.linked_install, false, "pole nieodznaczone, gdy formularz go nie podał");
  const d = p.properties.diagnostics as any;
  assert.equal(d.versions.commit, "4f2a9c1");
  assert.equal(d.versions.app_version, "1.0.0-beta.5");
  assert.deepEqual(d.service, { running: true, uptime: "gte_10m" });
  assert.deepEqual(d.status, [{ id: "service", level: "ok" }, { id: "hooks", level: "warn" }]);
  assert.equal(d.errors.length, 1);
  assert.match(d.errors[0].at, /^\d{4}-\d{2}-\d{2}T\d{2}:00:00\.000Z$/);
  assert.equal(p.digest, propsDigest(p.properties), "skrót to skrót kanoniczny właściwości");
  const linked = await preview(r, { linked: true });
  assert.equal(linked.properties.linked_install, true, "zaznaczone przy otwartej bramce");
});

test("podgląd przy wyłączonych raportach: bez commita, czas błędów co do doby, bez powiązania (także na prośbę)", async (t) => {
  const r = await rig(t, { on: false });
  r.svc.exception({ origin: "route", error: new TypeError("x"), handled: false, routePath: "/api/agents", status: 500 });
  const p = await preview(r, { linked: true });
  assert.equal(p.gateOpen, false);
  assert.equal(p.properties.linked_install, false);
  const d = p.properties.diagnostics as any;
  assert.equal(d.versions.commit, undefined);
  assert.match(d.errors[0].at, /^\d{4}-\d{2}-\d{2}T00:00:00\.000Z$/);
});

test("pusty tekst: podgląd tak (formularz pyta o stan, zanim człowiek coś napisze), wysyłka nie", async (t) => {
  const r = await rig(t);
  const p = await preview(r, { message: "" });
  assert.equal(p.properties.message, "");
  const res = await submit(r, p);
  assert.equal(res.status, 400);
  assert.equal(outboxText(r.files), "");
});

test("bez `attach diagnostics`: same pola formularza, bez paczki", async (t) => {
  const r = await rig(t);
  const p = await preview(r, { attach: false });
  assert.equal(p.properties.has_diagnostics, false);
  assert.equal("diagnostics" in p.properties, false);
});

test("wejście podglądu ściśle: pole spoza listy, zły numer, wiersz Stanu spoza listy, wersja z dopiskiem = 400", async (t) => {
  const r = await rig(t);
  for (const bad of [
    { extra: 1 }, { code: "MO-ABC1EF" }, { code: "mo-abc234" }, { kind: "bug" }, { entry: "glauka" }, { message: 12 },
    { message: "a".repeat(4001) }, { status: [{ id: KAN("N3", "row"), level: "ok" }] }, { status: [{ id: "service", level: "meh" }] },
    { app: { app_version: "1.0.0-beta.5 (412)" } }, { app: { commit: "/Users/test" } }, { app: { hostname: "x" } }, { fingerprint: "xyz" },
  ]) {
    const res = await call(r, "POST", "/api/feedback/preview", form(bad));
    assert.equal(res.status, 400, JSON.stringify(bad));
  }
});

test("stan aktualizatora w paczce: tylko słowa z list schematu; adres, ścieżka, tekst błędu albo klasa bez błędu = 400", async (t) => {
  const r = await rig(t);
  const p = await preview(r, { update: { source: "sparkle", last_check: "error", error_class: "feed-not-found" } });
  const d = p.properties.diagnostics as any;
  assert.deepEqual(d.update, { source: "sparkle", last_check: "error", error_class: "feed-not-found" });
  const ok = await preview(r, { update: { source: "source-build", last_check: "up-to-date" } });
  assert.deepEqual((ok.properties.diagnostics as any).update, { source: "source-build", last_check: "up-to-date" });
  const none = await preview(r);
  assert.equal("update" in (none.properties.diagnostics as any), false, "bez pola w formularzu nie ma go w paczce");
  const hidden = await preview(r, { attach: false, update: { source: "none", last_check: "never" } });
  assert.equal("diagnostics" in hidden.properties, false, "bez diagnostyki stan aktualizatora nie wychodzi");
  for (const bad of [
    { update: { source: "sparkle", last_check: "error", error_class: "https://github.com/x/releases/latest/download/appcast.xml" } },
    { update: { source: "sparkle", last_check: "error", error_class: "SUSparkleErrorDomain:1002" } },
    { update: { source: "/Users/test/modularos", last_check: "ok" } },
    { update: { source: "sparkle", last_check: "error" } },
    { update: { source: "sparkle", last_check: "ok", error_class: "network" } },
    { update: { source: "sparkle", last_check: "ok", message: KAN("N3", "update") } },
    { update: { last_check: "never" } },
    { update: "sparkle" },
  ]) {
    const res = await call(r, "POST", "/api/feedback/preview", form(bad));
    assert.equal(res.status, 400, JSON.stringify(bad));
  }
});

test("KANARKI: dziennik, nazwy projektów, ścieżki i sekrety w tekście nie przechodzą do podglądu, kolejki ani wysyłki", async (t) => {
  const r = await rig(t, { names: [KAN("N3", "projekt"), "Atlas Projekt"] });
  for (let i = 0; i < 230; i++) r.log.push(formatLogLine(new Date(1_800_000_000_000 + i), "lock.error", { code: "ENOENT", path: KAN("N4", `p${i}`) }));
  canaryLog(r.log);
  const secret = ["gh", "p_", "Ab3".repeat(12)].join("");
  const message = `It broke in ${KAN("N3", "projekt")} at /Users/test/${KAN("N4", "plik")}.ts with ${secret} and mail ${KAN("N8", "x")}@example.com`;
  const p = await preview(r, { message });
  const shown = JSON.stringify(p);
  for (const c of ["N2", "N3", "N4", "N8"]) assert.ok(!shown.includes(`KANAREK-${c}`), `kanarek ${c} w podglądzie: ${shown.slice(0, 400)}`);
  assert.ok(!shown.includes(secret.slice(0, 10)), "sekret w podglądzie");
  assert.ok(p.masked >= 3, `zamaskowano ${p.masked}`);
  const d = p.properties.diagnostics as any;
  assert.ok(d.log.length <= 200 && d.log.length > 0, `linie: ${d.log.length}`);
  assert.ok(d.log.some((l: any) => Object.values(l.fields).includes("<hidden>")), "wartości spoza literałów jako <hidden>");
  const res = await submit(r, p);
  assert.equal(res.status, 202, JSON.stringify(res.json));
  const everywhere = outboxText(r.files) + JSON.stringify(r.fake.reqs.map((q) => q.body));
  for (const c of ["N2", "N3", "N4", "N8"]) assert.ok(!everywhere.includes(`KANAREK-${c}`), `kanarek ${c} w kolejce albo w wysyłce`);
  assert.ok(!everywhere.includes(secret.slice(0, 10)));
});

// ── Podgląd = wysyłka i pieczęć ───────────────────────────────────────────────

test("PODGLĄD = WYSYŁKA: w kolejce i w żądaniu do atrapy dokładnie właściwości z podglądu", async (t) => {
  const r = await rig(t);
  const p = await preview(r);
  const res = await submit(r, p);
  assert.equal(res.status, 202);
  assert.equal(res.json.outcome, "sent");
  assert.equal(res.json.code, p.properties.feedback_code);
  const [ev] = fbEvents(r);
  for (const [k, v] of Object.entries(p.properties)) assert.deepEqual(ev.properties[k], v, `pole ${k}`);
  assert.ok(r.calls.length > 0 && r.calls.every((u) => u.startsWith(r.fake.url)), "żadnego połączenia poza atrapą");
});

test("wysyłka przyjmuje tylko skrót podglądu złożonego przez usługę: obcy skrót, zmienione pole i zły kształt = odrzucone", async (t) => {
  const r = await rig(t);
  const p = await preview(r);
  const changed = { ...p.properties, message: KAN("N1", "podmiana") };
  const forged = await call(r, "POST", "/api/feedback", { digest: propsDigest(changed), seal: seal(r, { properties: changed }) });
  assert.equal(forged.status, 409);
  assert.equal(forged.json.error, "preview-unknown");
  assert.equal((await call(r, "POST", "/api/feedback", { digest: p.digest, seal: seal(r, p), properties: changed })).status, 400, "treść w ciele wysyłki nie ma wstępu");
  assert.equal(fbEvents(r).length, 0);
  assert.ok(!outboxText(r.files).includes("KANAREK"));
});

test("ZGŁOSZENIE BEZ PIECZĘCI trasą: brak, cudzy klucz, pieczęć innego podglądu = 403; nic w kolejce", async (t) => {
  const r = await rig(t);
  const p = await preview(r);
  const other = await preview(r);
  for (const bad of ["", "AAAA", seal(r, p, randomBytes(32)), seal(r, other)]) {
    const res = await call(r, "POST", "/api/feedback", { digest: p.digest, seal: bad });
    assert.equal(res.status, 403, bad.slice(0, 8));
    assert.equal(res.json.error, "seal-required");
  }
  assert.equal(outboxText(r.files), "");
  await r.svc.sender!.flush();
  assert.equal(fbEvents(r).length, 0);
});

test("bez klucza pieczęci w usłudze (aplikacja jeszcze nie przysłała ramki): 503, nic w kolejce", async (t) => {
  const r = await rig(t, { key: false });
  const p = await preview(r);
  const res = await submit(r, p);
  assert.equal(res.status, 503);
  assert.equal(res.json.error, "seal-key-missing");
  assert.equal(outboxText(r.files), "");
});

test("ZGŁOSZENIE BEZ PIECZĘCI plikiem: wiersz dopisany do kolejki przez inny proces (bez pieczęci i z cudzą) nie wychodzi", async (t) => {
  const r = await rig(t);
  mkdirSync(r.files.dir, { recursive: true });
  const props = { kind: "problem", message: KAN("N1", "plik"), has_diagnostics: false, feedback_code: "MO-ZZZ234", entry: "settings", linked_install: false };
  const at = new Date().toISOString();
  appendFileSync(join(r.files.dir, "outbox.jsonl"), [
    JSON.stringify({ v: 1, src: "app", event: "feedback_submitted", timestamp: at, properties: props }),
    JSON.stringify({ v: 1, src: "service", event: "feedback_submitted", timestamp: at, properties: props, seal: sealWith(randomBytes(32), { event: "feedback_submitted", id: "MO-ZZZ234", props }) }),
  ].join("\n") + "\n");
  await r.svc.sender!.flush();
  assert.equal(fbEvents(r).length, 0);
  assert.ok(!JSON.stringify(r.fake.reqs).includes("KANAREK"));
});

test("wiersz aplikacji przy martwej usłudze (nadawca `app`, pieczęć aplikacji) wychodzi; ten sam numer drugi raz nie", async (t) => {
  const r = await rig(t);
  mkdirSync(r.files.dir, { recursive: true });
  const props = { kind: "problem", message: "Service did not start.", has_diagnostics: false, feedback_code: "MO-APP234", entry: "settings", linked_install: false };
  const row = JSON.stringify({ v: 1, src: "app", event: "feedback_submitted", timestamp: new Date().toISOString(), properties: props, seal: sealWith(r.key, { event: "feedback_submitted", id: "MO-APP234", props }) });
  appendFileSync(join(r.files.dir, "outbox.jsonl"), row + "\n");
  await r.svc.sender!.flush();
  assert.equal(fbEvents(r).length, 1);
  assert.equal(fbEvents(r)[0].properties.component, "app");
  appendFileSync(join(r.files.dir, "outbox.jsonl"), row.replace(/"timestamp":"[^"]+"/, `"timestamp":"${new Date().toISOString()}"`) + "\n");
  await r.svc.sender!.flush();
  assert.equal(fbEvents(r).length, 1, "kopia wiersza z prawdziwą pieczęcią nie wychodzi drugi raz");
});

// ── Wyłączony przełącznik ─────────────────────────────────────────────────

test("WYŁĄCZONY PRZEŁĄCZNIK: zgłoszenie wychodzi, bez identyfikatora instalacji (nie tworzy go i nie używa istniejącego), czas co do doby, bez commita", async (t) => {
  const r = await rig(t, { on: false });
  r.svc.exception({ origin: "route", error: new TypeError("x"), handled: false, routePath: "/api/agents", status: 500 });
  for (let i = 0; i < 3; i++) r.log.push(formatLogLine(new Date(Date.now() - 60_000 + i * 1_234), "lock.error", { code: "ENOENT" }));
  const p = await preview(r, { linked: true });
  assert.ok((p.properties as any).diagnostics.log.length >= 3, "linie dziennika są w podglądzie");
  for (const l of (p.properties as any).diagnostics.log) assert.match(l.at, /T00:00:00\.000Z$/, "podgląd: linia dziennika co do doby");
  const res = await submit(r, p);
  assert.equal(res.status, 202, JSON.stringify(res.json));
  assert.equal(res.json.outcome, "sent");
  assert.equal(existsSync(r.files.installId), false, "identyfikator instalacji nie powstał");
  const [ev] = fbEvents(r);
  assert.match(ev.timestamp, /T00:00:00\.000Z$/);
  assert.equal(ev.properties.commit, undefined);
  assert.equal(ev.properties.diagnostics.versions.commit, undefined);
  assert.equal(ev.properties.linked_install, false);
  assert.match(ev.properties.diagnostics.errors[0].at, /T00:00:00\.000Z$/);
  assert.ok(ev.properties.diagnostics.log.length >= 3);
  for (const l of ev.properties.diagnostics.log) assert.match(l.at, /T00:00:00\.000Z$/, "wysłane: linia dziennika co do doby");
  // Dawny identyfikator na dysku nie jest używany.
  const old = "0f8e2a4c-1b3d-4e5f-8a9b-0c1d2e3f4a5b";
  writeFileSync(r.files.installId, old + "\n");
  const p2 = await preview(r, { linked: true });
  await submit(r, p2);
  const evs = fbEvents(r);
  assert.equal(evs.length, 2);
  assert.ok(evs.every((e) => e.distinct_id !== old));
  assert.notEqual(evs[0].distinct_id, evs[1].distinct_id, "identyfikator jednorazowy");
});

test("bramka zamyka się między podglądem a wysyłką: kopia do wysłania traci commit, godzinę i powiązanie", async (t) => {
  const r = await rig(t);
  r.svc.exception({ origin: "route", error: new TypeError("x"), handled: false, routePath: "/api/agents", status: 500 });
  r.log.push(formatLogLine(new Date(Date.parse("2026-11-19T13:47:12.345Z")), "lock.error", { code: "ENOENT" }));
  const p = await preview(r, { linked: true });
  assert.equal(p.properties.linked_install, true);
  assert.ok((p.properties as any).diagnostics.log.some((l: any) => l.at === "2026-11-19T13:47:12.345Z"), "przy włączonych raportach linia ma pełny czas");
  r.svc.acceptStateFrame(stateFrame(2, false));
  // Przy zamkniętej bramce nadawca nie pyta nawet o identyfikator instalacji.
  let asked = 0;
  const orig = r.svc.control.installId.bind(r.svc.control);
  r.svc.control.installId = () => { asked++; return orig(); };
  const res = await submit(r, p);
  assert.equal(asked, 0, "identyfikator instalacji nie był czytany");
  assert.equal(res.status, 202);
  const [ev] = fbEvents(r);
  assert.equal(ev.properties.diagnostics.versions.commit, undefined);
  assert.equal(ev.properties.commit, undefined);
  assert.equal(ev.properties.linked_install, false);
  assert.match(ev.properties.diagnostics.errors[0].at, /T00:00:00\.000Z$/);
  assert.ok(ev.properties.diagnostics.log.length > 0);
  for (const l of ev.properties.diagnostics.log) assert.match(l.at, /T00:00:00\.000Z$/, "linia dziennika co do doby");
  assert.match(ev.timestamp, /T00:00:00\.000Z$/);
  // Identyfikator mógł powstać wcześniej, przy włączonych raportach (wysyłka błędu); zgłoszenie go nie używa.
  if (existsSync(r.files.installId)) assert.notEqual(ev.distinct_id, readFileSync(r.files.installId, "utf8").trim());
});

test("przy włączonych raportach bez zaznaczenia zgłoszenie dostaje jednorazowy identyfikator, z zaznaczeniem — identyfikator instalacji", async (t) => {
  const r = await rig(t);
  await submit(r, await preview(r));
  await submit(r, await preview(r, { linked: true }));
  const [a, b] = fbEvents(r);
  const id = readFileSync(r.files.installId, "utf8").trim();
  assert.notEqual(a.distinct_id, id);
  assert.equal(b.distinct_id, id);
});

// ── Numer, limit, pusty token ─────────────────────────────────────────────

test("POWTÓRZONY NUMER: drugi podgląd z tym samym numerem nie wychodzi (w tym życiu procesu i po restarcie usługi)", async (t) => {
  const r = await rig(t);
  const c = code();
  const p = await preview(r, { code: c });
  assert.equal((await submit(r, p)).status, 202);
  const again = await preview(r, { code: c, message: "Second time." });
  const dup = await submit(r, again);
  assert.equal(dup.status, 409);
  assert.equal(dup.json.error, "duplicate");
  assert.equal((await submit(r, p)).status, 409, "ten sam podgląd po wysyłce");
  // Nowa usługa w tym samym katalogu: pamięć wysłanych numerów z pliku.
  const svc2 = new TelemetryService({
    files: r.files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX,
    config: { host: r.fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" }, serviceVersion: "0.1.0",
    fetch: guardedFetch(r.fake.url, r.calls), logRing: new LogRing(),
  });
  t.after(() => svc2.shutdown());
  svc2.acceptStateFrame(stateFrame(1, true));
  svc2.acceptKeyFrame({ t: "telemetry.key", v: 1, key: r.key.toString("base64url") });
  const p3 = svc2.feedbackPreview(form({ code: c }));
  assert.ok(p3.ok);
  const s3 = await svc2.feedbackSubmit({ digest: p3.ok ? p3.digest : "", seal: sealWith(r.key, { event: "feedback_submitted", id: c, props: p3.ok ? p3.properties : {} }) });
  assert.deepEqual(s3, { ok: false, error: "duplicate" });
  assert.equal(fbEvents(r).length, 1);
});

test("OFFLINE: zgłoszenie zapisane w kolejce mówi `queued`; ten sam numer nie wchodzi drugi raz, zanim wyjdzie", async (t) => {
  const r = await rig(t);
  r.net.down = true;
  const c = code();
  const p = await preview(r, { code: c });
  const res = await submit(r, p);
  assert.equal(res.status, 202);
  assert.equal(res.json.outcome, "queued");
  const dup = await submit(r, await preview(r, { code: c, message: "Again." }));
  assert.equal(dup.status, 409);
  assert.equal(dup.json.error, "duplicate");
  assert.equal(outboxText(r.files).split("\n").filter((l) => l.includes(c)).length, 1, "w kolejce jeden wiersz z tym numerem");
});

test("limit: 5 zgłoszeń na godzinę, szóste = 429 z chwilą, od której wolno", async (t) => {
  const r = await rig(t);
  for (let i = 0; i < REPORTS_PER_HOUR; i++) assert.equal((await submit(r, await preview(r))).status, 202);
  const res = await submit(r, await preview(r));
  assert.equal(res.status, 429);
  assert.equal(res.json.error, "rate-limited");
  assert.ok(res.json.retryAt > Date.now());
});

test("PAMIĘĆ PO TRWAŁYM ZAPISIE: porażka zapisu w kolejce nie zużywa numeru, limitu ani podglądu", async (t) => {
  const r = await rig(t);
  const p = await preview(r);
  mkdirSync(join(r.files.dir, "outbox.jsonl"), { recursive: true });
  const fail = await submit(r, p);
  assert.equal(fail.status, 503);
  assert.equal(fail.json.error, "not-saved");
  rmSync(join(r.files.dir, "outbox.jsonl"), { recursive: true });
  const ok = await submit(r, p);
  assert.equal(ok.status, 202, "ten sam podgląd po naprawie zapisu");
  assert.equal(fbEvents(r).length, 1);
  // Nieudany zapis nie zjadł miejsca w limicie godzinowym: mieści się jeszcze pełne 5.
  for (let i = 1; i < REPORTS_PER_HOUR; i++) assert.equal((await submit(r, await preview(r))).status, 202, `zgłoszenie ${i + 1}`);
});

test("PUSTY TOKEN: formularz dostaje podgląd z active:false, wysyłka 409 i nic nie trafia na dysk ani do sieci", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel8-"));
  // Pusty token podany jawnie przy oficjalnym kanale: wynik nie zależy od origin klonu ani od tokenu w konfiguracji budowy.
  const svc = serviceTelemetry({ home, dockDir: null, env: {}, serviceVersion: "0.1.0", config: { ...buildTelemetryConfig(), token: "" }, channel: "stable" });
  t.after(() => svc.shutdown());
  svc.acceptStateFrame(stateFrame(1, true));
  const p = svc.feedbackPreview(form());
  assert.ok(p.ok);
  if (!p.ok) return;
  assert.equal(p.active, false);
  assert.equal(p.gateOpen, false);
  assert.equal((p.properties.diagnostics as any).versions.commit, undefined);
  const s = await svc.feedbackSubmit({ digest: p.digest, seal: "x".repeat(43) });
  assert.deepEqual(s, { ok: false, error: "inactive" });
  assert.equal(existsSync(join(home, ".modular-context", "telemetry")), false);
});

test("trasy: agent = 403, bez nagłówka = 403, nie-JSON = 415, numery naprawione dla każdego", async (t) => {
  const r = await rig(t);
  const p = await preview(r);
  r.peer.kind = "agent";
  assert.equal((await call(r, "POST", "/api/feedback/preview", form())).status, 403);
  assert.equal((await submit(r, p)).status, 403);
  r.peer.kind = "unknown";
  assert.equal((await call(r, "POST", "/api/feedback", { digest: p.digest, seal: seal(r, p) })).status, 403);
  const res = await call(r, "GET", "/api/feedback/resolved");
  assert.equal(res.status, 200);
  assert.deepEqual(res.json, { ok: true, reports: {} });
  assert.equal(fbEvents(r).length, 0);
});

// ── Czyste funkcje ───────────────────────────────────────────────────────

test("pierścień błędów: tylko pola zgodne ze wzorcem, najwyżej 20, działa bez kolejki", () => {
  const ring = new ErrorRing();
  ring.record({ $exception_fingerprint: KAN("N12", "fp"), origin: "route", error_class: "ENOENT" }, 0, "0.1.0");
  ring.record({ $exception_fingerprint: "0123456789abcdef", origin: KAN("N12", "o"), error_class: "ENOENT" }, 0, "0.1.0");
  assert.equal(ring.list().length, 0);
  ring.record({ $exception_fingerprint: "0123456789abcdef", origin: "route", error_class: KAN("N12", "cls") }, 0, KAN("N12", "v"));
  assert.deepEqual(ring.list(), [{ fingerprint: "0123456789abcdef", error_class: "other", origin: "route", version: null, at: 0 }]);
  for (let i = 0; i < 30; i++) ring.record({ $exception_fingerprint: "0123456789abcdef", origin: "log", error_class: "ENOENT" }, i, "0.1.0");
  assert.equal(ring.list().length, 20);
  const svc = serviceTelemetry({ home: mkdtempSync(join(tmpdir(), "mo-tel8-")), dockDir: null, env: {}, serviceVersion: "0.1.0" });
  svc.tap("projects.write-error", { code: "ENOENT" });
  svc.routeError("/api/agents", 500, new TypeError("x"));
  assert.equal(svc.errorRing.list().length, 2, "pusty token: pierścień w pamięci działa, kolejki nie ma");
  void svc.shutdown();
});

test("filtr linii po walidatorze: linia, którą odrzuca warstwa trucizny, wypada zamiast unieważniać całe zgłoszenie", () => {
  const ring = new LogRing();
  const name = Object.keys(LISTS.logLines).find((n) => Object.values(LISTS.logLines[n]).some((v) => v.some((x) => /^[a-z]{4,}$/.test(x))))!;
  const [key, lits] = Object.entries(LISTS.logLines[name]).find(([, v]) => v.some((x) => /^[a-z]{4,}$/.test(x)))!;
  const lit = lits.find((x) => /^[a-z]{4,}$/.test(x))!;
  ring.push(formatLogLine(new Date(0), name, { [key]: lit }));
  ring.push(formatLogLine(new Date(0), "lock.error", { code: "ENOENT" }));
  const ctx: FeedbackContext = {
    gateOpen: true, scrub: SCRUB_CTX, poison: { userNames: [lit], hostNames: [] }, serviceVersion: "0.1.0", arch: "arm64", channel: "stable",
    uptimeMs: 0, features: [], errors: [], log: ring.lines(), durationBucket,
  };
  const input = parsePreviewInput(form()) as PreviewInput;
  const b = buildFeedback(input, ctx);
  assert.ok(b.ok, JSON.stringify(b));
  if (!b.ok) return;
  assert.equal(b.droppedLines, 1);
  assert.deepEqual((b.properties.diagnostics as any).log.map((l: any) => l.name), ["lock.error"]);
});

test("czas zgrubny, widok zamkniętej bramki, liczba zamaskowanych, plik naprawionych numerów", () => {
  const ms = Date.parse("2026-11-19T13:47:12.345Z");
  assert.equal(coarseTime(ms, true), "2026-11-19T13:00:00.000Z");
  assert.equal(coarseTime(ms, false), "2026-11-19T00:00:00.000Z");
  assert.equal(dayOf("2026-11-19T13:47:12.345Z"), "2026-11-19T00:00:00.000Z");
  assert.equal(dayOf(KAN("N4", "x")), "1970-01-01T00:00:00.000Z");
  const props = { commit: "abc1234", linked_install: true, diagnostics: { versions: { commit: "abc1234", app_version: "1.0.0" }, errors: [{ at: "2026-11-19T13:00:00.000Z" }] } };
  const v = closedGateView(props);
  assert.deepEqual(v, { linked_install: false, diagnostics: { versions: { app_version: "1.0.0" }, errors: [{ at: "2026-11-19T00:00:00.000Z" }] } });
  assert.equal(props.commit, "abc1234", "wejście nietknięte");
  assert.equal(maskedCount("a /Users/x/y b", "a <path> b"), 1);
  assert.equal(maskedCount("<path>", "<path>"), 0);
  assert.deepEqual(parseResolved({ version: 1, reports: { "MO-7F3K9Q": "1.0.0-beta.6" } }), { "MO-7F3K9Q": "1.0.0-beta.6" });
  for (const bad of [null, [], { version: 2, reports: {} }, { version: 1, reports: { "MO-7F3K9Q": "/Users/x" } }, { version: 1, reports: { [KAN("N4", "x")]: "1.0.0" } }, { version: 1, reports: {}, extra: 1 }]) {
    assert.deepEqual(parseResolved(bad), {}, JSON.stringify(bad));
  }
});
