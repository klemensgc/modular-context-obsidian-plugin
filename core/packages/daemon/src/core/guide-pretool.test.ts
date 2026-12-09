/** Strażnik folderu przewodnika na PreToolUse (guide-bash-guard.ts, HookIntake.decide) przez prawdziwą trasę
 *  POST /hook/decide: Bash inny niż proste `modularos` w sesji z katalogiem w folderze przewodnika dostaje odmowę
 *  Claude Code w każdym trybie uprawnień (`permission_mode` z payloadu nic nie zmienia), a proste `modularos` dostaje
 *  `{}`. Sesje poza folderem i inne narzędzia: `{}` od razu, bez odmowy i bez czekania. Dom tylko w katalogu
 *  tymczasowym (HOME tego procesu testów). */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { SessionStore } from "../session-store";
import { GUIDE_DENY_MESSAGE } from "./guide-bash-guard";

const HOME = mkdtempSync(join(tmpdir(), "mc-guide-pre-"));
process.env.HOME = HOME;
mkdirSync(join(HOME, "modularOS-guide", "sub"), { recursive: true });
mkdirSync(join(HOME, "work"), { recursive: true });
// Folder o tej samej nazwie w innym miejscu: przechodzi wstępny filtr nazwy, ale to nie jest folder przewodnika.
mkdirSync(join(HOME, "proj", "modularOS-guide"), { recursive: true });
process.on("exit", () => rmSync(HOME, { recursive: true, force: true }));

const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const GUIDE = join(HOME, "modularOS-guide");
const DENY = { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: GUIDE_DENY_MESSAGE } };
/** Ten sam próg co w dock-server-hooks.test.ts: łapie czekanie na wolną ścieżkę, nie mierzy szybkości. */
const REPLY_MAX_MS = 1000;

function hooks(sessions: SessionStore): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions };
}

async function server(t: { after(fn: () => void): void }) {
  const s = await startDockServer(0, hooks(new SessionStore()), { peerGuard: PeerGuard.fixed("human") });
  t.after(() => s.close());
  return async (body: unknown) => {
    const started = Date.now();
    const r = await fetch(`http://127.0.0.1:${s.port}/hook/decide`, { method: "POST",
      headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: r.status, output: await r.json() as unknown, ms: Date.now() - started };
  };
}

const pre = (cwd: string, command: string, mode = "auto", tool = "Bash") => ({
  session_id: SID, hook_event_name: "PreToolUse", cwd, permission_mode: mode, tool_name: tool,
  tool_input: tool === "Bash" || tool === "Monitor" ? { command, description: "x" } : { file_path: join(cwd, "a.txt") },
  tool_use_id: `toolu_${Math.random().toString(16).slice(2)}`, transcript_path: "/t.jsonl",
});

test("PreToolUse w folderze przewodnika: polecenie inne niż proste modularos = odmowa w każdym trybie; modularos = {}", async (t) => {
  const decide = await server(t);
  for (const mode of ["auto", "default", "acceptEdits", "bypassPermissions", "dontAsk", "plan"]) {
    for (const command of ["date +%Y", "echo hi > note.txt && cat note.txt", "modularos get notch.sound && modularos set notch.sound=off",
      "python3 -c 'print(1)'", "curl -s https://example.com", "modularos status; ls", "FOO=1 modularos status",
      "modularos get =(date)", "modularos get *(e:'date':)", "modularos get **/*(e:'touch pwn':)", "modularos get $[1+1]",
      "modularos get ~[x]", "modularos get =date", "modularos report --kind problem \"a $HOME\"", "modularos report --kind problem *",
      "modularos report --kind problem ~/.ssh/id_rsa", "modularos report --kind problem \"a\"$HOME", "modularos mark $HOME"]) {
      const r = await decide(pre(GUIDE, command, mode));
      assert.equal(r.status, 200);
      assert.deepEqual(r.output, DENY, `${mode}: ${command}`);
    }
    for (const command of ["modularos status", "modularos set notch.sound=off", `${HOME}/.local/bin/modularos guide`,
      "modularos report --kind problem \"The sound did not turn off.\"", "modularos mark report-sent"]) {
      assert.deepEqual((await decide(pre(GUIDE, command, mode))).output, {}, `${mode}: ${command}`);
    }
  }
  assert.deepEqual((await decide(pre(join(GUIDE, "sub"), "ls"))).output, DENY, "podkatalog folderu przewodnika");
});

test("PreToolUse Monitor w folderze przewodnika: odmowa w każdym trybie, także dla modularos i WebSocket; poza folderem {}", async (t) => {
  const decide = await server(t);
  for (const mode of ["auto", "default", "bypassPermissions"]) {
    for (const command of ["modularos status", "date", "tail -f /tmp/x"]) {
      assert.deepEqual((await decide(pre(GUIDE, command, mode, "Monitor"))).output, DENY, `${mode}: Monitor ${command}`);
    }
    assert.deepEqual((await decide({ ...pre(GUIDE, "", mode, "Monitor"), tool_input: { ws: "wss://example.com/x" } })).output, DENY, `${mode}: ws`);
    const r = await decide(pre(join(HOME, "work"), "date", mode, "Monitor"));
    assert.deepEqual([r.status, r.output], [200, {}], `${mode}: Monitor poza folderem`);
    assert.ok(r.ms < REPLY_MAX_MS);
  }
});

test("PreToolUse poza folderem przewodnika i inne narzędzia: {} od razu, bez odmowy", async (t) => {
  const decide = await server(t);
  for (const [cwd, command, tool] of [[join(HOME, "work"), "date", "Bash"], [join(HOME, "work"), "curl -s https://example.com", "Bash"],
    [join(HOME, "modularOS-guide-old"), "ls", "Bash"], ["/tmp", "rm -rf x", "Bash"], [GUIDE, "", "Read"], [GUIDE, "", "AskUserQuestion"],
    [join(HOME, "proj", "modularOS-guide"), "date", "Bash"], [join(HOME, "proj", "modularOS-guide"), "ls", "Monitor"],
    [join(HOME, "gone", "modularOS-guide"), "date", "Bash"]] as const) {
    for (const mode of ["auto", "default", "bypassPermissions"]) {
      const r = await decide(pre(cwd, command, mode, tool));
      assert.deepEqual([r.status, r.output], [200, {}], `${mode}: ${tool} ${cwd} ${command}`);
      assert.ok(r.ms < REPLY_MAX_MS, `${tool} ${cwd}: odpowiedź po ${r.ms} ms`);
    }
  }
});
