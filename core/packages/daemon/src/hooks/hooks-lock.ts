/** Blokada zapisów `dockd hooks install|uninstall`: `<dir>/hooks.lock` (spec D5 v2 D5-16, §2.7, K0-15).
 *
 *  Po co: start aplikacji, przycisk „Napraw” i druga kopia aplikacji mogą zapisywać hooki jednocześnie, a dwa
 *  równoległe zapisy gubią rekord `install-state.json` (instalator Pythona blokady nie ma). Blokada chroni
 *  wyłącznie przed NASZYMI pisarzami; przed Claude Code chronią dwa odczyty w `commitPlan` i `--expect`.
 *
 *  Protokół:
 *    - utworzenie `open(<dir>/hooks.lock, "wx", 0o600)` z treścią `{"pid":…,"startedAt":…}` + `\n`;
 *    - `EEXIST` → odczyt właściciela: martwy pid (`pidAlive` z `lock.ts`) → przejęcie (ponowny odczyt, ten sam
 *      tekst → `unlink`, nowa próba); żywy → ponawianie co 100 ms, po 2 s `HooksLockedError` (exit 1,
 *      `error.kind: "locked"`);
 *    - plik bez czytelnej treści (właściciel padł między `open` a `write`, ręcznie utworzony, dowiązanie) jest
 *      traktowany jak żywy, dopóki nie jest starszy niż `STALE_UNKNOWN_MS` (wtedy przejęcie jak przy martwym pid);
 *    - zwolnienie w `finally`: usuwa plik tylko wtedy, gdy nadal ma dokładnie naszą treść.
 *  `status` i `--dry-run` blokady nie biorą. Katalog `<dir>` tworzy wołający (`ensureDir`, O-13).
 *
 *  Słabość szczątkowa (jak w `lock.ts`): dwóch kandydatów, którzy w tej samej chwili zobaczą ten sam MARTWY
 *  plik, może — w oknie między drugim odczytem a `unlink` — usunąć świeżą blokadę trzeciego. Wymaga awarii
 *  poprzedniego pisarza i trzech pisarzy naraz w oknie mikrosekund; w zamian brak plików pomocniczych.
 *  Wszystko asynchronicznie (bez `*Sync`). */
import { lstat, open, readFile, unlink } from "node:fs/promises";
import { pidAlive } from "../lock";

/** Łączny czas oczekiwania na żywą blokadę (D5-16). */
export const HOOKS_LOCK_TIMEOUT_MS = 2000;
/** Odstęp między próbami (D5-16). */
export const HOOKS_LOCK_RETRY_MS = 100;
/** Plik blokady bez czytelnej treści starszy niż to = osierocony. */
export const STALE_UNKNOWN_MS = 10_000;
/** Bezpiecznik pętli przejęć (plik, który ciągle wraca jako martwy). */
const MAX_TAKEOVERS = 16;

export interface HooksLockHolder {
  readonly pid: number;
  readonly startedAt: number;
}

/** Blokada zajęta przez żywego pisarza dłużej niż `timeoutMs` (exit 1, `error.kind: "locked"`). */
export class HooksLockedError extends Error {
  readonly kind = "locked" as const;
  readonly path: string;
  readonly holder: HooksLockHolder | null;
  constructor(path: string, holder: HooksLockHolder | null) {
    super(`hooki zapisuje teraz inny proces${holder ? ` (pid ${holder.pid})` : ""} — spróbuj ponownie za chwilę: ${path}`);
    this.name = "HooksLockedError";
    this.path = path;
    this.holder = holder;
  }
}

export interface HooksLockDeps {
  /** Zegar (ms). */
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
  /** Czy pid żyje (domyślnie `pidAlive` z `lock.ts`: `kill 0` / `EPERM`). */
  isAlive?: (pid: number) => boolean;
  /** pid zapisywany w blokadzie (domyślnie `process.pid`). */
  pid?: number;
  timeoutMs?: number;
  retryMs?: number;
  staleUnknownMs?: number;
}

const sleepMs = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
const errCode = (e: unknown): string | undefined => (e as NodeJS.ErrnoException | null)?.code;

/** Treść pliku blokady → właściciel; `null` = nieczytelna (pusta, ucięta, cudza). */
export function parseHooksLock(text: string): HooksLockHolder | null {
  try {
    const raw: unknown = JSON.parse(text);
    if (typeof raw !== "object" || raw === null || Array.isArray(raw)) return null;
    const { pid, startedAt } = raw as { pid?: unknown; startedAt?: unknown };
    if (typeof pid !== "number" || !Number.isInteger(pid) || pid <= 0) return null;
    return { pid, startedAt: typeof startedAt === "number" && Number.isFinite(startedAt) ? startedAt : 0 };
  } catch {
    return null;
  }
}

interface Seen { text: string; holder: HooksLockHolder | null; mtimeMs: number }

/** Stan istniejącego pliku blokady; `null`, gdy zniknął w międzyczasie. Dowiązanie i nie-plik = nieczytelny. */
async function inspect(path: string): Promise<Seen | null> {
  let st;
  try { st = await lstat(path); } catch (e) { if (errCode(e) === "ENOENT") return null; throw e; }
  if (!st.isFile()) return { text: "", holder: null, mtimeMs: st.mtimeMs };
  let text: string;
  try { text = await readFile(path, "utf8"); } catch (e) { if (errCode(e) === "ENOENT") return null; throw e; }
  return { text, holder: parseHooksLock(text), mtimeMs: st.mtimeMs };
}

async function readTextOrNull(path: string): Promise<string | null> {
  try {
    const st = await lstat(path);
    return st.isFile() ? await readFile(path, "utf8") : "";
  } catch (e) {
    if (errCode(e) === "ENOENT") return null;
    throw e;
  }
}

/** Próba utworzenia blokady; `false` = plik już jest (`EEXIST`). Błąd zapisu treści → plik usunięty, wyjątek dalej. */
async function tryCreate(path: string, content: string): Promise<boolean> {
  let fh;
  try {
    fh = await open(path, "wx", 0o600);
  } catch (e) {
    if (errCode(e) === "EEXIST") return false;
    throw e;
  }
  try {
    await fh.writeFile(content, "utf8");
    await fh.sync();
  } catch (e) {
    await fh.close().catch(() => undefined);
    await unlink(path).catch(() => undefined);
    throw e;
  }
  await fh.close();
  return true;
}

/** Bierze `<dir>/hooks.lock`, wykonuje `fn`, zwalnia blokadę (także przy wyjątku `fn`). */
export async function withHooksLock<T>(path: string, fn: () => Promise<T>, deps: HooksLockDeps = {}): Promise<T> {
  const now = deps.now ?? Date.now;
  const sleep = deps.sleep ?? sleepMs;
  const isAlive = deps.isAlive ?? pidAlive;
  const timeoutMs = deps.timeoutMs ?? HOOKS_LOCK_TIMEOUT_MS;
  const retryMs = deps.retryMs ?? HOOKS_LOCK_RETRY_MS;
  const staleUnknownMs = deps.staleUnknownMs ?? STALE_UNKNOWN_MS;
  const content = `${JSON.stringify({ pid: deps.pid ?? process.pid, startedAt: now() })}\n`;
  const deadline = now() + timeoutMs;
  let takeovers = 0;
  for (;;) {
    if (await tryCreate(path, content)) break;
    const seen = await inspect(path);
    if (seen === null) {
      // Zwolniona między `open` a odczytem — od razu nowa próba (z bezpiecznikiem).
      if (takeovers++ < MAX_TAKEOVERS) continue;
    } else {
      const dead = seen.holder !== null ? !isAlive(seen.holder.pid) : now() - seen.mtimeMs > staleUnknownMs;
      if (dead && takeovers++ < MAX_TAKEOVERS) {
        // Przejęcie tylko tego samego martwego pliku (ponowny odczyt tuż przed `unlink`).
        if ((await readTextOrNull(path)) === seen.text) await unlink(path).catch((e) => { if (errCode(e) !== "ENOENT") throw e; });
        continue;
      }
    }
    if (now() >= deadline) throw new HooksLockedError(path, seen?.holder ?? null);
    await sleep(retryMs);
  }
  try {
    return await fn();
  } finally {
    // Usuwamy wyłącznie własny plik (ten sam pid i startedAt); cudzy — zostaje.
    if ((await readTextOrNull(path).catch(() => null)) === content) await unlink(path).catch(() => undefined);
  }
}
