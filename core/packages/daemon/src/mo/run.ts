/** Uruchomienie polecenia potomnego z sekretem w środowisku albo na stdin (odpowiednik `op run`).
 *  Wartość nigdy nie trafia do argv; stdout i stderr idą przez MaskStream (chyba że maskowanie
 *  jest wyłączone za zgodą na wypisanie). Sygnały przekazywane dziecku; kod wyjścia = kod dziecka
 *  albo 128 + numer sygnału. */
import { spawn } from "node:child_process";
import { constants } from "node:os";
import type { Writable } from "node:stream";
import { MaskStream, Pattern } from "./mask";
import { EXIT, M } from "./messages";

export interface RunOptions {
  argv: string[];
  env: NodeJS.ProcessEnv;
  stdinValue: string | null;
  patterns: Pattern[];
  mask: boolean;
  out?: Writable;
  err?: Writable;
}

const FORWARD: NodeJS.Signals[] = ["SIGINT", "SIGTERM", "SIGHUP", "SIGQUIT", "SIGUSR1", "SIGUSR2"];

export function runChild(opts: RunOptions): Promise<number> {
  const out = opts.out ?? process.stdout;
  const err = opts.err ?? process.stderr;
  return new Promise((resolve) => {
    const child = spawn(opts.argv[0], opts.argv.slice(1), {
      env: opts.env,
      stdio: [opts.stdinValue !== null ? "pipe" : "inherit", opts.mask ? "pipe" : "inherit", opts.mask ? "pipe" : "inherit"],
    });
    const handlers = FORWARD.map((sig) => {
      const h = () => { try { child.kill(sig); } catch { /* już nie żyje */ } };
      process.on(sig, h);
      return [sig, h] as const;
    });
    const cleanup = () => handlers.forEach(([sig, h]) => process.removeListener(sig, h));

    const pending: Array<Promise<void>> = [];
    if (opts.mask) {
      for (const [src, dst] of [[child.stdout, out], [child.stderr, err]] as const) {
        if (!src) continue;
        const m = new MaskStream(opts.patterns);
        src.pipe(m).pipe(dst, { end: false });
        pending.push(new Promise((r) => m.on("end", () => r())));
      }
    }
    if (child.stdin && opts.stdinValue !== null) {
      child.stdin.on("error", () => { /* dziecko nie czyta stdin — EPIPE nie jest błędem mo */ });
      child.stdin.end(opts.stdinValue);
    }
    let done = false;
    child.on("error", (e: NodeJS.ErrnoException) => {
      if (done) return;
      done = true;
      cleanup();
      err.write(`${M.commandNotFound(opts.argv[0])}\n`);
      resolve(e.code === "ENOENT" || e.code === "EACCES" ? EXIT.commandNotFound : EXIT.usage);
    });
    child.on("close", (code, signal) => {
      if (done) return;
      done = true;
      cleanup();
      const result = code ?? 128 + ((signal && constants.signals[signal]) || 1);
      Promise.all(pending).then(() => resolve(result));
    });
  });
}
