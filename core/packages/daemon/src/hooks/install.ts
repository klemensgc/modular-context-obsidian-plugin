/** Instalator hooków tablicy — warstwa I/O, port 1:1 z `hooks/install-dock-hooks.py` (IH; spec D5 v2 P5,
 *  §2.2, §2.4, §2.5, §2.7, §4.1–§4.3; K0-15, K0-15a, K0-01, K0-01b). Czysta logika planu jest w `plan.ts`,
 *  odczyt JSON w `json-read.ts`, diff w `diff.ts`, launcher w `launcher.ts`; tekst i JSON dla człowieka
 *  i aplikacji składa `render.ts` (WP1-C6) z `HooksReport`, który zwraca `runHooks`.
 *
 *  Przebieg `runHooks` (kolejność kroków i precedencja błędów jak IH `run`, IH:552-688; mapa U1 §2.6):
 *    0. Node bez `context.source` w reviverze → odmowa `node-too-old`. Zapis (bez `dryRun`): `ensureDir(<dir>)`
 *       (0700; O-13: także gdy plan skończy się odmową), potem blokada `<dir>/hooks.lock` (`hooks-lock.ts`) na
 *       CAŁY przebieg — plan liczony od nowa pod blokadą; podgląd blokady nie bierze i niczego nie tworzy;
 *    1. `install-state.json` (brak albo nieczytelny = pusty stan);
 *    2. plany: Claude; Codex przy `codex` (błędy idą dalej), przy instalacji bez `codex` — gdy plik Codexa ma już
 *       nasze wpisy (`codexHasOurs`, ta sama reguła co autodetekcja w `hooksStatus`; nieczytelny plik pominięty;
 *       plik, którego nie da się zapisać wiernie — w `try`, błąd → ostrzeżenie `codex-skipped`),
 *       przy odinstalowaniu bez `codex` — gdy plik Codexa
 *       istnieje — w `try` (błąd → ostrzeżenie `codex-skipped`, Codex pominięty); `only: "claude"` pomija Codexa
 *       całkowicie; `only: "codex"` (tylko odinstalowanie, Undo wiersza Codexa
 *       na ekranie Connect) pomija plik Claude i pozostałe pliki Claude — plan wyłącznie dla pliku Codexa;
 *    3. pozostałe znane pliki Claude (`settings.json`/`settings.local.json` obok pliku zapisu i
 *       `claudeLocalSettings`): uszkodzony JSON → kod 3 także przy odinstalowaniu; instalacja → odmowy
 *       `legacy-other-file`, `duplicate-set`, `legacy-would-stay` (w tej kolejności), odinstalowanie →
 *       ostrzeżenia `entries-elsewhere`;
 *    4. (nowe, O-5) odmowa `lossy-json`, gdy plik, który zostałby ZAPISANY, nie przechodzi wiernie przez JS;
 *    5. instalacja: launcher `<dir>/dock-hook.sh` (dowiązanie → odmowa; `new|unchanged|change` po bajtach
 *       z `launcherScript(node, shim)`), node i shim (`node-missing`, `shim-missing`, O-16);
 *    6. `expect` (K0-15a: suma Codex + Claude + launcher); zapis z `expect` ≠ bieżącego → `HooksRaceError`
 *       `changed-since-preview`, nic nie zapisano;
 *    7. instalacja: sonda serwera (`GET /api/health`, `GET /api/capabilities`, 2 × 0,5 s);
 *    8. podgląd → raport `preview`;
 *    9. odinstalowanie: `commitPlan` Codex → Claude, `rmdir` pustego katalogu utworzonego przez instalator,
 *       rekordy zdjęte, stan zapisany tylko po zmianie; launcher zostaje;
 *   10. instalacja: serwer `old` bez `forceOffline` → odmowa `old-server`; launcher (kopia przy `change`, zapis
 *       0600; bez zmiany → `chmod 0600`) → Codex → Claude (hooki nigdy nie wskazują brakującego launchera) →
 *       `install-state.json` (`mergeRecord`, zapis tylko po zmianie).
 *  Błędy: `HooksRefusal` (exit 2), `HooksStructureError` z `plan.ts` (exit 3: `bad-json` z kodem
 *  `syntax|utf8|bom`, `bad-structure`), `HooksRaceError` (exit 1: `race`, `changed-since-preview`),
 *  `HooksLockedError` z `hooks-lock.ts` (exit 1), błędy Node z polem `code` (exit 1; CLI pisze
 *  `BŁĄD: <code>: <ścieżka>`, nigdy stos ani treść pliku). Mapowanie na kody robi `cli.ts` (WP1-C6).
 *
 *  Odstępstwa od 1:1 (spec §4.3): O-2 (launcher zamiast kopii shima i `dock-hook.sha256`), O-3 (teksty
 *  podpowiedzi z `dockd hooks uninstall --only claude`), O-4 (`uszkodzony JSON w <p>: SyntaxError|utf8|BOM`),
 *  O-5 (`lossy-json`), O-6 (`expect`, `only`, blokada, raport), O-7 (diff poddrzewa `hooks`), O-9 (znacznik
 *  kopii: ms + 3 cyfry licznika; licznik liczony w obrębie jednego przebiegu, a kolizję nazwy rozstrzyga
 *  `open wx` z kolejnym numerem), O-13 (`<dir>` przed blokadą), O-16 (`node-missing`, `shim-missing`,
 *  `node-too-old`). Drobne, bez wpływu na pliki: sonda nie podąża za przekierowaniem 3xx (urllib by podążył)
 *  — taki serwer to `old`; zły nagłówek odpowiedzi HTTP to `none` (Python kończył się wyjątkiem).
 *
 *  Bez `*Sync` i bez spawnów (zapadka `sync-spawn.test.ts` obejmuje `src/` rekurencyjnie). */
import { randomBytes } from "node:crypto";
import { constants as fsConstants } from "node:fs";
import { access, chmod, lstat, mkdir, open, readFile, rename, rmdir, stat, unlink } from "node:fs/promises";
import { get as httpGet } from "node:http";
import { homedir } from "node:os";
import { basename, dirname } from "node:path";
import { hooksDiff } from "./diff";
import { withHooksLock, type HooksLockDeps } from "./hooks-lock";
import { JsonReadError, hasReviverSource, parseStrict } from "./json-read";
import { LAUNCHER_MODE, LAUNCHER_NAME, launcherScript, parseLauncher } from "./launcher";
import {
  EXPECT_RE, HooksStructureError, badJsonError, countLegacy, countOursCurrent, createdRecords, isObject, mergeRecord, planExpect, planFile,
  sameContent, serialize, sha256Hex, summarizePlan, type CreatedRecords, type InstallRecord, type JsonObject, type PlanChanges,
} from "./plan";
import { CODEX_APPROVE_EN, messages, type HooksLang } from "./messages";
import { shellQuote } from "./shell";
import HOOK_SHIM from "./shim-text";
import { CLAUDE_TABLE, CODEX_EVENTS, claudeGroups, codexGroups, type HookAgent, type HookSpec, type InstallGroup } from "./table";

// ── Błędy ─────────────────────────────────────────────────────────────────────────────────

/** Kody odmów (`error.code`, §2.4). `app-location` zgłasza `cli.ts` (tryb bundla, K0-02). */
export type HooksRefusalCode =
  | "symlink" | "legacy-other-file" | "duplicate-set" | "legacy-would-stay" | "old-server"
  | "node-missing" | "shim-missing" | "node-too-old" | "lossy-json" | "app-location";

/** Odmowa (IH `Refusal`, exit 2). `hint` = argv BEZ nazwy programu (D5-17; aplikacja dokleja node + dockd.cjs). */
export class HooksRefusal extends Error {
  readonly kind = "refusal" as const;
  readonly code: HooksRefusalCode;
  readonly path: string | null;
  readonly hint: string[] | null;
  constructor(code: HooksRefusalCode, message: string, extra: { path?: string | null; hint?: string[] | null } = {}) {
    super(message);
    this.name = "HooksRefusal";
    this.code = code;
    this.path = extra.path ?? null;
    this.hint = extra.hint ?? null;
  }
}

/** Wyścig zapisu (IH `RuntimeError` w `commit_plan`, exit 1) albo niezgodne `--expect` (`changed-since-preview`). */
export class HooksRaceError extends Error {
  readonly kind: "race" | "changed-since-preview";
  readonly path: string | null;
  constructor(kind: "race" | "changed-since-preview", message: string, path: string | null = null) {
    super(message);
    this.name = "HooksRaceError";
    this.kind = kind;
    this.path = path;
  }
}

export { HooksLockedError } from "./hooks-lock";
export { HooksStructureError };

// ── Typy wejścia i raportu ────────────────────────────────────────────────────────────────

export type HooksCommand = "install" | "uninstall";

export interface HooksOptions {
  command: HooksCommand;
  /** Podgląd: bez zapisu, bez blokady, bez tworzenia `<dir>`; `files[].diff` wypełnione. */
  dryRun?: boolean;
  /** Suma z podglądu (`expect`, 64 hex); przy zapisie niezgodność = `changed-since-preview`. */
  expect?: string | null;
  /** Tylko odinstalowanie: `"claude"` = wyłącznie plik `claudeSettings`;
   *  `"codex"` = wyłącznie plik Codexa. */
  only?: "claude" | "codex" | null;
  /** Język zdań wyniku (`summary`, ostrzeżenia, `statusText`, notatka serwera); domyślnie angielski (`messages.ts`). */
  lang?: HooksLang | null;
  /** Instalacja: także plik Codexa. Odinstalowanie: Codex planowany bez `try` (błąd pliku Codexa idzie dalej). */
  codex?: boolean;
  /** Instalacja mimo serwera bez tras `/hook/*` na porcie (IH `--force-offline`). */
  forceOffline?: boolean;
  claudeSettings: string;
  claudeLocalSettings: string;
  codexHooks: string;
  /** `<dir>` (IH `--client-dir`): launcher, blokada, `backups/`, `install-state.json`. */
  clientDir: string;
  port: number;
  /** Instalacja: absolutna ścieżka node w launcherze (`N`; wybiera ją wołający — `resolveHookNode`, D5-05). */
  node?: string | null;
  /** Instalacja: absolutna ścieżka shima w launcherze (`S` = `dock-hook.cjs` obok `dockd.cjs`). */
  shim?: string | null;
  /** `false`: brak node albo shima nie jest odmową (`launcher.nodeOk/shimOk = false`) — dla `hooks status`. */
  strictRuntime?: boolean;
  /** Katalog bieżący i domowy dla `absolutePath` (domyślnie `process.cwd()`, `$HOME`). */
  cwd?: string;
  home?: string;
  /** Środowisko dla ostrzeżenia `claude-config-dir` (czytane tylko `CLAUDE_CONFIG_DIR`; brak = nie sprawdzaj env). */
  env?: Readonly<Record<string, string | undefined>>;
  /** Tylko testy migracji: tabela Claude (np. sprzed S0 z `PreToolUse`); domyślnie `CLAUDE_TABLE`. */
  table?: ReadonlyArray<HookSpec>;
}

export type ServerState = "ok" | "none" | "old" | "stale" | "unknown";

/** Pole `claude` z `GET /api/health` (§9.3); CLI sam nie uruchamia `claude`. */
export interface ClaudeInfo { path: string | null; version: string | null; minOk: boolean | null }

export interface ServerProbe {
  state: ServerState;
  /** `hooks` z `/api/health` (liczniki, `shim`/`http` od WP1-C8); `null`, gdy brak obiektu. */
  hooks: JsonObject | null;
  claude: ClaudeInfo | null;
}

export interface HooksDeps {
  /** Zegar kopii zapasowych (ms od epoki; znacznik UTC w nazwie). */
  now?: () => number;
  /** Sonda serwera (domyślnie `probeServer(port)`). */
  probe?: (port: number) => Promise<ServerProbe>;
  /** Odczyt zmiennej z powłoki logowania, gdy nie ma jej w `opts.env` (D5-21; `loginShellVar`, WP1-C8). */
  loginVar?: (name: string) => Promise<string | null>;
  /** Parametry blokady (testy). */
  lock?: HooksLockDeps;
  /** Tekst shima wbudowany w bieżący `dockd.cjs` (domyślnie `mc:dock-hook-shim`) — `launcher.shimOk`. */
  bundledShim?: string | Uint8Array;
  /** Tylko testy: wołane w `commitPlan` między kopią zapasową a drugim odczytem (okno wyścigu). */
  beforeRecheck?: (path: string) => Promise<void>;
}

export type FileStatus = "new" | "change" | "unchanged" | "absent" | "delete";
export type LauncherStatus = "new" | "change" | "unchanged" | "absent";
export type HooksResult = "preview" | "installed" | "unchanged" | "uninstalled" | "nothing-to-remove";

export interface HooksFileReport {
  target: HookAgent;
  path: string;
  status: FileStatus;
  /** Tekst statusu jak w IH `FilePlan.status()` (tryb tekstowy). */
  statusText: string;
  /** Diff poddrzewa `hooks` tylko przy `dryRun` i statusie ≠ `unchanged`/`absent`; inaczej `null`. */
  diff: string | null;
  before: { exists: boolean; sha256: string | null; ours: number; legacy: number };
  after: { exists: boolean; sha256: string | null; ours: number };
  changes: PlanChanges;
  /** Plik zostanie przepisany w formacie JSON z wcięciem 2 (treść poza `hooks` bez zmian). */
  reformat: boolean;
}

export interface HooksLauncherReport {
  path: string;
  status: LauncherStatus;
  /** `nowy` | `zmieniony` | `aktualny` | `brak` (linia `launcher:` w trybie tekstowym). */
  statusText: string;
  /** `N` i `S` po poleceniu (odinstalowanie: z bieżącego launchera, `null`, gdy brak albo zmieniony ręcznie). */
  node: string | null;
  nodeOk: boolean;
  shim: string | null;
  shimOk: boolean;
  beforeSha256: string | null;
  afterSha256: string | null;
}

export interface HooksServerReport {
  state: ServerState;
  ok: boolean;
  url: string;
  /** Notatka IH (`serwer: …`). */
  note: string;
  hooks: JsonObject | null;
}

export interface HooksWarning { code: string; message: string }
export interface BackupRecord { path: string; source: string }

export interface HooksReport {
  command: HooksCommand;
  dryRun: boolean;
  result: HooksResult;
  /** Suma całego planu (Codex + Claude + launcher, K0-15a), ta sama w podglądzie i przy zapisie. */
  expect: string;
  /** Kolejność jak w IH: Codex, potem Claude. */
  files: HooksFileReport[];
  launcher: HooksLauncherReport;
  /** `null` przy odinstalowaniu (IH nie sonduje serwera). */
  server: HooksServerReport | null;
  claude: ClaudeInfo | null;
  /** Nasze wpisy po poleceniu (`Claude: 13, Codex: 6`); `codex: null`, gdy Codexa nie planowano. */
  counts: { claude: number; codex: number | null };
  /** Zdanie po polsku: linia wyniku IH albo jej odpowiednik dla podglądu. */
  summary: string;
  /** Kopie zapisane w tym przebiegu (kolejność zapisu). */
  backups: BackupRecord[];
  warnings: HooksWarning[];
  /** Plik Claude zmieniony (albo zostałby — podgląd). */
  restartSessions: boolean;
  /** Instalacja zmieniła polecenie w pliku Codexa, który miał już nasze wpisy. */
  codexTrustInvalidated: boolean;
  /** Odinstalowanie: pliki, z których usunięto wpisy (kolejność zapisu). */
  removedFrom: string[];
}

// ── Ścieżki ───────────────────────────────────────────────────────────────────────────────

const errCode = (e: unknown): string | undefined => (e as NodeJS.ErrnoException | null)?.code;
const MISSING = new Set(["ENOENT", "ENOTDIR", "ELOOP"]);
const hasOwn = (o: object, key: string): boolean => Object.prototype.hasOwnProperty.call(o, key);

/** `Path / name` (pathlib): doklejenie składnika BEZ normalizacji — `path.join` rozwinąłby `..`, a wtedy ten sam
 *  plik miałby inną nazwę niż w Pythonie (klucze `install-state.json`, polecenie launchera, „inne” pliki Claude). */
export function childPath(dir: string, name: string): string {
  return dir.endsWith("/") ? `${dir}${name}` : `${dir}/${name}`;
}

/** `Path(p).expanduser().absolute()` (IH:525-526): `~`/`~/…` → katalog domowy, ścieżka względna → doklejony
 *  `cwd`, puste składniki i `.` znikają, `..` ZOSTAJE (bez rozwiązywania dowiązań), dwa wiodące `/` zostają
 *  (POSIX), trzy i więcej → jeden. Klucze `install-state.json` muszą być identyczne z Pythonem (§2.1). */
export function absolutePath(p: string, ctx: { cwd?: string; home?: string } = {}): string {
  let s = p;
  if (s === "~" || s.startsWith("~/")) {
    const home = (ctx.home ?? process.env.HOME ?? homedir()).replace(/\/+$/, "");
    s = `${home}${s.slice(1)}` || "/";
  }
  if (!s.startsWith("/")) s = `${ctx.cwd ?? process.cwd()}/${s}`;
  const lead = /^\/\/(?!\/)/.test(s) ? "//" : "/";
  return lead + s.split("/").filter((part) => part !== "" && part !== ".").join("/");
}

/** Pozostałe znane pliki ustawień Claude (IH `other_claude_files`): `settings.json` i `settings.local.json`
 *  z katalogu pliku zapisu oraz `localPath` — bez pliku zapisu i bez duplikatów. */
export function otherClaudeFiles(claudePath: string, localPath: string, ctx: { cwd?: string; home?: string } = {}): string[] {
  const out: string[] = [];
  // `claude_path.parent / …`: `dirname` jest leksykalny jak `Path.parent` (nie rozwija `..`).
  for (const candidate of [childPath(dirname(claudePath), "settings.json"), childPath(dirname(claudePath), "settings.local.json"), localPath]) {
    const path = absolutePath(candidate, ctx);
    if (path !== claudePath && !out.includes(path)) out.push(path);
  }
  return out;
}

/** Podpowiedź w odmowach `legacy-other-file`/`duplicate-set` (D5-17): argv bez nazwy programu. */
export function uninstallHint(path: string): string[] {
  return ["hooks", "uninstall", "--only", "claude", "--claude-settings", path];
}

/** Ta sama podpowiedź dla człowieka (O-3: z nazwą programu, ścieżka przez `shellQuote`). */
export function uninstallHintText(path: string): string {
  return `dockd hooks uninstall --only claude --claude-settings ${shellQuote(path)}`;
}

/** IH `backup_label`: nazwa pliku + 8 znaków sha256 pełnej ścieżki (UTF-8). */
export function backupLabel(path: string): string {
  return `${basename(path)}-${sha256Hex(Buffer.from(path, "utf8")).slice(0, 8)}`;
}

// ── Pliki ─────────────────────────────────────────────────────────────────────────────────

/** `Path.is_symlink()`: brak pliku → `false`; inne błędy `lstat` idą dalej. */
async function isSymlink(path: string): Promise<boolean> {
  try { return (await lstat(path)).isSymbolicLink(); } catch (e) { if (MISSING.has(errCode(e) ?? "")) return false; throw e; }
}

/** `Path.exists()` (podąża za dowiązaniami): brak → `false`; `EACCES` i inne idą dalej. */
async function exists(path: string): Promise<boolean> {
  try { await stat(path); return true; } catch (e) { if (MISSING.has(errCode(e) ?? "")) return false; throw e; }
}

/** Czy plik Codexa ma nasze wpisy (bieżące albo stare, `countOursCurrent`) — autodetekcja Codexa przy instalacji
 *  bez `codex`, jak w `hooksStatus`. Brak, nieczytelny albo uszkodzony plik → `false` (status zgłasza wtedy
 *  `codex-skipped`; instalacja Claude nie może się na nim wywrócić). */
async function codexHasOurs(path: string): Promise<boolean> {
  try {
    const file = await readJson(path);
    return file.bytes !== null && countOursCurrent(file.data) > 0;
  } catch {
    return false;
  }
}

/** Nasze wpisy w pliku Claude bez planu (`only: "codex"`): nieczytelny albo brak pliku → 0. */
async function claudeOursNow(path: string): Promise<number> {
  try { return countOursCurrent((await readJson(path)).data); } catch { return 0; }
}

async function readBytesOrNull(path: string): Promise<Buffer | null> {
  try { return await readFile(path); } catch (e) { if (MISSING.has(errCode(e) ?? "")) return null; throw e; }
}

const sameBytes = (a: Uint8Array | null, b: Uint8Array | null): boolean =>
  a === null || b === null ? a === b : Buffer.compare(a, b) === 0;

/** Zapis atomowy (IH `atomic_write`): `mkdir -p` rodzica, plik tymczasowy `<nazwa>.<losowe>` w tym samym
 *  katalogu (`wx`, 0600), zapis + `fsync`, `chmod mode`, `rename`; plik tymczasowy usuwany w `finally`. */
export async function atomicWrite(path: string, data: Uint8Array, mode = 0o600): Promise<void> {
  const dir = dirname(path);
  await mkdir(dir, { recursive: true });
  let tmp = "";
  let fh;
  for (let attempt = 0; ; attempt += 1) {
    tmp = childPath(dir, `${basename(path)}.${randomBytes(6).toString("base64url")}`);
    try { fh = await open(tmp, "wx", 0o600); break; } catch (e) { if (errCode(e) !== "EEXIST" || attempt >= 8) throw e; }
  }
  try {
    try {
      await fh.writeFile(data);
      await fh.sync();
    } finally {
      await fh.close();
    }
    await chmod(tmp, mode);
    await rename(tmp, path);
  } finally {
    await unlink(tmp).catch(() => undefined); // po `rename` pliku już nie ma
  }
}

/** Katalog 0700 (IH `ensure_dir`): dowiązanie → odmowa; rodzice jak `mkdir -p` (tryb domyślny), sam katalog
 *  0700; istniejący z innym trybem, należący do nas → `chmod 0700`. */
export async function ensureDir(path: string): Promise<void> {
  if (await isSymlink(path)) throw new HooksRefusal("symlink", `katalog jest dowiązaniem: ${path}`, { path });
  await mkdir(dirname(path), { recursive: true });
  try { await mkdir(path, { mode: 0o700 }); } catch (e) { if (errCode(e) !== "EEXIST") throw e; }
  const st = await stat(path);
  if (!st.isDirectory()) throw Object.assign(new Error(`EEXIST: ${path}`), { code: "EEXIST", path });
  if ((st.mode & 0o777) !== 0o700 && st.uid === process.getuid?.()) await chmod(path, 0o700);
}

export interface JsonFile {
  /** Oryginalne bajty; `null` = brak pliku. */
  bytes: Buffer | null;
  /** Dane (`{}` przy braku pliku). */
  data: unknown;
  /** `JSON.parse`/`JSON.stringify` nie odtworzy treści (D5-14). */
  lossy: boolean;
}

/** IH `read_json`: brak pliku → `{bytes: null, data: {}}`; BOM / zły UTF-8 / składnia → `HooksStructureError`
 *  `bad-json` (`uszkodzony JSON w <p>: BOM|utf8|SyntaxError`, exit 3); błędy odczytu (np. `EACCES`) idą dalej. */
export async function readJson(path: string): Promise<JsonFile> {
  const bytes = await readBytesOrNull(path);
  if (bytes === null) return { bytes: null, data: {}, lossy: false };
  try {
    const parsed = parseStrict(bytes);
    return { bytes, data: parsed.data, lossy: parsed.lossy };
  } catch (e) {
    if (e instanceof JsonReadError) throw badJsonError(path, e);
    throw e;
  }
}

/** Znacznik UTC kopii `YYYYMMDDTHHMMSS.ffffffZ`: milisekundy z zegara + 3 cyfry licznika (O-9). */
export function backupStamp(ms: number, seq: number): string {
  const d = new Date(ms);
  const p = (n: number, w = 2) => String(n).padStart(w, "0");
  return `${p(d.getUTCFullYear(), 4)}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}T${p(d.getUTCHours())}${p(d.getUTCMinutes())}`
    + `${p(d.getUTCSeconds())}.${p(d.getUTCMilliseconds(), 3)}${p(seq % 1000, 3)}Z`;
}

/** Licznik kopii jednego przebiegu (część mikrosekundowa znacznika). */
export interface BackupCounter { seq: number }

/** IH `write_backup`: `<backups>/<label>-<znacznik>.bak` (0600, `open wx`; zajęta nazwa → następny numer)
 *  i obok `<…>.bak.path` z pełną ścieżką źródła (zapis atomowy). Katalog kopii 0700. */
export async function writeBackup(backupsDir: string, label: string, payload: Uint8Array, source: string,
  now: () => number = Date.now, counter: BackupCounter = { seq: 0 }): Promise<BackupRecord> {
  await ensureDir(backupsDir);
  const ms = now();
  for (let attempt = 0; ; attempt += 1) {
    const path = childPath(backupsDir, `${label}-${backupStamp(ms, counter.seq)}.bak`);
    counter.seq += 1;
    let fh;
    try { fh = await open(path, "wx", 0o600); } catch (e) { if (errCode(e) === "EEXIST" && attempt < 999) continue; throw e; }
    try {
      await fh.writeFile(payload);
      await fh.sync();
    } catch (e) {
      await fh.close().catch(() => undefined);
      await unlink(path).catch(() => undefined);
      throw e;
    }
    await fh.close();
    await chmod(path, 0o600);
    await atomicWrite(`${path}.path`, Buffer.from(`${source}\n`, "utf8"));
    return { path, source };
  }
}

// ── Stan instalacji ───────────────────────────────────────────────────────────────────────

/** `install-state.json`: `files` w kolejności pliku (nowe ścieżki na końcu, jak `dict`). */
export interface InstallState { files: Map<string, InstallRecord> }

/** IH `read_state`: brak albo nieczytelny plik → pusty stan; wpis tylko, gdy jest obiektem z `events` będącym
 *  listą (brak klucza = lista pusta); pola bool tylko `=== true`, `events` przefiltrowane do napisów. */
export async function readState(path: string): Promise<InstallState> {
  const files = new Map<string, InstallRecord>();
  let data: unknown;
  try {
    data = parseStrict(await readFile(path)).data;
  } catch {
    return { files };
  }
  const raw = isObject(data) && hasOwn(data, "files") ? data.files : undefined;
  if (!isObject(raw)) return { files };
  for (const [key, rec] of Object.entries(raw)) {
    if (!isObject(rec)) continue;
    const events = hasOwn(rec, "events") ? rec.events : [];
    if (!Array.isArray(events)) continue;
    files.set(key, {
      file: hasOwn(rec, "file") && rec.file === true,
      dir: hasOwn(rec, "dir") && rec.dir === true,
      hooks_key: hasOwn(rec, "hooks_key") && rec.hooks_key === true,
      events: events.filter((e): e is string => typeof e === "string"),
    });
  }
  return { files };
}

/** Bajty stanu jak IH `serialize(state)`: `{"files": {ścieżka: wpis}}`, wcięcie 2. */
export function serializeState(state: InstallState): Buffer {
  const files: JsonObject = {};
  for (const [key, rec] of state.files) {
    Object.defineProperty(files, key, { value: { file: rec.file, dir: rec.dir, hooks_key: rec.hooks_key, events: [...rec.events] },
      writable: true, enumerable: true, configurable: true });
  }
  return serialize({ files });
}

/** IH `write_state`: dowiązanie → odmowa; pusty stan → usunięcie pliku; inaczej zapis atomowy 0600. */
export async function writeState(path: string, state: InstallState): Promise<void> {
  if (await isSymlink(path)) throw new HooksRefusal("symlink", `plik stanu jest dowiązaniem: ${path}`, { path });
  if (state.files.size === 0) {
    if (await exists(path)) await unlink(path);
    return;
  }
  await atomicWrite(path, serializeState(state));
}

// ── Plan jednego pliku ────────────────────────────────────────────────────────────────────

/** Plan pliku (IH `FilePlan`). */
export interface FilePlan {
  target: HookAgent;
  path: string;
  label: string;
  originalBytes: Buffer | null;
  originalData: unknown;
  newData: JsonObject;
  newBytes: Buffer;
  changed: boolean;
  hadOurs: boolean;
  /** Odinstalowanie: plik utworzony przez instalator, po zmianie pusty → usunięcie. */
  delete: boolean;
  /** Instalacja: co utworzy instalator (`plan.created`/`plan.created_raw` IH). */
  created: CreatedRecords | null;
  /** Oryginał nie przechodzi wiernie przez `JSON.parse`/`JSON.stringify` (D5-14). */
  lossy: boolean;
}

function filePlan(target: HookAgent, path: string, file: JsonFile, newData: JsonObject): FilePlan {
  return {
    target, path, label: backupLabel(path), originalBytes: file.bytes, originalData: file.data, newData,
    newBytes: serialize(newData), changed: !sameContent(file.data, newData, file.bytes),
    hadOurs: countOursCurrent(file.data) > 0, delete: false, created: null, lossy: file.lossy,
  };
}

/** IH `plan_target`: dowiązanie → odmowa; odinstalowanie bez pliku → plan bez zmian (pliku nie tworzymy);
 *  odinstalowanie z rekordem `file` i pustym wynikiem → usunięcie; instalacja liczy rekordy „utworzone”. */
export async function planTarget(target: HookAgent, path: string, installGroups: ReadonlyArray<InstallGroup> | null,
  create: boolean, record: InstallRecord | null): Promise<FilePlan> {
  if (await isSymlink(path)) {
    throw new HooksRefusal("symlink", `plik jest dowiązaniem, wskaż jego cel jawnie: ${path}`, { path });
  }
  const file = await readJson(path);
  if (file.bytes === null && !create) {
    const plan = filePlan(target, path, { bytes: null, data: {}, lossy: false }, {});
    plan.changed = false;
    return plan;
  }
  if (installGroups === null) {
    const plan = filePlan(target, path, file, planFile(file.data, null, record ? record.events : null, record ? record.hooks_key : null));
    plan.delete = Boolean(record?.file) && Object.keys(plan.newData).length === 0 && file.bytes !== null;
    if (plan.delete) plan.changed = true;
    return plan;
  }
  const plan = filePlan(target, path, file, planFile(file.data, installGroups, record ? record.events : null));
  plan.created = createdRecords(file.data, installGroups, { fileExisted: file.bytes !== null, dirExisted: await exists(dirname(path)) });
  return plan;
}

/** O-5: plik, który zostałby ZAPISANY (nie usunięty), a nie przechodzi wiernie przez JS → odmowa `lossy-json`. */
function assertLossless(plan: FilePlan): void {
  if (plan.lossy && plan.changed && !plan.delete) {
    throw new HooksRefusal("lossy-json",
      `plik ${plan.path} ma liczby albo klucze, których zapis przez Node zmieniłby treść (np. 1.0, 1e3, klucz "0") — `
      + "zmień je ręcznie i powtórz", { path: plan.path });
  }
}

export interface CommitContext {
  backupsDir: string;
  backups: BackupRecord[];
  now: () => number;
  counter: BackupCounter;
  beforeRecheck?: (path: string) => Promise<void>;
}

/** IH `commit_plan`: kontrola wyścigu → kopia (gdy plik był) → druga kontrola tuż przed zapisem → zapis atomowy
 *  0600 albo usunięcie. `false` = plik bez zmian. */
export async function commitPlan(plan: FilePlan, ctx: CommitContext): Promise<boolean> {
  if (!plan.changed) return false;
  const race = () => new HooksRaceError("race", `plik zmienił się w trakcie instalacji, spróbuj ponownie: ${plan.path}`, plan.path);
  if (!sameBytes(await readBytesOrNull(plan.path), plan.originalBytes)) throw race();
  if (plan.originalBytes !== null) {
    ctx.backups.push(await writeBackup(ctx.backupsDir, plan.label, plan.originalBytes, plan.path, ctx.now, ctx.counter));
  }
  await ctx.beforeRecheck?.(plan.path);
  // Ponowny odczyt tuż przed zapisem: inny pisarz (np. Claude Code) mógł zmienić plik w trakcie.
  if (!sameBytes(await readBytesOrNull(plan.path), plan.originalBytes)) throw race();
  if (plan.delete) {
    await unlink(plan.path);
    return true;
  }
  if (!(await exists(dirname(plan.path)))) await ensureDir(dirname(plan.path));
  await atomicWrite(plan.path, plan.newBytes);
  return true;
}

// ── Launcher ──────────────────────────────────────────────────────────────────────────────

interface LauncherPlan { status: LauncherStatus; current: Buffer | null; text: string | null }


/** IH `shim_status` dla `dock-hook.sh`: dowiązanie → odmowa; brak → `new`; te same bajty → `unchanged`. */
export async function launcherStatus(path: string, text: string): Promise<{ status: Exclude<LauncherStatus, "absent">; current: Buffer | null }> {
  if (await isSymlink(path)) throw new HooksRefusal("symlink", `launcher jest dowiązaniem: ${path}`, { path });
  const current = await readBytesOrNull(path);
  if (current === null) return { status: "new", current };
  return { status: current.equals(Buffer.from(text, "utf8")) ? "unchanged" : "change", current };
}

async function isExecutableFile(path: string | null): Promise<boolean> {
  if (!path) return false;
  try {
    if (!(await stat(path)).isFile()) return false;
    await access(path, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}

async function readableFile(path: string | null): Promise<Buffer | null> {
  if (!path) return null;
  try {
    if (!(await stat(path)).isFile()) return null;
    return await readFile(path);
  } catch {
    return null;
  }
}

// ── Sonda serwera ─────────────────────────────────────────────────────────────────────────

/** Odczyt odpowiedzi ograniczony jak `response.read(65536)` w IH. */
const PROBE_MAX_BYTES = 65536;
export const PROBE_TIMEOUT_MS = 500;

type GetOutcome = { kind: "json"; value: unknown } | { kind: "http-error" } | { kind: "bad-json" } | { kind: "net-error" };

/** `GET http://127.0.0.1:<port><path>` bez proxy i bez puli połączeń (`agent: false`); limit 0,5 s na
 *  połączenie i każdą przerwę w odczycie (jak `timeout` urllib); status spoza 2xx = `http-error`; ciało ≤ 64 KB
 *  dekodowane ściśle (UTF-8, BOM = błąd) — niepoprawne = `bad-json`; błąd sieci, przerwanie, czas = `net-error`. */
function getJson(port: number, path: string, timeoutMs: number): Promise<GetOutcome> {
  return new Promise((resolve) => {
    let done = false;
    const finish = (out: GetOutcome) => { if (!done) { done = true; resolve(out); } };
    const req = httpGet({ host: "127.0.0.1", port, path, agent: false }, (res) => {
      const status = res.statusCode ?? 0;
      if (status < 200 || status > 299) {
        res.resume();
        finish({ kind: "http-error" });
        req.destroy();
        return;
      }
      const chunks: Buffer[] = [];
      let size = 0;
      const parse = () => {
        const body = Buffer.concat(chunks).subarray(0, PROBE_MAX_BYTES);
        try { finish({ kind: "json", value: parseStrict(body).data }); } catch { finish({ kind: "bad-json" }); }
      };
      res.on("data", (chunk: Buffer) => {
        chunks.push(chunk);
        size += chunk.length;
        if (size >= PROBE_MAX_BYTES) { parse(); req.destroy(); }
      });
      res.on("end", parse);
      res.on("error", () => finish({ kind: "net-error" }));
      res.on("aborted", () => finish({ kind: "net-error" }));
    });
    req.setTimeout(timeoutMs, () => { finish({ kind: "net-error" }); req.destroy(); });
    req.on("error", () => finish({ kind: "net-error" }));
  });
}

function claudeInfo(value: unknown): ClaudeInfo | null {
  if (!isObject(value)) return null;
  const s = (v: unknown) => (typeof v === "string" ? v : null);
  return { path: s(value.path), version: s(value.version), minOk: typeof value.minOk === "boolean" ? value.minOk : null };
}

/** IH `probe_server`: `ok` (trasy `/hook/*` i `controlBridge.terminalDialogs === true`), `stale` (trasy są,
 *  ale `/api/capabilities` odpowiada błędem, nie-JSON-em albo bez `terminalDialogs`), `unknown` (trasy są,
 *  `/api/capabilities` nie odpowiedziało: czas, zerwane połączenie), `old` (`/api/health` błędem, nie-JSON-em
 *  albo bez obiektu `hooks`), `none` (nic nie nasłuchuje). Dodatkowo `hooks` i `claude` z `/api/health` (§9.3). */
export async function probeServer(port: number, timeoutMs = PROBE_TIMEOUT_MS): Promise<ServerProbe> {
  const health = await getJson(port, "/api/health", timeoutMs);
  if (health.kind === "net-error") return { state: "none", hooks: null, claude: null };
  if (health.kind !== "json" || !isObject(health.value) || !isObject(health.value.hooks)) return { state: "old", hooks: null, claude: null };
  const hooks = health.value.hooks;
  const claude = claudeInfo(health.value.claude);
  const caps = await getJson(port, "/api/capabilities", timeoutMs);
  if (caps.kind === "net-error") return { state: "unknown", hooks, claude };
  if (caps.kind !== "json") return { state: "stale", hooks, claude };
  const bridge = isObject(caps.value) ? caps.value.controlBridge : undefined;
  return { state: isObject(bridge) && bridge.terminalDialogs === true ? "ok" : "stale", hooks, claude };
}

/** Notatki serwera (`serwer: …`, ostrzeżenia i treść odmowy `old-server`); język z `messages.ts`. */
export function serverNote(state: ServerState, port: number, lang?: HooksLang | null): string {
  return messages(lang).server(state, port);
}

// ── Zdania ────────────────────────────────────────────────────────────────────────────────

export const MSG_ALREADY = messages("en").already;
export const MSG_NOTHING = messages("en").nothing;

/** `codexChanged`: plik Codexa zmieniony w tym przebiegu → zdanie o zatwierdzeniu przez /hooks. */
export function installedMessage(counts: { claude: number; codex: number | null }, codexTrustInvalidated: boolean,
  lang?: HooksLang | null, codexChanged = counts.codex !== null): string {
  return messages(lang).installed(counts, codexChanged, codexTrustInvalidated);
}

/** IH:647-648 (O-3: „Launcher zostaje”). */
export function uninstalledMessage(paths: ReadonlyArray<string>, lang?: HooksLang | null): string {
  return messages(lang).uninstalled(paths);
}

function eventList(events: ReadonlyArray<string>): string {
  return events.length > 0 && events.length <= 3 ? ` (${events.join(", ")})` : "";
}

/** Zdanie podglądu (bez treści plików i bez sąsiednich kluczy): co zmieni się w każdym pliku i launcherze.
 *  Instalacja zmieniająca plik Codexa kończy się zdaniem o zatwierdzeniu w Codexie (`CODEX_APPROVE_EN`). */
export function previewSummary(command: HooksCommand, files: ReadonlyArray<HooksFileReport>, launcher: HooksLauncherReport,
  lang?: HooksLang | null): string {
  const m = messages(lang);
  const parts: string[] = [];
  let codexTouched = false;
  for (const f of files) {
    if (f.status === "unchanged" || f.status === "absent") continue;
    const name = f.target === "claude" ? "Claude" : "Codex";
    if (f.status === "delete") {
      parts.push(`${name}: ${m.preview.deleteCreated}`);
      continue;
    }
    if (f.target === "codex") codexTouched = true;
    const bits: string[] = [];
    const { added, replaced, removed, legacyRemoved, foreignKept } = f.changes;
    if (added.length) bits.push(m.preview.added(added.length, eventList(added)));
    if (replaced.length) bits.push(m.preview.replaced(replaced.length, eventList(replaced)));
    if (removed.length) bits.push(m.preview.removed(removed.length, eventList(removed)));
    if (legacyRemoved) bits.push(m.preview.legacy(legacyRemoved));
    if (!bits.length) bits.push(m.preview.tidy);
    const kept = foreignKept === 0 ? "" : m.preview.kept(foreignKept);
    parts.push(`${name}: ${bits.join(", ")}${kept}`);
  }
  if (command === "install" && (launcher.status === "new" || launcher.status === "change")) {
    parts.push(m.preview.launcher(launcher.statusText));
  }
  if (!parts.length) return command === "install" ? m.already : m.nothing;
  const approve = command === "install" && codexTouched && lang !== "pl" ? ` ${CODEX_APPROVE_EN}` : "";
  return `${parts.join(". ")}.${approve}`;
}

// ── Raport pliku ──────────────────────────────────────────────────────────────────────────

function fileStatus(plan: FilePlan): FileStatus {
  if (plan.delete) return "delete";
  if (plan.originalBytes === null) return plan.changed ? "new" : "absent";
  return plan.changed ? "change" : "unchanged";
}

function fileReport(plan: FilePlan, withDiff: boolean, lang?: HooksLang | null): HooksFileReport {
  const status = fileStatus(plan);
  const before = plan.originalBytes;
  const after = plan.delete ? null : plan.changed ? plan.newBytes : before;
  const afterData = plan.delete ? {} : plan.changed ? plan.newData : plan.originalData;
  const diff = withDiff && status !== "unchanged" && status !== "absent"
    ? hooksDiff(plan.path, plan.originalData, plan.delete ? null : plan.newData) || null : null;
  return {
    target: plan.target, path: plan.path, status, statusText: messages(lang).file[status], diff,
    before: { exists: before !== null, sha256: before === null ? null : sha256Hex(before), ours: countOursCurrent(plan.originalData), legacy: countLegacy(plan.originalData) },
    after: { exists: after !== null, sha256: after === null ? null : sha256Hex(after), ours: countOursCurrent(afterData) },
    changes: summarizePlan(plan.originalData, afterData),
    reformat: plan.changed && !plan.delete && before !== null && !serialize(plan.originalData).equals(before),
  };
}

// ── runHooks ──────────────────────────────────────────────────────────────────────────────

interface Targets {
  claude: string; local: string; codex: string; clientDir: string;
  launcher: string; lock: string; backups: string; state: string;
  ctx: { cwd?: string; home?: string };
}

function targets(opts: HooksOptions): Targets {
  const ctx = { cwd: opts.cwd, home: opts.home };
  const clientDir = absolutePath(opts.clientDir, ctx);
  return {
    claude: absolutePath(opts.claudeSettings, ctx),
    local: absolutePath(opts.claudeLocalSettings, ctx),
    codex: absolutePath(opts.codexHooks, ctx),
    clientDir,
    launcher: childPath(clientDir, LAUNCHER_NAME),
    lock: childPath(clientDir, "hooks.lock"),
    backups: childPath(clientDir, "backups"),
    state: childPath(clientDir, "install-state.json"),
    ctx,
  };
}

function validate(opts: HooksOptions): void {
  if (opts.command !== "install" && opts.command !== "uninstall") throw new RangeError(`runHooks: nieznane polecenie ${String(opts.command)}`);
  if (!Number.isInteger(opts.port) || opts.port < 1 || opts.port > 65535) throw new RangeError("runHooks: port musi być w zakresie 1..65535");
  if (opts.only != null && ((opts.only !== "claude" && opts.only !== "codex") || opts.command !== "uninstall")) {
    throw new RangeError("runHooks: only: \"claude\"|\"codex\" tylko przy odinstalowaniu");
  }
  if (opts.expect != null && !EXPECT_RE.test(opts.expect)) throw new RangeError("runHooks: expect musi mieć 64 znaki hex");
  if (opts.command === "install") {
    for (const [name, p] of [["node", opts.node], ["shim", opts.shim]] as const) {
      if (typeof p !== "string" || !p.startsWith("/") || p.includes("\0")) throw new RangeError(`runHooks: ${name} musi być ścieżką absolutną`);
    }
  }
}

/** `dockd hooks install|uninstall` bez warstwy CLI (spec D5 v2 §4.1). Opis kroków na górze pliku. */
export async function runHooks(opts: HooksOptions, deps: HooksDeps = {}): Promise<HooksReport> {
  validate(opts);
  if (!hasReviverSource()) {
    throw new HooksRefusal("node-too-old", "dockd hooks wymaga Node ≥ 22 (JSON.parse bez context.source)");
  }
  const t = targets(opts);
  if (opts.dryRun) return execute(opts, t, deps);
  await ensureDir(t.clientDir); // O-13: przed blokadą (blokada leży w <dir>)
  return withHooksLock(t.lock, () => execute(opts, t, deps), deps.lock);
}

async function execute(opts: HooksOptions, t: Targets, deps: HooksDeps): Promise<HooksReport> {
  const uninstall = opts.command === "uninstall";
  const dryRun = opts.dryRun === true;
  const warnings: HooksWarning[] = [];
  const table = opts.table ?? CLAUDE_TABLE;
  const state = await readState(t.state);
  const record = (path: string): InstallRecord | null => state.files.get(path) ?? null;

  // 1. Plany wszystkich plików, bez zapisu.
  const m = messages(opts.lang);
  const codexOnly = opts.only === "codex"; // validate: tylko przy odinstalowaniu
  const claudePlan = codexOnly ? null
    : await planTarget("claude", t.claude, uninstall ? null : claudeGroups(opts.port, t.launcher, table), !uninstall, record(t.claude));
  let codexPlan: FilePlan | null = null;
  if (opts.only !== "claude") {
    if (opts.codex) {
      codexPlan = await planTarget("codex", t.codex, uninstall ? null : codexGroups(opts.port, t.launcher), !uninstall, record(t.codex));
    } else if (uninstall && (await exists(t.codex))) {
      // Odinstalowanie sprząta też Codexa; bez `codex` nieczytelny plik Codexa nie blokuje Claude (IH:576-581).
      try {
        codexPlan = await planTarget("codex", t.codex, null, false, record(t.codex));
        assertLossless(codexPlan);
      } catch (e) {
        if (!(e instanceof HooksRefusal) && !(e instanceof HooksStructureError)) throw e;
        codexPlan = null;
        warnings.push({ code: "codex-skipped", message: m.codexSkipped(t.codex, (e as Error).message) });
      }
    } else if (!uninstall && (await codexHasOurs(t.codex))) {
      // Instalacja bez `codex`: plik Codexa z naszymi wpisami (np. stary shim Pythona) aktualizujemy także — ta sama
      // reguła co w `hooksStatus`. Bez tego `status` widział `file-codex-change`, a `install` bez flagi
      // odpowiadał `unchanged` i aplikacja w nieskończoność proponowała aktualizację hooków bez skutku.
      // Plik, którego nie da się zapisać wiernie (dowiązanie, liczba typu 1.0, nietypowa struktura), nie blokuje
      // instalacji hooków Claude: Codex pominięty z ostrzeżeniem, jak przy odinstalowaniu. Błąd tylko przy `codex`.
      try {
        codexPlan = await planTarget("codex", t.codex, codexGroups(opts.port, t.launcher), true, record(t.codex));
        assertLossless(codexPlan);
      } catch (e) {
        if (!(e instanceof HooksRefusal) && !(e instanceof HooksStructureError)) throw e;
        codexPlan = null;
        warnings.push({ code: "codex-skipped", message: m.codexSkipped(t.codex, (e as Error).message) });
      }
    }
  }

  // 2. Pozostałe pliki Claude: stary wpis albo drugi zestaw = podwójne decyzje.
  const others: { path: string; legacy: number; ours: number }[] = [];
  for (const path of codexOnly ? [] : otherClaudeFiles(t.claude, t.local, t.ctx)) {
    const { data } = await readJson(path);
    others.push({ path, legacy: countLegacy(data), ours: countOursCurrent(data) });
  }
  if (!uninstall) {
    for (const o of others) {
      if (o.legacy) {
        throw new HooksRefusal("legacy-other-file", m.legacyOther(o.path, uninstallHintText(o.path)), { path: o.path, hint: uninstallHint(o.path) });
      }
    }
    for (const o of others) {
      if (o.ours) {
        throw new HooksRefusal("duplicate-set", m.duplicateSet(o.ours, o.path, uninstallHintText(o.path)),
          { path: o.path, hint: uninstallHint(o.path) });
      }
    }
    if (claudePlan !== null && countLegacy(claudePlan.newData)) {
      throw new HooksRefusal("legacy-would-stay", m.legacyWouldStay(t.claude), { path: t.claude });
    }
  } else {
    for (const o of others) {
      if (o.legacy || o.ours) {
        warnings.push({ code: "entries-elsewhere", message: m.entriesElsewhere(o.legacy + o.ours, o.path, uninstallHintText(o.path)) });
      }
    }
  }
  const plans = [codexPlan, claudePlan].filter((p): p is FilePlan => p !== null);
  for (const plan of plans) assertLossless(plan);

  // 3. Launcher, node i shim.
  let launcher: HooksLauncherReport;
  let launcherText: string | null = null;
  let launcherCurrent: Buffer | null;
  const bundledSha = sha256Hex(deps.bundledShim ?? HOOK_SHIM);
  if (!uninstall) {
    const node = opts.node as string;
    const shim = opts.shim as string;
    launcherText = launcherScript(node, shim);
    const ls = await launcherStatus(t.launcher, launcherText);
    launcherCurrent = ls.current;
    const nodeOk = await isExecutableFile(node);
    const shimBytes = await readableFile(shim);
    if (opts.strictRuntime !== false) {
      if (!nodeOk) throw new HooksRefusal("node-missing", `node nie istnieje albo nie jest wykonywalny: ${node}`, { path: node });
      if (shimBytes === null) throw new HooksRefusal("shim-missing", `brak shima hooków obok dockd.cjs: ${shim}`, { path: shim });
    }
    launcher = {
      path: t.launcher, status: ls.status, statusText: messages(opts.lang).launcher[ls.status], node, nodeOk, shim,
      shimOk: shimBytes !== null && sha256Hex(shimBytes) === bundledSha,
      beforeSha256: ls.current === null ? null : sha256Hex(ls.current), afterSha256: sha256Hex(Buffer.from(launcherText, "utf8")),
    };
  } else {
    // Odinstalowanie launchera nie rusza („launcher zostaje”); raport opisuje bieżący plik.
    launcherCurrent = await readBytesOrNull(t.launcher).catch(() => null);
    const parsed = launcherCurrent === null ? null : parseLauncher(launcherCurrent.toString("utf8"));
    const shimBytes = await readableFile(parsed?.shim ?? null);
    const status: LauncherStatus = launcherCurrent === null ? "absent" : "unchanged";
    const sha = launcherCurrent === null ? null : sha256Hex(launcherCurrent);
    launcher = {
      path: t.launcher, status, statusText: messages(opts.lang).launcher[status], node: parsed?.node ?? null,
      nodeOk: await isExecutableFile(parsed?.node ?? null), shim: parsed?.shim ?? null,
      shimOk: shimBytes !== null && sha256Hex(shimBytes) === bundledSha, beforeSha256: sha, afterSha256: sha,
    };
  }

  // 4. Suma planu (K0-15a) i --expect.
  const files = plans.map((plan) => fileReport(plan, dryRun, opts.lang));
  const expect = planExpect(files, { path: t.launcher, beforeSha256: launcher.beforeSha256, afterSha256: launcher.afterSha256 });
  if (!dryRun && opts.expect != null && opts.expect !== expect) {
    throw new HooksRaceError("changed-since-preview",
      "pliki hooków zmieniły się od podglądu — zrób podgląd ponownie i zatwierdź nowy plan", null);
  }

  // 5. Sonda serwera i ostrzeżenia instalacji.
  let server: HooksServerReport | null = null;
  let claude: ClaudeInfo | null = null;
  if (!uninstall) {
    const probe = await (deps.probe ?? probeServer)(opts.port);
    server = { state: probe.state, ok: probe.state === "ok", url: `http://127.0.0.1:${opts.port}`, note: serverNote(probe.state, opts.port, opts.lang), hooks: probe.hooks };
    claude = probe.claude;
    const configDir = await claudeConfigDirWarning(opts, t, deps);
    if (configDir) warnings.push(configDir);
  }
  const counts = {
    claude: claudePlan !== null ? countOursCurrent(claudePlan.newData) : await claudeOursNow(t.claude),
    codex: codexPlan ? countOursCurrent(codexPlan.newData) : null,
  };
  const codexTrustInvalidated = !uninstall && codexPlan !== null && codexPlan.changed && codexPlan.hadOurs;
  const base = {
    command: opts.command, dryRun, expect, files, launcher, server, claude, counts, warnings,
    restartSessions: claudePlan?.changed ?? false, codexTrustInvalidated,
  };
  const serverWarning = () => {
    if (server && server.state !== "ok") warnings.push({ code: `server-${server.state}`, message: server.note });
  };

  // 6. Podgląd.
  if (dryRun) {
    serverWarning();
    return { ...base, result: "preview", summary: previewSummary(opts.command, files, launcher, opts.lang), backups: [], removedFrom: [] };
  }
  const ctx: CommitContext = { backupsDir: t.backups, backups: [], now: deps.now ?? Date.now, counter: { seq: 0 }, beforeRecheck: deps.beforeRecheck };

  // 7. Odinstalowanie.
  if (uninstall) {
    const changed: FilePlan[] = [];
    for (const plan of plans) if (await commitPlan(plan, ctx)) changed.push(plan);
    for (const plan of changed) {
      if (plan.delete && record(plan.path)?.dir) {
        await rmdir(dirname(plan.path)).catch(() => undefined); // tylko pusty katalog utworzony przez instalator
      }
    }
    for (const plan of plans) state.files.delete(plan.path);
    if (changed.length && (await exists(t.clientDir))) await writeState(t.state, state);
    const removedFrom = changed.map((plan) => plan.path);
    return {
      ...base, result: changed.length ? "uninstalled" : "nothing-to-remove",
      summary: changed.length ? uninstalledMessage(removedFrom, opts.lang) : m.nothing, backups: ctx.backups, removedFrom,
      restartSessions: claudePlan !== null && changed.includes(claudePlan),
    };
  }

  // 8. Instalacja: serwer, launcher, Codex, Claude, stan.
  if (server && server.state === "old" && !opts.forceOffline) {
    throw new HooksRefusal("old-server", m.oldServer(server.note));
  }
  serverWarning();
  await ensureDir(t.clientDir);
  const launcherChanged = launcher.status !== "unchanged";
  if (launcher.status === "change" && launcherCurrent !== null) {
    ctx.backups.push(await writeBackup(t.backups, backupLabel(t.launcher), launcherCurrent, t.launcher, ctx.now, ctx.counter));
  }
  if (launcherChanged) await atomicWrite(t.launcher, Buffer.from(launcherText as string, "utf8"), LAUNCHER_MODE);
  else await chmod(t.launcher, LAUNCHER_MODE);
  const codexChanged = codexPlan !== null && (await commitPlan(codexPlan, ctx));
  const installPlan = claudePlan as FilePlan; // instalacja zawsze planuje plik Claude (`only` tylko przy odinstalowaniu)
  const claudeChanged = await commitPlan(installPlan, ctx);
  const beforeState = serializeState(state);
  for (const plan of plans) {
    if (plan.created !== null && countOursCurrent(plan.newData) > 0) {
      const events = plan === installPlan ? table.map((s) => s.event) : [...CODEX_EVENTS];
      state.files.set(plan.path, mergeRecord(record(plan.path), plan.created, events));
    }
  }
  if (!serializeState(state).equals(beforeState)) await writeState(t.state, state);
  const anyChange = launcherChanged || codexChanged || claudeChanged;
  return {
    ...base, result: anyChange ? "installed" : "unchanged",
    summary: anyChange ? installedMessage(counts, codexChanged && codexPlan !== null && codexPlan.hadOurs, opts.lang, codexChanged) : m.already,
    backups: ctx.backups, removedFrom: [], restartSessions: claudeChanged,
    codexTrustInvalidated: codexChanged && codexPlan !== null && codexPlan.hadOurs,
  };
}

/** D5-21: `CLAUDE_CONFIG_DIR` (z `opts.env`, a gdy brak — z powłoki logowania przez `deps.loginVar`) różny od
 *  katalogu pliku zapisu → ostrzeżenie. Instalator NIE zmienia przez to celu zapisu. */
async function claudeConfigDirWarning(opts: HooksOptions, t: Targets, deps: HooksDeps): Promise<HooksWarning | null> {
  let value = opts.env?.CLAUDE_CONFIG_DIR;
  if (value === undefined && deps.loginVar) value = (await deps.loginVar("CLAUDE_CONFIG_DIR").catch(() => null)) ?? undefined;
  if (!value) return null;
  const dir = absolutePath(value, t.ctx);
  if (dir === dirname(t.claude)) return null;
  return {
    code: "claude-config-dir",
    message: messages(opts.lang).configDir(dir, t.claude),
  };
}
