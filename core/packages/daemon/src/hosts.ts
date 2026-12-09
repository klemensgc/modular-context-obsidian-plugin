/** Hosty terminali po stronie demona (krok 9).
 *
 *  RemoteHost — TerminalHost za gniazdem host.sock: terminals() oddaje ostatnią migawkę faktów
 *  hosta, operacje idą jako ramki `cmd` z limitami czasu. Każda niepewność (timeout, wyjątek
 *  hosta, zły kształt wyniku, rozłączenie) kończy się wartością „nic nie zrobiono" — nigdy
 *  fałszywym sukcesem, więc rdzeń nie pośle Entera po zerwanym połączeniu.
 *
 *  HostRegistry — wiele hostów jako JEDEN TerminalHost dla DockCore. Hosty siedzą w slotach;
 *  widoki hosta w slocie s dostają view.index = s*VIEW_STRIDE + lokalny indeks, więc id wierszy
 *  p:<widok>:<terminal> są stabilne przy dołączaniu i odłączaniu innych hostów. ODSTĘPSTWO od
 *  kontraktu kroku 9 (przesunięcie o sumę view.count wcześniejszych hostów): suma przesuwałaby id
 *  wierszy hosta B przy każdej zmianie liczby widoków hosta A, a stały krok slotu nie. Host w
 *  slocie 0 ma id identyczne z trybem embedded. Rozłączony host trzyma slot przez SLOT_RESERVE_MS;
 *  przeładowanie pluginu (ten sam proces i aplikacja, nowy hostId z nową instancją) przejmuje
 *  tę rezerwację, więc pojedynczy Obsidian po przeładowaniu wraca na slot 0.
 *
 *  Karencja (HOST-IDLE, 14.11; `graceMs`, w demonie HOST_TIMING.graceMs = 10 s): zerwany host terminali
 *  zostaje w slocie z ostatnią migawką faktów oznaczoną `reconnecting`, więc wiersze p:… nie znikają
 *  przy krótkim reconnecie. Ponowne hello tego samego hostId wchodzi w ten sam slot, a do pierwszej
 *  ramki facts nowego połączenia rejestr dalej oddaje tę migawkę — te same id wierszy, bez mrugnięcia.
 *  Operacje na terminalach w karencji idą do rozłączonego RemoteHost, czyli kończą się „gone" (nic nie
 *  zrobiono). Po karencji bez hello: zwykłe usunięcie (`host.remove`, rezerwacja slotu). Przeładowanie
 *  pluginu (nowy hostId, ten sam proces) przejmuje slot hosta w karencji od razu, bez jego faktów.
 *
 *  Host `moduleone` (moduleONE.app, K0-04a) siedzi w rejestrze jak inne (slot, `hosts()`,
 *  `/api/health`), ale nie ma terminali: rejestr nie bierze jego faktów, nie trasuje do niego
 *  operacji terminali (lines, type, submit, release, cancel, focus, resume, attach) i wystawia go
 *  wyłącznie jako wykonawcę `osa` (`osaHost()`, spec D5 v2 §9.2). Jego slot pochodzi z osobnej puli
 *  (K0-04c, uchyla K0-04b): nie zajmuje slotu widoku, więc aplikacja połączona przed Obsidianem nie
 *  przesuwa `view.index` wierszy Obsidiana o VIEW_STRIDE — Obsidian dostaje slot 0 jak w embedded. */
import {
  HOST_RPC_TIMEOUT_MS,
  type HostCap, type HostCmdArgs, type HostCmdOp, type HostCmdValue, type HostHello, type HostOpenResult,
  type HostRefusal, type HostSendMode, type HostAgent, type HostTerminalFact, type TerminalHost, type DaemonCmdFrame,
  type HostResultFrame,
} from "@mc/shared";
import { osaArgsProblem } from "./host-wire";
import type { LogFields } from "./logger";

export const VIEW_STRIDE = 100;
/** ID_RE serwera pozwala na 4 cyfry widoku: 99 slotów po 100 widoków. */
export const MAX_SLOTS = 99;
/** Rezerwacja slotu po rozłączeniu (szybki reconnect wraca na ten sam slot). */
export const SLOT_RESERVE_MS = 30_000;

const REFUSALS = new Set<HostRefusal>(["gone", "busy", "not-ready", "changed", "cancelled", "write-failed", "bad-text"]);
type Timeouts = { [K in keyof typeof HOST_RPC_TIMEOUT_MS]: number };
/** Margines limitu RPC `osa` ponad `timeoutMs` polecenia: limit 6 s pokrywa polecenia do 5 s (najdłuższy
 *  OSA_TIMEOUT_MS demona); dłuższe (do 10 s, HOST_OSA_LIMITS) wydłużają czekanie o nadwyżkę. */
const OSA_RPC_MARGIN_MS = 1000;

/** Wykonawca `osa` widziany przez rejestr i host-osa.ts (RemoteHost hosta `moduleone`). */
export interface OsaHost {
  readonly hello: HostHello;
  /** null = brak wyniku (rozłączenie, limit czasu, wyjątek hosta, zły kształt, argumenty poza limitami). */
  osa(argv: string[], timeoutMs: number): Promise<HostCmdValue["osa"] | null>;
}

export interface RemoteHostOptions {
  hello: HostHello & { instanceId: string };
  /** Zapis ramki do gniazda; false = połączenie już nie przyjmuje. */
  send(frame: DaemonCmdFrame): boolean;
  timeouts?: Partial<Timeouts>;
  /** Zegar ścienny dla terminów type/submit (domyślnie Date.now). */
  now?: () => number;
}

interface PendingRpc {
  op: HostCmdOp;
  args: unknown;
  timer: ReturnType<typeof setTimeout>;
  settle(value: unknown, why: "ok" | "timeout" | "error" | "gone" | "cancelled"): void;
}

/** Operacje `app.*` (kontrakt N17 §7): polecenie `modularos` przez aplikację. */
export type AppOp = "app.read" | "app.do" | "app.show" | "app.log";
const APP_OPS: ReadonlySet<string> = new Set<AppOp>(["app.read", "app.do", "app.show", "app.log"]);
/** Wynik `app.*` od hosta. `unsupported` = aplikacja bez obsługi `app.*` (stara wersja); `gone` = rozłączenie;
 *  `timeout` = brak odpowiedzi w limicie; `error` = wyjątek hosta albo zły kształt odpowiedzi. */
export type AppReply<K extends AppOp = AppOp> =
  | { ok: true; value: HostCmdValue[K] }
  | { ok: false; why: "unsupported" | "gone" | "timeout" | "error" };

/** Wykonawca `app.*` (host `moduleone` o pid nadzorcy). */
export interface AppHost {
  readonly hello: HostHello;
  app<K extends AppOp>(op: K, args: HostCmdArgs[K], waitMs?: number): Promise<AppReply<K>>;
}

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const strMap = (v: unknown): Record<string, string> | null => {
  if (!isObj(v)) return null;
  const out: Record<string, string> = {};
  for (const [k, x] of Object.entries(v)) { if (typeof x !== "string") return null; out[k] = x; }
  return out;
};

/** Kształt wyniku `app.*` (pola sprawdza dalej trasa agenta); null = zły kształt. */
function appValue(op: AppOp, v: unknown): unknown | null {
  if (!isObj(v)) return null;
  switch (op) {
    case "app.read": { const values = strMap(v.values); return values ? { values } : null; }
    case "app.do": {
      if (typeof v.result !== "string" || !Array.isArray(v.results)) return null;
      const results: { key: string; result: string; undo?: string }[] = [];
      for (const r of v.results) {
        if (!isObj(r) || typeof r.key !== "string" || typeof r.result !== "string") return null;
        if (r.undo !== undefined && typeof r.undo !== "string") return null;
        results.push({ key: r.key, result: r.result, ...(typeof r.undo === "string" ? { undo: r.undo } : {}) });
      }
      if (v.reason !== undefined && typeof v.reason !== "string") return null;
      return { result: v.result, results, ...(typeof v.reason === "string" ? { reason: v.reason } : {}) };
    }
    case "app.show":
      if (typeof v.result !== "string" || (v.reason !== undefined && typeof v.reason !== "string")) return null;
      return { result: v.result, ...(typeof v.reason === "string" ? { reason: v.reason } : {}) };
    case "app.log": {
      if (!Array.isArray(v.entries)) return null;
      const entries: Record<string, string>[] = [];
      for (const e of v.entries) { const m = strMap(e); if (!m) return null; entries.push(m); }
      return { entries };
    }
  }
}

/** Wartość awaryjna RPC: nic nie zostało zrobione. */
function fallback(op: HostCmdOp, gone: boolean): unknown {
  if (APP_OPS.has(op)) return { ok: false, why: gone ? "gone" : "timeout" };
  switch (op) {
    case "lines": return [];
    case "type": return { ok: false, reason: gone ? "gone" : "cancelled" };
    case "submit": return { ok: false, reason: gone ? "gone" : "cancelled" };
    case "focus": return "gone";
    case "resume":
    case "attach":
    case "spawn": return { ok: false, status: 500, error: "Host terminali nie odpowiedział." };
    case "keys": return { ok: false, reason: gone ? "gone" : "cancelled" };
    // osa: brak wyniku (host-osa.ts → spawnError NO_HOST) — nigdy zmyślony kod wyjścia.
    case "osa": return null;
    default: return undefined;
  }
}

/** Wynik `osa` od hosta: dokładnie {stdout, stderr, code: całkowita | null, killed}; null = zły kształt. */
function osaValue(v: unknown): HostCmdValue["osa"] | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const r = v as Record<string, unknown>;
  if (typeof r.stdout !== "string" || typeof r.stderr !== "string" || typeof r.killed !== "boolean") return null;
  if (r.code !== null && !Number.isInteger(r.code)) return null;
  return { stdout: r.stdout, stderr: r.stderr, code: r.code as number | null, killed: r.killed };
}

function openResult(v: unknown): HostOpenResult | null {
  if (!v || typeof v !== "object") return null;
  const r = v as Record<string, any>;
  if (r.ok === true) {
    if (typeof r.termId !== "string" || !Number.isInteger(r.view?.index) || !Number.isInteger(r.slot?.termNo) || !Number.isInteger(r.slot?.index)) return null;
    return { ok: true, termId: r.termId, view: { index: r.view.index }, slot: { termNo: r.slot.termNo, index: r.slot.index } };
  }
  if (r.ok === false && (r.status === 404 || r.status === 409 || r.status === 500)) {
    return { ok: false, status: r.status, error: typeof r.error === "string" ? r.error.slice(0, 200) : "Host terminali odmówił." };
  }
  return null;
}

/** Kształt wyniku per operacja; null = zły kształt (→ wartość awaryjna). */
function validValue(op: HostCmdOp, v: unknown): unknown | null {
  switch (op) {
    case "lines":
      return Array.isArray(v) && v.every((x) => typeof x === "string") ? (v as string[]).slice(-200).map((s) => s.slice(0, 2000)) : null;
    case "type": {
      const r = v as Record<string, unknown> | null;
      if (r?.ok === true && typeof r.token === "string" && r.token.length <= 200) return { ok: true, token: r.token };
      if (r?.ok === false && typeof r.reason === "string" && REFUSALS.has(r.reason as HostRefusal)) return { ok: false, reason: r.reason };
      return null;
    }
    case "submit": {
      const r = v as Record<string, unknown> | null;
      if (typeof r?.ok !== "boolean") return null;
      if (r.ok) return { ok: true };
      return { ok: false, reason: typeof r.reason === "string" && REFUSALS.has(r.reason as HostRefusal) ? r.reason : "changed" };
    }
    case "focus": return v === "focused" || v === "gone" ? v : null;
    case "resume":
    case "attach":
    case "spawn": return openResult(v);
    case "keys": {
      const r = v as Record<string, unknown> | null;
      if (r?.ok === true) return { ok: true };
      if (r?.ok === false && typeof r.reason === "string" && REFUSALS.has(r.reason as HostRefusal)) return { ok: false, reason: r.reason };
      return null;
    }
    case "osa": return osaValue(v);
    case "app.read":
    case "app.do":
    case "app.show":
    case "app.log": { const x = appValue(op, v); return x === null ? null : { ok: true, value: x }; }
    default: return null;
  }
}

export class RemoteHost implements TerminalHost {
  readonly hello: HostHello & { instanceId: string };
  /** Numer ostatniej przyjętej ramki facts (HostRegistry cache'uje po nim). */
  seq = -1;
  private facts: HostTerminalFact[] = [];
  private byId = new Map<string, HostTerminalFact>();
  private pending = new Map<string, PendingRpc>();
  /** reqId przeterminowanych `type` — spóźniony sukces dostaje natychmiast `release`. */
  private expiredTypes = new Map<string, string>();
  private reqSeq = 0;
  private listeners = new Set<() => void>();
  private readonly opts: RemoteHostOptions;
  private readonly timeouts: Timeouts;
  private readonly wallNow: () => number;
  private aliveFlag = true;

  constructor(opts: RemoteHostOptions) {
    this.opts = opts;
    this.hello = { ...opts.hello };
    this.timeouts = { ...HOST_RPC_TIMEOUT_MS, ...(opts.timeouts ?? {}) };
    this.wallNow = opts.now ?? Date.now;
  }

  get alive(): boolean { return this.aliveFlag; }
  get hostId(): string { return this.hello.hostId; }
  /** Możliwości z hello (K0-67); brak = stary host. */
  get caps(): HostCap[] | undefined { return this.hello.caps; }

  // ── Fakty ───────────────────────────────────────────────────────────────────

  /** Nowa migawka; false = seq nie jest nowszy (ramka zignorowana). */
  setFacts(seq: number, facts: HostTerminalFact[]): boolean {
    if (!this.aliveFlag || seq <= this.seq) return false;
    const changed = JSON.stringify(facts) !== JSON.stringify(this.facts);
    this.seq = seq;
    this.facts = facts;
    this.byId = new Map(facts.map((f) => [f.termId, f]));
    if (changed) this.emit();
    return true;
  }

  terminals(): HostTerminalFact[] { return this.facts; }
  terminal(termId: string): HostTerminalFact | null { return this.byId.get(termId) ?? null; }

  onChange(cb: () => void): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  private emit(): void {
    for (const cb of [...this.listeners]) { try { cb(); } catch {} }
  }

  // ── RPC ─────────────────────────────────────────────────────────────────────

  private rpc<K extends Exclude<HostCmdOp, "release" | "cancel">>(op: K, args: HostCmdArgs[K], waitMs = this.timeouts[op]): Promise<HostCmdValue[K]> {
    if (!this.aliveFlag) return Promise.resolve(fallback(op, true) as HostCmdValue[K]);
    const reqId = String(++this.reqSeq);
    return new Promise<HostCmdValue[K]>((resolve) => {
      const timer = setTimeout(() => {
        const p = this.pending.get(reqId);
        if (p) p.settle(fallback(op, false), "timeout");
      }, waitMs);
      timer.unref?.();
      const entry: PendingRpc = {
        op, args, timer,
        settle: (value, why) => {
          if (!this.pending.delete(reqId)) return;
          clearTimeout(timer);
          if (why === "timeout" && op === "type") this.rememberExpired(reqId, (args as HostCmdArgs["type"]).termId);
          resolve(value as HostCmdValue[K]);
        },
      };
      this.pending.set(reqId, entry);
      // type/submit niosą termin: host nie wykona ich po tym, jak rdzeń się poddał (timeout).
      const withDeadline = op === "type" || op === "submit" ? { ...args, deadline: this.wallNow() + this.timeouts[op] } : args;
      const frame = { t: "cmd", reqId, op, args: withDeadline } as DaemonCmdFrame;
      let sent = false;
      try { sent = this.opts.send(frame); } catch {}
      if (!sent) entry.settle(fallback(op, true), "gone");
    });
  }

  private rememberExpired(reqId: string, termId: string): void {
    this.expiredTypes.set(reqId, termId);
    while (this.expiredTypes.size > 64) this.expiredTypes.delete(this.expiredTypes.keys().next().value!);
  }

  private fire(op: "release" | "cancel", args: HostCmdArgs["release"] | HostCmdArgs["cancel"]): void {
    if (!this.aliveFlag) return;
    const frame = { t: "cmd", reqId: String(++this.reqSeq), op, args } as DaemonCmdFrame;
    try { this.opts.send(frame); } catch {}
  }

  /** Ramka result od hosta. */
  handleResult(frame: HostResultFrame): void {
    const p = this.pending.get(frame.reqId);
    if (!p) {
      // Spóźniony sukces type: blokada hosta wisi, a rdzeń już się poddał → zwolnij ją (bez Entera).
      const termId = this.expiredTypes.get(frame.reqId);
      if (termId !== undefined) {
        this.expiredTypes.delete(frame.reqId);
        const v = frame.ok ? validValue("type", frame.value) as { ok: boolean; token?: string } | null : null;
        if (v?.ok && v.token) this.fire("release", { termId, token: v.token });
      }
      return;
    }
    if (APP_OPS.has(p.op)) {
      // `app.*`: odmowa hosta niesie klasę (stara aplikacja = `unsupported`); zły kształt = błąd, nigdy wynik.
      if (!frame.ok) return p.settle({ ok: false, why: frame.error === "unsupported" ? "unsupported" : "error" }, "error");
      const a = validValue(p.op, frame.value);
      return p.settle(a ?? { ok: false, why: "error" }, a === null ? "error" : "ok");
    }
    if (!frame.ok) return p.settle(fallback(p.op, false), "error");
    const v = validValue(p.op, frame.value);
    p.settle(v === null ? fallback(p.op, false) : v, v === null ? "error" : "ok");
  }

  readRecentLines(termId: string, n: number): Promise<string[]> {
    return this.rpc("lines", { termId, n });
  }

  typeText(req: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; agent?: HostAgent }):
    Promise<{ ok: true; token: string } | { ok: false; reason: HostRefusal }> {
    return this.rpc("type", { termId: req.termId, text: req.text, mode: req.mode, inputRev: req.inputRev, ptyPid: req.ptyPid, ...(req.agent ? { agent: req.agent } : {}) });
  }

  submit(termId: string, token: string): Promise<{ ok: boolean; reason?: HostRefusal }> {
    return this.rpc("submit", { termId, token });
  }

  release(termId: string, token: string): void {
    this.fire("release", { termId, token });
  }

  /** Host rozstrzyga swoje echo jako cancelled; lokalnie oczekujące `type` kończą się cancelled. */
  cancelPending(): void {
    this.fire("cancel", {});
    for (const p of [...this.pending.values()]) if (p.op === "type") p.settle({ ok: false, reason: "cancelled" }, "cancelled");
  }

  focus(termId: string): Promise<"focused" | "gone"> {
    return this.rpc("focus", { termId });
  }

  openResume(req: { sessionId: string; cwd: string; title?: string }): Promise<HostOpenResult> {
    return this.rpc("resume", { sessionId: req.sessionId, cwd: req.cwd, ...(req.title !== undefined ? { title: req.title } : {}) });
  }

  openAttach(req: { sessionId: string; shortId: string; name: string }): Promise<HostOpenResult> {
    return this.rpc("attach", { sessionId: req.sessionId, shortId: req.shortId, name: req.name });
  }

  /** Nowy terminal z agentem (K.6) — tylko host z caps `spawn`; inaczej odmowa bez ramki. */
  openSpawn(req: HostCmdArgs["spawn"]): Promise<HostOpenResult> {
    if (!this.hello.caps?.includes("spawn")) return Promise.resolve({ ok: false, status: 500, error: "spawn unsupported" });
    return this.rpc("spawn", { ...req });
  }

  /** Klawisz do terminala (K.6) — tylko host z caps `keys`; inaczej odmowa bez ramki. */
  sendKey(req: HostCmdArgs["keys"]): Promise<HostCmdValue["keys"]> {
    if (!this.hello.caps?.includes("keys")) return Promise.resolve({ ok: false, reason: "write-failed" });
    return this.rpc("keys", { termId: req.termId, key: req.key });
  }

  /** AppleScript w aplikacji (spec D5 v2 §9.2): `{t:"cmd", reqId, op:"osa", args:{argv, timeoutMs}}` →
   *  wynik `osascript` hosta. Tylko host `moduleone` i tylko argumenty w limitach (HOST_OSA_LIMITS,
   *  kształt `osaArgs`) — inaczej null bez ramki. null także przy rozłączeniu, limicie czasu,
   *  wyjątku hosta (ok:false) i złym kształcie wyniku. */
  osa(argv: string[], timeoutMs: number): Promise<HostCmdValue["osa"] | null> {
    if (this.hello.app !== "moduleone" || osaArgsProblem(argv, timeoutMs) !== null) return Promise.resolve(null);
    const waitMs = this.timeouts.osa + Math.max(0, timeoutMs - (HOST_RPC_TIMEOUT_MS.osa - OSA_RPC_MARGIN_MS));
    return this.rpc("osa", { argv: [...argv], timeoutMs }, waitMs) as Promise<HostCmdValue["osa"] | null>;
  }

  /** `app.*` (kontrakt N17 §7) — tylko host `moduleone`; inny host dostaje `unsupported` bez ramki. Wynik hosta nie
   *  jest dowodem bezpieczeństwa: trasa agenta sprawdza każde pole jeszcze raz. */
  app<K extends AppOp>(op: K, args: HostCmdArgs[K], waitMs?: number): Promise<AppReply<K>> {
    if (this.hello.app !== "moduleone") return Promise.resolve({ ok: false, why: "unsupported" });
    return this.rpc(op, args, waitMs ?? this.timeouts[op]) as unknown as Promise<AppReply<K>>;
  }

  /** Połączenie zamknięte: fakty znikają, każde oczekujące RPC kończy się wartością „gone". */
  disconnect(): void {
    if (!this.aliveFlag) return;
    this.aliveFlag = false;
    this.facts = [];
    this.byId.clear();
    this.expiredTypes.clear();
    for (const p of [...this.pending.values()]) p.settle(fallback(p.op, true), "gone");
    this.emit();
  }
}

// ── HostRegistry ──────────────────────────────────────────────────────────────

interface SlotEntry {
  host: TerminalHost;
  slot: number;
  off: (() => void) | null;
  cache: { key: string; facts: HostTerminalFact[] } | null;
  /** Host rozłączony, wpis trzyma slot w karencji. */
  gone: boolean;
  /** Ostatnia migawka faktów hosta (surowa, bez przesunięcia slotu) do `until`: dla wpisu `gone`
   *  albo dla nowego połączenia tego samego hosta, zanim przyśle pierwszą ramkę facts. */
  linger: { facts: HostTerminalFact[]; until: number; timer: unknown } | null;
}

export interface HostRegistryOptions {
  now?: () => number;
  /** Klasy zdarzeń (bez treści). */
  log?: (event: string, fields?: LogFields) => void;
  /** Karencja po zerwaniu hosta terminali (ms); 0 = usunięcie od razu (domyślnie, jak przed HOST-IDLE). */
  graceMs?: number;
  /** Zegar karencji (testy: fałszywy zegar). Domyślnie setTimeout/clearTimeout z unref. */
  timers?: { setTimeout(fn: () => void, ms: number): unknown; clearTimeout(t: unknown): void };
}

/** `slot`: host terminali — slot widoku (view.index = slot*VIEW_STRIDE + lokalny); `moduleone` — numer w jego puli. */
export interface HostSummary {
  hostId: string; app: HostHello["app"]; pid: number; slot: number; terminals: number; caps: HostCap[];
  /** Host w karencji po zerwaniu (HOST-IDLE); brak = połączony. */
  reconnecting?: true;
}

/** Host, który może uruchomić agenta (K.5): `label` = wherePrefix hosta („Obsidian”, „Obsidian #2”). */
export interface SpawnHost { hostId: string; label: string; app: HostHello["app"] }

/** Host bez terminali (moduleONE.app): w rejestrze, ale poza faktami i operacjami terminali. */
const noTerminals = (e: SlotEntry): boolean => e.host.hello.app === "moduleone";
/** Możliwości hosta (K0-67): pole `caps` hosta albo jego hello; host `moduleone` nigdy żadnych. */
function capsOf(h: TerminalHost): HostCap[] {
  if (h.hello.app === "moduleone") return [];
  return [...(h.caps ?? h.hello.caps ?? [])];
}

export class HostRegistry implements TerminalHost {
  private slots: Array<SlotEntry | null> = [];
  /** Hosty bez terminali (`moduleone`, K0-04c): osobna pula, poza przydziałem slotów widoku. */
  private appSlots: Array<SlotEntry | null> = [];
  private reserved = new Map<string, { slot: number; until: number; app: string; pid: number }>();
  private listeners = new Set<() => void>();
  private readonly now: () => number;
  private readonly log: (event: string, fields?: LogFields) => void;
  private readonly graceMs: number;
  private readonly tm: NonNullable<HostRegistryOptions["timers"]>;

  constructor(opts: HostRegistryOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
    this.graceMs = Math.max(0, opts.graceMs ?? 0);
    this.tm = opts.timers ?? {
      setTimeout: (fn, ms) => { const t = setTimeout(fn, ms); t.unref?.(); return t; },
      clearTimeout: (t) => clearTimeout(t as ReturnType<typeof setTimeout>),
    };
  }

  get hello(): HostHello {
    const hosts = this.ordered().filter((e) => !noTerminals(e));
    const obs = hosts.find((e) => e.host.hello.app === "obsidian");
    return {
      hostId: "registry",
      app: hosts[0]?.host.hello.app ?? "obsidian",
      pid: process.pid,
      vaultPath: obs?.host.hello.vaultPath ?? null,
    };
  }

  get size(): number { return this.ordered().length; }

  private ordered(): SlotEntry[] {
    return [...this.slots, ...this.appSlots].filter((e): e is SlotEntry => !!e);
  }

  private pool(app: string): Array<SlotEntry | null> {
    return app === "moduleone" ? this.appSlots : this.slots;
  }

  /** Podłącza host; ten sam hostId zastępuje poprzedni w tym samym slocie (także wpis w karencji —
   *  wtedy nowy wpis przejmuje jego migawkę faktów do pierwszej ramki facts). Zwraca slot. */
  add(host: TerminalHost): number {
    const hostId = host.hello.hostId;
    const slots = this.pool(host.hello.app);
    const now = this.now();
    for (const [id, r] of this.reserved) if (r.until <= now) this.reserved.delete(id);
    let slot = slots.findIndex((e) => e?.host.hello.hostId === hostId);
    let inherited: HostTerminalFact[] | null = null;
    let resumed = false;
    if (slot >= 0) {
      const prev = slots[slot]!;
      resumed = prev.gone;
      if (this.graceMs > 0 && !noTerminals(prev)) inherited = this.rawFacts(prev);
      this.detach(slots, slot);
    } else if ((slot = slots.findIndex((e) => !!e?.gone && e.host.hello.app === host.hello.app && e.host.hello.pid === host.hello.pid)) >= 0) {
      // Przeładowanie pluginu w trakcie karencji: nowy hostId, ten sam proces — slot od razu, bez starych faktów.
      this.detach(slots, slot);
    } else {
      // Własna rezerwacja; inaczej rezerwacja tego samego procesu tej samej aplikacji (przeładowanie
      // pluginu: nowa instancja = nowy hostId, pid Obsidiana bez zmian).
      let r: { id: string; slot: number } | null = null;
      const own = this.reserved.get(hostId);
      if (own && this.pool(own.app) === slots && !slots[own.slot]) r = { id: hostId, slot: own.slot };
      else {
        for (const [id, x] of this.reserved) {
          if (x.app === host.hello.app && x.pid === host.hello.pid && !slots[x.slot]) { r = { id, slot: x.slot }; break; }
        }
      }
      if (r) { slot = r.slot; this.reserved.delete(r.id); }
      else {
        const taken = new Set([...this.reserved.entries()].filter(([id, x]) => id !== hostId && this.pool(x.app) === slots).map(([, x]) => x.slot));
        slot = -1;
        for (let i = 0; i < MAX_SLOTS; i++) if (!slots[i] && !taken.has(i)) { slot = i; break; }
        // Wszystkie wolne sloty zarezerwowane: weź najstarszą rezerwację.
        if (slot < 0) for (let i = 0; i < MAX_SLOTS; i++) if (!slots[i]) { slot = i; break; }
        if (slot < 0) throw new Error("too many hosts");
      }
    }
    this.reserved.delete(hostId);
    const entry: SlotEntry = { host, slot, off: null, cache: null, gone: false, linger: null };
    entry.off = host.onChange?.(() => {
      entry.cache = null;
      // Pierwsza ramka facts nowego połączenia kończy przejętą migawkę.
      if (entry.linger && !this.awaitingFacts(entry)) this.clearLinger(entry);
      this.emit();
    }) ?? null;
    slots[slot] = entry;
    if (inherited && this.awaitingFacts(entry)) this.startLinger(entry, inherited);
    this.log("host.add", { hostId, app: host.hello.app, slot, ...(resumed ? { resumed: 1 } : {}) });
    this.emit();
    return slot;
  }

  /** Odłącza host (tylko jeśli to wciąż ten sam obiekt); slot zarezerwowany na SLOT_RESERVE_MS.
   *  Z karencją host terminali zostaje w slocie z ostatnią migawką (`host.linger`), a usunięcie
   *  (`host.remove`) przychodzi dopiero po graceMs bez ponownego hello. */
  remove(host: TerminalHost): void {
    const slots = this.pool(host.hello.app);
    const slot = slots.findIndex((e) => e?.host === host);
    if (slot < 0) return;
    const e = slots[slot]!;
    if (e.gone) return;
    if (this.graceMs > 0 && !noTerminals(e)) {
      const facts = this.rawFacts(e);
      try { e.off?.(); } catch {}
      e.off = null;
      e.gone = true;
      e.cache = null;
      this.startLinger(e, facts);
      this.log("host.linger", { hostId: host.hello.hostId, slot, ms: this.graceMs });
      this.emit();
      return;
    }
    this.finishRemove(slots, slot, host);
  }

  private finishRemove(slots: Array<SlotEntry | null>, slot: number, host: TerminalHost): void {
    this.detach(slots, slot);
    this.reserved.set(host.hello.hostId, { slot, until: this.now() + SLOT_RESERVE_MS, app: host.hello.app, pid: host.hello.pid });
    this.log("host.remove", { hostId: host.hello.hostId, slot });
    this.emit();
  }

  /** Nowe połączenie (RemoteHost) nie przysłało jeszcze żadnej ramki facts. */
  private awaitingFacts(e: SlotEntry): boolean {
    const seq = (e.host as Partial<RemoteHost>).seq;
    return typeof seq === "number" && seq < 0;
  }

  /** Fakty hosta bez przesunięcia slotu: migawka w karencji albo bieżące. */
  private rawFacts(e: SlotEntry): HostTerminalFact[] {
    if (e.linger && (e.gone || this.awaitingFacts(e))) return e.linger.facts;
    try { return e.host.terminals().slice(); } catch { return []; }
  }

  private startLinger(e: SlotEntry, facts: HostTerminalFact[]): void {
    if (e.linger) this.tm.clearTimeout(e.linger.timer);
    const until = e.linger && e.gone ? e.linger.until : this.now() + this.graceMs;
    const linger: NonNullable<SlotEntry["linger"]> = { facts, until, timer: null };
    linger.timer = this.tm.setTimeout(() => this.lingerExpired(e, linger), Math.max(0, until - this.now()));
    e.linger = linger;
    e.cache = null;
  }

  private clearLinger(e: SlotEntry): void {
    if (!e.linger) return;
    this.tm.clearTimeout(e.linger.timer);
    e.linger = null;
    e.cache = null;
  }

  private lingerExpired(e: SlotEntry, linger: NonNullable<SlotEntry["linger"]>): void {
    if (e.linger !== linger) return;
    e.linger = null;
    e.cache = null;
    const slots = this.pool(e.host.hello.app);
    if (slots[e.slot] !== e) return;
    if (e.gone) this.finishRemove(slots, e.slot, e.host);
    else this.emit();
  }

  private detach(slots: Array<SlotEntry | null>, slot: number): void {
    const e = slots[slot];
    if (!e) return;
    try { e.off?.(); } catch {}
    if (e.linger) this.tm.clearTimeout(e.linger.timer);
    e.linger = null;
    slots[slot] = null;
    while (slots.length && !slots[slots.length - 1]) slots.pop();
  }

  hosts(): HostSummary[] {
    return this.ordered().map((e) => ({
      hostId: e.host.hello.hostId, app: e.host.hello.app, pid: e.host.hello.pid, slot: e.slot,
      terminals: noTerminals(e) ? e.host.terminals().length : this.rawFacts(e).length, caps: capsOf(e.host),
      ...(e.gone ? { reconnecting: true as const } : {}),
    }));
  }

  onChange(cb: () => void): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  private emit(): void {
    for (const cb of [...this.listeners]) { try { cb(); } catch {} }
  }

  // ── Fakty ───────────────────────────────────────────────────────────────────

  private factsOf(e: SlotEntry, sameApp: number): HostTerminalFact[] {
    const host = e.host;
    const base = e.slot * VIEW_STRIDE;
    const label = host.hello.app === "app" ? "App" : "Obsidian";
    const suffix = sameApp > 1 ? ` #${e.slot + 1}` : "";
    const seq = (host as Partial<RemoteHost>).seq;
    const lingering = !!e.linger && (e.gone || this.awaitingFacts(e));
    const key = lingering ? `L|${base}|${suffix}` : typeof seq === "number" ? `${seq}|${base}|${suffix}` : null;
    if (key !== null && e.cache?.key === key) return e.cache.facts;
    const out: HostTerminalFact[] = [];
    for (const f of lingering ? e.linger!.facts : host.terminals()) {
      const local = f.view.index;
      if (local >= VIEW_STRIDE) { this.log("host.view-overflow", { hostId: host.hello.hostId }); continue; }
      out.push({
        ...f,
        view: { index: base + local, count: f.view.count },
        wherePrefix: `${label}${suffix}${f.view.count > 1 ? ` ${local + 1}` : ""}`,
        ...(lingering ? { reconnecting: true } : {}),
      });
    }
    if (key !== null) e.cache = { key, facts: out };
    return out;
  }

  /** Fakty wszystkich hostów w kolejności slotów i mapa termId → host (duplikat u drugiego odpada). */
  private snapshot(): { facts: HostTerminalFact[]; owner: Map<string, SlotEntry> } {
    const entries = this.ordered().filter((e) => !noTerminals(e));
    const perApp = new Map<string, number>();
    for (const e of entries) perApp.set(e.host.hello.app, (perApp.get(e.host.hello.app) ?? 0) + 1);
    const facts: HostTerminalFact[] = [];
    const owner = new Map<string, SlotEntry>();
    for (const e of entries) {
      for (const f of this.factsOf(e, perApp.get(e.host.hello.app) ?? 1)) {
        if (owner.has(f.termId)) continue;
        owner.set(f.termId, e);
        facts.push(f);
      }
    }
    return { facts, owner };
  }

  terminals(): HostTerminalFact[] {
    return this.snapshot().facts;
  }

  terminal(termId: string): HostTerminalFact | null {
    return this.snapshot().facts.find((f) => f.termId === termId) ?? null;
  }

  private hostFor(termId: string): TerminalHost | null {
    return this.snapshot().owner.get(termId)?.host ?? null;
  }

  // ── Operacje ────────────────────────────────────────────────────────────────

  async readRecentLines(termId: string, n: number): Promise<string[]> {
    const h = this.hostFor(termId);
    return h ? h.readRecentLines(termId, n) : [];
  }

  async typeText(req: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; agent?: HostAgent }):
    Promise<{ ok: true; token: string } | { ok: false; reason: HostRefusal }> {
    const h = this.hostFor(req.termId);
    return h ? h.typeText(req) : { ok: false, reason: "gone" };
  }

  async submit(termId: string, token: string): Promise<{ ok: boolean; reason?: HostRefusal }> {
    const h = this.hostFor(termId);
    return h ? h.submit(termId, token) : { ok: false, reason: "gone" };
  }

  release(termId: string, token: string): void {
    this.hostFor(termId)?.release(termId, token);
  }

  cancelPending(): void {
    for (const e of this.ordered()) { if (!noTerminals(e)) { try { e.host.cancelPending(); } catch {} } }
  }

  async focus(termId: string): Promise<"focused" | "gone"> {
    const h = this.hostFor(termId);
    return h ? h.focus(termId) : "gone";
  }

  /** Wykonawca `osa` (K0-04, spec D5 v2 §9.2): pierwszy żywy host `moduleone` w kolejności slotów;
   *  null = aplikacja nie jest podłączona (host-osa.ts → NO_HOST, bez lokalnego osascript). */
  osaHost(): OsaHost | null {
    for (const e of this.ordered()) {
      const h = e.host as TerminalHost & Partial<OsaHost> & { alive?: boolean };
      if (h.hello.app === "moduleone" && typeof h.osa === "function" && h.alive !== false) return h as OsaHost;
    }
    return null;
  }

  /** Wykonawca `app.*` (kontrakt N17 §7): JEDYNY żywy host `moduleone`, o ile jego pid z hello to pid nadzorcy usługi
   *  (rodzic przy `MC_DOCK_SUPERVISOR=stdin`). Brak nadzorcy, żaden host, dwa hosty `moduleone` albo host o innym pidzie
   *  = null (`no-app`). Celowo nie „pierwszy żywy host” jak `osaHost()`. */
  appHost(supervisorPid: number | null): AppHost | null {
    if (!supervisorPid || supervisorPid <= 1) return null;
    const live = this.ordered().filter((e) => e.host.hello.app === "moduleone" && !e.gone && (e.host as { alive?: boolean }).alive !== false);
    if (live.length !== 1) return null;
    const h = live[0].host as TerminalHost & Partial<AppHost>;
    if (h.hello.pid !== supervisorPid || typeof h.app !== "function") return null;
    return h as AppHost;
  }

  /** Pierwszy host Obsidiana w kolejności slotów (potem apka). */
  private opener(): SlotEntry | null {
    // Host w karencji (rozłączony) nie otworzy terminala.
    const entries = this.ordered().filter((e) => !e.gone);
    return entries.find((e) => e.host.hello.app === "obsidian") ?? entries.find((e) => e.host.hello.app === "app") ?? null;
  }

  private shift(r: HostOpenResult, e: SlotEntry): HostOpenResult {
    return r.ok ? { ...r, view: { index: r.view.index + e.slot * VIEW_STRIDE } } : r;
  }

  async openResume(req: { sessionId: string; cwd: string; title?: string }): Promise<HostOpenResult> {
    const e = this.opener();
    if (!e) return { ok: false, status: 404, error: "Brak hosta terminali." };
    return this.shift(await e.host.openResume(req), e);
  }

  async openAttach(req: { sessionId: string; shortId: string; name: string }): Promise<HostOpenResult> {
    const e = this.opener();
    if (!e) return { ok: false, status: 404, error: "Brak hosta terminali." };
    return this.shift(await e.host.openAttach(req), e);
  }

  // ── Projekty: spawn i keys (WP-NOC K.5, K.6; K0-67) ─────────────────────────

  /** Etykieta hosta jak wherePrefix jego wierszy, bez numeru widoku. */
  private hostLabel(e: SlotEntry): string {
    const same = this.ordered().filter((x) => !noTerminals(x) && x.host.hello.app === e.host.hello.app).length;
    return `${e.host.hello.app === "app" ? "App" : "Obsidian"}${same > 1 ? ` #${e.slot + 1}` : ""}`;
  }

  private spawnEntries(): SlotEntry[] {
    const live = this.ordered().filter((e) => !noTerminals(e) && capsOf(e.host).includes("spawn") && typeof e.host.openSpawn === "function"
      && (e.host as { alive?: boolean }).alive !== false);
    // Kolejność K.5: najpierw hosty Obsidiana (kolejność slotów), potem apka.
    return [...live.filter((e) => e.host.hello.app === "obsidian"), ...live.filter((e) => e.host.hello.app !== "obsidian")];
  }

  /** Hosty z caps `spawn` w kolejności trasowania. */
  spawnHosts(): SpawnHost[] {
    return this.spawnEntries().map((e) => ({ hostId: e.host.hello.hostId, label: this.hostLabel(e), app: e.host.hello.app }));
  }

  /** Spawn na wskazanym hoście (musi mieć caps `spawn`); null = takiego hosta nie ma (nic nie wysłano).
   *  Wynik z view.index przesuniętym o slot (jak resume). */
  async spawnOn(hostId: string, req: HostCmdArgs["spawn"]): Promise<HostOpenResult | null> {
    const e = this.spawnEntries().find((x) => x.host.hello.hostId === hostId);
    if (!e || !e.host.openSpawn) return null;
    return this.shift(await e.host.openSpawn(req), e);
  }

  /** Możliwości hosta, do którego należy terminal; [] = nieznany terminal albo stary host. */
  capsFor(termId: string): HostCap[] {
    const e = this.snapshot().owner.get(termId);
    return e ? capsOf(e.host) : [];
  }

  /** Rodzaj aplikacji hosta, do którego należy terminal (`obsidian`, `app`); null = nieznany terminal. UX1 P1:
   *  widget wyciąga tę aplikację na wierzch po fokusie. */
  appFor(termId: string): string | null {
    return this.snapshot().owner.get(termId)?.host.hello.app ?? null;
  }

  /** Klawisz do terminala (K.6): tylko host z caps `keys`; inaczej odmowa. */
  async sendKey(req: HostCmdArgs["keys"]): Promise<HostCmdValue["keys"]> {
    const e = this.snapshot().owner.get(req.termId);
    if (!e) return { ok: false, reason: "gone" };
    if (!capsOf(e.host).includes("keys") || !e.host.sendKey) return { ok: false, reason: "write-failed" };
    return e.host.sendKey(req);
  }
}
