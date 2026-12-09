/** Claude Code dla zadań i rutyn: wykrycie binarki, wersja, logowanie (spec D1 v2 §5.10, D1-33;
 *  K0-19, K0-19a, K0-15). Jedno źródło dla `POST /api/tasks`, `POST /api/tasks/rescan`, detektora rutyn
 *  (spec D2 §4.1) i `hooks status` (WP1-C8: `src/claude-version.ts` = cienka fasada nad `ClaudeCli`).
 *
 *  Wyszukiwanie (`resolveClaudeBinAsync`): `bins.claude === null` → jawne wyłączenie, `null` bez
 *  sięgania do dysku i powłoki (K0-19a, jak `daemon.ts`; izolacja testów K0-37); ścieżka w
 *  `bins.claude` → wykonywalny zwykły plik (`X_OK` + `stat`), inaczej dalsze źródła; 4 stałe ścieżki
 *  (`~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin` — lista z
 *  `claude-agents.ts:resolveClaudeBin`); na końcu katalogi PATH z powłoki logowania (`login-env.ts`;
 *  odpowiednik `command -v claude` bez drugiej powłoki: tylko pliki, bez aliasów i funkcji).
 *  `ClaudeCli.resolve()` pamięta wynik 30 s; zmiana wyniku → zdarzenie `bin` i log `tasks.bin-changed`
 *  (feed `claude agents --json` i sędzia zostają przy binarce ze startu demona).
 *
 *  Wersja: `system/init.claude_code_version` ostatniego zadania (`noteInitVersion`), a przed pierwszym
 *  zadaniem jedno `claude --version` (≤5 s) na binarkę. Logowanie: `claude auth status` (≤5 s) przy
 *  `refresh()` i gdy poprzedni wynik ma ≥10 min (`authStatus()`; timer należy do wpięcia, WP1-D8).
 *  Kod CLI 2.1.310 (odczyt bajtów, bez uruchamiania; dziennik WP1-D2): JSON z `loggedIn` i
 *  `process.exit(L?0:1)` — kod 0 → `true`; kod 1 → `false` tylko, gdy stdout to potwierdza (`"loggedIn":
 *  false` albo „Not logged in”), bo starsze CLI bez podkomendy `auth` też kończy się kodem 1; reszta →
 *  `null`. `notLoggedIn()` = `false` młodsze niż 10 min (503 `not-logged-in`, stan `login` rutyn).
 *
 *  Env procesów `claude`: `LoginEnv.childEnv(bin)` (lista K0-03a, zapasy PATH D1-21), `cwd` = HOME.
 *  Logi: klasy i źródła (`bins|known|path`), nigdy ścieżki, stdout ani stderr. Tylko asynchroniczne
 *  fs i procesy (zapadka `sync-spawn.test.ts`). */
import { constants } from "node:fs";
import { access, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";
import type { LogFields } from "../logger";
import { LoginEnv, runBounded, type Env, type RunResult, type Runner } from "./login-env";

/** Pamięć wyniku wyszukiwania binarki (K0-19). */
export const CLAUDE_BIN_CACHE_MS = 30_000;
/** Limit `claude --version` i `claude auth status` (K0-15, spec D1 §5.10). */
export const CLAUDE_EXEC_TIMEOUT_MS = 5000;
/** Ponowne `claude auth status` najwcześniej po tylu ms (spec D1 §5.10: co 10 min). */
export const CLAUDE_AUTH_RECHECK_MS = 10 * 60_000;
/** `loggedIn:false` młodsze niż tyle ms blokuje start zadania (spec D1 §5.2: świeże ≤10 min). */
export const CLAUDE_NOT_LOGGED_IN_FRESH_MS = 10 * 60_000;
/** Górna granica stdout `--version`/`auth status`. */
const CLAUDE_EXEC_MAX_BYTES = 64 * 1024;

const VERSION_RE = /^\s*v?(\d+\.\d+\.\d+)/;

/** Bez `bins` (DockBins): tylko klucz `claude` (`null` = wyłączone, brak = szukaj). */
export interface ClaudeBinsInput { claude?: string | null }

export type ClaudeBinSource = "bins" | "known" | "path";
export interface ClaudeBinFound { path: string; source: ClaudeBinSource }

/** Stałe miejsca instalacji (kolejność jak `resolveClaudeBin` w `claude-agents.ts`). */
export function claudeBinCandidates(home: string): string[] {
  return [
    join(home, ".local", "bin", "claude"),
    join(home, ".claude", "local", "claude"),
    "/opt/homebrew/bin/claude",
    "/usr/local/bin/claude",
  ];
}

/** Wykonywalny zwykły plik (dowiązania rozwiązane). Nie rzuca. */
export async function isExecutableFile(path: string): Promise<boolean> {
  try {
    await access(path, constants.X_OK);
    return (await stat(path)).isFile();
  } catch {
    return false;
  }
}

export interface ResolveClaudeBinInput {
  bins: ClaudeBinsInput;
  home: string;
  /** PATH z powłoki logowania (`LoginEnv.path()`); wołany dopiero, gdy stałe ścieżki zawiodą. */
  loginPath: () => Promise<string | null>;
  isExecutable?: (path: string) => Promise<boolean>;
}

/** Ścieżka CLI `claude` wg K0-19/K0-19a, bez pamięci. `null` = brak albo jawnie wyłączone. Nie rzuca. */
export async function resolveClaudeBinAsync(input: ResolveClaudeBinInput): Promise<ClaudeBinFound | null> {
  const preferred = input.bins.claude;
  if (preferred === null) return null; // jawne wyłączenie: bez fs i bez powłoki
  const exec = input.isExecutable ?? isExecutableFile;
  const tried = new Set<string>();
  if (typeof preferred === "string" && isAbsolute(preferred)) {
    tried.add(preferred);
    if (await exec(preferred)) return { path: preferred, source: "bins" };
  }
  for (const c of claudeBinCandidates(input.home)) {
    if (tried.has(c)) continue;
    tried.add(c);
    if (await exec(c)) return { path: c, source: "known" };
  }
  let loginPath: string | null = null;
  try { loginPath = await input.loginPath(); } catch { loginPath = null; }
  for (const dir of (loginPath ?? "").split(":")) {
    if (!dir || !isAbsolute(dir)) continue;
    const c = join(dir, "claude");
    if (tried.has(c)) continue;
    tried.add(c);
    if (await exec(c)) return { path: c, source: "path" };
  }
  return null;
}

/** `2.1.310 (Claude Code)` → `2.1.310`; inne wyjście → `null`. */
export function parseClaudeVersion(out: string | Buffer): string | null {
  const m = VERSION_RE.exec(typeof out === "string" ? out : out.toString("utf8"));
  return m ? m[1] : null;
}

/** Porównanie wersji `X.Y.Z` (bez części przedpremierowej): <0, 0, >0; `null` dla złej postaci. */
export function compareClaudeVersions(a: string, b: string): number | null {
  const pa = /^(\d+)\.(\d+)\.(\d+)$/.exec(a);
  const pb = /^(\d+)\.(\d+)\.(\d+)$/.exec(b);
  if (!pa || !pb) return null;
  for (let i = 1; i <= 3; i++) {
    const d = Number(pa[i]) - Number(pb[i]);
    if (d !== 0) return d;
  }
  return 0;
}

/** `version ≥ min`; `null`, gdy wersja nieznana albo w złej postaci (`minOk` D5, `belowVerified` D1). */
export function claudeVersionAtLeast(version: string | null | undefined, min: string): boolean | null {
  if (!version) return null;
  const c = compareClaudeVersions(version, min);
  return c === null ? null : c >= 0;
}

/** Wynik `claude auth status` → `true|false|null` (H-D1-22, kod CLI 2.1.310; zasady w nagłówku). */
export function parseAuthStatus(r: Pick<RunResult, "code" | "stdout" | "timedOut" | "error" | "truncated">): boolean | null {
  if (r.timedOut || r.error || r.truncated) return null;
  const text = r.stdout.toString("utf8");
  let json: boolean | null = null;
  try {
    const parsed: unknown = JSON.parse(text);
    if (parsed && typeof parsed === "object" && typeof (parsed as { loggedIn?: unknown }).loggedIn === "boolean") {
      json = (parsed as { loggedIn: boolean }).loggedIn;
    }
  } catch {}
  if (r.code === 0) return json === false ? false : true;
  if (r.code === 1) return json === false || /\bNot logged in\b/.test(text) ? false : null;
  return null;
}

export interface ClaudeExecOptions {
  run?: Runner;
  env: Env;
  cwd?: string;
  timeoutMs?: number;
}

/** Jedno `claude --version` (≤5 s). `null` przy błędzie, limicie albo nieznanym wyjściu. Nie rzuca. */
export async function claudeVersion(bin: string, opts: ClaudeExecOptions): Promise<string | null> {
  const r = await (opts.run ?? runBounded)(bin, ["--version"], {
    timeoutMs: opts.timeoutMs ?? CLAUDE_EXEC_TIMEOUT_MS, env: opts.env, cwd: opts.cwd, maxBytes: CLAUDE_EXEC_MAX_BYTES,
  });
  if (r.timedOut || r.error || r.truncated || r.code !== 0) return null;
  return parseClaudeVersion(r.stdout);
}

/** Jedno `claude auth status` (≤5 s) → `true|false|null`. Nie rzuca. */
export async function claudeAuthStatus(bin: string, opts: ClaudeExecOptions): Promise<boolean | null> {
  const r = await (opts.run ?? runBounded)(bin, ["auth", "status"], {
    timeoutMs: opts.timeoutMs ?? CLAUDE_EXEC_TIMEOUT_MS, env: opts.env, cwd: opts.cwd, maxBytes: CLAUDE_EXEC_MAX_BYTES,
  });
  return parseAuthStatus(r);
}

// ── stan w procesie demona ───────────────────────────────────────────────────────────────────────

export type ClaudeCliChange = "bin" | "version" | "refresh";
export type ClaudeCliReason = "no-claude" | "not-logged-in";

export interface ClaudeCliInfo {
  /** `bins.claude === null`. */
  disabled: boolean;
  found: boolean;
  /** Ścieżka binarki — tylko do użytku w procesie i w `hooks status` (K0-15); nie do odpowiedzi tablicy. */
  path: string | null;
  source: ClaudeBinSource | null;
  version: string | null;
  versionSource: "init" | "probe" | null;
  loggedIn: boolean | null;
  /** Czas ostatniego wyniku `auth status` albo `noteAuth` (ms od epoki). */
  authAt: number | null;
  /** Czas ostatniego wyszukiwania binarki. */
  resolvedAt: number | null;
}

/** Odpowiedź `POST /api/tasks/rescan` (spec D1 §7.5: bez ścieżki). */
export interface ClaudeCliRescan { found: boolean; version: string | null; loggedIn: boolean | null }

export interface ClaudeCliOptions {
  /** `bins` z `settings.json` (getter: `store.bins`). */
  bins: () => ClaudeBinsInput;
  home?: string;
  loginEnv?: LoginEnv;
  run?: Runner;
  isExecutable?: (path: string) => Promise<boolean>;
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
  cacheMs?: number;
  execTimeoutMs?: number;
}

type Resolved = { found: ClaudeBinFound | null; at: number };

/** Stan Claude Code w procesie demona (jedna instancja na demona; WP1-D8 wpina ją w `DockCore`). */
export class ClaudeCli {
  private resolved: Resolved | null = null;
  private lastPath: string | null | undefined = undefined;
  private resolving: Promise<ClaudeBinFound | null> | null = null;
  private versionOf: { path: string; version: string | null; source: "init" | "probe" } | null = null;
  private versionProbe: Promise<string | null> | null = null;
  private auth: { path: string; loggedIn: boolean | null; at: number } | null = null;
  private authProbe: Promise<boolean | null> | null = null;
  private generation = 0;
  private readonly listeners = new Set<(why: ClaudeCliChange) => void>();
  readonly loginEnv: LoginEnv;
  private readonly home: string;
  private readonly now: () => number;
  private readonly cacheMs: number;

  constructor(private readonly opts: ClaudeCliOptions) {
    this.home = opts.home ?? process.env.HOME ?? homedir();
    this.now = opts.now ?? Date.now;
    this.cacheMs = opts.cacheMs ?? CLAUDE_BIN_CACHE_MS;
    this.loginEnv = opts.loginEnv ?? new LoginEnv({ now: this.now, log: opts.log });
  }

  /** `bins.claude === null` (jawne wyłączenie, K0-19a). */
  get disabled(): boolean {
    return this.opts.bins().claude === null;
  }

  /** Ścieżka binarki (pamięć 30 s; przy każdym `POST /api/tasks`, K0-19). Nie rzuca. */
  async resolve(): Promise<string | null> {
    return (await this.resolveFound())?.path ?? null;
  }

  private resolveFound(): Promise<ClaudeBinFound | null> {
    if (this.disabled) {
      this.store({ found: null, at: this.now() });
      return Promise.resolve(null);
    }
    if (this.resolved && this.now() - this.resolved.at < this.cacheMs) return Promise.resolve(this.resolved.found);
    if (this.resolving) return this.resolving;
    const gen = this.generation;
    const p = resolveClaudeBinAsync({
      bins: this.opts.bins(), home: this.home, loginPath: () => this.loginEnv.path(), isExecutable: this.opts.isExecutable,
    }).then((found) => {
      if (gen === this.generation) this.store({ found, at: this.now() });
      return found;
    }, () => null).finally(() => { if (this.resolving === p) this.resolving = null; });
    this.resolving = p;
    return p;
  }

  private store(r: Resolved): void {
    this.resolved = r;
    const path = r.found?.path ?? null;
    const before = this.lastPath;
    this.lastPath = path;
    if (before === undefined || before === path) return;
    // Inna binarka = inna wersja i stan logowania.
    this.versionOf = null;
    this.versionProbe = null;
    this.auth = null;
    this.authProbe = null;
    this.opts.log?.("tasks.bin-changed", { found: path !== null, source: r.found?.source ?? null });
    this.emit("bin");
  }

  /** Wersja bieżącej binarki: z `system/init` albo jedno `claude --version` (pamiętane do zmiany binarki). */
  async version(): Promise<string | null> {
    const bin = await this.resolve();
    if (!bin) return null;
    if (this.versionOf && this.versionOf.path === bin) return this.versionOf.version;
    if (this.versionProbe) return this.versionProbe;
    const gen = this.generation;
    const p = (async () => {
      const env = await this.loginEnv.childEnv(bin);
      const v = await claudeVersion(bin, { run: this.opts.run, env, cwd: this.home, timeoutMs: this.opts.execTimeoutMs });
      if (gen === this.generation && this.lastPath === bin && !(this.versionOf && this.versionOf.path === bin)) {
        this.versionOf = { path: bin, version: v, source: "probe" };
      }
      return v;
    })().finally(() => { if (this.versionProbe === p) this.versionProbe = null; });
    this.versionProbe = p;
    return p;
  }

  /** `system/init.claude_code_version` zadania (spec D1 §5.4). Inna niż znana → zdarzenie `version`. */
  noteInitVersion(version: unknown): void {
    if (typeof version !== "string") return;
    const v = parseClaudeVersion(version);
    const bin = this.lastPath;
    if (!v || !bin) return;
    const before = this.versionOf?.path === bin ? this.versionOf.version : undefined;
    this.versionOf = { path: bin, version: v, source: "init" };
    this.versionProbe = null;
    if (before !== undefined && before !== v) {
      this.opts.log?.("tasks.version-changed", {});
      this.emit("version");
    }
  }

  /** Stan logowania: `claude auth status`, gdy wynik nieznany, starszy niż 10 min albo `force`. Nie rzuca. */
  async authStatus(opts: { force?: boolean } = {}): Promise<boolean | null> {
    const bin = await this.resolve();
    if (!bin) return null;
    if (!opts.force && this.auth && this.auth.path === bin && this.now() - this.auth.at < CLAUDE_AUTH_RECHECK_MS) return this.auth.loggedIn;
    if (this.authProbe) return this.authProbe;
    const gen = this.generation;
    const p = (async () => {
      const env = await this.loginEnv.childEnv(bin);
      const loggedIn = await claudeAuthStatus(bin, { run: this.opts.run, env, cwd: this.home, timeoutMs: this.opts.execTimeoutMs });
      if (gen === this.generation && this.lastPath === bin) {
        this.auth = { path: bin, loggedIn, at: this.now() };
        this.opts.log?.("tasks.auth-status", { loggedIn });
      }
      return loggedIn;
    })().finally(() => { if (this.authProbe === p) this.authProbe = null; });
    this.authProbe = p;
    return p;
  }

  /** Sygnał logowania z innego źródła (klasa `auth` z `result`/stderr zadania, spec D1 §11). */
  noteAuth(loggedIn: boolean): void {
    const bin = this.lastPath;
    if (!bin) return;
    this.auth = { path: bin, loggedIn, at: this.now() };
  }

  /** Świeże (≤10 min) `loggedIn:false` bieżącej binarki → 503 `not-logged-in` / stan `login` rutyn. */
  notLoggedIn(): boolean {
    const a = this.auth;
    return !!a && a.loggedIn === false && a.path === this.lastPath && this.now() - a.at <= CLAUDE_NOT_LOGGED_IN_FRESH_MS;
  }

  /** Powód niedostępności z ostatniego znanego stanu (bez wywołań; `/api/capabilities`). */
  reason(): ClaudeCliReason | null {
    if (this.disabled) return "no-claude";
    if (this.resolved && !this.resolved.found) return "no-claude";
    return this.notLoggedIn() ? "not-logged-in" : null;
  }

  /** `POST /api/tasks/rescan` i kreator po kroku 1 (K0-19): czyści pamięć (także powłoki logowania),
   *  szuka binarki, sprawdza wersję i logowanie. Zdarzenie `refresh` po zakończeniu. Nie rzuca. */
  async refresh(): Promise<ClaudeCliRescan> {
    this.generation++;
    this.resolved = null;
    this.resolving = null;
    this.versionOf = null;
    this.versionProbe = null;
    this.auth = null;
    this.authProbe = null;
    this.loginEnv.refresh();
    const bin = await this.resolve();
    let out: ClaudeCliRescan = { found: false, version: null, loggedIn: null };
    if (bin) {
      const [version, loggedIn] = await Promise.all([this.version(), this.authStatus({ force: true })]);
      out = { found: true, version, loggedIn };
    }
    this.emit("refresh");
    return out;
  }

  /** Migawka stanu (bez wywołań). */
  info(): ClaudeCliInfo {
    const found = this.resolved?.found ?? null;
    const path = found?.path ?? null;
    const v = this.versionOf && this.versionOf.path === path ? this.versionOf : null;
    const a = this.auth && this.auth.path === path ? this.auth : null;
    return {
      disabled: this.disabled,
      found: !!found,
      path,
      source: found?.source ?? null,
      version: v?.version ?? null,
      versionSource: v ? v.source : null,
      loggedIn: a?.loggedIn ?? null,
      authAt: a?.at ?? null,
      resolvedAt: this.resolved?.at ?? null,
    };
  }

  /** Słuchacz zmian (`bin`, `version`, `refresh`), np. zerowanie wyłącznika `cli-protocol` (D1-34). */
  onChange(cb: (why: ClaudeCliChange) => void): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  private emit(why: ClaudeCliChange): void {
    for (const cb of [...this.listeners]) {
      try { cb(why); } catch {}
    }
  }
}
