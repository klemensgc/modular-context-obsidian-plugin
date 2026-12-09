/** Bramka sesji rutyn i projekt wpisu (spec D2 v2 §3.6 = R22, §3.7 = R23; K0-25, K0-25a, K0-25c,
 *  K0-28a; pakiet WP1-E3 = R-a3).
 *
 *  Do historii rutyn (`RoutineHistory`, `src:"hook"`) wchodzi wyłącznie polecenie z sesji Claude Code,
 *  która jest (a) znana z innego źródła niż samo to polecenie, (b) interaktywna i (c) świeża:
 *
 *  1. `owns(sid)` (zadanie D1, od nadania `sid` do 48 h po końcu zadania, K0-28a) → `task-owned`.
 *  2. Brak `SessionStart` z shima dla `sid` (mapa startów): czekaj ≤60 s, potem **`unverified`**
 *     (zmyślony `sid`, sesja sprzed startu demona, shim bez `SessionStart`). Rekord `SessionStore`
 *     założony przez samo zdarzenie `prompt` (`state.ts:313`) nie jest dowodem; rekord z `proc.sync`/
 *     `cli.sync` (K0-25a) też nie przepuszcza bez startu, bo pkt 3 wymaga `SessionStart.source`.
 *  3. Ostatni start ma `source ∉ {startup, clear}` (`resume`, `fork`, `compact`, a także brak albo
 *     nieznana wartość — fail-closed) → **`continued`**.
 *  4. `entrypoint === "cli"` (env `CLAUDE_CODE_ENTRYPOINT` przez shim, K0-15) → przepuszczone.
 *  5. `entrypoint` niepusty i różny od `cli` (`claude -p`, Agent SDK, IDE) → **`non-interactive`**.
 *  6. `entrypoint === null` (shim bez K0-15): przy włączonym zapasie `GATE_KIND_FALLBACK` (domyślnie
 *     **wyłączony** do wyniku sondy S-D2-4) i `rec.kind === "interactive"` z `cli.sync` → przepuszczone;
 *     inaczej czekaj ≤60 s, potem **`non-interactive`**.
 *
 *  Zmienne `TERM_PROGRAM`, `TERM_SESSION_ID`, `MC_TERMINAL_ID` i `tty` nie są dowodem interaktywności
 *  (dziedziczy je każdy skrypt w terminalu). Bramka nie chroni przed lokalnym procesem, który podrobi oba
 *  zdarzenia — tę klasę zamykają pełny podgląd przed zatwierdzeniem (R25), guard na `approve`/`run` (R16)
 *  i własny `mode` rutyny (R26).
 *
 *  Pamięć (RAM, nigdy na dysk): mapa startów `sid → {at, source, entrypoint, transcriptDir}` (najnowszy
 *  start nadpisuje, TTL 48 h, ≤2000) i bufor oczekujących — tylko pierwsze polecenie danego `sid`, ≤50
 *  pozycji i ≤4 Mi znaków łącznie (nadmiar → `flood`), każda ≤60 s. Rozstrzygnięcie przy poleceniu, przy
 *  `SessionStart` dla `sid` z bufora i co 5 s timerem `unref`, który działa tylko przy niepustym buforze.
 *  `routines.enabled !== true` → `off`: polecenie nie jest trzymane nawet w buforze (spec §3.2 pkt 1);
 *  mapa startów (same identyfikatory i wartości `source`/`entrypoint`, bez treści) działa niezależnie,
 *  żeby sesje rozpoczęte przed włączeniem dało się zweryfikować. Po restarcie demona mapa jest pusta —
 *  pierwsze polecenie sesji sprzed restartu przepada jako `unverified` (świadomy koszt, spec §3.6).
 *
 *  `projectOf(cwd)` (§3.7, `ProjectResolver` dla `RoutineHistory`): `realpath(cwd)` (błąd → `neutral`)
 *  → najdłuższy prefiks z rejestru D1 (`projects.idOf`) → korzeń git (pierwszy przodek z `.git`, szukany
 *  najwyżej do `$HOME` wyłącznie; pamięć `katalog → korzeń|null` ≤500 pozycji, TTL 10 min) → sam `cwd`;
 *  korzeń przechodzi walidację rejestru D1 (`validateProjectDir`, K0-24/K0-24a, bez własnej listy) —
 *  odmowa → `not-a-project`; `projectId` = id z rejestru albo `projectIdFor(root)` (D1).
 *
 *  Poufność (§3.5): logi niosą wyłącznie klasy (`routines.gate {cls}`), nigdy tekst, `sid`, `cwd` ani
 *  ścieżki; tekst polecenia żyje tylko w buforze i znika z niego przy każdym rozstrzygnięciu. */
import { realpath as fsRealpath, stat as fsStat } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, resolve as resolvePath } from "node:path";
import type { LogFields } from "../logger";
import type { HookPrompt, HookSessionStart } from "./hook-intake";
import { isWithin, projectIdFor, validateProjectDir, type ProjectDirCheck } from "./projects";
import type { ProjectResolution, ProjectResolver, RecordInput } from "./routine-history";

// ── Stałe (spec D2 §3.6, §3.7) ─────────────────────────────────────────────────────────────

/** Zapas `rec.kind === "interactive"` (cli.sync) przy starcie bez `entrypoint`: wyłączony, dopóki sonda
 *  S-D2-4 (R-P9) nie pokaże, że `claude agents --json --all` nie zgłasza sesji `claude -p` jako
 *  interaktywnych. Włączenie = zmiana tej stałej po wpisie wyniku sondy (pakiet R-a3). */
export const GATE_KIND_FALLBACK = false;
/** Wartość `CLAUDE_CODE_ENTRYPOINT` sesji interaktywnej w terminalu (K0-25, dosłownie). */
export const GATE_INTERACTIVE_ENTRYPOINT = "cli";
/** `SessionStart.source` świeżej sesji (K0-25); reszta → `continued`. */
export const GATE_FRESH_SOURCES: ReadonlySet<string> = new Set(["startup", "clear"]);
/** Najdłuższe czekanie polecenia na rozstrzygnięcie. */
export const GATE_WAIT_MS = 60_000;
/** Okres timera bufora (działa tylko przy niepustym buforze). */
export const GATE_TICK_MS = 5_000;
/** Pojemność bufora oczekujących (nadmiar → `flood`). */
export const GATE_PENDING_MAX = 50;
/** Łączna długość tekstów w buforze (znaki UTF-16); ciało hooka ma ≤4 MB, bufor 50 × 4 MB nie wchodzi
 *  w grę. Tekst nie jest przycinany przed historią: filtr sekretów działa na całym poleceniu (R6). */
export const GATE_PENDING_MAX_CHARS = 4 * 1024 * 1024;
/** Mapa startów: TTL i pojemność (nadmiar od najstarszych). */
export const GATE_STARTS_TTL_MS = 48 * 3_600_000;
export const GATE_STARTS_MAX = 2000;
/** Pamięć korzeni git: pojemność i TTL. */
export const GATE_GIT_CACHE_MAX = 500;
export const GATE_GIT_CACHE_TTL_MS = 10 * 60_000;

const SID_RE = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;
const PATH_MAX = 8192;
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

// ── Typy ────────────────────────────────────────────────────────────────────────────────────

/** Wynik bramki dla polecenia: przepuszczone albo klasa odrzucenia (spec §3.2 pkt 2–3). */
export type GateVerdict = "pass" | "task-owned" | "unverified" | "continued" | "non-interactive";
/** Klasy odrzuceń liczone przez bramkę (`stats().skipped`). `not-first` = drugie polecenie sesji,
 *  która czeka w buforze albo ma już wpis w historii (R1); `off` = `routines.enabled !== true`. */
export type GateSkip = Exclude<GateVerdict, "pass"> | "not-first" | "flood" | "off";

export interface GateStart {
  /** Czas odbioru przez bramkę (ms) — od niego liczy się TTL. */
  readonly at: number;
  readonly source: string | null;
  readonly entrypoint: string | null;
  /** `dirname(dirname(transcriptPath))` — katalog `projects` konfiguracji Claude Code (R34). */
  readonly transcriptDir: string | null;
}

/** Fragment `SessionRec` potrzebny zapasowi (pole `kind` z `cli.sync`). */
export interface GateSessionRec { readonly kind: string | null }

/** Fragment rejestru projektów D1 (`ProjectRegistry` pasuje strukturalnie). */
export interface GateProjects {
  /** Najdłuższy zarejestrowany prefiks (granica segmentu); argument po `realpath`. */
  idOf(path: string): string | null;
  resolve(id: string): { readonly cwd: string } | null;
  /** Walidacja K0-24 (ta sama co `POST /api/projects/add`); wynik `path` = `realpath`. */
  validate(cwd: string): Promise<ProjectDirCheck>;
}

/** Strona rutyn widziana przez serwer (`DockServerHooks.routines`, spec D2 §3.1 DECYZJA): serwer woła
 *  ją leniwie z callbacków `HookIntake`. Implementuje `RoutineService` (WP1-E10), który przekazuje do
 *  `RoutineGate.onPrompt`/`onSessionStart`; WP1-E11 dokłada `badge()`/`health()`. */
export interface RoutineIntakeHooks {
  onHookPrompt(p: HookPrompt): void;
  onHookSessionStart(s: HookSessionStart): void;
}

export interface GateStats {
  /** Polecenia w buforze. */
  readonly pending: number;
  /** Pozycje mapy startów. */
  readonly starts: number;
  /** Polecenia przekazane do historii. */
  readonly passed: number;
  readonly skipped: Readonly<Partial<Record<GateSkip, number>>>;
}

export interface RoutineGateOptions {
  /** `routines.enabled === true` (K0-13); wyjątek = wyłączone. */
  enabled: () => boolean;
  /** Przepuszczone polecenie → historia (`RoutineHistory.record`); wyjątek i odrzucona obietnica są
   *  połykane (bramka nie zależy od wyniku zapisu). */
  admit: (input: RecordInput) => unknown;
  /** `tasks.owns(sid)` D1 (K0-28a); brak = żadna sesja nie należy do zadania; wyjątek = nie należy. */
  owns?: (sid: string) => boolean;
  /** Rekord `SessionStore` (zapas `GATE_KIND_FALLBACK`); wyjątek = brak rekordu. */
  sessionRec?: (sid: string) => GateSessionRec | null | undefined;
  /** Sesja ma już wpis w historii (`RoutineHistory.hasSid`, R1): dalsze polecenia nie są buforowane. */
  recorded?: (sid: string) => boolean;
  /** Rejestr projektów D1 (leniwie); brak = walidacja `validateProjectDir` z `home`/`exclude`. */
  projects?: () => GateProjects | null | undefined;
  /** `$HOME` (domyślnie `process.env.HOME`, potem `os.homedir()`): granica szukania korzenia git. */
  home?: string;
  /** Dodatkowe katalogi wykluczone przy walidacji bez rejestru (np. `paths.dir`). */
  exclude?: readonly string[];
  /** Nadpisanie `GATE_KIND_FALLBACK`. */
  kindFallback?: boolean;
  now?: () => number;
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy. */
  waitMs?: number;
  tickMs?: number;
  realpath?: (path: string) => Promise<string>;
  stat?: (path: string) => Promise<unknown>;
}

interface Pending {
  readonly at: number;
  readonly cwd: string;
  readonly text: string;
  /** Czas bramki, po którym brak rozstrzygnięcia daje klasę końcową. */
  readonly deadline: number;
}

const NEUTRAL: ProjectResolution = Object.freeze({ ok: false, cls: "neutral" }) as ProjectResolution;
const NOT_A_PROJECT: ProjectResolution = Object.freeze({ ok: false, cls: "not-a-project" }) as ProjectResolution;

function validSid(sid: unknown): sid is string {
  return typeof sid === "string" && SID_RE.test(sid);
}

/** Katalog transkryptów z `transcript_path` (`<projects>/<katalog cwd>/<sid>.jsonl` → `<projects>`). */
export function transcriptDirOf(transcriptPath: string | null | undefined): string | null {
  if (typeof transcriptPath !== "string" || !transcriptPath.endsWith(".jsonl")) return null;
  if (transcriptPath.length > PATH_MAX || CONTROL.test(transcriptPath) || !isAbsolute(transcriptPath)) return null;
  const dir = dirname(dirname(resolvePath(transcriptPath)));
  return dir === "/" ? null : dir;
}

// ── RoutineGate ─────────────────────────────────────────────────────────────────────────────

export class RoutineGate {
  private readonly opts: RoutineGateOptions;
  private readonly now: () => number;
  private readonly log: (event: string, fields?: LogFields) => void;
  private readonly waitMs: number;
  private readonly tickMs: number;
  private readonly kindFallback: boolean;
  private readonly home: string;
  private readonly realpath: (path: string) => Promise<string>;
  private readonly statOf: (path: string) => Promise<unknown>;

  private readonly starts = new Map<string, GateStart>();
  private readonly pending = new Map<string, Pending>();
  private pendingChars = 0;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private lastTranscriptDir: string | null = null;
  private realHome: Promise<string> | null = null;
  private readonly gitCache = new Map<string, { root: string | null; at: number }>();
  private passed = 0;
  private readonly skipped: Partial<Record<GateSkip, number>> = {};
  private closed = false;

  constructor(opts: RoutineGateOptions) {
    this.opts = opts;
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
    this.waitMs = opts.waitMs ?? GATE_WAIT_MS;
    this.tickMs = opts.tickMs ?? GATE_TICK_MS;
    this.kindFallback = opts.kindFallback ?? GATE_KIND_FALLBACK;
    this.home = opts.home ?? process.env.HOME ?? homedir();
    this.realpath = opts.realpath ?? fsRealpath;
    this.statOf = opts.stat ?? fsStat;
  }

  // ── Wejścia z HookIntake ──────────────────────────────────────────────────────────────────

  /** `SessionStart` przez shim (`HookIntake.onSessionStart`): najnowszy start nadpisuje poprzedni;
   *  polecenie tej sesji czekające w buforze jest rozstrzygane od razu. */
  onSessionStart(s: HookSessionStart): void {
    if (this.closed || !s || !validSid(s.sid)) return;
    const now = this.now();
    const start: GateStart = {
      at: now,
      source: typeof s.source === "string" ? s.source : null,
      entrypoint: typeof s.entrypoint === "string" && s.entrypoint ? s.entrypoint : null,
      transcriptDir: transcriptDirOf(s.transcriptPath),
    };
    this.starts.delete(s.sid);
    this.starts.set(s.sid, start);
    this.pruneStarts(now);
    if (start.entrypoint === GATE_INTERACTIVE_ENTRYPOINT && start.transcriptDir) this.lastTranscriptDir = start.transcriptDir;
    const waiting = this.pending.get(s.sid);
    if (waiting) {
      if (!this.isEnabled()) this.dropAllPending();
      else this.resolvePending(s.sid, waiting, now);
    }
  }

  /** `UserPromptSubmit` z `/hook/observe` (`HookIntake.onPrompt`). */
  onPrompt(p: HookPrompt): void {
    if (this.closed || !p || !validSid(p.sid) || typeof p.text !== "string") return;
    // Spec §3.2 pkt 1: przy wyłączonych rutynach nic nie zostaje w pamięci, także w buforze.
    if (!this.isEnabled()) { this.count("off"); return; }
    const sid = p.sid;
    if (this.ownsSafe(sid)) { this.count("task-owned"); return; }
    // R1: sesja z wpisem w historii albo z poleceniem w buforze — to nie jest jej pierwsze polecenie.
    if (this.recordedSafe(sid) || this.pending.has(sid)) { this.count("not-first"); return; }
    const now = this.now();
    const item: Pending = {
      at: typeof p.at === "number" && Number.isFinite(p.at) && p.at > 0 ? p.at : now,
      cwd: typeof p.cwd === "string" ? p.cwd : "",
      text: p.text,
      deadline: now + this.waitMs,
    };
    const verdict = this.verdict(sid, item.deadline, now);
    if (verdict !== "wait") { this.settle(sid, item, verdict); return; }
    if (this.pending.size >= GATE_PENDING_MAX || this.pendingChars + item.text.length > GATE_PENDING_MAX_CHARS) {
      this.count("flood");
      this.log("routines.gate", { cls: "flood" });
      return;
    }
    this.pending.set(sid, item);
    this.pendingChars += item.text.length;
    this.arm();
  }

  // ── Rozstrzyganie ─────────────────────────────────────────────────────────────────────────

  /** Wynik dla `sid` teraz (spec §3.6 pkt 1–6); `wait` = jeszcze przed `deadline` bez rozstrzygnięcia. */
  private verdict(sid: string, deadline: number, now: number): GateVerdict | "wait" {
    if (this.ownsSafe(sid)) return "task-owned";
    const expired = now >= deadline;
    const start = this.startOf(sid, now);
    if (!start) return expired ? "unverified" : "wait";
    if (start.source === null || !GATE_FRESH_SOURCES.has(start.source)) return "continued";
    if (start.entrypoint === GATE_INTERACTIVE_ENTRYPOINT) return "pass";
    if (start.entrypoint !== null) return "non-interactive";
    if (this.kindFallback && this.recKind(sid) === "interactive") return "pass";
    return expired ? "non-interactive" : "wait";
  }

  private resolvePending(sid: string, item: Pending, now: number): void {
    const verdict = this.verdict(sid, item.deadline, now);
    if (verdict === "wait") return;
    this.removePending(sid, item);
    this.settle(sid, item, verdict);
    // Klasy po czekaniu (bez tekstu i identyfikatorów); natychmiastowe odrzucenia tylko w licznikach.
    if (verdict === "unverified" || (verdict === "non-interactive" && now >= item.deadline)) this.log("routines.gate", { cls: verdict });
  }

  private settle(sid: string, item: Pending, verdict: GateVerdict): void {
    if (verdict !== "pass") { this.count(verdict); return; }
    this.passed++;
    try {
      const out = this.opts.admit({ src: "hook", sid, cwd: item.cwd, text: item.text, at: item.at });
      if (out && typeof (out as Promise<unknown>).then === "function") (out as Promise<unknown>).then(undefined, () => undefined);
    } catch { /* zapis historii jest poza bramką */ }
  }

  /** Przegląd bufora (timer co 5 s; wołany też przez testy): rozstrzyga oczekujące po czasie albo po
   *  zmianie stanu (`owns`, zapas `rec.kind`), czyści przeterminowane starty. */
  sweep(): void {
    if (this.closed) return;
    const now = this.now();
    this.pruneStarts(now);
    if (!this.isEnabled()) { this.dropAllPending(); return; }
    for (const [sid, item] of [...this.pending]) this.resolvePending(sid, item, now);
    if (this.pending.size) this.arm();
  }

  /** `setEnabled(false)` usługi rutyn: bufor znika (spec §3.4); mapa startów zostaje. */
  clear(): void {
    this.dropAllPending();
  }

  /** Zamknięcie demona: timer i bufor znikają, kolejne wejścia są ignorowane. */
  close(): void {
    this.closed = true;
    this.dropAllPending(false);
    this.starts.clear();
    this.gitCache.clear();
  }

  /** Katalog transkryptów z ostatniego startu interaktywnego (`entrypoint === "cli"`) — dla importu (R34). */
  get transcriptDir(): string | null {
    return this.lastTranscriptDir;
  }

  /** Timer bufora jest uzbrojony (testy). */
  get armed(): boolean {
    return this.timer !== null;
  }

  /** Ostatni start sesji (testy, diagnostyka); bez przedłużania TTL. */
  startFor(sid: string): GateStart | null {
    return this.startOf(sid, this.now());
  }

  stats(): GateStats {
    return { pending: this.pending.size, starts: this.starts.size, passed: this.passed, skipped: { ...this.skipped } };
  }

  // ── Projekt wpisu (§3.7) ──────────────────────────────────────────────────────────────────

  /** `ProjectResolver` dla `RoutineHistory` (pole, żeby dało się je przekazać bez `bind`). Nie rzuca. */
  readonly projectOf: ProjectResolver = async (cwd: string): Promise<ProjectResolution> => {
    if (typeof cwd !== "string" || !cwd || cwd.length > PATH_MAX || CONTROL.test(cwd) || !isAbsolute(cwd)) return NEUTRAL;
    let real: string;
    try { real = await this.realpath(cwd); } catch { return NEUTRAL; }
    const projects = this.projectsSafe();
    let id: string | null = null;
    let root: string | null = null;
    if (projects) {
      try {
        id = projects.idOf(real);
        const ref = id ? projects.resolve(id) : null;
        if (ref && typeof ref.cwd === "string") root = ref.cwd;
        else id = null;
      } catch { id = null; root = null; }
    }
    root ??= await this.gitRoot(real);
    root ??= real;
    let check: ProjectDirCheck;
    try {
      check = projects ? await projects.validate(root)
        : await validateProjectDir(root, { home: this.home, exclude: this.opts.exclude, realpath: this.realpath });
    } catch {
      return NOT_A_PROJECT;
    }
    if (!check || check.ok !== true) return NOT_A_PROJECT;
    return { ok: true, real, root: check.path, projectId: id ?? projectIdFor(check.path) };
  };

  /** Pierwszy przodek `real` (włącznie) z `.git` (plik albo katalog), poniżej `realpath($HOME)` — sam
   *  `$HOME` i wszystko ponad nim nie jest sprawdzane. Pamięć katalog → korzeń|null. */
  private async gitRoot(real: string): Promise<string | null> {
    const home = await (this.realHome ??= this.realpath(this.home).catch(() => resolvePath(this.home)));
    const now = this.now();
    const chain: string[] = [];
    let found: string | null = null;
    let dir = real;
    while (dir !== home && isWithin(dir, home)) {
      const cached = this.gitCached(dir, now);
      if (cached !== undefined) { found = cached; break; }
      chain.push(dir);
      if (await this.exists(join(dir, ".git"))) { found = dir; break; }
      const up = dirname(dir);
      if (up === dir) break;
      dir = up;
    }
    for (const d of chain) this.gitRemember(d, found, now);
    return found;
  }

  private async exists(path: string): Promise<boolean> {
    try { await this.statOf(path); return true; } catch { return false; }
  }

  private gitCached(dir: string, now: number): string | null | undefined {
    const hit = this.gitCache.get(dir);
    if (!hit) return undefined;
    if (now - hit.at > GATE_GIT_CACHE_TTL_MS) { this.gitCache.delete(dir); return undefined; }
    return hit.root;
  }

  private gitRemember(dir: string, root: string | null, now: number): void {
    this.gitCache.delete(dir);
    this.gitCache.set(dir, { root, at: now });
    while (this.gitCache.size > GATE_GIT_CACHE_MAX) this.gitCache.delete(this.gitCache.keys().next().value!);
  }

  // ── Pomocnicze ────────────────────────────────────────────────────────────────────────────

  private startOf(sid: string, now: number): GateStart | null {
    const s = this.starts.get(sid);
    if (!s) return null;
    if (now - s.at > GATE_STARTS_TTL_MS) { this.starts.delete(sid); return null; }
    return s;
  }

  /** Najstarsze pierwsze (delete + set przy każdym starcie): nadmiar i przeterminowane od początku. */
  private pruneStarts(now: number): void {
    while (this.starts.size > GATE_STARTS_MAX) this.starts.delete(this.starts.keys().next().value!);
    for (const [sid, s] of this.starts) {
      if (now - s.at <= GATE_STARTS_TTL_MS) break;
      this.starts.delete(sid);
    }
  }

  private arm(): void {
    if (this.timer || this.closed || !this.pending.size) return;
    this.timer = setTimeout(() => { this.timer = null; this.sweep(); }, this.tickMs);
    this.timer.unref?.();
  }

  private removePending(sid: string, item: Pending): void {
    if (this.pending.get(sid) !== item) return;
    this.pending.delete(sid);
    this.pendingChars -= item.text.length;
    if (!this.pending.size && this.timer) { clearTimeout(this.timer); this.timer = null; }
  }

  /** `counted` = porzucone polecenia liczą się jako `off` (wyłączenie rutyn); zamknięcie ich nie liczy. */
  private dropAllPending(counted = true): void {
    if (counted && this.pending.size) this.count("off", this.pending.size);
    this.pending.clear();
    this.pendingChars = 0;
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
  }

  private count(cls: GateSkip, n = 1): void {
    this.skipped[cls] = (this.skipped[cls] ?? 0) + n;
  }

  private isEnabled(): boolean {
    try { return this.opts.enabled() === true; } catch { return false; }
  }

  private ownsSafe(sid: string): boolean {
    try { return this.opts.owns?.(sid) === true; } catch { return false; }
  }

  private recordedSafe(sid: string): boolean {
    try { return this.opts.recorded?.(sid) === true; } catch { return false; }
  }

  private recKind(sid: string): string | null {
    try { const rec = this.opts.sessionRec?.(sid); return rec && typeof rec.kind === "string" ? rec.kind : null; } catch { return null; }
  }

  private projectsSafe(): GateProjects | null {
    try { return this.opts.projects?.() ?? null; } catch { return null; }
  }
}
