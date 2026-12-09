/** Historia wysyłek Glauki przy dużym pliku miesiąca: czytany jest ogon pliku, więc najnowsze wysyłki
 *  nie znikają, gdy plik przekroczy próg odczytu. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { GlaukaSent, sentFileName } from "./glauka-sent";

const line = (at: number, text: string) => JSON.stringify({ at, to: "Docs", toId: "a1", origin: "talk", outcome: "sent", edits: 0, text }) + "\n";

test("a month file over the read limit still lists its newest sends", async () => {
  const dir = mkdtempSync(join(tmpdir(), "glauka-sent-tail-"));
  try {
    const s = new GlaukaSent({ dir, tz: "UTC" });
    const base = Date.UTC(2026, 10, 1, 8, 0, 0);
    await s.append({ at: base, to: "Docs", toId: "a1", origin: "talk", outcome: "sent", edits: 0, text: "first" });
    const file = join(dir, sentFileName(base, "UTC"));
    const text = "Please refactor the module and keep tests green. ".repeat(80).slice(0, 3990);
    let body = "";
    for (let i = 1; i <= 1100; i++) body += line(base + i * 60_000, text);
    appendFileSync(file, body);
    await s.append({ at: base + 1101 * 60_000, to: "Docs", toId: "a1", origin: "talk", outcome: "sent", edits: 0, text: "newest" });
    assert.ok(statSync(file).size > 4 * 1024 * 1024, "file is over the read limit");
    const list = await s.list(10);
    assert.equal(list.length, 10);
    assert.equal(list[0]!.text, "newest");
    assert.ok(list.every((e, i) => i === 0 || e.at < list[i - 1]!.at), "newest first");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a cut first line in the tail is skipped, not misread", async () => {
  const dir = mkdtempSync(join(tmpdir(), "glauka-sent-tail-"));
  try {
    const s = new GlaukaSent({ dir, tz: "UTC" });
    const base = Date.UTC(2026, 9, 1, 8, 0, 0);
    const file = join(dir, sentFileName(base, "UTC"));
    // Jedna bardzo długa linia (ponad próg), potem krótkie: ogon zaczyna się w środku długiej linii.
    writeFileSync(file, line(base, "x".repeat(5 * 1024 * 1024)) + line(base + 1, "a") + line(base + 2, "b"), { mode: 0o600 });
    const list = await s.list(100);
    assert.deepEqual(list.map((e) => e.text), ["b", "a"]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a tail that starts exactly at a line start keeps that whole line", async () => {
  const dir = mkdtempSync(join(tmpdir(), "glauka-sent-tail-"));
  try {
    const s = new GlaukaSent({ dir, tz: "UTC" });
    const base = Date.UTC(2026, 8, 1, 8, 0, 0);
    const file = join(dir, sentFileName(base, "UTC"));
    const max = 4 * 1024 * 1024;
    // Ogon (ostatnie 4 MiB) zaczyna się dokładnie od linii „edge”: przed nią jest pełna linia „before”.
    const edge = line(base + 1, "edge");
    const filler = (at: number, len: number) => { const empty = line(at, ""); return line(at, "y".repeat(len - Buffer.byteLength(empty))); };
    let tail = edge;
    let at = base + 2;
    // Duże linie: wszystkie mieszczą się na liście (najwyżej 100 pozycji).
    while (max - Buffer.byteLength(tail) > 200_000) tail += filler(at++, 100_000);
    tail += filler(at, max - Buffer.byteLength(tail));
    assert.equal(Buffer.byteLength(tail), max);
    writeFileSync(file, line(base, "before") + tail, { mode: 0o600 });
    const list = await s.list(100);
    assert.equal(list.at(-1)?.text, "edge", "the first whole line of the tail is listed");
    assert.ok(!list.some((e) => e.text === "before"), "nothing before the tail");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
