/** Migawka stanu w paczce zgłoszenia (snapshot.ts): ostatnie nieudane zmiany z przyczyną, stan aplikacji, Tailscale
 *  i Multiplayer jako wartości z zamkniętych list i liczby. Próba ze znacznikami: znacznik stoi w każdym miejscu,
 *  z którego migawka czyta (wartość i klucz zmiany, przyczyna, wołający, odczyt aplikacji, stan bramki, nazwy,
 *  loginy i adresy par), i żaden nie może dojść do paczki, także na prawdziwej drodze podglądu i wysyłki. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { snapshotDiagnostics, type RawSnapshot } from "./snapshot";
import { TelemetryService } from "./service";
import { telemetryFiles } from "./state";
import { SCHEMA } from "./schema";
import type { FetchFn } from "./sender";
import { FakeCollector } from "./testing/fake-collector";

const Z = (s: string) => `ZNACZNIK-${s}`;
const AT = "2026-11-30T12:34:56.000Z";

function leaky(): RawSnapshot {
  return {
    agentChanges: [
      { at: AT, agent: "claude", key: "multiplayer.on", value: "on", result: "failed", cause: "not-confirmed" },
      { at: AT, agent: Z("agent"), key: "owner.name", value: Z("imie"), result: "applied" },
      { at: AT, agent: "claude", key: Z("klucz"), value: Z("wartosc"), result: "failed", cause: Z("przyczyna") },
      { at: Z("czas"), agent: "claude", key: "notch.sound", value: "on", result: "applied" },
      { at: AT, agent: "claude", key: "about.report", value: "MO-ABC234", result: "applied" },
      { at: AT, agent: "claude", key: "agents.terminal-app", value: "on", result: Z("wynik") },
      { at: AT, agent: "claude", key: "notch.dots", value: Z("folder"), result: "failed" },
    ],
    appValues: {
      "mac.terminal-control": "not asked", "multiplayer.tailscale": Z("tailnet"), "multiplayer.on": "on",
      "multiplayer.listening": Z("adres.ts.net"), "plugins.multiplayer": "on", "plugins.phone": Z("telefon"), "plugins.voice": "off",
      "owner.name": Z("wlasciciel"),
    },
    agentsSwitch: true,
    multiplayer: {
      gate: Z("bramka"),
      peers: [
        { role: "own", state: "active", displayName: Z("mac"), login: Z("login"), address: Z("adres") },
        { role: "person", state: "active", displayName: Z("osoba") },
        { role: "person", state: "invited-out", displayName: Z("zaproszony") },
        { role: "own", state: "paused", displayName: Z("wstrzymany") },
        { role: Z("rola"), state: Z("stan") },
      ],
    },
  };
}

test("migawka: tylko wartości z list schematu i liczby; ostatnie nieudane zmiany z przyczyną; żaden znacznik", () => {
  const d = snapshotDiagnostics(leaky(), true);
  assert.ok(!JSON.stringify(d).includes("ZNACZNIK"), JSON.stringify(d));
  assert.ok(!JSON.stringify(d).includes("MO-ABC234"), "zgłoszenie nie jest zmianą");
  assert.deepEqual(d.agent_changes[0], { key: "multiplayer.on", result: "failed", cause: "not-confirmed", at: "2026-11-30T12:00:00.000Z" });
  assert.deepEqual(d.agent_changes.map((e) => [e.key, e.result, e.cause]), [
    ["multiplayer.on", "failed", "not-confirmed"], ["owner.name", "applied", "none"], ["other", "failed", "other"], ["notch.dots", "failed", "none"],
  ]);
  assert.deepEqual(d.app_state, { terminal_control: "not-asked", tailscale: "unknown", multiplayer: "on", listening: "unknown", agents_switch: true });
  assert.deepEqual(d.multiplayer, { gate: "unknown", own_macs: 1, people: 1, waiting: 2, paused: 1 });
  assert.deepEqual(d.features, ["multiplayer"]);
  // Przy zamkniętej bramce czas co do doby.
  assert.equal(snapshotDiagnostics(leaky(), false).agent_changes[0].at, "2026-11-30T00:00:00.000Z");
  // Śmieci zamiast źródeł: puste pola, nic nie rzuca.
  for (const raw of [{}, { agentChanges: "x", appValues: [1], multiplayer: { peers: "x" } }, { agentChanges: [null, 1, "x"] }] as RawSnapshot[]) {
    const e = snapshotDiagnostics(raw, true);
    assert.deepEqual(e.agent_changes, []);
    assert.equal(e.app_state.tailscale, "unknown");
  }
});

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");

function guardedFetch(base: string): FetchFn {
  return async (url, init) => {
    if (!url.startsWith(`${base}/`) || !/^http:\/\/127\.0\.0\.1:\d+\//.test(url)) throw new Error("network outside the fake collector");
    const r = await fetch(url, init);
    return { status: r.status, headers: r.headers, json: () => r.json() };
  };
}

test("migawka na prawdziwej drodze: podgląd formularza i zgłoszenie agenta niosą pola migawki, bez znaczników, zgodne ze schematem", async (t) => {
  const fake = await new FakeCollector().listen();
  const files = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-snap-")) });
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, random: () => 0,
    scrub: { home: "/Users/nobody", userNames: ["nobody"], hostNames: [] },
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
    fetch: guardedFetch(fake.url), uptimeMs: () => 60_000, submitWaitMs: 2000, snapshot: async () => leaky(),
  });
  t.after(async () => { await svc.shutdown(); await fake.close(); });
  svc.acceptStateFrame({ t: "telemetry.state", v: 1, n: 1, enabled: true, noticeShown: true, noticeVersion: SCHEMA.notice_version });
  svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: randomBytes(32).toString("base64url") });
  await svc.refreshSnapshot();
  const p = svc.feedbackPreview({ kind: "problem", message: "It did not work.", code: "MO-ABC234", entry: "settings", attach: true });
  assert.ok(p.ok, JSON.stringify(p));
  const diag = (p as unknown as { properties: { diagnostics: Record<string, unknown> } }).properties.diagnostics;
  assert.ok(Array.isArray(diag.agent_changes) && (diag.agent_changes as unknown[]).length === 4);
  assert.deepEqual((diag.app_state as Record<string, unknown>).terminal_control, "not-asked");
  assert.deepEqual((diag.multiplayer as Record<string, unknown>).own_macs, 1);
  assert.ok((diag.features as string[]).includes("multiplayer"));
  assert.ok(!JSON.stringify(p).includes("ZNACZNIK"));
  // Zgłoszenie agenta tą samą migawką, aż do atrapy odbiorcy.
  await svc.refreshSnapshot();
  const prep = svc.agentReportPrepare({ kind: "problem", text: "Turn on Multiplayer failed twice.", entry: "guide", app: { app_version: "1.1.0-beta.4", build: 15 } });
  assert.ok(prep.ok, JSON.stringify(prep));
  const c = await svc.agentReportCommit((prep as { ticket: Parameters<typeof svc.agentReportCommit>[0] }).ticket);
  assert.ok(c.ok);
  await svc.sender?.flush();
  const ev = fake.events().find((e) => e.event === "feedback_submitted");
  assert.ok(ev, "zgłoszenie doszło");
  assert.equal(ev.properties.diagnostics.agent_changes[0].cause, "not-confirmed");
  assert.ok(!JSON.stringify(ev).includes("ZNACZNIK"));
  // Migawka, która nie odpowiada, nie wstrzymuje podglądu i nie zostawia starej.
  const slow = new TelemetryService({
    files: telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-snap-")) }), env: {}, channel: "stable", sandbox: false, allowLoopback: true,
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" }, fetch: guardedFetch(fake.url),
    snapshot: () => new Promise(() => undefined),
  });
  t.after(() => slow.shutdown());
  const started = Date.now();
  await slow.refreshSnapshot(100);
  assert.ok(Date.now() - started < 1000);
  const q = slow.feedbackPreview({ kind: "problem", message: "x", code: "MO-ABC234", entry: "settings", attach: true });
  assert.ok(q.ok && !("agent_changes" in (q as unknown as { properties: { diagnostics: object } }).properties.diagnostics));
});
