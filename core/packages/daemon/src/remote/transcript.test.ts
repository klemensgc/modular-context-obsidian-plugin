/** Telefon, krok 1 (kontrakt §3.3–§3.7, §9): reguły wiadomości na zmyślonych rekordach, etykiety, grupowanie kroków,
 *  wynik narzędzia i pełna wiadomość, limity strony (200 losowych sesji), indeks `earlier`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { clipToolText, readItem, readPage, readToolResult, recordEvents, toolLabel, type Item } from "./transcript";
import { TranscriptIndex } from "./transcript-index";
import { newBudget, TranscriptFile } from "./transcript-reader";
import { CANARIES, hostile, INJECTED_MARKERS, long, random, rec, small, T0, writeSession } from "./testing/session-fixtures";

const SID = "aaaaaaaa-1111-4222-8333-444444444444";
const CWD = "/Users/test/project-x";

function projects(t: { after(fn: () => unknown): void }): string {
  const root = mkdtempSync("/private/tmp/mo-telefon-tr-");
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const p = join(root, ".claude", "projects");
  mkdirSync(p, { recursive: true });
  return p;
}

async function allPages(f: TranscriptFile): Promise<{ items: Item[]; hidden: number }> {
  const out: Item[] = [];
  let hidden = 0;
  let page = await readPage(f, { limit: 20, budget: newBudget() });
  for (;;) {
    out.unshift(...page.items);
    hidden += page.hidden;
    if (!page.more) break;
    page = await readPage(f, { before: page.first, limit: 20, budget: newBudget() });
  }
  return { items: out, hidden };
}

test("transcript: reguły §3.4 — origin ludzki i nie, brak origin, meta, podagent, kompakcja, obraz, polecenie, przerwanie, błąd API", () => {
  const at = T0;
  assert.deepEqual(recordEvents(rec.user("hi", at)), [{ t: "user", text: "hi", images: 0 }]);
  assert.deepEqual(recordEvents(rec.user("x", at, { origin: { kind: "peer" } })), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents(rec.user("x", at, { origin: { kind: "auto-continuation" } })), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents(rec.user("x", at, { origin: { kind: "something-new" } })), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents(rec.user("old prompt", at, {})), [{ t: "user", text: "old prompt", images: 0 }]);
  for (const p of ["<system-reminder>a</system-reminder>", "<local-command-stdout>x", "<command-message>x", "<bash-input>ls", "Caveat: x", "Base directory for this skill: /x"]) {
    assert.deepEqual(recordEvents(rec.user(p, at, {})), [{ t: "hidden" }], p);
  }
  assert.deepEqual(recordEvents(rec.user("m", at, { isMeta: true })), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents(rec.user("m", at, { isCompactSummary: true })), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents({ ...rec.user("s", at), isSidechain: true }), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents(rec.compact(at)), [{ t: "note", kind: "compacted", text: "Earlier conversation was compacted here." }]);
  assert.deepEqual(recordEvents(rec.user([rec.text("see [Image #1] and [Image #2]"), { type: "image", source: {} }], at)), [{ t: "user", text: "see  and", images: 2 }]);
  assert.deepEqual(recordEvents(rec.user("<command-name>/review</command-name>\n<command-args>fast</command-args>", at)), [{ t: "note", kind: "command", text: "/review fast" }]);
  assert.deepEqual(recordEvents(rec.user("[Request interrupted by user for tool use]", at)), [{ t: "note", kind: "interrupted", text: "You stopped the turn." }]);
  assert.deepEqual(recordEvents(rec.user("before <system-reminder>secret plan</system-reminder> after", at)), [{ t: "user", text: "before  after", images: 0 }]);
  assert.deepEqual(recordEvents(rec.assistant("m1", [rec.text("e1\ne2")], at, { isApiErrorMessage: true })), [{ t: "note", kind: "api-error", text: "e1" }]);
  assert.deepEqual(recordEvents(rec.assistant("m1", [rec.thinking("hmm"), rec.text("ok")], at)), [{ t: "agent", mid: "m1", text: "ok" }]);
  assert.deepEqual(recordEvents(rec.assistant("m1", [rec.text("No response requested.")], at)), []);
  assert.deepEqual(recordEvents({ type: "assistant", message: { id: "s", model: "<synthetic>", content: [rec.text("x")] } }), []);
  assert.deepEqual(recordEvents(rec.queued("typed while busy", at)), [{ t: "user", text: "typed while busy", images: 0 }]);
  assert.deepEqual(recordEvents(rec.queued("notification", at, false)), [{ t: "hidden" }]);
  assert.deepEqual(recordEvents({ type: "attachment", attachment: { type: "file" } }), []);
  for (const ty of ["file-history-snapshot", "summary", "mode", "ai-title"]) assert.deepEqual(recordEvents({ type: ty, message: { content: "x" } }), []);
  assert.deepEqual(recordEvents(rec.result("toolu_1", "out", at, true)), [{ t: "result", tid: "toolu_1", error: true }]);
  assert.deepEqual(recordEvents(rec.result("../bad id", "out", at)), []);
});

test("transcript: etykiety kroków po angielsku, ≤ 90 znaków, ścieżki skrócone, sekrety zamaskowane", () => {
  assert.equal(toolLabel("Bash", { command: "npm test", description: "Run the tests" }), "$ Run the tests");
  assert.equal(toolLabel("Bash", { command: "ls -la\nsecond" }), "$ ls -la");
  assert.equal(toolLabel("Read", { file_path: "/Users/other/project/src/a.ts" }), "Read a.ts");
  assert.equal(toolLabel("Edit", { file_path: "/x/y/b.ts" }), "Edit b.ts");
  assert.equal(toolLabel("Grep", { pattern: "foo" }), "Grep foo");
  assert.equal(toolLabel("WebFetch", { url: "https://example.test/a/b?q=1" }), "Fetch example.test/a/b");
  assert.equal(toolLabel("WebSearch", { query: "weather" }), "Search weather");
  assert.equal(toolLabel("Agent", { description: "Scout files" }), "Agent Scout files");
  assert.equal(toolLabel("Skill", { skill: "brief" }), "/brief");
  assert.equal(toolLabel("AskUserQuestion", {}), "Question for you");
  assert.equal(toolLabel("mcp__notes__read_page", {}), "notes · read_page");
  assert.ok([...toolLabel("Bash", { command: "x".repeat(500) })].length <= 90);
  const l = toolLabel("Bash", { command: "curl -H 'Authorization: Bea" + "rer abcdefghijklmnopqrstuvwxyz012345'" });
  assert.ok(l.includes("[redacted:bearer]") && !l.includes("abcdefghijklmnop"), l);
});

test("transcript: small — 12 wiadomości, kroki z ref i stanem, łączenie tekstu tej samej odpowiedzi, znaczniki czasu z pliku", async (t) => {
  const pr = projects(t);
  const f = await TranscriptFile.open(pr, writeSession(pr, CWD, SID, small()), SID);
  t.after(() => f.close());
  const page = await readPage(f, { limit: 20, budget: newBudget() });
  assert.equal(page.items.filter((i) => i.t === "user").length, 6);
  assert.equal(page.items.filter((i) => i.t === "agent").length, 6);
  assert.equal(page.more, false);
  assert.equal(page.first, 0);
  const tools = page.items.filter((i): i is Extract<Item, { t: "tools" }> => i.t === "tools");
  assert.equal(tools.length, 6);
  assert.ok(tools.every((x) => x.steps.every((s) => s.state === "ok" && /^\d+:toolu_/.test(s.ref ?? ""))));
  assert.equal(page.items[0].at, T0);
  // Wynik kroku po ref.
  const ref = tools[0].steps[0].ref!;
  const [off, tid] = ref.split(":");
  const r = await readToolResult(f, Number(off), tid);
  assert.equal(r?.tool, "Bash");
  assert.equal(r?.output.text, "ok part 0\nall green");
  assert.equal(r?.output.lines, 2);
  assert.equal(await readToolResult(f, Number(off), "toolu_other"), null);
  assert.equal(await readToolResult(f, Number(off) + 1, tid), null); // nie granica linii
  assert.equal(await readToolResult(f, 0, tid), null); // linia bez wyniku
  // Pełna wiadomość.
  const u = page.items.find((i) => i.t === "user")!;
  const it = await readItem(f, Number(u.id.slice(1)), 0);
  assert.equal(it?.text, "Prompt number 0: please check the build");
  assert.equal(await readItem(f, Number(u.id.slice(1)), 3), null);
  // Łączenie po message.id: tekst rozłożony na dwie linie tej samej odpowiedzi = jeden element.
  const pr2 = projects(t);
  const split = [rec.user("q", T0), rec.assistant("m9", [rec.text("part one")], T0 + 1), rec.assistant("m9", [rec.text("part two")], T0 + 2)]
    .map((x) => JSON.stringify(x)).join("\n") + "\n";
  const g = await TranscriptFile.open(pr2, writeSession(pr2, CWD, SID, split), SID);
  t.after(() => g.close());
  const p2 = await readPage(g, { limit: 20, budget: newBudget() });
  assert.deepEqual(p2.items.map((i) => i.t), ["user", "agent"]);
  assert.equal((p2.items[1] as { text: string }).text, "part one\n\npart two");
  const full = await readItem(g, Number(p2.items[1].id.slice(1)), 0);
  assert.equal(full?.text, "part one\n\npart two");
});

test("transcript: hostile — 0 sekretów, 0 wstrzyknięć, 0 myślenia; notatki i licznik obrazów; hidden liczy pominięte", async (t) => {
  const pr = projects(t);
  const h = hostile();
  const f = await TranscriptFile.open(pr, writeSession(pr, CWD, SID, h.text), SID);
  t.after(() => f.close());
  const { items, hidden } = await allPages(f);
  const dump: string[] = [JSON.stringify(items)];
  for (const i of items) {
    if (i.t === "user" || i.t === "agent") dump.push(JSON.stringify(await readItem(f, Number(i.id.slice(1).split(".")[0]), Number(i.id.split(".")[1] ?? 0))));
    if (i.t === "tools") for (const s of i.steps) if (s.ref) { const [o, tid] = s.ref.split(":"); dump.push(JSON.stringify(await readToolResult(f, Number(o), tid))); }
  }
  const all = dump.join("\n");
  for (const s of h.secrets) assert.ok(!all.includes(s), "sekret wyciekł");
  for (const m of INJECTED_MARKERS) assert.ok(!all.includes(m), `wstrzyknięcie ${m}`);
  assert.ok(all.includes(CANARIES[0]) && all.includes(CANARIES[1]) && all.includes(CANARIES[2]));
  assert.ok(all.includes("[redacted:"));
  const kinds = items.filter((i) => i.t === "note").map((i) => (i as { kind: string }).kind);
  assert.deepEqual(kinds.sort(), ["api-error", "command", "compacted", "interrupted"]);
  const img = items.find((i) => i.t === "user" && i.images);
  assert.equal((img as { images: number }).images, 1);
  assert.ok(items.some((i) => i.t === "user" && i.text === "Old CLI prompt without origin"));
  assert.equal(items.filter((i) => i.t === "user" && i.text.startsWith("queued")).length, 6);
  // 1 linia 9 MiB + podagent + meta + 2 powiadomienia + Caveat = 6.
  assert.equal(hidden, 6);
  const errStep = items.flatMap((i) => (i.t === "tools" ? i.steps : [])).filter((s) => s.state === "error");
  assert.equal(errStep.length, 1);
});

test("transcript: 200 losowych sesji — każda strona ≤ 48 KB, ≤ 20 wiadomości, ≤ 120 kroków, ≤ 30 w elemencie, tekst ≤ 6000", async (t) => {
  const pr = projects(t);
  let pages = 0;
  for (let seed = 1; seed <= 200; seed++) {
    const sid = `rrrrrrrr-${String(seed).padStart(4, "0")}-4222-8333-444444444444`;
    const f = await TranscriptFile.open(pr, writeSession(pr, CWD, sid, random(seed)), sid);
    try {
      let page = await readPage(f, { limit: 20, budget: newBudget() });
      for (let guard = 0; guard < 500; guard++) {
        pages++;
        const body = JSON.stringify({ session: { id: `c:${sid}`, name: "Agent", provider: "claude", ended: false, endedAt: null }, items: page.items,
          first: f.cursor(page.first), last: f.cursor(page.last), more: page.more, earlier: 999999, hidden: page.hidden });
        assert.ok(Buffer.byteLength(body) <= 48 * 1024, `seed ${seed}: ${Buffer.byteLength(body)} B`);
        assert.ok(page.items.filter((i) => i.t === "user" || i.t === "agent").length <= 20);
        const steps = page.items.flatMap((i) => (i.t === "tools" ? i.steps : []));
        assert.ok(steps.length <= 120);
        for (const i of page.items) {
          if (i.t === "tools") assert.ok(i.n <= 30 && i.n === i.steps.length);
          if (i.t === "user" || i.t === "agent") assert.ok([...i.text].length <= 6000);
        }
        if (!page.more) break;
        assert.ok(page.first < f.size);
        page = await readPage(f, { before: page.first, limit: 20, budget: newBudget() });
      }
    } finally { await f.close(); }
  }
  assert.ok(pages >= 200);
});

test("transcript: wynik narzędzia — 12 KB z początku i 4 KB z końca całymi liniami, sekret na granicy cięcia zamaskowany", () => {
  const lines = Array.from({ length: 4000 }, (_, i) => `line ${i} ` + "x".repeat(20));
  lines[480] = `KEY ${"sk-ant-api03-" + "Q".repeat(60)}`;
  const raw = lines.join("\n");
  const c = clipToolText(raw);
  assert.ok(Buffer.byteLength(c.text) <= 16 * 1024);
  assert.equal(c.lines, 4000);
  assert.ok(c.text.includes("\n…\n"));
  assert.ok(c.text.startsWith("line 0 "));
  assert.ok(c.text.endsWith("line 3999 " + "x".repeat(20)));
  assert.ok(!c.text.includes("QQQQQQQQ"));
  const one = clipToolText("z".repeat(100_000));
  assert.ok(Buffer.byteLength(one.text) <= 16 * 1024);
});

test("transcript: indeks — earlier liczy wiadomości przed first; reset przy zmianie pliku; limit plików i czyszczenie", async (t) => {
  const pr = projects(t);
  const f = await TranscriptFile.open(pr, writeSession(pr, CWD, SID, long()), SID);
  t.after(() => f.close());
  const idx = new TranscriptIndex();
  const page = await readPage(f, { limit: 20, budget: newBudget() });
  assert.equal(await idx.earlier(SID, f, page.first), 380);
  const p2 = await readPage(f, { before: page.first, limit: 20, budget: newBudget() });
  assert.equal(await idx.earlier(SID, f, p2.first), 360);
  for (let i = 0; i < 6; i++) await idx.earlier(`slot${i}`, f, 0);
  assert.ok(idx.size <= 4);
  idx.clear();
  assert.equal(idx.size, 0);
});

test("toolLabel: wpis netrc w poleceniu Bash maskowany przed doklejeniem `$ ` (reguła zakotwiczona na początku wiersza)", () => {
  const S = "Qw7Rt2Yp9Lk3Zx";
  const l = toolLabel("Bash", { command: `machine api.test login me password ${S}` });
  assert.ok(!l.includes(S), l.replace(S, "<S>"));
  assert.ok(l.startsWith("$ machine api.test"));
});
