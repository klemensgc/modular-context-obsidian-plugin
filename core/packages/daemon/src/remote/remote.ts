/** WP-REMOTE: spięcie zdalnego dostępu w usłudze (tylko tryb demona, `daemon.ts`; dock-core.ts tego nie importuje).
 *  Autorytet w pamięci + furtka + audyt; ramki nadzorcy wchodzą przez `accept`, aplikacja odbiera zmiany przez
 *  `serverHooks.sync` (trasa `GET /api/remote/sync` na porcie tablicy). */
import { RemoteAudit } from "./audit";
import { RemoteAuthority } from "./authority";
import { RemoteGate, type GateStatus } from "./gate";
import { SupervisorLink, type SupervisorFrame } from "./supervisor-frames";
import { installRemoteApi, type RemoteApi } from "./api";
import { installPush, type PushApi } from "./push-planner";
import { buildSlimState } from "./slim";
import type { PeopleSource } from "./people";
import type { RemoteCoreApi } from "../dock-core";
import { readPetSheet } from "../core/dock-pets";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface RemoteServerHooks {
  sync(nonce: string): { payload: string; mac: string } | null;
  capabilities(): object;
}

export interface RemoteOptions {
  remotePort: number | null;
  auditDir: string;
  /** Usługa ma nadzorcę na stdin (`MC_DOCK_SUPERVISOR=stdin`); bez niego furtka nigdy nie startuje. */
  supervisor: boolean;
  log?: LogFn;
  now?: () => number;
  /** Arkusz Glauki dla telefonu; domyślnie ten sam pet `glauka`, który aplikacja bierze z `/api/pets`. */
  petSheet?: ((maxBytes: number) => Buffer | null) | null;
  /** Multiplayer state frames (experimental), passed on after `remote.hello`. */
  onMultiplayer?: (raw: Record<string, unknown>) => void;
  /** Multiplayer installation key frame (once, after `remote.hello`). The object holds a private key: never log it. */
  onMultiplayerKey?: (raw: Record<string, unknown>) => void;
  /** Telemetry switch state frame, passed on after `remote.hello`. */
  onTelemetry?: (raw: Record<string, unknown>) => void;
  /** Telemetry seal key frame (once, after `remote.hello`). Holds a secret: never log it. */
  onTelemetryKey?: (raw: Record<string, unknown>) => void;
  /** Multiplayer: requests from people waiting here (empty when Multiplayer or accepting requests is off). The phone
   *  only shows them and notifies; it has no way to answer, allow or decline. */
  people?: PeopleSource;
}

export class Remote {
  readonly authority: RemoteAuthority;
  readonly gate: RemoteGate;
  readonly audit: RemoteAudit;
  private readonly link: SupervisorLink;
  private readonly log: LogFn;
  readonly serverHooks: RemoteServerHooks;
  /** Rodzaje fali 2 (widok, akcje, kolejka); null do `attachCore`. */
  api: RemoteApi | null = null;
  /** Fala 3: powiadomienia (za wyłącznikiem `push.enabled`); null do `attachCore`. */
  push: PushApi | null = null;

  constructor(private readonly opts: RemoteOptions) {
    this.log = opts.log ?? (() => undefined);
    this.authority = new RemoteAuthority({ now: opts.now });
    this.audit = new RemoteAudit(opts.auditDir, this.log);
    this.gate = new RemoteGate({ authority: this.authority, port: opts.remotePort, log: this.log, audit: this.audit, now: opts.now,
      petSheet: opts.petSheet === undefined ? (max) => readPetSheet("glauka", max) : opts.petSheet });
    this.link = new SupervisorLink({
      hello: (key) => { this.authority.hello(key); this.log("remote.supervisor.hello"); },
      state: (n, state, bad) => {
        this.authority.setState(state, bad);
        this.log("remote.supervisor.state", { n, enabled: !!state?.enabled, bad });
      },
      deny: (pendingId) => { const hit = this.gate.denyPending(pendingId); this.log("remote.supervisor.deny", { hit }); },
      multiplayer: (raw) => opts.onMultiplayer?.(raw),
      multiplayerKey: (raw) => opts.onMultiplayerKey?.(raw),
      telemetry: (raw) => opts.onTelemetry?.(raw),
      telemetryKey: (raw) => opts.onTelemetryKey?.(raw),
    }, (why) => this.log("remote.frame.ignored", { why }));
    this.serverHooks = {
      sync: (nonce) => this.authority.syncPayload(nonce, this.gate.syncStatus(), this.gate.pendingList()),
      capabilities: () => this.capabilities(),
    };
  }

  /** Fala 2: API telefonu nad rdzeniem (`DockCore.remoteApi()`, czytane przy każdym wywołaniu — rdzeń może wstać później). */
  attachCore(core: () => RemoteCoreApi | null): RemoteApi {
    this.api ??= installRemoteApi({ gate: this.gate, authority: this.authority, core, people: this.opts.people, audit: this.audit, log: this.log, now: this.opts.now });
    const safeCore = () => { try { return core(); } catch { return null; } };
    this.push ??= installPush({
      gate: this.gate, authority: this.authority, log: this.log, now: this.opts.now, people: this.opts.people,
      // Widok slim jak u telefonu (bez kolejki — planista patrzy tylko na stany agentów).
      view: () => {
        const c = safeCore();
        const s = this.authority.state;
        if (!c || !s) return null;
        return buildSlimState({ body: c.agents(), mac: { id: s.mac.id, name: s.mac.name }, queue: [], deviceId: "", inputStatus: (id) => c.inputStatus(id) });
      },
      idleMs: () => { try { return safeCore()?.ownerIdleMs() ?? null; } catch { return null; } },
    });
    return this.api;
  }

  accept(frame: SupervisorFrame): void {
    if (!this.opts.supervisor) return;
    this.link.accept(frame);
  }

  capabilities(): { available: boolean; enabled: boolean; gate: GateStatus; port: number | null } {
    return this.gate.capabilities();
  }

  async close(): Promise<void> {
    this.api?.close();
    this.push?.close();
    await this.gate.close();
    this.authority.wipe();
    await this.audit.flush();
  }
}
