/** Zrzuty ekranu dla zadań `POST /api/tasks` (spec D1 v2 §4.2–4.4; K0-21, K0-21a).
 *
 *  moduleONE.app zapisuje PNG do `<dir>/captures/<name>.png` (zapis atomowy przez plik `.tmp` → rename,
 *  katalog 0700, plik 0600) i przekazuje demonowi wyłącznie `name` — bez rozszerzenia, zgodne
 *  z CAPTURE_NAME_RE (K0-21a). Ścieżkę składa demon (D1-10). Kolejność sprawdzeń (pierwszy błąd wygrywa,
 *  `reason` trafia do `400 bad-shot`, nigdy ścieżka): nazwa → plik istnieje → zwykły plik (lstat, bez
 *  dowiązań) → realpath w katalogu zrzutów → rozmiar ≤ CAPTURE_MAX_BYTES → wiek ≤ CAPTURE_MAX_AGE_MS →
 *  sygnatura PNG. Plik jest otwierany z O_NOFOLLOW i porównywany (dev/ino) z wynikiem lstat, więc
 *  `readShot` oddaje bajty dokładnie tego pliku, który przeszedł sprawdzenie.
 *
 *  `sweepCaptures` sprząta katalog (start demona i co CAPTURE_SWEEP_INTERVAL_MS; timer należy do
 *  DockCore): pliki starsze niż 24 h, poza zrzutami zadań w toku; twardy limit 50 plików / 200 MiB
 *  (najstarsze pierwsze); podkatalogi `captures/<taskId>/` zakończonych zadań. Rusza wyłącznie własne
 *  nazwy (zrzut, jego plik `.tmp`, katalog zadania); cudze pliki zostają.
 *
 *  Tylko asynchroniczne fs. Logi niosą liczby i klasy błędów, nigdy nazw ani treści plików. */
import { constants as fsConstants } from "node:fs";
import { lstat, open, readdir, realpath as fsRealpath, rm, unlink, type FileHandle } from "node:fs/promises";
import { dirname, join } from "node:path";
import { CAPTURE_NAME_RE, TASK_ID_RE } from "@mc/shared/src/dock/text-rules";
import { errorClass, type LogFields } from "../logger";

/** Rozszerzenie pliku zrzutu; `name` go nie zawiera (K0-21a). */
export const CAPTURE_EXT = ".png";
/** `media_type` bloku `image` w pierwszej wiadomości stdin zadania (spec D1 v2 §4.3 pkt 4). */
export const CAPTURE_MEDIA_TYPE = "image/png";
/** 3,5 MiB (K0-21: PNG ≤3,5 MB). Base64 (×4/3) ≈ 4,67 MiB mieści się w limicie 5 MB na obraz API;
 *  demon przyjmuje MiB, więc host liczący 3,5 MB dziesiętnie jest zawsze po bezpiecznej stronie. */
export const CAPTURE_MAX_BYTES = 3.5 * 1024 * 1024;
/** Zrzut starszy niż 15 min nie trafia do zadania (`stale`). */
export const CAPTURE_MAX_AGE_MS = 15 * 60_000;
/** Retencja pliku w `captures/` (K0-21: 24 h). */
export const CAPTURE_RETENTION_MS = 24 * 3_600_000;
/** Okres sprzątania (spec D1 v2 §4.4: przy starcie i co godzinę). */
export const CAPTURE_SWEEP_INTERVAL_MS = 3_600_000;
/** Twardy limit liczby plików po sprzątaniu wiekowym. */
export const CAPTURE_SWEEP_MAX_FILES = 50;
/** Twardy limit łącznego rozmiaru plików po sprzątaniu wiekowym (200 MiB). */
export const CAPTURE_SWEEP_MAX_BYTES = 200 * 1024 * 1024;
/** Podkatalog zadania młodszy niż to okno zostaje mimo braku zadania w toku (wyścig z jego startem). */
export const CAPTURE_TASK_DIR_GRACE_MS = 15 * 60_000;

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
/** Plik tymczasowy zapisu atomowego hosta: `.<name>.tmp` albo `.<name>.png.tmp`. */
const CAPTURE_TMP_RE = new RegExp(`^\\.(${CAPTURE_NAME_RE.source.slice(1, -1)})(?:\\.png)?\\.tmp$`);
/** O_NONBLOCK: podmieniona na FIFO ścieżka nie zawiesi open(). */
const OPEN_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);

/** Powód odrzucenia zrzutu w `400 {error:"bad-shot", reason}` (spec D1 v2 §4.3 pkt 3, §7.4). */
export type ShotRejectReason = "name" | "missing" | "not-file" | "outside" | "too-big" | "stale" | "format";
export const SHOT_REJECT_REASONS: readonly ShotRejectReason[] = ["name", "missing", "not-file", "outside", "too-big", "stale", "format"];

export interface ShotInfo {
  /** Nazwa bez rozszerzenia (CAPTURE_NAME_RE). */
  name: string;
  /** `<dir>/<name>.png` — tylko do użytku wewnętrznego (kopia w trybie `path`), nigdy w odpowiedzi HTTP ani w logu. */
  path: string;
  bytes: number;
  mtimeMs: number;
}

export type ShotCheck = { ok: true; shot: ShotInfo } | { ok: false; reason: ShotRejectReason };
export type ShotRead =
  | { ok: true; shot: ShotInfo; mediaType: typeof CAPTURE_MEDIA_TYPE; /** base64 */ data: string }
  | { ok: false; reason: ShotRejectReason };

export interface CaptureOptions {
  /** Katalog zrzutów (`paths.captures`). */
  dir: string;
  now?: () => number;
  /** Tylko testy: podmiana realpath (symulacja wyścigu między lstat a realpath). */
  realpath?: (path: string) => Promise<string>;
}

/** `<dir>/<name>.png` dla poprawnej nazwy; `null`, gdy nazwa nie pasuje do CAPTURE_NAME_RE. */
export function captureFile(dir: string, name: unknown): string | null {
  return typeof name === "string" && CAPTURE_NAME_RE.test(name) ? join(dir, name + CAPTURE_EXT) : null;
}

/** Sprawdza zrzut wskazany nazwą z `shot:{name}` bez czytania całości (tylko sygnatura). Nie rzuca. */
export async function validateShot(name: unknown, opts: CaptureOptions): Promise<ShotCheck> {
  const r = await inspect(name, opts, false);
  return r.ok ? { ok: true, shot: r.shot } : r;
}

/** Sprawdza zrzut jak `validateShot` i oddaje jego bajty jako base64 do bloku `image`. Nie rzuca. */
export async function readShot(name: unknown, opts: CaptureOptions): Promise<ShotRead> {
  const r = await inspect(name, opts, true);
  return r.ok ? { ok: true, shot: r.shot, mediaType: CAPTURE_MEDIA_TYPE, data: r.data!.toString("base64") } : r;
}

type Inspected = { ok: true; shot: ShotInfo; data?: Buffer } | { ok: false; reason: ShotRejectReason };

function reject(reason: ShotRejectReason): { ok: false; reason: ShotRejectReason } {
  return { ok: false, reason };
}

function hasPngSignature(head: Buffer): boolean {
  return head.length >= PNG_SIGNATURE.length && head.subarray(0, PNG_SIGNATURE.length).equals(PNG_SIGNATURE);
}

async function inspect(name: unknown, opts: CaptureOptions, read: boolean): Promise<Inspected> {
  const file = captureFile(opts.dir, name);
  if (!file) return reject("name");
  let st;
  try {
    st = await lstat(file);
  } catch {
    return reject("missing");
  }
  if (!st.isFile()) return reject("not-file");
  const real = opts.realpath ?? fsRealpath;
  try {
    const [realDir, realFile] = await Promise.all([real(opts.dir), real(file)]);
    if (dirname(realFile) !== realDir) return reject("outside");
  } catch {
    return reject("missing");
  }
  if (st.size > CAPTURE_MAX_BYTES) return reject("too-big");
  if ((opts.now ?? Date.now)() - st.mtimeMs > CAPTURE_MAX_AGE_MS) return reject("stale");
  let fh: FileHandle;
  try {
    fh = await open(file, OPEN_FLAGS);
  } catch (e) {
    return reject(errorClass(e) === "ELOOP" ? "not-file" : "missing");
  }
  try {
    const fst = await fh.stat();
    // Podmiana pliku między lstat a open (inny i-węzeł albo już nie zwykły plik).
    if (!fst.isFile() || fst.dev !== st.dev || fst.ino !== st.ino) return reject("not-file");
    if (fst.size > CAPTURE_MAX_BYTES) return reject("too-big");
    const shot: ShotInfo = { name: name as string, path: file, bytes: fst.size, mtimeMs: fst.mtimeMs };
    if (!read) {
      const head = Buffer.alloc(PNG_SIGNATURE.length);
      const { bytesRead } = await fh.read(head, 0, head.length, 0);
      return hasPngSignature(head.subarray(0, bytesRead)) ? { ok: true, shot } : reject("format");
    }
    const data = await fh.readFile();
    if (data.length > CAPTURE_MAX_BYTES) return reject("too-big");
    if (!hasPngSignature(data)) return reject("format");
    return { ok: true, shot: { ...shot, bytes: data.length }, data };
  } catch {
    return reject("missing");
  } finally {
    await fh.close().catch(() => undefined);
  }
}

export interface SweepOptions {
  /** Katalog zrzutów (`paths.captures`). */
  dir: string;
  now?: () => number;
  /** Nazwy zrzutów (bez rozszerzenia) zadań `starting/running/waiting` — nigdy nie kasowane. */
  keepNames?: Iterable<string>;
  /** Identyfikatory zadań w toku — ich podkatalogi `captures/<taskId>/` zostają. */
  activeTaskIds?: Iterable<string>;
  retentionMs?: number;
  maxFiles?: number;
  maxBytes?: number;
  log?: (event: string, fields?: LogFields) => void;
}

export interface SweepResult {
  /** Usunięte pliki (zrzuty, dowiązania o nazwie zrzutu, pliki `.tmp`). */
  removed: number;
  /** Usunięte podkatalogi zadań. */
  dirsRemoved: number;
  /** Zrzuty, które zostały, i ich łączny rozmiar. */
  kept: number;
  keptBytes: number;
  errors: number;
}

interface SweepFile {
  name: string;
  path: string;
  size: number;
  mtimeMs: number;
  keep: boolean;
}

/** Sprząta `captures/` (spec D1 v2 §4.4). Brak katalogu = nic do zrobienia. Nie rzuca. */
export async function sweepCaptures(opts: SweepOptions): Promise<SweepResult> {
  const now = (opts.now ?? Date.now)();
  const retention = opts.retentionMs ?? CAPTURE_RETENTION_MS;
  const maxFiles = opts.maxFiles ?? CAPTURE_SWEEP_MAX_FILES;
  const maxBytes = opts.maxBytes ?? CAPTURE_SWEEP_MAX_BYTES;
  const keepNames = new Set(opts.keepNames ?? []);
  const activeTasks = new Set(opts.activeTaskIds ?? []);
  const result: SweepResult = { removed: 0, dirsRemoved: 0, kept: 0, keptBytes: 0, errors: 0 };
  const fail = (op: string, e: unknown) => {
    result.errors++;
    opts.log?.("captures.error", { op, code: errorClass(e) });
  };
  /** true, gdy pliku już nie ma (także, gdy zniknął sam w międzyczasie). */
  const drop = async (path: string): Promise<boolean> => {
    try {
      await unlink(path);
      return true;
    } catch (e) {
      if (errorClass(e) === "ENOENT") return true;
      fail("unlink", e);
      return false;
    }
  };

  let entries;
  try {
    entries = await readdir(opts.dir, { withFileTypes: true });
  } catch (e) {
    if (errorClass(e) !== "ENOENT") fail("readdir", e);
    return result;
  }

  const files: SweepFile[] = [];
  for (const entry of entries) {
    const path = join(opts.dir, entry.name);
    const shotName = entry.name.endsWith(CAPTURE_EXT) ? entry.name.slice(0, -CAPTURE_EXT.length) : null;
    const isShot = shotName !== null && CAPTURE_NAME_RE.test(shotName);
    const isTmp = CAPTURE_TMP_RE.test(entry.name);
    const isTaskDir = TASK_ID_RE.test(entry.name);
    if (!isShot && !isTmp && !isTaskDir) continue;
    let st;
    try {
      st = await lstat(path);
    } catch (e) {
      if (errorClass(e) !== "ENOENT") fail("lstat", e);
      continue;
    }
    const age = Math.abs(now - st.mtimeMs);
    if (isShot) {
      // Dowiązanie o nazwie zrzutu nigdy nie jest prawdziwym zrzutem (validateShot je odrzuca); unlink usuwa samo dowiązanie.
      if (st.isSymbolicLink()) { if (await drop(path)) result.removed++; continue; }
      if (st.isFile()) files.push({ name: shotName!, path, size: st.size, mtimeMs: st.mtimeMs, keep: keepNames.has(shotName!) });
    } else if (isTmp) {
      if ((st.isFile() || st.isSymbolicLink()) && age > retention && (await drop(path))) result.removed++;
    } else if (st.isDirectory() && !activeTasks.has(entry.name) && now - st.mtimeMs > CAPTURE_TASK_DIR_GRACE_MS) {
      try {
        await rm(path, { recursive: true, force: true });
        result.dirsRemoved++;
      } catch (e) {
        fail("rm", e);
      }
    }
  }

  // Retencja 24 h (także mtime absurdalnie w przyszłości), poza zrzutami zadań w toku.
  const left: SweepFile[] = [];
  for (const f of files) {
    if (!f.keep && Math.abs(now - f.mtimeMs) > retention) {
      if (await drop(f.path)) { result.removed++; continue; }
    }
    left.push(f);
  }
  // Twardy limit: najstarsze pierwsze, zrzuty zadań w toku liczą się do limitu, ale zostają.
  left.sort((a, b) => a.mtimeMs - b.mtimeMs || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  let count = left.length;
  let bytes = left.reduce((sum, f) => sum + f.size, 0);
  const gone = new Set<SweepFile>();
  for (const f of left) {
    if (count <= maxFiles && bytes <= maxBytes) break;
    if (f.keep) continue;
    if (await drop(f.path)) {
      gone.add(f);
      result.removed++;
      count--;
      bytes -= f.size;
    }
  }
  for (const f of left) if (!gone.has(f)) { result.kept++; result.keptBytes += f.size; }
  if (result.removed || result.dirsRemoved || result.errors) {
    opts.log?.("captures.sweep", { removed: result.removed, dirs: result.dirsRemoved, kept: result.kept, errors: result.errors });
  }
  return result;
}
