/** Glauka na telefonie (W11, II-6 „brief i rozmowa”): nowe rodzaje koperty na PRAWDZIWEJ furtce, prawdziwym serwerze
 *  tablicy i prawdziwym planerze Glauki (`Commander`) z atrapą binarki `claude` (nagrane odpowiedzi, licznik wywołań)
 *  i atrapą dostarczenia (zapisuje, co i do kogo wyszłoby do terminala). Mac = trasy `/api/glauka/draft/*` tego samego
 *  serwera. Dane zmyślone i neutralne; atrapy sekretów składane w czasie testu. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "../core/commander";
import { startDockServer, type DockAgent } from "../core/dock-server";
import { PeerGuard } from "../core/peer-guard";
import { draftSig } from "../core/glauka-draft";
import type { RemoteCoreApi } from "../dock-core";
import type { InputStatus } from "../input-service";
import { installRemoteApi } from "./api";
import { RemoteAuthority } from "./authority";
import { RemoteGate } from "./gate";
import { phoneGlauka } from "../core/glauka-phone-core";
import { envelope, enrollProof, freePort, makeDeviceKeys, makeState, TEST_PASSWORD } from "./testing/fixtures";

interface Res { status: number; json: any }
function http(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => { let json: any = null; try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* tekst */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
const err = (r: Res) => [r.status, r.json?.error];

const DECK = "c:11112222-3333-4444-8555-666677778888";
const DOCS = "c:99998888-7777-4666-8555-444433332222";
const P1 = "Export the charts on slide 7 as PNG at 2x and put them in the deck folder.";
const P2 = "Export the charts on slide 7 as PNG at 2x, then check every label is readable.";
const P3 = "Export only the bar chart on slide 7 as SVG.";
/** Atrapa sekretu składana w czasie testu (nie leży w pliku jako całość). */
const FAKE_KEY = ["sk", "ant", "api03", "Q".repeat(12) + "w".repeat(12)].join("-");

function row(id: string, name: string, group: string): DockAgent {
  return { id, sessionId: id.slice(2), name, glyphSvg: "", group, kind: "interactive", detail: { kind: group === "done" ? "done" : "idle", text: group === "done" ? "Wrote the guide" : "Waiting" },
    meta: "", certainty: null, ageMs: 1000, elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: Date.now() - 60_000, canPrompt: true, provider: "claude" } as unknown as DockAgent;
}

interface Rig {
  dir: string; rows: DockAgent[]; delivered: { agentId: string; sid: string; prompt: string }[];
  /** Odpowiedź atrapy modelu: prompt dla Decka (null = bez szkicu), opóźnienie, tekst briefu. */
  mode(m: { prompt?: string | null; ms?: number; briefMs?: number; brief?: string; say?: string; points?: string[] }): void;
  calls(): { brief: number; plan: number };
  failDeliver: { on: boolean };
  card: { goal: string; at: number };
  env(kind: string, body?: unknown): Promise<Res>;
  raw(over: Record<string, unknown>, kind: string, body: unknown, headers?: Record<string, string>): Promise<Res>;
  login(): Promise<(kind: string, body?: unknown) => Promise<Res>>;
  mac(path: string, body?: unknown): Promise<Res>;
  gatePort: number; origin: string;
}

async function rig(t: TestContext): Promise<Rig> {
  const dir = mkdtempSync(join(tmpdir(), "mo-tel-glauka-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const js = join(dir, "fake-claude.js");
  writeFileSync(js, [
    'const fs = require("node:fs"), path = require("node:path");',
    `const dir = ${JSON.stringify(dir)};`,
    'let input = ""; process.stdin.on("data", (d) => { input += d; });',
    'process.stdin.on("end", () => {',
    '  const m = JSON.parse(fs.readFileSync(path.join(dir, "mode.json"), "utf8"));',
    '  const i = JSON.parse(input);',
    '  const brief = typeof i.agents === "string" && i.agents.startsWith("<<<DATA-");',
    '  fs.appendFileSync(path.join(dir, "calls.log"), (brief ? "brief" : "plan") + "\\n");',
    // Brief z `briefMs`: atrapa trzyma wnuka (sleep) i zapisuje oba pidy — przerwanie ma zakończyć całe drzewo.
    '  let k = null; if (brief && m.briefMs) { k = require("node:child_process").spawn("sleep", ["30"], { stdio: "ignore" });',
    '    fs.appendFileSync(path.join(dir, "pids.log"), process.pid + "\\n" + k.pid + "\\n"); }',
    '  const out = brief ? { text: m.brief || "Docs finished the guide. Deck is free for a new task." }',
    `    : { say: m.say || (m.prompt ? "Here is a draft for Deck." : "Deck is idle and Docs finished the guide."), intent: m.prompt ? "command" : "now", lang: "en", points: m.points || [],`,
    `        suggestions: m.prompt ? [{ kind: "send", delivery: 0 }] : [], deliveries: m.prompt ? [{ agentId: ${JSON.stringify(DECK)}, prompt: m.prompt }] : [] };`,
    '  setTimeout(() => { if (k) k.kill("SIGKILL"); process.stdout.write(JSON.stringify({ structured_output: out }), () => process.exit(0)); }, brief && m.briefMs ? m.briefMs : m.ms || 0);',
    '});',
  ].join("\n"));
  const bin = join(dir, "claude");
  writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(bin, 0o755);
  const mode = (m: { prompt?: string | null; ms?: number; briefMs?: number; brief?: string; say?: string; points?: string[] }) => writeFileSync(join(dir, "mode.json"), JSON.stringify(m));
  mode({ prompt: null });
  const rows = [row(DECK, "Deck", "idle"), row(DOCS, "Docs", "done")];
  const delivered: Rig["delivered"] = [];
  const failDeliver = { on: false };
  const commander = new Commander({
    bin, listAgents: () => rows.map((r) => ({ ...r })), galleryHome: dir, promptSources: { claudeDir: join(dir, "claude-home"), codexDir: join(dir, "codex-home") },
    deliver: async (agentId, sid, prompt) => { if (failDeliver.on) return { ok: false, message: "no" }; delivered.push({ agentId, sid, prompt }); return { ok: true, message: "ok" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir: join(dir, "journal") },
  });
  t.after(() => commander.close());
  const hooks = { listAgents: () => rows.map((r) => ({ ...r })), focusAgent: () => "gone" as const, master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks as never, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const local = server.local!;
  const card = { goal: "Make slide 7 readable", at: Date.now() - 5 * 60_000 };
  const core: RemoteCoreApi = {
    agents: () => local.agents(), widget: (p, b, peer) => local.widget(p, b, peer), viewerLease: (v, r) => local.viewerLease(v, r),
    inputStatus: (id): InputStatus | null => ({ ok: true, id, sid: id.slice(2), agent: "claude", phase: null, phaseSrc: null, ready: true, reason: null, target: "obsidian", rev: null, screen: "verified" }),
    send: async () => { throw new Error("prompt nie jest drogą Glauki"); },
    interrupt: async () => ({ ok: true, key: "esc" }), ownerIdleMs: () => null, onSessionChange: () => () => undefined,
    glauka: () => phoneGlauka(commander, { decorate: (r) => local.decorate!(r), card: async (id) => ({ status: 200, body: { ok: true, card: { id: "w_00000001", state: "fresh", behind: 0, resumesAt: null, limit: null,
      card: { topic: id === DECK ? "Slide 7 charts" : "Install guide", goal: card.goal, done: ["Fixed the axis labels"], now: "Waiting", wants: "", at: card.at } } } }) }),
  };
  const gatePort = await freePort();
  const origin = `http://localhost:${gatePort}`;
  const authority = new RemoteAuthority();
  const gate = new RemoteGate({ authority, port: gatePort, failDelayMs: 0 });
  const api = installRemoteApi({ gate, authority, core: () => core, feedTickMs: 20 });
  t.after(async () => { api.close(); await gate.close(); });
  const mac = await makeDeviceKeys();
  authority.hello(Buffer.alloc(32, 9));
  authority.setState(makeState({ origin, macEcdh: mac.ecdhPub }));
  await gate.settled();
  const enroll = async (name: string) => {
    const keys = await makeDeviceKeys();
    const hello = await http(gatePort, "GET", "/r/api/hello");
    const login = await http(gatePort, "POST", "/r/api/login/password", { Origin: origin, "Content-Type": "application/json" },
      JSON.stringify({ nonce: hello.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, hello.json.nonce), device: { name, kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }));
    assert.equal(login.status, 200);
    let seq = 0;
    const dev = login.json.device.id as string, sess = login.json.session.token as string;
    const raw = async (over: Record<string, unknown>, kind: string, body: unknown, headers: Record<string, string> = {}) => http(gatePort, "POST", "/r/api/call",
      { Origin: origin, "Content-Type": "application/json", ...headers }, JSON.stringify(await envelope(keys, { dev, sess, seq: ++seq, ts: Date.now(), kind, body, ...over })));
    return { raw, env: (kind: string, body: unknown = {}) => raw({}, kind, body) };
  };
  const first = await enroll("Test Phone");
  return {
    dir, rows, delivered, mode, failDeliver, card, gatePort, origin,
    calls: () => { const l = existsSync(join(dir, "calls.log")) ? readFileSync(join(dir, "calls.log"), "utf8").trim().split("\n").filter(Boolean) : []; return { brief: l.filter((x) => x === "brief").length, plan: l.filter((x) => x === "plan").length }; },
    env: first.env, raw: first.raw,
    login: async () => (await enroll("Second Phone")).env,
    mac: async (path, body = {}) => { const r = await fetch(`http://127.0.0.1:${server.port}${path}`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) }); return { status: r.status, json: await r.json() }; },
  };
}

const KINDS: [string, unknown][] = [["brief.get", {}], ["glauka.ask", { text: "What is Deck doing?" }], ["glauka.draft", {}],
  ["glauka.send", { draftId: "d_000000000000", rev: 1, sig: "0".repeat(32) }], ["glauka.discard", { draftId: "d_000000000000", rev: 1, sig: "0".repeat(32) }]];

test("furtka: nowe rodzaje tylko dla zalogowanego telefonu — obcy klient dostaje 403/401 bez treści, model i dostarczenie nietknięte", async (t) => {
  const r = await rig(t);
  for (const [kind, body] of KINDS) {
    assert.deepEqual(err(await r.raw({}, kind, body, { Origin: "http://evil.example" })), [403, "bad-origin"], kind);
    assert.deepEqual(err(await r.raw({}, kind, body, { Host: "evil.example" })), [403, "wrong-host"], kind);
    const forged = await r.raw({ sess: "not-a-session" }, kind, body);
    assert.deepEqual([forged.status, forged.json?.body], [401, undefined], `${kind}: bez sesji`);
    const stranger = await r.raw({ dev: "dev_00000000000000ff" }, kind, body);
    assert.deepEqual([stranger.status, stranger.json?.error, stranger.json?.body], [401, "unknown-device", undefined], `${kind}: obce urządzenie`);
  }
  assert.deepEqual(r.calls(), { brief: 0, plan: 0 }, "żaden obcy klient nie obudził modelu");
  assert.deepEqual(r.delivered, []);
});

test("limity na urządzenie: brief 6, rozmowa 10 i jedna naraz, szkic 60, Send + Discard 20 na minutę → 429; drugi telefon ma własne okno", async (t) => {
  const r = await rig(t);
  for (let i = 0; i < 6; i++) assert.equal((await r.env("brief.get", {})).status, 200, `brief ${i + 1}`);
  const b7 = await r.env("brief.get", {});
  assert.deepEqual(err(b7), [429, "rate-limited"]);
  assert.ok(b7.json.retryAfterMs > 0);
  for (let i = 0; i < 10; i++) assert.deepEqual(err(await r.env("glauka.ask", { text: "" })), [400, "bad-text"]);
  assert.deepEqual(err(await r.env("glauka.ask", { text: "What is Deck doing?" })), [429, "rate-limited"]);
  for (let i = 0; i < 60; i++) assert.equal((await r.env("glauka.draft", {})).status, 200);
  assert.deepEqual(err(await r.env("glauka.draft", {})), [429, "rate-limited"]);
  for (let i = 0; i < 20; i++) assert.deepEqual(err(await r.env(i % 2 ? "glauka.send" : "glauka.discard", {})), [400, "bad-request"]);
  assert.deepEqual(err(await r.env("glauka.send", KINDS[3][1])), [429, "rate-limited"]);
  assert.deepEqual(err(await r.env("glauka.discard", KINDS[4][1])), [429, "rate-limited"]);
  const second = await r.login();
  assert.equal((await second("glauka.draft", {})).status, 200, "okno drugiego urządzenia osobne");
  // Jedno pytanie naraz z jednego telefonu: drugie w trakcie pierwszego = 429 busy, bez drugiego wywołania modelu.
  r.mode({ prompt: null, ms: 400 });
  const a = second("glauka.ask", { text: "What is Deck doing?" });
  await sleep(100);
  assert.deepEqual(err(await second("glauka.ask", { text: "And Docs?" })), [429, "busy"]);
  assert.equal((await a).status, 200);
  assert.equal(r.calls().plan, 1);
});

test("rozmowa → szkic → Send: dokładnie pokazana treść do pokazanego agenta; inna wersja = 409 i świeży szkic; Mac i telefon widzą ten sam stan", async (t) => {
  const r = await rig(t);
  r.mode({ prompt: P1 });
  const a1 = await r.env("glauka.ask", { text: "Tell Deck to export the slide 7 charts", conversationId: "c_0123456789ab" });
  assert.equal(a1.status, 200);
  assert.equal(a1.json.body.reply.say, "Here is a draft for Deck.");
  const d1 = a1.json.body.draft;
  assert.equal(d1.prompt, P1, "cała treść szkicu");
  assert.deepEqual(d1.to, { agentId: DECK, name: "Deck" });
  assert.equal(d1.canSend, true);
  assert.equal(r.calls().plan, 1);
  // Mac: ten sam szkic pod wcięciem (ta sama kolejka), a stan telefonu niesie jego odcisk.
  const m1 = (await r.mac("/api/glauka/draft/get")).json.draft;
  assert.deepEqual([m1.id, m1.rev, m1.prompt], [d1.id, 1, P1]);
  const st = (await r.env("state.get", {})).json.body.state;
  assert.deepEqual(st.glauka, { talk: true, draft: { id: d1.id, rev: 1, sig: d1.sig } });
  // Nowa wersja z rozmowy („do it with a check”): telefon trzyma pokazaną v1 → Send = 409 i wersja v2 na karcie, nic nie wyszło.
  r.mode({ prompt: P2 });
  await r.env("glauka.ask", { text: "do it, and check the labels", conversationId: "c_0123456789ab" });
  const stale = await r.env("glauka.send", { draftId: d1.id, rev: 1, sig: d1.sig });
  assert.deepEqual(err(stale), [409, "draft-changed"]);
  assert.deepEqual([stale.json.draft.rev, stale.json.draft.prompt], [2, P2]);
  // Undo na Macu i nowa wersja: znów v2, ale inna treść — ten sam numer wersji z odciskiem v2 sprzed Undo też = 409.
  const d2 = stale.json.draft;
  assert.equal((await r.mac("/api/glauka/draft/undo", { draftId: d1.id })).status, 200);
  r.mode({ prompt: P3 });
  await r.env("glauka.ask", { text: "only the bar chart, as SVG", conversationId: "c_0123456789ab" });
  const swapped = await r.env("glauka.send", { draftId: d2.id, rev: 2, sig: d2.sig });
  assert.deepEqual(err(swapped), [409, "draft-changed"]);
  assert.equal(swapped.json.draft.prompt, P3);
  // Ten sam odcisk sprawdza szkic przy wysyłce (wyścig między sprawdzeniem furtki a wysyłką): trasa szkicu odmawia też sama.
  assert.deepEqual(err(await r.mac("/api/glauka/draft/send", { draftId: d2.id, rev: 2, sig: d2.sig })), [409, "rev"]);
  assert.deepEqual(r.delivered, [], "żadna niepokazana wersja nie wyszła");
  // Send pokazanej v2 z treścią P3: dokładnie ta treść do Decka, w jego sesji.
  const d3 = swapped.json.draft;
  assert.equal(d3.sig, draftSig({ id: d3.id, rev: 2, agentId: DECK, prompt: P3 }));
  const sent = await r.env("glauka.send", { draftId: d3.id, rev: d3.rev, sig: d3.sig });
  assert.equal(sent.status, 200);
  assert.deepEqual([sent.json.body.outcome, sent.json.body.text, sent.json.body.draft], ["sent", "Sent to Deck.", null]);
  assert.deepEqual(r.delivered, [{ agentId: DECK, sid: DECK.slice(2), prompt: P3 }]);
  // Mac: szkic wysłany z telefonu zniknął spod wcięcia; Send ze starej karty na Macu = odmowa, nic nie wychodzi drugi raz.
  assert.equal((await r.mac("/api/glauka/draft/get")).json.draft, null);
  assert.deepEqual(err(await r.mac("/api/glauka/draft/send", { draftId: d3.id, rev: 2 })), [410, "gone"]);
  assert.equal((await r.env("state.get", {})).json.body.state.glauka.draft, null);
  // Odwrotnie: szkic wysłany na Macu znika z telefonu, a Send z telefonu na nim = 410.
  r.mode({ prompt: P1 });
  const d4 = (await r.env("glauka.ask", { text: "Tell Deck to export the slide 7 charts again" })).json.body.draft;
  assert.equal((await r.mac("/api/glauka/draft/send", { draftId: d4.id, rev: d4.rev })).json.outcome, "sent");
  assert.equal((await r.env("glauka.draft", {})).json.body.draft, null);
  assert.deepEqual(err(await r.env("glauka.send", { draftId: d4.id, rev: d4.rev, sig: d4.sig })), [410, "draft-gone"]);
  assert.equal(r.delivered.length, 2);
  // Discard z telefonu: ta sama kolejka (szkic znika na Macu).
  const d5 = (await r.env("glauka.ask", { text: "Tell Deck to export the slide 7 charts once more" })).json.body.draft;
  assert.equal((await r.env("glauka.discard", { draftId: d5.id, rev: d5.rev, sig: d5.sig })).json.body.draft, null);
  assert.equal((await r.mac("/api/glauka/draft/get")).json.draft, null);
  assert.equal(r.delivered.length, 2);
});

test("dwa Send naraz (telefon i Mac) = jedna wysyłka; błąd dostarczenia = szkic zostaje i można ponowić; szkic z sekretem nie wychodzi z telefonu", async (t) => {
  const r = await rig(t);
  r.mode({ prompt: P1 });
  const d = (await r.env("glauka.ask", { text: "Tell Deck to export the slide 7 charts" })).json.body.draft;
  r.failDeliver.on = true;
  const refused = await r.env("glauka.send", { draftId: d.id, rev: d.rev, sig: d.sig });
  assert.deepEqual([refused.status, refused.json.body.outcome, refused.json.body.draft?.id], [200, "refused", d.id], "odmowa zostawia szkic");
  r.failDeliver.on = false;
  const both = await Promise.all([r.env("glauka.send", { draftId: d.id, rev: d.rev, sig: d.sig }), r.mac("/api/glauka/draft/send", { draftId: d.id, rev: d.rev })]);
  assert.equal(r.delivered.length, 1, `jedna wysyłka: ${JSON.stringify(both.map((x) => [x.status, x.json?.error ?? x.json?.outcome ?? x.json?.body?.outcome]))}`);
  assert.deepEqual(r.delivered[0], { agentId: DECK, sid: DECK.slice(2), prompt: P1 });
  // Sekret w prompcie: telefon pokazuje treść po masce i nie może wysłać (Send zostaje na Macu).
  r.mode({ prompt: `Use the key ${FAKE_KEY} to call the export API for slide 7.` });
  const s = (await r.env("glauka.ask", { text: "Tell Deck to call the export API" })).json.body.draft;
  assert.equal(s.masked, true);
  assert.equal(s.canSend, false);
  assert.ok(!s.prompt.includes(FAKE_KEY) && s.prompt.includes("[redacted"), s.prompt);
  assert.deepEqual(err(await r.env("glauka.send", { draftId: s.id, rev: s.rev, sig: s.sig })), [409, "masked"]);
  assert.equal(r.delivered.length, 1);
});

test("prośba o plik albo start agenta z telefonu: jedno zdanie, że to robi się na Macu — bez modelu, bez odczytu i bez karty zgody", async (t) => {
  const r = await rig(t);
  writeFileSync(join(r.dir, "plan.md"), "secret plan");
  const f = await r.env("glauka.ask", { text: `Read ${join(r.dir, "plan.md")} and summarise it` });
  assert.equal(f.status, 200);
  assert.deepEqual([f.json.body.reply.macOnly, f.json.body.reply.say], ["read", "I read files only when you ask on your Mac. Ask me there."]);
  const s = await r.env("glauka.ask", { text: "Start a new agent in the storefront project" });
  assert.deepEqual([s.json.body.reply.macOnly, s.json.body.reply.say], ["start", "Starting a new agent happens on your Mac."]);
  assert.deepEqual(r.calls(), { brief: 0, plan: 0 }, "ani jednego wywołania modelu");
  assert.equal((await r.mac("/api/glauka/draft/get")).json.draft, null);
  // Odpowiedź modelu wraca na telefon po masce.
  r.mode({ prompt: null, say: `Deck printed ${FAKE_KEY} in its log.`, points: [`10:31 key ${FAKE_KEY}`] });
  const said = (await r.env("glauka.ask", { text: "What did Deck print?" })).json.body.reply;
  assert.ok(!JSON.stringify(said).includes(FAKE_KEY), JSON.stringify(said));
  assert.match(said.points[0], /\[redacted/);
});

test("brief: drugi z pamięci bez modelu; zmiana w oknie = brief z kart; tekst modelu po masce; karta agenta z „as of” po masce", async (t) => {
  const r = await rig(t);
  r.mode({ brief: `Docs finished the guide. Deck noted ${FAKE_KEY} in a log.` });
  const b1 = (await r.env("brief.get", { since: Date.now() - 3600_000 })).json.body.brief;
  assert.equal(b1.source, "glauka");
  assert.ok(!b1.text.includes(FAKE_KEY) && b1.text.includes("[redacted"), b1.text);
  assert.equal(r.calls().brief, 1);
  const b2 = (await r.env("brief.get", { since: Date.now() - 3600_000 })).json.body.brief;
  assert.deepEqual(b2, b1, "ten sam brief z pamięci");
  assert.equal(r.calls().brief, 1, "pamięć podręczna nie woła modelu drugi raz");
  // Zmiana stanu w oknie 5 min: brief złożony z kart, bez modelu.
  r.rows[0] = { ...r.rows[0], group: "needs", detail: { kind: "waiting", text: "Which export size?" } } as unknown as DockAgent;
  const b3 = (await r.env("brief.get", {})).json.body.brief;
  assert.equal(b3.source, "cards");
  assert.match(b3.text, /Deck is waiting for you/);
  assert.equal(r.calls().brief, 1);
  // Karta Glauki w widoku agenta: pola karty po masce i chwila odczytu.
  r.card.goal = `Rotate ${FAKE_KEY} later`;
  const ag = (await r.env("agent.get", { id: DECK })).json.body.agent;
  assert.equal(ag.card.topic, "Slide 7 charts");
  assert.equal(ag.card.at, r.card.at);
  assert.ok(!ag.card.goal.includes(FAKE_KEY), ag.card.goal);
});

test("brief nie blokuje rozmowy na Macu: pytanie w trakcie briefu przechodzi, brief ustępuje (brief z kart), drzewo atrapy zakończone", async (t) => {
  const r = await rig(t);
  r.mode({ prompt: null, briefMs: 15_000 });
  const started = Date.now();
  const b = r.env("brief.get", { since: Date.now() - 3600_000 });
  // Czekamy, aż atrapa briefu naprawdę ruszy (zapisała swoje pidy i wnuka).
  const pidsFile = join(r.dir, "pids.log");
  for (let i = 0; i < 100 && !existsSync(pidsFile); i++) await sleep(50);
  assert.ok(existsSync(pidsFile), "atrapa briefu wystartowała");
  const pids = readFileSync(pidsFile, "utf8").trim().split("\n").map(Number);
  assert.equal(pids.length, 2);
  // Mac: pytanie do Glauki w trakcie briefu — bez 409.
  const q = await r.mac("/api/commander/plan", { message: "What is Deck doing?", persona: "glauka" });
  assert.equal(q.status, 200, JSON.stringify(q.json));
  assert.equal(q.json.plan.glauka.say, "Deck is idle and Docs finished the guide.");
  const brief = (await b).json.body.brief;
  assert.equal(brief.source, "cards", "brief przerwany = brief z kart, bez modelu");
  assert.ok(Date.now() - started < 10_000, "brief nie czekał na koniec wywołania modelu");
  assert.deepEqual(r.calls(), { brief: 1, plan: 1 });
  // Po przebiegu nie zostaje ani proces atrapy, ani jej wnuk.
  const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };
  for (let i = 0; i < 40 && pids.some(alive); i++) await sleep(50);
  assert.deepEqual(pids.filter(alive), [], "całe drzewo atrapy zakończone");
});

test("Send z telefonu, gdy strona nie pozwala wysłać: adresat pracuje albo zniknął → usługa sama odmawia 409 reach ze świeżym szkicem, nic nie wychodzi", async (t) => {
  const r = await rig(t);
  r.mode({ prompt: P1 });
  const d = (await r.env("glauka.ask", { text: "Tell Deck to export the slide 7 charts" })).json.body.draft;
  assert.equal(d.canSend, true);
  // Deck zaczyna pracować: odcisk szkicu (treść + adresat) się nie zmienia, więc koperta z prawidłowym odciskiem przechodzi furtkę.
  r.rows[0] = { ...r.rows[0], group: "working", detail: { kind: "working", text: "Exporting" } } as unknown as DockAgent;
  const busy = await r.env("glauka.send", { draftId: d.id, rev: d.rev, sig: d.sig });
  assert.deepEqual(err(busy), [409, "reach"]);
  assert.deepEqual([busy.json.draft.id, busy.json.draft.sig, busy.json.draft.canSend], [d.id, d.sig, false], "świeży szkic z tym samym odciskiem");
  // Deck znika z listy: szkic nadal ma adresata, ale nie ma go w wierszach — też 409 reach.
  const deck = r.rows.splice(0, 1)[0];
  assert.deepEqual(err(await r.env("glauka.send", { draftId: d.id, rev: d.rev, sig: d.sig })), [409, "reach"]);
  assert.deepEqual(r.delivered, [], "nic nie dostarczono");
  // Deck wolny i z powrotem: ten sam szkic wychodzi normalnie.
  r.rows.unshift({ ...deck, group: "idle", detail: { kind: "idle", text: "Waiting" } } as unknown as DockAgent);
  const ok = await r.env("glauka.send", { draftId: d.id, rev: d.rev, sig: d.sig });
  assert.equal(ok.json.body.outcome, "sent");
  assert.deepEqual(r.delivered, [{ agentId: DECK, sid: DECK.slice(2), prompt: P1 }]);
});
