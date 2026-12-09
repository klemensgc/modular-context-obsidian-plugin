import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DOCK_ACCENT_PRESETS, DOCK_SETTINGS_DEFAULTS, applyDockSettingsPatch, parseDockSettingsPatch, sanitizeDockSettings, startDockServer, type DockBoardSettings } from "./dock-server";
import { listPets, petSheet, readPetSheet, resetPetCache, scanPets } from "./dock-pets";

const bad = (o: Record<string, unknown>) => assert.throws(() => parseDockSettingsPatch(o), (e: any) => e.status === 400, JSON.stringify(o));

test("settings patch: every enum and type is validated, unknown keys are ignored", () => {
  assert.deepEqual(parseDockSettingsPatch({ theme: "light", accent: "#3DDC97", tone: "graphite", watermark: false, companion: "pet", pet: "glauka", junk: 1 }),
    { theme: "light", accent: "#3ddc97", tone: "graphite", watermark: false, companion: "pet", pet: "glauka" });
  assert.deepEqual(parseDockSettingsPatch({ pet: null }), { pet: null });
  assert.deepEqual(parseDockSettingsPatch({ nothing: true }), {});
  for (const theme of ["Copper", "red", "Dark", "", 1, null]) bad({ theme });
  for (const accent of ["eb670f", "#eb670", "#eb670f0", "#gg670f", "copper", "", 0, null]) bad({ accent });
  for (const tone of ["light", "WARM", 0, null]) bad({ tone });
  for (const watermark of ["true", 1, null]) bad({ watermark });
  for (const companion of ["master", "Pet", null]) bad({ companion });
  for (const pet of ["../etc", "Glauka", "-x", "a/b", "a".repeat(42), "", 7, true]) bad({ pet });
  assert.deepEqual(parseDockSettingsPatch({ pet: "a".repeat(41) }), { pet: "a".repeat(41) });
  assert.deepEqual(parseDockSettingsPatch({ pet: "my_pet-2" }), { pet: "my_pet-2" });
  bad({ ambientAfterMs: -1 });
  bad({ fluxAmbient: "no" });
});

test("settings patch: R5 preset names in theme migrate to dark + the preset accent", () => {
  const presets: Record<string, string> = { copper: "#eb670f", amber: "#f2a93b", ivory: "#f3ebe3", mint: "#3ddc97", sky: "#5ab4ff" };
  for (const [name, hex] of Object.entries(presets)) {
    assert.deepEqual(parseDockSettingsPatch({ theme: name }), { theme: "dark", accent: hex }, name);
    assert.equal(DOCK_ACCENT_PRESETS[name], hex);
  }
  // An explicit accent in the same body wins over the preset's.
  assert.deepEqual(parseDockSettingsPatch({ theme: "mint", accent: "#123456" }), { theme: "dark", accent: "#123456" });
  for (const theme of ["toString", "__proto__", "constructor"]) bad({ theme });
});

test("settings patch: list is validated key by key and merged, not replaced", () => {
  assert.deepEqual(parseDockSettingsPatch({ list: { sort: "state", junk: 1 } }), { list: { sort: "state" } });
  assert.deepEqual(parseDockSettingsPatch({ list: { layout: "pages", showClosed: false, showTerminals: false } }),
    { list: { layout: "pages", showClosed: false, showTerminals: false } });
  assert.deepEqual(parseDockSettingsPatch({ list: {} }), { list: {} });
  for (const list of [null, [], "recent", 1, true]) bad({ list });
  for (const sort of ["Recent", "name", null, 1]) bad({ list: { sort } });
  for (const layout of ["pager", "", null]) bad({ list: { layout } });
  for (const showClosed of ["true", 1, null]) bad({ list: { showClosed } });
  for (const showTerminals of ["false", 0]) bad({ list: { showTerminals } });
  const next = applyDockSettingsPatch(DOCK_SETTINGS_DEFAULTS, { list: { showClosed: false }, accent: "#ff6b8a" });
  assert.deepEqual(next.list, { ...DOCK_SETTINGS_DEFAULTS.list, showClosed: false });
  assert.equal(next.accent, "#ff6b8a");
  assert.equal(DOCK_SETTINGS_DEFAULTS.list.showClosed, true, "defaults are not mutated");
});

test("stored settings fall back to defaults field by field; old preset themes migrate", () => {
  assert.deepEqual(sanitizeDockSettings({}), DOCK_SETTINGS_DEFAULTS);
  assert.deepEqual(sanitizeDockSettings({ theme: "sky", tone: "nope", watermark: false, companion: "pet", pet: "../x", ambientAfterMs: null }),
    // Stored settings without `notify` come from an earlier version: banners stay on there.
    { ...DOCK_SETTINGS_DEFAULTS, theme: "dark", accent: "#5ab4ff", watermark: false, companion: "pet", ambientAfterMs: null, notify: true });
  // A stored accent beats the old preset; light stays light.
  assert.equal(sanitizeDockSettings({ theme: "amber", accent: "#ABCDEF" }).accent, "#abcdef");
  assert.equal(sanitizeDockSettings({ theme: "light", accent: "nope" }).theme, "light");
  assert.equal(sanitizeDockSettings({ theme: "light", accent: "nope" }).accent, "#eb670f");
  assert.deepEqual(sanitizeDockSettings({ list: { sort: "state", layout: "bogus", showClosed: false } }).list,
    { sort: "state", layout: "scroll", showClosed: false, showTerminals: true });
  assert.deepEqual(sanitizeDockSettings({ list: "x" }).list, DOCK_SETTINGS_DEFAULTS.list);
  assert.equal(DOCK_SETTINGS_DEFAULTS.theme, "dark");
  assert.equal(DOCK_SETTINGS_DEFAULTS.accent, "#eb670f");
  assert.equal(DOCK_SETTINGS_DEFAULTS.tone, "warm");
  assert.equal(DOCK_SETTINGS_DEFAULTS.watermark, true);
  assert.equal(DOCK_SETTINGS_DEFAULTS.companion, "supervisor");
  assert.equal(DOCK_SETTINGS_DEFAULTS.pet, null);
  assert.deepEqual(DOCK_SETTINGS_DEFAULTS.list, { sort: "recent", layout: "scroll", showClosed: true, showTerminals: true });
});

/** A temporary CODEX_HOME with one valid pet and several broken ones. */
function codexFixture(): string {
  const home = mkdtempSync(join(process.env.MC_TEST_TMP || tmpdir(), "codex-home-"));
  const pet = (folder: string, json: string | null, files: Record<string, Buffer> = {}) => {
    const dir = join(home, "pets", folder);
    mkdirSync(dir, { recursive: true });
    if (json !== null) writeFileSync(join(dir, "pet.json"), json);
    for (const [name, body] of Object.entries(files)) writeFileSync(join(dir, name), body);
    return dir;
  };
  const sheet = Buffer.from("RIFF\u0000\u0000\u0000\u0000WEBPVP8 synthetic", "latin1");
  pet("glauka", JSON.stringify({ id: "glauka", displayName: "Glauka", description: "Synthetic owl", spriteVersionNumber: 2, spritesheetPath: "spritesheet.webp" }), { "spritesheet.webp": sheet });
  pet("broken-json", "{ not json", { "spritesheet.webp": sheet });
  pet("escape", JSON.stringify({ id: "escape", displayName: "Escape", spritesheetPath: "../glauka/spritesheet.webp" }));
  pet("bad-id", JSON.stringify({ id: "Bad Id", spritesheetPath: "s.png" }), { "s.png": sheet });
  pet("no-sheet", JSON.stringify({ id: "no-sheet", spritesheetPath: "missing.webp" }));
  pet("svg", JSON.stringify({ id: "svg", spritesheetPath: "s.svg" }), { "s.svg": Buffer.from("<svg/>") });
  const link = pet("linked", JSON.stringify({ id: "linked", spritesheetPath: "s.webp" }));
  symlinkSync(join(home, "pets", "glauka", "spritesheet.webp"), join(link, "s.webp"));
  pet("empty", null);
  writeFileSync(join(home, "pets", "stray-file.json"), "{}");
  return home;
}

test("pets listing keeps only valid pets and never throws", () => {
  const home = codexFixture();
  try {
    const pets = scanPets(home);
    assert.deepEqual(pets.map((p) => p.id), ["glauka"]);
    assert.deepEqual(listPets(0, home), [{ id: "glauka", displayName: "Glauka", description: "Synthetic owl", version: 2, sheet: "/assets/pet/glauka/sheet" }]);
    assert.deepEqual(scanPets(join(home, "does-not-exist")), []);
    assert.equal(petSheet("glauka", 0, home)?.contentType, "image/webp");
    for (const id of ["escape", "linked", "broken-json", "../glauka", "GLAUKA", ""]) assert.equal(petSheet(id, 0, home), null, id);
    // Telefon: bajty arkusza z tego samego pliku, ze stałym limitem; nieznany / za duży = null.
    const bytes = readPetSheet("glauka", 1024 * 1024, 0, home);
    assert.ok(bytes && bytes.length === petSheet("glauka", 0, home)!.size);
    assert.equal(readPetSheet("glauka", bytes!.length - 1, 0, home), null, "ponad limit");
    for (const id of ["escape", "linked", "../glauka", ""]) assert.equal(readPetSheet(id, 1024 * 1024, 0, home), null, id);
  } finally { resetPetCache(); rmSync(home, { recursive: true, force: true }); }
});

test("pets listing is cached for 30 s per CODEX_HOME", () => {
  const home = codexFixture();
  try {
    assert.equal(listPets(1_000, home).length, 1);
    rmSync(join(home, "pets", "glauka", "pet.json"));
    assert.equal(listPets(20_000, home).length, 1, "within 30 s the cached listing is served");
    assert.equal(listPets(31_001, home).length, 0, "after 30 s the folder is read again");
  } finally { resetPetCache(); rmSync(home, { recursive: true, force: true }); }
});

test("HTTP: partial settings POST, settings in /api/agents, /api/pets and the sprite sheet", async () => {
  const home = codexFixture();
  const prev = process.env.CODEX_HOME;
  process.env.CODEX_HOME = home;
  resetPetCache();
  let settings: DockBoardSettings = { ...DOCK_SETTINGS_DEFAULTS };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    settings: () => settings, setSettings: async (patch) => (settings = applyDockSettingsPatch(settings, patch)),
  });
  const base = `http://127.0.0.1:${server.port}`;
  const post = (body: unknown) => fetch(base + "/api/settings", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  try {
    const ok = await (await post({ theme: "ivory", companion: "pet", pet: "glauka", unknown: "x" })).json();
    assert.deepEqual(ok, { ok: true, settings: { ...DOCK_SETTINGS_DEFAULTS, theme: "dark", accent: "#f3ebe3", companion: "pet", pet: "glauka" } });
    const light = await (await post({ theme: "light", accent: "#FF6B8A", list: { sort: "state" } })).json();
    assert.equal(light.settings.theme, "light");
    assert.equal(light.settings.accent, "#ff6b8a");
    assert.deepEqual(light.settings.list, { ...DOCK_SETTINGS_DEFAULTS.list, sort: "state" });
    const partial = await (await post({ list: { showClosed: false } })).json();
    assert.deepEqual(partial.settings.list, { ...DOCK_SETTINGS_DEFAULTS.list, sort: "state", showClosed: false }, "list keys merge");
    assert.equal((await post({ tone: "neon" })).status, 400);
    assert.equal((await post({ watermark: "off" })).status, 400);
    assert.equal((await post({ accent: "red", tone: "black" })).status, 400);
    assert.equal((await post({ list: { layout: "grid" } })).status, 400);
    assert.equal(settings.tone, "warm", "a rejected patch changes nothing");
    assert.equal(settings.list.layout, "scroll");
    const agents = await (await fetch(base + "/api/agents")).json();
    assert.deepEqual(agents.settings, settings);
    const pets = await (await fetch(base + "/api/pets")).json();
    assert.deepEqual(pets.pets.map((p: any) => p.id), ["glauka"]);
    assert.equal(JSON.stringify(pets).includes(home), false, "no filesystem path leaves the server");
    const sheet = await fetch(base + pets.pets[0].sheet);
    assert.equal(sheet.status, 200);
    assert.equal(sheet.headers.get("content-type"), "image/webp");
    assert.equal(sheet.headers.get("cache-control"), "max-age=300");
    assert.equal(Buffer.from(await sheet.arrayBuffer()).subarray(0, 4).toString("latin1"), "RIFF");
    for (const path of ["/assets/pet/escape/sheet", "/assets/pet/..%2Fglauka/sheet", "/assets/pet/GLAUKA/sheet", "/assets/pet/glauka/pet.json", "/assets/pet/glauka/sheet/x"]) {
      assert.equal((await fetch(base + path)).status, 404, path);
    }
  } finally {
    server.close();
    resetPetCache();
    if (prev === undefined) delete process.env.CODEX_HOME; else process.env.CODEX_HOME = prev;
    rmSync(home, { recursive: true, force: true });
  }
});

test("krok 12: notify — nowa instalacja bez banerów, wcześniejsza wersja z nimi; patch tylko boolean (400)", () => {
  assert.equal(DOCK_SETTINGS_DEFAULTS.notify, false);
  assert.deepEqual(parseDockSettingsPatch({ notify: false }), { notify: false });
  for (const notify of ["false", 0, 1, null, {}]) bad({ notify });
  // Nic nie zapisano: nowa instalacja.
  assert.equal(sanitizeDockSettings({}).notify, false);
  assert.equal(sanitizeDockSettings({ notify: "no" }).notify, false);
  // Zapisany inny klucz tablicy (aplikacja przenosi dźwięk przy każdym starcie usługi): wcześniejsza wersja, banery jak dotąd.
  assert.equal(sanitizeDockSettings({ alarmSound: false }).notify, true);
  assert.equal(sanitizeDockSettings({ theme: "dark", notify: "no" }).notify, true);
  // Zapisana wartość zawsze wygrywa.
  assert.equal(sanitizeDockSettings({ notify: false, alarmSound: false }).notify, false);
  assert.equal(sanitizeDockSettings({ notify: true }).notify, true);
  assert.equal(applyDockSettingsPatch(DOCK_SETTINGS_DEFAULTS, { notify: true }).notify, true);
});

test("banery: migracja w obie strony przez trasę POST /api/settings i ponowny start usługi", async () => {
  const { SettingsStore } = await import("../settings-store");
  const { coreFromFixture, baseFixture } = await import("../testing/fixtures");
  const home = mkdtempSync(join(tmpdir(), "mo-banners-"));
  /** Usługa na pliku ustawień: rdzeń z prawdziwym magazynem i trasa ustawień przed nim. */
  async function daemon(file: string) {
    const store = new SettingsStore(file);
    await store.init();
    const { core } = await coreFromFixture(baseFixture("banners"), { persistence: store });
    const server = await startDockServer(0, {
      listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
      setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
      settings: () => core.settings(), setSettings: (patch) => core.setSettings(patch),
    });
    const post = (body: unknown) => fetch(`http://127.0.0.1:${server.port}/api/settings`,
      { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { core, post, stop: async () => { server.close(); await core.stop(); } };
  }
  const disk = (file: string) => JSON.parse(readFileSync(file, "utf8")).dock as Record<string, unknown>;
  try {
    // Nowa instalacja: bez pliku ustawień banery są wyłączone; pierwszy zapis aplikacji (dźwięk po starcie usługi)
    // utrwala to rozstrzygnięcie, więc po ponownym starcie (plik ma już klucz dźwięku) banery nadal są wyłączone.
    const fresh = join(home, "fresh.json");
    let d = await daemon(fresh);
    assert.equal(d.core.settings().notify, false);
    assert.equal((await d.post({ alarmSound: false })).status, 200);
    assert.equal(disk(fresh).dockNotify, false);
    await d.stop();
    d = await daemon(fresh);
    assert.equal(d.core.settings().notify, false, "restart keeps banners off");
    // Włączenie przez człowieka zostaje.
    assert.equal((await (await d.post({ notify: true })).json()).settings.notify, true);
    await d.stop();
    d = await daemon(fresh);
    assert.equal(d.core.settings().notify, true);
    await d.stop();

    // Aktualizacja: plik wcześniejszej wersji bez `dockNotify` (banery były domyślnie włączone) zostaje przy banerach
    // włączonych, także po zapisie i ponownym starcie, a zapis ich nie dopisuje.
    const old = join(home, "old.json");
    writeFileSync(old, JSON.stringify({ version: 1, seeded: false, dock: { dockAlarmSound: false } }));
    d = await daemon(old);
    assert.equal(d.core.settings().notify, true);
    assert.equal((await d.post({ alarmSound: false })).status, 200);
    assert.equal(disk(old).dockNotify, undefined, "the update writes nothing about banners");
    await d.stop();
    d = await daemon(old);
    assert.equal(d.core.settings().notify, true, "existing install keeps banners on");
    await d.stop();

    // Aktualizacja z jawnie wyłączonymi: zostają wyłączone.
    const off = join(home, "off.json");
    writeFileSync(off, JSON.stringify({ version: 1, seeded: true, dock: { dockNotify: false, dockAlarmSound: true } }));
    d = await daemon(off);
    assert.equal(d.core.settings().notify, false);
    await d.stop();
  } finally { rmSync(home, { recursive: true, force: true }); }
});

test("krok 11: terminalAppSend — domyślnie false, patch tylko boolean (400), sanitize: tylko jawne true włącza", () => {
  assert.equal(DOCK_SETTINGS_DEFAULTS.terminalAppSend, false);
  assert.deepEqual(parseDockSettingsPatch({ terminalAppSend: true }), { terminalAppSend: true });
  assert.deepEqual(parseDockSettingsPatch({ terminalAppSend: false }), { terminalAppSend: false });
  for (const terminalAppSend of ["true", 1, 0, null, {}]) bad({ terminalAppSend });
  assert.equal(sanitizeDockSettings({}).terminalAppSend, false);
  assert.equal(sanitizeDockSettings({ terminalAppSend: "yes" }).terminalAppSend, false);
  assert.equal(sanitizeDockSettings({ terminalAppSend: 1 }).terminalAppSend, false);
  assert.equal(sanitizeDockSettings({ terminalAppSend: true }).terminalAppSend, true);
  assert.equal(applyDockSettingsPatch(DOCK_SETTINGS_DEFAULTS, { terminalAppSend: true }).terminalAppSend, true);
});

test("laneWindow: domyślnie 3h, patch tylko \"3h\" | \"today\" (400), sanitize wraca do 3h, POST zmienia tylko ten klucz", async () => {
  assert.equal(DOCK_SETTINGS_DEFAULTS.laneWindow, "3h");
  assert.deepEqual(parseDockSettingsPatch({ laneWindow: "today" }), { laneWindow: "today" });
  assert.deepEqual(parseDockSettingsPatch({ laneWindow: "3h" }), { laneWindow: "3h" });
  for (const laneWindow of ["Today", "3H", "24h", "", 3, null, true, {}]) bad({ laneWindow });
  assert.equal(sanitizeDockSettings({}).laneWindow, "3h");
  assert.equal(sanitizeDockSettings({ laneWindow: "week" }).laneWindow, "3h");
  assert.equal(sanitizeDockSettings({ laneWindow: 3 }).laneWindow, "3h");
  assert.equal(sanitizeDockSettings({ laneWindow: "today" }).laneWindow, "today");
  const next = applyDockSettingsPatch(DOCK_SETTINGS_DEFAULTS, { laneWindow: "today" });
  assert.equal(next.laneWindow, "today");
  assert.deepEqual(next.list, DOCK_SETTINGS_DEFAULTS.list, "the list keeps its own settings");
  assert.equal(DOCK_SETTINGS_DEFAULTS.laneWindow, "3h", "defaults are not mutated");
  let settings: DockBoardSettings = { ...DOCK_SETTINGS_DEFAULTS };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    settings: () => settings, setSettings: async (patch) => (settings = applyDockSettingsPatch(settings, patch)),
  });
  const base = `http://127.0.0.1:${server.port}`;
  const post = (body: unknown) => fetch(base + "/api/settings", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  try {
    const ok = await (await post({ laneWindow: "today" })).json();
    assert.deepEqual(ok, { ok: true, settings: { ...DOCK_SETTINGS_DEFAULTS, laneWindow: "today" } });
    assert.equal((await post({ laneWindow: "yesterday" })).status, 400);
    assert.equal(settings.laneWindow, "today", "a rejected patch changes nothing");
    assert.equal((await (await fetch(base + "/api/agents")).json()).settings.laneWindow, "today");
  } finally { server.close(); }
});

test("clock: domyślnie minimal, patch tylko jeden z sześciu stylów (400), sanitize wraca do minimal, POST zmienia tylko ten klucz", async () => {
  const styles = ["minimal", "flip", "blocks", "particles", "braun", "word"];
  assert.equal(DOCK_SETTINGS_DEFAULTS.clock, "minimal");
  for (const clock of styles) {
    assert.deepEqual(parseDockSettingsPatch({ clock }), { clock });
    assert.equal(sanitizeDockSettings({ clock }).clock, clock);
  }
  for (const clock of ["Flip", "analog", "words", "", 1, null, true, {}, ["flip"]]) bad({ clock });
  assert.equal(sanitizeDockSettings({}).clock, "minimal");
  assert.equal(sanitizeDockSettings({ clock: "nixie" }).clock, "minimal");
  assert.equal(sanitizeDockSettings({ clock: 2 }).clock, "minimal");
  const next = applyDockSettingsPatch(DOCK_SETTINGS_DEFAULTS, { clock: "braun" });
  assert.equal(next.clock, "braun");
  assert.equal(next.laneWindow, DOCK_SETTINGS_DEFAULTS.laneWindow, "other keys stay");
  assert.equal(DOCK_SETTINGS_DEFAULTS.clock, "minimal", "defaults are not mutated");
  let settings: DockBoardSettings = { ...DOCK_SETTINGS_DEFAULTS };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    settings: () => settings, setSettings: async (patch) => (settings = applyDockSettingsPatch(settings, patch)),
  });
  const base = `http://127.0.0.1:${server.port}`;
  const post = (body: unknown) => fetch(base + "/api/settings", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  try {
    const ok = await (await post({ clock: "flip" })).json();
    assert.deepEqual(ok, { ok: true, settings: { ...DOCK_SETTINGS_DEFAULTS, clock: "flip" } });
    assert.equal((await post({ clock: "cuckoo" })).status, 400);
    assert.equal(settings.clock, "flip", "a rejected patch changes nothing");
    assert.equal((await (await fetch(base + "/api/agents")).json()).settings.clock, "flip");
  } finally { server.close(); }
});

test("UX1 P3/P4: alarmSound domyślnie wyłączony (tylko jawne true włącza); attentionMinTurnMs domyślnie 60 s, 0…30 min", () => {
  assert.equal(DOCK_SETTINGS_DEFAULTS.alarmSound, false);
  assert.equal(sanitizeDockSettings({}).alarmSound, false, "brak klucza (np. ta maszyna przed UX1) = bez dzwonka");
  assert.equal(sanitizeDockSettings({ alarmSound: true }).alarmSound, true);
  assert.equal(sanitizeDockSettings({ alarmSound: "true" }).alarmSound, false);
  assert.equal(DOCK_SETTINGS_DEFAULTS.attentionMinTurnMs, 60_000);
  assert.equal(sanitizeDockSettings({ attentionMinTurnMs: 90_000 }).attentionMinTurnMs, 90_000);
  for (const v of [-1, 1.5, "60000", null, 30 * 60_000 + 1]) assert.equal(sanitizeDockSettings({ attentionMinTurnMs: v }).attentionMinTurnMs, 60_000, String(v));
  assert.deepEqual(parseDockSettingsPatch({ attentionMinTurnMs: 0, alarmSound: true }), { attentionMinTurnMs: 0, alarmSound: true });
  for (const attentionMinTurnMs of [-1, 1.5, "60000", null, 30 * 60_000 + 1]) bad({ attentionMinTurnMs });
});
