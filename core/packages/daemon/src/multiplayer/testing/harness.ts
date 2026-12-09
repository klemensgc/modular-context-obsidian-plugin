/** Test harness: two or three MultiplayerCore instances in one process with real HTTP servers, one stand-in for
 *  `tailscale serve` per (caller → recipient) pair (it injects the caller's login, as the real one would) and one
 *  shared fake clock. Directories live in the OS temp dir and are removed by explicit path. */
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import type { Server } from "node:http";
import { join } from "node:path";
import { MultiplayerCore } from "../core";
import { KeySigner } from "../signer";
import { startFakeServe, type FakeServe } from "./fake-serve";

export class FakeClock {
  constructor(public t = Date.UTC(2026, 10, 18, 10, 0, 0)) {}
  now = (): number => this.t;
  advance(ms: number): void { this.t += ms; }
}

/** `port` is the node's entrance port while it listens (0 when the entrance is closed); the OS picks it. */
export interface Node { name: string; login: string; address: string; readonly port: number; core: MultiplayerCore; dir: string }

export interface Rig {
  clock: FakeClock;
  nodes: Record<string, Node>;
  /** The stand-in in front of `to` used by `from`. */
  serve(from: string, to: string): FakeServe;
  close(): Promise<void>;
}

/** Every socket binds port 0 (the OS picks a free one), so parallel test files and other processes never collide.
 *  `base` is kept for call-site compatibility and ignored. */
export interface RigOptions {
  enable?: boolean;
  clock?: FakeClock;
  /** Nodes that behave as stage-1 (no live view). */
  stage1?: string[];
  liveTimings?: { hbMs?: number; connMaxMs?: number; silenceMs?: number; reconnectMs?: number };
  /** Tailscale login per node (default `<name>@example.test`); two nodes with one login = two Macs of one person. */
  logins?: Record<string, string>;
  /** Nodes built like the real service: no sandbox, `keyPolicy: "supervisor-only"`, key given as the app's frame. */
  appKeys?: Record<string, Record<string, string>>;
  /** Nodes built like the real service but with a test signer instead of the app's key (`ownReady` stays false). */
  testSigners?: string[];
  /** The beta scope between people (as the real service). Default false here: older tests cover the whole protocol. */
  beta?: boolean;
  /** Requests to an agent in the beta (as the app's frame turns them on); default on with the beta here. */
  agentRequests?: boolean;
}

export async function startRig(names: string[], _base?: number, opts: RigOptions = {}): Promise<Rig> {
  const clock = opts.clock ?? new FakeClock();
  const root = mkdtempSync(join(tmpdir(), "mp-rig-"));
  const nodes: Record<string, Node> = {};
  const serves = new Map<string, FakeServe>();
  const addr = (n: string) => `https://${n}.example.ts.net:8443`;
  const loginOf = (n: string) => opts.logins?.[n] ?? `${n}@example.test`;
  for (const from of names) for (const to of names) {
    if (from === to) continue;
    serves.set(`${from}>${to}`, await startFakeServe({ targetPort: () => nodes[to]?.core.gate?.port ?? null, login: loginOf(from) }));
  }
  for (const name of names) {
    const dir = join(root, name, "multiplayer");
    const appKey = opts.appKeys?.[name];
    const strict = !!appKey || (opts.testSigners ?? []).includes(name);
    const core = new MultiplayerCore({ dir, peerPort: 0, sandbox: !strict, ...(strict ? { keyPolicy: "supervisor-only" as const } : {}),
      ...(strict && !appKey ? { signer: KeySigner.generate() } : {}), version: "0.0.0-test", now: clock.now, tickMs: 0,
      liveView: !(opts.stage1 ?? []).includes(name), ...(opts.liveTimings ? { liveTimings: opts.liveTimings } : {}), beta: opts.beta === true, agentRequests: opts.agentRequests ?? opts.beta === true,
      connect: (a) => {
        const to = names.find((n) => addr(n) === a);
        const s = to ? serves.get(`${name}>${to}`) : undefined;
        return { protocol: "http:", host: "127.0.0.1", port: s ? s.port : 1 };
      } });
    if (appKey) await core.acceptKey({ t: "multiplayer.key", v: 1, jwk: appKey });
    await core.init();
    nodes[name] = { name, login: loginOf(name), address: addr(name), core, dir,
      get port() { return core.gateStatus === "listening" ? (core.gate.port ?? 0) : 0; } };
    if (opts.enable !== false) await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: addr(name), displayName: name.toUpperCase(),
      selfLogin: loginOf(name) });
  }
  return {
    clock, nodes,
    serve: (from, to) => serves.get(`${from}>${to}`)!,
    close: async () => {
      for (const n of Object.values(nodes)) await n.core.close();
      for (const s of serves.values()) await s.close();
      // Zapis w tle tuż przed zamknięciem potrafi chwilowo zostawić wpis w katalogu (ENOTEMPTY pod obciążeniem).
      rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    },
  };
}

/** Listens on 127.0.0.1 with an OS-chosen port; rejects (instead of hanging) when the bind fails. */
export function listenLocal(server: Server): Promise<number> {
  return new Promise<number>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      server.off("error", reject);
      const a = server.address();
      resolve(a && typeof a === "object" ? a.port : 0);
    });
  });
}
