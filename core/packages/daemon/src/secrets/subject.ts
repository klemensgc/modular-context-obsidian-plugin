/** Sejf: podmiot żądania (kontrakt sejfu §5) z `PeerInfo` strażnika i tabeli procesów.
 *
 *  1. agent z procesem agenta w łańcuchu → najbliższy taki proces;
 *  2. człowiek (nie nadzorca) z terminalem → najstarszy przodek z tym samym terminalem;
 *  3. wszystko inne (agent tylko po środowisku, człowiek bez terminala, nieustalony, sam proces usługi) → null.
 *  Niepewność zawsze daje null (= 403 peer-unknown), nigdy szerszy dostęp. */
import { execFile } from "node:child_process";
import { realpath } from "node:fs/promises";
import { basename } from "node:path";
import { agentInProc, type PeerInfo } from "../core/peer-guard";
import type { ProcInfo } from "../proc-table";

export interface SubjectProcs {
  get(pid: number): ProcInfo | undefined;
  /** Chwila migawki tabeli procesów (ms epoki; 0 = brak). etime liczy się od NIEJ, nie od chwili prośby —
   *  inaczej szacunek startu „pływa” o wiek migawki (do ~2 s, więcej na obciążonej maszynie). */
  readonly updatedAt?: number;
}

/** Sekunda, od której odejmujemy etime: migawka tabeli, gdy znana i nie z przyszłości; inaczej `nowSec`. */
export function snapshotSec(procs: SubjectProcs, nowSec: number): number {
  const u = procs.updatedAt;
  if (typeof u !== "number" || !Number.isFinite(u) || u <= 0) return nowSec;
  const s = Math.round(u / 1000);
  return s > nowSec ? nowSec : s;
}

export interface Subject {
  kind: "agent" | "human";
  agent: "claude" | "codex" | null;
  pid: number;
  /** Sekundy epoki: teraz − etime (dokładność ~1 s). */
  startedAtEst: number;
  /** pid klienta i przodkowie z czasem startu (do dopasowania dzierżawy „agent”). */
  chain: { pid: number; startedAtEst: number | null }[];
  callerPid: number;
  cwd: string | null;
  label: string | null;
}

export function startedAt(p: ProcInfo | undefined, nowSec: number): number | null {
  return p && p.elapsedSec !== null && p.elapsedSec >= 0 ? nowSec - p.elapsedSec : null;
}

/** Czysta część: podmiot bez katalogu roboczego. */
export function subjectOf(peer: PeerInfo, procs: SubjectProcs, nowSec: number): Omit<Subject, "cwd" | "label"> | null {
  if (peer.kind === "unknown" || peer.self || peer.supervisor || peer.remote || !peer.pid || !peer.chain?.length) return null;
  nowSec = snapshotSec(procs, nowSec);
  const chainProcs = peer.chain.map((pid) => procs.get(pid));
  if (chainProcs.some((p) => !p)) return null;
  const ps = chainProcs as ProcInfo[];
  const chain = ps.map((p) => ({ pid: p.pid, startedAtEst: startedAt(p, nowSec) }));
  if (peer.kind === "agent") {
    const hit = ps.find((p) => agentInProc(p) !== null);
    if (!hit) return null;
    const st = startedAt(hit, nowSec);
    if (st === null) return null;
    return { kind: "agent", agent: agentInProc(hit), pid: hit.pid, startedAtEst: st, chain, callerPid: peer.pid };
  }
  // człowiek: wołający musi mieć terminal; podmiot = najstarszy przodek z tym samym terminalem (powłoka okna).
  const tty = ps[0].tty;
  if (!tty) return null;
  let oldest: ProcInfo | null = null;
  for (const p of ps) { if (p.tty === tty) oldest = p; else break; }
  if (!oldest) return null;
  const st = startedAt(oldest, nowSec);
  if (st === null) return null;
  return { kind: "human", agent: null, pid: oldest.pid, startedAtEst: st, chain, callerPid: peer.pid };
}

export type CwdReader = (pid: number) => Promise<string | null>;

/** `lsof -a -p <pid> -d cwd -Fn`, limit 1 s; błąd = null. */
export function defaultCwdOf(pid: number): Promise<string | null> {
  return new Promise((resolve) => {
    execFile("/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"], { timeout: 1000, killSignal: "SIGKILL", encoding: "utf8", maxBuffer: 64 * 1024 },
      (err, stdout) => {
        if (err) return resolve(null);
        const line = String(stdout).split("\n").find((l) => l.startsWith("n/"));
        resolve(line ? line.slice(1) : null);
      });
  });
}

/** Katalog roboczy pamiętany na pid + czas startu (realpath; błąd = null). */
export class CwdCache {
  private readonly cache = new Map<string, Promise<string | null>>();
  constructor(private readonly read: CwdReader = defaultCwdOf, private readonly max = 256) {}

  get(pid: number, startedAtEst: number): Promise<string | null> {
    const key = `${pid}:${startedAtEst}`;
    const hit = this.cache.get(key);
    if (hit) return hit;
    const p = this.read(pid).then(async (cwd) => (cwd && cwd.startsWith("/") ? await realpath(cwd).catch(() => null) : null)).catch(() => null);
    this.cache.set(key, p);
    while (this.cache.size > this.max) this.cache.delete(this.cache.keys().next().value!);
    return p;
  }

  clear(): void { this.cache.clear(); }
}

export async function resolveSubject(peer: PeerInfo, procs: SubjectProcs, nowSec: number, cwd: CwdCache): Promise<Subject | null> {
  const s = subjectOf(peer, procs, nowSec);
  if (!s) return null;
  const dir = await cwd.get(s.pid, s.startedAtEst);
  return { ...s, cwd: dir, label: dir ? basename(dir) || null : null };
}

/** `child` leży w `parent` (granica na separatorze; obie ścieżki już po realpath). */
export function within(child: string, parent: string): boolean {
  if (!child.startsWith("/") || !parent.startsWith("/")) return false;
  const p = parent.endsWith("/") ? parent.slice(0, -1) : parent;
  // Projekt „/” (albo pusty) obejmowałby każdy katalog — nigdy nie pasuje.
  if (!p) return false;
  return child === p || child.startsWith(`${p}/`);
}
