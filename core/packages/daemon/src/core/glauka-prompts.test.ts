/** Agent Gallery 2B: czytniki źródeł, zbiór promptów, okno Recent — na ZMYŚLONYCH sesjach z `scripts/gen-galeria-sesje.mjs`
 *  (piaskownica w tmp). Zero prawdziwych sesji, zero modelu. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { generate } from "../../scripts/gen-galeria-sesje.mjs";
import { PromptCollection, PromptsError } from "./glauka-prompts";
import { RecentPrompts, nowBlock, nowBlockFit, windowOf, similarTo, type RecentN } from "./glauka-recent";
import { maskAll } from "./pii-mask";
import { cleanPrompt, claudeProjectDirName, guideDirFor, recognize, replacePastes, projectName, streamLines, looksPrivate, LINE_MAX, type SourceFile } from "./glauka-prompts-sources";
import { OnboardingLearn } from "./onboarding-learn";
import { onboardingRoute } from "./onboarding-routes";
import { Vault } from "./glauka-vault";
import { dummyVaultModel } from "./glauka-vault-model";

function setup() {
  const root = mkdtempSync(join(tmpdir(), "mo-galeria-2b-"));
  const g = generate(root);
  const auto = join(root, "autopilot");
  let size: RecentN = 0;
  const logs: [string, Record<string, unknown> | undefined][] = [];
  const c = new PromptCollection({ autopilotDir: auto, claudeDir: g.claude, codexDir: g.codex, log: (e, f) => logs.push([e, f]),
    onConsent: (on) => { size = on ? 50 : 0; } });
  const r = new RecentPrompts({ collection: c, claudeDir: g.claude, codexDir: g.codex, size: async () => size, setSize: async (n) => { size = n; },
    agentName: (sid) => sid.startsWith("b1b1") ? "Docs" : null });
  return { root, g, c, r, auto, logs, close: () => rmSync(root, { recursive: true, force: true }) };
}
const filesUnder = (d: string): string[] => existsSync(d) ? readdirSync(d, { recursive: true }).map((f) => join(d, String(f))).filter((f) => statSync(f).isFile()) : [];

test("sources: wstrzyknięcia odpadają, wklejka → zastępnik, maskowanie przed zapisem", () => {
  const f: SourceFile = { path: "/x/s.jsonl", kind: "claude-session", src: "claude", size: 0, mtime: 0 };
  const ctx = { file: f, sid: null, cwd: null };
  const rec = (o: unknown) => recognize(Buffer.from(JSON.stringify(o)), ctx);
  assert.deepEqual(rec({ type: "user", message: { content: "<system-reminder>x</system-reminder>" }, timestamp: "2026-11-18T00:00:00Z" }), { injected: true });
  assert.equal(rec({ type: "user", message: { content: [{ type: "tool_result", content: "x" }] }, timestamp: "2026-11-18T00:00:00Z" }), null);
  assert.deepEqual(rec({ type: "user", isMeta: true, message: { content: "hi there" }, timestamp: "2026-11-18T00:00:00Z" }), { injected: true });
  const ok = rec({ type: "user", message: { content: "Fix the bug" }, origin: { kind: "human" }, promptSource: "typed", timestamp: "2026-11-18T00:00:00Z", sessionId: "s1", cwd: "/a/b" });
  assert.ok(ok && "prompt" in ok && ok.prompt.text === "Fix the bug" && ok.prompt.cwd === "/a/b");
  const p = replacePastes(`look:\n\n${"line\n".repeat(50)}\n\nwhy?`);
  assert.equal(p.pasted, 1); assert.match(p.text, /\[Pasted text · 50 lines\]/);
  const c = cleanPrompt("key s" + "k-ant-api03-FAKEfakeFAKEfake0123456789abcdef mail jan.testowy@example.com");
  assert.equal(c.masked.secrets, 1); assert.equal(c.masked.pii, 1);
  assert.ok(!c.text.includes("sk-ant-") && !c.text.includes("example.com"));
  assert.equal(cleanPrompt("/log").kind, "command");
  assert.equal(projectName("/w/modularos/.wt/galeria"), "modularos/galeria");
});

test("streamLines: linia ponad limit pominięta bez składania, kursor na końcu pełnej linii", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-galeria-2b-lines-"));
  try {
    const f = join(root, "a.jsonl");
    appendFileSync(f, "{\"a\":1}\n" + "x".repeat(LINE_MAX + 10) + "\n{\"b\":2}\n{\"c\":");
    const got: string[] = []; const st = { lines: 0, oversize: 0, bytes: 0 };
    const end = await streamLines(f, 0, (l) => { got.push(l.toString()); }, st);
    assert.deepEqual(got, ["{\"a\":1}", "{\"b\":2}"]); assert.equal(st.oversize, 1);
    assert.equal(end, readFileSync(f).length - 5);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("zbiór: przed zgodą bez treści i bez prompts/; po zgodzie liczba = zaszyta, 0 wstrzyknięć, 0 surowych sekretów", async () => {
  const s = setup();
  try {
    const st = await s.c.status() as any;
    assert.equal(st.consent, null); assert.equal(st.collection, null);
    assert.equal(st.sources[0].lines, 13); assert.ok(st.projects.some((p: any) => p.privateHint && p.path === s.g.expected.privatePath));
    await assert.rejects(s.c.start({}), (e: unknown) => e instanceof PromptsError && e.status === 403 && e.code === "no-consent");
    await assert.rejects(s.c.search({}), (e: unknown) => e instanceof PromptsError && e.status === 403);
    await assert.rejects(s.r.get({}), (e: unknown) => e instanceof PromptsError && e.code === "no-consent");
    const sample = await s.c.preview({ excluded: [s.g.expected.privatePath] });
    assert.ok(sample.length > 0 && sample.length <= 20);
    assert.ok(!existsSync(join(s.auto, "prompts")), "podgląd nic nie zapisuje");

    await s.c.setConsent({ sources: { claude: true, codex: true }, excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const pr = s.c.progress() as any;
    assert.equal(pr.job.state, "done");
    const all = await s.c.readAll();
    assert.equal(all.filter((e) => e.kind === "prompt").length, s.g.expected.prompts);
    assert.equal(all.filter((e) => e.kind === "command").length, s.g.expected.commands);
    assert.equal(all.filter((e) => (e.count ?? 1) > 1).length, s.g.expected.duplicatesByText);
    assert.ok(pr.dropped.injected >= 8, `injected=${pr.dropped.injected}`);
    assert.ok(pr.masked.secrets >= 3 && pr.masked.pii >= 3);
    const blob = filesUnder(join(s.auto, "prompts")).map((f) => readFileSync(f, "utf8")).join("\n");
    for (const v of s.g.expected.secrets) assert.ok(!blob.includes(v), "surowa wartość w zbiorze");
    for (const m of s.g.expected.injected) assert.ok(!blob.includes(m), `wstrzyknięcie w zbiorze: ${m}`);
    assert.ok(!blob.includes("Policz mi wydatki"), "wyłączony projekt");
    assert.ok(blob.includes("[Pasted text #1 +80 lines]"), "zastępnik wklejki z historii");
    assert.equal(statSync(join(s.auto, "prompts")).mode & 0o777, 0o700);
    for (const f of filesUnder(join(s.auto, "prompts"))) assert.equal(statSync(f).mode & 0o777, 0o600, f);
    assert.equal(readFileSync(join(s.auto, "prompts", ".gitignore"), "utf8"), "*\n");
    const st2 = await s.c.status() as any;
    assert.equal(st2.collection.prompts, s.g.expected.prompts);
    // dziennik: same liczby
    const logText = JSON.stringify(s.logs);
    assert.ok(!/landing|docs|Fix|pricing|example\.com/.test(logText), logText);
  } finally { s.close(); }
});

test("zbiór: wznawianie kursorami (tylko nowe), szukanie, filtr, usunięcie", async () => {
  const s = setup();
  try {
    await s.c.setConsent({ excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const before = (await s.c.readAll()).length;
    // dopisane: nowy prompt do historii i powtórka starego (duplikat)
    const hist = join(s.g.claude, "history.jsonl");
    appendFileSync(hist, JSON.stringify({ display: "Add a dark mode toggle to the docs header.", timestamp: Date.now(), project: s.g.expected.projects.docs, sessionId: "b1b1b1b1-0000-4000-8000-000000000003" }) + "\n");
    await s.c.start({ mode: "new" }); await s.c.wait();
    const p = s.c.progress() as any;
    assert.equal(p.found, 1, "kursor: przeczytany tylko dopisany wiersz");
    assert.equal((await s.c.readAll()).length, before + 1);
    const r = await s.c.search({ q: "pricing" });
    assert.ok(r.total >= 3 && r.entries.every((e) => /pricing/i.test(e.text)));
    assert.ok(r.entries[0]!.file!.includes("prompts-"));
    const codex = await s.c.search({ src: "codex", kind: "all" });
    assert.ok(codex.total >= 6 && codex.entries.every((e) => e.src === "codex"));
    const page = await s.c.search({ kind: "all", limit: 5 });
    assert.equal(page.entries.length, 5); assert.equal(page.next, "5");
    await assert.rejects(s.c.remove({}), (e: unknown) => e instanceof PromptsError && e.status === 400);
    await s.c.remove({ confirm: true });
    assert.ok(!existsSync(join(s.auto, "prompts")));
    assert.equal(await s.c.consent(), null);
  } finally { s.close(); }
});

test("Recent: 10 / 50 / 100 bez modelu i bez zapisu, grupy, nazwy agentów, komendy osobno, blok NOW, podobieństwo", async () => {
  const s = setup();
  try {
    await s.c.setConsent({ excluded: [s.g.expected.privatePath] });
    const t0 = Date.now();
    const w = await s.r.get({});
    assert.ok(Date.now() - t0 < 1500);
    assert.equal(w.n, 50, "domyślnie po zgodzie: 50");
    assert.ok(!existsSync(join(s.auto, "prompts", "index.json")), "Recent nie zapisuje");
    assert.ok(w.entries.length >= 15 && w.entries.every((e) => e.kind === "prompt" && e.text.length <= 300));
    for (let i = 1; i < w.entries.length; i++) assert.ok(w.entries[i - 1]!.at >= w.entries[i]!.at, "od najnowszych");
    assert.ok(!w.entries.some((e) => /Policz mi/.test(e.text)), "wyłączony projekt");
    assert.ok(!JSON.stringify(w).includes("ghp_FAKE"));
    assert.ok(w.groups.some((g) => g.project === "docs" && g.agent === "Docs"));
    assert.ok(w.groups.some((g) => g.project === "modularos/galeria"), "worktree spoza historii");
    const ten = await s.r.get({ n: 10 });
    assert.equal(ten.entries.length, 10);
    const cmds = await s.r.get({ n: 100, commands: true });
    assert.ok(cmds.entries.some((e) => e.kind === "command"));
    await s.r.set({ n: 0 });
    assert.equal((await s.r.get({})).entries.length, 0);
    const lines = nowBlock(w, Date.now());
    assert.ok(lines.length > 0 && lines.join("\n").length <= 14000 && lines[0]!.startsWith("## "));
    const sim = similarTo("Run the tests again and show me only the failing tests please.", w, Date.now());
    assert.ok(sim && (sim.project === "landing" || sim.project === "docs"));
    assert.equal(similarTo("Completely unrelated sentence about gardening tomatoes outside today.", w, Date.now()), null);
  } finally { s.close(); }
});

test("Recent: blok NOW przy 100 promptach po 300 znaków w 8 grupach — każda grupa ma linię, budżet 14 000, licznik fit", () => {
  const now = Date.now();
  const entries = Array.from({ length: 100 }, (_, i) => ({ id: `e${i}`, at: now - i * 60_000, src: "claude", kind: "prompt", sid: `s${i % 8}`,
    project: `proj-${i % 8}`, text: "x".repeat(300), count: 1 })) as any;
  const w = windowOf(100, entries);
  const { lines, fit } = nowBlockFit(w, now);
  const body = lines.join("\n");
  assert.ok(body.length <= 14000);
  for (let g = 0; g < 8; g++) {
    const i = lines.findIndex((l) => l.startsWith(`## proj-${g} `));
    assert.ok(i >= 0 && lines[i + 1]?.startsWith("- "), `grupa ${g}`);
  }
  assert.ok(fit >= 8 && fit <= 100);
  // Okno 50 z linią 200 znaków przekracza 9 000: wszystkie grupy zostają, reszta jako „… N more not shown”.
  const w50 = windowOf(50, entries.slice(0, 50));
  const r50 = nowBlockFit(w50, now);
  assert.ok(r50.lines.join("\n").length <= 9000 && r50.fit < 50 && r50.fit >= 8);
  for (let g = 0; g < 8; g++) assert.ok(r50.lines.some((l) => l.startsWith(`## proj-${g} `)), `grupa ${g} w oknie 50`);
  assert.equal(r50.lines.at(-1), `… ${50 - r50.fit} more not shown`);
});

// Szlif galerii: 50 zmyślonych postaci sekretów; każda tajna część ma zniknąć i z cleanPrompt, i z maskAll (opinia doradcy).
test("maskowanie: 49 postaci sekretów nie przecieka (klucz publiczny ssh-rsa poza liczeniem)", () => {
  const r = (c: string, n: number) => c.repeat(n);
  // [tekst, tajna część, która nie może zostać]
  const cases: [string, string][] = [
    ["sk-ant-api03-" + r("A", 40), r("A", 40)], ["sk-proj-" + r("b", 40), r("b", 40)], ["ghp_" + r("c", 36), r("c", 36)],
    ["github_pat_" + r("d", 60), r("d", 60)], ["xo" + "xb-123456789012-123456789012-" + r("e", 24), r("e", 24)],
    ["AKIA" + r("F", 16), "AKIA" + r("F", 16)], ["AIza" + r("G", 35), r("G", 35)],
    ["eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0." + r("h", 30), r("h", 30)],
    ["-----BEGIN PRIVATE" + " KEY-----\nMIIfakefake\n-----END PRIVATE KEY-----", "MIIfakefake"],
    ["password=Hunter2xyz!", "Hunter2xyz!"], ["PASSWORD: Zx9!longpass", "Zx9!longpass"],
    ["export OPENAI_API_KEY=sk-" + r("i", 40), r("i", 40)], ["postgres://user:p4ssw0rd@db.example.com/x", "p4ssw0rd"],
    ["https://u:secretpw@host.com", "secretpw"], ["Bearer " + r("j", 40), r("j", 40)], ["sk_live_" + r("k", 30), r("k", 30)],
    ["rk_live_" + r("l", 30), r("l", 30)], ["glpat-" + r("m", 20), r("m", 20)], ["npm_" + r("n", 36), r("n", 36)],
    ["hf_" + r("o", 34), r("o", 34)], ["token: " + r("p", 32), r("p", 32)], ['api_key="' + r("q", 32) + '"', r("q", 32)],
    ["SG." + r("r", 22) + "." + r("s", 43), r("s", 43)], ["haslo: Tajne123!@#", "Tajne123!@#"],
    ["CLOUDFLARE_API_TOKEN=" + r("t", 40), r("t", 40)], ["pk_live_" + r("u", 30), r("u", 30)], ["shpat_" + r("v", 32), r("v", 32)],
    ["shpss_" + r("V", 32), r("V", 32)], ["dop_v1_" + r("w", 64), r("w", 64)], ["AC" + r("0a", 16), r("0a", 16)],
    ["secret: " + r("x", 20), r("x", 20)], ["client_secret=" + r("y", 30), r("y", 30)], ["ya29." + r("z", 50), r("z", 50)],
    ["xapp-1-" + r("A1", 15), r("A1", 15)], ["pass Qw3rty!9", "Qw3rty!9"], ["mongodb+srv://a:b1c2d3e4@c.mongodb.net", "b1c2d3e4"],
    ["redis://:R3dis!pw@cache:6379", "R3dis!pw"], ["re_" + r("C", 30), r("C", 30)], ["lin_api_" + r("D", 40), r("D", 40)],
    ["pplx-" + r("E", 40), r("E", 40)], ["gsk_" + r("F", 50), r("F", 50)], ["AWS_SECRET_ACCESS_KEY=" + r("G", 40), r("G", 40)],
    ["https://hooks.slack.com/services/T000/B000/" + r("H", 24), r("H", 24)], ["TELEGRAM 123456789:" + r("I", 35), r("I", 35)],
    ["sq0atp-" + r("J", 22), r("J", 22)], ["EAAB" + r("K", 80), r("K", 80)], ["key-" + r("L", 32), r("L", 32)],
    ["ntn_" + r("M", 46), r("M", 46)], ["fw_" + r("N", 24), r("N", 24)],
  ];
  assert.equal(cases.length, 49);
  const leaks: string[] = [];
  for (const [text, secret] of cases) {
    for (const [name, f] of [["cleanPrompt", (t: string) => cleanPrompt(t).text], ["maskAll", maskAll]] as const) {
      if (f(`prompt: ${text} end`).includes(secret)) leaks.push(`${name}: ${text.slice(0, 12)}`);
    }
  }
  assert.deepEqual(leaks, []);
  // zwykłe zdania zostają
  assert.equal(maskAll("please pass the tests and re-run key-value store"), "please pass the tests and re-run key-value store");
});

// Szlif galerii #1: zgoda bez listy `excluded` (stara aplikacja, pusty wybór) — projekty wyglądające na prywatne odpadają same.
test("zgoda bez excluded: projekt prywatny daje 0 promptów w prompts/ i 0 w Recent", async () => {
  const s = setup();
  try {
    const c = await s.c.setConsent({ sources: { claude: true, codex: true } });
    assert.ok(c.excluded.includes(s.g.expected.privatePath) && c.privateOff === true);
    const sample = await s.c.preview({});
    assert.ok(!JSON.stringify(sample).includes("Policz mi wydatki"));
    await s.c.start({}); await s.c.wait();
    const blob = filesUnder(join(s.auto, "prompts")).map((f) => readFileSync(f, "utf8")).join("\n");
    assert.ok(!blob.includes("Policz mi wydatki") && !blob.includes("Dopisz notatkę o rozmowie"), "prywatny projekt w zbiorze");
    await s.r.set({ n: 100 });
    const w = JSON.stringify(await s.r.get({ n: 100 }));
    assert.ok(!w.includes("Policz mi wydatki") && !w.includes("Dopisz notatkę o rozmowie"), "prywatny projekt w Recent");
    // jawna pusta lista = świadomy wybór właściciela: wtedy projekt wchodzi
    const c2 = await s.c.setConsent({ excluded: [] });
    assert.equal(c2.privateOff, undefined);
  } finally { s.close(); }
});

test("szlif 13: looksPrivate nie łapie systemowego /private/tmp i /private/var macOS, łapie słowo w ścieżce projektu", () => {
  assert.equal(looksPrivate("/private/tmp/mo-x/work/landing"), false);
  assert.equal(looksPrivate("/private/var/folders/ab/T/work/docs"), false);
  assert.equal(looksPrivate("/private/tmp/mo-x/work/private-notes"), true);
  assert.equal(looksPrivate("/Users/a/Desktop/private-notes"), true);
  assert.equal(looksPrivate("/Users/a/finance/q3"), true);
  assert.equal(looksPrivate("/private"), true);
});

test("zbiór: Stop albo błąd w trakcie pełnego odświeżania (mode all) zostawia poprzedni zbiór nietknięty; udane podmienia całość", async () => {
  const { mkdirSync, rmdirSync, writeFileSync } = await import("node:fs");
  const s = setup();
  try {
    await s.c.setConsent({ excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const dir = join(s.auto, "prompts");
    const snap = () => Object.fromEntries(readdirSync(dir).filter((f) => /^prompts-|^index\.json$/.test(f)).sort().map((f) => [f, readFileSync(join(dir, f), "utf8")]));
    const before = snap();
    const n = (await s.c.readAll()).length;
    assert.ok(n > 0);
    // Stop zaraz po starcie (przycisk Stop).
    await s.c.start({ mode: "all" });
    s.c.cancel();
    await s.c.wait();
    assert.equal((s.c.progress() as any).job.state, "cancelled");
    assert.deepEqual(snap(), before, "Stop nie zmienia zbioru ani index.json");
    // Błąd zapisu w połowie (plik pomocniczy katalogu nie daje się zapisać).
    rmSync(join(dir, ".metadata_never_index"), { force: true });
    mkdirSync(join(dir, ".metadata_never_index"));
    await s.c.start({ mode: "all" }); await s.c.wait();
    assert.equal((s.c.progress() as any).job.state, "failed");
    assert.deepEqual(snap(), before, "błąd nie zmienia zbioru ani index.json");
    assert.deepEqual(readdirSync(dir).filter((f) => f.startsWith(".next")), [], "bez porzuconego zbioru roboczego");
    rmdirSync(join(dir, ".metadata_never_index"));
    // Pełne odświeżanie do końca: zbiór podmieniony w całości, stary miesiąc spoza nowego zbioru znika.
    writeFileSync(join(dir, "prompts-1999-01.jsonl"), JSON.stringify({ at: 915_148_800_000, src: "claude", project: "old", sid: "x", kind: "prompt", text: "old", chars: 3, h: "old" }) + "\n");
    await s.c.start({ mode: "all" }); await s.c.wait();
    assert.equal((s.c.progress() as any).job.state, "done");
    assert.equal((await s.c.readAll()).length, n);
    assert.ok(!existsSync(join(dir, "prompts-1999-01.jsonl")));
  } finally { s.close(); }
});

test("zbiór: błąd albo Stop w trakcie zapisu zbioru roboczego pełnego odświeżania zostawia poprzedni zbiór; bez porzuconego .next-*", async () => {
  const { writeFileSync } = await import("node:fs");
  const s = setup();
  try {
    await s.c.setConsent({ excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const dir = join(s.auto, "prompts");
    // Poprzedni zbiór różni się od tego, który zbuduje pełne odświeżanie: każdy miesiąc ma wpis dopisany ręcznie, jest też miesiąc spoza nowego zbioru.
    for (const f of readdirSync(dir).filter((n) => /^prompts-.*\.jsonl$/.test(n))) {
      const first = JSON.parse(readFileSync(join(dir, f), "utf8").split("\n")[0]!);
      appendFileSync(join(dir, f), JSON.stringify({ ...first, text: "earlier entry", h: `earlier-${f}` }) + "\n");
    }
    writeFileSync(join(dir, "prompts-1999-01.jsonl"), JSON.stringify({ at: 915_148_800_000, src: "claude", project: "old", sid: "x", kind: "prompt", text: "old", chars: 3, h: "old" }) + "\n");
    const snap = () => Object.fromEntries(readdirSync(dir).filter((f) => /^prompts-|^index\.json$/.test(f)).sort().map((f) => [f, readFileSync(join(dir, f), "utf8")]));
    const before = snap();
    let writes = 0;
    let onWrite: (c: PromptCollection) => void = () => undefined;
    const c: PromptCollection = new PromptCollection({ autopilotDir: s.auto, claudeDir: s.g.claude, codexDir: s.g.codex,
      onStageWrite: () => { writes++; onWrite(c); } });
    // Błąd przy zapisie drugiego pliku: pierwszy jest już zapisany.
    onWrite = () => { if (writes === 2) throw Object.assign(new Error("disk"), { code: "EIO" }); };
    await c.start({ mode: "all" }); await c.wait();
    assert.ok(writes >= 2);
    assert.equal((c.progress() as any).job.state, "failed");
    assert.deepEqual(snap(), before, "błąd w połowie zapisu nie zmienia zbioru ani index.json");
    assert.deepEqual(readdirSync(dir).filter((f) => f.startsWith(".next")), [], "bez porzuconego zbioru roboczego");
    // Stop w trakcie zapisu: wyjście przed podmianą, stan „cancelled”.
    writes = 0;
    onWrite = (col) => { if (writes === 1) col.cancel(); };
    await c.start({ mode: "all" }); await c.wait();
    assert.equal((c.progress() as any).job.state, "cancelled");
    assert.deepEqual(snap(), before, "Stop przed podmianą nie zmienia zbioru");
    assert.deepEqual(readdirSync(dir).filter((f) => f.startsWith(".next")), []);
    // Bez przeszkód: podmiana całości, stan „done”.
    onWrite = () => undefined;
    await c.start({ mode: "all" }); await c.wait();
    assert.equal((c.progress() as any).job.state, "done");
    assert.ok(!existsSync(join(dir, "prompts-1999-01.jsonl")));
    assert.ok(!(await c.readAll()).some((e) => e.text === "earlier entry"));
  } finally { s.close(); }
});

/** Rozmowa z przewodnikiem w `<dom>/modularOS-guide`: zapis sesji z tekstem-kanarkiem i wpisy historii z tym folderem. */
function guideChat(claudeDir: string, now: number): { canary: string; dir: string } {
  const dir = guideDirFor(claudeDir);
  const canary = "Guide canary: help me set up modularOS please";
  const sid = "9a9a9a9a-0000-4000-8000-000000000009";
  const pd = join(claudeDir, "projects", claudeProjectDirName(dir));
  mkdirSync(pd, { recursive: true });
  const at = new Date(now - 60_000).toISOString();
  writeFileSync(join(pd, `${sid}.jsonl`), JSON.stringify({ type: "user", message: { role: "user", content: canary }, origin: { kind: "human" },
    promptSource: "typed", timestamp: at, cwd: dir, sessionId: sid, uuid: "u-guide" }) + "\n");
  appendFileSync(join(claudeDir, "history.jsonl"), JSON.stringify({ display: canary, pastedContents: {}, timestamp: now - 60_000, project: dir, sessionId: sid }) + "\n");
  appendFileSync(join(claudeDir, "history.jsonl"), JSON.stringify({ display: "/modularos-guide Hi!", pastedContents: {}, timestamp: now - 50_000, project: dir, sessionId: sid }) + "\n");
  return { canary, dir };
}

function learnOver(root: string, claudeDir: string, codexDir: string) {
  const auto = join(root, "autopilot");
  const c = new PromptCollection({ autopilotDir: auto, claudeDir, codexDir });
  const vault = new Vault({ autopilotDir: auto, collection: c, model: async (req) => dummyVaultModel(req) });
  const learn = new OnboardingLearn({ autopilotDir: auto, prompts: c, vault, advisors: async () => ({ enabled: 0, total: 0 }), claudeAvailable: () => true });
  return { c, learn, auto };
}

test("przewodnik: świeża instalacja z samą rozmową przewodnika = nic do czytania (bez liczb tej rozmowy i bez zgody)", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-galeria-guide-"));
  try {
    const claude = join(root, "home", ".claude"), codex = join(root, "home", ".codex");
    mkdirSync(join(claude, "projects"), { recursive: true });
    const g = guideChat(claude, Date.now());
    const { c, learn, auto } = learnOver(root, claude, codex);
    const st = await c.status() as any;
    assert.equal(st.sources[0].files, 0, "ani historia, ani zapis sesji przewodnika nie są plikami do czytania");
    assert.equal(st.sources[0].bytes, 0);
    assert.equal(st.sources[0].lines, 0);
    assert.deepEqual(st.projects, [], "folder przewodnika nie jest projektem");
    const pv = (await onboardingRoute(learn, { op: "learn-preview" })).body as any;
    assert.equal(pv.empty, true, "ekran mówi „nothing to read yet” i nie pokazuje zgody");
    assert.equal(pv.historyLines, 0);
    assert.deepEqual(pv.projects, []);
    assert.ok(!JSON.stringify(pv).includes(g.dir) && !JSON.stringify(pv).includes("modularOS-guide"));
    assert.ok(!JSON.stringify(pv).includes(g.canary), "tekst rozmowy nie wychodzi");
    assert.ok(!existsSync(join(auto, "prompts")), "podgląd niczego nie zapisuje");
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("przewodnik: obok prawdziwej pracy liczby bez rozmowy przewodnika, a odczyt po zgodzie jej nie zbiera", async () => {
  const s = setup();
  try {
    const before = await s.c.status() as any;
    const g = guideChat(s.g.claude, Date.now());
    const st = await s.c.status() as any;
    assert.equal(st.sources[0].files, before.sources[0].files, "zapis sesji przewodnika nie jest liczony");
    assert.equal(st.sources[0].lines, before.sources[0].lines, "wpisy historii przewodnika nie są liczone");
    assert.deepEqual(st.projects, before.projects, "folder przewodnika nie jest projektem");
    const sample = await s.c.preview({ excluded: [s.g.expected.privatePath] });
    assert.ok(sample.length > 0 && !sample.some((e) => e.text.includes("Guide canary")), "podgląd bez rozmowy przewodnika");
    await s.c.setConsent({ sources: { claude: true, codex: true }, excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const all = await s.c.readAll();
    assert.equal(all.filter((e) => e.kind === "prompt").length, s.g.expected.prompts, "zbiór jak bez przewodnika");
    assert.ok(!all.some((e) => e.text.includes("Guide canary") || e.text.includes("modularos-guide")), "rozmowa przewodnika nie trafia do zbioru");
    const blob = filesUnder(join(s.auto, "prompts")).map((f) => readFileSync(f, "utf8")).join("\n");
    assert.ok(!blob.includes(g.canary));
  } finally { s.close(); }
});

test("przewodnik: okno Recent (i szkice z niego) bez rozmowy przewodnika: historia, zapis sesji, rollout i żywy dziennik", async () => {
  const s = setup();
  try {
    const now = Date.now();
    const g = guideChat(s.g.claude, now);
    // Rollout Codexa w folderze przewodnika (świeży).
    const rd = join(s.g.codex, "sessions", "2026", "11", "29");
    mkdirSync(rd, { recursive: true });
    writeFileSync(join(rd, "rollout-guide.jsonl"), [
      JSON.stringify({ timestamp: new Date(now - 40_000).toISOString(), type: "session_meta", payload: { id: "7b7b7b7b-0000-4000-8000-000000000007", cwd: g.dir } }),
      JSON.stringify({ timestamp: new Date(now - 40_000).toISOString(), type: "response_item", payload: { type: "message", role: "user", content: [{ type: "input_text", text: `${g.canary} codex` }] } }),
    ].join("\n") + "\n");
    const guideSid = "9a9a9a9a-0000-4000-8000-000000000009";
    const live = async () => [
      { at: now - 30_000, sid: guideSid, agent: "Guide", project: "Guide", text: `${g.canary} live` },
      { at: now - 20_000, sid: "5c5c5c5c-0000-4000-8000-000000000005", agent: "Guide", project: "modularOS-guide", text: `${g.canary} by name` },
      { at: now - 10_000, sid: "6d6d6d6d-0000-4000-8000-000000000006", agent: "Docs", project: "docs", text: "Live work canary" },
    ];
    let size: RecentN = 100;
    const r = new RecentPrompts({ collection: s.c, claudeDir: s.g.claude, codexDir: s.g.codex, size: async () => size, setSize: async (n) => { size = n; }, live });
    await s.c.setConsent({ sources: { claude: true, codex: true }, excluded: [s.g.expected.privatePath] });
    const w = await r.get({ n: 100, commands: true });
    const blob = JSON.stringify(w);
    assert.ok(w.entries.length > 0);
    assert.ok(!blob.includes("Guide canary"), "nic z rozmowy przewodnika");
    assert.ok(!blob.includes("/modularos-guide"), "polecenie startu przewodnika z historii też nie");
    assert.ok(!w.entries.some((e) => e.project === "modularOS-guide"));
    assert.ok(w.entries.some((e) => e.text === "Live work canary"), "żywy dziennik innej sesji zostaje");
  } finally { s.close(); }
});

test("przewodnik: projekt o podobnej nazwie (ten sam katalog zapisów) jest liczony i czytany; podfolder przewodnika nie", async () => {
  const s = setup();
  try {
    const now = Date.now();
    const before = await s.c.status() as any;
    const g = guideChat(s.g.claude, now);
    const home = join(s.g.claude, "..");
    const write = (cwd: string, sid: string, text: string, first?: unknown) => {
      const pd = join(s.g.claude, "projects", claudeProjectDirName(cwd));
      mkdirSync(pd, { recursive: true });
      const lines = [...(first ? [JSON.stringify(first)] : []), JSON.stringify({ type: "user", message: { role: "user", content: text },
        origin: { kind: "human" }, promptSource: "typed", timestamp: new Date(now - 30_000).toISOString(), cwd, sessionId: sid, uuid: `u-${sid}` })];
      writeFileSync(join(pd, `${sid}.jsonl`), lines.join("\n") + "\n");
    };
    // Ten sam katalog zapisów co przewodnik: kropka, podkreślnik, spacja.
    write(join(home, "modularOS.guide"), "1e1e1e1e-0000-4000-8000-000000000001", "Dot project canary: fix the build");
    write(join(home, "modularOS_guide"), "2e2e2e2e-0000-4000-8000-000000000002", "Underscore project canary: add a test",
      { type: "file-history-snapshot", messageId: "m1", snapshot: {} });
    write(join(home, "modularOS guide"), "3e3e3e3e-0000-4000-8000-000000000003", "Space project canary: write docs");
    // Podfolder przewodnika i folder o dłuższej nazwie.
    write(join(g.dir, "sub"), "4e4e4e4e-0000-4000-8000-000000000004", "Guide sub canary: nothing here");
    write(join(home, "modularOS-guide-old"), "5e5e5e5e-0000-4000-8000-000000000005", "Old project canary: keep me");
    const st = await s.c.status() as any;
    assert.equal(st.sources[0].files, before.sources[0].files + 4, "trzy projekty o podobnej nazwie i dłuższa nazwa liczone; przewodnik i jego podfolder nie");
    await s.c.setConsent({ sources: { claude: true, codex: true }, excluded: [s.g.expected.privatePath] });
    await s.c.start({}); await s.c.wait();
    const texts = (await s.c.readAll()).map((e) => e.text).join("\n");
    for (const c of ["Dot project canary", "Underscore project canary", "Space project canary", "Old project canary"]) assert.ok(texts.includes(c), c);
    assert.ok(!texts.includes("Guide canary") && !texts.includes("Guide sub canary"), "rozmowa przewodnika i jego podfolderu poza zbiorem");
  } finally { s.close(); }
});
