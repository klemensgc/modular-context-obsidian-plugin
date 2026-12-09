/** DockHostClient — host terminali (plugin Obsidiana w dockBackend "daemon", krok 9; apka
 *  Electron, krok 13) jako klient demona dockd. Wspólna implementacja: plugin importuje ją przez
 *  re-eksport plugin/src/dock-host-client.ts, apka z "@mc/daemon/src/host-client" (głęboka ścieżka,
 *  bo index @mc/daemon ciągnie serwer tablicy z zasobami .png/.ttf/.wasm). Moduł importuje tylko
 *  @mc/shared i ./host-wire — node:net i fs/promises przez require w chwili użycia.
 *
 *  Łączy host (PluginDockHost / AppDockHost) z gniazdem ~/.modular-context/dock/host.sock: hello
 *  z tokenem, potem migawki faktów (na zmianę, nie częściej niż co 250 ms; heartbeat co 5 s) i
 *  wykonywanie poleceń demona przez metody hosta. Stany: IDLE → CONNECTING → HELLO_SENT → READY →
 *  CLOSED → BACKOFF (1, 2, 4, 8, 16, 30 s) → CONNECTING.
 *
 *  Gwarancja: nigdy Enter po rozłączeniu. Handler zamknięcia NAJPIERW synchronicznie oznacza
 *  połączenie jako zamknięte, potem resetSendState() (echo → cancelled, blokady zdjęte), a cmd
 *  submit sprawdza zamknięcie tuż przed host.submit (który robi gotowość i zapis \r w jednym ticku).
 *
 *  Keepalive (HOST-IDLE, 14.11): hello niesie `keepalive: HOST_KEEPALIVE`, a nowy demon pinguje host co
 *  5 s. Pong idzie PROSTO z obsługi danych gniazda, bez timera: Obsidian w tle dławi timery wtyczki
 *  (obserwacja: host.reject code=idle co ~29 s), więc heartbeat faktów co 5 s z setInterval nie
 *  wystarczał. Odwrotny kierunek: gdy demon zapowiedział pingi (keepalive w welcome), a od niego nic nie
 *  przyszło przez keepaliveIdleMs, klient zamyka połączenie i łączy się od nowa — ale tylko wtedy, gdy
 *  jego własny timer chodzi regularnie (spóźniony tick = przyduszony renderer albo uśpiony Mac, nie
 *  martwy demon). Stary demon nie pinguje i nie zapowiada pingów — wtedy wszystko jak dotąd. */
import {
  HOST_KEEPALIVE, HOST_PROTOCOL, HOST_TIMING,
  type DaemonCmdFrame, type DaemonFrame, type HostFrame, type HostTerminalFact, type TerminalHost,
} from "@mc/shared";
import { NdjsonDecoder, encodeFrame, parseDaemonFrame } from "./host-wire";

export interface ClientHost extends TerminalHost {
  readonly instanceId: string;
  resetSendState(): void;
}

export interface ClientTimers {
  setTimeout(fn: () => void, ms: number): unknown;
  clearTimeout(t: unknown): void;
  setInterval(fn: () => void, ms: number): unknown;
  clearInterval(t: unknown): void;
  now(): number;
}

export interface DockHostClientOptions {
  host: ClientHost;
  paths: { socket: string; token: string };
  /** Absolutny <vault>/<manifest.dir> — demon raz importuje stąd dock-judge.json. */
  pluginDir?: string;
  /** Klucze dock* z data.json (zasianie settings.json demona). */
  seed?: () => Record<string, unknown>;
  notice?: (message: string) => void;
  timers?: Partial<ClientTimers>;
  backoffMs?: number[];
  readToken?: (path: string) => Promise<string>;
  connect?: (path: string) => import("net").Socket;
  /** Stan (diagnostyka, testy). */
  onState?: (state: ClientState) => void;
  /** Zegar ścienny do terminów type/submit od demona (domyślnie Date.now — ten sam zegar maszyny). */
  wallNow?: () => number;
}

export type ClientState = "idle" | "connecting" | "hello-sent" | "ready" | "closed" | "backoff";

interface Conn {
  socket: import("net").Socket;
  closed: boolean;
  ready: boolean;
  welcomeTimer: unknown;
  /** Wypisanie z host.onChange (host, który sam zgłasza zmiany faktów — apka). */
  offChange: (() => void) | null;
  /** Ostatnie dane od demona (this.t.now()), aktualizowane w obsłudze `data`. */
  lastRxAt: number;
  /** Demon zapowiedział pingi w welcome. */
  keepalive: boolean;
  /** Ostatni tick timera faktów — do rozpoznania przyduszonego timera. */
  lastTickAt: number;
}

const BACKOFF_MS = [1000, 2000, 4000, 8000, 16000, 30000];
export const MSG_NO_DAEMON = "Modular Context: demon tablicy (dockd) nie działa. Uruchom `dockd install` albo przełącz „Dock: backend embedded/daemon”.";
export const MSG_PROTOCOL = "Modular Context: demon tablicy ma inną wersję protokołu. Zaktualizuj dockd (dockd install) albo przełącz na backend embedded.";

export class DockHostClient {
  private readonly o: DockHostClientOptions;
  private readonly t: ClientTimers;
  private readonly backoff: number[];
  private current: Conn | null = null;
  private started = false;
  private attempt = 0;
  private retryTimer: unknown = null;
  private diffTimer: unknown = null;
  private pushTimer: unknown = null;
  private noticed = false;
  private protocolNoticed = false;
  private forceProtocolBackoff = false;
  private seq = 0;
  private lastJson = "";
  private lastSentAt = -Infinity;
  private stateValue: ClientState = "idle";
  /** Port HTTP tablicy z ramki welcome. */
  httpPort: number | null = null;
  daemonInstanceId: string | null = null;

  constructor(opts: DockHostClientOptions) {
    this.o = opts;
    this.backoff = opts.backoffMs ?? BACKOFF_MS;
    const tm = opts.timers;
    this.t = {
      setTimeout: tm?.setTimeout ? (fn, ms) => tm.setTimeout!(fn, ms) : (fn, ms) => { const h = setTimeout(fn, ms); (h as any).unref?.(); return h; },
      clearTimeout: tm?.clearTimeout ? (h) => tm.clearTimeout!(h) : (h) => clearTimeout(h as ReturnType<typeof setTimeout>),
      setInterval: tm?.setInterval ? (fn, ms) => tm.setInterval!(fn, ms) : (fn, ms) => { const h = setInterval(fn, ms); (h as any).unref?.(); return h; },
      clearInterval: tm?.clearInterval ? (h) => tm.clearInterval!(h) : (h) => clearInterval(h as ReturnType<typeof setInterval>),
      now: tm?.now ? () => tm.now!() : Date.now,
    };
  }

  get state(): ClientState { return this.stateValue; }
  /** Czy w tym start() pokazano już Notice o braku demona. */
  get noticeShown(): boolean { return this.noticed; }
  get connected(): boolean { return this.stateValue === "ready"; }

  private setState(s: ClientState): void {
    this.stateValue = s;
    try { this.o.onState?.(s); } catch {}
  }

  start(): void {
    if (this.started) return;
    this.started = true;
    this.noticed = false;
    this.attempt = 0;
    void this.connect();
  }

  stop(): void {
    this.started = false;
    if (this.retryTimer) { this.t.clearTimeout(this.retryTimer); this.retryTimer = null; }
    const c = this.current;
    if (c) this.closeConn(c);
    this.current = null;
    this.o.host.resetSendState();
    this.setState("idle");
  }

  private notify(kind: "no-daemon" | "protocol"): void {
    if (kind === "protocol") {
      if (this.protocolNoticed) return;
      this.protocolNoticed = true;
      this.o.notice?.(MSG_PROTOCOL);
      return;
    }
    if (this.noticed) return;
    this.noticed = true;
    this.o.notice?.(MSG_NO_DAEMON);
  }

  private async connect(): Promise<void> {
    if (!this.started || this.current) return;
    this.setState("connecting");
    let token: string;
    try {
      const read = this.o.readToken ?? (async (p: string) => (await (require("fs/promises") as typeof import("fs/promises")).readFile(p, "utf8")));
      token = (await read(this.o.paths.token)).trim();
      if (!token) throw new Error("empty token");
    } catch {
      if (!this.started) return;
      this.notify("no-daemon");
      this.scheduleRetry();
      return;
    }
    if (!this.started || this.current) return;
    let socket: import("net").Socket;
    try {
      socket = this.o.connect ? this.o.connect(this.o.paths.socket) : (require("net") as typeof import("net")).createConnection(this.o.paths.socket);
    } catch {
      this.notify("no-daemon");
      this.scheduleRetry();
      return;
    }
    const conn: Conn = { socket, closed: false, ready: false, welcomeTimer: null, offChange: null, lastRxAt: this.t.now(), keepalive: false, lastTickAt: 0 };
    this.current = conn;
    const decoder = new NdjsonDecoder((line) => this.onLine(conn, line), () => this.closeConn(conn));
    socket.on("connect", () => {
      if (conn.closed) return;
      const h = this.o.host.hello;
      let seed: Record<string, unknown> | undefined;
      try { seed = this.o.seed?.(); } catch {}
      // Możliwości (K0-67): z hello hosta, a gdy ich tam nie ma — z pola `caps` hosta.
      const caps = h.caps ?? this.o.host.caps;
      this.send(conn, {
        t: "hello", protocol: HOST_PROTOCOL, token, hostId: h.hostId, app: h.app, pid: h.pid, vaultPath: h.vaultPath,
        instanceId: this.o.host.instanceId,
        keepalive: HOST_KEEPALIVE,
        ...(Array.isArray(caps) ? { caps: [...caps] } : {}),
        ...(this.o.pluginDir ? { pluginDir: this.o.pluginDir } : {}),
        ...(seed ? { settingsSeed: seed } : {}),
      });
      this.setState("hello-sent");
      conn.welcomeTimer = this.t.setTimeout(() => { if (!conn.ready) this.closeConn(conn); }, HOST_TIMING.welcomeMs);
    });
    socket.on("data", (chunk: Buffer) => {
      if (conn.closed) return;
      conn.lastRxAt = this.t.now();
      decoder.push(chunk);
    });
    socket.on("error", (e: NodeJS.ErrnoException) => {
      if (e?.code === "ENOENT" || e?.code === "ECONNREFUSED") this.notify("no-daemon");
    });
    const onEnd = () => this.onClosed(conn);
    socket.on("close", onEnd);
    socket.on("end", onEnd);
  }

  private send(conn: Conn, frame: HostFrame): boolean {
    if (conn.closed || conn.socket.destroyed || !conn.socket.writable) return false;
    conn.socket.write(encodeFrame(frame));
    return true;
  }

  private closeConn(conn: Conn): void {
    this.onClosed(conn);
    try { conn.socket.destroy(); } catch {}
  }

  /** Zamknięcie połączenia: NAJPIERW closed = true (synchronicznie), potem reset wysyłki hosta. */
  private onClosed(conn: Conn): void {
    if (conn.closed) return;
    conn.closed = true;
    this.o.host.resetSendState();
    if (conn.welcomeTimer) this.t.clearTimeout(conn.welcomeTimer);
    if (conn.offChange) { try { conn.offChange(); } catch {} conn.offChange = null; }
    if (this.current !== conn) return;
    this.current = null;
    this.stopPushing();
    this.setState("closed");
    if (this.started) this.scheduleRetry();
  }

  private scheduleRetry(): void {
    if (!this.started || this.retryTimer) return;
    let delay = this.backoff[Math.min(this.attempt, this.backoff.length - 1)];
    if (this.forceProtocolBackoff) { delay = this.backoff[this.backoff.length - 1]; this.forceProtocolBackoff = false; }
    this.attempt++;
    this.setState("backoff");
    this.retryTimer = this.t.setTimeout(() => { this.retryTimer = null; void this.connect(); }, delay);
  }

  private onLine(conn: Conn, line: string): void {
    if (conn.closed) return;
    const frame = parseDaemonFrame(line) as DaemonFrame | null;
    if (!frame) return;
    if (frame.t === "welcome") {
      if (frame.protocol !== HOST_PROTOCOL) { this.notify("protocol"); this.forceProtocolBackoff = true; this.closeConn(conn); return; }
      conn.ready = true;
      if (conn.welcomeTimer) this.t.clearTimeout(conn.welcomeTimer);
      conn.welcomeTimer = null;
      this.httpPort = frame.httpPort;
      this.daemonInstanceId = frame.daemonInstanceId;
      conn.keepalive = frame.keepalive === HOST_KEEPALIVE;
      this.attempt = 0;
      this.setState("ready");
      this.startPushing(conn);
      return;
    }
    if (frame.t === "error") {
      if (frame.code === "protocol") { this.notify("protocol"); this.forceProtocolBackoff = true; }
      this.closeConn(conn);
      return;
    }
    // Pong od razu, w tym samym zdarzeniu danych: bez timera (nieduszone). Zaraz po nim ten sam ping
    // napędza fakty: w tle setInterval potrafi milczeć dłużej niż 15 s, a bez reconnectu co ~29 s
    // (który dawał świeżą migawkę po welcome) lastLine/taby by się starzały. pushFacts wysyła tylko
    // zmianę albo heartbeat (≥ heartbeatMs), więc świeżość ≤ pingMs niezależnie od timerów klienta.
    if (frame.t === "ping") {
      if (!conn.ready) return;
      this.send(conn, { t: "pong", n: frame.n });
      this.pushFacts(conn, false);
      return;
    }
    if (frame.t === "cmd" && conn.ready && conn === this.current && !conn.closed) void this.handle(conn, frame);
  }

  // ── Fakty ───────────────────────────────────────────────────────────────────

  private startPushing(conn: Conn): void {
    this.stopPushing();
    this.lastJson = "";
    this.lastSentAt = -Infinity;
    this.pushFacts(conn, true);
    conn.lastTickAt = this.t.now();
    this.diffTimer = this.t.setInterval(() => { if (this.watchdog(conn)) this.pushFacts(conn, false); }, HOST_TIMING.factsDiffMs);
    // Host, który sam zgłasza zmiany (apka: fakty z renderera), dostaje push od razu, nie po ≤1 s
    // (limit factsMinMs dalej obowiązuje). PluginDockHost nie ma onChange — bez zmian.
    if (this.o.host.onChange && !conn.offChange) {
      try { conn.offChange = this.o.host.onChange(() => this.pushFacts(conn, false)); } catch {}
    }
  }

  private stopPushing(): void {
    if (this.diffTimer) this.t.clearInterval(this.diffTimer);
    if (this.pushTimer) this.t.clearTimeout(this.pushTimer);
    this.diffTimer = this.pushTimer = null;
  }

  /** Demon zapowiedział pingi, a od keepaliveIdleMs nic od niego nie przyszło → zamknięcie i reconnect.
   *  Tylko przy regularnym ticku (poprzedni ≤ 3 × factsDiffMs temu): spóźniony tick znaczy przyduszony
   *  renderer albo uśpiony Mac, a wtedy pingi mogą jeszcze czekać w kolejce. false = połączenie zamknięte. */
  private watchdog(conn: Conn): boolean {
    const now = this.t.now();
    const regular = now - conn.lastTickAt <= 3 * HOST_TIMING.factsDiffMs;
    conn.lastTickAt = now;
    if (!conn.keepalive || !regular || conn.closed) return true;
    if (now - conn.lastRxAt <= HOST_TIMING.keepaliveIdleMs) return true;
    this.closeConn(conn);
    return false;
  }

  /** Push przy zmianie (albo wymuszony po poleceniu), nie częściej niż factsMinMs; heartbeat co heartbeatMs. */
  private pushFacts(conn: Conn, force: boolean): void {
    if (conn.closed || conn !== this.current || !conn.ready) return;
    let terminals: HostTerminalFact[];
    try { terminals = this.o.host.terminals(); } catch { return; }
    const json = JSON.stringify(terminals);
    const now = this.t.now();
    const heartbeat = now - this.lastSentAt >= HOST_TIMING.heartbeatMs;
    if (!force && !heartbeat && json === this.lastJson) return;
    const wait = this.lastSentAt + HOST_TIMING.factsMinMs - now;
    if (wait > 0) {
      if (!this.pushTimer) this.pushTimer = this.t.setTimeout(() => { this.pushTimer = null; this.pushFacts(conn, true); }, wait);
      return;
    }
    this.lastJson = json;
    this.lastSentAt = now;
    this.send(conn, { t: "facts", seq: ++this.seq, terminals: JSON.parse(json) });
  }

  // ── Polecenia ───────────────────────────────────────────────────────────────

  private async handle(conn: Conn, cmd: DaemonCmdFrame): Promise<void> {
    const host = this.o.host;
    const reply = (ok: boolean, value: unknown) => {
      if (conn.closed || conn !== this.current) return;
      this.send(conn, ok ? { t: "result", reqId: cmd.reqId, ok: true, value } : { t: "result", reqId: cmd.reqId, ok: false, error: String(value) });
    };
    // Termin demona: przy przyciętym rendererze komenda przychodzi po timeoucie RPC — rdzeń już
    // dostał „cancelled", więc nic nie wpisujemy (tekst w edytorze ani spóźniony Enter).
    const expired = (deadline: unknown) =>
      typeof deadline === "number" && (this.o.wallNow ?? Date.now)() > deadline - HOST_TIMING.deadlineMarginMs;
    try {
      let value: unknown;
      switch (cmd.op) {
        case "lines": value = await host.readRecentLines(cmd.args.termId, cmd.args.n); break;
        case "type":
          if (expired(cmd.args.deadline)) { reply(true, { ok: false, reason: "cancelled" }); return; }
          value = await host.typeText(cmd.args);
          break;
        case "submit":
          // Ostatnia chwila przed Enterem: połączenie zamknięte albo po terminie = nic nie wysyłamy.
          if (conn.closed) return;
          if (expired(cmd.args.deadline)) { reply(true, { ok: false, reason: "cancelled" }); return; }
          value = await host.submit(cmd.args.termId, cmd.args.token, cmd.args.deadline);
          break;
        case "release": host.release(cmd.args.termId, cmd.args.token); break;
        case "cancel": host.cancelPending(); break;
        case "focus": value = await host.focus(cmd.args.termId); break;
        case "resume": value = await host.openResume(cmd.args); break;
        case "attach": value = await host.openAttach(cmd.args); break;
        // K.6: host bez metody odpowiada odmową, nigdy fałszywym sukcesem.
        case "spawn": value = host.openSpawn ? await host.openSpawn(cmd.args) : { ok: false, status: 500, error: "spawn unsupported" }; break;
        case "keys": value = host.sendKey ? await host.sendKey(cmd.args) : { ok: false, reason: "write-failed" }; break;
        default: return;
      }
      if (cmd.op !== "release" && cmd.op !== "cancel") reply(true, value);
    } catch (e) {
      if (cmd.op !== "release" && cmd.op !== "cancel") reply(false, (e as Error)?.name ?? "Error");
    }
    if (cmd.op !== "lines") this.pushFacts(conn, true);
  }
}

export const MSG_NO_BOARD = "Modular Context: demon tablicy nie odpowiada (dockd status / dockd doctor).";

export interface AwaitDaemonOptions {
  /** true = port obsługuje dockd (GET /api/health z mode:"daemon"). */
  health: (port: number) => Promise<boolean>;
  port: () => number;
  timeoutMs?: number;
  intervalMs?: number;
  /** Zatrzymaj klienta przy porażce — WYŁĄCZNIE w ścieżce, która jednocześnie zapisuje
   *  dockServer=false (przełącznik w ustawieniach). Każda inna ścieżka zostawia klienta z jego
   *  backoffem 1→30 s, żeby dołączył sam, gdy demon wstanie (np. restart przez launchd). */
  stopOnFail?: boolean;
  cancelled?: () => boolean;
  notice?: (message: string) => void;
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
}

/** Start klienta i czekanie (domyślnie do 3 s) na tablicę demona. false = demon nie odpowiada:
 *  jeden Notice (chyba że klient już pokazał swój), klient dalej próbuje, o ile nie stopOnFail. */
export async function startAndAwaitDaemon(client: DockHostClient, o: AwaitDaemonOptions): Promise<boolean> {
  const now = o.now ?? Date.now;
  const sleep = o.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  client.start();
  const end = now() + (o.timeoutMs ?? 3000);
  for (;;) {
    if (await o.health(o.port())) return true;
    if (now() >= end || o.cancelled?.()) break;
    await sleep(o.intervalMs ?? 300);
  }
  if (!client.noticeShown) o.notice?.(MSG_NO_BOARD);
  if (o.stopOnFail) client.stop();
  return false;
}
