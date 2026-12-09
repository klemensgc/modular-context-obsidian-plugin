/** WP-REMOTE (plan §4, §6, §7, §8.1): FURTKA — osobny `http.Server` na 127.0.0.1:<remotePort> z WŁASNYM
 *  handlerem. Nie przekazuje niczego do `handle()` z dock-server.ts; tras `/api/*` i `/hook/*` tu nie ma.
 *
 *  Gniazdo istnieje tylko, gdy: jest nadzorca (`remote.hello`), ostatni `remote.state` ma `enabled:true`,
 *  `origin` jest ustawiony, konto ma hasło albo passkey i znany jest port. Stan (`status`): off · listening ·
 *  port-busy (ponowienie co 10 s, bez przejmowania) · no-origin · no-credential · no-port · no-supervisor ·
 *  bad-state. Wyłączenie = zamknięcie gniazda, zerwanie połączeń (także w locie), wymazanie stanu furtki.
 *
 *  Filtr każdego żądania, w tej kolejności (§4): 1) ścieżka i metoda z białej listy (reszta 404, OPTIONS 403);
 *  2) Host = host z `origin` (403 wrong-host); 3) POST: Origin = origin, JSON, ≤ 64 KB, Sec-Fetch-Site
 *  same-origin (403 bad-origin / 415 / 413); 4) `tailnetOnly` + host *.ts.net: niepusty Tailscale-User-Login
 *  (403 not-tailnet); 5) 1200 żądań/min (429); 6) nagłówki bezpieczeństwa, gzip > 1 KB.
 *
 *  Tożsamość zdalnego klienta = sesja konta + podpis klucza urządzenia (koperta §7), nie peer guard — klient
 *  nie jest procesem na Macu. Lokalny agent pukający do furtki jest tu takim samym nieznajomym jak sieć.
 *  Dziennik: tylko klasy zdarzeń; nigdy hasło, żeton, klucz, treść. */
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { gzipSync } from "node:zlib";
import { getRemoteAsset, REMOTE_PAGE_BUILD } from "../remote-page/index";
import type { PeerInfo } from "../core/peer-guard";
import type { RemoteAuthority } from "./authority";
import type { RemoteAudit } from "./audit";
import { checkEnvelope, enrollProofString, sameKey, SeqWindow, verifyP256 } from "./envelope";
import { BAD_ENVELOPE_PER_MIN, GATE_REQUESTS_PER_MIN, KeyedWindows, PASSWORD_FAIL_DELAY_MS, PasswordLimiter, SlidingWindow } from "./limits";
import { verifyPassword } from "./password";
import { PENDING_ID, PendingDevices, pendingProofString, type PendingEntry } from "./pending";
import { fromB64url, rpIdOf, verifyAssertion, verifyRegistration } from "./webauthn";
import { firstValidIat, issueSession, SESSION_RENEW_AFTER_MS, signoutValidAfter } from "./session-token";
import { cleanName, DEVICE_ID, DEVICE_KINDS, MAX_ACTIVE_DEVICES, MAX_PASSKEYS, sanitizeJwkP256, type DeviceKind, type JwkP256, type RemoteDevice, type RemoteState } from "./state-schema";

export type GateStatus = "off" | "listening" | "port-busy" | "no-origin" | "no-credential" | "no-port" | "no-supervisor" | "bad-state";

export const GATE_RETRY_MS = 10_000;
export const NONCE_TTL_MS = 120_000;
export const NONCE_MAX = 64;
export const BODY_MAX = 64 * 1024;
export const TOUCH_EVERY_MS = 10 * 60 * 1000;
/** Passkey (§6): 10 porażek w 15 min → 429; wyzwanie WebAuthn ważne 120 s, najwyżej 64 naraz. */
export const PASSKEY_FAIL_MAX = 10;
export const PASSKEY_FAIL_WINDOW_MS = 15 * 60 * 1000;
export const CHALLENGE_TTL_MS = 120_000;
export const CHALLENGE_MAX = 64;
export const WEBAUTHN_TIMEOUT_MS = 60_000;

interface Challenge { exp: number; purpose: "login" | "register"; nonce?: string; deviceId?: string }

const CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; "
  + "manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/** Biała lista POST (§8.1). GET: `/`, `/r/api/hello` i pliki strony z `getRemoteAsset`. */
/** Glauka na telefonie: arkusz klatek peta (ten sam plik co dla aplikacji, `/assets/pet/glauka/sheet` tablicy).
 *  Jedna stała ścieżka GET; plik wskazuje usługa (`petSheet`), nigdy żądanie. Dostęp tylko z biletem wydanym
 *  zalogowanemu urządzeniu przez kopertę `pet.get` (HMAC kluczem sesji; wylogowanie i odwołanie go unieważniają). */
export const PET_PATH = "/r/pet/glauka";
/** Stały limit odpowiedzi (arkusz 8×11 komórek 192×208 w WebP/PNG ma kilka MB). */
export const PET_SHEET_MAX = 8 * 1024 * 1024;
/** Bilet ważny w obrębie doby (+ poprzednia doba): adres stały przez dzień, więc przeglądarka trzyma obraz w pamięci podręcznej. */
export const PET_TICKET_DAY_MS = 24 * 60 * 60 * 1000;
const PET_TICKET_RE = /^(dev_[0-9a-f]{16})\.(\d{1,8})\.([A-Za-z0-9_-]{43})$/;

const POST_ROUTES = new Set(["/r/api/login/password", "/r/api/login/passkey/begin", "/r/api/login/passkey/finish", "/r/api/login/pending", "/r/api/call"]);

export class RemoteCallError extends Error {
  constructor(readonly status: number, readonly code: string, readonly extra: Record<string, unknown> = {}) { super(code); }
}

export interface CallContext {
  device: Readonly<RemoteDevice>;
  body: Record<string, unknown>;
  now: number;
  state: Readonly<RemoteState>;
  /** Syntetyczny klient do audytu i wywołań w procesie (plan §3 p. 3). */
  peer: PeerInfo;
  /** Przerwane, gdy klient się rozłączy albo furtka się zamknie (długie odpytywanie, fala 2). */
  signal: AbortSignal;
}
export type KindHandler = (ctx: CallContext) => Promise<unknown> | unknown;

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface RemoteGateOptions {
  authority: RemoteAuthority;
  /** `DockPaths.remotePort`; null = `no-port`. */
  port: number | null;
  log?: LogFn;
  audit?: RemoteAudit | null;
  now?: () => number;
  retryMs?: number;
  /** Minimalny czas odpowiedzi przy złym haśle (≥ 400 ms; mniej tylko w testach). */
  failDelayMs?: number;
  /** Arkusz Glauki (ścieżka ustalona przez usługę); brak = telefon nie dostaje sowy. */
  petSheet?: ((maxBytes: number) => Buffer | null) | null;
}

export class RemoteGate {
  private server: Server | null = null;
  private _status: GateStatus = "no-supervisor";
  private gen = 0;
  private running = false;
  private again = false;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private closed = false;
  private wasLocked = false;
  // Stan furtki (wymazywany przy każdym zamknięciu).
  private nonces = new Map<string, number>();
  private windows = new Map<string, SeqWindow>();
  private touched = new Map<string, number>();
  /** Czas otwarcia gniazda: koperty starsze to powtórki sprzed restartu (szlif 6). */
  private openedAt = 0;
  private readonly limiter = new PasswordLimiter();
  private readonly badEnvelopes = new KeyedWindows(BAD_ENVELOPE_PER_MIN, 60_000);
  private readonly requests = new SlidingWindow(GATE_REQUESTS_PER_MIN, 60_000);
  private readonly passkeyFails = new SlidingWindow(PASSKEY_FAIL_MAX, PASSKEY_FAIL_WINDOW_MS);
  private challenges = new Map<string, Challenge>();
  private polls = new Map<string, number>();
  /** Trwające wywołania urządzeń: odwołanie albo wylogowanie przerywa ich `signal` (`dropStaleCalls`). */
  private inflight = new Map<string, Set<{ ac: AbortController; iat: number; sessionKey: string }>>();
  /** Urządzenia czekające na zgodę na Macu (fala 3). */
  readonly pending: PendingDevices;
  /** Statystyka powiadomień do `sync` (ustawia `installPush`). */
  pushStatus: (() => { sent: number; failed: number; lastError: string | null }) | null = null;
  private readonly kinds = new Map<string, KindHandler>();
  private readonly now: () => number;
  private readonly log: LogFn;
  private readonly off: () => void;
  private settledWaiters: Array<() => void> = [];
  private readonly closeListeners = new Set<() => void>();
  lastLoginAt: number | null = null;
  lastRequestAt: number | null = null;

  constructor(private readonly opts: RemoteGateOptions) {
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
    this.pending = new PendingDevices(this.now);
    this.registerKind("device.me", (c) => this.deviceMe(c));
    this.registerKind("passkey.register.begin", (c) => this.passkeyRegisterBegin(c));
    this.registerKind("passkey.register.finish", (c) => this.passkeyRegisterFinish(c));
    this.registerKind("session.signout", (c) => this.signout(c));
    this.registerKind("pet.get", (c) => this.petGet(c));
    this.off = opts.authority.onChange(() => this.onAuthority());
    this.onAuthority();
  }

  get status(): GateStatus { return this._status; }
  get port(): number | null { return this.opts.port; }
  get listening(): boolean { return !!this.server && this._status === "listening"; }

  /** Rejestr rodzajów koperty (fala 2 dokłada `state.get`, `answer`…). Drugi raz ten sam rodzaj = błąd. */
  registerKind(kind: string, handler: KindHandler): void {
    if (!/^[a-z][a-z0-9.-]{0,63}$/.test(kind)) throw new Error(`zły rodzaj koperty: ${kind}`);
    if (this.kinds.has(kind)) throw new Error(`rodzaj już zarejestrowany: ${kind}`);
    this.kinds.set(kind, handler);
  }

  /** Nazwy zarejestrowanych rodzajów (testy pilnują, że żaden nie sięga Multiplayera). */
  get kindNames(): string[] { return [...this.kinds.keys()].sort(); }

  /** Słuchacz zamknięcia gniazda (wyłączenie, zły stan, stop usługi): fala 2 kasuje kolejkę i długie odpytania. */
  onClose(cb: () => void): () => void {
    this.closeListeners.add(cb);
    return () => { this.closeListeners.delete(cb); };
  }

  /** Rozwiązuje się, gdy pętla uzgadniania stanu skończy bieżącą pracę (testy). */
  settled(): Promise<void> {
    if (!this.running) return Promise.resolve();
    return new Promise((r) => this.settledWaiters.push(r));
  }

  async close(): Promise<void> {
    this.closed = true;
    this.off();
    await this.settled();
    await this.closeServer();
    this._status = "off";
  }

  // ── Cykl życia ──

  private onAuthority(): void {
    const locked = !!this.opts.authority.state?.account.lock;
    // Odblokowanie na Macu (nowy stan z lock:null) zeruje liczniki haseł.
    if (this.wasLocked && !locked) this.limiter.reset();
    this.wasLocked = locked;
    this.dropStaleCalls();
    // Zgoda na Macu = urządzenie z tym id i kluczem w nowym stanie.
    for (const e of this.pending.reconcile(this.opts.authority.state)) {
      this.log("remote.pending.settled", { outcome: e.phase });
      this.opts.audit?.write({ ts: this.now(), ev: "pending", device: e.device.id, outcome: e.phase });
    }
    this.kick();
  }

  /** Powód, dla którego żeton wywołania przestał być ważny w bieżącym stanie (odwołanie, wylogowanie, nowy klucz
   *  sesji, wyłączony dostęp); null = nadal ważny. */
  private staleSession(deviceId: string, iat: number, sessionKey: string): { status: number; error: string } | null {
    const s = this.opts.authority.state;
    if (!s || !s.enabled || s.sessionKey !== sessionKey) return { status: 401, error: "no-session" };
    const d = s.devices.find((x) => x.id === deviceId);
    if (!d) return { status: 401, error: "unknown-device" };
    if (d.revokedAt !== null) return { status: 403, error: "device-revoked" };
    if (iat < firstValidIat(d.validAfter)) return { status: 401, error: "no-session" };
    return null;
  }

  /** Przerywa trwające wywołania urządzeń, których żeton stracił ważność (np. plan Glauki po Revoke). */
  private dropStaleCalls(): void {
    for (const [id, set] of this.inflight) for (const c of set) if (this.staleSession(id, c.iat, c.sessionKey)) c.ac.abort();
  }

  /** Stan docelowy bez gniazda. */
  private desired(): GateStatus {
    const a = this.opts.authority;
    if (this.closed) return "off";
    if (a.phase === "no-supervisor") return "no-supervisor";
    if (a.phase === "bad-state") return "bad-state";
    const s = a.state;
    if (!s || !s.enabled) return "off";
    if (this.opts.port === null) return "no-port";
    if (!s.origin) return "no-origin";
    if (!s.account.password && s.account.passkeys.length === 0) return "no-credential";
    return "listening";
  }

  private kick(): void {
    if (this.running) { this.again = true; return; }
    this.running = true;
    void this.loop();
  }

  private async loop(): Promise<void> {
    try {
      do {
        this.again = false;
        await this.step();
      } while (this.again);
    } finally {
      this.running = false;
      const w = this.settledWaiters;
      this.settledWaiters = [];
      for (const r of w) r();
    }
  }

  private async step(): Promise<void> {
    const want = this.desired();
    if (want !== "listening") {
      if (this.retryTimer) { clearTimeout(this.retryTimer); this.retryTimer = null; }
      if (this.server) await this.closeServer();
      if (this._status !== want) this.log("remote.gate.state", { gate: want });
      this._status = want;
      return;
    }
    if (this.server) { this._status = "listening"; return; }
    if (this.retryTimer) return; // port zajęty — czekamy na ponowienie
    await this.open();
  }

  private open(): Promise<void> {
    const port = this.opts.port!;
    return new Promise((resolve) => {
      const server = createServer((req, res) => {
        void this.handle(req, res).catch(() => {
          if (!res.headersSent && !res.destroyed) this.json(req, res, 500, { ok: false, error: "internal" });
          else res.destroy();
        });
      });
      server.requestTimeout = 30_000;
      server.headersTimeout = 15_000;
      server.keepAliveTimeout = 5_000;
      const onError = (e: NodeJS.ErrnoException) => {
        server.close();
        this._status = "port-busy";
        this.log("remote.gate.port-busy", { code: typeof e.code === "string" ? e.code : "error" });
        this.retryTimer = setTimeout(() => { this.retryTimer = null; this.kick(); }, this.opts.retryMs ?? GATE_RETRY_MS);
        this.retryTimer.unref?.();
        resolve();
      };
      server.once("error", onError);
      // Wyłącznie pętla zwrotna: do telefonu niesie ją `tailscale serve` (TLS kończy się w tailscaled).
      server.listen(port, "127.0.0.1", () => {
        server.off("error", onError);
        server.on("error", () => undefined);
        this.server = server;
        this.openedAt = this.now();
        this._status = "listening";
        this.log("remote.gate.listening", { port });
        resolve();
      });
    });
  }

  private async closeServer(): Promise<void> {
    this.gen++;
    this.nonces.clear();
    this.windows.clear();
    this.touched.clear();
    this.limiter.busy = false;
    this.badEnvelopes.clear();
    this.passkeyFails.clear();
    this.challenges.clear();
    this.polls.clear();
    this.pending.clear();
    const server = this.server;
    this.server = null;
    if (!server) return;
    for (const cb of [...this.closeListeners]) { try { cb(); } catch { /* słuchacz nie zatrzymuje zamknięcia */ } }
    await new Promise<void>((resolve) => {
      const t = setTimeout(resolve, 500);
      t.unref?.();
      server.close(() => { clearTimeout(t); resolve(); });
      server.closeAllConnections?.();
    });
    this.log("remote.gate.closed");
  }

  /** Pola `remote` w GET /api/capabilities i status w `sync` — bez sekretów. */
  capabilities(): { available: true; enabled: boolean; gate: GateStatus; port: number | null } {
    return { available: true, enabled: !!this.opts.authority.state?.enabled, gate: this._status, port: this.opts.port };
  }

  syncStatus(): Record<string, unknown> {
    const s = this.opts.authority.state;
    return {
      gate: this._status, port: this.opts.port, origin: s?.origin ?? null, locked: !!s?.account.lock,
      lastLoginAt: this.lastLoginAt, lastRequestAt: this.lastRequestAt,
      activeDevices: s ? s.devices.filter((d) => d.revokedAt === null).map((d) => d.id) : [],
      push: this.pushStatus?.() ?? { sent: 0, failed: 0, lastError: null },
    };
  }

  /** Czekające urządzenia do `sync` → `pending` (§5.3). */
  pendingList() { return this.pending.syncList(); }

  /** Ramka `remote.deny`. */
  denyPending(pendingId: string): boolean {
    const ok = this.pending.deny(pendingId);
    if (ok) this.log("remote.pending.settled", { outcome: "denied" });
    return ok;
  }

  /** Kiedy urządzenie ostatnio odpytywało stan (`state.get`) — planista powiadomień pomija je przez 30 s. */
  lastPollAt(deviceId: string): number | null { return this.polls.get(deviceId) ?? null; }

  // ── Obsługa żądań ──

  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const gen = this.gen;
    const state = this.opts.authority.state;
    if (!state || !state.origin || this._status !== "listening") { res.destroy(); return; }
    const origin = state.origin;
    const method = req.method ?? "GET";
    const url = new URL(req.url ?? "/", "http://gate.invalid");
    const path = url.pathname;

    // 1. Biała lista.
    if (method === "OPTIONS") return this.text(req, res, 403, "Forbidden");
    const isGet = method === "GET" || method === "HEAD";
    const route = isGet
      ? (path === "/" || path === "/r/api/hello" || path === PET_PATH || (path.startsWith("/r/") && !path.startsWith("/r/api/") && getRemoteAsset(path)) ? path : null)
      : method === "POST" && POST_ROUTES.has(path) ? path : null;
    if (!route) return this.text(req, res, 404, "Not found");

    // 2. Host.
    const o = new URL(origin);
    const host = req.headers.host;
    const defaultPort = o.protocol === "https:" ? "443" : "80";
    const hostOk = typeof host === "string" && (host === o.host || (!o.port && host === `${o.hostname}:${defaultPort}`));
    if (!hostOk) return this.json(req, res, 403, { ok: false, error: "wrong-host" });

    // 3. POST: Origin, typ, rozmiar, Sec-Fetch-Site.
    if (method === "POST") {
      const sfs = req.headers["sec-fetch-site"];
      if (req.headers.origin !== origin || (sfs !== undefined && sfs !== "same-origin")) return this.json(req, res, 403, { ok: false, error: "bad-origin" });
      if (!/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) return this.json(req, res, 415, { ok: false, error: "unsupported-media-type" });
      const len = Number(req.headers["content-length"] ?? 0);
      if (Number.isFinite(len) && len > BODY_MAX) {
        // Odpowiedź bez czytania ciała; reszta strumienia odrzucana, połączenie zamykane po odpowiedzi.
        res.setHeader("Connection", "close");
        req.resume();
        return this.json(req, res, 413, { ok: false, error: "too-large" });
      }
    }

    // 4. Tylko sieć prywatna dla adresów *.ts.net (Funnel nie niesie nagłówka tożsamości).
    if (state.tailnetOnly && o.hostname.endsWith(".ts.net")) {
      const login = req.headers["tailscale-user-login"];
      if (typeof login !== "string" || !login.trim()) return this.json(req, res, 403, { ok: false, error: "not-tailnet" });
    }

    // 5. Limit ogólny.
    const now = this.now();
    if (!this.requests.take(now)) return this.json(req, res, 429, { ok: false, error: "rate-limited", retryAfterMs: this.requests.retryAfter(now) });

    // 6. Trasy.
    if (isGet) {
      if (path === "/") { res.writeHead(302, { ...this.headers(), Location: "/r/" }); res.end(); return; }
      if (path === "/r/api/hello") return this.hello(req, res, state, now);
      if (path === PET_PATH) return this.petServe(req, res, url, state, now);
      const asset = getRemoteAsset(path)!;
      if (req.headers["if-none-match"] === asset.etag) { res.writeHead(304, { ...this.headers(), ETag: asset.etag, "Cache-Control": "no-cache" }); res.end(); return; }
      return this.send(req, res, 200, asset.contentType, asset.body, { ETag: asset.etag, "Cache-Control": "no-cache" });
    }
    let raw: string;
    try { raw = await readBody(req, BODY_MAX); }
    catch { if (!res.destroyed) { res.setHeader("Connection", "close"); this.json(req, res, 413, { ok: false, error: "too-large" }); } return; }
    if (gen !== this.gen) { res.destroy(); return; }
    let body: unknown;
    try { body = JSON.parse(raw); } catch { return this.json(req, res, 400, { ok: false, error: "bad-request" }); }
    if (path === "/r/api/login/password") return this.loginPassword(req, res, body, gen);
    if (path === "/r/api/login/passkey/begin") return this.passkeyBegin(req, res, body);
    if (path === "/r/api/login/passkey/finish") return this.passkeyFinish(req, res, body);
    if (path === "/r/api/login/pending") return this.pendingPoll(req, res, body);
    return this.call(req, res, body, gen);
  }

  private hello(req: IncomingMessage, res: ServerResponse, s: Readonly<RemoteState>, now: number): void {
    for (const [n, exp] of this.nonces) if (exp <= now) this.nonces.delete(n);
    while (this.nonces.size >= NONCE_MAX) this.nonces.delete(this.nonces.keys().next().value!);
    const nonce = randomBytes(16).toString("base64url");
    this.nonces.set(nonce, now + NONCE_TTL_MS);
    this.json(req, res, 200, {
      ok: true, v: 1, mac: { id: s.mac.id, name: s.mac.name }, now, nonce, nonceTtlMs: NONCE_TTL_MS,
      methods: { password: !!s.account.password, passkey: s.account.passkeys.length > 0, emailCode: { available: false, reason: "needs-relay" } },
      push: s.push.enabled && s.push.vapid ? { available: true, vapidPub: s.push.vapid.pub } : { available: false }, build: REMOTE_PAGE_BUILD,
    });
  }

  private takeNonce(nonce: unknown, now: number): boolean {
    if (typeof nonce !== "string") return false;
    const exp = this.nonces.get(nonce);
    if (exp === undefined) return false;
    this.nonces.delete(nonce);
    return exp > now;
  }

  private async loginPassword(req: IncomingMessage, res: ServerResponse, raw: unknown, gen: number): Promise<void> {
    const started = this.now();
    const fail = (status: number, error: string, extra: Record<string, unknown> = {}) => {
      this.log("remote.login.fail", { method: "password", reason: error });
      this.opts.audit?.write({ ts: this.now(), ev: "login", outcome: "fail", reason: error, kind: "password" });
      this.json(req, res, status, { ok: false, error, ...extra });
    };
    const b = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : null;
    const d = b && b.device && typeof b.device === "object" && !Array.isArray(b.device) ? b.device as Record<string, unknown> : null;
    if (!b || !d || typeof b.nonce !== "string" || typeof b.password !== "string" || typeof b.proof !== "string") return fail(400, "bad-request");
    const s0 = this.opts.authority.state;
    if (!s0) { res.destroy(); return; }
    if (s0.account.lock) return fail(423, "locked");
    const retry = this.limiter.window.retryAfter(started);
    if (retry > 0) return fail(429, "rate-limited", { retryAfterMs: retry });
    if (!s0.account.password) return fail(403, "no-password");
    if (this.limiter.busy) return fail(429, "busy");
    if (!this.takeNonce(b.nonce, started)) return fail(410, "nonce-expired");
    const signPub = sanitizeJwkP256(d.signPub), ecdhPub = sanitizeJwkP256(d.ecdhPub);
    const name = cleanName(d.name);
    const kind = typeof d.kind === "string" && (DEVICE_KINDS as readonly string[]).includes(d.kind) ? d.kind as DeviceKind : null;
    const askedId = d.id === undefined || d.id === null ? null : typeof d.id === "string" && DEVICE_ID.test(d.id) ? d.id : undefined;
    if (!signPub || !ecdhPub || !name || !kind || askedId === undefined) return fail(400, "bad-request");
    if (!verifyP256(signPub, enrollProofString(s0.mac.id, b.nonce, signPub), b.proof)) return fail(400, "bad-proof");

    this.limiter.busy = true;
    let ok = false;
    try {
      ok = await verifyPassword(b.password, s0.account.password);
      if (!ok) {
        const wait = (this.opts.failDelayMs ?? PASSWORD_FAIL_DELAY_MS) - (this.now() - started);
        if (wait > 0) await new Promise((r) => setTimeout(r, wait));
      }
    } finally { this.limiter.busy = false; }
    if (gen !== this.gen) { res.destroy(); return; }
    const s = this.opts.authority.state;
    if (!s || !s.sessionKey || !s.account.password) { res.destroy(); return; }
    const now = this.now();
    if (!ok) {
      if (this.limiter.fail(now)) {
        this.opts.authority.addOp({ op: "auth.lock", at: now });
        return fail(423, "locked");
      }
      return fail(401, "bad-credentials");
    }
    this.limiter.success();

    // To samo urządzenie: znane id i ten sam klucz podpisu. Odwołane (po id albo po kluczu) = 403.
    const same = askedId ? s.devices.find((x) => x.id === askedId && sameKey(x.signPub, signPub)) : undefined;
    if (same?.revokedAt != null || keyRevoked(s, signPub)) return fail(403, "device-revoked");
    let device: RemoteDevice;
    if (same) device = same;
    else {
      if (s.devices.filter((x) => x.revokedAt === null).length >= MAX_ACTIVE_DEVICES) return fail(409, "too-many-devices");
      device = { id: `dev_${randomBytes(8).toString("hex")}`, name, kind, signPub, ecdhPub, createdAt: now, approvedVia: "password",
        lastSeenAt: now, seq: 0, validAfter: 0, revokedAt: null };
      this.opts.authority.addOp({ op: "device.add", device });
    }
    const session = issueSession(Buffer.from(s.sessionKey, "base64url"), device.id, now, device.validAfter);
    this.lastLoginAt = now;
    this.log("remote.login.ok", { method: "password", newDevice: !same });
    this.opts.audit?.write({ ts: now, ev: "login", device: device.id, kind: "password", outcome: "ok", reason: same ? "known-device" : "new-device" });
    this.json(req, res, 200, { ok: true, device: { id: device.id, name: device.name }, session: { token: session.token, exp: session.exp },
      mac: { id: s.mac.id, name: s.mac.name } });
  }

  private async call(req: IncomingMessage, res: ServerResponse, raw: unknown, gen: number): Promise<void> {
    const s = this.opts.authority.state;
    if (!s || !s.sessionKey) { res.destroy(); return; }
    const now = this.now();
    const r = checkEnvelope(raw, {
      macId: s.mac.id, devices: s.devices, sessionKey: Buffer.from(s.sessionKey, "base64url"), now,
      window: (d) => {
        let w = this.windows.get(d.id);
        if (!w) { w = new SeqWindow(d.seq); this.windows.set(d.id, w); }
        return w;
      },
      allowDevice: (id) => this.badEnvelopes.get(id).retryAfter(now) === 0,
      minTs: this.openedAt,
    });
    if (!r.ok) {
      if ((r.error === "bad-signature" || r.error === "replay") && r.deviceId) this.badEnvelopes.get(r.deviceId).add(now);
      const { ok: _ok, status, error, deviceId, ...extra } = r;
      this.log("remote.call", { kind: null, outcome: error });
      this.opts.audit?.write({ ts: now, ev: "call", device: deviceId ?? null, outcome: "refused", reason: error });
      return this.json(req, res, status, { ok: false, error, ...extra });
    }
    const handler = this.kinds.get(r.env.kind);
    if (!handler) {
      this.log("remote.call", { kind: null, outcome: "unknown-kind" });
      return this.json(req, res, 404, { ok: false, error: "unknown-kind" });
    }
    this.lastRequestAt = now;
    if (r.env.kind === "state.get") this.polls.set(r.device.id, now);
    const ac = new AbortController();
    const abort = () => ac.abort();
    res.once("close", abort);
    const call = { ac, iat: r.session.iat, sessionKey: s.sessionKey };
    const mine = this.inflight.get(r.device.id) ?? new Set();
    mine.add(call); this.inflight.set(r.device.id, mine);
    // Wylogowanie samo zmienia granicę żetonu: jego wynik nie podlega ponownemu sprawdzeniu.
    const recheck = () => r.env.kind === "session.signout" ? null : this.staleSession(r.device.id, r.session.iat, s.sessionKey!);
    const refuse = (x: { status: number; error: string }) => {
      this.log("remote.call", { kind: r.env.kind, outcome: x.error });
      this.opts.audit?.write({ ts: now, ev: "call", device: r.device.id, kind: r.env.kind, outcome: "refused", reason: x.error });
      return this.json(req, res, x.status, { ok: false, error: x.error });
    };
    let out: unknown;
    try {
      out = await handler({ device: r.device, body: r.body, now, state: s, peer: { pid: null, kind: "human", remote: { device: r.device.id } }, signal: ac.signal });
    } catch (e) {
      if (gen !== this.gen) { res.destroy(); return; }
      // Urządzenie odwołane albo wylogowane w trakcie: nie oddajemy ani wyniku, ani błędu wykonania.
      const stale = recheck();
      if (stale) return refuse(stale);
      if (e instanceof RemoteCallError) {
        this.log("remote.call", { kind: r.env.kind, outcome: e.code });
        this.opts.audit?.write({ ts: now, ev: "call", device: r.device.id, kind: r.env.kind, outcome: "error", reason: e.code });
        return this.json(req, res, e.status, { ok: false, error: e.code, ...e.extra });
      }
      throw e;
    } finally {
      mine.delete(call);
      if (!mine.size && this.inflight.get(r.device.id) === mine) this.inflight.delete(r.device.id);
    }
    if (gen !== this.gen) { res.destroy(); return; }
    const stale = recheck();
    if (stale) return refuse(stale);
    // Ślad urządzenia (lastSeenAt, seq) najwyżej co 10 min — `seq` przeżywa restart usługi przez rekord.
    const last = this.touched.get(r.device.id) ?? 0;
    if (now - last >= TOUCH_EVERY_MS && r.env.kind !== "session.signout") {
      this.touched.set(r.device.id, now);
      this.opts.authority.addOp({ op: "device.touch", id: r.device.id, lastSeenAt: now, seq: this.windows.get(r.device.id)?.high ?? r.env.seq });
    }
    const cur = this.opts.authority.state;
    const renew = r.env.kind !== "session.signout" && cur?.sessionKey && now - r.session.iat * 1000 > SESSION_RENEW_AFTER_MS
      ? issueSession(Buffer.from(cur.sessionKey, "base64url"), r.device.id, now, cur.devices.find((x) => x.id === r.device.id)?.validAfter ?? r.device.validAfter) : null;
    this.log("remote.call", { kind: r.env.kind, outcome: "ok" });
    this.opts.audit?.write({ ts: now, ev: "call", device: r.device.id, kind: r.env.kind, outcome: "ok" });
    this.json(req, res, 200, { ok: true, v: 1, enc: "none", body: out ?? {}, ...(renew ? { session: { token: renew.token, exp: renew.exp } } : {}) });
  }

  // ── Passkey i oczekujące urządzenia (fala 3, §6) ──

  private newChallenge(c: Challenge): string {
    const now = this.now();
    for (const [k, v] of this.challenges) if (v.exp <= now) this.challenges.delete(k);
    while (this.challenges.size >= CHALLENGE_MAX) this.challenges.delete(this.challenges.keys().next().value!);
    const ch = randomBytes(32).toString("base64url");
    this.challenges.set(ch, c);
    return ch;
  }

  /** Wyzwanie z `clientDataJSON` (jednorazowe): zwraca bajty i wpis albo null. */
  private takeChallenge(clientDataJSON: unknown, test: (c: Challenge) => boolean): Buffer | null {
    const raw = fromB64url(clientDataJSON, 8 * 1024);
    if (!raw) return null;
    let ch: unknown;
    try { ch = (JSON.parse(raw.toString("utf8")) as { challenge?: unknown })?.challenge; } catch { return null; }
    if (typeof ch !== "string") return null;
    const c = this.challenges.get(ch);
    if (!c) return null;
    this.challenges.delete(ch);
    if (c.exp <= this.now() || !test(c)) return null;
    return Buffer.from(ch, "base64url");
  }

  private passkeyBegin(req: IncomingMessage, res: ServerResponse, raw: unknown): void {
    const s = this.opts.authority.state;
    if (!s || !s.origin) { res.destroy(); return; }
    const b = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : null;
    if (!b || typeof b.nonce !== "string") return this.json(req, res, 400, { ok: false, error: "bad-request" });
    if (s.account.passkeys.length === 0) return this.json(req, res, 403, { ok: false, error: "no-passkey" });
    const now = this.now();
    const retry = this.passkeyFails.retryAfter(now);
    if (retry > 0) return this.json(req, res, 429, { ok: false, error: "rate-limited", retryAfterMs: retry });
    const exp = this.nonces.get(b.nonce);
    if (exp === undefined || exp <= now) return this.json(req, res, 410, { ok: false, error: "nonce-expired" });
    const challenge = this.newChallenge({ exp: now + CHALLENGE_TTL_MS, purpose: "login", nonce: b.nonce });
    this.json(req, res, 200, { ok: true, challenge, rpId: rpIdOf(s.origin), allowCredentials: s.account.passkeys.map((p) => ({ id: p.id })),
      userVerification: "required", timeoutMs: WEBAUTHN_TIMEOUT_MS });
  }

  private passkeyFinish(req: IncomingMessage, res: ServerResponse, raw: unknown): void {
    const s = this.opts.authority.state;
    if (!s || !s.origin || !s.sessionKey) { res.destroy(); return; }
    const now = this.now();
    const fail = (status: number, error: string, extra: Record<string, unknown> = {}, count = false) => {
      if (count) this.passkeyFails.add(now);
      this.log("remote.login.fail", { method: "passkey", reason: error });
      this.opts.audit?.write({ ts: now, ev: "login", outcome: "fail", reason: error, kind: "passkey" });
      this.json(req, res, status, { ok: false, error, ...extra });
    };
    const b = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : null;
    const cred = b && b.credential && typeof b.credential === "object" && !Array.isArray(b.credential) ? b.credential as Record<string, unknown> : null;
    const d = b && b.device && typeof b.device === "object" && !Array.isArray(b.device) ? b.device as Record<string, unknown> : null;
    if (!b || !cred || !d || typeof b.nonce !== "string" || typeof b.proof !== "string" || typeof cred.id !== "string") return fail(400, "bad-request");
    if (s.account.passkeys.length === 0) return fail(403, "no-passkey");
    const retry = this.passkeyFails.retryAfter(now);
    if (retry > 0) return fail(429, "rate-limited", { retryAfterMs: retry });
    if (!this.takeNonce(b.nonce, now)) return fail(410, "nonce-expired");
    const dev = deviceInput(d);
    if (!dev) return fail(400, "bad-request");
    if (!verifyP256(dev.signPub, enrollProofString(s.mac.id, b.nonce, dev.signPub), b.proof)) return fail(400, "bad-proof");
    const challenge = this.takeChallenge(cred.clientDataJSON, (c) => c.purpose === "login" && c.nonce === b.nonce);
    if (!challenge) return fail(401, "bad-credentials", {}, true);
    const pk = s.account.passkeys.find((p) => p.id === cred.id);
    if (!pk) return fail(401, "bad-credentials", {}, true);
    const r = verifyAssertion({ authenticatorData: cred.authenticatorData, clientDataJSON: cred.clientDataJSON, signature: cred.signature,
      challenge, origin: s.origin, publicKey: pk.pub, prevSignCount: pk.signCount });
    if (!r.ok) {
      this.log("remote.passkey.refused", { why: r.error });
      return fail(401, "bad-credentials", {}, true);
    }
    this.opts.authority.addOp({ op: "passkey.count", id: pk.id, signCount: r.signCount });
    const cur = this.opts.authority.state;
    if (!cur || !cur.sessionKey) { res.destroy(); return; }
    const same = dev.askedId ? cur.devices.find((x) => x.id === dev.askedId && sameKey(x.signPub, dev.signPub)) : undefined;
    if (same?.revokedAt != null || keyRevoked(cur, dev.signPub)) return fail(403, "device-revoked");
    if (same) {
      const session = issueSession(Buffer.from(cur.sessionKey, "base64url"), same.id, now, same.validAfter);
      this.lastLoginAt = now;
      this.log("remote.login.ok", { method: "passkey", newDevice: false });
      this.opts.audit?.write({ ts: now, ev: "login", device: same.id, kind: "passkey", outcome: "ok", reason: "known-device" });
      return this.json(req, res, 200, { ok: true, device: { id: same.id, name: same.name }, session: { token: session.token, exp: session.exp },
        mac: { id: cur.mac.id, name: cur.mac.name } });
    }
    // Nowe urządzenie: passkey dowodzi konta, ale dostęp daje dopiero zgoda na Macu (decyzja 5).
    if (cur.devices.filter((x) => x.revokedAt === null).length >= MAX_ACTIVE_DEVICES) return fail(409, "too-many-devices");
    const e = this.pending.add({ id: `dev_${randomBytes(8).toString("hex")}`, name: dev.name, kind: dev.kind, signPub: dev.signPub, ecdhPub: dev.ecdhPub });
    if (!e) return fail(429, "busy");
    this.log("remote.pending.new");
    this.opts.audit?.write({ ts: now, ev: "pending", device: e.device.id, kind: "passkey", outcome: "pending" });
    this.json(req, res, 202, { ok: true, pending: { id: e.id, words: e.words, expiresAt: e.expiresAt } });
  }

  private pendingPoll(req: IncomingMessage, res: ServerResponse, raw: unknown): void {
    const s = this.opts.authority.state;
    if (!s || !s.sessionKey) { res.destroy(); return; }
    const b = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : null;
    if (!b || typeof b.pendingId !== "string" || !PENDING_ID.test(b.pendingId) || typeof b.proof !== "string") {
      return this.json(req, res, 400, { ok: false, error: "bad-request" });
    }
    const e: PendingEntry | null = this.pending.get(b.pendingId);
    if (!e) return this.json(req, res, 200, { ok: true, state: "expired" });
    if (!verifyP256(e.device.signPub, pendingProofString(s.mac.id, e.id), b.proof)) return this.json(req, res, 400, { ok: false, error: "bad-proof" });
    if (e.phase !== "approved") return this.json(req, res, 200, { ok: true, state: e.phase, ...(e.phase === "pending" ? { expiresAt: e.expiresAt } : {}) });
    const d = s.devices.find((x) => x.id === e.device.id && sameKey(x.signPub, e.device.signPub));
    if (!d || d.revokedAt !== null) return this.json(req, res, 200, { ok: true, state: "denied" });
    const now = this.now();
    const session = issueSession(Buffer.from(s.sessionKey, "base64url"), d.id, now, d.validAfter);
    this.lastLoginAt = now;
    this.log("remote.login.ok", { method: "passkey", newDevice: true });
    this.opts.audit?.write({ ts: now, ev: "login", device: d.id, kind: "passkey", outcome: "ok", reason: "approved-on-mac" });
    this.json(req, res, 200, { ok: true, state: "approved", device: { id: d.id, name: d.name }, session: { token: session.token, exp: session.exp },
      mac: { id: s.mac.id, name: s.mac.name } });
  }

  private passkeyRegisterBegin(c: CallContext): unknown {
    const s = c.state;
    if (!s.origin) throw new RemoteCallError(503, "unavailable");
    if (s.account.passkeys.length >= MAX_PASSKEYS) throw new RemoteCallError(409, "too-many");
    const challenge = this.newChallenge({ exp: c.now + CHALLENGE_TTL_MS, purpose: "register", deviceId: c.device.id });
    return {
      challenge, rp: { id: rpIdOf(s.origin), name: "modularOS" },
      user: { id: Buffer.from(s.account.id, "utf8").toString("base64url"), name: s.mac.name, displayName: s.mac.name },
      pubKeyCredParams: [{ type: "public-key", alg: -7 }],
      authenticatorSelection: { residentKey: "required", requireResidentKey: true, userVerification: "required" },
      attestation: "none", timeoutMs: WEBAUTHN_TIMEOUT_MS, excludeCredentials: s.account.passkeys.map((p) => ({ id: p.id })),
    };
  }

  private passkeyRegisterFinish(c: CallContext): unknown {
    const s = c.state;
    if (!s.origin) throw new RemoteCallError(503, "unavailable");
    if (s.account.passkeys.length >= MAX_PASSKEYS) throw new RemoteCallError(409, "too-many");
    const cred = c.body.credential && typeof c.body.credential === "object" && !Array.isArray(c.body.credential) ? c.body.credential as Record<string, unknown> : null;
    if (!cred) throw new RemoteCallError(400, "bad-credential");
    const challenge = this.takeChallenge(cred.clientDataJSON, (x) => x.purpose === "register" && x.deviceId === c.device.id);
    if (!challenge) throw new RemoteCallError(400, "bad-credential");
    const r = verifyRegistration({ id: cred.id, attestationObject: cred.attestationObject, clientDataJSON: cred.clientDataJSON, challenge, origin: s.origin });
    if (!r.ok) {
      this.log("remote.passkey.refused", { why: r.error });
      throw new RemoteCallError(400, "bad-credential");
    }
    if (s.account.passkeys.some((p) => p.id === r.credentialId)) throw new RemoteCallError(400, "bad-credential");
    const name = cleanName(c.body.name) ?? c.device.name;
    this.opts.authority.addOp({ op: "passkey.add", passkey: { id: r.credentialId, pub: r.publicKey, alg: -7, signCount: r.signCount, name,
      createdAt: c.now, createdBy: c.device.id } });
    this.log("remote.passkey.added");
    return { id: r.credentialId };
  }

  // ── Rodzaje fali 1 ──

  private deviceMe(c: CallContext): unknown {
    const d = c.device;
    return { device: { id: d.id, name: d.name, kind: d.kind, createdAt: d.createdAt }, passkeys: c.state.account.passkeys.length,
      push: { enabled: c.state.push.enabled, subscribed: c.state.push.subs.some((x) => x.deviceId === d.id) } };
  }

  private signout(c: CallContext): unknown {
    this.opts.authority.addOp({ op: "device.signout", id: c.device.id, validAfter: signoutValidAfter(c.now) });
    // Fala 4A: wylogowany telefon nie dostaje powiadomień (subskrypcja zostawała i planista dalej wysyłał).
    if (c.state.push.subs.some((x) => x.deviceId === c.device.id)) this.opts.authority.addOp({ op: "push.unsub", deviceId: c.device.id });
    return {};
  }

  // ── Glauka (arkusz peta) ──

  private petTicketMac(s: Readonly<RemoteState>, deviceId: string, day: number, validAfter: number): string | null {
    if (!s.sessionKey) return null;
    return createHmac("sha256", Buffer.from(s.sessionKey, "base64url")).update(`mo-pet-v1\n${s.mac.id}\n${deviceId}\n${day}\n${validAfter}`).digest("base64url");
  }

  /** Sprawdzony arkusz: ≤ limit, nagłówek WebP albo PNG (nie rozszerzenie). Null = brak sowy. Plik czyta usługa
   *  (`core/dock-pets.ts` → `readPetSheet`), furtka sama nie dotyka dysku (S11). */
  private petFile(): { body: Buffer; type: string } | null {
    let body: Buffer | null = null;
    try { body = this.opts.petSheet?.(PET_SHEET_MAX) ?? null; } catch { body = null; }
    if (!body || body.length < 16 || body.length > PET_SHEET_MAX) return null;
    const type = sniffImage(body);
    return type ? { body, type } : null;
  }

  /** Koperta `pet.get`: bilet do arkusza dla tego urządzenia albo `pet: null` (brak arkusza, zły plik). */
  private petGet(c: CallContext): unknown {
    const f = this.petFile();
    if (!f) return { pet: null };
    const day = Math.floor(c.now / PET_TICKET_DAY_MS);
    const mac = this.petTicketMac(c.state, c.device.id, day, c.device.validAfter);
    if (!mac) return { pet: null };
    const etag = createHmac("sha256", "mo-pet-etag").update(f.body).digest("base64url").slice(0, 12);
    return { pet: { url: `${PET_PATH}?t=${c.device.id}.${day}.${mac}&v=${etag}`, cols: 8, cellW: 192, cellH: 208 } };
  }

  private petServe(req: IncomingMessage, res: ServerResponse, url: URL, s: Readonly<RemoteState>, now: number): void {
    const m = PET_TICKET_RE.exec(url.searchParams.get("t") ?? "");
    const deny = () => this.text(req, res, 403, "Forbidden");
    if (!m) return deny();
    const day = Number(m[2]);
    const today = Math.floor(now / PET_TICKET_DAY_MS);
    if (day !== today && day !== today - 1) return deny();
    const d = s.devices.find((x) => x.id === m[1]);
    if (!d || d.revokedAt !== null) return deny();
    const want = this.petTicketMac(s, d.id, day, d.validAfter);
    const got = Buffer.from(m[3], "utf8");
    if (!want || want.length !== got.length || !timingSafeEqual(Buffer.from(want, "utf8"), got)) return deny();
    const f = this.petFile();
    if (!f) return this.text(req, res, 404, "Not found");
    if (res.destroyed || res.headersSent) return;
    // Obraz bez gzip (już skompresowany); prywatna pamięć podręczna na dobę biletu.
    res.writeHead(200, { ...this.headers(), "Content-Type": f.type, "Content-Length": String(f.body.length), "Cache-Control": "private, max-age=86400, immutable" });
    res.end(req.method === "HEAD" ? undefined : f.body);
  }

  // ── Odpowiedzi ──

  private headers(): Record<string, string> {
    return { "Content-Security-Policy": CSP, "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY" };
  }

  private send(req: IncomingMessage, res: ServerResponse, status: number, type: string, body: Buffer, extra: Record<string, string> = {}): void {
    if (res.destroyed || res.headersSent) return;
    const h: Record<string, string> = { ...this.headers(), "Content-Type": type, "Cache-Control": "no-store", ...extra };
    let out = body;
    if (body.length > 1024 && /\bgzip\b/.test(String(req.headers["accept-encoding"] ?? ""))) {
      out = gzipSync(body);
      h["Content-Encoding"] = "gzip";
      h["Vary"] = "Accept-Encoding";
    }
    h["Content-Length"] = String(out.length);
    res.writeHead(status, h);
    res.end(req.method === "HEAD" ? undefined : out);
  }

  private json(req: IncomingMessage, res: ServerResponse, status: number, o: unknown): void {
    this.send(req, res, status, "application/json; charset=utf-8", Buffer.from(JSON.stringify(o), "utf8"));
  }

  private text(req: IncomingMessage, res: ServerResponse, status: number, t: string): void {
    this.send(req, res, status, "text/plain; charset=utf-8", Buffer.from(t, "utf8"));
  }
}

/** Typ obrazu z nagłówka pliku (nie z rozszerzenia): tylko WebP i PNG. */
export function sniffImage(b: Buffer): "image/webp" | "image/png" | null {
  if (b.length >= 12 && b.toString("latin1", 0, 4) === "RIFF" && b.toString("latin1", 8, 12) === "WEBP") return "image/webp";
  if (b.length >= 8 && b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return "image/png";
  return null;
}

/** Klucz podpisu należy do odwołanego urządzenia: z listy urządzeń albo z `revokedKeys` (historia spoza listy). */
function keyRevoked(s: Readonly<RemoteState>, key: JwkP256): boolean {
  return s.devices.some((x) => x.revokedAt !== null && sameKey(x.signPub, key)) || (s.revokedKeys?.includes(key.x) ?? false);
}

function readBody(req: IncomingMessage, max: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const parts: Buffer[] = [];
    let size = 0;
    let over = false;
    req.on("data", (c: Buffer) => {
      size += c.length;
      if (size > max) {
        // Bez zrywania: reszta ciała jest odrzucana (strumień płynie dalej), a 413 idzie z Connection: close.
        if (!over) { over = true; parts.length = 0; reject(new Error("too-large")); }
        return;
      }
      parts.push(c);
    });
    req.on("end", () => resolve(Buffer.concat(parts).toString("utf8")));
    req.on("error", reject);
    req.on("aborted", () => reject(new Error("aborted")));
  });
}

/** Pole `device` logowania (hasło, passkey): klucze P-256, nazwa, rodzaj, opcjonalne znane id. */
function deviceInput(d: Record<string, unknown>): { signPub: JwkP256; ecdhPub: JwkP256; name: string; kind: DeviceKind; askedId: string | null } | null {
  const signPub = sanitizeJwkP256(d.signPub), ecdhPub = sanitizeJwkP256(d.ecdhPub);
  const name = cleanName(d.name);
  const kind = typeof d.kind === "string" && (DEVICE_KINDS as readonly string[]).includes(d.kind) ? d.kind as DeviceKind : null;
  const askedId = d.id === undefined || d.id === null ? null : typeof d.id === "string" && DEVICE_ID.test(d.id) ? d.id : undefined;
  if (!signPub || !ecdhPub || !name || !kind || askedId === undefined) return null;
  return { signPub, ecdhPub, name, kind, askedId };
}
