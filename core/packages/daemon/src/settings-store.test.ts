/** Krok 9: settings.json demona — niezasiany = sędzia i nudge wyłączone, seed jednorazowy z białej
 *  listy, zapisy atomowe 0600, uszkodzony plik odkładany, import cache sędziego raz i bezpiecznie.
 *  WP1-B1 (K0-13, K0-13a, K0-14, spec D5 §8.1–8.2, spec D1-49): typowane klucze, tryb pisarza
 *  daemon|cli, nieznane klucze zachowane, setBins scalające, setProfile/setDaemonKeys, zakresy tasks,
 *  migracja version. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, mkdir, readFile, readdir, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  SettingsReadOnlyError, SettingsStore, SettingsValidationError, TASK_LIMIT_DEFAULTS, defaultDockProfile, importJudgeCache, parseProfilePatch,
  settingsKeyWriter,
} from "./settings-store";
import { readDockMaster } from "./dock-core";

const dir = () => mkdtemp(join(tmpdir(), "mc-set-"));

test("brak pliku → {dockJudge:false, dockNudges:false} (demon niezasiany nie wydaje pieniędzy)", async () => {
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.deepEqual(await s.load(), { dockJudge: false, dockNudges: false });
  assert.deepEqual(readDockMaster(await s.load()), { judge: false, nudges: false });
  assert.equal(s.seeded, false);
});

test("seed tylko raz i tylko z białej listy; save scala i daje 0600", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  assert.equal(await s.seed({ dockJudge: true, dockTheme: "light", dockServer: true, dockPort: 1, dockBackend: "daemon", evil: 1, dockList: "x" }), true);
  assert.deepEqual(await s.load(), { dockJudge: true, dockTheme: "light" });
  assert.equal(await s.seed({ dockJudge: false }), false, "drugi seed nic nie zmienia");
  assert.equal(await s.seed("nie obiekt"), false);
  await s.save({ dockNudges: true, dockServer: true });
  assert.deepEqual(await s.load(), { dockJudge: true, dockTheme: "light", dockNudges: true });
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  const again = new SettingsStore(file);
  await again.init();
  assert.deepEqual(await again.load(), { dockJudge: true, dockTheme: "light", dockNudges: true });
  const big = new SettingsStore(join(d, "big.json"));
  await big.init();
  assert.equal(await big.seed({ dockList: { x: "y".repeat(20_000) } }), false, "seed > 16 KB odrzucony");
});

test("save bez seeda NIE zasiewa; równoległe save → poprawny JSON", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await Promise.all(Array.from({ length: 20 }, (_, i) => s.save({ dockAmbientAfterMs: i * 1000, dockAccent: `#00000${i % 10}` })));
  const raw = JSON.parse(await readFile(file, "utf8"));
  assert.equal(raw.version, 1);
  assert.equal(raw.seeded, false);
  assert.equal(raw.dock.dockAmbientAfterMs, 19_000);
  assert.equal(s.seeded, false);
  assert.deepEqual((await readdir(d)).filter((f) => f.includes(".tmp")), [], "bez osieroconych plików tmp");
});

test("regresja review: zmiana z tablicy przed seedem nie włącza sędziego; seed potem dopisuje klucze mastera", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  // DockCore.setSettings zapisuje tylko klucze tablicy (bez dockJudge/dockNudges).
  await s.save({ dockTheme: "light", dockAccent: "#123456" });
  assert.deepEqual(readDockMaster(await s.load()), { judge: false, nudges: false }, "niezasiany po save");
  const restarted = new SettingsStore(file);
  await restarted.init();
  assert.deepEqual(readDockMaster(await restarted.load()), { judge: false, nudges: false }, "po restarcie demona");
  // Pierwsze hello pluginu: jego dockJudge:false przyjęty, motyw z tablicy wygrywa z seedem.
  assert.equal(await restarted.seed({ dockJudge: false, dockTheme: "dark", dockTone: "warm" }), true);
  assert.deepEqual(await restarted.load(), { dockJudge: false, dockTheme: "light", dockAccent: "#123456", dockTone: "warm" });
  assert.deepEqual(readDockMaster(await restarted.load()), { judge: false, nudges: false });
  assert.equal(await restarted.seed({ dockJudge: true }), false, "seed tylko raz");
  // Jawne setMaster przed seedem wygrywa z seedem.
  const m = new SettingsStore(join(d, "m.json"));
  await m.init();
  await m.save({ dockJudge: true, dockNudges: false });
  assert.equal(await m.seed({ dockJudge: false, dockNudges: true }), true);
  assert.deepEqual(readDockMaster(await m.load()), { judge: true, nudges: false });
});

test("plik sprzed pola seeded: sekcja dock = zasiany (bez zmiany zachowania)", async () => {
  const file = join(await dir(), "settings.json");
  await writeFile(file, JSON.stringify({ version: 1, dock: { dockTheme: "dark" } }));
  const s = new SettingsStore(file);
  await s.init();
  assert.equal(s.seeded, true);
  assert.deepEqual(await s.load(), { dockTheme: "dark" });
  assert.equal(await s.seed({ dockJudge: false }), false);
});

test("setBins nie rusza dock; bins.claude:null = jawnie wyłączone", async () => {
  const file = join(await dir(), "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await s.save({ dockTheme: "dark" });
  await s.setBins({ claude: null, ffmpeg: "/opt/homebrew/bin/ffmpeg" });
  const again = new SettingsStore(file);
  await again.init();
  assert.deepEqual(await again.load(), { dockJudge: false, dockNudges: false, dockTheme: "dark" }, "niezasiany");
  assert.deepEqual(again.bins, { claude: null, ffmpeg: "/opt/homebrew/bin/ffmpeg" });
});

test("uszkodzony plik → settings.json.bad-<ts>, start z pustym", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  await writeFile(file, "{zepsuty");
  const events: string[] = [];
  const s = new SettingsStore(file, { now: () => 42, log: (e) => events.push(e) });
  await s.init();
  assert.deepEqual(await s.load(), { dockJudge: false, dockNudges: false });
  assert.deepEqual(await readdir(d), ["settings.json.bad-42"]);
  assert.deepEqual(events, ["settings.corrupt"]);
});

test("import cache sędziego: raz; odmowa przy ścieżce względnej, z .., nieregularnym pliku i gdy cel istnieje", async () => {
  const d = await dir();
  const plugin = join(d, "vault", ".obsidian", "plugins", "mc");
  await mkdir(plugin, { recursive: true });
  await writeFile(join(plugin, "dock-judge.json"), '{"s1":{"kind":"working"}}');
  const target = join(d, "judge.json");
  assert.equal(await importJudgeCache("vault/.obsidian", target), false, "względna");
  assert.equal(await importJudgeCache(`${plugin}/../mc`, target), false, "..");
  assert.equal(await importJudgeCache(42, target), false);
  assert.equal(await importJudgeCache(plugin, target), true);
  assert.equal(await readFile(target, "utf8"), '{"s1":{"kind":"working"}}');
  assert.equal((await stat(target)).mode & 0o777, 0o600);
  await writeFile(join(plugin, "dock-judge.json"), '{"s2":{}}');
  assert.equal(await importJudgeCache(plugin, target), false, "cel istnieje — tylko raz");
  const other = join(d, "other");
  await mkdir(join(other, "dock-judge.json"), { recursive: true });
  assert.equal(await importJudgeCache(other, join(d, "j2.json")), false, "katalog zamiast pliku");
  const linked = join(d, "linked");
  await mkdir(linked);
  await symlink("/dev/null", join(linked, "dock-judge.json"));
  assert.equal(await importJudgeCache(linked, join(d, "j3.json")), false, "symlink do nieregularnego pliku");
});

test("krok 12: dockNotify jest kluczem dock* — seed, save i readDockSettings/dockSettingsToData", async () => {
  const { readDockSettings, dockSettingsToData } = await import("./dock-core");
  const { DOCK_SETTING_KEYS } = await import("./settings-store");
  assert.ok((DOCK_SETTING_KEYS as readonly string[]).includes("dockNotify"));
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.equal(await s.seed({ dockNotify: false }), true);
  assert.equal((await s.load()).dockNotify, false);
  assert.equal(readDockSettings(await s.load()).notify, false);
  // Bez żadnego zapisu: nowa instalacja, banery wyłączone; zapis wcześniejszej wersji bez dockNotify: włączone.
  assert.equal(readDockSettings({}).notify, false);
  assert.equal(readDockSettings({ dockAlarmSound: false }).notify, true);
  assert.equal(dockSettingsToData(readDockSettings({ dockNotify: false })).dockNotify, false);
});

test("krok 11: dockTerminalAppSend jest kluczem dock* — save i readDockSettings/dockSettingsToData; domyślnie false", async () => {
  const { readDockSettings, dockSettingsToData } = await import("./dock-core");
  const { DOCK_SETTING_KEYS } = await import("./settings-store");
  assert.ok((DOCK_SETTING_KEYS as readonly string[]).includes("dockTerminalAppSend"));
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.equal(readDockSettings(await s.load()).terminalAppSend, false);
  await s.save({ dockTerminalAppSend: true });
  assert.equal((await s.load()).dockTerminalAppSend, true);
  assert.equal(readDockSettings(await s.load()).terminalAppSend, true);
  assert.equal(readDockSettings({ dockTerminalAppSend: "true" }).terminalAppSend, false);
  assert.equal(dockSettingsToData(readDockSettings({ dockTerminalAppSend: true })).dockTerminalAppSend, true);
});

test("dockLaneWindow jest kluczem dock* — seed, save i readDockSettings/dockSettingsToData; domyślnie 3h", async () => {
  const { readDockSettings, dockSettingsToData } = await import("./dock-core");
  const { DOCK_SETTING_KEYS } = await import("./settings-store");
  assert.ok((DOCK_SETTING_KEYS as readonly string[]).includes("dockLaneWindow"));
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.equal(readDockSettings(await s.load()).laneWindow, "3h");
  assert.equal(await s.seed({ dockLaneWindow: "today" }), true);
  assert.equal((await s.load()).dockLaneWindow, "today");
  assert.equal(readDockSettings(await s.load()).laneWindow, "today");
  await s.save({ dockLaneWindow: "3h" });
  assert.equal(readDockSettings(await s.load()).laneWindow, "3h");
  assert.equal(readDockSettings({ dockLaneWindow: "week" }).laneWindow, "3h");
  assert.equal(dockSettingsToData(readDockSettings({ dockLaneWindow: "today" })).dockLaneWindow, "today");
});

test("dockClock jest kluczem dock* — seed, save i readDockSettings/dockSettingsToData; domyślnie minimal", async () => {
  const { readDockSettings, dockSettingsToData } = await import("./dock-core");
  const { DOCK_SETTING_KEYS } = await import("./settings-store");
  assert.ok((DOCK_SETTING_KEYS as readonly string[]).includes("dockClock"));
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.equal(readDockSettings(await s.load()).clock, "minimal");
  assert.equal(await s.seed({ dockClock: "word" }), true);
  assert.equal((await s.load()).dockClock, "word");
  assert.equal(readDockSettings(await s.load()).clock, "word");
  await s.save({ dockClock: "braun" });
  assert.equal(readDockSettings(await s.load()).clock, "braun");
  assert.equal(readDockSettings({ dockClock: "cuckoo" }).clock, "minimal");
  assert.equal(dockSettingsToData(readDockSettings({ dockClock: "flip" })).dockClock, "flip");
});

// ── WP1-B1: typowany SettingsFile, tryb pisarza daemon|cli (K0-13, K0-13a, K0-14) ─────────────────

const readJson = async (file: string) => JSON.parse(await readFile(file, "utf8"));
const logs = () => {
  const events: Array<{ event: string; fields?: Record<string, unknown> }> = [];
  return { events, log: (event: string, fields?: Record<string, string | number | boolean | null>) => { events.push({ event, ...(fields ? { fields } : {}) }); } };
};

test("dockd install przy działającym demonie nie gubi zmiany dock* i zapisuje nowe bins (pisarz cli, bez launchctl)", async () => {
  const file = join(await dir(), "settings.json");
  await writeFile(file, JSON.stringify({ version: 1, seeded: true, dock: { dockTheme: "dark" }, bins: { claude: "/old/claude", codex: "/old/codex" } }));
  const daemon = new SettingsStore(file); // daemon.ts:170
  await daemon.init();
  // dockd install wczytuje plik, potem szuka binarek w powłoce logowania (sekundy)…
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  // …a w tym czasie właściciel zmienia motyw na tablicy.
  await daemon.save({ dockTheme: "light" });
  await cli.setBins({ claude: "/new/claude" });
  let raw = await readJson(file);
  assert.equal(raw.dock.dockTheme, "light", "zmiana dock* z demona nie zginęła");
  assert.deepEqual(raw.bins, { claude: "/new/claude", codex: "/old/codex" }, "nowe bins zapisane, reszta scalona");
  // Następny zapis demona nie cofa bins z CLI.
  await daemon.save({ dockAccent: "#123456" });
  raw = await readJson(file);
  assert.deepEqual(raw.bins, { claude: "/new/claude", codex: "/old/codex" });
  assert.deepEqual(raw.dock, { dockTheme: "light", dockAccent: "#123456" });
  assert.equal(raw.seeded, true);
  assert.equal(raw.version, 1);
});

test("persist daemon keeps bins and nodePath written by CLI", async () => {
  const file = join(await dir(), "settings.json");
  const daemon = new SettingsStore(file);
  await daemon.init();
  await daemon.save({ dockTheme: "dark" });
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  await cli.setBins({ claude: null, whisper: "/opt/homebrew/bin/whisper-cli" });
  await cli.setNodePath("/opt/homebrew/opt/node@22/bin/node");
  await cli.setTasks({ maxConcurrent: 2 });
  await daemon.save({ dockTone: "warm" });
  await daemon.setProfile({ language: "en" });
  const raw = await readJson(file);
  assert.deepEqual(raw.bins, { claude: null, whisper: "/opt/homebrew/bin/whisper-cli" });
  assert.equal(raw.nodePath, "/opt/homebrew/opt/node@22/bin/node");
  assert.deepEqual(raw.tasks, { version: 1, maxConcurrent: 2 });
  assert.equal(raw.language, "en");
  assert.deepEqual(raw.dock, { dockTheme: "dark", dockTone: "warm" });
  // Demon zna sekcje CLI ze startu (zmiana działa po restarcie demona, spec D5 §8.1).
  assert.deepEqual(daemon.bins, {});
  assert.equal(daemon.nodePath, null);
  assert.equal(daemon.tasks.maxConcurrent, 3);
  const restarted = new SettingsStore(file);
  await restarted.init();
  assert.deepEqual(restarted.bins, { claude: null, whisper: "/opt/homebrew/bin/whisper-cli" });
  assert.equal(restarted.nodePath, "/opt/homebrew/opt/node@22/bin/node");
  assert.equal(restarted.tasks.maxConcurrent, 2);
  assert.equal(restarted.language, "en");
});

test("pisarz cli nie nadpisuje sekcji demona z pamięci; dysk nieczytelny przed zapisem → wszystko z pamięci", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  const daemon = new SettingsStore(file);
  await daemon.init();
  await daemon.setProfile({ owner: { name: "Tadeusz" }, voice: { backend: "whisper" }, routines: { enabled: true } });
  await cli.setBins({ ffmpeg: "/usr/local/bin/ffmpeg" });
  let raw = await readJson(file);
  assert.deepEqual(raw.owner, { name: "Tadeusz" });
  assert.deepEqual(raw.voice, { backend: "whisper" });
  assert.deepEqual(raw.routines, { enabled: true });
  assert.deepEqual(raw.bins, { ffmpeg: "/usr/local/bin/ffmpeg" });
  // Uszkodzony plik w chwili zapisu: jak dziś — zapis całej kopii z pamięci (sekcje demona sprzed init CLI).
  await writeFile(file, "{zepsuty");
  await cli.setBins({ codex: "/usr/local/bin/codex" });
  raw = await readJson(file);
  assert.deepEqual(raw.bins, { ffmpeg: "/usr/local/bin/ffmpeg", codex: "/usr/local/bin/codex" });
  assert.equal(raw.owner, undefined, "CLI wczytał plik przed zmianą profilu");
  assert.equal(raw.seeded, false);
  assert.deepEqual((await readdir(d)).filter((f) => f.includes(".tmp")), []);
});

test("setDaemonKeys (pisarz cli): te klucze z pamięci, reszta sekcji demona z dysku", async () => {
  const file = join(await dir(), "settings.json");
  const daemon = new SettingsStore(file);
  await daemon.init();
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  // Demon zapisał po starcie CLI: dock, backend głosu i rutyny.
  await daemon.save({ dockTheme: "light" });
  await daemon.setProfile({ voice: { backend: "speech-device" }, routines: { enabled: true } });
  await cli.setDaemonKeys({ owner: { name: "  Tadeusz " }, voice: { appleServerConsent: true } });
  const raw = await readJson(file);
  assert.deepEqual(raw.dock, { dockTheme: "light" });
  assert.deepEqual(raw.owner, { name: "Tadeusz" }, "NFC + trim");
  assert.deepEqual(raw.voice, { backend: "speech-device", appleServerConsent: true }, "klucz z CLI scalony z kluczem demona");
  assert.deepEqual(raw.routines, { enabled: true });
  assert.deepEqual(cli.profile(), { ownerName: "Tadeusz", language: "en", voice: { backend: "auto", appleServerConsent: true } }, "pamięć CLI: tylko jego zmiany");
  // Usunięcie imienia: owner.name null → sekcja znika.
  await cli.setDaemonKeys({ owner: { name: null } });
  assert.equal((await readJson(file)).owner, undefined);
  await assert.rejects(cli.setDaemonKeys({ bins: { claude: null } }), (e: unknown) => e instanceof SettingsValidationError && e.code === "cli-only");
});

test("unknown top-level keys survive both writers", async () => {
  const file = join(await dir(), "settings.json");
  await writeFile(file, JSON.stringify({
    version: 1, seeded: true, dock: { dockTheme: "dark" },
    future: { a: [1, 2], b: "x" }, voice: { backend: "auto", model: "large-v3" }, tasks: { version: 1, maxMinutes: 90, queue: "fifo" },
    bins: { claude: "/c", python: "/usr/bin/python3" },
  }));
  const daemon = new SettingsStore(file);
  await daemon.init();
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  // Nowsza aplikacja dopisuje klucz już po starcie obu.
  const later = await readJson(file);
  later.addedLater = true;
  await writeFile(file, JSON.stringify(later));
  await daemon.save({ dockAccent: "#abcdef" });
  await daemon.setProfile({ voice: { backend: "whisper" } });
  await cli.setBins({ codex: "/x" });
  await cli.setTasks({ perHour: 20 });
  const raw = await readJson(file);
  assert.deepEqual(raw.future, { a: [1, 2], b: "x" });
  assert.equal(raw.addedLater, true, "nieznany klucz z dysku, nie z pamięci");
  assert.deepEqual(raw.voice, { backend: "whisper", model: "large-v3" }, "nieznane pole w sekcji demona zachowane");
  assert.deepEqual(raw.tasks, { version: 1, maxMinutes: 90, queue: "fifo", perHour: 20 }, "nieznane pole w tasks zachowane");
  assert.deepEqual(raw.bins, { claude: "/c", python: "/usr/bin/python3", codex: "/x" });
  assert.deepEqual(cli.bins, { claude: "/c", codex: "/x" }, "getter zna tylko klucze K0-13");
  // Usunięty z dysku nieznany klucz nie wraca z pamięci.
  const cut = await readJson(file);
  delete cut.future;
  await writeFile(file, JSON.stringify(cut));
  await daemon.save({ dockTone: "cool" });
  assert.equal((await readJson(file)).future, undefined);
});

test("setBins scala i nie gubi nodePath", async () => {
  const file = join(await dir(), "settings.json");
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  await cli.setNodePath("/usr/local/bin/node");
  await cli.setBins({ claude: "/c" });
  await cli.setBins({ ffmpeg: "/f" });
  assert.deepEqual(cli.bins, { claude: "/c", ffmpeg: "/f" });
  let raw = await readJson(file);
  assert.deepEqual(raw.bins, { claude: "/c", ffmpeg: "/f" });
  assert.equal(raw.nodePath, "/usr/local/bin/node");
  // undefined przy kluczu = usuń (wraca wyszukiwanie); null = jawnie wyłączone.
  await cli.setBins({ claude: undefined, codex: null });
  raw = await readJson(file);
  assert.deepEqual(raw.bins, { ffmpeg: "/f", codex: null });
  await cli.setNodePath(null);
  assert.equal((await readJson(file)).nodePath, undefined);
  assert.equal(cli.nodePath, null);
  await assert.rejects(cli.setBins({ claude: "relative/claude" }), (e: unknown) => e instanceof SettingsValidationError && e.key === "bins.claude" && e.code === "invalid");
  await assert.rejects(cli.setBins({ python: "/usr/bin/python3" } as never), (e: unknown) => e instanceof SettingsValidationError && e.code === "unknown-key");
  await assert.rejects(cli.setNodePath("node"), (e: unknown) => e instanceof SettingsValidationError && e.key === "nodePath");
  assert.deepEqual((await readJson(file)).bins, { ffmpeg: "/f", codex: null }, "odmowa nic nie zapisuje");
});

test("profile round-trip", async () => {
  const file = join(await dir(), "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await s.setProfile({
    owner: { name: "Łucja 👋" }, language: "en",
    voice: { backend: "speech-server", appleServerConsent: true }, routines: { enabled: true },
  });
  const raw = await readJson(file);
  assert.deepEqual(
    { owner: raw.owner, language: raw.language, voice: raw.voice, routines: raw.routines },
    { owner: { name: "Łucja 👋" }, language: "en", voice: { backend: "speech-server", appleServerConsent: true }, routines: { enabled: true } },
    "kształt spec D5 §8.1",
  );
  const again = new SettingsStore(file);
  await again.init();
  assert.deepEqual(again.profile(), { ownerName: "Łucja 👋", language: "en", voice: { backend: "speech-server", appleServerConsent: true } });
  assert.equal(again.routinesEnabled, true);
  assert.deepEqual(again.owner, { name: "Łucja 👋" });
  // Imię z NFD → NFC (ten sam zapis bajtów niezależnie od klawiatury).
  await again.setProfile({ owner: { name: "Zósia" } });
  assert.equal(again.owner.name, "Zósia");
  assert.equal(again.owner.name, "Zósia");
  // Zwracane obiekty to kopie.
  again.profile().voice.backend = "off";
  assert.equal(again.voice.backend, "speech-server");
});

test("invalid owner name ignored", async () => {
  const name51 = "a".repeat(51);
  for (const bad of [name51, "Ala\nma kota", "Ala​kot", "\uD800x", 42, ["Ala"]]) {
    const file = join(await dir(), "settings.json");
    await writeFile(file, JSON.stringify({ version: 1, owner: { name: bad }, language: "en" }));
    const { events, log } = logs();
    const s = new SettingsStore(file, { log });
    await s.init();
    assert.equal(s.owner.name, null, `odrzucone: ${JSON.stringify(bad)}`);
    assert.equal(s.language, "en", "reszta pliku czytana");
    assert.deepEqual(events, [{ event: "settings.invalid", fields: { key: "owner.name" } }], "log bez wartości");
    // Zły zapis z pliku zostaje, dopóki nikt go jawnie nie zmieni.
    await s.save({ dockTheme: "dark" });
    assert.deepEqual((await readJson(file)).owner, { name: bad });
  }
  // 50 punktów kodowych (emoji = 2 jednostki UTF-16) przechodzi; 51 nie.
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  await s.setProfile({ owner: { name: "👋".repeat(50) } });
  assert.equal(s.owner.name, "👋".repeat(50));
  for (const bad of [name51, "x\ty", "\u0000", 7]) {
    await assert.rejects(s.setProfile({ owner: { name: bad } }), (e: unknown) => {
      assert.ok(e instanceof SettingsValidationError);
      assert.equal(e.key, "owner.name");
      assert.equal(e.code, "invalid");
      assert.ok(typeof bad !== "string" || bad.length < 2 || !e.message.includes(bad), "komunikat bez wartości");
      return true;
    });
  }
  assert.equal(s.owner.name, "👋".repeat(50), "odmowa niczego nie zmienia");
  // Pusty po trim = usuń imię.
  await s.setProfile({ owner: { name: "   " } });
  assert.equal(s.owner.name, null);
});

test("defaults for voice and routines", async () => {
  const s = new SettingsStore(join(await dir(), "settings.json"));
  await s.init();
  assert.deepEqual(s.voice, { backend: "auto", appleServerConsent: false });
  assert.deepEqual(s.routines, { enabled: false });
  assert.equal(s.routinesEnabled, false, "brak klucza routines.enabled = wyłączone (K0-13a)");
  assert.equal(s.language, "en", "domyślny język = en (wydanie publiczne 16.11.2026)");
  assert.deepEqual(s.owner, { name: null });
  assert.equal(s.nodePath, null);
  assert.deepEqual(s.tasks, { ...TASK_LIMIT_DEFAULTS });
  assert.deepEqual(s.tasks, { version: 1, maxConcurrent: 3, perHour: 12, maxMinutes: 60, decisionTimeoutMin: 30 }, "spec D1-49");
  assert.deepEqual(s.profile(), defaultDockProfile());
  assert.equal(s.writer, "daemon");
  assert.equal(s.readOnly, false);
  // Złe wartości w pliku → domyślne + log per klucz, reszta czytana.
  const file = join(await dir(), "settings.json");
  await writeFile(file, JSON.stringify({
    version: 1, language: "de", voice: { backend: "siri", appleServerConsent: "tak" }, routines: { enabled: 1 },
    nodePath: "node", bins: { claude: "claude", ffmpeg: "/f" },
  }));
  const { events, log } = logs();
  const bad = new SettingsStore(file, { log });
  await bad.init();
  assert.equal(bad.language, "en");
  assert.deepEqual(bad.voice, { backend: "auto", appleServerConsent: false });
  assert.equal(bad.routinesEnabled, false);
  assert.equal(bad.nodePath, null);
  assert.deepEqual(bad.bins, { ffmpeg: "/f" });
  assert.deepEqual(events.map((e) => e.fields?.key).sort(),
    ["bins.claude", "language", "nodePath", "routines.enabled", "voice.appleServerConsent", "voice.backend"]);
  // routines jako nie-obiekt.
  await writeFile(file, JSON.stringify({ version: 1, routines: true }));
  const shape = new SettingsStore(file);
  await shape.init();
  assert.equal(shape.routinesEnabled, false);
});

test("tasks: zakresy spec D1 (1–5, 1–60, 5–240, 1–120); wartość spoza zakresu odrzucona", async () => {
  const file = join(await dir(), "settings.json");
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  // Granice włącznie.
  await cli.setTasks({ maxConcurrent: 1, perHour: 1, maxMinutes: 5, decisionTimeoutMin: 1 });
  assert.deepEqual(cli.tasks, { version: 1, maxConcurrent: 1, perHour: 1, maxMinutes: 5, decisionTimeoutMin: 1 });
  await cli.setTasks({ maxConcurrent: 5, perHour: 60, maxMinutes: 240, decisionTimeoutMin: 120 });
  assert.deepEqual((await readJson(file)).tasks, { version: 1, maxConcurrent: 5, perHour: 60, maxMinutes: 240, decisionTimeoutMin: 120 });
  const cases: Array<[Record<string, unknown>, string, string]> = [
    [{ maxConcurrent: 0 }, "tasks.maxConcurrent", "range"], [{ maxConcurrent: 6 }, "tasks.maxConcurrent", "range"],
    [{ perHour: 0 }, "tasks.perHour", "range"], [{ perHour: 61 }, "tasks.perHour", "range"],
    [{ maxMinutes: 4 }, "tasks.maxMinutes", "range"], [{ maxMinutes: 241 }, "tasks.maxMinutes", "range"],
    [{ decisionTimeoutMin: 0 }, "tasks.decisionTimeoutMin", "range"], [{ decisionTimeoutMin: 121 }, "tasks.decisionTimeoutMin", "range"],
    [{ maxConcurrent: 2.5 }, "tasks.maxConcurrent", "invalid"], [{ perHour: "12" }, "tasks.perHour", "invalid"],
    [{ maxMinutes: Number.NaN }, "tasks.maxMinutes", "invalid"], [{ version: 2 }, "tasks.version", "unknown-key"],
    [{ maxConcurrent: 2, perHour: 99 }, "tasks.perHour", "range"],
  ];
  for (const [patch, key, code] of cases) {
    await assert.rejects(cli.setTasks(patch as never), (e: unknown) => e instanceof SettingsValidationError && e.key === key && e.code === code, JSON.stringify(patch));
  }
  assert.deepEqual((await readJson(file)).tasks, { version: 1, maxConcurrent: 5, perHour: 60, maxMinutes: 240, decisionTimeoutMin: 120 }, "odmowa całości, plik bez zmian");
  assert.equal(cli.tasks.maxConcurrent, 5, "pamięć bez zmian");
  // undefined = powrót do domyślnej.
  await cli.setTasks({ maxMinutes: undefined });
  assert.equal(cli.tasks.maxMinutes, 60);
  assert.equal((await readJson(file)).tasks.maxMinutes, undefined);
  // tasks zmienia tylko CLI (K0-13a): /api/config i setProfile → cli-only.
  const daemon = new SettingsStore(file);
  await daemon.init();
  await assert.rejects(daemon.setProfile({ tasks: { maxConcurrent: 2 } }), (e: unknown) => e instanceof SettingsValidationError && e.code === "cli-only" && e.key === "tasks");
  await daemon.save({ dockTheme: "dark" });
  assert.equal((await readJson(file)).tasks.maxConcurrent, 5, "zapis demona bierze tasks z dysku");
});

test("tasks w pliku: złe pola → domyślne z logiem; brak version, nie-obiekt, > 4 KB → całość domyślna", async () => {
  const d = await dir();
  const file = join(d, "settings.json");
  await writeFile(file, JSON.stringify({ version: 1, tasks: { version: 1, maxConcurrent: 9, perHour: 30, maxMinutes: "60", decisionTimeoutMin: 45, extra: 1 } }));
  const { events, log } = logs();
  const s = new SettingsStore(file, { log });
  await s.init();
  assert.deepEqual(s.tasks, { version: 1, maxConcurrent: 3, perHour: 30, maxMinutes: 60, decisionTimeoutMin: 45 });
  assert.deepEqual(events.map((e) => e.fields?.key), ["tasks.maxConcurrent", "tasks.maxMinutes"]);
  // Nowszy schemat tasks (version: 2) — dozwolony (liczba całkowita ≥ 1), pola czytane, version zachowana.
  await writeFile(file, JSON.stringify({ version: 1, tasks: { version: 2, perHour: 5 } }));
  const v2 = new SettingsStore(file, { writer: "cli" });
  await v2.init();
  assert.deepEqual(v2.tasks, { ...TASK_LIMIT_DEFAULTS, version: 2, perHour: 5 });
  await v2.setTasks({ maxConcurrent: 4 });
  assert.deepEqual((await readJson(file)).tasks, { version: 2, perHour: 5, maxConcurrent: 4 });
  for (const [tasks, key] of [[{ perHour: 5 }, "tasks.version"], [{ version: 0, perHour: 5 }, "tasks.version"], [{ version: "1" }, "tasks.version"], [[1, 2], "tasks"], [{ version: 1, pad: "x".repeat(5000) }, "tasks"]] as const) {
    await writeFile(file, JSON.stringify({ version: 1, tasks }));
    const { events: ev, log: lg } = logs();
    const t = new SettingsStore(file, { log: lg, writer: "cli" });
    await t.init();
    assert.deepEqual(t.tasks, { ...TASK_LIMIT_DEFAULTS }, JSON.stringify(tasks).slice(0, 40));
    assert.deepEqual(ev.map((e) => e.fields?.key), [key]);
    // Jawny zapis naprawia sekcję: poprawna version, za duża albo nie-obiekt zaczyna od nowa.
    await t.setTasks({ perHour: 7 });
    const written = (await readJson(file)).tasks;
    assert.equal(written.version, 1);
    assert.equal(written.perHour, 7);
    assert.equal(written.pad, undefined);
    const back = new SettingsStore(file);
    await back.init();
    assert.equal(back.tasks.perHour, 7);
  }
});

test("migracja version: brak → 1; zła → 1 z logiem; nowsza → tylko odczyt, plik nietknięty", async () => {
  const d = await dir();
  // Plik sprzed typów (krok 9): {version:1, seeded, dock, bins} czytany bez zmian, bez logów.
  const old = join(d, "old.json");
  await writeFile(old, JSON.stringify({ version: 1, seeded: true, dock: { dockTheme: "dark", dockServer: true }, bins: { claude: null } }));
  const { events: e0, log: l0 } = logs();
  const s0 = new SettingsStore(old, { log: l0 });
  await s0.init();
  assert.deepEqual(await s0.load(), { dockTheme: "dark" });
  assert.deepEqual(s0.bins, { claude: null });
  assert.deepEqual(e0, []);
  await s0.save({ dockTone: "warm" });
  assert.deepEqual(await readJson(old), { version: 1, seeded: true, dock: { dockTheme: "dark", dockTone: "warm" }, bins: { claude: null } });

  const none = join(d, "none.json");
  await writeFile(none, JSON.stringify({ dock: { dockTheme: "dark" } }));
  const s1 = new SettingsStore(none);
  await s1.init();
  assert.equal(s1.seeded, true);
  await s1.save({ dockAccent: "#000000" });
  assert.equal((await readJson(none)).version, 1);

  const wrong = join(d, "wrong.json");
  await writeFile(wrong, JSON.stringify({ version: "1", seeded: false }));
  const { events: e2, log: l2 } = logs();
  const s2 = new SettingsStore(wrong, { log: l2 });
  await s2.init();
  assert.deepEqual(e2, [{ event: "settings.invalid", fields: { key: "version" } }]);
  await s2.save({ dockTheme: "light" });
  assert.equal((await readJson(wrong)).version, 1);

  const newer = join(d, "newer.json");
  const text = JSON.stringify({ version: 2, seeded: true, dock: { dockTheme: "dark" }, language: "en", newShape: { x: 1 } }, null, 2);
  await writeFile(newer, text);
  const { events: e3, log: l3 } = logs();
  const s3 = new SettingsStore(newer, { log: l3 });
  await s3.init();
  assert.equal(s3.readOnly, true);
  assert.equal(s3.language, "en", "odczyt best-effort");
  assert.deepEqual(await s3.load(), { dockTheme: "dark" });
  await assert.rejects(s3.save({ dockTheme: "light" }), (e: unknown) => e instanceof SettingsReadOnlyError);
  await assert.rejects(s3.setProfile({ language: "pl" }), (e: unknown) => e instanceof SettingsReadOnlyError);
  assert.equal(await readFile(newer, "utf8"), text, "nowsza wersja nietknięta");
  assert.equal(s3.language, "en", "zmiana, której nie da się zapisać, nie zostaje w pamięci");
  assert.deepEqual(await s3.load(), { dockTheme: "dark" });
  assert.deepEqual(e3, [{ event: "settings.newer-version", fields: { version: 2 } }, { event: "settings.read-only", fields: { version: 2 } }], "read-only logowane raz");

  // Nowsza aplikacja zapisała plik już po starcie demona → zapis pominięty.
  const race = join(d, "race.json");
  const s4 = new SettingsStore(race);
  await s4.init();
  await s4.save({ dockTheme: "dark" });
  const text4 = JSON.stringify({ version: 3, seeded: true }, null, 2);
  await writeFile(race, text4);
  await assert.rejects(s4.save({ dockTheme: "light" }), (e: unknown) => e instanceof SettingsReadOnlyError);
  assert.equal(await readFile(race, "utf8"), text4);
  assert.equal(s4.readOnly, true);
  assert.equal((await s4.load()).dockTheme, "dark", "odrzucona zmiana cofnięta w pamięci");
});

test("parseProfilePatch (ciało POST /api/config): klucze CLI → cli-only, nieznane → unknown-key, komunikaty bez wartości", () => {
  assert.deepEqual(parseProfilePatch({}), {});
  assert.deepEqual(parseProfilePatch({ owner: { name: " Ala " }, language: "pl", voice: { backend: "off" }, routines: { enabled: false } }),
    { owner: { name: "Ala" }, language: "pl", voice: { backend: "off" }, routines: { enabled: false } });
  const cases: Array<[unknown, string, string]> = [
    [null, "config", "invalid"], [[], "config", "invalid"],
    [{ bins: {} }, "bins", "cli-only"], [{ nodePath: "/n" }, "nodePath", "cli-only"], [{ tasks: {} }, "tasks", "cli-only"],
    [{ dock: {} }, "dock", "unknown-key"], [{ seeded: true }, "seeded", "unknown-key"], [{ theme: "x" }, "theme", "unknown-key"],
    [{ owner: "Ala" }, "owner", "invalid"], [{ owner: {} }, "owner.name", "invalid"], [{ owner: { name: "A", age: 3 } }, "owner.age", "unknown-key"],
    [{ language: "de" }, "language", "invalid"], [{ voice: { backend: "siri" } }, "voice.backend", "invalid"],
    [{ voice: { appleServerConsent: "true" } }, "voice.appleServerConsent", "invalid"], [{ voice: { model: "x" } }, "voice.model", "unknown-key"],
    [{ routines: { enabled: "yes" } }, "routines.enabled", "invalid"], [{ routines: [] }, "routines", "invalid"],
  ];
  for (const [body, key, code] of cases) {
    assert.throws(() => parseProfilePatch(body), (e: unknown) => e instanceof SettingsValidationError && e.key === key && e.code === code, JSON.stringify(body));
  }
  assert.throws(() => parseProfilePatch({ owner: { name: "Tajne\u0007Imię" } }), (e: unknown) => e instanceof Error && !e.message.includes("Tajne"));
});

test("settingsKeyWriter: sekcje demona i CLI (K0-14, K0-13a)", () => {
  for (const k of ["owner.name", "language", "voice", "voice.backend", "voice.appleServerConsent", "routines.enabled", "dock", "seeded"]) assert.equal(settingsKeyWriter(k), "daemon", k);
  for (const k of ["bins.claude", "nodePath", "tasks.maxConcurrent", "tasks"]) assert.equal(settingsKeyWriter(k), "cli", k);
  for (const k of ["version", "foo.bar", ""]) assert.equal(settingsKeyWriter(k), null, k);
});

test("pisarz daemon: setBins jako jawne nadpisanie (dockd install do WP1-B2) nie kasuje nodePath ani tasks z dysku", async () => {
  const file = join(await dir(), "settings.json");
  const cli = new SettingsStore(file, { writer: "cli" });
  await cli.init();
  const legacy = new SettingsStore(file); // main.ts:105 przed WP1-B2: domyślny pisarz
  await legacy.init();
  await cli.setNodePath("/n/node");
  await cli.setTasks({ perHour: 6 });
  await legacy.setBins({ claude: "/c" });
  const raw = await readJson(file);
  assert.deepEqual(raw.bins, { claude: "/c" });
  assert.equal(raw.nodePath, "/n/node");
  assert.deepEqual(raw.tasks, { version: 1, perHour: 6 });
  assert.deepEqual(legacy.bins, { claude: "/c" });
});

test("WP-GLAUKA-ROZMOWA §5.6: sekcja glauka (journal, domyślnie true), setter waliduje, zły klucz w pliku = domyślna z logiem", async () => {
  const { mkdtempSync, readFileSync, writeFileSync } = await import("node:fs");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const file = join(mkdtempSync(join(tmpdir(), "mo-settings-glauka-")), "settings.json");
  const logs: string[] = [];
  const store = new SettingsStore(file, { log: (e, f) => logs.push(`${e}:${(f as { key?: string } | undefined)?.key ?? ""}`) });
  await store.init();
  assert.equal(store.glaukaJournal, true);
  await store.setGlauka({ journal: false });
  assert.equal(store.glaukaJournal, false);
  assert.deepEqual(JSON.parse(readFileSync(file, "utf8")).glauka, { journal: false });
  await assert.rejects(store.setGlauka({ journal: "no" }), /glauka.journal|true\|false/);
  await assert.rejects(store.setGlauka({ dir: "/x" }), /nieznany klucz|glauka.dir/);
  writeFileSync(file, JSON.stringify({ version: 1, seeded: true, glauka: { journal: "zle" } }));
  const s2 = new SettingsStore(file, { log: (e, f) => logs.push(`${e}:${(f as { key?: string } | undefined)?.key ?? ""}`) });
  await s2.init();
  assert.equal(s2.glaukaJournal, true);
  assert.ok(logs.includes("settings.invalid:glauka.journal"));
});

test("glauka.models: domyślnie sonnet/medium i sonnet/low; zmiana przeżywa restart; wartość spoza listy = błąd bez zmian; zły plik = domyślne z logiem", async () => {
  const { chmodSync, readFileSync, writeFileSync } = await import("node:fs");
  const d = await dir();
  const file = join(d, "settings.json");
  const logs: string[] = [];
  const log = (e: string, f?: Record<string, unknown>) => logs.push(`${e}:${(f as { key?: string } | undefined)?.key ?? ""}`);
  const store = new SettingsStore(file, { log });
  await store.init();
  assert.deepEqual(store.glaukaModels, { conversation: { model: "sonnet", effort: "medium" }, reading: { model: "sonnet", effort: "low" } });
  // Dwa gesty naraz: oba zapisane, w kolejności.
  await Promise.all([store.setGlaukaModels({ conversation: { model: "opus" } }), store.setGlaukaModels({ reading: { effort: "high" } })]);
  await store.setGlauka({ journal: false });
  assert.deepEqual(JSON.parse(readFileSync(file, "utf8")).glauka,
    { models: { conversation: { model: "opus" }, reading: { effort: "high" } }, journal: false }, "dziennik nie zabiera modelu");
  const again = new SettingsStore(file, { log });
  await again.init();
  assert.deepEqual(again.glaukaModels, { conversation: { model: "opus", effort: "medium" }, reading: { model: "sonnet", effort: "high" } });
  for (const bad of [{ conversation: { model: "opus --tools Bash" } }, { conversation: { effort: "max" } }, { agents: { model: "opus" } },
    { conversation: { model: "opus", temperature: 1 } }, "opus"]) {
    await assert.rejects(store.setGlaukaModels(bad as never), SettingsValidationError, JSON.stringify(bad));
  }
  assert.equal(store.glaukaModels.conversation.model, "opus");
  // Błąd zapisu: pamięć wraca do stanu z dysku (usługa nie używa modelu, którego nie ma w pliku).
  chmodSync(d, 0o500);
  try { await assert.rejects(store.setGlaukaModels({ conversation: { model: "haiku" } })); }
  finally { chmodSync(d, 0o700); }
  assert.equal(store.glaukaModels.conversation.model, "opus");
  await store.setGlaukaModels({ reading: { model: "haiku" } });
  assert.deepEqual(JSON.parse(readFileSync(file, "utf8")).glauka.models.conversation, { model: "opus" }, "cofnięty model nie wraca przy następnym zapisie");
  writeFileSync(file, JSON.stringify({ version: 1, seeded: true, glauka: { models: { conversation: { model: "gpt-6", effort: "max" }, reading: "x" } } }));
  const s3 = new SettingsStore(file, { log });
  await s3.init();
  assert.deepEqual(s3.glaukaModels, { conversation: { model: "sonnet", effort: "medium" }, reading: { model: "sonnet", effort: "low" } });
  for (const k of ["glauka.models.conversation.model", "glauka.models.conversation.effort", "glauka.models.reading"]) assert.ok(logs.includes(`settings.invalid:${k}`), k);
});

test("nieudany zapis cofa zmianę w pamięci: odrzucona zgoda nie działa i nie trafia na dysk przy następnym zapisie", async () => {
  const { chmod } = await import("node:fs/promises");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-tx-"));
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await s.save({ dockAccent: "blue" });
  await chmod(d, 0o555); // katalog bez prawa zapisu: plik tymczasowy się nie utworzy
  try {
    await assert.rejects(s.setProfile({ voice: { appleServerConsent: true }, routines: { enabled: true } }));
    await assert.rejects(s.setGlauka({ journal: false }));
    await assert.rejects(s.save({ dockAccent: "green" }));
    await assert.rejects(s.setNodePath("/usr/local/bin/node"));
  } finally {
    await chmod(d, 0o755);
  }
  assert.equal(s.voice.appleServerConsent, false);
  assert.equal(s.routinesEnabled, false);
  assert.equal(s.glaukaJournal, true);
  assert.equal(s.nodePath, null);
  assert.equal((await s.load()).dockAccent, "blue");
  await s.save({ dockAccent: "red" });
  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.notEqual(disk.voice?.appleServerConsent, true, JSON.stringify(disk));
  assert.notEqual(disk.routines?.enabled, true, JSON.stringify(disk));
  assert.equal(disk.glauka, undefined, JSON.stringify(disk));
  assert.equal(disk.dock.dockAccent, "red");
});

test("nieudany zapis nie zabiera zmiany, która przyszła w trakcie (zapisy po kolei)", async () => {
  const d = await mkdtemp(join(tmpdir(), "mo-settings-tx2-"));
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  const a = s.save({ dockAccent: "blue" });
  const b = s.setProfile({ owner: { name: "Nora" } });
  await Promise.all([a, b]);
  assert.equal((await s.load()).dockAccent, "blue");
  assert.equal(s.owner.name, "Nora");
  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.equal(disk.owner.name, "Nora");
  assert.equal(disk.dock.dockAccent, "blue");
});

test("settings.json nieczytelny (brak uprawnień): log, dziennik wyłączony, zapis odmówiony, plik nietknięty", async () => {
  const { chmod } = await import("node:fs/promises");
  const { SettingsUnreadableError } = await import("./settings-store");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-unread-"));
  const file = join(d, "settings.json");
  const body = JSON.stringify({ version: 1, seeded: true, dock: { dockAccent: "blue", dockJudge: true },
    owner: { name: "Sam" }, voice: { backend: "auto", appleServerConsent: true }, glauka: { journal: false } });
  await writeFile(file, body);
  await chmod(file, 0o000);
  const logs: string[] = [];
  const s = new SettingsStore(file, { log: (e: string) => logs.push(e) });
  try {
    await s.init();
    assert.equal(s.unreadableCode, "EACCES");
    assert.equal(s.glaukaJournal, false, "bez odczytu dziennik nie wraca na włączony");
    await assert.rejects(s.save({ dockAccent: "red" }), (e: unknown) => e instanceof SettingsUnreadableError);
    await assert.rejects(s.setProfile({ owner: { name: "Kai" } }), (e: unknown) => e instanceof SettingsUnreadableError);
    assert.equal(await s.seed({ dockAccent: "green" }), false, "zasianie nie nadpisuje nieczytelnego pliku");
    assert.equal((await s.load()).dockAccent, undefined);
  } finally {
    await chmod(file, 0o600);
  }
  assert.equal(await readFile(file, "utf8"), body, "plik nietknięty");
  assert.ok(logs.includes("settings.read-error"), JSON.stringify(logs));
});

test("plik, który stał się nieczytelny po starcie, nie jest nadpisywany samą pamięcią", async () => {
  const { chmod } = await import("node:fs/promises");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-unread2-"));
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await s.setProfile({ owner: { name: "Sam" } });
  await chmod(file, 0o000);
  try {
    await assert.rejects(s.save({ dockAccent: "red" }));
  } finally {
    await chmod(file, 0o600);
  }
  assert.equal(JSON.parse(await readFile(file, "utf8")).owner.name, "Sam");
  assert.equal((await s.load()).dockAccent, undefined);
});

test("pamięć zmienia się w chwili wywołania, zapis w kolejce: odczyt zaraz po niedoczekanym save/setProfile widzi zmianę", async () => {
  const d = await mkdtemp(join(tmpdir(), "mo-settings-sync-"));
  const s = new SettingsStore(join(d, "settings.json"));
  await s.init();
  const a = s.save({ dockAccent: "#112233" });
  const b = s.setProfile({ language: "pl" });
  assert.equal((await s.load()).dockAccent, "#112233");
  assert.equal(s.language, "pl");
  await Promise.all([a, b]);
  const disk = JSON.parse(await readFile(join(d, "settings.json"), "utf8"));
  assert.equal(disk.dock.dockAccent, "#112233");
  assert.equal(disk.language, "pl");
});

test("nieudany zapis pierwszej zmiany cofa tylko ją; druga, która przyszła w trakcie, zostaje w pamięci i na dysku", async () => {
  const d = await mkdtemp(join(tmpdir(), "mo-settings-tx3-"));
  const file = join(d, "settings.json");
  const s = new SettingsStore(file);
  await s.init();
  await s.save({ dockAccent: "#000000" });
  const inner = s as unknown as { persist: (state: unknown) => Promise<void> };
  const orig = inner.persist.bind(s);
  let calls = 0;
  inner.persist = async (state) => { if (calls++ === 0) throw new Error("disk full"); return orig(state); };
  const a = s.setProfile({ voice: { appleServerConsent: true } });
  const b = s.save({ dockAccent: "#445566" });
  assert.equal(s.voice.appleServerConsent, true, "obie zmiany widoczne od razu");
  await assert.rejects(a);
  await b;
  assert.equal(s.voice.appleServerConsent, false, "odrzucona zgoda cofnięta");
  assert.equal((await s.load()).dockAccent, "#445566", "zmiana z trakcie zostaje");
  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.notEqual(disk.voice?.appleServerConsent, true, JSON.stringify(disk));
  assert.equal(disk.dock.dockAccent, "#445566");
});

test("DockCore.setSettings: dwie szybkie zmiany w trakcie zapisu Follow — obie zostają w pamięci i na dysku", async () => {
  const { coreFromFixture, baseFixture } = await import("./testing/fixtures");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-dock-"));
  const file = join(d, "settings.json");
  const store = new SettingsStore(file);
  await store.init();
  await store.seed({ dockNotify: true, dockAlarmSound: false });
  const { core } = await coreFromFixture(baseFixture("settings-race"), { persistence: store });
  try {
    void core.clearFollow();
    const first = core.setSettings({ notify: false });
    await new Promise((r) => setImmediate(r));
    const second = core.setSettings({ alarmSound: true });
    await Promise.all([first, second]);
    assert.equal(core.settings().notify, false, "pierwsza zmiana nie zginęła");
    assert.equal(core.settings().alarmSound, true);
    const disk = JSON.parse(await readFile(file, "utf8"));
    assert.equal(disk.dock.dockNotify, false, JSON.stringify(disk.dock));
    assert.equal(disk.dock.dockAlarmSound, true);
  } finally {
    await core.stop();
  }
});

test("DockCore.setSettings: nieudany zapis pierwszej zmiany cofa ją także w kopii tablicy, druga zostaje", async () => {
  const { coreFromFixture, baseFixture } = await import("./testing/fixtures");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-dock2-"));
  const store = new SettingsStore(join(d, "settings.json"));
  await store.init();
  await store.seed({ dockNotify: true, dockAlarmSound: false });
  const { core } = await coreFromFixture(baseFixture("settings-rollback"), { persistence: store });
  const inner = store as unknown as { persist: (state: unknown) => Promise<void> };
  const orig = inner.persist.bind(store);
  let calls = 0;
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  inner.persist = async (state) => {
    if (calls++ === 0) { await gate; throw new Error("disk full"); }
    return orig(state);
  };
  try {
    const first = core.setSettings({ notify: false });
    await new Promise((r) => setImmediate(r));
    const second = core.setSettings({ alarmSound: true });
    release();
    await assert.rejects(first);
    await second;
    assert.equal(core.settings().notify, true, "odrzucona zmiana cofnięta");
    assert.equal(core.settings().alarmSound, true, "późniejsza zmiana zostaje");
  } finally {
    await core.stop();
  }
});

test("DockCore.setSettings: nakładające się zmiany tego samego klucza przy wolnym odczycie — dysk zgodny z pamięcią", async () => {
  const { coreFromFixture, baseFixture } = await import("./testing/fixtures");
  // Wtyczka: load() czyta plik, więc obie zmiany mogą wczytać stan sprzed pierwszego zapisu.
  const disk: Record<string, unknown> = { dockAlarmSound: false, dockNotify: true };
  const tick = () => new Promise((r) => setImmediate(r));
  const persistence = {
    load: async () => { const snap = { ...disk }; await tick(); return snap; },
    save: async (fields: Record<string, unknown>) => { await tick(); Object.assign(disk, fields); },
  };
  const { core } = await coreFromFixture(baseFixture("settings-overlap"), { persistence });
  try {
    const a = core.setSettings({ alarmSound: true });
    const b = core.setSettings({ alarmSound: false });
    await Promise.all([a, b]);
    assert.equal(core.settings().alarmSound, false);
    assert.equal(disk.dockAlarmSound, false, "na dysku ta sama wartość co w pamięci");
    assert.equal(disk.dockNotify, true, "klucz spoza łatki nietknięty");
  } finally {
    await core.stop();
  }
});

test("nowszy schemat pliku: wyłączenie dziennika Glauki nie jest potwierdzane — błąd tylko do odczytu, pamięć i plik bez zmian, restart widzi to samo", async () => {
  const d = await mkdtemp(join(tmpdir(), "mo-settings-newer-glauka-"));
  const file = join(d, "settings.json");
  const text = JSON.stringify({ version: 2, seeded: true, glauka: { journal: true }, dock: { dockTheme: "dark" } });
  await writeFile(file, text);
  const s = new SettingsStore(file);
  await s.init();
  await assert.rejects(s.setGlauka({ journal: false }), (e: unknown) => e instanceof SettingsReadOnlyError);
  assert.equal(s.glaukaJournal, true, "pamięć cofnięta");
  await assert.rejects(s.setGlaukaModels({ conversation: { model: "opus" } }), (e: unknown) => e instanceof SettingsReadOnlyError);
  assert.notEqual(s.glaukaModels.conversation.model, "opus");
  assert.equal(await s.seed({ dockAccent: "green" }), false, "zasianie nie udaje zapisu");
  // Dwie zmiany naraz: obie odrzucone, żadna nie zostaje w pamięci.
  const both = await Promise.allSettled([s.setGlauka({ journal: false }), s.save({ dockTheme: "light" })]);
  assert.deepEqual(both.map((r) => r.status), ["rejected", "rejected"]);
  assert.equal(s.glaukaJournal, true);
  assert.equal((await s.load()).dockTheme, "dark");
  assert.equal(await readFile(file, "utf8"), text, "plik nietknięty");
  const after = new SettingsStore(file);
  await after.init();
  assert.equal(after.glaukaJournal, true);
  // Plik nowszej wersji bez zasiania: seed z hosta nie udaje zapisu i nie zmienia pamięci.
  const unseeded = join(d, "unseeded.json");
  const text2 = JSON.stringify({ version: 2, seeded: false });
  await writeFile(unseeded, text2);
  const u = new SettingsStore(unseeded);
  await u.init();
  assert.equal(await u.seed({ dockAccent: "green" }), false);
  assert.equal(u.seeded, false);
  assert.equal(await readFile(unseeded, "utf8"), text2);
});

test("POST /api/settings {glauka:{journal:false}} przy nowszym schemacie: 409 settings-read-only, odczyt dalej pokazuje włączony dziennik", async () => {
  const { startDockServer } = await import("./core/dock-server");
  const { PeerGuard } = await import("./core/peer-guard");
  const d = await mkdtemp(join(tmpdir(), "mo-settings-newer-http-"));
  const file = join(d, "settings.json");
  await writeFile(file, JSON.stringify({ version: 2, seeded: true, glauka: { journal: true } }));
  const store = new SettingsStore(file);
  await store.init();
  // Ta sama sekcja co w usłudze: zapis do magazynu, odpowiedź z wartości w pamięci.
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    glaukaJournal: {
      onPrompt: () => undefined, onRows: () => undefined, onAnswer: () => undefined,
      settings: () => ({ journal: store.glaukaJournal }),
      setSettings: async (p) => { if (p.journal !== undefined) await store.setGlauka({ journal: p.journal }); return { journal: store.glaukaJournal }; },
    },
  }, { peerGuard: PeerGuard.fixed("human") });
  try {
    const base = `http://127.0.0.1:${server.port}`;
    const r = await fetch(base + "/api/settings", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base },
      body: JSON.stringify({ glauka: { journal: false } }) });
    assert.equal(r.status, 409);
    assert.deepEqual(await r.json(), { ok: false, error: "settings-read-only" });
    assert.deepEqual((await (await fetch(base + "/api/settings")).json()).glauka, { journal: true });
  } finally { server.close(); }
});
