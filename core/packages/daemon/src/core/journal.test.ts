/** WP-GLAUKA-ROZMOWA §2: dziennik pracy — dzień roboczy 05:00, zapis `.jsonl` + `.md`, pokrycie i luki, retencja,
 *  rozmiar, wyłącznik, kolejka; rekorder promptów i tur (filtr człowieka, werdykt ≤ 90 s, deduplikacja końca tury).
 *  Wyłącznie dane demo (Deck, Invoices, Docs, Forms). */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { dayEndMs, dayStartMs, entryMarkdown, Journal, JournalRecorder, normalizeEntry, relFile, shiftDay, subtractIntervals, workDay,
  type JournalEntry, type RecorderDeps } from "./journal";

const TZ = "Europe/Warsaw";
const at = (iso: string) => Date.parse(iso);
const tmp = () => mkdtempSync(join(tmpdir(), "mo-journal-"));

test("dzień roboczy: 05:00–05:00 w strefie Maca; 01:33 = poprzedni dzień kalendarzowy", () => {
  assert.equal(workDay(at("2030-01-16T01:33:00+01:00"), TZ), "2030-01-15");
  assert.equal(workDay(at("2030-01-16T04:59:00+01:00"), TZ), "2030-01-15");
  assert.equal(workDay(at("2030-01-16T05:00:00+01:00"), TZ), "2030-01-16");
  assert.equal(workDay(at("2030-03-01T02:00:00+01:00"), TZ), "2030-02-28");
  assert.equal(dayStartMs("2030-01-15", TZ), at("2030-01-15T05:00:00+01:00"));
  assert.equal(dayEndMs("2030-01-15", TZ), at("2030-01-16T05:00:00+01:00"));
  // Zmiana czasu (31.03.2030, CET → CEST): 05:00 to już +02:00.
  assert.equal(dayStartMs("2030-03-31", TZ), at("2030-03-31T05:00:00+02:00"));
  assert.equal(shiftDay("2030-01-01", -1), "2029-12-31");
});

test("normalizeEntry: maskowanie, limity długości, pliki względne do cwd, commity 7 znaków", () => {
  const e = normalizeEntry({ at: 1, kind: "prompt", sid: "s", agent: "Invoices", project: "billing", cwd: "/demo/billing",
    text: "Use token=abc123secretvalue and " + "x".repeat(5000),
    files: ["/demo/billing/src/totals.ts", "/elsewhere/x.ts", "../up.ts", "src/ok.ts"],
    commits: [{ hash: "a1b2c3d4e5f6", subject: "Fix: VAT rounding" }, { hash: "nothex", subject: "x" }] })!;
  assert.ok(e.text.includes("[redacted:assignment]"));
  assert.ok(!e.text.includes("abc123secretvalue"));
  assert.ok(e.text.length <= 4000);
  assert.deepEqual(e.files, ["src/totals.ts", "src/ok.ts"]);
  assert.deepEqual(e.commits, [{ hash: "a1b2c3d", subject: "Fix: VAT rounding" }]);
  assert.match(e.id, /^j_[0-9a-f]{12}$/);
  const turn = normalizeEntry({ at: 1, kind: "turn", sid: null, agent: "Deck", project: null, text: "y".repeat(2000) })!;
  assert.ok(turn.text.length <= 600);
  assert.equal(relFile("/a/b/c.ts", "/a"), "b/c.ts");
});

test("wzór .md (§2.2)", () => {
  const md = entryMarkdown({ v: 1, id: "j_000000000001", at: at("2030-01-15T10:31:00+01:00"), kind: "turn", sid: "s", agent: "Invoices", project: "billing",
    text: "VAT rounding fixed, tests green.", durMs: 26 * 60_000, outcome: "done", files: ["src/totals.ts", "src/totals.test.ts"],
    commits: [{ hash: "a1b2c3d", subject: "Fix: VAT rounding" }], links: [{ kind: "pr", title: "#7", url: "https://example.invalid/7" }] }, TZ);
  assert.equal(md, "## 10:31 · Invoices · turn 26 min · done\nVAT rounding fixed, tests green.\n"
    + "Changed: src/totals.ts, src/totals.test.ts · Commits: a1b2c3d Fix: VAT rounding · PR: #7\n\n");
});

test("Journal: zapis .jsonl + .md (0600, katalog 0700), README, odczyt dnia z pliku i kolejki", async () => {
  const dir = join(tmp(), "journal");
  let now = at("2030-01-15T10:00:00+01:00");
  const j = new Journal({ dir, now: () => now, timeZone: TZ, timer: false });
  await j.init();
  j.add({ at: at("2030-01-15T10:05:00+01:00"), kind: "prompt", sid: "s1", agent: "Invoices", project: "billing", by: "owner", text: "Fix VAT rounding in invoice totals." });
  assert.equal((await j.day("2030-01-15")).length, 1, "z kolejki przed flush");
  // Wpis z 01:33 następnego dnia kalendarzowego trafia do pliku dnia D.
  j.add({ at: at("2030-01-16T01:33:00+01:00"), kind: "glauka", sid: null, agent: "Glauka", project: null, text: "Q: Co zrobiliśmy dzisiaj?" });
  now = at("2030-01-16T01:34:00+01:00");
  await j.flush();
  const files = readdirSync(dir).sort();
  assert.deepEqual(files, ["2030-01-15.jsonl", "2030-01-15.md", "README.md", "coverage.json"]);
  assert.equal(statSync(dir).mode & 0o777, 0o700);
  assert.equal(statSync(join(dir, "2030-01-15.jsonl")).mode & 0o777, 0o600);
  const lines = readFileSync(join(dir, "2030-01-15.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  assert.equal(lines.length, 2);
  assert.ok(readFileSync(join(dir, "2030-01-15.md"), "utf8").startsWith("# 2030-01-15\n\n## 10:05 · Invoices · prompt · by owner\nFix VAT rounding"));
  assert.equal((await j.day("2030-01-15")).length, 2);
  rmSync(dir, { recursive: true, force: true });
});

test("Journal: wyłącznik — nic nie jest zapisywane, pokrycie się zamyka, luka po ponownym włączeniu", async () => {
  const dir = join(tmp(), "journal");
  let now = at("2030-01-15T09:00:00+01:00");
  let on = true;
  const j = new Journal({ dir, now: () => now, timeZone: TZ, timer: false, enabled: () => on });
  await j.init();
  now = at("2030-01-15T10:00:00+01:00");
  await j.tick();
  on = false;
  assert.equal(j.add({ at: now, kind: "prompt", sid: "s", agent: "Deck", project: null, text: "x" }), null);
  now = at("2030-01-15T10:30:00+01:00");
  await j.tick();
  on = true;
  now = at("2030-01-15T11:00:00+01:00");
  await j.tick();
  now = at("2030-01-15T12:00:00+01:00");
  await j.tick();
  const gaps = j.gaps("2030-01-15");
  assert.deepEqual(gaps.map((g) => [new Date(g.from).toISOString(), new Date(g.to).toISOString()]), [
    [new Date(at("2030-01-15T05:00:00+01:00")).toISOString(), new Date(at("2030-01-15T09:00:00+01:00")).toISOString()],
    [new Date(at("2030-01-15T10:30:00+01:00")).toISOString(), new Date(at("2030-01-15T11:00:00+01:00")).toISOString()],
  ]);
  assert.equal(j.state, "on");
  // Restart: pokrycie z dysku + nowy przedział od startu (luka na czas przerwy).
  await j.shutdown();
  now = at("2030-01-15T13:00:00+01:00");
  const j2 = new Journal({ dir, now: () => now, timeZone: TZ, timer: false });
  await j2.init();
  const g2 = j2.gaps("2030-01-15");
  assert.equal(g2.length, 3);
  assert.equal(g2[2].from, at("2030-01-15T12:00:00+01:00"));
  assert.equal(g2[2].to, at("2030-01-15T13:00:00+01:00"));
  rmSync(dir, { recursive: true, force: true });
});

test("subtractIntervals: luki < 1 s pomijane", () => {
  assert.deepEqual(subtractIntervals({ from: 0, to: 10_000 }, [{ from: 0, to: 4_000 }, { from: 4_500, to: 10_000 }]), []);
  assert.deepEqual(subtractIntervals({ from: 0, to: 10_000 }, [{ from: 2_000, to: 3_000 }]), [{ from: 0, to: 2_000 }, { from: 3_000, to: 10_000 }]);
});

test("Journal: retencja 30 dni i limit rozmiaru (najstarsze dni najpierw, dzisiejszy zostaje)", async () => {
  const dir = join(tmp(), "journal");
  const now = at("2030-01-15T12:00:00+01:00");
  const j = new Journal({ dir, now: () => now, timeZone: TZ, timer: false, maxBytes: 2_500 });
  await j.init();
  for (const d of ["2029-12-01", "2029-12-15", "2030-01-10", "2030-01-12", "2030-01-15"]) {
    writeFileSync(join(dir, `${d}.jsonl`), "x".repeat(1_000));
    writeFileSync(join(dir, `${d}.md`), "");
  }
  await j.sweep();
  const left = readdirSync(dir).filter((n) => n.endsWith(".jsonl")).sort();
  // 2029-12-01 i 2029-12-15: starsze niż 30 dni; potem limit 2500 B → zostają 2 najnowsze dni.
  assert.deepEqual(left, ["2030-01-12.jsonl", "2030-01-15.jsonl"]);
  rmSync(dir, { recursive: true, force: true });
});

test("Journal: kolejka ≤ 500 wpisów (najstarszy wypada, log klasy)", async () => {
  const dir = join(tmp(), "journal");
  const logs: string[] = [];
  const j = new Journal({ dir, now: () => at("2030-01-15T12:00:00+01:00"), timeZone: TZ, timer: false, log: (e) => logs.push(e) });
  await j.init();
  for (let i = 0; i < 510; i++) j.add({ at: at("2030-01-15T12:00:00+01:00") + i, kind: "turn", sid: "s", agent: "Deck", project: null, text: `t${i}` });
  const day = await j.day("2030-01-15");
  assert.equal(day.length, 500);
  assert.equal(day[0].text, "t10");
  assert.ok(logs.includes("journal.queue-full"));
  rmSync(dir, { recursive: true, force: true });
});

// ── rekorder ──

function rig(over: Partial<RecorderDeps> = {}) {
  let now = at("2030-01-15T10:05:00+01:00");
  const added: JournalEntry[] = [];
  const journal = new Journal({ dir: join(tmp(), "journal"), now: () => now, timeZone: TZ, timer: false });
  journal.onEntry((e) => added.push(e));
  let verdict: { now: string; at: number } | null = null;
  const deps: RecorderDeps = {
    journal, now: () => now,
    row: (sid) => (sid === "neutral" ? null : { name: sid === "s-inv" ? "Invoices" : "Deck", project: "billing", cwd: "/demo/billing" }),
    session: () => ({ agent: "claude", cwd: "/demo/billing", transcriptPath: "/demo/t.jsonl", turnStartedAt: null }),
    verdict: () => verdict,
    readTail: async () => null,
    ...over,
  };
  const rec = new JournalRecorder(deps);
  return { rec, journal, added, setNow: (t: number) => { now = t; }, setVerdict: (v: typeof verdict) => { verdict = v; } };
}

test("rekorder: prompt czeka do końca tury; tura czeka na werdykt sędziego ≤ 90 s, inaczej messageHead", async () => {
  const r = rig();
  r.rec.onPrompt({ sid: "s-inv", at: at("2030-01-15T10:05:00+01:00"), text: "Fix VAT rounding in invoice totals." });
  assert.equal(r.added.length, 0, "prompt w buforze");
  r.setNow(at("2030-01-15T10:31:00+01:00"));
  await r.rec.onTurnEnd({ sid: "s-inv", at: at("2030-01-15T10:31:00+01:00"), messageHead: "Done. VAT rounding fixed." });
  assert.deepEqual(r.added.map((e) => e.kind), ["prompt"]);
  r.setVerdict({ now: "VAT rounding fixed, tests green.", at: at("2030-01-15T10:31:20+01:00") });
  r.setNow(at("2030-01-15T10:31:22+01:00"));
  await r.journal.tick();
  const turn = r.added.find((e) => e.kind === "turn")!;
  assert.equal(turn.text, "VAT rounding fixed, tests green.");
  assert.equal(turn.durMs, 26 * 60_000);
  // Drugi koniec tury (shim + hook http) w ≤ 5 s = jeden wpis.
  await r.rec.onTurnEnd({ sid: "s-inv", at: at("2030-01-15T10:31:02+01:00"), messageHead: "dup" });
  assert.equal(r.added.filter((e) => e.kind === "turn").length, 1);
  // Bez werdyktu: po 90 s zdanie z messageHead.
  r.rec.onPrompt({ sid: "s-deck", at: at("2030-01-15T11:00:00+01:00"), text: "Build a 3-slide pitch for Wave 12." });
  await r.rec.onTurnEnd({ sid: "s-deck", at: at("2030-01-15T11:10:00+01:00"), messageHead: "3 slides ready." });
  r.setVerdict(null);
  r.setNow(at("2030-01-15T11:11:00+01:00"));
  await r.journal.tick();
  assert.equal(r.added.filter((e) => e.kind === "turn").length, 1, "jeszcze czeka");
  r.setNow(at("2030-01-15T11:11:31+01:00"));
  await r.journal.tick();
  assert.equal(r.added.filter((e) => e.kind === "turn").at(-1)!.text, "3 slides ready.");
});

test("rekorder: filtr człowieka (origin.kind, promptSource), sesje sędziego/planera pominięte", async () => {
  const tail = [
    { type: "user", timestamp: "2030-01-15T10:05:00.500+01:00", origin: { kind: "human" }, promptSource: "sdk", message: { content: "Summarize this file." } },
  ].map((x) => JSON.stringify(x)).join("\n");
  const { humanPromptVerdict } = await import("./journal-results");
  const r = rig({ readTail: async () => tail, humanPrompt: humanPromptVerdict });
  r.rec.onPrompt({ sid: "s-inv", at: at("2030-01-15T10:05:00+01:00"), text: "Summarize this file." });
  await r.rec.onTurnEnd({ sid: "s-inv", at: at("2030-01-15T10:06:00+01:00"), messageHead: "ok" });
  assert.equal(r.added.filter((e) => e.kind === "prompt").length, 0, "claude -p (sdk) nie jest promptem właściciela");
  r.rec.onPrompt({ sid: "neutral", at: at("2030-01-15T10:07:00+01:00"), text: "judge prompt" });
  await r.rec.onTurnEnd({ sid: "neutral", at: at("2030-01-15T10:08:00+01:00"), messageHead: "x" });
  await r.journal.shutdown();
  assert.equal(r.added.length, 1, "tylko tura s-inv; sesja neutralna nic");
});

test("rekorder: Codex bez tekstu w hooku → ostatni role:user z rolloutu; `by` z wysyłki InputService", async () => {
  const { codexLastPrompt } = await import("./journal-results");
  const rollout = [
    { type: "response_item", timestamp: "2030-01-15T10:00:00+01:00", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "<environment_context>x</environment_context>" }] } },
    { type: "response_item", timestamp: "2030-01-15T10:00:01+01:00", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "Add Wave 12 form validation." }] } },
  ].map((x) => JSON.stringify(x)).join("\n");
  const r = rig({ readTail: async () => rollout, codexPrompt: codexLastPrompt, session: () => ({ agent: "codex", cwd: "/demo/web", transcriptPath: "/demo/r.jsonl", turnStartedAt: null }),
    byOf: () => "glauka" });
  await r.rec.onTurnEnd({ sid: "s-forms", at: at("2030-01-15T10:20:00+01:00"), messageHead: "Validation added.", agent: "codex" });
  const p = r.added.find((e) => e.kind === "prompt")!;
  assert.equal(p.text, "Add Wave 12 form validation.");
  r.rec.onPrompt({ sid: "s-deck", at: at("2030-01-15T10:30:00+01:00"), text: "Add a pricing slide." });
  await r.rec.onTurnEnd({ sid: "s-deck", at: at("2030-01-15T10:40:00+01:00") });
  assert.equal(r.added.filter((e) => e.kind === "prompt").at(-1)!.by, "glauka");
});

test("rekorder (rewizja 17.11, M1): prompt pracującego agenta i tura czekająca na werdykt są widoczne w odczycie dnia", async () => {
  const r = rig();
  r.rec.onPrompt({ sid: "s-deck", at: at("2030-01-15T10:05:00+01:00"), text: "Build a 3-slide pitch for Wave 12." });
  let day = await r.journal.day("2030-01-15");
  assert.deepEqual(day.map((e) => [e.kind, e.agent, e.text]), [["prompt", "Deck", "Build a 3-slide pitch for Wave 12."]], "prompt w buforze widać");
  assert.equal(r.added.length, 0, "ale jeszcze nie w pliku");
  assert.equal((await r.journal.forAgent("s-deck", 48)).length, 1, "log agenta też go widzi");
  r.setNow(at("2030-01-15T10:20:00+01:00"));
  await r.rec.onTurnEnd({ sid: "s-deck", at: at("2030-01-15T10:20:00+01:00"), messageHead: "3 slides ready." });
  day = await r.journal.day("2030-01-15");
  assert.deepEqual(day.map((e) => [e.kind, e.text]), [["prompt", "Build a 3-slide pitch for Wave 12."], ["turn", "3 slides ready."]], "tura czekająca na werdykt widoczna");
  assert.equal(day.filter((e) => e.kind === "prompt").length, 1, "bez duplikatu promptu z bufora i z kolejki");
});

test("rekorder (rewizja 17.11, M1): prompt długiej tury trafia do pliku po 2 min, bez czekania na koniec tury; koniec tury bez duplikatu", async () => {
  const r = rig();
  r.rec.onPrompt({ sid: "s-deck", at: at("2030-01-15T10:05:00+01:00"), text: "Build a 3-slide pitch for Wave 12." });
  r.setNow(at("2030-01-15T10:06:00+01:00"));
  await r.journal.tick();
  assert.equal(r.added.length, 0, "minuta: jeszcze w buforze");
  r.setNow(at("2030-01-15T10:07:01+01:00"));
  await r.journal.tick();
  await new Promise((res) => setImmediate(res));
  assert.deepEqual(r.added.map((e) => e.kind), ["prompt"], "po 2 min w pliku — awaria demona go nie zgubi");
  await r.rec.onTurnEnd({ sid: "s-deck", at: at("2030-01-15T10:40:00+01:00"), messageHead: "3 slides ready." });
  r.setNow(at("2030-01-15T10:42:00+01:00"));
  await r.journal.tick();
  assert.deepEqual(r.added.map((e) => e.kind), ["prompt", "turn"]);
  assert.equal(r.added[1].durMs, 35 * 60_000, "czas tury liczony od promptu zapisanego wcześniej");
});

test("rekorder (rewizja 17.11): wstrzyknięty tekst (wyjście komendy, przerwanie) nie jest promptem", async () => {
  const r = rig();
  r.rec.onPrompt({ sid: "s-inv", at: at("2030-01-15T10:05:00+01:00"), text: "<bash-stdout>DB_PASSWORD=Kot123!xyz</bash-stdout>" });
  r.rec.onPrompt({ sid: "s-deck", at: at("2030-01-15T10:05:00+01:00"), text: "[Request interrupted by user]" });
  assert.deepEqual(await r.journal.day("2030-01-15"), []);
});
