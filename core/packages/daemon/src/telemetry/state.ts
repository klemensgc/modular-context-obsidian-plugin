/** Pliki telemetrii na dysku: plik stanu, plik blokady, identyfikator instalacji.
 *
 *  Katalog: `~/.modular-context/telemetry` (0700), przy `MC_DOCK_DIR` `<dir>/telemetry`. Pliki są niezaufane,
 *  bo pisać do nich może każdy proces użytkownika. Dlatego odczyt umie tylko ograniczać: `enabled: false`
 *  w pliku stanu i sam plik blokady zamykają bramkę, a `enabled: true` w pliku i brak pliku blokady
 *  niczego nie otwierają (otwiera wyłącznie ramka aplikacji).
 *
 *  Plik stanu i identyfikator są czytane wyłącznie przez `readRegularFile` (safe-io.ts): bez podążania za
 *  dowiązaniem, bez czekania na potok nazwany i z limitem rozmiaru sprawdzanym przed odczytem. Zapis idzie przez
 *  świeży plik tymczasowy (`writeFileAtomic`). */
import { randomBytes, randomUUID } from "node:crypto";
import { chmodSync, lstatSync, mkdirSync, rmSync } from "node:fs";
import { join } from "node:path";
import { readRegularFile, writeFileAtomic } from "./safe-io";

export interface TelemetryFiles { dir: string; state: string; lock: string; installId: string }

export function telemetryFiles(input: { home: string; dockDir?: string | null }): TelemetryFiles {
  const dir = input.dockDir ? join(input.dockDir, "telemetry") : join(input.home, ".modular-context", "telemetry");
  return { dir, state: join(dir, "state.json"), lock: join(dir, "disabled"), installId: join(dir, "install-id") };
}

export function lockFilePresent(f: TelemetryFiles): boolean {
  // lstat, nie exists: dowiązanie pod tą nazwą (także wiszące) to też plik blokady.
  try { lstatSync(f.lock); return true; } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    return code !== "ENOENT" && code !== "ENOTDIR";
  }
}

export type NoticeSource = "installer" | "app";
/** `offId`: identyfikator wyłączenia zapisany przez `writeOff` (32 znaki szesnastkowe), inaczej null. Pozwala odróżnić
 *  wyłączenie, które człowiek widział przed gestem „włącz”, od nowego, zapisanego po nim. */
export interface FileState { off: boolean; noticeShown: NoticeSource | null; noticeVersion: number | null; offId: string | null; bad: boolean }

const OFF_ID = /^[0-9a-f]{32}$/;

/** Nowy losowy identyfikator wyłączenia. */
export function newOffId(): string { return randomBytes(16).toString("hex"); }

/** Identyfikator wyłączenia z napisu albo null (zły kształt). */
export function parseOffId(v: unknown): string | null { return typeof v === "string" && OFF_ID.test(v) ? v : null; }

/** Największy plik stanu i identyfikatora, jaki jest wczytywany; większy = zły kształt. */
export const STATE_FILE_MAX_BYTES = 4096;

/** Czy pod ścieżką w ogóle coś jest (bez podążania za dowiązaniem i bez otwierania). */
function present(path: string): boolean {
  try { lstatSync(path); return true; } catch (e) { return (e as NodeJS.ErrnoException)?.code !== "ENOENT"; }
}

/** Odczyt pliku stanu. Brak pliku = brak ograniczenia. Zły kształt, dowiązanie, potok, katalog albo plik większy niż
 *  `STATE_FILE_MAX_BYTES` = brak ograniczenia i `bad: true` (plik nie umie niczego włączyć, więc błędny plik też nie). */
export function readFileState(f: TelemetryFiles): FileState {
  const raw = readRegularFile(f.state, STATE_FILE_MAX_BYTES);
  if (raw === null) return { off: false, noticeShown: null, noticeVersion: null, offId: null, bad: present(f.state) };
  let o: unknown;
  try { o = JSON.parse(raw); } catch { return { off: false, noticeShown: null, noticeVersion: null, offId: null, bad: true }; }
  if (!o || typeof o !== "object" || Array.isArray(o)) return { off: false, noticeShown: null, noticeVersion: null, offId: null, bad: true };
  const r = o as Record<string, unknown>;
  const noticeShown = r.noticeShown === "installer" || r.noticeShown === "app" ? r.noticeShown : null;
  const noticeVersion = typeof r.noticeVersion === "number" && Number.isSafeInteger(r.noticeVersion) && r.noticeVersion >= 0 ? r.noticeVersion : null;
  const off = r.enabled === false;
  return { off, noticeShown, noticeVersion, offId: off ? parseOffId(r.offId) : null, bad: typeof r.enabled !== "boolean" && r.enabled !== undefined };
}

function ensureDir(f: TelemetryFiles): void {
  mkdirSync(f.dir, { recursive: true, mode: 0o700 });
  chmodSync(f.dir, 0o700);
}

/** Zapis „wyłączone” w pliku stanu (zachowuje informację o pokazaniu) z identyfikatorem tego wyłączenia. Jedyny zapis
 *  stanu, jaki zna usługa. Zwraca zapisany identyfikator; błąd zapisu rzuca. */
export function writeOff(f: TelemetryFiles, offId: string = newOffId()): string {
  ensureDir(f);
  const cur = readFileState(f);
  const next: Record<string, unknown> = { enabled: false, offId };
  if (cur.noticeShown) next.noticeShown = cur.noticeShown;
  if (cur.noticeVersion !== null) next.noticeVersion = cur.noticeVersion;
  writeFileAtomic(f.state, JSON.stringify(next) + "\n");
  return offId;
}

/** Zdjęcie „wyłączone” z pliku stanu, ale tylko wpisu z tym identyfikatorem (informacja o pokazaniu zostaje). Inny
 *  wpis, brak wpisu albo plik, którego nie da się odczytać, zostają bez zmian. false = błąd zapisu. */
export function clearOff(f: TelemetryFiles, offId: string): boolean {
  const cur = readFileState(f);
  if (!cur.off || cur.offId !== offId) return true;
  const next: Record<string, unknown> = {};
  if (cur.noticeShown) next.noticeShown = cur.noticeShown;
  if (cur.noticeVersion !== null) next.noticeVersion = cur.noticeVersion;
  try { writeFileAtomic(f.state, JSON.stringify(next) + "\n"); return true; } catch { return false; }
}

const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

/** Istniejący identyfikator instalacji albo null (zły kształt, dowiązanie, potok, plik za duży = null). Odczyt nigdy
 *  niczego nie tworzy. */
export function readInstallId(f: TelemetryFiles): string | null {
  const v = readRegularFile(f.installId, STATE_FILE_MAX_BYTES)?.trim() ?? null;
  return v !== null && UUID_V4.test(v) ? v : null;
}

/** Identyfikator do wysyłki. Tworzy go tylko przy `allowed` (bramka otwarta, czyli informacja pokazana
 *  i stan włączony); inaczej zwraca istniejący albo null. Losowy UUID v4 bez związku ze sprzętem i kontem. */
export function ensureInstallId(f: TelemetryFiles, allowed: boolean): string | null {
  const cur = readInstallId(f);
  if (cur || !allowed) return cur;
  ensureDir(f);
  const id = randomUUID();
  writeFileAtomic(f.installId, id + "\n");
  return id;
}

/** Reset: nowy identyfikator przy `allowed`, przy zamkniętej bramce samo usunięcie starego. */
export function resetInstallId(f: TelemetryFiles, allowed: boolean): string | null {
  rmSync(f.installId, { force: true });
  return ensureInstallId(f, allowed);
}
