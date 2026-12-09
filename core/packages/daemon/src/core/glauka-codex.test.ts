/** Glauka bez Claude Code, z Codexem: rozmowa przez prawdziwą trasę usługi (`POST /api/commander/plan`) i karta agenta
 *  idą przez `codex exec` (atrapa binarki z nagranym wynikiem, nigdy prawdziwy Codex). Sprawdza argumenty tylko do
 *  odczytu i bez zapisu sesji, wyłączone hooki i sprawdzanie aktualizacji, środowisko bez kluczy, wspólny licznik
 *  wywołań, koniec całego drzewa procesów po rozłączeniu klienta i po limicie czasu, a przy Claude Code — brak Codexa. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander, CommanderError } from "./commander";
import { CodexEngine } from "./codex-engine";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { buildDockAgent } from "./dock-model";
import { AgentJudge } from "./judge";

/** Atrapa `codex`: zapisuje wywołanie (argv, stdin, środowisko, schemat z `--output-schema`) obok siebie i odpowiada
 *  strumieniem JSONL z `answer.json`. `mode` = `hang`: uruchamia wnuka (`sleep`) i czeka bez końca. */
function fakeCodex(dir: string): string {
  const js = join(dir, "fake-codex.js");
  writeFileSync(js, [
    'const fs = require("node:fs"), path = require("node:path"), cp = require("node:child_process");',
    `const rec = ${JSON.stringify(dir)};`,
    'const argv = process.argv.slice(2);',
    'const n = fs.readdirSync(rec).filter((f) => f.startsWith("call-")).length;',
    'const si = argv.indexOf("--output-schema");',
    'let stdin = ""; process.stdin.on("data", (b) => { stdin += b; }); process.stdin.on("end", () => {',
    '  const schema = si >= 0 ? JSON.parse(fs.readFileSync(argv[si + 1], "utf8")) : null;',
    '  const work = argv[argv.indexOf("-C") + 1];',
    '  fs.writeFileSync(path.join(rec, `call-${n}.json`), JSON.stringify({ argv, stdin, env: process.env, cwd: process.cwd(), schema, workEmpty: fs.readdirSync(work).length === 0 }));',
    '  const mode = fs.existsSync(path.join(rec, "mode")) ? fs.readFileSync(path.join(rec, "mode"), "utf8").trim() : "ok";',
    '  if (mode === "hang") {',
    '    const k = cp.spawn("/bin/sleep", ["60"], { stdio: "ignore" });',
    '    fs.writeFileSync(path.join(rec, "pids.json"), JSON.stringify([process.pid, k.pid]));',
    '    setInterval(() => undefined, 1000);',
    '    return;',
    '  }',
    '  const out = (o) => process.stdout.write(JSON.stringify(o) + "\\n");',
    '  out({ type: "thread.started", thread_id: "t-1" }); out({ type: "turn.started" });',
    '  if (mode === "fail") { out({ type: "turn.failed", error: { message: "x" } }); process.exit(1); }',
    '  if (mode === "junk") { out({ type: "item.completed", item: { id: "i0", type: "agent_message", text: "not json" } }); out({ type: "turn.completed" }); return; }',
    '  out({ type: "item.completed", item: { id: "i0", type: "agent_message", text: fs.readFileSync(path.join(rec, "answer.json"), "utf8") } });',
    '  out({ type: "turn.completed", usage: { input_tokens: 1, output_tokens: 1 } });',
    '});',
  ].join("\n"));
  const bin = join(dir, "codex");
  writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(bin, 0o755);
  return bin;
}

type Call = { argv: string[]; stdin: string; env: Record<string, string>; cwd: string; schema: Record<string, any>; workEmpty: boolean };
const calls = (dir: string): Call[] => readdirSync(dir).filter((f) => f.startsWith("call-")).sort()
  .map((f) => JSON.parse(readFileSync(join(dir, f), "utf8")) as Call);
const gone = (pid: number) => { try { process.kill(pid, 0); return false; } catch (e) { return (e as NodeJS.ErrnoException).code === "ESRCH"; } };

async function server(commander: Commander) {
  const row = buildDockAgent(Date.now(), { id: "p:0:3", sid: "0d0c0000-0000-4000-8000-0000000001c5", tr: null, workflows: [], cwd: "/demo/billing", vaultPath: "/demo", seenAt: 0, where: "test" });
  row.name = "Invoices";
  const hooks: DockServerHooks = { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const s = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${s.port}`;
  const post = (path: string, body: unknown) => fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base }, body: JSON.stringify(body) });
  return { s, base, post, row };
}

const glaukaDeps = (journalDir: string) => ({ readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir });

test("bez Claude, z Codexem: rozmowa przez trasę usługi odpowiada z `codex exec` (tylko odczyt, bez zapisu, bez hooków, bez kluczy, licznik)", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-codex-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rec = join(dir, "rec");
  mkdirSync(rec);
  const bin = fakeCodex(rec);
  // Odpowiedź w kształcie trybu ścisłego: pola opcjonalne jako null (wracają do aplikacji bez nich).
  writeFileSync(join(rec, "answer.json"), JSON.stringify({ say: "Invoices fixed the VAT rounding.", intent: "done", lang: "en", points: [], refs: null,
    suggestions: [{ kind: "open", agentId: "p:0:3", option: null, delivery: null, text: null, now: null }], deliveries: [] }));
  const engine = new CodexEngine({ env: { HOME: dir, PATH: "/usr/bin:/bin", OPENAI_API_KEY: "sk-" + "test-not-real", ANTHROPIC_API_KEY: "ant-" + "not-real", CODEX_HOME: join(dir, "cx") }, tmp: dir });
  const commander = new Commander({ bin: null, codexBin: () => bin, codexEngine: engine, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    glauka: glaukaDeps(join(dir, "journal")) });
  const { s, base, post } = await server(commander);
  t.after(() => { commander.close(); s.close(); });
  const caps = await (await fetch(base + "/api/capabilities")).json();
  assert.equal(caps.commander.plannerAvailable, true, "silnik działa: bez „Needs Claude”");
  assert.equal(caps.commander.engine, "codex");
  const r = await post("/api/commander/plan", { message: "What did we do today?", mode: "model", persona: "glauka" });
  assert.equal(r.status, 200);
  const g = (await r.json()).plan.glauka;
  assert.equal(g.say, "Invoices fixed the VAT rounding.");
  const [c] = calls(rec);
  assert.ok(c, "codex exec started once");
  const a = c.argv;
  const pair = (k: string, v: string) => a.some((x, i) => x === k && a[i + 1] === v);
  assert.equal(a[0], "exec");
  assert.ok(a.includes("--json") && a.includes("--ephemeral") && a.includes("--ignore-user-config") && a.includes("--ignore-rules"));
  assert.ok(pair("-s", "read-only"), "tylko odczyt");
  for (const f of ["hooks", "shell_tool", "unified_exec", "memories", "plugins", "apps"]) assert.ok(pair("--disable", f), `--disable ${f}`);
  assert.ok(pair("-c", "check_for_update_on_startup=false"), "bez aktualizacji Codexa");
  assert.ok(pair("-c", "approval_policy=\"never\"") && pair("-c", "web_search=\"disabled\""));
  assert.equal(a.at(-1), "-", "wejście tylko na stdin");
  assert.ok(c.workEmpty, "pusty katalog roboczy");
  assert.match(JSON.parse(c.stdin).message, /What did we do today\?/);
  assert.ok(!a.some((x) => x.includes("What did we do today")), "prośba nie w argumentach");
  // Środowisko z krótkiej listy: bez kluczy, z domem Codexa (logowanie) i znacznikiem procesu modelu.
  assert.equal(c.env.OPENAI_API_KEY, undefined);
  assert.equal(c.env.ANTHROPIC_API_KEY, undefined);
  assert.equal(c.env.CODEX_HOME, join(dir, "cx"));
  // Schemat ścisły: każde pole wymagane, opcjonalne z null, obiekty zamknięte.
  assert.deepEqual(c.schema.required, Object.keys(c.schema.properties));
  assert.equal(c.schema.additionalProperties, false);
  assert.deepEqual(c.schema.properties.refs.anyOf.at(-1), { type: "null" });
  // Ta sama pula licznika co droga Claude.
  const view = await commander.glaukaFiles()!.calls();
  assert.equal(view.hour, 1);
  assert.equal(view.categories.talk, 1);
  // Folder wywołania sprzątnięty.
  assert.deepEqual(readdirSync(dir).filter((f) => f.startsWith("mc-glauka-codex-")), []);
});

test("bez Claude i bez Codexa: „Needs Claude or Codex” (no-claude), nic nie startuje", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-codex-none-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const commander = new Commander({ bin: null, codexBin: () => null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }), glauka: glaukaDeps(join(dir, "journal")) });
  const { s, base, post } = await server(commander);
  t.after(() => { commander.close(); s.close(); });
  const caps = await (await fetch(base + "/api/capabilities")).json();
  assert.equal(caps.commander.plannerAvailable, false);
  assert.equal(caps.commander.directAvailable, true);
  assert.equal(caps.commander.engine, undefined);
  const r = await post("/api/commander/plan", { message: "hello", persona: "glauka" });
  assert.equal(r.status, 503);
  const b = await r.json();
  assert.equal(b.error, "Glauka needs Claude Code or Codex. Nothing was sent.");
  assert.equal(b.reason, "no-claude");
});

test("Codex: nieudana tura i odpowiedź spoza schematu to błąd z kodem, nie odpowiedź Glauki", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-codex-fail-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rec = join(dir, "rec");
  mkdirSync(rec);
  const bin = fakeCodex(rec);
  const commander = new Commander({ bin: null, codexBin: () => bin, codexEngine: new CodexEngine({ tmp: dir }), listAgents: () => [],
    deliver: async () => ({ ok: false, message: "never" }), glauka: glaukaDeps(join(dir, "journal")) });
  t.after(() => commander.close());
  const fail = async () => commander.plan({ message: "hello", persona: "glauka" }).then(() => null, (e) => e as CommanderError);
  writeFileSync(join(rec, "mode"), "fail");
  const e1 = await fail();
  assert.equal(e1?.status, 503);
  assert.equal(e1?.message, "Glauka got an error from the model. Nothing was sent.");
  writeFileSync(join(rec, "mode"), "junk");
  const e2 = await fail();
  assert.equal(e2?.status, 502);
  assert.equal(e2?.message, "Glauka could not read the model's answer. Nothing was sent.");
});

test("z Claude Code: rozmowa idzie przez claude, Codex nie startuje", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-codex-claude-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rec = join(dir, "rec");
  mkdirSync(rec);
  const codex = fakeCodex(rec);
  const js = join(dir, "fake-claude.js");
  writeFileSync(js, 'process.stdin.resume(); process.stdin.on("end", () => process.stdout.write(JSON.stringify({ structured_output: { say: "From Claude.", intent: "chat", lang: "en", points: [], suggestions: [], deliveries: [] } })));');
  const claude = join(dir, "claude");
  writeFileSync(claude, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(claude, 0o755);
  const commander = new Commander({ bin: claude, codexBin: () => codex, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }), glauka: glaukaDeps(join(dir, "journal")) });
  t.after(() => commander.close());
  assert.equal(commander.capabilities().engine, "claude");
  const plan = await commander.plan({ message: "hello", persona: "glauka" });
  assert.equal(plan.glauka?.say, "From Claude.");
  assert.deepEqual(calls(rec), []);
});

test("Codex: rozłączony klient i limit czasu kończą całe drzewo procesów; odpowiedź nie wraca", { timeout: 30_000 }, async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-codex-tree-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rec = join(dir, "rec");
  mkdirSync(rec);
  const bin = fakeCodex(rec);
  writeFileSync(join(rec, "mode"), "hang");
  // Po porażce testu nic po nim nie zostaje (atrapa i jej wnuk).
  const seen = new Set<number>();
  t.after(() => { for (const pid of seen) { try { process.kill(pid, "SIGKILL"); } catch { /* gone */ } } });
  const engine = new CodexEngine({ tmp: dir, graceMs: 300, verifyMs: 2000 });
  const commander = new Commander({ bin: null, codexBin: () => bin, codexEngine: engine, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }), glauka: glaukaDeps(join(dir, "journal")) });
  t.after(() => commander.close());
  const waitPids = async (): Promise<number[]> => {
    for (let i = 0; i < 200; i++) {
      if (existsSync(join(rec, "pids.json"))) { const l = JSON.parse(readFileSync(join(rec, "pids.json"), "utf8")) as number[]; for (const x of l) seen.add(x); return l; }
      await new Promise((r) => setTimeout(r, 25));
    }
    throw new Error("no pids");
  };
  // Klient odchodzi.
  const ac = new AbortController();
  const p = commander.plan({ message: "hello", persona: "glauka" }, { signal: ac.signal }).then(() => null, (e) => e);
  const pids = await waitPids();
  ac.abort();
  const e = await p;
  assert.ok(e instanceof CommanderError);
  assert.equal((e as CommanderError).status, 499);
  for (const pid of pids) assert.ok(gone(pid), `pid ${pid} gone`);
  assert.equal(engine.running, 0);
  // Limit czasu: ten sam kod co droga Claude (504 model-timeout), drzewo zakończone.
  rmSync(join(rec, "pids.json"));
  const pending = engine.run({ bin, schema: { type: "object", properties: { x: { type: "string" } }, required: ["x"] }, system: "s", input: "{}", timeoutMs: 400 }).then(() => null, (x) => x);
  const pids2 = await waitPids();
  const e2 = await pending;
  assert.equal((e2 as { cls?: string }).cls, "timeout");
  for (const pid of pids2) assert.ok(gone(pid), `pid ${pid} gone after timeout`);
});

test("bez Claude, z Codexem: karta agenta powstaje z `codex exec`", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-judge-codex-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rec = join(dir, "rec");
  mkdirSync(rec);
  const bin = fakeCodex(rec);
  writeFileSync(join(rec, "answer.json"), JSON.stringify({ kind: "done_verified", topic: "VAT rounding", goal: "Fix VAT rounding", done: ["tests pass"], now: "Finished, tests green.", wants: "", nudge: "" }));
  const judge = new AgentJudge(null, join(dir, "cache.json"), 60, 2, { dir: join(dir, "judge"), codexBin: () => bin, codexEngine: new CodexEngine({ tmp: dir }) });
  t.after(() => judge.stop());
  judge.want({ sid: "s-1", sig: "1", cwd: dir, facts: "Codex session, phase=done", screen: () => "", priority: 1, provider: "codex", transcript: null });
  for (let i = 0; i < 400 && !judge.get("s-1"); i++) await new Promise((r) => setTimeout(r, 25));
  const v = judge.get("s-1");
  assert.equal(v?.kind, "done_verified");
  assert.equal(v?.topic, "VAT rounding");
  const [c] = calls(rec);
  assert.ok(c.argv.includes("--ephemeral") && c.argv.some((x, i) => x === "--disable" && c.argv[i + 1] === "hooks"));
  assert.match(c.stdin, /AGENT STATE:/);
});
