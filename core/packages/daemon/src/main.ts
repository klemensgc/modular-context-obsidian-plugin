/** dockd — CLI demona tablicy agentów (krok 9). Tylko parsowanie argv i podkomendy:
 *    run        demon na pierwszym planie (tak uruchamia go launchd),
 *    install    LaunchAgent + kopia bundla i shima hooków do <dir>/daemon/ + ścieżki binarek (--dry-run: tylko
 *               plan); node w pliście = `resolveHookNode` (`nodePath` z settings.json > stabilna ścieżka node);
 *               tylko instalacja deweloperska — z bundla moduleONE.app (`…/X.app/Contents/Resources/daemon/`)
 *               odmowa, exit 2 (demona uruchamia aplikacja, K0-03; spec D5 v2 §8.5c, WP1-A2),
 *    uninstall  bootout + usunięcie plista (hooków nie rusza: `dockd hooks uninstall`),
 *    status     launchctl print + GET /api/health,
 *    doctor     sondy działającego demona (--deep: także `claude -p`),
 *    hooks      install|uninstall|status hooków Claude Code/Codexa (src/hooks/cli.ts; przed parseArgs,
 *               bo ma własne flagi — spec D5 v2 §2.1, K0-15),
 *    config     get|set ustawień demona (src/config-cli.ts; przed parseArgs — spec D5 v2 §8.3, K0-14),
 *    agent-link install|uninstall|status|refresh polecenia `modularos` w ~/.local/bin i notki dla Claude
 *               (src/agent-link/cli.ts; przed parseArgs, osobno od instalatora hooków).
 *    ask-link install|uninstall|status  polecenie /ask dla Claude Code: skill i hook PreSkillShellCommand
 *               (src/ask-link/cli.ts, etap 4).
 *  Flaga --label tylko dla smoke/testów. Nigdy nie importowany przez index.ts. */
import { request } from "node:http";
import { access, chmod, constants, copyFile, mkdir, realpath, rename, rm, stat, writeFile } from "node:fs/promises";
import { isAbsolute, join } from "node:path";
import { resolveDockPaths, DockPathsError, type DockPaths } from "./paths";
import { runDaemon } from "./daemon";
import { buildPlist, guiDomain, launchctl, parseLaunchctlPrint, run } from "./launchd";
import { SettingsReadOnlyError, SettingsStore, type DockBins } from "./settings-store";
import { doctorLines, renderLines, type DaemonProbe } from "./doctor";
import { readLock } from "./lock";
import { hooksMain, installShimBeside, processHooksIo } from "./hooks/cli";
import { configMain, processConfigIo } from "./config-cli";
import { agentLinkMain, processAgentLinkIo } from "./agent-link/cli";
import { askLinkMain } from "./ask-link/cli";
import { telemetryMain } from "./telemetry-cli";
import { buildTelemetryConfig } from "./telemetry/config";
import { SERVICE_CHANNEL } from "./telemetry/service";
import { homedir } from "node:os";
import { SHIM_FILE, locateDockd, readNodePathSetting, resolveHookNode } from "./node-path";

const USAGE = "użycie: dockd <run|install|uninstall|status|doctor> [--dry-run] [--deep] [--label <etykieta>]\n"
  + "       dockd hooks <install|uninstall|status> [--json] [--dry-run] [--expect <sha>] [--node <abs>] [--only claude] [--codex] [--claude-settings <plik>]\n"
  + "       dockd config get [--json] | dockd config set <klucz>=<wartość>… [--json]\n"
  + "       dockd agent-link <install|uninstall|status|refresh> [--json] [--dry-run] [--expect <sha>] [--claude-dir <abs>] [--app <abs>]\n"
  + "       dockd ask-link <install|uninstall|status> [--json] [--claude-dir <abs>] [--claude-version <v>]\n"
  + "       dockd telemetry <status|off> [--json]\n";
const BINS = ["claude", "codex", "whisper-cli", "ffmpeg"] as const;

interface Args { cmd: string | null; dryRun: boolean; deep: boolean; label?: string }

export function parseArgs(argv: string[]): Args | null {
  const out: Args = { cmd: null, dryRun: false, deep: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dry-run") out.dryRun = true;
    else if (a === "--deep") out.deep = true;
    else if (a === "--label") { const v = argv[++i]; if (!v) return null; out.label = v; }
    else if (a.startsWith("--label=")) out.label = a.slice(8);
    else if (!a.startsWith("-") && !out.cmd) out.cmd = a;
    else return null;
  }
  return out;
}

interface HttpResult { status: number; json: any }

function httpGet(port: number, path: string, timeoutMs: number, headers: Record<string, string> = {}): Promise<HttpResult | null> {
  return new Promise((resolve) => {
    const req = request({ host: "127.0.0.1", port, path, method: "GET", headers, timeout: timeoutMs }, (res) => {
      const chunks: Buffer[] = [];
      res.on("data", (c: Buffer) => chunks.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch {}
        resolve({ status: res.statusCode ?? 0, json });
      });
      res.on("error", () => resolve(null));
    });
    req.on("timeout", () => { req.destroy(); resolve(null); });
    req.on("error", () => resolve(null));
    req.end();
  });
}

const health = (port: number, timeoutMs = 1500) => httpGet(port, "/api/health", timeoutMs);
const isDaemon = (h: HttpResult | null) => h?.status === 200 && h.json?.mode === "daemon";

/** Absolutne ścieżki binarek z powłoki logowania (PATH użytkownika, nie launchd). */
async function resolveBins(): Promise<{ bins: DockBins; warnings: string[] }> {
  const script = `for b in ${BINS.join(" ")}; do printf '%s=%s\\n' $b "$(command -v $b)"; done`;
  const r = await run("/bin/zsh", ["-lc", script], 10_000);
  const found = new Map<string, string>();
  for (const line of r.stdout.split("\n")) {
    const m = /^([\w-]+)=(.*)$/.exec(line.trim());
    if (m) found.set(m[1], m[2].trim());
  }
  const bins: DockBins = {};
  const warnings: string[] = [];
  const key = { claude: "claude", codex: "codex", "whisper-cli": "whisper", ffmpeg: "ffmpeg" } as const;
  for (const b of BINS) {
    const p = found.get(b) ?? "";
    let ok = false;
    if (p && isAbsolute(p)) {
      try { await access(p, constants.X_OK); ok = (await stat(p)).isFile(); } catch {}
    }
    if (ok) bins[key[b]] = p;
    else warnings.push(`ostrzeżenie: nie znaleziono wykonywalnego ${b} w PATH powłoki logowania`);
  }
  return { bins, warnings };
}

async function isExecutableFile(p: string): Promise<boolean> {
  try { await access(p, constants.X_OK); return (await stat(p)).isFile(); } catch { return false; }
}

/** Odmowa `dockd install` w trybie bundla (K0-03, spec D5 v2 §8.5c; WP1-B4): przed czymkolwiek innym — także
 *  przed `--dry-run`, powłoką logowania (`resolveBins`) i `launchctl`. Bez zwolnienia `MC_DOCK_DEV=1` (to zwalnia
 *  tylko miejsce aplikacji w `dockd hooks install`, K0-15d). */
export const INSTALL_BUNDLE_REFUSAL = "dockd install: w moduleONE demona uruchamia aplikacja; dockd install jest dla instalacji deweloperskich";

/** Komunikat `dockd uninstall` (spec D5 v2 §8.5c): demon znika, hooki zostają do `dockd hooks uninstall`. */
export const UNINSTALL_MESSAGE = "Demon wyłączony. Hooki zostają: dockd hooks uninstall.";

async function install(paths: DockPaths, dryRun: boolean): Promise<number> {
  if ((await locateDockd(process.argv[1] ?? "")).bundleApp !== null) { process.stderr.write(INSTALL_BUNDLE_REFUSAL + "\n"); return 2; }
  if (process.platform !== "darwin") { process.stderr.write("dockd install: tylko macOS (launchd)\n"); return 2; }
  // Node w pliście ta sama funkcja co `N` launchera hooków (spec D5 v2 §8.5c, D5-05; WP1-A2): `nodePath` z
  // settings.json (sekcja CLI, odczyt bez `SettingsStore.init()`, więc `--dry-run` niczego nie zmienia) >
  // `stableNodePath(process.execPath)`. Poza bundlem (odmowa wyżej), więc bez gałęzi trybu bundla.
  const configuredNode = await readNodePathSetting(paths.settings);
  const nodePath = await resolveHookNode({ nodePath: configuredNode, execPath: process.execPath });
  if (configuredNode !== null && !(await isExecutableFile(configuredNode))) {
    process.stderr.write(`dockd install: nodePath z settings.json nie jest wykonywalnym plikiem: ${configuredNode} (popraw: dockd config set nodePath=<ścieżka>, puste = node uruchamiający dockd)\n`);
    return 2;
  }
  const { bins, warnings } = await resolveBins();
  for (const w of warnings) process.stderr.write(w + "\n");
  const extraEnv: Record<string, string> = {};
  if (paths.custom) extraEnv.MC_DOCK_DIR = paths.dir;
  if (process.env.MC_DOCK_PORT) extraEnv.MC_DOCK_PORT = String(paths.port);
  const plist = buildPlist({ paths, nodePath, lang: process.env.LANG, extraEnv });
  const source = process.argv[1] ?? "";
  const domain = guiDomain();
  if (dryRun) {
    process.stdout.write(`# binarki → ${paths.settings}\n${JSON.stringify(bins, null, 2)}\n`);
    process.stdout.write(`# node → ${nodePath} (${configuredNode !== null ? "nodePath z settings.json" : "node uruchamiający dockd"})\n`);
    process.stdout.write(`# kopia bundla: ${source} → ${paths.bundle}\n`);
    process.stdout.write(`# shim hooków (osadzony w bundlu) → ${join(paths.bundleDir, SHIM_FILE)}\n`);
    process.stdout.write(`# plist → ${paths.plist}\n${plist}`);
    process.stdout.write(`# launchctl bootout ${domain}/${paths.label}\n# launchctl bootstrap ${domain} ${paths.plist}\n`);
    return 0;
  }
  if (!source.endsWith(".cjs")) { process.stderr.write("dockd install: uruchom z bundla (node dist/dockd.cjs install)\n"); return 2; }
  await mkdir(paths.bundleDir, { recursive: true, mode: 0o700 });
  await mkdir(paths.logDir, { recursive: true, mode: 0o700 });
  // Pisarz `cli` (K0-14): bins z pamięci, sekcje demona z dysku — działający demon nie traci zmian dock*.
  const store = new SettingsStore(paths.settings, { writer: "cli" });
  await store.init();
  // Plik nowszej wersji: binarki nie są zapisywane (instalacja idzie dalej, demon znajdzie je sam).
  try { await store.setBins(bins); }
  catch (e) { if (!(e instanceof SettingsReadOnlyError)) throw e; process.stderr.write("dockd install: settings.json zapisała nowsza wersja — binarki bez zapisu\n"); }
  const same = await Promise.all([realpath(source), realpath(paths.bundle)]).then(([a, b]) => a === b, () => false);
  if (!same) {
    const tmp = `${paths.bundle}.${process.pid}.tmp`;
    await copyFile(source, tmp);
    await chmod(tmp, 0o600);
    await rename(tmp, paths.bundle);
  }
  // `S` dla `dockd hooks install` uruchomionego z <dir>/daemon/dockd.cjs (spec D5 v2 §8.5c): shim tego bundla obok.
  await installShimBeside(paths.bundle);
  await mkdir(`${paths.home}/Library/LaunchAgents`, { recursive: true });
  const tmpPlist = `${paths.plist}.${process.pid}.tmp`;
  await writeFile(tmpPlist, plist, { mode: 0o644 });
  await rename(tmpPlist, paths.plist);
  await launchctl(["bootout", `${domain}/${paths.label}`]); // „not loaded" ignorowane
  const boot = await launchctl(["bootstrap", domain, paths.plist]);
  if (boot.code !== 0) { process.stderr.write(`dockd install: launchctl bootstrap nie powiódł się (kod ${boot.code})\n`); return 1; }
  const end = Date.now() + 5000;
  while (Date.now() < end) {
    if (isDaemon(await health(paths.port, 800))) { process.stdout.write(`dockd zainstalowany: ${paths.label}, port ${paths.port}\n`); return 0; }
    await new Promise((r) => setTimeout(r, 250));
  }
  process.stderr.write("dockd install: demon nie odpowiedział w 5 s (sprawdź: dockd status / dockd doctor)\n");
  return 1;
}

async function uninstall(paths: DockPaths): Promise<number> {
  await launchctl(["bootout", `${guiDomain()}/${paths.label}`]);
  await rm(paths.plist, { force: true });
  process.stdout.write(UNINSTALL_MESSAGE + "\n");
  return 0;
}

async function status(paths: DockPaths): Promise<number> {
  const p = await launchctl(["print", `${guiDomain()}/${paths.label}`]);
  const st = p.code === 0 ? parseLaunchctlPrint(p.stdout) : null;
  const h = await health(paths.port);
  process.stdout.write(`launchd: ${st ? `state=${st.state ?? "?"} pid=${st.pid ?? "-"} last exit=${st.lastExit ?? "-"}` : "nie załadowany"}\n`);
  if (h?.json) {
    const j = h.json;
    process.stdout.write(`health: mode=${j.mode ?? "?"} serverInstanceId=${j.serverInstanceId ?? "?"} uptime=${Math.round((j.uptimeMs ?? 0) / 1000)} s hosts=${j.hosts ?? "-"}\n`);
  } else process.stdout.write(`health: brak odpowiedzi na porcie ${paths.port}\n`);
  return st?.state === "running" && isDaemon(h) ? 0 : 1;
}

async function portHolder(port: number): Promise<string> {
  const r = await run("/usr/sbin/lsof", ["-nP", `-iTCP:${port}`, "-sTCP:LISTEN", "-Fpc"], 5000);
  const pid = /^p(\d+)$/m.exec(r.stdout)?.[1];
  const cmd = /^c(.+)$/m.exec(r.stdout)?.[1];
  return pid ? `pid ${pid} (${cmd ?? "?"})` : "nikt";
}

async function doctor(paths: DockPaths, deep: boolean): Promise<number> {
  const color = !!process.stdout.isTTY;
  const h = await httpGet(paths.port, `/api/health?probe=1${deep ? "&deep=1" : ""}`, deep ? 70_000 : 10_000, { "X-MC-Dock": "1" });
  if (!isDaemon(h) || !h!.json.probe) {
    const holder = await portHolder(paths.port);
    const plist = await stat(paths.plist).then(() => "jest", () => "brak");
    const lock = await readLock(paths.lock);
    process.stdout.write(renderLines([
      { level: "fail", label: "demon", detail: h ? `port ${paths.port} odpowiada, ale to nie dockd (np. tablica embedded)` : `brak odpowiedzi na porcie ${paths.port}` },
      { level: "info", label: "port trzyma", detail: holder },
      { level: "info", label: "plist", detail: `${paths.plist} (${plist})` },
      { level: "info", label: "lock", detail: lock ? `pid ${lock.pid}, start ${new Date(lock.startedAt).toISOString()}` : "brak" },
    ], color));
    return 1;
  }
  const lines = doctorLines(h!.json.probe as DaemonProbe);
  process.stdout.write(renderLines(lines, color));
  return lines.some((l) => l.level === "fail") ? 1 : 0;
}

export async function main(argv: string[]): Promise<number> {
  if (argv[0] === "hooks") return hooksMain(argv.slice(1), processHooksIo());
  if (argv[0] === "config") return configMain(argv.slice(1), processConfigIo());
  if (argv[0] === "agent-link") return agentLinkMain(argv.slice(1), processAgentLinkIo());
  if (argv[0] === "ask-link") return askLinkMain(argv.slice(1));
  if (argv[0] === "telemetry") {
    return telemetryMain(argv.slice(1), { out: (s) => process.stdout.write(s), err: (s) => process.stderr.write(s),
      env: process.env, home: process.env.HOME || homedir(), token: buildTelemetryConfig().token, channel: SERVICE_CHANNEL });
  }
  const args = parseArgs(argv);
  if (!args?.cmd) { process.stderr.write(USAGE); return 2; }
  let paths: DockPaths;
  try { paths = resolveDockPaths({ env: process.env, ...(args.label ? { label: args.label } : {}) }); }
  catch (e) {
    process.stderr.write(`dockd: ${e instanceof DockPathsError ? e.message : "błąd konfiguracji"}\n`);
    return 2;
  }
  switch (args.cmd) {
    case "run": return runDaemon(paths);
    case "install": return install(paths, args.dryRun);
    case "uninstall": return uninstall(paths);
    case "status": return status(paths);
    case "doctor": return doctor(paths, args.deep);
    default: process.stderr.write(USAGE); return 2;
  }
}

if (require.main === module) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    () => { process.stderr.write("dockd: nieoczekiwany błąd\n"); process.exit(1); },
  );
}
