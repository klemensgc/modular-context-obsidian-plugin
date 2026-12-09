/** Strona telefonu mówi o wysyłce tylko to, co Mac potwierdził. Prawdziwe funkcje z serwowanego app.js (pigułka,
 *  karta wiadomości, odpytywanie, transport `call`, ekran „This device”) działają w vm na prostej atrapie DOM i
 *  rozmawiają przez HTTP z prawdziwą furtką i prawdziwą kolejką usługi; rdzeń agentów to atrapa, która liczy dostawy.
 *  Sieć telefonu to wstawka w `fetch`: może zgubić odpowiedź (żądanie dotarło do Maca), wstrzymać odpytania albo
 *  nie wypuścić żądania wcale. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { webcrypto } from "node:crypto";
import vm from "node:vm";
import { getRemoteAsset } from "./index";
import { installRemoteApi } from "../remote/api";
import type { RemoteCoreApi } from "../dock-core";
import type { DockAgent } from "../core/dock-server";
import type { InputReason, InputResult, InputStatus } from "../input-service";
import { makeRig } from "../remote/testing/gate-rig";
import { MAC_ID, type DeviceKeys } from "../remote/testing/fixtures";

const APP = getRemoteAsset("/r/app.js")!.body.toString("utf8");
const GLAUKA = getRemoteAsset("/r/glauka.js")!.body.toString("utf8");
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function until(check: () => boolean, what: string, ms = 4000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (check()) return; await sleep(5); }
  assert.fail(`nie doczekano się: ${what}`);
}

/** Funkcja `function name(` z pliku strony: dopasowanie nawiasów z pominięciem napisów i komentarzy. */
function extract(name: string): string {
  const start = APP.indexOf(`function ${name}(`);
  assert.ok(start >= 0, `brak funkcji ${name}`);
  let i = APP.indexOf("{", start), depth = 0;
  for (; i < APP.length; i++) {
    const c = APP[i];
    if (c === '"' || c === "'") { const q = c; for (i++; i < APP.length && APP[i] !== q; i++) if (APP[i] === "\\") i++; continue; }
    if (c === "/" && APP[i + 1] === "/") { i = APP.indexOf("\n", i); continue; }
    if (c === "/" && APP[i + 1] === "*") { i = APP.indexOf("*/", i) + 1; continue; }
    if (c === "{") depth++;
    else if (c === "}" && --depth === 0) return APP.slice(start, i + 1);
  }
  throw new Error(`niezamknięta ${name}`);
}
const between = (a: string, b: string) => { const i = APP.indexOf(a), j = APP.indexOf(b, i); assert.ok(i >= 0 && j > i, a); return APP.slice(i, j); };

class N {
  childNodes: N[] = []; attrs: Record<string, string> = {}; className = ""; textContent = ""; id = ""; disabled = false; value = "";
  style: Record<string, string> = {}; parentNode: N | null = null; selectionStart = 0; selectionEnd = 0; [k: string]: any;
  listeners: Record<string, ((e: unknown) => void)[]> = {};
  constructor(readonly tag: string) {}
  appendChild(n: N) { n.parentNode = this; this.childNodes.push(n); return n; }
  setAttribute(k: string, v: unknown) { this.attrs[k] = String(v); }
  getAttribute(k: string) { return this.attrs[k] ?? null; }
  addEventListener(t: string, f: (e: unknown) => void) { (this.listeners[t] ??= []).push(f); }
  click() { for (const f of this.listeners.click ?? []) f.call(this, {}); }
  text(): string { return this.textContent + this.childNodes.map((c) => c.text()).join(""); }
  all(): N[] { return [this, ...this.childNodes.flatMap((c) => c.all())]; }
  find(p: (n: N) => boolean): N | undefined { return this.all().find(p); }
}

const SID = "11112222-3333-4444-8555-666677778888", SID2 = "22223333-4444-4555-8666-777788889999";
const ROW = `c:${SID}`, ROW2 = `c:${SID2}`;
function row(id: string, name: string): DockAgent {
  return { id, sessionId: id.slice(2), name, glyphSvg: "", group: "working", kind: "interactive", detail: { kind: "doing", text: "Exporting" },
    meta: "", certainty: null, ageMs: 1000, elapsedMs: 5000, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: Date.now() } as DockAgent;
}

/** `hold`: następne żądanie danego rodzaju dociera do Maca, a odpowiedź czeka na `until`; `drop` = potem błąd sieci zamiast odpowiedzi. */
interface Net { offline: boolean; loseNextPrompt: Promise<void> | null; holdPolls: Promise<void> | null; replayPrompts: boolean;
  hold: { kind: string; until: Promise<void>; drop: boolean } | null }

/** Furtka + kolejka na atrapie rdzenia i jedna strona zalogowana hasłem. */
async function setup(t: { after(fn: () => unknown): void }) {
  const clock = { get now() { return Date.now(); } };
  const r = await makeRig(t, clock);
  const queueClock = { skip: 0 };
  const ready = new Map<string, InputReason | null>();
  const delivered: { id: string; text: string }[] = [];
  const rows = [row(ROW, "Docs"), row(ROW2, "Deck")];
  const listeners = new Set<() => void>();
  const core = {
    agents: () => ({ now: Date.now(), agents: rows.map((x) => ({ ...x })) }),
    inputStatus: (id: string): InputStatus | null => {
      const reason = ready.has(id) ? ready.get(id)! : "not-idle";
      return { ok: true, id, sid: id.slice(2), agent: "claude", phase: null, phaseSrc: null, ready: reason === null, reason, target: "obsidian", rev: null, screen: "verified" };
    },
    send: async (req: { id: string; text: string }) => { delivered.push({ id: req.id, text: req.text }); return { outcome: "sent", requestId: `rq-${delivered.length}` } as InputResult; },
    viewerLease: () => undefined,
    onSessionChange: (cb: () => void) => { listeners.add(cb); return () => { listeners.delete(cb); }; },
  } as unknown as RemoteCoreApi;
  const api = installRemoteApi({ gate: r.gate, authority: r.authority, core: () => core, feedTickMs: 20, now: () => Date.now() + queueClock.skip });
  t.after(() => api.close());

  const sign = await webcrypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, false, ["sign", "verify"]) as webcrypto.CryptoKeyPair;
  const ecdh = await webcrypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]) as webcrypto.CryptoKeyPair;
  const jwk = async (k: webcrypto.CryptoKey) => { const j = await webcrypto.subtle.exportKey("jwk", k); return { kty: "EC" as const, crv: "P-256" as const, x: j.x!, y: j.y! }; };
  const keys: DeviceKeys = { signPub: await jwk(sign.publicKey), ecdhPub: await jwk(ecdh.publicKey),
    sign: async (d) => Buffer.from(await webcrypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, sign.privateKey, Buffer.from(d, "utf8"))).toString("base64url") };
  const l = await r.login(keys);
  assert.equal(l.status, 200);

  const net: Net = { offline: false, loseNextPrompt: null, holdPolls: null, replayPrompts: false, hold: null };
  const kinds: string[] = [];
  const post = (path: string, body: string, signal?: AbortSignal) => new Promise<{ status: number; body: string }>((resolve, reject) => {
    const q = request({ host: "127.0.0.1", port: r.port, method: "POST", path, agent: false,
      headers: { Host: `localhost:${r.port}`, Origin: r.origin, "Content-Type": "application/json" } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => resolve({ status: res.statusCode ?? 0, body: Buffer.concat(parts).toString("utf8") }));
    });
    q.on("error", (e) => reject(signal?.aborted ? Object.assign(new Error("aborted"), { name: "AbortError" }) : e));
    signal?.addEventListener("abort", () => q.destroy());
    q.end(body);
  });
  const fetch = async (path: string, init: { body: string; signal?: AbortSignal }) => {
    const kind = JSON.parse(init.body).kind as string;
    if (net.offline) throw new TypeError("Failed to fetch");
    kinds.push(kind);
    const lose = kind === "prompt" ? net.loseNextPrompt : null;
    if (lose) net.loseNextPrompt = null;
    // Przeglądarka powtarza żądanie zerwane przed odpowiedzią: te same bajty idą drugi raz, wraca odpowiedź drugiego.
    if (kind === "prompt" && net.replayPrompts) await post(path, init.body, init.signal);
    const res = await post(path, init.body, init.signal);
    if (lose) { await lose; throw new TypeError("Failed to fetch"); }
    const held = net.hold && net.hold.kind === kind ? net.hold : null;
    if (held) { net.hold = null; await held.until; if (held.drop) throw new TypeError("Failed to fetch"); }
    if (kind === "state.get") while (net.holdPolls) await net.holdPolls;
    if (init.signal?.aborted) throw Object.assign(new Error("aborted"), { name: "AbortError" });
    return { ok: res.status >= 200 && res.status < 300, status: res.status, text: () => Promise.resolve(res.body) };
  };

  const app = new N("main");
  const routes: string[] = [];
  const S: Record<string, any> = {
    macId: MAC_ID, device: { id: l.json.device.id, name: "Test Phone" }, token: l.json.session.token, keys: { sign: sign.privateKey, signPub: keys.signPub, ecdhPub: keys.ecdhPub },
    seq: 0, skew: 0, state: null, asks: 0, stateAsk: 0, link: "online", fails: 0, polling: false, pollAbort: null, pollTimer: null, pollGen: 0,
    detail: null, busy: false, cards: {}, shownKey: {}, changedFor: {}, sent: [], to: ROW, toMode: "prompt", hello: { mac: { id: MAC_ID, name: "Studio Mac" } },
    me: null, meLoading: false, pet: null, petAsked: 0, loginNote: "", qs: {}, done: [],
  };
  const ctx: Record<string, any> = {
    S, GL: null, window: {}, fetch, crypto: webcrypto, TextEncoder, btoa, atob, AbortController, setTimeout, clearTimeout, Date, Promise, JSON, Math, String, Array, Uint8Array,
    encodeURIComponent, location: { hash: "#/" },
    document: { createElement: (tag: string) => new N(tag), createTextNode: (s: string) => Object.assign(new N("#text"), { textContent: s }), visibilityState: "visible", activeElement: null },
    navigator: { onLine: true, clipboard: { writeText: async () => undefined } },
    icon: () => new N("svg"), dot: () => new N("i"), stale: () => false, agentsOf: () => rows, rowById: (id: string) => rows.find((x) => x.id === id) ?? null,
    openSheet() {}, grow() {}, partial() {}, refresh() {}, refreshNow() {}, withdrawPeerNotices() {}, ensureCard() {}, toast() {},
    kset: () => Promise.resolve(), kget: () => Promise.resolve(undefined), go: (h: string) => { routes.push(h); ctx.location.hash = h; },
    screen: () => app, LINK_TEXT: {}, notificationsBlock: () => new N("div"), hello: () => Promise.resolve(),
    markChanged() {}, loadDetail() {}, answerPart() {}, glauka: () => new N("i"), setAddressee() {}, arm() {}, armed: () => true,
  };
  vm.createContext(ctx);
  vm.runInContext(`var enc = new TextEncoder();\n${between("/*ERRORS*/", "/*END-ERRORS*/")}\n${between("/*REASONS*/", "/*END-REASONS*/")}\n`
    + `${between("var GENERIC_CANT", "function reasonText(")}\n${between("var POLL_WAIT_MS", "/* ── Stan strony")}\nvar composeEl = null;`, ctx);
  for (const f of ["el", "add", "button", "tap", "live", "online", "now", "hhmm", "RemoteError", "reasonText", "errorText", "b64u", "sha256b64", "sign", "postJson",
    "readJson", "call", "signedOut", "startPolling", "stopPolling", "pollOnce", "pollNow", "setLink", "busyGuard", "settle", "bubbles", "ordinal", "copyButton",
    "addressee", "modeFor", "limits", "composeInput", "pillBlock", "submitCompose", "sendPrompt", "uuid", "renderMe", "cardKey", "sendAnswer"]) vm.runInContext(extract(f), ctx);
  t.after(() => { vm.runInContext("stopPolling()", ctx); });
  vm.runInContext(GLAUKA, ctx);
  ctx.GL = ctx.window.moGlauka({ S, call: ctx.call, el: ctx.el, add: ctx.add, button: ctx.button, glauka: ctx.glauka, icon: ctx.icon, toast: ctx.toast,
    errorText: ctx.errorText, errors: vm.runInContext("ERRORS", ctx), refreshNow() {}, online: ctx.online, hhmm: ctx.hhmm, grow() {}, kget: ctx.kget,
    kset: ctx.kset, setAddressee() {}, pollNow: ctx.pollNow, arm() {}, armed: () => true });

  const page = {
    S, ctx, routes, app,
    /** Pigułka adresata jak na ekranie; pole tekstowe to jeden węzeł trzymany między przerysowaniami. */
    pill: () => ctx.pillBlock(null) as N,
    input: () => vm.runInContext("composeEl", ctx) as N,
    type(text: string) { page.pill(); const i = page.input(); i.value = text; i.selectionStart = i.selectionEnd = text.length; },
    tapSend() { page.pill().find((n) => n.id === "send")!.click(); },
    card: () => (ctx.bubbles(null) as N | null),
    say: () => page.card()?.text() ?? "",
  };
  return { r, api, ready, delivered, net, kinds, page, queueClock, rows, fire: () => { for (const cb of listeners) cb(); } };
}

test("Sent tylko po wyniku dostawy: stara migawka i oczekiwanie = Queued; wpis, który zniknął bez dostawy (restart usługi), = Not confirmed z Copy text", async (t) => {
  const { api, delivered, net, page } = await setup(t);
  page.ctx.pollNow();
  await until(() => !!page.S.state, "pierwsza migawka");

  let release!: () => void;
  net.holdPolls = new Promise((r) => { release = () => { net.holdPolls = null; r(); }; });
  page.type("deploy staging");
  page.tapSend();
  const m = page.S.sent[0];
  await until(() => m.state !== "sending", "odpowiedź prompt");
  assert.equal(m.state, "queued");
  assert.match(page.say(), /Queued/, "migawka sprzed przyjęcia nie zna wpisu: wiadomość czeka, nie jest wysłana");
  assert.doesNotMatch(page.say(), /Sent/);

  release();
  await until(() => page.S.stateAsk > m.ask && page.S.state.queue.some((q: { id: string }) => q.id === m.queueId), "migawka z wpisem");
  assert.match(page.say(), /Queued/);

  api.queue.clear(); // to, co robi restart usługi albo wyłączenie dostępu: kolejka w pamięci znika
  await until(() => page.S.state.queue.length === 0, "migawka bez wpisu");
  const card = page.card()!;
  assert.match(card.text(), /Not confirmed by your Mac\./);
  assert.doesNotMatch(card.text(), /Sent \d/);
  assert.ok(card.find((n) => n.tag === "button" && n.textContent === "Copy text"), "treść da się skopiować");
  assert.equal(delivered.length, 0);
  // Retry pyta o ten sam gest; po restarcie usługa go nie pamięta, więc wiadomość wraca do kolejki (nic nie poszło dwa razy).
  const rt = card.find((n) => n.getAttribute("data-retry") === "1")!;
  assert.ok(rt, "Retry dla wpisu, który zniknął");
  rt.click();
  await until(() => m.state !== "sending", "odpowiedź na ponowienie");
  assert.equal(m.state, "queued");
  assert.equal(delivered.length, 0);
});

test("Sent po jawnym wyniku: wysyłka od razu i wysyłka z kolejki zostają „Sent” także po zniknięciu wpisu z migawki", async (t) => {
  const { ready, delivered, page, queueClock, fire } = await setup(t);
  page.ctx.pollNow();
  await until(() => !!page.S.state, "pierwsza migawka");
  ready.set(ROW, null);
  page.type("run the tests");
  page.tapSend();
  await until(() => page.S.sent[0].state !== "sending", "odpowiedź prompt");
  assert.equal(page.S.sent[0].state, "sent");
  assert.match(page.say(), /Sent \d\d:\d\d/);

  ready.set(ROW, "not-idle");
  page.type("then deploy");
  page.tapSend();
  const m = page.S.sent[1];
  await until(() => m.state === "queued" && page.S.stateAsk > m.ask, "wpis w kolejce w świeżej migawce");
  ready.set(ROW, null);
  fire();
  await until(() => page.S.state.queue.some((q: { id: string; state: string }) => q.id === m.queueId && q.state === "sent"), "migawka z wynikiem sent");
  assert.equal(delivered.length, 2);
  queueClock.skip = 61_000; // wpis „sent” wychodzi z kolejki po minucie
  await until(() => !page.S.state.queue.some((q: { id: string }) => q.id === m.queueId), "migawka bez wpisu");
  assert.equal((page.say().match(/Sent \d\d:\d\d/g) ?? []).length, 2, "obie wiadomości zostają wysłane");
  assert.doesNotMatch(page.say(), /Not confirmed/);
});

test("utracona odpowiedź: karta Not confirmed z Retry; tekst wpisany później, kursor i nowy adresat przeżywają spóźniony błąd; Retry = ta sama dostawa, świadome drugie polecenie = druga", async (t) => {
  const { ready, delivered, net, kinds, page } = await setup(t);
  ready.set(ROW, null); ready.set(ROW2, null);
  let lose!: () => void;
  net.loseNextPrompt = new Promise((r) => { lose = r; });
  page.type("run the migration");
  page.tapSend();
  assert.equal(page.input().value, "", "pole czyste po wysłaniu");
  await until(() => delivered.length === 1, "żądanie dotarło do Maca");

  // Użytkownik pisze następne polecenie i przełącza adresata, zanim przyjdzie błąd pierwszego.
  page.S.to = ROW2;
  page.type("second draft");
  page.input().selectionStart = 6; page.input().selectionEnd = 6;
  lose();
  const m = page.S.sent[0];
  await until(() => m.state !== "sending", "spóźniony błąd");
  assert.equal(page.input().value, "second draft");
  assert.deepEqual([page.input().selectionStart, page.input().selectionEnd], [6, 6]);
  assert.equal(page.input().__for, ROW2);

  const card = page.card()!;
  assert.match(card.text(), /Not confirmed\. Can't reach your Mac\./);
  assert.doesNotMatch(card.text(), /Sent/);
  const retry = card.find((n) => n.getAttribute("data-retry") === "1")!;
  assert.ok(retry && !retry.disabled, "Retry w karcie tej wiadomości");
  retry.click();
  await until(() => m.state !== "sending", "odpowiedź na ponowienie");
  assert.equal(m.state, "sent");
  assert.equal(delivered.length, 1, "dwie próby tego samego gestu = jedna dostawa");
  assert.equal(kinds.filter((k) => k === "prompt").length, 2);
  assert.equal(page.input().value, "second draft", "ponowienie nie rusza pola");

  page.S.to = ROW;
  page.type("run the migration");
  page.tapSend();
  await until(() => page.S.sent.length === 2 && page.S.sent[1].state !== "sending", "drugie polecenie");
  assert.deepEqual(delivered.map((d) => d.text), ["run the migration", "run the migration"], "świadomie napisane drugie polecenie przechodzi");
});

test("Sign out: z łącznością Mac wylogowuje; bez łączności telefon zapomina żeton i mówi wprost, że Mac nie potwierdził", async (t) => {
  const { r, net, page } = await setup(t);
  page.ctx.renderMe(true);
  net.offline = true;
  page.app.find((n) => n.id === "signout")!.click();
  await until(() => page.routes.includes("#/login"), "ekran logowania");
  assert.equal(page.S.token, null, "żeton tego telefonu skasowany");
  assert.ok(!r.authority.pendingOps.some((o) => o.op === "device.signout"), "Mac niczego nie dostał");
  assert.match(page.S.loginNote, /Your Mac didn't confirm it and may still send notifications here\./);
  assert.match(page.S.loginNote, /Sign in and sign out again, or remove this phone in Settings › Plugins › Phone on your Mac\./);

  const on = await setup(t);
  on.page.ctx.renderMe(true);
  on.page.app.find((n) => n.id === "signout")!.click();
  await until(() => on.page.routes.includes("#/login"), "ekran logowania");
  assert.ok(on.r.authority.pendingOps.some((o) => o.op === "device.signout" && o.id === on.page.S.device.id), "Mac wylogował telefon");
  assert.equal(on.page.S.token, null);
  assert.equal(on.page.S.loginNote, "");
});

test("przeglądarka powtórzyła zerwane żądanie (409 replay): wiadomość nie jest „Not sent”, tylko Not confirmed z Retry; Retry = ta sama dostawa", async (t) => {
  const { ready, delivered, net, page } = await setup(t);
  ready.set(ROW, null);
  net.replayPrompts = true;
  page.type("run the migration");
  page.tapSend();
  const m = page.S.sent[0];
  await until(() => m.state !== "sending", "odpowiedź");
  assert.equal(delivered.length, 1, "Mac ma polecenie");
  assert.equal(m.state, "unconfirmed");
  assert.match(page.say(), /Not confirmed\. Can't reach your Mac\./);
  assert.doesNotMatch(page.say(), /Not sent/);
  net.replayPrompts = false;
  page.card()!.find((n) => n.getAttribute("data-retry") === "1")!.click();
  await until(() => m.state !== "sending", "odpowiedź na ponowienie");
  assert.equal(m.state, "sent");
  assert.equal(delivered.length, 1);
});

test("wpis dostarczony w tle wypadł z kolejki, zanim telefon zobaczył wynik: Not confirmed z Retry; Retry = prawdziwe Sent bez drugiej dostawy", async (t) => {
  const { api, ready, delivered, page, queueClock, fire } = await setup(t);
  page.ctx.pollNow();
  await until(() => !!page.S.state, "pierwsza migawka");
  page.type("tag the release");
  page.tapSend();
  const m = page.S.sent[0];
  await until(() => m.state === "queued" && page.S.stateAsk > m.ask && page.S.state.queue.some((q: { id: string }) => q.id === m.queueId), "wpis w kolejce w świeżej migawce");

  // Telefon śpi (strona wstrzymana, odpytania stoją), usługa dostarcza, a wpis „sent” wychodzi z kolejki po minucie.
  page.ctx.stopPolling();
  ready.set(ROW, null);
  fire();
  await until(() => api.queue.items().some((q) => q.id === m.queueId && q.state === "sent"), "dostawa w tle");
  queueClock.skip = 61_000;
  page.ctx.pollNow();
  await until(() => m.state === "unconfirmed", "migawka bez wpisu");
  const card = page.card()!;
  assert.match(card.text(), /Not confirmed by your Mac\./);
  assert.doesNotMatch(card.text(), /Sent \d/);
  const rt = card.find((n) => n.getAttribute("data-retry") === "1")!;
  assert.ok(rt && !rt.disabled, "Retry przy wiadomości, której wynik zginął");
  rt.click();
  await until(() => m.state !== "sending", "odpowiedź na ponowienie");
  assert.equal(m.state, "sent");
  assert.match(page.say(), /Sent \d\d:\d\d/);
  assert.equal(delivered.length, 1, "ponowienie tego samego gestu nie dostarcza drugi raz");
});

test("odpowiedź na pytanie odrzucona (409 changed) po wpisaniu nowego tekstu: pole i kursor zostają, odpowiedź w karcie jako nieudana", async (t) => {
  const { net, page, rows } = await setup(t);
  const OLD = "rq-old-00000001";
  Object.assign(rows[0], { ask: "question", requestId: OLD, request: { type: "question", id: "rq-new-00000002" } });
  const ag = { id: ROW, question: { requestId: OLD, parts: [] } };
  const key = page.ctx.cardKey({ id: ROW, ask: "question", requestId: OLD });
  page.S.cards[ROW] = { key, agent: ag, loading: null };
  page.S.shownKey[ROW] = key;

  let release!: () => void;
  net.hold = { kind: "answer", until: new Promise((r) => { release = r; }), drop: false };
  page.type("use option B");
  page.ctx.submitCompose({ id: ROW, name: "Docs" }, page.input(), new N("button"), "answer");
  assert.equal(page.input().value, "", "pole czyste po wysłaniu");
  const m0 = page.S.sent[0];
  assert.equal(m0.mode, "answer");

  page.type("wait, one more thing");
  page.input().selectionStart = 4; page.input().selectionEnd = 4;
  release();
  await until(() => m0.state !== "sending", "odmowa odpowiedzi");
  assert.equal(m0.state, "failed");
  assert.equal(page.input().value, "wait, one more thing", "spóźniona odmowa nie nadpisuje wpisanego tekstu");
  assert.deepEqual([page.input().selectionStart, page.input().selectionEnd], [4, 4]);
  assert.ok(page.S.sent.includes(m0), "odpowiedź zostaje w karcie");
  assert.match(page.say(), /use option B/);
  assert.match(page.say(), /Not sent\. This question changed\./);
});

test("pytanie do Glauki: błąd sieci przy niepustym polu zostawia pole nietknięte, a pytanie w rozmowie jako nieudane", async (t) => {
  const { net, page } = await setup(t);
  let release!: () => void;
  net.hold = { kind: "glauka.ask", until: new Promise((r) => { release = r; }), drop: true };
  page.type("what is blocking Docs?");
  page.ctx.submitCompose({ id: "glauka", name: "Glauka", glauka: true }, page.input(), new N("button"), "prompt");
  assert.equal(page.input().value, "", "pole czyste po wysłaniu");
  page.type("and Deck?");
  page.input().selectionStart = 3; page.input().selectionEnd = 3;
  release();
  const failed = () => { const th = new N("div"); page.ctx.GL.thread(th); return th.find((n) => n.getAttribute("data-g") === "failed"); };
  await until(() => !!failed(), "pytanie oznaczone jako nieudane");
  assert.equal(page.input().value, "and Deck?");
  assert.deepEqual([page.input().selectionStart, page.input().selectionEnd], [3, 3]);
  const th = new N("div"); page.ctx.GL.thread(th);
  assert.match(th.text(), /what is blocking Docs\?/);
});
