/** WP-REMOTE fala 4A — przegląd wrogi (plan §15.2 S1–S20). Każdy punkt ma tu co najmniej jedną asercję; punkty
 *  wymagające procesu (S2, S10 łańcuch agenta, S11, S13, S14, S15, S20) idą na prawdziwym bundlu (MC_DOCKD_BUNDLE
 *  z scripts/test.mjs) w katalogu z /private/tmp i na wolnych portach od systemu. Przebieg od końca do końca
 *  (`node src/remote/testing/e2e.mjs`) sprawdza dodatkowo S2, S14, S15, S16 i S18 w przeglądarce.
 *
 *  Uwaga do S10: ten proces testowy JEST klientem z łańcuchem agenta (uruchamia go agent Claude Code albo człowiek
 *  z terminala). Gdy peer guard rozpozna agenta, trasa sync i trasy decyzyjne mają dać 403 — test sprawdza to tylko
 *  wtedy, gdy łańcuch rodziców procesu naprawdę zawiera agenta (`agentChain`), w przeciwnym razie zapisuje „skip”. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHmac, randomBytes } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { createServer as netServer } from "node:net";
import { join } from "node:path";
import { RemoteAuthority, syncMac } from "./authority";
import { agentInProc } from "../core/peer-guard";
import { ProcTable } from "../proc-table";
import { PET_PATH, PET_SHEET_MAX, RemoteGate, sniffImage } from "./gate";
import { checkEnvelope, envelopeSigningString, SeqWindow } from "./envelope";
import { makeSessionToken, issueSession } from "./session-token";
import { parseFrameLine, FRAME_LINE_MAX } from "./supervisor-frames";
import { sanitizeRemoteState } from "./state-schema";
import { pendingWords } from "./words";
import { endpointAllowed } from "./webpush";
import { pushMessage } from "./push-planner";
import { verifyAssertion, verifyRegistration } from "./webauthn";
import { SoftAuthenticator } from "./testing/authenticator";
import { REMOTE_PAGE_PATHS } from "../remote-page/index";
import { deviceRecord, envelope, enrollProof, freePort, makeDeviceKeys, makeState, MAC_ID, TEST_HASH, TEST_PASSWORD, type DeviceKeys } from "./testing/fixtures";
import type { RemoteState } from "./state-schema";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const ROOT = process.env.MC_DAEMON_ROOT;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;
const noRoot = !ROOT ? "brak MC_DAEMON_ROOT (uruchom przez npm run test)" : false;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

interface Res { status: number; headers: Record<string, string | string[] | undefined>; text: string; json: any }
function call(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string, host = `localhost:${port}`): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: host, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        const text = Buffer.concat(parts).toString("utf8");
        let json: any = null;
        try { json = JSON.parse(text); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, headers: res.headers, text, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}
const refused = (port: number) => call(port, "GET", "/r/").then(() => false, (e) => e.code === "ECONNREFUSED");

interface Rig {
  port: number; origin: string; a: RemoteAuthority; gate: RemoteGate; clock: { now: number }; state: RemoteState; logs: string[];
  set(s: RemoteState | null, bad?: boolean): Promise<void>;
  get(path: string, headers?: Record<string, string>): Promise<Res>;
  post(path: string, body: unknown, headers?: Record<string, string>): Promise<Res>;
}
async function rig(t: { after(fn: () => unknown): void }, over: Partial<Parameters<typeof makeState>[0]> = {},
  gateOver: { petSheet?: ((max: number) => Buffer | null) | null } = {}): Promise<Rig> {
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const clock = { now: 1_795_000_000_000 };
  const logs: string[] = [];
  const a = new RemoteAuthority({ now: () => clock.now });
  const gate = new RemoteGate({ authority: a, port, now: () => clock.now, failDelayMs: 0, log: (ev, f) => logs.push(`${ev} ${JSON.stringify(f ?? {})}`), ...gateOver });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  a.hello(Buffer.alloc(32, 5));
  const state = makeState({ origin, macEcdh: mac.ecdhPub, ...over });
  const r: Rig = {
    port, origin, a, gate, clock, state, logs,
    set: async (s, bad) => { a.setState(s, bad); await gate.settled(); },
    get: (path, headers) => call(port, "GET", path, headers),
    post: (path, body, headers) => call(port, "POST", path, { Origin: origin, "Content-Type": "application/json", ...headers }, typeof body === "string" ? body : JSON.stringify(body)),
  };
  await r.set(state);
  return r;
}
async function login(r: Rig, keys: DeviceKeys, password = TEST_PASSWORD): Promise<Res> {
  const h = await r.get("/r/api/hello");
  return r.post("/r/api/login/password", { nonce: h.json.nonce, password, proof: await enrollProof(keys, h.json.nonce),
    device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
}
async function session(r: Rig) {
  const keys = await makeDeviceKeys();
  const l = await login(r, keys);
  assert.equal(l.status, 200, JSON.stringify(l.json));
  let seq = 0;
  const env = async (kind: string, body: unknown = {}, over: Record<string, unknown> = {}, k: DeviceKeys = keys) =>
    r.post("/r/api/call", { ...(await envelope(k, { dev: l.json.device.id, sess: l.json.session.token, seq: ++seq, ts: r.clock.now, kind, body })), ...over });
  return { keys, dev: l.json.device.id as string, token: l.json.session.token as string, env, next: () => ++seq };
}

// ── S1 ──
test("S1: furtka nieosiągalna bez nadzorcy, przy enabled:false; tryb embedded (dock-core, wtyczka) nie importuje src/remote", { skip: noRoot }, async (t) => {
  const port = await freePort();
  const a = new RemoteAuthority();
  const gate = new RemoteGate({ authority: a, port });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  a.setState(makeState({ origin: `http://localhost:${port}`, macEcdh: mac.ecdhPub }));
  await gate.settled();
  assert.equal(gate.status, "no-supervisor");
  assert.ok(await refused(port), "stan bez hello nie otwiera furtki");
  a.hello(Buffer.alloc(32, 1));
  a.setState(makeState({ origin: `http://localhost:${port}`, macEcdh: mac.ecdhPub, enabled: false }));
  await gate.settled();
  assert.equal(gate.status, "off");
  assert.ok(await refused(port), "enabled:false = brak gniazda");
  // Embedded: dock-core.ts i wszystko z packages/plugin nie importuje remote/ (furtka żyje wyłącznie w daemon.ts).
  const importsRemote = (f: string) => /from\s+["'][^"']*\/remote(\/|["'])/.test(readFileSync(f, "utf8").replace(/import type[^;]+;/g, ""));
  assert.equal(importsRemote(join(ROOT!, "src/dock-core.ts")), false, "dock-core.ts importuje (nie-typowo) src/remote");
  const plugin = join(ROOT!, "../plugin/src");
  const walk = (d: string): string[] => readdirSync(d).flatMap((n) => { const p = join(d, n); return statSync(p).isDirectory() ? walk(p) : p.endsWith(".ts") ? [p] : []; });
  if (existsSync(plugin)) for (const f of walk(plugin)) assert.ok(!/daemon\/src\/remote|remote-page/.test(readFileSync(f, "utf8")), `wtyczka importuje furtkę: ${f}`);
  assert.match(readFileSync(join(ROOT!, "src/daemon.ts"), "utf8"), /from "\.\/remote\/remote"/, "furtka startuje tylko z daemon.ts");
});

// ── S3 ──
test("S3: pełna lista tras furtki z kodu = biała lista §8.1; /api/*, /hook/* i reszta → 404", { skip: noRoot }, async (t) => {
  const src = readFileSync(join(ROOT!, "src/remote/gate.ts"), "utf8");
  const post = [...(/const POST_ROUTES = new Set\(\[([^\]]+)\]\)/.exec(src)?.[1].matchAll(/"([^"]+)"/g) ?? [])].map((m) => m[1]).sort();
  assert.deepEqual(post, ["/r/api/call", "/r/api/login/passkey/begin", "/r/api/login/passkey/finish", "/r/api/login/password", "/r/api/login/pending"]);
  const getLiterals = [...src.matchAll(/path === "(\/[^"]*)"/g)].map((m) => m[1]);
  // Jedyna dodatkowa trasa GET: arkusz Glauki (stała ścieżka, bilet zalogowanego urządzenia).
  assert.deepEqual([...src.matchAll(/path === (PET_PATH)/g)].length, 2);
  assert.equal(PET_PATH, "/r/pet/glauka");
  assert.deepEqual([...new Set(getLiterals)].sort(), ["/", "/r/api/hello", "/r/api/login/passkey/begin", "/r/api/login/passkey/finish", "/r/api/login/password", "/r/api/login/pending"].sort());
  assert.deepEqual([...REMOTE_PAGE_PATHS].sort(), ["/r/", "/r/app.css", "/r/app.js", "/r/glauka.js", "/r/icon-180.png", "/r/icon-192.png", "/r/icon-512.png", "/r/inter-tight.ttf", "/r/manifest.webmanifest", "/r/sw.js"].sort());
  const r = await rig(t);
  for (const p of ["/api/agents", "/api/respond", "/api/answer", "/api/permission", "/api/health", "/api/remote/sync", "/hook/decide", "/hook/observe", "/r/api/state",
    "/r/api/sync", "/r/../api/agents", "/r/app.js.txt", "/r/api/", "/favicon.ico"]) {
    assert.equal((await r.get(p)).status, 404, `GET ${p}`);
    assert.equal((await r.post(p, {})).status, 404, `POST ${p}`);
  }
  for (const p of REMOTE_PAGE_PATHS) assert.equal((await r.get(p)).status, 200, p);
  assert.equal((await r.post("/r/api/hello", {})).status, 404, "POST hello poza listą");
  assert.equal((await r.get("/r/api/call")).status, 404, "GET call poza listą");
});

// ── S4 ──
test("S4: bez sesji brak danych — hello bez sekretów i agentów; błędy koperty bez treści", async (t) => {
  const r = await rig(t);
  const h = await r.get("/r/api/hello");
  assert.deepEqual(Object.keys(h.json).sort(), ["build", "mac", "methods", "nonce", "nonceTtlMs", "now", "ok", "push", "v"]);
  for (const s of [r.state.sessionKey, TEST_HASH, r.state.account.password!.salt, r.state.account.id]) assert.ok(!h.text.includes(s!));
  const keys = await makeDeviceKeys();
  const forged = await envelope(keys, { dev: "dev_00000000000000a1", sess: "mo1.x.y", seq: 1, ts: r.clock.now, kind: "state.get" });
  for (const res of [await r.post("/r/api/call", forged), await r.post("/r/api/call", {}), await r.post("/r/api/login/password", { nonce: "x" })]) {
    assert.ok(res.status >= 400);
    assert.deepEqual(Object.keys(res.json).filter((k) => !["ok", "error", "retryAfterMs", "now"].includes(k)), [], res.text);
  }
});

// ── S5 ──
test("S5: zły Host / Origin / Sec-Fetch-Site, preflight OPTIONS", async (t) => {
  const r = await rig(t);
  assert.equal((await call(r.port, "GET", "/r/", {}, undefined, `127.0.0.1:${r.port}`)).json.error, "wrong-host");
  assert.equal((await call(r.port, "GET", "/r/", {}, undefined, "evil.example")).json.error, "wrong-host");
  assert.equal((await r.post("/r/api/call", {}, { Origin: "https://evil.example" })).json.error, "bad-origin");
  assert.equal((await r.post("/r/api/call", {}, { "Sec-Fetch-Site": "cross-site" })).json.error, "bad-origin");
  assert.equal((await call(r.port, "POST", "/r/api/call", { "Content-Type": "application/json" }, "{}")).json.error, "bad-origin");
  assert.equal((await r.post("/r/api/call", "{}", { "Content-Type": "text/plain" })).status, 415);
  assert.equal((await call(r.port, "OPTIONS", "/r/api/call", { Origin: "https://evil.example", "Access-Control-Request-Method": "POST" })).status, 403);
  const page = await r.get("/r/");
  assert.equal(page.headers["access-control-allow-origin"], undefined);
  assert.match(String(page.headers["content-security-policy"]), /frame-ancestors 'none'/);
});

// ── S6 ──
test("S6: koperta — podpis, cudzy klucz, powtórka, stary ts, zmienione body i kind, enc≠none, cudzy mac", async (t) => {
  const r = await rig(t);
  const s = await session(r);
  assert.equal((await s.env("device.me")).status, 200);
  const base = async (over: Record<string, unknown> = {}) => envelope(s.keys, { dev: s.dev, sess: s.token, seq: s.next(), ts: r.clock.now, kind: "device.me", ...over } as never);
  const other = await makeDeviceKeys();
  const e1 = await base();
  assert.equal((await r.post("/r/api/call", { ...e1, sig: String(e1.sig).slice(0, -4) + "AAAA" })).json.error, "bad-signature");
  assert.equal((await r.post("/r/api/call", await envelope(other, { dev: s.dev, sess: s.token, seq: s.next(), ts: r.clock.now, kind: "device.me" }))).json.error, "bad-signature");
  const ok = await base();
  assert.equal((await r.post("/r/api/call", ok)).status, 200);
  assert.equal((await r.post("/r/api/call", ok)).json.error, "replay");
  assert.equal((await r.post("/r/api/call", await base({ ts: r.clock.now - 6 * 60_000 }))).json.error, "clock-skew");
  const e2 = await base();
  assert.equal((await r.post("/r/api/call", { ...e2, body: '{"x":1}' })).json.error, "bad-signature");
  const e3 = await base();
  assert.equal((await r.post("/r/api/call", { ...e3, kind: "session.signout" })).json.error, "bad-signature");
  assert.equal((await r.post("/r/api/call", await base({ enc: "x25519-aesgcm" }))).json.error, "unsupported-enc");
  assert.equal((await r.post("/r/api/call", await base({ mac: "mac_ffffffffffffffff" }))).json.error, "wrong-mac");
  assert.equal(envelopeSigningString({ mac: MAC_ID, dev: "d", seq: 1, ts: 2, enc: "none", kind: "k", body: "{}" }).split("\n")[0], "mo-remote-v1");
});

// ── S7 ──
test("S7: żeton — przerobiony, wygasły, sprzed validAfter, innego urządzenia, po zmianie sessionKey", async (t) => {
  const r = await rig(t);
  const s1 = await session(r), s2 = await session(r);
  const key = Buffer.from(r.state.sessionKey!, "base64url");
  const nowS = Math.floor(r.clock.now / 1000);
  const tok = async (sess: string, k = s1) => r.post("/r/api/call", await envelope(k.keys, { dev: k.dev, sess, seq: k.next(), ts: r.clock.now, kind: "device.me" }));
  assert.equal((await tok(s1.token.slice(0, -2) + "xx")).json.error, "no-session");
  assert.equal((await tok(makeSessionToken(key, s1.dev, nowS - 100, nowS - 1))).json.error, "no-session");
  assert.equal((await tok(s2.token)).json.error, "no-session", "żeton innego urządzenia");
  assert.equal((await tok(makeSessionToken(randomBytes(32), s1.dev, nowS, nowS + 100))).json.error, "no-session");
  // validAfter: aplikacja przesuwa granicę (wylogowanie ze wszystkich) → stary żeton martwy.
  const st = structuredClone(r.a.state!) as RemoteState;
  st.devices.find((d) => d.id === s1.dev)!.validAfter = r.clock.now + 1000;
  st.ack = r.a.pendingOps.at(-1)!.n;
  await r.set(st);
  assert.equal((await tok(s1.token)).json.error, "no-session");
  // nowy sessionKey (wyłącz/włącz) → wszystkie żetony martwe.
  const st2 = structuredClone(r.a.state!) as RemoteState;
  st2.sessionKey = randomBytes(32).toString("base64url");
  await r.set(st2);
  assert.equal((await tok(s2.token, s2)).json.error, "no-session");
  assert.equal(issueSession(key, s1.dev, r.clock.now).token.startsWith("mo1."), true);
});

// ── S8 ──
test("S8: 5 złych haseł → 429; 20 → 423 i auth.lock; odblokowanie wyłącznie nowym stanem z lock:null", async (t) => {
  const r = await rig(t);
  const keys = await makeDeviceKeys();
  const codes: number[] = [];
  for (let i = 0; i < 6; i++) codes.push((await login(r, keys, "wrong horse")).status);
  assert.deepEqual(codes, [401, 401, 401, 401, 401, 429]);
  for (let i = 0; i < 16; i++) { r.clock.now += 16 * 60_000; await login(r, keys, "wrong horse"); }
  r.clock.now += 16 * 60_000;
  const locked = await login(r, keys);
  assert.deepEqual([locked.status, locked.json.error], [423, "locked"], "dobre hasło przy blokadzie też 423");
  assert.ok(r.a.pendingOps.some((o) => o.op === "auth.lock"));
  // Odblokowanie: aplikacja potwierdza blokadę (ack), potem wysyła stan bez lock.
  const st = structuredClone(r.a.state!) as RemoteState;
  st.ack = r.a.pendingOps.at(-1)!.n;
  st.account.lock = null;
  await r.set(st);
  assert.equal((await login(r, keys)).status, 200);
});

// ── S9 ──
test("S9: odwołane urządzenie — logowanie, wywołania, push (planista pomija), odpowiedź 403", async (t) => {
  const r = await rig(t);
  const s = await session(r);
  const st = structuredClone(r.a.state!) as RemoteState;
  st.ack = r.a.pendingOps.at(-1)!.n;
  st.devices.find((d) => d.id === s.dev)!.revokedAt = r.clock.now;
  st.push = { enabled: true, vapid: null, subs: [{ deviceId: s.dev, endpoint: "https://push.example/x", p256dh: "a", auth: "b", createdAt: 1 }] };
  await r.set(st);
  assert.equal((await s.env("device.me")).json.error, "device-revoked");
  assert.equal((await login(r, s.keys)).json.error, "device-revoked");
  // Planista bierze tylko aktywne urządzenia (push-planner.ts: filtr revokedAt === null).
  assert.match(readFileSync(join(ROOT ?? ".", "src/remote/push-planner.ts"), "utf8"), /revokedAt === null/);
});

// ── S10 ──
test("S10: żadna trasa HTTP (furtka) nie zmienia enabled / hasła / listy urządzeń; autorytet zmieniają tylko ramki stdin", { skip: noRoot }, () => {
  const files = (d: string): string[] => readdirSync(d).flatMap((n) => { const p = join(d, n); return statSync(p).isDirectory() ? files(p) : /\.ts$/.test(n) && !/\.test\.ts$/.test(n) && !p.includes("/testing/") ? [p] : []; });
  const all = files(join(ROOT!, "src"));
  const setState = all.filter((f) => /\.setState\(/.test(readFileSync(f, "utf8")) && /authority/i.test(readFileSync(f, "utf8")));
  assert.deepEqual(setState.map((f) => f.slice(ROOT!.length + 1)).sort(), ["src/remote/remote.ts"], "setState autorytetu wyłącznie z SupervisorLink");
  assert.ok(!all.some((f) => /authority\.hello\(/.test(readFileSync(f, "utf8")) && !f.endsWith("remote/remote.ts")));
  // addOp: jedyne źródła to furtka i planista push; żadna operacja nie zmienia enabled, hasła ani nie dopisuje urządzenia bez
  // dowodu (device.add tylko po haśle albo zgodzie na Macu — sprawdzają gate.test / passkey-routes.test).
  const opsSrc = readFileSync(join(ROOT!, "src/remote/authority.ts"), "utf8");
  const ops = [...opsSrc.matchAll(/\{ op: "([a-z.]+)"/g)].map((m) => m[1]);
  assert.deepEqual([...new Set(ops)].sort(), ["auth.lock", "device.add", "device.signout", "device.touch", "passkey.add", "passkey.count", "push.sub", "push.unsub", "push.vapid"].sort());
  assert.ok(!ops.some((o) => /enable|password|revoke|origin|session/.test(o)), "brak operacji zmieniających enabled, hasło, origin, klucz sesji, odwołanie");
  // Trasa sync w dock-server: tylko GET i tylko nadzorca w polityce peer guard.
  const ds = readFileSync(join(ROOT!, "src/core/dock-server.ts"), "utf8");
  assert.match(ds, /\/api\/remote\/sync/);
  assert.match(readFileSync(join(ROOT!, "src/core/peer-guard.ts"), "utf8"), /\/api\/remote\/sync/);
});

// ── S11 ──
test("S11: kod src/remote nie czyta plików; zapis tylko w audit.ts", { skip: noRoot }, () => {
  for (const n of readdirSync(join(ROOT!, "src/remote"))) {
    if (!n.endsWith(".ts") || n.endsWith(".test.ts")) continue;
    const t = readFileSync(join(ROOT!, "src/remote", n), "utf8");
    assert.ok(!/\b(readFile|readFileSync|createReadStream|readdir|existsSync|statSync|openSync)\b/.test(t), `odczyt pliku w ${n}`);
    if (n !== "audit.ts") assert.ok(!/\b(writeFile|writeFileSync|appendFile|appendFileSync|createWriteStream)\b/.test(t), `zapis pliku w ${n}`);
  }
});

test("S21 (etap I): furtka nie ma własnej ścieżki kończenia procesów — Close idzie wyłącznie przez RemoteCoreApi.close (focus.close)", { skip: noRoot }, () => {
  for (const n of readdirSync(join(ROOT!, "src/remote"))) {
    if (!n.endsWith(".ts") || n.endsWith(".test.ts")) continue;
    const t = readFileSync(join(ROOT!, "src/remote", n), "utf8");
    assert.ok(!/\b(process\.kill|SIGTERM|SIGKILL|child_process|execFile|spawn)\b/.test(t), `sygnał albo proces w ${n}`);
  }
  const api = readFileSync(join(ROOT!, "src/remote/api.ts"), "utf8");
  for (const k of ["hide", "unhide", "close", "close.done", "close.undo"]) assert.ok(api.includes(`registerKind("${k}"`), k);
  assert.ok(/registerKind\("close"[\s\S]*?needs-confirm/.test(api), "close bez confirm dla pracującego → needs-confirm");
});

// ── S12 ──
test("S12: sync — MAC zależy od supKey i bajtów ładunku, ładunek niesie nonce aplikacji (aplikacja odrzuca obcy MAC/nonce — testy Swift RemoteSync)", () => {
  const a = new RemoteAuthority({ now: () => 1 });
  assert.equal(a.syncPayload("n"), null, "bez nadzorcy brak ładunku");
  const key = randomBytes(32);
  a.hello(key);
  const r = a.syncPayload("nonce-from-app-0001")!;
  assert.equal(JSON.parse(r.payload).nonce, "nonce-from-app-0001");
  assert.equal(r.mac, createHmac("sha256", key).update(Buffer.from(r.payload)).digest("base64url"));
  assert.notEqual(syncMac(randomBytes(32), r.payload), r.mac);
  assert.notEqual(syncMac(key, r.payload.replace("nonce-from-app-0001", "nonce-from-app-0002")), r.mac);
  assert.equal(a.hello(randomBytes(32)), false, "drugi hello nie podmienia klucza");
});

// ── S13 (część w procesie) ──
test("S13: parser ramek — śmieci, za długa linia, zły kształt stanu", () => {
  assert.equal(parseFrameLine("not json"), "json");
  assert.equal(typeof parseFrameLine("x".repeat(FRAME_LINE_MAX + 1)), "string", "za długa linia nie jest ramką");
  assert.equal(parseFrameLine(JSON.stringify({ t: "remote.nope", v: 1 })), "unknown-t");
  assert.equal(sanitizeRemoteState({ v: 1, enabled: true }), null);
  assert.equal(sanitizeRemoteState({ ...makeState({ origin: "https://evil.example", macEcdh: { kty: "EC", crv: "P-256", x: "AA", y: "AA" } }) }), null);
});

// ── S16 ──
test("S16: strona nie wstawia HTML-a (textContent) i nie wykonuje tekstu", { skip: noRoot }, () => {
  const js = readFileSync(join(ROOT!, "src/remote-page/files/app.js.txt"), "utf8");
  const sw = readFileSync(join(ROOT!, "src/remote-page/files/sw.js.txt"), "utf8");
  for (const [n, t] of [["app.js", js], ["sw.js", sw]] as const) {
    assert.ok(!/\.innerHTML\s*=|\.outerHTML\s*=|insertAdjacentHTML|document\.write|\beval\(|new Function\(|setTimeout\(\s*["'`]/.test(t), `wstrzykiwalny HTML/kod w ${n}`);
  }
  assert.ok(!/<script>|\son[a-z]+=/i.test(readFileSync(join(ROOT!, "src/remote-page/files/app.html.txt"), "utf8").replace(/<script src=[^>]+><\/script>/g, "")), "skrypty inline w app.html");
});

// ── S17 ──
test("S17: kod słów zależy od pendingId i klucza urządzenia, deterministyczny", async () => {
  const k1 = await makeDeviceKeys(), k2 = await makeDeviceKeys();
  const w = pendingWords("pend_00000000000000aa", k1.signPub);
  assert.match(w, /^[a-z]+ · [a-z]+ · \d\d$/);
  assert.equal(pendingWords("pend_00000000000000aa", k1.signPub), w);
  const others = new Set([pendingWords("pend_00000000000000aa", k2.signPub), pendingWords("pend_00000000000000ab", k1.signPub)]);
  assert.ok(!others.has(w) || others.size === 2, "inny klucz albo inne id zmienia kod (z prawdopodobieństwem ~1-1/25600)");
});

// ── S18 ──
test("S18: passkey — zły origin, zły rpIdHash, brak UV, zły podpis, cofnięty licznik", () => {
  const ORIGIN = "https://studio-mac.example-tailnet.ts.net";
  const a = new SoftAuthenticator();
  const c = randomBytes(32);
  const reg = verifyRegistration({ ...a.register(c.toString("base64url"), ORIGIN), challenge: c, origin: ORIGIN });
  assert.ok(reg.ok);
  const pub = (reg as { publicKey: string }).publicKey;
  const chl = randomBytes(32);
  const as = (o: Record<string, unknown>, prev = 0, extra: Record<string, unknown> = {}) =>
    verifyAssertion({ ...a.assert(chl.toString("base64url"), ORIGIN, o as never), challenge: chl, origin: ORIGIN, publicKey: pub, prevSignCount: prev, ...extra } as never);
  assert.deepEqual(as({ origin: "https://evil.example" }), { ok: false, error: "bad-origin" });
  assert.deepEqual(as({ rpId: "evil.example" }), { ok: false, error: "bad-rp" });
  assert.deepEqual(as({ flags: 0x01 }), { ok: false, error: "no-uv" });
  assert.deepEqual(as({ signCount: 3 }, 7), { ok: false, error: "counter" });
  const other = new SoftAuthenticator();
  const forged = other.assert(chl.toString("base64url"), ORIGIN, {} as never);
  assert.equal((verifyAssertion({ ...forged, id: a.id, challenge: chl, origin: ORIGIN, publicKey: pub, prevSignCount: 0 } as never) as { ok: boolean }).ok, false);
});

// ── S19 ──
test("S19: push — tylko https (http wyłącznie 127.0.0.1 przy origin localhost), treść bez pytania", () => {
  assert.equal(endpointAllowed("https://web.push.apple.com/abc", "https://studio.ts.net"), true);
  assert.equal(endpointAllowed("http://web.push.apple.com/abc", "https://studio.ts.net"), false);
  assert.equal(endpointAllowed("http://127.0.0.1:9/abc", "https://studio.ts.net"), false);
  assert.equal(endpointAllowed("https://user:pw@push.example/abc", "https://studio.ts.net"), false);
  assert.equal(endpointAllowed("file:///etc/passwd", "https://studio.ts.net"), false);
  const m = pushMessage("p:1:1", "Docs", "question");
  assert.deepEqual(Object.keys(m).sort(), ["agentId", "body", "kind", "title", "v"]);
  assert.equal(m.body, "A question is waiting.");
});

// ── S20 (w procesie) ──
test("S20: zajęty port furtki → port-busy, bez przejmowania, ponowienie po zwolnieniu", async (t) => {
  const port = await freePort();
  const squat = netServer((s) => { s.end("squatter"); });
  await new Promise<void>((r) => squat.listen(port, "127.0.0.1", () => r()));
  const a = new RemoteAuthority();
  const gate = new RemoteGate({ authority: a, port, retryMs: 50 });
  t.after(() => gate.close());
  a.hello(Buffer.alloc(32, 2));
  a.setState(makeState({ origin: `http://localhost:${port}`, macEcdh: (await makeDeviceKeys()).ecdhPub }));
  await gate.settled();
  assert.equal(gate.status, "port-busy");
  await new Promise<void>((r) => squat.close(() => r()));
  const status = () => gate.status as string;
  for (let i = 0; i < 100 && status() !== "listening"; i++) await sleep(20);
  assert.equal(status(), "listening");
});

// ══════════════ Testy procesu na bundlu ══════════════

interface Proc { child: ChildProcessWithoutNullStreams; dir: string; port: number; gate: number; frame(o: unknown): void; raw(s: string): void; stop(): Promise<number | null> }
async function spawnDockd(prep?: (dir: string) => void): Promise<Proc> {
  const dir = mkdtempSync("/private/tmp/mc-remote-sec-");
  mkdirSync(join(dir, "codex"), { recursive: true });
  writeFileSync(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  prep?.(dir);
  const port = await freePort();
  let gate = await freePort();
  while (gate === port) gate = await freePort();
  const child = spawn(process.execPath, [BUNDLE!, "run"], {
    env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, CODEX_HOME: join(dir, "codex"), MC_DOCK_PORT: String(port), MC_DOCK_REMOTE_PORT: String(gate),
      MC_DOCK_SUPERVISOR: "stdin", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8" },
    stdio: ["pipe", "pipe", "pipe"],
  }) as ChildProcessWithoutNullStreams;
  child.stdout.resume(); child.stderr.resume();
  const exited = new Promise<number | null>((r) => child.on("exit", (c) => r(c)));
  const end = Date.now() + 20_000;
  for (;;) {
    const ok = await fetch(`http://127.0.0.1:${port}/api/health`).then((r) => r.ok, () => false);
    if (ok) break;
    if (Date.now() > end) { child.kill("SIGKILL"); throw new Error("dockd nie wstał"); }
    await sleep(50);
  }
  return {
    child, dir, port, gate,
    frame: (o) => child.stdin.write(JSON.stringify(o) + "\n"),
    raw: (s) => child.stdin.write(s),
    stop: async () => {
      try { child.stdin.end(); } catch { /* zamknięta */ }
      const c = await Promise.race([exited, sleep(4000).then(() => "t" as const)]);
      if (c === "t") { child.kill("SIGKILL"); return exited; }
      return c;
    },
  };
}
const gateUp = (p: number) => call(p, "GET", "/r/").then((r) => r.status === 200, () => false);
async function until(f: () => Promise<boolean>, ms: number): Promise<boolean> { const e = Date.now() + ms; while (Date.now() < e) { if (await f()) return true; await sleep(30); } return false; }
function files(d: string): string[] { return readdirSync(d).flatMap((n) => { const p = join(d, n); const st = statSync(p); return st.isDirectory() ? files(p) : st.isFile() && !p.endsWith(".sock") ? [p] : []; }); }

test("S2+S13+S14+S15 (proces): nasłuch tylko 127.0.0.1; śmieci na rurze nie otwierają furtki i nie zabijają usługi; po przebiegu zero sekretów i treści w <dir>", { skip: noBundle, timeout: 90_000 }, async () => {
  const p = await spawnDockd();
  try {
    // S13: śmieci, za długa linia, zły stan → furtka zamknięta, usługa żyje.
    p.raw("garbage\n");
    p.raw("x".repeat(FRAME_LINE_MAX + 10) + "\n");
    const supKey = randomBytes(32).toString("base64url");
    p.frame({ t: "remote.hello", v: 1, supKey });
    p.frame({ t: "remote.state", v: 1, n: 1, state: { v: 1, enabled: true, origin: "https://evil.example" } });
    await sleep(300);
    assert.ok(await refused(p.gate), "zły stan → furtka zamknięta");
    assert.ok(await fetch(`http://127.0.0.1:${p.port}/api/health`).then((r) => r.ok), "usługa żyje");
    const mac = await makeDeviceKeys();
    const origin = `http://localhost:${p.gate}`;
    const state = makeState({ origin, macEcdh: mac.ecdhPub });
    p.frame({ t: "remote.state", v: 1, n: 2, state });
    assert.ok(await until(() => gateUp(p.gate), 10_000), "dobry stan → furtka słucha");
    // S2: nasłuch wyłącznie na pętli zwrotnej.
    const ls = spawnSync("lsof", ["-nP", "-a", "-p", String(p.child.pid), "-iTCP", "-sTCP:LISTEN"], { encoding: "utf8" }).stdout.split("\n").slice(1).filter(Boolean).map((l) => l.trim().split(/\s+/)[8]);
    assert.ok(ls.length >= 2 && ls.every((x) => x.startsWith("127.0.0.1:")), `nasłuch: ${ls.join(", ")}`);
    // Przebieg z sekretami: dobre i złe logowanie, wywołania z treścią.
    const keys = await makeDeviceKeys();
    const h = await call(p.gate, "GET", "/r/api/hello");
    const post = (path: string, body: unknown) => call(p.gate, "POST", path, { Origin: origin, "Content-Type": "application/json" }, JSON.stringify(body));
    await post("/r/api/login/password", { nonce: h.json.nonce, password: "Secret wrong guess 99", proof: await enrollProof(keys, h.json.nonce),
      device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
    const h2 = await call(p.gate, "GET", "/r/api/hello");
    const l = await post("/r/api/login/password", { nonce: h2.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, h2.json.nonce),
      device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
    assert.equal(l.status, 200);
    const PROMPT = "Rotate the secret staging credentials now";
    const r1 = await post("/r/api/call", await envelope(keys, { dev: l.json.device.id, sess: l.json.session.token, seq: 1, ts: Date.now(), kind: "prompt",
      body: { id: "c:abcdef12-3456-4890-abcd-ef1234567890", text: PROMPT, clientId: "cid-000000000001" } }));
    assert.ok(r1.status >= 400);
    await post("/r/api/call", await envelope(keys, { dev: l.json.device.id, sess: l.json.session.token, seq: 2, ts: Date.now(), kind: "state.get", body: {} }));
    p.frame({ t: "remote.state", v: 1, n: 3, state: { ...state, enabled: false } });
    assert.ok(await until(async () => await refused(p.gate), 5000));
    const code = await p.stop();
    assert.equal(code, 0);
    const needles: [string, string][] = [["hasło", TEST_PASSWORD], ["złe hasło", "Secret wrong guess 99"], ["weryfikator", TEST_HASH], ["sessionKey", state.sessionKey],
      ["supKey", supKey], ["żeton", l.json.session.token], ["mo1.", "mo1."], ["prompt", PROMPT]];
    const scanned = files(p.dir);
    assert.ok(scanned.some((f) => f.endsWith("dockd.log")) && scanned.some((f) => /audit\/remote-/.test(f)), "log i audyt istnieją");
    for (const f of scanned) {
      const t = readFileSync(f, "utf8");
      for (const [k, v] of needles) assert.ok(!t.includes(v), `${k} w ${f}`);
    }
  } finally {
    if (p.child.exitCode === null) await p.stop();
    rmSync(p.dir, { recursive: true, force: true });
  }
});

test("S11 (proces): podłożone remote.json / auth.json / settings.json z polami remote nie otwierają furtki", { skip: noBundle, timeout: 60_000 }, async () => {
  const planted = (dir: string) => {
    const mac = { kty: "EC", crv: "P-256", x: "AA", y: "AA" };
    const st = { ...makeState({ origin: "http://localhost:1", macEcdh: mac as never }), enabled: true };
    writeFileSync(join(dir, "remote.json"), JSON.stringify(st));
    writeFileSync(join(dir, "auth.json"), JSON.stringify({ password: TEST_PASSWORD, devices: [{ id: "dev_00000000000000a1" }] }));
    writeFileSync(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null }, remote: { enabled: true, origin: "http://localhost:1", password: TEST_PASSWORD }, experimental: { remote: true } }));
    mkdirSync(join(dir, "remote"), { recursive: true });
    writeFileSync(join(dir, "remote", "state.json"), JSON.stringify(st));
  };
  const p = await spawnDockd(planted);
  try {
    await sleep(500);
    assert.ok(await refused(p.gate), "bez ramek: zamknięta mimo plików");
    p.frame({ t: "remote.hello", v: 1, supKey: randomBytes(32).toString("base64url") });
    await sleep(500);
    assert.ok(await refused(p.gate), "sam hello: zamknięta mimo plików");
    const h = await fetch(`http://127.0.0.1:${p.port}/api/health`).then((r) => r.json() as Promise<any>);
    assert.notEqual(JSON.stringify(h).includes('"listening"'), true);
  } finally {
    await p.stop();
    rmSync(p.dir, { recursive: true, force: true });
  }
});

/** Czy łańcuch rodziców TEGO procesu zawiera agenta — ta sama reguła co strażnik (`agentInProc` na migawce `ps`).
 *  Samo CLAUDECODE w środowisku nie wystarcza: proces odpięty od agenta (np. przebieg w tle, którego rodzic umarł
 *  i który przejął launchd) dziedziczy zmienną, ale strażnik widzi go jako nadzorcę (to on uruchomił dockd), więc
 *  sync daje 400 bad-nonce zamiast 403 — tak padły dwa przebiegi nocne. */
async function agentChain(): Promise<boolean> {
  const table = new ProcTable();
  await table.refresh({ fresh: true });
  const self = table.get(process.pid);
  if (!self) return false;
  return [self, ...table.ancestors(process.pid)].some((p) => agentInProc(p) !== null);
}

test("S10 (proces): klient z łańcuchem agenta → 403 na /api/remote/sync i trasach decyzyjnych 47823 piaskownicy", { skip: noBundle, timeout: 60_000 }, async (t) => {
  if (!(await agentChain())) { t.skip("łańcuch rodziców procesu testowego nie zawiera agenta"); return; }
  const p = await spawnDockd();
  try {
    p.frame({ t: "remote.hello", v: 1, supKey: randomBytes(32).toString("base64url") });
    const H = { "Content-Type": "application/json", "X-MC-Dock": "1" };
    const host = `127.0.0.1:${p.port}`;
    const sync = await call(p.port, "GET", "/api/remote/sync?nonce=AAAAAAAAAAAAAAAAAAAAAA", { "X-MC-Dock": "1" }, undefined, host);
    assert.equal(sync.status, 403, `sync: ${sync.status} ${sync.text}`);
    // Prawdziwe oczekujące decyzje (pytanie i zgoda), żeby walidacja ciała przeszła i zadecydował strażnik (otwarte z fali 1, p. 2).
    await call(p.port, "POST", "/api/viewer", H, JSON.stringify({ viewerId: "sec-test-viewer-0000001", ready: true }), host);
    const SQ = "abcdef12-3456-4890-abcd-ef1234567890", SP = "fedcba98-3456-4890-abcd-ef1234567890";
    const hook = (sid: string, tool: string, input: unknown) => { const ac = new AbortController();
      void fetch(`http://127.0.0.1:${p.port}/hook/decide`, { method: "POST", headers: H, signal: ac.signal, body: JSON.stringify({ session_id: sid, hook_event_name: "PermissionRequest",
        cwd: join(p.dir, "w"), permission_mode: "default", tool_name: tool, tool_input: input, transcript_path: join(p.dir, "t.jsonl"), tool_use_id: "toolu_sec0001" }) }).catch(() => undefined);
      return ac; };
    const acs = [hook(SQ, "AskUserQuestion", { questions: [{ question: "Pick one?", header: "H", options: [{ label: "A" }, { label: "B" }], multiSelect: false }] }),
      hook(SP, "Bash", { command: "echo hi", description: "x" })];
    let agents: any[] = [];
    assert.ok(await until(async () => { agents = (await call(p.port, "GET", "/api/agents?monitor=1", {}, undefined, host)).json?.agents ?? []; return agents.filter((a) => a.request).length >= 2; }, 10_000), "dwie decyzje w tablicy");
    const rq = (sid: string) => agents.find((a) => a.id === `c:${sid}`)!.request.id as string;
    const routes: [string, unknown][] = [
      ["/api/respond", { id: `c:${SQ}`, text: "ok" }],
      ["/api/terminal/send", { id: `c:${SQ}`, text: "ok" }],
      ["/api/answer", { id: `c:${SQ}`, requestId: rq(SQ), option: 0 }],
      ["/api/permission", { id: `c:${SP}`, requestId: rq(SP), allow: true }],
      ["/api/interrupt", { id: `c:${SQ}` }],
    ];
    const got: Record<string, number> = {};
    for (const [path, body] of routes) got[path] = (await call(p.port, "POST", path, H, JSON.stringify(body), host)).status;
    assert.deepEqual(got, Object.fromEntries(routes.map(([r]) => [r, 403])), JSON.stringify(got));
    const still = (await call(p.port, "GET", "/api/agents?monitor=1", {}, undefined, host)).json.agents.filter((a: any) => a.request).length;
    assert.equal(still, 2, "żadna decyzja nie została rozstrzygnięta przez agenta");
    for (const ac of acs) ac.abort();
  } finally {
    await p.stop();
    rmSync(p.dir, { recursive: true, force: true });
  }
});

test("S6/S7 (koperta w izolacji): okno seq odrzuca powtórkę i zbyt stary seq", () => {
  const w = new SeqWindow(0);
  assert.equal(w.accept(5), true);
  assert.equal(w.accept(5), false);
  assert.equal(w.accept(200), true);
  assert.equal(w.accept(5), false);
  assert.equal(typeof checkEnvelope, "function");
  void deviceRecord;
});

test("S9 (znalezisko 4A): wylogowanie (session.signout) usuwa też subskrypcję push — wylogowany telefon nie dostaje „X needs you”", async (t) => {
  const r = await rig(t);
  const s = await session(r);
  const st = structuredClone(r.a.state!) as RemoteState;
  st.ack = r.a.pendingOps.at(-1)!.n;
  st.push = { enabled: true, vapid: null, subs: [{ deviceId: s.dev, endpoint: "https://push.example/x", p256dh: "a", auth: "b", createdAt: 1 }] };
  await r.set(st);
  assert.equal((await s.env("session.signout")).status, 200);
  assert.ok(r.a.pendingOps.some((o) => o.op === "push.unsub" && o.deviceId === s.dev), "operacja push.unsub po wylogowaniu");
  assert.equal(r.a.state!.push.subs.some((x) => x.deviceId === s.dev), false);
});

test("S6 (szlif 6): koperta sprzed restartu furtki — ten sam sessionKey i device.seq sprzed koperty → 409 replay; świeża → 200", async (t) => {
  const r = await rig(t);
  const s = await session(r);
  r.clock.now += 1000;
  const old = await envelope(s.keys, { dev: s.dev, sess: s.token, seq: 1, ts: r.clock.now, kind: "device.me", body: {} });
  assert.equal((await r.post("/r/api/call", old)).status, 200, "koperta przyjęta");
  const st = structuredClone(r.a.state!) as RemoteState;
  st.devices = st.devices.map((d) => (d.id === s.dev ? { ...d, seq: 0 } : d));
  await r.set({ ...st, enabled: false });
  assert.equal(await refused(r.port), true, "furtka zamknięta");
  r.clock.now += 1000;
  await r.set({ ...st, enabled: true });
  const again = await r.post("/r/api/call", old);
  assert.deepEqual([again.status, again.json.error], [409, "replay"], "ta sama koperta po ponownym otwarciu");
  const fresh = await envelope(s.keys, { dev: s.dev, sess: s.token, seq: 2, ts: r.clock.now, kind: "device.me", body: {} });
  assert.equal((await r.post("/r/api/call", fresh)).status, 200, "świeża koperta");
});

// ── Glauka na telefonie (arkusz peta) ──
/** Sztuczny arkusz: nagłówek WebP + wypełnienie (nie prawdziwy obraz — furtka sprawdza tylko typ po nagłówku). */
const FAKE_WEBP = Buffer.concat([Buffer.from("RIFF"), Buffer.from([0, 0, 0, 0]), Buffer.from("WEBPVP8L"), Buffer.alloc(64, 7)]);

test("Glauka: niezalogowany → odmowa; bilet tylko dla zalogowanego urządzenia; zły/obcy/stary bilet → 403; wylogowanie i odwołanie go unieważniają", async (t) => {
  const asked: number[] = [];
  const r = await rig(t, {}, { petSheet: (max) => { asked.push(max); return FAKE_WEBP; } });
  // Bez biletu i z byle czym: 403, zero bajtów obrazu.
  for (const q of ["", "?t=", "?t=dev_0000000000000000.1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "?t=../../etc/passwd", "?file=/etc/passwd"]) {
    const g = await r.get(PET_PATH + q);
    assert.equal(g.status, 403, q);
    assert.doesNotMatch(String(g.headers["content-type"]), /image/, q);
  }
  assert.equal((await r.get("/r/pet/other")).status, 404, "inny pet = brak trasy");
  assert.equal((await r.get("/r/pet/glauka/../../x")).status, 404);
  assert.equal((await r.post(PET_PATH, {})).status, 404, "POST poza listą");
  // Koperta pet.get bez sesji = odmowa jak każda koperta.
  assert.equal((await r.post("/r/api/call", { v: 1, kind: "pet.get" })).status >= 400, true);

  const s = await session(r);
  const p = await s.env("pet.get");
  assert.equal(p.status, 200, JSON.stringify(p.json));
  const pet = p.json.body.pet;
  assert.match(pet.url, /^\/r\/pet\/glauka\?t=dev_[0-9a-f]{16}\.\d+\.[A-Za-z0-9_-]{43}&v=[A-Za-z0-9_-]{12}$/);
  assert.deepEqual([pet.cols, pet.cellW, pet.cellH], [8, 192, 208]);
  assert.ok(asked.every((m) => m === PET_SHEET_MAX), "stały limit przekazany do odczytu");
  const g = await r.get(pet.url);
  assert.equal(g.status, 200);
  assert.equal(g.headers["content-type"], "image/webp");
  assert.match(String(g.headers["cache-control"]), /private, max-age=86400/);
  assert.equal(g.headers["content-encoding"], undefined, "obraz bez gzip");
  assert.match(String(g.headers["content-security-policy"]), /img-src 'self' data:;/, "CSP bez poluzowania");
  assert.equal(Number(g.headers["content-length"]), FAKE_WEBP.length);
  // Ten sam adres przez dobę (pamięć podręczna), poprzednia doba jeszcze ważna, starsza nie.
  assert.equal((await s.env("pet.get")).json.body.pet.url, pet.url);
  r.clock.now += 24 * 3600 * 1000;
  assert.equal((await r.get(pet.url)).status, 200, "bilet z poprzedniej doby");
  r.clock.now += 24 * 3600 * 1000;
  assert.equal((await r.get(pet.url)).status, 403, "bilet sprzed dwóch dób");
  r.clock.now -= 48 * 3600 * 1000;
  // Podmieniony podpis / cudze urządzenie w bilecie → 403.
  const [, tok] = /t=([^&]+)/.exec(pet.url)!;
  const [dev, day, mac] = tok.split(".");
  const flip = mac.slice(0, -1) + (mac.endsWith("A") ? "B" : "A");
  assert.equal((await r.get(`${PET_PATH}?t=${dev}.${day}.${flip}`)).status, 403);
  assert.equal((await r.get(`${PET_PATH}?t=dev_0123456789abcdef.${day}.${mac}`)).status, 403);
  // Wylogowanie (validAfter) unieważnia bilet.
  assert.equal((await s.env("session.signout")).status, 200);
  const st = structuredClone(r.a.state!) as RemoteState;
  st.ack = r.a.pendingOps.at(-1)!.n;
  st.devices.find((d) => d.id === s.dev)!.validAfter = r.clock.now;
  await r.set(st);
  assert.equal((await r.get(pet.url)).status, 403, "po wylogowaniu");
  // Odwołanie urządzenia.
  const s2 = await session(r);
  const url2 = (await s2.env("pet.get")).json.body.pet.url;
  assert.equal((await r.get(url2)).status, 200);
  const st2 = structuredClone(r.a.state!) as RemoteState;
  st2.ack = r.a.pendingOps.at(-1)!.n;
  st2.devices.find((d) => d.id === s2.dev)!.revokedAt = r.clock.now;
  await r.set(st2);
  assert.equal((await r.get(url2)).status, 403, "po odwołaniu");
});

test("Glauka: brak arkusza, za duży, nie-obraz albo błąd odczytu → pet: null i 404 (strona bez sowy)", async (t) => {
  let sheet: Buffer | null = null;
  let boom = false;
  const r = await rig(t, {}, { petSheet: () => { if (boom) throw new Error("x"); return sheet; } });
  const s = await session(r);
  assert.deepEqual((await s.env("pet.get")).json.body, { pet: null }, "brak pliku");
  sheet = Buffer.from("<svg xmlns='http://www.w3.org/2000/svg'/>".padEnd(64, " "));
  assert.deepEqual((await s.env("pet.get")).json.body, { pet: null }, "SVG/tekst to nie arkusz");
  sheet = Buffer.alloc(PET_SHEET_MAX + 1); FAKE_WEBP.copy(sheet);
  assert.deepEqual((await s.env("pet.get")).json.body, { pet: null }, "ponad limit");
  boom = true;
  assert.deepEqual((await s.env("pet.get")).json.body, { pet: null }, "wyjątek odczytu");
  boom = false; sheet = FAKE_WEBP;
  const url = (await s.env("pet.get")).json.body.pet.url;
  sheet = null;
  assert.equal((await r.get(url)).status, 404, "arkusz zniknął po wydaniu biletu");
  // Bez dostawcy arkusza (furtka w testach, embedded): zawsze null.
  const r0 = await rig(t);
  const s0 = await session(r0);
  assert.deepEqual((await s0.env("pet.get")).json.body, { pet: null });
  // Typ z nagłówka, nie z rozszerzenia.
  assert.equal(sniffImage(FAKE_WEBP), "image/webp");
  assert.equal(sniffImage(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0])), "image/png");
  assert.equal(sniffImage(Buffer.from("GIF89a....")), null);
});
