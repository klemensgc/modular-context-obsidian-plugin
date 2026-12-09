/** Raporty domyślnie włączone po stronie usługi: usługa podejmuje tę samą decyzję co aplikacja, z ramki
 *  `telemetry.state`. Świeża instalacja: pierwsza ramka „włączone, informacja pokazana” otwiera bramkę zgłoszeń agenta
 *  i raportów od razu, bez gestu; przed informacją nic nie wychodzi i identyfikator instalacji nie powstaje. Każde
 *  źródło „wyłączone” (plik blokady, zmienna, `enabled:false` w pliku stanu z identyfikatorem albo bez, ramka
 *  aplikacji „wyłączone” z identyfikatorem albo bez) wygrywa w każdej kombinacji z zapisem informacji w pliku stanu
 *  i w ramce. Budowa, która nie zbiera, odpowiada `inactive`.
 *
 *  Wyłącznie atrapa serwera na `127.0.0.1` z portem 0; token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { agentReportGateOf, TelemetryService } from "./service";
import { GATE_REASONS } from "./gate";
import { SCHEMA } from "./schema";
import { telemetryFiles, type TelemetryFiles } from "./state";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const TOKEN = ["ph", "c_", "atrapa", "Domyslnie", "Wlaczonych", "0123456789"].join("");
const OFF_ID = "c3".repeat(16);

type Ctx = { after(fn: () => unknown): void };

function frame(n: number, enabled: boolean, noticeShown: boolean, extra: Record<string, unknown> = {}) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown, noticeVersion: noticeShown ? SCHEMA.notice_version : 0, ...extra };
}

async function rig(t: Ctx, o: { env?: Record<string, string>; token?: string; channel?: "stable" | "other" } = {}) {
  const fake = await new FakeCollector().listen();
  const files: TelemetryFiles = telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-telr2b-")) });
  const svc = new TelemetryService({
    files, env: o.env ?? {}, channel: o.channel ?? "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX,
    random: () => 0, config: { host: fake.url, token: o.token ?? TOKEN, controlFlag: "", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
  });
  t.after(async () => { try { await svc.shutdown(); } finally { await fake.close(); } });
  return { svc, fake, files };
}

test("świeża instalacja: pierwsza ramka z informacją pokazaną otwiera zgłoszenia agenta i raporty bez gestu", async (t) => {
  const r = await rig(t);
  assert.equal(r.svc.agentReportGate(), "pending", "przed ramką aplikacji nic nie wiadomo (nie „wyłączone”)");
  // Aplikacja: nikt nie wyłączył (domyślnie włączone), informacja jeszcze nie stanęła na ekranie.
  r.svc.acceptStateFrame(frame(1, true, false));
  assert.equal(r.svc.agentReportGate(), "pending");
  assert.equal(r.svc.status().usage.reason, "notice-not-shown");
  assert.equal(r.svc.emit("service_started", { supervised: true }), false, "przed informacją nic nie trafia do kolejki");
  assert.equal(r.svc.control.installId(), null, "identyfikator nie powstaje przed informacją");
  assert.equal(existsSync(r.files.installId), false);
  await r.svc.sender!.flush();
  assert.equal(r.fake.reqs.length, 0, "nic nie wyszło do atrapy");
  // Informacja stanęła na ekranie: ta sama ramka, teraz z zapisem „pokazana”.
  r.svc.acceptStateFrame(frame(2, true, true));
  assert.equal(r.svc.agentReportGate(), "open");
  assert.equal(r.svc.status().usage.open, true);
  assert.equal(r.svc.status().errors.open, true);
  assert.ok(r.svc.control.installId(), "identyfikator powstaje dopiero teraz");
  assert.equal(r.svc.emit("service_started", { supervised: true }), true);
  for (let i = 0; i < 3 && !r.fake.events().some((e) => e.event === "service_started"); i++) await r.svc.sender!.flush();
  assert.ok(r.fake.events().some((e) => e.event === "service_started"), "po informacji wiersz wyszedł do atrapy");
});

test("nowe dziecko usługi: pierwsza ramka już z informacją pokazaną daje otwartą bramkę od razu", async (t) => {
  const r = await rig(t);
  r.svc.acceptStateFrame(frame(1, true, true));
  assert.equal(r.svc.agentReportGate(), "open");
});

test("każde źródło „wyłączone” wygrywa w każdej kombinacji z informacją w pliku i w ramce", async (t) => {
  type Src = "lock" | "env" | "file-id" | "file-noid" | "frame-id" | "frame-noid";
  const sources: Src[] = ["lock", "env", "file-id", "file-noid", "frame-id", "frame-noid"];
  let checked = 0;
  for (const src of sources) {
    for (const fileNotice of [null, "installer", "app"] as const) {
      for (const frameNotice of [false, true]) {
        const what = `${src} plik:${fileNotice} ramka:${frameNotice}`;
        const r = await rig(t, { env: src === "env" ? { DO_NOT_TRACK: "1" } : {} });
        mkdirSync(r.files.dir, { recursive: true });
        const state: Record<string, unknown> = fileNotice ? { noticeShown: fileNotice, noticeVersion: SCHEMA.notice_version } : {};
        if (src === "file-id") Object.assign(state, { enabled: false, offId: OFF_ID });
        if (src === "file-noid") Object.assign(state, { enabled: false });
        if (Object.keys(state).length) writeFileSync(r.files.state, JSON.stringify(state) + "\n");
        if (src === "lock") writeFileSync(join(r.files.dir, "disabled"), "");
        const enabled = !src.startsWith("frame");
        r.svc.acceptStateFrame(frame(1, enabled, frameNotice, src === "frame-id" ? { offId: OFF_ID } : {}));
        // Kolejne ramki „włączone, pokazana” bez potwierdzenia wyłączenia niczego nie otwierają.
        r.svc.acceptStateFrame(frame(2, src.startsWith("frame") ? false : true, true));
        if (!src.startsWith("frame")) r.svc.acceptStateFrame(frame(3, true, true));
        assert.equal(r.svc.agentReportGate(), "off", what);
        assert.equal(r.svc.status().usage.open, false, what);
        assert.equal(r.svc.status().errors.open, false, what);
        assert.equal(r.svc.emit("service_started", { supervised: true }), false, what);
        assert.equal(r.svc.control.installId(), null, what);
        assert.equal(existsSync(r.files.installId), false, what);
        await r.svc.sender!.flush();
        assert.equal(r.fake.sends().length, 0, what);
        checked++;
      }
    }
  }
  assert.equal(checked, 36);
});

test("budowa, która nie zbiera: zgłoszenia agenta odpowiadają `inactive`, nie „wyłączone”", async (t) => {
  for (const o of [{ token: "" }, { channel: "other" as const }]) {
    const r = await rig(t, o);
    r.svc.acceptStateFrame(frame(1, true, true));
    assert.equal(r.svc.agentReportGate(), "inactive", JSON.stringify(o));
  }
});

test("przyczyna zamkniętej bramki zgłoszeń: wyłączone / jeszcze nie gotowe / budowa bez wysyłki", async (t) => {
  // Ramka „wyłączone” bez identyfikatora i bez informacji = pęk jeszcze nieodczytany: jeszcze nie gotowe.
  const r = await rig(t);
  r.svc.acceptStateFrame(frame(1, false, false));
  assert.equal(r.svc.agentReportGate(), "pending");
  // Pęk odczytany, nikt nie wyłączył, informacja pokazana: otwarte.
  r.svc.acceptStateFrame(frame(2, true, true));
  assert.equal(r.svc.agentReportGate(), "open");
  // Człowiek wyłącza w aplikacji: ramka z identyfikatorem, zapis w pliku stanu = wyłączone.
  r.svc.acceptStateFrame(frame(3, false, true, { offId: OFF_ID }));
  assert.equal(r.svc.agentReportGate(), "off");
  // Ramka „wyłączone” po pokazaniu informacji (np. zmienna widziana tylko przez aplikację) = wyłączone.
  const s = await rig(t);
  s.svc.acceptStateFrame(frame(1, false, true));
  assert.equal(s.svc.agentReportGate(), "off");
  // Każdy powód bramki ma dokładnie jedną przyczynę.
  const want: Record<string, string> = {
    "token-empty": "inactive", channel: "inactive", sandbox: "inactive", "no-app-frame": "pending", "notice-not-shown": "pending",
    "lock-file": "off", env: "off", "file-off": "off", "off-seen": "off", "remote-off": "off", "usage-not-asked": "off",
  };
  for (const reason of GATE_REASONS) {
    if (reason === "open") { assert.equal(agentReportGateOf({ open: true, reason }, null), "open"); continue; }
    if (reason === "app-off") {
      assert.equal(agentReportGateOf({ open: false, reason }, { noticeShown: false }), "pending");
      assert.equal(agentReportGateOf({ open: false, reason }, null), "pending");
      assert.equal(agentReportGateOf({ open: false, reason }, { noticeShown: true }), "off");
      continue;
    }
    assert.equal(agentReportGateOf({ open: false, reason }, { noticeShown: true }), want[reason], reason);
  }
});
