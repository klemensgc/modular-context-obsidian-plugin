/** Spawn a PTY-wrapped shell via the bundled Python helper.
 *
 *  Used by both plugin (Obsidian) and app (Electron) to start a PTY.
 *  Host is responsible for writing `pty-helper.py` to a known path and
 *  providing it as `helperPath`. Returns Node ChildProcess via loose type
 *  (we avoid importing child_process types in shared to stay loader-agnostic). */

export interface PtySpawnOptions {
  /** Absolute path to pty-helper.py on disk (host wrote it there). */
  helperPath: string;
  /** Working directory for the shell. */
  cwd: string;
  /** Initial cols and rows for the PTY. */
  cols?: number;
  rows?: number;
  /** Extra env vars (merged with process.env, minus CLAUDECODE). */
  env?: Record<string, string>;
  /** Identyfikator terminala MC ("obsidian:<instance>:<view>:<term>" | "app:<instance>:<id>") — trafia do
   *  env.MC_TERMINAL_ID (po `env`), żeby hooki agentów wiązały sesję z terminalem.
   *  Bez tej opcji odziedziczone MC_TERMINAL_ID jest usuwane (jak CLAUDECODE). */
  mcTerminalId?: string;
}

export interface PtySpawnResult {
  /** Node ChildProcess instance. Loose type to avoid child_process import. */
  process: any;
  /** Helper function to send a resize sequence through stdin.
   *  The Python helper listens for \\x1b]R;cols;rows\\x07 on stdin. */
  resize: (cols: number, rows: number) => void;
}

/** Środowisko procesu PTY: process.env bez CLAUDECODE i odziedziczonego MC_TERMINAL_ID,
 *  stałe terminala, `opts.env`, a na końcu MC_TERMINAL_ID z `opts.mcTerminalId`. Czysta funkcja. */
export function buildPtyEnv(
  base: Record<string, string | undefined>,
  opts: Pick<PtySpawnOptions, "cols" | "rows" | "env" | "mcTerminalId">,
): Record<string, string | undefined> {
  // Strip CLAUDECODE env var so Claude Code can be launched inside the terminal;
  // an inherited MC_TERMINAL_ID would bind this terminal's agents to another terminal.
  const { CLAUDECODE, MC_TERMINAL_ID, ...cleanEnv } = base;
  const env: Record<string, string | undefined> = {
    ...cleanEnv,
    TERM: "xterm-256color",
    LANG: "en_US.UTF-8",
    MC_TERM_COLS: String(opts.cols ?? 80),
    MC_TERM_ROWS: String(opts.rows ?? 24),
    ...(opts.env ?? {}),
  };
  if (opts.mcTerminalId) env.MC_TERMINAL_ID = opts.mcTerminalId;
  else delete env.MC_TERMINAL_ID;
  return env;
}

/** Spawn python3 running the PTY helper. Caller must have already written
 *  the helper script to disk at `helperPath`. */
export function spawnPtyShell(opts: PtySpawnOptions): PtySpawnResult {
  // Use require so this module works in both Node bundler contexts
  // (esbuild externalizes child_process as declared in plugin's esbuild config).
  const { spawn } = require("child_process");

  const proc = spawn("python3", [opts.helperPath], {
    cwd: opts.cwd,
    env: buildPtyEnv(process.env, opts),
  });

  const resize = (cols: number, rows: number) => {
    // Python helper parses \x1b]R;cols;rows\x07 from stdin and calls TIOCSWINSZ
    proc.stdin?.write(`\x1b]R;${cols};${rows}\x07`);
  };

  return { process: proc, resize };
}
