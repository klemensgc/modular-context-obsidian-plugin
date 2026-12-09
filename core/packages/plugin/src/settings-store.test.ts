/** Magazyn ustawień wtyczki: odtworzenie utraty kluczy data.json i jej brak po poprawce.
 *  Atrapa dysku zachowuje się jak loadData/saveData Obsidiana: brak / pusty plik = null, zapis nieatomowy
 *  (najpierw obcięcie pliku, potem treść), plik obok jako kopia zapasowa. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  BACKUPS_KEPT, KEY_DROP_LIMIT, NOTICE_AFTER_MS, SettingsStore, WAITING_NOTICE, type SettingsData,
} from "./settings-store";

const tick = () => new Promise<void>((r) => setImmediate(r));

/** Przykładowy data.json starszej wersji wtyczki: 32 klucze najwyższego poziomu (wartości wymyślone). */
function oldVersionFile(): SettingsData {
  return {
    aiProvider: "claude", autoMode: false, maxSessions: 12, fontSize: 13.5, layout: "single",
    customSkills: [{ id: "nora-notes", label: "nora-notes", description: "" }], hiddenSkills: ["graph"],
    skillConfig: { pulse: { pinned: true } }, skillUsage: { pulse: 4 }, deepHooks: true,
    transcriptSources: "fireflies", transcriptsOpened: ["standup.md"],
    registryCache: { version: 1, skills: [{ id: "pulse", version: "1.0.0" }] }, registryCachedAt: "2026-01-02T03:04:05.000Z",
    installedSkills: { pulse: { version: "1.0.0", installedAt: "2026-01-02", modified: false, contentHash: "abc" } },
    dockServer: true, dockBackend: "daemon", dockPort: 47960, dockAmbientAfterMs: 1_800_000, dockFluxAmbient: false,
    dockTheme: "dark", dockAccent: "blue", dockTone: "calm", dockWatermark: false, dockCompanion: true, dockPet: "owl",
    dockList: "compact", dockJudge: true, dockNudges: false,
    onboardingComplete: true,
    restoreState: { version: 1, snapshots: [{ id: 1, archived: false }], layout: { mode: "single" } },
    terminalTabs: { tabs: [{ id: "main", name: "Main" }], current: "main" },
  };
}

class FakeDisk {
  content: string | null;
  siblings = new Map<string, string>();
  writes = 0;
  nullLoads = 0;
  throwLoads = 0;
  /** Treść, którą zwraca surowy odczyt zamiast prawdziwej (np. plik w połowie). */
  rawOverride: string | null | undefined = undefined;
  rawThrows = 0;
  nonAtomic = false;
  constructor(data: SettingsData | null) { this.content = data === null ? null : JSON.stringify(data, null, 2); }
  async loadData(): Promise<unknown> {
    await tick();
    if (this.throwLoads > 0) { this.throwLoads--; throw new Error("EBUSY"); }
    if (this.nullLoads > 0) { this.nullLoads--; return null; }
    if (!this.content) return null;
    return JSON.parse(this.content);
  }
  async saveData(data: SettingsData): Promise<void> {
    this.writes++;
    const text = JSON.stringify(data, null, 2);
    if (this.nonAtomic) { this.content = ""; await tick(); await tick(); }
    this.content = text;
  }
  async readRaw(): Promise<string | null> {
    await tick();
    if (this.rawThrows > 0) { this.rawThrows--; throw new Error("EBUSY"); }
    return this.rawOverride !== undefined ? this.rawOverride : this.content;
  }
  get data(): SettingsData { return JSON.parse(this.content ?? "{}"); }
}

function makeStore(disk: FakeDisk) {
  let clock = Date.parse("2026-01-05T10:00:00Z");
  const notices: string[] = [];
  const logs: string[] = [];
  const store = new SettingsStore({
    load: () => disk.loadData(),
    save: (d) => disk.saveData(d),
    readRaw: () => disk.readRaw(),
    writeSibling: async (name, content) => { disk.siblings.set(name, content); },
    listSiblings: async () => [...disk.siblings.keys()],
    removeSibling: async (name) => { disk.siblings.delete(name); },
    notify: (m) => notices.push(m),
    log: (m) => logs.push(m),
    now: () => clock,
    sleep: async (ms) => { clock += ms; await tick(); },
  });
  return { store, notices, logs, advance: (ms: number) => { clock += ms; } };
}

/** Te same zapisy, które wtyczka robi zaraz po starcie (każdy czyta stan i dopisuje swój klucz):
 *  okno powitalne przy braku onboardingComplete, zapis tabów terminali, migawki sesji. */
async function startupWriters(s: SettingsStore): Promise<void> {
  await s.update((cur) => (cur.onboardingComplete ? undefined : { onboardingComplete: true }));
  await s.update(() => ({ terminalTabs: { tabs: [{ id: "main", name: "Main" }, { id: "t_aaaaaaaa", name: "Sam" }], current: "main" } }));
  await s.update((cur) => ({ restoreState: { ...(cur.restoreState ?? { version: 1, snapshots: [] }), snapshots: [{ id: 2, archived: false }] } }));
}

test("utrata ustawień: jeden pusty odczyt na starcie nie zostawia samych onboardingComplete, restoreState i terminalTabs", async () => {
  const before = oldVersionFile();
  const disk = new FakeDisk(before);
  disk.nullLoads = 1; // np. plik w trakcie zapisu albo dysk jeszcze niegotowy
  const { store } = makeStore(disk);
  await startupWriters(store);
  const after = disk.data;
  assert.deepEqual(Object.keys(after).sort(), Object.keys(before).sort(),
    `po starcie zostały klucze: ${Object.keys(after).sort().join(", ")}`);
  assert.equal(after.dockServer, true);
  assert.equal(after.dockBackend, "daemon");
  assert.equal(after.terminalTabs.tabs.length, 2);
});

test("odczyt rzuca przy istniejącym niepustym pliku: zero zapisów, ponawianie, jedno zdanie Notice, potem łatka na prawdziwym stanie", async () => {
  const before = oldVersionFile();
  const disk = new FakeDisk(before);
  disk.throwLoads = 40;
  disk.rawOverride = "{\n  \"aiProvider\": \"cla"; // plik widoczny, ale w połowie
  const { store, notices } = makeStore(disk);
  const pending = startupWriters(store);
  for (let i = 0; i < 25; i++) await tick();
  assert.equal(disk.writes, 0, "żaden zapis, dopóki ustawień nie da się przeczytać");
  assert.equal(store.loaded, false);
  // Dysk wraca: odczyt się udaje, a czekające zapisy lądują na prawdziwym stanie.
  disk.throwLoads = 0;
  disk.rawOverride = undefined;
  await pending;
  assert.ok(notices.length <= 1);
  assert.deepEqual(Object.keys(disk.data).sort(), Object.keys(before).sort());
  assert.equal(disk.data.dockBackend, "daemon");
});

test("odczyt null i nieczytelny surowy plik przez dłużej niż próg: Notice raz, bez zapisu", async () => {
  const disk = new FakeDisk(oldVersionFile());
  disk.nullLoads = 1_000;
  disk.rawThrows = 1_000;
  const { store, notices } = makeStore(disk);
  void store.patch({ dockTheme: "light" });
  for (let i = 0; i < 80; i++) await tick();
  assert.equal(disk.writes, 0);
  assert.deepEqual(notices, [WAITING_NOTICE]);
  assert.ok(NOTICE_AFTER_MS > 0);
  store.close();
});

test("przeplot: zapisy z różnych miejsc naraz (zapis nieatomowy, rejestr czeka na sieć) nie gubią kluczy", async () => {
  const before = oldVersionFile();
  const disk = new FakeDisk(before);
  disk.nonAtomic = true;
  const { store } = makeStore(disk);
  const registry = store.legacyHost();
  let releaseNetwork!: () => void;
  const network = new Promise<void>((r) => { releaseNetwork = r; });
  // Rejestr skilli: czyta cały obiekt, czeka na sieć, zapisuje cały obiekt (kod z pakietu wspólnego).
  const registryRefresh = (async () => {
    const data = await registry.loadData();
    await network;
    data.registryCache = { version: 2, skills: [] };
    data.registryCachedAt = "2026-01-05T10:00:00.000Z";
    await registry.saveData(data);
  })();
  await tick();
  await Promise.all([
    store.patch({ dockTheme: "light" }),
    store.update((cur) => ({ restoreState: { ...cur.restoreState, snapshots: [{ id: 9, archived: false }] } })),
    store.update(() => ({ terminalTabs: { tabs: [{ id: "main", name: "Main" }], current: "main" } })),
    store.patch({ transcriptsOpened: ["standup.md", "review.md"] }),
  ]);
  releaseNetwork();
  await registryRefresh;
  const after = disk.data;
  assert.deepEqual(Object.keys(after).sort(), Object.keys(before).sort());
  assert.equal(after.dockTheme, "light", "zmiana z równoległego zapisu nie została cofnięta przez starą kopię");
  assert.deepEqual(after.restoreState.snapshots, [{ id: 9, archived: false }]);
  assert.deepEqual(after.transcriptsOpened, ["standup.md", "review.md"]);
  assert.equal(after.registryCache.version, 2);
});

test("bezpiecznik: zapis gubiący więcej niż kilka kluczy odkłada kopię obecnego pliku; rotacja zostawia 3 ostatnie i nie rusza cudzej kopii", async () => {
  const before = oldVersionFile();
  const disk = new FakeDisk(before);
  disk.siblings.set("data.json.bak-2026-01-01-hang", "{}");
  const { store, logs, advance } = makeStore(disk);
  const drop = (keys: string[]) => Object.fromEntries(keys.map((k) => [k, undefined]));
  await store.patch(drop(["dockTone", "dockPet"])); // ≤ KEY_DROP_LIMIT: bez kopii
  assert.equal([...disk.siblings.keys()].length, 1);
  const original = disk.content!;
  await store.patch(drop(["dockTheme", "dockAccent", "dockWatermark", "dockCompanion", "dockList"]));
  const ours = () => [...disk.siblings.keys()].filter((n) => /bak-\d{4}-\d{2}-\d{2}T/.test(n)).sort();
  assert.equal(ours().length, 1);
  assert.equal(disk.siblings.get(ours()[0]), original, "kopia = plik sprzed zapisu");
  assert.ok(logs.some((l) => l.includes("dockTheme") && l.includes(ours()[0])));
  const groups = [["aiProvider", "autoMode", "maxSessions", "fontSize"], ["layout", "customSkills", "hiddenSkills", "transcriptsOpened"],
    ["skillConfig", "skillUsage", "deepHooks", "transcriptSources"]];
  for (const g of groups) { advance(60_000); await store.patch(drop(g)); }
  assert.equal(ours().length, BACKUPS_KEPT);
  assert.ok(disk.siblings.has("data.json.bak-2026-01-01-hang"), "kopia o innej nazwie zostaje");
  assert.ok(KEY_DROP_LIMIT >= 3);
});

test("pierwsze uruchomienie: brak pliku = puste ustawienia i zapis; pusty plik po kilku odczytach = puste ustawienia", async () => {
  const none = new FakeDisk(null);
  const a = makeStore(none);
  await a.store.update((cur) => (cur.onboardingComplete ? undefined : { onboardingComplete: true }));
  assert.deepEqual(none.data, { onboardingComplete: true });
  const empty = new FakeDisk(null);
  empty.content = "";
  const b = makeStore(empty);
  await b.store.patch({ aiProvider: "codex" });
  assert.deepEqual(empty.data, { aiProvider: "codex" });
});

test("zgodność: plik starszej wersji czytany i zapisywany bez zmian kluczy, wartości i formatu", async () => {
  const before = oldVersionFile();
  const disk = new FakeDisk(before);
  const { store } = makeStore(disk);
  assert.deepEqual(await store.read(), before);
  await store.patch({ fontSize: 14 });
  assert.equal(disk.content, JSON.stringify({ ...before, fontSize: 14 }, null, 2), "ta sama kolejność kluczy i ten sam zapis saveData");
  const copy = await store.read();
  copy.aiProvider = "codex"; // zmiana kopii niczego nie zapisuje
  assert.equal((await store.read()).aiProvider, "claude");
  assert.equal(disk.writes, 1);
});

test("gospodarz rejestru: saveData zapisuje tylko zmienione klucze; usunięty klucz znika", async () => {
  const disk = new FakeDisk(oldVersionFile());
  const { store } = makeStore(disk);
  const host = store.legacyHost();
  const data = await host.loadData();
  await store.patch({ dockAccent: "green" });
  delete data.registryCachedAt;
  data.installedSkills.pulse.version = "1.1.0";
  await host.saveData(data);
  assert.equal(disk.data.dockAccent, "green");
  assert.equal(disk.data.installedSkills.pulse.version, "1.1.0");
  assert.equal("registryCachedAt" in disk.data, false);
});

test("zmiana pliku z zewnątrz: ponowny odczyt w kolejce; nieudany odczyt zostawia stan", async () => {
  const disk = new FakeDisk(oldVersionFile());
  const { store } = makeStore(disk);
  await store.ready();
  disk.content = JSON.stringify({ ...oldVersionFile(), dockTheme: "light" }, null, 2);
  await store.reloadFromDisk();
  assert.equal((await store.read()).dockTheme, "light");
  disk.nullLoads = 1;
  await store.reloadFromDisk();
  assert.equal((await store.read()).dockTheme, "light");
  await store.patch({ dockPet: "cat" });
  assert.equal(Object.keys(disk.data).length, 32);
});
