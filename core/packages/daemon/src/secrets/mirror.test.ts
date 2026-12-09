/** Sejf 1A: lustro dzierżaw — czas (ścienny + monotoniczny), zakres, odwołania, nagrobki (kontrakt §2, §5). */
import test from "node:test";
import assert from "node:assert/strict";
import { Mirror } from "./mirror";
import { FakeClock } from "./testing/lab";
import type { Subject } from "./subject";
import type { CatalogItem, Grant } from "./wire";

const item = (over: Partial<CatalogItem> = {}): CatalogItem => ({ id: "rec_00000000000000a1", name: "FAKE_TOKEN", kind: "token", fields: ["value"], labels: ["ci"],
  reveal: "ask", maxTtl: 86_400, opRefs: ["op://Dev/Fake/credential"], ...over });

function setup() {
  const clock = new FakeClock();
  const m = new Mirror(clock);
  m.applyCatalog(1, [item(), item({ id: "rec_00000000000000a2", name: "FAKE_LOGIN", kind: "login", fields: ["username", "password"], labels: ["ci"], opRefs: [] })], false);
  const grant = (over: Partial<Grant> = {}): Grant => ({ id: "gr_00000000000000a1", records: ["rec_00000000000000a1"], scope: "agent", reveal: false,
    subject: { kind: "agent", agent: "claude", pid: 600, startedAt: clock.wall - 3000, label: null }, project: null,
    createdAt: clock.wall, expiresAt: clock.wall + 3600, maxUses: null, uses: 0, ...over });
  const subj = (pid: number, startedAtEst: number, cwd: string | null = null, kind: "agent" | "human" = "agent"): Subject =>
    ({ kind, agent: kind === "agent" ? "claude" : null, pid, startedAtEst, chain: [{ pid: 610, startedAtEst: clock.wall - 1 }, { pid, startedAtEst }], callerPid: 610, cwd, label: null });
  return { clock, m, grant, subj };
}

test("dzierżawa wygasa po czasie ściennym; cofnięcie zegara ściennego nie przedłuża (termin monotoniczny)", () => {
  const { clock, m, grant, subj } = setup();
  m.applyGrants(1, "ready", [grant()]);
  const s = subj(600, clock.wall - 3000);
  assert.equal(m.matching(s, "rec_00000000000000a1", false).length, 1);
  clock.advance(3599);
  assert.equal(m.matching(s, "rec_00000000000000a1", false).length, 1);
  clock.advance(1);
  assert.equal(m.matching(s, "rec_00000000000000a1", false).length, 0);
  // nowa dzierżawa, potem cofnięcie zegara ściennego o 2 h przy biegnącym monotonicznym
  const st = clock.wall - 3000;
  m.applyGrants(2, "ready", [grant({ id: "gr_00000000000000a2", createdAt: clock.wall, expiresAt: clock.wall + 900 })]);
  assert.equal(m.matching(subj(600, st), "rec_00000000000000a1", false).length, 1);
  clock.mono += 901_000; clock.wall -= 7200;
  assert.equal(m.matching(subj(600, st), "rec_00000000000000a1", false).length, 0);
});

test("sufit 24 h w lustrze i sufit rekordu; ponowne przysłanie nie odsuwa terminu", () => {
  const { clock, m, grant, subj } = setup();
  const r = m.applyGrants(1, "ready", [grant({ expiresAt: clock.wall + 86_401 })]);
  assert.deepEqual(r.rejected, ["too-long"]);
  assert.equal(m.grantCount, 0);
  // createdAt w przeszłości, expiresAt daleko od „teraz”: termin monotoniczny i tak ≤ 24 h od przyjęcia
  m.applyGrants(2, "ready", [grant({ createdAt: clock.wall - 10, expiresAt: clock.wall + 86_390 })]);
  m.applyCatalog(2, [item({ maxTtl: 900 })], false);
  assert.equal(m.matching(subj(600, clock.wall - 3000), "rec_00000000000000a1", false).length, 0, "sufit rekordu 900 s");
  m.applyCatalog(3, [item()], false);
  assert.equal(m.matching(subj(600, clock.wall - 3000), "rec_00000000000000a1", false).length, 1);
  clock.mono += 3_000_000; // monotoniczny poszedł naprzód, ścienny stoi
  m.applyGrants(3, "ready", [grant({ createdAt: clock.wall - 10, expiresAt: clock.wall + 86_390 })]);
  assert.ok(m.expiresAt(m.grants()[0]) <= clock.wall + 86_390 - 3000);
  assert.equal(m.applyGrants(3, "ready", []).applied, false, "n nie rośnie = ignorowane");
});

test("zakres agent: pid w łańcuchu i czas startu ±3 s; powtórny pid z innym czasem startu nie pasuje", () => {
  const { clock, m, grant, subj } = setup();
  m.applyGrants(1, "ready", [grant()]);
  assert.equal(m.matching(subj(600, clock.wall - 2997), "rec_00000000000000a1", false).length, 1);
  assert.equal(m.matching(subj(600, clock.wall - 10), "rec_00000000000000a1", false).length, 0);
  assert.equal(m.matching(subj(700, clock.wall - 3000), "rec_00000000000000a1", false).length, 0);
});

test("zakres project: granica na separatorze, tylko agent, brak cwd = nie pasuje", () => {
  const { clock, m, grant, subj } = setup();
  m.applyGrants(1, "ready", [grant({ scope: "project", project: "/a/docs", subject: { kind: "agent", agent: "claude", pid: 999, startedAt: 1, label: null } })]);
  const at = clock.wall - 5;
  assert.equal(m.matching(subj(700, at, "/a/docs"), "rec_00000000000000a1", false).length, 1);
  assert.equal(m.matching(subj(700, at, "/a/docs/sub"), "rec_00000000000000a1", false).length, 1);
  assert.equal(m.matching(subj(700, at, "/a/docs-private"), "rec_00000000000000a1", false).length, 0);
  assert.equal(m.matching(subj(700, at, null), "rec_00000000000000a1", false).length, 0);
  assert.equal(m.matching(subj(700, at, "/a/docs", "human"), "rec_00000000000000a1", false).length, 0);
  m.applyGrants(2, "ready", [grant({ scope: "project", project: "/" })]);
  assert.equal(m.matching(subj(700, at, "/a"), "rec_00000000000000a1", false).length, 0, "projekt / nigdy nie pasuje");
});

test("wypisanie: tylko dzierżawa reveal, nigdy przy reveal:never; maxUses liczony lokalnie; pauza", () => {
  const { clock, m, grant, subj } = setup();
  const s = subj(600, clock.wall - 3000);
  m.applyGrants(1, "ready", [grant({ reveal: true, maxUses: 1 })]);
  assert.equal(m.matching(s, "rec_00000000000000a1", false).length, 0);
  assert.equal(m.matching(s, "rec_00000000000000a1", true).length, 1);
  m.countUse("gr_00000000000000a1");
  assert.equal(m.matching(s, "rec_00000000000000a1", true).length, 0);
  m.applyGrants(2, "ready", [grant({ id: "gr_00000000000000a3", reveal: true })]);
  m.applyCatalog(2, [item({ reveal: "never" })], false);
  assert.equal(m.matching(s, "rec_00000000000000a1", true).length, 0);
  m.applyCatalog(3, [item()], false);
  m.applyGrants(3, "paused", [grant()]);
  assert.equal(m.matching(s, "rec_00000000000000a1", false).length, 0);
});

test("odwołanie zostawia nagrobek: spóźniona ramka nie przywraca dzierżawy; clear gasi wszystko", () => {
  const { clock, m, grant, subj } = setup();
  m.applyGrants(1, "ready", [grant()]);
  assert.deepEqual(m.revoke("gr_00000000000000a1"), ["gr_00000000000000a1"]);
  m.applyGrants(2, "ready", [grant()]);
  assert.equal(m.matching(subj(600, clock.wall - 3000), "rec_00000000000000a1", false).length, 0);
  m.applyGrants(3, "ready", [grant({ id: "gr_00000000000000b1" })]);
  m.clear();
  assert.equal(m.grantCount, 0);
  assert.equal(m.haveCatalog, false);
});

test("odwołania: NAME, mo://NAME/field, op://, @label; nieznane i złe pole = not-available", () => {
  const { m } = setup();
  assert.deepEqual(m.resolve(["FAKE_TOKEN"]), { ok: true, records: ["rec_00000000000000a1"], items: [{ ref: "FAKE_TOKEN", name: "FAKE_TOKEN", record: "rec_00000000000000a1", field: "value" }] });
  const l = m.resolve(["mo://FAKE_LOGIN/username"]);
  assert.ok(l.ok && l.items[0].field === "username");
  const d = m.resolve(["FAKE_LOGIN"]);
  assert.ok(d.ok && d.items[0].field === "password");
  const o = m.resolve(["op://Dev/Fake/credential"]);
  assert.ok(o.ok && o.records[0] === "rec_00000000000000a1");
  const lab = m.resolve(["@ci"]);
  assert.ok(lab.ok && lab.records.length === 2);
  assert.deepEqual(m.resolve(["NOPE"]), { ok: false, error: "not-available" });
  assert.deepEqual(m.resolve(["mo://FAKE_TOKEN/password"]), { ok: false, error: "not-available" });
  assert.deepEqual(m.resolve([]), { ok: false, error: "bad-request" });
  assert.deepEqual(m.resolve("FAKE_TOKEN"), { ok: false, error: "bad-request" });
});
