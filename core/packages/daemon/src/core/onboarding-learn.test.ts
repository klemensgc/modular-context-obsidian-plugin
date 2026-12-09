/** Onboarding 2 (plan §3): krok Learn nad zbiorem i vaultem galerii. Wyłącznie ZMYŚLONE sesje (gen-galeria-sesje.mjs)
 *  w /private/tmp/mo-onb-*, atrapa modelu (dummyVaultModel) — zero `claude -p`, zero odczytu prawdziwego ~/.claude. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { generate } from "../../scripts/gen-galeria-sesje.mjs";
import { PromptCollection } from "./glauka-prompts";
import { Vault } from "./glauka-vault";
import { dummyVaultModel, type VaultModelRequest } from "./glauka-vault-model";
import { OnboardingLearn, pickNotes, recentGroups, learnErrorCode, type LearnPrompts } from "./onboarding-learn";
import { onboardingRoute } from "./onboarding-routes";

const TMP = existsSync("/private/tmp") ? "/private/tmp" : "/tmp";
/** Metody PromptCollection, które dotykają katalogów źródeł (stat/readdir/open w ~/.claude, ~/.codex). */
const SOURCE_TOUCHING = new Set(["status", "sourceFiles", "preview", "start", "search"]);

function setup(opts: { big?: number; claude?: boolean; model?: (req: VaultModelRequest) => Promise<unknown> } = {}) {
  const root = realpathSync(mkdtempSync(join(TMP, "mo-onb-learn-")));
  const g = generate(root, opts.big ? { bigMb: opts.big } : {});
  const auto = join(root, "autopilot");
  const real = new PromptCollection({ autopilotDir: auto, claudeDir: g.claude, codexDir: g.codex });
  const touches: string[] = [];
  const prompts = new Proxy(real, { get(t, k, r) { const v = Reflect.get(t, k, r); if (typeof v === "function") { return (...a: unknown[]) => { if (SOURCE_TOUCHING.has(String(k))) touches.push(String(k)); return (v as (...x: unknown[]) => unknown).apply(t, a); }; } return v; } }) as unknown as LearnPrompts;
  const calls: VaultModelRequest[] = [];
  const vault = new Vault({ autopilotDir: auto, collection: real, model: async (req) => { calls.push(req); return opts.model ? opts.model(req) : dummyVaultModel(req); } });
  const logs: string[] = [];
  const make = () => new OnboardingLearn({ autopilotDir: auto, prompts, vault, advisors: async () => ({ enabled: 0, total: 3 }), claudeAvailable: () => opts.claude !== false,
    glaukaUsed: async () => false, notesPaths: () => ({ vault: vault.dir, prompts: real.dir }), log: (e, f) => logs.push(e + " " + JSON.stringify(f ?? {})) });
  const learn = make();
  const settle = async () => { await real.wait(); await vault.wait(); };
  return { root, g, auto, real, vault, learn, make, touches, calls, logs, settle, close: () => rmSync(root, { recursive: true, force: true }) };
}
/** Piaskownica leży pod /private/tmp, a heurystyka galerii uznaje „private” w ścieżce za prywatne — więc w testach
 *  wyłączamy jawnie tylko zmyślony projekt prywatny (jak użytkownik na ekranie zgody). */
const ex = (s: { g: { expected: { privatePath: string } } }) => ({ excluded: [s.g.expected.privatePath] });
const texts = (g: { expected: { texts: string[] } }) => g.expected.texts.filter((t) => t.length > 12);

test("status przed zgodą: zero dotknięć katalogów źródeł, zero plików, zero modelu", async () => {
  const s = setup();
  try {
    for (let i = 0; i < 3; i++) {
      const st = await s.learn.status() as any;
      assert.equal(st.ok, true); assert.equal(st.v, 1);
      assert.equal(st.learn.phase, "idle"); assert.equal(st.learn.consented, false);
      assert.deepEqual(st.advisors, { enabled: 0, total: 3 }); assert.equal(st.claude.available, true); assert.equal(st.glauka.used, false);
      assert.equal(st.learn.collection, undefined); assert.equal(st.learn.recent, undefined);
    }
    assert.deepEqual(s.touches, []);
    assert.equal(s.calls.length, 0);
    assert.ok(!existsSync(join(s.auto, "prompts"))); assert.ok(!existsSync(join(s.auto, "onboarding.json")));
  } finally { s.close(); }
});

test("pełna droga: preview → read → read → build (pierwsza = auto-zapis) → learned → seen; bez tekstu promptów w status", async () => {
  const s = setup();
  try {
    const pv = await s.learn.preview() as any;
    assert.equal(pv.empty, false);
    assert.deepEqual(pv.sources.map((x: any) => x.id), ["claude", "codex"]);
    assert.ok(pv.sources.every((x: any) => x.files > 0 && x.bytes > 0));
    assert.ok(pv.historyLines > 0); assert.ok(typeof pv.oldest === "number" && pv.newest >= pv.oldest);
    assert.ok(pv.projects.some((p: any) => p.privateHint), "projekt prywatny oznaczony");
    assert.equal(s.calls.length, 0);
    for (const t of texts(s.g)) assert.ok(!JSON.stringify(pv).toLowerCase().includes(t), "preview bez treści");

    await onboardingRoute(s.learn, { op: "learn-read", ...ex(s) });
    await s.settle();
    const r = await s.learn.status() as any;
    assert.equal(r.learn.phase, "read"); assert.equal(r.learn.consented, true);
    assert.ok(r.learn.collection.prompts > 0); assert.ok(r.learn.collection.projects >= 1);
    assert.ok(r.learn.recent.length <= 3 && r.learn.recent.length > 0);
    for (const g of r.learn.recent) assert.deepEqual(Object.keys(g).sort(), ["agent", "count", "lastAt", "project", "src"]);
    assert.ok(!r.learn.recent.some((g: any) => /notatki/.test(g.project)), "projekt prywatny pominięty");
    assert.ok(r.learn.collection.projects >= 2);
    const plan = await s.vault.plan({ scope: "all" }) as any;
    assert.equal(r.learn.plan.all.calls, plan.calls); assert.equal(r.learn.plan.all.prompts, plan.prompts);
    assert.equal(s.calls.length, 0, "model dopiero po drugiej zgodzie");
    const json = JSON.stringify(r).toLowerCase();
    for (const t of texts(s.g)) assert.ok(!json.includes(t), "status bez treści promptu");

    await s.learn.build({ scope: "all" }); // automat (Agent Gallery / wcześniejsza wersja); trasa onboardingu = 410
    await s.settle();
    const l = await s.learn.status() as any;
    assert.equal(l.learn.phase, "learned");
    assert.equal(l.learn.vault.exists, true); assert.equal(l.learn.vault.pending, 0, "pierwsza budowa wchodzi sama");
    assert.ok(s.calls.length > 0 && s.calls.length <= plan.calls, "wywołania w granicy planu");
    assert.ok(l.learn.learned.notes.length >= 1 && l.learn.learned.notes.length <= 4);
    assert.ok(l.learn.learned.topProjects.length >= 1 && l.learn.learned.topProjects.length <= 3);
    assert.equal(l.learn.learned.seen, false);
    assert.equal((await onboardingRoute(s.learn, { op: "learn-seen" })).body.learn && (await s.learn.status() as any).learn.learned.seen, true);

    // druga budowa: vault istnieje → wynik czeka na „Apply”, nic nie nadpisane
    await s.learn.build({ scope: "all" });
    await s.settle();
    const l2 = await s.learn.status() as any;
    assert.equal(l2.learn.phase, "learned");
    assert.ok(l2.learn.vault.pending >= 0);
    const intent = JSON.parse(readFileSync(join(s.auto, "onboarding.json"), "utf8"));
    assert.equal(intent.run, null); assert.notEqual(intent.autoApply, true);
    assert.equal((statSync(join(s.auto, "onboarding.json")).mode & 0o777), 0o600);
    assert.ok(!JSON.stringify(intent).includes("/"), "zamiar bez ścieżek");
    for (const line of s.logs) for (const t of texts(s.g)) assert.ok(!line.toLowerCase().includes(t), "dziennik bez treści");
  } finally { s.close(); }
});

test("druga budowa po ręcznej edycji notatki nie nadpisuje jej", async () => {
  const s = setup();
  try {
    await s.learn.read(ex(s)); await s.settle();
    await s.learn.build({ scope: "all" }); await s.settle(); await s.learn.status();
    const f = (await s.vault.list())[0]!;
    writeFileSync(f.path, readFileSync(f.path, "utf8") + "\nmy own line\n");
    await s.learn.build({ scope: "all" }); await s.settle(); await s.learn.status();
    assert.ok(readFileSync(f.path, "utf8").includes("my own line"));
  } finally { s.close(); }
});

test("stop w odczycie: stan „stopped”, zamiar skasowany, resume nic nie rusza", async () => {
  const s = setup({ big: 4 });
  try {
    await s.learn.read(ex(s));
    await onboardingRoute(s.learn, { op: "learn-stop" });
    const st = await s.learn.status() as any;
    assert.ok(st.learn.phase === "stopped" || st.learn.phase === "read", st.learn.phase);
    const intent = JSON.parse(readFileSync(join(s.auto, "onboarding.json"), "utf8"));
    assert.equal(intent.run, null); assert.equal(intent.stopped, true);
    assert.equal(await s.make().resume(), "none");
    assert.equal(s.real.isBusy(), false);
  } finally { s.close(); }
});

test("restart usługi w połowie budowy: resume rusza od następnej partii, wywołań nie więcej niż w planie", async () => {
  let n = 0, kill = true;
  const s = setup({ model: async (req) => { n++; if (kill && n === 2) { kill = false; throw new Error("killed"); } return dummyVaultModel(req); } });
  try {
    await s.learn.read(ex(s)); await s.settle();
    const plan = await s.vault.plan({ scope: "all" }) as any;
    await s.learn.build({ scope: "all" }); await s.settle();
    const failed = await s.learn.status() as any;
    assert.equal(failed.learn.phase, "failed"); assert.equal(failed.learn.error.code, "no-answer");
    // restart: zamiar build wraca na dysk, nowy obiekt usługi (nowy Vault = czysty stan w pamięci)
    writeFileSync(join(s.auto, "onboarding.json"), JSON.stringify({ v: 1, run: "build", scope: "all", autoApply: true }));
    const v2 = new Vault({ autopilotDir: s.auto, collection: s.real, model: async (req) => { n++; return dummyVaultModel(req); } });
    const l2 = new OnboardingLearn({ autopilotDir: s.auto, prompts: s.real, vault: v2, advisors: async () => ({ enabled: 0, total: 3 }), claudeAvailable: () => true, glaukaUsed: async () => false });
    const before = n;
    assert.equal(await l2.resume(), "build");
    await v2.wait();
    const l = await l2.status() as any;
    assert.equal(l.learn.phase, "learned");
    assert.ok(n - before < plan.calls, `wznowienie nie zaczyna od zera (${n - before} < ${plan.calls})`);
    assert.ok(n <= plan.calls + 1);
  } finally { s.close(); }
});

test("restart w połowie odczytu: resume dociąga zbiór", async () => {
  const s = setup();
  try {
    await s.real.setConsent(ex(s));
    writeFileSync(join(s.auto, "onboarding.json"), JSON.stringify({ v: 1, run: "read" }));
    assert.equal(await s.learn.resume(), "read");
    await s.settle();
    assert.equal((await s.learn.status() as any).learn.phase, "read");
  } finally { s.close(); }
});

test("resume bez zgody = nic; delete czyści zbiór, vault i zamiar", async () => {
  const s = setup();
  try {
    await s.learn.read(ex(s)); await s.settle();
    await s.learn.build({ scope: "all" }); await s.settle(); await s.learn.status();
    const d = await onboardingRoute(s.learn, { op: "learn-delete" });
    assert.equal(d.status, 200); assert.equal((d.body.learn as any).phase, "idle"); assert.equal((d.body.learn as any).consented, false);
    assert.ok(!existsSync(join(s.auto, "prompts"))); assert.ok(!existsSync(join(s.auto, "vault"))); assert.ok(!existsSync(join(s.auto, "onboarding.json")));
    writeFileSync(join(s.auto, "onboarding.json"), JSON.stringify({ v: 1, run: "build", scope: "30d" }));
    assert.equal(await s.learn.resume(), "none");
  } finally { s.close(); }
});

test("trasa learn-build = 410 moved i niczego nie uruchamia; build bez Claude = no-claude, bez zbioru = no-collection; złe op = 400", async () => {
  const s = setup({ claude: false });
  try {
    assert.deepEqual((await onboardingRoute(s.learn, { op: "learn-build" })).body, { ok: false, error: "moved" });
    await assert.rejects(s.learn.build({}), (e: any) => e.code === "no-claude");
    const s2 = setup();
    try {
      const r = await onboardingRoute(s2.learn, { op: "learn-build", scope: "all" });
      assert.equal(r.status, 410); assert.equal(r.body.error, "moved");
      await assert.rejects(s2.learn.build({}), (e: any) => e.status === 409 && e.code === "no-collection");
      assert.equal((await onboardingRoute(s2.learn, { op: "nope" })).status, 400);
      assert.equal((await onboardingRoute(s2.learn, {})).status, 400);
      assert.equal((await onboardingRoute(s2.learn, { op: "learn-read", excluded: "x" })).status, 400);
      assert.deepEqual(s2.touches, []);
    } finally { s2.close(); }
    assert.equal(s.calls.length, 0);
  } finally { s.close(); }
});

test("duża historia (8 MB śmieci narzędzi): preview bez czytania treści, odczyt kończy się", async () => {
  const s = setup({ big: 8 });
  try {
    const pv = await s.learn.preview() as any;
    assert.ok(pv.sources[0].bytes + pv.sources[1].bytes > 8 * 1024 * 1024);
    await s.learn.read(ex(s)); await s.settle();
    assert.equal((await s.learn.status() as any).learn.phase, "read");
  } finally { s.close(); }
});

test("pickNotes: preferencje high, najnowsza decyzja, największy temat; ≤ 4", async () => {
  const f = (rel: string, type: any, title: string, extra: any = {}) => ({ path: "/x/" + rel, rel, type, title, bytes: 10, edited: false, mtime: 0, ...extra });
  const files = [f("p/a.md", "preference", "Keep prompts short", { confidence: "high" }), f("p/b.md", "preference", "Ask before push", { confidence: "high" }),
    f("p/c.md", "preference", "Low one", { confidence: "low" }), f("d/1.md", "decision", "Old"), f("d/2.md", "decision", "New"),
    f("t/x.md", "topic", "Small"), f("t/y.md", "topic", "Big", { bytes: 900 })];
  const dates: Record<string, string> = { "d/1.md": "date: 2026-10-01", "d/2.md": "date: 2026-11-12" };
  const n = await pickNotes(files as any, async (rel) => dates[rel] ?? "");
  assert.deepEqual(n.map((x) => x.title), ["Ask before push", "Keep prompts short", "New", "Big"]);
  assert.equal(n[2]!.date, "2026-11-12"); assert.equal(n[0]!.confidence, "high");
  assert.equal(recentGroups([]).length, 0);
  assert.equal(learnErrorCode("model-failed", "build"), "no-answer");
  assert.equal(learnErrorCode("x", "read"), "read-failed");
});

test("Glauka: znacznik pierwszego zdania przeżywa stop i delete, bez dotykania źródeł", async () => {
  const s = setup();
  try {
    assert.equal((await s.learn.status() as any).glauka.used, false);
    await s.learn.markGlaukaUsed();
    assert.equal((await s.learn.status() as any).glauka.used, true);
    await s.learn.stop(); assert.equal((await s.learn.status() as any).glauka.used, true);
    await s.learn.remove(); assert.equal((await s.learn.status() as any).glauka.used, true);
    assert.deepEqual(s.touches, []);
  } finally { s.close(); }
});

test("Learn w Terminalu: po odczycie status niesie ścieżki skilla; sam _schema.md ≠ „learned”; pierwsza notatka = „learned” bez modelu", async () => {
  const s = setup();
  try {
    await s.learn.read(ex(s)); await s.settle();
    let st = await s.learn.status() as any;
    assert.equal(st.learn.phase, "read");
    assert.deepEqual(st.learn.notes, { vault: s.vault.dir, prompts: s.real.dir });
    mkdirSync(s.vault.dir, { recursive: true });
    writeFileSync(join(s.vault.dir, "_schema.md"), "# Vault contract\n");
    writeFileSync(join(s.vault.dir, "START.md"), "# START\n");
    st = await s.learn.status() as any;
    assert.equal(st.learn.phase, "read", "kontrakt i indeks bez notatek to jeszcze nie wynik");
    mkdirSync(join(s.vault.dir, "preferences"), { recursive: true });
    writeFileSync(join(s.vault.dir, "preferences", "plan-first.md"), "---\ntitle: Plan first\ntype: preference\nconfidence: high\n---\n\n## State\n\nPlan first.\n\n## Log\n\n- 2026-11-18: written with the owner.\n");
    st = await s.learn.status() as any;
    assert.equal(st.learn.phase, "learned");
    assert.equal(st.learn.learned.notes[0].title, "Plan first");
    assert.equal(s.calls.length, 0, "zero wywołań modelu");
  } finally { s.close(); }
});
