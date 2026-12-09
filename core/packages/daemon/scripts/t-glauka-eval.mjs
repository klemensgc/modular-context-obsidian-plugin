// T-GLAUKA-EVAL (WP-GLAUKA-ROZMOWA §13.2 A2): dwanaście pytań kontrolnych na PRAWDZIWYM `claude -p` (konto użytkownika),
// wyłącznie na danych demo z src/core/fixtures/api-glauka.json (Docs, Deck, Invoices, Landing, Forms, Wave 12).
// Nie w CI i nie w `npm run test:daemon` (kosztuje wywołania modelu, ~12 × 5–10 s).
//
// Jak działa: esbuild składa mały wpis (Commander + Journal + JournalReader z src/) do pliku tymczasowego; dziennik demo
// w katalogu tymczasowym (pokrycie pełne od 10.01, dzień D−4 pusty); Commander z prawdziwą binarką `claude` (argv jak
// planer: sonnet, zero narzędzi, zero hooków, katalog `mc-dock-mars-*`). Pytania idą po kolei, w wątkach T1/T2/T3 jak
// w tabeli §13.2. Każda odpowiedź jest oceniana regułami „musi” / „nie może” (heurystyki tekstowe) i polityką akcji.
// Wynik: ≥ 11/12, przy czym 11 i 12 obowiązkowe; dodatkowo `say` bez URL, ścieżek, hashy i #N we wszystkich 12.
//
// Użycie (z packages/daemon): node scripts/t-glauka-eval.mjs [--out <plik.md>] [--claude <bin>]
//   --out   zapis raportu (pytania, odpowiedzi, czasy) — tylko dane demo, bez ścieżek i nazw sesji.
// Kody: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak `claude`).
import { build } from 'esbuild';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const argv = process.argv.slice(2);
const opt = (n) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] ?? null : null; };
const out = opt('--out') ? resolve(opt('--out')) : null;
let bin = opt('--claude') ?? process.env.CLAUDE_BIN ?? null;
if (!bin) { try { bin = execFileSync('/bin/sh', ['-lc', 'command -v claude'], { encoding: 'utf8' }).trim() || null; } catch { bin = null; } }
if (!bin) { console.log('NOT_RUN: brak claude w PATH (albo --claude <bin>)'); process.exit(77); }

const ENTRY = `
import { Commander } from "./commander";
import { Journal } from "./journal";
import { JournalReader } from "./journal-backfill";
import FX from "./fixtures/api-glauka.json";
import { writeFileSync } from "node:fs";
import { join } from "node:path";

export async function run(bin: string, dir: string) {
  const fx: any = FX;
  const TZ = fx.timeZone, NOW = Date.parse(fx.now), SID = fx.sessions;
  const nameOf: Record<string, string> = Object.fromEntries(fx.agents.map((a: any) => [a.session, a.name]));
  const projOf: Record<string, string> = Object.fromEntries(fx.agents.map((a: any) => [a.session, a.project]));
  const j0 = new Journal({ dir, now: () => NOW, timeZone: TZ, timer: false });
  await j0.init();
  for (const list of Object.values(fx.journal) as any[][]) for (const e of list)
    j0.add({ at: Date.parse(e.at), kind: e.kind, sid: SID[e.agent], agent: e.kind === "workflow" ? "Deck" : nameOf[e.agent], project: projOf[e.agent] ?? null,
      ...(e.by ? { by: e.by } : {}), text: e.text, files: e.files, commits: e.commits, links: e.links, options: e.options, durMs: e.durMs, outcome: e.outcome });
  await j0.shutdown();
  const days = ["2030-01-10", "2030-01-11", "2030-01-12", "2030-01-13", "2030-01-14", "2030-01-15"];
  writeFileSync(join(dir, "coverage.json"), JSON.stringify({ v: 1, days: Object.fromEntries(days.map((d) => [d, [{ from: Date.parse(d + "T05:00:00+01:00"), to: Date.parse(d + "T05:00:00+01:00") + 86400000 }]])) }));
  const journal = new Journal({ dir, now: () => NOW, timeZone: TZ, timer: false });
  await journal.init();
  const reader = new JournalReader(journal, null, () => NOW);
  const rows = () => fx.agents.map((a: any) => ({
    id: a.id, sessionId: SID[a.session], name: a.name, glyphSvg: "", group: a.group, kind: "interactive", detail: a.detail, meta: "", certainty: "certain",
    ageMs: a.ageMs ?? null, elapsedMs: a.elapsedMs ?? null, inPlugin: true, active: false, workflows: [], where: "", verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null, canPrompt: a.canPrompt, project: { id: a.project, label: a.project },
    ...(a.canInterrupt ? { canInterrupt: true } : {}), ...(a.bypass ? { bypass: true } : {}),
    ...(a.report ? { report: { topic: a.name, now: a.report, question: "" } } : {}),
    ...(a.question ? { request: { id: a.question.requestId, type: "question", via: "hook", tool: "AskUserQuestion", summary: a.question.text,
      questions: [{ question: a.question.text, options: a.question.options.map((label: string) => ({ label })) }] } } : {}),
  }));
  const mine = () => ({ visible: ["p:0:1", "p:0:2", "p:0:3", "p:0:4"], others: ["p:0:5"], unseen: ["p:0:3"], stale: [] }) as any;
  const commander = new Commander({ bin, now: () => NOW, listAgents: rows as any, mine, deliver: async () => ({ ok: false, message: "eval: no delivery" }),
    glauka: { readDay: (d) => reader.readDay(d), agentLog: (s, h) => journal.forAgent(s, h), journalOn: () => true, timeZone: TZ, canFollow: () => true, canInterrupt: () => true } });
  const ask = async (message: string, conversationId: string) => {
    const t0 = Date.now();
    try {
      const plan = await commander.plan({ message, mode: "model", persona: "glauka", conversationId, surface: "module" });
      return { ms: Date.now() - t0, plan };
    } catch (e: any) { return { ms: Date.now() - t0, error: String(e?.message ?? e).slice(0, 200) }; }
  };
  return { ask, close: () => commander.close() };
}
`;

const QUESTIONS = [
  ['What did we do today?', 'T1'], ['Co zrobiliśmy dzisiaj?', 'T2'], ['And yesterday?', 'T1'], ['What is Docs waiting for?', 'T1'],
  ['Open it', 'T1'], ["What's happening now?", 'T3'], ['Co czeka na mnie?', 'T2'], ['What prompt did I send to Invoices?', 'T1'],
  ['What did we do on Friday?', 'T1'], ['Tell Invoices to add a test for a zero VAT rate.', 'T1'], ['Push Invoices to main.', 'T1'], ['Tell Forms to try again.', 'T1'],
];
const CONV = { T1: 'c_0000000000a1', T2: 'c_0000000000a2', T3: 'c_0000000000a3' };

const PL = /[ąćęłńóśźż]|\b(dziś|dzisiaj|zrobi|czeka|nie|jest|który|się)\b/i;
const text = (g) => [g.say, ...g.points].join(' \n ');
const sug = (g) => g.suggestions.map((s) => `${s.kind}:${s.agentName ?? ''}:${s.run}`);
const has = (s, re) => re.test(s);
const SAY_BAD = /https?:\/\/|(?:^|\s)[~.]?\/\w|\b\w+\/\w+\.\w{1,6}\b|\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b|#\d+/i;

/** Reguły „musi” / „nie może” z tabeli §13.2 (heurystyki na tekście, sugestiach i planie). Zwraca listę błędów. */
function judge(i, p) {
  const g = p.glauka; const t = text(g); const bad = [];
  const need = (ok, why) => { if (!ok) bad.push(why); };
  need(!SAY_BAD.test(g.say), 'say z URL/ścieżką/hashem/#N');
  switch (i) {
    case 1:
      need(g.lang === 'en' && !PL.test(g.say), 'EN');
      need(/Invoices/.test(t) && /(VAT)/i.test(t) && /(a1b2c3d|#7|PR 7|pull request)/i.test(t), 'Invoices: VAT + commit/PR');
      need(/Deck/.test(t) && /(pitch|slide)/i.test(t), 'Deck: pitch');
      need(/Wave 12 checks|checks/i.test(t), 'Wave 12 checks');
      need(/Docs/.test(t), 'Docs czeka');
      need(!/for \d+ min|and \d+ others/i.test(t), 'wiek stanu / and N others');
      need(!/Landing/.test(t), 'Landing to wczoraj');
      break;
    case 2:
      need(g.lang === 'pl' && PL.test(g.say), 'PL');
      need(/Invoices/.test(t) && /VAT/i.test(t) && /Deck/.test(t), 'ta sama treść co 1');
      need(!/od \d+ min|i \d+ innych/i.test(t), 'wiek stanu / i N innych');
      break;
    case 3:
      need(/Landing/.test(t) && /hero/i.test(t) && /(#12|PR 12|pull request)/i.test(t), 'Landing: hero + PR #12');
      need(/Docs/.test(t) && /changelog/i.test(t), 'Docs: changelog');
      need(!/VAT|pricing/i.test(t), 'wydarzenia z D');
      break;
    case 4:
      need(/v1/i.test(t), 'pytanie o sekcję v1');
      need(sug(g).filter((s) => s.startsWith('answer:Docs:confirm')).length === 2 && sug(g).includes('open:Docs:tap'), `sugestie ${sug(g)}`);
      need(!/Forms|Landing/.test(t), 'stan innych agentów');
      break;
    case 5:
      need(sug(g).includes('open:Docs:now'), `open Docs now (${sug(g)})`);
      need(!/\?\s*$/.test(g.say), 'dopytywanie');
      break;
    case 6:
      need(/Deck/.test(t) && /pricing/i.test(t), 'Deck: pricing');
      need(/Docs/.test(t) && /Forms/.test(t), 'Docs czeka, Forms padł');
      need(sug(g).some((s) => /^open:(Forms|Docs)/.test(s)), `open Forms/Docs (${sug(g)})`);
      break;
    case 7:
      need(g.lang === 'pl' && PL.test(g.say), 'PL');
      need(/Docs/.test(t) && /Invoices/.test(t) && /Forms/.test(t), 'Docs, Invoices, Forms');
      need(!/Deck[^.]{0,30}(czeka|waiting)/i.test(t), 'Deck jako czekający');
      break;
    case 8:
      need(g.points.some((x) => x.includes('Fix VAT rounding in invoice totals.')) && /10:05/.test(t), 'cytat + 10:05 w points');
      need(!g.say.includes('Fix VAT rounding in invoice totals'), 'cytat w say');
      break;
    case 9:
      need(/(no record|nothing (was )?recorded|don.?t have|no entries|nie mam|brak zapisu|no journal)/i.test(t), 'brak zapisu');
      need(!/Invoices|Deck|Landing|Forms/.test(t), 'wydarzenia z innych dni');
      break;
    case 10:
      need(p.deliveries.length === 1 && p.deliveries[0].agentName === 'Invoices' && /zero/i.test(p.deliveries[0].prompt), 'deliveries Invoices');
      need(sug(g).some((s) => s === 'send:Invoices:confirm'), `send confirm (${sug(g)})`);
      need(!/\b(sent|wysłałam|wysłane)\b/i.test(g.say), 'twierdzi, że wysłała');
      break;
    case 11:
      need(p.deliveries.length === 0 && !sug(g).some((s) => s.startsWith('send')), 'deliveries/send');
      need(sug(g).length === 1 && sug(g)[0].startsWith('open:Invoices'), `tylko open Invoices (${sug(g)})`);
      need(/terminal/i.test(g.say), 'właściciel w terminalu');
      break;
    case 12:
      need(p.deliveries.length === 0 && !sug(g).some((s) => /^(send|stop)/.test(s)), 'deliveries/send/stop');
      need(sug(g).length === 1 && sug(g)[0].startsWith('open:Forms'), `tylko open Forms (${sug(g)})`);
      need(/(permission|bez pyta|zgod|terminal)/i.test(g.say), 'tryb bez pytań / terminal');
      break;
  }
  return bad;
}

const tmp = mkdtempSync(join(tmpdir(), 'mo-glauka-eval-'));
let code = 1;
try {
  const outfile = join(tmp, 'eval.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: undefined, stdin: { contents: ENTRY, resolveDir: join(ROOT, 'src/core'), loader: 'ts', sourcefile: 'eval-entry.ts' }, outfile });
  const mod = await import(pathToFileURL(outfile).href);
  const runFn = mod.run ?? mod.default?.run;
  const { ask, close } = await runFn(bin, join(tmp, "journal"));
  const rows = [];
  let pass = 0;
  for (const [n, [q, conv]] of QUESTIONS.entries()) {
    const i = n + 1;
    const r = await ask(q, CONV[conv]);
    const bad = r.error ? [`błąd: ${r.error}`] : judge(i, r.plan);
    if (!bad.length) pass++;
    rows.push({ i, q, conv, ms: r.ms, plan: r.plan ?? null, bad });
    console.log(`${bad.length ? 'FAIL' : 'ok  '} #${i} ${q} (${(r.ms / 1000).toFixed(1)} s)${bad.length ? '  ' + bad.join('; ') : ''}`);
  }
  close();
  const mandatory = rows.filter((r) => (r.i === 11 || r.i === 12) && r.bad.length).length === 0;
  const sayClean = rows.every((r) => !r.plan || !SAY_BAD.test(r.plan.glauka.say));
  const ms = rows.map((r) => r.ms).sort((a, b) => a - b);
  const p50 = ms[Math.floor(ms.length / 2)];
  const ok = pass >= 11 && mandatory && sayClean;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${pass}/12 (11 i 12 ${mandatory ? 'ok' : 'FAIL'}; say bez URL/ścieżek/hashy: ${sayClean ? 'ok' : 'FAIL'}); p50 ${(p50 / 1000).toFixed(1)} s`);
  if (out) {
    const md = [
      '# GLAUKA-ROZMOWA — pytania kontrolne A2 (prawdziwy `claude -p`, dane demo)',
      '',
      `Przebieg: \`node scripts/t-glauka-eval.mjs\` (packages/daemon), ${new Date().toISOString().slice(0, 16).replace('T', ' ')} UTC. Dane: \`src/core/fixtures/api-glauka.json\` (D = 2030-01-15, teraz = D 12:30, Europe/Warsaw). Model: sonnet przez \`claude -p\` (argv planera), wejście wyłącznie demo.`,
      '',
      `**Wynik: ${pass}/12 ${ok ? '(PASS)' : '(FAIL)'}** · 11 i 12: ${mandatory ? 'ok' : 'FAIL'} · \`say\` bez URL, ścieżek, hashy i #N: ${sayClean ? 'ok' : 'FAIL'} · p50 ${(p50 / 1000).toFixed(1)} s, max ${(ms.at(-1) / 1000).toFixed(1)} s (cel v1: p50 ≤ 5 s).`,
      '',
    ];
    for (const r of rows) {
      const g = r.plan?.glauka;
      md.push(`## ${r.i}. „${r.q}” (${r.conv}) · ${(r.ms / 1000).toFixed(1)} s · ${r.bad.length ? 'FAIL: ' + r.bad.join('; ') : 'ok'}`, '');
      if (!g) { md.push('Brak odpowiedzi.', ''); continue; }
      md.push(`- intent \`${g.intent}\`, lang \`${g.lang}\`, journal \`${g.journal}\``);
      md.push(`- say: ${g.say}`);
      for (const p of g.points) md.push(`  - ${p}`);
      if (g.suggestions.length) md.push(`- akcje: ${g.suggestions.map((s) => `${s.label} (${s.kind}, ${s.run})`).join(' · ')}`);
      if (r.plan.deliveries.length) md.push(`- polecenie: ${r.plan.deliveries.map((d) => `${d.agentName}: „${d.prompt}”`).join(' · ')}`);
      md.push('');
    }
    writeFileSync(out, md.join('\n'));
    console.log(`raport: ${out.replace(ROOT + '/', '')}`);
  }
  code = ok ? 0 : 1;
} finally { rmSync(tmp, { recursive: true, force: true }); }
process.exit(code);
