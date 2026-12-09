import { request as httpsRequest } from "node:https";

/** Powód stanu, który nie pochodzi z sondy (K0-39a): `offline-flag` = `MC_DOCK_OFFLINE=1`, sonda sieci wyłączona. */
export type DockConnectionReason = "offline-flag";

export interface DockConnection {
  /** Reachability of the Claude API, not a claim about every internet service. */
  online: boolean | null;
  target: string;
  checkedAt: number;
  outages: Array<{ from: number; to: number | null }>;
  stalled: string[];
  /** Tylko gdy stan nie pochodzi z sondy. `offline-flag`: `online` zostaje `null` („nieznane”), nigdy `false` —
   *  demon nie sprawdzał sieci, więc nie twierdzi, że jej nie ma. Bez flagi pola nie ma (kształt jak przed K0-39a). */
  reason?: DockConnectionReason;
}

/** `/api/health.net`: to samo co `/api/agents.net` bez `stalled` (to zależy od listy agentów). */
export type DockConnectionHealth = Omit<DockConnection, "stalled">;

/** K0-39a: `MC_DOCK_OFFLINE=1` wyłącza sondę sieci demona i tablicy (testy integracyjne, piaskownice, VM bez sieci).
 *  Tylko dokładnie `"1"`, jak `MC_DOCK_SYNC_TRIPWIRE=1`. */
export function offlineFlag(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.MC_DOCK_OFFLINE === "1";
}

export interface ConnectionMonitorOptions {
  /** Brak = `offlineFlag(process.env)` w chwili konstrukcji (demon i embedded czytają tę samą zmienną). */
  offline?: boolean;
  /** `https.request` — wstrzykiwane w testach (licznik wywołań). Brak = `https.request` rozwiązywane przy każdym
   *  żądaniu (jak przed K0-39a: `--require` opakowujący moduł `https` działa także po konstrukcji). */
  request?: typeof httpsRequest;
}

/** No credentials, prompts or transcript content leave the machine. Any HTTP
 * response proves connectivity; 401/429/5xx must not become an offline alert.
 * Z `offline` (K0-39a) monitor nie wysyła żadnego żądania: bez HEAD, bez timera; stan `online: null` + `reason`. */
export class ClaudeConnectionMonitor {
  private timer: ReturnType<typeof setInterval> | null = null;
  private current: ReturnType<typeof httpsRequest> | null = null;
  private generation = 0;
  private failures = 0;
  private firstFailureAt = 0;
  private readonly offline: boolean;
  private readonly request: typeof httpsRequest | null;
  private state: DockConnection;

  constructor(opts: ConnectionMonitorOptions = {}) {
    this.offline = opts.offline ?? offlineFlag();
    this.request = opts.request ?? null;
    this.state = { online: null, target: "api.anthropic.com", checkedAt: 0, outages: [], stalled: [] };
    if (this.offline) this.state.reason = "offline-flag";
  }

  snapshot(): DockConnection {
    return { ...this.state, outages: this.state.outages.map((o) => ({ ...o })), stalled: [] };
  }

  /** Dla `/api/health.net` (K0-39a): stan sondy bez `stalled`. */
  health(): DockConnectionHealth {
    const s = this.snapshot();
    const out: DockConnectionHealth = { online: s.online, target: s.target, checkedAt: s.checkedAt, outages: s.outages };
    if (s.reason) out.reason = s.reason;
    return out;
  }

  start() {
    if (this.timer) return;
    this.state.online = null;
    this.state.checkedAt = 0;
    this.failures = 0;
    if (this.offline) return;
    this.timer = setInterval(() => this.check(), 30_000);
    this.check();
  }

  stop() {
    this.generation++;
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    this.current?.destroy();
    this.current = null;
  }

  private check() {
    if (this.current || !this.timer) return;
    const generation = this.generation;
    let settled = false;
    const finish = (online: boolean) => {
      if (settled || generation !== this.generation) return;
      settled = true;
      this.current = null;
      if (!this.timer) return;
      this.record(online, Date.now());
    };
    const req = (this.request ?? httpsRequest)("https://api.anthropic.com/", { method: "HEAD", timeout: 5000, agent: false }, (res) => {
      res.resume();
      finish(true);
    });
    this.current = req;
    req.on("timeout", () => req.destroy(new Error("connection timeout")));
    req.on("error", () => finish(false));
    req.end();
  }

  /** Separate from IO so outage transitions are deterministic and testable. */
  record(online: boolean, now: number) {
    this.state.checkedAt = now;
    if (online) {
      this.failures = 0;
      const outage = this.state.outages[this.state.outages.length - 1];
      if (outage && outage.to === null) outage.to = now;
      this.state.online = true;
      return;
    }
    if (++this.failures === 1) this.firstFailureAt = now;
    if (this.failures >= 2 && this.state.online !== false) {
      this.state.online = false;
      if (!this.state.outages.length || this.state.outages[this.state.outages.length - 1].to !== null) {
        this.state.outages.push({ from: this.firstFailureAt, to: null });
      }
      this.state.outages = this.state.outages.slice(-20);
    }
  }
}
