/** Test różnicowy instalatora hooków: Python ↔ TS na plikach JSON i kodach wyjścia (WP1-C11; spec D5 v2 P7,
 *  §4.4, §7.3, §11.3; K0-15, K0-15b). Jedyny test TS, który uruchamia Pythona (WP1-C10, K0-22c).
 *
 *  Wyrocznia: zamrożony `hooks/install-dock-hooks.py` (IH, do WP4) jako proces `python3 -I -B -X utf8 … --python
 *  /usr/bin/python3` (ta ścieżka jest tylko tekstem w poleceniu, nikt jej nie uruchamia). Naprzeciw: `node dockd.cjs
 *  hooks …` (bundel `MC_DOCKD_BUNDLE` z `scripts/test.mjs`, shim `dock-hook.cjs` obok, `--node <process.execPath>`).
 *  Mapowanie wywołań: IH `--install` ↔ `hooks install`, IH bez trybu (podgląd) ↔ `hooks install --dry-run`,
 *  IH `--uninstall` ↔ `hooks uninstall` (O-1); flagi ścieżek, `--port`, `--codex`, `--force-offline` te same.
 *
 *  Uruchamiany tylko przy użytecznym `python3` (`pythonUsable()` w `scripts/test.mjs` → `MC_TEST_PYTHON3`); bez
 *  niego, poza runnerem albo bez bundla — `skip` z powodem (na czystym Macu `/usr/bin/python3` to zaślepka
 *  Command Line Tools, która przy pierwszym użyciu otwiera okno instalacji).
 *
 *  Piaskownica. Python i TS pracują w TEJ SAMEJ ścieżce (realpath katalogu tymczasowego, `cwd` procesów):
 *  przed każdym przebiegiem drzewo piaskownicy jest odtwarzane bajt w bajt (pliki, tryby, katalogi, dowiązania),
 *  więc klucze `install-state.json`, etykiety kopii (`sha8` pełnej ścieżki) i polecenia shima są porównywalne bez
 *  podmiany ścieżek (mocniej niż „dwie piaskownice + normalizacja ścieżki”). Dzieci dostają minimalne env:
 *  `HOME` w piaskownicy, `MC_DOCK_NOTIFY=0`, `CLAUDE_CONFIG_DIR=""` (TS nie pyta wtedy powłoki logowania i nie
 *  ostrzega — D5-21; IH tej zmiennej nie czyta), bez `MC_DOCK_*` właściciela. Sonda serwera trafia wyłącznie na
 *  serwery `node:http` tego testu (`127.0.0.1`, port efemeryczny — nigdy 47823): „ok” (trasy `/hook/*` +
 *  `terminalDialogs`), „old” (bez pola `hooks`), „404”.
 *
 *  Co porównujemy (§4.4; D5-03 — bez stdout/stderr i bez diffu): kody wyjścia (równe po obu stronach i równe
 *  oczekiwanemu) oraz całe drzewo piaskownicy — bajty i tryby plików (`settings.json`, `settings.local.json`,
 *  `hooks.json`, `install-state.json`, kopie `.bak` i `.bak.path`), tryby katalogów, dowiązania — po normalizacji
 *  WYŁĄCZNIE polecenia shima: `MC_DOCK=2 /usr/bin/python3 <client>/dock-hook.py --observe --agent ` (IH) i
 *  `MC_DOCK=2 /bin/sh <client>/dock-hook.sh --observe --agent ` (TS) → `MC_DOCK=2 <SHIM> --observe --agent `.
 *  Prefiksy są dokładne (ścieżka `<client-dir>` po `absolute()`, cytowanie `shlex.quote`, ucieczki JSON), więc to
 *  ściślej niż leniwe `.+?` ze spec §11.3: inny katalog, inny interpreter albo inne cytowanie zostaje w tekście
 *  i kończy test (`polecenie shima spoza normalizacji`). Kopie zapasowe: nazwa bez znacznika czasu (µs IH vs
 *  ms + licznik TS, O-9), tryb i treść. Pominięte: kopia shima IH (`dock-hook.py`, `dock-hook.sha256`), launcher
 *  TS (`dock-hook.sh`) i ich kopie w `backups/` (O-2), pusty `<client-dir>` po jednej stronie (O-13: TS
 *  zakłada `<dir>` przed blokadą, także przy odmowie i przy odinstalowaniu bez zmian) oraz tryb `<client-dir>`
 *  przy odinstalowaniu, gdy katalogu nie było (O-13: TS 0700 z `ensureDir`, IH tryb z umask jako rodzic
 *  `backups/` — `o13()`; znalezisko WP1-C11).
 *
 *  Scenariusze dla każdego z 13 fixture'ów (§11.3): (1) podgląd (nic nie zapisany po obu stronach) i instalacja,
 *  (2) odinstalowanie po instalacji (+ dane wracają do oryginału bez starych wpisów), (3) przekrój instalatorów
 *  (IH install → TS uninstall i TS install → IH uninstall == IH install → IH uninstall; IH install → TS install
 *  i TS install → IH install → jeden zestaw 13 [+ 6 Codexa], pliki jak po samej instalacji — wycofanie, §7.3),
 *  (4) odmowa przy drugim pełnym zestawie w `settings.local.json` (kod 2; BOM: 3 — precedencja odczytów).
 *  Osobno: odmowy i przypadki brzegowe testów 6–8, 12, 18, 20 z `test-install-dock-hooks.py` (+ BOM w innych
 *  plikach) oraz migracja sprzed S0 bez `install-state.json` (test 22).
 *
 *  Poza testem (świadome różnice, §4.3, K0-15b): liczby i klucze stratne w JS (O-5: `1.0`, `1e3`, klucz `"0"`;
 *  `1e-07`, `1e-05`, `≥1e16` — zapis różni się bajtowo), samotne surogaty (O-10), `NaN`/`Infinity` (O-15).
 *  Pilnuje tego statyczny test fixture'ów na końcu pliku (działa także bez Pythona). */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { chmod, lstat, mkdir, mkdtemp, readFile, readdir, readlink, realpath, rm, symlink, unlink, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import { absolutePath, childPath } from "./install";
import { hasUtf8Bom, parseStrict } from "./json-read";
import { countLegacy, countOursCurrent, planFile, serialize, type JsonObject } from "./plan";
import { shellQuote } from "./shell";
import { claudeGroups } from "./table";

// ── Środowisko (scripts/test.mjs) ─────────────────────────────────────────────────────────

const BUNDLE = process.env.MC_DOCKD_BUNDLE ?? "";
const DAEMON_ROOT = process.env.MC_DAEMON_ROOT ?? "";
/** Ścieżka użytecznego python3 (`pythonUsable()`); pusty napis = nieużyteczny; brak = test spoza runnera. */
const PYTHON = process.env.MC_TEST_PYTHON3;
const INSTALLER = DAEMON_ROOT ? join(DAEMON_ROOT, "hooks/install-dock-hooks.py") : "";
/** Wartość `--python` IH (tylko tekst w poleceniu shima, jak w spec §11.3). */
const PY_IN_COMMAND = "/usr/bin/python3";
const PY_FLAGS = ["-I", "-B", "-X", "utf8"];
const OWNER_PORT = 47823;

function python3InPath(): boolean {
  return (process.env.PATH ?? "").split(delimiter).filter(Boolean).some((d) => existsSync(join(d, "python3")));
}

function skipReason(): string | false {
  if (!BUNDLE || !existsSync(BUNDLE) || !existsSync(join(dirname(BUNDLE), "dock-hook.cjs"))) {
    return "brak MC_DOCKD_BUNDLE z dock-hook.cjs obok (uruchom przez npm run test:daemon)";
  }
  if (!INSTALLER || !existsSync(INSTALLER)) return "brak MC_DAEMON_ROOT z hooks/install-dock-hooks.py (uruchom przez npm run test:daemon)";
  if (PYTHON === undefined) {
    return "brak MC_TEST_PYTHON3 — o użyteczności python3 decyduje pythonUsable() w scripts/test.mjs (uruchom przez npm run test:daemon)";
  }
  if (PYTHON === "") {
    return python3InPath()
      ? "python3 nieużyteczny: /usr/bin/python3 to zaślepka Command Line Tools (xcode-select -p ≠ 0) — pythonUsable() w scripts/test.mjs"
      : "python3 nieużyteczny: brak python3 w PATH — pythonUsable() w scripts/test.mjs";
  }
  return false;
}

const SKIP = skipReason();

// ── Dane fixture'ów (te same co w test-install-dock-hooks.py) ────────────────────────────

const LEGACY = "MC_DESK_BOARD=1 /opt/homebrew/opt/python@3.14/bin/python3.14 /Users/x/.modular-context/dock/dock-hook.py --port 47823";
const legacyGroup = (matcher: string): JsonObject => ({ matcher, hooks: [{ type: "command", command: LEGACY, timeout: 620 }] });
const foreignGroup = (command: string, matcher?: string): JsonObject =>
  matcher === undefined ? { hooks: [{ type: "command", command }] } : { matcher, hooks: [{ type: "command", command }] };

/** Stare wpisy + cudze hooki (grupa mieszana stary+obcy, obce Stop i PreToolUse:Write, inne klucze). */
function foreignFixture(): JsonObject {
  return {
    model: "sonnet",
    permissions: { ask: ["Bash"] },
    hooks: {
      Stop: [foreignGroup("obcy-stop")],
      PreToolUse: [
        foreignGroup("obcy-guard", "Write"),
        { matcher: "AskUserQuestion|ExitPlanMode", hooks: [
          { type: "command", command: "obcy-ask", timeout: 3 },
          { type: "command", command: LEGACY, timeout: 620 }] },
      ],
      PermissionRequest: [legacyGroup("*")],
    },
    env: { FOO: "1" },
  };
}

/** `foreignFixture` bez starych wpisów — stan, do którego wraca odinstalowanie. */
function foreignCleaned(): JsonObject {
  const data = foreignFixture();
  const hooks = data.hooks as Record<string, JsonObject[]>;
  hooks.PreToolUse[1].hooks = [{ type: "command", command: "obcy-ask", timeout: 3 }];
  delete hooks.PermissionRequest;
  return data;
}

const dump = (data: unknown): Buffer => serialize(data); // IH `dump`/`serialize`: wcięcie 2 + "\n"
const BOM = Buffer.from([0xef, 0xbb, 0xbf]);
const toBytes = (v: string | Buffer): Buffer => (typeof v === "string" ? Buffer.from(v, "utf8") : v);

const EMPTY_EVENT = { model: "x", hooks: { Stop: [], PreToolUse: [foreignGroup("obcy", "W")] } };
const PRE_S0_ORIGINAL = { model: "x", hooks: { PreToolUse: [foreignGroup("obcy", "Write")] } };
const LEGACY_ONLY = { model: "x", hooks: { PermissionRequest: [legacyGroup("*")], Stop: [foreignGroup("obcy-stop")] } };
const CODEX_FOREIGN = { hooks: { Stop: [foreignGroup("obcy-codex")] } };
const DOTS = { model: "x", hooks: { Stop: [foreignGroup("obcy")] } };

// ── Piaskownica ───────────────────────────────────────────────────────────────────────────

interface Paths { claude: string; local: string; codex: string; client: string }

interface Layout {
  /** realpath katalogu tymczasowego = `cwd` obu instalatorów. */
  root: string;
  home: string;
  /** Ścieżki fizyczne względem `root` (odczyt drzewa, wyłączenia). */
  phys: Paths;
  /** Wartości flag dla obu instalatorów (absolutne albo względne do `root`). */
  flags: Paths;
  /** `<client-dir>` tak, jak go widzą oba instalatory (IH `absolute()` = `absolutePath`). */
  clientAbs: string;
}

interface Fixture {
  name: string;
  /** Podkatalog, w którym leży cały układ (ścieżka ze spacją). */
  base?: string;
  /** Flagi ścieżek (domyślnie absolutne; układ jak `Sandbox` z test-install-dock-hooks.py). */
  flags?: Paths;
  /** Pliki startowe względem układu (`claude/settings.json`, …); katalog `claude/` istnieje zawsze. */
  files?: Record<string, string | Buffer>;
  dirs?: ReadonlyArray<string>;
  /** Stan startowy = instalacja tabelą sprzed S0 wykonana przez IH (jak `_install_pre_s0`); `no-state` = potem
   *  usunięty `install-state.json` (test 22). */
  preS0?: "state" | "no-state";
  codex?: boolean;
  /** Flaga `--codex` przy odinstalowaniu (domyślnie jak `codex`). */
  uninstallCodex?: boolean;
  /** Kod podglądu, instalacji i odinstalowania (domyślnie 0); scenariusz 4: domyślnie 2. */
  code?: number;
  /** Dane plików (względem układu) po instalacji i odinstalowaniu; `null` = pliku nie ma. */
  restores?: Record<string, unknown>;
}

async function makeLayout(t: TestContext, spec: Pick<Fixture, "base" | "flags" | "files" | "dirs">): Promise<Layout> {
  const root = await realpath(await mkdtemp(join(tmpdir(), "mc-parity-")));
  t.after(() => rm(root, { recursive: true, force: true }));
  const rel = (p: string) => (spec.base ? `${spec.base}/${p}` : p);
  const phys: Paths = { claude: rel("claude/settings.json"), local: rel("claude/settings.local.json"), codex: rel("codex/hooks.json"), client: rel("client") };
  const flags: Paths = spec.flags ?? {
    claude: join(root, phys.claude), local: join(root, phys.local), codex: join(root, phys.codex), client: join(root, phys.client),
  };
  const home = join(root, "home");
  for (const d of ["claude", ...(spec.dirs ?? [])]) await mkdir(join(root, rel(d)), { recursive: true });
  for (const [k, v] of Object.entries(spec.files ?? {})) await putFile(join(root, rel(k)), toBytes(v));
  return { root, home, phys, flags, clientAbs: absolutePath(flags.client, { cwd: root, home }) };
}

/** Plik startowy z trybem 0644 (instalatory mają go zapisać jako 0600). */
async function putFile(path: string, bytes: Buffer): Promise<void> {
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, bytes);
  await chmod(path, 0o644);
}

// ── Drzewo piaskownicy: odczyt i odtworzenie ─────────────────────────────────────────────

type Entry =
  | { kind: "dir"; mode: number }
  | { kind: "file"; mode: number; bytes: Buffer }
  | { kind: "link"; target: string };
/** Ścieżka względem `root` → wpis. */
type Tree = Map<string, Entry>;

async function readTree(root: string): Promise<Tree> {
  const out: Tree = new Map();
  const walk = async (rel: string): Promise<void> => {
    for (const name of (await readdir(rel ? join(root, rel) : root)).sort()) {
      const r = rel ? `${rel}/${name}` : name;
      const p = join(root, r);
      const st = await lstat(p);
      if (st.isSymbolicLink()) {
        out.set(r, { kind: "link", target: await readlink(p) });
      } else if (st.isDirectory()) {
        out.set(r, { kind: "dir", mode: st.mode & 0o777 });
        await walk(r);
      } else {
        out.set(r, { kind: "file", mode: st.mode & 0o777, bytes: await readFile(p) });
      }
    }
  };
  await walk("");
  return out;
}

/** Odtwarza drzewo w `root` (czyści katalog; tryby katalogów po zapisie zawartości). */
async function writeTree(root: string, tree: Tree): Promise<void> {
  await rm(root, { recursive: true, force: true });
  await mkdir(root, { mode: 0o700 });
  const keys = [...tree.keys()].sort(); // rodzic przed dziećmi (rodzic jest prefiksem)
  for (const k of keys) {
    const e = tree.get(k) as Entry;
    const p = join(root, k);
    if (e.kind === "dir") await mkdir(p);
    else if (e.kind === "file") await writeFile(p, e.bytes);
    else await symlink(e.target, p);
  }
  for (const k of keys.reverse()) {
    const e = tree.get(k) as Entry;
    if (e.kind !== "link") await chmod(join(root, k), e.mode);
  }
}

// ── Normalizacja i porównanie ─────────────────────────────────────────────────────────────

const SHIM = "MC_DOCK=2 <SHIM> --observe --agent ";
const LEFTOVER_RE = /"MC_DOCK=2 (?!<SHIM> --observe --agent )/;
/** Znacznik czasu kopii: `YYYYMMDDTHHMMSS.ffffffZ` (IH: µs, TS: ms + 3 cyfry licznika, O-9). */
const STAMP_RE = /-\d{8}T\d{6}\.\d{6}Z\.bak(?=(?:\.path)?$)/;
const SHIM_BACKUP_RE = /^dock-hook\.(?:py|sh)-[0-9a-f]{8}-/;
const OWN_SHIM_FILES = ["dock-hook.py", "dock-hook.sha256", "dock-hook.sh"];

/** Dokładne prefiksy polecenia shima obu instalatorów, w postaci z pliku JSON (ucieczki jak `json.dumps`). */
function shimPrefixes(box: Layout): string[] {
  const py = `MC_DOCK=2 ${shellQuote(PY_IN_COMMAND)} ${shellQuote(childPath(box.clientAbs, "dock-hook.py"))} --observe --agent `;
  const ts = `MC_DOCK=2 /bin/sh ${shellQuote(childPath(box.clientAbs, "dock-hook.sh"))} --observe --agent `;
  return [py, ts].map((p) => JSON.stringify(p).slice(1, -1));
}

function fileText(bytes: Buffer): string {
  const text = bytes.toString("utf8");
  return Buffer.from(text, "utf8").equals(bytes) ? text : `base64:${bytes.toString("base64")}`;
}

function entryText(e: Entry, prefixes: ReadonlyArray<string> | null, rel: string): string {
  if (e.kind === "dir") return `dir ${e.mode.toString(8)}`;
  if (e.kind === "link") return `link → ${e.target}`;
  let text = fileText(e.bytes);
  if (prefixes) {
    for (const p of prefixes) text = text.split(p).join(SHIM);
    assert.doesNotMatch(text, LEFTOVER_RE, `${rel}: polecenie shima spoza normalizacji (inny interpreter, katalog albo cytowanie)`);
  }
  return `file ${e.mode.toString(8)} ${text}`;
}

interface View { entries: Record<string, string>; backups: string[] }

interface ViewOptions {
  /** `false`: bez katalogu `backups/` i kopii. */
  backups?: boolean;
  /** `false`: tryb `<client-dir>` pominięty — odinstalowanie, gdy katalogu nie było (`o13`). */
  clientMode?: boolean;
}

/** Drzewo do porównania (opis na górze pliku): bez kopii shima/launchera, kopie bez znacznika czasu, polecenie
 *  shima znormalizowane, pusty `<client-dir>` pominięty (O-13). */
function view(tree: Tree, box: Layout, opts: ViewOptions = {}): View {
  const prefixes = shimPrefixes(box);
  const client = box.phys.client;
  const backupsDir = `${client}/backups`;
  const own = new Set(OWN_SHIM_FILES.map((n) => `${client}/${n}`));
  const entries: Record<string, string> = {};
  const backups: string[] = [];
  for (const [rel, e] of tree) {
    if (own.has(rel)) continue;
    if (rel === backupsDir || rel.startsWith(`${backupsDir}/`)) {
      if (opts.backups === false) continue;
      const name = rel.slice(backupsDir.length + 1);
      if (rel !== backupsDir && !name.includes("/")) {
        if (!SHIM_BACKUP_RE.test(name)) backups.push(`${name.replace(STAMP_RE, "-<czas>.bak")} ${entryText(e, prefixes, rel)}`);
        continue;
      }
    }
    entries[rel] = entryText(e, prefixes, rel);
  }
  if (entries[client] !== undefined && !Object.keys(entries).some((k) => k.startsWith(`${client}/`))) delete entries[client];
  if (opts.clientMode === false && entries[client] !== undefined) entries[client] = "dir (tryb pominięty: O-13)";
  return { entries, backups: backups.sort() };
}

/** O-13 a tryb katalogu: odinstalowanie, gdy `<client-dir>` nie istniał — TS zakłada go przed blokadą przez
 *  `ensureDir` (0700), IH dopiero przy pierwszej kopii jako rodzica `backups/` (`mkdir(parents=True)`, tryb
 *  z umask, zwykle 0755). Instalacja zakłada `<client-dir>` po obu stronach jako 0700 i jest porównywana. */
function o13(start: Tree, box: Layout, call: Call): ViewOptions {
  return { clientMode: !(call.op === "uninstall" && !start.has(box.phys.client)) };
}

/** Drzewo bez żadnych wyłączeń i normalizacji („nic nie zapisano” w podglądzie). */
function rawView(tree: Tree): Record<string, string> {
  return Object.fromEntries([...tree].map(([rel, e]) => [rel, entryText(e, null, rel)]));
}

function assertSameTree(a: Tree, b: Tree, box: Layout, message: string, opts?: ViewOptions): void {
  assert.deepStrictEqual(view(a, box, opts), view(b, box, opts), message);
}

function fileData(tree: Tree, rel: string): unknown {
  const e = tree.get(rel);
  assert.ok(e !== undefined && e.kind === "file", `${rel}: brak pliku`);
  return JSON.parse(e.bytes.toString("utf8"));
}

/** Jeden zestaw: 13 naszych wpisów Claude bez starych `MC_DESK_BOARD` (+ 6 Codexa przy `--codex`). */
function assertOneSet(tree: Tree, box: Layout, fx: Fixture, label: string): void {
  const claude = fileData(tree, box.phys.claude);
  assert.equal(countOursCurrent(claude), 13, `${label}: Claude ma ${countOursCurrent(claude)} naszych wpisów zamiast 13`);
  assert.equal(countLegacy(claude), 0, `${label}: zostały stare wpisy MC_DESK_BOARD`);
  if (fx.codex) assert.equal(countOursCurrent(fileData(tree, box.phys.codex)), 6, `${label}: Codex bez 6 naszych wpisów`);
}

function assertRestores(tree: Tree, fx: Fixture): void {
  for (const [rel, data] of Object.entries(fx.restores ?? {})) {
    const p = fx.base ? `${fx.base}/${rel}` : rel;
    if (data === null) {
      assert.equal(tree.get(p), undefined, `${p}: plik utworzony przez instalator powinien zniknąć po odinstalowaniu`);
      continue;
    }
    assert.equal(JSON.stringify(fileData(tree, p)), JSON.stringify(data), `${p}: odinstalowanie nie przywróciło danych (z kolejnością kluczy)`);
  }
}

// ── Przebiegi instalatorów ────────────────────────────────────────────────────────────────

type ServerKind = "ok" | "old" | "404";
type Ports = Record<ServerKind, number>;
type Op = "install" | "preview" | "uninstall";
type Side = "py" | "ts";

interface Call {
  op: Op;
  codex?: boolean;
  forceOffline?: boolean;
  /** `swap`: `settings.local.json` jako plik zapisu, `settings.json` jako „local” (test 6); `local-only`:
   *  `settings.local.json` w obu flagach (test 7). */
  roles?: "swap" | "local-only";
  /** Port jako napis (`70000` = zły argument); domyślnie port serwera `server`. */
  port?: string;
  server?: ServerKind;
}

interface Proc { code: number; stdout: string; stderr: string }
interface Run extends Proc { side: Side; tree: Tree }

function childEnv(box: Layout): NodeJS.ProcessEnv {
  return {
    PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: box.home, LANG: "en_US.UTF-8", TMPDIR: tmpdir(), MC_DOCK_NOTIFY: "0",
    // Pusty CLAUDE_CONFIG_DIR: `dockd hooks` nie uruchamia powłoki logowania (`loginShellVar`) i nie ostrzega (D5-21).
    CLAUDE_CONFIG_DIR: "",
  };
}

function spawnRun(file: string, args: ReadonlyArray<string>, cwd: string, env: NodeJS.ProcessEnv): Promise<Proc> {
  return new Promise((resolve) => {
    execFile(file, [...args], { cwd, env, timeout: 30_000, maxBuffer: 8 * 1024 * 1024 }, (error, stdout, stderr) => {
      const raw = error === null ? 0 : (error as { code?: unknown }).code;
      const code = typeof raw === "number" ? raw : -1;
      resolve({ code, stdout: String(stdout), stderr: code === -1 && error ? `${String(stderr)}[${error.message}]` : String(stderr) });
    });
  });
}

/** Flagi wspólne obu instalatorów. */
function commonFlags(box: Layout, call: Call, ports: Ports): string[] {
  const f = box.flags;
  const claude = call.roles ? f.local : f.claude;
  const local = call.roles === "swap" ? f.claude : f.local;
  return [
    "--claude-settings", claude, "--claude-local-settings", local, "--codex-hooks", f.codex, "--client-dir", f.client,
    "--port", call.port ?? String(ports[call.server ?? "ok"]),
    ...(call.codex ? ["--codex"] : []), ...(call.forceOffline ? ["--force-offline"] : []),
  ];
}

const PY_MODE: Readonly<Record<Op, ReadonlyArray<string>>> = { install: ["--install"], preview: [], uninstall: ["--uninstall"] };

function pyArgs(box: Layout, call: Call, ports: Ports): string[] {
  return [...PY_MODE[call.op], ...commonFlags(box, call, ports), "--python", PY_IN_COMMAND];
}

function tsArgs(box: Layout, call: Call, ports: Ports): string[] {
  const install = call.op !== "uninstall";
  return ["hooks", install ? "install" : "uninstall", ...(call.op === "preview" ? ["--dry-run"] : []), ...commonFlags(box, call, ports),
    ...(install ? ["--node", process.execPath] : [])];
}

/** Odtwarza `from` w piaskownicy, uruchamia jeden instalator i zwraca kod oraz drzewo po przebiegu. */
async function step(box: Layout, from: Tree, side: Side, call: Call, ports: Ports): Promise<Run> {
  await writeTree(box.root, from);
  const proc = side === "py"
    ? await spawnRun(PYTHON as string, [...PY_FLAGS, INSTALLER, ...pyArgs(box, call, ports)], box.root, childEnv(box))
    : await spawnRun(process.execPath, [BUNDLE, ...tsArgs(box, call, ports)], box.root, childEnv(box));
  return { side, ...proc, tree: await readTree(box.root) };
}

const output = (r: Run) => `\n--- ${r.side === "py" ? "IH (Python)" : "TS"}: kod ${r.code}\n${r.stdout}${r.stderr}`;

function assertCode(r: Run, expected: number, label: string): void {
  assert.equal(r.code, expected, `${label}: kod ${r.code} ≠ ${expected}${output(r)}`);
}

function assertCodes(py: Run, ts: Run, expected: number, label: string): void {
  assert.equal(py.code, ts.code, `${label}: różne kody wyjścia${output(py)}${output(ts)}`);
  assertCode(py, expected, label);
}

/** IH z tabelą sprzed S0 (`PreToolUse` Ask|Plan → decide) w procesie Pythona — jak `_install_pre_s0`. */
const PRE_S0_PY = [
  "import importlib.util, sys",
  "spec = importlib.util.spec_from_file_location('installer', sys.argv[1])",
  "m = importlib.util.module_from_spec(spec)",
  "spec.loader.exec_module(m)",
  "m.CLAUDE_TABLE = [('PreToolUse', 'AskUserQuestion|ExitPlanMode', 'decide', 620)] + list(m.CLAUDE_TABLE)",
  "sys.exit(m.main(sys.argv[2:]))",
].join("\n");

async function installPreS0(box: Layout, fx: Fixture, ports: Ports): Promise<void> {
  const args = [...PY_FLAGS, "-c", PRE_S0_PY, INSTALLER, ...pyArgs(box, { op: "install", forceOffline: true }, ports)];
  const r = await spawnRun(PYTHON as string, args, box.root, childEnv(box));
  assert.equal(r.code, 0, `instalacja sprzed S0 (IH): kod ${r.code}\n${r.stdout}${r.stderr}`);
  const data = JSON.parse(await readFile(join(box.root, box.phys.claude), "utf8")) as JsonObject;
  assert.equal(countOursCurrent(data), 14, "instalacja sprzed S0 ma 14 wpisów (z PreToolUse Ask|Plan)");
  if (fx.preS0 === "no-state") await unlink(join(box.root, box.phys.client, "install-state.json"));
}

/** Drugi pełny zestaw naszych wpisów (jak test 8). */
function secondSet(box: Pick<Layout, "clientAbs">, port: number): Buffer {
  return serialize(planFile({}, claudeGroups(port, childPath(box.clientAbs, "dock-hook.sh"))));
}

// ── Serwery tablicy dla sondy (`GET /api/health`, `GET /api/capabilities`) ───────────────

const RESPONSES: Readonly<Record<ServerKind, (path: string) => [number, string]>> = {
  ok: (path) => (path === "/api/health" ? [200, '{"ok": true, "hooks": {"observed": 0}}']
    : path === "/api/capabilities" ? [200, '{"ok": true, "controlBridge": {"protocol": 1, "terminalDialogs": true}}'] : [404, "Not found"]),
  old: () => [200, '{"ok": true, "pending": 0}'],
  "404": () => [404, "Not found"],
};

async function servers(t: TestContext): Promise<Ports> {
  const ports: Partial<Ports> = {};
  for (const kind of Object.keys(RESPONSES) as ServerKind[]) {
    const server = createServer((req, res) => {
      const [status, body] = RESPONSES[kind](req.url ?? "");
      res.writeHead(status, { "Content-Type": "application/json", Connection: "close" });
      res.end(body);
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => new Promise<void>((resolve) => { server.closeAllConnections(); server.close(() => resolve()); }));
    const port = (server.address() as AddressInfo).port;
    assert.notEqual(port, OWNER_PORT, "port demona właściciela");
    ports[kind] = port;
  }
  return ports as Ports;
}

// ── 13 fixture'ów × 4 scenariusze ─────────────────────────────────────────────────────────

const FIXTURES: ReadonlyArray<Fixture> = [
  { name: "czysty: brak pliku ustawień (--codex; katalog Codexa zakłada instalator)", codex: true,
    restores: { "claude/settings.json": null, "codex/hooks.json": null } },
  { name: "foreignFixture: stare wpisy MC_DESK_BOARD i cudze hooki", files: { "claude/settings.json": dump(foreignFixture()) },
    restores: { "claude/settings.json": foreignCleaned() } },
  { name: '{"model":"opus"}', files: { "claude/settings.json": '{"model": "opus"}\n' }, restores: { "claude/settings.json": { model: "opus" } } },
  { name: "{}", files: { "claude/settings.json": "{}" }, restores: { "claude/settings.json": {} } },
  { name: '{"hooks":{}}', files: { "claude/settings.json": '{"hooks":{}}' }, restores: { "claude/settings.json": { hooks: {} } } },
  { name: "puste zdarzenie i cudze PreToolUse", files: { "claude/settings.json": dump(EMPTY_EVENT) },
    restores: { "claude/settings.json": EMPTY_EVENT } },
  { name: "instalacja sprzed S0 (PreToolUse Ask|Plan, rekord install-state.json)", files: { "claude/settings.json": dump(PRE_S0_ORIGINAL) },
    preS0: "state", restores: { "claude/settings.json": PRE_S0_ORIGINAL } },
  { name: "stary wpis MC_DESK_BOARD w pliku zapisu", files: { "claude/settings.json": dump(LEGACY_ONLY) },
    restores: { "claude/settings.json": { model: "x", hooks: { Stop: [foreignGroup("obcy-stop")] } } } },
  { name: "Codex z cudzym Stop (--codex; odinstalowanie bez --codex)", codex: true, uninstallCodex: false,
    files: { "claude/settings.json": '{"model": "opus"}\n', "codex/hooks.json": dump(CODEX_FOREIGN) },
    restores: { "claude/settings.json": { model: "opus" }, "codex/hooks.json": CODEX_FOREIGN } },
  { name: "plik z \\r\\n", files: { "claude/settings.json": '{\r\n  "model": "x",\r\n  "hooks": {\r\n    "Stop": []\r\n  }\r\n}\r\n' },
    restores: { "claude/settings.json": { model: "x", hooks: { Stop: [] } } } },
  { name: "ścieżka ze spacją, apostrofem i znakiem spoza ASCII (--codex)", base: "a b'ł", codex: true,
    files: { "claude/settings.json": dump({ model: "x" }) }, restores: { "claude/settings.json": { model: "x" }, "codex/hooks.json": null } },
  { name: "ścieżki z ./, ../ i // względem cwd (--codex)", codex: true,
    flags: { claude: "claude/./sub/../settings.json", local: "./claude/settings.local.json", codex: "codex//hooks.json", client: "x/../client" },
    dirs: ["claude/sub", "x"], files: { "claude/settings.json": dump(DOTS) },
    restores: { "claude/settings.json": DOTS, "codex/hooks.json": null } },
  { name: "plik z BOM (kod 3 po obu stronach)", files: { "claude/settings.json": Buffer.concat([BOM, Buffer.from('{"model": "x"}\n')]) }, code: 3 },
];

/** Migracja sprzed S0 bez `install-state.json` (test 22) — ten sam przebieg co fixture'y. */
const PRE_S0_NO_STATE: Fixture = {
  name: "migracja sprzed S0 bez install-state.json", files: { "claude/settings.json": dump({ model: "x" }) }, preS0: "no-state",
  restores: { "claude/settings.json": { model: "x" } },
};

async function parityFlow(t: TestContext, fx: Fixture, ports: Ports): Promise<void> {
  const box = await makeLayout(t, fx);
  if (fx.preS0) await installPreS0(box, fx, ports);
  const t0 = await readTree(box.root);
  const code = fx.code ?? 0;
  const install: Call = { op: "install", codex: fx.codex };
  const uninstall: Call = { op: "uninstall", codex: fx.uninstallCodex ?? fx.codex };
  let tp1: Tree = t0;
  let ts1: Tree = t0;
  let tp2: Tree = t0;
  let done = 0;
  const after = (n: number) => (done >= n ? {} : { skip: `etap ${n} nie przeszedł` });

  await t.test("1 · podgląd i instalacja: IH ↔ TS", async () => {
    const pyPreview = await step(box, t0, "py", { ...install, op: "preview" }, ports);
    const tsPreview = await step(box, t0, "ts", { ...install, op: "preview" }, ports);
    assertCodes(pyPreview, tsPreview, code, "podgląd");
    assert.deepStrictEqual(rawView(pyPreview.tree), rawView(t0), "podgląd IH coś zapisał");
    assert.deepStrictEqual(rawView(tsPreview.tree), rawView(t0), "podgląd TS (--dry-run) coś zapisał");
    const py = await step(box, t0, "py", install, ports);
    const ts = await step(box, t0, "ts", install, ports);
    assertCodes(py, ts, code, "instalacja");
    assertSameTree(py.tree, ts.tree, box, "instalacja: pliki po IH ≠ po TS");
    if (code === 0) {
      assertOneSet(py.tree, box, fx, "instalacja IH");
      assertOneSet(ts.tree, box, fx, "instalacja TS");
    } else {
      assertSameTree(py.tree, t0, box, "odmowa instalacji coś zapisała");
    }
    tp1 = py.tree;
    ts1 = ts.tree;
    done = 1;
  });

  await t.test("2 · odinstalowanie po instalacji: IH ↔ TS", after(1), async () => {
    const py = await step(box, tp1, "py", uninstall, ports);
    const ts = await step(box, ts1, "ts", uninstall, ports);
    assertCodes(py, ts, code, "odinstalowanie");
    assertSameTree(py.tree, ts.tree, box, "odinstalowanie: pliki po IH ≠ po TS", o13(tp1, box, uninstall));
    if (code === 0) assertRestores(py.tree, fx);
    else assertSameTree(py.tree, t0, box, "odmowa odinstalowania coś zapisała");
    tp2 = py.tree;
    done = 2;
  });

  await t.test("3 · przekrój instalatorów (wycofanie, spec §7.3)", after(2), async () => {
    const pyTs = await step(box, tp1, "ts", uninstall, ports);
    assertCode(pyTs, code, "IH install → TS uninstall");
    assertSameTree(pyTs.tree, tp2, box, "IH install → TS uninstall ≠ IH install → IH uninstall", o13(tp1, box, uninstall));
    const tsPy = await step(box, ts1, "py", uninstall, ports);
    assertCode(tsPy, code, "TS install → IH uninstall");
    assertSameTree(tsPy.tree, tp2, box, "TS install → IH uninstall ≠ IH install → IH uninstall", o13(tp1, box, uninstall));
    const pyThenTs = await step(box, tp1, "ts", install, ports);
    assertCode(pyThenTs, code, "IH install → TS install");
    if (code === 0) assertOneSet(pyThenTs.tree, box, fx, "IH install → TS install");
    assertSameTree(pyThenTs.tree, tp1, box, "IH install → TS install: pliki inne niż po samej instalacji", { backups: false });
    const tsThenPy = await step(box, ts1, "py", install, ports);
    assertCode(tsThenPy, code, "TS install → IH install");
    if (code === 0) assertOneSet(tsThenPy.tree, box, fx, "TS install → IH install");
    assertSameTree(tsThenPy.tree, ts1, box, "TS install → IH install: pliki inne niż po samej instalacji", { backups: false });
    done = 3;
  });

  await t.test("4 · odmowa: drugi pełny zestaw w settings.local.json", async () => {
    const start = new Map(t0);
    start.set(box.phys.local, { kind: "file", mode: 0o644, bytes: secondSet(box, ports.ok) });
    const py = await step(box, start, "py", install, ports);
    const ts = await step(box, start, "ts", install, ports);
    assertCodes(py, ts, fx.code ?? 2, "drugi zestaw");
    assertSameTree(py.tree, ts.tree, box, "drugi zestaw: pliki po IH ≠ po TS");
    assertSameTree(py.tree, start, box, "odmowa coś zapisała");
  });
}

test("różnicowy IH ↔ TS: 13 fixture'ów × 4 scenariusze (spec D5 v2 §11.3)", { skip: SKIP, concurrency: 4 }, async (t) => {
  assert.equal(FIXTURES.length, 13);
  const ports = await servers(t);
  await Promise.all(FIXTURES.map((fx) => t.test(fx.name, (st) => parityFlow(st, fx, ports))));
});

test("różnicowy IH ↔ TS: migracja sprzed S0 bez install-state.json (test 22)", { skip: SKIP }, async (t) => {
  const ports = await servers(t);
  await parityFlow(t, PRE_S0_NO_STATE, ports);
});

// ── Odmowy i przypadki brzegowe (testy 6–8, 12, 18, 20; BOM w innych plikach) ────────────

interface Case {
  name: string;
  files: (box: Pick<Layout, "clientAbs">, port: number) => Record<string, string | Buffer>;
  /** Dowiązania: ścieżka względem `root` → cel (względny). */
  links?: Record<string, string>;
  call: Call;
  code: number;
  /** `true`: po obu stronach nic nie zapisano (poza pustym `<client-dir>`, O-13). */
  unchanged: boolean;
}

const LOCAL_LEGACY = () => ({
  "claude/settings.json": dump(foreignFixture()),
  "claude/settings.local.json": dump({ hooks: { PermissionRequest: [legacyGroup("*")] } }),
});
const OURS_WITHOUT_STATE = (box: Pick<Layout, "clientAbs">, port: number) =>
  serialize(planFile({ model: "x" }, claudeGroups(port, childPath(box.clientAbs, "dock-hook.sh"))));

const CASES: ReadonlyArray<Case> = [
  { name: "6 · stary wpis w settings.local.json → odmowa instalacji", files: LOCAL_LEGACY, call: { op: "install" }, code: 2, unchanged: true },
  { name: "6 · stary wpis w settings.local.json → odmowa także w podglądzie", files: LOCAL_LEGACY, call: { op: "preview" }, code: 2, unchanged: true },
  { name: "6 · zamiana ról: stary wpis w settings.json przy zapisie do local", files: LOCAL_LEGACY, call: { op: "install", roles: "swap" }, code: 2, unchanged: true },
  { name: "6 · wyjście: odinstalowanie pliku local przy starym wpisie w settings.json", files: LOCAL_LEGACY,
    call: { op: "uninstall", roles: "swap" }, code: 0, unchanged: false },
  { name: "7 · zapis do settings.local.json (obie flagi) przy starym wpisie w settings.json", files: LOCAL_LEGACY,
    call: { op: "install", roles: "local-only" }, code: 2, unchanged: true },
  { name: "8 · drugi pełny zestaw w settings.local.json", files: (box, port) => ({ "claude/settings.local.json": secondSet(box, port) }),
    call: { op: "install" }, code: 2, unchanged: true },
  { name: "8 · odinstalowanie settings.json przy zestawie w local (tylko ostrzeżenie)",
    files: (box, port) => ({ "claude/settings.json": "{}\n", "claude/settings.local.json": secondSet(box, port) }),
    call: { op: "uninstall" }, code: 0, unchanged: true },
  { name: "12 · nieczytelny hooks.json Codexa bez --codex: instalacja go nie dotyka", files: () => ({ "codex/hooks.json": "{nie json" }),
    call: { op: "install" }, code: 0, unchanged: false },
  { name: "12 · nieczytelny hooks.json Codexa z --codex → kod 3", files: () => ({ "codex/hooks.json": "{nie json" }),
    call: { op: "install", codex: true }, code: 3, unchanged: true },
  { name: "10 · nieczytelny hooks.json Codexa nie blokuje odinstalowania Claude",
    files: (box, port) => ({ "claude/settings.json": OURS_WITHOUT_STATE(box, port), "codex/hooks.json": "{nie json" }),
    call: { op: "uninstall" }, code: 0, unchanged: false },
  { name: "18 · uszkodzony JSON", files: () => ({ "claude/settings.json": "{nie json" }), call: { op: "install" }, code: 3, unchanged: true },
  { name: "18 · hooks nie jest obiektem", files: () => ({ "claude/settings.json": '{"hooks": []}' }), call: { op: "install" }, code: 3, unchanged: true },
  { name: "18 · grupa bez listy hooks", files: () => ({ "claude/settings.json": '{"hooks": {"Stop": [{"matcher": "x"}]}}' }),
    call: { op: "install" }, code: 3, unchanged: true },
  { name: "18 · plik ustawień jest dowiązaniem", files: () => ({ "real.json": "{}" }), links: { "claude/settings.json": "../real.json" },
    call: { op: "install" }, code: 2, unchanged: true },
  { name: "18 · --port 70000", files: () => ({}), call: { op: "install", port: "70000" }, code: 2, unchanged: true },
  { name: "BOM w settings.local.json przy instalacji", files: () => ({ "claude/settings.local.json": Buffer.concat([BOM, Buffer.from("{}\n")]) }),
    call: { op: "install" }, code: 3, unchanged: true },
  { name: "BOM w settings.local.json przy odinstalowaniu",
    files: (box, port) => ({ "claude/settings.json": OURS_WITHOUT_STATE(box, port), "claude/settings.local.json": Buffer.concat([BOM, Buffer.from("{}\n")]) }),
    call: { op: "uninstall" }, code: 3, unchanged: true },
  { name: "BOM w hooks.json Codexa (--codex)", files: () => ({ "codex/hooks.json": Buffer.concat([BOM, Buffer.from("{}\n")]) }),
    call: { op: "install", codex: true }, code: 3, unchanged: true },
  { name: "20 · serwer bez tras /hook/* → odmowa", files: () => ({ "claude/settings.json": dump({ model: "x" }) }),
    call: { op: "install", server: "old" }, code: 2, unchanged: true },
  { name: "20 · serwer odpowiada 404 → odmowa", files: () => ({ "claude/settings.json": dump({ model: "x" }) }),
    call: { op: "install", server: "404" }, code: 2, unchanged: true },
  { name: "20 · serwer bez tras /hook/* z --force-offline → zapis", files: () => ({ "claude/settings.json": dump({ model: "x" }) }),
    call: { op: "install", server: "old", forceOffline: true }, code: 0, unchanged: false },
  { name: "20 · podgląd przy serwerze bez tras /hook/* nie odmawia", files: () => ({ "claude/settings.json": dump({ model: "x" }) }),
    call: { op: "preview", server: "old" }, code: 0, unchanged: true },
];

async function caseFlow(t: TestContext, c: Case, ports: Ports): Promise<void> {
  const box = await makeLayout(t, {});
  for (const [rel, v] of Object.entries(c.files(box, ports.ok))) await putFile(join(box.root, rel), toBytes(v));
  for (const [rel, target] of Object.entries(c.links ?? {})) await symlink(target, join(box.root, rel));
  const t0 = await readTree(box.root);
  const py = await step(box, t0, "py", c.call, ports);
  const ts = await step(box, t0, "ts", c.call, ports);
  assertCodes(py, ts, c.code, c.name);
  assertSameTree(py.tree, ts.tree, box, `${c.name}: pliki po IH ≠ po TS`, o13(t0, box, c.call));
  if (c.unchanged) assertSameTree(py.tree, t0, box, `${c.name}: coś zapisano`);
  else assert.notDeepStrictEqual(view(py.tree, box), view(t0, box), `${c.name}: przypadek miał coś zmienić`);
}

test("różnicowy IH ↔ TS: odmowy i przypadki brzegowe (testy 6–8, 10, 12, 18, 20; BOM w innych plikach)", { skip: SKIP, concurrency: 4 }, async (t) => {
  const ports = await servers(t);
  await Promise.all(CASES.map((c) => t.test(c.name, (st) => caseFlow(st, c, ports))));
});

// ── Strażnik fixture'ów (bez Pythona) ─────────────────────────────────────────────────────

test("fixture'y testu różnicowego bez liczb i znaków wyłączonych z parzystości (O-5, O-10, O-15, K0-15b)", () => {
  const texts: Array<[string, Buffer]> = [];
  for (const fx of [...FIXTURES, PRE_S0_NO_STATE]) {
    for (const [k, v] of Object.entries(fx.files ?? {})) texts.push([`${fx.name}: ${k}`, toBytes(v)]);
  }
  for (const c of CASES) for (const [k, v] of Object.entries(c.files({ clientAbs: "/HOME/client" }, 47999))) texts.push([`${c.name}: ${k}`, toBytes(v)]);
  assert.ok(texts.length >= 30);
  let checked = 0;
  for (const [label, bytes] of texts) {
    const text = bytes.toString("utf8");
    if (hasUtf8Bom(bytes) || text.startsWith("{nie json")) continue; // celowo nieczytelne: kod 3 po obu stronach
    assert.equal(parseStrict(bytes).lossy, false, `${label}: liczby albo klucze stratne w JS (O-5, K0-15b)`);
    assert.doesNotMatch(text, /\\u[dD][89abAB]/, `${label}: samotne surogaty (O-10)`);
    assert.doesNotMatch(text, /\d[eE][+-]?\d/, `${label}: zapis wykładniczy liczb (K0-15b)`);
    checked += 1;
  }
  assert.ok(checked >= 25, `sprawdzono ${checked} plików`);
});
