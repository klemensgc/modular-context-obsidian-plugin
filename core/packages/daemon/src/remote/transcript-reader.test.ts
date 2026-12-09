/** Telefon, krok 1 (kontrakt §3.1, §3.8, §9): czytanie pliku sesji od końca na ZMYŚLONYCH plikach w piaskownicy
 *  `/private/tmp/mo-telefon-*` — kursor, `partial`, linia > 8 MiB, plik rosnący, zmiana `ino`, dowiązania poza katalog,
 *  budżet 32 MiB / 800 ms, pamięć szczytowa, przerwanie sygnałem, wielki plik (domyślnie 200 MB, usuwany po teście). */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, mkdirSync, mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { readPage } from "./transcript";
import { CursorStale, LINE_MAX_BYTES, newBudget, TranscriptFile, TranscriptUnavailable } from "./transcript-reader";
import { giant, long, sessionPath, small, writeSession } from "./testing/session-fixtures";

const SID = "aaaaaaaa-1111-4222-8333-444444444444";
const CWD = "/Users/test/project-x";

function sandbox(t: { after(fn: () => unknown): void }): { root: string; projects: string } {
  const root = mkdtempSync("/private/tmp/mo-telefon-reader-");
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const projects = join(root, "home", ".claude", "projects");
  mkdirSync(projects, { recursive: true });
  return { root, projects };
}

test("reader: ścieżka — zła nazwa, zły sid, przejście katalogów, dowiązanie poza katalog i do pliku = no-file", async (t) => {
  const { root, projects } = sandbox(t);
  const p = writeSession(projects, CWD, SID, small());
  const f = await TranscriptFile.open(projects, p, SID);
  assert.ok(f.size > 0);
  await f.close();
  const outside = join(root, "outside.jsonl");
  writeFileSync(outside, small());
  const evilSid = "bbbbbbbb-1111-4222-8333-444444444444";
  const linkDir = join(projects, "-link");
  mkdirSync(linkDir);
  symlinkSync(outside, join(linkDir, `${evilSid}.jsonl`));
  const dirLink = join(projects, "-dirlink");
  symlinkSync(root, dirLink);
  const cases: [string | null, string][] = [
    [null, SID],
    [p, "../etc"],
    [p, "bbbbbbbb-1111-4222-8333-444444444444"], // nazwa pliku ≠ <sid>.jsonl
    [join(projects, "..", "..", "..", "outside.jsonl"), "outside"],
    [join(linkDir, `${evilSid}.jsonl`), evilSid], // dowiązanie wskazuje poza katalog sesji
    [join(dirLink, "outside.jsonl"), "outside"],
    [join(projects, "nope", `${SID}.jsonl`), SID],
    [join(projects, "-Users-tester-project-x"), "-Users-tester-project-x"], // katalog, nie plik
  ];
  for (const [path, sid] of cases) {
    await assert.rejects(TranscriptFile.open(projects, path, sid), (e: unknown) => e instanceof TranscriptUnavailable && e.reason === "no-file" && !String(e.message).includes("/"));
  }
  // Dowiązanie do pliku wewnątrz katalogu też jest odrzucane (O_NOFOLLOW po realpath nie dotyczy, ale nazwa realpath ≠ sid).
  const inner = join(linkDir, "cccccccc-1111-4222-8333-444444444444.jsonl");
  symlinkSync(p, inner);
  await assert.rejects(TranscriptFile.open(projects, inner, "cccccccc-1111-4222-8333-444444444444"), TranscriptUnavailable);
});

test("reader: od końca po 20 wiadomości, kursory before/after, cursor-stale, zła składnia = null", async (t) => {
  const { projects } = sandbox(t);
  const p = writeSession(projects, CWD, SID, long());
  const f = await TranscriptFile.open(projects, p, SID);
  t.after(() => f.close());
  const seen: string[] = [];
  let page = await readPage(f, { limit: 20, budget: newBudget() });
  const msgs = (items: { t: string }[]) => items.filter((i) => i.t === "user" || i.t === "agent").length;
  assert.equal(msgs(page.items), 20);
  assert.equal(page.last, f.size);
  let pages = 1;
  seen.push(...page.items.map((i) => i.id));
  while (page.more) {
    page = await readPage(f, { before: page.first, limit: 20, budget: newBudget() });
    assert.ok(msgs(page.items) <= 20);
    seen.push(...page.items.map((i) => i.id));
    pages++;
  }
  assert.equal(pages, 20); // 400 wiadomości / 20
  assert.equal(new Set(seen).size, seen.length, "żaden element nie powtarza się między stronami");
  const all = seen.filter((id) => id).length;
  assert.ok(all >= 400);
  // Kursor: zły klucz, offset nie na granicy linii, poza plikiem → stale; zła składnia → null.
  await assert.rejects(f.offsetOf("c1.00000000.0"), CursorStale);
  await assert.rejects(f.offsetOf(f.cursor(5)), CursorStale);
  await assert.rejects(f.offsetOf(f.cursor(f.size + 1)), CursorStale);
  assert.equal(await f.offsetOf("c2.abc.1"), null);
  assert.equal(await f.offsetOf("../../etc/passwd"), null);
  assert.equal(await f.offsetOf(f.cursor(0)), 0);
  // after = last przy niezmienionym pliku: pusto.
  const tail = await readPage(f, { after: f.size, limit: 20, budget: newBudget() });
  assert.equal(tail.items.length, 0);
});

test("reader: plik rosnący (niepełna ostatnia linia pominięta) i zmiana ino (stary kursor = stale)", async (t) => {
  const { projects } = sandbox(t);
  const p = writeSession(projects, CWD, SID, small());
  appendFileSync(p, '{"type":"user","message":{"content":"half');
  const f = await TranscriptFile.open(projects, p, SID);
  const page = await readPage(f, { limit: 20, budget: newBudget() });
  assert.ok(page.last < f.size);
  assert.equal(page.items.filter((i) => i.t === "user").length, 6);
  const cur = f.cursor(page.last);
  await f.close();
  // Zamiana pliku (nowy ino) — kursor ze starego pliku jest nieważny.
  const tmp = `${p}.new`;
  writeFileSync(tmp, small());
  renameSync(tmp, p);
  const g = await TranscriptFile.open(projects, p, SID);
  t.after(() => g.close());
  assert.notEqual(g.key, f.key);
  await assert.rejects(g.offsetOf(cur), CursorStale);
});

test("reader: linia > 8 MiB pomijana bez parsowania, liczona w hidden; reszta strony czytelna", async (t) => {
  const { projects } = sandbox(t);
  const big = JSON.stringify({ type: "user", message: { content: "z".repeat(LINE_MAX_BYTES + 1024) }, origin: { kind: "human" } });
  const p = writeSession(projects, CWD, SID, small() + big + "\n" + small());
  const f = await TranscriptFile.open(projects, p, SID);
  t.after(() => f.close());
  let page = await readPage(f, { limit: 20, budget: newBudget() });
  let hidden = page.hidden;
  while (page.more) { page = await readPage(f, { before: page.first, limit: 20, budget: newBudget() }); hidden += page.hidden; }
  assert.equal(hidden, 1);
  // W przód tak samo.
  const fw = await readPage(f, { after: 0, limit: 20, budget: newBudget() });
  assert.ok(fw.items.length > 0);
});

test("reader: budżet bajtów i czasu daje partial; przerwanie sygnałem kończy czytanie", async (t) => {
  const { projects } = sandbox(t);
  const p = join(projects, "-g", `${SID}.jsonl`);
  mkdirSync(join(projects, "-g"));
  await giant(p, 24 * 1024 * 1024);
  const f = await TranscriptFile.open(projects, p, SID);
  t.after(() => f.close());
  const small1 = await readPage(f, { limit: 20, budget: newBudget(undefined, 1024 * 1024, 800) });
  assert.equal(small1.partial, true);
  assert.equal(small1.more, true);
  const ac = new AbortController();
  ac.abort();
  const stopped = await readPage(f, { limit: 20, budget: newBudget(ac.signal) });
  assert.equal(stopped.items.length, 0);
  assert.equal(stopped.partial, true);
});

test("reader: wielki plik (≥ 200 MB) — ostatnia strona i strona ze środka w budżecie; pamięć ≤ 64 MB", async (t) => {
  const mb = Number(process.env.MO_TELEFON_GIANT_MB ?? 200);
  const { projects } = sandbox(t);
  const p = sessionPath(projects, CWD, SID);
  mkdirSync(join(p, ".."), { recursive: true });
  const g = await giant(p, mb * 1024 * 1024);
  const f = await TranscriptFile.open(projects, p, SID);
  t.after(() => f.close());
  (globalThis as { gc?: () => void }).gc?.();
  const mem0 = process.memoryUsage();
  const t0 = performance.now();
  const b1 = newBudget();
  const last = await readPage(f, { limit: 20, budget: b1 });
  const msLast = performance.now() - t0;
  const mem1 = process.memoryUsage();
  const mid = Math.floor(f.size / 2);
  // Strona ze środka: od końca do połowy idziemy kursorem (granica linii z przeglądu w przód).
  let start = 0;
  for await (const l of f.forward(0, newBudget(undefined, Number.MAX_SAFE_INTEGER, 60_000))) { if (l.start >= mid) { start = l.start; break; } }
  const t1 = performance.now();
  const b2 = newBudget();
  const middle = await readPage(f, { before: start, limit: 20, budget: b2 });
  const msMid = performance.now() - t1;
  const mem2 = process.memoryUsage();
  const grow = Math.max(mem1.rss - mem0.rss, mem2.rss - mem0.rss, 0) / 1024 / 1024;
  const heap = Math.max(mem1.heapUsed + mem1.arrayBuffers - mem0.heapUsed - mem0.arrayBuffers, mem2.heapUsed + mem2.arrayBuffers - mem0.heapUsed - mem0.arrayBuffers, 0) / 1024 / 1024;
  // Pomiar do dziennika (bez treści): rozmiar, czas, bajty, pamięć.
  console.log(`[giant] size=${(g.size / 1048576).toFixed(1)}MiB lines=${g.lines} last: ${msLast.toFixed(0)}ms read=${(b1.read / 1048576).toFixed(1)}MiB items=${last.items.length} partial=${last.partial}`
    + ` | middle: ${msMid.toFixed(0)}ms read=${(b2.read / 1048576).toFixed(1)}MiB items=${middle.items.length} partial=${middle.partial} | rss+${grow.toFixed(1)}MiB heap+buf+${heap.toFixed(1)}MiB`);
  assert.ok(g.size >= mb * 1024 * 1024);
  assert.ok(msLast <= 800 || last.partial, `ostatnia strona ${msLast} ms`);
  assert.ok(b1.read <= 32 * 1024 * 1024 + 256 * 1024);
  assert.ok(b2.read <= 32 * 1024 * 1024 + 256 * 1024);
  assert.ok(msMid <= 1000, `środek ${msMid} ms`);
  assert.ok(last.items.length > 0 && middle.items.length > 0);
  assert.ok(heap <= 64, `pamięć ${heap} MB`);
  assert.ok(Buffer.byteLength(JSON.stringify(last.items)) <= 48 * 1024);
});
