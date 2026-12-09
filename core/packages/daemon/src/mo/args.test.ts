import test from "node:test";
import assert from "node:assert/strict";
import { DEFAULT_WAIT, parseArgs, UsageError } from "./args";

test("mo run: nazwy, --env, --env-file, --stdin, -- oddziela polecenie (bez podstawiania)", () => {
  const p = parseArgs(["run", "GITHUB_TOKEN", "--env", "GH=mo://X/password", "--env-file=.env.mo", "--stdin", "NPM", "--wait", "5", "--", "gh", "--token", "mo://Y"]);
  assert.equal(p.command, "run");
  assert.deepEqual(p.names, ["GITHUB_TOKEN"]);
  assert.deepEqual(p.env, [{ name: "GH", ref: "mo://X/password" }]);
  assert.deepEqual(p.envFiles, [".env.mo"]);
  assert.equal(p.stdin, "NPM");
  assert.equal(p.wait, 5);
  assert.deepEqual(p.argv, ["gh", "--token", "mo://Y"]);
});

test("domyślne czekanie 100 s, sufit 600", () => {
  assert.equal(parseArgs(["request", "A"]).wait, DEFAULT_WAIT);
  assert.throws(() => parseArgs(["request", "A", "--wait", "601"]), UsageError);
  assert.throws(() => parseArgs(["request", "A", "--wait", "-1"]), UsageError);
});

test("błędy użycia", () => {
  assert.throws(() => parseArgs(["run", "A"]), /after --/);
  assert.throws(() => parseArgs(["read", "A", "B"]), UsageError);
  assert.throws(() => parseArgs(["read", "A", "--no-mask"]), UsageError);
  assert.throws(() => parseArgs(["list", "A"]), UsageError);
  assert.throws(() => parseArgs(["nope"]), UsageError);
  assert.throws(() => parseArgs(["run", "--env", "1BAD=mo://A", "--", "x"]), UsageError);
  assert.throws(() => parseArgs(["run", "--uses", "x", "--", "x"]), UsageError);
});

test("help, --version, read --reveal -n", () => {
  assert.equal(parseArgs([]).command, "help");
  assert.equal(parseArgs(["--version"]).command, "version");
  const r = parseArgs(["read", "mo://A", "--reveal", "-n"]);
  assert.ok(r.reveal && r.noNewline);
});
