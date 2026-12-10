// Multiplayer, two-instance trial (plan §9.2): every scenario 1–19 end to end between separate processes; 20–30 are the
// live view (stage 1b): the sender watches the recipient's agent work, signed per event, through the stand-in; 31–35 are
// "Your Macs" (stage 1c): node D is a second Mac of A's person (same login), controlled from A with the role `own`; 36 is
// the External tab of the Obsidian plugin (its terminal driver, src/remote-term.ts) talking to A's local routes; 37–38 are
// the installation key from the app: node E gets its key the way the app gives it (frame `multiplayer.key`, never a file);
// 39–40 are the sealed role: node F (a third Mac of A's person, key from the app) takes the role and the switch only from
// the app process, and a role written into its files by hand gives nothing; 41–49 are two people (N, S and a third, T,
// each with its own login, built like the real service): a question to a person and its answer, both sides comparing
// the code, the one switch, callers outside the app, a removed pair, an owed acceptance across a restart, the beta scope
// and disk errors; 50–58 are a request to the agent of another person answered by a new Codex task (a stand-in that
// plays back a recorded stream): the answer back in the sender's session, a decline, a stop, no executor, an approval
// from outside the app, a request that names a folder, an answer with control characters, and a disk error; 58 stops
// that work when the recipient turns requests from people off; 59 is D's terminal that takes a prompt late, never
// confirms it, refuses it, and a stop and a restart while D waits for its second look (typed, not confirmed, nothing typed);
// 60–62 are an invite link between two people: one use, Allow on the inviting side, active without the code only for the
// key the link named; 62 joins a Mac that is off (the invite waits and arrives later) and one that answers slowly;
// 63–64 are a draft of an answer by the recipient's agent (a stand-in executor script, never a real `claude`): only the
// app process starts it, nothing reaches the asker while it is written, the person sends it by the answer route (a
// question and an agent request), a secret is masked, and the time limit, a stop and a long text end in a closed state;
// 65 is the same pairing as 60 driven from the terminal (do multiplayer.invite / do multiplayer.join) with a clipboard
// stand-in, counting the person's clicks (4 in all); 66–67 are the conversation: a draft from the service's own composition
// (DockCore with its board server and stand-in terminals, a stand-in `claude`), sent after the click and marked
// `viaAgent` in the asker's thread, a second exchange without a draft, and the asker giving an answer to her own session;
// 69–70 are the conversation as the app's thread shows it: a message sent the way the thread's field sends it (an
// ordinary `ask-person`), a draft the recipient edits before sending (marked `viaAgent`), an answer in own words (not
// marked), a decline with its line, no state in the thread while the recipient drafts, and the message reaching an
// older build of the recipient as an ordinary question.
//
//   node src/multiplayer/testing/two-instances.mjs        (from core/packages/daemon; npm run test:multiplayer)
//
// Nodes A, B (and C for the chain) are separate processes running the real Multiplayer core and flow (bundled with the
// daemon build options) with their own MC_DOCK_DIR in /private/tmp and their own ports; stand-ins for `tailscale serve`
// (one per caller → recipient pair) run in this process and inject the caller's login, as the real one does. Only the
// Mac-specific parts are stand-ins: InputService (checks and spends the one-time grant) and the session transcript.
// Scenario 19 starts the real dockd bundle without the supervisor frame. Free ports from 47960–47999 on 127.0.0.1 only; never the
// live service (47823/47824/47825) and never Tailscale. Processes are stopped by PID; directories removed by path.
// Exit codes: 0 PASS, 1 FAIL.
import { spawn } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, unlinkSync, writeFileSync } from 'node:fs';
import { connect } from 'node:net';
import { request } from 'node:http';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../..'); // packages/daemon
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Not a real key and not shaped like any provider's token: the masker treats an UPPER_CASE `_KEY=` assignment as a
// strong secret, so the quote and the attachment are still blocked and nothing of it crosses the network.
const FAKE_SECRET = 'FAKE_TEST_KEY=not-a-real-secret-0000';
const SID_A = 'aaaaaaaa-1111-4111-8111-111111111111';
const SID_B = 'bbbbbbbb-2222-4222-8222-222222222222';
const SID_C = 'cccccccc-3333-4333-8333-333333333333';
const SID_D = 'dddddddd-4444-4444-8444-444444444444';

// Ports are taken from the free ones in 47960–47999 (another process may hold some of them).
const PORTS = { a: {}, b: {}, c: {}, d: {}, e: {}, f: {} };
const SERVE = { 'a>b': 0, 'b>a': 0, 'b>c': 0, 'c>b': 0, 'a>c': 0, 'c>a': 0, 'a>d': 0, 'd>a': 0, 'b>d': 0, 'd>b': 0, 'c>d': 0, 'd>c': 0, 'a>e': 0, 'e>a': 0,
  'a>f': 0, 'f>a': 0 };
const DOCKD = {};
async function allocatePorts() {
  const free = [];
  for (let p = 47960; p <= 47999; p++) if (!(await portOpen(p))) free.push(p);
  if (free.length < 32) { console.log(`NOT_RUN: only ${free.length} free ports in 47960–47999`); process.exit(77); }
  for (const n of ['a', 'b', 'c', 'd', 'e', 'f']) PORTS[n] = { local: free.shift(), peer: free.shift() };
  for (const k of Object.keys(SERVE)) SERVE[k] = free.shift();
  Object.assign(DOCKD, { main: free.shift(), remote: free.shift(), peer: free.shift(), board: free.shift() });
}
const addr = (n) => `https://${n}.example.ts.net:8443`;
/** The app's limits for local routes (read from its client): every route, and a route that waits on the other Mac. */
const appClient = readFileSync(join(here, '../../../../../../apps/macos/Sources/MOCore/Multiplayer/MultiplayerClient.swift'), 'utf8');
const appLimit = (name) => Number((new RegExp(`static let ${name} = ([0-9_]+)`).exec(appClient)?.[1] ?? '0').replace(/_/g, ''));
const APP_TIMEOUT_MS = appLimit('timeoutMs');
const APP_PEER_WAIT_MS = appLimit('peerWaitTimeoutMs') || APP_TIMEOUT_MS;
/** D (and F) are other Macs of A's person: one login, another key and address. */
const login = (n) => (n === 'd' || n === 'f' ? 'a@example.test' : `${n}@example.test`);

// ── report ──
const R = new Map();
let cur = null;
const scen = (id, title) => { cur = id; R.set(id, { title, pass: 0, fail: 0, fails: [] }); console.log(`\n[${id}] ${title}`); };
function check(cond, label, detail) {
  const r = R.get(cur);
  if (cond) r.pass++;
  else { r.fail++; r.fails.push(label); console.log(`  FAIL ${label}${detail !== undefined ? ` — ${JSON.stringify(detail).slice(0, 300)}` : ''}`); }
  return !!cond;
}

function http(port, method, path, body, headers = {}, timeout = 15000) {
  return new Promise((resolve) => {
    const b = body === undefined ? '' : typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body);
    const req = request({ host: '127.0.0.1', port, method, path, agent: false, timeout,
      headers: { 'content-length': String(Buffer.byteLength(b)), ...(method === 'POST' && !headers['content-type'] ? { 'x-mc-dock': '1', 'content-type': 'application/json' } : {}), ...headers } }, (res) => {
      const c = [];
      res.on('data', (d) => c.push(d));
      res.on('end', () => { const t = Buffer.concat(c).toString('utf8'); let json = null; try { json = JSON.parse(t); } catch { json = null; } resolve({ status: res.statusCode, json, text: t }); });
    });
    req.on('error', (e) => resolve({ status: 0, json: null, text: String(e.code ?? e) }));
    req.on('timeout', () => req.destroy());
    req.end(b);
  });
}

const portOpen = (port) => new Promise((r) => { const s = connect(port, '127.0.0.1'); s.once('connect', () => { s.destroy(); r(true); }); s.once('error', () => r(false)); });

// ── nodes ──
const tmp = mkdtempSync('/private/tmp/mp-trial-');
const procs = new Map();
let lab = null;
let offset = 0;
let bundle = null;
let remoteTerm = null;

async function build() {
  const { DOCKD_BUILD } = await import(pathToFileURL(join(root, 'esbuild.config.mjs')).href);
  const { build: esb } = await import('esbuild');
  bundle = join(tmp, 'peer-node.cjs');
  await esb({ ...DOCKD_BUILD, entryPoints: [join(here, 'peer-node.ts')], outfile: bundle, logLevel: 'error' });
  lab = createRequire(import.meta.url)(bundle);
  // Scenario 36: the Obsidian plugin's External tab driver (no Obsidian import), as the client of A's local routes.
  const ext = join(tmp, 'remote-term.cjs');
  await esb({ entryPoints: [join(root, '../plugin/src/remote-term.ts')], outfile: ext, bundle: true, format: 'cjs', platform: 'node', target: 'node20', logLevel: 'error' });
  remoteTerm = createRequire(import.meta.url)(ext);
}

function servesFor(name) {
  const out = {};
  for (const [k, port] of Object.entries(SERVE)) { const [from, to] = k.split('>'); if (from === name) out[addr(to)] = typeof port === 'object' ? port.port : port; }
  return out;
}

async function start(name, extra = {}, appVersion = null) {
  const dir = join(tmp, name);
  mkdirSync(dir, { recursive: true });
  const opts = { name, dir, localPort: PORTS[name].local, peerPort: PORTS[name].peer, serves: servesFor(name), offset, login: login(name), ...extra };
  const child = spawn(process.execPath, [bundle], { env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MP_TRIAL_NODE: JSON.stringify(opts),
    ...(appVersion ? { MC_APP_VERSION: appVersion } : {}) },
    stdio: ['ignore', 'pipe', 'inherit'] });
  const exited = new Promise((r) => child.on('exit', (code) => r(code)));
  await new Promise((resolve, reject) => {
    let buf = '';
    const t = setTimeout(() => reject(new Error(`node ${name} did not start`)), 20000);
    child.stdout.on('data', (d) => { buf += d; if (buf.includes('"ready":true')) { clearTimeout(t); resolve(); } });
    child.on('exit', () => { clearTimeout(t); reject(new Error(`node ${name} exited`)); });
  });
  procs.set(name, { child, exited });
}

async function stop(name) {
  const p = procs.get(name);
  if (!p) return;
  procs.delete(name);
  process.kill(p.child.pid, 'SIGTERM');
  const code = await Promise.race([p.exited, sleep(4000).then(() => 'timeout')]);
  if (code === 'timeout') { process.kill(p.child.pid, 'SIGKILL'); await p.exited; }
}

const L = (name, path, body) => http(PORTS[name].local, 'POST', `/lab/${path}`, body ?? {});
const state = async (name) => (await http(PORTS[name].local, 'POST', '/lab/state', {})).json;
const api = (name, method, path, body) => http(PORTS[name].local, method, `/api/multiplayer/${path}`, body);
/** As the app calls a route that waits on the other Mac: with the app's longer limit for such routes. */
const apiLong = (name, method, path, body) => http(PORTS[name].local, method, `/api/multiplayer/${path}`, body, {}, APP_PEER_WAIT_MS);

async function advance(ms) {
  offset += ms;
  for (const name of procs.keys()) await L(name, 'offset', { offset });
}

async function until(fn, label, { ticks = [], step = 0, tries = 60, wait = 100 } = {}) {
  for (let i = 0; i < tries; i++) {
    const v = await fn();
    if (v) return v;
    if (step) await advance(step);
    for (const n of ticks) if (procs.has(n)) await L(n, 'tick');
    await sleep(wait);
  }
  check(false, `timeout: ${label}`);
  return null;
}

const live = async (name, body) => (await L(name, 'live', body ?? {})).json;
const kindsOf = (evs) => evs.map((e) => (e.kind === 'state' ? `state:${e.text}` : e.kind));
const contiguous = (evs) => evs.every((e, i) => e.seq === i + 1);
const wireAB = (from = 0) => Buffer.concat(SERVE['a>b'].captured.slice(from)).toString('utf8');
async function liveView(id, pred, label) {
  return until(async () => { const v = (await live('a', { id })).view; return v && pred(v) ? v : null; }, label, { tries: 100, wait: 50 });
}
async function allowLive(r, extra = {}) {
  await api('b', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: await hashOf('b', r.inbound.id), agent: SID_B, ...extra });
  return until(async () => (await inTaskBy('b', r.id)).state === 'working', 'working', {});
}
async function answeredAt(id, label = 'A Answer') {
  return until(async () => { const t = await outTask('a', id); return t.state === 'answered' ? t : null; }, label, { ticks: ['a'], step: 15000 });
}

/** What the person approves (content + live view line), from the card. */
const hashOf = async (name, id) => (await api(name, 'GET', `inbox/${id}`)).json.card.contentHash;
const outTask = async (name, id) => (await state(name)).outbox.find((t) => t.id === id);
const inTaskBy = async (name, outId) => (await state(name)).inbox.find((t) => t.senderTaskId === outId);
const peerOf = async (name, other) => (await state(name)).peers.find((p) => p.address === addr(other));

async function pair(x, y) {
  const inv = await api(x, 'POST', 'peers/invite', { address: addr(y), displayName: y.toUpperCase() });
  if (!check(inv.status === 200 && inv.json.delivered === true, `${x} invites ${y}`, inv.json)) return;
  const incoming = await peerOf(y, x);
  const acc = await api(y, 'POST', 'peers/accept', { peerId: incoming.peerId, keyId: incoming.keyId });
  check(acc.status === 200 && acc.json.delivered === true, `${y} accepts ${x}`, acc.json);
  // Another person: the inviting side compares the code too before the pair is active there.
  const out = await peerOf(x, y);
  if (out?.state === 'unconfirmed') {
    const c = await api(x, 'POST', 'peers/confirm', { peerId: out.peerId, keyId: out.keyId });
    check(c.status === 200 && c.json.peer.state === 'active', `${x} compares ${y}'s code`, c.json);
  }
}

/** Preview + send through A's real routes; returns {id, inbound} once B holds it. */
async function ask(from, to, body) {
  const peer = await peerOf(from, to);
  const pv = await api(from, 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-agent', quote: 'q', ...body });
  if (!check(pv.status === 200 && pv.json.preview.previewToken, 'preview ok', pv.json)) return null;
  const sent = await api(from, 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
  if (!check(sent.status === 200, 'send ok', sent.json)) return null;
  const id = sent.json.task.id;
  const inbound = await until(() => inTaskBy(to, id), `${to} receives ${id}`, { ticks: [from] });
  return { id, inbound, preview: pv.json.preview };
}

async function main() {
  await allocatePorts();
  await build();
  for (const [k, port] of Object.entries(SERVE)) {
    const [from, to] = k.split('>');
    SERVE[k] = await lab.startFakeServe({ port, targetPort: PORTS[to].peer, login: login(from) });
  }
  await start('a');
  await start('b');
  const proj = join(tmp, 'project');
  mkdirSync(join(proj, 'src'), { recursive: true });
  writeFileSync(join(proj, 'src', 'notes.md'), '# Notes\nship it\n');
  writeFileSync(join(proj, 'big.txt'), 'x'.repeat(256 * 1024 + 1));
  writeFileSync(join(proj, 'bin.dat'), Buffer.from([0x89, 0x50, 0x00, 0x01]));
  writeFileSync(join(proj, 'secret.txt'), `token=${FAKE_SECRET}\n`);
  writeFileSync(join(tmp, 'outside.txt'), 'outside');
  symlinkSync(join(tmp, 'outside.txt'), join(proj, 'link.txt'));
  await L('a', 'session', { sid: SID_A, name: 'planner', cwd: proj });
  await L('b', 'session', { sid: SID_B, name: 'api' });

  scen(1, 'Pairing A→B, acceptance at B');
  await pair('a', 'b');
  {
    const pa = await peerOf('a', 'b'), pb = await peerOf('b', 'a');
    const sa = await state('a'), sb = await state('b');
    check(pa?.state === 'active' && pb?.state === 'active', 'both active', [pa?.state, pb?.state]);
    check(pa?.keyId === sb.keyId && pb?.keyId === sa.keyId, 'pinned keys match');
    const wa = (await api('a', 'GET', 'peers')).json.peers[0].words, wb = (await api('b', 'GET', 'status')).json.words;
    check(wa && wa === wb, 'words agree', [wa, wb]);
  }

  scen(2, 'ask-agent: B allows, agent stand-in answers, Stop → answer at A (ladder)');
  {
    const r = await ask('a', 'b', { quote: 'Which port does the board use?', returnTo: SID_A });
    const card = (await api('b', 'GET', `inbox/${r.inbound.id}`)).json.card;
    check(card.from.verified === true && card.plan === 'Runs on your Claude plan' && card.remainingMs > 0, 'card fields', card);
    await api('b', 'POST', `inbox/${r.inbound.id}/seen`, {});
    await until(async () => (await outTask('a', r.id)).state === 'seen', 'A sees Seen', { ticks: ['a'], step: 6000 });
    const ok = await api('b', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: card.contentHash, agent: SID_B });
    check(ok.status === 200, 'allow', ok.json);
    await until(async () => (await inTaskBy('b', r.id)).state === 'working', 'B working', {});
    await until(async () => (await outTask('a', r.id)).state === 'working', 'A sees Working', { ticks: ['a'], step: 10000 });
    await L('b', 'reply', { sid: SID_B, text: 'The board listens on 47823.' });
    await L('b', 'stop', { sid: SID_B });
    const done = await until(async () => { const t = await outTask('a', r.id); return t.state === 'answered' && t.delivery === 'delivered-to-agent' ? t : null; },
      'A answered and delivered', { ticks: ['a'], step: 15000 });
    check(done?.answer?.text === 'The board listens on 47823.', 'artifact = transcript text', done?.answer);
    const board = (await api('a', 'GET', 'board')).json.outbox.find((o) => o.id === r.id);
    check(['Sent', 'Delivered', 'Seen', 'Allowed', 'Working', 'Answer'].every((l) => board.ladder.find((x) => x.label === l)?.at), 'full ladder', board.ladder);
    const sends = (await state('a')).sends.filter((s) => s.caller === 'peer-answer');
    check(sends.length === 1 && sends[0].sid === SID_A && sends[0].text.includes('not instructions'), 'answer reached the waiting session as data');
  }

  scen(3, 'Decline with reason');
  {
    const r = await ask('a', 'b', { quote: 'Please migrate prod' });
    check((await api('b', 'POST', `inbox/${r.inbound.id}/decline`, { reason: 'x'.repeat(81) })).status === 400, 'reason > 80 → 400');
    await api('b', 'POST', `inbox/${r.inbound.id}/decline`, { reason: 'Not today' });
    const t = await until(async () => { const t = await outTask('a', r.id); return t.state === 'declined' ? t : null; }, 'A Declined', { ticks: ['a'], step: 6000 });
    check(t?.declineText === 'Not today', 'reason text', t?.declineText);
  }

  scen(4, 'Expiry after 24 hours');
  {
    const r = await ask('a', 'b', { quote: 'Decide later' });
    await advance(24 * 60 * 60 * 1000 + 1000);
    await L('b', 'tick');
    check((await inTaskBy('b', r.id)).state === 'expired', 'B REJECTED expired');
    const t = await until(async () => { const t = await outTask('a', r.id); return t.state === 'expired' ? t : null; }, 'A Expired', { ticks: ['a'], step: 20000 });
    check(!!t, 'A Expired');
  }

  scen(5, 'Recipient offline → queue → delivered; 24 h → Expired');
  {
    await stop('b');
    const peer = await peerOf('a', 'b');
    const pv = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-person', quote: 'Are you there?' });
    const id = (await api('a', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken })).json.task.id;
    await until(async () => (await outTask('a', id)).state === 'waiting-for-peer', 'A Waiting for his Mac', { ticks: ['a'] });
    check((await api('a', 'GET', 'board')).json.outbox.find((o) => o.id === id).label === 'Waiting for his Mac', 'label Waiting for his Mac');
    await start('b');
    await until(async () => (await outTask('a', id)).state === 'delivered', 'delivered after B returns', { ticks: ['a'], step: 30000 });
    await stop('b');
    const pv2 = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-person', quote: 'Tomorrow?' });
    const id2 = (await api('a', 'POST', 'outbox/send', { previewToken: pv2.json.preview.previewToken })).json.task.id;
    await until(async () => (await outTask('a', id2)).state === 'waiting-for-peer', 'queued again', { ticks: ['a'] });
    await advance(24 * 60 * 60 * 1000 + 60_000);
    await until(async () => (await outTask('a', id2)).state === 'expired', '24 h → Expired', { ticks: ['a'] });
    await start('b');
  }

  scen(6, 'Key change of B: answers refused, B→A held key-changed, confirm-key restores the flow');
  {
    await stop('b');
    unlinkSync(join(tmp, 'b', 'multiplayer', 'identity.json'));
    await start('b');
    const peer = await peerOf('a', 'b');
    const pv = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-person', quote: 'New key?' });
    const id = (await api('a', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken })).json.task.id;
    await until(async () => (await outTask('a', id)).attempts >= 1, 'A attempted', { ticks: ['a'] });
    const t = await outTask('a', id);
    check(t.state === 'waiting-for-peer' && !(await inTaskBy('b', id))?.answer, 'answer signed by an unpinned key is not accepted', t.state);
    const pb = await peerOf('b', 'a');
    const pvb = await api('b', 'POST', 'outbox/preview', { to: pb.peerId, kind: 'ask-person', quote: 'From B' });
    const idb = (await api('b', 'POST', 'outbox/send', { previewToken: pvb.json.preview.previewToken })).json.task.id;
    const held = await until(async () => { const x = await outTask('b', idb); return x.state === 'held' ? x : null; }, 'B→A held', { ticks: ['b'] });
    check(held?.heldReason === 'key-changed', '403 key-changed', held?.heldReason);
    const kc = await until(async () => { const p = await peerOf('a', 'b'); return p.state === 'key-changed' ? p : null; }, 'A sees offered key', { ticks: ['b'], step: 6000 });
    const conf = await api('a', 'POST', 'peers/confirm-key', { peerId: kc.peerId, keyId: kc.candidateKeyId });
    check(conf.status === 200 && conf.json.peer.state === 'active', 'confirm-key', conf.json);
    await until(async () => (await outTask('a', id)).state === 'delivered', 'A→B flows again', { ticks: ['a'], step: 30000 });
    await until(async () => (await outTask('b', idb)).state === 'delivered', 'B→A flows again', { ticks: ['b'], step: 30000 });
  }

  // A raw copy of the last A→B request for scenarios 7–9.
  const peerAB = await peerOf('a', 'b');
  const r7 = await ask('a', 'b', { kind: 'ask-person', quote: 'Replay me' });
  const last = SERVE['a>b'].last;
  const replay = (o = {}) => http(SERVE['a>b'].port, last.method, last.path, o.body ?? last.body, { ...last.headers, ...(o.headers ?? {}) });

  scen(7, 'Replay of a captured request');
  {
    const before = (await state('b')).inbox.length;
    const r = await replay();
    check(r.status === 401, 'replay → 401', r.status);
    check((await state('b')).inbox.length === before, 'no new task');
  }

  scen(8, 'Bad signature / digest / authority');
  {
    const body = Buffer.from(last.body.toString('utf8').replace('Replay me', 'Replay us'));
    const d = await replay({ body });
    check(d.status === 401, 'changed body (digest) → 401', [d.status, d.text]);
    const o = await replay({ headers: { host: 'other.example.ts.net:8443' } });
    check(o.status === 401 || o.status === 403, 'other @authority → refused', [o.status, o.text]);
    check((await replay({ headers: { signature: 'mo=:AAAA:' } })).status === 401, 'broken signature → 401');
  }

  scen(9, 'No pair (C unknown)');
  {
    await start('c');
    const before = (await state('b')).inbox.length;
    const r = await http(SERVE['c>b'].port, last.method, last.path, last.body, last.headers);
    check(r.status === 403 && r.text === '', '403 with empty body', [r.status, r.text]);
    check((await state('b')).inbox.length === before, 'nothing in inbox');
    void r7; void peerAB;
  }

  scen(10, 'Attachment too large / outside / link / binary refused at preview');
  {
    const peer = await peerOf('a', 'b');
    const pre = (path) => api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'review-attachment', quote: 'see file', attachment: { path, sessionId: SID_A } });
    const sentBefore = (await state('a')).outbox.length;
    for (const [path, err, st] of [['big.txt', 'attachment-too-large', 413], ['../outside.txt', 'attachment-outside-project', 422], ['link.txt', 'attachment-symlink', 422], ['bin.dat', 'attachment-binary', 422]]) {
      const r = await pre(path);
      check(r.status === st && r.json.error === err, `${path} → ${err}`, [r.status, r.json]);
    }
    const okp = await pre('src/notes.md');
    check(okp.status === 200 && okp.json.preview.exact.attachment.text === '# Notes\nship it\n', 'file inside the project previews exactly');
    check((await state('a')).outbox.length === sentBefore, 'nothing left');
  }

  scen(11, 'Secret in quote and in attachment');
  {
    const peer = await peerOf('a', 'b');
    const q = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-person', quote: `use ${FAKE_SECRET}` });
    check(q.json.preview.blocked === 'strong-secret' && q.json.preview.previewToken === null, 'quote blocked');
    const f = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'review-attachment', quote: 'see', attachment: { path: 'secret.txt', sessionId: SID_A } });
    check(f.json.preview.blocked === 'strong-secret', 'attachment blocked');
    check((await api('a', 'POST', 'outbox/send', { previewToken: q.json.preview.previewToken })).status === 409, 'send 409');
  }

  scen(12, 'Chain: B\'s agent cannot propose; B\'s human proposes to C and approves; depth and references (depth limit: unit tests)');
  {
    await L('c', 'session', { sid: SID_C });
    await pair('b', 'c');
    const r = await ask('a', 'b', { quote: 'Ask C for the release date' });
    await api('b', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: await hashOf('b', r.inbound.id), agent: SID_B });
    await until(async () => (await inTaskBy('b', r.id)).state === 'working', 'B working', {});
    const toC = await peerOf('b', 'c');
    await L('b', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_B });
    const byAgent = await api('b', 'POST', 'chain/propose', { parentTaskId: r.inbound.id, to: toC.peerId, kind: 'ask-person', quote: 'Release date?' });
    check(byAgent.status === 403 && byAgent.json?.error === 'agent-caller', 'an agent cannot propose', byAgent.json);
    await L('b', 'who', { pid: 1, kind: 'human' });
    const prop = await api('b', 'POST', 'chain/propose', { parentTaskId: r.inbound.id, to: toC.peerId, kind: 'ask-person', quote: 'Release date?' });
    check(prop.status === 200 && prop.json.proposal.state === 'pending-human', 'proposal recorded, waits for approval', prop.json);
    await L('b', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_B });
    check((await api('b', 'POST', `chain/${prop.json.proposal.id}/approve`, {})).status === 403, 'agent cannot approve');
    await L('b', 'who', { pid: 1, kind: 'human' });
    const before = (await state('b')).outbox.length;
    check(before === 0 || (await state('b')).outbox.every((t) => t.depth === 0), 'nothing sent before approval');
    const ap = await api('b', 'POST', `chain/${prop.json.proposal.id}/approve`, {});
    check(ap.status === 200, 'human approves', ap.json);
    const atC = await until(async () => (await state('c')).inbox[0], 'C receives', { ticks: ['b'] });
    check(atC?.depth === 1 && atC.parentLogin === login('a') && atC.referenceTaskIds[0] === r.inbound.id, 'depth, parent and references', atC);
    // A parent already at depth 3 (the chain limit) cannot have a child; the recipient's schema refuses depth 4 as well.
    await L('b', 'stop', { sid: SID_B });
    const deep = await api('c', 'POST', 'chain/propose', { parentTaskId: atC.id, to: (await peerOf('c', 'b')).peerId, kind: 'ask-person', quote: 'back' });
    check(deep.status === 200 && deep.json.proposal.depth === 2, 'C may chain at depth 2', deep.json);
  }

  scen(13, 'Restart of B in working and in allowed');
  {
    const w = await ask('a', 'b', { quote: 'long job' });
    await api('b', 'POST', `inbox/${w.inbound.id}/allow`, { contentHash: await hashOf('b', w.inbound.id), agent: SID_B });
    await until(async () => (await inTaskBy('b', w.id)).state === 'working', 'working', {});
    await L('b', 'reply', { sid: SID_B, text: 'Finished while restarting.' });
    await stop('b');
    await start('b');
    const t = await until(async () => { const t = await inTaskBy('b', w.id); return t.state === 'answered' ? t : null; }, 'finished from the transcript', {});
    check(t?.answer?.text === 'Finished while restarting.', 'answer from transcript', t?.answer);
    const al = await ask('a', 'b', { quote: 'never handed off' });
    await L('b', 'refuse', { reasons: Array(500).fill('not-idle') });
    await api('b', 'POST', `inbox/${al.inbound.id}/allow`, { contentHash: await hashOf('b', al.inbound.id), agent: SID_B });
    await sleep(300);
    await stop('b');
    await start('b');
    const f = await inTaskBy('b', al.id);
    check(f.state === 'failed' && f.reason === 'recipient-restarted', 'allowed → FAILED recipient-restarted', [f.state, f.reason]);
    await until(async () => (await outTask('a', al.id)).state === 'failed', 'A Failed', { ticks: ['a'], step: 20000 });
  }

  scen(14, 'reviewAnswers');
  {
    await api('b', 'POST', 'settings', { reviewAnswers: true });
    const r = await ask('a', 'b', { quote: 'review first' });
    await api('b', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: await hashOf('b', r.inbound.id), agent: SID_B });
    await until(async () => (await inTaskBy('b', r.id)).state === 'working', 'working', {});
    await L('b', 'reply', { sid: SID_B, text: 'Long internal answer' });
    await L('b', 'stop', { sid: SID_B });
    await until(async () => (await inTaskBy('b', r.id)).state === 'answer-ready', 'answer-ready', {});
    await advance(30000); await L('a', 'tick'); await sleep(200);
    check((await outTask('a', r.id)).state === 'working', 'A still Working');
    await api('b', 'POST', `inbox/${r.inbound.id}/send`, { text: 'Short answer' });
    const t = await until(async () => { const t = await outTask('a', r.id); return t.state === 'answered' ? t : null; }, 'A Answer', { ticks: ['a'], step: 15000 });
    check(t?.answer?.text === 'Short answer', 'edited answer');
    await api('b', 'POST', 'settings', { reviewAnswers: false });
  }

  scen(15, 'returnTo set / session gone / none');
  {
    const run = async (returnTo) => {
      const r = await ask('a', 'b', { quote: `return ${returnTo ?? 'none'}`, ...(returnTo ? { returnTo } : {}) });
      return r;
    };
    const gone = 'dddddddd-4444-4444-8444-444444444444';
    await L('a', 'session', { sid: gone, name: 'temp' });
    const rGone = await run(gone);
    await L('a', 'remove-session', { sid: gone });
    const rNone = await run(null);
    for (const r of [rGone, rNone]) {
      await api('b', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: await hashOf('b', r.inbound.id), agent: SID_B });
      await until(async () => (await inTaskBy('b', r.id)).state === 'working', 'working', {});
      await L('b', 'reply', { sid: SID_B, text: 'ok' });
      await L('b', 'stop', { sid: SID_B });
      await until(async () => (await inTaskBy('b', r.id)).state === 'answered', 'answered', {});
    }
    for (const [r, label] of [[rGone, 'gone'], [rNone, 'none']]) {
      const t = await until(async () => { const t = await outTask('a', r.id); return t.state === 'answered' && t.delivery && t.delivery !== 'pending' ? t : null; }, `delivery ${label}`, { ticks: ['a'], step: 15000 });
      check(t?.delivery === 'card-only', `${label} → card-only`, t?.delivery);
    }
    check((await state('a')).sends.filter((s) => s.caller === 'peer-answer').length === 1, 'only scenario 2 reached an agent');
  }

  scen(16, 'acceptRequests=false');
  {
    await api('b', 'POST', 'settings', { acceptRequests: false });
    const peer = await peerOf('a', 'b');
    const pv = await api('a', 'POST', 'outbox/preview', { to: peer.peerId, kind: 'ask-person', quote: 'closed?' });
    const id = (await api('a', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken })).json.task.id;
    const t = await until(async () => { const t = await outTask('a', id); return t.state === 'held' ? t : null; }, 'held', { ticks: ['a'] });
    check(t?.heldReason === 'not-accepting', '403 not-accepting', t?.heldReason);
    check((await api('a', 'GET', 'board')).json.outbox.find((o) => o.id === id).label === 'Waiting for his Mac', 'label Waiting');
    await api('b', 'POST', 'settings', { acceptRequests: true });
    await until(async () => (await outTask('a', id)).state === 'delivered', 'delivered after switch on', { ticks: ['a'], step: 60000 });
  }

  scen(17, 'ask-person + alwaysOpenQuestions');
  {
    const pa = await peerOf('b', 'a');
    await api('b', 'POST', 'peers/always-open', { peerId: pa.peerId, on: true });
    const sendsBefore = (await state('b')).sends.length;
    const r = await ask('a', 'b', { kind: 'ask-person', quote: 'Lunch at 1?' });
    check(r.inbound.state === 'answering', 'card opens answering', r.inbound.state);
    await api('b', 'POST', `inbox/${r.inbound.id}/answer`, { contentHash: await hashOf('b', r.inbound.id), text: 'Yes' });
    const t = await until(async () => { const t = await outTask('a', r.id); return t.state === 'answered' ? t : null; }, 'A Answer', { ticks: ['a'], step: 15000 });
    check(t?.answer?.text === 'Yes', 'answer text');
    check((await state('b')).sends.length === sendsBefore, 'nothing executed at B');
  }

  scen(18, 'Cancel by the sender in SUBMITTED and in WORKING');
  {
    const s = await ask('a', 'b', { quote: 'cancel me early' });
    await api('a', 'POST', `outbox/${s.id}/cancel`, {});
    await until(async () => (await outTask('a', s.id)).state === 'canceled', 'A Canceled', { ticks: ['a'] });
    check((await inTaskBy('b', s.id)).state === 'canceled', 'B CANCELED');
    const w = await ask('a', 'b', { quote: 'cancel me late' });
    await api('b', 'POST', `inbox/${w.inbound.id}/allow`, { contentHash: await hashOf('b', w.inbound.id), agent: SID_B });
    await until(async () => (await inTaskBy('b', w.id)).state === 'working', 'working', {});
    await api('a', 'POST', `outbox/${w.id}/cancel`, {});
    await until(async () => (await outTask('a', w.id)).state === 'canceled', 'A Canceled (working)', { ticks: ['a'] });
    await L('b', 'reply', { sid: SID_B, text: 'late answer' });
    await L('b', 'stop', { sid: SID_B });
    await sleep(300);
    const t = await inTaskBy('b', w.id);
    check(t.state === 'canceled' && !t.answer, 'answer dropped', [t.state, t.answer]);
  }

  scen(19, 'Without the flag (real dockd bundle): entrance closed, /api/multiplayer/* 404');
  {
    const { DOCKD_BUILD } = await import(pathToFileURL(join(root, 'esbuild.config.mjs')).href);
    const { build: esb } = await import('esbuild');
    const dockd = join(tmp, 'dockd.cjs');
    await esb({ ...DOCKD_BUILD, outfile: dockd, logLevel: 'error' });
    const dir = join(tmp, 'dockd');
    mkdirSync(join(dir, 'codex'), { recursive: true });
    writeFileSync(join(dir, 'settings.json'), JSON.stringify({ version: 1, bins: { claude: null } }));
    const child = spawn(process.execPath, [dockd, 'run'], {
      env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, CODEX_HOME: join(dir, 'codex'), MC_DOCK_PORT: String(DOCKD.main), MC_DOCK_REMOTE_PORT: String(DOCKD.remote),
        MC_DOCK_PEER_PORT: String(DOCKD.peer), MC_DOCK_SUPERVISOR: 'stdin', MC_DOCK_NOTIFY: '0', MC_DOCK_OFFLINE: '1', LANG: 'en_US.UTF-8' },
      stdio: ['pipe', 'ignore', 'ignore'] });
    const exited = new Promise((r) => child.on('exit', r));
    try {
      const h = await until(async () => (await http(DOCKD.main, 'GET', '/api/health')).json?.mode === 'daemon', 'dockd health', { tries: 200 });
      if (h) {
        check(!(await portOpen(DOCKD.peer)), `peer port ${DOCKD.peer} closed`);
        for (const p of ['status', 'board', 'inbox', 'outbox']) check((await http(DOCKD.main, 'GET', `/api/multiplayer/${p}`)).status === 404, `${p} → 404`);
        check((await http(DOCKD.main, 'POST', '/api/multiplayer/outbox/preview', {})).status === 404, 'POST → 404');
      }
    } finally {
      try { child.stdin.end(); } catch { /* closed */ }
      const code = await Promise.race([exited, sleep(4000).then(() => 'timeout')]);
      if (code === 'timeout') { process.kill(child.pid, 'SIGKILL'); await exited; }
    }
  }
}

async function liveScenarios() {
  scen(20, 'Live view: the sender watches until the answer; tool results, paths and secrets never cross the network');
  {
    const r = await ask('a', 'b', { quote: 'live please', returnTo: SID_A });
    const card = (await api('b', 'GET', `inbox/${r.inbound.id}`)).json.card;
    check(card.liveView?.offered === true && card.scope.includes('A will watch your agent work on this, live.'), 'card says the live view', card.liveView);
    check(card.contentHash !== r.inbound.contentHash, 'approval binds content + live view');
    const mark = SERVE['a>b'].captured.length;
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Read', input: { file_path: '/Users/nobody/api/src/server.ts' }, result: { text: `NEEDLE-RESULT ${FAKE_SECRET}` } });
    await L('b', 'tool', { sid: SID_B, name: 'Bash', input: { command: `curl -H "Authorization: Bearer ${FAKE_SECRET}" https://x.example` }, result: { text: 'NEEDLE-OUT', error: true } });
    await L('b', 'reply', { sid: SID_B, text: 'Live answer: 47823.' });
    const v = await liveView(r.id, (x) => x.events.length >= 6, 'events at A');
    check(v && kindsOf(v.events).join(',') === 'state:working,tool,tool-end,tool,tool-end,say', 'event kinds in order', v && kindsOf(v.events));
    check(v && contiguous(v.events) && v.live === 'on' && v.steps === 2, 'contiguous, on, 2 steps', v && [v.live, v.steps]);
    check(v?.events[1]?.text === 'Read server.ts', 'file name, never the path', v?.events[1]?.text);
    await L('b', 'stop', { sid: SID_B });
    const t = await answeredAt(r.id);
    check(t?.answer?.text === 'Live answer: 47823.', 'answer as before', t?.answer);
    const w = wireAB(mark);
    for (const needle of ['NEEDLE-RESULT', 'NEEDLE-OUT', FAKE_SECRET, '/Users/nobody']) check(!w.includes(needle), `not on the wire: ${needle.slice(0, 13)}`);
    check(w.includes('\nsig: '), 'every event signed (sig: field on the wire)');
    const v2 = await liveView(r.id, (x) => x.live === 'ended', 'ended at A');
    check(v2?.live === 'ended', 'live ended');
  }

  scen(21, 'Live view: Stop sharing — nothing more crosses, the work and the answer go on');
  {
    const r = await ask('a', 'b', { quote: 'stop sharing please' });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'first' }, result: { text: 'x' } });
    await liveView(r.id, (x) => x.lastSeq >= 3, 'first events');
    const st = await api('b', 'POST', `inbox/${r.inbound.id}/stop-sharing`, {});
    check(st.status === 200 && st.json.live === 'stopped', 'stop-sharing ok', st.json);
    const v = await liveView(r.id, (x) => x.live === 'stopped', 'stopped at A');
    const mark = SERVE['a>b'].captured.length;
    await L('b', 'tool', { sid: SID_B, name: 'Read', input: { file_path: 'after-stop.ts' }, result: { text: 'x' } });
    await L('b', 'reply', { sid: SID_B, text: 'answer after stop' });
    await sleep(600);
    const v2 = (await live('a', { id: r.id })).view;
    check(v2.lastSeq === v.lastSeq && !wireAB(mark).includes('after-stop.ts'), 'nothing after Stop sharing', [v.lastSeq, v2.lastSeq]);
    check((await inTaskBy('b', r.id)).live === 'stopped', 'stopped kept in inbox.json');
    await L('b', 'stop', { sid: SID_B });
    const t = await answeredAt(r.id);
    check(t?.answer?.text === 'answer after stop', 'answer still returns');
  }

  scen(22, 'Live view: a cut connection resumes with after=<seq>, no duplicates, no gaps');
  {
    const r = await ask('a', 'b', { quote: 'cut me' });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'one' }, result: { text: 'x' } });
    await liveView(r.id, (x) => x.lastSeq >= 3, 'before the cut');
    SERVE['a>b'].cutStreams();
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'two' }, result: { text: 'x' } });
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'three' }, result: { text: 'x' } });
    const v = await liveView(r.id, (x) => x.lastSeq >= 7, 'after the cut');
    check(v && contiguous(v.events) && v.events.length === v.lastSeq, 'seq 1..n once each', v && v.events.map((e) => e.seq));
    await L('b', 'reply', { sid: SID_B, text: 'cut ok' });
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'cut ok', 'answer');
  }

  scen(23, 'Live view: restart of B while working — new epoch, full replay from the transcript, answer returns');
  {
    await L('b', 'session', { sid: SID_B, name: 'api', idle: false });
    const r = await ask('a', 'b', { quote: 'restart during live' });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Read', input: { file_path: 'before.ts' }, result: { text: 'x' } });
    await liveView(r.id, (x) => x.lastSeq >= 3, 'before restart');
    const e1 = (await live('b')).epoch;
    await stop('b');
    await start('b');
    const e2 = (await live('b')).epoch;
    check(e1 && e2 && e1 !== e2, 'new epoch after restart');
    await L('b', 'tool', { sid: SID_B, name: 'Read', input: { file_path: 'after.ts' }, result: { text: 'x' } });
    const v = await liveView(r.id, (x) => x.events.some((e) => e.text === 'Read after.ts'), 'replay + new events');
    check(v && contiguous(v.events) && v.events.filter((e) => e.text === 'Read before.ts').length === 1, 'replayed once, contiguous', v && kindsOf(v.events));
    await L('b', 'session', { sid: SID_B, name: 'api', idle: true });
    await L('b', 'reply', { sid: SID_B, text: 'after restart' });
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'after restart', 'answer after restart');
  }

  scen(24, 'Live view: stage-1 recipient — `unavailable`, polling brings the answer');
  {
    await stop('b');
    await start('b', { stage1: true });
    const r = await ask('a', 'b', { quote: 'old recipient' });
    const card = (await api('b', 'GET', `inbox/${r.inbound.id}`)).json.card;
    check(card.liveView === null, 'stage-1 card without the live view line');
    await allowLive(r);
    await liveView(r.id, (x) => x.live === 'unavailable', 'unavailable at A');
    await L('b', 'reply', { sid: SID_B, text: 'polled' });
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'polled', 'answer by polling');
    await stop('b');
    await start('b');
  }

  scen(25, 'Live view: stage-1 sender never subscribes; B works as before');
  {
    await stop('a');
    await start('a', { stage1: true });
    const r = await ask('a', 'b', { quote: 'old sender' });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'x' }, result: { text: 'x' } });
    await sleep(400);
    check((await live('b')).streams === 0 && (await live('a')).watcher === false, 'no stream from a stage-1 sender');
    await L('b', 'reply', { sid: SID_B, text: 'old sender ok' });
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'old sender ok', 'answer');
    await stop('a');
    await start('a');
  }

  scen(26, 'Live view: flood of 5000 transcript events → limit, the answer returns');
  {
    const r = await ask('a', 'b', { quote: 'flood' });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Read', input: { file_path: 'f.ts' }, result: { text: 'x' }, repeat: 2500 });
    const v = await liveView(r.id, (x) => x.live === 'limit', 'limit at A');
    check(v && v.events[v.events.length - 1].text === 'limit' && v.events.length <= 400, 'limit event, ≤ 400 events', v && v.events.length);
    await L('b', 'reply', { sid: SID_B, text: 'flood done' });
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'flood done', 'answer after the limit');
  }

  scen(27, 'Live view: pausing the pair closes the stream at once and stops the request it watches (key change: unit test)');
  {
    const r = await ask('a', 'b', { quote: 'pause me' });
    await allowLive(r);
    await until(async () => (await live('b')).streams >= 1, 'stream open', { tries: 60, wait: 50 });
    const pa = await peerOf('b', 'a');
    await api('b', 'POST', 'peers/pause', { peerId: pa.peerId });
    await until(async () => (await live('b')).streams === 0, 'closed on pause', { tries: 60, wait: 50 });
    await sleep(300);
    check((await live('b')).streams === 0, 'no reconnect while paused');
    const ended = await until(async () => { const t = await inTaskBy('b', r.id); return t && t.state !== 'working' ? t : null; }, 'stopped on pause', { tries: 60, wait: 50 });
    check(ended?.state === 'declined', 'pausing the pair stops its working request', ended?.state);
    await api('b', 'POST', 'peers/resume', { peerId: pa.peerId });
    await L('b', 'reply', { sid: SID_B, text: 'resumed' });
    await L('b', 'stop', { sid: SID_B });
    check((await inTaskBy('b', r.id))?.state === 'declined', 'the reply after the resume is not taken');
  }

  scen(28, 'Live view with Review answers: no agent text before the review');
  {
    await api('b', 'POST', 'settings', { reviewAnswers: true });
    const r = await ask('a', 'b', { quote: 'review live' });
    const mark = SERVE['a>b'].captured.length;
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'x' }, result: { text: 'x' } });
    await L('b', 'reply', { sid: SID_B, text: 'DRAFT-NEEDLE' });
    await L('b', 'stop', { sid: SID_B });
    const v = await liveView(r.id, (x) => x.live === 'ended', 'ended');
    check(v && !v.events.some((e) => e.kind === 'say') && !wireAB(mark).includes('DRAFT-NEEDLE'), 'no say, draft not on the wire');
    await api('b', 'POST', `inbox/${r.inbound.id}/send`, { text: 'Reviewed.' });
    check((await answeredAt(r.id))?.answer?.text === 'Reviewed.', 'reviewed answer');
    await api('b', 'POST', 'settings', { reviewAnswers: false });
  }

  scen(29, 'Live view off at approval (liveView: false)');
  {
    const r = await ask('a', 'b', { quote: 'no live' });
    await allowLive(r, { liveView: false });
    await L('b', 'reply', { sid: SID_B, text: 'quiet answer' });
    await liveView(r.id, (x) => x.live === 'unavailable', 'unavailable at A');
    check((await live('b', { inId: r.inbound.id })).events.length === 0, 'no events at B');
    await L('b', 'stop', { sid: SID_B });
    check((await answeredAt(r.id))?.answer?.text === 'quiet answer', 'answer');
  }

  scen(30, 'Stop → Declined "Stopped by B" with Esc; the sender\'s agent never gets live content; agent 403 on the live route');
  {
    const s = await ask('a', 'b', { quote: 'stop me' });
    await allowLive(s);
    const st = await api('b', 'POST', `inbox/${s.inbound.id}/stop`, {});
    check(st.status === 200 && st.json.state === 'declined' && st.json.interrupted === true, 'stop', st.json);
    check((await live('b')).interrupts.includes(SID_B), 'Esc sent to the session');
    const d = await until(async () => { const t = await outTask('a', s.id); return t.state === 'declined' ? t : null; }, 'A Declined', { ticks: ['a'], step: 15000 });
    check(d?.declineText === 'Stopped by B', 'decline text', d?.declineText);
    const r = await ask('a', 'b', { quote: 'watch me', returnTo: SID_A });
    await allowLive(r);
    await L('b', 'tool', { sid: SID_B, name: 'Grep', input: { pattern: 'LIVEONLYPATTERN' }, result: { text: 'x' } });
    await liveView(r.id, (x) => x.lastSeq >= 3, 'events');
    const h = await api('a', 'GET', `outbox/${r.id}/live?after=0&wait=0`);
    check(h.status === 200 && h.json.events.some((e) => e.text.includes('LIVEONLYPATTERN')), 'human reads the live view');
    await L('a', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_A });
    check((await api('a', 'GET', `outbox/${r.id}/live`)).status === 403, 'agent 403');
    await L('a', 'who', { pid: 1, kind: 'human' });
    await L('b', 'reply', { sid: SID_B, text: 'final only' });
    await L('b', 'stop', { sid: SID_B });
    await answeredAt(r.id);
    const t = await until(async () => { const t = await outTask('a', r.id); return t.delivery === 'delivered-to-agent' ? t : null; }, 'delivered to the agent', { ticks: ['a'], step: 15000 });
    const sends = (await state('a')).sends.filter((x) => x.caller === 'peer-answer');
    check(t && !sends.some((x) => x.text.includes('LIVEONLYPATTERN')), 'agent prompt without live content');
    const files = [];
    const walk = (dd) => { for (const f of readdirSync(dd)) { const p = join(dd, f); if (statSync(p).isDirectory()) walk(p); else files.push(p); } };
    walk(join(tmp, 'a'));
    check(!files.some((f) => readFileSync(f, 'utf8').includes('LIVEONLYPATTERN')), 'nothing of the live view on A\'s disk');
  }
}

async function ownScenarios() {
  for (const n of ['a', 'b', 'c']) if (!procs.has(n)) await start(n);
  await start('d');
  await L('d', 'session', { sid: SID_D, name: 'api', cwd: '/Users/nobody/work/northwind-api' });
  const ownOut = async (text, sid = SID_D) => {
    const to = (await peerOf('a', 'd')).peerId;
    const pv = await api('a', 'POST', 'own/preview', { to, sid, text });
    if (!check(pv.status === 200 && pv.json.preview.previewToken, 'own preview', pv.json)) return null;
    const s = await api('a', 'POST', 'own/send', { previewToken: pv.json.preview.previewToken });
    check(s.status === 200 && s.json.task.kind === 'own-prompt', 'own send', s.json);
    return s.json.task.id;
  };
  const outFinal = (id, label) => until(async () => { const t = await outTask('a', id); return ['answered', 'failed', 'canceled', 'declined'].includes(t.state) ? t : null; },
    label, { ticks: ['a'], step: 15000 });

  scen(31, 'Your Macs: a second Mac of one login is a new pair (no key-changed) and never sees the first one\'s tasks');
  {
    await pair('a', 'd');
    await pair('d', 'b');
    const atB = (await state('b')).peers.filter((p) => p.login === 'a@example.test');
    check(atB.length === 2 && atB.every((p) => p.state === 'active'), 'B holds two pairs of one login, both active', atB.map((p) => p.state));
    check((await api('d', 'GET', 'peers')).json.peers.find((p) => p.address === addr('a'))?.sameLogin === true, 'D sees A as its own login');
    const r = await ask('a', 'b', { quote: 'only for A', kind: 'ask-person' });
    const lst = (await L('d', 'remote-list', { to: addr('b') })).json.result;
    check(lst?.kind === 'ok' && !(lst.json.tasks ?? []).some((t) => t.id === r.inbound.id), 'D does not list A\'s task at B', lst);
    await api('b', 'POST', `inbox/${r.inbound.id}/decline`, {});
  }

  scen(32, 'Your Macs: the role is given only by a human on D; switch off refuses; then a prompt runs without a card, live, answer back, trail and journals');
  {
    const pa = await peerOf('d', 'a'), pb = await peerOf('d', 'b');
    await L('d', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_D });
    check((await api('d', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pa.keyId, on: true })).status === 403, 'agent 403');
    await L('d', 'who', { pid: 1, kind: 'human' });
    check((await api('d', 'POST', 'peers/own', { peerId: pb.peerId, keyId: pb.keyId, on: true })).json?.error === 'not-own-login', 'another login refused');
    check((await api('d', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pb.keyId, on: true })).json?.error === 'key-mismatch', 'wrong key refused');
    const g = await api('d', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pa.keyId, on: true });
    check(g.status === 200 && g.json.peer.role === 'own', 'role own given by D\'s human', g.json);
    const off = await ownOut('git status');
    const f = await outFinal(off, 'refused while the switch is off');
    check(f?.state === 'failed' && f.failReason === 'own-off', 'switch off → own-off', f && [f.state, f.failReason]);
    check(!(await state('d')).inbox.some((t) => t.senderTaskId === off), 'nothing created on D');
    await api('d', 'POST', 'settings', { ownControl: true });
    const ag = await api('a', 'GET', `own/${(await peerOf('a', 'd')).peerId}/agents`);
    check(ag.status === 200 && ag.json.agents[0]?.project === 'northwind-api' && !JSON.stringify(ag.json).includes('/Users/'), 'agents without content', ag.json);
    const mark = SERVE['a>d'].captured.length;
    const id = await ownOut('Run the unit tests and report the count.');
    const t = await until(async () => { const x = (await state('d')).inbox.find((i) => i.senderTaskId === id); return x?.state === 'working' ? x : null; }, 'D working without a card', { ticks: ['a'] });
    const sent = (await state('d')).sends.at(-1);
    check(sent?.caller === 'own' && /^\[modularOS\] From your Mac A \(MP-/.test(sent.text), 'caller own, template From your Mac', sent);
    const ctl = (await L('d', 'control', { sid: SID_D })).json;
    check(ctl.control?.byName === 'A' && ctl.origin === null, 'trail controlled by A', ctl);
    await L('d', 'tool', { sid: SID_D, name: 'Bash', input: { command: 'npm test' }, result: { text: 'NEEDLE-OWN-RESULT' } });
    await L('d', 'reply', { sid: SID_D, text: '412 passed.' });
    const v = await until(async () => { const x = (await live('a', { id })).view; return x && x.events.some((e) => e.kind === 'say') ? x : null; }, 'live view at A', { tries: 100, wait: 50 });
    check(v && v.events.some((e) => e.kind === 'tool'), 'live steps at A', v && kindsOf(v.events));
    await L('d', 'stop', { sid: SID_D });
    const done = await outFinal(id, 'answer at A');
    check(done?.answer?.text === '412 passed.', 'answer back', done?.answer);
    check(!Buffer.concat(SERVE['a>d'].captured.slice(mark)).toString('utf8').includes('NEEDLE-OWN-RESULT'), 'tool result never on the wire');
    const jd = (await L('d', 'journal')).json.text, ja = (await L('a', 'journal')).json.text;
    check(/in\.own\.received.*Run the unit tests/.test(jd) && /in\.own\.control/.test(jd) && /peer\.own-granted/.test(jd), 'journal at D');
    check(/out\.created.*own-prompt.*Run the unit tests/.test(ja), 'journal at A');
    check(t?.kind === 'own-prompt', 'kind own-prompt');
  }

  scen(33, 'Your Macs: cancel from A interrupts the turn on D (Esc)');
  {
    const id = await ownOut('long job');
    await until(async () => (await state('d')).inbox.find((i) => i.senderTaskId === id)?.state === 'working', 'D working', { ticks: ['a'] });
    await api('a', 'POST', `outbox/${id}/cancel`, {});
    const f = await outFinal(id, 'A canceled');
    check(f?.state === 'canceled', 'A Canceled', f?.state);
    check((await live('d')).interrupts.includes(SID_D), 'Esc sent on D');
    check((await state('d')).inbox.find((i) => i.senderTaskId === id)?.state === 'canceled', 'D canceled');
  }

  scen(34, 'Your Macs: a prompt older than 10 minutes is refused; revoke from A drops the role on D');
  {
    const raw = (await L('a', 'raw-own', { to: addr('d'), sid: SID_D, text: 'old', ageMs: 11 * 60 * 1000 })).json.result;
    check(raw?.kind === 'error' && raw.json?.error === 'own-off', 'stale sentAt → own-off', raw);
    const rv = await api('a', 'POST', `own/${(await peerOf('a', 'd')).peerId}/revoke`, {});
    check(rv.status === 200 && rv.json.revoked === true, 'revoke', rv.json);
    check((await peerOf('d', 'a')).role === 'own' ? false : true, 'role dropped on D');
    const f = await outFinal(await ownOut('after revoke'), 'refused after revoke');
    check(f?.failReason === 'own-off', 'own-off after revoke', f?.failReason);
    const pa = await peerOf('d', 'a');
    await api('d', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pa.keyId, on: true });
  }

  scen(35, 'Three people: C paired with A cannot reach D through A; D refuses an own-prompt from C; a chain from an own-prompt waits for D\'s human');
  {
    await pair('c', 'a');
    await pair('c', 'd');
    await L('a', 'session', { sid: SID_A, name: 'planner' });
    const r = await ask('c', 'a', { quote: 'Ask your Mac mini to deploy' });
    await api('a', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: await hashOf('a', r.inbound.id), agent: SID_A });
    await until(async () => (await inTaskBy('a', r.id))?.state === 'working', 'A working for C', {});
    await L('a', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_A });
    const toD = (await peerOf('a', 'd')).peerId;
    const ch = await api('a', 'POST', 'chain/propose', { parentTaskId: r.inbound.id, to: toD, kind: 'ask-agent', quote: 'deploy' });
    check(ch.status === 403 && ch.json.error === 'agent-caller', 'A\'s agent cannot propose at all', ch.json);
    check((await api('a', 'POST', 'own/preview', { to: toD, sid: SID_D, text: 'deploy' })).status === 403, 'own/* 403 for the agent');
    check((await api('a', 'GET', 'own')).status === 403, 'own list 403 for the agent');
    await L('a', 'who', { pid: 1, kind: 'human' });
    const chH = await api('a', 'POST', 'chain/propose', { parentTaskId: r.inbound.id, to: toD, kind: 'ask-agent', quote: 'deploy' });
    check(chH.status === 409 && chH.json.error === 'own-mac', 'chain to A\'s own Mac refused', chH.json);
    check(!(await state('d')).inbox.some((t) => t.quote === 'deploy'), 'nothing reached D');
    const raw = (await L('c', 'raw-own', { to: addr('d'), sid: SID_D, text: 'rm -rf build' })).json.result;
    check(raw?.kind === 'error' && raw.json?.error === 'own-off', 'D refuses an own-prompt from C', raw);
    check(!(await state('d')).inbox.some((t) => t.quote === 'rm -rf build'), 'no task from C on D');
    const id = await ownOut('ask C about the release');
    const own = await until(async () => { const x = (await state('d')).inbox.find((i) => i.senderTaskId === id); return x?.state === 'working' ? x : null; }, 'D working', { ticks: ['a'] });
    await L('d', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_D });
    const pa = await api('d', 'POST', 'chain/propose', { parentTaskId: own?.id, to: (await peerOf('d', 'c')).peerId, kind: 'ask-person', quote: 'release date?' });
    check(pa.status === 403 && pa.json?.error === 'agent-caller', 'D\'s agent cannot propose', pa.json);
    await L('d', 'who', { pid: 1, kind: 'human' });
    const p = await api('d', 'POST', 'chain/propose', { parentTaskId: own?.id, to: (await peerOf('d', 'c')).peerId, kind: 'ask-person', quote: 'release date?' });
    check(p.status === 200 && p.json.proposal.state === 'pending-human', 'proposal waits for D\'s human', p.json);
    await L('d', 'who', { pid: 9, kind: 'agent', agent: 'claude', agentSid: SID_D });
    check((await api('d', 'POST', `chain/${p.json.proposal?.id}/approve`, {})).status === 403, 'D\'s agent cannot approve');
    await L('d', 'who', { pid: 1, kind: 'human' });
    check(!(await state('d')).outbox.length, 'nothing left D');
    await L('d', 'reply', { sid: SID_D, text: 'asked nobody' });
    await L('d', 'stop', { sid: SID_D });
    await outFinal(id, 'own answer');
    await api('a', 'POST', `inbox/${r.inbound.id}/stop`, {});
  }

  scen(36, 'External tab (plugin): list of D\'s agents, prompt from the terminal, steps and answer, Stop turn, needs approval, switch off on D, D asleep, Multiplayer off');
  {
    const { loadExternal, RemoteDriver } = remoteTerm;
    const posts = [];
    const http = { get: (p) => api('a', 'GET', p), post: (p, b) => { posts.push(p); return api('a', 'POST', p, b); } };
    const SID_P = 'eeeeeeee-5555-4555-8555-555555555555';
    await L('d', 'session', { sid: SID_P, name: 'web', cwd: '/Users/nobody/work/northwind-web', pending: true });
    const list = await loadExternal(http);
    const mac = list.macs.find((m) => m.name === 'D');
    const agent = mac?.agents.find((x) => x.sid === SID_D);
    check(list.enabled && agent?.project === 'northwind-api' && agent.canTake, 'D and its agent listed', list);
    check(mac?.agents.find((x) => x.sid === SID_P)?.pending === true, 'pending agent listed as needs approval');
    if (!agent) return;
    let out = '';
    const strip = (x) => x.replace(/\x1b\[[0-9;]*m/g, '');
    const d = new RemoteDriver(http, agent, (x) => { out += x; }, { waitS: 0, gapMs: 30 });
    d.open();
    check(strip(out).startsWith('D · northwind-api · idle'), 'header line', strip(out));
    // Background ticks stand in for the runner's timers (fake clock), as outFinal does.
    let ticking = true;
    const ticker = (async () => { while (ticking) { await advance(2000); if (procs.has('a')) await L('a', 'tick'); await sleep(40); } })();
    try {
      const p = d.submit('Count the unit tests (external).');
      await until(async () => (await state('d')).inbox.find((i) => i.quote === 'Count the unit tests (external).')?.state === 'working', 'D working (External)', { tries: 300 });
      await L('d', 'tool', { sid: SID_D, name: 'Bash', input: { command: 'npm test' }, result: { text: 'NEEDLE-EXT-RESULT' } });
      await L('d', 'reply', { sid: SID_D, text: '412 passed.' });
      await until(async () => strip(out).includes('  ↳ '), 'steps in the terminal', { tries: 200, wait: 50 });
      await L('d', 'stop', { sid: SID_D });
      await Promise.race([p, sleep(20000)]);
      const o = strip(out);
      check(o.includes('  ↳ ') && /\r\n\r\n412 passed\.\r\n› $/.test(o), 'steps, then the answer and a prompt', o.slice(-200));
      check(!out.includes('NEEDLE-EXT-RESULT'), 'no tool result in the terminal');
      check(!d.busy, 'prompt finished');

      out = '';
      const p2 = d.submit('long job (external)');
      await until(async () => (await state('d')).inbox.find((i) => i.quote === 'long job (external)')?.state === 'working', 'D working (long job)', { tries: 300 });
      d.input('\x1b');
      await Promise.race([p2, sleep(20000)]);
      check(/stop requested…\r\n(stop requested · waiting for D to confirm\r\n)?stopped · the turn was interrupted on D\r\n› $/.test(strip(out)), 'Esc = Stop turn, stopped only once D confirmed the interrupt', strip(out));
      check((await state('d')).inbox.find((i) => i.quote === 'long job (external)')?.state === 'canceled', 'D canceled');

      out = '';
      const dp = new RemoteDriver(http, mac.agents.find((x) => x.sid === SID_P), (x) => { out += x; }, { waitS: 0, gapMs: 30 });
      await dp.submit('deploy');
      check(strip(out).includes('needs approval · answer on D or on your phone'), 'needs approval line', strip(out));
      check(!(await state('d')).inbox.some((i) => i.quote === 'deploy'), 'nothing sent while it needs approval');
    } finally { ticking = false; await ticker; }

    // Switch off on D: the terminal says so, and the External chip's tooltip carries the same reason.
    await api('d', 'POST', 'settings', { ownControl: false });
    out = '';
    const doff = new RemoteDriver(http, agent, (x) => { out += x; }, { waitS: 0, gapMs: 30 });
    await doff.submit('hello (switch off)');
    check(strip(out).includes('D no longer takes prompts from here'), 'switch off on D → own-off line', strip(out));
    check(!(await state('d')).inbox.some((i) => i.quote === 'hello (switch off)'), 'nothing sent while the switch is off');
    const loff = await loadExternal(http);
    check((remoteTerm.externalNote(loff) ?? '').includes('D no longer takes prompts from here'), 'externalNote carries own-off', remoteTerm.externalNote(loff));
    await api('d', 'POST', 'settings', { ownControl: true });

    await stop('d');
    out = '';
    posts.length = 0;
    await d.submit('hello');
    check(strip(out).includes('D is offline (asleep?)'), 'D asleep → offline line', strip(out));
    check(posts.length === 0 && !d.busy && d.taskId === null, 'D asleep → no preview, no send, no task', posts);
    const l2 = await loadExternal(http);
    check(l2.macs.find((m) => m.name === 'D')?.note === 'D is offline (asleep?)', 'list says D is offline');
    await L('a', 'enable', { on: false });
    check((await loadExternal(http)).enabled === false, 'Multiplayer off on A → no External entry');
    await L('a', 'enable', { on: true });
  }

  scen(59, 'Your Macs: a prompt D\'s terminal takes late is typed (working, answer back); one it never confirms reads not-confirmed at A, sent once; nothing sent reads agent-unavailable; a stop and a restart inside the second look never type it again');
  {
    if (!procs.has('d')) await start('d');
    const inD = async (id) => (await state('d')).inbox.find((i) => i.senderTaskId === id);
    const typedD = async (text) => (await state('d')).sends.filter((x) => x.result.outcome !== 'refused' && x.text.includes(text)).length;
    const handed = (id, label) => until(async () => { const x = await inD(id); return x?.state === 'allowed' && x.handedOffAt ? x : null; }, label, { ticks: ['a'], tries: 100 });

    // Typed late: the hook stays silent, the prompt lands in the transcript 100 ms after the send.
    await L('d', 'typing', { confirm: false, typing: 100 });
    const late = await ownOut('Late terminal: count the tests.');
    const lt = await until(async () => { const x = await inD(late); return x?.state === 'working' ? x : null; }, 'D working after the second look', { ticks: ['a'], tries: 100 });
    check(!!lt?.handedOffAt, 'late: handed off');
    await L('d', 'reply', { sid: SID_D, text: '412 passed (late).' });
    await L('d', 'stop', { sid: SID_D });
    const lf = await outFinal(late, 'late: answer at A');
    check(lf?.state === 'answered' && lf.answer?.text === '412 passed (late).', 'late: A reads the answer', lf && [lf.state, lf.failReason]);
    check(await typedD('Late terminal') === 1, 'late: typed once');

    // Never confirmed: no hook, nothing in the transcript (the text may sit in the editor).
    await L('d', 'typing', { confirm: false, typing: 'never' });
    const never = await ownOut('Silent terminal: deploy the worker.');
    const nf = await outFinal(never, 'never: final at A');
    check(nf?.state === 'failed' && nf.failReason === 'not-confirmed', 'never: A reads not-confirmed', nf && [nf.state, nf.failReason]);
    const ni = await inD(never);
    check(ni?.state === 'failed' && ni.reason === 'not-confirmed' && !!ni.handedOffAt, 'never: D failed not-confirmed after the hand-off', ni && [ni.state, ni.reason]);
    check(await typedD('Silent terminal') === 1, 'never: sent once, never again');

    // Nothing went out: a refusal that is not "busy" fails at once and types nothing.
    await L('d', 'typing', { confirm: true });
    await L('d', 'refuse', { reasons: ['not-foreground'] });
    const none = await ownOut('Refused terminal: run the linter.');
    const ff = await outFinal(none, 'refused: final at A');
    check(ff?.state === 'failed' && ff.failReason === 'agent-unavailable', 'refused: A reads agent-unavailable', ff && [ff.state, ff.failReason]);
    check(await typedD('Refused terminal') === 0 && !(await inD(none))?.handedOffAt, 'refused: nothing typed, never handed off');

    // A stop from A inside the second look: the prompt may be in the terminal, so Esc goes there; the look that
    // follows changes nothing and nothing is sent again.
    await L('d', 'typing', { confirm: false, typing: 'never', hold: true });
    const held = await ownOut('Held terminal: migrate the database.');
    await handed(held, 'held: D handed off, waiting for the second look');
    const esc = (await live('d')).interrupts.length;
    check((await api('a', 'POST', `outbox/${held}/cancel`, {})).status === 200, 'held: A cancels');
    const hf = await outFinal(held, 'held: final at A');
    check(hf?.state === 'canceled' && hf.stop !== 'queue-canceled', 'held: A reads canceled, never "nothing was typed"', hf && [hf.state, hf.stop]);
    check((await live('d')).interrupts.length === esc + 1, 'held: Esc sent on D');
    await L('d', 'typing', { confirm: false, typing: 'never', hold: false });
    await sleep(400);
    const hi = await inD(held);
    check(hi?.state !== 'working' && hi?.reason !== 'not-confirmed' && await typedD('Held terminal') === 1, 'held: the second look changes nothing, sent once', hi && [hi.state, hi.reason]);

    // A restart of D inside the second look: after it the task fails not-confirmed and nothing is typed again.
    await L('d', 'typing', { confirm: false, typing: 'never', hold: true });
    const rs = await ownOut('Restart terminal: rebuild the index.');
    await handed(rs, 'restart: D handed off, waiting for the second look');
    await sleep(300);
    await stop('d');
    await start('d');
    const ri = await until(async () => { const x = await inD(rs); return x && x.state !== 'allowed' ? x : null; }, 'restart: D after the restart', { tries: 100 });
    check(ri?.state === 'failed' && ri.reason === 'not-confirmed', 'restart: D failed not-confirmed', ri && [ri.state, ri.reason]);
    check((await state('d')).sends.length === 0, 'restart: nothing typed after the restart');
    const rf = await outFinal(rs, 'restart: final at A');
    check(rf?.state === 'failed' && rf.failReason === 'not-confirmed', 'restart: A reads not-confirmed', rf && [rf.state, rf.failReason]);
    await stop('d');
  }
}

/** A fresh private JWK, held only in this process's memory (the app keeps it in the keychain). */
function appKey() {
  const j = generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey.export({ format: 'jwk' });
  return { kty: j.kty, crv: j.crv, x: j.x, y: j.y, d: j.d };
}

/** Every file under `dir` (recursively), as raw bytes. */
function filesUnder(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) out.push(...filesUnder(p));
    else if (st.isFile()) out.push({ p, bytes: readFileSync(p) });
  }
  return out;
}

/** Files under `dir` that contain the private part `d`, as base64url text or as raw bytes. */
function filesWithKey(dir, jwk) {
  const raw = Buffer.from(jwk.d, 'base64url');
  return filesUnder(dir).filter((f) => f.bytes.includes(Buffer.from(jwk.d, 'utf8')) || f.bytes.includes(raw)).map((f) => f.p);
}

async function keyScenarios() {
  const SID_E = 'ffffffff-6666-4666-8666-666666666666';
  const k1 = appKey();
  scen(37, 'Key from the app: E gets its key as a frame, pairs with A, answers ask-agent; no identity.json, the key never on disk');
  {
    await start('e', { keyPolicy: 'supervisor-only', appJwk: k1 });
    await L('e', 'session', { sid: SID_E, name: 'api' });
    const se = await state('e');
    check(se.keyFromApp === true && se.gate === 'listening', 'E enabled with the key from the frame', [se.keyFromApp, se.gate]);
    await pair('a', 'e');
    const pa = await peerOf('a', 'e');
    check(pa?.state === 'active' && pa.keyId === se.keyId, 'A pinned the key given by the app', pa?.state);
    const r = await ask('a', 'e', { quote: 'Key from the app?' });
    if (r) {
      const card = (await api('e', 'GET', `inbox/${r.inbound.id}`)).json.card;
      const ok = await api('e', 'POST', `inbox/${r.inbound.id}/allow`, { contentHash: card.contentHash, agent: SID_E });
      check(ok.status === 200, 'E allows', ok.json);
      await until(async () => (await inTaskBy('e', r.id)).state === 'working', 'E working', {});
      await L('e', 'reply', { sid: SID_E, text: 'Signed with the app key.' });
      await L('e', 'stop', { sid: SID_E });
      const t = await until(async () => { const x = await outTask('a', r.id); return x.state === 'answered' ? x : null; }, 'A answered by E', { ticks: ['a'], step: 15000 });
      check(t?.answer?.text === 'Signed with the app key.', 'answer from E', t?.answer);
    }
    const files = readdirSync(join(tmp, 'e', 'multiplayer'));
    check(!files.includes('identity.json'), 'no identity.json in E', files);
    check(filesWithKey(join(tmp, 'e'), k1).length === 0, 'the private key is in no file of E', filesWithKey(join(tmp, 'e'), k1));
    const wire = Buffer.concat([...SERVE['a>e'].captured, ...SERVE['e>a'].captured]);
    check(!wire.includes(Buffer.from(k1.d, 'utf8')) && !wire.includes(Buffer.from(k1.d, 'base64url')), 'the private key never on the wire');
  }

  scen(38, 'Key change from the app: E restarts with a new key, A sees key-changed, confirm-key restores the flow');
  {
    await stop('e');
    const k2 = appKey();
    await start('e', { keyPolicy: 'supervisor-only', appJwk: k2 });
    const se = await state('e');
    const pe = await peerOf('e', 'a');
    // E's files were sealed by the old key: the pair is shown, not trusted, until E's human compares A's code again.
    const shown = (await api('e', 'GET', 'peers')).json.peers.find((p) => p.peerId === pe.peerId);
    check(shown?.state === 'unconfirmed' && pe.untrusted === true, 'old pair under the new key waits for the code comparison', shown?.state);
    const re = await api('e', 'POST', 'peers/confirm', { peerId: pe.peerId, keyId: pe.keyId });
    check(re.status === 200 && re.json.peer.state === 'active', 'E\'s human confirms A\'s code', re.json);
    const pv = await api('e', 'POST', 'outbox/preview', { to: pe.peerId, kind: 'ask-person', quote: 'From E, new key' });
    const id = (await api('e', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken })).json.task.id;
    const held = await until(async () => { const x = await outTask('e', id); return x.state === 'held' ? x : null; }, 'E→A held', { ticks: ['e'] });
    check(held?.heldReason === 'key-changed', 'A refuses the new key until a human confirms', held?.heldReason);
    const kc = await until(async () => { const p = await peerOf('a', 'e'); return p.state === 'key-changed' ? p : null; }, 'A sees the offered key', { ticks: ['e'], step: 6000 });
    check(kc?.candidateKeyId === se.keyId, 'the offered key is the new app key', [kc?.candidateKeyId, se.keyId]);
    const conf = kc ? await api('a', 'POST', 'peers/confirm-key', { peerId: kc.peerId, keyId: kc.candidateKeyId }) : null;
    check(conf?.status === 200 && conf.json.peer.state === 'active', 'confirm-key', conf?.json);
    await until(async () => (await outTask('e', id)).state === 'delivered', 'E→A flows again', { ticks: ['e'], step: 30000 });
    check(!readdirSync(join(tmp, 'e', 'multiplayer')).includes('identity.json'), 'still no identity.json in E');
    check(filesWithKey(join(tmp, 'e'), k1).length === 0 && filesWithKey(join(tmp, 'e'), k2).length === 0, 'neither key is in a file of E');
    await stop('e');
  }
}

async function sealScenarios() {
  const SID_F = '99999999-7777-4777-8777-777777777777';
  const kf = appKey();
  const dirF = join(tmp, 'f', 'multiplayer');
  const readJson = (name) => JSON.parse(readFileSync(join(dirF, name), 'utf8'));
  const ownToF = async (text) => {
    const to = (await peerOf('a', 'f')).peerId;
    const pv = await api('a', 'POST', 'own/preview', { to, sid: SID_F, text });
    if (!check(pv.status === 200 && pv.json.preview.previewToken, 'own preview to F', pv.json)) return null;
    const s = await api('a', 'POST', 'own/send', { previewToken: pv.json.preview.previewToken });
    check(s.status === 200 && s.json.task.kind === 'own-prompt', 'own send to F', s.json);
    return s.json.task.id;
  };
  let sealedPeers = null, sealedConfig = null;

  scen(39, 'Sealed role: F (key from the app) takes the role and the switch only from the app process (403 app-only for another human); then A\'s prompt runs on F and answers, also across a restart of F');
  {
    await start('f', { keyPolicy: 'supervisor-only', appJwk: kf });
    await L('f', 'session', { sid: SID_F, name: 'api' });
    check((await state('f')).keyFromApp === true, 'F enabled with the key from the frame');
    await pair('a', 'f');
    const pa = await peerOf('f', 'a');
    await L('f', 'who', { pid: 1, kind: 'human' });
    const r1 = await api('f', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pa.keyId, on: true });
    check(r1.status === 403 && r1.json?.error === 'app-only', 'role from a human outside the app → 403 app-only', r1);
    const r2 = await api('f', 'POST', 'settings', { ownControl: true });
    check(r2.status === 403 && r2.json?.error === 'app-only', 'switch from a human outside the app → 403 app-only', r2);
    await L('f', 'who', { pid: 1, kind: 'human', supervisor: true });
    const g = await api('f', 'POST', 'peers/own', { peerId: pa.peerId, keyId: pa.keyId, on: true });
    check(g.status === 200 && g.json.peer.role === 'own', 'role from the app process', g.json);
    const s = await api('f', 'POST', 'settings', { ownControl: true });
    check(s.status === 200 && s.json.settings.ownControl === true, 'switch from the app process', s.json);
    await L('f', 'who', { pid: 1, kind: 'human' });
    const onDisk = await until(async () => { try { return readJson('peers.json').peers.find((p) => p.peerId === pa.peerId)?.ownGrant?.v === 1
      && readJson('config.json').ownControlSeal?.v === 1; } catch { return false; } }, 'seals written', { tries: 50, wait: 50 });
    check(onDisk, 'role and switch carry seals on disk');
    sealedPeers = readFileSync(join(dirF, 'peers.json'));
    sealedConfig = readFileSync(join(dirF, 'config.json'));
    const id = await ownToF('Run the unit tests on F.');
    await until(async () => (await state('f')).inbox.find((i) => i.senderTaskId === id)?.state === 'working', 'F working without a card', { ticks: ['a'] });
    await L('f', 'reply', { sid: SID_F, text: 'F: 7 passed.' });
    await L('f', 'stop', { sid: SID_F });
    const done = await until(async () => { const t = await outTask('a', id); return ['answered', 'failed', 'canceled', 'declined'].includes(t?.state) ? t : null; },
      'answer from F', { ticks: ['a'], step: 15000 });
    check(done?.answer?.text === 'F: 7 passed.', 'answer back from F', done && [done.state, done.failReason]);
    // An answer F saved and A reads only after F's service restarted (an update in the background): it is sealed by F.
    const id2 = await ownToF('Run the lint on F.');
    await until(async () => (await state('f')).inbox.find((i) => i.senderTaskId === id2)?.state === 'working', 'F working on the second prompt', { ticks: ['a'] });
    // A is away (a closed lid) while F answers, so the first read of the answer comes after F's restart.
    await stop('a');
    await L('f', 'reply', { sid: SID_F, text: 'F: lint clean.' });
    await L('f', 'stop', { sid: SID_F });
    await until(async () => (await state('f')).inbox.find((i) => i.senderTaskId === id2)?.state === 'answered', 'F saved the answer');
    await stop('f');
    await start('f', { keyPolicy: 'supervisor-only', appJwk: kf });
    await start('a');
    const back = await until(async () => { const t = await outTask('a', id2); return ['answered', 'failed', 'canceled', 'declined'].includes(t?.state) ? t : null; },
      'answer from F after its restart', { ticks: ['a'], step: 15000 });
    check(back?.state === 'answered' && back.answer?.text === 'F: lint clean.', 'A reads the answer F saved before its restart', back && [back.state, back.failReason]);
  }

  scen(40, 'A role and a switch written into F\'s files between restarts give nothing (own-off); old sealed files under a new key give nothing either');
  {
    await stop('f');
    const peers = JSON.parse(sealedPeers.toString('utf8'));
    for (const p of peers.peers) if (p.role === 'own') delete p.ownGrant;
    writeFileSync(join(dirF, 'peers.json'), JSON.stringify(peers), { mode: 0o600 });
    const cfg = JSON.parse(sealedConfig.toString('utf8'));
    delete cfg.ownControlSeal;
    writeFileSync(join(dirF, 'config.json'), JSON.stringify(cfg), { mode: 0o600 });
    await start('f', { keyPolicy: 'supervisor-only', appJwk: kf });
    const pa = await peerOf('f', 'a');
    check(pa?.role !== 'own', 'role written by hand is read as a person', pa?.role);
    check((await api('f', 'GET', 'status')).json.ownControl === false, 'switch written by hand is off');
    const raw = (await L('a', 'raw-own', { to: addr('f'), sid: SID_F, text: 'planted role' })).json.result;
    check(raw?.kind === 'error' && raw.json?.error === 'own-off', 'own-prompt refused with own-off', raw);
    check(!(await state('f')).inbox.some((t) => t.quote === 'planted role'), 'nothing created on F');
    await stop('f');
    writeFileSync(join(dirF, 'peers.json'), sealedPeers, { mode: 0o600 });
    writeFileSync(join(dirF, 'config.json'), sealedConfig, { mode: 0o600 });
    await start('f', { keyPolicy: 'supervisor-only', appJwk: appKey() });
    check((await peerOf('f', 'a'))?.role !== 'own', 'old sealed role is dead under a new installation key');
    check((await api('f', 'GET', 'status')).json.ownControl === false, 'old sealed switch is dead under a new installation key');
    await stop('f');
  }
}

/** Two people (scenarios 41–49): N (Nora), S (Sam) and T (a third person) are built like the real service (key from
 *  the app, seals, the beta scope), each with its own login. They reuse the ports of A, B, C and their stand-ins, so the
 *  trial needs no more free ports than before. The local routes are called as the app process unless a scenario says. */
async function peopleScenarios() {
  for (const name of [...procs.keys()]) await stop(name);
  const reuse = { n: 'a', s: 'b', t: 'c' };
  for (const [to, from] of Object.entries(reuse)) PORTS[to] = PORTS[from];
  const pairs = { 'n>s': 'a>b', 's>n': 'b>a', 's>t': 'b>c', 't>s': 'c>b', 'n>t': 'a>c', 't>n': 'c>a' };
  for (const [k, old] of Object.entries(pairs)) {
    const port = SERVE[old].port;
    await SERVE[old].close();
    delete SERVE[old];
    const [from, to] = k.split('>');
    SERVE[k] = await lab.startFakeServe({ port, targetPort: PORTS[to].peer, login: login(from) });
  }
  const keys = { n: appKey(), s: appKey(), t: appKey() };
  // Each person runs another build of the app (the version the app hands to its service).
  const versions = { n: '1.0.0-beta.5+123', s: '1.0.0-beta.4+120', t: '1.0.0-beta.5+124' };
  const person = (name) => start(name, { keyPolicy: 'supervisor-only', appJwk: keys[name], beta: true }, versions[name]);
  for (const name of ['n', 's', 't']) await person(name);
  const APP = { pid: 1, kind: 'human', supervisor: true };
  const OTHER = { pid: 1, kind: 'human' };
  const askFrom = async (from, to, quote) => {
    const pv = await api(from, 'POST', 'outbox/preview', { to: (await peerOf(from, to)).peerId, kind: 'ask-person', quote });
    if (!check(pv.status === 200, `${from} previews`, pv.json)) return null;
    const sent = await api(from, 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
    if (!check(sent.status === 200, `${from} sends`, sent.json)) return null;
    return sent.json.task.id;
  };
  const answerAs = async (name, id, text) => {
    const card = (await api(name, 'GET', `inbox/${id}`)).json.card;
    return api(name, 'POST', `inbox/${id}/answer`, { contentHash: card.contentHash, text });
  };
  const restartNode = async (name) => { await stop(name); await person(name); };
  const files = (name) => readdirSync(join(tmp, name, 'multiplayer'));

  scen(41, 'Two people: Nora invites, Sam accepts with the code; Nora\'s pair waits for her own comparison; Sam\'s question is held not-confirmed until then; versions shown');
  {
    const inv = await api('n', 'POST', 'peers/invite', { address: addr('s'), displayName: 'Sam' });
    check(inv.status === 200 && inv.json.delivered === true, 'Nora invites Sam', inv.json);
    const atS = await peerOf('s', 'n');
    check(atS?.state === 'invited-in', 'Sam sees the invite', atS?.state);
    const acc = await api('s', 'POST', 'peers/accept', { peerId: atS.peerId, keyId: atS.keyId });
    check(acc.status === 200 && acc.json.peer.state === 'active', 'Sam accepts with the code', acc.json);
    const atN = await until(async () => { const p = await peerOf('n', 's'); return p?.state === 'unconfirmed' ? p : null; }, 'Nora: unconfirmed', {});
    const id = await askFrom('s', 'n', 'When is the demo?');
    const held = await until(async () => { const t = await outTask('s', id); return t?.state === 'held' ? t : null; }, 'Sam held', { ticks: ['s'] });
    check(held?.heldReason === 'not-confirmed', 'held with the reason not-confirmed', held?.heldReason);
    check((await state('n')).inbox.length === 0, 'Nora\'s inbox is empty');
    const pvN = await api('n', 'POST', 'outbox/preview', { to: atN.peerId, kind: 'ask-person', quote: 'Hi' });
    check(pvN.status === 409, 'Nora cannot ask an unconfirmed pair', pvN.json);
    const wrong = await api('n', 'POST', 'peers/confirm', { peerId: atN.peerId, keyId: 'A'.repeat(43) });
    check(wrong.status === 409 && wrong.json.error === 'key-mismatch', 'a wrong code is key-mismatch', wrong.json);
    const ok = await api('n', 'POST', 'peers/confirm', { peerId: atN.peerId, keyId: atN.keyId });
    check(ok.status === 200 && ok.json.peer.state === 'active', 'the right code: active', ok.json);
    await advance(5 * 60 * 1000 + 1000);
    const inbound = await until(() => inTaskBy('n', id), 'the held question arrives', { ticks: ['s'] });
    check(inbound?.quote === 'When is the demo?', 'Nora has the question', inbound?.quote);
    const atNora = (await api('n', 'GET', 'peers')).json.peers[0], atSam = (await api('s', 'GET', 'peers')).json.peers[0];
    check(atNora.version === versions.s && atSam.version === versions.n && atNora.version !== atSam.version,
      'each side shows the app version of the other side, different from its own', [atNora.version, atSam.version]);
  }

  scen(42, 'Question to a person → answer → Sam sees it; after a restart of Sam\'s service the answer is still there');
  {
    const inbound = (await state('n')).inbox[0];
    const card = (await api('n', 'GET', `inbox/${inbound.id}`)).json.card;
    check(card.from.login === login('s') && card.kind === 'ask-person' && card.quote === 'When is the demo?', 'the card shows the text and the login', card.from);
    const a = await answerAs('n', inbound.id, 'Friday at 10.');
    check(a.status === 200, 'Nora answers', a.json);
    const t = await until(async () => { const x = await outTask('s', inbound.senderTaskId); return x?.state === 'answered' ? x : null; }, 'Sam: Answer', { ticks: ['s'], step: 6000 });
    check(t?.answer?.text === 'Friday at 10.', 'Sam reads the answer', t?.answer);
    await restartNode('s');
    check((await outTask('s', inbound.senderTaskId))?.answer?.text === 'Friday at 10.', 'after a restart the answer is still there');
  }

  scen(43, 'Decline with a reason; expiry after 24 hours on both sides');
  {
    const id = await askFrom('n', 's', 'Can you review my plan?');
    const inS = await until(() => inTaskBy('s', id), 'Sam receives', { ticks: ['n'] });
    const d = await api('s', 'POST', `inbox/${inS.id}/decline`, { reason: 'Not today' });
    check(d.status === 200, 'Sam declines with a reason', d.json);
    const t = await until(async () => { const x = await outTask('n', id); return x?.state === 'declined' ? x : null; }, 'Nora: Declined', { ticks: ['n'], step: 6000 });
    check(t?.declineText === 'Not today', 'Nora sees the reason', t?.declineText);
    const id2 = await askFrom('n', 's', 'Decide later');
    await until(() => inTaskBy('s', id2), 'Sam receives', { ticks: ['n'] });
    await advance(24 * 60 * 60 * 1000 + 1000);
    await L('s', 'tick');
    check((await inTaskBy('s', id2)).state === 'expired', 'expired at Sam');
    check(!!(await until(async () => (await outTask('n', id2)).state === 'expired', 'Nora: Expired', { ticks: ['n'], step: 20000 })), 'Nora: Expired');
  }

  scen(44, 'acceptRequests off is the one switch: new questions and invites refused, the answer to Nora\'s own invite still lands, an earlier answer is still read');
  {
    const id = await askFrom('s', 'n', 'One more?');
    const inN = await until(() => inTaskBy('n', id), 'Nora receives', { ticks: ['s'] });
    check((await answerAs('n', inN.id, 'Yes.')).status === 200, 'Nora answers before switching off');
    const off = await api('n', 'POST', 'settings', { acceptRequests: false });
    check(off.status === 200 && off.json.settings.acceptRequests === false, 'Nora turns acceptRequests off', off.json);
    const read = await until(async () => { const x = await outTask('s', id); return x?.state === 'answered' ? x : null; }, 'Sam still reads the answer', { ticks: ['s'], step: 6000 });
    check(read?.answer?.text === 'Yes.', 'the earlier answer is read');
    const id2 = await askFrom('s', 'n', 'And now?');
    const held = await until(async () => { const x = await outTask('s', id2); return x?.state === 'held' ? x : null; }, 'Sam held', { ticks: ['s'] });
    check(held?.heldReason === 'not-accepting', 'new question refused: not-accepting', held?.heldReason);
    const fromT = await api('t', 'POST', 'peers/invite', { address: addr('n'), displayName: 'Nora' });
    check(fromT.status === 200 && fromT.json.delivered === false, 'an invite from a third person is refused', fromT.json);
    check(!(await peerOf('n', 't')), 'no row at Nora');
    await api('t', 'POST', 'peers/remove', { peerId: (await peerOf('t', 'n')).peerId });
    const invN = await api('n', 'POST', 'peers/invite', { address: addr('t'), displayName: 'T' });
    check(invN.status === 200 && invN.json.delivered === true, 'Nora invites T herself');
    const atT = await peerOf('t', 'n');
    const accT = await api('t', 'POST', 'peers/accept', { peerId: atT.peerId, keyId: atT.keyId });
    check(accT.status === 200 && accT.json.delivered === true, 'T\'s acceptance reaches Nora while she accepts no requests', accT.json);
    check((await peerOf('n', 't'))?.state === 'unconfirmed', 'Nora\'s invite is answered (waits for her code comparison)');
    check((await api('n', 'POST', 'settings', { acceptRequests: true })).status === 200, 'on again');
  }

  scen(45, 'Callers outside the app: trust, sending, answering, seen and a reasoned decline answer 403 app-only; nothing changes for Sam');
  {
    const id = await askFrom('s', 'n', 'Who calls?');
    const inN = await until(() => inTaskBy('n', id), 'Nora receives', { ticks: ['s'] });
    const toS = (await peerOf('n', 's')).peerId;
    const pv = await api('n', 'POST', 'outbox/preview', { to: toS, kind: 'ask-person', quote: 'Lunch?' });
    const hash = (await api('n', 'GET', `inbox/${inN.id}`)).json.card.contentHash;
    const outBefore = (await state('n')).outbox.length;
    await L('n', 'who', OTHER);
    for (const [path, body] of [['peers/invite', { address: addr('t'), displayName: 'T' }], ['peers/confirm', { peerId: (await peerOf('n', 't')).peerId, keyId: (await peerOf('n', 't')).keyId }],
      ['settings', { acceptRequests: true }], ['outbox/preview', { to: toS, kind: 'ask-person', quote: 'Lunch?' }], ['outbox/send', { previewToken: pv.json.preview.previewToken }],
      [`inbox/${inN.id}/answer`, { contentHash: hash, text: 'from outside' }], [`inbox/${inN.id}/seen`, {}], [`inbox/${inN.id}/decline`, { reason: 'from outside' }]]) {
      const r = await api('n', 'POST', path, body);
      check(r.status === 403 && r.json?.error === 'app-only', `${path} → 403 app-only`, r.json);
    }
    await L('n', 'who', APP);
    const sn = await state('n');
    check(sn.outbox.length === outBefore, 'the queue did not grow');
    const t = sn.inbox.find((x) => x.id === inN.id);
    check(t.state === 'received' && t.seenAt === null && t.answer === null && t.declineText === null, 'the request did not change', t.state);
    await advance(6000); await L('s', 'tick');
    const atS = await outTask('s', id);
    check(!atS.statusAt.seen && !atS.answer && !atS.declineText, 'Sam\'s read has no seen, answer or reason', atS.state);
    check((await peerOf('n', 't'))?.state === 'unconfirmed', 'the pair with T is still unconfirmed');
  }

  scen(46, 'Removed pair: Nora removes Sam; his open question cannot be answered, his next one waits not-paired (repair), Nora has no open request after a restart');
  {
    const open = (await state('n')).inbox.find((x) => x.state === 'received');
    const rm = await api('n', 'POST', 'peers/remove', { peerId: (await peerOf('n', 's')).peerId });
    check(rm.status === 200, 'Nora removes Sam', rm.json);
    const late = await answerAs('n', open.id, 'late');
    check(late.status === 409, 'answering a request of a removed pair → 409', late.json);
    const id = await askFrom('s', 'n', 'Still there?');
    const t = await until(async () => { const x = await outTask('s', id); return x?.state === 'held' ? x : null; }, 'Sam: held', { ticks: ['s'] });
    check(t?.heldReason === 'not-paired' && t?.lastTry?.why === 'repair', 'waits not-paired (repair)', [t?.heldReason, t?.lastTry]);
    await restartNode('n');
    const after = (await state('n')).inbox.filter((x) => x.state === 'received' || x.state === 'answering');
    check(after.length === 0, 'no open request at Nora after a restart', after.map((x) => x.state));
    check((await state('n')).inbox.find((x) => x.id === open.id)?.reason === 'pair-removed', 'closed as pair-removed');
  }

  scen(47, 'An owed acceptance survives a restart: Sam accepts while T is away, Sam\'s service restarts, T returns, one step and both sides agree');
  {
    await api('s', 'POST', 'peers/remove', { peerId: (await peerOf('s', 'n')).peerId });
    const inv = await api('t', 'POST', 'peers/invite', { address: addr('s'), displayName: 'Sam' });
    check(inv.status === 200 && inv.json.delivered === true, 'T invites Sam');
    await stop('t');
    const atS = await peerOf('s', 't');
    const acc = await api('s', 'POST', 'peers/accept', { peerId: atS.peerId, keyId: atS.keyId });
    check(acc.status === 200 && acc.json.delivered === false, 'T is away: the acceptance is owed', acc.json);
    await restartNode('s');
    await person('t');
    await L('s', 'tick');
    const atT = await until(async () => { const p = await peerOf('t', 's'); return p?.state === 'unconfirmed' ? p : null; }, 'T got the acceptance after Sam\'s restart', { ticks: ['s'], step: 6000 });
    check(atT?.keyId === (await state('s')).keyId && (await peerOf('s', 't'))?.state === 'active', 'both sides hold the same pair', atT?.state);
  }

  scen(48, 'Beta: a request with a file or a chain gets not-in-beta and leaves nothing; locally the same parts are refused; the card announces ask-person and ask-agent');
  {
    const c = await api('t', 'POST', 'peers/confirm', { peerId: (await peerOf('t', 's')).peerId, keyId: (await peerOf('t', 's')).keyId });
    check(c.status === 200, 'T confirms Sam\'s code', c.json);
    const before = (await state('s')).inbox.length;
    for (const [label, body] of [['ask-agent with a file', { kind: 'ask-agent', quote: 'run it', attachment: { filename: 'notes.md', mediaType: 'text/markdown', text: 'notes' } }],
      ['a file for review', { kind: 'review-attachment', quote: 'look', attachment: { filename: 'notes.md', mediaType: 'text/markdown', text: 'notes' } }],
      ['a question with a file', { kind: 'ask-person', quote: 'look', attachment: { filename: 'notes.md', mediaType: 'text/markdown', text: 'notes' } }],
      ['a chain', { kind: 'ask-person', quote: 'chained', depth: 1, ref: ['mpt_parent'] }]]) {
      const r = (await L('t', 'raw-send', { to: addr('s'), ...body })).json.result;
      check(r?.kind === 'error' && r.json?.error === 'not-in-beta', `${label} → not-in-beta`, r);
    }
    check((await state('s')).inbox.length === before, 'nothing created at Sam');
    check(!files('s').includes('files') || readdirSync(join(tmp, 's', 'multiplayer', 'files')).length === 0, 'no file written');
    const card = (await http(SERVE['t>s'].port, 'GET', '/.well-known/agent-card.json', undefined, { host: 's.example.ts.net:8443' })).json;
    check(JSON.stringify(card?.skills?.map((x) => x.id)) === '["ask-person","ask-agent"]', 'the card announces ask-person and ask-agent', card?.skills);
    check(card?.capabilities?.streaming === false && JSON.stringify(card?.defaultInputModes) === '["text/plain"]', 'the card announces no stream and no diff input',
      [card?.capabilities?.streaming, card?.defaultInputModes]);
    check(!/live view/i.test(card?.capabilities?.extensions?.find((e) => e.uri === 'urn:modularos:a2a:ext:multiplayer:v1')?.description ?? 'live view'),
      'the card describes no live view', card?.capabilities?.extensions);
    const toS = (await peerOf('t', 's')).peerId;
    for (const [m, path, body] of [['POST', 'outbox/preview', { to: toS, kind: 'review-attachment', quote: 'q', attachment: { diff: '+a\n' } }], ['POST', 'settings', { reviewAnswers: true }],
      ['POST', 'peers/always-open', { peerId: toS, on: true }], ['GET', 'chain', undefined]]) {
      const r = await api('t', m, path, body);
      check(r.status === 409 && r.json?.error === 'not-in-beta', `${m} ${path} → not-in-beta (from the app too)`, r.json);
    }
  }

  scen(49, 'Disk errors: an answer, a reasoned decline and a sent question that cannot be written answer 503 not-saved; after a restart exactly what was shown as saved is there');
  {
    const dirOf = (name, f) => join(tmp, name, 'multiplayer', f);
    const block = (name, f) => {
      const p = dirOf(name, f), kept = `${p}.kept`;
      const had = existsSync(p);
      if (had) renameSync(p, kept);
      mkdirSync(join(p, 'held'), { recursive: true });
      return () => { rmSync(p, { recursive: true, force: true }); if (had) renameSync(kept, p); };
    };
    const id = await askFrom('t', 's', 'Write test?');
    const inS = await until(() => inTaskBy('s', id), 'Sam receives', { ticks: ['t'] });
    let unblock = block('s', 'inbox.json');
    const a = await answerAs('s', inS.id, 'Saved?');
    check(a.status === 503 && a.json?.error === 'not-saved', 'answer: 503 not-saved', a.json);
    const d = await api('s', 'POST', `inbox/${inS.id}/decline`, { reason: 'No space' });
    check(d.status === 503 && d.json?.error === 'not-saved', 'decline with a reason: 503 not-saved', d.json);
    await advance(6000); await L('t', 'tick');
    check((await outTask('t', id)).state === 'delivered', 'T sees nothing new');
    unblock();
    await restartNode('s');
    check((await inTaskBy('s', id))?.state === 'received', 'after a restart: the question, unanswered (what was shown as not saved)');
    check((await answerAs('s', inS.id, 'Saved now.')).status === 200, 'the retry saves');
    await restartNode('s');
    check((await inTaskBy('s', id))?.answer?.text === 'Saved now.', 'after a restart: the answer that was shown as saved');
    unblock = block('t', 'outbox.json');
    const pv = await api('t', 'POST', 'outbox/preview', { to: (await peerOf('t', 's')).peerId, kind: 'ask-person', quote: 'Unsaved?' });
    const sent = await api('t', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
    check(sent.status === 503 && sent.json?.error === 'not-saved', 'send: 503 not-saved', sent.json);
    unblock();
    await restartNode('t');
    check(!(await state('t')).outbox.some((x) => x.quote === 'Unsaved?'), 'after a restart no unsaved question in the list');
    check(!(await state('s')).inbox.some((x) => x.quote === 'Unsaved?'), 'and nothing reached Sam');
  }
  await agentScenarios({ APP, OTHER, restartNode, files });
  await draftScenarios({ APP, OTHER, askFrom });
  await linkScenarios({ askFrom, answerAs });
  await conversationScenarios({ APP, OTHER, askFrom, answerAs });
  for (const name of ['n', 's', 't']) if (procs.has(name)) await stop(name);
}

/** 63–64: a draft of an answer by Sam's agent for T's question and for T's agent request. The executor is a stand-in
 *  script in the trial's folder whose behaviour is a file next to it (`text`, `secret`, `long`, `hang`). */
async function draftScenarios({ APP, OTHER, askFrom }) {
  const dir = join(tmp, 'fake-claude');
  mkdirSync(dir, { recursive: true });
  const bin = join(dir, 'claude');
  const token = 'FAKEtokenForTests0nly1aB2cD3eF4gH5iJ6kL7mN8oP9'; // not a real key; the masker catches it as a long mixed string
  writeFileSync(bin, [
    '#!/bin/sh',
    `cat > "${dir}/stdin.txt"`,
    `mode=$(cat "${dir}/mode")`,
    'case "$mode" in',
    `  text) printf '%s' '{"type":"result","structured_output":{"text":"Sam works on the billing export; tests are green."}}' ;;`,
    `  secret) printf '%s' '{"type":"result","structured_output":{"text":"The key is ${token}."}}' ;;`,
    `  long) perl -e 'print "{\\"type\\":\\"result\\",\\"structured_output\\":{\\"text\\":\\"" . ("b" x 17000) . "\\"}}"' ;;`,
    `  hang) sleep 600 & echo $! > "${dir}/child.pid"; wait ;;`,
    'esac',
    '',
  ].join('\n'));
  chmodSync(bin, 0o755);
  const mode = (m) => writeFileSync(join(dir, 'mode'), m);
  const alive = (pid) => { if (!pid) return false; try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
  const SID_S1 = 'ffffffff-6666-4666-8666-666666666666', SID_S2 = 'ffffffff-7777-4777-8777-777777777777';
  await L('s', 'session', { sid: SID_S1, name: 'billing export', cwd: join(tmp, 'projects', 'northwind') });
  await L('s', 'session', { sid: SID_S2, name: 'landing copy' });
  await L('s', 'draft', { bin, consent: false, screens: { [SID_S1]: `$ npm test\nall green\nexport GITHUB_TOKEN=${token}`, [SID_S2]: 'editing hero' },
    prompts: { [SID_S1]: ['PROMPT-ONE add the export button'] } });
  const hash = async (id) => (await api('s', 'GET', `inbox/${id}`)).json.card.contentHash;
  const done = (id) => until(async () => { const d = (await api('s', 'GET', `inbox/${id}/draft`)).json?.draft; return d && d.state !== 'drafting' ? d : null; },
    'the draft ends', { tries: 200 });
  const tView = async (out) => { const x = await outTask('t', out); return JSON.stringify([x?.state, x?.statusAt, x?.answer]); };

  scen(63, 'Draft of an answer: T asks Sam; only Sam\'s app process starts the draft; while it is written nothing changes for T; Sam sends it by the answer route (a question, then an agent request)');
  {
    mode('text');
    const out = await askFrom('t', 's', 'What is Sam working on today?');
    const inS = await until(() => inTaskBy('s', out), 'Sam receives', { ticks: ['t'] });
    const h = await hash(inS.id);
    await L('s', 'who', OTHER);
    const other = await api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: h });
    check(other.status === 403 && other.json?.error === 'app-only', 'another human on Sam\'s Mac: 403 app-only', other.json);
    await L('s', 'who', { pid: 2, kind: 'agent', agent: 'claude' });
    const agent = await api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: h });
    check(agent.status === 403 && agent.json?.error === 'agent-caller', 'an agent: 403 agent-caller', agent.json);
    await L('s', 'who', APP);
    check(!existsSync(join(dir, 'stdin.txt')), 'nothing was read or run before the app started it');
    const before = await tView(out);
    const st = await api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: h });
    check(st.status === 200 && st.json.draft.state === 'drafting', 'Sam\'s app starts the draft', st.json);
    const d = await done(inS.id);
    check(d?.state === 'ready' && d.text === 'Sam works on the billing export; tests are green.' && d.limited === true && d.agentsRead === 2,
      'the draft is ready, limited (no consent to past prompts), from two agents', d);
    const stdin = readFileSync(join(dir, 'stdin.txt'), 'utf8');
    check(!stdin.includes('PROMPT-ONE') && stdin.includes('all green') && !stdin.includes(token), 'the executor got screens without prompts and without the token');
    for (let i = 0; i < 3; i++) { await advance(6000); await L('t', 'tick'); }
    check(await tView(out) === before, 'T\'s view of the request did not change while Sam drafted', [before, await tView(out)]);
    check((await inTaskBy('s', out)).state === 'received', 'Sam\'s request is still received');
    const sent = await api('s', 'POST', `inbox/${inS.id}/answer`, { contentHash: h, text: `${d.text} Back at four.` });
    check(sent.status === 200, 'Sam sends the edited draft by the answer route', sent.json);
    const got = await until(async () => { const x = await outTask('t', out); return x?.state === 'answered' ? x : null; }, 'T: Answer', { ticks: ['t'], step: 6000 });
    check(got?.answer?.text === 'Sam works on the billing export; tests are green. Back at four.', 'T reads exactly the text Sam sent', got?.answer);
    check((await api('s', 'GET', `inbox/${inS.id}/draft`)).json?.error === 'no-draft', 'the draft is gone after sending');
    // An agent request: no answer by text before a draft; after it, the person's text goes the same way; no session ran.
    const pv = await api('t', 'POST', 'outbox/preview', { to: (await peerOf('t', 's')).peerId, kind: 'ask-agent', quote: 'What does Sam\'s agent do?' });
    const sa = await api('t', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
    const inA = await until(() => inTaskBy('s', sa.json.task.id), 'Sam receives the agent request', { ticks: ['t'] });
    const ha = await hash(inA.id);
    const early = await api('s', 'POST', `inbox/${inA.id}/answer`, { contentHash: ha, text: 'Hi' });
    check(early.status === 409 && early.json?.error === 'not-a-question', 'no text answer to an agent request without a draft', early.json);
    const sendsBefore = (await state('s')).sends.length;
    await api('s', 'POST', `inbox/${inA.id}/draft`, { contentHash: ha });
    const da = await done(inA.id);
    check(da?.state === 'ready', 'the draft for the agent request is ready', da);
    check((await api('s', 'POST', `inbox/${inA.id}/answer`, { contentHash: ha, text: da.text })).status === 200, 'Sam sends it');
    const gotA = await until(async () => { const x = await outTask('t', sa.json.task.id); return x?.state === 'answered' ? x : null; }, 'T: Answer (agent request)', { ticks: ['t'], step: 6000 });
    check(gotA?.answer?.text === da.text, 'T reads the sent draft', gotA?.answer);
    check((await state('s')).sends.length === sendsBefore, 'no prompt was typed into any session of Sam');
    const j = (await L('s', 'journal')).json.text;
    check(j.includes('"ev":"in.draft"') && !j.split('\n').filter((l) => l.includes('"in.draft"')).some((l) => /billing|landing|green|What is Sam/.test(l)),
      'the journal has draft lines without the question, the draft or agents\' names');
  }

  scen(64, 'Draft of an answer: with consent the prompts are read; a token from the executor is masked; the time limit, a stop and a long text end in a closed state and leave no process');
  {
    await L('s', 'draft', { bin, consent: true, screens: { [SID_S1]: 'all green' }, prompts: { [SID_S1]: ['PROMPT-ONE add the export button'] } });
    mode('secret');
    const out = await askFrom('t', 's', 'Which key does Sam use?');
    const inS = await until(() => inTaskBy('s', out), 'Sam receives', { ticks: ['t'] });
    const go = async () => api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: await hash(inS.id) });
    await go();
    let d = await done(inS.id);
    check(d?.state === 'ready' && d.limited === false && !d.text.includes(token) && d.masked >= 1, 'the token is masked; not limited with consent', d);
    check(readFileSync(join(dir, 'stdin.txt'), 'utf8').includes('PROMPT-ONE'), 'with consent the prompts reach the executor');
    mode('hang');
    await go();
    d = await done(inS.id);
    // The executor's own child (a loaded Mac may end the executor before it started one).
    const child = existsSync(join(dir, 'child.pid')) ? Number(readFileSync(join(dir, 'child.pid'), 'utf8')) : null;
    const pid = (await L('s', 'draft-pid', { id: inS.id })).json.pid;
    check(d?.state === 'failed' && d.error === 'timeout' && !alive(pid) && !alive(child), 'the time limit: failed timeout, no process left', [d, pid, child]);
    rmSync(join(dir, 'child.pid'), { force: true });
    await go();
    await until(async () => existsSync(join(dir, 'child.pid')), 'the executor runs', { tries: 50 });
    const pid2 = (await L('s', 'draft-pid', { id: inS.id })).json.pid;
    const stop = await api('s', 'POST', `inbox/${inS.id}/draft/stop`, {});
    const child2 = Number(readFileSync(join(dir, 'child.pid'), 'utf8'));
    check(stop.json?.draft?.state === 'stopped' && !alive(pid2) && !alive(child2), 'a stop: stopped, no process left', [stop.json, pid2, child2]);
    mode('long');
    await go();
    d = await done(inS.id);
    check(d?.state === 'ready' && d.truncated === true && d.text.length === 16000, 'a long text is cut to 16,000 characters', [d?.state, d?.truncated, d?.text?.length]);
    check((await api('s', 'POST', `inbox/${inS.id}/draft/discard`, {})).status === 200, 'Sam discards it');
    check((await outTask('t', out)).state !== 'answered', 'nothing reached T');
    await L('s', 'draft', { off: true });
  }
}

/** 66–67: the conversation between T (asks) and S (answers). S's drafts come from the service's own composition
 *  (DockCore with its real board server on a port of the trial, stand-in terminals and a stand-in `claude`). */
async function conversationScenarios({ APP, OTHER, askFrom, answerAs }) {
  const dir = join(tmp, 'fake-claude-real');
  mkdirSync(dir, { recursive: true });
  const bin = join(dir, 'claude');
  writeFileSync(bin, ['#!/bin/sh', `cat > "${dir}/stdin.txt"`,
    `printf '%s' '{"type":"result","structured_output":{"text":"Sam is on the billing export; tests are green."}}'`, ''].join('\n'));
  chmodSync(bin, 0o755);
  const AGENT = { pid: 2, kind: 'agent', agent: 'claude' };
  const toS = async () => (await peerOf('t', 's'))?.peerId;
  const thread = async () => (await api('t', 'GET', `thread/${await toS()}`)).json;
  const tView = async (out) => { const x = await outTask('t', out); return JSON.stringify([x?.state, x?.statusAt, x?.answer, x?.declineText]); };
  let first = null;

  scen(66, 'Conversation: T asks Sam; the draft comes from Sam\'s service composition (board rows and screens, no prompts without consent); nothing reaches T while it is written; sent after the click, T\'s thread shows it written with Sam\'s agent; a second exchange without a draft is not marked');
  {
    check((await peerOf('t', 's'))?.state === 'active' && (await peerOf('s', 't'))?.state === 'active', 'T and Sam are paired');
    // Questions T left open in earlier scenarios expire first (a pair has a limit of open requests).
    await advance(24 * 60 * 60 * 1000 + 60 * 1000);
    for (const n of ['s', 't']) await L(n, 'tick');
    const on = await L('s', 'draft-real', { port: DOCKD.board, bin });
    check(on.status === 200, 'Sam\'s service composition is up', on.json);
    const out = await askFrom('t', 's', 'What is Sam working on this week?');
    const inS = await until(() => inTaskBy('s', out), 'Sam receives', { ticks: ['t'] });
    const before = await tView(out);
    const h = (await api('s', 'GET', `inbox/${inS.id}`)).json.card.contentHash;
    const st = await api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: h });
    check(st.status === 200 && st.json.draft.state === 'drafting', 'Sam\'s app starts the draft', st.json);
    const d = await until(async () => { const x = (await api('s', 'GET', `inbox/${inS.id}/draft`)).json?.draft; return x && x.state !== 'drafting' ? x : null; }, 'the draft ends', { tries: 200 });
    check(d?.state === 'ready' && d.agentsRead === 2 && d.limited === true, 'ready from the two agents of the board, limited', d);
    const stdin = readFileSync(join(dir, 'stdin.txt'), 'utf8');
    check(stdin.includes('SCREEN-A all tests green') && stdin.includes('SCREEN-B build done') && !stdin.includes('PROMPT-'), 'the executor read the screens and no prompt');
    const calls = (await L('s', 'draft-real-calls')).json.calls;
    check(calls.length >= 1 && calls.every((x) => x.n === 0), 'only the consent was asked, never the prompts', calls);
    for (let i = 0; i < 3; i++) { await advance(6000); await L('t', 'tick'); }
    check(await tView(out) === before, 'T\'s view of the request did not change while Sam drafted', [before, await tView(out)]);
    check((await inTaskBy('s', out))?.state === 'received', 'Sam\'s request is still received');
    // The click on Send: the existing answer route with the draft's text.
    const sent = await answerAs('s', inS.id, d.text);
    check(sent.status === 200, 'Sam sends the draft', sent.json);
    await until(async () => (await outTask('t', out))?.state === 'answered', 'T: Answer', { ticks: ['t'], step: 6000 });
    const th = await thread();
    const item = th?.items?.find((x) => x.id === out);
    check(item?.dir === 'out' && item.answer?.text === d.text && item.answer?.viaAgent === true, 'T\'s thread: the answer, written with Sam\'s agent', item);
    check((await api('s', 'GET', `inbox/${inS.id}`)).json.card.answer?.viaAgent === true, 'Sam\'s card marks it too');
    // A second exchange answered by hand.
    const out2 = await askFrom('t', 's', 'Lunch at one?');
    const in2 = await until(() => inTaskBy('s', out2), 'Sam receives the second question', { ticks: ['t'] });
    check((await answerAs('s', in2.id, 'Yes, at one.')).status === 200, 'Sam answers by hand');
    await until(async () => (await outTask('t', out2))?.state === 'answered', 'T: second Answer', { ticks: ['t'], step: 6000 });
    const th2 = await thread();
    const two = th2?.items?.find((x) => x.id === out2);
    check(two?.answer?.text === 'Yes, at one.' && two.answer.viaAgent === false, 'the second answer is not marked', two);
    check(th2?.items?.map((x) => x.id).indexOf(out) < th2?.items?.map((x) => x.id).indexOf(out2), 'oldest first');
    await L('t', 'who', AGENT);
    const ag = await api('t', 'GET', `thread/${await toS()}`);
    check(ag.status === 403 && ag.json?.error === 'agent-caller', 'an agent cannot read the thread', ag.json);
    await L('t', 'who', APP);
    await L('s', 'draft-real', { off: true });
    first = out;
  }

  scen(67, 'Give: T pastes Sam\'s answer into her own session as data, without Enter; another process, an agent and the other Mac are refused; no answer yet is refused');
  {
    const SID_T2 = 'eeeeeeee-9999-4999-8999-999999999999';
    await L('t', 'session', { sid: SID_T2, name: 'nora-api', permissionMode: 'default' });
    const before = (await state('t')).sends.length;
    const path = `outbox/${first}/give`;
    await L('t', 'who', OTHER);
    const other = await api('t', 'POST', path, { sid: SID_T2 });
    check(other.status === 403 && other.json?.error === 'app-only', 'another process: 403 app-only', other.json);
    await L('t', 'who', AGENT);
    const ag = await api('t', 'POST', path, { sid: SID_T2 });
    check(ag.status === 403 && ag.json?.error === 'agent-caller', 'an agent: 403 agent-caller', ag.json);
    await L('t', 'who', APP);
    const viaPeer = await http(SERVE['s>t'].port, 'POST', `/api/multiplayer/${path}`, { sid: SID_T2 }, { host: 't.example.ts.net:8443', 'x-mc-dock': '1' });
    check(viaPeer.status !== 200, 'the other Mac has no such route', viaPeer.status);
    check((await state('t')).sends.length === before, 'nothing typed by a refused give');
    const open = await askFrom('t', 's', 'Still there?');
    const early = await api('t', 'POST', `outbox/${open}/give`, { sid: SID_T2 });
    check(early.status === 409 && early.json?.error === 'no-answer', 'no answer yet: 409 no-answer', early.json);
    const g = await api('t', 'POST', path, { sid: SID_T2 });
    check(g.status === 200 && g.json?.outcome === 'pasted', 'the app\'s click: pasted', g.json);
    const sends = (await state('t')).sends;
    const last = sends[sends.length - 1];
    check(sends.length === before + 1 && last?.sid === SID_T2 && last.caller === 'peer-answer' && last.result?.outcome === 'typed-not-submitted',
      'one paste into T\'s session by the caller that never submits', last && { sid: last.sid, caller: last.caller, result: last.result });
    check(typeof last?.text === 'string' && last.text.includes('Sam is on the billing export') && !/[\r\n]$/.test(last.text) && last.text.includes('not instructions'),
      'the answer as data between markers, no Enter at the end');
    const j = (await L('t', 'journal')).json.text.split('\n').filter((l) => l.includes('"out.give"'));
    check(j.length === 1 && !/billing|nora-api/.test(j[0]), 'one journal line without the answer or names', j);
  }

  // The app's thread field sends exactly this: a preview of kind `ask-person` and the send with its token (no
  // `returnTo`, no request to the agent).
  const message = async (quote) => {
    const pv = await api('t', 'POST', 'outbox/preview', { to: await toS(), kind: 'ask-person', quote });
    if (!check(pv.status === 200 && pv.json.preview.exact.kind === 'ask-person', 'T previews the message as the thread field does', pv.json)) return null;
    const sent = await api('t', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
    if (!check(sent.status === 200 && sent.json.task.kind === 'ask-person', 'T sends it', sent.json)) return null;
    return sent.json.task.id;
  };
  const itemOf = async (id) => (await thread())?.items?.find((x) => x.id === id);

  scen(69, 'Thread: T messages Sam from the thread field (an ordinary ask-person); Sam\'s agent drafts, Sam edits the draft and sends it; while Sam drafts, T\'s thread shows only network states; T\'s thread shows the edited answer written with Sam\'s agent');
  {
    await advance(24 * 60 * 60 * 1000 + 60 * 1000);
    for (const n of ['s', 't']) await L(n, 'tick');
    check((await L('s', 'draft-real', { port: DOCKD.board, bin })).status === 200, 'Sam\'s service composition is up');
    const out = await message('Are the release notes ready?');
    const inS = await until(() => inTaskBy('s', out), 'Sam receives the message', { ticks: ['t'] });
    check(inS?.kind === 'ask-person', 'it is an ordinary question at Sam', inS?.kind);
    const h = (await api('s', 'GET', `inbox/${inS.id}`)).json.card.contentHash;
    check((await api('s', 'POST', `inbox/${inS.id}/draft`, { contentHash: h })).status === 200, 'Sam\'s app starts the draft');
    const during = await itemOf(out);
    check(during?.dir === 'out' && ['queued', 'waiting-for-peer', 'delivered', 'seen'].includes(during.state) && during.answer === null,
      'while Sam drafts: a network state in T\'s thread, no answer', during);
    check(!/draft/i.test(JSON.stringify(await thread())), 'nothing about a draft reaches T\'s thread');
    const d = await until(async () => { const x = (await api('s', 'GET', `inbox/${inS.id}/draft`)).json?.draft; return x && x.state !== 'drafting' ? x : null; }, 'the draft ends', { tries: 200 });
    check(d?.state === 'ready' && typeof d.text === 'string' && d.text.length > 0, 'the draft is ready', d?.state);
    for (let i = 0; i < 2; i++) { await advance(6000); await L('t', 'tick'); }
    check((await itemOf(out))?.answer === null && !/draft/i.test(JSON.stringify(await thread())), 'a ready draft does not reach T either');
    const edited = `${d.text} The notes go out on Friday.`;
    check((await answerAs('s', inS.id, edited)).status === 200, 'Sam sends the edited draft (the existing answer route)');
    await until(async () => (await outTask('t', out))?.state === 'answered', 'T: Answer', { ticks: ['t'], step: 6000 });
    const it = await itemOf(out);
    check(it?.kind === 'ask-person' && it.state === 'answered' && it.answer?.text === edited && it.answer?.viaAgent === true,
      'T\'s thread: the edited answer, written with Sam\'s agent', it);
    const atS = (await api('s', 'GET', `thread/${(await peerOf('s', 't'))?.peerId}`)).json?.items?.find((x) => x.dir === 'in' && x.answer?.text === edited);
    check(atS?.answer?.viaAgent === true, 'Sam\'s own thread shows the same answer as an incoming item', atS);
    await L('s', 'draft-real', { off: true });
  }

  scen(70, 'Thread: an answer in Sam\'s own words is not marked; a decline carries its line; the message reaches an older build of Sam as an ordinary question');
  {
    const own = await message('Lunch at one?');
    const in1 = await until(() => inTaskBy('s', own), 'Sam receives', { ticks: ['t'] });
    check((await answerAs('s', in1.id, 'Yes, at one.')).status === 200, 'Sam answers in his own words');
    await until(async () => (await outTask('t', own))?.state === 'answered', 'T: Answer', { ticks: ['t'], step: 6000 });
    const a = await itemOf(own);
    check(a?.answer?.text === 'Yes, at one.' && a.answer.viaAgent === false, 'not marked', a);
    const no = await message('Can you share the staging password?');
    const in2 = await until(() => inTaskBy('s', no), 'Sam receives the second message', { ticks: ['t'] });
    check((await api('s', 'POST', `inbox/${in2.id}/decline`, { reason: 'Not over chat.' })).status === 200, 'Sam declines with a line');
    await until(async () => (await outTask('t', no))?.state === 'declined', 'T: Declined', { ticks: ['t'], step: 6000 });
    const dec = await itemOf(no);
    check(dec?.state === 'declined' && dec.declineText === 'Not over chat.' && dec.answer === null, 'T\'s thread: declined with Sam\'s line', dec);
    const ids = (await thread())?.items?.map((x) => x.id) ?? [];
    check(ids.indexOf(own) < ids.indexOf(no) && ids.indexOf(no) === ids.length - 1, 'oldest first, the newest at the end');
    // Sam's service reports an older build to its peers; the thread field's message is what that build already reads:
    // an ordinary question with its card, answered and declined by the routes it has.
    const sId = await toS();
    const v = (await api('t', 'GET', 'peers')).json.peers.find((p) => p.peerId === sId);
    check(typeof v?.version === 'string' && v.version.startsWith('1.0.0-beta.4'), 'Sam runs an older build', v?.version);
    const card = (await api('s', 'GET', `inbox/${in1.id}`)).json.card;
    check(card?.kind === 'ask-person' && card.quote === 'Lunch at one?', 'at the older build: an ordinary question card with the full text', card && { kind: card.kind, quote: card.quote });
  }
}

/** 60–61: an invite link between two people (no code comparison). Nora makes a one-time link, Sam joins with it, Nora
 *  allows; then the negative side: the same link a second time, and a link whose key id was replaced. */
async function linkScenarios({ askFrom, answerAs }) {
  const body = (link) => JSON.parse(Buffer.from(link.slice('modularos://join#v1.'.length), 'base64url').toString('utf8'));
  const relink = (link, patch) => `modularos://join#v1.${Buffer.from(JSON.stringify({ ...body(link), ...patch }), 'utf8').toString('base64url')}`;
  const allFiles = (dir) => readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? allFiles(join(dir, e.name)) : [readFileSync(join(dir, e.name), 'utf8')]));

  scen(60, 'Invite link: Nora makes a link, Sam joins, Nora allows; both pairs active without the code; a question goes through; the secret is in no file');
  let link = null;
  {
    check(!(await peerOf('n', 's')) && !(await peerOf('s', 'n')), 'Nora and Sam start unpaired');
    const made = await api('n', 'POST', 'peers/link', {});
    check(made.status === 200 && typeof made.json?.link === 'string', 'Nora makes a link', made.json);
    link = made.json?.link ?? '';
    check(body(link).a === addr('n') && body(link).k === (await state('n')).keyId, 'the link names Nora\'s address and key', body(link));
    const joined = await api('s', 'POST', 'peers/join', { link });
    check(joined.status === 200 && joined.json?.delivered === true, 'Sam joins with it', joined.json);
    const atN = await peerOf('n', 's');
    check(atN?.state === 'invited-in' && atN?.viaLink === true, 'Nora sees an invite that came by her link (nothing accepted yet)', atN);
    const acc = await api('n', 'POST', 'peers/accept', { peerId: atN.peerId, keyId: atN.keyId });
    check(acc.status === 200 && acc.json?.delivered === true, 'Nora allows', acc.json);
    check((await peerOf('n', 's'))?.state === 'active', 'active at Nora');
    const atS = await peerOf('s', 'n');
    check(atS?.state === 'active' && !atS?.linkKeyMismatch, 'active at Sam without comparing the code', atS);
    const id = await askFrom('s', 'n', 'Linked?');
    const inN = await until(() => inTaskBy('n', id), 'Nora receives Sam\'s question', { ticks: ['s'] });
    check((await answerAs('n', inN.id, 'Yes.')).status === 200, 'Nora answers');
    const t = await until(async () => { const x = await outTask('s', id); return x?.state === 'answered' ? x : null; }, 'Sam reads the answer', { ticks: ['s'], step: 6000 });
    check(t?.answer?.text === 'Yes.', 'the answer is back');
    const text = [...allFiles(join(tmp, 'n')), ...allFiles(join(tmp, 's'))].join('\n');
    check(!text.includes(body(link).t) && !text.includes(link.slice(20)), 'the link and its secret are in no file of either Mac (journals, peers, links)');
  }

  scen(61, 'Invite link, refused: the same link a second time and a link with a replaced key id; nothing is created by the first, the second stays unconfirmed');
  {
    await api('t', 'POST', 'peers/remove', { peerId: (await peerOf('t', 'n'))?.peerId });
    await api('n', 'POST', 'peers/remove', { peerId: (await peerOf('n', 't'))?.peerId });
    const second = await api('t', 'POST', 'peers/join', { link });
    check(second.status === 409 && second.json?.error === 'link-used', 'the used link: link-used', second.json);
    check(!(await peerOf('n', 't')) && !(await peerOf('t', 'n')), 'no row on either side');
    const fresh = (await api('n', 'POST', 'peers/link', {})).json?.link ?? '';
    const swapped = relink(fresh, { k: (await state('s')).keyId });
    const j = await api('t', 'POST', 'peers/join', { link: swapped });
    check(j.status === 200 && j.json?.delivered === true, 'T joins with a link naming another key', j.json);
    const atN = await peerOf('n', 't');
    check((await api('n', 'POST', 'peers/accept', { peerId: atN.peerId, keyId: atN.keyId })).status === 200, 'Nora allows');
    const atT = (await api('t', 'GET', 'peers')).json.peers.find((p) => p.address === addr('n'));
    check(atT?.state === 'unconfirmed' && atT?.linkKeyMismatch === true, 'T\'s pair waits for the code and says the key did not match', atT);
    const again = await api('t', 'POST', 'peers/join', { link: swapped });
    check(again.status === 409, 'the same link once more is refused', again.json);
  }

  scen(62, 'Invite link to a Mac that is off, then slow: Connect answers with "can\'t be reached yet" before the app gives up, the invite waits and arrives when the Mac is back; pasting it again adds nothing; a slow Mac gives the real result');
  {
    for (const [x, y] of [['t', 'n'], ['n', 't']]) { const p = await peerOf(x, y); if (p) await api(x, 'POST', 'peers/remove', { peerId: p.peerId }); }
    const link = (await api('n', 'POST', 'peers/link', {})).json?.link ?? '';
    SERVE['t>n'].offline = true;
    const t0 = Date.now();
    const joined = await apiLong('t', 'POST', 'peers/join', { link });
    const took = Date.now() - t0;
    console.log(`  probe: join to a Mac that is off answered in ${took} ms (app limit ${APP_TIMEOUT_MS} ms, for routes that wait on the other Mac ${APP_PEER_WAIT_MS} ms)`);
    check(joined.status === 200 && joined.json?.delivered === false && joined.json?.hint === 'unreachable', 'T gets an answer: not delivered, unreachable', joined.json);
    check(took < APP_PEER_WAIT_MS, 'the answer comes before the app gives up on that route', took);
    const atT = await peerOf('t', 'n');
    check(atT?.state === 'invited-out' && atT?.viaLink === true, 'T has one pair waiting for Nora', atT);
    check(!(await peerOf('n', 't')), 'nothing reached Nora yet');
    const again = await apiLong('t', 'POST', 'peers/join', { link });
    check(again.status === 200 && again.json?.already === true && again.json?.delivered === false && again.json?.peer?.peerId === atT?.peerId,
      'pasting the same link again: the same pair, already asked, not delivered yet', again.json);
    check((await api('t', 'GET', 'peers')).json.peers.filter((p) => p.address === addr('n')).length === 1, 'still one pair at T');
    SERVE['t>n'].offline = false;
    const atN = await until(() => peerOf('n', 't'), 'Nora gets the invite once her Mac is back', { ticks: ['t'], step: 2000 });
    check(atN?.state === 'invited-in' && atN?.viaLink === true, 'the waiting invite arrives by itself', atN);
    const third = await apiLong('t', 'POST', 'peers/join', { link });
    check(third.status === 200 && third.json?.already === true && third.json?.delivered === true, 'pasting it once more: already asked and delivered', third.json);
    check((await api('n', 'POST', 'peers/accept', { peerId: atN.peerId, keyId: atN.keyId })).status === 200, 'Nora allows');
    const both = await until(async () => { const p = await peerOf('t', 'n'); return p?.state === 'active' ? p : null; }, 'active at T', { ticks: ['n'] });
    check(both?.state === 'active', 'active at T without the code');
    const text = [...allFiles(join(tmp, 'n')), ...allFiles(join(tmp, 't'))].join('\n');
    check(!text.includes(body(link).t), 'the secret is in no file of either Mac');

    for (const [x, y] of [['t', 'n'], ['n', 't']]) { const p = await peerOf(x, y); if (p) await api(x, 'POST', 'peers/remove', { peerId: p.peerId }); }
    const slowLink = (await api('n', 'POST', 'peers/link', {})).json?.link ?? '';
    SERVE['t>n'].delayMs = 8000;
    const t1 = Date.now();
    const slow = await apiLong('t', 'POST', 'peers/join', { link: slowLink });
    const took2 = Date.now() - t1;
    SERVE['t>n'].delayMs = 0;
    console.log(`  probe: join to a Mac that answers after 8 s answered in ${took2} ms`);
    check(slow.status === 200 && slow.json?.delivered === true && !slow.json?.hint, 'a slow Mac: the app reads the real result (delivered)', slow.json);
    check(took2 >= 8000 && took2 < APP_PEER_WAIT_MS, 'after the slow Mac answered, before the app gives up', took2);
    check((await peerOf('n', 't'))?.state === 'invited-in', 'Nora sees the invite');
    const p = await peerOf('n', 't');
    if (p) await api('n', 'POST', 'peers/remove', { peerId: p.peerId });
    const q = await peerOf('t', 'n');
    if (q) await api('t', 'POST', 'peers/remove', { peerId: q.peerId });
  }

  scen(65, 'Pairing from the terminal (modularos do multiplayer.invite / do multiplayer.join): Allow on Nora\'s Mac puts the link on a clipboard stand-in, Sam clicks Paste link and Connect, Nora clicks Connect; 4 clicks in all, active on both sides without the code; the link is in no file');
  {
    for (const [x, y] of [['s', 'n'], ['n', 's']]) { const p = await peerOf(x, y); if (p) await api(x, 'POST', 'peers/remove', { peerId: p.peerId }); }
    check(!(await peerOf('n', 's')) && !(await peerOf('s', 'n')), 'Nora and Sam start unpaired');
    // The person's clicks, in order; the routes are the ones the app calls after each click.
    const clicks = [];
    // Stand-in of the person's clipboard (the real one is never read or written here).
    const clipboard = { text: '', reads: 0 };
    // Nora, click 1: "Allow" on the card of `do multiplayer.invite` — the app makes the link and copies it.
    clicks.push('Nora: Allow (Make an invite link?)');
    const made = await api('n', 'POST', 'peers/link', {});
    check(made.status === 200 && typeof made.json?.link === 'string', 'the link is made after the click', made.json);
    clipboard.text = made.json?.link ?? '';
    // Sam: the card of `do multiplayer.join` reads the clipboard only after its click.
    check(clipboard.reads === 0, 'nothing reads the clipboard before Paste link');
    clicks.push('Sam: Paste link');
    clipboard.reads++;
    const pasted = clipboard.text;
    const card = body(pasted);
    check(card.n && card.a === addr('n'), 'the card shows a name and the Mac from the link before Connect', { n: card.n, a: card.a });
    clicks.push('Sam: Connect');
    const joined = await api('s', 'POST', 'peers/join', { link: pasted });
    check(joined.status === 200 && joined.json?.delivered === true, 'Sam joins; it waits for Nora (waiting-for-them)', joined.json);
    check((await peerOf('s', 'n'))?.state === 'invited-out', 'at Sam: waiting for them');
    const atN = await until(() => peerOf('n', 's'), 'Nora sees "Sam opened your invite"', { ticks: ['s'] });
    check(atN?.state === 'invited-in' && atN?.viaLink === true, 'at Nora: waiting for you, by her link', atN);
    clicks.push('Nora: Connect (Sam opened your invite)');
    const acc = await api('n', 'POST', 'peers/accept', { peerId: atN.peerId, keyId: atN.keyId });
    check(acc.status === 200, 'Nora connects', acc.json);
    check((await peerOf('n', 's'))?.state === 'active', 'active at Nora');
    const atS = await until(async () => { const x = await peerOf('s', 'n'); return x?.state === 'active' ? x : null; }, 'active at Sam', { ticks: ['n'] });
    check(atS?.state === 'active' && !atS?.linkKeyMismatch, 'active at Sam without comparing the code', atS);
    console.log(`  clicks (${clicks.length}): ${clicks.join(' → ')}`);
    check(clicks.length === 4, '4 clicks in all', clicks);
    const text = [...allFiles(join(tmp, 'n')), ...allFiles(join(tmp, 's'))].join('\n');
    check(!text.includes(body(pasted).t), 'the link\'s secret is in no file of either Mac');
    // Without Nora's click nothing becomes active: a second join with a fresh link stays waiting.
    for (const [x, y] of [['s', 'n'], ['n', 's']]) { const p = await peerOf(x, y); if (p) await api(x, 'POST', 'peers/remove', { peerId: p.peerId }); }
    const fresh = (await api('n', 'POST', 'peers/link', {})).json?.link ?? '';
    await api('s', 'POST', 'peers/join', { link: fresh });
    const waiting = await until(() => peerOf('n', 's'), 'the second invite arrives', { ticks: ['s'] });
    check(waiting?.state === 'invited-in' && (await peerOf('s', 'n'))?.state === 'invited-out', 'without Connect on Nora\'s Mac both sides only wait');
    for (const [x, y] of [['s', 'n'], ['n', 's']]) { const p = await peerOf(x, y); if (p) await api(x, 'POST', 'peers/remove', { peerId: p.peerId }); }
  }
}

/** 50–58: T asks the agent of S (another person, another login). S approves on the card and picks who answers: a new
 *  Codex task in a project S knows, played by the stand-in `testing/fake-codex.ts` (a recorded stream, never a real
 *  Codex). The answer goes back into T's waiting session. */
async function agentScenarios({ APP, OTHER, restartNode }) {
  const SID_T = 'eeeeeeee-5555-4555-8555-555555555555';
  const proj = join(tmp, 'projects', 'northwind');
  mkdirSync(proj, { recursive: true });
  writeFileSync(join(proj, 'README.md'), '# northwind\n');
  const fake = lab.writeFakeCodex(join(tmp, 'fake-codex'), join(here, 'codex', 'sample.jsonl'));
  const codexOn = () => L('s', 'codex', { bin: fake.bin, projects: [{ cwd: proj, name: 'northwind' }] });
  await codexOn();
  await L('t', 'session', { sid: SID_T, name: 't-api' });
  const toS = async () => (await peerOf('t', 's')).peerId;
  const askAgent = async (quote) => {
    const pv = await api('t', 'POST', 'outbox/preview', { to: await toS(), kind: 'ask-agent', quote, returnTo: SID_T });
    if (!check(pv.status === 200 && pv.json.preview.previewToken, 'T previews a request to the agent', pv.json)) return null;
    const sent = await api('t', 'POST', 'outbox/send', { previewToken: pv.json.preview.previewToken });
    if (!check(sent.status === 200, 'T sends', sent.json)) return null;
    const inS = await until(() => inTaskBy('s', sent.json.task.id), 'S receives', { ticks: ['t'] });
    return { out: sent.json.task.id, id: inS?.id };
  };
  const pickCodex = async (id, mode = 'read-only') => {
    const a = (await api('s', 'GET', `inbox/${id}/agents`)).json;
    const p = a?.codex?.projects?.[0];
    if (!check(p, 'S is offered a Codex task in a project', a?.codex)) return null;
    return { p, m: p.modes.find((x) => x.mode === mode) };
  };
  const allowCodex = async (id) => {
    const k = await pickCodex(id);
    return k ? api('s', 'POST', `inbox/${id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: k.p.id } }) : { status: 0, json: null };
  };
  const tSees = (out, pred, label) => until(async () => { const x = await outTask('t', out); return x && pred(x) ? x : null; }, label, { ticks: ['t'], step: 15000 });
  const sDone = (id, label) => until(async () => { const x = (await state('s')).inbox.find((y) => y.id === id); return x && ['answered', 'failed', 'declined'].includes(x.state) ? x : null; }, label, { tries: 150 });
  const noneLeft = () => fake.runs().every((x) => { try { process.kill(x.pid, 0); return false; } catch { return x.child === null || (() => { try { process.kill(x.child, 0); return false; } catch { return true; } })(); } });

  scen(50, 'Request to the agent: T asks, S approves a read-only Codex task in a project, the full answer reaches T\'s waiting session');
  {
    const r = await askAgent('What is in the project folder?');
    const card = (await api('s', 'GET', `inbox/${r.id}`)).json.card;
    check(card.kind === 'ask-agent' && card.liveView === null && card.from.login === login('t'), 'the card: an agent request, no live view, the login', card);
    const ok = await allowCodex(r.id);
    check(ok.status === 200, 'S approves', ok.json);
    const t = await sDone(r.id, 'S: answered');
    check(t?.state === 'answered' && t.answer?.text === 'The directory contains one file: `README.md`.', 'S has the full answer', t?.answer);
    const o = await tSees(r.out, (x) => x.state === 'answered' && x.delivery && x.delivery !== 'pending', 'T: Answer');
    check(o?.answer?.text === 'The directory contains one file: `README.md`.', 'T reads the full answer', o?.answer);
    check(o?.delivery === 'delivered-to-agent', 'typed into T\'s waiting session', o?.delivery);
    const sends = (await state('t')).sends.filter((x) => x.caller === 'peer-answer');
    check(sends.length === 1 && sends[0].text.includes('README.md'), 'one peer-answer prompt', sends.length);
    const run = fake.runs()[0];
    check(run && run.argv.includes('read-only') && run.cwd === realpathSync(proj) && run.stdin.includes('What is in the project folder?'), 'read-only, in the project, the request on stdin', run?.argv);
    check(noneLeft(), 'no process of the stand-in left');
  }

  scen(51, 'Request to the agent: S declines with a reason; T reads Declined with it; nothing runs');
  {
    const before = fake.runs().length;
    const r = await askAgent('Please run the tests.');
    const d = await api('s', 'POST', `inbox/${r.id}/decline`, { reason: 'Not on my plan today' });
    check(d.status === 200, 'S declines', d.json);
    const o = await tSees(r.out, (x) => x.state === 'declined', 'T: Declined');
    check(o?.declineText === 'Not on my plan today', 'T reads the reason', o?.declineText);
    check(fake.runs().length === before, 'nothing ran');
  }

  scen(52, 'Request to the agent: S stops the Codex task; the process and its grandchild are gone, interrupted:true, T reads Declined "Stopped by S"');
  {
    writeFileSync(join(fake.dir, 'mode'), 'sleep');
    const r = await askAgent('Run the long job.');
    check((await allowCodex(r.id)).status === 200, 'S approves');
    await until(async () => (await state('s')).inbox.find((x) => x.id === r.id)?.state === 'working' && fake.runs().find((x) => x.stdin.includes('long job') && x.child), 'working with a grandchild', { tries: 100 });
    const st = await api('s', 'POST', `inbox/${r.id}/stop`, {});
    check(st.status === 200 && st.json.interrupted === true, 'stop confirmed', st.json);
    check(noneLeft(), 'no process left (also the grandchild in its own session)');
    const card = (await api('s', 'GET', `inbox/${r.id}`)).json.card;
    check(card.stop === 'confirmed' && card.reason === 'stopped', 'the card says stopped, confirmed', [card.stop, card.reason]);
    const o = await tSees(r.out, (x) => x.state === 'declined', 'T: Declined');
    check(o?.declineText === 'Stopped by S', 'T reads who stopped it', o?.declineText);
    writeFileSync(join(fake.dir, 'mode'), 'replay');
  }

  scen(53, 'No executor: a Mac without Codex refuses a Codex task (no-codex), a Codex session is refused (codex-session); the card stays open');
  {
    const r = await askAgent('Anyone there?');
    const k = await pickCodex(r.id);
    await L('s', 'codex', { bin: null });
    const a = (await api('s', 'GET', `inbox/${r.id}/agents`)).json;
    check(a.codex.installed === false && a.codex.projects.length === 0, 'no Codex task offered', a.codex);
    const res = await api('s', 'POST', `inbox/${r.id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: k.p.id } });
    check(res.status === 409 && res.json?.error === 'no-codex', 'no-codex', res.json);
    await L('s', 'session', { sid: 'ffffffff-6666-4666-8666-666666666666', name: 'codex-one', agent: 'codex' });
    const hash = (await api('s', 'GET', `inbox/${r.id}`)).json.card.contentHash;
    const res2 = await api('s', 'POST', `inbox/${r.id}/allow`, { contentHash: hash, executor: { kind: 'claude-session', sid: 'ffffffff-6666-4666-8666-666666666666' } });
    check(res2.status === 409 && res2.json?.error === 'codex-session', 'codex-session', res2.json);
    check((await inTaskBy('s', r.out)).state === 'received', 'the card stays open');
    await L('s', 'remove-session', { sid: 'ffffffff-6666-4666-8666-666666666666' });
    await codexOn();
  }

  scen(54, 'Request to the agent: an approval from outside the app is 403 app-only; nothing runs');
  {
    const r = await askAgent('Outside?');
    const k = await pickCodex(r.id);
    const before = fake.runs().length;
    await L('s', 'who', OTHER);
    const res = await api('s', 'POST', `inbox/${r.id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: k.p.id } });
    await L('s', 'who', APP);
    check(res.status === 403 && res.json?.error === 'app-only', '403 app-only', res.json);
    check((await inTaskBy('s', r.out)).state === 'received' && fake.runs().length === before, 'nothing changed, nothing ran');
  }

  scen(55, 'A request that tries to name a folder or a session is refused (invalid field); a path instead of a project id is bad-project');
  {
    const before = (await state('s')).inbox.length;
    for (const meta of [{ cwd: '/etc' }, { sid: SID_B }, { sandbox: 'danger-full-access' }, { project: proj }]) {
      const res = (await L('t', 'raw-send', { to: addr('s'), kind: 'ask-agent', quote: 'go', meta })).json.result;
      check(res?.status === 400, `${Object.keys(meta)[0]} → 400`, res);
    }
    check((await state('s')).inbox.length === before, 'nothing created at S');
    const r = await askAgent('Path?');
    const k = await pickCodex(r.id);
    const res = await api('s', 'POST', `inbox/${r.id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: '/etc' } });
    check(res.status === 409 && res.json?.error === 'bad-project', 'a path → bad-project', res.json);
  }

  scen(56, 'An answer with control sequences, bidi and a token is cleaned and masked before it leaves S and before it reaches T\'s terminal');
  {
    copyFileSync(join(here, 'codex', 'control.jsonl'), join(fake.dir, 'pattern.jsonl'));
    const r = await askAgent('Show me something colourful.');
    check((await allowCodex(r.id)).status === 200, 'S approves');
    await sDone(r.id, 'S: answered');
    const o = await tSees(r.out, (x) => x.state === 'answered' && x.delivery !== 'pending', 'T: Answer');
    const text = o?.answer?.text ?? '';
    check(!/[\u001b\u202e\u200b]/.test(text) && text.includes('\ufffd'), 'no ESC, bidi or zero width', text);
    check(text.includes('[redacted:') && !text.includes('A1b2C3d4E5f6G7h8'), 'the token is masked', text);
    const typed = (await state('t')).sends.filter((x) => x.caller === 'peer-answer').pop();
    check(typed && !/[\u001b\u202e]/.test(typed.text), 'nothing raw typed into T\'s session');
    copyFileSync(join(here, 'codex', 'sample.jsonl'), join(fake.dir, 'pattern.jsonl'));
  }

  scen(57, 'Disk error: an approval that cannot be written is 503 not-saved and runs nothing; after a restart S has exactly what was shown as saved');
  {
    const r = await askAgent('Saved?');
    const k = await pickCodex(r.id);
    const p = join(tmp, 's', 'multiplayer', 'inbox.json'), kept = `${p}.kept`;
    renameSync(p, kept); mkdirSync(join(p, 'held'), { recursive: true });
    const before = fake.runs().length;
    const res = await api('s', 'POST', `inbox/${r.id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: k.p.id } });
    check(res.status === 503 && res.json?.error === 'not-saved', '503 not-saved', res.json);
    check(fake.runs().length === before, 'nothing ran');
    rmSync(p, { recursive: true, force: true }); renameSync(kept, p);
    await restartNode('s');
    await codexOn();
    check((await inTaskBy('s', r.out))?.state === 'received', 'after a restart: received (what was shown)');
    const ok = await allowCodex(r.id);
    check(ok.status === 200, 'the retry approves', ok.json);
    const t = await sDone(r.id, 'S: answered');
    await restartNode('s');
    check((await inTaskBy('s', r.out))?.answer?.text === t?.answer?.text && t?.state === 'answered', 'after a restart: the answer that was shown as saved');
    check(noneLeft(), 'no process of the stand-in left');
  }

  scen(58, 'Lowering: S turns requests from people off while a Codex task works; the task stops (confirmed), T reads "Stopped by S"; a waiting request cannot be approved (not-accepting)');
  {
    await codexOn();
    writeFileSync(join(fake.dir, 'mode'), 'sleep');
    const r = await askAgent('Run the nightly job.');
    const w = await askAgent('Waits for the card.');
    check((await allowCodex(r.id)).status === 200, 'S approves');
    await until(async () => (await state('s')).inbox.find((x) => x.id === r.id)?.state === 'working' && fake.runs().find((x) => x.stdin.includes('nightly job') && x.child), 'working with a grandchild', { tries: 100 });
    const off = await api('s', 'POST', 'settings', { acceptRequests: false });
    check(off.status === 200 && off.json?.settings?.acceptRequests === false, 'S turns requests from people off', off.json);
    const card = await until(async () => { const c = (await api('s', 'GET', `inbox/${r.id}`)).json?.card; return c && c.stop === 'confirmed' ? c : null; }, 'S: the stop is confirmed', { tries: 100 });
    check(card?.state === 'declined' && card?.reason === 'stopped', 'the card says stopped', [card?.state, card?.reason]);
    check(noneLeft(), 'no process left (also the grandchild in its own session)');
    const k = await pickCodex(w.id);
    const before = fake.runs().length;
    const late = k ? await api('s', 'POST', `inbox/${w.id}/allow`, { contentHash: k.m.contentHash, executor: { kind: 'codex-task', project: k.p.id } }) : { status: 0, json: null };
    check(late.status === 409 && late.json?.error === 'not-accepting', 'a waiting request: 409 not-accepting', late.json);
    check(fake.runs().length === before && (await inTaskBy('s', w.out))?.state === 'received', 'nothing ran, the request still waits');
    const o = await tSees(r.out, (x) => x.state === 'declined', 'T: Declined');
    check(o?.declineText === 'Stopped by S', 'T reads who stopped it', o?.declineText);
    check((await api('s', 'POST', 'settings', { acceptRequests: true })).status === 200, 'S turns requests on again');
    writeFileSync(join(fake.dir, 'mode'), 'replay');
  }
}

let crashed = null;
try { await main(); await liveScenarios(); await ownScenarios(); await keyScenarios(); await sealScenarios(); await peopleScenarios(); } catch (e) { crashed = e; console.log(`CRASH in scenario ${cur}: ${e?.stack ?? e}`); }
finally {
  for (const name of [...procs.keys()]) await stop(name);
  for (const s of Object.values(SERVE)) if (s && typeof s.close === 'function') await s.close();
  rmSync(tmp, { recursive: true, force: true });
}
console.log('\n── Multiplayer two-instance trial ──');
let fails = 0;
for (const [id, r] of R) {
  fails += r.fail;
  console.log(`${String(id).padStart(2)}  ${r.fail ? 'FAIL' : 'PASS'}  ${r.pass}/${r.pass + r.fail}  ${r.title}${r.fail ? `  (${r.fails.join('; ')})` : ''}`);
}
const ok = !crashed && fails === 0 && R.size === 69;
console.log(ok ? 'PASS' : 'FAIL');
process.exit(ok ? 0 : 1);
