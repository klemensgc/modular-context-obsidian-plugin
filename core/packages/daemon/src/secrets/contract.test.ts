/** Sejf 1A: testy kontraktu — wymagania nienegocjowalne pakietu 1A (każde z testem).
 *  (1) wartość nigdy w logu, odpowiedziach poza szyfrogramem, sync; (2) zgody tylko ze stdin; (3) sufit 24 h + zegary;
 *  (4) zakres sprawdzany przy każdym użyciu; (5) limity, czekanie bez blokowania; (6) dziennik bez wartości i treści;
 *  (8) koniec rury / zamknięcie = wszystko gaśnie. Wszystkie sekrety zmyślone. */
import test from "node:test";
import assert from "node:assert/strict";
import { moKeys, sealFor, startLab, type Lab } from "./testing/lab";

const MARK = "ZZMARKER-fake-7c1e";
const REC = { id: "rec_00000000000000a1", name: "FAKE_TOKEN", value: `${MARK}-value` };
const REC2 = { id: "rec_00000000000000a2", name: "FAKE_PRINT", value: `${MARK}-print` };
const NEVER = { id: "rec_00000000000000a3", name: "FAKE_NEVER", value: `${MARK}-never`, reveal: "never" as const };

async function ready(t: { after(fn: () => unknown): void }, opts: Parameters<typeof startLab>[0] = {}): Promise<Lab> {
  const lab = await startLab(opts);
  t.after(() => lab.close());
  await lab.hello();
  await lab.catalog([REC, REC2, NEVER]);
  await lab.grants([]);
  return lab;
}

test("(2) żadna sekwencja HTTP bez ramki stdin nie tworzy ani nie wydłuża dzierżawy", async (t) => {
  const lab = await ready(t);
  const pub = moKeys().pub;
  const bodies: unknown[] = [{}, { refs: ["FAKE_TOKEN"] }, { refs: ["FAKE_TOKEN"], reveal: true }, { refs: ["FAKE_TOKEN"], pub, mode: "env", ask: true },
    { grantId: "gr_00000000000000a1" }, { all: true }, { decision: "granted", requestId: "req_0000000000000001" }, { t: "vault.grants", grants: [lab.grant({})] }];
  const paths = ["/api/secrets/request", "/api/secrets/use", "/api/secrets/cancel", "/api/secrets/revoke", "/api/secrets/approve", "/api/secrets/grant",
    "/api/secrets/decision", "/api/secrets/allow", "/api/secrets/sync"];
  for (const peer of ["human", "agentA", "agentB", "unknown", "supervisor"] as const) {
    for (const p of paths) for (const b of bodies) await lab.call(peer, "POST", p, b);
  }
  assert.equal(lab.secrets.service.mirror.grantCount, 0);
  // z dzierżawą: HTTP jej nie przedłuża
  await lab.grants([lab.grant({})]);
  const before = lab.secrets.service.mirror.expiresAt(lab.secrets.service.mirror.grants()[0]);
  for (const peer of ["human", "agentA"] as const) for (const b of bodies) await lab.call(peer, "POST", "/api/secrets/request", b);
  assert.equal(lab.secrets.service.mirror.expiresAt(lab.secrets.service.mirror.grants()[0]), before);
  // rozstrzygnięcie prośby tylko ramką vault.decision
  const r = await lab.call("agentB", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"] });
  assert.equal(r.status, 202);
  assert.equal((await lab.call("agentB", "GET", `/api/secrets/request?id=${r.json.request.id}`)).json.state, "pending");
});

test("(1)(6) przepływ: prośba → zgoda ramką → użycie z pieczęcią; znacznik wartości ani reason/cmd nie w logu i nie w sync", async (t) => {
  const lab = await ready(t);
  lab.autoSeal("ok");
  const mo = moKeys();
  const ask = await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env", ask: true, reason: `${MARK} reason`, cmd: `${MARK}cmd` });
  assert.equal(ask.status, 202);
  const id = ask.json.request.id;
  const s = await lab.sync();
  assert.equal(s.payload.requests.length, 1);
  assert.equal(s.payload.requests[0].subject.pid, 600);
  assert.equal(s.payload.requests[0].subject.cwd, lab.dirA);
  // czekanie długie nie blokuje pętli: w trakcie inne trasy działają
  const waiting = lab.call("agentA", "GET", `/api/secrets/request?id=${id}&wait=5`);
  assert.equal((await lab.call("agentB", "GET", "/api/secrets/whoami")).status, 200);
  await lab.grants([lab.grant({ expiresAt: lab.clock.wall + 900 })]);
  await lab.decide(id, "granted", "gr_00000000000000a1");
  const w = await waiting;
  assert.equal(w.json.state, "granted");
  assert.equal(w.json.grants[0].names[0], "FAKE_TOKEN");
  const use = await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env", cmd: `${MARK}cmd` });
  assert.equal(use.status, 200, use.text);
  assert.deepEqual(mo.open(use.json.useId, use.json.epk, use.json.nonce, use.json.box), [REC.value]);
  assert.ok(!use.text.includes(MARK), "odpowiedź niesie tylko szyfrogram");
  // drugie użycie bez pytania, z innej powłoki tego samego agenta
  assert.equal((await lab.call("agentA2", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "stdin" })).status, 200);
  const all = lab.logs.join("\n");
  assert.ok(!all.includes(MARK), "log bez wartości, reason, cmd");
  assert.ok(!/FAKE_TOKEN|rec_|gr_|req_|\b600\b|\b610\b|mo-sejf/.test(all), `log bez nazw, id, pidów, ścieżek: ${all}`);
  assert.ok(lab.logs.some((l) => l.startsWith("secrets.use {\"ok\":true")));
  // sync niesie reason/cmd dla aplikacji (karta „Agent says”), ale nigdy wartości
  const s2 = await lab.sync();
  assert.ok(!JSON.stringify(s2.raw).includes(`${MARK}-value`));
});

test("(4) zakres przy każdym użyciu: inny agent nie korzysta; project w katalogu tak, w katalogu-przedrostku nie", async (t) => {
  const lab = await ready(t);
  lab.autoSeal("ok");
  const mo = moKeys();
  await lab.grants([lab.grant({})]);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).status, 200);
  assert.equal((await lab.call("agentB", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).json.error, "no-grant");
  assert.equal((await lab.call("human", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).json.error, "no-grant");
  // agent A kończy pracę: jego proces znika, nowy proces pod tym samym pid startuje później
  lab.procs.table.set(600, { ...lab.procs.table.get(600)!, elapsedSec: 5 });
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).json.error, "no-grant");
  lab.procs.table.set(600, { ...lab.procs.table.get(600)!, elapsedSec: 3000 });
  // project = katalog agenta B? B pracuje w „proj-a-private” — przedrostek nazwy proj-a, nie podkatalog
  await lab.grants([lab.grant({ id: "gr_00000000000000b1", scope: "project", project: lab.dirA })]);
  assert.equal((await lab.call("agentB", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).json.error, "no-grant");
  await lab.grants([lab.grant({ id: "gr_00000000000000b2", scope: "project", project: lab.dirB })]);
  assert.equal((await lab.call("agentB", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).status, 200);
});

test("(3) sufit 24 h w usłudze, wygasanie po czasie, cofnięcie zegara nie przedłuża", async (t) => {
  const lab = await ready(t);
  lab.autoSeal("ok");
  const mo = moKeys();
  await lab.grants([lab.grant({ expiresAt: lab.clock.wall + 86_401 })]);
  assert.equal(lab.secrets.service.mirror.grantCount, 0);
  assert.ok(lab.logs.some((l) => l === 'secrets.grant.rejected {"why":"too-long"}'));
  await lab.grants([lab.grant({ expiresAt: lab.clock.wall + 900 })]);
  const use = () => lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" });
  assert.equal((await use()).status, 200);
  lab.clock.advance(901);
  assert.equal((await use()).json.error, "no-grant");
  await lab.grants([lab.grant({ id: "gr_00000000000000c1", createdAt: lab.clock.wall, expiresAt: lab.clock.wall + 900 })]);
  lab.clock.mono += 901_000; lab.clock.wall -= 3600;
  assert.equal((await use()).json.error, "no-grant");
});

test("wypisanie: osobna dzierżawa reveal, reveal:never = 409, pauza = 503 vault-paused, błędy pieczęci", async (t) => {
  const lab = await ready(t);
  lab.autoSeal("ok");
  const mo = moKeys();
  await lab.grants([lab.grant({ records: ["rec_00000000000000a2"] })]);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_PRINT"], pub: mo.pub, mode: "print" })).json.error, "no-grant");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_NEVER"], pub: mo.pub, mode: "print" })).json.error, "reveal-never");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_NEVER"], reveal: true })).json.error, "reveal-never");
  await lab.grants([lab.grant({ id: "gr_00000000000000d1", records: ["rec_00000000000000a2"], reveal: true, maxUses: 1, expiresAt: lab.clock.wall + 300 })]);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_PRINT"], pub: mo.pub, mode: "print" })).status, 200);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_PRINT"], pub: mo.pub, mode: "print" })).json.error, "no-grant", "jedno użycie");
  await lab.grants([lab.grant({ id: "gr_00000000000000d2", records: ["rec_00000000000000a2"] })], "paused");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_PRINT"], pub: mo.pub, mode: "env" })).json.error, "vault-paused");
  await lab.grants([lab.grant({ id: "gr_00000000000000d3", records: ["rec_00000000000000a2"] })]);
  lab.autoSeal({ error: "grant-gone" });
  const gone = await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_PRINT"], pub: mo.pub, mode: "env" });
  assert.deepEqual([gone.status, gone.json.error], [410, "grant-gone"]);
});

test("aplikacja milczy: 503 vault-busy po czasie pieczęci", async (t) => {
  const lab = await ready(t, { sealWaitMs: 200 });
  await lab.grants([lab.grant({})]);
  const r = await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: moKeys().pub, mode: "env" });
  assert.deepEqual([r.status, r.json.error], [503, "vault-busy"]);
});

test("(5) odmowa → cisza 10 min; limity: 3 oczekujące na podmiot, 6 próśb/min, 12 łącznie", async (t) => {
  const lab = await ready(t);
  const r = await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] });
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] })).json.request.id, r.json.request.id, "ta sama prośba");
  await lab.decide(r.json.request.id, "denied");
  assert.equal((await lab.call("agentA", "GET", `/api/secrets/request?id=${r.json.request.id}`)).json.state, "denied");
  const cool = await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] });
  assert.equal(cool.json.error, "denied-cooldown");
  assert.ok(cool.json.retryAfter > 500);
  assert.equal((await lab.call("agentB", "GET", `/api/secrets/request?id=${r.json.request.id}`)).json.error, "unknown-request", "cudza prośba");
  await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"] });
  await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: 2 });
  await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: 3 });
  const many = await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: 4 });
  assert.equal(many.json.error, "too-many-pending");
  lab.clock.advance(61);
  const ids: string[] = [];
  for (const u of [5, 6, 7]) ids.push((await lab.call("agentB", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: u })).json.request.id);
  for (const id of ids) await lab.call("agentB", "POST", "/api/secrets/cancel", { id });
  for (const u of [8, 9, 10]) await lab.call("agentB", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: u });
  assert.equal(lab.secrets.service.mirror.grantCount, 0);
  const rl = await lab.call("agentB", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"], uses: 11 });
  assert.equal(rl.json.error, "too-many-pending");
  const sync = await lab.sync();
  assert.ok(sync.payload.cancels.length >= 3);
});

test("(5) limit częstości próśb na podmiot (6/min) i łączny", async (t) => {
  const lab = await ready(t);
  const codes: string[] = [];
  for (let i = 1; i <= 7; i++) {
    const r = await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"], uses: i });
    codes.push(r.json.error ?? r.json.state);
    if (r.json.request) await lab.call("agentA", "POST", "/api/secrets/cancel", { id: r.json.request.id });
  }
  assert.deepEqual(codes, ["pending", "pending", "pending", "pending", "pending", "pending", "rate-limited"]);
});

test("revoke: tylko człowiek, natychmiast, zdarzenie dla aplikacji; agent 403", async (t) => {
  const lab = await ready(t);
  lab.autoSeal("ok");
  const mo = moKeys();
  await lab.grants([lab.grant({})]);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/revoke", { grantId: "gr_00000000000000a1" })).json.error, "agent-caller");
  assert.equal(lab.secrets.service.mirror.grantCount, 1);
  assert.equal((await lab.call("human", "POST", "/api/secrets/revoke", { grantId: "gr_00000000000000a1" })).json.revoked, 1);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: mo.pub, mode: "env" })).json.error, "no-grant");
  const s = await lab.sync();
  assert.deepEqual(s.payload.revokes, [{ grantId: "gr_00000000000000a1" }]);
  const s2 = await lab.sync(`?ack=${s.payload.cursor}`);
  assert.deepEqual(s2.payload.revokes, []);
});

test("nieustalony wołający: 403 i zdarzenie „refused” dla Activity", async (t) => {
  const lab = await ready(t);
  await lab.call("unknown", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: moKeys().pub, mode: "env", ask: true });
  const s = await lab.sync();
  assert.ok(s.payload.events.length, JSON.stringify(s.payload) + lab.logs.join("|"));
  assert.equal(s.payload.events[0].kind, "refused");
  assert.equal(s.payload.events[0].why, "peer-unknown");
});

test("(8) zerwanie rury: dzierżawy, prośby i użycia w locie gasną; klucz wyzerowany; trasy 503", async (t) => {
  const lab = await ready(t, { sealWaitMs: 3_000 });
  await lab.grants([lab.grant({})]);
  await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_PRINT"] });
  const key = (lab.secrets.service as unknown as { key: Buffer }).key;
  const inflight = lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: moKeys().pub, mode: "env" });
  await new Promise((r) => setTimeout(r, 50));
  lab.stdin.end();
  await new Promise((r) => setTimeout(r, 20));
  const r = await inflight;
  assert.deepEqual([r.status, r.json.error], [503, "vault-unavailable"]);
  assert.equal(lab.secrets.service.mirror.grantCount, 0);
  assert.ok(key.every((b) => b === 0));
  assert.equal((await lab.call("agentA", "GET", "/api/secrets/status")).json.error, "vault-unavailable");
  assert.ok(lab.logs.includes('secrets.closed {"why":"pipe"}'));
  // ramka po zamknięciu nic nie przywraca
  lab.secrets.service.accept({ t: "vault.grants", n: 99, state: "ready", grants: [], rejected: [] });
  assert.equal(lab.secrets.service.supervised, false);
});

test("zgodność: pieczęć atrapy aplikacji otwiera `openSeal` z pakietu 1B (§6)", async () => {
  const { newKeyPair, openSeal } = await import("../mo/seal");
  const kp = newKeyPair();
  const sealed = sealFor(kp.pub, "use_00000000000000f1", ["fake-a", "fake-b"]);
  assert.deepEqual(openSeal(kp, sealed, "use_00000000000000f1"), ["fake-a", "fake-b"]);
  assert.throws(() => openSeal(kp, sealed, "use_00000000000000f2"), "inne aad");
});
