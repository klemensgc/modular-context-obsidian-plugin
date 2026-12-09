/** host-app.ts (review kroku 11): focusHost dla Terminal.app — mismatch nie jest „focused". */
import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { focusHost } from "./host-app";
import { hostOsaRunner } from "../host-osa";
import { OSA_TIMEOUT_MS, TerminalApp, type FocusTabResult, type OsaResult, type TerminalAppLike } from "../terminal-app";

function ta(results: FocusTabResult[]): TerminalAppLike & { calls: string[] } {
  const calls: string[] = [];
  return {
    calls, lastTcc: "not-checked",
    listTabs: async () => ({ ok: true, tabs: [] }), readTab: async () => ({ ok: false, error: "notfound" }),
    sendToTab: async () => "notfound", openInNewWindow: async () => ({ ok: false, error: "error" }), probeTcc: async () => "ok",
    focusTab: async (tty) => { calls.push(tty); return results.shift() ?? "mismatch"; },
  };
}

test("focusHost Terminal: focused → true; mismatch → jedna powtórka; dwa razy mismatch → false; zły tty bez osascript", async () => {
  const h = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [1] };
  const a = ta(["focused"]);
  assert.equal(await focusHost(h, a), true);
  assert.equal(a.calls.length, 1);
  const b = ta(["mismatch", "focused"]);
  assert.equal(await focusHost(h, b), true);
  assert.equal(b.calls.length, 2);
  const c = ta(["mismatch", "mismatch"]);
  assert.equal(await focusHost(h, c), false);
  assert.equal(c.calls.length, 2);
  const d = ta(["focused"]);
  assert.equal(await focusHost({ ...h, tty: "/dev/pts/1" }, d), false);
  assert.equal(d.calls.length, 0);
});

// ── WP1-C9: osascript wyłącznie wykonawcą TerminalApp (pod aplikacją ramka `osa`, K0-04) ────────────

test("focusHost iTerm: osascript przez terminalApp.osa (tty w argv po --, 3 s), bez czekania na wynik; zły tty bez wywołania", async () => {
  const runs: { args: string[]; ms: number }[] = [];
  let release!: (r: OsaResult) => void;
  const a = { ...ta([]), osa: (args: string[], ms: number) => { runs.push({ args, ms }); return new Promise<OsaResult>((r) => { release = r; }); } };
  // appPath null: zły tty nie może spaść do `open -a` (test nie uruchamia żadnej aplikacji).
  const h = { app: "iTerm2", appPath: null, tty: "/dev/ttys007", chain: [1] };
  assert.equal(await focusHost(h, a), true, "nie czeka na osascript (jak dawniej)");
  assert.equal(runs.length, 1);
  assert.equal(runs[0].ms, OSA_TIMEOUT_MS.focus);
  assert.deepEqual(runs[0].args.slice(-2), ["--", "/dev/ttys007"]);
  assert.ok(runs[0].args.includes('tell application "iTerm2"'));
  assert.ok(runs[0].args.every((x, i) => i % 2 === 1 || x === "-e" || i >= runs[0].args.length - 2), "pary -e, potem -- i tty");
  assert.equal(a.calls.length, 0, "focusTab Terminala nie wołany");
  release({ stdout: "", stderr: "", code: 0, killed: false });
  assert.equal(await focusHost({ ...h, tty: "/dev/pts/1" }, a), false);
  assert.equal(runs.length, 1);
  // Wykonawca rzuca albo odrzuca — focusHost nie rzuca.
  assert.equal(await focusHost(h, { ...ta([]), osa: () => { throw new Error("x"); } }), true);
  assert.equal(await focusHost(h, { ...ta([]), osa: () => Promise.reject(new Error("x")) }), true);
});

test("focusHost pod aplikacją: Terminal i iTerm idą ramką osa (hostOsaRunner); bez hosta NO_HOST — żaden lokalny osascript", async () => {
  const frames: { argv: string[]; timeoutMs: number }[] = [];
  let present = false;
  const registry = { osaHost: () => (present ? { osa: async (argv: string[], timeoutMs: number) => { frames.push({ argv, timeoutMs }); return { stdout: "ok\u001f1\u001f/dev/ttys004\n", stderr: "", code: 0, killed: false }; } } : null) };
  const app = new TerminalApp({ run: hostOsaRunner(registry) });
  const term = { app: "Terminal", appPath: null, tty: "/dev/ttys004", chain: [1] };
  assert.equal(await focusHost(term, app), false, "bez aplikacji: NO_HOST → error");
  present = true;
  assert.equal(await focusHost(term, app), true);
  assert.equal(await focusHost({ app: "iTerm2", appPath: null, tty: "/dev/ttys005", chain: [1] }, app), true);
  await new Promise((r) => setImmediate(r));
  assert.equal(frames.length, 2);
  assert.equal(frames[0].argv.length, 4, "Terminal: jeden -e (spakowany skrypt) + -- + tty");
  assert.deepEqual(frames[1].argv.slice(-2), ["--", "/dev/ttys005"]);
  assert.match(frames[1].argv[1], /tell application "iTerm2"/);
});

test("host-app.ts: brak bezpośredniego execFile(\"/usr/bin/osascript\" (WP1-C9, test akceptacyjny)", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("MC_DAEMON_ROOT nieustawione (test spoza scripts/test.mjs)");
  const src = await readFile(join(root, "src/core/host-app.ts"), "utf8");
  assert.equal(src.includes('execFile("/usr/bin/osascript"'), false);
  assert.equal(/osascript["']\s*,/.test(src), false, "żadnego spawnu osascript z tablicą argumentów");
});
