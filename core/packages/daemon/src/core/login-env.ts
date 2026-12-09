/** Środowisko z powłoki logowania (spec D1 v2 §5.1, D1-21; K0-03, K0-03a, K0-03b, K0-03d, K0-19).
 *
 *  Demon pod moduleONE.app (proces potomny aplikacji GUI) nie widzi zmiennych z `.zprofile`/`.zshenv`,
 *  a zadania `claude -p`, wyszukiwanie `claude` (K0-19) i `claude auth status` potrzebują tych samych
 *  narzędzi i ustawień co Terminal. Sonda: `/bin/zsh -lc` ze stdin z `/dev/null`, stderr odrzucony,
 *  znacznik początku przed `/usr/bin/env -0` i znacznik końca po nim (oba losowe, podane jako
 *  argumenty pozycyjne — bez cytowania w skrypcie). Śmieci z profilu przed znacznikiem i wyjście
 *  `.zlogout` po znaczniku końca są pomijane; wynik jest gotowy w chwili, gdy przyjdzie znacznik końca.
 *
 *  Limit 3 s (`LOGIN_ENV_TIMEOUT_MS`): po nim cała grupa procesów powłoki dostaje SIGKILL (proces
 *  w tle uruchomiony z profilu nie trzyma rury), wynik = `timeout`. Pamięć 30 s (`LOGIN_ENV_CACHE_MS`)
 *  — także dla porażki, żeby każde `POST /api/tasks` nie czekało 3 s na zepsuty profil; `refresh()`
 *  czyści pamięć (kreator po instalacji Claude Code, `POST /api/tasks/rescan`).
 *
 *  Lista dozwolona K0-03b (`isLoginEnvKey`; K0-03d: lustro `LoginEnvPolicy` aplikacji macOS,
 *  `MOCore/Config/LoginShellParse.swift`): `HOME LANG PATH USER TMPDIR SHELL CLAUDE_CONFIG_DIR ANTHROPIC_*
 *  CLAUDE_CODE_* AWS_* HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy`; nigdy `NODE_OPTIONS`,
 *  `NODE_PATH`, `DYLD_*`. Zawsze odpadają `CLAUDE_CODE_ENTRYPOINT` i `CLAUDECODE` (`LOGIN_ENV_DROP`, K0-03b:
 *  mogłyby pochodzić z zewnętrznej sesji Claude, z której uruchomiono demona; CLI ustawia własny
 *  `CLAUDE_CODE_ENTRYPOINT`, a odziedziczone `cli` zrobiłoby z zadania sesję interaktywną dla bramki rutyn
 *  K0-25, K0-18). Powłoka sondy startuje z tej samej listy wziętej z env demona plus tożsamość (`USER`,
 *  `LOGNAME`, `SHELL`, `TMPDIR`; `LOGNAME` tylko dla powłoki, nie trafia do wyniku), więc wynik to profil
 *  użytkownika, nie śmieci terminala, z którego ktoś uruchomił demona (`CLAUDECODE`, `TERM_*`, `NODE_OPTIONS`).
 *
 *  Pusty wynik (K0-03b, jak `LoginShellFallback.empty` aplikacji): znaczniki są, ale między nimi nie ma ani
 *  jednego wpisu `KLUCZ=wartość\0` (np. `env` bez `-0` na starszym macOS) — porażka `empty` z ostrzeżeniem
 *  w logu, a `childEnv` bierze zapas (env demona po filtrze, `HOME`/`LANG` demona, PATH z `pathWithFallback`),
 *  nigdy cichy sukces z pustym środowiskiem. Liczą się tylko wpisy zakończone `\0` (tak pisze `env -0`), więc
 *  wyjście rozdzielone nowymi liniami nie skleja się w jedną zmienną. Wpisy, które są, ale żaden nie przechodzi
 *  listy, to nadal sukces (jak w aplikacji: pusty dopiero po filtrze ≠ `empty`).
 *
 *  `loginShellVar(name)` (spec D5 v2 D5-21, WP1-C8): jedna zmienna z tej samej powłoki, bez pamięci i bez
 *  listy dozwolonej — `dockd hooks install|status` czyta tak `CLAUDE_CONFIG_DIR` dla ostrzeżenia
 *  `claude-config-dir`, gdy nie ma go w env procesu.
 *
 *  `runBounded` (wspólne z `claude-cli.ts`): asynchroniczny `spawn` we własnej grupie procesów, stdin
 *  `/dev/null`, stderr odrzucony (bywa treścią), limit czasu i rozmiaru stdout, SIGKILL grupy. Zapadka
 *  `sync-spawn.test.ts`: w tym pliku żadnych synchronicznych wywołań procesów. Logi: klasy i liczby,
 *  nigdy wartości zmiennych ani wyjście powłoki. */
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { dirname, isAbsolute } from "node:path";
import { errorClass, type LogFields } from "../logger";

/** Powłoka logowania macOS (K0-03). */
export const LOGIN_SHELL = "/bin/zsh";
/** Limit sondy powłoki logowania (K0-03, spec D1-21). */
export const LOGIN_ENV_TIMEOUT_MS = 3000;
/** Pamięć wyniku sondy (K0-19, spec D1-21). */
export const LOGIN_ENV_CACHE_MS = 30_000;
/** Górna granica wyjścia sondy; większe = błąd `too-big` (środowisko to kilka KB). */
export const LOGIN_ENV_MAX_BYTES = 512 * 1024;
/** Po wyjściu procesu tyle ms na zamknięcie stdout (wnuk trzymający rurę nie blokuje wyniku). */
const EXIT_GRACE_MS = 200;

/** Zmienne dozwolone dosłownie (K0-03b = K0-03a + `USER TMPDIR SHELL`; `LoginEnvPolicy.keys` aplikacji). */
export const LOGIN_ENV_KEYS = [
  "HOME", "LANG", "PATH", "USER", "TMPDIR", "SHELL", "CLAUDE_CONFIG_DIR",
  "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
  // Wyłączniki telemetrii: zmienna dopisana do profilu powłoki dociera do usługi.
  "MO_TELEMETRY", "MODULAROS_TELEMETRY_DISABLED", "DO_NOT_TRACK",
] as const;
/** Przedrostki dozwolone (K0-03a, K0-03b). */
export const LOGIN_ENV_PREFIXES = ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_"] as const;
/** Zawsze usuwane, także gdy pasują do przedrostka (K0-03b; `LoginEnvPolicy.drop` aplikacji). */
export const LOGIN_ENV_DROP = ["CLAUDE_CODE_ENTRYPOINT", "CLAUDECODE"] as const;
/** Tożsamość potrzebna powłoce logowania sondy. `USER`, `SHELL`, `TMPDIR` są też na liście K0-03b;
 *  `LOGNAME` wyłącznie dla powłoki — nie trafia do wyniku. */
const SHELL_IDENTITY_KEYS = ["USER", "LOGNAME", "SHELL", "TMPDIR"] as const;
/** Ostatni zapas PATH (D1-21), poprzedzony katalogiem binarki, gdy jest znana. */
export const FALLBACK_PATH_DIRS = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] as const;

const KEYS = new Set<string>(LOGIN_ENV_KEYS);
const DROP = new Set<string>(LOGIN_ENV_DROP);
/** Nazwa zmiennej środowiska w postaci, którą przyjmuje powłoka. */
const ENV_NAME_RE = /^[A-Za-z_][A-Za-z0-9_]*$/;
const NEVER_RE = /^(NODE_OPTIONS|NODE_PATH|DYLD_.*)$/;

export type Env = Record<string, string>;
type EnvInput = Record<string, string | undefined> | NodeJS.ProcessEnv;

/** Czy zmienna przechodzi listę dozwoloną K0-03b (z wyjątkiem `LOGIN_ENV_DROP`). */
export function isLoginEnvKey(name: string): boolean {
  if (!ENV_NAME_RE.test(name) || NEVER_RE.test(name) || DROP.has(name)) return false;
  return KEYS.has(name) || LOGIN_ENV_PREFIXES.some((p) => name.startsWith(p) && name.length > p.length);
}

/** Tylko zmienne z listy K0-03b, z niepustą nazwą i wartością tekstową (wartość pusta zostaje). */
export function filterLoginEnv(env: EnvInput): Env {
  const out: Env = {};
  for (const [k, v] of Object.entries(env)) if (typeof v === "string" && isLoginEnvKey(k)) out[k] = v;
  return out;
}

/** Env, z którym startuje powłoka sondy: lista K0-03b z env demona + tożsamość użytkownika. */
export function probeBaseEnv(env: EnvInput): Env {
  const out = filterLoginEnv(env);
  for (const k of SHELL_IDENTITY_KEYS) {
    const v = env[k];
    if (typeof v === "string" && v) out[k] = v;
  }
  return out;
}

/** PATH z zapasami D1-21: wynik powłoki logowania → `PATH` demona → `dirname(bin)` + stałe katalogi. */
export function pathWithFallback(loginPath: string | null | undefined, envPath: string | null | undefined, bin?: string | null): string {
  if (loginPath) return loginPath;
  if (envPath) return envPath;
  const dirs: string[] = [];
  if (bin && isAbsolute(bin)) dirs.push(dirname(bin));
  for (const d of FALLBACK_PATH_DIRS) if (!dirs.includes(d)) dirs.push(d);
  return dirs.join(":");
}

// ── uruchamianie procesu z limitami (wspólne z claude-cli.ts) ──────────────────────────────────────

export interface RunOptions {
  timeoutMs: number;
  env: Env;
  cwd?: string;
  /** Górna granica stdout; po przekroczeniu grupa dostaje SIGKILL, wynik ma `truncated: true`. */
  maxBytes?: number;
  /** Zakończ, gdy stdout zawiera ten ciąg (proces kończy się sam; jego dalsze wyjście jest pomijane). */
  until?: Buffer;
}

export interface RunResult {
  /** Kod wyjścia; `null` przy sygnale, błędzie uruchomienia, limicie czasu albo zakończeniu po `until`. */
  code: number | null;
  signal: string | null;
  stdout: Buffer;
  timedOut: boolean;
  truncated: boolean;
  /** Wynik oddany po znalezieniu `until`, przed wyjściem procesu. */
  matched: boolean;
  /** Klasa błędu uruchomienia (`ENOENT`, `EACCES`…), nigdy komunikat. */
  error: string | null;
}

/** Wstrzykiwalny odpowiednik `runBounded` (testy: atrapa zamiast prawdziwej powłoki i `claude`). */
export type Runner = (file: string, args: readonly string[], opts: RunOptions) => Promise<RunResult>;

/** Asynchroniczne uruchomienie z limitem czasu i rozmiaru (stdin `/dev/null`, stderr odrzucony). Nie rzuca. */
export function runBounded(file: string, args: readonly string[], opts: RunOptions): Promise<RunResult> {
  return new Promise<RunResult>((resolve) => {
    const max = opts.maxBytes ?? LOGIN_ENV_MAX_BYTES;
    const chunks: Buffer[] = [];
    let size = 0;
    let code: number | null = null;
    let signal: string | null = null;
    let exited = false;
    let done = false;
    let grace: NodeJS.Timeout | null = null;
    let child: ReturnType<typeof spawn>;
    try {
      child = spawn(file, [...args], {
        cwd: opts.cwd, env: opts.env, stdio: ["ignore", "pipe", "ignore"], detached: true, windowsHide: true,
      });
    } catch (e) {
      resolve({ code: null, signal: null, stdout: Buffer.alloc(0), timedOut: false, truncated: false, matched: false, error: errorClass(e) });
      return;
    }
    const killGroup = () => {
      const pid = child.pid;
      if (pid === undefined) return;
      try { process.kill(-pid, "SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch {} }
    };
    const finish = (extra: Partial<RunResult>) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      if (grace) clearTimeout(grace);
      child.stdout?.removeAllListeners("data");
      child.stdout?.on("error", () => undefined);
      child.stdout?.destroy();
      if (!exited) {
        child.unref();
        // Wynik po `until`: proces kończy się sam; jeśli nie zdąży w limicie (zawieszony `.zlogout`), SIGKILL grupy.
        if (extra.matched) {
          const reaper = setTimeout(killGroup, opts.timeoutMs);
          reaper.unref?.();
          child.once("exit", () => clearTimeout(reaper));
        }
      }
      resolve({
        code: extra.matched || extra.timedOut || extra.truncated ? null : code,
        signal, stdout: Buffer.concat(chunks), timedOut: false, truncated: false, matched: false, error: null, ...extra,
      });
    };
    const timer = setTimeout(() => { killGroup(); finish({ timedOut: true }); }, opts.timeoutMs);
    timer.unref?.();
    child.on("error", (e) => finish({ error: errorClass(e) }));
    child.stdout?.on("error", () => undefined);
    child.stdout?.on("data", (chunk: Buffer) => {
      if (done) return;
      size += chunk.length;
      if (size > max) {
        const room = max - (size - chunk.length);
        if (room > 0) chunks.push(chunk.subarray(0, room));
        killGroup();
        finish({ truncated: true });
        return;
      }
      chunks.push(chunk);
      if (opts.until && Buffer.concat(chunks).includes(opts.until)) finish({ matched: true });
    });
    child.stdout?.on("close", () => { if (exited) finish({}); });
    child.on("exit", (c, s) => {
      exited = true;
      code = c;
      signal = s;
      if (child.stdout?.readableEnded || child.stdout?.destroyed || !child.stdout) { finish({}); return; }
      grace = setTimeout(() => finish({}), EXIT_GRACE_MS);
      grace.unref?.();
    });
  });
}

// ── sonda powłoki logowania ───────────────────────────────────────────────────────────────────────

/** `empty` (K0-03b): znaczniki są, ale `env -0` nie dało ani jednego wpisu — zapas z ostrzeżeniem. */
export type LoginEnvFailure = "timeout" | "spawn" | "exit" | "no-marker" | "too-big" | "empty";

export type LoginEnvProbe =
  | { ok: true; env: Env; ms: number; at: number }
  | { ok: false; reason: LoginEnvFailure; ms: number; at: number };

export interface LoginEnvOptions {
  /** Domyślnie `/bin/zsh` (K0-03); testy podają atrapę. */
  shell?: string;
  timeoutMs?: number;
  cacheMs?: number;
  /** Env demona: źródło bazy sondy (`probeBaseEnv`) i zapasów PATH/HOME/LANG. Domyślnie `process.env`. */
  env?: () => EnvInput;
  run?: Runner;
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
}

/** Skrypt sondy: znacznik `$1`, środowisko rozdzielone NUL-ami, znacznik `$2`. */
const PROBE_SCRIPT = `printf '%s' "$1"; /usr/bin/env -0; printf '%s' "$2"`;

/** Treść między znacznikami jako wszystkie wpisy `env -0` (przed listą K0-03b); `null`, gdy brak któregoś
 *  znacznika. Liczą się wyłącznie wpisy zakończone `\0` (fragment po ostatnim `\0` albo całość bez `\0` nie
 *  jest wpisem — `env` bez `-0` daje `{}`, nie jedną sklejoną zmienną); wpisy bez `=` albo z nazwą, której
 *  nie przyjmuje powłoka, odpadają. `{}` = „pusty wynik” (`probeLoginEnv` → `empty`). Jak `LoginShellParse.parse`
 *  aplikacji. */
export function parseLoginEnvEntries(stdout: Buffer, start: string, end: string): Env | null {
  const s = stdout.indexOf(start);
  if (s < 0) return null;
  const from = s + Buffer.byteLength(start);
  const e = stdout.indexOf(end, from);
  if (e < 0) return null;
  const between = stdout.subarray(from, e);
  const last = between.lastIndexOf(0);
  const raw: Env = {};
  if (last < 0) return raw;
  for (const entry of between.subarray(0, last).toString("utf8").split("\0")) {
    const eq = entry.indexOf("=");
    if (eq <= 0 || !ENV_NAME_RE.test(entry.slice(0, eq))) continue;
    raw[entry.slice(0, eq)] = entry.slice(eq + 1);
  }
  return raw;
}

/** Treść między znacznikami → zmienne z listy K0-03b; `null`, gdy brak któregoś znacznika. */
export function parseLoginEnvOutput(stdout: Buffer, start: string, end: string): Env | null {
  const raw = parseLoginEnvEntries(stdout, start, end);
  return raw ? filterLoginEnv(raw) : null;
}

/** Jedna sonda powłoki logowania, bez pamięci. Nie rzuca. */
export async function probeLoginEnv(opts: LoginEnvOptions = {}): Promise<LoginEnvProbe> {
  const now = opts.now ?? Date.now;
  const started = now();
  const nonce = randomBytes(8).toString("hex");
  const start = `__MC_LOGIN_ENV_${nonce}_START__`;
  const end = `__MC_LOGIN_ENV_${nonce}_END__`;
  const base = probeBaseEnv((opts.env ?? (() => process.env))());
  const run = opts.run ?? runBounded;
  const r = await run(opts.shell ?? LOGIN_SHELL, ["-lc", PROBE_SCRIPT, "zsh", start, end], {
    timeoutMs: opts.timeoutMs ?? LOGIN_ENV_TIMEOUT_MS, env: base, cwd: base.HOME, maxBytes: LOGIN_ENV_MAX_BYTES, until: Buffer.from(end),
  });
  const ms = Math.max(0, now() - started);
  const at = now();
  const raw = r.truncated ? null : parseLoginEnvEntries(r.stdout, start, end);
  if (raw && Object.keys(raw).length > 0) return { ok: true, env: filterLoginEnv(raw), ms, at };
  // Znaczniki bez ani jednego wpisu = `empty` (K0-03b): zapas z ostrzeżeniem, nie sukces z pustym env.
  const reason: LoginEnvFailure = raw ? "empty"
    : r.error ? "spawn" : r.timedOut ? "timeout" : r.truncated ? "too-big" : r.code !== 0 ? "exit" : "no-marker";
  return { ok: false, reason, ms, at };
}

// ── jedna zmienna z powłoki logowania (spec D5 v2 D5-21, §4.1; K0-15, K0-15d) ─────────────────────

export interface LoginShellVarOptions {
  /** Domyślnie `/bin/zsh` (K0-03); testy podają atrapę. */
  shell?: string;
  /** Domyślnie 3 s (`LOGIN_ENV_TIMEOUT_MS`, D5-21). */
  timeoutMs?: number;
  /** Env, z którego startuje powłoka (`probeBaseEnv`: lista K0-03a + tożsamość); domyślnie `process.env`.
   *  `dockd hooks` podaje env swojego procesu, więc `HOME` piaskownicy testu = profil piaskownicy. */
  env?: EnvInput;
  run?: Runner;
}

/** Skrypt: znacznik `$1`, wartość zmiennej `$3` tak, jak zobaczy ją proces potomny (`printenv`: tylko
 *  eksportowane — Claude Code nie widzi zmiennej powłoki bez `export`), znacznik `$2`. Nazwa idzie
 *  argumentem pozycyjnym, nie tekstem skryptu (bez cytowania i wstrzyknięć). `printenv` kończy wartość `\n`;
 *  brak zmiennej = nic między znacznikami. */
const VAR_SCRIPT = `printf '%s' "$1"; /usr/bin/printenv "$3"; printf '%s' "$2"`;

/** Treść między znacznikami → wartość (bez jednego końcowego `\n` z `printenv`) albo `null` (brak zmiennej,
 *  brak znacznika). */
export function parseLoginShellVar(stdout: Buffer, start: string, end: string): string | null {
  const s = stdout.indexOf(start);
  if (s < 0) return null;
  const from = s + Buffer.byteLength(start);
  const e = stdout.indexOf(end, from);
  if (e < 0) return null;
  const raw = stdout.subarray(from, e).toString("utf8");
  if (raw === "") return null;
  return raw.endsWith("\n") ? raw.slice(0, -1) : raw;
}

/** Wartość jednej zmiennej środowiska z powłoki logowania (`/bin/zsh -lc`, stdin `/dev/null`, limit 3 s,
 *  SIGKILL grupy po limicie) — dla ostrzeżenia `claude-config-dir` w `dockd hooks install|status` (D5-21:
 *  aplikacja GUI nie widzi zmiennych z profilu). `null`: zmiennej nie ma, zła nazwa, powłoka nie odpowiedziała
 *  (czas, błąd uruchomienia, brak znacznika, za duże wyjście). Nie rzuca. Bez pamięci — CLI pyta raz na
 *  wywołanie. Wartość nie trafia do logów (wołający decyduje, co z nią zrobić). */
export async function loginShellVar(name: string, opts: LoginShellVarOptions = {}): Promise<string | null> {
  if (!ENV_NAME_RE.test(name)) return null;
  const nonce = randomBytes(8).toString("hex");
  const start = `__MC_LOGIN_VAR_${nonce}_START__`;
  const end = `__MC_LOGIN_VAR_${nonce}_END__`;
  const base = probeBaseEnv(opts.env ?? process.env);
  try {
    const r = await (opts.run ?? runBounded)(opts.shell ?? LOGIN_SHELL, ["-lc", VAR_SCRIPT, "zsh", start, end, name], {
      timeoutMs: opts.timeoutMs ?? LOGIN_ENV_TIMEOUT_MS, env: base, cwd: base.HOME, maxBytes: LOGIN_ENV_MAX_BYTES, until: Buffer.from(end),
    });
    return r.truncated ? null : parseLoginShellVar(r.stdout, start, end);
  } catch {
    return null;
  }
}

/** Sonda powłoki logowania z pamięcią 30 s i jednym wywołaniem naraz. */
export class LoginEnv {
  private cached: LoginEnvProbe | null = null;
  private inflight: Promise<LoginEnvProbe> | null = null;
  private generation = 0;
  private readonly now: () => number;
  private readonly cacheMs: number;
  private readonly envOf: () => EnvInput;

  constructor(private readonly opts: LoginEnvOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.cacheMs = opts.cacheMs ?? LOGIN_ENV_CACHE_MS;
    this.envOf = opts.env ?? (() => process.env);
  }

  /** Wynik sondy (z pamięci, gdy młodszy niż 30 s). Nie rzuca. */
  get(): Promise<LoginEnvProbe> {
    if (this.cached && this.now() - this.cached.at < this.cacheMs) return Promise.resolve(this.cached);
    if (this.inflight) return this.inflight;
    const gen = this.generation;
    const p = probeLoginEnv({ ...this.opts, now: this.now }).then((r) => {
      if (gen === this.generation) {
        this.cached = r;
        // Porażka (w tym `empty`, K0-03b) = ostrzeżenie: zadania dostają zapas z env demona, nie profil użytkownika.
        this.opts.log?.("login-env.probe", r.ok
          ? { ok: true, ms: r.ms, keys: Object.keys(r.env).length }
          : { ok: false, reason: r.reason, ms: r.ms, warn: "fallback" });
      }
      return r;
    }).finally(() => { if (this.inflight === p) this.inflight = null; });
    this.inflight = p;
    return p;
  }

  /** Ostatni wynik bez uruchamiania sondy (`null` przed pierwszą). */
  peek(): LoginEnvProbe | null {
    return this.cached;
  }

  /** Czyści pamięć; następne `get()` uruchamia nową sondę. */
  refresh(): void {
    this.generation++;
    this.cached = null;
    this.inflight = null;
  }

  /** PATH z powłoki logowania albo `null` (porażka sondy albo brak PATH w wyniku). */
  async path(): Promise<string | null> {
    const r = await this.get();
    return r.ok && r.env.PATH ? r.env.PATH : null;
  }

  /** Env procesu potomnego (zadanie, `claude --version`, `claude auth status`; spec D1-21): lista K0-03b
   *  z powłoki logowania, a przy jej porażce (także pustym wyniku `empty`) z env demona; `HOME`/`LANG` z env
   *  demona, gdy profil ich nie dał; PATH z zapasami `pathWithFallback`. Bez zmiennych spoza listy
   *  (wywołujący dokłada swoje). */
  async childEnv(bin?: string | null): Promise<Env> {
    const r = await this.get();
    const own = this.envOf();
    const out: Env = r.ok ? { ...r.env } : filterLoginEnv(own);
    for (const k of ["HOME", "LANG"] as const) {
      const v = own[k];
      if (out[k] === undefined && typeof v === "string" && v) out[k] = v;
    }
    out.PATH = pathWithFallback(r.ok ? r.env.PATH : null, typeof own.PATH === "string" ? own.PATH : null, bin);
    return out;
  }
}
