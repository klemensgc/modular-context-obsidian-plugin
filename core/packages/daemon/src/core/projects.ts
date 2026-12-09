/** Rejestr projektów zadań `POST /api/tasks` (spec D1 v2 §5.9, D1-18, D1-37; K0-24, K0-24a, K0-28).
 *
 *  `projects.json` (0600, `version: 1`): `{version, projects: [{id, label, cwd, addedAt, lastUsedAt, mode}]}`.
 *  `cwd` + polecenie = wykonanie kodu przez agenta, więc rejestr jest granicą bezpieczeństwa: projekt
 *  trafia tu wyłącznie przez `POST /api/projects/add` (peer guard fail-closed, WP1-D7) po
 *  `validateProjectDir` — tej samej funkcji używają rutyny (spec D2 §3.7 pkt 5), bez własnej listy.
 *
 *  Walidacja (kolejność, pierwszy błąd wygrywa; `reason` jak w `400 bad-path`): napis absolutny bez
 *  znaków sterujących (`not-absolute`) i ≤1024 znaków (`too-long`) → `realpath` → katalog (`not-dir`,
 *  także brak) → wewnątrz `realpath($HOME)` (`outside-home`) i różny od niego (`home-root`) → poza
 *  `~/Library`, `~/.claude`, `~/.modular-context`, `~/.Trash`, `~/.ssh` (K0-24 + K0-24a; `sensitive`).
 *  Katalog wrażliwy liczy się dwa razy: jako `realpath($HOME)/<nazwa>` i jako `realpath` dowiązania
 *  `~/<nazwa>` (np. `~/.claude → ~/dotfiles/claude`); odrzucony jest projekt wewnątrz takiego katalogu
 *  i projekt, który go zawiera. Projekt demo `~/moduleONE/pierwsze-zadanie/` przechodzi bez wyjątku.
 *
 *  `id = "p_" + sha1(realpath).slice(0, 8)` (`projectIdFor`, wspólne z rutynami: korzenie spoza rejestru
 *  dostają ten sam identyfikator). Etykieta = nazwa katalogu, przy kolizji kolejne segmenty rodzica
 *  (`rodzic/nazwa`). `idOf(path)` = najdłuższy zarejestrowany prefiks na granicy segmentu (K0-24).
 *
 *  Zaufanie Claude Code (D1-37) — tylko odczyt: `projects[<p>].hasTrustDialogAccepted === true` w
 *  `$CLAUDE_CONFIG_DIR/.claude.json` albo `~/.claude.json` (≤16 MB, asynchronicznie, treść nigdy nie
 *  trafia do logu), pamięć 60 s, błąd → `null`. H-D1-27 (kod CLI 2.1.310, dziennik WP1-D2): zaufanie
 *  dziedziczy się po przodkach — w repozytorium git do jego korzenia włącznie (pierwszy katalog z
 *  `.git`), poza repozytorium dalej w górę; tutaj granicą jest `$HOME` (D1-37). Zapisu zaufania w v1 nie ma.
 *
 *  Plik: odczyt defensywny (uszkodzony → `.bad-<ts>`, zły wpis pomijany), nieznane pola (pliku i wpisów)
 *  zachowane, `version` > 1 → tylko odczyt (zapisy pomijane z logiem). Zapis atomowy (tmp + rename,
 *  0600), w kolejce, od razu po zmianie. Tylko asynchroniczne fs. Logi bez ścieżek i nazw projektów. */
import { createHash, randomBytes } from "node:crypto";
import { mkdir, readFile, realpath as fsRealpath, rename, stat as fsStat, unlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, isAbsolute, join, resolve as resolvePath } from "node:path";
import { PROJECT_ID_RE } from "@mc/shared/src/dock/text-rules";
import { errorClass, type LogFields } from "../logger";

export const PROJECTS_VERSION = 1;
/** Długość ścieżki w `POST /api/projects/add` (spec D1 §5.9), w punktach kodowych. */
export const PROJECT_PATH_MAX = 1024;
/** Katalogi wykluczone, względem `$HOME` (K0-24 + K0-24a, dosłownie). */
export const PROJECT_SENSITIVE_DIRS = ["Library", ".claude", ".modular-context", ".Trash", ".ssh"] as const;
/** Pamięć stanu zaufania (spec D1 §5.9). */
export const PROJECT_TRUST_CACHE_MS = 60_000;
/** Górna granica `~/.claude.json` czytanego dla zaufania (spec D1 §5.9). */
export const CLAUDE_JSON_MAX_BYTES = 16 * 1024 * 1024;
/** Liczba podpowiedzi folderów (spec D1 §5.9: najnowsze 8). */
export const PROJECT_SUGGESTIONS_MAX = 8;
/** Ile kandydatów na podpowiedzi sprawdzać najwyżej (każdy to `realpath` + `stat`). */
const SUGGESTION_CANDIDATES_MAX = 64;

/** Tryb uprawnień zadania pamiętany per projekt (spec D1-19). */
export const PROJECT_MODES = ["default", "acceptEdits", "plan"] as const;
export type ProjectMode = (typeof PROJECT_MODES)[number];
const isMode = (v: unknown): v is ProjectMode => (PROJECT_MODES as readonly unknown[]).includes(v);

/** Powód `400 {error:"bad-path", reason}` (spec D1 §7.3). `not-absolute` obejmuje też znaki sterujące. */
export type ProjectPathReason = "not-absolute" | "too-long" | "not-dir" | "outside-home" | "home-root" | "sensitive";
export const PROJECT_PATH_REASONS: readonly ProjectPathReason[] = ["not-absolute", "too-long", "not-dir", "outside-home", "home-root", "sensitive"];

export type ProjectDirCheck = { ok: true; path: string } | { ok: false; reason: ProjectPathReason };

export interface ValidateProjectDirOptions {
  /** `$HOME` (domyślnie `process.env.HOME`, potem `os.homedir()`; w demonie `paths.home`). */
  home?: string;
  /** Dodatkowe katalogi wykluczone tą samą regułą (np. `paths.dir` przy `MC_DOCK_DIR`). */
  exclude?: readonly string[];
  /** Tylko testy. */
  realpath?: (path: string) => Promise<string>;
  stat?: (path: string) => Promise<{ isDirectory(): boolean }>;
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const CONTROL = /\p{Cc}/u;

/** Identyfikator projektu z `realpath` katalogu (spec D1 §5.9; wspólny z rutynami, spec D2 §3.7 pkt 6). */
export function projectIdFor(realpath: string): string {
  return "p_" + createHash("sha1").update(realpath).digest("hex").slice(0, 8);
}

/** `p` równe `root` albo leży w nim (granica segmentu). */
export function isWithin(p: string, root: string): boolean {
  return p === root || p.startsWith(root.endsWith("/") ? root : root + "/");
}

function defaultHome(home?: string): string {
  return home ?? process.env.HOME ?? homedir();
}

/** Walidacja katalogu projektu K0-24/K0-24a (kolejność w nagłówku). Wynik `path` = `realpath`. Nie rzuca. */
export async function validateProjectDir(cwd: unknown, opts: ValidateProjectDirOptions = {}): Promise<ProjectDirCheck> {
  if (typeof cwd !== "string" || !cwd) return { ok: false, reason: "not-absolute" };
  if ([...cwd].length > PROJECT_PATH_MAX) return { ok: false, reason: "too-long" };
  if (CONTROL.test(cwd) || !isAbsolute(cwd)) return { ok: false, reason: "not-absolute" };
  const real = opts.realpath ?? fsRealpath;
  const statOf = opts.stat ?? fsStat;
  let p: string;
  try {
    p = await real(cwd);
    if (!(await statOf(p)).isDirectory()) return { ok: false, reason: "not-dir" };
  } catch {
    return { ok: false, reason: "not-dir" };
  }
  const home = defaultHome(opts.home);
  const realHome = await real(home).catch(() => resolvePath(home));
  if (p === realHome) return { ok: false, reason: "home-root" };
  if (!isWithin(p, realHome)) return { ok: false, reason: "outside-home" };
  for (const root of await excludedRoots(home, realHome, opts.exclude ?? [], real)) {
    if (isWithin(p, root) || isWithin(root, p)) return { ok: false, reason: "sensitive" };
  }
  return { ok: true, path: p };
}

/** Katalogi wykluczone: postać leksykalna pod `realpath($HOME)` i `realpath` (gdy istnieje). */
async function excludedRoots(home: string, realHome: string, extra: readonly string[], real: (p: string) => Promise<string>): Promise<string[]> {
  const out = new Set<string>();
  const add = async (lexical: string, viaHome: string | null) => {
    out.add(resolvePath(lexical));
    for (const c of viaHome ? [viaHome, lexical] : [lexical]) {
      try { out.add(await real(c)); } catch {}
    }
  };
  for (const name of PROJECT_SENSITIVE_DIRS) await add(join(realHome, name), join(home, name));
  for (const e of extra) if (typeof e === "string" && isAbsolute(e)) await add(e, null);
  return [...out];
}

/** Etykiety bez kolizji: nazwa katalogu, przy kolizji kolejne segmenty rodzica (spec D1 §5.9). */
export function projectLabels(paths: readonly string[]): Map<string, string> {
  const segs = new Map<string, string[]>();
  for (const p of paths) segs.set(p, p.split("/").filter(Boolean));
  const depth = new Map<string, number>();
  for (const p of paths) depth.set(p, 1);
  const labelOf = (p: string) => {
    const s = segs.get(p)!;
    const d = Math.min(depth.get(p)!, Math.max(1, s.length));
    return s.length ? s.slice(-d).join("/") : p;
  };
  for (let round = 0; round < 64; round++) {
    const groups = new Map<string, string[]>();
    for (const p of paths) {
      const l = labelOf(p);
      groups.set(l, [...(groups.get(l) ?? []), p]);
    }
    let grew = false;
    for (const group of groups.values()) {
      if (group.length < 2) continue;
      for (const p of group) {
        if (depth.get(p)! < segs.get(p)!.length) { depth.set(p, depth.get(p)! + 1); grew = true; }
      }
    }
    if (!grew) break;
  }
  return new Map(paths.map((p) => [p, labelOf(p)]));
}

// ── zaufanie Claude Code (tylko odczyt) ─────────────────────────────────────────────────────────

export interface ClaudeTrustOptions {
  home: string;
  /** `CLAUDE_CONFIG_DIR` (z powłoki logowania albo env demona); pusty/względny → `$HOME`. */
  configDir?: string | null;
  readFile?: (path: string) => Promise<Buffer>;
  stat?: (path: string) => Promise<{ size: number; isFile(): boolean }>;
  /** Czy katalog jest korzeniem repozytorium (`<dir>/.git` istnieje). */
  isGitRoot?: (dir: string) => Promise<boolean>;
  /** Tylko testy: `realpath` dla granicy `$HOME`. */
  realpath?: (path: string) => Promise<string>;
}

/** Plik globalnej konfiguracji Claude Code (kod CLI 2.1.310: `join(CLAUDE_CONFIG_DIR || homedir(), ".claude.json")`). */
export function claudeJsonPath(home: string, configDir?: string | null): string {
  return join(configDir && isAbsolute(configDir) ? configDir : home, ".claude.json");
}

async function hasGitEntry(dir: string): Promise<boolean> {
  try { await fsStat(join(dir, ".git")); return true; } catch { return false; }
}

/** Zaufanie dla katalogów (`realpath`): `true`, gdy on albo przodek (do korzenia git włącznie, najdalej
 *  `$HOME`) ma `hasTrustDialogAccepted === true`; `false`, gdy nie; `null`, gdy pliku nie da się
 *  przeczytać (brak, za duży, uszkodzony). Nie rzuca, nie loguje treści. */
export async function readClaudeTrust(dirs: readonly string[], opts: ClaudeTrustOptions): Promise<Map<string, boolean | null>> {
  const out = new Map<string, boolean | null>();
  const unknown = () => { for (const d of dirs) out.set(d, null); return out; };
  const file = claudeJsonPath(opts.home, opts.configDir);
  let projects: Obj;
  try {
    const st = await (opts.stat ?? fsStat)(file);
    if (!st.isFile() || st.size > CLAUDE_JSON_MAX_BYTES) return unknown();
    const buf = await (opts.readFile ?? ((p: string) => readFile(p)))(file);
    if (buf.length > CLAUDE_JSON_MAX_BYTES) return unknown();
    const parsed: unknown = JSON.parse(buf.toString("utf8"));
    if (!isObj(parsed)) return unknown();
    projects = isObj(parsed.projects) ? parsed.projects : {};
  } catch {
    return unknown();
  }
  const accepted = (p: string) => {
    const e = Object.prototype.hasOwnProperty.call(projects, p) ? projects[p] : undefined;
    return isObj(e) && e.hasTrustDialogAccepted === true;
  };
  const gitRoot = opts.isGitRoot ?? hasGitEntry;
  // Katalogi są po `realpath`, więc granica też (`/var/…` vs `/private/var/…`).
  const home = await (opts.realpath ?? fsRealpath)(opts.home).catch(() => resolvePath(opts.home));
  for (const dir of dirs) {
    let a = dir;
    let trusted = false;
    for (let i = 0; i < 256; i++) {
      if (accepted(a)) { trusted = true; break; }
      if (a === home || !isWithin(a, home) || (await gitRoot(a))) break;
      const up = dirname(a);
      if (up === a) break;
      a = up;
    }
    out.set(dir, trusted);
  }
  return out;
}

// ── rejestr ──────────────────────────────────────────────────────────────────────────────────────

export interface ProjectRec {
  id: string;
  label: string;
  /** `realpath` katalogu z chwili dodania. */
  cwd: string;
  addedAt: number;
  lastUsedAt: number;
  mode: ProjectMode;
  [key: string]: unknown;
}

/** Projekt dla rutyn i zadań (spec D1 §5.1: `projects.resolve(id)`). */
export interface ProjectRef {
  id: string;
  cwd: string;
  label: string;
  /** Z pamięci zaufania (`null` = nieznane albo jeszcze niesprawdzone). */
  trusted: boolean | null;
  mode: ProjectMode;
  lastUsedAt: number;
}

/** Wiersz `GET /api/projects` (spec D1 §7.3). */
export interface ProjectView { id: string; label: string; cwd: string; lastUsedAt: number; mode: ProjectMode; trusted: boolean | null }
export interface ProjectSuggestion { cwd: string; label: string; lastSeenAt: number | null }

export type ProjectAddResult =
  | { ok: true; existed: boolean; project: ProjectRec }
  | { ok: false; reason: ProjectPathReason };

export type ProjectVerify =
  | { ok: true; project: ProjectRef }
  | { ok: false; error: "unknown-project" | "project-missing" };

export interface ProjectRegistryOptions {
  home?: string;
  /** Dodatkowe katalogi wykluczone (`paths.dir`, gdy leży w `$HOME`). */
  exclude?: readonly string[];
  /** `CLAUDE_CONFIG_DIR` dla odczytu zaufania (domyślnie `process.env.CLAUDE_CONFIG_DIR`). */
  claudeConfigDir?: () => string | null | undefined | Promise<string | null | undefined>;
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy. */
  realpath?: (path: string) => Promise<string>;
  trust?: Omit<ClaudeTrustOptions, "home" | "configDir">;
}

function parseRec(v: unknown): ProjectRec | null {
  if (!isObj(v)) return null;
  if (typeof v.id !== "string" || !PROJECT_ID_RE.test(v.id)) return null;
  if (typeof v.cwd !== "string" || !isAbsolute(v.cwd) || CONTROL.test(v.cwd)) return null;
  const num = (x: unknown, d: number) => (typeof x === "number" && Number.isFinite(x) && x >= 0 ? x : d);
  const addedAt = num(v.addedAt, 0);
  return {
    ...v,
    id: v.id,
    cwd: v.cwd,
    label: typeof v.label === "string" ? v.label : basename(v.cwd),
    addedAt,
    lastUsedAt: num(v.lastUsedAt, addedAt),
    mode: isMode(v.mode) ? v.mode : "default",
  };
}

const byRecent = (a: ProjectRec, b: ProjectRec) => b.lastUsedAt - a.lastUsedAt || (a.label < b.label ? -1 : a.label > b.label ? 1 : 0);

/** Zapis magazynu na dysk się nie udał albo plik jest nieczytelny (zmiana cofnięta w pamięci). */
export class StoreSaveError extends Error {
  constructor(readonly store: string, readonly code: string) { super(`${store}: ${code}`); }
}

export class ProjectRegistry {
  private recs: ProjectRec[] = [];
  /** Nieznane klucze najwyższego poziomu pliku (nowsza wersja). */
  private extra: Obj = {};
  private newerVersion: number | null = null;
  /** Kod błędu odczytu pliku, który istnieje, ale nie da się go przeczytać: zapis zablokowany. */
  private unreadable: string | null = null;
  private readOnlyLogged = false;
  private queue: Promise<unknown> = Promise.resolve();
  private trustCache: { at: number; map: Map<string, boolean | null> } | null = null;
  private revision = 0;
  readonly home: string;
  private readonly now: () => number;
  private readonly log: NonNullable<ProjectRegistryOptions["log"]>;

  constructor(readonly file: string, private readonly opts: ProjectRegistryOptions = {}) {
    this.home = defaultHome(opts.home);
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
  }

  /** Zmienia się przy każdej zmianie listy (`GET /api/projects` → `rev`). */
  get rev(): number { return this.revision; }
  /** Plik z `version` > 1 (nowsza aplikacja): zmiany tylko w pamięci. */
  get readOnly(): boolean { return this.newerVersion !== null; }
  /** Plik istnieje, ale nie dało się go przeczytać: zmiany odrzucane, plik nietknięty. */
  get unreadableCode(): string | null { return this.unreadable; }

  /** Odczyt z dysku. Brak pliku = pusto; uszkodzony = `.bad-<ts>` i pusto. Nie rzuca. */
  async load(): Promise<void> {
    this.recs = [];
    this.extra = {};
    this.newerVersion = null;
    this.unreadable = null;
    this.readOnlyLogged = false;
    this.trustCache = null;
    let text: string;
    try {
      text = await readFile(this.file, "utf8");
    } catch (e) {
      // Brak pliku = pusto. Inny błąd: pusta lista w pamięci, ale zapis zablokowany, żeby nie nadpisać pliku.
      if (errorClass(e) !== "ENOENT") {
        this.unreadable = errorClass(e);
        this.log("projects.read-error", { code: this.unreadable });
      }
      this.revision++;
      return;
    }
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
      if (!isObj(parsed) || (parsed.projects !== undefined && !Array.isArray(parsed.projects))) throw new Error("shape");
    } catch {
      await rename(this.file, `${this.file}.bad-${this.now()}`).catch(() => undefined);
      this.log("projects.corrupt");
      this.revision++;
      return;
    }
    const v = parsed.version;
    if (typeof v === "number" && Number.isInteger(v) && v > PROJECTS_VERSION) {
      this.newerVersion = v;
      this.log("projects.newer-version", { version: v });
    }
    const seen = new Set<string>();
    let invalid = 0;
    for (const raw of (parsed.projects as unknown[] | undefined) ?? []) {
      const rec = parseRec(raw);
      if (!rec || seen.has(rec.id)) { invalid++; continue; }
      seen.add(rec.id);
      this.recs.push(rec);
    }
    if (invalid) this.log("projects.invalid-entries", { count: invalid });
    for (const [k, val] of Object.entries(parsed)) if (k !== "version" && k !== "projects") this.extra[k] = val;
    this.revision++;
  }

  /** Walidacja K0-24 z opcjami tego rejestru (`home`, `exclude`). */
  validate(cwd: unknown, extraExclude: readonly string[] = []): Promise<ProjectDirCheck> {
    return validateProjectDir(cwd, { home: this.home, exclude: [...(this.opts.exclude ?? []), ...extraExclude], realpath: this.opts.realpath });
  }

  /** Projekty, ostatnio używane pierwsze. */
  list(): ProjectRec[] {
    return [...this.recs].sort(byRecent).map((r) => ({ ...r }));
  }

  /** `{id, cwd, label, trusted, mode, lastUsedAt}` albo `null` (spec D1 §5.1). */
  resolve(id: unknown): ProjectRef | null {
    const r = typeof id === "string" ? this.recs.find((x) => x.id === id) : undefined;
    if (!r) return null;
    return { id: r.id, cwd: r.cwd, label: r.label, trusted: this.trustCache?.map.get(r.cwd) ?? null, mode: r.mode, lastUsedAt: r.lastUsedAt };
  }

  labelOf(id: unknown): string | null {
    return this.resolve(id)?.label ?? null;
  }

  /** Projekt o najdłuższym zarejestrowanym prefiksie `path` (granica segmentu, K0-24); `path` po `realpath`. */
  idOf(path: unknown): string | null {
    if (typeof path !== "string" || !isAbsolute(path)) return null;
    const p = path.length > 1 ? path.replace(/\/+$/, "") : path;
    let best: ProjectRec | null = null;
    for (const r of this.recs) if (isWithin(p, r.cwd) && (!best || r.cwd.length > best.cwd.length)) best = r;
    return best?.id ?? null;
  }

  /** `POST /api/projects/add {cwd}`: walidacja → istniejący (200 `existed:true`) albo nowy wpis. */
  async add(cwd: unknown): Promise<ProjectAddResult> {
    const check = await this.validate(cwd);
    if (!check.ok) return check;
    const id = projectIdFor(check.path);
    const existing = this.recs.find((r) => r.id === id);
    if (existing) return { ok: true, existed: true, project: { ...existing } };
    const at = this.now();
    const rec: ProjectRec = { id, label: basename(check.path), cwd: check.path, addedAt: at, lastUsedAt: at, mode: "default" };
    return this.change<ProjectAddResult>("add", () => {
      const found = this.recs.find((r) => r.id === id);
      if (found) return { value: { ok: true, existed: true, project: { ...found } }, write: false };
      this.recs.push(rec);
      this.relabel();
      return { value: { ok: true, existed: false, project: { ...this.recs.find((r) => r.id === id)! } }, write: true };
    });
  }

  /** `POST /api/projects/remove {id}`: tylko wpis (katalog zostaje). `false` = nieznany. */
  async remove(id: unknown): Promise<boolean> {
    return this.change("remove", () => {
      const i = typeof id === "string" ? this.recs.findIndex((r) => r.id === id) : -1;
      if (i < 0) return { value: false, write: false };
      this.recs.splice(i, 1);
      this.relabel();
      return { value: true, write: true };
    });
  }

  /** Start zadania w projekcie: `lastUsedAt` i pamiętany tryb (spec D1-19). `false` = nieznany. */
  async touch(id: unknown, mode?: unknown): Promise<boolean> {
    return this.change("touch", () => {
      const r = typeof id === "string" ? this.recs.find((x) => x.id === id) : undefined;
      if (!r) return { value: false, write: false };
      r.lastUsedAt = Math.max(this.now(), r.lastUsedAt);
      if (isMode(mode)) r.mode = mode;
      return { value: true, write: true };
    });
  }

  /** Przed startem zadania (spec D1 §5.2): wpis istnieje, katalog przechodzi walidację i ma ten sam `realpath`. */
  async verify(id: unknown): Promise<ProjectVerify> {
    const ref = this.resolve(id);
    if (!ref) return { ok: false, error: "unknown-project" };
    const check = await this.validate(ref.cwd);
    if (!check.ok || check.path !== ref.cwd) return { ok: false, error: "project-missing" };
    return { ok: true, project: ref };
  }

  /** Zaufanie wszystkich projektów (pamięć 60 s, `force` = nowy odczyt). */
  async trust(opts: { force?: boolean } = {}): Promise<Map<string, boolean | null>> {
    const dirs = this.recs.map((r) => r.cwd);
    const c = this.trustCache;
    if (!opts.force && c && this.now() - c.at < PROJECT_TRUST_CACHE_MS && dirs.every((d) => c.map.has(d))) return c.map;
    let configDir: string | null | undefined;
    try {
      configDir = await (this.opts.claudeConfigDir ?? (() => process.env.CLAUDE_CONFIG_DIR))();
    } catch {
      configDir = null;
    }
    const map = await readClaudeTrust(dirs, { realpath: this.opts.realpath, ...this.opts.trust, home: this.home, configDir: configDir ?? null });
    this.trustCache = { at: this.now(), map };
    return map;
  }

  /** `GET /api/projects` (bez podpowiedzi): `rev` i wiersze z `trusted`. */
  async view(): Promise<{ rev: number; projects: ProjectView[] }> {
    const trust = await this.trust();
    const projects = this.list().map((r) => ({ id: r.id, label: r.label, cwd: r.cwd, lastUsedAt: r.lastUsedAt, mode: r.mode, trusted: trust.get(r.cwd) ?? null }));
    return { rev: this.revision, projects };
  }

  /** Podpowiedzi folderów (spec D1 §5.9): `cwd` sesji i feedu po tej samej walidacji, bez projektów
   *  z rejestru (i ich podkatalogów) i bez `exclude` (katalog sędziego, `commander.cwd`), najnowsze 8. */
  async suggest(candidates: Iterable<{ cwd: string; lastSeenAt?: number | null }>, opts: { exclude?: readonly string[] } = {}): Promise<ProjectSuggestion[]> {
    const newest = new Map<string, number | null>();
    for (const c of candidates) {
      if (!c || typeof c.cwd !== "string") continue;
      const at = typeof c.lastSeenAt === "number" && Number.isFinite(c.lastSeenAt) ? c.lastSeenAt : null;
      const prev = newest.get(c.cwd);
      if (prev === undefined || (at ?? -1) > (prev ?? -1)) newest.set(c.cwd, at);
    }
    const ordered = [...newest.entries()].sort((a, b) => (b[1] ?? -1) - (a[1] ?? -1)).slice(0, SUGGESTION_CANDIDATES_MAX);
    const out = new Map<string, number | null>();
    for (const [cwd, at] of ordered) {
      const check = await this.validate(cwd, opts.exclude ?? []);
      // Projekt z rejestru albo jego podkatalog nie jest nową podpowiedzią.
      if (!check.ok || this.idOf(check.path) !== null) continue;
      const prev = out.get(check.path);
      if (prev === undefined || (at ?? -1) > (prev ?? -1)) out.set(check.path, at);
    }
    const paths = [...out.keys()];
    const labels = projectLabels(paths);
    return paths
      .map((p) => ({ cwd: p, label: labels.get(p) ?? basename(p), lastSeenAt: out.get(p) ?? null }))
      .sort((a, b) => (b.lastSeenAt ?? -1) - (a.lastSeenAt ?? -1))
      .slice(0, PROJECT_SUGGESTIONS_MAX);
  }

  /** Czeka na zapisy w kolejce. */
  async flush(): Promise<void> {
    await this.queue;
  }

  private relabel(): void {
    const labels = projectLabels(this.recs.map((r) => r.cwd));
    for (const r of this.recs) r.label = labels.get(r.cwd) ?? basename(r.cwd);
  }

  /** Zmiana i jej zapis w jednej kolejce: zmiana startuje po poprzednich zapisach, a gdy jej zapis się nie
   *  uda (albo plik jest nieczytelny), pamięć wraca do stanu sprzed niej i wywołujący dostaje StoreSaveError. */
  private change<T>(op: string, mutate: () => { value: T; write: boolean }): Promise<T> {
    const run = async (): Promise<T> => {
      const before = this.recs.map((r) => ({ ...r }));
      const r = mutate();
      if (!r.write) return r.value;
      this.revision++;
      if (this.newerVersion !== null) {
        if (!this.readOnlyLogged) { this.readOnlyLogged = true; this.log("projects.read-only", { version: this.newerVersion }); }
        return r.value;
      }
      let failure: string | null = this.unreadable ? "unreadable" : null;
      if (!failure) {
        const snapshot = JSON.stringify({ ...this.extra, version: PROJECTS_VERSION, projects: this.recs }, null, 2) + "\n";
        try { await writeAtomic(this.file, snapshot); }
        catch (e) { failure = errorClass(e); }
      }
      if (failure) {
        this.recs = before;
        this.revision++;
        this.log("projects.write-error", { op, code: failure });
        throw new StoreSaveError("projects", failure);
      }
      return r.value;
    };
    const p = this.queue.then(run, run);
    this.queue = p.catch(() => undefined);
    return p;
  }
}

async function writeAtomic(path: string, data: string): Promise<void> {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = `${path}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`;
  try {
    await writeFile(tmp, data, { encoding: "utf8", mode: 0o600 });
    await rename(tmp, path);
  } catch (error) {
    await unlink(tmp).catch(() => undefined);
    throw error;
  }
}
