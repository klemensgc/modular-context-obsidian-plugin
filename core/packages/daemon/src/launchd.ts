/** launchd dla dockd (krok 9): plist LaunchAgenta, stabilna ścieżka node i odczyt
 *  `launchctl print`. Wszystkie wywołania procesów asynchroniczne. */
import { execFile } from "node:child_process";
import { realpath as fsRealpath } from "node:fs/promises";
import type { DockPaths } from "./paths";

export function xmlEscape(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&apos;");
}

export interface PlistInput {
  paths: DockPaths;
  nodePath: string;
  lang?: string;
  /** Zmienne przekazywane dalej (MC_DOCK_DIR, MC_DOCK_PORT), gdy podane przy install. */
  extraEnv?: Record<string, string>;
}

/** Treść plista LaunchAgenta: RunAtLoad, restart tylko po porażce, sesja Aqua. */
export function buildPlist(i: PlistInput): string {
  const { paths } = i;
  const s = (v: string) => `<string>${xmlEscape(v)}</string>`;
  const env: Array<[string, string]> = [
    ["HOME", paths.home],
    ["LANG", i.lang || "en_US.UTF-8"],
    ["PATH", plistPathDirs(paths.home).join(":")],
    ...Object.entries(i.extraEnv ?? {}).filter(([k]) => k === "MC_DOCK_DIR" || k === "MC_DOCK_PORT"),
  ];
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0">',
    "<dict>",
    `  <key>Label</key>${s(paths.label)}`,
    `  <key>ProgramArguments</key><array>${s(i.nodePath)}${s(paths.bundle)}${s("run")}</array>`,
    "  <key>RunAtLoad</key><true/>",
    "  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>",
    "  <key>ThrottleInterval</key><integer>10</integer>",
    `  <key>LimitLoadToSessionType</key>${s("Aqua")}`,
    `  <key>WorkingDirectory</key>${s(paths.home)}`,
    "  <key>EnvironmentVariables</key><dict>",
    ...env.map(([k, v]) => `    <key>${xmlEscape(k)}</key>${s(v)}`),
    "  </dict>",
    `  <key>StandardOutPath</key>${s(paths.launchdOut)}`,
    `  <key>StandardErrorPath</key>${s(paths.launchdErr)}`,
    "</dict>",
    "</plist>",
    "",
  ].join("\n");
}

/** process.execPath bywa ścieżką z Cellar (/opt/homebrew/Cellar/node/X/bin/node) — po `brew upgrade`
 *  znika i launchd nie wystartuje demona. Gdy stabilny symlink wskazuje ten sam plik, bierzemy go. */
export async function stableNodePath(execPath: string, realpath: (p: string) => Promise<string> = fsRealpath): Promise<string> {
  let real: string;
  try { real = await realpath(execPath); } catch { return execPath; }
  for (const c of ["/opt/homebrew/bin/node", "/usr/local/bin/node"]) {
    if (c === execPath) return c;
    try { if ((await realpath(c)) === real) return c; } catch {}
  }
  return execPath;
}

export interface LaunchctlState { state: string | null; pid: number | null; lastExit: string | null }

/** Kilka pól z `launchctl print gui/<uid>/<label>`. */
export function parseLaunchctlPrint(text: string): LaunchctlState {
  const field = (re: RegExp) => re.exec(text)?.[1]?.trim() ?? null;
  const pid = field(/^\s*pid = (\d+)\s*$/m);
  return {
    state: field(/^\s*state = (.+)$/m),
    pid: pid ? Number(pid) : null,
    lastExit: field(/^\s*last exit code = (.+)$/m),
  };
}

export interface ExecResult { code: number; stdout: string; stderr: string }

/** PATH plista demona (te katalogi widzi dockd pod launchd). */
export function plistPathDirs(home: string): string[] {
  return [`${home}/.local/bin`, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"];
}

export function run(bin: string, args: string[], timeoutMs = 10_000, opts: { cwd?: string } = {}): Promise<ExecResult> {
  return new Promise((resolve) => {
    execFile(bin, args, { timeout: timeoutMs, encoding: "utf8", maxBuffer: 4 * 1024 * 1024, ...(opts.cwd ? { cwd: opts.cwd } : {}) }, (err, stdout, stderr) => {
      const code = err ? (typeof (err as { code?: unknown }).code === "number" ? (err as { code: number }).code : 1) : 0;
      resolve({ code, stdout: String(stdout ?? ""), stderr: String(stderr ?? "") });
    });
  });
}

export function launchctl(args: string[]): Promise<ExecResult> {
  return run("/bin/launchctl", args);
}

export function guiDomain(): string {
  return `gui/${process.getuid?.() ?? 501}`;
}
