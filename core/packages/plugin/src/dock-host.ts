/** PluginDockHost — plugin Obsidiana jako host terminali dla rdzenia tablicy (krok 8).
 *
 *  Zgłasza rdzeniowi (DockCore z @mc/daemon) fakty o terminalach widoków MC i wykonuje
 *  tylko to, co da się sprawdzić po stronie hosta: wpisanie tekstu do PTY z weryfikacją
 *  bufora xterm (dwie fazy: typeText → submit), fokus karty, otwarcie terminala do
 *  wznowienia (`claude -r`) i podłączenia (`claude attach`). Bramki stanu (CLI, transkrypt,
 *  nadzorca, drzewo procesów) zostają w rdzeniu.
 *
 *  Nie importuje main.ts (TerminalView nie jest eksportowany, powstałby cykl) ani
 *  obsidian: widoki, sesje, tracker, glify i fokus aplikacji przychodzą przez opcje.
 *
 *  Runda nocna (WP-NOC K.6, K0-67): host zgłasza w hello możliwości `caps: ["spawn","keys"]`,
 *  uruchamia nowego agenta w folderze projektu (`openSpawn`, zawsze bez trybu auto) i przerywa
 *  turę klawiszem Esc (`sendKey`). Fakt terminala niesie `projectId` sesji. Typy tych operacji
 *  są do scalenia lokalną kopią kontraktu (`projects-types.ts`). */
import {
  dockLastLine, hasCodexInput, hasCommanderInput, hasSingleLineClaudeInput, validVerifiedText,
  type HostHello, type HostOpenResult, type HostRefusal, type HostSendMode, type HostAgent, type HostTerminalFact,
  type HostTrackerFact, type TerminalHost, type TerminalInputBuffer,
} from "@mc/shared";
import { PLUGIN_HOST_CAPS, ANY_PROJECT_ID_RE, type HostCap, type HostKeysArgs, type HostSpawnArgs } from "./projects-types";
import { hasControlChars, isSessionUuid, type SpawnCommandOptions } from "./projects-model";
import { MAIN_TAB_ID, TAB_ID_RE, tabNameFromTerminal } from "./tabs-model";

/** HostHello z możliwościami (K.6); stary demon ignoruje nieznane pole. */
export type HostHelloCaps = HostHello & { caps?: HostCap[] };
/** Fakt terminala ze znacznikiem projektu (K.6) i tabem panelu (kontrakt tabów widgetu, 14.11); stary demon
 *  ignoruje nieznane pola. */
export type HostTerminalFactNoc = HostTerminalFact & { projectId?: string | null; tabId?: string; tabName?: string; tabOrder?: number };

export interface HostStdinLike {
  writable?: boolean;
  write(data: string, cb?: (err?: Error | null) => void): unknown;
}
export interface HostProcessLike {
  pid?: number;
  stdin?: HostStdinLike | null;
}
/** To, czego host potrzebuje od TerminalSession. */
export interface HostSessionLike {
  id: number;
  name: string;
  destroyed: boolean;
  process: HostProcessLike;
  terminal: { buffer: { active: TerminalInputBuffer } };
  cwd: string | null;
  skillName: string | null;
  glyph: string;
  _lastStdoutAt: number;
  /** Rośnie przy każdym klawiszu (onData); zapisy hosta przez stdin jej nie podbijają. */
  _dockInputRevision: number;
  claudeSessionId: string | null;
  _claudeLaunchAt: number | null;
  /** MC_TERMINAL_ID nadany przy tworzeniu PTY ("" = brak). */
  mcTerminalId?: string;
  /** Projekt, w którym terminal uruchomiono (K.6); trafia do faktów, przeżywa przeładowanie widoku. */
  projectId?: string | null;
  /** Tab panelu (14.11); null albo nieznany tab = bieżący tab widoku (jak `inCurrentTab`). */
  tabId?: string | null;
}
/** To, czego host potrzebuje od TerminalView. */
export interface HostViewLike<S extends HostSessionLike> {
  /** Numer widoku z licznika pluginu, stały przez życie widoku. */
  viewNo: number;
  /** Taby panelu w kolejności rzędu (14.11). Brak = fakty bez pól tabów. */
  tabs?: ReadonlyArray<{ id: string; name: string }>;
  /** Bieżący tab widoku: tu trafia sesja bez taba albo z tabem nieznanym. */
  currentTab?: string;
  sessions: S[];
  activeSession: S | null;
  aiProvider: "claude" | "codex";
  tracker: { track(session: S, skillName: string): void } | null;
  createSession(name?: string, opts?: { cwd?: string; launch?: boolean }): S | null;
  buildAgentCmd(sessionId?: string): string;
  /** Polecenie startu nowego agenta (K.5 pkt 6). Z hosta zawsze `auto: false`. */
  buildSpawnCmd(opts: SpawnCommandOptions): string;
  switchTo(session: S): void;
}
export interface HostTrackerLike<S extends HostSessionLike> {
  getTracked(sessionId: number): { status: HostTrackerFact["status"]; reason?: string | null; lastActivityAt: number; stateChangedAt: number } | undefined;
  getStatus(sessionId: number): string | undefined;
  dismiss(sessionId: number): void;
  /** Niepuste linie od NAJNOWSZEJ. */
  readRecentLines(session: S, count: number): string[];
}

export interface PluginDockHostOptions<S extends HostSessionLike, V extends HostViewLike<S>, L> {
  vaultPath: string | null;
  /** Liście widoku terminali w kolejności getLeavesOfType. */
  leaves(): Array<{ leaf: L; view: V }>;
  /** Otwiera widok terminali, gdy żadnego nie ma (TerminalPlugin.ensureLeaf). */
  ensureLeaf(): Promise<void>;
  revealLeaf(leaf: L): void;
  tracker(): HostTrackerLike<S>;
  /** Zaufany SVG glifu sesji (getIcon Obsidiana dla skilli). */
  glyph(view: V, glyph: string): string;
  /** Obsidian na pierwszy plan; `leaf` = okno tego liścia (także wyskakujące), nie tylko główne (KLIK 16.11). */
  bringAppToFront(leaf?: L): void;
  /** Czas na echo wpisanego tekstu przed Enterem (ms, domyślnie 150). */
  echoMs?: number;
  /** Opóźnienia startu `claude -r` / `claude attach` / nowego agenta po utworzeniu PTY (domyślnie 700 / 300 / 700 ms). */
  resumeDelayMs?: number;
  attachDelayMs?: number;
  spawnDelayMs?: number;
  /** Ile nowy agent czeka po `spawnDelayMs` na zapisywalne wejście terminala, zanim start uzna za nieudany
   *  (ms, domyślnie 2500; razem z opóźnieniem mieści się w limicie RPC `spawn` demona). */
  spawnAcceptMs?: number;
  pid?: number;
  /** Znacznik instancji pluginu (ten sam co w MC_TERMINAL_ID); domyślnie losowy. */
  instanceId?: string;
  /** Zegar blokad wysyłki (testy). */
  now?: () => number;
}

interface SendLock<S> {
  token: string;
  session: S;
  process: HostProcessLike;
  stdin: HostStdinLike;
  text: string;
  mode: HostSendMode;
  inputRev: number;
  ptyPid: number;
  at: number;
  /** Codex CLI in this terminal: its composer is checked instead of the Claude Code editor. */
  agent?: HostAgent;
}

/** Blokada wysyłki, której rdzeń nie zwolnił (błąd po drugiej stronie), wygasa po tylu ms. */
const LOCK_STALE_MS = 10_000;

export class PluginDockHost<S extends HostSessionLike, V extends HostViewLike<S>, L> implements TerminalHost {
  readonly hello: HostHelloCaps;
  /** Możliwości hosta (K.6): demon trasuje spawn/keys tylko do hostów, które je zgłosiły. */
  readonly caps: HostCap[] = [...PLUGIN_HOST_CAPS];
  private readonly opts: PluginDockHostOptions<S, V, L>;
  /** Terminale otwarte z tablicy przez `claude attach` → sesja w tle, którą pokazują. */
  private readonly attached = new WeakMap<S, string>();
  private readonly locks = new Map<string, SendLock<S>>();
  private readonly echoes = new Map<ReturnType<typeof setTimeout>, (ok: boolean) => void>();
  /** Opóźnione starty `claude -r` / `claude attach` — czyszczone w dispose(). */
  private readonly launches = new Set<ReturnType<typeof setTimeout>>();
  /** Starty nowych agentów czekające na przyjęcie komendy: dispose() kończy je porażką. */
  private readonly spawnWaits = new Set<(ok: boolean) => void>();
  private readonly instance: string;
  private readonly now: () => number;
  private seq = 0;
  private disposed = false;
  /** Słuchacze zmian faktów (host-client pcha fakty od razu, nie po ≤ 1 s różnicowania). */
  private readonly changeListeners = new Set<() => void>();

  constructor(opts: PluginDockHostOptions<S, V, L>) {
    this.opts = opts;
    const pid = opts.pid ?? (typeof process !== "undefined" ? process.pid : 0);
    this.instance = opts.instanceId ?? Math.random().toString(36).slice(2, 10);
    this.now = opts.now ?? Date.now;
    this.hello = { hostId: `obsidian:${pid}:${this.instance}`, app: "obsidian", pid, vaultPath: opts.vaultPath, instanceId: this.instance, caps: [...PLUGIN_HOST_CAPS] };
  }

  /** Znacznik instancji (ten sam co w termId) — demon sprawdza nim prefiks termId faktów. */
  get instanceId(): string {
    return this.instance;
  }

  /** Połączenie z demonem zerwane (tryb daemon): oczekujące echo → cancelled, wszystkie blokady
   *  wysyłki zdjęte. Stary token nie przejdzie już submit (→ "changed"), więc po reconnect żaden
   *  Enter z poprzedniego połączenia nie trafi do terminala. */
  resetSendState(): void {
    this.cancelPending();
    this.locks.clear();
  }

  /** Plugin się wyładowuje: żadne wpisywanie już nie ruszy. */
  dispose(): void {
    this.disposed = true;
    this.changeListeners.clear();
    this.cancelPending();
    this.locks.clear();
    for (const t of this.launches) clearTimeout(t);
    this.launches.clear();
    for (const done of [...this.spawnWaits]) done(false);
  }

  /** Host sam zgłasza zmiany faktów (taby: przełączenie, przeniesienie, nowa nazwa). Klient host.sock
   *  pcha wtedy fakty od razu (z limitem factsMinMs); bez zgłoszenia i tak różnicuje co 1 s. */
  onChange(cb: () => void): () => void {
    this.changeListeners.add(cb);
    return () => { this.changeListeners.delete(cb); };
  }

  /** Zmiana stanu terminali poza tym, co host widzi sam (wołane przez plugin po zmianie tabów). */
  notifyChanged(): void {
    if (this.disposed) return;
    for (const cb of [...this.changeListeners]) { try { cb(); } catch { /* słuchacz to dodatek */ } }
  }

  termIdOf(view: V, session: S): string {
    return session.mcTerminalId || `obsidian:${this.instance}:${view.viewNo}:${session.id}`;
  }

  /** Jednorazowe wpisanie komendy startowej po podniesieniu PTY; nic po dispose() ani zamknięciu karty. */
  private launchLater(session: S, delayMs: number, run: () => void): void {
    const timer = setTimeout(() => {
      this.launches.delete(timer);
      if (this.disposed || session.destroyed) return;
      try { run(); } catch (e) { console.warn("[mc dock] terminal launch failed:", e); }
    }, delayMs);
    this.launches.add(timer);
  }

  /** Zapis komendy startowej; błąd strumienia idzie do callbacku zamiast do 'error' bez słuchacza. */
  private writeCommand(session: S, value: string): void {
    const stdin = session.process?.stdin;
    if (!stdin?.writable) return;
    stdin.write(value, (err) => { if (err) console.warn("[mc dock] terminal write failed:", err); });
  }

  /** Komenda startowa nowego agenta: po `delayMs` czeka (co 100 ms, najwyżej `spawnAcceptMs`) na zapisywalne
   *  wejście i kończy się `true` dopiero, gdy zapis do terminala się powiódł. */
  private launchConfirmed(session: S, delayMs: number, value: string): Promise<boolean> {
    const acceptMs = this.opts.spawnAcceptMs ?? 2500;
    return new Promise<boolean>((resolve) => {
      let timer: ReturnType<typeof setTimeout> | null = null;
      const later = (ms: number, fn: () => void) => {
        if (timer) { clearTimeout(timer); this.launches.delete(timer); }
        timer = setTimeout(() => { if (timer) this.launches.delete(timer); timer = null; fn(); }, ms);
        this.launches.add(timer);
      };
      const done = (ok: boolean) => {
        if (!this.spawnWaits.delete(done)) return;
        if (timer) { clearTimeout(timer); this.launches.delete(timer); timer = null; }
        resolve(ok);
      };
      this.spawnWaits.add(done);
      let left = Math.ceil(acceptMs / 100);
      const attempt = () => {
        if (this.disposed || session.destroyed) return done(false);
        const stdin = session.process?.stdin;
        if (!stdin?.writable) return left-- > 0 ? later(100, attempt) : done(false);
        // Strumień, który nie wywoła callbacku, nie zawiesza odpowiedzi ponad resztę limitu przyjęcia.
        later(Math.max(100, left * 100), () => done(false));
        try {
          stdin.write(value, (err) => { if (err) console.warn("[mc dock] terminal write failed:", err); done(!err); });
        } catch (e) { console.warn("[mc dock] terminal write failed:", e); done(false); }
      };
      later(delayMs, attempt);
    });
  }

  private find(termId: string): { leaf: L; view: V; session: S } | null {
    for (const { leaf, view } of this.opts.leaves()) {
      for (const session of view.sessions ?? []) {
        if (!session.destroyed && this.termIdOf(view, session) === termId) return { leaf, view, session };
      }
    }
    return null;
  }

  // ── Fakty ───────────────────────────────────────────────────────────────────

  terminals(): HostTerminalFactNoc[] {
    const leaves = this.opts.leaves();
    const out: HostTerminalFactNoc[] = [];
    leaves.forEach(({ view }, viewIdx) => {
      const live = (view.sessions ?? []).filter((s) => !s.destroyed);
      live.forEach((session, i) => out.push(this.factOf(view, viewIdx, leaves.length, session, i + 1, live.length)));
    });
    return out;
  }

  terminal(termId: string): HostTerminalFactNoc | null {
    return this.terminals().find((f) => f.termId === termId) ?? null;
  }

  private factOf(view: V, viewIdx: number, viewCount: number, session: S, index: number, count: number): HostTerminalFactNoc {
    const tracker = this.opts.tracker();
    const t = tracker.getTracked(session.id);
    const termId = this.termIdOf(view, session);
    const pid = session.process?.pid;
    let editorEmpty = false;
    try { editorEmpty = hasSingleLineClaudeInput(session.terminal.buffer.active, "") || hasCodexInput(session.terminal.buffer.active, ""); } catch {}
    return {
      termId,
      view: { index: viewIdx, count: viewCount },
      slot: { termNo: session.id, index, count },
      ptyPid: typeof pid === "number" ? pid : null,
      stdinWritable: !!session.process?.stdin?.writable,
      cwd: session.cwd,
      name: session.name,
      // A skill launch names the terminal after the skill — that is not the user's name.
      nameLocked: !!(session as any)._autoNameLocked
        && !(session.skillName && session.name.toLowerCase().startsWith(session.skillName.toLowerCase())),
      skill: session.skillName,
      glyphSvg: this.opts.glyph(view, session.glyph),
      active: session === view.activeSession,
      lastStdoutAt: session._lastStdoutAt,
      lastLine: this.lastLine(session),
      tracker: t ? { status: t.status, reason: t.reason ?? null, lastActivityAt: t.lastActivityAt, stateChangedAt: t.stateChangedAt } : null,
      boundSessionId: session.claudeSessionId ?? this.attached.get(session) ?? null,
      inputRev: session._dockInputRevision,
      editorEmpty,
      sending: this.locks.has(termId),
      provider: view.aiProvider,
      projectId: typeof session.projectId === "string" && ANY_PROJECT_ID_RE.test(session.projectId) ? session.projectId : null,
      ...this.tabOf(view, session),
    };
  }

  /** Tab terminala dla demona (kontrakt tabów widgetu, 14.11): tabId sesji, a gdy brak albo nieznany —
   *  bieżący tab widoku (tam panel pokazuje taką kartę); nazwa przycięta do 15 znaków jak nazwa z terminala;
   *  tabOrder = pozycja w rzędzie. Widok bez tabów (stary kształt) → brak pól. */
  private tabOf(view: V, session: S): { tabId?: string; tabName?: string; tabOrder?: number } {
    const tabs = view.tabs;
    if (!Array.isArray(tabs) || tabs.length === 0) return {};
    const own = typeof session.tabId === "string" ? tabs.findIndex((t) => t.id === session.tabId) : -1;
    let idx = own;
    if (idx < 0) idx = tabs.findIndex((t) => t.id === view.currentTab);
    if (idx < 0) idx = 0;
    const tab = tabs[idx];
    if (!tab || typeof tab.id !== "string" || !TAB_ID_RE.test(tab.id)) return {};
    return { tabId: tab.id, tabName: tabNameFromTerminal(tab.name || (tab.id === MAIN_TAB_ID ? "Main" : "Tab")), tabOrder: idx };
  }

  /** Last meaningful terminal line — skips Claude Code chrome (box borders, ❯, hints). */
  private lastLine(session: S): string {
    try {
      return dockLastLine(this.opts.tracker().readRecentLines(session, 12));
    } catch {
      return "";
    }
  }

  async readRecentLines(termId: string, n: number): Promise<string[]> {
    const hit = this.find(termId);
    if (!hit) return [];
    try {
      return this.opts.tracker().readRecentLines(hit.session, n).reverse();
    } catch {
      return [];
    }
  }

  // ── Wysyłka (dwie fazy) ─────────────────────────────────────────────────────

  /** host-ready: część dawnego dockInputReady, którą sprawdza tylko host. */
  private ready(lock: SendLock<S>, expected: string): boolean {
    const s = lock.session;
    if (this.disposed || s.destroyed || s.process !== lock.process || s.process.stdin !== lock.stdin
      || !lock.stdin.writable || s.process.pid !== lock.ptyPid || s._dockInputRevision !== lock.inputRev
      || this.opts.tracker().getStatus(s.id) === "working") return false;
    const buffer = s.terminal.buffer.active;
    if (lock.agent === "codex") return lock.mode === "commander" && hasCodexInput(buffer, expected);
    return lock.mode === "commander" ? hasCommanderInput(buffer, expected) : hasSingleLineClaudeInput(buffer, expected);
  }

  private write(stdin: HostStdinLike, value: string): Promise<void> {
    return new Promise<void>((resolve, reject) => {
      stdin.write(value, (err?: Error | null) => (err ? reject(err) : resolve()));
    });
  }

  private echo(): Promise<boolean> {
    if (this.disposed) return Promise.resolve(false);
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        this.echoes.delete(timer);
        resolve(!this.disposed);
      }, this.opts.echoMs ?? 150);
      this.echoes.set(timer, resolve);
    });
  }

  async typeText(req: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; agent?: HostAgent }):
    Promise<{ ok: true; token: string } | { ok: false; reason: HostRefusal }> {
    if (this.disposed) return { ok: false, reason: "cancelled" };
    const hit = this.find(req.termId);
    if (!hit) return { ok: false, reason: "gone" };
    const held = this.locks.get(req.termId);
    // Wygasła blokada (rdzeń nie wywołał submit/release) zostaje przejęta: jej token przestaje
    // działać (submit → "changed"), a host-ready("") niżej wymaga pustego edytora, więc nowy
    // tekst nie dopisze się do wpisanego wcześniej.
    if (held && this.now() - held.at < LOCK_STALE_MS) return { ok: false, reason: "busy" };
    if (!validVerifiedText(req.text, req.mode)) return { ok: false, reason: "bad-text" };
    const { session } = hit;
    const proc = session.process;
    const stdin = proc?.stdin;
    if (!stdin || proc.pid !== req.ptyPid || session._dockInputRevision !== req.inputRev) return { ok: false, reason: "changed" };
    const lock: SendLock<S> = {
      token: `${this.now().toString(36)}-${++this.seq}`, session, process: proc, stdin,
      text: req.text, mode: req.mode, inputRev: req.inputRev, ptyPid: req.ptyPid, at: this.now(),
      ...(req.agent === "codex" ? { agent: "codex" as const } : {}),
    };
    if (!this.ready(lock, "")) return { ok: false, reason: "not-ready" };
    this.locks.set(req.termId, lock);
    try {
      // Newlines must be editor content, never implicit Enter presses.
      await this.write(stdin, req.mode === "commander" ? `\x1b[200~${req.text}\x1b[201~` : req.text);
    } catch {
      this.locks.delete(req.termId);
      return { ok: false, reason: "write-failed" };
    }
    if (!(await this.echo())) {
      if (this.locks.get(req.termId) === lock) this.locks.delete(req.termId);
      return { ok: false, reason: "cancelled" };
    }
    return { ok: true, token: lock.token };
  }

  async submit(termId: string, token: string): Promise<{ ok: boolean; reason?: HostRefusal }> {
    const lock = this.locks.get(termId);
    if (!lock || lock.token !== token) return { ok: false, reason: "changed" };
    this.locks.delete(termId);
    // Failure here deliberately leaves the typed text for the user; it is never erased.
    if (!this.ready(lock, lock.text)) return { ok: false, reason: "not-ready" };
    try {
      await this.write(lock.stdin, "\r");
      return { ok: true };
    } catch {
      return { ok: false, reason: "write-failed" };
    }
  }

  release(termId: string, token: string): void {
    const lock = this.locks.get(termId);
    if (lock && lock.token === token) this.locks.delete(termId);
  }

  cancelPending(): void {
    for (const [timer, settle] of this.echoes) {
      clearTimeout(timer);
      settle(false);
    }
    this.echoes.clear();
  }

  // ── Fokus, wznowienie, podłączenie ──────────────────────────────────────────

  private show(leaf: L, view: V, session: S): void {
    const tracker = this.opts.tracker();
    // Same as clicking the To Review card: opening it marks it reviewed.
    if (tracker.getStatus(session.id) === "to-review") tracker.dismiss(session.id);
    this.opts.revealLeaf(leaf);
    view.switchTo(session);
    this.opts.bringAppToFront(leaf);
  }

  async focus(termId: string): Promise<"focused" | "gone"> {
    const hit = this.find(termId);
    if (!hit) return "gone";
    this.show(hit.leaf, hit.view, hit.session);
    return "focused";
  }

  /** Board "Resume": a new terminal in the session's own folder runs `claude -r <id>` once the
   *  PTY is up — the same path materializeFromSnapshot takes after a restart — bound to that session. */
  async openResume(req: { sessionId: string; cwd: string; title?: string }): Promise<HostOpenResult> {
    await this.opts.ensureLeaf();
    const leaves = this.opts.leaves();
    const first = leaves[0];
    if (!first) return { ok: false, status: 500, error: "No terminal view is open in Obsidian." };
    const { leaf, view } = first;
    if (view.aiProvider === "codex") return { ok: false, status: 500, error: "Resume needs Claude Code as the AI provider." };
    const session = view.createSession(req.title, { cwd: req.cwd, launch: false });
    if (!session) return { ok: false, status: 500, error: "Could not open a terminal (session limit reached?)." };
    session.claudeSessionId = req.sessionId;
    const cmd = view.buildAgentCmd(req.sessionId);
    // `claude -r` may fork into a new id, so the binder is re-armed to adopt it.
    this.launchLater(session, this.opts.resumeDelayMs ?? 700, () => {
      this.writeCommand(session, cmd + "\r");
      session._claudeLaunchAt = Date.now();
      view.tracker?.track(session, session.skillName ?? session.name);
    });
    this.opts.revealLeaf(leaf);
    view.switchTo(session);
    this.opts.bringAppToFront(leaf);
    const index = view.sessions.filter((s) => !s.destroyed).indexOf(session);
    return { ok: true, termId: this.termIdOf(view, session), view: { index: leaves.indexOf(first) }, slot: { termNo: session.id, index: index + 1 } };
  }

  /** A background session runs headless — open a terminal here attached to it. */
  async openAttach(req: { sessionId: string; shortId: string; name: string }): Promise<HostOpenResult> {
    if (!/^[0-9a-f-]+$/.test(req.shortId)) return { ok: false, status: 409, error: "Bad short id." };
    const first = this.opts.leaves()[0];
    if (!first) return { ok: false, status: 404, error: "No terminal view is open in Obsidian." };
    const { leaf, view } = first;
    const session = view.createSession(req.name || req.shortId);
    if (!session) return { ok: false, status: 500, error: "Could not open a terminal (session limit reached?)." };
    this.attached.set(session, req.sessionId);
    const shortId = req.shortId;
    this.launchLater(session, this.opts.attachDelayMs ?? 300, () => this.writeCommand(session, `claude attach ${shortId}\r`));
    this.show(leaf, view, session);
    const index = view.sessions.filter((s) => !s.destroyed).indexOf(session);
    return { ok: true, termId: this.termIdOf(view, session), view: { index: 0 }, slot: { termNo: session.id, index: index + 1 } };
  }

  // ── Uruchomienie agenta i przerwanie tury (runda nocna, K.6) ───────────────

  /** Demon (`POST /api/spawn`): nowy terminal w folderze projektu z agentem i pierwszą wiadomością
   *  jako argumentem startu. Zawsze bez trybu auto (K0-62), niezależnie od ustawienia widoku.
   *  Znaki sterujące albo prompt od „-” → 409 bad-text (nic nie powstaje). */
  async openSpawn(req: HostSpawnArgs): Promise<HostOpenResult> {
    if (this.disposed) return { ok: false, status: 500, error: "The plugin is unloading." };
    if (!req || typeof req.cwd !== "string" || !req.cwd.startsWith("/") || (req.provider !== "claude" && req.provider !== "codex")
      || typeof req.projectId !== "string" || !ANY_PROJECT_ID_RE.test(req.projectId)
      || (req.sessionId !== null && req.sessionId !== undefined && !isSessionUuid(req.sessionId))) {
      return { ok: false, status: 409, error: "bad-request" };
    }
    const prompt = typeof req.prompt === "string" && req.prompt.trim() ? req.prompt.trim() : null;
    const name = typeof req.name === "string" && req.name.trim() ? req.name.trim() : null;
    if (hasControlChars(prompt) || hasControlChars(name) || hasControlChars(req.cwd) || (prompt && prompt.startsWith("-"))) {
      return { ok: false, status: 409, error: "bad-text" };
    }
    await this.opts.ensureLeaf();
    const leaves = this.opts.leaves();
    const first = leaves[0];
    if (!first) return { ok: false, status: 500, error: "No terminal view is open in Obsidian." };
    const { leaf, view } = first;
    const session = view.createSession(name ?? undefined, { cwd: req.cwd, launch: false });
    if (!session) return { ok: false, status: 409, error: "Could not open a terminal (session limit reached?)." };
    session.projectId = req.projectId;
    const sessionId = req.provider === "claude" && req.sessionId ? req.sessionId : null;
    if (sessionId) session.claudeSessionId = sessionId;
    const cmd = view.buildSpawnCmd({ provider: req.provider, sessionId, prompt, name, auto: false });
    this.show(leaf, view, session);
    if (!(await this.launchConfirmed(session, this.opts.spawnDelayMs ?? 700, cmd + "\r"))) {
      return { ok: false, status: 500, error: "The new terminal did not accept the start command." };
    }
    // Claude bez nadanego id: binder dopasuje transkrypt po czasie startu.
    if (req.provider === "claude" && !sessionId) session._claudeLaunchAt = Date.now();
    view.tracker?.track(session, session.skillName ?? session.name);
    const index = view.sessions.filter((s) => !s.destroyed).indexOf(session);
    return { ok: true, termId: this.termIdOf(view, session), view: { index: leaves.indexOf(first) }, slot: { termNo: session.id, index: index + 1 } };
  }

  /** Demon (`POST /api/interrupt`): Esc do stdin PTY przerywa turę agenta; proces i terminal zostają.
   *  W trakcie wysyłki tekstu → busy (Esc skasowałby wpisywany szkic). */
  async sendKey(req: HostKeysArgs): Promise<{ ok: true } | { ok: false; reason: HostRefusal }> {
    if (this.disposed) return { ok: false, reason: "cancelled" };
    if (!req || req.key !== "esc") return { ok: false, reason: "bad-text" };
    const hit = this.find(req.termId);
    if (!hit) return { ok: false, reason: "gone" };
    const held = this.locks.get(req.termId);
    if (held && this.now() - held.at < LOCK_STALE_MS) return { ok: false, reason: "busy" };
    const stdin = hit.session.process?.stdin;
    if (!stdin?.writable) return { ok: false, reason: "write-failed" };
    try {
      await this.write(stdin, "\x1b");
      return { ok: true };
    } catch {
      return { ok: false, reason: "write-failed" };
    }
  }

  /** Terminal tego okna ma trwającą wysyłkę (plugin pyta przed lokalnym Esc). */
  isSending(termId: string): boolean {
    const held = this.locks.get(termId);
    return !!held && this.now() - held.at < LOCK_STALE_MS;
  }
}
