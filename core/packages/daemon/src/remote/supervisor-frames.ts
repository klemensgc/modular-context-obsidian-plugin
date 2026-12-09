/** WP-REMOTE (plan §5.2): ramki aplikacja → usługa na stdin (`MC_DOCK_SUPERVISOR=stdin`).
 *
 *  NDJSON, UTF-8, jedna ramka na linię, linia ≤ 256 KB. Zły JSON, nieznane `t`, zły kształt i za długa linia
 *  są pomijane (wołający loguje samą klasę). Dekoder nie dotyka strumienia: strażnik końca rury
 *  (`watchSupervisorStdin`) dalej sam decyduje o „nadzorcy nie ma”.
 *
 *  Kolejność (`SupervisorLink`): pierwsza `remote.hello` niesie `supKey`; druga i kolejne pomijane;
 *  `remote.state` i `remote.deny` sprzed `hello` pomijane. `multiplayer.key` (klucz instalacji z pęku kluczy aplikacji)
 *  przyjmowana tylko po `hello` i tylko raz na życie procesu; jej treść nigdy nie trafia do logu (log niesie samą klasę).
 *  Telemetria tak samo: `telemetry.state` po `hello`, `telemetry.key` po `hello` i raz na życie procesu
 *  (kształt sprawdza `telemetry/seal.ts`).
 *  Przełącznik sterowania przez agenta (`agent.state {n, enabled}`, kontrakt N17 §6): po `hello`, `n` rośnie ściśle
 *  (starsza albo powtórzona ramka pomijana). Stan trzyma `AGENT_SWITCH` tego procesu; przed pierwszą ramką = wyłączony. */
import { b64urlBytes, sanitizeRemoteState, type RemoteState } from "./state-schema";

export const FRAME_LINE_MAX = 256 * 1024;

export type SupervisorFrame =
  | { t: "remote.hello"; supKey: Buffer }
  | { t: "remote.state"; n: number; state: RemoteState | null; bad: boolean }
  | { t: "remote.deny"; pendingId: string }
  /** Multiplayer (experimental): the object is checked by `multiplayer/frames.ts` (it needs the sandbox flag). */
  | { t: "multiplayer.state"; raw: Record<string, unknown> }
  /** Multiplayer installation key from the app's keychain; checked by `multiplayer/frames.ts`. Never logged. */
  | { t: "multiplayer.key"; raw: Record<string, unknown> }
  /** Telemetry switch state held by the app; checked by `telemetry/seal.ts`. */
  | { t: "telemetry.state"; raw: Record<string, unknown> }
  /** Telemetry seal key from the app's keychain; checked by `telemetry/seal.ts`. Never logged. */
  | { t: "telemetry.key"; raw: Record<string, unknown> }
  /** The app's "Let agents change modularOS" switch together with the install gesture (N17 contract §6). */
  | { t: "agent.state"; n: number; enabled: boolean };

export type FrameSkip = "json" | "too-long" | "unknown-t" | "bad-shape";

/** Jedna linia → ramka albo klasa odrzucenia. `remote.state` o złym kształcie stanu NIE jest pomijany:
 *  wychodzi z `bad:true` (furtka zamknięta w stanie `bad-state`). */
export function parseFrameLine(line: string): SupervisorFrame | FrameSkip {
  let o: unknown;
  try { o = JSON.parse(line); } catch { return "json"; }
  if (!o || typeof o !== "object" || Array.isArray(o)) return "bad-shape";
  const f = o as Record<string, unknown>;
  if (typeof f.t !== "string") return "bad-shape";
  if (f.t !== "remote.hello" && f.t !== "remote.state" && f.t !== "remote.deny" && f.t !== "multiplayer.state" && f.t !== "multiplayer.key"
    && f.t !== "telemetry.state" && f.t !== "telemetry.key" && f.t !== "agent.state") return "unknown-t";
  if (f.t === "agent.state") {
    // Bez pola `v` albo `v: 1`; każde inne pole poza `t`, `v`, `n`, `enabled` = zły kształt.
    if (f.v !== undefined && f.v !== 1) return "bad-shape";
    if (Object.keys(f).some((k) => k !== "t" && k !== "v" && k !== "n" && k !== "enabled")) return "bad-shape";
    if (typeof f.n !== "number" || !Number.isSafeInteger(f.n) || f.n < 0 || typeof f.enabled !== "boolean") return "bad-shape";
    return { t: "agent.state", n: f.n, enabled: f.enabled };
  }
  if (f.v !== 1) return "bad-shape";
  if (f.t === "multiplayer.state") return { t: "multiplayer.state", raw: f };
  if (f.t === "multiplayer.key") return { t: "multiplayer.key", raw: f };
  if (f.t === "telemetry.state") return { t: "telemetry.state", raw: f };
  if (f.t === "telemetry.key") return { t: "telemetry.key", raw: f };
  if (f.t === "remote.hello") {
    const key = b64urlBytes(f.supKey, 32);
    return key ? { t: "remote.hello", supKey: key } : "bad-shape";
  }
  if (f.t === "remote.deny") {
    return typeof f.pendingId === "string" && /^pend_[0-9a-f]{16}$/.test(f.pendingId) ? { t: "remote.deny", pendingId: f.pendingId } : "bad-shape";
  }
  if (typeof f.n !== "number" || !Number.isSafeInteger(f.n) || f.n < 0) return "bad-shape";
  if (f.state === null) return { t: "remote.state", n: f.n, state: null, bad: false };
  const state = sanitizeRemoteState(f.state);
  return { t: "remote.state", n: f.n, state, bad: state === null };
}

/** Dekoder strumienia: kawałki bajtów → ramki. Linia dłuższa niż `FRAME_LINE_MAX` jest odrzucana w całości
 *  (aż do najbliższego `\n`), bez buforowania ponad limit. */
export class SupervisorFrameDecoder {
  private parts: Buffer[] = [];
  private size = 0;
  private discarding = false;

  constructor(private readonly onFrame: (f: SupervisorFrame) => void, private readonly onSkip: (why: FrameSkip) => void = () => undefined) {}

  push(chunk: Buffer | string): void {
    let buf = typeof chunk === "string" ? Buffer.from(chunk, "utf8") : chunk;
    while (buf.length) {
      const nl = buf.indexOf(0x0a);
      const piece = nl === -1 ? buf : buf.subarray(0, nl);
      if (!this.discarding) {
        if (this.size + piece.length > FRAME_LINE_MAX) {
          this.discarding = true;
          this.parts = [];
          this.size = 0;
          this.onSkip("too-long");
        } else {
          this.parts.push(piece);
          this.size += piece.length;
        }
      }
      if (nl === -1) return;
      buf = buf.subarray(nl + 1);
      if (this.discarding) { this.discarding = false; continue; }
      const line = Buffer.concat(this.parts).toString("utf8").trim();
      this.parts = [];
      this.size = 0;
      if (!line) continue;
      const r = parseFrameLine(line);
      if (typeof r === "string") this.onSkip(r);
      else this.onFrame(r);
    }
  }
}

export interface SupervisorSink {
  hello(supKey: Buffer): void;
  state(n: number, state: RemoteState | null, bad: boolean): void;
  deny(pendingId: string): void;
  /** Multiplayer state frame (after `hello`, like `remote.state`); absent = ignored. */
  multiplayer?(raw: Record<string, unknown>): void;
  /** Multiplayer installation key frame (after `hello`, once per process); absent = ignored. */
  multiplayerKey?(raw: Record<string, unknown>): void;
  /** Telemetry state frame (after `hello`); absent = ignored. */
  telemetry?(raw: Record<string, unknown>): void;
  /** Telemetry seal key frame (after `hello`, once per process); absent = ignored. */
  telemetryKey?(raw: Record<string, unknown>): void;
  /** Agent switch frame (after `hello`); absent = only `AGENT_SWITCH` of this process is updated. */
  agentState?(n: number, enabled: boolean): void;
}

/** Przełącznik sterowania przez agenta w tym procesie: przed pierwszą ramką `agent.state` wyłączony. */
export class AgentSwitchState {
  private n = -1;
  private on = false;
  /** Nowa ramka; false = starsza albo powtórzona (pominięta). */
  accept(n: number, enabled: boolean): boolean {
    if (!Number.isSafeInteger(n) || n <= this.n) return false;
    this.n = n;
    this.on = enabled === true;
    return true;
  }
  get enabled(): boolean { return this.on; }
  /** Była już jakaś ramka. */
  get seen(): boolean { return this.n >= 0; }
}

/** Stan przełącznika usługi (ramki nadzorcy). Trasy `/api/agent/*` czytają go przy każdym wywołaniu. */
export const AGENT_SWITCH = new AgentSwitchState();

export type FrameIgnored = "hello-again" | "before-hello" | "key-again" | "stale";

/** Porządek ramek nadzorcy: `hello` raz, reszta dopiero po nim. */
export class SupervisorLink {
  private helloSeen = false;
  private keySeen = false;
  private telKeySeen = false;
  constructor(private readonly sink: SupervisorSink, private readonly onIgnored: (why: FrameIgnored) => void = () => undefined,
    private readonly agentSwitch: AgentSwitchState = AGENT_SWITCH) {}

  get hasHello(): boolean { return this.helloSeen; }

  accept(f: SupervisorFrame): void {
    if (f.t === "remote.hello") {
      if (this.helloSeen) return this.onIgnored("hello-again");
      this.helloSeen = true;
      return this.sink.hello(f.supKey);
    }
    if (!this.helloSeen) return this.onIgnored("before-hello");
    if (f.t === "remote.state") return this.sink.state(f.n, f.state, f.bad);
    if (f.t === "multiplayer.state") return this.sink.multiplayer?.(f.raw);
    if (f.t === "multiplayer.key") {
      if (this.keySeen) return this.onIgnored("key-again");
      this.keySeen = true;
      return this.sink.multiplayerKey?.(f.raw);
    }
    if (f.t === "telemetry.state") return this.sink.telemetry?.(f.raw);
    if (f.t === "agent.state") {
      if (!this.agentSwitch.accept(f.n, f.enabled)) return this.onIgnored("stale");
      return this.sink.agentState?.(f.n, f.enabled);
    }
    if (f.t === "telemetry.key") {
      if (this.telKeySeen) return this.onIgnored("key-again");
      this.telKeySeen = true;
      return this.sink.telemetryKey?.(f.raw);
    }
    this.sink.deny(f.pendingId);
  }
}
