/** WP1-C4 (spec D5 v2 §6.2, §11.2 `launcher fail-open`, H-11; K0-01): launcher `<dir>/dock-hook.sh` —
 *  tekst, rozpoznanie (`parseLauncher`) i zachowanie pod prawdziwym `/bin/sh`: zawsze kod 0, nic na
 *  stdout/stderr, 7 zmiennych K0-01 wyczyszczonych, `MC_HOOK_PPID=$PPID`. Bez Pythona; „node” w
 *  przypadkach awarii to atrapy (skrypty sh), w przypadku wysyłki — prawdziwy node i shim
 *  `dock-hook.cjs` zbudowany obok `MC_DOCKD_BUNDLE` (scripts/test.mjs). */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createServer, type IncomingMessage } from "node:http";
import { existsSync } from "node:fs";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { LAUNCHER_HEADER, LAUNCHER_MODE, LAUNCHER_NAME, LAUNCHER_UNSET, launcherScript, parseLauncher } from "./launcher";
import { shimCommand } from "./table";
import { shellSplit } from "./shell";

const APP_NODE = "/Applications/moduleONE.app/Contents/Helpers/node";
const APP_SHIM = "/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs";
const K0_01_UNSET = ["NODE_OPTIONS", "NODE_PATH", "NODE_USE_ENV_PROXY", "HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"];
const SID = "abcdef12-3456-7890-abcd-ef1234567890";
const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const SHIM = BUNDLE ? join(dirname(BUNDLE), "dock-hook.cjs") : null;

async function tempDir(t: { after(fn: () => Promise<void>): void }, prefix = "mc-launcher-"): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), prefix));
  t.after(() => rm(dir, { recursive: true, force: true }));
  return dir;
}

/** Zapis launchera jak instalator (0600, bez bitu x). */
async function writeLauncher(dir: string, node: string, shim: string): Promise<string> {
  const path = join(dir, LAUNCHER_NAME);
  await writeFile(path, launcherScript(node, shim), { mode: LAUNCHER_MODE });
  await chmod(path, LAUNCHER_MODE);
  return path;
}

/** Wykonywalny skrypt sh udający node. */
async function fakeNode(dir: string, name: string, body: string): Promise<string> {
  const path = join(dir, name);
  await writeFile(path, `#!/bin/sh\n${body}\n`, { mode: 0o700 });
  return path;
}

interface RunResult { code: number | null; signal: NodeJS.Signals | null; stdout: string; stderr: string; ms: number }
/** `/bin/sh <launcher> …args` tak, jak polecenie hooka z ustawień (`MC_DOCK=2 /bin/sh <dir>/dock-hook.sh …`). */
function runLauncher(launcher: string, args: string[], env: NodeJS.ProcessEnv, input = "", shell = "/bin/sh"): Promise<RunResult> {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const child = spawn(shell, [launcher, ...args], { env: { MC_DOCK: "2", ...env }, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (c: Buffer) => { stdout += c.toString("utf8"); });
    child.stderr.on("data", (c: Buffer) => { stderr += c.toString("utf8"); });
    child.stdin.on("error", () => undefined);
    const timer = setTimeout(() => child.kill("SIGKILL"), 8000);
    child.on("error", reject);
    child.on("close", (code, signal) => { clearTimeout(timer); resolve({ code, signal, stdout, stderr, ms: Date.now() - started }); });
    child.stdin.end(input);
  });
}

const baseEnv = (): NodeJS.ProcessEnv => ({ PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: process.env.HOME ?? tmpdir() });

test("launcherScript: tekst §6.2 dla bundla moduleONE — 7 zmiennych K0-01, bez exec, zawsze exit 0", () => {
  assert.equal(launcherScript(APP_NODE, APP_SHIM), [
    "#!/bin/sh",
    "# moduleONE: launcher hooków tablicy. Zapisany przez `dockd hooks install` — nie edytuj.",
    "N=/Applications/moduleONE.app/Contents/Helpers/node",
    "S=/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs",
    `[ -x "$N" ] && [ -r "$S" ] || exit 0`,
    "unset NODE_OPTIONS NODE_PATH NODE_USE_ENV_PROXY HTTP_PROXY HTTPS_PROXY http_proxy https_proxy",
    `{ MC_HOOK_PPID=$PPID "$N" "$S" "$@"; } >/dev/null 2>&1`,
    "exit 0",
    "",
  ].join("\n"));
  assert.deepEqual([...LAUNCHER_UNSET], K0_01_UNSET, "dokładnie lista K0-01");
  assert.ok(Object.isFrozen(LAUNCHER_UNSET));
  assert.equal(LAUNCHER_MODE, 0o600);
  assert.equal(LAUNCHER_NAME, "dock-hook.sh");
  const text = launcherScript(APP_NODE, APP_SHIM);
  assert.equal(/\bexec\b/.test(text), false, "bez exec: kod 0 także, gdy node zostanie zabity");
  assert.ok(text.endsWith("\nexit 0\n"));
  assert.ok(text.startsWith(LAUNCHER_HEADER));
  // Ścieżki ze spacją i apostrofem przez shellQuote (jak shlex.quote).
  assert.match(launcherScript("/Users/Jan Kowalski/O'Brien/node", APP_SHIM),
    /\nN='\/Users\/Jan Kowalski\/O'"'"'Brien\/node'\nS=\/Applications\//);
});

test("launcherScript: ścieżka względna, pusta albo z NUL → RangeError", () => {
  for (const bad of ["node", "./node", "", "~/node", "/x\0/node"]) {
    assert.throws(() => launcherScript(bad, APP_SHIM), RangeError, JSON.stringify(bad));
    assert.throws(() => launcherScript(APP_NODE, bad), RangeError, JSON.stringify(bad));
  }
  assert.throws(() => launcherScript(undefined as unknown as string, APP_SHIM), RangeError);
});

test("parseLauncher: roundtrip dla ścieżek ze spacją, apostrofem, unicode, $, ` i nową linią", () => {
  const cases: Array<[string, string]> = [
    [APP_NODE, APP_SHIM],
    ["/Users/x/Applications/moduleONE.app/Contents/Helpers/node", "/Users/x/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs"],
    ["/opt/homebrew/bin/node", "/Users/x/dev/core/packages/daemon/dist/dock-hook.cjs"],
    ["/Users/Jan Kowalski/node", "/Users/Jan Kowalski/dist/dock-hook.cjs"],
    ["/Users/o'brien/n'o'd'e", "/tmp/'/dock-hook.cjs"],
    ["/Users/zażółć/gęślą jaźń/node", "/Users/żółw/dock-hook.cjs"],
    ["/tmp/$HOME/`id`/node", "/tmp/\"q\"\\b/dock-hook.cjs"],
    ["/tmp/nowa\nlinia/node", "/tmp/a\n\nb/dock-hook.cjs"],
    ["/tmp/~x/node", "/tmp/a=b,c:d@e%f+g/dock-hook.cjs"],
  ];
  for (const [node, shim] of cases) {
    assert.deepEqual(parseLauncher(launcherScript(node, shim)), { node, shim }, JSON.stringify([node, shim]));
  }
});

test("parseLauncher: launcher zmieniony ręcznie, inny format albo cudzy plik → null", () => {
  const good = launcherScript(APP_NODE, APP_SHIM);
  const edits: Array<[string, string]> = [
    ["dopisana linia", good + "echo x\n"],
    ["brak końcowej nowej linii", good.slice(0, -1)],
    ["exit 1", good.replace("exit 0\n", "exit 1\n").replace(/exit 0\n$/, "exit 1\n")],
    ["mniej zmiennych w unset", good.replace(" http_proxy https_proxy", "")],
    ["exec zamiast wywołania", good.replace(`MC_HOOK_PPID=$PPID "$N"`, `exec "$N"`)],
    ["tekst §6.2 bez grupy (komunikat powłoki o sygnale na stderr)", good.replace(`{ MC_HOOK_PPID=$PPID "$N" "$S" "$@"; } >/dev/null 2>&1`, `MC_HOOK_PPID=$PPID "$N" "$S" "$@" >/dev/null 2>&1`)],
    ["CRLF", good.replace(/\n/g, "\r\n")],
    ["spacja na końcu linii N", good.replace("/Helpers/node\n", "/Helpers/node \n")],
    ["BOM", "\uFEFF" + good],
    ["inny komentarz", good.replace("nie edytuj", "edytuj")],
    ["N w cudzysłowie podwójnym", good.replace(`N=${APP_NODE}`, `N="${APP_NODE}"`)],
    ["N w apostrofach bez potrzeby", good.replace(`N=${APP_NODE}`, `N='${APP_NODE}'`)],
    ["N względne", good.replace(`N=${APP_NODE}`, "N=node")],
    ["N ze spacją bez cudzysłowu", good.replace(`N=${APP_NODE}`, "N=/a b/node")],
    ["zamienione N i S", good.replace(`N=${APP_NODE}\nS=${APP_SHIM}`, `S=${APP_SHIM}\nN=${APP_NODE}`)],
    ["shim Pythona (dock-hook.py)", "#!/usr/bin/env python\n\"\"\"Klient hooków tablicy agentów\"\"\"\nimport argparse\n"],
    ["pusty", ""],
  ];
  for (const [name, text] of edits) {
    assert.notEqual(text, good, name);
    assert.equal(parseLauncher(text), null, name);
  }
  assert.equal(parseLauncher(null as unknown as string), null);
  assert.equal(parseLauncher(Buffer.from(good) as unknown as string), null, "tylko tekst (dekodowanie robi wołający)");
});

test("polecenie shima z table.ts wskazuje launcher: MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe …", () => {
  const argv = shellSplit(shimCommand("/Users/x/.modular-context/dock/" + LAUNCHER_NAME, "claude", 47823))!;
  assert.deepEqual(argv, ["MC_DOCK=2", "/bin/sh", "/Users/x/.modular-context/dock/dock-hook.sh", "--observe", "--agent", "claude", "--port", "47823"]);
});

test("launcher fail-open", async (t) => {
  const dir = await tempDir(t);
  const shimFile = join(dir, "dock-hook.cjs");
  await writeFile(shimFile, "// atrapa shima\n");
  const args = ["--observe", "--agent", "claude", "--port", "47999"];
  const silent = (r: RunResult, label: string) => {
    assert.equal(r.code, 0, `${label}: kod ${r.code} (sygnał ${r.signal})`);
    assert.equal(r.stdout, "", `${label}: stdout`);
    assert.equal(r.stderr, "", `${label}: stderr`);
  };

  await t.test("nieistniejący N → 0, cisza", async () => {
    silent(await runLauncher(await writeLauncher(dir, join(dir, "nie-ma-node"), shimFile), args, baseEnv(), "{}"), "brak N");
  });

  await t.test("N bez bitu x albo brak S → 0, N nieuruchomiony", async () => {
    const marker = join(dir, "uruchomiono");
    const body = `: > ${JSON.stringify(marker)}`;
    const notExec = await fakeNode(dir, "node-600", body);
    await chmod(notExec, 0o600);
    silent(await runLauncher(await writeLauncher(dir, notExec, shimFile), args, baseEnv()), "N 0600");
    assert.equal(existsSync(marker), false, "N bez bitu x nie jest uruchamiany");
    const exec = await fakeNode(dir, "node-ok", body);
    silent(await runLauncher(await writeLauncher(dir, exec, join(dir, "nie-ma.cjs")), args, baseEnv()), "brak S");
    assert.equal(existsSync(marker), false, "bez S node nie jest uruchamiany");
    silent(await runLauncher(await writeLauncher(dir, exec, shimFile), args, baseEnv()), "N i S są");
    assert.equal(existsSync(marker), true, "kontrola: z N i S atrapa się uruchamia");
  });

  await t.test("N z kodem 7, N drukujący na stdout/stderr, N zabity SIGKILL/SIGSEGV → 0, cisza (także komunikat powłoki o sygnale)", async () => {
    silent(await runLauncher(await writeLauncher(dir, await fakeNode(dir, "node-7", "exit 7"), shimFile), args, baseEnv()), "kod 7");
    const noisy = await fakeNode(dir, "node-noisy", `echo '{"hookSpecificOutput":{"decision":"allow"}}'\necho 'Warning: node' >&2\nexit 3`);
    silent(await runLauncher(await writeLauncher(dir, noisy, shimFile), args, baseEnv()), "drukujący");
    silent(await runLauncher(await writeLauncher(dir, await fakeNode(dir, "node-kill", "kill -9 $$"), shimFile), args, baseEnv()), "SIGKILL");
    silent(await runLauncher(await writeLauncher(dir, await fakeNode(dir, "node-segv", "kill -SEGV $$"), shimFile), args, baseEnv()), "SIGSEGV");
    // /bin/sh macOS da się przełączyć (/private/var/select/sh → bash | dash | zsh): każda powłoka milczy.
    const killed = await writeLauncher(dir, await fakeNode(dir, "node-kill2", "kill -9 $$"), shimFile);
    for (const shell of ["/bin/bash", "/bin/dash", "/bin/zsh", "/bin/ksh"].filter((p) => existsSync(p))) {
      silent(await runLauncher(killed, args, baseEnv(), "", shell), `SIGKILL pod ${shell}`);
    }
  });

  await t.test("7 zmiennych K0-01 wyczyszczonych, reszta env, argumenty i stdin przekazane, MC_HOOK_PPID = $PPID (H-11)", async () => {
    const out = join(dir, "dump");
    const dump = await fakeNode(dir, "node-dump",
      `env > "$MC_TEST_OUT.env"\nfor a in "$@"; do printf '%s\\0' "$a"; done > "$MC_TEST_OUT.args"\ncat > "$MC_TEST_OUT.stdin"`);
    const env: NodeJS.ProcessEnv = { ...baseEnv(), MC_TEST_OUT: out, MC_TERMINAL_ID: "mc-3", CLAUDE_CODE_ENTRYPOINT: "cli",
      ...Object.fromEntries(K0_01_UNSET.map((k) => [k, k === "NODE_OPTIONS" ? "--require=/nie/ma" : "http://127.0.0.1:9"])) };
    const extra = [...args, "ze spacją", "", "$HOME"];
    silent(await runLauncher(await writeLauncher(dir, dump, shimFile), extra, env, "payload ze stdin\n"), "zrzut");
    const vars = new Map((await readFile(out + ".env", "utf8")).split("\n").filter(Boolean).map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1)]));
    for (const k of K0_01_UNSET) assert.equal(vars.has(k), false, `${k} wyczyszczone`);
    assert.equal(vars.get("MC_TERMINAL_ID"), "mc-3");
    assert.equal(vars.get("CLAUDE_CODE_ENTRYPOINT"), "cli", "entrypoint dochodzi do shima (O-12)");
    assert.equal(vars.get("MC_DOCK"), "2");
    assert.equal(vars.get("MC_HOOK_PPID"), String(process.pid), "H-11: $PPID launchera = proces, który uruchomił hook");
    const argv = (await readFile(out + ".args", "utf8")).split("\0").slice(0, -1);
    assert.deepEqual(argv, [shimFile, ...extra], "pierwszy argument node to S, potem \"$@\" bez zmian");
    assert.equal(await readFile(out + ".stdin", "utf8"), "payload ze stdin\n", "stdin hooka trafia do node");
  });

  await t.test("ścieżki ze spacją i apostrofem działają pod /bin/sh", async () => {
    const odd = join(dir, "Jan Kowalski", "O'Brien $x");
    await mkdir(odd, { recursive: true });
    const marker = join(dir, "odd-ran");
    const node = await fakeNode(odd, "no de", `printf '%s' "$1" > ${JSON.stringify(marker)}`);
    const shim = join(odd, "dock hook.cjs");
    await writeFile(shim, "//\n");
    const launcher = await writeLauncher(odd, node, shim);
    assert.deepEqual(parseLauncher(await readFile(launcher, "utf8")), { node, shim });
    silent(await runLauncher(launcher, args, baseEnv()), "dziwne ścieżki");
    assert.equal(await readFile(marker, "utf8"), shim);
  });

  await t.test("prawdziwy node + shim: NODE_OPTIONS=--require=/nie/ma i proxy z env nie psują wysyłki", async (st) => {
    if (!SHIM || !existsSync(SHIM)) return st.skip("brak dock-hook.cjs obok MC_DOCKD_BUNDLE (uruchom przez scripts/test.mjs)");
    const received: Array<{ path: string; body: Record<string, unknown> }> = [];
    const server = createServer((req: IncomingMessage, res) => {
      let raw = "";
      req.on("data", (c: Buffer) => { raw += c.toString("utf8"); });
      req.on("end", () => { received.push({ path: req.url ?? "", body: JSON.parse(raw) }); res.writeHead(200, { "Content-Type": "application/json" }); res.end("{}"); });
    });
    await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
    st.after(() => new Promise<void>((r) => server.close(() => r())));
    const port = (server.address() as { port: number }).port;
    const hostile: NodeJS.ProcessEnv = { ...baseEnv(), NODE_OPTIONS: "--require=/nie/ma", NODE_PATH: "/nie/ma", NODE_USE_ENV_PROXY: "1",
      HTTP_PROXY: "http://127.0.0.1:9", HTTPS_PROXY: "http://127.0.0.1:9", http_proxy: "http://127.0.0.1:9", https_proxy: "http://127.0.0.1:9" };
    const payload = JSON.stringify({ session_id: SID, hook_event_name: "Stop" });
    // Kontrola czułości: bez launchera ten sam env psuje node (moduł z --require nie istnieje).
    const direct = await new Promise<number | null>((resolve) => {
      const child = spawn(process.execPath, [SHIM, "--observe", "--port", String(port)], { env: hostile, stdio: ["pipe", "ignore", "ignore"] });
      child.on("close", (code) => resolve(code));
      child.stdin.on("error", () => undefined);
      child.stdin.end(payload);
    });
    assert.notEqual(direct, 0, "kontrola: node bez launchera z NODE_OPTIONS=--require=/nie/ma nie startuje");
    assert.equal(received.length, 0);
    const launcher = await writeLauncher(dir, process.execPath, SHIM);
    silent(await runLauncher(launcher, ["--observe", "--agent", "claude", "--port", String(port)], hostile, payload), "wrogie env");
    assert.equal(received.length, 1, "POST /hook/observe doszedł mimo NODE_OPTIONS i proxy");
    assert.equal(received[0].path, "/hook/observe");
    assert.equal(received[0].body.session_id, SID);
    assert.equal(received[0].body.mc_ppid, process.pid, "H-11: mc_ppid = proces, który uruchomił launcher (MC_HOOK_PPID)");
    assert.notEqual(received[0].body.mc_pid, process.pid);
  });
});
