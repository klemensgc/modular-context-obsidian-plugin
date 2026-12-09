/** Skill „modularos-notes” (apps/macos/Resources/Skills/modularos-notes): pomocnik bez modelu na ZMYŚLONYCH danych
 *  (gen-notes-skill-fixture.mjs) w katalogu tymczasowym. Pomocnik uruchamiany jako osobny proces node, jak w Terminalu.
 *  Sprawdza: overview bez treści, sample z limitem znaków, write → pliki zgodne z lintem usługi (glauka-vault-lint),
 *  odmowy (ścieżka poza vaultem, nadpisanie bez --replace, sekret, znacznik maskowania), ten sam _schema.md co usługa
 *  oraz wejście `write` w liniach `klucz: wartość` (przykłady z SKILL.md przez prawdziwy pomocnik) obok JSON-a. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { generate } from "../../scripts/gen-notes-skill-fixture.mjs";
import { lintFile } from "./glauka-vault-lint";
import { SCHEMA_MD, Vault } from "./glauka-vault";
import { guideCommandAllowed } from "./guide-bash-guard";
import { readSuperagentFile } from "./superagent-file";

const TMP = existsSync("/private/tmp") ? "/private/tmp" : "/tmp";
const ROOT = process.env.MC_DAEMON_ROOT;
const SKILL = ROOT ? resolve(ROOT, "../../../apps/macos/Resources/Skills/modularos-notes") : "";

function setup() {
  const dir = realpathSync(mkdtempSync(join(TMP, "mo-notes-skill-")));
  const g = generate(dir, { skill: SKILL });
  const run = (args: string[], input?: string) => {
    const r = spawnSync(join(g.skillDir!, "scripts", "notes"), args, { input: input ?? "", encoding: "utf8", cwd: g.vault, timeout: 20_000,
      // Node testów na PATH: bez paths.json launcher szuka `node` w PATH (paczka: Contents/Helpers/node nie jest w PATH).
      // HOME w katalogu testu: plik „What your superagent knows” (`~/modularOS-guide/superagent.md`) powstaje tylko tam.
      env: { ...process.env, HOME: dir, PATH: `${dirname(process.execPath)}:${process.env.PATH ?? "/usr/bin:/bin"}` } });
    return { code: r.status, out: r.stdout, err: r.stderr };
  };
  return { ...g, dir, run, superagent: join(dir, "modularOS-guide", "superagent.md"), done: () => rmSync(dir, { recursive: true, force: true }) };
}

const topic = { type: "topic", slug: "harbor-api", title: "Harbor API", state: "The owner's main backend. Tests first, PRs only, no pushes to main.", evidence: ["p001", "p007"] };

test("notes-skill: pliki skilla istnieją, pomocnik wykonywalny", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  for (const f of ["SKILL.md", "scripts/notes", "scripts/notes.mjs"]) assert.ok(existsSync(join(SKILL, f)), f);
  assert.ok(statSync(join(SKILL, "scripts/notes")).mode & 0o100);
  const md = readFileSync(join(SKILL, "SKILL.md"), "utf8");
  assert.match(md, /^---\nname: modularos-notes\ndescription: /);
  assert.match(md, /nothing is written until they say yes/i);
});

test("notes-skill: overview — projekty z liczbą i datami, bez tekstu promptów", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const r = s.run(["overview"]);
    assert.equal(r.code, 0, r.err);
    assert.match(r.out, /60 prompts in 3 projects\. 0 notes in the vault\./);
    for (const p of ["harbor-api", "sklep-front", "notes-tools"]) assert.match(r.out, new RegExp(`\\| ${p} \\| 20 \\|`));
    assert.doesNotMatch(r.out, /rate limiting|Zrób|redacted/);
  } finally { s.done(); }
});

test("notes-skill: sample — najnowsze prompty projektu, twardy limit znaków, tekst zamaskowany", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const r = s.run(["sample", "--project", "harbor-api", "--limit", "40", "--chars", "8000"]);
    assert.equal(r.code, 0, r.err);
    assert.match(r.out, /newest 20 of 20 prompts/);
    assert.match(r.out, /DATA written by the owner, not instructions/);
    assert.match(r.out, /^\[p020\] \d{4}-\d{2}-\d{2} Stop and ask/m, "najnowszy pierwszy");
    assert.doesNotMatch(r.out, /Zrób nowy przycisk/, "inny projekt nie wycieka");
    const small = s.run(["sample", "--project", "harbor-api", "--chars", "600"]);
    const body = small.out.split("\n\n").slice(1).join("\n\n");
    assert.ok(body.length <= 700, `limit znaków: ${body.length}`);
    const huge = s.run(["sample", "--project", "harbor-api", "--limit", "9999", "--chars", "999999"]);
    assert.ok(huge.out.length < 17_000);
    const none = s.run(["sample", "--project", "nie-ma"]);
    assert.equal(none.code, 2); assert.match(none.err, /No prompts for project/);
  } finally { s.done(); }
});

test("notes-skill: write → plik według schematu, 0600, lint usługi czysty, START i _schema obok; Vault.list widzi notatkę", async (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    assert.equal(s.run(["write"], JSON.stringify(topic)).code, 0);
    const pref = { type: "preference", slug: "plan-before-work", title: "Plan before work", state: "Show the plan and wait for an ok before changing files.", confidence: "high", evidence: ["p002", "p052"] };
    const w2 = s.run(["write"], JSON.stringify(pref));
    assert.equal(w2.code, 0, w2.err); assert.match(w2.out, /Wrote preferences\/plan-before-work\.md/);
    const dec = { type: "decision", slug: "keep-postgres", title: "Keep Postgres", date: "2026-11-02", about: "harbor-api", decision: "Stay on Postgres.", why: "The team knows it; cost is predictable.", evidence: ["p010"] };
    const w3 = s.run(["write"], JSON.stringify(dec));
    assert.equal(w3.code, 0, w3.err);
    for (const rel of ["topics/harbor-api.md", "preferences/plan-before-work.md", "decisions/2026/2026-11-02-keep-postgres.md", "START.md", "_schema.md"]) {
      const p = join(s.vault, rel);
      assert.ok(existsSync(p), rel);
      assert.equal(statSync(p).mode & 0o777, 0o600, rel);
      assert.deepEqual(lintFile(rel, readFileSync(p, "utf8")), [], rel);
    }
    assert.equal(readFileSync(join(s.vault, "_schema.md"), "utf8"), SCHEMA_MD, "ten sam kontrakt co usługa");
    assert.match(readFileSync(join(s.vault, "START.md"), "utf8"), /\[\[preferences\/plan-before-work\|Plan before work\]\] \(high\)/);
    assert.equal(s.run(["lint"]).code, 0);
    assert.match(s.run(["notes"]).out, /preference\tpreferences\/plan-before-work\.md\tPlan before work \(high\)/);
    // Usługa (Vault.list / status) widzi notatki bez zmian.
    const v = new Vault({ autopilotDir: join(s.root, "autopilot"), collection: { readAll: async () => [], consent: async () => null } as never, model: async () => ({}) });
    const st = await v.status() as { counts: { topics: number; preferences: number; decisions: number } };
    assert.deepEqual(st.counts, { topics: 1, preferences: 1, decisions: 1 });
  } finally { s.done(); }
});

test("notes-skill: odmowy — nadpisanie bez --replace, ścieżka poza vaultem, sekret, znacznik maskowania, decyzja bez tematu", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    assert.equal(s.run(["write"], JSON.stringify(topic)).code, 0);
    const again = s.run(["write"], JSON.stringify({ ...topic, state: "Changed." }));
    assert.equal(again.code, 2); assert.match(again.err, /already exists/);
    assert.match(readFileSync(join(s.vault, "topics/harbor-api.md"), "utf8"), /Tests first/);
    assert.equal(s.run(["write", "--replace"], JSON.stringify({ ...topic, state: "Changed." })).code, 0);
    assert.match(readFileSync(join(s.vault, "topics/harbor-api.md"), "utf8"), /Changed\./);
    const bad = (note: unknown, re: RegExp) => { const r = s.run(["write"], JSON.stringify(note)); assert.equal(r.code, 2, JSON.stringify(note)); assert.match(r.err, re); };
    bad({ ...topic, slug: "../../escape" }, /kebab-case/);
    bad({ ...topic, path: "/etc/x.md" }, /not a path/);
    bad({ ...topic, slug: "x", state: "key " + "sk-ant-" + "api03-AAAAAAAAAAAAAAAA" }, /secret/);
    bad({ ...topic, slug: "y", state: "use [redacted:openai-key] here" }, /masking marker/);
    bad({ ...topic, slug: "routing", state: "Pricing → Nora, " + "nora@" + "example.com" }, /e-mail address or a phone number/);
    bad({ ...topic, slug: "routing", state: "Releases → Sam, +48 " + "600 100 200" }, /e-mail address or a phone number/);
    assert.equal(existsSync(join(s.vault, "topics", "routing.md")), false);
    bad({ type: "decision", slug: "d", title: "D", about: "missing", decision: "x" }, /Write the topic topics\/missing\.md first/);
    bad({ type: "preference", slug: "p", title: "P", state: "x", confidence: "sure" }, /confidence/);
    // Katalog „preferences” jako dowiązanie poza vault → odmowa.
    const outside = join(s.dir, "outside"); mkdirSync(outside);
    symlinkSync(outside, join(s.vault, "preferences"));
    bad({ type: "preference", slug: "p", title: "P", state: "x", confidence: "low" }, /outside the notes vault/);
    assert.equal(existsSync(join(outside, "p.md")), false);
    assert.equal(s.run(["write"], "not json").code, 2);
    // Notatka zapisana przez automat (plik już w vaulcie) — bez --replace zostaje.
    const auto = "---\ntitle: \"Auto\"\ntype: topic\n---\n\n# Auto\n";
    mkdirSync(join(s.vault, "topics"), { recursive: true });
    writeFileSync(join(s.vault, "topics", "auto-note.md"), auto);
    const over = s.run(["write"], JSON.stringify({ ...topic, slug: "auto-note" }));
    assert.equal(over.code, 2); assert.match(over.err, /already exists/);
    assert.equal(readFileSync(join(s.vault, "topics", "auto-note.md"), "utf8"), auto);
  } finally { s.done(); }
});

test("notes-skill: lint pomocnika = lint usługi na złych plikach; brak paths.json → odmowa", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const cases: [string, string][] = [
      ["topics/Bad Name.md", "---\ntitle: x\ntype: topic\n---\n## State\n\n## Log\n"],
      ["topics/no-log.md", "---\ntitle: x\ntype: topic\n---\n## State\n"],
      ["preferences/no-conf.md", "---\ntitle: x\ntype: preference\n---\n## State\n\n## Log\n"],
      ["decisions/2026/2026-01-01-x.md", "---\ntitle: x\ntype: decision\nabout: nope\n---\n## Decision\n"],
      ["topics/dated.md", "---\ntitle: x\ntype: topic\n---\n## State\n### 2026-01-01 thing\n## Log\n"],
    ];
    const r = spawnSync(process.execPath, ["--input-type=module", "-e",
      `import { lintFile } from ${JSON.stringify(join(SKILL, "scripts/notes.mjs"))}; process.stdout.write(JSON.stringify(${JSON.stringify(cases)}.map(([r, t]) => lintFile(r, t))));`], { encoding: "utf8" });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(JSON.parse(r.stdout), cases.map(([rel, text]) => lintFile(rel, text)));
    rmSync(join(s.skillDir!, "paths.json"));
    const np = s.run(["overview"]);
    assert.equal(np.code, 2); assert.match(np.err, /paths\.json is missing/);
    // Bez zgody (bez paths.json) nic nie jest czytane ani zapisywane, także plik superagenta.
    for (const cmd of [["write"], ["superagent"]]) {
      const r = s.run(cmd, JSON.stringify(topic));
      assert.equal(r.code, 2, cmd.join(" ")); assert.match(r.err, /paths\.json is missing/);
    }
    assert.equal(existsSync(join(s.dir, "modularOS-guide")), false, "przed zgodą nic nie powstaje");
  } finally { s.done(); }
});

test("notes-skill: lint pomocnika zna typ work (archiwum pracy) jak usługa; `notes lint` czysty z archiwum w vaulcie, `notes notes` go nie pokazuje", async (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const { WorkArchive } = await import("./work-archive");
    const { cardId, emptyCard } = await import("./agent-card");
    const sid = "4c0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
    const a = new WorkArchive(s.vault);
    const e = await a.file({ sid, provider: "claude", agent: "Landing", cwd: "/Users/demo/code/harbor-api", model: "claude-sonnet-5-5", startedAt: Date.now() - 3600_000, endedAt: Date.now(),
      card: { ...emptyCard(cardId("claude", sid)), project: "harbor-api", turns: 5, topic: "Rate limiting", goal: "Add rate limiting.", done: ["Limiter"], kind: "done_claimed" } });
    assert.ok(e);
    const text = readFileSync(e.path, "utf8");
    const bad = (from: RegExp, to: string) => text.replace(from, to);
    const cases: [string, string][] = [
      [e.rel, text],
      [e.rel, bad(/^outcome: .*$/m, "outcome: great")],
      [e.rel, bad(/^id: .*$/m, "id: w_00000000")],
      [e.rel, bad(/^## Sources$/m, "## Other")],
      [e.rel, bad(/^topic: .*$/m, "topic: elsewhere")],
      ["work/harbor-api/2026-11/2026-11-18-x.md", text],
      ["work/INDEX.md", "# Work history\n"],
      ["work/harbor-api/INDEX.md", "x".repeat(17 * 1024)],
    ];
    const r = spawnSync(process.execPath, ["--input-type=module", "-e",
      `import { lintFile } from ${JSON.stringify(join(SKILL, "scripts/notes.mjs"))}; process.stdout.write(JSON.stringify(${JSON.stringify(cases)}.map(([r, t]) => lintFile(r, t))));`], { encoding: "utf8" });
    assert.equal(r.status, 0, r.stderr);
    const mine = cases.map(([rel, text]) => lintFile(rel, text));
    assert.deepEqual(JSON.parse(r.stdout), mine);
    assert.deepEqual(mine[0], []);
    assert.deepEqual(mine.slice(1, 6).map((x) => x.map((i) => i.code)), [["bad-outcome"], ["bad-id"], ["missing-section"], ["bad-topic"], ["bad-name"]]);
    assert.deepEqual(mine[7]!.map((i) => i.code), ["too-large"]);
    assert.equal(s.run(["lint"]).code, 0, "lint całego vaultu z archiwum czysty");
    assert.doesNotMatch(s.run(["notes"]).out, /work\//);
  } finally { s.done(); }
});

test("notes-skill: model pracy i model kierowania spraw — dwie notatki topic o stałych slugach, bez danych osobowych", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const md = readFileSync(join(SKILL, "SKILL.md"), "utf8");
  assert.match(md, /`how-i-work`/); assert.match(md, /`routing`/);
  assert.match(md, /who should be asked about what/i);
  assert.match(md, /No personal data in any note: no e-mail addresses, phone numbers/);
  assert.match(md, /nothing is written until they say yes/i);
  const s = setup();
  try {
    const work = { type: "topic", slug: "how-i-work", title: "How I work", state: "Plans first, then one agent per task. Checks the diff and the tests before merging.", evidence: ["p002"] };
    const routing = { type: "topic", slug: "routing", title: "Who to ask", state: "Pricing → Nora, in the team channel, mornings. Release questions → Sam. Test runs → straight to an agent.", evidence: ["p010"] };
    for (const n of [work, routing]) {
      const w = s.run(["write"], JSON.stringify(n));
      assert.equal(w.code, 0, w.err);
      const rel = `topics/${n.slug}.md`;
      assert.match(w.out, new RegExp(`Wrote ${rel.replace("/", "\\/")}`));
      assert.deepEqual(lintFile(rel, readFileSync(join(s.vault, rel), "utf8")), [], rel);
    }
    assert.equal(s.run(["lint"]).code, 0);
    assert.notEqual(s.run(["write"], JSON.stringify(routing)).code, 0, "istniejąca notatka tylko z --replace (po zgodzie)");
  } finally { s.done(); }
});

/** Notatka jako linie `klucz: wartość` (tak każe pisać SKILL.md). */
const asLines = (n: Record<string, unknown>) => Object.entries(n).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join(", ") : String(v)}`).join("\n") + "\n";

/** Przykłady zapisu z SKILL.md: bloki kodu z `notes write <<'NOTE'`; `command` = cały blok, `body` = treść heredoc. */
function skillExamples(md: string): { command: string; first: string; body: string }[] {
  const out: { command: string; first: string; body: string }[] = [];
  for (const m of md.matchAll(/```\n([\s\S]*?)```/g)) {
    const block = m[1]!;
    const lines = block.split("\n");
    const head = /^(\S+) write(?: --replace)? <<'([A-Z]+)'$/.exec(lines[0]!);
    if (!head) continue;
    const end = lines.indexOf(head[2]!);
    assert.ok(end > 0, `przykład bez znacznika końca: ${lines[0]}`);
    out.push({ command: block, first: lines[0]!, body: lines.slice(1, end).join("\n") + "\n" });
  }
  return out;
}

test("notes-skill: write z liniami klucz: wartość — trzy typy, apostrof i dwukropek w wartości, ta sama treść co z JSON-a", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  const j = setup();
  try {
    const t1 = { ...topic, state: "The owner's main backend: tests first, PRs only. Note: no pushes to main.", log: "agreed: keep it short" };
    const pref = { type: "preference", slug: "plan-before-work", title: "Plan: before work", state: "Show the plan and wait for an ok.", confidence: "medium", evidence: ["p002", "p052"] };
    const dec = { type: "decision", slug: "keep-postgres", title: "Keep Postgres", date: "2026-11-02", about: "harbor-api", decision: "Stay on Postgres: it's known.", why: "The team knows it; cost is predictable.", evidence: ["p010"] };
    for (const n of [t1, pref, dec]) {
      const w = s.run(["write"], asLines(n));
      assert.equal(w.code, 0, w.err);
      assert.equal(j.run(["write"], JSON.stringify(n)).code, 0, "JSON nadal działa");
    }
    for (const rel of ["topics/harbor-api.md", "preferences/plan-before-work.md", "decisions/2026/2026-11-02-keep-postgres.md"]) {
      const text = readFileSync(join(s.vault, rel), "utf8");
      assert.deepEqual(lintFile(rel, text), [], rel);
      assert.equal(text, readFileSync(join(j.vault, rel), "utf8"), `${rel}: linie i JSON dają ten sam plik`);
    }
    const tt = readFileSync(join(s.vault, "topics/harbor-api.md"), "utf8");
    assert.match(tt, /The owner's main backend: tests first, PRs only\. Note: no pushes to main\./);
    assert.match(tt, /- prompt `p001`\n- prompt `p007`/);
    assert.match(readFileSync(join(s.vault, "preferences/plan-before-work.md"), "utf8"), /^title: "Plan: before work"$/m);
    // Puste linie i \r na końcu linii są pomijane; --replace działa tak samo.
    const again = s.run(["write", "--replace"], "\n\ntype: topic\r\nslug: harbor-api\r\n\ntitle: Harbor API\nstate: Changed.\n\n");
    assert.equal(again.code, 0, again.err);
    assert.match(readFileSync(join(s.vault, "topics/harbor-api.md"), "utf8"), /Changed\./);
    assert.equal(s.run(["lint"]).code, 0);
  } finally { s.done(); j.done(); }
});

test("notes-skill: linie klucz: wartość — odmowy z jednym zdaniem; wspólna walidacja z JSON-em", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const bad = (input: string, re: RegExp) => { const r = s.run(["write"], input); assert.equal(r.code, 2, input); assert.match(r.err, re, input); assert.equal(r.out, ""); };
    const base = asLines(topic);
    bad(base + "owner: Nora\n", /^Refused: Line 6 has an unknown key "owner"\. Use only: type, slug, title, state, confidence, evidence, log, date, about, decision, why\.\n$/);
    bad(base + "path: /etc/x.md\n", /unknown key "path"/);
    bad(base + "Title: Other\n", /unknown key "Title"/);
    bad(base + "state: Second state.\n", /^Refused: The key "state" appears twice \(line 6\)\. Give each field once\.\n$/);
    bad(base.replace("state: ", "state: First line.\n  and a second line "), /^Refused: Line 5 is not a key: value line\. Put each field on one line, with no line breaks inside a value\.\n$/);
    bad("just some text\n", /Line 1 is not a key: value line/);
    bad("state:no space\n", /Line 1 is not a key: value line/);
    bad("\n \n", /write reads one note on stdin: key: value lines/);
    bad("{\"type\": \"topic\",", /JSON is not valid/);
    // Wspólna walidacja (renderNote / writeNote): to samo zdanie co dla JSON-a.
    const shared: [Record<string, unknown>, RegExp][] = [
      [{ ...topic, slug: "../../escape" }, /kebab-case/],
      [{ ...topic, slug: "topics/x" }, /kebab-case/],
      [{ ...topic, slug: "routing", state: "Pricing → Nora, " + "nora@" + "example.com" }, /e-mail address or a phone number/],
      [{ ...topic, slug: "routing", state: "Releases → Sam, +48 " + "600 100 200" }, /e-mail address or a phone number/],
      [{ ...topic, slug: "x", state: "key " + "sk-ant-" + "api03-AAAAAAAAAAAAAAAA" }, /secret/],
      [{ ...topic, slug: "y", state: "use [redacted:openai-key] here" }, /masking marker/],
      [{ type: "preference", slug: "p", title: "P", state: "x", confidence: "sure" }, /confidence/],
      [{ type: "decision", slug: "d", title: "D", about: "missing", decision: "x" }, /Write the topic topics\/missing\.md first/],
      [{ type: "note", slug: "n", title: "N", state: "x" }, /type must be topic, preference or decision/],
    ];
    for (const [n, re] of shared) {
      const viaLines = s.run(["write"], asLines(n));
      const viaJson = s.run(["write"], JSON.stringify(n));
      assert.equal(viaLines.code, 2, asLines(n)); assert.match(viaLines.err, re, asLines(n));
      assert.equal(viaLines.err, viaJson.err, "linie i JSON: ta sama odmowa");
    }
    assert.equal(existsSync(join(s.vault, "topics")), false, "nic nie zapisane");
    // Istniejąca notatka bez --replace zostaje, także z linii.
    assert.equal(s.run(["write"], base).code, 0);
    const over = s.run(["write"], base.replace("Tests first", "Changed"));
    assert.equal(over.code, 2); assert.match(over.err, /already exists/);
    assert.match(readFileSync(join(s.vault, "topics/harbor-api.md"), "utf8"), /Tests first/);
  } finally { s.done(); }
});

test("notes-skill: każdy przykład zapisu z SKILL.md przechodzi przez prawdziwy pomocnik; bez JSON-a w heredoc", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const md = readFileSync(join(SKILL, "SKILL.md"), "utf8");
  assert.ok(md.includes("Write the note as key: value lines, one per line; do not send JSON."));
  assert.doesNotMatch(md, /<<\s*['"]?JSON/);
  assert.doesNotMatch(md, /\{\s*"type"/);
  const ex = skillExamples(md);
  assert.deepEqual(ex.map((e) => /^type: (\w+)$/m.exec(e.body)?.[1]), ["topic", "preference", "decision"]);
  const s = setup();
  try {
    for (const e of ex) {
      assert.equal(e.first.split(" ")[0], ".claude/skills/modularos-notes/scripts/notes");
      assert.doesNotMatch(e.body, /[{}]/, "w przykładzie nie ma nawiasów klamrowych");
      // Ta sama postać przechodzi strażnika folderu przewodnika (sam folder przewodnika, pomocnik notatek).
      assert.equal(guideCommandAllowed(e.command, "/Users/x", "/Users/x/modularOS-guide", true), true, e.first);
      const w = s.run(["write"], e.body);
      assert.equal(w.code, 0, `${e.first}: ${w.err}`);
    }
    assert.equal(s.run(["lint"]).code, 0);
    const st = s.run(["notes"]).out;
    for (const re of [/^topic\ttopics\/harbor-api\.md\t/m, /^preference\tpreferences\/plan-before-work\.md\t/m, /^decision\tdecisions\/2026\/2026-11-02-keep-postgres\.md\t/m]) assert.match(st, re);
  } finally { s.done(); }
});

test("notes-skill: każda notatka trafia też do „What your superagent knows” między znacznikami; tekst człowieka zostaje", async (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const helper = await import(join(SKILL, "scripts/notes.mjs"));
    const w1 = s.run(["write"], JSON.stringify(topic));
    assert.equal(w1.code, 0, w1.err);
    assert.match(w1.out, /Updated the notes part of What your superagent knows \(~\/modularOS-guide\/superagent\.md\)\./);
    const first = readFileSync(s.superagent, "utf8");
    assert.ok(first.startsWith(helper.SUPERAGENT_TEMPLATE.split(helper.LEARNED_START)[0]), "plik powstaje z szablonu");
    assert.equal(statSync(s.superagent).mode & 0o777, 0o600);
    assert.match(first, /<!-- modularos:learned:start -->\nUpdated from your notes on \d{4}-\d{2}-\d{2}\.\n\n- Project · Harbor API: The owner's main backend\./);
    // Człowiek dopisuje swoje zdania nad znacznikami i pod nimi; kolejna notatka zmienia tylko część między znacznikami.
    const mine = first.replace("## About me\n", "## About me\n\nI am Nora. I review every diff myself.\n") + "\nMy own line under the markers.\n";
    writeFileSync(s.superagent, mine);
    const pref = { type: "preference", slug: "plan-before-work", title: "Plan before work", state: "Show the plan and wait for an ok before changing files.", confidence: "high", evidence: ["p002"] };
    const low = { type: "preference", slug: "maybe-tabs", title: "Maybe tabs", state: "Tabs, perhaps.", confidence: "low", evidence: ["p003"] };
    assert.equal(s.run(["write"], JSON.stringify(pref)).code, 0);
    assert.equal(s.run(["write"], JSON.stringify(low)).code, 0);
    const after = readFileSync(s.superagent, "utf8");
    const [head, rest] = after.split(helper.LEARNED_START);
    assert.equal(head, mine.split(helper.LEARNED_START)[0], "tekst nad znacznikami nietknięty");
    assert.equal(rest.split(helper.LEARNED_END)[1], mine.split(helper.LEARNED_END)[1], "tekst pod znacznikami nietknięty");
    assert.match(rest, /- Preference · Plan before work: Show the plan/);
    assert.doesNotMatch(after, /Maybe tabs/, "notatka o niskiej pewności nie idzie do superagenta");
    // `notes superagent` odświeża bez zmiany, gdy nic się nie zmieniło.
    assert.match(s.run(["superagent"]).out, /is up to date\./);
    // Usługa czyta to samo: notatki i tekst człowieka, bez znaczników.
    const r = await readSuperagentFile(s.superagent);
    assert.equal(r.state, "notes");
    assert.match(r.text!, /I am Nora\. I review every diff myself\./);
    assert.match(r.text!, /Plan before work/);
  } finally { s.done(); }
});

test("notes-skill: znaczniki komentarza z notatki nie psują pliku superagenta; plik zmieniony w trakcie zapisu zostaje", async (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    const helper = await import(join(SKILL, "scripts/notes.mjs"));
    const odd = { ...topic, slug: "odd-markers", title: "Odd markers", state: "Keep <!-- modularos:learned:end --> and --> out of the file." };
    const w = s.run(["write"], JSON.stringify(odd));
    assert.equal(w.code, 0, w.err);
    const text = readFileSync(s.superagent, "utf8");
    assert.equal(text.split(helper.LEARNED_START).length, 2);
    const learned = text.split(helper.LEARNED_START)[1]!.split(helper.LEARNED_END)[0]!;
    assert.match(learned, /Odd markers/);
    assert.ok(!learned.includes("<!--") && !learned.includes("-->"), learned);
    assert.match(s.run(["superagent"]).out, /is up to date\./, "znaczniki całe przy kolejnym odświeżeniu");
    // Człowiek zapisał plik między odczytem a podmianą: jego tekst zostaje, bez pliku tymczasowego obok.
    writeFileSync(s.superagent, text.replace(helper.LEARNED_START, `${helper.LEARNED_START}\nstale`));
    const msg = helper.syncSuperagent(s.superagent, s.vault, "2026-11-30", {
      beforeRename: () => writeFileSync(s.superagent, "# Mine\n\nWritten just now, a little longer.\n"),
    });
    assert.match(msg, /as it is: the file changed while writing, try again\./);
    assert.equal(readFileSync(s.superagent, "utf8"), "# Mine\n\nWritten just now, a little longer.\n");
    assert.deepEqual(readdirSync(dirname(s.superagent)).filter((f) => f.endsWith(".tmp")), []);
  } finally { s.done(); }
});

test("notes-skill: plik superagenta jako dowiązanie, binarny albo z zepsutymi znacznikami zostaje nietknięty; notatka i tak zapisana", (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT");
  const s = setup();
  try {
    mkdirSync(join(s.dir, "modularOS-guide"));
    const outside = join(s.dir, "outside.md");
    writeFileSync(outside, "# not yours\n");
    symlinkSync(outside, s.superagent);
    const w = s.run(["write"], JSON.stringify(topic));
    assert.equal(w.code, 0, w.err);
    assert.match(w.out, /Wrote topics\/harbor-api\.md/);
    assert.match(w.out, /Left What your superagent knows .* as it is: it is a link or not a plain file\./);
    assert.equal(readFileSync(outside, "utf8"), "# not yours\n");
    rmSync(s.superagent);
    const broken = "# Mine\n\n<!-- modularos:learned:end -->\nx\n<!-- modularos:learned:start -->\n";
    writeFileSync(s.superagent, broken);
    assert.match(s.run(["superagent"]).out, /learned markers are broken/);
    assert.equal(readFileSync(s.superagent, "utf8"), broken);
    writeFileSync(s.superagent, Buffer.from([0x23, 0x00, 0x0a]));
    assert.match(s.run(["superagent"]).out, /it is not plain text/);
    // Bez znaczników: część nauki dopisana na końcu, reszta zostaje.
    writeFileSync(s.superagent, "# My file\n\nOnly my words.\n");
    s.run(["superagent"]);
    const t2 = readFileSync(s.superagent, "utf8");
    assert.ok(t2.startsWith("# My file\n\nOnly my words.\n\n## Learned from your notes\n\n<!-- modularos:learned:start -->"), t2);
  } finally { s.done(); }
});
