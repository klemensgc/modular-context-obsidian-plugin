/** Serwer host.sock (krok 9): hosty terminali (plugin Obsidiana, apka) łączą się z demonem
 *  przez gniazdo uniksowe 0600 i rozmawiają ramkami NDJSON (host-wire.ts). Trzeci rodzaj hosta,
 *  `moduleone` (moduleONE.app, K0-04a), nie ma terminali — jego fakty zawsze odpadają (pusta lista
 *  w `facts` to sygnał życia), a demon pod aplikacją zleca mu polecenia `osa` (host-osa.ts).
 *
 *  Połączenie: AWAIT_HELLO → READY → CLOSED. Pierwsza ramka musi być ważnym hello w ciągu
 *  helloMs; walidacja: wersja protokołu, token (timingSafeEqual z plikiem host.token), kształt,
 *  pid obecny w ProcTable. Po przyjęciu host trafia do HostRegistry jako RemoteHost. Każda
 *  ramka zeruje zegar bezczynności; cisza dłuższa niż idleMs albo linia ponad limit = rozłączenie.
 *  Keepalive (HOST-IDLE, 14.11): host z `keepalive: HOST_KEEPALIVE` w hello dostaje `ping` co pingMs
 *  i odpowiada `pong` z obsługi danych gniazda (timerów wtyczki Chromium w tle nie da się na to brać),
 *  a jego limit ciszy to keepaliveIdleMs. Host bez keepalive: bez pingów i limit idleMs jak dotąd.
 *  Zamknięcie połączenia oddaje host rejestrowi PRZED wyczyszczeniem jego faktów, żeby karencja
 *  rejestru (HOST_TIMING.graceMs) zachowała ostatnią migawkę.
 *  Do logu idą tylko klasy zdarzeń, hostId, pid i ścieżka exe — nigdy treść faktów ani wyników. */
import { timingSafeEqual } from "node:crypto";
import { chmod, unlink } from "node:fs/promises";
import { createServer, type Server, type Socket } from "node:net";
import {
  HOST_KEEPALIVE, HOST_PROTOCOL, HOST_TIMING,
  type DaemonErrorFrame, type DaemonFrame, type HostHelloFrame,
} from "@mc/shared";
import { NdjsonDecoder, encodeFrame, parseHostFrame, sanitizeCaps, sanitizeFacts, termIdPattern } from "./host-wire";
import { RemoteHost, type HostRegistry, type RemoteHostOptions } from "./hosts";
import type { ProcTable } from "./proc-table";
import type { LogFields } from "./logger";

export const MAX_HOST_CONNECTIONS = 16;
const HOST_ID_RE = /^[\w:.-]{1,128}$/;
const INSTANCE_RE = /^[a-z0-9]{1,16}$/;
const HOST_APPS = new Set<unknown>(["obsidian", "app", "moduleone"] satisfies HostHelloFrame["app"][]);

export interface HostSocketOptions {
  path: string;
  /** Zawartość host.token (bajty tekstu hex). */
  token: Buffer;
  procTable: Pick<ProcTable, "get" | "refresh">;
  registry: HostRegistry;
  daemonInstanceId: string;
  httpPort: () => number;
  log?: (event: string, fields?: LogFields) => void;
  /** Po przyjęciu hello (seed ustawień, import cache sędziego, ponowna próba bindu). */
  onHello?: (frame: HostHelloFrame, host: RemoteHost) => void;
  timing?: Partial<{ helloMs: number; idleMs: number; pingMs: number; keepaliveIdleMs: number }>;
  rpcTimeouts?: RemoteHostOptions["timeouts"];
  maxConnections?: number;
  /** Zegary połączeń (testy: fałszywy zegar). Domyślnie setTimeout/clearTimeout z unref. */
  timers?: SocketTimers;
}

export interface SocketTimers {
  setTimeout(fn: () => void, ms: number): unknown;
  clearTimeout(t: unknown): void;
}

const NODE_TIMERS: SocketTimers = {
  setTimeout: (fn, ms) => { const t = setTimeout(fn, ms); t.unref?.(); return t; },
  clearTimeout: (t) => clearTimeout(t as ReturnType<typeof setTimeout>),
};

interface Conn {
  socket: Socket;
  state: "await-hello" | "validating" | "ready" | "closed";
  remote: RemoteHost | null;
  hostId: string | null;
  termRe: RegExp | null;
  helloTimer: unknown;
  idleTimer: unknown;
  /** Host zgłosił keepalive: demon go pinguje, limit ciszy keepaliveIdleMs. */
  keepalive: boolean;
  pingTimer: unknown;
  pingN: number;
}

export class HostSocketServer {
  private server: Server | null = null;
  private conns = new Set<Conn>();
  private readonly o: HostSocketOptions;
  private readonly log: (event: string, fields?: LogFields) => void;
  private readonly helloMs: number;
  private readonly idleMs: number;
  private readonly pingMs: number;
  private readonly keepaliveIdleMs: number;
  private readonly tm: SocketTimers;

  constructor(opts: HostSocketOptions) {
    this.o = opts;
    this.log = opts.log ?? (() => undefined);
    this.helloMs = opts.timing?.helloMs ?? HOST_TIMING.helloMs;
    this.idleMs = opts.timing?.idleMs ?? HOST_TIMING.idleMs;
    this.pingMs = opts.timing?.pingMs ?? HOST_TIMING.pingMs;
    // Limit ciszy hosta z keepalive nigdy nie jest krótszy niż dla starego hosta.
    this.keepaliveIdleMs = Math.max(opts.timing?.keepaliveIdleMs ?? HOST_TIMING.keepaliveIdleMs, this.idleMs);
    this.tm = opts.timers ?? NODE_TIMERS;
  }

  get connections(): number { return this.conns.size; }

  /** Usuwa stare gniazdo, nasłuchuje i ustawia 0600. Odrzuca przy błędzie (wołający: exit 1). */
  async listen(): Promise<void> {
    await unlink(this.o.path).catch(() => undefined);
    const server = createServer((socket) => this.accept(socket));
    await new Promise<void>((resolve, reject) => {
      server.once("error", reject);
      server.listen(this.o.path, () => { server.off("error", reject); resolve(); });
    });
    server.on("error", (e) => this.log("socket.error", { code: (e as NodeJS.ErrnoException).code ?? "Error" }));
    await chmod(this.o.path, 0o600);
    this.server = server;
  }

  /** Zamyka nasłuch i niszczy wszystkie połączenia (hosty dostają close, RPC → „gone"). */
  async close(): Promise<void> {
    const server = this.server;
    this.server = null;
    for (const c of [...this.conns]) this.drop(c);
    if (server) await new Promise<void>((resolve) => server.close(() => resolve()));
  }

  private send(c: Conn, frame: DaemonFrame): boolean {
    if (c.state === "closed" || c.socket.destroyed || !c.socket.writable) return false;
    c.socket.write(encodeFrame(frame));
    return true;
  }

  /** Ramka error, potem zamknięcie (z twardym destroy, gdyby druga strona nie czytała). */
  private reject(c: Conn, code: DaemonErrorFrame["code"]): void {
    if (c.state === "closed") return;
    this.log("host.reject", { code, hostId: c.hostId, ...(c.keepalive ? { keepalive: 1 } : {}) });
    try { this.send(c, { t: "error", code }); } catch {}
    c.state = "closed";
    this.clearTimers(c);
    c.socket.end();
    this.tm.setTimeout(() => c.socket.destroy(), 500);
  }

  private drop(c: Conn): void {
    c.state = "closed";
    this.clearTimers(c);
    c.socket.destroy();
  }

  private clearTimers(c: Conn): void {
    if (c.helloTimer) this.tm.clearTimeout(c.helloTimer);
    if (c.idleTimer) this.tm.clearTimeout(c.idleTimer);
    if (c.pingTimer) this.tm.clearTimeout(c.pingTimer);
    c.helloTimer = c.idleTimer = c.pingTimer = null;
  }

  /** Każdy kawałek danych od hosta (dowolna ramka, także pong) zeruje zegar ciszy. */
  private touch(c: Conn): void {
    if (c.state === "closed") return;
    if (c.idleTimer) this.tm.clearTimeout(c.idleTimer);
    c.idleTimer = this.tm.setTimeout(() => this.reject(c, "idle"), c.keepalive ? this.keepaliveIdleMs : this.idleMs);
  }

  /** Ping co pingMs do hosta z keepalive, niezależnie od tego, czy host coś ostatnio przysłał. */
  private schedulePing(c: Conn): void {
    if (c.pingTimer) this.tm.clearTimeout(c.pingTimer);
    c.pingTimer = this.tm.setTimeout(() => {
      c.pingTimer = null;
      if (c.state !== "ready") return;
      this.send(c, { t: "ping", n: ++c.pingN });
      this.schedulePing(c);
    }, this.pingMs);
  }

  private accept(socket: Socket): void {
    const c: Conn = {
      socket, state: "await-hello", remote: null, hostId: null, termRe: null, helloTimer: null, idleTimer: null,
      keepalive: false, pingTimer: null, pingN: 0,
    };
    socket.on("error", () => undefined);
    if (this.conns.size >= (this.o.maxConnections ?? MAX_HOST_CONNECTIONS)) {
      this.log("host.too-many");
      this.reject(c, "too-many");
      return;
    }
    this.conns.add(c);
    c.helloTimer = this.tm.setTimeout(() => { if (c.state === "await-hello" || c.state === "validating") this.reject(c, "hello"); }, this.helloMs);
    this.touch(c);
    const decoder = new NdjsonDecoder((line) => this.onLine(c, line), () => this.reject(c, "line-too-long"));
    socket.on("data", (chunk: Buffer) => {
      if (c.state === "closed") return;
      this.touch(c);
      decoder.push(chunk);
    });
    socket.on("close", () => this.onClose(c));
  }

  private onLine(c: Conn, line: string): void {
    if (c.state === "closed") return;
    const frame = parseHostFrame(line);
    if (!frame) return;
    if (c.state === "await-hello") {
      if (frame.t !== "hello") return;
      c.state = "validating";
      void this.validate(c, frame).catch(() => this.reject(c, "hello"));
      return;
    }
    if (c.state !== "ready" || !c.remote) return;
    if (frame.t === "facts") {
      c.remote.setFacts(frame.seq, sanitizeFacts(frame.terminals, c.termRe!));
    } else if (frame.t === "result") {
      c.remote.handleResult(frame);
    }
    // pong: sam fakt przyjścia danych już wyzerował zegar ciszy (touch w obsłudze `data`).
  }

  private tokenOk(token: unknown): boolean {
    if (typeof token !== "string") return false;
    const got = Buffer.from(token, "utf8");
    const want = this.o.token;
    return got.length === want.length && timingSafeEqual(got, want);
  }

  private async validate(c: Conn, h: HostHelloFrame): Promise<void> {
    if (h.protocol !== HOST_PROTOCOL) return this.reject(c, "protocol");
    if (!this.tokenOk(h.token)) return this.reject(c, "token");
    if (typeof h.hostId !== "string" || !HOST_ID_RE.test(h.hostId) || !HOST_APPS.has(h.app)
      || !Number.isInteger(h.pid) || h.pid <= 1 || typeof h.instanceId !== "string" || !INSTANCE_RE.test(h.instanceId)
      || (h.vaultPath !== null && h.vaultPath !== undefined && typeof h.vaultPath !== "string")) return this.reject(c, "hello");
    let proc = this.o.procTable.get(h.pid);
    if (!proc) {
      await this.o.procTable.refresh();
      proc = this.o.procTable.get(h.pid);
    }
    if (c.state !== "validating") return;
    if (!proc) return this.reject(c, "pid");
    c.hostId = h.hostId;
    const keepalive = h.keepalive === HOST_KEEPALIVE;
    this.log("host.hello", {
      hostId: h.hostId, app: h.app, pid: h.pid, exe: proc.exe, caps: Array.isArray(h.caps) ? sanitizeCaps(h.caps)!.join(",") : null,
      ...(keepalive ? { keepalive: 1 } : {}),
    });
    // Ten sam hostId połączony ponownie: stare połączenie dostaje error{replaced}.
    for (const other of this.conns) {
      if (other !== c && other.hostId === h.hostId && other.state === "ready") this.reject(other, "replaced");
    }
    // Możliwości (K0-67): znane wartości; host `moduleone` nie ma terminali, więc żadnych.
    const caps = h.app === "moduleone" ? undefined : sanitizeCaps(h.caps);
    const remote = new RemoteHost({
      hello: {
        hostId: h.hostId, app: h.app, pid: h.pid, instanceId: h.instanceId,
        vaultPath: typeof h.vaultPath === "string" ? h.vaultPath.slice(0, 4096) : null,
        ...(caps ? { caps } : {}),
      },
      send: (frame) => this.send(c, frame),
      timeouts: this.o.rpcTimeouts,
    });
    c.remote = remote;
    c.termRe = termIdPattern(h.app, h.instanceId);
    c.state = "ready";
    c.keepalive = keepalive;
    if (c.helloTimer) this.tm.clearTimeout(c.helloTimer);
    c.helloTimer = null;
    try { this.o.registry.add(remote); }
    catch { return this.reject(c, "too-many"); }
    this.send(c, {
      t: "welcome", protocol: HOST_PROTOCOL, daemonInstanceId: this.o.daemonInstanceId, httpPort: this.o.httpPort(),
      ...(keepalive ? { keepalive: HOST_KEEPALIVE } : {}),
    });
    if (keepalive) { this.touch(c); this.schedulePing(c); }
    try { this.o.onHello?.(h, remote); } catch {}
  }

  private onClose(c: Conn): void {
    const was = c.state;
    c.state = "closed";
    this.clearTimers(c);
    this.conns.delete(c);
    if (c.remote) {
      // Najpierw rejestr (karencja bierze ostatnią migawkę faktów), potem RPC → „gone" i fakty hosta puste.
      this.o.registry.remove(c.remote);
      c.remote.disconnect();
      this.log("host.close", { hostId: c.hostId, was });
    }
  }
}
