/** RoutineService — fasada rutyn demona (spec D2 v2 §3.4, §4.1, §6, §7, §9.1–§9.2; R2, R13, R16–R20,
 *  R28–R30; K0-13a, K0-25, K0-25c, K0-26d, K0-27, K0-28a; pakiet WP1-E10 = R-d1).
 *
 *  Spina moduły fal 1–4: historię (`RoutineHistory`, WP1-E2), bramkę sesji (`RoutineGate`, WP1-E3), magazyn
 *  (`RoutineStore`, WP1-E4), harmonogram (`dueRoutines`/`nextDueAt`, WP1-E5) i detektor (`RoutineDetector`,
 *  WP1-E6/E7). Implementuje stronę rutyn widzianą przez serwer (`DockServerHooks.routines`): wejścia z hooków
 *  (`onHookPrompt`, `onHookSessionStart`), `badge()` dla `GET /api/agents` i `health()` dla `GET /api/health`
 *  (same liczby i identyfikatory), oraz operacje tras `POST /api/routines/*` (`list`, `detect`, `approve`,
 *  `create`, `dismiss`, `update`, `delete`, `run`, `snooze`, `import`, `forget`, `exclude`) rzucające
 *  `RoutineError(status, kod, extra)` — trasy HTTP i peer guard podpina WP1-E11, D1 (`TaskRunner`,
 *  `ProjectRegistry`) WP1-E12; do tego czasu `run` bez `tasks` → 503 `tasks-unavailable`.
 *
 *  Cykl życia: `start()` wczytuje magazyn, potem historię (polecenia przed końcem `load()` czekają w buforze
 *  historii, K0-25), robi kompakcję i uzbraja dwa timery `unref`: **tik 30 min** (§4.1: `prune` magazynu,
 *  kompakcja historii co 24 h, przebieg automatyczny detektora, przypomnienia, ponowny odczyt `routines.enabled`)
 *  i **budzik banera** (§7.3: jeden `setTimeout` na `min(nextDueAt − now, 30 min)`, przestawiany po każdej
 *  zmianie rutyn). `stop()` (synchroniczne) zatrzymuje timery, zamyka bramkę i detektor; `close()` dodatkowo
 *  czeka na kolejkę zapisu historii i `RoutineStore.flush()` — `DockCore.shutdown()` robi `await close()` przed
 *  `sessions.close()` (K0-25). `close()` jest idempotentne.
 *
 *  Włącznik (R2, K0-13a): `routines.enabled` z sekcji demona, brak klucza = wyłączone. `setEnabled(false)`
 *  zatrzymuje zapis, detekcję (wywołanie w toku przerwane, bez zapisu) i budzik, czyści bufor bramki i kolejkę
 *  historii; historii nie kasuje (§3.4). Tik działa dalej, ale przy wyłączonych rutynach robi tylko `prune`
 *  i kompakcję (retencja 45 dni obowiązuje także po wyłączeniu).
 *
 *  Baner (R13, R28, K0-27): dla każdego zaległego slotu raz (`notified.slot`, także pamięć procesu, gdy magazyn
 *  odmawia zapisu), najwyżej 3 na dobę lokalną, wyciszony przy aktywnym widzu tablicy, przy `dockNotify: false`
 *  i bez notifiera (`MC_DOCK_NOTIFY=0`). Treść buduje `routineNotice` (`notify.ts`): tytuł „moduleONE”,
 *  podtytuł = etykieta projektu, treść „Pora na rutynę” — bez tytułu rutyny i szablonu. Slot oznaczany jako
 *  obsłużony także wtedy, gdy baner nie poszedł (karta i licznik i tak go pokazują).
 *
 *  K0-25c: `isExcluded` podawane historii nie rzuca (wyjątek → `false`: kompakcja nie może przez wyjątek
 *  wyrzucić całej historii). Katalogi neutralne (§3.2 pkt 4) są **wąskie**: wyłącznie absolutne, nie `/`,
 *  nie `$HOME` ani jego przodek, co najmniej dwa segmenty — inaczej „równy lub wewnątrz” (K0-25c) wyłączyłby
 *  historię wszystkich projektów.
 *
 *  Poufność (§3.5): logi niosą klasy i liczby (`routines.*`), nigdy tekst polecenia, tytuł, szablon, `sid`,
 *  `cwd` ani ścieżki; `badge()`/`health()` bez treści. */
import { basename, isAbsolute, resolve as resolvePath, sep } from "node:path";
import { CLIENT_ID_RE, PROJECT_ID_RE, validCommanderPrompt } from "@mc/shared/src/dock/text-rules";
import type { LogFields } from "../logger";
import { routineNotice, type Notifier } from "../notify";
import type { HookPrompt, HookSessionStart } from "./hook-intake";
import type { Env } from "./login-env";
import { isWithin } from "./projects";
import {
  RoutineDetector, type DetectKind, type DetectStart, type DetectorViewState, type RoutineDetectorOptions,
} from "./routine-detector";
import { RoutineGate, type GateProjects, type GateSessionRec, type RoutineIntakeHooks } from "./routine-gate";
import { RoutineHistory, type HistorySkip } from "./routine-history";
import { dueRoutines, localDay, nextDueAt, snoozeFor, systemClock, type Due, type LocalClock } from "./routine-schedule";
import {
  RoutineStore, RoutineStoreError, ROUTINE_ID_RE, validateDraft,
  type PermissionMode, type Proposal, type ProposalEvidence, type Routine,
} from "./routine-store";
import { fill, validPlaceholderValue } from "./routine-text";
import consent from "./fixtures/routines-consent.json";

// ── Stałe ───────────────────────────────────────────────────────────────────────────────────

/** Tik usługi (§4.1) i górna granica budzika banera (§7.3). */
export const ROUTINES_TICK_MS = 30 * 60_000;
/** Najwyżej tyle banerów rutyn na dobę lokalną (R28). */
export const ROUTINES_BANNER_DAILY_MAX = 3;
/** Zapas budzika ponad wyliczony slot (timer bywa wcześniejszy o ułamek ms). */
const ALARM_SLACK_MS = 20;
/** Pamięć slotów, dla których poszedł (albo był świadomie pominięty) baner — zapas, gdy magazyn odmawia zapisu. */
const NOTIFIED_MEM_MAX = 500;

/** Tekst zgody kreatora (krok 2) i Ustawień › Rutyny — dosłownie spec D2 v2 §3.5, pl i en (K0-27, K0-13a).
 *  Jedno źródło: plik wzorcowy `src/core/fixtures/routines-consent.json` czytają też `tr()` strony (WP1-F5)
 *  i test aplikacji (WP2-13, jak `DaemonJSONTests`). */
export interface RoutinesConsentText { readonly title: string; readonly body: string }
export const ROUTINES_CONSENT: Readonly<{ key: string; source: string; pl: RoutinesConsentText; en: RoutinesConsentText }> =
  Object.freeze({ key: consent.key, source: consent.source, pl: Object.freeze({ ...consent.pl }), en: Object.freeze({ ...consent.en }) });

// ── Błąd tras ───────────────────────────────────────────────────────────────────────────────

/** Odmowa operacji rutyn (§6.1): `status` HTTP, `message` = krótki kod z łącznikami (`unknown-routine`,
 *  `project-not-registered`, …), `extra` = pola dodatkowe odpowiedzi (`name`, `reason`, `retryAt`, `root`,
 *  `label`) — nigdy treść polecenia ani szablonu. Trasa (WP1-E11): `{ok:false, error: message, ...extra}`. */
export class RoutineError extends Error {
  constructor(readonly status: number, readonly code: string, readonly extra: Readonly<Record<string, string | number | null>> = {}) {
    super(code);
    this.name = "RoutineError";
  }

  /** `RoutineStoreError` → ten sam status, kod i pola (E4: mapowanie 1:1); inne wyjątki → 500 `internal`. */
  static from(e: unknown): RoutineError {
    if (e instanceof RoutineError) return e;
    if (e instanceof RoutineStoreError) return new RoutineError(e.status, e.code, { ...e.extra });
    return new RoutineError(500, "internal");
  }
}

// ── Zależności ──────────────────────────────────────────────────────────────────────────────

/** Resolver Claude Code (K0-19, `ClaudeCli` demona): binarka z pamięcią 30 s i świeży `not-logged-in`. */
export interface RoutineClaude {
  resolve(): Promise<string | null>;
  notLoggedIn(): boolean;
  reason?(): string | null;
}

/** Wywołanie `TaskRunner.start` D1 dla rutyny (K0-17, K0-17a, K0-28, spec D2 §7.1 pkt 4). */
export interface RoutineTaskStart {
  readonly clientId: string;
  readonly projectId: string;
  readonly prompt: string;
  readonly title: string;
  readonly mode: PermissionMode;
  readonly source: "routine";
  readonly routineId: string;
}

/** Zadania D1 widziane przez rutyny (K0-28, K0-28a). Wyjątek `start` z liczbowym `status` i kodem (`code`
 *  albo `error`) przechodzi bez zmian (`409 routine-running`, `429 limit-*`, `503 no-claude`…). WP1-E12. */
export interface RoutineTasks {
  start(input: RoutineTaskStart): Promise<{ duplicate: boolean; task: { id: string; sid: string | null } }>;
  /** Sesja należy do zadania (od nadania `sid` do 48 h po końcu zadania, K0-28a). */
  owns?(sid: string): boolean;
  /** Rutyna ma zadanie w toku (opcjonalnie: z tym `sha1(prompt)`, K0-26). */
  activeByRoutine?(routineId: string, promptSha1?: string): boolean;
}

/** Rejestr projektów D1 (`ProjectRegistry` pasuje strukturalnie): walidacja bramki + etykiety. */
export interface RoutineProjects extends GateProjects {
  resolve(id: string): { readonly cwd: string; readonly label?: string } | null;
  labelOf?(id: string): string | null;
}

/** Zdarzenie startu zadania D1 (K0-28a: tylko uruchomienia bez `resume`). */
export interface RoutineTaskStarted {
  readonly taskId: string;
  readonly sid: string | null;
  readonly cwd: string;
  readonly projectId?: string | null;
  readonly prompt: string;
  readonly source: string;
}

export interface RoutineTimers {
  setTimeout(fn: () => void, ms: number): unknown;
  clearTimeout(handle: unknown): void;
}

const NODE_TIMERS: RoutineTimers = {
  setTimeout: (fn, ms) => {
    const t = setTimeout(fn, ms);
    t.unref?.();
    return t;
  },
  clearTimeout: (h) => clearTimeout(h as ReturnType<typeof setTimeout>),
};

export interface RoutineServiceOptions {
  /** `paths.history`, `paths.routines`. */
  files: { history: string; store: string };
  /** `routines.enabled` z sekcji demona (`SettingsStore.routinesEnabled`, brak klucza = `false`); wyjątek = wyłączone.
   *  Czytany przy starcie i w każdym tiku; zmiany na żywo przychodzą przez `setEnabled`. */
  enabled: () => boolean;
  /** `deps.profile()` (K0-14) — imię i język (detektor, treść banera). */
  profile: () => { readonly ownerName: string | null; readonly language: unknown };
  claude: RoutineClaude;
  /** `ClaudeConnectionMonitor` (stany `offline` detektora, K0-26). */
  net: RoutineDetectorOptions["net"];
  /** Banery: `null`/brak = bez banerów (`MC_DOCK_NOTIFY=0`). */
  notifier?: Notifier | null;
  /** Ustawienie `dockNotify` tablicy (brak = włączone). */
  banners?: () => boolean;
  /** Lease widza tablicy (`DockServerHandle.viewerActive`). */
  viewerActive?: () => boolean;
  /** Katalog roboczy detektora (`judge.dir ?? paths.judgeCwd`, §4.3); zarazem katalog neutralny. */
  detectorCwd?: () => string | null | undefined;
  /** Pozostałe katalogi neutralne (Glauka: `commander.cwd`) — zawężane (`narrowNeutralDirs`). */
  neutralDirs?: () => readonly (string | null | undefined)[];
  /** Env `claude -p` detektora (`LoginEnv.childEnv(bin)`, K0-03a). */
  env?: (bin: string) => Promise<Env>;
  /** Rekord `SessionStore` (zapas bramki `GATE_KIND_FALLBACK`). */
  sessionRec?: (sid: string) => GateSessionRec | null | undefined;
  /** Rejestr projektów D1 (leniwie; brak = walidacja `validateProjectDir`, zatwierdzanie → `project-not-registered`). */
  projects?: () => RoutineProjects | null | undefined;
  /** Zadania D1 (leniwie; brak = `run` → 503 `tasks-unavailable`, `owns` = fałsz). */
  tasks?: () => RoutineTasks | null | undefined;
  /** `$HOME` (granica korzenia git, wąskie katalogi neutralne). */
  home?: string;
  /** Dodatkowe katalogi wykluczone przy walidacji projektu (np. `paths.dir`). */
  exclude?: readonly string[];
  now?: () => number;
  clock?: LocalClock;
  log?: (event: string, fields?: LogFields) => void;
  /** Tylko testy: timery, atrapa wywołania modelu, okres tiku. */
  timers?: RoutineTimers;
  detectorRun?: RoutineDetectorOptions["run"];
  tickMs?: number;
}

// ── Widoki (§6.2) ───────────────────────────────────────────────────────────────────────────

/** `Routine` bez `root`, `fp`, `from.textFps`, `from.evidence`; plus `running`, `due`. */
export type RoutineView = Omit<Routine, "root" | "fp" | "from"> & {
  from: { kind: Routine["from"]["kind"]; proposalId?: string };
  running: boolean;
  due: boolean;
};

/** `Proposal` bez `root`, `fp`, `evidence.ns`, `evidence.textFps`; plus projekt (z `root` tylko spoza rejestru). */
export type ProposalView = Omit<Proposal, "root" | "fp" | "evidence"> & {
  evidence: Omit<ProposalEvidence, "ns" | "textFps">;
  project: { id: string; label: string; registered: boolean; root?: string };
};

/** `DetectorView` (§6.2, K0-26d): stan detektora + `historyCount`. */
export type RoutineDetectorView = DetectorViewState & { historyCount: number };

export interface RoutineList {
  rev: number;
  enabled: boolean;
  now: number;
  routines: RoutineView[];
  proposals: ProposalView[];
  due: Due[];
  detector: RoutineDetectorView;
  excluded: { projectId: string; label: string }[];
}

/** `GET /api/agents` → `routines` (R15): sam znacznik, bez treści. */
export interface RoutineBadge {
  rev: number;
  enabled: boolean;
  open: number;
  /** `rt_…:YYYY-MM-DD`. */
  due: string[];
  running: string[];
}

/** `GET /api/health` → `routines` (R28, K0-32): liczby i klasy — licznik na ikonie paska menu i wiersz „Stan”. */
export interface RoutineHealth {
  enabled: boolean;
  due: number;
  open: number;
  history: number;
  routines: number;
  detector: { state: string; runs24h: number; lastOkAt: number | null; lastError: string | null };
  skipped: Record<string, number>;
  /** Nieudane zapisy magazynu rutyn od startu (zapis jest ponawiany sam). */
  saveErrors: number;
}

// ── Pomocnicze ──────────────────────────────────────────────────────────────────────────────

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const has = (o: Obj, k: string) => Object.prototype.hasOwnProperty.call(o, k);

/** Wąskie katalogi neutralne (K0-25c, weryfikacja E2 pkt 3): bez `/`, `$HOME`, przodków `$HOME`, ścieżek
 *  względnych i jednosegmentowych; duplikaty usunięte. Szeroki katalog jako „neutralny” wyłączyłby historię
 *  każdego projektu pod nim. */
export function narrowNeutralDirs(dirs: readonly (string | null | undefined)[], home: string): string[] {
  const homeAbs = isAbsolute(home) ? resolvePath(home) : null;
  const out: string[] = [];
  for (const d of dirs) {
    if (typeof d !== "string" || !d || !isAbsolute(d)) continue;
    const abs = resolvePath(d);
    if (abs.split(sep).filter(Boolean).length < 2) continue;
    if (homeAbs && isWithin(homeAbs, abs)) continue; // `$HOME` albo jego przodek
    if (!out.includes(abs)) out.push(abs);
  }
  return out;
}

function errorFields(e: unknown): { status: number; code: string } | null {
  if (!isObj(e) && !(e instanceof Error)) return null;
  const o = e as unknown as Obj;
  const status = o.status;
  if (typeof status !== "number" || !Number.isInteger(status) || status < 400 || status > 599) return null;
  const code = typeof o.code === "string" ? o.code : typeof o.error === "string" ? o.error : typeof o.message === "string" ? o.message : null;
  return code && /^[a-z][a-z0-9-]{0,47}$/.test(code) ? { status, code } : null;
}

// ── Usługa ──────────────────────────────────────────────────────────────────────────────────

export class RoutineService implements RoutineIntakeHooks {
  readonly store: RoutineStore;
  readonly history: RoutineHistory;
  readonly gate: RoutineGate;
  private detectorInst: RoutineDetector;
  private detectorClosed = false;

  private readonly opts: RoutineServiceOptions;
  private readonly now: () => number;
  private readonly clock: LocalClock;
  private readonly log: (event: string, fields?: LogFields) => void;
  private readonly timers: RoutineTimers;
  private readonly tickMs: number;
  private readonly home: string;

  private on: boolean;
  private ready = false;
  private stopped = false;
  private starting: Promise<void> | null = null;
  private closing: Promise<void> | null = null;
  private tickTimer: unknown = null;
  private alarmTimer: unknown = null;
  private ticking: Promise<void> | null = null;
  private bannerDay: string | null = null;
  private bannersToday = 0;
  private readonly notifiedMem = new Set<string>();

  constructor(opts: RoutineServiceOptions) {
    this.opts = opts;
    this.now = opts.now ?? Date.now;
    this.clock = opts.clock ?? systemClock;
    this.log = opts.log ?? (() => undefined);
    this.timers = opts.timers ?? NODE_TIMERS;
    this.tickMs = opts.tickMs ?? ROUTINES_TICK_MS;
    this.home = opts.home ?? process.env.HOME ?? "";
    this.on = this.readEnabled();
    this.store = new RoutineStore(opts.files.store, { log: opts.log, now: this.now });
    this.gate = new RoutineGate({
      enabled: () => this.isOn(),
      admit: (input) => this.history.record(input),
      owns: (sid) => this.tasksSafe()?.owns?.(sid) === true,
      sessionRec: opts.sessionRec,
      recorded: (sid) => this.history.hasSid(sid),
      projects: () => this.projectsSafe(),
      home: opts.home,
      exclude: opts.exclude,
      now: this.now,
      log: opts.log,
    });
    this.history = new RoutineHistory({
      file: opts.files.history,
      // Bez `stopped`: `close()` dopisuje polecenia już przyjęte do kolejki (§3.4); nowe blokuje `history.close()`.
      enabled: () => this.on,
      resolveProject: (cwd) => this.gate.projectOf(cwd),
      isExcluded: (pid) => this.excludedSafe(pid),
      neutralDirs: () => this.neutralDirs(),
      readOnly: () => this.store.readOnly,
      minNextN: () => this.minNextN(),
      now: this.now,
      clock: this.clock,
      log: opts.log,
    });
    this.detectorInst = this.newDetector();
  }

  // ── Stan ──

  /** Rutyny włączone (`routines.enabled`, ostatnia wartość z `setEnabled`) i usługa nie zatrzymana. */
  get enabled(): boolean {
    return this.isOn();
  }

  /** `start()` zakończone (magazyn i historia wczytane). */
  get loaded(): boolean {
    return this.ready;
  }

  /** Detektor bieżący (po `setEnabled(false)` → `true` powstaje nowa instancja). */
  get detector(): RoutineDetector {
    return this.detectorInst;
  }

  /** Uzbrojone timery (testy i diagnostyka). */
  get timersArmed(): { tick: boolean; alarm: boolean } {
    return { tick: this.tickTimer !== null, alarm: this.alarmTimer !== null };
  }

  // ── Cykl życia ──

  /** Magazyn → historia (z buforem startowym) → kompakcja → tik i budzik. Idempotentne; nie odrzuca. */
  start(): Promise<void> {
    this.starting ??= (async () => {
      try { await this.store.load(); } catch (e) { this.log("routines.store-load-failed", { code: codeOf(e) }); }
      if (this.stopped) return;
      try { await this.history.load(); } catch (e) { this.log("routines.history-load-failed", { code: codeOf(e) }); }
      if (this.stopped) return;
      this.ready = true;
      void this.history.compactIfDue().catch(() => undefined);
      this.armTick();
      this.changed();
      this.log("routines.start", {
        enabled: this.on, readOnly: this.store.readOnly, routines: this.routinesSafe().length,
        history: this.history.stats().entries,
      });
    })();
    return this.starting;
  }

  /** Synchronicznie: timery, bramka (bufor), detektor (wywołanie w toku przerwane). Kolejne wejścia ignorowane. */
  stop(): void {
    if (this.stopped) return;
    this.stopped = true;
    this.clearTick();
    this.clearAlarm();
    this.gate.close();
    this.closeDetector();
  }

  /** `stop()` + kolejka zapisu historii + `RoutineStore.flush()` (K0-25). Idempotentne; nie odrzuca. */
  close(): Promise<void> {
    this.closing ??= (async () => {
      this.stop();
      await this.starting?.catch(() => undefined);
      await this.history.close().catch(() => undefined);
      await this.store.flush().catch(() => undefined);
    })();
    return this.closing;
  }

  /** Włącznik na żywo (`POST /api/config {"routines":{"enabled":…}}`, K0-14; wołane przez `DockCore.setConfig`). */
  setEnabled(value: boolean): void {
    const next = value === true;
    if (this.stopped || next === this.on) return;
    this.on = next;
    if (!next) {
      // §3.4: zapis, detekcja i budzik stop; bufor bramki i kolejka historii znikają; historia zostaje.
      this.gate.clear();
      this.history.discardPending();
      this.closeDetector();
      this.clearAlarm();
    } else {
      if (this.detectorClosed) { this.detectorInst = this.newDetector(); this.detectorClosed = false; }
      this.changed();
    }
    this.log("routines.enabled", { enabled: next });
  }

  /** Tik 30 min (§4.1): ponowny odczyt włącznika, `prune`, kompakcja (co 24 h), przebieg automatyczny,
   *  przypomnienia, budzik. Wołany przez timer; publiczny dla testów. Nie odrzuca. */
  tick(): Promise<void> {
    if (this.ticking) return this.ticking;
    const run = (async () => {
      if (this.stopped || !this.ready) return;
      this.setEnabled(this.readEnabled());
      try { this.store.prune(); } catch { /* tylko do odczytu albo przed load */ }
      await this.history.compactIfDue().catch(() => null);
      if (this.stopped) return;
      if (this.isOn()) {
        await this.detectSafe("auto");
        this.checkBanners();
      }
      this.armAlarm();
    })().finally(() => { this.ticking = null; });
    this.ticking = run;
    return run;
  }

  /** Po każdej zmianie rutyn (trasy, uruchomienie, drzemka): przypomnienia teraz i nowy budzik (§7.3). */
  changed(): void {
    if (this.stopped || !this.ready) return;
    this.checkBanners();
    this.armAlarm();
  }

  // ── Wejścia (DockServerHooks.routines, D1) ──

  onHookPrompt(p: HookPrompt): void {
    if (!this.stopped) this.gate.onPrompt(p);
  }

  onHookSessionStart(s: HookSessionStart): void {
    if (!this.stopped) this.gate.onSessionStart(s);
  }

  /** `onTaskStarted` D1 (K0-28a): `board`/`voice` → historia (`src:"task"`, bez bramki — trasa zadań jest za
   *  guardem); `routine` → pominięte (R18). Nie rzuca. */
  onTaskStarted(t: RoutineTaskStarted): void {
    if (this.stopped || !this.isOn() || !isObj(t)) return;
    if (t.source !== "board" && t.source !== "voice") return;
    if (typeof t.prompt !== "string" || typeof t.cwd !== "string") return;
    void this.history.record({ src: "task", sid: typeof t.sid === "string" ? t.sid : null, cwd: t.cwd, text: t.prompt })
      .catch(() => undefined);
  }

  // ── Odczyt dla serwera ──

  badge(): RoutineBadge {
    const now = this.now();
    const routines = this.routinesSafe();
    const due = this.isOn() ? dueRoutines(routines, now, this.clock) : [];
    return {
      rev: this.store.rev,
      enabled: this.isOn(),
      open: this.proposalsSafe().length,
      due: due.map((d) => `${d.id}:${d.slot}`),
      running: routines.filter((r) => this.running(r.id)).map((r) => r.id),
    };
  }

  health(): RoutineHealth {
    const routines = this.routinesSafe();
    const due = this.isOn() ? dueRoutines(routines, this.now(), this.clock).length : 0;
    const v = this.detectorInst.view();
    const skipped: Record<string, number> = {};
    const add = (m: Readonly<Partial<Record<string, number>>>) => {
      for (const [k, n] of Object.entries(m)) if (typeof n === "number" && n > 0) skipped[k] = (skipped[k] ?? 0) + n;
    };
    add(this.gate.stats().skipped);
    add(this.history.stats().skipped as Readonly<Partial<Record<HistorySkip, number>>>);
    return {
      enabled: this.isOn(), due, open: this.proposalsSafe().length, history: this.history.stats().entries, routines: routines.length,
      detector: { state: v.state, runs24h: v.runs24h, lastOkAt: v.lastOkAt, lastError: v.lastError },
      skipped,
      saveErrors: this.storeSaveErrors(),
    };
  }

  private storeSaveErrors(): number {
    try { return this.store.stats.saveErrors; } catch { return 0; }
  }

  detectorView(): RoutineDetectorView {
    return { ...this.detectorInst.view(), historyCount: this.history.stats().entries };
  }

  // ── Operacje tras (§6.2; trasy i guard — WP1-E11) ──

  list(): RoutineList {
    const now = this.now();
    const routines = this.routinesSafe();
    const due = this.isOn() ? dueRoutines(routines, now, this.clock) : [];
    const dueIds = new Set(due.map((d) => d.id));
    let excluded: { projectId: string; label: string }[] = [];
    try {
      excluded = this.store.excluded().map((e) => ({ projectId: e.projectId, label: this.labelOf(e.projectId) ?? basename(e.root) }));
    } catch { excluded = []; }
    return {
      rev: this.store.rev, enabled: this.isOn(), now,
      routines: routines.map((r) => this.routineView(r, dueIds.has(r.id))),
      proposals: this.proposalsSafe().map((p) => this.proposalView(p)),
      due, detector: this.detectorView(), excluded,
    };
  }

  /** „Sprawdź teraz” (`detect("manual")`): `{queued}` albo błąd wg §6.2 i dziennika E7. */
  async detect(): Promise<{ queued: true } | { queued: false; reason: string }> {
    this.requireReady();
    if (!this.isOn()) throw new RoutineError(409, "disabled");
    const r = await this.detectSafe("manual");
    if (!r) throw new RoutineError(500, "internal");
    if (r.queued) return { queued: true };
    switch (r.reason) {
      case "disabled": case "running": case "store-newer": throw new RoutineError(409, r.reason);
      case "limit": throw new RoutineError(429, "limit", typeof r.retryAt === "number" ? { retryAt: r.retryAt } : {});
      case "no-claude": case "not-loaded": throw new RoutineError(503, r.reason);
      default: return { queued: false, reason: r.reason };
    }
  }

  /** Zatwierdzenie propozycji (R25): `expect` = `templateRev` podglądu; projekt musi być w rejestrze D1. */
  approve(body: unknown): { routine: RoutineView } {
    const b = this.body(body);
    const id = this.idOf(b, "id");
    const p = this.guard(() => this.store.proposal(id));
    if (!p) throw new RoutineError(404, "unknown-proposal");
    if (b.expect !== p.templateRev) throw new RoutineError(409, "stale");
    let projectId = p.projectId;
    if (b.edits !== undefined) {
      const d = validateDraft(b.edits);
      if (!d.ok) throw new RoutineError(400, d.error, { ...(d.reason ? { reason: d.reason } : {}), ...(d.name ? { name: d.name } : {}) });
      projectId = d.draft.projectId;
    }
    const ref = this.registered(projectId);
    if (!ref) throw new RoutineError(409, "project-not-registered", projectId === p.projectId ? { root: p.root, label: p.projectLabel } : {});
    const r = this.guard(() => this.store.approveProposal(id, { expect: b.expect, ...(b.edits !== undefined ? { edits: b.edits } : {}), project: ref }));
    this.changed();
    return { routine: this.routineView(r, false) };
  }

  /** Rutyna ręczna (`POST /api/routines/create`, `Draft`). */
  create(body: unknown): { routine: RoutineView } {
    const d = validateDraft(body);
    if (!d.ok) throw new RoutineError(400, d.error, { ...(d.reason ? { reason: d.reason } : {}), ...(d.name ? { name: d.name } : {}) });
    const ref = this.registered(d.draft.projectId);
    if (!ref) throw new RoutineError(409, "project-not-registered");
    const r = this.guard(() => this.store.createRoutine(body, ref));
    this.changed();
    return { routine: this.routineView(r, false) };
  }

  dismiss(body: unknown): Record<string, never> {
    const b = this.body(body);
    const id = this.idOf(b, "id");
    this.guard(() => this.store.dismissProposal(id));
    return {};
  }

  /** Zmiana rutyny (jedyna droga zmiany `mode`, K0-26); zmiana projektu tylko na zarejestrowany. */
  update(body: unknown): { routine: RoutineView } {
    const b = this.body(body);
    const id = this.idOf(b, "id");
    const cur = this.guard(() => this.store.routine(id));
    if (!cur) throw new RoutineError(404, "unknown-routine");
    if (b.ifUpdatedAt !== undefined && (typeof b.ifUpdatedAt !== "number" || !Number.isFinite(b.ifUpdatedAt))) {
      throw new RoutineError(400, "bad-if-updated-at");
    }
    const patch = b.patch;
    let project: { root: string; label?: string } | undefined;
    if (isObj(patch) && has(patch, "projectId") && patch.projectId !== cur.projectId) {
      if (typeof patch.projectId !== "string" || !PROJECT_ID_RE.test(patch.projectId)) throw new RoutineError(400, "bad-project");
      const ref = this.registered(patch.projectId);
      if (!ref) throw new RoutineError(409, "project-not-registered");
      project = ref;
    }
    const r = this.guard(() => this.store.updateRoutine(id, patch, {
      ...(typeof b.ifUpdatedAt === "number" ? { ifUpdatedAt: b.ifUpdatedAt } : {}), ...(project ? { project } : {}),
    }));
    this.changed();
    return { routine: this.routineView(r, false) };
  }

  delete(body: unknown): Record<string, never> {
    const b = this.body(body);
    const id = this.idOf(b, "id");
    this.guard(() => this.store.deleteRoutine(id));
    this.changed();
    return {};
  }

  /** Uruchomienie (R17, R30, §7.1): wartości → `fill` → `validCommanderPrompt` → projekt z rejestru →
   *  `tasks.start({…, source:"routine", routineId})`. `duplicate:true` → rutyna bez zmian (K0-28). Blokadę
   *  `(routineId, sha1(prompt))` egzekwuje `tasks.start` D1 (`409 routine-running` przechodzi bez zmian). */
  async run(body: unknown): Promise<{ duplicate: boolean; task: { id: string; sid: string | null } }> {
    const b = this.body(body);
    if (typeof b.clientId !== "string" || !CLIENT_ID_RE.test(b.clientId)) throw new RoutineError(400, "bad-client-id");
    const clientId = b.clientId;
    const id = this.idOf(b, "id");
    const r = this.guard(() => this.store.routine(id));
    if (!r) throw new RoutineError(404, "unknown-routine");
    if (!r.enabled) throw new RoutineError(409, "disabled-routine");
    if (b.values !== undefined && !isObj(b.values)) throw new RoutineError(400, "bad-values");
    const values: Obj = isObj(b.values) ? b.values : {};
    for (const ph of r.placeholders) {
      if (!has(values, ph.name)) throw new RoutineError(400, "missing-value", { name: ph.name });
      if (!validPlaceholderValue(values[ph.name])) throw new RoutineError(400, "bad-value", { name: ph.name });
    }
    const filled = fill(r.template, values);
    if (!filled.ok) throw new RoutineError(400, filled.error, { name: filled.name });
    if (!validCommanderPrompt(filled.text)) throw new RoutineError(400, "bad-prompt");
    if (!this.registered(r.projectId)) throw new RoutineError(409, "project-not-registered", { root: r.root, label: r.projectLabel });
    const tasks = this.tasksSafe();
    if (!tasks) throw new RoutineError(503, "tasks-unavailable");
    let res: Awaited<ReturnType<RoutineTasks["start"]>>;
    try {
      res = await tasks.start({
        clientId, projectId: r.projectId, prompt: filled.text, title: r.title, mode: r.mode, source: "routine", routineId: r.id,
      });
    } catch (e) {
      const f = errorFields(e);
      throw f ? new RoutineError(f.status, f.code) : new RoutineError(500, "task-start-failed");
    }
    if (!isObj(res) || !isObj(res.task) || typeof res.task.id !== "string") throw new RoutineError(500, "task-start-failed");
    const task = { id: res.task.id, sid: typeof res.task.sid === "string" ? res.task.sid : null };
    if (res.duplicate === true) return { duplicate: true, task };
    try {
      this.store.recordRun(r.id, { taskId: task.id, values, slot: localDay(this.now(), this.clock) });
    } catch (e) {
      this.log("routines.run-record-failed", { code: RoutineError.from(e).code });
    }
    this.log("routines.run", { mode: r.mode });
    this.changed();
    return { duplicate: false, task };
  }

  /** Karta „Pora na rutynę”: „Za godzinę” (`hour`) / „Pomiń dziś” (`today`) — wartość z `snoozeFor` (E5). */
  snooze(body: unknown): Record<string, never> {
    const b = this.body(body);
    const id = this.idOf(b, "id");
    if (b.action !== "hour" && b.action !== "today") throw new RoutineError(400, "bad-action");
    const action = b.action;
    this.guard(() => this.store.snooze(id, snoozeFor(action, this.now(), this.clock)));
    this.changed();
    return {};
  }

  /** Import 30 dni (R34) — moduł importu (WP1-E8) warunkowy wg sondy S-D2-6; do tego czasu 501. */
  async import(): Promise<never> {
    this.requireReady();
    if (!this.isOn()) throw new RoutineError(409, "disabled");
    throw new RoutineError(501, "import-unavailable");
  }

  /** „Zapomnij historię” / „Zapomnij wszystko” (§3.4). Magazyn z nowszej wersji (`store-newer`): historię wolno
   *  zapomnieć (jawna prośba człowieka, E2 decyzja 4), magazynu nie — „wszystko” odmawia, zanim cokolwiek skasuje. */
  async forget(body: unknown): Promise<Record<string, never>> {
    const b = this.body(body);
    if (b.scope !== "history" && b.scope !== "all") throw new RoutineError(400, "bad-scope");
    const readOnly = this.store.readOnly;
    if (b.scope === "all" && readOnly) throw new RoutineError(409, this.store.readOnlyReason === "newer" ? "store-newer" : "store-read-only");
    this.gate.clear();
    try { await this.history.forget(); } catch { throw new RoutineError(500, "forget-failed"); }
    if (!readOnly) this.guard(() => (b.scope === "all" ? this.store.reset() : this.store.clearProposals()));
    this.changed();
    this.log("routines.forget", { scope: b.scope });
    return {};
  }

  /** „Wyklucz projekt” (`excluded:true`, bez guardu) / „zapisuj polecenia” (`excluded:false`, guard — E11). */
  async exclude(body: unknown): Promise<Record<string, never>> {
    const b = this.body(body);
    if (typeof b.projectId !== "string" || !PROJECT_ID_RE.test(b.projectId)) throw new RoutineError(400, "bad-project");
    if (typeof b.excluded !== "boolean") throw new RoutineError(400, "bad-excluded");
    const projectId = b.projectId;
    if (!b.excluded) {
      this.guard(() => this.store.setExcluded(projectId, false));
      return {};
    }
    const root = this.rootOf(projectId);
    if (!root) throw new RoutineError(404, "unknown-project");
    this.guard(() => this.store.setExcluded(projectId, true, root));
    await this.history.purgeProject(projectId).catch(() => 0);
    return {};
  }

  // ── Przypomnienia (§7.3) ──

  private checkBanners(): void {
    if (this.stopped || !this.ready || !this.isOn() || this.store.readOnly) return;
    const now = this.now();
    const routines = this.routinesSafe();
    let due: Due[];
    try { due = dueRoutines(routines, now, this.clock); } catch { return; }
    if (!due.length) return;
    const day = localDay(now, this.clock);
    if (this.bannerDay !== day) {
      this.bannerDay = day;
      this.bannersToday = 0;
      this.notifiedMem.clear();
    }
    for (const d of due) {
      const r = routines.find((x) => x.id === d.id);
      const key = `${d.id}:${d.slot}`;
      if (!r || r.notified?.slot === d.slot || this.notifiedMem.has(key)) continue;
      if (this.notifiedMem.size >= NOTIFIED_MEM_MAX) this.notifiedMem.clear();
      this.notifiedMem.add(key);
      // R28: slot obsłużony także bez banera (widz aktywny = karta widoczna); jeden slot → najwyżej jeden baner.
      try { this.store.markNotified(d.id, d.slot); } catch { /* tylko do odczytu: zostaje pamięć procesu */ }
      const muted = this.bannerMuted();
      if (muted) { this.log("routines.banner-muted", { reason: muted }); continue; }
      this.bannersToday++;
      const notice = routineNotice({ routineId: d.id, slot: d.slot, projectLabel: r.projectLabel, language: this.language() });
      const notifier = this.opts.notifier!;
      void Promise.resolve().then(() => notifier.notify(notice)).catch(() => undefined);
      this.log("routines.banner", { today: this.bannersToday });
    }
  }

  private bannerMuted(): "disabled" | "viewer" | "daily-cap" | null {
    if (!this.opts.notifier) return "disabled";
    try { if (this.opts.banners && this.opts.banners() === false) return "disabled"; } catch { return "disabled"; }
    let viewer = false;
    try { viewer = this.opts.viewerActive?.() === true; } catch { viewer = false; }
    if (viewer) return "viewer";
    if (this.bannersToday >= ROUTINES_BANNER_DAILY_MAX) return "daily-cap";
    return null;
  }

  private armAlarm(): void {
    this.clearAlarm();
    if (this.stopped || !this.ready || !this.isOn()) return;
    const now = this.now();
    let next: number | null = null;
    try { next = nextDueAt(this.routinesSafe(), now, this.clock); } catch { next = null; }
    // Brak slotu w horyzoncie: wystarcza tik 30 min (sprawdza to samo).
    if (next === null) return;
    const delay = Math.max(1, Math.min(next - now + ALARM_SLACK_MS, this.tickMs));
    this.alarmTimer = this.timers.setTimeout(() => {
      this.alarmTimer = null;
      this.checkBanners();
      this.armAlarm();
    }, delay);
  }

  private clearAlarm(): void {
    if (this.alarmTimer !== null) this.timers.clearTimeout(this.alarmTimer);
    this.alarmTimer = null;
  }

  private armTick(): void {
    if (this.stopped || this.tickTimer !== null) return;
    this.tickTimer = this.timers.setTimeout(() => {
      this.tickTimer = null;
      void this.tick().finally(() => this.armTick());
    }, this.tickMs);
  }

  private clearTick(): void {
    if (this.tickTimer !== null) this.timers.clearTimeout(this.tickTimer);
    this.tickTimer = null;
  }

  // ── Detektor ──

  private newDetector(): RoutineDetector {
    const o = this.opts;
    return new RoutineDetector({
      store: this.store,
      history: this.history,
      enabled: () => this.isOn(),
      profile: o.profile,
      claude: o.claude,
      net: o.net,
      cwd: o.detectorCwd,
      env: o.env,
      run: o.detectorRun,
      neutralDirs: () => this.neutralDirs(),
      labelOf: (pid) => this.labelOf(pid),
      home: this.home || null,
      clock: this.clock,
      now: this.now,
      log: o.log,
    });
  }

  private closeDetector(): void {
    if (this.detectorClosed) return;
    this.detectorClosed = true;
    this.detectorInst.close();
  }

  /** `detect()` z kontraktem „nie rzuca” (weryfikacja E7: wyjątek z wejścia detektora wraca do wołającego). */
  private async detectSafe(kind: DetectKind): Promise<DetectStart | null> {
    try {
      return await this.detectorInst.detect(kind);
    } catch (e) {
      this.log("routines.detect-failed", { kind, cls: "internal", code: codeOf(e) });
      return null;
    }
  }

  // ── Widoki i dane ──

  private routineView(r: Routine, due: boolean): RoutineView {
    const { root: _root, fp: _fp, from, ...rest } = r;
    return {
      ...rest,
      from: from.kind === "proposal" && from.proposalId ? { kind: from.kind, proposalId: from.proposalId } : { kind: from.kind },
      running: this.running(r.id),
      due,
    };
  }

  private proposalView(p: Proposal): ProposalView {
    const { root, fp: _fp, evidence, ...rest } = p;
    const { ns: _ns, textFps: _textFps, ...ev } = evidence;
    const registered = !!this.registered(p.projectId);
    return {
      ...rest,
      evidence: ev,
      project: registered
        ? { id: p.projectId, label: this.labelOf(p.projectId) ?? p.projectLabel, registered: true }
        : { id: p.projectId, label: p.projectLabel, registered: false, root },
    };
  }

  /** Projekt z rejestru D1 → korzeń i etykieta dla magazynu; `null` = spoza rejestru (albo brak rejestru). */
  private registered(projectId: string): { root: string; label?: string } | null {
    const reg = this.projectsSafe();
    if (!reg) return null;
    try {
      const ref = reg.resolve(projectId);
      if (!ref || typeof ref.cwd !== "string") return null;
      const label = typeof ref.label === "string" ? ref.label : this.labelOf(projectId) ?? undefined;
      return label !== undefined ? { root: ref.cwd, label } : { root: ref.cwd };
    } catch { return null; }
  }

  /** Korzeń projektu do wykluczenia: rejestr D1, potem wpisy historii, rutyny i propozycje. */
  private rootOf(projectId: string): string | null {
    const reg = this.registered(projectId);
    if (reg) return reg.root;
    for (const e of this.history.entries()) if (e.projectId === projectId) return e.root;
    for (const r of this.routinesSafe()) if (r.projectId === projectId) return r.root;
    for (const p of this.proposalsSafe()) if (p.projectId === projectId) return p.root;
    return null;
  }

  private labelOf(projectId: string): string | null {
    try {
      const l = this.projectsSafe()?.labelOf?.(projectId);
      return typeof l === "string" && l ? l : null;
    } catch { return null; }
  }

  private running(routineId: string): boolean {
    try { return this.tasksSafe()?.activeByRoutine?.(routineId) === true; } catch { return false; }
  }

  private routinesSafe(): Routine[] {
    try { return this.store.routines(); } catch { return []; }
  }

  private proposalsSafe(): Proposal[] {
    try { return this.store.proposals(); } catch { return []; }
  }

  /** Dolna granica `n` po restarcie (E2 decyzja 8): numery w dowodach magazynu nie mogą się powtórzyć. */
  private minNextN(): number {
    let max = 0;
    try {
      max = this.store.detector().historyMark;
      for (const r of this.store.routines()) for (const n of r.from.evidence) max = Math.max(max, n);
      for (const p of this.store.proposals()) for (const n of p.evidence.ns) max = Math.max(max, n);
      for (const d of this.store.dismissed()) for (const n of d.ns) max = Math.max(max, n);
    } catch { /* magazyn niewczytany */ }
    return max + 1;
  }

  /** K0-25c: nie rzuca; wyjątek → `false` (kompakcja nie wyrzuci przez niego całej historii). */
  private excludedSafe(projectId: string): boolean {
    try { return this.store.isExcluded(projectId) === true; } catch { return false; }
  }

  private neutralDirs(): string[] {
    let extra: readonly (string | null | undefined)[] = [];
    let cwd: string | null | undefined = null;
    try { extra = this.opts.neutralDirs?.() ?? []; } catch { extra = []; }
    try { cwd = this.opts.detectorCwd?.(); } catch { cwd = null; }
    return narrowNeutralDirs([cwd, ...extra], this.home);
  }

  private language(): "pl" | "en" {
    try { return this.opts.profile().language === "en" ? "en" : "pl"; } catch { return "pl"; }
  }

  private readEnabled(): boolean {
    try { return this.opts.enabled() === true; } catch { return false; }
  }

  private isOn(): boolean {
    return this.on && !this.stopped;
  }

  private tasksSafe(): RoutineTasks | null {
    try { return this.opts.tasks?.() ?? null; } catch { return null; }
  }

  private projectsSafe(): RoutineProjects | null {
    try { return this.opts.projects?.() ?? null; } catch { return null; }
  }

  private requireReady(): void {
    if (this.stopped || !this.ready) throw new RoutineError(503, "not-loaded");
  }

  private body(body: unknown): Obj {
    this.requireReady();
    if (!isObj(body)) throw new RoutineError(400, "bad-body");
    return body;
  }

  private idOf(b: Obj, key: string): string {
    const v = b[key];
    if (typeof v !== "string" || v.length > 64) throw new RoutineError(400, `bad-${key}`);
    return v;
  }

  private guard<T>(fn: () => T): T {
    try { return fn(); } catch (e) { throw RoutineError.from(e); }
  }
}

/** Identyfikator rutyny (`rt_` + 12 hex) — dla tras WP1-E11. */
export function validRoutineId(id: unknown): id is string {
  return typeof id === "string" && ROUTINE_ID_RE.test(id);
}

function codeOf(e: unknown): string {
  const c = (e as { code?: unknown } | null)?.code;
  return typeof c === "string" && /^[A-Z0-9_]{1,32}$/.test(c) ? c : "error";
}
