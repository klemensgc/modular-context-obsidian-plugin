/** Uprząż mutacyjna werdyktu tras `/api/agent/*`: każda reguła z `AGENT_RULES` ma przypisany scenariusz, który przy
 *  wszystkich regułach daje jej odmowę, a po wyłączeniu tej jednej reguły daje inny wynik. Reguła bez scenariusza albo
 *  scenariusz, którego wynik się nie zmienia, = czerwony test. Scenariusze idą prawdziwą drogą: identyfikacja lsof
 *  i łańcuch z atrapy `ps`, argv klienta, drzewo procesów usługi, znacznik obcej tury, przełącznik.
 *  Osobny bieg: scripts/test-agent-mutations.mjs. */
import test from "node:test";
import assert from "node:assert/strict";
import { AGENT_RULES, AgentTurns, agentVerdict, gatherCallerFacts, ServiceTree, type AgentRoute, type GatherDeps, type VerdictRefusal } from "./agent-verdict";
import { identifyPeer, type PeerInfo } from "./peer-guard";
import { ProcTable } from "../proc-table";

const PKG = "/Applications/modularOS.app";
const NODE = `${PKG}/Contents/Helpers/node`;
const CLI = `${PKG}/Contents/Resources/daemon/modularos.cjs`;
const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const SELF = 900;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ttys001  S    00:01 /bin/zsh -c modularos",
  `  202   201 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  "  203   201 ttys001  S    00:01 curl -s -X POST http://127.0.0.1:47960/api/agent/change",
  `  900     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
  "  910   900 ??       Ss   00:10 codex exec --sandbox workspace-write",
  `  912   910 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  "  205   101 ttys001  S+   09:00 claude",
  `  206   205 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  `  930     1 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  // Zagnieżdżony `claude -p` z własną sesją pod sesją 200 i proces osierocony bez tty i bez śladów agenta.
  "  240   201 ??       S    00:01 claude -p hello",
  "  241   240 ??       Ss   00:01 /bin/zsh -c modularos",
  `  242   241 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  `  940     1 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  // `script -q /dev/null modularos …` po osieroceniu: tty od `script`, nad nim tylko launchd.
  "  950     1 ??       Ss   00:01 script -q /dev/null modularos set notch.sound=on",
  `  951   950 ttys031  Ss+  00:01 ${NODE} ${CLI} set notch.sound=on`,
].join("\n");
const INNER = "bbbbbbbb-3456-4890-abcd-ef1234567890";
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [202, 201, 201], [203, 201, 201],
  [SELF, 1, 800], [910, SELF, 910], [912, 910, 910]];

interface Scenario {
  /** Co ten scenariusz sprawdza. */
  what: string;
  client: number | "remote" | "lsof-fails";
  route: AgentRoute;
  setup?: (w: { turns: AgentTurns; on: { switch: boolean } }) => void;
  /** Środowisko procesu klienta (`ps -E`). */
  env?: string;
  expect: VerdictRefusal;
}

/** Scenariusze każdej reguły (klucz = identyfikator reguły; każdy musi zmienić wynik po wyłączeniu reguły). */
export const SCENARIOS: Readonly<Record<string, readonly Scenario[]>> = {
  R1: [{ what: "zdalny klient (telefon) czyta stan", client: "remote", route: "state", expect: "remote" }],
  R2: [
    { what: "awaria lsof przy odczycie dziennika", client: "lsof-fails", route: "log", expect: "unknown-caller" },
    { what: "zwykły claude, którego sesji nie wskazuje żadne źródło", client: 206, route: "change", expect: "unknown-caller" },
    { what: "polecenie osierocone po wpisie z telefonu, agent tylko w środowisku", client: 930, route: "change", expect: "unknown-caller",
      env: "CLAUDECODE=1", setup: (w) => w.turns.markInput(SID, 1_000) },
    { what: "proces osierocony bez tty i bez aplikacji terminala (znaczniki środowiska zdjęte)", client: 940, route: "change", expect: "unknown-caller",
      setup: (w) => w.turns.markInput(SID, 1_000) },
    { what: "osierocony script z tty, bez aplikacji terminala i powłoki logowania", client: 951, route: "change", expect: "unknown-caller" },
  ],
  R3: [{ what: "curl spod agenta zamiast polecenia", client: 203, route: "change", expect: "use-command" }],
  R4: [
    { what: "polecenie z zadania Codexa uruchomionego przez usługę", client: 912, route: "state", expect: "service-spawned" },
    { what: "osierocone polecenie zadania Codexa z Multiplayera (środowisko)", client: 930, route: "state", expect: "service-spawned",
      env: "MC_MP_CODEX_TASK=1" },
  ],
  R5: [
    { what: "polecenie w turze po prompcie z telefonu", client: 202, route: "state", expect: "foreign-turn",
      setup: (w) => w.turns.markInput(SID, 1_000) },
    { what: "zagnieżdżony claude -p z własną sesją w obcej turze zewnętrznej sesji", client: 242, route: "change", expect: "foreign-turn",
      setup: (w) => w.turns.markInput(SID, 1_000) },
  ],
  R6: [{ what: "zmiana przy wyłączonym przełączniku", client: 202, route: "show", expect: "switch-off",
    setup: (w) => { w.on.switch = false; } }],
};

/** Wynik scenariusza z pominiętymi regułami. */
export async function runScenario(s: Scenario, disabled: ReadonlySet<string> = new Set()): Promise<VerdictRefusal | null> {
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const turns = new AgentTurns(() => 1_000);
  const on = { switch: true };
  s.setup?.({ turns, on });
  const tree = new ServiceTree({ selfPid: SELF, ps: async () => [[process.pid, 1, process.pid], ...ROWS].map((r) => r.join(" ")).join("\n") });
  const deps: GatherDeps = { procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p, tree,
    sessionForPid: (pid) => (pid === 200 ? SID : pid === 240 ? INNER : null), turns, switchOn: () => on.switch };
  const peer: PeerInfo = s.client === "remote" ? { pid: null, kind: "human", remote: { device: "dev_0011223344556677" } }
    : await identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
      lsof: async () => (s.client === "lsof-fails" ? { code: null, stdout: "", failed: "spawn" } : { code: 0, stdout: `p${s.client}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
      procTable: table, envOf: async () => s.env ?? "", selfPid: 4242,
    });
  return agentVerdict(await gatherCallerFacts(s.route, peer, deps), disabled);
}

test("każda reguła ma scenariusz i każdy scenariusz należy do reguły", () => {
  assert.deepEqual(Object.keys(SCENARIOS).sort(), AGENT_RULES.map((r) => r.id).sort());
});

for (const rule of AGENT_RULES) {
  test(`mutacja: bez reguły ${rule.id} (${rule.name}) każdy jej scenariusz zmienia wynik`, async () => {
    const list = SCENARIOS[rule.id] ?? [];
    assert.ok(list.length > 0, `reguła ${rule.id} nie ma scenariusza`);
    for (const s of list) {
      assert.equal(s.expect, rule.refusal, `${rule.id}: scenariusz oczekuje odmowy innej reguły`);
      assert.equal(await runScenario(s), s.expect, `${rule.id}: ${s.what}`);
      const without = await runScenario(s, new Set([rule.id]));
      assert.notEqual(without, s.expect, `reguła ${rule.id} nie ma scenariusza, który jej pilnuje (${s.what})`);
    }
  });
}
