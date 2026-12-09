/** Informacja o raportach po stronie usługi: wysyłka nie rusza przed ramką aplikacji z zapisem „informacja pokazana”
 *  w wersji wymaganej przez schemat (aplikacja wysyła ją po pokazaniu wiersza w „What's new” albo po geście
 *  w Settings › About). Wiersze zebrane wcześniej czekają w kolejce; wyłączenie widziane w pliku zostaje po jego
 *  usunięciu (także po restarcie usługi), dopóki aplikacja nie przyśle przejścia z „wyłączone” na „włączone”, które
 *  potwierdza właśnie to wyłączenie.
 *
 *  Wyłącznie atrapa serwera na `127.0.0.1` z portem 0; token to atrapa sklejana z części. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { TelemetryService } from "./service";
import { SCHEMA } from "./schema";
import { telemetryFiles, type TelemetryFiles } from "./state";
import { CTX, SCRUB_CTX } from "./testing/suite";
import { FakeCollector } from "./testing/fake-collector";

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Informacji", "0123456789"].join("");

function frame(n: number, enabled: boolean, noticeShown: boolean, noticeVersion = SCHEMA.notice_version, offAck?: string | null) {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown, noticeVersion, ...(offAck ? { offAck } : {}) };
}

type Ctx = { after(fn: () => unknown): void };

async function rig(t: Ctx, reuse?: { fake: FakeCollector; files: TelemetryFiles }): Promise<{ svc: TelemetryService; fake: FakeCollector; files: TelemetryFiles }> {
  const fake = reuse?.fake ?? await new FakeCollector().listen();
  const files = reuse?.files ?? telemetryFiles({ home: mkdtempSync(join(tmpdir(), "mo-tel7-")) });
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, scrub: SCRUB_CTX, poison: CTX, random: () => 0,
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
  });
  t.after(async () => { try { await svc.shutdown(); } finally { if (!reuse) await fake.close(); } });
  return { svc, fake, files };
}

test("nic nie wychodzi do atrapy przed ramką z informacją pokazaną; po niej czekające wiersze wychodzą", async (t) => {
  const r = await rig(t);
  assert.equal(r.svc.active, true);
  // Usługa startuje przed ramką aplikacji: wiersz czeka w kolejce.
  assert.equal(r.svc.emit("service_started", { supervised: true }), true);
  await r.svc.sender!.flush();
  assert.equal(r.fake.sends().length, 0, "bez ramki aplikacji nic nie wychodzi");

  // Aplikacja: włączone, informacja jeszcze niepokazana.
  assert.equal(r.svc.acceptStateFrame(frame(1, true, false)), true);
  assert.equal(r.svc.status().errors.reason, "notice-not-shown");
  assert.equal(r.svc.status().usage.reason, "notice-not-shown");
  await r.svc.sender!.flush();
  assert.equal(r.fake.sends().length, 0, "przed informacją nic nie wychodzi");
  assert.equal(r.fake.reqs.length, 0, "ani wysyłka, ani pobranie zdalnej konfiguracji");
  assert.equal(r.svc.status().installId, null, "identyfikator nie powstaje przed informacją");

  // Informacja pokazana w starszej wersji niż wymaga schemat: dalej zamknięte.
  assert.equal(r.svc.acceptStateFrame(frame(2, true, true, SCHEMA.notice_version - 1)), true);
  await r.svc.sender!.flush();
  assert.equal(r.fake.reqs.length, 0);

  // Zapis „informacja pokazana” w wersji ze schematu: bramka otwarta, czekający wiersz wychodzi do atrapy.
  assert.equal(r.svc.acceptStateFrame(frame(3, true, true)), true);
  assert.equal(r.svc.status().errors.reason, "open");
  await r.svc.sender!.flush();
  assert.ok(r.fake.sends().length > 0, "po informacji wiersz wyszedł");
  assert.ok(r.fake.events().some((e) => e.event === "service_started"));
  for (const req of r.fake.reqs) assert.ok(req.url.startsWith("/"), "tylko atrapa na pętli zwrotnej");
});

test("plik blokady zobaczony raz zamyka do końca życia procesu; otwiera dopiero gest, który potwierdza to wyłączenie", async (t) => {
  const r = await rig(t);
  r.svc.acceptStateFrame(frame(1, true, true));
  mkdirSync(r.files.dir, { recursive: true });
  writeFileSync(join(r.files.dir, "disabled"), "");
  assert.equal(r.svc.status().errors.reason, "lock-file");
  rmSync(join(r.files.dir, "disabled"));
  const s = r.svc.status();
  assert.equal(s.errors.reason, "file-off", "usunięcie pliku niczego nie włącza; wyłączenie leży w pliku stanu");
  assert.equal(s.offSeen, true, "aplikacja dostaje sygnał, żeby zapisać wyłączenie u siebie");
  // Ten sam stan powtórzony nie zdejmuje zatrzasku.
  r.svc.acceptStateFrame(frame(2, true, true));
  assert.equal(r.svc.status().errors.reason, "file-off");
  // Aplikacja zapisała wyłączenie, potem człowiek włączył gestem: zdjął wyłączenie z pliku i potwierdził je w ramce.
  r.svc.acceptStateFrame(frame(3, false, true));
  writeFileSync(r.files.state, "{}\n");
  r.svc.acceptStateFrame(frame(4, true, true, SCHEMA.notice_version, s.offId));
  assert.equal(r.svc.status().errors.reason, "open");
  assert.equal(r.svc.status().offSeen, false);
});

test("scenariusz: wyłączenie, którego aplikacja nie zdążyła zobaczyć po geście „włącz”, nie ginie; po restarcie nic nie wychodzi", async (t) => {
  const r = await rig(t);
  r.svc.acceptStateFrame(frame(1, true, true));
  await r.svc.sender!.flush();
  mkdirSync(r.files.dir, { recursive: true });
  // Wyłączenie, które człowiek widział w Ustawieniach. Od tej chwili nic nie może wyjść.
  const before = r.fake.reqs.length;
  writeFileSync(join(r.files.dir, "disabled"), "");
  r.svc.status();
  rmSync(join(r.files.dir, "disabled"));
  const seen = r.svc.status().offId!;
  r.svc.acceptStateFrame(frame(2, false, true));
  // Gest „włącz”: aplikacja zdejmuje wyłączenie z pliku, ramka „włączone” idzie inną drogą niż pytania o stan.
  writeFileSync(r.files.state, "{}\n");
  // Zanim ramka dotarła i zanim aplikacja znowu zapytała: plik blokady założony i usunięty; widziała go tylko usługa.
  writeFileSync(join(r.files.dir, "disabled"), "");
  r.svc.status();
  rmSync(join(r.files.dir, "disabled"));
  r.svc.acceptStateFrame(frame(3, true, true, SCHEMA.notice_version, seen));
  const after = r.svc.status();
  assert.equal(after.errors.open, false, "gest potwierdził starsze wyłączenie; nowe wygrywa");
  assert.equal(after.offSeen, true);
  assert.notEqual(after.offId, seen);
  assert.equal(r.svc.emit("service_started", { supervised: true }), false, "zamknięta bramka nie przyjmuje wierszy");
  await r.svc.sender!.flush();
  assert.equal(r.fake.reqs.length, before, "nic nie wyszło do atrapy");
  // Ustawienia zamknięte, aplikacja nie zapytała. Restart usługi; pęk kluczy nadal mówi „włączone”.
  await r.svc.shutdown();
  const next = await rig(t, { fake: r.fake, files: r.files });
  next.svc.acceptStateFrame(frame(1, true, true, SCHEMA.notice_version, seen));
  assert.equal(next.svc.status().errors.open, false, "nowa usługa zna wyłączenie z pliku stanu");
  assert.equal(next.svc.status().offId, after.offId);
  assert.equal(next.svc.emit("service_started", { supervised: true }), false);
  await next.svc.sender!.flush();
  assert.equal(r.fake.reqs.length, before, "po restarcie też nic nie wyszło");
  // Człowiek widzi to wyłączenie (aplikacja je zapisała) i dopiero teraz włącza ponownie.
  next.svc.acceptStateFrame(frame(2, false, true));
  writeFileSync(r.files.state, "{}\n");
  next.svc.acceptStateFrame(frame(3, true, true, SCHEMA.notice_version, after.offId));
  assert.equal(next.svc.status().errors.open, true);
});

test("`enabled:false` z polecenia albo trasy: ramka z „wyłączone” na „włączone” otwiera dopiero, gdy gest zdjął je z pliku", async (t) => {
  const r = await rig(t);
  r.svc.acceptStateFrame(frame(1, true, true));
  assert.equal(r.svc.status().errors.reason, "open");
  // `dockd telemetry off` albo `POST /api/telemetry/switch`: zapis w pliku stanu (zostaje informacja z instalatora).
  mkdirSync(r.files.dir, { recursive: true });
  writeFileSync(r.files.state, JSON.stringify({ noticeShown: "installer", noticeVersion: SCHEMA.notice_version }));
  r.svc.switchOff();
  assert.equal(r.svc.status().errors.reason, "file-off");
  // Aplikacja zobaczyła wyłączenie i zapisała je u siebie.
  r.svc.acceptStateFrame(frame(2, false, true));
  // Ramka „włączone” przy pliku, który nadal mówi `enabled:false`: zamknięte.
  r.svc.acceptStateFrame(frame(3, true, true));
  assert.equal(r.svc.status().errors.reason, "file-off");
  r.svc.acceptStateFrame(frame(4, false, true));
  // Gest w Ustawieniach: aplikacja zapisuje plik bez `enabled` (tę samą treść składa `TelemetryFiles.clearOff`),
  // potem wysyła ramkę „włączone” z identyfikatorem wyłączenia, które człowiek widział.
  const seen = r.svc.status().offId;
  assert.match(seen ?? "", /^[0-9a-f]{32}$/);
  writeFileSync(r.files.state, JSON.stringify({ noticeShown: "installer", noticeVersion: SCHEMA.notice_version }) + "\n");
  r.svc.acceptStateFrame(frame(5, true, true, SCHEMA.notice_version, seen));
  assert.equal(r.svc.status().errors.reason, "open");
  assert.equal(r.svc.status().offSeen, false);
});
