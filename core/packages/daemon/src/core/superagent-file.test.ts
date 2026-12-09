/** Plik „What your superagent knows”: odczyt dla superagenta (brak, pusty szablon, notatki, pominięcie dowiązania,
 *  pliku binarnego i za dużego), maskowanie tym samym czyścicielem co prompty, limit na granicy linii oraz zgodność
 *  szablonu i znaczników z aplikacją i pomocnikiem notatek. Wszystko w katalogu tymczasowym. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { FILE_MAX_BYTES, LEARNED_END, LEARNED_START, SEND_MAX_BYTES, TEMPLATE_INSTRUCTION, cutAtLine, hasNotes, readSuperagentFile, superagentFilePath } from "./superagent-file";
import { maskAll } from "./pii-mask";

const TMP = existsSync("/private/tmp") ? "/private/tmp" : "/tmp";
const ROOT = process.env.MC_DAEMON_ROOT;
const REPO = ROOT ? resolve(ROOT, "../../..") : "";

function home() {
  const h = realpathSync(mkdtempSync(join(TMP, "mo-superagent-file-")));
  mkdirSync(join(h, "modularOS-guide"));
  return { h, file: superagentFilePath(h), done: () => rmSync(h, { recursive: true, force: true }) };
}

/** Szablon w tej samej postaci co w aplikacji i w `notes.mjs` (test zgodności niżej czyta oba źródła). */
const TEMPLATE = `# What your superagent knows\n\n${TEMPLATE_INSTRUCTION}\n\n## About me\n\n## How I work\n\n## My projects\n\n## Rules for prompts\n\n## Learned from your notes\n\n<!-- modularOS writes the lines between the two markers below after you approve a note; write your own text above them. -->\n${LEARNED_START}\n${LEARNED_END}\n`;

test("superagent-file: brak pliku i pusty szablon nie niosą treści", async () => {
  const t = home();
  try {
    assert.equal(superagentFilePath(t.h), join(t.h, "modularOS-guide", "superagent.md"));
    assert.deepEqual(await readSuperagentFile(t.file), { state: "missing" });
    assert.deepEqual(await readSuperagentFile(join(t.h, "nope", "superagent.md")), { state: "missing" });
    writeFileSync(t.file, TEMPLATE);
    assert.equal(hasNotes(TEMPLATE), false);
    assert.deepEqual(await readSuperagentFile(t.file), { state: "empty" });
  } finally { t.done(); }
});

test("superagent-file: notatki człowieka i część nauki idą bez komentarzy, sekrety i dane osobowe zamaskowane", async () => {
  const t = home();
  try {
    const key = "sk-ant-" + "api03-" + "abcdefghijklmnopqrstuvwx";
    const text = TEMPLATE.replace("## About me\n", "## About me\n\nI am Nora, I build a small shop. Mail: nora@example.com.\n")
      .replace(`${LEARNED_START}\n`, `${LEARNED_START}\nUpdated from your notes on 2026-11-30.\n\n- Rule: tests first. Token ${key}\n`);
    writeFileSync(t.file, text);
    const r = await readSuperagentFile(t.file);
    assert.equal(r.state, "notes");
    assert.match(r.text!, /I am Nora, I build a small shop\./);
    assert.match(r.text!, /- Rule: tests first\./);
    assert.doesNotMatch(r.text!, /<!--/, "komentarze i znaczniki nie idą do modelu");
    assert.ok(!r.text!.includes(key) && !r.text!.includes("nora@example.com"), r.text);
    assert.equal(r.text, maskAll(r.text!), "ten sam czyściciel co prompty");
  } finally { t.done(); }
});

test("superagent-file: limit 8 KB przycięty na granicy linii", async () => {
  const t = home();
  try {
    const lines = Array.from({ length: 400 }, (_, i) => `- line ${String(i).padStart(3, "0")} about how I work with agents`);
    writeFileSync(t.file, `# What your superagent knows\n\n${lines.join("\n")}\n`);
    const r = await readSuperagentFile(t.file);
    assert.equal(r.state, "notes");
    assert.equal(r.cut, true);
    assert.ok(Buffer.byteLength(r.text!) <= SEND_MAX_BYTES);
    assert.match(r.text!.split("\n").at(-1)!, /^- line \d{3} about how I work with agents$/, "ostatnia linia cała");
    assert.equal(cutAtLine("x".repeat(20), 8).text, "x".repeat(8));
    assert.deepEqual(cutAtLine("ab\ncd", 100), { text: "ab\ncd", cut: false });
  } finally { t.done(); }
});

test("superagent-file: dowiązanie (plik albo katalog), plik binarny, zły UTF-8 i za duży plik są pomijane", async () => {
  const t = home();
  try {
    const outside = join(t.h, "outside.md");
    writeFileSync(outside, "# Secret plans\n\nSomething private outside the folder.\n");
    symlinkSync(outside, t.file);
    assert.deepEqual(await readSuperagentFile(t.file), { state: "skipped" });
    rmSync(t.file);
    writeFileSync(t.file, Buffer.from([0x23, 0x20, 0x61, 0x00, 0x62, 0x0a]));
    assert.deepEqual(await readSuperagentFile(t.file), { state: "skipped" });
    writeFileSync(t.file, Buffer.from([0x61, 0x62, 0xff, 0xfe, 0x0a]));
    assert.deepEqual(await readSuperagentFile(t.file), { state: "skipped" });
    writeFileSync(t.file, "a".repeat(FILE_MAX_BYTES + 1));
    assert.deepEqual(await readSuperagentFile(t.file), { state: "skipped" });
    rmSync(t.file);
    mkdirSync(t.file);
    assert.deepEqual(await readSuperagentFile(t.file), { state: "skipped" }, "katalog zamiast pliku");
    // Katalog przewodnika jako dowiązanie poza dom: pominięty, nawet gdy plik w nim istnieje.
    const h2 = realpathSync(mkdtempSync(join(TMP, "mo-superagent-link-")));
    try {
      const real = join(t.h, "elsewhere");
      mkdirSync(real);
      writeFileSync(join(real, "superagent.md"), "# What your superagent knows\n\nNotes.\n");
      symlinkSync(real, join(h2, "modularOS-guide"));
      assert.deepEqual(await readSuperagentFile(superagentFilePath(h2)), { state: "skipped" });
    } finally { rmSync(h2, { recursive: true, force: true }); }
  } finally { t.done(); }
});

test("superagent-file: szablon i znaczniki takie same w aplikacji, pomocniku notatek i usłudze", async (t) => {
  if (!ROOT) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const swift = readFileSync(join(REPO, "apps/macos/Sources/MOCore/Hub/AgentGuideSkill.swift"), "utf8");
  const mjs = readFileSync(join(REPO, "apps/macos/Resources/Skills/modularos-notes/scripts/notes.mjs"), "utf8");
  for (const [name, src] of [["swift", swift], ["notes.mjs", mjs]] as const) {
    assert.ok(src.includes(LEARNED_START) && src.includes(LEARNED_END), `${name}: znaczniki`);
    assert.ok(src.includes(TEMPLATE_INSTRUCTION), `${name}: zdanie instrukcji`);
  }
  const notes = await import(join(REPO, "apps/macos/Resources/Skills/modularos-notes/scripts/notes.mjs"));
  assert.equal(notes.SUPERAGENT_TEMPLATE, TEMPLATE, "szablon pomocnika = szablon testu");
  // Szablon aplikacji: linie literału Swift (wcięcie dwóch spacji zdjęte przez zamykające `"""`).
  const m = /static let template = """\n([\s\S]*?)\n  """/.exec(swift);
  assert.ok(m, "szablon w AgentGuideSkill.swift");
  assert.equal(m![1].split("\n").map((l) => l.replace(/^  /, "")).join("\n") + "\n", TEMPLATE, "szablon aplikacji = szablon pomocnika");
});
