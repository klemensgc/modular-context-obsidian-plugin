// WP-REMOTE (plan §8.3, B9): generator migawki GET /api/agents o kształcie pomiaru z rozeznania (502 wiersze,
// 14 żywych, w tym 8 agentów w tle). Dane zmyślone i neutralne (agenci „Docs”, „Landing”, „Deck”…), deterministyczne
// (bez Math.random i bez zegara), żeby plik był stabilny w repo.
// Użycie: node src/remote/testing/make-agents-fixture.mjs  → src/remote/testing/agents-502.json
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const NOW = 1_800_000_000_000;
const here = dirname(fileURLToPath(import.meta.url));

let seed = 7;
const rnd = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };
const hex = (n) => Array.from({ length: n }, () => Math.floor(rnd() * 16).toString(16)).join('');
const uuid = () => `${hex(8)}-${hex(4)}-4${hex(3)}-8${hex(3)}-${hex(12)}`;
const WORDS = ['Docs', 'Landing', 'Deck', 'Atlas', 'Harbor', 'Notes', 'Pricing', 'Survey', 'Garden', 'Ledger', 'Orbit', 'Studio'];
const TOPICS = ['Updating the onboarding copy', 'Fixing the header layout', 'Reviewing the release notes', 'Writing tests for the parser',
  'Tidying the changelog', 'Renaming the settings keys', 'Checking the build output', 'Drafting the FAQ section'];

function base(id, sid, name, group, kind, over = {}) {
  const feed = Array.from({ length: 16 }, (_, i) => ({ at: NOW - (16 - i) * 30_000, text: `${TOPICS[i % TOPICS.length]} (step ${i + 1})` }));
  return {
    id, sessionId: sid, name, glyphSvg: '<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="6"/></svg>', group, kind,
    detail: { kind: 'doing', text: TOPICS[Math.floor(rnd() * TOPICS.length)] }, meta: 'Claude Code · opus', certainty: 'certain',
    ageMs: 60_000, elapsedMs: null, inPlugin: id.startsWith('p:'), active: false, workflows: [],
    where: id.startsWith('p:') ? 'Obsidian · terminal 2/6' : 'Terminal · ttys004', verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null, cwd: `/Users/nobody/work/${name.toLowerCase()}`, model: 'opus 4.7', lastActive: NOW - 60_000,
    closed: false, closedAt: null, resumable: false, watched: false, provider: 'claude', feed, activity: feed.map((f) => f.at),
    errors: [], project: { id: `pr_${hex(8)}`, label: name.toLowerCase() }, branch: 'main', canInterrupt: false, tasks: null,
    report: { topic: 'work', now: 'busy', question: '' }, client: id.startsWith('p:') ? 'obsidian' : 'terminal',
    ...over,
  };
}

export function makeAgents() {
  seed = 7;
  const rows = [];
  const q = (sid, question, n) => ({ id: uuid(), type: 'question', via: 'hook', tool: 'AskUserQuestion', summary: question,
    questions: [{ question, header: 'Choice', options: Array.from({ length: n }, (_, i) => ({ label: `Option ${String.fromCharCode(65 + i)}`, description: 'A short note' })), multiSelect: false }] });
  // 6 interaktywnych żywych.
  const s1 = uuid();
  rows.push(base('p:1:1', s1, 'Docs', 'needs', 'interactive', { ageMs: 240_000, lastActive: NOW - 240_000, request: q(s1, 'Which heading style should the guide use?', 3),
    detail: { kind: 'answer', text: 'Which heading style should the guide use?' } }));
  const s2 = uuid();
  rows.push(base('p:1:2', s2, 'Landing', 'needs', 'interactive', { ageMs: 90_000, lastActive: NOW - 90_000,
    request: { id: uuid(), type: 'permission', via: 'hook', tool: 'Bash', summary: 'npm run build -- --verbose', description: 'Rebuild the site' },
    detail: { kind: 'confirm', text: 'npm run build -- --verbose' } }));
  rows.push(base('p:1:3', uuid(), 'Deck', 'working', 'interactive', { ageMs: 2_000, lastActive: NOW - 2_000, elapsedMs: 300_000, canInterrupt: true,
    tasks: { done: 2, total: 4, current: 'Exporting slides from /Users/nobody/work/deck/out/final.pdf\u0007 now' } }));
  rows.push(base('c:' + uuid(), null, 'Atlas', 'working', 'interactive', { ageMs: 8_000, lastActive: NOW - 8_000, elapsedMs: 50_000, where: 'Terminal · ttys007' }));
  rows.push(base('p:2:1', uuid(), 'Harbor', 'done', 'interactive', { ageMs: 600_000, lastActive: NOW - 600_000, detail: { kind: 'done', text: 'Finished: release notes are ready' } }));
  rows.push(base('p:2:2', uuid(), 'Notes', 'idle', 'interactive', { ageMs: 3_600_000, lastActive: NOW - 3_600_000, provider: 'codex', detail: { kind: 'done', text: 'Waiting for the next task' } }));
  for (const r of rows) if (r.id.startsWith('c:')) r.sessionId = r.id.slice(2);
  // 8 w tle: jeden czeka na pytanie, reszta pracuje albo stoi.
  const sb = uuid();
  rows.push(base(`c:${sb}`, sb, 'Survey', 'needs', 'background', { ageMs: 120_000, lastActive: NOW - 120_000, request: q(sb, 'Ship the survey today?', 2), where: 'background' }));
  for (let i = 0; i < 7; i++) {
    const sid = uuid();
    rows.push(base(`c:${sid}`, sid, `${WORDS[(i + 6) % WORDS.length]} job ${i + 1}`, i % 2 ? 'idle' : 'working', 'background',
      { ageMs: 10_000 * (i + 1), lastActive: NOW - 10_000 * (i + 1), where: 'background', client: 'background' }));
  }
  // 488 zamkniętych (pamięć sesji tablicy).
  for (let i = 0; i < 488; i++) {
    const sid = uuid();
    rows.push(base(`c:${sid}`, sid, `${WORDS[i % WORDS.length]} ${i + 1}`, i % 3 ? 'idle' : 'done', i % 5 ? 'interactive' : 'background',
      { feed: [{ at: NOW - (i + 1) * 3_600_000, text: 'Session ended' }], activity: [NOW - (i + 1) * 3_600_000], closed: true, closedAt: NOW - (i + 1) * 3_600_000, resumable: true, ageMs: (i + 1) * 3_600_000, lastActive: NOW - (i + 1) * 3_600_000 }));
  }
  return { now: NOW, agents: rows };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const body = makeAgents();
  const file = join(here, 'agents-502.json');
  writeFileSync(file, JSON.stringify(body) + '\n');
  console.log(`[fixture] ${file}: ${body.agents.length} wierszy, ${body.agents.filter((a) => !a.closed).length} żywych, ${Buffer.byteLength(JSON.stringify(body))} B`);
}
