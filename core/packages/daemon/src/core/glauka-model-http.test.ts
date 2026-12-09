/** Model i wysiłek przez prawdziwą drogę: trasa `POST /api/glauka/models` (zapis w settings.json), rozmowa przez
 *  `POST /api/commander/plan` (persona glauka) i atrapa binarki `claude`, która zapisuje argv i środowisko każdego
 *  wywołania oraz odpowiada jak Claude Code 2.1.329 (`modelUsage` z modelem z `--model`; odrzucenie wysiłku na żądanie).
 *  Prawdziwy claude nie startuje. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { GlaukaModels, glaukaModelsRoute } from "./glauka-model";
import { SettingsStore } from "../settings-store";
import type { DockAgent } from "./dock-server";
import { CardStore } from "./agent-card";
import { buildDaemonCoreDeps } from "../daemon";
import { HostRegistry } from "../hosts";
import { resolveDockPaths } from "../paths";
import { ProcTable } from "../proc-table";
import { rmTemp } from "../testing/rm-temp";

interface Call { argv: string[]; env: Record<string, string | null> }

async function rig(t: TestContext, peer: Parameters<typeof PeerGuard.fixed>[0] = "human", agents: DockAgent[] = []) {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-model-"));
  const js = join(dir, "fake-claude.js");
  writeFileSync(js, [
    'const fs = require("node:fs"), path = require("node:path");',
    `const dir = ${JSON.stringify(dir)};`,
    'const argv = process.argv.slice(2);',
    'const env = {}; for (const k of ["CLAUDE_CODE_EFFORT_LEVEL", "CLAUDECODE", "CLAUDE_EFFORT", "PATH"]) env[k] = process.env[k] ?? null;',
    'process.stdin.on("data", () => {});',
    'process.stdin.on("end", () => {',
    '  fs.appendFileSync(path.join(dir, "calls.jsonl"), JSON.stringify({ argv, env }) + "\\n");',
    '  const mode = fs.existsSync(path.join(dir, "mode")) ? fs.readFileSync(path.join(dir, "mode"), "utf8") : "ok";',
    '  if (mode === "reject-effort" && argv.includes("--effort")) {',
    '    process.stdout.write(JSON.stringify({ type: "result", is_error: true, result: "API Error: 400 This model does not support the effort parameter" }));',
    '    process.exit(1);',
    '  }',
    '  const i = argv.indexOf("--model");',
    '  const used = "claude-" + (i >= 0 ? argv[i + 1] : "sonnet") + "-5-5";',
    '  const open = mode.startsWith("open:") ? [{ kind: "open", agentId: mode.slice(5) }] : [];',
    '  const out = { say: "Two agents are working.", intent: "now", lang: "en", points: [], suggestions: open, refs: [], deliveries: [] };',
    '  process.stdout.write(JSON.stringify({ type: "result", is_error: false, structured_output: out, modelUsage: { [used]: { outputTokens: 12 } } }));',
    '});',
  ].join("\n"));
  const bin = join(dir, "claude");
  writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(bin, 0o755);
  const store = new SettingsStore(join(dir, "settings.json"));
  await store.init();
  const models = new GlaukaModels({ store: { get: () => store.glaukaModels, set: (p) => store.setGlaukaModels(p) } });
  const glauka = { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir: join(dir, "journal") };
  const commander = new Commander({ bin, listAgents: () => agents, deliver: async () => ({ ok: false, message: "never" }), glauka, models });
  const server = await startDockServer(0, { listAgents: () => agents, focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander,
    glaukaModels: (o) => glaukaModelsRoute(models, o, async () => ({ calls: await commander.glaukaFiles()!.calls(), claude: true })) },
  { peerGuard: PeerGuard.fixed(peer) });
  // Sesja nadrzędna z własnym wysiłkiem: dziecko nie może go dostać.
  const saved = { a: process.env.CLAUDE_CODE_EFFORT_LEVEL, b: process.env.CLAUDECODE, c: process.env.CLAUDE_EFFORT };
  process.env.CLAUDE_CODE_EFFORT_LEVEL = "max"; process.env.CLAUDECODE = "1"; process.env.CLAUDE_EFFORT = "xhigh";
  t.after(() => {
    for (const [k, v] of [["CLAUDE_CODE_EFFORT_LEVEL", saved.a], ["CLAUDECODE", saved.b], ["CLAUDE_EFFORT", saved.c]] as const) {
      if (v === undefined) delete process.env[k]; else process.env[k] = v;
    }
    commander.close(); server.close(); rmTemp(dir);
  });
  const base = `http://127.0.0.1:${server.port}`;
  const post = async (path: string, body: object) => {
    const res = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: res.status, body: await res.json() as Record<string, any> };
  };
  return {
    dir, store, post,
    mode: (m: string) => writeFileSync(join(dir, "mode"), m),
    calls: (): Call[] => existsSync(join(dir, "calls.jsonl")) ? readFileSync(join(dir, "calls.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [],
    disk: () => existsSync(join(dir, "settings.json")) ? JSON.parse(readFileSync(join(dir, "settings.json"), "utf8")).glauka?.models ?? null : null,
    ask: (message: string, conversationId = "c_0123456789ab") => post("/api/commander/plan", { message, mode: "model", persona: "glauka", conversationId, surface: "widget" }),
  };
}

const flag = (argv: string[], f: string) => { const i = argv.indexOf(f); return i >= 0 ? argv[i + 1] : null; };

test("Settings › models i rozmowa: zapis na dysku, argv z ustawień, „use haiku” na jeden wątek bez wywołania modelu, środowisko bez wysiłku sesji", async (t) => {
  const r = await rig(t);
  let g = await r.post("/api/glauka/models", { op: "get" });
  assert.equal(g.status, 200);
  assert.deepEqual(g.body.models.conversation, { model: "sonnet", effort: "medium" });
  assert.deepEqual(g.body.models.reading, { model: "sonnet", effort: "low" });
  assert.equal(g.body.calls.categories.talk, 0);
  // Gest w Ustawieniach: rozmowa opus / high.
  const s = await r.post("/api/glauka/models", { op: "set", conversation: { model: "opus", effort: "high" } });
  assert.equal(s.status, 200);
  assert.deepEqual(r.disk(), { conversation: { model: "opus", effort: "high" } });
  // Wartość spoza listy nie dochodzi do pliku ani do argv.
  const bad = await r.post("/api/glauka/models", { op: "set", conversation: { model: "opus", effort: "high --tools Bash" } });
  assert.equal(bad.status, 400);
  assert.deepEqual(r.disk(), { conversation: { model: "opus", effort: "high" } });
  // Rozmowa: model i wysiłek z ustawień, bez trybu plan, bez zmiennych wysiłku sesji nadrzędnej.
  const a = await r.ask("what is happening");
  assert.equal(a.status, 200, JSON.stringify(a.body));
  let c = r.calls();
  assert.equal(c.length, 1);
  assert.equal(flag(c[0].argv, "--model"), "opus");
  assert.equal(flag(c[0].argv, "--effort"), "high");
  assert.equal(c[0].argv.includes("--permission-mode"), false);
  assert.deepEqual([c[0].env.CLAUDE_CODE_EFFORT_LEVEL, c[0].env.CLAUDECODE, c[0].env.CLAUDE_EFFORT], [null, null, null]);
  assert.ok(c[0].env.PATH, "reszta środowiska zostaje");
  assert.deepEqual(a.body.plan.glauka.model, { model: "opus", effort: "high", used: "claude-opus-5-5", label: null });
  // „use haiku”: kod zmienia model wątku i sam potwierdza; licznik i model bez wywołania.
  const u = await r.ask("use haiku");
  assert.equal(u.status, 200);
  assert.equal(r.calls().length, 1, "bez wywołania modelu");
  assert.equal(u.body.plan.glauka.modelNote, "haiku for this chat · effort stays high");
  assert.equal(u.body.plan.glauka.say, "haiku for this chat · effort stays high");
  assert.equal(u.body.plan.glauka.model.label, "haiku");
  await r.ask("what is happening");
  c = r.calls();
  assert.equal(flag(c[1].argv, "--model"), "haiku");
  assert.equal(flag(c[1].argv, "--effort"), "high");
  // Inny wątek (nowa rozmowa) idzie dalej z ustawień.
  const other = await r.ask("what is happening", "c_ba9876543210");
  assert.equal(flag(r.calls()[2].argv, "--model"), "opus");
  assert.equal(other.body.plan.glauka.model.label, null);
  // Prośba spoza listy niczego nie zmienia; powrót do ustawień.
  const no = await r.ask("use gpt-6");
  assert.equal(no.body.plan.glauka.modelNote, undefined);
  assert.match(no.body.plan.glauka.say, /Nothing changed\.$/);
  assert.equal(no.body.plan.glauka.model.label, "haiku");
  const back = await r.ask("back to the usual model");
  assert.equal(back.body.plan.glauka.say, "back to opus · high");
  assert.equal(back.body.plan.glauka.model.label, null);
  await r.ask("what is happening");
  assert.equal(flag(r.calls().at(-1)!.argv, "--model"), "opus");
  // Prośba przed dwukropkiem: model wątku zmienia się przed odpowiedzią, model dostaje samą resztę.
  const both = await r.ask("Use Opus and think hard: draft the release note for Landing", "c_00000000beef");
  assert.equal(both.status, 200, JSON.stringify(both.body));
  const last = r.calls().at(-1)!;
  assert.equal(flag(last.argv, "--model"), "opus");
  assert.equal(flag(last.argv, "--effort"), "high");
  assert.equal(both.body.plan.glauka.modelNote, "opus · high for this chat");
  assert.equal(both.body.plan.glauka.say, "Two agents are working.");
  assert.equal(both.body.plan.glauka.model.label, "opus · high");
  g = await r.post("/api/glauka/models", { op: "get" });
  assert.equal(g.body.calls.categories.talk, 5, "potwierdzenia kodu nie liczą się jako wywołania");
});

test("poziom nieprzyjęty: jedno ponowienie bez --effort, odpowiedź dochodzi, Ustawienia pokazują znacznik aż do zmiany poziomu", async (t) => {
  const r = await rig(t);
  r.mode("reject-effort");
  const a = await r.ask("what is happening");
  assert.equal(a.status, 200, JSON.stringify(a.body));
  const c = r.calls();
  assert.equal(c.length, 2);
  assert.equal(flag(c[0].argv, "--effort"), "medium");
  assert.equal(c[1].argv.includes("--effort"), false);
  assert.equal(flag(c[1].argv, "--model"), "sonnet");
  let g = await r.post("/api/glauka/models", { op: "get" });
  assert.equal(g.body.rejected.conversation, true);
  assert.equal(g.body.rejected.reading, false);
  assert.equal(g.body.calls.categories.talk, 1, "odrzucone wywołanie nie zużywa drugiej rezerwacji");
  await r.post("/api/glauka/models", { op: "set", conversation: { effort: "low" } });
  g = await r.post("/api/glauka/models", { op: "get" });
  assert.equal(g.body.rejected.conversation, false);
});

test("agent nie zmienia modelu Glauki ani go nie czyta: 403, plik bez zmian", async (t) => {
  // Klient nieustalony (awaria lsof) też nie: tylko pewny człowiek.
  const u = await rig(t, { pid: null, kind: "unknown", reason: "lsof-error" });
  assert.equal((await u.post("/api/glauka/models", { op: "set", conversation: { model: "opus" } })).status, 403);
  assert.equal(u.disk(), null);
  const r = await rig(t, "agent");
  const s = await r.post("/api/glauka/models", { op: "set", conversation: { model: "opus", effort: "high" } });
  assert.equal(s.status, 403);
  assert.equal(r.disk(), null);
  assert.deepEqual(r.store.glaukaModels.conversation, { model: "sonnet", effort: "medium" });
  assert.equal((await r.post("/api/glauka/models", { op: "get" })).status, 403);
});

const row = (id: string, name: string): DockAgent => ({ id, sessionId: `s-${id}`, canPrompt: true, name, group: "idle", kind: "interactive",
  detail: { kind: "done", text: "Ready" }, glyphSvg: "", meta: "", certainty: null, ageMs: 0, elapsedMs: null, inPlugin: true, active: false,
  workflows: [], where: "Obsidian", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null });

test("„switch to <agent>” i „use v2” idą do rozmowy, nie do modelu; „use opus” zmienia model; reszta po dwukropku z / = 400 bez zmiany modelu", async (t) => {
  const r = await rig(t, "human", [row("p:0:1", "api2"), row("p:0:2", "Codex")]);
  r.mode("open:p:0:1");
  const sw = await r.ask("switch to api2");
  assert.equal(sw.status, 200, JSON.stringify(sw.body));
  assert.equal(r.calls().length, 1, "rozmowa poszła do modelu");
  assert.equal(sw.body.plan.glauka.modelNote, undefined);
  assert.doesNotMatch(sw.body.plan.glauka.say, /Nothing changed/);
  assert.deepEqual(sw.body.plan.glauka.suggestions.map((x: any) => [x.kind, x.agentId]), [["open", "p:0:1"]]);
  assert.equal(sw.body.plan.glauka.model.label, null);
  r.mode("ok");
  for (const message of ["switch to codex", "use v2"]) {
    const a = await r.ask(message);
    assert.equal(a.status, 200, message);
    assert.equal(a.body.plan.glauka.modelNote, undefined, message);
    assert.doesNotMatch(a.body.plan.glauka.say, /Nothing changed/, message);
  }
  assert.equal(r.calls().length, 3);
  const use = await r.ask("use opus");
  assert.equal(use.body.plan.glauka.modelNote, "opus for this chat · effort stays medium");
  assert.equal(r.calls().length, 3, "bez wywołania modelu");
  // Reszta po dwukropku zaczyna się od /: ta sama reguła wejścia co cała wiadomość, model wątku bez zmian.
  const bad = await r.ask("use haiku: /compact", "c_00000000cafe");
  assert.equal(bad.status, 400);
  await r.ask("what is happening", "c_00000000cafe");
  assert.equal(flag(r.calls().at(-1)!.argv, "--model"), "sonnet");
});

test("usługa: buildDaemonCoreDeps zapisuje wybór modelu w settings.json i podaje sędziemu karty, wspólny licznik i model czytania", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-glauka-model-deps-"));
  const paths = resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47904" }, home: dir });
  const store = new SettingsStore(paths.settings);
  await store.init();
  const prevNotify = process.env.MC_DOCK_NOTIFY;
  process.env.MC_DOCK_NOTIFY = "0";
  const d = buildDaemonCoreDeps({ paths, store, table: new ProcTable({ run: async () => "" }), registry: new HostRegistry(), log: () => undefined });
  if (prevNotify === undefined) delete process.env.MC_DOCK_NOTIFY; else process.env.MC_DOCK_NOTIFY = prevNotify;
  t.after(() => { d.registry?.stop(); rmTemp(dir); });
  // Wybór z Ustawień idzie do settings.json demona i wraca z niego.
  assert.ok(d.glaukaModels, "usługa podaje magazyn modeli Glauki");
  await d.glaukaModels.set({ reading: { model: "haiku", effort: "high" } });
  assert.deepEqual(JSON.parse(readFileSync(paths.settings, "utf8")).glauka?.models?.reading, { model: "haiku", effort: "high" });
  assert.deepEqual(d.glaukaModels.get().reading, { model: "haiku", effort: "high" });
  // Sędzia dostaje opcje rdzenia (karty, licznik, model czytania), a katalog wywołań zostaje neutralny.
  const cards = new CardStore(join(dir, "cards"));
  const calls = { reserve: () => ({ ok: true as const }) } as never;
  const models = new GlaukaModels();
  const judge = d.judgeFactory!(null, join(dir, "judge-cache.json"), { cards, calls, models }) as unknown as { cards: CardStore | null; dir: string; opts: Record<string, unknown> };
  t.after(() => (judge as unknown as { stop(): void }).stop());
  assert.equal(judge.cards, cards);
  assert.equal(judge.opts.calls, calls);
  assert.equal(judge.opts.models, models);
  assert.equal(judge.dir, paths.judgeCwd);
});
