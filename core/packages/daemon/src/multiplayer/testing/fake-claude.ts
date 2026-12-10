/** Test stand-in for the `claude` binary of the agent that answers other people (Superagent): a small shell script
 *  that records what it was given (arguments, environment, working directory, stdin, and the data file of past
 *  sessions with its mode) in its own folder and prints a recorded `--output-format json` result. It never runs a
 *  model or a real Claude Code. Its behaviour comes from files next to it: `result.json` is printed (or
 *  `result-<n>.json` for the n-th run, counted from 1); `mode` = `replay` (default), `sleep` (a 30 s sleep in the
 *  process group), `big` (400 kB of output) or `fail` (exit code 3, nothing printed).
 *  Every sleep is at most 30 s, so nothing outlives a test by more than that. */
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export interface FakeClaudeRun { pid: number; argv: string[]; env: Record<string, string>; cwd: string; stdin: string; past: string; pastMode: string }

export interface FakeClaude {
  dir: string;
  bin: string;
  mode(m: "replay" | "sleep" | "big" | "fail"): void;
  /** The structured output of every run (or only of run `n`). */
  answer(out: { verdict: string; text: string; project?: string }, n?: number): void;
  runs(): FakeClaudeRun[];
}

export const resultOf = (out: object): string =>
  JSON.stringify({ type: "result", subtype: "success", is_error: false, result: "", structured_output: out, modelUsage: {} });

export function writeFakeClaude(dir: string): FakeClaude {
  mkdirSync(dir, { recursive: true });
  const q = (s: string) => `'${s.replace(/'/g, "'\\''")}'`;
  const bin = join(dir, "claude");
  writeFileSync(bin, [
    "#!/bin/sh",
    `D=${q(dir)}`,
    'R="$D/run-$$"',
    'mkdir -p "$R"',
    `printf '%s\\n' "$@" > "$R/argv"`,
    '/usr/bin/env > "$R/env"',
    'pwd -P > "$R/cwd"',
    '/bin/cat > "$R/stdin"',
    'if [ -f past-sessions.txt ]; then /bin/cat past-sessions.txt > "$R/past"; /usr/bin/stat -f %Lp past-sessions.txt > "$R/pastmode"; fi',
    'N=$(/bin/ls -d "$D"/run-* | /usr/bin/wc -l | /usr/bin/tr -d " ")',
    'MODE=$(/bin/cat "$D/mode" 2>/dev/null)',
    'case "$MODE" in',
    "  sleep) /bin/sleep 30 ;;",
    "  big) /usr/bin/yes xxxxxxxxxxxxxxx | /usr/bin/head -c 400000 ;;",
    "  fail) exit 3 ;;",
    '  *) if [ -f "$D/result-$N.json" ]; then /bin/cat "$D/result-$N.json"; else /bin/cat "$D/result.json"; fi ;;',
    "esac",
    "",
  ].join("\n"));
  chmodSync(bin, 0o755);
  writeFileSync(join(dir, "result.json"), resultOf({ verdict: "answer", text: "It is a small README." }));
  return {
    dir, bin,
    mode: (m) => writeFileSync(join(dir, "mode"), m),
    answer: (out, n) => writeFileSync(join(dir, n ? `result-${n}.json` : "result.json"), resultOf(out)),
    runs: () => readdirSync(dir).filter((f) => f.startsWith("run-")).map((f) => {
      const r = join(dir, f);
      const read = (n: string) => (existsSync(join(r, n)) ? readFileSync(join(r, n), "utf8") : "");
      const env: Record<string, string> = {};
      for (const line of read("env").split("\n")) { const i = line.indexOf("="); if (i > 0) env[line.slice(0, i)] = line.slice(i + 1); }
      return { pid: Number(f.slice(4)), argv: read("argv").split("\n").slice(0, -1), env, cwd: read("cwd").trim(), stdin: read("stdin"),
        past: read("past"), pastMode: read("pastmode").trim() };
    }).sort((a, b) => a.pid - b.pid),
  };
}
