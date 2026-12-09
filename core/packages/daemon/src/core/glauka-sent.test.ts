/** GLAUKA-AUTOPILOT F2-CORE (§10 „Dziennik wysłanych”): log/sent-RRRR-MM.jsonl. Katalog w tmp (mo-glauka-sent-*), dane zmyślone. */
import test from "node:test";
import assert from "node:assert/strict";
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { GlaukaSent, sentFileName } from "./glauka-sent";

const T = Date.UTC(2030, 0, 15, 11, 30);

test("dopisuje wpisy (0700/0600), maskuje pełny tekst, czyta najnowsze najpierw z limitem", async () => {
  const dir = join(mkdtempSync(join(tmpdir(), "mo-glauka-sent-")), "log");
  const s = new GlaukaSent({ dir, tz: "Europe/Warsaw" });
  assert.deepEqual(await s.list(), [], "brak katalogu = pusta lista");
  assert.equal(await s.append({ at: T, to: "Invoices", toId: "p:0:3", origin: "talk", outcome: "sent", edits: 2, text: "Fix VAT. password=hunter2demo" }), true);
  await s.append({ at: T + 1000, to: "Docs", toId: "p:0:2", origin: "look", outcome: "refused", reason: "working", edits: 0, text: "Keep v1." });
  await s.append({ at: T - 40 * 86_400_000, to: "Deck", toId: null, origin: "talk", outcome: "sent", edits: 0, text: "Older month." });
  assert.equal(lstatSync(dir).mode & 0o777, 0o700);
  const file = join(dir, sentFileName(T, "Europe/Warsaw"));
  assert.equal(file.endsWith("sent-2030-01.jsonl"), true);
  assert.equal(lstatSync(file).mode & 0o777, 0o600);
  const raw = readFileSync(file, "utf8");
  assert.doesNotMatch(raw, /hunter2demo/);
  assert.equal(raw.trim().split("\n").length, 2);
  const all = await s.list();
  assert.deepEqual(all.map((e) => e.to), ["Docs", "Invoices", "Deck"]);
  assert.deepEqual(Object.keys(all[1]).sort(), ["at", "edits", "origin", "outcome", "text", "to", "toId"]);
  assert.equal(all[0].reason, "working");
  assert.match(all[1].text, /^Fix VAT\. password=\[redacted/);
  assert.deepEqual((await s.list(1)).map((e) => e.to), ["Docs"]);
});

test("dowiązanie w miejscu pliku miesiąca = odmowa zapisu; złe linie pomijane", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-sent-"));
  const dir = join(root, "log");
  mkdirSync(dir, { mode: 0o700 });
  writeFileSync(join(root, "elsewhere.txt"), "");
  symlinkSync(join(root, "elsewhere.txt"), join(dir, sentFileName(T, "Europe/Warsaw")));
  const s = new GlaukaSent({ dir, tz: "Europe/Warsaw" });
  assert.equal(await s.append({ at: T, to: "Invoices", toId: null, origin: "talk", outcome: "sent", edits: 0, text: "x" }), false);
  assert.equal(readFileSync(join(root, "elsewhere.txt"), "utf8"), "");
  writeFileSync(join(dir, "sent-2030-02.jsonl"), "not json\n" + JSON.stringify({ at: T + 1, to: "Docs", origin: "talk", outcome: "sent", edits: 0, text: "ok" }) + "\n{\"at\":1}\n");
  assert.deepEqual((await s.list()).map((e) => e.to), ["Docs"]);
});

test("F3: rotacja — miesiąc na plik 0600, przy nowym miesiącu zostaje 12 najnowszych; dowiązań i obcych plików nie rusza", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-sent-"));
  const dir = join(root, "log");
  mkdirSync(dir, { mode: 0o700 });
  for (let m = 1; m <= 12; m++) writeFileSync(join(dir, `sent-2029-${String(m).padStart(2, "0")}.jsonl`), "", { mode: 0o600 });
  writeFileSync(join(dir, "notes.txt"), "keep");
  writeFileSync(join(root, "target.jsonl"), "");
  symlinkSync(join(root, "target.jsonl"), join(dir, "sent-2028-12.jsonl"));
  const s = new GlaukaSent({ dir, tz: "Europe/Warsaw" });
  const jan = Date.UTC(2030, 0, 15, 11, 30), feb = Date.UTC(2030, 1, 3, 9, 0);
  assert.equal(await s.append({ at: jan, to: "Invoices", toId: null, origin: "talk", outcome: "sent", edits: 0, text: "January." }), true);
  assert.equal(await s.append({ at: jan + 1000, to: "Docs", toId: null, origin: "talk", outcome: "sent", edits: 0, text: "January again." }), true);
  assert.equal(await s.append({ at: feb, to: "Deck", toId: null, origin: "look", outcome: "refused", reason: "working", edits: 1, text: "February." }), true);
  const names = readdirSync(dir).filter((n) => /^sent-\d{4}-\d{2}\.jsonl$/.test(n)).sort();
  assert.equal(names.includes("sent-2030-01.jsonl") && names.includes("sent-2030-02.jsonl"), true);
  assert.equal(readFileSync(join(dir, "sent-2030-01.jsonl"), "utf8").trim().split("\n").length, 2, "jeden plik na miesiąc");
  assert.equal(readFileSync(join(dir, "sent-2030-02.jsonl"), "utf8").trim().split("\n").length, 1);
  for (const n of ["sent-2030-01.jsonl", "sent-2030-02.jsonl"]) assert.equal(lstatSync(join(dir, n)).mode & 0o777, 0o600, n);
  assert.deepEqual(names.filter((n) => n.startsWith("sent-2029") || n.startsWith("sent-2030")), [...Array.from({ length: 10 }, (_, i) => `sent-2029-${String(i + 3).padStart(2, "0")}.jsonl`), "sent-2030-01.jsonl", "sent-2030-02.jsonl"], "12 najnowszych");
  assert.equal(lstatSync(join(dir, "sent-2028-12.jsonl")).isSymbolicLink(), true, "dowiązania nie kasuje");
  assert.equal(readFileSync(join(dir, "notes.txt"), "utf8"), "keep");
  assert.deepEqual((await s.list()).map((e) => e.to), ["Deck", "Docs", "Invoices"]);
  assert.equal(await s.prune(), 0, "drugie przycięcie nic nie zmienia");
});
