/** Agent Gallery 1B: kontekst doradcy ze ścieżek — korzenie, odmowy, dowiązania, binaria, rozmiary, katalogi, limity,
 *  maskowanie sekretów i danych osobowych, ścieżki niepotwierdzone. Zmyślony katalog domowy w tmp. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CONTEXT_DIR_FILES, CONTEXT_FILE_CHARS, CONTEXT_TOTAL_CHARS, previewContext, resolveContext } from "./glauka-advisor-context";

function sandbox() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "mo-galeria-ctx-")));
  const home = join(root, "home");
  const outside = join(root, "outside");
  for (const d of [home, outside, join(home, ".ssh"), join(home, "proj"), join(home, "proj", "docs"), join(home, "proj", "docs", "deep", "deeper"), join(home, "proj", "node_modules")]) mkdirSync(d, { recursive: true });
  writeFileSync(join(home, ".ssh", "id_ed25519"), "PRIVATE");
  writeFileSync(join(outside, "secret-plan.md"), "outside text");
  writeFileSync(join(outside, "plain.md"), "outside plain");
  writeFileSync(join(home, "proj", "README.md"), "Readme. Key s" + "k-ant-api03-abcdefghijklmnopqrstuvwxyz, mail tadeusz@example.com, phone 601 234 567.");
  writeFileSync(join(home, "proj", ".env"), "TOKEN=x");
  writeFileSync(join(home, "proj", "app.env.local"), "x");
  writeFileSync(join(home, "proj", "logo.png"), Buffer.from([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 1]));
  writeFileSync(join(home, "proj", "big.txt"), "x".repeat(300 * 1024));
  writeFileSync(join(home, "proj", "docs", "a.md"), "doc a");
  writeFileSync(join(home, "proj", "docs", ".hidden.md"), "hidden");
  writeFileSync(join(home, "proj", "docs", "deep", "b.md"), "doc b");
  writeFileSync(join(home, "proj", "docs", "deep", "deeper", "c.md"), "too deep");
  writeFileSync(join(home, "proj", "node_modules", "x.md"), "nm");
  symlinkSync(join(outside, "plain.md"), join(home, "link.md"));
  symlinkSync(outside, join(home, "linkdir"));
  symlinkSync(join(outside, "plain.md"), join(home, "proj", "docs", "inner-link.md"));
  return { root, home, outside, close: () => rmSync(root, { recursive: true, force: true }) };
}
const P = (path: string, confirmed = true) => ({ path, kind: "file" as const, confirmed });

test("odmowy: ~/.ssh, .env, spoza domu, dowiązanie, katalog-dowiązanie, binarny, za duży, brak, niepotwierdzona", async () => {
  const s = sandbox();
  try {
    const r = await resolveContext([P(join(s.home, ".ssh")), P(join(s.home, "proj", ".env")), P(join(s.outside, "plain.md")), P(join(s.home, "link.md")),
      P(join(s.home, "linkdir", "plain.md")), P(join(s.home, "proj", "logo.png")), P(join(s.home, "proj", "big.txt")), P(join(s.home, "nope.md")),
      P(join(s.home, "proj", "README.md"), false), P(join(s.home, ".modular-context", "x.md")), P("/Volumes/X/a.md")], { home: s.home });
    assert.deepEqual(r.report.files, []);
    assert.deepEqual(r.report.skipped.map((x) => x.why), ["denied", "denied", "outside-home", "symlink", "symlink", "not-text", "too-large", "missing", "unconfirmed", "denied", "outside-home"]);
    assert.equal(r.chunks.length, 0);
  } finally { s.close(); }
});

test("plik: maskowanie sekretów i danych osobowych przed modelem; raport bez treści", async () => {
  const s = sandbox();
  try {
    const r = await resolveContext([P(join(s.home, "proj", "README.md"))], { home: s.home });
    assert.equal(r.report.files.length, 1);
    const t = r.chunks[0]!.text;
    assert.doesNotMatch(t, /sk-ant-|tadeusz@example|601 234 567/);
    assert.match(t, /\[redacted:anthropic-key\]/); assert.match(t, /\[email\]/); assert.match(t, /\[phone\]/);
    assert.equal(r.chunks[0]!.rel, "~/proj/README.md");
    assert.doesNotMatch(JSON.stringify(r.report), /Readme/);
    const pv = await previewContext([P(join(s.home, "proj", "README.md"))], join(s.home, "proj", "README.md"), { home: s.home });
    assert.match(pv!, /\[email\]/);
    assert.equal(await previewContext([P(join(s.home, "proj", "README.md"))], join(s.home, ".ssh", "id_ed25519"), { home: s.home }), null);
  } finally { s.close(); }
});

test("katalog: głębokość 2, bez kropek, node_modules i dowiązań; od najnowszych; limit 40 plików", async () => {
  const s = sandbox();
  try {
    const r = await resolveContext([P(join(s.home, "proj", "docs"))], { home: s.home });
    assert.deepEqual(r.report.files.map((f) => f.path.slice(s.home.length)).sort(), ["/proj/docs/a.md", "/proj/docs/deep/b.md"]);
    assert.deepEqual(r.report.skipped, [{ path: join(s.home, "proj", "docs", "inner-link.md"), why: "symlink" }]);
    const many = join(s.home, "many"); mkdirSync(many);
    for (let i = 0; i < 45; i++) { const f = join(many, `f${String(i).padStart(2, "0")}.md`); writeFileSync(f, `n${i}`); utimesSync(f, 1_700_000_000 + i, 1_700_000_000 + i); }
    const m = await resolveContext([P(many)], { home: s.home });
    assert.equal(m.report.files.length, CONTEXT_DIR_FILES);
    assert.equal(m.report.files[0]!.path, join(many, "f44.md"), "najnowszy pierwszy");
    assert.equal(m.report.skipped.filter((x) => x.why === "limit").length, 5);
  } finally { s.close(); }
});

test("limity znaków: 6000 z pliku, 24000 razem (obcięcie z informacją, reszta `limit`)", async () => {
  const s = sandbox();
  try {
    const d = join(s.home, "long"); mkdirSync(d);
    const paths = [];
    for (let i = 0; i < 6; i++) { const f = join(d, `l${i}.md`); writeFileSync(f, "word ".repeat(2000)); paths.push(P(f)); }
    const r = await resolveContext(paths, { home: s.home });
    assert.equal(r.report.chars, CONTEXT_TOTAL_CHARS);
    assert.deepEqual(r.report.files.map((f) => [f.chars, f.clipped]), [[CONTEXT_FILE_CHARS, true], [CONTEXT_FILE_CHARS, true], [CONTEXT_FILE_CHARS, true], [CONTEXT_FILE_CHARS, true]]);
    assert.deepEqual(r.report.skipped.map((x) => x.why), ["limit", "limit"]);
  } finally { s.close(); }
});

test("folder autopilota poza domem (piaskownica): characters/ i vault/ dozwolone, reszta nie", async () => {
  const s = sandbox();
  try {
    const ap = join(s.root, "autopilot");
    mkdirSync(join(ap, "vault"), { recursive: true }); mkdirSync(join(ap, "log"), { recursive: true });
    writeFileSync(join(ap, "vault", "START.md"), "start"); writeFileSync(join(ap, "log", "sent.jsonl"), "x");
    const r = await resolveContext([P(join(ap, "vault", "START.md")), P(join(ap, "log", "sent.jsonl"))], { home: s.home, autopilotDir: ap });
    assert.equal(r.report.files.length, 1);
    assert.deepEqual(r.report.skipped.map((x) => x.why), ["outside-home"]);
  } finally { s.close(); }
});
