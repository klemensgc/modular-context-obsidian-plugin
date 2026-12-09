/** WP-DESKTOP DT-12 (poziom 0; K0-79): komentarze Glauki po zdarzeniach obserwowanego agenta.
 *  - czysta funkcja: ton z grupy i `detail.kind`, szablon w języku profilu, scalenie ze słowami sędziego, ≤ 120 znaków,
 *    tekst sędziego oczyszczony ze znaków sterujących, werdykt niespójny z grupą alarmu nie daje słów;
 *  - FocusController: `remark` na wpisie alarmu, dopowiedzenie ≤ 8 s, po 8 s zostaje szablon, wyłącznik, audyt bez treści;
 *  - DockCore + HTTP: ustawienie `glauka` (klucz `dockGlauka`, domyślnie włączone), `GET /api/agents` niesie `remark`,
 *    `glauka=false` → brak pola; **zero wywołań `claude`** (licznik na `child_process`);
 *  - plik wzorcowy `fixtures/api-alarms-remark.json` (dla aplikacji, DT-13) = to, co produkuje kod.
 *  Dźwięk, sygnały i sędzia to atrapy. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { glaukaRemark, glaukaTone, GLAUKA_TONE_RANK, REMARK_MAX, REMARK_VERDICT_WINDOW_MS } from "./glauka-remarks";
import { FocusController, type FocusDeps } from "./focus";
import { buildDockAgent } from "./dock-model";
import { DOCK_SETTINGS_DEFAULTS, parseDockSettingsPatch, sanitizeDockSettings, startDockServer, type DockAgent, type DockDetailKind, type DockGroup } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { DOCK_SETTING_KEYS, type Language } from "../settings-store";
import { dockSettingsToData, readDockSettings } from "../dock-core";
import { agent, baseFixture, coreFromFixture, NOW, transcript, verdict } from "../testing/fixtures";

const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;
const ID = (n: number) => `c:${SID(n)}`;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

type Report = { topic: string; now: string; question: string };
function row(n: number, group: DockGroup, detail: DockDetailKind = group === "done" ? "done" : "asked", v: { kind?: string; report?: Report } = {}): DockAgent {
  const a = buildDockAgent(1_800_000_000_000, { id: ID(n), sid: SID(n), tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  return { ...a, group, detail: { kind: detail, text: "x" }, verdict: v.kind ?? null, verdictAt: v.kind ? 1 : null, report: v.report ?? null };
}
const rep = (over: Partial<Report> = {}): Report => ({ topic: "", now: "", question: "", ...over });

// ── Czysta funkcja ─────────────────────────────────────────────────────────────

test("ton: done/claimed → ok; decide/confirm/answer/asked/start → urgent; stuck/error → fail; working/idle/terminal → brak", () => {
  const cases: [DockGroup, DockDetailKind, string | null][] = [
    ["done", "done", "ok"], ["done", "claimed", "ok"],
    ["needs", "decide", "urgent"], ["needs", "confirm", "urgent"], ["needs", "answer", "urgent"], ["needs", "asked", "urgent"], ["needs", "start", "urgent"],
    ["needs", "stuck", "fail"], ["needs", "error", "fail"],
    ["working", "doing", null], ["idle", "start", null], ["terminal", "shell", null],
  ];
  for (const [g, k, tone] of cases) {
    assert.equal(glaukaTone({ group: g, detail: { kind: k, text: "" } }), tone, `${g}/${k}`);
    assert.equal(glaukaRemark(row(1, g, k), "en")?.remark.tone ?? null, tone, `${g}/${k} remark`);
  }
  assert.ok(GLAUKA_TONE_RANK.urgent > GLAUKA_TONE_RANK.fail && GLAUKA_TONE_RANK.fail > GLAUKA_TONE_RANK.ok);
});

test("szablon z samego przejścia: język profilu (en/pl), ≤ 120 znaków, źródło `template`", () => {
  const en = glaukaRemark(row(1, "done"), "en")!;
  assert.deepEqual(en, { remark: { tone: "ok", text: "Finished — take a look." }, source: "template" });
  assert.equal(glaukaRemark(row(1, "needs", "error"), "en")!.remark.text, "Stopped on an error — check the log.");
  assert.equal(glaukaRemark(row(1, "needs", "asked"), "en")!.remark.text, "Answer to keep it going.");
  assert.equal(glaukaRemark(row(1, "done"), "pl")!.remark.text, "Skończone — zerknij.");
  assert.equal(glaukaRemark(row(1, "needs", "decide"), "pl")!.remark.text, "Czeka na Twoją decyzję.");
  for (const lang of ["en", "pl"] as Language[]) {
    for (const k of ["done", "claimed"] as DockDetailKind[]) assert.ok(Array.from(glaukaRemark(row(1, "done", k), lang)!.remark.text).length <= REMARK_MAX);
    for (const k of ["decide", "confirm", "answer", "asked", "start", "stuck", "error"] as DockDetailKind[]) {
      const r = glaukaRemark(row(1, "needs", k), lang)!;
      assert.ok(r.remark.text.length > 0 && Array.from(r.remark.text).length <= REMARK_MAX, `${lang}/${k}`);
    }
  }
});

test("scalenie z werdyktem: done_verified → ok + `now`; error → fail + „check the log”; needs_decision → urgent + pytanie", () => {
  const ok = glaukaRemark(row(1, "done", "done", { kind: "done_verified", report: rep({ topic: "Dock tests", now: "Tests passed, 5 of 5." }) }), "en")!;
  assert.deepEqual(ok, { remark: { tone: "ok", text: "Tests passed, 5 of 5." }, source: "verdict" });
  const fail = glaukaRemark(row(1, "needs", "error", { kind: "error", report: rep({ now: "Build failed" }) }), "en")!;
  assert.deepEqual(fail, { remark: { tone: "fail", text: "Build failed — check the log." }, source: "verdict" });
  const urgent = glaukaRemark(row(1, "needs", "decide", { kind: "needs_decision", report: rep({ now: "Asks to continue.", question: "Merge to master?" }) }), "en")!;
  assert.deepEqual(urgent, { remark: { tone: "urgent", text: "Merge to master?" }, source: "verdict" });
  const noQ = glaukaRemark(row(1, "needs", "answer", { kind: "needs_input", report: rep({ now: "Asks for the port." }) }), "en")!;
  assert.equal(noQ.remark.text, "Asks for the port — answer to keep it going.");
  const claimed = glaukaRemark(row(1, "done", "claimed", { kind: "done_claimed", report: rep({ now: "Says the migration ran" }) }), "pl")!;
  assert.deepEqual(claimed.remark, { tone: "ok", text: "Says the migration ran — niesprawdzone." });
  const stuck = glaukaRemark(row(1, "needs", "stuck", { kind: "stuck", report: rep({ now: "Loops on the same test" }) }), "en")!;
  assert.deepEqual(stuck.remark, { tone: "fail", text: "Loops on the same test — seems stuck." });
  // Bez `now` → `topic`; bez słów → szablon.
  assert.equal(glaukaRemark(row(1, "done", "done", { kind: "done_verified", report: rep({ topic: "Release notes" }) }), "en")!.remark.text, "Release notes.");
  assert.equal(glaukaRemark(row(1, "done", "done", { kind: "done_verified", report: rep() }), "en")!.source, "template");
  // `useVerdict = false` (po oknie 8 s) → zawsze szablon.
  assert.equal(glaukaRemark(row(1, "done", "done", { kind: "done_verified", report: rep({ now: "Tests pass." }) }), "en", false)!.source, "template");
});

test("werdykt niespójny z grupą alarmu (np. hook nowszy niż werdykt) nie daje słów; `start` nigdy nie scala", () => {
  assert.equal(glaukaRemark(row(1, "done", "done", { kind: "needs_input", report: rep({ question: "Port?" }) }), "en")!.source, "template");
  assert.equal(glaukaRemark(row(1, "needs", "asked", { kind: "done_verified", report: rep({ now: "Done." }) }), "en")!.source, "template");
  assert.equal(glaukaRemark(row(1, "needs", "start", { kind: "needs_input", report: rep({ question: "Port?" }) }), "en")!.source, "template");
  assert.equal(glaukaRemark(row(1, "done", "done", { kind: "working", report: rep({ now: "Still going" }) }), "en")!.source, "template");
});

test("tekst sędziego: znaki sterujące i przełączniki kierunku usunięte, jedna linia, przycięcie ≤ 120 z wielokropkiem (bez rozcinania emoji)", () => {
  const dirty = glaukaRemark(row(1, "needs", "error", { kind: "error", report: rep({ now: "Build\u0007 failed\n\n\u202eon\u200b step 3." }) }), "en")!;
  assert.equal(dirty.remark.text, "Build failed on step 3 — check the log.");
  const long = "🙂".repeat(200);
  const r = glaukaRemark(row(1, "done", "done", { kind: "done_verified", report: rep({ now: long }) }), "en")!;
  const cps = Array.from(r.remark.text);
  assert.equal(cps.length, REMARK_MAX);
  assert.ok(r.remark.text.endsWith("….") && !/[\ud800-\udbff](?![\udc00-\udfff])/.test(r.remark.text), "bez połówek pary zastępczej");
  const q = glaukaRemark(row(1, "needs", "decide", { kind: "needs_decision", report: rep({ question: "x".repeat(300) }) }), "en")!;
  assert.equal(Array.from(q.remark.text).length, REMARK_MAX);
});

test("moduł komentarzy nie woła modelu ani procesów: bez child_process, commandera, sędziego, sieci i plików (statycznie)", (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const src = readFileSync(join(root, "src/core/glauka-remarks.ts"), "utf8");
  const imports = [...src.matchAll(/^import .* from "([^"]+)";$/gm)].map((m) => m[1]);
  assert.deepEqual(imports.sort(), ["../settings-store", "./dock-server"]);
  for (const bad of ["child_process", "require(", "fetch(", "execFile", "spawn", "commander", "readFile", "writeFile"]) assert.equal(src.includes(bad), false, bad);
});

// ── FocusController ────────────────────────────────────────────────────────────

function rig(over: Partial<FocusDeps> = {}, lang: Language = "en") {
  const st = { now: 1_000, rows: [] as DockAgent[], logs: [] as [string, Record<string, unknown> | undefined][], on: true, sounds: 0 };
  const focus = new FocusController({
    now: () => st.now,
    rows: () => st.rows,
    confirm: async () => null,
    recheck: async () => false,
    kill: () => { throw new Error("żadnych sygnałów w tym teście"); },
    play: () => { st.sounds++; },
    soundOn: () => true,
    saveWatched: async () => undefined,
    remarks: { on: () => st.on, language: () => lang },
    log: (e, f) => { st.logs.push([e, f]); },
    // Bez progu uwagi (UX1 P4) — te testy mają tury zerowej długości.
    minTurnMs: () => 0,
    ...over,
  });
  return { focus, st };
}

test("FocusController: przejście done → remark ok z szablonu od razu; werdykt done_verified w 8 s → słowa sędziego; czas alarmu i dźwięk bez zmian", async () => {
  const { focus, st } = rig();
  st.rows = [row(1, "working", "doing")];
  await focus.watch(ID(1), true);
  st.rows = [row(1, "done")];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms, [{ id: ID(1), kind: "done", at: 1_000, turnMs: 0, quiet: false, remark: { tone: "ok", text: "Finished — take a look." } }]);
  st.now = 1_000 + 5_000;
  st.rows = [row(1, "done", "done", { kind: "done_verified", report: rep({ now: "Tests passed, 5 of 5." }) })];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms, [{ id: ID(1), kind: "done", at: 1_000, turnMs: 0, quiet: false, remark: { tone: "ok", text: "Tests passed, 5 of 5." } }]);
  assert.equal(st.sounds, 1, "dopowiedzenie nie dzwoni");
  // Audyt: ton i źródło, nigdy tekst.
  const remarkLogs = st.logs.filter(([e]) => e.startsWith("focus.remark"));
  assert.deepEqual(remarkLogs, [["focus.remark", { tone: "ok", source: "template" }], ["focus.remark.update", { tone: "ok", source: "verdict" }]]);
  assert.equal(JSON.stringify(st.logs).includes("Tests passed"), false);
  // Werdykt znika (sędzia wyłączony) → słowa zostają.
  st.rows = [row(1, "done")];
  focus.observe(st.rows);
  assert.equal(focus.state().alarms[0].remark?.text, "Tests passed, 5 of 5.");
});

test("FocusController: brak werdyktu do 8 s → zostaje sam szablon, spóźniony werdykt niczego nie zmienia", async () => {
  const { focus, st } = rig();
  st.rows = [row(1, "working", "doing")];
  await focus.watch(ID(1), true);
  st.rows = [row(1, "done")];
  focus.observe(st.rows);
  st.now = 1_000 + REMARK_VERDICT_WINDOW_MS + 1;
  st.rows = [row(1, "done", "done", { kind: "done_verified", report: rep({ now: "Tests pass." }) })];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms[0].remark, { tone: "ok", text: "Finished — take a look." });
  // Na granicy okna (dokładnie 8 s) słowa jeszcze wchodzą.
  const b = rig();
  b.st.rows = [row(2, "working", "doing")];
  await b.focus.watch(ID(2), true);
  b.st.rows = [row(2, "needs", "asked")];
  b.focus.observe(b.st.rows);
  b.st.now = 1_000 + REMARK_VERDICT_WINDOW_MS;
  b.st.rows = [row(2, "needs", "decide", { kind: "needs_decision", report: rep({ question: "Ship it?" }) })];
  b.focus.observe(b.st.rows);
  assert.deepEqual(b.focus.state().alarms[0].remark, { tone: "urgent", text: "Ship it?" });
});

test("FocusController: error → fail, needs_decision → urgent; werdykt zmieniający grupę = nowy alarm z tonem od razu", async () => {
  const { focus, st } = rig();
  st.rows = [row(1, "working", "doing"), row(2, "working", "doing")];
  await focus.watch(ID(1), true);
  await focus.watch(ID(2), true);
  st.rows = [row(1, "needs", "error", { kind: "error", report: rep({ now: "Build failed" }) }), row(2, "needs", "decide", { kind: "needs_decision", report: rep({ question: "Mam kontynuować?" }) })];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms.map((a) => a.remark), [{ tone: "fail", text: "Build failed — check the log." }, { tone: "urgent", text: "Mam kontynuować?" }]);
  // done (hook) → werdykt „error” przestawia grupę na needs: alarm nadpisany (nowe `at`), ton fail.
  const c = rig();
  c.st.rows = [row(3, "working", "doing")];
  await c.focus.watch(ID(3), true);
  c.st.rows = [row(3, "done")];
  c.focus.observe(c.st.rows);
  assert.equal(c.focus.state().alarms[0].remark?.tone, "ok");
  c.st.now = 3_000;
  c.st.rows = [row(3, "needs", "error", { kind: "error", report: rep({ now: "Tests failed: 2 of 5" }) })];
  c.focus.observe(c.st.rows);
  // Ta sama tura (done → needs bez nowej pracy): długość z alarmu „done” (UX1 P4).
  assert.deepEqual(c.focus.state().alarms, [{ id: ID(3), kind: "needs", at: 3_000, turnMs: 0, quiet: false, remark: { tone: "fail", text: "Tests failed: 2 of 5 — check the log." } }]);
});

test("FocusController: glauka=false → brak pola `remark` (i bez audytu); włączenie wraca z komentarzem; bez deps.remarks → nigdy pola", async () => {
  const { focus, st } = rig({}, "pl");
  st.on = false;
  st.rows = [row(1, "working", "doing")];
  await focus.watch(ID(1), true);
  st.rows = [row(1, "done")];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms, [{ id: ID(1), kind: "done", at: 1_000, turnMs: 0, quiet: false }]);
  assert.equal("remark" in focus.state().alarms[0], false);
  assert.equal(st.logs.some(([e]) => e.startsWith("focus.remark")), false);
  st.on = true;
  assert.deepEqual(focus.state().alarms[0].remark, { tone: "ok", text: "Skończone — zerknij." });
  // Wyjątek w getterze nie psuje alarmu.
  const boom = rig({ remarks: { on: () => { throw new Error("x"); }, language: () => { throw new Error("y"); } } });
  boom.st.rows = [row(1, "working", "doing")];
  await boom.focus.watch(ID(1), true);
  boom.st.rows = [row(1, "done")];
  boom.focus.observe(boom.st.rows);
  assert.equal(boom.focus.state().alarms[0].remark?.text, "Skończone — zerknij.", "domyślnie pl, włączone");
  const old = rig({ remarks: undefined });
  old.st.rows = [row(1, "working", "doing")];
  await old.focus.watch(ID(1), true);
  old.st.rows = [row(1, "done")];
  old.focus.observe(old.st.rows);
  assert.deepEqual(old.focus.state().alarms, [{ id: ID(1), kind: "done", at: 1_000, turnMs: 0, quiet: false }]);
});

test("FocusController: stan zwraca kopie — zmiana obiektu z state() nie zmienia alarmu", async () => {
  const { focus, st } = rig();
  st.rows = [row(1, "working", "doing")];
  await focus.watch(ID(1), true);
  st.rows = [row(1, "done")];
  focus.observe(st.rows);
  focus.state().alarms[0].remark!.text = "zmienione";
  assert.equal(focus.state().alarms[0].remark?.text, "Finished — take a look.");
});

// ── Ustawienie `glauka` ────────────────────────────────────────────────────────

test("ustawienie glauka: domyślnie true, klucz dockGlauka, POST /api/settings tylko boolean, sanitize: tylko false wyłącza", () => {
  assert.equal(DOCK_SETTINGS_DEFAULTS.glauka, true);
  assert.ok((DOCK_SETTING_KEYS as readonly string[]).includes("dockGlauka"));
  assert.deepEqual(parseDockSettingsPatch({ glauka: false }), { glauka: false });
  assert.throws(() => parseDockSettingsPatch({ glauka: "no" }), /bad glauka/);
  assert.equal(sanitizeDockSettings({}).glauka, true);
  assert.equal(sanitizeDockSettings({ glauka: false }).glauka, false);
  assert.equal(sanitizeDockSettings({ glauka: "false" }).glauka, true);
  assert.equal(readDockSettings({ dockGlauka: false }).glauka, false);
  assert.equal(dockSettingsToData({ ...DOCK_SETTINGS_DEFAULTS, glauka: false }).dockGlauka, false);
});

// ── DockCore + HTTP, licznik wywołań `claude` ──────────────────────────────────

/** Liczy uruchomienia procesów przez child_process (wszystkie warianty); zwraca te, które dotyczą `claude`. */
function countSpawns(t: { after(fn: () => void): void }): { all: string[]; claude: () => string[] } {
  const cp = process.getBuiltinModule("node:child_process") as unknown as Record<string, (...a: unknown[]) => unknown>;
  const all: string[] = [];
  for (const name of ["spawn", "spawnSync", "execFile", "execFileSync", "exec", "execSync", "fork"]) {
    const orig = cp[name];
    cp[name] = function (this: unknown, ...args: unknown[]) {
      all.push([name, ...args.filter((a) => typeof a === "string" || Array.isArray(a)).map((a) => String(a))].join(" "));
      return orig.apply(this, args);
    };
    t.after(() => { cp[name] = orig; });
  }
  // Licznik działa także dla importów nazwanych w bundlu (tak importuje kod demona): jedno nieszkodliwe /usr/bin/true.
  execFileSync("/usr/bin/true");
  assert.equal(all.length, 1, "licznik child_process nie przechwytuje wywołań");
  all.length = 0;
  return { all, claude: () => all.filter((s) => /claude/i.test(s)) };
}

test("DockCore + GET /api/agents: obserwowany kończy → alarm z remark ok; werdykt sędziego (atrapa) w 8 s → słowa; glauka=false → brak pola; zero wywołań claude", async (t) => {
  const spawns = countSpawns(t);
  const B = "bbbbbbbb-1111-4222-8333-000000000002";
  const working = transcript({ mtime: NOW - 3_000, firstUser: "Build", lastTool: "Edit a.ts", lastUserAt: NOW - 60_000, turns: 2, lastEvent: "tool" });
  const f = baseFixture("glauka", { claude: [agent({ sessionId: B, pid: 1002, status: "busy", state: "working" })], transcripts: { [B]: working }, views: [] });
  const stored: Record<string, unknown> = { dockJudge: true, dockNudges: false };
  const { core } = await coreFromFixture(f, {
    persistence: { load: async () => ({ ...stored }), save: async (x) => { Object.assign(stored, x); } },
    alarmSound: () => undefined, killProcess: () => { throw new Error("bez sygnałów"); }, focusTickMs: 0,
    profile: () => ({ ownerName: null, language: "en", voice: { backend: "off", appleServerConsent: false } }),
  });
  t.after(() => core.stop());
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const agents = async () => (await fetch(`${base}/api/agents?monitor=1`)).json() as Promise<any>;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json().catch(() => null) as any };
  };

  assert.equal((await agents()).settings.glauka, true, "domyślnie włączona");
  assert.equal((await post("/api/watch", { id: `c:${B}`, on: true })).status, 200);
  // Koniec tury (hook/CLI), werdyktu jeszcze nie ma.
  const done = transcript({ mtime: NOW - 1_000, firstUser: "Build", lastAssistant: "Built.", turns: 2, lastEvent: "assistant-text" });
  f.claude = [agent({ sessionId: B, pid: 1002, status: "idle", state: "done" })];
  f.transcripts[B] = done;
  f.now = NOW + 1_000;
  let a = await agents();
  // Tura od promptu (60 s temu) do końca: 61 s ≥ próg uwagi → alarm nie jest cichy (UX1 P4).
  assert.deepEqual(a.alarms, [{ id: `c:${B}`, kind: "done", at: NOW + 1_000, turnMs: 61_000, quiet: false, remark: { tone: "ok", text: "Finished — take a look." } }]);
  // Sędzia (atrapa, bez procesu) dochodzi po 3 s.
  f.verdicts[B] = verdict("done_verified", done, { topic: "Build", now: "Tests passed, 5 of 5.", at: NOW + 3_000 });
  f.now = NOW + 4_000;
  a = await agents();
  assert.deepEqual(a.alarms[0].remark, { tone: "ok", text: "Tests passed, 5 of 5." });
  assert.equal(a.agents.find((x: any) => x.id === `c:${B}`).verdict, "done_verified");
  // Wyłącznik w widgecie: POST /api/settings {glauka:false} → pole znika, zapis dockGlauka.
  const off = await post("/api/settings", { glauka: false });
  assert.deepEqual([off.status, off.body.settings.glauka], [200, false]);
  assert.equal(stored.dockGlauka, false);
  a = await agents();
  assert.deepEqual(a.alarms, [{ id: `c:${B}`, kind: "done", at: NOW + 1_000, turnMs: 61_000, quiet: false }]);
  assert.equal((await post("/api/settings", { glauka: 1 })).status, 400);
  assert.equal((await (await fetch(`${base}/api/settings`)).json() as any).settings.glauka, false);
  // Licznik: żadnego `claude` (ani -p, ani komendanta) w całym przebiegu.
  assert.deepEqual(spawns.claude(), []);
});

test("DockCore: werdykt error po końcu tury → alarm needs z tonem fail od razu (dźwięk drugi raz, jak dziś); zero wywołań claude", async (t) => {
  const spawns = countSpawns(t);
  const B = "bbbbbbbb-1111-4222-8333-000000000002";
  const working = transcript({ mtime: NOW - 3_000, firstUser: "Build", lastTool: "Bash npm test", lastUserAt: NOW - 60_000, turns: 2, lastEvent: "tool" });
  const f = baseFixture("glauka-error", { claude: [agent({ sessionId: B, pid: 1002, status: "busy", state: "working" })], transcripts: { [B]: working }, views: [] });
  let sounds = 0;
  const { core } = await coreFromFixture(f, {
    // UX1 P3: dźwięk domyślnie wyłączony — ten test sprawdza dźwięk, więc go włącza.
    persistence: { load: async () => ({ dockJudge: true, dockNudges: false, dockAlarmSound: true }), save: async () => undefined },
    alarmSound: () => { sounds++; }, killProcess: () => { throw new Error("bez sygnałów"); }, focusTickMs: 0,
    profile: () => ({ ownerName: null, language: "pl", voice: { backend: "off", appleServerConsent: false } }),
  });
  t.after(() => core.stop());
  await core.watchAgent(`c:${B}`, true);
  const done = transcript({ mtime: NOW - 1_000, firstUser: "Build", lastAssistant: "Done?", turns: 2, lastEvent: "assistant-text" });
  f.claude = [agent({ sessionId: B, pid: 1002, status: "idle", state: "done" })];
  f.transcripts[B] = done;
  f.now = NOW + 1_000;
  core.listAgents();
  assert.deepEqual(core.focusState().alarms.map((x) => [x.kind, x.remark?.tone]), [["done", "ok"]]);
  f.verdicts[B] = verdict("error", done, { now: "Testy padły: 2 z 5", at: NOW + 2_000 });
  f.now = NOW + 2_500;
  core.listAgents();
  assert.deepEqual(core.focusState().alarms.map((x) => [x.kind, x.at, x.remark]), [["needs", NOW + 2_500, { tone: "fail", text: "Testy padły: 2 z 5 — zajrzyj do logu." }]]);
  assert.equal(sounds, 2);
  await sleep(5);
  assert.deepEqual(spawns.claude(), []);
});

// ── Plik wzorcowy dla aplikacji (DT-13) ───────────────────────────────────────

test("fixtures/api-alarms-remark.json = wynik FocusController (trzy tony, en; jeden alarm bez remark = glauka wyłączona albo stary demon)", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const file = JSON.parse(readFileSync(join(root, "src/core/fixtures/api-alarms-remark.json"), "utf8"));
  // Próg uwagi 60 s (UX1 P4): tury 120 s i 90 s budzą, tura 20 s jest cicha (`quiet: true`).
  const { focus, st } = rig({ minTurnMs: () => 60_000 });
  st.now = 1_767_225_601_000;
  const turns = [120_000, 90_000, 20_000];
  st.rows = [1, 2, 3].map((n) => ({ ...row(n, "working", "doing"), elapsedMs: turns[n - 1] }));
  for (const n of [1, 2, 3]) await focus.watch(ID(n), true);
  st.rows = [
    row(1, "done", "done", { kind: "done_verified", report: rep({ topic: "Dock tests", now: "Tests passed, 5 of 5." }) }),
    row(2, "needs", "error", { kind: "error", report: rep({ now: "Build failed" }) }),
    row(3, "needs", "decide", { kind: "needs_decision", report: rep({ now: "Asks to continue.", question: "Merge to master?" }) }),
  ];
  focus.observe(st.rows);
  const withRemarks = focus.state().alarms;
  st.on = false;
  const without = focus.state().alarms[0];
  assert.deepEqual(file.alarms, withRemarks, "odśwież plik z wyniku testu, jeśli zmieniły się szablony");
  assert.deepEqual(file.alarmWithoutRemark, without);
  assert.deepEqual(file.settings, { glauka: true });
});
