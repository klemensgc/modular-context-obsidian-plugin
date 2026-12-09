/** Sejf — piaskownica testowa (tylko testy; zmyślone sekrety).
 *
 *  - atrapa strażnika: podmiot wybiera nagłówek `X-Test-Peer` (human | agentA | agentA2 | agentB | envAgent | unknown |
 *    supervisor | humanNoTty) — istnieje wyłącznie w tym pliku, kod produkcyjny go nie zna;
 *  - atrapa tabeli procesów i katalogów roboczych (katalogi w /private/tmp/mo-sejf-*);
 *  - atrapa aplikacji-nadzorcy: pisze ramki `vault.*` do rury stdin usługi i pieczętuje użycia (kontrakt §6) kluczem
 *    testowym; wartości są zmyślone i żyją tylko w pamięci testu. */
import { createCipheriv, createDecipheriv, createPublicKey, diffieHellman, generateKeyPairSync, hkdfSync, randomBytes, type KeyObject } from "node:crypto";
import { mkdtempSync, mkdirSync, realpathSync, rmSync } from "node:fs";
import type { IncomingMessage } from "node:http";
import { join } from "node:path";
import { PassThrough } from "node:stream";
import { startDockServer, type DockServerHandle, type DockServerHooks } from "../../core/dock-server";
import { PeerGuard, type PeerInfo } from "../../core/peer-guard";
import type { ProcInfo } from "../../proc-table";
import type { Clock } from "../mirror";
import { installSecrets, type InstalledSecrets } from "../service";
import { vaultMac } from "../sync";

export const LAB_PORTS = [47980, 47981, 47982, 47983, 47984];

export class FakeClock implements Clock {
  wall = 1_795_000_000;
  mono = 10_000_000;
  wallSec(): number { return this.wall; }
  monoMs(): number { return this.mono; }
  /** Upływ czasu: oba zegary. */
  advance(sec: number): void { this.wall += sec; this.mono += sec * 1000; }
}

function proc(pid: number, ppid: number, args: string, tty: string | null, elapsedSec = 600): ProcInfo {
  const exe = args.split(" ")[0];
  return { pid, ppid, tty, stat: "S", etime: "10:00", elapsedSec, args, exe, comm: exe.split("/").pop()! };
}

export type LabPeer = "human" | "agentA" | "agentA2" | "agentB" | "envAgent" | "unknown" | "supervisor" | "humanNoTty";

export interface LabProcs { table: Map<number, ProcInfo>; peers: Record<LabPeer, PeerInfo> }

/** Drzewo procesów: człowiek w terminalu; agent A (claude 600) z dwoma powłokami; agent B (claude 700) w innym katalogu. */
export function labProcs(): LabProcs {
  const table = new Map<number, ProcInfo>([
    [1, proc(1, 0, "/sbin/launchd", null, 100_000)],
    [400, proc(400, 1, "-zsh", "ttys001", 5_000)],
    [500, proc(500, 400, "/usr/bin/curl", "ttys001", 1)],
    [600, proc(600, 400, "claude", "ttys001", 3_000)],
    [605, proc(605, 600, "/bin/zsh -c mo", "ttys001", 2)],
    [610, proc(610, 605, "/usr/local/bin/node mo.cjs", "ttys001", 1)],
    [620, proc(620, 600, "/bin/zsh -c mo", "ttys001", 1)],
    [700, proc(700, 1, "claude", "ttys002", 2_000)],
    [710, proc(710, 700, "/usr/local/bin/node mo.cjs", "ttys002", 1)],
    [800, proc(800, 1, "/usr/local/bin/node mo.cjs", null, 1)],
    [300, proc(300, 1, "/Applications/moduleONE.app/Contents/MacOS/moduleONE", null, 9_000)],
  ]);
  const peers: Record<LabPeer, PeerInfo> = {
    human: { pid: 500, kind: "human", chain: [500, 400, 1] },
    agentA: { pid: 610, kind: "agent", agent: "claude", chain: [610, 605, 600, 400, 1] },
    agentA2: { pid: 620, kind: "agent", agent: "claude", chain: [620, 600, 400, 1] },
    agentB: { pid: 710, kind: "agent", agent: "claude", chain: [710, 700, 1] },
    envAgent: { pid: 800, kind: "agent", agent: "claude", chain: [800, 1] },
    unknown: { pid: null, kind: "unknown", reason: "no-chain" },
    supervisor: { pid: 300, kind: "human", supervisor: true, chain: [300, 1] },
    humanNoTty: { pid: 800, kind: "human", chain: [800, 1] },
  };
  return { table, peers };
}

export interface LabRecord { id: string; name: string; kind?: string; fields?: string[]; labels?: string[]; reveal?: "ask" | "never"; maxTtl?: number; opRefs?: string[]; value: string }

/** Pieczęć aplikacji (kontrakt §6) — wersja testowa. */
export function sealFor(pubRaw: Buffer, useId: string, values: string[]): { epk: string; nonce: string; box: string } {
  const pub = createPublicKey({ key: { kty: "OKP", crv: "X25519", x: pubRaw.toString("base64url") }, format: "jwk" });
  const mine = generateKeyPairSync("x25519");
  const epk = Buffer.from(mine.publicKey.export({ format: "jwk" }).x!, "base64url");
  const shared = diffieHellman({ privateKey: mine.privateKey, publicKey: pub });
  if (shared.every((b) => b === 0)) throw new Error("zero shared");
  const key = Buffer.from(hkdfSync("sha256", shared, Buffer.concat([pubRaw, epk]), Buffer.from("modularos/secrets/use/v1"), 32));
  const nonce = randomBytes(12);
  const c = createCipheriv("aes-256-gcm", key, nonce);
  c.setAAD(Buffer.from(useId, "utf8"));
  const box = Buffer.concat([c.update(Buffer.from(JSON.stringify({ v: 1, values }), "utf8")), c.final(), c.getAuthTag()]);
  return { epk: epk.toString("base64url"), nonce: nonce.toString("base64url"), box: box.toString("base64url") };
}

/** Strona `mo`: para jednorazowa i otwarcie pieczęci. */
export function moKeys(): { pub: string; open(useId: string, epk: string, nonce: string, box: string): string[] } {
  const kp = generateKeyPairSync("x25519");
  const pubRaw = Buffer.from(kp.publicKey.export({ format: "jwk" }).x!, "base64url");
  return {
    pub: pubRaw.toString("base64url"),
    open(useId, epkS, nonceS, boxS) {
      const epk = Buffer.from(epkS, "base64url");
      const peer: KeyObject = createPublicKey({ key: { kty: "OKP", crv: "X25519", x: epkS }, format: "jwk" });
      const shared = diffieHellman({ privateKey: kp.privateKey, publicKey: peer });
      const key = Buffer.from(hkdfSync("sha256", shared, Buffer.concat([pubRaw, epk]), Buffer.from("modularos/secrets/use/v1"), 32));
      const box = Buffer.from(boxS, "base64url");
      const d = createDecipheriv("aes-256-gcm", key, Buffer.from(nonceS, "base64url"));
      d.setAAD(Buffer.from(useId, "utf8"));
      d.setAuthTag(box.subarray(box.length - 16));
      return (JSON.parse(Buffer.concat([d.update(box.subarray(0, box.length - 16)), d.final()]).toString("utf8")) as { values: string[] }).values;
    },
  };
}

export const NONCE = "AAECAwQFBgcICQoLDA0ODw";

export interface Lab {
  port: number;
  dirA: string;
  dirB: string;
  clock: FakeClock;
  logs: string[];
  stdin: PassThrough;
  secrets: InstalledSecrets;
  key: Buffer;
  procs: LabProcs;
  /** Ramka aplikacji (surowa linia NDJSON). */
  frame(o: Record<string, unknown>): Promise<void>;
  hello(): Promise<void>;
  catalog(records: LabRecord[]): Promise<void>;
  grants(list: Record<string, unknown>[], state?: "ready" | "paused"): Promise<void>;
  decide(requestId: string, decision: "granted" | "denied", grantId?: string): Promise<void>;
  /** Atrapa aplikacji odpowiada na każde `use` w `sync` (pieczęć albo błąd). */
  autoSeal(mode: "ok" | "silent" | { error: string }): void;
  call(peer: LabPeer, method: "GET" | "POST", path: string, body?: unknown, headers?: Record<string, string>): Promise<{ status: number; json: any; text: string }>;
  /** `sync` jako nadzorca, z weryfikacją MAC. */
  sync(params?: string): Promise<{ status: number; payload: any; raw: any }>;
  grant(over: Record<string, unknown>): Record<string, unknown>;
  close(): void;
}

const hooks = (): DockServerHooks => ({
  listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
  setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
});

export async function startLab(opts: { supervised?: boolean; sealWaitMs?: number } = {}): Promise<Lab> {
  const root = realpathSync(mkdtempSync("/private/tmp/mo-sejf-1a-"));
  const dirA = join(root, "proj-a"), dirB = join(root, "proj-a-private");
  mkdirSync(join(dirA, "sub"), { recursive: true });
  mkdirSync(dirB, { recursive: true });
  const clock = new FakeClock();
  const logs: string[] = [];
  const log = (event: string, fields?: Record<string, unknown>) => { logs.push(`${event} ${JSON.stringify(fields ?? {})}`); };
  const procs = labProcs();
  const stdin = new PassThrough();
  const cwdMap = new Map<number, string>([[600, dirA], [700, dirB], [400, root]]);
  const identify = async (req: IncomingMessage): Promise<PeerInfo> => {
    const k = String(req.headers["x-test-peer"] ?? "unknown") as LabPeer;
    return { ...(procs.peers[k] ?? procs.peers.unknown) };
  };
  const secrets = installSecrets({ supervised: opts.supervised ?? true, stdin, identify, procs: () => ({ get: (pid) => procs.table.get(pid) }),
    log, clock, cwdOf: async (pid) => cwdMap.get(pid) ?? null });
  if (opts.sealWaitMs) (secrets.service as unknown as { opts: { sealWaitMs: number } }).opts.sealWaitMs = opts.sealWaitMs;
  // Testy plików idą równolegle w osobnych procesach: próba bindu na kolejnych portach z puli (zajęty = następny).
  let server: DockServerHandle | null = null;
  for (let attempt = 0; attempt < 40 && !server; attempt++) {
    const p = LAB_PORTS[attempt % LAB_PORTS.length];
    server = await startDockServer(p, hooks(), { mode: "daemon", peerGuard: new PeerGuard({ identify }), secrets }).catch(async () => {
      await new Promise((r) => setTimeout(r, 25 * Math.floor(attempt / LAB_PORTS.length)));
      return null;
    });
  }
  if (!server) throw new Error("brak wolnego portu 47980–47984");
  const port = server.port;
  const key = randomBytes(32);
  const values = new Map<string, LabRecord>();
  let nCat = 0, nGr = 0;
  let seal: "ok" | "silent" | { error: string } = "silent";
  let sealing = false;
  let stopped = false;

  const frame = async (o: Record<string, unknown>) => { stdin.write(`${JSON.stringify({ v: 1, ...o })}\n`); await new Promise((r) => setImmediate(r)); };
  const call: Lab["call"] = async (peer, method, path, body, headers = {}) => {
    const r = await fetch(`http://127.0.0.1:${port}${path}`, { method, headers: { "X-MC-Dock": "1", "X-Test-Peer": peer, Connection: "close",
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}), ...headers }, ...(body !== undefined ? { body: JSON.stringify(body) } : {}) });
    const text = await r.text();
    let json: unknown = null;
    try { json = JSON.parse(text); } catch { /* tekst */ }
    return { status: r.status, json, text };
  };
  const sync: Lab["sync"] = async (params = "") => {
    const r = await call("supervisor", "GET", `/api/secrets/sync${params}`, undefined, { "X-MO-Sync-Nonce": NONCE });
    if (r.status !== 200) return { status: r.status, payload: null, raw: r.json };
    if (vaultMac(key, r.json.payload) !== r.json.mac) throw new Error("zły MAC");
    return { status: 200, payload: JSON.parse(r.json.payload), raw: r.json };
  };
  // Pętla atrapy aplikacji: długie odpytywanie i pieczętowanie użyć.
  const sealLoop = async () => {
    if (sealing) return;
    sealing = true;
    let since = 0;
    while (!stopped && seal !== "silent") {
      const s = await sync(`?wait=1&since=${since}`).catch(() => null);
      if (!s || s.status !== 200) { await new Promise((r) => setTimeout(r, 20)); continue; }
      since = s.payload.seq;
      for (const u of s.payload.uses) {
        if (typeof seal === "object") { await frame({ t: "vault.sealed", useId: u.useId, ok: false, error: seal.error }); continue; }
        const vals = u.items.map((i: { record: string }) => [...values.values()].find((v) => v.id === i.record)!.value);
        await frame({ t: "vault.sealed", useId: u.useId, ok: true, ...sealFor(Buffer.from(u.pub, "base64url"), u.useId, vals), usesLeft: {} });
      }
    }
    sealing = false;
  };
  const lab: Lab = {
    port, dirA, dirB, clock, logs, stdin, secrets, key, procs, frame, call, sync,
    hello: () => frame({ t: "vault.hello", key: key.toString("base64url") }),
    catalog: (records) => {
      values.clear();
      for (const r of records) values.set(r.name, r);
      return frame({ t: "vault.catalog", n: ++nCat, truncated: false, items: records.map((r) => ({ id: r.id, name: r.name, kind: r.kind ?? "token",
        fields: r.fields ?? ["value"], labels: r.labels ?? [], reveal: r.reveal ?? "ask", maxTtl: r.maxTtl ?? 86_400, opRefs: r.opRefs ?? [] })) });
    },
    grants: (list, state = "ready") => frame({ t: "vault.grants", n: ++nGr, state, grants: list }),
    decide: (requestId, decision, grantId) => frame({ t: "vault.decision", requestId, decision, ...(grantId ? { grantId } : {}) }),
    autoSeal: (mode) => { seal = mode; void sealLoop(); },
    grant: (over) => ({ id: "gr_00000000000000a1", records: ["rec_00000000000000a1"], scope: "agent", reveal: false,
      subject: { kind: "agent", agent: "claude", pid: 600, startedAt: clock.wall - 3_000, label: "proj-a" }, project: null,
      createdAt: clock.wall, expiresAt: clock.wall + 3_600, maxUses: null, uses: 0, ...over }),
    close: () => { stopped = true; seal = "silent"; server.close(); secrets.close(); rmSync(root, { recursive: true, force: true }); },
  };
  return lab;
}
