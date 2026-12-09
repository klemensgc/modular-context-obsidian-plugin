// WP-REMOTE 2B: atrapa furtki dla strony telefonu (plan §4, §6–§8). Tylko 127.0.0.1, port z puli 47980–47994.
// PRAWDZIWA weryfikacja dowodu zapisu urządzenia i podpisu koperty (node:crypto, ECDSA P-256 P1363), żeton sesji
// w formacie mo1 (HMAC-SHA256), okno seq, zegar Maca z przesunięciem (clock-skew). Hasło testowe w czystej postaci
// (atrapa nie liczy PBKDF2 — to robi prawdziwa furtka). Stan agentów skryptowany: Docs (pytanie), Landing (pracuje 2/4,
// w drugim kroku prosi o zgodę), Deck (skończony), dwóch bezczynnych, 8 ukrytych; Mac „Studio Mac”.
// Sterowanie scenariuszem: POST /__test/<krok> i GET /__test/log (istnieją tylko w atrapie). Pliki strony prosto z files/.
//
// Użycie samodzielne: node src/remote-page/testing/mock-gate.mjs [--port 47980]  (hasło: TEST_PASSWORD niżej)
import { createHash, createHmac, createPublicKey, randomBytes, timingSafeEqual, verify as cryptoVerify } from 'node:crypto';
import { createServer } from 'node:http';
import { deflateSync } from 'node:zlib';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const FILES = resolve(HERE, '../files');
const FONT = resolve(HERE, '../../core/assets/inter-tight.ttf');
export const TEST_PASSWORD = 'quiet harbor lantern 7';
export const MAC = { id: 'mac_00112233445566ff', name: 'Studio Mac' };
const POOL = [47980, 47994];

const CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; "
  + "manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

const STATIC = new Map([
  ['/r/', ['app.html.txt', 'text/html; charset=utf-8']],
  ['/r/app.css', ['app.css.txt', 'text/css; charset=utf-8']],
  ['/r/app.js', ['app.js.txt', 'text/javascript; charset=utf-8']],
  ['/r/glauka.js', ['glauka.js.txt', 'text/javascript; charset=utf-8']],
  ['/r/sw.js', ['sw.js.txt', 'text/javascript; charset=utf-8']],
  ['/r/manifest.webmanifest', ['manifest.webmanifest.txt', 'application/manifest+json; charset=utf-8']],
  ['/r/icon-180.png', ['icon-180.png', 'image/png']],
  ['/r/icon-192.png', ['icon-192.png', 'image/png']],
  ['/r/icon-512.png', ['icon-512.png', 'image/png']],
  ['/r/inter-tight.ttf', [FONT, 'font/ttf']],
]);

const b64u = (b) => Buffer.from(b).toString('base64url');
const sha256b64 = (s) => createHash('sha256').update(s).digest('base64url');

export function envelopeSigningString(e) {
  return `mo-remote-v1\n${e.mac}\n${e.dev}\n${e.seq}\n${e.ts}\n${e.enc}\n${e.kind}\n${sha256b64(Buffer.from(e.body, 'utf8'))}`;
}
export function enrollProofString(macId, nonce, signPub) {
  const xy = Buffer.concat([Buffer.from(signPub.x, 'base64url'), Buffer.from(signPub.y, 'base64url')]);
  return `mo-remote-enroll-v1\n${macId}\n${nonce}\n${sha256b64(xy)}`;
}
export function verifyP256(pub, data, sig) {
  if (typeof sig !== 'string' || !/^[A-Za-z0-9_-]{86}$/.test(sig)) return false;
  try {
    const key = createPublicKey({ key: { kty: 'EC', crv: 'P-256', x: pub.x, y: pub.y }, format: 'jwk' });
    return cryptoVerify('sha256', Buffer.from(data, 'utf8'), { key, dsaEncoding: 'ieee-p1363' }, Buffer.from(sig, 'base64url'));
  } catch { return false; }
}

/** Sztuczny arkusz Glauki do testów (PNG 8×11 komórek po 4×4 px; komórka ma kolor kolumny). Nie jest arkuszem
 *  właściciela — strona sprawdza tylko, że rysuje wycinek arkusza podanego przez furtkę. */
export function testPetSheet() {
  const w = 32, h = 48, raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const o = y * (w * 4 + 1) + 1 + x * 4, c = Math.floor(x / 4);
    raw[o] = 60 + c * 25; raw[o + 1] = 120; raw[o + 2] = 200 - c * 20; raw[o + 3] = 255;
  }
  const crcT = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const l = Buffer.alloc(4); l.writeUInt32BE(d.length); const td = Buffer.concat([Buffer.from(t), d]); const c = Buffer.alloc(4); c.writeUInt32BE(crc(td)); return Buffer.concat([l, td, c]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

class Fail extends Error { constructor(status, code, extra = {}) { super(code); this.status = status; this.code = code; this.extra = extra; } }

/** Scenariusz agentów (zmyślone dane). */
function initialAgents(t0) {
  return [
    { id: 'p:1:1', name: 'Docs', group: 'needs', provider: 'claude', where: 'Obsidian', project: 'docs', line: 'Which format should the summary use?',
      at: t0 - 4 * 60000, progress: null, ask: 'question', requestId: 'req-docs-1', prompt: 'now', promptReason: null, canInterrupt: false, followed: true,
      model: 'claude', feed: [{ at: t0 - 6 * 60000, text: 'Read 14 notes in the docs folder.' }, { at: t0 - 4 * 60000, text: 'Drafted the outline.' }],
      question: { requestId: 'req-docs-1', parts: [{ text: 'Which format should the summary use?', header: 'Format', multi: false,
        options: [{ label: 'Short list', description: 'Five bullet points' }, { label: 'Full report' }, { label: 'Table' }] }] } },
    { id: 'p:1:2', name: 'Landing', group: 'working', provider: 'claude', where: 'Terminal', project: 'landing', line: 'Updating the pricing section',
      at: t0 - 2 * 60000, progress: { done: 2, total: 4 }, ask: null, requestId: null, prompt: 'queue', promptReason: 'not-idle', canInterrupt: true, followed: false,
      model: 'claude', feed: [{ at: t0 - 3 * 60000, text: 'Changed the hero copy.' }, { at: t0 - 2 * 60000, text: 'Updating the pricing section.' }] },
    { id: 'p:1:3', name: 'Deck', group: 'done', provider: 'claude', where: 'Obsidian', project: 'deck', line: 'Finished: 12 slides exported',
      at: t0 - 11 * 60000, progress: null, ask: null, requestId: null, prompt: 'now', promptReason: null, canInterrupt: false, followed: true,
      model: 'claude', feed: [{ at: t0 - 11 * 60000, text: 'Finished: 12 slides exported.' }] },
    { id: 'p:1:4', name: 'Notes', group: 'idle', provider: 'claude', where: 'Obsidian', project: null, line: 'Waiting for a prompt',
      at: t0 - 50 * 60000, progress: null, ask: null, requestId: null, prompt: 'now', promptReason: null, canInterrupt: false, followed: false, model: 'claude', feed: [] },
    { id: 'c:sess-scratch', name: 'Scratch', group: 'idle', provider: 'codex', where: 'Terminal', project: null, line: 'Waiting for a prompt',
      at: t0 - 95 * 60000, progress: null, ask: null, requestId: null, prompt: 'no', promptReason: 'unsupported', canInterrupt: false, followed: false, model: 'codex', feed: [] },
  ];
}

/** TELEFON-K1: sceny z makiet (zmyślone dane) — ekran startowy, karty, szuflada, stany. */
const Q_DOCS = { requestId: 'req-pr-1', parts: [{ text: 'Open the PR against main or the release branch?', multi: false,
  options: [{ label: 'main', description: 'Ships with tonight’s release' }, { label: 'release/2.1' }, { label: 'Don’t open yet' }] }] };
function row(id, name, group, line, ago, extra = {}) {
  const t0 = Date.now();
  return { id, name, group, provider: 'claude', where: 'Obsidian', project: extra.project ?? name.toLowerCase(), line, at: t0 - ago, progress: null,
    ask: null, requestId: null, prompt: group === 'working' ? 'queue' : 'now', promptReason: group === 'working' ? 'not-idle' : null,
    canInterrupt: group === 'working', followed: false, model: 'claude', strip: 'main', feed: [], ...extra };
}
function docsAsking(ago = 2 * 60000) {
  return row('c:docs', 'Docs', 'needs', 'Open the PR against main or the release branch?', ago,
    { ask: 'question', requestId: Q_DOCS.requestId, question: Q_DOCS, project: 'main', progress: { done: 5, total: 6 },
      feed: [{ at: Date.now() - 3 * 60000, text: 'Branch is ready · 14 files changed' }] });
}
function landingAsking(ago = 11000, command = 'npm run build -- --verbose', more = {}) {
  return row('c:landing', 'Landing', 'needs', 'Wants to run a command', ago,
    { ask: 'permission', requestId: 'req-run-1', permission: { requestId: 'req-run-1', tool: 'Bash', description: 'Rebuild the landing page', command, ...more } });
}
const SCENES = {
  quiet: () => [row('c:landing', 'Landing', 'working', 'Rebuilding the hero section', 42000, { progress: { done: 2, total: 5 } }),
    row('c:deck', 'Deck', 'working', 'Updating the charts on slide 7', 3 * 60000, { progress: { done: 3, total: 7 } }),
    row('c:report', 'Report', 'done', 'Report drafted · 14 pages', 60000)],
  two: () => [docsAsking(), landingAsking(), row('c:deck', 'Deck', 'working', 'Updating the charts on slide 7', 3 * 60000, { progress: { done: 3, total: 7 } })],
  five: () => [docsAsking(), row('c:landing', 'Landing', 'working', 'Rebuilding the hero section', 42000),
    row('c:deck', 'Deck', 'working', 'Updating the charts on slide 7', 3 * 60000),
    row('c:report', 'Report', 'done', 'Report drafted · 14 pages', 60000),
    row('c:notes', 'Notes', 'idle', 'Idle since 13:20', 48 * 60000),
    row('c:scout', 'Scout', 'idle', 'Checking the export script', 70 * 60000, { provider: 'codex', strip: 'recent', prompt: 'no', promptReason: 'unsupported', model: 'codex' }),
    row('c:charts', 'Charts', 'idle', 'Waiting for a prompt', 90 * 60000, { strip: 'recent' }),
    row('c:pricing', 'Pricing', 'idle', 'Waiting for a prompt', 120 * 60000, { strip: null })],
  masked: () => [landingAsking(20000, 'curl -X POST https://deploy.example.test/hook \\\n  -H "Authorization: Bearer [hidden]" \\\n  -F file=@dist.zip', { masked: true, description: 'Upload the build' }),
    row('c:deck', 'Deck', 'working', 'Updating the charts on slide 7', 3 * 60000)],
  permission: () => [landingAsking(), row('c:docs', 'Docs', 'done', 'PR opened against main', 60000)],
  codex: () => [row('c:scout', 'Scout', 'working', 'Checking the export script', 2 * 60000, { provider: 'codex', prompt: 'no', promptReason: 'unsupported', model: 'codex', canInterrupt: false })],
  none: () => [],
};
/** Realistyczna, zmyślona rozmowa jak w makietach (zwykłe sceny i zrzuty 27, 28, 31). Kształt elementów jak w kontrakcie §3.3. */
function realTranscript(id, n, t0) {
  const items = []; let off = 1000;
  const push = (o) => { off += 1000; items.push({ id: `o${off}`, ...o }); };
  const pool = [
    ['Use the brand palette on slides 3–9.', 'Slides 3–9 use the new palette.', ['Read palette.json', 'Edit slide-3.json', 'Edit slide-9.json']],
    ['Make the titles one size smaller.', 'Titles are 28 px on every slide now.', null],
    ['Is the March export in the repo?', 'Yes, it is in data/march.csv. 1,204 rows, no gaps.', ['Read march.csv']],
    ['Start with the revenue chart.', 'Revenue chart is rebuilt as bars, one colour per region.', ['Read march.csv', 'Edit revenue.json', '$ npm run charts']],
    ['Check slide 5 at phone width.', 'Slide 5 fits at 390 px. The legend wraps to two lines.', ['$ npm run preview -- --slide 5']],
    ['Shorten the legend labels.', 'Legend labels are short names now: North, South, West.', ['Edit regions.json']],
  ];
  const older = Math.max(0, n - 8);
  for (let i = 0; i < older; i += 2) {
    const [p, a, tools] = pool[(i / 2) % pool.length];
    const at = t0 - 15 * 3600000 - (older - i) * 5 * 60000;
    push({ t: 'user', at, text: p });
    if (tools) push({ t: 'tools', at: at + 20000, n: tools.length, steps: tools.map((label, k) => ({ ref: `${off + k}:toolu_${i}_${k}`, label, state: 'ok', at: at + 20000 + k * 15000 })) });
    push({ t: 'agent', at: at + 90000, text: a });
  }
  const m = (min) => t0 - min * 60000;
  if (id === 'c:docs') {
    push({ t: 'user', at: m(31), text: 'Split the auth guide into two pages and open a PR.' });
    push({ t: 'agent', at: m(30), text: 'I’ll split it at the token section and keep the old URL as a redirect.' });
    push({ t: 'tools', at: m(29), n: 9, steps: ['Read auth.md', 'Edit auth.md', 'Edit tokens.md', 'Edit redirects.json', '$ npm run docs:build', 'Edit nav.json', '$ npm test', 'Read CHANGELOG.md', '$ git status'].map((label, k) => ({ ref: `${off + 10 + k}:toolu_d${k}`, label, state: 'ok', at: m(29) + k * 40000 })) });
    push({ t: 'agent', at: m(3), text: 'Branch is ready. 14 files changed, tests pass.' });
  } else if (id === 'c:deck') {
    push({ t: 'user', at: m(26), text: 'Fix the labels on slide 7. Don’t commit.' });
    push({ t: 'tools', at: m(25), n: 4, steps: [
      { ref: `${off + 11}:toolu_k1`, label: 'Read slide-7.json', state: 'ok', at: m(25) },
      { ref: `${off + 12}:toolu_k2`, label: '$ npm run charts -- --slide 7', state: 'ok', at: m(24) },
      { ref: `${off + 13}:toolu_k3`, label: 'Edit slide-7.json', state: 'ok', at: m(23) },
      { ref: `${off + 14}:toolu_k4`, label: '$ npm run charts -- --slide 7', state: 'ok', at: m(22) }] });
    push({ t: 'agent', at: m(21), text: 'Labels no longer overlap. Nothing is committed.' });
    push({ t: 'user', at: m(9), text: 'Now the regions chart. Same rules.' });
    push({ t: 'agent', at: m(8), text: 'I’ll rebuild it from the March export. Bars instead of lines, one colour per region.' });
    push({ t: 'tools', at: m(3), n: 3, steps: [
      { ref: `${off + 21}:toolu_r1`, label: 'Read regions.json', state: 'ok', at: m(3) },
      { ref: `${off + 22}:toolu_r2`, label: 'Edit regions.json', state: 'ok', at: m(2) },
      { label: '$ npm run charts -- --slide 8', state: 'running', at: m(1) }] });
  } else {
    push({ t: 'user', at: m(47), text: 'Open the PR and stop there.' });
    push({ t: 'tools', at: m(46), n: 5, steps: ['$ git push', '$ gh pr create', 'Read CHANGELOG.md', 'Edit CHANGELOG.md', '$ git push'].map((label, k) => ({ ref: `${off + 30 + k}:toolu_h${k}`, label, state: 'ok', at: m(46) + k * 30000 })) });
    push({ t: 'agent', at: m(44), text: 'PR #212 is open against main. The old URL redirects to the new token page.' });
  }
  return items;
}
/** Zmyślony transkrypt testowy (kontrakt §3.3): n wiadomości na przemian, ostatnia „word ×400” — tylko po kroku transcript-long (test „Show all”, „Earlier”). */
function mockTranscript(n, t0) {
  const items = [];
  for (let i = 0; i < n; i++) {
    const at = t0 - (n - i) * 4 * 60000 - (i < n / 2 ? 3 * 3600000 : 0);
    const off = 1000 + i * 1000;
    if (i % 2 === 0) items.push({ t: 'user', id: `o${off}`, at, text: `Prompt ${i + 1}: split the auth guide and open a PR.` });
    else {
      if (i % 3 === 0) items.push({ t: 'tools', id: `o${off - 500}`, at: at - 30000, n: 2, steps: [
        { ref: `${off - 400}:toolu_${String(i).padStart(4, '0')}`, label: '$ npm run build', state: 'ok', at: at - 30000 },
        { ref: `${off - 300}:toolu_${String(i).padStart(4, '0')}b`, label: 'Edit auth.md', state: i % 9 === 0 ? 'error' : 'ok', at: at - 20000 }] });
      items.push({ t: 'agent', id: `o${off}`, at, text: `Answer ${i + 1}. I split it at the token section and kept the old URL as a redirect.`,
        ...(i === n - 1 ? { text: 'Long answer. ' + 'word '.repeat(400), cut: 1200 } : {}) });
    }
  }
  return items;
}
function historyItems(n) {
  const names = [['Auth guide', 'Split into two pages · PR #212'], ['Pricing', 'Draft ready for review'], ['Onboarding', 'Closed after the review'],
    ['Charts', 'Colours fixed on slides 3–9'], ['Landing v1', 'Hero copy shipped'], ['Docs index', 'Links checked'], ['Invoices', 'Export done'],
    ['Scout', 'Search notes'], ['Deck v2', 'Twelve slides exported'], ['Footer', 'Links fixed'], ['Report', 'Monthly report drafted'],
    ['Notes', 'Inbox sorted'], ['Prices', 'Table updated'], ['Hooks', 'Hooks installed']];
  const d0 = new Date(); d0.setHours(14, 20, 0, 0);
  const t = [d0.getTime(), d0.getTime() - (3 * 60 + 15) * 60000];
  const y = new Date(d0); y.setDate(y.getDate() - 1); y.setHours(18, 40, 0, 0);
  for (let i = 0; i < 12; i++) t.push(y.getTime() - i * 2.5 * 3600000);
  return names.slice(0, n).map(([name, line], i) => ({ id: `c:hist-${String(i).padStart(4, '0')}-4888-8999-aaaaaaaaaaaa`, name, line, provider: 'claude', where: 'Obsidian',
    project: 'Docs', model: 'opus', endedAt: t[i], lastActive: t[i] - 60000, transcript: true }));
}

export function createMockGate(opts = {}) {
  const password = opts.password ?? TEST_PASSWORD;
  const sessionKey = randomBytes(32);
  let port = opts.port ?? null;
  let server = null;
  const sockets = new Set();
  let clockSkewMs = 0;                       // przesunięcie zegara „Maca” (test clock-skew)
  const macNow = () => Date.now() + clockSkewMs;
  const nonces = new Map();
  const devices = new Map();                 // id → {id, name, kind, signPub, ecdhPub, revoked}
  const seqs = new Map();                    // id → Set
  const log = { calls: [], decisions: [], prompts: [], interrupts: [], logins: [], counts: {}, closed: [], undone: [] };
  let agents = initialAgents(Date.now());
  let queue = [];
  let hidden = 8;
  let waiters = [];
  let history = historyItems(14);
  // Prośby od osób (Multiplayer): tylko to, co podaje furtka — imię, rodzaj, termin; bez treści.
  let people = [];
  const transcripts = new Map();
  let longTranscripts = false;
  let promptDelayMs = 0;                     // TELEFON-K1: zrzut „Sending…” (wolna odpowiedź Maca)
  // Następny `prompt` dociera do „Maca”, ale odpowiedź ginie (zerwane połączenie). Przeglądarka sama ponawia żądanie na
  // zerwanym połączeniu, więc odpowiedzi giną przez 1,5 s od pierwszej utraty.
  let loseNextPrompt = false, loseUntil = 0;
  // Etap I: zamykanie z karencją (atrapa focus.close — nic nie sygnalizuje), schowania, limit akcji.
  const closing = new Map();                 // closeId → { ids, timer, dev }
  let closeGraceMs = 5000;
  let closeFails = new Set();                // id, których „proces” nie kończy się (zostają po karencji)
  const actionTimes = new Map();             // dev → [ts]
  // Glauka: arkusz z opcji (Buffer, typ z nagłówka) albo null = brak arkusza; bilety jak w furtce (tylko dla urządzenia).
  let petSheet = opts.petSheet === undefined ? testPetSheet() : opts.petSheet;
  const petTickets = new Map();              // bilet → dev id

  // ── widok (plan §8.3) ──
  function view() {
    const order = { needs: 0, working: 1, done: 2, idle: 3 };
    const rows = agents.slice().sort((a, b) => order[a.group] - order[b.group] || (a.group === 'needs' ? a.at - b.at : b.at - a.at));
    const pub = rows.map((a) => ({ id: a.id, name: a.name, group: a.group, provider: a.provider, where: a.where, project: a.project, line: a.line,
      at: a.at, elapsedMs: null, progress: a.progress, ask: a.ask, requestId: a.requestId, prompt: a.prompt, promptReason: a.promptReason,
      canInterrupt: a.canInterrupt, queued: queue.filter((q) => q.agentId === a.id && q.state === 'queued').length, followed: a.followed,
      ...(a.strip !== undefined ? { strip: a.strip } : {}), ...closeFlags(a) }));
    const counts = { needs: 0, working: 0, done: 0, idle: 0, hidden };
    for (const a of pub) if (!a.tidied) counts[a.group]++;
    const q = queue.filter((x) => x.state !== 'canceled').map(({ text, ...rest }) => rest);
    const live = people.filter((p) => p.expiresAt > macNow());
    const base = { v: 1, mac: MAC, counts, agents: pub, queue: q, history: { count: history.length }, ...(live.length ? { people: live } : {}) };
    const rev = createHash('sha1').update(JSON.stringify(base)).digest('hex').slice(0, 12);
    const t = macNow();
    for (const a of base.agents) a.elapsedMs = Math.max(0, t - a.at);
    return { v: 1, rev, now: t, ...base };
  }
  function closingIds() { const out = new Set(); for (const c of closing.values()) for (const id of c.ids) out.add(id); return out; }
  function closeFlags(a) {
    const tidied = a.tidied === true;
    return { canClose: a.provider !== 'codex' && !closingIds().has(a.id), canHide: (a.group === 'done' || a.group === 'idle') && !a.followed && !tidied, tidied };
  }
  function takeAction(dev) {
    const t = Date.now(), list = (actionTimes.get(dev.id) ?? []).filter((x) => x > t - 60000);
    if (list.length >= 30) throw new Fail(429, 'rate-limited', { retryAfterMs: list[0] + 60000 - t });
    list.push(t); actionTimes.set(dev.id, list);
  }
  function schedule(ids, dev) {
    const closeId = randomBytes(16).toString('hex').replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-');
    const at = Date.now() + closeGraceMs;
    const timer = setTimeout(() => {
      closing.delete(closeId);
      for (const id of ids) {
        if (closeFails.has(id)) continue;
        const a = agents.find((x) => x.id === id);
        if (!a) continue;
        agents = agents.filter((x) => x.id !== id);
        history.unshift({ id: a.id, name: a.name, provider: a.provider ?? 'claude', line: a.line, endedAt: Date.now(), transcript: true });
        log.closed.push(id);
      }
      changed();
    }, closeGraceMs);
    closing.set(closeId, { ids, timer, dev: dev.id });
    return { closeId, at, ids };
  }
  function changed() {
    const w = waiters; waiters = [];
    for (const f of w) f();
  }
  function agent(id) { const a = agents.find((x) => x.id === id); if (!a) throw new Fail(404, 'unknown'); return a; }

  // Dyspozytor kolejki: czoło kolejki agenta gotowego (prompt:"now") wychodzi samo.
  function dispatch() {
    let any = false;
    for (const a of agents) {
      if (a.prompt !== 'now' || a.ask) continue;
      const head = queue.find((q) => q.agentId === a.id && q.state === 'queued');
      if (!head) continue;
      head.state = 'sent'; head.sentAt = Date.now();
      log.prompts.push({ id: a.id, text: head.text, via: 'queue', queueId: head.id });
      any = true;
    }
    if (any) changed();
  }

  // ── rodzaje koperty (plan §8.2) ──
  const kinds = {
    'pet.get': (b, dev) => {
      if (!petSheet) return { pet: null };
      const t = `${dev.id}.${b64u(randomBytes(12))}`;
      petTickets.set(t, dev.id);
      return { pet: { url: `/r/pet/glauka?t=${t}`, cols: 8, cellW: 192, cellH: 208 } };
    },
    'state.get': async (b, dev, res) => {
      const v = view();
      const since = typeof b.since === 'string' ? b.since : null;
      const waitMs = Math.max(0, Math.min(25000, Number(b.waitMs) || 0));
      if (!since || since !== v.rev || waitMs === 0) return since === v.rev ? { unchanged: true, rev: v.rev } : { state: v };
      await new Promise((r) => {
        const done = () => { clearTimeout(t); r(); };
        const t = setTimeout(() => { waiters = waiters.filter((x) => x !== done); r(); }, waitMs);
        waiters.push(done);
        res.on('close', done);
      });
      const v2 = view();
      return v2.rev === since ? { unchanged: true, rev: v2.rev } : { state: v2 };
    },
    'agent.get': (b) => {
      const a = agent(b.id);
      const row = view().agents.find((x) => x.id === a.id);
      return { agent: { ...row, model: a.model, branch: null, feed: a.feed.slice(-12),
        question: a.ask === 'question' ? a.question : null, permission: a.ask === 'permission' ? a.permission : null,
        transcript: a.provider === 'codex' ? { available: false, reason: 'codex' } : { available: true },
        input: { ready: a.prompt === 'now', reason: a.promptReason, maxChars: 4000, multiline: true },
        queue: view().queue.filter((q) => q.agentId === a.id) } };
    },
    answer: (b) => {
      const a = agent(b.id);
      if (!a.ask) throw new Fail(409, 'not-waiting');
      if (a.ask !== 'question') throw new Fail(409, a.ask === 'plan' ? 'plan-in-terminal' : 'not-a-question');
      if (typeof b.requestId !== 'string' || b.requestId !== a.requestId) throw new Fail(409, 'changed');
      const n = ['option', 'text', 'answers'].filter((k) => b[k] !== undefined).length;
      if (n !== 1) throw new Fail(400, 'bad-request');
      const parts = a.question.parts;
      if (parts.length > 1 && b.answers === undefined) throw new Fail(409, 'multi-part');
      if (b.option !== undefined) {
        const opts = Array.isArray(b.option) ? b.option : [b.option];
        if (Array.isArray(b.option) && !parts[0].multi) throw new Fail(400, 'not-multi');
        if (opts.some((i) => !Number.isInteger(i) || i < 0 || i >= parts[0].options.length)) throw new Fail(400, 'bad-option');
      }
      if (b.answers !== undefined && (!Array.isArray(b.answers) || b.answers.length !== parts.length)) throw new Fail(400, 'bad-answer');
      log.decisions.push({ kind: 'answer', id: a.id, requestId: b.requestId, option: b.option, text: b.text, answers: b.answers });
      a.ask = null; a.requestId = null; a.question = null; a.group = 'working'; a.prompt = 'queue'; a.promptReason = 'not-idle';
      a.canInterrupt = true; a.line = 'Writing the summary'; a.at = Date.now(); a.progress = { done: 1, total: 3 };
      a.feed.push({ at: Date.now(), text: 'Got an answer from your phone.' });
      changed();
      return { via: 'decision' };
    },
    permission: (b) => {
      const a = agent(b.id);
      if (a.ask !== 'permission') throw new Fail(409, a.ask === 'plan' ? 'plan-in-terminal' : 'not-waiting');
      if (typeof b.requestId !== 'string' || b.requestId !== a.requestId) throw new Fail(409, 'changed');
      if (typeof b.allow !== 'boolean') throw new Fail(400, 'bad-request');
      if (b.allow && a.permission.truncated) throw new Fail(409, 'truncated');
      if (b.allow && a.permission.masked) throw new Fail(409, 'masked');
      log.decisions.push({ kind: 'permission', id: a.id, requestId: b.requestId, allow: b.allow });
      a.ask = null; a.requestId = null; a.permission = null; a.group = 'working'; a.line = b.allow ? 'Running the build' : 'Skipped the build';
      a.at = Date.now(); a.progress = { done: 3, total: 4 }; a.prompt = 'queue'; a.promptReason = 'not-idle'; a.canInterrupt = true;
      changed();
      return { via: 'decision', allow: b.allow };
    },
    prompt: async (b, dev) => {
      if (promptDelayMs) await new Promise((r) => setTimeout(r, promptDelayMs));
      const a = agent(b.id);
      const text = typeof b.text === 'string' ? b.text.trim() : '';
      if (!text) throw new Fail(400, 'bad-text');
      if (text.length > 4000) throw new Fail(400, 'too-long', { max: 4000 });
      const dup = queue.find((q) => q.clientId === b.clientId && b.clientId);
      if (dup) return dup.state === 'queued' ? { result: 'queued', queueId: dup.id, position: 1, waitingFor: a.promptReason } : { result: 'sent', requestId: dup.id, queueId: dup.id };
      if (a.ask === 'question' || a.ask === 'permission') throw new Fail(409, 'pending-question');
      if (a.prompt === 'no') throw new Fail(409, 'cant-reach', { reason: a.promptReason });
      const id = `q_${randomBytes(6).toString('hex')}`;
      if (a.prompt === 'now') {
        queue.push({ id, agentId: a.id, preview: text.slice(0, 80), chars: text.length, createdAt: Date.now(), state: 'sent', reason: null, mine: true, clientId: b.clientId, text });
        log.prompts.push({ id: a.id, text, via: 'now' });
        a.group = 'working'; a.line = 'Working on your message'; a.at = Date.now(); a.prompt = 'queue'; a.promptReason = 'not-idle'; a.canInterrupt = true;
        changed();
        return { result: 'sent', requestId: id, queueId: id };
      }
      const mine = queue.filter((q) => q.agentId === a.id && q.state === 'queued');
      if (mine.length >= 5) throw new Fail(429, 'queue-full');
      queue.push({ id, agentId: a.id, preview: text.slice(0, 80), chars: text.length, createdAt: Date.now(), state: 'queued', reason: null, mine: true, clientId: b.clientId, text });
      changed();
      return { result: 'queued', queueId: id, position: mine.length + 1, waitingFor: a.promptReason };
    },
    'queue.cancel': (b) => {
      const q = queue.find((x) => x.id === b.queueId);
      if (!q) throw new Fail(404, 'unknown');
      if (q.state !== 'queued') throw new Fail(409, 'already-sent');
      q.state = 'canceled';
      log.calls.push({ kind: 'queue.cancel.done', queueId: q.id });
      changed();
      return { canceled: true };
    },
    interrupt: (b) => {
      const a = agent(b.id);
      if (a.group !== 'working' || !a.canInterrupt) throw new Fail(409, 'not-working');
      log.interrupts.push({ id: a.id });
      a.group = 'idle'; a.line = 'Turn stopped from your phone'; a.canInterrupt = false; a.progress = null; a.prompt = 'now'; a.promptReason = null; a.at = Date.now();
      changed(); dispatch();
      return { key: 'esc' };
    },
    hide: (b, dev) => {
      const a = agent(b.id);
      takeAction(dev);
      if (a.group === 'working') throw new Fail(409, 'working');
      if (a.group === 'needs') throw new Fail(409, 'needs-you');
      if (a.followed) throw new Fail(409, 'followed');
      a.tidied = true; changed();
      return { tidied: true };
    },
    unhide: (b) => { const a = agent(b.id); a.tidied = false; changed(); return { tidied: false }; },
    close: (b, dev) => {
      const a = agent(b.id);
      takeAction(dev);
      if (a.provider === 'codex') throw new Fail(409, 'unsupported');
      if (closingIds().has(a.id)) throw new Fail(409, 'already-closing');
      if ((a.group === 'working' || a.group === 'needs') && b.confirm !== true) throw new Fail(409, 'needs-confirm');
      const r = schedule([a.id], dev); changed();
      return r;
    },
    'close.done': (b, dev) => {
      takeAction(dev);
      const busy = closingIds();
      const ids = agents.filter((a) => a.group === 'done' && !a.followed && !a.tidied && a.provider !== 'codex' && !busy.has(a.id)).map((a) => a.id).slice(0, 64);
      if (!ids.length) throw new Fail(409, 'nothing-to-close');
      const r = schedule(ids, dev); changed();
      return { ...r, asked: ids.length };
    },
    'close.undo': (b, dev) => {
      const c = closing.get(b.closeId);
      if (!c || c.dev !== dev.id) throw new Fail(410, 'too-late');
      clearTimeout(c.timer); closing.delete(b.closeId); log.undone.push(...c.ids); changed();
      return { undone: true };
    },
    'transcript.get': (b) => {
      const live = agents.find((x) => x.id === b.id);
      const ended = history.find((x) => x.id === b.id);
      if (!live && !ended) throw new Fail(404, 'unknown');
      if (live && live.provider === 'codex') throw new Fail(409, 'transcript-unavailable', { reason: 'codex' });
      const all = transcripts.get(b.id) ?? (transcripts.set(b.id, longTranscripts ? mockTranscript(live ? 60 : 30, Date.now()) : realTranscript(b.id, live ? 60 : 30, Date.now())), transcripts.get(b.id));
      const msgIdx = all.map((x, i) => (x.t === 'user' || x.t === 'agent' ? i : -1)).filter((i) => i >= 0);
      const limit = Math.max(1, Math.min(20, Number(b.limit) || 20));
      let end = all.length, start;
      if (typeof b.after === 'string') { start = Number(b.after.split('.')[2]); if (!Number.isInteger(start)) throw new Fail(409, 'cursor-stale'); end = all.length; }
      else {
        if (typeof b.before === 'string') { end = Number(b.before.split('.')[2]); if (!Number.isInteger(end)) throw new Fail(409, 'cursor-stale'); }
        const before = msgIdx.filter((i) => i < end);
        start = before.length > limit ? before[before.length - limit] : 0;
        while (start > 0 && all[start - 1].t === 'tools') start--;
      }
      const items = all.slice(start, end);
      const earlier = msgIdx.filter((i) => i < start).length;
      log.calls.push({ kind: 'transcript.page', id: b.id, n: items.length });
      return { session: { id: b.id, name: (live ?? ended).name, provider: 'claude', ended: !live, endedAt: live ? null : ended.endedAt },
        items, first: `c1.mock.${start}`, last: `c1.mock.${all.length}`, more: start > 0, earlier };
    },
    'transcript.tool': (b) => {
      if (typeof b.ref !== 'string') throw new Fail(400, 'bad-request');
      return { tool: 'Bash', error: false, output: { text: '> docs@2.3.0 build\n  pages     2 written\nupload: [redacted:bearer]', lines: 418, shown: 3, images: 0 }, masked: 1 };
    },
    'transcript.item': (b) => ({ text: 'Long answer. ' + 'word '.repeat(640) + 'The end.' }),
    'history.get': (b) => {
      const limit = Math.max(1, Math.min(30, Number(b.limit) || 10));
      let start = 0;
      if (typeof b.before === 'string') { start = Number(b.before.split('.')[1]); if (!Number.isInteger(start)) throw new Fail(400, 'bad-request'); }
      const page = history.slice(start, start + limit);
      const next = start + limit < history.length ? `h1.${start + limit}.mock` : null;
      return { sessions: page, total: history.length, next };
    },
    // Jak furtka: granica za całą bieżącą sekundą, więc pada też żeton wydany w tej samej sekundzie.
    'session.signout': (b, dev) => { dev.validAfter = Math.ceil(macNow() / 1000) * 1000 + 1; return {}; },
    'device.me': (b, dev) => ({ device: { id: dev.id, name: dev.name, kind: dev.kind, createdAt: dev.createdAt }, passkeys: 0, push: { enabled: false, subscribed: false } }),
  };

  // ── scenariusz (/__test/*) ──
  let tick = 0;
  const steps = {
    // pytanie Docs zmienia się w tle (nowe requestId, inna treść)
    'docs-changed': () => {
      const a = agents.find((x) => x.id === 'p:1:1');
      a.ask = 'question'; a.group = 'needs'; a.requestId = 'req-docs-2'; a.canInterrupt = false; a.progress = null; a.prompt = 'now'; a.promptReason = null; a.line = 'Which folder should the summary go to?';
      a.question = { requestId: 'req-docs-2', parts: [{ text: 'Which folder should the summary go to?', multi: false, options: [{ label: 'docs/summary' }, { label: 'notes/inbox' }] }] };
    },
    // Docs: pytanie wieloczęściowe z wyborem wielokrotnym w drugiej części
    'docs-multi': () => {
      const a = agents.find((x) => x.id === 'p:1:1');
      a.ask = 'question'; a.group = 'needs'; a.requestId = 'req-docs-3'; a.canInterrupt = false; a.progress = null; a.prompt = 'now'; a.promptReason = null; a.line = 'Two quick questions about the summary';
      a.question = { requestId: 'req-docs-3', parts: [
        { header: 'Length', text: 'How long should it be?', multi: false, options: [{ label: 'One page' }, { label: 'Two pages' }] },
        { header: 'Sections', text: 'Which sections should it include?', multi: true, options: [{ label: 'Goals' }, { label: 'Risks' }, { label: 'Next steps' }] }] };
    },
    // Landing: drugi krok prosi o zgodę
    'landing-permission': () => {
      const a = agents.find((x) => x.id === 'p:1:2');
      a.group = 'needs'; a.ask = 'permission'; a.requestId = `req-landing-${randomBytes(3).toString('hex')}`; a.line = 'Wants to run: npm run build';
      a.canInterrupt = false; a.progress = { done: 2, total: 4 }; a.at = Date.now();
      a.permission = { requestId: a.requestId, tool: 'Bash', description: 'Build the landing page',
        command: 'npm run build -- --out dist/landing && ls -la dist/landing | head -n 40' };
    },
    'landing-permission-long': () => {
      steps['landing-permission']();
      const a = agents.find((x) => x.id === 'p:1:2');
      a.permission.command = 'echo ' + 'x'.repeat(600) + ' …'; a.permission.truncated = true;
    },
    // Landing staje: gotowy na prompt (kolejka wychodzi sama)
    'landing-stop': () => {
      const a = agents.find((x) => x.id === 'p:1:2');
      a.group = 'done'; a.ask = null; a.requestId = null; a.permission = null; a.line = 'Finished: pricing section updated'; a.progress = null;
      a.prompt = 'now'; a.promptReason = null; a.canInterrupt = false; a.at = Date.now();
      setTimeout(dispatch, 300);
    },
    'landing-work': () => {
      const a = agents.find((x) => x.id === 'p:1:2');
      a.group = 'working'; a.ask = null; a.requestId = null; a.permission = null; a.line = 'Updating the pricing section'; a.progress = { done: 2, total: 4 };
      a.prompt = 'queue'; a.promptReason = 'not-idle'; a.canInterrupt = true; a.at = Date.now();
    },
    // wstrzyknięcie treści: nazwa agenta z HTML-em
    'xss': () => {
      const a = agents.find((x) => x.id === 'p:1:4');
      a.name = '<img src=x onerror="window.__pwned=1">'; a.group = 'done'; a.line = '<b onclick="window.__pwned=2">bold?</b>';
    },
    // Prośba od osoby: Nora pyta Twojego agenta (9 min do wygaśnięcia) albo Ciebie; „people-clear” = nic już nie czeka.
    'person-agent': () => { people = [{ peerId: 'peer_00000000000000a1', name: 'Nora', kind: 'agent', expiresAt: macNow() + 9 * 60000 - 1000 }]; },
    'person-question': () => { people = [{ peerId: 'peer_00000000000000a1', name: 'Nora', kind: 'question', expiresAt: macNow() + 9 * 60000 - 1000 }]; },
    'people-clear': () => { people = []; },
    'reset': () => { agents = initialAgents(Date.now()); queue = []; hidden = 8; history = historyItems(14); transcripts.clear(); longTranscripts = false; },
    'transcript-long': () => { longTranscripts = true; transcripts.clear(); },
    // nowa odpowiedź agenta w transkrypcie Deck (żywa sesja, dociąganie after)
    'deck-append': () => { const a = transcripts.get('c:deck'); if (a) a.push({ t: 'agent', id: `o${900000 + a.length}`, at: Date.now(), text: 'New reply from the agent.' }); },
    'history-empty': () => { history = []; },
    // Pracujący agent zmienia bieżący krok (na żywo co ~0,5 s): nowy rev, strona przerysowuje się przy otwartej szufladzie.
    'working-tick': () => { const a = agents.find((x) => x.group === 'working'); if (a) a.line = `Step ${(tick += 1)}`; },
    // usługa bez pasa widgetu: strip null u wszystkich (korekta 2 bramki)
    'strip-null': () => { for (const a of agents) a.strip = null; },
    'slow-prompt': () => { promptDelayMs = 6000; },
    'lose-next-prompt': () => { loseNextPrompt = true; },
    // Restart usługi: kolejka w pamięci znika bez dostawy.
    'queue-restart': () => { queue = []; },
    'fast-prompt': () => { promptDelayMs = 0; },
    // Report dostaje pytanie, o którym strona jeszcze nie wie (prompt → 409 pending-question)
    'report-asks': () => {
      const a = agents.find((x) => x.id === 'c:report');
      Object.assign(a, { group: 'needs', ask: 'question', requestId: 'req-rep-1', line: 'Which month should the report cover?',
        question: { requestId: 'req-rep-1', parts: [{ text: 'Which month should the report cover?', multi: false, options: [{ label: 'October' }, { label: 'November' }] }] } });
    },
    'history-full': () => { history = historyItems(14); },
    // Etap I: lista do zamykania — dwóch skończonych, śledzony skończony, pracujący, Codex skończony, bezczynny
    'scene-close': () => {
      agents = [docsAsking(),
        row('c:landing', 'Landing', 'working', 'Rebuilding the hero section', 42000, { progress: { done: 2, total: 5 } }),
        row('c:report', 'Report', 'done', 'Report drafted · 14 pages', 60000),
        row('c:charts', 'Charts', 'done', 'Charts exported', 2 * 60000),
        row('c:deck', 'Deck', 'done', 'Twelve slides exported', 3 * 60000, { followed: true }),
        row('c:scout', 'Scout', 'done', 'Checked the export script', 4 * 60000, { provider: 'codex', prompt: 'no', promptReason: 'unsupported', model: 'codex' }),
        row('c:notes', 'Notes', 'idle', 'Waiting for a prompt', 50 * 60000)];
      queue = []; hidden = 0; closeFails = new Set(); closeGraceMs = 5000;
      for (const c of closing.values()) clearTimeout(c.timer);
      closing.clear(); actionTimes.clear();
    },
    'close-fails': () => { closeFails = new Set(agents.map((a) => a.id)); },
    'close-fast': () => { closeGraceMs = 1200; },
    'landing-done': () => { const a = agents.find((x) => x.id === 'c:landing'); if (a) Object.assign(a, { group: 'done', canInterrupt: false, line: 'Finished', prompt: 'now', promptReason: null }); },
    'landing-busy': () => { const a = agents.find((x) => x.id === 'c:landing'); if (a) Object.assign(a, { group: 'working', canInterrupt: true, line: 'Rebuilding the hero section', prompt: 'queue', promptReason: 'not-idle' }); },
    'landing-gone': () => { agents = agents.filter((x) => x.id !== 'c:landing'); },
    'notes-active': () => { const a = agents.find((x) => x.id === 'c:notes'); if (a) Object.assign(a, { group: 'working', tidied: false, line: 'Working again', canInterrupt: true }); },
    'reverse-order': () => { agents.reverse(); for (const [i, a] of agents.entries()) a.at = Date.now() - i * 1000; },
    ...Object.fromEntries(Object.entries(SCENES).map(([k, f]) => [`scene-${k}`, () => { agents = f(); queue = []; hidden = k === 'five' ? 1 : 0; }])),
  };

  function headers(extra = {}) {
    return { 'Content-Security-Policy': CSP, 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', 'X-Frame-Options': 'DENY', ...extra };
  }
  function json(res, status, obj) {
    const body = Buffer.from(JSON.stringify(obj));
    res.writeHead(status, headers({ 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Length': body.length }));
    res.end(body);
  }
  function readBody(req) {
    return new Promise((resolve, reject) => {
      const chunks = []; let n = 0;
      req.on('data', (c) => { n += c.length; if (n > 64 * 1024) { reject(new Error('too-large')); req.destroy(); } else chunks.push(c); });
      req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      req.on('error', reject);
    });
  }
  function origin() { return `http://localhost:${port}`; }

  function issue(devId) {
    const iat = Math.max(Math.ceil(macNow() / 1000), Math.ceil((devices.get(devId)?.validAfter ?? 0) / 1000)), exp = iat + 30 * 24 * 3600;
    const pre = `mo1.${devId}.${iat}.${exp}.${b64u(randomBytes(12))}`;
    return { token: `${pre}.${createHmac('sha256', sessionKey).update(pre).digest('base64url')}`, exp: exp * 1000 };
  }
  function checkToken(tok, devId) {
    const m = /^mo1\.(dev_[0-9a-f]{16})\.(\d+)\.(\d+)\.([A-Za-z0-9_-]{16})\.([A-Za-z0-9_-]{43})$/.exec(String(tok));
    if (!m || m[1] !== devId) return false;
    const pre = tok.slice(0, tok.lastIndexOf('.'));
    const want = createHmac('sha256', sessionKey).update(pre).digest();
    const got = Buffer.from(m[5], 'base64url');
    if (got.length !== want.length || !timingSafeEqual(got, want)) return false;
    const d = devices.get(devId);
    return !!d && !d.revoked && macNow() < Number(m[3]) * 1000 && Number(m[2]) * 1000 >= (d.validAfter ?? 0);
  }

  async function loginPassword(b) {
    const d = b && b.device;
    if (!b || !d || typeof b.nonce !== 'string' || typeof b.password !== 'string' || typeof b.proof !== 'string' || !d.signPub || !d.ecdhPub) throw new Fail(400, 'bad-request');
    const exp = nonces.get(b.nonce);
    nonces.delete(b.nonce);
    if (!exp || exp < macNow()) throw new Fail(410, 'nonce-expired');
    if (!verifyP256(d.signPub, enrollProofString(MAC.id, b.nonce, d.signPub), b.proof)) throw new Fail(400, 'bad-proof');
    if (b.password !== password) { await new Promise((r) => setTimeout(r, 400)); log.logins.push({ ok: false }); throw new Fail(401, 'bad-credentials'); }
    let dev = d.id ? devices.get(d.id) : null;
    if (dev && (dev.signPub.x !== d.signPub.x || dev.signPub.y !== d.signPub.y)) dev = null;
    if (!dev) {
      dev = { id: `dev_${randomBytes(8).toString('hex')}`, name: String(d.name || 'Phone').slice(0, 40), kind: d.kind, signPub: d.signPub, ecdhPub: d.ecdhPub,
        createdAt: Date.now(), revoked: false, validAfter: 0 };
      devices.set(dev.id, dev);
    }
    log.logins.push({ ok: true, device: dev.id });
    return { ok: true, device: { id: dev.id, name: dev.name }, session: issue(dev.id), mac: MAC };
  }

  async function call(raw, res) {
    const e = raw;
    const s = (v) => typeof v === 'string' && v.length > 0;
    if (!e || typeof e !== 'object' || !s(e.mac) || !s(e.dev) || !s(e.sess) || !s(e.kind) || !s(e.sig) || typeof e.body !== 'string'
      || !Number.isSafeInteger(e.seq) || e.seq < 1 || !Number.isSafeInteger(e.ts) || e.v !== 1) throw new Fail(400, 'bad-envelope');
    if (e.enc !== 'none') throw new Fail(400, 'unsupported-enc');
    if (e.mac !== MAC.id) throw new Fail(404, 'wrong-mac');
    const dev = devices.get(e.dev);
    if (!dev) throw new Fail(401, 'unknown-device');
    if (dev.revoked) throw new Fail(403, 'device-revoked');
    if (!verifyP256(dev.signPub, envelopeSigningString(e), e.sig)) throw new Fail(401, 'bad-signature');
    if (Math.abs(e.ts - macNow()) > 5 * 60 * 1000) throw new Fail(400, 'clock-skew', { now: macNow() });
    const seen = seqs.get(dev.id) ?? new Set(); seqs.set(dev.id, seen);
    if (seen.has(e.seq)) throw new Fail(409, 'replay');
    seen.add(e.seq);
    if (!checkToken(e.sess, dev.id)) throw new Fail(401, 'no-session');
    let body;
    try { body = JSON.parse(e.body); } catch { throw new Fail(400, 'bad-envelope'); }
    const k = kinds[e.kind];
    if (!k) throw new Fail(404, 'unknown-kind');
    log.counts[e.kind] = (log.counts[e.kind] ?? 0) + 1;
    log.calls.push({ kind: e.kind, at: Date.now(), body: e.kind === 'state.get' ? undefined : body });
    const out = await k(body, dev, res);
    if (e.kind === 'prompt' && loseNextPrompt) { loseNextPrompt = false; loseUntil = Date.now() + 1500; }
    if (e.kind === 'prompt' && Date.now() < loseUntil) res.destroy();
    return { ok: true, v: 1, enc: 'none', body: out };
  }

  async function handle(req, res) {
    const url = new URL(req.url, 'http://mock.invalid');
    const path = url.pathname;
    log.counts.__all = (log.counts.__all ?? 0) + 1;
    try {
      // Sterowanie testem — nie podlega filtrom furtki.
      if (path.startsWith('/__test/')) {
        log.counts.__all--;
        const name = path.slice(8);
        if (name === 'log') return json(res, 200, log);
        if (name === 'clock' && req.method === 'POST') { clockSkewMs = Number(url.searchParams.get('ms') || 0); return json(res, 200, { ok: true }); }
        if (name === 'revoke' && req.method === 'POST') { for (const d of devices.values()) d.revoked = true; changed(); return json(res, 200, { ok: true }); }
        if (req.method === 'POST' && steps[name]) { steps[name](); changed(); return json(res, 200, { ok: true }); }
        return json(res, 404, { ok: false });
      }
      if (req.method === 'OPTIONS') { res.writeHead(403, headers()); return res.end(); }
      const host = req.headers.host;
      if (host !== `localhost:${port}`) return json(res, 403, { ok: false, error: 'wrong-host' });
      if (req.method === 'GET' || req.method === 'HEAD') {
        if (path === '/') { res.writeHead(302, headers({ Location: '/r/' })); return res.end(); }
        if (path === '/r/api/hello') {
          const nonce = b64u(randomBytes(16)); nonces.set(nonce, macNow() + 120000);
          return json(res, 200, { ok: true, v: 1, mac: MAC, now: macNow(), nonce, nonceTtlMs: 120000,
            methods: { password: true, passkey: false, emailCode: { available: false, reason: 'needs-relay' } }, push: { available: false }, build: 'mock' });
        }
        if (path === '/r/pet/glauka') {
          log.counts.petSheet = (log.counts.petSheet ?? 0) + 1;
          const dev = devices.get(petTickets.get(url.searchParams.get('t') ?? '') ?? '');
          if (!dev || dev.revoked) return json(res, 403, { ok: false, error: 'forbidden' });
          if (!petSheet) return json(res, 404, { ok: false, error: 'not-found' });
          const type = petSheet.subarray(0, 4).toString('latin1') === 'RIFF' ? 'image/webp' : 'image/png';
          res.writeHead(200, headers({ 'Content-Type': type, 'Cache-Control': 'private, max-age=86400, immutable', 'Content-Length': petSheet.length }));
          return res.end(req.method === 'HEAD' ? undefined : petSheet);
        }
        const f = STATIC.get(path);
        if (!f) return json(res, 404, { ok: false, error: 'not-found' });
        const body = readFileSync(f[0].startsWith('/') ? f[0] : join(FILES, f[0]));
        res.writeHead(200, headers({ 'Content-Type': f[1], 'Cache-Control': 'no-cache', 'Content-Length': body.length }));
        return res.end(req.method === 'HEAD' ? undefined : body);
      }
      if (req.method !== 'POST' || (path !== '/r/api/login/password' && path !== '/r/api/call')) return json(res, 404, { ok: false, error: 'not-found' });
      const sfs = req.headers['sec-fetch-site'];
      if (req.headers.origin !== origin() || (sfs !== undefined && sfs !== 'same-origin')) return json(res, 403, { ok: false, error: 'bad-origin' });
      if (!/^application\/json/i.test(String(req.headers['content-type'] ?? ''))) return json(res, 415, { ok: false, error: 'unsupported-media-type' });
      let raw;
      try { raw = JSON.parse(await readBody(req)); } catch { return json(res, 400, { ok: false, error: 'bad-request' }); }
      const out = path === '/r/api/login/password' ? await loginPassword(raw) : await call(raw, res);
      if (res.destroyed) return;
      return json(res, 200, out);
    } catch (err) {
      if (err instanceof Fail) return json(res, err.status, { ok: false, error: err.code, ...err.extra });
      if (!res.headersSent) json(res, 500, { ok: false, error: 'internal' });
    }
  }

  async function listenOn(p) {
    return new Promise((resolve, reject) => {
      const s = createServer((req, res) => { handle(req, res); });
      s.on('connection', (sock) => { sockets.add(sock); sock.on('close', () => sockets.delete(sock)); });
      s.once('error', reject);
      s.listen(p, '127.0.0.1', () => resolve(s));
    });
  }

  return {
    log, devices,
    get port() { return port; },
    get origin() { return origin(); },
    async start() {
      if (server) return;
      if (port) { server = await listenOn(port); return; }
      for (let p = POOL[0]; p <= POOL[1]; p++) {
        try { server = await listenOn(p); port = p; return; } catch (e) { if (e.code !== 'EADDRINUSE') throw e; }
      }
      throw new Error('mock-gate: brak wolnego portu w puli 47980–47994');
    },
    /** „Mac asleep”: gniazdo zamknięte, otwarte połączenia zerwane; stan (urządzenia, sesje) zostaje. */
    async stop() {
      if (!server) return;
      const s = server; server = null;
      for (const w of waiters) w();
      waiters = [];
      for (const sock of sockets) sock.destroy();
      await new Promise((r) => s.close(() => r()));
    },
    step(name) { steps[name](); changed(); },
    /** Krok 0 planu (G8): odpowiedź rodzaju bez koperty — do porównania kształtu z k1-examples.json. */
    shape(kind, body) { return kinds[kind](body, { id: 'shape-dev', validAfter: 0 }); },
    /** Zmiana bez budzenia czekających odpytań: strona jeszcze nie wie (wyścig „pytanie zmienione w tle”). */
    stepSilent(name) { steps[name](); },
    setClockSkew(ms) { clockSkewMs = ms; },
    /** Glauka: podmiana arkusza (null = brak arkusza; strona nie rysuje wtedy sowy). */
    setPetSheet(b) { petSheet = b; },
  };
}

// Uruchomienie samodzielne (ręczny podgląd strony).
if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const i = process.argv.indexOf('--port');
  const j = process.argv.indexOf('--pet-sheet');
  const gate = createMockGate({ port: i > 0 ? Number(process.argv[i + 1]) : undefined, petSheet: j > 0 ? readFileSync(process.argv[j + 1]) : undefined });
  await gate.start();
  console.log(`mock-gate: ${gate.origin}/r/  (hasło testowe w TEST_PASSWORD)`);
}
