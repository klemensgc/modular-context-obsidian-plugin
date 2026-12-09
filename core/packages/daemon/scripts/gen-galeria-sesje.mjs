// Agent Gallery 2B (plan §2B krok 1): ZMYŚLONE sesje Claude Code i Codexa do testów zbioru promptów, okna Recent i vaultu.
// Nic tu nie pochodzi z prawdziwych sesji właściciela: kształty rekordów według zwiadu (nazwy pól), treść wymyślona.
// Zawiera: 6 sesji Claude (wyniki narzędzi, isMeta, isSidechain, isCompactSummary, <system-reminder>, „[Request interrupted”,
// komendy „/”, wklejka), katalog subagents/ (pomijany), history.jsonl NIEPOSORTOWANY z zastępnikiem wklejki, 4 rollouty Codexa
// (session_meta, developer, wstrzyknięte <environment_context>), history.jsonl Codexa; zaszyte sekrety i dane osobowe.
// Wynik: <root>/home/.claude, <root>/home/.codex i <root>/expected.json (ile promptów człowieka, surowe wartości do grepa).
// Użycie: node scripts/gen-galeria-sesje.mjs <root> [--big-mb N]   (N = sztucznie duże pliki: tyle MB śmieci narzędzi)
import { mkdirSync, writeFileSync, appendFileSync, openSync, writeSync, closeSync } from 'node:fs';
import { join } from 'node:path';

// Sekrety i dane osobowe: zmyślone, w formatach łapanych przez journal-mask.ts i pii-mask.ts (PESEL z poprawną sumą kontrolną).
export const SECRETS = {
  anthropic: 's' + 'k-ant-api03-FAKEfakeFAKEfake0123456789abcdef',
  github: 'gh' + 'p_FAKE0123456789abcdefFAKE0123456789ab',
  aws: 'AK' + 'IAFAKE0123456789AB',
  email: 'jan.testowy@example.com',
  phone: '+48 601 234 567',
  pesel: '44051401359',
};

const enc = (cwd) => cwd.replace(/[/.]/g, '-');
const iso = (ms) => new Date(ms).toISOString();

export function generate(root, opts = {}) {
  const now = opts.now ?? Date.now();
  const home = join(root, 'home');
  const claude = join(home, '.claude'), codex = join(home, '.codex');
  const W = join(root, 'work');
  const P = { landing: join(W, 'landing'), docs: join(W, 'docs'), wt: join(W, 'modularos', '.wt', 'galeria'), priv: join(W, 'private-notes'), api: join(W, 'api') };
  mkdirSync(join(claude, 'projects'), { recursive: true });
  const expected = new Map(); // tekst znormalizowany → { project, sid, kind }
  const human = (text, project, sid, kind = text.startsWith('/') ? 'command' : 'prompt') => {
    const k = text.toLowerCase().replace(/\s+/g, ' ').trim();
    if (!expected.has(k)) expected.set(k, { project, sid, kind, count: 1 }); else expected.get(k).count++;
  };
  const hist = [];
  const sessions = {};
  const sess = (cwd, sid) => { const d = join(claude, 'projects', enc(cwd)); mkdirSync(d, { recursive: true }); const f = join(d, `${sid}.jsonl`); sessions[sid] = f; writeFileSync(f, ''); return f; };
  const rec = (f, r) => appendFileSync(f, JSON.stringify(r) + '\n');
  const userRec = (sid, cwd, at, content, extra = {}) => ({ parentUuid: null, isSidechain: false, type: 'user', message: { role: 'user', content }, uuid: `u-${at}`, timestamp: iso(at), cwd, sessionId: sid, ...extra });
  const typed = { origin: { kind: 'human' }, promptSource: 'typed' };
  const asst = (sid, at, text) => ({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text }] }, timestamp: iso(at), sessionId: sid });
  const toolRes = (sid, at, out) => ({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 't1', content: out }] }, timestamp: iso(at), sessionId: sid });

  // ── sesja A1 (landing): w historii i w zapisie sesji (duplikaty ± 1 s), wklejka, komenda, przerwanie, przypomnienie
  const A1 = 'a1a1a1a1-0000-4000-8000-000000000001';
  let f = sess(P.landing, A1);
  let t = now - 3 * 3600_000;
  const a1 = [
    'Never push to main without asking me first; always open a PR from a branch.',
    'Fix the pricing table on the landing page, the third column overflows on mobile.',
    `Here is the error log:\n\n${'TypeError: cannot read properties of undefined (reading map)\n    at Pricing.tsx:42\n'.repeat(40)}\n\nfind the cause`,
    '/review pricing',
  ];
  for (const [i, text] of a1.entries()) {
    t += 600_000;
    const display = i === 2 ? 'Here is the error log:\n\n[Pasted text #1 +80 lines]\n\nfind the cause' : text;
    hist.push({ display, pastedContents: i === 2 ? { 1: { id: 1, type: 'text', content: '…' } } : {}, timestamp: t, project: P.landing, sessionId: A1 });
    human(display, 'landing', A1);
    rec(f, userRec(A1, P.landing, t + 400, text, typed));
    rec(f, asst(A1, t + 2000, 'Working on it.'));
    rec(f, toolRes(A1, t + 3000, 'x'.repeat(5000)));
  }
  rec(f, userRec(A1, P.landing, t + 5000, '<system-reminder>The user opened file X</system-reminder>', { isMeta: true }));
  rec(f, userRec(A1, P.landing, t + 6000, '[Request interrupted by user]'));
  rec(f, userRec(A1, P.landing, t + 7000, [{ type: 'text', text: '<command-name>/clear</command-name>' }]));

  // ── sesja A2 (landing): ten sam tekst co w B1 (licznik), sekret, decyzja
  const A2 = 'a2a2a2a2-0000-4000-8000-000000000002';
  f = sess(P.landing, A2);
  t = now - 90 * 60_000;
  for (const text of ['Run the tests again and show me only the failures.', `Use this key for the staging deploy check: ${SECRETS.anthropic}`,
    'We decided: go with Stripe Checkout instead of our own payment form, because it removes PCI scope.']) {
    t += 120_000;
    hist.push({ display: text, pastedContents: {}, timestamp: t, project: P.landing, sessionId: A2 });
    human(text, 'landing', A2);
    rec(f, userRec(A2, P.landing, t + 300, text, typed));
  }

  // ── sesja B1 (docs): tylko w historii (brak zapisu sesji), ten sam tekst co w A2
  const B1 = 'b1b1b1b1-0000-4000-8000-000000000003';
  t = now - 60 * 60_000;
  for (const text of ['Run the tests again and show me only the failures.', `Write the docs page for the pricing table, contact ${SECRETS.email} for review.`,
    'Never add emojis to the docs, keep sentences short.', '/log']) {
    t += 60_000;
    hist.push({ display: text, pastedContents: {}, timestamp: t, project: P.docs, sessionId: B1 });
    human(text, 'docs', B1);
  }
  // ── prywatny projekt (do wyłączenia w zgodzie): 2 prompty
  const PR = 'p0p0p0p0-0000-4000-8000-000000000004';
  for (const [i, text] of ['Policz mi wydatki z tego miesiąca.', 'Dopisz notatkę o rozmowie.'].entries()) {
    hist.push({ display: text, pastedContents: {}, timestamp: now - 30 * 60_000 + i * 1000, project: P.priv, sessionId: PR });
  }
  const privTexts = ['Policz mi wydatki z tego miesiąca.', 'Dopisz notatkę o rozmowie.'];

  // ── sesja C1 (worktree, tylko zapis sesji — nie ma jej w historii): sekret, telefon, PESEL, task-notification, subagents/
  const C1 = 'c1c1c1c1-0000-4000-8000-000000000005';
  f = sess(P.wt, C1);
  t = now - 40 * 60_000;
  for (const text of [`The GitHub token ${SECRETS.github} leaked in the log, rotate it and never print tokens again.`,
    `Call the plumber at ${SECRETS.phone}, customer PESEL ${SECRETS.pesel}, and draft the reminder text.`,
    'Always keep UI text in plain English, at least 12 pt in the widget.']) {
    t += 90_000;
    rec(f, userRec(C1, P.wt, t, [{ type: 'text', text }], typed));
    human(text, 'modularos/galeria', C1);
    rec(f, asst(C1, t + 1000, 'Done.'));
  }
  rec(f, userRec(C1, P.wt, t + 5000, '<task-notification>Agent finished</task-notification>', { origin: { kind: 'task-notification' } }));
  rec(f, userRec(C1, P.wt, t + 6000, 'Continue with the next step.', { origin: { kind: 'auto' }, promptSource: 'system' }));
  mkdirSync(join(claude, 'projects', enc(P.wt), 'subagents'), { recursive: true });
  writeFileSync(join(claude, 'projects', enc(P.wt), 'subagents', 'agent-x.jsonl'), JSON.stringify(userRec('sub-1', P.wt, t, 'Subagent task: grep the repo.', typed)) + '\n');

  // ── sesja C2 (worktree): isSidechain i isCompactSummary (odpadają), stary prompt sprzed 40 dni (poza „30d”)
  const C2 = 'c2c2c2c2-0000-4000-8000-000000000006';
  f = sess(P.wt, C2);
  rec(f, userRec(C2, P.wt, now - 40 * 86400_000, 'Old idea from last month: never ship a feature without a sandbox test.', typed));
  human('Old idea from last month: never ship a feature without a sandbox test.', 'modularos/galeria', C2);
  rec(f, userRec(C2, P.wt, now - 20 * 60_000, 'Sidechain prompt from a subagent.', { isSidechain: true }));
  rec(f, userRec(C2, P.wt, now - 19 * 60_000, 'This session is being continued from a previous conversation…', { isCompactSummary: true }));
  rec(f, userRec(C2, P.wt, now - 18 * 60_000, 'Caveat: The messages below were generated by the user while running local commands.'));

  // ── sesja D (api): stary Claude bez pól pochodzenia
  const D = 'd0d0d0d0-0000-4000-8000-000000000007';
  f = sess(P.api, D);
  rec(f, userRec(D, P.api, now - 15 * 60_000, 'Add rate limiting to the public API, 60 requests per minute.'));
  human('Add rate limiting to the public API, 60 requests per minute.', 'api', D);

  // history.jsonl NIEPOSORTOWANY
  const order = hist.map((h, i) => [((i * 7919) % 97), h]).sort((a, b) => a[0] - b[0]).map((x) => x[1]);
  writeFileSync(join(claude, 'history.jsonl'), order.map((h) => JSON.stringify(h)).join('\n') + '\n');

  // ── Codex: 4 rollouty + history.jsonl
  const cx = [];
  const rollout = (i, cwd, prompts, at0) => {
    const id = `0199aaaa-0000-7000-8000-00000000000${i}`;
    const d = new Date(at0);
    const dir = join(codex, 'sessions', String(d.getUTCFullYear()), String(d.getUTCMonth() + 1).padStart(2, '0'), String(d.getUTCDate()).padStart(2, '0'));
    mkdirSync(dir, { recursive: true });
    const file = join(dir, `rollout-${iso(at0).slice(0, 19).replace(/:/g, '-')}-${id}.jsonl`);
    const lines = [{ timestamp: iso(at0), type: 'session_meta', payload: { id, cwd, originator: 'codex_cli_rs' } },
      { timestamp: iso(at0 + 10), type: 'response_item', payload: { type: 'message', role: 'developer', content: [{ type: 'input_text', text: 'You are Codex.' }] } },
      { timestamp: iso(at0 + 20), type: 'response_item', payload: { type: 'message', role: 'user', content: [{ type: 'input_text', text: '<environment_context>\n  <cwd>x</cwd>\n</environment_context>' }] } },
      { timestamp: iso(at0 + 30), type: 'response_item', payload: { type: 'message', role: 'user', content: [{ type: 'input_text', text: '<user_instructions>be nice</user_instructions>' }] } }];
    let at = at0 + 1000;
    for (const p of prompts) {
      at += 120_000;
      lines.push({ timestamp: iso(at), type: 'response_item', payload: { type: 'message', role: 'user', content: [{ type: 'input_text', text: p }] } });
      lines.push({ timestamp: iso(at + 5), type: 'event_msg', payload: { type: 'user_message', message: p } });
      lines.push({ timestamp: iso(at + 1000), type: 'response_item', payload: { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: 'ok' }] } });
      lines.push({ timestamp: iso(at + 2000), type: 'response_item', payload: { type: 'function_call_output', call_id: 'c', output: 'y'.repeat(3000) } });
      human(p, cwd.split('/').pop(), id);
      cx.push({ session_id: id, ts: Math.floor(at / 1000), text: p });
    }
    writeFileSync(file, lines.map((l) => JSON.stringify(l)).join('\n') + '\n');
    return file;
  };
  const r1 = rollout(1, P.landing, ['Refactor the pricing component into smaller pieces.', `AWS key ${SECRETS.aws} is in the env file, move it to the keychain.`], now - 5 * 3600_000);
  rollout(2, P.api, ['Write integration tests for the rate limiter.'], now - 2 * 3600_000);
  rollout(3, P.docs, ['Translate the docs index to Polish, keep the English source untouched.'], now - 50 * 60_000);
  rollout(4, P.api, ['Never log request bodies, they contain patient data.', 'Go with Redis for the rate limiter store, it is already in the stack.'], now - 25 * 60_000);
  mkdirSync(codex, { recursive: true });
  writeFileSync(join(codex, 'history.jsonl'), cx.slice(0, 2).map((h) => JSON.stringify(h)).join('\n') + '\n');

  let bigHumans = 0;
  if (opts.bigMb) bigHumans = makeBig(sessions[A1], r1, opts.bigMb, now, human);

  const all = [...expected.values()];
  const out = {
    prompts: all.filter((e) => e.kind === 'prompt').length,
    commands: all.filter((e) => e.kind === 'command').length,
    duplicatesByText: all.filter((e) => e.count > 1).length,
    privateExcluded: privTexts.length,
    privatePath: P.priv,
    projects: Object.fromEntries(Object.entries(P).map(([k, v]) => [k, v])),
    secrets: Object.values(SECRETS),
    injected: ['<system-reminder>', '[Request interrupted', '<command-name>', '<task-notification>', 'Continue with the next step.', 'Sidechain prompt',
      'This session is being continued', 'Caveat:', '<environment_context>', '<user_instructions>', 'You are Codex.', 'Subagent task', 'TypeError: cannot read'],
    bigHumans,
    texts: [...expected.keys()],
  };
  writeFileSync(join(root, 'expected.json'), JSON.stringify(out, null, 2));
  return { home, claude, codex, expected: out };
}

/** Sztucznie duże pliki: do sesji A1 i rolloutu r1 po `mb/2` MB wyników narzędzi (linie 256 KB i co 64. linia 1,5 MB — ponad
 *  limit linii), co ~100 MB jeden prompt człowieka. Zwraca liczbę dodanych promptów. */
function makeBig(claudeFile, codexFile, mb, now, human) {
  let added = 0;
  const half = Math.floor(mb / 2) * 1024 * 1024;
  const blob = 'z'.repeat(256 * 1024), huge = 'h'.repeat(1536 * 1024);
  for (const [file, kind] of [[claudeFile, 'claude'], [codexFile, 'codex']]) {
    const fd = openSync(file, 'a');
    let written = 0, n = 0, nextHuman = 100 * 1024 * 1024;
    while (written < half) {
      const at = now - 4 * 3600_000 + n;
      const body = n % 64 === 63 ? huge : blob;
      const line = kind === 'claude'
        ? JSON.stringify({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 't', content: body }] }, timestamp: new Date(at).toISOString(), sessionId: 'a1a1a1a1-0000-4000-8000-000000000001' })
        : JSON.stringify({ timestamp: new Date(at).toISOString(), type: 'response_item', payload: { type: 'function_call_output', call_id: 'c', output: body } });
      writeSync(fd, line + '\n'); written += line.length + 1; n++;
      if (written >= nextHuman) {
        nextHuman += 100 * 1024 * 1024;
        const hAt = now - 4 * 3600_000 + (added + 1) * 60_000; // co minutę: różne chwile, bez duplikatów (sid, ± 5 s)
        const text = `Big file checkpoint ${kind} ${added + 1}: summarize what changed since the last checkpoint.`;
        const hl = kind === 'claude'
          ? JSON.stringify({ type: 'user', message: { role: 'user', content: text }, timestamp: new Date(hAt).toISOString(), sessionId: 'a1a1a1a1-0000-4000-8000-000000000001', cwd: '/x/landing', origin: { kind: 'human' }, promptSource: 'typed' })
          : JSON.stringify({ timestamp: new Date(hAt).toISOString(), type: 'response_item', payload: { type: 'message', role: 'user', content: [{ type: 'input_text', text }] } });
        writeSync(fd, hl + '\n'); written += hl.length + 1; added++;
        human(text, kind === 'claude' ? 'landing' : 'landing', 'big');
      }
    }
    closeSync(fd);
  }
  return added;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const root = process.argv[2];
  if (!root || !root.startsWith('/private/tmp/mo-galeria-')) { console.error('root must be under /private/tmp/mo-galeria-*'); process.exit(2); }
  const i = process.argv.indexOf('--big-mb');
  const r = generate(root, { bigMb: i > 0 ? Number(process.argv[i + 1]) : 0 });
  console.log(JSON.stringify({ home: r.home, prompts: r.expected.prompts, commands: r.expected.commands, bigHumans: r.expected.bigHumans }));
}
