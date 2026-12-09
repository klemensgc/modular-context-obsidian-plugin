/** Krok 9: wywołania `claude -p` sędziego, Glauki i detektora rutyn nie mogą wyzwalać hooków (krok 10
 *  instaluje hooki http na każde zdarzenie) ani czytać ustawień projektu/użytkownika.
 *  WP1-E6 (spec D2 v2 §4.3, §10.2, R7): detektor = dokładnie `commanderArgs` (sonnet, bez narzędzi,
 *  `--no-session-persistence`, `disableAllHooks`), `--bare` tylko jako jawna flaga po sondzie S-D2-3.
 *  Kolejka pisarzy pliku: WP1-E6 → WP1-D5 (argv `TaskRunner`, K0-18a). */
import test from "node:test";
import assert from "node:assert/strict";
import { commanderArgs } from "./core/commander";
import { judgeArgs } from "./core/judge";
import { DETECTOR_BARE, detectorArgs } from "./core/routine-detector";

function pairs(argv: string[], flag: string): string[] {
  const out: string[] = [];
  argv.forEach((a, i) => { if (a === flag) out.push(argv[i + 1]); });
  return out;
}

const HEADLESS = [
  ["commander", commanderArgs('{"type":"object"}', "SYSTEM")],
  ["judge", judgeArgs()],
  ["detector", detectorArgs('{"type":"object"}', "SYSTEM")],
] as const;

for (const [name, argv] of HEADLESS) {
  test(`${name}: --setting-sources local i --settings {"disableAllHooks":true}, każda para dokładnie raz`, () => {
    assert.deepEqual(pairs(argv, "--setting-sources"), ["local"]);
    assert.deepEqual(pairs(argv, "--settings"), ['{"disableAllHooks":true}']);
    assert.equal(argv[0], "-p");
    assert.ok(argv.includes("--no-session-persistence"));
    assert.deepEqual(pairs(argv, "--tools"), [""]);
  });
}

test("commander: schemat i prompt systemowy na swoich miejscach", () => {
  const argv = commanderArgs("SCHEMA", "SYS");
  assert.deepEqual(pairs(argv, "--json-schema"), ["SCHEMA"]);
  assert.deepEqual(pairs(argv, "--system-prompt"), ["SYS"]);
  assert.deepEqual(pairs(argv, "--mcp-config"), ['{"mcpServers":{}}']);
});

test("detektor: argv = commanderArgs (R7) — sonnet, bez narzędzi, slash-komend, MCP i zapisu sesji", () => {
  const argv = detectorArgs("SCHEMA", "SYS");
  assert.deepEqual(argv, commanderArgs("SCHEMA", "SYS"));
  assert.deepEqual(pairs(argv, "--model"), ["sonnet"]);
  assert.deepEqual(pairs(argv, "--output-format"), ["json"]);
  assert.deepEqual(pairs(argv, "--json-schema"), ["SCHEMA"]);
  assert.deepEqual(pairs(argv, "--system-prompt"), ["SYS"]);
  assert.deepEqual(pairs(argv, "--mcp-config"), ['{"mcpServers":{}}']);
  for (const flag of ["--safe-mode", "--disable-slash-commands", "--strict-mcp-config", "--no-session-persistence"]) {
    assert.equal(argv.filter((a) => a === flag).length, 1, flag);
  }
  for (const flag of ["--allowedTools", "--allowed-tools", "--permission-mode", "--dangerously-skip-permissions", "--add-dir",
    "--resume", "--continue", "--session-id", "--input-format", "--permission-prompt-tool", "--verbose", "--bare"]) {
    assert.equal(argv.includes(flag), false, flag);
  }
});

test("detektor: --bare tylko jako jawna flaga (S-D2-3 nieuruchomiona → wyłączone); commander i sędzia bez --bare", () => {
  assert.equal(DETECTOR_BARE, false);
  assert.equal(detectorArgs("S", "P", { bare: false }).includes("--bare"), false);
  const bare = detectorArgs("S", "P", { bare: true });
  assert.equal(bare.filter((a) => a === "--bare").length, 1);
  assert.deepEqual(bare.filter((a) => a !== "--bare"), commanderArgs("S", "P"), "poza --bare bez zmian");
  assert.deepEqual(pairs(bare, "--json-schema"), ["S"]);
  assert.equal(commanderArgs("S", "P").includes("--bare"), false);
  assert.equal(judgeArgs().includes("--bare"), false);
});
