import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander, GLAUKA_MODEL_MS } from "./commander";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { buildDockAgent } from "./dock-model";
import { RecentPrompts } from "./glauka-recent";
import { PromptsError } from "./glauka-prompts";
import { rmTemp } from "../testing/rm-temp";

// Czas odpowiedzi Glauki: prawdziwa trasa `POST /api/commander/plan` (persona glauka) i atrapa binarki `claude`
// sterowana plikiem `mode.json` obok niej (`hang` = nie odpowiada; `ms` = odpowiada po tylu ms). Atrapa zapisuje swój
// pid i wejście każdego wywołania (stdin) do `calls.jsonl`, więc test widzi wątek, który usługa podała modelowi.

interface Rig { base: string; dir: string; mode(m: { hang?: true; ms?: number }): void; inputs(): { thread: unknown[] }[]; pid(): number;
  records: string[]; close(): void }

function rig(t: TestContext): Rig & { start(): Promise<void> } {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-czas-"));
  const row = buildDockAgent(Date.now(), { id: "p:0:1", sid: "session-docs", tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  row.name = "Docs";
  row.canPrompt = true;
  const js = join(dir, "fake-claude.js");
  writeFileSync(js, [
    'const fs = require("node:fs"), path = require("node:path");',
    `const dir = ${JSON.stringify(dir)};`,
    'fs.writeFileSync(path.join(dir, "pid"), String(process.pid));',
    'let input = ""; process.stdin.on("data", (d) => { input += d; });',
    'process.stdin.on("end", () => {',
    '  fs.appendFileSync(path.join(dir, "calls.jsonl"), input + "\\n");',
    '  const m = JSON.parse(fs.readFileSync(path.join(dir, "mode.json"), "utf8"));',
    '  if (m.hang) { setInterval(() => {}, 1000); return; }',
    `  const out = { say: "Here is a prompt for Docs.", intent: "command", lang: "en", points: [], suggestions: [{ kind: "send", delivery: 0 }],`,
    `    deliveries: [{ agentId: ${JSON.stringify(row.id)}, prompt: "Rewrite the install page in short steps so Sam can follow it on a new Mac." }] };`,
    '  setTimeout(() => process.stdout.write(JSON.stringify({ structured_output: out })), m.ms || 0);',
    '});',
  ].join("\n"));
  const bin = join(dir, "claude");
  writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(bin, 0o755);
  const records: string[] = [];
  const glauka = { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true,
    journalDir: join(dir, "journal"), record: (e: { text: string }) => { records.push(e.text); } };
  const commander = new Commander({ bin, listAgents: () => [row], deliver: async () => ({ ok: false, message: "never" }), glauka });
  let server: Awaited<ReturnType<typeof startDockServer>> | null = null;
  const r: Rig = {
    base: "", dir, records,
    mode: (m) => writeFileSync(join(dir, "mode.json"), JSON.stringify(m)),
    inputs: () => existsSync(join(dir, "calls.jsonl")) ? readFileSync(join(dir, "calls.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [],
    pid: () => Number(readFileSync(join(dir, "pid"), "utf8")),
    close: () => { commander.close(); server?.close(); rmTemp(dir); },
  };
  t.after(() => r.close());
  return Object.assign(r, { start: async () => {
    server = await startDockServer(0, { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
      setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander }, { peerGuard: PeerGuard.fixed("human") });
    r.base = `http://127.0.0.1:${server.port}`;
  } });
}

const ASK = { message: "Draft a prompt for Docs: rewrite the install page so Sam can follow it on a new Mac.", mode: "model", persona: "glauka",
  conversationId: "c_0123456789ab", surface: "widget" };
const HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };
async function until(ok: () => boolean, ms: number): Promise<boolean> {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (ok()) return true; await new Promise((r) => setTimeout(r, 50)); }
  return ok();
}
async function ask(base: string, signal?: AbortSignal): Promise<{ status: number; body: Record<string, any>; ms: number }> {
  const t0 = Date.now();
  const res = await fetch(base + "/api/commander/plan", { method: "POST", headers: HEADERS, body: JSON.stringify(ASK), ...(signal ? { signal } : {}) });
  return { status: res.status, body: await res.json() as Record<string, any>, ms: Date.now() - t0 };
}

test("szkic pod obciążeniem: model milczy → 504 model-timeout po limicie, proces zabity; model po 31 s → szkic; w wątku jedna wymiana",
  { timeout: 150_000 }, async (t) => {
    const r = rig(t);
    await r.start();
    // 1. Model nie odpowiada: usługa sama kończy po limicie modelu (przed 60 s, aplikacja czeka 70 s), z kodem i limitem.
    r.mode({ hang: true });
    const silent = await ask(r.base);
    assert.equal(silent.status, 504);
    assert.equal(silent.body.reason, "model-timeout");
    assert.equal(silent.body.limitS, GLAUKA_MODEL_MS / 1000);
    assert.match(String(silent.body.error), /in 45 s\. Nothing was sent\.$/);
    assert.ok(silent.ms >= GLAUKA_MODEL_MS - 500 && silent.ms < 60_000, `odpowiedź po ${silent.ms} ms`);
    assert.ok(await until(() => !alive(r.pid()), 3000), "atrapa claude zabita po limicie");
    assert.deepEqual(r.records, [], "nieudane pytanie nie trafia do dziennika");
    // 2. Ta sama prośba jeszcze raz; model odpowiada po 31 s (dłużej niż dawny limit 30 s) → szkic.
    r.mode({ ms: 31_000 });
    const slow = await ask(r.base);
    assert.equal(slow.status, 200, JSON.stringify(slow.body));
    assert.ok(slow.ms >= 31_000 && slow.ms < 60_000, `odpowiedź po ${slow.ms} ms`);
    assert.equal(slow.body.plan.deliveries.length, 1);
    assert.match(slow.body.plan.deliveries[0].prompt, /^Rewrite the install page/);
    assert.equal(r.records.length, 1, "jedna wymiana w dzienniku");
    // 3. Następne pytanie widzi w wątku dokładnie jedną wymianę (nieudana nie weszła).
    r.mode({ ms: 0 });
    assert.equal((await ask(r.base)).status, 200);
    const inputs = r.inputs();
    assert.equal(inputs.length, 3);
    assert.deepEqual(inputs[1]!.thread, [], "ponowienie bez śladu nieudanego pytania");
    assert.equal(inputs[2]!.thread.length, 1);
  });

test("klient rozłączył się w trakcie: wywołanie modelu przerwane, nic w wątku ani w dzienniku, następne pytanie od razu", { timeout: 20_000 }, async (t) => {
  const r = rig(t);
  await r.start();
  r.mode({ hang: true });
  const ac = new AbortController();
  const gone = ask(r.base, ac.signal).then(() => "answered", () => "aborted");
  assert.ok(await until(() => existsSync(join(r.dir, "calls.jsonl")), 10_000), "atrapa dostała wejście");
  ac.abort();
  assert.equal(await gone, "aborted");
  assert.ok(await until(() => !alive(r.pid()), 3000), "atrapa claude zabita po rozłączeniu");
  r.mode({ ms: 0 });
  const next = await ask(r.base);
  assert.equal(next.status, 200, "usługa nie jest zajęta po porzuconym pytaniu");
  assert.equal(r.records.length, 1, "w dzienniku tylko pytanie z odpowiedzią");
  assert.deepEqual(r.inputs()[1]!.thread, []);
});

test("okno Recent po terminie: 503 recent-slow i bez zapisu w pamięci podręcznej; bez terminu to samo okno", async (t) => {
  const root = mkdtempSync(join(tmpdir(), "mo-recent-termin-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const claude = join(root, "claude");
  mkdirSync(join(claude, "projects"), { recursive: true });
  const now = Date.now();
  writeFileSync(join(claude, "history.jsonl"), [1, 2, 3].map((i) =>
    JSON.stringify({ display: `Ask Nora to review step ${i} of the install page`, pastedContents: {}, timestamp: now - i * 60_000, project: "/Users/x/site", sessionId: `s${i}` })).join("\n") + "\n");
  const logs: string[] = [];
  const recent = new RecentPrompts({ collection: { consent: async () => ({ sources: { claude: true, codex: false }, excluded: [] }) } as never,
    claudeDir: claude, codexDir: join(root, "codex"), size: async () => 10, setSize: async () => {}, log: (e) => logs.push(e) });
  await assert.rejects(recent.get({}, { deadline: Date.now() - 1 }), (e) => e instanceof PromptsError && e.code === "recent-slow" && e.status === 503);
  assert.deepEqual(logs, ["glauka.recent-slow"]);
  const w = await recent.get({});
  assert.equal(w.entries.length, 3);
  assert.match(w.entries[0]!.text, /step 1/);
});
