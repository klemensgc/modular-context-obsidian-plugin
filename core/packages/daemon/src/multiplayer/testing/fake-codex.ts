/** Test stand-in for the `codex` binary: a small shell script that records what it was given (arguments, environment,
 *  working directory, stdin) in its own folder and plays back a recorded JSONL stream from a pattern file. It never
 *  runs a model or a real Codex. Its behaviour comes from files next to it (the task's environment is filtered, so
 *  nothing can be passed that way): `pattern.jsonl` is played back; `mode` = `replay` (default), `sleep` (two lines,
 *  then a grandchild in its own session and a 30 s sleep), `stubborn` (the same, the grandchild ignores TERM) or `gate`
 *  (two lines, then the rest once the file `go` exists, at most 30 s later).
 *  Every sleep is at most 30 s, so nothing outlives a test by more than that. */
import { chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export interface FakeRun { pid: number; argv: string[]; env: Record<string, string>; cwd: string; stdin: string; child: number | null }

export interface FakeCodex {
  dir: string;
  bin: string;
  mode(m: "replay" | "sleep" | "stubborn" | "gate"): void;
  go(): void;
  pattern(file: string): void;
  patternText(text: string): void;
  runs(): FakeRun[];
}

/** Recorded streams kept in the repo (`testing/codex/*.jsonl`). */
export function codexPattern(name: string): string {
  const root = process.env.MC_DAEMON_ROOT;
  const dir = root ? join(root, "src/multiplayer/testing/codex") : join(__dirname, "codex");
  return join(dir, `${name}.jsonl`);
}

export function writeFakeCodex(dir: string, pattern = codexPattern("sample")): FakeCodex {
  mkdirSync(dir, { recursive: true });
  const q = (s: string) => `'${s.replace(/'/g, "'\\''")}'`;
  const bin = join(dir, "codex");
  writeFileSync(bin, [
    "#!/bin/sh",
    `D=${q(dir)}`,
    'R="$D/run-$$"',
    'mkdir -p "$R"',
    `printf '%s\\n' "$@" > "$R/argv"`,
    '/usr/bin/env > "$R/env"',
    'pwd -P > "$R/cwd"',
    '/bin/cat > "$R/stdin"',
    'MODE=$(/bin/cat "$D/mode" 2>/dev/null)',
    'case "$MODE" in',
    "  sleep)",
    '    /usr/bin/head -n 2 "$D/pattern.jsonl"',
    "    /usr/bin/perl -e 'use POSIX (); POSIX::setsid(); exec \"/bin/sleep\", \"30\"' &",
    '    echo $! > "$R/child"',
    "    /bin/sleep 30 ;;",
    "  stubborn)",
    '    /usr/bin/head -n 2 "$D/pattern.jsonl"',
    "    /usr/bin/perl -e 'use POSIX (); POSIX::setsid(); $SIG{TERM}=\"IGNORE\"; sleep 30' &",
    '    echo $! > "$R/child"',
    "    /bin/sleep 30 ;;",
    "  gate)",
    '    /usr/bin/head -n 2 "$D/pattern.jsonl"',
    "    i=0; while [ ! -f \"$D/go\" ] && [ $i -lt 300 ]; do /bin/sleep 0.1; i=$((i+1)); done",
    '    /usr/bin/tail -n +3 "$D/pattern.jsonl" ;;',
    '  *) /bin/cat "$D/pattern.jsonl" ;;',
    "esac",
    "",
  ].join("\n"));
  chmodSync(bin, 0o755);
  copyFileSync(pattern, join(dir, "pattern.jsonl"));
  return {
    dir, bin,
    mode: (m) => writeFileSync(join(dir, "mode"), m),
    go: () => writeFileSync(join(dir, "go"), "1"),
    pattern: (file) => copyFileSync(file, join(dir, "pattern.jsonl")),
    patternText: (text) => writeFileSync(join(dir, "pattern.jsonl"), text),
    runs: () => readdirSync(dir).filter((f) => f.startsWith("run-")).map((f) => {
      const r = join(dir, f);
      const read = (n: string) => (existsSync(join(r, n)) ? readFileSync(join(r, n), "utf8") : "");
      const env: Record<string, string> = {};
      for (const line of read("env").split("\n")) { const i = line.indexOf("="); if (i > 0) env[line.slice(0, i)] = line.slice(i + 1); }
      const child = Number(read("child").trim());
      return { pid: Number(f.slice(4)), argv: read("argv").split("\n").slice(0, -1), env, cwd: read("cwd").trim(), stdin: read("stdin"),
        child: child > 0 ? child : null };
    }),
  };
}

/** The process is gone (ESRCH). */
export function gone(pid: number): boolean {
  try { process.kill(pid, 0); return false; } catch (e) { return (e as NodeJS.ErrnoException).code === "ESRCH"; }
}
