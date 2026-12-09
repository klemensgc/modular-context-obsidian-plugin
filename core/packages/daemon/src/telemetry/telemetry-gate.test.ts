/** Bramka, stan na dysku, identyfikator instalacji, ramki od aplikacji, pieczęć i polecenie `dockd telemetry`.
 *  Token w testach to atrapa sklejana z części; żaden test nie otwiera połączenia sieciowego. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CONSENT_MODEL, decide, envOff, envVarOff, GATE_REASONS, type AppSwitch, type Channel, type ConsentModel, type GateInput, type RemoteLimits } from "./gate";
import { ensureInstallId, lockFilePresent, readFileState, readInstallId, resetInstallId, telemetryFiles, writeOff, type TelemetryFiles } from "./state";
import { canonicalJson, parseTelemetryKeyFrame, parseTelemetryStateFrame, sealWith, TelemetrySeal } from "./seal";
import { TelemetryControl } from "./control";
import { SCHEMA } from "./schema";
import { telemetryMain } from "../telemetry-cli";
import { SupervisorFrameDecoder, SupervisorLink, type SupervisorFrame } from "../remote/supervisor-frames";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const TOKEN = ["atrapa", "tokenu", "projektu"].join("-");
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const NOTICE = SCHEMA.notice_version;
const ON: AppSwitch = { enabled: true, noticeShown: true, noticeVersion: NOTICE, usage: null };

function tmpFiles(): TelemetryFiles {
  const home = mkdtempSync(join(tmpdir(), "mo-tel-"));
  return telemetryFiles({ home });
}

const base = (o: Partial<GateInput> = {}): GateInput => ({
  token: TOKEN, channel: "stable", devToken: false, sandbox: false, lockFile: false, envOff: false, fileOff: false,
  offSeen: false, remote: null, app: ON, noticeVersionRequired: NOTICE, ...o,
});

// ── Tabela decyzji ───────────────────────────────────────────────────────────

test("tabela decyzji: wiersze wypisane wprost (errors | usage | identyfikator)", () => {
  const rows: Array<[string, Partial<GateInput>, string, string, boolean]> = [
    ["wszystko włączone", {}, "open", "open", true],
    ["pusty token", { token: "" }, "token-empty", "token-empty", false],
    ["kanał other (fork)", { channel: "other" }, "channel", "channel", false],
    ["kanał dev bez tokenu deweloperskiego", { channel: "dev" }, "channel", "channel", false],
    ["kanał dev z tokenem deweloperskim", { channel: "dev", devToken: true }, "open", "open", true],
    ["kanał candidate", { channel: "candidate" }, "open", "open", true],
    ["piaskownica", { sandbox: true }, "sandbox", "sandbox", false],
    ["plik blokady", { lockFile: true }, "lock-file", "lock-file", false],
    ["zmienna", { envOff: true }, "env", "env", false],
    ["enabled:false w pliku", { fileOff: true }, "file-off", "file-off", false],
    ["wyłączenie widziane wcześniej", { offSeen: true }, "off-seen", "off-seen", false],
    ["zdalnie wszystko", { remote: { disableAll: true } }, "remote-off", "remote-off", false],
    ["zdalnie same błędy", { remote: { disableErrors: true } }, "remote-off", "open", true],
    ["zdalnie samo użycie", { remote: { disableUsage: true } }, "open", "remote-off", true],
    ["bez ramki aplikacji", { app: null }, "no-app-frame", "no-app-frame", false],
    ["aplikacja: wyłączone", { app: { ...ON, enabled: false } }, "app-off", "app-off", false],
    ["informacja niepokazana", { app: { ...ON, noticeShown: false } }, "notice-not-shown", "notice-not-shown", false],
    ["informacja w wersji niższej niż wymagana", { app: { ...ON, noticeVersion: NOTICE - 1 } }, "notice-not-shown", "notice-not-shown", false],
    ["informacja w wersji równej wymaganej", { app: { ...ON, noticeVersion: NOTICE } }, "open", "open", true],
    ["informacja w wersji wyższej niż wymagana", { app: { ...ON, noticeVersion: NOTICE + 1 } }, "open", "open", true],
    ["podbita wymagana wersja, informacja w starej", { noticeVersionRequired: NOTICE + 1 }, "notice-not-shown", "notice-not-shown", false],
    ["wersja informacji nie jest liczbą", { app: { ...ON, noticeVersion: Number.NaN } }, "notice-not-shown", "notice-not-shown", false],
    ["stara wersja informacji, model z pytaniem o użycie i odpowiedzią tak", { model: "notice-errors-ask-usage", app: { ...ON, noticeVersion: NOTICE - 1, usage: true } }, "notice-not-shown", "notice-not-shown", false],
    ["model z pytaniem o użycie, brak odpowiedzi", { model: "notice-errors-ask-usage" }, "open", "usage-not-asked", true],
    ["model z pytaniem o użycie, odpowiedź nie", { model: "notice-errors-ask-usage", app: { ...ON, usage: false } }, "open", "usage-not-asked", true],
    ["model z pytaniem o użycie, odpowiedź tak", { model: "notice-errors-ask-usage", app: { ...ON, usage: true } }, "open", "open", true],
    ["pusty token wygrywa z resztą", { token: "", lockFile: true, app: null }, "token-empty", "token-empty", false],
    ["plik blokady wygrywa ze zmienną", { lockFile: true, envOff: true }, "lock-file", "lock-file", false],
  ];
  for (const [name, o, e, u, id] of rows) {
    const d = decide(base(o));
    assert.deepEqual([d.errors.reason, d.usage.reason, d.installIdAllowed], [e, u, id], name);
    assert.equal(d.errors.open, e === "open", name);
    assert.equal(d.usage.open, u === "open", name);
  }
});

test("model zgody domyślnie: jeden przełącznik na błędy i użycie (`notice`)", () => {
  assert.equal(CONSENT_MODEL, "notice");
  const d = decide(base({ app: { ...ON, usage: false } }));
  assert.ok(d.errors.open && d.usage.open, "w modelu `notice` pole `usage` w ramce niczego nie zmienia");
});

function* allInputs(): Generator<GateInput> {
  const channels: Channel[] = ["stable", "candidate", "dev", "other"];
  const remotes: Array<RemoteLimits | null> = [null, {}, { disableAll: true }, { disableErrors: true }, { disableUsage: true }];
  const apps: Array<AppSwitch | null> = [null];
  // Wersja informacji: niższa, równa i wyższa niż wymagana.
  for (const enabled of [true, false]) for (const noticeShown of [true, false]) for (const noticeVersion of [NOTICE - 1, NOTICE, NOTICE + 1])
    for (const usage of [null, true, false]) apps.push({ enabled, noticeShown, noticeVersion, usage });
  const models: ConsentModel[] = ["notice", "notice-errors-ask-usage"];
  const b = [false, true];
  for (const token of ["", TOKEN]) for (const channel of channels) for (const devToken of b) for (const sandbox of b)
    for (const lockFile of b) for (const envOff of b) for (const fileOff of b) for (const offSeen of b)
      for (const remote of remotes) for (const app of apps) for (const model of models)
        yield { token, channel, devToken, sandbox, lockFile, envOff, fileOff, offSeen, remote, app, noticeVersionRequired: NOTICE, model };
}

test("tabela decyzji: wszystkie kombinacje wejść spełniają reguły bramki", () => {
  let n = 0;
  let seenOld = 0;
  let seenEqualOpen = 0;
  for (const i of allInputs()) {
    n++;
    const d = decide(i);
    const official = i.channel === "stable" || i.channel === "candidate" || (i.channel === "dev" && i.devToken);
    const userOn = !!i.app && i.app.enabled && i.app.noticeShown && i.app.noticeVersion >= i.noticeVersionRequired;
    const anyOff = !i.token || !official || i.sandbox || i.lockFile || i.envOff || i.fileOff || i.offSeen || !!i.remote?.disableAll;
    const errorsOpen = !anyOff && userOn && !i.remote?.disableErrors;
    const usageOpen = !anyOff && userOn && !i.remote?.disableUsage && (i.model !== "notice-errors-ask-usage" || i.app?.usage === true);
    const ctx = JSON.stringify(i);
    assert.equal(d.errors.open, errorsOpen, `errors ${ctx}`);
    assert.equal(d.usage.open, usageOpen, `usage ${ctx}`);
    assert.equal(d.installIdAllowed, errorsOpen || usageOpen, `id ${ctx}`);
    assert.ok(GATE_REASONS.includes(d.errors.reason) && GATE_REASONS.includes(d.usage.reason), ctx);
    assert.equal(d.errors.reason === "open", d.errors.open, ctx);
    assert.equal(d.usage.reason === "open", d.usage.open, ctx);
    // Bez ramki aplikacji i bez pokazanej informacji (także pokazanej w starszej wersji) nic nie jest otwarte.
    const noticeOld = !!i.app && i.app.noticeVersion < i.noticeVersionRequired;
    if (!i.app || !i.app.noticeShown || noticeOld) assert.ok(!d.errors.open && !d.usage.open && !d.installIdAllowed, ctx);
    if (noticeOld) {
      seenOld++;
      if (i.app?.noticeShown && d.errors.reason !== "notice-not-shown") assert.ok(GATE_REASONS.indexOf(d.errors.reason) < GATE_REASONS.indexOf("notice-not-shown"), ctx);
    }
    if (i.app && i.app.noticeVersion === i.noticeVersionRequired && d.errors.open) seenEqualOpen++;
  }
  assert.ok(n > 50_000, `kombinacji: ${n}`);
  assert.ok(seenOld > 0 && seenEqualOpen > 0, "generator obejmuje wersję niższą (zamknięte) i równą (otwarte)");
});

test("tabela decyzji: każdy wyłącznik umie tylko zamykać (włączenie dowolnego nie otwiera żadnego strumienia)", () => {
  const closers: Array<(i: GateInput) => GateInput> = [
    (i) => ({ ...i, token: "" }), (i) => ({ ...i, channel: "other" }), (i) => ({ ...i, sandbox: true }),
    (i) => ({ ...i, lockFile: true }), (i) => ({ ...i, envOff: true }), (i) => ({ ...i, fileOff: true }),
    (i) => ({ ...i, offSeen: true }), (i) => ({ ...i, remote: { ...(i.remote ?? {}), disableAll: true } }),
    (i) => ({ ...i, remote: { ...(i.remote ?? {}), disableErrors: true } }), (i) => ({ ...i, remote: { ...(i.remote ?? {}), disableUsage: true } }),
    (i) => ({ ...i, noticeVersionRequired: i.noticeVersionRequired + 1 }),
  ];
  let k = 0;
  for (const i of allInputs()) {
    if (k++ % 7 !== 0) continue;
    const d = decide(i);
    for (const c of closers) {
      const e = decide(c(i));
      assert.ok(!e.errors.open || d.errors.open, `errors otwarte przez wyłącznik: ${JSON.stringify(i)}`);
      assert.ok(!e.usage.open || d.usage.open, `usage otwarte przez wyłącznik: ${JSON.stringify(i)}`);
    }
    // Zdalna konfiguracja z dowolnymi polami nie otwiera niczego, co bez niej jest zamknięte.
    const noRemote = decide({ ...i, remote: null });
    assert.ok(!d.errors.open || noRemote.errors.open, JSON.stringify(i));
    assert.ok(!d.usage.open || noRemote.usage.open, JSON.stringify(i));
  }
});

// ── Zmienne środowiskowe ─────────────────────────────────────────────────────

test("tabela wartości zmiennych: co wyłącza, a co nie", () => {
  const rows: Array<["MO_TELEMETRY" | "MODULAROS_TELEMETRY_DISABLED" | "DO_NOT_TRACK", string | undefined, boolean]> = [
    ["MO_TELEMETRY", "0", true], ["MO_TELEMETRY", "false", true], ["MO_TELEMETRY", "off", true], ["MO_TELEMETRY", "no", true],
    ["MO_TELEMETRY", "disabled", true], ["MO_TELEMETRY", "FALSE", true], ["MO_TELEMETRY", " Off ", true], ["MO_TELEMETRY", "NO", true],
    ["MO_TELEMETRY", "1", false], ["MO_TELEMETRY", "true", false], ["MO_TELEMETRY", "on", false], ["MO_TELEMETRY", "", false],
    ["MO_TELEMETRY", undefined, false], ["MO_TELEMETRY", "yes", false],
    ["MODULAROS_TELEMETRY_DISABLED", "1", true], ["MODULAROS_TELEMETRY_DISABLED", "true", true], ["MODULAROS_TELEMETRY_DISABLED", "yes", true],
    ["MODULAROS_TELEMETRY_DISABLED", "0", false], ["MODULAROS_TELEMETRY_DISABLED", "false", false], ["MODULAROS_TELEMETRY_DISABLED", "", false],
    ["MODULAROS_TELEMETRY_DISABLED", undefined, false],
    ["DO_NOT_TRACK", "1", true], ["DO_NOT_TRACK", "true", true], ["DO_NOT_TRACK", "yes", true], ["DO_NOT_TRACK", "2", true],
    ["DO_NOT_TRACK", "  1 ", true], ["DO_NOT_TRACK", "0", false], ["DO_NOT_TRACK", "false", false], ["DO_NOT_TRACK", "False", false],
    ["DO_NOT_TRACK", "", false], ["DO_NOT_TRACK", "   ", false], ["DO_NOT_TRACK", undefined, false],
  ];
  for (const [name, value, off] of rows) assert.equal(envVarOff(name, value), off, `${name}=${JSON.stringify(value)}`);
});

test("zmienne: pierwsza wyłączająca wygrywa; żadna wartość niczego nie włącza", () => {
  assert.equal(envOff({}), null);
  assert.equal(envOff({ MO_TELEMETRY: "1", DO_NOT_TRACK: "0" }), null);
  assert.equal(envOff({ DO_NOT_TRACK: "1" }), "DO_NOT_TRACK");
  assert.equal(envOff({ MO_TELEMETRY: "off", DO_NOT_TRACK: "1" }), "MO_TELEMETRY");
  const files = tmpFiles();
  const c = new TelemetryControl({ files, env: { MO_TELEMETRY: "1" }, token: TOKEN, channel: "stable", sandbox: false });
  assert.equal(c.decision().errors.reason, "no-app-frame", "MO_TELEMETRY=1 nie zastępuje ramki aplikacji");
  const d = new TelemetryControl({ files, env: { DO_NOT_TRACK: "1" }, token: TOKEN, channel: "stable", sandbox: false });
  d.acceptStateFrame(stateFrame(1, true));
  assert.equal(d.decision().errors.reason, "env");
  assert.equal(d.decision().usage.reason, "env");
  assert.equal(d.installId(), null);
});

// ── Stan na dysku, plik blokady, identyfikator ───────────────────────────────

function stateFrame(n: number, enabled: boolean, noticeShown = true, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return { t: "telemetry.state", v: 1, n, enabled, noticeShown, noticeVersion: NOTICE, ...extra };
}

function control(files: TelemetryFiles, env: Record<string, string | undefined> = {}) {
  const logs: Array<[string, unknown]> = [];
  const c = new TelemetryControl({ files, env, token: TOKEN, channel: "stable", sandbox: false, log: (e, f) => logs.push([e, f]) });
  return { c, logs };
}

test("bez ramki od aplikacji bramka jest zamknięta, nawet z `enabled: true` i informacją w pliku", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: 1 }));
  const { c } = control(files);
  const d = c.decision();
  assert.deepEqual([d.errors.open, d.usage.open, d.errors.reason], [false, false, "no-app-frame"]);
  assert.equal(c.installId(), null);
  assert.equal(existsSync(files.installId), false);
  assert.equal(c.status().appFrame, false);
});

test("bez pokazanej informacji bramka zamknięta i brak identyfikatora; po informacji identyfikator powstaje", () => {
  const files = tmpFiles();
  const { c } = control(files);
  assert.ok(c.acceptStateFrame(stateFrame(1, true, false)));
  assert.equal(c.decision().errors.reason, "notice-not-shown");
  assert.equal(c.installId(), null);
  assert.equal(c.resetInstallId(), null);
  assert.equal(existsSync(files.installId), false, "identyfikator nie istnieje przed informacją");
  assert.ok(c.acceptStateFrame(stateFrame(2, true, true)));
  assert.equal(c.decision().errors.open, true);
  const id = c.installId();
  assert.match(id ?? "", UUID_V4);
  assert.equal(c.installId(), id, "drugi odczyt zwraca ten sam");
  assert.equal(statSync(files.installId).mode & 0o777, 0o600);
  assert.equal(statSync(files.dir).mode & 0o777, 0o700);
});

test("informacja pokazana w starszej wersji: bramka zamknięta i brak identyfikatora; po nowej wersji otwarte", () => {
  assert.ok(Number.isSafeInteger(NOTICE) && NOTICE >= 1, "schemat ma wersję informacji");
  const files = tmpFiles();
  const { c } = control(files);
  assert.ok(c.acceptStateFrame(stateFrame(1, true, true, { noticeVersion: NOTICE - 1 })));
  const d = c.decision();
  assert.deepEqual([d.errors.open, d.usage.open, d.installIdAllowed], [false, false, false]);
  assert.deepEqual([d.errors.reason, d.usage.reason], ["notice-not-shown", "notice-not-shown"]);
  assert.equal(c.installId(), null);
  assert.equal(c.resetInstallId(), null);
  assert.equal(existsSync(files.installId), false, "identyfikator nie powstaje przy starej wersji informacji");
  assert.ok(c.acceptStateFrame(stateFrame(2, true, true, { noticeVersion: NOTICE })));
  assert.equal(c.decision().errors.open, true);
  assert.match(c.installId() ?? "", UUID_V4);
});

test("podbita wymagana wersja informacji: ramka z poprzednią wersją niczego nie otwiera", () => {
  const files = tmpFiles();
  const c = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false, noticeVersionRequired: NOTICE + 1 });
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.reason, "notice-not-shown");
  assert.equal(c.decision().usage.reason, "notice-not-shown");
  assert.equal(c.installId(), null);
  assert.equal(existsSync(files.installId), false);
  c.acceptStateFrame(stateFrame(2, true, true, { noticeVersion: NOTICE + 1 }));
  assert.equal(c.decision().errors.open, true);
});

test("`enabled: true` wpisane ręcznie do pliku stanu niczego nie włącza", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, false));
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: 9 }));
  const d = c.decision();
  assert.equal(d.errors.open || d.usage.open, false);
  assert.equal(d.errors.reason, "app-off");
  assert.equal(c.installId(), null);
});

const APP_OFF = "a7".repeat(16);
const APP_OFF_2 = "b8".repeat(16);

test("wyłączenie w aplikacji trafia do pliku stanu, który czytają instalator i aktualizator; zdejmuje je tylko gest „włącz”", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.open, true);
  assert.equal(readFileState(files).off, false);
  c.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF }));
  assert.equal(c.status().offId, APP_OFF, "identyfikator nadany przez aplikację");
  assert.deepEqual([readFileState(files).off, readFileState(files).offId], [true, APP_OFF], "wyłączenie leży w pliku, zanim status je pokaże");
  assert.match(readFileSync(files.state, "utf8"), /"enabled"\s*:\s*false/, "ten sam zapis, który czyta instalator");
  // Restart usługi: plik nadal wyłącza, ramka „włączone” bez potwierdzenia nic nie otwiera.
  const { c: next } = control(files);
  next.acceptStateFrame(stateFrame(1, true));
  assert.equal(next.decision().errors.open, false);
  // Gest „włącz”: aplikacja poprawia plik (to wyłączenie widziała) i potwierdza identyfikator.
  next.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF_2 }));
  assert.equal(next.status().offId, APP_OFF, "kolejna ramka „wyłączone” nie zmienia identyfikatora");
  writeFileSync(files.state, "{}\n");
  next.acceptStateFrame(stateFrame(3, true, true, { offAck: APP_OFF }));
  assert.equal(next.decision().errors.open, true);
  assert.equal(readFileState(files).off, false);
});

test("ramka „wyłączone” z pustego pęku nie nadpisuje zgody z instalatora i nie zatrzaskuje wyłączenia", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  const installer = JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: NOTICE }) + "\n";
  writeFileSync(files.state, installer);
  const { c } = control(files);
  // Pierwsza ramka aplikacji bez wpisu w pęku: „jeszcze brak decyzji”, nie wyłączenie.
  c.acceptStateFrame(stateFrame(1, false, false, { noticeVersion: 0 }));
  assert.equal(c.decision().errors.open, false, "bramka zamknięta jak dotąd");
  assert.equal(readFileSync(files.state, "utf8"), installer, "plik z instalatora bez zmian");
  assert.equal(readFileState(files).off, false);
  assert.equal(c.status().offSeen, false);
  // Aplikacja przejmuje zgodę z instalatora: następna ramka otwiera bramkę bez potwierdzenia.
  c.acceptStateFrame(stateFrame(2, true));
  assert.equal(c.decision().errors.open, true);
  // Ramka „wyłączone” wymuszona samą zmienną środowiska w aplikacji (wpis w pęku nadal „włączone”): to samo.
  c.acceptStateFrame(stateFrame(3, false));
  assert.equal(c.decision().errors.open, false);
  assert.equal(readFileSync(files.state, "utf8"), installer, "zmienna nie trafia do pliku na stałe");
  assert.equal(c.status().offSeen, false);
  c.acceptStateFrame(stateFrame(4, true));
  assert.equal(c.decision().errors.open, true, "po zdjęciu zmiennej ramka z pęku otwiera bez gestu");
});

test("gest „włącz” tuż po „wyłącz”, zanim aplikacja zobaczyła wpis w pliku: usługa zdejmuje własny wpis", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  c.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF }));
  assert.equal(readFileState(files).offId, APP_OFF);
  // Aplikacja nie poprawiała pliku (nie widziała wpisu); ramka „włączone” potwierdza jej własne wyłączenie.
  c.acceptStateFrame(stateFrame(3, true, true, { offAck: APP_OFF }));
  assert.equal(c.decision().errors.open, true, "jeden gest wystarcza");
  assert.equal(readFileState(files).off, false, "wpis zdjęty z pliku, kolejny start usługi go nie zatrzaśnie");
  assert.equal(c.status().offSeen, false);
  // Inne wyłączenie w pliku (polecenie) nie jest zdejmowane potwierdzeniem cudzego identyfikatora.
  c.acceptStateFrame(stateFrame(4, false, true, { offId: APP_OFF_2 }));
  writeOff(files, "c9".repeat(16));
  c.acceptStateFrame(stateFrame(5, true, true, { offAck: APP_OFF_2 }));
  assert.equal(c.decision().errors.open, false);
  assert.equal(readFileState(files).offId, "c9".repeat(16));
});

test("wpisu z potwierdzonym identyfikatorem nie da się zdjąć z pliku: wyłączenie zostaje pod nowym identyfikatorem", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  c.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF }));
  // Katalog telemetrii tylko do odczytu: plik nadal mówi „wyłączone”, zdjęcie wpisu się nie uda.
  chmodSync(files.dir, 0o500);
  try {
    c.acceptStateFrame(stateFrame(3, true, true, { offAck: APP_OFF }));
    assert.equal(c.decision().errors.open, false);
    assert.equal(c.status().offSeen, true);
    assert.notEqual(c.status().offId, APP_OFF, "nowy identyfikator: aplikacja pokaże „off”");
    assert.equal(readFileState(files).off, true);
  } finally { chmodSync(files.dir, 0o700); }
});

test("ramka „wyłączone” po „włączone” z identyfikatorem zatrzaskuje i zapisuje to wyłączenie (zgoda z instalatora przepada dopiero po geście)", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: NOTICE }));
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  c.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF }));
  assert.deepEqual([readFileState(files).off, readFileState(files).offId, readFileState(files).noticeShown], [true, APP_OFF, "installer"]);
});

test("wyłączenie w aplikacji przy błędzie zapisu pliku stanu: bramka zamknięta, zapis ponawiany przy następnej decyzji", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  // Katalog telemetrii zamieniony na zwykły plik: zapis stanu się nie uda.
  rmSync(files.dir, { recursive: true, force: true });
  mkdirSync(join(files.dir, ".."), { recursive: true });
  writeFileSync(files.dir, "");
  c.acceptStateFrame(stateFrame(2, false, true, { offId: APP_OFF }));
  assert.equal(c.decision().errors.open, false, "zamknięte mimo błędu zapisu");
  rmSync(files.dir);
  c.decision();
  assert.equal(readFileState(files).off, true, "zapis ponowiony, gdy znów się da");
  assert.equal(readFileState(files).offId, c.status().offId);
});

test("usunięcie pliku blokady niczego nie włącza (zatrzask do gestu w aplikacji, który potwierdza to wyłączenie)", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.open, true);
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.lock, "");
  assert.equal(c.decision().errors.reason, "lock-file");
  const id = c.status().offId;
  assert.match(id ?? "", /^[0-9a-f]{32}$/);
  // Wyłączenie leży w pliku stanu, zanim status je pokaże.
  assert.deepEqual(readFileState(files), { off: true, noticeShown: null, noticeVersion: null, offId: id, bad: false });
  rmSync(files.lock);
  assert.equal(c.decision().errors.reason, "file-off");
  assert.equal(c.status().offSeen, true);
  assert.equal(c.status().offId, id);
  // Agent przepisuje plik stanu na `enabled: true`: dalej zamknięte.
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: 1 }));
  assert.equal(c.decision().errors.reason, "off-seen");
  // Powtórzony stan „włączone” od aplikacji (bez przejścia przez „wyłączone”) nie zdejmuje zatrzasku, nawet z potwierdzeniem.
  c.acceptStateFrame(stateFrame(2, true, true, { offAck: id }));
  assert.equal(c.decision().errors.reason, "off-seen");
  // Przejście z „wyłączone” na „włączone” bez potwierdzenia albo z cudzym identyfikatorem: zamknięte.
  c.acceptStateFrame(stateFrame(3, false));
  c.acceptStateFrame(stateFrame(4, true));
  assert.equal(c.decision().errors.reason, "off-seen");
  c.acceptStateFrame(stateFrame(5, false));
  c.acceptStateFrame(stateFrame(6, true, true, { offAck: "0".repeat(32) }));
  assert.equal(c.decision().errors.reason, "off-seen");
  // Gest w Ustawieniach, który potwierdza właśnie to wyłączenie: otwarte.
  c.acceptStateFrame(stateFrame(7, false));
  assert.equal(c.decision().errors.open, false);
  c.acceptStateFrame(stateFrame(8, true, true, { offAck: id }));
  assert.equal(c.decision().errors.open, true);
  assert.equal(c.status().offId, null);
});

test("wyłączenie zobaczone po tym, co widział człowiek, wygrywa z gestem „włącz” i przeżywa restart usługi", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  writeFileSync(files.lock, "");
  c.decision();
  rmSync(files.lock);
  const seen = c.status().offId!;
  // Aplikacja zapisała to wyłączenie u siebie i pokazała je; człowiek zdejmuje je z pliku i włącza.
  c.acceptStateFrame(stateFrame(2, false));
  writeFileSync(files.state, "{}\n");
  // Zanim ramka „włączone” dotarła: plik blokady założony i usunięty (aplikacja go nie widziała).
  writeFileSync(files.lock, "");
  assert.equal(c.decision().errors.reason, "lock-file");
  rmSync(files.lock);
  const unseen = c.status().offId!;
  assert.notEqual(unseen, seen);
  // Wyłączenie już leży w pliku stanu, z nowym identyfikatorem.
  assert.equal(readFileState(files).offId, unseen);
  c.acceptStateFrame(stateFrame(3, true, true, { offAck: seen }));
  assert.equal(c.decision().errors.open, false, "gest potwierdził starsze wyłączenie, nie to");
  assert.equal(c.status().offSeen, true);
  // Restart usługi: nowa usługa czyta wyłączenie z pliku i nie otwiera po ramce „włączone” z pęku.
  const { c: next } = control(files);
  next.acceptStateFrame(stateFrame(1, true, true, { offAck: seen }));
  assert.equal(next.decision().errors.reason, "file-off");
  assert.equal(next.status().offId, unseen, "identyfikator z pliku zostaje");
});

test("blokada założona ponownie przed ramką „włączone” z potwierdzeniem nie ginie po zdjęciu zatrzasku", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  writeFileSync(files.lock, "");
  c.decision();
  const seen = c.status().offId!;
  c.acceptStateFrame(stateFrame(2, false));
  // Człowiek zdejmuje blokadę i włącza; zanim ramka dotarła, blokada wraca (bez decyzji usługi pomiędzy).
  rmSync(files.lock);
  writeFileSync(files.state, "{}\n");
  writeFileSync(files.lock, "");
  c.acceptStateFrame(stateFrame(3, true, true, { offAck: seen }));
  rmSync(files.lock);
  const d = c.decision();
  assert.equal(d.errors.open, false, "nowa blokada zatrzaśnięta");
  assert.equal(c.status().offSeen, true);
  assert.notEqual(c.status().offId, seen);
  assert.equal(readFileState(files).offId, c.status().offId, "wyłączenie leży w pliku stanu");
});

test("wyłączenie z pliku stanu, które leży w chwili ramki z potwierdzeniem, zostaje zatrzaśnięte po zdjęciu zatrzasku", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  writeFileSync(files.lock, "");
  c.decision();
  const seen = c.status().offId!;
  const copy = readFileSync(files.state, "utf8");
  c.acceptStateFrame(stateFrame(2, false));
  // Człowiek zdejmuje blokadę i włącza; zanim ramka dotarła, wraca kopia pliku stanu z tym samym wyłączeniem.
  rmSync(files.lock);
  writeFileSync(files.state, "{}\n");
  writeFileSync(files.state, copy);
  c.acceptStateFrame(stateFrame(3, true, true, { offAck: seen }));
  // Potem ktoś przepisuje plik na „włączone” bez gestu: zatrzask trzyma.
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "app", noticeVersion: SCHEMA.notice_version }) + "\n");
  const d = c.decision();
  assert.equal(d.errors.open, false, "wyłączenie z pliku zatrzaśnięte po zdjęciu zatrzasku");
  assert.equal(d.usage.open, false);
  assert.equal(c.status().offSeen, true);
});

test("drugie wyłączenie zapisane w pliku, który już wyłączał, dostaje własny identyfikator i wygrywa z potwierdzeniem pierwszego", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  const first = writeOff(files);
  assert.equal(c.decision().errors.reason, "file-off");
  assert.equal(c.status().offId, first);
  c.acceptStateFrame(stateFrame(2, false));
  // Drugie `dockd telemetry off` (albo trasa) bez chwili „włączone” pomiędzy.
  const second = writeOff(files);
  c.decision();
  assert.equal(c.status().offId, second);
  // Ramka potwierdza pierwsze; potem plik znika (np. usunięty przez inny proces): zatrzask trzyma.
  c.acceptStateFrame(stateFrame(3, true, true, { offAck: first }));
  rmSync(files.state);
  assert.equal(c.decision().errors.reason, "off-seen");
});

test("zapis wyłączenia, który się nie udał, jest ponawiany; zatrzask trzyma do tego czasu", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  // Katalog pod nazwą pliku stanu: zapis (zmiana nazwy pliku tymczasowego) się nie uda.
  mkdirSync(files.state);
  const { c, logs } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  writeFileSync(files.lock, "");
  c.decision();
  rmSync(files.lock);
  assert.equal(c.decision().errors.reason, "off-seen");
  assert.ok(logs.some(([e]) => e === "tel.off.save-failed"));
  const id = c.status().offId;
  rmSync(files.state, { recursive: true });
  c.decision();
  assert.equal(readFileState(files).offId, id, "zapis ponowiony przy następnej decyzji");
});

test("plik blokady obecny przed pierwszą ramką: pierwsza ramka „włączone” nie zdejmuje zatrzasku", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.lock, "");
  const { c } = control(files);
  rmSync(files.lock);
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.reason, "file-off");
  assert.equal(c.status().offSeen, true);
  assert.equal(c.installId(), null);
});

test("plik blokady jako dowiązanie, także wiszące, zamyka bramkę (jak w instalatorze i aktualizatorze)", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  symlinkSync(join(files.dir, "brak-celu"), files.lock);
  assert.equal(lockFilePresent(files), true);
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.reason, "lock-file");
  assert.equal(c.decision().usage.open, false);
  assert.equal(existsSync(join(files.dir, "brak-celu")), false);
  rmSync(files.lock);
  assert.equal(lockFilePresent(files), false);
});

test("`enabled: false` w pliku zamyka i zostaje po przepisaniu pliku", () => {
  const files = tmpFiles();
  const { c } = control(files);
  c.acceptStateFrame(stateFrame(1, true));
  writeOff(files);
  assert.equal(c.decision().errors.reason, "file-off");
  writeFileSync(files.state, JSON.stringify({ enabled: true }));
  assert.equal(c.decision().errors.reason, "off-seen");
});

test("plik stanu: zły kształt i śmieci niczego nie włączają ani nie psują odczytu", () => {
  const files = tmpFiles();
  mkdirSync(files.dir, { recursive: true });
  for (const raw of ["", "{", "[]", "null", "\"on\"", JSON.stringify({ enabled: "true" }), JSON.stringify({ enabled: 1 })]) {
    writeFileSync(files.state, raw);
    const s = readFileState(files);
    assert.equal(s.off, false, raw);
  }
  writeFileSync(files.state, JSON.stringify({ enabled: false, noticeShown: "installer", noticeVersion: 2 }));
  assert.deepEqual(readFileState(files), { off: true, noticeShown: "installer", noticeVersion: 2, offId: null, bad: false });
  // Identyfikator wyłączenia tylko w ścisłym kształcie i tylko przy `enabled: false`.
  const id = "ab".repeat(16);
  writeFileSync(files.state, JSON.stringify({ enabled: false, offId: id }));
  assert.equal(readFileState(files).offId, id);
  for (const bad of ["AB".repeat(16), "ab".repeat(15), 7, ["x"], "../ab"]) {
    writeFileSync(files.state, JSON.stringify({ enabled: false, offId: bad }));
    assert.equal(readFileState(files).offId, null, JSON.stringify(bad));
  }
  writeFileSync(files.state, JSON.stringify({ enabled: true, offId: id }));
  assert.equal(readFileState(files).offId, null);
});

test("identyfikator: losowy UUID v4, reset tworzy nowy tylko przy otwartej bramce, zły plik = brak", () => {
  const files = tmpFiles();
  assert.equal(ensureInstallId(files, false), null);
  assert.equal(existsSync(files.installId), false);
  const a = ensureInstallId(files, true);
  assert.match(a ?? "", UUID_V4);
  const b = resetInstallId(files, true);
  assert.match(b ?? "", UUID_V4);
  assert.notEqual(a, b);
  assert.equal(resetInstallId(files, false), null, "reset przy zamkniętej bramce tylko usuwa");
  assert.equal(existsSync(files.installId), false);
  writeFileSync(files.installId, "nazwa-maszyny\n");
  assert.equal(readInstallId(files), null);
  const ids = new Set(Array.from({ length: 50 }, () => resetInstallId(files, true)));
  assert.equal(ids.size, 50);
});

test("piaskownica: pliki w `<dir>/telemetry`; bramka zamknięta", () => {
  const f = telemetryFiles({ home: "/Users/test", dockDir: "/Users/test/dock" });
  assert.equal(f.dir, "/Users/test/dock/telemetry");
  const c = new TelemetryControl({ files: tmpFiles(), env: {}, token: TOKEN, channel: "stable", sandbox: true });
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.reason, "sandbox");
});

test("pusty token (stan repo): zamknięte przy każdym stanie aplikacji", () => {
  const c = new TelemetryControl({ files: tmpFiles(), env: {}, token: "", channel: "stable", sandbox: false });
  c.acceptStateFrame(stateFrame(1, true));
  assert.equal(c.decision().errors.reason, "token-empty");
  assert.equal(c.installId(), null);
});

// ── Ramki od aplikacji ───────────────────────────────────────────────────────

test("ramka telemetry.state: kształt ścisły, nadmiarowe pola i stare `n` odrzucone", () => {
  assert.deepEqual(parseTelemetryStateFrame(stateFrame(3, true, true, { usage: true })),
    { n: 3, enabled: true, noticeShown: true, noticeVersion: NOTICE, usage: true, offAck: null, offId: null });
  assert.equal(parseTelemetryStateFrame(stateFrame(3, true, true, { offAck: "cd".repeat(16) }))?.offAck, "cd".repeat(16));
  assert.equal(parseTelemetryStateFrame(stateFrame(3, false, true, { offId: "cd".repeat(16) }))?.offId, "cd".repeat(16));
  const bad: Array<Record<string, unknown>> = [
    { ...stateFrame(1, true), v: 2 }, { ...stateFrame(1, true), t: "telemetry.key" }, { ...stateFrame(1, true), extra: 1 },
    { ...stateFrame(1, true), enabled: "true" }, { ...stateFrame(1, true), noticeShown: 1 }, { ...stateFrame(1, true), n: -1 },
    { ...stateFrame(1, true), n: 1.5 }, { ...stateFrame(1, true), noticeVersion: "1" }, { ...stateFrame(1, true), usage: "yes" },
    { ...stateFrame(1, true), offAck: null }, { ...stateFrame(1, true), offAck: "CD".repeat(16) }, { ...stateFrame(1, true), offAck: 1 },
    { ...stateFrame(1, true), offId: "cd".repeat(16) }, { ...stateFrame(1, false), offId: null }, { ...stateFrame(1, false), offId: "CD".repeat(16) },
  ];
  for (const f of bad) assert.equal(parseTelemetryStateFrame(f), null, JSON.stringify(f));
  const { c } = control(tmpFiles());
  assert.ok(c.acceptStateFrame(stateFrame(5, false)));
  assert.equal(c.acceptStateFrame(stateFrame(5, true)), false, "to samo n");
  assert.equal(c.acceptStateFrame(stateFrame(4, true)), false, "starsze n");
  assert.equal(c.decision().errors.reason, "app-off");
});

const KEY = Buffer.alloc(32, 7);

test("ramki przez rurę nadzorcy: przed `remote.hello` pomijane, klucz raz, kształt sprawdzany", () => {
  const files = tmpFiles();
  const { c, logs } = control(files);
  const ignored: string[] = [];
  const link = new SupervisorLink({ hello: () => undefined, state: () => undefined, deny: () => undefined,
    telemetry: (raw) => { c.acceptStateFrame(raw); }, telemetryKey: (raw) => { c.acceptKeyFrame(raw); } }, (w) => ignored.push(w));
  const frames: SupervisorFrame[] = [];
  const dec = new SupervisorFrameDecoder((f) => frames.push(f), () => undefined);
  const line = (o: unknown) => JSON.stringify(o) + "\n";
  dec.push(line(stateFrame(1, true)));
  dec.push(line({ t: "telemetry.key", v: 1, key: KEY.toString("base64url") }));
  dec.push(line({ t: "remote.hello", v: 1, supKey: Buffer.alloc(32, 1).toString("base64url") }));
  dec.push(line(stateFrame(2, true)));
  dec.push(line({ t: "telemetry.key", v: 1, key: KEY.toString("base64url") }));
  dec.push(line({ t: "telemetry.key", v: 1, key: Buffer.alloc(32, 8).toString("base64url") }));
  for (const f of frames) link.accept(f);
  assert.deepEqual(ignored, ["before-hello", "before-hello", "key-again"]);
  assert.equal(c.decision().errors.open, true);
  assert.ok(c.seal.hasKey);
  const s = { event: "feedback_submitted", id: "R-0001", props: { kind: "problem" } };
  assert.ok(c.seal.verify(s, sealWith(KEY, s)), "przyjęty pierwszy klucz po hello");
  const text = JSON.stringify(logs);
  assert.ok(!text.includes(KEY.toString("base64url")) && !text.includes(KEY.toString("hex")), "klucz nigdy w logu");
});

test("ramka telemetry.key: zły kształt odrzucony, klucz nie trafia do logu", () => {
  for (const f of [{ t: "telemetry.key", v: 1, key: "krotki" }, { t: "telemetry.key", v: 1, key: KEY.toString("base64url"), x: 1 },
    { t: "telemetry.key", v: 2, key: KEY.toString("base64url") }, { t: "telemetry.state", v: 1, key: KEY.toString("base64url") }]) {
    assert.equal(parseTelemetryKeyFrame(f), null, JSON.stringify(f));
  }
  const { c, logs } = control(tmpFiles());
  assert.equal(c.acceptKeyFrame({ t: "telemetry.key", v: 1, key: "krotki" }), false);
  assert.equal(c.seal.hasKey, false);
  assert.ok(c.acceptKeyFrame({ t: "telemetry.key", v: 1, key: KEY.toString("base64url") }));
  assert.equal(c.acceptKeyFrame({ t: "telemetry.key", v: 1, key: Buffer.alloc(32, 1).toString("base64url") }), false, "drugi klucz pomijany");
  assert.ok(!JSON.stringify(logs).includes(KEY.toString("base64url")));
});

// ── Pieczęć ──────────────────────────────────────────────────────────────────

test("pieczęć: ważna tylko z kluczem aplikacji i dla tej samej treści; po `wipe` nieważna", () => {
  const seal = new TelemetrySeal();
  const s = { event: "feedback_submitted", id: "R-0042", props: { kind: "idea", b: 1, a: [1, { z: 1, y: 2 }] } };
  const good = sealWith(KEY, s);
  assert.equal(seal.verify(s, good), false, "bez klucza każda pieczęć nieważna");
  assert.ok(seal.setKey(KEY));
  assert.ok(seal.verify(s, good));
  assert.ok(seal.verify({ ...s, props: { a: [1, { y: 2, z: 1 }], b: 1, kind: "idea" } }, good), "kolejność kluczy bez znaczenia");
  assert.equal(seal.verify({ ...s, id: "R-0043" }, good), false);
  assert.equal(seal.verify({ ...s, event: "survey sent" }, good), false);
  assert.equal(seal.verify({ ...s, props: { ...s.props, kind: "problem" } }, good), false);
  assert.equal(seal.verify(s, sealWith(Buffer.alloc(32, 1), s)), false, "inny klucz");
  for (const junk of [undefined, null, 1, "", "x", good + "A", good.slice(1)]) assert.equal(seal.verify(s, junk), false, String(junk));
  assert.equal(seal.setKey(Buffer.alloc(32, 2)), false, "klucz raz");
  seal.wipe();
  assert.equal(seal.verify(s, good), false);
  assert.equal(canonicalJson({ b: 1, a: { d: 2, c: undefined } }), "{\"a\":{\"d\":2},\"b\":1}");
});

// ── Polecenie `dockd telemetry` ──────────────────────────────────────────────

function runCli(argv: string[], home: string, env: Record<string, string | undefined> = {}) {
  let out = "";
  let err = "";
  const code = telemetryMain(argv, { out: (s) => { out += s; }, err: (s) => { err += s; }, env, home, token: "" });
  return { code, out, err };
}

test("dockd telemetry status: z tokenem mówi o kanale budowy (oficjalny = czeka na aplikację, inny = nic nie wysyła)", () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel-cli-kanal-"));
  const run = (channel?: "stable" | "candidate" | "dev" | "other") => {
    let out = "";
    telemetryMain(["status", "--json"], { out: (s) => { out += s; }, err: () => {}, env: {}, home, token: TOKEN, ...(channel ? { channel } : {}) });
    return JSON.parse(out).errors.reason;
  };
  assert.equal(run("candidate"), "no-app-frame");
  assert.equal(run("stable"), "no-app-frame");
  assert.equal(run("dev"), "channel");
  assert.equal(run(), "channel", "bez kanału: other");
  assert.equal(existsSync(telemetryFiles({ home }).installId), false);
});

test("dockd telemetry: status, off, brak `on`; polecenie nigdy nie tworzy identyfikatora", () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel-cli-"));
  const files = telemetryFiles({ home });
  const st = runCli(["status", "--json"], home);
  assert.equal(st.code, 0);
  const doc = JSON.parse(st.out);
  assert.equal(doc.errors.open, false);
  assert.equal(doc.errors.reason, "token-empty");
  assert.equal(doc.installId, null);
  assert.match(runCli(["status"], home).out, /This build sends nothing\./);
  for (const bad of [["on"], ["enable"], [], ["status", "off"], ["reset-id"]]) {
    const r = runCli(bad, home);
    assert.equal(r.code, 2, bad.join(" "));
    assert.match(r.err, /There is no `on`/);
  }
  assert.equal(existsSync(files.state), false, "status i złe użycie niczego nie zapisują");
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.state, JSON.stringify({ enabled: true, noticeShown: "installer", noticeVersion: 3 }));
  const off = runCli(["off"], home);
  assert.equal(off.code, 0);
  assert.match(off.out, /turned off/);
  const written = JSON.parse(readFileSync(files.state, "utf8"));
  assert.match(written.offId, /^[0-9a-f]{32}$/, "każde wyłączenie ma własny identyfikator");
  assert.deepEqual(written, { enabled: false, offId: written.offId, noticeShown: "installer", noticeVersion: 3 });
  assert.equal(statSync(files.state).mode & 0o777, 0o600);
  assert.equal(JSON.parse(runCli(["status", "--json"], home).out).fileOff, true);
  assert.equal(existsSync(files.installId), false);
  const help = runCli(["--help"], home);
  assert.equal(help.code, 0);
  assert.match(help.out, /does not reach the service/);
});

test("dockd telemetry status: zmienna i plik blokady są widoczne; MC_DOCK_DIR kieruje do piaskownicy", () => {
  const home = mkdtempSync(join(tmpdir(), "mo-tel-cli-"));
  const doc = JSON.parse(runCli(["status", "--json"], home, { DO_NOT_TRACK: "1" }).out);
  assert.equal(doc.envVar, "DO_NOT_TRACK");
  const dock = mkdtempSync(join(tmpdir(), "mo-tel-dock-"));
  assert.equal(runCli(["off"], home, { MC_DOCK_DIR: dock }).code, 0);
  assert.ok(existsSync(join(dock, "telemetry", "state.json")));
  assert.equal(existsSync(join(home, ".modular-context")), false);
  const files = telemetryFiles({ home });
  mkdirSync(files.dir, { recursive: true });
  writeFileSync(files.lock, "");
  assert.equal(JSON.parse(runCli(["status", "--json"], home).out).lockFile, true);
});

// ── Brak sieci ───────────────────────────────────────────────────────────────

test("moduły bramki, stanu, pieczęci, sterowania i polecenia nie importują niczego sieciowego", () => {
  const net = /from\s+"node:(net|http|https|http2|dgram|tls|dns)"|\bfetch\s*\(|XMLHttpRequest|WebSocket/;
  for (const f of ["gate.ts", "state.ts", "seal.ts", "control.ts", "../telemetry-cli.ts"]) {
    const src = readFileSync(join(root, "src", "telemetry", f), "utf8");
    assert.ok(!net.test(src), `sieć w ${f}`);
  }
});
