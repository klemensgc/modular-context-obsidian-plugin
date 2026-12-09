/** `dockd agent-link install|uninstall|status`: dwa pliki dla agentów, osobno od instalatora hooków (ten ma test
 *  różnicowy całego drzewa piaskownicy i zostaje bez zmian):
 *    - `command`: `<HOME>/.local/bin/modularos` (0755), skrypt z szablonu `shim.sh` (`texts.ts`),
 *    - `note`: `<claudeDir>/skills/modularos/SKILL.md` (0644), notka dla Claude; pomijana, gdy katalogu
 *      konfiguracji Claude nie ma (Codex dostaje tylko polecenie).
 *
 *  Zasady:
 *    - cudzy plik, dowiązanie albo nie-plik pod ścieżką celu (także dowiązanie w miejscu `skills/modularos`) to
 *      odmowa całej instalacji bez zapisu; własny plik rozpoznaje znacznik (`isOwnCommand`, `isOwnNote`);
 *      dowiązany katalog wyżej w łańcuchu (`~/.local`, `~/.local/bin`, `<claudeDir>/skills` z menedżera plików
 *      konfiguracji) jest dozwolony, o ile prowadzi do katalogu;
 *    - `refresh`: przepisuje wyłącznie własny skrypt bez ręcznych zmian (suma ze stanu albo treść równa szablonowi
 *      poza linią `first=`), gdy pierwszy kandydat różni się od działającej kopii; skrypt ze znacznikiem, ale
 *      zmieniony przez osobę, zostaje (`skipped`, ostrzeżenie `edited`); bez pliku niczego nie zakłada; notkę
 *      wcześniejszej treści bez ręcznych zmian (suma ze stanu albo treść z `NOTE_PREVIOUS`) zastępuje obecną,
 *      notka zmieniona przez osobę zostaje z ostrzeżeniem `edited`;
 *    - ścieżka pakietu z App Translocation (tymczasowa kopia macOS) nie trafia do skryptu jako kandydat;
 *    - własny plik o innej treści (starsza wersja) = `change` z kopią w `<dir>/backups/`; notka jest starszą wersją
 *      tylko przy sumie ze stanu albo treści z `NOTE_PREVIOUS`, inaczej zmieniła ją osoba i zostaje (`edited`);
 *    - stan `<dir>/agent-link-state.json`: ścieżka, suma i założone przez nas katalogi każdego pliku, więc
 *      `uninstall` usuwa wyłącznie pliki o zgodnej sumie i tylko puste katalogi, które sami założyliśmy; bez stanu
 *      usuwa tylko plik ze znacznikiem i treścią równą szablonowi (inny zostaje z ostrzeżeniem `edited`);
 *    - `--expect`: suma planu z podglądu; inny plan przy zapisie = `changed-since-preview` (nic nie zapisane);
 *    - zapis pod wspólną blokadą `<dir>/hooks.lock` (Connect i Undo nie biegną równolegle z hookami);
 *    - podgląd ma kształt `files[]` dokumentu `dockd hooks … --json` (`status`, `before`, `after`, `changes`);
 *      nagłówek treści (`=== <ścieżka>`) dopisuje cel każdego dowiązanego katalogu w łańcuchu (`(<katalog> → <cel>)`).
 *  Nic tu nie uruchamia procesów ani nie dotyka ustawień aplikacji. */
import { createHash } from "node:crypto";
import { chmod, lstat, mkdir, readFile, realpath, rmdir, stat, unlink } from "node:fs/promises";
import { dirname } from "node:path";
import { atomicWrite, backupLabel, childPath, ensureDir, writeBackup, type BackupRecord } from "../hooks/install";
import { withHooksLock, type HooksLockDeps } from "../hooks/hooks-lock";
import { NOTE_TEXT, commandText, isKnownNote, isOwnCommand, isOwnNote, matchesCommandTemplate } from "./texts";

export type LinkCommand = "install" | "uninstall" | "status" | "refresh";
export type LinkTarget = "command" | "note";
export type LinkFileStatus = "new" | "change" | "unchanged" | "absent" | "delete";
/** Stan pliku w `status`: nasz aktualny, nasz starszy, brak, cudzy, niepotrzebny (brak katalogu Claude). */
export type LinkFileState = "installed" | "outdated" | "missing" | "foreign" | "not-needed";

export const STATE_FILE = "agent-link-state.json";
export const STATE_SCHEMA = 1;
const COMMAND_MODE = 0o755;
const NOTE_MODE = 0o644;
const DIR_MODE = 0o755;

export interface LinkOptions {
  command: LinkCommand;
  dryRun: boolean;
  expect: string | null;
  /** Katalog domowy (`~/.local/bin`). */
  home: string;
  /** Katalog konfiguracji Claude (absolutny). */
  claudeDir: string;
  /** `<dir>` usługi: stan, kopie, blokada. */
  clientDir: string;
  /** Pakiet aplikacji: pierwszy kandydat w skrypcie; `null` = nieznany (instalacja odmawia). */
  app: string | null;
}

export interface LinkDeps {
  now?: () => number;
  lock?: HooksLockDeps;
  /** Testy: wywołane pod blokadą tuż przed zapisem (wyścig z podglądem). */
  beforeCommit?: () => Promise<void>;
}

export type LinkRefusalCode = "foreign-file" | "symlink" | "not-a-file" | "no-app" | "bad-app";

export class LinkRefusal extends Error {
  readonly kind = "refusal" as const;
  constructor(readonly code: LinkRefusalCode, message: string, readonly path: string | null = null) {
    super(message);
    this.name = "LinkRefusal";
  }
}

export class LinkChangedError extends Error {
  readonly kind = "changed-since-preview" as const;
  constructor(message: string) {
    super(message);
    this.name = "LinkChangedError";
  }
}

export interface LinkChanges { added: string[]; removed: string[]; replaced: string[]; legacyRemoved: number; foreignKept: number }

export interface LinkFileReport {
  target: LinkTarget;
  path: string;
  status: LinkFileStatus;
  /** Tylko `status`. */
  state: LinkFileState | null;
  /** Treść pliku do pokazania („Show changes”): tylko podgląd zapisu nowego albo zmienionego pliku. */
  diff: string | null;
  before: { exists: boolean; sha256: string | null };
  after: { exists: boolean; sha256: string | null };
  changes: LinkChanges;
}

export type LinkResult =
  | "preview" | "installed" | "unchanged" | "uninstalled" | "nothing-to-remove" | "ok" | "outdated" | "not-installed" | "broken"
  | "refreshed" | "skipped";

export interface LinkWarning { code: "edited"; message: string; path: string }

export interface LinkReport {
  command: LinkCommand;
  dryRun: boolean;
  result: LinkResult;
  expect: string | null;
  files: LinkFileReport[];
  summary: string;
  backups: string[];
  warnings: LinkWarning[];
}

// ── Pliki ─────────────────────────────────────────────────────────────────────────────────

const errCode = (e: unknown): string | undefined => (e as NodeJS.ErrnoException | null)?.code;
const sha = (b: Uint8Array): string => createHash("sha256").update(b).digest("hex");

type ProbeKind = "absent" | "ours" | "foreign" | "link" | "other";
interface Probe { kind: ProbeKind; bytes: Buffer | null; mode: number | null }

async function probe(path: string, target: LinkTarget): Promise<Probe> {
  let st;
  try { st = await lstat(path); } catch (e) {
    if (errCode(e) === "ENOENT") return { kind: "absent", bytes: null, mode: null };
    if (errCode(e) === "ENOTDIR") return { kind: "other", bytes: null, mode: null };
    throw e;
  }
  if (st.isSymbolicLink()) return { kind: "link", bytes: null, mode: null };
  if (!st.isFile()) return { kind: "other", bytes: null, mode: null };
  const bytes = await readFile(path);
  const ours = target === "command" ? isOwnCommand(bytes) : isOwnNote(bytes);
  return { kind: ours ? "ours" : "foreign", bytes, mode: st.mode & 0o777 };
}

/** Rodzaj ścieżki katalogu: brak, katalog, dowiązanie, coś innego. */
async function dirKind(path: string): Promise<"absent" | "dir" | "link" | "other"> {
  try {
    const st = await lstat(path);
    if (st.isSymbolicLink()) return "link";
    return st.isDirectory() ? "dir" : "other";
  } catch (e) {
    if (errCode(e) === "ENOENT") return "absent";
    if (errCode(e) === "ENOTDIR") return "other";
    throw e;
  }
}

async function isDir(path: string): Promise<boolean> {
  try { return (await stat(path)).isDirectory(); } catch { return false; }
}

/** Ścieżki celów. */
export function linkPaths(home: string, claudeDir: string): Record<LinkTarget, string> {
  return {
    command: childPath(childPath(childPath(home, ".local"), "bin"), "modularos"),
    note: childPath(childPath(childPath(claudeDir, "skills"), "modularos"), "SKILL.md"),
  };
}

/** Dowiązany katalog w łańcuchu i jego prawdziwy cel (podgląd pokazuje, gdzie plik naprawdę trafi). */
export interface LinkedDir { dir: string; target: string }

/** Katalogi między `root` a plikiem, których jeszcze nie ma (od najpłytszego), i dowiązane katalogi w łańcuchu.
 *  `ownDir` = katalog, który sam jest celem (`skills/modularos`): ten nie może być dowiązaniem. Wyższe dowiązanie do
 *  katalogu jest dozwolone (menedżer plików konfiguracji); jego cel może leżeć poza katalogiem domowym. */
async function missingDirs(root: string, file: string, ownDir: string | null): Promise<{ missing: string[]; linked: LinkedDir[] }> {
  const chain: string[] = [];
  for (let d = dirname(file); d.length > root.length && d.startsWith(root); d = dirname(d)) chain.unshift(d);
  const out: string[] = [];
  const linked: LinkedDir[] = [];
  for (const d of chain) {
    const k = await dirKind(d);
    if (k === "absent") out.push(d);
    else if (k === "link" && d !== ownDir) {
      if (!(await isDir(d))) throw new LinkRefusal("not-a-file", `${d} is not a folder, so modularOS left it alone.`, d);
      linked.push({ dir: d, target: await realpath(d) });
    } else if (k !== "dir") throw new LinkRefusal(k === "link" ? "symlink" : "not-a-file", `${d} is not a plain folder, so modularOS left it alone.`, d);
  }
  return { missing: out, linked };
}

// ── Stan ──────────────────────────────────────────────────────────────────────────────────

interface StateEntry { target: LinkTarget; path: string; sha256: string; createdDirs: string[] }
interface StateDoc { schema: number; files: StateEntry[] }

async function readState(clientDir: string): Promise<StateEntry[] | null> {
  let text: string;
  try { text = await readFile(childPath(clientDir, STATE_FILE), "utf8"); } catch (e) {
    if (errCode(e) === "ENOENT") return null;
    throw e;
  }
  try {
    const raw = JSON.parse(text) as StateDoc;
    if (raw?.schema !== STATE_SCHEMA || !Array.isArray(raw.files)) return null;
    return raw.files.filter((f) => (f?.target === "command" || f?.target === "note") && typeof f.path === "string"
      && f.path.startsWith("/") && typeof f.sha256 === "string" && Array.isArray(f.createdDirs)
      && f.createdDirs.every((d) => typeof d === "string" && d.startsWith("/") && f.path.startsWith(`${d}/`)));
  } catch {
    return null;
  }
}

async function writeState(clientDir: string, files: StateEntry[]): Promise<void> {
  const doc: StateDoc = { schema: STATE_SCHEMA, files };
  await atomicWrite(childPath(clientDir, STATE_FILE), Buffer.from(`${JSON.stringify(doc, null, 2)}\n`, "utf8"), 0o600);
}

// ── Plan ──────────────────────────────────────────────────────────────────────────────────

interface FilePlan {
  target: LinkTarget;
  path: string;
  mode: number;
  before: Probe;
  after: Buffer | null;
  status: LinkFileStatus;
  createDirs: string[];
  /** Uninstall: katalogi do usunięcia, gdy puste (od najgłębszego). */
  removeDirs: string[];
  edited: boolean;
  /** Install: dowiązane katalogi w łańcuchu (podgląd pokazuje ich cel). */
  linked?: LinkedDir[];
  /** Install, plik zmieniony przez osobę i zostawiony: treść, której sumę zapisuje stan (nie bajty osoby, więc
   *  Undo ich nie usunie). */
  wanted?: Buffer;
}

const side = (b: Buffer | null) => ({ exists: b !== null, sha256: b === null ? null : sha(b) });
const NAMES: Record<LinkTarget, string> = { command: "modularos command", note: "note for Claude" };

function fileReport(p: FilePlan, dryRun: boolean, state: LinkFileState | null = null): LinkFileReport {
  const changes: LinkChanges = { added: [], removed: [], replaced: [], legacyRemoved: 0, foreignKept: 0 };
  if (p.status === "new") changes.added.push(p.target);
  if (p.status === "change") changes.replaced.push(p.target);
  if (p.status === "delete") changes.removed.push(p.target);
  const showText = dryRun && (p.status === "new" || p.status === "change") && p.after !== null;
  return {
    target: p.target, path: p.path, status: p.status, state,
    diff: showText ? `=== ${p.path}${(p.linked ?? []).map((l) => ` (${l.dir} → ${l.target})`).join("")}\n${p.after!.toString("utf8")}` : null,
    before: side(p.before.bytes), after: side(p.status === "delete" ? null : p.after ?? p.before.bytes),
    changes,
  };
}

function planSum(command: LinkCommand, plans: FilePlan[]): string {
  const rows = plans.map((p) => [p.target, p.path, p.status, p.before.kind, p.before.bytes ? sha(p.before.bytes) : null,
    p.before.mode, p.after ? sha(p.after) : null, p.mode, p.createDirs, p.removeDirs]);
  return sha(Buffer.from(JSON.stringify([command, rows]), "utf8"));
}

/** Tymczasowa kopia pakietu z App Translocation (macOS uruchamia aplikację z kwarantanny spod losowej ścieżki). */
export function isTranslocated(app: string): boolean {
  return app.includes("/AppTranslocation/");
}

/** Pierwszy kandydat skryptu: pakiet, ale nie jego tymczasowa kopia (wtedy skrypt szuka w zwykłych miejscach). */
export function appCandidate(app: string): string | null {
  return isTranslocated(app) ? null : app;
}

export function checkApp(app: string | null): string {
  if (app === null) throw new LinkRefusal("no-app", "dockd agent-link install needs the modularOS app: run it from the app or pass --app <path>.");
  if (!app.startsWith("/") || !/\.app\/?$/.test(app) || /[\0\n\r]/.test(app)) {
    throw new LinkRefusal("bad-app", "--app must be the full path of a .app folder.", app);
  }
  return app.replace(/\/+$/, "");
}

async function installPlans(opts: LinkOptions, app: string, state: StateEntry[] | null): Promise<FilePlan[]> {
  const paths = linkPaths(opts.home, opts.claudeDir);
  const out: FilePlan[] = [];
  const wanted: Array<[LinkTarget, Buffer, number, string]> = [
    ["command", Buffer.from(commandText(appCandidate(app)), "utf8"), COMMAND_MODE, opts.home],
    ["note", Buffer.from(NOTE_TEXT, "utf8"), NOTE_MODE, opts.claudeDir],
  ];
  for (const [target, bytes, mode, root] of wanted) {
    const path = paths[target];
    if (target === "note" && !(await isDir(opts.claudeDir))) {
      out.push({ target, path, mode, before: { kind: "absent", bytes: null, mode: null }, after: null, status: "absent", createDirs: [], removeDirs: [], edited: false });
      continue;
    }
    const { missing: createDirs, linked } = await missingDirs(root, path, target === "note" ? dirname(path) : null);
    const before = await probe(path, target);
    if (before.kind === "link") throw new LinkRefusal("symlink", `${path} is a link to another file, so modularOS left it alone.`, path);
    if (before.kind === "other") throw new LinkRefusal("not-a-file", `${path} is not a plain file, so modularOS left it alone.`, path);
    if (before.kind === "foreign") throw new LinkRefusal("foreign-file", `${path} belongs to another program, so modularOS left it alone.`, path);
    const same = before.kind === "ours" && before.bytes!.equals(bytes) && before.mode === mode;
    if (target === "note" && before.kind === "ours" && !same && !untouchedNote(path, before.bytes!, state)) {
      out.push({ target, path, mode, before, after: before.bytes, status: "unchanged", createDirs: [], removeDirs: [], edited: true,
        linked, wanted: bytes });
      continue;
    }
    out.push({ target, path, mode, before, after: bytes, status: before.kind === "absent" ? "new" : same ? "unchanged" : "change",
      createDirs, removeDirs: [], edited: false, linked });
  }
  return out;
}

/** Plik ze znacznikiem bez ręcznych zmian: polecenie równe szablonowi poza linią kandydata, notka równa obecnej albo
 *  wcześniejszej własnej treści. */
function untouchedTemplate(target: LinkTarget, bytes: Buffer): boolean {
  return target === "command" ? isOwnCommand(bytes) && matchesCommandTemplate(bytes) : isKnownNote(bytes);
}

/** Własna notka bez ręcznych zmian: suma zapisana w stanie albo treść znana (obecna lub wcześniejsza). */
function untouchedNote(path: string, bytes: Buffer, state: StateEntry[] | null): boolean {
  const recorded = state?.find((e) => e.target === "note" && e.path === path)?.sha256 ?? null;
  return (recorded !== null && sha(bytes) === recorded) || isKnownNote(bytes);
}

async function uninstallPlans(opts: LinkOptions, state: StateEntry[] | null): Promise<FilePlan[]> {
  const paths = linkPaths(opts.home, opts.claudeDir);
  const out: FilePlan[] = [];
  const entries: Array<{ target: LinkTarget; path: string; sha256: string | null; createdDirs: string[] }> = state
    ?? (["command", "note"] as LinkTarget[]).map((target) => ({ target, path: paths[target], sha256: null, createdDirs: [] }));
  for (const e of entries) {
    const mode = e.target === "command" ? COMMAND_MODE : NOTE_MODE;
    const before = await probe(e.path, e.target);
    // Ze stanem: zgodna suma. Bez stanu: znacznik i treść równa szablonowi (polecenie poza linią `first=`,
    // notka bajt w bajt), ta sama reguła co w `refresh` i w odinstaluj.sh; plik ze znacznikiem, ale zmieniony
    // przez osobę, zostaje z ostrzeżeniem `edited`.
    const ours = before.bytes !== null && (e.sha256 !== null ? sha(before.bytes) === e.sha256
      : before.kind === "ours" && untouchedTemplate(e.target, before.bytes));
    const edited = before.bytes !== null && !ours && before.kind !== "link"
      && (e.sha256 !== null || before.kind === "ours");
    // Bez stanu jedynym katalogiem do zdjęcia jest pusty `skills/modularos` (nazwa należy do notki).
    const removeDirs = e.sha256 !== null ? [...e.createdDirs].sort((a, b) => b.length - a.length)
      : e.target === "note" ? [dirname(e.path)] : [];
    out.push({ target: e.target, path: e.path, mode, before, after: null, status: ours ? "delete" : "absent",
      createDirs: [], removeDirs: ours || e.sha256 !== null ? removeDirs : [], edited });
  }
  return out;
}

// ── Wykonanie ─────────────────────────────────────────────────────────────────────────────

async function mkdirOwn(path: string): Promise<void> {
  await mkdir(path, { mode: DIR_MODE });
  await chmod(path, DIR_MODE);
}

async function rmdirIfEmpty(path: string): Promise<void> {
  try { await rmdir(path); } catch (e) {
    if (!["ENOENT", "ENOTEMPTY", "EEXIST", "ENOTDIR"].includes(errCode(e) ?? "")) throw e;
  }
}

function installSummary(plans: FilePlan[], dryRun: boolean): string {
  const todo = plans.filter((p) => p.status === "new" || p.status === "change");
  if (!todo.length) return "The modularos command and the note are already in place.";
  const what = todo.map((p) => `${NAMES[p.target]} (${p.path})`).join(" and ");
  return dryRun ? `Would add the ${what}. Nothing was written.` : `Added the ${what}.`;
}

function uninstallSummary(plans: FilePlan[], dryRun: boolean): string {
  const gone = plans.filter((p) => p.status === "delete");
  if (!gone.length) return "Nothing from modularOS to remove.";
  const what = gone.map((p) => `${NAMES[p.target]} (${p.path})`).join(" and ");
  return dryRun ? `Would remove the ${what}. Nothing was removed.` : `Removed the ${what}.`;
}

function editedWarnings(plans: FilePlan[]): LinkWarning[] {
  return plans.filter((p) => p.edited).map((p) => ({ code: "edited" as const, path: p.path,
    message: `${p.path} was changed by hand after modularOS added it, so it stays.` }));
}

export async function runAgentLink(opts: LinkOptions, deps: LinkDeps = {}): Promise<LinkReport> {
  if (opts.command === "status") return linkStatus(opts);
  if (opts.command === "refresh") return runRefresh(opts, deps);
  const app = opts.command === "install" ? checkApp(opts.app) : null;
  const plan = async () => opts.command === "install" ? installPlans(opts, app!, await readState(opts.clientDir)) : uninstallPlans(opts, await readState(opts.clientDir));
  const first = await plan();
  const sum = planSum(opts.command, first);
  const pending = (ps: FilePlan[]) => ps.some((p) => p.status === "new" || p.status === "change" || p.status === "delete");
  if (opts.dryRun) {
    const result: LinkResult = pending(first) ? "preview" : opts.command === "install" ? "unchanged" : "nothing-to-remove";
    return { command: opts.command, dryRun: true, result, expect: sum, files: first.map((p) => fileReport(p, true)),
      summary: opts.command === "install" ? installSummary(first, true) : uninstallSummary(first, true),
      backups: [], warnings: editedWarnings(first) };
  }
  // Nic do zrobienia i brak stanu: bez zakładania `<dir>` i bez blokady (odinstalowanie bez śladu).
  if (!pending(first) && opts.command === "uninstall" && (await readState(opts.clientDir)) === null) {
    return { command: "uninstall", dryRun: false, result: "nothing-to-remove", expect: null, files: first.map((p) => fileReport(p, false)),
      summary: uninstallSummary(first, false), backups: [], warnings: editedWarnings(first) };
  }
  await ensureDir(opts.clientDir);
  return withHooksLock(childPath(opts.clientDir, "hooks.lock"), async () => {
    await deps.beforeCommit?.();
    const plans = await plan();
    if (opts.expect !== null && planSum(opts.command, plans) !== opts.expect) {
      throw new LinkChangedError("The files changed after the preview. Nothing was written; look at the preview again.");
    }
    return opts.command === "install" ? commitInstall(opts, plans, deps) : commitUninstall(opts, plans);
  }, deps.lock);
}

async function commitInstall(opts: LinkOptions, plans: FilePlan[], deps: LinkDeps): Promise<LinkReport> {
  const old = await readState(opts.clientDir);
  const backups: BackupRecord[] = [];
  const counter = { seq: 0 };
  const entries: StateEntry[] = [];
  for (const p of plans) {
    if (p.status === "absent") continue;
    if (p.status === "new" || p.status === "change") {
      for (const d of p.createDirs) await mkdirOwn(d);
      if (p.status === "change" && p.before.bytes) {
        backups.push(await writeBackup(childPath(opts.clientDir, "backups"), backupLabel(p.path), p.before.bytes, p.path, deps.now, counter));
      }
      await atomicWrite(p.path, p.after!, p.mode);
    }
    const kept = old?.find((e) => e.path === p.path)?.createdDirs ?? [];
    const createdDirs = [...kept, ...p.createDirs.filter((d) => !kept.includes(d))];
    entries.push({ target: p.target, path: p.path, sha256: sha(p.wanted ?? p.after!), createdDirs });
  }
  await writeState(opts.clientDir, entries);
  const changed = plans.some((p) => p.status === "new" || p.status === "change");
  return { command: "install", dryRun: false, result: changed ? "installed" : "unchanged", expect: null,
    files: plans.map((p) => fileReport(p, false)), summary: installSummary(plans, false),
    backups: backups.map((b) => b.path), warnings: editedWarnings(plans) };
}

async function commitUninstall(opts: LinkOptions, plans: FilePlan[]): Promise<LinkReport> {
  for (const p of plans) {
    if (p.status === "delete") {
      // Ponowny odczyt tuż przed usunięciem: plik nadal ma bajty z planu.
      const now = await probe(p.path, p.target);
      if (now.bytes === null || !p.before.bytes || !now.bytes.equals(p.before.bytes)) {
        throw new LinkChangedError(`${p.path} changed while modularOS was removing it. Nothing more was removed.`);
      }
      await unlink(p.path);
    }
    for (const d of p.removeDirs) await rmdirIfEmpty(d);
  }
  await unlink(childPath(opts.clientDir, STATE_FILE)).catch((e) => { if (errCode(e) !== "ENOENT") throw e; });
  const removed = plans.some((p) => p.status === "delete");
  return { command: "uninstall", dryRun: false, result: removed ? "uninstalled" : "nothing-to-remove", expect: null,
    files: plans.map((p) => fileReport(p, false)), summary: uninstallSummary(plans, false), backups: [],
    warnings: editedWarnings(plans) };
}

// ── Status ────────────────────────────────────────────────────────────────────────────────

async function linkStatus(opts: LinkOptions): Promise<LinkReport> {
  const paths = linkPaths(opts.home, opts.claudeDir);
  const state = await readState(opts.clientDir);
  const files: LinkFileReport[] = [];
  for (const target of ["command", "note"] as LinkTarget[]) {
    const path = paths[target];
    const mode = target === "command" ? COMMAND_MODE : NOTE_MODE;
    const before = await probe(path, target);
    let wanted: Buffer | null = null;
    if (target === "note") wanted = Buffer.from(NOTE_TEXT, "utf8");
    else if (opts.app !== null) { try { wanted = Buffer.from(commandText(appCandidate(checkApp(opts.app))), "utf8"); } catch { wanted = null; } }
    const recorded = state?.find((e) => e.path === path)?.sha256 ?? null;
    let st: LinkFileState;
    if (target === "note" && before.kind === "absent" && !(await isDir(opts.claudeDir))) st = "not-needed";
    else if (before.kind === "absent") st = "missing";
    else if (before.kind !== "ours") st = "foreign";
    else {
      const current = wanted !== null ? before.bytes!.equals(wanted) : recorded !== null && sha(before.bytes!) === recorded;
      st = current && before.mode === mode ? "installed" : "outdated";
    }
    const status: LinkFileStatus = st === "installed" ? "unchanged" : st === "outdated" || st === "foreign" ? "change" : "absent";
    files.push({ ...fileReport({ target, path, mode, before, after: before.bytes, status, createDirs: [], removeDirs: [], edited: false }, false, st) });
  }
  const states = files.map((f) => f.state).filter((s) => s !== "not-needed");
  const result: LinkResult = states.includes("foreign") ? "broken"
    : states.every((s) => s === "installed") ? "ok"
      : states.every((s) => s === "missing") ? "not-installed" : "outdated";
  const summary = {
    ok: "The modularos command and the note are installed.",
    broken: "Another program's file is where modularOS puts its command or note.",
    "not-installed": "The modularos command and the note are not installed.",
    outdated: "The modularos command or the note is missing or from an older modularOS.",
  }[result as "ok" | "broken" | "not-installed" | "outdated"];
  return { command: "status", dryRun: false, result, expect: null, files, summary, backups: [], warnings: [] };
}

// ── Refresh ───────────────────────────────────────────────────────────────────────────────

/** Plan `refresh`: co leży pod ścieżką polecenia i czy to nasz plik bez ręcznych zmian (suma ze stanu albo szablon
 *  poza linią kandydata). `edited` = znacznik w drugiej linii jest, ale treść zmieniła osoba. */
async function refreshPlan(opts: LinkOptions, app: string) {
  const path = linkPaths(opts.home, opts.claudeDir).command;
  const before = await probe(path, "command");
  const state = await readState(opts.clientDir);
  const recorded = state?.find((e) => e.target === "command" && e.path === path)?.sha256 ?? null;
  const plain = before.kind === "ours" || before.kind === "foreign";
  const bySum = plain && recorded !== null && sha(before.bytes!) === recorded;
  const ours = plain && (bySum || (before.kind === "ours" && matchesCommandTemplate(before.bytes!)));
  const edited = before.kind === "ours" && !ours;
  const wanted = Buffer.from(commandText(appCandidate(app)), "utf8");
  const same = ours && before.bytes!.equals(wanted) && before.mode === COMMAND_MODE;
  return { path, before, state, ours, edited, wanted, same };
}

const EDITED_SUMMARY = "The modularos command was changed by hand, so it was left as it is.";

function refreshReport(result: LinkResult, path: string, before: Probe, after: Buffer | null, summary: string, edited = false): LinkReport {
  const status: LinkFileStatus = result === "refreshed" ? "change" : before.bytes === null ? "absent" : "unchanged";
  const plan: FilePlan = { target: "command", path, mode: COMMAND_MODE, before, after: after ?? before.bytes, status,
    createDirs: [], removeDirs: [], edited };
  return { command: "refresh", dryRun: false, result, expect: null, files: [fileReport(plan, false)], summary, backups: [],
    warnings: editedWarnings([plan]) };
}

/** `refresh --app <abs>`: skrypt (`refreshCommand`), potem notka (`refreshNote`); wynik `refreshed` (albo `preview`),
 *  gdy którykolwiek plik się zmienił, inaczej wynik skryptu. Raport ma plik skryptu i, gdy coś się z nią dzieje,
 *  plik notki. */
async function runRefresh(opts: LinkOptions, deps: LinkDeps): Promise<LinkReport> {
  const cmd = await refreshCommand(opts, deps);
  const note = await refreshNote(opts, deps);
  if (note === null) return cmd;
  const changed = note.result === "refreshed" || note.result === "preview";
  const result: LinkResult = changed ? (opts.dryRun ? "preview" : "refreshed") : cmd.result;
  return { ...cmd, result, dryRun: opts.dryRun, files: [...cmd.files, ...note.files], summary: `${cmd.summary} ${note.summary}`,
    warnings: [...cmd.warnings, ...note.warnings] };
}

/** Notka przy `refresh`: obecna treść zamiast wcześniejszej własnej bez ręcznych zmian. `null` = nic do powiedzenia
 *  (brak notki, cudza, dowiązanie, już obecna treść). Niczego nie zakłada. */
async function refreshNote(opts: LinkOptions, deps: LinkDeps): Promise<LinkReport | null> {
  const path = linkPaths(opts.home, opts.claudeDir).note;
  const wanted = Buffer.from(NOTE_TEXT, "utf8");
  const plan = async () => {
    const before = await probe(path, "note");
    const state = await readState(opts.clientDir);
    const own = before.kind === "ours" && (await dirKind(dirname(path))) === "dir";
    const current = own && before.bytes!.equals(wanted);
    return { before, state, own, current, ours: own && !current && untouchedNote(path, before.bytes!, state) };
  };
  const report = (result: LinkResult, before: Probe, after: Buffer | null, summary: string, edited = false): LinkReport => {
    const p: FilePlan = { target: "note", path, mode: NOTE_MODE, before, after: after ?? before.bytes,
      status: result === "refreshed" || result === "preview" ? "change" : "unchanged", createDirs: [], removeDirs: [], edited };
    return { command: "refresh", dryRun: opts.dryRun, result, expect: null, files: [fileReport(p, opts.dryRun)], summary,
      backups: [], warnings: editedWarnings([p]) };
  };
  const first = await plan();
  if (!first.own || first.current) return null;
  if (!first.ours) return report("skipped", first.before, null, "The note for Claude was changed by hand, so it was left as it is.", true);
  if (opts.dryRun) return report("preview", first.before, wanted, "Would update the note for Claude. Nothing was written.");
  await ensureDir(opts.clientDir);
  return withHooksLock(childPath(opts.clientDir, "hooks.lock"), async () => {
    await deps.beforeCommit?.();
    const p = await plan();
    // Drugie sprawdzenie pod blokadą: notka mogła się zmienić między pierwszym odczytem a zapisem.
    if (!p.own || p.current || !p.ours || !p.before.bytes!.equals(first.before.bytes!)) {
      return report("skipped", p.before, null, "The note for Claude changed meanwhile, so it was left as it is.", p.own && !p.current && !p.ours);
    }
    await atomicWrite(path, wanted, NOTE_MODE);
    if (p.state !== null && p.state.some((e) => e.target === "note" && e.path === path)) {
      await writeState(opts.clientDir, p.state.map((e) => e.target === "note" && e.path === path ? { ...e, sha256: sha(wanted) } : e));
    }
    return report("refreshed", p.before, wanted, "The note for Claude is up to date.");
  }, deps.lock);
}

/** Skrypt przy `refresh`: pierwszy kandydat w naszym skrypcie = działający pakiet. Niczego nie zakłada (bez pliku,
 *  przy cudzym pliku i przy tymczasowej kopii pakietu — bez zapisu). */
async function refreshCommand(opts: LinkOptions, deps: LinkDeps): Promise<LinkReport> {
  const app = checkApp(opts.app);
  const first = await refreshPlan(opts, app);
  if (isTranslocated(app)) {
    return refreshReport("skipped", first.path, first.before, null, "modularOS runs from a temporary copy, so the modularos command was left as it is.");
  }
  if (first.before.kind === "absent") return refreshReport("not-installed", first.path, first.before, null, "The modularos command is not installed, so nothing was added.");
  if (first.edited) return refreshReport("skipped", first.path, first.before, null, EDITED_SUMMARY, true);
  if (!first.ours) return refreshReport("skipped", first.path, first.before, null, "Another program's file is where modularOS puts its command, so it was left alone.");
  if (first.same) return refreshReport("unchanged", first.path, first.before, null, "The modularos command already points to this app.");
  if (opts.dryRun) return { ...refreshReport("refreshed", first.path, first.before, first.wanted, "Would point the modularos command to this app. Nothing was written."), dryRun: true, result: "preview" };
  await ensureDir(opts.clientDir);
  return withHooksLock(childPath(opts.clientDir, "hooks.lock"), async () => {
    await deps.beforeCommit?.();
    const p = await refreshPlan(opts, app);
    // Drugie sprawdzenie pod blokadą: plik mógł się zmienić między pierwszym odczytem a zapisem.
    if (!p.ours || p.same) {
      const r: LinkResult = p.before.kind === "absent" ? "not-installed" : !p.ours ? "skipped" : "unchanged";
      return refreshReport(r, p.path, p.before, null, "The modularos command changed meanwhile, so it was left as it is.", p.edited);
    }
    await atomicWrite(p.path, p.wanted, COMMAND_MODE);
    // Stan (jeśli jest) dostaje nową sumę: Undo nadal rozpozna plik. Bez stanu zostaje rozpoznanie po znaczniku.
    if (p.state !== null && p.state.some((e) => e.target === "command" && e.path === p.path)) {
      await writeState(opts.clientDir, p.state.map((e) => e.target === "command" && e.path === p.path ? { ...e, sha256: sha(p.wanted) } : e));
    }
    return refreshReport("refreshed", p.path, p.before, p.wanted, "The modularos command now points to this app.");
  }, deps.lock);
}
