/** hooks/shell.ts: `shellQuote` 1:1 z `shlex.quote` (wyniki Pythona wpisane na sztywno — test nie
 *  uruchamia python3) i `shellSplit` jako jego odwrotność; `shellSplit` z hooks-check.ts to ta sama funkcja. */
import test from "node:test";
import assert from "node:assert/strict";
import { shellQuote, shellSplit } from "./shell";
import { shellSplit as shellSplitFromHooksCheck } from "../hooks-check";

/** [wejście, wynik `shlex.quote(wejście)`] — CPython 3.14 (`python3 -c 'import shlex; print(repr(shlex.quote(s)))'`). */
const SHLEX_QUOTE: ReadonlyArray<readonly [string, string]> = [
  ["", "''"],
  ["abc", "abc"],
  ["a b", "'a b'"],
  ["it's", `'it'"'"'s'`],
  ["x'y'z", `'x'"'"'y'"'"'z'`],
  ["$HOME", "'$HOME'"],
  ["zażółć", "'zażółć'"],
  ["émoji😀", "'émoji😀'"],
  ["@%+=:,./-", "@%+=:,./-"],
  ["a_b", "a_b"],
  ["=", "="],
  ["a,b:c", "a,b:c"],
  ["100%", "100%"],
  ["-", "-"],
  ["/bin/sh", "/bin/sh"],
  ["/Users/jan.kowalski/.modular-context/dock/dock-hook.sh", "/Users/jan.kowalski/.modular-context/dock/dock-hook.sh"],
  ["/Users/x/Library/Application Support/mc/dock-hook.sh", "'/Users/x/Library/Application Support/mc/dock-hook.sh'"],
  ['a"b', `'a"b'`],
  ["a\\b", "'a\\b'"],
  ["tab\tx", "'tab\tx'"],
  ["a\nb", "'a\nb'"],
  ["~/x", "'~/x'"],
  ["*", "'*'"],
  ["a&b", "'a&b'"],
  ["a;b", "'a;b'"],
  ["#x", "'#x'"],
  ["!", "'!'"],
];

test("shellQuote parity: wyniki shlex.quote (pusty, spacja, apostrof, $, unicode, @%+=:,./-, podkreślenie)", () => {
  for (const [input, want] of SHLEX_QUOTE) assert.equal(shellQuote(input), want, JSON.stringify(input));
});

test("shellSplit(shellQuote(x)) == [x] dla każdego przypadku tabeli", () => {
  for (const [input] of SHLEX_QUOTE) assert.deepEqual(shellSplit(shellQuote(input)), [input], JSON.stringify(input));
  // Kilka argumentów naraz (jak polecenie shima) — granice tokenów zostają.
  const argv = ["MC_DOCK=2", "/bin/sh", "/a b/it's/dock-hook.sh", "--observe", "--agent", "claude", "--port", "47897"];
  assert.deepEqual(shellSplit(argv.map(shellQuote).join(" ")), argv);
});

test("shellSplit: apostrofy, cudzysłowy, backslash, niedomknięte (zachowanie przeniesione z hooks-check.ts)", () => {
  assert.deepEqual(shellSplit("MC_DOCK=2 '/a b/python3' /c/dock-hook.py --port 1"), ["MC_DOCK=2", "/a b/python3", "/c/dock-hook.py", "--port", "1"]);
  assert.deepEqual(shellSplit(`x "a\\"b" c\\ d 'it'"'"'s'`), ["x", "a\"b", "c d", "it's"]);
  assert.deepEqual(shellSplit("  a\t b  "), ["a", "b"]);
  assert.deepEqual(shellSplit(""), []);
  assert.equal(shellSplit("x 'a"), null);
  assert.equal(shellSplit('x "a'), null);
  assert.equal(shellSplit("x \\"), null);
});

test("shellSplit z hooks-check.ts to re-eksport tej samej funkcji", () => {
  assert.equal(shellSplitFromHooksCheck, shellSplit);
});
