/** Lock jednej instancji dockd: <dir>/dockd.lock z {pid, startedAt, instanceId, port, version}.
 *  Żywy inny dockd → odmowa (wołający kończy się exit 0, launchd nie restartuje). Martwy lock
 *  (pid nie żyje albo to już nie ten dockd) → przejęcie. Wszystko asynchroniczne.
 *
 *  Przejęcie jest atomowe względem innych kandydatów: martwy lock usuwa tylko posiadacz
 *  <lock>.takeover (open "wx"), i to dopiero po ponownym odczycie, że plik to WCIĄŻ ten sam martwy
 *  holder (porównanie bajt w bajt). Spóźniony kandydat widzi wtedy już nowy, żywy lock → busy.
 *  Osierocony plik przejęcia (kandydat padł w trakcie — okno rzędu milisekund) uznajemy za martwy
 *  po TAKEOVER_STALE_MS i usuwamy przez rename + porównanie i-węzła, żeby nie skasować świeżego.
 *  Słabość szczątkowa: dwa kandydaty sprzątające TEN SAM osierocony plik przejęcia równolegle
 *  z trzecim, który właśnie przejmuje — wymaga awarii kandydata w oknie ms i trzech procesów
 *  naraz; opisane w README. */
import { execFile } from "node:child_process";
import { randomBytes } from "node:crypto";
import { link, open, readFile, rename, stat, unlink } from "node:fs/promises";

export interface LockInfo { pid: number; startedAt: number; instanceId: string; port: number; version: string }

export type AcquireResult =
  | { ok: true; info: LockInfo }
  | { ok: false; reason: "busy"; holder: LockInfo | null };

export interface LockDeps {
  /** Czy pid żyje (kill 0 / EPERM). */
  isAlive?: (pid: number) => boolean;
  /** Czy proces pid to dockd, który założył lock o tym startedAt (async `ps`). */
  isDockd?: (pid: number, startedAt: number) => Promise<boolean>;
  /** Pauza między próbami, gdy przejmuje ktoś inny (testy). */
  sleep?: (ms: number) => Promise<void>;
  /** Tylko testy: wołane między zapisem treści a opublikowaniem pliku (okno wyścigu). */
  beforePublish?: (path: string) => Promise<void>;
}

/** Plik przejęcia starszy niż to = osierocony (żywy kandydat trzyma go milisekundy). */
export const TAKEOVER_STALE_MS = 10_000;
/** Tolerancja porównania startu procesu (ps etime, rozdzielczość 1 s) z lock.startedAt. */
const START_SLACK_MS = 2_000;

export function pidAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 1) return false;
  try { process.kill(pid, 0); return true; }
  catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
}

/** `ps -o etime=` ([[dd-]hh:]mm:ss) → ms; null przy złym formacie. */
export function parseEtime(s: string): number | null {
  const m = /^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$/.exec(s.trim());
  if (!m) return null;
  const [, d, h, min, sec] = m;
  return (((Number(d ?? 0) * 24 + Number(h ?? 0)) * 60 + Number(min)) * 60 + Number(sec)) * 1000;
}

/** Linia `ps -o etime=,args=` → czy to dockd, który założył lock o startedAt. Wymaga argv
 *  „…dockd.cjs run" (nie `tail -f dockd.log`, nie `dockd.cjs status`) i startu procesu nie
 *  później niż lock.startedAt (+ tolerancja): pid z recyklingu zaczął żyć PO zapisie locka.
 *  startedAt ≤ 0 (lock bez czasu) = bez porównania czasu. */
export function isDockdPsLine(line: string, startedAt: number, now: number): boolean {
  const m = /^\s*(\S+)\s+(.*)$/.exec(line.trim());
  if (!m) return false;
  if (!/(?:^|[\s/])dockd\.cjs\s+run(?:\s|$)/.test(m[2])) return false;
  if (!(startedAt > 0)) return true;
  const elapsed = parseEtime(m[1]);
  if (elapsed === null) return false;
  return now - elapsed <= startedAt + START_SLACK_MS;
}

export function psIsDockd(pid: number, startedAt = 0): Promise<boolean> {
  return new Promise((resolve) => {
    execFile("ps", ["-o", "etime=,args=", "-p", String(pid)], { timeout: 3000, encoding: "utf8" }, (err, stdout) => {
      resolve(!err && isDockdPsLine(String(stdout).split("\n")[0] ?? "", startedAt, Date.now()));
    });
  });
}

function parseLock(text: string | null): LockInfo | null {
  if (text === null) return null;
  try {
    const raw = JSON.parse(text);
    if (!raw || typeof raw !== "object" || !Number.isInteger(raw.pid)) return null;
    return {
      pid: raw.pid, startedAt: Number(raw.startedAt) || 0, instanceId: String(raw.instanceId ?? ""),
      port: Number(raw.port) || 0, version: String(raw.version ?? ""),
    };
  } catch { return null; }
}

async function readRaw(path: string): Promise<string | null> {
  try { return await readFile(path, "utf8"); } catch { return null; }
}

export async function readLock(path: string): Promise<LockInfo | null> {
  return parseLock(await readRaw(path));
}

async function holderLive(holder: LockInfo | null, deps: LockDeps): Promise<boolean> {
  return !!holder && holder.pid !== process.pid && (deps.isAlive ?? pidAlive)(holder.pid)
    && await (deps.isDockd ?? psIsDockd)(holder.pid, holder.startedAt);
}

/** Lock należy do żywego dockd? (plugin: osłona przed embedded + demon naraz). */
export async function liveDockdLock(path: string, deps: LockDeps = {}): Promise<LockInfo | null> {
  const info = await readLock(path);
  if (!info) return null;
  if (!(deps.isAlive ?? pidAlive)(info.pid)) return null;
  return (await (deps.isDockd ?? psIsDockd)(info.pid, info.startedAt)) ? info : null;
}

/** Atomowe założenie pliku z treścią: zapis do pliku tymczasowego i `link` pod docelową nazwę
 *  (EEXIST = zajęte). Dawniej `open(path, "wx")` + `writeFile` zostawiało okno, w którym plik
 *  locka istniał PUSTY: kandydat czytający go w tym oknie brał go za uszkodzony (martwy) lock,
 *  przejmował i obaj wychodzili z ok:true (flake lock.multiproc.test pod obciążeniem). Teraz
 *  plik locka jest widoczny wyłącznie z pełną treścią. */
async function create(path: string, body: string, deps: LockDeps = {}): Promise<boolean> {
  const tmp = `${path}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`;
  const fh = await open(tmp, "wx", 0o600);
  try { await fh.writeFile(body); }
  finally { await fh.close(); }
  try {
    if (deps.beforePublish) await deps.beforePublish(path);
    await link(tmp, path);
    return true;
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "EEXIST") return false;
    throw e;
  } finally {
    await unlink(tmp).catch(() => undefined);
  }
}

/** Osierocony plik przejęcia: rename na unikalną nazwę i sprawdzenie, że to ten sam i-węzeł,
 *  który oceniliśmy jako stary. Gdy w międzyczasie ktoś założył świeży — oddajemy go (link
 *  z powrotem, tylko jeśli miejsce wolne). */
async function clearStaleTakeover(tk: string, tag: string): Promise<void> {
  let st;
  try { st = await stat(tk); } catch { return; }
  if (Date.now() - st.mtimeMs < TAKEOVER_STALE_MS) return;
  const moved = `${tk}.${tag}.stale`;
  try { await rename(tk, moved); } catch { return; }
  try {
    const now = await stat(moved);
    if (now.ino !== st.ino) await link(moved, tk).catch(() => undefined);
  } finally { await unlink(moved).catch(() => undefined); }
}

export async function acquireLock(path: string, info: LockInfo, deps: LockDeps = {}): Promise<AcquireResult> {
  const body = JSON.stringify(info);
  const tk = `${path}.takeover`;
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  for (let attempt = 0; attempt < 6; attempt++) {
    if (await create(path, body, deps)) return { ok: true, info };
    const seen = await readRaw(path);
    if (seen === null) continue; // zniknął między wx a odczytem — następna próba wx
    const holder = parseLock(seen);
    if (await holderLive(holder, deps)) return { ok: false, reason: "busy", holder };
    // Martwy albo uszkodzony lock: przejęcie tylko pod plikiem przejęcia.
    await clearStaleTakeover(tk, info.instanceId);
    if (!(await create(tk, body))) { await sleep(50 + attempt * 50); continue; }
    try {
      // Pod plikiem przejęcia nikt inny nie usuwa locka: jeśli to wciąż ten sam martwy plik — nasz.
      if (await readRaw(path) !== seen) continue;
      await unlink(path).catch(() => undefined);
      if (await create(path, body, deps)) return { ok: true, info };
    } finally {
      await unlink(tk).catch(() => undefined);
    }
  }
  return { ok: false, reason: "busy", holder: await readLock(path) };
}

/** Usuwa lock tylko, gdy wciąż należy do tej instancji. */
export async function releaseLock(path: string, instanceId: string): Promise<boolean> {
  const cur = await readLock(path);
  if (!cur || cur.instanceId !== instanceId) return false;
  await unlink(path).catch(() => undefined);
  return true;
}
