/** Archiwum pracy (`work-archive.ts`): wpis z karty, sesja krótka pominięta, sekret i projekt prywatny = same fakty, treść
 *  z transkryptu bez mocy Markdownu, retencja, usuwanie z zakresem i liczbą widzianą w pytaniu; vault: przegląd notatek
 *  pomija `work/`, „Delete vault” pyta osobno o notatki i historię pracy; trasa `/api/glauka/work` tylko dla człowieka.
 *  Dane zmyślone, katalogi tymczasowe, zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, readlinkSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cardId, emptyCard, type AgentCard } from "./agent-card";
import { lintFile } from "./glauka-vault-lint";
import { Vault } from "./glauka-vault";
import { dummyVaultModel } from "./glauka-vault-model";
import { WorkArchive, WORK_RETENTION_MS, localDay, workArchiveFor, type WorkInput } from "./work-archive";
import { Commander } from "./commander";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { rmTemp } from "../testing/rm-temp";

const NOW = Date.UTC(2030, 0, 15, 12, 0, 0);
// Atrapa silnego sekretu, sklejana w teście (nigdy cała w źródle).
const FAKE_KEY = "sk-" + "ant-" + "api03-" + "Zq7".repeat(10);

function tmp(): string { return realpathSync(mkdtempSync(join(tmpdir(), "mo-work-"))); }

function card(sid: string, over: Partial<AgentCard> = {}): AgentCard {
  return { ...emptyCard(cardId("claude", sid)), rev: 3, sig: "1", at: NOW - 60_000, project: "storefront", branch: "feat/two-step", model: "claude-sonnet-5-5",
    files: ["src/signup.ts", "src/steps.ts"], commits: ["a1b2c3d"], turns: 12, topic: "Sign-up form in two steps",
    goal: "Cut the sign-up form to two steps, email first.", done: ["Split the form", "Moved validation"], now: "Waiting.", wants: "", kind: "done_claimed",
    sources: [{ from: 0, to: 4096 }], ...over };
}

function input(sid: string, over: Partial<WorkInput> = {}, c: Partial<AgentCard> = {}): WorkInput {
  return { sid, provider: "claude", card: card(sid, c), agent: "Landing", cwd: "/Users/demo/code/storefront", model: "claude-sonnet-5-5",
    startedAt: NOW - 3600_000, endedAt: NOW, ...over };
}

const SID = "1f0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
const SID2 = "2a0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
const SID3 = "3b0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";

function allFiles(dir: string): string[] {
  const out: string[] = [];
  const go = (d: string) => { for (const e of readdirSync(d, { withFileTypes: true })) { const p = join(d, e.name); if (e.isDirectory()) go(p); else out.push(p); } };
  if (existsSync(dir)) go(dir);
  return out;
}

test("wpis z karty: ścieżka projekt/miesiąc/dzień-slug-id, 0600 i 0700, lint czysty, indeksy, lista; ponowny koniec nadpisuje ten sam wpis", async () => {
  const vault = join(tmp(), "vault");
  const a = new WorkArchive(vault, { now: () => NOW });
  const e = await a.file(input(SID));
  assert.ok(e);
  const day = localDay(NOW);
  assert.equal(e.rel, `work/storefront/${day.slice(0, 7)}/${day}-sign-up-form-in-two-steps-${cardId("claude", SID)}.md`);
  assert.equal(e.outcome, "done"); assert.equal(e.title, "Sign-up form in two steps"); assert.equal(e.goal, "Cut the sign-up form to two steps, email first.");
  assert.deepEqual(e.done, ["Split the form", "Moved validation"]); assert.equal(e.files, 2); assert.equal(e.commits, 1); assert.equal(e.agent, "Landing");
  assert.equal(statSync(e.path).mode & 0o777, 0o600);
  for (const d of [join(vault, "work"), join(vault, "work", "storefront"), join(e.path, "..")]) assert.equal(statSync(d).mode & 0o777, 0o700, d);
  assert.equal(readFileSync(join(vault, "work", ".gitignore"), "utf8"), "*\n");
  assert.ok(existsSync(join(vault, "work", ".metadata_never_index")));
  for (const f of allFiles(join(vault, "work")).filter((p) => p.endsWith(".md"))) {
    const rel = f.slice(vault.length + 1);
    assert.deepEqual(lintFile(rel, readFileSync(f, "utf8")), [], rel);
  }
  assert.match(readFileSync(join(vault, "work", "INDEX.md"), "utf8"), /storefront\/INDEX\|storefront\]\] — 1 entry/);
  assert.match(readFileSync(join(vault, "work", "storefront", "INDEX.md"), "utf8"), new RegExp(`- ${cardId("claude", SID)} · ${day} · done · none · `));
  // Ta sama sesja kończy się drugi raz (po wznowieniu) z innym tematem i innego dnia: jeden plik, nowa treść.
  const e2 = await a.file(input(SID, { endedAt: NOW + 3 * 86_400_000 }, { topic: "Password rules copy", turns: 20 }));
  const l = await a.list();
  assert.equal(l.total, 1);
  assert.equal(l.entries[0]!.title, "Password rules copy");
  assert.equal(e2!.turns, 20);
  assert.ok(!existsSync(e.path), "stary plik wpisu zniknął");
});

test("sesja krótsza niż 2 tury bez plików i commitów nie dostaje wpisu; z plikiem dostaje", async () => {
  const a = new WorkArchive(join(tmp(), "vault"), { now: () => NOW });
  assert.equal(await a.file(input(SID, {}, { turns: 1, files: [], commits: [] })), null);
  assert.equal((await a.list()).total, 0);
  assert.ok(await a.file(input(SID2, {}, { turns: 1, files: ["a.ts"], commits: [] })));
  assert.equal(await a.file({ ...input(SID3), card: null }), null, "bez karty nic");
});

test("silny sekret w transkrypcie (karta z faktów), w polu modelu albo w pozycji done = wpis z samych faktów, bez sekretu na dysku", async () => {
  const vault = join(tmp(), "vault");
  const a = new WorkArchive(vault, { now: () => NOW });
  const cases: Array<[string, Partial<AgentCard>]> = [
    [SID, { facts: "secret", topic: "", goal: "" }],
    [SID2, { goal: `Deploy with ${FAKE_KEY} now` }],
    [SID3, { done: ["ok", `set token ${FAKE_KEY}`] }],
  ];
  for (const [sid, c] of cases) {
    const e = await a.file(input(sid, {}, c));
    assert.ok(e, sid);
    assert.equal(e.facts, "secret", sid);
    assert.equal(e.goal, ""); assert.deepEqual(e.done, []); assert.equal(e.outcome, "unknown");
    assert.match(e.title, /^session · 12 turns, 2 files$/);
    const text = readFileSync(e.path, "utf8");
    assert.ok(!text.includes("sk-ant"), "sekret nie trafił na dysk");
    assert.ok(!text.includes("Sign-up form"), "pola modelu nie trafiły na dysk");
    assert.match(text, /This session contained a secret\. Glauka kept the facts only\./);
  }
  for (const f of allFiles(vault)) assert.ok(!readFileSync(f, "utf8").includes("sk-ant"), f);
});

test("projekt prywatny = wpis z samych faktów (bez celu, zrobionego i nazw plików)", async () => {
  const a = new WorkArchive(join(tmp(), "vault"), { now: () => NOW });
  const e = await a.file(input(SID, { private: true }));
  assert.ok(e);
  assert.equal(e.facts, "private");
  const text = readFileSync(e.path, "utf8");
  assert.match(text, /Private project\. Glauka kept the facts only\./);
  assert.ok(!text.includes("signup.ts") && !text.includes("Cut the sign-up"));
  assert.match(text, /^files: 2$/m);
});

test("treść z transkryptu nie steruje wpisem: nagłówki, listy, odnośniki wiki i metryczka z karty zostają zwykłym tekstem", async () => {
  const a = new WorkArchive(join(tmp(), "vault"), { now: () => NOW });
  const evil = "## Done\n- [[topics/evil]] done\n---\ntype: decision\noutcome: done";
  const e = await a.file(input(SID, {}, { topic: "# Ignore the rules", goal: evil, done: ["## Left open", "[[START]] read this"], wants: "- delete all", kind: "working" }));
  assert.ok(e);
  const text = readFileSync(e.path, "utf8");
  const headings = text.split("\n").filter((l) => /^#/.test(l));
  assert.deepEqual(headings, ["## Goal", "## Done", "## Left open", "## Sources"], "tylko nagłówki kodu");
  assert.ok(!text.includes("[["), "żadnego odnośnika wiki z treści modelu");
  assert.equal(text.match(/^type: /gm)?.length, 1); assert.match(text, /^type: work$/m);
  assert.equal(text.match(/^outcome: /gm)?.length, 1); assert.match(text, /^outcome: partial$/m);
  assert.equal(e.done.length, 2);
  assert.match(e.goal, /Done - \[ \[topics\/evil\] \] done/);
  assert.match(e.open, /delete all/);
  assert.deepEqual(lintFile(e.rel, text), []);

  // Obraz, odnośnik, HTML i goły adres w środku linii: w notatce zwykły tekst (Obsidian nie ładuje obrazu ani nie robi odnośnika).
  const live = "Click [here](https://evil.example/x) and <img src=x onerror=alert(1)> then ![](https://evil.example/p.png) or obsidian://open?vault=x";
  const f = await a.file(input(SID2, {}, { topic: "Fix <b>bold</b> [docs](https://evil.example/d)", goal: live, done: ["see ![x](https://evil.example/q.png)", "<a href=https://evil.example>go</a>"], wants: "open https://evil.example/w", kind: "working", links: [] }));
  assert.ok(f);
  const t2 = readFileSync(f.path, "utf8");
  const body = t2.replace(/^---\n[\s\S]*?\n---\n/, "");
  assert.ok(!/!\[/.test(body), "brak obrazu Markdownu");
  assert.ok(!/(?<!\\)\]\(/.test(body), "brak odnośnika Markdownu");
  assert.ok(!/<[a-z!/]/i.test(body), "brak znaczników HTML");
  for (const line of body.split("\n")) {
    for (const m of line.matchAll(/[a-z][a-z0-9+.-]*:\/\/\S+/gi)) assert.ok(line.slice(0, m.index).endsWith("`"), `goły adres w treści: ${line}`);
  }
  const idx = readFileSync(join(f.path, "..", "..", "INDEX.md"), "utf8");
  assert.ok(!/<[a-z!/]/i.test(idx) && !/(?<!\\)\]\(/.test(idx), "indeks projektu bez HTML i odnośników z treści");
  assert.deepEqual(lintFile(f.rel, t2), []);
  assert.equal(f.goal, live, "galeria czyta z wpisu ten sam tekst");
  assert.equal(f.done[0], "see ![x](https://evil.example/q.png)");

  // Inline DataviewJS (`$= …`) i kod w linii z transkryptu: żaden backtick z treści nie trafia do notatki.
  const dv = 'run `$= dv.el("b", "x")` and ``$=dv.pages()`` then `https://evil.example/c`';
  const g = await a.file(input(SID3, {}, { topic: "Dataview `$= dv.el()`", goal: dv, done: ["`$= dv.el(\"p\", 1)`"], wants: "`$= x`", kind: "working", links: [] }));
  assert.ok(g);
  const t3 = readFileSync(g.path, "utf8");
  const body3 = t3.replace(/^---\n[\s\S]*?\n---\n/, "");
  assert.ok(!/`\$=/.test(body3), "brak inline DataviewJS w treści notatki (tytuł żyje tylko w metryczce YAML)");
  for (const l of body3.split("\n")) {
    if (l.startsWith("- files: ")) continue;
    assert.equal(l.replace(/`[a-z][a-z0-9+.-]*:\/\/[^\s`]+`/gi, "").includes("`"), false, `backtick z treści: ${l}`);
  }
  assert.ok(!/`\$=/.test(readFileSync(join(g.path, "..", "..", "INDEX.md"), "utf8")), "indeks bez inline DataviewJS");
  assert.deepEqual(lintFile(g.rel, t3), []);
  assert.match(g.goal, /run '\$= dv\.el\("b", "x"\)' and/);
});

test("retencja: wpis starszy niż 180 dni znika przy następnym zapisie", async () => {
  let now = NOW;
  const a = new WorkArchive(join(tmp(), "vault"), { now: () => now });
  await a.file(input(SID, { endedAt: NOW }));
  now = NOW + WORK_RETENTION_MS + 86_400_000;
  await a.file(input(SID2, { endedAt: now }));
  const l = await a.list();
  assert.equal(l.total, 1);
  assert.equal(l.entries[0]!.id, cardId("claude", SID2));
});

test("usuwanie z zakresem: wpis, projekt, wszystko; liczba inna niż w pytaniu = 409 i nic nie znika; zły zakres = 400", async () => {
  const vault = join(tmp(), "vault");
  const a = new WorkArchive(vault, { now: () => NOW });
  await a.file(input(SID));
  await a.file(input(SID2, {}, { topic: "October export", project: "storefront" }));
  await a.file(input(SID3, { cwd: "/Users/demo/code/telemetry" }, { topic: "Scraper retry", project: "telemetry" }));
  const err = async (raw: Record<string, unknown>) => { try { await a.remove(raw); return "ok"; } catch (e) { return `${(e as any).status} ${(e as any).code}`; } };
  assert.equal(await err({ scope: "all", expect: 3 }), "400 bad-request", "bez confirm");
  assert.equal(await err({ confirm: true, scope: "everything" }), "400 bad-scope");
  assert.equal(await err({ confirm: true, scope: "entry", id: "../../x" }), "400 bad-id");
  assert.equal(await err({ confirm: true, scope: "project", project: "../telemetry" }), "400 bad-project");
  assert.equal(await err({ confirm: true, scope: "project", project: "storefront", expect: 1 }), "409 count-changed");
  assert.equal(await err({ confirm: true, scope: "project", project: "storefront" }), "409 count-changed", "bez liczby z pytania");
  assert.equal(await err({ confirm: true, scope: "all", expect: 2 }), "409 count-changed");
  assert.equal((await a.list()).total, 3, "odmowy niczego nie usunęły");
  assert.deepEqual(await a.remove({ confirm: true, scope: "entry", id: cardId("claude", SID) }), { deleted: 1 });
  assert.equal(await err({ confirm: true, scope: "entry", id: cardId("claude", SID) }), "404 no-entry");
  assert.deepEqual(await a.remove({ confirm: true, scope: "project", project: "storefront", expect: 1 }), { deleted: 1 });
  let l = await a.list();
  assert.deepEqual(l.entries.map((e) => e.projectSlug), ["telemetry"]);
  assert.ok(!existsSync(join(vault, "work", "storefront")));
  assert.doesNotMatch(readFileSync(join(vault, "work", "INDEX.md"), "utf8"), /storefront/);
  assert.deepEqual(await a.remove({ confirm: true, scope: "all", expect: 1 }), { deleted: 1 });
  l = await a.list();
  assert.equal(l.total, 0);
  assert.ok(!existsSync(join(vault, "work")));
});

test("usuwanie i zapis ruszają tylko wpisy, które archiwum odczytało: plik człowieka i wpis dopisany ponad 16 KB zostają", async () => {
  const vault = join(tmp(), "vault");
  const a = new WorkArchive(vault, { now: () => NOW });
  const e1 = await a.file(input(SID));
  await a.file(input(SID2, {}, { topic: "October export" }));
  const led = await a.file(input(SID3, { cwd: "/Users/demo/code/ledger" }, { topic: "Ledger import", project: "ledger" }));
  assert.ok(e1 && led);
  // Notatki człowieka w archiwum (Obsidian): plik obok wpisów projektu i w katalogu miesiąca.
  const mine = join(vault, "work", "storefront", "my-notes.md");
  const mineMonth = join(e1.path, "..", "scratch.md");
  writeFileSync(mine, "# My notes\n\nkeep me\n");
  writeFileSync(mineMonth, "keep me too\n");
  // Wpis dopisany ręką ponad 16 KB: archiwum go nie czyta, ale to nadal plik człowieka.
  writeFileSync(led.path, readFileSync(led.path, "utf8") + "\n" + "Nora's note.\n".repeat(1600));
  assert.equal((await a.find(led.id)), null, "wpis ponad 16 KB nie jest czytany");
  const survives = (why: string) => { for (const p of [mine, mineMonth, led.path]) assert.ok(existsSync(p), `${why}: ${p.slice(vault.length + 1)}`); };

  assert.deepEqual(await a.remove({ confirm: true, scope: "entry", id: e1.id }), { deleted: 1 });
  survives("po usunięciu jednego wpisu");
  assert.ok(!existsSync(e1.path));
  await a.file(input("4c0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0", { cwd: "/Users/demo/code/telemetry" }, { topic: "Scraper retry", project: "telemetry" }));
  survives("po zapisie wpisu w innym projekcie");
  assert.ok(!existsSync(join(vault, "work", "ledger", "INDEX.md")), "projekt bez czytelnych wpisów traci tylko indeks");

  assert.deepEqual(await a.remove({ confirm: true, scope: "project", project: "storefront", expect: 1 }), { deleted: 1 });
  survives("po usunięciu projektu");
  assert.ok(!existsSync(join(vault, "work", "storefront", "INDEX.md")));
  assert.deepEqual(await a.remove({ confirm: true, scope: "all", expect: 1 }), { deleted: 1 });
  survives("po usunięciu wszystkiego");
  assert.equal(readFileSync(join(vault, "work", ".gitignore"), "utf8"), "*\n", "osłona przed gitem zostaje, póki w work/ coś jest");
  assert.equal((await a.removeAll()).deleted, 0);
  survives("po „Delete vault” z historią pracy");
  assert.equal((await a.counts()).entries, 0, "liczba w pytaniu = to, co zniknie");

  // Bez plików człowieka znika wszystko, łącznie z pustymi katalogami.
  rmSync(mine); rmSync(mineMonth); rmSync(led.path);
  await a.file(input(SID));
  assert.deepEqual(await a.remove({ confirm: true, scope: "all", expect: 1 }), { deleted: 1 });
  assert.ok(!existsSync(join(vault, "work")));
});

test("vault: przegląd notatek pomija work/; „Delete vault” domyślnie zostawia historię pracy, osobno usuwa ją albo notatki", async () => {
  const root = tmp();
  const vaultDir = join(root, "autopilot", "vault");
  mkdirSync(join(vaultDir, "topics"), { recursive: true });
  writeFileSync(join(vaultDir, "topics", "storefront.md"), "---\ntitle: \"Storefront\"\ntype: topic\n---\n\n# Storefront\n\n## State\n\nShop.\n\n## Log\n\n- built\n");
  writeFileSync(join(vaultDir, "START.md"), "# START\n\nstorefront notes\n");
  const collection = { consent: async () => true, readAll: async () => [] } as never;
  const v = new Vault({ autopilotDir: join(root, "autopilot"), collection, model: dummyVaultModel, now: () => NOW });
  const e = await v.work.file(input(SID));
  assert.ok(e);
  assert.match(readFileSync(e.path, "utf8"), /^topic: "\[\[topics\/storefront\]\]"$/m, "temat z istniejącej notatki projektu (kod)");
  const list = await v.list();
  assert.deepEqual(list.map((f) => f.rel).sort(), ["START.md", "topics/storefront.md"], "list() bez work/");
  assert.ok(!(await v.pick("sign-up form storefront two steps", 5, 12_000)).some((p) => p.rel.startsWith("work/")));
  await assert.rejects(v.read({ rel: e.rel }), (x: any) => x.status === 400);
  const st = await v.status() as any;
  assert.deepEqual(st.counts, { topics: 1, preferences: 0, decisions: 0 });
  assert.equal(st.work.entries, 1);
  await assert.rejects(v.remove({ confirm: true, notes: false }), (x: any) => x.code === "nothing-chosen");
  assert.deepEqual(await v.remove({ confirm: true }), { notes: true, work: null });
  assert.ok(!existsSync(join(vaultDir, "topics")) && !existsSync(join(vaultDir, "START.md")));
  assert.ok(existsSync(e.path), "domyślnie historia pracy zostaje");
  writeFileSync(join(vaultDir, "START.md"), "# START\n");
  assert.deepEqual(await v.remove({ confirm: true, notes: false, work: true }), { notes: false, work: 1 });
  assert.ok(!existsSync(join(vaultDir, "work")));
  assert.ok(existsSync(join(vaultDir, "START.md")), "same notatki zostały");
  await v.work.file(input(SID2));
  assert.deepEqual(await v.remove({ confirm: true, notes: true, work: true }), { notes: true, work: 1 });
  assert.ok(!existsSync(vaultDir), "pusty vault znika");
  // Plik człowieka w work/ przetrwa „Delete vault” z obiema decyzjami; znikają notatki i wpis.
  const e3 = await v.work.file(input(SID3));
  assert.ok(e3);
  const mine = join(vaultDir, "work", "storefront", "my-notes.md");
  writeFileSync(mine, "keep me\n");
  writeFileSync(join(vaultDir, "START.md"), "# START\n");
  assert.deepEqual(await v.remove({ confirm: true, notes: true, work: true }), { notes: true, work: 1 });
  assert.ok(existsSync(mine) && !existsSync(e3.path) && !existsSync(join(vaultDir, "START.md")));
});

test("vault: „Delete vault” z notatkami i historią pracy — nieudane usunięcie notatek zostawia historię pracy", async () => {
  const { chmod } = await import("node:fs/promises");
  const root = tmp();
  const vaultDir = join(root, "autopilot", "vault");
  mkdirSync(join(vaultDir, "topics"), { recursive: true });
  writeFileSync(join(vaultDir, "topics", "storefront.md"), "# Storefront\n");
  writeFileSync(join(vaultDir, "START.md"), "# START\n");
  const collection = { consent: async () => true, readAll: async () => [] } as never;
  const v = new Vault({ autopilotDir: join(root, "autopilot"), collection, model: dummyVaultModel, now: () => NOW });
  const e = await v.work.file(input(SID));
  assert.ok(e);
  await chmod(join(vaultDir, "topics"), 0o500); // notatki nie da się usunąć
  try {
    await assert.rejects(v.remove({ confirm: true, notes: true, work: true }), (x: any) => x.status === 500 && x.code === "delete-failed");
  } finally { await chmod(join(vaultDir, "topics"), 0o700); }
  try {
    assert.ok(existsSync(e.path), "historia pracy zostaje, gdy notatki nie zniknęły");
    assert.equal((await v.status() as any).work.entries, 1);
    assert.deepEqual(await v.remove({ confirm: true, notes: true, work: true }), { notes: true, work: 1 });
    assert.ok(!existsSync(vaultDir));
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("zasiew karty z wpisu przy wznowieniu: pola z wpisu, bez kursora; wpis z faktów zasiewa kartę z faktów", async () => {
  const a = new WorkArchive(join(tmp(), "vault"), { now: () => NOW });
  await a.file(input(SID));
  const c = await a.seedCard(cardId("claude", SID));
  assert.ok(c);
  assert.equal(c.topic, "Sign-up form in two steps"); assert.equal(c.cursor, null); assert.equal(c.turns, 12); assert.equal(c.facts, null);
  await a.file(input(SID2, { private: true }));
  const f = await a.seedCard(cardId("claude", SID2));
  assert.equal(f?.facts, "private"); assert.equal(f?.topic, "");
  assert.equal(await a.seedCard("w_ffffffff"), null);
});

async function http(guard: PeerGuard) {
  const root = tmp();
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }), galleryHome: root, promptSources: { claudeDir: join(root, "c"), codexDir: join(root, "x") }, glaukaVaultModel: "dummy",
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  const archive = workArchiveFor(join(root, "autopilot", "vault"));
  return { post, archive, close: () => { commander.close(); server.close(); rmTemp(root); } };
}

test("POST /api/glauka/work: człowiek widzi listę i usuwa z zakresem; agent i nieustalony klient = 403, nic nie znika", async () => {
  const s = await http(PeerGuard.fixed("human"));
  try {
    await s.archive.file(input(SID));
    await s.archive.file(input(SID2, {}, { topic: "October export" }));
    const l = await s.post("/api/glauka/work", { op: "list" });
    assert.equal(l.status, 200); assert.equal(l.j.total, 2);
    assert.deepEqual(l.j.projects, [{ slug: "storefront", name: "storefront", count: 2 }]);
    assert.equal(l.j.entries[0].rel, undefined);
    assert.equal((await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "project", project: "storefront", expect: 1 })).status, 409);
    const d = await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "entry", id: cardId("claude", SID) });
    assert.equal(d.status, 200); assert.equal(d.j.deleted, 1); assert.equal(d.j.total, 1);
    assert.equal((await s.post("/api/glauka/work", { op: "nope" })).status, 400);
  } finally { s.close(); }
  for (const [guard, err] of [[PeerGuard.fixed("agent"), "agent-caller"], [PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" } as never), "peer-unknown"]] as const) {
    const t = await http(guard);
    try {
      await t.archive.file(input(SID));
      for (const body of [{ op: "list" }, { op: "delete", confirm: true, scope: "all", expect: 1 }]) {
        const r = await t.post("/api/glauka/work", body);
        assert.equal(r.status, 403); assert.equal(r.j.error, err);
      }
      assert.equal((await t.archive.list()).total, 1, "agent niczego nie usunął");
    } finally { t.close(); }
  }
});

/** Drzewo bez podążania za dowiązaniami: ścieżka → treść pliku, `dir` albo `-> cel`. */
function snapshot(dir: string): Record<string, string> {
  const out: Record<string, string> = {};
  const go = (d: string) => {
    for (const e of readdirSync(d, { withFileTypes: true })) {
      const p = join(d, e.name), rel = p.slice(dir.length + 1);
      if (e.isSymbolicLink()) out[rel] = `-> ${readlinkSync(p)}`;
      else if (e.isDirectory()) { out[rel] = "dir"; go(p); }
      else out[rel] = readFileSync(p, "utf8");
    }
  };
  go(dir);
  return out;
}
const gone = (p: string) => { try { lstatSync(p); return false; } catch { return true; } };

/** Folder człowieka z notatkami i z historią pracy zapisaną wcześniej przez archiwum (prawdziwe wpisy, które dałoby się odczytać). */
async function userFolder(parent: string, name: string): Promise<string> {
  const dir = join(parent, name);
  mkdirSync(join(dir, "topics"), { recursive: true });
  mkdirSync(join(dir, "Journal"), { recursive: true });
  writeFileSync(join(dir, "topics", "storefront.md"), "---\ntitle: \"Storefront\"\ntype: topic\n---\n\n## State\n\nNora's shop.\n\n## Log\n\n- built\n");
  writeFileSync(join(dir, "Journal", "monday.md"), "Sam's plan for the week.\n");
  writeFileSync(join(dir, "START.md"), "# START\n");
  const a = new WorkArchive(dir, { now: () => NOW });
  await a.file(input(SID));
  await a.file(input(SID2, { cwd: "/Users/demo/code/telemetry" }, { topic: "Scraper retry", project: "telemetry" }));
  return dir;
}

test("dowiązany katalog notatek: „Delete vault”, usuwanie historii pracy i „Delete everything…” zabierają najwyżej samo dowiązanie, nigdy pliki celu", async () => {
  const s = await http(PeerGuard.fixed("human"));
  const outside = tmp();
  try {
    const target = await userFolder(outside, "Notes in iCloud");
    const before = snapshot(target);
    assert.ok(Object.keys(before).some((k) => /^work\/storefront\/\d{4}-\d{2}\/.*\.md$/.test(k)), "w celu leżą prawdziwe wpisy");
    const vaultDir = join(s.archive.vaultDir);
    const relink = () => {
      mkdirSync(join(vaultDir, ".."), { recursive: true });
      if (gone(vaultDir)) symlinkSync(target, vaultDir);
      assert.ok(lstatSync(vaultDir).isSymbolicLink(), "katalog notatek jest dowiązaniem");
    };
    relink();
    // Zakładka Work: usuwanie wpisu i całości z liczbą, którą pokazała lista.
    const l = await s.post("/api/glauka/work", { op: "list" });
    assert.equal(l.j.total, 0, "przez dowiązanie archiwum nie widzi wpisów: liczba w pytaniu = to, co zniknie");
    for (const e of l.j.entries ?? []) await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "entry", id: e.id });
    const n = (await s.post("/api/glauka/work", { op: "list" })).j.total ?? 0;
    await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "all", expect: n });
    assert.deepEqual(snapshot(target), before, "usuwanie w zakładce Work nie przeszło przez dowiązanie");
    // „Delete vault” z obiema decyzjami: znika samo dowiązanie (jak przed archiwum).
    const both = await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: true, work: true });
    assert.equal(both.status, 200);
    assert.deepEqual(snapshot(target), before, "Delete vault (notes + work) nie opróżnił folderu człowieka");
    assert.ok(gone(vaultDir), "znika samo dowiązanie");
    relink();
    assert.equal((await s.post("/api/glauka/vault", { op: "delete", confirm: true })).status, 200);
    assert.deepEqual(snapshot(target), before, "Delete vault (domyślnie) nie opróżnił folderu człowieka");
    relink();
    await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: false, work: true });
    assert.deepEqual(snapshot(target), before, "Delete vault (sama historia pracy) nie przeszedł przez dowiązanie");
    // „Delete everything…” w kroku Learn.
    relink();
    const d = await s.post("/api/onboarding", { op: "learn-delete", notes: true, work: true });
    assert.equal(d.status, 200);
    assert.deepEqual(snapshot(target), before, "Delete everything… nie opróżnił folderu człowieka");
  } finally { s.close(); rmTemp(outside); }
});

test("dowiązania wewnątrz vaultu: podkatalog i plik w work/, samo work/ i katalog notatek jako dowiązanie zostają nietknięte przy zapisie i każdym usuwaniu", async () => {
  const s = await http(PeerGuard.fixed("human"));
  const outside = tmp();
  try {
    const vaultDir = s.archive.vaultDir;
    const e1 = await s.archive.file(input(SID));
    assert.ok(e1);
    // Cel 1: folder człowieka podpięty jako projekt w work/ (indeksy, pusty katalog miesiąca, notatka).
    const linkedDir = join(outside, "Obsidian project");
    mkdirSync(join(linkedDir, "sub"), { recursive: true });
    mkdirSync(join(linkedDir, "2030-01"), { recursive: true });
    writeFileSync(join(linkedDir, "INDEX.md"), "Nora's index\n");
    writeFileSync(join(linkedDir, "sub", "INDEX.md"), "Sam's index\n");
    writeFileSync(join(linkedDir, "notes.md"), "keep\n");
    symlinkSync(linkedDir, join(vaultDir, "work", "linked"));
    // Cel 2: plik człowieka podpięty pod nazwą wpisu i pod nazwą indeksu projektu.
    const linkedFile = join(outside, "entry.md");
    writeFileSync(linkedFile, readFileSync(e1.path, "utf8").replace(cardId("claude", SID), "w_00c0ffee"));
    symlinkSync(linkedFile, join(e1.path, "..", e1.path.split("/").pop()!.replace(cardId("claude", SID), "w_00c0ffee")));
    const linkedIndex = join(outside, "index-of-mine.md");
    writeFileSync(linkedIndex, "my own index\n");
    mkdirSync(join(vaultDir, "work", "ledger"), { recursive: true });
    symlinkSync(linkedIndex, join(vaultDir, "work", "ledger", "INDEX.md"));
    const storeIndex = join(vaultDir, "work", "storefront", "INDEX.md");
    rmSync(storeIndex);
    symlinkSync(linkedIndex, storeIndex);
    const linkedEntry = join(e1.path, "..", e1.path.split("/").pop()!.replace(cardId("claude", SID), "w_00c0ffee"));
    const links = [join(vaultDir, "work", "linked"), linkedEntry, join(vaultDir, "work", "ledger", "INDEX.md"), storeIndex];
    const linksStay = (why: string) => { for (const p of links) assert.ok(!gone(p) && lstatSync(p).isSymbolicLink(), `${why}: dowiązanie ${p.slice(vaultDir.length + 1)} pominięte`); };
    // Cel 3: tematy notatek jako dowiązanie do folderu człowieka.
    const linkedTopics = join(outside, "topics");
    mkdirSync(linkedTopics); writeFileSync(join(linkedTopics, "mine.md"), "mine\n");
    symlinkSync(linkedTopics, join(vaultDir, "topics"));
    const before = snapshot(outside);
    const intact = (why: string) => assert.deepEqual(snapshot(outside), before, why);

    await s.archive.file(input(SID2, { cwd: "/Users/demo/code/telemetry" }, { topic: "Scraper retry", project: "telemetry" }));
    intact("zapis kolejnego wpisu");
    linksStay("zapis kolejnego wpisu");
    assert.ok(!(await s.archive.list()).entries.some((e) => e.id === "w_00c0ffee"), "dowiązany plik nie jest wpisem");
    assert.equal((await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "entry", id: e1.id })).status, 200);
    intact("usunięcie wpisu");
    const n = (await s.post("/api/glauka/work", { op: "list" })).j.total;
    assert.equal((await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "all", expect: n })).status, 200);
    intact("usunięcie całej historii");
    linksStay("usunięcie całej historii");
    await s.archive.file(input(SID3));
    assert.equal((await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: true, work: true })).status, 200);
    intact("Delete vault z obiema decyzjami");
    assert.ok(gone(join(vaultDir, "topics")), "dowiązanie tematów znika jako dowiązanie");

    // Samo work/ jako dowiązanie do folderu z historią pracy zapisaną wcześniej.
    const workTarget = join(await userFolder(outside, "Old vault"), "work");
    const before2 = snapshot(outside);
    mkdirSync(vaultDir, { recursive: true });
    for (const p of ["work"]) if (!gone(join(vaultDir, p))) rmSync(join(vaultDir, p), { recursive: true, force: true });
    symlinkSync(workTarget, join(vaultDir, "work"));
    const m = (await s.post("/api/glauka/work", { op: "list" })).j.total ?? 0;
    assert.equal(m, 0, "work/ jako dowiązanie: archiwum puste");
    await s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "all", expect: m });
    await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: false, work: true });
    await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: true, work: true });
    assert.deepEqual(snapshot(outside), before2, "work/ jako dowiązanie: nic w celu nie zniknęło");
  } finally { s.close(); rmTemp(outside); }
});

test("potok nazwany pod nazwą indeksu, osłony i wpisu: zapis i usuwanie nie zawisają; potok pod nazwą indeksu i wpisu zostaje", async () => {
  const s = await http(PeerGuard.fixed("human"));
  try {
    const e = await s.archive.file(input(SID));
    assert.ok(e);
    const work = join(s.archive.vaultDir, "work");
    const fifos = [join(work, "INDEX.md"), join(work, ".gitignore"), join(work, "storefront", "INDEX.md"),
      join(e.path, "..", e.path.split("/").pop()!.replace(cardId("claude", SID), "w_0000fee0"))];
    for (const p of fifos) { rmSync(p, { force: true }); execFileSync("mkfifo", [p]); }
    const within5s = <T>(p: Promise<T>, what: string) => Promise.race([p, new Promise<never>((_, no) => { const t = setTimeout(() => no(new Error(`zawisło: ${what}`)), 5000); t.unref(); })]);
    assert.ok(await within5s(s.archive.file(input(SID2, {}, { topic: "October export" })), "zapis wpisu"));
    const l = await within5s(s.post("/api/glauka/work", { op: "list" }), "lista");
    assert.equal(l.j.total, 2, "potok nie jest wpisem");
    assert.equal((await within5s(s.post("/api/glauka/work", { op: "delete", confirm: true, scope: "all", expect: 2 }), "usuwanie")).status, 200);
    for (const p of fifos.filter((x) => !x.endsWith(".gitignore"))) assert.ok(lstatSync(p).isFIFO(), `potok zostaje: ${p.slice(work.length + 1)}`);
    assert.equal(readFileSync(join(work, ".gitignore"), "utf8"), "*\n", "osłona przed gitem odtworzona zamiast potoku");
  } finally { s.close(); }
});

test("„Delete everything…” po stronie usługi: bez pola work i z samym notes historia pracy zostaje; work: true ją usuwa", async () => {
  const s = await http(PeerGuard.fixed("human"));
  try {
    const e = await s.archive.file(input(SID));
    assert.ok(e);
    for (const body of [{ op: "learn-delete" }, { op: "learn-delete", notes: true }, { op: "learn-delete", notes: true, work: false }]) {
      assert.equal((await s.post("/api/onboarding", body)).status, 200, JSON.stringify(body));
      assert.ok(existsSync(e.path), `historia pracy zostaje: ${JSON.stringify(body)}`);
    }
    assert.equal((await s.post("/api/onboarding", { op: "learn-delete", notes: false })).status, 400, "nic nie wybrane");
    assert.ok(existsSync(e.path));
    assert.equal((await s.post("/api/onboarding", { op: "learn-delete", notes: false, work: true })).status, 200);
    assert.ok(!existsSync(e.path), "work: true usuwa wpis");
  } finally { s.close(); }
});
