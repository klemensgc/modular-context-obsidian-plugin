/** hooks/table.ts: jedyne źródło tabel hooków (13 Claude + 6 Codexa) 1:1 z `hooks/install-dock-hooks.py`.
 *  Bez python3: tabela Pythona czytana jako tekst (pominięte, gdy pliku już nie ma — WP4), wzorzec grup
 *  zbudowany w teście niezależnie od tabeli (jak `expected_claude` w test-install-dock-hooks.py). */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import {
  CLAUDE_TABLE, CODEX_EVENTS, CODEX_TABLE, CODEX_TIMEOUT, CODEX_WAIT_TIMEOUT, ENV_VARS, HTTP_URL_PREFIX_RE, INSTALL_HEADER, INSTALL_VERSION,
  LAUNCHER_SH, LEGACY_MARKER, MARKER, MIN_CLAUDE, claudeGroups, codexGroups, hookSpec, httpHook, shimCommand,
  type HookGroup, type InstallGroup,
} from "./table";
import { shellSplit } from "./shell";
import * as hooksCheck from "../hooks-check";

const ROOT = process.env.MC_DAEMON_ROOT ?? process.cwd();
const INSTALLER = join(ROOT, "hooks/install-dock-hooks.py");
const PORT = 47897;
const LAUNCHER = "/Users/x/.modular-context/dock/dock-hook.sh";

// Wzorzec z test-install-dock-hooks.py (HEADERS, ENV_VARS, OBSERVE, expected_claude), przepisany ręcznie.
const HEADERS = { "X-MC-Dock": "1", "X-MC-Dock-Install": "2", "X-MC-Terminal": "$MC_TERMINAL_ID",
  "X-MC-Term-Session": "$TERM_SESSION_ID", "X-MC-Term-Program": "$TERM_PROGRAM" };
const ENV = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"];
const OBSERVE = ["UserPromptSubmit", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"];
const CODEX = ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "PermissionRequest"];

function expectedClaude(port: number, launcher: string): [string, unknown][] {
  const http = (route: string, timeout: number) => ({ type: "http", url: `http://127.0.0.1:${port}/hook/${route}`, timeout,
    headers: { ...HEADERS }, allowedEnvVars: [...ENV] });
  const command = `MC_DOCK=2 /bin/sh ${launcher} --observe --agent claude --port ${port}`;
  return [
    ["PermissionRequest", { matcher: "*", hooks: [http("decide", 620)] }],
    ["SessionStart", { matcher: "startup|resume|clear|compact|fork", hooks: [{ type: "command", command, async: true, timeout: 5 }] }],
    ...OBSERVE.map((event): [string, unknown] => [event, { hooks: [http("observe", 5)] }]),
    ["SessionEnd", { hooks: [http("observe", 1)] }],
    ["Notification", { matcher: "permission_prompt|idle_prompt|agent_needs_input|agent_completed", hooks: [http("observe", 5)] }],
    ...["PostToolUse", "PostToolUseFailure"].map((event): [string, unknown] => [event, { matcher: "*", hooks: [http("observe-lite", 5)] }]),
  ];
}

/** Plik ustawień z grup (jedna grupa na zdarzenie, kolejność tabeli) — jak po instalacji na czystym pliku. */
const settingsOf = (groups: InstallGroup[]) => ({ hooks: Object.fromEntries(groups.map(([event, g]) => [event, [g]])) });

test("table: UserPromptSubmit to wpis http observe", () => {
  const spec = CLAUDE_TABLE.find((s) => s.event === "UserPromptSubmit");
  assert.deepEqual(spec, { event: "UserPromptSubmit", matcher: null, route: "observe", timeout: 5 });
  const [, group] = claudeGroups(PORT, LAUNCHER).find(([event]) => event === "UserPromptSubmit")!;
  assert.equal(group.matcher, undefined);
  assert.equal("matcher" in group, false);
  assert.deepEqual(group.hooks, [httpHook(PORT, "observe", 5)]);
  assert.equal(group.hooks[0].type, "http");
  assert.match((group.hooks[0] as { url: string }).url, /\/hook\/observe$/);
  // Jedyny wpis command (shim) w tabeli Claude to SessionStart.
  assert.deepEqual(CLAUDE_TABLE.filter((s) => s.route === "command").map((s) => s.event), ["SessionStart"]);
});

test("CLAUDE_TABLE == CLAUDE_EXPECTED: hooks-check.ts re-eksportuje tabele i stałe, bez drugiej kopii", () => {
  assert.equal(hooksCheck.CLAUDE_EXPECTED, CLAUDE_TABLE);
  assert.equal(hooksCheck.CODEX_EXPECTED, CODEX_EVENTS);
  assert.equal(hooksCheck.expectedHttpHook, httpHook);
  assert.equal(hooksCheck.LEGACY_MARKER, LEGACY_MARKER);
  assert.equal(hooksCheck.MARKER, MARKER);
  assert.equal(CLAUDE_TABLE.length, 13);
  assert.equal(CODEX_TABLE.length, 6);
  assert.ok(Object.isFrozen(CLAUDE_TABLE) && CLAUDE_TABLE.every((s) => Object.isFrozen(s)), "tabela zamrożona");
  assert.ok(Object.isFrozen(CODEX_TABLE) && Object.isFrozen(CODEX_EVENTS) && Object.isFrozen(ENV_VARS));
});

test("table: 1:1 z tabelą i stałymi install-dock-hooks.py (odczyt tekstu, bez python3)", (t) => {
  if (!existsSync(INSTALLER)) { t.skip(`brak ${INSTALLER} (instalator Pythona usunięty w WP4)`); return; }
  const py = readFileSync(INSTALLER, "utf8");
  const str = (name: string) => {
    const m = new RegExp(`^${name} = "([^"]*)"$`, "m").exec(py);
    assert.ok(m, name);
    return m[1];
  };
  const list = (name: string) => {
    const m = new RegExp(`^${name} = \\[([^\\]]*)\\]$`, "m").exec(py);
    assert.ok(m, name);
    return [...m[1].matchAll(/"([^"]*)"/g)].map((x) => x[1]);
  };
  assert.equal(LEGACY_MARKER, str("LEGACY_MARKER"));
  assert.equal(MARKER, str("MARKER"));
  assert.equal(INSTALL_HEADER, str("INSTALL_HEADER"));
  assert.equal(INSTALL_VERSION, str("INSTALL_VERSION"));
  assert.deepEqual([...ENV_VARS], list("ENV_VARS"));
  assert.deepEqual([...CODEX_EVENTS], list("CODEX_EVENTS"));
  const re = /^HTTP_URL_RE = re\.compile\(r"([^"]*)"\)$/m.exec(py);
  assert.ok(re, "HTTP_URL_RE");
  assert.equal(HTTP_URL_PREFIX_RE.source.replace(/\\\//g, "/"), re[1]);
  const block = /^CLAUDE_TABLE = \[\n([\s\S]*?)\n\]$/m.exec(py);
  assert.ok(block, "CLAUDE_TABLE");
  const rows = [...block[1].matchAll(/^\s*\("([A-Za-z]+)", (None|"[^"]*"), (None|"[^"]*"), (\d+)\),$/gm)];
  assert.equal(rows.length, block[1].split("\n").filter((l) => l.trim()).length, "każdy wiersz tabeli rozpoznany");
  const unq = (v: string) => (v === "None" ? null : v.slice(1, -1));
  assert.deepEqual(CLAUDE_TABLE, rows.map(([, event, matcher, route, timeout]) =>
    ({ event, matcher: unq(matcher), route: unq(route) ?? "command", timeout: Number(timeout) })));
  // Codex: timeout 5 i async w codex_groups (IH:170-180); PermissionRequest czekający z --wait i CODEX_WAIT_TIMEOUT.
  assert.match(py, /hook = \{"type": "command", "command": command, "timeout": 5, "async": True\}/);
  assert.match(py, /hook = \{"type": "command", "command": command \+ " --wait 3>&1", "timeout": CODEX_WAIT_TIMEOUT\}/);
  assert.equal(CODEX_TIMEOUT, 5);
  assert.equal(CODEX_WAIT_TIMEOUT, Number(/^CODEX_WAIT_TIMEOUT = (\d+)$/m.exec(py)?.[1]));
});

test("claudeGroups: wzorzec 13 grup jak expected_claude, kolejność zdarzeń i kluczy (bajty po JSON.stringify)", () => {
  const groups = claudeGroups(PORT, LAUNCHER);
  const expected = expectedClaude(PORT, LAUNCHER);
  assert.deepEqual(groups.map(([event]) => event), expected.map(([event]) => event));
  for (const [i, [event, group]] of groups.entries()) assert.deepEqual(group, expected[i][1], event);
  // Kolejność kluczy = kolejność w pliku po zapisie: porównanie tekstu, nie tylko deepEqual.
  assert.equal(JSON.stringify(groups, null, 2), JSON.stringify(expected, null, 2));
  assert.equal(groups.reduce((n, [, g]) => n + g.hooks.length, 0), 13);
  assert.ok(!groups.some(([event]) => event === "PreToolUse"), "pytania i plany idą przez PermissionRequest");
  const byEvent = new Map(groups);
  assert.deepEqual(Object.keys(byEvent.get("PermissionRequest")!), ["matcher", "hooks"]);
  assert.deepEqual(Object.keys(byEvent.get("PermissionRequest")!.hooks[0]), ["type", "url", "timeout", "headers", "allowedEnvVars"]);
  assert.deepEqual(Object.keys(byEvent.get("SessionStart")!.hooks[0]), ["type", "command", "async", "timeout"]);
  assert.deepEqual(Object.keys(byEvent.get("Stop")!), ["hooks"]);
  assert.equal(byEvent.get("SessionEnd")!.hooks[0].timeout, 1);
  assert.match((byEvent.get("PostToolUse")!.hooks[0] as { url: string }).url, /\/hook\/observe-lite$/);
});

test("codexGroups: 6 zdarzeń przez launcher, matcher tylko PermissionRequest, klucze type,command,timeout,async", () => {
  const groups = codexGroups(PORT, LAUNCHER);
  const command = `MC_DOCK=2 /bin/sh ${LAUNCHER} --observe --agent codex --port ${PORT}`;
  assert.deepEqual(groups.map(([event]) => event), CODEX);
  for (const [event, group] of groups) {
    if (event === "PermissionRequest") {
      // Zgoda Codexa: synchroniczny wpis z --wait (Codex czeka na decyzję shima), bez klucza async.
      assert.deepEqual(group.hooks, [{ type: "command", command: `${command} --wait 3>&1`, timeout: CODEX_WAIT_TIMEOUT }], event);
      assert.deepEqual(Object.keys(group.hooks[0]), ["type", "command", "timeout"], event);
    } else {
      assert.deepEqual(group.hooks, [{ type: "command", command, timeout: 5, async: true }], event);
      assert.deepEqual(Object.keys(group.hooks[0]), ["type", "command", "timeout", "async"], event);
    }
    assert.equal(group.matcher, event === "PermissionRequest" ? "*" : undefined, event);
    assert.deepEqual(Object.keys(group), event === "PermissionRequest" ? ["matcher", "hooks"] : ["hooks"], event);
  }
  assert.deepEqual(CODEX_TABLE.map((s) => [s.event, s.matcher, s.route, s.timeout, s.wait === true]),
    CODEX.map((e) => e === "PermissionRequest" ? [e, "*", "command", CODEX_WAIT_TIMEOUT, true] : [e, null, "command", 5, false]));
});

test("shimCommand: MC_DOCK=2 /bin/sh <launcher> --observe …, ścieżka przez shellQuote, kształt argv 3 + 5", () => {
  assert.equal(shimCommand(LAUNCHER, "claude", PORT), `MC_DOCK=2 /bin/sh ${LAUNCHER} --observe --agent claude --port ${PORT}`);
  assert.equal(LAUNCHER_SH, "/bin/sh");
  const odd = "/Users/x/Library/Application Support/it's/dock-hook.sh";
  const cmd = shimCommand(odd, "codex", 47823);
  assert.ok(cmd.startsWith(MARKER));
  assert.equal(cmd, `MC_DOCK=2 /bin/sh '/Users/x/Library/Application Support/it'"'"'s/dock-hook.sh' --observe --agent codex --port 47823`);
  assert.deepEqual(shellSplit(cmd), ["MC_DOCK=2", "/bin/sh", odd, "--observe", "--agent", "codex", "--port", "47823"]);
});

test("wpisy z tabeli rozpoznaje sonda doctora: Claude ok 13/13, Codex ok 6/6, każdy wpis to nasz", () => {
  const claude = settingsOf(claudeGroups(PORT, LAUNCHER));
  const ok = hooksCheck.checkClaudeHooks([{ path: "/c/settings.json", text: JSON.stringify(claude) }], PORT);
  assert.equal(ok.level, "ok", ok.detail);
  assert.equal(ok.detail, `13/13 w /c/settings.json, port ${PORT}`);
  const codex = hooksCheck.checkCodexEntries({ path: "/x/hooks.json", text: JSON.stringify(settingsOf(codexGroups(PORT, LAUNCHER))) }, PORT, true);
  assert.equal(codex.level, "ok", codex.detail);
  assert.equal(codex.detail, `6/6, port ${PORT}`);
  for (const [, g] of [...claudeGroups(PORT, LAUNCHER), ...codexGroups(PORT, LAUNCHER)]) {
    for (const h of g.hooks) assert.equal(hooksCheck.hookKind(h), "ours", JSON.stringify(h));
  }
  // Prefiks adresu: dowolny port, tylko 127.0.0.1 i /hook/.
  assert.ok(HTTP_URL_PREFIX_RE.test("http://127.0.0.1:1/hook/x"));
  assert.ok(!HTTP_URL_PREFIX_RE.test("http://localhost:47823/hook/observe"));
  assert.ok(!HTTP_URL_PREFIX_RE.test("https://127.0.0.1:47823/hook/observe"));
  assert.equal(hooksCheck.hookKind({ ...httpHook(PORT, "observe", 5), headers: { ...HEADERS, "X-MC-Dock-Install": 2 } }), null, "nagłówek \"2\" jako napis");
});

test("claudeGroups(table): tabela podana parametrem (migracja sprzed S0) i świeże obiekty przy każdym wywołaniu", () => {
  const oldTable = [hookSpec("PreToolUse", "AskUserQuestion|ExitPlanMode", "decide", 620), ...CLAUDE_TABLE];
  const old = claudeGroups(PORT, LAUNCHER, oldTable);
  assert.equal(old.length, 14);
  assert.deepEqual(old[0], ["PreToolUse", { matcher: "AskUserQuestion|ExitPlanMode", hooks: [httpHook(PORT, "decide", 620)] }]);
  assert.deepEqual(old.slice(1), claudeGroups(PORT, LAUNCHER));
  const a = claudeGroups(PORT, LAUNCHER);
  (a[0][1] as HookGroup).hooks.length = 0;
  assert.equal(claudeGroups(PORT, LAUNCHER)[0][1].hooks.length, 1, "wynik nie dzieli obiektów między wywołaniami");
  assert.equal(MIN_CLAUDE, "2.1.303");
});
