import test from "node:test";
import assert from "node:assert/strict";
import { buildPtyEnv } from "./pty-spawn";

test("pty env: mcTerminalId trafia do MC_TERMINAL_ID po opts.env; CLAUDECODE usunięte", () => {
  const env = buildPtyEnv({ PATH: "/bin", CLAUDECODE: "1", MC_TERMINAL_ID: "obsidian:9:9" },
    { cols: 100, rows: 30, env: { CLAUDE_CODE_NO_FLICKER: "1", MC_TERMINAL_ID: "z-env" }, mcTerminalId: "obsidian:2:5" });
  assert.equal(env.MC_TERMINAL_ID, "obsidian:2:5");
  assert.equal(env.CLAUDECODE, undefined);
  assert.equal(env.PATH, "/bin");
  assert.equal(env.MC_TERM_COLS, "100");
  assert.equal(env.MC_TERM_ROWS, "30");
  assert.equal(env.CLAUDE_CODE_NO_FLICKER, "1");
  assert.equal(env.TERM, "xterm-256color");
});

test("pty env: bez mcTerminalId odziedziczone MC_TERMINAL_ID jest usuwane", () => {
  const env = buildPtyEnv({ MC_TERMINAL_ID: "obsidian:1:1", HOME: "/h" }, {});
  assert.equal("MC_TERMINAL_ID" in env, false);
  assert.equal(env.HOME, "/h");
  assert.equal(env.MC_TERM_COLS, "80");
});
