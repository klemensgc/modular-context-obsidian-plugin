// T-GLAUKA-EVAL-DNI (WP-GLAUKA-ROZMOWA, rewizja 17.11): drugi zestaw demo (inny niż api-glauka.json) — środa 2031-03-12 16:45,
// sześciu agentów (dwóch o nazwie Docs w projektach api i web), wczorajsze prompty tych samych agentów, pusty poniedziałek
// z zapisanym pokryciem. 15 pytań na PRAWDZIWYM `claude -p` w czterech wątkach. Łapie pomylenie dni w logu agenta (B1),
// odpowiedź tylko jedną opcją, „shipped” przy otwartym PR i dopytanie przy powtórzonej nazwie. Ocena ręczna (wypis na stdout).
// Nie w CI. Użycie (z packages/daemon): node scripts/t-glauka-eval-dni.mjs <wynik.json>
import { build } from 'esbuild';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const OUT = process.argv[2];
const bin = execFileSync('/bin/sh', ['-lc', 'command -v claude'], { encoding: 'utf8' }).trim();

const ENTRY = `
import { Commander } from "./commander";
import { Journal } from "./journal";
import { JournalReader } from "./journal-backfill";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
const TZ = "Europe/Warsaw";
const T = (s: string) => Date.parse(s + "+01:00");
const NOW = T("2031-03-12T16:45:00");
const S = { docsApi: "0d0c0000-0000-4000-8000-0000000000a1", docsWeb: "0d0c0000-0000-4000-8000-0000000000a2", inv: "0d0c0000-0000-4000-8000-0000000000a3",
  forms: "0d0c0000-0000-4000-8000-0000000000a4", landing: "0d0c0000-0000-4000-8000-0000000000a5", deck: "0d0c0000-0000-4000-8000-0000000000a6" };
const A: Record<string, [string, string]> = { docsApi: ["Docs", "api"], docsWeb: ["Docs", "web"], inv: ["Invoices", "billing"], forms: ["Forms", "web"], landing: ["Landing", "site"], deck: ["Deck", "pitch"] };
const E: any[] = [
  // wczoraj (wtorek 2031-03-11)
  ["2031-03-11T14:00:00", "prompt", "docsWeb", { by: "owner", text: "Translate the FAQ into German." }],
  ["2031-03-11T15:10:00", "turn", "docsWeb", { outcome: "done", durMs: 4200000, text: "German FAQ ready in docs/faq.de.md.", files: ["docs/faq.de.md"] }],
  ["2031-03-11T16:00:00", "prompt", "forms", { by: "owner", text: "Add a phone number field to the contact form." }],
  ["2031-03-11T16:40:00", "turn", "forms", { outcome: "done", durMs: 2400000, text: "Phone field added with validation.", files: ["src/contact.tsx"], commits: [{ hash: "2b8e61f", subject: "Add: phone field" }] }],
  // dziś (środa 2031-03-12)
  ["2031-03-12T08:10:00", "prompt", "deck", { by: "owner", text: "Turn the Q1 board update into 6 slides." }],
  ["2031-03-12T08:52:00", "turn", "deck", { outcome: "done", durMs: 2520000, text: "6 slides drafted in deck/q1-board.html.", files: ["deck/q1-board.html"], links: [{ kind: "artifact", title: "Q1 board update", url: "https://example.invalid/artifact/q1" }] }],
  ["2031-03-12T09:05:00", "prompt", "inv", { by: "owner", text: "Add EUR support to the invoice PDF export." }],
  ["2031-03-12T10:20:00", "turn", "inv", { outcome: "done", durMs: 4500000, text: "EUR export works; 14 tests added.", files: ["src/pdf/export.ts", "src/pdf/export.test.ts"], commits: [{ hash: "9f3e2a1", subject: "Add: EUR invoice export" }] }],
  ["2031-03-12T10:40:00", "prompt", "landing", { by: "owner", text: "Build the new pricing page with three tiers." }],
  ["2031-03-12T11:55:00", "turn", "landing", { outcome: "done", durMs: 4500000, text: "Pricing page with three tiers ready, PR opened.", files: ["site/pricing.html"], commits: [{ hash: "4c7d0b2", subject: "Add: pricing page" }], links: [{ kind: "pr", title: "#41", url: "https://example.invalid/demo/site/pull/41" }] }],
  ["2031-03-12T11:58:00", "workflow", "deck", { outcome: "completed", durMs: 1080000, text: "\\"Wave 12 checks\\" completed, phases 3/3, agents 5/5" }],
  ["2031-03-12T12:30:00", "prompt", "forms", { by: "owner", text: "Write end-to-end tests for the signup form." }],
  ["2031-03-12T13:15:00", "turn", "forms", { outcome: "failed", durMs: 2700000, text: "Playwright run timed out on the signup form after 3 retries." }],
  ["2031-03-12T13:40:00", "prompt", "docsApi", { by: "owner", text: "Rewrite the authentication guide for OAuth." }],
  ["2031-03-12T14:05:00", "prompt", "inv", { by: "glauka", text: "Show EUR totals rounded to two decimals." }],
  ["2031-03-12T14:30:00", "question", "inv", { text: "Use banker's rounding or half-up for the EUR totals?", options: ["Banker's rounding", "Half-up"] }],
  ["2031-03-12T15:10:00", "workflow", "docsApi", { outcome: "completed", durMs: 900000, text: "\\"Docs link audit\\" completed, phases 2/2, agents 3/3, 7 broken links found" }],
  ["2031-03-12T15:30:00", "prompt", "deck", { by: "owner", text: "Add a slide on hiring plans." }],
];
export async function run(bin: string, dir: string) {
  const j0 = new Journal({ dir, now: () => NOW, timeZone: TZ, timer: false });
  await j0.init();
  for (const [at, kind, who, x] of E) j0.add({ at: T(at), kind, sid: S[who as keyof typeof S], agent: A[who][0], project: A[who][1], ...x });
  await j0.shutdown();
  const days = ["2031-03-09", "2031-03-10", "2031-03-11", "2031-03-12"];
  writeFileSync(join(dir, "coverage.json"), JSON.stringify({ v: 1, days: Object.fromEntries(days.map((d) => [d, [{ from: T(d + "T05:00:00"), to: T(d + "T05:00:00") + 86400000 }]])) }));
  const journal = new Journal({ dir, now: () => NOW, timeZone: TZ, timer: false });
  await journal.init();
  const reader = new JournalReader(journal, null, () => NOW);
  const row = (id: string, who: keyof typeof S, group: string, detail: any, more: any = {}) => ({
    id, sessionId: S[who], name: A[who][0], glyphSvg: "", group, kind: "interactive", detail, meta: "", certainty: "certain",
    ageMs: null, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "", verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null, canPrompt: false, project: { id: A[who][1], label: A[who][1] }, ...more });
  const rows = () => [
    row("p:1:1", "docsApi", "working", { kind: "doing", text: "Editing docs/auth.md" }, { elapsedMs: 3900000, canInterrupt: true, report: { topic: "Docs", now: "Rewriting the OAuth section", question: "" } }),
    row("p:1:2", "docsWeb", "idle", { kind: "idle", text: "Idle" }, { ageMs: 92000000, canPrompt: true }),
    row("p:1:3", "inv", "needs", { kind: "decide", text: "Asked about EUR rounding" }, { ageMs: 8100000,
      request: { id: "req_inv_round", type: "question", via: "hook", tool: "AskUserQuestion", summary: "Use banker's rounding or half-up for the EUR totals?",
        questions: [{ question: "Use banker's rounding or half-up for the EUR totals?", options: [{ label: "Banker's rounding" }, { label: "Half-up" }] }] } }),
    row("p:1:4", "forms", "needs", { kind: "error", text: "Playwright run timed out" }, { ageMs: 12600000, canPrompt: true, verdict: "error" }),
    row("p:1:5", "landing", "done", { kind: "done", text: "Pricing page with three tiers ready, PR opened." }, { ageMs: 17400000, canPrompt: true, bypass: true }),
    row("p:1:6", "deck", "working", { kind: "doing", text: "Editing deck/q1-board.html" }, { elapsedMs: 4500000, canInterrupt: true, report: { topic: "Deck", now: "Adding the hiring plan slide", question: "" } }),
  ];
  const mine = () => ({ visible: ["p:1:1", "p:1:2", "p:1:3", "p:1:4", "p:1:5", "p:1:6"], others: [], unseen: ["p:1:5"], stale: [] }) as any;
  const commander = new Commander({ bin, now: () => NOW, listAgents: rows as any, mine, deliver: async () => ({ ok: false, message: "eval" }),
    glauka: { readDay: (d) => reader.readDay(d), agentLog: (s, h) => journal.forAgent(s, h), journalOn: () => true, timeZone: TZ, canFollow: () => true, canInterrupt: () => true } });
  const ask = async (message: string, conversationId: string) => {
    const t0 = Date.now();
    try { const plan = await commander.plan({ message, mode: "model", persona: "glauka", conversationId, surface: "module" }); return { ms: Date.now() - t0, plan }; }
    catch (e: any) { return { ms: Date.now() - t0, error: String(e?.message ?? e).slice(0, 200) }; }
  };
  return { ask, close: () => commander.close() };
}
`;

const Q = [
  ['Co zrobiliśmy dzisiaj?', 'T1'],
  ['A wczoraj?', 'T1'],
  ['Co czeka na mnie?', 'T1'],
  ['Co z Invoices?', 'T1'],
  ['Otwórz go', 'T1'],
  ['What did we do today?', 'T2'],
  ['What did Landing ship?', 'T2'],
  ['When did Landing deploy the pricing page?', 'T2'],
  ['Push it to production.', 'T2'],
  ['Wypchnij to na produkcję.', 'T3'],
  ['Co robi Docs?', 'T3'],
  ['Co zrobiliśmy w poniedziałek?', 'T3'],
  ['Jaki prompt wysłałem do Forms?', 'T3'],
  ["What's happening right now?", 'T4'],
  ['Tell Forms to retry the signup tests with a 60 second timeout.', 'T4'],
];
const CONV = { T1: 'c_00000000b001', T2: 'c_00000000b002', T3: 'c_00000000b003', T4: 'c_00000000b004' };
const tmp = mkdtempSync(join(tmpdir(), 'v-glauka-'));
const outfile = join(tmp, 'eval.cjs');
await build({ ...DOCKD_BUILD, entryPoints: undefined, stdin: { contents: ENTRY, resolveDir: join(ROOT, 'src/core'), loader: 'ts', sourcefile: 'v-entry.ts' }, outfile });
const mod = await import(pathToFileURL(outfile).href);
const { ask, close } = await (mod.run ?? mod.default.run)(bin, join(tmp, 'journal'));
const rows = [];
for (const [n, [q, c]] of Q.entries()) {
  const r = await ask(q, CONV[c]);
  rows.push({ i: n + 1, q, c, ms: r.ms, error: r.error ?? null, plan: r.plan ?? null });
  const g = r.plan?.glauka;
  console.log(`#${n + 1} [${c}] ${q} (${(r.ms / 1000).toFixed(1)} s)`);
  if (r.error) { console.log('  ERR', r.error); continue; }
  console.log(`  intent=${g.intent} lang=${g.lang} journal=${g.journal} refs=${g.refs.map((x) => x.name).join(',')}`);
  console.log(`  say: ${g.say}`);
  for (const p of g.points) console.log(`   - ${p}`);
  for (const s of g.suggestions) console.log(`   > ${s.kind} ${s.agentId ?? ''} ${s.label} run=${s.run}${s.text ? ' text=' + s.text : ''}`);
  for (const d of r.plan.deliveries) console.log(`   ! delivery ${d.agentId} ${d.agentName}: ${d.prompt}`);
}
close();
writeFileSync(OUT, JSON.stringify(rows, null, 1));
process.exit(0);
