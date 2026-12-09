/** Parser argumentów `mo` bez zależności (projekt.md §c). `--` oddziela polecenie potomne;
 *  wszystko po nim przechodzi bez zmian (mo nie podstawia odwołań w argumentach). */

export type Command = "run" | "read" | "request" | "list" | "status" | "whoami" | "help" | "version";

export interface Parsed {
  command: Command;
  names: string[];
  env: Array<{ name: string; ref: string }>;
  envFiles: string[];
  stdin: string | null;
  reason: string | null;
  uses: number | null;
  wait: number;
  noMask: boolean;
  reveal: boolean;
  noNewline: boolean;
  json: boolean;
  argv: string[];
}

export class UsageError extends Error {}

export const DEFAULT_WAIT = 100;
export const MAX_WAIT = 600;
const ENV_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;

const ALLOWED: Record<Command, string[]> = {
  run: ["--env", "--env-file", "--stdin", "--reason", "--uses", "--wait", "--no-mask"],
  read: ["--reveal", "--reason", "-n"],
  request: ["--reveal", "--uses", "--reason", "--wait"],
  list: ["--json"],
  status: ["--json"],
  whoami: ["--json"],
  help: [],
  version: [],
};

function intArg(flag: string, raw: string | undefined, min: number, max: number): number {
  if (raw === undefined || !/^\d+$/.test(raw)) throw new UsageError(`${flag} needs a whole number`);
  const n = Number(raw);
  if (n < min || n > max) throw new UsageError(`${flag} must be between ${min} and ${max}`);
  return n;
}

export function parseArgs(input: string[]): Parsed {
  const out: Parsed = {
    command: "help", names: [], env: [], envFiles: [], stdin: null, reason: null, uses: null,
    wait: DEFAULT_WAIT, noMask: false, reveal: false, noNewline: false, json: false, argv: [],
  };
  const first = input[0];
  if (first === undefined || first === "help" || first === "--help" || first === "-h") return out;
  if (first === "--version" || first === "-v" || first === "version") return { ...out, command: "version" };
  if (!(first in ALLOWED)) throw new UsageError(`unknown command ${first}`);
  out.command = first as Command;
  const allowed = ALLOWED[out.command];
  for (let i = 1; i < input.length; i++) {
    let arg = input[i];
    if (arg === "--") { out.argv = input.slice(i + 1); break; }
    let inline: string | undefined;
    if (arg.startsWith("--") && arg.includes("=")) {
      const eq = arg.indexOf("=");
      inline = arg.slice(eq + 1);
      arg = arg.slice(0, eq);
    }
    if (!arg.startsWith("-") || arg === "-") { out.names.push(arg); continue; }
    if (arg === "--help" || arg === "-h") return { ...out, command: "help" };
    if (!allowed.includes(arg)) throw new UsageError(`${arg} is not an option of mo ${out.command}`);
    const value = (): string => {
      if (inline !== undefined) return inline;
      const v = input[++i];
      if (v === undefined) throw new UsageError(`${arg} needs a value`);
      return v;
    };
    switch (arg) {
      case "--env": {
        const v = value();
        const eq = v.indexOf("=");
        if (eq <= 0) throw new UsageError("--env needs VAR=mo://NAME");
        const name = v.slice(0, eq);
        if (!ENV_NAME.test(name)) throw new UsageError(`--env: ${name} is not a valid variable name`);
        out.env.push({ name, ref: v.slice(eq + 1) });
        break;
      }
      case "--env-file": out.envFiles.push(value()); break;
      case "--stdin":
        if (out.stdin !== null) throw new UsageError("--stdin can be given once");
        out.stdin = value();
        break;
      case "--reason": out.reason = value(); break;
      case "--uses": out.uses = intArg("--uses", value(), 1, 1000); break;
      case "--wait": out.wait = intArg("--wait", value(), 0, MAX_WAIT); break;
      case "--no-mask": out.noMask = true; break;
      case "--reveal": out.reveal = true; break;
      case "-n": out.noNewline = true; break;
      case "--json": out.json = true; break;
    }
  }
  if (out.command === "run" && out.argv.length === 0) throw new UsageError("give the command after --");
  if (out.command !== "run" && out.argv.length > 0) throw new UsageError(`mo ${out.command} does not run a command`);
  if (out.command === "read" && out.names.length !== 1) throw new UsageError("mo read takes exactly one reference");
  if (out.command === "request" && out.names.length === 0) throw new UsageError("name at least one secret");
  if (["list", "status", "whoami"].includes(out.command) && out.names.length) throw new UsageError(`mo ${out.command} takes no names`);
  return out;
}
