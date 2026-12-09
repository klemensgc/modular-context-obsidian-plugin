/** Test harness for two people: nodes built like the real service (installation key given as the app's frame, seals,
 *  the beta scope), local routes over real HTTP with a switchable caller (the app process, another human, an agent,
 *  an unidentified caller), and small readers of the journal. Logins differ per node (`<name>@example.test`). */
import { generateKeyPairSync } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { join } from "node:path";
import type { PeerInfo } from "../../core/peer-guard";
import { MultiplayerCore } from "../core";
import { LocalRoutes } from "../local-routes";
import { APP, startFlowRig, type FlowNode, type FlowRig } from "./flow-rig";
import { listenLocal, type RigOptions } from "./harness";

export type Jwk = Record<string, string>;

/** A private P-256 JWK as the app hands it over (frame `multiplayer.key`). */
export function appJwk(): Jwk {
  const j = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }) as Jwk;
  return { kty: j.kty, crv: j.crv, x: j.x, y: j.y, d: j.d };
}

export const NOT_APP: PeerInfo = { pid: 5150, kind: "human" };
export const AGENT: PeerInfo = { pid: 5151, kind: "agent", agent: "claude" };
export const UNKNOWN: PeerInfo = { pid: null, kind: "unknown", reason: "no-match" };

export interface PeopleRig extends FlowRig { keys: Record<string, Jwk> }

/** Nodes with an installation key from the app and the beta scope (unless `opts` says otherwise). */
export async function startPeopleRig(names: string[], opts: RigOptions = {}): Promise<PeopleRig> {
  const appKeys: Record<string, Jwk> = {};
  for (const n of names) appKeys[n] = appJwk();
  return Object.assign(await startFlowRig(names, undefined, { appKeys, beta: true, ...opts }), { keys: appKeys });
}

/** The node's service started again on the same directory with the same installation key (a restart). The old core
 *  must be closed first. Requests go out through the rig's stand-ins, as before. */
export async function restartCore(r: PeopleRig, node: FlowNode): Promise<MultiplayerCore> {
  const names = Object.keys(r.n);
  const core = new MultiplayerCore({ dir: node.dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0.0.0-test", now: r.clock.now,
    tickMs: 0, beta: true, agentRequests: true, connect: (a) => {
      const to = names.find((x) => r.n[x].address === a);
      return { protocol: "http:", host: "127.0.0.1", port: to ? r.rig.serve(node.name, to).port : 1 };
    } });
  await core.acceptKey({ t: "multiplayer.key", v: 1, jwk: r.keys[node.name] });
  await core.init();
  await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: node.address, displayName: node.name.toUpperCase(), selfLogin: node.login });
  return core;
}

/** Makes writes of one file fail (its name is taken by a non-empty directory) until `unblock`, which puts the last
 *  saved version back: what is on disk afterwards is exactly what was saved before the block. */
export function blockFile(node: FlowNode, file: string): { unblock(): void } {
  const path = join(node.dir, file), kept = `${path}.kept`;
  let had = false;
  // Węzeł może zapisać plik między przeniesieniem a założeniem katalogu (ENOTDIR): nowszy plik też idzie do `kept`.
  for (let i = 0; ; i++) {
    if (existsSync(path)) { renameSync(path, kept); had = true; }
    try { mkdirSync(join(path, "held"), { recursive: true }); break; } catch (e) {
      const code = (e as NodeJS.ErrnoException).code;
      if (i >= 4 || (code !== "ENOTDIR" && code !== "EEXIST")) throw e;
    }
  }
  return { unblock: () => { rmSync(path, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }); if (had) renameSync(kept, path); } };
}

export interface Api {
  who: { peer: PeerInfo };
  routes: LocalRoutes;
  call(method: string, path: string, body?: unknown, as?: PeerInfo): Promise<{ status: number; json: any }>;
  close(): Promise<void>;
}

/** The node's real local routes (core and flow) on a local port; the caller is `who.peer` (the app by default). */
export async function localApi(r: FlowRig, node: FlowNode, peer: PeerInfo = APP): Promise<Api> {
  const routes = new LocalRoutes(node.core, r.clock.now);
  node.flow.install(routes);
  const who = { peer };
  let next: PeerInfo | null = null;
  const srv: Server = createServer((req, res) => {
    const caller = next ?? who.peer;
    next = null;
    void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...caller }));
  });
  const port = await listenLocal(srv);
  const call = (method: string, path: string, body?: unknown, as?: PeerInfo) => new Promise<{ status: number; json: any }>((resolve, reject) => {
    next = as ?? null;
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path: `/api/multiplayer/${path}`, agent: false,
      headers: { "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}) } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { let json: any = null; try { json = JSON.parse(Buffer.concat(c).toString("utf8")); } catch { /* none */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
  return { who, routes, call, close: () => new Promise((res) => { srv.closeAllConnections?.(); srv.close(() => res()); }) };
}

/** Journal lines of a node (after its queue is written). */
export async function journalOf(node: FlowNode): Promise<Record<string, any>[]> {
  await node.core.journal.flush();
  return readdirSync(node.dir).filter((f) => f.startsWith("log-")).flatMap((f) => readFileSync(join(node.dir, f), "utf8").split("\n").filter(Boolean))
    .map((l) => JSON.parse(l) as Record<string, any>);
}

export const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;
