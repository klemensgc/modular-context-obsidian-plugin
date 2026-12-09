/** Agent Gallery 2B: vault na atrapie modelu — plan, partie, scalanie, lint, `next/` → apply z zachowaniem edycji, sufit budowy
 *  z pauzą i wznowieniem, przerwanie i wznowienie z tym samym wynikiem, dobór plików do szkicu. Zmyślone sesje, zero sieci. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { generate } from "../../scripts/gen-galeria-sesje.mjs";
import { PromptCollection } from "./glauka-prompts";
import { Vault, BUILD_HOUR_CAP, batchesOf, VaultError } from "./glauka-vault";
import { dummyVaultModel, type VaultModelRequest } from "./glauka-vault-model";
import { lintAll, lintFile } from "./glauka-vault-lint";

async function setup(extra = 0) {
  const root = mkdtempSync(join(tmpdir(), "mo-galeria-2b-vault-"));
  const g = generate(root);
  if (extra) {
    const now = Date.now();
    const lines = Array.from({ length: extra }, (_, i) => JSON.stringify({ display: `Iteration ${i}: tune the ${["pricing", "docs", "api", "widget"][i % 4]} module and never skip tests number ${i}.`,
      timestamp: now - 7200_000 + i * 1000, project: g.expected.projects[["landing", "docs", "api", "wt"][i % 4]!], sessionId: `e${i % 7}e0e0e0-0000-4000-8000-00000000000${i % 7}` }));
    appendFileSync(join(g.claude, "history.jsonl"), lines.join("\n") + "\n");
  }
  const auto = join(root, "autopilot");
  const c = new PromptCollection({ autopilotDir: auto, claudeDir: g.claude, codexDir: g.codex });
  await c.setConsent({ excluded: [g.expected.privatePath] });
  await c.start({}); await c.wait();
  const calls: VaultModelRequest[] = [];
  let failAfter = Infinity;
  const scheduled: number[] = [];
  let clock = Date.now();
  const v = new Vault({ autopilotDir: auto, collection: c, now: () => clock, schedule: (_fn, ms) => { scheduled.push(ms); },
    model: async (req) => { if (calls.length >= failAfter) throw new Error("boom"); calls.push(req); return dummyVaultModel(req); } });
  return { root, g, c, v, auto, calls, setFail: (n: number) => { failAfter = n; }, scheduled, advance: (ms: number) => { clock += ms; },
    close: () => rmSync(root, { recursive: true, force: true }) };
}
const tree = (d: string) => readdirSync(d, { recursive: true }).map(String).filter((f) => !f.split("/").some((p) => p.startsWith(".")) && statSync(join(d, f)).isFile()).sort();

test("vault: plan bez modelu, budowa na atrapie do next/, lint 0, apply, pliki i odnośniki", async () => {
  const s = await setup();
  try {
    const plan = await s.v.plan({ scope: "30d" }) as any;
    assert.equal(plan.prompts, s.g.expected.prompts - 1, "prompt sprzed 40 dni poza 30d");
    assert.equal(plan.batches, 1); assert.ok(plan.calls >= 2); assert.equal(plan.hourCap, 30);
    assert.equal(s.calls.length, 0, "plan nie woła modelu");
    await s.v.start({ scope: "30d" }, "build"); await s.v.wait();
    assert.equal(s.v.progress().state, "done");
    assert.ok(!existsSync(join(s.auto, "vault", "START.md")), "budowa nie pisze do vaultu");
    const st = await s.v.status() as any;
    assert.ok(st.pending.added >= 5, JSON.stringify(st.pending));
    // dane do modelu: zamaskowane, z identyfikatorami
    const sent = JSON.stringify(s.calls.map((c) => c.input));
    for (const v of s.g.expected.secrets) assert.ok(!sent.includes(v));
    const r = await s.v.apply();
    assert.ok(r.applied >= 5 && r.kept.length === 0);
    const files = tree(join(s.auto, "vault"));
    assert.ok(files.includes("START.md") && files.includes("_schema.md"));
    assert.ok(files.some((f) => f.startsWith("preferences/")) && files.some((f) => f.startsWith("decisions/2026/")) && files.some((f) => f.startsWith("topics/")));
    const texts = files.map((f) => ({ rel: f, text: readFileSync(join(s.auto, "vault", f), "utf8") }));
    assert.deepEqual(lintAll(texts), []);
    const pref = texts.find((t) => t.rel.startsWith("preferences/never-push"))!;
    assert.match(pref.text, /^---\ntitle: .+\ntype: preference\nconfidence: (high|medium|low)\n---/);
    assert.match(pref.text, /## Evidence\n\n- prompt `[0-9a-f]{16}`/);
    const all = texts.map((t) => t.text).join("\n");
    for (const v of s.g.expected.secrets) assert.ok(!all.includes(v));
    assert.ok(Buffer.byteLength(readFileSync(join(s.auto, "vault", "START.md"))) <= 8192);
    assert.equal(readFileSync(join(s.auto, "vault", ".gitignore"), "utf8"), "*\n");
    const list = await s.v.list();
    assert.ok(list.every((f) => !f.edited));
    const read = await s.v.read({ rel: "START.md" });
    assert.match(read.text, /^# START/);
    await assert.rejects(s.v.read({ rel: "../prompts/index.json" }), (e: unknown) => e instanceof VaultError && e.status === 400);
    // dobór do szkicu: START + pasujące pliki, bez `low`
    const pick = await s.v.pick("push to main branch rules", 3, 8000);
    assert.equal(pick[0]!.rel, "START.md");
    assert.ok(pick.reduce((a, b) => a + b.text.length, 0) <= 8000);
    for (const p of pick.slice(1)) assert.ok(!/confidence: low/.test(p.text));
  } finally { s.close(); }
});

test("vault: edycja właściciela zostaje przy odświeżeniu („kept your edits”), newSince liczy nowe prompty", async () => {
  const s = await setup();
  try {
    await s.v.start({ scope: "all" }, "build"); await s.v.wait(); await s.v.apply();
    const startRel = join(s.auto, "vault", "START.md");
    writeFileSync(startRel, readFileSync(startRel, "utf8") + "\nMy own note.\n");
    assert.ok((await s.v.list()).find((f) => f.rel === "START.md")!.edited);
    appendFileSync(join(s.g.claude, "history.jsonl"), JSON.stringify({ display: "Always answer in Polish when I write in Polish, never mix languages.", timestamp: Date.now() + 1000,
      project: s.g.expected.projects.docs, sessionId: "b1b1b1b1-0000-4000-8000-000000000003" }) + "\n");
    await s.c.start({ mode: "new" }); await s.c.wait();
    assert.equal((await s.v.status() as any).newSince, 1);
    await s.v.start({}, "refresh"); await s.v.wait();
    assert.equal(s.v.progress().state, "done");
    const st = await s.v.status() as any;
    assert.equal(st.pending.kept, 1);
    const r = await s.v.apply();
    assert.deepEqual(r.kept, ["START.md"]);
    assert.match(readFileSync(startRel, "utf8"), /My own note\./);
    assert.ok(tree(join(s.auto, "vault")).some((f) => f.startsWith("preferences/always-answer-in-polish")));
    await assert.rejects(s.v.apply(), (e: unknown) => e instanceof VaultError && e.code === "nothing-pending");
  } finally { s.close(); }
});

test("vault: apply nie nadpisuje notatek spoza automatu (skill, ręczne), START.md też zostaje; nowe notatki automatu się zapisują", async () => {
  const s = await setup();
  try {
    await s.v.start({ scope: "all" }, "build"); await s.v.wait();
    const vault = join(s.auto, "vault");
    const next = tree(join(vault, ".build", "next"));
    const same = next.find((f) => f.startsWith("preferences/"))!;
    assert.ok(same, "automat ma notatkę preferencji");
    const own = "---\ntitle: \"Written with the owner\"\ntype: preference\nconfidence: high\n---\n\n# Written with the owner\n";
    const ownStart = "# START\n\nWritten with the owner.\n";
    mkdirSync(join(vault, "preferences"), { recursive: true });
    writeFileSync(join(vault, same), own); writeFileSync(join(vault, "START.md"), ownStart);
    assert.equal((await s.v.status() as any).pending.kept, 2);
    const r = await s.v.apply();
    assert.deepEqual(r.kept.sort(), [same, "START.md"].sort());
    assert.equal(readFileSync(join(vault, same), "utf8"), own, "notatka ze skilla przeżywa apply");
    assert.equal(readFileSync(join(vault, "START.md"), "utf8"), ownStart, "START.md ze skilla przeżywa apply");
    const other = next.find((f) => f !== same && f !== "START.md" && f.endsWith(".md"))!;
    assert.equal(readFileSync(join(vault, other), "utf8").length > 0, true, "nowa notatka automatu zapisana");
    assert.ok(r.applied === next.length - 2);
  } finally { s.close(); }
});

test("vault: przerwana budowa (awaria modelu) wznawia od następnej partii i kończy tym samym wynikiem", async () => {
  const a = await setup(400);
  const b = await setup(400);
  try {
    const n = batchesOf((await a.c.readAll()).filter((e) => e.kind === "prompt")).length;
    assert.ok(n >= 3, `partie=${n}`);
    a.setFail(2);
    await a.v.start({ scope: "all" }, "build"); await a.v.wait();
    assert.equal(a.v.progress().state, "failed"); assert.equal(a.v.progress().error, "model-failed");
    assert.equal(a.calls.length, 2);
    a.setFail(Infinity);
    await a.v.start({ scope: "all" }, "build"); await a.v.wait();
    assert.equal(a.v.progress().state, "done");
    const extractA = a.calls.filter((c) => (c.input as any).task === "extract").length;
    assert.equal(extractA, n, "każda partia raz");
    await b.v.start({ scope: "all" }, "build"); await b.v.wait();
    const norm = (root: string) => tree(join(root, "autopilot/vault/.build/next")).map((f) => [f, readFileSync(join(root, "autopilot/vault/.build/next", f), "utf8").replace(/\d{4}-\d{2}-\d{2}: /g, "D: ")]);
    assert.deepEqual(norm(a.root).map((x) => x[0]), norm(b.root).map((x) => x[0]));
  } finally { a.close(); b.close(); }
});

test("vault: sufit budowy 30 / h = pauza z resumeAt i samo wznowienie; brak zbioru = 403", async () => {
  const s = await setup();
  try {
    const now = Date.now();
    const { mkdirSync } = await import("node:fs");
    mkdirSync(join(s.auto, "vault", ".build"), { recursive: true });
    writeFileSync(join(s.auto, "vault", ".build", "calls.json"), JSON.stringify(Array.from({ length: BUILD_HOUR_CAP }, (_, i) => now - 10 * 60_000 + i)));
    await s.v.start({ scope: "all" }, "build"); await s.v.wait();
    const j = s.v.progress();
    assert.equal(j.state, "paused"); assert.ok(j.resumeAt! > now);
    assert.equal(s.calls.length, 0); assert.equal(s.scheduled.length, 1);
    s.advance(51 * 60_000);
    await s.v.resume();
    assert.equal(s.v.progress().state, "done");
    await s.c.remove({ confirm: true });
    await assert.rejects(s.v.plan({}), (e: unknown) => e instanceof VaultError && e.status === 403);
    await s.v.remove({ confirm: true });
    assert.ok(!existsSync(join(s.auto, "vault")));
  } finally { s.close(); }
});

test("lint: daty w nagłówkach tylko w ## Log, metryczka, nazwy", () => {
  const ok = "---\ntitle: \"X\"\ntype: topic\n---\n\n# X\n\n## State\n\nok\n\n## Log\n\n### 2026-11-18 note\n";
  assert.deepEqual(lintFile("topics/x.md", ok), []);
  assert.ok(lintFile("topics/x.md", ok.replace("## State", "## State 2026-11-18")).some((i) => i.code === "dated-heading"));
  assert.ok(lintFile("topics/Bad Name.md", ok).some((i) => i.code === "bad-name"));
  assert.ok(lintFile("preferences/x.md", ok.replace("type: topic", "type: preference")).some((i) => i.code === "bad-confidence"));
  assert.ok(lintFile("topics/x.md", ok + "s" + "k-ant-api03-FAKEfakeFAKEfake0123456789abcdef").some((i) => i.code === "secret"));
});

test("vault: apply przerwane błędem zapisu w połowie — następne apply nie uznaje plików automatu za ręczne", async () => {
  const { chmod, mkdir, mkdtemp, writeFile } = await import("node:fs/promises");
  const auto = await mkdtemp(join(tmpdir(), "mo-vault-przerwane-"));
  const vault = join(auto, "vault"), next = join(vault, ".build", "next");
  await mkdir(join(next, "topics"), { recursive: true });
  await writeFile(join(next, "START.md"), "# start v1\n");
  await writeFile(join(next, "topics", "a.md"), "# a v1\n");
  await mkdir(join(vault, "topics"), { recursive: true });
  // Zapis topics/a.md pada (brak prawa zapisu katalogu) po zapisaniu START.md.
  await chmod(join(vault, "topics"), 0o555);
  const v = new Vault({ autopilotDir: auto, collection: {} as never, model: (async () => ({})) as never });
  try {
    await assert.rejects(v.apply());
  } finally {
    await chmod(join(vault, "topics"), 0o755);
  }
  const r = await v.apply();
  assert.deepEqual(r.kept, [], JSON.stringify(r));
  const start = (await v.list()).find((f) => f.rel === "START.md");
  if (start) assert.equal(start.edited, false);
});

test("vault: Delete przy katalogu, którego nie da się odczytać — błąd delete-failed, notatka zostaje", async () => {
  const { chmod } = await import("node:fs/promises");
  const auto = mkdtempSync(join(tmpdir(), "mo-vault-del-unread-"));
  const dir = join(auto, "vault");
  mkdirSync(join(dir, "topics"), { recursive: true });
  writeFileSync(join(dir, "topics", "x.md"), "# Private note\n");
  const v = new Vault({ autopilotDir: auto, collection: {} as never, model: (async () => ({})) as never });
  await chmod(dir, 0o300); // zapis i przejście tak, lista nie
  try {
    await assert.rejects(v.remove({ confirm: true, notes: true }), (e: unknown) => e instanceof VaultError && e.status === 500 && e.code === "delete-failed");
  } finally { await chmod(dir, 0o700); }
  try {
    assert.equal(readFileSync(join(dir, "topics", "x.md"), "utf8"), "# Private note\n");
  } finally { rmSync(auto, { recursive: true, force: true }); }
});

test("vault: Delete, w którym część plików nie znika — błąd z liczbą pozostałych; brak vaultu = sukces", async () => {
  const { chmod } = await import("node:fs/promises");
  const auto = mkdtempSync(join(tmpdir(), "mo-vault-del-left-"));
  const dir = join(auto, "vault");
  mkdirSync(join(dir, "topics"), { recursive: true });
  mkdirSync(join(dir, "preferences"), { recursive: true });
  writeFileSync(join(dir, "topics", "x.md"), "# x\n");
  writeFileSync(join(dir, "preferences", "y.md"), "# y\n");
  writeFileSync(join(dir, "START.md"), "# start\n");
  const v = new Vault({ autopilotDir: auto, collection: {} as never, model: (async () => ({})) as never });
  await chmod(join(dir, "topics"), 0o500); // x.md nie da się usunąć
  let err: unknown = null;
  try { await v.remove({ confirm: true, notes: true }); } catch (e) { err = e; } finally { await chmod(join(dir, "topics"), 0o700); }
  try {
    assert.ok(err instanceof VaultError && err.code === "delete-failed", String(err));
    assert.match((err as VaultError).text ?? "", /\b1 item\b/);
    assert.ok(existsSync(join(dir, "topics", "x.md")), "plik, którego nie dało się usunąć, nadal jest");
    assert.ok(!existsSync(join(dir, "START.md")) && !existsSync(join(dir, "preferences")), "reszta usunięta");
    // Drugie Delete po naprawie uprawnień kończy pracę; trzecie przy braku vaultu = sukces.
    assert.deepEqual(await v.remove({ confirm: true, notes: true }), { notes: true, work: null });
    assert.ok(!existsSync(dir));
    assert.deepEqual(await v.remove({ confirm: true, notes: true }), { notes: true, work: null });
  } finally { rmSync(auto, { recursive: true, force: true }); }
});

test("vault: apply nie nadpisuje istniejącej notatki, której nie da się przeczytać (brak praw, dowiązanie, potok, plik ponad limit); błąd widoczny w wyniku", async () => {
  const { chmod, mkdir, mkdtemp, symlink, writeFile } = await import("node:fs/promises");
  const { NOTE_MAX_BYTES } = await import("./glauka-vault");
  const { execFileSync } = await import("node:child_process");
  const auto = await mkdtemp(join(tmpdir(), "mo-vault-apply-unread-"));
  const vault = join(auto, "vault"), next = join(vault, ".build", "next");
  const rels = ["preferences/never-push.md", "preferences/linked.md", "preferences/pipe.md", "preferences/huge.md", "preferences/fresh.md"];
  await mkdir(join(next, "preferences"), { recursive: true });
  await mkdir(join(vault, "preferences"), { recursive: true });
  for (const r of rels) await writeFile(join(next, r), "GENERATED\n");
  const own = "OWNER NOTE\n";
  await writeFile(join(vault, rels[0]!), own);
  const target = join(auto, "elsewhere.md");
  await writeFile(target, own);
  await symlink(target, join(vault, rels[1]!));
  execFileSync("/usr/bin/mkfifo", [join(vault, rels[2]!)]);
  await writeFile(join(vault, rels[3]!), "x".repeat(NOTE_MAX_BYTES + 1)); // bajt ponad limit notatki
  const v = new Vault({ autopilotDir: auto, collection: {} as never, model: (async () => ({})) as never });
  await chmod(join(vault, rels[0]!), 0o000);
  let r;
  try { r = await v.apply(); } finally { await chmod(join(vault, rels[0]!), 0o600); }
  try {
    assert.equal(readFileSync(join(vault, rels[0]!), "utf8"), own, "nieczytelna ręczna notatka nietknięta");
    assert.equal(readFileSync(target, "utf8"), own, "cel dowiązania nietknięty");
    assert.ok(statSync(join(vault, rels[3]!)).size === NOTE_MAX_BYTES + 1, "plik ponad limit nietknięty");
    assert.equal(readFileSync(join(vault, rels[4]!), "utf8"), "GENERATED\n", "nowa notatka zapisana");
    assert.equal(r.applied, 1);
    assert.deepEqual([...(r as { unreadable?: string[] }).unreadable ?? []].sort(), rels.slice(0, 4).sort());
    assert.ok(existsSync(join(next, rels[0]!)), "zbudowane notatki czekają na następne apply");
    const st = await v.status() as { pending?: { added: number; kept: number } };
    assert.equal(st.pending?.added, 0, "nieczytelne nie liczą się jako nowe");
  } finally { rmSync(auto, { recursive: true, force: true }); }
});

test("vault: Delete, gdy vault jest dowiązaniem, którego nie da się usunąć — błąd delete-failed, dowiązanie i cel zostają", async () => {
  const { chmod, symlink } = await import("node:fs/promises");
  const auto = mkdtempSync(join(tmpdir(), "mo-vault-del-link-"));
  const target = mkdtempSync(join(tmpdir(), "mo-vault-del-link-target-"));
  const dir = join(auto, "vault");
  writeFileSync(join(target, "START.md"), "# Private note\n");
  await symlink(target, dir);
  const v = new Vault({ autopilotDir: auto, collection: {} as never, model: (async () => ({})) as never });
  await chmod(auto, 0o500); // katalog nadrzędny bez prawa zapisu: unlink się nie uda
  try {
    await assert.rejects(v.remove({ confirm: true, notes: true }), (e: unknown) => e instanceof VaultError && e.status === 500 && e.code === "delete-failed");
  } finally { await chmod(auto, 0o700); }
  try {
    assert.ok(lstatSync(dir).isSymbolicLink(), "dowiązanie zostaje");
    assert.equal(readFileSync(join(target, "START.md"), "utf8"), "# Private note\n", "cel nietknięty");
    assert.deepEqual(await v.remove({ confirm: true, notes: true }), { notes: true, work: null });
    assert.ok(!existsSync(dir) && existsSync(join(target, "START.md")), "po naprawie znika samo dowiązanie");
  } finally { rmSync(auto, { recursive: true, force: true }); rmSync(target, { recursive: true, force: true }); }
});
