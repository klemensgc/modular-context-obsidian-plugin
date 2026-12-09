/** WP1-C8 (spec D5 v2 D5-21, §4.1; K0-15, K0-15d): `loginShellVar` — jedna zmienna z powłoki logowania dla
 *  ostrzeżenia `claude-config-dir`. Jak w `login-env.test.ts`: żaden test nie uruchamia `/bin/zsh -lc`;
 *  jednostki dostają atrapę `run`, ścieżka prawdziwego procesu (`runBounded`) — atrapę powłoki w `/bin/sh`,
 *  która wykonuje prawdziwy skrypt sondy (`printenv`) po „profilu” z katalogu tymczasowego. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LOGIN_ENV_TIMEOUT_MS, LOGIN_SHELL, loginShellVar, parseLoginShellVar, type RunOptions, type RunResult, type Runner } from "./login-env";

const OK: Omit<RunResult, "stdout"> = { code: 0, signal: null, timedOut: false, truncated: false, matched: true, error: null };

/** Proces albo grupa (`pid < 0`) zniknęły (ESRCH) w ciągu `ms` — zombie czeka chwilę na zebranie przez launchd. */
async function goneWithin(pid: number, ms: number): Promise<boolean> {
  const end = Date.now() + ms;
  for (;;) {
    try { process.kill(pid, 0); } catch { return true; }
    if (Date.now() > end) return false;
    await new Promise((r) => setTimeout(r, 50));
  }
}

test("parseLoginShellVar: wartość między znacznikami bez końcowego \\n z printenv; brak zmiennej i brak znacznika → null", () => {
  const S = "__S__";
  const E = "__E__";
  assert.equal(parseLoginShellVar(Buffer.from(`śmieci profilu\n${S}/z/profilu\n${E}bye`), S, E), "/z/profilu");
  assert.equal(parseLoginShellVar(Buffer.from(`${S}\n${E}`), S, E), "", "zmienna ustawiona na pusty napis");
  assert.equal(parseLoginShellVar(Buffer.from(`${S}${E}`), S, E), null, "printenv bez wyjścia = brak zmiennej");
  assert.equal(parseLoginShellVar(Buffer.from(`${S}/x\n`), S, E), null, "bez znacznika końca");
  assert.equal(parseLoginShellVar(Buffer.from("/x\n__E__"), S, E), null, "bez znacznika początku");
  assert.equal(parseLoginShellVar(Buffer.from(`${S}/a b\n/c\n${E}`), S, E), "/a b\n/c", "wartość wielowierszowa");
});

test("loginShellVar: /bin/zsh -lc, nazwa jako argument pozycyjny (nie w skrypcie), limit 3 s, env K0-03a + tożsamość, cwd = HOME", async () => {
  const calls: Array<{ file: string; args: readonly string[]; opts: RunOptions }> = [];
  const run: Runner = async (file, args, opts) => {
    calls.push({ file, args, opts });
    return { ...OK, stdout: Buffer.from(`Last login\n${args[3]}/z/powloki\n${args[4]}`) };
  };
  const env = { HOME: "/Users/u", USER: "u", PATH: "/usr/bin", CLAUDECODE: "1", NODE_OPTIONS: "--require x", TERM_PROGRAM: "iTerm.app" };
  assert.equal(await loginShellVar("CLAUDE_CONFIG_DIR", { run, env }), "/z/powloki");
  assert.equal(calls.length, 1);
  const [c] = calls;
  assert.equal(c.file, LOGIN_SHELL);
  assert.equal(c.args[0], "-lc");
  assert.ok(!c.args[1].includes("CLAUDE_CONFIG_DIR"), "nazwa nie trafia do tekstu skryptu");
  assert.equal(c.args[5], "CLAUDE_CONFIG_DIR");
  assert.equal(c.opts.timeoutMs, LOGIN_ENV_TIMEOUT_MS);
  assert.equal(LOGIN_ENV_TIMEOUT_MS, 3000);
  assert.equal(c.opts.cwd, "/Users/u");
  assert.deepEqual(c.opts.env, { HOME: "/Users/u", USER: "u", PATH: "/usr/bin" }, "bez CLAUDECODE, NODE_OPTIONS, TERM_*");
  assert.ok(c.opts.until && c.args[4] && c.opts.until.toString() === c.args[4], "wynik gotowy po znaczniku końca");
});

test("loginShellVar: zła nazwa → null bez procesu; porażka powłoki (czas, błąd, za duże wyjście, wyjątek) → null", async () => {
  let n = 0;
  const never: Runner = async () => { n++; throw new Error("nie powinno"); };
  for (const bad of ["", "1A", "A-B", "A B", "$(id)", "A=B"]) assert.equal(await loginShellVar(bad, { run: never }), null, bad);
  assert.equal(n, 0);
  const fail = (over: Partial<RunResult>): Runner => async () => ({ ...OK, matched: false, code: null, stdout: Buffer.alloc(0), ...over });
  assert.equal(await loginShellVar("X", { run: fail({ timedOut: true }) }), null);
  assert.equal(await loginShellVar("X", { run: fail({ error: "ENOENT" }) }), null);
  assert.equal(await loginShellVar("X", { run: async (_f, a) => ({ ...OK, truncated: true, stdout: Buffer.from(`${a[3]}x\n${a[4]}`) }) }), null);
  assert.equal(await loginShellVar("X", { run: never }), null, "wyjątek runnera nie wychodzi");
});

test("loginShellVar przez prawdziwy proces: atrapa powłoki wykonuje skrypt sondy po „profilu”; eksport → wartość, bez eksportu i brak → null; zawieszony profil → limit", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-login-var-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  // Atrapa `/bin/zsh -lc <skrypt> zsh <start> <end> <nazwa>`: „profil” z $HOME/profile, potem skrypt sondy.
  const shell = join(dir, "fake-zsh");
  await writeFile(shell, `#!/bin/sh\n[ "$1" = "-lc" ] || exit 9\nscript="$2"\nshift 2\n. "$HOME/profile"\nexec /bin/sh -c "$script" "$@"\n`);
  await chmod(shell, 0o755);
  await writeFile(join(dir, "profile"), "echo 'witaj z profilu'\nexport CLAUDE_CONFIG_DIR=\"$HOME/inny katalog\"\nNIEEKSPORTOWANA=/x\n");
  const env = { HOME: dir };
  // Tu sprawdzana jest treść (eksport, brak zmiennej), nie limit: 10 s zamiast domyślnych 3 s, bo przy obciążonym,
  // równoległym przebiegu (K0-40b) atrapa + `/bin/sh` + `printenv` mogą nie zmieścić się w 3 s. Domyślne 3 s
  // przypina test z atrapą `run` wyżej.
  const roomy = { shell, env, timeoutMs: 10_000 };
  assert.equal(await loginShellVar("CLAUDE_CONFIG_DIR", roomy), `${dir}/inny katalog`);
  assert.equal(await loginShellVar("NIEEKSPORTOWANA", roomy), null, "zmienna powłoki bez export nie dociera do Claude Code");
  assert.equal(await loginShellVar("MC_NIE_MA_TAKIEJ", roomy), null);

  // Zawieszony profil: limit 3 s przerywa go, a SIGKILL dostaje cała grupa atrapy (powłoka i `sleep`). Sprawdzane
  // zachowanie, nie dokładny czas: wynik bez czekania na `sleep 30` i brak wiszących procesów.
  await writeFile(join(dir, "profile"), `echo $$ > "$HOME/leader.pid"\nsleep 30\n`);
  const started = Date.now();
  assert.equal(await loginShellVar("CLAUDE_CONFIG_DIR", { shell, env, timeoutMs: 3000 }), null);
  const elapsed = Date.now() - started;
  assert.ok(elapsed < 20_000, `limit nie przerwał zawieszonego profilu (${elapsed} ms)`);
  const leader = Number((await readFile(join(dir, "leader.pid"), "utf8")).trim());
  assert.ok(leader > 0, "atrapa nie zapisała PID przed limitem");
  t.after(() => { try { process.kill(-leader, "SIGKILL"); } catch {} });
  assert.equal(await goneWithin(-leader, 5000), true, "grupa atrapy (powłoka i sleep) dostała SIGKILL");
});
