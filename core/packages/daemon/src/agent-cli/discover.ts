// Odnajdywanie usługi przez polecenie `modularos`, tak jak `dockd config` (src/config-cli.ts, detectDaemon):
// katalog z MC_DOCK_DIR albo ~/.modular-context/dock, plik dockd.lock (pid, port, instanceId), potem
// `GET /api/health` z limitem 1,5 s i porównanie `instanceId`. Bez locka i przy martwym pid nie ma żadnego
// żądania. Polecenie niczego nie uruchamia: ani usługi, ani `ps` (pid sprawdza samo `kill 0`), więc żywy lock
// bez zgodnej odpowiedzi to „starting”, a odpowiedź z innym `instanceId` to cudza usługa („foreign”).
import { readFile } from "node:fs/promises";
import { DOCK_PORT_DEFAULT, resolveDockPaths } from "../paths";
import { send, ServiceDown } from "./client";

/** Limit sondy `/api/health` (jak `dockd status` i `dockd config`). */
export const HEALTH_TIMEOUT_MS = 1500;

export type Discovery =
  | { state: "up"; port: number }
  | { state: "down" }
  | { state: "starting" }
  | { state: "foreign" }
  /** Żywy lock, a połączenie odcięła piaskownica Codexa. */
  | { state: "sandboxed" };

interface Lock { pid: number; port: number; instanceId: string }

async function readLock(path: string): Promise<Lock | null> {
  try {
    const raw = JSON.parse(await readFile(path, "utf8"));
    if (!raw || typeof raw !== "object" || !Number.isInteger(raw.pid)) return null;
    return { pid: raw.pid, port: Number(raw.port) || 0, instanceId: String(raw.instanceId ?? "") };
  } catch { return null; }
}

function pidAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 1) return false;
  try { process.kill(pid, 0); return true; }
  catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
}

/** Powłoka w piaskownicy Codexa (zmienne, które Codex ustawia poleceniom w piaskownicy). */
export function inCodexSandbox(env: NodeJS.ProcessEnv): boolean {
  return !!(env.CODEX_SANDBOX || env.CODEX_SANDBOX_NETWORK_DISABLED);
}

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

export async function discover(env: NodeJS.ProcessEnv, opts: { home?: string; healthTimeoutMs?: number } = {}): Promise<Discovery> {
  let lockPath: string;
  let fallbackPort = DOCK_PORT_DEFAULT;
  try {
    const paths = resolveDockPaths({ env, home: opts.home });
    lockPath = paths.lock;
    fallbackPort = paths.port;
  } catch { return { state: "down" }; }
  const lock = await readLock(lockPath);
  if (!lock || !pidAlive(lock.pid)) return { state: "down" };
  const port = Number.isInteger(lock.port) && lock.port >= 1 && lock.port <= 65535 ? lock.port : fallbackPort;
  try {
    const h = await send(port, "GET", "/api/health", undefined, opts.healthTimeoutMs ?? HEALTH_TIMEOUT_MS);
    const d = h.body.daemon;
    if (h.status === 200 && h.body.mode === "daemon" && isObj(d)) {
      return d.instanceId === lock.instanceId && lock.instanceId !== "" ? { state: "up", port } : { state: "foreign" };
    }
    return { state: "starting" };
  } catch (e) {
    const code = e instanceof ServiceDown ? e.code : "";
    if (code !== "timeout" && inCodexSandbox(env)) return { state: "sandboxed" };
    return { state: "starting" };
  }
}
