/** Ewaluacja detektora rutyn na sucho (pakiet WP1-E9 = spec D2 v2 R-c4, §10.3; K0-26, K0-26d): skrypt
 *  `scripts/routines-eval.mjs` uruchamiany jako proces (tak jak w teście akceptacyjnym `--dry`) na fixture
 *  `testing/routines-fixture.json`. Sprawdza: skład fixture'u (§10.3), kod wyjścia i raport JSON (wpisy po bramce,
 *  0 automatów i 0 wznowień w payloadzie, rozmiar ≤24 000, przebieg `RoutineDetector` z atrapą `run`), że kontrola
 *  nie jest pusta (przeciek automatu przez bramkę = FAIL), że tryb bez `--dry` tylko drukuje polecenie (atrapa
 *  `claude` w PATH nigdy nie zostaje uruchomiona), ocenę `--result` (suma `usage.input` z tokenami cache) i to, że
 *  skrypt nie czyści obcego katalogu `--out`. Żaden przypadek nie uruchamia prawdziwego `claude`. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createHash } from "node:crypto";

const ROOT = process.env.MC_DAEMON_ROOT ?? process.cwd();
const SCRIPT = join(ROOT, "scripts/routines-eval.mjs");
const FIXTURE = join(ROOT, "testing/routines-fixture.json");
const BUDGET = 24_000;

interface Criterion { id: string; ok: boolean; detail: string }
interface Report {
  mode: string;
  gate: { sessions: number; entries: number; expectedEntries: number; entriesByGroup: Record<string, number>; actual: Record<string, number>; ok: boolean };
  payload: { chars: number; budget: number; items: number; automatItems: number; automatEntries: number; resumeItems: number; resumeEntries: number; textLeaks: number };
  sizes: { payloadChars: number; systemChars: number; schemaChars: number; estimatedInputTokens: number };
  detector?: {
    started: boolean; outcome?: string; cls?: string | null; added?: number; rejected?: Record<string, number>;
    usage?: { input: number; output: number } | null;
    rawUsage?: { usage: Record<string, number>; meta: Record<string, number> } | null;
  };
  judged?: { found: string[]; fromAutomat: number; fromResume: number; noiseOnly: number; proposals: number } | null;
  criteria: Criterion[];
}

interface Fixture {
  routines: { id: string; occurrences: unknown[] }[];
  noise: unknown[];
  automats: { entrypoint: string; time: string; from: string; to: string; text: string }[];
  resumes: { source?: string; text: string }[];
  filtered: { expect: string }[];
}

function run(args: string[], env: Record<string, string> = {}): { code: number | null; stdout: string; stderr: string } {
  const r = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8", timeout: 90_000, env: { ...process.env, ...env } });
  return { code: r.status, stdout: r.stdout ?? "", stderr: r.stderr ?? "" };
}

function report(stdout: string): Report {
  return JSON.parse(stdout) as Report;
}

function failed(r: Report): string[] {
  return r.criteria.filter((c) => !c.ok).map((c) => c.id).sort();
}

function scratch(t: { after(fn: () => void): void }, prefix: string): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const available = existsSync(SCRIPT) && existsSync(FIXTURE);
const SKIP = available ? false : "brak scripts/routines-eval.mjs albo fixture'u (test spoza pakietu)";

test("fixture: skład wg spec §10.3 — 3 zasiane rutyny, 60 poleceń szumu, 2 automaty o 06:00 z entrypoint ≠ cli, 2 wznowienia", { skip: SKIP }, () => {
  const fx = JSON.parse(readFileSync(FIXTURE, "utf8")) as Fixture;
  assert.equal(fx.routines.length, 3);
  for (const r of fx.routines) assert.ok(r.occurrences.length >= 3, `${r.id}: ≥3 wystąpienia`);
  assert.equal(fx.noise.length, 60);
  assert.equal(fx.automats.length, 2);
  for (const a of fx.automats) {
    assert.notEqual(a.entrypoint, "cli");
    assert.equal(a.time, "06:00");
    assert.ok(a.from < a.to, "codziennie przez kilka dni");
  }
  assert.equal(fx.resumes.length, 2);
  for (const w of fx.resumes) {
    assert.equal(w.source ?? "resume", "resume");
    assert.equal(w.text, "a teraz popraw testy");
  }
  assert.ok(fx.filtered.length > 0);
});

test("--dry: kod 0, wpisy po bramce = oczekiwane, 0 automatów i 0 wznowień w payloadzie, payload ≤24 000, detektor z atrapą run znajduje zasiane", { skip: SKIP }, () => {
  const r = run(["--dry", "--json"]);
  assert.equal(r.code, 0, r.stderr || r.stdout.slice(0, 2000));
  const rep = report(r.stdout);
  assert.equal(rep.mode, "dry");
  assert.deepEqual(failed(rep), []);
  assert.deepEqual(rep.criteria.map((c) => c.id), [
    "bramka", "payload-automaty", "payload-wznowienia", "payload-rozmiar", "payload-poufnosc", "dane",
    "przebieg", "propozycje-automaty", "zasiane", "szum", "szablony", "usage", "atrapa", "logi",
  ]);
  assert.ok(rep.gate.entries > 0);
  assert.equal(rep.gate.entries, rep.gate.expectedEntries);
  assert.equal(rep.gate.entriesByGroup.automat, undefined, "automaty odpadają w bramce");
  assert.equal(rep.gate.entriesByGroup.resume, undefined, "wznowienia odpadają w bramce");
  assert.ok((rep.gate.actual["non-interactive"] ?? 0) >= 60, "≥2 × 30 sesji automatów → non-interactive");
  assert.ok((rep.gate.actual.continued ?? 0) >= 2, "wznowienia → continued");
  assert.equal(rep.payload.automatItems, 0);
  assert.equal(rep.payload.automatEntries, 0);
  assert.equal(rep.payload.resumeItems, 0);
  assert.equal(rep.payload.resumeEntries, 0);
  assert.equal(rep.payload.textLeaks, 0);
  assert.equal(rep.payload.budget, BUDGET);
  assert.ok(rep.payload.chars > 0 && rep.payload.chars <= BUDGET, `rozmiar ${rep.payload.chars}`);
  assert.equal(rep.sizes.payloadChars, rep.payload.chars);
  assert.ok(rep.sizes.systemChars > 0 && rep.sizes.schemaChars > 0 && rep.sizes.estimatedInputTokens > 0);
  assert.equal(rep.detector?.outcome, "ok");
  assert.equal(rep.detector?.added, 3);
  assert.deepEqual(rep.detector?.rejected, { "no-refs": 2 }, "złośliwe pozycje automat/wznowienie nie mają referencji");
  assert.ok(rep.detector?.usage && rep.detector.usage.input > 0 && rep.detector.usage.output > 0);
  assert.deepEqual(rep.judged?.found, ["podsumowanie-ci", "podsumuj-dzien", "przeglad-zgloszen"]);
  assert.equal(rep.judged?.fromAutomat, 0);
  assert.equal(rep.judged?.fromResume, 0);
  assert.equal(rep.judged?.noiseOnly, 0);
  // Tekst raportu (bez --json) wypisuje wymagane liczby.
  const human = run(["--dry"]);
  assert.equal(human.code, 0);
  assert.match(human.stdout, /wpisy po bramce \(history\.jsonl\): \d+/);
  assert.match(human.stdout, /automaty w payloadzie: 0 · wznowienia w payloadzie: 0/);
  assert.match(human.stdout, /rozmiar JSON [\d ]+ \/ 24 000 znaków/);
  assert.match(human.stdout, /Wynik: PASS/);
});

test("kontrola nie jest pusta: automat z entrypoint cli i wznowienie ze startup przechodzą bramkę → FAIL, kod 1", { skip: SKIP }, (t) => {
  const dir = scratch(t, "mc-e9-leak-");
  const fx = JSON.parse(readFileSync(FIXTURE, "utf8")) as Fixture;
  fx.automats[0].entrypoint = "cli";
  fx.resumes[0].source = "startup";
  const leak = join(dir, "fixture.json");
  writeFileSync(leak, JSON.stringify(fx));
  const r = run(["--dry", "--json", "--fixture", leak]);
  assert.equal(r.code, 1, r.stderr);
  const rep = report(r.stdout);
  for (const id of ["bramka", "payload-automaty", "payload-wznowienia", "propozycje-automaty"]) {
    assert.ok(failed(rep).includes(id), `${id} powinno być FAIL`);
  }
  assert.ok(rep.payload.automatEntries >= 30);
  assert.equal(rep.judged?.fromAutomat, 1, "złośliwa pozycja atrapy cytuje przeciekły automat i przechodzi R9");
});

test("bez --dry: zapis payloadu i wydruk polecenia claude -p dla właściciela (S4); atrapa claude w PATH nie zostaje uruchomiona", { skip: SKIP }, (t) => {
  const dir = scratch(t, "mc-e9-print-");
  const bin = join(dir, "bin");
  mkdirSync(bin);
  const marker = join(dir, "claude-uruchomiony");
  writeFileSync(join(bin, "claude"), `#!/bin/sh\ntouch '${marker}'\nexit 0\n`);
  chmodSync(join(bin, "claude"), 0o755);
  const out = join(dir, "out");
  const r = run(["--out", out], { PATH: `${bin}:${process.env.PATH ?? ""}` });
  assert.equal(r.code, 0, r.stderr || r.stdout.slice(0, 2000));
  assert.equal(existsSync(marker), false, "skrypt nie uruchamia claude");
  assert.match(r.stdout, /claude -p --model sonnet --safe-mode --no-session-persistence --tools '' /);
  assert.match(r.stdout, /--json-schema "\$\(cat .*schema\.json'?\)" --system-prompt "\$\(cat .*system\.txt'?\)"/);
  assert.match(r.stdout, /< .*payload\.json'? > .*wynik\.json/);
  assert.match(r.stdout, /--result .*wynik\.json/);
  const payload = readFileSync(join(out, "payload.json"), "utf8");
  assert.ok(payload.length > 0 && payload.length <= BUDGET);
  const parsed = JSON.parse(payload) as { items: { text: string }[] };
  assert.ok(parsed.items.length > 0);
  assert.ok(!payload.includes("/Users/") && !payload.includes(out));
  assert.ok(!parsed.items.some((i) => /logi produkcyjne|zależności npm|a teraz popraw testy/.test(i.text)), "bez automatów i wznowień");
  const meta = JSON.parse(readFileSync(join(out, "meta.json"), "utf8")) as { payloadSha256: string };
  assert.equal(meta.payloadSha256, createHash("sha256").update(payload).digest("hex"));
  for (const f of ["schema.json", "system.txt"]) assert.ok(readFileSync(join(out, f), "utf8").length > 0, f);
  // Ten sam --out drugi raz: katalog ze znacznikiem jest nasz — przebieg powtarzalny, ten sam payload.
  const again = run(["--out", out, "--json"]);
  assert.equal(again.code, 0, again.stderr);
  assert.equal(readFileSync(join(out, "payload.json"), "utf8"), payload);
});

test("--result: wynik atrapy → PASS; pusty wynik → FAIL zasiane, usage.input = input + cache (K0-26d); zły JSON → FAIL przebieg", { skip: SKIP }, (t) => {
  const out = join(scratch(t, "mc-e9-result-"), "out");
  const dry = run(["--dry", "--out", out, "--json"]);
  assert.equal(dry.code, 0, dry.stderr);
  assert.ok(existsSync(join(out, "wynik-atrapa.json")));
  assert.ok(existsSync(join(out, "ocena.json")));

  const ok = run(["--result", join(out, "wynik-atrapa.json"), "--out", out, "--json"]);
  assert.equal(ok.code, 0, ok.stderr);
  const okRep = report(ok.stdout);
  assert.equal(okRep.mode, "result");
  assert.deepEqual(failed(okRep), []);
  assert.equal(okRep.judged?.found.length, 3);

  writeFileSync(join(out, "wynik.json"), JSON.stringify({
    type: "result", is_error: false, structured_output: { routines: [] }, total_cost_usd: 0.0123,
    usage: { input_tokens: 120, cache_creation_input_tokens: 4000, cache_read_input_tokens: 2500, output_tokens: 30 },
  }));
  const empty = run(["--result", "--out", out, "--json"]);
  assert.equal(empty.code, 1, empty.stderr);
  const emptyRep = report(empty.stdout);
  assert.deepEqual(failed(emptyRep), ["zasiane"]);
  assert.deepEqual(emptyRep.detector?.usage, { input: 6620, output: 30 });
  assert.deepEqual(emptyRep.detector?.rawUsage?.usage, { input_tokens: 120, cache_creation_input_tokens: 4000, cache_read_input_tokens: 2500, output_tokens: 30 });
  assert.equal(emptyRep.detector?.rawUsage?.meta.total_cost_usd, 0.0123);

  writeFileSync(join(out, "wynik.json"), "to nie jest JSON");
  const bad = run(["--result", "--out", out, "--json"]);
  assert.equal(bad.code, 1, bad.stderr);
  const badRep = report(bad.stdout);
  assert.ok(failed(badRep).includes("przebieg"));
  assert.equal(badRep.detector?.cls, "bad-output");
});

test("bezpieczeństwo i użycie: obcy niepusty --out → kod 2 bez zmian w katalogu; --dry z --result → kod 2", { skip: SKIP }, (t) => {
  const foreign = scratch(t, "mc-e9-foreign-");
  writeFileSync(join(foreign, "cudzy.txt"), "nie ruszać");
  mkdirSync(join(foreign, "dock"));
  const r = run(["--out", foreign]);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /nie jest pusty/);
  assert.equal(readFileSync(join(foreign, "cudzy.txt"), "utf8"), "nie ruszać");
  assert.ok(existsSync(join(foreign, "dock")), "podkatalog nie został usunięty");
  assert.equal(existsSync(join(foreign, ".mc-routines-eval")), false);
  const both = run(["--dry", "--result"]);
  assert.equal(both.code, 2);
  assert.match(both.stderr, /wykluczają się/);
});
