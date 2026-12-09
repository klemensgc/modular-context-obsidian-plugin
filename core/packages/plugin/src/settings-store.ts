/** Jedyny magazyn ustawień wtyczki (data.json). Każdy odczyt i zapis ustawień idzie tędy.
 *
 *  Dawny wzór „const data = (await loadData()) ?? {}; …; await saveData(data)” w wielu miejscach naraz
 *  gubił klucze na dwa sposoby:
 *   1. odczyt dał null (plik pusty w trakcie nieatomowego zapisu, dysk albo synchronizacja jeszcze niegotowe,
 *      błąd parsowania), a pierwsze miejsce, które coś zapisało, nadpisało cały plik obiektem zbudowanym z {};
 *   2. dwa zapisy load-modify-save z różnych miejsc przeplotły się, a późniejszy zapisał nieaktualną kopię
 *      i cofnął zmianę wcześniejszego (albo przeczytał plik w chwili, gdy tamten był w połowie zapisu).
 *
 *  Magazyn:
 *   - czyta plik raz, na starcie, i trzyma stan w pamięci; zapis to łatka na tym stanie, nigdy cały obiekt z pustego;
 *   - zapisy idą jeden po drugim (kolejka), więc nie ma przeplotu load-modify-save;
 *   - nie zapisuje niczego, dopóki początkowy odczyt się nie uda: null albo wyjątek przy istniejącym niepustym
 *     pliku = ponów odczyt (z rosnącą przerwą) i czekaj; po dłuższym czekaniu jedno zdanie Notice;
 *   - bezpiecznik: zapis, który zmniejszyłby liczbę kluczy najwyższego poziomu o więcej niż KEY_DROP_LIMIT,
 *     najpierw odkłada kopię obecnego pliku obok (data.json.bak-<data>, trzy ostatnie) i loguje zdarzenie.
 *  Format pliku się nie zmienia: zapis woła to samo saveData Obsidiana co dawniej. */

export type SettingsData = Record<string, any>;

export interface SettingsStoreDeps {
  /** Plugin.loadData: obiekt, null (brak / pusty / nieczytelny plik) albo wyjątek. */
  load(): Promise<unknown>;
  /** Plugin.saveData: zapis całego obiektu w dotychczasowym formacie. */
  save(data: SettingsData): Promise<void>;
  /** Surowa treść data.json; null = pliku nie ma. Wyjątek = nie wiadomo (traktowane jak „istnieje”). */
  readRaw(): Promise<string | null>;
  /** Zapis pliku obok data.json (nazwa bez katalogu). */
  writeSibling(name: string, content: string): Promise<void>;
  /** Nazwy plików w katalogu wtyczki (bez katalogu). */
  listSiblings(): Promise<string[]>;
  removeSibling(name: string): Promise<void>;
  notify(message: string): void;
  log(message: string): void;
  now?(): number;
  sleep?(ms: number): Promise<void>;
}

/** Ile kluczy najwyższego poziomu może naraz zniknąć bez kopii zapasowej. */
export const KEY_DROP_LIMIT = 3;
/** Ile kopii zapasowych magazynu zostaje (starsze są usuwane; cudze kopie o innej nazwie nie są ruszane). */
export const BACKUPS_KEPT = 3;
/** Po jakim czasie czekania na czytelny plik pokazujemy Notice. */
export const NOTICE_AFTER_MS = 5_000;
/** Ile razy z rzędu istniejący, ale pusty plik musi się powtórzyć, by uznać go za puste ustawienia. */
export const EMPTY_READS_ACCEPTED = 3;
export const RETRY_FIRST_MS = 250;
export const RETRY_MAX_MS = 10_000;
export const WAITING_NOTICE = "Modular Context can't read its settings file yet, so it won't save anything until it can.";

const BACKUP_PREFIX = "data.json.bak-";
/** Tylko kopie z tą postacią nazwy podlegają rotacji (np. data.json.bak-2026-01-02T03-04-05). */
const BACKUP_RE = /^data\.json\.bak-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}(?:-\d+)?$/;

const isObject = (v: unknown): v is SettingsData => typeof v === "object" && v !== null && !Array.isArray(v);
/** Kopia jak po zapisie na dysk i odczycie (undefined znika, daty stają się tekstem). */
const clone = (v: SettingsData): SettingsData => JSON.parse(JSON.stringify(v));
const stamp = (ms: number): string => new Date(ms).toISOString().slice(0, 19).replace(/:/g, "-");

export class SettingsStore {
  private state: SettingsData | null = null;
  private readonly readyP: Promise<void>;
  private chain: Promise<unknown> = Promise.resolve();
  private closed = false;
  private readonly now: () => number;
  private readonly sleep: (ms: number) => Promise<void>;
  /** Kopie zwrócone przez legacyHost().loadData → ich stan z chwili odczytu (dla łatki z różnic). */
  private readonly legacyBase = new WeakMap<object, Map<string, string>>();

  constructor(private readonly deps: SettingsStoreDeps) {
    this.now = deps.now ?? (() => Date.now());
    this.sleep = deps.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)));
    this.readyP = this.initialLoad();
  }

  /** Spełnia się, gdy ustawienia są w pamięci. Przy nieczytelnym pliku czeka (i nic nie zapisuje). */
  ready(): Promise<void> { return this.readyP; }

  /** Czy początkowy odczyt się udał. */
  get loaded(): boolean { return this.state !== null; }

  /** Kopia bieżących ustawień (czeka na początkowy odczyt). Zmiany w kopii niczego nie zapisują. */
  async read(): Promise<SettingsData> {
    await this.readyP;
    return clone(this.state!);
  }

  /** Łatka na bieżącym stanie: podane klucze zastępują dotychczasowe, undefined usuwa klucz. Pozostałe klucze
   *  zostają. Zapisy idą po kolei; zapis czeka na udany początkowy odczyt. */
  patch(fields: SettingsData): Promise<void> {
    return this.update(() => fields);
  }

  /** Odczyt i łatka w jednym kroku kolejki (bez przeplotu z innymi zapisami): fn dostaje kopię stanu
   *  i zwraca łatkę (albo nic = bez zapisu). */
  update(fn: (current: SettingsData) => SettingsData | void | Promise<SettingsData | void>): Promise<void> {
    const run = this.chain.then(async () => {
      await this.readyP;
      const fields = await fn(clone(this.state!));
      if (!fields) return;
      const next: SettingsData = { ...this.state! };
      for (const [k, v] of Object.entries(fields)) {
        if (v === undefined) delete next[k];
        else next[k] = v;
      }
      await this.guardKeyDrop(this.state!, next);
      await this.deps.save(next);
      this.state = next;
    });
    this.chain = run.catch(() => undefined);
    return run;
  }

  /** Plik zmieniony z zewnątrz (np. synchronizacja): wczytaj go ponownie w kolejce. Nieudany odczyt = stan zostaje. */
  reloadFromDisk(): Promise<void> {
    const run = this.chain.then(async () => {
      await this.readyP;
      try {
        const v = await this.deps.load();
        if (isObject(v)) this.state = v;
      } catch { /* zostaje stan w pamięci */ }
    });
    this.chain = run.catch(() => undefined);
    return run;
  }

  /** Wyładowanie wtyczki: przerywa ponawianie odczytu (oczekujące zapisy zostają niewykonane). */
  close(): void { this.closed = true; }

  /** Gospodarz w kształcie loadData/saveData dla kodu, który pracuje na całym obiekcie (rejestr skilli):
   *  saveData zapisuje tylko klucze zmienione względem kopii, którą ten sam kod dostał z loadData. */
  legacyHost(): { loadData(): Promise<SettingsData>; saveData(data: SettingsData): Promise<void> } {
    return {
      loadData: async () => {
        const copy = await this.read();
        const base = new Map<string, string>();
        for (const [k, v] of Object.entries(copy)) base.set(k, JSON.stringify(v));
        this.legacyBase.set(copy, base);
        return copy;
      },
      saveData: (data: SettingsData) => {
        const base = this.legacyBase.get(data);
        if (!base) return this.patch(data);
        const fields: SettingsData = {};
        for (const [k, v] of Object.entries(data)) if (base.get(k) !== JSON.stringify(v)) fields[k] = v;
        for (const k of base.keys()) if (!(k in data)) fields[k] = undefined;
        for (const [k, v] of Object.entries(data)) base.set(k, JSON.stringify(v));
        return Object.keys(fields).length ? this.patch(fields) : Promise.resolve();
      },
    };
  }

  private async initialLoad(): Promise<void> {
    const started = this.now();
    let delay = RETRY_FIRST_MS;
    let empties = 0;
    let noticed = false;
    for (;;) {
      if (this.closed) return new Promise<void>(() => undefined);
      let value: unknown = null;
      try { value = await this.deps.load(); } catch { value = null; }
      if (isObject(value)) { this.state = value; return; }
      let raw: string | null | undefined;
      try { raw = await this.deps.readRaw(); } catch { raw = undefined; }
      if (raw === null) { this.state = {}; return; } // pierwsze uruchomienie: pliku nie ma, nie ma czego zgubić
      if (typeof raw === "string") {
        if (raw.trim() === "") {
          if (++empties >= EMPTY_READS_ACCEPTED) { this.state = {}; return; }
        } else {
          empties = 0;
          try {
            const parsed = JSON.parse(raw);
            if (isObject(parsed)) {
              this.deps.log("[mc settings] loadData gave nothing, but data.json is readable — using the file");
              this.state = parsed;
              return;
            }
          } catch { /* plik w połowie zapisu albo jeszcze niedostępny */ }
        }
      }
      if (!noticed && this.now() - started >= NOTICE_AFTER_MS) {
        noticed = true;
        this.deps.log("[mc settings] data.json exists but cannot be read yet — not saving until it can");
        this.deps.notify(WAITING_NOTICE);
      }
      await this.sleep(delay);
      delay = Math.min(delay * 2, RETRY_MAX_MS);
    }
  }

  /** Bezpiecznik: zapis gubiący więcej niż KEY_DROP_LIMIT kluczy najpierw odkłada kopię obecnego pliku. */
  private async guardKeyDrop(prev: SettingsData, next: SettingsData): Promise<void> {
    const before = Object.keys(prev).length;
    const after = Object.keys(next).length;
    if (before - after <= KEY_DROP_LIMIT) return;
    const dropped = Object.keys(prev).filter((k) => !(k in next));
    let content: string;
    try { content = (await this.deps.readRaw()) ?? JSON.stringify(prev, null, 2); } catch { content = JSON.stringify(prev, null, 2); }
    if (content.trim() === "") content = JSON.stringify(prev, null, 2);
    let names: string[] = [];
    try { names = await this.deps.listSiblings(); } catch { /* brak listy = bez rotacji */ }
    let name = BACKUP_PREFIX + stamp(this.now());
    for (let i = 2; names.includes(name); i++) name = `${BACKUP_PREFIX}${stamp(this.now())}-${i}`;
    await this.deps.writeSibling(name, content);
    this.deps.log(`[mc settings] a save would drop ${dropped.length} of ${before} settings keys (${dropped.join(", ")}); copy kept as ${name}`);
    const ours = [...names.filter((n) => BACKUP_RE.test(n)), name].sort();
    for (const old of ours.slice(0, Math.max(0, ours.length - BACKUPS_KEPT))) {
      try { await this.deps.removeSibling(old); } catch { /* zostaje */ }
    }
  }
}

/** Minimalny kształt wtyczki Obsidiana potrzebny magazynowi. */
export interface ObsidianPluginLike {
  loadData(): Promise<any>;
  saveData(data: any): Promise<void>;
  manifest: { dir?: string };
  app: { vault: { adapter: {
    exists(path: string): Promise<boolean>;
    read(path: string): Promise<string>;
    write(path: string, data: string): Promise<void>;
    remove(path: string): Promise<void>;
    list(path: string): Promise<{ files: string[]; folders: string[] }>;
  } } };
}

/** Magazyn nad prawdziwą wtyczką: loadData/saveData Obsidiana + adapter vaulta dla surowego pliku i kopii. */
export function settingsStoreForPlugin(plugin: ObsidianPluginLike, notify: (message: string) => void): SettingsStore {
  const adapter = plugin.app.vault.adapter;
  const dir = plugin.manifest.dir ?? "";
  const at = (name: string) => (dir ? `${dir}/${name}` : name);
  return new SettingsStore({
    load: () => plugin.loadData(),
    save: (data) => plugin.saveData(data),
    readRaw: async () => ((await adapter.exists(at("data.json"))) ? adapter.read(at("data.json")) : null),
    writeSibling: (name, content) => adapter.write(at(name), content),
    listSiblings: async () => (await adapter.list(dir)).files.map((f) => f.slice(f.lastIndexOf("/") + 1)),
    removeSibling: (name) => adapter.remove(at(name)),
    notify,
    log: (message) => console.warn(message),
  });
}
