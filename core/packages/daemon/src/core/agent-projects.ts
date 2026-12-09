/** Projekty agentów (WP-NOC K.1, K.2, K.8; K0-60, K0-61): grupy agentów ze wspólnym folderem startowym,
 *  wyliczane przez demona — jedyne źródło prawdy dla tablicy i pluginu (wzorzec Herdr „space”).
 *
 *  Projekt wiersza (pierwszy pasujący krok wygrywa):
 *   0. przypisanie ręczne po `sessionId` (`agent-projects.json`), o ile projekt istnieje;
 *   1. znacznik hosta `fact.projectId` (terminal uruchomiony w projekcie) — gdy wiersz ma `sessionId`
 *      i nie ma przypisania, zapisujemy je, żeby przetrwało zamknięcie terminala;
 *   1a. (WP-FOLLOW-CUSTOMIZE §4) `realpath(cwd)` leży w folderze grupy własnej (`paths`) → ta grupa; przy kilku
 *      trafieniach najdłuższy prefiks, potem starsza grupa. Grupa bez `paths` (sprzed 16.11) niczego nie łapie;
 *   2. `realpath(cwd)`; porażka, `validateProjectDir`, kropkowy katalog pod `$HOME` (szum innych aplikacji),
 *      katalog sędziego albo komendanta → `null` („Other”);
 *   3. `ProjectRegistry.idOf` (najdłuższy zarejestrowany prefiks, K0-24);
 *   4. git: w górę do `$HOME` (bez niego) szukamy `.git`: katalog → korzeń = folder; plik `gitdir: X` →
 *      `X/commondir` istnieje ? `dirname(resolve(X, commondir))` : folder z plikiem (worktree → repo główne);
 *   5. `$HOME/Desktop/<X>/…` → `$HOME/Desktop/<X>` (foldery na Pulpicie, reguła ogólna, bez nazw w kodzie);
 *   6. sam folder.
 *  Korzeń kroku 3–6 niespełniający `validateProjectDir` przechodzi do następnego kroku. Tylko asynchroniczne
 *  fs (bez procesu `git`), pamięć 5 min (gałąź i walidacja 10 s). Pudło w pamięci uruchamia rozwiązanie w tle
 *  i do tego czasu wiersz ma `project: null` (≤ 1 odczyt po starcie).
 *
 *  Plik `<MC_DOCK_DIR>/agent-projects.json` (0600, `version: 1`, zapis atomowy w kolejce jak `projects.ts`,
 *  uszkodzony → `.bad-<ts>`, nieznane pola zachowane): `{version, names, groups, assign}`; najwyżej 2000
 *  przypisań (najstarsze wypadają) i 32 grupy. Przypięte foldery żyją w `projects.json` (bez zmiany formatu).
 *
 *  Czyste funkcje (stan wiersza, budowa `ProjectRow[]`) są oddzielone od I/O. Logi bez ścieżek i nazw. */
import { randomBytes } from "node:crypto";
import { lstat as fsLstat, mkdir, readFile as fsReadFile, realpath as fsRealpath, rename, unlink, writeFile } from "node:fs/promises";
import { basename, dirname, isAbsolute, join, resolve as resolvePath } from "node:path";
import {
  ANY_PROJECT_ID_RE, GROUP_ID_RE, PROJECT_GROUP_PATHS_MAX, PROJECT_GROUPS_MAX, PROJECT_STATE_RANK, PROJECTS_LIST_MAX, normalizeProjectName,
  type AgentProjectRef, type ProjectKind, type ProjectRow, type ProjectState,
} from "@mc/shared";
import {
  StoreSaveError, isWithin, projectIdFor, projectLabels, validateProjectDir,
  type ProjectDirCheck, type ProjectMode, type ProjectPathReason, type ProjectRegistry,
} from "./projects";
import type { DockAgent } from "./dock-server";
import { errorClass, type LogFields } from "../logger";

export const AGENT_PROJECTS_VERSION = 1;
export const AGENT_ASSIGN_MAX = 2000;
export const PROJECT_CACHE_MS = 5 * 60_000;
export const PROJECT_BRANCH_CACHE_MS = 10_000;
/** Zamknięte wiersze z ostatniej doby utrzymują swój projekt na liście (K.1). */
export const PROJECT_CLOSED_WINDOW_MS = 24 * 3600_000;
const CACHE_MAX = 1024;
/** Po nieudanym zapisie przypisania w tle ponawiane najwcześniej po tylu ms. */
const WRITE_RETRY_AFTER_MS = 60_000;
const SID_RE = /^[\w-]{1,128}$/;
const CONTROL = /\p{Cc}/u;

/** Błąd operacji projektów: status HTTP i ciało `{ok:false, error, …}` (K.4, K.5). */
export class ProjectError extends Error {
  constructor(public readonly status: number, public readonly body: { error: string; [k: string]: unknown }) { super(body.error); }
}

/** Nieudany zapis rejestru folderów → ta sama odpowiedź co nieudany zapis grup (503 `save-failed`). */
function rethrowSave(e: unknown): never {
  if (e instanceof StoreSaveError) throw new ProjectError(503, { error: "save-failed" });
  throw e;
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);

// ── Czyste funkcje ────────────────────────────────────────────────────────────

/** Stan wiersza w rollupie projektu; null = wiersz się nie liczy (zamknięty albo pusty). `stuck` = ta sama
 *  reguła co `counts()` strony (werdykt „stuck” albo detail.kind stuck/error); `terminal` liczy się jak idle. */
export function rowProjectState(a: Pick<DockAgent, "group" | "verdict" | "detail" | "empty" | "closed">): Exclude<ProjectState, "empty"> | null {
  if (a.closed || a.empty) return null;
  if (a.group === "needs") return "needs";
  if (a.verdict === "stuck" || a.detail?.kind === "stuck" || a.detail?.kind === "error") return "stuck";
  if (a.group === "working") return "working";
  if (a.group === "done") return "done";
  return "idle";
}

/** Kandydat na wiersz `projects[]` (wszystko, czego budowa potrzebuje poza wierszami agentów). */
export interface ProjectCandidate {
  id: string;
  kind: ProjectKind;
  cwd: string;
  /** Zmiana nazwy (`names`) albo nazwa grupy. */
  name: string | null;
  pinned: boolean;
  branch: string | null;
  canSpawn: boolean;
  registry: { lastUsedAt: number; mode: ProjectMode; trusted: boolean | null } | null;
  /** Grupa własna: foldery (WP-FOLLOW-CUSTOMIZE §4). */
  paths?: string[];
}

/** Wiersz agenta po przypisaniu projektu (wejście budowy). */
export interface ProjectMember { projectId: string | null; row: Pick<DockAgent, "group" | "verdict" | "detail" | "empty" | "closed" | "lastActive"> }

/** Etykiety: `name` albo `projectLabels()` liczone na korzeniach projektów bez nazwy (kolizje → `rodzic/nazwa`). */
export function projectLabelMap(cands: Iterable<ProjectCandidate>): Map<string, string> {
  const list = [...cands];
  const auto = projectLabels([...new Set(list.filter((c) => !c.name).map((c) => c.cwd))]);
  return new Map(list.map((c) => [c.id, c.name ?? auto.get(c.cwd) ?? basename(c.cwd)]));
}

/** Budowa `projects[]` (K.1): członkostwo = projekty otwartych wierszy ∪ przypięte ∪ grupy ∪ projekty
 *  zamkniętych z `lastActive` w ostatniej dobie; kolejność ranga stanu → lastActive malejąco → etykieta;
 *  najwyżej `limit`. Liczniki rozłączne (wiersz w jednym kubełku: needs, stuck, working, done albo idle). */
export function buildProjectRows(cands: Map<string, ProjectCandidate>, members: ProjectMember[], now: number,
  labels: Map<string, string> = projectLabelMap(cands.values()), limit = PROJECTS_LIST_MAX): ProjectRow[] {
  const acc = new Map<string, { counts: ProjectRow["counts"]; lastActive: number | null; member: boolean }>();
  const slot = (id: string) => {
    let a = acc.get(id);
    if (!a) acc.set(id, a = { counts: { needs: 0, stuck: 0, working: 0, done: 0, idle: 0, open: 0 }, lastActive: null, member: false });
    return a;
  };
  for (const m of members) {
    if (!m.projectId || !cands.has(m.projectId)) continue;
    const a = slot(m.projectId);
    const la = typeof m.row.lastActive === "number" ? m.row.lastActive : null;
    if (la !== null && (a.lastActive === null || la > a.lastActive)) a.lastActive = la;
    const st = rowProjectState(m.row);
    if (st) { a.counts[st]++; a.counts.open++; a.member = true; }
    else if (m.row.closed && la !== null && now - la <= PROJECT_CLOSED_WINDOW_MS) a.member = true;
  }
  const out: ProjectRow[] = [];
  for (const c of cands.values()) {
    const a = acc.get(c.id);
    if (!c.pinned && !a?.member) continue;
    const counts = a?.counts ?? { needs: 0, stuck: 0, working: 0, done: 0, idle: 0, open: 0 };
    const state: ProjectState = counts.needs ? "needs" : counts.stuck ? "stuck" : counts.working ? "working"
      : counts.done ? "done" : counts.idle ? "idle" : "empty";
    const lastActive = a?.lastActive ?? null;
    out.push({
      id: c.id, label: labels.get(c.id) ?? basename(c.cwd), name: c.name, kind: c.kind, cwd: c.cwd, branch: c.branch,
      pinned: c.pinned, state, counts, lastActive, canSpawn: c.canSpawn,
      lastUsedAt: c.registry ? c.registry.lastUsedAt : lastActive ?? 0,
      mode: c.registry?.mode ?? "default",
      trusted: c.registry?.trusted ?? null,
      ...(c.paths?.length ? { paths: [...c.paths] } : {}),
    });
  }
  out.sort((x, y) => PROJECT_STATE_RANK[x.state] - PROJECT_STATE_RANK[y.state]
    || (y.lastActive ?? -1) - (x.lastActive ?? -1)
    || (x.label < y.label ? -1 : x.label > y.label ? 1 : 0));
  return out.slice(0, limit);
}

/** Gałąź z zawartości HEAD: `ref: refs/heads/<b>` → `<b>`, inny ref → bez `refs/`, sha → `@` + 7 znaków. */
export function branchFromHead(text: string | null): string | null {
  if (text === null) return null;
  const t = text.trim();
  const ref = /^ref:\s*(\S+)$/.exec(t);
  if (ref) {
    const r = ref[1];
    const name = r.startsWith("refs/heads/") ? r.slice("refs/heads/".length) : r.replace(/^refs\//, "");
    return name && !CONTROL.test(name) ? name.slice(0, 200) : null;
  }
  return /^[0-9a-f]{40}([0-9a-f]{24})?$/.test(t) ? "@" + t.slice(0, 7) : null;
}

// ── Resolver (I/O) ────────────────────────────────────────────────────────────

/** Wynik rozwiązania `cwd`: projekt (`id`, korzeń, rodzaj) i gitdir własnego checkoutu (gałąź wiersza). */
export interface ResolvedCwd { id: string; root: string; kind: "repo" | "folder"; checkoutGitDir: string | null;
  /** realpath `cwd` (krok 1a: folder grupy własnej). */
  real?: string }
/** Repozytorium nad katalogiem: korzeń repo głównego (przez `commondir`) i gitdir checkoutu tego katalogu. */
export interface GitInfo { root: string; checkoutGitDir: string | null }

export interface ResolverFs {
  realpath(p: string): Promise<string>;
  lstat(p: string): Promise<{ isDirectory(): boolean; isFile(): boolean }>;
  readFile(p: string): Promise<string>;
}
const defaultFs: ResolverFs = {
  realpath: (p) => fsRealpath(p),
  lstat: (p) => fsLstat(p),
  readFile: (p) => fsReadFile(p, "utf8"),
};

export interface ProjectResolverOptions {
  home: string;
  /** Katalogi wykluczone jak w rejestrze (`paths.dir`). */
  exclude?: readonly string[];
  registry?: () => ProjectRegistry | null | undefined;
  /** Katalog sędziego i `commander.cwd` (czytane przy każdym użyciu). */
  neutral?: () => readonly (string | null | undefined)[];
  now?: () => number;
  fs?: Partial<ResolverFs>;
  cacheMs?: number;
  branchCacheMs?: number;
}

interface Entry<T> { at: number; value: T }

/** Rozwiązywanie `cwd` → projekt z pamięcią podręczną i trybem „peek” (synchronicznie z pamięci; pudło
 *  uruchamia rozwiązanie w tle). Nie rzuca. */
export class ProjectResolver {
  private readonly fs: ResolverFs;
  private readonly now: () => number;
  private readonly cacheMs: number;
  private readonly branchMs: number;
  private cwdCache = new Map<string, Entry<ResolvedCwd | null>>();
  private gitCache = new Map<string, Entry<GitInfo | null>>();
  private headCache = new Map<string, Entry<string | null>>();
  private validCache = new Map<string, Entry<ProjectDirCheck>>();
  private pending = new Map<string, Promise<unknown>>();
  private realHomeP: Promise<string> | null = null;
  /** Projekty `p_` widziane w rozwiązaniach (krok 0–1 przypisań potrzebuje ich korzeni). */
  readonly known = new Map<string, { root: string; kind: "repo" | "folder" }>();

  constructor(private readonly o: ProjectResolverOptions) {
    this.fs = { ...defaultFs, ...(o.fs ?? {}) };
    this.now = o.now ?? Date.now;
    this.cacheMs = o.cacheMs ?? PROJECT_CACHE_MS;
    this.branchMs = o.branchCacheMs ?? PROJECT_BRANCH_CACHE_MS;
  }

  /** Zmiana rejestru (add/remove): krok 3 zmienia wynik — pamięć `cwd` od nowa (git i gałęzie zostają). */
  invalidate(): void { this.cwdCache.clear(); this.validCache.clear(); }

  /** Czeka na wszystkie rozwiązania w tle (testy, trasy po zapisie). */
  async idle(): Promise<void> {
    for (let i = 0; i < 8 && this.pending.size; i++) await Promise.all([...this.pending.values()].map((p) => p.catch(() => undefined)));
  }

  private realHome(): Promise<string> {
    return this.realHomeP ??= this.fs.realpath(this.o.home).catch(() => resolvePath(this.o.home));
  }

  private validate(dir: string): Promise<ProjectDirCheck> {
    return validateProjectDir(dir, { home: this.o.home, exclude: this.o.exclude ?? [], ...(this.o.fs?.realpath ? { realpath: this.fs.realpath } : {}) });
  }

  private neutral(p: string): boolean {
    let list: readonly (string | null | undefined)[] = [];
    try { list = this.o.neutral?.() ?? []; } catch { list = []; }
    return list.some((d) => typeof d === "string" && !!d && (isWithin(p, d) || isWithin(p, d.replace(/\/+$/, ""))));
  }

  private fresh<T>(e: Entry<T> | undefined, ms: number): boolean { return !!e && this.now() - e.at < ms; }

  private put<T>(map: Map<string, Entry<T>>, key: string, value: T): T {
    if (map.size >= CACHE_MAX) map.delete(map.keys().next().value!);
    map.delete(key);
    map.set(key, { at: this.now(), value });
    return value;
  }

  /** Jedno rozwiązanie w locie na klucz. */
  private once<T>(key: string, run: () => Promise<T>): Promise<T> {
    const hit = this.pending.get(key) as Promise<T> | undefined;
    if (hit) return hit;
    const p = run().finally(() => { this.pending.delete(key); });
    this.pending.set(key, p);
    return p;
  }

  /** Projekt `cwd` z pamięci; `undefined` = pudło (rozwiązanie startuje w tle). */
  peek(cwd: string | null | undefined): ResolvedCwd | null | undefined {
    if (typeof cwd !== "string" || !isAbsolute(cwd) || this.neutral(cwd)) return null;
    const e = this.cwdCache.get(cwd);
    if (this.fresh(e, this.cacheMs)) return e!.value;
    void this.resolve(cwd);
    return e?.value;
  }

  async resolve(cwd: string): Promise<ResolvedCwd | null> {
    if (typeof cwd !== "string" || !isAbsolute(cwd) || this.neutral(cwd)) return null;
    const e = this.cwdCache.get(cwd);
    if (this.fresh(e, this.cacheMs)) return e!.value;
    return this.once(`cwd:${cwd}`, async () => {
      let v: ResolvedCwd | null = null;
      try { v = await this.compute(cwd); } catch { v = null; }
      if (v) {
        this.known.set(v.id, { root: v.root, kind: v.kind });
        // Następny odczyt ma mieć gałąź wiersza i git korzenia projektu bez kolejnego pudła.
        void this.branch(v.checkoutGitDir);
        void this.git(v.root);
        void this.valid(v.root);
      }
      return this.put(this.cwdCache, cwd, v);
    });
  }

  private async compute(cwd: string): Promise<ResolvedCwd | null> {
    const check = await this.validate(cwd);
    if (!check.ok) return null;
    const real = check.path;
    if (this.neutral(real)) return null;
    const rh = await this.realHome();
    if (!isWithin(real, rh) || real === rh) return null;
    // Kropkowy katalog pod $HOME (~/.config/one/…, ~/.cache/…): szum aplikacji, nie projekt.
    if (real.slice(rh.length + 1).split("/")[0].startsWith(".")) return null;
    const git = await this.git(real);
    const checkoutGitDir = git?.checkoutGitDir ?? null;
    // 3. rejestr (najdłuższy prefiks)
    const reg = this.o.registry?.();
    const rid = reg?.idOf(real);
    const ref = rid ? reg?.resolve(rid) : null;
    if (ref && (await this.validate(ref.cwd)).ok) {
      const kind = (await this.gitAt(ref.cwd)) ? "repo" : "folder";
      return { id: ref.id, root: ref.cwd, kind, checkoutGitDir, real };
    }
    // 4. git (worktree → repo główne)
    if (git) {
      const ok = await this.validate(git.root);
      if (ok.ok && !this.neutral(ok.path)) return { id: projectIdFor(ok.path), root: ok.path, kind: "repo", checkoutGitDir, real };
    }
    // 5. folder na Pulpicie
    const desk = join(rh, "Desktop");
    if (isWithin(real, desk) && real !== desk) {
      const top = join(desk, real.slice(desk.length + 1).split("/")[0]);
      const ok = await this.validate(top);
      if (ok.ok) return { id: projectIdFor(ok.path), root: ok.path, kind: "folder", checkoutGitDir, real };
    }
    // 6. sam folder
    return { id: projectIdFor(real), root: real, kind: "folder", checkoutGitDir, real };
  }

  /** Czy w katalogu jest wpis `.git` (katalog albo plik). */
  private async gitAt(dir: string): Promise<boolean> {
    try { const st = await this.fs.lstat(join(dir, ".git")); return st.isDirectory() || st.isFile(); } catch { return false; }
  }

  /** Repozytorium nad `real` (w górę do `$HOME`, bez niego). Pamięć jak `cwd`. */
  async git(real: string): Promise<GitInfo | null> {
    const e = this.gitCache.get(real);
    if (this.fresh(e, this.cacheMs)) return e!.value;
    return this.once(`git:${real}`, async () => {
      let v: GitInfo | null = null;
      try { v = await this.findGit(real); } catch { v = null; }
      if (v?.checkoutGitDir) void this.branch(v.checkoutGitDir);
      return this.put(this.gitCache, real, v);
    });
  }

  peekGit(dir: string): GitInfo | null | undefined {
    const e = this.gitCache.get(dir);
    if (this.fresh(e, this.cacheMs)) return e!.value;
    void this.git(dir);
    return e?.value;
  }

  private async findGit(real: string): Promise<GitInfo | null> {
    const rh = await this.realHome();
    let d = real;
    for (let i = 0; i < 128 && d !== rh && isWithin(d, rh); i++) {
      const dotgit = join(d, ".git");
      let st: { isDirectory(): boolean; isFile(): boolean } | null = null;
      try { st = await this.fs.lstat(dotgit); } catch { st = null; }
      if (st?.isDirectory()) return { root: d, checkoutGitDir: dotgit };
      if (st?.isFile()) {
        let text = "";
        try { text = (await this.fs.readFile(dotgit)).slice(0, 4096); } catch { text = ""; }
        const m = /^gitdir:\s*(.+?)\s*$/m.exec(text);
        if (!m || CONTROL.test(m[1])) return { root: d, checkoutGitDir: null };
        const x = resolvePath(d, m[1]);
        let common: string | null = null;
        try { common = (await this.fs.readFile(join(x, "commondir"))).trim(); } catch { common = null; }
        if (common && !CONTROL.test(common)) {
          const main = dirname(resolvePath(x, common));
          const root = await this.fs.realpath(main).catch(() => main);
          return { root, checkoutGitDir: x };
        }
        // Submoduł (gitdir w .git/modules/*) albo checkout bez commondir: własny korzeń.
        return { root: d, checkoutGitDir: x };
      }
      const up = dirname(d);
      if (up === d) break;
      d = up;
    }
    return null;
  }

  /** Gałąź checkoutu z pamięci (10 s); `undefined` = pudło. */
  peekBranch(gitDir: string | null | undefined): string | null | undefined {
    if (!gitDir) return null;
    const e = this.headCache.get(gitDir);
    if (this.fresh(e, this.branchMs)) return e!.value;
    void this.branch(gitDir);
    return e?.value;
  }

  async branch(gitDir: string | null | undefined): Promise<string | null> {
    if (!gitDir) return null;
    const e = this.headCache.get(gitDir);
    if (this.fresh(e, this.branchMs)) return e!.value;
    return this.once(`head:${gitDir}`, async () => {
      let text: string | null = null;
      try { text = (await this.fs.readFile(join(gitDir, "HEAD"))).slice(0, 512); } catch { text = null; }
      return this.put(this.headCache, gitDir, branchFromHead(text));
    });
  }

  /** `validateProjectDir` z pamięci (10 s); `undefined` = pudło. */
  peekValid(dir: string): boolean | undefined {
    const e = this.validCache.get(dir);
    if (this.fresh(e, this.branchMs)) return e!.value.ok;
    void this.valid(dir);
    return e?.value.ok;
  }

  async valid(dir: string, fresh = false): Promise<ProjectDirCheck> {
    const e = this.validCache.get(dir);
    if (!fresh && this.fresh(e, this.branchMs)) return e!.value;
    return this.once(`valid:${dir}:${fresh ? 1 : 0}`, async () => this.put(this.validCache, dir, await this.validate(dir)));
  }

  /** Rozgrzanie wszystkiego, czego wiersz projektu potrzebuje (git, gałąź, walidacja) — po zapisie z trasy. */
  async prime(dir: string): Promise<void> {
    const g = await this.git(dir);
    await Promise.all([this.branch(g?.checkoutGitDir), this.valid(dir)]);
  }
}

// ── Magazyn agent-projects.json ───────────────────────────────────────────────

export interface GroupRec { id: string; name: string; cwd: string; createdAt: number;
  /** WP-FOLLOW-CUSTOMIZE §4: 1–16 folderów (realpath), pierwszy = `cwd`; brak = grupa sprzed 16.11 (tylko folder startowy). */
  paths?: string[];
  [k: string]: unknown }

/** `paths` z pliku: 1–16 absolutnych ścieżek bez znaków sterujących i powtórek; inaczej null (grupa bez folderów). */
export function sanitizeGroupPaths(v: unknown): string[] | null {
  if (!Array.isArray(v) || !v.length || v.length > PROJECT_GROUP_PATHS_MAX) return null;
  const out: string[] = [];
  for (const p of v) {
    if (typeof p !== "string" || !isAbsolute(p) || CONTROL.test(p)) return null;
    if (!out.includes(p)) out.push(p);
  }
  return out;
}
export interface AssignRec { project: string; at: number; [k: string]: unknown }

export interface AgentProjectStoreOptions {
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
}

export class AgentProjectStore {
  private namesMap = new Map<string, string>();
  private groupList: GroupRec[] = [];
  private assignMap = new Map<string, AssignRec>();
  private extra: Obj = {};
  private newerVersion: number | null = null;
  /** Kod błędu odczytu pliku, który istnieje, ale nie da się go przeczytać: zapis zablokowany. */
  private unreadable: string | null = null;
  /** Chwila ostatniego nieudanego zapisu (0 = ostatni zapis się udał); wstrzymuje zapisy w tle. */
  private failedAt = 0;
  /** Operacje, których błąd zapisu już trafił do dziennika (do najbliższego udanego zapisu). */
  private loggedFailures = new Set<string>();
  private queue: Promise<unknown> = Promise.resolve();
  private revision = 0;
  private readonly now: () => number;
  private readonly log: NonNullable<AgentProjectStoreOptions["log"]>;

  constructor(readonly file: string, opts: AgentProjectStoreOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
  }

  get rev(): number { return this.revision; }
  get readOnly(): boolean { return this.newerVersion !== null; }
  /** Plik istnieje, ale nie dało się go przeczytać: zmiany odrzucane, plik nietknięty. */
  get unreadableCode(): string | null { return this.unreadable; }
  /** Zapis w tle nie ma sensu: plik nieczytelny albo ostatni zapis nie udał się niedawno. */
  get writeBlocked(): boolean {
    return this.unreadable !== null || (this.failedAt > 0 && this.now() - this.failedAt < WRITE_RETRY_AFTER_MS);
  }
  names(): ReadonlyMap<string, string> { return this.namesMap; }
  groups(): GroupRec[] { return this.groupList.map((g) => ({ ...g })); }
  group(id: string): GroupRec | null { const g = this.groupList.find((x) => x.id === id); return g ? { ...g } : null; }
  assignment(sid: string | null | undefined): AssignRec | null { return sid ? this.assignMap.get(sid) ?? null : null; }
  get assignCount(): number { return this.assignMap.size; }

  /** Odczyt z dysku. Brak pliku = pusto; uszkodzony = `.bad-<ts>` i pusto; złe wpisy pomijane. Nie rzuca.
   *  Plik, którego nie da się przeczytać (np. brak uprawnień): pusto w pamięci i zapis zablokowany. */
  async load(): Promise<void> {
    this.namesMap = new Map();
    this.groupList = [];
    this.assignMap = new Map();
    this.extra = {};
    this.newerVersion = null;
    this.unreadable = null;
    let text: string;
    try { text = await fsReadFile(this.file, "utf8"); }
    catch (e) {
      if (errorClass(e) !== "ENOENT") {
        this.unreadable = errorClass(e);
        this.log("agent-projects.read-error", { code: this.unreadable });
      }
      this.revision++;
      return;
    }
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
      if (!isObj(parsed)) throw new Error("shape");
    } catch {
      await rename(this.file, `${this.file}.bad-${this.now()}`).catch(() => undefined);
      this.log("agent-projects.corrupt");
      this.revision++;
      return;
    }
    const v = parsed.version;
    if (typeof v === "number" && Number.isInteger(v) && v > AGENT_PROJECTS_VERSION) {
      this.newerVersion = v;
      this.log("agent-projects.newer-version", { version: v });
    }
    let invalid = 0;
    if (isObj(parsed.names)) for (const [id, name] of Object.entries(parsed.names)) {
      const n = normalizeProjectName(name);
      if (ANY_PROJECT_ID_RE.test(id) && n.ok && n.value) this.namesMap.set(id, n.value); else invalid++;
    }
    if (Array.isArray(parsed.groups)) for (const g of parsed.groups) {
      const n = isObj(g) ? normalizeProjectName(g.name) : { ok: false as const };
      if (isObj(g) && typeof g.id === "string" && GROUP_ID_RE.test(g.id) && n.ok && n.value && typeof g.cwd === "string" && isAbsolute(g.cwd)
        && !CONTROL.test(g.cwd) && !this.groupList.some((x) => x.id === g.id) && this.groupList.length < PROJECT_GROUPS_MAX) {
        const { paths: rawPaths, ...rest } = g;
        const paths = rawPaths === undefined ? null : sanitizeGroupPaths(rawPaths);
        if (rawPaths !== undefined && !paths) invalid++;
        this.groupList.push({ ...rest, id: g.id, name: n.value, cwd: g.cwd, createdAt: typeof g.createdAt === "number" && Number.isFinite(g.createdAt) ? g.createdAt : 0,
          ...(paths ? { paths } : {}) });
      } else invalid++;
    }
    if (isObj(parsed.assign)) for (const [sid, a] of Object.entries(parsed.assign)) {
      if (SID_RE.test(sid) && isObj(a) && typeof a.project === "string" && ANY_PROJECT_ID_RE.test(a.project)) {
        this.assignMap.set(sid, { ...a, project: a.project, at: typeof a.at === "number" && Number.isFinite(a.at) ? a.at : 0 });
      } else invalid++;
    }
    if (invalid) this.log("agent-projects.invalid-entries", { count: invalid });
    for (const [k, val] of Object.entries(parsed)) if (!["version", "names", "groups", "assign"].includes(k)) this.extra[k] = val;
    this.prune();
    this.revision++;
  }

  async setName(id: string, name: string | null): Promise<void> {
    return this.change("name", () => {
      if (name) this.namesMap.set(id, name); else this.namesMap.delete(id);
      return { value: undefined, write: true };
    });
  }

  /** Nowa grupa (`cwd` = realpath po walidacji; z `paths` — pierwszy folder). Rzuca ProjectError 409 `limit` przy 32 grupach. */
  async addGroup(name: string, cwd: string, paths?: string[]): Promise<GroupRec> {
    return this.change("group", () => {
      if (this.groupList.length >= PROJECT_GROUPS_MAX) throw new ProjectError(409, { error: "limit", max: PROJECT_GROUPS_MAX });
      let id = "";
      do id = "g_" + randomBytes(4).toString("hex"); while (this.groupList.some((g) => g.id === id));
      const rec: GroupRec = { id, name, cwd: paths?.length ? paths[0] : cwd, createdAt: this.now(), ...(paths?.length ? { paths: [...paths] } : {}) };
      this.groupList.push(rec);
      return { value: { ...rec }, write: true };
    });
  }

  /** `POST /api/projects/group/update`: nazwa i/lub foldery (`cwd` = pierwszy folder). false = nieznana grupa. */
  async updateGroup(id: string, patch: { name?: string; paths?: string[] }): Promise<boolean> {
    return this.change("group-update", () => {
      const g = this.groupList.find((x) => x.id === id);
      if (!g) return { value: false, write: false };
      if (patch.name) g.name = patch.name;
      if (patch.paths?.length) { g.paths = [...patch.paths]; g.cwd = patch.paths[0]; }
      return { value: true, write: true };
    });
  }

  /** Krok 1a: grupa własna, w której folderze leży `real` — najdłuższy prefiks, potem starsza grupa; null = żadna. */
  groupFor(real: string): string | null {
    let best: { id: string; len: number; at: number } | null = null;
    for (const g of this.groupList) {
      for (const p of g.paths ?? []) {
        if (!isWithin(real, p)) continue;
        if (!best || p.length > best.len || (p.length === best.len && g.createdAt < best.at)) best = { id: g.id, len: p.length, at: g.createdAt };
      }
    }
    return best?.id ?? null;
  }

  async renameGroup(id: string, name: string): Promise<boolean> {
    return this.change("group-rename", () => {
      const g = this.groupList.find((x) => x.id === id);
      if (!g) return { value: false, write: false };
      g.name = name;
      return { value: true, write: true };
    });
  }

  /** Usuwa grupę i przypisania do niej. */
  async removeGroup(id: string): Promise<boolean> {
    return this.change("group-remove", () => {
      const i = this.groupList.findIndex((g) => g.id === id);
      if (i < 0) return { value: false, write: false };
      this.groupList.splice(i, 1);
      for (const [sid, a] of this.assignMap) if (a.project === id) this.assignMap.delete(sid);
      return { value: true, write: true };
    });
  }

  /** Przypisanie sesji (null = usuń). To samo przypisanie drugi raz = bez zapisu. */
  async setAssign(sid: string, project: string | null): Promise<void> {
    if (!SID_RE.test(sid)) return;
    return this.change("assign", () => {
      if (project) {
        if (this.assignMap.get(sid)?.project === project) return { value: undefined, write: false };
        this.assignMap.delete(sid); this.assignMap.set(sid, { project, at: this.now() });
      } else if (!this.assignMap.delete(sid)) return { value: undefined, write: false };
      this.prune();
      return { value: undefined, write: true };
    });
  }

  async flush(): Promise<void> { await this.queue; }

  /** Najwyżej AGENT_ASSIGN_MAX przypisań: najstarsze (po `at`) wypadają. */
  private prune(): void {
    if (this.assignMap.size <= AGENT_ASSIGN_MAX) return;
    const keep = [...this.assignMap.entries()].sort((a, b) => b[1].at - a[1].at).slice(0, AGENT_ASSIGN_MAX);
    this.assignMap = new Map(keep.reverse());
  }

  /** Zmiana i jej zapis w jednej kolejce: zmiana startuje po poprzednich zapisach, a gdy jej zapis się nie uda
   *  (albo plik jest nieczytelny), pamięć wraca do stanu sprzed niej i wywołujący dostaje ProjectError 503. */
  private change<T>(op: string, mutate: () => { value: T; write: boolean }): Promise<T> {
    const run = async (): Promise<T> => {
      const before = {
        names: new Map(this.namesMap),
        groups: this.groupList.map((g) => ({ ...g, ...(g.paths ? { paths: [...g.paths] } : {}) })),
        assign: new Map(this.assignMap),
      };
      const r = mutate();
      if (!r.write) return r.value;
      if (this.newerVersion !== null) {
        this.revision++;
        this.log("agent-projects.read-only", { version: this.newerVersion });
        return r.value;
      }
      let failure: string | null = this.unreadable ? "unreadable" : null;
      if (!failure) {
        const snapshot = JSON.stringify({
          ...this.extra, version: AGENT_PROJECTS_VERSION,
          names: Object.fromEntries(this.namesMap), groups: this.groupList, assign: Object.fromEntries(this.assignMap),
        }, null, 2) + "\n";
        try { await writeAtomic(this.file, snapshot); }
        catch (e) { failure = errorClass(e); }
      }
      if (failure) {
        // Pamięć wraca do stanu sprzed zmiany; rev bez zmian, bo klienci nie zobaczyli nic nowego.
        this.namesMap = before.names;
        this.groupList = before.groups;
        this.assignMap = before.assign;
        this.failedAt = this.now();
        if (!this.loggedFailures.has(op)) {
          this.loggedFailures.add(op);
          this.log("agent-projects.write-error", { op, code: failure });
        }
        throw new ProjectError(503, { error: "save-failed" });
      }
      this.revision++;
      this.failedAt = 0;
      this.loggedFailures.clear();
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

// ── Usługa ────────────────────────────────────────────────────────────────────

export interface AgentProjectsOptions {
  /** `paths.agentProjects`. */
  file: string;
  /** `paths.home`. */
  home: string;
  /** Jak rejestr: `paths.dir`. */
  exclude?: readonly string[];
  /** Rejestr przypiętych folderów (`projects.json`); brak = bez przypięć. */
  registry?: ProjectRegistry | null;
  /** Katalog sędziego i `commander.cwd` (czytane przy każdym użyciu). */
  neutral?: () => readonly (string | null | undefined)[];
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy. */
  fs?: Partial<ResolverFs>;
}

/** Wynik dekoracji: wiersze z `project`/`branch` i `projects[]`; `all` = przed limitem 40 (trasy szukają tu). */
export interface ProjectsView { rows: DockAgent[]; projects: ProjectRow[]; all: ProjectRow[]; labels: Map<string, string> }

/** Fakty hosta potrzebne dekoracji: `projectId` per wiersz `p:` (krok 1). */
export type FactProjects = ReadonlyMap<string, string>;

export class AgentProjects {
  readonly store: AgentProjectStore;
  readonly resolver: ProjectResolver;
  readonly registry: ProjectRegistry | null;
  private readonly now: () => number;
  private readonly log: NonNullable<AgentProjectsOptions["log"]>;
  private trustAt = 0;

  constructor(private readonly o: AgentProjectsOptions) {
    this.now = o.now ?? Date.now;
    this.log = o.log ?? (() => undefined);
    this.registry = o.registry ?? null;
    this.store = new AgentProjectStore(o.file, { now: this.now, log: this.log });
    this.resolver = new ProjectResolver({
      home: o.home, exclude: o.exclude ?? [], registry: () => this.registry, neutral: o.neutral, now: this.now, fs: o.fs,
    });
  }

  /** Rejestr i magazyn z dysku. Nie rzuca. */
  async load(): Promise<void> {
    await this.registry?.load();
    await this.store.load();
    this.resolver.invalidate();
  }

  async flush(): Promise<void> {
    await this.store.flush();
    await this.registry?.flush();
  }

  /** `GET /api/projects` → `rev`: zmienia się przy każdym zapisie magazynu i rejestru. */
  get rev(): number { return this.store.rev * 100_000 + (this.registry?.rev ?? 0); }

  /** Korzeń i rodzaj projektu `p_`/`g_` znanego demonowi; null = nieznany. */
  info(id: string): { id: string; cwd: string; kind: ProjectKind } | null {
    if (GROUP_ID_RE.test(id)) { const g = this.store.group(id); return g ? { id, cwd: g.cwd, kind: "group" } : null; }
    const ref = this.registry?.resolve(id);
    if (ref) return { id, cwd: ref.cwd, kind: this.resolver.known.get(id)?.kind ?? "folder" };
    const k = this.resolver.known.get(id);
    return k ? { id, cwd: k.root, kind: k.kind } : null;
  }

  private exists(id: string): boolean { return this.info(id) !== null; }

  /** Projekt wiersza wg K.1 (synchronicznie z pamięci). */
  private rowProject(a: DockAgent, facts: FactProjects): { id: string | null; checkoutGitDir: string | null } {
    const res = this.resolver.peek(a.cwd ?? null) ?? null;
    const sid = a.sessionId ?? null;
    const assigned = this.store.assignment(sid);
    if (assigned && this.exists(assigned.project)) return { id: assigned.project, checkoutGitDir: res?.checkoutGitDir ?? null };
    const tag = facts.get(a.id);
    if (tag && this.exists(tag)) {
      // Krok 1: znacznik hosta trwale przypisany do sesji (przeżywa zamknięcie terminala).
      // Gdy zapis jest zablokowany, bez ponawiania przy każdym odczycie listy; wiersz i tak dostaje projekt znacznika.
      if (sid && !assigned && !this.store.writeBlocked) void this.store.setAssign(sid, tag).catch(() => undefined);
      return { id: tag, checkoutGitDir: res?.checkoutGitDir ?? null };
    }
    // Krok 1a: folder grupy własnej (bez zapisu przypisania — zmiana folderów grupy przenosi wiersze od razu).
    const inGroup = res?.real ? this.store.groupFor(res.real) : null;
    if (inGroup) return { id: inGroup, checkoutGitDir: res?.checkoutGitDir ?? null };
    return { id: res?.id ?? null, checkoutGitDir: res?.checkoutGitDir ?? null };
  }

  /** Kandydat dla projektu (gałąź, walidacja, rodzaj z pamięci; pudła rozwiązują się w tle). */
  private candidate(id: string): ProjectCandidate | null {
    const info = this.info(id);
    if (!info) return null;
    const git = this.resolver.peekGit(info.cwd) ?? null;
    const branch = this.resolver.peekBranch(git?.checkoutGitDir) ?? null;
    const canSpawn = this.resolver.peekValid(info.cwd) ?? false;
    if (info.kind === "group") {
      const g = this.store.group(id)!;
      return { id, kind: "group", cwd: g.cwd, name: g.name, pinned: true, branch, canSpawn, registry: null, ...(g.paths ? { paths: g.paths } : {}) };
    }
    const ref = this.registry?.resolve(id) ?? null;
    const kind: ProjectKind = ref ? (git && git.root === ref.cwd ? "repo" : "folder") : info.kind;
    return {
      id, kind, cwd: info.cwd, name: this.store.names().get(id) ?? null, pinned: !!ref, branch, canSpawn,
      registry: ref ? { lastUsedAt: ref.lastUsedAt, mode: ref.mode, trusted: ref.trusted } : null,
    };
  }

  /** Rozgrzanie pamięci dla wierszy i wszystkich kandydatów (trasy POST, testy): po nim `decorate` nie ma pudeł. */
  async warm(rows: DockAgent[], facts: FactProjects = new Map()): Promise<void> {
    await Promise.all(rows.map((a) => (a.cwd ? this.resolver.resolve(a.cwd) : Promise.resolve(null))));
    await this.resolver.idle();
    const ids = new Set<string>();
    for (const a of rows) { const id = this.rowProject(a, facts).id; if (id) ids.add(id); }
    for (const r of this.registry?.list() ?? []) ids.add(r.id);
    for (const g of this.store.groups()) ids.add(g.id);
    const dirs = new Set<string>();
    for (const id of ids) { const i = this.info(id); if (i) dirs.add(i.cwd); }
    for (const a of rows) { const r = this.resolver.peek(a.cwd ?? null); if (r?.checkoutGitDir) await this.resolver.branch(r.checkoutGitDir); }
    await Promise.all([...dirs].map((d) => this.resolver.prime(d)));
    await this.resolver.idle();
  }

  /** `warm` + `decorate`. */
  async view(rows: DockAgent[], facts: FactProjects = new Map()): Promise<ProjectsView> {
    await this.warm(rows, facts);
    return this.decorate(rows, facts);
  }

  /** Dekoracja wierszy (`project`, `branch`) i `projects[]` (K.1, K.3). Synchronicznie; pudła w tle. */
  decorate(rows: DockAgent[], facts: FactProjects = new Map()): ProjectsView {
    const now = this.now();
    // Zaufanie Claude Code (D1-37) dla przypiętych: odczyt ~/.claude.json najwyżej co 60 s i tylko, gdy są przypięcia.
    if (this.registry && now - this.trustAt > 60_000 && this.registry.list().length) { this.trustAt = now; void this.registry.trust().catch(() => undefined); }
    const assigned = rows.map((a) => ({ a, ...this.rowProject(a, facts) }));
    const ids = new Set<string>();
    for (const x of assigned) if (x.id) ids.add(x.id);
    for (const r of this.registry?.list() ?? []) ids.add(r.id);
    for (const g of this.store.groups()) ids.add(g.id);
    const cands = new Map<string, ProjectCandidate>();
    for (const id of ids) { const c = this.candidate(id); if (c) cands.set(id, c); }
    const labels = projectLabelMap(cands.values());
    const out = assigned.map(({ a, id, checkoutGitDir }) => {
      const project: AgentProjectRef | null = id && cands.has(id) ? { id, label: labels.get(id)! } : null;
      return { ...a, project, branch: this.resolver.peekBranch(checkoutGitDir) ?? null };
    });
    const members = out.map((a) => ({ projectId: a.project?.id ?? null, row: a }));
    const all = buildProjectRows(cands, members, now, labels, Number.MAX_SAFE_INTEGER);
    return { rows: out, projects: all.slice(0, PROJECTS_LIST_MAX), all, labels };
  }

  // ── Operacje tras (K.4); rzucają ProjectError ──

  /** `POST /api/projects/add {cwd, name?}` (przypięcie; ta sama trasa co D1 §7.3 i K0-24). */
  async add(body: Obj, rows: () => DockAgent[]): Promise<{ existed: boolean; project: ProjectRow }> {
    if (!this.registry) throw new ProjectError(501, { error: "projects-unavailable" });
    const name = normalizeProjectName(body.name);
    if (!name.ok) throw new ProjectError(400, { error: "bad-name" });
    const r = await this.registry.add(body.cwd).catch(rethrowSave);
    if (!r.ok) throw new ProjectError(400, { error: "bad-path", reason: r.reason satisfies ProjectPathReason });
    if (name.value) await this.store.setName(r.project.id, name.value);
    this.resolver.invalidate();
    this.log("projects.add", { existed: r.existed });
    return { existed: r.existed, project: await this.rowOf(r.project.id, r.project.cwd, rows) };
  }

  /** `POST /api/projects/remove {id}`: odpięcie `p_` albo usunięcie grupy `g_`. */
  async remove(body: Obj): Promise<void> {
    const id = body.id;
    if (typeof id !== "string" || !ANY_PROJECT_ID_RE.test(id)) throw new ProjectError(400, { error: "bad-id" });
    const ok = GROUP_ID_RE.test(id) ? await this.store.removeGroup(id) : !!this.registry && await this.registry.remove(id).catch(rethrowSave);
    if (!ok) throw new ProjectError(404, { error: "unknown-project" });
    this.resolver.invalidate();
    this.log("projects.remove", { kind: id.slice(0, 1) });
  }

  /** `POST /api/projects/rename {id, name|null}`: `null`/`""` = etykieta automatyczna (grupa musi mieć nazwę). */
  async rename(body: Obj, rows: () => DockAgent[]): Promise<ProjectRow> {
    const id = body.id;
    if (typeof id !== "string" || !ANY_PROJECT_ID_RE.test(id)) throw new ProjectError(400, { error: "bad-id" });
    if (!("name" in body)) throw new ProjectError(400, { error: "bad-name" });
    const name = normalizeProjectName(body.name);
    if (!name.ok) throw new ProjectError(400, { error: "bad-name" });
    const view = await this.view(rows());
    const known = view.all.find((p) => p.id === id);
    if (!known) throw new ProjectError(404, { error: "unknown-project" });
    if (GROUP_ID_RE.test(id)) {
      if (!name.value) throw new ProjectError(400, { error: "bad-name" });
      await this.store.renameGroup(id, name.value);
    } else await this.store.setName(id, name.value);
    this.log("projects.rename", { reset: !name.value });
    return this.rowOf(id, known.cwd, rows);
  }

  /** `POST /api/projects/group {name, cwd?, paths?}`: grupa ręczna (nazwa + folder startowy); z `paths` (1–16 folderów,
   *  WP-FOLLOW-CUSTOMIZE §4) grupa łapie wiersze spod tych folderów, a `cwd` = pierwszy folder. */
  async group(body: Obj, rows: () => DockAgent[]): Promise<ProjectRow> {
    const name = normalizeProjectName(body.name);
    if (!name.ok || !name.value) throw new ProjectError(400, { error: "bad-name" });
    if (body.paths !== undefined) {
      const paths = await this.checkPaths(body.paths);
      const g = await this.store.addGroup(name.value, paths[0], paths);
      this.resolver.invalidate();
      this.log("projects.group", { groups: this.store.groups().length, paths: paths.length });
      return this.rowOf(g.id, g.cwd, rows);
    }
    const check = await this.resolver.valid(typeof body.cwd === "string" ? body.cwd : "", true).catch((): ProjectDirCheck => ({ ok: false, reason: "not-absolute" }));
    if (typeof body.cwd !== "string" || !check.ok) throw new ProjectError(400, { error: "bad-path", reason: check.ok ? "not-absolute" : check.reason });
    const g = await this.store.addGroup(name.value, check.path);
    this.log("projects.group", { groups: this.store.groups().length });
    return this.rowOf(g.id, g.cwd, rows);
  }

  /** `POST /api/projects/group/update {id, name?, paths?}` (WP-FOLLOW-CUSTOMIZE §4). */
  async updateGroup(body: Obj, rows: () => DockAgent[]): Promise<ProjectRow> {
    const id = body.id;
    if (typeof id !== "string" || !GROUP_ID_RE.test(id)) throw new ProjectError(400, { error: "bad-id" });
    if (body.name === undefined && body.paths === undefined) throw new ProjectError(400, { error: "bad-request" });
    let name: string | undefined;
    if (body.name !== undefined) {
      const n = normalizeProjectName(body.name);
      if (!n.ok || !n.value) throw new ProjectError(400, { error: "bad-name" });
      name = n.value;
    }
    if (!this.store.group(id)) throw new ProjectError(404, { error: "unknown-project" });
    const paths = body.paths !== undefined ? await this.checkPaths(body.paths) : undefined;
    if (!(await this.store.updateGroup(id, { ...(name ? { name } : {}), ...(paths ? { paths } : {}) }))) throw new ProjectError(404, { error: "unknown-project" });
    this.resolver.invalidate();
    this.log("projects.group-update", { name: name !== undefined, paths: paths?.length ?? 0 });
    return this.rowOf(id, this.store.group(id)!.cwd, rows);
  }

  /** Foldery grupy: 1–16, każdy przez `validateProjectDir` (realpath), bez powtórek. 400 `bad-path` z powodem pierwszego
   *  złego folderu i `bad: [{index, reason}]` dla każdego (bez ścieżek w odpowiedzi i dzienniku). */
  private async checkPaths(raw: unknown): Promise<string[]> {
    if (!Array.isArray(raw) || !raw.length || raw.length > PROJECT_GROUP_PATHS_MAX) {
      throw new ProjectError(400, { error: "bad-path", reason: "not-absolute", bad: [], max: PROJECT_GROUP_PATHS_MAX });
    }
    const out: string[] = [];
    const bad: { index: number; reason: ProjectPathReason }[] = [];
    for (const [index, p] of raw.entries()) {
      const check = await this.resolver.valid(typeof p === "string" ? p : "", true).catch((): ProjectDirCheck => ({ ok: false, reason: "not-absolute" }));
      if (typeof p !== "string" || !check.ok) { bad.push({ index, reason: check.ok ? "not-absolute" : check.reason }); continue; }
      if (!out.includes(check.path)) out.push(check.path);
    }
    if (bad.length) throw new ProjectError(400, { error: "bad-path", reason: bad[0].reason, bad });
    return out;
  }

  /** `POST /api/projects/assign {id: <wiersz>, project|null}`: ręczne przypisanie sesji (null = automatyczne). */
  async assign(body: Obj, rows: () => DockAgent[], facts: () => FactProjects): Promise<AgentProjectRef | null> {
    const project = body.project;
    if (project !== null && (typeof project !== "string" || !ANY_PROJECT_ID_RE.test(project))) throw new ProjectError(400, { error: "bad-id" });
    const row = rows().find((a) => a.id === body.id);
    if (!row) throw new ProjectError(404, { error: "unknown-agent" });
    if (!row.sessionId) throw new ProjectError(409, { error: "no-session" });
    if (project !== null) {
      const view = await this.view(rows(), facts());
      if (!view.all.some((p) => p.id === project) && !this.exists(project)) throw new ProjectError(404, { error: "unknown-project" });
    }
    await this.store.setAssign(row.sessionId, project);
    this.log("projects.assign", { set: project !== null });
    const after = (await this.view(rows(), facts())).rows.find((a) => a.id === row.id);
    return after?.project ?? null;
  }

  /** Wiersz projektu po zapisie: rozgrzewa pamięć dla korzenia i buduje listę od nowa. */
  private async rowOf(id: string, cwd: string, rows: () => DockAgent[]): Promise<ProjectRow> {
    await this.resolver.prime(cwd);
    const p = (await this.view(rows())).all.find((x) => x.id === id);
    if (!p) throw new ProjectError(404, { error: "unknown-project" });
    return p;
  }
}
